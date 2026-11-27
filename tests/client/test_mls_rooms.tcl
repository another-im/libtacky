# Tests for MLS in a group chat (mls.tcl, https://ns.another.im/mls/0, over tacky::mls):
# the group a device makes for a room and the members it adds or removes,
# the welcome it joins by, what it seals on the way out (a XEP-0420
# envelope) and opens on the way in, two commits for one epoch, the
# markers (hello, rejoin, leave), the key-package items, the enable gate,
# and who is taken for a member. The other devices are real MLS devices of
# this process (tacky::mls::call), each bound to an OMEMO identity of the
# harness (drafts_harness.tcl); who is in the room, what they published and
# whether the room is private are the module's seams, set here. The room's
# occupants are fed as presences, so the room names their real JIDs.
# protocols: mls
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::draftsharness

set acc user@example.com
set bob bob@example.com
set NS_MLS https://ns.another.im/mls/0
set NS_SCE urn:xmpp:sce:1
set room den@conference.example.com

testConstraint mls [expr {![catch {package require tacky::mls}]}]

# The module's own Roster (over muc members), kept to put back for
# the tests that read a real affiliation list.
set ::real_roster [info class definition tacky_mls Roster]
tacky::type::method tacky_mls Roster {room command} {
    after 0 [list {*}$command $::mls_roster]
}
set ::mock_roster [info class definition tacky_mls Roster]
# A JID's node: the items the suite set, and for this account those this
# client published and has not retracted since ::mls_node_from (the index
# in what it wrote where the node was last cleared).
tacky::type::method tacky_mls Packages {jid command} {
    set items [dict getdef $::mls_kps $jid {}]
    if {$jid eq $::acc} { lappend items {*}[mls_node_items] }
    after 0 [list {*}$command $items]
}

proc mls_node_items {} {
    set node {}
    foreach w [lrange [$::_client conn get_written] $::mls_node_from end] {
        if {[dict get $w tag] ne "iq"} continue
        set p [lindex [xsearch $w pubsub publish] 0]
        if {$p ne "" && [xsearch $p -get @node] eq $::NS_MLS} {
            set it [lindex [xsearch $p item] 0]
            set id [xsearch $it -get @id]
            dict set node $id [dict create id $id dev [xsearch $it device -get @id] \
                last [expr {[xsearch $it device -get @last] eq "1"}] \
                kp [binary decode base64 [lindex [xsearch $it device kp -get body] 0]]]
        }
        set r [lindex [xsearch $w pubsub retract] 0]
        if {$r ne "" && [xsearch $r -get @node] eq $::NS_MLS} { dict unset node [xsearch $r item -get @id] }
    }
    dict values $node
}
tacky::type::method tacky_mls Private {room} { return $::mls_private }

set mls_env [tacky_env -mock conn -account $acc -extra-setup {
    set ::mls_roster [list $::acc]
    set ::mls_kps {}
    set ::mls_node_from 0
    set ::mls_private 1
    set ::mls_events {}
    set ::mls_peers {}
    array unset ::mls_dev
    set ::tacky_mls::ADD_MAX 32
    set ::tacky_mls::DEVICES_MAX 128
    set ::tacky_mls::RESEND_MS {30000 60000 120000 240000 480000}
    set ::tacky_mls::LIST_REREAD_MS 600000
    tacky listen mls <Status> [list apply {{ev} { lappend ::mls_events [dict remove $ev -acc] }}]
} -extra-cleanup {
    foreach d $::mls_peers { catch {tacky::mls::call free $d} }
    ::drafts_h::cleanup
    set ::tacky_mls::ADD_MAX 32
    set ::tacky_mls::DEVICES_MAX 128
    set ::tacky_mls::RESEND_MS {30000 60000 120000 240000 480000}
    set ::tacky_mls::LIST_REREAD_MS 600000
    unset -nocomplain ::mls_events ::mls_roster ::mls_kps ::mls_peers ::mls_private ::mls_node_from
}]

proc mls {args} { tacky::mls::call {*}$args }

proc mls_until {script} {
    set end [expr {[clock milliseconds] + 10000}]
    while {![uplevel 1 [list expr $script]]} {
        if {[clock milliseconds] > $end} { error "never: $script" }
        update
        after 2
    }
}

# The process's clock (tacky::clock) at $ms, nothing run on the way there:
# frozen at it on the first call, moved to it after (the fixture thaws it).
proc mls_clock_at {ms} {
    if {![tacky::clock frozen]} {
        tacky::clock freeze [expr {$ms * 1000}]
        return
    }
    tacky::clock shift [expr {$ms - [tacky::clock milliseconds]}]
}

proc mls_settle {} {
    for {set i 0} {$i < 20} {incr i} { update; after 1 }
    ::drafts_h::settle $::acc
}

# The client up, in the room as `me`, with the occupants $occupants
# ({nick full-JID ...}) the room names.
proc mls_up {{occupants {}}} {
    ::drafts_h::up $::_client $::acc phone
    $::_client muc join -jid $::room -nick me
    $::_client conn feed [j presence -from $::room/me -to $::acc/phone {
        j x -ns http://jabber.org/protocol/muc#user {
            j item -role participant -affiliation member -jid $::acc/phone
            j status -code 110
        }
    }]
    foreach {nick full} $occupants { mls_occupant $nick $full }
    update
}

proc mls_occupant {nick full} {
    $::_client conn feed [j presence -from $::room/$nick -to $::acc/phone {
        j x -ns http://jabber.org/protocol/muc#user {
            j item -role participant -affiliation member -jid $full
        }
    }]
    update
}

# This client in the room $r as `me` too.
proc mls_in_room {r} {
    $::_client muc join -jid $r -nick me
    $::_client conn feed [j presence -from $r/me -to $::acc/phone {
        j x -ns http://jabber.org/protocol/muc#user {
            j item -role participant -affiliation member -jid $::acc/phone
            j status -code 110
        }
    }]
    update
}

# A welcome to the room $r, as a chat message from $from.
proc mls_welcome {welcome from {r ""}} {
    if {$r eq ""} { set r $::room }
    $::_client mls decryptForwarded [j message -from $from -type chat {
        j mls -ns $::NS_MLS -type welcome -room $r -body [binary encode base64 $welcome]
    }]
}

# This client's one-time key packages, as published.
proc mls_own_kps {} {
    $::_client mls Publish
    lmap {id last kp} [mls_published] { if {$last} continue; set kp }
}

# Another device of $jid with OMEMO device id $dev, its key pinned here.
proc mls_other {jid dev} {
    set o [::drafts_h::other $jid $dev]
    catch {$::_client omemo FetchDevicelist $jid legacy}
    mls_settle
    catch {$::_client omemo FetchBundle $jid $dev legacy}
    mls_settle
    return $o
}

# An MLS device for the OMEMO device $o of $jid, its credential signed by
# $signer's OMEMO identity ($o's own by default).
proc mls_peer {o {jid ""} {signer ""}} {
    if {$jid eq ""} { set jid $::acc }
    if {$signer eq ""} { set signer $o }
    lassign [mls new ""] d
    lappend ::mls_peers $d
    set dev [dict get $o dev]
    # A member is known by its OMEMO key, which this client pins a moment
    # after its session is up: not before that.
    mls_until {[$::_client omemo Fingerprint $jid $dev] ne ""}
    set key [lindex [mls signature_key $d] 0]
    set sig [[dict get $signer h] sign [binary format a*ca*ca*ca* $::NS_MLS 0 $jid 0 $dev 0 $key]]
    mls set_identity $d "$jid/$dev/[binary encode base64 $sig]"
    set ::mls_dev($d) [list $jid $dev]
    return $d
}

# A key-package item of the device $d, as Packages hears it.
proc mls_item {d {last 0}} {
    lassign [mls key_package $d $last] kp ref
    dict create id kp-[string range [binary encode hex $ref] 0 15] \
        dev [lindex $::mls_dev($d) 1] last $last kp $kp
}

# The members' devices $peers publish a key package each.
proc mls_offer {peers} {
    set ::mls_kps {}
    foreach d $peers { dict lappend ::mls_kps [lindex $::mls_dev($d) 0] [mls_item $d] }
}

# The <mls/> messages this client wrote, of $type: the stanzas.
proc mls_written {type} {
    set out {}
    foreach w [$::_client conn get_written] {
        if {[dict get $w tag] ne "message"} continue
        set m [lindex [xsearch $w mls -ns $::NS_MLS] 0]
        if {$m ne "" && [xsearch $m -get @type] eq $type} { lappend out $w }
    }
    return $out
}

proc mls_bytes {stanza} {
    binary decode base64 [xsearch [lindex [xsearch $stanza mls -ns $::NS_MLS] 0] -get body]
}

# The room hands a message back to everyone: this client hears $stanza as
# the room relays it, from $nick.
proc mls_relay {stanza {nick me}} {
    dict set stanza attrs from $::room/$nick
    $::_client mls decryptForwarded $stanza
}

# A groupchat message of the room from $nick carrying an MLS message.
proc mls_node {type bytes {nick peer}} {
    j message -from $::room/$nick -type groupchat -id x[clock microseconds] {
        j mls -ns $::NS_MLS -type $type -body [binary encode base64 $bytes]
        j body -body "This message is encrypted with MLS, which this app cannot read."
    }
}

# A marker of the room from $nick.
proc mls_marker {type dev {nick peer}} {
    j message -from $::room/$nick -type groupchat -id x[clock microseconds] {
        j mls -ns $::NS_MLS -type $type -device $dev
        j store -ns urn:xmpp:hints
    }
}

# What the device $d seals for the room: $nodes in a XEP-0420 envelope from
# $from (its own JID by default).
proc mls_sealed {d nodes {from ""}} {
    if {$from eq ""} { set from [lindex $::mls_dev($d) 0] }
    set env [::tacky::xmpp::sce::wrap $nodes -to $::room -from $from]
    lindex [mls encrypt $d $::room [::tacky::xmpp::sce::serialize $env]] 0
}

proc mls_text {d text {from ""}} {
    mls_sealed $d [list [j body -ns jabber:client -body $text]] $from
}

# What an application message of the room holds for $d: its envelope.
proc mls_opened {d stanza} {
    lassign [mls process $d [mls_bytes $stanza]] kind sender plain
    ::tacky::xmpp::sce::parse $plain
}

# This client turns MLS on for the room, with the peer devices $peers to
# add, and the room relays its commit: the welcome it then sent.
proc mls_started {peers} {
    mls_offer $peers
    $::_client mls enable -jid $::room
    mls_until {[llength [mls_written commit]]}
    mls_relay [lindex [mls_written commit] end]
    set welcome [lindex [mls_written welcome] end]
    foreach d $peers { mls join $d [mls_bytes $welcome] $::room }
    return $welcome
}

# Every peer in $peers follows the commit $stanza.
proc mls_follow {stanza peers} {
    foreach d $peers { mls process $d [mls_bytes $stanza] }
}

# What this client published to its key-package node: {id last kp ...}.
proc mls_published {} {
    set out {}
    foreach w [$::_client conn get_written] {
        if {[dict get $w tag] ne "iq"} continue
        set item [lindex [xsearch $w pubsub publish] 0]
        if {$item eq "" || [xsearch $item -get @node] ne $::NS_MLS} continue
        set it [lindex [xsearch $item item] 0]
        lappend out [xsearch $it -get @id] [expr {[xsearch $it device -get @last] eq "1"}] \
            [binary decode base64 [lindex [xsearch $it device kp -get body] 0]]
    }
    return $out
}

proc mls_retracted {} {
    set out {}
    foreach w [$::_client conn get_written] {
        if {[dict get $w tag] ne "iq"} continue
        set r [lindex [xsearch $w pubsub retract] 0]
        if {$r eq "" || [xsearch $r -get @node] ne $::NS_MLS} continue
        lappend out [xsearch $r item -get @id]
    }
    return $out
}

# ---- the group made, sealed, opened ----------------------------------------

test mls-room-is-made-and-its-members-added {turning MLS on makes the room's group and adds the members' devices that published a key package: a commit to the room, kept pending until the room hands it back, then a welcome to each member, which their device joins by} \
    -constraints mls {*}$mls_env -body {
        mls_up
        set peer [mls_peer [mls_other $acc 777]]
        mls_offer [list $peer]
        set before [$::_client mls status -jid $room]
        $::_client mls enable -jid $room
        mls_until {[llength [mls_written commit]]}
        set commit [lindex [mls_written commit] 0]
        set pending [list [$::_client mls status -jid $room] [mls_written welcome]]
        set row [mls_relay $commit]
        set welcome [lindex [mls_written welcome] 0]
        set joined [mls join $peer [mls_bytes $welcome] $::room]
        list [$::_client mls available] $before [xsearch $commit -get {@to @type}] \
            [llength [xsearch $commit body]] [llength [xsearch $commit store -ns urn:xmpp:hints]] $pending $row \
            [xsearch $welcome -get {@to @type}] [xsearch $welcome mls -get @room] $joined \
            [$::_client mls status -jid $room] [llength [mls members $peer $room]] \
            [dict get [lindex $::mls_events end] -members]
    } -result [list 1 {on 0 ready 0 members 0 people 0 epoch 0 strangers 0 full 0} [list $room groupchat] 0 1 \
        {{on 1 ready 1 members 1 people 1 epoch 0 strangers 0 full 0} {}} {} [list $acc chat] $room $room \
        {on 1 ready 1 members 2 people 1 epoch 1 strangers 0 full 0} 4 2]

