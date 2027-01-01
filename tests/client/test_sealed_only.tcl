# require_encryption, encrypted or not at all (message/sealedonly.tcl): every
# way of sending with it, and every way by which what was sent so can leave
# later. The chat that matters is one with a contact without OMEMO, just
# connected: it reads as encrypted until his device lists are read, and what
# is written meanwhile goes in the clear when they turn out empty. A real
# tacky_client with the real omemo module over a fake PEP server.
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::omemoharness

namespace eval ::so {
    variable ME    juliet@capulet.lit
    variable ROMEO romeo@montague.lit
    variable PNG   https://up.example/pic.png
    variable KEYED "aesgcm://up.example/a.jpg#[string repeat 0a 12][string repeat 1b 32]"
}
tacky::type so_probe {
    method written {} { c conn get_written }
    method feed {stanza} { c conn feed $stanza }
}
set common [tacky_env -mock conn -capture-emit 1 \
    -backend-client {-host capulet.lit -port 5222 -username juliet -password pass -resource balcony -owner ::tacky} \
    -extra-setup {
        omemo_fake_server create srv
        so_probe create probe
        set ::R [omemo_peer $::so::ROMEO 4242]
        set ::so::Gap $::xmpp::client::omemo::FIRST_ASK_GAP_MS
        set ::xmpp::client::omemo::FIRST_ASK_GAP_MS 0
        set ::so::Uploads {}
        mock_rename ::tacky_file upload upload.real
        mock_proc ::tacky_file upload {args} { lappend ::so::Uploads $args }
        c roster StoreItem [j item -jid $::so::ROMEO -subscription both]
        set ::so::Dir [file join /tmp so_[pid]]
        file mkdir $::so::Dir
        foreach n {one.jpg two.jpg app.xdc} { set f [open $::so::Dir/$n w]; puts -nonewline $f data; close $f }
        c conn configure -bound-jid $::so::ME/balcony
        c conn fire_ready 0
        ::so::settle
        ::so::caughtUp
        # A sticker's picture, encrypted for readers that know none: not had.
        mock_rename ::tacky_message_stickercopy prepare prepare.real
        mock_proc ::tacky_message_stickercopy prepare {chatJid oid att} { after 0 [list $self Done $chatJid $oid "" ""] }
        # What there is to forward, to react to, to correct and to caption.
        foreach {id own extra} [list \
            in1 "" {} out1 own1 {} \
            pic own2 [list attachments [list [dict create url $::so::PNG name pic.png size 5 mime image/png type image path ""]]] \
            keyed own3 [list attachments [list [dict create url $::so::KEYED name a.jpg size 5 mime image/jpeg type image path ""]] encryption omemo]] {
            c message messagestore store [list [dict merge [dict create timestamp [tacky::clock microseconds] chat_jid $::so::ROMEO \
                from_jid [expr {$own eq "" ? $::so::ROMEO : $::so::ME}] body "old $id" server_id sid-$id own_id $own origin_id org-$id \
                server_status "" encryption ""] $extra]]
        }
        c conn clear
        set ::_emitted {}
    } -extra-cleanup {
        set ::xmpp::client::omemo::FIRST_ASK_GAP_MS $::so::Gap
        mock_rename ::tacky_file upload {}
        mock_rename ::tacky_file upload.real upload
        mock_rename ::tacky_message_stickercopy prepare {}
        mock_rename ::tacky_message_stickercopy prepare.real prepare
        file delete -force $::so::Dir
        catch {$::R destroy}
        catch {probe destroy}
        catch {srv destroy}
    }]

