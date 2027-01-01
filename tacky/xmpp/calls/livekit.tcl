# livekit.tcl - the client half of a call on a LiveKit SFU, shared by the
# modules whose calls run there: matrixrtc.tcl (a Matrix
# chat's MatrixRTC call) and muxvoice.tcl (a MUX voice channel). Not a
# module: the tacky::type macro `livekit_engine NS`, which a module type expands
# in its own body, so each keeps its own sessions and constants (NS, the
# namespace of WS_TIMEOUT_MS, RESUME_DELAYS_MS, RESUME_BUDGET_MS, TICK_MS,
# PROTOCOL, HOLD_MS, HOLD_MAX, KEY_WAIT_MS, CODECS, LEVEL_MS, SRC_SCREEN,
# SRC_SCREEN_AUDIO, SCREEN_OPT_IN)
# and only the protocol that hands out the token and names the members
# differs. Split out of matrixrtc.tcl with the native client
# (tacky-livekit).
#
# What it does: the SFU's WebSocket (tacky::core::net::ws, through the
# account's route) and the LiveKit session over it (Connect, OnLk; resumed
# after a drop within RESUME_BUDGET_MS), the two PeerConnections
# (publisher, subscriber) with our microphone and camera, a shared screen
# (SetScreenShare), the camera added in a call joined without it
# (SetVideo), our mute (SetMute), deafening (SetDeafen: every member's
# audio unsubscribed at the SFU), one member's sound off for us alone
# (SetListen), the subscription gate (a participant at
# the SFU whose identity is no member's is not subscribed, a track of
# theirs not played), the shared screens watched by choice where the type
# says SCREEN_OPT_IN (WatchStream, ScreenGate), the
# speakers (<AudioLevels>), our microphone and camera published again when
# the permission to comes back (OurTrackGone), the frame E2EE's
# per-track binding (E2ee: tacky::media::e2ee), leaving and tearing down, and the host's view (Status, Participants,
# List, Get, StateOf, <State>). A call may hold more than one connection
# (the members' other SFUs, "The other members' SFUs" below): the
# speakers, the shared screens and their watch, the mutes, deafening and
# SetListen cover every one, merged per member (MemberUpdate) into the
# one <State>, a subscription asked of the connection that carries the
# track (SubscribeSids).
#
# The session dict (Sess, per call JID) is the type's: its creator fills
# every key matrixrtc.tcl's Join writes. The type defines, and the engine
# calls:
#   Lk ARGS                the native LiveKit client (tacky::matrixrtc for
#                          MatrixRTC, tacky::livekit for a voice channel)
#   Kind JID, LogTag       the groupcall events' -kind; the log lines' tag
#   Live JID               the members: {key member ..}, a member a dict
#                          with user (the nick shown) and intent, its
#                          identity IdentityOf's (a type's proc); its
#                          `extra` dict, if any, rides on its <State> row
#   SelfKey JID            our own key among them
#   SelfIdentity JID       our LiveKit identity as we derive it: our own
#                          keys' (KeyId), and our participant's when the
#                          SFU names none
#   PeerJid JID MEMBER     a member's JID for the host
#   LeftMember JID KEY     {user identity peer} of a member who left
#   MeNick JID             our own nick
#   ChatOf JID             the chat a call's rows live in
#   FetchToken JID         a fresh token (the SFU asked for a full rejoin)
#   JoinE2ee JID E SELF    the frame E2EE at the JoinResponse: 1 to go on,
#                          0 when the call cannot (it has left already)
#   SessJoined JID         in the call, before the members are told
#   SessPeers JID          the members already in were told
#   TickHook JID NOW       each tick (the key policy's: PolicyTick)
#   PolicySend JID TO I, PolicyUsed JID   a type running the key policy
#                          (PolicyOpen; matrixrtc.tcl, muxvoice.tcl's megolm)
#   LeaveSignal JID S      leaving: what the type tells its side
#   LeaveDone JID S REASON torn down, before the last state goes out
#   LeavePending JID       leave with no session yet (a token still asked)
#   MuteHook JID ON        before our mute changes (an error refuses it)
#   MuteChanged JID ON     after it changed
#   AskedMute JID ON       our mute, our camera, set with no session yet
#   AskedVideo JID ON      (a token still asked): how the call is to begin
#   GetKeys                the call JIDs the type knows beyond its sessions
#   AskedKeys              those of a join under way that has no session yet
#   StateExtra JID ST      the type's fields of a GroupcallState
#   SubFoci JID            {KEY FOCUS ..}: the other SFUs the members publish
#                          on (MSC4143 multi_sfu), {} for a type whose call
#                          has one SFU (SubsTick, below)
#   SubToken JID FOCUS CMD a token for FOCUS: {*}CMD ok URL JWT, or
#                          {*}CMD error WHY
# and the procs Bare (a call JID from what a host passes) and IdentityOf.

