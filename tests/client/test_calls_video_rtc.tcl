# A real video call, end to end, inside one process: two tacky_clients --
# juliet and romeo -- each on a mock conn, with this file playing both of
# their servers by carrying every stanza from one conn to the other. Nothing
# below the calls module is mocked: XEP-0353 and Jingle go through calls.tcl
# and jinglesdp.tcl on both ends, the media is the build's real native
# backend -- datachannel, where libdatachannel negotiates ICE and DTLS-SRTP
# over the loopback, rtc-ma puts Opus on the audio track and rtc-mv puts VP8
# from a synthetic camera (RTCMV_CAMERA=test) on the video track; or
# webrtc, libwebrtc doing all of that on its dummy audio module and its
# synthetic camera -- and the frames the far side decodes are served on the
# frame stream (a Unix socket under the cache dir's frames/) that its
# <VideoTrack> names. This is the call README.md 5.3 said was still to be
# placed.
#
# What is asserted about the frames is that each named stream is listening
# while the call is up and gone when it ends. Reading them back needs a Tcl
# reader for the stream, which rtc-mv 5dfa7c7 does not have (the ring reader
# of b150110 went with the rings); the frame count and geometry checks come
# back with it.
#
# Skipped, not failed, under the `nativeMedia` constraint (tests/client/helpers.tcl)
# on a build with no native backend.
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::media
package require tacky::media::native
package require tacky::omemoharness

# rtc-mv's synthetic camera. Read by rtcmv when a sender opens the default
# device, which is what calls.tcl asks for when no camera is preferred
# (helpers.tcl gives webrtc its own).
set ::env(RTCMV_CAMERA) test
# webrtc's synthetic screen (set_video -source screen), so the screen's path
# runs with no compositor; a test that wants the real portal clears it.
set ::env(TACKY_MEDIA_WEBRTC_FAKE_SCREEN) 1
# webrtc's null audio module records a 440 Hz tone instead of silence, so a
# call's audio levels and bytes have something to measure both ways (calls
# stats). Read when the engine starts, so set before any call.
set ::env(TACKY_MEDIA_WEBRTC_TONE_AUDIO) 440
# The engine whose log a failing run reports: the video engine's own.
set ::vc_logsrc [expr {[tacky_native_backend] eq "webrtc" ? "webrtc" : "rtcmv"}]
# The streams a video call names, both sides in this one process: four, or
# three where one camera feeds every sender in the process and one preview
# stream serves both sides (sharedCapture: webrtc declares it).
set ::vc_distinct [expr {[tacky_native_backend] eq "webrtc" ? 3 : 4}]


namespace eval ::test::vc {
    variable JBARE juliet@capulet.lit
    variable JFULL juliet@capulet.lit/balcony
    variable RBARE romeo@montague.lit
    variable RFULL romeo@montague.lit/garden
}

proc vc_env_of {args} { tacky_env {*}$args -mock conn -capture-emit 1 -backend-client {
    -host capulet.lit -port 5222
    -username juliet -password pass -resource balcony
    -owner ::tacky
} -bound-jid $::test::vc::JFULL -extra-setup {
    tacky_client c2 -host montague.lit -port 5222 \
        -username romeo -password pass -resource garden -owner ::tacky
    c2.conn configure -bound-jid $::test::vc::RFULL
    c2.conn fire_ready 0
    omemo_fake_server ::vc_pep
    set ::vc_log {}
    set ::vc_mvlog {}
    ::tacky::media::native::set-log-level $::vc_logsrc info {apply {{rc level msg} { lappend ::vc_mvlog "$level $msg" }}}
    # Both accounts finish coming up -- each fetches, then publishes, its
    # OMEMO device list and bundles -- before a call announces a device the
    # other side will look for. A peer whose list is not published yet has,
    # correctly, no keys to seal a fingerprint for.
    vc_settle
    set ::vc_log {}
} -extra-cleanup {::tacky::media::native::set-log-level $::vc_logsrc none; c2 destroy; ::vc_pep destroy} }
set vc_env [vc_env_of]

# -- The two servers -----------------------------------------------------

# Move what $src wrote to the other client. A stanza for the other user gets
# the `from` a server would stamp and is fed to $dst; one for $src's own
# server is answered here if it is the XEP-0215 fetch the calls module makes
# before it stands up a pc, and dropped otherwise (presence, disco, carbons:
# nothing a call needs).
proc vc_relay {src srcFull dst dstBare} {
    set written [$src.conn get_written]
    if {![llength $written]} return
    $src.conn clear
    foreach st $written {
        set to ""
        if {[dict exists $st attrs to]} { set to [dict get $st attrs to] }
        set serverBound [expr {$to eq "" || [string first @ $to] < 0}]
        # PEP, for both users: what each publishes at start-up (OMEMO device
        # list and bundle) is what the other fetches when a call announces a
        # device. The harness's fake service answers as the server would,
        # from the account's bare JID.
        if {[dict get $st tag] eq "iq" && [llength [xsearch $st pubsub]]} {
            set owner [expr {$serverBound ? [jid bare $srcFull] : [jid bare $to]}]
            set reply [::vc_pep Reply $st $owner]
            if {$reply ne ""} {
                lappend ::vc_log [list $src pep [xsearch $st pubsub * -get tag] [xsearch $st pubsub * -get @node]]
                $src.conn feed $reply
                continue
            }
        }
        if {$serverBound} {
            vc_answer_server $src $srcFull $st
            continue
        }
        if {[jid bare $to] ne $dstBare} continue
        dict set st attrs from $srcFull
        if {$::vc_nomux} { set st [vc_strip_mux $st] }
        if {$::vc_audio_only} { set st [vc_accept_audio_only $st] }
        if {$::vc_one_way && $src eq "c2"} { set st [vc_send_only $st] }
        if {$::vc_takes_video && $src eq "c"} { set st [vc_take_only $st] }
        set child ""
        if {[llength [dict get $st children]]} {
            set child [dict get [lindex [dict get $st children] 0] tag]
        }
        lappend ::vc_log [list $src [dict get $st tag] $child]
        if {[info exists ::vc_capture]} { lappend ::vc_capture [list $src $st] }
        $dst.conn feed $st
    }
}

# A peer that does not multiplex RTCP (interop #9 C36, Kaidan 0.16): with
# ::vc_nomux set, the relay takes every <rtcp-mux/> and XEP-0338 <group/>
# out of what crosses, so each side sees the other offer and answer with
# neither, as such a peer would.
set ::vc_nomux 0
set ::vc_audio_only 0
# Romeo's content-add as of a peer that sends its video and takes none.
set ::vc_one_way 0
proc vc_send_only {st} {
    if {[xsearch $st jingle -ns urn:xmpp:jingle:1 -get @action] ne "content-add"} { return $st }
    set jn [lindex [dict get $st children] 0]
    dict set jn children [lmap c [dict get $jn children] {
        if {[dict get $c tag] eq "content"} { dict set c attrs senders responder }
        set c
    }]
    dict set st children [list $jn]
    return $st
}
# Juliet's session-initiate as of a caller that takes video and sends none.
set ::vc_takes_video 0
proc vc_take_only {st} {
    if {[xsearch $st jingle -ns urn:xmpp:jingle:1 -get @action] ne "session-initiate"} { return $st }
    set jn [lindex [dict get $st children] 0]
    dict set jn children [lmap c [dict get $jn children] {
        if {[dict get $c tag] eq "content" && [xsearch $c description -get @media] eq "video"} {
            dict set c attrs senders responder
        }
        set c
    }]
    dict set st children [list $jn]
    return $st
}
set ::vc_rtcp 0
proc vc_strip_mux {node} {
    if {[dict get $node tag] eq "candidate"
            && [dict exists $node attrs component]
            && [dict get $node attrs component] == 2} { incr ::vc_rtcp }
    set kids {}
    foreach k [dict get $node children] {
        if {[dict get $k tag] eq "rtcp-mux"
                || ([dict get $k tag] eq "group"
                    && [dict get $k ns] eq "urn:xmpp:jingle:apps:grouping:0")} continue
        lappend kids [vc_strip_mux $k]
    }
    dict set node children $kids
    return $node
}

proc vc_answer_server {src srcFull st} {
    if {[dict get $st tag] ne "iq"} return
    if {![llength [dict get $st children]]} return
    set child [lindex [dict get $st children] 0]
    if {[dict get $child tag] ne "services"} return
    jid explode $srcFull e
    $src.conn feed [j iq -type result -from $e(domain) -to $srcFull \
        -id [dict get $st attrs id] {
        j services -ns urn:xmpp:extdisco:2
    }]
}

# One turn of the world: both servers deliver, then the event loop runs so
# libdatachannel's callbacks, queued from its threads, reach Tcl.
proc vc_pump {} {
    vc_relay c  $::test::vc::JFULL c2 $::test::vc::RBARE
    vc_relay c2 $::test::vc::RFULL c  $::test::vc::JBARE
    after 20 {set ::vc_tick 1}
    vwait ::vc_tick
}

# Pump until nothing has crossed either server for three turns running.
proc vc_settle {} {
    set quiet 0
    for {set i 0} {$i < 200 && $quiet < 3} {incr i} {
        set before [llength $::vc_log]
        vc_pump
        if {[llength $::vc_log] == $before} { incr quiet } else { set quiet 0 }
    }
}

# Pump until $cond holds; 1 if it did, 0 on timeout.
proc vc_wait {cond {timeout 20000}} {
    set deadline [expr {[clock milliseconds] + $timeout}]
    while {![uplevel 1 [list expr $cond]]} {
        if {[clock milliseconds] > $deadline} { return 0 }
        vc_pump
    }
    return 1
}

# The event loop alone until $cond holds, the servers delivering nothing: what
# both sides do before either hears of the other.
proc vc_wait_local {cond {timeout 10000}} {
    set deadline [expr {[clock milliseconds] + $timeout}]
    while {![uplevel 1 [list expr $cond]]} {
        if {[clock milliseconds] > $deadline} { return 0 }
        after 10 {set ::vc_tick 1}
        vwait ::vc_tick
    }
    return 1
}
# Whether $client wrote a Jingle $action not carried to the other yet.
proc vc_wrote {client action} {
    foreach st [$client.conn get_written] {
        if {[xsearch $st jingle -ns urn:xmpp:jingle:1 -get @action] eq $action} { return 1 }
    }
    return 0
}

# -- Events, per account -------------------------------------------------

# The calls events one account emitted, oldest first, -acc removed.
proc vc_events {acc} {
    set out {}
    foreach e $::_emitted {
        if {[lindex $e 0] ne "calls"} continue
        set args [lrange $e 2 end]
        if {![dict exists $args -acc] || [dict get $args -acc] ne $acc} continue
        lappend out [list [lindex $e 1] {*}[dict remove $args -acc]]
    }
    return $out
}

# The arguments of the last $name event $acc emitted, "" if none.
proc vc_event {acc name} {
    set found ""
    foreach e [vc_events $acc] {
        if {[lindex $e 0] eq $name} { set found [lrange $e 1 end] }
    }
    return $found
}

# One argument of an event, "" when the event or the argument is missing,
# so a run that never got there reports what it saw instead of erroring.
proc vc_get {acc name key} {
    return [vc_key [vc_event $acc $name] $key]
}

proc vc_key {ev key} {
    if {[dict exists $ev $key]} { return [dict get $ev $key] }
    return ""
}

proc vc_has {acc name} {
    return [expr {[vc_event $acc $name] ne ""}]
}

# What went where, for a failing run's -result.
proc vc_diag {} {
    set out {}
    foreach acc [list $::test::vc::JBARE $::test::vc::RBARE] {
        set names {}
        foreach e [vc_events $acc] {
            if {[lindex $e 0] in {<Failed> <Warning> <Ended> <Encryption>}} {
                lappend names $e
            } else {
                lappend names [lindex $e 0]
            }
        }
        lappend out "$acc: $names"
    }
    set media {}
    foreach e $::_emitted {
        if {[lindex $e 0] in {media error}} { lappend media $e }
    }
    lappend out "other: $media"
    set stanzas {}
    foreach l $::vc_log { lappend stanzas [join $l /] }
    lappend out "relayed: $stanzas"
    lappend out "$::vc_logsrc: [lrange $::vc_mvlog end-39 end]"
    return $out
}

# -- Streams ---------------------------------------------------------------

# What each named frame stream is on disk: `socket` while its producer is
# serving it, `gone` once the producer has been destroyed, or whatever
# `file type` says otherwise.
proc vc_streams {names} {
    set out {}
    foreach n $names {
        if {$n eq ""} {
            lappend out unnamed
        } elseif {![file exists $n]} {
            lappend out gone
        } elseif {[catch {file type $n} t]} {
            lappend out $t
        } else {
            lappend out $t
        }
    }
    return $out
}

# -- Tests -----------------------------------------------------------------

