# What decides whether something written goes in the clear, each rule of the
# parts asked by itself (messages/message/{sealing,writers,lobby,compose,
# sending}.tcl): in a whole send another rule often stands behind it, and says
# the same.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

namespace eval ::wg {
    variable acc user@test.example.com
    variable BOB bob@example.com
    variable ROOM hall@conf.example.com
    variable Key "aesgcm://up.example/secret.png#[string repeat 0a 12][string repeat 1b 32]"
    variable Said {}
}
set common [tacky_env -mock conn -account $::wg::acc -extra-setup {
    interp alias {} ::m {} $::_client message
    set ::wg::Said {}
} -extra-cleanup { interp alias {} ::m {} }]

# BODY with the methods of MOCKS ({type name args body ..}) in place of theirs.
proc ::wg::with {mocks body} {
    foreach {type name - -} $mocks { mock_rename $type $name $name.real }
    foreach {type name argl code} $mocks { mock_proc $type $name $argl $code }
    try { uplevel 1 $body } finally {
        foreach {type name - -} $mocks {
            mock_rename $type $name {}
            mock_rename $type $name.real $name
        }
    }
}
# A row of ours; its stamp.
proc ::wg::put {chat oid ago args} {
    set ts [expr {[tacky::clock microseconds] - $ago * 1000000}]
    m messagestore store [list [dict merge [dict create timestamp $ts chat_jid $chat from_jid $::wg::acc \
        body $oid server_id "" own_id $oid origin_id $oid encryption omemo server_status pending] $args]]
    return $ts
}
proc ::wg::state {chat oid} {
    set row [m messagestore rowByOwnId $chat $oid]
    list [dict get $row server_status] [dict get $row encryption]
}
# The error code of CMD, "" when it raised none.
proc ::wg::code {cmd} {
    if {[catch {uplevel 1 $cmd} err opts]} { return [dict get $opts -errorcode] }
    return ""
}
proc ::wg::file {url args} { dict merge [dict create url $url name secret.png mime image/png size 5 type image path ""] $args }
# The messages on the wire.
proc ::wg::wire {} { lmap s [$::_client conn get_written] { if {[dict get $s tag] ne "message"} continue; set s } }
# A message as compose builds it.
proc ::wg::clear {args} {
    set url [dict getdef $args oob ""]
    dict get [m compose wire [dict merge [dict create chat $::wg::BOB to $::wg::BOB type chat id x1 enc "" body words] $args]] stanza
}
proc ::wg::fallbacks {node} { lmap f [xsearch $node fallback] { xsearch $f -get @for } }

# ---- writers ------------------------------------------------------------------

test write-guards-a-chat-once-under-megolm-is-shut-while-that-is-off \
    {a chat with rows of Megolm, and nothing here that writes it: its carrier is an error, whether or not it is a room's, and a line leaves nothing; another chat is open} \
    -constraints olmBuilt {*}$common -body {
        ::wg::put $::wg::BOB old 60 encryption matrix server_status sent
        ::wg::put $::wg::ROOM?join old2 60 encryption matrix server_status sent
        ::wg::with {
            ::tacky_client_ask of {q args} { if {$q eq "sealsNow"} { return 0 }; $self of.real $q {*}$args }
        } {
            $::_client conn clear
            list [::wg::code {m writers carrier $::wg::BOB}] [::wg::code {m writers carrier $::wg::ROOM?join}] \
                [::wg::code {m writers carrier carol@example.com}] \
                [::wg::code {m send -chat $::wg::BOB -body words}] [llength [::wg::wire]]
        }
    } -match glob -result {{MESSAGE CARRIER_OFF *} {MESSAGE CARRIER_OFF *} {} {MESSAGE CARRIER_OFF *} 0}

test write-guards-a-secret-chat-is-known-by-its-rows \
    {the module does not claim the chat: its rows say whose it is, for either kind and either form of address; a contact's bare address, and a room's chat, are none} \
    {*}$common -body {
        set full bob@example.com/phone
        set own bob+e2e-7@example.com
        ::wg::put $full a 60 encryption otr server_status sent
        ::wg::put $own b 50 encryption mtproto server_status sent
        ::wg::put carol@example.com/pad c 50 encryption mtproto server_status sent
        ::wg::put $::wg::BOB d 40 encryption mtproto server_status sent
        ::wg::with { ::tacky_client privateChat {chat} { return "" } } {
            lmap chat [list $full $own carol@example.com/pad $::wg::BOB dave@example.com/pad] { m writers private $chat }
        }
    } -result {otr mtproto mtproto {} {}}