proc ::so::settle {} {
    variable ME
    for {set i 0} {$i < 12} {incr i} {
        update
        if {[srv answer probe $ME] == 0} {
            update
            if {[srv answer probe $ME] == 0} return
        }
    }
}
# Romeo's device, on OMEMO P.
proc ::so::romeoHas {{p v2}} {
    variable ROMEO
    srv put $ROMEO [::xmpp::client::omemo::devicesNode $p] current [::xmpp::client::omemo::deviceListToNode $p 4242]
    srv put $ROMEO [::xmpp::client::omemo::bundlesNode $p 4242] [expr {$p eq "v2" ? 4242 : "current"}] \
        [::xmpp::client::omemo::bundleToNode [$::R bundle $p]]
}
proc ::so::known {} { variable ROMEO; c omemo prepare_chat -jid $ROMEO; settle; c conn clear }
# The stamp of our row under the own id OWN, its public id.
proc ::so::id {own} {
    variable ROMEO
    c message messagestore idAt $ROMEO [dict get [c message messagestore rowByOwnId $ROMEO $own] timestamp]
}
# One send of each kind into romeo's chat: its error's code, or "".
proc ::so::send {what args} {
    variable ROMEO; variable Dir; variable PNG
    set acc [c cget -jid]
    set fwd {message forward -chat $ROMEO -to $ROMEO}
    set cmd [subst [switch $what {
        text         { string cat {message send -chat $ROMEO -body words} }
        contact      { string cat {message send_contact -jid $ROMEO -contact_jid tybalt@capulet.lit -name Tybalt} }
        location     { string cat {message send_location -acc $acc -jid $ROMEO -lat 45.4 -lon 10.9} }
        forward      { string cat {message forward -chat $ROMEO -to $ROMEO -id [::so::id own1]} }
        forwardfile  { string cat {message forward -chat $ROMEO -to $ROMEO -id [::so::id own2]} }
        forwardkeyed { string cat {message forward -chat $ROMEO -to $ROMEO -id [::so::id own3]} }
        caption      { string cat {message set_caption -chat $ROMEO -id [::so::id own2] -caption words} }
        edit         { string cat {message edit -chat $ROMEO -id [::so::id own1] -body words} }
        react        { string cat {message react -chat $ROMEO -id [::so::id own1] -emoji \U1f44d} }
        file         { string cat {message send_file -chat $ROMEO -path $Dir/one.jpg} }
        poll         { string cat {polls send -jid $ROMEO -question q -options {yes no}} }
        sticker      { string cat {stickers send -acc $acc -jid $ROMEO -pack_id p -sticker_id s} }
        app          { string cat {webxdc send_app -jid $ROMEO -path $Dir/app.xdc} }
        update       { string cat {webxdc send_update -jid $ROMEO -app_id app -payload 1} }
        realtime     { string cat {webxdc send_realtime -jid $ROMEO -app_id app -data x} }
    }]]
    if {$what eq "sticker"} { stickerPack }
    if {[catch {c {*}$cmd {*}$args} r o]} { return [dict get $o -errorcode] }
    return ""
}
proc ::so::stickerPack {} {
    set pack [::tacky_stickers::ParsePack [::tacky::core::xml::parse [string cat {<pack xmlns='urn:xmpp:stickers:0'><name>n</name><summary>s</summary><item>
        <file xmlns='urn:xmpp:file:metadata:0'><media-type>image/png</media-type><desc>x</desc><size>5</size>
        <hash xmlns='urn:xmpp:hashes:2' algo='sha-256'>s</hash></file>
        <sources xmlns='urn:xmpp:sfs:0'><url-data xmlns='http://jabber.org/protocol/url-data' target='https://up.example/s.png'/></sources>
        </item><hash xmlns='urn:xmpp:hashes:2' algo='sha-256'>sssssssssssssssssssssssssssssssssssssssssss=</hash></pack>}]]]
    dict set pack id p
    catch {c stickers Keep $pack}
}
# What went to romeo: `sealed`, or what stands in the clear.
proc ::so::wire {} {
    variable ROMEO
    lmap s [c conn get_written] {
        if {[dict get $s tag] ne "message" || [jid bare [xsearch $s -get @to]] ne $ROMEO} continue
        set in [lsort -unique [lmap n [dict get $s children] { dict get $n tag }]]
        expr {"reactions" in $in || ("encrypted" ni $in && "openpgp" ni $in) ? "clear" : "sealed"}
    }
}
# How many stanzas to romeo say WORD where anyone reads it.
proc ::so::says {word} {
    llength [lmap s [c conn get_written] {
        if {[string first $word [::tacky::core::xml::write $s]] < 0} continue; set s
    }]
}
# The stream gone and back, nothing of it resumed, and the archive empty.
proc ::so::away {} { c conn fire_disconnect lost; c conn clear }
proc ::so::back {} {
    c conn fire_ready 0
    settle
    caughtUp
    c message RetryPending "" 1
    settle
}
# {server_status fail_reason encryption} of romeo's chat's last row of ours.
proc ::so::last {} {
    variable ROMEO
    foreach r [lreverse [c message messagestore rows $ROMEO]] {
        if {[dict get $r own_id] ni {"" own1 own2 own3}} {
            return [list [dict get $r server_status] [dict get $r fail_reason] [dict get $r encryption]]
        }
    }
}
proc ::so::lastRow {} {
    variable ROMEO
    foreach r [lreverse [c message messagestore rows $ROMEO]] {
        if {[dict get $r own_id] ni {"" own1 own2 own3}} { return $r }
    }
}
proc ::so::refusals {} {
    lmap e $::_emitted {
        if {[lindex $e 1] ne "<EditRefused>"} continue
        list [dict get [lrange $e 2 end] -change] [dict get [lrange $e 2 end] -condition]
    }
}
# What this process remembers, gone: the next question reads the store.
# The archive, asked at the start, holds nothing.
proc ::so::caughtUp {} {
    set ::_client c
    for {set n 0} {$n < 8} {incr n} {
        set iq [tacky_account_query]
        if {$iq eq "" || [tacky_mam_answered $iq]} break
        tacky_mam_answer $iq {} true ::c
    }
    settle
}
proc ::so::forget {} {
    catch {set [c.message.sealedonly info vars Rows] -}
    set [c.message.changes info vars Kept] {}
    c.message.changes read
}
set NOT {TACKY_MESSAGE SEND NOT_ENCRYPTED}

