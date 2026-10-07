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

set vc_env [tacky_env -mock conn -capture-emit 1 -backend-client {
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
} -extra-cleanup {::tacky::media::native::set-log-level $::vc_logsrc none; c2 destroy; ::vc_pep destroy}]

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
        set child ""
        if {[llength [dict get $st children]]} {
            set child [dict get [lindex [dict get $st children] 0] tag]
        }
        lappend ::vc_log [list $src [dict get $st tag] $child]
        $dst.conn feed $st
    }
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
        [list distinct-streams $::vc_distinct] \
        {encryption omemo undecided omemo undecided} \
        {serving socket socket socket socket} \
        {in-frame-dir 1 1 1 1} \
        {after-hangup gone gone gone gone} \
        {ended 1 out 1 in 1 1} \
        {failed 0 0}]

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

