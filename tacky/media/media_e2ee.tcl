# Frame E2EE for one call over whatever the media backend offers, in
# LiveKit's frame format (HKDF salt "LKFrameEncryptionKey", per-participant
# key rings, the IV and key-index trailer), since 1.3.0. The caller owns the
# key policy -- which key, when, to whom -- and tells this layer what it
# decided; this layer puts the keys where the frames are:
#
#   transform  the backend passes every frame through a C function
#              (tacky::media's frameTransform: the native backends, a host
#              app or page that can call it). The library's own cryptor
#              does the work, keys never leave the process. The caller
#              hands that cryptor in as -cryptor, a command prefix taking
#                set_key P I KEY | use_key P I | ratchet P I | sif TRAILER |
#                bind PC TRACK P send|recv | unbind PC TRACK | transform
#                (-> {fn ctx}, decimal addresses) | close
#   cryptor    the backend's own stack has a cryptor in that format
#              (tacky::media's frameCryptor: a host app's RTCFrameCryptor,
#              the page's e2ee worker) and takes the keys over the media
#              API's key ring verbs
#
# A backend with both runs transform (when a -cryptor was given); one with
# neither cannot carry an encrypted call: open answers "" and opens
# nothing, and the caller warns and refuses (or runs the call in the clear
# where its protocol allows).
#
#   ::tacky::media::e2ee::mode ?-cryptor PREFIX?
#       -> transform, cryptor or "": what open would run on the open backend
#   ::tacky::media::e2ee::open S -self ID ?-cryptor PREFIX? ?-on-state CMD?
#                               ?-ratchet-window N? ?-failure-tolerance N?
#                               ?-key-ring-size N? ?-opt v ...?
#       -> the mode, "" for none. S names the call. -self is our own
#          participant id (our senders' frames are keyed under it).
#          -on-state is called as CMD S PARTICIPANT STATE when a
#          participant's frames go bad (decryptionFailed, missingKey) or
#          come back (ok): the caller's policy asks for the key again. The
#          other options reach openKeyRing (the page's needs -emit)
#   ::tacky::media::e2ee::bind S PC TRACK -direction send|recv ?-participant ID? ?-mid M?
#       -> PC's sender of our TRACK (send, ID ours: -self by default) or the receiver of
#          the peer's TRACK (recv) runs through S's keys as ID's frames
#   ::tacky::media::e2ee::attach S PC
#       -> (transform) PC's frames through S's transform before any track is
#          bound, so a receiver's comes through it from its first frame
#   ::tacky::media::e2ee::unbind S PC TRACK
#       -> that track's frames pass unchanged (a track going away)
#   ::tacky::media::e2ee::set_key S PARTICIPANT INDEX KEY   ;# 32 bytes
#   ::tacky::media::e2ee::use_key S PARTICIPANT INDEX
#       -> PARTICIPANT's frames are encrypted under INDEX from now on
#   ::tacky::media::e2ee::ratchet S PARTICIPANT INDEX
#   ::tacky::media::e2ee::sif S TRAILER
#   ::tacky::media::e2ee::frame_state S EV
#       -> a pc event the caller got (type frameCryptorState); filed per
#          participant, and -on-state told of a change for the worse or back
#   ::tacky::media::e2ee::status S
#       -> participant -> its last state (ok once a frame decrypted)
#   ::tacky::media::e2ee::close S        ;# keys gone, cryptors off; twice is harmless.
#       In transform mode on the host backend the cryptor's close (its
#       contexts released, its keys freed) waits for the app's
#       frameTransformOff of every hook it had (media_host.tcl)
#   ::tacky::media::e2ee::sessions       -> the calls open

package provide tacky::media::e2ee 0.1

package require tacky::media

namespace eval ::tacky::media::e2ee {
    # S -> dict: mode self cryptor onstate ring bound {pc -> {track ...}}
    #            states {participant -> state} transformed {pc ...}
    variable Session
    array set Session {}

    # The states that mean a participant's frames cannot be read now.
    variable BAD {decryptionFailed missingKey}
}

