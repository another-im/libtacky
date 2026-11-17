# tacky_ox and tacky_chatmail (tacky/xmpp/modules/ox.tcl, chatmail.tcl): the
# account's OpenPGP key in PEP (XEP-0373) and its backup, and Delta Chat
# through a mail gateway (urn:tacky:mail:0, docs/protocol/mail-0.md), on the
# fixture of mail_fixture.tcl: ann@another.im (c) and bob@example.org (e),
# two scripted servers and gateways relaying each other's mail. The first
# contact in the clear with Autocrypt, encrypted mail both ways into the
# ordinary store, replies, edits, reactions, retractions and receipts with
# their XEP semantics, SecureJoin between the two accounts, a group with
# gossip, the gateway rule, the discovery.
# protocols: openpgp
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::mailfixture

set ::mf::common [::mf::makeEnv]

proc ::mf::bobJid {} { ::mf::contact c bob@example.org }
proc ::mf::annJid {} { ::mf::contact e ann@another.im }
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
    e message send -chat [::mf::annJid] -body "hello ann"
    ::mf::pump
    c message send -chat [::mf::bobJid] -body "hi bob"
    ::mf::pump
}

# ---- ox -------------------------------------------------------------------------

test ox-ensure-makes-and-publishes-the-key \
    {ox ensure: a key made, the per-key node and the list node published open (XEP-0373 4.1, 4.2), the gateway told <key/>, status ready; ensure again is the same key} \
    {*}$::mf::common -body {
        ::mf::up c
        ::mf::keys
        set fpr $::mf::got(c)
        set list [lindex [dict get $::mf::Pep ann@another.im urn:xmpp:openpgp:0:public-keys] 1]
        set again ""
        c ox ensure [list set ::again]
        ::mf::pump
        list [regexp {^[0-9A-F]{40}$} $fpr] [expr {[xsearch $list public-keys-list pubkey-metadata -get @v4-fingerprint] eq $fpr}] \
            [expr {[::mf::pubkeyOf ann@another.im] eq [c ox public]}] \
            [llength [::mf::hints c key]] [dict get [c ox status] state] [expr {$::again eq $fpr}]
    } -result {1 1 1 1 ready 1}

test ox-ensure-refuses-a-second-key {
    a device without the secret whose PEP lists a key makes none: ensure is refused, status elsewhere
} {*}$::mf::common -body {
    ::mf::up c
    dict set ::mf::Pep ann@another.im urn:xmpp:openpgp:0:public-keys [list current \
        [j item -id current { j public-keys-list -ns urn:xmpp:openpgp:0 { j pubkey-metadata -v4-fingerprint [string repeat AB 20] -date 2026-01-01T00:00:00Z } }]]
    c ox OnReady
    ::mf::pump
    set ::err ""
    c ox ensure [list set ::ok] [list set ::err]
    ::mf::pump
    list [string match "*on another device*" $::err] [dict get [c ox status] state] [c ox fingerprint]
} -result {1 elsewhere {}}

test ox-backup-and-restore {
    backup: the secret key under a 24-character code on the 5 node, whitelist; a fresh device restores it with the code, a wrong code is refused
} {*}$::mf::common -body {
    ::mf::up c
    ::mf::keys
    set fpr [c ox fingerprint]
    set ::b ""
    c ox backup -command [list set ::b]
    ::mf::pump
    set code [dict get $::b code]
    # The key gone from this device, as on a new one.
    [c store] commit [list [::tacky::core::storage::op_module_delete [c account_id] ox key]]
    c ox Load
    set ::werr ""
    c ox restore -code AAAA-AAAA-AAAA-AAAA-AAAA-AAAA -command [list set ::wok] -onerror [list set ::werr]
    ::mf::pump
    set ::r ""
    c ox restore -code [string tolower $code] -command [list set ::r]
    ::mf::pump
    list [regexp {^([1-9A-NP-Z]{4}-){5}[1-9A-NP-Z]{4}$} $code] [expr {$::werr ne ""}] \
        [expr {$::r eq $fpr}] [expr {[c ox fingerprint] eq $fpr}] [dict get [c ox status] state] \
        [dict exists $::mf::Pep ann@another.im urn:xmpp:openpgp:0:secret-key]
} -result {1 1 1 1 ready 1}

# ---- discovery and the gateway rule ------------------------------------------