test mls-seals-what-goes-to-the-room-in-a-xep-0420-envelope {a message to a room MLS is on for goes out as ciphertext beside a line saying so, its body nowhere in the stanza; inside is a XEP-0420 envelope from this account to the room, padded to 256 bytes, holding the body, a correction, a reaction, a retraction and a reply. A chat state alone, and one to another room, go as they are; a chat state beside a body stays outside} \
    -constraints mls {*}$mls_env -body {
        mls_up
        set peer [mls_peer [mls_other $acc 777]]
        mls_started [list $peer]
        $::_client write [j message -to $room -type groupchat -id m1 {
            j body -body "the plan is on the table"
            j replace -ns urn:xmpp:message-correct:0 -id m0
            j reply -ns urn:xmpp:reply:0 -id earlier
            j reactions -ns urn:xmpp:reactions:0 -id m0 { j reaction -body "+1" }
            j retract -ns urn:xmpp:message-retract:1 -id m00
            j active -ns http://jabber.org/protocol/chatstates
            j origin-id -ns urn:xmpp:sid:0 -id m1
        }]
        $::_client write [j message -to other@conference.example.com -type groupchat -id m2 { j body -body "in the clear" }]
        $::_client write [j message -to $room -type groupchat -id m3 {
            j composing -ns http://jabber.org/protocol/chatstates
        }]
        set sent [lindex [mls_written application] 0]
        lassign [mls process $peer [mls_bytes $sent]] kind sender plain
        set envl [::tacky::xmpp::sce::parse $plain]
        set opened [::tacky::xmpp::sce::unwrap $plain -from $acc -to $room -groupchat 1]
        set wire [::tacky::core::xml::write $sent]
        set plainSent [lmap w [$::_client conn get_written] {
            if {[dict get $w tag] ne "message" || [xsearch $w -get @id] ni {m2 m3}} continue
            list [xsearch $w -get @id] [llength [xsearch $w mls -ns $NS_MLS]]
        }]
        list [llength [mls_written application]] [xsearch $sent -get {@to @type @id}] \
            [string match "*plan is on the table*" $wire] [xsearch $sent origin-id -get @id] \
            [llength [xsearch $sent active -ns http://jabber.org/protocol/chatstates]] \
            [xsearch $sent encryption -get @namespace] [string match "*encrypted with MLS*" [xsearch $sent body -get body]] \
            [dict get $envl tag] [dict get $envl ns] [expr {[string length $plain] % 256}] \
            [llength [xsearch $envl rpad]] [xsearch $envl from -get @jid] [xsearch $envl to -get @jid] [llength [xsearch $envl time]] \
            [lsort [lmap c [dict get $opened content] { dict get $c tag }]] \
            [xsearch $envl content body -get body] [llength [xsearch $envl content active]] $plainSent
    } -result [list 1 [list $room groupchat m1] 0 m1 1 $NS_MLS 1 envelope $NS_SCE 0 1 $acc $room 1 \
        {body reactions replace reply retract} "the plan is on the table" 0 {{m2 0} {m3 0}}]

test mls-seals-a-message-whose-only-child-it-does-not-know {a groupchat message with no body whose child is none of those that stay outside (a live location, a child of a namespace nobody here knows) goes sealed, its child only inside the envelope; a chat state alone still goes as it is} \
    -constraints mls {*}$mls_env -body {
        mls_up
        set peer [mls_peer [mls_other $acc 777]]
        mls_started [list $peer]
        $::_client write [j message -to $room -type groupchat -id u1 {
            j geoloc -ns http://jabber.org/protocol/geoloc { j lat -body 59.43 ; j lon -body 24.75 }
        }]
        $::_client write [j message -to $room -type groupchat -id u2 {
            j novel -ns urn:example:not-yet-known -secret 1
        }]
        $::_client write [j message -to $room -type groupchat -id u3 {
            j paused -ns http://jabber.org/protocol/chatstates
        }]
        set out {}
        foreach id {u1 u2 u3} {
            set w [lindex [lmap x [$::_client conn get_written] { if {[xsearch $x -get @id] ne $id} continue; set x }] end]
            set wire [::tacky::core::xml::write $w]
            set inside {}
            if {[llength [xsearch $w mls -ns $NS_MLS]]} {
                set inside [lmap c [dict get [mls_opened $peer $w] children] {
                    if {[dict get $c tag] ne "content"} continue
                    lmap x [dict get $c children] { dict get $x tag }
                }]
            }
            lappend out [list $id [llength [xsearch $w mls -ns $NS_MLS]] \
                [expr {[string match *59.43* $wire] || [string match *not-yet-known* $wire]}] [join $inside]]
        }
        set out
    } -result {{u1 1 0 geoloc} {u2 1 0 novel} {u3 0 0 {}}}

test mls-opens-what-comes-from-the-room {a member's sealed message is opened into the message it held, the line for other clients gone, marked mls with the sender's OMEMO fingerprint; one that is no MLS message of the group stays the sender's line, marked unreadable, and the debug log says so with the deciding method (interop #39 s10)} \
    -constraints mls {*}$mls_env -body {
        mls_up [list peer $acc/laptop]
        set peer [mls_peer [mls_other $acc 777]]
        mls_started [list $peer]
        set node [mls_node application [mls_sealed $peer [list \
            [j body -ns jabber:client -body "heard you"] \
            [j replace -ns urn:xmpp:message-correct:0 -id m0]]]]
        set got [$::_client mls decryptForwarded $node]
        set ::mls_log {}
        set saved [list [jlog cget -logproc] [jlog cget -defaultlevel]]
        jlog configure -defaultlevel debug -logproc {apply {{opts} {
            lappend ::mls_log [dict get $opts -text]
        }}}
        set garbage [$::_client mls decryptForwarded [mls_node application "not an mls message"]]
        jlog configure -logproc [lindex $saved 0] -defaultlevel [lindex $saved 1]
        set clear [j message -from $room/peer -type groupchat { j body -body "plain" }]
        list [llength [lsearch -all $::mls_log "mls: the line * is marked unreadable (decryptForwarded)"]] \
            [xsearch $got body -get body] [xsearch $got replace -get @id] [llength [xsearch $got mls -ns $NS_MLS]] \
            [xsearch $got -get @from] [dict exists $got mls_decrypted] \
            [expr {[dict get $got sender_fp] eq [$::_client omemo Fingerprint $acc 777]}] \
            [string match "*encrypted with MLS*" [xsearch $garbage body -get body]] [dict get $garbage unreadable] \
            [expr {[$::_client mls decryptForwarded $clear] eq $clear}]
    } -result [list 1 "heard you" m0 0 $room/peer 1 1 1 unreadable:$NS_MLS 1]

test mls-holds-what-is-sent-before-the-group-is-there {a message sent while the room's group is being made waits, and goes out sealed once the room handed the commit back} \
    -constraints mls {*}$mls_env -body {
        mls_up
        set peer [mls_peer [mls_other $acc 777]]
        mls_offer [list $peer]
        $::_client mls enable -jid $room
        mls_until {[llength [mls_written commit]]}
        $::_client write [j message -to $room -type groupchat -id early { j body -body "too soon" }]
        set held [list [llength [mls_written application]] \
            [llength [lsearch -all -inline [lmap w [$::_client conn get_written] { xsearch $w -get @id }] early]]]
        mls_relay [lindex [mls_written commit] 0]
        mls join $peer [mls_bytes [lindex [mls_written welcome] 0]] $::room
        set sent [lindex [mls_written application] 0]
        list $held [xsearch $sent -get @id] [xsearch [mls_opened $peer $sent] content body -get body]
    } -result {{0 0} early {too soon}}

test mls-joins-by-a-welcome-and-seals-from-then-on {a device added by another member's commit joins by the welcome sent to its account, with a key package it published, reads the room and seals what it sends there; the item the welcome used is retracted and another published; a welcome for a room it already shares a group in with others is not taken, though a member's device made it: the group it had still opens that member's messages and the other group's open nothing} \
    -constraints mls {*}$mls_env -body {
        mls_up [list peer $acc/laptop]
        set peer [mls_peer [mls_other $acc 777]]
        $::_client mls Publish
        set published [mls_published]
        set ids [lmap {id last kp} $published { set id }]
        set lasts [lmap {id last kp} $published { if {!$last} continue; set id }]
        set kp [lindex $published 2]
        set usedId [lindex $published 0]
        mls create $peer $room
        lassign [mls add $peer $room $kp] commit welcome
        mls merge $peer $room
        set node [j message -from $acc/laptop -type chat {
            j mls -ns $NS_MLS -type welcome -room $room -body [binary encode base64 $welcome]
        }]
        set row [$::_client mls decryptForwarded $node]
        mls_until {[dict get [$::_client mls status -jid $room] ready]}
        set got [$::_client mls decryptForwarded [mls_node application [mls_text $peer "welcome in"]]]
        $::_client write [j message -to $room -type groupchat -id w1 { j body -body "glad to be here" }]
        mls_until {[llength [mls_written application]]}
        set sent [lindex [mls_written application] end]
        set republished [lrange [mls_published] [llength $published] end]
        # Another device of the member's (bound to its OMEMO identity) makes
        # a second group for the room, with this one in it: not taken.
        set stray [mls_peer [mls_other $acc 888]]
        mls create $stray $room
        lassign [mls add $stray $room [lindex [mls_published] 5]] c2 w2
        mls merge $stray $room
        $::_client mls decryptForwarded [j message -from $acc/laptop -type chat {
            j mls -ns $NS_MLS -type welcome -room $room -body [binary encode base64 $w2]
        }]
        mls_settle
        set kept [$::_client mls status -jid $room]
        set leaves [lsort [lmap m [$::_client mls members -jid $room] { dict get $m device }]]
        set still [$::_client mls decryptForwarded [mls_node application [mls_text $peer "still the one group"]]]
        set other [$::_client mls decryptForwarded [mls_node application [mls_text $stray "the other group"]]]
        list [llength $ids] [llength $lasts] [string match kp-last-* [lindex $lasts 0]] \
            [regexp {^kp-[0-9a-f]{16}$} $usedId] $row [$::_client mls status -jid $room] \
            [xsearch $got body -get body] [xsearch $sent -get @id] [xsearch [mls_opened $peer $sent] content body -get body] \
            [expr {$usedId in [mls_retracted]}] [expr {[llength $republished] / 3}] [dict get $kept epoch] \
            [expr {$leaves eq [lsort [list 777 [$::_client omemo device_id]]]}] \
            [xsearch $still body -get body] [dict getdef $other omemo_unreadable ""]
    } -result {11 1 1 1 {} {on 1 ready 1 members 2 people 1 epoch 1 strangers 0 full 0} {welcome in} w1 {glad to be here} 1 1 1 1 {still the one group} not_for_us}

test mls-old-one-time-key-packages-are-replaced {a one-time key package older than half of OpenMLS's lifetime (42 days) is retracted from the node and replaced at the next top-up, and forgotten a day later; younger ones are kept} \
    -constraints mls {*}$mls_env -body {
        set t0 [expr {1000 * 86400000}]
        mls_clock_at $t0
        mls_up
        mls_until {[llength [mls_published]] >= 33}
        set first [lmap {id last kp} [mls_published] { if {$last} continue; set id }]
        $::_client conn clear
        mls_clock_at [expr {$t0 + 41 * 86400000}]
        $::_client mls TopUp
        set young [list [llength [mls_retracted]] [llength [lmap {id last kp} [mls_published] { if {$last} continue; set id }]]]
        $::_client conn clear
        mls_clock_at [expr {$t0 + 42 * 86400000}]
        $::_client mls TopUp
        set gone [mls_retracted]
        set fresh [lmap {id last kp} [mls_published] { if {$last} continue; set id }]
        set held [dict size [dict filter [$::_client mls Kps] script {k e} { dict exists $e retire }]]
        mls_clock_at [expr {$t0 + 43 * 86400000}]
        $::_client mls TopUp
        set after [dict size [dict filter [$::_client mls Kps] script {k e} { dict exists $e retire }]]
        list $young [expr {[lsort $gone] eq [lsort -unique $first]}] [llength $fresh] \
            [llength [lmap id $fresh { if {$id in $first} continue; set id }]] $held $after
    } -result {{0 0} 1 10 10 10 0}

# ---- who may send a welcome -------------------------------------------------

test mls-a-welcome-naming-another-room-evicts-nothing {a welcome whose group is this room's but which says it is for another room this client is in is refused before anything changes: the group shared with the others is kept and still opens their messages} \
    -constraints mls {*}$mls_env -body {
        mls_up [list peer $acc/laptop]
        set peer [mls_peer [mls_other $acc 777]]
        mls_started [list $peer]
        set other other@conference.example.com
        mls_in_room $other
        set pb [mls_peer [mls_other $acc 888]]
        mls create $pb $room
        lassign [mls add $pb $room [lindex [mls_own_kps] 3]] c w
        mls merge $pb $room
        mls_welcome $w $acc/laptop $other
        mls_settle
        set got [$::_client mls decryptForwarded [mls_node application [mls_text $peer "still here"]]]
        list [$::_client mls status -jid $room] [dict get [$::_client mls status -jid $other] ready] \
            [xsearch $got body -get body]
    } -result {{on 1 ready 1 members 2 people 1 epoch 1 strangers 0 full 0} 0 {still here}}

test mls-a-welcome-from-a-stranger-or-a-non-member-is-not-taken {a welcome is taken only when the member whose signature it carries is the account that sent it and has an affiliation in the room: one made by an occupant without an affiliation, the same one sent by a member's account, are not; the member's own is} \
    -constraints mls {*}$mls_env -body {
        mls_up [list peer $acc/laptop eve eve@example.com/x]
        set eve [mls_peer [mls_other eve@example.com 901] eve@example.com]
        set peer [mls_peer [mls_other $acc 777]]
        set kps [mls_own_kps]
        mls create $eve $room
        lassign [mls add $eve $room [lindex $kps 0]] c w1
        mls merge $eve $room
        mls_welcome $w1 eve@example.com/x
        mls_settle
        set byEve [dict get [$::_client mls status -jid $room] ready]
        mls_welcome $w1 $acc/laptop
        mls_settle
        set forwarded [dict get [$::_client mls status -jid $room] ready]
        mls create $peer $room
        lassign [mls add $peer $room [lindex $kps 1]] c w2
        mls merge $peer $room
        mls_welcome $w2 $acc/laptop
        mls_until {[dict get [$::_client mls status -jid $room] ready]}
        set got [$::_client mls decryptForwarded [mls_node application [mls_text $peer "the member's group"]]]
        list $byEve $forwarded [$::_client mls status -jid $room] [xsearch $got body -get body]
    } -result {0 0 {on 1 ready 1 members 2 people 1 epoch 1 strangers 0 full 0} {the member's group}}

test mls-a-room-member's-welcome-passes-the-stranger-rule {with messages_from_strangers off, a welcome from a member of a room this client is in who is no contact passes and is taken, with no <Blocked>; the same from a stranger for a room this client does not know is dropped as a stranger's, and a welcome carrying a body is no bare welcome} \
    -constraints mls {*}$mls_env -body {
        tacky setting set -key messages_from_strangers -value 0
        set ::blocked {}
        tacky listen message <Blocked> [list apply {{ev} { lappend ::blocked [dict get $ev -from] }}]
        set far stranger@other.example
        mls_up [list far $far/pc]
        set sp [mls_peer [mls_other $far 601] $far]
        set ::mls_roster [list $acc $far]
        set kps [mls_own_kps]
        mls create $sp $room
        lassign [mls add $sp $room [lindex $kps 0]] c w
        mls merge $sp $room
        set mk {{r w extra} {
            j message -from stranger@other.example/pc -to user@example.com/phone -type chat -id w-[clock microseconds] {
                j archived -ns urn:xmpp:mam:tmp -by user@example.com -id a[clock microseconds]
                j stanza-id -ns urn:xmpp:sid:0 -by user@example.com -id a[clock microseconds]
                j mls -ns https://ns.another.im/mls/0 -type welcome -room $r -body [binary encode base64 $w]
                j store -ns urn:xmpp:hints
                if {$extra} { j body -body "hello there" }
            }
        }}
        $::_client conn feed [apply $mk lost@conference.example.com $w 0]
        $::_client conn feed [apply $mk $room $w 1]
        mls_settle
        set before [list [dict get [$::_client mls status -jid $room] ready] [lsort -unique $::blocked] [llength $::blocked]]
        $::_client conn feed [apply $mk $room $w 0]
        mls_settle
        mls_until {[dict get [$::_client mls status -jid $room] ready]}
        list $before [dict get [$::_client mls status -jid $room] ready] [llength $::blocked] \
            [llength [dict get [$::_client message messagestore get latest $far] messages]]
    } -result [list [list 0 stranger@other.example 2] 1 2 0]

test mls-a-welcome-before-the-room-is-joined-waits-for-the-join {a welcome that comes before this client is in the room (offline storage, at login) is looked at once the room is joined, and taken then} \
    -constraints mls {*}$mls_env -body {
        ::drafts_h::up $::_client $::acc phone
        set peer [mls_peer [mls_other $acc 777]]
        set kps [mls_own_kps]
        mls create $peer $room
        lassign [mls add $peer $room [lindex $kps 0]] c w
        mls merge $peer $room
        mls_welcome $w $acc/laptop
        mls_settle
        set before [dict get [$::_client mls status -jid $room] ready]
        mls_in_room $room
        mls_until {[dict get [$::_client mls status -jid $room] ready]}
        list $before [dict get [$::_client mls status -jid $room] members]
    } -result {0 2}

test mls-stray-pre-join-welcomes-evict-only-their-senders-own {welcomes for rooms not known yet are held per sender: one account naming many rooms keeps its latest few and evicts nothing of another's, so the member's welcome that came first is still taken once its room is joined} \
    -constraints mls {*}$mls_env -body {
        ::drafts_h::up $::_client $::acc phone
        set peer [mls_peer [mls_other $acc 777]]
        set kps [mls_own_kps]
        mls create $peer $room
        lassign [mls add $peer $room [lindex $kps 0]] c w
        mls merge $peer $room
        mls_welcome $w $acc/laptop
        for {set i 0} {$i < 70} {incr i} {
            mls_welcome $w eve@example.com/x room$i@conference.example.com
        }
        mls_settle
        mls_in_room $room
        mls_until {[dict get [$::_client mls status -jid $room] ready]}
        dict get [$::_client mls status -jid $room] members
    } -result 2

test mls-a-rejoin-takes-only-a-welcome-that-carries-the-group-on {a device that missed a commit says rejoin; a welcome then is taken only from one of its group's leaves and for a later epoch: a fresh group of another device of the member's is refused, the group kept; the welcome of the member that took its old leaf out and added it anew is taken, and it reads that member again} \
    -constraints mls {*}$mls_env -body {
        mls_up [list peer $acc/laptop]
        set pa [mls_peer [mls_other $acc 777]]
        set pb [mls_peer [mls_other $acc 888]]
        set pc [mls_peer [mls_other $acc 999]]
        set pd [mls_peer [mls_other $acc 666]]
        mls_started [list $pa]
        set kps [mls_own_kps]
        lassign [mls add $pa $room [lindex [mls key_package $pb] 0]] lost
        mls merge $pa $room
        lassign [mls add $pa $room [lindex [mls key_package $pc] 0]] next
        mls merge $pa $room
        $::_client mls decryptForwarded [mls_node commit $next]
        set said [llength [mls_written rejoin]]
        # Another device of the member's, in no leaf of this device's group,
        # makes a group of the room's at a later epoch.
        mls create $pd $room
        foreach i {1 2 3} { lassign [mls commit $pd $room 0] u; mls merge $pd $room }
        lassign [mls add $pd $room [lindex $kps 0]] c w
        mls merge $pd $room
        mls_welcome $w $acc/laptop
        mls_settle
        set kept [$::_client mls status -jid $room]
        # The member takes the old leaf out and adds this device anew.
        set mine [$::_client omemo device_id]
        set old ""
        foreach {i identity key} [mls leaves $pa $room] {
            if {[string match "$acc/$mine/*" $identity]} { set old $i }
        }
        lassign [mls commit $pa $room 1 [lindex $kps 1] $old] readd w2
        mls merge $pa $room
        mls_welcome $w2 $acc/laptop
        mls_until {[dict get [$::_client mls status -jid $room] epoch] == 4}
        set got [$::_client mls decryptForwarded [mls_node application [mls_text $pa "back in step"]]]
        list $said [dict get $kept ready] [dict get $kept epoch] [dict get [$::_client mls status -jid $room] members] \
            [xsearch $got body -get body] [dict get [$::_client mls Room $room] rejoin_at]
    } -result {1 1 1 4 {back in step} 0}

test mls-rejoin-is-said-only-for-a-member-of-the-group {the epoch a message states is read before anything is checked: one for a later epoch from an occupant in no leaf of the group, or from one the room did not name, makes no rejoin; from a member it does, and a commit of the group's epoch that applies afterwards ends the wait for a welcome} \
    -constraints mls {*}$mls_env -body {
        mls_up [list peer $acc/laptop mallory mallory@example.com/x]
        set pa [mls_peer [mls_other $acc 777]]
        mls_started [list $pa]
        lassign [mls new ""] mal
        lappend ::mls_peers $mal
        mls create $mal $room
        foreach i {1 2} { lassign [mls commit $mal $room 0] u; mls merge $mal $room }
        set later [lindex [mls encrypt $mal $room "from later"] 0]
        $::_client mls decryptForwarded [mls_node application $later mallory]
        $::_client mls decryptForwarded [mls_node application $later ghost]
        set none [llength [mls_written rejoin]]
        $::_client mls decryptForwarded [mls_node application $later peer]
        set said [list [llength [mls_written rejoin]] [expr {[dict get [$::_client mls Room $room] rejoin_at] > 0}]]
        lassign [mls commit $pa $room 0] update
        mls merge $pa $room
        $::_client mls decryptForwarded [mls_node commit $update]
        list $none $said [dict get [$::_client mls Room $room] rejoin_at] [dict get [$::_client mls status -jid $room] epoch]
    } -result {0 {1 1} 0 2}

test mls-of-two-commits-the-room's-first-counts {another device's commit for the epoch this one's was made in, relayed first, is applied; this device drops its own and makes its change again on the new epoch} \
    -constraints mls {*}$mls_env -body {
        mls_up
        set pa [mls_peer [mls_other $acc 777]]
        set pb [mls_peer [mls_other $acc 888]]
        set pc [mls_peer [mls_other $acc 999]]
        mls_started [list $pa]
        # Both add a device at epoch 1: this client adds B, the peer adds C.
        mls_offer [list $pa $pb]
        $::_client mls Sync $room 1
        mls_until {[llength [mls_written commit]] == 2}
        lassign [mls add $pa $room [lindex [mls key_package $pc] 0]] theirs welcome
        mls merge $pa $room
        $::_client mls decryptForwarded [mls_node commit $theirs]
        set after [$::_client mls status -jid $room]
        # Its own commit, relayed second, is for an epoch that is over.
        mls_relay [lindex [mls_written commit] 1]
        mls_until {[llength [mls_written commit]] == 3}
        mls_relay [lindex [mls_written commit] 2]
        mls process $pa [mls_bytes [lindex [mls_written commit] 2]]
        mls join $pb [mls_bytes [lindex [mls_written welcome] end]] $::room
        list [dict get $after epoch] [dict get $after members] [dict get [$::_client mls status -jid $room] members] \
            [llength [mls members $pb $room]] [lindex [mls epoch $pa $room] 0]
    } -result {2 3 4 8 3}

test mls-a-commit-labelled-application-is-taken-as-a-commit {what the MLS message is decides, not the `type` its sender wrote: another device's commit for the epoch this one's was made in, sent as type='application', counts as that commit (ours is dropped and made again, nothing waits on it for ever); a member's application message sent as type='commit' is opened as the message it is} \
    -constraints mls {*}$mls_env -body {
        mls_up [list peer $acc/laptop]
        set pa [mls_peer [mls_other $acc 777]]
        set pb [mls_peer [mls_other $acc 888]]
        mls_started [list $pa]
        mls_offer [list $pa $pb]
        $::_client mls Sync $room 1
        mls_until {[llength [mls_written commit]] == 2}
        lassign [mls commit $pa $room 0] theirs
        mls merge $pa $room
        set row [$::_client mls decryptForwarded [mls_node application $theirs]]
        set after [list [dict get [$::_client mls status -jid $room] epoch] [dict get [$::_client mls Room $room] pending]]
        # Ours, relayed second, is for an epoch that is over; the change goes again.
        mls_relay [lindex [mls_written commit] 1]
        mls_until {[llength [mls_written commit]] == 3}
        mls_relay [lindex [mls_written commit] 2]
        mls process $pa [mls_bytes [lindex [mls_written commit] 2]]
        set got [$::_client mls decryptForwarded [mls_node commit [mls_text $pa "labelled a commit"]]]
        $::_client write [j message -to $room -type groupchat -id lc1 { j body -body "not wedged" }]
        mls_until {[llength [mls_written application]]}
        list $row $after [dict get [$::_client mls status -jid $room] epoch] [dict get [$::_client mls status -jid $room] members] \
            [xsearch $got body -get body] [xsearch [lindex [mls_written application] end] -get @id]
    } -result {{} {2 {}} 3 3 {labelled a commit} lc1}

# ---- trust ----------------------------------------------------------------

test mls-takes-only-a-device-its-omemo-identity-vouches-for {a key package whose credential another device signed is not added, and a message from a member whose credential does not check is not shown} \
    -constraints mls {*}$mls_env -body {
        mls_up [list x $acc/laptop]
        set a [mls_other $acc 777]
        set b [mls_other $acc 888]
        # Says it is device 777, signed by device 888.
        set forged [mls_peer $a "" $b]
        mls_offer [list $forged]
        $::_client mls enable -jid $room
        mls_settle
        set added [list [llength [mls_written commit]] [dict get [$::_client mls status -jid $room] members]]
        # A group that device made, with this one in it: its messages are not shown.
        $::_client mls Publish
        set kp [lindex [mls_published] 2]
        set other den2@conference.example.com
        mls create $forged $other
        lassign [mls add $forged $other $kp] commit welcome
        mls merge $forged $other
        $::_client mls decryptForwarded [j message -from $acc/laptop -type chat {
            j mls -ns $NS_MLS -type welcome -room $other -body [binary encode base64 $welcome]
        }]
        # Even in the room, its welcome is not taken: the credential does not check.
        $::_client muc join -jid $other -nick me
        $::_client conn feed [j presence -from $other/me -to $acc/phone {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role participant -affiliation member -jid $acc/phone
                j status -code 110
            }
        }]
        mls_settle
        $::_client mls decryptForwarded [j message -from $acc/laptop -type chat {
            j mls -ns $NS_MLS -type welcome -room $other -body [binary encode base64 $welcome]
        }]
        mls_settle
        set envl [::tacky::xmpp::sce::wrap [list [j body -ns jabber:client -body "trust me"]] -to $other -from $acc]
        set got [$::_client mls decryptForwarded [j message -from $other/x -type groupchat {
            j mls -ns $NS_MLS -type application -body [binary encode base64 \
                [lindex [mls encrypt $forged $other [::tacky::xmpp::sce::serialize $envl]] 0]]
            j body -body "This message is encrypted with MLS, which this app cannot read."
        }]]
        list $added [dict get [$::_client mls status -jid $other] ready] [dict getdef $got unreadable ""] \
            [string match "*trust me*" $got]
    } -result [list {0 1} 0 unreadable:$NS_MLS 0]

test mls-adds-no-device-omemo-would-not-encrypt-to {a device the user marked untrusted in OMEMO is not added when the group is made, though it published a key package} \
    -constraints mls {*}$mls_env -body {
        mls_up
        set ok [mls_peer [mls_other $acc 777]]
        set no [mls_peer [mls_other $acc 888]]
        $::_client omemo trust -jid $acc -device 888 -state untrusted
        mls_offer [list $ok $no]
        $::_client mls enable -jid $room
        mls_until {[llength [mls_written commit]]}
        mls_relay [lindex [mls_written commit] 0]
        list [dict get [$::_client mls status -jid $room] members] \
            [expr {[lsort [lmap m [$::_client mls members -jid $room] { dict get $m device }]]
                eq [lsort [list 777 [$::_client omemo device_id]]]}]
    } -result {2 1}

test mls-removes-a-device-trust-was-taken-from-at-the-next-speak {once the user marks a member device untrusted, the next message to the room first commits its removal, then goes sealed to the rest} \
    -constraints mls {*}$mls_env -body {
        mls_up
        set pa [mls_peer [mls_other $acc 777]]
        set pb [mls_peer [mls_other $acc 888]]
        mls_started [list $pa $pb]
        $::_client omemo trust -jid $acc -device 888 -state untrusted
        $::_client write [j message -to $room -type groupchat -id t1 { j body -body "not for 888" }]
        set held [list [llength [mls_written commit]] [llength [mls_written application]]]
        mls_relay [lindex [mls_written commit] end]
        mls_follow [lindex [mls_written commit] end] [list $pa $pb]
        set sent [lindex [mls_written application] end]
        list $held [dict get [$::_client mls status -jid $room] members] [mls has $pb $room] \
            [xsearch [mls_opened $pa $sent] content body -get body] [catch {mls process $pb [mls_bytes $sent]}]
    } -result {{2 0} 2 0 {not for 888} 1}

test mls-rows-are-mls-with-the-sender's-fingerprint-and-trust {a sealed message the room relays goes through the client's own message path and is stored as the message it held, encryption mls, the sender device's OMEMO fingerprint as sender_fp, and untrusted_sender once OMEMO no longer trusts that device; the commit beside it makes no row} \
    -constraints mls {*}$mls_env -body {
        mls_up [list peer $acc/laptop]
        set peer [mls_peer [mls_other $acc 777]]
        mls_offer [list $peer]
        $::_client mls enable -jid $room
        mls_until {[llength [mls_written commit]]}
        # The room relays the commit, as a stanza on the stream.
        set commit [lindex [mls_written commit] 0]
        dict set commit attrs from $room/me
        dict set commit attrs to $acc/phone
        $::_client conn feed $commit
        update
        mls_until {[llength [mls_written welcome]]}
        mls join $peer [mls_bytes [lindex [mls_written welcome] 0]] $::room
        set node [mls_node application [mls_text $peer "through the front door"]]
        dict set node attrs to $acc/phone
        $::_client conn feed $node
        update
        set m [lindex [dict get [$::_client message messagestore get latest $room?join] messages] end]
        set before [dict getdef $m untrusted_sender 0]
        $::_client omemo trust -jid $acc -device 777 -state untrusted
        set m2 [lindex [dict get [$::_client message messagestore get latest $room?join] messages] end]
        list [dict get [$::_client mls status -jid $room] members] [dict get $m content body] [dict get $m encryption] \
            [expr {[dict get $m sender_fp] eq [$::_client omemo Fingerprint $acc 777]}] $before \
            [dict getdef $m2 untrusted_sender 0] \
            [llength [dict get [$::_client message messagestore get latest $room?join] messages]]
    } -result {2 {through the front door} mls 1 0 1 1}