# ---- the issue: the chat reads as encrypted, and his lists come empty --------

foreach what {text contact location poll sticker forward forwardfile forwardkeyed caption} {
    test sealed-only-held-$what-fails-as-the-lists-come-empty \
        "$what, written before the contact's lists are read: it waits, and when he has no OMEMO it fails `not_encrypted` with its stamp as it was, nothing of it in the clear; without the argument it goes as it did" \
        {*}$common -body [string map [list @WHAT@ $what] {
            set out [list [::so::send @WHAT@ -require_encryption 1] [::so::wire]]
            ::so::settle
            lappend out [::so::wire] [::so::last] [llength $::so::Uploads]
        }] -result {{} {} {} {failed not_encrypted omemo} 0}
}
foreach what {text contact location poll sticker forward forwardfile} {
    test sealed-only-without-the-argument-$what-goes-as-it-did \
        "$what without the argument, or with 0, in the same chat: in the clear once the lists are read" \
        {*}$common -body [string map [list @WHAT@ $what] {
            ::so::send @WHAT@
            ::so::send @WHAT@ -require_encryption 0
            ::so::settle
            list [::so::wire] [::so::last]
        }] -result {{clear clear} {pending {} {}}}
}

foreach {name how} {
    a-restart { ::so::forget }
    a-new-stream { c conn fire_disconnect lost; c conn fire_ready 0 }
    offline { }
} {
    test sealed-only-held-over-$name "written and held over $name, his lists come empty after it: it fails, nothing in the clear, and its retry does too" \
        {*}$common -body [string map [list @HOW@ $how @OFF@ [expr {$name eq "offline"}]] {
            if {@OFF@} { c conn fire_disconnect lost }
            set out [list [::so::send text -require_encryption 1]]
            @HOW@
            if {@OFF@} { c conn fire_ready 0 }
            ::so::settle
            c message RetryPending "" 1
            ::so::settle
            lappend out [::so::wire] [lrange [::so::last] 0 1]
            ::so::forget
            c message retry -chat $::so::ROMEO -id [dict get [::so::lastRow] id]
            ::so::settle
            lappend out [::so::wire] [lrange [::so::last] 0 1]
        }] -result {{} {} {failed not_encrypted} {} {failed not_encrypted}}
}

test sealed-only-goes-sealed-once-he-has-keys {the same, and he has a device: each goes encrypted, and a retry of one that failed before does} \
    {*}$common -body {
        ::so::send text -require_encryption 1
        ::so::settle
        set out [list [::so::last]]
        ::so::romeoHas
        c omemo ApplyDevicelist $::so::ROMEO v2 4242
        c message retry -chat $::so::ROMEO -id [dict get [::so::lastRow] id]
        ::so::settle
        lappend out [::so::wire] [::so::last]
        ::so::send text -require_encryption 1
        ::so::settle
        lappend out [::so::wire]
    } -result {{failed not_encrypted omemo} sealed {pending {} omemo} {sealed sealed}}

# ---- refused at the call ------------------------------------------------------

foreach what {text contact location poll sticker forward forwardfile forwardkeyed caption edit react file app update realtime} {
    test sealed-only-refused-$what "$what with the argument in a chat whose encryption is off, and in one that has not said what it is: the call fails, nothing is stored or written" \
        {*}$common -body [string map [list @WHAT@ $what] {
            set n [llength [c message messagestore rows $::so::ROMEO]]
            c omemo set_enabled -jid $::so::ROMEO -value 0
            set out [list [::so::send @WHAT@ -require_encryption 1]]
            mock_rename ::tacky_omemo ChatState ChatState.real
            mock_proc ::tacky_omemo ChatState {jid} { return {enabled 1 reason mode_pending} }
            try { lappend out [::so::send @WHAT@ -require_encryption 1] } finally {
                mock_rename ::tacky_omemo ChatState {}
                mock_rename ::tacky_omemo ChatState.real ChatState
            }
            lappend out [::so::wire] [expr {[llength [c message messagestore rows $::so::ROMEO]] - $n}] [llength $::so::Uploads] \
                [dict get [c message messagestore rowByOwnId $::so::ROMEO own1] body]
        }] -result [list $NOT $NOT {} 0 0 {old out1}]
}

# ---- what has no row ----------------------------------------------------------

foreach {what change} {edit edit react reaction} {
    foreach restart {0 1} {
        test sealed-only-$what-held-is-put-back-$restart \
            "a $change made before the lists are read, which come empty ([expr {$restart ? "after a restart" : "on the same run"}]): put back and told `not_encrypted`, nothing in the clear" \
            {*}$common -body [string map [list @WHAT@ $what @RESTART@ $restart] {
                set out [list [::so::send @WHAT@ -require_encryption 1] [::so::wire]]
                if {@RESTART@} { ::so::forget }
                ::so::settle
                c message RetryPending "" 1
                set row [c message messagestore rowByOwnId $::so::ROMEO own1]
                lappend out [::so::wire] [::so::refusals] [dict get $row body] \
                    [c message messagestore ownReactions $::so::ROMEO org-out1 $::so::ME]
            }] -result [list {} {} {} [list [list $change not_encrypted]] {old out1} {}]
    }
}

