# Tests for whiteboards (modules/whiteboard.tcl over sxe.tcl, since
# 1.3.0-rc2): off by default; one-to-one against Psi 1.6's wire (Iris's
# jingle-sxe.cpp, round-notes/whiteboard/WB-PROTOCOL.md 1.2-1.7): its
# XEP-0353 proposal, session-initiate with the SXE transport, <connect/>,
# state offer and snapshot (null-namespace children, a version on a
# <new/>, split data whose chunks carry one version, an xlink:href
# image), live edits, duplicates, Jingle senders, the end; the other way
# round with us hosting; the sanitiser; a spoofed sender; the board kept
# across a restart; and the provisional room wire.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::core::wire

set acc user@test.example.com
set ME user@test.example.com/res
set PSI juliet@capulet.lit/psi
set NS_SXE urn:xmpp:sxe:0
set NS_APP urn:xmpp:jingle:apps:svg-whiteboard:0
set NS_TR urn:xmpp:jingle:transports:sxe
set NS_J urn:xmpp:jingle:1
set NS_JMI urn:xmpp:jingle-message:0
set NS_SVG http://www.w3.org/2000/svg
set ROOM room@muc.example.com

proc wb_setup {enabled} {
    $::_client conn configure -bound-jid $::ME
    $::_client conn fire_ready 0
    $::_client roster StoreItem [j item -jid juliet@capulet.lit -subscription both]
    if {$enabled} { tacky setting set -key whiteboard_enabled -value 1 }
    $::_client conn clear
    set ::wb_events {}
    foreach ev {Invite State Edit} {
        tacky listen -tag wb$ev whiteboard <$ev> [list apply {{name ev} {
            lappend ::wb_events [list $name $ev]
        }} $ev]
    }
    set ::wb_calls {}
    tacky listen -tag wbcall calls <Incoming> {apply {{ev} { lappend ::wb_calls $ev }}}
}
set wb_on [tacky_env -mock conn -account $acc -extra-setup {wb_setup 1} -extra-cleanup {
    catch {tacky setting set -key whiteboard_enabled -value ""}
}]
set wb_off [tacky_env -mock conn -account $acc -extra-setup {wb_setup 0}]

proc wb_written {{tag ""}} {
    lmap s [$::_client conn get_written] {
        if {$tag ne "" && [dict get $s tag] ne $tag} continue
        set s
    }
}
# The events of a kind, their dicts.
proc wb_ev {name} {
    lmap e $::wb_events { if {[lindex $e 0] ne $name} continue; lindex $e 1 }
}
proc wb_feed {stanza} {
    $::_client conn feed $stanza
    update
}
# Psi's <message> carrying one <sxe/> (no type, the hints).
proc wb_psi_sxe {sid id body {from ""}} {
    if {$from eq ""} { set from $::PSI }
    set m [j message -from $from -to $::ME -id m$id]
    set sxe [j sxe -ns $::NS_SXE -session $sid -id $id]
    dict set sxe children $body
    dict set m children [list $sxe [j no-store -ns urn:xmpp:hints] [j no-copy -ns urn:xmpp:hints]]
    wb_feed $m
}
# A <state/> of {tag {attrs}} edits.
proc wb_state {edits} {
    set st [j state -ns $::NS_SXE]
    set kids {}
    foreach {tag attrs} $edits {
        set e [j $tag -ns $::NS_SXE]
        dict set e attrs $attrs
        lappend kids $e
    }
    dict set st children $kids
    return $st
}
# The <sxe/> children of the messages we wrote to $to, as {tag attrs}.
proc wb_sent_sxe {{to ""}} {
    set out {}
    foreach m [wb_written message] {
        if {$to ne "" && [xsearch $m -get @to] ne $to} continue
        foreach sxe [xsearch $m sxe -ns $::NS_SXE] {
            foreach c [dict get $sxe children] { lappend out $c }
        }
    }
    return $out
}
# Answer the last IQ set we wrote with a result from $from.
proc wb_ack_last {from} {
    set iq [lindex [wb_written iq] end]
    wb_feed [j iq -type result -id [xsearch $iq -get @id] -from $from -to $::ME]
    return $iq
}
# Psi's proposal, its session-initiate (WB-PROTOCOL.md 1.2, 1.3).
proc wb_psi_propose {sid} {
    wb_feed [j message -from $::PSI -to user@test.example.com -type chat -id p1 {
        j propose -ns $::NS_JMI -id $sid { j description -ns $::NS_APP }
        j store -ns urn:xmpp:hints
    }]
}
proc wb_psi_initiate {sid {iqid j1}} {
    wb_feed [j iq -type set -from $::PSI -to $::ME -id $iqid {
        j jingle -ns $::NS_J -action session-initiate -initiator $::PSI -sid $sid {
            j content -creator initiator -name whiteboard -senders both {
                j description -ns $::NS_APP
                j transport -ns $::NS_TR { j host -body $::PSI }
            }
        }
    }]
}
# A picture's first bytes: a PNG's signature and IHDR (w x h), a GIF's,
# a JPEG's SOI, an APP0 and a frame header, a WebP's (VP8X) header.
proc wb_png_bytes {w h} {
    set ihdr [binary format IIccccc $w $h 8 6 0 0 0]
    return "\x89PNG\r\n\x1a\n[binary format I 13]IHDR$ihdr[binary format I 0]"
}
proc wb_picture {type w h {fw ""} {fh ""}} {
    switch -- $type {
        png { set b [wb_png_bytes $w $h] }
        gif {
            # The logical screen, then one frame (of the screen's size unless
            # fw/fh say otherwise) of one empty data block, the trailer.
            if {$fw eq ""} { set fw $w; set fh $h }
            set b "GIF89a[binary format ss $w $h]\x00\x00\x00,[binary format ssss 0 0 $fw $fh]\x00\x02\x00;"
        }
        jpeg {
            set app0 "\xff\xe0[binary format S 16]JFIF\x00\x01\x01\x00\x00\x01\x00\x01\x00\x00"
            set b "\xff\xd8$app0\xff\xc0[binary format S 17]\x08[binary format SS $h $w]\x03\x01\x22\x00\x02\x11\x01\x03\x11\x01"
        }
        webp {
            set w1 [expr {$w - 1}]
            set h1 [expr {$h - 1}]
            set b "RIFF[binary format i 30]WEBPVP8X[binary format i 10]\x00\x00\x00\x00[binary format ccc [expr {$w1 & 255}] [expr {($w1 >> 8) & 255}] [expr {$w1 >> 16}]][binary format ccc [expr {$h1 & 255}] [expr {($h1 >> 8) & 255}] [expr {$h1 >> 16}]]"
        }
    }
    return "data:image/$type;base64,[binary encode base64 $b]"
}
# A 1x1 PNG's header, 44 base64 characters with no padding.
set PNG [wb_picture png 1 1]