# A device of $acc under $dev whose OMEMO bundle is on the server but not
# fetched by this client, and an MLS device bound to it.
proc mls_unpinned {dev} {
    set o [::drafts_h::other $::acc $dev]
    lassign [mls new ""] d
    lappend ::mls_peers $d
    set key [lindex [mls signature_key $d] 0]
    set sig [[dict get $o h] sign [binary format a*ca*ca*ca* $::NS_MLS 0 $::acc 0 $dev 0 $key]]
    mls set_identity $d "$::acc/$dev/[binary encode base64 $sig]"
    set ::mls_dev($d) [list $::acc $dev]
    return $d
}

test mls-a-member's-message-before-its-key-is-here-is-read-once-it-is {a member device's message that comes before this device fetched that device's OMEMO key (it joined by a welcome and has not spoken) is held, not dropped: once the key is fetched it is read and stored, once; and the next speak keeps that device's leaf} \
    -constraints mls {*}$mls_env -body {
        mls_up [list peer $acc/laptop tablet $acc/tablet]
        set pa [mls_peer [mls_other $acc 777]]
        set pu [mls_unpinned 555]
        set fp0 [$::_client omemo Fingerprint $acc 555]
        set kps [mls_own_kps]
        mls create $pa $room
        lassign [mls add $pa $room [lindex $kps 0] [lindex [mls key_package $pu] 0]] c w
        mls merge $pa $room
        mls join $pu $w $room
        mls_welcome $w $acc/laptop
        mls_until {[dict get [$::_client mls status -jid $room] ready]}
        set node [mls_node application [mls_text $pu "before the key"] tablet]
        dict set node attrs to $acc/phone
        $::_client conn feed $node
        update
        set rows [llength [dict get [$::_client message messagestore get latest $room?join] messages]]
        # The bundle is served.
        mls_settle
        mls_until {[llength [dict get [$::_client message messagestore get latest $room?join] messages]] == 1}
        set m [lindex [dict get [$::_client message messagestore get latest $room?join] messages] end]
        $::_client conn feed $node
        update
        # Its JID's device list as the server has it now.
        catch {$::_client omemo FetchDevicelist $acc legacy}
        mls_settle
        set ::mls_roster [list $acc]
        set ::mls_kps [dict create $acc [list [mls_item $pa] [mls_item $pu]]]
        $::_client write [j message -to $room -type groupchat -id up1 { j body -body "all here" }]
        mls_until {[llength [mls_written application]]}
        list $fp0 $rows [dict get $m content body] [dict get $m encryption] \
            [llength [dict get [$::_client message messagestore get latest $room?join] messages]] \
            [llength [mls_written commit]] [dict get [$::_client mls status -jid $room] members]
    } -result {{} 0 {before the key} mls 1 0 3}

test mls-the-archive's-message-before-its-key-is-here-is-read-once-it-is {a member device's message found in the room's archive before this device fetched that device's OMEMO key (a commit of the same page added it; interop #39 section 5, bug 4) is no row the host sees and not counted meanwhile: a sealed placeholder, read again once the key is here, with its text and the archive's stamp} \
    -constraints mls {*}$mls_env -body {
        # The room vouches for occupant ids: ours on our own presence, the
        # tablet's on its, which is how the archive names a sender.
        mls_up
        $::_client conn feed [j presence -from $room/me -to $acc/phone {
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-me
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role participant -affiliation member -jid $acc/phone
                j status -code 110
            }
        }]
        foreach {nick full occ} [list peer $acc/laptop occ-peer tablet $acc/tablet occ-tablet] {
            $::_client conn feed [j presence -from $room/$nick -to $acc/phone {
                j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ
                j x -ns http://jabber.org/protocol/muc#user {
                    j item -role participant -affiliation member -jid $full
                }
            }]
        }
        # The room's disco#info: members-only and non-anonymous, with
        # occupant ids -- a room OMEMO keeps the occupants' ids for, which
        # is how the archive's message is given to its sender.
        set q ""
        foreach st [$::_client conn get_written] {
            if {[dict get $st tag] eq "iq" && [xsearch $st -get @to] eq $room
                    && [xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""
                    && [xsearch $st query -get @node] eq ""} { set q $st }
        }
        if {$q eq ""} { error "no disco#info asked of $room" }
        $::_client conn feed [j iq -type result -from $room -id [xsearch $q -get @id] {
            j query -ns http://jabber.org/protocol/disco#info {
                j identity -category conference -type text
                foreach f {http://jabber.org/protocol/muc muc_membersonly muc_nonanonymous
                        urn:xmpp:occupant-id:0 urn:xmpp:sid:0 urn:xmpp:mam:2} { j feature -var $f }
            }
        }]
        update
        set pa [mls_peer [mls_other $acc 777]]
        set pu [mls_unpinned 555]
        set kps [mls_own_kps]
        mls create $pa $room
        lassign [mls add $pa $room [lindex $kps 0] [lindex [mls key_package $pu] 0]] c w
        mls merge $pa $room
        mls join $pu $w $room
        mls_welcome $w $acc/laptop
        mls_until {[dict get [$::_client mls status -jid $room] ready]}
        set node [j message -from $room/tablet -type groupchat -id x[clock microseconds] {
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-tablet
            j mls -ns $::NS_MLS -type application -body [binary encode base64 [mls_text $pu "from the archive"]]
            j body -body "This message is encrypted with MLS, which this app cannot read."
        }]
        set page [j result -ns urn:xmpp:mam:2 -id arch-1 {
            j forwarded -ns urn:xmpp:forward:0 {
                j delay -ns urn:xmpp:delay -stamp 2026-11-18T10:00:00Z
                j #as-is $node
            }
        }]
        $::_client message CatchupPage [dict create complete 1 messages [list $page]] $room?join
        update
        set sealed0 [llength [$::_client message messagestore sealedRows $room?join]]
        set shown0 [llength [lmap m [dict get [$::_client message messagestore get latest $room?join] messages] {
            if {[dict getdef $m unreadable ""] eq "sealed"} continue
            set m
        }]]
        # The room's walk (the harness never answers the join's query) ends:
        # its settle reads the sealed row, still waiting for the key.
        $::_client message CatchupSettled $room?join 0
        update
        set sealed1 [llength [$::_client message messagestore sealedRows $room?join]]
        # The bundle is served: the key is here, the placeholder read again.
        mls_settle
        mls_until {[llength [$::_client message messagestore sealedRows $room?join]] == 0}
        set rows [dict get [$::_client message messagestore get latest $room?join] messages]
        set m [lindex $rows end]
        list $sealed0 $shown0 $sealed1 [llength $rows] [dict get $m content body] [dict get $m encryption] \
            [dict getdef $m unreadable ""] [dict get $m server_id] [dict get $m timestamp]
    } -result [list 1 0 1 1 {from the archive} mls {} arch-1 [clock scan 2026-11-18T10:00:00Z -format %Y-%m-%dT%H:%M:%SZ -timezone :UTC]000000]

test mls-a-message-the-room-gives-to-another-occupant-is-not-shown {the credential's JID, the envelope's from and the real JID the room names for the stanza's occupant must agree: a member's sealed message relayed as another occupant's, or with an envelope from another JID, is not shown} \
    -constraints mls {*}$mls_env -body {
        mls_up [list peer $acc/laptop mallory mallory@example.com/x]
        set peer [mls_peer [mls_other $acc 777]]
        mls_started [list $peer]
        set moved [$::_client mls decryptForwarded [mls_node application [mls_text $peer "who said this"] mallory]]
        set forged [$::_client mls decryptForwarded [mls_node application [mls_text $peer "from someone else" mallory@example.com]]]
        set right [$::_client mls decryptForwarded [mls_node application [mls_text $peer "me"]]]
        list $moved $forged [xsearch $right body -get body]
    } -result {{} {} me}

# ---- on, leave, saved state ------------------------------------------------

test mls-off-says-leave-and-sends-as-before {turned off, the device says leave to the room (bodyless, kept by the archive) and a message to the room goes in the clear again; the group is kept and still opens what others seal} \
    -constraints mls {*}$mls_env -body {
        mls_up [list peer $acc/laptop]
        set peer [mls_peer [mls_other $acc 777]]
        mls_started [list $peer]
        $::_client mls disable -jid $room
        set leave [lindex [mls_written leave] 0]
        $::_client write [j message -to $room -type groupchat -id p1 { j body -body "back in the clear" }]
        set w [lindex [lmap x [$::_client conn get_written] { if {[xsearch $x -get @id] ne "p1"} continue; set x }] 0]
        set got [$::_client mls decryptForwarded [mls_node application [mls_text $peer "still sealed"]]]
        list [xsearch $leave -get {@to @type}] [expr {[xsearch $leave mls -get @device] == [$::_client omemo device_id]}] [llength [xsearch $leave body]] \
            [llength [xsearch $leave store -ns urn:xmpp:hints]] \
            [xsearch $w body -get body] [llength [xsearch $w mls -ns $NS_MLS]] [xsearch $got body -get body] \
            [$::_client mls status -jid $room]
    } -result [list [list $room groupchat] 1 0 1 {back in the clear} 0 {still sealed} \
        {on 0 ready 1 members 2 people 1 epoch 1 strangers 0 full 0}]

# Our own row of the last send to the room: {encryption body}.
proc mls_own_row {} {
    set rows [dict get [$::_client message messagestore get latest $::room?join] messages]
    set own [lsearch -all -inline -index 0 -exact [lmap m $rows { list [dict get $m is_outgoing] $m }] 1]
    set m [lindex $own end 1]
    list [dict get $m encryption] [dict get $m content body]
}

test mls-own-rows-say-mls {our own message to a room MLS seals is stored as encryption mls, as the others' are (interop #39 section 9: the app drew our own sealed lines as sent in the clear); turned off, the next one is stored in the clear, as it goes} \
    -constraints mls {*}$mls_env -body {
        mls_up [list peer $acc/laptop]
        set peer [mls_peer [mls_other $acc 777]]
        mls_started [list $peer]
        $::_client message send -chat $room?join -body "sealed mine"
        update
        set sealed [mls_own_row]
        set app [lindex [mls_written application] end]
        $::_client mls disable -jid $room
        $::_client message send -chat $room?join -body "clear mine"
        update
        list $sealed [xsearch [mls_opened $peer $app] content body -get body] [mls_own_row]
    } -result {{mls {sealed mine}} {sealed mine} {{} {clear mine}}}

test mls-a-held-own-row-loses-its-stamp-when-it-goes-in-the-clear {a message of ours that waited for the room's group is stored as mls; MLS turned off before the group was there sends it in the clear, and its row says so, with a <Status> that says encryption ""} \
    -constraints mls {*}$mls_env -body {
        mls_up
        set peer [mls_peer [mls_other $acc 777]]
        mls_offer [list $peer]
        set ::mls_statuses {}
        tacky listen message <Status> [list apply {{ev} { if {[dict exists $ev -encryption]} { lappend ::mls_statuses [dict get $ev -encryption] } }}]
        $::_client mls enable -jid $room
        mls_until {[llength [mls_written commit]]}
        $::_client message send -chat $room?join -body "waited"
        update
        set held [list [mls_own_row] [llength [mls_written application]]]
        $::_client mls disable -jid $room
        update
        set plain [lmap w [$::_client conn get_written] {
            if {[xsearch $w -get @type] ne "groupchat" || [xsearch $w body -get body] ne "waited"} continue
            llength [xsearch $w mls -ns $NS_MLS]
        }]
        set out [list $held $plain [mls_own_row] $::mls_statuses]
        unset ::mls_statuses
        set out
    } -result {{{mls waited} 0} 0 {{} waited} {{}}}