test sealed-only-reaction-none-of-it-beside-the-ciphertext \
    {a reaction to a contact on OMEMO 0.3 alone goes in the clear by design: with the argument it is refused at once; so is one whose earlier set went sealed, which would have the clear set beside it} \
    {*}$common -body {
        ::so::romeoHas legacy
        ::so::known
        set out [list [::so::send react -require_encryption 1] [::so::wire]]
        mock_rename ::tacky_message_changes ReactionForm ReactionForm.real
        mock_proc ::tacky_message_changes ReactionForm {args} { list sealed [j encrypted -ns urn:xmpp:omemo:2] 1 }
        try { lappend out [::so::send react -require_encryption 1] [::so::wire] } finally {
            mock_rename ::tacky_message_changes ReactionForm {}
            mock_rename ::tacky_message_changes ReactionForm.real ReactionForm
        }
        lappend out [c message messagestore ownReactions $::so::ROMEO org-out1 $::so::ME] [::so::send react] [::so::wire]
    } -result [list $NOT {} $NOT {} {} {} clear]

test sealed-only-reaction-in-place-of-a-held-one {one more emoji, without the argument, on a message whose first waits under it: the set says both, and is held to it} \
    {*}$common -body {
        ::so::send react -require_encryption 1
        c message react -chat $::so::ROMEO -id [::so::id own1] -emoji \U2764
        ::so::settle
        c message RetryPending "" 1
        list [::so::wire] [::so::refusals]
    } -result {{} {{reaction not_encrypted}}}

foreach {name how} {
    never-left { }
    given-to-the-row { set args {-require_encryption 1} }
} {
    test sealed-only-edit-of-a-held-line-$name "a line that waits is corrected ($name): it goes encrypted or not at all, with its new words" \
        {*}$common -body [string map [list @HOW@ $how] {
            set args {}
            @HOW@
            ::so::send text {*}[expr {[llength $args] ? "" : "-require_encryption 1"}]
            c message edit -chat $::so::ROMEO -id [dict get [::so::lastRow] id] -body corrected {*}$args
            ::so::settle
            c message RetryPending "" 1
            list [::so::wire] [lrange [::so::last] 0 1] [dict get [::so::lastRow] body]
        }] -result {{} {failed not_encrypted} corrected}
}

test sealed-only-edit-of-a-failed-line {a line that failed so, corrected without the argument: no correction of it goes in the clear} \
    {*}$common -body {
        ::so::send text -require_encryption 1
        ::so::settle
        catch {c message edit -chat $::so::ROMEO -id [dict get [::so::lastRow] id] -body corrected} - o
        list [dict get $o -errorcode] [::so::wire] [dict get [::so::lastRow] body]
    } -result [list $NOT {} words]

# A line in the clear that is not over, and its new words are not for the clear:
# the line is made from the row again, which has them.
foreach {name refusal how} {
    unacked {edit not_encrypted} { set own [dict get [::so::lastRow] own_id]; ::so::away }
    failed {} { set own [dict get [::so::lastRow] own_id]; c message MarkOutgoingFailed $::so::ROMEO $own delivery; ::so::away }
} {
    foreach kind {text caption} {
        test sealed-only-correction-of-a-clear-$kind-$name "a $kind sent in the clear, $name, corrected with the argument: the new words are not in the clear in its own stanza, after a restart and a retry neither" \
            {*}$common -body [string map [list @HOW@ $how @KIND@ $kind @NAME@ $name] {
                ::so::known
                ::so::send @KIND@
                set out [list [::so::wire]]
                set id [dict get [::so::lastRow] id]
                @HOW@
                if {"@KIND@" eq "text"} {
                    c message edit -chat $::so::ROMEO -id $id -body NEWSECRET -require_encryption 1
                } else {
                    c message set_caption -chat $::so::ROMEO -id [::so::id own2] -caption NEWSECRET -require_encryption 1
                }
                catch {set [c.message.sealedonly info vars Rows] -}
                if {"@NAME@" eq "failed"} { c message retry -chat $::so::ROMEO -id $id }
                ::so::back
                c message retry -chat $::so::ROMEO -id $id
                ::so::settle
                lappend out [::so::says NEWSECRET] [lrange [::so::last] 0 1] [lindex [::so::refusals] 0]
            }] -result [list clear 0 {failed not_encrypted} $refusal]
    }
}

