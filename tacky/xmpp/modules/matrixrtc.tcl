# tacky_matrixrtc - MatrixRTC calls (MSC4143: Element Call, Element X) in
# the chats with Matrix users and rooms through a gateway that speaks
# https://ns.another.im/matrix-rtc/0 (docs/protocol/matrix-rtc-0.md) beside
# https://ns.another.im/matrix-e2e/0 (matrix.tcl). A MatrixRTC call is a group call to
# the host: `groupcall start|join|leave|decline|set_video|set_mute|set_screen_share|status|
# participants|list|in_call|get` on a Matrix chat come here (groupcall.tcl
# routes them by RtcRoute), and the groupcall events carry `-kind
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
# host's events. The native half is tacky::matrixrtc (the LiveKit client's
# binding ext/livekit under that name, over the crate tacky-livekit): the LiveKit signalling codec and state machine
# (`session`), the frame cryptor and key ring (`cryptor`) and the key
# policy (`policy`), driven from here; the SFU's WebSocket is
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
#   joining    the room's call state read, the focus chosen, our delayed
#              leave and membership sent, the token fetched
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
# from an Olm message (matrix.tcl's OnOlm hands it here: one in the clear
# never reaches us), for a room we are in a call in, from a live member,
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
# Internal (client.tcl's message chain, matrix.tcl, groupcall.tcl):
#   OnMessage STANZA       1 for the gateway's <state/> message, taken
#   OnKey SENDER DEV C     an Olm io.element.call.encryption_keys
#   OnRoomEvent CHAT ROOM F TYPE CONTENT CTX   a ring or a decline opened
#                          out of Megolm by matrix.tcl
#   Handles JID            1 when groupcall's verbs on JID are ours
#   Liveness JID           whether anyone is in the chat's call
#   OnSetting KEY VALUE    matrix_e2e_enabled
#   Advertise              our caps feature again (matrix.tcl, on finding a gateway)
#   Start JoinVerb LeaveVerb Decline SetVideo SetMute SetScreenShare Status
#   Participants List InCall Get
#                          groupcall's start, join, leave, decline,
#                          set_video, set_mute, set_screen_share, status,
#                          participants, list, in_call and get for a
#                          Matrix chat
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
    # A ring without a lifetime rings this long.
    variable RING_DEFAULT_MS 30000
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
    variable KEY_WAIT_MS 10000
    variable RESEND_MS 10000
    # The codecs a MatrixRTC call's pcs offer and answer first (design
    # section 9, risk 4: Element Call's and LiveKit's default is VP8).
    variable CODECS {video {vp8} audio {opus}}
    # The speaking indicator: the SFU's speakers said as groupcall
    # <AudioLevels> at most once in LEVEL_MS.
    variable LEVEL_MS 250
    # LiveKit's TrackSource SCREEN_SHARE (tacky-livekit's track_source).
    variable SRC_SCREEN 3
    variable HttpHandle ""
}

