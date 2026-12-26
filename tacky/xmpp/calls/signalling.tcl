if 0 {
    tacky_calls_signalling - the stream, or a driver: how a call's words leave
    and come, and whose they are.

    The signalling seam (a driver per call)

    A call may be this module's call in every respect -- the same record,
    states, methods and events -- except that its signalling is not JMI
    and Jingle on the stream but the words of another protocol, which a
    driver translates: the Matrix VoIP module's room events with a Matrix
    user through a gateway in an encrypted chat (matrixcall.tcl, owned by
    matrix.tcl; in a chat that is not encrypted it is an ordinary call
    since 1.5.0, unless the gateway knows the events alone, matrix.tcl
    CallWay), or a mail contact's three encrypted mails (deltachatcall.tcl,
    since 1.5.0). A module that has one registers it (AddDriver) and takes
    it away when it goes. The call's `driver` names it, "" for the
    stream, and a call takes only its own kind of signalling: what comes
    on the stream can be a gateway's own words, and never moves a driven
    call (OtherWay). Every JMI message and every Jingle iq of a call
    leaves through SendJmi / SendJingle, which hand a driven call's to its
    driver, and the driver feeds synthesized JMI messages and Jingle iqs
    back through OnMessage and OnJingleIq, marked `driver_call` with its
    name so AckIq and IqError put nothing on the wire for them. A
    description the driver feeds carries the peer's SDP as it came
    (`remote_sdp`), which the handlers apply in place of jinglesdp's
    rendering once the Jingle checks passed, and our own SDP is kept on
    the call (`local_sdp`) for the driver to send as it is.

    What a driver answers (CMD is a command prefix):
      CMD Claims BARE          whether a chat's calls can be its own
      CMD Sealed BARE          whether nothing of a call may be said to
                               BARE on the stream (an encrypted chat)
      CMD NoWay BARE           why a call to BARE cannot be placed, "" when
                               it may be tried
      CMD Way BARE CB          the way of a call to BARE: {*}CB jingle,
                               {*}CB event (its own words) or {*}CB "" WHY
      CMD Holds SID            whether it holds a call the module does not
      CMD Jmi SID STANZA       a JMI message of its call
      CMD Jingle SID JINGLE CB a Jingle iq of its call; CB hears a result
      CMD GatheringDone SID    the backend has no more candidates
      CMD Refused SID COND     the module refused what it fed
      CMD SealedDomains        (optional) the domains all of whose users it
                               seals, kept for the call tier (EncryptedPeer)
}

