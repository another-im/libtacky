# What a message of ours says is the same however it leaves: at once, as
# `send` and its kin write it, or later, made again from its stored row
# (message.tcl RetrySend, over compose.tcl) -- parked for keys, behind an earlier
# line, after a lost stream, on the user's retry. Each kind, in the clear and
# under each encryption: what goes inside it, what stands beside it, in which
# order.
#
# Nothing is encrypted here: the sealer (sealing.tcl as) is a stand-in that keeps what
# it was given and answers the elements of the versions asked for.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

namespace eval ::again {
    variable acc user@test.example.com
    variable BOB bob@example.com
    # The versions the stand-in seals in, and all it was given: {body nodes}.
    variable Seals {}
    variable Given {}
    variable Png "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="
    variable Hash [binary encode base64 [string repeat A 32]]
    variable Keyed "aesgcm://up.example/a.png#[string repeat 0a 12][string repeat 1b 32]"
}
set common [tacky_env -mock conn -account $::again::acc]

# The stand-in: an element a version, which says which of what it was given it
# holds.
proc ::again::seal {encMode method chatJid body nodes} {
    variable Seals; variable Given
    set n [llength $Given]
    lappend Given [list $body $nodes]
    lmap v $Seals {
        switch -- $v {
            v2 { j encrypted -ns urn:xmpp:omemo:2 -body $n }
            legacy { j encrypted -ns eu.siacs.conversations.axolotl -body $n }
            openpgp { j openpgp -ns urn:xmpp:openpgp:0 -body $n }
        }
    }
}

# Run BODY in bob's chat under HOW: clear, or a list of versions.
proc ::again::under {how body} {
    variable Seals; variable BOB
    set m $::_client
    $m omemo set_enabled -jid $BOB -value [expr {$how ni {clear openpgp}}]
    if {$how eq "openpgp"} { $m setting set -key openpgp.chat.$BOB -value 1 }
    set Seals $how
    mock_rename ::tacky_message_sealing as as.real
    mock_proc ::tacky_message_sealing as {encMode method chatJid args} {
        ::again::seal $encMode $method $chatJid {*}$args
    }
    try { uplevel 1 $body } finally {
        mock_rename ::tacky_message_sealing as {}
        mock_rename ::tacky_message_sealing as.real as
    }
}

proc ::again::messages {} {
    lmap s [$::_client conn get_written] { if {[dict get $s tag] ne "message"} continue; set s }
}

# STANZA as a reader has it: {body inside beside}, each node as text. In the
# clear nothing is inside.
proc ::again::shape {stanza} {
    variable Given
    set held ""
    set beside [lmap c [dict get $stanza children] {
        if {[dict get $c tag] in {encrypted openpgp}} {
            set held [lindex $Given [dict get $c body]]
            dict set c body ""
        }
        ::tacky::core::xml::write $c
    }]
    list [lindex $held 0] [lmap n [lindex $held 1] { ::tacky::core::xml::write $n }] $beside
}

