# tacky_chatmail (tacky/xmpp/networks/deltachat/deltachat.tcl): Delta Chat
# through a mail gateway (https://ns.another.im/mail/0, docs/protocol/mail-0.md), on the
# fixture of chatmail_fixture.tcl: ann@example.net (c) and bob@example.org (e),
# two scripted servers and gateways relaying each other's mail. The first
# contact in the clear with Autocrypt, encrypted mail both ways into the
# ordinary store, replies, edits, reactions, retractions and receipts with
# their XEP semantics, SecureJoin between the two accounts, a group with
# gossip, the gateway rule, the discovery.
# protocols: openpgp chatmail
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::chatmailfixture

set ::mf::common [::mf::makeEnv]

proc ::mf::bobJid {} { ::mf::contact c bob@example.org }
proc ::mf::annJid {} { ::mf::contact e ann@example.net }
# A malicious gateway's mail to client CL: the stanza from FROMJID, its
# <mail from> MAILFROM, the inner message composed of OPTS, encrypted to CL
# (and -to keys), signed with -sign (a secret key, "" for none), with the
# outer -outer headers and -type chat|groupchat.
proc ::mf::forge {cl fromJid mailFrom opts args} {
    set o [dict merge [dict create -sign "" -to {} -outer {} -type chat] $args]
    if {![dict exists $opts msgid]} { dict set opts msgid Mr.forged[clock microseconds]@[lindex [split $mailFrom @] 1] }
    set msgid [dict get $opts msgid]
    set c [::tacky::xmpp::chatmail compose $opts]
    set ea [list -to [list [$cl ox public] {*}[dict get $o -to]]]
    if {[dict get $o -sign] ne ""} { lappend ea -sign [dict get $o -sign] }
    set ct [::tacky::openpgp encrypt [dict get $c message] {*}$ea]
    $cl conn feed [j message -type [dict get $o -type] -from $fromJid -to [bare $cl] -id $msgid {
        j mail -ns $::mf::NS -id $msgid -from $mailFrom {
            j to -body [bare $cl]
            foreach {k v} [dict get $o -outer] { j header -name $k -body $v }
            j encrypted -body [binary encode base64 $ct]
        }
    }]
    ::mf::pump
    return $msgid
}

proc ::mf::rowsOf {cl chat} {
    lmap r [$cl message messagestore rows $chat] {
        if {[dict get $r kind] ne "message" || [dict get $r notice] ne ""} continue
        set r
    }
}
proc ::mf::last {cl chat} { lindex [rowsOf $cl $chat] end }

# Bob writes first (no key of ann's yet: in the clear), ann answers
# encrypted: both learn each other's keys.
proc ::mf::hello {} {
    ::mf::up
    ::mf::keys
    ::mf::firstWord e c "hello ann"
    c message send -chat [::mf::bobJid] -body "hi bob"
    ::mf::pump
}

# ---- the key ---------------------------------------------------------------------

test chatmail-the-key-is-made-and-the-gateway-told \
    {Delta Chat on brings the account's OpenPGP key module with it (openpgp_enabled unset); ox ensure publishes the key and the gateway hears <key/> once} \
    {*}$::mf::common -body {
        ::mf::up c
        ::mf::keys
        list [c has ox] [c setting get -key openpgp_enabled] [expr {[::mf::pubkeyOf ann@example.net] eq [c ox public]}] \
            [llength [::mf::hints c key]] [dict get [c chatmail status] key_state] [dict get [c chatmail status] gateway]
    } -result {1 {} 1 1 ready delta.example.net}

# ---- discovery and the gateway rule ------------------------------------------

test chatmail-advertises-and-finds-the-gateway {
    https://ns.another.im/mail/0 in our caps while the account has it on; the server's gateway is found; its contacts are mail chats, other JIDs not
} {*}$::mf::common -body {
    ::mf::up c
    list [expr {"https://ns.another.im/mail/0" in [dict get [c caps own] features]}] \
        [c chatmail IsMailChat [::mf::bobJid]] [c chatmail IsMailChat juliet@capulet.lit] \
        [c chatmail AddrOf [::mf::bobJid]] [c chatmail GidOf abcdefghijk@delta.example.net]
} -result {1 1 0 bob@example.org abcdefghijk}

test chatmail-a-mail-from-no-gateway-is-an-ordinary-message {
    a <mail/> with <encrypted/> from a domain that is no gateway of ours is not opened: the body is stored as any message's
} {*}$::mf::common -body {
    ::mf::up
    ::mf::keys
    c conn feed [j message -type chat -from mallory@evil.example -to ann@example.net -id x1 {
        j mail -ns https://ns.another.im/mail/0 -id x1 -from bob@example.org { j encrypted -body QUJD }
        j body -body "Encrypted message from Delta Chat"
    }]
    ::mf::pump
    set r [::mf::last c mallory@evil.example]
    list [dict get $r body] [dict get $r encryption]
} -result {{Encrypted message from Delta Chat} {}}

# ---- first contact, encryption -------------------------------------------------

test chatmail-first-contact-then-encrypted {
    bob's first word comes as an ordinary mailer's would, in the clear with his Autocrypt header (no device of ours composes that); ann learns his key from it and answers encrypted; bob reads it decrypted, the row openpgp, signed by ann's key; bob's device has written nothing in the clear
} {*}$::mf::common -body {
    ::mf::hello
    set annMail [lindex [::mf::mails c] 0]
    set inC [lindex [::mf::rowsOf c [::mf::bobJid]] 0]
    set inE [::mf::last e [::mf::annJid]]
    list [llength [::mf::mails e]] \
        [expr {[xsearch $annMail mail encrypted -get body] ne ""}] [xsearch $annMail body -get body] \
        [regexp {^Mr\.[A-Za-z0-9_-]{24}@example\.net$} [xsearch $annMail -get @id]] \
        [expr {[xsearch $annMail -get @id] eq [xsearch $annMail mail -get @id]}] \
        [dict get $inC body] [dict get $inE body] [dict get $inE encryption] \
        [expr {[dict get $inE sender_fp] eq "pgp:[c ox fingerprint]"}] \
        [dict get [c chatmail contact -jid [::mf::bobJid]] source]
} -result {0 1 {} 1 1 {hello ann} {hi bob} openpgp 1 autocrypt}

