if 0 {
    tacky_message_strangers - who is a stranger, and what becomes of what
    one wrote: the message module's part `strangers`.

    With `messages_from_strangers` closed (it is, unless set) a one-to-one
    stanza of a stranger's is not stored, not answered and not opened; live
    it is told once as <Blocked> (message.tcl OnMessage), from the archive
    not at all. Whose it was is remembered, and what they wrote stays in
    the archive: once the user says yes it is read from there.

    No stranger is (isStranger):
      a contact, or one we asked to be; somebody we wrote to
      a user of a gateway we are subscribed to, but a mail gateway's, who
          is one unless the mail says its sender is a contact
      a room we are in or subscribed to; a carrier's contact
      a bare domain we know (knowsDomain): our server, what it lists, the
          roster's, the services of our rooms
    and, until a list of our services and the roster were ever here, any
    bare domain; not for a call or a file offer, whose answer says that we
    are online ($answered).

    A rule that cannot be asked keeps everybody out but the contacts, and
    remembers whom it kept out (verdict). The other modules ask through
    tacky_stranger, at the end of this file.

    The archive is read in pages, newest first or oldest, so a stranger's
    line may come before the page that shows we wrote to them. What a run
    drops is held to its end for that (hold, takeHeld), and a page asked
    for one chat is held back whole and older ones looked at (withheld,
    readPast).

    The face:
      verdict BARE STANZA ?ANSWERED? ?KEY?   no, yes or unsure; never raises
      door KEY                           whether strangers are let in
      blocked BARE STANZA ?ANSWERED?     not `no`, by the messages' door
      callBlocked BARE STANZA            the calls'
      archivedBlocked BARE CHAT STANZA   the messages', for an archived one
      isStranger BARE STANZA ?ANSWERED?  whatever the doors say
      mailGateway BARE ?STANZA?          whether a user of a mail gateway
      knowsRoom BARE, memo ON            a room of ours; kept for a page
      knowsDomain DOMAIN, domains, roomServices, domainsTold
      weWroteTo RESULTS ME               whom a page shows we wrote to
      hold BARE RESULT, takeHeld JIDS    what the run in flight dropped
      withheld CHAT PAGE, readPast ...   a page asked for one chat
      dropped JID AT, opened JID AT      remembered, from the stamp AT on
      forget JID, remembers JID, since JID, remembered
      ask JID, askAll                    read what was dropped of theirs
      rosterChanged, domainsChanged      the yes may have come (the bus)
      down                               the stream went

    What it asks of the message module: CatchupRun, IsLive, NoArchive;
    FromServerClock, ToServerClock; carriers; for a page read back
    IngestMamBatch, MarkOlderThanStored, FlushRuns, EmitTail, StoredSpan,
    SweepFetchedSpan, PlaceFarEdgeHole, WalkMax; for a chat asked for
    pages ask, rows and tagLive. And its numbers, which the suites set
    there: StrangerHeldMax, StrangerDroppedMax, StrangerDroppedPerHour,
    DroppedMarginUs, DroppedPagesMax, RosterSaidMax, MaxFillPages, ForwardPageMax.
}