test sealed-only-correction-of-a-line-refused-later {a line the server took in the clear, its correction with the argument encrypted; then the line comes back refused, his account a new one without OMEMO: the retry does not say the new words in the clear} \
    {*}$common -body {
        ::so::known
        ::so::send text
        set row [::so::lastRow]
        c message ConfirmOwnIds [list [dict get $row own_id]]
        ::so::romeoHas
        c omemo ApplyDevicelist $::so::ROMEO v2 4242
        ::so::settle
        c conn clear
        c message edit -chat $::so::ROMEO -id [dict get $row id] -body NEWSECRET -require_encryption 1
        ::so::settle
        set out [list [::so::wire]]
        catch {set [c.message.sealedonly info vars Rows] -}
        c message MarkOutgoingFailed $::so::ROMEO [dict get $row own_id] service-unavailable 1
        foreach {m v} {DefaultPlaintext 1 IsEnabled 0} {
            mock_rename ::tacky_omemo $m $m.real
            mock_proc ::tacky_omemo $m {args} [list return $v]
        }
        try {
            c message retry -chat $::so::ROMEO -id [dict get $row id]
            ::so::settle
        } finally {
            foreach m {DefaultPlaintext IsEnabled} { mock_rename ::tacky_omemo $m {}; mock_rename ::tacky_omemo $m.real $m }
        }
        lappend out [::so::says NEWSECRET] [lrange [::so::last] 0 1]
    } -result {sealed 0 {failed not_encrypted}}

foreach {name restart} {running 0 restarted 1} {
    test sealed-only-correction-of-an-old-line-waits-$name "a line the server took in the clear thirty hours ago is corrected with the argument; the correction waits ($name) and the user sends the line again: the new words are not in the clear" \
        {*}$common -body [string map [list @R@ $restart] {
            c message messagestore store [list [dict create timestamp [expr {[tacky::clock microseconds] - 30 * 3600000000}] \
                chat_jid $::so::ROMEO from_jid $::so::ME body words server_id sid-old own_id old1 origin_id old1 server_status "" encryption ""]]
            c message edit -chat $::so::ROMEO -id [::so::id old1] -body NEWSECRET -require_encryption 1
            # Each new mark looks at the two looked at longest ago.
            foreach i {1 2 3} { c message sealedonly mark later$i $::so::ROMEO }
            if {@R@} { ::so::forget }
            c message resend -chat $::so::ROMEO -id [::so::id old1]
            ::so::settle
            c message RetryPending "" 1
            ::so::settle
            set row [c message messagestore rowByOwnId $::so::ROMEO old1]
            list [::so::says NEWSECRET] [::so::wire] [dict get $row server_status] [dict get $row fail_reason]
        }] -result {0 {} failed not_encrypted}
}

test sealed-only-correction-in-place-of-a-waiting-one {a correction waits under the argument, the next without it takes its place: held to it too} \
    {*}$common -body {
        set out [list [::so::send edit -require_encryption 1]]
        c message edit -chat $::so::ROMEO -id [::so::id own1] -body "second words"
        ::so::settle
        c message RetryPending "" 1
        lappend out [::so::wire] [::so::refusals] [dict get [c message messagestore rowByOwnId $::so::ROMEO own1] body]
    } -result {{} {} {{edit not_encrypted}} {old out1}}

# ---- beside a 0.3 ciphertext --------------------------------------------------------

test sealed-only-the-hint-not-beside-the-ciphertext {to a contact on OMEMO 0.3 a spoiler's hint stands beside the ciphertext: of a line and a correction with the argument it is left out, the mark alone goes; without it the hint goes as ever} \
    {*}$common -body {
        ::so::romeoHas legacy
        ::so::known
        set out {}
        foreach how {{text -require_encryption 1} {edit -require_encryption 1} text edit} {
            c conn clear
            lappend out [::so::send {*}$how -spoiler 1 -spoiler_hint HINTSECRET]
            ::so::settle
            lappend out [::so::wire] [::so::says HINTSECRET] [::so::says "<spoiler"]
        }
        lappend out [dict get [::so::lastRow] spoiler_hint]
    } -result {{} sealed 0 1 {} sealed 0 1 {} sealed 1 1 {} sealed 1 1 HINTSECRET}

test sealed-only-the-name-not-beside-the-ciphertext {legacy_file_metadata on: of a file with the argument the name does not go beside a 0.3 ciphertext; without it it does} \
    {*}$common -body {
        tacky setting set -key legacy_file_metadata -value 1
        ::so::romeoHas legacy
        ::so::known
        set out {}
        foreach args {{-require_encryption 1} {}} {
            c conn clear
            set ::so::Uploads {}
            lappend out [::so::send file -name NAMESECRET.jpg {*}$args]
            ::so::settle
            {*}[dict get [lindex $::so::Uploads 0] -command] $::so::KEYED
            ::so::settle
            lappend out [::so::wire] [::so::says NAMESECRET]
        }
        set out
    } -cleanup "catch {tacky setting set -key legacy_file_metadata -value 0}; [dict get $common -cleanup]" \
    -result {{} sealed 0 {} sealed 1}

# ---- the user's ways ------------------------------------------------------------

test sealed-only-switched-off-while-it-waits {encryption switched off for the chat while the line waits} \
    {*}$common -body {
        ::so::send text -require_encryption 1
        c omemo set_enabled -jid $::so::ROMEO -value 0
        ::so::settle
        list [::so::wire] [lrange [::so::last] 0 1]
    } -result {{} {failed not_encrypted}}

