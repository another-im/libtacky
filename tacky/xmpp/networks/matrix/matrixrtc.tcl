# tacky_matrixrtc - MatrixRTC calls (MSC4143: Element Call, Element X) in
# the chats with Matrix users and rooms through a gateway that speaks
# https://ns.another.im/matrix-rtc/0 (docs/protocol/matrix-rtc-0.md) beside
# https://ns.another.im/megolm/0 (matrixgateway.tcl). A MatrixRTC call is a group call to
# the host: `groupcall start|join|leave|decline|set_video|set_mute|set_screen_share|watch_stream|set_deafen|set_listen|status|
# participants|list|in_call|get` on a Matrix chat come here (groupcall.tcl
# routes them by Way), and the groupcall events carry `-kind
# matrixrtc` and the call's `-focus`. The call's id (`-jid`) is the chat's
# bare JID: the peer's u%srv@G for a DM, the room's !id%srv@G for a room.
#
# Who does what. Each participant publishes a membership event in the
# Matrix room, learns the others' and their SFU (the "focus"), gets a
# LiveKit token, talks to the SFU over one WebSocket and two
# PeerConnections, and encrypts every media frame with a key of its own,
# handed to the others over Olm to-device messages. This module does the
# Matrix half: the membership (both generations, read and written), the
# focus, the token, the ring, the key policy's actions, the rows and the
# host's events. The SFU half (the WebSocket, the session, the two pcs,
# the tracks, mute, camera, screen share, speakers, <State>) is livekit.tcl's
# engine, expanded here (livekit_engine) and shared with muxvoice.tcl's
# voice channels, this module answering its hooks (the members, the frame
# E2EE, the key policy's tick, the leave). The native half is
# tacky::matrixrtc (the LiveKit client's binding ext/livekit under that
# name, over the crate tacky-livekit): the LiveKit signalling codec and
# state machine (`session`), the frame cryptor and key ring (`cryptor`) and
# the key policy (`policy`), driven from here; the SFU's WebSocket is
# tacky::core::net::ws, the PeerConnections tacky::media's. The frames are
# encrypted through tacky::media::e2ee (media_e2ee.tcl) on every backend:
# the cryptor's frame function on the pcs where the backend takes one
# (`transform`, media ABI 1.6; the cryptor handed in through Cryptor
# below), the backend's own LiveKit-format cryptor fed our keys where it
# has one instead (`cryptor`: a host app, the page), and no call where it
# has neither. Every call into the native parts goes through one method
# each (Lk, WsConnect, Media), the seam the native lanes meet.
#
# Session states, one session per chat (the room's `m.call` slot):
#   joining    the room asked for its encryption where it is not known (no
#              call of ours in a room without, code room-unencrypted), its
#              call state read, the focus chosen, our delayed leave and
#              membership sent, the token fetched
#   connecting the SFU's WebSocket open, waiting for its JoinResponse
#   joined     in the call
#   resuming   the WebSocket dropped; reconnecting with the session's sid
#              after a growing back-off (RESUME_DELAYS_MS), leaving once
#              RESUME_BUDGET_MS since the drop would be spent
#   leaving    our leave sent, everything closed
#
# Membership (MembersOf). Generation A (org.matrix.msc3401.call.member,
# state, state key _<mxid>_<device>) is live until created_ts + expires;
# generation B (m.rtc.member, sticky) while its stickiness lasts and its
# slot is open. Both are merged on (user, device), the newer event
# winning. A <state/> whose owner check fails (OwnerOk: the state key's
# user, or member.user_id, is not the sender; sticky_key is not member.id)
# is dropped, and so is one whose sender is not the chat's gateway.
#
# Keys (RunKeyActions, OnKey). The policy (tacky::matrixrtc policy) says
# when to make a key, whom to send which, and when to use it; this module
# draws the key (tacky::crypto random 32), sets it in the cryptor and
# sends it Olm-encrypted through the matrix module (SendOlm) to every
# device of every live member, a blocked one left out. A key is taken only
# from an Olm message (encryption/olm's OlmSays, by the bridge: one in the
# clear never reaches us), for a room we are in a call in, from a live member,
# claiming the Olm-authenticated device. Keys are in memory only.
#
# Ring (OnNotification). A ring from a live member while we are not in the
# call is the chat's call-invite row (XEP-0482's shape: kind call, room
# the chat's bare JID, id <room_id>#m.call) and groupcall <Invited>; its
# lifetime running out makes it missed, the call ending (no live member
# left) ended, our joining joined, our decline declined (and the room told
# with MSC4310's decline of the ring, SendDecline). A decline of our own
# ring (OnDecline) ends our call in a DM and marks the member in a room. A
# legacy call (m.call.*) and a MatrixRTC call crossing in one DM: the first
# rings and the second is turned away (Crossing, Busy; matrixcall.tcl's
# Invited for the legacy side), except that our own unanswered legacy call
# gives way to the peer's MatrixRTC call, which is joined.
#
# Storage: module_state rows (module `matrixrtc`) `rtc/<room>/<slot>` =
# {member_id delay_id key_index joined_ts} while in a call, so the next
# start fires the delayed leave a crash left behind (OnReady). No secret is
# stored; keys and tokens live in memory for the call.
#
# Settings (installation): `matrix_rtc_private_focus` 1 lets a focus and
# the JWT service be on a private or loopback address (a test rig), still
# over https and wss (tacky::http has no plain http off this machine);
# unset is 0.
#
# Internal (client.tcl's message chain, matrixgateway.tcl, groupcall.tcl):
#   OnMessage STANZA       1 for the gateway's <state/> message, taken
#   OnKey SENDER DEV C     an Olm io.element.call.encryption_keys
#   OnRoomEvent CHAT ROOM F TYPE CONTENT CTX   a ring or a decline opened
#                          out of Megolm (matrixgateway.tcl CallEvent)
#   Handles JID            1 when groupcall's verbs on JID are ours
#   Liveness JID           whether anyone is in the chat's call
#   OnSetting KEY VALUE    olm_enabled
#   Advertise              our caps feature again (matrixgateway.tcl)
#   Start JoinVerb LeaveVerb Decline SetVideo SetMute SetScreenShare Status
#   Participants List InCall LiveCount Get WatchStream Deafen Listen
#                          groupcall's start, join, leave, decline,
#                          set_video, set_mute, set_screen_share, status,
#                          participants, list, in_call, get, watch_stream,
#                          set_deafen and set_listen for a Matrix chat
#   Busy CHAT Crossed JID WHY   matrixcall.tcl's side of a legacy call
#                          crossing a MatrixRTC one in a DM
#
# Inert without tacky::matrixrtc (no feature advertised, `start` and `join`
# refuse); without tacky::core::net::ws a join fails with <Left>.

namespace eval ::tacky::xmpp::client::matrixrtc {
    variable NS https://ns.another.im/matrix-rtc/0
    variable MODULE matrixrtc
    variable NS_STANZAS urn:ietf:params:xml:ns:xmpp-stanzas
    variable T_MEMBER_A org.matrix.msc3401.call.member
    variable T_MEMBER_B {org.matrix.msc4143.rtc.member m.rtc.member}
    variable T_SLOT {org.matrix.msc4143.rtc.slot m.rtc.slot}
    variable T_NOTIFY {org.matrix.msc4075.rtc.notification m.rtc.notification
                       org.matrix.msc4075.call.notify m.call.notify}
    variable T_DECLINE org.matrix.msc4310.rtc.decline
    # What we write: the unstable names Element reads today.
    variable W_MEMBER_B org.matrix.msc4143.rtc.member
    variable W_SLOT org.matrix.msc4143.rtc.slot
    variable W_NOTIFY org.matrix.msc4075.rtc.notification
    variable W_KEY io.element.call.encryption_keys
    variable KEY_TYPES {io.element.call.encryption_keys m.rtc.encryption_key}
    variable APP m.call
    # Generation B's slot id of the room-wide call.
    variable SLOT m.call#ROOM
    # Generation A: a membership's life when it names none (js-sdk's
    # DEFAULT_EXPIRE_DURATION), and how long before its end ours is sent
    # again (delayed leave or not).
    variable EXPIRES_MS 14400000
    # A membership's created_ts is taken within this of its event's
    # server time (the sender's clock may be off), and no membership lives
    # past EXPIRES_MS from its event: a member's own figures name neither
    # the oldest member (whose focus is chosen) nor a life without end.
    variable CLOCK_SLACK_MS 300000
    variable REFRESH_HEADROOM_MS 5000
    # The delayed leave (js-sdk's defaults): its delay, and how often it is
    # pushed back.
    variable DELAY_MS 8000
    variable RESTART_MS 5000
    # Generation B: the stickiness asked (MSC4354 clamps to an hour).
    variable STICKY_MS 3600000
    # Our ring's lifetime, and the clock slack a ring's deadline gets.
    variable RING_LIFETIME_MS 30000
    variable RING_SLACK_MS 20000
    # A ring without a lifetime rings this long, and none longer than
    # RING_MAX_MS.
    variable RING_DEFAULT_MS 30000
    variable RING_MAX_MS 120000
    # Generation B events kept per chat: a membership whose stickiness ran
    # out an hour ago is dropped, and at most EV_MAX are kept (the oldest
    # received go first).
    variable EV_MAX 1024
    # The JWT service: deadline and answer size.
    variable HTTP_TIMEOUT_MS 10000
    variable HTTP_MAX 16384
    # The SFU: how long a WebSocket may take; a drop resumed after each of
    # these delays in turn (the last repeated; LiveKit's own client backs
    # off alike), until the next try would pass the budget since the drop.
    variable WS_TIMEOUT_MS 10000
    variable RESUME_DELAYS_MS {500 1000 2000 4000 7000}
    variable RESUME_BUDGET_MS 30000
    # Our own echo, when the room id of a new DM is only learnt from it.
    variable ECHO_WAIT_MS 10000
    # A room we are not in yet, its join on its way: how long and how often
    # it is asked about for a call in it.
    variable ROOM_WAIT_MS 15000
    variable ROOM_ASK_MS 500
    # The tick: the session's pings and the policy's use-delay.
    variable TICK_MS 1000
    variable PROTOCOL 17
    # A subscribed track that comes before its participant's
    # ParticipantUpdate or Matrix membership: held this long, at most
    # HOLD_MAX of them, and played once both are there (never otherwise).
    variable HOLD_MS 10000
    variable HOLD_MAX 32
    # Our cryptor's view of a participant's frames (transform mode): a
    # bound track whose participant's key has not come in this long is
    # missingKey, as a host's cryptor says; and our key is sent again to a
    # participant whose frames went bad at most once in RESEND_MS.
    # A member's keys are kept this long after their membership ended, for
    # one whose membership lapsed and comes back (livekit.tcl GoneKeep).
    variable GONE_KEYS_MS 60000
    # A key that came before its sender's membership is held this long for
    # it, at most EARLY_KEYS of them in a call.
    variable EARLY_KEY_MS 60000
    variable EARLY_KEYS 64
    variable KEY_WAIT_MS 10000
    variable RESEND_MS 10000
    # The codecs a MatrixRTC call's pcs offer and answer first (design
    # section 9, risk 4: Element Call's and LiveKit's default is VP8).
    variable CODECS {video {vp8} audio {opus}}
    # Simulcast (livekit.tcl CameraLayers, since 1.3.0-rc9): the camera's
    # layers on a backend with the capability `simulcast` (1: none), and
    # the top layer's size, the native backends' capture size.
    variable SIMULCAST_LAYERS 2
    variable CAMERA_WIDTH 640
    variable CAMERA_HEIGHT 480
    # The speaking indicator: the SFU's speakers said as groupcall
    # <AudioLevels> at most once in LEVEL_MS.
    variable LEVEL_MS 250
    # LiveKit's TrackSource SCREEN_SHARE (tacky-livekit's track_source).
    variable SRC_SCREEN 3
    variable SRC_SCREEN_AUDIO 4
    # A participant's shared screen is watched by choice (livekit.tcl
    # WatchStream, groupcall watch_stream): yes, as in a MUX voice channel
    # (since 1.3.0-rc11; before, every screen came by itself)
    variable SCREEN_OPT_IN 1
    variable HttpHandle ""
}