test video-rtc-call-streams-both-ways {juliet calls romeo with video; both see the other's camera} \
    -constraints nativeMedia {*}$vc_env -body {
        set J $::test::vc::JBARE
        set R $::test::vc::RBARE
        set r {}
        set waits {}

        set sid [c.calls start -to $R -video 1]
        lappend waits [vc_wait {[vc_has $R <Incoming>]}]
        lappend r [list incoming-video [vc_get $R <Incoming> -video]]

        c2.calls accept -sid $sid
        lappend waits [vc_wait {[vc_has $J <Active>] && [vc_has $R <Active>]}]
        lappend waits [vc_wait {
            [vc_has $J <VideoTrack>] && [vc_has $R <VideoTrack>]
            && [vc_has $J <VideoPreview>] && [vc_has $R <VideoPreview>]}]
        set jt [vc_event $J <VideoTrack>]
        set rt [vc_event $R <VideoTrack>]
        set jp [vc_event $J <VideoPreview>]
        lappend r [list track-mid [vc_key $jt -mid] [vc_key $jt -direction] \
            [vc_key $jp -direction]]
        # Both sides say the other sends (issue #138: the caller's said no).
        lappend r [list video-remote [vc_key [lindex [c.calls list] 0] video_remote] \
            [vc_key [lindex [c2.calls list] 0] video_remote]]
        # Four streams: each side's camera preview and each side's view of
        # the other ($::vc_distinct names, below).
        set streams [list [vc_key $jt -name] [vc_key $rt -name] \
            [vc_key $jp -name] [vc_get $R <VideoPreview> -name]]
        lappend r [list distinct-streams [llength [lsort -unique $streams]]]

        # The DTLS fingerprints crossed sealed with OMEMO and each side opened
        # the other's (calls.tcl, "OMEMO-verified DTLS"): the two accounts
        # have never seen each other's keys, so the trust is undecided.
        lappend r [list encryption \
            [vc_get $J <Encryption> -encryption] [vc_get $J <Encryption> -trust] \
            [vc_get $R <Encryption> -encryption] [vc_get $R <Encryption> -trust]]

        # Every stream is a socket a frontend could connect to, and each
        # lives in the frames/ directory the backend was given, not in /tmp.
        lappend r [list serving {*}[vc_streams $streams]]
        lappend r [list in-frame-dir {*}[lmap n $streams {
            expr {[file tail [file dirname $n]] eq "frames"}
        }]]

        c.calls hangup -sid $sid
        lappend waits [vc_wait {[vc_has $J <Ended>] && [vc_has $R <Ended>]}]
        # The stream ends with the video, and the socket file goes with it.
        lappend r [list after-hangup {*}[vc_streams $streams]]
        lappend r [list ended \
            [vc_get $J <Ended> -video] \
            [vc_get $J <Ended> -direction] \
            [vc_get $R <Ended> -video] \
            [vc_get $R <Ended> -direction] \
            [vc_has $J <VideoEnded>] [vc_has $R <VideoEnded>]]
        lappend r [list failed [vc_has $J <Failed>] [vc_has $R <Failed>]]
        if {0 in $waits} {
            lappend r [list timed-out $waits {*}[vc_diag]]
        }
        set r
    } -result [list \
        {incoming-video 1} \
        {track-mid video incoming preview} \
        {video-remote 1 1} \
        [list distinct-streams $::vc_distinct] \
        {encryption omemo undecided omemo undecided} \
        {serving socket socket socket socket} \
        {in-frame-dir 1 1 1 1} \
        {after-hangup gone gone gone gone} \
        {ended 1 out 1 in 1 1} \
        {failed 0 0}]

# A peer that takes a video call as a voice call (issue #137): the relay takes
# the video content, and its name in the BUNDLE group, out of the callee's
# session-accept.
proc vc_accept_audio_only {st} {
    set jn [xsearch $st jingle -ns urn:xmpp:jingle:1 -get node]
    if {$jn eq "" || [xsearch $jn -get @action] ne "session-accept"} { return $st }
    set drop {}
    foreach c [xsearch $jn content -gather node] {
        if {[xsearch $c description -ns urn:xmpp:jingle:apps:rtp:1 -get @media] eq "video"} {
            lappend drop [xsearch $c -get @name]
        }
    }
    dict set st children [list [calls_jingle_without $jn $drop]]
    return $st
}

test video-rtc-accept-without-video {juliet calls with video and romeo's accept has the audio alone: the call connects as a voice call and she is told there is no video} \
    -constraints nativeMedia {*}$vc_env -body {
        set J $::test::vc::JBARE
        set R $::test::vc::RBARE
        set ::vc_audio_only 1
        set waits {}
        try {
            set sid [c.calls start -to $R -video 1]
            lappend waits [vc_wait {[vc_has $R <Incoming>]}]
            c2.calls accept -sid $sid
            lappend waits [vc_wait {[vc_has $J <Active>] || [vc_has $J <Failed>]}]
            set row [lindex [c.calls list] 0]
            set r [list [vc_has $J <Active>] [vc_has $J <Failed>] \
                [vc_get $J <Renegotiated> -video_local] [vc_get $J <Renegotiated> -video_remote] \
                [vc_key $row video_local] [vc_key $row video_remote]]
            c.calls hangup -sid $sid
            lappend waits [vc_wait {[vc_has $J <Ended>]}]
            if {0 in $waits || [vc_has $J <Failed>]} { lappend r {*}[vc_diag] }
            set r
        } finally { set ::vc_audio_only 0 }
    } -result {1 0 0 0 0 0}

test video-rtc-calls-that-cross-leave-one {romeo presses Call while juliet's call rings at him: whichever sid is the lower, one call is left on both sides, it rings on one, is answered there and connects} \
    -constraints nativeMedia {*}$vc_env -body {
        set J $::test::vc::JBARE
        set R $::test::vc::RBARE
        set r {}
        foreach round {1 2 3} {
            set ::_emitted {}
            set a [c.calls start -to $R]
            vc_wait {[vc_has $R <Incoming>]}
            set b [c2.calls start -to $J]
            vc_settle
            set left [lindex [lsort [list $a $b]] 0]
            set one [expr {[lmap x [c.calls list] {dict get $x sid}] eq [list $left]
                && [lmap x [c2.calls list] {dict get $x sid}] eq [list $left]}]
            [expr {$left eq $a ? "c2" : "c"}].calls accept -sid $left
            set up [vc_wait {[vc_has $J <Active>] && [vc_has $R <Active>]}]
            lappend r [list $one $up [vc_has $J <Failed>] [vc_has $R <Failed>]]
            c.calls hangup -sid $left
            vc_settle
        }
        set r
    } -result {{1 1 0 0} {1 1 0 0} {1 1 0 0}}

test video-rtc-audio-call-has-no-video {the same rig without -video connects and never names a stream} \
    -constraints nativeMedia {*}$vc_env -body {
        set J $::test::vc::JBARE
        set R $::test::vc::RBARE
        set r {}
        set waits {}

        set sid [c.calls start -to $R]
        lappend waits [vc_wait {[vc_has $R <Incoming>]}]
        lappend r [list incoming-video [vc_get $R <Incoming> -video]]
        c2.calls accept -sid $sid
        lappend waits [vc_wait {[vc_has $J <Active>] && [vc_has $R <Active>]}]
        # Give a stray video event every chance to show up before asserting
        # it never did.
        for {set i 0} {$i < 25} {incr i} { vc_pump }
        lappend r [list video-events [vc_has $J <VideoTrack>] [vc_has $R <VideoTrack>] \
            [vc_has $J <VideoPreview>] [vc_has $R <VideoPreview>]]
        c2.calls hangup -sid $sid
        lappend waits [vc_wait {[vc_has $J <Ended>] && [vc_has $R <Ended>]}]
        lappend r [list ended [vc_get $J <Ended> -video] \
            [vc_get $R <Ended> -video] \
            [vc_has $J <VideoEnded>] [vc_has $R <VideoEnded>]]
        if {0 in $waits} { lappend r [list timed-out $waits {*}[vc_diag]] }
        set r
    } -result {{incoming-video 0} {video-events 0 0 0 0} {ended 0 0 0 0}}

# Neither side multiplexes RTCP nor bundles (the relay strips both): a
# webrtc build negotiates RTCP on its own component and the call connects
# both ways, audio and then video, rather than refusing the offer or the
# answer (interop #9 C36). The datachannel backend multiplexes whatever the
# description says, so this is the webrtc backend's case.
::tcltest::testConstraint webrtcMedia [expr {[tacky_native_backend] eq "webrtc"}]
test video-rtc-call-without-rtcp-mux {a call whose peer neither muxes RTCP nor bundles connects, audio and video} \
    -constraints {nativeMedia webrtcMedia} {*}$vc_env -body {
        set J $::test::vc::JBARE
        set R $::test::vc::RBARE
        set ::vc_nomux 1
        try {
            set r {}
            set waits {}
            foreach video {0 1} {
                set ::_emitted {}
                set ::vc_rtcp 0
                set sid [c.calls start -to $R -video $video]
                lappend waits [vc_wait {[vc_has $R <Incoming>]}]
                c2.calls accept -sid $sid
                lappend waits [vc_wait {[vc_has $J <Active>] && [vc_has $R <Active>]}]
                if {$video} {
                    lappend waits [vc_wait {[vc_has $J <VideoTrack>] && [vc_has $R <VideoTrack>]}]
                }
                lappend r [list $video active [vc_has $J <Active>] [vc_has $R <Active>] \
                    failed [vc_has $J <Failed>] [vc_has $R <Failed>] \
                    video [vc_has $J <VideoTrack>] [vc_has $R <VideoTrack>] \
                    rtcp-candidates [expr {$::vc_rtcp > 0}]]
                c.calls hangup -sid $sid
                lappend waits [vc_wait {[vc_has $J <Ended>] && [vc_has $R <Ended>]}]
            }
            if {0 in $waits} { lappend r [list timed-out $waits {*}[vc_diag]] }
            set r
        } finally {
            set ::vc_nomux 0
        }
    } -result {{0 active 1 1 failed 0 0 video 0 0 rtcp-candidates 1} {1 active 1 1 failed 0 0 video 1 1 rtcp-candidates 1}}

# -- Video added to a running audio call (since 1.2.0-beta4) ---------------
#
# set_video -on 1 on an audio call: the backend adds a video track to the
# live pc and makes a new offer, calls.tcl sends it as a content-add, the
# far side's backend applies the offer and answers it with its camera off
# (a <mute/> for the content), and the content-accept becomes the answer
# applied here. Only a backend declaring `renegotiate` does it (webrtc);
# datachannel says no through <Renegotiated> -rejected and the call goes on.

# The pc of $acc's call (c's or c2's), and its frame counts.
proc vc_pc {client sid} {
    foreach v [$client.calls.record info vars] {
        if {[string match *::Calls $v] && [dict exists [set $v] $sid]} {
            return [dict get [set $v] $sid pc]
        }
    }
    return ""
}
proc vc_frames {client sid key} {
    set pc [vc_pc $client $sid]
    if {$pc in {"" -1}} { return 0 }
    if {[catch {::tacky::media::native::TestStreams $pc} d]} { return 0 }
    return [dict get $d $key]
}

::tcltest::testConstraint renegotiates [expr {[tacky_native_backend] eq "webrtc"}]
::tcltest::testConstraint noRenegotiation [expr {[tacky_native_backend] eq "datachannel"}]

# An audio call from juliet to romeo, up on both sides.
proc vc_run {ms} {
    set until [expr {[clock milliseconds] + $ms}]
    while {[clock milliseconds] < $until} { vc_pump }
}

proc vc_audio_call {} {
    set sid [c.calls start -to $::test::vc::RBARE]
    vc_wait {[vc_has $::test::vc::RBARE <Incoming>]}
    c2.calls accept -sid $sid
    vc_wait {[vc_has $::test::vc::JBARE <Active>] && [vc_has $::test::vc::RBARE <Active>]}
    vc_settle
    return $sid
}

test video-rtc-camera-joins-audio-call {juliet turns her camera on in an audio call; romeo sees it, and his own camera follows when he turns it on} \
    -constraints {nativeMedia webrtcMedia} {*}$vc_env -body {
        set J $::test::vc::JBARE
        set R $::test::vc::RBARE
        set r {}
        set waits {}
        set sid [vc_audio_call]
        lappend r [list before [vc_has $J <VideoPreview>] [vc_has $R <VideoTrack>]]

        c.calls set_video -sid $sid -on 1
        lappend waits [vc_wait {[vc_has $J <Renegotiated>] && [vc_has $R <Renegotiated>]}]
        set jr [vc_event $J <Renegotiated>]
        set rr [vc_event $R <Renegotiated>]
        lappend r [list renegotiated \
            [vc_key $jr -video_local] [vc_key $jr -video_remote] [vc_key $jr -rejected] \
            [vc_key $rr -video_local] [vc_key $rr -video_remote] [vc_key $rr -rejected]]
        # Juliet's camera reaches romeo: her self-view, his incoming
        # stream, and frames decoded into it.
        lappend waits [vc_wait {[vc_has $J <VideoPreview>] && [vc_has $R <VideoTrack>]
            && [vc_frames c2 $sid incoming] > 5}]
        lappend r [list juliet-video [vc_has $J <VideoPreview>] [vc_has $R <VideoTrack>] \
            [expr {[vc_frames c2 $sid incoming] > 5}]]
        # Romeo answered with his camera off and said so.
        lappend waits [vc_wait {[vc_get $J <PeerState> -video_muted] eq "1"}]
        lappend r [list romeo-muted [vc_get $J <PeerState> -video_muted] [vc_has $R <VideoPreview>]]

        c2.calls set_video -sid $sid -on 1
        lappend waits [vc_wait {[vc_has $R <VideoPreview>] && [vc_has $J <VideoTrack>]
            && [vc_frames c $sid incoming] > 5}]
        lappend r [list romeo-video [vc_has $R <VideoPreview>] [vc_has $J <VideoTrack>] \
            [expr {[vc_frames c $sid incoming] > 5}] [vc_get $J <PeerState> -video_muted]]
        lappend r [list list-video \
            [dict get [lindex [c.calls list] 0] video_local] \
            [dict get [lindex [c2.calls list] 0] video_local]]

        c.calls hangup -sid $sid
        lappend waits [vc_wait {[vc_has $J <Ended>] && [vc_has $R <Ended>]}]
        lappend r [list ended [vc_get $J <Ended> -video] [vc_get $R <Ended> -video] \
            [vc_has $J <Failed>] [vc_has $R <Failed>]]
        if {0 in $waits} { lappend r [list timed-out $waits {*}[vc_diag]] }
        set r
    } -result {{before 0 0} {renegotiated 1 1 {} 1 1 {}} {juliet-video 1 1 1} {romeo-muted 1 0} {romeo-video 1 1 1 0} {list-video 1 1} {ended 1 1 0 0}}

