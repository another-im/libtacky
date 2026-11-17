# Tests for MLS in a group chat (mls.tcl, urn:tacky:mls:0, over tacky::mls):
# the group a device makes for a room and the members it adds, the welcome
# it joins by, what it seals on the way out and opens on the way in, two
# commits for one epoch, and who is taken for a member. The other devices
# are real MLS devices of this process (tacky::mls::call), each bound to an
# OMEMO identity of the harness (drafts_harness.tcl); who is in the room and
# what they published are the module's two seams, set here.
# protocols: mls
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::draftsharness

set acc user@example.com
set NS_MLS urn:tacky:mls:0
set room den@conference.example.com

testConstraint mls [expr {![catch {package require tacky::mls}]}]

snit::method tacky_mls Roster {room command} {
    after 0 [list {*}$command $::mls_roster]
}
snit::method tacky_mls Packages {jid command} {
    after 0 [list {*}$command [dict getdef $::mls_kps $jid {}]]
}

set mls_env [tacky_env -mock conn -account $acc -extra-setup {
    set ::mls_roster [list $::acc]
    set ::mls_kps {}
    set ::mls_events {}
    set ::mls_peers {}
    tacky listen mls <Status> [list apply {{ev} { lappend ::mls_events [dict remove $ev -acc] }}]
} -extra-cleanup {
    foreach d $::mls_peers { catch {tacky::mls::call free $d} }
    ::drafts_h::cleanup
    unset -nocomplain ::mls_events ::mls_roster ::mls_kps ::mls_peers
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

# An MLS device for the OMEMO device $o of this account, its credential
# signed by $signer's OMEMO identity ($o's own by default).
proc mls_peer {o {signer ""}} {
    if {$signer eq ""} { set signer $o }
    lassign [mls new ""] d
    lappend ::mls_peers $d
    set dev [dict get $o dev]
    # A member is known by its OMEMO key, which this client pins a moment
    # after its session is up: not before that.
    mls_until {[$::_client omemo Fingerprint $::acc $dev] ne ""}
    set key [lindex [mls signature_key $d] 0]
    set sig [[dict get $signer h] sign [binary format a*ca*ca*ca* $::NS_MLS 0 $::acc 0 $dev 0 $key]]
    mls set_identity $d "$::acc/$dev/[binary encode base64 $sig]"
    return $d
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
# the room relays it.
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

# What an application message of the room holds for $d: its envelope.
proc mls_opened {d stanza} {
    lassign [mls process $d [mls_bytes $stanza]] kind sender plain
    ::tacky::core::xml::parse [encoding convertfrom utf-8 $plain]
}

# This client turns MLS on for the room, with the peer devices $peers to
# add, and the room relays its commit: the welcome it then sent.
proc mls_started {peers} {
    dict set ::mls_kps $::acc [lmap d $peers { lindex [mls key_package $d] 0 }]
    $::_client mls enable -jid $::room
    mls_until {[llength [mls_written commit]]}
    mls_relay [lindex [mls_written commit] end]
    set welcome [lindex [mls_written welcome] end]
    foreach d $peers { mls join $d [mls_bytes $welcome] }
    return $welcome
}

test mls-room-is-made-and-its-members-added {turning MLS on makes the room's group and adds the members' devices that published a key package: a commit to the room, kept pending until the room hands it back, then a welcome to each member, which their device joins by} \
    -constraints mls {*}$mls_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc phone
        set peer [mls_peer $other]
        dict set ::mls_kps $acc [list [lindex [mls key_package $peer] 0]]
        set before [$::_client mls status -jid $room]
        $::_client mls enable -jid $room
        mls_until {[llength [mls_written commit]]}
        set commit [lindex [mls_written commit] 0]
        set pending [list [$::_client mls status -jid $room] [mls_written welcome]]
        set row [mls_relay $commit]
        set welcome [lindex [mls_written welcome] 0]
        set joined [mls join $peer [mls_bytes $welcome]]
        list [$::_client mls available] $before [xsearch $commit -get {@to @type}] $pending $row \
            [xsearch $welcome -get {@to @type}] [xsearch $welcome mls -get @room] $joined \
            [$::_client mls status -jid $room] [llength [mls members $peer $room]] \
            [dict get [lindex $::mls_events end] -members]
    } -result [list 1 {on 0 ready 0 members 0 epoch 0} [list $room groupchat] \
        {{on 1 ready 1 members 1 epoch 0} {}} {} [list $acc chat] $room $room \
        {on 1 ready 1 members 2 epoch 1} 4 2]

test mls-seals-what-goes-to-the-room {a message to a room MLS is on for goes out as ciphertext beside a line saying so, its body nowhere in the stanza; the member's device opens the message it held, body and reply and all. A message to another room, and one with nothing to seal, go as they are} \
    -constraints mls {*}$mls_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc phone
        set peer [mls_peer $other]
        mls_started [list $peer]
        $::_client write [j message -to $room -type groupchat -id m1 {
            j body -body "the plan is on the table"
            j reply -ns urn:xmpp:reply:0 -id earlier
            j origin-id -ns urn:xmpp:sid:0 -id m1
        }]
        $::_client write [j message -to other@conference.example.com -type groupchat -id m2 { j body -body "in the clear" }]
        $::_client write [j message -to $room -type groupchat -id m3 {
            j active -ns http://jabber.org/protocol/chatstates
        }]
        set sent [lindex [mls_written application] 0]
        set envelope [mls_opened $peer $sent]
        set wire [::tacky::core::xml::write $sent]
        set plain [lmap w [$::_client conn get_written] {
            if {[dict get $w tag] ne "message" || [xsearch $w -get @id] ni {m2 m3}} continue
            list [xsearch $w -get @id] [llength [xsearch $w mls -ns $NS_MLS]]
        }]
        list [llength [mls_written application]] [xsearch $sent -get {@to @type @id}] \
            [string match "*plan is on the table*" $wire] [xsearch $sent origin-id -get @id] \
            [xsearch $sent encryption -get @namespace] [string match "*encrypted with MLS*" [xsearch $sent body -get body]] \
            [dict get $envelope tag] [xsearch $envelope body -get body] [xsearch $envelope reply -get @id] \
            [llength [xsearch $envelope origin-id]] $plain
    } -result [list 1 [list $room groupchat m1] 0 m1 $NS_MLS 1 envelope "the plan is on the table" earlier 0 {{m2 0} {m3 0}}]

test mls-opens-what-comes-from-the-room {a member's sealed message is opened into the message it held, the line for other clients gone; one this device cannot open stays as it came} \
    -constraints mls {*}$mls_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc phone
        set peer [mls_peer $other]
        mls_started [list $peer]
        set text [::tacky::core::xml::write [j envelope -ns $NS_MLS {
            j body -ns jabber:client -body "heard you"
            j replace -ns urn:xmpp:message-correct:0 -id m0
        }]]
        set node [mls_node application [lindex [mls encrypt $peer $room [encoding convertto utf-8 $text]] 0]]
        set got [$::_client mls decryptForwarded $node]
        set garbage [$::_client mls decryptForwarded [mls_node application "not an mls message"]]
        set clear [j message -from $room/peer -type groupchat { j body -body "plain" }]
        list [xsearch $got body -get body] [xsearch $got replace -get @id] [llength [xsearch $got mls -ns $NS_MLS]] \
            [xsearch $got -get @from] [string match "*encrypted with MLS*" [xsearch $garbage body -get body]] \
            [expr {[$::_client mls decryptForwarded $clear] eq $clear}]
    } -result [list "heard you" m0 0 $room/peer 1 1]

test mls-holds-what-is-sent-before-the-group-is-there {a message sent while the room's group is being made waits, and goes out sealed once the room handed the commit back} \
    -constraints mls {*}$mls_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc phone
        set peer [mls_peer $other]
        dict set ::mls_kps $acc [list [lindex [mls key_package $peer] 0]]
        $::_client mls enable -jid $room
        mls_until {[llength [mls_written commit]]}
        $::_client write [j message -to $room -type groupchat -id early { j body -body "too soon" }]
        set held [list [llength [mls_written application]] \
            [llength [lsearch -all -inline [lmap w [$::_client conn get_written] { xsearch $w -get @id }] early]]]
        mls_relay [lindex [mls_written commit] 0]
        mls join $peer [mls_bytes [lindex [mls_written welcome] 0]]
        set sent [lindex [mls_written application] 0]
        list $held [xsearch $sent -get @id] [xsearch [mls_opened $peer $sent] body -get body]
    } -result {{0 0} early {too soon}}

test mls-joins-by-a-welcome {a device added by another member's commit joins by the welcome sent to its account, with the key package it published, and reads the room from then on; a welcome for a room it already shares a group in is not taken} \
    -constraints mls {*}$mls_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc phone
        set peer [mls_peer $other]
        # The other device's OMEMO key is pinned a moment after the session
        # is up; a member is known by it.
        mls_until {[$::_client omemo Fingerprint $acc 777] ne ""}
        $::_client mls Publish
        # What this client published for whoever adds it.
        set kp ""
        foreach w [$::_client conn get_written] {
            set k [lindex [xsearch $w pubsub publish item device kp -get body] 0]
            if {$k ne ""} { set kp [binary decode base64 $k] }
        }
        mls create $peer $room
        lassign [mls add $peer $room $kp] commit welcome
        mls merge $peer $room
        set node [j message -from $acc/laptop -type chat {
            j mls -ns $NS_MLS -type welcome -room $room -body [binary encode base64 $welcome]
        }]
        set row [$::_client mls decryptForwarded $node]
        set text [::tacky::core::xml::write [j envelope -ns $NS_MLS { j body -ns jabber:client -body "welcome in" }]]
        set got [$::_client mls decryptForwarded [mls_node application [lindex [mls encrypt $peer $room [encoding convertto utf-8 $text]] 0]]]
        list [expr {$kp ne ""}] $row [$::_client mls status -jid $room] [xsearch $got body -get body]
    } -result {1 {} {on 0 ready 1 members 2 epoch 1} {welcome in}}

test mls-of-two-commits-the-room's-first-counts {another device's commit for the epoch this one's was made in, relayed first, is applied; this device drops its own and makes its change again on the new epoch} \
    -constraints mls {*}$mls_env -body {
        set a [::drafts_h::other $acc 777]
        set b [::drafts_h::other $acc 888]
        set c [::drafts_h::other $acc 999]
        ::drafts_h::up $::_client $acc phone
        set pa [mls_peer $a]
        set pb [mls_peer $b]
        set pc [mls_peer $c]
        mls_started [list $pa]
        # Both add a device at epoch 1: this client adds B, the peer adds C.
        dict set ::mls_kps $acc [list [lindex [mls key_package $pb] 0]]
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
        mls join $pb [mls_bytes [lindex [mls_written welcome] end]]
        list $after [$::_client mls status -jid $room] [llength [mls members $pb $room]] \
            [lindex [mls epoch $pa $room] 0]
    } -result {{on 1 ready 1 members 3 epoch 2} {on 1 ready 1 members 4 epoch 3} 8 3}

test mls-takes-only-a-device-its-omemo-identity-vouches-for {a key package whose credential another device signed is not added, and a message from a member whose credential does not check is not shown} \
    -constraints mls {*}$mls_env -body {
        set a [::drafts_h::other $acc 777]
        set b [::drafts_h::other $acc 888]
        ::drafts_h::up $::_client $acc phone
        # Says it is device 777, signed by device 888.
        set forged [mls_peer $a $b]
        dict set ::mls_kps $acc [list [lindex [mls key_package $forged] 0]]
        $::_client mls enable -jid $room
        after 100
        update
        set added [list [llength [mls_written commit]] [$::_client mls status -jid $room]]
        # A group that device made, with this one in it: its messages are not shown.
        set kp ""
        foreach w [$::_client conn get_written] {
            set k [lindex [xsearch $w pubsub publish item device kp -get body] 0]
            if {$k ne ""} { set kp [binary decode base64 $k] }
        }
        $::_client mls disable -jid $room
        set other den2@conference.example.com
        mls create $forged $other
        lassign [mls add $forged $other $kp] commit welcome
        mls merge $forged $other
        $::_client mls decryptForwarded [j message -from $acc/laptop -type chat {
            j mls -ns $NS_MLS -type welcome -room $other -body [binary encode base64 $welcome]
        }]
        set text [::tacky::core::xml::write [j envelope -ns $NS_MLS { j body -ns jabber:client -body "trust me" }]]
        set got [$::_client mls decryptForwarded [j message -from $other/x -type groupchat {
            j mls -ns $NS_MLS -type application -body [binary encode base64 [lindex [mls encrypt $forged $other [encoding convertto utf-8 $text]] 0]]
            j body -body "This message is encrypted with MLS, which this app cannot read."
        }]]
        list $added [string match "*trust me*" [::tacky::core::xml::write $got]] \
            [string match "*encrypted with MLS*" [xsearch $got body -get body]]
    } -result {{0 {on 1 ready 1 members 1 epoch 0}} 0 1}

test mls-off-sends-as-before {turned off, a message to the room goes in the clear again, and what waited for the group goes with it; the group is kept and still opens what others seal} \
    -constraints mls {*}$mls_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc phone
        set peer [mls_peer $other]
        mls_started [list $peer]
        $::_client mls disable -jid $room
        $::_client write [j message -to $room -type groupchat -id p1 { j body -body "back in the clear" }]
        set w [lindex [lmap x [$::_client conn get_written] { if {[xsearch $x -get @id] ne "p1"} continue; set x }] 0]
        set text [::tacky::core::xml::write [j envelope -ns $NS_MLS { j body -ns jabber:client -body "still sealed" }]]
        set got [$::_client mls decryptForwarded [mls_node application [lindex [mls encrypt $peer $room [encoding convertto utf-8 $text]] 0]]]
        list [xsearch $w body -get body] [llength [xsearch $w mls -ns $NS_MLS]] [xsearch $got body -get body] \
            [$::_client mls status -jid $room]
    } -result {{back in the clear} 0 {still sealed} {on 0 ready 1 members 2 epoch 1}}