test chatmail-advertises-and-finds-the-gateway {
    urn:tacky:mail:0 in our caps (mail_enabled unset), out at 0; the server's gateway is found; its contacts are mail chats, other JIDs not
} {*}$::mf::common -body {
    ::mf::up c
    set on [expr {"urn:tacky:mail:0" in [dict get [c caps own] features]}]
    [c cget -owner] setting set -key mail_enabled -value 0
    c chatmail OnSetting mail_enabled 0
    set off [expr {"urn:tacky:mail:0" in [dict get [c caps own] features]}]
    [c cget -owner] setting set -key mail_enabled -value ""
    c chatmail OnSetting mail_enabled ""
    list $on $off [c chatmail IsMailChat [::mf::bobJid]] [c chatmail IsMailChat juliet@capulet.lit] \
        [c chatmail AddrOf [::mf::bobJid]] [c chatmail GidOf abcdefghijk@delta.another.im]
} -result {1 0 1 0 bob@example.org abcdefghijk}

test chatmail-a-mail-from-no-gateway-is-an-ordinary-message {
    a <mail/> with <encrypted/> from a domain that is no gateway of ours is not opened: the body is stored as any message's
} {*}$::mf::common -body {
    ::mf::up
    ::mf::keys
    c conn feed [j message -type chat -from mallory@evil.example -to ann@another.im -id x1 {
        j mail -ns urn:tacky:mail:0 -id x1 -from bob@example.org { j encrypted -body QUJD }
        j body -body "Encrypted message from Delta Chat"
    }]
    ::mf::pump
    set r [::mf::last c mallory@evil.example]
    list [dict get $r body] [dict get $r encryption]
} -result {{Encrypted message from Delta Chat} {}}

# ---- first contact, encryption -------------------------------------------------

test chatmail-first-contact-in-the-clear-then-encrypted {
    bob (no key of ann's) writes in the clear with <mime> and a body; ann learns his key from the gateway's Autocrypt and answers encrypted; bob reads it decrypted, the row openpgp, signed by ann's key
} {*}$::mf::common -body {
    ::mf::hello
    set bobMail [lindex [::mf::mails e] 0]
    set annMail [lindex [::mf::mails c] 0]
    set inC [lindex [::mf::rowsOf c [::mf::bobJid]] 0]
    set inE [::mf::last e [::mf::annJid]]
    list [expr {[xsearch $bobMail mail mime -get body] ne ""}] [xsearch $bobMail body -get body] \
        [expr {[xsearch $annMail mail encrypted -get body] ne ""}] [xsearch $annMail body -get body] \
        [regexp {^Mr\.[A-Za-z0-9_-]{24}@another\.im$} [xsearch $annMail -get @id]] \
        [expr {[xsearch $annMail -get @id] eq [xsearch $annMail mail -get @id]}] \
        [dict get $inC body] [dict get $inE body] [dict get $inE encryption] \
        [expr {[dict get $inE sender_fp] eq "pgp:[c ox fingerprint]"}] \
        [dict get [c chatmail contact -jid [::mf::bobJid]] source]
} -result {1 {hello ann} 1 {} 1 1 {hello ann} {hi bob} openpgp 1 autocrypt}

test chatmail-a-key-not-verified-by-securejoin-marks-the-row {
    a row of an encrypted mail signed by a key bob only learned from Autocrypt is served untrusted_sender 1 (RowToDict); once SecureJoin verified ann the same row is not (review r13p2 M4)
} {*}$::mf::common -body {
    ::mf::hello
    set chat [::mf::annJid]
    set ts [dict get [::mf::last e $chat] timestamp]
    set before [lindex [e message messagestore get ids $chat [list $ts]] 0]
    set code [dict get [c chatmail invite] code]
    ::mf::pump
    e chatmail join -code $code
    ::mf::pump
    set after [lindex [e message messagestore get ids $chat [list $ts]] 0]
    list [dict get $before encryption] [dict getdef $before untrusted_sender 0] \
        [dict get [e chatmail contact -jid $chat] verified] [dict getdef $after untrusted_sender 0]
} -result {openpgp 1 1 0}

test chatmail-our-row-is-confirmed-by-the-gateways-receipt {
    the gateway's XEP-0184 receipt for the Message-ID marks our row received
} {*}$::mf::common -body {
    ::mf::hello
    set r [::mf::last c [::mf::bobJid]]
    list [dict get $r own_id] [dict get $r encryption] [dict get $r remote_status]
} -match glob -result {Mr.*@another.im openpgp delivered}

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
    c conn feed [j message -type chat -from [::mf::bobJid] -to ann@another.im -id Mr.bigbigbigbig1@example.org {
        j mail -ns urn:tacky:mail:0 -id Mr.bigbigbigbig1@example.org -from bob@example.org {
            j encrypted -url https://upload.example.org/get/99/x.pgp -size 100
        }
        j body -body "Encrypted message from Delta Chat"
    }]
    ::mf::pump
    lmap r [::mf::rowsOf c [::mf::bobJid]] { if {[dict get $r origin_id] ne "Mr.bigbigbigbig1@example.org"} continue; dict get $r body }
} -result {{Encrypted message (Delta Chat)}}