# The kinds: a name and the call that sends one, REPLY the id of a message of
# bob's.
proc ::again::kinds {reply} {
    variable Seals
    variable BOB; variable Png; variable Keyed; variable Hash
    set file [list -name a.png -size 5 -mime image/png]
    set kinds [list \
        plain [list message send -chat $BOB -body hello] \
        thread [list message send -chat $BOB -body hello -thread T1 -thread_parent T0] \
        silent [list message send -chat $BOB -body hello -silent 1] \
        spoiler [list message send -chat $BOB -body hello -spoiler 1 -spoiler_hint why] \
        mention [list message send -chat $BOB -body "@ann hi" -mentions {{begin 0 end 4 uri xmpp:ann@example.com}}] \
        buttons [list message send -chat $BOB -body pick -responses {yes no}] \
        location [list message send_location -jid $BOB -lat 1.5 -lon 2.5 -accuracy 10 -name Here -address There] \
        contact [list message send_contact -jid $BOB -contact_jid ann@example.com -name Ann -tel {+1555}] \
        file [list message send_file -chat $BOB -url https://up.example/a.png {*}$file -thumb $Png -thumb-width 1 -thumb-height 1] \
        file-reply [list message send_file -chat $BOB -url https://up.example/a.png {*}$file -reply_to_id $reply] \
        file-spoiler [list message send_file -chat $BOB -url https://up.example/a.png {*}$file -spoiler 1 -spoiler_hint z -thread T2] \
        file-keyed [list message send_file -chat $BOB -url $Keyed {*}$file] \
        forward [list message forward -chat $BOB -id $reply -to $BOB] \
        poll [list polls send -jid $BOB -question "Q?" -options {a b}] \
        album [list message send_album -chat $BOB -caption trip -files [list \
            [dict create url https://up.example/1.png {*}[string map {- {}} $file] hash $Hash] \
            [dict create url https://up.example/2.png {*}[string map {- {}} $file] hash $Hash]]] \
        direct [list again direct] \
        caption [list again caption] \
        reply [list message send -chat $BOB -body answer -reply_to_id $reply] \
        reply-buttons [list message send -chat $BOB -body pick -responses {yes no} -reply_to_id $reply]]
    # An encrypted one is made from its row at once, its picture once up.
    if {$Seals eq "clear"} {
        lappend kinds sticker [list message send -chat $BOB -body "a cat" -sticker [dict create pack P1 attachment \
            [dict create url https://up.example/s.webp name s.webp type image mime image/webp size 7 width 5 height 5 thumb "" \
                thumb_width 0 thumb_height 0 kind "" duration 0 path ""]]]
    }
    return $kinds
}

# A file that went straight to bob's device: its announcement.
proc ::again::direct {args} {
    variable BOB; variable acc
    set path [file join [::tcltest::temporaryDirectory] again.bin]
    set f [open $path w]; puts $f x; close $f
    mock_rename ::tacky_file upload upload.real
    mock_proc ::tacky_file upload {args} {}
    try { set ts [tacky message send_file -acc $acc -chat $BOB -path $path {*}$args] } finally {
        mock_rename ::tacky_file upload {}
        mock_rename ::tacky_file upload.real upload
    }
    set r [$::_client message messagestore rowAt $BOB $ts]
    $::_client message OnP2pOutcome $BOB [dict get $r own_id] $ts [lindex [dict get $r attachments] 0] "" $path "" \
        ok p2p:sid1 sid1 $BOB/x
}
# Whether what went out last names bob's message, inside or beside.
proc ::again::names {} {
    regexp {<reply [^>]*id='o1'} [shape [lindex [messages] end]]
}
# A file with words under it: the words' message.
proc ::again::caption {} {
    variable BOB; variable acc
    tacky message send_file -acc $acc -chat $BOB -url https://up.example/c.png -name c.png -size 5 -mime image/png -caption "the words"
}

# The kinds whose second writing is not the first: {name part ...}.
proc ::again::differ {} {
    variable BOB; variable acc
    set m $::_client
    $m message messagestore store [list [dict create timestamp 5000000 chat_jid $BOB from_jid $BOB from_resource x \
        body "his words" server_id s1 own_id "" origin_id o1 server_status ""]]
    set out {}
    dict for {kind cmd} [kinds [row_id $acc $BOB 5000000]] {
        $m conn clear
        if {[lindex $cmd 0] eq "again"} { [lindex $cmd 1] } else {
            tacky {*}[lrange $cmd 0 1] -acc $acc {*}[lrange $cmd 2 end]
        }
        set first [lindex [messages] [expr {$kind eq "caption" ? "end" : 0}]]
        if {$first eq ""} { lappend out [list $kind unsent]; continue }
        set a [shape $first]
        set oid [xsearch $first -get @id]
        $m message ClearWired $oid
        $m conn clear
        $m message RetrySend [$m message messagestore rowByOwnId $BOB $oid]
        set second [lindex [messages] 0]
        if {$second eq "" || [xsearch $second -get @id] ne $oid} { lappend out [list $kind unsent-again]; continue }
        set parts {}
        foreach p {body inside beside} x $a y [shape $second] { if {$x ne $y} { lappend parts $p } }
        if {[llength $parts]} { lappend out [list $kind {*}$parts] }
    }
    return $out
}

foreach how {clear v2 legacy {legacy v2} openpgp} {
    test send-again-says-the-same-[join $how -] \
        "each kind of message ($how), written at once and made again from its row: the same inside, the same beside, in one order" \
        {*}$common -body [list ::again::under $how { ::again::differ }] -result {}
}

# -- a reply that could not leave at once ------------------------------------------

# A message of bob's, sealed or not, and a reply to it that finds no keys.
proc ::again::parked {enc} {
    variable BOB; variable acc
    set m $::_client
    $m message messagestore store [list [dict create timestamp 5000000 chat_jid $BOB from_jid $BOB from_resource x \
        body "his words" server_id s1 own_id "" origin_id o1 server_status "" encryption $enc]]
    set ::again::NoKeys 1
    mock_rename ::tacky_message_sealing as as.keys
    mock_proc ::tacky_message_sealing as {args} {
        if {$::again::NoKeys} { return -code error -errorcode TACKY_OMEMO_NOT_READY "no keys yet" }
        my as.keys {*}$args
    }
    set ts [tacky message send -acc $acc -chat $BOB -body answer -reply_to_id [row_id $acc $BOB 5000000]]
    $m message messagestore rowAt $BOB $ts
}
proc ::again::keysCome {} {
    set ::again::NoKeys 0
    $::_client message OnOmemoSessionReady -jid $::again::BOB
}
proc ::again::unpark {} {
    mock_rename ::tacky_message_sealing as {}
    mock_rename ::tacky_message_sealing as.keys as
}
proc ::again::kept {} {
    expr {[llength [[$::_client store] module_prefix [$::_client account_id] message_quotes]] / 2}
}
# What went out last: {words, the quote's length, what it answers}, inside or out.
proc ::again::said {} {
    lassign [shape [lindex [messages] end]] body inside beside
    if {$inside eq ""} {
        regexp {<body>(.*?)</body>} $beside - body
        set body [string map {&gt; >} $body]
        set inside $beside
    }
    list $body [lindex [regexp -inline {urn:xmpp:reply:0'><body end='([0-9]+)'} $inside] 1] [regexp {<reply [^>]*id='o1'} $inside]
}

foreach {what do} {
    at-once {}
    after-a-restart { set [$::_client message replies info vars Quotes] - }
    of-a-message-changed-since {
        $::_client conn feed [j message -type chat -from $::again::BOB/x -id e1 {
            j body -body "other words"
            j replace -ns urn:xmpp:message-correct:0 -id o1
        }]
    }
} {
    test send-again-a-reply-parked-for-keys-has-its-quote-$what \
        "a reply that waited for keys goes with what it was written with ($what): the quote, its mark inside the envelope, what it answers; and the quote is kept no longer" \
        {*}$common -body [string map [list @DO@ $do] {
            ::again::under v2 {
                ::again::parked omemo
                try {
                    set out [list [llength [::again::messages]] [::again::kept]]
                    @DO@
                    ::again::keysCome
                    lappend out [::again::said] [::again::kept]
                } finally { ::again::unpark }
            }
            set out
        }] -result [list 0 1 [list "> his words\nanswer" 12 1] 0]
}

# Bob's message disappears by its own timer, kept as history (KEEP 1) or not.
proc ::again::expire {keep} {
    set m $::_client
    tacky::clock freeze
    try {
        tacky setting set -key preserve_history -value $keep
        set at [expr {[tacky::clock microseconds] + 2000000}]
        [[$m message messagestore cget -store] db] eval {
            UPDATE chat_message SET eph_expires=$at, eph_ttl=2 WHERE timestamp=5000000
        }
        $m ephemeral Arm
        tacky::clock advance 3000
        update
    } finally { tacky::clock thaw -drop }
}

foreach {what do} {
    taken-back {
        $::_client conn feed [j message -type chat -from $::again::BOB/x -id r1 {
            j retract -ns urn:xmpp:message-retract:1 -id o1
            j body -body "/me retracted a previous message"
        }]
    }
    deleted-here {
        tacky message delete -acc $::again::acc -chat $::again::BOB -ids [list [row_id $::again::acc $::again::BOB 5000000]]
    }
    whose-time-ran-out { ::again::expire 1 }
    whose-time-ran-out-and-is-kept-nowhere { ::again::expire 0 }
} {
    test send-again-a-reply-to-a-message-$what-quotes-nothing \
        "a reply that waited for keys while the message it answers was $what: it goes and names that message, without its words, and the kept quote is dropped at once" \
        {*}$common -body [string map [list @DO@ $do] {
            ::again::under v2 {
                ::again::parked ""
                try {
                    set out [::again::kept]
                    @DO@
                    lappend out [::again::kept]
                    ::again::keysCome
                    lappend out [::again::said]
                } finally { ::again::unpark }
            }
            set out
        }] -result {1 0 {answer {} 1}}
}

test send-again-quotes-that-cannot-be-read-are-read-again \
    {the store refuses the read of the kept quotes once: the next read has them} \
    {*}$common -body {
        ::again::under v2 {
            ::again::parked omemo
            try {
                set [$::_client message replies info vars Quotes] -
                oo::objdefine [$::_client store] method module_prefix {acct module args} {
                    if {$module eq "message_quotes"} { error "disk I/O error" }
                    next $acct $module {*}$args
                }
                set out [dict size [$::_client message replies kept]]
                oo::objdefine [$::_client store] deletemethod module_prefix
                ::again::keysCome
                lappend out [::again::said]
            } finally { ::again::unpark }
        }
        set out
    } -result [list 0 [list "> his words\nanswer" 12 1]]

test send-again-a-parked-reply-sent-in-the-clear-tells-no-sealed-words \
    {a reply to an encrypted message, parked for keys and then sent by the user without encryption: no word of what it answers} \
    {*}$common -body {
        ::again::under v2 {
            set row [::again::parked omemo]
            try {
                $::_client conn clear
                tacky message resend -acc $::again::acc -chat $::again::BOB -id [dict get $row id] -plaintext 1
                ::again::said
            } finally { ::again::unpark }
        }
    } -result {answer {} 1}

test send-again-a-deleted-reply-keeps-no-quote {a parked reply deleted here: its quote is in the store no more} \
    {*}$common -body {
        ::again::under v2 {
            set row [::again::parked omemo]
            try {
                set out [::again::kept]
                tacky message delete -acc $::again::acc -chat $::again::BOB -ids [list [dict get $row id]]
                lappend out [::again::kept]
            } finally { ::again::unpark }
        }
        set out
    } -result {1 0}

test send-again-a-reply-built-in-the-clear-for-a-chat-encrypted-now \
    {a reply built in the clear and stopped at the last gate, its chat under OMEMO by now: sealed, its quote and what it answers inside} \
    {*}$common -body {
        ::again::under clear {
            $::_client message messagestore store [list [dict create timestamp 5000000 chat_jid $::again::BOB \
                from_jid $::again::BOB from_resource x body "his words" server_id s1 own_id "" origin_id o1 server_status ""]]
            tacky message send -acc $::again::acc -chat $::again::BOB -body answer \
                -reply_to_id [row_id $::again::acc $::again::BOB 5000000]
            set stanza [lindex [::again::messages] end]
            set oid [xsearch $stanza -get @id]
            $::_client message ClearWired $oid
            $::_client conn clear
            set ::again::Seals v2
            $::_client omemo set_enabled -jid $::again::BOB -value 1
            if {![llength [::again::messages]]} { $::_client message WriteOrFail $::again::BOB $oid $stanza }
            list [::again::said] [llength [xsearch [lindex [::again::messages] end] reply]]
        }
    } -result {{{> his words
answer} 12 1} 0}

# -- a file that goes straight to the contact's device, as a reply -----------------

foreach how {clear v2 legacy openpgp} {
    test send-again-a-direct-file-names-what-it-answers-$how \
        "a directly sent file that answers a message ($how): its announcement names that message, and so when it is made again" \
        {*}$common -body [list ::again::under $how {
            set m $::_client
            $m message messagestore store [list [dict create timestamp 5000000 chat_jid $::again::BOB \
                from_jid $::again::BOB from_resource x body "his words" server_id s1 own_id "" origin_id o1 server_status ""]]
            ::again::direct -reply_to_id [row_id $::again::acc $::again::BOB 5000000]
            set oid [xsearch [lindex [::again::messages] end] -get @id]
            set out [::again::names]
            $m message ClearWired $oid
            $m conn clear
            $m message RetrySend [$m message messagestore rowByOwnId $::again::BOB $oid]
            lappend out {*}[::again::names]
        }] -result {1 1}
}

# -- the chat's encryption changed while a row waited -------------------------------

# A waiting row stamped ENC with a file at URL, the chat under OpenPGP by now, its
# turn come: {status encryption fail_reason words} and how many went out.
proc ::again::fileUnderOpenpgp {enc url} {
    variable BOB; variable acc
    set m $::_client
    $m message messagestore store [list [dict create timestamp [tacky::clock microseconds] chat_jid $BOB \
        from_jid $acc body $url server_id "" own_id waits-1 origin_id waits-1 encryption $enc server_status pending \
        attachments [list [dict create url $url name a.png size 5 mime image/png type image path ""]]]]
    $m message RetrySend [$m message messagestore rowByOwnId $BOB waits-1]
    set r [$m message messagestore rowByOwnId $BOB waits-1]
    list [lmap k {server_status encryption fail_reason fail_text} { dict get $r $k }] [llength [messages]]
}
foreach {what enc url result} [list \
    up-in-the-clear "" https://up.example/a.png \
        {{failed {} encrypt {this chat is set to OpenPGP now, and the file was uploaded without encryption: send it again}} 0} \
    up-encrypted "" $::again::Keyed {{pending openpgp {} {}} 1} \
    written-under-openpgp openpgp https://up.example/a.png {{pending openpgp {} {}} 1}] {
    test send-again-a-file-in-a-chat-set-to-openpgp-since-$what \
        "a file's message that waited until its chat was set to OpenPGP ($what): a link to an upload without encryption, written before, is not sent and the row says to send the file again; any other goes under OpenPGP" \
        {*}$common -body [list ::again::under openpgp [list ::again::fileUnderOpenpgp $enc $url]] -result $result
}

test send-again-a-line-under-openpgp-after-the-chat-went-to-omemo \
    {a line written under OpenPGP waits for keys, the user sets the chat to OMEMO, the keys come: it is sealed once and leaves once, as it was written} \
    {*}$common -body {
        ::again::under openpgp {
            set row [::again::parked ""]
            try {
                set m $::_client
                $m setting set -key openpgp.chat.$::again::BOB -value 0
                $m omemo set_enabled -jid $::again::BOB -value 1
                set ::again::NoKeys 0
                set ::again::Given {}
                $m message RetrySend [$m message messagestore rowByOwnId $::again::BOB [dict get $row own_id]]
                set now [$m message messagestore rowByOwnId $::again::BOB [dict get $row own_id]]
                list [dict get $row encryption] [llength $::again::Given] [llength [::again::messages]] \
                    [lmap c [dict get [lindex [::again::messages] end] children] {
                        if {[dict get $c tag] ni {encrypted openpgp}} continue; dict get $c tag }] \
                    [dict get $now encryption] [dict get $now server_status]
            } finally { ::again::unpark }
        }
    } -result {openpgp 1 1 openpgp openpgp pending}

test send-again-a-line-the-gate-does-not-know-as-sealed-ends \
    {the last gate and the row's making again do not call each other without end: a sealer that answers what is no envelope is asked once more, nothing is written, the row fails with a word} \
    {*}$common -body {
        ::again::under clear {
            set m $::_client
            tacky message send -acc $::again::acc -chat $::again::BOB -body hello
            set stanza [lindex [::again::messages] end]
            set oid [xsearch $stanza -get @id]
            $m message ClearWired $oid
            $m conn clear
            mock_rename ::tacky_message_sealing encryptsNow encryptsNow.real
            mock_proc ::tacky_message_sealing encryptsNow {chat oid} { return 1 }
            mock_rename ::tacky_message_sealing clearInto clearInto.real
            mock_proc ::tacky_message_sealing clearInto {chat stanza {oid ""}} { return 1 }
            set ::again::Given {}
            set ::again::Seals v2
            try { catch {$m message WriteOrFail $::again::BOB $oid $stanza} e } finally {
                foreach p {encryptsNow clearInto} {
                    mock_rename ::tacky_message_sealing $p {}
                    mock_rename ::tacky_message_sealing $p.real $p
                }
            }
            set r [$m message messagestore rowByOwnId $::again::BOB $oid]
            list [llength $::again::Given] [llength [::again::messages]] [dict get $r server_status] [dict get $r fail_reason]
        }
    } -result {1 0 failed encrypt}

test send-again-the-gate-knows-every-envelope \
    {what the last gate takes for sealed: OMEMO 0.3 and 2, OpenPGP, a Megolm event of either form, an OTR data message and a piece of one; not an element of those names from elsewhere, another event, nor words that begin like OTR} \
    {*}$common -body {
        lmap n [list \
            [j encrypted -ns eu.siacs.conversations.axolotl] [j encrypted -ns urn:xmpp:omemo:2] \
            [j openpgp -ns urn:xmpp:openpgp:0 -body x] \
            [j event -ns https://ns.another.im/megolm/0 -type m.room.encrypted -body x] \
            [j event -ns $::tacky::xmpp::client::matrix::NS -type m.room.encrypted -body x] \
            [j body -body "?OTR:AAMDabc=."] [j body -body "?OTR|0000abcd|00001234,00001,00002,AAMD,"] \
            [j encrypted -ns urn:x:else] [j openpgp -ns urn:x:else] \
            [j event -ns https://ns.another.im/megolm/0 -type m.room.message -body x] \
            [j body -body "?OTR: is what I use"] [j body -body hello]] {
            ::ClearContent [j message -type chat -id g1 { j #as-is $n; j body -body words }]
        }
    } -result {0 0 0 0 0 0 0 1 1 1 1 1}

cleanupTests
