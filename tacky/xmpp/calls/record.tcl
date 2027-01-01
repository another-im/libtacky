if 0 {
    tacky_calls_record - the record of every call under way (Calls), and the
    calls lately over (Settled).

    A call is a dict of the fields below, made here (new) and gone at its end
    (calls.tcl Cleanup). Whether a sid is a call of ours is whether it has a
    record; every late answer and timer asks that first.
}

tacky::type tacky_calls_record {
    option -client -readonly yes
    option -calls -readonly yes

    variable client
    variable calls

    # sid -> the call, by FIELDS. Read and written by the words below alone.
    variable Calls [dict create]
    # sid -> microseconds: a call this device finished (calls.tcl Finish), kept
    # for two rings, so that its propose coming again -- a stream-management
    # queue the server resends at a timeout, the archive's copy
    # (ObserveArchive) -- never rings a second time.
    variable Settled [dict create]
    # A call's fields as they are before anybody wrote one, and those of them
    # marked `kept` and `pc` in FIELDS.
    variable Blank
    variable Marked

    # Each field: its name; its value in a new call, `absent` for one that is
    # there only once written (`dict exists` on it is a question of its own);
    # the parts that write it (test_calls_record.tcl holds them to it); `kept`
    # when it outlives a direct start given up (again), after which the call is
    # as new otherwise, `pc` when it goes with the engine's peer connection
    # (emptied), or `-`; and what it says.
    typevariable FIELDS {
        {peer             ""     calls  kept "who: a bare JID until a device of theirs is known (<proceed/>, an initiate, a direct start), its full JID then; bare again when a direct start is given up"}
        {initiator        ""     {}     kept "1 for a call of ours, 0 for theirs"}
        {state            ""     {calls openings} -    "proposed, ringing, proceeded, new, connecting, active; the first by who makes the call"}
        {peer_ringing     0      {calls holdmute} kept "1 once a device of theirs said it rings"}
        {group            ""     {}     -    "the room whose group call it is a leg of (legs.tcl), or \"\""}
        {driver           ""     calls  -    "who signals the call instead of the stream (signalling.tcl), or \"\""}
        {local_sdp        ""     {calls renegotiation} -    "our last description, as the engine made it"}
        {pc               -1     peerconnection pc "the engine's peer connection, -1 for none"}
        {track            -1     peerconnection pc "the audio track in it, -1 for none"}
        {jingle           0      calls  -    "1 once there is a session: an initiate of ours made, or theirs come"}
        {accepted         0      calls  -    "1 once the peer accepted the session we started"}
        {contents         {}     {calls renegotiation} -    "name -> creator, media, senders, negotiated, removed, screen, brings (renegotiation OnlyBrings): the session's contents"}
        {local_ice        {}     calls  -    "name -> our ICE credentials now"}
        {remote_ice       {}     calls  -    "name -> theirs"}
        {remote_jingle    ""     {calls renegotiation} -    "the peer's description as the session stands, a Jingle node"}
        {restarting       0      calls  -    "an ICE restart: 1 theirs is being answered, 2 ours is asked of the engine, 3 ours is on its way, 0 none"}
        {restart_answer   ""     calls  -    "the peer's half of a restart, kept until our offer is set"}
        {restart_late     0      calls  -    "1 while a restart of ours has no answer after its wait, and the engine no offer since"}
        {followed_at      ""     calls  -    "ms: when a page of the caller's last answered the callee's restart"}
        {renewed          {}     calls  -    "ms: when we took new ICE credentials, the last RENEW_PERIOD_MS"}
        {probe            ""     calls  -    "before a restart: a number while the peer is asked whether it is there, settling once it is, over when the restart may be made, \"\" none"}
        {media_at         0      calls  -    "ms: when their media last came while the engine did not say connected"}
        {restart_heard    0      calls  -    "1 once the peer acknowledged our restart's credentials"}
        {followed         0      calls  -    "1 once the peer restarted ICE in this call, or answered a restart"}
        {pc_failed        0      calls  -    "1 while the engine says failed"}
        {broken_at        0      calls  -    "ms: when the path went, 0 while it is there"}
        {ice_restarts     0      calls  -    "restarts of ours since the path was last good"}
        {media_up         0      calls  -    "1 while the engine says connected"}
        {pending_fingerprints "" candidates - "the peer's fingerprints that came in a transport-info, before its description"}
        {held             0      holdmute kept "1 while we hold the call"}
        {audio_muted      0      holdmute kept "1 while our microphone is muted"}
        {video_muted      0      {holdmute pictures renegotiation} kept "1 while our picture is off"}
        {mute_due         {}     holdmute kept "the media muted before there was a session, for the peer to be told"}
        {peer_held        0      holdmute -  "1 while they hold it"}
        {peer_audio_muted 0      holdmute -  "1 while they say their microphone is muted"}
        {peer_video_muted 0      holdmute -  "1 while they say their picture is off"}
        {screen           0      category kept "1 when our picture is said to be a screen (XEP-0507)"}
        {peer_category    ""     category -  "camera or screen: what they say of theirs"}
        {focus            0      mixer  -    "1 when the peer mixes a conference (XEP-0298)"}
        {conference       ""     mixer  -    "that conference as told so far"}
        {video_local      0      {calls renegotiation} kept "1 when we send video, or mean to"}
        {video_remote     0      {calls legs ending renegotiation} - "1 when they send video: by their propose, then by the session"}
        {had_video        0      renegotiation kept "1 once either did, for the call's row"}
        {vtrack           -1     {peerconnection renegotiation} pc "the video track in the pc, -1 for none"}
        {vsend            0      {calls peerconnection renegotiation} pc "1 once the engine was asked to send video"}
        {vrecv            0      {peerconnection renegotiation} pc "1 once it was asked to receive it"}
        {vsource          camera {peerconnection pictures} kept "camera or screen: what our video track carries"}
        {video_track      ""     {peerconnection pictures} - "the channel of their pictures"}
        {video_preview    ""     {peerconnection pictures} - "the channel of our own"}
        {answered         0      calls  -    "1 once our session-accept went out"}
        {our_setup        ""     calls  -    "the DTLS role of that accept, active or passive"}
        {reneg            ""     {calls renegotiation} -    "the change of the session under way (calls.tcl, \"Renegotiation\"), or \"\""}
        {sdp_version      2      renegotiation -    "the origin's version in the last description we built"}
        {omemo_device     ""     {calls legs fingerprints} - "the OMEMO device they announced; the one that sealed, once a seal was opened"}
        {omemo_key        ""     {calls fingerprints} - "that device's identity key, from the first seal of the call, ours or theirs"}
        {encryption       none   fingerprints -    "none, omemo once their fingerprint was opened, clear for a leg let go unencrypted"}
        {omemo_fingerprint ""    fingerprints -    "that device's identity"}
        {omemo_trust      ""     fingerprints -    "and the trust in it"}
        {dtls_local       ""     calls  -    "our first content's DTLS fingerprint"}
        {dtls_remote      ""     fingerprints -    "theirs"}
        {dtls_local_all   {}     calls  -    "every content's of ours"}
        {dtls_remote_all  {}     fingerprints -    "every content's of theirs"}
        {sas              {}     emoji  -    "the indices of the emoji two people compare, once both sides' are known"}
        {sas_nonce        ""     emoji  kept "our nonce of the commitment"}
        {sas_peer_commit  ""     emoji  -    "the hash their <propose/> bound"}
        {sas_peer_nonce   ""     emoji  -    "their nonce"}
        {sas_committed    0      emoji  -    "1 when both sides were bound: eight emoji, not seven"}
        {sas_cert         ""     emoji  kept "the certificate made ahead of the pc, a PEM"}
        {sas_cert_fp      ""     emoji  kept "its fingerprint"}
        {sas_peer_fp      ""     emoji  -    "the fingerprint their <proceed/> bound"}
        {gateway          ""     emoji  kept "the type of gateway whose user the peer is, or \"\" (its emoji offered before its domain answered are not kept: sas_offered)"}
        {two              ""     calls  -    "1 or 0: whether they take two videos, \"\" while not known"}
        {share            0      calls pc "1 while our screen goes beside the camera"}
        {share_track      ""     calls pc "its track"}
        {share_name       ""     {calls renegotiation} pc "its content"}
        {share_parent     ""     calls  -    "the host's window its picker opens over"}
        {share_tries      0      {calls renegotiation} -    "offers of it that lost to the peer's own"}
        {share_on         1      calls  -    "0 while a hold or a mute keeps it from going"}
        {share_refused    0      calls  -    "1 once they would not take it: not offered again"}
        {screen_preview   ""     {calls pictures} pc "the channel of our own picture of it"}
        {peer_screen      ""     {calls renegotiation} pc "the content of their screen beside their camera"}
        {peer_screen_track ""    {calls pictures renegotiation} pc "its track"}
        {peer_screen_view {}     {calls pictures renegotiation} - "its channel, as <VideoTrack> says it"}
        {offering         0      {calls peerconnection pictures} - "1 while the engine owes us an offer we asked for"}
        {offer_due        0      {calls renegotiation} -    "what waits for the exchange under way: an offer of ours"}
        {video_due        ""     {pictures renegotiation} - "the same: our picture turned on, camera or screen"}
        {held_add         ""     renegotiation -    "the same: the peer's content-add; a fifth word 1 once it waited for the path long enough"}
        {removals         {}     renegotiation -    "the same: contents they took back"}
        {restart_due      0      {calls renegotiation} -    "the same: an ICE restart of ours"}
        {restart_held     {}     {calls renegotiation} -    "the same: one of theirs"}
        {direct           0      calls  -    "1 while a session started without a <proceed/> waits for its accept, 2 once they took it"}
        {direct_try       0      {}     kept "which start of ours it is; one more each time one is given up"}
        {direct_acked     0      calls  -    "1 once the initiate of a direct start was acknowledged"}
        {direct_rang      {}     calls  -    "the full JIDs that rang for the <propose/> since"}
        {direct_refused   {}     calls  kept "the full JIDs that refused one with an error"}
        {direct_proceed   ""     calls  -    "a <proceed/> that waits for that acknowledgement"}
        {answered_ts      ""     calls  -    "when media first ran, microseconds: what its length counts from"}
        {ended_ts         absent ending -    "when it ended, for a call the archive showed over"}
        {applying_accept  absent calls  -    "there while their accept is given to the engine: an error is reported once"}
        {direct_told      absent calls  -    "there once the log says what a direct start waits for"}
        {direct_wait      absent calls  -    "there while it waits for a device's features"}
        {gateway_asked    absent emoji  -    "there while their domain is asked what it is"}
        {held_rtcp        absent candidates - "candidates for RTCP alone, until they say whether they need any"}
        {invite           absent calls  -    "chat, ts, id, clear, jingle_jid of the XEP-0482 invite that rings"}
        {media_connected_at absent calls -   "when the path was up again, milliseconds"}
        {media_rx         absent calls  -    "packets of theirs counted when the path was lost"}
        {pc_opts          absent calls  -    "what a driver wants of the pc"}
        {pending_remote_candidates absent candidates - "candidates of theirs that came before the pc could take them"}
        {relay_only       absent calls  -    "1 when relays alone are used"}
        {remote_rtcp_mux  absent candidates - "1 or 0: whether they multiplex RTCP"}
        {sas_gateway      absent emoji  -    "the gateway's own emoji"}
        {sas_offered      absent emoji  -    "those, until its domain has said what it is"}
        {sibling_proceeded absent calls -    "there once another device of ours took it too"}
        {unlisted         absent openings - "there once an opening went without our device, our list not having come"}
        {unsaid           absent openings - "propose or proceed, and until when: the message of ours that waits for our own OMEMO list; nothing of the call is on the wire"}
        {parted           absent ending  -    "there once Finish is through with the peer: it was sent the session-terminate, or is owed none"}
        {over             absent ending  -    "there while its end is told: what ends it again there does nothing"}
        {warned           absent calls  -    "there once the host heard that the path was lost"}
    }

    # A call's timers, by name (timer, timed). That one is armed is itself
    # read: what its line says is so then.
    typevariable TIMERS {
        {watch "the call has this long: to be taken while it rings, then to connect"}
        {direct "nobody has answered the propose: a session is started directly"}
        {lost "the path is gone, and nobody was told yet"}
        {restart "an ICE restart runs, and waits for the path"}
        {settle "the peer answers again, and the path has a moment to come back by itself"}
        {dead "the call is interrupted, and must show media of theirs before it is active again; at its end it is over"}
        {check "their packets are looked for"}
        {two "a leg waits to hear whether they take two videos"}
        {next "what waited for an exchange to end is taken up in the next turn"}
        {reneg "our content-add waits for its answer, or, lost to theirs, for their action"}
        {held "their content-add waits for a broken path"}
        {unsaid "an opening waits for our own OMEMO list"}
        {keys* "a description waits to be sealed; each has a name of its own, two may wait at once"}
    }
    # sid -> name -> the `after` id.
    variable Timers [dict create]

    constructor {args} {
        $self configurelist $args
        set client $options(-client)
        set calls $options(-calls)
        set Blank [dict create]
        set Marked [dict create]
        foreach field $FIELDS {
            lassign $field name value - mark
            if {$value ne "absent"} { dict set Blank $name $value }
            dict lappend Marked $mark $name
        }
    }

    destructor { cancel_instance_timers $selfns }

    # Whether $sid is a call, or its field (or what is inside it) is there.
    method has {args} { dict exists $Calls {*}$args }
    # Whether $sid is a call that is not being told as over: one the host
    # ends inside <Ended> or <Failed> has ended.
    method stands {sid} { expr {[dict exists $Calls $sid] && ![dict exists $Calls $sid over]} }
    # The call, or a field of it, or what is inside that; getdef's last
    # argument stands for one that is not there.
    method get {args} { dict get $Calls {*}$args }
    method getdef {args} { dict getdef $Calls {*}$args }
    # Whether $sid can be written to. One that is over is not made again by
    # a write that comes late: half a record would pass for a call. Nobody
    # does so today: its line in a log is a fault to look for, no noise.
    method Stands {sid field} {
        if {[dict exists $Calls $sid]} { return 1 }
        jlog warn "call $sid is over: its $field not written"
        return 0
    }
    # SID FIELD ?KEY ...? VALUE; add: one more in a list.
    method set {sid field args} {
        if {[$self Stands $sid $field]} { dict set Calls $sid $field {*}$args }
        return
    }
    method add {sid field value} {
        if {![$self Stands $sid $field]} return
        set list [dict getdef $Calls $sid $field {}]
        lappend list $value
        dict set Calls $sid $field $list
    }
    method unset {sid field args} {
        if {[$self Stands $sid $field]} { dict unset Calls $sid $field {*}$args }
        return
    }
    # The calls there are: their sids, how many, all of them.
    method sids {} { dict keys $Calls }
    method count {} { dict size $Calls }
    method all {} { return $Calls }
    # The call is over, and its timers with it.
    method drop {sid} {
        foreach name [dict keys [dict getdef $Timers $sid {}]] { $self untimer $sid $name }
        dict unset Timers $sid
        dict unset Calls $sid
    }

    # CMD in MS milliseconds, under one of TIMERS' names; one armed under it
    # already gives way. The name is free again before CMD runs.
    method timer {sid name ms cmd} {
        if {![$self Stands $sid "timer $name"]} return
        $self untimer $sid $name
        dict set Timers $sid $name [tacky::clock after $ms [mymethod Rang $sid $name $cmd]]
        return
    }
    method untimer {sid name} {
        if {![dict exists $Timers $sid $name]} return
        tacky::clock after cancel [dict get $Timers $sid $name]
        dict unset Timers $sid $name
        return
    }
    method timed {sid name} { dict exists $Timers $sid $name }
    method Rang {sid name cmd} {
        dict unset Timers $sid $name
        {*}$cmd
    }

    # A call with $peer, `out` or `in`, in $state, as nobody has written to it
    # but for the fields given.
    method fresh {peer way state args} {
        set call [dict merge $Blank [list peer $peer initiator [expr {$way eq "out"}] state $state] $args]
        dict set call had_video [dict get $call video_local]
        return $call
    }

    method new {sid args} { dict set Calls $sid [$self fresh {*}$args] }

    # A direct start of $sid is given up: the call is proposed to the account
    # again, as new but for what is kept; of its timers the watch.
    method again {sid} {
        set call [dict get $Calls $sid]
        foreach name [dict keys [dict getdef $Timers $sid {}]] {
            if {$name ne "watch"} { $self untimer $sid $name }
        }
        set new $Blank
        foreach name [dict get $Marked kept] { dict set new $name [dict get $call $name] }
        dict set new peer [jid bare [dict get $call peer]]
        dict set new state proposed
        dict incr new direct_try
        dict set Calls $sid $new
    }

    # The peer connection of $sid is closed: what went with it.
    method emptied {sid} {
        foreach name [dict get $Marked pc] { dict set Calls $sid $name [dict get $Blank $name] }
    }

    # A call is over: its sid, and the old ones forgotten (Settled).
    method settle {sid} {
        set now [tacky::clock microseconds]
        set keep [expr {2 * [$calls RingMs] * 1000}]
        dict for {s at} $Settled {
            if {$now - $at > $keep} { dict unset Settled $s }
        }
        dict set Settled $sid $now
    }
    method settled {sid} { dict exists $Settled $sid }
}
# The facade's procs by their bare names.
namespace eval ::tacky_calls_record { namespace path [list ::tacky_calls {*}[namespace path]] }
