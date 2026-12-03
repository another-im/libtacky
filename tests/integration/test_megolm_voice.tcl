# A MUX voice channel in Megolm mode on a real server, a real MUX service
# and its real LiveKit (mux-voice-0 §9.2, docs/protocol/megolm-0.md §9):
# a MatrixRTC session whose frame keys go over real Olm between real
# megolm/0 devices, nothing stubbed. The chain is test_mux_voice.tcl's
# (tests/servers/with_<server>.sh tests/servers/omemo-bot/with_bot.sh
# tests/servers/with_mux.sh integration/test_megolm_voice.tcl, MUX_SRC a
# mux checkout with the channel mode, MUX_VOICE=builtin), and the webrtc
# backend's test tone is every microphone, so the cases check sound
# through the frame cryptor. Five rig accounts: mgv1 owns a room with the
# Megolm voice channel `lounge`, mgv2 and mgv3 are members who join its
# call, mgv4's device is blocked by the three, and mgv5 joins from a full
# JID that is no published device of its user (its node closed to the
# others just before it joins).
#
#   build        the client has the livekit route and a media backend
#   room         a voice channel made with requires megolm/0: e2ee megolm
#   two          (a) mgv1 and mgv2 in the call: keys ready, mode megolm,
#                <State> e2ee megolm, each one's row the other's device;
#                each decodes the other's encrypted tone
#   newcomer     (b) mgv3 joins after the first key's grace: everyone hears
#                everyone; mgv3 holds one key of each sender, the newest,
#                none of the earlier ones
#   held         (g) mgv3's key, which comes to the other two before the
#                occupancy names mgv3 to them, is held and taken there
#   authenticated (d) mgv1's call is authenticated once it verified the
#                other two's devices (matrix trust), not before; mgv2's not
#   unpublished  (e) mgv5's full JID is no published device: rows say state
#                none, no key either way, not heard
#   chat         (chat-in-voice) the three in the call and mgv4 outside it
#                write and read the channel's chat, a Megolm timeline at the
#                channel's JID; a plain body is refused
#   blocked      (e) mgv4's device, blocked by the three, joins: no key to
#                it, none of its taken, not heard; rows say
#                trust blocked
#   leave        (c) mgv3 leaves: mgv1 and mgv2 rotate, the new index goes
#                to the other alone, none to mgv3, and they hear each other
#   rejoin       (f) LiveKit asks mgv1 for a full rejoin: a new token from a
#                new <join/>, a fresh key at mgv2, the sound back
#   resume       (f) mgv1's signal socket cut: resumed, the sound kept
#
# Needs MUX_E2E=1, MUX_MEGOLM=1 (the service has the channel mode) and
# MUX_LIVEKIT_API/_KEY/_SECRET (with_mux.sh); skipped otherwise.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::testhelpers::megolm
package require tacky::driver
package require tacky::xmpp::client
package require tacky::http

namespace eval ::test::megolm_voice {
    variable D [expr {[info exists ::env(XMPP_COMPONENT_DOMAIN)] ? $::env(XMPP_COMPONENT_DOMAIN) : "mux.example.local"}]
    variable TIMEOUT 30000
    variable A mgv1@example.local
    variable B mgv2@example.local
    variable C mgv3@example.local
    variable X mgv4@example.local
    variable U mgv5@example.local
    variable ROOM mgvr@$D
    variable VC mgvr.lounge@$D
    variable NODE https://ns.another.im/mux/voice/0#participants
    variable LK_API [expr {[info exists ::env(MUX_LIVEKIT_API)] ? $::env(MUX_LIVEKIT_API) : ""}]
    variable Seq 0
    variable Up 0
    variable Tap {}
    variable Taps
    array set Taps {}
    variable Events
    array set Events {}
    variable Listen {}
    variable Oid
    array set Oid {}
    # Every call key held for a sender not yet resolved: {acc mxid device}.
    variable Held {}

    testConstraint megolmVoiceRig [expr {[info exists ::env(MUX_E2E)] && $::env(MUX_E2E) eq "1"
        && [info exists ::env(MUX_MEGOLM)] && $::env(MUX_MEGOLM) eq "1" && $LK_API ne ""}]
    testConstraint livekitClient [expr {![catch {package require tacky::livekit}]}]
    testConstraint toneAudio [expr {[info exists ::env(TACKY_MEDIA_WEBRTC_TONE_AUDIO)]
        && $::env(TACKY_MEDIA_WEBRTC_TONE_AUDIO) > 0}]

    proc settle {ms} {
        set v [namespace current]::_settle[incr [namespace current]::Seq]
        set $v 0
        after $ms [list set $v 1]
        vwait $v
        unset $v
    }
    proc attr {node name} { dict getdef $node attrs $name "" }
    proc kids {node tag} {
        if {$node eq "" || ![dict exists $node children]} { return {} }
        lmap c [dict get $node children] { expr {[dict get $c tag] eq $tag ? $c : [continue]} }
    }
    proc kid {node tag} { lindex [kids $node $tag] 0 }
    proc c {acc} { tacky client $acc }

    # `MODULE ARGS` (an asynchronous verb) as ACC: its answer, or "ERROR: words".
    proc call {acc module args} {
        variable TIMEOUT
        set r [::mg::call [c $acc] $module {*}$args]
        if {[lindex $r 0] ne "ok"} { return "ERROR: [lrange $r 1 end]" }
        return [lindex $r 1]
    }
    proc callOk {acc module args} {
        set r [call $acc $module {*}$args]
        if {[string match "ERROR: *" $r]} { error "$module [lindex $args 0]: $r" }
        return $r
    }