# Our own row of the last send to the room as the store has it: its id,
# {encryption body edited}.
proc mls_own_id {} {
    set rows [dict get [$::_client message messagestore get latest $::room?join] messages]
    set own [lsearch -all -inline -index 0 -exact [lmap m $rows { list [dict get $m is_outgoing] $m }] 1]
    dict get [lindex $own end 1] id
}

test mls-own-correction-keeps-mls {our own correction in a room MLS seals goes sealed and the row it corrects keeps encryption mls (interop #39 section 11 point 2: the app drew the corrected line "Not encrypted · edited")} \
    -constraints mls {*}$mls_env -body {
        mls_up [list peer $acc/laptop]
        set peer [mls_peer [mls_other $acc 777]]
        mls_started [list $peer]
        $::_client message send -chat $room?join -body "sealed mine"
        update
        set n [llength [mls_written application]]
        $::_client message edit -chat $room?join -id [mls_own_id] -body "sealed fixed"
        update
        set app [lindex [mls_written application] end]
        set plain [lmap w [$::_client conn get_written] {
            if {[xsearch $w body -get body] ne "sealed fixed"} continue
            set w
        }]
        list [expr {[llength [mls_written application]] - $n}] \
            [xsearch [mls_opened $peer $app] content body -get body] [llength $plain] [mls_own_row]
    } -result {1 {sealed fixed} 0 {mls {sealed fixed}}}

test mls-held-own-correction-loses-its-stamp-when-it-goes-in-the-clear {our message and its correction that waited for the room's group are stored as mls; MLS turned off before the group was there sends both in the clear, and the row says so} \
    -constraints mls {*}$mls_env -body {
        mls_up
        set peer [mls_peer [mls_other $acc 777]]
        mls_offer [list $peer]
        $::_client mls enable -jid $room
        mls_until {[llength [mls_written commit]]}
        $::_client message send -chat $room?join -body "waited"
        update
        $::_client message edit -chat $room?join -id [mls_own_id] -body "waited fixed"
        update
        set held [mls_own_row]
        $::_client mls disable -jid $room
        update
        list $held [mls_own_row]
    } -result {{mls {waited fixed}} {{} {waited fixed}}}

test mls-enable-after-off-and-removal-says-hello-and-waits {a device that turned MLS off and was then taken out of the room's group makes no second group when it turns MLS on again: it says hello and waits, and the member who adds it back hands it the room's group} \
    -constraints mls {*}$mls_env -body {
        mls_up [list peer $acc/laptop]
        set peer [mls_peer [mls_other $acc 777]]
        mls_started [list $peer]
        $::_client mls disable -jid $room
        lassign [mls remove $peer $room [lindex [mls identity [$::_client mls Device]] 0]] out
        mls merge $peer $room
        $::_client mls decryptForwarded [mls_node commit $out]
        set gone [list [dict get [$::_client mls status -jid $room] ready] [llength [mls_written hello]]]
        $::_client mls enable -jid $room
        mls_until {[llength [mls_written hello]] == 1}
        mls_settle
        set waiting [list [llength [mls_written commit]] [dict get [$::_client mls status -jid $room] on] \
            [dict get [$::_client mls Room $room] awaiting]]
        lassign [mls add $peer $room [lindex [mls_own_kps] 0]] c w
        mls merge $peer $room
        mls_welcome $w $acc/laptop
        mls_until {[dict get [$::_client mls status -jid $room] ready]}
        list $gone $waiting [llength [mls_written commit]] [dict get [$::_client mls status -jid $room] epoch] \
            [dict get [$::_client mls Room $room] awaiting]
    } -result {{0 0} {1 1 1} 1 3 0}

test mls-enable-after-removal-by-another-makes-the-group-only-when-no-welcome-comes {a device another member took out of the room's group (it said hello since) makes no second group on enable: it says hello again and waits; with no welcome in the time it waits, nobody holds the group and it makes it} \
    -constraints mls {*}$mls_env -body {
        mls_up [list peer $acc/laptop]
        set peer [mls_peer [mls_other $acc 777]]
        mls_started [list $peer]
        lassign [mls remove $peer $room [lindex [mls identity [$::_client mls Device]] 0]] out
        mls merge $peer $room
        $::_client mls decryptForwarded [mls_node commit $out]
        set hellos [llength [mls_written hello]]
        $::_client mls enable -jid $room
        mls_until {[llength [mls_written hello]] == $hellos + 1}
        mls_settle
        set before [llength [mls_written commit]]
        $::_client mls Unawaited $room
        mls_until {[llength [mls_written commit]] == 2}
        list $hellos $before [llength [mls_written commit]]
    } -result {1 1 2}

test mls-enable-in-a-room-with-mls-traffic-says-hello {a device that never held the room's group but saw its MLS messages (ready 0) says hello on enable instead of making a second group} \
    -constraints mls {*}$mls_env -body {
        mls_up [list peer $acc/laptop]
        set peer [mls_peer [mls_other $acc 777]]
        mls create $peer $room
        set ::mls_kps [dict create $acc [list [mls_item $peer]]]
        $::_client mls decryptForwarded [mls_node application [lindex [mls encrypt $peer $room hidden] 0]]
        set hellos [llength [mls_written hello]]
        $::_client mls enable -jid $room
        mls_until {[dict get [$::_client mls Room $room] awaiting]}
        mls_settle
        list $hellos [llength [mls_written hello]] [llength [mls_written commit]] [dict get [$::_client mls Room $room] seen]
    } -result {1 2 0 1}

test mls-a-device-that-said-leave-is-removed-at-the-next-speak {a member device's leave marker: the next message this device sends first commits that device's removal, and it is not added back} \
    -constraints mls {*}$mls_env -body {
        mls_up [list peer $acc/laptop]
        set peer [mls_peer [mls_other $acc 777]]
        mls_started [list $peer]
        mls_relay [mls_marker leave 777]
        $::_client write [j message -to $room -type groupchat -id l1 { j body -body "bye then" }]
        mls_until {[llength [mls_written commit]] == 2}
        mls_relay [lindex [mls_written commit] end]
        mls_settle
        list [llength [mls_written commit]] [llength [mls_written application]] \
            [dict get [$::_client mls status -jid $room] members]
    } -result {2 1 1}

test mls-a-replayed-message-after-a-reload-is-not-shown {a message opened, then the state read back from the store (a restart), and the same message again: it is not shown a second time} \
    -constraints mls {*}$mls_env -body {
        mls_up [list peer $acc/laptop]
        set peer [mls_peer [mls_other $acc 777]]
        mls_started [list $peer]
        set node [mls_node application [mls_text $peer "once"]]
        set first [$::_client mls decryptForwarded $node]
        $::_client mls Reload
        set again [$::_client mls decryptForwarded $node]
        set next [$::_client mls decryptForwarded [mls_node application [mls_text $peer "and on"]]]
        list [xsearch $first body -get body] $again [xsearch $next body -get body]
    } -result {once {} {and on}}

# ---- whoever speaks next ---------------------------------------------------

test mls-hello-from-a-new-device-is-added-at-the-next-speak {a member's new device says hello; the next message this device sends first adds it by a commit and sends it a welcome} \
    -constraints mls {*}$mls_env -body {
        mls_up [list peer $acc/laptop tablet $acc/tablet]
        set pa [mls_peer [mls_other $acc 777]]
        set pb [mls_peer [mls_other $acc 888]]
        mls_started [list $pa]
        mls_offer [list $pa $pb]
        mls_relay [mls_marker hello 888 tablet]
        $::_client write [j message -to $room -type groupchat -id h1 { j body -body "hi tablet" }]
        mls_until {[llength [mls_written commit]] == 2}
        mls_relay [lindex [mls_written commit] end]
        mls join $pb [mls_bytes [lindex [mls_written welcome] end]] $::room
        set sent [lindex [mls_written application] end]
        list [dict get [$::_client mls status -jid $room] members] [xsearch [mls_opened $pb $sent] content body -get body]
    } -result {3 {hi tablet}}

test mls-a-device-without-a-group-says-hello {a device that is in no group for a room whose messages carry MLS says hello once (bodyless, its device id), again after two minutes, not before} \
    -constraints mls {*}$mls_env -body {
        mls_up [list peer $acc/laptop]
        set peer [mls_peer [mls_other $acc 777]]
        mls create $peer $room
        mls_clock_at 1000000
        set got [$::_client mls decryptForwarded [mls_node application [lindex [mls encrypt $peer $room hidden] 0]]]
        $::_client mls decryptForwarded [mls_node application [lindex [mls encrypt $peer $room hidden2] 0]]
        set once [llength [mls_written hello]]
        mls_clock_at [expr {1000000 + 121000}]
        $::_client mls decryptForwarded [mls_node application [lindex [mls encrypt $peer $room hidden3] 0]]
        set hello [lindex [mls_written hello] 0]
        list [dict get $got unreadable] $once [llength [mls_written hello]] \
            [expr {[xsearch $hello mls -get @device] == [$::_client omemo device_id]}] [llength [xsearch $hello body]]
    } -result [list unreadable:$NS_MLS 1 2 1 0]

test mls-more-devices-than-a-commit-takes-are-two-commits {more devices to add than a commit takes are added by one commit after another, each applied when the room hands it back} \
    -constraints mls {*}$mls_env -body {
        set ::tacky_mls::ADD_MAX 2
        mls_up
        set peers [lmap dev {701 702 703} { mls_peer [mls_other $acc $dev] }]
        mls_offer $peers
        $::_client mls enable -jid $room
        mls_until {[llength [mls_written commit]]}
        mls_relay [lindex [mls_written commit] 0]
        set one [llength [mls_written commit]]
        mls_relay [lindex [mls_written commit] 1]
        list $one [llength [mls_written commit]] [llength [mls_written welcome]] \
            [dict get [$::_client mls status -jid $room] members]
    } -result {2 2 2 4}

test mls-a-member-out-of-the-room-is-removed-and-a-stranger-flagged {a device added by another member whose JID has no affiliation in the room is applied, counted as a stranger and told as a notice naming who added it; the next speak removes it, and a member whose affiliation is gone with it} \
    -constraints mls {*}$mls_env -body {
        mls_up [list peer $acc/laptop]
        set pa [mls_peer [mls_other $acc 777]]
        set eve [mls_peer [mls_other eve@example.com 901] eve@example.com]
        set pb [mls_peer [mls_other $bob 501] $bob]
        set ::mls_roster [list $acc $bob]
        mls_offer [list $pa $pb]
        $::_client mls enable -jid $room
        mls_until {[llength [mls_written commit]]}
        mls_relay [lindex [mls_written commit] 0]
        foreach d [list $pa $pb] { mls join $d [mls_bytes [lindex [mls_written welcome] end]] $::room }
        # The peer adds eve, who is no member.
        lassign [mls add $pa $room [lindex [mls key_package $eve] 0]] theirs welcome
        mls merge $pa $room
        $::_client mls decryptForwarded [mls_node commit $theirs]
        set flagged [$::_client mls status -jid $room]
        set notice [lindex [dict get [$::_client message messagestore get latest $room?join] messages] end]
        # Bob loses his affiliation.
        set ::mls_roster [list $acc]
        mls_clock_at [expr {[tacky::clock milliseconds] + 120000}]
        $::_client write [j message -to $room -type groupchat -id s1 { j body -body "just us" }]
        mls_until {[llength [mls_written commit]] == 2}
        mls_relay [lindex [mls_written commit] end]
        set left [lmap m [$::_client mls members -jid $room] { dict get $m jid }]
        list [dict get $flagged strangers] [dict get $flagged people] \
            [dict get $notice content type] [dict get $notice content jid] [dict get $notice content by] \
            [dict get [$::_client mls status -jid $room] strangers] [lsort -unique $left] \
            [llength [mls_written application]]
    } -result [list 1 3 mls_stranger eve@example.com $acc 0 [list $acc] 1]

test mls-a-device-whose-key-does-not-check-is-a-stranger-and-names-nobody {a device a member adds whose credential does not check (it names a member's device, signed by no key of it) is counted as a stranger and told as a notice with no JID; a device that device adds is told as added by a member whose key does not check, not by the JID its credential claims} \
    -constraints mls {*}$mls_env -body {
        mls_up [list peer $acc/laptop]
        set pa [mls_peer [mls_other $acc 777]]
        set eve [mls_peer [mls_other eve@example.com 901] eve@example.com]
        mls_started [list $pa]
        lassign [mls new ""] forged
        lappend ::mls_peers $forged
        mls set_identity $forged "$acc/777/AAAA"
        lassign [mls add $pa $room [lindex [mls key_package $forged] 0]] c w
        mls merge $pa $room
        mls join $forged $w $room
        $::_client mls decryptForwarded [mls_node commit $c]
        set flagged [$::_client mls status -jid $room]
        set n1 [lindex [dict get [$::_client message messagestore get latest $room?join] messages] end]
        lassign [mls add $forged $room [lindex [mls key_package $eve] 0]] c2 w2
        mls merge $forged $room
        $::_client mls decryptForwarded [mls_node commit $c2]
        set n2 [lindex [dict get [$::_client message messagestore get latest $room?join] messages] end]
        list [dict get $flagged strangers] [dict get $n1 content type] [dict get $n1 content jid] [dict get $n1 content by] \
            [dict get [$::_client mls status -jid $room] strangers] [dict get $n2 content jid] [dict get $n2 content by]
    } -result [list 1 mls_stranger {} $acc 2 eve@example.com {}]

test mls-rejoin-takes-the-device-out-and-adds-it-anew {a member device's rejoin marker (it missed a commit): the next speak removes its old leaf and adds it with a fresh key package in one commit; it joins by the welcome and reads the room again} \
    -constraints mls {*}$mls_env -body {
        mls_up [list peer $acc/laptop]
        set pa [mls_peer [mls_other $acc 777]]
        mls_started [list $pa]
        mls_offer [list $pa]
        mls_relay [mls_marker rejoin 777]
        $::_client write [j message -to $room -type groupchat -id r1 { j body -body "back with us" }]
        mls_until {[llength [mls_written commit]] == 2}
        mls_relay [lindex [mls_written commit] end]
        mls join $pa [mls_bytes [lindex [mls_written welcome] end]] $::room
        set sent [lindex [mls_written application] end]
        list [llength [mls_written commit]] [llength [mls_written welcome]] \
            [dict get [$::_client mls status -jid $room] members] \
            [xsearch [mls_opened $pa $sent] content body -get body]
    } -result {2 2 2 {back with us}}

test mls-hello-from-a-device-already-in-the-group-takes-its-leaf-out-and-adds-it-anew {a member device whose leaf is in the group but which says hello (its welcome never opened) is removed and added with a fresh key package in one commit at the next speak; it joins by that welcome and reads the room} \
    -constraints mls {*}$mls_env -body {
        mls_up [list peer $acc/laptop]
        set pa [mls_peer [mls_other $acc 777]]
        # The peer's device is added, but takes no welcome.
        mls_offer [list $pa]
        $::_client mls enable -jid $room
        mls_until {[llength [mls_written commit]]}
        mls_relay [lindex [mls_written commit] end]
        mls_offer [list $pa]
        # It saw the commit before its welcome and said hello (its welcome
        # on the way), and says it again past two minutes: that one counts.
        mls_relay [mls_marker hello 777]
        mls_clock_at [expr {[tacky::clock milliseconds] + 121000}]
        mls_relay [mls_marker hello 777]
        $::_client write [j message -to $room -type groupchat -id hl1 { j body -body "in again" }]
        mls_until {[llength [mls_written commit]] == 2}
        set second [lindex [mls_written commit] end]
        mls_relay $second
        mls join $pa [mls_bytes [lindex [mls_written welcome] end]] $::room
        set sent [lindex [mls_written application] end]
        list [llength [mls_written welcome]] [dict get [$::_client mls status -jid $room] members] \
            [dict get [$::_client mls status -jid $room] epoch] [xsearch [mls_opened $pa $sent] content body -get body]
    } -result {2 2 2 {in again}}

test mls-a-hello-from-a-device-just-added-is-its-welcome-in-flight {a device a commit just added that says hello (it saw the commit before its welcome) is not taken out and added again: the next speak commits nothing and the device joins by the welcome it had; past two minutes such a hello counts} \
    -constraints mls {*}$mls_env -body {
        mls_up [list peer $acc/laptop]
        set pa [mls_peer [mls_other $acc 777]]
        mls_offer [list $pa]
        $::_client mls enable -jid $room
        mls_until {[llength [mls_written commit]]}
        mls_relay [lindex [mls_written commit] end]
        mls_relay [mls_marker hello 777]
        $::_client write [j message -to $room -type groupchat -id jf1 { j body -body "welcome on its way" }]
        mls_until {[llength [mls_written application]]}
        mls join $pa [mls_bytes [lindex [mls_written welcome] end]] $::room
        set sent [lindex [mls_written application] end]
        list [llength [mls_written commit]] [xsearch [mls_opened $pa $sent] content body -get body] \
            [dict size [dict get [$::_client mls Room $room] hellos]]
    } -result {1 {welcome on its way} 0}

test mls-a-hello-from-a-device-added-with-this-one-is-its-welcome-in-flight {a device that joined by a welcome takes the hello of another device the same commit added (seen before its own welcome) for its welcome on the way: its next speak takes nothing out} \
    -constraints mls {*}$mls_env -body {
        mls_up [list peer $acc/laptop tablet $acc/tablet]
        set pa [mls_peer [mls_other $acc 777]]
        set pb [mls_peer [mls_other $acc 888]]
        set kps [mls_own_kps]
        mls create $pa $room
        lassign [mls add $pa $room [lindex $kps 0] [lindex [mls key_package $pb] 0]] c w
        mls merge $pa $room
        mls_welcome $w $acc/laptop
        mls_until {[dict get [$::_client mls status -jid $room] ready]}
        mls_relay [mls_marker hello 888 tablet]
        set ::mls_kps [dict create $acc [list [mls_item $pa] [mls_item $pb]]]
        $::_client write [j message -to $room -type groupchat -id aw1 { j body -body "with you" }]
        mls_until {[llength [mls_written application]]}
        list [llength [mls_written commit]] [dict get [$::_client mls status -jid $room] members]
    } -result {0 3}

test mls-a-member's-welcome-that-does-not-join-says-hello-at-once {a welcome from a member, made for this device, that does not join (its key package gone: another welcome used it) makes the device say hello at once, so the next speaker adds it anew} \
    -constraints mls {*}$mls_env -body {
        mls_up [list peer $acc/laptop]
        set peer [mls_peer [mls_other $acc 777]]
        set kp [lindex [mls_own_kps] 0]
        mls create $peer $room
        lassign [mls add $peer $room $kp] c w
        mls merge $peer $room
        mls_welcome $w $acc/laptop
        # Used up before the welcome is taken.
        mls forget_key_package [$::_client mls Device] [lindex [mls key_package_ref $kp] 0]
        mls_settle
        list [dict get [$::_client mls status -jid $room] ready] [llength [mls_written hello]]
    } -result {0 1}

test mls-a-device-that-missed-a-commit-says-rejoin {a commit of an epoch past the next one (the one between was lost) cannot be applied: the device says rejoin, once} \
    -constraints mls {*}$mls_env -body {
        mls_up [list peer $acc/laptop]
        set pa [mls_peer [mls_other $acc 777]]
        set pb [mls_peer [mls_other $acc 888]]
        set pc [mls_peer [mls_other $acc 999]]
        mls_started [list $pa]
        # The peer commits twice; the first never reaches this device.
        lassign [mls add $pa $room [lindex [mls key_package $pb] 0]] lost
        mls merge $pa $room
        lassign [mls add $pa $room [lindex [mls key_package $pc] 0]] next
        mls merge $pa $room
        $::_client mls decryptForwarded [mls_node commit $next]
        $::_client mls decryptForwarded [mls_node application [mls_text $pa "can you read this"]]
        set rejoin [mls_written rejoin]
        list [llength $rejoin] [expr {[xsearch [lindex $rejoin 0] mls -get @device] == [$::_client omemo device_id]}]
    } -result {1 1}

test mls-two-devices-enabling-at-once-end-in-one-group {two devices make the room's group at once; the room relays the other's commit first: this device drops its group, says hello, joins by the other's welcome, and both read each other} \
    -constraints mls {*}$mls_env -body {
        mls_up [list peer $acc/laptop]
        set pa [mls_peer [mls_other $acc 777]]
        $::_client mls Publish
        set kp [lindex [mls_published] 2]
        mls_offer [list $pa]
        $::_client mls enable -jid $room
        mls_until {[llength [mls_written commit]]}
        # The peer made its own group and added this device.
        mls create $pa $room
        lassign [mls add $pa $room $kp] theirs welcome
        mls merge $pa $room
        $::_client mls decryptForwarded [mls_node commit $theirs]
        set dropped [list [dict get [$::_client mls status -jid $room] ready] [llength [mls_written hello]]]
        # Our own commit, relayed second, is no longer ours to apply.
        mls_relay [lindex [mls_written commit] 0]
        $::_client mls decryptForwarded [j message -from $acc/laptop -type chat {
            j mls -ns $NS_MLS -type welcome -room $room -body [binary encode base64 $welcome]
        }]
        mls_until {[dict get [$::_client mls status -jid $room] ready]}
        $::_client write [j message -to $room -type groupchat -id c1 { j body -body "one group" }]
        set sent [lindex [mls_written application] end]
        set got [$::_client mls decryptForwarded [mls_node application [mls_text $pa "both read"]]]
        list $dropped [dict get [$::_client mls status -jid $room] members] \
            [xsearch [mls_opened $pa $sent] content body -get body] [xsearch $got body -get body]
    } -result {{0 1} 2 {one group} {both read}}

test mls-a-commit-pending-over-a-restart-still-counts-and-its-welcome-goes {a commit written just before a restart is still ours when the room hands it back: it is applied and the welcome it owes goes to the member it added, who joins by it} \
    -constraints mls {*}$mls_env -body {
        mls_up [list peer $acc/laptop]
        set pa [mls_peer [mls_other $acc 777]]
        mls_offer [list $pa]
        $::_client mls enable -jid $room
        mls_until {[llength [mls_written commit]]}
        set stored [dict getdef [dict getdef [$::_client mls Stored rooms] $room {}] pending ""]
        $::_client mls Reload
        set kept [expr {$stored ne "" && [dict get [$::_client mls Room $room] pending] eq $stored}]
        mls_relay [lindex [mls_written commit] end]
        mls_settle
        set welcome [lindex [mls_written welcome] end]
        mls join $pa [mls_bytes $welcome] $::room
        set got [$::_client mls decryptForwarded [mls_node application [mls_text $pa "after the restart"]]]
        list $kept [dict get [$::_client mls status -jid $room] epoch] [llength [mls_written welcome]] \
            [xsearch $welcome -get @to] [xsearch $got body -get body] [dict get [$::_client mls Room $room] pending]
    } -result [list 1 1 1 $acc {after the restart} {}]

test mls-a-commit-the-room-never-hands-back-is-sent-again-then-made-again {a commit of ours the room does not hand back (lost with the stream) is written again, the same bytes, after each wait; past the last it is dropped and its change made again as a new commit} \
    -constraints mls {*}$mls_env -body {
        set ::tacky_mls::RESEND_MS {20 20}
        mls_up [list peer $acc/laptop]
        set pa [mls_peer [mls_other $acc 777]]
        mls_offer [list $pa]
        $::_client mls enable -jid $room
        mls_until {[llength [mls_written commit]] == 3}
        set bytes [lmap c [mls_written commit] { mls_bytes $c }]
        mls_until {[llength [mls_written commit]] == 4}
        set again [mls_bytes [lindex [mls_written commit] 3]]
        mls_relay [lindex [mls_written commit] 3]
        mls_settle
        list [llength [lsort -unique $bytes]] [expr {$again ne [lindex $bytes 0]}] \
            [dict get [$::_client mls status -jid $room] epoch] [llength [mls_written welcome]] \
            [dict get [$::_client mls Room $room] pending]
    } -result {1 1 1 1 {}}

test mls-a-commit-that-does-not-apply-keeps-ours-pending {a commit for the epoch this device's pending one was made in that does not apply (no commit of this group's: an occupant's garbage) drops nothing: ours comes back from the room and counts, and nobody is asked to be added again} \
    -constraints mls {*}$mls_env -body {
        mls_up [list peer $acc/laptop mallory mallory@example.com/x]
        set pa [mls_peer [mls_other $acc 777]]
        set pb [mls_peer [mls_other $acc 888]]
        mls_started [list $pa]
        mls_offer [list $pa $pb]
        $::_client mls Sync $room 1
        mls_until {[llength [mls_written commit]] == 2}
        lassign [mls new ""] mal
        lappend ::mls_peers $mal
        mls create $mal $room
        lassign [mls commit $mal $room 0] u
        mls merge $mal $room
        lassign [mls commit $mal $room 0] garbage
        $::_client mls decryptForwarded [mls_node commit $garbage mallory]
        set kept [expr {[dict get [$::_client mls Room $room] pending] ne ""}]
        mls_relay [lindex [mls_written commit] 1]
        mls join $pb [mls_bytes [lindex [mls_written welcome] end]] $::room
        set sent [mls_text $pb "in at epoch 2"]
        set got [$::_client mls decryptForwarded [mls_node application $sent]]
        list $kept [dict get [$::_client mls status -jid $room] epoch] [dict get [$::_client mls status -jid $room] members] \
            [llength [mls_written rejoin]] [xsearch $got body -get body]
    } -result {1 2 3 0 {in at epoch 2}}

test mls-a-commit-that-does-not-apply-while-making-the-group-keeps-it {while this device's first commit of the room's group is pending, a first-epoch commit it cannot apply (another device's group, or an occupant's garbage) neither drops the group nor ends the enable: the first commit is dropped, the device says hello and holds what is sent; with no welcome in time the first commit goes again, and what waited goes sealed} \
    -constraints mls {*}$mls_env -body {
        mls_up [list peer $acc/laptop mallory mallory@example.com/x]
        set pa [mls_peer [mls_other $acc 777]]
        mls_offer [list $pa]
        $::_client mls enable -jid $room
        mls_until {[llength [mls_written commit]]}
        lassign [mls new ""] mal
        lappend ::mls_peers $mal
        mls create $mal $room
        lassign [mls commit $mal $room 0] garbage
        $::_client mls decryptForwarded [mls_node commit $garbage mallory]
        set st [$::_client mls status -jid $room]
        set during [list [dict get $st on] [dict get $st ready] [$::_client mls Has $room] [llength [mls_written hello]]]
        $::_client write [j message -to $room -type groupchat -id g1 { j body -body "waited" }]
        set waiting [llength [mls_written application]]
        # Our first commit, relayed back, was dropped: not applied.
        mls_relay [lindex [mls_written commit] 0]
        set still [list [dict get [$::_client mls status -jid $room] ready] [llength [mls_written welcome]]]
        # No welcome came.
        $::_client mls Uncontested $room
        mls_until {[llength [mls_written commit]] == 2}
        mls_relay [lindex [mls_written commit] 1]
        mls join $pa [mls_bytes [lindex [mls_written welcome] end]] $::room
        mls_until {[llength [mls_written application]]}
        set sent [lindex [mls_written application] end]
        list $during $waiting $still [$::_client mls status -jid $room] [xsearch $sent -get @id] \
            [xsearch [mls_opened $pa $sent] content body -get body]
    } -result {{1 0 1 1} 0 {0 0} {on 1 ready 1 members 2 people 1 epoch 1 strangers 0 full 0} g1 waited}

# ---- history before this device ---------------------------------------------

test mls-a-message-from-before-this-device-joined-is-not-for-us {a sealed message of an epoch before this device joined is counted as one it cannot read (not_for_us, for the history relay); one of a room this device is in no group for keeps the sender's line marked unreadable} \
    -constraints mls {*}$mls_env -body {
        mls_up [list peer $acc/laptop]
        set pa [mls_peer [mls_other $acc 777]]
        set pb [mls_peer [mls_other $acc 888]]
        mls create $pa $room
        lassign [mls add $pa $room [lindex [mls key_package $pb] 0]] c1
        mls merge $pa $room
        set early [mls_node application [mls_text $pa "before you"]]
        set none [$::_client mls decryptForwarded $early 1700000000000000]
        $::_client mls Publish
        lassign [mls add $pa $room [lindex [mls_published] 2]] c2 welcome
        mls merge $pa $room
        $::_client mls decryptForwarded [j message -from $acc/laptop -type chat {
            j mls -ns $NS_MLS -type welcome -room $room -body [binary encode base64 $welcome]
        }]
        mls_until {[dict get [$::_client mls status -jid $room] ready]}
        set before [$::_client mls decryptForwarded $early 1700000000000000]
        list [dict get $none unreadable] [dict get $before omemo_unreadable] [dict exists $before mls_decrypted] \
            [llength [xsearch $before mls -ns $NS_MLS]]
    } -result [list unreadable:$NS_MLS not_for_us 1 0]

# ---- before the welcome (interop #39 section 8) -------------------------------

set mls_fallback "This message is encrypted with MLS, which this app cannot read."

# The room's rows of the chat as the host sees them: {body why ...} for
# each, why the row's `unreadable` (not_for_us), or its `encryption` when
# that says unreadable:NS (the sender's line), else ""; sealed
# placeholders left out.
proc mls_rows {} {
    set out {}
    foreach m [dict get [$::_client message messagestore get latest $::room?join] messages] {
        set why [dict getdef $m unreadable ""]
        if {$why eq "sealed"} continue
        if {$why eq "" && [string match unreadable:* [dict getdef $m encryption ""]]} {
            set why [dict get $m encryption]
        }
        lappend out [dict getdef [dict getdef $m content {}] body ""] $why
    }
    return $out
}

# The room vouches for occupant ids (ours, and $nick's as $full), and its
# disco#info says members-only, non-anonymous, with occupant ids: how the
# archive's message is given to its sender.
proc mls_vouching {occupants} {
    $::_client conn feed [j presence -from $::room/me -to $::acc/phone {
        j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-me
        j x -ns http://jabber.org/protocol/muc#user {
            j item -role participant -affiliation member -jid $::acc/phone
            j status -code 110
        }
    }]
    foreach {nick full} $occupants {
        $::_client conn feed [j presence -from $::room/$nick -to $::acc/phone {
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-$nick
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role participant -affiliation member -jid $full
            }
        }]
    }
    set q ""
    foreach st [$::_client conn get_written] {
        if {[dict get $st tag] eq "iq" && [xsearch $st -get @to] eq $::room
                && [xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""
                && [xsearch $st query -get @node] eq ""} { set q $st }
    }
    if {$q eq ""} { error "no disco#info asked of $::room" }
    $::_client conn feed [j iq -type result -from $::room -id [xsearch $q -get @id] {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category conference -type text
            foreach f {http://jabber.org/protocol/muc muc_membersonly muc_nonanonymous
                    urn:xmpp:occupant-id:0 urn:xmpp:sid:0 urn:xmpp:mam:2} { j feature -var $f }
        }
    }]
    update
}