test sealed-only-resend-in-the-clear-is-the-users-word {resend -plaintext 1 sends it in the clear, and a retry of it later too; with both arguments it is an error and nothing changes} \
    {*}$common -body {
        ::so::send text -require_encryption 1
        ::so::settle
        set id [dict get [::so::lastRow] id]
        set out [list [catch {c message resend -chat $::so::ROMEO -id $id -plaintext 1 -require_encryption 1}] [::so::wire] [lrange [::so::last] 0 1]]
        c message resend -chat $::so::ROMEO -id $id -plaintext 1
        lappend out [::so::wire] [::so::last]
        c message MarkOutgoingFailed $::so::ROMEO [dict get [::so::lastRow] own_id] delivery
        ::so::forget
        c message retry -chat $::so::ROMEO -id $id
        lappend out [::so::wire]
    } -result {1 {} {failed not_encrypted} clear {pending {} {}} {clear clear}}

foreach verb {retry resend} {
    test sealed-only-$verb-with-the-argument "a line sent without it, failed, sent again by $verb with it: not in the clear; once the chat is encrypted, encrypted" \
        {*}$common -body [string map [list @VERB@ $verb] {
            ::so::send text
            ::so::settle
            c message MarkOutgoingFailed $::so::ROMEO [dict get [::so::lastRow] own_id] delivery
            c conn clear
            set id [dict get [::so::lastRow] id]
            c message @VERB@ -chat $::so::ROMEO -id $id -require_encryption 1
            ::so::settle
            set out [list [::so::wire] [lrange [::so::last] 0 1]]
            ::so::forget
            ::so::romeoHas
            c omemo ApplyDevicelist $::so::ROMEO v2 4242
            c message @VERB@ -chat $::so::ROMEO -id $id
            ::so::settle
            lappend out [::so::wire] [::so::last]
        }] -result {{} {failed not_encrypted} sealed {pending {} omemo}}
}

test sealed-only-retry-after-a-refusal {a line went encrypted, the server took it, then it came back refused; his account is a new one without OMEMO by then: the retry does not go in the clear} \
    {*}$common -body {
        ::so::romeoHas
        ::so::known
        ::so::send text -require_encryption 1
        ::so::settle
        set out [list [::so::wire]]
        set oid [dict get [::so::lastRow] own_id]
        c message ConfirmOwnIds [list $oid]
        ::so::forget
        c message MarkOutgoingFailed $::so::ROMEO $oid service-unavailable 1
        lappend out [::so::last]
        foreach {m v} {DefaultPlaintext 1 IsEnabled 0} {
            mock_rename ::tacky_omemo $m $m.real
            mock_proc ::tacky_omemo $m {args} [list return $v]
        }
        try {
            c message retry -chat $::so::ROMEO -id [dict get [::so::lastRow] id]
            ::so::settle
        } finally {
            foreach m {DefaultPlaintext IsEnabled} { mock_rename ::tacky_omemo $m {}; mock_rename ::tacky_omemo $m.real $m }
        }
        lappend out [::so::wire] [lrange [::so::last] 0 1]
    } -result {sealed {failed service-unavailable omemo} sealed {failed not_encrypted}}

# ---- files ------------------------------------------------------------------------

test sealed-only-caption-follows-the-file {a file and its caption sent so: the file is up and goes encrypted, the chat is switched off before the caption follows: the caption fails, not in the clear} \
    {*}$common -body {
        ::so::romeoHas
        ::so::known
        ::so::send file -caption "its words" -require_encryption 1
        set oid [dict get [::so::lastRow] own_id]
        mock_rename ::tacky_message_followups written written.real
        mock_proc ::tacky_message_followups written {args} {}
        try { {*}[dict get [lindex $::so::Uploads 0] -command] $::so::KEYED; ::so::settle } finally {
            mock_rename ::tacky_message_followups written {}
            mock_rename ::tacky_message_followups written.real written
        }
        set out [list [::so::wire]]
        ::so::forget
        c omemo set_enabled -jid $::so::ROMEO -value 0
        c message followups written $::so::ROMEO $oid
        lappend out [::so::wire] [lrange [::so::last] 0 1] [dict get [::so::lastRow] body]
    } -result {sealed sealed {failed not_encrypted} {its words}}

test sealed-only-set-caption-of-a-file-on-its-way {a file on its way without the argument; its caption set with it goes encrypted or not at all, the file as it did} \
    {*}$common -body {
        c omemo set_enabled -jid $::so::ROMEO -value 1
        ::so::send file -caption first
        c message set_caption -chat $::so::ROMEO -id [dict get [::so::lastRow] id] -caption second -require_encryption 1
        dict getdef [dict get [::so::lastRow] attach] sealed_only 0
    } -result 1