    proc tapOn {acc} {
        variable Taps
        set Taps($acc) {}
        set t [tacky debugtap on -acc $acc]
        set l [tacky listen debugtap <Stanza> [list apply {{acc ev} {
            if {[dict get $ev -dir] ne "in"} return
            lappend ::test::megolm_voice::Taps($acc) [dict get $ev -stanza]
        }} $acc]]
        lappend ::test::megolm_voice::Tap [list $t $l]
    }
    # The occupancy events ACC's session read from channel CH:
    # {item ID PARTICIPANT} and {retract ID}.
    proc occupancy {acc ch} {
        variable Taps
        variable NODE
        set out {}
        foreach s $Taps($acc) {
            if {[dict get $s tag] ne "message"} continue
            if {[jid bare [attr $s from]] ne $ch} continue
            set items [kid [kid $s event] items]
            if {$items eq "" || [attr $items node] ne $NODE} continue
            foreach i [kids $items item] { lappend out [list item [attr $i id] [kid $i participant]] }
            foreach r [kids $items retract] { lappend out [list retract [attr $r id]] }
        }
        return $out
    }
    proc waitRetract {acc ch id {ms 15000}} {
        set end [expr {[clock milliseconds] + $ms}]
        while 1 {
            set last ""
            foreach e [occupancy $acc $ch] { if {[lindex $e 1] eq $id} { set last [lindex $e 0] } }
            if {$last eq "retract" || [clock milliseconds] > $end} { return [expr {$last eq "retract"}] }
            settle 100
        }
    }

    proc onEvent {acc ev argsL} {
        variable Events
        lappend Events($acc) [list $ev $argsL]
    }
    proc mark {acc} {
        variable Events
        llength $Events($acc)
    }
    proc waitEvent {acc ch ev {match {apply {{a} { return 1 }}}} {ms 20000} {from 0}} {
        variable Events
        set end [expr {[clock milliseconds] + $ms}]
        while 1 {
            set hit ""
            foreach e [lrange $Events($acc) $from end] {
                lassign $e name a
                if {$name ne $ev} continue
                if {[dict getdef $a -jid ""] ne $ch && [dict getdef $a -chat ""] ne $ch} continue
                if {[{*}$match $a]} { set hit $a }
            }
            if {$hit ne "" || [clock milliseconds] > $end} { return $hit }
            settle 100
        }
    }
    # ACC's groupcall get of CH, dashed, waited for until {*}MATCH holds; "" at the deadline.
    proc waitGet {acc ch match {ms 20000}} {
        set end [expr {[clock milliseconds] + $ms}]
        while 1 {
            set out ""
            if {![catch {lindex [tacky groupcall get -acc $acc -jid $ch] 0} st] && $st ne ""} {
                set d {}
                dict for {k v} $st { dict set d -$k $v }
                if {[{*}$match $d]} { set out $d }
            }
            if {$out ne "" || [clock milliseconds] > $end} { return $out }
            settle 200
        }
    }
    proc anyGet {acc ch} { waitGet $acc $ch {apply {{a} { return 1 }}} 2000 }
    proc callIds {st} {
        set ids [lmap p [dict getdef $st -participants {}] { dict getdef $p occupant_id "" }]
        if {[dict getdef $st -phase ""] eq "live"} { lappend ids [dict getdef [dict getdef $st -voice {}] occupant_id ""] }
        lsort $ids
    }
    proc nIn {n} { list apply {{n a} { expr {[llength [::test::megolm_voice::callIds $a]] == $n} }} $n }
    proc live {} { return {apply {{a} { expr {[dict getdef $a -phase ""] eq "live"} }}} }
    proc ready {} {
        return {apply {{a} { expr {[dict getdef [dict getdef $a -keys {}] state ""] eq "ready"} }}}
    }
    # ACC's keys.megolm row of occupant OID in CH, "" for none.
    proc keyRow {acc ch oid} {
        foreach r [dict getdef [dict getdef [anyGet $acc $ch] -keys {}] megolm {}] {
            if {[dict get $r occupant_id] eq $oid} { return $r }
        }
        return ""
    }
    proc waitRow {acc ch oid match {ms 20000}} {
        set end [expr {[clock milliseconds] + $ms}]
        while 1 {
            set r [keyRow $acc $ch $oid]
            if {($r ne "" && [{*}$match $r]) || [clock milliseconds] > $end} { return $r }
            settle 200
        }
    }

    # -- what a session holds (the call's own state, read, never set) -------

    proc sess {acc ch key} { [c $acc] muxvoice SG $ch $key }
    # The indexes of our own keys ACC made in CH.
    proc ownIdx {acc ch} { lsort -integer [dict keys [sess $acc $ch keys]] }
    proc newest {acc ch} { lindex [ownIdx $acc $ch] end }
    # The indexes ACC holds of occupant OID's keys in CH.
    proc peerIdx {acc ch oid} { lsort -integer [dict keys [dict getdef [sess $acc $ch peer_keys] $oid {}]] }
    # The index of ours ACC last sent to occupant OID in CH, "" for none.
    proc sentIdx {acc ch oid} {
        set v [dict getdef [sess $acc $ch sent_to] $oid {}]
        expr {$v eq "" ? "" : [lindex $v 1]}
    }
    # ACC's frame E2EE status of each participant in CH (identity -> state).
    proc frames {acc ch} {
        if {[catch {::tacky::media::e2ee::status [[c $acc] muxvoice E2eeId $ch]} s]} { return {} }
        return $s
    }
    # The keys of occupant OID that ACC holds in CH and that are not in OLD (key bytes).
    proc freshKeys {acc ch oid old} {
        lmap x [dict values [dict getdef [sess $acc $ch peer_keys] $oid {}]] { expr {$x in $old ? [continue] : $x} }
    }