# A page of the room's archive: each {nick type bytes} as a result, stamped
# a minute apart from 10:00.
proc mls_archive_page {entries} {
    set page {}
    set n 0
    foreach {nick type bytes} $entries {
        set node [j message -from $::room/$nick -type groupchat -id a$n {
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-$nick
            j mls -ns $::NS_MLS -type $type -body [binary encode base64 $bytes]
            j body -body "This message is encrypted with MLS, which this app cannot read."
        }]
        lappend page [j result -ns urn:xmpp:mam:2 -id arch-$n {
            j forwarded -ns urn:xmpp:forward:0 {
                j delay -ns urn:xmpp:delay -stamp [format 2026-11-24T10:%02d:00Z $n]
                j #as-is $node
            }
        }]
        incr n
    }
    return $page
}

test mls-what-the-room-relays-before-the-welcome-is-taken-is-read-once-it-is {a device a member's commit adds sees that commit, then the message the committer sent with the welcome (mls-0 §3.7), before it has taken the welcome -- the message before the welcome, or while the welcome is looked at (interop #39 section 8, mls-7's m2): it is kept, not shown meanwhile, and read with its text once the welcome is taken, once; a message of an epoch before the one the welcome brings is counted as one this device cannot read (not_for_us), not lost} \
    -constraints mls {*}$mls_env -body {
        mls_up [list peer $acc/laptop]
        set pa [mls_peer [mls_other $acc 777]]
        set pb [mls_peer [mls_other $acc 888]]
        mls create $pa $room
        lassign [mls add $pa $room [lindex [mls key_package $pb] 0]] c1
        mls merge $pa $room
        set old [mls_node application [mls_text $pa "before you came"]]
        lassign [mls add $pa $room [lindex [mls_own_kps] 0]] c2 w
        mls merge $pa $room
        set m1 [mls_node application [mls_text $pa "ahead of the welcome"]]
        set m2 [mls_node application [mls_text $pa "with the welcome"]]
        foreach v {old m1 m2} { dict set $v attrs to $acc/phone }
        # The commit that adds this device, as the room relays it.
        set commit [mls_node commit $c2]
        dict set commit attrs to $acc/phone
        $::_client conn feed $commit
        update
        # m1 (and one of the epoch before) ahead of the welcome, m2 while
        # it is looked at (the room's members asked, not answered yet):
        # none shown meanwhile.
        $::_client conn feed $old
        $::_client conn feed $m1
        update
        set before [mls_rows]
        $::_client conn feed [j message -from $acc/laptop -to $acc/phone -type chat -id w-[clock microseconds] {
            j mls -ns $NS_MLS -type welcome -room $room -body [binary encode base64 $w]
            j store -ns urn:xmpp:hints
        }]
        $::_client conn feed $m2
        set during [mls_rows]
        mls_settle
        mls_until {[dict get [$::_client mls status -jid $room] ready]}
        mls_settle
        # The room relays m2 again (a copy): not a second row.
        $::_client conn feed $m2
        mls_settle
        list $before $during [mls_rows] [dict get [$::_client mls status -jid $room] epoch]
    } -result [list {} {} [list $mls_fallback not_for_us {ahead of the welcome} {} {with the welcome} {}] 2]

test mls-what-the-archive-holds-before-a-late-welcome-is-read-once-it-is {a device added while it was away finds the commit that added it and the messages after it in the room's archive before it takes the welcome from its own (interop #39 section 8, mls-6 step 4): those messages are sealed placeholders meanwhile, no row the host sees, and read in place with their text and the archive's stamps once the welcome is taken; one of an epoch before the welcome's is counted in the chat's run of messages this device cannot read} \
    -constraints mls {*}$mls_env -body {
        mls_up
        mls_vouching [list peer $acc/laptop]
        set pa [mls_peer [mls_other $acc 777]]
        set pb [mls_peer [mls_other $acc 888]]
        mls create $pa $room
        lassign [mls add $pa $room [lindex [mls key_package $pb] 0]] c1
        mls merge $pa $room
        set old [mls_text $pa "s3, before you"]
        lassign [mls add $pa $room [lindex [mls_own_kps] 0]] c2 w
        mls merge $pa $room
        # The epoch-1 message after the commit in the room's order (sent
        # while the commit was on its way).
        set page [mls_archive_page [list peer commit $c2 peer application $old \
            peer application [mls_text $pa "s4"] peer application [mls_text $pa "m4a"]]]
        $::_client message CatchupPage [dict create complete 1 messages $page] $room?join
        update
        $::_client message CatchupSettled $room?join 0
        update
        set sealed0 [llength [$::_client message messagestore sealedRows $room?join]]
        set shown0 [mls_rows]
        # The welcome, from the account's archive.
        mls_welcome $w $acc/laptop
        mls_settle
        mls_until {[dict get [$::_client mls status -jid $room] ready]}
        mls_settle
        set rows [dict get [$::_client message messagestore get latest $room?join] messages]
        set stamps [lmap m $rows { if {[dict get $m encryption] ne "mls"} continue; dict get $m server_id }]
        list $sealed0 $shown0 [llength [$::_client message messagestore sealedRows $room?join]] [mls_rows] $stamps
    } -result [list 3 {} 0 [list {1 encrypted message cannot be read on this device} run s4 {} m4a {}] {arch-2 arch-3}]

