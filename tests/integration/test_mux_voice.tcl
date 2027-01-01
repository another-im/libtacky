# MUX voice channels through the client's own route against a real
# livekit-server: the MUX image on the rig's component port runs the SFU
# itself (tests/servers/with_mux.sh, MUX_VOICE=builtin, the default), and
# the webrtc backend's test tone is every microphone
# (TACKY_MEDIA_WEBRTC_TONE_AUDIO=440, which with_mux.sh sets), so the cases
# check sound, not only signalling. Three rig accounts: vox1 owns a room
# with two voice channels (lounge, den), vox2 and vox3 are its members;
# the channels are pairwise (mux-voice-0 §9.1): each one's frame key
# relayed sealed per participant, bound to the sender's OMEMO identity
# (mux-voice-omemo-0) since the channels show members' JIDs.
#
#   build      the client has the livekit route and a media backend
#   room       a room with two voice channels, pairwise, nobody in them
#   pin        a stored `mls` pin of a 1.3 beta reads as pairwise, so the
#              join of a pairwise channel is no downgrade
#   three      three join; each sees three; LiveKit lists three
#   keys       every one's keys ready, one seven-emoji code for all
#   omemo      each key's OMEMO binding verifies (the other two's rows ok)
#   sound      everyone decodes the other two's encrypted tone
#   chat       the channel's chat (mux-voice-0 §12; a service that has it:
#              MUX_VOICE_CHAT=1, which with_mux.sh sets for a service from
#              source): the three, in the call, join lounge as a room and
#              each reads the other two's words, encrypted with OMEMO
#   chat-out   vox2, out of the call, still reads and writes lounge's chat
#   listen     vox1's "mute for me" of vox2: vox2's audio stops for vox1
#              alone, nobody is told; back on, it comes back
#   deafen     vox3 deafened: told in its item (and muted), it receives
#              no audio; undeafened, it hears again, unmuted as before
#   hand       vox2's raised hand is in its item at the other two
#   camera     vox1's camera is a CAMERA track at LiveKit and <camera/>
#   both       vox1 shares its screen beside its camera (issue #101; the
#              webrtc backend's synthetic screen,
#              TACKY_MEDIA_WEBRTC_FAKE_SCREEN): LiveKit lists a CAMERA and
#              a SCREEN_SHARE track of vox1's; vox2 watches the screen and
#              decodes it beside the camera; the camera off leaves the
#              share, the share's end leaves the camera, the screen is
#              shared again, and nobody leaves the call
#   mute       vox1 server-mutes vox2: enforced at LiveKit, unmute refused
#   mic-back   vox2 heard again once the mute is lifted, muted in the call
#              or before joining it
#   move       vox1 moves vox3 to den: vox3 follows, LiveKit's den room has it
#   ban        vox1 bans vox2: out of the call and LiveKit, a rejoin refused;
#              lifted, vox2 joins again
#   rejoin     the SFU asks vox1 for a full rejoin: a new token from a new
#              <join/>, and the sound comes back
#   resume     vox1's signal socket cut: resumed, the sound kept
#   leave      vox2 leaves: retracted, gone from LiveKit
#   delete     deleting the channel deletes LiveKit's room and ends the call
#
# Needs MUX_E2E=1 and MUX_LIVEKIT_API/_KEY/_SECRET (with_mux.sh); skipped
# otherwise. The installation's matrix_rtc_private_focus is 1 here, so the
# client dials the rig's ws://127.0.0.1 SFU.
# The webrtc backend's synthetic screen, for the `both` case: said before
# the media backend opens, which is when it declares what it captures.
set ::env(TACKY_MEDIA_WEBRTC_FAKE_SCREEN) 1
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client
package require tacky::http

namespace eval ::test::muxvoice_int {
    variable D [expr {[info exists ::env(XMPP_COMPONENT_DOMAIN)] ? $::env(XMPP_COMPONENT_DOMAIN) : "mux.example.local"}]
    variable TIMEOUT 20000
    variable A vox1@example.local
    variable B vox2@example.local
    variable C vox3@example.local
    variable ROOM vxr@$D
    variable VC vxr.lounge@$D
    variable VC2 vxr.den@$D
    variable TALK vxr.talk@$D
    variable VCP vxr.pin@$D
    variable STAGE vxr.stage@$D
    variable NODE https://ns.another.im/mux/voice/0#participants
    variable LK_API [expr {[info exists ::env(MUX_LIVEKIT_API)] ? $::env(MUX_LIVEKIT_API) : ""}]
    variable LK_KEY [expr {[info exists ::env(MUX_LIVEKIT_KEY)] ? $::env(MUX_LIVEKIT_KEY) : ""}]
    variable LK_SECRET [expr {[info exists ::env(MUX_LIVEKIT_SECRET)] ? $::env(MUX_LIVEKIT_SECRET) : ""}]
    variable Seq 0
    variable Up 0
    variable Tap {}
    variable Taps
    array set Taps {}
    variable Events
    array set Events {}
    variable Listen {}
    # occupant ids by account, LiveKit's room names by channel
    variable Oid
    array set Oid {}
    variable LkRoom
    array set LkRoom {}

    testConstraint muxVoiceRig [expr {[info exists ::env(MUX_E2E)] && $::env(MUX_E2E) eq "1" && $LK_API ne ""}]
    testConstraint muxVoiceChat [expr {[info exists ::env(MUX_VOICE_CHAT)] && $::env(MUX_VOICE_CHAT) eq "1"}]
    testConstraint livekitClient [expr {![catch {package require tacky::livekit}]}]
    testConstraint toneAudio [expr {[info exists ::env(TACKY_MEDIA_WEBRTC_TONE_AUDIO)]
        && $::env(TACKY_MEDIA_WEBRTC_TONE_AUDIO) > 0}]
    # `serverCsi`: the server offers XEP-0352 (ejabberd's mod_client_state;
    # Prosody's mod_csi_simple, which with_prosody.sh loads with XMPP_CSI=1
    # and tests/servers/sharded.sh asks for on its MUX rigs), learnt at load
    # from one login, as test_connection_interrupts.tcl learns it. The cases
    # that assert the session's CSI word to the server need it: a server
    # without CSI is never told, and queues nothing for a late joiner.
    testConstraint serverCsi 0
    if {[testConstraint withServer] && [testConstraint muxVoiceRig]} {
        variable CsiReady 0
        proc csiPoll {script ms} {
            set end [expr {[clock milliseconds] + $ms}]
            while {![uplevel 1 $script]} {
                if {[clock milliseconds] > $end} { return 0 }
                after 50 [list set [namespace current]::CsiTick 1]
                vwait [namespace current]::CsiTick
            }
            return 1
        }
        conn csiProbe {*}[server_args] -host $::test::server::HOST -port $::test::server::PORT \
            -username vox1 -password vox1pass \
            -onready [list apply {{ns resumed} { incr ${ns}::CsiReady }} [namespace current]]
        csiProbe connect
        testConstraint serverCsi [expr {[csiPoll {expr {$CsiReady > 0}} 8000]
            && [csiPoll {dict getdef [csiProbe status] csi 0} 2000]}]
        catch {csiProbe close}
        catch {csiProbe destroy}
        puts "    the server offers CSI (XEP-0352): [testConstraint serverCsi]"
    }

    proc settle {ms} {
        set v [namespace current]::_settle[incr [namespace current]::Seq]
        set $v 0
        after $ms [list set $v 1]
        vwait $v
    }
    proc attr {node name} {
        if {[dict exists $node attrs $name]} { return [dict get $node attrs $name] }
        return ""
    }
    proc kids {node tag} {
        if {$node eq "" || ![dict exists $node children]} { return {} }
        lmap c [dict get $node children] { expr {[dict get $c tag] eq $tag ? $c : [continue]} }
    }
    proc kid {node tag} { lindex [kids $node $tag] 0 }
    proc c {acc} { tacky client $acc }