# Psi's snapshot of its board (WB-PROTOCOL.md 1.6): a null-namespace
# rect, a version on a <new/>, an image whose data comes split with the
# chunks carrying one version, sent as two <sxe/>s.
proc wb_psi_snapshot {sid} {
    set png $::PNG
    wb_psi_sxe $sid 2 [list [wb_state [list \
        document-begin {prolog data:text/xml,} \
        new {rid 3f9c1a2b7d04.1 type element ns http://www.w3.org/2000/svg name svg} \
        new {rid 3f9c1a2b7d04.2 type attr name version chdata 1.2 parent 3f9c1a2b7d04.1} \
        new {rid 3f9c1a2b7d04.3 type attr name viewBox chdata {0 0 600 400} parent 3f9c1a2b7d04.1 primary-weight 1} \
        new {rid 3f9c1a2b7d04.4 type attr name baseProfile chdata tiny parent 3f9c1a2b7d04.1 primary-weight 2} \
        new {rid aa01bc02cd03.7 type element name rect parent 3f9c1a2b7d04.1 primary-weight 1} \
        new {rid aa01bc02cd03.8 type attr name x chdata 10 parent aa01bc02cd03.7 version 2} \
        new {rid aa01bc02cd03.9 type attr name fill chdata #ff0000 parent aa01bc02cd03.7 primary-weight 1} \
    ]]]
    wb_psi_sxe $sid 3 [list [wb_state [list \
        new {rid aa01bc02cd03.a type element name image parent 3f9c1a2b7d04.1 primary-weight 2} \
        new [list rid aa01bc02cd03.b type attr ns http://www.w3.org/1999/xlink name xlink:href chdata $png parent aa01bc02cd03.a version 1] \
        set [list target aa01bc02cd03.b version 1 replacefrom [string length $png] replacen 0 chdata AAAA] \
        document-end {last-sender {} last-id {}} \
    ]]]
}
# Accept Psi's proposal sid through to an open board with its snapshot.
proc wb_join_psi {sid} {
    wb_psi_propose $sid
    tacky whiteboard accept -acc $::acc -jid juliet@capulet.lit -sid $sid
    wb_psi_initiate $sid
    wb_ack_last $::PSI
    wb_psi_sxe $sid 1 [list [j state-offer -ns $::NS_SXE { j description -ns $::NS_APP }]]
    wb_psi_snapshot $sid
}

# -- off by default ---------------------------------------------------------

test whiteboard-off-by-default-advertises-nothing-and-refuses \
    {with whiteboard_enabled unset no SXE feature is advertised, invite is refused WHITEBOARD DISABLED, and Psi's proposal is neither told nor rung as a call nor answered: a <reject/> would end it on the user's devices that have boards on (WBR2 H-A)} \
    {*}$wb_off -body {
        set f [$::_client caps info vars features]
        set code [catch {tacky whiteboard invite -acc $acc -jid juliet@capulet.lit} err opts]
        wb_psi_propose s0
        set m [wb_written message]
        list [expr {"urn:xmpp:sxe:0" in [set $f]}] [expr {$NS_APP in [set $f]}] $code \
            [dict get $opts -errorcode] [llength $::wb_events] [llength $::wb_calls] [llength $m]
    } -result {0 0 1 {WHITEBOARD DISABLED} 0 0 0}

test whiteboard-the-setting-advertises-and-withdraws-psis-four-features \
    {whiteboard_enabled 1 advertises urn:xmpp:sxe:0, the SXE transport and the SVG whiteboard (Jingle's is calls'), never #connections or #omemo; back to 0 withdraws them} \
    {*}$wb_off -body {
        set f [$::_client caps info vars features]
        tacky setting set -key whiteboard_enabled -value 1
        set on [lmap x {urn:xmpp:jingle:1 urn:xmpp:sxe:0 urn:xmpp:jingle:transports:sxe
            urn:xmpp:jingle:apps:svg-whiteboard:0 urn:xmpp:sxe:0#connections urn:xmpp:sxe:0#omemo} {
            expr {$x in [set $f]}
        }]
        tacky setting set -key whiteboard_enabled -value ""
        list $on [expr {"urn:xmpp:sxe:0" in [set $f]}]
    } -result {{1 1 1 1 0 0} 0}

# -- Psi invites us ---------------------------------------------------------

test whiteboard-psis-proposal-is-an-invitation-answered-ringing \
    {a contact's XEP-0353 proposal with the whiteboard description alone: <ringing/> to its device, <Invite> and a <State> invited; no call rings} \
    {*}$wb_on -body {
        wb_psi_propose s1
        set m [lindex [wb_written message] end]
        set inv [lindex [wb_ev Invite] 0]
        list [xsearch $m -get @to] [xsearch $m ringing -ns $NS_JMI -get @id] \
            [dict get $inv -jid] [dict get $inv -sid] [dict get $inv -from] \
            [dict get [lindex [wb_ev State] end] -state] [llength $::wb_calls]
    } -result {juliet@capulet.lit/psi s1 juliet@capulet.lit s1 juliet@capulet.lit invited 0}

test whiteboard-accepting-psi-proceeds-accepts-and-connects \
    {accept answers <proceed/>; Psi's session-initiate is acked and answered session-accept echoing the content, its transport naming us as host (the responder's own, WB-PROTOCOL.md 1.3); once that is acked the joiner sends <connect/> in a message of no type with no-store and no-copy} \
    {*}$wb_on -body {
        wb_psi_propose s2
        tacky whiteboard accept -acc $acc -jid juliet@capulet.lit -sid s2
        set proceed [lindex [wb_written message] end]
        $::_client conn clear
        wb_psi_initiate s2
        set w [wb_written iq]
        set ack [lindex $w 0]
        set acc_iq [lindex $w 1]
        set content [xsearch $acc_iq jingle content -get node]
        wb_ack_last $PSI
        set m [lindex [wb_written message] end]
        list [xsearch $proceed proceed -ns $NS_JMI -get @id] [xsearch $ack -get {@type @id}] \
            [xsearch $acc_iq jingle -get {@action @sid}] [xsearch $content -get {@creator @name @senders}] \
            [xsearch $content description -get ns] [xsearch $content transport host -get body] \
            [xsearch $m -get {@to @type}] [xsearch $m sxe -get {@session @id}] \
            [lsort [lmap c [dict get $m children] { dict get $c tag }]] [xsearch $m sxe * -get tag]
    } -result [list s2 {result j1} {session-accept s2} {initiator whiteboard both} $NS_APP $ME \
        [list $PSI {}] {s2 1} {no-copy no-store sxe} connect]

test whiteboard-psis-snapshot-opens-the-board-in-one-reset-edit \
    {after accept-state Psi's snapshot (two <sxe/>s) opens the board: one <Edit> with reset, the root's viewBox, the rect and the image with its joined data, null-namespace children read as SVG} \
    {*}$wb_on -body {
        wb_join_psi s3
        set sent [lmap c [wb_sent_sxe $PSI] { dict get $c tag }]
        set e [lindex [wb_ev Edit] end]
        set ops [dict get $e -ops]
        list $sent [dict get $e -reset] [dict get $e -mine] [dict get $e -root attrs viewBox] \
            [lmap o $ops { list [dict get $o op] [dict get $o id] [dict get $o name] [dict get $o attrs] }] \
            [dict get [lindex [wb_ev State] end] -state]
    } -result [list {connect accept-state} 1 0 {0 0 600 400} [list {add aa01bc02cd03.7 rect {x 10 fill #ff0000}} [list add aa01bc02cd03.a image [list xlink:href ${PNG}AAAA]]] open]

test whiteboard-psis-live-edit-is-an-edit-and-a-duplicate-is-dropped \
    {after the snapshot Psi's <set/> of the next version is a set op from juliet; the same <sxe/> id again is dropped; a stroke is an add} \
    {*}$wb_on -body {
        wb_join_psi s4
        set ::wb_events {}
        wb_psi_sxe s4 4 [list [wb_state {set {target aa01bc02cd03.8 version 3 chdata 42}}]]
        wb_psi_sxe s4 4 [list [wb_state {set {target aa01bc02cd03.8 version 4 chdata 99}}]]
        wb_psi_sxe s4 5 [list [wb_state {
            new {rid aa01bc02cd03.c type element name path parent 3f9c1a2b7d04.1 primary-weight 3}
            new {rid aa01bc02cd03.d type attr name d chdata {M 1 1 L 5 5} parent aa01bc02cd03.c}
        }]]
        set e [wb_ev Edit]
        list [llength $e] [dict get [lindex $e 0] -from] [dict get [lindex $e 0] -ops] \
            [lmap o [dict get [lindex $e 1] -ops] { dict get $o op }] \
            [dict get [lindex [dict get [lindex $e 1] -ops] 0] author]
    } -result {2 juliet@capulet.lit {{op set id aa01bc02cd03.7 attrs {x 42}}} add juliet@capulet.lit}

test whiteboard-our-edit-goes-to-psi-as-records-with-the-svg-namespace \
    {edit adds a path: answered with its id and rev, sent as one <state/> of <new/>s (the element with the SVG namespace, its attributes), told as <Edit> mine; document lists it last} \
    {*}$wb_on -body {
        wb_join_psi s5
        $::_client conn clear
        set r [tacky whiteboard edit -acc $acc -jid juliet@capulet.lit -sid s5 -ops [list \
            [dict create op add name path attrs [dict create d "M0 0 L10 10" stroke #000 fill none]]]]
        set id [lindex [dict get $r ids] 0]
        set m [lindex [wb_written message] end]
        set news [xsearch $m sxe state new -gather node]
        set el [lindex $news 0]
        set doc [tacky whiteboard document -acc $acc -jid juliet@capulet.lit -sid s5]
        list [xsearch $m -get {@to @type}] [llength $news] [dict get $el attrs ns] [dict get $el attrs name] \
            [dict get $el attrs parent] [expr {[dict get $el attrs rid] eq $id}] \
            [dict get [lindex [wb_ev Edit] end] -mine] [expr {[dict get [lindex [dict get $doc elements] end] id] eq $id}]
    } -result [list [list $PSI {}] 4 $NS_SVG path 3f9c1a2b7d04.1 1 1 1]

test whiteboard-a-peers-edit-of-a-frozen-board-is-ignored \
    {Psi's content-modify senders=none freezes the board: <State> editable 0, edit refused WHITEBOARD FROZEN, Psi's edits ignored; senders=both thaws it} \
    {*}$wb_on -body {
        wb_join_psi s6
        wb_feed [j iq -type set -from $PSI -to $ME -id cm1 {
            j jingle -ns $NS_J -action content-modify -sid s6 {
                j content -creator initiator -name whiteboard -senders none
            }
        }]
        set frozen [dict get [lindex [wb_ev State] end] -editable]
        set code [catch {tacky whiteboard edit -acc $acc -jid juliet@capulet.lit -sid s6 -ops [list [dict create op remove id aa01bc02cd03.7]]} err opts]
        set n [llength [wb_ev Edit]]
        wb_psi_sxe s6 9 [list [wb_state {remove {target aa01bc02cd03.7}}]]
        set after [llength [wb_ev Edit]]
        wb_feed [j iq -type set -from $PSI -to $ME -id cm2 {
            j jingle -ns $NS_J -action content-modify -sid s6 {
                j content -creator initiator -name whiteboard -senders both
            }
        }]
        list $frozen [dict get $opts -errorcode] [expr {$after - $n}] [dict get [lindex [wb_ev State] end] -editable]
    } -result {0 {WHITEBOARD FROZEN} 0 1}

test whiteboard-psis-terminate-closes-and-the-board-is-kept \
    {session-terminate (success) is acked and closes the board (reason ended); edit then is refused WHITEBOARD CLOSED; sessions and document still answer it} \
    {*}$wb_on -body {
        wb_join_psi s7
        wb_feed [j iq -type set -from $PSI -to $ME -id t1 {
            j jingle -ns $NS_J -action session-terminate -sid s7 { j reason { j success } }
        }]
        set st [lindex [wb_ev State] end]
        set code [catch {tacky whiteboard edit -acc $acc -jid juliet@capulet.lit -sid s7 -ops {}} err opts]
        set rows [tacky whiteboard sessions -acc $acc]
        list [dict get $st -state] [dict get $st -reason] [dict get $opts -errorcode] \
            [dict get [lindex $rows 0] state] \
            [llength [dict get [tacky whiteboard document -acc $acc -jid juliet@capulet.lit -sid s7] elements]]
    } -result {closed ended {WHITEBOARD CLOSED} closed 2}

test whiteboard-a-spoofed-sender-gets-nothing \
    {an <sxe/> of the session from another JID is not applied; a Jingle action from another JID is answered unknown-session} \
    {*}$wb_on -body {
        wb_join_psi s8
        set n [llength [wb_ev Edit]]
        wb_psi_sxe s8 7 [list [wb_state {remove {target aa01bc02cd03.7}}]] mallory@evil.example/x
        wb_feed [j iq -type set -from mallory@evil.example/x -to $ME -id x1 {
            j jingle -ns $NS_J -action session-terminate -sid s8 { j reason { j success } }
        }]
        set err [lindex [wb_written iq] end]
        list [expr {[llength [wb_ev Edit]] - $n}] [xsearch $err -get @type] \
            [xsearch $err error item-not-found -get tag] [dict get [lindex [wb_ev State] end] -state]
    } -result {0 error item-not-found open}

test whiteboard-the-sanitiser-hides-what-could-run-or-fetch \
    {a script element, a foreignObject, an on* handler, a style, an external image href, any url() (url(#g) too: nothing on a board is a paint server) and a use never reach the host} \
    {*}$wb_on -body {
        wb_join_psi s9
        set ::wb_events {}
        wb_psi_sxe s9 4 [list [wb_state {
            new {rid x.1 type element name script parent 3f9c1a2b7d04.1 primary-weight 5}
            new {rid x.2 type element name foreignObject parent 3f9c1a2b7d04.1 primary-weight 6}
            new {rid x.3 type element name rect parent x.2}
            new {rid x.4 type element name rect parent 3f9c1a2b7d04.1 primary-weight 7}
            new {rid x.5 type attr name onclick chdata alert(1) parent x.4}
            new {rid x.6 type attr name style chdata {fill:red} parent x.4 primary-weight 1}
            new {rid x.7 type attr name fill chdata url(http://evil.example/x) parent x.4 primary-weight 2}
            new {rid x.8 type attr name stroke chdata url(#g) parent x.4 primary-weight 3}
            new {rid x.9 type element name image parent 3f9c1a2b7d04.1 primary-weight 8}
            new {rid x.a type attr ns http://www.w3.org/1999/xlink name xlink:href chdata http://evil.example/p.png parent x.9}
            new {rid x.b type element name use parent 3f9c1a2b7d04.1 primary-weight 9}
            new {rid x.c type attr name href chdata #shape parent x.b}
        }]]
        set ops [dict get [lindex [wb_ev Edit] end] -ops]
        set svg [tacky whiteboard svg -acc $acc -jid juliet@capulet.lit -sid s9]
        list [lmap o $ops { list [dict get $o id] [dict get $o name] [dict get $o attrs] }] \
            [regexp -nocase {script|onclick|evil|style|foreign} $svg]
    } -result {{{x.4 rect {}} {x.9 image {}}} 0}

test whiteboard-edit-refuses-what-the-sanitiser-would-hide-all-or-nothing \
    {an op with a handler attribute, an external href or a script element refuses the whole call (WHITEBOARD BAD_OP) and nothing is sent; a reused id too} \
    {*}$wb_on -body {
        wb_join_psi s10
        $::_client conn clear
        set out {}
        foreach ops [list \
                [list [dict create op add name rect] [dict create op add name rect attrs [dict create onload x]]] \
                [list [dict create op add name image attrs [dict create xlink:href http://x/y.png]]] \
                [list [dict create op add name script]] \
                [list [dict create op add name rect id aa01bc02cd03.7]]] {
            catch {tacky whiteboard edit -acc $acc -jid juliet@capulet.lit -sid s10 -ops $ops} err opts
            lappend out [dict getdef $opts -errorcode ""]
        }
        list $out [llength [wb_written message]] \
            [llength [dict get [tacky whiteboard document -acc $acc -jid juliet@capulet.lit -sid s10] elements]]
    } -result {{{WHITEBOARD BAD_OP} {WHITEBOARD BAD_OP} {WHITEBOARD BAD_OP} {WHITEBOARD BAD_OP}} 0 2}

test whiteboard-a-stranger-proposal-is-not-told \
    {a proposal from someone without a subscription, calls from strangers off, is neither told nor answered} \
    {*}$wb_on -body {
        tacky setting set -key calls_from_strangers -value 0
        wb_feed [j message -from eve@else.example/psi -to user@test.example.com -type chat -id p9 {
            j propose -ns $NS_JMI -id s11 { j description -ns $NS_APP }
        }]
        tacky setting set -key calls_from_strangers -value ""
        list [llength [wb_ev Invite]] [llength [wb_written message]] [llength $::wb_calls]
    } -result {0 0 0}

# -- we invite Psi ----------------------------------------------------------

test whiteboard-inviting-proposes-then-initiates-as-psi-does \
    {invite proposes to the bare JID (the whiteboard description alone, type chat, store); Psi's proceed brings a session-initiate to its device: content whiteboard by the initiator, senders both, the SXE transport hosted by our full JID} \
    {*}$wb_on -body {
        set sid [tacky whiteboard invite -acc $acc -jid juliet@capulet.lit -title Plan]
        set p [lindex [wb_written message] end]
        wb_feed [j message -from $PSI -to $ME -type chat {
            j ringing -ns $NS_JMI -id $sid
        }]
        wb_feed [j message -from $PSI -to $ME -type chat {
            j proceed -ns $NS_JMI -id $sid
        }]
        set iq [lindex [wb_written iq] end]
        set c [xsearch $iq jingle content -get node]
        list [xsearch $p -get {@to @type}] [expr {[xsearch $p propose -ns $NS_JMI -get @id] eq $sid}] \
            [xsearch $p propose description -get ns] [xsearch $p store -get ns] \
            [xsearch $iq -get @to] [xsearch $iq jingle -get {@action @initiator}] \
            [xsearch $c -get {@creator @name @senders}] [xsearch $c transport -get ns] \
            [xsearch $c transport host -get body] [dict get [lindex [wb_ev State] end] -state]
    } -result [list {juliet@capulet.lit chat} 1 $NS_APP urn:xmpp:hints $PSI [list session-initiate $ME] \
        {initiator whiteboard both} $NS_TR $ME pending]

test whiteboard-as-host-we-offer-the-state-and-send-the-snapshot \
    {Psi's session-accept opens the board; our edit before Psi has the state is not sent; Psi's <connect/> gets a state-offer with the description, its accept-state the snapshot: document-begin with an empty data: prolog, the records with the SVG root and our path, document-end with empty last-sender and last-id; edits after it go live} \
    {*}$wb_on -body {
        set sid [tacky whiteboard invite -acc $acc -jid juliet@capulet.lit]
        wb_feed [j message -from $PSI -to $ME -type chat { j proceed -ns $NS_JMI -id $sid }]
        wb_ack_last $PSI
        wb_feed [j iq -type set -from $PSI -to $ME -id a1 {
            j jingle -ns $NS_J -action session-accept -sid $sid -responder $PSI {
                j content -creator initiator -name whiteboard -senders both {
                    j description -ns $NS_APP
                    j transport -ns $NS_TR { j host -body $ME }
                }
            }
        }]
        set open [dict get [lindex [wb_ev State] end] -state]
        $::_client conn clear
        tacky whiteboard edit -acc $acc -jid juliet@capulet.lit -sid $sid -ops [list [dict create op add name path attrs [dict create d M0,0]]]
        set before [llength [wb_written message]]
        wb_psi_sxe $sid 1 [list [j connect -ns $NS_SXE]]
        set offer [lindex [wb_sent_sxe $PSI] end]
        wb_psi_sxe $sid 2 [list [j accept-state -ns $NS_SXE]]
        set st [lindex [wb_sent_sxe $PSI] end]
        set kids [dict get $st children]
        set begin [lindex $kids 0]
        set end [lindex $kids end]
        set names [lmap e [lrange $kids 1 end-1] { dict getdef $e attrs name "" }]
        $::_client conn clear
        tacky whiteboard edit -acc $acc -jid juliet@capulet.lit -sid $sid -ops [list [dict create op add name rect]]
        list $open $before [dict get $offer tag] [xsearch $offer description -get ns] \
            [dict get $begin tag] [dict get $begin attrs prolog] $names \
            [dict get $end tag] [dict get $end attrs] [llength [wb_written message]]
    } -result [list open 0 state-offer $NS_APP document-begin data:text/xml, {svg version path d viewBox baseProfile} \
        document-end {last-sender {} last-id {}} 1]

test whiteboard-leaving-terminates-and-finishes \
    {leave on an open one-to-one board sends session-terminate (success) and JMI <finish/>; on an unanswered proposal a <retract/>} \
    {*}$wb_on -body {
        wb_join_psi s12
        $::_client conn clear
        tacky whiteboard leave -acc $acc -jid juliet@capulet.lit -sid s12
        set t [lindex [wb_written iq] end]
        set f [lindex [wb_written message] end]
        set sid [tacky whiteboard invite -acc $acc -jid juliet@capulet.lit]
        tacky whiteboard leave -acc $acc -jid juliet@capulet.lit -sid $sid
        set r [lindex [wb_written message] end]
        list [xsearch $t jingle -get @action] [xsearch $t jingle reason * -get tag] \
            [xsearch $f finish -ns $NS_JMI -get @id] [expr {[xsearch $r retract -ns $NS_JMI -get @id] eq $sid}] \
            [xsearch $r -get @to]
    } -result {session-terminate success s12 1 juliet@capulet.lit}

test whiteboard-a-restart-keeps-the-board-closed \
    {a board live when the module goes is listed again after it comes back, closed (reason restart), its drawing whole; copy_of starts a new board from it} \
    {*}$wb_on -body {
        wb_join_psi s13
        $::_client whiteboard SaveNow s13
        # The module's memory gone, as after a restart.
        set ns [namespace qualifiers [$::_client whiteboard info vars Sessions]]
        set ${ns}::Sessions {}
        set ${ns}::Loaded 0
        set row [lindex [tacky whiteboard sessions -acc $acc -jid juliet@capulet.lit] 0]
        set n [llength [dict get [tacky whiteboard document -acc $acc -jid juliet@capulet.lit -sid s13] elements]]
        set sid [tacky whiteboard invite -acc $acc -jid juliet@capulet.lit -copy_of s13]
        set m [llength [dict get [tacky whiteboard document -acc $acc -jid juliet@capulet.lit -sid $sid] elements]]
        tacky whiteboard forget -acc $acc -jid juliet@capulet.lit -sid s13
        list [dict get $row state] [dict get $row reason] $n $m \
            [catch {tacky whiteboard document -acc $acc -jid juliet@capulet.lit -sid s13}]
    } -result {closed restart 2 2 1}

# -- rooms (provisional) ----------------------------------------------------

proc wb_join_room {{features {http://jabber.org/protocol/muc}}} {
    $::_client muc join -jid $::ROOM -nick me
    set q ""
    foreach st [$::_client conn get_written] {
        if {[dict get $st tag] eq "iq" && [xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""} {
            set q $st
        }
    }
    wb_feed [j iq -type result -from $::ROOM -id [xsearch $q -get @id] {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category conference -type text -name Room
            foreach f $features { j feature -var $f }
        }
    }]
    foreach {nick self} {bob 0 me 1} {
        wb_feed [j presence -from $::ROOM/$nick {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role participant -affiliation member
                if {$self} { j status -code 110 }
            }
        }]
    }
    $::_client conn clear
}
proc wb_room_sxe {nick sid id type body} {
    set m [j message -from $::ROOM/$nick -to $::ME -type $type -id r$id]
    set sxe [j sxe -ns $::NS_SXE -session $sid -id $id]
    dict set sxe children $body
    set kids [list $sxe [j no-store -ns urn:xmpp:hints]]
    if {$type eq "chat"} { lappend kids [j x -ns http://jabber.org/protocol/muc#user] }
    dict set m children $kids
    wb_feed $m
}

test whiteboard-in-a-room-a-board-named-in-presence-is-joined-privately \
    {bob's room presence naming a board is an <Invite> from bob; accept sends <connect/> as groupchat; bob's private state-offer is accepted privately, his private snapshot opens the board, a later groupchat edit of his applies, and our presence names the board} \
    {*}$wb_on -body {
        wb_join_room
        wb_feed [j presence -from $ROOM/bob {
            j x -ns http://jabber.org/protocol/muc#user { j item -role participant -affiliation member }
            j sxe -ns $NS_SXE -session rb1 -name Sketch { j description -ns $NS_APP }
        }]
        set inv [lindex [wb_ev Invite] 0]
        tacky whiteboard accept -acc $acc -jid $ROOM -sid rb1
        set c [lindex [wb_written message] end]
        wb_room_sxe bob rb1 1 chat [list [j state-offer -ns $NS_SXE { j description -ns $NS_APP }]]
        set a [lindex [wb_written message] end]
        wb_room_sxe bob rb1 2 chat [list [wb_state {
            document-begin {prolog data:text/xml,}
            new {rid b.1 type element ns http://www.w3.org/2000/svg name svg}
            new {rid b.2 type element name rect parent b.1}
            document-end {last-sender {} last-id {}}
        }]]
        set open [dict get [lindex [wb_ev State] end] -state]
        wb_room_sxe bob rb1 3 groupchat [list [wb_state {new {rid b.3 type element name ellipse parent b.1 primary-weight 1}}]]
        set e [lindex [wb_ev Edit] end]
        set p [lindex [wb_written presence] end]
        list [dict get $inv -jid] [dict get $inv -from] [dict get $inv -title] \
            [xsearch $c -get {@to @type}] [xsearch $c sxe * -get tag] \
            [xsearch $a -get {@to @type}] [xsearch $a sxe * -get tag] $open \
            [dict get $e -from] [lmap o [dict get $e -ops] { dict get $o name }] \
            [xsearch $p sxe -ns $NS_SXE -get @session]
    } -result [list $ROOM?join bob Sketch [list $ROOM groupchat] connect [list $ROOM/bob chat] accept-state open \
        bob ellipse rb1]

test whiteboard-in-a-room-our-board-is-offered-to-a-joiner \
    {invite in a room opens the board at once and names it in our presence; bob's groupchat <connect/> gets a private state-offer, his accept-state the snapshot privately; our edits go as groupchat with no-store and their reflection is not applied again} \
    {*}$wb_on -body {
        wb_join_room
        set sid [tacky whiteboard invite -acc $acc -jid $ROOM -title Team]
        set p [lindex [wb_written presence] end]
        set st [dict get [lindex [wb_ev State] end] -state]
        tacky whiteboard edit -acc $acc -jid $ROOM -sid $sid -ops [list [dict create op add name rect id r1]]
        set g [lindex [wb_written message] end]
        set n [llength [wb_ev Edit]]
        # The room reflects ours back.
        set refl $g
        dict set refl attrs from $ROOM/me
        dict set refl attrs to $ME
        wb_feed $refl
        set reflected [expr {[llength [wb_ev Edit]] - $n}]
        $::_client conn clear
        wb_room_sxe bob $sid 1 groupchat [list [j connect -ns $NS_SXE]]
        set o [lindex [wb_written message] end]
        wb_room_sxe bob $sid 2 chat [list [j accept-state -ns $NS_SXE]]
        set s [lindex [wb_written message] end]
        set end [lindex [xsearch $s sxe state * -gather node] end]
        list [expr {[xsearch $p sxe -ns $NS_SXE -get {@session @name}] eq [list $sid Team]}] $st \
            [xsearch $g -get {@to @type}] [expr {[xsearch $g no-store] ne ""}] $reflected \
            [xsearch $o -get {@to @type}] [xsearch $o sxe * -get tag] \
            [xsearch $s -get {@to @type}] [dict get $end tag] [dict get $end attrs last-sender]
    } -result [list 1 open [list $ROOM groupchat] 1 0 [list $ROOM/bob chat] state-offer \
        [list $ROOM/bob chat] document-end $ROOM/me]

# -- more of the one-to-one wire ----------------------------------------------

test whiteboard-edits-while-the-state-comes-are-replayed-after-it \
    {an edit of Psi's that arrives between accept-state and the end of its snapshot is held and applied after the snapshot, in one more <Edit>} \
    {*}$wb_on -body {
        wb_psi_propose s20
        tacky whiteboard accept -acc $acc -jid juliet@capulet.lit -sid s20
        wb_psi_initiate s20
        wb_ack_last $PSI
        wb_psi_sxe s20 1 [list [j state-offer -ns $NS_SXE { j description -ns $NS_APP }]]
        wb_psi_sxe s20 9 [list [wb_state {set {target aa01bc02cd03.8 version 3 chdata 77}}]]
        wb_psi_snapshot s20
        set e [wb_ev Edit]
        set doc [tacky whiteboard document -acc $acc -jid juliet@capulet.lit -sid s20]
        list [lmap x $e { dict get $x -reset }] [dict get [lindex [dict get $doc elements] 0] attrs x]
    } -result {{1 0} 77}

test whiteboard-a-proposal-from-the-archive-or-a-room-occupant-is-not-told \
    {a proposal carrying a <delay/> (offline or archived; Psi ignores spooled ones) and one from a room's occupant ring nothing} \
    {*}$wb_on -body {
        wb_feed [j message -from $PSI -to user@test.example.com -type chat -id p2 {
            j propose -ns $NS_JMI -id s21 { j description -ns $NS_APP }
            j delay -ns urn:xmpp:delay -stamp 2026-11-23T10:00:00Z -from capulet.lit
        }]
        wb_join_room
        wb_feed [j message -from $ROOM/bob -to user@test.example.com -type chat -id p3 {
            j propose -ns $NS_JMI -id s22 { j description -ns $NS_APP }
        }]
        list [llength [wb_ev Invite]] [llength [wb_written message]] [llength $::wb_calls]
    } -result {0 0 0}

test whiteboard-a-room-occupants-direct-session-is-an-invitation \
    {Psi's bare session-initiate from an occupant of a room we are in (no proposal) is acked and told as an <Invite> of room/nick from the nick; accept answers session-accept at once} \
    {*}$wb_on -body {
        wb_join_room
        wb_feed [j iq -type set -from $ROOM/bob -to $ME -id d1 {
            j jingle -ns $NS_J -action session-initiate -initiator $ROOM/bob -sid s23 {
                j content -creator initiator -name whiteboard {
                    j description -ns $NS_APP
                    j transport -ns $NS_TR { j host -body $ROOM/bob }
                }
            }
        }]
        set ack [lindex [wb_written iq] 0]
        set inv [lindex [wb_ev Invite] 0]
        tacky whiteboard accept -acc $acc -jid $ROOM/bob -sid s23
        set a [lindex [wb_written iq] end]
        list [xsearch $ack -get @type] [dict get $inv -jid] [dict get $inv -from] \
            [xsearch $a -get @to] [xsearch $a jingle -get @action]
    } -result [list result $ROOM/bob bob $ROOM/bob session-accept]

test whiteboard-what-a-whiteboard-session-takes-and-refuses \
    {an initiate without a host, with two contents or with an encryption is bad-request; mid-session a content-add is acked and content-rejected (one board per session) and a transport-replace acked and transport-rejected (we offer no other transport)} \
    {*}$wb_on -body {
        set out {}
        foreach variant {nohost two enc} {
            $::_client conn clear
            wb_feed [j iq -type set -from $PSI -to $ME -id v$variant {
                j jingle -ns $NS_J -action session-initiate -initiator $PSI -sid x$variant {
                    j content -creator initiator -name whiteboard {
                        j description -ns $NS_APP
                        if {$variant eq "enc"} {
                            j transport -ns $NS_TR -encryption urn:xmpp:omemo:2 { j host -body $PSI }
                        } elseif {$variant eq "nohost"} {
                            j transport -ns $NS_TR
                        } else {
                            j transport -ns $NS_TR { j host -body $PSI }
                        }
                    }
                    if {$variant eq "two"} {
                        j content -creator initiator -name whiteboard-2 {
                            j description -ns $NS_APP
                            j transport -ns $NS_TR { j host -body $PSI }
                        }
                    }
                }
            }]
            lappend out [xsearch [lindex [wb_written iq] end] error bad-request -get tag]
        }
        wb_join_psi s24
        $::_client conn clear
        wb_feed [j iq -type set -from $PSI -to $ME -id ca {
            j jingle -ns $NS_J -action content-add -sid s24 {
                j content -creator initiator -name whiteboard-2 { j description -ns $NS_APP }
            }
        }]
        wb_feed [j iq -type set -from $PSI -to $ME -id tr {
            j jingle -ns $NS_J -action transport-replace -sid s24 {
                j content -creator initiator -name whiteboard {
                    j transport -ns urn:xmpp:jingle:transports:ice:0
                }
            }
        }]
        set w [wb_written iq]
        lappend out [lmap i $w { list [xsearch $i -get @type] [xsearch $i jingle -get @action] }] \
            [xsearch [lindex $w 1] jingle reason * -get tag]
    } -result {bad-request bad-request bad-request {{result {}} {set content-reject} {result {}} {set transport-reject}} incompatible-parameters}

test whiteboard-a-fresh-stream-or-the-setting-off-ends-live-boards \
    {a fresh (unresumed) stream closes every live board (reason failed); turning whiteboard_enabled off leaves an open one (session-terminate sent, reason left)} \
    {*}$wb_on -body {
        wb_join_psi s25
        $::_client conn fire_ready 0
        update
        set a [dict get [lindex [wb_ev State] end] -reason]
        wb_feed [j message -from $PSI -to user@test.example.com -type chat -id p4 {
            j propose -ns $NS_JMI -id s26 { j description -ns $NS_APP }
        }]
        tacky whiteboard accept -acc $acc -jid juliet@capulet.lit -sid s26
        wb_psi_initiate s26 j26
        wb_ack_last $PSI
        wb_psi_sxe s26 1 [list [j state-offer -ns $NS_SXE { j description -ns $NS_APP }]]
        wb_psi_snapshot s26
        $::_client conn clear
        tacky setting set -key whiteboard_enabled -value 0
        set st [lindex [wb_ev State] end]
        list $a [dict get $st -sid] [dict get $st -reason] \
            [xsearch [lindex [wb_written iq] end] jingle -get @action]
    } -result {failed s26 left session-terminate}

test whiteboard-another-device-of-ours-answering-ends-the-invitation-here \
    {the carbon of our other device's <proceed/> to Psi closes the invitation here (reason elsewhere) without an answer of ours} \
    {*}$wb_on -body {
        wb_psi_propose s27
        $::_client conn clear
        wb_feed [j message -from user@test.example.com/phone -to $PSI -type chat {
            j proceed -ns $NS_JMI -id s27
        }]
        set st [lindex [wb_ev State] end]
        list [dict get $st -state] [dict get $st -reason] [llength [wb_written]]
    } -result {closed elsewhere 0}

test whiteboard-psi-declining-our-invitation-closes-it \
    {Psi's <reject/> of our proposal closes the board, reason declined} \
    {*}$wb_on -body {
        set sid [tacky whiteboard invite -acc $acc -jid juliet@capulet.lit]
        wb_feed [j message -from $PSI -to $ME -type chat { j reject -ns $NS_JMI -id $sid }]
        set st [lindex [wb_ev State] end]
        list [dict get $st -state] [dict get $st -reason]
    } -result {closed declined}

test whiteboard-moves-and-removes-are-told-as-ops \
    {our move to the bottom (before the first element) and Psi's remove of a g are a move op with its before and one remove (the subtree implied)} \
    {*}$wb_on -body {
        wb_join_psi s28
        tacky whiteboard edit -acc $acc -jid juliet@capulet.lit -sid s28 -ops [list \
            [dict create op add name g id grp] [dict create op add name path parent grp id p1]]
        tacky whiteboard edit -acc $acc -jid juliet@capulet.lit -sid s28 -ops [list \
            [dict create op move id grp before aa01bc02cd03.7]]
        set mv [dict get [lindex [wb_ev Edit] end] -ops]
        set order [lmap e [dict get [tacky whiteboard document -acc $acc -jid juliet@capulet.lit -sid s28] elements] { dict get $e id }]
        wb_psi_sxe s28 4 [list [wb_state {remove {target grp}}]]
        set rm [dict get [lindex [wb_ev Edit] end] -ops]
        list $mv $order $rm
    } -result {{{op move id grp parent {} before aa01bc02cd03.7}} {grp p1 aa01bc02cd03.7 aa01bc02cd03.a} {{op remove id grp}}}

test whiteboard-in-a-room-a-joiner-skips-what-the-snapshot-holds \
    {groupchat edits arriving while a room board's state comes are held: those up to the snapshot's last-sender/last-id are in it and skipped, the later ones applied after it; a second state-offer is refused} \
    {*}$wb_on -body {
        wb_join_room
        wb_feed [j presence -from $ROOM/bob {
            j x -ns http://jabber.org/protocol/muc#user { j item -role participant -affiliation member }
            j sxe -ns $NS_SXE -session rb2 { j description -ns $NS_APP }
        }]
        tacky whiteboard accept -acc $acc -jid $ROOM -sid rb2
        wb_room_sxe bob rb2 1 chat [list [j state-offer -ns $NS_SXE { j description -ns $NS_APP }]]
        wb_room_sxe carol rb2 1 chat [list [j state-offer -ns $NS_SXE { j description -ns $NS_APP }]]
        set refused [lindex [wb_written message] end]
        wb_room_sxe bob rb2 2 groupchat [list [wb_state {set {target b.2x version 1 chdata 5}}]]
        wb_room_sxe bob rb2 3 groupchat [list [wb_state {set {target b.2x version 2 chdata 6}}]]
        wb_room_sxe bob rb2 4 chat [list [wb_state [list \
            document-begin {prolog data:text/xml,} \
            new {rid b.1 type element ns http://www.w3.org/2000/svg name svg} \
            new {rid b.2 type element name rect parent b.1} \
            new {rid b.2x type attr name x chdata 5 parent b.2 version 1} \
            document-end [list last-sender $ROOM/bob last-id 2]]]]
        set doc [tacky whiteboard document -acc $acc -jid $ROOM -sid rb2]
        list [xsearch $refused -get @to] [xsearch $refused sxe * -get tag] \
            [dict get [lindex [dict get $doc elements] 0] attrs x] [dict get [lindex [wb_ev State] end] -state]
    } -result [list $ROOM/carol refuse-state 6 open]

test whiteboard-past-the-live-bound-invitations-are-dropped \
    {with MAX_LIVE boards not closed, another proposal is not told and invite is refused WHITEBOARD BUSY} \
    {*}$wb_on -body {
        set saved $::tacky_whiteboard::MAX_LIVE
        set ::tacky_whiteboard::MAX_LIVE 1
        try {
            wb_psi_propose s30
            wb_feed [j message -from $PSI -to user@test.example.com -type chat -id p5 {
                j propose -ns $NS_JMI -id s31 { j description -ns $NS_APP }
            }]
            set code [catch {tacky whiteboard invite -acc $acc -jid juliet@capulet.lit} err opts]
        } finally {
            set ::tacky_whiteboard::MAX_LIVE $saved
        }
        list [lmap e [wb_ev Invite] { dict get $e -sid }] [dict get $opts -errorcode]
    } -result {s30 {WHITEBOARD BUSY}}

# -- the sanitiser's grammars (review WBR C1, H1, L1, L3) -----------------

# Psi's <new/>s of one $elem under the root carrying attribute $name =
# $value each (rids w.N), applied as one edit; the host's attrs of each.
proc wb_rect_attrs {sid id pairs {elem rect}} {
    set edits {}
    set n 0
    foreach {name value} $pairs {
        incr n
        lappend edits new [list rid w$id.$n type element name $elem parent 3f9c1a2b7d04.1 primary-weight [expr {10 + $n}]]
        lappend edits new [list rid w$id.$n.a type attr name $name chdata $value parent w$id.$n]
    }
    wb_psi_sxe $sid $id [list [wb_state $edits]]
    set doc [tacky whiteboard document -acc $::acc -jid juliet@capulet.lit -sid $sid]
    set out {}
    foreach e [dict get $doc elements] {
        if {[string match w$id.* [dict get $e id]]} { lappend out [dict get $e attrs] }
    }
    return $out
}

test whiteboard-css-escapes-and-image-functions-never-pass \
    {mask, clip-path and marker-* are gone, and a fill or stroke whose value hides a URL from a naive url( check (u\rl(, \75 rl(, image-set, -webkit-image-set, cross-fade, src(, upper case, spaces, quotes) is dropped; only a colour keyword or hex stands} \
    {*}$wb_on -body {
        wb_join_psi c1
        set evil {}
        foreach v [list {u\rl(https://evil.example/t.png)} {\75 rl(https://evil.example/t.png)} \
                {image-set('https://evil.example/t.png' 1x)} {-webkit-image-set(url(https://e.example/x) 1x)} \
                {cross-fade(url(https://e.example/x), red)} {src("https://e.example/x")} \
                {URL(https://e.example/x)} {url( #ok)} {url(#ok)} {red\;} {"red"} {#ff0000 url(x)}] {
            lappend evil fill $v stroke $v
        }
        foreach n {mask clip-path marker-start marker-mid marker-end} {
            lappend evil $n url(#ok)
        }
        set got [wb_rect_attrs c1 10 $evil]
        set ok [wb_rect_attrs c1 11 {fill red stroke #0f0 fill none stroke currentColor fill #11223344 stroke Blue}]
        list [lsort -unique $got] $ok
    } -result {{{}} {{fill red} {stroke #0f0} {fill none} {stroke currentColor} {fill #11223344} {stroke Blue}}}

test whiteboard-each-attribute-has-its-grammar \
    {numbers, lengths, path data, points, transforms of numbers, keywords and ids pass; a function, a backslash, a quote or a stray letter in any of them does not} \
    {*}$wb_on -body {
        set good {x 10 width 50% stroke-width 2.5px opacity .5 transform {matrix(1 0 0 1 10 -5) rotate(45)}
            fill-rule evenodd stroke-linecap round id e1a2 vector-effect non-scaling-stroke}
        set bad {x 10q width calc(1px) stroke-width {2\70 x} opacity 'a' transform {translate(url(#a))}
            fill-rule {evenodd;} stroke-linecap Round id {a b} vector-effect inherit
            transform {matrix(1 0 0 1 0 0) foo(1)} d {M 0 0}}
        wb_join_psi c2
        set g [wb_rect_attrs c2 10 $good]
        set b [wb_rect_attrs c2 11 $bad]
        set pg [wb_rect_attrs c2 12 {d {M 1 1 L 5e2,5 Z} d {m1-1c.5.5 1 1 2 2z}} path]
        set pb [wb_rect_attrs c2 13 {d {M 1 1 url(x)} d {M 1 1 \75} d {M1 1"} x 1} path]
        set lg [wb_rect_attrs c2 14 {points {1,2 3,4 5e1 6}} polyline]
        set lb [wb_rect_attrs c2 15 {points {1,2 (3)}} polyline]
        list [llength [lsearch -all -exact $g {}]] [lsort -unique $b] [llength [lsearch -all -exact $pg {}]] \
            [lsort -unique $pb] $lg [lsort -unique $lb]
    } -result {0 {{}} 0 {{}} {{points {1,2 3,4 5e1 6}}} {{}}}

test whiteboard-only-psis-elements-are-shown \
    {use, symbol, pattern, marker, mask, clipPath, defs, a gradient, tspan, title and a rect inside a rect are hidden (no instance to multiply, nothing to reference); svg, g, path, line, rect, circle, ellipse, polyline, polygon, text and image are shown, a g's children too} \
    {*}$wb_on -body {
        wb_join_psi c3
        set edits {}
        set n 0
        foreach name {use symbol pattern marker mask clipPath defs linearGradient radialGradient tspan title desc
                g path line rect circle ellipse polyline polygon text image} {
            incr n
            lappend edits new [list rid h.$n type element name $name parent 3f9c1a2b7d04.1 primary-weight [expr {10 + $n}]]
        }
        lappend edits new {rid h.in type element name rect parent h.13} \
            new {rid h.nest type element name rect parent h.16}
        wb_psi_sxe c3 10 [list [wb_state $edits]]
        set doc [tacky whiteboard document -acc $acc -jid juliet@capulet.lit -sid c3]
        lmap e [dict get $doc elements] {
            if {![string match h.* [dict get $e id]]} continue
            list [dict get $e name] [dict get $e parent]
        }
    } -result {{g {}} {rect h.13} {path {}} {line {}} {rect {}} {circle {}} {ellipse {}} {polyline {}} {polygon {}} {text {}} {image {}}}

test whiteboard-use-is-refused-to-the-host-too \
    {edit refuses a use, a pattern, a marker or a mask element and a url() value, all or nothing} \
    {*}$wb_on -body {
        wb_join_psi c4
        set out {}
        foreach ops [list [list [dict create op add name use attrs [dict create href #x]]] \
                [list [dict create op add name pattern]] [list [dict create op add name marker]] \
                [list [dict create op add name mask]] \
                [list [dict create op add name rect attrs [dict create fill url(#a)]]] \
                [list [dict create op add name rect attrs [dict create clip-path url(#a)]]]] {
            catch {tacky whiteboard edit -acc $acc -jid juliet@capulet.lit -sid c4 -ops $ops} err opts
            lappend out [dict getdef $opts -errorcode ""]
        }
        lsort -unique $out
    } -result {{WHITEBOARD BAD_OP}}

test whiteboard-an-upper-case-href-never-reaches-the-export \
    {HREF, Href, xlink:HREF and an un-namespaced xlink:href are not href: dropped from the element and from whiteboard svg (an HTML parser would lower-case them into a live link)} \
    {*}$wb_on -body {
        wb_join_psi c5
        wb_psi_sxe c5 10 [list [wb_state {
            new {rid u.1 type element name image parent 3f9c1a2b7d04.1 primary-weight 20}
            new {rid u.1.a type attr name HREF chdata https://evil.example/x parent u.1}
            new {rid u.1.b type attr name Href chdata https://evil.example/y parent u.1 primary-weight 1}
            new {rid u.1.c type attr ns http://www.w3.org/1999/xlink name xlink:HREF chdata https://evil.example/z parent u.1 primary-weight 2}
            new {rid u.1.d type attr name xlink:href chdata https://evil.example/w parent u.1 primary-weight 3}
            new {rid u.1.e type attr name X chdata 5 parent u.1 primary-weight 4}
        }]]
        set svg [tacky whiteboard svg -acc $acc -jid juliet@capulet.lit -sid c5]
        set doc [tacky whiteboard document -acc $acc -jid juliet@capulet.lit -sid c5]
        list [regexp -nocase {evil|HREF="h} $svg] [dict get [lindex [dict get $doc elements] end] attrs]
    } -result {0 {}}

test whiteboard-a-picture-is-shown-only-within-4096-pixels-a-side \
    {a PNG, GIF, JPEG or WebP data: picture whose header says at most 4096 x 4096 is shown; one larger (a decompression bomb), one whose bytes are no picture of its type, or one with no header is dropped} \
    {*}$wb_on -body {
        wb_join_psi c6
        set pairs {}
        foreach {type w h} {png 1600 1200 gif 10 10 jpeg 4096 300 webp 640 480
                png 30000 30000 gif 5000 1 jpeg 300 4097 webp 16383 2} {
            lappend pairs [wb_picture $type $w $h]
        }
        lappend pairs [string map {image/png image/gif} [wb_picture png 10 10]] {data:image/png;base64,} \
            "data:image/jpeg;base64,[binary encode base64 \xff\xd8\xff\xd9]"
        set edits {}
        set n 0
        foreach v $pairs {
            incr n
            lappend edits new [list rid i.$n type element name image parent 3f9c1a2b7d04.1 primary-weight [expr {30 + $n}]] \
                new [list rid i.$n.h type attr ns http://www.w3.org/1999/xlink name xlink:href chdata $v parent i.$n]
        }
        wb_psi_sxe c6 10 [list [wb_state $edits]]
        set doc [tacky whiteboard document -acc $acc -jid juliet@capulet.lit -sid c6]
        lmap e [dict get $doc elements] {
            if {![string match i.* [dict get $e id]]} continue
            dict exists $e attrs xlink:href
        }
    } -result {1 1 1 1 0 0 0 0 0 0 0}

# -- depth, the store and a broken board (review WBR H2, H3, M4) ------------

proc wb_sessions {} {
    set [$::_client whiteboard info vars Sessions]
}

test whiteboard-a-peers-moves-never-nest-past-the-bound \
    {Psi builds two chains of 31 g and moves the top of one under the leaf of the other: the move is refused (the old parent stays), no element is deeper than 32 levels, and the board still answers document and svg} \
    {*}$wb_on -body {
        wb_join_psi d1
        set edits {}
        foreach chain {d e} w {20 21} {
            set p 3f9c1a2b7d04.1
            for {set i 1} {$i <= 31} {incr i} {
                lappend edits new [list rid $chain.$i type element name g parent $p primary-weight $w]
                set p $chain.$i
            }
        }
        wb_psi_sxe d1 10 [list [wb_state $edits]]
        wb_psi_sxe d1 11 [list [wb_state {set {target d.1 version 1 parent e.31}}]]
        set doc [dict get [wb_sessions] d1 doc]
        set deepest 0
        dict for {rid rec} [dict get $doc records] {
            set deepest [expr {max($deepest, [sxe::depth $doc $rid])}]
        }
        list [sxe::get $doc d.1 parent] [expr {$deepest <= 32}] \
            [llength [dict get [tacky whiteboard document -acc $acc -jid juliet@capulet.lit -sid d1] elements]] \
            [string length [tacky whiteboard svg -acc $acc -jid juliet@capulet.lit -sid d1]]
    } -match glob -result {3f9c1a2b7d04.1 1 64 *}

test whiteboard-a-move-too-deep-is-refused-to-the-host \
    {edit's move of a g whose subtree would go past 32 levels is WHITEBOARD BAD_OP} \
    {*}$wb_on -body {
        wb_join_psi d2
        set ops {}
        set p ""
        for {set i 1} {$i <= 20} {incr i} {
            lappend ops [dict create op add name g id a$i parent $p]
            set p a$i
        }
        set p ""
        for {set i 1} {$i <= 20} {incr i} {
            lappend ops [dict create op add name g id b$i parent $p]
            set p b$i
        }
        tacky whiteboard edit -acc $acc -jid juliet@capulet.lit -sid d2 -ops $ops
        catch {tacky whiteboard edit -acc $acc -jid juliet@capulet.lit -sid d2 -ops [list [dict create op move id a1 parent b20]]} err opts
        list [dict get $opts -errorcode] [sxe::get [dict get [wb_sessions] d2 doc] a1 parent]
    } -result {{WHITEBOARD BAD_OP} 3f9c1a2b7d04.1}

test whiteboard-a-broken-kept-board-hides-no-other \
    {after a restart a kept board whose row is no map is skipped and one whose drawing cannot be read is listed with an empty drawing; the boards after them load and answer, and the drawings are read only when asked for} \
    {*}$wb_on -body {
        set a [$::_client account_id]
        set good [sxe::new p]
        set root [sxe::local_new good element [dict create ns $NS_SVG name svg]]
        sxe::local_new good element [dict create parent $root name rect]
        set meta [dict create chat juliet@capulet.lit kind chat from "" mine 1 state closed reason left \
            title "" started 1 updated 1 rev 1 authors {}]
        [$::_client store] commit [list \
            [::tacky::core::storage::op_module_put_text $a whiteboard a0 "\{not a map"] \
            [::tacky::core::storage::op_module_put_text $a whiteboard a1 $meta] \
            [::tacky::core::storage::op_module_put_text $a whiteboard_doc a1 {1 p 0 {} {x {type element}} {}}] \
            [::tacky::core::storage::op_module_put_text $a whiteboard b2 $meta] \
            [::tacky::core::storage::op_module_put_text $a whiteboard_doc b2 [sxe::serialize $good]]]
        set ns [namespace qualifiers [$::_client whiteboard info vars Sessions]]
        set ${ns}::Sessions {}
        set ${ns}::Loaded 0
        set rows [lsort [lmap r [tacky whiteboard sessions -acc $acc] { dict get $r sid }]]
        set lazy [lmap sid {a1 b2} { dict get [wb_sessions] $sid loaded }]
        set n1 [llength [dict get [tacky whiteboard document -acc $acc -jid juliet@capulet.lit -sid a1] elements]]
        set n2 [llength [dict get [tacky whiteboard document -acc $acc -jid juliet@capulet.lit -sid b2] elements]]
        list $rows $lazy $n1 $n2 [dict get [wb_sessions] b2 loaded]
    } -result {{a1 b2} {0 0} 0 1 1}

test whiteboard-a-failing-board-never-swallows-a-message \
    {an error inside the whiteboard's message handling is logged and the message goes on down the chain: a chat message with a body and an <sxe/> of a broken board is still stored and told} \
    {*}$wb_on -body {
        set ::wb_new {}
        tacky listen -tag wbnew message <New> {apply {{ev} { lappend ::wb_new $ev }}}
        set var [$::_client whiteboard info vars Sessions]
        dict set $var zz {not a board}
        set m [j message -from $PSI -to $ME -type chat -id b1 { j body -body hello }]
        set sxe [j sxe -ns $NS_SXE -session zz -id 1]
        dict lappend m children $sxe
        wb_feed $m
        llength $::wb_new
    } -result 1

test whiteboard-the-store-keeps-no-history \
    {forty one-character sets of a 200 KiB picture: the board's stored drawing is under twice the picture (no copies per version)} \
    {*}$wb_on -body {
        wb_join_psi d3
        set big ${PNG}[string repeat A 204800]
        wb_psi_sxe d3 10 [list [wb_state [list \
            new {rid g.1 type element name image parent 3f9c1a2b7d04.1 primary-weight 9} \
            new [list rid g.1.h type attr ns http://www.w3.org/1999/xlink name xlink:href chdata $big parent g.1]]]]
        for {set v 1} {$v <= 40} {incr v} {
            wb_psi_sxe d3 [expr {10 + $v}] [list [wb_state [list set [list target g.1.h version $v replacefrom 100 replacen 1 chdata B]]]]
        }
        $::_client whiteboard SaveNow d3
        set text [[$::_client store] module_get_text [$::_client account_id] whiteboard_doc d3]
        expr {[string length $text] < 2 * [string length $big]}
    } -result 1

# -- rooms: who offers, how many invitations, what a joiner holds ------------
# (review WBR M1, M2, M3, M4)

proc wb_room_presence {nick args} {
    wb_feed [j presence -from $::ROOM/$nick {
        j x -ns http://jabber.org/protocol/muc#user { j item -role participant -affiliation member }
        foreach sid $args { j sxe -ns $::NS_SXE -session $sid { j description -ns $::NS_APP } }
    }]
}
proc wb_room_offer {nick sid id} {
    wb_room_sxe $nick $sid $id chat [list [j state-offer -ns $::NS_SXE { j description -ns $::NS_APP }]]
}
# The private <sxe/> children we sent to $nick, their tags.
proc wb_sent_to {nick} {
    lmap c [wb_sent_sxe $::ROOM/$nick] { dict get $c tag }
}
proc wb_wait {ms} {
    after $ms {set ::wb_waited 1}
    vwait ::wb_waited
}

test whiteboard-in-a-room-only-an-announcer-offers-the-starter-first \
    {joining bob's board: mallory, who does not name it, is refused; carol, who names it, is kept waiting while bob (the starter) may still answer; bob's offer is taken and carol's refused; the drawing's <Edit> names bob} \
    {*}$wb_on -body {
        wb_join_room
        wb_room_presence bob rb5
        wb_room_presence carol rb5
        tacky whiteboard accept -acc $acc -jid $ROOM -sid rb5
        $::_client conn clear
        wb_room_offer mallory rb5 1
        wb_room_offer carol rb5 1
        set early [list [wb_sent_to mallory] [wb_sent_to carol]]
        wb_room_offer bob rb5 1
        wb_room_sxe bob rb5 2 chat [list [wb_state {
            document-begin {prolog data:text/xml,}
            new {rid b.1 type element ns http://www.w3.org/2000/svg name svg}
            new {rid b.2 type element name rect parent b.1}
            document-end {last-sender {} last-id {}}
        }]]
        list $early [wb_sent_to bob] [wb_sent_to carol] [dict get [lindex [wb_ev Edit] end] -from] \
            [dict get [lindex [wb_ev State] end] -state]
    } -result {{refuse-state {}} accept-state refuse-state bob open}

test whiteboard-in-a-room-another-announcer-is-taken-when-the-starter-is-late \
    {when bob (the starter) offers nothing within STARTER_WAIT_MS, carol's waiting offer is taken} \
    {*}$wb_on -body {
        set saved $::tacky_whiteboard::STARTER_WAIT_MS
        set ::tacky_whiteboard::STARTER_WAIT_MS 50
        try {
            wb_join_room
            wb_room_presence bob rb6
            wb_room_presence carol rb6
            tacky whiteboard accept -acc $acc -jid $ROOM -sid rb6
            $::_client conn clear
            wb_room_offer carol rb6 1
            set before [wb_sent_to carol]
            wb_wait 120
            list $before [wb_sent_to carol]
        } finally {
            set ::tacky_whiteboard::STARTER_WAIT_MS $saved
        }
    } -result {{} accept-state}

test whiteboard-room-invitations-have-their-own-small-bound \
    {with MAX_LIVE 1, room invitations do not take the live slot: a contact's proposal is still told; an occupant names one board (the first), a room keeps the two it has (a third nick's fresh board pushes none out, WBR2 L-b)} \
    {*}$wb_on -body {
        set saved $::tacky_whiteboard::MAX_LIVE
        set ::tacky_whiteboard::MAX_LIVE 1
        try {
            wb_join_room
            wb_room_presence bob x1 x2 x3
            wb_room_presence carol y1
            wb_room_presence dave z1
            wb_psi_propose s40
            set rows [tacky whiteboard sessions -acc $acc -jid $ROOM]
            list [lsort [lmap r $rows { if {[dict get $r state] ne "invited"} continue; dict get $r sid }]] \
                [lmap e [wb_ev Invite] { dict get $e -sid }]
        } finally {
            set ::tacky_whiteboard::MAX_LIVE $saved
        }
    } -result {{x1 y1} {x1 y1 s40}}

test whiteboard-a-joiner-holds-a-bounded-number-of-bytes \
    {edits held while the state comes are bounded in bytes too: past MAX_BUFFER_BYTES the join fails} \
    {*}$wb_on -body {
        set saved $::tacky_whiteboard::MAX_BUFFER_BYTES
        set ::tacky_whiteboard::MAX_BUFFER_BYTES 1000
        try {
            wb_psi_propose s41
            tacky whiteboard accept -acc $acc -jid juliet@capulet.lit -sid s41
            wb_psi_initiate s41
            wb_ack_last $PSI
            wb_psi_sxe s41 1 [list [j state-offer -ns $NS_SXE { j description -ns $NS_APP }]]
            wb_psi_sxe s41 2 [list [wb_state [list set [list target x version 1 chdata [string repeat a 2000]]]]]
            set st [lindex [wb_ev State] end]
            list [dict get $st -state] [dict get $st -reason]
        } finally {
            set ::tacky_whiteboard::MAX_BUFFER_BYTES $saved
        }
    } -result {closed failed}

test whiteboard-a-connect-is-answered-once-a-minute \
    {as a one-to-one host, Psi's <connect/> twice gets one state-offer; in our room board bob's twice gets one, and with MAX_OFFERS waiting no one else is offered} \
    {*}$wb_on -body {
        set sid [tacky whiteboard invite -acc $acc -jid juliet@capulet.lit]
        wb_feed [j message -from $PSI -to $ME -type chat { j proceed -ns $NS_JMI -id $sid }]
        wb_ack_last $PSI
        wb_feed [j iq -type set -from $PSI -to $ME -id a9 {
            j jingle -ns $NS_J -action session-accept -sid $sid -responder $PSI {
                j content -creator initiator -name whiteboard -senders both {
                    j description -ns $NS_APP
                    j transport -ns $NS_TR { j host -body $ME }
                }
            }
        }]
        $::_client conn clear
        wb_psi_sxe $sid 1 [list [j connect -ns $NS_SXE]]
        wb_psi_sxe $sid 2 [list [j connect -ns $NS_SXE]]
        set one [llength [lsearch -all [lmap c [wb_sent_sxe $PSI] { dict get $c tag }] state-offer]]
        set saved $::tacky_whiteboard::MAX_OFFERS
        set ::tacky_whiteboard::MAX_OFFERS 1
        try {
            wb_join_room
            set rsid [tacky whiteboard invite -acc $acc -jid $ROOM]
            $::_client conn clear
            wb_room_sxe bob $rsid 1 groupchat [list [j connect -ns $NS_SXE]]
            wb_room_sxe bob $rsid 2 groupchat [list [j connect -ns $NS_SXE]]
            wb_room_sxe carol $rsid 1 groupchat [list [j connect -ns $NS_SXE]]
        } finally {
            set ::tacky_whiteboard::MAX_OFFERS $saved
        }
        list $one [wb_sent_to bob] [wb_sent_to carol]
    } -result {1 state-offer {}}

test whiteboard-in-a-room-only-the-starter-answers-a-joiner \
    {on bob's board we joined, carol's <connect/> gets no offer of ours while bob names the board; once bob no longer does, we answer} \
    {*}$wb_on -body {
        wb_join_room
        wb_room_presence bob rb7
        tacky whiteboard accept -acc $acc -jid $ROOM -sid rb7
        wb_room_offer bob rb7 1
        wb_room_sxe bob rb7 2 chat [list [wb_state {
            document-begin {prolog data:text/xml,}
            new {rid b.1 type element ns http://www.w3.org/2000/svg name svg}
            document-end {last-sender {} last-id {}}
        }]]
        wb_room_presence carol rb7
        $::_client conn clear
        wb_room_sxe carol rb7 1 groupchat [list [j connect -ns $NS_SXE]]
        set while [wb_sent_to carol]
        wb_room_presence bob
        wb_room_sxe carol rb7 2 groupchat [list [j connect -ns $NS_SXE]]
        list $while [wb_sent_to carol]
    } -result {{} state-offer}

# -- what else comes with a whiteboard (review WBR L2, L6, L7) ----------------

test whiteboard-a-room-message-with-a-body-and-sxe-still-shows-its-body \
    {a groupchat message carrying a body and an <sxe/> (of a board we have, or not) is shown like any other: the whiteboard takes the payload and does not swallow the body} \
    {*}$wb_on -body {
        set ::wb_new {}
        tacky listen -tag wbnew message <New> {apply {{ev} { lappend ::wb_new $ev }}}
        wb_join_room
        foreach {sid id} {unknown 1} {
            set m [j message -from $ROOM/bob -to $ME -type groupchat -id g$id { j body -body "look here" }]
            set sxe [j sxe -ns $NS_SXE -session $sid -id $id]
            dict lappend m children $sxe
            wb_feed $m
        }
        llength $::wb_new
    } -result 1

test whiteboard-an-offer-of-a-call-with-a-board-rings-as-a-call \
    {a proposal of audio and a whiteboard rings as a call; a session-initiate carrying an audio content and a whiteboard content is the call module's to answer, not refused bad-request as a bad whiteboard} \
    {*}$wb_on -body {
        wb_feed [j message -from $PSI -to user@test.example.com -type chat -id pm1 {
            j propose -ns $NS_JMI -id mixed0 {
                j description -ns urn:xmpp:jingle:apps:rtp:1 -media audio
                j description -ns $NS_APP
            }
        }]
        set rang [llength $::wb_calls]
        $::_client conn clear
        wb_feed [j iq -type set -from $PSI -to $ME -id mix1 {
            j jingle -ns $NS_J -action session-initiate -initiator $PSI -sid mixed1 {
                j content -creator initiator -name voice {
                    j description -ns urn:xmpp:jingle:apps:rtp:1 -media audio {
                        j payload-type -id 111 -name opus -clockrate 48000 -channels 2
                    }
                    j transport -ns urn:xmpp:jingle:transports:ice-udp:1 -ufrag u -pwd pppppppppppppppppppppp
                }
                j content -creator initiator -name whiteboard {
                    j description -ns $NS_APP
                    j transport -ns $NS_TR { j host -body $PSI }
                }
            }
        }]
        set reply [lindex [wb_written iq] 0]
        list $rang [xsearch $reply -get @type] [expr {[xsearch $reply error bad-request] ne ""}] [llength [wb_ev Invite]]
    } -result {1 error 0 0}

test whiteboard-an-archived-payload-is-never-applied \
    {a MAM result carrying a Psi payload of an open board (and the same payload with a <delay/> in a room) changes nothing: the archive's replay is not the board's (WBR L7; client.tcl's mam step takes results before the whiteboard)} \
    {*}$wb_on -body {
        wb_join_psi s51
        set n [llength [wb_ev Edit]]
        set inner [j message -from $PSI -to $ME -id old1]
        set sxe [j sxe -ns $NS_SXE -session s51 -id 9]
        dict set sxe children [list [wb_state {remove {target aa01bc02cd03.7}}]]
        dict set inner children [list $sxe]
        wb_feed [j message -from user@test.example.com -to $ME -id mam1 {
            j result -ns urn:xmpp:mam:2 -queryid q1 -id a1 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j delay -ns urn:xmpp:delay -stamp 2026-11-23T10:00:00Z
                    j #as-is $inner
                }
            }
        }]
        expr {[llength [wb_ev Edit]] - $n}
    } -result 0

# -- what the host is told about a board's place (review WBR M5, M6) ---------

test whiteboard-an-occupants-direct-board-is-the-private-chats \
    {Psi's direct session from a room occupant is told with kind private and the occupant's room/nick, never as the room's: the room's sessions do not list it and the room's address does not reach it; a room's board is kind room, a contact's chat} \
    {*}$wb_on -body {
        wb_join_room
        wb_feed [j iq -type set -from $ROOM/bob -to $ME -id d9 {
            j jingle -ns $NS_J -action session-initiate -initiator $ROOM/bob -sid s60 {
                j content -creator initiator -name whiteboard {
                    j description -ns $NS_APP
                    j transport -ns $NS_TR { j host -body $ROOM/bob }
                }
            }
        }]
        set inv [lindex [wb_ev Invite] end]
        set st [lindex [wb_ev State] end]
        set inRoom [lmap r [tacky whiteboard sessions -acc $acc -jid $ROOM] { dict get $r sid }]
        set code [catch {tacky whiteboard document -acc $acc -jid $ROOM -sid s60} err opts]
        wb_room_presence carol rb9
        wb_psi_propose s61
        list [dict get $inv -kind] [dict get $inv -jid] [dict get $st -kind] $inRoom [dict get $opts -errorcode] \
            [lmap e [lrange [wb_ev Invite] end-1 end] { dict get $e -kind }]
    } -result [list private $ROOM/bob private {} {WHITEBOARD UNKNOWN} {room chat}]

test whiteboard-a-board-in-an-encrypted-chat-says-it-is-not \
    {with OMEMO on for the contact's chat the board's state carries clear_in_encrypted_chat 1 (its strokes go in the clear: Psi's #omemo is not spoken), with it off 0} \
    {*}$wb_on -body {
        $::_client omemo set_enabled -jid juliet@capulet.lit -value 1
        wb_psi_propose s62
        set on [dict get [lindex [wb_ev State] end] -clear_in_encrypted_chat]
        $::_client omemo set_enabled -jid juliet@capulet.lit -value 0
        set row [lindex [tacky whiteboard sessions -acc $acc -jid juliet@capulet.lit] 0]
        list $on [dict get $row clear_in_encrypted_chat]
    } -result {1 0}

# -- the review's remaining Lows (WBR L4, L5, L8) and the seen bound ----------

test whiteboard-while-off-a-stranger-or-archived-proposal-gets-no-reject \
    {while off, a stranger's proposal (calls from strangers off) and an archived one are not answered: the reject says nothing to whom the call rule keeps out} \
    {*}$wb_off -body {
        tacky setting set -key calls_from_strangers -value 0
        wb_feed [j message -from eve@else.example/psi -to user@test.example.com -type chat -id p9 {
            j propose -ns $NS_JMI -id s71 { j description -ns $NS_APP }
        }]
        tacky setting set -key calls_from_strangers -value ""
        wb_feed [j message -from $PSI -to user@test.example.com -type chat -id p8 {
            j propose -ns $NS_JMI -id s72 { j description -ns $NS_APP }
            j delay -ns urn:xmpp:delay -stamp 2026-11-23T10:00:00Z -from capulet.lit
        }]
        llength [wb_written message]
    } -result 0

test whiteboard-only-the-proposing-device-ends-it \
    {Psi's proposal from juliet/psi: a <retract/> from her other device is ignored, one from juliet/psi closes it; on an open board a <finish/> from another device of hers is ignored} \
    {*}$wb_on -body {
        wb_psi_propose s73
        wb_feed [j message -from juliet@capulet.lit/phone -to $ME -type chat { j retract -ns $NS_JMI -id s73 }]
        set other [dict get [lindex [wb_ev State] end] -state]
        wb_feed [j message -from $PSI -to $ME -type chat { j retract -ns $NS_JMI -id s73 }]
        set st [lindex [wb_ev State] end]
        wb_join_psi s74
        wb_feed [j message -from juliet@capulet.lit/phone -to $ME -type chat { j finish -ns $NS_JMI -id s74 }]
        list $other [dict get $st -state] [dict get $st -reason] [dict get [lindex [wb_ev State] end] -state]
    } -result {invited closed cancelled open}

test whiteboard-in-a-room-a-visitors-edit-is-ignored \
    {on a room board a groupchat edit from a visitor (no voice) or from a nick not in the room changes nothing; a participant's applies} \
    {*}$wb_on -body {
        wb_join_room
        wb_feed [j presence -from $ROOM/vera {
            j x -ns http://jabber.org/protocol/muc#user { j item -role visitor -affiliation none }
        }]
        set sid [tacky whiteboard invite -acc $acc -jid $ROOM]
        set root [dict get [tacky whiteboard document -acc $acc -jid $ROOM -sid $sid] root id]
        set n [llength [wb_ev Edit]]
        foreach {nick id rid} {vera 1 v.1 ghost 1 g.1 bob 1 b.1} {
            wb_room_sxe $nick $sid $id groupchat [list [wb_state [list new [list rid $rid type element name rect parent $root]]]]
        }
        lmap e [lrange [wb_ev Edit] $n end] { list [dict get $e -from] [lmap o [dict get $e -ops] { dict get $o id }] }
    } -result {{bob b.1}}

test whiteboard-duplicates-are-remembered-within-a-bound \
    {past MAX_SEEN (sender, id) pairs the newest half is kept: the newest id again is still dropped, the bound holds} \
    {*}$wb_on -body {
        set saved $::tacky_whiteboard::MAX_SEEN
        set ::tacky_whiteboard::MAX_SEEN 4
        try {
            wb_join_psi s75
            for {set i 10} {$i <= 15} {incr i} {
                wb_psi_sxe s75 $i [list [wb_state [list set [list target aa01bc02cd03.8 version [expr {$i - 7}] chdata $i]]]]
            }
            set n [llength [wb_ev Edit]]
            wb_psi_sxe s75 15 [list [wb_state {set {target aa01bc02cd03.8 version 9 chdata 99}}]]
            list [expr {[llength [wb_ev Edit]] - $n}] [expr {[dict size [dict get [wb_sessions] s75 seen]] <= 4}] \
                [lrange [dict keys [dict get [wb_sessions] s75 seen]] end end]
        } finally {
            set ::tacky_whiteboard::MAX_SEEN $saved
        }
    } -result [list 0 1 [list "$PSI\n15"]]

test whiteboard-a-fresh-stream-closes-a-rooms-board-too \
    {a fresh stream closes a live room board as it closes a one-to-one one (reason failed)} \
    {*}$wb_on -body {
        wb_join_room
        set sid [tacky whiteboard invite -acc $acc -jid $ROOM]
        $::_client conn fire_ready 0
        update
        set st [lindex [wb_ev State] end]
        list [expr {[dict get $st -sid] eq $sid}] [dict get $st -state] [dict get $st -reason]
    } -result {1 closed failed}

# -- the second review (WBR2) ----------------------------------------------------

test whiteboard-dashes-are-not-drawn \
    {stroke-dasharray and stroke-dashoffset are dropped from a peer's element and refused in edit (a tiny dash on a long path costs every paint millions of strokes; Psi draws none)} \
    {*}$wb_on -body {
        wb_join_psi e1
        set got [wb_rect_attrs e1 10 {stroke-dasharray 0.02 stroke-dasharray {4 2} stroke-dashoffset 1} path]
        set code [catch {tacky whiteboard edit -acc $acc -jid juliet@capulet.lit -sid e1 -ops [list \
            [dict create op add name path attrs [dict create d {M0 0 L5 5} stroke-dasharray 4]]]} err opts]
        list [lsort -unique $got] [dict get $opts -errorcode]
    } -result {{{}} {WHITEBOARD BAD_OP}}

test whiteboard-a-gifs-frames-count-not-only-its-screen \
    {a GIF whose screen says 1x1 but whose first frame is 16000x16000 is dropped (browsers grow the picture to the frame), as is one whose frame lies past 4096 by its offset, and one with no frame; an honest one is shown} \
    {*}$wb_on -body {
        wb_join_psi e2
        set big [wb_picture gif 1 1 16000 16000]
        set honest [wb_picture gif 300 200]
        set none "data:image/gif;base64,[binary encode base64 GIF89a\x01\x00\x01\x00\x00\x00\x00;]"
        set off "data:image/gif;base64,[binary encode base64 GIF89a\x01\x00\x01\x00\x00\x00\x00,[binary format ssss 4000 0 200 10]\x00\x02\x00;]"
        set edits {}
        set n 0
        foreach v [list $big $honest $none $off] {
            incr n
            lappend edits new [list rid f.$n type element name image parent 3f9c1a2b7d04.1 primary-weight [expr {40 + $n}]] \
                new [list rid f.$n.h type attr ns http://www.w3.org/1999/xlink name xlink:href chdata $v parent f.$n]
        }
        wb_psi_sxe e2 10 [list [wb_state $edits]]
        set doc [tacky whiteboard document -acc $acc -jid juliet@capulet.lit -sid e2]
        lmap e [dict get $doc elements] {
            if {![string match f.* [dict get $e id]]} continue
            dict exists $e attrs xlink:href
        }
    } -result {0 1 0 0}

test whiteboard-a-value-is-checked-as-it-is-drawn \
    {a value with trailing whitespace (fill "red\n", id "x\n") is dropped, not trimmed and passed on; currentcolor in any case is a colour; opacity may be a percentage} \
    {*}$wb_on -body {
        wb_join_psi e3
        wb_rect_attrs e3 10 [list fill "red\n" id "x\n" fill " red" fill currentcolor stroke CurrentColor opacity 50%]
    } -result {{} {} {} {fill currentcolor} {stroke CurrentColor} {opacity 50%}}

# Room presence of $nick with occupant id $oid (role $role) naming boards.
proc wb_room_presence_id {nick oid role args} {
    wb_feed [j presence -from $::ROOM/$nick {
        j x -ns http://jabber.org/protocol/muc#user { j item -role $role -affiliation member }
        j occupant-id -ns urn:xmpp:occupant-id:0 -id $oid
        foreach sid $args { j sxe -ns $::NS_SXE -session $sid { j description -ns $::NS_APP } }
    }]
}

test whiteboard-in-a-room-a-visitors-offer-is-refused \
    {an occupant naming the board without voice (a visitor) cannot hand a joiner its state, even with the starter gone: its offer is refused; a participant's is taken} \
    {*}$wb_on -body {
        wb_join_room
        wb_room_presence bob rb10
        wb_room_presence_id vera v1 visitor rb10
        wb_room_presence_id carol c1 participant rb10
        wb_room_presence bob
        tacky whiteboard accept -acc $acc -jid $ROOM -sid rb10
        $::_client conn clear
        wb_room_offer vera rb10 1
        wb_room_offer carol rb10 1
        list [wb_sent_to vera] [wb_sent_to carol]
    } -result {refuse-state accept-state}

test whiteboard-in-a-room-the-starter-is-its-occupant-id \
    {in a room vouching for XEP-0421 occupant ids the starter is bound to its id: after bob becomes bob2 and mallory takes the nick bob, mallory's offer waits for the starter and bob2's is taken} \
    {*}$wb_on -body {
        wb_join_room {http://jabber.org/protocol/muc urn:xmpp:occupant-id:0}
        wb_room_presence_id bob A participant rb11
        wb_room_presence_id bob2 A participant rb11
        wb_feed [j presence -type unavailable -from $ROOM/bob {
            j x -ns http://jabber.org/protocol/muc#user { j item -role none -affiliation member }
        }]
        wb_room_presence_id bob M participant rb11
        tacky whiteboard accept -acc $acc -jid $ROOM -sid rb11
        $::_client conn clear
        wb_room_offer bob rb11 1
        set early [wb_sent_to bob]
        wb_room_offer bob2 rb11 1
        list $early [wb_sent_to bob2] [wb_sent_to bob]
    } -result {{} accept-state refuse-state}

test whiteboard-a-room-boards-snapshots-have-a-budget \
    {in a minute a room board sends at most twice its data in snapshots, whatever nicks ask: bob and bob2 get theirs, bob3's <connect/> gets no offer} \
    {*}$wb_on -body {
        set saved $::tacky_whiteboard::SNAPSHOT_MIN_BUDGET
        set ::tacky_whiteboard::SNAPSHOT_MIN_BUDGET 0
        try {
            wb_join_room
            set sid [tacky whiteboard invite -acc $acc -jid $ROOM]
            $::_client conn clear
            foreach nick {bob bob2} {
                wb_room_sxe $nick $sid 1 groupchat [list [j connect -ns $NS_SXE]]
                wb_room_sxe $nick $sid 2 chat [list [j accept-state -ns $NS_SXE]]
            }
            wb_room_sxe bob3 $sid 1 groupchat [list [j connect -ns $NS_SXE]]
            list [wb_sent_to bob] [wb_sent_to bob2] [wb_sent_to bob3]
        } finally {
            set ::tacky_whiteboard::SNAPSHOT_MIN_BUDGET $saved
        }
    } -result {{state-offer state} {state-offer state} {}}

test whiteboard-a-rooms-occupants-direct-sessions-have-their-own-bound \
    {with MAX_LIVE 1, occupants' direct sessions do not take the live slot (a contact's proposal is still told), and a room has at most two waiting: the third is refused resource-constraint} \
    {*}$wb_on -body {
        set saved $::tacky_whiteboard::MAX_LIVE
        set ::tacky_whiteboard::MAX_LIVE 1
        try {
            wb_join_room
            set errs {}
            foreach nick {bob carol dave} n {1 2 3} {
                wb_feed [j iq -type set -from $ROOM/$nick -to $ME -id pi$n {
                    j jingle -ns $NS_J -action session-initiate -initiator $ROOM/$nick -sid pv$n {
                        j content -creator initiator -name whiteboard {
                            j description -ns $NS_APP
                            j transport -ns $NS_TR { j host -body $ROOM/$nick }
                        }
                    }
                }]
                lappend errs [xsearch [lindex [wb_written iq] end] error * -get tag]
            }
            wb_psi_propose s80
            list $errs [lmap e [wb_ev Invite] { dict get $e -sid }]
        } finally {
            set ::tacky_whiteboard::MAX_LIVE $saved
        }
    } -result {{{} {} resource-constraint} {pv1 pv2 s80}}

test whiteboard-an-occupant-makes-one-invitation-a-minute \
    {an occupant naming one fresh board after another gets one invitation told a minute: its next board is not made (nor told)} \
    {*}$wb_on -body {
        wb_join_room
        wb_room_presence bob x1
        wb_room_presence bob x9
        list [lmap e [wb_ev Invite] { dict get $e -sid }] \
            [lsort [lmap r [tacky whiteboard sessions -acc $acc -jid $ROOM] { dict get $r sid }]]
    } -result {x1 x1}

test whiteboard-a-visitors-own-board-is-not-editable \
    {while we are a visitor in a room (others ignore our edits) a board there is not editable and edit is refused FROZEN; given voice, a <State> says it is editable again} \
    {*}$wb_on -body {
        wb_join_room
        wb_feed [j presence -from $ROOM/me {
            j x -ns http://jabber.org/protocol/muc#user { j item -role visitor -affiliation none; j status -code 110 }
        }]
        set sid [tacky whiteboard invite -acc $acc -jid $ROOM]
        set e0 [dict get [lindex [wb_ev State] end] -editable]
        set code [catch {tacky whiteboard edit -acc $acc -jid $ROOM -sid $sid -ops [list [dict create op add name rect]]} err opts]
        wb_feed [j presence -from $ROOM/me {
            j x -ns http://jabber.org/protocol/muc#user { j item -role participant -affiliation member; j status -code 110 }
        }]
        list $e0 [dict get $opts -errorcode] [dict get [lindex [wb_ev State] end] -editable]
    } -result {0 {WHITEBOARD FROZEN} 1}

# -- the third check (WBR3) ------------------------------------------------------

test whiteboard-huge-numbers-are-not-drawn \
    {a number further than 1e5 from 0 in a length (r, rx, width, x, stroke-width), path data (an arc of 1e9), points, a viewBox or a transform drops the value, an overflow too; numbers within it, and a path's 1.5.5, pass; edit refuses the same} \
    {*}$wb_on -body {
        wb_join_psi h1
        set bad [concat [wb_rect_attrs h1 10 {r 1e9 r 100001 stroke-width 1e6 transform {translate(200000 0)} transform {scale(1e30)} transform {matrix(1 0 0 1 0 1e99999)}} circle] \
            [wb_rect_attrs h1 11 {d {M300 -999999700 A1e9 1e9 0 0 1 300 1000000300} d {M 0 0 L 1e6 0}} path] \
            [wb_rect_attrs h1 12 {points {0,0 2000000,1}} polyline] \
            [wb_rect_attrs h1 13 {rx 5e8 width 2e9 x -100001} rect]]
        set good [concat [wb_rect_attrs h1 14 {r 1e5 stroke-width 0.5 transform {rotate(45) scale(2)}} circle] \
            [wb_rect_attrs h1 15 {d {M1.5.5 L-100000 99999.9}} path]]
        set code [catch {tacky whiteboard edit -acc $acc -jid juliet@capulet.lit -sid h1 -ops [list \
            [dict create op add name circle attrs [dict create r 1e9]]]} err opts]
        list [lsort -unique $bad] [llength [lsearch -all -exact $good {}]] [dict get $opts -errorcode]
    } -result {{{}} 0 {WHITEBOARD BAD_OP}}

test whiteboard-a-picture-is-checked-once \
    {projecting a board again does not check a long value again (its verdict is remembered by name and value); a GIF of more than MAX_GIF_BLOCKS blocks is refused} \
    {*}$wb_on -body {
        wb_join_psi h2
        set ::wb_checks 0
        trace add execution whiteboard::PictureOk enter {::apply {args { incr ::wb_checks }}}
        try {
            set gif [wb_picture gif 300 200]
            append gif [string repeat A 400]
            wb_psi_sxe h2 10 [list [wb_state [list \
                new {rid q.1 type element name image parent 3f9c1a2b7d04.1 primary-weight 9} \
                new [list rid q.1.h type attr ns http://www.w3.org/1999/xlink name xlink:href chdata $gif parent q.1]]]]
            set first $::wb_checks
            for {set i 11} {$i <= 15} {incr i} {
                wb_psi_sxe h2 $i [list [wb_state [list set [list target aa01bc02cd03.8 version [expr {$i - 8}] chdata $i]]]]
            }
            set again [expr {$::wb_checks - $first}]
        } finally {
            trace remove execution whiteboard::PictureOk enter {::apply {args { incr ::wb_checks }}}
        }
        # A GIF of 70000 one-byte data blocks.
        set many "GIF89a[binary format ss 10 10]\x00\x00\x00,[binary format ssss 0 0 10 10]\x00\x02[string repeat \x01\x00 70000]\x00;"
        set v [whiteboard::GifSize $many]
        list [expr {$first > 0}] [expr {$again == 0}] [whiteboard::GifSize [string range $many 0 40]\x00\;] $v
    } -result {1 1 {10 10} {}}

test whiteboard-the-snapshot-budget-holds-at-accept \
    {offers to three nicks may wait at once, but their accepts get snapshots only within the board's budget: the third gets none} \
    {*}$wb_on -body {
        set saved $::tacky_whiteboard::SNAPSHOT_MIN_BUDGET
        set ::tacky_whiteboard::SNAPSHOT_MIN_BUDGET 0
        try {
            wb_join_room
            set sid [tacky whiteboard invite -acc $acc -jid $ROOM]
            $::_client conn clear
            foreach nick {b1 b2 b3} { wb_room_sxe $nick $sid 1 groupchat [list [j connect -ns $NS_SXE]] }
            foreach nick {b1 b2 b3} { wb_room_sxe $nick $sid 2 chat [list [j accept-state -ns $NS_SXE]] }
            lmap nick {b1 b2 b3} { wb_sent_to $nick }
        } finally {
            set ::tacky_whiteboard::SNAPSHOT_MIN_BUDGET $saved
        }
    } -result {{state-offer state} {state-offer state} state-offer}