test mls-what-comes-before-a-welcome-that-never-comes-is-unreadable-in-time {a message kept for a welcome that is not taken within PREWELCOME_MS is then the sender's line marked unreadable, not lost; past PREWELCOME_MAX kept at once the oldest goes so at once; a message with no commit or welcome of the room seen is unreadable at once, as before} \
    -constraints mls {*}$mls_env -body {
        set ::tacky_mls::PREWELCOME_MS 300
        set ::tacky_mls::PREWELCOME_MAX 2
        try {
            mls_up [list peer $acc/laptop]
            set pa [mls_peer [mls_other $acc 777]]
            set pb [mls_peer [mls_other $acc 888]]
            mls create $pa $room
            lassign [mls add $pa $room [lindex [mls key_package $pb] 0]] c1
            mls merge $pa $room
            set first [mls_node application [mls_text $pa "no commit seen"]]
            dict set first attrs to $acc/phone
            $::_client conn feed $first
            update
            set at_once [mls_rows]
            set commit [mls_node commit [lindex [mls commit $pa $room 0] 0]]
            mls merge $pa $room
            dict set commit attrs to $acc/phone
            $::_client conn feed $commit
            update
            foreach t {one two three} {
                set n [mls_node application [mls_text $pa $t]]
                dict set n attrs to $acc/phone
                $::_client conn feed $n
            }
            update
            set kept [mls_rows]
            mls_until {[llength [mls_rows]] == 8}
            set rows [mls_rows]
            # Nothing kept is left over.
            after 400
            mls_settle
            list $at_once $kept $rows [llength [mls_rows]]
        } finally {
            set ::tacky_mls::PREWELCOME_MS 60000
            set ::tacky_mls::PREWELCOME_MAX 256
        }
    } -result [list [list $mls_fallback unreadable:$NS_MLS] \
        [list $mls_fallback unreadable:$NS_MLS $mls_fallback unreadable:$NS_MLS] \
        [lrepeat 4 $mls_fallback unreadable:$NS_MLS] 8]

# ---- interop #39 of 2026-11-26 (mls-10, mls-11, section 10, section 11) ------

test mls-a-device-that-left-says-hello-and-is-added-back-at-once {a device our commit added that says leave, is taken out at the next speak and turns MLS on again within two minutes of that add says hello: the next speak adds it anew at once, its hello no longer taken for a welcome on the way (interop #39 mls-11: it was dropped, and the device made a group of its own)} \
    -constraints mls {*}$mls_env -body {
        mls_up [list peer $acc/laptop]
        set pa [mls_peer [mls_other $acc 777]]
        mls_started [list $pa]
        mls_relay [mls_marker leave 777]
        $::_client write [j message -to $room -type groupchat -id lv1 { j body -body "after the leave" }]
        mls_until {[llength [mls_written commit]] == 2}
        mls_relay [lindex [mls_written commit] end]
        mls_settle
        set out [dict get [$::_client mls status -jid $room] members]
        # On again: it drops the group it held and says hello.
        mls delete $pa $room
        mls_offer [list $pa]
        mls_relay [mls_marker hello 777]
        $::_client write [j message -to $room -type groupchat -id lv2 { j body -body "back again" }]
        mls_until {[llength [mls_written commit]] == 3}
        mls_relay [lindex [mls_written commit] end]
        mls_settle
        mls join $pa [mls_bytes [lindex [mls_written welcome] end]] $::room
        set sent [lindex [mls_written application] end]
        list $out [dict get [$::_client mls status -jid $room] members] \
            [xsearch [mls_opened $pa $sent] content body -get body]
    } -result {1 2 {back again}}

test mls-a-device-another-member-took-out-says-hello-and-is-added-back-at-once {a device our commit added that another member's commit takes out, and that says hello within two minutes of our add, is added anew at our next speak (interop #39 mls-11, the removal)} \
    -constraints mls {*}$mls_env -body {
        mls_up [list peer $acc/laptop tablet $acc/tablet]
        set pa [mls_peer [mls_other $acc 777]]
        set pb [mls_peer [mls_other $acc 888]]
        mls_started [list $pa $pb]
        lassign [mls remove $pb $room [lindex [mls identity $pa] 0]] out
        mls merge $pb $room
        $::_client mls decryptForwarded [mls_node commit $out tablet]
        set after [dict get [$::_client mls status -jid $room] members]
        mls delete $pa $room
        mls_offer [list $pa $pb]
        mls_relay [mls_marker hello 777]
        $::_client write [j message -to $room -type groupchat -id rm1 { j body -body "in again" }]
        mls_until {[llength [mls_written commit]] == 2}
        mls_relay [lindex [mls_written commit] end]
        mls_settle
        mls join $pa [mls_bytes [lindex [mls_written welcome] end]] $::room
        set sent [lindex [mls_written application] end]
        list $after [dict get [$::_client mls status -jid $room] members] \
            [xsearch [mls_opened $pa $sent] content body -get body]
    } -result {2 3 {in again}}

test mls-a-device-behind-keeps-what-comes-with-the-welcome-that-adds-it-anew {a device that holds the room's group but fell behind (a commit lost) says rejoin; the member's commit that adds it anew and the line it sends then, of the epoch the welcome brings, reach it before it took that welcome: the line is kept, not shown meanwhile, and read with its text once the welcome is taken, as a device with no group keeps it (interop #39 mls-11's fA, stored unreadable before)} \
    -constraints mls {*}$mls_env -body {
        mls_up [list peer $acc/laptop]
        set pa [mls_peer [mls_other $acc 777]]
        mls_started [list $pa]
        # A commit of the member's this device never gets.
        lassign [mls commit $pa $room 0] lost
        mls merge $pa $room
        # The member takes our old leaf out and adds us anew, and speaks.
        lassign [mls remove $pa $room [lindex [mls identity [$::_client mls Device]] 0]] c3
        mls merge $pa $room
        lassign [mls add $pa $room [lindex [mls_own_kps] 0]] c4 w
        mls merge $pa $room
        set line [mls_node application [mls_text $pa "with your welcome"]]
        dict set line attrs to $acc/phone
        foreach c [list $c3 $c4] {
            set n [mls_node commit $c]
            dict set n attrs to $acc/phone
            $::_client conn feed $n
        }
        $::_client conn feed $line
        update
        set before [list [mls_rows] [llength [mls_written rejoin]]]
        $::_client conn feed [j message -from $acc/laptop -to $acc/phone -type chat -id w-[clock microseconds] {
            j mls -ns $NS_MLS -type welcome -room $room -body [binary encode base64 $w]
            j store -ns urn:xmpp:hints
        }]
        mls_settle
        mls_until {[dict get [$::_client mls status -jid $room] epoch] == 4}
        mls_settle
        list $before [mls_rows]
    } -result {{{} 1} {{with your welcome} {}}}

test mls-a-pending-commit-goes-only-once-the-room-is-joined {a commit of ours is written to the room only once this client is in it: one made while the join is not answered yet, or kept over a restart before the join, goes at the room's self-presence, not before (the room bounces it, and the next copy would go 30 s later: interop #39 section 10's leftover)} \
    -constraints mls {*}$mls_env -body {
        ::drafts_h::up $::_client $::acc phone
        $::_client muc join -jid $::room -nick me
        update
        mls_occupant peer $acc/laptop
        set pa [mls_peer [mls_other $acc 777]]
        mls_offer [list $pa]
        $::_client mls enable -jid $room
        mls_until {[dict get [$::_client mls Room $room] pending] ne ""}
        set made [llength [mls_written commit]]
        $::_client mls Reload
        $::_client mls OnReady
        mls_settle
        set restarted [llength [mls_written commit]]
        $::_client conn feed [j presence -from $::room/me -to $::acc/phone {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role participant -affiliation member -jid $::acc/phone
                j status -code 110
            }
        }]
        mls_settle
        set joined [llength [mls_written commit]]
        mls_relay [lindex [mls_written commit] end]
        mls_settle
        list $made $restarted $joined [dict get [$::_client mls status -jid $room] epoch] [llength [mls_written welcome]]
    } -result {0 0 1 1 1}

test mls-a-hello-the-archive-hands-over-again-is-weighed-by-its-time {a hello a device our commit added said before its welcome, dropped then, read again from the room's archive three minutes later (a page of history read back) is still its welcome on the way: the next speak commits nothing; a rejoin from the archive older than a commit applied since is answered by it (interop #39 section 11: the app took its member out and added it again after the idle minutes)} \
    -constraints mls {*}$mls_env -body {
        mls_up
        mls_vouching [list peer $acc/laptop]
        set pa [mls_peer [mls_other $acc 777]]
        mls_offer [list $pa]
        $::_client mls enable -jid $room
        mls_until {[llength [mls_written commit]]}
        mls_relay [lindex [mls_written commit] end]
        set t0 [tacky::clock milliseconds]
        set hello [j message -from $::room/peer -type groupchat -id hl-[clock microseconds] {
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-peer
            j mls -ns $::NS_MLS -type hello -device 777
            j store -ns urn:xmpp:hints
        }]
        $::_client mls decryptForwarded $hello
        mls join $pa [mls_bytes [lindex [mls_written welcome] end]] $::room
        mls_clock_at [expr {$t0 + 180000}]
        $::_client mls decryptForwarded $hello [expr {($t0 + 150) * 1000}]
        set rejoin [j message -from $::room/peer -type groupchat -id rj-[clock microseconds] {
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-peer
            j mls -ns $::NS_MLS -type rejoin -device 777
            j store -ns urn:xmpp:hints
        }]
        $::_client mls decryptForwarded $rejoin [expr {($t0 - 5000) * 1000}]
        set r [$::_client mls Room $room]
        set marks [list [dict size [dict get $r hellos]] [dict size [dict get $r rejoins]]]
        $::_client write [j message -to $room -type groupchat -id hl2 { j body -body "after the idle minutes" }]
        mls_until {[llength [mls_written application]]}
        set sent [lindex [mls_written application] end]
        list $marks [llength [mls_written commit]] [xsearch [mls_opened $pa $sent] content body -get body]
    } -result {{0 0} 1 {after the idle minutes}}

# interop #39 section 14: the archive's copy is stamped on the server's
# clock, the add on this device's. With the device's clock five minutes
# off the server's (either way, the offset learnt by XEP-0202), the
# archive's copy of the hello said 137 ms after the commit, read at a
# catch-up minutes later, is still its welcome on the way.
foreach {tag skewMs} {behind 300000 ahead -300000} {
    test mls-a-hello-from-the-archive-is-weighed-on-our-clock-with-the-device-$tag \
        "the archive's copy of a hello a device our commit added said 137 ms after it, read minutes later with this device's clock five minutes $tag the server's (XEP-0202 offset known): its welcome on the way, the next speak commits nothing (interop #39 section 14)" \
        -constraints mls {*}$mls_env -body [string map [list @S@ $skewMs] {
            mls_up
            mls_vouching [list peer $acc/laptop]
            $::_client message OnServerTime [dict create offset_ms @S@]
            set pa [mls_peer [mls_other $acc 777]]
            mls_offer [list $pa]
            $::_client mls enable -jid $room
            mls_until {[llength [mls_written commit]]}
            mls_relay [lindex [mls_written commit] end]
            set t0 [tacky::clock milliseconds]
            set hello [j message -from $::room/peer -type groupchat -id hl-[clock microseconds] {
                j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-peer
                j mls -ns $::NS_MLS -type hello -device 777
                j store -ns urn:xmpp:hints
            }]
            $::_client mls decryptForwarded $hello
            mls join $pa [mls_bytes [lindex [mls_written welcome] end]] $::room
            mls_clock_at [expr {$t0 + 600000}]
            # The archive's stamp: when it was said, on the server's clock.
            $::_client mls decryptForwarded $hello [expr {($t0 + 137 + @S@) * 1000}]
            set r [$::_client mls Room $room]
            set marks [dict size [dict get $r hellos]]
            $::_client write [j message -to $room -type groupchat -id hs1 { j body -body "after the catch-up" }]
            catch {mls_until {[llength [mls_written application]]}}
            set sent [lindex [mls_written application] end]
            list [$::_client message VerdictOffset] $marks [llength [mls_written commit]] \
                [expr {$sent eq "" ? "" : [xsearch [mls_opened $pa $sent] content body -get body]}]
        }] -result [list [expr {$skewMs * 1000}] 0 1 {after the catch-up}]
}

test mls-a-hello-held-back-by-the-server-is-its-welcome-on-the-way {the first hello of a device our commit added, said before its welcome but reaching this device only after the idle minutes (a server's client state queue, a late resume), is still its welcome on the way: the next speak commits nothing; a second hello past two minutes is one whose welcome did not open, and counts (interop #39 section 11)} \
    -constraints mls {*}$mls_env -body {
        mls_up [list peer $acc/laptop]
        set pa [mls_peer [mls_other $acc 777]]
        mls_offer [list $pa]
        $::_client mls enable -jid $room
        mls_until {[llength [mls_written commit]]}
        mls_relay [lindex [mls_written commit] end]
        mls join $pa [mls_bytes [lindex [mls_written welcome] end]] $::room
        mls_clock_at [expr {[tacky::clock milliseconds] + 180000}]
        mls_relay [mls_marker hello 777]
        $::_client write [j message -to $room -type groupchat -id hb1 { j body -body "after the idle minutes" }]
        mls_until {[llength [mls_written application]]}
        set first [list [llength [mls_written commit]] [xsearch [mls_opened $pa [lindex [mls_written application] end]] content body -get body]]
        mls_clock_at [expr {[tacky::clock milliseconds] + 121000}]
        mls_offer [list $pa]
        mls_relay [mls_marker hello 777]
        $::_client write [j message -to $room -type groupchat -id hb2 { j body -body "again" }]
        mls_until {[llength [mls_written commit]] == 2}
        list $first [llength [mls_written commit]]
    } -result {{1 {after the idle minutes}} 2}

test mls-what-was-kept-for-a-welcome-is-kept-again-after-a-restart {a device with no group for the room that saw the commit adding it, restarted before its welcome: the room's archive hands the messages over again and they are kept for the welcome afresh (a sealed placeholder), not counted unread at once, and read once the welcome is taken (interop #39 section 10, "Held messages over a restart")} \
    -constraints mls {*}$mls_env -body {
        mls_up
        mls_vouching [list peer $acc/laptop]
        set pa [mls_peer [mls_other $acc 777]]
        mls create $pa $room
        lassign [mls add $pa $room [lindex [mls_own_kps] 0]] c1 w
        mls merge $pa $room
        mls_relay [j message -from $::room/peer -type groupchat -id c1 {
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-peer
            j mls -ns $::NS_MLS -type commit -body [binary encode base64 $c1]
        }] peer
        $::_client mls Reload
        set node [j message -from $::room/peer -type groupchat -id m1 {
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-peer
            j mls -ns $::NS_MLS -type application -body [binary encode base64 [mls_text $pa "kept again"]]
            j body -body "This message is encrypted with MLS, which this app cannot read."
        }]
        set ts [expr {[tacky::clock milliseconds] * 1000}]
        set kept [$::_client mls decryptForwarded $node $ts]
        mls_welcome $w $acc/laptop
        mls_settle
        mls_until {[dict get [$::_client mls status -jid $room] ready]}
        set read [$::_client mls decryptForwarded $node $ts]
        list [dict getdef $kept omemo_sealed ""] [dict exists $kept unreadable] [xsearch $read body -get body]
    } -result {mls_prewelcome 0 {kept again}}

# ---- key packages ------------------------------------------------------------

test mls-an-adder-takes-a-random-one-time-package-else-the-last-resort-one {of a device's items the adder picks a one-time one at random, and the last-resort one only when none is left} \
    -constraints mls {*}$mls_env -body {
        mls_up
        set pa [mls_peer [mls_other $acc 777]]
        set items [lmap i {1 2 3 4 5 6} { mls_item $pa }]
        set last [mls_item $pa 1]
        set picked {}
        for {set i 0} {$i < 40} {incr i} {
            dict set picked [$::_client mls Pick $acc 777 [concat $items [list $last]]] 1
        }
        set onlyLast [$::_client mls Pick $acc 777 [list $last]]
        list [expr {[dict size $picked] > 1}] [expr {[dict get $last kp] ni [dict keys $picked]}] \
            [expr {$onlyLast eq [dict get $last kp]}] [$::_client mls Pick $acc 778 $items]
    } -result {1 1 1 {}}

# ---- the enable gate ----------------------------------------------------------

test mls-enable-is-refused-for-a-room-that-is-not-private {enable is refused with not_private for a room that is not members-only and non-anonymous, and nothing is sent} \
    -constraints mls {*}$mls_env -body {
        mls_up
        set ::mls_private 0
        set e [list [catch {$::_client mls enable -jid $room} err] $err]
        list $e [llength [mls_written commit]] [dict get [$::_client mls status -jid $room] on]
    } -result {{1 not_private} 0 0}

test mls-enable-is-refused-before-the-omemo-identity {available is the build's answer (a host asks once, maybe before the OMEMO identity is there); without the identity to vouch for this device enable is refused not_available} \
    -constraints mls {*}$mls_env -body {
        list [$::_client mls available] [catch {$::_client mls enable -jid $room} err] $err
    } -result {1 1 not_available}

test mls-enable-is-refused-while-a-member-has-no-mls {enable is refused with members_without_mls naming each member none of whose devices published a key package, and with members_untrusted naming one whose devices OMEMO would not encrypt to: no room is split between MLS and the clear} \
    -constraints mls {*}$mls_env -body {
        mls_up
        set pb [mls_peer [mls_other $bob 501] $bob]
        set ::mls_roster [list $acc $bob carol@example.com]
        mls_offer [list $pb]
        set ::refused {}
        $::_client mls enable -jid $room -command [list apply {{r} { lappend ::refused ok }}] \
            -onerror [list apply {{e} { lappend ::refused $e }}]
        mls_until {[llength $::refused]}
        set first [lindex $::refused 0]
        set ::mls_roster [list $acc $bob]
        $::_client omemo trust -jid $bob -device 501 -state untrusted
        set ::refused {}
        $::_client mls enable -jid $room -command [list apply {{r} { lappend ::refused ok }}] \
            -onerror [list apply {{e} { lappend ::refused $e }}]
        mls_until {[llength $::refused]}
        list $first [lindex $::refused 0] [llength [mls_written commit]]
    } -result [list "members_without_mls\ncarol@example.com" "members_untrusted\n$bob" 0]

test mls-enable-is-refused-for-too-many-devices {enable is refused with too_many_devices when the devices to add would make the group larger than its cap} \
    -constraints mls {*}$mls_env -body {
        set ::tacky_mls::DEVICES_MAX 2
        mls_up
        set peers [lmap dev {701 702} { mls_peer [mls_other $acc $dev] }]
        mls_offer $peers
        set ::refused {}
        $::_client mls enable -jid $room -command [list apply {{r} { lappend ::refused ok }}] \
            -onerror [list apply {{e} { lappend ::refused $e }}]
        mls_until {[llength $::refused]}
        list $::refused [llength [mls_written commit]]
    } -result {too_many_devices 0}

# ---- the daily update ---------------------------------------------------------

test mls-the-daily-update-is-an-empty-commit-a-day-after-the-last {a device commits an empty commit (its leaf refreshed) once a day has passed since its last commit, at its minute of the day; not before} \
    -constraints mls {*}$mls_env -body {
        mls_up
        set pa [mls_peer [mls_other $acc 777]]
        set t0 [expr {1000 * 86400000}]
        mls_clock_at $t0
        mls_started [list $pa]
        mls_clock_at [expr {$t0 + 86400000 - 60000}]
        $::_client mls Tick
        mls_settle
        set early [llength [mls_written commit]]
        mls_clock_at [expr {$t0 + 2 * 86400000 - 1}]
        $::_client mls Tick
        mls_until {[llength [mls_written commit]] == 2}
        set update [lindex [mls_written commit] end]
        mls_relay $update
        lassign [mls process $pa [mls_bytes $update]] kind epoch
        list $early [llength [mls_written welcome]] $kind $epoch [dict get [$::_client mls status -jid $room] epoch]
    } -result {1 1 commit 2 2}

test mls-a-member-device-not-pinned-yet-is-fetched-first {a member device whose OMEMO key this device has not pinned when the members are looked up gets its bundle fetched first, and is then added: enable is not refused for want of a key it can fetch} \
    -constraints mls {*}$mls_env -body {
        mls_up
        set o [::drafts_h::other $bob 502]
        lassign [mls new ""] pb
        lappend ::mls_peers $pb
        set key [lindex [mls signature_key $pb] 0]
        set sig [[dict get $o h] sign [binary format a*ca*ca*ca* $NS_MLS 0 $bob 0 502 0 $key]]
        mls set_identity $pb "$bob/502/[binary encode base64 $sig]"
        set ::mls_dev($pb) [list $bob 502]
        set before [$::_client omemo Fingerprint $bob 502]
        set ::mls_roster [list $acc $bob]
        mls_offer [list $pb]
        set ::refused {}
        $::_client mls enable -jid $room -command [list apply {{r} { lappend ::refused ok }}] \
            -onerror [list apply {{e} { lappend ::refused $e }}]
        set end [expr {[clock milliseconds] + 10000}]
        while {![llength $::refused] && [clock milliseconds] < $end} { mls_settle }
        list $before $::refused [expr {[$::_client omemo Fingerprint $bob 502] ne ""}] [llength [mls_written commit]]
    } -result {{} ok 1 1}

test mls-a-room-mls-is-on-for-is-not-sealed-by-omemo-as-well {a send to a room MLS is on for is built in the clear for MLS to seal at the write, even where OMEMO is on for the room; before and after, OMEMO's choice stands} \
    -constraints mls {*}$mls_env -body {
        mls_up
        set peer [mls_peer [mls_other $acc 777]]
        # OMEMO says yes for every chat, as it does for a private room.
        mock_rename ::tacky_omemo IsEnabled IsEnabled.real
        mock_proc ::tacky_omemo IsEnabled args {return 1}
        try {
            set before [$::_client message OutgoingEncMode ${room}?join groupchat]
            mls_started [list $peer]
            set on [$::_client message OutgoingEncMode ${room}?join groupchat]
            set other [$::_client message OutgoingEncMode other@conference.example.com?join groupchat]
            $::_client mls disable -jid $room
            set after [$::_client message OutgoingEncMode ${room}?join groupchat]
        } finally {
            mock_rename ::tacky_omemo IsEnabled {}
            mock_rename ::tacky_omemo IsEnabled.real IsEnabled
        }
        list $before $on $other $after
    } -result {omemo {} omemo omemo}

test mls-key-packages-are-held-against-the-node-each-session {once a session the device reads its key-package node back: the live items the node lacks (a publish that failed, the node cleared) are published again, the same ids; an item of this device the node still holds though it was spent (its retract failed) is retracted again} \
    -constraints mls {*}$mls_env -body {
        mls_up [list peer $acc/laptop]
        set peer [mls_peer [mls_other $acc 777]]
        mls_settle
        set first [lsort [lmap {id last kp} [mls_published] { set id }]]
        # The node cleared; the next session.
        set ::mls_node_from [llength [$::_client conn get_written]]
        set n [llength [mls_published]]
        $::_client mls OnSession
        mls_settle
        set again [lsort [lmap {id last kp} [lrange [mls_published] $n end] { set id }]]
        # A welcome spends a one-time item; its retract is lost, the node keeps it.
        set kp [lindex [mls_published] 2]
        set usedId [lindex [mls_published] 0]
        mls create $peer $room
        lassign [mls add $peer $room $kp] c w
        mls merge $peer $room
        mls_welcome $w $acc/laptop
        mls_until {[dict get [$::_client mls status -jid $room] ready]}
        dict set ::mls_kps $acc [list [dict create id $usedId dev [$::_client omemo device_id] last 0 kp $kp]]
        $::_client mls OnSession
        mls_settle
        list [llength $first] [expr {$again eq $first}] [llength [lsearch -all [mls_retracted] $usedId]]
    } -result {11 1 2}

test mls-a-room-message-from-no-room-of-ours-is-not-acted-on {an MLS message that comes as a chat message from a user JID (no room this client knows), whatever type it claims, makes no room state and no hello: it is an unreadable row} \
    -constraints mls {*}$mls_env -body {
        mls_up
        set peer [mls_peer [mls_other $acc 777]]
        mls create $peer $room
        set bytes [mls_text $peer "hi"]
        $::_client conn clear
        set app [$::_client mls decryptForwarded [j message -from mallory@example.com/x -type chat {
            j mls -ns $::NS_MLS -type application -body [binary encode base64 $bytes]
        }]]
        set commit [$::_client mls decryptForwarded [j message -from mallory@example.com/x -type chat {
            j mls -ns $::NS_MLS -type commit -body [binary encode base64 $bytes]
        }]]
        mls_settle
        list [llength [mls_written hello]] [dict get $app unreadable] [dict get $commit unreadable]
    } -result {0 unreadable:https://ns.another.im/mls/0 unreadable:https://ns.another.im/mls/0}

test mls-a-wiped-device's-key-packages-are-retracted {omemo wiping a device of ours off every list (omemo:<Wiped>) retracts every key-package item of that device on the account's node, its kp-last by name and its one-time ones by their device id; another device's items stay} \
    -constraints mls {*}$mls_env -body {
        mls_up
        mls_settle
        dict set ::mls_kps $acc [list \
            [dict create id kp-00000000000000aa dev 555 last 0 kp x] \
            [dict create id kp-00000000000000bb dev 555 last 0 kp x] \
            [dict create id kp-last-555 dev 555 last 1 kp x] \
            [dict create id kp-00000000000000cc dev 556 last 0 kp x] \
            [dict create id kp-last-556 dev 556 last 1 kp x]]
        $::_client conn clear
        $::_client bus publish omemo:<Wiped> -devices {555 junk}
        mls_settle
        lsort [mls_retracted]
    } -result {kp-00000000000000aa kp-00000000000000bb kp-last-555}

test mls-key-package-items-are-read-from-the-node's-xml {the items a key-package node answers (payload XML text) are read one package each, with their device and last-resort mark; what is not such an item, or too large, is left out} \
    -constraints mls -body {
        set kp [binary encode base64 "not checked here"]
        set result [dict create items [list \
            [dict create id kp-0123456789abcdef payload "<device xmlns='https://ns.another.im/mls/0' id='77'><kp>$kp</kp><kp>$kp</kp></device>"] \
            [dict create id kp-last-77 payload "<device xmlns='https://ns.another.im/mls/0' id='77' last='1'><kp>$kp</kp></device>"] \
            [dict create id a payload "<device xmlns='urn:other' id='77'><kp>$kp</kp></device>"] \
            [dict create id b payload "<device xmlns='https://ns.another.im/mls/0' id='x7'><kp>$kp</kp></device>"] \
            [dict create id c payload "<device xmlns='https://ns.another.im/mls/0' id='77'><kp>!!</kp></device>"] \
            [dict create id d payload "not xml"] \
            [dict create id e payload "<device xmlns='https://ns.another.im/mls/0' id='77'><kp>[string repeat A 70000]</kp></device>"]]]
        lmap it [::tacky_mls::ItemsOf $result] { list [dict get $it id] [dict get $it dev] [dict get $it last] [dict get $it kp] }
    } -result {{kp-0123456789abcdef 77 0 {not checked here}} {kp-last-77 77 1 {not checked here}}}

test mls-a-welcome-on-the-stream-is-joined {a welcome that arrives as a chat message on the stream (live, or from offline storage) goes through the client's message path to the module, which joins by it; it makes no row} \
    -constraints mls {*}$mls_env -body {
        mls_up [list peer $acc/laptop]
        set peer [mls_peer [mls_other $acc 777]]
        $::_client mls Publish
        mls create $peer $room
        lassign [mls add $peer $room [lindex [mls_published] 2]] commit welcome
        mls merge $peer $room
        $::_client conn feed [j message -from $acc/laptop -to $acc/phone -type chat -id w-[clock microseconds] {
            j mls -ns $NS_MLS -type welcome -room $room -body [binary encode base64 $welcome]
            j store -ns urn:xmpp:hints
        }]
        mls_settle
        list [dict get [$::_client mls status -jid $room] ready] \
            [llength [dict get [$::_client message messagestore get latest $acc] messages]]
    } -result {1 0}

# ---- lane M0: stale hellos, a welcome's signer not fetched, forks ----------

test mls-a-hello-seen-before-the-welcome-is-not-acted-on-after-it {a hello a device saw while it held no group for the room (interop mls-5..8, the stale-hellos loop) is no reason to take that device's leaf out once a welcome put this device in the group: its next speak commits nothing, past two minutes too} \
    -constraints mls {*}$mls_env -body {
        mls_up [list peer $acc/laptop tablet $acc/tablet]
        set pa [mls_peer [mls_other $acc 777]]
        set pb [mls_peer [mls_other $acc 888]]
        set kps [mls_own_kps]
        mls_relay [mls_marker hello 888 tablet]
        mls create $pa $room
        lassign [mls add $pa $room [lindex $kps 0] [lindex [mls key_package $pb] 0]] c w
        mls merge $pa $room
        mls join $pb $w $room
        mls_welcome $w $acc/laptop
        mls_until {[dict get [$::_client mls status -jid $room] ready]}
        mls_clock_at [expr {[tacky::clock milliseconds] + 121000}]
        set ::mls_kps [dict create $acc [list [mls_item $pa] [mls_item $pb]]]
        $::_client write [j message -to $room -type groupchat -id sh1 { j body -body "no churn" }]
        mls_until {[llength [mls_written application]]}
        set sent [lindex [mls_written application] end]
        list [llength [mls_written commit]] [dict get [$::_client mls status -jid $room] members] \
            [xsearch [mls_opened $pb $sent] content body -get body]
    } -result {0 3 {no churn}}

test mls-a-hello-another-member's-commit-answered-is-not-acted-on-again {a member's new device says hello and another member's commit adds it before this device speaks: that hello is answered, and this device's next speak (past two minutes) does not take the new leaf out and add it again} \
    -constraints mls {*}$mls_env -body {
        mls_up [list peer $acc/laptop tablet $acc/tablet]
        set pa [mls_peer [mls_other $acc 777]]
        set pb [mls_peer [mls_other $acc 888]]
        mls_started [list $pa]
        mls_relay [mls_marker hello 888 tablet]
        lassign [mls add $pa $room [lindex [mls key_package $pb] 0]] c w
        mls merge $pa $room
        $::_client mls decryptForwarded [mls_node commit $c]
        mls join $pb $w $room
        mls_clock_at [expr {[tacky::clock milliseconds] + 121000}]
        set ::mls_kps [dict create $acc [list [mls_item $pa] [mls_item $pb]]]
        $::_client write [j message -to $room -type groupchat -id sh2 { j body -body "answered" }]
        mls_until {[llength [mls_written application]]}
        set sent [lindex [mls_written application] end]
        list [llength [mls_written commit]] [dict get [$::_client mls status -jid $room] members] \
            [xsearch [mls_opened $pb $sent] content body -get body]
    } -result {1 3 answered}

test mls-a-device-off-the-list-as-held-is-judged-on-the-list-read-again {a member's device another member's commit added, whose bundle this device fetched but whose JID's device list it last read before the device was on it (a member that is no contact sends no +notify), is not taken out at the next speak: the list is read again first, and the device stays; one the list read again does not name is taken out} \
    -constraints mls {*}$mls_env -body {
        mls_up [list peer $acc/laptop bee $bob/desk]
        set ::mls_roster [list $acc $bob]
        set o1 [mls_other $bob 501]
        set pa [mls_peer $o1 $bob]
        mls_started [list $pa]
        # bob's new device: on bob's list at the server, its bundle fetched
        # here, the list this device holds still the one without it.
        set o [::drafts_h::other $bob 502]
        catch {$::_client omemo FetchBundle $bob 502 legacy}
        mls_settle
        set pb [mls_peer $o $bob]
        set held [lsort [lmap d [$::_client omemo Devices $bob] { if {![dict get $d active]} continue; dict get $d device }]]
        lassign [mls add $pa $room [lindex [mls key_package $pb] 0]] c w
        mls merge $pa $room
        mls_relay [mls_node commit $c] bee
        mls join $pb $w $room
        mls_clock_at [expr {[tacky::clock milliseconds] + 61000}]
        set ::mls_kps [dict create $bob [list [mls_item $pa] [mls_item $pb]]]
        set commits [llength [mls_written commit]]
        $::_client write [j message -to $room -type groupchat -id dl1 { j body -body "still here" }]
        set end [expr {[clock milliseconds] + 10000}]
        while {![llength [mls_written application]] && [clock milliseconds] < $end} { mls_settle }
        set sent [lindex [mls_written application] end]
        set kept [list [expr {[llength [mls_written commit]] - $commits}] [dict get [$::_client mls status -jid $room] members] \
            [xsearch [mls_opened $pb $sent] content body -get body]]
        mls process $pa [mls_bytes $sent]
        # bob's list loses the device and this device reads it so; read
        # again before the next speak (past LIST_REREAD_MS), it still does
        # not name the device: taken out.
        ::drafts_srv put $bob [::xmpp::client::omemo::devicesNode legacy] current \
            [::xmpp::client::omemo::deviceListToNode legacy [list 501]]
        catch {$::_client omemo FetchDevicelist $bob legacy}
        mls_settle
        set ::tacky_mls::LIST_REREAD_MS 0
        mls_clock_at [expr {[tacky::clock milliseconds] + 122000}]
        $::_client write [j message -to $room -type groupchat -id dl2 { j body -body "gone now" }]
        set end [expr {[clock milliseconds] + 10000}]
        while {[llength [mls_written commit]] == $commits && [clock milliseconds] < $end} { mls_settle }
        set removal [lindex [mls_written commit] end]
        mls_relay $removal
        list $held {*}$kept [expr {[llength [mls_written commit]] - $commits}] [dict get [$::_client mls status -jid $room] members]
    } -result {501 0 3 {still here} 1 2}

test mls-a-welcome-whose-signer's-key-is-not-here-waits-for-it {a welcome made by a member device whose OMEMO key this device has not fetched is not refused for good: the key is fetched and the welcome taken then; meanwhile the wait after enable makes no group of its own} \
    -constraints mls {*}$mls_env -body {
        mls_up [list peer $acc/laptop tablet $acc/tablet]
        set pa [mls_peer [mls_other $acc 777]]
        set pu [mls_unpinned 555]
        # The room has a group; this device saw its traffic and waits after enable.
        set ::mls_kps [dict create $acc [list [mls_item $pa]]]
        $::_client mls Seen $room
        $::_client mls enable -jid $room
        mls_until {[llength [mls_written hello]] == 1}
        set fp0 [$::_client omemo Fingerprint $acc 555]
        set kps [mls_own_kps]
        mls create $pu $room
        lassign [mls add $pu $room [lindex $kps 0] [lindex [mls key_package $pa] 0]] c w
        mls merge $pu $room
        mls join $pa $w $room
        mls_welcome $w $acc/tablet
        # The wait ends before the key came: no group of this device's own.
        $::_client mls Unawaited $room
        set commits [llength [mls_written commit]]
        mls_settle
        mls_until {[dict get [$::_client mls status -jid $room] ready]}
        set got [$::_client mls decryptForwarded [mls_node application [mls_text $pa "in by the welcome"]]]
        list $fp0 $commits [llength [mls_written commit]] [dict get [$::_client mls status -jid $room] members] \
            [xsearch $got body -get body]
    } -result {{} 0 0 3 {in by the welcome}}