snit::type tacky_matrixrtc {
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
        $client bus subscribe $self <Ready> [mymethod OnReady]
        $client bus subscribe $self <Disconnect> [mymethod OnDisconnect]
        $client bus subscribe $self <Closing> [mymethod OnClosing]
        $self Advertise
    }

    destructor {
        catch {$client bus unsubscribe $self}
        dict for {jid s} $Sess { catch {$self Teardown $jid} }
        cancel_instance_timers $selfns
    }

    proc J {cmd args} { tailcall ::tacky::xmpp::matrix::$cmd {*}$args }
    proc V {name} { set ::tacky::xmpp::client::matrixrtc::$name }

    # =====================================================================
    # Predicates and settings
    # =====================================================================

    # The matrix module's instance (tacky_client installs it as
    # <client>.matrix), "" on a client without one.
    method Matrix {} {
        if {![$client has matrix]} { return "" }
        return $client.matrix
    }

    # On while the matrix module is (matrix_e2e_enabled) and the native
    # part is here.
    method Enabled {} {
        if {!$Native} { return 0 }
        set m [$self Matrix]
        expr {$m ne "" && [$m Enabled]}
    }

    method OnSetting {key value} {
        if {$key ne "matrix_e2e_enabled"} return
        $self Advertise
    }

    # https://ns.another.im/matrix-rtc/0 in our caps while the matrix module advertises
    # its own (on, and a Matrix gateway there: matrix Advertised, since
    # 1.3.0) and the native part is here; the matrix module calls this when
    # it finds a gateway.
    method Advertise {} {
        set m [$self Matrix]
        if {[$self Enabled] && ![catch {$m Advertised} a] && $a} {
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
    method Handles {jid} {
        if {$jid eq "" || [catch {Bare $jid} b]} { return 0 }
        set m [$self Matrix]
        expr {$m ne "" && ![catch {$m IsMatrix $b} is] && $is}
    }

    # Whether the gateway of JID does MatrixRTC.
    method GwRtc {jid} {
        set m [$self Matrix]
        if {$m eq ""} { return 0 }
        expr {[$m GatewayHas [jid domain $jid] $::tacky::xmpp::client::matrixrtc::NS]}
    }

    # The account's own Matrix user and device.
    method Me {} { list [[$self Matrix] OwnMxid] [[$self Matrix] OwnDevice] }

    # =====================================================================
    # The seam: tacky::matrixrtc, tacky::core::net::ws, tacky::media
    # =====================================================================

    method Lk {args} { ::tacky::matrixrtc {*}$args }

    method WsConnect {url cmd ev} {
        set net [$self Net]
        set opts {}
        if {[dict get $net proxy] ne ""} { lappend opts -proxy [dict get $net proxy] }
        if {[dict get $net cafile] ne ""} { lappend opts -cafile [dict get $net cafile] }
        if {[llength [dict get $net overrides]]} { lappend opts -overrides [dict get $net overrides] }
        ::tacky::core::net::ws::connect $url {*}$opts \
            -timeout $::tacky::xmpp::client::matrixrtc::WS_TIMEOUT_MS -command $cmd -event $ev
    }

    # How the account reaches the SFU and the JWT service, as its XMPP
    # stream reaches its server: its route (the SOCKS5 proxy its proxy, Tor
    # or I2P setting makes, account.tcl Route; "" for direct), the PEM
    # anchors it trusts beside the platform's (-tls-ca, the first) and the
    # certificates its user accepted (CERTPIN, -tls-overrides). With a route
    # nothing is dialled around it. {proxy P cafile F overrides L}.
    method Net {} {
        set net [dict create proxy "" cafile "" overrides {}]
        if {![catch {$client cget -proxy} route]} { dict set net proxy $route }
        if {![catch {$client cget -tls-ca} ca]} { dict set net cafile [lindex $ca 0] }
        if {![catch {$client cget -tls-overrides} ov]} { dict set net overrides $ov }
        return $net
    }

    method Media {args} { ::tacky::media {*}$args }

    # Whether the media backend can carry an encrypted call: it hands us
    # its frames (frameTransform) or encrypts them itself (frameCryptor);
    # tacky::media::e2ee picks.
    method FrameCapable {} {
        if {[catch {package require tacky::media::e2ee}]} { return 0 }
        expr {[::tacky::media::e2ee::mode -cryptor [expr {$Native ? "lk" : ""}]] ne ""}
    }

    # tacky::media::e2ee's verb on JID's call; a call whose frame E2EE is
    # not open (keys before the JoinResponse are kept by OnKey) is logged.
    method E2ee {verb jid args} {
        if {[catch {::tacky::media::e2ee::$verb $jid {*}$args} err]} {
            jlog warn "matrixrtc: $jid: frame e2ee $verb: $err"
            return 0
        }
        return 1
    }

    # Our own participant id in the SFU's room (the JoinResponse's).
    method SelfId {jid} { dict getdef [dict get $Sess $jid] self_identity "" }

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
        set created [J jval $c created_ts]
        if {![string is wide -strict $created]} { set created [dict get $ev ts] }
        set exp [J jval $c expires]
        if {![string is wide -strict $exp] || $exp <= 0} { set exp [V EXPIRES_MS] }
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
        if {$now eq ""} { set now [clock milliseconds] }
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

    # Whether URL may be a focus or a JWT service: SCHEME, no credentials,
    # a host that is no address of this machine or a private network's
    # unless PRIVATE.
    proc UrlOk {url schemes private} {
        if {![regexp -nocase {^([a-z]+)://([^/?#]*)} $url -> scheme auth]} { return 0 }
        if {[string tolower $scheme] ni $schemes} { return 0 }
        if {[string first @ $auth] >= 0 || $auth eq ""} { return 0 }
        if {$private} { return 1 }
        set host [string tolower $auth]
        if {[regexp {^\[([^\]]*)\]} $host -> h6]} {
            set host $h6
        } else {
            regsub {:[0-9]+$} $host {} host
        }
        if {$host in {localhost ip6-localhost} || [string match *.localhost $host]
                || [string match *.local $host] || [string match *.internal $host]} { return 0 }
        if {[regexp {^([0-9]+)\.([0-9]+)\.([0-9]+)\.([0-9]+)$} $host -> a b]} {
            if {$a in {0 10 127} || $a >= 224} { return 0 }
            if {$a == 169 && $b == 254} { return 0 }
            if {$a == 172 && $b >= 16 && $b <= 31} { return 0 }
            if {$a == 192 && $b == 168} { return 0 }
            if {$a == 100 && $b >= 64 && $b <= 127} { return 0 }
            return 1
        }
        if {[string first : $host] >= 0} {
            if {$host in {::1 ::}} { return 0 }
            if {[regexp -nocase {^(fc|fd|fe8|fe9|fea|feb|ff)} $host]} { return 0 }
            if {[string match -nocase ::ffff:* $host]} { return 0 }
        }
        return 1
    }

    # The JoinResponse's ICE servers ({urls {U ..} username N credential C}
    # each, as RTCIceServer has them) as tacky::media takes them: one
    # stun:, stuns:, turn: or turns: URL per entry, a TURN server's
    # username and credential percent-encoded into it (turn:N:C@host:port
    # ?transport=udp; the remote backend moves them out again for the
    # page). Another scheme, or a URL with credentials of its own, is
    # left out; 64 at most (tacky_media.h).
    proc IceUrls {servers} {
        set out {}
        foreach srv $servers {
            if {[catch {dict get $srv urls} urls]} continue
            set user [dict getdef $srv username ""]
            set pass [dict getdef $srv credential ""]
            foreach url $urls {
                if {![regexp -nocase {^(stuns?|turns?):(?://)?([^@/?#[:space:]]+)(\?transport=(?:udp|tcp))?$} \
                        $url -> scheme hostport query]} continue
                set scheme [string tolower $scheme]
                set userinfo ""
                if {$scheme in {turn turns} && $user ne ""} {
                    set userinfo "[PctEncode $user]:[PctEncode $pass]@"
                }
                if {$scheme in {stun stuns}} { set query "" }
                lappend out "$scheme:$userinfo$hostport$query"
                if {[llength $out] >= 64} { return $out }
            }
        }
        return $out
    }

    # TEXT's UTF-8 bytes outside RFC 3986's unreserved set as %XX
    # (extdisco.tcl's UrlEncode).
    proc PctEncode {text} {
        set out ""
        foreach c [split [encoding convertto utf-8 $text] ""] {
            if {[regexp {[A-Za-z0-9._~-]} $c]} {
                append out $c
            } else {
                append out [format "%%%02X" [scan $c %c]]
            }
        }
        return $out
    }

    # The focus for a call in a room whose live members are LIVE (oldest
    # first, {key member ...}), given the gateway's TRANSPORTS: {gen A
    # type livekit livekit_service_url U alias A} or {gen B type m.livekit
    # url U server_name S}, "" for none.
    proc ChooseFocus {live transports} {
        if {[llength $live]} {
            set oldest [lindex $live 1]
            if {[dict get $oldest gen] eq "A"} {
                if {[dict get $oldest selection] in {"" oldest_membership}} {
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
            focus_active [J jobj type [J jstr livekit] focus_selection [J jstr oldest_membership]] \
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

    # The to-device content handing our key INDEX (32 bytes) of ROOM out.
    proc KeyContent {room dev memberId gen index key now} {
        set k [J jobj index [J jint $index] key [J jstr [J b64 $key]]]
        set c [J jobj room_id [J jstr $room] media_key $k keys [J jarr $k] \
            member [J jobj claimed_device_id [J jstr $dev] id [J jstr $memberId]] \
            call_id [J jstr ""] device_id [J jstr $dev] sent_ts [J jint $now]]
        if {$gen eq "B"} { set c [J jput $c member_id [J jstr $memberId]] }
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
        set intent [J jval $content call_intent]
        if {$intent eq ""} { set intent [J jval $content m.call.intent] }
        dict create ring [expr {$type eq "ring"}] deadline [expr {$start + $life}] \
            video [expr {$intent eq "video"}] relates [J jval $content m.relates_to event_id]
    }

    # @user:server -> the gateway user's JID (the localpart XEP-0106
    # escaped, % before the server): matrix.tcl JidMxid's inverse.
    proc MxidJid {mxid gw} {
        if {![regexp {^@([^:]+):(.+)$} $mxid -> user server]} { return "" }
        set esc [string map {\\ {\5c} { } {\20} {"} {\22} & {\26} ' {\27} / {\2f} : {\3a} < {\3c} > {\3e} @ {\40}} $user]
        return [jid norm "$esc%$server@$gw"]
    }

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
        if {[catch {Bare $from} jid] || ![$self Handles $jid] || ![$self GwRtc $jid]} {
            jlog inform "matrixrtc: a call state from $from, no Matrix gateway's, dropped"
            incr Refused
            return 1
        }
        if {![$self Enabled]} { return 1 }
        set ev [dict create type [xsearch $st -get @type] id [xsearch $st -get @id] \
            room [xsearch $st -get @room] sender [xsearch $st -get @sender] \
            ts [xsearch $st -get @ts] state_key [xsearch $st -get @state_key] \
            sticky_ms [xsearch $st -get @sticky_ms] recv [clock milliseconds] content ""]
        if {[dict get $ev room] eq ""} { dict set ev room [xsearch $stanza x -ns p1:matrix -get @room_id] }
        if {![string is wide -strict [dict get $ev ts]]} { dict set ev ts [clock milliseconds] }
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
        if {[dict get $ev room] ne "" && [dict exists $Sess $jid] && [dict get $Sess $jid room] eq ""} {
            dict set Sess $jid room [dict get $ev room]
            # The token waited for the room (WaitRoom): on with it now.
            if {[dict getdef [dict get $Sess $jid] awaiting_room 0]} {
                dict set Sess $jid awaiting_room 0
                after 0 [mymethod FetchToken $jid]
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

    method LiveKeys {jid} { dict keys [dict create {*}[$self Live $jid]] }

    # A matrix-e2e event matrix.tcl opened that is ours (a ring or a
    # decline inside Megolm).
    method OnRoomEvent {chat room f etype content ctx} {
        if {$ctx in {archive inplace} || ![$self Enabled]} return
        set jid [Bare $chat]
        set ev [dict create type $etype id [dict get $f id] room $room \
            sender [dict get $f sender] ts [clock milliseconds] state_key "" sticky_ms "" \
            recv [clock milliseconds] content $content]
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
            return
        }
        if {[dict get $s state] in {connecting joined resuming} && ![dict get $s left_sent]} {
            jlog inform "matrixrtc: our membership in $jid was ended by the room; sent again"
            dict set Sess $jid delay_id ""
            $self SendMembership $jid
        }
    }

    # Members came or went: keys, peers, rows, the host's state.
    method MembersMoved {jid before} {
        set now [clock milliseconds]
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
        } else {
            # Out of the call: a call with nobody left in it is over.
            set others [lsearch -all -inline -not -exact $after $own]
            if {![llength $others]} { $self SettleRows $jid ended }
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
        lappend Rung $evid
        if {[llength $Rung] > 256} { set Rung [lrange $Rung end-255 end] }
        set now [clock milliseconds]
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
        after $wait [mymethod RingOver $jid $ts]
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
        if {[catch {$m Calls OutstandingTo $chat} ours]} { set ours {} }
        if {[catch {$m Calls LiveIn $chat} live]} { set live {} }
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
        catch {set peer [$m PeerMxid $jid]}
        if {$sender ne $peer} {
            jlog inform "matrixrtc: a MatrixRTC ring in $jid from $sender, not the peer ($peer), while our legacy call is out: rings as any"
            return 0
        }
        set v $video
        foreach sid $ours {
            if {![catch {$client calls MatrixState $sid} st] && $st ne "" && [dict get $st video]} { set v 1 }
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
    # legacy m.call.invite away while it does.
    method Busy {chat} {
        if {$chat eq "" || [catch {Bare $chat} jid]} { return 0 }
        if {[dict exists $Sess $jid]} { return 1 }
        expr {[dict exists $Ringing $jid] && [clock milliseconds] < [dict get $Ringing $jid]}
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
        set from [expr {[RoomShaped $jid] ? "$jid/[string range $sender 1 end]" : $inviter}]
        set invite [dict create kind call room $jid id [$self InviteId $jid] video $video \
            inviter $inviter matrixrtc 1]
        # The ring's event id, what our decline relates to (MSC4310).
        if {$evid ne ""} { dict set invite ring $evid }
        set ts [clock microseconds]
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
        set relates [expr {$c eq "" ? "" : [J jval $c m.relates_to event_id]}]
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
        catch {set peer [[$self Matrix] PeerMxid $jid]}
        if {$sender ne $peer} return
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
        set jid [expr {$opts(-jid) ne "" ? $opts(-jid) : $opts(-chat)}]
        if {$jid eq ""} { error "join: -jid required" }
        $self Join [Bare $jid] [expr {$opts(-video) ? 1 : 0}] 0 join
        return
    }

    method Join {jid video ours verb} {
        if {[dict exists $Sess $jid]} return
        dict unset Ringing $jid
        if {!$Native} { $self Refuse $verb "this build has no MatrixRTC" }
        if {![$self Enabled]} { $self Refuse $verb "Matrix is off (matrix_e2e_enabled)" }
        if {![$self GwRtc $jid]} { $self Refuse $verb "the chat's gateway does not carry MatrixRTC calls" }
        if {[$client has calls] && [set why [$client calls Blocked]] ne ""} { $self Refuse $verb $why }
        calls_require_media $verb
        if {![$client iq IsLive]} { error "not connected" }
        lassign [$self Me] me dev
        if {$me eq "" || $dev eq ""} { $self Refuse $verb "this device is not registered with the gateway yet" }
        dict set Sess $jid [dict create jid $jid chat [$self ChatOf $jid] room [$self RoomId $jid] \
            state joining gen A video $video ours $ours focus "" jwt "" sfu "" \
            member_id [NewId] delay_id "" event_id "" created [clock milliseconds] \
            since 0 lk "" ws "" ws_error "" pcs {} cryptor "" e2ee "" pending_keys {} peer_keys {} policy "" key_index -1 keys {} \
            participants {} identities {} streams {} track_ids {} preview {} published {} sub_sdp "" tries 0 lost_at "" resume "" restart "" refresh "" \
            tick "" left_sent 0 warning "" peers {} gen_n [incr Seq] verb $verb sid "" \
            camera $video adding "" muted 0 got_keys {} held {} unsubscribed {} key_wait {} resent {} \
            speakers {} mutes {} level_timer "" level_sent "" \
            screen {} sharing {} screens {} lktracks {} track_src {}]
        $self Touch $jid
        if {![$self FrameCapable]} {
            # Element encrypts every call's frames; a backend that cannot
            # hand us its frames cannot take part (media ABI 1.6).
            $self Fail $jid no-e2ee "this device's media cannot encrypt a MatrixRTC call"
            return
        }
        set n [dict get $Sess $jid gen_n]
        set types [list [V T_MEMBER_A] {*}[V T_MEMBER_B] {*}[V T_SLOT]]
        $self Iq get $jid [j room-state -ns $::tacky::xmpp::client::matrixrtc::NS {
            foreach t $types { j type -body $t }
        }] [mymethod OnRoomState $jid $n]
    }

    # The session JID still the one generation N started (a callback for
    # an earlier one is dropped).
    method Current {jid n} {
        expr {[dict exists $Sess $jid] && [dict get $Sess $jid gen_n] == $n}
    }

    method OnRoomState {jid n verdict answer} {
        if {![$self Current $jid $n]} return
        if {$verdict eq "ok"} {
            set rs [xsearch $answer room-state -ns $::tacky::xmpp::client::matrixrtc::NS -get node]
            set now [clock milliseconds]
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
        set url [expr {[dict get $focus gen] eq "A" ? [dict get $focus livekit_service_url] : [dict get $focus url]}]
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
        $self SaveRow $jid
        $self ArmRestart $jid
        if {[dict get $Sess $jid state] ne "joining"} return
        if {[dict get $Sess $jid ours] && ![dict exists $Sess $jid rang]} {
            dict set Sess $jid rang 1
            set peer [expr {[RoomShaped $jid] ? "" : [[$self Matrix] PeerMxid $jid]}]
            $self Send $jid [V W_NOTIFY] [RingContent $peer [dict get $Sess $jid event_id] \
                [dict get $Sess $jid video] [clock milliseconds]] {} [mymethod OnRingSent $jid $n]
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
        after 100 [mymethod WaitRoom $jid $n [expr {$waited + 100}]]
    }

    # The delayed leave pushed back every RESTART_MS; a generation A
    # membership sent again before it expires, with or without a delayed
    # leave (the leave only ends it early; js-sdk refreshes in both modes).
    method ArmRestart {jid} {
        set s [dict get $Sess $jid]
        foreach t {restart refresh} {
            if {[dict get $s $t] ne ""} { after cancel [dict get $s $t]; dict set Sess $jid $t "" }
        }
        if {[dict get $s delay_id] ne ""} {
            dict set Sess $jid restart [after [V RESTART_MS] [mymethod Restart $jid [dict get $s gen_n]]]
        }
        if {[dict get $s gen] eq "A"} {
            dict set Sess $jid refresh [after [expr {[V EXPIRES_MS] - [V REFRESH_HEADROOM_MS]}] \
                [mymethod Refresh $jid [dict get $s gen_n]]]
        }
    }

    method Restart {jid n} {
        if {![$self Current $jid $n]} return
        dict set Sess $jid restart [after [V RESTART_MS] [mymethod Restart $jid $n]]
        $self Iq set [$self Gateway $jid] [j delayed -ns $::tacky::xmpp::client::matrixrtc::NS \
            -id [dict get $Sess $jid delay_id] -action restart] [mymethod OnRestarted $jid $n]
    }

    # A delayed leave the gateway no longer has (it fired): a new one, and
    # our membership again.
    method OnRestarted {jid n verdict answer} {
        if {![$self Current $jid $n] || $verdict eq "ok"} return
        if {[lindex $answer 0] ne "item-not-found"} return
        if {[dict get $Sess $jid state] ni {connecting joined resuming}} return
        set t [dict get $Sess $jid restart]
        if {$t ne ""} { after cancel $t; dict set Sess $jid restart "" }
        dict set Sess $jid delay_id ""
        $self SendDelayedLeave $jid
    }

    method Refresh {jid n} {
        if {![$self Current $jid $n]} return
        dict set Sess $jid created [clock milliseconds]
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
        set post $::tacky::xmpp::client::matrixrtc::HttpPost
        # A host without sockets of its own (the browser worker, -transfer
        # memory) has the page's fetch make the POST (HttpPostHost).
        if {$post eq "::tacky::xmpp::client::matrixrtc::HttpPostReal"
                && ![catch {[$client cget -owner] transfer backend} backend] && $backend ne "builtin"} {
            set post [list ::tacky::xmpp::client::matrixrtc::HttpPostHost \
                [$client cget -owner] [jid bare [$client cget -jid]]]
        }
        {*}$post $url $body [$self PrivateFocus] [$self Net] [mymethod OnSfuGet $jid $n]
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

    # =====================================================================
    # The SFU: WebSocket and signalling
    # =====================================================================

    method Connect {jid url jwt {reconnect 0}} {
        set s [dict get $Sess $jid]
        set n [dict get $s gen_n]
        dict set Sess $jid jwt $jwt
        dict set Sess $jid sfu $url
        if {[dict get $s lk] eq ""} {
            dict set Sess $jid lk [$self Lk session new -protocol [V PROTOCOL] -sdk tacky \
                -version [package present tacky::xmpp::client] -auto-subscribe 1]
        }
        set lk [dict get $Sess $jid lk]
        set opts {}
        # The session resumes with the sid of its own Joined.
        if {$reconnect} { lappend opts -reconnect 1 }
        set wsUrl [$self Lk session connect_url $lk $url $jwt {*}$opts]
        if {[dict get $s state] eq "joining"} { dict set Sess $jid state connecting }
        $self Touch $jid
        if {[info commands ::tacky::core::net::ws::connect] eq ""} {
            $self Fail $jid "" "this build has no WebSocket client"
            return
        }
        if {[catch {$self WsConnect $wsUrl [mymethod OnWsOpen $jid $n] [mymethod OnWsEvent $jid $n]} h]} {
            $self Fail $jid "" "the call's server could not be reached: $h"
            return
        }
        dict set Sess $jid ws $h
    }

    # tacky::core::net::ws's answer to the dial: {ok 1 ...} or {ok 0 kind K
    # error E} (H gone). An answer for a socket no longer the session's
    # (a resume dialled since) is nothing.
    method OnWsOpen {jid n h r} {
        if {![$self Current $jid $n] || [dict get $Sess $jid ws] ne $h} return
        if {![dict getdef $r ok 0]} {
            dict set Sess $jid ws ""
            $self WsLost $jid [dict getdef $r error "no connection"]
            return
        }
        $self Flush $jid
        $self ArmTick $jid
    }

    # The socket's events: binary frames for the session; `error` says what
    # ended it and `close` (always last, H gone after it) ends it.
    method OnWsEvent {jid n h ev} {
        if {![$self Current $jid $n] || [dict get $Sess $jid ws] ne $h} return
        switch -- [dict get $ev type] {
            binary {
                set events [$self Lk session feed [dict get $Sess $jid lk] [dict get $ev data]]
                foreach e $events { $self OnLk $jid $e }
                if {[dict exists $Sess $jid]} { $self Flush $jid }
            }
            error {
                dict set Sess $jid ws_error [dict get $ev error]
            }
            close {
                set why [dict getdef $Sess $jid ws_error ""]
                if {$why eq ""} { set why [dict getdef $ev reason ""] }
                if {$why eq ""} { set why "closed ([dict getdef $ev code 1006])" }
                dict set Sess $jid ws_error ""
                $self WsLost $jid $why
            }
        }
    }

    # The session's queued frames to the SFU.
    method Flush {jid} {
        set s [dict get $Sess $jid]
        if {[dict get $s lk] eq "" || [dict get $s ws] eq ""} return
        foreach frame [$self Lk session out [dict get $s lk]] {
            if {[catch {[dict get $s ws] send -binary $frame} err]} {
                jlog inform "matrixrtc: a frame to $jid's SFU not sent: $err"
            }
        }
    }

    method ArmTick {jid} {
        set t [dict get $Sess $jid tick]
        if {$t ne ""} { after cancel $t }
        dict set Sess $jid tick [after [V TICK_MS] [mymethod Tick $jid [dict get $Sess $jid gen_n]]]
    }

    method Tick {jid n} {
        if {![$self Current $jid $n]} return
        dict set Sess $jid tick ""
        set now [clock milliseconds]
        set s [dict get $Sess $jid]
        if {[dict get $s lk] ne ""} {
            foreach e [$self Lk session tick [dict get $s lk] $now] { $self OnLk $jid $e }
        }
        if {![dict exists $Sess $jid]} return
        if {[dict get $Sess $jid policy] ne ""} {
            $self RunKeyActions $jid [$self Lk policy tick [dict get $Sess $jid policy] $now]
        }
        if {![dict exists $Sess $jid]} return
        $self CryptorEvents $jid $now
        $self RetryHeld $jid
        $self Flush $jid
        $self ArmTick $jid
    }

    # A WebSocket gone: resumed with the session's sid after the next
    # back-off delay, while RESUME_BUDGET_MS since the drop allows it (an
    # SFU restarting takes seconds; tries at once would all miss it).
    method WsLost {jid why} {
        set s [dict get $Sess $jid]
        dict set Sess $jid ws ""
        if {[dict get $s state] eq "leaving"} return
        if {[dict get $s state] eq "connecting" && [dict get $s sid] eq ""} {
            $self Fail $jid "" "the call's server dropped us ($why)"
            return
        }
        if {[dict get $s resume] ne ""} return
        set now [clock milliseconds]
        set lost [dict get $s lost_at]
        if {$lost eq ""} {
            set lost $now
            dict set Sess $jid lost_at $now
        }
        set tries [dict get $s tries]
        set delays [V RESUME_DELAYS_MS]
        set delay [lindex $delays [expr {min($tries, [llength $delays] - 1)}]]
        if {$now - $lost + $delay > [V RESUME_BUDGET_MS]} {
            $self Fail $jid "" "the call's server could not be reached again ($why)"
            return
        }
        dict set Sess $jid tries [expr {$tries + 1}]
        dict set Sess $jid state resuming
        $self Touch $jid
        jlog inform "matrixrtc: $jid's SFU connection lost ($why); resuming in $delay ms"
        dict set Sess $jid resume [after $delay [mymethod Resume $jid [dict get $s gen_n]]]
    }

    method Resume {jid n} {
        if {![$self Current $jid $n]} return
        dict set Sess $jid resume ""
        if {[dict get $Sess $jid state] ne "resuming"} return
        $self Connect $jid [dict get $Sess $jid sfu] [dict get $Sess $jid jwt] 1
    }

    # One event of the LiveKit session.
    method OnLk {jid e} {
        if {![dict exists $Sess $jid]} return
        switch -- [dict get $e type] {
            Joined           { $self OnJoined $jid $e }
            Reconnected      {
                dict set Sess $jid state joined
                dict set Sess $jid tries 0
                dict set Sess $jid lost_at ""
                $self Touch $jid
            }
            SubscriberOffer  { $self OnSubscriberOffer $jid [dict get $e sdp] }
            PublisherAnswer  {
                $self MediaCatch $jid setRemoteDescription [$self Pc $jid pub] -sdp [dict get $e sdp] -type answer
            }
            Trickle          { $self OnTrickle $jid $e }
            ParticipantUpdate { $self OnParticipants $jid [dict getdef $e participants [list $e]] }
            TrackPublished {
                # Our track's sid at the SFU, for its mute (SetVideo, SetMute).
                set sid [dict getdef [dict getdef $e track {}] sid ""]
                if {$sid ne ""} { dict set Sess $jid published [dict get $e cid] $sid }
            }
            Speakers         { $self OnSpeakers $jid [dict getdef $e speakers {}] }
            TrackUnpublished - Quality - Pong {}
            RefreshToken     { dict set Sess $jid jwt [dict get $e jwt] }
            Leave {
                switch -- [dict getdef $e action DISCONNECT] {
                    RESUME    { $self WsLost $jid "the server asked us to resume" }
                    RECONNECT {
                        # A full rejoin: a new token, a new session.
                        $self Teardown $jid 1
                        dict set Sess $jid state joining
                        dict set Sess $jid sid ""
                        $self FetchToken $jid
                    }
                    default { $self Leave $jid "the call's server ended the call" }
                }
            }
            Timeout { $self WsLost $jid "the call's server stopped answering" }
            default { jlog debug "matrixrtc: LiveKit [dict get $e type] ignored" }
        }
    }

    method Pc {jid which} { dict getdef [dict get $Sess $jid pcs] $which "" }

    # The pc a page's report names by its sid ("<jid>#sub" or "#pub"),
    # for calls.tcl RemotePc; "" when none.
    method RemotePc {sid} {
        set i [string last # $sid]
        if {$i < 0} { return "" }
        set jid [string range $sid 0 [expr {$i - 1}]]
        if {![dict exists $Sess $jid]} { return "" }
        return [$self Pc $jid [string range $sid [expr {$i + 1}] end]]
    }

    # tacky::media::e2ee: a participant's frames went bad (decryptionFailed,
    # missingKey) or came back (ok), as the host's or the page's cryptor
    # reports them (frameCryptorState) or ours does (CryptorEvents). Gone
    # bad, our current key goes to that member's device again over Olm, at
    # most once in RESEND_MS (MatrixRTC has no message asking a member for
    # its key: theirs comes with their policy's next send or rotation, which
    # our key reaching them, and the Olm session being made again where it
    # was lost, brings about).
    method OnFrameState {jid participant state} {
        jlog inform "matrixrtc: $jid: the frames of $participant are $state"
        if {![dict exists $Sess $jid] || $state eq "ok"} return
        set index [dict get $Sess $jid key_index]
        if {$index < 0} return
        set now [clock milliseconds]
        if {$now - [dict getdef [dict get $Sess $jid resent] $participant 0] < [V RESEND_MS]} return
        dict set Sess $jid resent $participant $now
        lassign [$self Me] me dev
        foreach {k m} [$self Live $jid] {
            if {$k eq "$me|$dev" || [IdentityOf $m] ne $participant} continue
            jlog inform "matrixrtc: $jid: call key $index sent again to $k"
            $self SendKey $jid $k $index
        }
    }

    # Our cryptor's reports (transform mode; a host's or a page's cryptor
    # reports frameCryptorState itself): an index of a participant's that
    # failed past the tolerance is decryptionFailed, a bound track whose
    # participant's key has not come in KEY_WAIT_MS is missingKey, fed to
    # tacky::media::e2ee as the backend's state would be.
    method CryptorEvents {jid now} {
        set s [dict get $Sess $jid]
        if {[dict get $s e2ee] ne "transform" || [dict get $s cryptor] eq ""} return
        if {[catch {$self Lk cryptor events [dict get $s cryptor]} events]} { set events {} }
        foreach e $events {
            if {[dict getdef $e type ""] ne "undecryptable"} continue
            set who [dict getdef $e participant ""]
            if {$who eq ""} continue
            catch {::tacky::media::e2ee::frame_state $jid [dict create type frameCryptorState \
                track "" participant $who state decryptionFailed]}
        }
        if {![dict exists $Sess $jid]} return
        dict for {who since} [dict get $Sess $jid key_wait] {
            if {[dict exists [dict get $Sess $jid got_keys] $who]} {
                dict unset Sess $jid key_wait $who
            } elseif {$now - $since >= [V KEY_WAIT_MS]} {
                dict unset Sess $jid key_wait $who
                catch {::tacky::media::e2ee::frame_state $jid [dict create type frameCryptorState \
                    track "" participant $who state missingKey]}
            }
        }
    }

    # A participant's key came (transform mode): frames that were bad are
    # taken to be good again, the cryptor saying so anew if they are not.
    method KeyCame {jid identity} {
        if {[dict get $Sess $jid e2ee] ne "transform"} return
        dict unset Sess $jid key_wait $identity
        if {[catch {::tacky::media::e2ee::status $jid} st]} return
        if {[dict getdef $st $identity ""] in {decryptionFailed missingKey encryptionFailed internalError}} {
            catch {::tacky::media::e2ee::frame_state $jid [dict create type frameCryptorState \
                track "" participant $identity state ok]}
        }
    }

    # Every call left, REASON on <Left>: what account.tcl asks (through
    # groupcall LeaveAll) when the account's connections move behind a
    # proxy, which a call's media could not follow.
    method LeaveAll {reason} {
        foreach jid [dict keys $Sess] { catch {$self Leave $jid $reason} }
    }

    method MediaCatch {jid args} {
        if {[catch {$self Media {*}$args} err]} {
            jlog warn "matrixrtc: $jid: tacky::media [lindex $args 0]: $err"
            return 0
        }
        return 1
    }

    # In the call: the two PeerConnections, our tracks, the frame
    # function, and the keys.
    method OnJoined {jid e} {
        set s [dict get $Sess $jid]
        dict set Sess $jid sid [dict getdef $e sid ""]
        set me [dict getdef $e identity ""]
        if {$me eq ""} { set me [join [$self Me] :] }
        dict set Sess $jid self_identity $me
        # LiveKit's RTCIceServer dicts as the backends take ICE servers:
        # stun:/turn: URLs, a TURN server's credentials in the URL.
        set ice [IceUrls [dict getdef $e ice_servers {}]]
        # The frame E2EE: our cryptor through the backend's frame hook, or
        # the backend's own cryptor; neither is no call (Element encrypts
        # every call's frames).
        set c [$self Lk cryptor new -keyring-size 256 -key-size 128 -ratchet-window 8]
        dict set Sess $jid cryptor $c
        set mode ""
        catch {
            package require tacky::media::e2ee
            set mode [::tacky::media::e2ee::open $jid -self $me \
                -cryptor [list ::tacky::xmpp::client::matrixrtc::Cryptor $c $me] \
                -on-state [mymethod OnFrameState] -emit [list $client emit calls] \
                -ratchet-window 8 -failure-tolerance 10 -key-ring-size 256]
        } err
        if {$mode eq ""} {
            $self Fail $jid no-e2ee "this device's media cannot encrypt a MatrixRTC call"
            return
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
        dict set Sess $jid policy [$self Lk policy new [clock milliseconds]]
        set pcs {}
        foreach which {sub pub} {
            set pc $self/[string map {/ _ @ _} $jid]/$which
            # -sid and -emit are for the remote backend (the page reports
            # under the sid, calls.tcl RemotePc finds the pc by it); -sfu
            # tells the host and the page which leg of the SFU this pc is
            # (the publisher sends our tracks only, the subscriber receives
            # everyone's and sends nothing).
            if {![$self MediaCatch $jid createPeer $pc -command [mymethod OnMedia $jid $which] \
                    -ice-servers $ice -sid "$jid#$which" -emit [list $client emit calls] \
                    -video [expr {$which eq "pub" && [dict get $s video]}] \
                    -sfu [expr {$which eq "pub" ? "publisher" : "subscriber"}]]} {
                $self Fail $jid "" "the call's media could not start"
                return
            }
            dict set pcs $which $pc
            # VP8 and Opus first (design section 9, risk 4); a backend
            # with one codec per kind refuses, the host's and the page's
            # choose their own.
            dict for {kind codecs} [V CODECS] {
                catch {$self Media setCodecPreference $pc -kind $kind -codecs $codecs}
            }
        }
        dict set Sess $jid pcs $pcs
        set pub [dict get $pcs pub]
        # Our microphone and camera on the publisher's two tracks, as
        # calls.tcl attaches a 1:1 call's (AttachMedia, AttachVideoSender).
        set camera [dict get $Sess $jid camera]
        Publish [list $self MediaCatch $jid] $pub [dict get $s video] $camera \
            [$self MicOpts] [$self CameraId]
        $self E2ee bind $jid $pub audio -direction send
        # A microphone muted while joining starts muted (SetMute).
        set muted [dict get $Sess $jid muted]
        if {$muted} { $self MicGain $jid $pub 0 }
        $self Lk session add_track [dict get $Sess $jid lk] -cid audio -kind audio -source microphone \
            {*}[expr {$muted ? {-muted 1} : {}}]
        if {[dict get $s video]} {
            $self E2ee bind $jid $pub video -direction send
            $self Lk session add_track [dict get $Sess $jid lk] -cid video -kind video -source camera \
                -muted [expr {!$camera}]
        }
        $self MediaCatch $jid setLocalDescription $pub -type offer
        dict set Sess $jid state joined
        dict set Sess $jid tries 0
        dict set Sess $jid lost_at ""
        dict set Sess $jid since [clock microseconds]
        $self SaveRow $jid
        $self SettleRows $jid joined
        $self OnParticipants $jid [dict getdef $e participants {}]
        $client emit groupcall <Joined> -jid $jid -chat [$self ChatOf $jid] -kind matrixrtc \
            -focus [$self FocusView $jid]
        # The members already in: peers, and the keys.
        set live [$self Live $jid]
        lassign [$self Me] me dev
        foreach {k m} $live {
            if {$k ne "$me|$dev"} { $self PeerJoined $jid $k $m }
        }
        $self PolicyMembership $jid
        $self Touch $jid
    }

    # Our side of the call on the publisher PC through MEDIA (a
    # tacky::media prefix): the microphone on a sendonly audio track with
    # MIC's options (attachAudio's), and for a VIDEO call the camera CAM on
    # a sendonly video track, disabled at once unless CAMERA is on.
    proc Publish {media pc video camera mic cam} {
        {*}$media addTrack $pc audio -kind audio -direction sendonly
        {*}$media attachAudio $pc audio {*}$mic
        if {!$video} return
        {*}$media addTrack $pc video -kind video -direction sendonly
        {*}$media attachVideoSender $pc video -device-id $cam
        if {!$camera} { {*}$media setVideoEnabled $pc -on 0 }
    }

    # The microphone's and the speakers' attachAudio options: the host's
    # preferred devices and gains, as calls.tcl's AttachMedia has them.
    method MicOpts {} {
        set backend [$client cget -owner]
        set opts {}
        foreach {opt kind} {-input capture -output playback} {
            set v ""
            catch {set v [$backend audio get_preferred_device -kind $kind]}
            lappend opts $opt $v
        }
        foreach {opt kind} {-input-volume capture -output-volume playback} {
            if {![catch {$backend audio get_volume -kind $kind} v]} { lappend opts $opt $v }
        }
        return $opts
    }

    # The host's preferred camera, "" for the backend's default.
    method CameraId {} {
        set cam ""
        catch {set cam [[$client cget -owner] video get_preferred_camera]}
        return $cam
    }

    method OnSubscriberOffer {jid sdp} {
        dict set Sess $jid sub_sdp $sdp
        set pc [$self Pc $jid sub]
        if {$pc eq ""} return
        if {[$self MediaCatch $jid setRemoteDescription $pc -sdp $sdp -type offer]} {
            $self MediaCatch $jid setLocalDescription $pc -type answer
        }
    }

    method OnTrickle {jid e} {
        set which [expr {[dict get $e target] == 1 ? "sub" : "pub"}]
        set pc [$self Pc $jid $which]
        if {$pc eq "" || [catch {J jparse [dict get $e candidate]} c]} return
        set cand [J jval $c candidate]
        if {$cand eq ""} return
        $self MediaCatch $jid addRemoteCandidate $pc -candidate $cand -mid [J jval $c sdpMid]
    }

    # tacky::media's events of our two pcs.
    method OnMedia {jid which ev} {
        if {![dict exists $Sess $jid]} return
        set lk [dict get $Sess $jid lk]
        switch -- [dict get $ev type] {
            localDescription {
                if {$which eq "pub"} {
                    $self CameraOffered $jid [dict get $ev sdp]
                    $self Lk session offer $lk [dict get $ev sdp]
                } else {
                    $self Lk session answer $lk [dict get $ev sdp]
                }
            }
            iceCandidate {
                set c [J jtext [J jobj candidate [J jstr [dict get $ev candidate]] \
                    sdpMid [J jstr [dict get $ev mid]]]]
                $self Lk session trickle $lk [expr {$which eq "sub" ? 1 : 0}] $c
            }
            track {
                if {$which eq "sub"} { $self OnTrack $jid $ev }
            }
            videoChannel { $self OnVideoChannel $jid $which $ev }
            connectionState {
                if {[dict get $ev state] eq "failed"} { $self WsLost $jid "the media connection failed" }
            }
            error {
                # The page could not add the camera it was asked for
                # (<MediaAddVideo>: getUserMedia refused): AddCamera's.
                if {$which eq "pub" && [dict get $Sess $jid adding] ne ""} {
                    $self CameraFailed $jid [dict getdef $ev reason ""]
                }
            }
            frameCryptorState {
                catch {::tacky::media::e2ee::frame_state $jid $ev}
            }
        }
        $self Flush $jid
    }

    # A participant's track on the subscriber pc: the speakers or a video
    # channel, and the cryptor told whose frames these are (the offer's
    # msid names LiveKit's participant sid|track sid).
    method OnTrack {jid ev} {
        set identity [$self TrackIdentity $jid $ev]
        if {$identity eq "" || ![$self IdentityLive $jid $identity]} {
            # Its participant not known yet (the track can come before the
            # SFU's ParticipantUpdate or the member's Matrix membership):
            # held, HOLD_MAX at most, until both are there or HOLD_MS ran
            # out (RetryHeld). Someone with no membership in the Matrix
            # room, or a track nobody's, is never played, never keyed (§8).
            if {[llength [dict get $Sess $jid held]] >= [V HOLD_MAX]} {
                jlog inform "matrixrtc: a track of '$identity' in $jid's call not played: too many held"
                return
            }
            dict set Sess $jid held [linsert [dict get $Sess $jid held] end \
                [list [expr {[clock milliseconds] + [V HOLD_MS]}] $ev]]
            return
        }
        $self PlayTrack $jid $ev $identity
    }

    # The participant of a subscribed track: the subscriber offer's msid
    # names its LiveKit sid, the SFU's ParticipantUpdate its identity; ""
    # while either is missing.
    method TrackIdentity {jid ev} {
        set psid [MsidParticipant [dict get $Sess $jid sub_sdp] [dict getdef $ev mid ""]]
        if {$psid eq ""} { return "" }
        dict getdef [dict get $Sess $jid identities] $psid ""
    }

    # A track of a live member: the cryptor told whose frames these are,
    # then the speakers or a video channel.
    method PlayTrack {jid ev identity} {
        set pc [$self Pc $jid sub]
        set track [dict get $ev track]
        if {![$self E2ee bind $jid $pc $track -direction recv -participant $identity \
                -mid [dict getdef $ev mid ""]]} return
        if {[dict get $Sess $jid e2ee] eq "transform" && ![dict exists [dict get $Sess $jid got_keys] $identity]
                && ![dict exists [dict get $Sess $jid key_wait] $identity]} {
            dict set Sess $jid key_wait $identity [clock milliseconds]
        }
        dict set Sess $jid track_ids $track $identity
        if {[dict get $ev kind] eq "audio"} {
            $self MediaCatch $jid attachAudio $pc $track
        } else {
            # Their camera's stream or their shared screen's, as the SFU
            # named the track's source.
            set field [expr {[$self TrackSource $jid $ev] eq "screen" ? "screens" : "streams"}]
            dict set Sess $jid track_src $track $field
            $self MediaCatch $jid attachVideoReceiver $pc $track
            # A backend with no video channel (the page: it reports each
            # track with calls media_track and renders it itself) has the
            # track's own id for the participant's tile.
            if {[catch {::tacky::media capability videoChannel} vc] || !$vc} {
                dict set Sess $jid $field $identity $track
                $self Touch $jid
            }
        }
    }

    # A frame channel came up: a participant's video on the subscriber
    # (the host's participants[].stream: a frame stream's name, or on the
    # host backend its track id), or our own self-view on the publisher
    # (the state's preview).
    method OnVideoChannel {jid which ev} {
        set view [dict filter [dict getdef $ev channel {}] key name id]
        if {$which eq "pub"} {
            if {[dict getdef $ev direction ""] eq "preview"} { dict set Sess $jid preview $view }
            $self Touch $jid
            return
        }
        set identity [dict getdef [dict get $Sess $jid track_ids] [dict getdef $ev track ""] ""]
        if {$identity eq ""} { set identity [$self TrackIdentity $jid $ev] }
        if {$identity eq ""} return
        set field [dict getdef [dict get $Sess $jid track_src] [dict getdef $ev track ""] ""]
        if {$field eq ""} { set field [expr {[$self TrackSource $jid $ev] eq "screen" ? "screens" : "streams"}] }
        dict set Sess $jid $field $identity [dict getdef $view name [dict getdef $view id ""]]
        $self Touch $jid
    }

    # What a subscribed track shows, `screen` or `camera`: the offer's msid
    # names its LiveKit track sid, the SFU's ParticipantUpdate its source.
    method TrackSource {jid ev} {
        set tsid [MsidTrack [dict get $Sess $jid sub_sdp] [dict getdef $ev mid ""]]
        dict getdef [dict get $Sess $jid lktracks] $tsid camera
    }

    # IDENTITY's shared screen is the SFU's track TSID now ("" for none):
    # a change is groupcall <ScreenShare> for that member, and its end takes
    # their screen's stream away.
    method TheirScreen {jid identity tsid} {
        set was [dict exists [dict get $Sess $jid sharing] $identity]
        set now [expr {$tsid ne ""}]
        if {$now} { dict set Sess $jid sharing $identity $tsid } else { dict unset Sess $jid sharing $identity }
        if {$was == $now} return
        if {!$now} { dict unset Sess $jid screens $identity }
        foreach {k m} [$self Live $jid] {
            if {[IdentityOf $m] ne $identity} continue
            $client emit groupcall <ScreenShare> -jid $jid -nick [dict get $m user] \
                -peer [MxidJid [dict get $m user] [$self Gateway $jid]] -sid $identity \
                -enabled $now -self 0 -kind matrixrtc
            break
        }
        $self Touch $jid
    }

    # The held tracks again: played once their participant is a live
    # member, dropped when their time ran out.
    method RetryHeld {jid} {
        if {![dict exists $Sess $jid]} return
        set held [dict get $Sess $jid held]
        if {![llength $held]} return
        dict set Sess $jid held {}
        set now [clock milliseconds]
        foreach h $held {
            lassign $h deadline ev
            if {![dict exists $Sess $jid] || [dict get $Sess $jid pcs] eq ""} return
            set identity [$self TrackIdentity $jid $ev]
            if {$identity ne "" && [$self IdentityLive $jid $identity]} {
                $self PlayTrack $jid $ev $identity
            } elseif {$now >= $deadline} {
                jlog inform "matrixrtc: a track of '$identity', who is not in $jid's call, not played"
            } else {
                dict set Sess $jid held [linsert [dict get $Sess $jid held] end $h]
            }
        }
    }

    # The track sid the subscriber offer's m-line MID names in its a=msid:
    # the stream id's "<participant sid>|<track sid>" second half, else the
    # msid's track id.
    proc MsidTrack {sdp mid} {
        set cur ""
        foreach line [split [string map {"\r" ""} $sdp] "\n"] {
            if {[string match m=* $line]} { set cur ""; continue }
            if {[regexp {^a=mid:(.*)$} $line -> m]} { set cur $m; continue }
            if {$cur eq $mid && [regexp {^a=msid:([^ ]+)(?: ([^ ]+))?} $line -> stream track]} {
                set parts [split $stream |]
                if {[llength $parts] > 1} { return [lindex $parts 1] }
                return $track
            }
        }
        return ""
    }

    # The participant sid the subscriber offer's m-line MID names in its
    # a=msid (LiveKit's stream id is "<participant sid>|<track sid>").
    proc MsidParticipant {sdp mid} {
        set cur ""
        foreach line [split [string map {"\r" ""} $sdp] "\n"] {
            if {[string match m=* $line]} { set cur ""; continue }
            if {[regexp {^a=mid:(.*)$} $line -> m]} { set cur $m; continue }
            if {$cur eq $mid && [regexp {^a=msid:([^ ]+)} $line -> stream]} {
                return [lindex [split $stream |] 0]
            }
        }
        return ""
    }

    # The SFU's participants: sid -> identity, and who among them has no
    # Matrix membership (not subscribed, no key).
    method OnParticipants {jid list} {
        foreach p $list {
            set sid [dict getdef $p sid ""]
            set identity [dict getdef $p identity ""]
            if {$sid eq "" || $identity eq ""} continue
            if {[dict getdef $p state ""] eq "DISCONNECTED"} {
                dict unset Sess $jid identities $sid
                dict unset Sess $jid mutes $identity
                $self TheirScreen $jid $identity ""
                continue
            }
            dict set Sess $jid identities $sid $identity
            # Their microphone's and camera's mute, as their tracks say; a
            # shared screen (TrackSource SCREEN_SHARE) is a track of its
            # own, apart from the camera's mute.
            set mute {audio_muted 0 video_muted 0}
            set screen ""
            foreach t [dict getdef $p tracks {}] {
                set src [expr {[dict getdef $t source 0] == [V SRC_SCREEN] ? "screen" : "camera"}]
                if {[dict getdef $t sid ""] ne ""} { dict set Sess $jid lktracks [dict get $t sid] $src }
                if {$src eq "screen"} {
                    if {![dict getdef $t muted 0]} { set screen [dict getdef $t sid ""] }
                    continue
                }
                if {[dict getdef $t muted 0]} {
                    dict set mute [expr {[dict getdef $t kind audio] eq "video" ? "video_muted" : "audio_muted"}] 1
                }
            }
            dict set Sess $jid mutes $identity $mute
            if {$identity ne [dict getdef [dict get $Sess $jid] self_identity ""]} {
                $self TheirScreen $jid $identity $screen
            }
            if {![$self IdentityLive $jid $identity] && $identity ne [dict getdef [dict get $Sess $jid] self_identity ""]} {
                set sids {}
                foreach t [dict getdef $p tracks {}] { lappend sids [dict getdef $t sid ""] }
                if {[llength $sids]} {
                    $self Lk session subscribe [dict get $Sess $jid lk] $sids 0
                    dict set Sess $jid unsubscribed $identity $sids
                }
                jlog inform "matrixrtc: $identity is in $jid's SFU room with no membership; not subscribed"
            }
        }
        $self RetryHeld $jid
        $self Touch $jid
    }

    # Members whose membership came after the SFU named them: their tracks
    # subscribed after all, and any of theirs held played.
    method Resubscribe {jid} {
        if {![dict exists $Sess $jid] || [dict get $Sess $jid lk] eq ""} return
        dict for {identity sids} [dict get $Sess $jid unsubscribed] {
            if {![$self IdentityLive $jid $identity]} continue
            dict unset Sess $jid unsubscribed $identity
            $self Lk session subscribe [dict get $Sess $jid lk] $sids 1
            jlog inform "matrixrtc: $identity is a member of $jid's call now; subscribed"
        }
        $self RetryHeld $jid
        $self Flush $jid
    }

    method IdentityLive {jid identity} {
        foreach {k m} [$self Live $jid] {
            if {[IdentityOf $m] eq $identity} { return 1 }
        }
        return 0
    }

    method PeerJoined {jid key m} {
        if {[dict exists [dict get $Sess $jid peers] $key]} return
        dict set Sess $jid peers $key 1
        $client emit groupcall <PeerJoined> -jid $jid -nick [dict get $m user] \
            -peer [MxidJid [dict get $m user] [$self Gateway $jid]] -sid [IdentityOf $m] \
            -video [expr {[dict get $m intent] eq "video"}] -kind matrixrtc
        $self Resubscribe $jid
    }

    method PeerLeft {jid key reason} {
        if {![dict exists [dict get $Sess $jid peers] $key]} return
        dict unset Sess $jid peers $key
        lassign [split $key |] user dev
        set m [dict getdef [$self MembersOf $jid] $key ""]
        set identity [expr {$m eq "" ? "$user:$dev" : [IdentityOf $m]}]
        if {[dict get $Sess $jid cryptor] ne ""} {
            catch {$self Lk cryptor drop [dict get $Sess $jid cryptor] $identity}
        }
        dict unset Sess $jid got_keys $identity
        dict unset Sess $jid peer_keys $identity
        foreach k {key_wait resent unsubscribed streams mutes sharing screens} { dict unset Sess $jid $k $identity }
        $client emit groupcall <PeerLeft> -jid $jid -nick $user \
            -peer [MxidJid $user [$self Gateway $jid]] -sid $identity -reason $reason -kind matrixrtc
    }

    # =====================================================================
    # Keys
    # =====================================================================

    # The policy told who is in the call now.
    method PolicyMembership {jid} {
        set s [dict get $Sess $jid]
        if {[dict get $s policy] eq ""} return
        lassign [$self Me] me dev
        set who {}
        foreach {k m} [$self Live $jid] {
            if {$k ne "$me|$dev"} { lappend who $k }
        }
        $self RunKeyActions $jid [$self Lk policy membership [dict get $s policy] [clock milliseconds] $who]
    }

    # The policy's actions: a new key drawn and set, a key sent to a
    # member's device, the encryptor switched to an index.
    method RunKeyActions {jid actions} {
        foreach a $actions {
            if {![dict exists $Sess $jid]} return
            set s [dict get $Sess $jid]
            switch -- [dict get $a type] {
                new_key {
                    set i [dict get $a index]
                    set key [::tacky::crypto::random 32]
                    dict set Sess $jid keys $i $key
                    $self E2ee set_key $jid [$self SelfId $jid] $i $key
                }
                send {
                    # TO is a list of members (user|device): every member
                    # the policy names at once gets the key.
                    foreach to [dict get $a to] {
                        if {![dict exists $Sess $jid]} return
                        $self SendKey $jid $to [dict get $a index]
                    }
                }
                use {
                    dict set Sess $jid key_index [dict get $a index]
                    $self E2ee use_key $jid [$self SelfId $jid] [dict get $a index]
                    $self SaveRow $jid
                }
            }
        }
    }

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
        if {[dict getdef $d trust ""] eq "blocked"} {
            jlog inform "matrixrtc: no call key to $user's blocked device $dev"
            return
        }
        lassign [$self Me] me mydev
        set member [expr {[dict get $s gen] eq "A" ? "$me:$mydev" : [dict get $s member_id]}]
        set c [KeyContent [dict get $s room] $mydev $member [dict get $s gen] $index \
            [dict get $s keys $index] [clock milliseconds]]
        $m SendOlm [list $user $dev] [V W_KEY] $c [mymethod KeySent $jid $to]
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
    # its <to-device/> (matrix SendOlm, AUDIT-B B6).
    method KeySent {jid to unreached {failed {}}} {
        if {[llength $unreached] || [llength $failed]} { jlog inform "matrixrtc: the call key did not reach $to" }
    }

    # An Olm-sealed call key from SENDER's device DEV (matrix.tcl OpenOlm:
    # the device the Olm session authenticated).
    method OnKey {sender dev c} {
        set room [J jval $c room_id]
        set jid ""
        dict for {j s} $Sess {
            if {[dict get $s room] eq $room && $room ne ""} { set jid $j }
        }
        if {$jid eq "" || [dict get $Sess $jid state] ni {connecting joined resuming}} {
            jlog inform "matrixrtc: a call key for $room, a call we are not in, dropped"
            incr Refused
            return
        }
        set claimed [J jval $c member claimed_device_id]
        if {$claimed eq ""} { set claimed [J jval $c device_id] }
        if {$claimed eq "" || $claimed ne $dev} {
            jlog inform "matrixrtc: a call key from $sender claiming device $claimed over $dev's session dropped"
            incr Refused
            return
        }
        set m [dict getdef [dict create {*}[$self Live $jid]] $sender|$dev ""]
        if {$m eq ""} {
            jlog inform "matrixrtc: a call key from $sender $dev, who is not in $jid's call, dropped"
            incr Refused
            return
        }
        set k [J jget $c media_key]
        if {$k eq ""} { set k [lindex [J jlist [J jget $c keys]] 0] }
        set index [J jval $k index]
        if {![string is integer -strict $index] || $index < 0 || $index > 255
                || [catch {J unb64 [J jval $k key]} key] || [string length $key] != 32} {
            jlog inform "matrixrtc: a malformed call key from $sender $dev dropped"
            incr Refused
            return
        }
        set identity [IdentityOf $m]
        if {[dict getdef [dict get $Sess $jid] e2ee ""] eq ""} {
            # Before the JoinResponse: set once the frame E2EE is open.
            dict set Sess $jid pending_keys [list {*}[dict get $Sess $jid pending_keys] $identity $index $key]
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

    # =====================================================================
    # Leaving
    # =====================================================================

    # groupcall leave.
    method LeaveVerb {args} {
        array set opts {-jid ""}
        array set opts $args
        if {$opts(-jid) eq ""} return
        $self Leave [Bare $opts(-jid)] left
        return
    }

    # A join or a call that cannot go on: a <Warning> (CODE the warning's
    # code, "" for none), then out.
    method Fail {jid code why} {
        if {![dict exists $Sess $jid]} return
        jlog inform "matrixrtc: $jid: $why"
        dict set Sess $jid warning $why
        $client emit groupcall <Warning> -jid $jid -reason $why -kind matrixrtc \
            {*}[expr {$code eq "" ? {} : [list -code $code]}]
        if {[dict get $Sess $jid ours] && [dict get $Sess $jid state] eq "joining"} {
            $client emit groupcall <StartFailed> -chat [$self ChatOf $jid] -reason $why -kind matrixrtc
        }
        $self Leave $jid $why
    }

    method Leave {jid reason} {
        if {![dict exists $Sess $jid]} return
        set s [dict get $Sess $jid]
        if {[dict get $s state] eq "leaving"} return
        dict set Sess $jid state leaving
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
        if {[dict get $s lk] ne ""} {
            catch {$self Lk session leave [dict get $s lk]}
            catch {$self Flush $jid}
        }
        foreach k [dict keys [dict get $s peers]] { $self PeerLeft $jid $k "session ended" }
        $self Teardown $jid
        set since [dict get $s since]
        set declined [expr {$reason eq "declined"}]
        if {($since > 0 || $declined) && [$client has message]} {
            set call [dict create state [expr {$declined ? "declined" : "ended"}] \
                direction [expr {[dict get $s ours] ? "out" : "in"}] \
                duration_ms [expr {$declined || $since <= 0 ? 0 : ([clock microseconds] - $since) / 1000}] \
                video [dict get $s video] sid [$self InviteId $jid] reason ""]
            catch {$client message log_call -chat [$self ChatOf $jid] -call $call}
        }
        $self ForgetRow $jid
        set st [$self StateOf $jid]
        dict set st phase ended
        dict set st reason [expr {$reason eq "left" ? "" : $reason}]
        dict set st participants {}
        dict unset Sess $jid
        $self SendState $st
        dict set Sent $jid ended
        $client emit groupcall <Left> -jid $jid -chat [$self ChatOf $jid] -reason $reason -kind matrixrtc
        $self Touch $jid
    }

    # Everything native of the session closed: the SFU's socket, the
    # pcs, the session, the cryptor and the policy, the keys and the
    # token. REJOIN (a full reconnect the SFU asked for) keeps the delayed
    # leave's restart and the membership's refresh running.
    method Teardown {jid {rejoin 0}} {
        set s [dict get $Sess $jid]
        set timers [expr {$rejoin ? {resume tick} : {restart refresh resume tick}}]
        foreach t $timers {
            if {[dict get $s $t] ne ""} { after cancel [dict get $s $t] }
            dict set Sess $jid $t ""
        }
        if {[dict get $s ws] ne ""} { catch {[dict get $s ws] close} }
        # The frame hooks off before the pcs close; the adapter's close
        # releases the hooks' contexts and frees our cryptor.
        if {[dict getdef $s e2ee ""] ne ""} {
            catch {::tacky::media::e2ee::close $jid}
        } elseif {[dict get $s cryptor] ne ""} {
            catch {$self Lk cryptor free [dict get $s cryptor]}
        }
        dict for {which pc} [dict get $s pcs] { catch {$self Media closePeer $pc} }
        foreach {kind h} [list session [dict get $s lk] policy [dict get $s policy]] {
            if {$h ne ""} { catch {$self Lk $kind free $h} }
        }
        foreach k {ws lk cryptor policy e2ee} { dict set Sess $jid $k "" }
        # A full rejoin keeps the members' keys (in memory, as ever): they
        # are set in the new frame E2EE at its JoinResponse, since nobody
        # sends them again for our reconnect to the SFU.
        set pending {}
        if {$rejoin} {
            dict for {identity ks} [dict getdef $s peer_keys {}] {
                dict for {index key} $ks { lappend pending $identity $index $key }
            }
        } else {
            dict set Sess $jid peer_keys {}
            dict set Sess $jid got_keys {}
        }
        dict set Sess $jid pending_keys $pending
        dict set Sess $jid pcs {}
        dict set Sess $jid keys {}
        dict set Sess $jid jwt ""
        dict set Sess $jid identities {}
        foreach k {held unsubscribed key_wait resent streams track_ids preview published speakers mutes
                screen sharing screens lktracks track_src} { dict set Sess $jid $k {} }
        if {[dict get $s level_timer] ne ""} { after cancel [dict get $s level_timer] }
        dict set Sess $jid level_timer ""
        dict set Sess $jid level_sent ""
        # A full rejoin comes back without our shared screen: said so.
        if {$rejoin && [dict getdef [dict get $s screen] on 0]} {
            lassign [$self Me] me
            $client emit groupcall <ScreenShare> -jid $jid -nick $me -peer [jid bare [$client cget -jid]] \
                -sid [dict getdef $s self_identity ""] -enabled 0 -self 1 -kind matrixrtc
        }
    }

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
                || [dict get $at state] ne ""} return
        $self Ms setInviteState $opts(-chat) $opts(-timestamp) declined
        $client message EmitMessagePatch $opts(-chat) $opts(-timestamp)
        set inv [dict get $at invite]
        catch {dict unset Ringing [Bare [dict getdef $inv room $opts(-chat)]]}
        $self SendDecline [Bare [dict getdef $inv room $opts(-chat)]] [dict getdef $inv ring ""]
        return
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

    # groupcall set_video: our camera on or off.
    method SetVideo {args} {
        array set opts {-jid "" -on 1}
        array set opts $args
        set jid [Bare $opts(-jid)]
        if {![dict exists $Sess $jid]} return
        set on [expr {$opts(-on) ? 1 : 0}]
        set pc [$self Pc $jid pub]
        if {[dict get $Sess $jid adding] ne ""} {
            # The camera being added (AddCamera): what it comes up as.
            dict set Sess $jid adding $on
            return
        }
        if {$on && ![dict get $Sess $jid video] && $pc ne ""} {
            $self AddCamera $jid $pc
            return
        }
        dict set Sess $jid camera $on
        if {$pc ne ""} { $self MediaCatch $jid setVideoEnabled $pc -on $on }
        # The others told through the SFU, as LiveKit's clients mute a
        # camera (the track stays published).
        set sid [dict getdef [dict get $Sess $jid published] video ""]
        if {$sid ne "" && [dict get $Sess $jid lk] ne ""} {
            catch {$self Lk session mute [dict get $Sess $jid lk] $sid [expr {!$on}]}
            $self Flush $jid
        }
        $self Touch $jid
        return
    }

    # The camera on in a call joined without video: a sendonly video
    # track on the publisher, our camera on it, its frames through the
    # call's E2EE, and the publisher's new offer. Only on a backend that
    # renegotiates a pc that is up (webrtc, the page: it adds the camera
    # on <MediaAddVideo>); another warns and stays without. Since 1.3.0
    # the track is announced to the SFU, and the state's video and camera
    # turned on, only once the publisher's offer carries the video
    # (CameraOffered; the session sends that offer once the SFU published
    # the track): until then `adding` holds the camera wanted (set_video
    # meanwhile changes it). A backend that reports a failure instead
    # (the page's getUserMedia refused, `calls media_failed`), or an offer
    # with no video in it, leaves the camera off with a <Warning>
    # (CameraFailed).
    method AddCamera {jid pc} {
        if {[dict getdef [dict get $Sess $jid screen] native 0]} {
            # The native backends' pc has one video sender, the screen's.
            dict set Sess $jid warning "this device's media sends one video at a time: the shared screen holds it"
            $client emit groupcall <Warning> -jid $jid -reason [dict get $Sess $jid warning] -kind matrixrtc
            $self Touch $jid
            return
        }
        if {[catch {::tacky::media capability renegotiate} can] || !$can} {
            dict set Sess $jid warning "this device's media cannot add the camera to a call under way"
            $client emit groupcall <Warning> -jid $jid -reason [dict get $Sess $jid warning] \
                -kind matrixrtc
            $self Touch $jid
            return
        }
        if {![$self MediaCatch $jid addTrack $pc video -kind video -direction sendonly]} return
        dict set Sess $jid adding 1
        $self MediaCatch $jid attachVideoSender $pc video -device-id [$self CameraId]
        $self E2ee bind $jid $pc video -direction send
        $self MediaCatch $jid setLocalDescription $pc -type offer
    }

    # The publisher's offer SDP while a camera is being added: with a
    # video line that sends (one more than a shared screen's), the camera
    # is in (the track announced to the SFU ahead of this offer, muted
    # when set_video turned it off meanwhile); without, the backend did
    # not add it.
    method CameraOffered {jid sdp} {
        set want [dict get $Sess $jid adding]
        if {$want eq ""} return
        # A screen shared already sends one video line of its own.
        if {[SdpVideoSends $sdp] <= [dict getdef [dict get $Sess $jid screen] on 0]} {
            $self CameraFailed $jid ""
            return
        }
        dict set Sess $jid adding ""
        dict set Sess $jid video 1
        dict set Sess $jid camera $want
        if {!$want} { $self MediaCatch $jid setVideoEnabled [$self Pc $jid pub] -on 0 }
        $self Lk session add_track [dict get $Sess $jid lk] -cid video -kind video -source camera \
            -muted [expr {!$want}]
        $self Touch $jid
    }

    method CameraFailed {jid reason} {
        dict set Sess $jid adding ""
        dict set Sess $jid camera 0
        set w "the camera could not be added to the call"
        if {$reason ne ""} { append w ": $reason" }
        dict set Sess $jid warning $w
        $client emit groupcall <Warning> -jid $jid -reason $w -kind matrixrtc
        $self Touch $jid
    }

    # How many of an SDP's m=video lines send: a port, not inactive or
    # recvonly.
    proc SdpVideoSends {sdp} {
        set n 0
        set in 0
        foreach line [split [string map {"\r" ""} $sdp] \n] {
            if {[string match m=* $line]} {
                if {$in} { incr n }
                set in [expr {[string match m=video* $line] && [lindex [split $line] 1] ne "0"}]
            } elseif {$in && $line in {a=inactive a=recvonly}} {
                set in 0
            }
        }
        if {$in} { incr n }
        return $n
    }

    # groupcall set_mute (since 1.3.0): our microphone off or on. The
    # backend's capture gain goes to zero where it owns the microphone
    # (audioVolume; the host's and the page's mute their own track by the
    # state's `muted`), and the others are told through the SFU, as
    # LiveKit's clients mute a microphone (MuteTrackRequest on our audio
    # track, which stays published). Muted while joining, the microphone
    # starts muted (OnJoined).
    method SetMute {args} {
        array set opts {-jid "" -enabled 1}
        array set opts $args
        set jid [Bare $opts(-jid)]
        if {![dict exists $Sess $jid]} return
        set on [expr {$opts(-enabled) ? 1 : 0}]
        if {[dict get $Sess $jid muted] == $on} return
        dict set Sess $jid muted $on
        set pc [$self Pc $jid pub]
        if {$pc ne ""} { $self MicGain $jid $pc [expr {!$on}] }
        set sid [dict getdef [dict get $Sess $jid published] audio ""]
        if {$sid ne "" && [dict get $Sess $jid lk] ne ""} {
            catch {$self Lk session mute [dict get $Sess $jid lk] $sid $on}
            $self Flush $jid
        }
        $self Touch $jid
        return
    }

    # The publisher's capture gain: the host's volume, or zero.
    method MicGain {jid pc on} {
        if {[catch {::tacky::media capability audioVolume} can] || !$can} return
        set v 0.0
        if {$on && [catch {[$client cget -owner] audio get_volume -kind capture} v]} { set v 1.0 }
        $self MediaCatch $jid setAudioVolume $pc -kind capture -volume $v
    }

    # groupcall set_screen_share: our screen shared as one more video track
    # on the publisher, announced to the SFU with LiveKit's TrackSource
    # SCREEN_SHARE (the others' clients lay it out as a screen), its frames
    # through the call's E2EE as the camera's; off takes it down. The
    # pixels are the media backend's: the page's getDisplayMedia
    # (<MediaAddScreen>, <MediaRemoveScreen>), or on webrtc the screen
    # device (`screenCapture`: the desktop portal) on the publisher's one
    # video sender, so there only in a call whose camera was never on, and
    # off is the track muted at the SFU and the screen let go (that pc keeps
    # its tracks). The host app's pcs do not renegotiate: refused.
    method SetScreenShare {args} {
        array set opts {-jid "" -enabled 1}
        array set opts $args
        set jid [Bare $opts(-jid)]
        if {![dict exists $Sess $jid] || [dict get $Sess $jid state] ne "joined"} {
            error "set_screen_share: not in a call in $jid"
        }
        set on [expr {$opts(-enabled) ? 1 : 0}]
        set sh [dict get $Sess $jid screen]
        if {[dict getdef $sh on 0] == $on} return
        set pc [$self Pc $jid pub]
        set lk [dict get $Sess $jid lk]
        set native [expr {[::tacky::media backend] in {webrtc datachannel}}]
        if {$on} {
            if {[catch {::tacky::media capability renegotiate} can] || !$can} {
                error "set_screen_share: this device's media cannot add a screen to a call under way"
            }
            if {$native} {
                if {[catch {::tacky::media capability screenCapture} cap] || !$cap} {
                    error "set_screen_share: this media backend captures no screen"
                }
                if {[dict get $Sess $jid video]} {
                    error "set_screen_share: this device's media sends one video per call, the camera's"
                }
            }
            if {$native && [dict getdef $sh track 0]} {
                # The screen's track is still there from before: the
                # screen again on its sender, unmuted.
                $self MediaCatch $jid setVideoDevice $pc -id screen
                $self MediaCatch $jid setVideoEnabled $pc -on 1
                set tsid [dict getdef [dict get $Sess $jid published] screen ""]
                if {$tsid ne ""} { catch {$self Lk session mute $lk $tsid 0} }
            } else {
                if {![$self MediaCatch $jid addTrack $pc screen -kind video -direction sendonly]} {
                    error "set_screen_share: the screen could not be added"
                }
                $self MediaCatch $jid attachVideoSender $pc screen -device-id screen
                $self E2ee bind $jid $pc screen -direction send
                dict unset Sess $jid published screen
                $self Lk session add_track $lk -cid screen -name screen -kind video -source screen_share -muted 0
                $self MediaCatch $jid setLocalDescription $pc -type offer
            }
            dict set Sess $jid screen [dict create on 1 track 1 native $native]
        } else {
            set tsid [dict getdef [dict get $Sess $jid published] screen ""]
            if {$tsid ne ""} { catch {$self Lk session mute $lk $tsid 1} }
            if {$native} {
                # The sender stays (the pc keeps its tracks): muted, and the
                # screen let go for the camera's device, which stays off.
                $self MediaCatch $jid setVideoEnabled $pc -on 0
                $self MediaCatch $jid setVideoDevice $pc -id [$self CameraId]
                dict set Sess $jid screen [dict create on 0 track 1 native 1]
            } else {
                $self MediaCatch $jid removeTrack $pc screen
                catch {$self E2ee unbind $jid $pc screen}
                dict unset Sess $jid published screen
                dict set Sess $jid screen {}
            }
        }
        $self Flush $jid
        lassign [$self Me] me
        $client emit groupcall <ScreenShare> -jid $jid -nick $me -peer [jid bare [$client cget -jid]] \
            -sid [$self SelfId $jid] -enabled $on -self 1 -kind matrixrtc
        $self Touch $jid
        return
    }

    # The SFU's speakers (SpeakersChanged: the participants whose level
    # changed, theirs per mille and whether they speak), kept per LiveKit
    # sid and said as groupcall <AudioLevels> at most once in LEVEL_MS:
    # ours (our sid at the SFU) and every live member's who speaks; one
    # left out is silent.
    method OnSpeakers {jid list} {
        foreach sp $list {
            set sid [dict getdef $sp sid ""]
            if {$sid eq ""} continue
            set level [expr {[dict getdef $sp active 0] ? [dict getdef $sp level 0] / 1000.0 : 0.0}]
            if {$level <= 0} {
                dict unset Sess $jid speakers $sid
            } else {
                dict set Sess $jid speakers $sid [expr {$level > 1 ? 1.0 : $level}]
            }
        }
        if {[dict get $Sess $jid level_timer] eq ""} {
            dict set Sess $jid level_timer [after [V LEVEL_MS] [mymethod SayLevels $jid [dict get $Sess $jid gen_n]]]
        }
    }

    method SayLevels {jid n} {
        if {![$self Current $jid $n]} return
        dict set Sess $jid level_timer ""
        set s [dict get $Sess $jid]
        set own [format %.2f [dict getdef [dict get $s speakers] [dict get $s sid] 0]]
        set levels {}
        set seen {}
        dict for {psid level} [dict get $s speakers] {
            set identity [dict getdef [dict get $s identities] $psid ""]
            if {$identity eq "" || $identity eq [dict getdef $s self_identity ""]} continue
            foreach {k m} [$self Live $jid] {
                if {[IdentityOf $m] ne $identity || [dict get $m user] in $seen} continue
                lappend seen [dict get $m user]
                lappend levels [dict create nick [dict get $m user] \
                    jid [MxidJid [dict get $m user] [$self Gateway $jid]] level [format %.2f $level]]
            }
        }
        set said [list $own $levels]
        if {[dict get $s level_sent] eq $said} return
        dict set Sess $jid level_sent $said
        $client emit groupcall <AudioLevels> -jid $jid -kind matrixrtc -self $own -levels $levels
    }

    # =====================================================================
    # The host's view
    # =====================================================================

    method InCall {args} {
        array set opts {-jid ""}
        array set opts $args
        if {$opts(-jid) eq "" || [catch {Bare $opts(-jid)} jid]} { return 0 }
        dict exists $Sess $jid
    }

    # Whether anyone is in the chat's call ("" while we do not know).
    method Liveness {jid {chat ""}} {
        set jid [Bare $jid]
        if {[dict exists $Sess $jid]} { return 1 }
        if {![dict exists $Ev $jid]} { return "" }
        expr {[llength [$self Live $jid]] > 0}
    }

    method Status {args} {
        array set opts {-jid ""}
        array set opts $args
        set jid [Bare $opts(-jid)]
        set count [expr {[llength [$self Live $jid]] / 2}]
        dict create active [expr {$count > 0}] \
            joined [expr {[dict exists $Sess $jid] && [dict get $Sess $jid state] eq "joined"}] \
            count $count mode sfu kind matrixrtc
    }

    method Participants {args} {
        array set opts {-jid ""}
        array set opts $args
        set jid [Bare $opts(-jid)]
        lassign [$self Me] me dev
        set out {}
        foreach {k m} [$self Live $jid] {
            if {$k eq "$me|$dev"} continue
            set in [expr {[dict exists $Sess $jid] && [dict exists [dict get $Sess $jid peers] $k]}]
            lappend out [dict create nick [dict get $m user] \
                jid [MxidJid [dict get $m user] [$self Gateway $jid]] sid [IdentityOf $m] \
                state [expr {$in ? "active" : "none"}] audio 1 \
                video [expr {[dict get $m intent] eq "video"}] preparing 0]
        }
        return $out
    }

    method List {args} {
        set out {}
        foreach jid [lsort [dict keys $Sess]] {
            set s [dict get $Sess $jid]
            if {[dict get $s state] ne "joined"} continue
            lappend out [dict create jid $jid chat [$self ChatOf $jid] hosted 0 \
                count [expr {[llength [$self Live $jid]] / 2}] video [dict get $s video] \
                mode sfu preview {} kind matrixrtc focus [$self FocusView $jid]]
        }
        return $out
    }

    method Get {args} {
        array set opts {-jid "" -chat ""}
        array set opts $args
        if {$opts(-jid) ne ""} {
            set jids [list [Bare $opts(-jid)]]
        } else {
            set jids [lsort -unique [concat [dict keys $Sess] [dict keys $Ev] [dict keys $Sent]]]
        }
        set out {}
        foreach jid $jids {
            if {$opts(-chat) ne "" && [Bare $opts(-chat)] ne $jid} continue
            set st [$self StateOf $jid]
            if {$st eq ""} continue
            lappend out $st
        }
        return $out
    }

    # The focus as the host sees it: {type T url U}, "" before it is chosen.
    method FocusView {jid} {
        if {![dict exists $Sess $jid]} { return "" }
        set f [dict get $Sess $jid focus]
        if {$f eq ""} { return "" }
        if {[dict get $f gen] eq "A"} {
            set url [dict get $Sess $jid sfu]
            if {$url eq ""} { set url [dict get $f livekit_service_url] }
            return [dict create type livekit url $url]
        }
        dict create type m.livekit url [dict get $f url] server_name [dict get $f server_name]
    }

    # The chat's call in one snapshot (GroupcallState), "" when nothing
    # is to be shown.
    method StateOf {jid} {
        lassign [$self Me] me dev
        set live [$self Live $jid]
        set count [expr {[llength $live] / 2}]
        set in [dict exists $Sess $jid]
        if {!$in && !$count} { return "" }
        set people {}
        foreach {k m} $live {
            if {$k eq "$me|$dev"} continue
            set identity [IdentityOf $m]
            set leg expected
            set enc 0
            set stream ""
            set screen ""
            set mute {audio_muted 0 video_muted 0}
            if {$in} {
                set s [dict get $Sess $jid]
                if {[dict exists [dict get $s peers] $k]} { set leg connecting }
                if {$identity in [dict values [dict get $s identities]]} { set leg active }
                set enc [dict exists [dict get $s got_keys] $identity]
                set stream [dict getdef [dict get $s streams] $identity ""]
                set screen [dict getdef [dict get $s screens] $identity ""]
                set mute [dict getdef [dict get $s mutes] $identity $mute]
            }
            lappend people [dict create nick [dict get $m user] \
                jid [MxidJid [dict get $m user] [$self Gateway $jid]] joined 1 \
                video [expr {[dict get $m intent] eq "video"}] leg $leg reason "" warning "" \
                stream $stream screen $screen encrypted $enc {*}$mute]
        }
        set phase idle
        set video 0
        set camera 0
        set muted 0
        set since 0
        set warning ""
        set preview {}
        set declined {}
        set sharing 0
        if {$in} {
            set s [dict get $Sess $jid]
            set sharing [dict getdef [dict get $s screen] on 0]
            foreach who [dict keys [dict getdef $s declined {}]] {
                lappend declined [MxidJid $who [$self Gateway $jid]]
            }
            set phase [expr {[dict get $s state] eq "joined" ? "live" : "joining"}]
            set video [dict get $s video]
            set camera [dict get $s camera]
            set muted [dict get $s muted]
            set since [dict get $s since]
            set warning [dict get $s warning]
            set preview [dict get $s preview]
        }
        dict create jid $jid chat [$self ChatOf $jid] hosted 0 phase $phase reason "" \
            warning $warning since $since video $video camera $camera muted $muted preview $preview \
            count $count participants $people kind matrixrtc focus [$self FocusView $jid] \
            declined $declined screen $sharing
    }

    method Touch {jid} {
        if {[dict exists $Dirty $jid]} return
        dict set Dirty $jid [after idle [mymethod FlushState $jid]]
    }

    method FlushState {jid} {
        dict unset Dirty $jid
        set st [$self StateOf $jid]
        if {$st eq ""} {
            if {![dict exists $Sent $jid]} return
            dict unset Sent $jid
            return
        }
        if {[dict exists $Sent $jid] && [dict get $Sent $jid] eq $st} return
        dict set Sent $jid $st
        $self SendState $st
    }

    method SendState {st} {
        set flags {}
        dict for {k v} $st { lappend flags -$k $v }
        $client emit groupcall <State> {*}$flags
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
    set who [expr {[lindex $args 0] eq $self ? "" : [lindex $args 0]}]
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
# certificates. CMD hears tacky::http's done dict. A test replaces the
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
    set spec [dict create id $id method POST url $url body $body type application/json \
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
        after idle [list {*}$cmd [dict create status 0 error $err body ""]]
    }
}

proc ::tacky::xmpp::client::matrixrtc::NoRedirect {args} { return false }

# The same POST through the host's transfer backend (transfer.tcl: `memory`,
# the browser worker's, where the page's fetch moves it), for a host with
# no sockets of its own: OWNER's transfer, as account ACC. The page can
# neither be told to refuse a redirect nor to keep to public addresses, so
# an answer from any URL but the one asked is refused here, and the public
# rule is UrlOk's on the URL alone (PRIVATE and NET are not the page's to
# keep: the page's fetch has no proxy and the browser's own trust). CMD
# hears the same {status N body TEXT ?error E?} as from HttpPostReal.
proc ::tacky::xmpp::client::matrixrtc::HttpPostHost {owner acc url body private net cmd} {
    if {[catch {
        $owner transfer request -method POST -url $url -body $body -type application/json \
            -timeout $::tacky::xmpp::client::matrixrtc::HTTP_TIMEOUT_MS \
            -max-bytes $::tacky::xmpp::client::matrixrtc::HTTP_MAX -acc $acc \
            -command [list ::tacky::xmpp::client::matrixrtc::HttpHostDone $url $cmd]
    } err]} {
        after idle [list {*}$cmd [dict create status 0 error $err body ""]]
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