    # -- what a subscriber decodes --------------------------------------------

    proc heard {acc ch} {
        set pc [[c $acc] muxvoice Pc $ch sub]
        if {$pc eq "" || [catch {::tacky::media::rtc::stats $::tacky::media::native::B $pc} st]} { return {-1 -1} }
        list [dict getdef $st rtpPacketsReceived -1] [dict getdef $st audioLevelReceived -1]
    }
    # Over 2 s, per account of ACCS in CH: {packets loudest-level}.
    proc hearing {ch accs} {
        set p0 {}
        set lv {}
        foreach a $accs {
            lassign [heard $a $ch] p l
            dict set p0 $a $p
            dict set lv $a $l
        }
        for {set i 0} {$i < 10} {incr i} {
            settle 200
            foreach a $accs {
                lassign [heard $a $ch] p l
                if {$l > [dict get $lv $a]} { dict set lv $a $l }
                dict set last $a $p
            }
        }
        set out {}
        foreach a $accs { dict set out $a [list [expr {[dict get $last $a] - [dict get $p0 $a]}] [dict get $lv $a]] }
        return $out
    }
    # Who decodes TALKER alone: everyone in IN muted but TALKER for a while,
    # then each of LISTENERS's {packets loudest-level}; the mutes put back
    # (everyone in IN unmuted).
    proc solo {ch talker in listeners} {
        foreach a $in { tacky groupcall set_mute -acc $a -jid $ch -enabled [expr {$a ne $talker}] }
        settle 3000
        set h [hearing $ch $listeners]
        foreach a $in { tacky groupcall set_mute -acc $a -jid $ch -enabled 0 }
        return $h
    }
    proc silent {h acc} {
        lassign [dict get $h $acc] p l
        expr {$l <= 0.01}
    }
    proc hears {h acc {min 40}} {
        lassign [dict get $h $acc] p l
        expr {$p > $min && $l > 0.01}
    }

    # -- accounts --------------------------------------------------------------

