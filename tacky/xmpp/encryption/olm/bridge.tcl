if 0 {
    tacky_matrix_bridge - whoever joins Megolm's chats to another network:
    the module `matrix`'s part `bridge`.

    The encryption works between XMPP accounts and knows no other network.
    A gateway's module enrols here, one at most, and is asked the questions
    of the table VERBS in the encryption's words; no other part holds the
    handle or knows who answers.

    The rule, that of client/ask.tcl: neither silence nor a failure may mean
    "in the clear". Silence (nobody enrolled: a build with no such module)
    is the verb's `none`; a failure (an error, an answer that is no answer)
    is its `failed`, logged once a verb.

        enrol CMD     CMD answers from now on: {*}CMD VERB ARG ..
        leave         nobody does
        claims JID    whose the chat or the user of JID is: 1 the bridge's,
                      0 one between XMPP accounts, `wait` when it cannot be
                      said (now). Each asker says what `wait` is to it, and
                      none sends or files anything as XMPP's own on it. A
                      chat whose room's row is of XMPP accounts is not in
                      doubt, whatever fails
        userOf JID    {USER BY}: the user id of JID (megolm-0 §1.1), "" for
                      none, and how he is reached: `own`, his server, or
                      `gateway`, the bridge's; {"" ""} when `claims` cannot
                      say
        jidOf USER    where the bridge would reach a user met nowhere, "" for
                      nowhere
        shut CHAT     why nothing goes to a chat of which `claims` says no
                      more than `wait`, for the host; "" for no word of its own
        from STANZA   whether an event's stanza is the bridge's: 1, 0, `wait`
                      (then it is neither taken nor read as XMPP's own)
        domains       the domains whose chats are the bridge's
        domain        the account's own gateway's, "" for none
        present       whether there is one
        roomFacts CHAT CMD   the facts of a chat of the bridge's, asked: they
                      come by RoomTaken, and CMD hears {ok ROOM} | {missing}
                      | {error WHY}
        begins CHAT   whether our first message begins, encrypted, a chat the
                      bridge knows no room of
        begin CHAT CMD       it does; or an existing one is made encrypted
        callEvent CHAT ROOM FACTS TYPE CONTENT STANZA CTX
                      an event of a call through the bridge, opened
        callKey USER DEVICE CONTENT   a call's media key, out of Olm, that no
                      call between XMPP accounts takes
        sent STANZA   {OID EVENT ROOM} for the bridge's word that a stanza of
                      this account's is an event now, {} for none of its
        eventId OID CMD      the event id of our stanza OID: CMD hears
                      {ok EVENT} | {error WHY}
        takeBack CHAT EVENT CMD   an event of ours taken back; CMD hears
                      {ok ""} | {error WHY}
        fileOut URL CMD    the address a chat of the bridge's names the file
                      by that is up at URL: CMD hears {ok ADDRESS} | {error
                      WHY}
        fileIn ADDRESS CMD   where the file of such an address is: {ok {URL
                      SIZE}} (0 for a size not said) | {error WHY}
        sendPlain CHAT JOB   a message, a place's words or an event goes to an
                      unencrypted chat of the bridge's as it is: 1 when it is
                      on the wire. Asked behind the queue's one gate (Plain)
        authorOf CHAT FROM NICK   the user id of who wrote in a chat of the
                      bridge's, by the address and the nick it came under;
                      "" for nobody it knows
        mayRedact ROOM USER ASKED   whether a room of the bridge's lets USER
                      take another's event back: 1, 0, or `ask` while its
                      facts are to be asked first (ASKED 0)
        plainEvent CHAT ROOM FACTS STANZA CTX   an event of the bridge's in
                      the clear: the message it is, or "" for what is no line
        keyFiled ROOM SESSION, keyWanted ROOM SESSION   an inbound session is
                      here; a line waits for one
        sealedTs, sealedNode, sealedTake TS NODE        what the bridge keeps
                      in the entry of the cross-signing seeds: its stamp, its
                      element, one that came. With nobody enrolled the entry
                      is kept as it came, for a build that has one (`kept`)
        start, advertise     the session is up with Megolm just turned on; the
                      caps are being said
        backup VERB ARG ..   the key backup's verbs, their errors the host's

    What the bridge calls here, on the facade: Settled, Rebind, RoomTaken,
    Stale, SessionEnd, EmitState; AskedAt, RoomOf, RoomJids.
}

tacky::type tacky_matrix_bridge {
    option -client -readonly yes
    option -matrix -readonly yes

    # verb -> {none ANSWER failed ANSWER}. `none ask`: the part's own method
    # Alone<Verb>. `told`: the CMD the question ends with hears {error WHY}.
    # `failed error`: the question fails, and its asker does nothing.
    typevariable VERBS {
        claims {none ask failed wait}
        userOf {none "" failed ""}
        jidOf  {none "" failed ""}
        shut   {none "" failed ""}
        from   {none 0 failed wait}
        domains {none "" failed ""}
        domain  {none "" failed ""}
        present {none 0 failed 0}
        roomFacts {none told failed told}
        begin     {none told failed told}
        begins    {none 0 failed 1}
        callEvent {none "" failed ""}
        callKey   {none "" failed ""}
        sent      {none "" failed ""}
        eventId   {none told failed told}
        takeBack  {none told failed told}
        fileOut   {none told failed told}
        fileIn    {none told failed told}
        sendPlain {none 0 failed 0}
        authorOf {none "" failed ""}
        mayRedact {none 0 failed 0}
        plainEvent {none "" failed error}
        keyFiled  {none "" failed ""}
        keyWanted {none "" failed ""}
        sealedTs   {none ask failed 0}
        sealedNode {none ask failed error}
        sealedTake {none ask failed error}
        start     {none "" failed ""}
        advertise {none "" failed ""}
    }

    # The facade (matrix.tcl).
    variable matrix
    # The one enrolled, "" for nobody.
    variable Cmd ""
    # verb -> 1: its failure is logged.
    variable Logged {}

    constructor args {
        $self configurelist $args
        set matrix $options(-matrix)
    }

    method enrol {cmd} {
        if {$Cmd ne ""} { return -code error -errorcode {MATRIX BRIDGE} "a bridge is enrolled already" }
        set Cmd $cmd
    }
    method leave {} { set Cmd "" }

    method claims {jid} {
        set is [$self Ask claims $jid]
        if {$is ni {0 1 wait}} { set is [$self Failed claims "the answer \"$is\""] }
        $self InDoubt $is $jid
    }

    method userOf {jid} {
        switch -- [$self claims $jid] {
            0 { return [list [::tacky::xmpp::megolm::user_id $jid] own] }
            1 { return [list [$self Ask userOf $jid] gateway] }
        }
        list "" ""
    }
    method jidOf {user} { $self Ask jidOf $user }

    method from {stanza} {
        set is [$self Ask from $stanza]
        if {$is eq "1"} { return 1 }
        $self InDoubt $is [$matrix ChatOfStanza $stanza]
    }
    # What is kept of JID's chat decides where the bridge says that it is not
    # its own (0), or nothing: a room of XMPP accounts is XMPP's; one that
    # went through a bridge is not, whoever serves its domain now.
    method InDoubt {is jid} {
        if {$is eq "wait" && [$self IsOurRoom $jid]} { return 0 }
        if {$is eq "0" && [$self WasBridged $jid]} { return wait }
        return $is
    }
    method shut {chat} { $self Ask shut $chat }
    method domains {} { $self Ask domains }
    method domain {} { $self Ask domain }
    method present {} { $self Ask present }
    method roomFacts {chat cmd} { $self Ask roomFacts $chat $cmd }
    method begin {chat cmd} { $self Ask begin $chat $cmd }
    method begins {chat} { $self Ask begins $chat }
    method callEvent {args} { $self Ask callEvent {*}$args }
    method callKey {user dev content} { $self Ask callKey $user $dev $content }
    method sent {stanza} { $self Ask sent $stanza }
    method eventId {oid cmd} { $self Ask eventId $oid $cmd }
    method takeBack {chat evid cmd} { $self Ask takeBack $chat $evid $cmd }
    method fileOut {url cmd} { $self Ask fileOut $url $cmd }
    method fileIn {address cmd} { $self Ask fileIn $address $cmd }
    method sendPlain {chat job} { $self Ask sendPlain $chat $job }
    method authorOf {chat from nick} { $self Ask authorOf $chat $from $nick }
    method mayRedact {room user asked} { $self Ask mayRedact $room $user $asked }
    method plainEvent {chat room f stanza ctx} { $self Ask plainEvent $chat $room $f $stanza $ctx }
    method keyFiled {room sid} { $self Ask keyFiled $room $sid }
    method keyWanted {room sid} { $self Ask keyWanted $room $sid }
    method sealedTs {} { $self Ask sealedTs }
    method sealedNode {} { $self Ask sealedNode }
    method sealedTake {ts node} { $self Ask sealedTake $ts $node }
    method start {} { $self Ask start }
    method advertise {} { $self Ask advertise }
    method backup {args} {
        if {$Cmd eq ""} { return -code error -errorcode {TACKY NOT_BUILT matrixgateway} "this build has no Matrix gateway" }
        {*}$Cmd backup {*}$args
    }

    method Ask {verb args} {
        if {$Cmd eq ""} {
            set none [dict get $VERBS $verb none]
            if {$none eq "ask"} { return [$self Alone[string totitle $verb] {*}$args] }
            if {$none eq "told"} { {*}[lindex $args end] error "no gateway serves the chat"; return }
            return $none
        }
        if {![catch {{*}$Cmd $verb {*}$args} answer]} { return $answer }
        set failed [$self Failed $verb $answer]
        if {$failed eq "told"} { {*}[lindex $args end] error $answer; return }
        if {$failed eq "error"} { return -code error -errorcode [list MATRIX BRIDGE $verb] $answer }
        return $failed
    }
    method Failed {verb why} {
        if {![dict exists $Logged $verb]} {
            dict set Logged $verb 1
            jlog warn "matrix: the bridge did not answer `$verb`: $why"
        }
        dict get $VERBS $verb failed
    }

    # Whether JID's chat has a room here, of XMPP accounts.
    method IsOurRoom {jid} {
        expr {![catch {Bare $jid} b] && [RowOurs [$matrix Get room/[$matrix RoomOf $b]]]}
    }

    # Whether what is kept says that the chat of JID went through a bridge:
    # its room's row, its domain, or sealed lines where its JID is one a
    # gateway makes (u%srv, !id%srv, #alias%srv).
    method WasBridged {jid} {
        if {$jid eq "" || [catch {Bare $jid} b] || [string first @ $b] < 0} { return 0 }
        if {[jid domain $b] in [concat [$matrix A gw] [$matrix A gw_old]]} { return 1 }
        set r [$matrix Get room/[$matrix RoomOf $b]]
        if {$r ne ""} { return [expr {![RowOurs $r]}] }
        if {!([RoomShaped $b] && [string first % $b] > 0) && [JidMxid $b] eq ""} { return 0 }
        expr {[$matrix LinesSealed $b] ne "0"}
    }

    # With no bridge every chat is XMPP's, but what InDoubt says.
    method AloneClaims {jid} { return 0 }

    # The entry of the seeds, with nobody whose it is: kept as it came, and
    # written back so. The key backup's key is in it, which another device
    # of the account may have nowhere else.
    method AloneSealedts {} {
        if {![$matrix Has sealedfield]} { return 0 }
        lindex [$matrix Get sealedfield] 0
    }
    method AloneSealednode {} {
        lassign [$matrix Get sealedfield] ts xml
        if {$xml eq ""} { return "" }
        ::tacky::core::xml::parse $xml
    }
    method AloneSealedtake {ts node} {
        if {$node eq ""} { $matrix Del sealedfield; return }
        $matrix Put sealedfield [list $ts [::tacky::core::xml::write $node]]
    }
    # That entry, {TS NODE}, handed over: here no more. {} for none.
    method kept {} {
        if {![$matrix Has sealedfield]} { return {} }
        set out [list [$self AloneSealedts] [$self AloneSealednode]]
        $matrix Del sealedfield
        return $out
    }
}
namespace eval ::tacky_matrix_bridge { namespace path [list ::tacky_matrix {*}[namespace path]] }
