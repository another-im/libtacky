if 0 {
    tacky_calls_overview - what a host asks of the calls: what they run on,
    which there are, how one runs, and which there were.
}

tacky::type tacky_calls_overview {
    option -client -readonly yes
    option -calls -readonly yes

    variable client
    variable calls
    variable record

    constructor {args} {
        $self configurelist $args
        set client $options(-client)
        set calls $options(-calls)
        set record $calls.record
    }

    destructor { cancel_instance_timers $selfns }

    # The calls not over yet, ringing ones included: what tacky_type's
    # PromoteClients waits for before it rebuilds a call-tier client full,
    # since the rebuild ends the session every one of them runs on. Cleanup
    # drops a call in the frame that ends it, so every one held counts.
    method live_count {} {
        return [$record count]
    }

    # What calls run on: the media backend open, the one the embedder asked
    # for, whether the open one is the fallback and why the primary would
    # not initialise (`media status`), and every backend in the build
    # (`media backends`). A frontend that shows "calls on the fallback"
    # reads it here.
    # screen: set_video -source screen works here (since 1.2.0).
    # screen_with_camera (since 1.5.0, issue #101): in a call on an SFU
    # (MatrixRTC, a MUX voice channel) the screen is shared while the
    # camera is on and either is turned without the other. The page does
    # (it captures both itself, and adds and removes its screen's track);
    # a backend in this process does when the screen has a track of its
    # own beside the camera's (`screenTrack`); the host app's media, which
    # takes no track of ours mid-call, and a backend with one video sender
    # do not. In a Muji call the same holds where the backend also does it on
    # a call's own pc (ShareOwnTrack), leg by leg, a participant who takes one
    # video seeing the screen in the camera's place. With -sid it is said of
    # that one-to-one call: the peer has to take two as well ("Two videos").
    method status {args} {
        array set opts {-sid ""}
        array set opts $args
        if {$opts(-sid) ne "" && ![$record has $opts(-sid)]} { error "status: no such call $opts(-sid)" }
        return [dict create media [::tacky::media status] \
            backends [::tacky::media backends] \
            screen [expr {[$calls can ownsPc] && [$calls can screenCapture]}] \
            screen_with_camera [if {$opts(-sid) eq ""} { $self ScreenWithCamera } else { $calls ScreenBeside $opts(-sid) }]]
    }

    method ScreenWithCamera {} {
        if {![$calls can takesTracks] || ![$calls can renegotiate]} { return 0 }
        if {![$calls can ownsPc]} { return 1 }
        expr {[$calls can screenCapture] && [$calls can screenTrack]}
    }

    # Every call in flight, one dict each, unordered. The only way to
    # learn a sid you did not see <Outgoing>/<Incoming> for, which is what
    # a client that restarted needs. Cleanup drops a session in the same
    # frame that ends it, so nothing terminal is ever in here. peer is
    # bare, as the events report it, even once proceed has latched a full
    # JID.
    method list {args} {
        set out {}
        dict for {sid call} [$record all] {
            if {[dict get $call initiator]} {
                set direction outgoing
            } else {
                set direction incoming
            }
            lappend out [dict create \
                sid          $sid \
                peer         [jid bare [dict get $call peer]] \
                direction    $direction \
                state        [dict get $call state] \
                peer_ringing [dict get $call peer_ringing] \
                group        [dict get $call group] \
                video_local  [dict get $call video_local] \
                video_remote [dict get $call video_remote] \
                held         [dict get $call held] \
                audio_muted  [dict get $call audio_muted] \
                video_muted  [dict get $call video_muted] \
                peer_held    [dict get $call peer_held] \
                peer_audio_muted [dict get $call peer_audio_muted] \
                peer_video_muted [dict get $call peer_video_muted] \
                encryption   [dict get $call encryption] \
                omemo_trust  [dict get $call omemo_trust] \
                gateway      [dict get $call gateway] \
                sas_committed [dict get $call sas_committed] \
                screen       [expr {[dict get $call screen] || [dict get $call share]}] \
                screen_with_camera [$calls ScreenBeside $sid] \
                {*}[$calls CategoryField $sid $call] \
                {*}[ShownFields $call] \
                {*}[$calls SasFields $call]]
        }
        return $out
    }

    # What <Active>, <VideoTrack> and <VideoPreview> told, for a host whose
    # screen is made anew in a call: CallRow.since, video_track and
    # video_preview, each only while there is one.
    proc ShownFields {call} {
        set out {}
        if {[dict get $call answered_ts] ne ""} { lappend out since [dict get $call answered_ts] }
        foreach {key up} {video_track vrecv video_preview vsend} {
            if {[dict get $call $up] && [dict get $call $key] ne ""} { lappend out $key [dict get $call $key] }
        }
        foreach key {screen_preview peer_screen} {
            if {[dict get $call $key] ne ""} { lappend out $key [dict get $call $key] }
        }
        set stream [lindex [dict get $call peer_screen_view] 1]
        if {[dict get $call peer_screen] ne "" && $stream ne ""} { lappend out peer_screen_track $stream }
        return $out
    }

    # history ?-limit N? ?-before TS?
    # Ended calls, newest first, as the message rows that log them (content
    # type `call`); -before pages back from a row's timestamp. What a call
    # history screen lists; the live ones are `list`.
    #
    # Rows the user removed from the list (`hide`) are left out, and the page
    # is topped up from further back so a hidden row does not shorten it.
    method history {args} {
        array set opts {-limit 50 -before ""}
        array set opts $args
        $calls tier history
        set hidden [$self HiddenCalls]
        if {[dict size $hidden] == 0} {
            return [$client message call_history -limit $opts(-limit) -before $opts(-before)]
        }
        set out {}
        set before $opts(-before)
        # Bounded: a long run of hidden rows ends the page short, not the loop never.
        for {set round 0} {$round < 10} {incr round} {
            set page [$client message call_history -limit $opts(-limit) -before $before]
            foreach row $page {
                if {![dict exists $hidden [HiddenKey $row]]} { lappend out $row }
            }
            if {[llength $out] >= $opts(-limit) || [llength $page] < $opts(-limit)} break
            set before [dict get [lindex $page end] timestamp]
        }
        return [lrange $out 0 [expr {$opts(-limit) - 1}]]
    }

    method hide {args} {
        set args [$client message RowArgs $args]
        set key "[jid norm [jid bare [dict get $args -chat]]]/[dict get $args -timestamp]"
        set keys [dict keys [$self HiddenCalls]]
        if {$key ni $keys} { lappend keys $key }
        if {[llength $keys] > $::tacky_calls::HiddenMax} {
            set keys [lrange $keys end-[expr {$::tacky_calls::HiddenMax - 1}] end]
        }
        $client setting set -key calls_hidden -value $keys
        return
    }

    # The hidden set as a dict (key -> 1), from the account's settings.
    method HiddenCalls {} {
        set out {}
        if {[catch {$client setting get -key calls_hidden} raw]} { return $out }
        foreach key $raw { dict set out $key 1 }
        return $out
    }

    proc HiddenKey {row} {
        return "[jid norm [jid bare [dict get $row chat_jid]]]/[dict get $row timestamp]"
    }

    # A call's audio levels now (tacky::media audioLevel of its pc), for
    # groupcall's speaking indicator: {local L remote L}, -1 unknown.
    method AudioLevel {sid} {
        if {![$record has $sid]} { return {local -1 remote -1} }
        set pc [$record get $sid pc]
        if {$pc eq -1} { return {local -1 remote -1} }
        $calls media $sid audioLevel
    }

    # stats -sid S (since 1.3.0): what the media engine knows of a call's
    # pc now, for a host's quality bars and statistics: CallStats. A local
    # reading, nothing on the wire. A field the backend does not measure is
    # left out rather than guessed: the native backends' tacky_media_stats
    # (webrtc fills them all; datachannel the candidate pair and state, no
    # RTP counter, level, loss, jitter or round trip), the host app's and
    # the page's only the audio levels they report (audio_level). A call
    # with no pc yet (ringing, proposed) answers its sid, backend and state.
    method stats {args} {
        array set opts {-sid ""}
        array set opts $args
        if {![$record has $opts(-sid)]} { error "stats: no such call $opts(-sid)" }
        set sid $opts(-sid)
        set call [$record get $sid]
        set out [dict create sid $sid backend [::tacky::media backend] state [dict get $call state]]
        set pc [dict get $call pc]
        if {$pc eq -1} { return $out }
        set st [$calls media $sid stats]
        # The binding's name -> ours, a count (-1 not kept) or a measure.
        foreach {from to kind} {
            connectionState      connection           text
            rtpPacketsSent       packets_sent         count
            rtpPacketsReceived   packets_received     count
            rtpBytesSent         bytes_sent           count
            rtpBytesReceived     bytes_received       count
            rtpPacketsLost       packets_lost         count
            rtpRemotePacketsLost remote_packets_lost  count
            audioLevelSent       audio_level_sent     level
            audioLevelReceived   audio_level_received level
            jitterMs             jitter_ms            measure
            rttMs                rtt_ms               measure
            videoFramesSent      video_frames_sent    count
            videoFramesReceived  video_frames_received count
            localAddress         local_address        text
            remoteAddress        remote_address       text
        } {
            if {![dict exists $st $from]} continue
            set v [dict get $st $from]
            switch -- $kind {
                text    { if {$v eq ""} continue }
                count   { if {![string is wide -strict $v] || $v < 0} continue }
                level   {
                    if {![string is double -strict $v] || $v < 0} continue
                    set v [expr {min(1.0, double($v))}]
                }
                measure {
                    if {![string is double -strict $v] || $v < 0} continue
                    set v [expr {double($v)}]
                }
            }
            dict set out $to $v
        }
        # The peer's video as decoded now, while there is any.
        if {[dict getdef $st videoWidthReceived 0] > 0 && [dict getdef $st videoHeightReceived 0] > 0} {
            dict set out video_width [dict get $st videoWidthReceived]
            dict set out video_height [dict get $st videoHeightReceived]
            dict set out video_fps [expr {double([dict getdef $st videoFpsReceived 0])}]
        }
        # The selected pair, from the candidates' SDP form: host, srflx,
        # prflx or relay, and the transport (udp, tcp).
        foreach side {local remote} {
            set c [dict getdef $st ${side}Candidate ""]
            if {[regexp {\mtyp\s+(host|srflx|prflx|relay)\M} $c -> type]} {
                dict set out ${side}_candidate_type $type
            }
            if {$side eq "local" && [regexp -nocase {^(?:a=)?candidate:\S+\s+\d+\s+(udp|tcp)\M} $c -> proto]} {
                dict set out transport [string tolower $proto]
            }
        }
        return $out
    }
}
# The facade's procs by their bare names.
namespace eval ::tacky_calls_overview { namespace path [list ::tacky_calls {*}[namespace path]] }