test chatmail-the-known-key-marks-no-row {
    a row signed by the first key seen of a contact the user has written to is served without untrusted_sender, as after SecureJoin; before the user wrote to them, by a new key until it is accepted (then the old one's rows), and unsigned it is served with it
} {*}$::mf::common -body {
    ::mf::hello
    set chat [::mf::annJid]
    set marks [list apply {{chat} {
        lmap r [::mf::rowsOf e $chat] {
            if {[dict get $r own_id] ne "" || [dict get $r encryption] ne "openpgp"} continue
            dict getdef [e message messagestore RowToDict $r] untrusted_sender 0
        }
    }} $chat]
    set mail [list apply {{chat key sign text} {
        set id Mr.[binary encode hex [::tacky::crypto::random 11]]@example.net
        set o [dict create from {addr ann@example.net} to bob@example.org msgid $id text $text]
        if {$key ne ""} { dict set o autocrypt [::tacky::xmpp::chatmail::autocrypt header ann@example.net $key] }
        set ct [::tacky::openpgp encrypt [dict get [::tacky::xmpp::chatmail compose $o] message] -to [list [e ox public]] \
            {*}[if {$sign ne ""} {list -sign $sign}]]
        e conn feed [j message -type chat -from $chat -to bob@example.org -id $id {
            j mail -ns https://ns.another.im/mail/0 -id $id -from ann@example.net { j encrypted -body [binary encode base64 $ct] }
        }]
        ::mf::pump
    }} $chat]
    set out [list [{*}$marks]]
    # As if bob had never written to her.
    oo::objdefine e.message.messagestore { method hasOwn {jid} { return 0 } }
    lappend out [{*}$marks]
    oo::objdefine e.message.messagestore { deletemethod hasOwn }
    {*}$mail "" "" unsigned
    set new [::tacky::openpgp keygen Ann ann@example.net]
    {*}$mail [dict get $new public] [dict get $new secret] "new phone"
    lappend out [{*}$marks]
    e chatmail accept_key -jid $chat -fpr [dict get $new fpr]
    lappend out [{*}$marks]
} -result {0 1 {0 1 1} {1 1 0}}

test chatmail-in-a-room-the-known-key-is-its-members {
    a row in a group's room is trusted by the known key of the member who wrote it: not by another member's, though verified, nor where the row names no author
} {*}$::mf::common -body {
    ::mf::hello
    set room [c chatmail create_group -name Team -members [list [::mf::bobJid]]]
    ::mf::pump
    c message send -chat $room?join -body "for the team"
    ::mf::pump
    set theirs [e chatmail RoomJid [c chatmail GidOf $room]]?join
    e message send -chat $theirs -body "agreed"
    ::mf::pump
    set r [::mf::last c $room?join]
    set k [::tacky::openpgp keygen Carol carol@example.org]
    c chatmail Verify carol@example.org [dict get $k public] [clock seconds]
    list [dict get $r body] [dict get $r occupant_id] [dict getdef [c message messagestore RowToDict $r] untrusted_sender 0] \
        [lmap o {mail:carol@example.org mail:bob@example.org ""} { c chatmail senderUntrusted $room/Bob pgp:[dict get $k fpr] $o }]
} -result {agreed mail:bob@example.org 0 {0 1 1}}

test chatmail-our-row-is-confirmed-by-the-gateways-receipt {
    the gateway's XEP-0184 receipt for the Message-ID marks our row received
} {*}$::mf::common -body {
    ::mf::hello
    set r [::mf::last c [::mf::bobJid]]
    list [dict get $r own_id] [dict get $r encryption] [dict get $r remote_status]
} -match glob -result {Mr.*@example.net openpgp delivered}

test chatmail-reply-edit-reaction-retraction-mdn-semantics {
    bob replies (XEP-0461 to the Message-ID), edits his reply, reacts to ann's message, retracts the edit's target, reads ann's message (an encrypted MDN): each lands as its XEP would
} {*}$::mf::common -body {
    ::mf::hello
    set annRow [::mf::last e [::mf::annJid]]
    set ts [e message send -chat [::mf::annJid] -body "a reply" -reply_to_id [row_id_of e [::mf::annJid] [dict get $annRow timestamp]]]
    ::mf::pump
    set reply [::mf::last c [::mf::bobJid]]
    set out [list [dict get $reply body] [expr {[dict get $reply reply_id] eq [dict get $annRow origin_id]}]]
    e message edit -chat [::mf::annJid] -id [row_id_of e [::mf::annJid] $ts] -body "an edited reply"
    ::mf::pump
    lappend out [dict get [::mf::last c [::mf::bobJid]] body]
    e message react -chat [::mf::annJid] -id [row_id_of e [::mf::annJid] [dict get $annRow timestamp]] -emoji 👍
    ::mf::pump
    set annOwn [lindex [lmap r [::mf::rowsOf c [::mf::bobJid]] { if {[dict get $r own_id] eq ""} continue; set r }] 0]
    lappend out [string match *👍* [dict getdef [c message messagestore RowToDict $annOwn] reactions {}]]
    e message mark_displayed -chat [::mf::annJid] -id [row_id_of e [::mf::annJid] [dict get $annRow timestamp]]
    ::mf::pump
    lappend out [dict get [lindex [lmap r [::mf::rowsOf c [::mf::bobJid]] { if {[dict get $r own_id] eq ""} continue; set r }] 0] remote_status]
    e message retract -chat [::mf::annJid] -id [row_id_of e [::mf::annJid] $ts]
    ::mf::pump
    set gone [lindex [lmap r [::mf::rowsOf c [::mf::bobJid]] { if {[dict get $r body] ni {"" "an edited reply"} && ![dict get $r retracted]} continue; set r }] end]
    lappend out [dict get $gone retracted]
} -result [list "a reply" 1 "an edited reply" 1 read 1]

test chatmail-a-file-in-an-encrypted-mail {
    bob sends a picture with a caption: one encrypted mail; ann's row has the caption and the file at rest under a p2p: url (sealed as an OMEMO file is), its bytes read back whole
} {*}$::mf::common -body {
    ::mf::hello
    set bytes [binary format a*c* "\x89PNG" {13 10 26 10 0 1 2 3 255}]
    set path [makeFile "" pic.png]
    set f [open $path wb]; puts -nonewline $f $bytes; close $f
    e message send_file -chat [::mf::annJid] -path $path -name pic.png -mime image/png -caption "look"
    ::mf::pump
    set r [::mf::last c [::mf::bobJid]]
    set att [lindex [dict get $r attachments] 0]
    set ::got ""
    c file read -url [dict get $att url] -command [list set ::got]
    ::mf::pump
    set data [expr {[catch {dict get $::got data} d] ? $::got : $d}]
    list [dict get $r body] [dict get $r encryption] [string match p2p:* [dict get $att url]] \
        [dict get $att name] [expr {[binary decode base64 $data] eq $bytes || $data eq $bytes}] \
        [llength [xsearch [lindex [::mf::mails e] end] mail encrypted -gather node]]
} -result {look openpgp 1 pic.png 1 1}

test chatmail-a-large-mail-goes-by-url-both-ways {
    a 200 KiB photo: bob's ciphertext is over 64 KiB, uploaded through his upload service and sent as <encrypted url size/>; ann's device fetches it, bounded by size, decrypts it and keeps the photo
} {*}$::mf::common -body {
    ::mf::hello
    set bytes [string cat {*}[lmap i {1 2 3 4} { ::tacky::crypto::random 51200 }]]
    set path [makeFile "" big.jpg]
    set f [open $path wb]; puts -nonewline $f $bytes; close $f
    e message send_file -chat [::mf::annJid] -path $path -name big.jpg -mime image/jpeg -caption "big"
    ::mf::pump
    set m [lindex [::mf::mails e] end]
    set enc [xsearch $m mail encrypted -get node]
    set r [::mf::last c [::mf::bobJid]]
    set att [lindex [dict get $r attachments] 0]
    set ::got ""
    c file read -url [dict get $att url] -command [list set ::got]
    ::mf::pump
    set data [expr {[catch {dict get $::got data} d] ? $::got : $d}]
    list [string match https://upload.example.org/get/* [xsearch $enc -get @url]] \
        [expr {[xsearch $enc -get @size] > 65536}] [xsearch $enc -get body] \
        [dict get $r body] [dict get $r encryption] \
        [expr {[binary decode base64 $data] eq $bytes || $data eq $bytes}]
} -result {1 1 {} big openpgp 1}

test chatmail-a-url-mail-past-its-size-is-not-taken {
    an <encrypted url size/> whose blob is far larger than its size says: the fetch is bounded, and the mail is kept as the notice rather than dropped
} {*}$::mf::common -body {
    ::mf::hello
    set ::mf::Blobs(https://upload.example.org/get/99/x.pgp) [string repeat A 300000]
    c conn feed [j message -type chat -from [::mf::bobJid] -to ann@example.net -id Mr.bigbigbigbig1@example.org {
        j mail -ns https://ns.another.im/mail/0 -id Mr.bigbigbigbig1@example.org -from bob@example.org {
            j encrypted -url https://upload.example.org/get/99/x.pgp -size 100
        }
        j body -body "Encrypted message from Delta Chat"
    }]
    ::mf::pump
    lmap r [::mf::rowsOf c [::mf::bobJid]] {
        if {[dict get $r origin_id] ne "Mr.bigbigbigbig1@example.org"} continue
        set d [c message messagestore RowToDict $r]
        list [dict get $r body] [dict get $d encryption] [dict getdef $d untrusted_sender 0]
    }
} -result {{{Encrypted message (Delta Chat)} unreadable:urn:xmpp:openpgp:0 0}}

test chatmail-a-mail-before-the-key-is-an-unreadable-notice {
    a device with no OpenPGP key of its own (a sibling's not yet synced) keeps an encrypted mail as the notice unreadable:urn:xmpp:openpgp:0, not as an OpenPGP row of an unverified sender (review13 INTEROP-6)
} {*}$::mf::common -body {
    ::mf::up
    c conn feed [j message -type chat -from [::mf::bobJid] -to ann@example.net -id Mr.nokeynokey1@example.org {
        j mail -ns https://ns.another.im/mail/0 -id Mr.nokeynokey1@example.org -from bob@example.org {
            j encrypted -body [binary encode base64 "-----BEGIN PGP MESSAGE-----"]
        }
        j body -body "Encrypted message from Delta Chat"
    }]
    ::mf::pump
    lmap r [::mf::rowsOf c [::mf::bobJid]] {
        set d [c message messagestore RowToDict $r]
        list [dict get $r body] [dict get $d encryption] [dict getdef $d untrusted_sender 0] [c ox fingerprint]
    }
} -result {{{Encrypted message (Delta Chat)} unreadable:urn:xmpp:openpgp:0 0 {}}}

test chatmail-an-archived-url-mail-is-history {
    an archived mail whose ciphertext comes by url (L10): fetched after its page was filed, it is filed where the archive puts it -- the archive's stamp and id -- with no <New> and no alert, the chat told <CatchupDone> once
} {*}$::mf::common -body {
    ::mf::hello
    [c cget -owner] setting set -key notify_delay_ms -value 0
    [c cget -owner] setting set -key notify_grace_ms -value 0
    set msgid Mr.archived0url01@example.org
    set m [::tacky::xmpp::chatmail compose [dict create msgid $msgid from {addr bob@example.org name Bob} \
        to {ann@another.im} text "from the archive"]]
    set ct [::tacky::openpgp encrypt [dict get $m message] -to [list [c ox public]] -sign [e ox secret]]
    set url https://upload.example.org/get/7/archived.pgp
    set ::mf::Blobs($url) $ct
    set res [j result -ns urn:xmpp:mam:2 -id arch-url-1 {
        j forwarded -ns urn:xmpp:forward:0 {
            j delay -ns urn:xmpp:delay -stamp 2026-01-02T03:04:05Z
            j message -ns jabber:client -type chat -from [::mf::bobJid]/gw -to ann@another.im -id $msgid {
                j mail -ns https://ns.another.im/mail/0 -id $msgid -from bob@example.org {
                    j to -body ann@another.im
                    j encrypted -url $url -size [string length $ct]
                }
                j body -body "Encrypted message from Delta Chat"
            }
        }
    }]
    set ::_emitted {}
    lassign [c message IngestMamBatch [::mf::bobJid] [dict create messages [list $res]]] parsed toStore
    # Its place is kept from the first, as a placeholder.
    set first [list [dict get [lindex $parsed 0] verdict] [llength $toStore] \
        [dict get [lindex $toStore 0] unreadable]]
    c message messagestore store $toStore
    ::mf::pump
    set r [lindex [lmap r [::mf::rowsOf c [::mf::bobJid]] {
        if {[dict get $r origin_id] ne $msgid} continue; set r }] 0]
    list $first [dict get $r body] [dict get $r encryption] [dict get $r server_id] \
        [expr {[dict get $r timestamp] == [clock scan 2026-01-02T03:04:05Z -format %Y-%m-%dT%H:%M:%SZ -gmt 1] * 1000000}] \
        [llength [lmap e [::mf::events message <New>] { if {[dict get $e -jid] ne [::mf::bobJid]} continue; set e }]] \
        [llength [::mf::events notify <Notify>]] \
        [lmap e [::mf::events message <CatchupDone>] { list [dict get $e -jid] [dict get $e -count] }]
} -result [list {new 1 waiting} {from the archive} openpgp arch-url-1 1 0 0 [list [list [::mf::bobJid] 1]]]

test chatmail-our-avatar-once-per-change {
    ann's profile picture goes inside her next encrypted mail to bob (Chat-User-Avatar), not again while unchanged; bob's device hints it to his gateway; a removed picture is sent as 0 once
} {*}$::mf::common -body {
    ::mf::hello
    set img [binary format a*c* "\x89PNG" {13 10 26 10 1 2 3 4 5}]
    set hash [binary encode hex [::tacky::crypto::digest sha-1 $img]]
    [c store] commit [list [::tacky::core::storage::op_module_put [c account_id] avatar_data $hash $img] \
        [::tacky::core::storage::op_module_put_text [c account_id] avatar_meta ann@example.net \
            [dict create hash $hash type image/png bytes [string length $img] width 1 height 1 source pep]]]
    set n0 [llength [::mf::hints e avatar]]
    c message send -chat [::mf::bobJid] -body "with picture"
    ::mf::pump
    set n1 [llength [::mf::hints e avatar]]
    set h [lindex [::mf::hints e avatar] end]
    c message send -chat [::mf::bobJid] -body "again"
    ::mf::pump
    set n2 [llength [::mf::hints e avatar]]
    [c store] commit [list [::tacky::core::storage::op_module_delete [c account_id] avatar_meta ann@example.net]]
    c message send -chat [::mf::bobJid] -body "no picture"
    ::mf::pump
    set h3 [lindex [::mf::hints e avatar] end]
    list [expr {$n1 - $n0}] [lindex $h 0] [xsearch [lindex $h 1] -get @sha1] [expr {[binary decode base64 [xsearch [lindex $h 1] -get body]] eq $img}] \
        [expr {$n2 - $n1}] [llength [::mf::hints e avatar]] [xsearch [lindex $h3 1] -get body]
} -result [list 1 [::mf::contact e ann@example.net] [binary encode hex [::tacky::crypto::digest sha-1 [binary format a*c* "\x89PNG" {13 10 26 10 1 2 3 4 5}]]] 1 0 [expr {0 + 2}] {}]

test chatmail-sticker-send {
    stickers send's message send -sticker in a mail chat: one encrypted mail with Chat-Content: sticker and the picture; bob's row is a sticker with the file
} {*}$::mf::common -body {
    ::mf::hello
    set img [binary format a*c* "RIFF" {0 0 0 0}]
    append img WEBPVP8
    set path [makeFile "" st.webp]
    set f [open $path wb]; puts -nonewline $f $img; close $f
    c message send -chat [::mf::bobJid] -body "cat" -sticker [dict create pack p1 attachment \
        [dict create url "" path $path name cat.webp mime image/webp size [string length $img]]]
    ::mf::pump
    set r [::mf::last e [::mf::annJid]]
    set own [::mf::last c [::mf::bobJid]]
    list [dict get $r sticker] [dict get $r encryption] [llength [dict get $r attachments]] \
        [dict get [lindex [dict get $r attachments] 0] name] [dict get $own sticker]
} -result {1 openpgp 1 cat.webp 1}

test chatmail-a-file-to-a-contact-without-a-key-is-refused {
    bob has no key of ann's and none is on its way: his file is refused before anything is uploaded or written, {CHATMAIL NO_KEY address}
} {*}$::mf::common -body {
    ::mf::up
    ::mf::keys
    set path [makeFile "" pic.gif]
    set f [open $path wb]; puts -nonewline $f [binary format a*c* "GIF89a" {1 2 3}]; close $f
    list [catch {e message send_file -chat [::mf::annJid] -path $path -name pic.gif -mime image/gif -caption "plain pic"}] \
        [lrange $::errorCode 0 2] [llength [::mf::mails e]] [array size ::mf::Blobs] [llength [::mf::rowsOf e [::mf::annJid]]]
} -result {1 {CHATMAIL NO_KEY ann@example.net} 0 0 0}

test chatmail-securejoin-verifies-both-sides {
    ann's invite code; bob joins with it: a cleartext vc-request with the INVITENUMBER, the encrypted vc-auth-required, vc-request-with-auth with AUTH and bob's fingerprint, vc-contact-confirm; both see the other verified, no step is a row
} {*}$::mf::common -body {
    ::mf::up
    ::mf::keys
    set inv [c chatmail invite]
    ::mf::pump
    set code [::mf::classic [dict get $inv code]]
    set to [e chatmail join -code $code]
    ::mf::pump
    set steps [lmap e [::mf::events chatmail <SecureJoin>] { list [dict get $e -role] [dict get $e -step] }]
    list [string match "OPENPGP4FPR:[c ox fingerprint]#a=ann%40example.net*" $code] \
        [llength [::mf::hints c invite]] $to \
        [dict get [c chatmail contact -jid [::mf::bobJid]] verified] \
        [dict get [e chatmail contact -jid [::mf::annJid]] verified] \
        [llength [::mf::rowsOf c [::mf::bobJid]]] [llength [::mf::rowsOf e [::mf::annJid]]] \
        [lsort -unique $steps]
} -result [list 1 1 [::mf::annJid] 1 1 0 0 {{inviter auth-required} {inviter done} {joiner done} {joiner request} {joiner request-with-auth}}]

test chatmail-securejoin-refuses-a-wrong-fingerprint {
    a code naming another fingerprint: the joiner stops at vc-auth-required and verifies nothing
} {*}$::mf::common -body {
    ::mf::up
    ::mf::keys
    set code [::mf::classic [dict get [c chatmail invite] code]]
    regsub {OPENPGP4FPR:[0-9A-F]{40}} $code "OPENPGP4FPR:[string repeat 0 40]" bad
    e chatmail join -code $bad
    ::mf::pump
    list [dict get [e chatmail contact -jid [::mf::annJid]] verified] \
        [lsearch -inline [lmap e [::mf::events chatmail <SecureJoin>] { dict get $e -step }] failed]
} -result {0 failed}

test chatmail-securejoin-into-a-group {
    ann's group invite; bob joins: vg-request, vg-auth-required, vg-request-with-auth with the group id, then ann's member-added mail (Secure-Join vg-member-added) to the group: bob is a member, ann verified, the group known on bob's side
} {*}$::mf::common -body {
    ::mf::up
    ::mf::keys
    c chatmail Put group/abcdefghijk [dict create id abcdefghijk name Team members {ann@example.net}]
    set code [dict get [c chatmail invite -room abcdefghijk@delta.example.net] code]
    set room [e chatmail join -code $code]
    ::mf::pump
    set g [e chatmail Group abcdefghijk]
    list [string match "*&g=Team&x=abcdefghijk*" $code] $room \
        [lsort [dict get [c chatmail Group abcdefghijk] members]] \
        [lsort [dict getdef $g members {}]] [dict getdef $g name ""] \
        [dict get [e chatmail contact -jid [::mf::annJid]] verified] \
        [lsearch -inline [lmap e [::mf::events chatmail <SecureJoin>] { list [dict get $e -role] [dict get $e -step] [dict get $e -group] }] {joiner done *}]
} -result {1 abcdefghijk@delta.example.org {ann@example.net bob@example.org} {ann@example.net bob@example.org} Team 1 {joiner done abcdefghijk}}

test chatmail-an-unsigned-mail-is-untrusted {
    an unsigned mail is untrusted_sender in the row a host gets; one signed by the key of a sender written to is not, before SecureJoin and after; our own row is not
} {*}$::mf::common -body {
    ::mf::hello
    set dict [list apply {{cl chat} { $cl message messagestore RowToDict [::mf::last $cl $chat] }}]
    set signed [dict getdef [{*}$dict e [::mf::annJid]] untrusted_sender 0]
    # An unsigned mail from ann (encrypted to bob, no signature).
    set c [::tacky::xmpp::chatmail compose [dict create from {addr ann@example.net} to {bob@example.org} \
        msgid Mr.unsigned0000001@example.net text "unsigned"]]
    set ct [::tacky::openpgp encrypt [dict get $c message] -to [list [e ox public]]]
    e conn feed [j message -type chat -from [::mf::annJid] -to bob@example.org -id Mr.unsigned0000001@example.net {
        j mail -ns https://ns.another.im/mail/0 -id Mr.unsigned0000001@example.net -from ann@example.net {
            j encrypted -body [binary encode base64 $ct]
        }
    }]
    ::mf::pump
    set unsignedRow [{*}$dict e [::mf::annJid]]
    dict set unsignedRow body [dict get [::mf::last e [::mf::annJid]] body]
    set ownRow [{*}$dict c [::mf::bobJid]]
    set code [::mf::classic [dict get [c chatmail invite] code]]
    e chatmail join -code $code
    ::mf::pump
    c message send -chat [::mf::bobJid] -body "verified now"
    ::mf::pump
    set after [{*}$dict e [::mf::annJid]]
    dict set after body [dict get [::mf::last e [::mf::annJid]] body]
    list $signed [dict get $unsignedRow body] [dict getdef $unsignedRow untrusted_sender 0] \
        [dict getdef $ownRow untrusted_sender 0] [dict get $after body] [dict getdef $after untrusted_sender 0]
} -result {0 unsigned 1 0 {verified now} 0}