proc ::tacky::media::e2ee::mode {args} {
    set opts [dict merge {-cryptor ""} $args]
    if {[::tacky::media backend] eq ""} { return "" }
    if {[dict get $opts -cryptor] ne ""
            && [::tacky::media capability frameTransform]} {
        return transform
    }
    if {[::tacky::media capability frameCryptor]} { return cryptor }
    return ""
}

proc ::tacky::media::e2ee::open {s args} {
    variable Session
    if {[info exists Session($s)]} { error "frame e2ee: $s is open" }
    set opts [dict merge {-self "" -cryptor "" -on-state ""} $args]
    if {[dict get $opts -self] eq ""} { error "frame e2ee: -self required" }
    set mode [mode -cryptor [dict get $opts -cryptor]]
    if {$mode eq ""} { return "" }
    set ring ""
    if {$mode eq "cryptor"} {
        set ring "e2ee:$s"
        ::tacky::media openKeyRing $ring {*}[dict remove $opts -self -cryptor -on-state]
    }
    set Session($s) [dict create mode $mode self [dict get $opts -self] \
        cryptor [dict get $opts -cryptor] onstate [dict get $opts -on-state] \
        ring $ring bound {} states {} bad {} transformed {}]
    return $mode
}

proc ::tacky::media::e2ee::sessions {} {
    variable Session
    return [lsort [array names Session]]
}

proc ::tacky::media::e2ee::Get {s} {
    variable Session
    if {![info exists Session($s)]} { error "frame e2ee: no call $s" }
    return $Session($s)
}

proc ::tacky::media::e2ee::bind {s pc track args} {
    variable Session
    set sess [Get $s]
    set opts [dict merge {-participant "" -direction "" -mid ""} $args]
    set who [dict get $opts -participant]
    set dir [dict get $opts -direction]
    if {$dir ni {send recv}} { error "frame e2ee bind: -direction must be send or recv" }
    if {$who eq "" && $dir eq "send"} { set who [dict get $sess self] }
    if {$who eq ""} { error "frame e2ee bind: -participant required" }
    if {[dict get $sess mode] eq "transform"} {
        set cryptor [dict get $sess cryptor]
        # The frames go through the cryptor once per pc; the cryptor files
        # each track under its participant.
        if {$pc ni [dict get $sess transformed]} {
            lassign [{*}$cryptor transform] fn ctx
            ::tacky::media setFrameTransform $pc -fn $fn -ctx $ctx
            dict lappend Session($s) transformed $pc
        }
        {*}$cryptor bind $pc $track $who $dir
    } else {
        ::tacky::media setFrameCryptor $pc $track -ring [dict get $sess ring] \
            -participant $who -direction $dir -mid [dict get $opts -mid] -enabled 1
    }
    dict set Session($s) bound $pc $track [list $who $dir [dict get $opts -mid]]
    return
}

# PC's frames through S's transform from now on, before any track of it is
# bound (since 1.3.0-rc7): an SFU subscriber's, so the page attaches its
# RTCRtpScriptTransform to each receiver as the receiver comes -- Chromium
# runs none set on an audio receiver whose frames already flow (lane CE).
# Nothing in cryptor mode, where each track is its own.
proc ::tacky::media::e2ee::attach {s pc} {
    variable Session
    set sess [Get $s]
    if {[dict get $sess mode] ne "transform" || $pc in [dict get $sess transformed]} return
    lassign [{*}[dict get $sess cryptor] transform] fn ctx
    ::tacky::media setFrameTransform $pc -fn $fn -ctx $ctx
    dict lappend Session($s) transformed $pc
    return
}

proc ::tacky::media::e2ee::unbind {s pc track} {
    variable Session
    set sess [Get $s]
    if {![dict exists $sess bound $pc $track]} return
    lassign [dict get $sess bound $pc $track] who dir mid
    dict unset Session($s) bound $pc $track
    if {[dict get $sess mode] eq "transform"} {
        {*}[dict get $sess cryptor] unbind $pc $track
    } else {
        catch {::tacky::media setFrameCryptor $pc $track -ring [dict get $sess ring] \
            -participant $who -direction $dir -mid $mid -enabled 0}
    }
    return
}