# The camera's device as webrtc's test hook tells it: open, users, opens.
proc vc_cam {} { dict filter [::tacky::media::native::TestCamera] key open users }
proc vc_cam_opens {} { dict get [::tacky::media::native::TestCamera] opens }

proc vc_row {client} { lindex [$client.calls list] 0 }

# Whether romeo got $n frames more than $at; not counted on datachannel.
proc vc_flows {sid at n} {
    expr {[tacky_native_backend] ne "webrtc" || [vc_frames c2 $sid incoming] > $at + $n}
}

# A video call from juliet to romeo, up on both sides; $off: each turned the
# camera off before it was there to open, she as she calls and he as it rings.
proc vc_video_call {{off 0}} {
    set sid [c.calls start -to $::test::vc::RBARE -video 1]
    if {$off} { c.calls set_video -sid $sid -on 0 }
    vc_wait {[vc_has $::test::vc::RBARE <Incoming>]}
    if {$off} { c2.calls set_video -sid $sid -on 0 }
    c2.calls accept -sid $sid
    vc_wait {[vc_has $::test::vc::JBARE <Active>] && [vc_has $::test::vc::RBARE <Active>]
        && [vc_has $::test::vc::JBARE <VideoTrack>] && [vc_has $::test::vc::RBARE <VideoTrack>]}
    vc_settle
    return $sid
}

# (issue #166) Both backends: the self-view's stream and event; webrtc's
# device is in the test after.
test video-rtc-camera-off-ends-the-self-view {juliet turns her camera off in a video call: her self-view's stream ends and <VideoPreviewEnded> says so, romeo sees her muted; on again a new self-view comes and romeo's frames go on, with no renegotiation; a hold does the same; and off then on fast, over and over, leaves it on} \
    -constraints nativeMedia {*}$vc_env -body {
        set J $::test::vc::JBARE
        set R $::test::vc::RBARE
        set r {}
        set waits {}
        set sid [vc_video_call]
        lappend waits [vc_wait {[vc_has $J <VideoPreview>] && [vc_flows $sid 0 5]}]
        # In this one process webrtc's camera is his too, and its one stream.
        c2.calls set_video -sid $sid -on 0
        vc_run 200
        set view [dict get [vc_row c] video_preview]
        foreach {off on} {
            {set_video -on 0} {set_video -on 1}
            {set_hold -on 1} {set_hold -on 0}
            {set_mute -media video -on 1} {set_mute -media video -on 0}
        } {
            set ::_emitted {}
            c.calls [lindex $off 0] -sid $sid {*}[lrange $off 1 end]
            lappend waits [vc_wait {[vc_has $J <VideoPreviewEnded>] && ![file exists $view]}]
            vc_run 300
            set out [list [llength [lsearch -all -inline -index 0 [vc_events $J] <VideoPreviewEnded>]] \
                [vc_has $J <VideoPreview>] [dict exists [vc_row c] video_preview]]
            set ::_emitted {}
            set at [vc_frames c2 $sid incoming]
            c.calls [lindex $on 0] -sid $sid {*}[lrange $on 1 end]
            lappend waits [vc_wait {[vc_has $J <VideoPreview>] && [vc_flows $sid $at 10]}]
            set was $view
            set view [dict get [vc_row c] video_preview]
            lappend out [expr {$view ne $was}] [file exists $view] [vc_has $J <Warning>] [vc_has $J <Renegotiated>]
            lappend r $out
        }
        for {set i 0} {$i < 5} {incr i} {
            c.calls set_video -sid $sid -on 0
            c.calls set_video -sid $sid -on 1
        }
        vc_run 300
        set at [vc_frames c2 $sid incoming]
        lappend waits [vc_wait {[vc_flows $sid $at 10]}]
        lappend r [file exists [dict get [vc_row c] video_preview]] [dict get [vc_row c] video_muted]
        c.calls hangup -sid $sid
        lappend waits [vc_wait {[vc_has $J <Ended>] && [vc_has $R <Ended>]}]
        if {0 in $waits} { lappend r [list timed-out $waits {*}[vc_diag]] }
        set r
    } -result {{1 0 0 1 1 0 0} {1 0 0 1 1 0 0} {1 0 0 1 1 0 0} 1 0}

foreach vc_camera {on off} {
    test video-rtc-caller-that-only-takes-video-camera-$vc_camera "juliet's client takes video and sends none: romeo, who answers with his camera $vc_camera, is seen from the start, or from when he turns it on" \
        -constraints {nativeMedia renegotiates} {*}$vc_env -body {
            set J $::test::vc::JBARE
            set R $::test::vc::RBARE
            set ::vc_takes_video 1
            set waits {}
            set r {}
            try {
                set sid [c.calls start -to $R -video 1]
                lappend waits [vc_wait {[vc_has $R <Incoming>]}]
                if {$vc_camera eq "off"} { c2.calls set_video -sid $sid -on 0 }
                c2.calls accept -sid $sid
                lappend waits [vc_wait {[vc_has $J <Active>] && [vc_has $R <Active>]}]
                if {$vc_camera eq "off"} {
                    vc_run 1500
                    # (one camera for both in this process: juliet's use of it alone)
                    lappend r [dict get [vc_cam] users] [vc_has $R <VideoPreview>]
                    c2.calls set_video -sid $sid -on 1
                }
                lappend waits [vc_wait {[vc_frames c $sid incoming] > 5 && [vc_has $R <VideoPreview>]}]
                lappend r [expr {[vc_frames c $sid incoming] > 5}] [dict get [vc_cam] users] \
                    [vc_has $R <VideoPreview>] [vc_has $R <VideoTrack>] [vc_has $R <Warning>] [vc_has $R <Failed>]
                c.calls hangup -sid $sid
                lappend waits [vc_wait {[vc_has $R <Ended>]}]
                if {0 in $waits} { lappend r {*}[vc_diag] }
                set r
            } finally { set ::vc_takes_video 0 }
        } -result [expr {$vc_camera eq "off" ? {1 0 1 2 1 0 0 0} : {1 2 1 0 0 0}}]
}

test video-rtc-camera-off-closes-the-device {the device behind it: closed while nobody's video is on, held for romeo's while juliet's is off, opened again with her video, or not when no camera is there: a <Warning>, her video off, the call up, and the next try opens it; hung up while off} \
    -constraints {nativeMedia webrtcMedia} {*}$vc_env -body {
        set J $::test::vc::JBARE
        set R $::test::vc::RBARE
        set r {}
        set waits {}
        try {
            set sid [vc_video_call]
            lappend waits [vc_wait {[vc_frames c2 $sid incoming] > 5 && [vc_frames c $sid incoming] > 5}]
            lappend r [vc_cam]
            c.calls set_video -sid $sid -on 0
            lappend r [vc_cam]
            c2.calls set_video -sid $sid -on 0
            lappend r [vc_cam]
            c.calls set_video -sid $sid -on 1
            lappend r [vc_cam]
            vc_run 200
            c.calls set_video -sid $sid -on 0
            set ::env(TACKY_MEDIA_WEBRTC_FAKE_CAMERA) none
            set ::_emitted {}
            c.calls set_video -sid $sid -on 1
            lappend waits [vc_wait {[vc_has $J <Warning>]}]
            vc_run 300
            lappend r [vc_cam] [dict get [vc_row c] video_muted] [dict get [vc_row c] state] \
                [vc_has $J <VideoPreview>]
            set ::env(TACKY_MEDIA_WEBRTC_FAKE_CAMERA) 1
            c.calls set_video -sid $sid -on 1
            lappend waits [vc_wait {[vc_has $J <VideoPreview>]}]
            lappend r [vc_cam] [dict get [vc_row c] video_muted]
            c.calls set_video -sid $sid -on 0
            c.calls hangup -sid $sid
            lappend waits [vc_wait {[vc_has $J <Ended>] && [vc_has $R <Ended>]}]
            lappend r [vc_cam]
        } finally {
            set ::env(TACKY_MEDIA_WEBRTC_FAKE_CAMERA) 1
        }
        if {0 in $waits} { lappend r [list timed-out $waits {*}[vc_diag]] }
        set r
    } -result {{open 1 users 2} {open 1 users 1} {open 0 users 0} {open 1 users 1} {open 0 users 0} 1 active 0 {open 1 users 1} 0 {open 0 users 0}}

test video-rtc-joined-with-the-camera-off {juliet and romeo each turn their camera off before their pc attaches one: the device is not opened in the whole call, no self-view is told, until juliet turns hers on} \
    -constraints {nativeMedia webrtcMedia} {*}$vc_env -body {
        set J $::test::vc::JBARE
        set R $::test::vc::RBARE
        set waits {}
        set opens [vc_cam_opens]
        set sid [vc_video_call 1]
        lappend waits [vc_wait {[vc_frames c2 $sid incoming] > 2}]
        set r [list [expr {[vc_cam_opens] - $opens}] [vc_cam] [vc_has $J <VideoPreview>] [vc_has $R <VideoPreview>]]
        c.calls set_video -sid $sid -on 1
        lappend waits [vc_wait {[vc_has $J <VideoPreview>]}]
        lappend r [expr {[vc_cam_opens] - $opens}] [vc_cam]
        c.calls hangup -sid $sid
        lappend waits [vc_wait {[vc_has $J <Ended>] && [vc_has $R <Ended>]}]
        if {0 in $waits} { lappend r [list timed-out $waits {*}[vc_diag]] }
        set r
    } -result {0 {open 0 users 0} 0 0 1 {open 1 users 1}}

test video-rtc-camera-refused-keeps-audio {a peer that rejects the content-add: juliet's camera goes, the call stays up and can try again} \
    -constraints {nativeMedia webrtcMedia} {*}$vc_env -body {
        set J $::test::vc::JBARE
        set R $::test::vc::RBARE
        set r {}
        set waits {}
        set sid [vc_audio_call]
        # Romeo's side plays a client that takes no video mid-call: the
        # content-add it receives is rejected as a non-renegotiating
        # backend's would be.
        set ::vc_reject 1
        rename vc_relay vc_relay_plain
        proc vc_relay {src srcFull dst dstBare} {
            if {$::vc_reject && $src eq "c"} {
                foreach st [c.conn get_written] {
                    set jn [xsearch $st jingle -ns urn:xmpp:jingle:1 -get node]
                    if {$jn eq "" || [xsearch $jn -get @action] ne "content-add"} continue
                    # Answer for romeo: the ack, then the reject.
                    set id [xsearch $st -get @id]
                    c.conn feed [j iq -type result -from $::test::vc::RFULL -to $::test::vc::JFULL -id $id]
                    set names [xsearch $jn content -gather @name]
                    c.conn feed [j iq -type set -from $::test::vc::RFULL -to $::test::vc::JFULL -id rj1 {
                        j jingle -ns urn:xmpp:jingle:1 -action content-reject -sid [xsearch $jn -get @sid] {
                            foreach n $names { j content -creator initiator -name $n }
                            j reason { j failed-application }
                        }
                    }]
                    set ::vc_reject 0
                    lappend ::vc_log [list c iq content-add-rejected]
                }
                c.conn clear
                return
            }
            vc_relay_plain $src $srcFull $dst $dstBare
        }
        c.calls set_video -sid $sid -on 1
        lappend waits [vc_wait {[vc_has $J <Renegotiated>]}]
        for {set i 0} {$i < 10} {incr i} { vc_pump }
        set jr [vc_event $J <Renegotiated>]
        lappend r [list rejected [vc_key $jr -rejected] [vc_key $jr -video_local] \
            [vc_key $jr -video_remote]]
        # The camera was let go: the shared camera has no holder left.
        set cam [::tacky::media::native::TestCamera]
        lappend r [list camera-users [dict get $cam users]]
        lappend r [list still-up [vc_has $J <Ended>] [vc_has $J <Failed>] \
            [dict get [lindex [c.calls list] 0] state]]
        # And a second try goes through, romeo answering this time.
        set ::_emitted {}
        c.calls set_video -sid $sid -on 1
        lappend waits [vc_wait {[vc_has $J <Renegotiated>] && [vc_has $R <Renegotiated>]
            && [vc_frames c2 $sid incoming] > 5}]
        lappend r [list again [vc_get $J <Renegotiated> -video_local] [vc_get $J <Renegotiated> -rejected] \
            [expr {[vc_frames c2 $sid incoming] > 5}]]
        c.calls hangup -sid $sid
        lappend waits [vc_wait {[vc_has $J <Ended>] && [vc_has $R <Ended>]}]
        if {0 in $waits} { lappend r [list timed-out $waits {*}[vc_diag]] }
        # (Not a -cleanup: that would take the place of vc_env's.)
        rename vc_relay ""
        rename vc_relay_plain vc_relay
        set r
    } -result {{rejected 1 0 0} {camera-users 0} {still-up 0 0 active} {again 1 {} 1}}