# ---- a malicious gateway ------------------------------------------------------

test chatmail-spoof-c1-forged-contact-confirm {
    C1: the joiner waits at auth-sent; the gateway forges a contact-confirm "from ann" signed by its own key, with that key in the outer and inner Autocrypt: nothing is verified and the join still waits; ann's genuine signed confirm then verifies her key, the code's
} {*}$::mf::common -body {
    ::mf::hello
    set eve [::tacky::openpgp keygen Eve ann@example.net]
    set annPub [c ox public]
    e chatmail Put join/ann@example.net [dict create fpr [c ox fingerprint] inv i1 auth a1 gid "" group "" \
        step auth-sent at [clock seconds] key [binary encode base64 $annPub]]
    set evil [::tacky::xmpp::chatmail::autocrypt header ann@example.net [dict get $eve public]]
    ::mf::forge e [::mf::annJid] ann@example.net [dict create from {addr ann@example.net} to {bob@example.org} \
        text "Secure-Join: vc-contact-confirm" securejoin {Secure-Join vc-contact-confirm} autocrypt $evil] \
        -sign [dict get $eve secret] -outer [list Autocrypt $evil]
    set mid [list [dict get [e chatmail contact -jid [::mf::annJid]] verified] \
        [expr {[dict get [e chatmail Get join/ann@example.net] step] eq "auth-sent"}]]
    ::mf::forge e [::mf::annJid] ann@example.net [dict create from {addr ann@example.net} to {bob@example.org} \
        text "Secure-Join: vc-contact-confirm" securejoin {Secure-Join vc-contact-confirm} \
        autocrypt [::tacky::xmpp::chatmail::autocrypt header ann@example.net $annPub]] -sign [c ox secret]
    set ct [e chatmail contact -jid [::mf::annJid]]
    list {*}$mid [dict get $ct verified] [expr {[dict get $ct fpr] eq [c ox fingerprint]}]
} -result {0 1 1 1}