# ---- sealing ------------------------------------------------------------------

test write-guards-the-openpgp-choice-is-a-contact-s \
    {OpenPGP set for a bare address: it holds for the contact's devices, not for a room's occupant nor for a secret chat with a device} \
    {*}$common -body {
        foreach jid [list $::wg::BOB $::wg::ROOM] { $::_client setting set -key openpgp.chat.$jid -value 1 }
        ::wg::put $::wg::BOB/secret a 60 encryption otr server_status sent
        ::wg::with [list ::tacky_message_strangers knowsRoom {jid} "expr {\$jid eq \"$::wg::ROOM\"}"] {
            lmap chat [list $::wg::BOB $::wg::BOB/phone $::wg::BOB/secret $::wg::ROOM/ann $::wg::ROOM?join] { m sealing openpgpChosen $chat }
        }
    } -result {1 1 0 0 0}

test write-guards-a-row-in-the-clear-for-a-chat-another-module-writes-fails \
    {a row stamped in the clear, its chat known now as one that is sealed by another module's own events: it fails with a word, never stamped omemo} \
    {*}$common -body {
        set row [dict create encryption "" body words attachments {} forward ""]
        ::wg::with {
            ::tacky_message_sealing mustEncrypt {chat} { return 1 }
            ::tacky_message_writers of {chat} { expr {$chat eq "bob@example.com" ? "matrix" : ""} }
        } {
            list [lrange [m sealing rowMode $::wg::BOB x $row ""] 0 2] [lrange [m sealing rowMode carol@example.com x $row ""] 0 2]
        }
    } -result {{{} {} 1} {omemo {-down ""} 0}}

test write-guards-the-words-beside-a-ciphertext \
    {the caller's words stand beside OMEMO's ciphertext, the usual ones where it has none; beside OpenPGP's always the usual ones} \
    {*}$common -body {
        set nodes [list [j encrypted -ns [::xmpp::client::omemo::ns v2]]]
        set body {{enc text} { upvar nodes nodes; dict get [lindex [m sealing beside $enc $nodes $text] 0] body }}
        list [apply $body omemo "a photo"] [expr {[apply $body omemo ""] eq $::xmpp::client::omemo::FALLBACK_BODY}] \
            [expr {[apply $body openpgp "a photo"] eq $::tacky::xmpp::client::ox::FALLBACK_BODY}]
    } -result {{a photo} 1 1}

test write-guards-a-message-made-again-is-under-no-less \
    {what was built under OMEMO and is made again from a row stamped in the clear goes under OMEMO; built in the clear, by the row's own stamp} \
    {*}$common -body {
        ::wg::put $::wg::BOB plain 60 encryption ""
        ::wg::put $::wg::BOB sealed 50
        set stanza [j message -to $::wg::BOB { j body -body words }]
        ::wg::with { ::tacky_message RetrySend {row} { lappend ::wg::Said [dict get $row encryption] } } {
            foreach {oid enc} {plain omemo plain "" sealed ""} { m MadeAgain $::wg::BOB $oid $stanza $enc }
        }
        set ::wg::Said
    } -result {omemo {} omemo}

# ---- lobby --------------------------------------------------------------------

# A room that has said that it is open, OMEMO off there; what is stamped was
# so for the wait alone.
set ::wg::OPEN {
    ::tacky_message_lobby pending {chat} { return 0 }
    ::tacky_message_lobby stamped {row} { return 1 }
    ::tacky_message_sealing mustEncrypt {chat} { return 0 }
    ::tacky_omemo IsEnabled {chat} { return 0 }
}

test write-guards-a-room-turns-out-open-and-the-key-stays \
    {rows that waited for the room's word, stamped omemo: one goes in the clear, one with an encrypted file's key in its words, its file or a forward fails under its stamp, one from before the wait is left alone} \
    {*}$common -body {
        set chat $::wg::ROOM?join
        ::wg::put $chat before 900
        ::wg::put $chat words 500
        ::wg::put $chat key 400 body $::wg::Key
        ::wg::put $chat file 300 attachments [list [::wg::file $::wg::Key]]
        ::wg::with $::wg::OPEN {
            m lobby mark $chat [expr {[tacky::clock microseconds] - 600000000}]
            m lobby rejudge $chat
            lmap oid {before words key file} { ::wg::state $chat $oid }
        }
    } -result {{pending omemo} {pending {}} {failed omemo} {failed omemo}}