tacky::type tacky_matrixrtc {
    option -client -readonly yes

    variable client
    variable store
    variable accountId
    # 1 when tacky::matrixrtc loaded.
    variable Native 0
    # chat jid (bare) -> event key -> event dict {type id room sender ts
    # state_key sticky_ms content recv}: the RTC state events of the room,
    # as the gateway forwarded or answered them; slot events likewise.
    variable Ev
    variable Slots
    # chat jid -> session dict (see the header).
    variable Sess
    # gateway domain -> {format F transports {T ...}} once asked.
    variable Gw
    # The ids of the notifications already rung, and the rows' lifetimes.
    variable Rung {}
    # chat jid -> when the ring rung here runs out (ms), while it rings.
    variable Ringing
    # chat jid -> the last <State> sent, and the flush due.
    variable Sent
    variable Dirty
    # module_state rows.
    variable St
    variable Seq 0
    # Counted for the audit log: keys refused, states dropped.
    variable Refused 0

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set store [$client store]
        set accountId [$client account_id]
        set Ev [dict create]
        set Slots [dict create]
        set Sess [dict create]
        set Ringing [dict create]
        set Gw [dict create]
        set Sent [dict create]
        set Dirty [dict create]
        set St [dict create]
        set Native [expr {![catch {package require tacky::matrixrtc}]}]
        catch {
            foreach {k v} [$store module_prefix $accountId $::tacky::xmpp::client::matrixrtc::MODULE] {
                if {![catch {encoding convertfrom utf-8 $v} text]} { dict set St $k $text }
            }
        }
        $client bus subscribe $self installation:<Setting> [mymethod OnInstallationSetting]
        $client ask answer pcOf matrixrtc [mymethod RemotePc]
        $client ask answer groupWay matrixrtc [mymethod AskGroupWay]
        $client bus subscribe $self <Ready> [mymethod OnReady]
        $client bus subscribe $self <Disconnect> [mymethod OnDisconnect]
        $client bus subscribe $self <Closing> [mymethod OnClosing]
        $client bus subscribe $self matrix:<Members> [mymethod OnMembers]
        $self Advertise
    }

    destructor {
        catch {$client ask forget matrixrtc}
        catch {$client bus unsubscribe $self}
        dict for {jid s} $Sess { catch {$self Teardown $jid} }
        cancel_instance_timers $selfns
    }

    # =====================================================================
    # The LiveKit client half (livekit.tcl) and what it asks of us
    # =====================================================================

    livekit_engine ::tacky::xmpp::client::matrixrtc

    method Kind {jid} { return matrixrtc }
    method LogTag {} { return matrixrtc }

    # Our member key (user|device), our LiveKit identity as a member's is
    # derived (IdentityOf: user:device, generation B's [user, member id]
    # hashed), our nick (the Matrix user).
    method SelfKey {jid} {
        lassign [$self Me] me dev
        return $me|$dev
    }
    method SelfIdentity {jid} {
        lassign [$self Me] me dev
        if {[dict exists $Sess $jid] && [dict getdef [dict get $Sess $jid] gen A] eq "B"} {
            return [RtcIdentity $me [dict get $Sess $jid member_id]]
        }
        return "$me:$dev"
    }
    method MeNick {jid} { lindex [$self Me] 0 }

    # A member's JID: the Matrix user's at the gateway.
    method PeerJid {jid m} { MxidJid [dict get $m user] [$self Gateway $jid] }

    # A member gone (KEY user|device): {user identity peer}, its identity
    # from what the room still holds of it, else user:device.
    method LeftMember {jid key} {
        lassign [split $key |] user dev
        set m [dict getdef [$self MembersOf $jid] $key ""]
        set identity [if {$m eq ""} {string cat "$user:$dev"} else {IdentityOf $m}]
        list $user $identity [MxidJid $user [$self Gateway $jid]]
    }

    # The frame E2EE at the JoinResponse (SELF our identity): 0 when the
    # device cannot encrypt (Element encrypts every call's frames).
    method JoinE2ee {jid e me} {
        # The frame E2EE: our cryptor through the backend's frame hook, or
        # the backend's own cryptor; neither is no call (Element encrypts
        # every call's frames).
        set c [$self Lk cryptor new -keyring-size 256 -key-size 128 -ratchet-window 8]
        dict set Sess $jid cryptor $c
        set mode ""
        catch {
            package require tacky::media::e2ee
            set mode [::tacky::media::e2ee::open [$self E2eeId $jid] -self $me \
                -cryptor [list ::tacky::xmpp::client::matrixrtc::Cryptor $c $me] \
                -on-state [mymethod OnFrameStateOf $jid] -emit [list $client emit calls] \
                -ratchet-window 8 -failure-tolerance 10 -key-ring-size 256]
        } err
        if {$mode eq ""} {
            $self Fail $jid no-e2ee "this device's media cannot encrypt a MatrixRTC call"
            return 0
        }
        dict set Sess $jid e2ee $mode
        if {$mode ne "transform"} {
            # The backend's cryptor does the work; ours is not needed.
            catch {$self Lk cryptor free $c}
            dict set Sess $jid cryptor ""
        }
        if {[dict getdef $e sif_trailer ""] ne ""} {
            $self E2ee sif $jid [dict get $e sif_trailer]
        }
        foreach {identity index key} [dict getdef [dict get $Sess $jid] pending_keys {}] {
            $self E2ee set_key $jid $identity $index $key
        }
        dict set Sess $jid pending_keys {}
        $self PolicyOpen $jid
        return 1
    }

    method SessJoined {jid} {
        $self SaveRow $jid
        $self SettleRows $jid joined
    }

    method SessPeers {jid} { $self PolicyMembership $jid }

    method TickHook {jid now} {
        $self PolicyTick $jid $now
        $self LookAtRoom $jid
    }

    # Leaving: our membership's leave, and the delayed leave cancelled. Of a
    # room the chat has left (OnRoomNow) nothing can be written by the chat's
    # JID, which is another room's now: the delayed leave is fired there.
    method LeaveSignal {jid s} {
        if {[dict getdef $s room_left 0]} {
            dict set Sess $jid left_sent 1
            if {[dict get $s delay_id] ne ""} {
                $self Iq set [$self Gateway $jid] [j delayed -ns $::tacky::xmpp::client::matrixrtc::NS \
                    -id [dict get $s delay_id] -action send] [myproc Ignore]
            }
            return
        }
        set sent [expr {[dict get $s event_id] ne ""}]
        if {$sent || [dict get $s delay_id] ne ""} {
            lassign [$self LeaveContent $jid] content opts
            dict set Sess $jid left_sent 1
            $self Send $jid [$self MemberType $jid] $content $opts [myproc Ignore]
        }
        if {[dict get $s delay_id] ne ""} {
            $self Iq set [$self Gateway $jid] [j delayed -ns $::tacky::xmpp::client::matrixrtc::NS \
                -id [dict get $s delay_id] -action cancel] [myproc Ignore]
        }
    }

    # Out: the call's row in the chat, and our module_state row gone.
    method LeaveDone {jid s reason} {
        set since [dict get $s since]
        set declined [expr {$reason eq "declined"}]
        if {($since > 0 || $declined) && [$client has message]} {
            set call [dict create state [expr {$declined ? "declined" : "ended"}] \
                direction [expr {[dict get $s ours] ? "out" : "in"}] \
                duration_ms [expr {$declined || $since <= 0 ? 0 : ([tacky::clock microseconds] - $since) / 1000}] \
                video [dict get $s video] sid [$self InviteId $jid] reason ""]
            catch {$client message log_call -chat [$self ChatOf $jid] -call $call}
        }
        $self ForgetRow $jid
        # Once the session is gone.
        if {[dict exists $RoomHeld $jid]} { tacky::clock after 0 [mymethod TakeHeld $jid] }
    }

    method GetKeys {} { dict keys $Ev }
    method AskedKeys {} { return {} }

    # A leave with no session (none: a Matrix call's starts at once), and
    # our mute: nothing of ours to say beside the SFU's.
    method LeavePending {jid {reason left}} {}
    method Pending {} { return {} }
    method MuteHook {jid on} {}
    method MuteChanged {jid on} {}
    # Join makes the session at once: nothing is set before one.
    method AskedMute {jid on} {}
    method AskedVideo {jid on} {}

    # The members who declined our ring, at the gateway; whether we are
    # deafened, and whose sound we turned off for ourselves, by their
    # occupant id (their member key, user|device, as their row's
    # occupant_id) (since 1.3.0-rc11).
    method StateExtra {jid st} {
        if {![dict exists $Sess $jid]} { return $st }
        set declined {}
        foreach who [dict keys [dict getdef [dict get $Sess $jid] declined {}]] {
            set who [MxidJid $who [$self Gateway $jid]]
            if {$who ne ""} { lappend declined $who }
        }
        dict set st declined $declined
        dict set st deafened [dict getdef [dict get $Sess $jid] deaf 0]
        set off [dict getdef [dict get $Sess $jid] listen_off {}]
        set keys {}
        foreach {k m} [$self Live $jid] {
            if {[IdentityOf $m] in $off} { lappend keys $k }
        }
        dict set st listen_off $keys
        return $st
    }

    # groupcall set_deafen on a MatrixRTC call (since 1.3.0-rc11), as a MUX
    # voice channel's: nobody's sound reaches us (every member's audio
    # unsubscribed at every SFU of the call, livekit.tcl SetDeafen), and
    # deafened is muted too: the microphone goes off with the deafen, and
    # the undeafen puts it back as it was (left off when it was muted
    # before). Nothing is said to the room: MatrixRTC has no deafen.
    method Deafen {args} {
        array set opts {-jid "" -enabled 1}
        array set opts $args
        set jid [Bare $opts(-jid)]
        if {![dict exists $Sess $jid]} { error "set_deafen: not in a call in $jid" }
        set on [expr {$opts(-enabled) ? 1 : 0}]
        if {[dict getdef [dict get $Sess $jid] deaf 0] == $on} return
        set muted [dict get $Sess $jid muted]
        $self SetDeafen -jid $jid -enabled $on
        if {$on} {
            dict set Sess $jid muted_before_deaf $muted
            if {!$muted} { $self SetMute -jid $jid -enabled 1 }
        } else {
            set before [dict getdef [dict get $Sess $jid] muted_before_deaf 1]
            dict unset Sess $jid muted_before_deaf
            if {!$before && $muted} { $self SetMute -jid $jid -enabled 0 }
        }
        $self Touch $jid
        return
    }

    # groupcall set_listen on a MatrixRTC call (since 1.3.0-rc11): the
    # member OCCUPANT (their member key, user|device, as their row's
    # occupant_id) heard (1) or not (0) by us alone, at whichever SFU they
    # publish on (livekit.tcl SetListen); nothing goes to the room.
    method Listen {args} {
        array set opts {-jid "" -occupant_id "" -enabled 1}
        array set opts $args
        set jid [Bare $opts(-jid)]
        if {![dict exists $Sess $jid]} { error "set_listen: not in a call in $jid" }
        set occ $opts(-occupant_id)
        if {$occ eq ""} { error "set_listen: -occupant_id required" }
        set identity ""
        foreach {k m} [$self Live $jid] {
            if {$k eq $occ && $k ne [$self SelfKey $jid]} { set identity [IdentityOf $m]; break }
        }
        if {$identity eq ""} { error "set_listen: no participant $occ in $jid" }
        $self SetListen $jid $identity [expr {$opts(-enabled) ? 1 : 0}]
        return
    }

    # =====================================================================
    # Predicates and settings
    # =====================================================================

    # The matrix module's instance (tacky_client installs it as
    # <client>.matrix), "" on a client without one.
    method Matrix {} {
        if {![$client has matrix]} { return "" }
        return $client.matrix
    }
    # The gateway's module (matrixgateway.tcl), "" on a client without one.
    method GwModule {} {
        if {![$client has matrixgateway]} { return "" }
        return $client.matrixgateway
    }

    # On while the matrix module is (olm_enabled) and the native
    # part is here.
    method Enabled {} {
        if {!$Native} { return 0 }
        set m [$self Matrix]
        expr {$m ne "" && [$m Enabled]}
    }

    method OnInstallationSetting {args} { $self OnSetting [dict get $args -key] [dict get $args -value] }
    method OnSetting {key value} {
        if {$key ne "olm_enabled"} return
        $self Advertise
    }

    # https://ns.another.im/matrix-rtc/0 in our caps while the matrix module advertises
    # its own (on, and a Matrix gateway there: matrix Advertised, since
    # 1.3.0) and the native part is here; the matrix module calls this when
    # it finds a gateway.
    method Advertise {} {
        set m [$self Matrix]
        if {[$self Enabled] && ![catch {[$self GwModule] Advertised} a] && $a} {
            $client caps addFeature $::tacky::xmpp::client::matrixrtc::NS
        } else {
            $client caps removeFeature $::tacky::xmpp::client::matrixrtc::NS
        }
    }

    method PrivateFocus {} {
        set v ""
        catch {set v [tacky_setting_get $client matrix_rtc_private_focus 0]}
        expr {$v eq "1"}
    }

    proc Bare {chat} {
        regsub {\?join$} $chat {} chat
        return [jid norm [jid bare $chat]]
    }

    proc RoomShaped {bare} { expr {[string index $bare 0] in {! #}} }

    # The chat the rows of a call live in: room?join for a room.
    method ChatOf {jid} {
        if {[RoomShaped $jid]} { return $jid?join }
        return $jid
    }

    # Whether groupcall's verbs on JID (a chat, bare or ?join) are ours: a
    # chat through a Matrix gateway.
    # client/ask.tcl groupWay. No voice channel's invite is ours.
    method AskGroupWay {jid {kind ""}} {
        if {$kind ni {"" voice}} { error "groupWay: no kind \"$kind\"" }
        if {$jid ne "" && ($kind eq "voice" || [set m [$self Matrix]] eq "" || ![$m IsMatrix $jid])} { return "" }
        list $client matrixrtc
    }

    method Handles {jid} {
        if {$jid eq "" || [catch {Bare $jid} b]} { return 0 }
        set m [$self Matrix]
        expr {$m ne "" && ![catch {$m IsMatrix $b} is] && $is}
    }

    # Whether the gateway of JID does MatrixRTC.
    method GwRtc {jid} {
        set m [$self Matrix]
        if {$m eq ""} { return 0 }
        [$self GwModule] GatewayHas [jid domain $jid] $::tacky::xmpp::client::matrixrtc::NS
    }

    # The account's own Matrix user and device.
    method Me {} { list [[$self Matrix] OwnMxid] [[$self Matrix] OwnDevice] }

    # =====================================================================
    # The seam: tacky::matrixrtc, the LiveKit client livekit.tcl drives
    # =====================================================================

    method Lk {args} { ::tacky::matrixrtc {*}$args }

    # =====================================================================
    # Pure: membership, hashes, focus, contents
    # =====================================================================

    # Generation A's state key for MXID's DEVICE (the room's call: no slot
    # suffix).
    proc StateKeyA {mxid device} { return "_${mxid}_$device" }

    # The user and device a generation A state key names, {} for none:
    # _<mxid>_<device> and the older clients' <mxid>_<device> (MSC3779's
    # owned state, which the gateway forwards too), each with an optional
    # _<application><slot> after it. The oldest form, <mxid> alone, holds a
    # list of memberships this module does not read.
    proc ParseStateKeyA {key} {
        if {![regexp {^_?(@[^:]+:[^_]+)_([^_]+)(?:_.*)?$} $key -> user dev]} { return {} }
        list $user $dev
    }

    # Whether EV (a <state/>'s dict) is its sender's own: the state key's
    # user (generation A), member.user_id and sticky_key (generation B).
    proc OwnerOk {ev} {
        set type [dict get $ev type]
        set sender [dict get $ev sender]
        if {$type eq [V T_MEMBER_A]} {
            set p [ParseStateKeyA [dict get $ev state_key]]
            return [expr {[llength $p] && [lindex $p 0] eq $sender}]
        }
        if {$type in [V T_MEMBER_B]} {
            set c [dict get $ev content]
            set user [J jval $c member user_id]
            set id [J jval $c member id]
            return [expr {$user eq $sender && $id ne "" && [J jval $c sticky_key] eq $id}]
        }
        return 1
    }

    # A generation A membership as a member dict, "" when it is none of
    # the room's call. A leave (empty content) is a member with left 1.
    proc MemberOfA {ev now} {
        set c [dict get $ev content]
        set p [ParseStateKeyA [dict get $ev state_key]]
        if {![llength $p]} { return "" }
        lassign $p user dev
        set m [dict create gen A user $user device $dev id "" ts [dict get $ev ts] \
            event [dict get $ev id] left 1 live 0 created 0 expires_at 0 foci {} \
            selection "" alias "" intent audio transports {}]
        if {$c eq "" || ![llength [J jkeys $c]]} { return $m }
        if {[J jval $c application] ni {"" m.call} || [J jval $c call_id] ne ""
                || [J jval $c scope] ni {"" m.room}} { return "" }
        set d [J jval $c device_id]
        if {$d ne "" && $d ne $dev} { return "" }
        set ts [dict get $ev ts]
        set created [J jval $c created_ts]
        if {![string is wide -strict $created]} { set created $ts }
        set created [expr {max($ts - [V EXPIRES_MS], min($created, $ts + [V CLOCK_SLACK_MS]))}]
        set exp [J jval $c expires]
        if {![string is wide -strict $exp] || $exp <= 0} { set exp [V EXPIRES_MS] }
        set exp [expr {min($exp, $ts + [V EXPIRES_MS] - $created)}]
        set foci {}
        foreach f [J jlist [J jget $c foci_preferred]] {
            if {[J jval $f type] ne "livekit"} continue
            lappend foci [dict create type livekit livekit_service_url [J jval $f livekit_service_url] \
                alias [J jval $f livekit_alias]]
        }
        set intent [J jval $c m.call.intent]
        dict set m left 0
        dict set m id [J jval $c membershipID]
        dict set m created $created
        dict set m expires_at [expr {$created + $exp}]
        dict set m live [expr {$now < $created + $exp}]
        dict set m foci $foci
        dict set m selection [J jval $c focus_active focus_selection]
        dict set m intent [expr {$intent eq "video" ? "video" : "audio"}]
        return $m
    }

    # A generation B membership (sticky) as a member dict, "" when none of
    # the room's call. SLOTOPEN: whether its slot is open.
    proc MemberOfB {ev now slotOpen} {
        set c [dict get $ev content]
        if {$c eq ""} { return "" }
        set user [J jval $c member user_id]
        set dev [J jval $c member device_id]
        if {$user eq "" || $dev eq ""} { return "" }
        if {[J jval $c slot_id] ne [V SLOT] || [J jval $c application type] ni {"" m.call}} { return "" }
        set sticky [dict get $ev sticky_ms]
        if {![string is wide -strict $sticky]} { set sticky 0 }
        set sticky [expr {min($sticky, [V STICKY_MS])}]
        set until [expr {[dict get $ev recv] + $sticky}]
        set join [expr {[J jval $c member membership] eq "join"}]
        set transports {}
        foreach t [J jlist [J jget $c transports published]] {
            lappend transports [dict create type [J jval $t type] url [J jval $t url] \
                server_name [J jval $t server_name]]
        }
        set intent [J jval $c application intent]
        dict create gen B user $user device $dev id [J jval $c member id] \
            ts [dict get $ev ts] event [dict get $ev id] left [expr {!$join}] \
            live [expr {$join && $slotOpen && $now < $until}] created [dict get $ev ts] \
            expires_at $until foci {} selection "" alias "" \
            intent [expr {$intent eq "video" ? "video" : "audio"}] transports $transports \
            can_subscribe [J jplain [J jget $c transports can_subscribe]]
    }

    # Every member of the chat's call from its events: user|device ->
    # member, the newer event winning.
    method MembersOf {jid {now ""}} {
        if {$now eq ""} { set now [tacky::clock milliseconds] }
        set encrypted [$self RoomEncrypted $jid]
        set open 0
        dict for {k ev} [dict getdef $Slots $jid {}] {
            if {[dict get $ev state_key] ne [V SLOT]} continue
            set c [dict get $ev content]
            if {$c eq "" || ![llength [J jkeys $c]]} { set open 0; continue }
            set open 1
            if {$encrypted && [J jval $c encryption type] ni {m.per_member org.matrix.msc4143.per_member}} {
                set open 0
            }
        }
        set out [dict create]
        dict for {k ev} [dict getdef $Ev $jid {}] {
            if {[dict get $ev type] eq [V T_MEMBER_A]} {
                set m [MemberOfA $ev $now]
            } else {
                set m [MemberOfB $ev $now $open]
            }
            if {$m eq ""} continue
            set key [dict get $m user]|[dict get $m device]
            if {[dict exists $out $key] && [dict get $out $key ts] > [dict get $m ts]} continue
            dict set out $key $m
        }
        return $out
    }

    # The live members, oldest first.
    method Live {jid {now ""}} {
        set out {}
        dict for {k m} [$self MembersOf $jid $now] {
            if {[dict get $m live]} { lappend out $k $m }
        }
        set sorted {}
        foreach {k m} $out { lappend sorted [list [dict get $m created] $k $m] }
        set res {}
        foreach e [lsort -integer -index 0 $sorted] { lappend res [lindex $e 1] [lindex $e 2] }
        return $res
    }

    method RoomEncrypted {jid} {
        set m [$self Matrix]
        if {$m eq "" || [catch {$m entryOf $jid} e] || $e eq ""} { return 0 }
        dict get $e encrypted
    }

    # LiveKit's room name for generation B (MSC4195): unpadded base64 of
    # the SHA-256 of canonical JSON [room_id, slot_id].
    proc LivekitRoom {room slot} {
        J b64 [::tacky::crypto::digest sha-256 [encoding convertto utf-8 \
            [J jtext [J jarr [J jstr $room] [J jstr $slot]]]]]
    }

    # A generation B participant's LiveKit identity: [sender, member.id]
    # hashed the same way (js-sdk computeRtcIdentityRaw).
    proc RtcIdentity {sender memberId} {
        J b64 [::tacky::crypto::digest sha-256 [encoding convertto utf-8 \
            [J jtext [J jarr [J jstr $sender] [J jstr $memberId]]]]]
    }

    # A member's LiveKit identity.
    proc IdentityOf {m} {
        if {[dict get $m gen] eq "B"} { return [RtcIdentity [dict get $m user] [dict get $m id]] }
        return "[dict get $m user]:[dict get $m device]"
    }

    # The focus for a call in a room whose live members are LIVE (oldest
    # first, {key member ...}), given the gateway's TRANSPORTS: {gen A
    # type livekit livekit_service_url U alias A} or {gen B type m.livekit
    # url U server_name S}, "" for none. A generation A oldest member's
    # first foci_preferred under oldest_membership (everyone is on it);
    # under multi_sfu (Element Call 0.28 and later) each member publishes
    # on its own focus and subscribes on everyone's, so we publish on our
    # gateway's (the oldest's when the gateway names none) and subscribe on
    # the others' (SubFoci).
    proc ChooseFocus {live transports} {
        if {[llength $live]} {
            set oldest [lindex $live 1]
            if {[dict get $oldest gen] eq "A" && [dict get $oldest selection] eq "multi_sfu"} {
                foreach t $transports {
                    if {[dict get $t type] eq "livekit" && [dict getdef $t livekit_service_url ""] ne ""} {
                        return [dict create gen A type livekit livekit_service_url \
                            [dict get $t livekit_service_url] alias ""]
                    }
                }
            }
            if {[dict get $oldest gen] eq "A"} {
                if {[dict get $oldest selection] in {"" oldest_membership multi_sfu}} {
                    set f [lindex [dict get $oldest foci] 0]
                    if {$f ne "" && [dict get $f livekit_service_url] ne ""} {
                        return [dict merge {gen A} $f]
                    }
                }
            } else {
                foreach t [dict get $oldest transports] {
                    if {[dict get $t type] in {m.livekit livekit} && [dict get $t url] ne ""} {
                        return [dict create gen B type m.livekit url [dict get $t url] \
                            server_name [dict get $t server_name]]
                    }
                }
            }
        }
        # Ours: generation A's when the oldest member writes A or there is
        # none, B's when it writes B.
        set want [expr {[llength $live] && [dict get [lindex $live 1] gen] eq "B" ? "B" : "A"}]
        foreach pass [list $want [expr {$want eq "A" ? "B" : "A"}]] {
            foreach t $transports {
                if {$pass eq "A" && [dict get $t type] eq "livekit" && [dict getdef $t livekit_service_url ""] ne ""} {
                    return [dict create gen A type livekit livekit_service_url \
                        [dict get $t livekit_service_url] alias ""]
                }
                if {$pass eq "B" && [dict get $t type] eq "m.livekit" && [dict getdef $t url ""] ne ""} {
                    return [dict create gen B type m.livekit url [dict get $t url] \
                        server_name [dict getdef $t server_name ""]]
                }
            }
        }
        return ""
    }

    # Which generation we write: the live members' (the oldest's), else
    # the gateway's format (sticky: B), else A.
    proc WriteGen {live format} {
        if {[llength $live]} { return [dict get [lindex $live 1] gen] }
        expr {$format eq "sticky" ? "B" : "A"}
    }

    # Our generation A membership content.
    proc ContentA {mxid dev memberId created focus video} {
        set foci [J jarr]
        if {$focus ne "" && [dict get $focus gen] eq "A"} {
            set f [J jobj type [J jstr livekit] livekit_service_url [J jstr [dict get $focus livekit_service_url]]]
            if {[dict getdef $focus alias ""] ne ""} {
                set f [J jput $f livekit_alias [J jstr [dict get $focus alias]]]
            }
            set foci [J jarr $f]
        }
        J jobj application [J jstr m.call] call_id [J jstr ""] scope [J jstr m.room] \
            device_id [J jstr $dev] membershipID [J jstr $memberId] \
            created_ts [J jint $created] expires [J jint [V EXPIRES_MS]] \
            focus_active [J jobj type [J jstr livekit] focus_selection [J jstr multi_sfu]] \
            foci_preferred $foci m.call.intent [J jstr [expr {$video ? "video" : "audio"}]]
    }

    # Our generation B membership content; MEMBERSHIP join or leave.
    proc ContentB {mxid dev memberId focus video membership} {
        set pub [J jarr]
        if {$focus ne "" && [dict get $focus gen] eq "B"} {
            set pub [J jarr [J jobj type [J jstr m.livekit] url [J jstr [dict get $focus url]] \
                server_name [J jstr [dict get $focus server_name]]]]
        }
        J jobj slot_id [J jstr [V SLOT]] \
            member [J jobj user_id [J jstr $mxid] device_id [J jstr $dev] id [J jstr $memberId] \
                membership [J jstr $membership]] \
            application [J jobj type [J jstr m.call] intent [J jstr [expr {$video ? "video" : "audio"}]]] \
            transports [J jobj published $pub can_subscribe [J jarr [J jstr m.livekit] [J jstr livekit]]] \
            sticky_key [J jstr $memberId]
    }

    # Our ring (MSC4075).
    proc RingContent {peer memberEvent video now} {
        set mentions [expr {$peer eq "" ? [J jobj room [J jbool 1]]
            : [J jobj user_ids [J jarr [J jstr $peer]]]}]
        set c [J jobj notification_type [J jstr ring] lifetime [J jint [V RING_LIFETIME_MS]] \
            sender_ts [J jint $now] m.mentions $mentions \
            call_intent [J jstr [expr {$video ? "video" : "audio"}]]]
        if {$memberEvent ne ""} {
            set c [J jput $c m.relates_to [J jobj rel_type [J jstr m.reference] event_id [J jstr $memberEvent]]]
        }
        return $c
    }

    # A ring's facts: {ring 0|1 deadline MS video 0|1 relates EVID}.
    proc RingOf {content ts} {
        set type [J jval $content notification_type]
        set sent [J jval $content sender_ts]
        set start $ts
        if {[string is wide -strict $sent] && $sent > 0 && $sent < $start} { set start $sent }
        set life [J jval $content lifetime]
        if {![string is wide -strict $life] || $life <= 0} { set life [V RING_DEFAULT_MS] }
        set life [expr {min($life, [V RING_MAX_MS])}]
        set intent [J jval $content call_intent]
        if {$intent eq ""} { set intent [J jval $content m.call.intent] }
        dict create ring [expr {$type eq "ring"}] deadline [expr {$start + $life}] \
            video [expr {$intent eq "video"}] relates [J jval $content m.relates_to event_id]
    }

    # @user:server -> the gateway user's JID (megolm-0 §1.1), "" for none.
    proc MxidJid {mxid gw} { ::tacky::xmpp::megolm::gateway_jid $mxid $gw }

    # 32 random bytes in a fresh id's alphabet.
    proc NewId {} {
        set out ""
        set chars ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789
        while {[string length $out] < 16} {
            foreach b [split [::tacky::crypto::random 32] ""] {
                scan $b %c v
                if {$v >= 248} continue
                append out [string index $chars [expr {$v % 62}]]
                if {[string length $out] == 16} break
            }
        }
        return $out
    }

    # =====================================================================
    # The wire: iqs to the gateway
    # =====================================================================

    # An iq; CMD hears {ok STANZA} or {error {cond app limit}}: the XMPP
    # condition, this extension's application element (`power-level`,
    # `limit`, ...) and a <limit/>'s name (`state`, `delayed`, `openid`).
    method Iq {kind to payload cmd} {
        $client iq request -type $kind -to $to -payload $payload \
            -command [mymethod OnIqAnswer $cmd]
    }

    method OnIqAnswer {cmd stanza} {
        if {[xsearch $stanza -get @type] eq "result"} {
            {*}$cmd ok $stanza
            return
        }
        set cond unknown
        set app ""
        set limit ""
        set err [xsearch $stanza error -get node]
        if {$err ne ""} {
            foreach ch [dict getdef $err children {}] {
                set ns [dict getdef $ch ns ""]
                if {$ns eq $::tacky::xmpp::client::matrixrtc::NS_STANZAS && [dict get $ch tag] ne "text"} {
                    set cond [dict get $ch tag]
                } elseif {$ns eq $::tacky::xmpp::client::matrixrtc::NS} {
                    set app [dict get $ch tag]
                    if {$app eq "limit"} { set limit [xsearch $ch -get @name] }
                }
            }
        }
        {*}$cmd error [list $cond $app $limit]
    }

    # An error answer's words for the user: a gateway's limit named, else
    # the condition.
    proc Why {answer} {
        lassign $answer cond app limit
        if {$app eq "limit"} {
            set what [dict getdef {state "call updates" delayed "delayed events" openid "call tokens"} $limit "requests"]
            return "the gateway's limit on $what was reached; try again in a minute"
        }
        return $cond
    }

    proc Ignore {args} {}

    # <send/> of TYPE with CONTENT (typed JSON) to the chat; OPTS
    # state_key, sticky_ms, delay_ms. CMD hears ok {event E delay_id D}
    # or error {cond app}.
    method Send {jid etype content opts cmd} {
        set attrs [list -type $etype -txn [NewId]]
        foreach k {state_key sticky_ms delay_ms} {
            if {[dict exists $opts $k]} { lappend attrs -$k [dict get $opts $k] }
        }
        $self Iq set $jid [j send -ns $::tacky::xmpp::client::matrixrtc::NS {*}$attrs \
            -body [J jtext $content]] [mymethod OnSent $cmd]
    }

    method OnSent {cmd verdict answer} {
        if {$verdict ne "ok"} { {*}$cmd error $answer; return }
        set s [xsearch $answer sent -ns $::tacky::xmpp::client::matrixrtc::NS -get node]
        {*}$cmd ok [dict create event [xsearch $s -get @event] delay_id [xsearch $s -get @delay_id]]
    }

    method Gateway {jid} { jid domain $jid }

    # The gateway's foci and format, asked once per session of the stream.
    method Transports {jid cmd} {
        set gw [$self Gateway $jid]
        if {[dict exists $Gw $gw]} { {*}$cmd [dict get $Gw $gw]; return }
        $self Iq get $gw [j transports -ns $::tacky::xmpp::client::matrixrtc::NS] \
            [mymethod OnTransports $gw $cmd]
    }

    method OnTransports {gw cmd verdict answer} {
        set r [dict create format auto transports {}]
        if {$verdict eq "ok"} {
            set t [xsearch $answer transports -ns $::tacky::xmpp::client::matrixrtc::NS -get node]
            set f [xsearch $t -get @format]
            if {$f in {legacy sticky auto}} { dict set r format $f }
            set list {}
            xsearch $t transport -script n {
                lappend list [dict create type [xsearch $n -get @type] \
                    livekit_service_url [xsearch $n -get @livekit_service_url] \
                    url [xsearch $n -get @url] server_name [xsearch $n -get @server_name]]
            }
            dict set r transports $list
            dict set Gw $gw $r
        }
        {*}$cmd $r
    }

    # =====================================================================
    # Connection
    # =====================================================================

    method OnReady {args} {
        set Gw [dict create]
        if {![$self Enabled]} return
        # A call a crash or a kill left: its delayed leave fired now, so
        # the room sees us gone at once rather than after its delay.
        foreach k [lsort [dict keys $St rtc/*]] {
            set row [dict get $St $k]
            set gw [dict getdef $row gw ""]
            set d [dict getdef $row delay_id ""]
            if {$gw ne "" && $d ne ""} {
                $self Iq set $gw [j delayed -ns $::tacky::xmpp::client::matrixrtc::NS -id $d -action send] \
                    [myproc Ignore]
            }
            $self DelRow $k
        }
        # Every chat's call state is read again when it is next needed.
        set Ev [dict create]
        set Slots [dict create]
    }

    method OnDisconnect {args} {
        set Gw [dict create]
        # The SFU's WebSocket is no stream of ours and may well stay up;
        # the membership is the gateway's, whose delayed leave runs on.
    }

    method OnClosing {args} {
        foreach jid [dict keys $Sess] { catch {$self Leave $jid closing} }
    }

    # =====================================================================
    # Storage
    # =====================================================================

    method PutRow {key value} {
        dict set St $key $value
        $store commit [list [::tacky::core::storage::op_module_put_text $accountId \
            $::tacky::xmpp::client::matrixrtc::MODULE $key $value]]
    }

    method DelRow {key} {
        if {![dict exists $St $key]} return
        dict unset St $key
        catch {$store commit [list [::tacky::core::storage::op_module_delete $accountId \
            $::tacky::xmpp::client::matrixrtc::MODULE $key]]}
    }

    method RowKey {jid} {
        set s [dict get $Sess $jid]
        set room [dict get $s room]
        if {$room eq ""} { set room $jid }
        return rtc/$room/[V APP]
    }

    method SaveRow {jid} {
        if {![dict exists $Sess $jid]} return
        set s [dict get $Sess $jid]
        foreach k [dict keys $St rtc/*] {
            if {[dict getdef [dict get $St $k] jid ""] eq $jid} { $self DelRow $k }
        }
        $self PutRow [$self RowKey $jid] [dict create jid $jid gw [$self Gateway $jid] \
            member_id [dict get $s member_id] delay_id [dict get $s delay_id] \
            key_index [dict get $s key_index] joined_ts [dict get $s since]]
    }

    method ForgetRow {jid} {
        foreach k [dict keys $St rtc/*] {
            if {[dict getdef [dict get $St $k] jid ""] eq $jid} { $self DelRow $k }
        }
    }

    # =====================================================================
    # Receiving: the gateway's <state/>
    # =====================================================================

    proc StateNode {stanza} {
        lindex [xsearch $stanza state -ns $::tacky::xmpp::client::matrixrtc::NS] 0
    }

    # From the message chain: 1 when the stanza is the gateway's <state/>
    # (taken, or dropped as no gateway's).
    method OnMessage {stanza} {
        set st [StateNode $stanza]
        if {$st eq ""} { return 0 }
        if {[xsearch $stanza -get @type] eq "error"} { return 1 }
        set from [xsearch $stanza -get @from]
        # (What the gateway sends right after a start comes before its
        # disco#info has answered; that it sends this says it speaks it.)
        if {[catch {Bare $from} jid] || ![$self Handles $jid]} {
            jlog inform "matrixrtc: a call state from $from, no Matrix gateway's, dropped"
            incr Refused
            return 1
        }
        if {![$self Enabled]} { return 1 }
        set ev [dict create type [xsearch $st -get @type] id [xsearch $st -get @id] \
            room [xsearch $st -get @room] sender [xsearch $st -get @sender] \
            ts [xsearch $st -get @ts] state_key [xsearch $st -get @state_key] \
            sticky_ms [xsearch $st -get @sticky_ms] recv [tacky::clock milliseconds] content ""]
        if {[dict get $ev room] eq ""} { dict set ev room [xsearch $stanza x -ns p1:matrix -get @room_id] }
        if {![string is wide -strict [dict get $ev ts]]} { dict set ev ts [tacky::clock milliseconds] }
        set text [string trim [xsearch $st -get body]]
        if {$text ne "" && [catch {J jparse $text} c]} {
            jlog inform "matrixrtc: a call state with no JSON dropped"
            return 1
        }
        if {$text ne ""} { dict set ev content $c }
        if {[catch {$self TakeEvent $jid $ev live} err]} {
            jlog warn "matrixrtc: a call state from $jid not taken: $err"
        }
        return 1
    }

    # One RTC event of the chat JID (a <state/>, an answer of
    # <room-state/>, or a ring opened out of Megolm). CTX live|state.
    method TakeEvent {jid ev ctx} {
        set type [dict get $ev type]
        if {![OwnerOk $ev]} {
            jlog inform "matrixrtc: a membership in $jid not its sender's ([dict get $ev sender]), dropped"
            incr Refused
            return
        }
        if {[$self OtherRooms $jid $ev]} {
            $self AskRoomNow $jid [list $ev $ctx]
            return
        }
        if {[dict get $ev room] ne "" && [dict exists $Sess $jid] && [dict get $Sess $jid room] eq ""} {
            dict set Sess $jid room [dict get $ev room]
            # The token waited for the room (WaitRoom): on with it now.
            if {[dict getdef [dict get $Sess $jid] awaiting_room 0]} {
                dict set Sess $jid awaiting_room 0
                tacky::clock after 0 [mymethod FetchToken $jid]
            }
        }
        if {$type eq [V T_MEMBER_A] || $type in [V T_MEMBER_B]} {
            if {$type eq [V T_MEMBER_A]} {
                set key A|[dict get $ev state_key]
            } else {
                set key B|[dict get $ev sender]|[J jval [dict get $ev content] sticky_key]
            }
            set before [$self LiveKeys $jid]
            dict set Ev $jid $key $ev
            if {$type ne [V T_MEMBER_A]} { $self PruneEv $jid }
            $self OwnEcho $jid $ev
            $self MembersMoved $jid $before
        } elseif {$type in [V T_SLOT]} {
            dict set Slots $jid [dict get $ev state_key] $ev
            $self MembersMoved $jid {}
        } elseif {$type in [V T_NOTIFY]} {
            if {$ctx eq "live"} { $self OnNotification $jid $ev }
        } elseif {$type eq [V T_DECLINE]} {
            if {$ctx eq "live"} { $self OnDecline $jid $ev }
        }
    }

    # Whether EV is of another room than the one our call in JID is in.
    method OtherRooms {jid ev} {
        if {![dict exists $Sess $jid]} { return 0 }
        set s [dict get $Sess $jid]
        expr {[dict get $s state] in {connecting joined resuming} && [dict get $s room] ne ""
            && [dict get $ev room] ne "" && [dict get $ev room] ne [dict get $s room]}
    }

    # The chat may have become another room during our call, the gateway's
    # new chat with the same person: our membership would go on into a room
    # where no call is, one without encryption perhaps. Seen by the room its
    # messages name (a second's tick) or a call event of another room;
    # neither is proof, one of an old room may come late, so the gateway is
    # asked, once at a time, and the events wait for its answer (RoomHeld).
    # Asked too before our membership is written again (Again, Refresh: THEN
    # goes on in the same room).
    method LookAtRoom {jid} {
        if {![dict exists $Sess $jid]} return
        if {[tacky::clock milliseconds] < [dict getdef [dict get $Sess $jid] room_again 0]} return
        if {[dict exists $RoomHeld $jid]} { $self AskRoomNow $jid; return }
        set m [$self Matrix]
        if {$m eq "" || [catch {$m RoomOf $jid} room] || $room eq ""} return
        if {[$self OtherRooms $jid [dict create room $room]]} { $self AskRoomNow $jid }
    }

    # bare chat -> {EV CTX}s of a room that may be the chat's now. No answer,
    # or an error, says nothing of them: they wait for the next one, or for
    # the end of our call (TakeHeld), which was all that kept them out.
    variable RoomHeld {}

    method AskRoomNow {jid {held ""} {then ""}} {
        set asked [dict exists $Sess $jid room_then]
        if {!$asked} { dict set Sess $jid room_then {} }
        if {$then ne ""} { dict update Sess $jid s { dict lappend s room_then $then } }
        if {$held ne "" && [llength [dict getdef $RoomHeld $jid {}]] < [V EV_MAX]} {
            dict lappend RoomHeld $jid $held
        }
        if {!$asked} { [$self GwModule] RoomFacts $jid [mymethod OnRoomNow $jid [dict get $Sess $jid gen_n]] }
    }

    method OnRoomNow {jid n verdict {room ""}} {
        if {![$self Current $jid $n]} return
        set then [dict getdef [dict get $Sess $jid] room_then {}]
        dict unset Sess $jid room_then
        # (Not said: asked again, not every second.)
        dict set Sess $jid room_again [expr {[tacky::clock milliseconds] + [V ROOM_WAIT_MS]}]
        set held [dict getdef $RoomHeld $jid {}]
        if {$verdict eq "ok"} { dict unset RoomHeld $jid }
        if {$verdict ne "ok" || $room eq [dict get $Sess $jid room]} {
            foreach cmd $then { if {[$self Current $jid $n]} { {*}$cmd } }
            return
        }
        jlog inform "matrixrtc: $jid is another room now; the call in the one before is left"
        dict set Sess $jid room_left 1
        $self Leave $jid "the chat is another room now"
        $self ForgetOtherRooms $jid $room
        foreach h $held { $self TakeEvent $jid {*}$h }
    }

    method TakeHeld {jid} {
        set held [dict getdef $RoomHeld $jid {}]
        dict unset RoomHeld $jid
        foreach h $held { $self TakeEvent $jid {*}$h }
    }

    # What the calls of other rooms than ROOM left of JID: no member of
    # theirs is one of ROOM's call.
    method ForgetOtherRooms {jid room} {
        foreach v {Ev Slots} {
            if {![dict exists [set $v] $jid]} continue
            dict set $v $jid [dict filter [dict get [set $v] $jid] script {- ev} {
                expr {[dict get $ev room] in [list "" $room]}
            }]
        }
    }

    method LiveKeys {jid} { dict keys [dict create {*}[$self Live $jid]] }

    # The chat's generation B events bounded: each join of a member is an
    # entry of its own (a fresh sticky key), so entries whose stickiness
    # ended more than an hour ago go (neither live nor newer than anything
    # live), then the oldest received beyond EV_MAX.
    method PruneEv {jid} {
        set now [tacky::clock milliseconds]
        set keep {}
        dict for {k ev} [dict get $Ev $jid] {
            if {[string match B|* $k]} {
                set sticky [dict get $ev sticky_ms]
                if {![string is wide -strict $sticky]} { set sticky 0 }
                set until [expr {[dict get $ev recv] + min($sticky, [V STICKY_MS])}]
                if {$until + 3600000 < $now} continue
            }
            dict set keep $k $ev
        }
        set b [lmap k [dict keys $keep] { if {![string match B|* $k]} continue; set k }]
        if {[llength $b] > [V EV_MAX]} {
            set aged [lsort -integer -index 0 [lmap k $b { list [dict get $keep $k recv] $k }]]
            foreach e [lrange $aged 0 end-[V EV_MAX]] { dict unset keep [lindex $e 1] }
        }
        dict set Ev $jid $keep
    }

    # A room event opened (matrixgateway.tcl) that is ours (a ring or a
    # decline inside Megolm).
    method OnRoomEvent {chat room f etype content ctx} {
        if {$ctx in {archive inplace} || ![$self Enabled]} return
        set jid [Bare $chat]
        set ev [dict create type $etype id [dict get $f id] room $room \
            sender [dict get $f sender] ts [tacky::clock milliseconds] state_key "" sticky_ms "" \
            recv [tacky::clock milliseconds] content $content]
        $self TakeEvent $jid $ev live
    }

    # Our own membership as the room has it: its event id, the room, and a
    # leave we did not send (the gateway fired our delayed leave: we are
    # still in the call, so the membership goes out again).
    method OwnEcho {jid ev} {
        if {![dict exists $Sess $jid]} return
        lassign [$self Me] me dev
        if {[dict get $ev sender] ne $me} return
        set s [dict get $Sess $jid]
        set mine 0
        if {[dict get $ev type] eq [V T_MEMBER_A]} {
            set mine [expr {[dict get $ev state_key] eq [StateKeyA $me $dev]}]
        } else {
            set mine [expr {[J jval [dict get $ev content] member device_id] eq $dev}]
        }
        if {!$mine} return
        set left [expr {[dict get $ev content] eq "" || ![llength [J jkeys [dict get $ev content]]]
            || [J jval [dict get $ev content] member membership] eq "leave"}]
        if {!$left} {
            if {[dict get $s event_id] eq ""} { dict set Sess $jid event_id [dict get $ev id] }
            if {[dict getdef $s was_out 0]} {
                dict set Sess $jid was_out 0
                $self KeyToAll $jid
            }
            return
        }
        if {[dict get $s state] in {connecting joined resuming} && ![dict get $s left_sent]
                && [dict getdef $s was_out 0] != 1} {
            jlog inform "matrixrtc: our membership in $jid was ended by the room; sent again"
            $self Again $jid
        }
    }

    # Our delayed leave fired with us in the call: a new one, then our
    # membership again. The one we restarted till now is cancelled, or, if it
    # had not fired after all, it would end the membership we write now.
    # was_out: 1 till the membership is written, 2 till the room shows it.
    method Again {jid} {
        set s [dict get $Sess $jid]
        if {[dict get $s restart] ne ""} { tacky::clock after cancel [dict get $s restart] }
        dict set Sess $jid restart ""
        if {[dict get $s delay_id] ne ""} {
            $self Iq set [$self Gateway $jid] [j delayed -ns $::tacky::xmpp::client::matrixrtc::NS \
                -id [dict get $s delay_id] -action cancel] [myproc Ignore]
        }
        dict set Sess $jid delay_id ""
        dict set Sess $jid was_out 1
        $self AskRoomNow $jid "" [mymethod SendDelayedLeave $jid]
    }

    # Our key in use to every member: those who saw us out dropped it, and
    # nothing else would have us send it again.
    method KeyToAll {jid} {
        set index [dict get $Sess $jid key_index]
        if {$index < 0} return
        lassign [$self Me] me dev
        foreach k [dict keys [dict create {*}[$self Live $jid]]] {
            if {$k ne "$me|$dev"} { $self SendKey $jid $k $index }
        }
    }

    # Members came or went: keys, peers, rows, the host's state.
    method MembersMoved {jid before} {
        set now [tacky::clock milliseconds]
        set live [$self Live $jid $now]
        set after [dict keys [dict create {*}$live]]
        lassign [$self Me] me dev
        set own $me|$dev
        if {[dict exists $Sess $jid]} {
            set s [dict get $Sess $jid]
            if {[dict get $s state] in {connecting joined resuming}} {
                foreach k $after {
                    if {$k ne $own && $k ni $before} { $self PeerJoined $jid $k [dict get [dict create {*}$live] $k] }
                }
                foreach k $before {
                    if {$k ne $own && $k ni $after} { $self PeerLeft $jid $k "left the call" }
                }
                if {[dict get $s state] eq "joined"} { $self PolicyMembership $jid }
            }
            foreach k $after {
                if {$k ne $own && $k ni $before && [dict exists $Sess $jid]} { $self EarlyKeys $jid $k }
            }
        } else {
            # Out of the call: a call with nobody left in it is over; one
            # another device of ours is in was answered there (its ring
            # here stops, never missed).
            set others [lsearch -all -inline -not -exact $after $own]
            if {![llength $others]} {
                $self SettleRows $jid ended
            } elseif {[dict exists $Ringing $jid]} {
                foreach {k m} $live {
                    if {[dict get $m user] eq $me && [dict get $m device] ne $dev} {
                        $self SettleRows $jid elsewhere
                        break
                    }
                }
            }
        }
        if {$before ne $after} {
            set others [lsearch -all -inline -not -exact $after $own]
            $client emit groupcall <Changed> -jid $jid -chat [$self ChatOf $jid] \
                -active [expr {[llength $after] > 0}] -count [llength $after] \
                -joined [dict exists $Sess $jid] -kind matrixrtc
        }
        $self Touch $jid
    }

    # =====================================================================
    # Ringing and the invite rows
    # =====================================================================

    method OnNotification {jid ev} {
        set evid [dict get $ev id]
        if {$evid ne "" && $evid in $Rung} return
        lassign [$self Me] me
        if {[dict get $ev sender] eq $me} return
        set c [dict get $ev content]
        if {$c eq ""} return
        set r [RingOf $c [dict get $ev ts]]
        if {![dict get $r ring]} return
        if {[dict exists $Sess $jid]} return
        # Only from someone in the call: a ring with no membership behind
        # it rings nobody (MSC4075).
        set from ""
        foreach {k m} [$self Live $jid] {
            if {[dict get $m user] eq [dict get $ev sender]} { set from $m; break }
        }
        if {$from eq ""} {
            jlog inform "matrixrtc: a ring in $jid from [dict get $ev sender], who is in no call, ignored"
            return
        }
        # An id no JID at the gateway stands for: nobody to show as ringing.
        if {[MxidJid [dict get $from user] [$self Gateway $jid]] eq ""} {
            jlog inform "matrixrtc: a ring in $jid from [dict get $ev sender], an id with no JID, ignored"
            return
        }
        lappend Rung $evid
        if {[llength $Rung] > 256} { set Rung [lrange $Rung end-255 end] }
        set now [tacky::clock milliseconds]
        set late [expr {$now > [dict get $r deadline] + [V RING_SLACK_MS]}]
        set sender [dict get $ev sender]
        # A legacy call (m.call.*) in the same DM: the first one rings
        # (Crossing, below).
        if {!$late && [$self Crossing $jid $evid $sender [dict get $r video]]} return
        set ts [$self InviteRow $jid $sender [dict get $r video] [expr {$late ? "missed" : ""}] $evid]
        if {$ts eq "" || $late} return
        $client emit groupcall <Invited> -jid $jid -from [MxidJid $sender [$self Gateway $jid]] \
            -chat [$self ChatOf $jid] -timestamp $ts -video [dict get $r video] -kind matrixrtc
        set wait [expr {max(0, [dict get $r deadline] + [V RING_SLACK_MS] - $now)}]
        dict set Ringing $jid [expr {$now + $wait}]
        tacky::clock after $wait [mymethod RingOver $jid $ts]
    }

    # A legacy call and a MatrixRTC call in one DM (the peer's m.call.invite
    # and its RTC ring, either first, or one of ours against one of
    # theirs): the first one rings and the second is turned away, told as
    # a groupcall <Warning> -code call-crossed. Here a MatrixRTC ring from
    # SENDER (event EVID) meets the DM's legacy calls: one ringing here or
    # up turns the ring away with MSC4310's decline (its row declined);
    # our own legacy call still unanswered is hung up and the peer's
    # MatrixRTC call joined in its place -- only when SENDER is the DM's
    # peer (the Fable review of r13, M12; anyone else's ring rings as any
    # other) --, since the peer answered in the
    # only kind it speaks (Element X has no legacy calls). 1 when the ring
    # was dealt with here. The other order is matrixcall.tcl's (Invited:
    # a legacy invite while Busy is hung up user_busy).
    method Crossing {jid evid sender video} {
        if {[RoomShaped $jid]} { return 0 }
        set m [$self Matrix]
        if {$m eq "" || ![$client has calls]} { return 0 }
        set chat [$self ChatOf $jid]
        if {[catch {[$self GwModule] Calls OutstandingTo $chat} ours]} { set ours {} }
        if {[catch {[$self GwModule] Calls LiveIn $chat} live]} { set live {} }
        set theirs [lmap sid $live { if {$sid in $ours} continue; set sid }]
        if {[llength $theirs]} {
            jlog inform "matrixrtc: a MatrixRTC ring in $jid while a legacy call is there: declined"
            $self SendDecline $jid $evid
            $self InviteRow $jid $sender $video declined $evid
            $self Crossed $jid "[string range $sender 1 end] called again with a MatrixRTC call while the first call rang; it was declined"
            return 1
        }
        if {![llength $ours]} { return 0 }
        # Only the DM's peer answers our call: a third member of the room
        # ringing is an ordinary ring, our legacy call left as it is.
        set peer ""
        catch {set peer [[$self GwModule] PeerMxid $jid]}
        if {$peer eq "" || $sender ne $peer} {
            jlog inform "matrixrtc: a MatrixRTC ring in $jid from $sender, not the peer ($peer), while our legacy call is out: rings as any"
            return 0
        }
        # A MatrixRTC call in a chat without encryption is none we can join
        # (OnSealed): our call is kept, and the ring rings as any.
        if {![$m ChatWasEncrypted $jid]} { return 0 }
        set v $video
        foreach sid $ours {
            if {![catch {$client calls DriverState $sid} st] && $st ne "" && [dict get $st video]} { set v 1 }
            jlog inform "matrixrtc: our legacy call $sid in $jid hung up for the peer's MatrixRTC call"
            catch {$client calls hangup -sid $sid}
        }
        $self InviteRow $jid $sender $video "" $evid
        $self Crossed $jid "[string range $sender 1 end] answered with a MatrixRTC call; the call goes on in it"
        if {[catch {$self Join $jid $v 0 join} err]} {
            jlog inform "matrixrtc: the peer's MatrixRTC call in $jid not joined: $err"
            $self SettleRows $jid missed
        }
        return 1
    }

    # A <Warning> -code call-crossed of the chat JID's call.
    method Crossed {jid why} {
        $client emit groupcall <Warning> -jid $jid -reason $why -kind matrixrtc -code call-crossed
    }

    # Whether a MatrixRTC call holds the DM CHAT: we are in it (or joining,
    # or starting it), or its ring rings here. matrixcall.tcl turns a
    # legacy m.call.invite away while it does. Not for a ring in a chat
    # known to be unencrypted, whose call we could not join (OnSealed): the legacy
    # one may be the only one to take.
    method Busy {chat} {
        if {$chat eq "" || [catch {Bare $chat} jid]} { return 0 }
        if {[dict exists $Sess $jid]} { return 1 }
        if {![dict exists $Ringing $jid] || [tacky::clock milliseconds] >= [dict get $Ringing $jid]} { return 0 }
        set m [$self Matrix]
        if {$m eq ""} { return 1 }
        set room [$m RoomOf $jid]
        expr {$room eq "" || [$m Get room/$room] eq "" || [$m RoomSaysSealed $room]}
    }

    # The ring's lifetime is over: a row still pending was missed.
    method RingOver {jid ts} {
        dict unset Ringing $jid
        set chat [$self ChatOf $jid]
        set at [$client message messagestore inviteAt $chat $ts]
        if {$at eq "" || [dict get $at state] ne ""} return
        $client message messagestore setInviteState $chat $ts missed
        $client message EmitMessagePatch $chat $ts
    }

    method Ms {args} { $client message messagestore {*}$args }

    method InviteId {jid} {
        set room [$self RoomId $jid]
        if {$room eq ""} { set room $jid }
        return "$room#[V APP]"
    }

    method RoomId {jid} {
        if {[dict exists $Sess $jid] && [dict get $Sess $jid room] ne ""} { return [dict get $Sess $jid room] }
        set m [$self Matrix]
        set room ""
        catch {set room [$m RoomOf $jid]}
        if {$room ne ""} { return $room }
        dict for {k ev} [dict getdef $Ev $jid {}] {
            if {[dict get $ev room] ne ""} { return [dict get $ev room] }
        }
        return ""
    }

    # The call-invite row of a ring (event EVID) from SENDER: its
    # timestamp, "" when not written.
    method InviteRow {jid sender video state evid} {
        if {![$client has message]} { return "" }
        set chat [$self ChatOf $jid]
        set gw [$self Gateway $jid]
        set inviter [MxidJid $sender $gw]
        set from [if {[RoomShaped $jid]} {string cat "$jid/[string range $sender 1 end]"} else {string cat $inviter}]
        set invite [dict create kind call room $jid id [$self InviteId $jid] video $video \
            inviter $inviter matrixrtc 1]
        # The ring's event id, what our decline relates to (MSC4310).
        if {$evid ne ""} { dict set invite ring $evid }
        set ts [tacky::clock microseconds]
        set msg [dict create timestamp $ts chat_jid $chat from_jid $from \
            body [expr {$video ? "Group video call" : "Group call"}] server_status "" \
            invite $invite invite_state $state]
        # The ring's event id tells two rings of one call apart (two rows
        # with no id within a second would be taken for one).
        if {$evid ne ""} { dict set msg origin_id $evid }
        set inserted [dict get [$self Ms store [list $msg]] inserted]
        if {![llength $inserted]} { return "" }
        set row [lindex [$self Ms get ids $chat $inserted] 0]
        $client emit message <New> -jid $chat -message $row
        catch {$client message EmitTail $chat}
        dict get $row timestamp
    }

    # Every pending row of the chat's call becomes STATE.
    method SettleRows {jid state} {
        dict unset Ringing $jid
        if {![$client has message]} return
        set chat [$self ChatOf $jid]
        foreach row [$self Ms invitesById $chat [$self InviteId $jid]] {
            lassign $row ts st
            if {$st ne ""} continue
            $self Ms setInviteState $chat $ts $state
            $client message EmitMessagePatch $chat $ts
        }
    }

    # A decline (MSC4310, `m.relates_to` the ring it turns down). Our own
    # other device's settles our ring here. Someone else's of the ring we
    # sent: in a DM the peer's ends our call (nobody else is coming: the
    # ring stops, <Left> and the ended <State> say `declined`, the chat's
    # call row reads declined), unless the peer is in the call already; in
    # a room it marks that member only (the state's `declined`), the call
    # going on for whoever joins.
    method OnDecline {jid ev} {
        lassign [$self Me] me
        set c [dict get $ev content]
        set relates [if {$c ne ""} {J jval $c m.relates_to event_id}]
        set sender [dict get $ev sender]
        if {$sender eq $me} {
            $self SettleRows $jid declined
            return
        }
        if {![dict exists $Sess $jid] || ![dict get $Sess $jid ours]} return
        set ring [dict getdef [dict get $Sess $jid] ring_id ""]
        if {$ring eq "" || $relates ne $ring} {
            jlog inform "matrixrtc: a decline in $jid of no ring of ours ($relates) ignored"
            return
        }
        foreach {k m} [$self Live $jid] {
            if {[dict get $m user] eq $sender} {
                jlog inform "matrixrtc: a decline in $jid from $sender, who is in the call, ignored"
                return
            }
        }
        if {[RoomShaped $jid]} {
            dict set Sess $jid declined $sender 1
            $self Touch $jid
            return
        }
        set peer ""
        catch {set peer [[$self GwModule] PeerMxid $jid]}
        if {$peer eq "" || $sender ne $peer} return
        jlog inform "matrixrtc: $sender declined our call in $jid"
        $self Leave $jid declined
    }

    # =====================================================================
    # Joining
    # =====================================================================

    method Refuse {verb why} {
        return -code error -errorcode [list TACKY GROUPCALL MATRIXRTC] "$verb: $why"
    }

    # groupcall start on a Matrix chat.
    method Start {args} {
        array set opts {-chat "" -video 0}
        array set opts $args
        if {$opts(-chat) eq ""} { error "start: -chat required" }
        $self Join [Bare $opts(-chat)] [expr {$opts(-video) ? 1 : 0}] 1 start
        return
    }

    # groupcall join on a Matrix chat (-jid, or the invite row's -chat).
    method JoinVerb {args} {
        array set opts {-jid "" -video 0 -chat "" -id "" -timestamp ""}
        array set opts $args
        set jid [if {$opts(-jid) ne ""} {string cat $opts(-jid)} else {string cat $opts(-chat)}]
        if {$jid eq ""} { error "join: -jid required" }
        $self Join [Bare $jid] [expr {$opts(-video) ? 1 : 0}] 0 join
        return
    }

    method Join {jid video ours verb} {
        if {[dict exists $Sess $jid]} return
        dict unset Ringing $jid
        if {!$Native} { $self Refuse $verb "this build has no MatrixRTC" }
        if {![$self Enabled]} { $self Refuse $verb "Matrix is off (olm_enabled)" }
        if {![$self GwRtc $jid]} { $self Refuse $verb "the chat's gateway does not carry MatrixRTC calls" }
        if {[$client has calls] && [set why [$client calls Blocked]] ne ""} { $self Refuse $verb $why }
        calls_require_media $verb
        if {![$client iq IsLive]} { error "not connected" }
        lassign [$self Me] me dev
        if {$me eq "" || $dev eq ""} { $self Refuse $verb "this device is not registered with the gateway yet" }
        dict set Sess $jid [dict create jid $jid chat [$self ChatOf $jid] room [$self RoomId $jid] \
            state joining gen A video $video ours $ours focus "" jwt "" sfu "" \
            member_id [NewId] delay_id "" event_id "" created [tacky::clock milliseconds] \
            since 0 lk "" ws "" ws_error "" pcs {} cryptor "" e2ee "" pending_keys {} peer_keys {} policy "" key_index -1 keys {} \
            participants {} identities {} streams {} track_ids {} preview {} published {} lost {} pub_busy 0 sub_sdp "" tries 0 lost_at "" resume "" restart "" refresh "" \
            tick "" left_sent 0 warning "" peers {} gen_n [incr Seq] verb $verb sid "" \
            camera $video adding "" muted 0 got_keys {} early_keys {} held {} unsubscribed {} key_wait {} resent {} \
            speakers {} mutes {} level_timer "" level_sent "" \
            screen {} sharing {} screens {} lktracks {} track_src {} deaf 0 audio_sids {} listen_off {} \
            watch {} watch_told {} screen_sids {} gated {} screen_last {} ptracks {}]
        $self Touch $jid
        if {![$self FrameCapable]} {
            # Element encrypts every call's frames; a backend that cannot
            # hand us its frames cannot take part (media ABI 1.6).
            $self Fail $jid no-e2ee "this device's media cannot encrypt a MatrixRTC call"
            return
        }
        $self AskSealed $jid [dict get $Sess $jid gen_n]
    }

    method AskSealed {jid n} {
        if {![$self Current $jid $n]} return
        [$self GwModule] CallSealed $jid [dict get $Sess $jid ours] [mymethod OnSealed $jid $n]
    }

    # The gateway has us not in the room: asked again till a join under way
    # is through. Nothing of the call is written before.
    method NotInYet {jid n} {
        set now [tacky::clock milliseconds]
        if {![dict exists $Sess $jid room_wait]} { dict set Sess $jid room_wait $now }
        if {![RoomShaped $jid] || $now - [dict get $Sess $jid room_wait] >= [V ROOM_WAIT_MS]} {
            $self Fail $jid "" [expr {[RoomShaped $jid] ? "we are not in the room" : "there is no such chat"}]
            return
        }
        tacky::clock after [V ROOM_ASK_MS] [mymethod AskSealed $jid $n]
    }

    # Whether the room is encrypted (1, 0, or "" with WHY where the gateway
    # did not say). In one that is not, Element Call sends its media in the
    # clear and takes ours, always encrypted, for sound: a loud noise.
    method OnSealed {jid n sealed {why ""}} {
        if {![$self Current $jid $n]} return
        if {$sealed eq "missing"} { $self NotInYet $jid $n; return }
        if {$sealed eq ""} {
            $self Fail $jid "" "the gateway did not say whether the room is encrypted ($why)"
            return
        }
        if {!$sealed} {
            $self Fail $jid room-unencrypted "the room is not encrypted, and no call of ours goes without encryption"
            return
        }
        # The room the gateway has just named: the one known when the call
        # was asked for may be the chat's room before it.
        set m [$self Matrix]
        if {$m ne "" && [set room [$m RoomOf $jid]] ne ""} {
            dict set Sess $jid room $room
            $self ForgetOtherRooms $jid $room
        }
        set types [list [V T_MEMBER_A] {*}[V T_MEMBER_B] {*}[V T_SLOT]]
        $self Iq get $jid [j room-state -ns $::tacky::xmpp::client::matrixrtc::NS {
            foreach t $types { j type -body $t }
        }] [mymethod OnRoomState $jid $n]
    }

    method OnRoomState {jid n verdict answer} {
        if {![$self Current $jid $n]} return
        if {$verdict eq "ok"} {
            set rs [xsearch $answer room-state -ns $::tacky::xmpp::client::matrixrtc::NS -get node]
            set now [tacky::clock milliseconds]
            xsearch $rs state -script st {
                set ev [dict create type [xsearch $st -get @type] id [xsearch $st -get @id] \
                    room [xsearch $st -get @room] sender [xsearch $st -get @sender] \
                    ts [xsearch $st -get @ts] state_key [xsearch $st -get @state_key] \
                    sticky_ms [xsearch $st -get @sticky_ms] recv $now content ""]
                if {![string is wide -strict [dict get $ev ts]]} { dict set ev ts $now }
                set text [string trim [xsearch $st -get body]]
                if {$text ne "" && ![catch {J jparse $text} c]} { dict set ev content $c }
                $self TakeEvent $jid $ev state
            }
        } elseif {[lindex $answer 0] ne "item-not-found"} {
            $self Fail $jid "" "the gateway did not answer the call's state ([lindex $answer 0])"
            return
        } elseif {[RoomShaped $jid]} {
            # Else we would sit in the call alone, its members unknown.
            $self NotInYet $jid $n
            return
        }
        $self Transports $jid [mymethod OnFocusTransports $jid $n]
    }

    method OnFocusTransports {jid n tr} {
        if {![$self Current $jid $n]} return
        set live [$self Live $jid]
        lassign [$self Me] me dev
        set others {}
        foreach {k m} $live { if {$k ne "$me|$dev"} { lappend others $k $m } }
        set focus [ChooseFocus $others [dict get $tr transports]]
        set gen [WriteGen $others [dict get $tr format]]
        if {$focus eq ""} {
            $self Fail $jid no-focus "no server to hold the call: the gateway names none and nobody is in the call"
            return
        }
        set private [$self PrivateFocus]
        set url [if {[dict get $focus gen] eq "A"} {dict get $focus livekit_service_url} else {dict get $focus url}]
        set schemes [expr {[dict get $focus gen] eq "A" ? {https} : {wss}}]
        if {![UrlOk $url $schemes $private]} {
            $self Fail $jid focus-untrusted "the call's server is not one this device dials: $url"
            return
        }
        # A member's generation B focus needs B's token; ours is the
        # format's generation.
        if {[dict get $focus gen] eq "B"} { set gen B }
        dict set Sess $jid focus $focus
        dict set Sess $jid gen $gen
        jlog inform "matrixrtc: $jid's call on $url (generation [dict get $focus gen], writing $gen)"
        if {[dict get $Sess $jid ours]} {
            $client emit groupcall <Started> -jid $jid -chat [$self ChatOf $jid] \
                -kind matrixrtc -focus [$self FocusView $jid]
        }
        $self Touch $jid
        if {$gen eq "B" && ![$self SlotOpen $jid]} {
            $self Send $jid [V W_SLOT] [J jobj application [J jobj type [J jstr m.call]] \
                slot_id [J jstr [V SLOT]] \
                {*}[expr {[$self RoomEncrypted $jid] ? [list encryption [J jobj type [J jstr org.matrix.msc4143.per_member]]] : {}}]] \
                [dict create state_key [V SLOT]] [mymethod OnSlotSent $jid $n]
            return
        }
        $self SendDelayedLeave $jid
    }

    method SlotOpen {jid} {
        dict for {k ev} [dict getdef $Slots $jid {}] {
            if {$k eq [V SLOT] && [dict get $ev content] ne "" && [llength [J jkeys [dict get $ev content]]]} { return 1 }
        }
        return 0
    }

    # No power to open the slot: generation A then, as MSC4143's rooms
    # without one are written.
    method OnSlotSent {jid n verdict answer} {
        if {![$self Current $jid $n]} return
        if {$verdict ne "ok"} {
            if {[dict get $Sess $jid focus gen] eq "B"} {
                $self Fail $jid "" "the room's call slot could not be opened ([lindex $answer 0])"
                return
            }
            dict set Sess $jid gen A
        }
        $self SendDelayedLeave $jid
    }

    # Our leave, as the gateway sends it when we stop restarting it (the
    # dead man's switch, MSC4140).
    method LeaveContent {jid} {
        set s [dict get $Sess $jid]
        lassign [$self Me] me dev
        if {[dict get $s gen] eq "A"} { return [list [J jobj] [dict create state_key [StateKeyA $me $dev]]] }
        list [ContentB $me $dev [dict get $s member_id] [dict get $s focus] [dict get $s video] leave] \
            [dict create sticky_ms [V STICKY_MS]]
    }

    method MemberType {jid} {
        expr {[dict get $Sess $jid gen] eq "A" ? [V T_MEMBER_A] : [V W_MEMBER_B]}
    }

    method SendDelayedLeave {jid} {
        set n [dict get $Sess $jid gen_n]
        lassign [$self LeaveContent $jid] content opts
        dict set opts delay_ms [V DELAY_MS]
        $self Send $jid [$self MemberType $jid] $content $opts [mymethod OnDelayedSent $jid $n]
    }

    method OnDelayedSent {jid n verdict answer} {
        if {![$self Current $jid $n]} return
        if {$verdict ne "ok" && [$self StickyRefused $jid $answer]} return
        if {$verdict eq "ok" && [dict get $answer delay_id] ne ""} {
            dict set Sess $jid delay_id [dict get $answer delay_id]
            # Its time runs from now, not from our membership's answer.
            $self ArmRestart $jid
        } else {
            # No delayed events at this gateway: our membership is sent
            # again before it expires instead (js-sdk's fallback).
            jlog inform "matrixrtc: no delayed leave in $jid ([lindex $answer 0]); the membership is refreshed instead"
        }
        $self SendMembership $jid
    }

    method SendMembership {jid} {
        set s [dict get $Sess $jid]
        set n [dict get $s gen_n]
        lassign [$self Me] me dev
        if {[dict get $s gen] eq "A"} {
            set content [ContentA $me $dev "$me:$dev" [dict get $s created] [dict get $s focus] [dict get $s video]]
            set opts [dict create state_key [StateKeyA $me $dev]]
        } else {
            set content [ContentB $me $dev [dict get $s member_id] [dict get $s focus] [dict get $s video] join]
            set opts [dict create sticky_ms [V STICKY_MS]]
        }
        dict set Sess $jid left_sent 0
        $self Send $jid [$self MemberType $jid] $content $opts [mymethod OnMemberSent $jid $n]
    }

    # A gateway that sends no sticky event yet (1.3.0) answers a generation
    # B membership feature-not-implemented: on the gateway's own generation
    # A focus the membership is written as generation A instead (the
    # delayed leave first, again); on a generation B member's focus the
    # call cannot be joined. 1 when it was that refusal.
    method StickyRefused {jid answer} {
        if {[lindex $answer 0] ne "feature-not-implemented" || [dict get $Sess $jid gen] ne "B"} { return 0 }
        if {[dict get $Sess $jid focus gen] eq "B"} {
            $self Fail $jid "" "the gateway cannot write a membership of this call's kind (MatrixRTC's sticky events) yet"
            return 1
        }
        jlog inform "matrixrtc: no sticky events at $jid's gateway; our membership is written as generation A"
        dict set Sess $jid gen A
        $self SendDelayedLeave $jid
        return 1
    }

    method OnMemberSent {jid n verdict answer} {
        if {![$self Current $jid $n]} return
        if {$verdict ne "ok" && [$self StickyRefused $jid $answer]} return
        if {$verdict ne "ok"} {
            lassign $answer cond app
            set why [expr {$app eq "power-level" ? "the room does not let you join its calls"
                : "the gateway refused our membership ([Why $answer])"}]
            $self Fail $jid "" $why
            return
        }
        if {[dict get $answer event] ne ""} { dict set Sess $jid event_id [dict get $answer event] }
        if {[dict getdef [dict get $Sess $jid] was_out 0] == 1} { dict set Sess $jid was_out 2 }
        $self SaveRow $jid
        $self ArmRestart $jid
        if {[dict get $Sess $jid state] ne "joining"} return
        if {[dict get $Sess $jid ours] && ![dict exists $Sess $jid rang]} {
            dict set Sess $jid rang 1
            set peer [if {![RoomShaped $jid]} {[$self GwModule] PeerMxid $jid}]
            $self Send $jid [V W_NOTIFY] [RingContent $peer [dict get $Sess $jid event_id] \
                [dict get $Sess $jid video] [tacky::clock milliseconds]] {} [mymethod OnRingSent $jid $n]
        }
        $self WaitRoom $jid $n 0
    }

    # Our ring's event id, what a decline of it relates to (MSC4310).
    method OnRingSent {jid n verdict answer} {
        if {![$self Current $jid $n] || $verdict ne "ok"} return
        dict set Sess $jid ring_id [dict get $answer event]
    }

    # The room id, needed for the token and the keys: a DM made by our
    # first send names it only in our membership's echo.
    method WaitRoom {jid n waited} {
        if {![$self Current $jid $n]} return
        if {$waited && ![dict getdef [dict get $Sess $jid] awaiting_room 0]} return
        if {[dict get $Sess $jid room] eq ""} {
            set room [$self RoomId $jid]
            if {$room ne ""} { dict set Sess $jid room $room }
        }
        if {[dict get $Sess $jid room] ne ""} {
            dict set Sess $jid awaiting_room 0
            $self FetchToken $jid
            return
        }
        dict set Sess $jid awaiting_room 1
        if {$waited >= [V ECHO_WAIT_MS]} {
            $self Fail $jid "" "the gateway never told the call's room"
            return
        }
        tacky::clock after 100 [mymethod WaitRoom $jid $n [expr {$waited + 100}]]
    }

    # The delayed leave pushed back every RESTART_MS; a generation A
    # membership sent again before it expires, with or without a delayed
    # leave (the leave only ends it early; js-sdk refreshes in both modes).
    # A restart already on its way keeps its time.
    method ArmRestart {jid} {
        set s [dict get $Sess $jid]
        if {[dict get $s refresh] ne ""} {
            tacky::clock after cancel [dict get $s refresh]
            dict set Sess $jid refresh ""
        }
        if {[dict get $s delay_id] ne "" && [dict get $s restart] eq ""} {
            dict set Sess $jid restart [tacky::clock after [V RESTART_MS] [mymethod Restart $jid [dict get $s gen_n]]]
        }
        if {[dict get $s gen] eq "A"} {
            dict set Sess $jid refresh [tacky::clock after [expr {[V EXPIRES_MS] - [V REFRESH_HEADROOM_MS]}] \
                [mymethod Refresh $jid [dict get $s gen_n]]]
        }
    }

    method Restart {jid n} {
        if {![$self Current $jid $n]} return
        dict set Sess $jid restart [tacky::clock after [V RESTART_MS] [mymethod Restart $jid $n]]
        $self Iq set [$self Gateway $jid] [j delayed -ns $::tacky::xmpp::client::matrixrtc::NS \
            -id [dict get $Sess $jid delay_id] -action restart] [mymethod OnRestarted $jid $n]
    }

    # A delayed leave the gateway no longer has (it fired): a new one, and
    # our membership again.
    method OnRestarted {jid n verdict answer} {
        if {![$self Current $jid $n] || $verdict eq "ok"} return
        if {[lindex $answer 0] ne "item-not-found"} return
        if {[dict get $Sess $jid state] ni {connecting joined resuming}} return
        if {[dict getdef [dict get $Sess $jid] was_out 0] == 1} return
        dict set Sess $jid delay_id ""
        $self Again $jid
    }

    method Refresh {jid n} {
        if {![$self Current $jid $n]} return
        $self AskRoomNow $jid "" [mymethod RefreshNow $jid]
    }

    method RefreshNow {jid} {
        dict set Sess $jid created [tacky::clock milliseconds]
        $self SendMembership $jid
    }

    # =====================================================================
    # The token
    # =====================================================================

    method FetchToken {jid} {
        set s [dict get $Sess $jid]
        set n [dict get $s gen_n]
        set focus [dict get $s focus]
        if {[dict get $focus gen] eq "B"} {
            lassign [$self Me] me dev
            $self Iq get [$self Gateway $jid] [j livekit-token -ns $::tacky::xmpp::client::matrixrtc::NS \
                -room [dict get $s room] -slot_id [V SLOT] -member_id [dict get $s member_id] \
                -server_name [dict get $focus server_name] -url [dict get $focus url]] \
                [mymethod OnLivekitToken $jid $n]
            return
        }
        $self Iq get [$self Gateway $jid] [j openid -ns $::tacky::xmpp::client::matrixrtc::NS] \
            [mymethod OnOpenid $jid $n]
    }

    method OnLivekitToken {jid n verdict answer} {
        if {![$self Current $jid $n]} return
        if {$verdict ne "ok"} {
            $self Fail $jid "" "no token for the call's server ([lindex $answer 0])"
            return
        }
        set jwt [xsearch $answer livekit-token -ns $::tacky::xmpp::client::matrixrtc::NS -get @jwt]
        if {$jwt eq ""} { $self Fail $jid "" "no token for the call's server"; return }
        $self Connect $jid [dict get $Sess $jid focus url] $jwt
    }

    method OnOpenid {jid n verdict answer} {
        if {![$self Current $jid $n]} return
        if {$verdict ne "ok"} {
            $self Fail $jid "" "the gateway gave no OpenID token ([Why $answer])"
            return
        }
        set o [xsearch $answer openid -ns $::tacky::xmpp::client::matrixrtc::NS -get node]
        set exp [xsearch $o -get @expires_in]
        set tok [J jobj access_token [J jstr [xsearch $o -get @access_token]] \
            token_type [J jstr [xsearch $o -get @token_type]] \
            matrix_server_name [J jstr [xsearch $o -get @matrix_server_name]] \
            expires_in [J jint [expr {[string is wide -strict $exp] ? $exp : 3600}]]]
        set s [dict get $Sess $jid]
        set focus [dict get $s focus]
        set lkRoom [dict get $focus alias]
        if {$lkRoom eq ""} { set lkRoom [dict get $s room] }
        lassign [$self Me] me dev
        set body [J jtext [J jobj room [J jstr $lkRoom] openid_token $tok device_id [J jstr $dev]]]
        set url [string trimright [dict get $focus livekit_service_url] /]/sfu/get
        jlog inform "matrixrtc: a token for $jid's call asked of $url"
        $self SfuPost $url $body [mymethod OnSfuGet $jid $n]
    }

    # POST BODY to a call's JWT service; CMD hears {status N body TEXT ?error
    # E?}. It has an HTTP handle of its own, so the rule of every other
    # request of the account's is asked for here: none for a disabled
    # account (httptransfer.tcl Admit).
    method SfuPost {url body cmd} {
        set owner [$client cget -owner]
        set acc [$client AccountKey]
        if {[catch {$owner transfer Admit $acc} err opts]
                && [lrange [dict get $opts -errorcode] 0 1] eq {TACKY ACCOUNT}} {
            tacky::clock after idle [list {*}$cmd [dict create status 0 error $err body ""]]
            return
        }
        set post $::tacky::xmpp::client::matrixrtc::HttpPost
        # A host without sockets of its own (the browser worker, -transfer
        # memory) has the page's fetch make the POST (HttpPostHost).
        if {$post eq "::tacky::xmpp::client::matrixrtc::HttpPostReal"
                && ![catch {$owner transfer backend} backend] && $backend ne "builtin"} {
            set post [list ::tacky::xmpp::client::matrixrtc::HttpPostHost $owner $acc]
        }
        {*}$post $url $body [$self PrivateFocus] [$self Net] $cmd
    }

    # lk-jwt-service's answer {url, jwt}.
    method OnSfuGet {jid n done} {
        if {![$self Current $jid $n]} return
        set status [dict getdef $done status 0]
        if {$status != 200} {
            set why [dict getdef $done error ""]
            if {$why eq ""} { set why "HTTP $status" }
            $self Fail $jid "" "the call's server gave no token ($why)"
            return
        }
        if {[catch {J jparse [dict get $done body]} r]} {
            $self Fail $jid "" "the call's server answered no JSON"
            return
        }
        set url [J jval $r url]
        set jwt [J jval $r jwt]
        set private [$self PrivateFocus]
        if {$jwt eq "" || ![UrlOk $url {wss} $private]} {
            $self Fail $jid focus-untrusted "the call's server named no usable SFU: $url"
            return
        }
        $self Connect $jid $url $jwt
    }

    # The other SFUs the members publish on (the engine's Subs): a
    # generation A member under multi_sfu on its first focus with a JWT
    # service, one under oldest_membership on the oldest member's (where
    # Element Call puts it); not ours, and only a URL this device dials
    # (UrlOk). {URL FOCUS ..}. Generation B calls have one SFU here (1.3.x).
    method SubFoci {jid} {
        set s [dict get $Sess $jid]
        set ours [dict get $s focus]
        if {$ours eq "" || [dict get $ours gen] ne "A"} { return {} }
        set ourUrl [dict get $ours livekit_service_url]
        set live [$self Live $jid]
        if {![llength $live]} { return {} }
        lassign [$self Me] me dev
        set oldest [lindex $live 1]
        set private [$self PrivateFocus]
        set out {}
        foreach {k m} $live {
            if {$k eq "$me|$dev" || [dict get $m gen] ne "A"} continue
            set from [expr {[dict get $m selection] eq "multi_sfu" ? $m : $oldest}]
            if {[dict get $from gen] ne "A"} continue
            set f [lindex [dict get $from foci] 0]
            if {$f eq ""} continue
            set url [dict get $f livekit_service_url]
            if {$url eq "" || $url eq $ourUrl || ![UrlOk $url {https} $private]} continue
            dict set out $url [dict merge {gen A} $f]
        }
        return $out
    }

    # A token for one of those: our OpenID token from the gateway, then the
    # focus's /sfu/get, {*}CMD ok URL JWT or {*}CMD error WHY.
    method SubToken {jid focus cmd} {
        $self Iq get [$self Gateway $jid] [j openid -ns $::tacky::xmpp::client::matrixrtc::NS] \
            [mymethod SubOnOpenid $jid $focus $cmd]
    }

    method SubOnOpenid {jid focus cmd verdict answer} {
        if {![dict exists $Sess $jid]} return
        if {$verdict ne "ok"} { {*}$cmd error "the gateway gave no OpenID token ([Why $answer])"; return }
        set o [xsearch $answer openid -ns $::tacky::xmpp::client::matrixrtc::NS -get node]
        set exp [xsearch $o -get @expires_in]
        set tok [J jobj access_token [J jstr [xsearch $o -get @access_token]] \
            token_type [J jstr [xsearch $o -get @token_type]] \
            matrix_server_name [J jstr [xsearch $o -get @matrix_server_name]] \
            expires_in [J jint [expr {[string is wide -strict $exp] ? $exp : 3600}]]]
        set lkRoom [dict getdef $focus alias ""]
        if {$lkRoom eq ""} { set lkRoom [dict get $Sess $jid room] }
        lassign [$self Me] me dev
        set body [J jtext [J jobj room [J jstr $lkRoom] openid_token $tok device_id [J jstr $dev]]]
        set url [string trimright [dict get $focus livekit_service_url] /]/sfu/get
        jlog inform "matrixrtc: a token for $jid's call asked of $url (a member's SFU)"
        $self SfuPost $url $body [mymethod SubOnSfuGet $jid $cmd]
    }

    method SubOnSfuGet {jid cmd done} {
        if {![dict exists $Sess $jid]} return
        set status [dict getdef $done status 0]
        if {$status != 200} {
            set why [dict getdef $done error ""]
            if {$why eq ""} { set why "HTTP $status" }
            {*}$cmd error $why
            return
        }
        if {[catch {J jparse [dict get $done body]} r]} { {*}$cmd error "no JSON"; return }
        set url [J jval $r url]
        set jwt [J jval $r jwt]
        if {$jwt eq "" || ![UrlOk $url {wss} [$self PrivateFocus]]} { {*}$cmd error "no usable SFU: $url"; return }
        {*}$cmd ok $url $jwt
    }

    # =====================================================================
    # A call's frames: their state, and the keys that came
    # =====================================================================

    # tacky::media::e2ee: a participant's frames went bad (decryptionFailed,
    # missingKey) or came back (ok), as the host's or the page's cryptor
    # reports them (frameCryptorState) or ours does (CryptorEvents). Gone
    # bad, our current key goes to that member's device again over Olm, at
    # most once in RESEND_MS (MatrixRTC has no message asking a member for
    # its key: theirs comes with their policy's next send or rotation, which
    # our key reaching them, and the Olm session being made again where it
    # was lost, brings about).
    # tacky::media::e2ee's -on-state, its session (E2eeId) the call JID's.
    method OnFrameStateOf {jid s participant state} { $self OnFrameState $jid $participant $state }

    method OnFrameState {jid participant state} {
        jlog inform "matrixrtc: $jid: the frames of $participant are $state"
        if {![dict exists $Sess $jid] || $state eq "ok"} return
        set index [dict get $Sess $jid key_index]
        if {$index < 0} return
        set now [tacky::clock milliseconds]
        if {$now - [dict getdef [dict get $Sess $jid resent] $participant 0] < [V RESEND_MS]} return
        dict set Sess $jid resent $participant $now
        lassign [$self Me] me dev
        foreach {k m} [$self Live $jid] {
            if {$k eq "$me|$dev" || [IdentityOf $m] ne $participant} continue
            jlog inform "matrixrtc: $jid: call key $index sent again to $k"
            $self SendKey $jid $k $index
        }
    }

    # A participant's key came (transform mode): frames that were bad are
    # taken to be good again, the cryptor saying so anew if they are not.
    method KeyCame {jid identity} {
        if {[dict get $Sess $jid e2ee] ne "transform"} return
        dict unset Sess $jid key_wait $identity
        if {[catch {::tacky::media::e2ee::status [$self E2eeId $jid]} st]} return
        if {[dict getdef $st $identity ""] in {decryptionFailed missingKey encryptionFailed internalError}} {
            catch {::tacky::media::e2ee::frame_state [$self E2eeId $jid] [dict create type frameCryptorState \
                track "" participant $identity state ok]}
        }
    }

    # =====================================================================
    # Keys
    # =====================================================================

    # The policy (livekit.tcl's PolicyMembers) told who is in the call now that
    # may have our key: one blocked, or whose user's identity changed
    # (matrix CallKeyGoes), is to it as one who left, and a new key is made.
    method PolicyMembership {jid} {
        lassign [$self Me] me dev
        set who {}
        foreach {k m} [$self Live $jid] {
            if {$k ne "$me|$dev" && [[$self Matrix] CallKeyGoes {*}[split $k |]]} { lappend who $k }
        }
        $self PolicyMembers $jid $who
    }

    # matrix <Members>: who the chat's people are to us changed.
    method OnMembers {args} {
        set jid [dict getdef $args -jid ""]
        if {[dict getdef [dict getdef $Sess $jid {}] state ""] eq "joined"} { $self PolicyMembership $jid }
    }

    # The policy's hooks (livekit.tcl RunKeyActions): a key to a member
    # (user|device), and a new index in use (our row saved).
    method PolicySend {jid to index} { $self SendKey $jid $to $index }
    method PolicyUsed {jid} { $self SaveRow $jid }

    # Key INDEX to the member TO (user|device), Olm-encrypted; a device we
    # have no keys of is asked for first, a blocked one gets nothing.
    method SendKey {jid to index} {
        set s [dict get $Sess $jid]
        if {![dict exists [dict get $s keys] $index]} return
        lassign [split $to |] user dev
        set m [$self Matrix]
        set d [dict getdef [dict create {*}[$m DevicesOf $user]] $dev ""]
        if {$d eq ""} {
            $m Query [list $user] [mymethod SendKeyQueried $jid [dict get $s gen_n] $to $index]
            return
        }
        lassign [$self Me] me mydev
        set member [if {[dict get $s gen] eq "A"} {string cat "$me:$mydev"} else {dict get $s member_id}]
        set c [CallKeyContent [dict get $s room] $mydev $member [dict get $s gen] $index \
            [dict get $s keys $index] [tacky::clock milliseconds]]
        $m SendCallKey [list $user $dev] [dict get $s room] $c [mymethod KeySent $jid $to]
    }

    method SendKeyQueried {jid n to index ok} {
        if {![$self Current $jid $n]} return
        lassign [split $to |] user dev
        if {[dict getdef [dict create {*}[[$self Matrix] DevicesOf $user]] $dev ""] eq ""} {
            jlog inform "matrixrtc: no keys of $user's device $dev; no call key sent"
            return
        }
        $self SendKey $jid $to $index
    }

    # UNREACHED: no Olm session to the device; FAILED: the gateway refused
    # its <to-device/> (matrix SendOlm).
    method KeySent {jid to unreached {failed {}}} {
        if {[llength $unreached] || [llength $failed]} { jlog inform "matrixrtc: the call key did not reach $to" }
    }

    # An Olm-sealed call key from SENDER's device DEV (olmsessions.tcl OpenOlm:
    # the device the Olm session authenticated).
    method OnKey {sender dev c} {
        set room [J jval $c room_id]
        set jid ""
        dict for {j s} $Sess {
            if {[dict get $s room] eq $room && $room ne ""} { set jid $j }
        }
        # joining: our membership is out and its members answer it with
        # their keys while our token is still asked; held below like one
        # before the JoinResponse.
        if {$jid eq "" || [dict get $Sess $jid state] ni {joining connecting joined resuming}} {
            jlog inform "matrixrtc: a call key for $room, a call we are not in, dropped"
            incr Refused
            return
        }
        set claimed [CallKeyDevice $c]
        if {$claimed eq "" || $claimed ne $dev} {
            jlog inform "matrixrtc: a call key from $sender claiming device $claimed over $dev's session dropped"
            incr Refused
            return
        }
        set m [dict getdef [dict create {*}[$self Live $jid]] $sender|$dev ""]
        set ik [CallKeyOf $c]
        if {$m eq "" && $ik ne ""} {
            # A device sends its key beside its membership, and either may
            # come first.
            jlog inform "matrixrtc: a call key from $sender $dev, who is not in $jid's call yet, held"
            set held [lrange [dict get $Sess $jid early_keys] end-[expr {[V EARLY_KEYS] - 2}] end]
            dict set Sess $jid early_keys [list {*}$held [list [tacky::clock milliseconds] $sender $dev $c]]
            return
        }
        lassign $ik index key
        if {$ik eq ""} {
            jlog inform "matrixrtc: a malformed call key from $sender $dev dropped"
            incr Refused
            return
        }
        set identity [IdentityOf $m]
        if {$identity eq [$self SelfIdentity $jid]} {
            # Our own sending ring is filled by us alone.
            jlog inform "matrixrtc: a call key from $sender $dev under our own identity dropped"
            incr Refused
            return
        }
        if {[dict getdef [dict get $Sess $jid] e2ee ""] eq ""} {
            # Before the JoinResponse: set once the frame E2EE is open; one
            # key per sender and index (a resend replaces it).
            set held {}
            foreach {i x k} [dict get $Sess $jid pending_keys] {
                if {$i eq $identity && $x == $index} continue
                lappend held $i $x $k
            }
            dict set Sess $jid pending_keys [list {*}$held $identity $index $key]
        } else {
            $self E2ee set_key $jid $identity $index $key
            $self KeyCame $jid $identity
        }
        dict set Sess $jid got_keys $identity 1
        # Kept for a full rejoin (Teardown REJOIN): the members do not send
        # their keys again for a reconnect of ours to the SFU.
        dict set Sess $jid peer_keys $identity $index $key
        jlog inform "matrixrtc: call key $index of $sender $dev taken for $jid"
        $self Touch $jid
    }

    # The member KEY is in the call: the keys held for them.
    method EarlyKeys {jid key} {
        set mine {}
        set others {}
        foreach e [dict get $Sess $jid early_keys] {
            lassign $e at sender dev
            if {[tacky::clock milliseconds] - $at >= [V EARLY_KEY_MS]} continue
            if {"$sender|$dev" eq $key} { lappend mine $e } else { lappend others $e }
        }
        dict set Sess $jid early_keys $others
        foreach e $mine { $self OnKey {*}[lrange $e 1 end] }
    }

    # =====================================================================
    # Declining
    # =====================================================================

    # groupcall decline of a Matrix ring: the row declined, and the room
    # told with MSC4310's decline (org.matrix.msc4310.rtc.decline,
    # `m.relates_to` an m.reference to the ring), a timeline event sent
    # in the clear as our ring is (the caller's client stops ringing and,
    # in a DM, ends its call; our other devices settle their rows).
    method Decline {args} {
        array set opts {-chat "" -timestamp ""}
        array set opts $args
        set at [$self Ms inviteAt $opts(-chat) $opts(-timestamp)]
        if {$at eq "" || [dict getdef [dict get $at invite] kind ""] ne "call"
                || [dict get $at state] ne ""} { return 1 }
        $self Ms setInviteState $opts(-chat) $opts(-timestamp) declined
        $client message EmitMessagePatch $opts(-chat) $opts(-timestamp)
        set inv [dict get $at invite]
        catch {dict unset Ringing [Bare [dict getdef $inv room $opts(-chat)]]}
        $self SendDecline [Bare [dict getdef $inv room $opts(-chat)]] [dict getdef $inv ring ""]
        return 1
    }

    method Invite {args} {
        error "invite: a Matrix call has no invitations; whoever is in the room may join it"
    }

    # MSC4310's decline of the ring RING (its event id) into the chat JID;
    # nothing for a ring we know no id of.
    method SendDecline {jid ring} {
        if {$ring eq ""} return
        set c [J jobj m.relates_to [J jobj rel_type [J jstr m.reference] event_id [J jstr $ring]]]
        if {[catch {$self Send $jid [V T_DECLINE] $c {} [myproc Ignore]} err]} {
            jlog inform "matrixrtc: the decline of $ring in $jid not sent: $err"
        }
    }

    # =====================================================================
    # The host's view
    # =====================================================================

    # Whether anyone is in the chat's call ("" while we do not know).
    method Liveness {jid {chat ""}} {
        set jid [Bare $jid]
        if {[dict exists $Sess $jid]} { return 1 }
        if {![dict exists $Ev $jid]} { return "" }
        expr {[llength [$self Live $jid]] > 0}
    }

}

# tacky::media::e2ee's cryptor (its -cryptor prefix) over tacky::matrixrtc's
# cryptor C, SELF our participant id: our own keys are the cryptor's
# participant "", every frame we send is under them (bind send is nothing),
# a received track is filed under its participant (the pc does not matter:
# track ids are the backend's, unique), and a remote participant's index
# rides in each frame (use_key of theirs is nothing). Each `transform` is
# a reference of its own to the cryptor; `close` comes after the driver
# cleared every pc's hook, releases them and frees the cryptor.
proc ::tacky::xmpp::client::matrixrtc::Cryptor {c self verb args} {
    variable Ctx
    set who [if {[lindex $args 0] eq $self} {string cat ""} else {lindex $args 0}]
    switch -- $verb {
        set_key   { ::tacky::matrixrtc cryptor set_key $c $who [lindex $args 1] [lindex $args 2] }
        use_key   { if {$who eq ""} { ::tacky::matrixrtc cryptor use $c [lindex $args 1] } }
        ratchet   { ::tacky::matrixrtc cryptor ratchet $c $who [lindex $args 1] }
        sif       { ::tacky::matrixrtc cryptor sif_trailer $c [lindex $args 0] }
        bind {
            lassign $args pc track participant dir
            if {$dir eq "recv"} { ::tacky::matrixrtc cryptor bind_track $c $track $participant }
        }
        unbind    { catch {::tacky::matrixrtc cryptor unbind_track $c [lindex $args 1]} }
        transform {
            set r [::tacky::matrixrtc cryptor transform $c]
            dict lappend Ctx $c [lindex $r 1]
            return $r
        }
        close {
            foreach ctx [dict getdef $Ctx $c {}] { catch {::tacky::matrixrtc cryptor release $ctx} }
            dict unset Ctx $c
            catch {::tacky::matrixrtc cryptor free $c}
        }
        default   { error "matrixrtc cryptor: unknown verb $verb" }
    }
    return
}

# The JWT service's POST (tacky::http, its own handle): JSON, a deadline,
# a size bound, no redirect, and only public addresses unless PRIVATE. NET
# is the account's way out (Net): through its proxy when it has one (every
# dial through it, the host named to it, so the public-only check, which
# resolves here, is the proxy's to make), with its anchors and accepted
# certificates. The body holds an OpenID token, so it is a secret one. CMD
# hears tacky::http's done dict. A test replaces the
# variable HttpPost.
proc ::tacky::xmpp::client::matrixrtc::HttpPostReal {url body private net cmd} {
    variable HttpHandle
    variable HttpCmds
    package require tacky::http
    if {$HttpHandle eq ""} {
        set HttpHandle [::tacky::http::open -command ::tacky::xmpp::client::matrixrtc::HttpEvents]
    }
    set id mxrtc[incr ::tacky::xmpp::client::matrixrtc::HttpSeq]
    set HttpCmds($id) $cmd
    set spec [dict create id $id method POST url $url body $body type application/json secret_body 1 \
        timeout_ms $::tacky::xmpp::client::matrixrtc::HTTP_TIMEOUT_MS \
        max_bytes $::tacky::xmpp::client::matrixrtc::HTTP_MAX \
        redirect_allowed ::tacky::xmpp::client::matrixrtc::NoRedirect]
    set proxy [dict getdef $net proxy ""]
    if {$proxy ne ""} {
        dict set spec proxy $proxy
    } elseif {!$private} {
        dict set spec public 1
    }
    if {[dict getdef $net cafile ""] ne ""} { dict set spec ca_file [dict get $net cafile] }
    if {[llength [dict getdef $net overrides {}]]} { dict set spec tls_overrides [dict get $net overrides] }
    if {[catch {::tacky::http::start $HttpHandle $spec} err]} {
        unset HttpCmds($id)
        tacky::clock after idle [list {*}$cmd [dict create status 0 error $err body ""]]
    }
}

proc ::tacky::xmpp::client::matrixrtc::NoRedirect {args} { return false }

# The same POST through the host's transfer backend (httptransfer.tcl: `memory`,
# the browser worker's, where the page's fetch moves it), for a host with
# no sockets of its own: OWNER's transfer, as account ACC. The page can
# neither be told to refuse a redirect nor to keep to public addresses, so
# an answer from any URL but the one asked is refused here, and the public
# rule is UrlOk's on the URL alone (PRIVATE and NET are not the page's to
# keep: the page's fetch has no proxy and the browser's own trust). CMD
# hears the same {status N body TEXT ?error E?} as from HttpPostReal.
proc ::tacky::xmpp::client::matrixrtc::HttpPostHost {owner acc url body private net cmd} {
    if {[catch {
        $owner transfer request -method POST -url $url -body $body -type application/json -secret-body 1 \
            -timeout $::tacky::xmpp::client::matrixrtc::HTTP_TIMEOUT_MS \
            -max-bytes $::tacky::xmpp::client::matrixrtc::HTTP_MAX -acc $acc \
            -command [list ::tacky::xmpp::client::matrixrtc::HttpHostDone $url $cmd]
    } err]} {
        tacky::clock after idle [list {*}$cmd [dict create status 0 error $err body ""]]
    }
}

proc ::tacky::xmpp::client::matrixrtc::HttpHostDone {url cmd tok result} {
    if {[dict getdef $result status error] ne "ok"} {
        set done [dict create status 0 error [dict getdef $result error "no answer"] body ""]
    } elseif {[dict getdef $result url $url] ne $url} {
        set done [dict create status 0 error "redirect refused: [dict get $result url]" body ""]
    } elseif {[string length [dict getdef $result body ""]] > $::tacky::xmpp::client::matrixrtc::HTTP_MAX} {
        set done [dict create status 0 error "too large" body ""]
    } else {
        set done [dict create status [dict getdef $result code 0] body [dict getdef $result body ""]]
    }
    if {[catch {{*}$cmd $done} msg opts]} {
        catch {{*}[interp bgerror {}] $msg $opts}
    }
}

proc ::tacky::xmpp::client::matrixrtc::HttpEvents {handle events} {
    variable HttpCmds
    foreach e $events {
        if {[dict get $e type] ne "done"} continue
        set id [dict get $e id]
        if {![info exists HttpCmds($id)]} continue
        set cmd $HttpCmds($id)
        unset HttpCmds($id)
        if {[catch {{*}$cmd $e} msg opts]} {
            catch {{*}[interp bgerror {}] $msg $opts}
        }
    }
}

namespace eval ::tacky::xmpp::client::matrixrtc {
    variable HttpSeq 0
    variable HttpCmds
    array set HttpCmds {}
    variable HttpPost ::tacky::xmpp::client::matrixrtc::HttpPostReal
    # Cryptor: tacky::matrixrtc cryptor -> the transform contexts it gave.
    variable Ctx {}
}