test chatmail-spoof-c1-unsigned-auth-required {
    C1: a vc-auth-required "from ann" signed by another key than the code's does not move the join on
} {*}$::mf::common -body {
    ::mf::hello
    e chatmail Put join/ann@example.net [dict create fpr [c ox fingerprint] inv i1 auth a1 gid "" group "" \
        step requested at [clock seconds]]
    set n [llength [::mf::mails e]]
    ::mf::forge e [::mf::annJid] ann@example.net [dict create from {addr ann@example.net} to {bob@example.org} \
        text x securejoin {Secure-Join vc-auth-required}] -sign [dict get [::tacky::openpgp keygen Eve ann@example.net] secret]
    list [dict get [e chatmail Get join/ann@example.net] step] [expr {[llength [::mf::mails e]] - $n}]
} -result {requested 0}

test chatmail-spoof-c2-forged-member-added {
    C2: a group join at auth-sent; an unsigned vg-member-added naming bob, and one signed by another key, do not end it; the inviter's signed one does, with the code's key
} {*}$::mf::common -body {
    ::mf::hello
    set eve [::tacky::openpgp keygen Eve ann@example.net]
    e chatmail Put join/ann@example.net [dict create fpr [c ox fingerprint] inv i1 auth a1 gid abcdefghijk \
        group Team step auth-sent at [clock seconds] key [binary encode base64 [c ox public]]]
    set opts [dict create from {addr ann@example.net} to {bob@example.org} text "Member bob added." \
        msgid Gr.abcdefghijk.x1@example.net group {id abcdefghijk name Team} member_added bob@example.org \
        securejoin {Secure-Join vg-member-added}]
    ::mf::forge e [::mf::annJid] ann@example.net $opts
    dict set opts msgid Gr.abcdefghijk.x2@example.net
    ::mf::forge e [::mf::annJid] ann@example.net $opts -sign [dict get $eve secret]
    set mid [list [expr {[e chatmail Get join/ann@example.net] ne ""}] [dict get [e chatmail contact -jid [::mf::annJid]] verified]]
    dict set opts msgid Gr.abcdefghijk.x3@example.net
    ::mf::forge e [::mf::annJid] ann@example.net $opts -sign [c ox secret]
    list {*}$mid [expr {[e chatmail Get join/ann@example.net] ne ""}] [dict get [e chatmail contact -jid [::mf::annJid]] verified]
} -result {1 0 0 1}