test video-rtc-no-renegotiation-says-so {datachannel does not renegotiate: set_video on an audio call says so and the call goes on} \
    -constraints {nativeMedia noRenegotiation} {*}$vc_env -body {
        set J $::test::vc::JBARE
        set sid [vc_audio_call]
        c.calls set_video -sid $sid -on 1
        vc_settle
        set jr [vc_event $J <Renegotiated>]
        set r [list [vc_key $jr -rejected] [vc_key $jr -reason] [vc_has $J <Failed>] \
            [lsearch -glob $::vc_log *content-add*]]
        c.calls hangup -sid $sid
        vc_settle
        set r
    } -result {1 {the media backend does not renegotiate} 0 -1}

# -- The screen as the source (since 1.2.0-beta4) ---------------------------

::tcltest::testConstraint screenCapture [expr {[tacky_native_backend] eq "webrtc"}]

test video-rtc-screen-shared-in-audio-call {juliet shares her screen in an audio call, then goes to her camera and back: romeo's stream gets frames throughout, juliet's self-view follows} \
    -constraints {nativeMedia renegotiates screenCapture} {*}$vc_env -body {
        set J $::test::vc::JBARE
        set R $::test::vc::RBARE
        set r {}
        set waits {}
        set ::env(TACKY_MEDIA_WEBRTC_FAKE_SCREEN) 1
        set sid [vc_audio_call]
        lappend r [list status [dict get [c.calls status] screen]]
        c.calls set_video -sid $sid -on 1 -source screen
        lappend waits [vc_wait {[vc_has $J <Renegotiated>] && [vc_has $R <VideoTrack>]
            && [vc_frames c2 $sid incoming] > 5}]
        c.calls set_screen_share -sid $sid -enabled 1
        lappend waits [vc_wait {[vc_get $R <ScreenShare> -enabled] eq "1"}]
        set screenView [vc_get $J <VideoPreview> -name]
        lappend r [list screen [vc_get $J <Renegotiated> -video_local] [vc_get $R <ScreenShare> -enabled] \
            [expr {[vc_frames c2 $sid incoming] > 5}] [expr {[vc_frames c $sid preview] > 0}]]
        # To the camera: a new self-view, the same stream at romeo's.
        set ::_emitted {}
        set before [vc_frames c2 $sid incoming]
        c.calls set_video -sid $sid -on 1 -source camera
        lappend waits [vc_wait {[vc_has $J <VideoPreview>] && [vc_frames c2 $sid incoming] > $before + 5}]
        set camView [vc_get $J <VideoPreview> -name]
        lappend r [list camera [expr {$camView ne "" && $camView ne $screenView}] \
            [expr {[vc_frames c2 $sid incoming] > $before + 5}] [vc_has $J <Renegotiated>] [vc_has $R <VideoEnded>]]
        # And back to the screen.
        set ::_emitted {}
        set before [vc_frames c2 $sid incoming]
        c.calls set_video -sid $sid -on 1 -source screen
        lappend waits [vc_wait {[vc_has $J <VideoPreview>] && [vc_frames c2 $sid incoming] > $before + 5}]
        lappend r [list screen-again [expr {[vc_get $J <VideoPreview> -name] ne $camView}] \
            [expr {[vc_frames c2 $sid incoming] > $before + 5}] [dict get [::tacky::media::native::TestCamera] users]]
        c.calls hangup -sid $sid
        lappend waits [vc_wait {[vc_has $J <Ended>] && [vc_has $R <Ended>]}]
        lappend r [list failed [vc_has $J <Failed>] [vc_has $R <Failed>]]
        if {0 in $waits} { lappend r [list timed-out $waits {*}[vc_diag]] }
        set r
    } -result {{status 1} {screen 1 1 1 1} {camera 1 1 0 0} {screen-again 1 1 0} {failed 0 0}}

test video-rtc-screen-parent-window {the library takes the screen picker's parent window as the portal names one (wayland: or x11: and a printable handle, or none) and refuses anything else} \
    -constraints {nativeMedia renegotiates screenCapture} {*}$vc_env -body {
        set ::env(TACKY_MEDIA_WEBRTC_FAKE_SCREEN) 1
        set sid [vc_audio_call]
        set pc ""
        foreach v [c.calls.record info vars] {
            if {[string match *::Calls $v]} { set pc [dict get [set $v] $sid pc] }
        }
        set r {}
        foreach w [list wayland:6d0c7f3a-1 x11:4a0001b {} bogus "wayland:a b" x11:[string repeat f 300]] {
            lappend r [catch {::tacky::media setScreenParent $pc -window $w}]
        }
        c.calls set_video -sid $sid -on 1 -source screen -parent_window wayland:6d0c7f3a-1
        lappend r [vc_wait {[vc_has $::test::vc::JBARE <Renegotiated>]}]
        c.calls hangup -sid $sid
        vc_settle
        set r
    } -result {0 0 0 1 1 1 1}

test video-rtc-screen-stop-releases {juliet stops sharing with her camera off (-on 0 -source camera): the screen's capture stops and her video stays muted; with her camera on (-on 1 -source camera) she is back on the camera, the screen released too} \
    -constraints {nativeMedia renegotiates screenCapture} {*}$vc_env -body {
        set J $::test::vc::JBARE
        set R $::test::vc::RBARE
        set r {}
        set waits {}
        set ::env(TACKY_MEDIA_WEBRTC_FAKE_SCREEN) 1
        set sid [vc_audio_call]
        c.calls set_video -sid $sid -on 1 -source screen
        lappend waits [vc_wait {[vc_has $J <Renegotiated>] && [vc_frames c2 $sid incoming] > 5}]
        lappend r [list sharing [::tacky::media::native::TestScreen]]
        c.calls set_video -sid $sid -on 0 -source camera
        lappend waits [vc_wait {[vc_get $R <PeerState> -video_muted] eq "1"}]
        # Her camera, never on in this call, is not opened by it (issue #139).
        lappend r [list off [::tacky::media::native::TestScreen] \
            [dict get [lindex [c.calls list] 0] video_muted] [vc_get $R <PeerState> -video_muted] \
            [dict get [::tacky::media::native::TestCamera] open]]
        # Shared again, then stopped with the camera on.
        c.calls set_video -sid $sid -on 1 -source screen
        lappend r [list again [::tacky::media::native::TestScreen]]
        set before [vc_frames c2 $sid incoming]
        c.calls set_video -sid $sid -on 1 -source camera
        lappend waits [vc_wait {[vc_frames c2 $sid incoming] > $before + 5}]
        lappend r [list camera [::tacky::media::native::TestScreen] \
            [dict get [lindex [c.calls list] 0] video_muted] [expr {[vc_frames c2 $sid incoming] > $before + 5}]]
        c.calls hangup -sid $sid
        lappend waits [vc_wait {[vc_has $J <Ended>] && [vc_has $R <Ended>]}]
        if {0 in $waits} { lappend r [list timed-out $waits {*}[vc_diag]] }
        set r
    } -result {{sharing {open 1 users 1}} {off {open 0 users 0} 1 1 0} {again {open 1 users 1}} {camera {open 0 users 0} 0 1}}