test mls-off-then-on-while-holding-the-group-says-hello-and-takes-the-welcome {a device that turned MLS off (said leave) and on again while it still held the group makes no group of its own and does not seal with the one it held (the others take its leaf out for the leave): it says hello and waits, and the member who adds it back hands it the room's group, which reads what it sends} \
    -constraints mls {*}$mls_env -body {
        mls_up [list peer $acc/laptop]
        set peer [mls_peer [mls_other $acc 777]]
        mls_started [list $peer]
        $::_client mls disable -jid $room
        $::_client mls enable -jid $room
        mls_until {[llength [mls_written hello]] == 1}
        mls_settle
        $::_client write [j message -to $room -type groupchat -id oo1 { j body -body "back on" }]
        mls_settle
        set waiting [list [llength [mls_written commit]] [llength [mls_written application]] \
            [dict get [$::_client mls status -jid $room] ready] [dict get [$::_client mls Room $room] awaiting]]
        set mine [$::_client omemo device_id]
        set old ""
        foreach {i identity key} [mls leaves $peer $room] {
            if {[string match "$acc/$mine/*" $identity]} { set old $i }
        }
        lassign [mls commit $peer $room 1 [lindex [mls_own_kps] 0] $old] c w
        mls merge $peer $room
        mls_welcome $w $acc/laptop
        mls_until {[llength [mls_written application]]}
        set sent [lindex [mls_written application] end]
        list $waiting [llength [mls_written commit]] [dict get [$::_client mls status -jid $room] epoch] \
            [xsearch [mls_opened $peer $sent] content body -get body]
    } -result {{1 0 0 1} 1 2 {back on}}