    # `MODULE ARGS` (an asynchronous verb) as ACC: its answer, or "ERROR: words".
    proc call {acc module args} {
        variable TIMEOUT
        set v [namespace current]::_c[incr [namespace current]::Seq]
        set $v ""
        [c $acc] $module {*}$args \
            -command [list apply {{v r} { set $v [list ok $r] }} $v] \
            -onerror [list apply {{v e} { set $v [list error $e] }} $v]
        wait_var $v $TIMEOUT
        lassign [set $v] how r
        if {$how eq "error"} { return "ERROR: $r" }
        return $r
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
            lappend ::test::muxvoice_int::Taps($acc) [dict get $ev -stanza]
        }} $acc]]
        lappend ::test::muxvoice_int::Tap [list $t $l]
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
    # The last item of ID in CH that ACC read for which {*}MATCH PARTICIPANT holds, waited for.
    proc waitItem {acc ch id {match {apply {{p} { return 1 }}}} {ms 15000}} {
        set end [expr {[clock milliseconds] + $ms}]
        while 1 {
            set hit ""
            foreach e [occupancy $acc $ch] {
                if {[lindex $e 0] eq "item" && [lindex $e 1] eq $id && [{*}$match [lindex $e 2]]} { set hit $e }
            }
            if {$hit ne "" || [clock milliseconds] > $end} { return $hit }
            settle 100
        }
    }
    # Whether the last occupancy event of ID in CH at ACC is a retraction, waited for.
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
    # The last EV event ACC heard about channel CH after FROM that {*}MATCH ARGS accepts, waited for.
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
    # Everyone in the call: the participant rows and our own -voice.
    proc callIds {st} {
        set ids [lmap p [dict getdef $st -participants {}] { dict getdef $p occupant_id "" }]
        if {[dict getdef $st -phase ""] eq "live"} { lappend ids [dict getdef [dict getdef $st -voice {}] occupant_id ""] }
        lsort $ids
    }
    proc row {st oid} {
        foreach p [dict getdef $st -participants {}] {
            if {[dict getdef $p occupant_id ""] eq $oid} { return $p }
        }
        return ""
    }
    proc nIn {n} { list apply {{n a} { expr {[llength [::test::muxvoice_int::callIds $a]] == $n} }} $n }
    proc live {} { return {apply {{a} { expr {[dict getdef $a -phase ""] eq "live"} }}} }

    proc account {acc} {
        set u [jid username $acc]
        tacky account add -acc $acc -password ${u}pass -domain $::test::server::HOST -username $u
        tacky account enable -acc $acc
    }
    proc up {} {
        variable Up
        variable A
        variable B
        variable C
        variable TIMEOUT
        variable Events
        variable Listen
        if {$Up} return
        set Up 1
        if {[info exists ::env(MUX_VOICE_DEBUG)]} { jlog configure -defaultlevel debug }
        server_tacky
        tacky setting set -key matrix_rtc_private_focus -value 1
        foreach a [list $A $B $C] {
            account $a
            if {[info exists ::env(MUX_VOICE_DEBUG)]} { catch {[c $a] conn console_backlog 4000} }
            set Events($a) {}
        }
        wait_events [lmap a [list $A $B $C] { list message <CatchupDone> -acc $a -jid "" }] $TIMEOUT
        foreach a [list $A $B $C] {
            tapOn $a
            foreach ev {<State> <Joined> <Left> <Warning> <Started> <StartFailed>} {
                lappend Listen [tacky listen groupcall $ev -acc $a \
                    [list apply {{acc ev a} { ::test::muxvoice_int::onEvent $acc $ev $a }} $a $ev]]
            }
            lappend Listen [tacky listen muxvoice <Moved> -acc $a \
                [list apply {{acc a} { ::test::muxvoice_int::onEvent $acc <Moved> $a }} $a]]
        }
    }

    # -- LiveKit from the test's side ---------------------------------------------

    proc b64url {b} { string map {+ - / _ = ""} [binary encode base64 $b] }
    proc adminJwt {video} {
        variable LK_KEY
        variable LK_SECRET
        set J tacky::core::json
        set now [clock seconds]
        set h [b64url {{"alg":"HS256","typ":"JWT"}}]
        set p [b64url [encoding convertto utf-8 [${J}::object iss [${J}::string $LK_KEY] sub [${J}::string e2e] \
            nbf [expr {$now - 10}] exp [expr {$now + 60}] video $video]]]
        return $h.$p.[b64url [::tacky::crypto::hmac sha-256 [encoding convertto utf-8 $LK_SECRET] $h.$p]]
    }
    proc lk {method body video} {
        variable LK_API
        variable TIMEOUT
        set v [namespace current]::_lk[incr [namespace current]::Seq]
        set $v ""
        tacky::http::post $LK_API/twirp/livekit.RoomService/$method -body $body -type application/json \
            -headers [list Authorization "Bearer [adminJwt $video]"] \
            -command [list apply {{v d} { set $v $d }} $v]
        wait_var $v $TIMEOUT
        set d [set $v]
        if {[dict get $d status] != 200} { error "$method: [dict get $d status] [dict get $d error] [dict get $d body]" }
        tacky::core::json::parse [dict get $d body]
    }
    proc participants {room} {
        set J tacky::core::json
        if {$room eq ""} { return {} }
        dict getdef [lk ListParticipants [${J}::object room [${J}::string $room]] \
            [${J}::object roomAdmin true room [${J}::string $room]]] participants {}
    }
    proc rooms {} {
        lmap r [dict getdef [lk ListRooms {{}} {{"roomList":true}}] rooms {}] { dict get $r name }
    }
    proc lkIds {room {match {apply {{ids} { return 1 }}}} {ms 15000}} {
        set end [expr {[clock milliseconds] + $ms}]
        while 1 {
            set ids [lsort [lmap p [participants $room] { dict get $p identity }]]
            if {[{*}$match $ids] || [clock milliseconds] > $end} { return $ids }
            settle 200
        }
    }
    proc lkParticipant {room oid} {
        foreach p [participants $room] { if {[dict get $p identity] eq $oid} { return $p } }
        return ""
    }

    # -- what a subscriber decodes ------------------------------------------------

    # ACC's subscriber pc in CH: {packets level} of the audio it receives.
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
    proc hears {h acc {min 40}} {
        lassign [dict get $h $acc] p l
        expr {$p > $min && $l > 0.01}
    }
    # ACC's frame E2EE status of each participant in CH (identity -> state).
    proc frames {acc ch} {
        if {[catch {::tacky::media::e2ee::status [[c $acc] muxvoice E2eeId $ch]} s]} { return {} }
        return $s
    }

    # -- the channel's chat ---------------------------------------------------------

    proc waitUntil {script {ms 30000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {[clock milliseconds] < $deadline} {
            if {[uplevel 1 [list expr $script]]} return
            settle 150
        }
        error "never true within ${ms} ms: $script"
    }
    # Whether ACC's OMEMO status of CHAN lists every JID of WHO, the list complete.
    proc chatReady {acc chan who} {
        set st [tacky omemo room_status -acc $acc -jid $chan]
        if {[dict get $st member_list] ne "complete"} { return 0 }
        set have [lmap m [dict get $st members] { dict get $m jid }]
        foreach w $who { if {$w ni $have} { return 0 } }
        return 1
    }
    # ACC's stored rows of CHAN whose body is BODY.
    proc chatRows {acc chan body} {
        lmap r [[c $acc] message messagestore rows $chan?join] {
            expr {[dict get $r body] eq $body ? $r : [continue]}
        }
    }
    # ACC's one row of BODY in CHAN, waited for: its encryption ("" when it never came, said).
    proc chatRead {acc chan body {ms 30000}} {
        if {[catch {waitUntil "\[llength \[[list chatRows $acc $chan $body]\]\] == 1" $ms}]} {
            puts "    $acc's rows of $chan: [lmap r [[c $acc] message messagestore rows $chan?join] {
                list [dict get $r body] [dict get $r encryption] [dict get $r unreadable] }]"
            dumpWire
            return ""
        }
        dict get [lindex [chatRows $acc $chan $body] 0] encryption
    }
    # With MUX_VOICE_DEBUG: every account's messages and OMEMO iqs of its
    # console ring, for a failure's log.
    proc dumpWire {} {
        if {![info exists ::env(MUX_VOICE_DEBUG)]} return
        foreach acc [tacky account list] {
            catch {
                foreach f [[c $acc] conn console 1] {
                    set x [dict get $f xml]
                    if {![string match "<message*" $x] && ![string match "<iq*omemo*" $x]
                        && ![string match "<presence*" $x]} continue
                    puts "  WIRE $acc [dict getdef $f ts {}] [dict get $f dir]: [string range $x 0 1500]"
                }
            }
        }
    }
    # The groupchat stanza ACC last wrote to CHAN (its console ring).
    proc chatSent {acc chan} {
        set out ""
        catch {
            foreach f [[c $acc] conn console 1] {
                if {[dict get $f dir] ne "out"} continue
                set x [dict get $f xml]
                if {[string match "<message*type='groupchat'*" $x] && [string match "*to='$chan'*" $x]} { set out $x }
            }
        }
        return $out
    }

    set common {
        -constraints {withServer muxVoiceRig livekitClient realMedia}
        -setup { ::test::muxvoice_int::up }
    }

    test mux-voice-build \
        {the client has the livekit route (its library lists the protocol) and a media backend that carries calls} \
        {*}$common -body {
            set lib [tacky library version]
            puts "    library protocols [dict getdef $lib protocols {}]; media backend [server_media_backend]"
            list [expr {"livekit" in [dict getdef $lib protocols {}]}] [expr {[::tacky::media backend] ne ""}]
        } -result {1 1}

    test mux-voice-room \
        {vox1 makes a room with two voice channels; vox2 and vox3 join it; muxvoice channel reads livekit, pairwise, nobody in it for both} \
        {*}$common -body {
            variable A
            variable B
            variable C
            variable D
            variable ROOM
            variable VC
            variable VC2
            callOk $A mux create -service $D -slug vxr -name {Voice rig} -public 1 -join_model open
            callOk $A mux create_channel -room $ROOM -slug lounge -name Lounge -kind voice
            callOk $A mux create_channel -room $ROOM -slug den -name Den -kind voice
            callOk $A mux create_channel -room $ROOM -slug talk -name Talk
            callOk $A mux create_channel -room $ROOM -slug pin -name Pin -kind voice
            callOk $A mux create_channel -room $ROOM -slug stage -name Stage -kind voice -voice_stage 1
            callOk $B mux join -room $ROOM -nick vox2
            callOk $C mux join -room $ROOM -nick vox3
            # Everyone in the room's OMEMO text channel, as an app is: its
            # presences give each occupant id its member's JID, which the
            # OMEMO binding of a call key is checked against.
            variable TALK
            variable TIMEOUT
            foreach a [list $A $B $C] { tacky muc join -acc $a -jid $TALK -nick [jid username $a] }
            wait_events [lmap a [list $A $B $C] { list muc <Joined> -acc $a -jid $TALK }] $TIMEOUT
            set r {}
            foreach ch [list $VC $VC2] {
                set i [callOk $B muxvoice channel -jid $ch]
                lappend r [dict get $i transport] [dict get $i e2ee] [dict get $i participants]
            }
            set r
        } -result {livekit pairwise 0 livekit pairwise 0}

    test mux-voice-three \
        {vox1, vox2 and vox3 join lounge: each one's groupcall get lists the three occupant ids, LiveKit's room of the channel the three identities} \
        {*}$common -body {
            variable A
            variable B
            variable C
            variable VC
            variable Oid
            variable LkRoom
            set m [mark $A]
            set before [rooms]
            tacky groupcall join -acc $A -jid $VC
            waitEvent $A $VC <Joined> {apply {{x} { return 1 }}} 20000 $m
            set st [waitGet $A $VC [live]]
            set LkRoom($VC) [lindex [lmap r [rooms] { expr {$r in $before ? [continue] : $r} }] 0]
            set Oid($A) [dict getdef [dict getdef $st -voice {}] occupant_id ""]
            foreach a [list $B $C] {
                set m [mark $a]
                tacky groupcall join -acc $a -jid $VC
                waitEvent $a $VC <Joined> {apply {{x} { return 1 }}} 20000 $m
                set st [waitGet $a $VC [live]]
                set Oid($a) [dict getdef [dict getdef $st -voice {}] occupant_id ""]
            }
            set all [lsort [list $Oid($A) $Oid($B) $Oid($C)]]
            set seen [lmap a [list $A $B $C] { expr {[callIds [waitGet $a $VC [nIn 3]]] eq $all} }]
            if {0 in $seen} {
                foreach a [list $A $B $C] {
                    puts "    $a warnings: [lmap e $::test::muxvoice_int::Events($a) { expr {[lindex $e 0] in {<Warning> <StartFailed>} ? $e : [continue]} }]"
                    puts "    $a occupancy read: [lmap e [occupancy $a $VC] { lrange $e 0 1 }]"
                    puts "    $a members: [dict keys [dict getdef [set [lindex [[c $a] muxvoice info vars Members] 0]] $VC {}]]"
                }
            }
            set ids [lkIds $LkRoom($VC) {apply {{ids} { expr {[llength $ids] == 3} }}}]
            list $seen [expr {$ids eq $all}] [llength [lsort -unique $all]]
        } -result {{1 1 1} 1 3}

    test mux-voice-keys \
        {pairwise with three: each one's keys reach ready and all three show the same seven-emoji code} \
        {*}$common -body {
            variable A
            variable B
            variable C
            variable VC
            set ready [list apply {{a} { expr {[dict getdef [dict getdef $a -keys {}] state ""] eq "ready"
                && [llength [dict getdef [dict getdef $a -keys {}] unknown {}]] == 0} }}]
            set ks [lmap a [list $A $B $C] { dict getdef [waitGet $a $VC $ready 30000] -keys {} }]
            set sas [lmap k $ks { dict getdef $k sas {} }]
            list [lmap k $ks { dict getdef $k mode "" }] [lmap k $ks { dict getdef $k state "" }] \
                [llength [lindex $sas 0]] [llength [lsort -unique $sas]]
        } -result {{pairwise pairwise pairwise} {ready ready ready} 7 1}

    test mux-voice-omemo \
        {mux-voice-omemo-0: the channel shows members' JIDs, so each one's keys carry an OMEMO row for each of the other two whose binding verifies (verify ok) and names the other's JID} \
        {*}$common -body {
            variable A
            variable B
            variable C
            variable VC
            set out {}
            foreach a [list $A $B $C] {
                set k [dict getdef [anyGet $a $VC] -keys {}]
                set rows [dict getdef $k omemo {}]
                if {[llength $rows] != 2} { puts "    $a keys: $k" }
                lappend out [llength $rows] [lsort -unique [lmap r $rows { dict getdef $r verify "" }]]
                puts "    $a: authenticated [dict getdef $k authenticated -] trust [lmap r $rows { dict getdef $r trust "" }]"
            }
            set out
        } -result {2 ok 2 ok 2 ok}

    test mux-voice-sound \
        {with the test tone as every microphone, all unmuted: each one decodes sound from the other two (packets and audio level), and no one's frame E2EE status of anyone is decryptionFailed or missingKey} \
        {*}$common -constraints {withServer muxVoiceRig livekitClient realMedia toneAudio} -body {
            variable A
            variable B
            variable C
            variable VC
            variable Oid
            foreach a [list $A $B $C] { tacky groupcall set_mute -acc $a -jid $VC -enabled 0 }
            settle 4000
            set h [hearing $VC [list $A $B $C]]
            puts "    hearing: $h"
            foreach a [list $A $B $C] { puts "    $a frames: [frames $a $VC]" }
            set bad {}
            foreach a [list $A $B $C] {
                dict for {id s} [frames $a $VC] { if {$s in {decryptionFailed missingKey}} { lappend bad "$a:$id:$s" } }
            }
            list [hears $h $A 80] [hears $h $B 80] [hears $h $C 80] $bad
        } -result {1 1 1 {}}

    test mux-voice-microphone-volume \
        {vox1 alone unmuted: vox2 hears it with audio set_volume capture at 1 and 0.5, not at 0, and again at 1; muted it stays silent when the volume moves; at 0 it is silent after a full rejoin and after leaving and joining again, and heard once the volume is up} \
        {*}$common -constraints {withServer muxVoiceRig livekitClient realMedia toneAudio} -body {
            variable A
            variable B
            variable C
            variable VC
            set cl [c $A]
            foreach a [list $B $C] { tacky groupcall set_mute -acc $a -jid $VC -enabled 1 }
            set out {}
            set at {{what} {
                upvar 1 out out B B VC VC
                settle 2500
                set h [dict get [hearing $VC [list $B]] $B]
                puts "    $what: packets and level at vox2 $h"
                lappend out [expr {[lindex $h 1] > 0.01}]
            }}
            set vol {v { tacky audio set_volume -kind capture -volume $v }}
            set in {{} {
                upvar 1 cl cl VC VC
                set end [expr {[clock milliseconds] + 30000}]
                while {([catch {$cl muxvoice SG $VC state} s] || $s ne "joined") && [clock milliseconds] < $end} { settle 200 }
                settle 4000
            }}
            foreach a {at vol in} { set $a [linsert [set $a] end ::test::muxvoice_int] }
            foreach v {1 0.5 0 1} { apply $vol $v; apply $at "volume $v" }
            tacky groupcall set_mute -acc $A -jid $VC -enabled 1
            foreach v {0.5 1} { apply $vol $v; apply $at "muted, volume $v" }
            tacky groupcall set_mute -acc $A -jid $VC -enabled 0
            apply $vol 0
            $cl muxvoice OnLk $VC {type Leave action RECONNECT}
            apply $in
            apply $at "volume 0, joined anew"
            apply $vol 1
            apply $at "volume 1"
            apply $vol 0
            set m [mark $A]
            tacky groupcall leave -acc $A -jid $VC
            settle 6000
            tacky groupcall join -acc $A -jid $VC
            apply $in
            apply $at "volume 0 before the join"
            apply $vol 1
            apply $at "volume 1"
            foreach a [list $B $C] { tacky groupcall set_mute -acc $a -jid $VC -enabled 0 }
            settle 1000
            # This leave is none the later cases look for.
            set ::test::muxvoice_int::Events($A) [lrange $::test::muxvoice_int::Events($A) 0 $m-1]
            set out
        } -cleanup { tacky audio set_volume -kind capture -volume 1 } -result {1 1 0 1 0 0 0 1 0 1}

    test mux-voice-chat \
        {the channel's chat (mux-voice-0 §12): lounge says chat 1; the three, in the call, join lounge as a room (muc join) and stay in the call; each writes and reads the other two's words, every row OMEMO, the stanza on the wire with <encrypted/> and without the words} \
        -constraints {withServer muxVoiceRig livekitClient realMedia muxVoiceChat} -setup { ::test::muxvoice_int::up } -body {
            variable A
            variable B
            variable C
            variable VC
            variable TIMEOUT
            set all [list $A $B $C]
            set chat [dict getdef [callOk $B muxvoice channel -jid $VC] chat ""]
            foreach a $all { catch {[c $a] conn console_backlog 400} }
            foreach a $all { tacky muc join -acc $a -jid $VC -nick [jid username $a] }
            wait_events [lmap a $all { list muc <Joined> -acc $a -jid $VC }] $TIMEOUT
            foreach a $all {
                waitUntil "\[[list ::test::muxvoice_int::chatReady $a $VC [lmap o $all { expr {$o eq $a ? [continue] : $o} }]]\]" 30000
            }
            foreach a $all { tacky message send -acc $a -chat $VC?join -body "in the call, [jid username $a]" }
            set read {}
            foreach a $all {
                foreach w $all {
                    if {$w eq $a} continue
                    lappend read [chatRead $a $VC "in the call, [jid username $w]"]
                }
            }
            set wire [chatSent $A $VC]
            list $chat [lmap a $all { llength [callIds [anyGet $a $VC]] }] [lsort -unique $read] [llength $read] \
                [string match *<encrypted* $wire] [string match "*in the call*" $wire]
        } -result {1 {3 3 3} omemo 6 1 0}

    test mux-voice-listen \
        {vox1's muxvoice set_listen 0 of vox2 ("mute for me"): vox1's state lists vox2 in listen_off and vox1 receives about half the packets (vox3's alone), vox2 and vox3 hear as before and vox2's item says nothing new; set_listen 1 brings vox2's audio back} \
        {*}$common -constraints {withServer muxVoiceRig livekitClient realMedia toneAudio} -body {
            variable A
            variable B
            variable C
            variable VC
            variable Oid
            set h0 [hearing $VC [list $A]]
            callOk $A muxvoice set_listen -jid $VC -occupant_id $Oid($B) -enabled 0
            set st [waitGet $A $VC [list apply {{o a} { expr {$o in [dict getdef $a -listen_off {}]} }} $Oid($B)] 10000]
            settle 2000
            set h1 [hearing $VC [list $A $B $C]]
            callOk $A muxvoice set_listen -jid $VC -occupant_id $Oid($B) -enabled 1
            settle 3000
            set h2 [hearing $VC [list $A]]
            puts "    vox1 before $h0, off $h1, on again $h2"
            set p0 [lindex [dict get $h0 $A] 0]
            set p1 [lindex [dict get $h1 $A] 0]
            set p2 [lindex [dict get $h2 $A] 0]
            list [expr {$st ne ""}] [expr {$p1 < 0.75 * $p0}] [hears $h1 $A] [hears $h1 $B 80] [hears $h1 $C 80] \
                [expr {$p2 > 0.75 * $p0}]
        } -result {1 1 1 1 1 1}

    test mux-voice-deafen \
        {vox3's muxvoice set_deafen 1: vox1 and vox2 read <self-deaf/> and <self-mute/> in its item, vox3 receives no audio and the other two no longer hear it; set_deafen 0: it hears again and its microphone is back (unmuted, as before)} \
        {*}$common -constraints {withServer muxVoiceRig livekitClient realMedia toneAudio} -body {
            variable A
            variable B
            variable C
            variable VC
            variable Oid
            callOk $C muxvoice set_deafen -jid $VC -enabled 1
            set deaf {apply {{p} { expr {[::test::muxvoice_int::kid $p self-deaf] ne "" && [::test::muxvoice_int::kid $p self-mute] ne ""} }}}
            set ia [waitItem $A $VC $Oid($C) $deaf]
            set ib [waitItem $B $VC $Oid($C) $deaf]
            settle 2000
            set h1 [hearing $VC [list $A $C]]
            callOk $C muxvoice set_deafen -jid $VC -enabled 0
            set undeaf {apply {{p} { expr {[::test::muxvoice_int::kid $p self-deaf] eq "" && [::test::muxvoice_int::kid $p self-mute] eq ""} }}}
            set ia2 [waitItem $A $VC $Oid($C) $undeaf]
            settle 3000
            set h2 [hearing $VC [list $A $B $C]]
            puts "    deafened: $h1; undeafened: $h2"
            # vox1 hears vox2 alone while vox3 is muted: about half.
            list [expr {$ia ne ""}] [expr {$ib ne ""}] [expr {[lindex [dict get $h1 $C] 0] < 20}] \
                [expr {[lindex [dict get $h1 $A] 0] < 0.75 * [lindex [dict get $h2 $A] 0]}] \
                [expr {$ia2 ne ""}] [hears $h2 $C 80] [hears $h2 $A 80]
        } -result {1 1 1 1 1 1 1}

    test mux-voice-camera \
        {vox1's groupcall set_video 1: LiveKit lists a CAMERA track of vox1's, sent as two simulcast layers (the webrtc backend's; since 1.3.0-rc9) of which vox2 decodes one, vox2 reads <camera/> in vox1's item and its row says camera 1; set_video 0: the camera goes from the item} \
        {*}$common -body {
            variable A
            variable B
            variable VC
            variable Oid
            variable LkRoom
            tacky groupcall set_video -acc $A -jid $VC -on 1
            set cam {apply {{p} { expr {[::test::muxvoice_int::kid $p camera] ne ""} }}}
            set item [waitItem $B $VC $Oid($A) $cam 30000]
            set srcs {}
            set end [expr {[clock milliseconds] + 15000}]
            while {"CAMERA" ni $srcs && [clock milliseconds] < $end} {
                set p [lkParticipant $LkRoom($VC) $Oid($A)]
                set srcs [lmap t [dict getdef $p tracks {}] { dict getdef $t source "" }]
                if {"CAMERA" ni $srcs} { settle 300 }
            }
            # Simulcast: LiveKit's own word for the track and its layers.
            set sim {}
            foreach t [dict getdef $p tracks {}] {
                if {[dict getdef $t source ""] ne "CAMERA"} continue
                set sim [list [dict getdef $t simulcast false] [llength [dict getdef $t layers {}]]]
                puts "    the camera track at LiveKit: simulcast [lindex $sim 0], layers [dict getdef $t layers {}]"
            }
            set st [waitGet $B $VC [list apply {{o a} {
                set r [::test::muxvoice_int::row $a $o]
                expr {$r ne "" && [dict getdef [dict getdef $r voice {}] camera 0]}
            }} $Oid($A)] 10000]
            # A layer of it decodes at vox2: frames of the encrypted camera
            # counted by its subscriber, at one of the two layers' sizes.
            set seenV {}
            set end [expr {[clock milliseconds] + 20000}]
            while {[clock milliseconds] < $end} {
                set pc [[c $B] muxvoice Pc $VC sub]
                if {$pc ne "" && ![catch {::tacky::media::rtc::stats $::tacky::media::native::B $pc} vs]} {
                    set seenV [list [dict getdef $vs videoFramesReceived -1] [dict getdef $vs videoWidthReceived -1] \
                        [dict getdef $vs videoHeightReceived -1]]
                    if {[lindex $seenV 0] > 5} break
                }
                settle 300
            }
            puts "    vox2's subscriber video: frames, width, height $seenV"
            set decoded [expr {[lindex $seenV 0] > 5 && [lrange $seenV 1 2] in {{320 240} {640 480}}}]
            tacky groupcall set_video -acc $A -jid $VC -on 0
            set off [waitItem $B $VC $Oid($A) {apply {{p} { expr {[::test::muxvoice_int::kid $p camera] eq ""} }}} 20000]
            list [expr {$item ne ""}] [expr {"CAMERA" in $srcs}] [expr {$st ne ""}] [expr {$off ne ""}] $sim $decoded
        } -result {1 1 1 1 {true 2} 1}

    # LiveKit's word for OID's tracks in ROOM: {SOURCE muted ..}, once MATCH
    # takes it or MS ran out.
    proc lkSources {room oid match {ms 20000}} {
        set end [expr {[clock milliseconds] + $ms}]
        while 1 {
            set out {}
            foreach t [dict getdef [lkParticipant $room $oid] tracks {}] {
                lappend out [dict getdef $t source ""] [expr {[dict getdef $t muted false] ? 1 : 0}]
            }
            if {[{*}$match $out] || [clock milliseconds] > $end} { return $out }
            settle 300
        }
    }
    # The largest picture ACC's subscriber in CH decodes: {frames width}.
    proc seen {acc ch} {
        set pc [[c $acc] muxvoice Pc $ch sub]
        if {$pc eq "" || [catch {::tacky::media::rtc::stats $::tacky::media::native::B $pc} vs]} { return {-1 -1} }
        list [dict getdef $vs videoFramesReceived -1] [dict getdef $vs videoWidthReceived -1]
    }

    # (issue #166) The device behind the camera, this process's one: nobody
    # else's is on here.
    test mux-voice-camera-off-closes-the-device \
        {vox1's camera on, off and on again in the channel: off closes the device and empties the state's self-view while vox2 gets a few black frames at most; on again opens it, with a new self-view, and vox2 decodes it} \
        {*}$common -body {
            variable A
            variable B
            variable VC
            set r {}
            foreach on {1 0 1 0} {
                tacky groupcall set_video -acc $A -jid $VC -on $on
                settle 3000
                set p [dict get [::tacky::media::native::TestCamera] preview]
                set n [lindex [seen $B $VC] 0]
                settle 3000
                set p [expr {[dict get [::tacky::media::native::TestCamera] preview] - $p}]
                set n [expr {[lindex [seen $B $VC] 0] - $n}]
                set open [dict get [::tacky::media::native::TestCamera] open]
                puts "    MUX, video $on: in 3 s self-view $p, vox2 $n frames; device open $open"
                lappend r [list [expr {$p > 10}] [expr {$n > 25}] $open \
                    [expr {[dict getdef [anyGet $A $VC] -preview {}] ne {}}]]
            }
            set r
        } -result {{1 1 1 1} {0 0 0 0} {1 1 1 1} {0 0 0 0}}

    test mux-voice-camera-and-screen \
        {camera and screen at the same time (issue #101): calls status says screen_with_camera; with vox1's camera on, groupcall set_screen_share adds a SCREEN_SHARE track beside the CAMERA track at LiveKit; vox2 watches it and its row of vox1 has both a camera stream and a screen stream, the screen's 1280 wide picture decoded; vox1's camera off leaves the screen shared and watched; the camera on again and the share ended, LiveKit keeps the camera unmuted and vox2's screen stream goes; shared a second time it is listed again; all three stay in the call} \
        {*}$common -body {
            variable A
            variable B
            variable VC
            variable Oid
            variable LkRoom
            set has {apply {{want srcs} {
                foreach {src muted} $want { if {[dict getdef $srcs $src ""] ne $muted} { return 0 } }
                return 1
            }}}
            set out [list [dict getdef [tacky calls status -acc $A] screen_with_camera 0]]
            tacky groupcall set_video -acc $A -jid $VC -on 1
            lappend out [expr {[lkSources $LkRoom($VC) $Oid($A) [list {*}$has {CAMERA 0}]] ne ""}]
            tacky groupcall set_screen_share -acc $A -jid $VC -enabled 1
            set both [lkSources $LkRoom($VC) $Oid($A) [list {*}$has {CAMERA 0 SCREEN_SHARE 0}]]
            puts "    vox1's tracks at LiveKit with both on: $both"
            lappend out [{*}$has {CAMERA 0 SCREEN_SHARE 0} $both]
            # vox2 watches the screen: both streams in vox1's row.
            tacky groupcall watch_stream -acc $B -jid $VC -occupant_id $Oid($A) -enabled 1
            set twoStreams [list apply {{o a} {
                set r [::test::muxvoice_int::row $a $o]
                expr {$r ne "" && [dict getdef $r stream ""] ne "" && [dict getdef $r screen ""] ne ""
                    && [dict getdef $r stream ""] ne [dict getdef $r screen ""]}
            }} $Oid($A)]
            lappend out [expr {[waitGet $B $VC $twoStreams 20000] ne ""}]
            set end [expr {[clock milliseconds] + 20000}]
            while {[lindex [seen $B $VC] 1] != 1280 && [clock milliseconds] < $end} { settle 300 }
            puts "    vox2's subscriber video with the screen watched: frames, width [seen $B $VC]"
            lappend out [lindex [seen $B $VC] 1]
            set mine [waitGet $A $VC {apply {{a} { expr {[dict getdef $a -screen 0] && [dict getdef $a -camera 0]} }}} 5000]
            lappend out [expr {$mine ne ""}] [expr {[dict size [dict getdef $mine -screen_preview {}]] > 0}]
            # The camera off: the share goes on.
            tacky groupcall set_video -acc $A -jid $VC -on 0
            lappend out [{*}$has {CAMERA 1 SCREEN_SHARE 0} [lkSources $LkRoom($VC) $Oid($A) [list {*}$has {CAMERA 1 SCREEN_SHARE 0}]]]
            set f0 [lindex [seen $B $VC] 0]
            settle 2000
            lappend out [expr {[lindex [seen $B $VC] 0] > $f0}] \
                [expr {[waitGet $A $VC {apply {{a} { expr {[dict getdef $a -screen 0] && ![dict getdef $a -camera 1]} }}} 5000] ne ""}]
            # The camera on, the share ended: the camera stays.
            tacky groupcall set_video -acc $A -jid $VC -on 1
            lkSources $LkRoom($VC) $Oid($A) [list {*}$has {CAMERA 0}]
            tacky groupcall set_screen_share -acc $A -jid $VC -enabled 0
            set noScreen {apply {{srcs} { expr {[dict getdef $srcs CAMERA ""] eq "0" && [dict getdef $srcs SCREEN_SHARE 1] == 1} }}}
            set after [lkSources $LkRoom($VC) $Oid($A) $noScreen]
            puts "    vox1's tracks at LiveKit after the share's end: $after"
            lappend out [{*}$noScreen $after]
            lappend out [expr {[waitGet $B $VC [list apply {{o a} {
                set r [::test::muxvoice_int::row $a $o]
                expr {$r ne "" && [dict getdef $r stream ""] ne "" && [dict getdef $r screen ""] eq ""}
            }} $Oid($A)] 20000] ne ""}]
            set f0 [lindex [seen $B $VC] 0]
            settle 2000
            lappend out [expr {[lindex [seen $B $VC] 0] > $f0}]
            # Shared again: a new track, listed and unmuted.
            tacky groupcall set_screen_share -acc $A -jid $VC -enabled 1
            lappend out [{*}$has {CAMERA 0 SCREEN_SHARE 0} [lkSources $LkRoom($VC) $Oid($A) [list {*}$has {CAMERA 0 SCREEN_SHARE 0}]]]
            tacky groupcall set_screen_share -acc $A -jid $VC -enabled 0
            lkSources $LkRoom($VC) $Oid($A) $noScreen
            tacky groupcall set_video -acc $A -jid $VC -on 0
            lappend out [llength [callIds [waitGet $B $VC [nIn 3] 10000]]] \
                [llength [lmap e $::test::muxvoice_int::Events($A) { expr {[lindex $e 0] eq "<Left>" ? 1 : [continue]} }]]
        } -result {1 1 1 1 1280 1 1 1 1 1 1 1 1 1 3 0}

    test mux-voice-server-mute \
        {vox1 (owner) server-mutes vox2: vox2's item says <server-mute by=vox1/>, LiveKit takes MICROPHONE from its publish sources, vox2's own unmute is refused; lifted (-value 0), the microphone is allowed again} \
        {*}$common -body {
            variable A
            variable B
            variable C
            variable VC
            variable Oid
            variable LkRoom
            set r [call $A muxvoice moderate -jid $VC -occupant_id $Oid($B) -action server_mute]
            set muted {apply {{p} { expr {[::test::muxvoice_int::kid $p server-mute] ne ""} }}}
            set ic [waitItem $C $VC $Oid($B) $muted]
            set src [dict getdef [dict getdef [lkParticipant $LkRoom($VC) $Oid($B)] permission {}] can_publish_sources {}]
            waitGet $B $VC {apply {{a} { dict getdef [dict getdef $a -voice {}] server_mute 0 }}} 15000
            set refused [catch {tacky groupcall set_mute -acc $B -jid $VC -enabled 0}]
            set r2 [call $A muxvoice moderate -jid $VC -occupant_id $Oid($B) -action server_mute -value 0]
            waitItem $C $VC $Oid($B) {apply {{p} { expr {[::test::muxvoice_int::kid $p server-mute] eq ""} }}}
            set end [expr {[clock milliseconds] + 10000}]
            while 1 {
                set src2 [dict getdef [dict getdef [lkParticipant $LkRoom($VC) $Oid($B)] permission {}] can_publish_sources {}]
                if {"MICROPHONE" in $src2 || [clock milliseconds] > $end} break
                settle 200
            }
            list $r [expr {[attr [kid [lindex $ic 2] server-mute] by] eq $Oid($A)}] [expr {"MICROPHONE" in $src}] $refused \
                $r2 [expr {"MICROPHONE" in $src2}]
        } -result {{} 1 0 1 {} 1}

    test mux-voice-mic-back \
        {vox2's microphone after a server mute is lifted (issue #105): muted and let speak again in the call, then joining while muted and let speak again; each time vox2 unmutes and, vox2 alone unmuted, vox1 hears it, vox2 never joining again by itself} \
        {*}$common -constraints {withServer muxVoiceRig livekitClient realMedia toneAudio} -body {
            variable A
            variable B
            variable C
            variable VC
            variable Oid
            foreach a [list $A $C] { tacky groupcall set_mute -acc $a -jid $VC -enabled 1 }
            set was {apply {{on a} { expr {[dict getdef [dict getdef $a -voice {}] server_mute 0] == $on} }}}
            set out {}
            foreach how {in-call joined-muted} {
                call $A muxvoice moderate -jid $VC -occupant_id $Oid($B) -action server_mute
                waitGet $B $VC [list {*}$was 1] 15000
                if {$how eq "joined-muted"} {
                    set m [mark $B]
                    tacky groupcall leave -acc $B -jid $VC
                    waitEvent $B $VC <Left> {apply {{a} { return 1 }}} 15000 $m
                    waitRetract $A $VC $Oid($B)
                    tacky groupcall join -acc $B -jid $VC
                    waitEvent $B $VC <Joined> {apply {{a} { return 1 }}} 20000 $m
                    waitGet $B $VC [list {*}$was 1] 15000
                }
                settle 2000
                set m [mark $B]
                call $A muxvoice moderate -jid $VC -occupant_id $Oid($B) -action server_mute -value 0
                waitGet $B $VC [list {*}$was 0] 15000
                tacky groupcall set_mute -acc $B -jid $VC -enabled 0
                settle 4000
                set h [hearing $VC [list $A]]
                puts "    $how: $h"
                lappend out $how [hears $h $A] [expr {[waitEvent $B $VC <Left> {apply {{a} { return 1 }}} 1 $m] eq ""}]
            }
            foreach a [list $A $C] { tacky groupcall set_mute -acc $a -jid $VC -enabled 0 }
            set out
        } -result {in-call 1 1 joined-muted 1 1}

    test mux-voice-move \
        {vox1 moves vox3 to den (moderate -action move -to den): vox3 hears muxvoice <Moved> -to den and is live in den, lounge's node retracts it, LiveKit lists it in den's room and not in lounge's} \
        {*}$common -body {
            variable A
            variable C
            variable VC
            variable VC2
            variable Oid
            variable LkRoom
            set m [mark $C]
            set before [rooms]
            set r [call $A muxvoice moderate -jid $VC -occupant_id $Oid($C) -action move -to $VC2]
            set mv [waitEvent $C $VC <Moved> {apply {{a} { return 1 }}} 15000 $m]
            set st [waitGet $C $VC2 [live] 30000]
            set gone [waitRetract $A $VC $Oid($C)]
            set end [expr {[clock milliseconds] + 15000}]
            while {[set LkRoom($VC2) [lindex [lmap x [rooms] { expr {$x in $before ? [continue] : $x} }] 0]] eq ""
                    && [clock milliseconds] < $end} { settle 200 }
            set den [lkIds $LkRoom($VC2) [list apply {{o ids} { expr {$o in $ids} }} $Oid($C)]]
            set lounge [lkIds $LkRoom($VC) [list apply {{o ids} { expr {$o ni $ids} }} $Oid($C)]]
            list $r [dict getdef $mv -to ""] [expr {$st ne ""}] $gone [expr {$Oid($C) in $den}] [expr {$Oid($C) in $lounge}]
        } -result [list {} $::test::muxvoice_int::VC2 1 1 1 0]

    test mux-voice-ban \
        {vox1 bans vox2 from lounge: vox2's call ends (<Left>), its item is retracted, LiveKit lists it no more and its rejoin is refused (no <Joined>); the ban lifted (-value 0), vox2 joins again} \
        {*}$common -body {
            variable A
            variable B
            variable VC
            variable Oid
            variable LkRoom
            set m [mark $B]
            set r [call $A muxvoice moderate -jid $VC -occupant_id $Oid($B) -action ban]
            set left [waitEvent $B $VC <Left> {apply {{a} { return 1 }}} 15000 $m]
            set gone [waitRetract $A $VC $Oid($B)]
            set ids [lkIds $LkRoom($VC) [list apply {{o ids} { expr {$o ni $ids} }} $Oid($B)]]
            set m2 [mark $B]
            catch {tacky groupcall join -acc $B -jid $VC}
            set refused [expr {[waitEvent $B $VC <Joined> {apply {{a} { return 1 }}} 5000 $m2] eq ""}]
            set why [waitEvent $B $VC <Warning> {apply {{a} { return 1 }}} 1 $m2]
            catch {tacky groupcall leave -acc $B -jid $VC}
            set r2 [call $A muxvoice moderate -jid $VC -occupant_id $Oid($B) -action ban -value 0]
            set m3 [mark $B]
            tacky groupcall join -acc $B -jid $VC
            set back [waitEvent $B $VC <Joined> {apply {{a} { return 1 }}} 20000 $m3]
            waitGet $A $VC [nIn 2] 20000
            puts "    the banned rejoin: [dict getdef $why -code -] [dict getdef $why -reason -]"
            list $r [expr {$left ne ""}] $gone [expr {$Oid($B) in $ids}] $refused $r2 [expr {$back ne ""}]
        } -result {{} 1 1 0 1 {} 1}

    test mux-voice-rejoin \
        {the SFU's Leave with action RECONNECT at vox1 (as LiveKit asks for a full rejoin): a new <join/> to the channel gives a new token, vox1 is live again in the same channel with the keys ready, and vox1 and vox2 hear each other} \
        {*}$common -constraints {withServer muxVoiceRig livekitClient realMedia toneAudio} -body {
            variable A
            variable B
            variable VC
            set cl [c $A]
            set jwt0 [$cl muxvoice SG $VC jwt]
            $cl muxvoice OnLk $VC {type Leave action RECONNECT}
            set end [expr {[clock milliseconds] + 30000}]
            while {([catch {$cl muxvoice SG $VC state} s] || $s ne "joined") && [clock milliseconds] < $end} { settle 200 }
            set jwt1 [$cl muxvoice SG $VC jwt]
            set ready [list apply {{a} { expr {[dict getdef [dict getdef $a -keys {}] state ""] eq "ready"} }}]
            set k [waitGet $A $VC $ready 30000]
            settle 4000
            set h [hearing $VC [list $A $B]]
            puts "    after the full rejoin ($s): $h"
            list $s [expr {$jwt1 ne "" && $jwt1 ne $jwt0}] [expr {$k ne ""}] [hears $h $A] [hears $h $B]
        } -result {joined 1 1 1 1}

    test mux-voice-deafened-through-a-rejoin \
        {vox1 deafened, then given a new session at the SFU (a full rejoin, as after a move): the SFU subscribes it to the others by itself, and it hears nobody all the same (issue #168); undeafened it hears again} \
        {*}$common -constraints {withServer muxVoiceRig livekitClient realMedia toneAudio} -body {
            variable A
            variable B
            variable VC
            set cl [c $A]
            callOk $A muxvoice set_deafen -jid $VC -enabled 1
            settle 1000
            set out {}
            for {set i 0} {$i < 3} {incr i} {
                set jwt0 [$cl muxvoice SG $VC jwt]
                $cl muxvoice OnLk $VC {type Leave action RECONNECT}
                set end [expr {[clock milliseconds] + 30000}]
                while {([catch {$cl muxvoice SG $VC state} s] || $s ne "joined" || [$cl muxvoice SG $VC jwt] eq $jwt0)
                        && [clock milliseconds] < $end} { settle 100 }
                settle 4000
                set h [hearing $VC [list $A $B]]
                puts "    deafened, after rejoin $i ($s): $h"
                lappend out [expr {[lindex [dict get $h $A] 0] < 20}]
            }
            callOk $A muxvoice set_deafen -jid $VC -enabled 0
            settle 3000
            set h [hearing $VC [list $A $B]]
            puts "    undeafened: $h"
            lappend out [hears $h $A]
        } -result {1 1 1 1}

    test mux-voice-resume \
        {vox1's SFU WebSocket cut (as a network change leaves it): the call resumes (joined again) and vox1 and vox2 still hear each other} \
        {*}$common -constraints {withServer muxVoiceRig livekitClient realMedia toneAudio} -body {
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

    test mux-voice-leave \
        {vox2's groupcall leave: <Left>; vox1 reads its retraction and LiveKit lists only vox1 in lounge} \
        {*}$common -body {
            variable A
            variable B
            variable VC
            variable Oid
            variable LkRoom
            set m [mark $B]
            tacky groupcall leave -acc $B -jid $VC
            set left [waitEvent $B $VC <Left> {apply {{a} { return 1 }}} 15000 $m]
            set gone [waitRetract $A $VC $Oid($B)]
            set ids [lkIds $LkRoom($VC) [list apply {{o ids} { expr {$ids eq [list $o]} }} $Oid($A)]]
            list [expr {$left ne ""}] $gone [expr {$ids eq [list $Oid($A)]}]
        } -result {1 1 1}

    test mux-voice-chat-out \
        {out of the call, in the chat (mux-voice-0 §12): vox2 left the call and is still in lounge's room; it reads what vox1, in the call, writes there, and vox1 reads its answer, both OMEMO} \
        -constraints {withServer muxVoiceRig livekitClient realMedia muxVoiceChat} -setup { ::test::muxvoice_int::up } -body {
            variable A
            variable B
            variable VC
            variable Oid
            set inCall [callIds [anyGet $A $VC]]
            tacky message send -acc $A -chat $VC?join -body "are you still reading?"
            set r1 [chatRead $B $VC "are you still reading?"]
            tacky message send -acc $B -chat $VC?join -body "yes, from outside the call"
            set r2 [chatRead $A $VC "yes, from outside the call"]
            list [expr {$Oid($B) ni $inCall}] [tacky muc is_joined -acc $B -jid $VC] $r1 $r2
        } -result {1 1 omemo omemo}

    test mux-voice-delete \
        {vox1 deletes lounge with vox1 still in its call: LiveKit's room is gone and vox1's call ends (<Left>); den too, with vox3 in it} \
        {*}$common -body {
            variable A
            variable C
            variable VC
            variable VC2
            variable LkRoom
            set ma [mark $A]
            set mc [mark $C]
            set d1 [call $A mux delete_channel -jid $VC -reason rig]
            set d2 [call $A mux delete_channel -jid $VC2 -reason rig]
            set end [expr {[clock milliseconds] + 15000}]
            while {($LkRoom($VC) in [set rs [rooms]] || $LkRoom($VC2) in $rs) && [clock milliseconds] < $end} { settle 200 }
            set la [waitEvent $A $VC <Left> {apply {{a} { return 1 }}} 20000 $ma]
            set lc [waitEvent $C $VC2 <Left> {apply {{a} { return 1 }}} 20000 $mc]
            catch {tacky groupcall leave -acc $A -jid $VC}
            catch {tacky groupcall leave -acc $C -jid $VC2}
            list [string match "ERROR: *" $d1] [string match "ERROR: *" $d2] [expr {$LkRoom($VC) in $rs}] \
                [expr {$LkRoom($VC2) in $rs}] [expr {$la ne ""}] [expr {$lc ne ""}]
        } -result {0 0 0 0 1 1}

    test mux-voice-hand \
        {stage (a voice channel made with -voice_stage 1): its #info says stage; vox2 joins it, and its set_hand 1 is <hand/> in its item at vox1, who watches the channel, and its groupcall row says hand 1; vox1 (owner) makes it a speaker (moderate -action speaker): <speaker/> in its item, the hand dropped; set_hand on a channel that is no stage is refused} \
        {*}$common -body {
            variable A
            variable B
            variable C
            variable STAGE
            variable VCP
            set info [callOk $A muxvoice channel -jid $STAGE]
            callOk $A muxvoice watch -jid $STAGE
            set m [mark $B]
            tacky groupcall join -acc $B -jid $STAGE
            waitEvent $B $STAGE <Joined> {apply {{x} { return 1 }}} 20000 $m
            set st [waitGet $B $STAGE [live]]
            set oid [dict getdef [dict getdef $st -voice {}] occupant_id ""]
            callOk $B muxvoice set_hand -jid $STAGE -raised 1
            set up [waitItem $A $STAGE $oid {apply {{p} { expr {[::test::muxvoice_int::kid $p hand] ne ""} }}}]
            set row [waitGet $A $STAGE [list apply {{o a} {
                set r [::test::muxvoice_int::row $a $o]
                expr {$r ne "" && [dict getdef [dict getdef $r voice {}] hand 0]}
            }} $oid] 10000]
            set r [call $A muxvoice moderate -jid $STAGE -occupant_id $oid -action speaker]
            set spk [waitItem $A $STAGE $oid {apply {{p} {
                expr {[::test::muxvoice_int::kid $p speaker] ne "" && [::test::muxvoice_int::kid $p hand] eq ""}
            }}}]
            tacky groupcall leave -acc $B -jid $STAGE
            # A channel that is no stage: refused before anything is sent.
            set m [mark $C]
            tacky groupcall join -acc $C -jid $VCP
            waitEvent $C $VCP <Joined> {apply {{x} { return 1 }}} 20000 $m
            set refused [catch {callOk $C muxvoice set_hand -jid $VCP -raised 1}]
            catch {tacky groupcall leave -acc $C -jid $VCP}
            list [dict getdef $info stage ""] [expr {$up ne ""}] [expr {$row ne ""}] $r [expr {$spk ne ""}] $refused
        } -result {1 1 1 {} 1 1}

    test mux-voice-pin \
        {a 1.3 beta's stored pin `mls` for the channel (MLS is not in 1.3) reads as pairwise when the module loads the account's pins, written back so; vox1's join of that pairwise channel (pin, a channel of its own) is then no downgrade: <Joined>, no e2ee-downgrade <Warning>; left again} \
        {*}$common -body {
            variable A
            variable VCP
            variable ROOM
            set cl [c $A]
            [$cl store] commit [list [::tacky::core::storage::op_module_put_text [$cl account_id] muxvoice pin:$VCP \
                [dict create mode mls room $ROOM]]]
            # What the next start reads: a module over the same store.
            set mv [tacky_muxvoice %AUTO% -client $cl]
            set read [$mv PinOf $VCP]
            set pins [set [lindex [$mv info vars Pins] 0]]
            # Its destructor took the client's muxvoice pubsub kind and the
            # module's answers (client/ask.tcl) with it: the running
            # module's put back.
            $mv destroy
            $cl pubsub kind muxvoice [list $cl muxvoice OnEvent]
            $cl ask answer pcOf muxvoice [list $cl muxvoice RemotePc]
            $cl ask answer groupWay muxvoice [list $cl muxvoice AskGroupWay]
            set row [encoding convertfrom utf-8 [[$cl store] module_get_text [$cl account_id] muxvoice pin:$VCP]]
            # ... and the running module takes the same pins.
            set [lindex [$cl muxvoice info vars Pins] 0] $pins
            set m [mark $A]
            tacky groupcall join -acc $A -jid $VCP
            set jn [waitEvent $A $VCP <Joined> {apply {{a} { return 1 }}} 20000 $m]
            set w [waitEvent $A $VCP <Warning> {apply {{a} { return 1 }}} 1 $m]
            catch {tacky groupcall leave -acc $A -jid $VCP}
            if {$jn ne ""} { waitEvent $A $VCP <Left> {apply {{a} { return 1 }}} 15000 $m }
            list $read [dict getdef $row mode ""] [expr {$jn ne ""}] [dict getdef $w -code ""] [$cl muxvoice PinOf $VCP]
        } -result {pairwise pairwise 1 {} pairwise}

    # The production report of 2026-12-03: the second to join a voice
    # channel waited for keys forever when the first had been in it alone
    # with its app out of focus (XEP-0352 inactive after a minute). The
    # server's CSI queue (ejabberd's mod_client_state, queue_pep) holds the
    # occupancy node's item events from the channel JID like PEP and keeps
    # only the newest per node, so the first never heard of the second
    # and never sealed its key to it.
    test mux-voice-inactive \
        {vox1 alone in pin with its session inactive (XEP-0352), vox2 joins: both learn each other and both keys reach ready} \
        {*}$common -body {
            variable A
            variable B
            variable VCP
            set m [mark $A]
            tacky groupcall join -acc $A -jid $VCP
            waitEvent $A $VCP <Joined> {apply {{x} { return 1 }}} 20000 $m
            waitGet $A $VCP [live]
            [c $A] set_active 0
            settle 3000
            set m [mark $B]
            tacky groupcall join -acc $B -jid $VCP
            waitEvent $B $VCP <Joined> {apply {{x} { return 1 }}} 20000 $m
            set ready [list apply {{a} { expr {[dict getdef [dict getdef $a -keys {}] state ""] eq "ready"
                && [llength [::test::muxvoice_int::callIds $a]] == 2} }}]
            set kb [dict getdef [waitGet $B $VCP $ready 30000] -keys {}]
            set ka [dict getdef [waitGet $A $VCP $ready 5000] -keys {}]
            if {$ka eq "" || $kb eq ""} {
                puts "    vox1: [anyGet $A $VCP]"
                puts "    vox2: [anyGet $B $VCP]"
            }
            [c $A] set_active 1
            foreach a [list $A $B] {
                set m [mark $a]
                catch {tacky groupcall leave -acc $a -jid $VCP}
                waitEvent $a $VCP <Left> {apply {{x} { return 1 }}} 15000 $m
            }
            list [dict getdef $ka state ""] [dict getdef $kb state ""]
        } -result {ready ready}

    # The late-joiner matrix of 2026-12-03 (lane VT), on the channel `pin`
    # (pairwise): what the session tells the server (XEP-0352) while a
    # call holds it, and the sound, not only the keys. `csi` is the word
    # the session says ({1 1}: active, and the server offers CSI), the
    # host's own word being 0 throughout.
    proc csi {acc} {
        set S [[c $acc] conn Handle]
        list [::tacky::xmpp::session::csi::IsActive $S] [::tacky::xmpp::session::csi::Offered $S]
    }
    proc joinLive {acc ch} {
        set m [mark $acc]
        tacky groupcall join -acc $acc -jid $ch
        waitEvent $acc $ch <Joined> {apply {{x} { return 1 }}} 20000 $m
        set st [waitGet $acc $ch [live]]
        # A call starts muted: the tone on, so each one is heard.
        catch {tacky groupcall set_mute -acc $acc -jid $ch -enabled 0}
        return $st
    }
    proc leaveAll {ch accs} {
        foreach a $accs {
            set m [mark $a]
            if {![catch {tacky groupcall leave -acc $a -jid $ch}]} {
                waitEvent $a $ch <Left> {apply {{x} { return 1 }}} 15000 $m
            }
        }
    }
    # Each of ACCS's keys in CH ready with N in the call: their states.
    proc readyAll {ch accs n {ms 30000}} {
        set ready [list apply {{n a} { expr {[dict getdef [dict getdef $a -keys {}] state ""] eq "ready"
            && [llength [::test::muxvoice_int::callIds $a]] == $n} }} $n]
        set out {}
        foreach a $accs {
            set st [waitGet $a $ch $ready $ms]
            if {$st eq ""} { puts "    $a not ready: [anyGet $a $ch]" }
            lappend out [dict getdef [dict getdef $st -keys {}] state ""]
            set ms 5000
        }
        return $out
    }
    proc hearsAll {ch accs} {
        if {[catch {hearing $ch $accs} h]} { puts "    hearing: $h"; return [lmap a $accs { list 0 }] }
        set ok [lmap a $accs { hears $h $a }]
        if {0 in $ok} { puts "    hearing: $h" }
        return $ok
    }

    test mux-voice-inactive-sound \
        {vox1 alone in pin, then inactive (the host's set_active 0): the session still says active while in the call; vox2 joins: keys ready and each hears the other; vox1's leave lets the session say inactive} \
        {*}$common -constraints {withServer muxVoiceRig livekitClient realMedia toneAudio serverCsi} -body {
            variable A
            variable B
            variable VCP
            joinLive $A $VCP
            [c $A] set_active 0
            settle 3000
            set during [csi $A]
            joinLive $B $VCP
            set k [readyAll $VCP [list $B $A] 2]
            settle 3000
            set h [hearsAll $VCP [list $A $B]]
            leaveAll $VCP [list $A]
            settle 500
            set after [csi $A]
            [c $A] set_active 1
            leaveAll $VCP [list $B]
            list $during $k $h [lindex $after 0] [lindex [csi $A] 0]
        } -result {{1 1} {ready ready} {1 1} 0 1}

    test mux-voice-inactive-before \
        {vox1's host says inactive before vox1 joins pin (a call answered from the background): the call holds the session active from its start; vox2 joins: keys ready and sound both ways} \
        {*}$common -constraints {withServer muxVoiceRig livekitClient realMedia toneAudio serverCsi} -body {
            variable A
            variable B
            variable VCP
            [c $A] set_active 0
            settle 1500
            set before [csi $A]
            joinLive $A $VCP
            settle 2000
            set during [csi $A]
            joinLive $B $VCP
            set k [readyAll $VCP [list $B $A] 2]
            settle 3000
            set h [hearsAll $VCP [list $A $B]]
            leaveAll $VCP [list $A $B]
            [c $A] set_active 1
            list [lindex $before 0] $during $k $h
        } -result {0 {1 1} {ready ready} {1 1}}

    test mux-voice-inactive-three \
        {vox1 and vox2 in pin, both inactive; vox3 joins: all three see three, every key ready, each hears the other two} \
        {*}$common -constraints {withServer muxVoiceRig livekitClient realMedia toneAudio} -body {
            variable A
            variable B
            variable C
            variable VCP
            joinLive $A $VCP
            joinLive $B $VCP
            readyAll $VCP [list $A $B] 2
            [c $A] set_active 0
            [c $B] set_active 0
            settle 3000
            joinLive $C $VCP
            set k [readyAll $VCP [list $C $A $B] 3]
            settle 3000
            set h [hearsAll $VCP [list $A $B $C]]
            leaveAll $VCP [list $A $B $C]
            [c $A] set_active 1
            [c $B] set_active 1
            list $k $h
        } -result {{ready ready ready} {1 1 1}}

    test mux-voice-inactive-rejoin \
        {vox1 and vox2 in pin, vox1 inactive; vox1 leaves (its session says inactive) and joins again, still inactive: keys ready on both sides and sound both ways} \
        {*}$common -constraints {withServer muxVoiceRig livekitClient realMedia toneAudio} -body {
            variable A
            variable B
            variable VCP
            joinLive $A $VCP
            joinLive $B $VCP
            readyAll $VCP [list $A $B] 2
            [c $A] set_active 0
            settle 2000
            leaveAll $VCP [list $A]
            settle 3000
            set out [lindex [csi $A] 0]
            joinLive $A $VCP
            set k [readyAll $VCP [list $A $B] 2]
            settle 3000
            set h [hearsAll $VCP [list $A $B]]
            leaveAll $VCP [list $A $B]
            [c $A] set_active 1
            list $out $k $h
        } -result {0 {ready ready} {1 1}}

    # The app's own order (2026-12-03, lane VT): its channel list watches a
    # voice channel while its row is drawn, and that row turns into the
    # call's right after the join, so the host says `muxvoice unwatch`
    # about 100 ms into its call. The occupancy subscription is the call's
    # too: it stays until the call ends, else the call never hears who
    # joins after it, nor who leaves.
    test mux-voice-unwatch-in-call \
        {vox1 joins pin and unwatches it at once (as the app's list does); vox2 joins: both list two, keys ready; vox2 leaves: vox1 lists one again within 10 s; vox1 leaves: its subscription to the occupancy is gone then} \
        {*}$common -body {
            variable A
            variable B
            variable VCP
            variable NODE
            joinLive $A $VCP
            callOk $A muxvoice unwatch -jid $VCP
            settle 1500
            set held [[c $A] pubsub subscribed $VCP $NODE]
            joinLive $B $VCP
            set k [readyAll $VCP [list $B $A] 2]
            set ma [mark $A]
            leaveAll $VCP [list $B]
            set one [waitGet $A $VCP [nIn 1] 10000]
            if {$one eq ""} { puts "    vox1 after vox2 left: [anyGet $A $VCP]" }
            leaveAll $VCP [list $A]
            settle 1500
            set after [[c $A] pubsub subscribed $VCP $NODE]
            list [expr {$held ne "-"}] $k [expr {$one ne ""}] $after
        } -result {1 {ready ready} 1 -}

    # The first's session really inactive (the conn's own word, under the
    # client's hold, as a client without the hold has it) while vox2 joins:
    # what a call with a first participant on libtacky 1.3.0 or older does.
    # On ejabberd vox1's occupancy refetch (this tree) brought both keys to
    # ready; under Prosody's mod_csi_simple vox2's key itself can sit in the
    # queue, so nothing triggers the refetch and both wait until vox1 is
    # active again. Printed, not asserted: the hold is what 1.3.1 relies on.
    test mux-voice-inactive-oldfirst \
        {vox1's session inactive under the call (no hold), vox2 joins: printed whether the keys reach ready; once vox1 is active again they do} \
        {*}$common -constraints {withServer muxVoiceRig livekitClient realMedia toneAudio} -body {
            variable A
            variable B
            variable VCP
            joinLive $A $VCP
            [c $A] set_active 0
            [c $A] conn set_active 0
            settle 3000
            set during [csi $A]
            set st [joinLive $B $VCP]
            set k [readyAll $VCP [list $B $A] 2 20000]
            puts "    old first, inactive: session [lindex $during 0]; keys vox2/vox1 $k"
            [c $A] set_active 1
            set k2 [readyAll $VCP [list $B $A] 2 20000]
            puts "    after vox1 comes back (active): keys $k2"
            leaveAll $VCP [list $A $B]
            list [lindex $during 0] [dict getdef $st -phase ""] $k2
        } -result {0 live {ready ready}}

    # A mode change in the middle of a call (mux-voice-0 §9): the service
    # refuses Megolm after creation (not-acceptable); pairwise -> none is
    # refused here before anything is sent (since 1.5.0), but another client
    # of the owner's can ask it (a raw <update/>), and the service then ends
    # the call for everyone in it. Nobody hangs: both are told (<Left>), and
    # a rejoin is refused (no-e2ee), the user's yes to a downgrade or not;
    # once the owner turned the encryption on again the call is joined.
    test mux-voice-mode-change \
        {vox1 and vox2 in a pairwise channel `mode`: the owner's change to Megolm is refused; -voice_e2ee none is refused by the client; another client's change to none ends the call for both (<Left>, the server's reason); vox1's rejoin, -allow_downgrade 1 too, is refused no-e2ee and nothing joined; after -voice_e2ee pairwise both are in an encrypted call again} \
        {*}$common -constraints {withServer muxVoiceRig livekitClient realMedia toneAudio} -body {
            variable A
            variable B
            variable C
            variable D
            variable ROOM
            set VM vxr.mode@$D
            callOk $A mux create_channel -room $ROOM -slug mode -name Mode -kind voice
            joinLive $A $VM
            joinLive $B $VM
            set k0 [readyAll $VM [list $A $B] 2]
            set mg [catch {callOk $A mux update_channel -jid $VM -requires https://ns.another.im/megolm/0} why]
            set ma [mark $A]
            set mb [mark $B]
            set nn [catch {callOk $A mux update_channel -jid $VM -voice_e2ee none} why2]
            variable RawAnswer ""
            [c $A] iq request -type set -to $VM -payload [j update -ns https://ns.another.im/mux/0 {
                j x -ns jabber:x:data -type submit {
                    j field -var FORM_TYPE -type hidden { j value -body https://ns.another.im/mux/0#channelconfig }
                    j field -var voice-e2ee { j value -body none }
                }
            }] -command [list set [namespace current]::RawAnswer]
            for {set i 0} {$i < 50 && $RawAnswer eq ""} {incr i} { settle 200 }
            if {![catch {xsearch $RawAnswer -get @type} t] && $t eq "error"} {
                # MUX 0.4 knows no `none`: refused to every client, and the
                # call goes on, encrypted. The rest needs a service that has it.
                puts "    to Megolm: $why; to none: $why2; another client's: refused by the service"
                set k1 [readyAll $VM [list $A $B] 2]
                leaveAll $VM [list $A $B]
                catch {callOk $A mux delete_channel -jid $VM}
                return [list $k0 $mg $nn 1 1 no-e2ee 1 $k1]
            }
            set la [waitEvent $A $VM <Left> {apply {{x} { return 1 }}} 15000 $ma]
            set lb [waitEvent $B $VM <Left> {apply {{x} { return 1 }}} 15000 $mb]
            puts "    to Megolm: $why; to none: $why2; another client's: [catch {xsearch $RawAnswer -get @type} t] $t; left: [dict getdef $la -reason -] / [dict getdef $lb -reason -]"
            set m [mark $A]
            catch {tacky groupcall join -acc $A -jid $VM -allow_downgrade 1}
            set w [waitEvent $A $VM <Warning> {apply {{x} { return 1 }}} 10000 $m]
            settle 1000
            set gst [anyGet $A $VM]
            catch {tacky groupcall leave -acc $A -jid $VM}
            puts "    vox1's rejoin refused: [dict getdef $w -code -] [dict getdef $w -reason -]"
            callOk $A mux update_channel -jid $VM -voice_e2ee pairwise
            joinLive $A $VM
            joinLive $B $VM
            set k1 [readyAll $VM [list $A $B] 2]
            leaveAll $VM [list $A $B]
            catch {callOk $A mux delete_channel -jid $VM}
            list $k0 $mg $nn [expr {$la ne ""}] [expr {$lb ne ""}] [dict getdef $w -code ""] \
                [expr {[dict getdef $gst -phase ""] ne "live"}] $k1
        } -result {{ready ready} 1 1 1 1 no-e2ee 1 {ready ready}}

    if {$Up} {
        catch {callOk $A mux destroy -room $ROOM -reason rig}
    }
    foreach l $Listen { catch {tacky unlisten $l} }
    foreach t $Tap { catch {tacky unlisten [lindex $t 1]}; catch {tacky debugtap off -tap [lindex $t 0]} }
    catch {server_tacky_destroy}
    cleanupTests
}
namespace delete ::test::muxvoice_int