test video-rtc-screen-given-up-for-no-camera {juliet ends her share by going back to a camera no one can open (issue #139): the capture stops, romeo gets nothing but the few black frames of a video that is off, on both sides; set_screen_share 0 and set_video off end it too, and the camera comes back once there is one} \
    -constraints {nativeMedia renegotiates screenCapture} {*}$vc_env -body {
        set J $::test::vc::JBARE
        set R $::test::vc::RBARE
        set r {}
        set waits {}
        set ::env(TACKY_MEDIA_WEBRTC_FAKE_SCREEN) 1
        set ::env(TACKY_MEDIA_WEBRTC_FAKE_CAMERA) none
        try {
            set sid [vc_audio_call]
            foreach end {{set_video -on 1 -source camera} {set_screen_share -enabled 0} {set_video -on 0}} {
                set before [vc_frames c2 $sid incoming]
                c.calls set_video -sid $sid -on 1 -source screen
                lappend waits [vc_wait {[vc_frames c2 $sid incoming] > $before + 5}]
                c.calls set_screen_share -sid $sid -enabled 1
                lappend waits [vc_wait {[vc_get $R <ScreenShare> -enabled] eq "1"}]
                set ::_emitted {}
                c.calls [lindex $end 0] -sid $sid {*}[lrange $end 1 end]
                lappend waits [vc_wait {[vc_get $R <PeerState> -video_muted] eq "1"
                    && [vc_get $R <ScreenShare> -enabled] eq "0"}]
                # What was on its way, then black, some 5 a second (that it
                # is black: test_contract's camera_off and camera_hold).
                vc_run 700
                set at [vc_frames c2 $sid incoming]
                vc_run 1000
                lappend r [list [::tacky::media::native::TestScreen] [expr {[vc_frames c2 $sid incoming] - $at < 10}] \
                    [dict get [lindex [c.calls list] 0] video_muted] [vc_has $J <Warning>]]
            }
            set ::env(TACKY_MEDIA_WEBRTC_FAKE_CAMERA) 1
            set before [vc_frames c2 $sid incoming]
            c.calls set_video -sid $sid -on 1 -source camera
            lappend waits [vc_wait {[vc_frames c2 $sid incoming] > $before + 5}]
            lappend r [list camera [dict get [::tacky::media::native::TestCamera] users] \
                [dict get [lindex [c.calls list] 0] video_muted]]
        } finally {
            set ::env(TACKY_MEDIA_WEBRTC_FAKE_CAMERA) 1
        }
        c.calls hangup -sid $sid
        lappend waits [vc_wait {[vc_has $J <Ended>] && [vc_has $R <Ended>]}]
        if {0 in $waits} { lappend r [list timed-out $waits {*}[vc_diag]] }
        set r
    } -result {{{open 0 users 0} 1 1 1} {{open 0 users 0} 1 1 0} {{open 0 users 0} 1 1 0} {camera 1 0}}

test video-rtc-screen-released-at-hangup {a call ended while sharing lets the screen go} \
    -constraints {nativeMedia renegotiates screenCapture} {*}$vc_env -body {
        set J $::test::vc::JBARE
        set R $::test::vc::RBARE
        set waits {}
        set ::env(TACKY_MEDIA_WEBRTC_FAKE_SCREEN) 1
        set sid [vc_audio_call]
        c.calls set_video -sid $sid -on 1 -source screen
        lappend waits [vc_wait {[vc_has $J <Renegotiated>]}]
        set r [list [::tacky::media::native::TestScreen]]
        c.calls hangup -sid $sid
        lappend waits [vc_wait {[vc_has $J <Ended>] && [vc_has $R <Ended>]}]
        lappend r [::tacky::media::native::TestScreen]
        if {0 in $waits} { lappend r [list timed-out $waits {*}[vc_diag]] }
        set r
    } -result {{open 1 users 1} {open 0 users 0}}

test video-rtc-screen-ends-by-itself {the screen share stops from the system: juliet's video is muted, <ScreenShare> 0 on both sides, the call goes on} \
    -constraints {nativeMedia renegotiates screenCapture} {*}$vc_env -body {
        set J $::test::vc::JBARE
        set R $::test::vc::RBARE
        set r {}
        set waits {}
        set ::env(TACKY_MEDIA_WEBRTC_FAKE_SCREEN) end:1500
        set sid [vc_audio_call]
        c.calls set_video -sid $sid -on 1 -source screen
        lappend waits [vc_wait {[vc_has $J <Renegotiated>]}]
        c.calls set_screen_share -sid $sid -enabled 1
        lappend waits [vc_wait {[vc_get $J <ScreenShare> -enabled] eq "0"}]
        lappend waits [vc_wait {[vc_get $R <ScreenShare> -enabled] eq "0" && [vc_get $R <PeerState> -video_muted] eq "1"}]
        lappend r [list ended [vc_get $J <Warning> -reason] [vc_get $J <ScreenShare> -enabled] \
            [vc_get $R <ScreenShare> -enabled] [vc_get $R <PeerState> -video_muted] \
            [dict get [lindex [c.calls list] 0] state]]
        set ::env(TACKY_MEDIA_WEBRTC_FAKE_SCREEN) 1
        c.calls hangup -sid $sid
        lappend waits [vc_wait {[vc_has $J <Ended>] && [vc_has $R <Ended>]}]
        if {0 in $waits} { lappend r [list timed-out $waits {*}[vc_diag]] }
        set r
    } -result {{ended {screen sharing ended: the screen share was stopped} 0 0 1 active}}

test video-rtc-screen-of-another-call {juliet's share to romeo ends by itself, then she shares in another call and unmutes her video to romeo, with no camera to open: romeo gets the few black frames of a video that is off and none of that screen, and it is no longer captured once the other call stops sharing it} \
    -constraints {nativeMedia renegotiates screenCapture} {*}$vc_env -body {
        set J $::test::vc::JBARE
        set R $::test::vc::RBARE
        set waits {}
        set r {}
        set ::env(TACKY_MEDIA_WEBRTC_FAKE_CAMERA) none
        try {
            set ::env(TACKY_MEDIA_WEBRTC_FAKE_SCREEN) end:2500
            set sid [vc_audio_call]
            c.calls set_video -sid $sid -on 1 -source screen
            lappend waits [vc_wait {[vc_frames c2 $sid incoming] > 5}]
            lappend waits [vc_wait {[vc_get $J <ScreenShare> -enabled] eq "0"}]
            lappend r [::tacky::media::native::TestScreen]
            # The other call's pc, on the process's one shared screen.
            set ::env(TACKY_MEDIA_WEBRTC_FAKE_SCREEN) 1
            ::tacky::media createPeer other -command {apply {{args} {}}} -video 1
            ::tacky::media addTrack other cam -kind video
            ::tacky::media attachVideoSender other cam -device-id screen
            lappend r [::tacky::media::native::TestScreen]
            c.calls set_mute -sid $sid -media video -on 0
            vc_run 700
            set at [vc_frames c2 $sid incoming]
            vc_run 1500
            lappend r [expr {[vc_frames c2 $sid incoming] - $at < 15}]
            ::tacky::media setVideoDevice other -id ""
            lappend r [::tacky::media::native::TestScreen]
            ::tacky::media closePeer other
        } finally {
            set ::env(TACKY_MEDIA_WEBRTC_FAKE_CAMERA) 1
            set ::env(TACKY_MEDIA_WEBRTC_FAKE_SCREEN) 1
        }
        c.calls hangup -sid $sid
        lappend waits [vc_wait {[vc_has $J <Ended>] && [vc_has $R <Ended>]}]
        if {0 in $waits} { lappend r [list timed-out $waits {*}[vc_diag]] }
        set r
    } -result {{open 0 users 0} {open 1 users 1} 1 {open 0 users 0}}

test video-rtc-screen-ended-camera-shut {a share that ended by itself leaves juliet's camera shut until she turns her video on} \
    -constraints {nativeMedia renegotiates screenCapture} {*}$vc_env -body {
        set J $::test::vc::JBARE
        set ::env(TACKY_MEDIA_WEBRTC_FAKE_SCREEN) end:1500
        set sid [vc_audio_call]
        c.calls set_video -sid $sid -on 1 -source screen
        set waits [vc_wait {[vc_get $J <ScreenShare> -enabled] eq "0"}]
        vc_run 300
        set r [list [dict get [::tacky::media::native::TestCamera] open]]
        set ::env(TACKY_MEDIA_WEBRTC_FAKE_SCREEN) 1
        set before [vc_frames c2 $sid incoming]
        c.calls set_video -sid $sid -on 1
        lappend waits [vc_wait {[vc_frames c2 $sid incoming] > $before + 5}]
        lappend r [dict get [::tacky::media::native::TestCamera] open] $waits
        c.calls hangup -sid $sid
        vc_settle
        set r
    } -result {0 1 {1 1}}

test video-rtc-screen-unavailable {no desktop portal (this container has no session bus nor libdbus): set_video -source screen says why and the call goes on as audio with video muted} \
    -constraints {nativeMedia renegotiates screenCapture} {*}$vc_env -body {
        set J $::test::vc::JBARE
        set R $::test::vc::RBARE
        set waits {}
        set ::env(TACKY_MEDIA_WEBRTC_FAKE_SCREEN) ""
        set sid [vc_audio_call]
        c.calls set_video -sid $sid -on 1 -source screen
        lappend waits [vc_wait {[vc_has $J <Warning>] && [vc_has $J <Renegotiated>]}]
        set w [vc_get $J <Warning> -reason]
        set r [list [string match "screen sharing ended: screen capture is not available: *" $w] \
            [vc_get $J <ScreenShare> -enabled] [vc_has $J <Failed>] [dict get [lindex [c.calls list] 0] state]]
        set ::env(TACKY_MEDIA_WEBRTC_FAKE_SCREEN) 1
        c.calls hangup -sid $sid
        lappend waits [vc_wait {[vc_has $J <Ended>] && [vc_has $R <Ended>]}]
        if {0 in $waits} { lappend r [list timed-out $waits $w {*}[vc_diag]] }
        set r
    } -result {1 0 0 active}

# -- The call's network gone for 10 s (netem) ------------------------------
#
# Only where the suite runs in a network namespace of its own
# (tests/netns.sh, TACKY_TEST_NETEM=1): the case cuts all of the
# namespace's traffic on lo for 10 s, which is the call's UDP alone, the
# signalling crossing in this process. The G06 calls gate (2026-11-28): a
# 10 s outage left the call connected and silent, with no ICE restart.
::tcltest::testConstraint netem [expr {[info exists ::env(TACKY_TEST_NETEM)]
    && ![catch {exec tc qdisc show dev lo}]}]

proc vc_pc_of {client sid} {
    foreach v [$client.calls.record info vars] {
        if {[string match *::Calls $v]} { return [dict get [set $v] $sid pc] }
    }
}

# A side's ICE ufrags now, one per content.
proc vc_ufrags {client sid} {
    foreach v [$client.calls.record info vars] {
        if {[string match *::Calls $v]} {
            return [lmap {name cred} [dict get [set $v] $sid local_ice] { lindex $cred 0 }]
        }
    }
}

# The RTP packets a side's pc received so far, and the peer's level now.
proc vc_rx {client sid} {
    set st [::tacky::media::rtc::stats $::tacky::media::native::B [vc_pc_of $client $sid]]
    list [dict get $st rtpPacketsReceived] [dict get $st audioLevelReceived]
}

proc vc_jingle_actions {src} {
    set out {}
    foreach l $::vc_log {
        if {[lindex $l 0] eq $src && [lindex $l 1] eq "iq" && [lindex $l 2] eq "jingle"} { lappend out x }
    }
    return [llength $out]
}

test video-rtc-media-comes-back-after-a-10s-outage {the call's UDP gone for 10 s: the caller restarts ICE (a transport-info under new credentials, the callee's back), <Active> comes again only once the peer's media arrives, and the tone is heard both ways after; or the call fails, never connected and silent} \
    -constraints {nativeMedia webrtcMedia netem} {*}$vc_env -body {
        set J $::test::vc::JBARE
        set R $::test::vc::RBARE
        set sid [vc_audio_call]
        vc_run 1000
        set rx0 [list [vc_rx c $sid] [vc_rx c2 $sid]]
        set ::_emitted {}
        set ::vc_log {}
        set ::vc_capture {}
        set old [dict create c [vc_ufrags c $sid] c2 [vc_ufrags c2 $sid]]
        exec tc qdisc add dev lo root netem loss 100%
        try {
            vc_run 10000
        } finally {
            exec tc qdisc del dev lo root
        }
        set during [list [vc_events $J] [vc_events $R]]
        # Back: within the restart's wait, media both ways (or a Failed).
        vc_wait {([vc_has $J <Active>] && [vc_has $R <Active>]) || [vc_has $J <Failed>] || [vc_has $R <Failed>]} 15000
        set a [lindex [vc_rx c $sid] 0]
        set b [lindex [vc_rx c2 $sid] 0]
        # The loudest level each side heard over two seconds, above
        # silence's 0: a level is one moment's, and the tone's is not
        # steady here, both sides running on one audio module in this
        # process, so each one's echo canceller hears the other's tone as
        # its own echo. The packets say the media flows: 50 a second both
        # ways, the call's Opus.
        set lj 0; set lr 0
        for {set i 0} {$i < 10} {incr i} {
            vc_run 200
            set lj [expr {max($lj, [lindex [vc_rx c $sid] 1])}]
            set lr [expr {max($lr, [lindex [vc_rx c2 $sid] 1])}]
        }
        set j [list [lindex [vc_rx c $sid] 0] $lj]
        set r [list [lindex [vc_rx c2 $sid] 0] $lr]
        # The restart as XEP-0176 §5.9 has it, both ways: transport-info
        # under new credentials (ufrag and pwd on every transport, a ufrag
        # other than the side's before the outage: the callee's answer to
        # the restart too, not its session-accept's), its candidates of a
        # later generation than the first.
        set form {}
        foreach src {c c2} {
            set ok 0
            set fresh 0
            foreach e $::vc_capture {
                lassign $e from st
                if {$from ne $src} continue
                set jn [xsearch $st jingle -ns urn:xmpp:jingle:1 -get node]
                if {$jn eq "" || [xsearch $jn -get @action] ne "transport-info"} continue
                foreach t [xsearch $jn content transport -ns urn:xmpp:jingle:transports:ice-udp:1 -gather node] {
                    if {[xsearch $t -get @ufrag] eq "" || [xsearch $t -get @pwd] eq ""} { set ok -1; break }
                    if {[xsearch $t -get @ufrag] ni [dict get $old $src]} { set fresh 1 }
                    foreach g [xsearch $t candidate -gather @generation] { if {$g > 0 && $ok == 0} { set ok 1 } }
                }
            }
            lappend form [expr {$ok == 1 && $fresh}]
        }
        unset ::vc_capture
        list [lmap e [lindex $during 0] {lindex $e 0}] [lmap e [lindex $during 1] {lindex $e 0}] $form \
            [vc_has $J <Failed>] [vc_has $R <Failed>] \
            [expr {[vc_jingle_actions c] > 0}] [expr {[vc_jingle_actions c2] > 0}] \
            [expr {[lindex $j 0] > $a + 80}] [expr {[lindex $r 0] > $b + 80}] \
            [expr {[lindex $j 1] > 0}] [expr {[lindex $r 1] > 0}] \
            [dict get [lindex [c.calls list] 0] state] [dict get [lindex [c2.calls list] 0] state]
    } -result {<Warning> <Warning> {1 1} 0 0 1 1 1 1 1 1 active active}
# -- An answer in the instant the ring is told, and media after the end ----

# The pcs the process's media backend holds open now: both clients' calls
# run on the one backend.
proc vc_open_pcs {} {
    return [dict get [::tacky::media::rtc::status $::tacky::media::native::B] peers]
}

# Romeo's host answers inside <Incoming> itself, before the propose's
# handling has returned (a scripted peer answering after 0 ms; the G06
# calls gate's peer, 2026-11-28).
proc vc_answer_at_once {} {
    oo::objdefine tacky method emit {module event args} {
        lappend ::_emitted [list $module $event {*}$args]
        if {$module eq "calls" && $event eq "<Incoming>"
                && [dict get $args -acc] eq $::test::vc::RBARE} {
            c2.calls accept -sid [dict get $args -sid]
        }
    }
}

test video-rtc-answer-in-the-instant-of-the-ring {romeo answers inside <Incoming>: the call connects both ways, nobody's call ends as answered elsewhere, and the hang-up leaves no pc open} \
    -constraints nativeMedia {*}$vc_env -body {
        set J $::test::vc::JBARE
        set R $::test::vc::RBARE
        vc_answer_at_once
        set sid [c.calls start -to $R]
        set waits [list [vc_wait {[vc_has $J <Active>] && [vc_has $R <Active>]}]]
        for {set i 0} {$i < 10} {incr i} { vc_pump }
        set r [list up [vc_has $J <Ended>] [vc_has $J <Failed>] [vc_has $R <Ended>] [vc_has $R <Failed>] \
            [vc_open_pcs] [dict get [lindex [c.calls list] 0] state] [dict get [lindex [c2.calls list] 0] state]]
        c.calls hangup -sid $sid
        lappend waits [vc_wait {[vc_has $J <Ended>] && [vc_has $R <Ended>]}]
        lappend r [list ended [vc_get $J <Ended> -outcome] [vc_get $R <Ended> -outcome] [vc_open_pcs]]
        if {0 in $waits} { lappend r [list timed-out $waits {*}[vc_diag]] }
        set r
    } -result {up 0 0 0 0 2 active active {ended ended ended 0}}

test video-rtc-no-media-after-the-call-ends-here {a call that ends here with any outcome closes its pc in that instant and terminates a session still open: romeo's call ended as answered elsewhere sends nothing more, and juliet's ends with it} \
    -constraints nativeMedia {*}$vc_env -body {
        set J $::test::vc::JBARE
        set R $::test::vc::RBARE
        vc_answer_at_once
        set sid [c.calls start -to $R]
        set waits [list [vc_wait {[vc_has $J <Active>] && [vc_has $R <Active>]}]]
        set before [vc_open_pcs]
        # An outcome whose path closes nothing itself (calls.tcl Finish):
        # the pc goes all the same, before the host hears <Ended>.
        c2.calls Finish $sid other_device
        set r [list $before [vc_open_pcs] [vc_get $R <Ended> -outcome] [c2.calls list]]
        # The session nobody had ended on the wire is terminated as the pc
        # goes, so juliet's call ends at once too rather than on her
        # consent checks' timeout, with her microphone running till then.
        lappend waits [vc_wait {[vc_has $J <Ended>] || [vc_has $J <Failed>]} 5000]
        lappend r [vc_get $J <Ended> -outcome] [vc_has $J <Failed>] [vc_open_pcs]
        if {0 in $waits} { lappend r [list timed-out $waits {*}[vc_diag]] }
        set r
    } -result {2 1 other_device {} ended 0 0}

# -- calls stats over real media (since 1.3.0) ------------------------------

# A live audio call's stats on each side, a second in: webrtc measures the
# levels (each side's null device records a tone), counts the RTP both ways
# and names the selected pair; datachannel measures neither, which
# stats leaves out.
# Juliet's ICE restart on a live call: 1 once it is over with both sides on
# new credentials and connected, else what stood in the way.
proc vc_restarts {sid} {
    set before [list [vc_ufrags c $sid] [vc_ufrags c2 $sid]]
    set from [llength $::_emitted]
    if {![c.calls RestartIce $sid]} { return "not started" }
    set ok [vc_wait {[vc_ufrags c $sid] ne [lindex $before 0] && [vc_ufrags c2 $sid] ne [lindex $before 1]
        && [dict get [c.calls stats -sid $sid] connection] eq "connected"} 5000]
    vc_settle
    set wrong {}
    foreach e [lrange $::_emitted $from end] {
        if {[lindex $e 0] eq "calls" && [lindex $e 1] in {<Warning> <Failed>}} {
            lappend wrong [dict getdef [lrange $e 2 end] -reason ""]
        }
    }
    # The path never broke, so nothing told the restart's wait it is over.
    c.calls record untimer $sid restart
    c2.calls record untimer $sid restart
    if {$ok && ![llength $wrong]} { return 1 }
    list $ok $wrong
}

# -- Camera and screen at once (issue #101; calls.tcl, "Two videos") ---------

# The width of the pictures on frame stream $name now: the camera's are 640
# wide, the synthetic screen's 1280. The first is the last one published
# before, so more than three have to come: a frozen picture is none. "" when
# too few come, gone or none where there is no stream.
set ::vc_reader {
import socket, struct, sys, time
buf, width, frames = b"", "", 0
with socket.socket(socket.AF_UNIX) as s:
    s.connect(sys.argv[1])
    end = time.monotonic() + float(sys.argv[2])
    while (left := end - time.monotonic()) > 0:
        s.settimeout(left)
        try:
            got = s.recv(1 << 20)
        except TimeoutError:
            break
        if not got:
            break
        buf += got
        while len(buf) >= 40:
            _, _, header, _, _, w, h, n = struct.unpack_from("<IHHIIIII", buf)
            if len(buf) < header + n:
                break
            width, buf, frames = w, buf[header + n:], frames + 1
print(width if frames > 3 else "")
}
proc vc_width {name {secs 1.0}} {
    if {$name eq ""} { return none }
    if {![file exists $name]} { return gone }
    set f [open |[list python3 -c $::vc_reader $name $secs 2>@1]]
    fconfigure $f -blocking 0
    set ::vc_read($f) ""
    fileevent $f readable [list apply {{f} {
        append ::vc_read($f) [read $f]
        if {[eof $f]} { fileevent $f readable {}; set ::vc_done($f) 1 }
    }} $f]
    vc_wait {[info exists ::vc_done($f)]} [expr {int($secs * 1000) + 5000}]
    fconfigure $f -blocking 1
    catch {close $f}
    set out [string trim $::vc_read($f)]
    unset -nocomplain ::vc_read($f) ::vc_done($f)
    return $out
}
# Wait until the stream's pictures are $width wide; what they are at last.
proc vc_width_is {name width} {
    for {set i 0} {$i < 12} {incr i} {
        if {[set w [vc_width $name]] eq $width} break
    }
    return $w
}
# The host of both said that it shows two videos (-media-sfu-caps twoVideos).
set vc_two_env [vc_env_of -backend-args {-media-sfu-caps twoVideos}]
# $client's record of call $sid.
proc vc_call {client sid} {
    foreach v [$client.calls.record info vars] {
        if {[string match *::Calls $v] && [dict exists [set $v] $sid]} { return [dict get [set $v] $sid] }
    }
}

# A video call up, both sides having said that they take two videos.
proc vc_both_call {} {
    set sid [c.calls start -to $::test::vc::RBARE -video 1]
    vc_wait {[vc_has $::test::vc::RBARE <Incoming>]}
    c2.calls accept -sid $sid
    vc_wait {[vc_has $::test::vc::JBARE <VideoTrack>] && [vc_has $::test::vc::RBARE <VideoTrack>]
        && [vc_has $::test::vc::JBARE <ScreenWithCamera>] && [vc_has $::test::vc::RBARE <ScreenWithCamera>]
        && [vc_has $::test::vc::JBARE <Active>] && [vc_has $::test::vc::RBARE <Active>]}
    vc_settle
    return $sid
}

test video-rtc-screen-beside-the-camera {juliet shares her screen in a video call with romeo, who takes two: he gets both pictures on streams of their own, the camera's and the screen's told apart; her camera off leaves the screen, the share's end leaves the camera, the capture gone at once; and she can share again} \
    -constraints {nativeMedia renegotiates screenCapture} {*}$vc_two_env -body {
        set J $::test::vc::JBARE
        set R $::test::vc::RBARE
        set r {}
        set ::env(TACKY_MEDIA_WEBRTC_FAKE_SCREEN) 1
        set sid [vc_both_call]
        lappend r [dict get [c.calls status -sid $sid] screen_with_camera]
        set ::vc_capture {}
        c.calls set_screen_share -sid $sid -enabled 1
        vc_wait {[dict exists [vc_row c2] peer_screen_track]}
        set cam [dict get [vc_row c2] video_track]
        set scr [dict getdef [vc_row c2] peer_screen_track ""]
        set ev [vc_event $R <ScreenShare>]
        lappend r [expr {$scr ne "" && $scr ne $cam && $scr eq [vc_key $ev -name]}] \
            [expr {[vc_key $ev -mid] eq [dict get [vc_row c2] peer_screen]}]
        lappend r [list pictures [vc_width_is $cam 640] [vc_width_is $scr 1280]]
        # What crossed: a sealed content-add marked slides, no fingerprint in
        # the clear, and its accept.
        set adds {}
        foreach x $::vc_capture {
            set jn [xsearch [lindex $x 1] jingle -ns urn:xmpp:jingle:1 -get node]
            if {$jn eq "" || ![string match content-* [xsearch $jn -get @action]]} continue
            lappend adds [list [xsearch $jn -get @action] [xsearch $jn content -get @senders] \
                [xsearch $jn content description category -get @name] [jingle_has_sealed_only_fingerprint $jn]]
        }
        unset ::vc_capture
        lappend r $adds [dict get [vc_row c2] category] [vc_get $J <VideoPreview> -source]

        # The camera alone.
        c.calls set_video -sid $sid -on 0
        vc_wait {[vc_get $R <PeerState> -video_muted] eq "1"}
        lappend r [list camera-off [vc_width $scr] [dict get [vc_row c] screen] \
            [dict get [::tacky::media::native::TestScreen] open]]
        c.calls set_video -sid $sid -on 1

        # The share's end.
        c.calls set_screen_share -sid $sid -enabled 0
        lappend r [list capture-gone [dict get [::tacky::media::native::TestScreen] open]]
        vc_wait {![dict exists [vc_row c2] peer_screen]}
        vc_settle
        lappend r [list after [vc_streams [list $scr $cam]] [vc_width_is $cam 640] \
            [vc_get $R <ScreenShare> -enabled] [vc_has $R <VideoEnded>] [dict get [vc_row c] video_muted]]

        # Again.
        c.calls set_screen_share -sid $sid -enabled 1
        vc_wait {[dict exists [vc_row c2] peer_screen_track]}
        set scr2 [dict getdef [vc_row c2] peer_screen_track ""]
        lappend r [list again [expr {$scr2 ne $scr}] [vc_width_is $scr2 1280]]
        c.calls hangup -sid $sid
        vc_wait {[vc_has $R <Ended>]}
        lappend r [::tacky::media::native::TestScreen] [vc_has $J <Failed>] [vc_has $R <Failed>] \
            [vc_has $J <Warning>] [vc_has $R <Warning>]
        set r
    } -result {1 1 1 {pictures 640 1280} {{content-add initiator slides 1} {content-accept initiator {} 1}} camera screen {camera-off 1280 1 1} {capture-gone 0} {after {gone socket} 640 0 0 0} {again 1 1280} {open 0 users 0} 0 0 0 0}

test video-rtc-both-share-at-the-same-moment {juliet and romeo press share in the same instant: the caller's content-add goes through, romeo's after it on the same pick, and each sees the other's camera and screen; an ICE restart names every content and both screens go on} \
    -constraints {nativeMedia renegotiates screenCapture} {*}$vc_two_env -body {
        set r {}
        set ::env(TACKY_MEDIA_WEBRTC_FAKE_SCREEN) 1
        set sid [vc_both_call]
        set ::vc_capture {}
        c.calls set_screen_share -sid $sid -enabled 1
        c2.calls set_screen_share -sid $sid -enabled 1
        # Both offers out before either side reads anything of the other's.
        vc_wait_local {[vc_wrote c content-add] && [vc_wrote c2 content-add]}
        vc_wait {[dict exists [vc_row c] peer_screen_track] && [dict exists [vc_row c2] peer_screen_track]}
        set ties [llength [lsearch -all -inline $::vc_capture *tie-break*]]
        unset ::vc_capture
        lappend r $ties
        foreach client {c c2} {
            lappend r [vc_width_is [dict get [vc_row $client] video_track] 640] \
                [vc_width_is [dict getdef [vc_row $client] peer_screen_track ""] 1280]
        }
        lappend r [dict get [::tacky::media::native::TestScreen] users] [vc_restarts $sid]
        foreach client {c c2} {
            lappend r [vc_width_is [dict getdef [vc_row $client] peer_screen_track ""] 1280]
        }
        c2.calls set_screen_share -sid $sid -enabled 0
        vc_wait {![dict exists [vc_row c] peer_screen]}
        vc_settle
        lappend r [vc_width_is [dict getdef [vc_row c2] peer_screen_track ""] 1280]
        c.calls hangup -sid $sid
        vc_settle
        lappend r [::tacky::media::native::TestScreen] [vc_has $::test::vc::JBARE <Failed>] \
            [vc_has $::test::vc::RBARE <Failed>] [vc_has $::test::vc::JBARE <Warning>] [vc_has $::test::vc::RBARE <Warning>]
        set r
    } -result {1 640 1280 640 1280 2 1 1280 1280 1280 {open 0 users 0} 0 0 0 0}

test video-rtc-both-stop-and-share-again {both screens off in the same instant, each side's content-remove at the other's before the offer its own end asked for, and both on again, juliet's or romeo's end first: the two ends leave one video, the camera, and every screen after it is seen} \
    -constraints {nativeMedia renegotiates screenCapture} {*}$vc_two_env -body {
        set r {}
        set ::env(TACKY_MEDIA_WEBRTC_FAKE_SCREEN) 1
        set sid [vc_both_call]
        foreach {first second} {{} {} c c2 c2 c} {
            if {$first ne ""} {
                foreach client [list $first $second] {
                    $client.calls set_screen_share -sid $sid -enabled 0
                    # Its offer is asked for now, and comes after the wire below.
                    $client.calls RenegNext $sid
                }
                vc_relay c $::test::vc::JFULL c2 $::test::vc::RBARE
                vc_relay c2 $::test::vc::RFULL c $::test::vc::JBARE
                vc_settle
                lappend r [dict size [c.calls ContentsOf $sid video]] [dict size [c2.calls ContentsOf $sid video]]
            }
            foreach client {c c2} {
                $client.calls set_screen_share -sid $sid -enabled 1
                vc_wait_local {[vc_wrote $client content-add]}
                vc_wait {[dict exists [vc_row [expr {$client eq "c" ? "c2" : "c"}]] peer_screen_track]}
                vc_settle
            }
            foreach client {c c2} {
                lappend r [vc_width_is [dict getdef [vc_row $client] peer_screen_track ""] 1280]
            }
        }
        c.calls hangup -sid $sid
        vc_settle
        lappend r [vc_get $::test::vc::JBARE <Warning> -reason] [vc_get $::test::vc::RBARE <Warning> -reason]
    } -result {1280 1280 1 1 1280 1280 1 1 1280 1280 {} {}}

test video-rtc-camera-pressed-before-its-offer {juliet presses her camera several times in a voice call before the first press has reached romeo: as the last one says, he sees her, or she is muted for him and the device is closed; and one press more turns it round} \
    -constraints {nativeMedia renegotiates screenCapture} {*}$vc_two_env -body {
        set r {}
        foreach presses {{1 0 1} {1 0} {1 0 1 0}} {
            set ::_emitted {}
            set sid [vc_audio_call]
            vc_wait {[vc_has $::test::vc::JBARE <ScreenWithCamera>] && [vc_has $::test::vc::RBARE <ScreenWithCamera>]}
            foreach on $presses { c.calls set_video -sid $sid -on $on }
            foreach on [list $on [expr {!$on}]] {
                vc_wait {[dict exists [vc_row c2] video_track]}
                vc_settle
                lappend r [list $on [dict get [vc_row c] video_muted] [dict get [vc_row c2] peer_video_muted] \
                    [dict get [vc_cam] open]]
                if {$on} { lappend r [vc_width_is [dict getdef [vc_row c2] video_track ""] 640] }
                c.calls set_video -sid $sid -on [expr {!$on}]
            }
            lappend r [vc_get $::test::vc::JBARE <Warning> -reason]
            c.calls hangup -sid $sid
            vc_settle
        }
        lappend r [vc_cam]
    } -result {{1 0 0 1} 640 {0 1 1 0} {} {0 1 1 0} {1 0 0 1} 640 {} {0 1 1 0} {1 0 0 1} 640 {} {open 0 users 0}}

test video-rtc-cameras-and-a-share-cross {a voice call in which each side does something at the same moment: juliet shares while romeo turns his camera on, then, in a second call, both turn their cameras on; every picture arrives, nobody is warned, and two cameras are one content} \
    -constraints {nativeMedia renegotiates screenCapture} {*}$vc_two_env -body {
        set r {}
        set ::env(TACKY_MEDIA_WEBRTC_FAKE_SCREEN) 1
        foreach juliet {{set_screen_share -enabled 1} {set_video -on 1}} {
            set ::_emitted {}
            set sid [vc_audio_call]
            vc_wait {[vc_has $::test::vc::JBARE <ScreenWithCamera>] && [vc_has $::test::vc::RBARE <ScreenWithCamera>]}
            c.calls {*}$juliet -sid $sid
            c2.calls set_video -sid $sid -on 1
            vc_wait_local {[vc_wrote c content-add] && [vc_wrote c2 content-add]}
            vc_wait {[dict exists [vc_row c] video_track] && ![dict get [vc_row c] peer_video_muted]
                && ([dict exists [vc_row c2] video_track] || [dict exists [vc_row c2] peer_screen_track])}
            vc_settle
            lappend r [vc_width_is [dict getdef [vc_row c] video_track ""] 640]
            if {[dict get [vc_row c] screen]} {
                lappend r [vc_width_is [dict getdef [vc_row c2] peer_screen_track ""] 1280]
            } else {
                lappend r [vc_width_is [dict getdef [vc_row c2] video_track ""] 640]
            }
            lappend r [llength [c.calls ContentsOf $sid video]] [vc_has $::test::vc::JBARE <Warning>] \
                [vc_has $::test::vc::RBARE <Warning>] [dict get [vc_row c] state]
            c.calls hangup -sid $sid
            vc_settle
        }
        lappend r [::tacky::media::native::TestScreen] [dict get [::tacky::media::native::TestCamera] users]
        set r
    } -result {640 1280 2 0 0 active 640 640 2 0 0 active {open 0 users 0} 0}

test video-rtc-screens-in-a-voice-call {a voice call: each side shares its screen, then romeo turns his camera on: his camera is a picture of its own at juliet's, beside his screen} \
    -constraints {nativeMedia renegotiates screenCapture} {*}$vc_two_env -body {
        set r {}
        set ::env(TACKY_MEDIA_WEBRTC_FAKE_SCREEN) 1
        set sid [vc_audio_call]
        vc_wait {[vc_has $::test::vc::JBARE <ScreenWithCamera>] && [vc_has $::test::vc::RBARE <ScreenWithCamera>]}
        c.calls set_screen_share -sid $sid -enabled 1
        vc_wait {[dict exists [vc_row c2] peer_screen_track]}
        c2.calls set_screen_share -sid $sid -enabled 1
        vc_wait {[dict exists [vc_row c] peer_screen_track]}
        set flags [list [dict get [vc_row c] video_local] [dict get [vc_row c] video_remote]]
        c2.calls set_video -sid $sid -on 1
        vc_wait {[dict exists [vc_row c] video_track]}
        lappend r $flags [vc_width_is [dict getdef [vc_row c] video_track ""] 640] \
            [vc_width_is [dict getdef [vc_row c] peer_screen_track ""] 1280] \
            [vc_width_is [dict getdef [vc_row c2] peer_screen_track ""] 1280] \
            [dict get [vc_row c] video_remote] [dict get [vc_row c2] video_local]
        c.calls hangup -sid $sid
        vc_settle
        lappend r [::tacky::media::native::TestScreen] [dict get [::tacky::media::native::TestCamera] users]
        set r
    } -result {{0 0} 640 1280 1280 1 1 {open 0 users 0} 0}

test video-rtc-a-peer-of-one-video {romeo's client does not say that it takes two videos: juliet's camera gives way to her screen on the one video, nothing is added and the call goes on} \
    -constraints {nativeMedia renegotiates screenCapture} {*}$vc_two_env -body {
        set r {}
        set ::env(TACKY_MEDIA_WEBRTC_FAKE_SCREEN) 1
        c2 caps removeFeature https://ns.another.im/jingle/two-videos/0
        set sid [c.calls start -to $::test::vc::RBARE -video 1]
        vc_wait {[vc_has $::test::vc::RBARE <Incoming>]}
        c2.calls accept -sid $sid
        vc_wait {[vc_has $::test::vc::RBARE <VideoTrack>] && [vc_has $::test::vc::RBARE <Active>]}
        vc_settle
        lappend r [dict get [c.calls status -sid $sid] screen_with_camera]
        c.calls set_video -sid $sid -on 1 -source screen
        c.calls set_screen_share -sid $sid -enabled 1
        vc_wait {[vc_get $::test::vc::RBARE <ScreenShare> -enabled] eq "1"}
        lappend r [vc_width_is [dict get [vc_row c2] video_track] 1280] [dict get [vc_row c2] category] \
            [dict exists [vc_row c2] peer_screen] [vc_has $::test::vc::JBARE <Renegotiated>] [dict get [vc_row c2] state]
        c.calls hangup -sid $sid
        vc_settle
        set r
    } -result {0 1280 screen 0 0 active}

test video-rtc-two-videos-unsaid {the same two clients under a host that did not say it shows two videos: neither announces it, no call has both at once, and juliet's screen comes to romeo in her camera's place, on the one video he has} \
    -constraints {nativeMedia renegotiates screenCapture} {*}$vc_env -body {
        set r {}
        set ::env(TACKY_MEDIA_WEBRTC_FAKE_SCREEN) 1
        foreach client {c c2} {
            lappend r [expr {"https://ns.another.im/jingle/two-videos/0" in [dict get [$client caps own] features]}]
        }
        set sid [c.calls start -to $::test::vc::RBARE -video 1]
        vc_wait {[vc_has $::test::vc::RBARE <Incoming>]}
        c2.calls accept -sid $sid
        vc_wait {[vc_has $::test::vc::RBARE <VideoTrack>] && [vc_has $::test::vc::RBARE <Active>]}
        vc_settle
        set ::vc_capture {}
        c.calls set_video -sid $sid -on 1 -source screen
        c.calls set_screen_share -sid $sid -enabled 1
        vc_wait {[vc_get $::test::vc::RBARE <ScreenShare> -enabled] eq "1"}
        lappend r [vc_width_is [dict get [vc_row c2] video_track] 1280] [dict get [vc_row c2] category] \
            [dict exists [vc_row c2] peer_screen] [dict get [c.calls status -sid $sid] screen_with_camera] \
            [lmap x $::vc_capture {
                set a [xsearch [lindex $x 1] jingle -ns urn:xmpp:jingle:1 -get @action]
                if {$a in {"" transport-info}} continue
                set a
            }] [llength [lsearch -all $::vc_capture *disco#info*]]
        unset ::vc_capture
        c.calls hangup -sid $sid
        vc_settle
        lappend r [::tacky::media::native::TestScreen]
        set r
    } -result {0 0 1280 screen 0 0 description-info 0 {open 0 users 0}}

# What juliet offers and answers in a call, her SDPs' lines as {kind live
# direction our-track} each, and the Jingle she writes, {action {names}}.
proc vc_lines {sdp} {
    lmap s [dict get [calls_sdp_split $sdp] sections] {
        list [dict get $s media] [expr {![dict get $s rejected]}] \
            [lsearch -inline -regexp [dict get $s lines] {^a=(sendrecv|sendonly|recvonly|inactive)$}] \
            [expr {[lsearch -glob [dict get $s lines] "a=msid:*"] >= 0}]
    }
}
proc vc_wrote_by {client} {
    set out {}
    foreach x $::vc_capture {
        if {[lindex $x 0] ne $client} continue
        set jn [xsearch [lindex $x 1] jingle -ns urn:xmpp:jingle:1 -get node]
        if {$jn eq "" || [xsearch $jn -get @action] eq "transport-info"} continue
        lappend out [list [xsearch $jn -get @action] [xsearch $jn content -gather @name] [xsearch $jn content -gather @senders]]
    }
    return $out
}

foreach {vc_way vc_result} {
    both-ways {640 {{audio 1 a=sendrecv 0} {video 1 a=sendrecv 0}} {{audio 1 a=sendrecv 0} {video 0 a=inactive 0}} {{audio 1 a=sendrecv 1} {video 1 a=sendrecv 1}} 640 {{content-accept 1 {{}}} {session-info {} {}} {content-add 2 {{}}}} 0 0}
    one-way {640 {{audio 1 a=sendrecv 0} {video 1 a=recvonly 0}} {{audio 1 a=sendrecv 0} {video 0 a=inactive 0}} {{audio 1 a=sendrecv 1} {video 1 a=sendrecv 1}} 640 {{content-accept 1 responder} {content-add 2 {{}}}} 0 0}
} {
    test video-rtc-camera-after-the-peers-video-came-and-went-$vc_way "two videos not said: in a voice call romeo adds his video ($vc_way) and takes it off, then juliet turns her camera on: a content and a line of her own beside the one that went, as before libtacky added a line of its own there (tacky-media's AddTrackWouldReuse), and romeo gets her picture" \
        -constraints {nativeMedia renegotiates} {*}$vc_env -body {
            set r {}
            set sid [vc_audio_call]
            set ::vc_capture {}
            set ::vc_one_way [expr {$vc_way eq "one-way"}]
            try {
                c2.calls set_video -sid $sid -on 1
                vc_wait {[vc_has $::test::vc::JBARE <Renegotiated>] && [vc_has $::test::vc::RBARE <Renegotiated>]}
                vc_settle
            } finally { set ::vc_one_way 0 }
            lappend r [vc_width_is [dict getdef [vc_row c] video_track ""] 640] \
                [vc_lines [dict get [vc_call c $sid] local_sdp]]
            # Taken off again, his pc and juliet's told.
            set names [lmap {n -} [c.calls ContentsOf $sid video] {set n}]
            set ::_emitted {}
            foreach {client from} [list c $::test::vc::RFULL c2 $::test::vc::JFULL] {
                $client.conn feed [j iq -type set -from $from -id gone1 {
                    j jingle -ns urn:xmpp:jingle:1 -action content-remove -sid $sid {
                        foreach n $names { j content -creator responder -name $n }
                    }
                }]
            }
            vc_wait {[vc_has $::test::vc::JBARE <Renegotiated>] && [vc_has $::test::vc::RBARE <Renegotiated>]}
            vc_settle
            lappend r [vc_lines [dict get [vc_call c $sid] local_sdp]]
            set ::_emitted {}
            c.calls set_video -sid $sid -on 1
            vc_wait {[vc_has $::test::vc::JBARE <Renegotiated>] && [vc_has $::test::vc::RBARE <Renegotiated>]}
            vc_settle
            lappend r [vc_lines [dict get [vc_call c $sid] local_sdp]] \
                [vc_width_is [dict getdef [vc_row c2] video_track ""] 640] [vc_wrote_by c]
            unset ::vc_capture
            c.calls hangup -sid $sid
            vc_settle
            lappend r [vc_has $::test::vc::JBARE <Failed>] [vc_has $::test::vc::JBARE <Warning>]
            set r
        } -result $vc_result
}
unset vc_way vc_result

test video-rtc-ice-restart-with-a-rejected-line {an ICE restart on a call whose descriptions keep a rejected video line -- an accept without video, a content-add rejected, a video removed again -- keeps the line in its place on both sides} \
    -constraints webrtcMedia {*}$vc_env -body {
        set J $::test::vc::JBARE
        set R $::test::vc::RBARE
        set r {}
        # An accept without video.
        set ::vc_audio_only 1
        try {
            set sid [c.calls start -to $R -video 1]
            vc_wait {[vc_has $R <Incoming>]}
            c2.calls accept -sid $sid
            vc_wait {[vc_has $J <Active>] && [vc_has $R <Active>]}
            vc_settle
        } finally { set ::vc_audio_only 0 }
        lappend r [list left-out [vc_restarts $sid]]
        c.calls hangup -sid $sid
        vc_settle
        # A content-add the peer takes for its own and rejects.
        set ::_emitted {}
        set sid [vc_audio_call]
        rename vc_relay vc_relay_plain
        proc vc_relay {src srcFull dst dstBare} {
            if {$src eq "c"} {
                foreach st [c.conn get_written] {
                    set jn [xsearch $st jingle -ns urn:xmpp:jingle:1 -get node]
                    if {$jn eq "" || [xsearch $jn -get @action] ne "content-add"} continue
                    c.conn feed [j iq -type result -from $::test::vc::RFULL -id [xsearch $st -get @id]]
                    c.conn feed [j iq -type set -from $::test::vc::RFULL -id rj2 {
                        j jingle -ns urn:xmpp:jingle:1 -action content-reject -sid [xsearch $jn -get @sid] {
                            foreach n [xsearch $jn content -gather @name] { j content -creator initiator -name $n }
                            j reason { j failed-application }
                        }
                    }]
                    c.conn clear
                    return
                }
            }
            vc_relay_plain $src $srcFull $dst $dstBare
        }
        try {
            c.calls set_video -sid $sid -on 1
            vc_wait {[vc_has $J <Renegotiated>]}
        } finally {
            rename vc_relay ""
            rename vc_relay_plain vc_relay
        }
        vc_settle
        lappend r [list rejected [vc_restarts $sid]]
        # A video both had, then taken away by the peer's content-remove.
        set ::_emitted {}
        c.calls set_video -sid $sid -on 1
        vc_wait {[vc_has $J <Renegotiated>] && [vc_has $R <Renegotiated>]}
        vc_settle
        set names [lmap {n -} [c.calls ContentsOf $sid video] {set n}]
        set refs [lmap n $names {list initiator $n ""}]
        set ::_emitted {}
        c2.calls OfferRemoval $sid $names
        c2.calls SendContentAction $sid content-remove $refs
        vc_wait {[vc_has $J <Renegotiated>] && [vc_has $R <Renegotiated>]}
        vc_settle
        lappend r [list removed [llength $names] [vc_restarts $sid]]
        c.calls hangup -sid $sid
        vc_settle
        set r
    } -result {{left-out 1} {rejected 1} {removed 1 1}}

test video-rtc-direct-start-sends-nothing-before-the-accept {juliet's video call started directly (calls.tcl "The direct start"), her microphone and camera open, the device ringing and trickling a candidate: a second on, not a packet has left, and the pc has not begun to connect} \
    -constraints webrtcMedia {*}$vc_env -body {
        set q [j query -ns http://jabber.org/protocol/disco#info {
            j identity -category client -type pc -name x
            foreach f [list {*}$::tacky_caps::CALL_FEATURES urn:xmpp:jingle:apps:dtls:0] { j feature -var $f }
        }]
        c.conn feed [j presence -from $::test::vc::RFULL {
            j c -ns http://jabber.org/protocol/caps -hash sha-1 -node http://example.test \
                -ver [c.caps HashDiscoQuery $q]
        }]
        c.conn feed [j iq -type result -from $::test::vc::RFULL \
            -id [xsearch [lindex [c.conn get_written] end] -get @id] { j #as-is $q }]
        set ms $::tacky_calls::DIRECT_START_MS
        set ::tacky_calls::DIRECT_START_MS 1
        c.conn clear
        try {
            set sid [c.calls start -to $::test::vc::RBARE -video 1]
            # Romeo is a device that only rings: nothing reaches his client.
            set initiate ""
            set until [expr {[clock milliseconds] + 10000}]
            while {$initiate eq "" && [clock milliseconds] < $until} {
                after 20 {set ::vc_tick 1}
                vwait ::vc_tick
                foreach w [c.conn get_written] {
                    if {[xsearch $w services -get node] ne ""} { set asked $w }
                    if {[xsearch $w jingle -get @action] eq "session-initiate"} { set initiate $w }
                }
                if {[info exists asked]} {
                    vc_answer_server c $::test::vc::JFULL $asked
                    unset asked
                    c.conn clear
                }
            }
            c.conn feed [j iq -type result -from $::test::vc::RFULL -id [xsearch $initiate -get @id]]
            set name [lindex [xsearch $initiate jingle content -gather @name] 0]
            c.conn feed [j iq -type set -from $::test::vc::RFULL -id vt1 {
                j jingle -ns urn:xmpp:jingle:1 -action transport-info -sid $sid {
                    j content -creator initiator -name $name {
                        j transport -ns urn:xmpp:jingle:transports:ice-udp:1 -ufrag defg -pwd defdefdefdefdefdefdefdef {
                            j candidate -component 1 -foundation 1 -generation 0 -id c1 -ip 127.0.0.1 \
                                -network 0 -port 40404 -priority 1 -protocol udp -type host
                        }
                    }
                }
            }]
            after 1000 {set ::vc_tick 1}
            vwait ::vc_tick
            set st [c.calls stats -sid $sid]
            set r [list [vc_has $::test::vc::JBARE <VideoPreview>] [dict get [lindex [c.calls list] 0] state] \
                [dict getdef $st connection ""] [dict getdef $st packets_sent 0] [dict getdef $st bytes_sent 0]]
            c.calls hangup -sid $sid
            set r
        } finally { set ::tacky_calls::DIRECT_START_MS $ms }
    } -result {1 proposed new 0 0}

# Whether both sides say the call's media path is $up.
proc vc_paths {sid up} {
    expr {[dict get [vc_call c $sid] media_up] == $up && [dict get [vc_call c2 $sid] media_up] == $up}
}

test video-rtc-pictures-turned-on-while-the-path-is-broken {a voice call whose UDP is gone long enough for both sides to see it: the callee's camera, the caller's screen and the caller's camera turned on meanwhile are seen once the path is back} \
    -constraints {nativeMedia webrtcMedia netem} {*}$vc_two_env -body {
        set sid [vc_audio_call]
        vc_wait {[vc_has $::test::vc::JBARE <ScreenWithCamera>] && [vc_has $::test::vc::RBARE <ScreenWithCamera>]}
        exec tc qdisc add dev lo root netem loss 100%
        try {
            vc_wait {[vc_paths $sid 0]} 15000
            c2.calls set_video -sid $sid -on 1
            c.calls set_screen_share -sid $sid -enabled 1
            vc_run 500
            c.calls set_video -sid $sid -on 1
            vc_run 1500
        } finally { exec tc qdisc del dev lo root }
        vc_wait {[vc_paths $sid 1]} 15000
        vc_wait {[dict getdef [vc_row c] video_track ""] ne "" && [dict getdef [vc_row c2] video_track ""] ne ""
            && [dict getdef [vc_row c2] peer_screen_track ""] ne ""} 15000
        vc_run 3000
        set out [list [vc_width_is [dict getdef [vc_row c] video_track ""] 640] \
            [vc_width_is [dict getdef [vc_row c2] video_track ""] 640] \
            [vc_width_is [dict getdef [vc_row c2] peer_screen_track ""] 1280]]
        c.calls hangup -sid $sid
        vc_settle
        set out
    } -result {640 640 1280}

test video-rtc-a-screen-offered-as-the-path-breaks {the callee's path is broken before the caller's: the caller's screen waits there unanswered, the caller takes it back for its ICE restart, and offers it again on the path that is back} \
    -constraints {nativeMedia webrtcMedia netem} {*}$vc_two_env -body {
        set ms $::tacky_calls::HELD_PATH_MS
        set ::tacky_calls::HELD_PATH_MS 60000
        set sid [vc_audio_call]
        vc_wait {[vc_has $::test::vc::JBARE <ScreenWithCamera>] && [vc_has $::test::vc::RBARE <ScreenWithCamera>]}
        c2.calls.record set $sid media_up 0
        exec tc qdisc add dev lo root netem loss 100%
        try {
            c.calls set_screen_share -sid $sid -enabled 1
            vc_wait {[dict get [vc_call c2 $sid] held_add] ne ""} 5000
            set out [list [expr {[dict get [vc_call c2 $sid] held_add] ne ""}]]
            vc_wait {[dict get [vc_call c $sid] ice_restarts] > 0} 15000
            vc_run 1500
            lappend out [dict get [vc_call c $sid] share] [dict get [vc_call c $sid] reneg]
        } finally {
            exec tc qdisc del dev lo root
            set ::tacky_calls::HELD_PATH_MS $ms
        }
        vc_wait {[vc_paths $sid 1]} 15000
        vc_wait {[dict getdef [vc_row c2] peer_screen_track ""] ne ""} 15000
        vc_run 3000
        lappend out [vc_width_is [dict getdef [vc_row c2] peer_screen_track ""] 1280]
        c.calls hangup -sid $sid
        vc_settle
        set out
    } -result {1 1 {} 1280}

test video-rtc-the-peer-adds-video-while-our-path-is-broken {the caller's camera comes on while the callee's path is broken for longer than a content-add waits: the callee takes it all the same, and its own camera, turned on once the path is back, is seen, as the caller's is} \
    -constraints {nativeMedia webrtcMedia netem} {*}$vc_two_env -body {
        set ms $::tacky_calls::HELD_PATH_MS
        set ::tacky_calls::HELD_PATH_MS 60000
        set sid [vc_audio_call]
        vc_wait {[vc_has $::test::vc::JBARE <ScreenWithCamera>] && [vc_has $::test::vc::RBARE <ScreenWithCamera>]}
        # The caller's camera is offered while its own path is whole.
        c2.calls.record set $sid media_up 0
        c.calls set_video -sid $sid -on 1
        vc_wait {[dict get [vc_call c2 $sid] held_add] ne ""} 5000
        exec tc qdisc add dev lo root netem loss 100%
        try {
            vc_wait {[dict getdef [c2.calls stats -sid $sid] connection ""] eq "disconnected"} 15000
            set out [list [dict get [vc_call c2 $sid] media_up]]
            c2.calls.renegotiation HeldLong $sid
            vc_wait {[dict get [vc_call c $sid] reneg] eq "" && [dict get [vc_call c2 $sid] reneg] eq ""} 5000
            vc_run 500
        } finally {
            exec tc qdisc del dev lo root
            set ::tacky_calls::HELD_PATH_MS $ms
        }
        vc_wait {[vc_paths $sid 1]} 15000
        vc_wait {[dict getdef [vc_row c2] video_track ""] ne ""} 5000
        vc_run 1000
        c2.calls set_video -sid $sid -on 1
        vc_wait {[dict getdef [vc_row c] video_track ""] ne ""} 8000
        vc_run 3000
        lappend out [vc_width_is [dict getdef [vc_row c2] video_track ""] 640] \
            [vc_width_is [dict getdef [vc_row c] video_track ""] 640]
        # Off and on again it is the same line.
        c2.calls set_video -sid $sid -on 0
        vc_run 300
        c2.calls set_video -sid $sid -on 1
        vc_run 1500
        lappend out [vc_width_is [dict getdef [vc_row c] video_track ""] 640] \
            [llength [c2.calls ContentsOf $sid video]]
        c.calls hangup -sid $sid
        vc_settle
        set out
    } -result {0 640 640 640 4}

test video-rtc-stats-of-a-live-call-both-ways {calls stats on each side of a live audio call: audio sent and heard, packets and bytes both ways, the selected pair's types, an error for a sid the account does not hold} \
    -constraints nativeMedia {*}$vc_env -body {
        set J $::test::vc::JBARE
        set R $::test::vc::RBARE
        set sid [vc_audio_call]
        # A second of audio: the levels and counters move.
        set until [expr {[clock milliseconds] + 1500}]
        while {[clock milliseconds] < $until} { vc_pump }
        set r {}
        foreach cl {c c2} {
            set st [$cl.calls stats -sid $sid]
            # On datachannel the caller meets the callee's checks before its
            # trickled host candidate, so that pair's remote side is prflx:
            # the same loopback host, learnt from the check.
            set rtype [dict getdef $st remote_candidate_type ""]
            if {[tacky_native_backend] ne "webrtc" && $rtype eq "prflx"} { set rtype host }
            set row [list [dict get $st backend] [dict get $st state] [dict getdef $st connection ""] \
                [dict getdef $st local_candidate_type ""] $rtype \
                [dict getdef $st transport ""]]
            if {[tacky_native_backend] eq "webrtc"} {
                foreach k {audio_level_sent audio_level_received} {
                    lappend row [expr {[dict getdef $st $k 0] > 0.01}]
                }
                foreach k {packets_sent packets_received bytes_sent bytes_received} {
                    lappend row [expr {[dict getdef $st $k 0] > 0}]
                }
                lappend row [expr {[dict getdef $st rtt_ms -1] >= 0}] \
                    [expr {[dict getdef $st jitter_ms -1] >= 0}] [dict getdef $st packets_lost ""]
            } else {
                lappend row {*}[lmap k {audio_level_sent packets_sent rtt_ms} {dict exists $st $k}]
            }
            lappend r $row
        }
        lappend r [catch {c.calls stats -sid tk-none} err] $err
        c.calls hangup -sid $sid
        vc_wait {[vc_has $J <Ended>] && [vc_has $R <Ended>]}
        lappend r [catch {c.calls stats -sid $sid}]
    } -result [expr {[tacky_native_backend] eq "webrtc"
        ? {{webrtc active connected host host udp 1 1 1 1 1 1 1 1 0} {webrtc active connected host host udp 1 1 1 1 1 1 1 1 0} 1 {stats: no such call tk-none} 1}
        : {{datachannel active connected host host udp 0 0 0} {datachannel active connected host host udp 0 0 0} 1 {stats: no such call tk-none} 1}}]
