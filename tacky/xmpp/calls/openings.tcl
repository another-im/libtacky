if 0 {
    tacky_calls_openings - the two messages that open a call, our <propose/>
    and our <proceed/>, and their wait for our own OMEMO device list.

    Both name our OMEMO device (OwnOmemoDevice), and a fresh stream has our
    list still to read, a first sign-in our device still to put on it: gone
    without it, the peer sealed nothing for us, or got from us an answer it
    had to refuse, and the call ended for want of a seal. So one asked for in
    that moment waits for the list, OWN_LIST_WAIT_MS of a stream that is up at
    most, and then goes with what is known (`unlisted`, for the reason told if
    the call ends by it: OpenFingerprints). A server that never lists us (no
    PEP) is waited for once a stream.

    Nothing of such a call is on the wire: a new stream does not end it
    (anew), hung up it is declined as the ring it is to everybody else
    (AnswerUnsaid) or, a call of ours, gone without a word (RetractProposed),
    and another device of ours may still take it.
}

tacky::type tacky_calls_openings {
    option -client -readonly yes
    option -calls -readonly yes

    variable client
    variable calls
    variable record

    # The wait ran out once on this stream.
    variable ListGivenUp 0

    constructor {args} {
        $self configurelist $args
        set client $options(-client)
        set calls $options(-calls)
        set record $calls.record
    }

    destructor { cancel_instance_timers $selfns }

    # ACTION, propose or proceed, for call $sid: now, or once our device is
    # listed.
    method SendOpening {sid action} {
        if {[$record get $sid driver] eq "" && !$ListGivenUp && [$self Unlisted]
                && [{*}[$calls tier sealer] usable [jid bare [$record get $sid peer]]]} {
            $self Await $sid $action
        } else {
            $self WriteOpening $sid $action
        }
    }

    # Whether our device is still to come onto our list on this stream.
    method Unlisted {} {
        set omemo [$calls tier sealer]
        expr {$omemo ne "" && [{*}$omemo awaitsListing]}
    }

    method Await {sid action {until ""}} {
        if {$until eq ""} { set until [expr {[tacky::clock milliseconds] + $::tacky_calls::OWN_LIST_WAIT_MS}] }
        $record set $sid unsaid [list $action $until]
        $record timer $sid unsaid $::tacky_calls::OWN_LIST_POLL_MS [mymethod Look $sid]
    }

    # The timer's: `unsaid` is there, for it goes only behind an untimer.
    method Look {sid} {
        lassign [$record get $sid unsaid] action until
        if {![catch {$client conn state} state] && $state ne "connected"} {
            # Said once a stream is up again.
            $self Await $sid $action
        } elseif {[$self Unlisted] && [tacky::clock milliseconds] < $until} {
            $self Await $sid $action $until
        } else {
            $self Say $sid
        }
    }

    method WriteOpening {sid action} {
        set peer [$record get $sid peer]
        if {$action eq "propose"} {
            $calls SendJmi $peer $sid \
                [$calls BuildJmiMessage $peer propose $sid 1 [$record get $sid video_local]]
            $calls ArmDirectStart $sid
        } else {
            $calls SendJmi $peer $sid [$calls BuildJmiMessage $peer proceed $sid 0]
        }
    }

    # What $sid opens with goes now, unless the call went on without it.
    method Say {sid} {
        set action [$self DropUnsaid $sid]
        if {$action eq "" || [$record get $sid state] ne
                [expr {$action eq "propose" ? "proposed" : "proceeded"}]} return
        if {[$self Unlisted]} {
            set ListGivenUp 1
            $record set $sid unlisted 1
        }
        $self WriteOpening $sid $action
    }

    # Our list may be read (omemo:<SelfReady>).
    method SayOpenings {args} {
        set waiting [lmap sid [$record sids] { if {![$record has $sid unsaid]} continue; set sid }]
        if {![llength $waiting] || [$self Unlisted]} return
        foreach sid $waiting { $self Say $sid }
    }

    # A fresh stream: what waits starts its wait anew. Whether $sid waits.
    method anew {} { set ListGivenUp 0 }
    method waitsOn {sid} {
        if {![$record has $sid unsaid]} { return 0 }
        $self Await $sid [lindex [$record get $sid unsaid] 0]
        return 1
    }

    # $sid waits no more: what it waited to say, "" for one that did not wait
    # or is over.
    method DropUnsaid {sid} {
        if {![$record has $sid unsaid]} { return "" }
        set action [lindex [$record get $sid unsaid] 0]
        $record untimer $sid unsaid
        $record unset $sid unsaid
        return $action
    }

    # Call $sid, whose <proceed/> was never sent, is ended by the user or
    # taken by another device of ours: it rings, for all anybody knows, and
    # ends as one that does.
    method AnswerUnsaid {sid} {
        if {[lindex [$record getdef $sid unsaid {}] 0] ne "proceed"} return
        $self DropUnsaid $sid
        if {[$record get $sid state] eq "proceeded"} { $record set $sid state ringing }
    }
}
# The facade's procs by their bare names.
namespace eval ::tacky_calls_openings { namespace path [list ::tacky_calls {*}[namespace path]] }