test chatmail-our-avatar-once-per-change {
    ann's profile picture goes inside her next encrypted mail to bob (Chat-User-Avatar), not again while unchanged; bob's device hints it to his gateway; a removed picture is sent as 0 once
} {*}$::mf::common -body {
    ::mf::hello
    set img [binary format a*c* "\x89PNG" {13 10 26 10 1 2 3 4 5}]
    set hash [binary encode hex [::tacky::crypto::digest sha-1 $img]]
    [c store] commit [list [::tacky::core::storage::op_module_put [c account_id] avatar_data $hash $img] \
        [::tacky::core::storage::op_module_put_text [c account_id] avatar_meta ann@another.im \
            [dict create hash $hash type image/png bytes [string length $img] width 1 height 1 source pep]]]
    set n0 [llength [::mf::hints e avatar]]
    c message send -chat [::mf::bobJid] -body "with picture"
    ::mf::pump
    set n1 [llength [::mf::hints e avatar]]
    set h [lindex [::mf::hints e avatar] end]
    c message send -chat [::mf::bobJid] -body "again"
    ::mf::pump
    set n2 [llength [::mf::hints e avatar]]
    [c store] commit [list [::tacky::core::storage::op_module_delete [c account_id] avatar_meta ann@another.im]]
    c message send -chat [::mf::bobJid] -body "no picture"
    ::mf::pump
    set h3 [lindex [::mf::hints e avatar] end]
    list [expr {$n1 - $n0}] [lindex $h 0] [xsearch [lindex $h 1] -get @sha1] [expr {[binary decode base64 [xsearch [lindex $h 1] -get body]] eq $img}] \
        [expr {$n2 - $n1}] [llength [::mf::hints e avatar]] [xsearch [lindex $h3 1] -get body]
} -result [list 1 [::mf::contact e ann@another.im] [binary encode hex [::tacky::crypto::digest sha-1 [binary format a*c* "\x89PNG" {13 10 26 10 1 2 3 4 5}]]] 1 0 [expr {0 + 2}] {}]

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