test sealed-only-retry-upload-with-the-argument {a file of a chat in the clear whose upload failed: retry_upload with the argument is refused there; encrypted by then it goes up encrypted, and fails `not_encrypted` if that ends before it is up} \
    {*}$common -body {
        c omemo set_enabled -jid $::so::ROMEO -value 0
        ::so::send file
        {*}[dict get [lindex $::so::Uploads 0] -onerror] "no service"
        set id [dict get [::so::lastRow] id]
        catch {c message retry_upload -chat $::so::ROMEO -id $id -require_encryption 1} - o
        set out [list [dict get $o -errorcode] [lrange [::so::last] 0 1] [llength $::so::Uploads]]
        c omemo set_enabled -jid $::so::ROMEO -value 1
        c message retry_upload -chat $::so::ROMEO -id $id -require_encryption 1
        lappend out [dict get [lindex $::so::Uploads end] -encrypt]
        c omemo set_enabled -jid $::so::ROMEO -value 0
        {*}[dict get [lindex $::so::Uploads end] -command] $::so::KEYED
        lappend out [lrange [::so::last] 0 1] [::so::wire]
        # The button of a host, which hears no error.
        c message retry -chat $::so::ROMEO -id $id
        ::so::settle
        lappend out [lrange [::so::last] 0 1] [llength $::so::Uploads] [::so::wire]
    } -result [list $NOT {failed upload} 1 1 {failed not_encrypted} {} {failed not_encrypted} 2 {}]

test sealed-only-no-direct-transfer-in-the-clear {a file sent so, offered to a device directly under no encryption: not offered, the row fails; send_direct of it is refused} \
    {*}$common -body {
        c omemo set_enabled -jid $::so::ROMEO -value 1
        ::so::send file -require_encryption 1
        set row [::so::lastRow]
        set offered 0
        mock_rename ::tacky_jinglefile send send.real
        mock_proc ::tacky_jinglefile send {args} { incr ::so::Offers; return 1 }
        set ::so::Offers 0
        try {
            c message directs offer $::so::ROMEO [dict get $row own_id] [dict get $row timestamp] $::so::ROMEO/garden \
                $::so::Dir/one.jpg [lindex [dict get $row attachments] 0] "" {list}
            c omemo set_enabled -jid $::so::ROMEO -value 0
            catch {c message send_direct -chat $::so::ROMEO -id [dict get $row id]} - o
        } finally {
            mock_rename ::tacky_jinglefile send {}
            mock_rename ::tacky_jinglefile send.real send
        }
        list $::so::Offers [lrange [::so::last] 0 1] [dict get $o -errorcode] [::so::wire]
    } -result [list 0 {failed not_encrypted} $NOT {}]

# ---- the last gate, and the table --------------------------------------------------

test sealed-only-last-gate {a stanza in the clear for such a row, whatever built it, is not written} \
    {*}$common -body {
        ::so::send text -require_encryption 1
        set oid [dict get [::so::lastRow] own_id]
        c message WriteOrFail $::so::ROMEO $oid [j message -to $::so::ROMEO -type chat -id $oid { j body -body words }]
        ::so::settle
        list [::so::wire] [lrange [::so::last] 0 1]
    } -result {{} {failed not_encrypted}}

test sealed-only-the-table-does-not-grow {of rows the server took long ago nothing is kept: each new one looks at two of them; those that may still go stay} \
    {*}$common -body {
        ::so::romeoHas
        ::so::known
        ::so::send text -require_encryption 1
        set waits [dict get [::so::lastRow] own_id]
        c message messagestore markFailed $::so::ROMEO $waits delivery 1 ""
        foreach i {1 2 3 4 5 6} {
            c message messagestore store [list [dict create timestamp $i chat_jid $::so::ROMEO from_jid $::so::ME body b$i \
                server_id "" own_id past$i origin_id past$i server_status ""]]
            c message sealedonly mark past$i $::so::ROMEO
        }
        set left [dict keys [set [c.message.sealedonly info vars Rows]]]
        ::so::forget
        list [expr {[llength $left] <= 2}] [expr {$waits in $left}] [c message sealedonly held $waits] \
            [expr {[llength [[c store] module_prefix [c account_id] message_sealed_only ""]] / 2}]
    } -result {1 1 1 1}

test sealed-only-the-chat-takes-another-name {a room's private chat follows its occupant to a new nick: what was marked there stays so, over a restart too} \
    {*}$common -body {
        set pm room@conf.example/old
        c message messagestore store [list [dict create timestamp [tacky::clock microseconds] chat_jid $pm from_jid $::so::ME body words \
            server_id "" own_id pm1 origin_id pm1 server_status failed fail_reason delivery encryption ""]]
        c message sealedonly hold $pm [c message messagestore rowByOwnId $pm pm1]
        set out [list [c message pmchats move $pm room@conf.example/new]]
        ::so::forget
        lappend out [c message sealedonly held pm1]
        foreach id {a b c} { c message sealedonly mark $id $::so::ROMEO }
        lappend out [c message sealedonly held pm1]
    } -result {1 1 1}