test write-guards-a-failed-row-with-a-key-is-not-sent-again-in-the-clear \
    {two rows that failed because the room had not said, tried again in the room that is open: the words go as the room's do, the one with a file's key keeps its stamp} \
    {*}$common -body {
        set chat $::wg::ROOM?join
        set failed {server_status failed fail_reason room_unknown}
        set at [list [::wg::put $chat words 500 {*}$failed] [::wg::put $chat key 400 body $::wg::Key {*}$failed]]
        ::wg::with $::wg::OPEN {
            foreach ts $at { m lobby retried $chat $ts }
            lmap oid {words key} { lindex [::wg::state $chat $oid] 1 }
        }
    } -result {{} omemo}

test write-guards-an-upload-that-waits-for-a-join-ends-with-the-room-s-refusal \
    {an upload waits for a join of an open room we are out of: a refusal fails it where the room is known as open alone; one that has said it is private since keeps it for its answer} \
    {*}$common -body {
        set ::wg::Open 1
        ::wg::with {
            ::tacky_muc AwayOpen {room} { return 1 }
            ::tacky_muc AskRoom {room} {}
            ::tacky_muc OnlyWasOpen {room} { return $::wg::Open }
        } {
            set out [m lobby away $::wg::ROOM?join {lappend ::wg::Said go} {lappend ::wg::Said fail}]
            set ::wg::Open 0
            m lobby awayOver $::wg::ROOM "no way in"
            lappend out $::wg::Said
            set ::wg::Open 1
            m lobby awayOver $::wg::ROOM "no way in"
            lappend out $::wg::Said
        }
    } -result {1 {} {fail {no way in}}}

test write-guards-the-gate-parks-what-the-room-has-not-said \
    {a message built in the clear for a room that has not said: refused as not ready, and its row is driven again when it has} \
    {*}$common -body {
        ::wg::with {
            ::tacky_message_lobby pending {chat} { return 1 }
            ::tacky_message_sealing mustEncrypt {chat} { return 1 }
            ::tacky_message_lobby park {chat oid} { lappend ::wg::Said $chat $oid }
            ::tacky_omemo ModeWait {chat} { return -code error -errorcode TACKY_OMEMO_NOT_READY waits }
        } {
            list [::wg::code {::wg::clear chat $::wg::ROOM?join type groupchat}] $::wg::Said
        }
    } -result {TACKY_OMEMO_NOT_READY {hall@conf.example.com?join x1}}

# ---- compose ------------------------------------------------------------------

test write-guards-nothing-of-a-file-beside-its-0-3-ciphertext \
    {beside a 0.3 ciphertext: nothing of an uploaded file, its metadata alone when the setting says so (no link, no key), a direct file's session alone} \
    {*}$common -body {
        set share [::wg::file $::wg::Key]
        set out [list [llength [m compose ShareBeside $share]]]
        tacky setting set -key legacy_file_metadata -value 1
        set told [::tacky::core::xml::write [lindex [m compose ShareBeside $share] 0]]
        lappend out [string match *secret.png* $told] [string match *aesgcm* $told] [string match *0a0a* $told]
        tacky setting set -key legacy_file_metadata -value 0
        set direct [m compose ShareBeside [::wg::file "" p2p 1 sid s1 jid $::wg::acc]]
        lappend out [lmap n $direct { dict get $n tag }] [string match *secret* [::tacky::core::xml::write [lindex $direct 0]]]
    } -cleanup "catch {tacky setting set -key legacy_file_metadata -value 0}\n[dict get $common -cleanup]" \
    -result {0 1 0 0 jinglepub 0}

