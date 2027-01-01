if 0 {
    tacky_calls_pagereports - what the page's media engine (the `remote`
    backend) reports of a pc, by the sid it knows it by.

    The page's reports (remote backend)
}

tacky::type tacky_calls_pagereports {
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

    method local_description {args} {
        array set opts {-sid "" -sdp "" -type ""}
        array set opts $args
        if {$opts(-type) ni {offer answer}} {
            error "local_description: -type must be offer or answer"
        }
        set pc [$self RemotePc $opts(-sid)]
        if {$pc eq ""} return
        ::tacky::media::remote::event $pc localDescription \
            sdp $opts(-sdp) sdpType $opts(-type)
        return
    }

    method local_candidate {args} {
        array set opts {-sid "" -candidate "" -mid ""}
        array set opts $args
        set pc [$self RemotePc $opts(-sid)]
        if {$pc eq ""} return
        ::tacky::media::remote::event $pc iceCandidate \
            candidate $opts(-candidate) mid $opts(-mid)
        return
    }

    method media_state {args} {
        array set opts {-sid "" -state ""}
        array set opts $args
        set pc [$self RemotePc $opts(-sid)]
        if {$pc eq ""} return
        ::tacky::media::remote::event $pc connectionState state $opts(-state)
        return
    }

    # The peer's media arrives, though the page's pc does not say connected
    # (since 1.5-rc10): its getStats counted more packets than a moment ago.
    method media_received {args} {
        array set opts {-sid ""}
        array set opts $args
        if {[$self RemotePc $opts(-sid)] eq ""} return
        $calls MediaArrived $opts(-sid)
        return
    }

    method media_failed {args} {
        array set opts {-sid "" -reason ""}
        array set opts $args
        set pc [$self RemotePc $opts(-sid)]
        if {$pc eq ""} return
        ::tacky::media::remote::event $pc error reason $opts(-reason)
        return
    }

    # A track the page's pc receives (since 1.3.0): an SFU subscriber's,
    # each one, whose owner (matrixrtc.tcl) learns whose it is and shows
    # the page's track id as that participant's stream.
    method media_track {args} {
        array set opts {-sid "" -track "" -kind "" -mid ""}
        array set opts $args
        if {$opts(-track) eq "" || $opts(-kind) ni {audio video}} {
            error "media_track: -track and -kind audio|video required"
        }
        set pc [$self RemotePc $opts(-sid)]
        if {$pc eq ""} return
        ::tacky::media::remote::event $pc track \
            track $opts(-track) kind $opts(-kind) mid $opts(-mid)
        return
    }

    # The page's pc's audio levels (since 1.3.0, optional): kept by
    # tacky::media for its audioLevel, a group call's speaking indicator.
    method audio_level {args} {
        array set opts {-sid "" -local -1 -remote -1}
        array set opts $args
        set pc [$self RemotePc $opts(-sid)]
        if {$pc eq ""} return
        ::tacky::media::remote::event $pc audioLevel \
            local $opts(-local) remote $opts(-remote)
        return
    }

    # The data channel's three reports: a file transfer's
    # pc reports through here too, since the page knows a pc by its sid.
    method data_state {args} {
        array set opts {-sid "" -state ""}
        array set opts $args
        set pc [$self RemotePc $opts(-sid)]
        if {$pc eq ""} return
        ::tacky::media::remote::event $pc dataState state $opts(-state)
        return
    }

    method data_message {args} {
        array set opts {-sid "" -b64 ""}
        array set opts $args
        set pc [$self RemotePc $opts(-sid)]
        if {$pc eq ""} return
        ::tacky::media::remote::event $pc dataMessage b64 $opts(-b64)
        return
    }

    method data_low {args} {
        array set opts {-sid ""}
        array set opts $args
        set pc [$self RemotePc $opts(-sid)]
        if {$pc eq ""} return
        ::tacky::media::remote::event $pc dataLow
        return
    }

    # A frame cryptor's state on the page (since 1.3.0, media_remote.tcl):
    # the backend finds the pc by its sid, since a cryptor may run on a pc
    # that is not a call's.
    method frame_state {args} {
        array set opts {-sid "" -track "" -participant "" -state ""}
        array set opts $args
        if {![$calls can pageReports]} return
        ::tacky::media::remote::frame_report $opts(-sid) $opts(-track) \
            $opts(-participant) $opts(-state)
        return
    }

    # The pc a page's report is for, or "" when it does not count: no such
    # call, no pc asked for yet, or a backend that is not the page's.
    method RemotePc {sid} {
        if {![$calls can pageReports]} { return "" }
        if {![$record has $sid]} {
            # A file transfer's pc reports through these same four methods
            # (the page knows a pc by its sid alone), as a MatrixRTC call's
            # two and a voice channel's two: whose sid it is says so
            # (ask.tcl). The call tier has none of them.
            return [$client ask of pcOf $sid]
        }
        set pc [$record get $sid pc]
        if {$pc eq -1} { return "" }
        return $pc
    }
}
# The facade's procs by their bare names.
namespace eval ::tacky_calls_pagereports { namespace path [list ::tacky_calls {*}[namespace path]] }