tacky::type tacky_message_strangers {
    option -client -readonly yes
    option -message -readonly yes
    # The message store (messagestore.tcl).
    option -store -readonly yes

    variable client
    variable message
    variable store

    typevariable NS_MAIL https://ns.another.im/mail/0

    # The dropped: bare JID -> the stamp of the first line of theirs dropped
    # (our clock, us; "" from an older build), who was dropped least recently
    # first. Read from the store when first asked for (Read).
    variable Dropped {}
    variable Read 0
    # When each of those taken in the last hour was, seconds.
    variable Taken {}
    # What the account's run in flight dropped: {run R n N held {bareJid
    # {resultNode ...} ...}}.
    variable Held {}
    # chat -> 1: a page asked for it showed it is no stranger's.
    variable Admitted {}
    # jid -> the number of the run asking for what was dropped of theirs.
    variable Asking {}
    variable AskSeq 0
    # The privacy choice -> its value as `door` read it last.
    variable DoorSaid {}
    # The contacts among those the rule judged here, by the roster's word when
    # it was last asked: bare JID -> 1, the newest RosterSaidMax.
    variable RosterSaid {}
    # While an archive page is filed (CatchupPage): bare JID -> whether it
    # is a room we know (knowsRoom), asked once a page rather than once a
    # result (a bookmark read each); "" outside a page. Nothing a page files
    # makes a room known or forgets one: a join, a bookmark and a MUC/Sub
    # subscription all wait for the server.
    variable RoomMemo ""

    constructor {args} {
        $self configurelist $args
        set client $options(-client)
        set message $options(-message)
        set store $options(-store)
    }

    # ---- who is known --------------------------------------------------

    # A room this client is in or joining, has bookmarked, or is subscribed
    # to (MUC/Sub, muc.tcl).
    method knowsRoom {bare} {
        if {$RoomMemo ne "" && [dict exists $RoomMemo $bare]} { return [dict get $RoomMemo $bare] }
        set known [expr {![catch {$client muc IsKnown $bare} is] && $is
            || ![catch {$client bookmarks Row $bare} row] && $row ne ""
            || ![catch {$client muc Subscribed $bare} is] && $is}]
        if {$RoomMemo ne ""} { dict set RoomMemo $bare $known }
        return $known
    }

    # The memo of knowsRoom on, emptied, or off (an archive page is filed).
    method memo {on} {
        # (An empty dict is "" too, which means off: one key nobody asks for.)
        set RoomMemo [expr {$on ? [dict create {} 0] : ""}]
    }

    # Whether the bare domain $domain is ours to hear: the account's own
    # server or a subdomain of it (nobody else runs one, and the server may
    # not list it), a service its disco#items lists (search.tcl `listed`, by
    # the last answer kept), a domain in the roster (a gateway, whatever its
    # subscription), or the service of a room of ours (roomServices).
    method knowsDomain {domain} {
        set domain [jid norm $domain]
        if {[own_domain $domain [$client cget -jid]]} { return 1 }
        if {![catch {$client search listed $domain} listed] && $listed} { return 1 }
        if {![catch {$client roster itemOf $domain} item] && $item ne ""} { return 1 }
        expr {$domain in [$self roomServices]}
    }

    # The services of the rooms we are in or joining, are subscribed to or
    # have bookmarked.
    method roomServices {} {
        set out [$client ask of roomServices]
        set rooms {}
        catch {lappend rooms {*}[dict keys [$client muc Occupancies]]}
        catch {lappend rooms {*}[$client muc SubscribedRooms]}
        catch {lappend rooms {*}[lmap r [$client bookmarks Rows] { dict get $r jid }]}
        foreach room $rooms { catch {lappend out [jid norm [jid domain $room]]} }
        return $out
    }

    # Every domain knowsDomain names but those own_domain does, for the call
    # tier's hints (client.tcl CallInboxHints). Raises where one of its
    # sources cannot be read.
    method domains {} {
        set out [$client search listedDomains]
        foreach item [$client roster get] {
            set b [dict get $item jid]
            if {[string first @ $b] < 0} { lappend out $b }
        }
        lappend out {*}[$self roomServices]
        lsort -unique [lmap d $out { jid norm $d }]
    }

    # Whether what tells a domain of ours was ever here: a whole list of our
    # server's services (search.tcl) and the roster (an anonymous account
    # has none), this stream's or an earlier one's kept.
    method domainsTold {} {
        if {[catch {$client search listedEver} ever]} { return 0 }
        if {!$ever} { return 0 }
        if {![catch {$client anonymous} anon] && $anon} { return 1 }
        expr {![catch {$client roster filed} filed] && $filed}
    }

    # ---- the rule ------------------------------------------------------

    # Whether the stranger rule drops a stanza from $fromBare (see OnMessage);
    # $answered 1 for one we would answer, a call or a file offer (isStranger).
    # Never an error (verdict).
    method blocked {fromBare stanza {answered 0}} {
        expr {[$self verdict $fromBare $stanza $answered] ne "no"}
    }

    # The stranger rule for a call propose (calls.tcl HandleJmiPropose), by
    # the calls' door. Who is a stranger is the message rule's own judgement,
    # so the two never disagree on that.
    method callBlocked {fromBare stanza} {
        expr {[$self verdict $fromBare $stanza 1 calls_from_strangers] ne "no"}
    }

    # The rule's word on a stanza from $fromBare: `no` (it passes), `yes` (a
    # stranger's, and the door $key is shut), or `unsure` where the rule
    # could not be asked (the store failed, a module threw). Unsure is out:
    # nothing rings, downloads, opens a session or shows an invitation for
    # somebody nobody can vouch for. But a contact, as the roster last said
    # here (RosterSaid), is let in; and anybody else is remembered as if the
    # user had opened their chat (opened), so that what they
    # wrote is read from the archive once the rule says who they are.
    method verdict {fromBare stanza {answered 0} {key messages_from_strangers}} {
        if {[$self door $key]} { return no }
        if {![catch {$self isStranger $fromBare $stanza $answered} stranger]} {
            return [expr {$stranger ? "yes" : "no"}]
        }
        set known [dict exists $RosterSaid $fromBare]
        jlog warn "stranger rule: whether $fromBare is a stranger could not be told,\
            [expr {$known ? "a contact when last asked, let in" : "kept out until it can"}]: $stranger"
        if {$known} { return no }
        catch {
            set at [$message stamps heldAt $stanza]
            $self opened $fromBare \
                [expr {$at eq "" ? [tacky::clock microseconds] : [$message FromServerClock $at]}]
        }
        return unsure
    }

    # Whether strangers are let in by the privacy choice $key
    # (messages_from_strangers, since 1.4.0; calls_from_strangers, which
    # unset follows it, so a host that never writes the call key keeps one
    # door for both): the account's value, else the installation's; shut
    # unless set to something else than "0". Where it cannot be read, what
    # was read last here, else unset. A client with no backend behind it (a
    # bare fixture) has no settings and so no rule.
    method door {key} {
        if {[catch {$client cget -owner} owner] || [info commands $owner] eq ""} { return 1 }
        if {[catch {tacky_privacy_read $client $key} v]} {
            set v [dict getdef $DoorSaid $key ""]
            jlog warn "stranger rule: $key could not be read, taken as [expr {$v eq "" ? "unset" : "\"$v\", as last read"}]"
        } else {
            dict set DoorSaid $key $v
        }
        if {$v eq "" && $key eq "calls_from_strangers"} { return [$self door messages_from_strangers] }
        expr {$v ne "" && $v ne "0"}
    }

    # The stranger rule over an account-archive result from $fromBare filed
    # under $chatJid: a room-relayed invite was judged where it was filed
    # (CatchupPage), and a room's PM passes when the room is one we know
    # (bookmarked, joined, joining or subscribed), joined or not yet at
    # catch-up time; the rest as live (blocked).
    # An archived stanza of type error is judged as any line (AsALine).
    method archivedBlocked {fromBare chatJid msgNode} {
        if {[IsRoomChatJid $chatJid]} { return 0 }
        if {[string match */* $chatJid] && [$self knowsRoom $fromBare]} { return 0 }
        $self blocked $fromBare [AsALine $msgNode]
    }

    # An archived stanza as the stranger rule reads it. The rule lets a live
    # stanza of type error pass, the bounce of one of ours; an archive that
    # keeps such stanzas does not say whose they answer, and one a stranger
    # sent is no word for the rest they wrote. Who bounces a line of ours is
    # somebody we wrote to, and passes for that.
    proc AsALine {msgNode} {
        if {[xsearch $msgNode -get @type] eq "error"} { dict set msgNode attrs type normal }
        return $msgNode
    }

    # Whether $fromBare is a stranger to this account for $stanza, whatever
    # the settings say: what mod_block_strangers would not admit. $answered
    # as blocked has it: until our server's list and the roster were
    # ever here (domainsTold) an unknown bare domain may be a service of
    # ours, so its message passes; its call or file offer, whose answer says
    # we are online, does not.
    method isStranger {fromBare stanza {answered 0}} {
        # Every type but an error (the bounce of a stanza of ours, which
        # OnMessage handles before this): a headline or a groupchat from a
        # stranger is as unasked-for as a chat.
        if {[xsearch $stanza -get @type] eq "error"} { return 0 }
        # A bare domain (a server, a gateway, a MUC service) is anyone's to
        # run: only one we know is no stranger (issue #141). Any other is
        # judged below as a user is: one we wrote to may answer.
        if {[string first @ $fromBare] < 0 && ([$self knowsDomain $fromBare]
                || (!$answered && ![$self domainsTold]))} { return 0 }
        if {[catch {$client muc is_joined -jid $fromBare} joined] == 0 && $joined} { return 0 }
        # A room we are subscribed to (MUC/Sub) is as much ours as a joined one.
        if {[catch {$client muc Subscribed $fromBare} sub] == 0 && $sub} { return 0 }
        if {[$client roster subscription -jid $fromBare] in {to from both}} {
            if {![dict exists $RosterSaid $fromBare]} {
                dict set RosterSaid $fromBare 1
                if {[dict size $RosterSaid] > $::tacky_message::RosterSaidMax} { DropOldestKey RosterSaid }
            }
            return 0
        }
        dict unset RosterSaid $fromBare
        # A transport's user (XEP-0100), as mod_block_strangers's
        # allow_transports: the sender's domain is a bare domain JID in the
        # roster that we are subscribed to (to or both), so the user is
        # registered with that gateway. Its peers need not be roster items
        # with a subscription: a gateway pushing its contacts by XEP-0356
        # roster privilege leaves them at none, and a peer who is not one of
        # the gateway's contacts is not in the roster at all. A gateway that
        # is only subscribed to us (from) or not at all (none) vouches for
        # nobody (roster transportUser, which the subscription
        # auto-approval asks too).
        # A mail gateway (since 1.5.0-rc2) vouches for nobody by that:
        # anybody in the world who can write a mail is its user. It says of
        # each mail whether its sender is a contact of ours (<mail
        # contact='true'/>, mail-0.md).
        if {[$client roster transportUser $fromBare]} {
            if {![$self mailGateway $fromBare $stanza]} { return 0 }
            if {[xsearch $stanza mail -ns $NS_MAIL -get @contact] in {true 1}} { return 0 }
        }
        # Someone this account has asked to subscribe to, whose answer is
        # still out: a roster item at none with ask="subscribe" (a host's
        # "Add contact" on a stranger's notice sends that request, and the
        # reply to it must not be dropped while the request waits).
        if {[catch {$client roster askedFor $fromBare} asked] == 0 && $asked} { return 0 }
        # Someone this account has written to in a one-to-one chat: a row
        # of ours in the chat of that bare JID (messagestore hasOwn), sent
        # here or by another device of ours and stored from a carbon or the
        # archive. Their answer is let in, live or at the catch-up. The store is
        # the account's own and asked afresh each time, so nothing here goes
        # stale.
        if {[catch {$store hasOwn [jid norm $fromBare]} wrote] == 0 && $wrote} { return 0 }
        # Someone a carrier knows ("Carriers"): a contact made over its own
        # invitation, who is in no roster yet.
        foreach mod [$message writers carriers] {
            if {![catch {$client $mod Vouches $fromBare} known] && $known} { return 0 }
        }
        # A MUX service's own headline (mux.tcl ServiceTraffic, since
        # 1.3.0-rc7): a room we just created, a channel we left, a room of
        # a service we are in a room of.
        if {[$client ask of knows $fromBare $stanza]} { return 0 }
        return 1
    }

    # Whether BARE is a user of a mail gateway (docs/protocol/mail-0.md):
    # the stanza is a mail, or the domain said the feature, to the chatmail
    # module, to the roster (a contact request) or in our server's list.
    # One that has not answered yet is none: another gateway's user would be
    # dropped for it, and a mail says itself that it is one.
    method mailGateway {bare {stanza ""}} {
        if {$stanza ne "" && [xsearch $stanza mail -ns $NS_MAIL -get node] ne ""} { return 1 }
        set domain [jid domain $bare]
        if {![catch {$client roster MailDomain $domain} is] && $is} { return 1 }
        if {[$client ask of relaysMail $domain]} { return 1 }
        if {[catch {$client search services} svcs]} { return 0 }
        foreach svc $svcs {
            if {[jid norm [dict get $svc jid]] eq $domain} {
                return [expr {$NS_MAIL in [dict getdef $svc features {}]}]
            }
        }
        return 0
    }

    # ---- a page of the archive -----------------------------------------

    # The bare JIDs (normalised) a page of the account archive shows we
    # wrote to: the `to` of each 1:1 message of ours on it with a body or
    # an encrypted payload, the rows messagestore hasOwn finds once
    # stored. The stranger rule admits them for the whole page
    # (CatchupPage), as it does once our row is in the store.
    method weWroteTo {results myBareJid} {
        set out [dict create]
        foreach resultNode $results {
            set msgNode [lindex [xsearch $resultNode forwarded -ns urn:xmpp:forward:0 message] 0]
            if {$msgNode eq ""} continue
            if {[xsearch $msgNode -get @type] in {groupchat error}} continue
            set from [xsearch $msgNode -get @from]
            set to [xsearch $msgNode -get @to]
            if {![jid valid $from] || ![jid valid $to]} continue
            if {![string equal -nocase [jid norm [jid bare $from]] $myBareJid]} continue
            if {[xsearch $msgNode body] eq "" && [xsearch $msgNode encrypted] eq ""} continue
            dict set out [jid norm [jid bare $to]] 1
        }
        return $out
    }

    # The account run's results the stranger rule dropped (CatchupPage),
    # by sender: a later page of the same run that shows we wrote to the
    # sender files them (takeHeld). Kept for the run in flight
    # only, StrangerHeldMax at most; a new run starts empty.
    method hold {fromBare resultNode} {
        set run [$message CatchupRun ""]
        if {$run eq ""} return
        if {[dict getdef $Held run ""] ne $run} {
            set Held [dict create run $run n 0 held {}]
        }
        if {[dict get $Held n] >= $::tacky_message::StrangerHeldMax} return
        dict set Held n [expr {[dict get $Held n] + 1}]
        set held [dict get $Held held]
        dict lappend held $fromBare $resultNode
        dict set Held held $held
    }

    # The held results of the senders $jids, in the order they came, and
    # forgotten; {} when the run in flight held none of theirs.
    method takeHeld {jids} {
        set run [$message CatchupRun ""]
        if {$run eq "" || [dict getdef $Held run ""] ne $run} { return {} }
        set held [dict get $Held held]
        set out {}
        foreach jid $jids {
            if {![dict exists $held $jid]} continue
            lappend out {*}[dict get $held $jid]
            dict unset held $jid
        }
        dict set Held held $held
        return $out
    }

    # Whether a page of our archive asked for the one-to-one chat $chatJid
    # alone (the chat opened, a jump, a search, a message by its id) is a
    # stranger's, by the walk's rule: nothing of it is filed then, and the
    # JID is remembered (opened), so that all of it is asked for
    # once they are no stranger (ask). Not where the page shows we
    # wrote to them, says of one message that its sender is a contact (a mail
    # gateway), or the chat has words here already: that chat is read as any.
    method withheld {chatJid mamResult} {
        set results [dict getdef $mamResult messages {}]
        if {![llength $results] || [IsMucChatJid $chatJid] || [dict exists $Admitted $chatJid]
                || [catch {jid norm [jid bare $chatJid]} bare]} { return 0 }
        set me [jid norm [jid bare [$client cget -jid]]]
        if {$bare eq $me || [$store hasSaid $chatJid]} { return 0 }
        set withheld 0
        set since ""
        set admit [dict exists [$self weWroteTo $results $me] $bare]
        if {!$admit} {
            foreach r $results {
                set msg [$client ingressAddresses [lindex [xsearch $r forwarded -ns urn:xmpp:forward:0 message] 0]]
                if {$msg eq "" || [jid norm [jid bare [xsearch $msg -get @from]]] ne $bare} continue
                set withheld [$self blocked $bare [AsALine $msg]]
                if {!$withheld} { set admit 1; break }
                set at [$message FromServerClock [ParseTimestamp \
                    [xsearch $r forwarded -ns urn:xmpp:forward:0 delay -ns urn:xmpp:delay -get @stamp]]]
                if {$at ne "" && ($since eq "" || $at < $since)} { set since $at }
            }
        }
        if {$admit} { dict set Admitted $chatJid 1 }
        if {$withheld} {
            jlog debug "MAM: a page of $chatJid held back: a stranger's, and messages_from_strangers is off"
            $self opened $bare $since
        }
        return $withheld
    }

    # A stranger's newest page was held back (pages): whether an older one
    # shows we wrote to them, MaxFillPages at most. If so the chat is read as
    # it was asked for ($request: pages.tcl's), else the answer is
    # that there is nothing.
    method readPast {request direction page mamResult} {
        set chatJid [dict get $request chat]
        if {[dict exists $mamResult error]} {
            set next ""
        } elseif {![$self withheld $chatJid $mamResult]
                && ([dict exists $Admitted $chatJid] || [$store hasSaid $chatJid])} {
            $message pages ask $request
            return
        } else {
            set next [if {[dict get $mamResult complete] || $page >= $::tacky_message::MaxFillPages} {} else {
                dict getdef $mamResult [expr {$direction eq "older" ? "first" : "last"}] ""}]
        }
        if {![$message pages tagLive [dict get $request tag]]} return
        if {$next eq ""} {
            set rows [$message pages rows $request]
            if {[dict getdef $mamResult error_condition ""] eq "store-failed" && [dict get $request onerror] ne ""
                    && ![llength $rows]} {
                {*}[dict get $request onerror] [$message ArchiveErrorText store-failed]
                return
            }
            {*}[dict get $request command] $rows
            return
        }
        $client mam queryChat $chatJid -max [dict get $request limit] [expr {$direction eq "older" ? "-before" : "-after"}] $next \
            -command [$client mam answering [mymethod readPast $request $direction [expr {$page + 1}]] \
                [$message pages lastWord $request]]
    }

    # ---- who was dropped -----------------------------------------------

    # What the rule dropped stays in the archive; whose it was is kept here
    # and in the store (module_state message/stranger_dropped, the JIDs, and
    # stranger_since, their stamps), so that it can be read once they are no
    # stranger (ask). StrangerDroppedMax are kept, who was dropped least
    # recently goes first. StrangerDroppedPerHour new ones are taken in an
    # hour, so that a flood from rotating JIDs cannot push out who wrote
    # before it. A JID held already moves to the newest end in memory alone:
    # a stranger's every stanza costs no read and no write.

    # A line of JID's stamped AT was dropped.
    method dropped {jid at} { $self Remember $jid $at 0 }
    # The user opened JID's chat, whose first line held back is stamped AT:
    # taken past the hour's.
    method opened {jid at} { $self Remember $jid $at 1 }

    method Remember {jid at opened} {
        $self ReadList
        if {[dict exists $Dropped $jid]} {
            set since [dict get $Dropped $jid]
            # One kept with no stamp: what came before this line is not known,
            # so a line gives it none, but an opened chat's page does.
            set earlier [expr {$at ne "" && ($since eq "" ? $opened : $at < $since)}]
            dict unset Dropped $jid
            dict set Dropped $jid [if {$earlier} {set at} else {set since}]
            if {$earlier} { $self KeepList }
            return
        }
        set now [tacky::clock seconds]
        set Taken [lmap t $Taken { if {$now - $t >= 3600} continue; set t }]
        if {!$opened && [llength $Taken] >= $::tacky_message::StrangerDroppedPerHour} {
            jlog debug "stranger rule: $jid not remembered, $::tacky_message::StrangerDroppedPerHour new JIDs taken this hour"
            return
        }
        lappend Taken $now
        dict set Dropped $jid $at
        while {[dict size $Dropped] > $::tacky_message::StrangerDroppedMax} { DropOldestKey Dropped }
        $self KeepList
    }

    method forget {jid} {
        $self ReadList
        if {![dict exists $Dropped $jid]} return
        dict unset Dropped $jid
        $self KeepList
    }

    method remembers {jid} { $self ReadList; dict exists $Dropped $jid }
    method since {jid} { $self ReadList; dict getdef $Dropped $jid "" }
    method remembered {} { $self ReadList; dict keys $Dropped }

    method ReadList {} {
        if {$Read} return
        set Read 1
        foreach {key var} {stranger_dropped jids stranger_since since} {
            if {[catch {[$client store] module_get_text [$client account_id] message $key} $var]} { set $var {} }
        }
        if {[catch {dict size $since}]} { set since {} }
        set Dropped [dict create]
        foreach jid $jids { dict set Dropped $jid [dict getdef $since $jid ""] }
    }

    method KeepList {} {
        set acc [$client account_id]
        if {[catch {[$client store] commit [list \
            [::tacky::core::storage::op_module_put_text $acc message stranger_dropped [dict keys $Dropped]] \
            [::tacky::core::storage::op_module_put_text $acc message stranger_since $Dropped]]} err]} {
            jlog warn "stranger rule: whose lines were dropped is not kept in the store: $err"
        }
    }

    # ---- the yes -------------------------------------------------------

    # roster <Changed>: one remembered may be a contact now; a whole roster
    # read (`clear`) may make any of them one.
    method rosterChanged {args} {
        array set opts {-action "" -jid ""}
        array set opts $args
        if {$opts(-action) eq "remove"} return
        set jids [if {$opts(-action) eq "clear" || $opts(-jid) eq ""} {
            $self remembered
        } else {
            list [jid norm [jid bare $opts(-jid)]]
        }]
        foreach jid $jids {
            if {[$self remembers $jid] && [$self Admits $jid]} { $self ask $jid }
        }
    }

    # Our server's list, a bookmark or a room join came: the same for the
    # bare domains held that are known by it now (knowsDomain).
    method domainsChanged {args} {
        foreach jid [$self remembered] {
            if {[string first @ $jid] < 0 && [$self knowsDomain $jid]} { $self ask $jid }
        }
    }

    # The account's walk is over: a yes given while there was no connection,
    # before a restart, or whose answer never came.
    method askAll {} {
        foreach jid [$self remembered] { if {[$self Admits $jid]} { $self ask $jid } }
    }

    # Whether $jid, whom the rule kept out, is no stranger any more
    # (isStranger, whatever the doors say: strangers let in altogether are no
    # yes to one). A bare domain by knowsDomain, not by the grace isStranger
    # gives one while our services are not known. A room is none of these: what
    # it relays is read by its own walk, and the archive asked for its
    # address alone would file a room's lines in a chat with nobody. What
    # cannot be told is no yes: the JID stays remembered.
    method Admits {jid} {
        if {[string first @ $jid] < 0} { return [$self knowsDomain $jid] }
        if {[$self knowsRoom $jid]} { return 0 }
        if {[catch {$self isStranger $jid [j message -type chat -from $jid]} stranger]} { return 0 }
        expr {!$stranger}
    }

    # $jid is no stranger now: all the rule held back of theirs is read from
    # our archive, from the first line it dropped (DroppedMarginUs before it:
    # its stamp may be our clock's) up to now, oldest first, whatever the chat
    # holds by then; rows here already are the archive's duplicates. With no
    # such stamp, an older build's, the newest page. The JID stays in the list
    # until the last page is filed, and what cannot be asked now is asked
    # after the next walk (askAll).
    method ask {jid} {
        if {![$message IsLive] || [$message NoArchive] || [dict exists $Asking $jid]
                || ![$self remembers $jid]} return
        jlog debug "$jid is no stranger now: asking the archive for what the stranger rule dropped"
        dict set Asking $jid [incr AskSeq]
        set since [$self since $jid]
        set q [if {$since eq ""} {list -max 50 -before ""} else {
            list -max [$message WalkMax $::tacky_message::ForwardPageMax] -start [FormatTimestampISO [$message ToServerClock [expr {$since - $::tacky_message::DroppedMarginUs}]]]
        }]
        $client mam queryChat $jid {*}$q -command [$client mam answering [mymethod Answered $jid $AskSeq $q 1 0] ""]
    }

    method Answered {jid run q page count mamResult} {
        if {[dict getdef $Asking $jid ""] ne $run} return
        if {[dict exists $mamResult error]} {
            dict unset Asking $jid
            jlog inform "what the stranger rule dropped of $jid did not come\
                ([dict getdef $mamResult error_condition ""]); asked again after the next walk"
            return
        }
        lassign [$message IngestMamBatch $jid $mamResult] parsed toStore
        if {[llength $toStore]} {
            # (a page's first line at the stamp of the last page's end is its younger)
            set toStore [$message MarkOlderThanStored $jid $mamResult $toStore [expr {$page > 1 ? 9223372036854775807 : ""}]]
            set in [dict get [$store store $toStore] inserted]
            $message FlushRuns
            incr count [llength $in]
            $message ReadByOwn $jid $in
            if {[llength $in]} { $message EmitTail $jid }
        }
        set span [$message StoredSpan $jid $parsed]
        $message SweepFetchedSpan $jid $span
        set last [dict getdef $mamResult last ""]
        set more [expr {![dict get $mamResult complete] && $last ne "" && [llength [dict get $mamResult messages]]}]
        if {![dict exists $q -start]} {
            if {$more} { $message PlaceFarEdgeHole $jid $span older }
            set more 0
        } elseif {$more && $page < $::tacky_message::DroppedPagesMax} {
            $client mam queryChat $jid {*}$q -after $last \
                -command [$client mam answering [mymethod Answered $jid $run $q [expr {$page + 1}] $count] ""]
            return
        }
        dict unset Asking $jid
        $self forget $jid
        if {$more && [llength $span]} {
            # The rest is asked for after the next walk.
            $message PlaceFarEdgeHole $jid $span newer
            $self opened $jid [dict get [lindex $span end] timestamp]
        }
        catch {$message mds resolve $jid}
        if {$count} { $client emit message <CatchupDone> -jid $jid -count $count }
    }

    # The stream went: no answer of it comes any more.
    method down {} { set Asking {} }
}
# The message module's own proc own_domain by its bare name.
namespace eval ::tacky_message_strangers { namespace path [list ::tacky_message {*}[namespace path]] }

# Whether the stranger rule of $client's message module keeps $fromBare's
# $stanza out (StrangerBlocked), $answered 1 for one we would answer, $call 1
# by the calls' door: what the modules ask that act on a stanza by themselves
# before the message module has it (omemo, muc, calls, jinglefile, captcha,
# roster, chatmail). It never raises, and what it cannot tell is out. A
# client that has no such rule (a component's, a stand-in's) keeps nobody out.
proc tacky_stranger {client fromBare stanza {answered 0} {call 0}} {
    set ask [if {$call} {list CallStrangerBlocked $fromBare $stanza} else {
        list StrangerBlocked $fromBare $stanza $answered}]
    if {![catch {$client message {*}$ask} blocked opts]} { return [expr {$blocked eq "1"}] }
    # (The rule itself answers whatever fails in it: an error here is a
    # client's that does not know the question.)
    if {[lrange [dict get $opts -errorcode] 0 1] in {{TCL LOOKUP} {TCL WRONGARGS}}} { return 0 }
    jlog warn "stranger rule: not answered for $fromBare, kept out: $blocked"
    return 1
}