test chatmail-a-file-in-the-clear-goes-the-plain-way {
    bob has no key of ann's: his file goes up to his service as it is and leaves as the plain XMPP message (body, OOB, XEP-0447) with a <mail/> of <to/> and headers only, no <mime/>; ann gets it as the gateway's file
} {*}$::mf::common -body {
    ::mf::up
    ::mf::keys
    set bytes [binary format a*c* "GIF89a" {1 2 3}]
    set path [makeFile "" pic.gif]
    set f [open $path wb]; puts -nonewline $f $bytes; close $f
    e message send_file -chat [::mf::annJid] -path $path -name pic.gif -mime image/gif -caption "plain pic"
    ::mf::pump
    set m [lindex [::mf::mails e] end]
    set url [xsearch $m x -ns jabber:x:oob url -get body]
    set r [::mf::last c [::mf::bobJid]]
    list [xsearch $m mail mime -get node] [xsearch $m mail encrypted -get node] [xsearch $m mail to -get body] \
        [xsearch $m body -get body] [string match https://upload.example.org/get/* $url] \
        [expr {$::mf::Blobs($url) eq $bytes}] [xsearch $m file-sharing file name -get body] \
        [dict get $r body] [expr {[dict get [lindex [dict get $r attachments] 0] url] eq $url}]
} -result {{} {} ann@another.im {plain pic} 1 1 pic.gif {plain pic} 1}

# ---- SecureJoin ------------------------------------------------------------------

test chatmail-securejoin-verifies-both-sides {
    ann's invite code; bob joins with it: a cleartext vc-request with the INVITENUMBER, the encrypted vc-auth-required, vc-request-with-auth with AUTH and bob's fingerprint, vc-contact-confirm; both see the other verified, no step is a row
} {*}$::mf::common -body {
    ::mf::up
    ::mf::keys
    set inv [c chatmail invite]
    ::mf::pump
    set code [dict get $inv code]
    set to [e chatmail join -code $code]
    ::mf::pump
    set steps [lmap e [::mf::events chatmail <SecureJoin>] { list [dict get $e -role] [dict get $e -step] }]
    list [string match "OPENPGP4FPR:[c ox fingerprint]#a=ann%40another.im*" $code] \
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
    set code [dict get [c chatmail invite] code]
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
    c chatmail Put group/abcdefghijk [dict create id abcdefghijk name Team members {ann@another.im}]
    set code [dict get [c chatmail invite -room abcdefghijk@delta.another.im] code]
    set room [e chatmail join -code $code]
    ::mf::pump
    set g [e chatmail Group abcdefghijk]
    list [string match "*&g=Team&x=abcdefghijk*" $code] $room \
        [lsort [dict get [c chatmail Group abcdefghijk] members]] \
        [lsort [dict getdef $g members {}]] [dict getdef $g name ""] \
        [dict get [e chatmail contact -jid [::mf::annJid]] verified] \
        [lsearch -inline [lmap e [::mf::events chatmail <SecureJoin>] { list [dict get $e -role] [dict get $e -step] [dict get $e -group] }] {joiner done *}]
} -result {1 abcdefghijk@delta.example.org {ann@another.im bob@example.org} {ann@another.im bob@example.org} Team 1 {joiner done abcdefghijk}}

# ---- groups ------------------------------------------------------------------------

test chatmail-group-mail-with-gossip {
    a group's first mail from ann to bob and carol: bob learns the member list (hinted as <members/> to the room) and carol's key from the gossip
} {*}$::mf::common -body {
    ::mf::hello
    set carol [::tacky::crypto::openpgp keygen Carol carol@example.net]
    set cs [c chatmail Peer carol@example.net]
    dict set cs public_key [dict get $carol public]
    c chatmail SavePeer carol@example.net $cs
    c chatmail Put group/abcdefghijk [dict create name Team members {ann@another.im bob@example.org carol@example.net}]
    c chatmail Deliver [dict create kind message chat abcdefghijk@delta.another.im \
        msgid [::tacky::xmpp::chatmail::groups msgid another.im abcdefghijk] text "hello team" files {} location ""]
    ::mf::pump
    set m [lindex [::mf::mails c] end]
    set mem [lindex [::mf::hints e members] end]
    list [xsearch $m -get @type] [lsort [xsearch $m mail to -gather body]] \
        [lindex $mem 0] [lsort [xsearch [lindex $mem 1] member -gather @addr]] \
        [dict get [e chatmail contact -jid [::mf::contact e carol@example.net]] source]
} -result {groupchat {bob@example.org carol@example.net} abcdefghijk@delta.example.org {ann@another.im carol@example.net} gossip}

test chatmail-group-send-refused-without-every-key {
    a group mail with a member whose key is unknown is not sent in the clear: the row fails
} {*}$::mf::common -body {
    ::mf::hello
    c chatmail Put group/abcdefghijk [dict create name Team members {ann@another.im bob@example.org dave@example.com}]
    set n [llength [::mf::mails c]]
    c chatmail Deliver [dict create kind message chat abcdefghijk@delta.another.im \
        msgid [::tacky::xmpp::chatmail::groups msgid another.im abcdefghijk] text "x" files {} location ""]
    ::mf::pump
    expr {[llength [::mf::mails c]] - $n}
} -result 0

test chatmail-group-rename-and-avatar {
    ann renames the group and sets its picture: Chat-Group-Name-Changed and Chat-Group-Avatar mails reach bob, whose device hints the new name and the picture to his gateway's room; ann's own hints went to her room; removing the picture sends Chat-Group-Avatar 0
} {*}$::mf::common -body {
    ::mf::hello
    foreach cl {c e} { $cl chatmail PutGroup abcdefghijk [dict create id abcdefghijk name Team members {ann@another.im bob@example.org}] }
    c chatmail rename_group -room abcdefghijk@delta.another.im -name "Dream Team"
    ::mf::pump
    set img [binary format a*c* "\x89PNG" {13 10 26 10 9 9}]
    set path [makeFile "" g.png]
    set f [open $path wb]; puts -nonewline $f $img; close $f
    c chatmail set_group_avatar -room abcdefghijk@delta.another.im -path $path
    ::mf::pump
    set eName [lindex [::mf::hints e name] end]
    set eAv [lindex [::mf::hints e avatar] end]
    set cName [lindex [::mf::hints c name] end]
    c chatmail set_group_avatar -room abcdefghijk@delta.another.im
    ::mf::pump
    set eAv0 [lindex [::mf::hints e avatar] end]
    list [dict get [e chatmail Group abcdefghijk] name] [lindex $eName 0] [xsearch [lindex $eName 1] -get body] \
        [lindex $cName 0] [lindex $eAv 0] [expr {[binary decode base64 [xsearch [lindex $eAv 1] -get body]] eq $img}] \
        [xsearch [lindex $eAv0 1] -get body] [xsearch [lindex $eAv0 1] -get @sha1]
} -result {{Dream Team} abcdefghijk@delta.example.org {Dream Team} abcdefghijk@delta.another.im abcdefghijk@delta.example.org 1 {} {}}

cleanupTests