    # Bare JID ACC's megolm/0 node closed to everyone but its owner by a raw
    # session (pubsub#owner configure, access model whitelist): its device
    # still reads its own item there and goes on as published, while every
    # other reader finds no device (megolm-0 §1.2: its full JID is no
    # published device of its user). Taking the item off instead does not
    # hold: the device reads its node again and puts it back.
    proc unpublish {acc} {
        set r [::mg::raw $acc unpub-[clock microseconds]]
        set st [::mg::rawIq $r set "" [j pubsub -ns $::mg::OWNER {
            j configure -node $::mg::NS {
                j x -ns jabber:x:data -type submit {
                    j field -var FORM_TYPE -type hidden { j value -body http://jabber.org/protocol/pubsub#node_config }
                    j field -var pubsub#access_model { j value -body whitelist }
                }
            }
        }]]
        ::mg::rawClose $r
        ::mg::errorOf $st
    }
    proc reopen {acc} {
        set r [::mg::raw $acc reopen-[clock microseconds]]
        ::mg::rawIq $r set "" [j pubsub -ns $::mg::OWNER {
            j configure -node $::mg::NS {
                j x -ns jabber:x:data -type submit {
                    j field -var FORM_TYPE -type hidden { j value -body http://jabber.org/protocol/pubsub#node_config }
                    j field -var pubsub#access_model { j value -body open }
                }
            }
        }]
        ::mg::rawClose $r
    }

    proc up {} {
        variable Up
        variable A
        variable B
        variable C
        variable X
        variable U
        variable Events
        variable Listen
        if {$Up} return
        set Up 1
        if {[info exists ::env(MUX_VOICE_DEBUG)]} { jlog configure -defaultlevel debug }
        set all [list $A $B $C $X $U]
        foreach a $all { ::mg::purge $a }
        server_tacky
        tacky setting set -key matrix_rtc_private_focus -value 1
        foreach a $all {
            ::mg::account $a
            set Events($a) {}
        }
        foreach a $all {
            tapOn $a
            foreach ev {<State> <Joined> <Left> <Warning> <Started> <StartFailed>} {
                lappend Listen [tacky listen groupcall $ev -acc $a \
                    [list apply {{acc ev a} { ::test::megolm_voice::onEvent $acc $ev $a }} $a $ev]]
            }
            # (g): every key held for a sender not resolved yet, as it comes.
            set v [lindex [[c $a] muxvoice info vars HeldKeys] 0]
            trace add variable $v write [list apply {{acc v args} {
                dict for {ch held} [set $v] {
                    foreach h $held {
                        set e [list $acc $ch [lindex $h 1] [lindex $h 2]]
                        if {$e ni $::test::megolm_voice::Held} { lappend ::test::megolm_voice::Held $e }
                    }
                }
            }} $a $v]
        }
    }

    set common {
        -constraints {withServer megolm megolmVoiceRig livekitClient realMedia}
        -setup { ::test::megolm_voice::up }
    }
    set sound {
        -constraints {withServer megolm megolmVoiceRig livekitClient realMedia toneAudio}
        -setup { ::test::megolm_voice::up }
    }

    test megolm-voice-build \
        {the client has the livekit route (its library lists the protocol) and a media backend that carries calls} \
        {*}$common -body {
            set lib [tacky library version]
            puts "    media backend [server_media_backend]"
            list [expr {"livekit" in [dict getdef $lib protocols {}]}] [expr {[::tacky::media backend] ne ""}]
        } -result {1 1}

    test megolm-voice-room \
        {mgv1 makes a room with a voice channel made with requires megolm/0; the others join the room; muxvoice channel reads livekit, megolm, nobody in it} \
        {*}$common -body {
            variable A
            variable B
            variable C
            variable X
            variable U
            variable D
            variable ROOM
            variable VC
            callOk $A mux create -service $D -slug mgvr -name {Megolm voice rig} -public 1 -join_model open
            callOk $A mux create_channel -room $ROOM -slug lounge -name Lounge -kind voice -requires [list $::mg::NS]
            foreach a [list $B $C $X $U] { callOk $a mux join -room $ROOM -nick [jid username $a] }
            set i [callOk $B muxvoice channel -jid $VC]
            # mgv2's mux knows the channel's mode once the room's list is read.
            catch {::mg::waitUntil {[[c $B] mux IsMegolmChannel $VC]} 15000}
            list [dict get $i transport] [dict get $i e2ee] [dict get $i participants] \
                [[c $B] mux IsMegolmChannel $VC]
        } -result {livekit megolm 0 1}

    test megolm-voice-two \
        {(a) mgv1 and mgv2 join: <State> e2ee megolm, keys mode megolm and ready, one row each naming the other's user and device (state ok, trust unverified, so not authenticated); with the tone as every microphone each decodes the other's encrypted sound, no frame missingKey or decryptionFailed} \
        {*}$sound -body {
            variable A
            variable B
            variable VC
            variable Oid
            foreach a [list $A $B] {
                set m [mark $a]
                tacky groupcall join -acc $a -jid $VC
                waitEvent $a $VC <Joined> {apply {{x} { return 1 }}} 20000 $m
                set st [waitGet $a $VC [live]]
                set Oid($a) [dict getdef [dict getdef $st -voice {}] occupant_id ""]
            }
            foreach a [list $A $B] { waitGet $a $VC [nIn 2] }
            set out {}
            foreach {a o} [list $A $B $B $A] {
                set st [waitGet $a $VC [list apply {{n r a} { expr {[{*}$n $a] && [{*}$r $a]} }} [nIn 2] [ready]] 30000]
                set k [dict getdef $st -keys {}]
                set rows [dict getdef $k megolm {}]
                set r [lindex $rows 0]
                if {$st eq ""} { puts "    $a never ready: [anyGet $a $VC]" }
                lappend out [dict getdef $st -e2ee ""] [dict getdef $k mode ""] [dict getdef $k state ""] \
                    [llength $rows] [expr {[dict getdef $r occupant_id ""] eq $Oid($o)}] \
                    [expr {[dict getdef $r user_id ""] eq [::mg::userId $o]}] \
                    [expr {[dict getdef $r device_id ""] eq [::mg::ownDevice $o]}] \
                    [dict getdef $r state ""] [dict getdef $r trust ""] [dict getdef $k authenticated ""]
            }
            foreach a [list $A $B] { tacky groupcall set_mute -acc $a -jid $VC -enabled 0 }
            settle 4000
            set h [hearing $VC [list $A $B]]
            puts "    hearing: $h"
            set bad {}
            foreach a [list $A $B] {
                puts "    $a frames: [frames $a $VC]; own keys [ownIdx $a $VC]"
                dict for {id s} [frames $a $VC] { if {$s in {decryptionFailed missingKey}} { lappend bad "$a:$id:$s" } }
            }
            # Both name the channel's Megolm room of megolm-0 §5 (as a XEP-0045 room's).
            set rooms [lmap a [list $A $B] { dict get [set [lindex [[c $a] muxvoice info vars Calls] 0]] $VC room_id }]
            list {*}$out [hears $h $A 80] [hears $h $B 80] $bad [lsort -unique $rooms] [::mg::roomRoomId $VC]
        } -result [list megolm megolm ready 1 1 1 1 ok unverified 0 megolm megolm ready 1 1 1 1 ok unverified 0 1 1 {} \
            [::mg::roomRoomId $::test::megolm_voice::VC] [::mg::roomRoomId $::test::megolm_voice::VC]]

    test megolm-voice-newcomer \
        {(b) mgv3 joins after the first keys' grace: all three hear each other; mgv3 holds exactly one key of each of the other two, their newest, which they sent it, and none of their earlier ones} \
        {*}$sound -body {
            variable A
            variable B
            variable C
            variable VC
            variable Oid
            # Older than the policy's grace (10 s): a joiner makes everyone draw a new key.
            settle 11000
            set before [dict create $A [ownIdx $A $VC] $B [ownIdx $B $VC]]
            set m [mark $C]
            tacky groupcall join -acc $C -jid $VC
            waitEvent $C $VC <Joined> {apply {{x} { return 1 }}} 20000 $m
            set st [waitGet $C $VC [live]]
            set Oid($C) [dict getdef [dict getdef $st -voice {}] occupant_id ""]
            foreach a [list $A $B $C] { waitGet $a $VC [nIn 3] }
            foreach a [list $A $B $C] { waitGet $a $VC [ready] 30000 }
            tacky groupcall set_mute -acc $C -jid $VC -enabled 0
            # The new keys taken (the use delay, 5 s).
            settle 7000
            set h [hearing $VC [list $A $B $C]]
            puts "    hearing: $h"
            set out {}
            foreach a [list $A $B] {
                set got [peerIdx $C $VC $Oid($a)]
                set new [newest $a $VC]
                set earlier [lmap i [dict get $before $a] { expr {$i == $new ? [continue] : $i} }]
                puts "    $a: keys before [dict get $before $a], after [ownIdx $a $VC]; mgv3 holds $got; sent it [sentIdx $a $VC $Oid($C)]"
                lappend out [expr {$got eq [list $new]}] [expr {[sentIdx $a $VC $Oid($C)] == $new}] \
                    [expr {[llength $earlier] > 0}] \
                    [expr {![llength [lmap i $earlier { expr {$i in $got ? $i : [continue]} }]]}]
            }
            # Each one decodes each other one: one talker at a time.
            set each {}
            foreach t [list $A $B $C] {
                set others [lmap a [list $A $B $C] { expr {$a eq $t ? [continue] : $a} }]
                set hs [solo $VC $t [list $A $B $C] $others]
                puts "    $t alone: $hs"
                foreach a $others { lappend each [hears $hs $a] }
            }
            # (A frame state is the cryptor's last word: a newcomer's missingKey for
            # the frames under a key it never gets, before the new one is used,
            # stays until a later failure; printed, not asserted.)
            foreach a [list $A $B $C] { puts "    $a frames: [frames $a $VC]" }
            list {*}$out [hears $h $A 80] [hears $h $B 80] [hears $h $C 80] $each
        } -result {1 1 1 1 1 1 1 1 1 1 1 {1 1 1 1 1 1}}

    test megolm-voice-held \
        {(g) the newcomer's call key, which reaches mgv1 and mgv2 as soon as mgv3 has their devices, often before the service's occupancy item names mgv3 to them (or before its device is resolved there): both hold a key of mgv3's, so it was held and taken, not dropped; prints whether the keys went through HeldKeys} \
        {*}$common -body {
            variable A
            variable B
            variable C
            variable VC
            variable Oid
            variable Held
            set n 0
            foreach e $Held { if {[lindex $e 2] eq [::mg::userId $C]} { incr n } }
            puts "    keys of mgv3 held before its device was resolved: $n"
            lmap a [list $A $B] { expr {[llength [peerIdx $a $VC $Oid($C)]] > 0} }
        } -result {1 1}

    test megolm-voice-authenticated \
        {(d) keys.authenticated: 0 at mgv1 while the other two's devices are unverified, 1 once mgv1 verified both (matrix trust), the rows saying verified; mgv2, who verified nobody, stays 0} \
        {*}$common -body {
            variable A
            variable B
            variable C
            variable VC
            set k0 [dict getdef [anyGet $A $VC] -keys {}]
            set t0 [lsort [lmap r [dict getdef $k0 megolm {}] { dict get $r trust }]]
            foreach o [list $B $C] {
                [c $A] matrix trust -mxid [::mg::userId $o] -device [::mg::ownDevice $o] -trust verified
            }
            set st [waitGet $A $VC {apply {{a} { expr {[dict getdef [dict getdef $a -keys {}] authenticated 0] == 1} }}} 15000]
            set k1 [dict getdef $st -keys {}]
            set t1 [lsort [lmap r [dict getdef $k1 megolm {}] { dict get $r trust }]]
            list [dict getdef $k0 authenticated ""] $t0 [dict getdef $k1 authenticated ""] $t1 \
                [dict getdef [dict getdef [anyGet $B $VC] -keys {}] authenticated ""]
        } -result {0 {unverified unverified} 1 {verified verified} 0}

    test megolm-voice-unpublished \
        {(e) mgv5 joins from a full JID that is no published device of its user (its node closed to others): each one's row of it says state none; no key either way; talking alone it is heard by none of them, and it hears nothing of theirs} \
        {*}$sound -body {
            variable A
            variable B
            variable C
            variable U
            variable VC
            variable Oid
            # mgv5's node closed now, before anyone in the call reads it.
            set err [unpublish $U]
            if {$err ne ""} { error "mgv5's node not closed: $err" }
            settle 3000
            puts "    mgv5's item as mgv1 reads it 3 s after: [expr {[dict exists [::mg::deviceItems $A $U] [::mg::ownDevice $U]] ? "readable" : "not readable"}]; as mgv5 reads it: [expr {[dict exists [::mg::deviceItems $U $U] [::mg::ownDevice $U]] ? "there" : "gone"}]"
            set m [mark $U]
            tacky groupcall join -acc $U -jid $VC
            waitEvent $U $VC <Joined> {apply {{x} { return 1 }}} 20000 $m
            set st [waitGet $U $VC [live]]
            set Oid($U) [dict getdef [dict getdef $st -voice {}] occupant_id ""]
            tacky groupcall set_mute -acc $U -jid $VC -enabled 0
            set rows [lmap a [list $A $B $C] {
                waitRow $a $VC $Oid($U) {apply {{r} { expr {[dict get $r state] eq "none"} }}}
            }]
            settle 7000
            set h [hearing $VC [list $A $B $C $U]]
            puts "    hearing: $h"
            puts "    mgv5's frames: [frames $U $VC]; its keys: [dict getdef [anyGet $U $VC] -keys {}]"
            # Still off its node (its device never put it back).
            set onNode [dict exists [::mg::deviceItems $A $U] [::mg::ownDevice $U]]
            set hu [solo $VC $U [list $A $B $C $U] [list $A $B $C]]
            puts "    mgv5 alone: $hu"
            set out {}
            foreach a [list $A $B $C] r $rows {
                lappend out [dict getdef $r state ""] [dict getdef $r device_id ""] \
                    [sentIdx $a $VC $Oid($U)] [peerIdx $a $VC $Oid($U)] [silent $hu $a]
            }
            lassign [dict get $h $U] up ul
            set r [list $onNode {*}$out [llength [dict keys [sess $U $VC peer_keys]]] \
                [expr {$up > 40 && $ul <= 0.01}] [hears $h $A 80] [hears $h $B 80] [hears $h $C 80]]
            set m [mark $U]
            tacky groupcall leave -acc $U -jid $VC
            waitEvent $U $VC <Left> {apply {{a} { return 1 }}} 15000 $m
            waitRetract $A $VC $Oid($U)
            reopen $U
            set r
        } -result {0 none {} {} {} 1 none {} {} {} 1 none {} {} {} 1 0 1 1 1 1}

    # A raw session of ACC (no Megolm, no OMEMO) in channel CH's chat by a
    # plain XEP-0045 join; its groupchat with a plain body: the error's
    # conditions, "" when none came.
    proc rawPlain {acc ch text} {
        set r [::mg::raw $acc legacy-[clock microseconds]]
        $r write [j presence]
        $r write [j presence -to $ch/[jid username $acc]-legacy { j x -ns http://jabber.org/protocol/muc { j history -maxstanzas 0 } }]
        set end [expr {[clock milliseconds] + 15000}]
        while {[clock milliseconds] < $end} {
            if {[llength [lmap s $::mg::RawIn($r) { expr {[dict get $s tag] eq "presence" && [jid bare [::mg::attr $s from]] eq $ch ? $s : [continue]} }]]} break
            settle 200
        }
        set id rp[incr ::test::megolm_voice::Seq]
        $r write [j message -type groupchat -to $ch -id $id { j body -body $text }]
        settle 2500
        set out ""
        foreach s $::mg::RawIn($r) {
            if {[dict get $s tag] ne "message" || [::mg::attr $s id] ne $id || [::mg::attr $s type] ne "error"} continue
            set e [lindex [xsearch $s error] 0]
            set out [lmap x [dict get $e children] { if {[dict get $x tag] eq "text"} continue; dict get $x tag }]
        }
        ::mg::rawClose $r
        return $out
    }

    test megolm-voice-chat \
        {(chat in a Megolm voice channel, mux-voice-0 §12) the three in the call and mgv4, who is not, join the channel's JID as a room (muc join) and the three stay in the call; each of the four writes, and the other three read it as a Megolm row; the stanza is a groupchat Megolm event without the words; the chat's room is the channel's room of megolm-0 §5, the call's; the row is a voice channel's (mux_kind voice) and the members are at mentions by default; a plain body there is refused not-acceptable with <not-encrypted/>} \
        {*}$common -body {
            variable A
            variable B
            variable C
            variable X
            variable U
            variable VC
            variable ROOM
            variable TIMEOUT
            set four [list $A $B $C $X]
            foreach a $four { tacky muc join -acc $a -jid $VC -nick [jid username $a] }
            wait_events [lmap a $four { list muc <Joined> -acc $a -jid $VC }] $TIMEOUT
            set inCall [lmap a [list $A $B $C] { expr {[waitGet $a $VC [nIn 3] 5000] ne ""} }]
            foreach a $four { catch {[c $a] conn console_backlog 600} }
            set rows {}
            foreach w $four {
                set t [::mg::say "[jid username $w] in the lounge chat"]
                tacky message send -acc $w -chat $VC?join -body $t
                foreach r $four {
                    if {$r eq $w} continue
                    lappend rows [dict get [::mg::waitRow $r $VC?join $t] encryption]
                }
                if {$w eq $A} {
                    set ev [lindex [::mg::eventsOut $A $VC] end]
                    set wire [list [dict get $ev type] [dict get $ev evtype] [expr {[string first $t [dict get $ev xml]] < 0}]]
                }
            }
            set room [dict get [[c $A] matrix state -jid $VC?join] room_id]
            set kind [lmap e [tacky chatlist get -acc $A] {
                expr {[string tolower [regsub {\?join$} [dict get $e jid] {}]] eq $VC ? [dict getdef $e mux_kind ""] : [continue]}
            }]
            set subs [callOk $X mux subscriptions -room $ROOM]
            set lvl [lmap s $subs { expr {[dict get $s channel] eq $VC ? [list [dict get $s level] [dict get $s origin]] : [continue]} }]
            set plain [rawPlain $U $VC "in the clear"]
            list $inCall [lsort -unique $rows] [llength $rows] $wire [expr {$room eq [::mg::roomRoomId $VC]}] \
                [lsort -unique $kind] $lvl $plain
        } -result {{1 1 1} matrix 12 {groupchat m.room.encrypted 1} 1 voice {{mentions default}} {not-acceptable not-encrypted}}

    test megolm-voice-blocked \
        {(e) mgv4's device, blocked by the three in the call (matrix trust blocked), joins: each one's row of it says state ok trust blocked; none of them sends it a key or holds one of its; it holds none; talking alone it is heard by none of them, and it hears nothing of theirs; the three still hear each other} \
        {*}$sound -body {
            variable A
            variable B
            variable C
            variable X
            variable VC
            variable Oid
            set mx [::mg::userId $X]
            set dev [::mg::ownDevice $X]
            foreach a [list $A $B $C] {
                # Its node read (the 1:1 chat's state asks it), then its device blocked.
                [c $a] matrix state -jid $X
                ::mg::waitUntil "\[lsearch -exact \[lmap d \[\[::mg::c [list $a]\] matrix devices -mxid [list $mx]\] { dict get \$d device_id }\] [list $dev]\] >= 0" 20000
                [c $a] matrix trust -mxid $mx -device $dev -trust blocked
            }
            set m [mark $X]
            tacky groupcall join -acc $X -jid $VC
            waitEvent $X $VC <Joined> {apply {{x} { return 1 }}} 20000 $m
            set st [waitGet $X $VC [live]]
            set Oid($X) [dict getdef [dict getdef $st -voice {}] occupant_id ""]
            tacky groupcall set_mute -acc $X -jid $VC -enabled 0
            set rows [lmap a [list $A $B $C] {
                waitRow $a $VC $Oid($X) {apply {{r} { expr {[dict get $r state] eq "ok" && [dict get $r trust] eq "blocked"} }}}
            }]
            settle 7000
            set h [hearing $VC [list $A $B $C $X]]
            puts "    hearing: $h"
            puts "    mgv4's frames: [frames $X $VC]; its keys: [dict getdef [anyGet $X $VC] -keys {}]"
            # mgv4 alone talking: none of the three decodes it.
            set hx [solo $VC $X [list $A $B $C $X] [list $A $B $C]]
            puts "    mgv4 alone: $hx"
            set out {}
            foreach a [list $A $B $C] r $rows {
                lappend out [dict getdef $r state ""] [dict getdef $r trust ""] \
                    [sentIdx $a $VC $Oid($X)] [peerIdx $a $VC $Oid($X)] [silent $hx $a]
            }
            lassign [dict get $h $X] xp xl
            set r [list {*}$out [llength [dict keys [sess $X $VC peer_keys]]] \
                [expr {$xp > 40 && $xl <= 0.01}] [hears $h $A 80] [hears $h $B 80] [hears $h $C 80]]
            set m [mark $X]
            tacky groupcall leave -acc $X -jid $VC
            waitEvent $X $VC <Left> {apply {{a} { return 1 }}} 15000 $m
            waitRetract $A $VC $Oid($X)
            set r
        } -result {ok blocked {} {} 1 ok blocked {} {} 1 ok blocked {} {} 1 0 1 1 1 1}

    test megolm-voice-leave \
        {(c) mgv3 leaves: mgv1 and mgv2 each draw a new key at once, sent to the other and not to mgv3 (no Olm to-device from mgv1 to mgv3 after its leave), take it, and still hear each other} \
        {*}$sound -body {
            variable A
            variable B
            variable C
            variable VC
            variable Oid
            set i1 [dict create $A [newest $A $VC] $B [newest $B $VC]]
            set toC [dict create $A [sentIdx $A $VC $Oid($C)] $B [sentIdx $B $VC $Oid($C)]]
            catch {[c $A] conn console_backlog 600}
            set td0 [lmap t [::mg::toDeviceOut $A] { expr {[jid bare [dict get $t to]] eq $C ? [dict get $t xml] : [continue]} }]
            set m [mark $C]
            tacky groupcall leave -acc $C -jid $VC
            waitEvent $C $VC <Left> {apply {{a} { return 1 }}} 15000 $m
            set gone [list [waitRetract $A $VC $Oid($C)] [waitRetract $B $VC $Oid($C)]]
            foreach a [list $A $B] {
                ::mg::waitUntil "\[::test::megolm_voice::newest [list $a] [list $VC]\] != [dict get $i1 $a]" 15000
            }
            settle 7000
            set h [hearing $VC [list $A $B]]
            puts "    hearing: $h"
            set td1 [lmap t [::mg::toDeviceOut $A] { expr {[jid bare [dict get $t to]] eq $C ? [dict get $t xml] : [continue]} }]
            set newTd [lmap x $td1 { expr {$x in $td0 ? [continue] : $x} }]
            set out [list $gone]
            foreach {a o} [list $A $B $B $A] {
                set new [newest $a $VC]
                puts "    $a: key [dict get $i1 $a] -> $new (in use [sess $a $VC key_index]); sent $o [sentIdx $a $VC $Oid($o)], mgv3 [sentIdx $a $VC $Oid($C)]; $o holds [peerIdx $o $VC $Oid($a)]"
                lappend out [expr {$new == ([dict get $i1 $a] + 1) % 256}] [expr {[sess $a $VC key_index] == $new}] \
                    [expr {[sentIdx $a $VC $Oid($o)] == $new}] [expr {[sentIdx $a $VC $Oid($C)] eq [dict get $toC $a]}] \
                    [expr {$new in [peerIdx $o $VC $Oid($a)]}]
            }
            list {*}$out [llength $newTd] [hears $h $A 80] [hears $h $B 80]
        } -result {{1 1} 1 1 1 1 1 1 1 1 1 1 0 1 1}

    test megolm-voice-rejoin \
        {(f) the SFU's Leave with action RECONNECT at mgv1 (LiveKit's full rejoin): a new <join/> gives a new token, mgv1 is live again with the keys ready, mgv2 holds a key of mgv1's it did not hold before, and the two hear each other} \
        {*}$sound -body {
            variable A
            variable B
            variable VC
            variable Oid
            set cl [c $A]
            set jwt0 [$cl muxvoice SG $VC jwt]
            set keys0 [dict values [dict getdef [sess $B $VC peer_keys] $Oid($A) {}]]
            $cl muxvoice OnLk $VC {type Leave action RECONNECT}
            set end [expr {[clock milliseconds] + 30000}]
            while {([catch {$cl muxvoice SG $VC state} s] || $s ne "joined") && [clock milliseconds] < $end} { settle 200 }
            set jwt1 [$cl muxvoice SG $VC jwt]
            set k [waitGet $A $VC [ready] 30000]
            set oid [dict getdef [dict getdef [anyGet $A $VC] -voice {}] occupant_id ""]
            if {$oid ne ""} { set Oid($A) $oid }
            catch {::mg::waitUntil {[llength [freshKeys $B $VC $Oid($A) $keys0]] > 0} 20000}
            set fresh [llength [freshKeys $B $VC $Oid($A) $keys0]]
            settle 7000
            set h [hearing $VC [list $A $B]]
            puts "    after the full rejoin ($s): $h"
            list $s [expr {$jwt1 ne "" && $jwt1 ne $jwt0}] [expr {$k ne ""}] [expr {$fresh > 0}] [hears $h $A] [hears $h $B]
        } -result {joined 1 1 1 1 1}

    test megolm-voice-resume \
        {(f) mgv1's SFU WebSocket cut (a network change): the call resumes (joined again) and mgv1 and mgv2 still hear each other} \
        {*}$sound -body {
            variable A
            variable B
            variable VC
            set cl [c $A]
            catch {[$cl muxvoice SG $VC ws] close}
            $cl muxvoice WsLost $VC "rig: the socket cut"
            set end [expr {[clock milliseconds] + 30000}]
            while {([catch {$cl muxvoice SG $VC state} s] || $s ne "joined") && [clock milliseconds] < $end} { settle 200 }
            settle 4000
            set h [hearing $VC [list $A $B]]
            puts "    after the resume ($s): $h"
            list $s [hears $h $A] [hears $h $B]
        } -result {joined 1 1}

    # The late-joiner matrix of 2026-12-03 (lane VT): a second Megolm voice
    # channel, `quiet`; mgv1 in its call with the host's word inactive
    # (XEP-0352, as an app out of focus says), mgv2 joins; then mgv1 and
    # mgv2 both inactive, mgv3 joins. The call holds the session active
    # (client HoldActive), so each one learns each newcomer and sends it
    # its key over Olm.
    test megolm-voice-inactive \
        {mgv1 alone in quiet, then inactive; mgv2 joins: keys ready, each hears the other; both inactive, mgv3 joins: all three ready and each hears the other two; mgv1's session said active throughout} \
        {*}$sound -body {
            variable A
            variable B
            variable C
            variable D
            variable ROOM
            variable VC
            set Q mgvr.quiet@$D
            catch {foreach a [list $A $B] { tacky groupcall leave -acc $a -jid $VC }}
            callOk $A mux create_channel -room $ROOM -slug quiet -name Quiet -kind voice -requires [list $::mg::NS]
            catch {::mg::waitUntil {[[c $B] mux IsMegolmChannel $Q] && [[c $C] mux IsMegolmChannel $Q]} 15000}
            set join {{acc ch} {
                set m [::test::megolm_voice::mark $acc]
                tacky groupcall join -acc $acc -jid $ch
                ::test::megolm_voice::waitEvent $acc $ch <Joined> {apply {{x} { return 1 }}} 20000 $m
                ::test::megolm_voice::waitGet $acc $ch [::test::megolm_voice::live]
                tacky groupcall set_mute -acc $acc -jid $ch -enabled 0
            }}
            set readyN {{n a} { expr {[dict getdef [dict getdef $a -keys {}] state ""] eq "ready"
                && [llength [::test::megolm_voice::callIds $a]] == $n} }}
            apply $join $A $Q
            [c $A] set_active 0
            settle 3000
            set S [[c $A] conn Handle]
            set w1 [::tacky::xmpp::session::csi::IsActive $S]
            apply $join $B $Q
            set k2 [lmap a [list $B $A] { dict getdef [dict getdef [waitGet $a $Q [list apply $readyN 2] 30000] -keys {}] state "" }]
            settle 7000
            set h2 [hearing $Q [list $A $B]]
            puts "    two, mgv1 inactive: $k2 $h2"
            [c $B] set_active 0
            settle 3000
            apply $join $C $Q
            set k3 [lmap a [list $C $A $B] { dict getdef [dict getdef [waitGet $a $Q [list apply $readyN 3] 30000] -keys {}] state "" }]
            settle 7000
            set h3 [hearing $Q [list $A $B $C]]
            puts "    three, mgv1 and mgv2 inactive: $k3 $h3"
            set w2 [::tacky::xmpp::session::csi::IsActive $S]
            foreach a [list $C $B $A] { catch {tacky groupcall leave -acc $a -jid $Q} }
            settle 1000
            set w3 [::tacky::xmpp::session::csi::IsActive $S]
            foreach a [list $A $B] { [c $a] set_active 1 }
            catch {callOk $A mux delete_channel -jid $Q}
            list $w1 $k2 [hears $h2 $A] [hears $h2 $B] $k3 [hears $h3 $A] [hears $h3 $B] [hears $h3 $C] $w2 $w3
        } -result {1 {ready ready} 1 1 {ready ready ready} 1 1 1 1 0}

    if {$Up} {
        catch {foreach a [list $A $B] { tacky groupcall leave -acc $a -jid $VC }}
        catch {callOk $A mux destroy -room $ROOM -reason rig}
    }
    foreach l $Listen { catch {tacky unlisten $l} }
    foreach t $Tap { catch {tacky unlisten [lindex $t 1]}; catch {tacky debugtap off -tap [lindex $t 0]} }
    catch {::mg::down}
    cleanupTests
}
namespace delete ::test::megolm_voice