tacky::type tacky_calls_signalling {
    option -client -readonly yes
    option -calls -readonly yes

    variable client
    variable calls
    variable record

    # NAME -> {CMD LABEL}: the drivers there are, in the order they came.
    variable Drivers {}

    # Who takes Jingle sessions that are no calls (claim), command prefixes.
    variable Claimers {}

    constructor {args} {
        $self configurelist $args
        set client $options(-client)
        set calls $options(-calls)
        set record $calls.record
    }

    destructor { cancel_instance_timers $selfns }

    # CMD (a module's instance, as it is made: jinglefile.tcl) has Jingle
    # sessions of its own: asked of each iq of a sid no call has, `CMD
    # ClaimsJingle JINGLE SID FROM`, and given its own, `CMD OnJingleIq STANZA
    # JINGLE ACTION SID FROM`. With nobody the sid is an unknown session.
    method claim {cmd} {
        if {$cmd ni $Claimers} { lappend Claimers $cmd }
    }
    method unclaim {cmd} { set Claimers [lsearch -all -inline -not -exact $Claimers $cmd] }

    # Whether a Jingle iq was one of theirs; it is read then.
    method handedOver {stanza jingle action sid from} {
        foreach cmd $Claimers {
            if {[{*}$cmd ClaimsJingle $jingle $sid $from]} {
                {*}$cmd OnJingleIq $stanza $jingle $action $sid $from
                return 1
            }
        }
        return 0
    }

    # A module's driver, under NAME (what `driver` and `driver_call` say);
    # LABEL is how its calls are called in an error's words.
    method AddDriver {name cmd {label ""}} {
        if {$label eq ""} { set label $name }
        dict set Drivers $name [list $cmd $label]
    }

    method RemoveDriver {name} { dict unset Drivers $name }

    method DriverCmd {name} { lindex [dict getdef $Drivers $name ""] 0 }

    # How the calls of driver NAME are called in an error's words.
    method DriverLabel {name} { lindex [dict get $Drivers $name] 1 }

    # The driver whose chat PEER's is, "" for none. The call tier has none.
    method PeerDriver {peer} {
        set bare [jid bare $peer]
        dict for {name d} $Drivers {
            if {![catch {{*}[lindex $d 0] Claims $bare} m] && $m == 1} { return $name }
        }
        return ""
    }

    # The driver of call SID, a command prefix; of one turned away before it
    # was a call here, whichever holds it. "" for a call of the stream.
    method DriverOf {sid} {
        if {[$record has $sid]} { return [$self DriverCmd [$record get $sid driver]] }
        dict for {name d} $Drivers {
            if {![catch {{*}[lindex $d 0] Holds $sid} held] && $held} { return [lindex $d 0] }
        }
        return ""
    }

    # Whether STANZA is of the other kind than call SID, which we hold.
    method OtherWay {sid stanza} {
        expr {[$record has $sid]
            && [$record get $sid driver] ne [dict getdef $stanza driver_call ""]}
    }

    # Whether a driver knows the chat with $peer encrypted.
    method DriverSeals {peer} {
        set bare [jid bare $peer]
        dict for {name d} $Drivers {
            if {![catch {{*}[lindex $d 0] Sealed $bare} m] && $m == 1} { return 1 }
        }
        return 0
    }

    # The domains every user of which a driver seals (a mail gateway's), for
    # the call tier's hints.
    method SealedDomains {} {
        set out {}
        dict for {name d} $Drivers {
            if {![catch {{*}[lindex $d 0] SealedDomains} list]} { lappend out {*}$list }
        }
        lsort -unique $out
    }

    # A JMI message of call SID to PEER: the stream's, or the driver's.
    method SendJmi {peer sid stanza} {
        if {[set driver [$self DriverOf $sid]] ne ""} {
            {*}$driver Jmi $sid $stanza
            return
        }
        $client write $stanza
    }

    # A Jingle iq of call SID to its peer; CB hears the answer (a driver
    # answers its call's at once, with a bare result).
    method SendJingle {sid jingle {cb ""}} {
        if {[$record has $sid] && [$record get $sid driver] ne ""} {
            {*}[$self DriverOf $sid] Jingle $sid $jingle $cb
            return
        }
        set args [list -type set -to [$record get $sid peer] -payload $jingle]
        if {$cb ne ""} { lappend args -command $cb }
        $client iq request {*}$args
    }

    # The driver's questions: our last SDP, and where a call stands.
    method LocalSdp {sid} {
        if {![$record has $sid]} { return "" }
        $record get $sid local_sdp
    }

    # {state S initiator B jingle B accepted B video B} or "" for no call.
    method DriverState {sid} {
        if {![$record has $sid]} { return "" }
        set call [$record get $sid]
        dict create state [dict get $call state] initiator [dict get $call initiator] \
            jingle [dict get $call jingle] accepted [dict get $call accepted] \
            video [expr {[dict get $call video_local] || [dict get $call video_remote]}]
    }

    # The driver ends a call without a word to the peer: another device of
    # ours took it (the caller's select_answer named another party), or
    # ours lost a glare to the peer's call.
    method ForeignEnd {sid outcome {reason ""}} {
        if {![$record has $sid]} return
        $calls Finish $sid $outcome $reason -silent 1
    }
}
# The facade's procs by their bare names.
namespace eval ::tacky_calls_signalling { namespace path [list ::tacky_calls {*}[namespace path]] }