proc ::tacky::media::e2ee::set_key {s participant index key} {
    set sess [Get $s]
    if {[dict get $sess mode] eq "transform"} {
        {*}[dict get $sess cryptor] set_key $participant $index $key
    } else {
        ::tacky::media setFrameKey [dict get $sess ring] \
            -participant $participant -index $index -key $key
    }
    return
}

proc ::tacky::media::e2ee::use_key {s participant index} {
    set sess [Get $s]
    if {[dict get $sess mode] eq "transform"} {
        {*}[dict get $sess cryptor] use_key $participant $index
    } else {
        ::tacky::media setFrameKeyIndex [dict get $sess ring] \
            -participant $participant -index $index
    }
    return
}

proc ::tacky::media::e2ee::ratchet {s participant index} {
    set sess [Get $s]
    if {[dict get $sess mode] eq "transform"} {
        {*}[dict get $sess cryptor] ratchet $participant $index
    } else {
        ::tacky::media ratchetFrameKey [dict get $sess ring] \
            -participant $participant -index $index
    }
    return
}

proc ::tacky::media::e2ee::sif {s trailer} {
    set sess [Get $s]
    if {[dict get $sess mode] eq "transform"} {
        {*}[dict get $sess cryptor] sif $trailer
    } else {
        ::tacky::media setSifTrailer [dict get $sess ring] -trailer $trailer
    }
    return
}

# A participant's state is its receivers' last word (our own: our senders').
# The caller hears of the edges only: into a state that means its frames
# cannot be read, and back to ok, so a stream of failures is one call.
proc ::tacky::media::e2ee::frame_state {s ev} {
    variable Session
    variable BAD
    if {![info exists Session($s)]} return
    if {![dict exists $ev type] || [dict get $ev type] ne "frameCryptorState"} return
    foreach key {participant state} {
        if {![dict exists $ev $key]} return
    }
    set who [dict get $ev participant]
    set state [dict get $ev state]
    dict set Session($s) states $who $state
    # Bad from a failure until the next ok; keyRatcheted and new between
    # change nothing.
    set wasBad [expr {[dict exists $Session($s) bad $who]}]
    if {$state in $BAD} {
        dict set Session($s) bad $who 1
        set edge [expr {!$wasBad}]
    } elseif {$state eq "ok"} {
        dict unset Session($s) bad $who
        set edge $wasBad
    } else {
        set edge 0
    }
    set cb [dict get $Session($s) onstate]
    if {$edge && $cb ne ""} {
        uplevel #0 [list {*}$cb $s $who $state]
    }
    return
}

proc ::tacky::media::e2ee::status {s} {
    return [dict get [Get $s] states]
}

proc ::tacky::media::e2ee::close {s} {
    variable Session
    if {![info exists Session($s)]} return
    set sess $Session($s)
    unset Session($s)
    if {[dict get $sess mode] eq "transform"} {
        foreach pc [dict get $sess transformed] {
            catch {::tacky::media setFrameTransform $pc -fn 0 -ctx 0}
        }
        # The cryptor's close releases the contexts the hooks were given.
        # A native backend calls a hook no more once it is cleared or its
        # pc closed; the host app's media thread may still be inside one
        # when the command reaches it, so the release waits for its
        # frameTransformOff of each (media_host.tcl WhenUnhooked). The
        # page's frames run only under a context still held (livekit.c
        # live_ctx), so its release is at once.
        set release [list {*}[dict get $sess cryptor] close]
        if {[::tacky::media backend] eq "host"} {
            ::tacky::media::host::WhenUnhooked [dict get $sess transformed] [list catch $release]
        } else {
            catch {{*}$release}
        }
    } else {
        dict for {pc tracks} [dict get $sess bound] {
            dict for {track how} $tracks {
                lassign $how who dir mid
                catch {::tacky::media setFrameCryptor $pc $track \
                    -ring [dict get $sess ring] -participant $who \
                    -direction $dir -mid $mid -enabled 0}
            }
        }
        ::tacky::media closeKeyRing [dict get $sess ring]
    }
    return
}