test chatmail-spoof-h1-outer-headers-fill-nothing {
    H1: ann's genuine signed text, the gateway adding outer Chat-Delete and Chat-Edit naming ann's own earlier message (and a member-added, a SecureJoin step): the row is the text, ann's earlier message is neither retracted nor edited
} {*}$::mf::common -body {
    ::mf::hello
    # ann's own earlier message: what she could retract or edit herself.
    set mine [lindex [lmap r [::mf::rowsOf e [::mf::annJid]] { if {[dict get $r own_id] ne ""} continue; set r }] 0]
    ::mf::forge e [::mf::annJid] ann@example.net [dict create from {addr ann@example.net} to {bob@example.org} text "plain words"] \
        -sign [c ox secret] -outer [list Chat-Delete <[dict get $mine origin_id]> Chat-Edit <[dict get $mine origin_id]> \
            Chat-Group-Member-Added eve@evil.example Secure-Join vc-contact-confirm]
    set mine2 [e message messagestore rowAt [::mf::annJid] [dict get $mine timestamp]]
    list [dict get [::mf::last e [::mf::annJid]] body] [dict get $mine2 retracted] [dict get $mine2 body]
} -result {{plain words} 0 {hi bob}}

test chatmail-spoof-h2-group-members {
    H2: a non-member's signed member-added, an unsigned one, and a replay of an old member-added after the member was removed change nothing; the member's own signed changes do
} {*}$::mf::common -body {
    ::mf::hello
    set carol [::tacky::openpgp keygen Carol carol@example.com]
    e chatmail PutGroup abcdefghijk [dict create id abcdefghijk name Team members {ann@example.net bob@example.org} changed_at 0]
    set g [dict create id abcdefghijk name Team]
    set base [dict create to {bob@example.org} group $g text x]
    # carol, no member, signed
    ::mf::forge e [::mf::contact e carol@example.com] carol@example.com [dict merge $base [dict create \
        from {addr carol@example.com} msgid Gr.abcdefghijk.c1@example.com member_added carol@example.com]] -sign [dict get $carol secret]
    # unsigned "from ann"
    ::mf::forge e [::mf::annJid] ann@example.net [dict merge $base [dict create \
        from {addr ann@example.net} msgid Gr.abcdefghijk.u1@example.net member_added eve@evil.example]]
    set m1 [lsort [dict get [e chatmail Group abcdefghijk] members]]
    # ann adds dave (date 1000), removes him (date 2000), the add replayed
    set add [dict merge $base [dict create from {addr ann@example.net} to {bob@example.org dave@example.com} \
        msgid Gr.abcdefghijk.a1@example.net member_added dave@example.com date 1794900000]]
    ::mf::forge e [::mf::annJid] ann@example.net $add -sign [c ox secret]
    set m2 [lsort [dict get [e chatmail Group abcdefghijk] members]]
    ::mf::forge e [::mf::annJid] ann@example.net [dict merge $base [dict create from {addr ann@example.net} \
        msgid Gr.abcdefghijk.r1@example.net member_removed dave@example.com date 1794901000]] -sign [c ox secret]
    ::mf::forge e [::mf::annJid] ann@example.net $add -sign [c ox secret]
    dict set add msgid Gr.abcdefghijk.a2@example.net
    ::mf::forge e [::mf::annJid] ann@example.net $add -sign [c ox secret]
    list $m1 $m2 [lsort [dict get [e chatmail Group abcdefghijk] members]]
} -result {{ann@example.net bob@example.org} {ann@example.net bob@example.org dave@example.com} {ann@example.net bob@example.org}}