test sealed-only-marked-before-it-is-stored {two marked before either row is in the store: both stay} \
    {*}$common -body {
        foreach id {a b c} { c message sealedonly mark $id $::so::ROMEO }
        list [c message sealedonly held a] [c message sealedonly held b] [c message sealedonly held c]
    } -result {1 1 1}

test sealed-only-over-a-backup {a line waits, a backup is made and restored elsewhere, and there his lists are empty: the line fails, not in the clear; the mark of a secret chat's stays out of the backup} \
    {*}$common -body {
        ::so::send text -require_encryption 1
        set own [dict get [::so::lastRow] own_id]
        c message sealedonly mark secret1 tybalt@capulet.lit/otr
        set db [[c store] db]
        set acc [c account_id]
        # The store as a file, and an installation around it.
        set there $::so::Dir/there
        file mkdir $::so::Dir/here $there/cfg
        set files [dict create accounts.db $::so::Dir/here/accounts.db juliet@capulet.lit.aps $::so::Dir/here/juliet@capulet.lit.aps]
        set s [tacky_store %AUTO% -path [dict get $files accounts.db]]
        $s commit [list [::tacky::core::storage::op_account_settings [$s account_id $::so::ME] -enabled 1 -password pass]]
        $s destroy
        set file [dict get $files juliet@capulet.lit.aps]
        $db eval {VACUUM INTO $file}
        set s [tacky_store %AUTO% -path [dict get $files juliet@capulet.lit.aps]]
        set a [$s account_id $::so::ME]
        set chats [encoding convertto utf-8 tybalt@capulet.lit/otr]
        [$s db] eval {INSERT OR REPLACE INTO module_state(account_id, module, key, value) VALUES ($a, 'otr', 'chats', @chats)}
        $s destroy
        tacky_backup export $::so::Dir/me.xml "" $files -format plain
        tacky_backup import $::so::Dir/me.xml "" $there/cfg/accounts.db $there/data [list [dict create kind passphrase secret pw]]
        set dek [dict get [::tacky::core::keyring::unwrap $there/cfg/accounts.db.keys [dict create kind passphrase secret pw]] dek]
        set s [tacky_store %AUTO% -path $there/data/juliet@capulet.lit.aps -rawkey $dek]
        set rows [[$s db] eval {SELECT own_id, body, server_status, encryption FROM chat_message WHERE own_id = $own}]
        set marks [[$s db] eval {SELECT key, value FROM module_state WHERE module = 'message_sealed_only'}]
        $s destroy
        # This client on what is there.
        foreach m [list $own secret1] { tacky::kept::drop c message_sealed_only $m }
        foreach {k v} $marks { $db eval {INSERT INTO module_state(account_id, module, key, value) VALUES ($acc, 'message_sealed_only', $k, @v)} }
        ::so::forget
        ::so::settle
        c message RetryPending "" 1
        ::so::settle
        list [lrange $rows 1 end] [expr {[dict keys $marks] eq $own}] [::so::says words] [lrange [::so::last] 0 1]
    } -result {{words pending omemo} 1 0 {failed not_encrypted}}

test sealed-only-the-store-cannot-be-read {the table cannot be read: the line stays, an error and nothing written, until it can} \
    {*}$common -body {
        ::so::send text -require_encryption 1
        ::so::forget
        set row [::so::lastRow]
        set var [c.message.sealedonly info vars store]
        mock_rename ::tacky_message_sealedonly Read Read.real
        mock_proc ::tacky_message_sealedonly Read {} { error "disk I/O error" }
        try {
            c message WriteOrFail $::so::ROMEO [dict get $row own_id] \
                [j message -to $::so::ROMEO -type chat -id [dict get $row own_id] { j body -body words }]
        } on error {e} { set out [list $e [::so::wire]] } finally {
            mock_rename ::tacky_message_sealedonly Read {}
            mock_rename ::tacky_message_sealedonly Read.real Read
        }
        set out
    } -result {{disk I/O error} {}}

# ---- chats that others write --------------------------------------------------------

test sealed-only-a-secret-chat {a secret chat (OTR, MTProto) is encrypted or takes nothing: its module gets the line and the correction without the argument, which it does not know} \
    {*}$common -body {
        set ::so::Got {}
        mock_rename ::tacky_client privateChat privateChat.real
        mock_proc ::tacky_client privateChat {jid} { return otr }
        foreach m {Send Edit} {
            mock_rename ::tacky_otr $m $m.real
            mock_proc ::tacky_otr $m {args} [string map [list @M@ $m] { lappend ::so::Got @M@ [dict exists $args -require_encryption] }]
        }
        try {
            ::so::send text -require_encryption 1
            ::so::send location -require_encryption 1
            ::so::send edit -require_encryption 1
        } finally {
            mock_rename ::tacky_client privateChat {}
            mock_rename ::tacky_client privateChat.real privateChat
            foreach m {Send Edit} { mock_rename ::tacky_otr $m {}; mock_rename ::tacky_otr $m.real $m }
        }
        list $::so::Got [::so::wire]
    } -result {{Send 0 Send 0 Edit 0} {}}

cleanupTests