test mls-through-the-message-path {a sealed message the room relays goes through the client's own message path and is stored as the message it held; the commit beside it makes no row} \
    -constraints mls {*}$mls_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc phone
        set peer [mls_peer $other]
        $::_client muc join -jid $room -nick me
        $::_client conn feed [j presence -from $room/me -to $acc/phone {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role participant -affiliation member
                j status -code 110
            }
        }]
        update
        dict set ::mls_kps $acc [list [lindex [mls key_package $peer] 0]]
        $::_client mls enable -jid $room
        mls_until {[llength [mls_written commit]]}
        # The room relays the commit, as a stanza on the stream.
        set commit [lindex [mls_written commit] 0]
        dict set commit attrs from $room/me
        dict set commit attrs to $acc/phone
        $::_client conn feed $commit
        update
        mls_until {[llength [mls_written welcome]]}
        mls join $peer [mls_bytes [lindex [mls_written welcome] 0]]
        set text [::tacky::core::xml::write [j envelope -ns $NS_MLS { j body -ns jabber:client -body "through the front door" }]]
        set node [mls_node application [lindex [mls encrypt $peer $room [encoding convertto utf-8 $text]] 0]]
        dict set node attrs to $acc/phone
        $::_client conn feed $node
        update
        set bodies {}
        foreach chat [list $room "$room?join"] {
            foreach m [$::_client message messagestore rows $chat] { lappend bodies [dict get $m body] }
        }
        list [$::_client mls status -jid $room] $bodies
    } -result {{on 1 ready 1 members 2 epoch 1} {{through the front door}}}