tacky::type::macro livekit_engine {ns} {
    proc V {name} "set ${ns}::\$name"

    proc J {cmd args} {
        package require tacky::xmpp::matrix
        tailcall ::tacky::xmpp::matrix::$cmd {*}$args
    }

    method WsConnect {url cmd ev} {
        set net [$self Net]
        set opts {}
        if {[dict get $net proxy] ne ""} { lappend opts -proxy [dict get $net proxy] }
        if {[dict get $net cafile] ne ""} { lappend opts -cafile [dict get $net cafile] }
        if {[llength [dict get $net overrides]]} { lappend opts -overrides [dict get $net overrides] }
        ::tacky::core::net::ws::connect $url {*}$opts \
            -timeout [V WS_TIMEOUT_MS] -command $cmd -event $ev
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
        if {[catch {::tacky::media::e2ee::$verb [$self E2eeId $jid] {*}$args} err]} {
            jlog warn "[$self LogTag]: $jid: frame e2ee $verb: $err"
            return 0
        }
        return 1
    }

    # E2ee for a hook an encrypted call cannot go without (our senders' at
    # the join, the subscriber's): refused, the call fails no-e2ee before
    # anything of ours is offered, rather than send or play in the clear.
    method E2eeOrFail {verb jid args} {
        if {[$self E2ee $verb $jid {*}$args]} { return 1 }
        $self Fail $jid no-e2ee "this device's media could not encrypt the call"
        return 0
    }

    # A track added in a call under way (the camera, a shared screen, its
    # sound) whose frame transform was refused (since 1.3.0-rc7): that
    # track alone stays out and the call goes on encrypted. It is never
    # announced to the SFU nor offered; its line leaves the publisher where
    # the backend takes it off (the page's screen), else a native backend's
    # sender is turned off and held back (`withheld`): no later offer of
    # that publisher is made while it is there, since one would carry it
    # unencrypted (AddCamera and SetScreenShare refuse). The page's
    # transform drops the frames of a track it holds no binding for.
    # <Warning> -code e2ee-track -track camera|screen|screen_audio.
    method TrackRefused {jid pc cid what} {
        $self TrackRelease $jid $pc $cid
        set w [dict get {
            camera "the camera was not shared: its encryption failed"
            screen "the screen was not shared: its encryption failed"
            screen_audio "the screen's sound was not shared: its encryption failed"
        } $what]
        jlog warn "[$self LogTag]: $jid: $w"
        dict set Sess $jid warning $w
        $client emit groupcall <Warning> -jid $jid -reason $w -kind [$self Kind $jid] \
            -code e2ee-track -track $what
        $self Touch $jid
    }

    # A track of ours that is not to be sent after all (its encryption
    # refused, TrackRefused; the camera not added, CameraFailed) let go of:
    # off the pc with its capture where the backend takes it off (the
    # page; webrtc's camera and screen track, tacky-media ABI 1.10), 1;
    # else a native backend's sender is turned off and held back
    # (`withheld`), 0. Never left capturing behind a state that says off.
    method TrackRelease {jid pc cid} {
        catch {$self E2ee unbind $jid $pc $cid}
        if {$pc eq ""} { return 0 }
        if {![catch {$self Media removeTrack $pc $cid}]} { return 1 }
        if {![catch {::tacky::media backend} b] && $b ne "remote"} {
            if {$cid ne "screen_audio"} {
                $self MediaCatch $jid setVideoEnabled $pc -on 0
                if {$cid eq "screen"} { $self MediaCatch $jid setVideoDevice $pc -id [$self CameraFor $jid] }
            }
            dict set Sess $jid withheld $cid 1
        }
        return 0
    }

    # A track refused its encryption still on our publisher (TrackRefused):
    # its words for a refused add, "" when there is none.
    method Withheld {jid} {
        if {![dict size [dict getdef [dict get $Sess $jid] withheld {}]]} { return "" }
        return "a track this call could not encrypt is still on this device's connection"
    }

    # The frame E2EE session of our call in JID (tacky::media::e2ee's S):
    # the account's bare JID beside the call's, so two accounts of one
    # process in the same call each have their own keys.
    method E2eeId {jid} {
        return "[jid norm [jid bare [$client cget -jid]]] $jid"
    }

    # Our own participant id in the SFU's room (the JoinResponse's).
    method SelfId {jid} { dict getdef [dict get $Sess $jid] self_identity "" }

    # The identity our own frame keys are filed under (OnJoined): derived
    # here, not the SFU's word.
    method KeyId {jid} { dict getdef [dict get $Sess $jid] key_identity "" }

    # -- the per-member key policy (Olm-carried frame keys) -----------------
    #
    # A call whose every member sends its own frame key to the others'
    # devices over Olm (a MatrixRTC call, matrixrtc.tcl; a MUX voice
    # channel in Megolm mode, muxvoice.tcl) runs the native key policy
    # (tacky-livekit keys.rs, `Lk policy`): told who is in the call and the
    # time, it says when to make a key, whom to send which, and when to
    # use it. The type answers
    #   PolicySend JID TO INDEX  our key INDEX to member TO (its key in Live)
    #   PolicyUsed JID           our encryptor took a new index (after `use`)
    # and keeps the policy handle in Sess's `policy` (Teardown frees it).

    method PolicyOpen {jid} {
        dict set Sess $jid policy [$self Lk policy new [tacky::clock milliseconds]]
    }

    # WHO: the members' keys (ours left out) the policy is to know of now.
    method PolicyMembers {jid who} {
        if {![dict exists $Sess $jid] || [dict get $Sess $jid policy] eq ""} return
        $self RunKeyActions $jid [$self Lk policy membership [dict get $Sess $jid policy] \
            [tacky::clock milliseconds] $who]
    }

    method PolicyTick {jid now} {
        if {![dict exists $Sess $jid] || [dict get $Sess $jid policy] eq ""} return
        $self RunKeyActions $jid [$self Lk policy tick [dict get $Sess $jid policy] $now]
    }

    # The policy's actions: a new key drawn and set, a key sent to a
    # member's device, the encryptor switched to an index.
    method RunKeyActions {jid actions} {
        foreach a $actions {
            if {![dict exists $Sess $jid]} return
            switch -- [dict get $a type] {
                new_key {
                    set i [dict get $a index]
                    set key [::tacky::crypto::random 32]
                    dict set Sess $jid keys $i $key
                    $self E2ee set_key $jid [$self KeyId $jid] $i $key
                }
                send {
                    # TO is a list of members: every member the policy
                    # names at once gets the key.
                    foreach to [dict get $a to] {
                        if {![dict exists $Sess $jid]} return
                        $self PolicySend $jid $to [dict get $a index]
                    }
                }
                use {
                    dict set Sess $jid key_index [dict get $a index]
                    $self E2ee use_key $jid [$self KeyId $jid] [dict get $a index]
                    $self PolicyUsed $jid
                }
            }
        }
    }

    # The to-device content of `io.element.call.encryption_keys` handing
    # our key INDEX (32 bytes) of ROOM out: Element Call's shape (media_key
    # and the same object as `keys`, which Element Call before media_key
    # reads as an object, never an array; member.claimed_device_id), with
    # member.user_id when USER is given (megolm-0 §9), member_id for
    # generation B. B64 the key's encoding: std (unpadded standard base64,
    # what Element Call writes and megolm-0 §9 has) or url; both are read.
    proc CallKeyContent {room dev memberId gen index key now {user ""} {b64 std}} {
        set enc [J b64 $key]
        if {$b64 eq "url"} { set enc [string map {+ - / _} [string trimright $enc =]] }
        set k [J jobj index [J jint $index] key [J jstr $enc]]
        set member [J jobj claimed_device_id [J jstr $dev] id [J jstr $memberId]]
        if {$user ne ""} {
            set member [J jput $member user_id [J jstr $user]]
            set member [J jput $member device_id [J jstr $dev]]
        }
        set c [J jobj room_id [J jstr $room] media_key $k keys $k \
            member $member call_id [J jstr ""] device_id [J jstr $dev] sent_ts [J jint $now]]
        if {$gen eq "B"} { set c [J jput $c member_id [J jstr $memberId]] }
        return $c
    }

    # A call key content's key: {INDEX KEY} (media_key, else keys: an
    # object as Element Call writes it, or an array's first; the key in
    # standard or URL-safe base64, padded or not: 16 bytes from Element
    # Call, 32 from us), "" for a malformed one.
    proc CallKeyOf {c} {
        set k [J jget $c media_key]
        if {$k eq ""} {
            set k [J jget $c keys]
            if {[J jkind $k] eq "array"} { set k [lindex [J jlist $k] 0] }
        }
        if {[J jkind $k] ne "object"} { return "" }
        if {$k eq ""} { return "" }
        set index [J jval $k index]
        set enc [string map {- + _ /} [J jval $k key]]
        while {[string length $enc] % 4} { append enc = }
        if {![string is integer -strict $index] || $index < 0 || $index > 255
                || [catch {binary decode base64 -strict $enc} key] || [string length $key] ni {16 32}} {
            return ""
        }
        return [list $index $key]
    }

    # The device a call key content claims: member.claimed_device_id, else
    # its device_id.
    proc CallKeyDevice {c} {
        set claimed [J jval $c member claimed_device_id]
        if {$claimed eq ""} { set claimed [J jval $c device_id] }
        return $claimed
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
        set host [string trimright $host .]
        if {$host in {localhost ip6-localhost} || [string match *.localhost $host]
                || [string match *.local $host] || [string match *.internal $host]} { return 0 }
        # Every spelling of an address the resolver would take (127.1,
        # 2130706433, 0x7f.1, 0177.0.0.1, an IPv6 address written out or
        # with an IPv4 tail), not only the dotted quad.
        set v4 [HostV4 $host]
        if {$v4 ne ""} { return [V4Public {*}$v4] }
        if {[string first : $host] >= 0} {
            set v6 [HostV6 $host]
            if {$v6 eq ""} { return 0 }
            lassign $v6 w0 w1 w2 w3 w4 w5 w6 w7
            # ::/96 (unspecified, loopback, IPv4-compatible) and ::ffff:0:0/96.
            if {$w0 == 0 && $w1 == 0 && $w2 == 0 && $w3 == 0 && $w4 == 0 && $w5 in {0 65535}} { return 0 }
            if {($w0 & 0xfe00) == 0xfc00 || ($w0 & 0xffc0) == 0xfe80 || ($w0 & 0xff00) == 0xff00} { return 0 }
            return 1
        }
        return 1
    }

    # TEXT with every URL's query and fragment cut off: a LiveKit dial URL's
    # ?access_token=<JWT> stays out of the words a failure is told in.
    proc Redact {text} {
        regsub -all -nocase {((?:wss?|https?)://[^\s?#"']*)[?#][^\s"']*} $text {\1} text
        return $text
    }

    # The four octets of an IPv4 address in any form inet_aton takes (one
    # to four parts, each decimal, 0x hex or 0 octal, the last filling the
    # rest), "" for a name.
    proc HostV4 {host} {
        set parts [split $host .]
        if {[llength $parts] < 1 || [llength $parts] > 4} { return "" }
        set nums {}
        foreach p $parts {
            if {[regexp {^0x([0-9a-f]+)$} $p -> h]} {
                set v [expr {"0x$h"}]
            } elseif {[regexp {^0[0-7]*$} $p]} {
                set v 0
                if {$p ne "0"} { scan [string range $p 1 end] %o v }
            } elseif {[regexp {^[1-9][0-9]*$} $p]} {
                set v [expr {$p}]
            } else {
                return ""
            }
            lappend nums $v
        }
        set last [lindex $nums end]
        set head [lrange $nums 0 end-1]
        foreach v $head { if {$v > 255} { return "" } }
        set room [expr {4 - [llength $head]}]
        if {$last >= (1 << (8 * $room))} { return "" }
        set tail {}
        for {set i [expr {$room - 1}]} {$i >= 0} {incr i -1} {
            lappend tail [expr {($last >> (8 * $i)) & 255}]
        }
        concat $head $tail
    }

    proc V4Public {a b c d} {
        if {$a in {0 10 127} || $a >= 224} { return 0 }
        if {$a == 169 && $b == 254} { return 0 }
        if {$a == 172 && $b >= 16 && $b <= 31} { return 0 }
        if {$a == 192 && $b == 168} { return 0 }
        if {$a == 100 && $b >= 64 && $b <= 127} { return 0 }
        return 1
    }

    # The eight 16-bit words of an IPv6 address (:: and an IPv4 tail
    # expanded, a zone id dropped), "" for nonsense.
    proc HostV6 {host} {
        regsub {%.*$} $host {} host
        set tail {}
        if {[regexp {^(.*):([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+)$} $host -> prefix v4]} {
            set q [split $v4 .]
            foreach o $q { if {$o > 255} { return "" } }
            set tail [list [expr {([lindex $q 0] << 8) | [lindex $q 1]}] [expr {([lindex $q 2] << 8) | [lindex $q 3]}]]
            # "::ffff:1.2.3.4" leaves "::ffff", "::1.2.3.4" leaves ":".
            set host [if {[string match *: $prefix]} {string cat "$prefix:"} else {string cat $prefix}]
        }
        set want [expr {8 - [llength $tail]}]
        if {[string first :: $host] >= 0} {
            if {[regexp {::.*::} $host]} { return "" }
            lassign [split [string map {:: |} $host] |] l r
            set lw [expr {$l eq "" ? {} : [split $l :]}]
            set rw [expr {$r eq "" ? {} : [split $r :]}]
            set fill [expr {$want - [llength $lw] - [llength $rw]}]
            if {$fill < 1} { return "" }
            set words [concat $lw [lrepeat $fill 0] $rw]
        } else {
            set words [split $host :]
        }
        if {[llength $words] != $want} { return "" }
        set out {}
        foreach w $words {
            if {![regexp {^[0-9a-f]{1,4}$} $w]} { return "" }
            lappend out [expr {"0x$w"}]
        }
        concat $out $tail
    }

    # The JoinResponse's ICE servers ({urls {U ..} username N credential C}
    # each, as RTCIceServer has them) as tacky::media takes them: one
    # stun:, stuns:, turn: or turns: URL per entry, a TURN server's
    # username and credential percent-encoded into it (turn:N:C@host:port
    # ?transport=udp; the remote backend moves them out again for the
    # page). Another scheme, a URL with credentials of its own, or one
    # longer than 1024 bytes once built (tacky_media.h's bound, which
    # libdatachannel's URL regex would overflow its stack on), is left
    # out; 64 at most (tacky_media.h).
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
                set u "$scheme:$userinfo$hostport$query"
                if {[string length $u] > 1024} continue
                lappend out $u
                if {[llength $out] >= 64} { return $out }
            }
        }
        return $out
    }

    # ice_relay_only (extdisco.tcl) for an SFU's pcs as for a 1:1 call's
    # (calls.tcl RelayServers): {0 ICE} when it is off; {1 TURN} with the
    # TURN services of ICE alone, the pc to be relay-only; "-" when ICE
    # lists none, and the pc is not to be made at all.
    method RelayIce {ice} {
        if {[catch {$client extdisco relayOnly} on] || !$on} { return [list 0 $ice] }
        set turn [extdisco_turn_only $ice]
        if {![llength $turn]} { return - }
        return [list 1 $turn]
    }

    # A relay-only pc's event as the SFU may hear it (peerconnection.tcl's
    # OnMediaEvent): its SDP's candidates and each trickled one a TURN
    # relay's, the related address hidden; "" for a candidate that is not.
    proc RelayOnlyEvent {ev} {
        switch -- [dict get $ev type] {
            localDescription { dict set ev sdp [extdisco_relay_sdp [dict get $ev sdp]] }
            iceCandidate {
                set c [extdisco_relay_candidate [dict get $ev candidate]]
                if {$c eq ""} { return "" }
                dict set ev candidate $c
            }
        }
        return $ev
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

    # The session JID still the one generation N started (a callback for
    # an earlier one is dropped).
    method Current {jid n} {
        expr {[dict exists $Sess $jid] && [dict get $Sess $jid gen_n] == $n}
    }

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
        # In a call the session stays active for the server (XEP-0352,
        # client HoldActive) until Leave lets go.
        catch {$client HoldActive "[$self LogTag] $jid" 1}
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
            $self Fail $jid "" "the call's server could not be reached: [Redact $h]"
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
            $self WsLost $jid [dict getdef $r error "no connection"] [Refused $r]
            return
        }
        $self Flush $jid
        $self ArmTick $jid
    }

    # The <Warning> args a dial that failed so gives a call it ends, `code`
    # and `status`: {} unless the server answered the Upgrade with an HTTP
    # status. A browser says of no dial why it failed, so there the code goes
    # alone, whatever it was. The words are tacky-core's (net/ws/session.rs
    # handshake_failure, net/ws/browser.rs on_close).
    proc Refused {r} {
        set why [dict getdef $r error ""]
        if {[dict getdef $r kind ""] eq "handshake"
                && [regexp {^the server answered ([1-5][0-9][0-9])\M} $why -> status]} {
            return [list code sfu-refused status $status]
        }
        if {[string match "the browser could not open the WebSocket*" $why]} { return {code sfu-refused} }
        return {}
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
                jlog inform "[$self LogTag]: a frame to $jid's SFU not sent: $err"
            }
        }
    }

    method ArmTick {jid} {
        set t [dict get $Sess $jid tick]
        if {$t ne ""} { tacky::clock after cancel $t }
        dict set Sess $jid tick [tacky::clock after [V TICK_MS] [mymethod Tick $jid [dict get $Sess $jid gen_n]]]
    }

    method Tick {jid n} {
        if {![$self Current $jid $n]} return
        dict set Sess $jid tick ""
        set now [tacky::clock milliseconds]
        set s [dict get $Sess $jid]
        if {[dict get $s lk] ne ""} {
            foreach e [$self Lk session tick [dict get $s lk] $now] { $self OnLk $jid $e }
        }
        if {![dict exists $Sess $jid]} return
        $self TickHook $jid $now
        if {[dict exists $Sess $jid]} { $self GonePrune $jid $now }
        if {![dict exists $Sess $jid]} return
        $self CryptorEvents $jid $now
        $self RetryHeld $jid
        $self PubTick $jid $now
        $self Flush $jid
        $self SubsTick $jid $now
        if {[dict exists $Sess $jid]} { $self MediaWatch $jid $now }
        if {![dict exists $Sess $jid]} return
        $self ArmTick $jid
    }

    # A WebSocket gone: resumed with the session's sid after the next
    # back-off delay, while RESUME_BUDGET_MS since the drop allows it (an
    # SFU restarting takes seconds; tries at once would all miss it). REFUSED:
    # what Refused says of the dial.
    method WsLost {jid why {refused {}}} {
        # The dial URL carries the token (?access_token=): never in a log
        # line or a <Warning>.
        set why [Redact $why]
        set s [dict get $Sess $jid]
        dict set Sess $jid ws ""
        # A socket still open (a ping timeout, a failed pc, the server's
        # RESUME) is closed: its events are no longer the session's.
        if {[dict get $s ws] ne ""} { catch {[dict get $s ws] close} }
        if {[dict get $s state] eq "leaving"} return
        if {[dict get $s state] eq "connecting" && [dict get $s sid] eq ""} {
            $self Fail $jid [dict getdef $refused code ""] "the call's server dropped us ($why)" [dict getdef $refused status ""]
            return
        }
        if {[dict get $s resume] ne ""} return
        set now [tacky::clock milliseconds]
        set lost [dict get $s lost_at]
        if {$lost eq ""} {
            $self CheckStream lost
            set lost $now
            dict set Sess $jid lost_at $now
        }
        set tries [dict get $s tries]
        set delays [V RESUME_DELAYS_MS]
        set delay [lindex $delays [expr {min($tries, [llength $delays] - 1)}]]
        if {$now - $lost + $delay > [V RESUME_BUDGET_MS]} {
            $self Fail $jid [dict getdef $refused code ""] "the call's server could not be reached again ($why)" \
                [dict getdef $refused status ""]
            return
        }
        dict set Sess $jid tries [expr {$tries + 1}]
        dict set Sess $jid state resuming
        $self Touch $jid
        jlog inform "[$self LogTag]: $jid's SFU connection lost ($why); resuming in $delay ms"
        dict set Sess $jid resume [tacky::clock after $delay [mymethod Resume $jid [dict get $s gen_n]]]
    }

    # The SFU lost or reached again says of the network what the stream, idle
    # beside the call, finds out a minute later: it is asked at once whether
    # it is still there (conn network_changed). Lost, only one that is up, once
    # a drop: a dial would go into the same hole. Back, one that waits to dial
    # dials now, once an outage of the stream (StreamDialled): an SFU that comes
    # and goes would else undo the back-off towards our own server. Until it is
    # back nobody hears of us what goes by XMPP, and a Matrix room's delayed
    # leave has us out of the call.
    variable StreamDialled 0
    method CheckStream {what} {
        if {[catch {$client conn state} state]} return
        if {$state eq "connected"} {
            set StreamDialled 0
            if {$what eq "back"} return
        } else {
            if {$what eq "lost" || $StreamDialled} return
            set StreamDialled 1
        }
        if {[catch {$client network_changed} err]} { jlog debug "[$self LogTag]: the stream not checked: $err" }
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
                $self CheckStream back
                # An offer unanswered when the socket went may stay so, and
                # what it carried (a camera, a screen) would never go out:
                # the publisher offers again, the queued one in it. The SFU
                # restarts ICE of the subscriber's pc by itself; ours to
                # restart is the publisher's, whose path the loss may have
                # ended with nobody else to say so.
                $self MediaStart $jid 1
                if {[$self RestartsIce]} {
                    dict set Sess $jid pub_restart 1
                    dict set Sess $jid pub_busy 0
                    $self PubOffer $jid
                } elseif {[dict get $Sess $jid pub_busy] && [$self OffersOurs]} {
                    dict set Sess $jid pub_busy 0
                    $self PubOffer $jid
                } else {
                    $self PubSettled $jid
                }
                $self Touch $jid
            }
            SubscriberOffer  { $self OnSubscriberOffer $jid [dict get $e sdp] }
            PublisherAnswer  {
                # An answer to an offer that another has replaced since
                # (the ids LiveKit's protocol gives both, where the SFU
                # repeats ours) is not this offer's.
                set id [dict getdef $e id 0]
                set ours [dict getdef [dict get $Sess $jid] pub_offer_id 0]
                if {[::tacky::xmpp::isint $id] && [::tacky::xmpp::isint $ours]
                        && $id > 0 && $ours > 0 && $id != $ours} {
                    jlog debug "[$self LogTag]: $jid: the SFU's answer to offer $id ignored: $ours is out"
                } else {
                    $self MediaCatch $jid setRemoteDescription [$self Pc $jid pub] -sdp [dict get $e sdp] -type answer
                    $self PubWent $jid
                    $self PubSettled $jid
                }
            }
            Trickle          { $self OnTrickle $jid $e }
            ParticipantUpdate { $self OnParticipants $jid [dict getdef $e participants [list $e]] }
            TrackPublished {
                # Our track's sid at the SFU, for its mute (SetVideo, SetMute).
                set sid [dict getdef [dict getdef $e track {}] sid ""]
                if {$sid ne ""} { dict set Sess $jid published [dict get $e cid] $sid }
                $self PubWent $jid
                $self OurTrackUp $jid [dict get $e cid] [dict getdef $e track {}]
            }
            Speakers         { $self OnSpeakers $jid [dict getdef $e speakers {}] }
            TrackUnpublished { $self OurTrackGone $jid [dict getdef $e cid ""] [dict getdef $e sid ""] }
            TrackRefused { $self OurTrackRefused $jid [dict get $e cid] [dict get $e reason] }
            Quality - Pong {}
            RefreshToken     { dict set Sess $jid jwt [dict get $e jwt] }
            Leave {
                switch -- [dict getdef $e action DISCONNECT] {
                    RESUME    { $self WsLost $jid "the server asked us to resume" }
                    RECONNECT { $self Rejoin $jid }
                    default { $self Leave $jid "the call's server ended the call" }
                }
            }
            Timeout { $self WsLost $jid "the call's server stopped answering" }
            default { jlog debug "[$self LogTag]: LiveKit [dict get $e type] ignored" }
        }
    }

    # =====================================================================
    # Our permission to publish, withdrawn and given back
    # =====================================================================
    #
    # The SFU takes a track of ours down when we may not publish it any
    # more (a moderator's mute in a voice channel, a speaker sent back to
    # the audience) and expects it published anew once we may again. The
    # session holds an add_track back while the permission lacks it and
    # sends it when it comes (tacky-livekit's session.rs): a member who
    # joined without the permission needs no more than that. A track taken
    # down is announced again at once, held back the same way; once the SFU
    # published it (TrackPublished) its media goes out on a line of its own
    # in a new offer (tacky::media republishTrack), as the SFU knows a track
    # by its SSRCs. Sess `lost`: CID -> 1 once it is published again and
    # its offer is due. One offer at a time (PubOffer): the answer to the
    # one before would be taken for this one's. A backend that cannot (the
    # page's, the host app's) joins the SFU again instead when the
    # permission is back, as when the SFU asks for it. The microphone and
    # the camera alone: a share taken down is over, and no permission
    # starts it again; the next one is announced and, on a native backend,
    # whose sender has its line already, published anew the same way.
    method OurTrackGone {jid cid sid} {
        if {$cid eq "" || [dict getdef [dict get $Sess $jid published] $cid ""] ne $sid} return
        dict unset Sess $jid published $cid
        if {$cid ni {audio video}} {
            if {$cid ne "screen"} return
            if {[dict getdef [dict get $Sess $jid screen] native 0]} { dict set Sess $jid lost screen 0 }
            $self ScreenEnded $jid "the call's server took it down"
            return
        }
        dict set Sess $jid lost $cid 0
        jlog inform "[$self LogTag]: $jid: the SFU took our $cid down"
        if {[catch {$self Announce $jid $cid} err]} {
            jlog warn "[$self LogTag]: $jid: our $cid not announced again: $err"
        }
    }

    # The SFU publishes a track of ours not, whatever we may: said, since
    # the others neither hear nor see it, and a share ended.
    method OurTrackRefused {jid cid reason} {
        if {$cid ne "screen" && [dict exists $Sess $jid lost $cid]} { dict unset Sess $jid lost $cid }
        set what [dict getdef {audio microphone video camera screen screen screen_audio "screen's sound"} $cid $cid]
        set w "the call's server did not take our $what ($reason)"
        jlog warn "[$self LogTag]: $jid: $w"
        dict set Sess $jid warning $w
        $client emit groupcall <Warning> -jid $jid -reason $w -kind [$self Kind $jid] -code track-refused \
            -track [dict getdef {audio microphone video camera} $cid $cid]
        if {$cid eq "screen" && [dict getdef [dict get $Sess $jid screen] on 0]} {
            $self SetScreenShare -jid $jid -enabled 0
            return
        }
        $self Touch $jid
    }

    # Our shared screen ended by itself (stopped from the system, the
    # picker cancelled) or never started: the share is over, its sender let
    # go of the screen, and the host told.
    method ScreenEnded {jid reason} {
        if {![dict getdef [dict get $Sess $jid screen] on 0]} return
        set w "screen sharing ended: $reason"
        jlog inform "[$self LogTag]: $jid: $w"
        dict set Sess $jid warning $w
        $client emit groupcall <Warning> -jid $jid -reason $w -kind [$self Kind $jid]
        $self SetScreenShare -jid $jid -enabled 0
    }

    # Our microphone or camera told to the SFU, muted as it stands.
    method Announce {jid cid} {
        set muted [$self WantMuted $jid $cid]
        if {$cid eq "audio"} {
            $self Lk session add_track [dict get $Sess $jid lk] -cid audio -kind audio -source microphone \
                {*}[expr {$muted ? {-muted 1} : {}}]
        } else {
            $self Lk session add_track [dict get $Sess $jid lk] -cid video -kind video -source camera \
                -muted $muted {*}[$self CameraLayerOpts]
        }
    }

    method WantMuted {jid cid} {
        switch -- $cid {
            audio { return [dict get $Sess $jid muted] }
            video { return [expr {![dict get $Sess $jid camera]}] }
        }
        expr {![dict getdef [dict get $Sess $jid screen] on 0]}
    }

    # The SFU published CID: muted there as here, whatever was said while
    # it waited; one of the lost ones sends again.
    method OurTrackUp {jid cid track} {
        if {$cid in {audio video screen screen_audio}} {
            set want [$self WantMuted $jid $cid]
            set sid [dict getdef $track sid ""]
            if {$sid ne "" && [dict exists $track muted] && [dict get $track muted] != $want} {
                catch {$self Lk session mute [dict get $Sess $jid lk] $sid $want}
            }
        }
        if {![dict exists $Sess $jid lost $cid]} return
        dict set Sess $jid lost $cid 1
        $self Republish $jid
    }

    # The publisher's offers, one at a time (since 1.5.0 every one: the
    # camera's and the screen's used to go out over an unanswered one, and
    # the answer to the first was then taken for the second's). `pub_busy`
    # from the moment one is asked of the backend until the SFU's answer is
    # applied (PubSettled); one wanted meanwhile is `pub_next`, a single
    # offer made once the answer is in, carrying whatever was added or
    # taken off since. An answer that does not come in PUB_WAIT_MS holds
    # the next no longer (Tick): a call never waits for good on an SFU
    # that lost an offer. Only where the offers are made when we ask (the
    # backends in this process): the page and the host app make theirs
    # themselves, and those go out as they come, as before.
    method OffersOurs {} { Native }

    proc PubWaitMs {} "
        if {\[info exists ${ns}::PUB_WAIT_MS\]} { return \[set ${ns}::PUB_WAIT_MS\] }
        return 10000
    "

    # How long a connection asked for (at the join, by a resume) may take
    # before something is done about it, after TRIES things done: 20, 25, 30
    # and 35 s. Longer than LiveKit's own 15 s on either side, so that a slow
    # network's ICE is cut by none of ours, and the SFU's answer to its
    # failure (a resume, TCP or TLS in place of UDP) comes first.
    proc PubBackMs {{tries 0}} "
        set ms 20000
        if {\[info exists ${ns}::PUB_BACK_MS\]} { set ms \[set ${ns}::PUB_BACK_MS\] }
        expr {\$ms * (4 + \$tries) / 4}
    "

    # How long a connection may be down before the host is told, and how
    # long before the call is given up (MediaWatch).
    proc MediaWarnMs {} "
        if {\[info exists ${ns}::MEDIA_WARN_MS\]} { return \[set ${ns}::MEDIA_WARN_MS\] }
        return 5000
    "
    proc MediaBudgetMs {} "
        if {\[info exists ${ns}::MEDIA_BUDGET_MS\]} { return \[set ${ns}::MEDIA_BUDGET_MS\] }
        return 150000
    "

    # Whether the publisher's offer can be made under new ICE credentials:
    # the backend's restartIce, and the page, which is told (media_remote.tcl
    # <MediaRestartIce>).
    method RestartsIce {} {
        if {![catch {::tacky::media backend} b] && $b eq "remote"} { return 1 }
        expr {![catch {::tacky::media capability restartIce} is] && $is}
    }

    # -- the watch over the two media connections ----------------------------
    #
    # The signalling can be well while the publisher's or the subscriber's
    # pc never connects: the others do not hear us, or we do not hear them,
    # and nothing else says so. A leg (pub, sub) is watched from the moment
    # it has something to connect with (`legs`): the subscriber once it
    # answered an offer of the SFU's, the publisher once its offer was made
    # and has gone out. The session holds the offer of a listener, who may
    # publish nothing, for as long as that lasts, and a page makes none
    # while it asks for the microphone: such a publisher is idle, not down.
    # A leg that is offered connects whatever it carries (muted, an empty
    # channel: the SFU's first offer has its data channels).
    #
    # Sess `media`, {} while all is well, else the outage: `ms` its length,
    # `wait` the present attempt's (both count only while the signalling is
    # up, and a tick's share is five ticks at most: neither a tunnel nor a
    # machine asleep spends them), `legs` the ones it was seen on, `tries`
    # what was done, `told` the <Warning>'s code and `words` its words. Kept
    # over a resume and a rejoin, so that they cannot go on for ever: after
    # MEDIA_WARN_MS a <Warning> -code media-down, the phase `joining`; once
    # an attempt had its time (PubBackMs) a resume (the SFU and we restart
    # ICE), then twice a session of its own, then out; out too after
    # MEDIA_BUDGET_MS, whoever asked for the resumes. All legs up again:
    # `live`, no warning. The connections of the members' other SFUs are not
    # watched (`subs`; they act on `failed` alone), but while one of those
    # is up our own SFU's subscriber never ends the call.

    # LEG of our pcs made its description.
    method LegMade {jid leg} {
        if {$leg eq "sub" || [dict getdef [dict get $Sess $jid] pub_went 0]} {
            $self LegDue $jid $leg
        } else {
            dict set Sess $jid pub_made 1
        }
    }

    # The SFU published a track of ours or answered our offer: the session
    # holds no offer back.
    method PubWent {jid} {
        if {![dict exists $Sess $jid]} return
        dict set Sess $jid pub_went 1
        if {[dict getdef [dict get $Sess $jid] pub_made 0]} { $self LegDue $jid pub }
    }

    method LegDue {jid leg} {
        if {$leg in [dict getdef [dict get $Sess $jid] legs {}]} return
        dict set Sess $jid legs [linsert [dict getdef [dict get $Sess $jid] legs {}] end $leg]
        $self MediaStart $jid
    }

    # An attempt begins: a resume done (RESUMED), a session joined anew, a
    # leg asked for.
    method MediaStart {jid {resumed 0}} {
        set m [dict getdef [dict get $Sess $jid] media {}]
        if {![dict size $m]} {
            if {!$resumed || ![llength [$self LegsDown $jid]]} return
            set m [$self MediaNew]
        }
        dict set m wait 0
        dict set m at [tacky::clock milliseconds]
        if {$resumed} { dict set m tries [expr {max(1, [dict get $m tries])}] }
        dict set Sess $jid media $m
    }

    method MediaNew {} {
        dict create ms 0 wait 0 at [tacky::clock milliseconds] legs {} tries 0 told "" words ""
    }

    # A member's other SFU is heard (`subs`).
    method OthersHeard {jid} {
        dict for {key c} [$self SubsOf $jid] {
            if {[dict get $c state] eq "joined" && [dict getdef $c pc_state ""] eq "connected"} { return 1 }
        }
        return 0
    }

    # Somebody else publishes on our own SFU.
    method MainCarries {jid} {
        dict for {identity tracks} [dict getdef [dict get $Sess $jid] ptracks "" {}] {
            if {$identity ne [$self SelfId $jid] && [llength $tracks]} { return 1 }
        }
        return 0
    }

    # The watched legs that are not connected. A page or a host app that
    # reports no state of a pc is not taken to have lost it.
    method LegsDown {jid} {
        set s [dict get $Sess $jid]
        set quiet [expr {![catch {::tacky::media backend} b] && $b in {remote host}}]
        lmap leg [dict getdef $s legs {}] {
            set state [dict getdef $s ${leg}_state ""]
            if {$state eq "connected" || ($state eq "" && $quiet)} continue
            # Everyone publishes elsewhere: nothing is missing here.
            if {$leg eq "sub" && [$self OthersHeard $jid] && ![$self MainCarries $jid]} continue
            set leg
        }
    }

    proc MediaWords {down} {
        if {[llength $down] > 1} {
            return "the call's media is not connected: the others do not hear you, and you do not hear them"
        }
        if {$down eq "pub"} { return "your media does not reach the call: the others do not hear you" }
        return "the call's media does not reach you: you do not hear the others"
    }

    # Each tick, and as soon as no leg is down.
    method MediaWatch {jid now} {
        set s [dict get $Sess $jid]
        set m [dict getdef $s media {}]
        set down [$self LegsDown $jid]
        if {![dict size $m]} {
            if {![llength $down]} return
            set m [$self MediaNew]
        }
        set joined [expr {[dict get $s state] eq "joined"}]
        set step [expr {$joined ? min(max(0, $now - [dict get $m at]), 5 * [V TICK_MS]) : 0}]
        dict set m at $now
        dict incr m wait $step
        set over [expr {[dict get $m wait] >= [PubBackMs [dict get $m tries]]}]
        if {![llength $down]} {
            # Right after a rejoin the leg that was down is not asked for
            # yet: the outage is over when it is up, or was not asked for
            # by the time it should have been.
            set up 1
            foreach leg [dict get $m legs] {
                if {$leg ni [dict getdef $s legs {}]} { set up 0 }
            }
            dict set Sess $jid media $m
            if {$up || $over} { $self MediaUp $jid }
            return
        }
        dict incr m ms $step
        dict set m legs [lsort -unique [concat [dict get $m legs] $down]]
        set code media-down
        set words [MediaWords $down]
        # Those who publish on their own SFUs are heard: said, and no more.
        set spare [expr {$down eq "sub" && [$self OthersHeard $jid]}]
        if {$spare} {
            set code sfu-unreachable
            set words "the call's server could not be reached; the sound and picture of some members are missing"
            dict set m wait 0
            dict set m ms [expr {min([dict get $m ms], [MediaWarnMs])}]
        }
        if {[dict get $m ms] >= [MediaWarnMs] && $words ne [dict get $m words]} {
            set told [dict get $m told]
            # The state's warning follows; another's since is left alone.
            if {$told eq "" || [dict get $s warning] eq [dict get $m words]} {
                dict set Sess $jid warning $words
            }
            if {$told ne $code} {
                jlog inform "[$self LogTag]: $jid: $words ([join [lmap leg $down { string cat $leg " " [dict getdef $s ${leg}_state ""] }] {, }])"
                $client emit groupcall <Warning> -jid $jid -reason $words -kind [$self Kind $jid] -code $code
            }
            dict set m told $code
            dict set m words $words
            $self Touch $jid
        }
        dict set Sess $jid media $m
        if {!$joined || $spare} return
        if {[dict get $m ms] >= [MediaBudgetMs]} {
            $self MediaGivenUp $jid
            return
        }
        # Lost in the call: it may come back by itself, and the pc says
        # `failed` when it does not (OnMedia). Twice the time, for one that
        # says neither.
        if {[dict get $m tries] == 0} {
            set been 1
            foreach leg $down { if {$leg ni [dict getdef $s legs_up {}]} { set been 0 } }
            if {$been} { set over [expr {[dict get $m wait] >= 2 * [PubBackMs]}] }
        }
        if {$over} { $self MediaAgain $jid }
    }

    # The next thing to do about a leg that does not connect.
    method MediaAgain {jid} {
        set tries [dict get $Sess $jid media tries]
        if {$tries == 0} {
            dict set Sess $jid media tries 1
            $self WsLost $jid "our media did not connect"
        } elseif {$tries <= 2} {
            jlog inform "[$self LogTag]: $jid: our media did not connect after a resume; joining the SFU anew"
            dict set Sess $jid media tries [expr {$tries + 1}]
            $self Rejoin $jid
        } else {
            $self MediaGivenUp $jid
        }
    }

    # A session joined anew in an outage that did not come about (no token,
    # no socket), for a reason that may pass: that attempt is spent, 1 and
    # the next one made after the resume's delay while there is one; else 0.
    method MediaRetry {jid code} {
        set s [dict get $Sess $jid]
        set tries [dict getdef $s media tries 0]
        if {$tries ni {1 2} || [dict get $s state] ni {joining connecting}
                || $code ni {"" sfu-refused resource-constraint}} { return 0 }
        $self Teardown $jid 1
        dict set Sess $jid state joining
        dict set Sess $jid sid ""
        dict set Sess $jid media tries [expr {$tries + 1}]
        set delay [lindex [V RESUME_DELAYS_MS] end]
        dict set Sess $jid resume [tacky::clock after $delay [mymethod MediaRejoin $jid [dict get $s gen_n]]]
        return 1
    }

    method MediaRejoin {jid n} {
        if {![$self Current $jid $n]} return
        dict set Sess $jid resume ""
        if {[dict get $Sess $jid state] eq "joining"} { $self Rejoin $jid }
    }

    method MediaGivenUp {jid} {
        $self Fail $jid media-down "the call's media could not be connected"
    }

    method MediaUp {jid} {
        set s [dict get $Sess $jid]
        set m [dict getdef $s media {}]
        dict set Sess $jid media {}
        if {[dict getdef $m told ""] eq ""} return
        jlog inform "[$self LogTag]: $jid: the call's media is connected"
        if {[dict get $s warning] eq [dict get $m words]} { dict set Sess $jid warning "" }
        $self Touch $jid
    }

    method PubOffer {jid} {
        if {![dict exists $Sess $jid]} return
        set pc [$self Pc $jid pub]
        if {$pc eq ""} return
        if {![$self OffersOurs]} {
            $self MediaCatch $jid setLocalDescription $pc -type offer {*}[$self RestartOpt $jid]
            return
        }
        set now [tacky::clock milliseconds]
        if {[dict get $Sess $jid pub_busy]} {
            if {$now - [dict getdef [dict get $Sess $jid] pub_since $now] < [PubWaitMs]} {
                dict set Sess $jid pub_next 1
                return
            }
            jlog inform "[$self LogTag]: $jid: the SFU left our publisher's offer unanswered; the next one goes"
        }
        dict set Sess $jid pub_next 0
        dict set Sess $jid pub_busy 1
        dict set Sess $jid pub_since $now
        # The offer about to come is of the pc as it is now: a camera
        # being added is in it (CameraOffered).
        dict set Sess $jid pub_stale 0
        if {![$self MediaCatch $jid setLocalDescription $pc -type offer {*}[$self RestartOpt $jid]]} {
            dict set Sess $jid pub_busy 0
        }
    }

    # The option of the one offer that restarts ICE after a resume.
    method RestartOpt {jid} {
        if {![dict getdef [dict get $Sess $jid] pub_restart 0]} { return "" }
        dict set Sess $jid pub_restart 0
        return {-ice-restart 1}
    }

    # The publisher's offer answered, or its answer not to come: the one
    # that waited goes, with the lost tracks published again in it.
    method PubSettled {jid} {
        if {![dict exists $Sess $jid]} return
        dict set Sess $jid pub_busy 0
        $self Republish $jid
        if {![dict exists $Sess $jid] || [dict get $Sess $jid pub_busy]} return
        if {[dict getdef [dict get $Sess $jid] pub_next 0]} { $self PubOffer $jid }
    }

    # An offer the SFU never answered holds the queued one no longer.
    method PubTick {jid now} {
        set s [dict get $Sess $jid]
        if {![dict get $s pub_busy] || ![dict getdef $s pub_next 0]} return
        if {$now - [dict getdef $s pub_since $now] >= [PubWaitMs]} { $self PubOffer $jid }
    }

    # The lost tracks the SFU published again, sent again.
    method Republish {jid} {
        if {[dict get $Sess $jid pub_busy]} return
        set offer 0
        dict for {cid back} [dict get $Sess $jid lost] {
            if {!$back} continue
            if {[catch {$self Media republishTrack [$self Pc $jid pub] $cid} err]} {
                jlog inform "[$self LogTag]: $jid: we may publish our $cid again; joining the SFU anew ($err)"
                $self Rejoin $jid
                return
            }
            dict unset Sess $jid lost $cid
            jlog inform "[$self LogTag]: $jid: we may publish our $cid again"
            set offer 1
        }
        if {!$offer} return
        $self PubOffer $jid
    }

    # A full rejoin of the SFU: a new token, a new session.
    method Rejoin {jid} {
        $self Teardown $jid 1
        dict set Sess $jid state joining
        dict set Sess $jid sid ""
        $self FetchToken $jid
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

    # Our cryptor's reports (transform mode; a host's or a page's cryptor
    # reports frameCryptorState itself): an index of a participant's that
    # failed past the tolerance is decryptionFailed, one whose frames open
    # again with no new key ok, a bound track whose
    # participant's key has not come in KEY_WAIT_MS is missingKey, fed to
    # tacky::media::e2ee as the backend's state would be.
    method CryptorEvents {jid now} {
        set s [dict get $Sess $jid]
        if {[dict get $s e2ee] ne "transform" || [dict get $s cryptor] eq ""} return
        if {[catch {$self Lk cryptor events [dict get $s cryptor]} events]} { set events {} }
        foreach e $events {
            set is [dict getdef $e type ""]
            if {$is ni {undecryptable decryptable}} continue
            set who [dict getdef $e participant ""]
            if {$who eq ""} continue
            catch {::tacky::media::e2ee::frame_state [$self E2eeId $jid] [dict create type frameCryptorState \
                track "" participant $who state [expr {$is eq "decryptable" ? "ok" : "decryptionFailed"}]]}
        }
        if {![dict exists $Sess $jid]} return
        dict for {who since} [dict get $Sess $jid key_wait] {
            if {[dict exists [dict get $Sess $jid got_keys] $who]} {
                dict unset Sess $jid key_wait $who
            } elseif {$now - $since >= [V KEY_WAIT_MS]} {
                dict unset Sess $jid key_wait $who
                catch {::tacky::media::e2ee::frame_state [$self E2eeId $jid] [dict create type frameCryptorState \
                    track "" participant $who state missingKey]}
            }
        }
    }

    # Every call left, REASON on <Left>: what account.tcl asks (through
    # groupcall LeaveAll) when the account's connections move behind a
    # proxy, which a call's media could not follow.
    method LeaveAll {reason} {
        foreach jid [dict keys $Sess] { catch {$self Leave $jid $reason} }
        # And one asked for with no session yet (LeavePending; since 1.5.0-rc2).
        foreach jid [$self Pending] { catch {$self LeavePending $jid $reason} }
    }

    method MediaCatch {jid args} {
        if {[catch {$self Media {*}$args} err]} {
            jlog warn "[$self LogTag]: $jid: tacky::media [lindex $args 0]: $err"
            return 0
        }
        return 1
    }

    # In the call: the two PeerConnections, our tracks, the frame
    # function, and the keys.
    method OnJoined {jid e} {
        set s [dict get $Sess $jid]
        dict set Sess $jid sid [dict getdef $e sid ""]
        # Who the SFU says we are names our own participant in its
        # updates; which key ring our frames are sent under is ours to
        # say: the identity we derive (SelfIdentity), never the SFU's, or
        # an SFU naming us after a member would have that member's keys
        # land in our sending ring.
        set me [$self SelfIdentity $jid]
        set said [dict getdef $e identity ""]
        if {$me eq ""} { set me $said }
        if {$said ne "" && $said ne $me} {
            jlog inform "[$self LogTag]: $jid: the SFU names us \"$said\", not \"$me\"; our keys stay under \"$me\""
        }
        dict set Sess $jid self_identity [if {$said ne ""} {string cat $said} else {string cat $me}]
        dict set Sess $jid key_identity $me
        # LiveKit's RTCIceServer dicts as the backends take ICE servers:
        # stun:/turn: URLs, a TURN server's credentials in the URL; under
        # ice_relay_only its TURN ones alone, the pcs relay-only.
        set relay [$self RelayIce [IceUrls [dict getdef $e ice_servers {}]]]
        if {$relay eq "-"} {
            $self Fail $jid relay-unavailable "ice_relay_only, and the SFU lists no TURN service"
            return
        }
        lassign $relay relay ice
        dict set Sess $jid relay_only $relay
        # The frame E2EE, the type's (JoinE2ee): 0 when the call cannot go
        # on (it has left already).
        if {![$self JoinE2ee $jid $e $me]} return
        # A host or a page that owns the microphone and the camera opens
        # them by <State>'s `muted` and `camera`: told before its pcs.
        if {[dict exists $Dirty $jid]} {
            tacky::clock after cancel [dict get $Dirty $jid]
            $self FlushState $jid
            if {![dict exists $Sess $jid]} return
        }
        set s [dict get $Sess $jid]
        set sealed [expr {[dict get $s e2ee] ni {"" none}}]
        set pcs {}
        foreach which {sub pub} {
            set pc $self/[string map {/ _ @ _} $jid]/$which
            # -sid and -emit are for the remote backend (the page reports
            # under the sid, calls.tcl RemotePc finds the pc by it); -sfu
            # tells the host and the page which leg of the SFU this pc is
            # (the publisher sends our tracks only, the subscriber receives
            # everyone's and sends nothing); -e2ee 1 that its frames are
            # encrypted, so a pc that never got its frame hook carries none.
            if {![$self MediaCatch $jid createPeer $pc -command [mymethod OnMedia $jid $which] \
                    -ice-servers $ice -relay-only $relay -sid "$jid#$which" -emit [list $client emit calls] \
                    -video [expr {$which eq "pub" && [dict get $s video]}] \
                    -sfu [expr {$which eq "pub" ? "publisher" : "subscriber"}] -e2ee $sealed]} {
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
        dict set Sess $jid withheld {}
        # An encrypted call's subscriber through the frame transform before
        # its first track: a page attaches its receivers' transforms as
        # they come, and Chromium runs none attached to an audio receiver
        # whose frames already flow.
        if {$sealed} {
            if {![$self E2eeOrFail attach $jid [dict get $pcs sub]]} return
        }
        set pub [dict get $pcs pub]
        # Our microphone and camera on the publisher's two tracks, as
        # calls.tcl attaches a 1:1 call's (AttachMedia, AttachVideoSender).
        set camera [dict get $Sess $jid camera]
        Publish [list $self MediaCatch $jid] $pub [dict get $s video] $camera \
            [$self MicOpts [dict get $Sess $jid muted]] [$self CameraFor $jid] [$self CameraLayers]
        if {![$self E2eeOrFail bind $jid $pub audio -direction send]} return
        # A microphone muted while joining starts muted (SetMute).
        if {[dict get $Sess $jid muted]} { $self MicGain $jid $pub 0 }
        $self Announce $jid audio
        if {[dict get $s video]} {
            if {![$self E2eeOrFail bind $jid $pub video -direction send]} return
            $self Announce $jid video
        }
        $self PubOffer $jid
        dict set Sess $jid state joined
        dict set Sess $jid tries 0
        dict set Sess $jid lost_at ""
        # Joined anew in an outage: its legs have the time of a first join.
        $self MediaStart $jid
        dict set Sess $jid since [tacky::clock microseconds]
        $self SessJoined $jid
        $self OnParticipants $jid [dict getdef $e participants {}]
        $client emit groupcall <Joined> -jid $jid -chat [$self ChatOf $jid] -kind [$self Kind $jid] \
            -focus [$self FocusView $jid]
        # The members already in: peers, and the type's own (the keys).
        set live [$self Live $jid]
        set own [$self SelfKey $jid]
        foreach {k m} $live {
            if {$k ne $own} { $self PeerJoined $jid $k $m }
        }
        $self SessPeers $jid
        $self SubsSync $jid
        $self Touch $jid
    }

    # Our side of the call on the publisher PC through MEDIA (a
    # tacky::media prefix): the microphone on a sendonly audio track with
    # MIC's options (attachAudio's), and for a VIDEO call the camera CAM on
    # a sendonly video track, off unless CAMERA is on, in LAYERS simulcast
    # layers when more than one (CameraLayers). A backend of this process is
    # told it is off first, and opens no device before it is on.
    proc Publish {media pc video camera mic cam {layers 1}} {
        {*}$media addTrack $pc audio -kind audio -direction sendonly
        {*}$media attachAudio $pc audio {*}$mic
        if {!$video} return
        {*}$media addTrack $pc video -kind video -direction sendonly \
            {*}[expr {$layers > 1 ? [list -layers $layers] : {}}]
        if {!$camera && [Native]} { {*}$media setVideoEnabled $pc -on 0 }
        {*}$media attachVideoSender $pc video -device-id $cam
        if {!$camera} { {*}$media setVideoEnabled $pc -on 0 }
    }

    # Whether the media backend is this process's own.
    proc Native {} {
        expr {![catch {::tacky::media backend} b] && $b in {webrtc datachannel}}
    }

    # The microphone's and the speakers' attachAudio options: the host's
    # preferred devices and gains, as calls.tcl's AttachMedia has them. MUTED:
    # the microphone opens at no gain, where the gain is ours to set again.
    method MicOpts {{muted 0}} {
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
        if {$muted && ![catch {::tacky::media capability audioVolume} can] && $can} {
            dict set opts -input-volume 0.0
        }
        return $opts
    }

    # The host's preferred camera, "" for the backend's default.
    # Simulcast (since 1.3.0-rc9): on a backend that sends layers
    # (capability `simulcast`: webrtc) the camera goes to the SFU as
    # SIMULCAST_LAYERS layers, each half the size of the next, and the SFU
    # forwards each subscriber the one its link and its view take; a
    # shared screen stays one layer. Anywhere else one layer, as before.
    method CameraLayers {} {
        set n [V SIMULCAST_LAYERS]
        if {$n < 2 || [catch {::tacky::media capability simulcast} can] || !$can} { return 1 }
        return $n
    }

    # The camera's add_track options for its layers: their number and the
    # top layer's size (the backend's capture size, the SFU's hint for
    # which layer a subscriber's view takes).
    method CameraLayerOpts {} {
        set n [$self CameraLayers]
        if {$n < 2} { return {} }
        list -layers $n -width [V CAMERA_WIDTH] -height [V CAMERA_HEIGHT]
    }

    method CameraId {} {
        set cam ""
        catch {set cam [[$client cget -owner] video get_preferred_camera]}
        return $cam
    }

    # The preferred camera, for this call to open: kept, so that one chosen
    # while our camera is off is opened with it (SetVideo).
    method CameraFor {jid} {
        set cam [$self CameraId]
        dict set Sess $jid camera_id $cam
        return $cam
    }

    method OnSubscriberOffer {jid sdp} {
        dict set Sess $jid sub_sdp $sdp
        set pc [$self Pc $jid sub]
        if {$pc eq ""} return
        if {[$self MediaCatch $jid setRemoteDescription $pc -sdp $sdp -type offer]} {
            dict set Sess $jid answers_due [AnswerAsked [dict getdef [dict get $Sess $jid] answers_due {}]]
            if {![$self MediaCatch $jid setLocalDescription $pc -type answer] && [dict exists $Sess $jid]} {
                dict set Sess $jid answers_due [AnswerMade [dict getdef [dict get $Sess $jid] answers_due {}]]
            }
        }
    }

    # The answers a pc of the SFU's offers has yet to make, {N SINCE}: of two
    # offers in a row (two resumes that reached the SFU together, a socket
    # we had given up and the next) only the last one's answer goes out. The
    # SFU takes one, and closes the session on a second. An offer the pc could
    # not answer (its error, AnswerFailed) is off the count; an answer that
    # never came holds none back for longer than PubWaitMs since SINCE, the
    # first offer of those that are due, however many came after it.
    proc AnswerAsked {due} {
        set now [tacky::clock milliseconds]
        lassign $due n since
        if {$n in {"" 0} || $now - $since >= [PubWaitMs]} { return [list 1 $now] }
        list [incr n] $since
    }
    proc AnswerMade {due} {
        lassign $due n since
        list [expr {$n eq "" ? 0 : max(0, $n - 1)}] $since
    }
    # Whether the event EV of a pc of the SFU's offers says that an answer
    # asked for will not come. A description that did not apply says so twice,
    # of the offer and then of the answer: the second counts.
    proc AnswerFailed {ev} {
        expr {[dict get $ev type] eq "error" && [dict getdef $ev op ""] eq "setLocalDescription"}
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
        if {[dict getdef [dict get $Sess $jid] relay_only 0] && [set ev [RelayOnlyEvent $ev]] eq ""} return
        switch -- [dict get $ev type] {
            localDescription {
                $self LegMade $jid $which
                if {$which eq "pub"} {
                    if {![dict get $Sess $jid pub_busy]} {
                        # The page's own offer: nobody asked for it.
                        dict set Sess $jid pub_since [tacky::clock milliseconds]
                    }
                    dict set Sess $jid pub_busy 1
                    # The first offer that carries our shared screen.
                    set sh [dict get $Sess $jid screen]
                    set first [expr {[dict getdef $sh on 0] && ![dict getdef $sh offered 0]
                        && [SdpVideoSends [dict get $ev sdp] screen] > 0}]
                    if {$first} { dict set Sess $jid screen offered 1 }
                    $self CameraOffered $jid [dict get $ev sdp] $first
                    # A session whose socket just went takes no offer: it
                    # stays unanswered, and is made again once resumed.
                    if {[catch {$self Lk session offer $lk [dict get $ev sdp]} id]} {
                        jlog debug "[$self LogTag]: $jid: the publisher's offer not sent: $id"
                        set id 0
                    }
                    dict set Sess $jid pub_offer_id $id
                } else {
                    set due [AnswerMade [dict getdef [dict get $Sess $jid] answers_due {}]]
                    dict set Sess $jid answers_due $due
                    if {[lindex $due 0]} return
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
                jlog inform "[$self LogTag]: $jid: the [expr {$which eq "pub" ? "publisher" : "subscriber"}]'s connection: [dict get $ev state]"
                if {[dict get $ev state] ne "closed"} { dict set Sess $jid ${which}_state [dict get $ev state] }
                # It had a path: watched, whatever was seen of its offer.
                if {[dict get $ev state] in {connected disconnected failed}} { $self LegDue $jid $which }
                if {[dict get $ev state] eq "connected"} {
                    dict set Sess $jid legs_up [lsort -unique [linsert [dict getdef [dict get $Sess $jid] legs_up {}] end $which]]
                }
                if {![llength [$self LegsDown $jid]]} { $self MediaWatch $jid [tacky::clock milliseconds] }
                if {[dict get $ev state] eq "failed"} { $self WsLost $jid "the media connection failed" }
            }
            deviceLost {
                if {$which eq "pub" && [dict get $ev kind] eq "camera" && [dict get $ev id] eq "screen"} {
                    $self ScreenEnded $jid [dict getdef $ev reason ""]
                }
            }
            error {
                jlog debug "[$self LogTag]: $jid: the [expr {$which eq "pub" ? "publisher" : "subscriber"}]'s [dict getdef $ev op ""]: [dict getdef $ev reason ""]"
                if {$which eq "sub" && [AnswerFailed $ev]} {
                    dict set Sess $jid answers_due [AnswerMade [dict getdef [dict get $Sess $jid] answers_due {}]]
                }
                if {$which eq "pub" && [$self ScreenInstead $jid]
                        && [dict getdef $ev op ""] in {attachVideoSender setVideoDevice}} {
                    $self ScreenEnded $jid [dict getdef $ev reason ""]
                    return
                }
                # The page could not add the camera it was asked for
                # (<MediaAddVideo>: getUserMedia refused): AddCamera's.
                if {$which eq "pub" && [dict get $Sess $jid adding] ne ""} {
                    $self CameraFailed $jid [dict getdef $ev reason ""]
                } elseif {$which eq "pub" && [Native]
                        && [dict getdef $ev op ""] in {attachVideoSender setVideoDevice}} {
                    $self CameraLost $jid [dict getdef $ev reason ""]
                }
            }
            frameCryptorState {
                catch {::tacky::media::e2ee::frame_state [$self E2eeId $jid] $ev}
            }
        }
        $self Flush $jid
    }

    # A participant's track on the subscriber pc: the speakers or a video
    # channel, and the cryptor told whose frames these are (the offer's
    # msid names LiveKit's participant sid|track sid).
    method OnTrack {jid ev} {
        set identity [$self TrackIdentity $jid $ev]
        if {$identity eq "" || ![$self IdentityLive $jid $identity] || [$self SourceUnknown $jid $ev]} {
            # Its participant not known yet (the track can come before the
            # SFU's ParticipantUpdate or the member's membership, Matrix's
            # or a voice channel's occupancy item), or its source (camera
            # or screen: the update naming the track not come yet): held,
            # HOLD_MAX at most, until all are there or HOLD_MS ran out
            # (RetryHeld). Someone with no membership (Live), or a track
            # nobody's, is never played, never keyed (the subscription
            # gate). The same track reported again while held (a
            # renegotiation) is held once, as its latest report.
            set track [dict getdef $ev track ""]
            set held [lmap h [dict get $Sess $jid held] {
                if {$track ne "" && [dict getdef [lindex $h 1] track ""] eq $track} continue
                set h
            }]
            if {[llength $held] >= [V HOLD_MAX]} {
                jlog inform "[$self LogTag]: a track of '$identity' in $jid's call not played: too many held"
                return
            }
            dict set Sess $jid held [linsert $held end \
                [list [expr {[tacky::clock milliseconds] + [V HOLD_MS]}] $ev]]
            return
        }
        $self PlayTrack $jid $ev $identity
    }

    # 1 while the SFU has not said what a subscribed track shows: the
    # offer's msid names a LiveKit track sid no ParticipantUpdate listed
    # yet (TrackSource would take it for a camera, a shared screen's
    # sound for a microphone). Only where a screen is watched by choice
    # (SCREEN_OPT_IN, a voice channel's): there a screen taken for a
    # camera is never watched and its sound plays unasked.
    method SourceUnknown {jid ev {conn ""}} {
        if {![V SCREEN_OPT_IN]} { return 0 }
        set tsid [MsidTrack [$self ConnSdp $jid $conn] [dict getdef $ev mid ""]]
        expr {$tsid ne "" && ![dict exists [dict get $Sess $jid lktracks] $tsid]}
    }

    # The participant of a subscribed track: the subscriber offer's msid
    # names its LiveKit sid, the SFU's ParticipantUpdate its identity; ""
    # while either is missing. CONN: the connection ("" the call's own).
    method TrackIdentity {jid ev {conn ""}} {
        set psid [MsidParticipant [$self ConnSdp $jid $conn] [dict getdef $ev mid ""]]
        if {$psid eq ""} { return "" }
        dict getdef [$self ConnIdentities $jid $conn] $psid ""
    }

    # A track of a live member: the cryptor told whose frames these are,
    # then the speakers or a video channel. CONN: the connection whose
    # subscriber pc it came on ("" the call's own).
    method PlayTrack {jid ev identity {conn ""}} {
        set pc [$self ConnPc $jid $conn]
        set track [dict get $ev track]
        # A screen nobody asked to watch (SCREEN_OPT_IN), come before the
        # SFU had our unsubscription: not played, kept for a watch (the
        # SFU's later subscription reuses its transceiver, and the media
        # says no new track for it).
        if {[V SCREEN_OPT_IN] && [$self TrackSource $jid $ev $conn] eq "screen"
                && ![dict exists [$self SG $jid watch] $identity]} {
            jlog debug "[$self LogTag]: $identity's screen in $jid not played: not watched"
            set tsid [MsidTrack [$self ConnSdp $jid $conn] [dict getdef $ev mid ""]]
            set kept [dict getdef [$self SG $jid gated] $identity {}]
            set kept [lmap e $kept { if {[dict get [lindex $e 1] track] eq $track} continue; set e }]
            dict set Sess $jid gated $identity [lrange [linsert $kept end [list $tsid $ev $conn]] end-3 end]
            return
        }
        if {![$self E2ee bind $jid $pc $track -direction recv -participant $identity \
                -mid [dict getdef $ev mid ""]]} return
        if {[dict get $Sess $jid e2ee] eq "transform" && ![dict exists [dict get $Sess $jid got_keys] $identity]
                && ![dict exists [dict get $Sess $jid key_wait] $identity]} {
            dict set Sess $jid key_wait $identity [tacky::clock milliseconds]
        }
        # The same audio track of the same participant reported again (a
        # renegotiation, a reused transceiver, a watched screen's sound
        # replayed and then reported afresh) is attached once.
        set again [expr {[dict getdef [dict get $Sess $jid track_ids] $track ""] eq $identity}]
        dict set Sess $jid track_ids $track $identity
        if {[dict get $ev kind] eq "audio"} {
            # Kept off (SetDeafen, SetListen), and the SFU subscribed us
            # all the same: we asked before it had done so, right after a
            # join or a move. Said again now that it has (issue #168); the
            # track is attached for when the sound comes back.
            if {[$self SoundOff $jid $identity]} {
                set tsid [MsidTrack [$self ConnSdp $jid $conn] [dict getdef $ev mid ""]]
                if {$tsid ne ""} {
                    $self SubscribeSids $jid [list $tsid] 0
                    $self FlushAll $jid
                }
            }
            # With the microphone's gain as it stands: left out it is 1.0,
            # which the backend would set the device to.
            if {!$again} {
                set mic {}
                if {![catch {[$client cget -owner] audio get_volume -kind capture} v]} {
                    set mic [list -input-volume $v]
                }
                $self MediaCatch $jid attachAudio $pc $track {*}$mic
            }
        } else {
            # Their camera's stream or their shared screen's, as the SFU
            # named the track's source.
            set field [expr {[$self TrackSource $jid $ev $conn] eq "screen" ? "screens" : "streams"}]
            dict set Sess $jid track_src $track $field
            set prev [dict getdef [$self SG $jid track_chan] $track ""]
            $self MediaCatch $jid attachVideoReceiver $pc $track
            # A track whose frame channel came already (the SFU reusing a
            # transceiver: a camera unpublished, then a shared screen on
            # it): what it showed before is not shown as that any more,
            # and where the backend keeps its one stream per remote track
            # and says no new channel (webrtc), the one it named is what
            # the track shows now.
            if {$prev ne ""} {
                set other [expr {$field eq "screens" ? "streams" : "screens"}]
                if {[dict getdef [dict get $Sess $jid $other] $identity ""] eq $prev} {
                    dict unset Sess $jid $other $identity
                }
                if {[dict getdef [$self SG $jid track_chan] $track ""] eq $prev} {
                    dict set Sess $jid $field $identity $prev
                    if {$field eq "screens"} { $self ScreenStream $jid $identity }
                }
                $self Touch $jid
            }
            # A backend with no video channel (the page: it reports each
            # track with calls media_track and renders it itself) has the
            # track's own id for the participant's tile.
            if {[catch {::tacky::media capability videoChannel} vc] || !$vc} {
                dict set Sess $jid $field $identity $track
                if {$field eq "screens"} { $self ScreenStream $jid $identity }
                $self Touch $jid
            }
        }
    }

    # A frame channel came up: a participant's video on the subscriber
    # (the host's participants[].stream: a frame stream's name, or on the
    # host backend its track id), or our own self-view on the publisher
    # (the state's preview). CONN: the connection whose subscriber pc it
    # came on ("" the call's own): a channel may come before its track was
    # played (a screen not watched yet), named by that pc's offer.
    method OnVideoChannel {jid which ev {conn ""}} {
        set view [dict filter [dict getdef $ev channel {}] key name id]
        if {$which eq "pub"} {
            if {[dict getdef $ev direction ""] eq "preview"} {
                # The screen's own track has its own self-view; the
                # camera's stays the call's.
                if {[dict getdef $ev track ""] eq "screen" && [dict getdef [dict get $Sess $jid screen] own 0]} {
                    dict set Sess $jid screen_preview $view
                } elseif {[Native] && ![dict get $Sess $jid camera] && [dict get $Sess $jid adding] ne "1"
                        && ![$self ScreenInstead $jid]} {
                    # Said before the camera went off: that stream is gone.
                    return
                } else {
                    dict set Sess $jid preview $view
                }
            }
            $self Touch $jid
            return
        }
        set identity [dict getdef [dict get $Sess $jid track_ids] [dict getdef $ev track ""] ""]
        if {$identity eq ""} { set identity [$self TrackIdentity $jid $ev $conn] }
        if {$identity eq ""} return
        set field [dict getdef [dict get $Sess $jid track_src] [dict getdef $ev track ""] ""]
        if {$field eq ""} { set field [expr {[$self TrackSource $jid $ev $conn] eq "screen" ? "screens" : "streams"}] }
        set chan [dict getdef $view name [dict getdef $view id ""]]
        dict set Sess $jid $field $identity $chan
        if {[dict getdef $ev track ""] ne ""} { dict set Sess $jid track_chan [dict get $ev track] $chan }
        if {$field eq "screens"} { $self ScreenStream $jid $identity }
        $self Touch $jid
    }

    # What a subscribed track shows, `screen` or `camera`: the offer's msid
    # names its LiveKit track sid, the SFU's ParticipantUpdate its source.
    method TrackSource {jid ev {conn ""}} {
        set tsid [MsidTrack [$self ConnSdp $jid $conn] [dict getdef $ev mid ""]]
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
        if {!$now} {
            $self WatchOff $jid $identity
            dict unset Sess $jid screens $identity
            $self ScreenForget $jid $identity
        }
        foreach {k m} [$self Live $jid] {
            if {[IdentityOf $m] ne $identity} continue
            $client emit groupcall <ScreenShare> -jid $jid -nick [dict get $m user] \
                -peer [$self PeerJid $jid $m] -sid $identity \
                -enabled $now -self 0 -kind [$self Kind $jid]
            break
        }
        $self Touch $jid
    }

    # A session key that may be missing (a type's creator need not fill
    # the screen watch's keys): its value, {} for none.
    method SG {jid key} { dict getdef [dict get $Sess $jid] $key {} }

    # A connection of the call, CONN "" its own (where we publish), else a
    # subscriber-only one at another member's SFU (SubsOf's key): its
    # LiveKit session, subscriber pc, subscriber offer, participants by sid
    # ("" or {} for one not there).
    method ConnLk {jid conn} {
        if {$conn eq ""} { return [dict get $Sess $jid lk] }
        dict getdef [dict getdef [$self SubsOf $jid] $conn {}] lk ""
    }
    method ConnPc {jid conn} {
        if {$conn eq ""} { return [$self Pc $jid sub] }
        dict getdef [dict getdef [$self SubsOf $jid] $conn {}] pc ""
    }
    method ConnSdp {jid conn} {
        if {$conn eq ""} { return [dict get $Sess $jid sub_sdp] }
        dict getdef [dict getdef [$self SubsOf $jid] $conn {}] sub_sdp ""
    }
    method ConnIdentities {jid conn} {
        if {$conn eq ""} { return [dict get $Sess $jid identities] }
        dict getdef [dict getdef [$self SubsOf $jid] $conn {}] identities {}
    }

    # IDENTITY is at one of the call's SFUs at least.
    method IdentityAt {jid identity} {
        if {$identity in [dict values [dict get $Sess $jid identities]]} { return 1 }
        dict for {key c} [$self SubsOf $jid] {
            if {$identity in [dict values [dict get $c identities]]} { return 1 }
        }
        return 0
    }

    # IDENTITY's tracks at every SFU of the call, as their latest
    # ParticipantUpdate there listed them (ptracks: CONN -> identity ->
    # tracks).
    method MemberTracks {jid identity} {
        set out {}
        dict for {conn ids} [$self SG $jid ptracks] {
            lappend out {*}[dict getdef $ids $identity {}]
        }
        return $out
    }

    # Whether a member has a camera's track at an SFU, muted or not: one who
    # joined with sound alone may have turned it on since.
    method HasCamera {jid identity} {
        foreach t [$self MemberTracks $jid $identity] {
            if {[dict getdef $t kind audio] eq "video" && [dict getdef $t source 0] ne [V SRC_SCREEN]} { return 1 }
        }
        return 0
    }

    # Track SIDS subscribed (ON 1) or unsubscribed at the SFU of the
    # connection that carries each (ptracks; one not listed anywhere is
    # the call's own connection's). The frames go out with the next flush
    # (FlushAll, or the caller's).
    method SubscribeSids {jid sids on} {
        set where {}
        dict for {conn ids} [$self SG $jid ptracks] {
            dict for {identity tracks} $ids {
                foreach t $tracks {
                    set sid [dict getdef $t sid ""]
                    if {$sid ne ""} { dict set where $sid $conn }
                }
            }
        }
        set groups {}
        foreach sid $sids {
            if {$sid eq ""} continue
            dict lappend groups [dict getdef $where $sid ""] $sid
        }
        dict for {conn group} $groups {
            set lk [$self ConnLk $jid $conn]
            if {$lk eq ""} continue
            if {[catch {$self Lk session subscribe $lk $group $on} err]} {
                jlog inform "[$self LogTag]: $jid: a subscription at [if {$conn eq ""} {string cat "the call's SFU"} else {string cat $conn}] not asked: $err"
            }
        }
    }

    # Every connection's queued frames to its SFU.
    method FlushAll {jid} {
        $self Flush $jid
        foreach key [dict keys [$self SubsOf $jid]] { $self SubFlush $jid $key }
    }

    # Watching a shared screen by choice (a type whose
    # SCREEN_OPT_IN is 1, a voice channel's: Discord's "Watch"): the join
    # keeps auto_subscribe=1, so a member's microphone and camera come by
    # themselves as before and the membership and deafening gates stay as
    # they were, and the tracks of a screen (SCREEN_SHARE, its
    # SCREEN_SHARE_AUDIO) are unsubscribed at the SFU as they appear
    # (ScreenGate), until the user watches that member (WatchStream):
    # <StreamWatch> names them by nick and by occupant id (their identity,
    # a voice channel's key);
    # then subscribed, and once their video plays groupcall <StreamWatch>
    # -watching 1 with its stream. Its end (unwatched, the share stopped,
    # the sharer gone, our leave or a full rejoin) is <StreamWatch>
    # -watching 0 and the tracks off again.
    #
    # IDENTITY's screen tracks are SSIDS now and the shared one TSID (""
    # for none): new ones not watched unsubscribed, a stopped share no
    # longer watched, then TheirScreen.
    method ScreenGate {jid identity ssids tsid} {
        if {[V SCREEN_OPT_IN]} {
            set had [dict getdef [$self SG $jid screen_sids] $identity {}]
            dict set Sess $jid screen_sids $identity $ssids
            if {![dict exists [$self SG $jid watch] $identity]} {
                set new [lmap x $ssids { if {$x in $had} continue; set x }]
                if {[llength $new]} { $self SubscribeSids $jid $new 0 }
            }
        }
        $self TheirScreen $jid $identity $tsid
    }

    # A share stopped: what is kept for a watch again (the held-back
    # tracks, the last stream) only of IDENTITY's screen tracks still
    # published (a share stopped by a mute keeps its track, and starts
    # again on it); those of a track gone are dropped, so a share started
    # on a new track never names the old one's stream.
    method ScreenForget {jid identity} {
        if {![V SCREEN_OPT_IN]} return
        set ssids [dict getdef [$self SG $jid screen_sids] $identity {}]
        set kept [lmap e [dict getdef [$self SG $jid gated] $identity {}] {
            if {[lindex $e 0] ni $ssids} continue
            set e
        }]
        if {[llength $kept]} { dict set Sess $jid gated $identity $kept } else {
            if {[dict exists $Sess $jid gated]} { dict unset Sess $jid gated $identity }
        }
        lassign [dict getdef [$self SG $jid screen_last] $identity {}] ltsid
        if {$ltsid ni $ssids && [dict exists $Sess $jid screen_last]} { dict unset Sess $jid screen_last $identity }
    }

    # SIDS without IDENTITY's screen tracks while nobody watches them (what
    # a resubscription may ask for).
    method Gated {jid identity sids} {
        if {![V SCREEN_OPT_IN] || [dict exists [$self SG $jid watch] $identity]} { return $sids }
        set ssids [dict getdef [$self SG $jid screen_sids] $identity {}]
        lmap x $sids { if {$x in $ssids} continue; set x }
    }

    # IDENTITY's screen plays (its stream in screens): <StreamWatch> 1
    # with it, once per stream, while watched.
    method ScreenStream {jid identity} {
        if {![V SCREEN_OPT_IN] || ![dict exists [$self SG $jid watch] $identity]} return
        set stream [dict getdef [dict get $Sess $jid screens] $identity ""]
        # Kept for a watch again of the same track (its sid): it stays on
        # the subscriber pc.
        if {$stream ne ""} {
            dict set Sess $jid screen_last $identity \
                [list [dict getdef [dict get $Sess $jid sharing] $identity ""] $stream]
        }
        if {$stream eq "" || [dict getdef [$self SG $jid watch_told] $identity ""] eq $stream} return
        dict set Sess $jid watch_told $identity $stream
        $client emit groupcall <StreamWatch> -jid $jid -nick [dict get $Sess $jid watch $identity] -occupant_id [$self WatchKey $jid $identity] \
            -watching 1 -stream $stream -kind [$self Kind $jid]
    }

    # IDENTITY's screen no longer watched: <StreamWatch> 0 (NICK the name
    # shown, the one watched under when ""), and with UNSUB its tracks still
    # at the SFU unsubscribed (not for a sharer gone or our own session
    # ending).
    method WatchOff {jid identity {nick ""} {unsub 1}} {
        if {![dict exists [$self SG $jid watch] $identity]} return
        if {$nick eq ""} { set nick [dict get $Sess $jid watch $identity] }
        set occ [$self WatchKey $jid $identity]
        dict unset Sess $jid watch $identity
        if {[dict exists $Sess $jid watch_key]} { dict unset Sess $jid watch_key $identity }
        if {[dict exists $Sess $jid watch_told]} { dict unset Sess $jid watch_told $identity }
        if {[dict exists $Sess $jid screens]} { dict unset Sess $jid screens $identity }
        set ssids [dict getdef [$self SG $jid screen_sids] $identity {}]
        if {$unsub && [llength $ssids]} {
            $self SubscribeSids $jid $ssids 0
            $self FlushAll $jid
        }
        $client emit groupcall <StreamWatch> -jid $jid -nick $nick -occupant_id $occ -watching 0 -stream "" \
            -kind [$self Kind $jid]
        $self Touch $jid
    }

    # The member key a watch of IDENTITY was asked by (<StreamWatch>'s
    # occupant_id, the <State> row's: a voice channel's identity itself, a
    # MatrixRTC member's user|device).
    method WatchKey {jid identity} {
        dict getdef [$self SG $jid watch_key] $identity $identity
    }

    # groupcall watch_stream (a type with SCREEN_OPT_IN): the shared screen
    # of the member KEY (-occupant_id, a voice channel's key: exact), else
    # of the first with NICK (-nick), watched (its tracks subscribed: the
    # video, and its sound unless we are deafened) or no longer.
    method WatchStream {args} {
        array set opts {-jid "" -nick "" -occupant_id "" -enabled 1}
        array set opts $args
        set jid [Bare $opts(-jid)]
        if {![dict exists $Sess $jid]} { error "watch_stream: not in a call in $jid" }
        set identity ""
        set key ""
        set nick $opts(-nick)
        foreach {k m} [$self Live $jid] {
            if {$k eq [$self SelfKey $jid]} continue
            if {$opts(-occupant_id) ne "" ? $k eq $opts(-occupant_id) : [dict get $m user] eq $opts(-nick)} {
                set identity [IdentityOf $m]
                set key $k
                set nick [dict get $m user]
                break
            }
        }
        set who [if {$opts(-occupant_id) ne ""} {string cat $opts(-occupant_id)} else {string cat $opts(-nick)}]
        set on [expr {$opts(-enabled) ? 1 : 0}]
        if {!$on} {
            if {$identity ne ""} { $self WatchOff $jid $identity $nick }
            return
        }
        if {$identity eq "" || ![dict exists [dict get $Sess $jid sharing] $identity]} {
            return -code error -errorcode {TACKY GROUPCALL NOT_SHARING} \
                "watch_stream: not-sharing: $who shares no screen in $jid"
        }
        if {[dict exists [$self SG $jid watch] $identity]} return
        dict set Sess $jid watch $identity $nick
        dict set Sess $jid watch_key $identity $key
        set sids [dict getdef [$self SG $jid screen_sids] $identity {}]
        if {[$self SoundOff $jid $identity]} {
            # Deafened, or their sound off for us (SetListen): the screen's
            # sound stays off (SetDeafen, SetListen turn it on).
            set audio [dict getdef [$self SG $jid audio_sids] $identity {}]
            set sids [lmap x $sids { if {$x in $audio} continue; set x }]
        }
        if {[llength $sids]} {
            $self SubscribeSids $jid $sids 1
            $self FlushAll $jid
        }
        # Its tracks come back on the transceivers they had: those of the
        # screen shared now (its tracks' sids, the video's and its sound's)
        # held back played now, or the
        # stream watched before of that same track shown again; a share
        # stopped and started on a new track waits for that track.
        set tsid [dict get $Sess $jid sharing $identity]
        set ssids [dict getdef [$self SG $jid screen_sids] $identity {}]
        set kept [lmap e [dict getdef [$self SG $jid gated] $identity {}] {
            if {[lindex $e 0] ni $ssids} continue
            lrange $e 1 2
        }]
        if {[dict exists $Sess $jid gated]} { dict unset Sess $jid gated $identity }
        foreach e $kept {
            lassign $e ev conn
            if {[$self ConnPc $jid $conn] ne ""} { $self PlayTrack $jid $ev $identity $conn }
        }
        lassign [dict getdef [$self SG $jid screen_last] $identity {}] ltsid lstream
        if {![llength $kept] && $ltsid eq $tsid && $lstream ne ""
                && [dict getdef [dict get $Sess $jid screens] $identity ""] eq ""} {
            dict set Sess $jid screens $identity $lstream
        }
        $self ScreenStream $jid $identity
        $self Touch $jid
        return
    }

    # The held tracks again: played once their participant is a live
    # member, dropped when their time ran out.
    method RetryHeld {jid} {
        if {![dict exists $Sess $jid]} return
        set held [dict get $Sess $jid held]
        if {![llength $held]} return
        dict set Sess $jid held {}
        set now [tacky::clock milliseconds]
        foreach h $held {
            lassign $h deadline ev
            if {![dict exists $Sess $jid] || [dict get $Sess $jid pcs] eq ""} return
            set identity [$self TrackIdentity $jid $ev]
            set live [expr {$identity ne "" && [$self IdentityLive $jid $identity]}]
            # A source never named by its time is played as the SFU's
            # default, a camera's (or a microphone's) track.
            if {$live && (![$self SourceUnknown $jid $ev] || $now >= $deadline)} {
                $self PlayTrack $jid $ev $identity
            } elseif {$now >= $deadline} {
                jlog inform "[$self LogTag]: a track of '$identity', who is not in $jid's call, not played"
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
    # membership (Live: not subscribed, no key). CONN: the connection whose
    # SFU said it ("" the call's own); a member's view (MemberUpdate) is
    # what every connection lists of them.
    method OnParticipants {jid list {conn ""}} {
        foreach p $list {
            if {![dict exists $Sess $jid] || ($conn ne "" && ![dict exists [$self SubsOf $jid] $conn])} return
            set sid [dict getdef $p sid ""]
            set identity [dict getdef $p identity ""]
            if {$sid eq "" || $identity eq ""} continue
            if {[dict getdef $p state ""] eq "DISCONNECTED"} {
                $self ConnIdentitySet $jid $conn $sid ""
                # Their tracks there gone, unless they came back under a new
                # sid before the old one's end was said.
                if {$identity ni [dict values [$self ConnIdentities $jid $conn]]
                        && [dict exists $Sess $jid ptracks $conn]} {
                    dict unset Sess $jid ptracks $conn $identity
                }
                if {[$self IdentityAt $jid $identity]} {
                    # Still at another SFU of the call: what is left there.
                    $self MemberUpdate $jid $identity
                } else {
                    $self MemberGone $jid $identity
                }
                continue
            }
            $self ConnIdentitySet $jid $conn $sid $identity
            set tracks [dict getdef $p tracks {}]
            dict set Sess $jid ptracks $conn $identity $tracks
            # What each track shows: a shared screen's tracks, its video
            # (SCREEN_SHARE) and its sound (SCREEN_SHARE_AUDIO), or else
            # a camera's or a microphone's.
            foreach t $tracks {
                set source [dict getdef $t source 0]
                if {[dict getdef $t sid ""] ne ""} {
                    dict set Sess $jid lktracks [dict get $t sid] \
                        [expr {$source == [V SRC_SCREEN] || $source == [V SRC_SCREEN_AUDIO] ? "screen" : "camera"}]
                }
            }
            $self MemberUpdate $jid $identity
        }
        if {$conn eq ""} { $self RetryHeld $jid } else { $self SubRetryHeld $jid $conn }
        $self Touch $jid
    }

    # CONN's participant SID is IDENTITY now ("" for gone).
    method ConnIdentitySet {jid conn sid identity} {
        set path [expr {$conn eq "" ? {identities} : [list subs $conn identities]}]
        if {$identity eq ""} {
            if {[dict exists $Sess $jid {*}$path]} { dict unset Sess $jid {*}$path $sid }
        } else {
            dict set Sess $jid {*}$path $sid $identity
        }
    }

    # IDENTITY at no SFU of the call any more: their mute forgotten, their
    # screen no longer watched (nothing left to unsubscribe) and its share
    # over.
    method MemberGone {jid identity} {
        if {[dict exists [$self SG $jid gone] $identity]} {
            # Their next tracks are new ones.
            dict set Sess $jid gone $identity tracks {}
            foreach f {streams screens} { dict unset Sess $jid gone $identity $f }
        }
        dict unset Sess $jid mutes $identity
        $self WatchOff $jid $identity "" 0
        foreach k {screen_sids gated screen_last} {
            if {[dict exists $Sess $jid $k]} { dict unset Sess $jid $k $identity }
        }
        $self TheirScreen $jid $identity ""
    }

    # IDENTITY's tracks at every SFU of the call (MemberTracks) as one
    # member: their microphone's and camera's mute, their shared screen
    # (ScreenGate: a track of its own, apart from the camera's mute), their
    # sound for a deafened call or one off for us, and the subscription
    # gate for someone with no membership.
    method MemberUpdate {jid identity} {
        set tracks [$self MemberTracks $jid $identity]
        set mute {audio_muted 0 video_muted 0}
        set screen ""
        set asids {}
        set ssids {}
        set sids {}
        foreach t $tracks {
            set tsid [dict getdef $t sid ""]
            if {$tsid ne ""} { lappend sids $tsid }
            if {[dict getdef $t kind audio] eq "audio" && $tsid ne ""} { lappend asids $tsid }
            set source [dict getdef $t source 0]
            set src [expr {$source == [V SRC_SCREEN] || $source == [V SRC_SCREEN_AUDIO] ? "screen" : "camera"}]
            if {$src eq "screen" && $tsid ne ""} { lappend ssids $tsid }
            if {$source == [V SRC_SCREEN_AUDIO]} continue
            if {$src eq "screen"} {
                if {![dict getdef $t muted 0]} { set screen $tsid }
                continue
            }
            if {[dict getdef $t muted 0]} {
                dict set mute [expr {[dict getdef $t kind audio] eq "video" ? "video_muted" : "audio_muted"}] 1
            }
        }
        dict set Sess $jid mutes $identity $mute
        set self_identity [dict getdef [dict get $Sess $jid] self_identity ""]
        if {$identity ne $self_identity} {
            $self ScreenGate $jid $identity $ssids $screen
            # Their sound, for a deafened call (SetDeafen) or theirs off
            # for us (SetListen): new tracks of theirs unsubscribed as
            # they come (a screen's sound not watched is ScreenGate's
            # already).
            set had [dict getdef [dict getdef [dict get $Sess $jid] audio_sids {}] $identity {}]
            dict set Sess $jid audio_sids $identity $asids
            if {[$self SoundOff $jid $identity]} {
                set new [$self Gated $jid $identity [lmap x $asids { if {$x in $had} continue; set x }]]
                if {[llength $new]} { $self SubscribeSids $jid $new 0 }
            }
        }
        if {![$self IdentityLive $jid $identity] && $identity ne $self_identity} {
            if {[llength $sids]} {
                $self SubscribeSids $jid $sids 0
                dict set Sess $jid unsubscribed $identity $sids
            }
            jlog inform "[$self LogTag]: $identity is in $jid's SFU room with no membership; not subscribed"
        }
    }

    # Members whose membership came after the SFU named them: their tracks
    # subscribed after all, and any of theirs held played.
    method Resubscribe {jid} {
        if {![dict exists $Sess $jid] || [dict get $Sess $jid lk] eq ""} return
        dict for {identity sids} [dict get $Sess $jid unsubscribed] {
            if {![$self IdentityLive $jid $identity]} continue
            dict unset Sess $jid unsubscribed $identity
            if {[$self SoundOff $jid $identity]} {
                # Deafened, or their sound off for us: it stays off
                # (SetDeafen, SetListen turn it on).
                set audio [dict getdef [dict getdef [dict get $Sess $jid] audio_sids {}] $identity {}]
                set sids [lmap x $sids { if {$x in $audio} continue; set x }]
            }
            # A screen of theirs not watched stays off (WatchStream).
            set sids [$self Gated $jid $identity $sids]
            if {![llength $sids]} continue
            $self SubscribeSids $jid $sids 1
            jlog inform "[$self LogTag]: $identity is a member of $jid's call now; subscribed"
        }
        $self RetryHeld $jid
        foreach key [dict keys [$self SubsOf $jid]] { $self SubRetryHeld $jid $key }
        if {[dict exists $Sess $jid]} { $self FlushAll $jid }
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
        $self GoneBack $jid $key
        $client emit groupcall <PeerJoined> -jid $jid -nick [dict get $m user] \
            -peer [$self PeerJid $jid $m] -sid [IdentityOf $m] \
            -video [expr {[dict get $m intent] eq "video"}] -kind [$self Kind $jid]
        $self Resubscribe $jid
    }

    method PeerLeft {jid key reason} {
        if {![dict exists [dict get $Sess $jid peers] $key]} return
        dict unset Sess $jid peers $key
        lassign [$self LeftMember $jid $key] user identity peer
        $self GoneKeep $jid $key $identity
        if {[dict get $Sess $jid cryptor] ne ""} {
            catch {$self Lk cryptor drop [dict get $Sess $jid cryptor] $identity}
        }
        dict unset Sess $jid got_keys $identity
        dict unset Sess $jid peer_keys $identity
        $self WatchOff $jid $identity "" 0
        foreach k {key_wait resent unsubscribed streams mutes sharing screens audio_sids screen_sids gated screen_last} {
            if {[dict exists $Sess $jid $k]} { dict unset Sess $jid $k $identity }
        }
        $client emit groupcall <PeerLeft> -jid $jid -nick $user \
            -peer $peer -sid $identity -reason $reason -kind [$self Kind $jid]
    }

    # A member may be out for a moment only: their membership lapsed while
    # their device was busy or offline, and it is written again. They never
    # left the SFU, so nothing tells us their tracks anew, and they need not
    # know that they were out, so their key may not come again. What PeerLeft
    # takes away is noted here (Sess gone: IDENTITY -> {key at keys tracks
    # streams screens}): their keys for GONE_KEYS_MS, 0 where a type's
    # members start with new keys; their tracks while they stay at the SFU.
    method GoneKeep {jid key identity} {
        set s [dict get $Sess $jid]
        set tracks {}
        if {[$self IdentityAt $jid $identity]} {
            dict for {track who} [dict get $s track_ids] {
                if {$who eq $identity} { lappend tracks $track }
            }
        }
        set keys {}
        if {[V GONE_KEYS_MS] > 0} { set keys [dict getdef $s peer_keys $identity {}] }
        if {![llength $tracks] && ![dict size $keys]} return
        set g [dict create key $key at [tacky::clock milliseconds] keys $keys tracks $tracks]
        foreach f {streams screens} {
            if {[llength $tracks] && [dict exists $s $f $identity]} { dict set g $f [dict get $s $f $identity] }
        }
        dict set Sess $jid gone $identity $g
    }

    # Who of the gone the member KEY was, "" for nobody.
    method GoneIdentity {jid key} {
        dict for {identity g} [$self SG $jid gone] {
            if {[dict get $g key] eq $key} { return $identity }
        }
        return ""
    }

    # Keys kept no longer than their time.
    method GonePrune {jid now} {
        dict for {identity g} [$self SG $jid gone] {
            if {$now - [dict get $g at] >= [V GONE_KEYS_MS]} {
                if {[llength [dict get $g tracks]]} {
                    dict set Sess $jid gone $identity keys {}
                } else {
                    dict unset Sess $jid gone $identity
                }
            }
        }
    }

    # The member KEY is in the call again: their keys, whose frames each
    # track of theirs carries, what those show, and their mute and share as
    # the SFU told them last.
    method GoneBack {jid key} {
        $self GonePrune $jid [tacky::clock milliseconds]
        set identity [$self GoneIdentity $jid $key]
        if {$identity eq ""} return
        set g [dict get $Sess $jid gone $identity]
        dict unset Sess $jid gone $identity
        dict for {index k} [dict get $g keys] {
            if {[dict exists $Sess $jid peer_keys $identity $index]} continue
            dict set Sess $jid peer_keys $identity $index $k
            dict set Sess $jid got_keys $identity 1
            if {[dict get $Sess $jid e2ee] ne ""} {
                $self E2ee set_key $jid $identity $index $k
            } else {
                dict set Sess $jid pending_keys [list {*}[dict get $Sess $jid pending_keys] $identity $index $k]
            }
        }
        if {[dict size [dict get $g keys]] && [dict get $Sess $jid e2ee] ne ""} { $self KeyCame $jid $identity }
        foreach track [dict get $g tracks] {
            if {[dict getdef [dict get $Sess $jid track_ids] $track ""] ne $identity} continue
            if {[dict get $Sess $jid cryptor] ne ""} {
                catch {$self Lk cryptor bind_track [dict get $Sess $jid cryptor] $track $identity}
            }
        }
        foreach f {streams screens} {
            if {[dict exists $g $f] && ![dict exists $Sess $jid $f $identity]} {
                dict set Sess $jid $f $identity [dict get $g $f]
            }
        }
        if {[llength [dict get $g tracks]] && [dict get $Sess $jid e2ee] eq "transform"
                && ![dict exists $Sess $jid got_keys $identity]} {
            dict set Sess $jid key_wait $identity [tacky::clock milliseconds]
        }
        jlog inform "[$self LogTag]: $identity is back in $jid's call: [dict size [dict get $g keys]] keys, [llength [dict get $g tracks]] tracks"
        if {[$self IdentityAt $jid $identity]} { $self MemberUpdate $jid $identity }
    }

    # groupcall leave.
    method LeaveVerb {args} {
        array set opts {-jid ""}
        array set opts $args
        if {$opts(-jid) eq ""} return
        set jid [Bare $opts(-jid)]
        # No session yet: the type's (LeavePending: a token still asked).
        if {![dict exists $Sess $jid]} {
            $self LeavePending $jid
            return
        }
        $self Leave $jid left
        return
    }

    # A join or a call that cannot go on: a <Warning> (CODE the warning's
    # code, "" for none), then out.
    method Fail {jid code why {status ""}} {
        if {![dict exists $Sess $jid]} return
        jlog inform "[$self LogTag]: $jid: $why"
        if {[$self MediaRetry $jid $code]} return
        dict set Sess $jid warning $why
        $client emit groupcall <Warning> -jid $jid -reason $why -kind [$self Kind $jid] \
            {*}[expr {$code eq "" ? {} : [list -code $code]}] {*}[expr {$status eq "" ? {} : [list -status $status]}]
        if {[dict get $Sess $jid ours] && [dict get $Sess $jid state] eq "joining"} {
            $client emit groupcall <StartFailed> -chat [$self ChatOf $jid] -reason $why -kind [$self Kind $jid]
        }
        if {$code ne "media-down"} { set code "" }
        $self Leave $jid $why $code
    }

    method Leave {jid reason {code ""}} {
        if {![dict exists $Sess $jid]} return
        set s [dict get $Sess $jid]
        if {[dict get $s state] eq "leaving"} return
        dict set Sess $jid state leaving
        $self LeaveSignal $jid $s
        if {[dict get $s lk] ne ""} {
            catch {$self Lk session leave [dict get $s lk]}
            catch {$self Flush $jid}
        }
        foreach k [dict keys [dict get $s peers]] { $self PeerLeft $jid $k "session ended" }
        $self Teardown $jid
        $self LeaveDone $jid $s $reason
        set st [$self StateOf $jid]
        dict set st phase ended
        dict set st reason [if {$reason ne "left"} {string cat $reason}]
        dict set st participants {}
        if {$code ne ""} { dict set st code $code }
        dict unset Sess $jid
        catch {$client HoldActive "[$self LogTag] $jid" 0}
        $self SendState $st
        dict set Sent $jid ended
        $client emit groupcall <Left> -jid $jid -chat [$self ChatOf $jid] -reason $reason -kind [$self Kind $jid] \
            {*}[expr {$code eq "" ? {} : [list -code $code]}]
        $self Touch $jid
    }

    # Everything native of the session closed: the SFU's socket, the
    # pcs, the session, the cryptor and the policy, the keys and the
    # token. REJOIN (a full reconnect the SFU asked for) keeps the delayed
    # leave's restart and the membership's refresh running.
    method Teardown {jid {rejoin 0}} {
        $self SubsClose $jid 1
        set s [dict get $Sess $jid]
        set timers [expr {$rejoin ? {resume tick} : {restart refresh resume tick}}]
        foreach t $timers {
            if {[dict get $s $t] ne ""} { tacky::clock after cancel [dict get $s $t] }
            dict set Sess $jid $t ""
        }
        if {[dict get $s ws] ne ""} { catch {[dict get $s ws] close} }
        # The pcs close before their frame hooks go: a hook cleared first
        # (setFrameTransform -fn 0, a cryptor disabled) lets the frames
        # still on their way out leave in the clear until the close. A
        # closed pc calls its hook no more
        # (tacky_media_close_peer), so the adapter's close may then release
        # the hooks' contexts and free our cryptor.
        dict for {which pc} [dict get $s pcs] { catch {$self Media closePeer $pc} }
        if {[dict getdef $s e2ee ""] ne ""} {
            catch {::tacky::media::e2ee::close [$self E2eeId $jid]}
        } elseif {[dict get $s cryptor] ne ""} {
            catch {$self Lk cryptor free [dict get $s cryptor]}
        }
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
        # A rejoin starts watching nobody's screen (Leave's PeerLeft has
        # told each watch's end already).
        foreach identity [dict keys [$self SG $jid watch]] { $self WatchOff $jid $identity "" 0 }
        dict set Sess $jid pub_busy 0
        dict set Sess $jid pub_next 0
        dict set Sess $jid pub_stale 0
        dict set Sess $jid pub_offer_id 0
        dict set Sess $jid answers_due {}
        dict set Sess $jid pub_restart 0
        foreach k {pub_state sub_state legs legs_up} { dict set Sess $jid $k "" }
        foreach k {pub_made pub_went} { dict set Sess $jid $k 0 }
        foreach k {held unsubscribed key_wait resent streams track_ids preview published lost speakers mutes
                screen sharing screens lktracks track_src watch watch_told screen_sids gated screen_last ptracks
                track_chan watch_key screen_preview gone} {
            dict set Sess $jid $k {}
        }
        if {[dict exists $Sess $jid audio_sids]} { dict set Sess $jid audio_sids {} }
        if {[dict get $s level_timer] ne ""} { tacky::clock after cancel [dict get $s level_timer] }
        dict set Sess $jid level_timer ""
        dict set Sess $jid level_sent ""
        # A full rejoin comes back without our shared screen: said so.
        if {$rejoin && [dict getdef [dict get $s screen] on 0]} {
            set me [$self MeNick $jid]
            $client emit groupcall <ScreenShare> -jid $jid -nick $me -peer [jid bare [$client cget -jid]] \
                -sid [dict getdef $s self_identity ""] -enabled 0 -self 1 -kind [$self Kind $jid]
        }
    }

    # =====================================================================
    # The other members' SFUs (MSC4143 multi_sfu)
    # =====================================================================
    #
    # Under multi_sfu (Element Call 0.28 and later) each member publishes
    # on its own SFU and subscribes on every other member's. Beside the
    # call's own connection (where we publish), the engine holds one
    # subscriber-only connection per other SFU the type's SubFoci names:
    # Sess `subs`, KEY -> {focus n state lk ws ws_error pc sub_sdp
    # identities held tries lost_at timer}. Each has its own token
    # (SubToken), WebSocket and LiveKit session, and a subscriber pc whose
    # frames go through the call's one frame E2EE (tacky::media::e2ee keys
    # by participant, so every member's key is on every connection with no
    # more work, and our key only on the publisher: we send nothing
    # there). Its tracks are played as the main subscriber's, behind the
    # same gate: a participant with no membership is not subscribed, and a
    # track nobody's is held for HOLD_MS and never played. A connection
    # lost is dialled again, a new token first, after the next of
    # RESUME_DELAYS_MS; past RESUME_BUDGET_MS it is given up (a <Warning>
    # -code sfu-unreachable) until the members' foci change. Its
    # participants go through OnParticipants and its tracks through
    # PlayTrack as the call's own connection's do (CONN its key), so the
    # speakers there, the shared screens and their watch gate, the mutes
    # and the deafen/listen gates are the same; a connection closed or lost
    # takes what it carried out of the merged view.

    method SubsOf {jid} {
        if {![dict exists $Sess $jid]} { return {} }
        dict getdef [dict get $Sess $jid] subs {}
    }

    # The subscriber pcs: {KEY PC ..} of the connections up.
    method SubPcs {jid} {
        set out {}
        dict for {key c} [$self SubsOf $jid] {
            if {[dict get $c pc] ne ""} { lappend out $key [dict get $c pc] }
        }
        return $out
    }

    # The connections the members' foci want now: new ones opened, ones no
    # member publishes on any more closed (given-up ones stay given up
    # while still wanted).
    method SubsSync {jid} {
        if {![dict exists $Sess $jid] || [dict get $Sess $jid state] ni {joined resuming}} return
        if {[catch {$self SubFoci $jid} want]} {
            jlog warn "[$self LogTag]: $jid: the members' SFUs: $want"
            return
        }
        set subs [$self SubsOf $jid]
        dict for {key c} $subs {
            if {![dict exists $want $key]} { $self SubClose $jid $key }
        }
        dict for {key focus} $want {
            if {![dict exists [$self SubsOf $jid] $key]} { $self SubOpen $jid $key $focus }
        }
    }

    method SubSet {jid key field value} {
        if {![dict exists $Sess $jid] || ![dict exists [$self SubsOf $jid] $key]} return
        dict set Sess $jid subs $key $field $value
    }

    method SubGet {jid key field} {
        dict get [$self SubsOf $jid] $key $field
    }

    method SubCurrent {jid key n} {
        expr {[dict exists $Sess $jid] && [dict exists [$self SubsOf $jid] $key]
            && [dict get [$self SubsOf $jid] $key n] == $n}
    }

    method SubOpen {jid key focus} {
        set c [dict create focus $focus n [incr Seq] state token lk "" ws "" ws_error "" pc "" \
            sub_sdp "" identities {} held {} speakers {} tries 0 lost_at "" timer "" url "" jwt ""]
        dict set Sess $jid subs $key $c
        jlog inform "[$self LogTag]: $jid: a member publishes on $key: subscribing there"
        $self SubToken $jid $focus [mymethod SubOnToken $jid $key [dict get $c n]]
    }

    method SubOnToken {jid key n verdict args} {
        if {![$self SubCurrent $jid $key $n]} return
        if {$verdict ne "ok"} {
            $self SubLost $jid $key "no token: [lindex $args 0]"
            return
        }
        lassign $args url jwt
        $self SubSet $jid $key url $url
        $self SubSet $jid $key jwt $jwt
        set lk [$self Lk session new -protocol [V PROTOCOL] -sdk tacky \
            -version [package present tacky::xmpp::client] -auto-subscribe 1]
        $self SubSet $jid $key lk $lk
        $self SubSet $jid $key state connecting
        set wsUrl [$self Lk session connect_url $lk $url $jwt]
        if {[catch {$self WsConnect $wsUrl [mymethod SubWsOpen $jid $key $n] [mymethod SubWsEvent $jid $key $n]} h]} {
            $self SubLost $jid $key [Redact $h]
            return
        }
        $self SubSet $jid $key ws $h
    }

    method SubWsOpen {jid key n h r} {
        if {![$self SubCurrent $jid $key $n] || [$self SubGet $jid $key ws] ne $h} return
        if {![dict getdef $r ok 0]} {
            $self SubSet $jid $key ws ""
            $self SubLost $jid $key [dict getdef $r error "no connection"]
            return
        }
        $self SubFlush $jid $key
    }

    method SubWsEvent {jid key n h ev} {
        if {![$self SubCurrent $jid $key $n] || [$self SubGet $jid $key ws] ne $h} return
        switch -- [dict get $ev type] {
            binary {
                foreach e [$self Lk session feed [$self SubGet $jid $key lk] [dict get $ev data]] {
                    if {![$self SubCurrent $jid $key $n]} return
                    $self SubLk $jid $key $e
                }
                if {[$self SubCurrent $jid $key $n]} { $self SubFlush $jid $key }
            }
            error { $self SubSet $jid $key ws_error [dict get $ev error] }
            close {
                set why [$self SubGet $jid $key ws_error]
                if {$why eq ""} { set why [dict getdef $ev reason ""] }
                if {$why eq ""} { set why "closed ([dict getdef $ev code 1006])" }
                $self SubSet $jid $key ws ""
                $self SubLost $jid $key $why
            }
        }
    }

    method SubFlush {jid key} {
        set c [dict get [$self SubsOf $jid] $key]
        if {[dict get $c lk] eq "" || [dict get $c ws] eq ""} return
        foreach frame [$self Lk session out [dict get $c lk]] {
            if {[catch {[dict get $c ws] send -binary $frame} err]} {
                jlog inform "[$self LogTag]: a frame to $key not sent: $err"
            }
        }
    }

    method SubLk {jid key e} {
        set c [dict get [$self SubsOf $jid] $key]
        switch -- [dict get $e type] {
            Joined {
                set pc $self/[string map {/ _ @ _ : _} $jid]/sub/[dict get $c n]
                set sealed [expr {[dict get $Sess $jid e2ee] ni {"" none}}]
                set relay [$self RelayIce [IceUrls [dict getdef $e ice_servers {}]]]
                if {$relay eq "-"} {
                    $self SubLost $jid $key "ice_relay_only, and its SFU lists no TURN service"
                    return
                }
                lassign $relay relay ice
                $self SubSet $jid $key relay_only $relay
                if {![$self MediaCatch $jid createPeer $pc -command [mymethod SubMedia $jid $key $pc] \
                        -ice-servers $ice -relay-only $relay -sid "$jid#sub[dict get $c n]" -emit [list $client emit calls] \
                        -video 0 -sfu subscriber -e2ee $sealed]} {
                    $self SubLost $jid $key "its media could not start"
                    return
                }
                dict for {kind codecs} [V CODECS] {
                    catch {$self Media setCodecPreference $pc -kind $kind -codecs $codecs}
                }
                $self SubSet $jid $key pc $pc
                $self SubSet $jid $key answers_due {}
                if {$sealed && ![$self E2ee attach $jid $pc]} {
                    $self SubLost $jid $key "its frames could not be decrypted here"
                    return
                }
                $self SubSet $jid $key state joined
                $self SubSet $jid $key tries 0
                $self SubSet $jid $key lost_at ""
                jlog inform "[$self LogTag]: $jid: subscribed on $key ([dict get $c url])"
                $self SubParticipants $jid $key [dict getdef $e participants {}]
            }
            SubscriberOffer {
                $self SubSet $jid $key sub_sdp [dict get $e sdp]
                set pc [dict get $c pc]
                if {$pc ne "" && [$self MediaCatch $jid setRemoteDescription $pc -sdp [dict get $e sdp] -type offer]} {
                    $self SubSet $jid $key answers_due [AnswerAsked [dict getdef $c answers_due {}]]
                    if {![$self MediaCatch $jid setLocalDescription $pc -type answer]
                            && [dict exists $Sess $jid] && [dict exists [$self SubsOf $jid] $key]} {
                        $self SubSet $jid $key answers_due [AnswerMade [dict getdef [dict get [$self SubsOf $jid] $key] answers_due {}]]
                    }
                }
            }
            Trickle {
                set pc [dict get $c pc]
                if {[dict get $e target] != 1 || $pc eq "" || [catch {J jparse [dict get $e candidate]} cand]} return
                if {[J jval $cand candidate] eq ""} return
                $self MediaCatch $jid addRemoteCandidate $pc -candidate [J jval $cand candidate] -mid [J jval $cand sdpMid]
            }
            ParticipantUpdate { $self SubParticipants $jid $key [dict getdef $e participants [list $e]] }
            Speakers { $self OnSpeakers $jid [dict getdef $e speakers {}] $key }
            RefreshToken { $self SubSet $jid $key jwt [dict get $e jwt] }
            Leave { $self SubLost $jid $key "the server asked us to leave" }
            Timeout { $self SubLost $jid $key "the server stopped answering" }
            default {}
        }
    }

    method SubMedia {jid key pc ev} {
        if {![dict exists $Sess $jid] || ![dict exists [$self SubsOf $jid] $key]
                || [$self SubGet $jid $key pc] ne $pc} return
        set lk [$self SubGet $jid $key lk]
        if {[dict getdef [dict get [$self SubsOf $jid] $key] relay_only 0]
                && [set ev [RelayOnlyEvent $ev]] eq ""} return
        switch -- [dict get $ev type] {
            localDescription {
                set due [AnswerMade [dict getdef [dict get [$self SubsOf $jid] $key] answers_due {}]]
                $self SubSet $jid $key answers_due $due
                if {![lindex $due 0]} { $self Lk session answer $lk [dict get $ev sdp] }
            }
            iceCandidate {
                $self Lk session trickle $lk 1 [J jtext [J jobj candidate [J jstr [dict get $ev candidate]] \
                    sdpMid [J jstr [dict get $ev mid]]]]
            }
            track { $self SubTrack $jid $key $ev }
            videoChannel { $self OnVideoChannel $jid sub $ev $key }
            connectionState {
                $self SubSet $jid $key pc_state [dict get $ev state]
                if {[dict get $ev state] eq "failed"} { $self SubLost $jid $key "its media connection failed" }
            }
            frameCryptorState { catch {::tacky::media::e2ee::frame_state [$self E2eeId $jid] $ev} }
            error {
                if {[AnswerFailed $ev]} {
                    $self SubSet $jid $key answers_due [AnswerMade [dict getdef [dict get [$self SubsOf $jid] $key] answers_due {}]]
                }
            }
        }
        if {[dict exists $Sess $jid] && [dict exists [$self SubsOf $jid] $key]} { $self SubFlush $jid $key }
    }

    # Who is at that SFU: as the call's own connection's (OnParticipants,
    # CONN KEY), merged per member with every other SFU's.
    method SubParticipants {jid key list} {
        $self OnParticipants $jid $list $key
    }

    # A track on the subscriber pc there: played as the call's own
    # connection's (PlayTrack), or held while its participant or its
    # source is not known yet, as OnTrack holds.
    method SubTrack {jid key ev} {
        set identity [$self TrackIdentity $jid $ev $key]
        if {$identity eq "" || ![$self IdentityLive $jid $identity] || [$self SourceUnknown $jid $ev $key]} {
            set track [dict getdef $ev track ""]
            set held [lmap h [$self SubGet $jid $key held] {
                if {$track ne "" && [dict getdef [lindex $h 1] track ""] eq $track} continue
                set h
            }]
            if {[llength $held] >= [V HOLD_MAX]} {
                jlog inform "[$self LogTag]: a track of '$identity' at $key not played: too many held"
                return
            }
            $self SubSet $jid $key held [linsert $held end \
                [list [expr {[tacky::clock milliseconds] + [V HOLD_MS]}] $ev]]
            return
        }
        $self PlayTrack $jid $ev $identity $key
    }

    method SubRetryHeld {jid key} {
        if {![dict exists [$self SubsOf $jid] $key]} return
        set held [$self SubGet $jid $key held]
        if {![llength $held]} return
        $self SubSet $jid $key held {}
        set now [tacky::clock milliseconds]
        foreach h $held {
            lassign $h deadline ev
            if {![dict exists [$self SubsOf $jid] $key] || [$self SubGet $jid $key pc] eq ""} return
            set identity [$self TrackIdentity $jid $ev $key]
            set live [expr {$identity ne "" && [$self IdentityLive $jid $identity]}]
            if {$live && (![$self SourceUnknown $jid $ev $key] || $now >= $deadline)} {
                $self PlayTrack $jid $ev $identity $key
            } elseif {$now >= $deadline} {
                jlog inform "[$self LogTag]: a track at $key of '$identity', who is not in $jid's call, not played"
            } else {
                dict set Sess $jid subs $key held [linsert [$self SubGet $jid $key held] end $h]
            }
        }
    }

    # Each tick: the sessions' own ticks (pings), the held tracks, the
    # foci the members want.
    method SubsTick {jid now} {
        dict for {key c} [$self SubsOf $jid] {
            if {[dict get $c lk] eq ""} continue
            foreach e [$self Lk session tick [dict get $c lk] $now] {
                if {![dict exists [$self SubsOf $jid] $key]} break
                $self SubLk $jid $key $e
            }
            if {![dict exists [$self SubsOf $jid] $key]} continue
            $self SubRetryHeld $jid $key
            if {[dict exists [$self SubsOf $jid] $key]} { $self SubFlush $jid $key }
        }
        $self SubsSync $jid
    }

    # A connection lost or refused: its native parts closed, dialled again
    # (a new token) after the next delay while the budget lasts.
    method SubLost {jid key why} {
        if {![dict exists [$self SubsOf $jid] $key]} return
        set why [Redact $why]
        $self SubShut $jid $key
        set c [dict get [$self SubsOf $jid] $key]
        set now [tacky::clock milliseconds]
        set lost [dict get $c lost_at]
        if {$lost eq ""} { set lost $now; $self SubSet $jid $key lost_at $now }
        set tries [dict get $c tries]
        set delays [V RESUME_DELAYS_MS]
        set delay [lindex $delays [expr {min($tries, [llength $delays] - 1)}]]
        if {$now - $lost + $delay > [V RESUME_BUDGET_MS]} {
            jlog warn "[$self LogTag]: $jid: the SFU at $key given up ($why)"
            $self SubSet $jid $key state given_up
            $client emit groupcall <Warning> -jid $jid -kind [$self Kind $jid] -code sfu-unreachable \
                -reason "a member's server could not be reached; their sound and picture are missing"
            return
        }
        jlog inform "[$self LogTag]: $jid: the SFU at $key lost ($why); again in $delay ms"
        $self SubSet $jid $key tries [expr {$tries + 1}]
        $self SubSet $jid $key state waiting
        set n [incr Seq]
        $self SubSet $jid $key n $n
        $self SubSet $jid $key timer [tacky::clock after $delay [mymethod SubAgain $jid $key $n]]
    }

    method SubAgain {jid key n} {
        if {![$self SubCurrent $jid $key $n]} return
        $self SubSet $jid $key timer ""
        $self SubSet $jid $key state token
        $self SubToken $jid [$self SubGet $jid $key focus] [mymethod SubOnToken $jid $key $n]
    }

    # Its socket, session and pc closed (the entry stays), and what it
    # carried out of the merged view: its members' tracks there (their
    # mutes, screens and sound gates as the other SFUs have them; QUIET,
    # the whole session going, leaves that to Teardown), its speakers.
    method SubShut {jid key {quiet 0}} {
        set c [dict get [$self SubsOf $jid] $key]
        if {[dict get $c timer] ne ""} { tacky::clock after cancel [dict get $c timer] }
        if {[dict get $c ws] ne ""} { catch {[dict get $c ws] close} }
        if {[dict get $c pc] ne ""} { catch {$self Media closePeer [dict get $c pc]} }
        if {[dict get $c lk] ne ""} { catch {$self Lk session free [dict get $c lk]} }
        foreach k {timer ws pc lk sub_sdp pc_state} { $self SubSet $jid $key $k "" }
        $self SubSet $jid $key identities {}
        $self SubSet $jid $key held {}
        $self SubSet $jid $key speakers {}
        set gone [dict keys [dict getdef [$self SG $jid ptracks] $key {}]]
        if {[dict exists $Sess $jid ptracks $key]} { dict unset Sess $jid ptracks $key }
        if {$quiet} return
        foreach identity $gone {
            if {![dict exists $Sess $jid]} return
            if {[$self IdentityAt $jid $identity]} {
                $self MemberUpdate $jid $identity
            } else {
                $self MemberGone $jid $identity
            }
        }
        if {[llength [dict getdef $c speakers {}]]} { $self LevelsSoon $jid }
        $self Touch $jid
    }

    method SubClose {jid key {quiet 0}} {
        if {![dict exists [$self SubsOf $jid] $key]} return
        if {[$self SubGet $jid $key lk] ne ""} {
            catch {$self Lk session leave [$self SubGet $jid $key lk]}
            catch {$self SubFlush $jid $key}
        }
        $self SubShut $jid $key $quiet
        dict unset Sess $jid subs $key
        jlog inform "[$self LogTag]: $jid: no member publishes on $key any more: left it"
    }

    method SubsClose {jid {quiet 0}} {
        foreach key [dict keys [$self SubsOf $jid]] { $self SubClose $jid $key $quiet }
    }

    # groupcall set_video: our camera on or off.
    method SetVideo {args} {
        array set opts {-jid "" -on 1}
        array set opts $args
        set jid [Bare $opts(-jid)]
        set on [expr {$opts(-on) ? 1 : 0}]
        if {![dict exists $Sess $jid]} { $self AskedVideo $jid $on; return }
        set pc [$self Pc $jid pub]
        if {[dict get $Sess $jid adding] ne ""} {
            # The camera being added (AddCamera): what it comes up as.
            dict set Sess $jid adding $on
            if {[Native] && $pc ne ""} {
                $self MediaCatch $jid setVideoEnabled $pc -on $on
                if {!$on} { $self ViewEnded $jid }
            }
            return
        }
        if {$on && ![dict get $Sess $jid video] && $pc ne ""} {
            $self AddCamera $jid $pc
            return
        }
        set was [dict get $Sess $jid camera]
        dict set Sess $jid camera $on
        if {!$on && [dict getdef [dict get $Sess $jid screen] on 0]
                && [dict getdef [dict get $Sess $jid screen] native 0]} {
            # The native backends' one video sender is the screen's: our
            # video off ends the share, its capture with it.
            $self SetScreenShare -jid $jid -enabled 0
            return
        }
        if {$pc ne ""} {
            # The camera chosen meanwhile, if another is; a backend of this
            # process opens it with the picture.
            if {$on && !$was && [Native] && ![$self ScreenInstead $jid]
                    && [$self CameraId] ne [dict getdef [dict get $Sess $jid] camera_id ""]} {
                $self MediaCatch $jid setVideoDevice $pc -id [$self CameraFor $jid]
            }
            $self MediaCatch $jid setVideoEnabled $pc -on $on
        }
        # A backend of this process let the camera go, and our self-view.
        if {!$on && [Native]} { $self ViewEnded $jid }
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

    # Whether our screen is shared in the camera's place, on the one video
    # sender of a backend of this process.
    method ScreenInstead {jid} {
        set sh [dict get $Sess $jid screen]
        expr {[dict getdef $sh on 0] && [dict getdef $sh native 0]}
    }

    # Our camera's self-view over (<State>'s preview empty).
    method ViewEnded {jid} {
        dict set Sess $jid preview {}
        $self Touch $jid
    }

    # No camera opened on a backend of this process, with the call or our
    # video turned on: nothing is sent, so our camera is off and said to be,
    # with a <Warning>; the call goes on and the next camera on tries again.
    method CameraLost {jid reason} {
        if {![dict get $Sess $jid video] || ![dict get $Sess $jid camera]} return
        set w "camera: $reason"
        dict set Sess $jid warning $w
        $client emit groupcall <Warning> -jid $jid -reason $w -kind [$self Kind $jid]
        if {[dict exists $Sess $jid]} { $self SetVideo -jid $jid -on 0 }
    }

    # Whether a track we add to a pc that is up renegotiates it (webrtc,
    # the page). The host app's renegotiation, where it has one, is its
    # own offers alone (media_host.tcl's header): no.
    method AddsTracks {} {
        if {[catch {::tacky::media capability renegotiate} can] || !$can} { return 0 }
        expr {[::tacky::media backend] ne "host"}
    }

    # Whether a backend in this process sends the screen on a track of its
    # own beside the camera's (`screenTrack`, tacky-media ABI 1.10).
    method ScreenBeside {} {
        expr {![catch {::tacky::media capability screenTrack} can] && $can}
    }


    # The camera on in a call joined without video: a sendonly video
    # track on the publisher, our camera on it, its frames through the
    # call's E2EE, and the publisher's new offer. Only on a backend that
    # renegotiates a pc that is up (webrtc, the page: it adds the camera
    # on <MediaAddVideo>); another warns and stays without. The track is
    # announced to the SFU, and the state's video and camera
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
            $client emit groupcall <Warning> -jid $jid -reason [dict get $Sess $jid warning] -kind [$self Kind $jid]
            $self Touch $jid
            return
        }
        if {![$self AddsTracks]} {
            dict set Sess $jid warning "this device's media cannot add the camera to a call under way"
            $client emit groupcall <Warning> -jid $jid -reason [dict get $Sess $jid warning] \
                -kind [$self Kind $jid]
            $self Touch $jid
            return
        }
        if {[set held [$self Withheld $jid]] ne ""} {
            dict set Sess $jid warning "the camera could not be added to the call: $held"
            $client emit groupcall <Warning> -jid $jid -reason [dict get $Sess $jid warning] \
                -kind [$self Kind $jid]
            $self Touch $jid
            return
        }
        set layers [$self CameraLayers]
        if {![$self MediaCatch $jid addTrack $pc video -kind video -direction sendonly \
                {*}[expr {$layers > 1 ? [list -layers $layers] : {}}]]} return
        dict set Sess $jid adding 1
        $self MediaCatch $jid attachVideoSender $pc video -device-id [$self CameraFor $jid]
        if {![$self E2ee bind $jid $pc video -direction send]} {
            # Not encrypted, not sent: the camera alone stays off.
            dict set Sess $jid adding ""
            dict set Sess $jid camera 0
            $self TrackRefused $jid $pc video camera
            return
        }
        # An offer asked before the camera was there may be still to come:
        # it says nothing of the camera (CameraOffered).
        if {[dict get $Sess $jid pub_busy] && [$self OffersOurs]} { dict set Sess $jid pub_stale 1 }
        $self PubOffer $jid
    }

    # The publisher's offer SDP while a camera is being added: with a
    # video line that sends and is not the screen's, the camera is in
    # (the track announced to the SFU ahead of this offer, muted when
    # set_video turned it off meanwhile); without, the backend did not
    # add it. The screen's lines are those THIS offer names (msid track
    # `screen`), not what is shared by now: a screen shared after the
    # camera's offer was asked is not in it, and counting it took the
    # camera's own line for the screen's (the camera said failed while it
    # went on capturing). SCREENFIRST: the offer is the first to carry
    # our screen, so it may be the screen's own, made before the camera
    # was there (the page makes its offers itself).
    method CameraOffered {jid sdp {screenfirst 0}} {
        set want [dict get $Sess $jid adding]
        if {$want eq ""} return
        if {[SdpVideoSends $sdp] - [SdpVideoSends $sdp screen] <= 0} {
            # The offer asked before the camera was added: the camera's is
            # queued behind it (PubOffer).
            if {$screenfirst || [dict getdef [dict get $Sess $jid] pub_stale 0]} return
            $self CameraFailed $jid ""
            return
        }
        dict set Sess $jid adding ""
        dict set Sess $jid video 1
        dict set Sess $jid camera $want
        if {!$want} { $self MediaCatch $jid setVideoEnabled [$self Pc $jid pub] -on 0 }
        $self Announce $jid video
        $self Touch $jid
    }

    # The camera not added: off in the state, and what the backend did
    # add let go (TrackRelease), so no camera captures behind a state
    # that says off and the next set_video adds it afresh; the line a
    # backend in this process had made leaves with the next offer.
    method CameraFailed {jid reason} {
        dict set Sess $jid adding ""
        dict set Sess $jid camera 0
        if {[$self TrackRelease $jid [$self Pc $jid pub] video] && [$self OffersOurs]
                && [dict get $Sess $jid state] eq "joined"} {
            $self PubOffer $jid
        }
        set w "the camera could not be added to the call"
        if {$reason ne ""} { append w ": $reason" }
        dict set Sess $jid warning $w
        $client emit groupcall <Warning> -jid $jid -reason $w -kind [$self Kind $jid]
        $self Touch $jid
    }

    # How many of an SDP's m=video lines send: not rejected (jinglesdp
    # live_media: Firefox's bundled ones have port zero), not inactive or
    # recvonly; with TRACK only those whose a=msid names that track id.
    proc SdpVideoSends {sdp {track ""}} {
        set n 0
        foreach m [::jinglesdp::live_media $sdp] {
            set attrs [dict get $m attrs]
            if {[dict get $m media] ne "video" || [::jinglesdp::mm_has $attrs inactive]
                    || [::jinglesdp::mm_has $attrs recvonly]} continue
            if {$track ne ""} {
                set ids [lmap msid [::jinglesdp::mm_get_all $attrs msid] { lindex [split $msid] 1 }]
                if {$track ni $ids} continue
            }
            incr n
        }
        return $n
    }

    # groupcall set_mute: our microphone off or on. The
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
        set on [expr {$opts(-enabled) ? 1 : 0}]
        if {![dict exists $Sess $jid]} { $self AskedMute $jid $on; return }
        if {[dict get $Sess $jid muted] == $on} return
        # The type may refuse (MuteHook raises) and hears of it (MuteChanged).
        $self MuteHook $jid $on
        dict set Sess $jid muted $on
        set pc [$self Pc $jid pub]
        if {$pc ne ""} { $self MicGain $jid $pc [expr {!$on}] }
        set sid [dict getdef [dict get $Sess $jid published] audio ""]
        if {$sid ne "" && [dict get $Sess $jid lk] ne ""} {
            catch {$self Lk session mute [dict get $Sess $jid lk] $sid $on}
            $self Flush $jid
        }
        $self MuteChanged $jid $on
        $self Touch $jid
        return
    }

    # Deafened (a voice channel's): nobody's sound reaches
    # us. Every member's audio track is unsubscribed at the SFU (no
    # bandwidth spent on it; LiveKit's UpdateSubscription), and subscribed
    # again, for the members still in, when it is turned off; a member's
    # audio that comes while deafened is unsubscribed as it comes
    # (OnParticipants). The microphone is SetMute's.
    method SetDeafen {args} {
        array set opts {-jid "" -enabled 1}
        array set opts $args
        set jid [Bare $opts(-jid)]
        if {![dict exists $Sess $jid]} return
        set on [expr {$opts(-enabled) ? 1 : 0}]
        if {[dict getdef [dict get $Sess $jid] deaf 0] == $on} return
        dict set Sess $jid deaf $on
        # Every member's sound, at whichever of the call's SFUs it is.
        set off [dict getdef [dict get $Sess $jid] listen_off {}]
        dict for {identity sids} [dict getdef [dict get $Sess $jid] audio_sids {}] {
            # Whose sound is off for us (SetListen) stays off either way.
            if {![llength $sids] || $identity in $off} continue
            if {!$on && (![$self IdentityLive $jid $identity]
                    || [dict exists [dict get $Sess $jid unsubscribed] $identity])} continue
            if {!$on} { set sids [$self Gated $jid $identity $sids] }
            if {![llength $sids]} continue
            $self SubscribeSids $jid $sids [expr {!$on}]
        }
        $self FlushAll $jid
        $self Touch $jid
        return
    }

    # IDENTITY's sound kept off: we are deafened, or it is off for us.
    method SoundOff {jid identity} {
        set s [dict get $Sess $jid]
        expr {[dict getdef $s deaf 0] || $identity in [dict getdef $s listen_off {}]}
    }

    # One member's sound off for us alone (a voice
    # channel's "mute for me"): nobody is told, nothing goes on the XMPP
    # wire. Their audio tracks (their microphone and their screen's sound)
    # are unsubscribed at the SFU as deafening does, and those that come
    # later as they come (OnParticipants); a resubscription (Resubscribe),
    # an undeafening (SetDeafen) and a watch of their screen (WatchStream)
    # leave them off. On again, they are subscribed unless we are deafened,
    # they are no live member, or it is an unwatched screen's (Gated). The
    # set (session key listen_off, identities) outlives a full rejoin and
    # ends with the call. IDENTITY is the member's identity at the SFU.
    method SetListen {jid identity on} {
        set off [dict getdef [dict get $Sess $jid] listen_off {}]
        set was [expr {$identity ni $off}]
        if {$was == $on} return
        if {$on} {
            set off [lsearch -all -inline -exact -not $off $identity]
        } else {
            lappend off $identity
        }
        dict set Sess $jid listen_off $off
        # Their sound at whichever of the call's SFUs it is.
        set sids [dict getdef [dict getdef [dict get $Sess $jid] audio_sids {}] $identity {}]
        if {[llength $sids]} {
            if {!$on} {
                $self SubscribeSids $jid $sids 0
                $self FlushAll $jid
            } elseif {![dict getdef [dict get $Sess $jid] deaf 0] && [$self IdentityLive $jid $identity]
                    && ![dict exists [dict get $Sess $jid unsubscribed] $identity]} {
                set sids [$self Gated $jid $identity $sids]
                if {[llength $sids]} {
                    $self SubscribeSids $jid $sids 1
                    $self FlushAll $jid
                }
            }
        }
        $self Touch $jid
        return
    }

    method Deafened {jid} {
        set jid [Bare $jid]
        expr {[dict exists $Sess $jid] && [dict getdef [dict get $Sess $jid] deaf 0]}
    }

    # The publisher's capture gain: the host's volume, or zero.
    method MicGain {jid pc on} {
        if {[catch {::tacky::media capability audioVolume} can] || !$can} return
        set v 0.0
        if {$on && [catch {[$client cget -owner] audio get_volume -kind capture} v]} { set v 1.0 }
        $self MediaCatch $jid setAudioVolume $pc -kind capture -volume $v
    }

    # audio set_volume (groupcall.tcl ApplyVolume): every publisher up gets
    # the new gain. One muted stays so, and gets it at the unmute; one not
    # made yet reads it when it is (MicOpts).
    method ApplyGain {} {
        foreach jid [dict keys $Sess] {
            if {![dict exists $Sess $jid] || [dict get $Sess $jid muted]} continue
            set pc [$self Pc $jid pub]
            if {$pc ne ""} { $self MicGain $jid $pc 1 }
        }
    }

    # groupcall set_screen_share: our screen shared as one more video track
    # on the publisher, announced to the SFU with LiveKit's TrackSource
    # SCREEN_SHARE (the others' clients lay it out as a screen), its frames
    # through the call's E2EE as the camera's; off takes it down. The
    # pixels are the media backend's: the page's getDisplayMedia
    # (<MediaAddScreen>, <MediaRemoveScreen>), or on webrtc the screen
    # device (`screenCapture`: the desktop portal) on a track of its own
    # beside the camera's (`screenTrack`, since 1.5.0: addTrack -source
    # screen, removeTrack and the publisher's next offer), so with the
    # camera on or off, either turned on or off without the other. A
    # backend in this process without that track has one video sender:
    # there only in a call whose camera was never on, and off is the track
    # muted at the SFU and the screen let go (that pc keeps its tracks).
    # The host app's pcs take no track of ours mid-call: refused.
    # -audio 1 is the page's screen with its sound
    # (getDisplayMedia's audio track: a tab's or the system's): one more
    # send-only audio line on the publisher (<MediaAddScreen> -audio 1, the
    # page's msid track id `screen_audio`), announced with TrackSource
    # SCREEN_SHARE_AUDIO, so the others hear it while they watch; a native
    # backend's screen has no sound and takes no -audio.
    method SetScreenShare {args} {
        array set opts {-jid "" -enabled 1 -parent_window "" -audio 0}
        array set opts $args
        set jid [Bare $opts(-jid)]
        set on [expr {$opts(-enabled) ? 1 : 0}]
        # A share is ended whatever the SFU's connection does meanwhile
        # (state resuming): the pc may well be sending still.
        if {![dict exists $Sess $jid] || ($on && [dict get $Sess $jid state] ne "joined")} {
            error "set_screen_share: not in a call in $jid"
        }
        set sh [dict get $Sess $jid screen]
        if {[dict getdef $sh on 0] == $on} return
        set pc [$self Pc $jid pub]
        set lk [dict get $Sess $jid lk]
        set native [expr {[::tacky::media backend] in {webrtc datachannel}}]
        # The screen on a track of its own beside the camera's (since
        # 1.5.0, issue #101): a backend in this process that declares
        # `screenTrack` shares as the page does, a track added and taken
        # off, whatever the camera does. Without it (`native` in the
        # state) the one video sender is the screen's.
        set own [expr {$native && [$self ScreenBeside]}]
        if {$on} {
            if {![$self AddsTracks]} {
                error "set_screen_share: this device's media cannot add a screen to a call under way"
            }
            if {[set held [$self Withheld $jid]] ne ""} { error "set_screen_share: $held" }
            if {$native} {
                if {[catch {::tacky::media capability screenCapture} cap] || !$cap} {
                    error "set_screen_share: this media backend captures no screen"
                }
                if {!$own && [dict get $Sess $jid video]} {
                    error "set_screen_share: this device's media sends one video per call, the camera's"
                }
                # The window the picker comes up over (calls set_video's -parent_window).
                if {[catch {::tacky::media setScreenParent $pc -window $opts(-parent_window)} err]} {
                    jlog debug "livekit: the screen picker's parent window not set: $err"
                }
            }
            set sound 0
            if {$native && !$own && [dict getdef $sh track 0]} {
                # The screen's track is still there from before: the
                # screen again on its sender, unmuted.
                $self MediaCatch $jid setVideoDevice $pc -id screen
                $self MediaCatch $jid setVideoEnabled $pc -on 1
                set tsid [dict getdef [dict get $Sess $jid published] screen ""]
                if {$tsid ne ""} {
                    catch {$self Lk session mute $lk $tsid 0}
                } else {
                    # Taken down, refused or never published: announced (an
                    # announcement still unanswered stands).
                    catch {$self Lk session add_track $lk -cid screen -name screen -kind video \
                        -source screen_share -muted 0}
                }
            } else {
                set sound [expr {!$native && $opts(-audio) ? 1 : 0}]
                set more [expr {$sound ? {-audio 1} : {}}]
                if {$own} { lappend more -source screen }
                if {![$self MediaCatch $jid addTrack $pc screen -kind video -direction sendonly {*}$more]} {
                    error "set_screen_share: the screen could not be added"
                }
                if {$own} {
                    # Shared from here on: a capture that does not start
                    # says so at once (deviceLost: ScreenEnded takes the
                    # track off again), and its preview is the screen's
                    # (OnVideoChannel), not the camera's.
                    dict set Sess $jid screen [dict create on 1 track 1 native 0 own 1 audio 0]
                }
                $self MediaCatch $jid attachVideoSender $pc screen -device-id screen
                if {$own && ![dict getdef [dict get $Sess $jid screen] on 0]} return
                if {![$self E2ee bind $jid $pc screen -direction send]} {
                    # Not encrypted, not sent (its sound with it): the
                    # share alone does not start, the call goes on.
                    $self TrackRefused $jid $pc screen screen
                    dict set Sess $jid screen {}
                    $client emit groupcall <ScreenShare> -jid $jid -nick [$self MeNick $jid] \
                        -peer [jid bare [$client cget -jid]] -sid [$self SelfId $jid] -enabled 0 -self 1 \
                        -kind [$self Kind $jid]
                    return
                }
                dict unset Sess $jid published screen
                if {[catch {$self Lk session add_track $lk -cid screen -name screen -kind video \
                        -source screen_share -muted 0} err]} {
                    # Not announced, so not shared: the track and its
                    # capture go again, the call goes on.
                    $self TrackRelease $jid $pc screen
                    dict set Sess $jid screen {}
                    dict set Sess $jid screen_preview {}
                    error "set_screen_share: the screen could not be announced: $err"
                }
                if {$sound} {
                    if {![$self E2ee bind $jid $pc screen_audio -direction send]} {
                        # The picture is shared, its sound never announced.
                        $self TrackRefused $jid $pc screen_audio screen_audio
                        set sound 0
                    } else {
                        dict unset Sess $jid published screen_audio
                        $self Lk session add_track $lk -cid screen_audio -name screen_audio -kind audio \
                            -source screen_share_audio -muted 0
                    }
                }
                $self PubOffer $jid
            }
            dict set Sess $jid screen [dict create on 1 track 1 native [expr {$native && !$own}] own $own audio $sound]
        } else {
            foreach cid {screen screen_audio} {
                set tsid [dict getdef [dict get $Sess $jid published] $cid ""]
                if {$tsid ne ""} { catch {$self Lk session mute $lk $tsid 1} }
                # One that waits for our permission is not published by it.
                catch {$self Lk session drop_track $lk $cid}
            }
            if {[dict getdef $sh own 0]} {
                # The screen's own track off the pc, its capture let go;
                # the camera's sender is not touched. The line leaves with
                # the publisher's next offer.
                $self MediaCatch $jid removeTrack $pc screen
                catch {$self E2ee unbind $jid $pc screen}
                dict unset Sess $jid published screen
                dict set Sess $jid screen {}
                dict set Sess $jid screen_preview {}
                if {[dict get $Sess $jid state] eq "joined"} {
                    $self PubOffer $jid
                } elseif {[dict get $Sess $jid state] eq "resuming"} {
                    # No offer reaches an SFU whose socket is down: it
                    # goes once the session is resumed (Reconnected).
                    dict set Sess $jid pub_next 1
                }
            } elseif {$native} {
                # The sender stays (the pc keeps its tracks): muted, and the
                # screen let go for the camera's device, which stays off.
                $self MediaCatch $jid setVideoEnabled $pc -on 0
                $self MediaCatch $jid setVideoDevice $pc -id [$self CameraFor $jid]
                dict set Sess $jid screen [dict create on 0 track 1 native 1]
                $self ViewEnded $jid
            } else {
                # The page takes the screen's sound line off with its picture's.
                $self MediaCatch $jid removeTrack $pc screen
                catch {$self E2ee unbind $jid $pc screen}
                dict unset Sess $jid published screen
                if {[dict getdef $sh audio 0]} {
                    catch {$self E2ee unbind $jid $pc screen_audio}
                    dict unset Sess $jid published screen_audio
                }
                dict set Sess $jid screen {}
            }
        }
        $self Flush $jid
        set me [$self MeNick $jid]
        $client emit groupcall <ScreenShare> -jid $jid -nick $me -peer [jid bare [$client cget -jid]] \
            -sid [$self SelfId $jid] -enabled $on -self 1 -kind [$self Kind $jid]
        $self Touch $jid
        return
    }

    # The SFU's speakers (SpeakersChanged: the participants whose level
    # changed, theirs per mille and whether they speak), kept per LiveKit
    # sid and said as groupcall <AudioLevels> at most once in LEVEL_MS:
    # ours (our sid at the SFU) and every live member's who speaks; one
    # left out is silent. CONN: the connection whose SFU said it ("" the
    # call's own; another member's SFU tells of those publishing there),
    # kept per connection, a member's level the highest any SFU gives.
    method OnSpeakers {jid list {conn ""}} {
        if {$conn ne "" && ![dict exists [$self SubsOf $jid] $conn]} return
        set path [expr {$conn eq "" ? {speakers} : [list subs $conn speakers]}]
        foreach sp $list {
            set sid [dict getdef $sp sid ""]
            if {$sid eq ""} continue
            set level [expr {[dict getdef $sp active 0] ? [dict getdef $sp level 0] / 1000.0 : 0.0}]
            if {$level <= 0} {
                if {[dict exists $Sess $jid {*}$path]} { dict unset Sess $jid {*}$path $sid }
            } else {
                dict set Sess $jid {*}$path $sid [expr {$level > 1 ? 1.0 : $level}]
            }
        }
        $self LevelsSoon $jid
    }

    # <AudioLevels> within LEVEL_MS.
    method LevelsSoon {jid} {
        if {[dict get $Sess $jid level_timer] eq ""} {
            dict set Sess $jid level_timer [tacky::clock after [V LEVEL_MS] [mymethod SayLevels $jid [dict get $Sess $jid gen_n]]]
        }
    }

    method SayLevels {jid n} {
        if {![$self Current $jid $n]} return
        dict set Sess $jid level_timer ""
        set s [dict get $Sess $jid]
        set own [format %.2f [dict getdef [dict get $s speakers] [dict get $s sid] 0]]
        # Each member's level at whichever SFU it publishes on.
        set byId {}
        foreach conn [concat [list ""] [dict keys [$self SubsOf $jid]]] {
            set sp [expr {$conn eq "" ? [dict get $s speakers]
                : [dict getdef [dict get $s subs $conn] speakers {}]}]
            set ids [$self ConnIdentities $jid $conn]
            dict for {psid level} $sp {
                set identity [dict getdef $ids $psid ""]
                if {$identity eq "" || $identity eq [dict getdef $s self_identity ""]} continue
                if {$level > [dict getdef $byId $identity 0]} { dict set byId $identity $level }
            }
        }
        set levels {}
        set seen {}
        dict for {identity level} $byId {
            foreach {k m} [$self Live $jid] {
                if {[IdentityOf $m] ne $identity || [dict get $m user] in $seen} continue
                lappend seen [dict get $m user]
                lappend levels [dict create nick [dict get $m user] \
                    jid [$self PeerJid $jid $m] level [format %.2f $level]]
            }
        }
        set said [list $own $levels]
        if {[dict get $s level_sent] eq $said} return
        dict set Sess $jid level_sent $said
        $client emit groupcall <AudioLevels> -jid $jid -kind [$self Kind $jid] -self $own -levels $levels
    }

    method InCall {args} {
        array set opts {-jid ""}
        array set opts $args
        if {$opts(-jid) eq "" || [catch {Bare $opts(-jid)} jid]} { return 0 }
        dict exists $Sess $jid
    }

    # How many calls we are in or join (groupcall live_count).
    method LiveCount {} { llength [lsort -unique [concat [dict keys $Sess] [$self AskedKeys]]] }

    method Status {args} {
        array set opts {-jid ""}
        array set opts $args
        set jid [Bare $opts(-jid)]
        set count [expr {[llength [$self Live $jid]] / 2}]
        dict create active [expr {$count > 0}] \
            joined [expr {[dict exists $Sess $jid] && [dict get $Sess $jid state] eq "joined"}] \
            count $count mode sfu kind [$self Kind $jid]
    }

    method Participants {args} {
        array set opts {-jid ""}
        array set opts $args
        set jid [Bare $opts(-jid)]
        set own [$self SelfKey $jid]
        set out {}
        foreach {k m} [$self Live $jid] {
            if {$k eq $own} continue
            set in [expr {[dict exists $Sess $jid] && [dict exists [dict get $Sess $jid peers] $k]}]
            lappend out [dict create nick [dict get $m user] \
                jid [$self PeerJid $jid $m] sid [IdentityOf $m] \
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
                mode sfu preview {} kind [$self Kind $jid] focus [$self FocusView $jid]]
        }
        return $out
    }

    method Get {args} {
        array set opts {-jid "" -chat ""}
        array set opts $args
        if {$opts(-jid) ne ""} {
            set jids [list [Bare $opts(-jid)]]
        } else {
            set jids [lsort -unique [concat [dict keys $Sess] [$self GetKeys] [dict keys $Sent]]]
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
        set own [$self SelfKey $jid]
        set live [$self Live $jid]
        set count [expr {[llength $live] / 2}]
        set in [dict exists $Sess $jid]
        if {!$in && !$count} { return "" }
        set people {}
        foreach {k m} $live {
            if {$k eq $own} continue
            set identity [IdentityOf $m]
            set leg expected
            set enc 0
            set stream ""
            set screen ""
            set watching 0
            set mute {audio_muted 0 video_muted 0}
            set has_video [expr {[dict get $m intent] eq "video"}]
            if {$in} {
                set s [dict get $Sess $jid]
                if {!$has_video} { set has_video [$self HasCamera $jid $identity] }
                if {[dict exists [dict get $s peers] $k]} { set leg connecting }
                if {[$self IdentityAt $jid $identity]} { set leg active }
                set enc [dict exists [dict get $s got_keys] $identity]
                set stream [dict getdef [dict get $s streams] $identity ""]
                set screen [dict getdef [dict get $s screens] $identity ""]
                set mute [dict getdef [dict get $s mutes] $identity $mute]
                set watching [dict exists [dict getdef $s watch {}] $identity]
            }
            # A screen watched by choice (SCREEN_OPT_IN) says so.
            set watch [expr {[V SCREEN_OPT_IN] ? [list watching $watching] : {}}]
            lappend people [dict create nick [dict get $m user] \
                jid [$self PeerJid $jid $m] joined 1 \
                video $has_video leg $leg reason "" warning "" \
                stream $stream screen $screen {*}$watch encrypted $enc {*}$mute {*}[dict getdef $m extra {}] \
                {*}[expr {[dict exists [dict getdef $m extra {}] occupant_id] ? {} : [list occupant_id $k]}]]
        }
        set phase idle
        set video 0
        set camera 0
        set muted 0
        set since 0
        set warning ""
        set preview {}
        set spreview {}
        set declined {}
        set sharing 0
        if {$in} {
            set s [dict get $Sess $jid]
            set sharing [dict getdef [dict get $s screen] on 0]
            set phase [expr {[dict get $s state] eq "joined" && [dict getdef $s media told ""] ne "media-down" ? "live" : "joining"}]
            set video [dict get $s video]
            set camera [dict get $s camera]
            set muted [dict get $s muted]
            set since [dict get $s since]
            set warning [dict get $s warning]
            set preview [dict get $s preview]
            set spreview [dict getdef $s screen_preview {}]
        }
        # The type's own fields: MatrixRTC's declined, a voice channel's
        # voice and e2ee, a participant's row extras (StateExtra).
        $self StateExtra $jid [dict create jid $jid chat [$self ChatOf $jid] hosted 0 phase $phase reason "" \
            warning $warning since $since video $video camera $camera muted $muted preview $preview \
            count $count participants $people kind [$self Kind $jid] focus [$self FocusView $jid] \
            declined $declined screen $sharing \
            {*}[expr {[dict size $spreview] ? [list screen_preview $spreview] : {}}]]
    }

    method Touch {jid} {
        if {[dict exists $Dirty $jid]} return
        dict set Dirty $jid [tacky::clock after idle [mymethod FlushState $jid]]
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
