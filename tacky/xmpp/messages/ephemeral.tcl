if 0 {
    tacky_ephemeral - XEP-0466 Ephemeral Messages (version 0.1.0), since
    1.1.9 (reserved at 0.9.9-alpha6, a skeleton in 1.1.6).

    A chat (a contact, or a room as room@service?join) has a timer, 0 for
    off. While it runs every message we send there carries it, and every
    message stored under a timer -- ours, the peer's, the room's -- ends
    once its time is up, on each of our devices alike (each computes the
    same end; nothing is sent at expiry): retracted with what it said kept
    as its history while `preserve_history` is on (the default), deleted
    from this device while it is off (below).

    The wire (no namespace of ours):
      * a content message sent while the chat's timer is N > 0 carries
        <ephemeral xmlns='urn:xmpp:ephemeral:0' timer='N'/>. Under OMEMO 2
        it is content inside the XEP-0420 envelope, as section 5 has it
        (message.tcl BuildMessageStanza), and nothing of it stands beside the
        ciphertext. OMEMO 0.3 has no envelope: where a 0.3 element goes
        (alone, or in a double envelope for a device on the 0.3 list alone)
        and on a message in the clear the element is a direct child of
        <message/> (WriteOrFail), where the server and a gateway read the
        timer -- the exposure left, the words still sealed. Read, it is
        taken from either side: from inside an OMEMO 2 envelope first, else
        from beside the ciphertext (omemo.tcl EITHER_SIDE, audit H1
        2026-10-27);
      * `set_timer` sends the implicit negotiation of section 3.2: a
        message with that element, an origin-id, XEP-0334's <store/> and no
        body, to the contact (type chat) or the room (groupchat); timer='0'
        turns it off (the opt-out <i-want-out/> of section 3.3 has no
        namespace in the spec and is neither sent nor read). Since 1.5.0 it
        goes as the timer on a message does (issue #17): in an OMEMO chat or
        room inside an OMEMO 2 envelope holding the timer and no body
        (omemo encrypt_bodiless), nothing of it beside the ciphertext;
        where the chat also reaches a device on 0.3 alone, its clear copy
        stands beside the ciphertext for that one, and where it reaches no
        OMEMO 2 device, or the chat is in the clear, it goes in the clear.
        Read since 1.2.0-rc3 (omemo PlainOf); an older reader makes an
        empty message of a sealed one. One whose keys are being fetched
        waits for them (Held) while the timer already holds here; one that
        can be sealed for nobody is refused, as a message there fails, and
        never goes in the clear;
      * any message of a 1:1 chat carrying <ephemeral/>, from the peer or
        our own other device (a carbon, the archive), sets the chat's timer
        to its value when it is newer than the last one seen (its stamp)
        and the value differs (section 3.3: "Sending a message with an
        ephemeral tag is how a delay is negotiated in a chat"); a message
        without the element changes nothing (a client that does not speak
        the XEP). A room PM (room@service/nick) is a chat of its own, never
        folded into the room (AUDIT final-libtacky L7);
      * in a room the XEP says nothing of who may set the timer (3.2 only
        sends "as is specified for groupchats"), and a timer there binds
        every member's sends, so it is a room setting: only the negotiation
        form (bodiless, or the fallback alone) counts, and only from the
        room's own JID, from one of our devices, or from an occupant who
        moderates it (XEP-0045 role moderator, or affiliation owner or
        admin: muc Moderates; from history only where the room vouches for
        occupant ids). Anyone else's timer is ignored for the room; it still
        counts down that sender's own message, which names it (AUDIT
        final-js #2 High, final-libtacky M4);
      * a timer another party names is the chat's as named, however short,
        and our sends carry it (section 3.3: a receiving client "MUST honor
        the timer for the received messages, and SHOULD include it in turn
        in following messages"; section 7: "A minimal timer value was
        originally negociable, but was removed"), so we never answer a
        peer's short timer with another one. MIN_TIMER (60 s) is ours
        alone: under a timer another party set below it our own rows count
        down MIN_TIMER here (ownCountdown), so a peer cannot make our own
        words vanish a second after we write them; their copies are theirs
        (audit delta D3, 2026-10-27; until then the chat's timer was
        raised to 60 and our next send renegotiated it);
      * a stranger's negotiation (a bodiless one from a 1:1 peer we have no
        subscription with, no gateway vouching for, and no chat with yet)
        is ignored: it would make a chat of nothing but our notice (final
        audit L13). A stranger's message with a body still names its
        timer, its chat made by the message;
      * a message whose body is only the change's XEP-0428 fallback (a
        <fallback for='urn:xmpp:ephemeral:0'/> over the whole body, as
        a gateway words its network's auto-delete changes) is a negotiation
        too: it sets the timer and is not stored, our notice stands for it;
      * a bounce of our negotiation (a type error message naming its id: a
        gateway that takes only some values answers not-acceptable) puts
        the chat's timer back to what it was before, told as <TimerChanged>
        by the chat.
    So the timer follows the newest message that named one, on all of our
    devices, through carbons and the archive.

    The countdown (the XEP: "once a user has seen/read a message"): a
    message of ours runs from its stamp; a received one from the moment our
    read point passes it (message mark_displayed here, or another device's
    read, XEP-0490/0333), or from its own stamp when it arrives already
    read. A gateway's contact (XEP-0100: its domain's disco identity is of
    category gateway, asked once a session through roster IfGateway when
    its chat first names a timer) is the exception: its network deletes a
    message a time after it was sent (an auto-delete), so its
    received rows count from their stamps too, those already waiting for a
    display as soon as the answer comes. Its end is the row's `expires_at` (Message.ttl the timer); at the
    end the row is deleted with everything that names it (its edits,
    reactions, votes, its downloaded files) and `message <Expired>` says so.
    A message whose end passed before it was stored (the archive's copy of
    one long gone) is not stored at all.

    The end obeys `preserve_history` (the user's ruling of 2026-10-27,
    which reversed "ephemeral wins" of the same day): on (the default) no
    timer deletes a message. At its end the row is retracted as a
    retraction does it, what it said kept as its history (`message
    revisions`, the retraction last, stamped with the end), its ttl and
    expires_at kept so a host words it as disappeared, told as `message
    <Retracted>`; an archived copy whose end passed before it came is
    stored and retracted so too, and a cleared chat's ephemeral rows are
    archived with the rest. Off, the row is deleted outright at its end
    with its revisions, reactions, votes and downloaded files, told as
    `message <Expired>`, a copy whose end passed is not stored, and a
    turn of the switch to off takes the kept rows at the next sweep.

    A change of the timer, ours or the peer's, is a notice in the chat
    (content type `ephemeral_timer`: seconds, by, own) and the event
    <TimerChanged>.

    Tacky API:
        tacky ephemeral set_timer -acc $acc -jid $chat -seconds $n
            -> the id of the negotiation message sent
        tacky ephemeral get_timer -acc $acc -jid $chat
            -> the chat's timer in seconds, 0 for off
    Events:
        ephemeral <TimerChanged>  -jid $chat -seconds $n -by $who
        message <Expired>         -jid $chat -id $id -timestamp $ts

    The wire form as pure procs over message nodes:
        ephemeral::node seconds      -> <ephemeral xmlns='urn:xmpp:ephemeral:0'
                                        timer='seconds'/>
        ephemeral::parse msgNode     -> the timer in seconds of the message's
                                        <ephemeral/>, "" when it has none or
                                        its timer is not an xs:unsignedInt
        ephemeral::negotiation msgNode
                                     -> 1 when the message is an implicit
                                        timer negotiation (an <ephemeral/> and
                                        no <body/>, section 3.2, nor a
                                        XEP-0447 share), else 0
        ephemeral::with stanza seconds
                                     -> the stanza with the element as a
                                        direct child, once
}

namespace eval ephemeral {
    variable NS urn:xmpp:ephemeral:0
    # xs:unsignedInt's upper bound.
    variable MAX_TIMER 4294967295
    # The shortest chat timer another party sets here (ours may be shorter).
    variable MIN_TIMER 60
}

# The <ephemeral/> a message carries while a timer runs; SECONDS a
# non-negative integer no larger than an xs:unsignedInt.
proc ephemeral::node {seconds} {
    variable NS
    variable MAX_TIMER
    if {![string is entier -strict $seconds] || $seconds < 0 || $seconds > $MAX_TIMER} {
        error "ephemeral timer must be an unsigned int: $seconds"
    }
    j ephemeral -ns $NS -timer [expr {$seconds}]
}

# The timer a message's <ephemeral/> names, "" when it has none (or one
# whose timer is missing or not an xs:unsignedInt).
proc ephemeral::parse {msgNode} {
    variable NS
    variable MAX_TIMER
    foreach child [dict getdef $msgNode children {}] {
        if {[dict get $child tag] ne "ephemeral" || [dict get $child ns] ne $NS} continue
        set t [dict getdef [dict get $child attrs] timer ""]
        if {![regexp {^[0-9]{1,19}$} $t] || $t > $MAX_TIMER} { return "" }
        return [expr {$t}]
    }
    return ""
}

# An implicit negotiation: a timer and no body (XEP-0466 3.2; it carries
# XEP-0334's <store/> so offline clients see it), or a timer and a body
# that is only its XEP-0428 fallback (a <fallback for='urn:xmpp:ephemeral:0'/>
# covering the whole body: a gateway's words for the change). A bodiless
# message that shares a file (a XEP-0447 <file-sharing/>: the announcement
# of an album in anotherim-desktop's form, which every message under a
# timer carries the timer on) is that share, not a negotiation: until
# 1.2.0-beta1 it was dropped as one, and the album's sources and caption
# had nothing to attach to (the ejabberd rig's album-int-desktop-form,
# whenever test_ephemeral had left romeo and juliet's chat under a timer).
proc ephemeral::negotiation {msgNode} {
    variable NS
    if {[ephemeral::parse $msgNode] eq ""} { return 0 }
    set body ""
    set hasBody 0
    set shares 0
    foreach child [dict getdef $msgNode children {}] {
        set tag [dict get $child tag]
        if {$tag eq "body"} {
            set hasBody 1
            set body [dict getdef $child body ""]
        } elseif {$tag eq "file-sharing" && [dict getdef $child ns ""] eq "urn:xmpp:sfs:0"} {
            set shares 1
        }
    }
    if {!$hasBody} { return [expr {!$shares}] }
    foreach child [dict getdef $msgNode children {}] {
        if {[dict get $child tag] ne "fallback" || [dict get $child ns] ne "urn:xmpp:fallback:0"
                || [dict getdef [dict get $child attrs] for ""] ne $NS} continue
        set ranges [lmap b [dict getdef $child children {}] {
            if {[dict get $b tag] ne "body"} continue
            set b
        }]
        if {![llength $ranges]} { return 1 }
        foreach b $ranges {
            set a [dict get $b attrs]
            set start [dict getdef $a start 0]
            set end [dict getdef $a end ""]
            if {[::tacky::xmpp::isint $start] && $start <= 0
                    && [::tacky::xmpp::isint $end] && $end >= [string length $body]} {
                return 1
            }
        }
    }
    return 0
}

# The stanza with <ephemeral timer=SECONDS/> as a direct child, replacing
# one it carried.
proc ephemeral::with {stanza seconds} {
    variable NS
    set kids {}
    foreach child [dict getdef $stanza children {}] {
        if {[dict get $child tag] eq "ephemeral" && [dict get $child ns] eq $NS} continue
        lappend kids $child
    }
    lappend kids [ephemeral::node $seconds]
    dict set stanza children $kids
    return $stanza
}

tacky::type tacky_ephemeral {
    option -client -readonly yes

    variable client
    variable store
    variable accountId
    # chat -> {seconds S stamp T by B own O}: the timer and the stamp of
    # the newest message that named it (module_state ephemeral/chat:<chat>).
    variable Chats {}
    # The `after` of the next expiry, and the stamp (us) it is armed for.
    variable Timer ""
    variable TimerAt 0
    # chat -> 1 once this session asked whether its domain is a gateway.
    variable AskedGateway {}
    # chat -> 1: the same question for a timer an archived row named while
    # the chat synced (message Quiet), asked once the sync settles.
    variable HeldGateway {}
    # Our negotiations still answerable by a bounce: id -> {chat entry to
    # sent}, entry the chat's timer before it, to the bare JID it went to,
    # sent its time in microseconds (Bounced). The newest 32.
    variable Pending {}
    # Our negotiations waiting for OMEMO keys: chat -> {id seconds
    # prev}, the last one set for the chat, prev the chat's entry before it
    # (FlushHeld). Kept in the store (module state ephemeral/held:<chat>):
    # in a room nothing else we send would carry the change after a restart.
    variable Held {}

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set store [$client store]
        set accountId [$client account_id]
        foreach {key value} [$store module_prefix $accountId ephemeral chat:] {
            set v [encoding convertfrom utf-8 $value]
            if {[catch {dict get $v seconds}]} continue
            dict set Chats [string range $key 5 end] $v
        }
        $self ReadHeld
        $client caps addFeature $::ephemeral::NS
        $client bus subscribe $self messagestore:<Inserted> [mymethod Arm]
        $client bus subscribe $self messagestore:<EphemeralStarted> [mymethod OnStarted]
        $client bus subscribe $self message:<Settled> [mymethod OnSettled]
        # What may let a held negotiation go, as message.tcl's held sends.
        foreach ev {omemo:<SessionReady> omemo:<DevicelistResolved> omemo:<SelfReady>
                omemo:<SwitchedOff> <Ready> <Resumed> message:<Settled> muc:<Subject>} {
            $client bus subscribe $self $ev [mymethod FlushHeld]
        }
        $client bus subscribe $self muc:<Left> [mymethod OnLeft]
        $client bus subscribe $self muc:<Destroyed> [mymethod OnLeft]
        # The rows whose time ran out while the client was not running go
        # once every module is in (message's UncacheUrls, file's uncache).
        set Timer [tacky::clock after idle [mymethod Sweep]]
        set TimerAt 0
    }

    destructor {
        catch {$client bus unsubscribe $self}
        if {$Timer ne ""} { tacky::clock after cancel $Timer }
    }

    # The chat a host names: a room's ?join form kept, a room PM's
    # room@service/nick kept whole (message.tcl PeerChat files it so), else
    # the bare JID.
    proc Chat {jid} {
        if {[string match {*\?join} $jid]} {
            regsub {\?join$} $jid {} room
            return "[jid norm [jid bare $room]]?join"
        }
        set nick [jid resource $jid]
        if {$nick ne ""} { return "[jid norm [jid bare $jid]]/$nick" }
        return [jid norm [jid bare $jid]]
    }

    tackymethod set_timer {args} {
        set chat [Chat [dict get $args -jid]]
        set seconds [dict get $args -seconds]
        if {![string is entier -strict $seconds] || $seconds < 0 || $seconds > $::ephemeral::MAX_TIMER} {
            error "ephemeral set_timer: -seconds must be 0 to $::ephemeral::MAX_TIMER"
        }
        set seconds [expr {$seconds}]
        # A carried chat's timer is told its carrier's way, or not at all.
        if {[$client has message] && [$client message IsCarried $chat]} {
            $client message RefuseSecret $chat "a timer for the chat"
        }
        # Raises where the chat's encryption reaches nobody: nothing is set.
        set form [$self Form $chat $seconds]
        if {[catch {binary encode hex [::tacky::omemo::random 8]} id]} {
            set id [format %08x%08x [expr {int(rand() * 0xffffffff)}] [clock clicks]]
        }
        set id eph-$id
        set prev [expr {[dict exists $Chats $chat] ? [dict get $Chats $chat]
            : [dict create seconds 0 stamp 0 by "" own 0]}]
        # One still waiting is replaced: it never went, so what a refusal
        # of this one goes back to is what that one's would have.
        if {[dict exists $Held $chat]} {
            set prev [lindex [dict get $Held $chat] 2]
            $self Hold $chat ""
        }
        if {$form eq "wait"} {
            jlog debug "ephemeral: $chat's timer waits for its OMEMO keys"
            $self Hold $chat [list $id $seconds $prev]
        } else {
            $self Send $chat $id $prev $form
        }
        $self Apply $chat $seconds [tacky::clock microseconds] [jid bare [$client cget -jid]] 1
        return $id
    }

    # What an earlier run left waiting.
    method ReadHeld {} {
        foreach {key value} [$store module_prefix $accountId ephemeral held:] {
            set v [encoding convertfrom utf-8 $value]
            if {[catch {llength $v} n] || $n != 3} continue
            dict set Held [string range $key 5 end] $v
        }
    }

    # Keep $held for $chat, or forget what was with "".
    method Hold {chat held} {
        if {$held eq ""} {
            dict unset Held $chat
            set op [::tacky::core::storage::op_module_delete $accountId ephemeral held:$chat]
        } else {
            dict set Held $chat $held
            set op [::tacky::core::storage::op_module_put_text $accountId ephemeral held:$chat $held]
        }
        $store commit [list $op]
    }

    # What a negotiation of $seconds carries in $chat besides its ids and
    # hint, as a list of nodes: the timer in the clear; in an OMEMO chat
    # the OMEMO 2 element holding it, with XEP-0380's marker, or with the
    # clear copy a device on 0.3 alone reads instead (no marker then, as
    # chats.tcl SharedPinStanza: Gajim would show one as undecryptable);
    # the clear one alone where no OMEMO 2 device is reached, or where the
    # default alone turned OMEMO on and the peer has none (a message goes
    # in the clear there too). `wait` while keys are being fetched; raises
    # {TACKY_OMEMO_TERMINAL ...} where nobody can be reached.
    method Form {chat seconds} {
        set clear [ephemeral::node $seconds]
        set type [expr {[string match {*\?join} $chat] ? "groupchat" : "chat"}]
        if {![$client has message] || ![$client message CanSeal $chat]
                || [$client message OutgoingEncMode $chat $type] eq ""} { return [list $clear] }
        set sealer [$client message Sealer $chat]
        try {
            set enc [{*}$sealer encrypt_bodiless $chat [list $clear] all]
            set legacy [{*}$sealer last_bodiless_legacy]
        } trap TACKY_OMEMO_NOT_READY {} {
            return wait
        } trap TACKY_OMEMO_TERMINAL {err opts} {
            if {![catch {{*}$sealer DefaultPlaintext $chat} plain] && $plain} { return [list $clear] }
            return -options $opts $err
        }
        if {$enc eq ""} { return [list $clear] }
        list $enc [if {$legacy} {set clear} else {$client message SealedMarker $enc}]
    }

    # Write the negotiation $id of $chat, $form's nodes in it; $prev is
    # what a bounce of it puts back.
    method Send {chat id prev form} {
        set room [regsub {\?join$} $chat {} to]
        dict set Pending $id [list $chat $prev [jid norm [jid bare $to]] [tacky::clock microseconds]]
        if {[dict size $Pending] > 32} { set Pending [dict remove $Pending [lindex [dict keys $Pending] 0]] }
        $client write [j message -to $to -type [expr {$room ? "groupchat" : "chat"}] -id $id {
            j origin-id -ns urn:xmpp:sid:0 -id $id
            foreach node $form { j #as-is $node }
            j store -ns urn:xmpp:hints
        }]
    }

    # A room we left (not a link lost, nor a kick) or that is no more: its
    # timer is not ours to set any longer.
    method OnLeft {args} {
        if {[dict getdef $args -involuntary 0]} return
        set chat [Chat [dict get $args -jid]?join]
        if {[dict exists $Held $chat]} { $self Hold $chat "" }
    }

    # The negotiations waiting for keys, tried again. One a newer message
    # has overtaken (another device's or the peer's timer) is dropped; one
    # that turns out to reach nobody puts the timer back, as a bounce does.
    # On a live stream only, for a room once we are in it (its subject ends
    # its history), and never while the chat's archive is still being read
    # (message Quiet; message:<Settled> tries again): what was set
    # meanwhile elsewhere is in there.
    method FlushHeld {args} {
        if {![dict size $Held] || ![$client iq IsLive]} return
        dict for {chat held} $Held {
            lassign $held id seconds prev
            if {![catch {$client message Quiet $chat} quiet] && $quiet} continue
            if {[regsub {\?join$} $chat {} room]
                    && ([catch {$client muc is_joined -jid $room} in] || !$in)} continue
            if {![dict exists $Chats $chat] || ![dict get $Chats $chat own]
                    || [dict get $Chats $chat seconds] != $seconds} {
                $self Hold $chat ""
                continue
            }
            if {[catch {$self Form $chat $seconds} form]} {
                jlog warn "ephemeral: $chat's timer not sent, its encryption reaches nobody: $form"
                $self Hold $chat ""
                $self PutBack $chat $prev
                continue
            }
            if {$form eq "wait" || ![dict exists $Held $chat]} continue
            $self Send $chat $id $prev $form
            $self Hold $chat ""
        }
    }

    tackymethod get_timer {args} {
        $self timerOf [dict get $args -jid]
    }

    # The chat's timer in seconds, 0 for off (messagestore EphemeralRow).
    method timerOf {jid} {
        set chat [Chat $jid]
        if {![dict exists $Chats $chat]} { return 0 }
        dict get $Chats $chat seconds
    }

    # The countdown in seconds of a row of ours sent under $ttl in the
    # chat (messagestore EphemeralRow): $ttl, or MIN_TIMER when $ttl is
    # under it and the chat's timer is another party's.
    method ownCountdown {jid ttl} {
        if {$ttl <= 0 || $ttl >= $::ephemeral::MIN_TIMER} { return $ttl }
        set chat [Chat $jid]
        if {[dict exists $Chats $chat] && [dict get $Chats $chat own]} { return $ttl }
        return $::ephemeral::MIN_TIMER
    }

    # Whether a received message of the chat counts down from its stamp
    # rather than from its display: a contact of a gateway (XEP-0100, a
    # disco identity of category gateway on its domain), whose network
    # deletes a message a time after it was sent (an auto-delete), so ours
    # does the same; known once this session asked (Observe), kept with the
    # chat.
    method fromSend {jid} {
        set chat [Chat $jid]
        expr {[dict exists $Chats $chat] && [dict getdef [dict get $Chats $chat] from read] eq "sent"}
    }

    # A message of the chat came carrying <ephemeral/> (message.tcl
    # Classify): live, a carbon, the archive's copy, ours or not. The
    # newest one to name a timer sets it.
    method Observe {chatJid msgNode ts} {
        set seconds [ephemeral::parse $msgNode]
        if {$seconds eq ""} return
        set chat [Chat $chatJid]
        if {[dict exists $Chats $chat] && $ts <= [dict get $Chats $chat stamp]} return
        if {[catch {$client message resolveSender $chatJid $msgNode} sender]} return
        set own [dict get $sender is_own]
        set from [xsearch $msgNode -get @from]
        if {!$own && ![$self MayTime $chat $msgNode $from]} return
        if {!$own && [$self StrangersNegotiation $chat $msgNode $from]} return
        if {[string match {*\?join} $chat]} {
            set by [if {$own} {jid bare [$client cget -jid]} else {string cat $from}]
        } else {
            set by [if {$own} {jid bare [$client cget -jid]} else {jid norm [jid bare $from]}]
        }
        $self Applied $chatJid $chat $seconds $ts $by $own
    }

    # A 1:1 message under the OMEMO key FP, of a device no list of its
    # owner's names, named a timer beside its words, 0 too: the newest a chat
    # is kept (module state ephemeral/late:FP:CHAT) for when one does (named).
    method Later {fp chatJid msgNode ts} {
        set key late:$fp:[Chat $chatJid]
        if {$ts < [dict getdef [encoding convertfrom utf-8 [$store module_get $accountId ephemeral $key]] ts 0]
                || [catch {$client message resolveSender $chatJid $msgNode} sender]} return
        $store commit [list [::tacky::core::storage::op_module_put_text $accountId ephemeral $key \
            [dict create chat $chatJid seconds [ephemeral::parse $msgNode] ts $ts own [dict get $sender is_own]]]]
    }
    # A list names the device of the key FP now: what it named counts.
    method named {fp} {
        foreach {key value} [$store module_prefix $accountId ephemeral late:$fp:] {
            set late [encoding convertfrom utf-8 $value]
            $store commit [list [::tacky::core::storage::op_module_delete $accountId ephemeral $key]]
            if {[catch {dict get $late chat} chatJid]} continue
            set chat [Chat $chatJid]
            set ts [dict get $late ts]
            set own [dict get $late own]
            if {[dict exists $Chats $chat] && $ts <= [dict get $Chats $chat stamp]} continue
            $self Applied $chatJid $chat [dict get $late seconds] $ts \
                [if {$own} {jid bare [$client cget -jid]} else {string cat $chat}] $own
        }
    }

    method Applied {chatJid chat seconds ts by own} {
        $self Apply $chat $seconds $ts $by $own
        if {![catch {$client message HoldsForArchived $chatJid} hold] && $hold} {
            dict set HeldGateway $chat 1
        } else {
            $self AskGateway $chat
        }
    }

    # A sync settled: the questions held for the chats it covered.
    method OnSettled {args} {
        dict for {chat _} $HeldGateway {
            if {![catch {$client message Quiet $chat} quiet] && $quiet} continue
            dict unset HeldGateway $chat
            $self AskGateway $chat
        }
    }

    # Whether $from, not one of our devices, may set the chat's timer with
    # $msgNode (the header): in a room only a negotiation from the room or
    # a moderator of it, in a 1:1 chat or a PM only the peer.
    method MayTime {chat msgNode from} {
        if {$from eq "" || ![jid valid $from]} { return 0 }
        set bare [jid norm [jid bare $from]]
        set nick [jid resource $from]
        if {[string match {*\?join} $chat]} {
            if {![ephemeral::negotiation $msgNode]} { return 0 }
            regsub {\?join$} $chat {} room
            if {$bare ne $room} { return 0 }
            if {$nick eq ""} { return 1 }
            set history [expr {[dict getdef $msgNode archived 0]
                || [llength [xsearch $msgNode delay -ns urn:xmpp:delay]] > 0}]
            if {[catch {$client message OccupantIdOf $msgNode} occ]} { set occ "" }
            if {[catch {$client muc Moderates $room $nick $occ $history} ok]} { return 0 }
            return $ok
        }
        if {[jid resource $chat] ne ""} {
            return [expr {$nick ne "" && "$bare/$nick" eq $chat}]
        }
        expr {$bare eq $chat}
    }

    # Whether $msgNode is a stranger's negotiation that would open a chat
    # of its own (Observe): a bodiless timer in a 1:1 chat
    # we have no row of yet, from a bare JID with no subscription either
    # way and no registered gateway vouching for it (message.tcl
    # StrangerBlocked's allow rules).
    method StrangersNegotiation {chat msgNode from} {
        if {[string match {*\?join} $chat] || [jid resource $chat] ne ""} { return 0 }
        if {![ephemeral::negotiation $msgNode]} { return 0 }
        if {![catch {$client message messagestore hasChat $chat} has] && $has} { return 0 }
        set bare [jid norm [jid bare $from]]
        if {[string first @ $bare] < 0} { return 0 }
        if {![catch {$client roster subscription -jid $bare} sub] && $sub in {to from both}} { return 0 }
        if {![catch {$client roster transportUser $bare} tu] && $tu} { return 0 }
        return 1
    }

    # Is the chat's domain a gateway? Asked once a session (roster
    # IfGateway, cached there per domain) for a contact's chat whose timer
    # was named; yes makes its received rows count from their stamps, the
    # ones still waiting for a display included.
    method AskGateway {chat} {
        if {[string match {*\?join} $chat] || [dict exists $AskedGateway $chat]} return
        if {[catch {list [jid resource $chat] [jid username $chat]} parts]
                || [lindex $parts 0] ne "" || [lindex $parts 1] eq ""} return
        dict set AskedGateway $chat 1
        catch {$client roster IfGateway [jid domain $chat] \
            [mymethod GatewayChat $chat 1] [mymethod GatewayChat $chat 0]}
    }

    method GatewayChat {chat gw} {
        if {![dict exists $Chats $chat]} return
        set from [expr {$gw ? "sent" : "read"}]
        if {[dict getdef [dict get $Chats $chat] from read] eq $from} return
        dict set Chats $chat from $from
        $store commit [list [::tacky::core::storage::op_module_put_text $accountId \
            ephemeral chat:$chat [dict get $Chats $chat]]]
        if {!$gw} return
        set started [$client message messagestore ephemeralFromStamp $chat]
        if {[llength $started]} {
            $self OnStarted -jid $chat -timestamps $started
        }
    }

    # A bounce of a negotiation of ours (message.tcl OnMessage: a type
    # error message naming its id, a gateway refusing a value): the chat's
    # timer goes back to what it was before, told as <TimerChanged> by the
    # chat and as a notice, unless a newer message named one meanwhile.
    # Our id is known to every occupant of a room and to both servers, so
    # only an error from the address the negotiation went to (the contact's
    # or the room's bare JID; a room's error comes from the room itself)
    # and within BOUNCE_WINDOW of the send counts;
    # any other leaves the entry for the real one.
    typevariable BOUNCE_WINDOW_US [expr {10 * 60 * 1000000}]
    method Bounced {chatJid id {from ""}} {
        if {![dict exists $Pending $id]} return
        lassign [dict get $Pending $id] chat prev to sent
        # A room's error is the room's own (its bare JID): an occupant's
        # full JID has the room as its bare one.
        if {$to eq "" || [catch {list [jid norm [jid bare $from]] [jid resource $from]} f]
                || [lindex $f 0] ne $to
                || ([string match {*\?join} $chat] && [lindex $f 1] ne "")} return
        if {[tacky::clock microseconds] - $sent > $BOUNCE_WINDOW_US} {
            dict unset Pending $id
            return
        }
        dict unset Pending $id
        $self PutBack $chat $prev
    }

    # Our own timer of $chat goes back to the entry $prev.
    method PutBack {chat prev} {
        if {![dict exists $Chats $chat] || ![dict get $Chats $chat own]} return
        regsub {\?join$} $chat {} by
        set from [dict getdef [dict get $Chats $chat] from read]
        set cur [dict get $Chats $chat seconds]
        dict set prev from $from
        dict set Chats $chat $prev
        $store commit [list [::tacky::core::storage::op_module_put_text $accountId \
            ephemeral chat:$chat $prev]]
        if {$cur != [dict get $prev seconds]} {
            $self Notice $chat [dict get $prev seconds] [tacky::clock microseconds] [jid norm [jid bare $by]] 0
            $client emit ephemeral <TimerChanged> -jid $chat -seconds [dict get $prev seconds] -by $chat
        }
    }

    # The chat's timer is $seconds as of $ts: kept, and when it changed a
    # notice at $ts and <TimerChanged>. The same value only moves the stamp,
    # in memory (a write a message would cost a commit each).
    method Apply {chat seconds ts by own} {
        set old [expr {[dict exists $Chats $chat] ? [dict get $Chats $chat seconds] : 0}]
        set from [expr {[dict exists $Chats $chat] ? [dict getdef [dict get $Chats $chat] from read] : "read"}]
        set entry [dict create seconds $seconds stamp $ts by $by own $own from $from]
        dict set Chats $chat $entry
        if {$old == $seconds} return
        $store commit [list [::tacky::core::storage::op_module_put_text $accountId \
            ephemeral chat:$chat $entry]]
        $self Notice $chat $seconds $ts $by $own
        $client emit ephemeral <TimerChanged> -jid $chat -seconds $seconds -by $by
    }

    method Notice {chat seconds ts by own} {
        set notice [dict create type ephemeral_timer seconds $seconds by $by own $own]
        set msg [dict create timestamp $ts chat_jid $chat \
            from_jid "" body "" server_status "" notice $notice]
        set inserted [dict get [$client message messagestore store [list $msg]] inserted]
        if {![llength $inserted]} return
        $client emit message <New> -jid $chat \
            -message [lindex [$client message messagestore get ids $chat $inserted] 0]
        catch {$client message EmitTail $chat}
    }

    # Received rows' countdowns started (messagestore markOwnRead): each
    # comes again with its expires_at, and the sweep is armed.
    method OnStarted {args} {
        set chat [dict get $args -jid]
        foreach ts [dict get $args -timestamps] {
            catch {$client message EmitMessagePatch $chat $ts}
        }
        $self Arm
    }

    # Arm the sweep for the soonest end, unless it is armed for that or
    # sooner already.
    method Arm {args} {
        # Rows stored with no countdown running leave the next end where it
        # was (messagestore store's -expiring): no read for them.
        if {[dict exists $args -expiring] && ![dict get $args -expiring]} return
        set next [$client message messagestore ephemeralNext]
        if {$next eq ""} return
        if {$Timer ne "" && $TimerAt != 0 && $TimerAt <= $next} return
        if {$Timer ne ""} { tacky::clock after cancel $Timer }
        set ms [expr {max(0, ($next - [tacky::clock microseconds] + 999) / 1000)}]
        # `after` takes at most a 32-bit count of milliseconds: a far end is
        # looked at again in a day.
        set ms [expr {min($ms, 86400000)}]
        set TimerAt $next
        set Timer [tacky::clock after $ms [mymethod Sweep]]
    }

    # End every row whose time is up (messagestore expireRow: retracted
    # and kept while `preserve_history` is on, deleted while it is off),
    # tell the host, arm for the next.
    method Sweep {} {
        # Called unarmed too (a test, the constructor): a pending arm is
        # cancelled, never left to fire after the module is gone.
        if {$Timer ne ""} { tacky::clock after cancel $Timer }
        set Timer ""
        set TimerAt 0
        foreach due [$client message messagestore ephemeralDue [tacky::clock microseconds]] {
            lassign $due chat ts id
            if {[catch {$client message messagestore expireRow $chat $ts} gone] || $gone eq ""} continue
            if {[dict getdef $gone kept 0]} {
                catch {$client message EmitRetracted $chat $ts}
                continue
            }
            catch {$client message UncacheUrls [dict get $gone urls]}
            # No reply of ours that waits quotes it any more.
            catch {$client message TidyQuotes}
            $client emit message <Expired> -jid $chat -id $id -timestamp $ts \
                -message_id [dict getdef [dict get $gone row] id ""]
            if {[llength [dict getdef $gone infos {}]]} {
                $client emit message <Deleted> -jid $chat -ids [dict get $gone infos]
            }
        }
        $self Arm
    }
}