test mls-a-device-behind-after-a-restart-takes-a-new-member-device's-welcome {a device that missed commits while it was down (one added a member's new device) says rejoin after the restart; the new device, no leaf of the group it holds, takes its old leaf out and adds it anew: the welcome carries its group on (the group holds the leaves it had), so it is taken and the device reads the room again; a fresh group of that device's, which added the member's other device too, is still refused} \
    -constraints mls {*}$mls_env -body {
        mls_up [list peer $acc/laptop tablet $acc/tablet]
        set pa [mls_peer [mls_other $acc 777]]
        set pb [mls_peer [mls_other $acc 888]]
        set pd [mls_peer [mls_other $acc 666]]
        mls_started [list $pa]
        set kps [mls_own_kps]
        # While this device is down: the member adds its new device, which commits.
        lassign [mls add $pa $room [lindex [mls key_package $pb] 0]] c1 w1
        mls merge $pa $room
        mls join $pb $w1 $room
        mls process $pa [lindex [mls commit $pb $room 0] 0]
        mls merge $pb $room
        $::_client mls Reload
        $::_client mls decryptForwarded [mls_node application [mls_text $pb "while you were away"] tablet]
        set said [llength [mls_written rejoin]]
        # A fresh group of another device of the member's, at a later epoch,
        # that added the member's device of our group too (a leaf of ours,
        # but not where ours has it): refused.
        mls create $pd $room
        foreach i {1 2 3 4} { lassign [mls commit $pd $room 0] u; mls merge $pd $room }
        lassign [mls add $pd $room [lindex $kps 0] [lindex [mls key_package $pa] 0]] cx wx
        mls merge $pd $room
        mls_welcome $wx $acc/laptop
        mls_settle
        set kept [dict get [$::_client mls status -jid $room] epoch]
        # The new device takes the old leaf out and adds this one anew.
        set mine [$::_client omemo device_id]
        set old ""
        foreach {i identity key} [mls leaves $pb $room] {
            if {[string match "$acc/$mine/*" $identity]} { set old $i }
        }
        lassign [mls commit $pb $room 1 [lindex $kps 1] $old] c3 w3
        mls merge $pb $room
        mls process $pa $c3
        mls_welcome $w3 $acc/tablet
        mls_until {[dict get [$::_client mls status -jid $room] epoch] == 4}
        set got [$::_client mls decryptForwarded [mls_node application [mls_text $pb "back with us"] tablet]]
        list $said $kept [dict get [$::_client mls status -jid $room] members] [xsearch $got body -get body]
    } -result {1 1 3 {back with us}}

# ---- files -------------------------------------------------------------------
#
# A file sent to a room MLS seals is always uploaded encrypted (XEP-0454),
# file_never_plain whatever it says, and its share rides inside the MLS
# envelope as an OMEMO 2 chat's does: the aesgcm:// body, the XEP-0447 share
# with its XEP-0448 key and the thumbnail's bytes, no OOB; nothing of the
# url, the key or the picture beside the ciphertext. The row says mls.

set ::mf_thumb "data:image/png;base64,[binary encode base64 [binary decode hex 89504e470d0a1a0a0000000d49484452]]"
set ::mf_key [string repeat 0a 12][string repeat 1b 32]
set ::mf_url aesgcm://up.example/GET/pic.png#$::mf_key

# Our own last row of the room's encryption.
proc mf_own_enc {} {
    set rows [dict get [$::_client message messagestore get latest $::room?join] messages]
    dict get [lindex [lmap m $rows { if {![dict get $m is_outgoing]} continue; set m }] end] encryption
}

proc mf_file {name} {
    set dir [file join /tmp mls_files_[pid]]
    file mkdir $dir
    set f [open $dir/$name w]; puts -nonewline $f data; close $f
    return $dir/$name
}

# The file module's uploads recorded instead of made; each finished by
# calling its -command.
proc mf_stub {} {
    set ::mf_uploads {}
    mock_rename ::tacky_file upload upload.real
    mock_proc ::tacky_file upload {args} { lappend ::mf_uploads $args }
}
proc mf_unstub {} {
    mock_rename ::tacky_file upload {}
    mock_rename ::tacky_file upload.real upload
}

# MLS on for the room with the peer device $peer in it, file_never_plain
# off: what decides is MLS alone.
proc mf_room {} {
    mls_up [list peer $::acc/laptop]
    set peer [mls_peer [mls_other $::acc 777]]
    mls_started [list $peer]
    tacky setting set -key file_never_plain -value 0
    return $peer
}

# What a written stanza shows of a file beside its ciphertext: whether its
# text names the url, the key or the upload host anywhere, and its OOB,
# share and thumbnail counts.
proc mf_clear {stanza} {
    set xml [::tacky::core::xml::write $stanza]
    list [expr {[string first aesgcm $xml] >= 0 || [string first $::mf_key $xml] >= 0
            || [string first up.example $xml] >= 0}] \
        [llength [xsearch $stanza x -ns jabber:x:oob]] \
        [llength [xsearch $stanza file-sharing -ns urn:xmpp:sfs:0]] \
        [llength [xsearch $stanza data -ns urn:xmpp:bob]]
}

# What the envelope of $stanza holds for $peer, as
# {body-is-url oob share-with-key key-is-ours thumbnail sfs-fallback}.
proc mf_inside {peer stanza} {
    set c [xsearch [mls_opened $peer $stanza] content -get node]
    set enc [lindex [xsearch $c file-sharing sources encrypted -ns urn:xmpp:esfs:0] 0]
    list [expr {[xsearch $c body -get body] eq $::mf_url}] \
        [llength [xsearch $c x -ns jabber:x:oob]] \
        [expr {$enc ne ""}] \
        [expr {$enc ne "" && [binary encode hex [binary decode base64 [xsearch $enc key -get body]]]
            eq [string repeat 1b 32]}] \
        [llength [xsearch $c data -ns urn:xmpp:bob]] \
        [llength [lmap f [xsearch $c fallback -ns urn:xmpp:fallback:0] {
            if {[xsearch $f -get @for] ne "urn:xmpp:sfs:0"} continue; set f }]]
}

test mls-a-file-goes-up-encrypted-its-key-only-inside {a file sent to a room MLS seals goes up encrypted with file_never_plain off, and out sealed: nothing of its url, key, share or thumbnail beside the ciphertext; inside, the aesgcm:// body, the XEP-0447 share with its XEP-0448 key, the thumbnail's bytes and the sfs fallback, no OOB; the row says mls from the start} \
    -constraints mls {*}$mls_env -body {
        set peer [mf_room]
        set path [mf_file pic.png]
        mf_stub
        try {
            set ts [tacky message send_file -acc $acc -chat $room?join -path $path \
                -thumb $::mf_thumb -thumb-width 4 -thumb-height 4]
            set first [dict get [$::_client message messagestore rowAt $room?join $ts] encryption]
            set up [lindex $::mf_uploads 0]
            {*}[dict get $up -command] $::mf_url
            update
        } finally {
            mf_unstub
            tacky setting set -key file_never_plain -value ""
            file delete -force [file dirname $path]
        }
        set app [lindex [mls_written application] end]
        set row [lindex [dict get [$::_client message messagestore get latest $room?join] messages] end]
        list [dict get $up -encrypt] [dict get $up -peer] $first [mf_clear $app] [mf_inside $peer $app] \
            [dict get $row encryption] [dict get [lindex [dict get $row content attachments] 0] url]
    } \
    -result [list 1 {} mls {0 0 0 0} {1 0 1 1 1 1} mls $::mf_url]

test mls-upload-encrypt-says-yes-in-a-room-mls-seals {upload_encrypt and upload_slot answer encrypt 1 for a room MLS seals with file_never_plain off (a host that uploads itself encrypts), and 0 there once MLS is off} \
    -constraints mls {*}$mls_env -body {
        mf_room
        try {
            set on [tacky message upload_encrypt -acc $acc -chat $room?join]
            set ::mf_slot ""
            mock_rename ::tacky_file slot slot.real
            mock_proc ::tacky_file slot {args} { {*}[dict get $args -command] [dict create put https://up.example/put get https://up.example/get headers {}] }
            try {
                $::_client message upload_slot -chat $room?join -name pic.png -size 4 -mime image/png \
                    -command {apply {{slot} { set ::mf_slot $slot }}}
            } finally {
                mock_rename ::tacky_file slot {}
                mock_rename ::tacky_file slot.real slot
            }
            $::_client mls disable -jid $room
            set off [tacky message upload_encrypt -acc $acc -chat $room?join]
        } finally {
            tacky setting set -key file_never_plain -value ""
        }
        list $on [dict get $::mf_slot encrypt] $off
    } -result {1 1 0}

test mls-a-file-from-a-member-opens-as-an-omemo-one {a member's sealed file (the aesgcm:// body, the XEP-0447 share with its XEP-0448 key, the thumbnail's bytes) is stored as a file of the room, encryption mls, its url the aesgcm:// one with the key, its name and thumbnail kept} \
    -constraints mls {*}$mls_env -body {
        mls_up [list peer $acc/laptop]
        set peer [mls_peer [mls_other $acc 777]]
        mls_started [list $peer]
        set share [dict create url $::mf_url name pic.png mime image/png size 4 type image \
            thumb $::mf_thumb thumb_width 4 thumb_height 4]
        set nodes [list [j body -ns jabber:client -body $::mf_url] \
            {*}[$::_client message EncryptedShareNodes $share] \
            [j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:sfs:0 { j body }]]
        set node [mls_node application [mls_sealed $peer $nodes]]
        dict set node attrs to $acc/phone
        $::_client conn feed $node
        update
        set m [lindex [dict get [$::_client message messagestore get latest $room?join] messages] end]
        set att [lindex [dict get $m content attachments] 0]
        list [dict get $m encryption] [dict get $att url] [dict get $att name] \
            [expr {[dict getdef $att thumb ""] ne ""}]
    } -result [list mls $::mf_url pic.png 1]

test mls-an-album-goes-file-by-file-each-encrypted-and-sealed {an album to a room MLS seals, file_never_plain off, goes one sealed message per file, each uploaded encrypted with its key inside} \
    -constraints mls {*}$mls_env -body {
        set peer [mf_room]
        set p1 [mf_file a.png]
        set p2 [mf_file b.png]
        mf_stub
        try {
            tacky message send_album -acc $acc -chat $room?join \
                -files [list [dict create path $p1 thumb $::mf_thumb] [dict create path $p2]]
            foreach up $::mf_uploads { {*}[dict get $up -command] $::mf_url }
            update
        } finally {
            mf_unstub
            tacky setting set -key file_never_plain -value ""
            file delete -force [file dirname $p1]
        }
        set apps [lrange [mls_written application] end-1 end]
        list [lmap up $::mf_uploads { dict get $up -encrypt }] \
            [lmap a $apps { mf_clear $a }] [lmap a $apps { lrange [mf_inside $peer $a] 0 3 }]
    } \
    -result {{1 1} {{0 0 0 0} {0 0 0 0}} {{1 0 1 1} {1 0 1 1}}}

test mls-an-encrypted-file-forwarded-in-keeps-its-key-inside {an encrypted file forwarded into a room MLS seals is not uploaded again: its share goes with its key inside the MLS envelope, nothing of it beside the ciphertext, and the row says mls} \
    -constraints mls {*}$mls_env -body {
        set peer [mf_room]
        $::_client message messagestore store [list [dict create timestamp 2000000 \
            chat_jid alice@example.com from_jid alice@example.com/phone body $::mf_url \
            server_id "" own_id "" raw_xml "" encryption omemo \
            attachments [list [dict create url $::mf_url path "" type image name pic.png \
                size 4 mime image/png kind "" duration 0]]]]
        mf_stub
        try {
            tacky message forward -acc $acc -chat alice@example.com \
                -id [$::_client message messagestore idAt alice@example.com 2000000] -to $room?join
            update
        } finally {
            mf_unstub
            tacky setting set -key file_never_plain -value ""
        }
        set app [lindex [mls_written application] end]
        set c [xsearch [mls_opened $peer $app] content -get node]
        set row [lindex [dict get [$::_client message messagestore get latest $room?join] messages] end]
        list [llength $::mf_uploads] [mf_clear $app] \
            [llength [xsearch $c file-sharing sources encrypted -ns urn:xmpp:esfs:0]] \
            [llength [xsearch $c x -ns jabber:x:oob]] [llength [xsearch $c forwarded -ns urn:xmpp:forward:0]] \
            [dict get $row encryption]
    } -result {0 {0 0 0 0} 1 0 1 mls}

test mls-a-held-file-that-goes-in-the-clear-loses-its-thumbnail {a file whose message waited for the room's group, MLS turned off before the group was there, goes in the clear as a file in a chat without encryption does: its aesgcm:// body and OOB, no share, hash or thumbnail beside them; its row loses the mls stamp} \
    -constraints mls {*}$mls_env -body {
        mls_up
        set peer [mls_peer [mls_other $acc 777]]
        mls_offer [list $peer]
        $::_client mls enable -jid $room
        mls_until {[llength [mls_written commit]]}
        set path [mf_file pic.png]
        mf_stub
        try {
            tacky message send_file -acc $acc -chat $room?join -path $path \
                -thumb $::mf_thumb -thumb-width 4 -thumb-height 4
            set up [lindex $::mf_uploads 0]
            {*}[dict get $up -command] $::mf_url
            update
        } finally {
            mf_unstub
            file delete -force [file dirname $path]
        }
        set held [list [dict get $up -encrypt] [mf_own_enc] [llength [mls_written application]]]
        $::_client mls disable -jid $room
        update
        set w [lindex [lmap x [$::_client conn get_written] {
            if {[xsearch $x -get @type] ne "groupchat" || [xsearch $x body -get body] ne $::mf_url} continue
            set x }] end]
        list $held [expr {$w ne ""}] [llength [xsearch $w mls -ns $NS_MLS]] \
            [xsearch $w x -ns jabber:x:oob url -get body] \
            [llength [xsearch $w file-sharing -ns urn:xmpp:sfs:0]] [llength [xsearch $w data -ns urn:xmpp:bob]] \
            [mf_own_enc]
    } -result [list {1 mls 0} 1 0 $::mf_url 0 0 {}]

# ---- a refused or partial affiliation list ---------------------------------

# The muc#admin list requests this client wrote to the room: {affiliation id ...}.
proc list_asks {} {
    set out {}
    foreach w [$::_client conn get_written] {
        if {[dict get $w tag] ne "iq" || [xsearch $w -get @to] ne $::room} continue
        set a [xsearch $w query -ns http://jabber.org/protocol/muc#admin item -get @affiliation]
        if {$a ne ""} { lappend out $a [xsearch $w -get @id] }
    }
    return $out
}

# The room answers the affiliation lists: $answers is {affiliation JIDS|error ...}.
proc answer_lists {answers} {
    foreach {affil id} [list_asks] {
        if {![dict exists $answers $affil]} continue
        set a [dict get $answers $affil]
        if {$a eq "error"} {
            $::_client conn feed [j iq -type error -id $id -from $::room -to $::acc/phone {
                j error -type auth { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }]
        } else {
            $::_client conn feed [j iq -type result -id $id -from $::room -to $::acc/phone {
                j query -ns http://jabber.org/protocol/muc#admin {
                    foreach m $a { j item -affiliation $affil -jid $m }
                }
            }]
        }
    }
    update
}

proc real_roster {} { lassign $::real_roster a b; oo::define tacky_mls method Roster -export $a $b }
proc mock_roster {} { lassign $::mock_roster a b; oo::define tacky_mls method Roster -export $a $b }

# A speak that reads the affiliation lists while one or all of them
# fail must not take members out of the group for it.
foreach {rcase ranswers} {
    one-list-refused {owner {user@example.com} admin {} member error}
    all-lists-refused {owner error admin error member error}
    control-all-lists-answer {owner {user@example.com} admin {} member {bob@example.com}}
} {
    test mls-a-refused-affiliation-list-removes-nobody-$rcase "the next speak reads the room's owner, admin and member lists; when ($rcase) does not answer, the members missing from what did are not removed from the group: no commit, bob's device still in it" \
        -constraints mls {*}$mls_env -body [string map [list @ANSWERS@ [list $ranswers]] {
            mls_up [list bob $bob/pc]
            set pb [mls_peer [mls_other $bob 501] $bob]
            set ::mls_roster [list $acc $bob]
            mls_started [list $pb]
            set before [lsort -unique [lmap m [$::_client mls members -jid $room] { dict get $m jid }]]
            real_roster
            try {
            mls_clock_at [expr {[tacky::clock milliseconds] + 120000}]
            $::_client write [j message -to $room -type groupchat -id s1 { j body -body "still all of us" }]
            mls_until {[llength [list_asks]] == 6}
            # bob is a member: the member list (refused here) names him.
            answer_lists @ANSWERS@
            mls_settle
            set commits [llength [mls_written commit]]
            if {$commits > 1} { mls_relay [lindex [mls_written commit] end] }
            set after [lsort -unique [lmap m [$::_client mls members -jid $room] { dict get $m jid }]]
            } finally { mock_roster }
            list $before $commits $after
        }] -result [list [lsort [list $acc $bob]] 1 [lsort [list $acc $bob]]]
}

test mls-a-held-message-that-does-not-seal-is-failed {a message of ours that waited for the room's group and then does not seal (the group's encrypt refuses it) is not sent and its row says failed, reason encrypt, with a <Status> that says so} \
    -constraints mls {*}$mls_env -body {
        mls_up
        set peer [mls_peer [mls_other $acc 777]]
        mls_offer [list $peer]
        set ::mls_statuses {}
        tacky listen message <Status> [list apply {{ev} {
            lappend ::mls_statuses [list [dict getdef $ev -server_status ""] [dict getdef $ev -fail_reason ""]]
        }}]
        $::_client mls enable -jid $room
        mls_until {[llength [mls_written commit]]}
        $::_client message send -chat $room?join -body "never sealed"
        update
        rename ::tacky::mls::call ::mls_real_call
        proc ::tacky::mls::call {verb args} {
            if {$verb eq "encrypt"} { error "no encryptor" }
            ::mls_real_call $verb {*}$args
        }
        try {
            mls_relay [lindex [mls_written commit] 0]
            update
        } finally {
            rename ::tacky::mls::call ""
            rename ::mls_real_call ::tacky::mls::call
        }
        set plain [lmap w [$::_client conn get_written] {
            if {[xsearch $w body -get body] ne "never sealed"} continue
            set w
        }]
        set rows [dict get [$::_client message messagestore get latest $::room?join] messages]
        set own [lindex [lsearch -all -inline -index 0 -exact [lmap m $rows { list [dict get $m is_outgoing] $m }] 1] end 1]
        set out [list [llength [mls_written application]] [llength $plain] \
            [dict get $own server_status] [dict getdef $own fail_reason ""] [lindex $::mls_statuses end]]
        unset ::mls_statuses
        set out
    } -result {0 0 failed encrypt {failed encrypt}}