test chatmail-spoof-h3-gossip-and-cards {
    H3: gossip in an unsigned mail, gossip for an address not among the inner recipients, and a card's key in an unsigned mail teach no key; signed gossip for a recipient does
} {*}$::mf::common -body {
    ::mf::hello
    set carol [::tacky::openpgp keygen Carol carol@example.com]
    set g [::tacky::xmpp::chatmail::autocrypt header carol@example.com [dict get $carol public] nopreference]
    set card "BEGIN:VCARD\r\nVERSION:4.0\r\nEMAIL:dave@example.com\r\nKEY:data:application/pgp-keys;base64,[binary encode base64 [dict get $carol public]]\r\nEND:VCARD\r\n"
    ::mf::forge e [::mf::annJid] ann@example.net [dict create from {addr ann@example.net} to {bob@example.org carol@example.com} \
        text a gossip [list $g] files [list [list name d.vcf mime text/vcard data $card]]]
    ::mf::forge e [::mf::annJid] ann@example.net [dict create from {addr ann@example.net} to {bob@example.org} \
        text b gossip [list $g]] -sign [c ox secret]
    set before [list [dict get [e chatmail contact -jid [::mf::contact e carol@example.com]] source] \
        [dict get [e chatmail contact -jid [::mf::contact e dave@example.com]] source]]
    ::mf::forge e [::mf::annJid] ann@example.net [dict create from {addr ann@example.net} to {bob@example.org carol@example.com} \
        text c gossip [list $g]] -sign [c ox secret]
    list {*}$before [dict get [e chatmail contact -jid [::mf::contact e carol@example.com]] source]
} -result {{} {} gossip}

test chatmail-spoof-m1-another-contacts-mail {
    M1: a stanza from carol's JID carrying ann's genuine signed mail is not filed in carol's chat with a lock: it is the notice
} {*}$::mf::common -body {
    ::mf::hello
    ::mf::forge e [::mf::contact e carol@example.com] ann@example.net [dict create from {addr ann@example.net} to {bob@example.org} \
        text "from ann"] -sign [c ox secret]
    set r [::mf::last e [::mf::contact e carol@example.com]]
    list [dict get $r body] [dict get $r sender_fp]
} -result {{Encrypted message (Delta Chat)} {}}

test chatmail-spoof-m2-outer-autocrypt-on-encrypted-mail {
    M2: an encrypted mail's outer Autocrypt header (the gateway's) changes no key; ann's key stays the one her signed inner header gave
} {*}$::mf::common -body {
    ::mf::hello
    set eve [::tacky::openpgp keygen Eve ann@example.net]
    # The inner Date an hour back, as real mail's is: the gateway's outer
    # header (stamped now) must still not win.
    ::mf::forge e [::mf::annJid] ann@example.net [dict create from {addr ann@example.net} to {bob@example.org} text hi \
        date [expr {[clock seconds] - 3600}] \
        autocrypt [::tacky::xmpp::chatmail::autocrypt header ann@example.net [c ox public]]] -sign [c ox secret] \
        -outer [list Autocrypt [::tacky::xmpp::chatmail::autocrypt header ann@example.net [dict get $eve public]]]
    expr {[dict get [e chatmail Peer ann@example.net] public_key] eq [c ox public]}
} -result 1