test write-guards-an-encrypted-file-s-link-is-no-fallback-of-the-oob \
    {a link in the clear is marked as the OOB's stand-in; one with its key is not, and stands in its body and the OOB alone} \
    {*}$common -body {
        set out {}
        foreach url [list https://up.example/a.png $::wg::Key] {
            set st [::wg::clear body $url oob $url share [::wg::file $url]]
            lappend out [expr {"jabber:x:oob" in [::wg::fallbacks $st]}] [regexp -all aesgcm:// [::tacky::core::xml::write $st]]
        }
        set out
    } -result {1 0 0 2}

test write-guards-no-body-is-for-the-clear \
    {an album's announcement has no body in the clear; its record under an encryption has} \
    {*}$common -body {
        set clear [::wg::clear nobody 1]
        set kept [m compose Clear [dict merge [set ::tacky_message_compose::NONE] \
            [dict create chat $::wg::BOB to $::wg::BOB type chat id x1 enc omemo body words nobody 1]]]
        list [llength [xsearch $clear body]] [llength [xsearch $kept body]] [llength [xsearch [::wg::clear] body]]
    } -result {0 1 1}

test write-guards-an-envelope-has-the-pointers-and-names-the-thread-s-namespace \
    {a correction in a thread under OMEMO 2 alone: inside, the thread names jabber:client; outside, neither says which message it corrects nor the thread. Under 0.3 both stand beside} \
    {*}$common -body {
        set out {}
        foreach profile {v2 legacy} {
            set ::wg::Profile $profile
            ::wg::with {
                ::tacky_message_sealing as {enc method chat body inside} {
                    set ::wg::Said $inside
                    list [j encrypted -ns [::xmpp::client::omemo::ns $::wg::Profile]]
                }
            } { set st [::wg::clear enc omemo replace_id r1 thread t1] }
            lappend out [lmap n $::wg::Said { if {[dict get $n tag] ne "thread"} continue; dict get $n ns }] \
                [llength [xsearch $st replace]] [llength [xsearch $st thread]]
        }
        set out
    } -result {jabber:client 0 0 jabber:client 1 1}

test write-guards-a-row-that-waits-for-its-preview-is-not-built \
    {a row whose link's preview is still fetched is nothing to send yet; when it is there, it is built} \
    {*}$common -body {
        ::wg::put $::wg::BOB r1 5 encryption ""
        set row [m messagestore rowByOwnId $::wg::BOB r1]
        set msg [dict create body words own_id r1]
        set ::wg::Link https://example.com
        ::wg::with { ::tacky_message_sending linkOf {oid} { return $::wg::Link } } {
            set out [list [m compose row $::wg::BOB $msg $row ""]]
            set ::wg::Link ""
            lappend out [dict get [m compose row $::wg::BOB $msg $row ""] body]
        }
    } -result {{} words}

# ---- sending ------------------------------------------------------------------

test write-guards-a-room-s-bare-address-takes-no-line \
    {a line to the address of a room: refused with the chat it is meant for, no row and nothing written} \
    {*}$common -body {
        ::wg::with [list ::tacky_message_strangers knowsRoom {jid} "expr {\$jid eq \"$::wg::ROOM\"}"] {
            $::_client conn clear
            list [::wg::code {m send -chat $::wg::ROOM -body words}] [llength [::wg::wire]] [llength [m messagestore rows $::wg::ROOM]]
        }
    } -result {{TACKY_MESSAGE ROOM_ADDRESS} 0 0}

test write-guards-a-caption-has-something-it-is-attached-to \
    {a caption of a file no id is known of is refused, not sent as a line; one that answers or names somebody goes without the hint that keeps a push away} \
    {*}$common -body {
        set chat $::wg::ROOM?join
        set ts [::wg::put $chat file 5 encryption "" server_status sent]
        set o [dict create chat $chat reply_id ""]
        set r {}
        set out [list [catch {apply {{at} { upvar o o r r; m sending Caption $at "" {} o r }} $ts} err] $err]
        set at [::wg::put $::wg::BOB file2 5 encryption "" server_status sent]
        foreach {reply mentions} {"" {} r1 {} "" {{jid a@b}}} {
            set o [dict create chat $::wg::BOB reply_id $reply]
            set r {}
            apply {{at mentions} { upvar o o r r; m sending Caption $at "" $mentions o r }} $at $mentions
            lappend out [llength [dict getdef $o outside {}]]
        }
        set out
    } -result {1 {send: nothing to attach the caption to} 1 0 0}

test write-guards-a-reply-does-not-wait-for-a-preview \
    {a link's preview is still fetched: a line waits for it, a reply goes without} \
    {*}$common -body {
        ::wg::with {
            ::tacky_client has {what} { return 1 }
            ::tacky_linkmeta ForSend {body} { return {wait https://example.com} }
        } {
            lmap id {"" r1} { m sending Link words [dict create chat $::wg::BOB enc "" reply_id $id] }
        }
    } -result {{{} https://example.com} {"" ""}}

cleanupTests