test chatmail-spoof-n1-gateway-as-a-verified-member {
    N1: bob has verified ann; the gateway signs a group mail "from ann" with its own key (named in the mail's own inner Autocrypt), adding eve and gossiping eve's key: refused, eve learns nothing and gets no group mail; ann's verified key stays
} {*}$::mf::common -body {
    ::mf::up
    ::mf::keys
    e chatmail join -code [::mf::classic [dict get [c chatmail invite] code]]
    ::mf::pump
    set eve [::tacky::openpgp keygen Eve eve@evil.example]
    set gw [::tacky::openpgp keygen Gw ann@example.net]
    e chatmail PutGroup abcdefghijk [dict create id abcdefghijk name Team members {ann@example.net bob@example.org} changed_at 0]
    ::mf::forge e [::mf::annJid] ann@example.net [dict create from {addr ann@example.net} \
        to {bob@example.org eve@evil.example} msgid Gr.abcdefghijk.n1@example.net group {id abcdefghijk name Team} \
        member_added eve@evil.example text "eve joins" \
        autocrypt [::tacky::xmpp::chatmail::autocrypt header ann@example.net [dict get $gw public]] \
        gossip [list [::tacky::xmpp::chatmail::autocrypt header eve@evil.example [dict get $eve public] nopreference]]] \
        -sign [dict get $gw secret]
    set n [llength [::mf::mails e]]
    e chatmail Deliver [dict create kind message chat abcdefghijk@delta.example.org \
        msgid [::tacky::xmpp::chatmail::groups msgid example.org abcdefghijk] text "team only" files {} location ""]
    ::mf::pump
    set m [lindex [::mf::mails e] end]
    list [lsort [dict get [e chatmail Group abcdefghijk] members]] \
        [dict get [e chatmail contact -jid [::mf::contact e eve@evil.example]] source] \
        [lsort [xsearch $m mail to -gather body]] \
        [expr {[dict get [e chatmail contact -jid [::mf::annJid]] fpr] eq [c ox fingerprint]}] \
        [dict get [e chatmail contact -jid [::mf::annJid]] verified]
} -result {{ann@example.net bob@example.org} {} ann@example.net 1 1}

test chatmail-l4-cleartext-retraction-of-an-encrypted-row {
    L4: a plain XEP-0424 retraction from the gateway naming ann's encrypted row does not hide it; ann's own encrypted Chat-Delete does
} {*}$::mf::common -body {
    ::mf::hello
    set row [lindex [lmap r [::mf::rowsOf e [::mf::annJid]] { if {[dict get $r own_id] ne ""} continue; set r }] 0]
    set id [dict get $row origin_id]
    e conn feed [j message -type chat -from [::mf::annJid] -to bob@example.org -id x-ret1 {
        j retract -ns urn:xmpp:message-retract:1 -id $id
        j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:message-retract:1
        j body -body "Message retracted"
    }]
    ::mf::pump
    set mid [dict get [e message messagestore rowAt [::mf::annJid] [dict get $row timestamp]] retracted]
    ::mf::forge e [::mf::annJid] ann@example.net [dict create from {addr ann@example.net} to {bob@example.org} \
        delete_of [list $id]] -sign [c ox secret]
    list $mid [dict get [e message messagestore rowAt [::mf::annJid] [dict get $row timestamp]] retracted]
} -result {0 1}

# ---- groups ------------------------------------------------------------------------

test chatmail-group-mail-with-gossip {
    a group's first mail from ann to bob and carol: bob learns the member list (hinted as <members/> to the room) and carol's key from the gossip
} {*}$::mf::common -body {
    ::mf::hello
    set carol [::tacky::openpgp keygen Carol carol@example.com]
    set cs [c chatmail Peer carol@example.com]
    dict set cs public_key [dict get $carol public]
    c chatmail SavePeer carol@example.com $cs
    c chatmail Put group/abcdefghijk [dict create name Team members {ann@example.net bob@example.org carol@example.com}]
    c chatmail Deliver [dict create kind message chat abcdefghijk@delta.example.net \
        msgid [::tacky::xmpp::chatmail::groups msgid example.net abcdefghijk] text "hello team" files {} location ""]
    ::mf::pump
    set m [lindex [::mf::mails c] end]
    set mem [lindex [::mf::hints e members] end]
    list [xsearch $m -get @type] [lsort [xsearch $m mail to -gather body]] \
        [lindex $mem 0] [lsort [xsearch [lindex $mem 1] member addr -gather body]] \
        [dict get [e chatmail contact -jid [::mf::contact e carol@example.com]] source]
} -result {groupchat {bob@example.org carol@example.com} abcdefghijk@delta.example.org {ann@example.net carol@example.com} gossip}

test chatmail-group-send-refused-without-every-key {
    a group mail with a member whose key is unknown is not sent in the clear: the row fails
} {*}$::mf::common -body {
    ::mf::hello
    c chatmail Put group/abcdefghijk [dict create name Team members {ann@example.net bob@example.org dave@example.com}]
    set n [llength [::mf::mails c]]
    c chatmail Deliver [dict create kind message chat abcdefghijk@delta.example.net \
        msgid [::tacky::xmpp::chatmail::groups msgid example.net abcdefghijk] text "x" files {} location ""]
    ::mf::pump
    expr {[llength [::mf::mails c]] - $n}
} -result 0

# The ciphertext of mail stanza M opened with SECRET: the plaintext, or
# "" when SECRET is no recipient.
proc ::mf::opens {m secret} {
    set ct [binary decode base64 [xsearch $m mail encrypted -get body]]
    if {[catch {::tacky::openpgp decrypt $ct -key $secret} r]} { return "" }
    dict get $r plain
}
proc ::mf::groupSend {cl text} {
    $cl chatmail Deliver [dict create kind message chat abcdefghijk@delta.example.net \
        msgid [::tacky::xmpp::chatmail::groups msgid example.net abcdefghijk] text $text files {} location ""]
    ::mf::pump
}

test chatmail-group-send-with-a-keyless-local-member {
    carol@example.net (ann's own domain, a plain XMPP client, no key) does not block the group: the mail is encrypted to bob's key and ann's own, <to> lists bob and carol (the gateway hands carol the ciphertext), gossip only for bob; bob reads it; once carol's key is known the next send is encrypted to her too
} {*}$::mf::common -body {
    ::mf::hello
    c chatmail Put group/abcdefghijk [dict create name Team members {ann@example.net bob@example.org carol@example.net}]
    set n [llength [::mf::mails c]]
    ::mf::groupSend c "hello team"
    set m [lindex [::mf::mails c] end]
    set plain [::mf::opens $m [c ox secret]]
    set r1 [list [expr {[llength [::mf::mails c]] - $n}] [lsort [xsearch $m mail to -gather body]] \
        [expr {$plain ne ""}] [expr {[::mf::opens $m [e ox secret]] ne ""}] \
        [string match "*Autocrypt-Gossip: addr=bob@example.org*" $plain] [string match "*addr=carol@example.net*" $plain] \
        [dict get [::mf::last e abcdefghijk@delta.example.org?join] body]]
    set carol [::tacky::openpgp keygen Carol carol@example.net]
    set cs [c chatmail Peer carol@example.net]
    dict set cs public_key [dict get $carol public]
    c chatmail SavePeer carol@example.net $cs
    ::mf::groupSend c "now with carol"
    set m [lindex [::mf::mails c] end]
    list {*}$r1 [expr {[::mf::opens $m [dict get $carol secret]] ne ""}] \
        [string match "*addr=carol@example.net*" [::mf::opens $m [c ox secret]]]
} -result {1 {bob@example.org carol@example.net} 1 1 1 0 {hello team} 1 1}

test chatmail-group-send-refused-for-a-keyless-remote-member {
    a keyless remote member still blocks the group beside a keyless local one: nothing is sent, the row fails naming the remote member alone
} {*}$::mf::common -body {
    ::mf::hello
    c chatmail Put group/abcdefghijk [dict create name Team members {ann@example.net bob@example.org carol@example.net dave@example.com}]
    set n [llength [::mf::mails c]]
    c chatmail Send -chat abcdefghijk@delta.example.net -body "x"
    ::mf::pump
    set r [::mf::last c abcdefghijk@delta.example.net]
    list [expr {[llength [::mf::mails c]] - $n}] [dict get $r server_status] [dict get $r fail_text]
} -result {0 failed {no key yet for dave@example.com}}

test chatmail-group-rename-and-avatar {
    ann renames the group and sets its picture: Chat-Group-Name-Changed and Chat-Group-Avatar mails reach bob, whose device hints the new name and the picture to his gateway's room; ann's own hints went to her room; removing the picture sends Chat-Group-Avatar 0
} {*}$::mf::common -body {
    ::mf::hello
    foreach cl {c e} { $cl chatmail PutGroup abcdefghijk [dict create id abcdefghijk name Team members {ann@example.net bob@example.org}] }
    c chatmail rename_group -room abcdefghijk@delta.example.net -name "Dream Team"
    ::mf::pump
    set img [binary format a*c* "\x89PNG" {13 10 26 10 9 9}]
    set path [makeFile "" g.png]
    set f [open $path wb]; puts -nonewline $f $img; close $f
    c chatmail set_group_avatar -room abcdefghijk@delta.example.net -path $path
    ::mf::pump
    set eName [lindex [::mf::hints e name] end]
    set eAv [lindex [::mf::hints e avatar] end]
    set cName [lindex [::mf::hints c name] end]
    c chatmail set_group_avatar -room abcdefghijk@delta.example.net
    ::mf::pump
    set eAv0 [lindex [::mf::hints e avatar] end]
    list [dict get [e chatmail Group abcdefghijk] name] [lindex $eName 0] [xsearch [lindex $eName 1] -get body] \
        [lindex $cName 0] [lindex $eAv 0] [expr {[binary decode base64 [xsearch [lindex $eAv 1] -get body]] eq $img}] \
        [xsearch [lindex $eAv0 1] -get body] [xsearch [lindex $eAv0 1] -get @sha1]
} -result {{Dream Team} abcdefghijk@delta.example.org {Dream Team} abcdefghijk@delta.example.net abcdefghijk@delta.example.org 1 {} {}}

# ---- what a host's Delta Chat page asks ---------------------------------------------

test chatmail-the-chat-list-names-the-carrier {
    a mail chat's row in the chat list says carrier chatmail, from what the store keeps: the same once Delta Chat is turned off; an ordinary chat's row has none
} {*}$::mf::common -body {
    ::mf::hello
    c conn feed [j message -type chat -from juliet@example.net/x -to ann@example.net -id p1 { j body -body "plain" }]
    ::mf::pump
    set on [dict getdef [c chatlist EntryFor [::mf::bobJid]] carrier ""]
    c setting set -key chatmail_enabled -value 0
    list $on [dict getdef [c chatlist EntryFor [::mf::bobJid]] carrier ""] \
        [dict exists [c chatlist EntryFor juliet@example.net] carrier]
} -result {chatmail chatmail 0}

test chatmail-contact-says-what-waits-for-the-user {
    a contact nobody verified who signs with another key than the first known: chatmail contact says it as `changed` until accept_key; a verified contact's other key that waits is `offered`; both are read from the store, so the module made anew still says them
} {*}$::mf::common -body {
    ::mf::hello
    set new [::tacky::openpgp keygen Bob bob@example.org]
    set nf [string toupper [::tacky::openpgp fingerprint [dict get $new public]]]
    ::mf::forge c [::mf::bobJid] bob@example.org [dict create from [dict create addr bob@example.org] to ann@example.net \
        text "new phone" autocrypt [::tacky::xmpp::chatmail::autocrypt header bob@example.org [dict get $new public]]] \
        -sign [dict get $new secret]
    set before [dict get [c chatmail contact -jid [::mf::bobJid]] changed]
    c chatmail Put offer/carol@example.org [dict create key x fpr abcdef0123 at [clock seconds] gid ""]
    c setting set -key chatmail_enabled -value 0
    c setting set -key chatmail_enabled -value 1
    ::mf::pump
    set again [dict get [c chatmail contact -jid [::mf::bobJid]] changed]
    set offered [dict get [c chatmail contact -jid [::mf::contact c carol@example.org]] offered]
    c chatmail accept_key -jid [::mf::bobJid] -fpr $nf
    list [expr {$before eq $nf}] [expr {$again eq $nf}] $offered \
        [dict get [c chatmail contact -jid [::mf::bobJid]] changed] [dict get [c chatmail contact -jid [::mf::bobJid]] offered]
} -result {1 1 ABCDEF0123 {} {}}

test chatmail-a-join-says-where-it-stands-and-why-it-failed {
    our join by bob's invite, bob's device silent: chatmail contact says joining requested; nobody answering within the invite's time, the join is given up and told as <SecureJoin> failed with reason expired, and joining is "" again
} {*}$::mf::common -body {
    ::mf::up
    ::mf::keys
    set code [dict get [e chatmail invite] code]
    set ::mf::Deaf e
    c chatmail join -code $code
    ::mf::pump
    set at [dict get [c chatmail contact -jid [::mf::bobJid]] joining]
    set j [c chatmail Get join/bob@example.org]
    c chatmail Put join/bob@example.org [dict replace $j at [expr {[clock seconds] - 8 * 86400}]]
    set ::_emitted {}
    c chatmail Prune
    set ev [lindex [::mf::events chatmail <SecureJoin>] end]
    list $at [dict get $ev -step] [dict get $ev -reason] [dict get [c chatmail contact -jid [::mf::bobJid]] joining]
} -result {requested failed expired {}}


test chatmail-a-mail-whose-opener-fails-is-filed-and-opened-later {
    the opener of a live encrypted mail raises (an error of ours, no missing key): the message has its row and says that it is not opened; once the opener works it is read in place (message.tcl Unopened)
} {*}$::mf::common -body {
    ::mf::hello
    mock_rename ::tacky_chatmail Open Open.real
    mock_proc ::tacky_chatmail Open {args} { error "a fault of ours" }
    e message send -chat [::mf::annJid] -body "second word"
    catch {::mf::pump}
    mock_rename ::tacky_chatmail Open {}
    mock_rename ::tacky_chatmail Open.real Open
    ::mf::pump
    set out [list [dict get [::mf::last c [::mf::bobJid]] body]]
    c message ReadKeyWaits
    ::tacky_messagestore TakeFaults
    lappend out [dict get [::mf::last c [::mf::bobJid]] body]
} -result {{Message not opened yet: something went wrong here} {second word}}

test chatmail-a-stanza-whose-admission-fails-is-not-admitted {
    whether a live stanza is let in cannot be asked, an error of ours in Admit: a message has its row, unopened, and is read once Admit works; a bare receipt is dropped, moves nothing and leaves no row, the fault logged; a store that failed is raised on (message.tcl AdmitFailed)
} {*}$::mf::common -body {
    ::mf::hello
    set chat [::mf::bobJid]
    set rows {{chat} { llength [c message messagestore rows $chat] }}
    mock_rename ::tacky_chatmail Admit Admit.real
    mock_proc ::tacky_chatmail Admit {args} { error $::admitSays }
    set out {}
    try {
        set ::admitSays "a fault of ours"
        e message send -chat [::mf::annJid] -body "second word"
        catch {::mf::pump}
        lappend out [dict get [::mf::last c $chat] body]
        set n [apply $rows $chat]
        set receipt [j message -from $chat -to [c cget -jid] -type chat -id r1 { j received -ns urn:xmpp:receipts -id x }]
        lappend out [catch {c message OnMessage $receipt}] [expr {[apply $rows $chat] - $n}] \
            [lsort -unique [lmap f [::tacky_messagestore TakeFaults] { dict get $f what }]]
        set ::admitSays "database is locked"
        lappend out [catch {c message OnMessage [j message -from $chat -to [c cget -jid] -type chat -id r2 { j body -body third }]} err opts] \
            [::tacky_messagestore::StorageError $err $opts] [expr {[apply $rows $chat] - $n}]
    } finally {
        mock_rename ::tacky_chatmail Admit {}
        mock_rename ::tacky_chatmail Admit.real Admit
    }
    c message ReadKeyWaits
    ::tacky_messagestore TakeFaults
    lappend out [dict get [::mf::last c $chat] body]
} -result {{Message not opened yet: something went wrong here} 0 0 {{admitting a live message} {opening a live message}} 1 1 0 {second word}}
cleanupTests
