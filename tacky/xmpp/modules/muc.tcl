# tacky muc join -acc $jid -jid $room -nick $nick ?-password $pw? ?-history {maxstanzas N maxchars N seconds N since T}? ?-command $cb? ?-onerror $ecb?
# tacky muc leave -acc $jid -jid $room ?-status $text?
# tacky muc nick -acc $jid -jid $room -nick $newNick
# tacky muc status -acc $jid -jid $room ?-show $val? ?-status $text?
# tacky muc say -acc $jid -jid $room -body $text
# tacky muc pm -acc $jid -jid $occupantJid -body $text
# tacky muc subject -acc $jid -jid $room -body $text
# tacky muc invite -acc $jid -jid $room -to $jid ?-reason $text?
# tacky muc decline -acc $jid -jid $room -to $inviterJid ?-reason $text?
# tacky muc direct_invite -acc $jid -jid $room -to $jid ?-reason $t? ?-password $pw? ?-continue $bool? ?-thread $id?
# tacky muc request_voice -acc $jid -jid $room
# tacky muc answer_voice_request -acc $jid -jid $room -nick $nick ?-requester $jid? -allow $bool
# tacky muc kick -acc $jid -jid $room -nick $nick ?-reason $text? ?-command $cb?
# tacky muc role -acc $jid -jid $room -nick $nick -role $role ?-reason $text? ?-command $cb?
# tacky muc affiliation -acc $jid -jid $room -target $bareJid -affiliation $a ?-reason $t? ?-nick $n? ?-command $cb?
# tacky muc get_list -acc $jid -jid $room -what $what ?-command $cb? ?-onerror $ecb?
# tacky muc get_config -acc $jid -jid $room ?-command $cb? ?-onerror $ecb?   ;# cb gets a form dict
# tacky muc set_config -acc $jid -jid $room -form $formDict ?-command $cb? ?-onerror $ecb?
# tacky muc cancel_config -acc $jid -jid $room ?-command $cb? ?-onerror $ecb?
# tacky muc create_instant -acc $jid -jid $room ?-command $cb? ?-onerror $ecb?
# tacky muc destroy_room -acc $jid -jid $room ?-altRoom $jid? ?-reason $t? ?-password $pw? ?-command $cb?
# tacky muc get_registration -acc $jid -jid $room ?-command $cb? ?-onerror $ecb? ;# cb gets a form dict
# tacky muc set_registration -acc $jid -jid $room -form $formDict ?-command $cb? ?-onerror $ecb?
# tacky muc discover_rooms -acc $jid -jid $serviceJid ?-command $cb? ?-onerror $ecb?
# tacky muc reserved_nick -acc $jid -jid $room ?-command $cb?
# tacky muc set_avatar -acc $jid -jid $room ?-data $bytes? ?-type $mime? ?-command $cb? ?-onerror $ecb?
#
# tacky muc get_subject -acc $jid -jid $room
# tacky muc occupants -acc $jid -jid $room
# tacky muc occupant -acc $jid -jid $room -nick $nick
# tacky muc my_nick -acc $jid -jid $room
# tacky muc my_role -acc $jid -jid $room
# tacky muc my_affiliation -acc $jid -jid $room
# tacky muc has_voice -acc $jid -jid $room
# tacky muc is_joined -acc $jid -jid $room
# tacky muc rooms -acc $jid
# tacky muc room_info -acc $jid -jid $room      ;# MucRoomInfo: the room's disco#info
# tacky muc members -acc $jid -jid $room ?-command $cb? ?-onerror $ecb?  ;# owners, admins, members
# tacky muc search -acc $jid -jid $room -text $text ?-command $cb? ?-onerror $ecb?  ;# XEP-0055 at the room: {nick jid affiliation}
# tacky muc people -acc $jid -jid $room ?-senders 1?  ;# {list groups me people}: who to show (see "People", "The absent")
# tacky muc person -acc $jid -jid $room -occupant $room/$nick ?-occupant_id $id?
#   ;# one person, as `people` has them: who sent a message, joined or not (see "People")
#
# tacky listen muc <Joined> $cmd             ;# -jid $room -nick $myNick
# tacky listen muc <Left> $cmd               ;# -jid $room -nick $myNick -involuntary $bool -codes $codes ?-failed 1?
#   (-failed 1, since 1.2.8: a join that never completed, after the room had
#   told some of its occupants: they are gone with it; not a removal to
#   rejoin on)
# tacky listen muc <Error> $cmd              ;# -jid $room -error $errorType -stanza $stanza
#   -error nick-not-accepted (since 1.3.8, no stanza condition): the server
#   answered our join presence, or our nick change, bad-request or
#   jid-malformed, so it cannot take the nick (ejabberd's stringprep and an
#   emoji after Unicode 3.2); the join's -onerror says nick_not_accepted.
# tacky listen muc <Presence> $cmd           ;# -jid $room -nick $nick -occupant $dict
# tacky listen muc <Unavailable> $cmd        ;# -jid $room -nick $nick -reason $r -codes $codes -occupant $dict
# tacky listen muc <Subject> $cmd            ;# -jid $room -nick $nick -subject $text
# NOTE: MUC messages are delivered via message <New>, not muc events.
# tacky listen muc <InviteFailed> $cmd        ;# -jid $room -to $jid -error $condition -text $t
#   The room refused a mediated invite of ours (an error message with its id),
#   direct_invite's into a private MUX room included, or a direct one bounced.
# tacky listen muc <Invite> $cmd             ;# -jid $room -from $inviterJid -reason $t -password $pw -continue $thread
#   Fires for both XEP-0045 mediated invites and XEP-0249 direct ones (jabber:x:conference) -- identical event either way.
# tacky listen muc <Decline> $cmd            ;# -jid $room -from $declinerJid -reason $text
# tacky listen muc <NickChanged> $cmd        ;# -jid $room -oldNick $old -newNick $new -self $bool
# tacky listen muc <Kicked> $cmd             ;# -jid $room -nick $nick -actor $actorNick -reason $text
# tacky listen muc <Banned> $cmd             ;# -jid $room -nick $nick -actor $actorNick -reason $text
# tacky listen muc <ConfigChanged> $cmd      ;# -jid $room -codes $statusCodes
# tacky listen muc <RoomCreated> $cmd        ;# -jid $room
# tacky listen muc <Destroyed> $cmd          ;# -jid $room -altRoom $jidOrEmpty -reason $text
# tacky listen muc <Gone> $cmd               ;# -jid $room -error item-not-found|gone: an autojoin not made (JoinIfExists)
# tacky listen muc <VoiceRequest> $cmd       ;# -jid $room -from $jid -nick $nick -form $formDict
# tacky listen muc <AffiliationChanged> $cmd ;# -jid $room -target $bareJid -affiliation $new
# tacky listen muc <RoomInfo> $cmd           ;# -jid $room -info $MucRoomInfo, on each disco#info answer
# tacky listen muc <PeopleChanged> $cmd      ;# -jid $room: what `people` answers changed (once per burst)
#
# Our presence in a room (XEP-0045 7.7, XEP-0115 8.3,
# XEP-0153 4.1): the join and every later presence to the room carry what
# our own presence carries -- show, status, idle (XEP-0319), caps and the
# XEP-0153 photo hash (presence RoomChildren) -- and a change of it
# (presence <Own>: `presence set`, idle, mood, our photo; our caps,
# <DiscoChanged>) goes to each room we are in, once per turn, on a live
# stream (else at the resume; a fresh stream's joins carry it), and not to
# a room that has it already. `muc status` sets a room's show and status
# of its own, kept for that room in place of ours.
#
# For the other modules (not the wire):
#   $client muc SetPresenceExtension $room $key $nodes
#     ;# extension elements that ride our presences to the room once we
#     ;# are in (not the join's: status, nick, our presence's changes),
#     ;# kept under $key ({} takes them off), each change sent at once with
#     ;# what our presence carries: how groupcall says <muji/> without
#     ;# losing our show and status
#   $client bus subscribe $tag muc:presence $cmd
#     ;# -jid $room -nick $nick -self 0|1 -stanza $stanza: every available
#     ;# presence of a room we track, raw, once the occupant is recorded
#     ;# (its real JID read by RealJid), for a module's own elements
#   $client muc JoinHidden -jid $room -nick $nick ?-history H? -command $cb
#     ;# a room tacky uses itself (a group call's own room): never
#     ;# bookmarked, listed (`rooms`), archived, stored or reported to the
#     ;# host -- its events go on the bus alone, as mucHidden:<Event> (and
#     ;# mucHidden:presence), and its messages are dropped. $cb gets
#     ;# {jid J nick N created 0|1} once in (created: the service made the
#     ;# room for us, status 201), or {error condition} for a refusal,
#     ;# {error left|removed|destroyed|disconnected} for a join that
#     ;# ended before the room had us, {error superseded} for one another
#     ;# join of the room has taken the place of (nothing ended)
#     ;# ({error conflict} at once for a room we are in or joining as
#     ;# ourselves)
#   $client muc CreateRoom -jid $room -nick $nick ?-config {var value ..}? -command $cb -onerror $ecb
#     ;# a new hidden room of ours, configured (fields the service lacks
#     ;# skipped) before anyone can enter; $cb gets the room JID, $ecb a
#     ;# reason; a room that already exists is an error, and is left
#   $client muc FindService -command $cb    ;# our server's MUC service, "" if none
#   $client muc SpaceOf $room               ;# the XEP-0503 space its disco#info names, "" if none
#   $client muc KindOf $room                ;# the kind its https://ns.another.im/room/1 form names, "" if none
#   $client muc RealJid $room $nick         ;# an occupant's real JID, "" when hidden
#   $client muc MentionIds $room $nick
#     ;# {occupantId realBareJid} of the occupant here under $nick, for a
#     ;# XEP-0513 mention of them: the id only where the room vouches for
#     ;# it (TrustsOccupantId), the JID only where the room shows it; {}
#     ;# when no one is here under that nick
#   $client muc KnownOccupantId $room $realBareJid
#     ;# the occupant id the room last vouched for them, "" if unknown: a
#     ;# mention of someone not here
#   $client muc SenderRealJid $room $nick $occupantId
#     ;# the real bare JID behind a room message's sender, "" when the room
#     ;# shows none: by the occupant id (learnt, or the occupant here under
#     ;# it), else the occupant here under $nick; never the nick's words
#   $client muc NickOfMention $room $occupantId $realBareJid
#     ;# the nick of the occupant here a XEP-0513 mention names, by the
#     ;# occupant id the room vouches for or else by real JID; "" if none
#   $client muc Moderates $room $nick $occupantId $history
#     ;# whether the occupant here under $nick moderates the room (role
#     ;# moderator, or affiliation owner or admin, XEP-0045 5.1-5.2): where
#     ;# the room vouches for occupant ids the stanza's id must be theirs;
#     ;# elsewhere a stanza from history ($history 1: the join replay, the
#     ;# archive) never counts, whoever holds the nick now may not have
#     ;# sent it; 0 for anyone not here
#   $client muc OccupantFeatures $room $nick
#     ;# {known {feature ...}} as the occupant's caps resolve, or unknown
#     ;# (no caps named, not resolved, nobody under that nick)
#   $client muc IsGuest $room $realBareJid
#     ;# 1 when $room, a MUX room or channel we hold, marked them a guest
#     ;# (<guest xmlns='https://ns.another.im/mux/0'/> in their item:
#     ;# presence, muc#admin lists), since the OM round; a mark from any
#     ;# other room counts for nothing (since 1.3.5)
#   $client muc IsGuestInSomeRoom $realBareJid
#     ;# 1 when some such room or channel we hold marked them a guest
#   $client muc IsHidden $room
#   $client muc MemberList $room
#     ;# {list L members {bareJid affiliation ...}}: who reads a private
#     ;# room (see "Who reads the room"), L as OmemoRoomStatus.member_list;
#     ;# muc:<MembersChanged> -jid $room on the bus says when it changed
#   $client muc RoomsOfMember $realBareJid  ;# the rooms they are a member of
#   $client muc FetchMembers $room          ;# ask a private room's lists again
#   $client muc RoomReasons $room
#     ;# why its readers aren't known ({unknown}, not_members_only,
#     ;# anonymous), {} when they are: by its disco#info this connection,
#     ;# else by what it said before (kept); muc:<PrivacyChanged> -jid $room
#     ;# -was $reasons -reasons $reasons on the bus says when that changed
#   $client muc PrivacyOf $room
#     ;# {known live members_only non_anonymous occupant_id}, the same way
#   $client muc AddPersonField $name $cmd
#     ;# $name on every person `people` lists: {*}$cmd $room $realBareJid,
#     ;# the JID "" where the room shows none (tacky_omemo's `keys`)
#   $client muc OnSubscriberChanged $room $userBareJid $nick 0|1
#     ;# the room's MUC/Sub subscribers node (mucsub.tcl): who `people`
#     ;# lists among the absent; the JID "" where the room names them by nick
#   $client muc SetPeopleTimes $graceMs $staleMs   ;# the suites' clock
#   $client muc PeopleChanged $room
#     ;# what `people` answers for $room changed (a hook's field, the
#     ;# members): one <PeopleChanged> once the burst is over

tacky::type tacky_muc {
    variable client

    # roomJid -> dict: nick, myOccupantId, subject, joined, leaving,
    # occupants (dict nick->occupantDict), serial (this join's number),
    # pinging and nextPing (XEP-0410), info and infoPending (the room's
    # disco#info: {fetched features name form}), avatarCheck (XEP-0486)
    # Each occupantDict: {nick $n jid $fullJid role $r affiliation $a show $s
    # status $st occupant_id $id}, occupant_id as the stanza had it (Shown
    # withholds it where the room does not vouch)
    variable Rooms -array {}

    # ejabberd's MUC/Sub (urn:xmpp:mucsub:0): what we learn of a room we are
    # subscribed to and not joined, from the events the mucsub module hands
    # here (OnSubscribed*). roomJid -> dict: subject, occupants (as Rooms'),
    # myOccupantId (learnt from the echo of our own send), info and asked
    # (its disco#info, asked once a session). Not "joined": everything that
    # needs our presence in the room still looks at Rooms alone; the room's
    # live traffic takes over while we are joined (the service stops the
    # events then).
    variable SubRooms -array {}
    # roomJid -> {realBareJid 1 ..}: the members a MUX room marked as
    # guests (NoteGuest).
    variable Guests -array {}
    # room -> 1 while the disco#info SubRoom asked of it is unanswered, and
    # room -> the commands held for its answer (HoldForSubRoomInfo).
    variable SubInfoPending -array {}
    variable SubHeld -array {}

    # roomJid -> the {command onerror} pairs of a pending join, one per
    # `join` asked of the room while it was pending; answered together,
    # once, by AnswerJoin (never left unanswered: a host awaiting the
    # token would hang on it, since nothing times a request out).
    variable JoinCallbacks -array {}

    # roomJid -> the `after` that gives a pending join up ("" while the
    # join's clock is held: the entry is what makes the room joining)
    variable JoinTimers -array {}
    # roomJid -> {at ms}: when, on the running clock (MonoCmd), its timer
    # was armed, and for how long.
    variable JoinArmedAt -array {}

    # roomJid -> until when (ms) a CAPTCHA before the user holds its join
    # (HoldJoin), on the stream the challenge came on.
    variable JoinHeldTo -array {}

    # How long a room has to answer a join.
    typevariable JoinTimeoutMs 60000
    # The most of a subscribed room's messages held for its disco#info
    # (HoldForSubRoomInfo); past it they are read at once.
    typevariable SUB_HELD_MAX 500

    # The clock a pending join's wait runs on, as iq.tcl's requests' do
    # (`iq live`): live while a stream is up, when the room has
    # JoinTimeoutMs to answer; offline while the link is down and being
    # brought back (conn <State> waiting, offline, connecting and the
    # rest), when the join waits for a session, not for the room, as long
    # as a request does (iq -offline-timeout) -- a join asked then is only
    # in the session's queue, and one asked before went down with the
    # link, its answer (or its rewrite on a fresh stream, OnFreshStream)
    # still to come; held while the host has suspended the session (conn
    # suspend), when no clock runs. Every move re-arms each pending join
    # from scratch: the room gets its full time once the stream is back.
    variable JoinClock live
    # The running clock, in milliseconds: the stream core's monotonic one,
    # which stops while the machine sleeps. Tcl's `after` runs on the wall
    # clock, so a phone that slept with a join pending had its timer due
    # at the wake, before the stream had a turn to hand over the room's
    # answer the kernel held for it; JoinTimedOut waits out what the
    # running clock says is left (a test sets another command).
    typevariable MonoCmd {tacky::core::stream now}
    # Fired this much earlier on the running clock than armed for: the
    # machine slept.
    typevariable JoinSleptSlackMs 1000

    # XEP-0410 self-pings: a joined room silent for PingIdleMs is pinged;
    # a transient failure asks again after PingRetryMs; the rooms are
    # looked over every PingTickMs.
    typevariable PingIdleMs 600000
    typevariable PingRetryMs 60000
    typevariable PingTickMs 60000
    variable PingTimer ""
    # When each room was last heard from as an occupant hears it (Touch:
    # its presences, its groupchat, our reflection), in microseconds; kept
    # past the room's state, so a <Left> can say since when we may have
    # missed its traffic (HeardAt, message OnMucLeft).
    variable Heard -array {}
    # Signs that a room we think we are in no longer has us, each answered
    # with a self-ping rather than the idle wait: a MUC/Sub
    # message from it (HeardAsSubscriber: ejabberd sends none to an account
    # any of whose resources is an occupant), and a message of ours to it that
    # nothing from the room followed within ReflectWaitMs (NoteOwnGroupchat:
    # the room reflects an occupant's groupchat; one from a subscriber that
    # is no occupant it takes, and sends back to no one of ours). A room
    # is pinged so at most once per PingRetryMs (HintPinged: room -> ms).
    typevariable ReflectWaitMs 20000
    variable ReflectChecks {}
    variable HintPinged {}
    # room -> the `after` that gives up a nick change not answered (NickOverdue).
    variable NickTimers {}
    # The self-pings of a resume, waiting for the replay behind <resumed/>.
    variable ResumePings ""
    # The leave of the rooms a fresh stream found us in (OnFreshStream).
    variable StaleTimer ""
    # The old session's room joins a fresh stream held back, as judged
    # (OnFreshStream), waiting for the turn after the <Ready>; the stream
    # they were judged for (StreamSerial, moved by every fresh stream and
    # every disconnect).
    variable RejoinTimer ""
    variable StreamSerial 0
    # The old session's room messages a fresh stream held back, by room,
    # waiting for the room's self-presence (OnFreshStream), and the timers
    # that write them anyway after HeldSendMs.
    variable HeldSends -array {}
    variable HeldSendTimers {}
    typevariable HeldSendMs 30000
    # Rooms ever joined hidden in this process (JoinHidden): room -> 1. Not
    # the room's state, so neither OnDisconnect nor a plain join clears it:
    # a group call's room the old session joined is never rejoined as a
    # room of the host's from the replay (OnFreshStream).
    variable HiddenEver -array {}

    # Tells one join of a room from the next, for answers still in flight.
    variable JoinSerial 0
    # Numbers each join presence's id (Rooms joinId): a refusal carrying
    # another id answers some other presence of ours, not the join.
    variable JoinIdSeq 0
    # The ids of the joins given up on this stream without a leave of ours
    # (superseded, refused, the room's state dropped), by room: a room that
    # answers one of them late has us, and is left (AbandonedJoinAnswered).
    variable Abandoned -array {}

    # A `members` call's three lists as they come in, by tag.
    variable MembersPending -array {}

    # Rooms we do not know whose mediated invitation, naming a contact or
    # the room's own occupant, waits on their disco#info (VetInvite), so a
    # burst asks each room once: {stanza S mucX X tell 0|1 archived R}, S
    # the live invitation ("" for none yet), R the newest archived result
    # (ArchivedInvite, "" for none). `ask` numbers the question whose answer
    # counts, `lost` is 1 once it ended with no stream to carry it.
    variable InviteVetting -array {}
    # Rooms whose archived invitation is being filed now that they answered
    # as a conference (OnInviteVetted, ArchiveVetted).
    variable ArchiveVetted -array {}

    # Invitations we sent, by their message's id: {room to sent-ms ?direct?}.
    # The room's only word on a mediated one is a refusal, an error message
    # with that id (ejabberd's not-allowed where invitations are the owners'
    # and admins'), told as <InviteFailed> rather than dropped with the
    # room's other errors. A direct one (`direct`) bounced
    # by its addressee or the addressee's server (an unreachable server
    # over s2s) is told the same way. Kept ten minutes; pruned as
    # invitations go out.
    variable SentInvites -array {}
    variable InviteSeq 0
    variable MembersSerial 0

    # The largest room avatar set_avatar sends (the avatar module keeps
    # nothing larger either).
    typevariable AvatarMaxBytes 1048576

    # Cap on occupants tracked per room; new ones past it are dropped.
    typevariable MaxOccupants 10000
    # A gateway room's own form on its disco#info (LearnKind).
    typevariable NS_ROOM_KIND https://ns.another.im/room/1

    # Rooms joined hidden (JoinHidden): room -> 1. Kept past the room's
    # state until the events that report it gone are out, so they are
    # routed hidden too (ForgetHidden); a plain join of the room clears it.
    variable Hidden -array {}
    # Counts every member list asked, for all rooms and joins: a reply is
    # taken only by the ask it answers (Rooms memberSerial), not by a later
    # join's whose entry starts afresh.
    variable MemberSerial 0
    # roomJid -> the JoinHidden caller's command, answered with a dict.
    variable JoinResults -array {}
    # room -> the bookmark row it had before accept_invite bookmarked it
    # ("" for none), until the join that followed came in or was refused:
    # a refused one is undone (UndoAcceptedInvite).
    variable AcceptedInvites -array {}
    # Set by JoinHidden for the `join` it makes, which takes it.
    variable JoiningHidden 0
    # Set by JoinIfExists for the `join` it makes, which takes it: the
    # presence waits for the room's disco#info, and a room that says it does
    # not exist is not joined.
    variable JoiningExisting 0
    # room -> 1 once its <Destroyed> was told, until our own destroy_room's
    # answer (which tells it for a room that sent no <destroy/> presence)
    # or a new join of the room.
    variable DestroyTold -array {}
    # XEP-0045 §7.12: room -> our reserved nick there ("" for none), as the
    # room answered disco#info node x-roomuser-item this session, and the
    # rooms asked (ReservedAsked) so a session asks each room once.
    variable ReservedNick -array {}
    variable ReservedAsked -array {}
    # A MUC service whose rooms have no x-roomuser-item node (ejabberd
    # answers "Invalid node name", item-not-found, for a room that exists):
    # service -> 1, and its rooms are not asked again for the client's
    # life. A room's
    # refusal counts once the room is known to exist -- its disco#info
    # answered -- since a room that is not there refuses the node too:
    # ReservedRefused holds the refusals of this session until then.
    variable ReservedNoNode -array {}
    variable ReservedRefused -array {}
    # Our server's MUC service, found once per session (FindService): its
    # JID once ServiceFound, and the callers waiting on the probe.
    variable ServiceJid ""
    variable ServiceFound 0
    variable ServiceWaiters {}
    # A probe that met an error reply (offline, the account disabled, the
    # server refusing) finds nothing for its waiters but leaves no answer
    # behind: the next caller asks again.
    variable ServiceProbeError 0

    # People (`people`): name -> the command of a field added to every
    # person (AddPersonField); roomJid -> the `after` of a <PeopleChanged>
    # still to go out.
    # XEP-0503: room -> the space its disco#info names, as read (SpaceOf).
    variable SpaceOfRoom -array {}
    # room -> the kind its https://ns.another.im/room/1 form names, as read (KindOf).
    variable KindOfRoom -array {}
    # room -> the name its disco#info identity gives, as read (NameOf).
    variable NameOfRoom -array {}
    # XEP-0452 notifications told already (room|id|body), the latest 256.
    variable MentionsTold {}
    variable PersonFields {}
    variable PeopleDue -array {}
    # The absent (`people`, "The absent"): roomJid -> the roster; roomJid
    # -> 1 once its lists were asked this session; roomJid -> the `after`
    # of its save. Leaving: roomJid -> nick -> {occ timer}, a leave in its
    # grace (NoteLeave). Snapshot: roomJid -> {occupants timer}, a lost
    # stay's occupants (SnapshotTake).
    variable Absent -array {}
    variable AbsentAsked -array {}
    # room -> {at MS nicks {NICK JID ..}}: its MUC/Sub subscribers as it last
    # listed them, JID "" for a nick listed twice or with no real JID;
    # room -> {{nick cmd} ..} that wait for the list (AskSubscribers); and
    # {room nick} -> when it may be asked again after a list without the
    # nick, nick "" for a room that refused.
    variable SubscriberNicks -array {}
    variable SubscribersAsked -array {}
    variable SubscribersMissed -array {}
    variable AbsentSaveDue -array {}
    # roomJid -> when (ms) its roster was last written, and how far apart two
    # writes of it are, each being the whole roster.
    variable AbsentSavedAt -array {}
    typevariable AbsentSaveMs 1000
    variable PeopleFetchDue -array {}
    variable Leaving -array {}
    # roomJid -> j:REALJID or o:OCCUPANTID -> {nick 1 ..}: whose leaves those
    # are, so that who is back is looked up, not searched for (LeaveBack).
    variable LeavingBy -array {}
    variable Snapshot -array {}
    variable LeaveGraceMs 5000
    # 1 while an <Unavailable> in its grace is told (emit says no change).
    variable QuietPeople 0
    variable StaleMs 60000
    typevariable AbsentMax 2000
    typevariable SendersRows 2000
    typevariable SendersMax 200
    # roomJid -> {occupantId realBareJid ...}: the real JID the room vouched
    # an occupant-id for (LearnOccupant), what the store's muc_occupant
    # state holds of it read so far; "" for an id the store knows nothing
    # of. Not the room's state, so OnDisconnect leaves it.
    variable KnownOccupants -array {}
    # {room occId} -> {after HOLDERS}, an occupant id the room gave to
    # another person than the one it named first (NoteTaken). Module state
    # muc_occupant_taken, read whole, once.
    variable TakenOccupants -array {}
    variable TakenRead 0
    # roomJid -> {nick usSince}: when each occupant now present came in
    # (our clock, microseconds), for a room that vouches for no occupant
    # ids (here_since): XEP-0308 §5 takes a correction there from the same
    # nick only for a message sent since that occupant joined.
    variable HereSince -array {}
    # room -> {nick -> the caps ver (caps peerKey) of the occupant's latest
    # presence}: what message.tcl asks (OccupantFeatures) before it asks a
    # room's private chat for receipts and markers. Memory only; a nick
    # gone from the room answers unknown, and a room's map is started again
    # past twice MaxOccupants.
    variable OccVers -array {}

    # An anonymous account's rooms at a <Disconnect>: room -> {nick
    # password}, joined again at the next fresh stream (GuestRejoin).
    variable GuestRooms {}

    # room -> {nick password occupant-id} of a stay of ours this process saw end (we
    # left, were put out, or the client disconnected): a private message
    # to one of its occupants joins it again under that nick (PmGate),
    # though no bookmark or subscription names it. This silent rejoin is
    # the intended rule, not an oversight: a room takes a PM only from an
    # occupant, so the PM goes from inside the room or not at all.
    # Memory-only, started again past 1024 rooms.
    variable PastStay -array {}

    # The link went (conn <State> other than connected) and the stream
    # that came back has not said yet whether it resumed (<Resumed>) or is
    # fresh (<Ready>): the session's <State> connected reaches the host
    # before the modules' <Ready>, so a send the host makes on it would
    # find the rooms as the old session left them, a room marked joined
    # by a stream gone and its private message written ahead of the
    # rejoin. PmGate's and LineGate's asks in that gap wait in GateLater
    # ({room onOk onFail gate ?replay?} each) and are asked again once the
    # stream has settled the rooms (FlushGateLater).
    variable LinkGap 0
    variable GateLater {}
    # room -> the lines waiting, though we are in it, for what it is
    # (LineGate, Rooms infoWait): asks as GateLater's.
    variable InfoWaiters -array {}
    # room -> 1: an open room whose configuration changed (ConfigChanged, a
    # submit of ours that makes it private), until it has said what it is
    # now: over errors, and over a reconnect.
    variable Changed -array {}
    variable GateLaterTimer ""

    option -client -readonly yes

    constructor args {
        $self configurelist $args
        set client $options(-client)
        $client bus subscribe $self <Disconnect> [mymethod OnDisconnect]
        $client bus subscribe $self <Resumed> [mymethod OnResumed]
        $client bus subscribe $self <Ready> [mymethod OnFreshStream]
        $client bus subscribe $self conn:<State> [mymethod OnConnState]
        # Our presence's changes reach the rooms (the header).
        $client bus subscribe $self presence:<Own> [mymethod OwnChanged]
        $client bus subscribe $self messagestore:<Inserted> [mymethod OnStoreInserted]
        $client bus subscribe $self message:<Cleared> [mymethod OnStoreInserted]
        $client bus subscribe $self <DiscoChanged> [mymethod OwnCapsChanged]
        # XEP-0045 6.1 and XEP-0249 2: a client that joins rooms and takes
        # direct invitations says so.
        $client caps addFeature http://jabber.org/protocol/muc
        $client caps addFeature jabber:x:conference
    }

    destructor {
        catch {$client bus unsubscribe $self}
        foreach t [array names JoinTimers] { tacky::clock after cancel $JoinTimers($t) }
        foreach r [array names PeopleDue] { tacky::clock after cancel $PeopleDue($r) }
        $self AbsentFlush
        foreach r [array names PeopleFetchDue] { tacky::clock after cancel $PeopleFetchDue($r) }
        foreach r [array names Leaving] { $self LeavesDrop $r }
        foreach r [array names Snapshot] { tacky::clock after cancel [dict get $Snapshot($r) timer] }
        if {$PingTimer ne ""} { tacky::clock after cancel $PingTimer }
        tacky::clock after cancel $ResumePings
        tacky::clock after cancel $StaleTimer
        tacky::clock after cancel $RejoinTimer
        tacky::clock after cancel $GateLaterTimer
        tacky::clock after cancel $OwnDue
        tacky::clock after cancel $OwnIdleDue
        foreach r [array names InfoRetryTimers] { tacky::clock after cancel $InfoRetryTimers($r) }
        dict for {- t} $HeldSendTimers { tacky::clock after cancel $t }
        dict for {- t} $ReflectChecks { tacky::clock after cancel $t }
        dict for {- t} $NickTimers { tacky::clock after cancel $t }
    }

    method OnDisconnect {args} {
        incr StreamSerial
        $self AbsentFlush
        # An anonymous account has no bookmarks to come back by: the rooms
        # it is in are kept to join again at the next fresh stream
        # (GuestRejoin).
        if {![catch {$client anonymous} a] && $a} {
            foreach room [array names Rooms] {
                if {![dict get $Rooms($room) joined] || [dict get $Rooms($room) leaving]
                        || [info exists Hidden($room)]} continue
                dict set GuestRooms $room [list [dict get $Rooms($room) nick] \
                    [lindex [dict getdef $Rooms($room) enter {}] 0]]
            }
        }
        array unset Abandoned *
        tacky::clock after cancel $RejoinTimer
        set RejoinTimer ""
        $self CancelPingTimer
        foreach room [concat [array names JoinCallbacks] [array names InfoWaiters]] {
            $self FailJoin $room "Disconnected"
        }
        $self FailGateLater
        foreach room [array names Rooms] {
            if {![info exists Hidden($room)]} { $self SnapshotTake $room }
            $self NotePastStay $room
            $self LeavesDrop $room
        }
        array unset AbsentAsked *
        array unset SubscriberNicks *
        array unset SubscribersMissed *
        array unset Rooms *
        array unset JoinCallbacks *
        # Answered once every module has let go of the stream.
        foreach room [array names JoinResults] {
            tacky::clock after idle [list apply {{self room cmd} {
                if {[catch {$self EndJoinResult $room $cmd disconnected} err]} {
                    jlog debug "muc: a hidden join's caller: $err"
                }
            }} $self $room $JoinResults($room)]
        }
        array unset JoinResults *
        array unset Hidden *
        array unset ReservedNick *
        array unset ReservedAsked *
        array unset ReservedRefused *
        set ServiceFound 0
        set ServiceJid ""
        dict for {- t} $ReflectChecks { tacky::clock after cancel $t }
        set ReflectChecks {}
        foreach t [array names JoinTimers] { tacky::clock after cancel $JoinTimers($t) }
        array unset JoinTimers *
        array unset JoinArmedAt *
        array unset JoinHeldTo *
        # A subscribed room's subject outlives the stream (the service tells
        # it again only on a change); who is in it and what it does are
        # asked again.
        # What waited for a room's answer goes now, read by what is known.
        foreach room [array names SubHeld] { $self ReleaseSubHeld $room }
        array unset SubInfoPending *
        foreach room [array names SubRooms] {
            dict set SubRooms($room) occupants {}
            dict set SubRooms($room) members {}
            dict set SubRooms($room) memberList none
            dict set SubRooms($room) asked 0
            dict set SubRooms($room) info [dict create fetched 0 features {} name "" form {}]
        }
    }

    # A fresh stream (<Ready>; a resumed one is <Resumed>) is a new session,
    # and the server took the old one's rooms away with it: under
    # -autoreconnect no <Disconnect> came between to say so. A room still
    # marked joined is one we are no longer in -- its occupants frozen at the
    # drop, those who came since never seen, and bookmarks not re-entering it
    # since it reads joined -- so it is left as a room that put us out is:
    # <Left>, involuntary, on which bookmarks rejoins an autojoin room. Once
    # the <Ready> is through, so the modules that drop their own room state
    # on it (groupcall) have done so, quietly, before they hear <Left>. A
    # join still pending was asked on this stream or times out as any other.
    #
    # The old session's room joins the fresh stream held back rather than
    # replaying them (sm.tcl FreshReplay: a join repeated raw was a second
    # join beside the one bookmarks makes, and the room replayed its history
    # for it, without the history rule of `join`) are judged here, against
    # the rooms as the old session left them, and done in the turn after
    # the <Ready>, the initial presence out:
    #   a join still pending here under the same nick: our own, its answer
    #       still awaited; written again as it was (its <history/> chose
    #       by the same rule) -- unless the user left the room meanwhile
    #       (`leave` while the link was down: its presence went to the
    #       pending queue, where FreshReplay does not see it take the
    #       join back), then dropped
    #   a room we are in or joining under another nick here, a room joined
    #       hidden in this process (a group call's), an autojoin bookmark
    #       (bookmarks joins it this session): dropped
    #   any other room: joined through `join`, so the history rule applies
    #       and the room is tracked -- unless a join of this session got to
    #       it first
    #
    # The old session's room messages the fresh stream held back with the
    # joins (a room takes a message from an occupant only, and a server may
    # bind the fresh session a resource no occupant has: MongooseIM's Bind 2
    # does, and refused the replay with not-acceptable) wait in HeldSends
    # for the room's self-presence on this session and are written then; a
    # room this session is not to join again (no autojoin bookmark, no join
    # of the old session's to redo) gets its messages at once.
    method OnFreshStream {args} {
        incr StreamSerial
        set OwnOwed 0
        # A line that waited in a room for what it is waits for the room
        # on this stream.
        foreach room [array names InfoWaiters] {
            lappend GateLater {*}$InfoWaiters($room)
            unset InfoWaiters($room)
        }
        # So does one that waited to hear what the room is (AskRoom).
        foreach room [array names AskWaits] {
            unset AskWaits($room)
            if {![$self Heard $room]} { lappend GateLater [list $room {*}[AskNone] LineGate 0] }
        }
        # The sends held since <State> connected are asked again at idle,
        # as one the host makes just after this <Ready> is (GapClosed).
        $self GapClosed
        if {[dict size $GuestRooms]} {
            set again $GuestRooms
            set GuestRooms {}
            tacky::clock after idle [list apply {{self again} {
                dict for {room v} $again { $self GuestRejoin $room {*}$v }
            }} $self $again]
        }
        $self AskInvitingAgain 1
        array unset Abandoned *
        array unset AbsentAsked *
        array unset SubscriberNicks *
        array unset SubscribersMissed *
        # What a pending join heard of the room was the old session's (the
        # occupants shown it, a stay of ours it saw, that it was there:
        # RoomWasThere): the join's answer on this one brings its own.
        foreach roomJid [array names Rooms] {
            if {[dict get $Rooms($roomJid) joined]} continue
            $self TellFailedJoin $roomJid
            dict set Rooms($roomJid) occupants [dict create]
            # (asked again below, as one whose answer is still out)
            if {[dict get $Rooms($roomJid) info fetched]} {
                dict set Rooms($roomJid) info fetched 0
                dict set Rooms($roomJid) infoPending 1
            }
            dict set Rooms($roomJid) told 0
            dict set Rooms($roomJid) stray ""
        }
        array unset JoinHeldTo *
        $self SetJoinClock live
        array unset ReservedNick *
        array unset ReservedAsked *
        array unset ReservedRefused *
        tacky::clock after cancel $RejoinTimer
        set RejoinTimer ""
        set actions {}
        set sends {}
        if {![catch {$client conn TakeRejoins} held]} {
            foreach node $held {
                if {[dict get $node tag] eq "message"} {
                    lappend sends $node
                    continue
                }
                set action [$self JudgeRejoin $node]
                if {$action ne ""} { lappend actions $action }
            }
        }
        foreach node $sends {
            # A private message (room@service/nick) is its room's too: held
            # for the room's self-presence as its groupchat is, or, for a
            # room this session is not joining again, sent once we are in
            # it (PmGate), never at once as from outside the room.
            set to [xsearch $node -get @to]
            set room [jid norm [jid bare $to]]
            set pm [expr {[jid resource $to] ne ""}]
            set back [expr {[info exists HeldSends($room)]
                || ![catch {$client bookmarks autojoin -jid $room} auto] && $auto in {1 true}}]
            # A join of the old session's redone here (resend, join) brings
            # its self-presence; a send action an earlier message of the
            # same room got is none, and the next one goes the same way.
            foreach action $actions {
                if {[lindex $action 0] in {resend join} && [lindex $action 1] eq $room} {
                    set back 1
                }
            }
            if {$back} {
                lappend HeldSends($room) $node
                tacky::clock after cancel [dict getdef $HeldSendTimers $room ""]
                dict set HeldSendTimers $room [tacky::clock after $HeldSendMs [mymethod FlushHeldSends $room]]
            } elseif {$pm} {
                lappend actions [list pm $room $node]
            } else {
                lappend actions [list send $room $node]
            }
        }
        # A join pending here that went out on the old stream and that no
        # held join covers was acked there (out of the queue FreshReplay
        # hands back): the room's answer went to the dead session, so its
        # presence is written again on this one, as the join asked it. One
        # written while no stream was up is in the session's pending queue
        # and goes out on this stream by itself.
        foreach roomJid [array names Rooms] {
            if {[dict get $Rooms($roomJid) joined] || [dict get $Rooms($roomJid) leaving]
                    || ![dict getdef $Rooms($roomJid) wroteLive 0]
                    || ![info exists JoinTimers($roomJid)]} continue
            set covered 0
            foreach action $actions {
                if {[lindex $action 0] eq "resend" && [lindex $action 1] eq $roomJid} {
                    set covered 1
                }
            }
            if {!$covered} {
                lappend actions [list rewrite $roomJid [dict get $Rooms($roomJid) serial]]
            }
        }
        if {[llength $actions]} {
            set RejoinTimer [tacky::clock after idle [mymethod Rejoin $StreamSerial $actions]]
        }
        # A room asked what it is on the old session, whose answer went with
        # it: asked again now, not when the request's clock runs out. A join
        # that waits for it (JoinIfExists) stood still for that minute, as
        # every autojoin room did after a server's clean restart (put out
        # with 332, asked at once into the closing stream).
        foreach roomJid [array names Rooms] {
            if {[dict get $Rooms($roomJid) joined] || [dict get $Rooms($roomJid) leaving]
                    || ![dict get $Rooms($roomJid) infoPending]} continue
            dict set Rooms($roomJid) infoPending 0
            dict set Rooms($roomJid) infoFrom [expr {$InfoAskSeq + 1}]
            $self FetchRoomInfo $roomJid
        }
        set stale {}
        foreach roomJid [array names Rooms] {
            if {[dict get $Rooms($roomJid) joined]} {
                lappend stale $roomJid [dict get $Rooms($roomJid) serial]
            }
        }
        if {$stale eq ""} return
        tacky::clock after cancel $StaleTimer
        set StaleTimer [tacky::clock after idle [mymethod LeaveStale $stale]]
    }

    # What to do with one held join (OnFreshStream): {resend room serial
    # node}, {join room nick password}, or "" to drop it.
    method JudgeRejoin {node} {
        set to [xsearch $node -get @to]
        set room [jid norm [jid bare $to]]
        set nick [jid resource $to]
        if {$room eq "" || $nick eq ""} { return "" }
        if {[info exists Rooms($room)]} {
            if {[dict get $Rooms($room) leaving]} {
                jlog debug "$room: the old session's join dropped (the room was left)"
                return ""
            }
            if {![dict get $Rooms($room) joined] && [dict get $Rooms($room) nick] eq $nick} {
                jlog debug "$room: the old session's join is still awaited; sent again"
                return [list resend $room [dict get $Rooms($room) serial] $node]
            }
            jlog debug "$room: the old session's join dropped (the room is ours already)"
            return ""
        }
        if {[info exists HiddenEver($room)]} {
            jlog debug "$room: the old session's hidden join dropped"
            return ""
        }
        if {![catch {$client bookmarks autojoin -jid $room} auto] && $auto in {1 true}} {
            jlog debug "$room: the old session's join dropped (bookmarks joins the room)"
            return ""
        }
        set x [lindex [xsearch $node x -ns http://jabber.org/protocol/muc] 0]
        set password [if {$x eq ""} {} else {xsearch $x password -get body}]
        return [list join $room $nick $password]
    }

    method Rejoin {serial actions} {
        set RejoinTimer ""
        if {$serial != $StreamSerial} return
        foreach action $actions {
            switch -- [lindex $action 0] {
                resend {
                    lassign $action - room joinSerial node
                    if {[info exists Rooms($room)] && ![dict get $Rooms($room) joined]
                            && ![dict get $Rooms($room) leaving]
                            && [dict get $Rooms($room) serial] == $joinSerial
                            && ![$self LeftWithMux $room]} {
                        $client write $node
                    }
                }
                send {
                    lassign $action - room node
                    $client write $node
                }
                pm {
                    lassign $action - room node
                    $self ReplayPm $room $node
                }
                rewrite {
                    lassign $action - room joinSerial
                    if {[info exists Rooms($room)] && ![dict get $Rooms($room) joined]
                            && ![dict get $Rooms($room) leaving]
                            && [dict get $Rooms($room) serial] == $joinSerial
                            && ![$self LeftWithMux $room]} {
                        jlog debug "$room: a join acked on the old stream written again"
                        $self ArmJoinTimer $room
                        $self SendJoinPresence $room
                    }
                }
                join {
                    # A join the library makes for the old session's, not
                    # one the user asks now: it waits for the room's
                    # disco#info and is not made when the room is gone
                    # (JoinIfExists). The old session's join can outlive the
                    # room -- it was still unacked when that session ended,
                    # after a destroy of ours -- and a plain join would make
                    # the destroyed room again on the server.
                    lassign $action - room nick password
                    if {[info exists Rooms($room)]} continue
                    jlog inform "$room: joined again for the old session's join"
                    if {$password ne ""} {
                        $self JoinIfExists -jid $room -nick $nick -password $password
                    } else {
                        $self JoinIfExists -jid $room -nick $nick
                    }
                }
            }
        }
    }

    # The old session's message held for the room, through the message
    # module's gate (message PmReplay): a private message's (PmGate) or a
    # groupchat line's (LineGate, as a replay: never written to a room
    # that does not have us). Written once we are in the room, or its row
    # failed not-in-room when we cannot be. A private one with no row of
    # its own (a chat state) is written once we are in, or as it is; such
    # a groupchat one once we are in, else dropped.
    method ReplayPm {room node} {
        if {[$client has message]
                && ![catch {$client message PmReplay $node} took] && $took} return
        # A reaction, a correction or a retraction (no row): made again once
        # the room's catch-up has not shown it.
        if {[$client has message] && [$client message OpReplay $node]} return
        # One of no row (a marker) to a room out for now waits on, for the
        # next self-presence.
        if {[$client has message] && [$self WaitsOutside $room]} {
            $client message HoldRoomOp $room [xsearch $node -get @id] $node
            return
        }
        set w [list $client write $node]
        set go [list apply {{w args} { {*}$w }} $w]
        if {[jid resource [xsearch $node -get @to]] eq ""} {
            if {[$self LineGate $room $go {} 1] eq "go"} { {*}$w }
            return
        }
        if {[$self PmGate $room $w $go] ni {wait hold}} {
            {*}$w
        }
    }

    # The room's held messages written (OnFreshStream): at its
    # self-presence on this session, or when HeldSendMs passed without
    # one. Each goes through its gate either way (ReplayPm): at the
    # self-presence it is written at once, after the lapse it waits for
    # the join or fails with it, never written to a room that does not
    # have us -- a private message (PmGate) and, since 1.3.0, a groupchat
    # line (LineGate) alike.
    method FlushHeldSends {room} {
        tacky::clock after cancel [dict getdef $HeldSendTimers $room ""]
        dict unset HeldSendTimers $room
        if {![info exists HeldSends($room)]} return
        set nodes $HeldSends($room)
        unset HeldSends($room)
        foreach node $nodes {
            $self ReplayPm $room $node
        }
    }

    # The room will not have us (its join refused, given up unanswered, or
    # the room gone: not a stay of ours ending, which bookmarks rejoins):
    # the old session's messages held for its self-presence -- private
    # messages and, since 1.3.0, groupchat lines -- fail now, not-in-room
    # with the refusal's words (message PmDropped), and leave the queue.
    method FailHeldPms {room text} {
        if {![info exists HeldSends($room)]} return
        set nodes $HeldSends($room)
        unset HeldSends($room)
        tacky::clock after cancel [dict getdef $HeldSendTimers $room ""]
        dict unset HeldSendTimers $room
        # A room asked again by itself (bookmarks' autojoin) has not said its
        # last word: all of it waits with the message module, until <JoinOver>.
        set keep [$self Meant $room]
        if {!$keep} {
            jlog inform "$room: [llength $nodes] message(s) of the old session not sent: $text"
        }
        if {![$client has message]} return
        foreach node $nodes {
            if {[catch {$client message PmDropped $node $text} took]} {
                jlog warn "$room: a held message not failed: $took"
            } elseif {$keep && !$took} {
                $client message HoldRoomOp $room [xsearch $node -get @id] $node
            } elseif {!$took} {
                $client message ChangeFailed [xsearch $node -get @id] not-in-room $text
            }
        }
    }

    # -- a room we mean to be in, and are not (since 1.5.0) ------------------
    #
    # A room takes a groupchat from its occupants, and most refuse everybody
    # else's. What is written to a room we mean to be in while we are out
    # (its service away after a server restart, the join refused and waiting
    # its turn) therefore waits, however long that takes: message.tcl's
    # "Rooms we are out of" keeps it, muc and bookmarks say when.
    #
    # Two kinds of room take a message from outside, and nothing is held for
    # them (TakesFromOutside):
    #   MUC/Sub  a room the account is subscribed to (the mucsub module's
    #            list, as the room or its service told it)
    #   MUX      a room or a channel of one the account is a member of (mux's
    #            record of the room, and its mark `member`, which our join, the
    #            service's list or our affiliation set). Its service takes an
    #            owner's, admin's or member's line and refuses anyone else's
    #            not-acceptable
    # Any other, a gateway's rooms among them, says nothing by which it could be
    # known: held, which is safe either way.

    # Whether we mean to be in $roomJid without being asked: its bookmark's
    # autojoin, which bookmarks tries again by itself (Wants: not once we were
    # kicked, banned or refused for good, or the user left). Not a MUX channel with
    # no XEP-0045 face, which no join of ours enters.
    method Meant {roomJid} {
        if {[$client has mux] && ![catch {$client mux NoMucFace $roomJid} nf] && $nf} { return 0 }
        expr {![catch {$client bookmarks Wants $roomJid} wants] && $wants}
    }

    # Whether a room's not-acceptable says beyond doubt that the line itself
    # will not do, not that it came from outside: an encrypted MUX channel's,
    # to a body in the clear (mux-0 6.4). By its words: the type says nothing,
    # as ejabberd's "Only occupants are allowed to send messages to the
    # conference" and tacky::xmpp::mucservice's "You are not in this room: join
    # it first." (MUX, gateways) are of type modify like it.
    method RefusedAsItIs {roomJid stanza} {
        set serr [stanza_error $stanza]
        if {[dict get $serr condition] ne "not-acceptable"} { return 0 }
        expr {[llength [xsearch $stanza error not-encrypted]]
            || [string match -nocase "*end-to-end encrypted*" [dict get $serr text]]}
    }

    # A room we are in, joining, or mean to be in: its catch-up comes, or has
    # been (message.tcl PmReplay).
    method MeantOrIn {roomJid} {
        if {[info exists Rooms($roomJid)]} { return [expr {![dict get $Rooms($roomJid) leaving]}] }
        $self Meant $roomJid
    }

    method TakesFromOutside {roomJid} {
        if {[$self Subscribed $roomJid]} { return 1 }
        expr {[$client has mux] && ![catch {$client mux TakesFromOutside $roomJid} yes] && $yes}
    }

    # Whether what is sent to $roomJid now waits for us to be in it: a live
    # stream, and a join out, or a room we mean to be in and that takes nothing
    # from outside.
    method WaitsOutside {roomJid} {
        if {[catch {jid norm [jid bare $roomJid]} roomJid] || $roomJid eq ""} { return 0 }
        if {[info exists Hidden($roomJid)] || [$self InRoomNow $roomJid]
                || [catch {$client conn connected_since} since] || $since == 0} { return 0 }
        if {[info exists Rooms($roomJid)]} {
            if {[dict get $Rooms($roomJid) leaving]} { return 0 }
            if {![dict get $Rooms($roomJid) joined]} { return 1 }
        }
        expr {[$self Meant $roomJid] && ![$self TakesFromOutside $roomJid]}
    }

    # Whether a room we mean to be in does not have us on this live stream:
    # what only its occupants are told (its members, what it is) can not come
    # before the join, and a wait for it counts from there (omemo ChannelWait,
    # matrix NativeWait).
    method OutForNow {roomJid} {
        if {[catch {jid norm [jid bare $roomJid]} roomJid] || $roomJid eq "" || [$self InRoomNow $roomJid]
                || [catch {$client conn connected_since} since] || $since == 0} { return 0 }
        if {[info exists Rooms($roomJid)] && [dict get $Rooms($roomJid) leaving]} { return 0 }
        $self Meant $roomJid
    }

    # A line or a private message for a room out for now, whose next join
    # bookmarks has waiting (JoinWaits): that join is asked for now, and
    # `hold` answered, for the row to wait with the message module; else "".
    method HeldForJoin {roomJid} {
        if {![$self Meant $roomJid]
                || [catch {$client bookmarks JoinWaits $roomJid} waits] || !$waits} { return "" }
        $client bookmarks JoinSoon $roomJid
        return hold
    }

    # A send of $oid made again (message PmHeld: a retry, RetryPending)
    # takes the place of the old session's copy held for the room, a
    # private message's or a groupchat line's: one write per id, whichever
    # path gets to the room first.
    method TakeHeldPm {room oid} {
        if {$oid eq "" || [catch {jid norm [jid bare $room]} room]
                || ![info exists HeldSends($room)]} return
        set keep {}
        foreach node $HeldSends($room) {
            if {[xsearch $node -get @id] eq $oid} continue
            lappend keep $node
        }
        if {[llength $keep]} {
            set HeldSends($room) $keep
        } else {
            unset HeldSends($room)
            tacky::clock after cancel [dict getdef $HeldSendTimers $room ""]
            dict unset HeldSendTimers $room
        }
    }

    method LeaveStale {stale} {
        set StaleTimer ""
        set guest [expr {![catch {$client anonymous} a] && $a}]
        set again {}
        foreach {roomJid serial} $stale {
            if {[info exists Rooms($roomJid)]
                    && [dict get $Rooms($roomJid) serial] == $serial
                    && [dict get $Rooms($roomJid) joined]} {
                # Left by us while the link was down: over, as we asked.
                set left [dict get $Rooms($roomJid) leaving]
                if {$guest && !$left} {
                    lappend again $roomJid [dict get $Rooms($roomJid) nick] \
                        [lindex [dict getdef $Rooms($roomJid) enter {}] 0]
                }
                $self SelfLeft $roomJid [expr {!$left}] {}
            }
        }
        # An anonymous account has no bookmarks to rejoin by: the rooms it
        # was in join again here, a MUX room as it was first joined (the
        # native join with the link's token, then the lobby), since a
        # server that could not resume the guest gave it a new JID (since
        # 1.3.0-rc1).
        foreach {roomJid nick password} $again { $self GuestRejoin $roomJid $nick $password }
    }

    method GuestRejoin {roomJid nick password} {
        if {[info exists Rooms($roomJid)]} return
        if {![catch {$client mux GuestJoinOf $roomJid} g] && $g ne ""} {
            jlog inform "$roomJid: joining again as a guest (the session was not resumed)"
            $client mux JoinByLink $roomJid [dict get $g token] $nick "" ""
            return
        }
        set pw [expr {$password ne "" ? [list -password $password] : {}}]
        $self join -jid $roomJid -nick $nick {*}$pw
    }

    # =====================================================================
    # XEP-0410: MUC Self-Ping
    # =====================================================================
    # A room can put us out without our hearing of it: a server restart, a
    # stream it lost to us, a s2s link that dropped the unavailable
    # presence. So a joined room is pinged at our own occupant JID after
    # PingIdleMs with nothing from it, and at once on a resumed stream
    # (client.tcl's <Resumed>, fired instead of <Ready> on resume), which
    # does not redo the join handshake. The answer settles it without a
    # fresh <presence/>, which some servers would read as a nick change or
    # a duplicate join (XEP-0410 3.1):
    #   a result, service-unavailable, feature-not-implemented
    #       joined (the last two: our other client does not do pings)
    #   item-not-found
    #       joined, the nick just changed (another client of ours)
    #   remote-server-not-found, remote-server-timeout (also our own IQ
    #   timeout)
    #       nothing learned: asked again after PingRetryMs
    #   not-acceptable, and any other error
    #       not joined: an involuntary <Left>, on which bookmarks rejoins
    #       an autojoin room

    #
    # The pings wait until what the server replays behind <resumed/> is read
    # (the stanzas of that read are dispatched before the loop is idle): a
    # room that put us out while we were away says so there (Prosody
    # replays the 307 at once), and a room we are out of is not pinged.
    method OnResumed {args} {
        $self SetJoinClock live
        $self GapClosed
        # Our presence changed while the link was down.
        if {$OwnOwed} { $self OwnChanged }
        $self AskInvitingAgain 0
        # A nick change written while the link was down has only now
        # reached the room: the self-ping's wait for its answer starts now.
        set now [tacky::clock milliseconds]
        foreach roomJid [array names Rooms] {
            if {[dict get $Rooms($roomJid) nickTo] ne ""} {
                dict set Rooms($roomJid) nickSince $now
            }
        }
        tacky::clock after cancel $ResumePings
        set ResumePings [tacky::clock after idle [mymethod PingAfterResume]]
    }

    method PingAfterResume {} {
        set ResumePings ""
        foreach roomJid [array names Rooms] {
            if {[dict get $Rooms($roomJid) joined]
                    && ![dict get $Rooms($roomJid) leaving]} {
                $self SelfPing $roomJid
            }
        }
    }

    # The room was heard from: the next ping waits a full PingIdleMs.
    method Touch {roomJid} {
        if {![info exists Rooms($roomJid)]} return
        set Heard($roomJid) [tacky::clock microseconds]
        dict set Rooms($roomJid) nextPing \
            [expr {[tacky::clock milliseconds] + $PingIdleMs}]
    }

    # Since when we may have missed the room's traffic: the last time it
    # was heard as an occupant hears it (Touch), "" when never.
    method HeardAt {roomJid} {
        if {[info exists Heard($roomJid)]} { return $Heard($roomJid) }
        return ""
    }

    # A room we are in, not leaving it, its ping not out, on a live stream,
    # and not pinged on a hint within PingRetryMs: pinged now ($why for
    # the log).
    method PingOnHint {roomJid why} {
        if {![info exists Rooms($roomJid)] || ![dict get $Rooms($roomJid) joined]
                || [dict get $Rooms($roomJid) leaving]
                || [dict get $Rooms($roomJid) pinging]} return
        if {[info exists Hidden($roomJid)]} return
        if {[catch {$client iq IsLive} live] || !$live} return
        set now [tacky::clock milliseconds]
        if {$now - [dict getdef $HintPinged $roomJid -$PingRetryMs] < $PingRetryMs} return
        dict set HintPinged $roomJid $now
        jlog inform "$roomJid: $why; asking the room whether we are in"
        $self SelfPing $roomJid
    }

    # mucsub.tcl: a message or the subject came from the room over MUC/Sub.
    # ejabberd sends a subscriber neither while any resource of its account
    # is an occupant (mod_muc_room get_users_and_subscribers_aux; its
    # subscribers node alone goes to every subscriber): a room we think we
    # are in that sends one has none of us.
    method HeardAsSubscriber {room} {
        if {[catch {jid norm [jid bare $room]} roomJid]} return
        $self PingOnHint $roomJid "a MUC/Sub message from a room we think we are in"
    }

    # client.tcl: a groupchat message of ours was written to $to. A room we
    # are in that sends nothing at all within ReflectWaitMs -- not the
    # reflection of it, nor anything else -- is pinged (one check per room
    # at a time).
    method NoteOwnGroupchat {to} {
        if {[catch {jid norm [jid bare $to]} roomJid]} return
        if {![info exists Rooms($roomJid)] || ![dict get $Rooms($roomJid) joined]} return
        if {[dict exists $ReflectChecks $roomJid]} return
        dict set ReflectChecks $roomJid [tacky::clock after $ReflectWaitMs [mymethod CheckReflected \
            $roomJid [dict get $Rooms($roomJid) serial] [tacky::clock microseconds]]]
    }

    method CheckReflected {roomJid serial since} {
        dict unset ReflectChecks $roomJid
        if {![info exists Rooms($roomJid)]
                || [dict get $Rooms($roomJid) serial] != $serial} return
        if {[$self HeardAt $roomJid] ne "" && [$self HeardAt $roomJid] >= $since} return
        $self PingOnHint $roomJid "nothing from the room in\
            [expr {$ReflectWaitMs / 1000}] s after our message to it"
    }

    method EnsurePingTimer {} {
        if {$PingTimer ne ""} return
        set PingTimer [tacky::clock after $PingTickMs [mymethod PingTick]]
    }

    method CancelPingTimer {} {
        if {$PingTimer ne ""} {
            tacky::clock after cancel $PingTimer
            set PingTimer ""
        }
    }

    # Ping each joined room that is due and not already being pinged; keep
    # ticking while any room is joined. No ping while there is no stream
    # to answer it (the iq module not live: the link is down and the
    # session is bringing it back, which under -autoreconnect no
    # <Disconnect> says): one made now would wait in the session's queue
    # and go out when the link returned, one per room per retry, ahead of
    # the user's sends, and say nothing of the room -- a fresh session
    # settles the rooms itself (OnFreshStream) and a resumed one pings
    # them (OnResumed).
    method PingTick {} {
        set PingTimer ""
        set now [tacky::clock milliseconds]
        set any 0
        set live [$client iq IsLive]
        foreach roomJid [array names Rooms] {
            if {![dict get $Rooms($roomJid) joined]} continue
            set any 1
            if {!$live || [dict get $Rooms($roomJid) pinging]} continue
            if {$now >= [dict get $Rooms($roomJid) nextPing]} {
                $self SelfPing $roomJid
            }
        }
        if {$any} { $self EnsurePingTimer }
    }

    # XEP-0410 3.1: no self-ping between a nick change and the room's answer
    # to it -- it would ask after a nick that is ours, or not, depending on
    # which the room reads first. The ping waits for the answer
    # (PingOwed), or, a change the room never answers, PingRetryMs.
    method SelfPing {roomJid} {
        if {[dict get $Rooms($roomJid) pinging]} return
        set since [dict get $Rooms($roomJid) nickSince]
        if {[dict get $Rooms($roomJid) nickTo] ne ""
                && [tacky::clock milliseconds] - $since < $PingRetryMs} {
            jlog debug "$roomJid: self-ping waits for our nick change"
            dict set Rooms($roomJid) pingOwed 1
            set due [expr {$since + $PingRetryMs}]
            if {[dict get $Rooms($roomJid) nextPing] > $due} {
                dict set Rooms($roomJid) nextPing $due
            }
            $self EnsurePingTimer
            return
        }
        dict set Rooms($roomJid) pingOwed 0
        dict set Rooms($roomJid) pinging 1
        set nick [dict get $Rooms($roomJid) nick]
        $client iq request -type get -to ${roomJid}/${nick} \
            -payload [j ping -ns urn:xmpp:ping] \
            -command [mymethod OnSelfPingResult $roomJid \
                [dict get $Rooms($roomJid) serial]]
    }

    # A nick change to $nick goes to the room, which has twice PingRetryMs
    # of a live link to answer it (NickOverdue; the self-ping that waited
    # for it goes at half of that).
    method NickAsked {roomJid nick} {
        dict set Rooms($roomJid) nickTo $nick
        dict set Rooms($roomJid) nickSince [tacky::clock milliseconds]
        $self NickWait $roomJid [expr {2 * $PingRetryMs}]
    }

    method NickWait {roomJid ms} {
        tacky::clock after cancel [dict getdef $NickTimers $roomJid ""]
        dict set NickTimers $roomJid [tacky::clock after $ms [mymethod NickOverdue \
            $roomJid [dict get $Rooms($roomJid) serial]]]
    }

    # The room never answered it: we have the nick we had. A `join` under the
    # new one is refused, and what waited for the answer goes.
    method NickOverdue {roomJid serial} {
        dict unset NickTimers $roomJid
        if {![info exists Rooms($roomJid)] || [dict get $Rooms($roomJid) serial] != $serial
                || [dict get $Rooms($roomJid) nickTo] eq ""} return
        set left [expr {[dict get $Rooms($roomJid) nickSince] + 2 * $PingRetryMs - [tacky::clock milliseconds]}]
        # A link that is down has not brought it to the room (OnResumed).
        if {[catch {$client conn connected_since} since] || $since == 0} { set left [expr {2 * $PingRetryMs}] }
        if {$left > 0} {
            $self NickWait $roomJid $left
            return
        }
        jlog inform "$roomJid: no answer to the change of our nick to\
            [dict get $Rooms($roomJid) nickTo]; still [dict get $Rooms($roomJid) nick]"
        dict set Rooms($roomJid) nickTo ""
        $self AnswerJoin $roomJid 1 "The room did not answer the nick change"
        $self NickSettled $roomJid
    }

    # Our nick change answered: what it held back goes now -- our
    # presence (SendOwn), the self-ping.
    method NickSettled {roomJid} {
        if {![info exists Rooms($roomJid)]} return
        if {![dict get $Rooms($roomJid) joined]
                || [dict get $Rooms($roomJid) leaving]} {
            dict set Rooms($roomJid) pingOwed 0
            dict set Rooms($roomJid) owed 0
            return
        }
        if {[dict get $Rooms($roomJid) owed]} {
            dict set Rooms($roomJid) owed 0
            $client write [$self OwnStanza $roomJid]
        }
        if {[dict get $Rooms($roomJid) pingOwed]} {
            $self SelfPing $roomJid
        }
    }

    method OnSelfPingResult {roomJid serial stanza} {
        # The room may have been left (by us or a later <Left>), or left
        # and joined again, while the ping was in flight.
        if {![info exists Rooms($roomJid)]
                || [dict get $Rooms($roomJid) serial] != $serial} return
        dict set Rooms($roomJid) pinging 0
        set type_ [xsearch $stanza -get @type]
        if {$type_ ne "error"} {
            $self StillIn $roomJid
            return
        }

        set condition [dict get [stanza_error $stanza] condition]
        switch -- $condition {
            service-unavailable -
            feature-not-implemented {
                # The room passed the ping on to another client of ours,
                # which does not answer pings: we are that occupant.
                $self StillIn $roomJid
            }
            item-not-found {
                # Still joined, the nick changed under us (another client
                # of ours renamed the shared occupant; its presence tells
                # the new one) -- or the room is gone, which answers the
                # same (a temporary room after a server restart). The
                # room's disco#info tells the two apart.
                jlog debug "$roomJid: self-ping answered item-not-found; asking the room"
                dict set Rooms($roomJid) pinging 1
                $client iq request -type get -to $roomJid \
                    -payload [j query -ns http://jabber.org/protocol/disco#info] \
                    -command [mymethod OnSelfPingRoomCheck $roomJid $serial]
            }
            remote-server-not-found -
            remote-server-timeout {
                # A line was refused just before: gone, not a blip.
                if {[$client has message] && [$client message AsksRefused $roomJid]} {
                    jlog inform "$roomJid: refused a line and does not answer ($condition); we are out"
                    $self FoundOut $roomJid
                    return
                }
                # Transient; do not declare the room lost over a network
                # blip the server itself couldn't resolve. Ask again soon.
                dict set Rooms($roomJid) nextPing \
                    [expr {[tacky::clock milliseconds] + $PingRetryMs}]
                $self EnsurePingTimer
            }
            default {
                # not-acceptable (the room does not have us) and anything
                # else unexpected both mean the room does not consider us
                # present any more.
                jlog inform "$roomJid: self-ping answered $condition; we are out"
                $self FoundOut $roomJid
            }
        }
    }

    # We are not in the room, by an answer to something else than our leave:
    # put out, unless that leave is out. A room that had lost us already has
    # no echo for it, and one the user left is not joined again by itself.
    method FoundOut {roomJid} {
        $self SelfLeft $roomJid [expr {![dict get $Rooms($roomJid) leaving]}] {}
    }

    # The room's disco#info after a self-ping's item-not-found: the room
    # missing too (item-not-found, gone) means it is gone and we with it;
    # anything else, the room is there and has us under another nick.
    method OnSelfPingRoomCheck {roomJid serial stanza} {
        if {![info exists Rooms($roomJid)]
                || [dict get $Rooms($roomJid) serial] != $serial} return
        dict set Rooms($roomJid) pinging 0
        if {[xsearch $stanza -get @type] eq "error"
                && [dict get [stanza_error $stanza] condition] in {item-not-found gone}} {
            jlog inform "$roomJid: the room is gone; we are out"
            $self FoundOut $roomJid
            return
        }
        $self StillIn $roomJid
    }

    # The room answered that it has us: heard from, and a line it refused
    # meanwhile was refused for itself (message RefusedStands).
    method StillIn {roomJid} {
        $self Touch $roomJid
        if {[$client has message]} { $client message RefusedStands $roomJid }
    }

    # =====================================================================
    # Room information (XEP-0045 6.4: the room's disco#info)
    # =====================================================================
    # Asked on joining (before the join presence), again once in when the
    # room did not answer then (a room the join creates), and whenever the
    # room says its configuration changed. Each answer is told as
    # <RoomInfo> and kept for room_info.

    variable InfoAskSeq 0
    method FetchRoomInfo {roomJid} {
        if {![info exists Rooms($roomJid)]} return
        # A hidden room (JoinHidden) is tacky's own: nothing it says about
        # itself is shown or acted on.
        if {[info exists Hidden($roomJid)]} return
        if {[dict get $Rooms($roomJid) infoPending]} return
        dict set Rooms($roomJid) infoPending 1
        dict set Rooms($roomJid) infoAsk [incr InfoAskSeq]
        $client iq request -type get -to $roomJid \
            -payload [j query -ns http://jabber.org/protocol/disco#info] \
            -command [mymethod OnRoomInfo $roomJid [dict get $Rooms($roomJid) serial] $InfoAskSeq]
    }

    method OnRoomInfo {roomJid serial ask stanza} {
        # (one asked again on a new session: only that answer counts. One
        # asked again on this one while the first is slow: either's answer
        # does, an error only when the last says it)
        if {![info exists Rooms($roomJid)]
                || [dict get $Rooms($roomJid) serial] != $serial
                || $ask < [dict getdef $Rooms($roomJid) infoFrom 0]
                || ($ask != [dict getdef $Rooms($roomJid) infoAsk 0]
                    && [xsearch $stanza -get @type] eq "error")} return
        dict set Rooms($roomJid) infoFrom [expr {$InfoAskSeq + 1}]
        dict set Rooms($roomJid) infoPending 0
        $self TakeRoomInfo $roomJid $stanza
        $self InfoSettled $roomJid $serial
    }

    # The room's disco#info answered, an error and a timeout too, and what
    # it says was taken (mux LearnInfo: whether its lines go encrypted):
    # the lines that waited for it are asked again (LineGate). Not while a
    # submit of ours is out that says what the room will be (SubmitOut).
    #
    # An error says nothing of an open room that changed (Changed): it is
    # asked again (RoomInfoRetry, omemo ReAsk), and what waits goes on
    # waiting, or fails at the bound of a room never heard.
    method InfoSettled {roomJid serial} {
        if {![info exists Rooms($roomJid)]
                || [dict get $Rooms($roomJid) serial] != $serial
                || [dict get $Rooms($roomJid) submitOut]} return
        if {[info exists Changed($roomJid)]} {
            # A line held at the gate goes to the wait that has a bound:
            # one in the clear is not written while the room is Restating
            # (message WriteOrFail).
            if {![info exists InfoWaiters($roomJid)]} return
            set asks $InfoWaiters($roomJid)
            unset InfoWaiters($roomJid)
            foreach ask $asks { {*}[lindex $ask 1] }
            return
        }
        # Nor does one given before a rejoin has us in say anything (a room
        # may hide from who is not in it): it is asked again once in.
        set waited [dict get $Rooms($roomJid) infoWait]
        if {$waited == 2 && ![dict get $Rooms($roomJid) joined]
                && ![dict get $Rooms($roomJid) info fetched]} return
        dict set Rooms($roomJid) infoWait 0
        if {$waited} { $self TellHeard $roomJid }
        $self AskWaitersAgain $roomJid
        if {$waited && [$client has message]} { $client message RoomSaid $roomJid }
    }

    method AskWaitersAgain {roomJid} {
        if {![info exists InfoWaiters($roomJid)]} return
        set asks $InfoWaiters($roomJid)
        unset InfoWaiters($roomJid)
        $self GateAgain $asks
    }

    # Whether anything here says what the room is: its features as it told
    # them before (KeptFeatures), or mux's record of it.
    method SeenBefore {roomJid} {
        if {[$self KeptFeatures $roomJid] ne ""} { return 1 }
        expr {[$client has mux] && ![catch {$client mux ChannelOf $roomJid} ch] && $ch ne ""}
    }

    method TakeRoomInfo {roomJid stanza} {
        if {![info exists Hidden($roomJid)] && [IsAccountInfo $stanza]} {
            $self NotARoom $roomJid
            return
        }
        # The answer a join waited for, unless the room has us meanwhile (its
        # self-presence under the join's nick came first): nothing is to join
        # then, nor to give up.
        set awaited [dict getdef $Rooms($roomJid) await 0]
        dict set Rooms($roomJid) await 0
        if {$awaited && ![dict get $Rooms($roomJid) joined]} {
            # Left while the answer was awaited: the presence the join held
            # back does not go out after the leave.
            if {[dict get $Rooms($roomJid) leaving]} {
                jlog inform "$roomJid: left before the join went out; not sent"
                $self EndLeftJoin $roomJid
                return
            }
            if {[$self LeftWithMux $roomJid]} return
            if {[xsearch $stanza -get @type] eq "error"
                    && [dict get [stanza_error $stanza] condition] in {item-not-found gone}} {
                $self JoinGone $roomJid $stanza
                return
            }
            $self ArmJoinTimer $roomJid
            $self SendJoinPresence $roomJid
        }
        set info [$self ParseRoomInfo $roomJid $stanza]
        if {$info eq ""} {
            $self NoteInfoRefused $roomJid $stanza
            $self RoomInfoRetry $roomJid $stanza
            return
        }
        set trusted [$self TrustsOccupantId $roomJid]
        set hadHats [$self HasHats $roomJid]
        dict set Rooms($roomJid) info $info
        if {![dict get $Rooms($roomJid) submitOut]} { unset -nocomplain Changed($roomJid) }
        $self ReservedNodeGone $roomJid
        if {![info exists Hidden($roomJid)]} {
            $self LearnSpace $roomJid $stanza
            $self LearnKind $roomJid $info
            $self LearnName $roomJid $info
            # A MUX channel's room and kind (mux.tcl LearnInfo). A room we
            # made and have not configured has no mode yet and does not say
            # that it is a MUX one (mux-0 4.3): nothing is learnt of it.
            if {![dict get $Rooms($roomJid) locked]} {
                catch {$client mux LearnInfo $roomJid $stanza}
            }
        }
        $self MavFeature $roomJid [expr {"urn:xmpp:muc:affiliations:1" in [dict get $info features]}]
        $self emit muc <RoomInfo> -jid $roomJid -info [$self RoomInfoOf $roomJid]
        if {![info exists Hidden($roomJid)]} { $self CheckAvatar $roomJid [dict get $info form] }
        # The occupants' ids were withheld until the room vouched for them.
        if {!$trusted && [$self TrustsOccupantId $roomJid]} {
            dict for {onick occ} [dict get $Rooms($roomJid) occupants] {
                $self LearnOccupant $roomJid $occ
                $self emit muc <Presence> -jid $roomJid -nick $onick \
                    -occupant [$self WithCaps $roomJid $occ]
            }
        } elseif {$hadHats != [$self HasHats $roomJid]} {
            # Their hats likewise (XEP-0317 §2: a room that says
            # urn:xmpp:hats:0): shown once it says so, a presence read
            # before the answer included, and hidden once it stops.
            dict for {onick occ} [dict get $Rooms($roomJid) occupants] {
                if {![llength [dict getdef $occ hats {}]]} continue
                $self emit muc <Presence> -jid $roomJid -nick $onick \
                    -occupant [$self WithCaps $roomJid $occ]
            }
        }
        $self NoteRoomFeatures $roomJid
    }

    # The room's disco#info answered with an error or timed out: asked
    # again, InfoRetryMs apart, while we stay in the room and it has not
    # answered (what it vouches for waits on it: TrustsOccupantId). The
    # waits grow to half an hour, about 45 minutes in all. item-not-found
    # and gone are a room the join creates (asked
    # again once in) or none at all.
    typevariable InfoRetryMs {5000 30000 120000 600000 1800000}
    variable InfoRetryTimers -array {}

    method RoomInfoRetry {roomJid stanza} {
        if {[info exists Hidden($roomJid)]} return
        if {![info exists Changed($roomJid)]
                && ([dict get [stanza_error $stanza] condition] in {item-not-found gone}
                    || [dict get $Rooms($roomJid) info fetched])} return
        set tries [dict getdef $Rooms($roomJid) infoTries 0]
        if {$tries >= [llength $InfoRetryMs]} return
        dict set Rooms($roomJid) infoTries [expr {$tries + 1}]
        tacky::clock after cancel [expr {[info exists InfoRetryTimers($roomJid)] ? $InfoRetryTimers($roomJid) : ""}]
        set InfoRetryTimers($roomJid) [tacky::clock after [lindex $InfoRetryMs $tries] \
            [mymethod RoomInfoAgain $roomJid [dict get $Rooms($roomJid) serial]]]
    }

    method RoomInfoAgain {roomJid serial} {
        unset -nocomplain InfoRetryTimers($roomJid)
        if {![info exists Rooms($roomJid)]
                || [dict get $Rooms($roomJid) serial] != $serial
                || ([dict get $Rooms($roomJid) info fetched] && ![info exists Changed($roomJid)])} return
        $self FetchRoomInfo $roomJid
    }

    # An open room's configuration changed: nothing it said before counts
    # until it has said what it is now. Not one that has never said, or
    # does no disco#info: nothing here took it for an open one by its word.
    # Nor a gateway's room, or a guest's account: no OMEMO goes there, so
    # there is nothing to wait for, and no bound of that wait (omemo
    # ChannelWait) would end it.
    method NoteChanged {roomJid} {
        if {[info exists Hidden($roomJid)] || [$self RoomReasons $roomJid] in {{} unknown}
                || [$self AlwaysClear $roomJid]
                || (![catch {$client omemo GatewayMemory $roomJid} gw] && $gw eq "1")
                || (![catch {$client anonymous} guest] && $guest eq "1")} return
        set Changed($roomJid) 1
        if {[info exists Rooms($roomJid)]} { dict set Rooms($roomJid) infoTries 0 }
    }

    # Whether what is known of $roomJid is only that it was open before
    # (KeptFeatures), which may be otherwise by now.
    method OnlyWasOpen {roomJid} {
        expr {[$self RoomReasons $roomJid 1] ni {{} unknown} && ![$self AlwaysClear $roomJid]}
    }

    # A MUX channel made in the clear: never encrypted, whatever it says of
    # its privacy, so nothing there waits to hear it.
    method AlwaysClear {roomJid} {
        expr {[$client has mux] && ![catch {$client mux IsClearChannel $roomJid} c] && $c}
    }

    # An open room we are out of for now on a live stream, or one of which
    # the stream has not said yet whether it kept us in it (LinkGap): it may
    # have changed meanwhile, and its join, which asks it, is still to come.
    # A line waits for that join (LineGate); a file's upload does by this
    # (message UploadAway). Not a room no join of ours is known for, nor
    # one that takes our lines from outside. With no stream at all the same:
    # the next one's sign-in has it asked (message OnReady).
    method AwayOpen {roomJid} {
        if {[catch {jid norm [jid bare $roomJid]} roomJid] || $roomJid eq ""
                || [catch {$client conn connected_since} since]
                || [info exists Hidden($roomJid)] || ![$self OnlyWasOpen $roomJid]} { return 0 }
        if {![catch {$client omemo ExplicitChoice $roomJid} v] && $v ne ""} { return 0 }
        if {[info exists Rooms($roomJid)]} {
            return [expr {[dict get $Rooms($roomJid) joined] && ![dict get $Rooms($roomJid) leaving]
                && ($LinkGap || $since == 0 || [dict getdef $Rooms($roomJid) stream -1] != $StreamSerial)}]
        }
        if {[$self TakesFromOutside $roomJid]} { return 0 }
        expr {[info exists PastStay($roomJid)]
            || (![catch {$client bookmarks Row $roomJid} bm] && $bm ne "")}
    }

    # Whether a disco#info answer is a user account's (identity account,
    # or a PEP service, and no conference): a JID that is no room
    # (XEP-0045 6.4: a room answers with a conference identity).
    proc IsAccountInfo {stanza} {
        if {[xsearch $stanza -get @type] ne "result"} { return 0 }
        set query [lindex [xsearch $stanza query -ns http://jabber.org/protocol/disco#info] 0]
        if {$query eq ""} { return 0 }
        set account 0
        set conference 0
        xsearch $query identity -script i {
            set category [xsearch $i -get @category]
            if {$category eq "conference"} { set conference 1 }
            if {$category eq "account" || ($category eq "pubsub"
                    && [xsearch $i -get @type] eq "pep")} { set account 1 }
        }
        expr {$account && !$conference}
    }

    # Whether a JID about to be joined is a roster contact and not a room
    # of ours: no bookmark names it.
    method IsContactNotRoom {roomJid} {
        if {[catch {$client roster itemOf $roomJid} item] || $item eq ""} { return 0 }
        if {![catch {$client bookmarks Row $roomJid} mark] && $mark ne ""} { return 0 }
        return 1
    }

    # A join's disco#info said the JID is a user's account: the join is
    # given up and the JID is no room for this session, so its messages
    # stay in its own chat. A join presence that went out
    # is taken back.
    method NotARoom {roomJid} {
        jlog warn "$roomJid: its disco#info names a user's account, not a room; the join is given up"
        set room $Rooms($roomJid)
        if {[llength [dict get $room joinIds]] && ![dict get $room leaving]} {
            $client write [j presence -to $roomJid/[dict get $room nick] -type unavailable \
                -id ml[incr JoinIdSeq]]
        }
        $self FailJoin $roomJid "This is a contact, not a group chat"
        # <Left> in every case, so what took the JID for a room at
        # <Joining> (omemo.tcl's rooms) lets go of it.
        if {[dict get $room joined]} {
            $self emit muc <Left> -jid $roomJid -nick [dict get $room nick] \
                -involuntary 1 -codes {}
        } else {
            $self emit muc <Left> -jid $roomJid -nick [dict get $room nick] \
                -involuntary 1 -codes {} -failed 1
        }
        dict set Rooms($roomJid) joinIds {}
        $self CleanupRoom $roomJid
        $self ForgetFeatures $roomJid
        $self emit muc <Error> -jid $roomJid -error not-acceptable -stanza ""
    }

    # A disco#info answer as the info dict Rooms and SubRooms keep, or ""
    # for an error or no answer.
    method ParseRoomInfo {roomJid stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            jlog debug "$roomJid: disco#info answered\
                [dict get [stanza_error $stanza] condition]"
            return ""
        }
        set query [lindex [xsearch $stanza query -ns http://jabber.org/protocol/disco#info] 0]
        if {$query eq ""} { return "" }
        set name ""
        set conference 0
        xsearch $query identity -script i {
            if {[xsearch $i -get @category] eq "conference"} {
                if {!$conference} { set name [xsearch $i -get @name] }
                set conference 1
            }
        }
        set form {}
        set kind ""
        set kindSeen 0
        foreach x [xsearch $query x -ns jabber:x:data] {
            set formType [xsearch $x field @var FORM_TYPE value -get body]
            if {$formType eq "http://jabber.org/protocol/muc#roominfo" && $form eq ""} {
                set form [::tacky::forms::parse $x]
            } elseif {$formType eq $NS_ROOM_KIND && !$kindSeen} {
                # A gateway's room says what it is there (a Telegram
                # channel, a group, ...): only its `kind` is kept (KindOf).
                set kindSeen 1
                set kind [string tolower [string trim \
                    [xsearch $x field @var kind value -get body]]]
                if {![regexp {^[a-z]{1,32}$} $kind]} { set kind "" }
            }
        }
        return [dict create fetched 1 \
            features [lsort -unique [xsearch $query feature -gather @var]] \
            name $name form $form kind $kind conference $conference]
    }

    # The info dict a room's questions are answered from: the joined (or
    # joining) room's own once it has answered, else what a subscription
    # learnt, else the join's unanswered one.
    method InfoOf {roomJid} {
        if {[info exists Rooms($roomJid)]
                && [dict get $Rooms($roomJid) info fetched]} {
            return [dict get $Rooms($roomJid) info]
        }
        if {[info exists SubRooms($roomJid)]} {
            return [dict get $SubRooms($roomJid) info]
        }
        if {[info exists Rooms($roomJid)]} {
            return [dict get $Rooms($roomJid) info]
        }
        return [dict create fetched 0 features {} name "" form {}]
    }

    # XEP-0486: the room's disco#info names its avatar's hash in
    # muc#roominfo_avatarhash (empty for none), which the avatar module
    # weighs as it does a presence's vcard-temp:x:update: fetched when new
    # (and the room is shown), forgotten when gone. A room that does not
    # say is asked for its vCard when a 104 may have changed it.
    method CheckAvatar {roomJid form} {
        set recheck [dict getdef $Rooms($roomJid) avatarCheck 0]
        dict set Rooms($roomJid) avatarCheck 0
        set hashes {}
        set named 0
        if {$form ne ""} {
            foreach f [dict get $form fields] {
                if {[dict get $f var] eq "muc#roominfo_avatarhash"} {
                    set named 1
                    set hashes [dict get $f value]
                }
            }
        }
        if {$named} {
            set hash [string tolower [string trim [lindex $hashes 0]]]
            if {$hash ne "" && ![regexp {^[0-9a-f]{40}$} $hash]} return
            $client avatar OnVCardPresence $roomJid [j presence -from $roomJid {
                j x -ns vcard-temp:x:update {
                    j photo -body $hash
                }
            }]
        } elseif {$recheck} {
            $client avatar FetchVCard $roomJid 1
        }
    }

    # The values of the muc#roominfo field $var, or {} when absent.
    method RoomInfoField {form var} {
        if {$form eq ""} { return {} }
        foreach f [dict get $form fields] {
            if {[dict get $f var] eq $var} { return [dict get $f value] }
        }
        return {}
    }

    method RoomInfoOf {roomJid} {
        set info [$self InfoOf $roomJid]
        set f [dict get $info features]
        set form [dict get $info form]
        set occupants [lindex [$self RoomInfoField $form muc#roominfo_occupants] 0]
        if {![::tacky::xmpp::isint $occupants]} { set occupants "" }
        set out [dict create \
            jid $roomJid \
            fetched [dict get $info fetched] \
            name [dict get $info name] \
            description [lindex [$self RoomInfoField $form muc#roominfo_description] 0] \
            features $f \
            members_only [expr {"muc_membersonly" in $f}] \
            non_anonymous [expr {"muc_nonanonymous" in $f}] \
            moderated [expr {"muc_moderated" in $f}] \
            password_protected [expr {"muc_passwordprotected" in $f}] \
            persistent [expr {"muc_persistent" in $f}] \
            public [expr {"muc_public" in $f}] \
            occupant_id [expr {"urn:xmpp:occupant-id:0" in $f}] \
            moderation [expr {"urn:xmpp:message-moderate:1" in $f
                              || "urn:xmpp:message-moderate:0" in $f}] \
            archived [expr {"urn:xmpp:mam:2" in $f}] \
            hats [expr {"urn:xmpp:hats:0" in $f}] \
            hats_hash [lindex [$self RoomInfoField $form hats#hash] 0] \
            occupants $occupants \
            lang [lindex [$self RoomInfoField $form muc#roominfo_lang] 0] \
            contacts [$self RoomInfoField $form muc#roominfo_contactjid] \
            avatar_hash [lindex [$self RoomInfoField $form muc#roominfo_avatarhash] 0]]
        if {$form ne ""} { dict set out form $form }
        return $out
    }

    # Whether the room advertises $feature; 1 while its disco#info is not
    # in (the room itself refuses what it does not do).
    method MayHave {roomJid feature} {
        set roomJid [jid norm $roomJid]
        set info [$self InfoOf $roomJid]
        if {![dict get $info fetched]} { return 1 }
        expr {$feature in [dict get $info features]}
    }

    # =====================================================================
    # Who reads the room
    # =====================================================================
    #
    # A room's disco#info features say whether its readers are known: a
    # members-only room admits only those with an affiliation, and a
    # non-anonymous one tells every occupant everyone's real JID. Both
    # together are what OMEMO needs (XEP-0384 §5.7), and what `people` needs
    # to list the members who are not in the room.
    #
    # Membership: everyone the room gives an owner, admin or member
    # affiliation, by real bare JID. The three affiliation lists are asked
    # together once the room is known to be private (or was, the last time
    # it said) and we are in it; until all three have answered the list is
    # `pending`. A room may refuse a member the lists; then the members are
    # those its presences show (`presence`). From then on what the room says
    # keeps it current: an occupant's presence with its real JID and
    # affiliation, an unavailable one taking the affiliation away (321, a
    # ban), and the room's own affiliation notices for someone not in it.
    # Leaving the room is not losing the affiliation.
    #
    # Kept with the room (Rooms, or SubRooms for a MUC/Sub room we are not
    # in, whose members are those its events show), so it goes with the room
    # on leave and on a disconnect: the member list is asked again at every
    # join, and nothing reads a stale one. A hidden room's are no one's.
    # Each change is told on the bus as muc:<MembersChanged> -jid $room.

    # The room's entry that holds its members: Rooms or SubRooms, "" for
    # none (or a hidden room).
    method MembersHome {roomJid} {
        if {[info exists Hidden($roomJid)]} { return "" }
        if {[info exists Rooms($roomJid)]} { return Rooms }
        if {[info exists SubRooms($roomJid)]} { return SubRooms }
        return ""
    }

    # What the room said it is is also kept per account (module state
    # muc_features, by room JID), so a room is known for what it is before
    # this connection's disco#info answers: a message written to a private
    # room before the join is encrypted and waits for it. Only the features
    # below are kept; "-" is a room seen with none of them, unlike a room
    # never seen. urn:xmpp:mam:2 says whether the room keeps an archive,
    # which a join asking for no history needs to know before the room's
    # disco#info answers (join, ArchivesNow).
    typevariable RememberedFeatures {muc_membersonly muc_nonanonymous urn:xmpp:occupant-id:0 urn:xmpp:mam:2}
    # How far before the newest stored row a join without the room's
    # archive asks the history from (ReadRoomHistory), in seconds.
    typevariable RoomHistoryMarginS 300
    # room -> its kept features, as read or written once (each presence
    # asks).
    variable KeptFeaturesOf -array {}

    # The kept features of a room as stored: "" for a room never seen, "-"
    # for one seen with none of them.
    method KeptFeatures {roomJid} {
        if {[info exists KeptFeaturesOf($roomJid)]} { return $KeptFeaturesOf($roomJid) }
        set kept ""
        if {[catch {set kept [[$client store] module_get_text [$client account_id] \
                muc_features $roomJid]}]} {
            return ""
        }
        set KeptFeaturesOf($roomJid) $kept
        return $kept
    }

    method KeepFeatures {roomJid features} {
        set kept {}
        foreach f $RememberedFeatures {
            if {$f in $features} { lappend kept $f }
        }
        set value [if {[llength $kept]} {string cat $kept} else {string cat -}]
        if {[$self KeptFeatures $roomJid] eq $value} return
        if {![catch {[$client store] commit [list [::tacky::core::storage::op_module_put_text \
                [$client account_id] muc_features $roomJid $value]]}]} {
            set KeptFeaturesOf($roomJid) $value
        }
    }

    # What was kept of $roomJid goes: it answered as no room.
    method ForgetFeatures {roomJid} {
        if {[$self KeptFeatures $roomJid] eq ""} return
        if {![catch {[$client store] commit [list [::tacky::core::storage::op_module_delete \
                [$client account_id] muc_features $roomJid]]}]} {
            set KeptFeaturesOf($roomJid) ""
        }
    }

    # {known 0|1 live 0|1 members_only 0|1 non_anonymous 0|1
    #  occupant_id 0|1}: `live` when the room answered this connection,
    # `known` when it did or a past one did; with $kept 1, what a past one
    # said alone.
    method PrivacyOf {roomJid {kept 0}} {
        set roomJid [jid norm $roomJid]
        set info [$self InfoOf $roomJid]
        set live 0
        if {!$kept && [dict get $info fetched]} {
            set feats [dict get $info features]
            set live 1
            set known 1
        } else {
            set feats [$self KeptFeatures $roomJid]
            set known [expr {$feats ne ""}]
        }
        return [dict create \
            known $known live $live \
            members_only [expr {"muc_membersonly" in $feats}] \
            non_anonymous [expr {"muc_nonanonymous" in $feats}] \
            occupant_id [expr {"urn:xmpp:occupant-id:0" in $feats}]]
    }

    # Whether anything says what the room is, for the question whether its
    # lines are to be encrypted (omemo RoomUnheard, mux ModePending; since
    # 1.5.0-rc1): its disco#info of this connection, what it said before
    # (KeptFeatures; a restored or copied store has them too), or its
    # refusal to say while it has us. A room that has never said takes
    # nothing with content until it has; mux hears of the change (RoomHeard).
    #
    # The refusal: only the two conditions an entity answers that does not
    # do disco#info at all (feature-not-implemented, service-unavailable: an
    # old service, a transport's room), and only while we are in the room on
    # this stream, which shows that the room is there and serves us. Such a
    # room can tell nobody that it is private, so no client encrypts in it.
    # No other error is an answer: item-not-found and gone are what a room
    # hidden from those it does not know says, forbidden and the like a
    # room that will not tell us, and a timeout or our own server's word
    # for a service out of reach (remote-server-*) is silence.
    #
    # Nor does what it said before count while it may have changed
    # (Restating; since 1.5.0-rc2).
    method Heard {roomJid} {
        if {[catch {jid norm $roomJid} roomJid]} { return 1 }
        if {[$self Restating $roomJid]} { return 0 }
        if {[dict get [$self PrivacyOf $roomJid] known]} { return 1 }
        expr {[info exists Rooms($roomJid)] && [dict getdef $Rooms($roomJid) infoRefused 0]
            && [dict get $Rooms($roomJid) joined] && [dict getdef $Rooms($roomJid) stream -1] == $StreamSerial}
    }

    # Whether the room is saying anew what it is: a configuration that may
    # make it private is on its way (SubmitOut) or was told (Changed), and
    # its disco#info after that is not in, or it was open when we were last
    # in it and the join's disco#info is out (RejoinAsks). LineGate's lines
    # wait for that, and everything else with content does as for a room
    # never heard: a correction, a reaction, a file's upload.
    method Restating {roomJid} {
        if {[info exists Changed($roomJid)]} { return 1 }
        expr {[info exists Rooms($roomJid)] && ([dict get $Rooms($roomJid) infoWait] == 2
            || [dict get $Rooms($roomJid) infoWait]
                && ([dict get $Rooms($roomJid) infoPending] || [dict get $Rooms($roomJid) submitOut]))}
    }

    # Whether that is for a join's first answer alone (infoWait 2): nothing
    # says that the room changed, so what waits is held for the one answer,
    # an error and iq's timeout too, asked once, and never fails for it
    # (omemo ModeWait).
    method RejoinAsks {roomJid} {
        if {[catch {jid norm $roomJid} roomJid] || [info exists Changed($roomJid)]} { return 0 }
        expr {[info exists Rooms($roomJid)] && [dict get $Rooms($roomJid) infoWait] == 2
            && ![dict get $Rooms($roomJid) submitOut]}
    }

    # The room's disco#info came back as an error: kept when it is one of
    # the two that say "nothing to tell" (Heard).
    method NoteInfoRefused {roomJid stanza} {
        if {![info exists Rooms($roomJid)] || [info exists Hidden($roomJid)]} return
        # Only one given while the room has us on this stream: before the
        # join it may be our own server's word for a service not there.
        set refused [expr {[xsearch $stanza -get @type] eq "error"
            && [dict get [stanza_error $stanza] condition] in {feature-not-implemented service-unavailable}
            && [dict get $Rooms($roomJid) joined] && [dict getdef $Rooms($roomJid) stream -1] == $StreamSerial}]
        if {$refused eq [dict getdef $Rooms($roomJid) infoRefused 0]} return
        dict set Rooms($roomJid) infoRefused $refused
        $self TellHeard $roomJid
    }

    # A disco#info answer of a room that somebody else here asked (mux's
    # own questions, an invitation's vetting), for a room this module has
    # no join or subscription of: what it says it is is kept as a join's
    # answer is, so the room is heard (Heard) and its lines are judged by
    # it. Only a conference's answer; an error says nothing here.
    method LearnFeatures {roomJid stanza} {
        if {[catch {jid norm [jid bare $roomJid]} roomJid] || [$self MembersHome $roomJid] ne ""
                || [info exists Hidden($roomJid)]} return
        set info [$self ParseRoomInfo $roomJid $stanza]
        if {$info eq "" || ![dict get $info conference]} return
        set was [$self RoomReasons $roomJid 1]
        $self KeepFeatures $roomJid [dict get $info features]
        set reasons [$self RoomReasons $roomJid]
        if {$reasons ne $was} {
            $client bus publish muc:<PrivacyChanged> -jid $roomJid -was $was -reasons $reasons
        }
        if {$was eq "unknown"} { $self TellHeard $roomJid }
    }

    # A line waits to hear what the room is (omemo ModeWait): the room is
    # asked on this stream, as the line itself would have it asked. A join
    # that is out, or a stay of this stream, has asked; a stay of a stream
    # gone, or a bookmarked room we are not in, is joined as LineGate joins
    # it for a line. Any other room is omemo's to follow (FollowChannel).
    method AskRoom {roomJid} {
        if {[catch {jid norm [jid bare $roomJid]} roomJid] || $roomJid eq ""
                || [catch {$client conn connected_since} since] || $since == 0} return
        # Until it is heard a fresh stream asks again (OnFreshStream), as it
        # does for a line that waited in the room for its disco#info.
        set AskWaits($roomJid) 1
        if {[info exists Rooms($roomJid)]} {
            set r $Rooms($roomJid)
            if {![dict get $r joined] || [dict get $r leaving]
                    || [dict getdef $r stream -1] == $StreamSerial} return
        }
        $self LineGate $roomJid {*}[AskNone]
    }
    variable AskWaits -array {}
    proc AskNone {} { set none [list apply {args {}}]; list $none $none }

    # The room is asked what it is once more, whatever became of the last
    # question (omemo ReAsk: something waits to hear, and an answer may
    # have been lost): a room we are in or joining its disco#info again,
    # one followed alone the same, any other as AskRoom asks it.
    method AskInfoAgain {roomJid} {
        if {[catch {jid norm [jid bare $roomJid]} roomJid] || $roomJid eq ""
                || [catch {$client conn connected_since} since] || $since == 0
                || [info exists Hidden($roomJid)] || [$self Heard $roomJid]
                || [$self RejoinAsks $roomJid]} return
        if {[info exists Rooms($roomJid)]} {
            dict set Rooms($roomJid) infoPending 0
            $self FetchRoomInfo $roomJid
        } elseif {[info exists SubRooms($roomJid)]} {
            dict set SubRooms($roomJid) asked 0
            $self SubRoom $roomJid
        } else {
            $self AskRoom $roomJid
        }
    }

    # What is known of the room for Heard may have changed.
    method TellHeard {roomJid} {
        if {[$self Heard $roomJid]} { unset -nocomplain AskWaits($roomJid) }
        if {[$client has mux]} { catch {$client mux RoomHeard $roomJid} }
    }

    # Why the room's readers are not known, as a list of words ({} when
    # they are): unknown (the room has never said what it is),
    # not_members_only, anonymous. With $kept 1, by what it said before
    # this connection.
    method RoomReasons {roomJid {kept 0}} {
        set info [$self PrivacyOf $roomJid $kept]
        if {![dict get $info known]} { return {unknown} }
        set out {}
        if {![dict get $info members_only]} { lappend out not_members_only }
        if {![dict get $info non_anonymous]} { lappend out anonymous }
        return $out
    }

    # The room said what it is (or, at the join, what it said before): that
    # is kept, and a change in whether its readers are known is told on the
    # bus as muc:<PrivacyChanged> -jid $room -was $reasons -reasons $reasons
    # (RoomReasons). A private room we are in has its members asked, and
    # the occupants seen before it said so are taken; a room that is not
    # private has none. An answer without a conference identity (XEP-0045
    # 6.4: a room's has one) is no room's -- a contact's bare JID joined as
    # one, answered by its server -- and is not kept: kept, it would make
    # that contact's 1:1 chat a room for good (omemo IsRoom, PrivacyOf's
    # `known`), its OMEMO off over the user's choice. A row kept for the
    # JID before goes with it.
    method NoteRoomFeatures {roomJid} {
        if {[info exists Hidden($roomJid)]} return
        $self PeopleFetchSoon $roomJid
        set info [$self InfoOf $roomJid]
        if {[dict get $info fetched] && ![dict getdef $info conference 1]} {
            $self ForgetFeatures $roomJid
            $self TellHeard $roomJid
        } elseif {[dict get $info fetched]} {
            set was [$self RoomReasons $roomJid 1]
            $self KeepFeatures $roomJid [dict get $info features]
            set reasons [$self RoomReasons $roomJid]
            if {$reasons ne $was} {
                $client bus publish muc:<PrivacyChanged> -jid $roomJid \
                    -was $was -reasons $reasons
            }
            # Its first word here: what waited to know goes on (Heard).
            if {$was eq "unknown"} { $self TellHeard $roomJid }
        }
        set home [$self MembersHome $roomJid]
        if {$home eq ""} return
        upvar 0 ${home}($roomJid) room
        if {[llength [$self RoomReasons $roomJid]]} {
            # A list asked on what the room said before is not taken.
            set changed [expr {[dict size [dict get $room members]] > 0}]
            dict set room members {}
            if {[dict getdef $room memberList none] ne "none"} {
                dict set room memberList none
                dict set room memberSerial [incr MemberSerial]
                set changed 1
            }
            if {$changed} { $self EmitMembers $roomJid }
            return
        }
        if {[dict getdef $room memberList none] eq "none"
                && (($home eq "Rooms" && [dict get $room joined]) || [$self SubChannel $roomJid])} {
            $self FetchMembers $roomJid
        }
        set changed 0
        dict for {nick occ} [dict get $room occupants] {
            if {[$self NoteOccupant $roomJid $occ 0]} { set changed 1 }
        }
        if {$changed} { $self EmitMembers $roomJid }
    }

    # A MUX channel followed over MUC/Sub alone (SubRooms, not joined):
    # its service answers a member's muc#admin lists in or out of the
    # channel (the OM round's contract 3), so its readers are known for
    # OMEMO without a join.
    method SubChannel {roomJid} {
        expr {[$self MembersHome $roomJid] eq "SubRooms" && [$client has mux]
              && ![catch {$client mux IsOmemoChannel $roomJid} c] && $c}
    }

    # Any other room followed over MUC/Sub alone. A line goes there without
    # a join, so an encrypted one needs the room's lists the same way (since
    # 1.5.0-rc3: before, nothing asked for them, and the line waited for
    # days); a room that keeps them from us fails it (omemo PlanRoom).
    # Whoever is taken off a list while nobody of ours is in the room is not
    # told to us for certain, so a list MEMBERS_AGAIN_MS old is asked again
    # before a send.
    method FollowedAlone {roomJid} {
        expr {[$self MembersHome $roomJid] eq "SubRooms" && ![$self SubChannel $roomJid]
              && [$self Subscribed $roomJid]}
    }
    method MembersStale {roomJid} {
        if {[catch {jid norm $roomJid} roomJid] || ![$self FollowedAlone $roomJid]} { return 0 }
        expr {[dict getdef $SubRooms($roomJid) memberList none] eq "complete"
            && [tacky::clock milliseconds] - [dict getdef $SubRooms($roomJid) membersAskedAt -1000000000] >= $MEMBERS_AGAIN_MS}
    }

    # A MUX channel we write to with no XEP-0045 join (the native join's
    # subscription alone: interop IO-2): followed as a MUC/Sub room, its
    # disco#info asked (then its member lists, NoteRoomFeatures), or its
    # lists asked again when it is followed already.
    method FollowChannel {roomJid} {
        if {[catch {jid norm $roomJid} roomJid]} return
        if {[$self MembersHome $roomJid] eq ""} {
            if {[info exists Hidden($roomJid)]} return
            $self SubRoom $roomJid
            return
        }
        $self FetchMembers $roomJid
    }

    # The owner, admin and member lists, asked together (`members`): of a
    # room we are in, or of one we follow over MUC/Sub alone.
    #
    # Never of a room that does not have us yet (a join that is out): the
    # lists are a member's to read from inside, a stranger is refused, and
    # the refusal said nothing of who is there (MemberList). They are asked
    # once we are in (OnJoinedAskMembers, omemo PlanRoom). A followed
    # channel that refused is not asked again for MEMBERS_AGAIN_MS: what
    # waits for it is driven again by each answer.
    typevariable MEMBERS_AGAIN_MS 10000
    method FetchMembers {roomJid} {
        set home [$self MembersHome $roomJid]
        set alone [$self FollowedAlone $roomJid]
        if {$home ne "Rooms" && !$alone && ![$self SubChannel $roomJid]} return
        if {$home eq "Rooms" && ![$self InNow $roomJid]} return
        upvar 0 ${home}($roomJid) room
        if {[dict getdef $room memberList none] eq "pending"} return
        set now [tacky::clock milliseconds]
        if {$home ne "Rooms" && [dict getdef $room memberList none] in {presence partial}
                && $now - [dict getdef $room membersAskedAt -1000000000] < $MEMBERS_AGAIN_MS} return
        dict set room membersAskedAt $now
        # Whom the new list does not name is out of it.
        if {$alone} { dict set room members {} }
        set serial [incr MemberSerial]
        dict set room memberList pending
        dict set room memberSerial $serial
        if {[catch {
            $self members -jid $roomJid -withrefused 1 \
                -command [mymethod OnMembers $roomJid $serial] \
                -onerror [mymethod OnMembersRefused $roomJid $serial]
        } err]} {
            jlog warn "$roomJid: the member list could not be asked: $err"
            dict set room memberList presence
        }
        $self EmitMembers $roomJid
    }

    # The entry of $roomJid the member lists asked under $serial are for
    # (Rooms or SubRooms), "" when it is gone or was asked again since.
    method MembersAsked {roomJid serial} {
        set home [$self MembersHome $roomJid]
        if {$home eq ""} { return "" }
        upvar 0 ${home}($roomJid) room
        expr {[dict getdef $room memberSerial 0] == $serial ? $home : ""}
    }

    method OnMembers {roomJid serial items {refused 0}} {
        # A reply to a join we have since left or redone.
        set home [$self MembersAsked $roomJid $serial]
        if {$home eq ""} return
        upvar 0 ${home}($roomJid) room
        foreach it $items {
            $self SetMember $roomJid [dict get $it jid] [dict get $it affiliation]
        }
        dict set room memberList [expr {$refused ? "partial" : "complete"}]
        if {$refused} {
            jlog inform "$roomJid: $refused of the 3 affiliation lists refused;\
                members are also those its presences show"
        }
        $self EmitMembers $roomJid
    }

    # All three lists refused (a member may not see them in every room): the
    # members are those seen in the room, as in Conversations.
    method OnMembersRefused {roomJid serial text} {
        set home [$self MembersAsked $roomJid $serial]
        if {$home eq ""} return
        upvar 0 ${home}($roomJid) room
        jlog inform "$roomJid: the member list was refused ($text);\
            members are those its presences show"
        dict set room memberList presence
        $self EmitMembers $roomJid
    }

    # Add or drop one member on the room's word. 1 when that changed it.
    method SetMember {roomJid real affil} {
        set home [$self MembersHome $roomJid]
        if {$home eq ""} { return 0 }
        upvar 0 ${home}($roomJid) room
        # Read and written in place: a local copy of the members alive
        # across the write would copy them all for each one a join adds.
        if {$affil in {owner admin member}} {
            if {[dict exists $room members $real] && [dict get $room members $real] eq $affil} {
                return 0
            }
            dict set room members $real $affil
            return 1
        }
        if {![dict exists $room members $real]} { return 0 }
        dict unset room members $real
        jlog debug "$roomJid: $real is no longer a member ($affil)"
        return 1
    }

    # An occupant as the room describes it: its real JID when the room
    # says, with its affiliation, which makes and unmakes members. Only in a
    # room whose readers are known: any other (a big public one, or one
    # cycling fresh JIDs) has no members to speak of. 1 when that changed
    # them; told unless $tell is 0.
    method NoteOccupant {roomJid occ {tell 1}} {
        if {[$self MembersHome $roomJid] eq ""} { return 0 }
        if {[llength [$self RoomReasons $roomJid]]} { return 0 }
        set real [$self OccupantRealJid $occ]
        if {$real eq ""} { return 0 }
        set affil [dict get $occ affiliation]
        if {$affil eq ""} { return 0 }
        if {![$self SetMember $roomJid $real $affil]} { return 0 }
        if {$tell} { $self EmitMembers $roomJid }
        return 1
    }

    # An occupant gone: gone is not removed, since a member out of the room
    # still reads its archive. Only an affiliation taken away (321, a ban)
    # removes.
    method NoteUnavailable {roomJid occ} {
        if {[dict get $occ affiliation] in {none outcast}} {
            $self NoteOccupant $roomJid $occ
        }
    }

    # The room's notice that someone's affiliation changed (XEP-0045
    # 9.3-9.8, status 101 when they are not in the room).
    method NoteAffiliation {roomJid target affil} {
        if {[$self MembersHome $roomJid] eq ""} return
        if {$target eq "" || ![jid valid $target]} return
        if {[$self SetMember $roomJid [jid norm [jid bare $target]] $affil]} {
            $self EmitMembers $roomJid
        }
    }

    method EmitMembers {roomJid} {
        $client bus publish muc:<MembersChanged> -jid $roomJid
        $self PeopleChanged $roomJid
    }

    # MemberList $room -> {list none|pending|complete|partial|presence
    #                      members {jid affiliation ...}}
    #
    # "Not known" is not "nobody" (since 1.5.0-rc1). `presence` and
    # `partial` say that the room would not show us its lists, or not all
    # of them, and that its members are those its presences show: that is
    # knowledge only while we are in the room on this stream and have seen
    # them. A list refused to us before the room has us, or to one who
    # follows a channel without joining it, names nobody because nobody
    # was shown, and read as "we are alone here" a line was sealed for our
    # own devices and nobody else. Such a list is `none` here: who reads
    # the room is not known, and what is written waits (omemo PlanRoom,
    # matrix NativeFacts).
    method MemberList {roomJid} {
        set roomJid [jid norm $roomJid]
        set home [$self MembersHome $roomJid]
        if {$home eq ""} {
            return [dict create list none members {}]
        }
        upvar 0 ${home}($roomJid) room
        set list [dict getdef $room memberList none]
        if {$list in {presence partial} && ![$self InNow $roomJid]} { set list none }
        return [dict create list $list members [dict get $room members]]
    }

    # Whether we are in the room on this stream: its self-presence came,
    # after the presences of those in it.
    method InNow {roomJid} {
        expr {[info exists Rooms($roomJid)] && [dict get $Rooms($roomJid) joined]
            && [dict getdef $Rooms($roomJid) stream -1] == $StreamSerial}
    }

    # The rooms $realJid is a member of.
    method RoomsOfMember {realJid} {
        set out {}
        foreach home {Rooms SubRooms} {
            foreach roomJid [array names $home] {
                if {[$self MembersHome $roomJid] ne $home} continue
                if {[dict exists [set ${home}($roomJid)] members $realJid]} {
                    lappend out $roomJid
                }
            }
        }
        return [lsort -unique $out]
    }

    # members -jid $room: everyone with an affiliation, as
    # {{jid J affiliation A nick N} ...} -- the owner, admin and member
    # lists asked together (XEP-0045 9.5, 10.5, 10.8), which is who can
    # read a members-only room's messages. A list the room will not show
    # us is left out; only when all three are refused is it an error.
    # -withrefused 1 (for tacky_omemo, not the wire) calls -command with a
    # second argument, how many of the three lists were refused, since a
    # list left out is a reader not encrypted to.
    method members {args} {
        array set opts {-command "" -onerror "" -withrefused 0}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client muc members $opts(-command) $opts(-onerror)]
        set roomJid [jid norm $opts(-jid)]
        # XEP-0463: a room that confirmed our versioned list this join
        # answers from it, nothing asked.
        set cached [$self MavMembers $roomJid]
        if {$cached ne "NONE"} {
            if {$opts(-command) ne ""} {
                set cmd $opts(-command)
                if {$opts(-withrefused)} {
                    tacky::clock after 0 [list {*}$cmd $cached 0]
                } else {
                    tacky::clock after 0 [list {*}$cmd $cached]
                }
            }
            return
        }
        set tag [incr MembersSerial]
        set MembersPending($tag) [dict create left 3 items {} error "" room $roomJid \
            command $opts(-command) onerror $opts(-onerror) \
            withrefused $opts(-withrefused)]
        foreach affil {owner admin member} {
            $client iq request -type get -to $roomJid \
                -command [mymethod OnMembersList $tag] \
                -payload [j query -ns http://jabber.org/protocol/muc#admin {
                    j item -affiliation $affil
                }]
        }
    }

    method OnMembersList {tag stanza} {
        if {![info exists MembersPending($tag)]} return
        set st $MembersPending($tag)
        dict incr st left -1
        if {[xsearch $stanza -get @type] eq "error"} {
            if {[dict get $st error] eq ""} {
                dict set st error [$self ActionErrorText \
                    [dict get [stanza_error $stanza] condition]]
            }
            dict set st failed [expr {[dict getdef $st failed 0] + 1}]
        } else {
            xsearch $stanza query item -script it {
                set jid_ [xsearch $it -get @jid]
                set affil [xsearch $it -get @affiliation]
                if {$jid_ eq "" || ![jid valid $jid_]
                        || $affil ni {owner admin member}} continue
                dict lappend st items [dict create jid [jid norm [jid bare $jid_]] \
                    affiliation $affil nick [xsearch $it -get @nick]]
                $self NoteGuest [dict get $st room] $jid_ [IsGuestItem $it]
            }
        }
        if {[dict get $st left] > 0} {
            set MembersPending($tag) $st
            return
        }
        unset MembersPending($tag)
        if {[dict getdef $st failed 0] == 3} {
            if {[dict get $st onerror] ne ""} {
                {*}[dict get $st onerror] [dict get $st error]
            }
            return
        }
        # One entry per JID, the highest affiliation winning.
        set rank {owner 3 admin 2 member 1}
        set byJid [dict create]
        foreach it [dict get $st items] {
            set j_ [dict get $it jid]
            if {![dict exists $byJid $j_] || [dict get $rank [dict get $it affiliation]]
                    > [dict get $rank [dict get [dict get $byJid $j_] affiliation]]} {
                dict set byJid $j_ $it
            }
        }
        if {[dict get $st command] ne ""} {
            if {[dict get $st withrefused]} {
                {*}[dict get $st command] [dict values $byJid] [dict getdef $st failed 0]
            } else {
                {*}[dict get $st command] [dict values $byJid]
            }
        }
    }

    # search -jid $room -text $text: the room's members found by name, by
    # XEP-0055 at the room's JID, as {{nick N jid J affiliation A} ...} in
    # the room's order -- for a room that has members without presence (a
    # gateway's group: tackygram's rooms answer jabber:iq:search with nick,
    # jid and affiliation), so a mention picker can name someone not in the
    # occupant list. The room's form is asked first and the text goes into
    # its first text field (`search`, else `nick`, else the first
    # text-single one; a legacy form's <nick/> or <first/>); a room that
    # offers no search, or no text field, is an error. A row's nick and
    # affiliation are its fields of those names ("" when absent), its jid
    # the row's jid made bare ("" when none or not a JID); a row with
    # neither nick nor jid is left out.
    method search {args} {
        array set opts {-command "" -onerror "" -text ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client muc search $opts(-command) $opts(-onerror)]
        set roomJid [jid norm [jid bare [dict get $args -jid]]]
        set text [string trim $opts(-text)]
        if {$text eq ""} { error "search: -text is empty" }
        $client search form -service $roomJid \
            -command [mymethod OnSearchForm $roomJid $text $opts(-command) $opts(-onerror)] \
            -onerror [mymethod OnSearchFailed $opts(-onerror)]
    }

    method OnSearchForm {roomJid text command onerror form} {
        set texts {}
        foreach f [dict get $form fields] {
            if {[dict get $f type] in {text-single ""} && [dict get $f var] ne ""} {
                lappend texts [dict get $f var]
            }
        }
        set var ""
        foreach want {search nick first} {
            if {$want in $texts} { set var $want; break }
        }
        if {$var eq "" && [llength $texts]} { set var [lindex $texts 0] }
        if {$var eq ""} {
            $self OnSearchFailed $onerror "The room offers no search by name"
            return
        }
        $client search submit -service $roomJid -form $form -values [list $var $text] \
            -command [mymethod OnSearchFound $command] \
            -onerror [mymethod OnSearchFailed $onerror]
    }

    method OnSearchFound {command result} {
        set out {}
        foreach row [dict get $result rows] {
            set fields [dict get $row fields]
            set nick [dict getdef $fields nick ""]
            set j_ [dict get $row jid]
            set j_ [if {$j_ ne "" && [jid valid $j_]} {jid norm [jid bare $j_]}]
            if {$nick eq "" && $j_ eq ""} continue
            lappend out [dict create nick $nick jid $j_ \
                affiliation [dict getdef $fields affiliation ""]]
        }
        if {$command ne ""} { {*}$command $out }
    }

    method OnSearchFailed {onerror text} {
        if {$onerror ne ""} { {*}$onerror $text }
    }

    # =====================================================================
    # Joining / Leaving
    # =====================================================================

    # join answers -command with {jid nick} once the room takes us in, and
    # -onerror with the refusal's text -- or after JoinTimeoutMs without an
    # answer, when the join is given up (an unavailable presence, in case
    # the room is only slow) and <Error> says remote-server-timeout. Every
    # join is answered exactly once, whatever ends it: the room destroyed,
    # the server putting us out, a leave we asked for, a disconnect, all
    # before the room's presence for us, each answer -onerror with its
    # reason. A join asked again while the first is pending joins it when
    # it asks for the same nick (the presence goes out again and both are
    # answered together); as another nick it supersedes the first, whose
    # -onerror says so.
    method join {args} {
        # Taken at once: a join made from inside this one, by an answer's or
        # an event's listener, is its own.
        lassign [list $JoiningHidden $JoiningExisting] hidden existing
        set JoiningHidden 0
        set JoiningExisting 0
        array set opts {-nick "" -password "" -history {} -command "" -onerror ""}
        array set opts $args
        # An anonymous account's nick (account add -nick)
        # is every join's when the host names none.
        if {$opts(-nick) eq "" && ![catch {$client cget -nick} n]} { set opts(-nick) $n }
        set opts(-onerror) [tacky_onerror $client muc join $opts(-command) $opts(-onerror)]
        set opts(-jid) [jid norm $opts(-jid)]
        set fromLost 0
        if {$opts(-history) eq "" && ([$self ArchiveRead $opts(-jid)]
                || [$self ArchivesNow $opts(-jid)] || [$self LostSince $opts(-jid)] ne "")} {
            set opts(-history) [$self ReadRoomHistory $opts(-jid)]
            set fromLost [dict exists $opts(-history) seconds]
        }
        set historyAttrs [$self HistoryAttrs $opts(-history)]
        # Not thrown: bookmarks joins every autojoin room in one loop, and
        # one bad row must not keep the others out.
        # Our nick is ours to write: held to PRECIS (::jid::NickWhy: after
        # resourceprep's mapping to nothing), as what we receive is not.
        if {$opts(-nick) eq "" || ![jid valid $opts(-jid)/$opts(-nick)]
                || [::jid::NickWhy $opts(-jid) $opts(-nick)] ne ""} {
            jlog warn "muc join: \"$opts(-nick)\" is no nick for $opts(-jid)"
            if {$opts(-onerror) ne ""} {
                {*}$opts(-onerror) "Invalid nickname"
            }
            $self emit muc <Error> -jid $opts(-jid) -error jid-malformed -stanza ""
            return
        }

        # A MUX channel with requirements (mux-0 7.1) has no XEP-0045
        # face: never joined as a room (an MLS or Megolm channel of a 1.3
        # beta: neither is in 1.3); refused as not implemented.
        if {[$client has mux] && ![catch {$client mux NoMucFace $opts(-jid)} nf] && $nf} {
            set missing [$client mux Missing $opts(-jid)]
            jlog inform "muc join: $opts(-jid) is a MUX channel with requirements; not joined as a room"
            if {$opts(-onerror) ne ""} {
                {*}$opts(-onerror) [join [list no_muc_face {*}$missing] \n]
            }
            # feature-not-implemented, not not-acceptable: no nick helps.
            $self emit muc <Error> -jid $opts(-jid) -error feature-not-implemented -stanza ""
            return
        }

        # A roster contact is no room (a `muc join` on a contact's bare JID by
        # mistake would make the contact a room for the session, its messages
        # filed under a full-JID chat): refused unless it is bookmarked as
        # one, or a room we are in or joining already. One not in the roster
        # is caught by its disco#info (OnRoomInfo, NotARoom).
        if {!$hidden && ![info exists Rooms($opts(-jid))]
                && [$self IsContactNotRoom $opts(-jid)]} {
            jlog warn "muc join: $opts(-jid) is a contact in the roster, not a room; not joined"
            if {$opts(-onerror) ne ""} {
                {*}$opts(-onerror) "This is a contact, not a group chat"
            }
            $self emit muc <Error> -jid $opts(-jid) -error not-acceptable -stanza ""
            return
        }

        # A hidden join never takes over a room we are in or joining as
        # ourselves: it would drop the room's messages, and its leave
        # would take us out of the room.
        if {$hidden && [info exists Rooms($opts(-jid))]
                && ![info exists Hidden($opts(-jid))]} {
            error "muc JoinHidden: $opts(-jid) is a room we are in or joining"
        }

        # A room we are in already. Under the same nick there
        # is nothing to ask: a second join would make the room resend every
        # occupant (XEP-0045 7.2: a resynchronisation) and the host hear
        # <Joined> twice; the join is answered as done. Under another nick
        # it is a nick change, answered once the room has us under the new
        # one, or refused with the room's refusal of it. Only for a room we
        # joined on this stream: one still marked joined from a stream gone
        # (a fresh one's LeaveStale has not run yet) is not one we are in,
        # and is joined as any other.
        if {[info exists Rooms($opts(-jid))] && [dict get $Rooms($opts(-jid)) joined]
                && ![dict get $Rooms($opts(-jid)) leaving]
                && [dict getdef $Rooms($opts(-jid)) stream -1] == $StreamSerial
                && ![info exists Hidden($opts(-jid))]} {
            set cur [dict get $Rooms($opts(-jid)) nick]
            if {$opts(-nick) eq $cur} {
                if {$opts(-command) ne ""} {
                    tacky::clock after 0 [list {*}$opts(-command) [dict create jid $opts(-jid) nick $cur]]
                }
                return
            }
            if {$opts(-command) ne "" || $opts(-onerror) ne ""} {
                lappend JoinCallbacks($opts(-jid)) [list $opts(-command) $opts(-onerror)]
            }
            $self nick -jid $opts(-jid) -nick $opts(-nick)
            return
        }

        # A join still pending under another nick is over: its -onerror is
        # answered before its callbacks are dropped. Under the same nick
        # the new callbacks are kept beside it, answered with it.
        if {[info exists Rooms($opts(-jid))]
                && ![dict get $Rooms($opts(-jid)) joined]
                && [dict get $Rooms($opts(-jid)) nick] ne $opts(-nick)} {
            $self FailJoin $opts(-jid) \
                "Superseded by a join as $opts(-nick)"
        }

        # A stay still counted (joined: a leave of ours unanswered, a stream
        # gone) is over now: the host heard <Joined> for it and hears it
        # end before this join's.
        if {[info exists Rooms($opts(-jid))] && [dict get $Rooms($opts(-jid)) joined]} {
            $self emit muc <Left> -jid $opts(-jid) -nick [dict get $Rooms($opts(-jid)) nick] \
                -involuntary [expr {![dict get $Rooms($opts(-jid)) leaving]}] -codes {}
        }

        # Initialize room tracking state. The occupants a pending join
        # replaced has heard of stay: the room sends them only ahead of
        # taking us in, and should it take that join, it reads this one,
        # from an occupant, as a nick change, which brings no roster
        # A stale stay's end drops them (OnUnavailable).
        set kept [dict create]
        set keptTold 0
        if {[info exists Rooms($opts(-jid))] && ![dict get $Rooms($opts(-jid)) joined]} {
            set kept [dict get $Rooms($opts(-jid)) occupants]
            set keptTold [dict get $Rooms($opts(-jid)) told]
        }
        set waiting [$self TakeJoinResult $opts(-jid)]
        $self Abandon $opts(-jid)
        unset -nocomplain DestroyTold($opts(-jid))
        $self CancelJoinTimer $opts(-jid)
        if {$hidden} {
            set Hidden($opts(-jid)) 1
            if {[array size HiddenEver] >= 1024} { array unset HiddenEver * }
            set HiddenEver($opts(-jid)) 1
        } else {
            unset -nocomplain Hidden($opts(-jid))
        }
        set Rooms($opts(-jid)) [dict create \
            nick $opts(-nick) myOccupantId "" subject "" joined 0 \
            leaving 0 occupants [dict create] \
            serial [incr JoinSerial] pinging 0 nextPing 0 \
            info [dict create fetched 0 features {} name "" form {}] \
            infoPending 0 created 0 show "" status "" custom 0 sent {} ext {} \
            mav [$self MavStart $opts(-jid)] \
            members {} memberList none memberSerial 0 \
            joinId "" joinIds {} wantNick "" nickTo "" nickSince 0 \
            pingOwed 0 owed 0 retried 0 told $keptTold stray "" \
            existing $existing locked 0 submitOut 0 \
            infoWait [expr {$hidden ? 0 : ![$self SeenBefore $opts(-jid)] ? 1
                : [$self OnlyWasOpen $opts(-jid)] ? 2 : 0}]]
        dict set Rooms($opts(-jid)) occupants $kept

        if {$opts(-command) ne "" || $opts(-onerror) ne ""} {
            lappend JoinCallbacks($opts(-jid)) \
                [list $opts(-command) $opts(-onerror)]
        }
        # XEP-0045 §7.12: our reserved nick in the room is asked before we
        # enter it (once a session), beside the disco#info, so it costs the
        # join no round trip; a refusal of the join's nick is tried once
        # more under it (OnPresenceError). A hidden room is our own.
        if {!$hidden} { $self AskReservedNick $opts(-jid) }

        # The room's disco#info before the presence, so the answer is in
        # before the room's first message: what it vouches for (XEP-0421
        # occupant ids) decides how those are read. A room this join
        # creates answers item-not-found; it is asked again once in.
        $self FetchRoomInfo $opts(-jid)

        dict set Rooms($opts(-jid)) enter [list $opts(-password) $historyAttrs]
        if {$fromLost} { catch {$client message LostAsked $opts(-jid)?join} }
        if {$existing && [dict get $Rooms($opts(-jid)) infoPending]} {
            # JoinIfExists: the presence goes out on the disco#info's
            # answer (OnRoomInfo), unless the room is not there.
            dict set Rooms($opts(-jid)) await 1
            $self ArmJoinTimer $opts(-jid)
        } else {
            $self ArmJoinTimer $opts(-jid)
            $self SendJoinPresence $opts(-jid)
        }
        $self emit muc <Joining> -jid $opts(-jid)
        # Lines that waited in the stay this join replaced.
        $self AskWaitersAgain $opts(-jid)
        $self EndJoinResult $opts(-jid) $waiting superseded
    }

    # A join made by the library itself, not asked by the user: bookmarks'
    # autojoin at sign-in, its rejoin after a fresh stream or a removal, an
    # autojoin another device turned on. Its presence waits for the room's
    # disco#info (the one every join asks), and a room that answers
    # item-not-found or gone is not joined: a join presence to a room that
    # does not exist creates it, so a destroyed room with a bookmark left
    # behind would come back, empty and with the server's defaults, on every
    # sign-in. The join is answered as
    # failed, <Gone> and <Error> say why, and the bookmark is left as it is.
    # Any other answer (the room there, a timeout, a server that does not
    # answer disco#info) joins, and is taken back should the room be made
    # by it all the same (201: JoinMadeRoom). `join` itself, the user's,
    # still creates a room that is not there: that is how rooms are made.
    method JoinIfExists {args} {
        set JoiningExisting 1
        try {
            $self join {*}$args
        } finally {
            set JoiningExisting 0
        }
    }

    # JoinIfExists' room answered that it does not exist: no presence.
    method JoinGone {roomJid stanza} {
        set condition [dict get [stanza_error $stanza] condition]
        jlog inform "$roomJid: not joined, the room does not exist (disco#info $condition)"
        $self FailHeldPms $roomJid "The room does not exist"
        $self FailJoin $roomJid "The room does not exist"
        $self CleanupRoom $roomJid
        $self emit muc <Gone> -jid $roomJid -error $condition
        $self emit muc <Error> -jid $roomJid -error $condition -stanza $stanza
    }

    # Whether anything says that a room we joined as existing was there
    # before our presence: its disco#info answered, or somebody (another
    # session of ours too) was in it. Openfire says 201 to whoever joins a
    # room not configured yet, and giving that up destroys it: the room our
    # other device had made a moment before (its bookmark came first).
    method RoomWasThere {roomJid} {
        expr {[dict get $Rooms($roomJid) info fetched] || [dict size [dict get $Rooms($roomJid) occupants]] > 0}
    }

    # JoinIfExists' presence made the room (201): its disco#info did not
    # say that it was not there (no answer, a service still starting). The
    # room is given up as XEP-0045 10.1.3 has it, its first configuration
    # cancelled and we out of it, and told as one that does not exist.
    method JoinMadeRoom {roomJid nick stanza} {
        jlog inform "$roomJid: the join of a room thought to exist made it; given up"
        $client iq request -type set -to $roomJid \
            -payload [j query -ns http://jabber.org/protocol/muc#owner {
                j x -ns jabber:x:data -type cancel
            }]
        $client write [j presence -to $roomJid/$nick -type unavailable -id ml[incr JoinIdSeq]]
        dict set Rooms($roomJid) joinIds {}
        $self FailHeldPms $roomJid "The room does not exist"
        $self FailJoin $roomJid "The room does not exist"
        $self CleanupRoom $roomJid
        $self emit muc <Gone> -jid $roomJid -error item-not-found
        $self emit muc <Error> -jid $roomJid -error item-not-found -stanza $stanza
    }

    # The join's presence, under the room's nick as Rooms has it, with the
    # password and <history/> the join asked (Rooms enter).
    method SendJoinPresence {roomJid} {
        set nick [dict get $Rooms($roomJid) nick]
        dict set Rooms($roomJid) wroteLive \
            [expr {[catch {$client conn connected_since} since] == 0 && $since != 0}]
        lassign [dict get $Rooms($roomJid) enter] password historyAttrs
        # Build <x xmlns='muc'> with optional children
        set mucChildren {}
        if {$password ne ""} {
            lappend mucChildren password $password
        }

        set id mj[incr JoinIdSeq]
        dict set Rooms($roomJid) joinId $id
        dict lappend Rooms($roomJid) joinIds $id
        # What our presence carries (the header), but a module's extension:
        # those wait until we are in.
        set own [$self OwnChildren $roomJid 0]
        dict set Rooms($roomJid) sent $own
        # An anonymous account says it is a guest, for a MUX channel joined
        # as a MUC room (mux-0.md 8.1); another room
        # ignores the element.
        set guest_ ""
        catch {set guest_ [$client GuestMark]}
        $client write [j presence -to $roomJid/$nick -id $id {
            foreach child_ $own { j #as-is $child_ }
            if {$guest_ ne ""} { j #as-is $guest_ }
            j x -ns http://jabber.org/protocol/muc {
                if {$mucChildren ne ""} {
                    foreach {ctag cval} $mucChildren {
                        j $ctag -body $cval
                    }
                }
                if {$historyAttrs ne ""} {
                    j history {*}$historyAttrs
                }
                if {[dict get $Rooms($roomJid) mav asked]} {
                    j #as-is [::tacky::mucaffver::request \
                        [dict get $Rooms($roomJid) mav until]]
                }
            }
        }]
    }

    # Ask the room for our reserved nick (XEP-0045 §7.12), once a session.
    method AskReservedNick {roomJid} {
        if {[info exists ReservedAsked($roomJid)]} return
        set ReservedAsked($roomJid) 1
        if {[info exists ReservedNoNode([jid domain $roomJid])]} {
            set ReservedNick($roomJid) ""
            return
        }
        $client iq request -type get -to $roomJid \
            -command [mymethod OnReservedNickAnswer $roomJid $StreamSerial] \
            -payload [j query -ns http://jabber.org/protocol/disco#info \
                -node x-roomuser-item]
    }

    # The room's answer: the name of its identity, "" for none or an error.
    # One of an earlier stream is not this session's.
    method OnReservedNickAnswer {roomJid serial stanza} {
        if {$serial != $StreamSerial} return
        set nick ""
        if {[xsearch $stanza -get @type] eq "result"} {
            set nick [xsearch $stanza query -ns http://jabber.org/protocol/disco#info \
                identity -get @name]
            if {$nick ne "" && ![jid valid $roomJid/$nick]} { set nick "" }
        } elseif {[dict get [stanza_error $stanza] condition] in
                {item-not-found feature-not-implemented service-unavailable}} {
            set ReservedRefused($roomJid) 1
            $self ReservedNodeGone $roomJid
        }
        set ReservedNick($roomJid) $nick
    }

    # The room refused the x-roomuser-item node this session and is known
    # to exist (its disco#info answered): its service has no such node.
    # Called by both answers, whichever comes last.
    method ReservedNodeGone {roomJid} {
        if {![info exists ReservedRefused($roomJid)]} return
        if {![info exists Rooms($roomJid)]
                || ![dict get $Rooms($roomJid) info fetched]} return
        unset ReservedRefused($roomJid)
        set service [jid domain $roomJid]
        if {[info exists ReservedNoNode($service)]} return
        set ReservedNoNode($service) 1
        jlog debug "$service: its rooms have no reserved-nick node; not asked again"
    }

    # A join refused with its nick (conflict: someone else's, or not-acceptable:
    # a room that locks nicks down, §7.12) is tried once more under our
    # reserved nick there, when the room named one and it is another. 1 when
    # the join went again.
    method RetryUnderReservedNick {roomJid condition} {
        if {$condition ni {conflict not-acceptable}} { return 0 }
        set reserved [if {[info exists ReservedNick($roomJid)]} {string cat $ReservedNick($roomJid)}]
        if {$reserved eq "" || [dict getdef $Rooms($roomJid) reservedTried 0]
                || [dict get $Rooms($roomJid) nick] eq $reserved} { return 0 }
        if {[$self LeftWithMux $roomJid]} { return 1 }
        jlog inform "$roomJid: the join's nick was refused ($condition);\
            entering under our reserved nick"
        dict set Rooms($roomJid) reservedTried 1
        dict set Rooms($roomJid) nick $reserved
        $self SendJoinPresence $roomJid
        return 1
    }

    # Whether the room's archive has been read here: the store holds a row
    # of the room under the room's own id (a MAM result's, a stanza-id).
    # Such a room's join asks for no history unless the host asks for some
    # (XEP-0313 §6.2: a client reading the archive requests none): the
    # catch-up fetches what the absence missed from the room's archive by
    # id (message.tcl DoMucCatchup), and the history the room replays
    # otherwise -- 20 messages by default, the same ones at every join, up
    # to 50 KB each in a room whose messages carry an OMEMO header for 139
    # devices -- is what the archive page brings again. A room not read yet keeps the history: its first join's
    # page stores it, and a room whose messages no archive holds is told
    # only this way.
    # The history a join of a room read from its archive asks for
    # (ArchiveRead): none while the room says it still keeps the archive
    # (ArchivesNow), which the catch-up then reads; else the span since
    # its newest stored row, less RoomHistoryMarginS for the two clocks
    # (XEP-0045 §7.2.13, `seconds`: counted on the room's own clock from
    # now, so ours only measures the absence). A room whose owner turned
    # archiving off, or whose archive was never said to be there, would
    # keep nothing of an absence with no history asked.
    method ReadRoomHistory {roomJid} {
        if {[$self ArchivesNow $roomJid]} { return {maxstanzas 0} }
        set newest ""
        catch {set newest [$client message messagestore maxTimestamp $roomJid?join]}
        # (With nothing stored the room's default has all that was missed, and
        # what is lost stays to be asked for by the join after it.)
        if {![string is wide -strict $newest]} { return {} }
        # What the store failed to keep lies above this (message LostStart).
        set lost [$self LostSince $roomJid]
        if {$lost ne "" && $lost < $newest} { set newest $lost }
        set gone [expr {max(([tacky::clock microseconds] - $newest) / 1000000, 0)}]
        return [list seconds [expr {$gone + $RoomHistoryMarginS}]]
    }

    # Above when the room has lines the store failed to keep, us, or "".
    method LostSince {roomJid} {
        set lost ""
        catch {set lost [lindex [$client message LostStart $roomJid?join] 2]}
        if {[string is wide -strict $lost]} { return $lost }
        return ""
    }

    # Whether the room says it keeps an archive (urn:xmpp:mam:2): its
    # disco#info of this connection, else what it said last time it
    # answered (KeptFeatures). 0 for a room that never said: its rows
    # kept from before urn:xmpp:mam:2 was among the remembered features
    # cannot tell.
    # A room that says so is joined with no history even before its
    # archive was read here: Prosody stamps a join's history to the
    # second and its archive to the microsecond, so the two together would
    # file the same rows twice at two precisions
    # (integration/test_tier_keep.tcl on Prosody).
    method ArchivesNow {roomJid} {
        set info [$self InfoOf $roomJid]
        if {[dict get $info fetched]} { return [expr {"urn:xmpp:mam:2" in [dict get $info features]}] }
        expr {"urn:xmpp:mam:2" in [$self KeptFeatures $roomJid]}
    }

    method ArchiveRead {roomJid} {
        if {[catch {$client message messagestore newestArchived $roomJid?join} newest]} {
            return 0
        }
        expr {$newest ne ""}
    }

    # -history's {maxstanzas maxchars seconds since} as <history/>
    # attributes. The keys become XML attribute names, so only these four
    # are accepted, each with a value of its kind.
    method HistoryAttrs {history} {
        if {[catch {dict size $history}]} {
            error "muc join: -history is not an object"
        }
        set attrs {}
        dict for {k v} $history {
            switch -- $k {
                maxstanzas - maxchars - seconds {
                    if {![string is entier -strict $v] || $v < 0} {
                        error "muc join: history $k must be a count, not \"$v\""
                    }
                    lappend attrs -$k [expr {entier($v)}]
                }
                since {
                    if {![regexp {^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d+)?(Z|[+-]\d\d:\d\d)$} $v]} {
                        error "muc join: history since must be an XEP-0082 date and time, not \"$v\""
                    }
                    lappend attrs -since $v
                }
                default {
                    error "muc join: history has no field \"$k\""
                }
            }
        }
        return $attrs
    }

    # Whether a join to $roomJid is in flight: asked, and neither in nor
    # refused nor timed out yet (its JoinTimers entry, which a CAPTCHA's
    # HoldJoin keeps).
    method IsJoining {roomJid} {
        info exists JoinTimers([jid norm $roomJid])
    }

    method CancelJoinTimer {roomJid} {
        if {[info exists JoinTimers($roomJid)]} {
            tacky::clock after cancel $JoinTimers($roomJid)
            unset JoinTimers($roomJid)
        }
        unset -nocomplain JoinArmedAt($roomJid) JoinHeldTo($roomJid)
    }

    # (Re)arm a pending join's timer from now, for what the join's clock
    # gives (JoinClock): JoinTimeoutMs live, iq's -offline-timeout offline,
    # no timer held; longer where a CAPTCHA holds it longer (HoldJoin). A
    # JoinIfExists join whose presence still waits for the room's disco#info (Rooms await) has no
    # timer either: the clock covers the join once its presence is written
    # or queued (OnRoomInfo arms it then), and the disco#info is timed by
    # iq's own clock, whose timeout answer sends the presence.
    method ArmJoinTimer {roomJid} {
        if {[info exists JoinTimers($roomJid)]} { tacky::clock after cancel $JoinTimers($roomJid) }
        set JoinTimers($roomJid) ""
        unset -nocomplain JoinArmedAt($roomJid)
        if {$JoinClock eq "held"} return
        if {[info exists Rooms($roomJid)] && [dict getdef $Rooms($roomJid) await 0]} return
        set ms $JoinTimeoutMs
        if {$JoinClock eq "offline"
                && [catch {$client iq cget -offline-timeout} ms]} {
            set ms 120000
        }
        if {[info exists JoinHeldTo($roomJid)]} {
            set ms [expr {max($ms, $JoinHeldTo($roomJid) - [tacky::clock milliseconds])}]
        }
        set JoinArmedAt($roomJid) [list [$self Mono] $ms]
        set JoinTimers($roomJid) [tacky::clock after $ms [mymethod JoinTimedOut $roomJid]]
    }

    method Mono {} {
        if {[catch {{*}$MonoCmd} now]} { return [tacky::clock milliseconds] }
        return $now
    }

    # The join's clock moves (JoinClock), and every pending join is armed
    # again on the new one.
    method SetJoinClock {clock} {
        if {$clock eq $JoinClock} return
        set JoinClock $clock
        foreach roomJid [array names JoinTimers] {
            $self ArmJoinTimer $roomJid
        }
    }

    # conn <State>: the link went (offline clock) or the host suspended
    # the session (held). A stream up again is live at its <Ready> or
    # <Resumed>, not at `connected`, which comes just before them.
    method OnConnState {args} {
        if {[dict getdef $args -state ""] ni {"" connected}} { set LinkGap 1 }
        switch -- [dict getdef $args -state ""] {
            suspended { $self SetJoinClock held }
            waiting - offline - connecting - authenticating - binding {
                $self SetJoinClock offline
            }
        }
    }

    # A XEP-0158 CAPTCHA from a room we are joining holds the join until
    # the user answers (captcha.tcl): its timer is put off to $ms (the
    # challenge's own lifetime) rather than giving the join up at
    # JoinTimeoutMs while the user is still reading the image.
    method HoldJoin {roomJid ms} {
        if {![info exists JoinTimers($roomJid)]} return
        jlog debug "$roomJid: the join waits on a CAPTCHA"
        set JoinHeldTo($roomJid) [expr {[tacky::clock milliseconds] + $ms}]
        $self ArmJoinTimer $roomJid
    }

    # The challenge was answered or dropped: the join waits the usual
    # time for the room again.
    method ResumeJoin {roomJid} {
        unset -nocomplain JoinHeldTo($roomJid)
        if {![info exists JoinTimers($roomJid)]} return
        $self ArmJoinTimer $roomJid
    }

    # The room never answered the join: tell the caller and the listeners
    # (bookmarks shows "Room server unreachable"), and take the request
    # back, so a room that was only slow does not keep us as a ghost.
    method JoinTimedOut {roomJid} {
        # Due on the wall clock, not on the running one: the machine slept
        # (MonoCmd). What is left is waited out, the stream having had its
        # turn to hand over what came meanwhile.
        if {[info exists JoinArmedAt($roomJid)]} {
            lassign $JoinArmedAt($roomJid) at ms
            set ran [expr {[$self Mono] - $at}]
            if {$ran >= 0 && $ran < $ms - $JoinSleptSlackMs} {
                jlog debug "$roomJid: the join's wait is due on the wall clock\
                    after [expr {$ran / 1000}] s of running time (the machine\
                    slept); [expr {($ms - $ran) / 1000}] s left"
                set JoinTimers($roomJid) [tacky::clock after [expr {$ms - $ran}] [mymethod JoinTimedOut $roomJid]]
                return
            }
        }
        unset -nocomplain JoinTimers($roomJid) JoinArmedAt($roomJid) JoinHeldTo($roomJid)
        if {![info exists Rooms($roomJid)]
                || [dict get $Rooms($roomJid) joined]} return
        set nick [dict get $Rooms($roomJid) nick]
        # Left before the room answered: a room that never had us does not
        # echo the leave (XEP-0045: it ignores an unavailable from a
        # non-occupant), so the join's wait is what ends it, as the echo
        # would have (EndLeftJoin), never with the join asked again (since
        # 1.2.10).
        if {[dict get $Rooms($roomJid) leaving]} {
            jlog inform "$roomJid: left while joining, and no answer to either; done"
            $self EndLeftJoin $roomJid
            return
        }
        # Asked once more before giving up: a room may drop a
        # join outright -- ejabberd's temporary room, its last occupant just
        # gone, loses one queued for it (the rigs, test_muc_server_joins) --
        # and a join presence repeated is at worst a resynchronisation.
        if {![dict get $Rooms($roomJid) retried] && [dict exists $Rooms($roomJid) enter]} {
            if {[$self LeftWithMux $roomJid]} return
            jlog inform "$roomJid: no answer to the join ($JoinClock clock); asking again"
            dict set Rooms($roomJid) retried 1
            $self SendJoinPresence $roomJid
            $self ArmJoinTimer $roomJid
            return
        }
        jlog inform "$roomJid: no answer to the join ($JoinClock clock)"
        $client write [j presence -to $roomJid/$nick -type unavailable -id ml[incr JoinIdSeq]]
        # That leave takes back whichever of our joins the room has.
        dict set Rooms($roomJid) joinIds {}
        dict set Rooms($roomJid) stray ""
        set serial [dict get $Rooms($roomJid) serial]
        $self TellFailedJoin $roomJid
        # (joined again by a listener of that: its callers wait for that one)
        if {![info exists Rooms($roomJid)] || [dict get $Rooms($roomJid) serial] != $serial} return
        $self JoinResult $roomJid [dict create error remote-server-timeout]
        $self FailHeldPms $roomJid "The room did not answer"
        $self FailJoin $roomJid "The room did not answer"
        $self CleanupRoom $roomJid
        $self emit muc <Error> -jid $roomJid -error remote-server-timeout -stanza ""
        $self ForgetHidden $roomJid
    }

    # Answer a pending join's -onerror, once.
    method FailJoin {roomJid text} {
        $self CancelJoinTimer $roomJid
        $self AnswerJoin $roomJid 1 $text
        # The lines that waited in the room (LineGate) have none to go to.
        if {![info exists InfoWaiters($roomJid)]} return
        set asks $InfoWaiters($roomJid)
        unset InfoWaiters($roomJid)
        foreach ask $asks {
            if {[lindex $ask 2] ne ""} { {*}[lindex $ask 2] $text }
        }
    }

    # Answer every callback of a pending join, once: -onerror with $value
    # as the text, or (`failed` 0) -command with it as the result. The
    # callbacks are taken off the room before any is called, so one that
    # joins or leaves the room again from inside its answer cannot be
    # answered twice.
    method AnswerJoin {roomJid failed value} {
        if {![info exists JoinCallbacks($roomJid)]} return
        set pairs $JoinCallbacks($roomJid)
        unset JoinCallbacks($roomJid)
        foreach pair $pairs {
            lassign $pair cmd onerror
            if {$failed} {
                if {$onerror ne ""} { {*}$onerror $value }
            } elseif {$cmd ne ""} {
                {*}$cmd $value
            }
        }
    }

    method leave {args} {
        array set opts {-status ""}
        array set opts $args
        set opts(-jid) [jid norm $opts(-jid)]

        if {![info exists Rooms($opts(-jid))]} {
            # Out of it already, and not to go back by itself (bookmarks).
            catch {$client bookmarks NotWanted $opts(-jid)}
            return
        }
        set nick [dict get $Rooms($opts(-jid)) nick]
        # The room's unavailable echo is identical whether we left or were
        # put out, so record that we asked.
        dict set Rooms($opts(-jid)) leaving 1
        # Inside the library only: what waits on the join (a proof of work
        # captcha.tcl solves for it) stops now, not at the room's echo.
        $client bus publish muc:<Leaving> -jid $opts(-jid)

        # The room's echo carries this id (Prosody 13, ejabberd 26.09): one
        # come late does not end a join asked since (OnUnavailable).
        set lid ml[incr JoinIdSeq]
        if {$opts(-status) ne ""} {
            $client write [j presence -to $opts(-jid)/$nick -type unavailable -id $lid {
                j status -body $opts(-status)
            }]
        } else {
            $client write [j presence -to $opts(-jid)/$nick -type unavailable -id $lid]
        }
    }

    # A new nick carries what our presence there carries (show, status,
    # the extensions modules set).
    #
    # Only a room we are in is written to. A presence without
    # <x/> to a room that has not got us is no nick change: Prosody refuses
    # it item-not-found, which reads as the pending join's refusal; ejabberd
    # takes it for a join behind our back (groupchat 1.0, XEP-0045 7.2.20).
    # A room we are joining takes the nick once the join is through; one we
    # are not in is left alone (bookmarks joins it under its bookmark's).
    method nick {args} {
        array set opts $args
        set opts(-jid) [jid norm $opts(-jid)]
        if {![info exists Rooms($opts(-jid))]} {
            jlog debug "$opts(-jid): nick $opts(-nick) for a room we are not in; nothing sent"
            return
        }
        if {![dict get $Rooms($opts(-jid)) joined]} {
            dict set Rooms($opts(-jid)) wantNick $opts(-nick)
            dict set Rooms($opts(-jid)) owed 1
            return
        }
        if {$opts(-nick) ne [dict get $Rooms($opts(-jid)) nick]} {
            $self NickAsked $opts(-jid) $opts(-nick)
        }
        $client write [$self OwnStanza $opts(-jid) $opts(-nick)]
    }

    # Kept, so a module's extension (SetPresenceExtension) sent later
    # carries it too. With neither -show nor -status the room's own is
    # dropped: it follows our presence again.
    method status {args} {
        set custom [expr {[dict exists $args -show] || [dict exists $args -status]}]
        array set opts {-show "" -status ""}
        array set opts $args
        set opts(-jid) [jid norm $opts(-jid)]

        if {![info exists Rooms($opts(-jid))]} return
        dict set Rooms($opts(-jid)) show $opts(-show)
        dict set Rooms($opts(-jid)) status $opts(-status)
        dict set Rooms($opts(-jid)) custom $custom
        # A room still joining hears it once we are in (see `nick`).
        if {![dict get $Rooms($opts(-jid)) joined]} {
            dict set Rooms($opts(-jid)) owed 1
            return
        }
        $self SendOwn $opts(-jid)
    }

    # Our presence to a room we are in, as it stands. One whose nick change
    # the room has not answered yet waits for the answer (NickSettled):
    # sent to the old nick, the room would read it as a change back to it;
    # to the new one, as that change asked again.
    method SendOwn {roomJid} {
        if {[dict get $Rooms($roomJid) nickTo] ne ""} {
            dict set Rooms($roomJid) owed 1
            return
        }
        $client write [$self OwnStanza $roomJid]
    }

    # Our available presence to a room (the header), noted as what the
    # room has (Rooms sent).
    method OwnStanza {roomJid {nick ""}} {
        if {$nick eq ""} { set nick [dict get $Rooms($roomJid) nick] }
        set children [$self OwnChildren $roomJid]
        dict set Rooms($roomJid) sent $children
        return [j presence -to $roomJid/$nick {
            foreach child_ $children { j #as-is $child_ }
        }]
    }

    # The children of our presence to a room: our presence's (presence
    # RoomChildren), with the show and status `status` set for the room in
    # place of ours, then, unless $ext is 0, every module's extension
    # elements. Without the presence module (a test's client) only the
    # room's own show and status and the caps. With the installation
    # setting `room_presence_status` at 0 (unset is 1; since 1.3.0) a room
    # gets our show alone: no status text of ours and no XEP-0319 idle
    # time, a room's own `muc status` text still going to that room.
    method OwnChildren {roomJid {ext 1}} {
        set r $Rooms($roomJid)
        set custom [dict getdef $r custom 0]
        set over {}
        if {$custom} {
            set over [list -show [dict get $r show] -status [dict get $r status]]
        }
        if {[catch {$client presence RoomChildren {*}$over} out]} {
            set out {}
            if {[dict get $r show] ne ""} { lappend out [j show -body [dict get $r show]] }
            if {[dict get $r status] ne ""} { lappend out [j status -body [dict get $r status]] }
            if {![catch {$client caps cNode} c]} { lappend out $c }
            if {![catch {$client caps c2Node} c] && $c ne ""} { lappend out $c }
        }
        if {![$self RoomPresenceStatus]} {
            set out [lmap c $out {
                set tag [dict get $c tag]
                if {$tag eq "idle" || $tag eq "status" && !$custom} continue
                set c
            }]
        }
        if {$ext} {
            dict for {key nodes} [dict get $r ext] {
                foreach node $nodes { lappend out $node }
            }
        }
        return $out
    }

    # Whether rooms get our status text and idle time (OwnChildren): the
    # installation setting `room_presence_status`, unset or anything but 0
    # on.
    method RoomPresenceStatus {} {
        expr {[tacky_setting_get $client room_presence_status 1] ne "0"}
    }

    # Our presence changed (presence <Own>), our caps did (<DiscoChanged>
    # of the entity itself) or `room_presence_status` was set: every room
    # hears it once the turn is over. A change of our XEP-0319 idle time
    # alone waits OwnIdleMs: every room rebroadcasts our presence
    # to all its occupants, and a host marks us idle at each switch to the
    # background and active at the next touch, so an app switch back within
    # it sends the rooms nothing, and a run of them one presence a room.
    variable OwnDue ""
    variable OwnIdleDue ""
    typevariable OwnIdleMs 5000
    # 1 when a change came while the link was down: it goes at the resume.
    variable OwnOwed 0

    method OwnChanged {args} {
        if {$OwnDue eq ""} { set OwnDue [tacky::clock after idle [mymethod OwnToRooms]] }
    }

    # The setting `room_presence_status` was written (client.tcl's
    # SettingChanged): the rooms hear our presence as it now reads, at
    # once, the idle time it adds or drops too.
    method OnSetting {key value} {
        if {$key eq "room_presence_status"} { tacky::clock after idle [mymethod OwnToRooms 1] }
    }

    method OwnIdleFire {} {
        set OwnIdleDue ""
        $self OwnToRooms 1
    }

    # $children without the XEP-0319 <idle/>.
    proc WithoutIdle {children} {
        lmap c $children {
            if {[dict get $c tag] eq "idle"} continue
            set c
        }
    }

    method OwnCapsChanged {node} {
        if {$node eq ""} { $self OwnChanged }
    }

    # A room we are in that has not got our presence as it now stands gets
    # it (SendOwn: after a nick change's answer); a join still waiting for
    # the room's answer takes it once in (owed). Only on a live stream: a
    # presence written while the link is down could reach, on a fresh
    # stream's replay, a room we are no longer in (ejabberd takes it for a
    # join); it waits for the resume instead (OwnOwed), and a fresh stream's
    # joins carry it anyway.
    # A room whose presence differs from what it has in the idle time
    # alone waits for OwnIdleFire ($idleDue 1, or the next other change).
    method OwnToRooms {{idleDue 0}} {
        set OwnDue ""
        if {[array size Rooms] == 0} return
        if {[catch {$client conn state} state] || $state ne "connected"} {
            set OwnOwed 1
            return
        }
        set OwnOwed 0
        set held 0
        foreach roomJid [array names Rooms] {
            set r $Rooms($roomJid)
            if {[dict get $r leaving]} continue
            set now [$self OwnChildren $roomJid]
            set sent [dict getdef $r sent {}]
            if {$now eq $sent} continue
            if {!$idleDue && [dict get $r joined]
                    && [WithoutIdle $now] eq [WithoutIdle $sent]} {
                set held 1
                continue
            }
            if {![dict get $r joined]} {
                if {[dict get $r joinId] ne ""} { dict set Rooms($roomJid) owed 1 }
                continue
            }
            $self SendOwn $roomJid
        }
        if {$held && $OwnIdleDue eq ""} {
            set OwnIdleDue [tacky::clock after $OwnIdleMs [mymethod OwnIdleFire]]
        }
    }

    # A module's elements on our presence to $roomJid, under $key ({}
    # removes them), sent at once when we are in the room (and they
    # changed). A no-op for a room we are not tracking.
    # $send 0 changes what the next presence carries and sends nothing.
    method SetPresenceExtension {roomJid key nodes {send 1}} {
        set roomJid [jid norm $roomJid]
        if {![info exists Rooms($roomJid)]} return
        if {[llength $nodes]} {
            dict set Rooms($roomJid) ext $key $nodes
        } else {
            if {![dict exists $Rooms($roomJid) ext $key]} return
            dict unset Rooms($roomJid) ext $key
        }
        if {$send && [dict get $Rooms($roomJid) joined]} {
            $self SendOwn $roomJid
        }
    }

    # The real JID behind an occupant, "" when the room hides it or the
    # nick is unknown.
    method RealJid {roomJid nick} {
        set roomJid [jid norm $roomJid]
        if {![info exists Rooms($roomJid)]} { return "" }
        set occs [dict get $Rooms($roomJid) occupants]
        if {![dict exists $occs $nick]} { return "" }
        set real [dict get $occs $nick jid]
        return [if {$real ne "" && [jid valid $real]} {string cat $real}]
    }

    # Who a XEP-0513 mention of $nick names: {occupantId realBareJid},
    # each "" where the room does not vouch for its ids or shows no real
    # JID; {} when no one is here under that nick.
    method MentionIds {roomJid nick} {
        set roomJid [jid norm $roomJid]
        set occs [$self OccupantsOf $roomJid]
        if {$nick eq "" || ![dict exists $occs $nick]} { return {} }
        set occ [$self Shown $roomJid [dict get $occs $nick]]
        list [dict get $occ occupant_id] [$self OccupantRealJid $occ]
    }

    # The nick of the occupant here a XEP-0513 mention names: the one under
    # $occId where the room vouches for occupant ids, else the one whose
    # real JID is $real; "" when neither is here.
    method NickOfMention {roomJid occId real} {
        set roomJid [jid norm $roomJid]
        set occs [$self OccupantsOf $roomJid]
        if {$occId ne "" && [$self TrustsOccupantId $roomJid]} {
            dict for {nick occ} $occs {
                if {[dict get $occ occupant_id] eq $occId} { return $nick }
            }
            return ""
        }
        if {$real eq ""} { return "" }
        dict for {nick occ} $occs {
            if {[$self OccupantRealJid $occ] eq $real} { return $nick }
        }
        return ""
    }

    # =====================================================================
    # Rooms of tacky's own (JoinHidden, CreateRoom, FindService)
    # =====================================================================

    method JoinHidden {args} {
        array set opts {-command ""}
        array set opts $args
        set room [jid norm $opts(-jid)]
        set before [if {[info exists Rooms($room)]} {dict get $Rooms($room) serial}]
        set JoiningHidden 1
        try {
            $self join {*}[dict remove $args -command]
        } on error {err} {
            jlog warn $err
            if {$opts(-command) ne ""} {
                {*}$opts(-command) [dict create error conflict]
            }
            return
        } finally {
            set JoiningHidden 0
        }
        # (refused before it was made, it leaves the one that is out alone)
        if {[info exists Rooms($room)] && [dict get $Rooms($room) serial] ne $before
                && $opts(-command) ne ""} {
            set JoinResults($room) $opts(-command)
        } elseif {$opts(-command) ne ""} {
            {*}$opts(-command) [dict create error jid-malformed]
        }
    }

    method IsHidden {roomJid} {
        set roomJid [jid norm $roomJid]
        expr {[info exists Rooms($roomJid)] && [info exists Hidden($roomJid)]}
    }

    # The caller of a hidden join that ends with no word of the room's, to be
    # answered (EndJoinResult) once its last event is out.
    method TakeJoinResult {roomJid} {
        if {![info exists JoinResults($roomJid)]} { return "" }
        set cmd $JoinResults($roomJid)
        unset JoinResults($roomJid)
        return $cmd
    }

    # A room joined again meanwhile, by a listener of that event, is not to
    # be taken for ended.
    method EndJoinResult {roomJid cmd why} {
        if {$cmd eq ""} return
        if {[info exists Rooms($roomJid)]} { set why superseded }
        {*}$cmd [dict create error $why]
    }

    # Answer a JoinHidden caller once.
    method JoinResult {roomJid result} {
        if {![info exists JoinResults($roomJid)]} return
        set cmd $JoinResults($roomJid)
        unset JoinResults($roomJid)
        {*}$cmd $result
    }

    # Every event of a hidden room goes to the bus alone, as mucHidden:<Event>:
    # bookmarks, the stores and the host never hear of it. Hidden only
    # while we are in it, or reporting it gone (its state already dropped):
    # a room we are subscribed to is never a hidden room's leftover.
    method emit {module event args} {
        set room [if {[dict exists $args -jid]} {dict get $args -jid}]
        if {$room ne "" && [info exists Hidden($room)]
                && ([info exists Rooms($room)] || ![$self Subscribed $room])} {
            $client bus publish mucHidden:$event {*}$args
            return
        }
        $client emit $module $event {*}$args
        if {$room eq ""} return
        switch -- $event {
            <Presence> {
                if {[dict exists $args -nick] && [dict exists $args -occupant]} {
                    $self LeaveBack $room [dict get $args -nick] [dict get $args -occupant]
                }
            }
            <Joined> {
                $self SnapshotDrop $room 0
                $self PeopleFetchSoon $room
            }
            <AffiliationChanged> {
                catch {$self AbsentAffiliation $room [dict get $args -target] \
                    [dict get $args -affiliation]}
            }
        }
        if {$event in {<Presence> <Unavailable> <NickChanged>
                <Joined> <Left> <Destroyed> <AffiliationChanged>}
                && !$QuietPeople} {
            $self PeopleChanged $room
        }
    }

    method CreateRoom {args} {
        array set opts {-jid "" -nick "" -config {} -command "" -onerror ""}
        array set opts $args
        set room [jid norm $opts(-jid)]
        set done [list $opts(-command) $opts(-onerror)]
        $self JoinHidden -jid $room -nick $opts(-nick) -history {maxstanzas 0} \
            -command [mymethod OnCreateJoined $room $opts(-config) $done]
    }

    method OnCreateJoined {room config done result} {
        if {[dict exists $result error]} {
            $self CreateFailed $room $done "cannot enter: [dict get $result error]" 0
            return
        }
        if {![dict get $result created]} {
            $self CreateFailed $room $done "room already exists" 1
            return
        }
        $self get_config -jid $room \
            -command [mymethod OnCreateForm $room $config $done] \
            -onerror [mymethod OnCreateNoForm $room $done]
    }

    method OnCreateNoForm {room done msg} {
        $self CreateFailed $room $done "no configuration form: $msg" 1
    }

    method OnCreateForm {room config done form} {
        if {$form eq ""} {
            $self CreateFailed $room $done "no configuration form" 1
            return
        }
        # Fields the service does not offer are skipped, not errors.
        $client iq request -type set -to $room \
            -command [mymethod OnCreateConfigured $room $done] \
            -payload [j query -ns http://jabber.org/protocol/muc#owner {
                j #as-is [::tacky::forms::serialize [::tacky::forms::apply $form $config]]
            }]
    }

    method OnCreateConfigured {room done stanza} {
        if {[xsearch $stanza -get @type] eq "error"} {
            $self CreateFailed $room $done \
                "configuration refused: [dict get [stanza_error $stanza] condition]" 1
            return
        }
        $self FetchRoomInfo $room
        lassign $done command
        if {$command ne ""} { {*}$command $room }
    }

    # A room we could not set up is left, so it does not linger half made.
    method CreateFailed {room done reason inRoom} {
        jlog warn "muc: $room: $reason"
        if {$inRoom} { $self leave -jid $room }
        lassign $done command onerror
        if {$onerror ne ""} { {*}$onerror $reason }
    }

    # The server's items, each asked for its identity; the first that is a
    # text conference service and no gateway wins. Callers during the probe
    # wait for it.
    method FindService {args} {
        array set opts {-command ""}
        array set opts $args
        if {$ServiceFound} {
            {*}$opts(-command) $ServiceJid
            return
        }
        lappend ServiceWaiters $opts(-command)
        if {[llength $ServiceWaiters] > 1} return
        set ServiceProbeError 0
        $client iq request -type get -to [jid domain [$client cget -jid]] \
            -payload [j query -ns http://jabber.org/protocol/disco#items] \
            -command [mymethod OnServiceItems]
    }

    method OnServiceItems {stanza} {
        set items {}
        if {[xsearch $stanza -get @type] eq "error"} {
            set ServiceProbeError 1
        } elseif {[xsearch $stanza -get @type] eq "result"} {
            xsearch $stanza query item -script it {
                set ij [xsearch $it -get @jid]
                if {$ij ne "" && [jid valid $ij]} { lappend items $ij }
            }
        }
        $self ProbeService $items
    }

    method ProbeService {items} {
        if {![llength $items]} {
            $self ServiceResolved ""
            return
        }
        set items [lassign $items first]
        ::tacky::disco::ask $client $first [mymethod OnServiceInfo $first $items]
    }

    method OnServiceInfo {probed rest stanza} {
        set isMuc 0
        set isGateway 0
        if {[xsearch $stanza -get @type] eq "error"} {
            set ServiceProbeError 1
        }
        if {[xsearch $stanza -get @type] eq "result"} {
            xsearch $stanza query identity -script id {
                if {[xsearch $id -get @category] eq "conference"
                        && [xsearch $id -get @type] eq "text"} { set isMuc 1 }
                # A gateway that serves its network's groups as rooms
                # (tackygram's conference/text beside gateway/telegram)
                # is no place for our own rooms.
                if {[xsearch $id -get @category] eq "gateway"} { set isGateway 1 }
            }
        }
        if {$isMuc && !$isGateway} {
            $self ServiceResolved [jid norm $probed]
        } else {
            $self ProbeService $rest
        }
    }

    method ServiceResolved {jid} {
        set ServiceJid $jid
        set ServiceFound [expr {$jid ne "" || !$ServiceProbeError}]
        set waiters $ServiceWaiters
        set ServiceWaiters {}
        foreach cmd $waiters { {*}$cmd $jid }
    }

    # =====================================================================
    # Messaging
    # =====================================================================

    method say {args} {
        array set opts $args
        $client message send -chat $opts(-jid)?join -body $opts(-body)
    }

    # A private message to an occupant, as `message send` to its
    # room/nick chat: a row, the room's gate (PmGate), a refusal on the
    # row. A client without the message module writes the stanza as it
    # was.
    method pm {args} {
        array set opts $args
        if {[$client has message]} {
            $client message send -chat $opts(-jid) -body $opts(-body)
            return
        }
        $client write [j message -to $opts(-jid) -type chat {
            j body -body $opts(-body)
            j x -ns http://jabber.org/protocol/muc#user
        }]
    }

    # A room takes a private message from an occupant only: ejabberd
    # checks the room's allowpm against the role of the sending full JID
    # (mod_muc_room is_user_allowed_private_message), and a resource that
    # is not in the room -- only subscribed over MUC/Sub, or out of it
    # since a stream that was not resumed -- has role none and is refused
    # forbidden "You are not allowed to send private messages" however the
    # room is set, while another device of the account in the room sends
    # fine. So message.tcl asks here before a PM goes
    # (WriteOrFail), and is answered:
    #   go      in the room on this stream (a group call's hidden stay
    #           too), or no live stream (the session queues it, and a
    #           fresh stream holds it for the room: sm.tcl FreshReplay and
    #           HoldRoomPms, OnFreshStream)
    #   wait    a join is out, or one is started now -- the room
    #           bookmarked or subscribed to, joined under the bookmark's
    #           nick and password, else the subscription's, else under
    #           the nick of a stay of ours this process saw end
    #           (PastStay), never created (JoinIfExists) -- and $onOk is
    #           called once we are in, or $onFail with the join's
    #           refusal ("Disconnected" when the stream went first);
    #           or, for a JID we know nothing of, its disco#info is
    #           asked (PmProbe): a room (a conference identity) we are
    #           not in fails at once, before the wire, and anything else
    #           goes ($onOk: the server answers, and message.tcl matches
    #           its refusal to the row by our id)
    #   refuse  we are on our way out of the room
    #   hold    the room is out for now, bookmarks joins it again by itself
    #           (HeldForJoin): the caller keeps the message until we are in
    method PmGate {roomJid onOk onFail} {
        if {[catch {jid norm [jid bare $roomJid]} roomJid] || $roomJid eq ""} { return go }
        if {[catch {$client conn connected_since} since] || $since == 0} { return go }
        # Connected again, the rooms not settled yet (LinkGap): asked again
        # once they are.
        if {$LinkGap} {
            lappend GateLater [list $roomJid $onOk $onFail PmGate]
            return wait
        }
        # A join answers its -command with its result: $onOk takes none.
        set ok [list apply {{cmd args} { {*}$cmd }} $onOk]
        if {[info exists Rooms($roomJid)]} {
            set r $Rooms($roomJid)
            if {[dict get $r leaving]} { return refuse }
            if {[dict get $r joined] && [dict getdef $r stream -1] == $StreamSerial} {
                return go
            }
            if {![dict get $r joined]} {
                lappend JoinCallbacks($roomJid) [list $ok $onFail]
                return wait
            }
            # Marked joined from a stream gone (LeaveStale not run yet):
            # joined again under the same nick, as `join` takes such a stay.
            set nick [dict get $r nick]
            set password [lindex [dict getdef $r enter {}] 0]
        } else {
            set nick ""
            set password ""
            set bm ""
            catch {set bm [$client bookmarks Row $roomJid]}
            set sub [$self Subscribed $roomJid]
            if {$bm eq "" && !$sub} {
                if {![info exists PastStay($roomJid)]} {
                    return [$self PmProbe $roomJid $onOk $onFail]
                }
                lassign $PastStay($roomJid) nick password
            }
            if {[$self HeldForJoin $roomJid] ne ""} { return hold }
            if {$bm ne ""} {
                set nick [dict get $bm nick]
                set password [dict get $bm password]
            }
            if {$nick eq "" && $sub} { set nick [$self SubscribedNick $roomJid] }
            if {$nick eq "" && [catch {$client bookmarks default_nick} nick]} { set nick "" }
            if {$nick eq ""} { return go }
        }
        jlog inform "$roomJid: joined to send a private message (this client is not in the room)"
        set pw [expr {$password ne "" ? [list -password $password] : {}}]
        $self JoinIfExists -jid $roomJid -nick $nick {*}$pw \
            -command $ok -onerror $onFail
        return wait
    }

    # A groupchat line of ours (message PmHeld, since 1.3.0): a room takes
    # one only from an occupant, so a line goes once this client is in the
    # room, never while a join of the room is out -- before, a line typed
    # or retried then went at once and again from the fresh stream's hold
    # (interop #52's leftover). Answered:
    #   go      in the room on this stream and the room's disco#info in,
    #           or no live stream (the session queues it), or a room neither
    #           joined nor bookmarked here and never joined by this process, or
    #           one that takes a line from outside (TakesFromOutside: MUC/Sub,
    #           a MUX room we are a member of), unless $replay
    #   wait    a join is out, or one is made now -- under the nick of a
    #           stay marked joined from a stream gone, else the bookmark's (the
    #           account's default where it names none), else one's this
    #           process saw end (never created: JoinIfExists) -- and $onOk is called once
    #           we are in, $onFail with the join's refusal ("Disconnected"
    #           when the stream went first); or we are in, and what the
    #           room is is not known yet: a room never seen before
    #           (SeenBefore) whose disco#info, asked by the join, is still
    #           out, since it may be a MUX room that takes nothing in the
    #           clear (mux-0 6.4), or one whose configuration is on its
    #           way (SubmitOut) or has changed (ConfigChanged). iq's timeout bounds it, and an
    #           error or no answer lets the line go (since 1.5.0-rc1)
    #   refuse  we are on our way out of the room
    #   hold    as PmGate's
    #   absent  $replay (the old session's line, muc HeldSends) and no
    #           join of the room here: it is not written unjoined
    method LineGate {roomJid onOk onFail {replay 0}} {
        if {[catch {jid norm [jid bare $roomJid]} roomJid] || $roomJid eq ""} { return go }
        if {[catch {$client conn connected_since} since] || $since == 0} { return go }
        set ask [list $roomJid $onOk $onFail LineGate $replay]
        if {$LinkGap} {
            lappend GateLater $ask
            return wait
        }
        # Once we are in it is asked again: the room may be new to us.
        set ok [list apply {{self ask args} { $self GateAgain [list $ask] }} $self $ask]
        if {![info exists Rooms($roomJid)]} {
            # A MUX room or channel we are a member of takes our line from
            # outside, replay or not; so does a room we are subscribed to. A
            # channel with requirements has no XEP-0045 face to join at all
            # (mux-0 7.1): written as before.
            if {[$client has mux] && ([$client mux TakesFromOutside $roomJid]
                    || [$client mux NoMucFace $roomJid])} {
                # The line needs no join; we mean to be in all the same.
                if {[$self Meant $roomJid]} { $client bookmarks JoinSoon $roomJid }
                return go
            }
            if {[$self Subscribed $roomJid]} { return [expr {$replay ? "absent" : "go"}] }
            if {[$self HeldForJoin $roomJid] ne ""} { return hold }
            # A bookmarked room we are not in: joined under the bookmark's
            # nick first, as PmGate does, and one this process was in before.
            set nick ""
            set pw ""
            set bm ""
            catch {set bm [$client bookmarks Row $roomJid]}
            if {$bm ne ""} {
                set nick [dict get $bm nick]
                set pw [dict get $bm password]
                if {$nick eq "" && [catch {$client bookmarks default_nick} nick]} { set nick "" }
            } elseif {!$replay && [info exists PastStay($roomJid)]} {
                lassign $PastStay($roomJid) nick pw
            }
            if {$nick eq ""} {
                return [expr {$replay ? "absent" : "go"}]
            }
            jlog inform "$roomJid: joined to send a line (this client is not in the room)"
            set pw [expr {$pw ne "" ? [list -password $pw] : {}}]
            $self JoinIfExists -jid $roomJid -nick $nick {*}$pw \
                -command $ok -onerror $onFail
            return wait
        }
        set r $Rooms($roomJid)
        if {[dict get $r leaving]} { return refuse }
        if {[dict get $r joined] && [dict getdef $r stream -1] == $StreamSerial} {
            # Not where the user switched OMEMO off for the chat: their
            # word is before any rule, and the line goes at once.
            if {[$self Restating $roomJid]
                    && ([catch {$client omemo ExplicitChoice $roomJid} chosen] || $chosen ne "0")} {
                lappend InfoWaiters($roomJid) $ask
                return wait
            }
            return go
        }
        if {![dict get $r joined]} {
            lappend JoinCallbacks($roomJid) [list $ok $onFail]
            return wait
        }
        set pw [lindex [dict getdef $r enter {}] 0]
        set pw [expr {$pw ne "" ? [list -password $pw] : {}}]
        $self JoinIfExists -jid $roomJid -nick [dict get $r nick] {*}$pw \
            -command $ok -onerror $onFail
        return wait
    }

    # The stream that came back said whether it resumed (OnResumed) or is
    # fresh (OnFreshStream): the gates asked in the gap are asked again at
    # idle, with StreamSerial telling the stays of this stream from those
    # of the one gone -- a room still marked joined by a stream gone is
    # joined again first, as for a send the host makes just after the
    # <Ready>.
    method GapClosed {} {
        set LinkGap 0
        if {![llength $GateLater] || $GateLaterTimer ne ""} return
        set GateLaterTimer [tacky::clock after idle [mymethod FlushGateLater]]
    }

    method FlushGateLater {} {
        set GateLaterTimer ""
        set asks $GateLater
        set GateLater {}
        $self GateAgain $asks
    }

    # Asks that waited, each through its gate again.
    method GateAgain {asks} {
        foreach ask $asks {
            lassign $ask roomJid onOk onFail gate
            if {$gate eq ""} { set gate PmGate }
            switch -- [$self $gate $roomJid $onOk $onFail {*}[lrange $ask 4 end]] {
                go { {*}$onOk }
                refuse { if {$onFail ne ""} { {*}$onFail "You left this room" } }
                absent { if {$onFail ne ""} { {*}$onFail "You are not in this room" } }
                hold { if {$onFail ne ""} { {*}$onFail "" } }
            }
        }
    }

    # The stream ended in the gap: its asks end as a join's do
    # ("Disconnected": the row stays pending for the next stream).
    method FailGateLater {} {
        tacky::clock after cancel $GateLaterTimer
        set GateLaterTimer ""
        set asks $GateLater
        set GateLater {}
        foreach ask $asks {
            if {[lindex $ask 2] ne ""} { catch {{*}[lindex $ask 2] "Disconnected"} }
        }
    }

    # PmGate's answer for a JID no room of ours names: its disco#info
    # (shared for the session, disco ask) says whether it is a room. One
    # is not ours to write to from outside: $onFail with "You are not in
    # this room" -- the room would refuse it (ejabberd not-acceptable "Only
    # occupants are allowed to send messages to the conference", forbidden
    # under allowpm; Prosody not-acceptable "You are not currently
    # connected to this chat"), and Prosody's refusal names no room
    # (no muc#user <x/>). Anything else -- not a room, no answer -- $onOk.
    method PmProbe {roomJid onOk onFail} {
        ::tacky::disco::ask $client $roomJid [mymethod PmProbed $roomJid $onOk $onFail]
        return wait
    }

    method PmProbed {roomJid onOk onFail stanza} {
        set room 0
        if {[xsearch $stanza -get @type] eq "result"} {
            xsearch $stanza query identity -script id {
                if {[xsearch $id -get @category] eq "conference"} { set room 1 }
            }
        }
        if {$room && ![info exists Rooms($roomJid)]} {
            jlog inform "$roomJid: a private message not sent (this client is not in the room)"
            {*}$onFail "You are not in this room"
            return
        }
        {*}$onOk
    }

    # Whether this client is in $roomJid on the stream it has now (a room
    # marked joined from a stream gone is not): message.tcl's reading of a
    # private message's bounce (message.tcl OnMessage).
    method InRoomNow {roomJid} {
        if {[catch {jid norm [jid bare $roomJid]} roomJid]} { return 0 }
        expr {[info exists Rooms($roomJid)] && [dict get $Rooms($roomJid) joined]
            && ![dict get $Rooms($roomJid) leaving]
            && [dict getdef $Rooms($roomJid) stream -1] == $StreamSerial}
    }

    method subject {args} {
        array set opts $args
        $client write [j message -to $opts(-jid) -type groupchat {
            j subject -body $opts(-body)
        }]
    }

    # =====================================================================
    # Invitations
    # =====================================================================

    # -continue and -thread as direct_invite's (XEP-0045 7.9): its own
    # when it goes through the room, not the wire's.
    method invite {args} {
        array set opts {-reason "" -continue 0 -thread ""}
        array set opts $args

        set now [tacky::clock milliseconds]
        foreach {k v} [array get SentInvites] {
            if {$now - [lindex $v 2] > 600000} { unset SentInvites($k) }
        }
        set id inv[incr InviteSeq]-[tacky::clock microseconds]
        set room [if {[jid valid $opts(-jid)]} {jid norm [jid bare $opts(-jid)]} else {string cat $opts(-jid)}]
        set SentInvites($id) [list $room $opts(-to) $now]
        $client write [j message -to $opts(-jid) -id $id {
            j x -ns http://jabber.org/protocol/muc#user {
                j invite -to $opts(-to) {
                    if {$opts(-reason) ne ""} {
                        j reason -body $opts(-reason)
                    }
                    if {$opts(-continue)} {
                        j continue {*}[if {$opts(-thread) ne ""} {list -thread $opts(-thread)}]
                    }
                }
            }
        }]
    }

    # XEP-0249: invite $to straight to the room, not through it. The room
    # never hears of it, so it grants nothing (a members-only room needs
    # the owner's affiliation or a mediated invite for that); `continue`
    # says the room carries on the 1:1 conversation of `thread`.
    method direct_invite {args} {
        array set opts {-reason "" -password "" -continue 0 -thread ""}
        array set opts $args
        set room [jid norm $opts(-jid)]
        if {![jid valid $room] || [jid username $room] eq ""
                || [jid resource $room] ne "" || [jid query $room] ne ""} {
            error "muc direct_invite: \"$opts(-jid)\" is not a room's bare JID"
        }
        if {![jid valid $opts(-to)] || [jid query $opts(-to)] ne ""} {
            error "muc direct_invite: \"$opts(-to)\" is not a JID"
        }
        if {![string is boolean -strict $opts(-continue)]} {
            error "muc direct_invite: -continue is true or false, not \"$opts(-continue)\""
        }
        # A MUX room or channel (mux-0 §5.3): how depends on what a
        # stranger sees of it (DirectInviteMux). An address of a MUX
        # service not known yet says what it is first: x.y may be a channel
        # of x or a room of that name (mux-0 §3).
        if {$opts(-password) eq "" && [$client has mux]} {
            set opts(-jid) $room
            if {[$self MuxRoomOf $room] ne ""} {
                $self DirectInviteLearnt $room [array get opts] ""
                return
            }
            if {![catch {$client mux OnMuxDomain $room} mux] && $mux} {
                $client iq request -type get -to $room \
                    -payload [j query -ns http://jabber.org/protocol/disco#info] \
                    -command [mymethod DirectInviteLearnt $room [array get opts]]
                return
            }
        }
        $self DirectInviteSend {*}[array get opts]
    }

    method DirectInviteLearnt {room invite stanza} {
        if {$stanza ne ""} { catch {$client mux LearnInfo $room $stanza} }
        set r [$self MuxRoomOf $room]
        if {$r eq ""} {
            $self DirectInviteSend {*}$invite
        } else {
            $self DirectInviteAsk $r $r $invite
        }
    }

    method DirectInviteAsk {jid r invite} {
        $client iq request -type get -to $jid \
            -payload [j query -ns http://jabber.org/protocol/disco#info] \
            -command [mymethod DirectInviteMux $jid $r $invite]
    }

    # An invitation without a password to a MUX room R or a channel of it,
    # once JID (R, then the channel) has said what it is. A room neither
    # public nor open hides itself from strangers: a client that asks its
    # disco#info before it joins (Gajim) reads item-not-found and drops a
    # direct invitation, token and all. So that one goes through the room
    # (XEP-0045 7.8.2), which makes the invitee a member before it relays
    # it, or, from a member who may not invite, files a request the
    # invitee's join confirms; a refusal is <InviteFailed>. Everything else
    # stays direct, with a token: a room strangers see, one that said
    # nothing, and a channel of its own privacy, which membership of the
    # room does not open and the token does.
    method DirectInviteMux {jid r invite stanza} {
        set room [dict get $invite -jid]
        set info [::tacky::mux::room_info $jid $stanza]
        if {$info eq ""} {
            set direct 1
        } elseif {$jid eq $r} {
            set direct [expr {[dict get $info public] || [dict get $info join_model] in {"" open}}]
        } else {
            set direct [expr {[dict getdef $info channel privacy ""] ne "inherit"}]
        }
        if {$direct} {
            $self DirectInviteToken $r $invite
        } elseif {$jid ne $room} {
            $self DirectInviteAsk $room $r $invite
        } else {
            $self invite {*}$invite
            # The room's copy goes to the invitee alone: ours is kept in
            # our chat with them, as a direct one's is.
            $client message StoreOwnInvite [jid norm [jid bare [dict get $invite -to]]] \
                [$self DirectInviteStanza [new_wire_id] $invite]
        }
    }

    # The direct invitation with a single-use token of the room made for
    # it, scoped to the channel when it is one; the invitee's accept_invite
    # redeems it by the room's native join and then joins the channel.
    method DirectInviteToken {r invite} {
        set room [dict get $invite -jid]
        set inv [list -room $r -uses 1]
        if {$r ne $room} { lappend inv -channel $room }
        $client mux invite {*}$inv \
            -command [list apply {{self again invite} {
                dict set again -password [dict get $invite token]
                $self DirectInviteSend {*}$again
            }} $self $invite] \
            -onerror [list apply {{self again room text} {
                # No token ours to make (a member a room does not let
                # invite): the invitation as it is, the room's to admit.
                jlog warn "muc direct_invite: no invite token for $room ($text); invited without one"
                $self DirectInviteSend {*}$again
            }} $self $invite $room]
    }

    # direct_invite's stanza, its password (a MUX token) already settled.
    method DirectInviteSend {args} {
        array set opts $args
        set room [jid norm $opts(-jid)]
        # An id and an origin-id: the copy our archive and our other
        # devices' carbons keep is then known as ours (message.tcl
        # ExtractEnvelopeIds), never an invitation to us.
        set id [new_wire_id]
        # Kept as `invite`'s are: a bounce of it is told as <InviteFailed>.
        set now [tacky::clock milliseconds]
        foreach {k v} [array get SentInvites] {
            if {$now - [lindex $v 2] > 600000} { unset SentInvites($k) }
        }
        set SentInvites($id) [list $room $opts(-to) $now direct]
        set stanza [$self DirectInviteStanza $id $args]
        # To a contact whose chat is set to OpenPGP it goes sealed with its
        # words and password, or not at all (<InviteFailed>).
        if {[$client has message] && [$client message OpenpgpChosen $opts(-to)]} {
            set withheld [mymethod InviteWithheld $id]
            if {![$client has groupcall]} {
                {*}$withheld "the chat is set to OpenPGP, and the invitation would go in the clear"
                return
            }
            set origin [lindex [dict get $stanza children] 0]
            $client groupcall Post $opts(-to) [lrange [dict get $stanza children] 1 end] chat \
                [dict create id $id clear 0 ring 1 outer [list $origin] store 0 withheld $withheld]
            return
        }
        $client write $stanza
    }

    # A direct invitation that could not be sealed: not sent.
    method InviteWithheld {id why} {
        if {![info exists SentInvites($id)]} return
        lassign $SentInvites($id) room to
        unset SentInvites($id)
        $self emit muc <InviteFailed> -jid $room -to $to -error not-acceptable -text $why
    }

    method DirectInviteStanza {id invite} {
        array set opts {-reason "" -password "" -continue 0 -thread ""}
        array set opts $invite
        set room [jid norm $opts(-jid)]
        set attrs [list -jid $room]
        if {$opts(-password) ne ""} { lappend attrs -password $opts(-password) }
        if {$opts(-reason) ne ""} { lappend attrs -reason $opts(-reason) }
        if {$opts(-continue)} { lappend attrs -continue true }
        if {$opts(-thread) ne ""} { lappend attrs -thread $opts(-thread) }
        # With a body for a client that knows no XEP-0249 (and
        # so an archive and an offline store keep it; Conversations and
        # Gajim send none), worded as a server words the invitation it
        # relays, never with the password, and marked an XEP-0428 fallback
        # for the <x/> so a client that reads the invitation shows that
        # instead (ours files its own words: message.tcl InviteBody).
        set body "[jid norm [jid bare [$client cget -jid]]] invites you to the room $room"
        if {$opts(-reason) ne ""} { append body " ($opts(-reason))" }
        return [j message -to $opts(-to) -id $id {
            j origin-id -ns urn:xmpp:sid:0 -id $id
            j x -ns jabber:x:conference {*}$attrs
            j body -body $body
            j fallback -ns urn:xmpp:fallback:0 -for jabber:x:conference
        }]
    }

    method decline {args} {
        array set opts {-reason ""}
        array set opts $args

        $client write [j message -to $opts(-jid) {
            j x -ns http://jabber.org/protocol/muc#user {
                j decline -to $opts(-to) {
                    if {$opts(-reason) ne ""} {
                        j reason -body $opts(-reason)
                    }
                }
            }
        }]
    }

    # Accept and decline name the invite message itself (content type
    # `invite`, message.tcl "Invites"), by its chat and timestamp, so a host
    # acts on the card it shows and never handles the room's password. Both
    # do nothing for a row that is no group chat invite; the invite's state
    # follows as message <Edited>.

    # Join: the room bookmarked with autojoin and the password the invite
    # carried, which bookmarks joins. Accepting one declined earlier takes
    # the "no" back. The bookmark's <Changed> re-sends every invite to the
    # room, this one included.
    tackymethod accept_invite {args} {
        set args [$client message RowArgs $args]
        array set opts {-chat "" -timestamp ""}
        array set opts $args
        set store [list $client message messagestore]
        set row [{*}$store inviteAt $opts(-chat) $opts(-timestamp)]
        if {$row eq "" || [dict getdef [dict get $row invite] kind ""] ne "room"} return
        set invite [dict get $row invite]
        if {[dict get $row state] eq "declined"} {
            {*}$store setInviteState $opts(-chat) $opts(-timestamp) ""
        }
        set room [jid norm [jid bare [dict get $invite room]]]
        set password [dict getdef $invite password ""]
        if {![$self is_joined -jid $room]} {
            set before ""
            catch {set before [$client bookmarks Row $room]}
            set AcceptedInvites($room) $before
        }
        if {$password eq ""} {
            # A MUX room or channel (known, or an address that may be a
            # channel's: room.chan@service) is no XEP-0045 room to bookmark blindly: a private
            # room's channel answers a non-member "No such room", and the
            # bookmark would be dropped again at once. Its room's native join
            # first; then the channel. One a room relayed is asked too: a
            # MUX room made us a member with it, and its native join is
            # what subscribes us.
            if {[$client has mux] && ([string match {*\?join} $opts(-chat)] || [$self MuxShaped $room]
                    || (![catch {$client mux ChannelOf $room} ch] && $ch ne ""))} {
                $client iq request -type get -to $room \
                    -payload [j query -ns http://jabber.org/protocol/disco#info] \
                    -command [mymethod AcceptInviteAs $room [dict get $invite room] ""]
                return
            }
            $client bookmarks item -jid [dict get $invite room] -autojoin 1
            return
        }
        # A password may be a MUX room's single-use invite token (the MUX
        # design §5.3): such a room (its disco#info asked first, unless it
        # is known as one) redeems it by mux's native join and is
        # bookmarked without it; any other keeps it as the room password.
        if {![catch {$client mux IsMuxRoom $room} isMux] && $isMux} {
            $self AcceptInviteAs $room [dict get $invite room] $password ""
            return
        }
        $client iq request -type get -to $room \
            -payload [j query -ns http://jabber.org/protocol/disco#info] \
            -command [mymethod AcceptInviteAs $room [dict get $invite room] $password]
        return
    }

    # accept_invite's bookmark once the room is known ($stanza its
    # disco#info answer, "" when known already): a MUX room's token
    # redeemed by the native join, the bookmark then without a password;
    # else the bookmark with it. A refused native join writes no bookmark,
    # so the invite reads pending still (the refusal logged).
    method AcceptInviteAs {room jid password stanza} {
        if {$stanza ne ""} { catch {$client mux LearnInfo $room $stanza} }
        # A MUX channel hides itself from whoever is not in its room yet
        # (its disco#info answers item-not-found), so an invitation to a
        # channel (the channel's JID and a token scoped to it) cannot be
        # told from one to a room by its info: joined as a room, it was
        # refused "No such room" and nothing ever reached the channel's
        # group. A channel's JID is mostly room.chan@service, but a room's
        # may have that form too (mux-0 §3), so the form only says whom to
        # ask: the token is shown to the room it would be a channel of
        # (preview, which answers strangers), then to the address itself.
        # The one that knows it is joined natively; where neither does, and
        # with no token to show, the address is joined as the XEP-0045 room
        # it reads as. Only on a service known as a MUX one, or that says so
        # now: a password is shown to no address but the invitation's own
        # where x.y and x may be strangers to each other.
        if {$password ne "" && $stanza ne "" && [xsearch $stanza -get @type] eq "error"
                && [$client has mux]
                && [regexp {^([^.@/]+)\.[^@/]+@([^@/]+)$} $room -> rlocal domain]} {
            if {![$client mux OnMuxDomain $room]} {
                $client iq request -type get -to $domain \
                    -payload [j query -ns http://jabber.org/protocol/disco#info] \
                    -command [mymethod AcceptInviteOn $domain $room $jid $password $stanza]
                return
            }
            set r [jid norm $rlocal@$domain]
            jlog inform "muc: the invite to $room: its info was refused ([dict get [stanza_error $stanza] condition]); asking whether its token is the MUX room $r's or its own"
            $client mux preview -room $r -token $password \
                -command [mymethod AcceptChannelInvite $room $jid $password $r] \
                -onerror [mymethod AcceptDottedRoom $room $jid $password]
            return
        }
        # An invitation to a MUX channel with requirements (no XEP-0045
        # face): the room's native join with the token and the channel
        # subscribed; the channel itself is joined only when this client
        # has what it requires (AcceptedChannelListed).
        if {![catch {$client mux NoMucFace $room} nf] && $nf} {
            set r [$client mux RoomOf $room]
            $self AcceptChannelInvite $room $jid $password $r ""
            return
        }
        # A plain channel of a MUX room known as one: the room's native
        # join with the token first, then the channel as a room.
        if {[$client has mux] && ![catch {$client mux ChannelOf $room} ch] && $ch ne ""
                && [dict get $ch room] ne $room} {
            $self AcceptChannelInvite $room $jid $password [dict get $ch room] ""
            return
        }
        if {![catch {$client mux IsMuxRoom $room} isMux] && $isMux} {
            $self AcceptMuxRoom $room $jid $password
            return
        }
        $client bookmarks item -jid $jid -autojoin 1 -password $password
    }

    # What DOMAIN, the service of an invitation's room that hides itself
    # (STANZA its refusal), says it is: a MUX one, whose rooms the token is
    # asked of, or any other, whose room is joined with the password.
    method AcceptInviteOn {domain room jid password stanza answer} {
        catch {$client mux ServiceOf $domain $answer}
        if {![catch {$client mux OnMuxDomain $room} mux] && $mux} {
            $self AcceptInviteAs $room $jid $password $stanza
            return
        }
        $client bookmarks item -jid $jid -autojoin 1 -password $password
    }

    method AcceptMuxRoom {room jid password} {
        $client mux join -room $room -token $password \
            -subscriptions [if {$password eq ""} {list $room all}] \
            -command [list apply {{client jid r} {
                if {[$client mux HoldsLeft $jid]} return
                $client bookmarks item -jid $jid -autojoin 1 -password ""
            }} $client $jid] \
            -onerror [mymethod AcceptInviteRefused $room]
    }

    # The invitation's token is not one of the room the address x.y would
    # be a channel of: a room x.y that hides itself knows it, else the
    # address is no MUX one's and the password a room's.
    method AcceptDottedRoom {room jid password text} {
        jlog inform "muc: the invite to $room is no MUX channel's ($text); asking the room itself"
        $client mux preview -room $room -token $password \
            -command [list apply {{self room jid password preview} {
                $self AcceptMuxRoom $room $jid $password
            }} $self $room $jid $password] \
            -onerror [list apply {{client jid password room text} {
                jlog inform "muc: $room is no MUX room either ($text): joined as a room"
                $client bookmarks item -jid $jid -autojoin 1 -password $password
            }} $client $jid $password $room]
    }

    # A MUX channel's invitation the service recognised (its preview
    # answered): the room R joined natively with the token and the channel
    # subscribed, then the channel joined as its room's list says it is.
    method AcceptChannelInvite {c jid password r preview} {
        jlog inform "muc: the invite to $c is to a channel of the MUX room $r: joining the room"
        # Without a token we may be a member already, made one by the
        # room's own invitation and subscribed to nothing: the lobby is
        # asked for as a join with a token gives it.
        set subs [list $c all]
        if {$password eq ""} { set subs [list $r all {*}$subs] }
        $client mux join -room $r -token $password -subscriptions $subs \
            -command [mymethod AcceptedRoomOf $c $r] \
            -onerror [mymethod AcceptInviteRefused $c]
    }

    # The room R of channel C joined natively for an invitation to C: the
    # room bookmarked, then C as its room's list says it is: one with
    # requirements (an MLS or Megolm channel of a 1.3 beta) not at all, any
    # other as a room (its bookmark with autojoin).
    method AcceptedRoomOf {c r joined} {
        # (left again meanwhile: nothing joins behind the <leave/>)
        if {[$client mux LeaveOut $r]} return
        catch {$client bookmarks item -jid $r -autojoin 1 -password ""}
        if {[catch {$client mux channels -room $r \
                -command [mymethod AcceptedChannelListed $c] \
                -onerror [list apply {{self c args} { $self AcceptedChannelListed $c {} }} $self $c]} err]} {
            $self AcceptedChannelListed $c {}
        }
    }

    method AcceptedChannelListed {c items} {
        # A channel with no XEP-0045 face: nothing here can join it.
        if {![catch {$client mux NoMucFace $c} nf] && $nf} {
            jlog inform "muc: the invite to $c: a channel with requirements this client lacks; not joined"
            return
        }
        if {[$client mux HoldsLeft $c]} return
        catch {$client bookmarks item -jid $c -autojoin 1 -password ""}
    }

    # The MUX room JID belongs to (itself for a room) by what mux learnt,
    # "" for none known: never by the form of the address.
    method MuxRoomOf {jid} {
        if {![catch {$client mux ChannelOf $jid} ch] && $ch ne ""} { return [dict get $ch room] }
        return ""
    }

    # An address that may be a MUX channel's, or a room's with a dot in it
    # (mux-0 §3): it is asked which.
    method MuxShaped {jid} {
        regexp {^[^.@/]+\.[^@/]+@[^@/]+$} $jid
    }

    method AcceptInviteRefused {room text} {
        jlog warn "muc: the invite to $room was not accepted: $text"
        if {[info exists AcceptedInvites($room)]} { unset AcceptedInvites($room) }
    }

    # The join an accepted invite started was refused for good (not a
    # passing condition): its bookmark goes back to what it was, none for
    # a room it made, so the room is not joined again at every connect
    # and the invite reads pending again.
    method UndoAcceptedInvite {roomJid stanza} {
        if {![info exists AcceptedInvites($roomJid)]} return
        set err [stanza_error $stanza]
        if {[xsearch $stanza error -get @type] eq "wait" || [dict get $err condition] in
                {remote-server-timeout remote-server-not-found resource-constraint}} return
        set before $AcceptedInvites($roomJid)
        unset AcceptedInvites($roomJid)
        if {$before eq ""} {
            catch {$client bookmarks remove -jid $roomJid -leave 0}
        } else {
            catch {$client bookmarks item -jid $roomJid -autojoin [dict get $before autojoin] \
                -password [dict get $before password]}
        }
    }

    # Say no. A relayed invite tells its inviter so through the room; a
    # direct one has no decline in XEP-0249 and is only marked. The row
    # stays as a record -- unless that leaves a room's chat holding nothing
    # but invites turned down, a room never joined: that chat goes, and
    # with it the room's place in the chat list.
    tackymethod decline_invite {args} {
        set args [$client message RowArgs $args]
        array set opts {-chat "" -timestamp "" -reason ""}
        array set opts $args
        set chatJid $opts(-chat)
        set ts $opts(-timestamp)
        set store [list $client message messagestore]
        set row [{*}$store inviteAt $chatJid $ts]
        if {$row eq "" || [dict getdef [dict get $row invite] kind ""] ne "room"} return
        set invite [dict get $row invite]
        set relayed [string match {*\?join} $chatJid]
        # The inviter as the room named it (ParseInvite's decline_to: an
        # occupant JID kept whole); an older row has only the
        # bare `inviter`, which for an occupant was the room's own JID and
        # names nobody to tell.
        set to [dict getdef $invite decline_to [dict getdef $invite inviter ""]]
        if {$relayed && $to ne "" && $to ne [dict get $invite room]} {
            $self decline -jid [dict get $invite room] -to $to -reason $opts(-reason)
        }
        {*}$store setInviteState $chatJid $ts declined
        if {$relayed && [{*}$store onlyDeclinedInvites $chatJid]} {
            {*}$store clearChat $chatJid
            $client chats Forget $chatJid
        } else {
            $client message EmitMessagePatch $chatJid $ts
        }
        $client chatlist EmitEntry $chatJid
        return
    }

    # =====================================================================
    # Voice
    # =====================================================================

    method request_voice {args} {
        set jid [dict get $args -jid]
        $client write [j message -to $jid {
            j x -ns jabber:x:data -type submit {
                j field -var FORM_TYPE {
                    j value -body http://jabber.org/protocol/muc#request
                }
                j field -var muc#role -type list-single -label {Requested role} {
                    j value -body participant
                }
            }
        }]
    }

    # A moderator's answer to a <VoiceRequest> (XEP-0045 8.6): the request
    # form back to the room, with muc#request_allow saying whether the
    # requester gets voice. The room grants it, and the requester's
    # presence then shows the new role; a denial changes nothing.
    method answer_voice_request {args} {
        array set opts {-requester ""}
        array set opts $args
        if {![string is boolean -strict $opts(-allow)]} {
            error "muc answer_voice_request: -allow is true or false, not \"$opts(-allow)\""
        }
        if {$opts(-nick) eq ""} {
            error "muc answer_voice_request: the requester's -nick is needed"
        }
        set allow [expr {$opts(-allow) ? "true" : "false"}]
        $client write [j message -to [jid norm $opts(-jid)] {
            j x -ns jabber:x:data -type submit {
                j field -var FORM_TYPE {
                    j value -body http://jabber.org/protocol/muc#request
                }
                j field -var muc#role {
                    j value -body participant
                }
                if {$opts(-requester) ne ""} {
                    j field -var muc#jid {
                        j value -body $opts(-requester)
                    }
                }
                j field -var muc#roomnick {
                    j value -body $opts(-nick)
                }
                j field -var muc#request_allow {
                    j value -body $allow
                }
            }
        }]
    }

    # =====================================================================
    # Role management (by nick, muc#admin)
    # =====================================================================

    method kick {args} {
        dict set args -onerror [tacky_onerror $client muc kick \
            [dict getdef $args -command ""] [dict getdef $args -onerror ""]]
        $self role {*}[dict set args -role none]
    }

    method role {args} {
        array set opts {-reason "" -command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client muc role $opts(-command) $opts(-onerror)]

        set itemAttrs [list -nick $opts(-nick) -role $opts(-role)]

        $client iq request -type set -to $opts(-jid) \
            -command [mymethod OnActionResult $opts(-command) $opts(-onerror)] \
            -payload [j query -ns http://jabber.org/protocol/muc#admin {
                j item {*}$itemAttrs {
                    if {$opts(-reason) ne ""} {
                        j reason -body $opts(-reason)
                    }
                }
            }]
    }

    # =====================================================================
    # Affiliation management (by bare JID, muc#admin)
    # =====================================================================

    method affiliation {args} {
        array set opts {-reason "" -nick "" -command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client muc affiliation $opts(-command) $opts(-onerror)]

        # By the bare JID (XEP-0045 9.1, 9.3): a host may hand us the full
        # real JID an occupant's presence shows, which Prosody refuses
        # (jid-malformed) and so a ban would silently not happen.
        set opts(-target) [jid norm [jid bare $opts(-target)]]
        set itemAttrs [list -jid $opts(-target) -affiliation $opts(-affiliation)]
        if {$opts(-nick) ne ""} {
            lappend itemAttrs -nick $opts(-nick)
        }

        $client iq request -type set -to $opts(-jid) \
            -command [mymethod OnAffiliationSet [jid norm $opts(-jid)] $opts(-target) \
                $opts(-affiliation) $opts(-command) $opts(-onerror)] \
            -payload [j query -ns http://jabber.org/protocol/muc#admin {
                j item {*}$itemAttrs {
                    if {$opts(-reason) ne ""} {
                        j reason -body $opts(-reason)
                    }
                }
            }]
    }

    # =====================================================================
    # List queries
    # =====================================================================

    method get_list {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client muc get_list $opts(-command) $opts(-onerror)]

        lassign [$self ListQuerySpec $opts(-what)] attr val

        $client iq request -type get -to $opts(-jid) \
            -command [mymethod OnListResult $opts(-command) $opts(-onerror)] \
            -payload [j query -ns http://jabber.org/protocol/muc#admin {
                j item -$attr $val
            }]
    }

    # =====================================================================
    # Room configuration (muc#owner)
    # =====================================================================

    method get_config {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client muc get_config $opts(-command) $opts(-onerror)]

        $client iq request -type get -to $opts(-jid) \
            -command [mymethod OnConfigGetResult $opts(-command) $opts(-onerror)] \
            -payload [j query -ns http://jabber.org/protocol/muc#owner]
    }

    method set_config {args} {
        array set opts {-form "" -command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client muc set_config $opts(-command) $opts(-onerror)]

        set before ""
        catch {set before [dict get $Rooms([jid norm $opts(-jid)]) serial]}
        $self SubmitOut [jid norm $opts(-jid)] $opts(-form)
        $client iq request -type set -to $opts(-jid) \
            -command [mymethod OnOwnerResult [jid norm $opts(-jid)] $before \
                $opts(-command) $opts(-onerror)] \
            -payload [j query -ns http://jabber.org/protocol/muc#owner {
                j #as-is [::tacky::forms::serialize $opts(-form)]
            }]
    }

    method cancel_config {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client muc cancel_config $opts(-command) $opts(-onerror)]

        $client iq request -type set -to $opts(-jid) \
            -command [mymethod OnCancelResult [jid norm $opts(-jid)] $opts(-command) $opts(-onerror)] \
            -payload [j query -ns http://jabber.org/protocol/muc#owner {
                j x -ns jabber:x:data -type cancel
            }]
    }

    method create_instant {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client muc create_instant \
                $opts(-command) $opts(-onerror)]

        set before ""
        catch {set before [dict get $Rooms([jid norm $opts(-jid)]) serial]}
        $self SubmitOut [jid norm $opts(-jid)]
        $client iq request -type set -to $opts(-jid) \
            -command [mymethod OnOwnerResult [jid norm $opts(-jid)] $before \
                $opts(-command) $opts(-onerror)] \
            -payload [j query -ns http://jabber.org/protocol/muc#owner {
                j x -ns jabber:x:data -type submit
            }]
    }

    # =====================================================================
    # Room destruction (muc#owner)
    # =====================================================================

    method destroy_room {args} {
        array set opts {-altRoom "" -reason "" -password "" -command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client muc destroy_room $opts(-command) $opts(-onerror)]

        set destroyAttrs {}
        if {$opts(-altRoom) ne ""} {
            set destroyAttrs [list -jid $opts(-altRoom)]
        }

        # The join we have the room by, for an answer that comes after another.
        set before ""
        catch {set before [dict get $Rooms([jid norm $opts(-jid)]) serial]}
        # OnActionResult, like every muc#owner and muc#admin change: a
        # destroy the server refuses comes back as an <iq type='error'>, and
        # handing that to -command reports the room as destroyed.
        # a client believes it -- the Qt client's MucRoomModel treats any result for
        # an action token as the action having gone through, and only an
        # error reply raises actionFailed.
        $client iq request -type set -to $opts(-jid) \
            -command [mymethod OnDestroyResult [jid norm $opts(-jid)] $before $opts(-altRoom) \
                $opts(-reason) $opts(-command) $opts(-onerror)] \
            -payload [j query -ns http://jabber.org/protocol/muc#owner {
                j destroy {*}$destroyAttrs {
                    if {$opts(-reason) ne ""} {
                        j reason -body $opts(-reason)
                    }
                    if {$opts(-password) ne ""} {
                        j password -body $opts(-password)
                    }
                }
            }]
    }

    # The room took our destroy. We are out of it: a room we are in sent
    # its <destroy/> presence before this answer (XEP-0045 10.9), and one
    # that did not, or a room we were not in, is told <Destroyed> here, so
    # every destroy is told once and the room is left either way (and
    # bookmarks clears the room's autojoin on it, so a sign-in does not
    # create the room again).
    #
    # A room joined again meanwhile (on the <Destroyed> its presence told) is
    # another one, made anew: that join stands.
    method OnDestroyResult {roomJid before altRoom reason command onerror stanza} {
        if {[xsearch $stanza -get @type] ne "error"} {
            if {[info exists Rooms($roomJid)]
                    ? [dict get $Rooms($roomJid) serial] eq $before : ![info exists DestroyTold($roomJid)]} {
                $self RoomDestroyed $roomJid $altRoom $reason
            }
            unset -nocomplain DestroyTold($roomJid)
        }
        $self OnActionResult $command $onerror $stanza
    }

    # The room is gone (its <destroy/>, or our destroy_room's answer): a
    # join it cuts short is a failed join, and we are out of it.
    method RoomDestroyed {roomJid altRoom reason} {
        set waiting [$self TakeJoinResult $roomJid]
        $self FailJoin $roomJid "The room was destroyed"
        $self CleanupRoom $roomJid
        set DestroyTold($roomJid) 1
        $self emit muc <Destroyed> -jid $roomJid -altRoom $altRoom -reason $reason
        $self ForgetHidden $roomJid
        $self EndJoinResult $roomJid $waiting destroyed
        $self RoomGone $roomJid destroyed
    }

    # =====================================================================
    # The room's avatar (XEP-0486: the PHOTO of the room's vCard)
    # =====================================================================

    # set_avatar -jid $room ?-data $bytes? ?-type $mime?: an owner sets
    # (or, with no -data, removes) the room's avatar. The room's vCard is
    # read first, so whatever else it holds stays; then it is stored
    # whole with the new PHOTO. The room tells its occupants (a 104, a
    # presence with the new hash); our own copy is read back at once.
    method set_avatar {args} {
        array set opts {-data "" -type image/png -command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client muc set_avatar $opts(-command) $opts(-onerror)]
        set roomJid [jid norm $opts(-jid)]
        if {[string length $opts(-data)] > $AvatarMaxBytes} {
            error "The image is too large for a room avatar"
        }
        if {$opts(-data) ne "" && ![regexp {^image/[A-Za-z0-9.+-]+$} $opts(-type)]} {
            error "muc set_avatar: \"$opts(-type)\" is not an image type"
        }
        $client iq request -type get -to $roomJid -payload [j vCard -ns vcard-temp] \
            -command [mymethod OnRoomVCard $roomJid $opts(-data) $opts(-type) \
                $opts(-command) $opts(-onerror)]
    }

    method OnRoomVCard {roomJid data mimeType command onerror stanza} {
        set children {}
        if {[xsearch $stanza -get @type] eq "result"} {
            set vcard [lindex [xsearch $stanza vCard -ns vcard-temp] 0]
            if {$vcard ne ""} {
                foreach child [dict get $vcard children] {
                    if {[dict get $child tag] ne "PHOTO"} { lappend children $child }
                }
            }
        } elseif {[dict get [stanza_error $stanza] condition] ni {item-not-found service-unavailable}} {
            # A room with no vCard yet answers one of those; anything else
            # (forbidden) will refuse the store as well.
            $self ReportActionError $onerror $stanza
            return
        }
        set b64 [binary encode base64 $data]
        $client iq request -type set -to $roomJid \
            -command [mymethod OnRoomAvatarSet $roomJid [expr {$data eq ""}] $command $onerror] \
            -payload [j vCard -ns vcard-temp {
                foreach child $children { j #as-is $child }
                if {$data ne ""} {
                    j PHOTO {
                        j TYPE -body $mimeType
                        j BINVAL -body $b64
                    }
                }
            }]
    }

    method OnRoomAvatarSet {roomJid removed command onerror stanza} {
        if {[$self ReportActionError $onerror $stanza]} return
        if {$removed} {
            $client avatar Forget $roomJid
        } else {
            $client avatar FetchVCard $roomJid 1
        }
        if {$command ne ""} { {*}$command "" }
    }

    # =====================================================================
    # Registration (jabber:iq:register)
    # =====================================================================

    method get_registration {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client muc get_registration \
                $opts(-command) $opts(-onerror)]

        $client iq request -type get -to $opts(-jid) \
            -command [mymethod OnConfigGetResult $opts(-command) $opts(-onerror)] \
            -payload [j query -ns jabber:iq:register]
    }

    method set_registration {args} {
        array set opts {-form "" -command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client muc set_registration \
                $opts(-command) $opts(-onerror)]

        $client iq request -type set -to $opts(-jid) \
            -command [mymethod OnActionResult $opts(-command) $opts(-onerror)] \
            -payload [j query -ns jabber:iq:register {
                j #as-is [::tacky::forms::serialize $opts(-form)]
            }]
    }

    # =====================================================================
    # Discovery helpers
    # =====================================================================

    method discover_rooms {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client muc discover_rooms \
                $opts(-command) $opts(-onerror)]

        $client iq request -type get -to $opts(-jid) \
            -command [mymethod OnDiscoverRoomsResult $opts(-command) $opts(-onerror)] \
            -payload [j query -ns http://jabber.org/protocol/disco#items]
    }

    method reserved_nick {args} {
        array set opts {-command ""}
        array set opts $args

        $client iq request -type get -to $opts(-jid) \
            -command [mymethod OnReservedNickResult $opts(-command)] \
            -payload [j query -ns http://jabber.org/protocol/disco#info \
                -node x-roomuser-item]
    }

    # =====================================================================
    # Local state queries
    # =====================================================================

    # A subscribed room we are not in answers from what its events said
    # (SubRooms): the subject, the occupants the presence node told, and
    # the nick we subscribed with.
    tackymethod get_subject {args} {
        set jid [jid norm [dict get $args -jid]]
        if {[info exists Rooms($jid)]} { return [dict get $Rooms($jid) subject] }
        if {[info exists SubRooms($jid)]} { return [dict get $SubRooms($jid) subject] }
        return ""
    }

    # The occupants dict of a joined room, or of a subscribed one's events.
    method OccupantsOf {jid} {
        if {[info exists Rooms($jid)]} { return [dict get $Rooms($jid) occupants] }
        if {[info exists SubRooms($jid)]} { return [dict get $SubRooms($jid) occupants] }
        return {}
    }

    # muc Moderates (the header's list for the other modules).
    method Moderates {roomJid nick occId history} {
        set roomJid [jid norm $roomJid]
        set occs [$self OccupantsOf $roomJid]
        if {$nick eq "" || ![dict exists $occs $nick]} { return 0 }
        set occ [dict get $occs $nick]
        if {[$self TrustsOccupantId $roomJid]} {
            if {$occId eq "" || [dict getdef $occ occupant_id ""] ne $occId} { return 0 }
        } elseif {$history} {
            return 0
        }
        expr {[dict getdef $occ role ""] eq "moderator"
              || [dict getdef $occ affiliation ""] in {owner admin}}
    }

    tackymethod occupants {args} {
        set jid [jid norm [dict get $args -jid]]
        set result {}
        dict for {nick occ} [$self OccupantsOf $jid] {
            lappend result [$self WithCaps $jid $occ]
        }
        return $result
    }

    tackymethod occupant {args} {
        array set opts $args
        set opts(-jid) [jid norm $opts(-jid)]
        set occs [$self OccupantsOf $opts(-jid)]
        if {[dict exists $occs $opts(-nick)]} {
            return [$self WithCaps $opts(-jid) [dict get $occs $opts(-nick)]]
        }
        return ""
    }

    # The caps ver an occupant's presence named (OccVers).
    method NoteOccupantVer {roomJid nick stanza} {
        if {[catch {lindex [$client caps peerKey $stanza] 1} ver]} { set ver "" }
        if {[info exists OccVers($roomJid)] && [dict size $OccVers($roomJid)] >= 2 * $MaxOccupants} {
            set OccVers($roomJid) {}
        }
        dict set OccVers($roomJid) $nick $ver
    }

    # The features of the occupant under $nick in $roomJid, as its caps
    # resolve (a ver some contact's or occupant's disco#info answered, in
    # the caps cache), or "unknown" when it named no caps, its ver is not
    # resolved, or nobody is there under the nick. Not a wire verb:
    # message.tcl asks it of a private chat's partner (ReceiptsAsked).
    method OccupantFeatures {roomJid nick} {
        set roomJid [jid norm $roomJid]
        if {![dict exists [$self OccupantsOf $roomJid] $nick]
                || ![info exists OccVers($roomJid)]
                || ![dict exists $OccVers($roomJid) $nick]} { return unknown }
        set ver [dict get $OccVers($roomJid) $nick]
        if {$ver eq "" || [catch {$client caps discoFor $ver} disco] || $disco eq ""} {
            return unknown
        }
        return [list known [dict get $disco features]]
    }

    # When the occupant now under -nick in joined room -jid came in (our
    # clock, microseconds), or "" when nobody is there under it.
    # Not a wire verb: message.tcl's own question (not in the schema), so
    # capitalised as the other cross-module helpers are (Subscribed).
    method HereSince {args} {
        set jid [jid norm [dict get $args -jid]]
        set nick [dict get $args -nick]
        if {![info exists Rooms($jid)]
                || ![dict exists [dict get $Rooms($jid) occupants] $nick]
                || ![info exists HereSince($jid)]} { return "" }
        dict getdef $HereSince($jid) $nick ""
    }

    tackymethod my_nick {args} {
        set jid [jid norm [dict get $args -jid]]
        if {![info exists Rooms($jid)]} { return [$self SubscribedNick $jid] }
        return [dict get $Rooms($jid) nick]
    }

    # Our own XEP-0421 occupant-id in the room, captured from self-presence.
    # Non-empty iff the room vouches for occupant ids (TrustsOccupantId: its
    # disco#info answered and advertises urn:xmpp:occupant-id:0) and
    # stamped one on our presence; "" otherwise -- in a room that does not,
    # or has not answered yet, an occupant-id is whatever the sender wrote.
    tackymethod my_occupant_id {args} {
        set jid [jid norm [dict get $args -jid]]
        if {![$self TrustsOccupantId $jid]} {return ""}
        if {[info exists Rooms($jid)]} { return [dict get $Rooms($jid) myOccupantId] }
        return [dict get $SubRooms($jid) myOccupantId]
    }

    # Whether the room vouches for XEP-0421 occupant ids: its disco#info
    # has answered and advertises urn:xmpp:occupant-id:0, so it stamps
    # every occupant's stanza and strips any the occupant put there itself.
    # Anywhere else -- a room without the feature, or one whose disco#info
    # has not answered -- an <occupant-id/> is the sender's own word, and
    # taking it would let one occupant pass for another (an edit, a
    # reaction, our own message); XEP-0421 §7 says it MUST be ignored. From
    # An id on our own self-presence does not stand in for the answer
    # while it is out.
    # The answer is asked before the join presence (`join`), so it is in
    # before the join's history on every server we know; one lost to an
    # error or a timeout is asked again (RoomInfoRetry), and what came
    # before it is read by nick.
    method TrustsOccupantId {roomJid} {
        set roomJid [jid norm $roomJid]
        if {![info exists Rooms($roomJid)] && ![info exists SubRooms($roomJid)]} { return 0 }
        set info [$self InfoOf $roomJid]
        expr {[dict get $info fetched]
              && "urn:xmpp:occupant-id:0" in [dict get $info features]}
    }

    # Whether what the room vouches for is not known yet and its answer is
    # on the way: its disco#info, asked by a join or for a subscription
    # (SubRoom), has not answered on this stream. Until then
    # TrustsOccupantId is 0 for a room that may well vouch (issue #102:
    # a correction read then went by its nick, or by nothing).
    method InfoAwaited {roomJid} {
        set roomJid [jid norm $roomJid]
        if {[dict get [$self InfoOf $roomJid] fetched]} { return 0 }
        expr {([info exists Rooms($roomJid)] && [dict get $Rooms($roomJid) infoPending])
              || [info exists SubInfoPending($roomJid)]}
    }

    # Whether the room shows every occupant's real JID to every occupant:
    # its disco#info has answered and lists muc_nonanonymous. A semi-
    # anonymous room (the servers' default) shows them to moderators
    # alone, and what a moderator sees there is not ours to repeat to the
    # room (a mention's jid); a room that has not answered counts as one.
    method ShowsRealJids {roomJid} {
        set roomJid [jid norm $roomJid]
        if {![info exists Rooms($roomJid)] && ![info exists SubRooms($roomJid)]} { return 0 }
        set info [$self InfoOf $roomJid]
        expr {[dict get $info fetched]
              && "muc_nonanonymous" in [dict get $info features]}
    }

    # The room's disco#info as a MucRoomInfo: what it is (members-only,
    # non-anonymous, moderated, ...) and what it does. `fetched` is 0 until
    # the room has answered, and then every other field is from its answer.
    tackymethod room_info {args} {
        $self RoomInfoOf [jid norm [dict get $args -jid]]
    }

    tackymethod my_role {args} {
        $self MyOccupantField [jid norm [dict get $args -jid]] role
    }

    tackymethod my_affiliation {args} {
        $self MyOccupantField [jid norm [dict get $args -jid]] affiliation
    }

    tackymethod has_voice {args} {
        set role [$self MyOccupantField [jid norm [dict get $args -jid]] role]
        expr {$role ne "" && $role ni {visitor none}}
    }

    tackymethod is_joined {args} {
        set jid [jid norm [dict get $args -jid]]
        if {![info exists Rooms($jid)]} {return 0}
        return [dict get $Rooms($jid) joined]
    }

    # Every room this client is in or joining, as {room nick ...}: what a
    # client handing its stream over leaves (tacky_client HandOver).
    method Occupancies {} {
        set out {}
        foreach jid [array names Rooms] {
            lappend out $jid [dict get $Rooms($jid) nick]
        }
        return $out
    }

    # Whether $jid is a room this client is in, joining or leaving: the
    # message module files an occupant's stanzas it gets under room/nick.
    method IsKnown {jid} {
        info exists Rooms([jid norm $jid])
    }

    # A leave of ours is out for the room: in it or joining it, we are on
    # our way out.
    method IsLeaving {jid} {
        set jid [jid norm $jid]
        expr {[info exists Rooms($jid)] && [dict get $Rooms($jid) leaving]}
    }

    tackymethod rooms {args} {
        set result {}
        foreach jid [array names Rooms] {
            if {[dict get $Rooms($jid) joined] && ![info exists Hidden($jid)]} {
                lappend result $jid
            }
        }
        return $result
    }

    # =====================================================================
    # People
    # =====================================================================
    #
    # Who to show for a room: everyone in it, then every member who is not.
    # An occupant is matched to a member by the real bare JID its presence
    # carries; one the room shows no JID for (an anonymous room) or with no
    # affiliation (an open room) is listed for being there. The members are
    # a private room's (MemberList, "Who reads the room"); where none are
    # known, or the room refused the lists, only those present are listed.
    #
    # Ordered for showing, by group: moderator, participant, visitor, other
    # (no role yet), then absent; by nick within a group, by JID among the
    # absent.

    typevariable GroupRank {moderator 0 participant 1 visitor 2 other 3 absent 4}

    method AddPersonField {name cmd} {
        dict set PersonFields $name $cmd
    }

    # What `people` answers for $room may have changed: said once, when the
    # burst that changed it is over (a join is a presence per occupant). A
    # hidden room's people are no one's business.
    method PeopleChanged {roomJid} {
        set roomJid [jid norm $roomJid]
        if {[info exists Hidden($roomJid)] || [info exists PeopleDue($roomJid)]} return
        set PeopleDue($roomJid) [tacky::clock after idle [mymethod EmitPeopleChanged $roomJid]]
    }

    method EmitPeopleChanged {roomJid} {
        unset -nocomplain PeopleDue($roomJid)
        $client emit muc <PeopleChanged> -jid $roomJid
    }

    # What we may do about the room itself, as OccupantCaps is about one
    # occupant.
    method RoomCaps {roomJid} {
        dict create \
            request_voice [expr {[$self MyOccupantField $roomJid role] eq "visitor"}] \
            destroy [expr {[$self MyOccupantField $roomJid affiliation] eq "owner"}]
    }

    # people -jid $room ?-senders 1? -> {list L groups {group count ...}
    # me RoomCaps people {person ...}}. A person is an occupant as
    # `occupants` gives it (caps and all) with key, jid (the bare real JID,
    # "" where the room shows none), occupant (room/nick, "" for the
    # absent), present, self and group, plus each AddPersonField; `also`
    # where the same person is here under other nicks too (another device:
    # one real JID, or one occupant id the room vouches for), merged into
    # the first of them. `key` is the real JID, else occ:$id (an occupant
    # id the room vouches for), else nick:$nick.
    #
    # The absent follow, each once: a private room's members (MemberList),
    # then the roster of the absent (AbsentOf: affiliation lists,
    # subscribers, members seen leaving), and the archive's recent
    # senders where -senders asks or no list could be read. Someone who
    # just left is listed as present for LeaveGraceMs (NoteLeave), and the
    # occupants of a room the stream took from us for StaleMs or until we
    # are back in (Snapshot), so a flap or a reconnect moves no one.
    tackymethod people {args} {
        set roomJid [jid norm [dict get $args -jid]]
        set none [dict create list none groups {} \
            me [dict create request_voice 0 destroy 0] people {}]
        if {[info exists Hidden($roomJid)]} { return $none }
        set inRoom [expr {[info exists Rooms($roomJid)] || [info exists SubRooms($roomJid)]}]
        if {[$self SeesRealJids $roomJid] eq "0"} { $self AbsentHideJids $roomJid }
        $self AbsentExpire $roomJid
        set roster [$self AbsentOf $roomJid]
        set snap [$self SnapshotOf $roomJid]
        if {!$inRoom && ![dict size $roster] && ![dict size $snap]} { return $none }
        if {$inRoom} { $self PeopleFetchSoon $roomJid }
        set senders [expr {[dict exists $args -senders]
            && [string is true -strict [dict get $args -senders]]}]
        lassign [$self Myself $roomJid] myJid myNick myOcc

        # Who is here: the live occupants, those leaving in their grace and
        # a lost stay's, by nick, the live ones first.
        set occs [$self OccupantsOf $roomJid]
        if {[info exists Leaving($roomJid)]} {
            dict for {nick l} $Leaving($roomJid) {
                if {![dict exists $occs $nick]} { dict set occs $nick [dict get $l occ] }
            }
        }
        dict for {nick occ} $snap {
            if {![dict exists $occs $nick]} { dict set occs $nick $occ }
        }
        set trusts [$self TrustsOccupantId $roomJid]
        set present {}
        dict for {nick occ} $occs {
            lappend present [$self PresentPerson $roomJid $nick $occ ""]
        }
        set present [SortPeople $present]
        # A subscriber known by nick alone under the nick of someone here
        # is that one (AbsentLink): linked by their occupant id, they stay
        # one person after a nick change.
        if {$trusts && [$self AbsentLinkAll $roomJid $present]} {
            set roster [$self AbsentOf $roomJid]
        }
        # One person once: by real JID, else by the occupant id the room
        # vouches for; our own row is the one kept of ours.
        set primary [dict create]
        foreach p $present {
            set id [$self PersonIdentity $p $trusts]
            if {$id eq ""} continue
            if {![dict exists $primary $id] || [dict get $p self]} {
                dict set primary $id [dict get $p nick]
            }
        }
        set people {}
        set also [dict create]
        # Who is here, as sets (key -> 1): jid, occupant id, nick, and the
        # nick of one whose JID the room hides.
        set here [dict create jid {} occ {} nick {} hidden {}]
        foreach p $present {
            set id [$self PersonIdentity $p $trusts]
            dict set here nick [dict get $p nick] 1
            if {[dict get $p jid] ne ""} {
                dict set here jid [dict get $p jid] 1
            } else {
                dict set here hidden [dict get $p nick] 1
            }
            if {$trusts && [dict getdef $p occupant_id ""] ne ""} {
                dict set here occ [dict get $p occupant_id] 1
            }
            if {$id ne "" && [dict get $primary $id] ne [dict get $p nick]} {
                dict lappend also [dict get $primary $id] [dict get $p nick]
                continue
            }
            lappend people $p
        }
        set people [lmap p $people {
            set nick [dict get $p nick]
            set real [dict get $p jid]
            set occId [if {$trusts} {dict getdef $p occupant_id ""}]
            dict set p key [if {$real ne ""} {string cat $real} elseif {$occId ne ""} {
                string cat "occ:$occId"
            } else {
                string cat "nick:$nick"
            }]
            if {[dict exists $also $nick]} { dict set p also [dict get $also $nick] }
            set p
        }]

        # Who is not.
        set absent {}
        set m [$self MemberList $roomJid]
        set taken [dict create]
        set candidates {}
        foreach real [lsort [dict keys [dict get $m members]]] {
            set e [dict create jid $real nick "" occupant_id "" \
                affiliation [dict get $m members $real] subscribed 0 hats {}]
            set k [$self AbsentKey $roster $real "" ""]
            if {$k ne ""} {
                set r [dict get $roster $k]
                dict set e nick [dict get $r nick]
                dict set e occupant_id [dict get $r occupant_id]
                dict set e subscribed [dict get $r subscribed]
                dict set e hats [dict get $r hats]
                dict set e left [dict getdef $r left 0]
            }
            lappend candidates $e
        }
        dict for {k e} $roster { lappend candidates $e }
        if {$senders || ![$self ListsKnown $roomJid $roster $m]} {
            lappend candidates {*}[$self RecentSenders $roomJid]
        }
        foreach e $candidates {
            set real [dict get $e jid]
            set occId [if {$trusts} {dict get $e occupant_id}]
            set nick [dict get $e nick]
            if {$real eq $roomJid} continue
            # Ourselves, someone here, someone listed already.
            if {($real ne "" && $real eq $myJid)
                    || ($occId ne "" && $occId eq $myOcc)
                    || ($real eq "" && $occId eq "" && $nick ne "" && $nick eq $myNick)} continue
            # One with a real JID under the nick of someone here whose JID
            # the room hides is that one.
            if {($real ne "" && [dict exists $here jid $real])
                    || ($occId ne "" && [dict exists $here occ $occId])
                    || ($real eq "" && $nick ne "" && [dict exists $here nick $nick])
                    || ($real ne "" && $nick ne "" && [dict exists $here hidden $nick])} continue
            set ids {}
            if {$real ne ""} { lappend ids j:$real }
            if {$occId ne ""} { lappend ids o:$occId }
            if {$real eq "" && $nick ne ""} { lappend ids n:$nick }
            set dup 0
            foreach id $ids { if {[dict exists $taken $id]} { set dup 1 } }
            if {$dup || ![llength $ids]} continue
            foreach id $ids { dict set taken $id 1 }
            # A nick-only sender is someone with that nick nowhere else.
            if {$real ne "" && $nick ne ""} { dict set taken n:$nick 1 }
            if {$occId ne "" && $nick ne ""} { dict set taken n:$nick 1 }
            dict set e occupant_id $occId
            lappend absent [$self AbsentFrom $roomJid $e]
        }
        lappend people {*}[SortAbsent $absent]
        set groups [dict create]
        foreach p $people { dict incr groups [dict get $p group] }
        dict create list [dict get $m list] groups $groups \
            me [$self RoomCaps $roomJid] people $people
    }

    # One occupant of $roomJid as `people` lists them, under $key.
    method PresentPerson {roomJid nick occ key} {
        set real [$self OccupantRealJid $occ]
        set myNick [if {[info exists Rooms($roomJid)]} {
            dict get $Rooms($roomJid) nick
        } else {
            $self SubscribedNick $roomJid
        }]
        set p [$self WithCaps $roomJid $occ]
        dict set p key $key
        dict set p jid $real
        dict set p occupant $roomJid/$nick
        dict set p present 1
        dict set p self [expr {$nick eq $myNick}]
        set role [dict get $occ role]
        dict set p group [expr {$role in {moderator participant visitor} ? $role : "other"}]
        return [$self WithPersonFields $roomJid $real $p]
    }

    # Someone not in $roomJid: a member by real JID $real ("" if unknown),
    # or whoever last wrote as $nick ("" for a member `people` lists). The
    # affiliation is the member list's where it has them, none else.
    method AbsentPerson {roomJid real nick} {
        set members [dict get [$self MemberList $roomJid] members]
        set affil [if {$real ne "" && [dict exists $members $real]} {
            dict get $members $real
        } else {
            string cat none
        }]
        set e [dict create jid $real affiliation $affil]
        set roster [$self AbsentOf $roomJid]
        set k [$self AbsentKey $roster $real "" $nick]
        if {$k ne ""} { set e [dict merge [dict get $roster $k] $e] }
        set p [dict create nick $nick jid $real role none affiliation $affil \
            show "" status "" occupant_id "" caps [$self AbsentCaps $roomJid $e] \
            key [if {$real ne ""} {string cat $real} else {string cat "nick:$nick"}] \
            occupant "" present 0 self 0 group absent]
        if {[dict getdef $e left 0] > 0} { dict set p left [dict get $e left] }
        dict set p name [$self AbsentName $real $nick]
        return [$self WithPersonFields $roomJid $real $p]
    }

    # person -jid $room -occupant $room/$nick ?-occupant_id $id?
    #   -> a person as `people` has them.
    # Who sent a message, from its from_jid and occupant_id: the occupant
    # under that nick while the id (where both have one) still agrees,
    # else whoever is here under that id or the real JID it was vouched
    # for, else an absent person -- with the real JID the room once vouched
    # the id for, if any, and the nick they wrote under. A room we are not
    # in (yet), or a hidden one, has no one here, so its senders are all
    # absent, known by what is on file.
    tackymethod person {args} {
        set roomJid [jid norm [dict get $args -jid]]
        set occupant [dict get $args -occupant]
        set slash [string first / $occupant]
        set nick [if {$slash >= 0} {string range $occupant $slash+1 end}]
        set occId [if {[dict exists $args -occupant_id]} {dict get $args -occupant_id}]
        set occs [expr {[info exists Hidden($roomJid)] ? {} : [$self OccupantsOf $roomJid]}]
        # An id only the sender vouched for matches nobody here (Shown).
        set liveId [if {[$self TrustsOccupantId $roomJid]} {string cat $occId} else {string cat ""}]
        if {$nick ne "" && [dict exists $occs $nick]} {
            set occ [dict get $occs $nick]
            set theirs [dict get $occ occupant_id]
            if {$liveId eq "" || $theirs eq "" || $theirs eq $liveId} {
                return [$self PersonOf $roomJid $nick $occ]
            }
        }
        set real [$self OccupantJid $roomJid $occId]
        dict for {n occ} $occs {
            if {($liveId ne "" && [dict get $occ occupant_id] eq $liveId)
                    || ($real ne "" && [$self OccupantRealJid $occ] eq $real)} {
                return [$self PersonOf $roomJid $n $occ]
            }
        }
        return [$self AbsentPerson $roomJid $real $nick]
    }

    method PersonOf {roomJid nick occ} {
        set real [$self OccupantRealJid $occ]
        return [$self PresentPerson $roomJid $nick $occ \
            [if {$real ne ""} {string cat $real} else {string cat "nick:$nick"}]]
    }

    # An occupant's real bare JID, "" where the room shows none.
    method OccupantRealJid {occ} {
        set real [dict get $occ jid]
        return [if {$real ne "" && [jid valid $real]} {jid norm [jid bare $real]}]
    }

    # The room vouched for an occupant's id and showed their real JID:
    # kept, in memory and in the account's store (module state
    # muc_occupant), so a sender who left or changed nick is still known
    # by the id on their message. First word stands: an id said to be
    # someone else later is a room's mistake, logged and ignored.
    method LearnOccupant {roomJid occ} {
        if {![$self TrustsOccupantId $roomJid]} return
        set occId [dict get $occ occupant_id]
        set real [$self OccupantRealJid $occ]
        if {$occId eq "" || $real eq ""} return
        set known [$self OccupantJid $roomJid $occId]
        if {$known ne ""} { $self NoteTaken $roomJid $occId $known $real }
        if {$known eq $real} return
        if {$known ne ""} {
            jlog warn "$roomJid: occupant-id $occId was $known and is now\
                said to be $real; keeping $known"
            return
        }
        dict set KnownOccupants($roomJid) $occId $real
        catch {[$client store] commit [list [::tacky::core::storage::op_module_put_text \
            [$client account_id] muc_occupant [list $roomJid $occId] $real]]}
    }

    # The real bare JID the room vouched occupant-id $occId for, "" when
    # unknown.
    method OccupantJid {roomJid occId} {
        if {$occId eq ""} { return "" }
        if {[info exists KnownOccupants($roomJid)]
                && [dict exists $KnownOccupants($roomJid) $occId]} {
            return [dict get $KnownOccupants($roomJid) $occId]
        }
        set real ""
        catch {set real [[$client store] module_get_text [$client account_id] \
            muc_occupant [list $roomJid $occId]]}
        dict set KnownOccupants($roomJid) $occId $real
        return $real
    }

    # A room service may give everybody new occupant ids once (ejabberd
    # 26.12 does with its update), so one person's messages carry two. Two
    # different ids are one person's only by the real JID the room itself
    # paired with each (LearnOccupant: an occupant's presence, which shows
    # it in a non-anonymous room, to a moderator, and of ourselves), never
    # by a nick, nor by a JID a message names, which not every service
    # strips. Where the room showed none, nothing is proven.
    method SameOccupant {roomJid a b} {
        if {$a eq "" || $b eq ""} { return 0 }
        if {$a eq $b} { return 1 }
        set roomJid [jid norm $roomJid]
        set real [$self OccupantJid $roomJid $a]
        expr {$real ne "" && $real eq [$self OccupantJid $roomJid $b]}
    }

    # Whether the room paired $occId with our own account.
    method OccupantIsMe {roomJid occId} {
        set real [$self OccupantJid [jid norm $roomJid] $occId]
        expr {$real ne "" && $real eq [jid norm [jid bare [$client cget -jid]]]}
    }

    # The occupant id $occId, $known's by its first word, is $real's now: who
    # holds it since when, each change of hands ({since REAL ...}), and the
    # stamp of the newest message stored under it as the first change was
    # seen, up to which it was the first one's. Nothing while it never was
    # another's.
    method NoteTaken {roomJid occId known real} {
        set taken [$self TakenOccupant $roomJid $occId]
        if {$taken eq ""} {
            if {$real eq $known} return
            set after 0
            catch {set after [$client message messagestore newestOfOccupant $roomJid?join $occId]}
            set holders {}
        } else {
            lassign $taken after holders
            if {[lindex $holders end] eq $real} return
        }
        # Bounded: a service that hands one id round and round.
        set holders [lrange [concat $holders [list [tacky::clock microseconds] $real]] end-39 end]
        set taken [list $after $holders]
        set TakenOccupants([list $roomJid $occId]) $taken
        catch {[$client store] commit [list [::tacky::core::storage::op_module_put_text \
            [$client account_id] muc_occupant_taken [list $roomJid $occId] $taken]]}
    }

    method TakenOccupant {roomJid occId} {
        if {!$TakenRead && ![catch {[$client store] module_prefix [$client account_id] muc_occupant_taken} rows]} {
            set TakenRead 1
            foreach {k v} $rows {
                set v [encoding convertfrom utf-8 $v]
                if {![catch {llength $v} n] && $n == 2} { set TakenOccupants($k) $v }
            }
        }
        set key [list $roomJid $occId]
        if {![info exists TakenOccupants($key)]} { return "" }
        return $TakenOccupants($key)
    }

    # Whose an archived or delayed message under $occId is, where the room
    # gave the id to somebody else: "" for the one it named first, a real
    # JID for a later holder, "?" where it came between the last message
    # known for the first one's and the change of hands as seen here, and
    # may be either's. By the message's stamp: the archive's, or the
    # room's own in the history of a join (message TrustedStamp), as any
    # sender can put a <delay/> on a live message, in anybody's name. A
    # message with neither is "?".
    method OccupantHeld {roomJid occId stanza} {
        set taken [$self TakenOccupant $roomJid $occId]
        if {$taken eq ""} { return "" }
        lassign $taken after holders
        set ts [dict getdef $stanza archived_at ""]
        if {$ts eq ""} {
            if {[catch {$client message TrustedStamp $roomJid?join $stanza} ts]} { set ts "" }
        }
        if {![string is wide -strict $ts]} { return "?" }
        if {$ts <= $after} { return "" }
        set by "?"
        foreach {since real} $holders { if {$ts >= $since} { set by $real } }
        if {$by eq [$self OccupantJid $roomJid $occId]} { return "" }
        return $by
    }

    # The real JID of a message's sender where the room paired its
    # occupant id with another person before, "" otherwise: an id handed to
    # someone else, who is not the one it named (message.tcl OccupantIdOf).
    # A live message's by who is here under the nick, an archived one's by
    # when the id changed hands (OccupantHeld).
    method OccupantIdTaken {roomJid nick occId stanza} {
        if {[dict getdef $stanza archived 0]
                || [llength [xsearch $stanza delay -ns urn:xmpp:delay]]} {
            return [$self OccupantHeld [jid norm $roomJid] $occId $stanza]
        }
        set real [$self RealJid $roomJid $nick]
        if {$real eq ""} { return "" }
        set real [jid norm [jid bare $real]]
        if {$real eq [jid norm [jid bare [$client cget -jid]]]} { return "" }
        set known [$self OccupantJid [jid norm $roomJid] $occId]
        if {$known ne ""} { $self NoteTaken [jid norm $roomJid] $occId $known $real }
        if {$known ne "" && $known ne $real} { return $real }
        return ""
    }

    # The real bare JID behind a room message's sender (room/$nick, the
    # message's occupant id $occId as the row keeps it: one the room
    # vouched for), for a judgement about the person -- file.tcl's
    # auto-download gate. By the occupant id when the
    # message carried one: the real JID learnt for it (LearnOccupant), else
    # the occupant here now under that id where the room vouches for ids;
    # without an id, the occupant here now under the nick. "" when the room
    # shows no real JID for them (an anonymous room, a semi-anonymous one
    # where we are no moderator, an id never seen with a JID). Never the
    # nick's own words, and never a nick whose occupant carries another id.
    method SenderRealJid {roomJid nick occId} {
        set roomJid [jid norm $roomJid]
        set occs [$self OccupantsOf $roomJid]
        if {$occId ne ""} {
            set real [$self OccupantJid $roomJid $occId]
            if {$real ne ""} { return $real }
            if {![$self TrustsOccupantId $roomJid]} { return "" }
            dict for {n occ} $occs {
                if {[dict getdef $occ occupant_id ""] eq $occId} {
                    return [$self OccupantRealJid $occ]
                }
            }
            return ""
        }
        if {$nick eq "" || ![dict exists $occs $nick]} { return "" }
        return [$self OccupantRealJid [dict get $occs $nick]]
    }

    # The occupant id the room vouched for $real's bare JID, as the roster
    # of the absent or this process's presences learnt it; "" when unknown
    # or the room does not vouch for ids (message.tcl's mention of someone
    # who is not here).
    method KnownOccupantId {roomJid real} {
        set roomJid [jid norm $roomJid]
        if {$real eq "" || ![$self TrustsOccupantId $roomJid]} { return "" }
        set real [jid norm [jid bare $real]]
        set roster [$self AbsentOf $roomJid]
        if {[dict exists $roster $real] && [dict get $roster $real occupant_id] ne ""} {
            return [dict get $roster $real occupant_id]
        }
        if {[info exists KnownOccupants($roomJid)]} {
            dict for {id j} $KnownOccupants($roomJid) {
                if {$j eq $real} { return $id }
            }
        }
        return ""
    }

    # The present by group (GroupRank), then nick without case, then
    # nick. Sorted in C: each person carries its keys and lsort's stable
    # passes go from the last key to the first (a comparison through a
    # method call cost a room of thousands its `people` in comparisons).
    proc SortPeople {present} {
        set rows [lmap p $present {
            list [dict get $GroupRank [dict get $p group]] [dict get $p nick] $p
        }]
        set rows [lsort -index 1 $rows]
        set rows [lsort -index 1 -nocase $rows]
        lmap r [lsort -index 0 -integer $rows] { lindex $r 2 }
    }

    method WithPersonFields {roomJid real p} {
        dict for {name cmd} $PersonFields {
            if {[catch {{*}$cmd $roomJid $real} v]} {
                jlog warn "muc people: $name of $real in $roomJid: $v"
                set v ""
            }
            dict set p $name $v
        }
        return $p
    }

    # -- The absent (since 1.2.24) -----------------------------------------
    #
    # Who belongs to a room without being in it now, kept per room in
    # memory and in the account's store (module state muc_people, by room
    # JID), so `people` lists them across a reconnect and a restart:
    # roomJid -> dict key -> {jid nick occupant_id affiliation subscribed
    # hats seen left}, the key as a person's (AbsentEntryKey), `left` when
    # they were last seen leaving (0: never seen here). Learnt from
    #   the affiliation lists, asked once a session where the room lets us
    #       read them (XEP-0045 9.5, 10.5, 10.8: an owner or admin, or a
    #       member of a non-anonymous room; ejabberd refuses anyone else),
    #       for a room whose readers are not known already (a private room's
    #       members are MemberList's);
    #   its MUC/Sub subscribers (urn:xmpp:mucsub:0), asked once a session
    #       where we are subscribed or moderate (ejabberd shows the list to
    #       both, real JIDs only to a moderator or in a non-anonymous room),
    #       kept current by the room's subscribers node (OnSubscriberChanged);
    #   members seen leaving: their nick, occupant id and hats as last shown.
    # An entry with neither an affiliation nor a subscription is dropped.
    # Nothing here is a real JID the room did not give us, nor one it no
    # longer shows us: in a room that is not non-anonymous, once we are no
    # moderator, admin or owner there (or it refuses us its lists), the
    # entries lose their JIDs (AbsentHideJids). A destroyed room's, and a
    # room's whose bookmark goes with it left, are dropped (ForgetPeople).

    method AbsentOf {roomJid} {
        if {![info exists Absent($roomJid)]} {
            set Absent($roomJid) [dict create]
            set text ""
            catch {set text [[$client store] module_get_text [$client account_id] \
                muc_people $roomJid]}
            if {$text ne "" && ![catch {dict size $text}]} {
                # One stored before `seen` was kept is seen now.
                set now [tacky::clock seconds]
                dict for {k e} $text {
                    if {[catch {
                        set e [dict merge [list jid "" nick "" occupant_id "" affiliation none \
                            subscribed 0 hats {} seen $now left 0] $e]
                    }]} continue
                    dict set Absent($roomJid) $k $e
                }
            }
            $self AbsentExpire $roomJid
        }
        return $Absent($roomJid)
    }

    # Someone known by nick alone (no real JID, no occupant id: a
    # semi-anonymous room without XEP-0421, seen leaving or named by a
    # list) and not seen for AbsentNickDays is dropped: nothing else ever
    # tells us that nick is no longer anyone's, and each nick a leaver
    # once used would stay for good. 1 when one went.
    typevariable AbsentNickDays 30
    method AbsentExpire {roomJid} {
        if {![info exists Absent($roomJid)]} { return 0 }
        set cut [expr {[tacky::clock seconds] - $AbsentNickDays * 86400}]
        set out [dict filter $Absent($roomJid) script {k e} {
            expr {[dict get $e jid] ne "" || [dict get $e occupant_id] ne ""
                || [dict getdef $e seen 0] >= $cut}
        }]
        if {[dict size $out] == [dict size $Absent($roomJid)]} { return 0 }
        set Absent($roomJid) $out
        $self AbsentSave $roomJid
        return 1
    }

    proc AbsentEntryKey {e} {
        set real [dict get $e jid]
        set occId [dict get $e occupant_id]
        if {$real ne ""} {
            string cat $real
        } elseif {$occId ne ""} {
            string cat "occ:$occId"
        } else {
            string cat "nick:[dict get $e nick]"
        }
    }

    # A MUC/Sub subscriber the room names by nick alone (a room that does
    # not show us real JIDs) and an occupant under that nick are one
    # person: ejabberd lets no one else take a subscriber's nick, nor a
    # subscriber take an occupant's (mod_muc_room nick_collision). The
    # subscription keeps its own nick when the occupant changes theirs
    # (issue 74), so the entry is given the occupant id the room vouches
    # for ($occId): `people` then knows them by it under their new nick,
    # rather than listing the old one beside them as someone absent. An
    # entry already under that id takes the subscription, under the
    # subscription's nick, which the room's next subscriber list names.
    # 1 when the roster changed.
    method AbsentLink {roomJid nick occId} {
        if {$nick eq "" || $occId eq ""} { return 0 }
        set roster [$self AbsentOf $roomJid]
        set kn ""
        dict for {k e} $roster {
            if {[dict get $e jid] eq "" && [dict get $e occupant_id] eq ""
                    && [dict get $e nick] eq $nick && [dict get $e subscribed]} {
                set kn $k
                break
            }
        }
        if {$kn eq ""} { return 0 }
        set e [dict get $roster $kn]
        dict set e occupant_id $occId
        set ko [AbsentEntryKey $e]
        set Absent($roomJid) {}
        dict unset roster $kn
        if {[dict exists $roster $ko]} {
            set o [dict get $roster $ko]
            dict set o nick $nick
            dict set o subscribed 1
            set lv {none 0 member 1 admin 2 owner 3}
            if {[dict getdef $lv [dict get $e affiliation] 0]
                    > [dict getdef $lv [dict get $o affiliation] 0]} {
                dict set o affiliation [dict get $e affiliation]
            }
            set e $o
        }
        dict set roster $ko $e
        set Absent($roomJid) $roster
        $self AbsentSave $roomJid
        return 1
    }

    # Our own nick in $roomJid went from $old to $new (303 with 110): a
    # MUC/Sub subscriber the room names by nick alone under $old is our
    # subscription (ejabberd lets no one else hold a subscriber's nick),
    # which mucsub's FollowNick moves to $new. Left under $old, `people`
    # listed it as someone absent beside us (the own-rename half of issue
    # 74, interop#88 bug 3): the entry takes $new, which `people` knows
    # for ours, and the room's next subscriber list finds it by that nick.
    # In a room that shows us real JIDs the entry has ours and nothing
    # moves. 1 when the roster changed.
    method AbsentSelfRenamed {roomJid old new} {
        if {$old eq "" || $new eq "" || $old eq $new} { return 0 }
        set roster [$self AbsentOf $roomJid]
        set ko ""
        dict for {k e} $roster {
            if {[dict get $e jid] eq "" && [dict get $e occupant_id] eq ""
                    && [dict get $e nick] eq $old && [dict get $e subscribed]} {
                set ko $k
                break
            }
        }
        if {$ko eq ""} { return 0 }
        set e [dict get $roster $ko]
        set Absent($roomJid) {}
        dict unset roster $ko
        dict set e nick $new
        set kn [AbsentEntryKey $e]
        # An entry under the new nick already (the room told the moved
        # subscription first) stands; the old one goes.
        if {![dict exists $roster $kn]} { dict set roster $kn $e }
        set Absent($roomJid) $roster
        $self AbsentSave $roomJid
        return 1
    }

    # AbsentLink for each of $present (`people`'s rows) the room shows by
    # nick and occupant id alone; 1 when the roster changed.
    method AbsentLinkAll {roomJid present} {
        set nicks [dict create]
        dict for {k e} [$self AbsentOf $roomJid] {
            if {[dict get $e jid] eq "" && [dict get $e occupant_id] eq ""
                    && [dict get $e subscribed]} {
                dict set nicks [dict get $e nick] 1
            }
        }
        if {![dict size $nicks]} { return 0 }
        set changed 0
        foreach p $present {
            set occId [dict getdef $p occupant_id ""]
            if {[dict get $p jid] ne "" || $occId eq ""
                    || ![dict exists $nicks [dict get $p nick]]} continue
            if {[$self AbsentLink $roomJid [dict get $p nick] $occId]} { set changed 1 }
        }
        return $changed
    }

    # The key of the roster entry for $real, else $occId, else (an entry
    # with no JID) $nick; "" when none.
    method AbsentKey {roster real occId nick} {
        if {$real ne "" && [dict exists $roster $real]} { return $real }
        if {$occId ne ""} {
            dict for {k e} $roster {
                if {[dict get $e occupant_id] eq $occId
                        && ($real eq "" || [dict get $e jid] in [list "" $real])} { return $k }
            }
        }
        if {$real eq "" && $nick ne ""} {
            dict for {k e} $roster {
                if {[dict get $e jid] eq "" && [dict get $e nick] eq $nick} { return $k }
            }
        }
        return ""
    }

    # Merge $fields (any of jid nick occupant_id affiliation subscribed
    # hats; "" leaves a text field as it was) into $roomJid's entry for the
    # person they name, making one if $make. 1 when the roster changed.
    method AbsentPut {roomJid fields {make 1}} {
        set roster [$self AbsentOf $roomJid]
        set real [dict getdef $fields jid ""]
        set occId [dict getdef $fields occupant_id ""]
        set nick [dict getdef $fields nick ""]
        set k [$self AbsentKey $roster $real $occId $nick]
        if {$k eq ""} {
            if {!$make || ($real eq "" && $occId eq "" && $nick eq "")} { return 0 }
            if {[dict size $roster] >= $AbsentMax} { return 0 }
            set e [dict create jid "" nick "" occupant_id "" affiliation none \
                subscribed 0 hats {} seen 0 left 0]
        } else {
            set e [dict get $roster $k]
        }
        # The roster changes in place, Absent's own reference let go
        # until it is put back below: with two, each leave copied it whole.
        # An error in between (a field that is not what it should be) puts
        # the roster back as it was, its entry included, rather than
        # leaving it empty for the next AbsentWrite to store.
        set Absent($roomJid) {}
        set was $e
        try {
            if {$k ne ""} { dict unset roster $k }
            # Seen now (AbsentExpire); a move of `seen` alone is no change, and
            # is written at most once a day.
            set seenWas [dict getdef $e seen 0]
            set now [tacky::clock seconds]
            dict set e seen $now
            foreach f {jid nick occupant_id} {
                if {[dict getdef $fields $f ""] ne ""} { dict set e $f [dict get $fields $f] }
            }
            foreach f {affiliation subscribed hats left} {
                if {[dict exists $fields $f]} { dict set e $f [dict get $fields $f] }
            }
            if {[dict get $e affiliation] ni {owner admin member}} { dict set e affiliation none }
            if {[dict get $e affiliation] ne "none" || [dict get $e subscribed]} {
                dict set roster [AbsentEntryKey $e] $e
            }
        } on error {msg opts} {
            if {$k ne ""} { dict set roster $k $was }
            set Absent($roomJid) $roster
            return -options $opts $msg
        }
        set Absent($roomJid) $roster
        set changed [expr {$k eq "" ? [dict exists $roster [AbsentEntryKey $e]]
            : [dict remove $e seen] ne [dict remove $was seen]
              || ![dict exists $roster [AbsentEntryKey $e]] || $k ne [AbsentEntryKey $e]}]
        if {$changed || $now - $seenWas >= 86400} { $self AbsentSave $roomJid }
        return $changed
    }

    # The roster written to the store once the turn is over, but no sooner
    # than AbsentSaveMs after its last write: a crowd that goes one by one is
    # not a write each. With $now 1 as soon as the turn is over all the same:
    # what must not stay in the store (AbsentHideJids).
    method AbsentSave {roomJid {now 0}} {
        if {[info exists AbsentSaveDue($roomJid)]} {
            if {!$now} return
            tacky::clock after cancel $AbsentSaveDue($roomJid)
        }
        set wait 0
        if {!$now && [info exists AbsentSavedAt($roomJid)]} {
            set wait [expr {$AbsentSavedAt($roomJid) + $AbsentSaveMs - [tacky::clock milliseconds]}]
        }
        # (longer than that: the clock was set back)
        if {$wait <= 0 || $wait > $AbsentSaveMs} { set wait idle }
        set AbsentSaveDue($roomJid) [tacky::clock after $wait [mymethod AbsentWrite $roomJid]]
    }

    # What is due is written now: the stream or the client ends.
    method AbsentFlush {} {
        foreach roomJid [array names AbsentSaveDue] {
            tacky::clock after cancel $AbsentSaveDue($roomJid)
            $self AbsentWrite $roomJid
        }
    }

    method AbsentWrite {roomJid} {
        unset -nocomplain AbsentSaveDue($roomJid)
        if {![info exists Absent($roomJid)]} return
        set AbsentSavedAt($roomJid) [tacky::clock milliseconds]
        catch {[$client store] commit [list [::tacky::core::storage::op_module_put_text \
            [$client account_id] muc_people $roomJid $Absent($roomJid)]]}
    }

    # The room is gone for us (destroyed, or its bookmark removed with the
    # room left: bookmarks remove): its people go from memory and the
    # store.
    method ForgetPeople {roomJid} {
        set roomJid [jid norm $roomJid]
        if {[info exists AbsentSaveDue($roomJid)]} {
            tacky::clock after cancel $AbsentSaveDue($roomJid)
            unset AbsentSaveDue($roomJid)
        }
        unset -nocomplain Absent($roomJid) AbsentAsked($roomJid) SendersCache($roomJid) \
            AbsentSavedAt($roomJid)
        catch {[$client store] commit [list [::tacky::core::storage::op_module_delete \
            [$client account_id] muc_people $roomJid]]}
    }

    # Whether the room shows us its occupants' real JIDs now: 1 in a
    # non-anonymous room or as its moderator, admin or owner, 0 where it
    # does not, "" when we cannot tell (not in it, its disco#info not
    # read).
    method SeesRealJids {roomJid} {
        if {![info exists Rooms($roomJid)] || ![dict get $Rooms($roomJid) joined]} { return "" }
        set info [$self InfoOf $roomJid]
        if {![dict get $info fetched]} { return "" }
        if {"muc_nonanonymous" in [dict get $info features]} { return 1 }
        expr {[$self MyOccupantField $roomJid role] eq "moderator"
            || [$self MyOccupantField $roomJid affiliation] in {owner admin}}
    }

    # In a room that no longer shows us real JIDs (we lost moderator,
    # admin or owner, or it refused us its lists), the real JIDs learnt
    # while it did go from its people: each entry keeps its nick
    # and occupant id, and one with neither goes.
    method AbsentHideJids {roomJid} {
        set roster [$self AbsentOf $roomJid]
        set out [dict create]
        set changed 0
        dict for {k e} $roster {
            if {[dict get $e jid] ne ""} {
                set changed 1
                dict set e jid ""
                if {[dict get $e nick] eq "" && [dict get $e occupant_id] eq ""} continue
            }
            set nk [AbsentEntryKey $e]
            if {[dict exists $out $nk]} continue
            dict set out $nk $e
        }
        if {!$changed} { return 0 }
        set Absent($roomJid) $out
        $self AbsentSave $roomJid 1
        return 1
    }

    # {ourBareJid ourNick ourOccupantId} in $roomJid.
    method Myself {roomJid} {
        set me [jid norm [jid bare [$client cget -jid]]]
        if {[info exists Rooms($roomJid)]} {
            return [list $me [dict get $Rooms($roomJid) nick] [dict get $Rooms($roomJid) myOccupantId]]
        }
        set occ [if {[info exists SubRooms($roomJid)]} {
            dict get $SubRooms($roomJid) myOccupantId
        }]
        list $me [$self SubscribedNick $roomJid] $occ
    }

    # What makes a present person one person: j:$real, o:$occupantId (a room
    # vouching for ids), "" for a bare nick.
    method PersonIdentity {p trusts} {
        if {[dict get $p jid] ne ""} { return j:[dict get $p jid] }
        if {$trusts && [dict getdef $p occupant_id ""] ne ""} { return o:[dict get $p occupant_id] }
        return ""
    }

    # Whether any list of the room's people was read: a private room's
    # members, or an affiliation or subscription in the roster.
    method ListsKnown {roomJid roster m} {
        if {[dict get $m list] in {complete partial}} { return 1 }
        dict for {k e} $roster {
            if {[dict get $e affiliation] ne "none" || [dict get $e subscribed]} { return 1 }
        }
        return 0
    }

    # An absent person from a roster (or member, or sender) entry.
    method AbsentFrom {roomJid e} {
        set real [dict get $e jid]
        set p [dict create nick [dict get $e nick] jid $real role none \
            affiliation [dict get $e affiliation] show "" status "" \
            occupant_id [dict get $e occupant_id] caps [$self AbsentCaps $roomJid $e] \
            key [AbsentEntryKey $e] occupant "" present 0 self 0 group absent \
            subscribed [expr {[dict getdef $e subscribed 0] ? 1 : 0}]]
        if {[llength [dict getdef $e hats {}]]} { dict set p hats [dict get $e hats] }
        if {[dict getdef $e sender 0]} { dict set p sender 1 }
        if {[dict getdef $e left 0] > 0} { dict set p left [dict get $e left] }
        dict set p name [$self AbsentName $real [dict get $e nick]]
        return [$self WithPersonFields $roomJid $real $p]
    }

    # What to call someone absent: the roster's name for their real JID,
    # else the
    # nick the room knows them by (a list, the subscribers, their last stay
    # or their messages), else the nick they publish or carried (XEP-0172,
    # nick Name), else their cached vCard's full name or nickname; "" when
    # none, for the host to show the address. Nothing is asked of the
    # network for it.
    method AbsentName {real nick} {
        if {$real ne ""} {
            set n ""
            catch {set n [$client roster nameOf $real]}
            if {$n ne ""} { return $n }
        }
        if {$nick ne ""} { return $nick }
        if {$real eq ""} { return "" }
        set n ""
        catch {set n [$client nick Name $real]}
        if {$n ne ""} { return $n }
        if {![catch {$client vcard Fields $real} card]} {
            foreach f {fn nickname} {
                set n [string trim [dict getdef $card $f ""]]
                if {$n ne ""} { return $n }
            }
        }
        return ""
    }

    # The absent by name: their `name`, else JID, without case; then JID
    # and nick. Sorted in C as SortPeople is.
    proc SortAbsent {absent} {
        set rows [lmap a $absent {
            set nick [dict get $a nick]
            set real [dict get $a jid]
            set name [dict getdef $a name $nick]
            list [if {$name ne ""} {string cat $name} else {string cat $real}] $real $nick $a
        }]
        set rows [lsort -index 2 $rows]
        set rows [lsort -index 1 $rows]
        lmap r [lsort -index 0 -nocase $rows] { lindex $r 3 }
    }

    # The room's recent senders in the local archive, newest first, as
    # entries: {jid nick occupant_id affiliation none subscribed 0 sender 1}
    # -- the nick they wrote under, the occupant id where the row has one
    # (people keeps it only where the room vouches) and the real JID the
    # room once vouched that id for. The last SendersRows rows are read, at
    # most SendersMax senders; our own rows are not.
    # The rows' {nick occupantId} pairs, kept per room until a row is
    # stored in its chat or it is cleared (OnStoreInserted), so a `people` call in an open
    # room does not scan SendersRows rows each time.
    variable SendersCache -array {}

    method OnStoreInserted {args} {
        set chat [dict getdef $args -jid ""]
        if {![string match {*\?join} $chat]} return
        unset -nocomplain SendersCache([string range $chat 0 end-5])
    }

    method RecentSenders {roomJid} {
        if {![info exists SendersCache($roomJid)]} {
            set SendersCache($roomJid) [$self SendersRead $roomJid]
        }
        lmap pair $SendersCache($roomJid) {
            lassign $pair nick o
            dict create jid [$self OccupantJid $roomJid $o] nick $nick \
                occupant_id $o affiliation none subscribed 0 hats {} sender 1
        }
    }

    method SendersRead {roomJid} {
        set out {}
        if {[catch {
            set db [[$client store] db]
            set acct [$client account_id]
            set chat "$roomJid?join"
            set seen [dict create]
            $db eval {
                SELECT from_jid AS f, occupant_id AS o FROM (
                    SELECT from_jid, occupant_id, timestamp FROM chat_message
                    WHERE account_id = :acct AND chat_jid = :chat AND kind = 'message'
                        AND own_id = '' AND from_jid <> ''
                    ORDER BY timestamp DESC LIMIT :SendersRows)
                ORDER BY timestamp DESC
            } {
                set slash [string first / $f]
                if {$slash < 0} continue
                set nick [string range $f $slash+1 end]
                if {$nick eq "" || [dict exists $seen n:$nick]
                        || ($o ne "" && [dict exists $seen o:$o])} continue
                dict set seen n:$nick 1
                if {$o ne ""} { dict set seen o:$o 1 }
                lappend out [list $nick $o]
                if {[llength $out] >= $SendersMax} break
            }
        } err]} {
            jlog debug "muc people: the senders of $roomJid could not be read: $err"
        }
        return $out
    }

    # PeopleFetch once the turn is over (the join's or the disco#info's
    # answer is through by then).
    method PeopleFetchSoon {roomJid} {
        if {[info exists AbsentAsked($roomJid)] || [info exists PeopleFetchDue($roomJid)]} return
        set PeopleFetchDue($roomJid) [tacky::clock after idle [mymethod PeopleFetch $roomJid]]
    }

    # Ask the room's lists once a session, where the room lets us read
    # them; their answers go into the roster (AbsentOf).
    method PeopleFetch {roomJid} {
        unset -nocomplain PeopleFetchDue($roomJid)
        if {[info exists Hidden($roomJid)] || [info exists AbsentAsked($roomJid)]} return
        set joined [expr {[info exists Rooms($roomJid)] && [dict get $Rooms($roomJid) joined]}]
        set subbed [$self Subscribed $roomJid]
        if {!$joined && !($subbed && [info exists SubRooms($roomJid)])} return
        set info [$self InfoOf $roomJid]
        if {![dict get $info fetched]} return
        set AbsentAsked($roomJid) 1
        set features [dict get $info features]
        set role [$self MyOccupantField $roomJid role]
        set affil [if {$joined} {
            $self MyOccupantField $roomJid affiliation
        } else {
            dict getdef $SubRooms($roomJid) affiliation none
        }]
        set serial $StreamSerial
        if {[$self SeesRealJids $roomJid] eq "0" && [$self AbsentHideJids $roomJid]} {
            $self PeopleChanged $roomJid
        }
        # A private room's members are asked by FetchMembers already.
        if {[llength [$self RoomReasons $roomJid]]
                && ($affil in {owner admin}
                    || ($affil eq "member" && "muc_nonanonymous" in $features))} {
            $self members -jid $roomJid -withrefused 1 \
                -command [mymethod OnAbsentMembers $roomJid $serial] \
                -onerror [mymethod OnAbsentMembersRefused $roomJid $serial]
        }
        if {"urn:xmpp:mucsub:0" in $features
                && ($subbed || $role eq "moderator" || $affil in {owner admin})} {
            if {[catch {
                $self Mucsub subscribers -jid $roomJid \
                    -command [mymethod OnAbsentSubscribers $roomJid $serial] \
                    -onerror [list apply {{room text} {
                        jlog debug "muc people: $room keeps its subscribers: $text"
                    }} $roomJid]
            } err]} {
                jlog debug "muc people: $roomJid: no subscribers asked: $err"
            }
        }
    }

    # The affiliation lists: who they name is a member; who the roster
    # held as one and they do not name (all three read) is no more.
    method OnAbsentMembers {roomJid serial items refused} {
        if {$serial != $StreamSerial} return
        set changed 0
        set listed [dict create]
        foreach it $items {
            set real [dict get $it jid]
            dict set listed $real 1
            if {[$self AbsentPut $roomJid [dict create jid $real \
                    nick [dict get $it nick] affiliation [dict get $it affiliation]]]} {
                set changed 1
            }
        }
        if {!$refused} {
            dict for {k e} [$self AbsentOf $roomJid] {
                if {[dict get $e affiliation] eq "none" || [dict get $e jid] eq ""
                        || [dict exists $listed [dict get $e jid]]} continue
                if {[$self AbsentPut $roomJid [dict create jid [dict get $e jid] \
                        affiliation none] 0]} { set changed 1 }
            }
        }
        if {$changed} { $self PeopleChanged $roomJid }
    }

    # The room refused all three lists: in a room that is not
    # non-anonymous, the real JIDs they once gave are not ours to keep.
    method OnAbsentMembersRefused {roomJid serial text} {
        jlog debug "muc people: $roomJid keeps its affiliation lists: $text"
        if {$serial != $StreamSerial} return
        set info [$self InfoOf $roomJid]
        if {"muc_nonanonymous" in [dict get $info features]} return
        if {[$self AbsentHideJids $roomJid]} { $self PeopleChanged $roomJid }
    }

    # The subscriber list (mucsub ParseRows: jid "" where the room names a
    # subscriber by nick alone): the roster's subscriptions become its.
    method OnAbsentSubscribers {roomJid serial rows} {
        if {$serial != $StreamSerial} return
        $self NoteSubscribers $roomJid $rows
        set changed 0
        set keep [dict create]
        foreach row $rows {
            set fields [dict create jid [dict get $row jid] nick [dict get $row nick] subscribed 1]
            if {[$self AbsentPut $roomJid $fields]} { set changed 1 }
            set k [$self AbsentKey [$self AbsentOf $roomJid] [dict get $row jid] "" [dict get $row nick]]
            if {$k ne ""} { dict set keep $k 1 }
        }
        dict for {k e} [$self AbsentOf $roomJid] {
            if {![dict get $e subscribed] || [dict exists $keep $k]} continue
            set fields [dict create subscribed 0 jid [dict get $e jid] \
                occupant_id [dict get $e occupant_id] nick [dict get $e nick]]
            if {[$self AbsentPut $roomJid $fields 0]} { set changed 1 }
        }
        if {$changed} { $self PeopleChanged $roomJid }
    }

    # Who has written to $roomJid under $nick without being in it: the real
    # bare JID of the one subscriber the room listed under that nick within
    # SUBSCRIBERS_MS, "" when it named none, or an occupant has the nick.
    # A nick changes hands, so an older list says nothing (AskSubscribers).
    typevariable SUBSCRIBERS_MS 60000
    # How soon the list is asked for again for a nick it did not have; where
    # the room refused it, SUBSCRIBERS_MS on.
    typevariable SUBSCRIBERS_AGAIN_MS 5000
    method SubscriberJid {roomJid nick} {
        set roomJid [jid norm $roomJid]
        if {$nick eq "" || ![info exists SubscriberNicks($roomJid)]
                || [tacky::clock milliseconds] - [dict get $SubscriberNicks($roomJid) at] > $SUBSCRIBERS_MS
                || [$self occupant -jid $roomJid -nick $nick] ne ""} { return "" }
        dict getdef [dict get $SubscriberNicks($roomJid) nicks] $nick ""
    }

    # Asks the room for its subscribers, for the one with $nick, unless it was
    # asked for them a moment ago or has no MUC/Sub; $cmd runs once
    # SubscriberJid knows what the room said, also when it said nothing.
    # Answers whether $cmd will run. A list the room gave for another reason
    # is no answer here: he may have subscribed since.
    method AskSubscribers {roomJid nick cmd} {
        set roomJid [jid norm $roomJid]
        if {"urn:xmpp:mucsub:0" ni [dict get [$self InfoOf $roomJid] features]} { return 0 }
        if {[info exists SubscribersAsked($roomJid)]} {
            lappend SubscribersAsked($roomJid) [list $nick $cmd]
            return 1
        }
        set now [tacky::clock milliseconds]
        foreach key [list [list $roomJid ""] [list $roomJid $nick]] {
            if {[info exists SubscribersMissed($key)] && $now < $SubscribersMissed($key)} { return 0 }
        }
        set SubscribersAsked($roomJid) [list [list $nick $cmd]]
        if {[catch {
            $self Mucsub subscribers -jid $roomJid \
                -command [mymethod OnSubscribersAsked $roomJid $StreamSerial] \
                -onerror [mymethod OnSubscribersAsked $roomJid $StreamSerial {}]
        } err]} {
            jlog debug "muc: the subscribers of $roomJid not asked: $err"
            unset SubscribersAsked($roomJid)
            return 0
        }
        return 1
    }

    method OnSubscribersAsked {roomJid serial rows {refused ""}} {
        if {$refused eq ""} {
            $self OnAbsentSubscribers $roomJid $serial $rows
        } else {
            jlog debug "muc: $roomJid keeps its subscribers: $refused"
            set SubscribersMissed([list $roomJid ""]) [expr {[tacky::clock milliseconds] + $SUBSCRIBERS_MS}]
        }
        if {![info exists SubscribersAsked($roomJid)]} return
        set waiting $SubscribersAsked($roomJid)
        unset SubscribersAsked($roomJid)
        foreach w $waiting {
            lassign $w nick cmd
            if {[$self SubscriberJid $roomJid $nick] eq ""} {
                set SubscribersMissed([list $roomJid $nick]) [expr {[tacky::clock milliseconds] + $SUBSCRIBERS_AGAIN_MS}]
            }
            if {[catch $cmd err]} { jlog error "muc: $roomJid: $err" }
        }
    }

    method NoteSubscribers {roomJid rows} {
        set nicks [dict create]
        foreach row $rows {
            set nick [dict get $row nick]
            set real [dict get $row jid]
            if {$real ne "" && [catch {jid norm [jid bare $real]} real]} { set real "" }
            if {[dict exists $nicks $nick] && [dict get $nicks $nick] ne $real} { set real "" }
            dict set nicks $nick $real
        }
        set SubscriberNicks($roomJid) [dict create at [tacky::clock milliseconds] nicks $nicks]
    }

    # The room's subscribers node: someone subscribed or unsubscribed
    # (mucsub.tcl OnSubscriberEvent, the user's bare JID "" where the room
    # names them by nick alone).
    method OnSubscriberChanged {roomJid user nick subscribed} {
        set roomJid [jid norm $roomJid]
        if {[info exists Hidden($roomJid)]} return
        if {[$self AbsentPut $roomJid [dict create jid $user nick $nick \
                subscribed [expr {$subscribed ? 1 : 0}]] $subscribed]} {
            $self PeopleChanged $roomJid
        }
    }

    # An affiliation the room changed (<AffiliationChanged>): a member made
    # or unmade, in the roster where it has them.
    method AbsentAffiliation {roomJid target affil} {
        if {$target eq "" || ![jid valid $target]} return
        set real [jid norm [jid bare $target]]
        if {$real eq [lindex [$self Myself $roomJid] 0]} return
        $self AbsentPut $roomJid [dict create jid $real affiliation $affil] \
            [expr {$affil in {owner admin member}}]
    }

    # Someone left $roomJid (OnUnavailable, before <Unavailable>), $occ as
    # they were here, $gone as the unavailable presence describes them (its
    # affiliation is the one that stands): a member or a subscriber is kept
    # with their nick,
    # occupant id and hats as last shown. A plain leave (no status code: not
    # a kick, a ban, a nick change or the room's shutdown) waits
    # LeaveGraceMs before `people` shows it, and is no change at all when
    # they are back by then. 1 when the leave waits.
    method NoteLeave {roomJid nick occ gone codes} {
        set real [$self OccupantRealJid $occ]
        if {$real eq ""} { set real [$self OccupantRealJid $gone] }
        set shown [$self Shown $roomJid $occ]
        set occId [dict get $shown occupant_id]
        set affil [dict get $gone affiliation]
        if {$affil eq ""} { set affil [dict get $occ affiliation] }
        set fields [dict create jid $real nick $nick occupant_id $occId \
            hats [dict getdef $shown hats {}] left [tacky::clock seconds]]
        if {$affil in {owner admin member}} {
            dict set fields affiliation $affil
        } elseif {$affil in {none outcast} && (321 in $codes || 301 in $codes)} {
            dict set fields affiliation none
        }
        $self AbsentPut $roomJid $fields [expr {$affil in {owner admin member}}]
        if {[llength $codes] || $LeaveGraceMs <= 0} { return 0 }
        $self LeaveCancel $roomJid $nick
        set keys [$self LeaveKeys $occ]
        foreach key $keys { dict set LeavingBy($roomJid) $key $nick 1 }
        dict set Leaving($roomJid) $nick [dict create occ $occ keys $keys \
            timer [tacky::clock after $LeaveGraceMs [mymethod LeaveDone $roomJid $nick]]]
        return 1
    }

    # What somebody is known again by, besides the nick.
    method LeaveKeys {occ} {
        set keys {}
        set real [$self OccupantRealJid $occ]
        if {$real ne ""} { lappend keys j:$real }
        set occId [dict getdef $occ occupant_id ""]
        if {$occId ne ""} { lappend keys o:$occId }
        return $keys
    }

    method LeaveDone {roomJid nick} {
        if {[$self LeaveCancel $roomJid $nick]} { $self PeopleChanged $roomJid }
    }

    # A leave still in its grace ends without being told: they are back
    # (under $nick, or the same real JID or occupant id).
    method LeaveBack {roomJid nick occ} {
        if {![info exists Leaving($roomJid)]} return
        set back [dict create $nick 1]
        foreach key [$self LeaveKeys $occ] {
            if {[info exists LeavingBy($roomJid)] && [dict exists $LeavingBy($roomJid) $key]} {
                set back [dict merge $back [dict get $LeavingBy($roomJid) $key]]
            }
        }
        foreach n [dict keys $back] { $self LeaveCancel $roomJid $n }
    }

    # 1 when $nick had a leave in its grace.
    method LeaveCancel {roomJid nick} {
        if {![info exists Leaving($roomJid)] || ![dict exists $Leaving($roomJid) $nick]} { return 0 }
        tacky::clock after cancel [dict get $Leaving($roomJid) $nick timer]
        foreach key [dict get $Leaving($roomJid) $nick keys] {
            dict unset LeavingBy($roomJid) $key $nick
            if {![dict size [dict get $LeavingBy($roomJid) $key]]} { dict unset LeavingBy($roomJid) $key }
        }
        dict unset Leaving($roomJid) $nick
        if {![dict size $Leaving($roomJid)]} { unset -nocomplain Leaving($roomJid) LeavingBy($roomJid) }
        return 1
    }

    method LeavesDrop {roomJid} {
        if {![info exists Leaving($roomJid)]} return
        dict for {n l} $Leaving($roomJid) { tacky::clock after cancel [dict get $l timer] }
        unset -nocomplain Leaving($roomJid) LeavingBy($roomJid)
    }

    # The occupants of a stay the stream (or the room, unasked) ended, kept
    # for StaleMs or until we are in again, so a reconnect's leave and
    # rejoin does not empty the list: nick -> occupant, ourselves left out.
    method SnapshotTake {roomJid} {
        if {$StaleMs <= 0 || ![info exists Rooms($roomJid)]
                || ![dict get $Rooms($roomJid) joined]} return
        set myNick [dict get $Rooms($roomJid) nick]
        set occs [dict get $Rooms($roomJid) occupants]
        if {[info exists Leaving($roomJid)]} {
            dict for {n l} $Leaving($roomJid) {
                if {![dict exists $occs $n]} { dict set occs $n [dict get $l occ] }
            }
        }
        dict unset occs $myNick
        $self SnapshotDrop $roomJid 0
        if {![dict size $occs]} return
        set Snapshot($roomJid) [dict create occupants $occs \
            timer [tacky::clock after $StaleMs [mymethod SnapshotDrop $roomJid 1]]]
    }

    method SnapshotOf {roomJid} {
        if {![info exists Snapshot($roomJid)]} { return {} }
        if {[info exists Rooms($roomJid)] && [dict get $Rooms($roomJid) joined]} { return {} }
        return [dict get $Snapshot($roomJid) occupants]
    }

    method SnapshotDrop {roomJid tell} {
        if {![info exists Snapshot($roomJid)]} return
        tacky::clock after cancel [dict get $Snapshot($roomJid) timer]
        unset Snapshot($roomJid)
        if {$tell} { $self PeopleChanged $roomJid }
    }

    # For the suites: the grace of a leave and the life of a snapshot, in
    # ms (0 turns either off).
    method SetPeopleTimes {grace stale} {
        set LeaveGraceMs $grace
        set StaleMs $stale
    }

    # =====================================================================
    # Internal: Presence handling
    # =====================================================================

    method OnPresence {stanza} {
        set from [xsearch $stanza -get @from]
        if {$from eq ""} return

        if {![jid valid $from]} return
        # The room's own presence, from its bare JID: how a room announces
        # its avatar's hash (XEP-0486, XEP-0153's vcard-temp:x:update).
        if {[jid resource $from] eq ""} {
            set roomJid [jid norm $from]
            if {![info exists Rooms($roomJid)]
                    || [xsearch $stanza -get @type] ne ""} return
            $self Touch $roomJid
            # A hidden room (a group call's) is tacky's own: no avatar of
            # it is fetched or shown, as nothing else it says is.
            if {[info exists Hidden($roomJid)]} return
            $client avatar OnVCardPresence $roomJid $stanza
            return
        }

        set roomJid [jid norm [jid bare $from]]
        set nick [jid resource $from]

        # Only process if we're tracking this room
        if {![info exists Rooms($roomJid)]} {
            $self AbandonedJoinAnswered $roomJid $nick $stanza
            return
        }
        $self Touch $roomJid

        set type_ [xsearch $stanza -get @type]

        # Handle error presences early
        if {$type_ eq "error"} {
            $self OnPresenceError $roomJid $nick $stanza
            return
        }

        # Look for <x xmlns='muc#user'>
        set mucX [xsearch $stanza x -ns http://jabber.org/protocol/muc#user]
        if {[llength $mucX] == 0} return
        set mucX [lindex $mucX 0]

        if {$type_ eq "unavailable"} {
            $self OnUnavailable $roomJid $nick $stanza $mucX
            return
        }

        # Available presence
        set codes [$self ParseStatusCodes $mucX]
        set isSelf [expr {110 in $codes}]

        if {$isSelf} {
            $self OnSelfPresence $roomJid $nick $stanza $mucX $codes
        } else {
            $self OnOccupantPresence $roomJid $nick $stanza $mucX
        }
    }

    # Whether two nicks are one as a server's resourceprep writes it: what it
    # maps to nothing (an emoji's VS16 or ZWJ) out, the rest in NFKC. No nick
    # ("") is none's.
    proc SameNick {a b} {
        if {$a eq "" || $b eq ""} { return 0 }
        expr {$a eq $b || [::jid::Nfkc [::jid::NickMapped $a]] eq [::jid::Nfkc [::jid::NickMapped $b]]}
    }

    method OnPresenceError {roomJid nick stanza} {
        set errorType [dict get [stanza_error $stanza] condition]

        # A refusal of an earlier nick, whose join a join under another
        # nick superseded (and answered), is not the pending join's: that
        # one stands, and its self-presence finds the room tracked. The
        # room answers from the nick as its server writes it (SameNick).
        if {$nick ne "" && [info exists Rooms($roomJid)] && ![dict get $Rooms($roomJid) joined]
                && ![SameNick $nick [dict get $Rooms($roomJid) nick]]} {
            jlog debug "$roomJid: a refusal of the superseded nick $nick dropped"
            return
        }

        # A refusal of some other presence of ours, not the join's (since
        # 1.2.8): the join presence has an id of its own, which the room's
        # refusal of it carries.
        set eid [xsearch $stanza -get @id]
        if {$eid ne "" && [info exists Rooms($roomJid)] && ![dict get $Rooms($roomJid) joined]
                && [llength [dict get $Rooms($roomJid) joinIds]]
                && $eid ni [dict get $Rooms($roomJid) joinIds]} {
            jlog debug "$roomJid: a refusal ($errorType) of a presence that is not the join's; the join stands"
            return
        }

        # Our nick refused as unreadable (since 1.3.8): the server's answer
        # to the join presence, or to a nick change, is bad-request or
        # jid-malformed. ejabberd's stringprep knows Unicode 3.2 alone, so
        # a nick with a later emoji ("🪚") makes the presence's `to`
        # undecodable and its c2s answers bad-request ("Bad value of
        # attribute 'to' ..."); Prosody says jid-malformed ("Nickname must
        # pass strict validation"). Told as nick-not-accepted, its text
        # nick_not_accepted, the server's answer still in -stanza; the
        # nick is never altered to get in.
        if {$errorType in {bad-request jid-malformed} && [info exists Rooms($roomJid)]
                && (![dict get $Rooms($roomJid) joined]
                    || ($nick ne "" && [SameNick $nick [dict get $Rooms($roomJid) nickTo]]))} {
            jlog inform "$roomJid: the server does not accept the nick \"$nick\"\
                ($errorType: [dict get [stanza_error $stanza] text])"
            set errorType nick-not-accepted
        }

        # A MUX channel with no XEP-0045 face (mux-0 7.1, an MLS channel of
        # a 1.3 beta) we did not know as one yet (a fresh device, its
        # bookmark's autojoin): the service refuses the join not-acceptable
        # with its <requires/>. Not a nick to retry nor a refusal the host
        # would read as one: the join is dropped and said as not
        # implemented.
        if {[info exists Rooms($roomJid)] && ![dict get $Rooms($roomJid) joined]
                && [$self RequiresRefusal $stanza]} {
            jlog inform "muc: $roomJid refused the join as a channel with requirements; not joined"
            $self JoinResult $roomJid [dict create error $errorType]
            $self FailJoin $roomJid "A channel this client cannot join"
            # (a listener of that may have joined it again: not this join)
            set serial [dict get $Rooms($roomJid) serial]
            $self TellFailedJoin $roomJid
            if {[info exists Rooms($roomJid)] && [dict get $Rooms($roomJid) serial] == $serial} {
                $self Abandon $roomJid
                unset Rooms($roomJid)
                $self FollowedAgain $roomJid
            }
            $self emit muc <Error> -jid $roomJid -error feature-not-implemented -stanza ""
            $self ForgetHidden $roomJid
            # After the <Error>, which bookmarks reads as a join that failed.
            catch {$client bookmarks ForgetRoomState $roomJid}
            return
        }

        # A room we think we are in answering a presence of ours
        # item-not-found may not have us: Prosody 13 says so to a
        # non-occupant ("You are not currently connected to this chat"),
        # ejabberd for a room that is not running. But one such answer is
        # not proof -- MongooseIM under load answers a presence of an
        # occupant so now and then, and dropping the room then sent a
        # call's invite to it as a chat message -- so the room is asked
        # with a self-ping first (XEP-0410), whose answer decides as it
        # does for an idle room's (OnSelfPingResult): not-acceptable, or
        # item-not-found from a room that is gone, puts us out (an
        # involuntary <Left>; bookmarks rejoins an autojoin room); a pong
        # keeps us in. A `join` waiting on a nick change fails with it
        # at once, its nick change settled.
        if {$errorType eq "item-not-found" && [info exists Rooms($roomJid)]
                && [dict get $Rooms($roomJid) joined]} {
            jlog inform "$roomJid: the room answered a presence of ours item-not-found; asking it with a self-ping"
            $self AnswerJoin $roomJid 1 "The room does not have us"
            if {[info exists Rooms($roomJid)]} {
                dict set Rooms($roomJid) nickTo ""
                $self SelfPing $roomJid
            }
            $self emit muc <Error> -jid $roomJid -error $errorType -stanza $stanza
            return
        }

        # Our nick change refused: a `join` under that nick fails with it.
        if {[info exists Rooms($roomJid)] && [dict get $Rooms($roomJid) joined]
                && $nick ne "" && [SameNick $nick [dict get $Rooms($roomJid) nickTo]]} {
            dict set Rooms($roomJid) nickTo ""
            $self NickSettled $roomJid
            set text [dict get [stanza_error $stanza] text]
            if {$errorType eq "nick-not-accepted"} { set text nick_not_accepted }
            if {$text eq "" && [catch {$client bookmarks JoinErrorText $errorType} text]} {
                set text "Could not change the nickname"
            }
            $self AnswerJoin $roomJid 1 $text
        }

        # A join still pending is refused (a refusal of a nick change or
        # of a status in a room we are in leaves the join alone).
        if {[info exists Rooms($roomJid)] && ![dict get $Rooms($roomJid) joined]
                && ![info exists Hidden($roomJid)]
                && [dict exists $Rooms($roomJid) enter]
                && [$self RetryUnderReservedNick $roomJid $errorType]} return
        # (taken before anybody hears of it: who hears may join the room again,
        # bookmarks as an accepted invitation is undone, and that join stands)
        set serial [if {[info exists Rooms($roomJid)]} {dict get $Rooms($roomJid) serial}]
        if {[info exists Rooms($roomJid)] && ![dict get $Rooms($roomJid) joined]} {
            $self JoinResult $roomJid [dict create error $errorType]
            set text [dict get [stanza_error $stanza] text]
            # XEP-0488: a join whose password was an invite link's token.
            if {[::tacky::muctoken::expired $stanza]} { set text "The invite link has expired" }
            if {$errorType eq "nick-not-accepted"} { set text nick_not_accepted }
            if {$text eq "" && [catch {$client bookmarks JoinErrorText $errorType} text]} {
                set text "Could not join the room"
            }
            # The held PMs fail only on the answer to our join presence:
            # an error to another presence of ours (the old session's
            # status replayed on the fresh stream, refused item-not-found
            # by Prosody ahead of the rejoin) is no refusal of the rejoin
            # that follows.
            set sid [xsearch $stanza -get @id]
            if {$sid ne "" && $sid in [dict getdef $Rooms($roomJid) joinIds {}]} {
                $self FailHeldPms $roomJid $text
            }
            $self FailJoin $roomJid $text
            $self UndoAcceptedInvite $roomJid $stanza
        }

        # Clean up room tracking if we never joined
        if {[info exists Rooms($roomJid)] && ![dict get $Rooms($roomJid) joined]
                && [dict get $Rooms($roomJid) serial] == $serial} {
            $self TellFailedJoin $roomJid
            if {[info exists Rooms($roomJid)] && [dict get $Rooms($roomJid) serial] == $serial} {
                $self Abandon $roomJid
                unset Rooms($roomJid)
                $self FollowedAgain $roomJid
            }
        }

        $self emit muc <Error> -jid $roomJid -error $errorType -stanza $stanza
        $self ForgetHidden $roomJid
    }

    # 1 when STANZA, a join's refusal, is a MUX channel's <requires/>.
    method RequiresRefusal {stanza} {
        set err [lindex [xsearch $stanza error] 0]
        if {$err eq ""} { return 0 }
        return [expr {[llength [xsearch $err requires -ns https://ns.another.im/mux/0]] > 0}]
    }

    method OnSelfPresence {roomJid nick stanza mucX codes} {
        # While a join is pending, a self-presence under another nick than
        # the join's is no answer to it: it belongs to an
        # earlier join or stay of ours -- a join given up, one superseded --
        # whose answers come late. A nick the room gave us says 210.
        # Prosody 13 and ejabberd 26.09 put the join presence's id on the
        # self-presence that answers it (XEP-0045 7.2's MAY; the rigs,
        # test_muc_server_joins): where there is an id, it is the judge, so
        # a late answer to an earlier join under the same nick is told apart.
        if {![dict get $Rooms($roomJid) joined]} {
            set sid [xsearch $stanza -get @id]
            set ids [dict get $Rooms($roomJid) joinIds]
            if {$sid ne "" && [llength $ids] ? $sid ni $ids
                    : (![SameNick $nick [dict get $Rooms($roomJid) nick]] && 210 ni $codes)} {
                jlog debug "$roomJid: a self-presence under $nick (id $sid) while joining as\
                    [dict get $Rooms($roomJid) nick]: an earlier join's, dropped"
                # The room has us under that nick: the join pending is
                # read as a nick change from it, and the room is left
                # should that fail (DropStray).
                if {$sid ne "" && $sid in [$self AbandonedIds $roomJid]} {
                    dict set Rooms($roomJid) stray $nick
                }
                return
            }
        }
        if {201 in $codes && ![dict get $Rooms($roomJid) joined]
                && [dict get $Rooms($roomJid) existing]} {
            if {![$self RoomWasThere $roomJid]} {
                $self JoinMadeRoom $roomJid $nick $stanza
                return
            }
            # Not of our making: no <RoomCreated>, nothing to configure here.
            set codes [lsearch -all -inline -not -exact $codes 201]
        }
        set occupant [$self ParseItem $mucX $nick $stanza]
        $self NoteGuestItem $roomJid $mucX
        $self MavStanza $roomJid $stanza

        # Our own occupant-id is stable across nick changes, so capture it
        # once; a stray self-presence without one must not clobber it. It
        # vouches for nothing: only the room's disco#info does
        # (TrustsOccupantId), and OnRoomInfo takes the occupants' ids then.
        set occId [xsearch $stanza occupant-id -ns urn:xmpp:occupant-id:0 -get @id]
        if {$occId ne ""} {
            dict set Rooms($roomJid) myOccupantId $occId
        }

        set joining [expr {![dict get $Rooms($roomJid) joined]}]
        # Under our own nick, not on the word of a 110 alone (OwnStanding).
        set ours [expr {$joining || $nick eq [dict get $Rooms($roomJid) nick]}]

        # Nick may have been rewritten by service (status 210)
        dict set Rooms($roomJid) nick $nick
        dict set Rooms($roomJid) occupants $nick $occupant
        $self LearnOccupant $roomJid $occupant
        $self NoteOccupant $roomJid $occupant

        if {![dict get $Rooms($roomJid) joined]} {
            # First self-presence = join complete
            dict set Rooms($roomJid) joined 1
            dict set Rooms($roomJid) stray ""
            dict set Rooms($roomJid) stream $StreamSerial
            # Status 201: the service made the room for us, locked until
            # configured; recorded before the join's caller hears of it.
            dict set Rooms($roomJid) created [expr {201 in $codes}]
            dict set Rooms($roomJid) locked [expr {201 in $codes}]
            $self EnsurePingTimer
            $self JoinResult $roomJid [dict create jid $roomJid nick $nick \
                created [dict get $Rooms($roomJid) created]]
            if {![info exists Rooms($roomJid)]} return

            $self CancelJoinTimer $roomJid
            $self AnswerJoin $roomJid 0 [dict create jid $roomJid nick $nick]
            if {[info exists HeldSends($roomJid)]} { $self FlushHeldSends $roomJid }

            unset -nocomplain AcceptedInvites($roomJid)
            $self emit muc <Joined> -jid $roomJid -nick $nick
            if {![info exists Rooms($roomJid)]} return
            # What `status` or `nick` asked while we were joining.
            if {[dict get $Rooms($roomJid) owed]} {
                dict set Rooms($roomJid) owed 0
                set want [dict get $Rooms($roomJid) wantNick]
                dict set Rooms($roomJid) wantNick ""
                if {$want ne "" && $want ne $nick} {
                    $self NickAsked $roomJid $want
                    $client write [$self OwnStanza $roomJid $want]
                } elseif {[$self OwnChildren $roomJid] ne [dict getdef $Rooms($roomJid) sent {}]} {
                    $client write [$self OwnStanza $roomJid]
                }
            }
            # A private room has its members asked now we are in.
            $self NoteRoomFeatures $roomJid

            # A room this join created had nothing to describe before.
            if {![dict get $Rooms($roomJid) info fetched]} {
                $self FetchRoomInfo $roomJid
            }

            # Fetch room avatar for bookmark display
            if {![info exists Hidden($roomJid)]} {
                $client avatar ensureVCard $roomJid
            }

            # Status 201 = room was just created, needs configuration
            if {201 in $codes} {
                $self emit muc <RoomCreated> -jid $roomJid
            }
        }

        # A nick change of ours through, and a `join` under that nick
        # answered with it -- under another nick, should the room have
        # rewritten it (210).
        set nickTo [dict get $Rooms($roomJid) nickTo]
        if {$nickTo ne "" && ([SameNick $nickTo $nick] || 210 in $codes)} {
            dict set Rooms($roomJid) nickTo ""
            $self AnswerJoin $roomJid 0 [dict create jid $roomJid nick $nick]
            $self NickSettled $roomJid
        }

        if {![info exists Hidden($roomJid)]} {
            $client avatar OnVCardPresence [xsearch $stanza -get @from] $stanza
        }
        $self emit muc <Presence> -jid $roomJid -nick $nick \
            -occupant [$self WithCaps $roomJid $occupant]

        # The join's roster came before the room said what we are in it.
        $self RetellCaps $roomJid $joining
        $self PublishStanza $roomJid $nick 1 $stanza
        if {$ours} { $self OwnStanding $roomJid [dict get $occupant affiliation] }
    }

    # What the room said of our own standing in it, for mux (the end of a
    # MUX membership): muc:<OwnStanding> -jid -affiliation -destroyed, from
    # a presence of our own occupant in a room we are in or joining, never
    # from another occupant's.
    method OwnStanding {roomJid affiliation {destroyed 0}} {
        if {[info exists Hidden($roomJid)]} return
        $client bus publish muc:<OwnStanding> -jid $roomJid -affiliation $affiliation \
            -destroyed $destroyed
    }

    # The raw presence, for a module reading its own elements in it
    # (muc:presence, mucHidden:presence for a hidden room).
    method PublishStanza {roomJid nick isSelf stanza} {
        if {![info exists Rooms($roomJid)]} return
        set bus [expr {[info exists Hidden($roomJid)] ? "mucHidden" : "muc"}]
        $client bus publish $bus:presence -jid $roomJid -nick $nick \
            -self $isSelf -stanza $stanza
    }

    method OnOccupantPresence {roomJid nick stanza mucX} {
        # No local holds the occupants across the write below: a second
        # reference to them makes `dict set` copy every occupant for each
        # presence, a join of N then N*N/2 entries copied.
        set known [dict exists $Rooms($roomJid) occupants $nick]
        if {!$known && [dict size [dict get $Rooms($roomJid) occupants]] >= $MaxOccupants} {
            jlog debug "muc: $roomJid at occupant cap\
                ($MaxOccupants); dropping $nick"
            return
        }
        set occupant [$self ParseItem $mucX $nick $stanza]
        $self NoteGuestItem $roomJid $mucX
        if {!$known} {
            dict set HereSince($roomJid) $nick [tacky::clock microseconds]
        } elseif {[dict get $Rooms($roomJid) joined]
                && [dict get $Rooms($roomJid) occupants $nick affiliation] ne ""} {
            # An occupant's affiliation changed while we are in (a join's
            # own presences are first seen, never a change).
            $self AffiliationMembership $roomJid $nick [$self OccupantRealJid $occupant] \
                [MemberClass [dict get $Rooms($roomJid) occupants $nick affiliation]] \
                [dict get $occupant affiliation] $stanza \
                [xsearch $mucX item actor -get @nick]
        }
        $self NoteOccupantVer $roomJid $nick $stanza
        dict set Rooms($roomJid) occupants $nick $occupant
        if {![dict get $Rooms($roomJid) joined]} { dict set Rooms($roomJid) told 1 }
        $self LearnOccupant $roomJid $occupant
        $self MavStanza $roomJid $stanza
        $self NoteOccupant $roomJid $occupant
        if {![info exists Hidden($roomJid)]} {
            $client avatar OnVCardPresence [xsearch $stanza -get @from] $stanza
        }
        $self emit muc <Presence> -jid $roomJid -nick $nick \
            -occupant [$self WithCaps $roomJid $occupant]
        # Ours without 110 (a role or affiliation change some servers send
        # so) moves the others' caps all the same.
        if {[info exists Rooms($roomJid)] && [dict get $Rooms($roomJid) joined]
                && $nick eq [dict get $Rooms($roomJid) nick]} {
            $self RetellCaps $roomJid
        }
        $self PublishStanza $roomJid $nick 0 $stanza
    }

    # Every occupant's caps are relative to my nick, role and affiliation:
    # all are told again when what they are reckoned from (CapsStanding)
    # is not what they were last told under, or when $all. Not on every
    # reflection of our presence: a change of our show or status comes
    # back from each room we are in, and telling a host every occupant of
    # every room again for it cost a presence per occupant each time.
    method RetellCaps {roomJid {all 0}} {
        if {![info exists Rooms($roomJid)]} return
        set standing [$self CapsStanding $roomJid]
        if {!$all && $standing eq [dict getdef $Rooms($roomJid) capsStanding ""]} return
        dict set Rooms($roomJid) capsStanding $standing
        set nick [dict get $Rooms($roomJid) nick]
        dict for {onick occ} [dict get $Rooms($roomJid) occupants] {
            if {$onick eq $nick} continue
            $self emit muc <Presence> -jid $roomJid -nick $onick \
                -occupant [$self WithCaps $roomJid $occ]
        }
    }

    # Whether $nick is the one we have in the room, or asked for: as the
    # server writes it (SameNick) where 110 says that the presence is ours,
    # to the letter without, as another occupant may have a nick like ours.
    method NamesUs {roomJid nick codes} {
        set mine [dict get $Rooms($roomJid) nick]
        expr {$nick eq $mine || 110 in $codes && [SameNick $nick $mine]}
    }

    method OnUnavailable {roomJid nick stanza mucX} {
        $self MavStanza $roomJid $stanza
        set codes [$self ParseStatusCodes $mucX]
        # 110 marks presence about us, but some servers leave it off a
        # removal (MongooseIM's kick carries only 307). A room's nick is
        # one occupant's, so unavailable from our own nick is about us --
        # once the room has us under it: while a join is pending, one with
        # no status code is the occupant there before us (Prosody 13's "you
        # are joining pre-existing session", our other device's nick), not
        # us.
        set isSelf [expr {110 in $codes
            || ($nick eq [dict get $Rooms($roomJid) nick]
                && ([dict get $Rooms($roomJid) joined] || [llength $codes]))}]
        set occupant [$self ParseItem $mucX $nick $stanza]

        set actor [xsearch $mucX item actor -get @nick]
        set reason [xsearch $mucX item reason -get body]

        # About us under another nick than a pending join's, or the echo of
        # a leave of ours (its id): an earlier join's or stay's end, come
        # late. The join stands -- also on the room's destruction
        # told to that nick: the room ended the stay before it read the join
        # (else the join, from an occupant, renames it), and answers the
        # join on its own: a room made anew, or a refusal.
        # So too the end of a stay an abandoned join's late answer showed
        # (stray), under the pending join's own nick: the room ends it
        # before reading the join, whose answer comes behind.
        # Under the join's own nick too, unless a leave of ours is out (the
        # room's answer to it), or the room is destroyed or its service
        # shutting down (332), which answer no join behind them: a room
        # answers a join with the roster and our presence in one go, and
        # refuses one with an error, so a removal of us before that answer
        # (a kick, a ban, membership revoked) ends an earlier stay.
        if {110 in $codes && ![dict get $Rooms($roomJid) joined]
                && (![SameNick $nick [dict get $Rooms($roomJid) nick]]
                    || [string match ml* [xsearch $stanza -get @id]]
                    || $nick eq [dict get $Rooms($roomJid) stray]
                    || (![dict get $Rooms($roomJid) leaving] && 332 ni $codes
                        && ![llength [xsearch $mucX destroy]]))} {
            # The stray stay renamed (303) goes on under its new nick;
            # out of it otherwise.
            if {$nick eq [dict get $Rooms($roomJid) stray]} {
                set renamed [if {303 in $codes} {xsearch $mucX item -get @nick}]
                dict set Rooms($roomJid) stray $renamed
            }
            jlog debug "$roomJid: we left $nick (an earlier join's); the join as\
                [dict get $Rooms($roomJid) nick] stands"
            dict unset Rooms($roomJid) occupants $nick
            # Out of that stay, not renamed in it: the occupants it showed
            # are no roster of ours, and the join's own come after.
            if {303 ni $codes} {
                $self TellFailedJoin $roomJid
                dict set Rooms($roomJid) occupants [dict create]
                dict set Rooms($roomJid) told 0
            }
            return
        }

        # Room destroyed
        set destroyNode [xsearch $mucX destroy]
        if {[llength $destroyNode] > 0} {
            set destroyNode [lindex $destroyNode 0]
            set altRoom [xsearch $destroyNode -get @jid]
            set destroyReason [xsearch $destroyNode reason -get body]

            set ours [$self NamesUs $roomJid $nick $codes]
            $self RoomDestroyed $roomJid $altRoom $destroyReason
            if {$ours} { $self OwnStanding $roomJid none 1 }
            return
        }

        # Our nick change into a nick another session of ours holds: Prosody
        # first shows this session that nick's occupant leaving, role none,
        # no 110 ("you are joining pre-existing session"), and then has us
        # in it (muc.lib.lua, 13.0). The occupant does not leave (since
        # 1.2.8).
        if {!$isSelf && 303 ni $codes && [dict get $Rooms($roomJid) joined]
                && [SameNick $nick [dict get $Rooms($roomJid) nickTo]]} {
            jlog debug "$roomJid: $nick, which our nick change joins, is not leaving"
            return
        }

        # Nick change (status 303)
        if {303 in $codes} {
            set newNick [xsearch $mucX item -get @nick]
            if {!$isSelf && [dict get $Rooms($roomJid) joined]} {
                $self UnavailableMembership $roomJid $nick $occupant $codes $mucX $stanza
            }
            # A subscriber under the old nick is this occupant (AbsentLink).
            if {!$isSelf} {
                set was [dict getdef [dict get $Rooms($roomJid) occupants] $nick $occupant]
                if {[$self OccupantRealJid $was] eq ""
                        && [dict get [$self Shown $roomJid $was] occupant_id] ne ""} {
                    $self AbsentLink $roomJid $nick [dict get $was occupant_id]
                }
            }
            # Remove old nick from occupants (in place, as below)
            dict unset Rooms($roomJid) occupants $nick

            if {$newNick ne "" && [jid valid $roomJid/$newNick]} {
                if {$isSelf} {
                    dict set Rooms($roomJid) nick $newNick
                    # Our subscription under the old nick is us under the
                    # new one (AbsentSelfRenamed).
                    if {[$self AbsentSelfRenamed $roomJid $nick $newNick]} {
                        $self PeopleChanged $roomJid
                    }
                }
                $self emit muc <NickChanged> -jid $roomJid -oldNick $nick -newNick $newNick -self $isSelf
                return
            }
            # A 303 naming no new nick (or none a room could give) has
            # nothing to rename to. Ours stays until the room's presence
            # under the new one (with 110) sets it -- we are still in the
            # room; another occupant's reads as a departure.
            jlog debug "$roomJid: status 303 for $nick without a usable new nick"
            if {$isSelf} return
        }

        # Remove from occupants, in place: a copy of them held here would
        # have the write copy the whole room for each occupant leaving.
        set prev [dict getdef [dict get $Rooms($roomJid) occupants] $nick $occupant]
        dict unset Rooms($roomJid) occupants $nick

        # Kicked (307)
        if {307 in $codes && !(333 in $codes)} {
            $self emit muc <Kicked> -jid $roomJid -nick $nick -actor $actor -reason $reason
        }

        # Banned (301)
        if {301 in $codes} {
            $self emit muc <Banned> -jid $roomJid -nick $nick -actor $actor -reason $reason
        }

        if {$isSelf} {
            set ours [$self NamesUs $roomJid $nick $codes]
            $self SelfLeft $roomJid \
                [expr {![dict get $Rooms($roomJid) leaving]}] $codes
            # Put out for good: a subscription to the room goes with it
            # (a ban), or is the mucsub module's to judge (a kick).
            if {301 in $codes} {
                $self RoomGone $roomJid banned
            } elseif {307 in $codes && !(333 in $codes)} {
                $self RoomGone $roomJid kicked
            }
            # Put out for our affiliation (banned, or no member any more).
            if {$ours && (301 in $codes || 321 in $codes)} {
                $self OwnStanding $roomJid [dict get $occupant affiliation]
            }
            return
        }

        if {[dict get $Rooms($roomJid) joined] && 303 ni $codes} {
            $self UnavailableMembership $roomJid $nick $occupant $codes $mucX $stanza
        }
        $self NoteUnavailable $roomJid $occupant
        set QuietPeople [expr {![info exists Hidden($roomJid)]
            && [$self NoteLeave $roomJid $nick $prev $occupant $codes]}]
        # A listener's error must not leave every room's <PeopleChanged>
        # silenced.
        try {
            $self emit muc <Unavailable> \
                -jid $roomJid -nick $nick -reason $reason -codes $codes \
                -occupant [$self Shown $roomJid $occupant]
        } finally {
            set QuietPeople 0
        }
    }

    # =====================================================================
    # Internal: Message handling
    # =====================================================================

    # Returns 1 if the stanza was claimed (MUC message), 0 otherwise.
    method OnMessage {stanza} {
        set from [xsearch $stanza -get @from]
        if {$from eq ""} { return 0 }

        set type_ [xsearch $stanza -get @type]

        # A refused invitation of ours: from the room it went to, with its id.
        # A direct invitation of ours (direct_invite) bounced: from its
        # addressee, or the addressee's server (an unreachable server's
        # remote-server-timeout, which ejabberd keeps answering for every
        # stanza to that domain for up to s2s_max_retry_delay, 300 s by
        # default, after a failed connection).
        if {$type_ eq "error" && [jid valid $from]} {
            set id [xsearch $stanza -get @id]
            if {$id ne "" && [info exists SentInvites($id)]} {
                lassign $SentInvites($id) room to - how
                set by [jid norm [jid bare $from]]
                if {$how eq "direct"} {
                    set ours [expr {$by eq [jid norm [jid bare $to]] || $by eq [jid norm [jid domain $to]]}]
                } else {
                    set ours [expr {$by eq $room}]
                }
                if {$ours} {
                    unset SentInvites($id)
                    set err [stanza_error $stanza]
                    $self emit muc <InviteFailed> -jid $room -to $to \
                        -error [dict get $err condition] -text [dict get $err text]
                    return 1
                }
            }
        }

        # An error from a room we are in reports a failed delivery, not a
        # message. Claim it: falling through reaches message.tcl, which files
        # anything from a bare jid into a 1:1 chat - a phantom conversation
        # with the room, holding whatever body the error echoed back.
        if {$type_ eq "error" && [jid valid $from]} {
            set errRoom [jid norm [jid bare $from]]
            if {[info exists Rooms($errRoom)]} {
                $self OnRoomError $errRoom $stanza [expr {[jid resource $from] ne ""}]
                return 1
            }
        }

        # What reaches us from outside a room's traffic -- a mediated
        # invitation or a decline the room relays, a voice request, an
        # affiliation change while we are out (XEP-0045 7.8, 8.6, 9.3), a
        # direct invitation (XEP-0249) -- is a normal message. One of any
        # other type is not taken for one: it goes where its type goes (a
        # groupchat to its room, a headline or a chat to message.tcl and
        # the stranger rule there, an error nowhere). The room-relayed ones
        # come from the bare room JID: from room/nick they are an occupant's
        # word, not the room's.
        set plain [expr {$type_ in {"" normal}}]
        set fromRoom [expr {$plain && [jid valid $from] && [jid resource $from] eq ""}]

        # XEP-0452: a room telling us of a mention while we were out.
        if {$plain && [xsearch $stanza mentions -ns urn:xmpp:mmn:0] ne ""} {
            $self OnMentionNotification $stanza
            return 1
        }
        set mucX [xsearch $stanza x -ns http://jabber.org/protocol/muc#user]
        if {[llength $mucX] > 0} {
            set mucX [lindex $mucX 0]

            # XEP-0463: the room's versioned affiliations; the join's
            # answer is the room's own bookkeeping, nothing to show.
            if {$type_ ne "error" && [jid valid $from] && [jid resource $from] eq ""
                    && [info exists Rooms([jid norm $from])]
                    && [xsearch $mucX mav -ns urn:xmpp:muc:affiliations:1] ne ""} {
                if {[$self MavStanza [jid norm $from] $stanza]} { return 1 }
            }

            set inviteNodes [xsearch $mucX invite]
            if {$fromRoom && [llength $inviteNodes] > 0} {
                # The sent carbon of an invitation of ours.
                if {[$self IsOwn $from]} { return 1 }
                # Only the room vouches: the inner @from is the room's word
                # when the room sent it, and anyone's when anyone did, so a
                # contact named there proves nothing by itself.
                if {[$self RoomKnownOrAdmitted $from $stanza]} {
                    $self OnInvite $stanza $mucX 0
                    return 1
                }
                # A room we do not know (members-only rooms invite this
                # way, a contact's invitation to a new room among them):
                # when it names a contact, the room is asked what it is, and
                # a conference's invitation comes as a request for the host
                # to accept or decline. Anything else meets the rule.
                set inviter [xsearch [lindex $inviteNodes 0] -get @from]
                # One more from a room whose request is still
                # pending (its row neither accepted nor declined) is that
                # request again, no new row and no new <Invite>.
                if {([$self IsContact $inviter] || [$self NamesOccupant $from $inviter])
                        && [$self RequestPending [jid norm $from]]} {
                    jlog debug "muc: invitation from $from merged into its pending request"
                    return 1
                }
                if {[$self IsContact $inviter]} {
                    $self VetInvite [jid norm $from] $stanza $mucX
                    return 1
                }
                # An inviter the room
                # names by its own occupant JID (room/nick), as a
                # semi-anonymous room relays a member's invitation (Prosody),
                # is asked of the room the same way and comes as a request,
                # as a stranger's contact request does: never joined unasked,
                # and the room's JID is never told as a stranger's
                # (<Blocked>), whatever it answers.
                if {[$self NamesOccupant $from $inviter]} {
                    $self VetInvite [jid norm $from] $stanza $mucX 0
                    return 1
                }
                $self Stranger $from $stanza
                return 1
            }

            set declineNodes [xsearch $mucX decline]
            if {$fromRoom && [llength $declineNodes] > 0} {
                if {[$self IsOwn $from]} { return 1 }
                # The room relays a decline to its inviter (XEP-0045 7.8.2),
                # so it comes from a room we are in or keep: from any other
                # bare JID, a contact's included, it is nobody's decline.
                if {![$client message IsKnownRoom [jid norm $from]]} {
                    $self Stranger $from $stanza
                    return 1
                }
                $self OnDecline $stanza $mucX
                return 1
            }
        }

        # XEP-0249 direct invitation: same <Invite> event as the mediated
        # one above, since a frontend acts on either identically. A client
        # may send it as a chat.
        set directXNodes [xsearch $stanza x -ns jabber:x:conference]
        if {$type_ in {"" normal chat} && [llength $directXNodes] > 0} {
            # The sent carbon of our own invitation (direct_invite from
            # another device, or this one) is no invitation to us.
            if {[$self IsOwn $from]} { return 1 }
            if {[$self Stranger $from $stanza]} { return 1 }
            $self OnDirectInvite $stanza [lindex $directXNodes 0]
            return 1
        }

        # Voice request form (message with x:data, FORM_TYPE=muc#request)
        set xdataNodes [xsearch $stanza x -ns jabber:x:data]
        if {$fromRoom && [llength $xdataNodes] > 0} {
            set xdata [lindex $xdataNodes 0]
            set formType [xsearch $xdata field @var FORM_TYPE value -get body]
            if {$formType eq "http://jabber.org/protocol/muc#request"} {
                # XEP-0045 8.6: the room hands a voice request to its
                # moderators, so only a room we are in sends one; anyone
                # else's is no request, a contact's included.
                if {![info exists Rooms([jid norm $from])]} {
                    $self Stranger $from $stanza
                    return 1
                }
                $self OnVoiceRequest $stanza $xdata
                return 1
            }
        }

        # Groupchat messages
        if {$type_ eq "groupchat"} {
            if {![jid valid $from]} { return 1 }
        set roomJid [jid norm [jid bare $from]]
            set nick [jid resource $from]

            # Drop groupchat from rooms we never requested to join
            if {![info exists Rooms($roomJid)]} { return 1 }
            $self Touch $roomJid

            # Subject change: has <subject>, no <body>
            set subjectText [xsearch $stanza subject -get body]
            set subjectNodes [xsearch $stanza subject]
            set bodyText [xsearch $stanza body -get body]

            if {[llength $subjectNodes] > 0 && $bodyText eq ""} {
                if {![$self ThreadSubject $roomJid $stanza]} {
                    $self OnSubjectMessage $roomJid $nick $subjectText
                }
                return 1
            }

            # A bodyless groupchat message carrying an XEP-0444 <reactions>,
            # an XEP-0424/0425 <retract> (moderation broadcast, or the legacy
            # :0 one in an <apply-to/>) or an XEP-0085 chat state is
            # forwarded too; ingestLive/Classify handle it. Other bodyless
            # groupchat stanzas fall through to the status-code handling below.
            set hasReactions [expr {[llength \
                [xsearch $stanza reactions -ns urn:xmpp:reactions:0]] > 0}]
            set hasRetract [expr {[llength \
                [xsearch $stanza retract -ns urn:xmpp:message-retract:1]] > 0
                || [llength [xsearch $stanza apply-to -ns urn:xmpp:fasten:0 \
                    moderated -ns urn:xmpp:message-moderate:0]] > 0}]
            set hasChatState [expr {[llength \
                [xsearch $stanza * -ns http://jabber.org/protocol/chatstates]] > 0}]
            # An OMEMO message may carry no body beside its ciphertext.
            set hasOmemo [expr {[$client omemo FindEncrypted $stanza] ne ""}]
            # An XEP-0482 call invite or answer (groupcall), bodyless or not.
            set hasCall [expr {[llength \
                [xsearch $stanza * -ns urn:xmpp:call-invites:0]] > 0}]
            # An occupant's empty <body/> is a message too (an empty one);
            # the room's own, with nothing to say, is not.
            set hasBody [expr {$bodyText ne ""
                || ($nick ne "" && [HasBody $stanza])}]
            # An occupant's bodyless content: a XEP-0447 share (an album's
            # announcement, anotherim-desktop's), its sources or anything else
            # attached to an earlier message (XEP-0367); a XEP-0466 timer
            # negotiation (ephemeral.tcl, through Classify); a XEP-0491 app's
            # update or realtime data (webxdc.tcl, through Classify). (A poll's
            # vote is a reaction.)
            set hasContent [expr {$nick ne "" && (
                [llength [xsearch $stanza file-sharing -ns urn:xmpp:sfs:0]] > 0
                || [llength [xsearch $stanza attach-to -ns urn:xmpp:message-attaching:1]] > 0
                || [llength [xsearch $stanza ephemeral -ns urn:xmpp:ephemeral:0]] > 0
                || [llength [xsearch $stanza x -ns urn:xmpp:webxdc:0]] > 0
                || [llength [xsearch $stanza data -ns urn:xmpp:webxdc:0]] > 0)}]
            # An occupant's XEP-0333 `displayed` marker: how
            # far they read (message.tcl RoomMarker, chat_reader).
            set hasMarker [expr {$nick ne "" && [llength \
                [xsearch $stanza displayed -ns urn:xmpp:chat-markers:0]] > 0}]
            # An occupant's shared pin marker (https://ns.another.im/pin/0,
            # chats.tcl), which has no body (pin-0.md): Classify gives it to chats
            # or drops it.
            set hasPin [expr {$nick ne "" && [llength \
                [xsearch $stanza pin -ns https://ns.another.im/pin/0]] > 0}]
            # A MUX room's membership event, from the
            # member's occupant JID (MuxMembership says whose it is).
            set hasMux [expr {$nick ne "" && [llength \
                [xsearch $stanza event -ns https://ns.another.im/mux/0]] > 0}]
            if {$hasBody || $hasReactions || $hasRetract || $hasChatState || $hasOmemo || $hasCall
                    || $hasContent || $hasMarker || $hasPin || $hasMux} {
                $self OnGroupchatMessage $roomJid $nick $stanza
                return 1
            }

            # An affiliation changed for someone not in the room: the room's
            # own message, from its bare JID, naming them (what Prosody sends
            # the occupants; XEP-0045 §9). Who reads a members-only room is
            # what it says (tacky_omemo).
            if {$mucX ne "" && $nick eq "" && [$self RoomAffiliationNotice $roomJid $mucX $stanza]} {
                return 1
            }
            # Config change notifications come as groupchat with muc#user
            # status codes, from the room itself: an occupant's are not the
            # room's word.
            if {$mucX ne "" && $nick eq ""} {
                $self ConfigChanged $roomJid [$self ParseStatusCodes $mucX]
            }
            return 1
        }

        # Private message (type=chat from occupant JID in a room we're in)
        if {$type_ eq "chat" && [jid valid $from] && [jid resource $from] ne ""} {
        set roomJid [jid norm [jid bare $from]]
            if {[info exists Rooms($roomJid)] && [dict get $Rooms($roomJid) joined]} {
                # An OMEMO private message is omemo's (its OnMessage reads
                # it as the occupant's, through the sessions of the 1:1
                # chat), whatever body stands beside its ciphertext: every
                # OMEMO message carries XEP-0384's fallback body, so a body is not the
                # sign of a plaintext PM, and taking one here would file the fallback
                # text as the message and leave the ciphertext for the archive path.
                if {[$client omemo FindEncrypted $stanza] ne ""} { return 0 }
                set nick [jid resource $from]
                if {[HasBody $stanza]} {
                    $self OnPrivateMessage $roomJid $nick $stanza
                    return 1
                }
            }
        }

        # The room's own notice of an affiliation change, sent as a normal
        # message (see the groupchat case above); Prosody 13 marks a ban's
        # with 301 (taken too). 101 is ours, below.
        if {$fromRoom && $mucX ne ""} {
            set noticeRoom [jid norm $from]
            if {[info exists Rooms($noticeRoom)] && [dict get $Rooms($noticeRoom) joined]
                    && [lsearch -not -exact -all -inline [$self ParseStatusCodes $mucX] 301] eq ""
                    && [$self RoomAffiliationNotice $noticeRoom $mucX $stanza]} {
                return 1
            }
        }

        # Status code 101: affiliation changed while not in room
        if {$fromRoom && $mucX ne ""} {
            set codes [$self ParseStatusCodes $mucX]
            if {101 in $codes} {
                set roomJid [jid norm [jid bare $from]]
                # Sent while we are out of the room, so a room we know
                # (bookmarked) vouches for itself where a joined one would.
                # A roster contact is a person, not a room: its status
                # 101 tells nothing of our affiliation anywhere, and the
                # message is the message module's.
                if {![$client message IsKnownRoom $roomJid]} {
                    if {[$self Stranger $from $stanza]} { return 1 }
                    if {![catch {$client roster subscription -jid $roomJid} sub]
                            && $sub in {to from both}} { return 0 }
                }
                set itemAffil [xsearch $mucX item -get @affiliation]
                set itemJid [xsearch $mucX item -get @jid]
                $self NoteAffiliation $roomJid $itemJid $itemAffil
                $self emit muc <AffiliationChanged> \
                    -jid $roomJid -target $itemJid -affiliation $itemAffil
                # Outcast while out of the room: banned from it.
                if {$itemAffil eq "outcast" && [$self IsOwn $itemJid]} {
                    $self RoomGone $roomJid banned
                }
                return 1
            }
        }

        return 0
    }

    # The stranger rule (message.tcl StrangerBlocked, MEDIA.md §5.4) for
    # what this module claims outside a joined room -- invitations,
    # declines, voice requests, an affiliation change while out: 1, and
    # told once as message <Blocked>, when $from is a party the rule
    # drops. Our own copies (a carbon of an invitation we sent) pass.
    method Stranger {from stanza} {
        if {![$self StrangerFrom $from $stanza]} { return 0 }
        set bare [if {[jid valid $from]} {jid norm [jid bare $from]} else {string cat $from}]
        jlog debug "muc: $bare dropped by the stranger rule"
        $client emit message <Blocked> -from $bare -reason stranger
        return 1
    }

    # Whether a mediated invitation from $from, the room's bare JID, may
    # pass: a room we know (joined, joining or bookmarked) or one the
    # stranger rule admits.
    method RoomKnownOrAdmitted {from stanza} {
        if {[$client message IsKnownRoom [jid norm $from]]} { return 1 }
        return [expr {![$self StrangerFrom $from $stanza]}]
    }

    # Whether $jid (as a mediated invitation names it) is a roster contact.
    method IsContact {jid} {
        if {$jid eq "" || ![jid valid $jid]} { return 0 }
        set bare [jid norm [jid bare $jid]]
        if {[catch {$client roster subscription -jid $bare} sub]} { return 0 }
        expr {$sub in {to from both}}
    }

    # Whether $inviter, as a mediated invitation from $from names it, is an
    # occupant JID of that very room (room/nick).
    method NamesOccupant {from inviter} {
        if {$inviter eq "" || ![jid valid $inviter] || [jid resource $inviter] eq ""} {
            return 0
        }
        expr {[jid norm [jid bare $inviter]] eq [jid norm $from]}
    }

    # Whether $room, one we do not know, has a request standing: an
    # invitation of it in room?join neither accepted nor declined.
    method RequestPending {room} {
        if {[catch {$client message messagestore pendingInvite ${room}?join} p]} { return 0 }
        return $p
    }

    # Ask $room, which sent a mediated invitation naming a contact, for its
    # disco#info: a conference identity makes it an <Invite> with -request
    # 1 (its service's when the room is item-not-found: OnInviteVetted),
    # anything else (an error, no answer, a user's account) a <Blocked>,
    # or, with $tell 0 (an inviter named by occupant JID), nothing. More
    # invitations while it is asked are the same one ($stanza "" is none
    # live: ArchivedInvite's question).
    method VetInvite {room stanza mucX {tell 1}} {
        if {[info exists InviteVetting($room)]} {
            if {$stanza ne "" && [dict get $InviteVetting($room) stanza] eq ""} {
                dict set InviteVetting($room) stanza $stanza
                dict set InviteVetting($room) mucX $mucX
                dict set InviteVetting($room) tell $tell
            } else {
                jlog debug "muc: invitation from $room while it is being asked: merged"
            }
            return
        }
        set InviteVetting($room) [dict create stanza $stanza mucX $mucX tell $tell archived "" ask 0 lost 0]
        $self AskInviting $room
    }

    method AskInviting {room} {
        dict incr InviteVetting($room) ask
        dict set InviteVetting($room) lost 0
        $client iq request -type get -to $room \
            -payload [j query -ns http://jabber.org/protocol/disco#info] \
            -command [mymethod OnInviteVetted $room [dict get $InviteVetting($room) ask] 0]
    }

    # A question the stream took with it is no answer of the room's: each is
    # asked again on a fresh stream, and on a resumed one those that ended
    # meanwhile.
    method AskInvitingAgain {all} {
        foreach room [array names InviteVetting] {
            if {$all || [dict get $InviteVetting($room) lost]} { $self AskInviting $room }
        }
    }

    # A room that hides itself from strangers (a private MUX one, inviting
    # for a member who may not make us one) answers item-not-found: its
    # service is asked then, and the word of a conference service (or a MUX
    # one, whatever it calls itself) is enough, no user having an address
    # there.
    method OnInviteVetted {room ask service answer} {
        if {![info exists InviteVetting($room)] || [dict get $InviteVetting($room) ask] != $ask} return
        if {[xsearch $answer -get @type] eq "error"
                && [dict get [stanza_error $answer] condition] eq "remote-server-timeout"
                && ([catch {$client conn connected_since} since] || $since == 0)} {
            dict set InviteVetting($room) lost 1
            return
        }
        if {!$service && [xsearch $answer -get @type] eq "error"
                && [dict get [stanza_error $answer] condition] eq "item-not-found"} {
            $client iq request -type get -to [jid domain $room] \
                -payload [j query -ns http://jabber.org/protocol/disco#info] \
                -command [mymethod OnInviteVetted $room $ask 1]
            return
        }
        set v $InviteVetting($room)
        unset InviteVetting($room)
        set conference 0
        if {[xsearch $answer -get @type] eq "result"} {
            foreach i [xsearch $answer query -ns http://jabber.org/protocol/disco#info identity] {
                if {[xsearch $i -get @category] eq "conference"} { set conference 1 }
            }
            if {$service && "https://ns.another.im/mux/0" in [xsearch $answer query feature -gather @var]} {
                set conference 1
            }
        }
        if {!$conference} {
            jlog debug "muc: $room is no room; its invitation dropped"
            if {[dict get $v stanza] ne "" && [dict get $v tell]} {
                $client emit message <Blocked> -from $room -reason stranger
            }
            return
        }
        if {[$self RequestPending $room]} {
            jlog debug "muc: invitation from $room merged into its pending request"
            return
        }
        if {[dict get $v stanza] ne ""} {
            $self OnInvite [dict get $v stanza] [dict get $v mucX] 1
            return
        }
        # The archive's (ArchivedInvite): filed as the catch-up files a
        # known room's, history, so it rings nothing; the row is the request.
        set ArchiveVetted($room) 1
        try {
            $client message FileVettedInvites [list [dict get $v archived]]
        } finally {
            unset -nocomplain ArchiveVetted($room)
        }
    }

    # A relayed invitation the account archive kept while we
    # were away, from a room we neither know nor admit (message.tcl
    # CatchupPage), where live would have asked the room (one naming a
    # contact, or the room's own occupant): 1 when it is taken here -- the
    # room asked as live asks it (VetInvite, from the archive never told
    # as <Blocked>), or merged into the request the room already has, the
    # newest of a burst kept -- 0 when it meets the stranger rule. $resultNode
    # is the archive's <result/>, filed once the room answers as a conference.
    method ArchivedInvite {from msgNode resultNode} {
        if {![jid valid $from] || [jid resource $from] ne ""
                || [xsearch $msgNode -get @type] ni {"" normal}} { return 0 }
        set mucX [lindex [xsearch $msgNode x -ns http://jabber.org/protocol/muc#user] 0]
        set inviteNode [lindex [xsearch $mucX invite] 0]
        if {$inviteNode eq ""} { return 0 }
        set inviter [xsearch $inviteNode -get @from]
        if {![$self IsContact $inviter] && ![$self NamesOccupant $from $inviter]} { return 0 }
        set room [jid norm $from]
        if {[$self RequestPending $room]} {
            jlog debug "muc: archived invitation from $room merged into its pending request"
            return 1
        }
        if {![info exists InviteVetting($room)]} { $self VetInvite $room "" "" 0 }
        dict set InviteVetting($room) archived $resultNode
        return 1
    }

    # Whether $from's archived invitation is being filed now that the room
    # answered as a conference (OnInviteVetted).
    method ArchiveVetted {from} {
        expr {[jid valid $from] && [info exists ArchiveVetted([jid norm [jid bare $from]])]}
    }

    # Whether $from is one of our own resources (or our bare JID).
    method IsOwn {from} {
        expr {[jid valid $from]
              && [jid matches-bare [jid norm [jid bare $from]] [$client cget -jid]]}
    }

    # The same verdict, untold.
    method StrangerFrom {from stanza} {
        if {![jid valid $from]} { return 1 }
        set bare [jid norm [jid bare $from]]
        if {[jid matches-bare $bare [$client cget -jid]]} { return 0 }
        tacky_stranger $client $bare $stanza
    }

    # A configuration change the room told with status codes (XEP-0045
    # 10.2.1): told as <ConfigChanged>. 104 (a configuration change) and
    # 170-174 (logging, anonymity) change what the room is, so a joined one
    # is asked again; 104 may be a new avatar (XEP-0486): the answer's
    # muc#roominfo_avatarhash says, or the vCard does. A subscribed room's
    # disco#info is asked again on its next event.
    method ConfigChanged {roomJid codes} {
        if {[llength $codes] == 0} return
        set refetch 0
        foreach c $codes {
            if {$c == 104 || ($c >= 170 && $c <= 174)} { set refetch 1 }
        }
        if {$refetch && [info exists SubRooms($roomJid)]} {
            # One followed alone, open until now, waits as a joined one does
            # (below; since 1.5-rc3).
            if {![info exists Rooms($roomJid)]} { $self NoteChanged $roomJid }
            dict set SubRooms($roomJid) asked 0
            $self SubRoom $roomJid
        }
        if {$refetch && [info exists Rooms($roomJid)]} {
            if {104 in $codes} {
                dict set Rooms($roomJid) locked 0
                dict set Rooms($roomJid) avatarCheck 1
            }
            # An open room may be a private one now: a line waits for what
            # it says of itself (LineGate; since 1.5.0-rc2), one the host
            # writes on the event too.
            if {[llength [$self RoomReasons $roomJid]]} { dict set Rooms($roomJid) infoWait 1 }
            $self NoteChanged $roomJid
            $self FetchRoomInfo $roomJid
        }
        $self emit muc <ConfigChanged> -jid $roomJid -codes $codes
    }

    method OnSubjectMessage {roomJid nick subjectText} {
        if {[info exists Rooms($roomJid)]} {
            dict set Rooms($roomJid) subject $subjectText
        }
        # A subscribed room's, for after we leave it.
        if {[info exists SubRooms($roomJid)]} {
            dict set SubRooms($roomJid) subject $subjectText
        }
        $self emit muc <Subject> -jid $roomJid -nick $nick -subject $subjectText
    }

    # 1 when $mucX of the room's own message names someone's new
    # affiliation (<item jid=... affiliation=.../>), told as
    # <AffiliationChanged>.
    method RoomAffiliationNotice {roomJid mucX {stanza ""}} {
        set item [lindex [xsearch $mucX item] 0]
        if {$item eq ""} { return 0 }
        set target [xsearch $item -get @jid]
        set affil [xsearch $item -get @affiliation]
        if {$target eq "" || ![jid valid $target]
                || $affil ni {owner admin member none outcast}} { return 0 }
        set real [jid norm [jid bare $target]]
        set prior [$self PriorClass $roomJid $real]
        $self NoteAffiliation $roomJid $target $affil
        $self AffiliationMembership $roomJid [xsearch $item -get @nick] $real $prior $affil \
            $stanza [xsearch $item actor -get @nick]
        $self emit muc <AffiliationChanged> \
            -jid $roomJid -target [jid norm [jid bare $target]] -affiliation $affil
        return 1
    }

    # -- membership notices (since 1.3.0) ---------------------------------
    #
    # In a members-only room that is no gateway's (a broadcast channel, a
    # Telegram group: its network tells these itself), a change in who
    # belongs is a notice row in the room's chat (content type
    # `muc_membership`, kind joined|left|removed|banned|renamed, nick, jid,
    # new_nick, name): someone given an affiliation (joined), one taken
    # away (left: 321, or the room's affiliation notice naming none), a kick
    # (removed: 307), a ban (banned: 301, or outcast), a new nick (renamed:
    # 303). Only what the room tells as it happens, while we are in it or
    # subscribed to it (MUC/Sub): never a join's or a rejoin's presences,
    # which carry no such codes and whose affiliations are first seen, and
    # never about ourselves. Plain comings and goings are no notice.
    #
    # Kept per account (module state muc_membership, by room): each
    # person's last class told (in, out, outcast) and its stamp, so a change
    # told again -- a MUC/Sub event after a reconnect, the room's notice and
    # a presence for one change -- is filed once, across restarts. A notice
    # is never unread, notified or the chat's preview (messagestore: a row
    # with a notice).
    typevariable MembershipKeep 500
    typevariable MembershipEchoUs 10000000
    # room -> {who {class C ts T}}, read once
    variable MembershipOf -array {}
    # {room change who} -> microseconds told, for an echo within
    # MembershipEchoUs
    variable MembershipRecent {}

    method MembershipNotices {roomJid} {
        if {[info exists Hidden($roomJid)]} { return 0 }
        # A gateway's room (https://ns.another.im/room/1, any kind) is told by its
        # network's own service messages (a Telegram "joined"), never twice.
        if {[$self KindOf $roomJid] ne ""} { return 0 }
        # A MUX room tells who joined, left or took another nick itself
        # (MuxMembership), for the whole room, in its lobby: neither its
        # lobby nor another of its channels files them twice from the
        # affiliations and presences of its XEP-0045 face.
        if {[$client has mux] && ![catch {$client mux ChannelOf $roomJid} ch] && $ch ne ""} {
            return 0
        }
        return [dict get [$self PrivacyOf $roomJid] members_only]
    }

    proc MemberClass {affil} {
        switch -- $affil {
            owner - admin - member { return in }
            none { return out }
            outcast { return outcast }
        }
        return ""
    }

    method MembershipState {roomJid} {
        if {![info exists MembershipOf($roomJid)]} {
            set v ""
            catch {set v [[$client store] module_get_text [$client account_id] \
                muc_membership [list $roomJid]]}
            if {[catch {dict size $v}]} { set v "" }
            set MembershipOf($roomJid) $v
        }
        return $MembershipOf($roomJid)
    }

    method KeepMembership {roomJid who class ts} {
        set state [$self MembershipState $roomJid]
        dict set state $who [dict create class $class ts $ts]
        if {[dict size $state] > $MembershipKeep} {
            set rows [lsort -integer -index 1 [lmap {k v} $state {
                list $k [dict get $v ts]
            }]]
            foreach r [lrange $rows 0 end-$MembershipKeep] {
                dict unset state [lindex $r 0]
            }
        }
        set MembershipOf($roomJid) $state
        catch {[$client store] commit [list [::tacky::core::storage::op_module_put_text \
            [$client account_id] muc_membership [list $roomJid] $state]]}
    }

    # The class $real (or nick) had before this change, as far as it is
    # known: the room's member list where it is whole, else what was last
    # told; "" when nothing says.
    method PriorClass {roomJid who} {
        set list [$self MemberList $roomJid]
        if {[string first "nick:" $who] != 0 && [dict exists [dict get $list members] $who]} {
            return in
        }
        set state [$self MembershipState $roomJid]
        if {[dict exists $state $who]} { return [dict get $state $who class] }
        if {[dict get $list list] eq "complete"} { return out }
        return ""
    }

    # File a notice of $change about $nick ($real its bare JID, "" when the
    # room does not say). -class is the class it leaves them in (joined,
    # left, banned), -stanza the stanza that told it (its XEP-0203 stamp
    # dates the row), -new_nick as the room said; -actor (the nick that did
    # it) is not kept.
    method Membership {roomJid change nick real args} {
        array set opts {-class "" -stanza "" -new_nick "" -actor ""}
        array set opts $args
        if {![$self MembershipNotices $roomJid]} return
        if {$real ne ""} {
            if {[catch {jid norm [jid bare $real]} real]} { set real "" }
        }
        if {$real ne "" && [$self IsOwn $real]} return
        if {$real eq "" && $nick eq ""} return
        set who [if {$real ne ""} {string cat $real} else {string cat "nick:$nick"}]
        set now [tacky::clock microseconds]
        set ts $now
        if {$opts(-stanza) ne ""} {
            set st [ParseTimestamp [xsearch $opts(-stanza) delay -ns urn:xmpp:delay -get @stamp]]
            # A room we are in tells changes as they happen: a delayed one
            # there is its history replayed at a join.
            if {$st ne "" && [info exists Rooms($roomJid)]} return
            if {$st ne "" && $st < $now} { set ts $st }
        }
        # One change told twice at once (a presence and the room's notice,
        # a joined room's presence and its MUC/Sub event).
        set key [list $roomJid $change $who]
        set recent {}
        foreach {k t} $MembershipRecent {
            if {$now - $t < $MembershipEchoUs} { lappend recent $k $t }
        }
        set MembershipRecent $recent
        if {[dict exists $MembershipRecent $key]} return
        set state [$self MembershipState $roomJid]
        set last [expr {[dict exists $state $who] ? [dict get $state $who] : ""}]
        if {$last ne "" && $ts < $now && $ts <= [dict get $last ts]} return
        if {$opts(-class) ne ""} {
            if {$last ne "" && [dict get $last class] eq $opts(-class)} return
            $self KeepMembership $roomJid $who $opts(-class) $ts
        } elseif {$change in {removed}} {
            $self KeepMembership $roomJid $who \
                [expr {$last eq "" ? "in" : [dict get $last class]}] $ts
        }
        # A later change of theirs ends the echo window of the one before:
        # joined, left and joined again are three.
        foreach k [dict keys $MembershipRecent] {
            if {[lindex $k 0] eq $roomJid && [lindex $k 2] eq $who} {
                dict unset MembershipRecent $k
            }
        }
        dict set MembershipRecent $key $now
        set notice [dict create type muc_membership kind $change nick $nick jid $real]
        if {$opts(-new_nick) ne ""} { dict set notice new_nick $opts(-new_nick) }
        # What to call them, as the members' list does (AbsentName: the
        # roster's name first): a room's affiliation notice names a JID
        # alone, and its English line read "bob@example.com joined".
        set name [$self AbsentName $real $nick]
        if {$name ne ""} { dict set notice name $name }
        set chat ${roomJid}?join
        set msg [dict create timestamp $ts chat_jid $chat \
            from_jid "" body "" server_status "" notice $notice]
        if {[catch {dict get [$client message messagestore store [list $msg]] inserted} inserted]} {
            jlog warn "$roomJid: a membership notice could not be filed: $inserted"
            return
        }
        if {![llength $inserted]} return
        $client emit message <New> -jid $chat \
            -message [lindex [$client message messagestore get ids $chat $inserted] 0]
    }

    # A change of affiliation, from what it was ($prior class) to $affil:
    # the notice it is, if any.
    method AffiliationMembership {roomJid nick real prior affil stanza {actor ""}} {
        set class [MemberClass $affil]
        if {$class eq "" || $class eq $prior} return
        switch -- $class {
            in { set change joined }
            out {
                # Out of what they were never in is no change.
                if {$prior ni {in ""}} return
                set change left
            }
            outcast { set change banned }
        }
        $self Membership $roomJid $change $nick $real -class $class \
            -stanza $stanza -actor $actor
    }

    # Another occupant's unavailable presence with its codes ($occupant as
    # ParseItem read it), in a room we are in or subscribed to.
    method UnavailableMembership {roomJid nick occupant codes mucX stanza} {
        set real [$self OccupantRealJid $occupant]
        set actor [xsearch $mucX item actor -get @nick]
        if {303 in $codes} {
            set newNick [xsearch $mucX item -get @nick]
            if {$newNick ne "" && $newNick ne $nick} {
                $self Membership $roomJid renamed $nick $real -new_nick $newNick -stanza $stanza
            }
        } elseif {301 in $codes || [dict get $occupant affiliation] eq "outcast"} {
            $self Membership $roomJid banned $nick $real -class outcast -stanza $stanza -actor $actor
        } elseif {307 in $codes && 333 ni $codes} {
            $self Membership $roomJid removed $nick $real -stanza $stanza -actor $actor
        } elseif {321 in $codes} {
            $self Membership $roomJid left $nick $real -class out -stanza $stanza -actor $actor
        }
    }

    # -- a MUX room's membership events (since 1.3.0-rc4) -------------------
    #
    # A MUX room (mux.tcl IsMuxRoom: its disco#info advertises
    # https://ns.another.im/mux/0 and names the JID its own room) keeps
    # who joined, left or took another nick as a groupchat message in its
    # lobby's archive, from the member's occupant JID, with no body and
    # an <event xmlns='https://ns.another.im/mux/0' type='joined|left|nick'/>
    # (the service's members.tcl; `nick` carries the old one in
    # <previous/>), sent live on MUC/Sub's system node and to the lobby's
    # occupants. The service refuses that element in any member's stanza
    # (its FORBIDDEN_NS), so in a MUX room's own chat it is the service's
    # word; anywhere else, or beside a body, it is a member's message and
    # nothing of the kind. The membership notice it makes (muc_membership,
    # joined, left or renamed) is a row with the event's stanza-id, so the
    # live copy and the archive's are one. Our own is none: the host shows
    # our own join its own way.
    #
    # Answers "" for a stanza that is no such event, {own 1} for one of
    # ours, else the notice dict.
    method MuxMembership {roomJid stanza} {
        # Asked of every room message (message.tcl ParseMessage): the
        # cheap refusals first.
        if {[HasBody $stanza]} { return "" }
        set ev [xsearch $stanza event -ns https://ns.another.im/mux/0]
        if {[llength $ev] != 1} { return "" }
        set ev [lindex $ev 0]
        if {![$client has mux] || [xsearch $stanza -get @type] ne "groupchat"} { return "" }
        if {[catch {jid norm [jid bare $roomJid]} roomJid]} { return "" }
        set from [xsearch $stanza -get @from]
        if {![jid valid $from] || [jid norm [jid bare $from]] ne $roomJid} { return "" }
        set nick [jid resource $from]
        if {$nick eq ""} { return "" }
        if {[catch {$client mux IsMuxRoom $roomJid} mux] || !$mux} { return "" }
        switch -- [xsearch $ev -get @type] {
            joined { set kind joined }
            left { set kind left }
            nick { set kind renamed }
            default { return "" }
        }
        set occ [xsearch $stanza occupant-id -ns urn:xmpp:occupant-id:0 -get @id]
        set real [$self SenderRealJid $roomJid $nick $occ]
        if {$occ ne ""} {
            set mine {}
            catch {lappend mine [$client mux OwnOccupantId $roomJid]}
            catch {lappend mine [$self my_occupant_id -jid $roomJid]}
            if {$occ in $mine} { return [dict create own 1] }
        }
        if {$real ne "" && [$self IsOwn $real]} { return [dict create own 1] }
        if {$kind eq "renamed"} {
            # The member's occupant JID is the new nick; the old one is
            # the service's <previous/>. Named by the nicks alone.
            set old [string trim [xsearch $ev previous -ns https://ns.another.im/mux/0 -get body]]
            if {$old eq "" || $old eq $nick} { return "" }
            return [dict create type muc_membership kind renamed nick $old jid $real new_nick $nick]
        }
        set notice [dict create type muc_membership kind $kind nick $nick jid $real]
        set name [$self AbsentName $real $nick]
        if {$name ne ""} { dict set notice name $name }
        return $notice
    }

    # A room's message as it reads, itself when nothing seals it, "" for one
    # with nothing to show.
    method OpenRoomMessage {roomJid stanza} {
        # A Matrix room's event (matrix.tcl).
        if {[$client has matrix]} {
            set stanza [$client matrix decryptRoom $roomJid $stanza]
            if {$stanza eq ""} { return "" }
        }
        # A carrier's message (message.tcl "Carriers").
        foreach mod [$client message carriers] {
            set stanza [$client $mod decryptRoom $roomJid $stanza]
            if {$stanza eq ""} { return "" }
        }
        # OMEMO (XEP-0384 §5.7): the message is read as its sender's, whom
        # the room names; what is taken in is the plaintext, or nothing.
        $client omemo decryptRoomMessage $roomJid $stanza
    }

    # Who $nick is, bare, where the room shows it; "" else.
    method RealBare {roomJid nick} {
        set real [$self RealJid $roomJid $nick]
        if {$real ne ""} { jid norm [jid bare $real] }
    }

    method OnGroupchatMessage {roomJid nick stanza} {
        if {![info exists Rooms($roomJid)]} { return }
        # A hidden room's traffic is none of the store's.
        if {[info exists Hidden($roomJid)]} return
        # Opened, or nothing; one whose opener fails is filed unopened
        # (message Unopened).
        if {[catch {$self OpenRoomMessage $roomJid $stanza} opened opts]} {
            set opened [$client message Unopened $stanza $opened $opts [$self RealBare $roomJid $nick]]
        }
        set stanza $opened
        if {$stanza eq ""} return
        # Only an occupant-id the room vouches for is one (TrustsOccupantId);
        # message.tcl's resolveSender reads it the same way.
        set myOcc ""
        set occ ""
        if {[$self TrustsOccupantId $roomJid]} {
            set myOcc [dict get $Rooms($roomJid) myOccupantId]
            set occ [$client message OccupantIdOf $stanza]
        }
        # Fail closed: with an occupant-id on the stanza but none captured for
        # ourselves, nick equality would let another occupant take our nick and
        # forge a first-person message.
        # Without one, by our nick -- unique among those present, so a live
        # message from it is ours; the history replayed on join (delayed)
        # may be whoever held the nick before us, and is ours only when it
        # names a send of ours (message NickIsOurs).
        # Between the two, a live message from an occupant whose real JID
        # the room shows is ours when that JID is: our other device under a
        # nick of its own, in a room that stamps no ids or before ours is
        # known (OwnByRealJid).
        # An id the room paired with our own JID is ours as well: the one
        # it gave us before it changed everybody's (SameOccupant).
        set byJid [$self OwnByRealJid $roomJid $nick $stanza]
        if {$occ ne "" && [$self OccupantIsMe $roomJid $occ]} {
            set isOwn 1
        } elseif {$occ ne "" && $myOcc ne ""} {
            set isOwn [expr {$occ eq $myOcc}]
        } elseif {$byJid ne ""} {
            set isOwn $byJid
        } elseif {$occ ne ""} {
            set isOwn 0
        } else {
            set isOwn [expr {$nick eq [dict get $Rooms($roomJid) nick]
                && [$client message NickIsOurs ${roomJid}?join $stanza]}]
        }
        # A carrier's says itself that it is another's (message.tcl).
        if {[dict getdef $stanza carrier_author ""] ne ""} {
            $client message ingestLive ${roomJid}?join $stanza 0
            return
        }
        $client message ingestLive ${roomJid}?join $stanza $isOwn
        # One with an occupant id that could not be told ours yet (the
        # room's answer, or our id, not in): held until they are.
        if {!$isOwn && ($occ eq "" || $myOcc eq "")} {
            catch {$client message RoomCopyOwnOrHold ${roomJid}?join $stanza}
        }
    }

    # Whether a room's message from $nick is ours by the real JID the room
    # shows for the occupant under that nick now (its presence's <item
    # jid/>, the room's word, never the sender's): 1 when that JID's bare is
    # our account's, 0 when it is another's, "" when the room shows none
    # or the message is history -- a join's replay (<delay/>) or the
    # archive's, which may be from whoever held the nick before.
    method OwnByRealJid {roomJid nick stanza} {
        if {[dict getdef $stanza archived 0]
                || [llength [xsearch $stanza delay -ns urn:xmpp:delay]]} { return "" }
        set real [$self RealJid $roomJid $nick]
        if {$real eq ""} { return "" }
        expr {[jid norm [jid bare $real]] eq [jid norm [jid bare [$client cget -jid]]]}
    }

    method OnPrivateMessage {roomJid nick stanza} {
        if {[info exists Hidden($roomJid)]} return
        # The person's chat, which may be under a nick they held before
        # (message PmChatOf).
        $client message ingestLive [$client message PmChatOf $roomJid $nick $stanza] $stanza
    }

    # $request 1: from a room we do not know, passed on the contact it
    # names (an unchecked name) and its saying it is a room; the host shows
    # it as a request rather than acting on it.
    method OnInvite {stanza mucX request} {
        set roomJid [jid norm [jid bare [xsearch $stanza -get @from]]]
        set inviteNode [lindex [xsearch $mucX invite] 0]
        set inviterJid [xsearch $inviteNode -get @from]
        set reason [xsearch $inviteNode reason -get body]
        set password [xsearch $mucX password -get body]

        set continueThread [xsearch $inviteNode continue -get @thread]

        $self emit muc <Invite> \
            -jid $roomJid -from $inviterJid -reason $reason \
            -password $password -continue $continueThread -request $request
        # And kept, in the room's chat, as the message the user answers
        # (message.tcl, "Invites"; accept_invite / decline_invite).
        $client message ingestLive ${roomJid}?join $stanza
    }

    # XEP-0249: <x jid='...' password='...' reason='...' continue='true'
    # thread='...'/>, all as attributes -- unlike the mediated form, which
    # nests <reason/> and <password/> as children of <invite/>.
    method OnDirectInvite {stanza xNode} {
        # The room is the inviter's word: a room's bare JID, or no invite.
        set rawRoom [xsearch $xNode -get @jid]
        if {[catch {::tacky::InvitedRoom $rawRoom} roomJid] || [jid resource $rawRoom] ne ""
                || [jid username $roomJid] eq ""} {
            jlog debug "muc: direct invite with no room JID (\"$rawRoom\") dropped"
            return
        }
        set inviterJid [xsearch $stanza -get @from]
        set reason [xsearch $xNode -get @reason]
        set password [xsearch $xNode -get @password]
        set continueFlag [xsearch $xNode -get @continue]
        set thread [xsearch $xNode -get @thread]
        set continueThread [if {$continueFlag in {true 1}} {string cat $thread}]

        $self emit muc <Invite> \
            -jid $roomJid -from $inviterJid -reason $reason \
            -password $password -continue $continueThread -request 0
        # And kept as the inviter's message, in their chat (a room
        # occupant's: the private chat with them).
        $client message ingestLive [$client message PeerChat $inviterJid $stanza] $stanza
    }

    method OnDecline {stanza mucX} {
        set roomJid [jid norm [jid bare [xsearch $stanza -get @from]]]
        set declineNode [lindex [xsearch $mucX decline] 0]
        set declinerJid [xsearch $declineNode -get @from]
        set reason [xsearch $declineNode reason -get body]

        $self emit muc <Decline> \
            -jid $roomJid -from $declinerJid -reason $reason
    }

    method OnVoiceRequest {stanza xdataNode} {
        set roomJid [jid norm [jid bare [xsearch $stanza -get @from]]]
        set reqJid [xsearch $xdataNode field @var muc#jid value -get body]
        set reqNick [xsearch $xdataNode field @var muc#roomnick value -get body]

        $self emit muc <VoiceRequest> \
            -jid $roomJid -from $reqJid -nick $reqNick \
            -form [::tacky::forms::parse $xdataNode]
    }

    # =====================================================================
    # Internal: IQ result handlers
    # =====================================================================

    # Our own affiliation change taken: the member list has it on the
    # room's result alone. A room tells its occupants when someone not in
    # it gains or loses an affiliation only as it chooses (XEP-0045 9.3-9.8;
    # Openfire 5.1 and MongooseIM 6.10 tell no one), and a private room's
    # readers must not wait for that: a member the list missed is one an
    # OMEMO room message is not encrypted to.
    method OnAffiliationSet {roomJid target affil command onerror stanza} {
        if {[xsearch $stanza -get @type] eq "result"
                && $affil in {owner admin member none outcast}} {
            $self NoteAffiliation $roomJid $target $affil
        }
        $self OnActionResult $command $onerror $stanza
    }

    # Result handler for every change asked of a room (kick/ban/role/
    # affiliation, the owner's configuration, instant creation and
    # destruction, a registration). On an error stanza it hands -onerror a
    # ready message; success answers -command with "".
    method OnActionResult {command onerror stanza} {
        if {[$self ReportActionError $onerror $stanza]} return
        if {$command ne ""} {
            {*}$command ""
        }
    }

    # The first submit of the owner's form of a room we made (201) decides
    # what the room is, on a MUX service whether its lobby is encrypted
    # (mux-0 4.3): the lines written from here on wait for the answer and
    # the disco#info after it (LineGate). One sent before the 201 was read
    # counts too: the service takes them in order. A later submit counts
    # when its FORM makes the room a private one (MakesPrivate): a line
    # written then went out in the clear by what the room was before (since
    # 1.5.0-rc2).
    method SubmitOut {roomJid {form ""}} {
        if {![info exists Rooms($roomJid)] || [info exists Hidden($roomJid)]
                || ([dict get $Rooms($roomJid) joined] && ![dict get $Rooms($roomJid) locked]
                    && ![$self MakesPrivate $roomJid $form])} return
        dict set Rooms($roomJid) submitPrivate [$self MakesPrivate $roomJid $form]
        dict set Rooms($roomJid) submitOut 1
        dict set Rooms($roomJid) infoWait 1
    }

    # Whether the owner's FORM makes the room members-only with its
    # addresses shown, which it is not by what it says now. A field the form
    # does not name stays as the room has it.
    method MakesPrivate {roomJid form} {
        set was [$self PrivacyOf $roomJid]
        set members [dict get $was members_only]
        set shown [dict get $was non_anonymous]
        if {$members && $shown} { return 0 }
        foreach f [dict getdef $form fields {}] {
            set v [dict getdef $f value ""]
            switch -- [dict getdef $f var ""] {
                muc#roomconfig_membersonly { set members [expr {[lindex $v 0] in {1 true}}] }
                muc#roomconfig_whois { set shown [expr {[lindex $v 0] eq "anyone"}] }
            }
        }
        expr {$members && $shown}
    }

    # A configuration or an instant creation went through: what the room
    # is has changed (or, for a room just created, can now be asked).
    # A room left and joined again since the submit is another one: its own
    # submit is what its lines wait for, and stays out.
    method OnOwnerResult {roomJid before command onerror stanza} {
        set same [expr {[info exists Rooms($roomJid)] && [dict get $Rooms($roomJid) serial] eq $before}]
        set ok [expr {[xsearch $stanza -get @type] ne "error"}]
        if {$same} {
            dict set Rooms($roomJid) submitOut 0
            if {$ok} { dict set Rooms($roomJid) locked 0 }
            if {$ok && [dict getdef $Rooms($roomJid) submitPrivate 0]} { $self NoteChanged $roomJid }
            dict set Rooms($roomJid) submitPrivate 0
        }
        if {$ok} {
            $self FetchRoomInfo $roomJid
        } elseif {$same && ![dict get $Rooms($roomJid) infoPending]} {
            $self InfoSettled $roomJid [dict get $Rooms($roomJid) serial]
        }
        $self OnActionResult $command $onerror $stanza
    }

    # The configuration cancelled. Of a room we made and never configured
    # that is its end (XEP-0045 10.1.3), and a service that says nothing
    # more is asked whether we are still in it (XEP-0410).
    method OnCancelResult {roomJid command onerror stanza} {
        if {[xsearch $stanza -get @type] ne "error" && [info exists Rooms($roomJid)]
                && [dict get $Rooms($roomJid) joined] && [dict get $Rooms($roomJid) locked]
                && ![dict get $Rooms($roomJid) leaving]} {
            $self SelfPing $roomJid
        }
        $self OnActionResult $command $onerror $stanza
    }

    # 1 if $stanza is an error (and $onerror, when set, has been told).
    method ReportActionError {onerror stanza} {
        if {[xsearch $stanza -get @type] ne "error"} { return 0 }
        if {$onerror ne ""} {
            {*}$onerror [$self ActionErrorText \
                [dict get [stanza_error $stanza] condition]]
        }
        return 1
    }

    method ActionErrorText {condition} {
        switch -- $condition {
            forbidden      { return "You do not have permission to do that" }
            not-allowed    { return "The server does not allow that action" }
            not-acceptable { return "The server rejected that action" }
            conflict       { return "That conflicts with the room's current state" }
            item-not-found { return "That participant is no longer in the room" }
            default        { return "The action could not be completed" }
        }
    }

    method OnListResult {command onerror stanza} {
        if {[$self ReportActionError $onerror $stanza]} return
        if {$command eq ""} return

        set items {}
        xsearch $stanza query item -script itemNode {
            set d {}
            foreach attr {jid nick role affiliation} {
                dict set d $attr [xsearch $itemNode -get @$attr]
            }
            set reason [xsearch $itemNode reason -get body]
            if {$reason ne ""} {
                dict set d reason $reason
            }
            lappend items $d
        }
        {*}$command $items
    }

    method OnConfigGetResult {command onerror stanza} {
        if {[$self ReportActionError $onerror $stanza]} return
        if {$command eq ""} return

        set formNode [xsearch $stanza query x -ns jabber:x:data]
        if {[llength $formNode] > 0} {
            {*}$command [::tacky::forms::parse [lindex $formNode 0]]
        } else {
            {*}$command {}
        }
    }

    method OnDiscoverRoomsResult {command onerror stanza} {
        if {[$self ReportActionError $onerror $stanza]} return
        if {$command eq ""} return

        set rooms {}
        xsearch $stanza query item -script itemNode {
            set jid [xsearch $itemNode -get @jid]
            set name [xsearch $itemNode -get @name]
            if {$jid ne ""} {
                set occupants ""
                set formNodes [xsearch $itemNode x -ns jabber:x:data]
                if {[llength $formNodes] > 0} {
                    set form [::tacky::forms::parse [lindex $formNodes 0]]
                    foreach field [dict get $form fields] {
                        if {[dict get $field var] eq "muc#roominfo_occupants"} {
                            set occupants [lindex [dict get $field value] 0]
                            break
                        }
                    }
                }
                if {$occupants eq "" && [regexp {^(.*)\s+\((\d+)\)\s*$} $name -> stripped count]} {
                    set name $stripped
                    set occupants $count
                }
                lappend rooms [dict create jid $jid name $name occupants $occupants]
            }
        }
        {*}$command $rooms
    }

    method OnReservedNickResult {command stanza} {
        if {$command eq ""} return

        set type_ [xsearch $stanza -get @type]
        if {$type_ eq "error"} {
            {*}$command ""
            return
        }

        set nick [xsearch $stanza query identity -get @name]
        {*}$command $nick
    }

    # =====================================================================
    # MUC/Sub (ejabberd, urn:xmpp:mucsub:0): a room we are subscribed to
    # =====================================================================
    # https://docs.ejabberd.im/developer/xmpp-clients-bots/extensions/muc-sub/
    # A subscriber gets the room's messages, subject, presence, affiliation
    # and configuration events without being joined (no presence of ours in
    # the room). The mucsub module subscribes, keeps the subscriptions and
    # unwraps the events; what they say about the room comes to the hooks
    # here, each with the room's bare JID and the inner stanza, whose sender
    # must be the room or one of its occupants. While we are joined the
    # service sends the room's live traffic instead, so a presence that
    # still comes this way then is read as the live one.

    # The mucsub module, asked $args; an error when the client has none.
    # Every call this module and its neighbours make of it goes here.
    method Mucsub {args} {
        $client mucsub {*}$args
    }

    # Whether we are subscribed to $roomJid: the mucsub module's word, 0
    # when there is no such module.
    method Subscribed {roomJid} {
        if {[catch {$self Mucsub subscribed -jid $roomJid} yes]} { return 0 }
        string is true -strict $yes
    }

    # The nick we subscribed to $roomJid with, or "".
    method SubscribedNick {roomJid} {
        if {[catch {$self Mucsub nick -jid $roomJid} nick]} { return "" }
        return $nick
    }

    # The bare JIDs of the rooms we are subscribed to.
    method SubscribedRooms {} {
        if {[catch {$self Mucsub rooms} rooms]} { return {} }
        return $rooms
    }

    # We are out of $roomJid: `destroyed`, `banned` or `kicked`. The mucsub
    # module hears of it when we are subscribed, and decides what becomes of
    # the subscription; what a destroyed room or a ban leaves of the room's
    # subscribed state is dropped here.
    method RoomGone {roomJid reason} {
        if {$reason eq "destroyed"} { $self ForgetPeople $roomJid }
        if {$reason ne "kicked"} { unset -nocomplain SubRooms($roomJid) }
        if {![$self Subscribed $roomJid]} return
        if {[catch {$self Mucsub OnRoomGone $roomJid $reason} err]} {
            jlog warn "muc: mucsub OnRoomGone $roomJid $reason: $err"
        }
    }

    # 1 when an event's inner stanza comes from $room or an occupant of it.
    method FromSubscribed {room stanza} {
        set from [xsearch $stanza -get @from]
        if {[jid valid $from] && [jid norm [jid bare $from]] eq $room} { return 1 }
        jlog debug "muc: a mucsub event of $room from \"$from\" dropped"
        return 0
    }

    # The room's SubRooms entry, made on its first event, and its disco#info,
    # asked once a session as a join asks it: whether the room vouches for
    # occupant ids (TrustsOccupantId) and stanza-ids (message.tcl, through
    # <RoomInfo>).
    method SubRoom {room} {
        if {![info exists SubRooms($room)]} {
            set SubRooms($room) [dict create subject "" occupants {} \
                myOccupantId "" affiliation "" asked 0 members {} \
                info [dict create fetched 0 features {} name "" form {}]]
        }
        if {[dict get $SubRooms($room) asked]} return
        dict set SubRooms($room) asked 1
        set SubInfoPending($room) 1
        $client iq request -type get -to $room \
            -payload [j query -ns http://jabber.org/protocol/disco#info] \
            -command [mymethod OnSubRoomInfo $room]
    }

    method OnSubRoomInfo {room stanza} {
        unset -nocomplain SubInfoPending($room)
        try {
            if {![info exists SubRooms($room)]} return
            set info [$self ParseRoomInfo $room $stanza]
            if {$info eq ""} return
            dict set SubRooms($room) info $info
            set changed [expr {![info exists Rooms($room)] && [info exists Changed($room)]}]
            if {$changed} { unset Changed($room) }
            $self LearnKind $room $info
            $self LearnName $room $info
            catch {$client mux LearnInfo $room $stanza}
            # XEP-0463: a room followed alone is remembered as one that
            # versions its affiliations (MavFollowed), its next join asked.
            if {![info exists Rooms($room)]} {
                $self MavFeature $room [expr {"urn:xmpp:muc:affiliations:1" in [dict get $info features]}]
            }
            # A joined room's own answer has been told already.
            if {[info exists Rooms($room)] && [dict get $Rooms($room) info fetched]} return
            $self emit muc <RoomInfo> -jid $room -info [$self RoomInfoOf $room]
            $self NoteRoomFeatures $room
            # What waited for the room's word goes by it (InfoSettled).
            if {$changed} {
                $self TellHeard $room
                $self AskWaitersAgain $room
                if {[$client has message]} { $client message RoomSaid $room }
            }
        } finally {
            $self ReleaseSubHeld $room
        }
    }

    # A subscribed room's message that came before the room's disco#info
    # answered waits for it: until then the room vouches for no occupant
    # id (TrustsOccupantId), and the first message after a subscription
    # would be filed with none, so its author's correction, reaction or
    # retraction under the id the next one carried would match nobody.
    # $cmd runs once the answer is in, whatever it says (or the
    # stream is gone); 1 when held, 0 when there is nothing to wait for.
    method HoldForSubRoomInfo {room cmd} {
        if {![info exists SubInfoPending($room)]} { return 0 }
        if {[info exists SubHeld($room)] && [llength $SubHeld($room)] >= $SUB_HELD_MAX} {
            return 0
        }
        lappend SubHeld($room) $cmd
        return 1
    }

    method ReleaseSubHeld {room} {
        if {![info exists SubHeld($room)]} return
        set held $SubHeld($room)
        unset SubHeld($room)
        foreach cmd $held {
            if {[catch {uplevel #0 $cmd} err]} {
                jlog warn "muc: a held message of $room: $err"
            }
        }
    }

    # Our occupant id in a subscribed room, off the echo of a send of ours
    # (message.tcl knows the send by its origin-id): what tells our own
    # messages from the room's other ones afterwards, where it vouches for
    # occupant ids (my_occupant_id).
    method NoteSubscribedOccupantId {room occ} {
        if {$occ eq "" || ![info exists SubRooms($room)]} return
        dict set SubRooms($room) myOccupantId $occ
    }

    # The subject node: the room's subject, kept and told as a live
    # change is (<Subject>).
    method OnSubscribedSubject {room stanza} {
        if {[catch {jid norm [jid bare $room]} room]} return
        if {![$self FromSubscribed $room $stanza]} return
        if {[llength [xsearch $stanza subject]] == 0} return
        $self SubRoom $room
        if {[$self ThreadSubject $room $stanza]} return
        set text [xsearch $stanza subject -get body]
        $self OnSubjectMessage $room [jid resource [xsearch $stanza -get @from]] $text
    }

    # A subject-only groupchat message that carries a XEP-0201 <thread/>
    # names that thread (message `threads` title, since 1.4.0), not the
    # room: 1 when it did, 0 for the room's own subject.
    method ThreadSubject {roomJid stanza} {
        set thread [string trim [xsearch $stanza thread -get body]]
        if {$thread eq ""} { return 0 }
        set ts [tacky::clock microseconds]
        catch {$client message LearnThreadTitle $roomJid?join $thread $ts \
            [xsearch $stanza subject -get body]}
        return 1
    }

    # The config node: the room's status codes (XEP-0045 10.2.1), told as
    # <ConfigChanged>, and what the room is asked again. ejabberd sends the
    # room's <destroy/> presence on this node too (not on presence, which
    # a subscription by default leaves out), and it ends the room here as
    # it does there.
    method OnSubscribedConfig {room stanza} {
        if {[catch {jid norm [jid bare $room]} room]} return
        if {![$self FromSubscribed $room $stanza]} return
        set mucX [lindex [xsearch $stanza x -ns http://jabber.org/protocol/muc#user] 0]
        if {$mucX eq ""} return
        $self SubRoom $room
        if {[$self SubscribedDestroy $room $mucX]} return
        $self ConfigChanged $room [$self ParseStatusCodes $mucX]
    }

    # A <destroy/> in an event's muc#user <x/>: the room is gone, told once
    # (<Destroyed>) though it may come on more than one node, and the
    # subscription ends with it (RoomGone). 1 when there was one.
    method SubscribedDestroy {room mucX} {
        set destroy [lindex [xsearch $mucX destroy] 0]
        if {$destroy eq ""} { return 0 }
        if {[info exists DestroyTold($room)] && ![$self Subscribed $room]} { return 1 }
        set altRoom [xsearch $destroy -get @jid]
        set destroyReason [xsearch $destroy reason -get body]
        set DestroyTold($room) 1
        $self emit muc <Destroyed> -jid $room -altRoom $altRoom -reason $destroyReason
        $self RoomGone $room destroyed
        return 1
    }

    # The presence and affiliations nodes: an occupant's presence (from
    # room/nick), someone's affiliation (from the room), the room's end
    # (<destroy/>), or our own removal -- the item naming our JID, or status
    # 110 -- banned (301, or outcast) or kicked (307). Our nick alone does
    # not make it ours: unjoined, we do not hold the nick in the room.
    method OnSubscribedPresence {room stanza} {
        if {[catch {jid norm [jid bare $room]} room]} return
        if {![$self FromSubscribed $room $stanza]} return
        $self MavFollowed $room $stanza
        set isPresence [expr {[dict get $stanza tag] eq "presence"}]
        if {$isPresence && [info exists Rooms($room)] && [dict get $Rooms($room) joined]} {
            # Come as a subscriber's, not an occupant's (HeardAsSubscriber):
            # the room is not heard from as one hears it in the room.
            set heard [$self HeardAt $room]
            $self OnPresence $stanza
            if {$heard ne ""} { set Heard($room) $heard } else { unset -nocomplain Heard($room) }
            return
        }
        set mucX [lindex [xsearch $stanza x -ns http://jabber.org/protocol/muc#user] 0]
        if {$mucX eq ""} return
        $self SubRoom $room
        set nick [jid resource [xsearch $stanza -get @from]]
        set codes [$self ParseStatusCodes $mucX]
        set item [lindex [xsearch $mucX item] 0]
        set itemJid [if {$item ne ""} {xsearch $item -get @jid}]
        set affil [if {$item ne ""} {xsearch $item -get @affiliation}]
        set actor [xsearch $mucX item actor -get @nick]
        set reason [xsearch $mucX item reason -get body]

        if {[$self SubscribedDestroy $room $mucX]} return

        # Ours by 110, or by the item's JID: a ban or an affiliation is the
        # bare JID's, but a kick is one occupant's, and another device of
        # ours joined to the room as itself is put out alone, an occupant
        # like any other -- the subscription is ours under the bare JID.
        set own [expr {$itemJid ne "" && [$self IsOwn $itemJid]}]
        if {$own && 307 in $codes && 301 ni $codes && $affil ne "outcast"
                && [jid resource $itemJid] ne ""} {
            set own 0
        }
        if {110 in $codes || $own} {
            if {301 in $codes || $affil eq "outcast"} {
                $self emit muc <Banned> -jid $room -nick $nick -actor $actor -reason $reason
                $self RoomGone $room banned
            } elseif {307 in $codes && !(333 in $codes)} {
                $self emit muc <Kicked> -jid $room -nick $nick -actor $actor -reason $reason
                $self RoomGone $room kicked
            } elseif {$affil in {owner admin member none}
                    && $affil ne [dict get $SubRooms($room) affiliation]} {
                dict set SubRooms($room) affiliation $affil
                $self emit muc <AffiliationChanged> -jid $room \
                    -target [jid norm [jid bare [$client cget -jid]]] -affiliation $affil
            }
            return
        }

        # From the room itself: an affiliation of someone not in it.
        if {$nick eq ""} {
            $self RoomAffiliationNotice $room $mucX $stanza
            return
        }
        if {!$isPresence} return

        set occupant [$self ParseItem $mucX $nick $stanza]
        if {[xsearch $stanza -get @type] eq "unavailable"} {
            # In place: no local holds the occupants (OnOccupantPresence).
            dict unset SubRooms($room) occupants $nick
            if {307 in $codes && !(333 in $codes)} {
                $self emit muc <Kicked> -jid $room -nick $nick -actor $actor -reason $reason
            }
            if {301 in $codes} {
                $self emit muc <Banned> -jid $room -nick $nick -actor $actor -reason $reason
            }
            $self UnavailableMembership $room $nick $occupant $codes $mucX $stanza
            $self NoteUnavailable $room $occupant
            $self emit muc <Unavailable> -jid $room -nick $nick -reason $reason \
                -codes $codes -occupant [$self Shown $room $occupant]
            return
        }
        set known [dict exists $SubRooms($room) occupants $nick]
        if {!$known && [dict size [dict get $SubRooms($room) occupants]] >= $MaxOccupants} return
        if {$known && [dict get $SubRooms($room) occupants $nick affiliation] ne ""} {
            $self AffiliationMembership $room $nick [$self OccupantRealJid $occupant] \
                [MemberClass [dict get $SubRooms($room) occupants $nick affiliation]] $affil $stanza $actor
        }
        dict set SubRooms($room) occupants $nick $occupant
        $self NoteOccupant $room $occupant
        $self emit muc <Presence> -jid $room -nick $nick \
            -occupant [$self WithCaps $room $occupant]
    }

    # =====================================================================
    # Internal: helpers
    # =====================================================================

    # The occupant_id kept here is the stanza's, vouched for or not; what
    # leaves the module passes Shown, which withholds it unless the room
    # vouches (TrustsOccupantId).
    # -- guests of a MUX channel (the OM round's G2, 2026-11-28) -------------
    #
    # A MUX service marks a guest (an anonymous account, mux guests.tcl) in
    # the item of its presence and of the muc#admin lists with
    # <guest xmlns='https://ns.another.im/mux/0'/>; that marker alone makes
    # a member a guest (a JID that looks anonymous does not). Kept per room
    # by real bare JID (Guests), for omemo: a guest's device is encrypted to
    # without the user's say, and named as a guest's.

    proc IsGuestItem {item} {
        expr {[llength [xsearch $item guest -ns https://ns.another.im/mux/0]] > 0}
    }

    method NoteGuestItem {roomJid mucX} {
        set item [lindex [xsearch $mucX item] 0]
        if {$item eq ""} return
        $self NoteGuest $roomJid [xsearch $item -get @jid] [IsGuestItem $item]
    }

    method NoteGuest {roomJid real guest} {
        if {$real eq "" || [catch {jid norm [jid bare $real]} real] || ![jid valid $real]} return
        if {$guest} {
            dict set Guests($roomJid) $real 1
        } elseif {[info exists Guests($roomJid)]} {
            dict unset Guests($roomJid) $real
        }
    }

    # Whom the room marked guests, as kept (omemo RoomFacts compares it);
    # whether a mark counts is IsGuest's.
    method GuestMarks {roomJid} {
        expr {[info exists Guests($roomJid)] ? [dict keys $Guests($roomJid)] : {}}
    }

    # Whether the room marked $real a guest (NoteGuest). Only a MUX room or
    # channel we hold says so: the mark is MUX's, and any other room could
    # name anyone a guest (the audit of 2026-12-07, H1). The room is asked
    # what it is here rather than when the mark came, as its disco#info may
    # answer after its presences.
    method IsGuest {roomJid real} {
        if {[catch {jid norm $roomJid} roomJid] || [catch {jid norm [jid bare $real]} real]} { return 0 }
        if {![info exists Guests($roomJid)] || ![dict exists $Guests($roomJid) $real]} { return 0 }
        if {[$self MembersHome $roomJid] eq ""} { return 0 }
        if {[catch {$client has mux} m] || !$m} { return 0 }
        expr {(![catch {$client mux IsMuxRoom $roomJid} r] && $r)
            || (![catch {$client mux IsOmemoChannel $roomJid} c] && $c)
            || (![catch {$client mux IsClearChannel $roomJid} c] && $c)}
    }

    # Whether some MUX room or channel we hold marked $real a guest
    # (IsGuest): omemo asks it only to keep a guest's devices from being
    # announced as new ones (DeviceWaits), never for whom it encrypts to.
    method IsGuestInSomeRoom {real} {
        foreach roomJid [array names Guests] {
            if {[$self IsGuest $roomJid $real]} { return 1 }
        }
        return 0
    }

    method ParseItem {mucX nick stanza} {
        set role [xsearch $mucX item -get @role]
        set affiliation [xsearch $mucX item -get @affiliation]
        set jid_ [xsearch $mucX item -get @jid]
        set show [xsearch $stanza show -get body]
        set statusText [xsearch $stanza status -get body]

        return [dict create \
            nick $nick \
            jid $jid_ \
            role $role \
            affiliation $affiliation \
            show $show \
            status $statusText \
            occupant_id [xsearch $stanza occupant-id -ns urn:xmpp:occupant-id:0 -get @id] \
            hats [::tacky::hats::parse $stanza]]
    }

    # An occupant as it leaves the module: its occupant_id only where the
    # room vouches for it.
    method Shown {roomJid occupant} {
        if {![$self TrustsOccupantId $roomJid]} {
            dict set occupant occupant_id ""
        }
        # XEP-0317: hats only from a room that has them; anywhere else a
        # <hats/> is what the occupant put in their own presence.
        set hats [dict getdef $occupant hats {}]
        dict unset occupant hats
        if {[llength $hats] && [$self HasHats $roomJid]} {
            dict set occupant hats [::tacky::hats::wire $hats]
        }
        return $occupant
    }

    # Whether the room advertises XEP-0317 hats (its disco#info answered).
    method HasHats {roomJid} {
        set info [$self InfoOf [jid norm $roomJid]]
        expr {[dict get $info fetched] && "urn:xmpp:hats:0" in [dict get $info features]}
    }

    method ParseStatusCodes {mucX} {
        set codes {}
        xsearch $mucX status -script snode {
            set code [xsearch $snode -get @code]
            if {[regexp {^[0-9]{3}$} $code]} { lappend codes [scan $code %d] }
        }
        return $codes
    }

    # The schema long named the singular (owner, admin, member, outcast)
    # where this took only the plural; both are taken.
    method ListQuerySpec {what} {
        switch -- $what {
            member - members    {return {affiliation member}}
            outcast - outcasts  {return {affiliation outcast}}
            admin - admins      {return {affiliation admin}}
            owner - owners      {return {affiliation owner}}
            moderator - moderators {return {role moderator}}
            participant - participants {return {role participant}}
            visitor - visitors  {return {role visitor}}
            default    {error "Unknown list type: $what"}
        }
    }

    method MyOccupantField {jid field} {
        if {![info exists Rooms($jid)]} {return ""}
        set nick [dict get $Rooms($jid) nick]
        set occs [dict get $Rooms($jid) occupants]
        if {[dict exists $occs $nick]} {
            return [dict get [dict get $occs $nick] $field]
        }
        return ""
    }

    # What the caps WithCaps gives the other occupants of $jid depend on
    # of ourselves: {nick moderator? affiliation}, the affiliation only
    # where it grants anything (admin, owner: OccupantCaps), so a change
    # that leaves every occupant's caps as they were reads as none.
    method CapsStanding {jid} {
        if {![info exists Rooms($jid)]} { return "" }
        set affil [$self MyOccupantField $jid affiliation]
        list [dict get $Rooms($jid) nick] \
            [expr {[$self MyOccupantField $jid role] eq "moderator"}] \
            [expr {$affil in {admin owner} ? $affil : ""}]
    }

    method AffilLevel {affiliation} {
        switch -- $affiliation {
            owner   { return 4 }
            admin   { return 3 }
            member  { return 2 }
            none    { return 1 }
            outcast { return 0 }
            default { return 1 }
        }
    }

    method EmptyCaps {} {
        return {kick 0 ban 0 make_moderator 0 revoke_moderator 0 grant_voice 0 \
            revoke_voice 0 grant_membership 0 revoke_membership 0 \
            make_member 0 make_admin 0 make_owner 0 unsubscribe 0}
    }

    # Moderation actions the current user (myRole/myAffil) may take against one
    # occupant, per XEP-0045 role/affiliation rules. Computed here so the GUI
    # reads flags rather than re-deriving the authorization policy.
    method OccupantCaps {myRole myAffil target} {
        set caps [$self EmptyCaps]
        set targetRole [dict get $target role]
        set targetAffil [dict get $target affiliation]
        set targetJid [dict get $target jid]
        set iModerate [expr {$myRole eq "moderator"}]
        set iAdmin [expr {[$self AffilLevel $myAffil] >= [$self AffilLevel admin]}]

        if {$iModerate && $targetAffil ni {admin owner}} {
            dict set caps kick 1
        }
        if {$iAdmin && [$self AffilLevel $targetAffil] < [$self AffilLevel $myAffil] \
            && $targetJid ne ""} {
            dict set caps ban 1
        }
        if {$iAdmin && $targetRole ne "moderator"} {
            dict set caps make_moderator 1
        }
        # An admin's or owner's moderator role is their affiliation's
        # (XEP-0045 5.1.2): only a lesser moderator can be made a participant.
        if {$iAdmin && $targetRole eq "moderator" && $targetAffil ni {admin owner}} {
            dict set caps revoke_moderator 1
        }
        if {$iModerate && $targetRole eq "visitor"} {
            dict set caps grant_voice 1
        }
        if {$iModerate && $targetRole eq "participant"} {
            dict set caps revoke_voice 1
        }
        if {$iAdmin && $targetAffil eq "none" && $targetJid ne ""} {
            dict set caps grant_membership 1
        }
        if {$iAdmin && $targetAffil eq "member" && $targetJid ne ""} {
            dict set caps revoke_membership 1
        }
        # The owner's lists (XEP-0045 10.4-10.7): admins and owners made
        # and unmade, by bare JID, ourselves aside (WithCaps).
        if {$myAffil eq "owner" && $targetJid ne ""} {
            if {$targetAffil in {admin owner}} { dict set caps make_member 1 }
            if {$targetAffil ne "admin"} { dict set caps make_admin 1 }
            if {$targetAffil ne "owner"} { dict set caps make_owner 1 }
        }
        return $caps
    }

    # What we may do to someone not in the room (an absent person of
    # `people` or `person`): the affiliation caps, as for an occupant, from
    # our own standing in the room while we are in it (nothing from
    # outside it); none of the role caps, which take an occupant; and
    # `unsubscribe` where the room does MUC/Sub, they are subscribed by a
    # JID the room shows us and we moderate it (ejabberd takes a
    # moderator's, admin's or owner's <unsubscribe jid/>).
    method AbsentCaps {roomJid e} {
        set caps [$self EmptyCaps]
        if {![info exists Rooms($roomJid)] || ![dict get $Rooms($roomJid) joined]} {
            return $caps
        }
        set myRole [$self MyOccupantField $roomJid role]
        set myAffil [$self MyOccupantField $roomJid affiliation]
        set real [dict getdef $e jid ""]
        if {$real eq "" || $real eq [lindex [$self Myself $roomJid] 0]} { return $caps }
        set caps [$self OccupantCaps $myRole $myAffil [dict create role none \
            affiliation [dict getdef $e affiliation none] jid $real]]
        foreach k {kick make_moderator revoke_moderator grant_voice revoke_voice} {
            dict set caps $k 0
        }
        if {[dict getdef $e subscribed 0]
                && ($myRole eq "moderator" || $myAffil in {owner admin})
                && "urn:xmpp:mucsub:0" in [dict get [$self InfoOf $roomJid] features]} {
            dict set caps unsubscribe 1
        }
        return $caps
    }

    # Stamp an occupant dict with the current user's caps against it. Self gets
    # no caps (you don't moderate yourself).
    method WithCaps {roomJid occupant} {
        set occupant [$self Shown $roomJid $occupant]
        if {![info exists Rooms($roomJid)]} {
            dict set occupant caps [$self EmptyCaps]
            return $occupant
        }
        set myNick [dict get $Rooms($roomJid) nick]
        if {$myNick eq "" || [dict get $occupant nick] eq $myNick} {
            dict set occupant caps [$self EmptyCaps]
            return $occupant
        }
        set myRole [$self MyOccupantField $roomJid role]
        set myAffil [$self MyOccupantField $roomJid affiliation]
        dict set occupant caps [$self OccupantCaps $myRole $myAffil $occupant]
        return $occupant
    }

    # The only part of a room's error worth acting on is a self-removal
    # notice (110 with role none): some servers report putting us out this
    # way instead of with the <presence type='unavailable'> XEP-0045 7.14
    # asks for. Unhandled, the room stays marked joined for the session, so
    # is_joined holds every rejoin path off it and its messages are lost.
    # $fromOccupant: the error came from room/nick. The servers that put us
    # out this way send it from the nick whose message they bounced, but a
    # service that relays an occupant's own errors to us lets that occupant
    # write the same notice; so in a room we are in, such a notice is
    # checked with a self-ping (XEP-0410), whose answer the room alone
    # gives, rather than taken at its word. A join not yet echoed has
    # nothing to ping and gives up.
    method OnRoomError {roomJid stanza {fromOccupant 0}} {
        $self FailRoomSend $roomJid $stanza $fromOccupant
        set mucX [lindex [xsearch $stanza x \
            -ns http://jabber.org/protocol/muc#user] 0]
        if {$mucX eq ""} return
        set codes [$self ParseStatusCodes $mucX]
        if {110 ni $codes} return
        if {[xsearch $mucX item -get @role] ne "none"} return
        if {$fromOccupant && [dict get $Rooms($roomJid) joined]
                && ![dict get $Rooms($roomJid) leaving]} {
            jlog inform "$roomJid: an error stanza from an occupant says we are out; asking the room"
            $self SelfPing $roomJid
            return
        }
        jlog inform "$roomJid: removed by an error stanza\
            ([dict get [stanza_error $stanza] condition])"
        # A room may answer a leave we asked for this way; re-entering
        # would undo the request.
        $self SelfLeft $roomJid \
            [expr {![dict get $Rooms($roomJid) leaving]}] $codes
    }

    # A room's refusal of a message of ours (a gateway's room: Telegram's
    # slow mode, a member barred from writing; any room: not-acceptable,
    # forbidden for a visitor) comes back as an error with the message's
    # id: the row in the room's chat goes to failed with the condition and
    # the room's text, as a 1:1 bounce does (message MarkOutgoingFailed,
    # within its bounce window). An id that names no row of ours changes
    # nothing. An error while we are not (yet) in the room says that this
    # copy was not taken, not that none was: message.tcl judges it by what
    # is known of the row (RoomRefused), and so it does the one a room we
    # do not track answers (message.tcl OnMessage).
    # Only the room's bare JID refuses a message to the room: an error from
    # room/nick is that occupant's word (a service relaying an occupant's
    # own errors lets any of them write one, and every occupant saw our
    # message's id), and fails only our private message to that nick, the
    # room/nick chat's row with that id.
    method FailRoomSend {roomJid stanza {fromOccupant 0}} {
        set id [xsearch $stanza -get @id]
        if {$id eq ""} return
        # A private message of ours the room refused is failed whether we
        # are in the room or not (message PmBounced, by our id): it is no
        # replayed groupchat the room took a first copy of.
        set nick [if {$fromOccupant} {jid resource [xsearch $stanza -get @from]}]
        if {[$client has message]
                && ![catch {$client message PmBounced $roomJid $nick $stanza} took] && $took} return
        if {![dict get $Rooms($roomJid) joined]} {
            if {!$fromOccupant && [$client has message]} { $client message RoomRefused $roomJid $stanza }
            return
        }
        set chat $roomJid?join
        if {$fromOccupant} {
            set nick [jid resource [xsearch $stanza -get @from]]
            if {$nick eq ""} return
            set chat $roomJid/$nick
        }
        # A reaction of ours refused (XEP-0444 3.3: a room restricting
        # reactions answers not-acceptable): there is no row to fail, and
        # our set on the message goes back to what it was, told as message
        # <Reactions> (message RevertReaction, as a one-to-one bounce does).
        set serr [stanza_error $stanza]
        set condition [dict get $serr condition]
        if {$condition eq "unknown"} { set condition delivery }
        if {![catch {$client message RevertReaction $chat $id $condition \
                [dict get $serr text]} reverted] && $reverted} return
        # A correction of ours refused (a gateway that cannot apply it, a
        # room that will not take it): the row back to what it said before
        # it (message RevertEdit), no row failed.
        if {![catch {$client message RevertEdit $chat $id $condition \
                [dict get $serr text]} reverted] && $reverted} return
        # And a retraction (no voice any more): the message is there still.
        if {![catch {$client message RevertRetraction $chat $id $condition \
                [dict get $serr text]} reverted] && $reverted} return
        if {!$fromOccupant && [$client has message] && [$self Meant $roomJid]} {
            # The server's word that the room's service is not there: our stay
            # went with it. Out, so the room is joined again (bookmarks), and
            # the line waits for that as one refused from outside (message
            # RoomRefused).
            if {$condition in {remote-server-not-found remote-server-timeout}
                    && [$client message MayHold $id]} {
                jlog inform "$roomJid: its service is not there ($condition); we are out"
                $self FoundOut $roomJid
                $client message RoomRefused $roomJid $stanza
                return
            }
            # Not-acceptable is the line's fault or our place's: a service
            # started again under a stream of ours that lived on does not
            # have us, and says so in words of its own. The line is held and
            # the room asked at once, one ping for a burst of them; the
            # answer decides (OnSelfPingResult: message RefusedStands, or
            # OnRoomLeft when we are out).
            if {$condition eq "not-acceptable" && ![$self RefusedAsItIs $roomJid $stanza]
                    && ![dict get $Rooms($roomJid) leaving]
                    && [$client message RefusedInRoom $roomJid $id [dict get $serr text]]} {
                if {![dict get $Rooms($roomJid) pinging]} {
                    jlog inform "$roomJid: a line of ours was refused; asking the room whether we are in"
                    $self SelfPing $roomJid
                }
                return
            }
            # Refused after the last join it had: the line fails. Whether the room has
            # us after all is asked as on any hint, once in PingRetryMs.
            if {![$client message MayHold $id]} { $self PingOnHint $roomJid "a line of ours was refused again" }
        }
        if {[catch {$client message MarkOutgoingFailed $chat $id \
                $condition 1 [dict get $serr text]} err]} {
            jlog debug "$roomJid: a refused send not marked: $err"
        }
    }

    # We are out of this room: drop its state and say so. `involuntary` is 1
    # when the server put us out rather than us asking, and `codes` carries
    # the status codes behind it; bookmarks decides on re-entry from both.
    # A join that ends without <Joined>, after the room told some of its
    # occupants (<Presence>): <Left> -failed 1 says they are gone with it,
    # so a host that keeps a roster from the events drops them (since
    # 1.2.8). Not a removal: bookmarks does not rejoin on it.
    # A pending join given up: its ids kept for the room's late answer;
    # a room that has us under an earlier join's nick meanwhile (stray) is
    # left now, its join failed. Not while a leave of ours is out: that
    # leave takes back whatever join the room has.
    #
    # A stay ended by the room keeps them too: a join presence repeated
    # (JoinTimedOut's retry) can reach the room after it put us out, and
    # take us in again.
    method Abandon {roomJid} {
        if {![info exists Rooms($roomJid)]} return
        set stray [dict getdef $Rooms($roomJid) stray ""]
        if {$stray ne "" && ![dict get $Rooms($roomJid) joined]
                && ![dict get $Rooms($roomJid) leaving]} {
            jlog inform "$roomJid: the room has us as $stray from a join given up; leaving"
            $client write [j presence -to $roomJid/$stray -type unavailable \
                -id ml[incr JoinIdSeq]]
            return
        }
        if {[dict get $Rooms($roomJid) leaving]} return
        lappend Abandoned($roomJid) {*}[dict get $Rooms($roomJid) joinIds]
        set Abandoned($roomJid) [lrange $Abandoned($roomJid) end-15 end]
    }

    method AbandonedIds {roomJid} {
        if {![info exists Abandoned($roomJid)]} { return {} }
        return $Abandoned($roomJid)
    }

    # A room we are not in answering a join of ours given up (its id, 110,
    # available): it has us, unknown to the host -- a ghost the room's
    # messages and its occupants' presences would keep reaching. Left.
    method AbandonedJoinAnswered {roomJid nick stanza} {
        if {[xsearch $stanza -get @type] ne ""} return
        set sid [xsearch $stanza -get @id]
        if {$sid eq "" || $sid ni [$self AbandonedIds $roomJid]} return
        set mucX [lindex [xsearch $stanza x -ns http://jabber.org/protocol/muc#user] 0]
        if {$mucX eq "" || 110 ni [$self ParseStatusCodes $mucX]} return
        set Abandoned($roomJid) [lsearch -all -inline -not -exact $Abandoned($roomJid) $sid]
        jlog inform "$roomJid: the room took a join of ours given up (as $nick); leaving"
        $client write [j presence -to $roomJid/$nick -type unavailable -id ml[incr JoinIdSeq]]
    }

    method TellFailedJoin {roomJid} {
        if {![info exists Rooms($roomJid)] || [dict get $Rooms($roomJid) joined]
                || ![dict get $Rooms($roomJid) told]} return
        $self emit muc <Left> -jid $roomJid -nick [dict get $Rooms($roomJid) nick] \
            -involuntary 1 -codes {} -failed 1
    }

    # A join of the library's own (JoinIfExists) not taken yet, of a MUX room
    # or channel whose room we are leaving by now (mux leave): its presence
    # behind the <leave/> would make us a member again. It ends as one left;
    # mux joins the room anew should the leave be refused. 1 when it ended.
    method LeftWithMux {roomJid} {
        if {![dict get $Rooms($roomJid) existing] || ![$client has mux]
                || ![$client mux HoldsLeft $roomJid]} { return 0 }
        jlog inform "$roomJid: its MUX room is being left; the join is not sent"
        $self EndLeftJoin $roomJid
        return 1
    }

    # A join we left that the room will not answer (it never had us, or the
    # presence never went out) ends as the room's echo of the leave would
    # have ended it: the join answered "Left the room", <Left>
    # -involuntary 0 (bookmarks' state leaves `joining`; nothing rejoins).
    method EndLeftJoin {roomJid} {
        $self SelfLeft $roomJid 0 {}
    }

    method SelfLeft {roomJid involuntary codes} {
        set myNick ""
        if {[info exists Rooms($roomJid)]} {
            set myNick [dict get $Rooms($roomJid) nick]
        }
        # Put out by the stream or the room's restart, not by a moderator:
        # who was here stays listed while we get back in (SnapshotTake).
        if {$involuntary && ![info exists Hidden($roomJid)]
                && 301 ni $codes && 307 ni $codes && 321 ni $codes} {
            $self SnapshotTake $roomJid
        }
        $self LeavesDrop $roomJid
        set waiting [$self TakeJoinResult $roomJid]
        # Out before the room's presence for us: the join failed.
        $self FailJoin $roomJid [expr {$involuntary
            ? "The room put us out" : "Left the room"}]
        $self CleanupRoom $roomJid
        $self emit muc <Left> -jid $roomJid -nick $myNick \
            -involuntary $involuntary -codes $codes
        $self ForgetHidden $roomJid
        $self EndJoinResult $roomJid $waiting [expr {$involuntary ? "removed" : "left"}]
    }

    # A hidden room we are out of, its last events told, is hidden no
    # more -- unless a listener joined it again meanwhile.
    method ForgetHidden {roomJid} {
        if {![info exists Rooms($roomJid)]} { unset -nocomplain Hidden($roomJid) }
    }

    # Drops a room's state. A join still pending on it is answered first
    # (its callers named their reason already; this is the last resort,
    # so no path out of a room leaves a host's token unanswered).
    method CleanupRoom {roomJid} {
        $self NotePastStay $roomJid
        $self FailJoin $roomJid "The join was given up"
        $self Abandon $roomJid
        tacky::clock after cancel [dict getdef $ReflectChecks $roomJid ""]
        dict unset ReflectChecks $roomJid
        unset -nocomplain Rooms($roomJid)
        unset -nocomplain HereSince($roomJid)
        unset -nocomplain JoinResults($roomJid)
        # The next stay asks the room's lists again.
        unset -nocomplain AbsentAsked($roomJid)
        $self CancelJoinTimer $roomJid
        $self FollowedAgain $roomJid
    }

    # The record of a stay or a join is gone, and a room we follow answers
    # from its events again (MembersHome): its members, and the lists asked
    # of it, were the stay's to keep meanwhile. They are not known now, and
    # are asked again when wanted (omemo PlanRoom).
    method FollowedAgain {roomJid} {
        if {[info exists Rooms($roomJid)] || ![info exists SubRooms($roomJid)]
                || [dict getdef $SubRooms($roomJid) memberList none] eq "none"} return
        dict set SubRooms($roomJid) members {}
        dict set SubRooms($roomJid) memberList none
        dict set SubRooms($roomJid) memberSerial [incr MemberSerial]
        $self EmitMembers $roomJid
    }

    # A stay of ours in $roomJid (joined, not hidden) is ending: its nick
    # and password kept (PastStay).
    method NotePastStay {roomJid} {
        if {![info exists Rooms($roomJid)] || ![dict get $Rooms($roomJid) joined]
                || [info exists Hidden($roomJid)]} return
        if {[array size PastStay] >= 1024} { array unset PastStay * }
        set PastStay($roomJid) [list [dict get $Rooms($roomJid) nick] \
            [lindex [dict getdef $Rooms($roomJid) enter {}] 0] \
            [if {[$self TrustsOccupantId $roomJid]} {dict get $Rooms($roomJid) myOccupantId}]]
    }

    # {nick occupant-id} we had in a room we are not in now, or, never in it in
    # this process, the nick we would join under and no id.
    method LastIdentity {roomJid} {
        if {[info exists PastStay($roomJid)]} {
            return [list [lindex $PastStay($roomJid) 0] [lindex $PastStay($roomJid) 2]]
        }
        set nick ""
        catch {set nick [dict get [$client bookmarks Row $roomJid] nick]}
        if {$nick eq ""} { catch {set nick [$client bookmarks default_nick]} }
        list $nick ""
    }

    # -- XEP-0503 a room's space (since 1.2.0) ------------------------------
    #
    # A room's disco#info may name the space it is in (spaces.tcl's parent:
    # a urn:xmpp:spaces:0 form's `parent`, or muc#roomconfig_pubsub, as the
    # node's xmpp: URI). Kept in the account's store (module state
    # muc_space), so the chat list's row carries it (ChatEntry.space, as
    # SERVICE/NODE) across restarts; a change is told on the bus as
    # muc:<Space> -jid ROOM.
    #   $client muc SpaceOf $room   -> the space's JID, "" for none

    method LearnSpace {roomJid stanza} {
        set p [::tacky::spaces::parent $stanza]
        set space [if {$p ne ""} {
            ::tacky::spaces::wire_jid [jid norm [dict get $p service]] [dict get $p node]
        }]
        if {$space eq [$self SpaceOf $roomJid]} return
        set SpaceOfRoom($roomJid) $space
        catch {
            set acct [$client account_id]
            [$client store] commit [list [expr {$space eq ""
                ? [::tacky::core::storage::op_module_delete $acct muc_space [list $roomJid]]
                : [::tacky::core::storage::op_module_put_text $acct muc_space [list $roomJid] $space]}]]
        }
        $client bus publish muc:<Space> -jid $roomJid
    }

    method SpaceOf {roomJid} {
        set roomJid [jid norm $roomJid]
        if {[info exists SpaceOfRoom($roomJid)]} { return $SpaceOfRoom($roomJid) }
        set v ""
        catch {set v [[$client store] module_get_text [$client account_id] muc_space [list $roomJid]]}
        set SpaceOfRoom($roomJid) $v
        return $v
    }

    # -- a gateway room's kind (https://ns.another.im/room/1, since 1.2.0) --------
    #
    # A gateway's room may say what it is on the other network in a second
    # XEP-0128 form on its disco#info, FORM_TYPE https://ns.another.im/room/1 (a
    # Telegram gateway's: `kind` group, supergroup, forum, channel or
    # gigagroup, and more fields nothing here reads). Only `kind` is kept
    # (ParseRoomInfo), in the account's store (module state muc_kind), so
    # the chat list's row says `channel` (kind channel: a broadcast
    # channel) across restarts, before the room answers again; an answer
    # without the form forgets it. A change is told on the bus as
    # muc:<Kind> -jid ROOM.
    #   $client muc KindOf $room   -> the kind, "" for none

    method LearnKind {roomJid info} {
        set roomJid [jid norm $roomJid]
        set kind [dict getdef $info kind ""]
        if {$kind eq [$self KindOf $roomJid]} return
        set KindOfRoom($roomJid) $kind
        catch {
            set acct [$client account_id]
            [$client store] commit [list [expr {$kind eq ""
                ? [::tacky::core::storage::op_module_delete $acct muc_kind [list $roomJid]]
                : [::tacky::core::storage::op_module_put_text $acct muc_kind [list $roomJid] $kind]}]]
        }
        $client bus publish muc:<Kind> -jid $roomJid
    }

    method KindOf {roomJid} {
        set roomJid [jid norm $roomJid]
        if {[info exists KindOfRoom($roomJid)]} { return $KindOfRoom($roomJid) }
        set v ""
        catch {set v [[$client store] module_get_text [$client account_id] muc_kind [list $roomJid]]}
        set KindOfRoom($roomJid) $v
        return $v
    }

    # -- a room's own name (its disco#info identity) ---------------------
    #
    # A bookmark may carry no name (one `accept_invite` or a host's
    # `bookmarks join` wrote, or another client's); the chat list then
    # names the room by the name its disco#info identity gives. The name is
    # kept in the account's store (module state muc_name), so the row is
    # named across restarts before the room answers again; an answer
    # naming none forgets it. A change is told on the bus as muc:<Name>
    # -jid ROOM.
    #   $client muc NameOf $room   -> the name, "" for none

    method LearnName {roomJid info} {
        set roomJid [jid norm $roomJid]
        set name [dict getdef $info name ""]
        if {$name eq [$self NameOf $roomJid]} return
        set NameOfRoom($roomJid) $name
        catch {
            set acct [$client account_id]
            [$client store] commit [list [expr {$name eq ""
                ? [::tacky::core::storage::op_module_delete $acct muc_name [list $roomJid]]
                : [::tacky::core::storage::op_module_put_text $acct muc_name [list $roomJid] $name]}]]
        }
        $client bus publish muc:<Name> -jid $roomJid
    }

    method NameOf {roomJid} {
        set roomJid [jid norm $roomJid]
        if {[info exists NameOfRoom($roomJid)]} { return $NameOfRoom($roomJid) }
        set v ""
        catch {set v [[$client store] module_get_text [$client account_id] muc_name [list $roomJid]]}
        set NameOfRoom($roomJid) $v
        return $v
    }

    # -- XEP-0452 MUC Mention Notifications (since 1.2.0) ------------------
    #
    # A room whose owner turned muc#roomconfig_forwardmentions on (opting in
    # is registering a nick with it, muc set_registration) forwards a
    # groupchat message mentioning us to our bare JID while we are not in
    # it: <mentions xmlns='urn:xmpp:mmn:0'><forwarded/></mentions>
    # (mucmention.tcl reads it, checking the forwarded message is a
    # groupchat one of the room's occupants). Told as message <Mentioned>
    # with the room, the message's id (the room's stanza-id, else its own),
    # the sender's nick, the text (at most 1024 characters) and the room's
    # stamp; only from a room we know (joined, bookmarked or followed), not
    # for a room we are in (its message reaches us anyway; Prosody's module
    # sends them regardless), a hidden room, or one already told. Nothing is
    # stored: the message itself comes with the room's history. Only a copy
    # from a channel of a MUX room of ours is filed and told as a message is
    # (since 1.5.0): nobody joins such a channel to read it.

    method OnMentionNotification {stanza} {
        set n [::tacky::mucmention::parse $stanza]
        if {$n eq ""} {
            jlog debug "muc: a mention notification that is none dropped"
            return
        }
        set room [jid norm [dict get $n room]]
        if {[info exists Hidden($room)]} return
        if {[info exists Rooms($room)] && [dict get $Rooms($room) joined]} return
        # A MUX room's channel: no history brings the message at a join, this
        # copy is the message itself (mux.tcl MentionCopy).
        if {[$client has mux] && [$client mux MentionCopy $room $stanza $n]} return
        if {[catch {$client message IsKnownRoom $room} known] || !$known} {
            $self Stranger [xsearch $stanza -get @from] $stanza
            return
        }
        $self TellMention $room $n
    }

    # <Mentioned> for the notification N (mucmention.tcl's parse) of ROOM,
    # once. mux.tcl's too, for a copy it could not file.
    method TellMention {room n} {
        set inner [dict get $n message]
        set id ""
        foreach sid [xsearch $inner stanza-id -ns urn:xmpp:sid:0] {
            set by [xsearch $sid -get @by]
            if {$by ne "" && [jid valid $by] && [jid norm [jid bare $by]] eq $room} {
                set id [xsearch $sid -get @id]
                break
            }
        }
        set archived $id
        if {$id eq ""} { set id [xsearch $inner -get @id] }
        set author [jid resource [xsearch $inner -get @from]]
        set key $room|$id|$author|[xsearch $inner body -get body]
        if {$key in $MentionsTold} return
        lappend MentionsTold $key
        if {[llength $MentionsTold] > 256} { set MentionsTold [lrange $MentionsTold end-127 end] }
        set now [tacky::clock microseconds]
        set ts [ParseTimestamp [dict get $n stamp]]
        # The room's stamp on our clock (message.tcl "One clock").
        catch {set ts [$client message FromServerClock $ts]}
        if {$ts eq "" || $ts > $now} { set ts $now }
        # Told already, by a push, the call tier or an earlier run.
        set alert [dict create jid $room ts $ts mention 1 id [xsearch $inner -get @id] \
            server_id $archived nick $author rowless 1]
        if {![catch {$client notify ToldBefore $alert} told] && $told} return
        catch {$client notify ToldAdd $alert}
        set body [string range [xsearch $inner body -get body] 0 1023]
        $self emit message <Mentioned> -jid $room -id $id -nick $author -body $body -timestamp $ts
    }

    # -- XEP-0463 MUC Affiliations Versioning (since 1.2.0) ---------------
    #
    # A room that advertised urn:xmpp:muc:affiliations:1 is remembered (the
    # account's store, module state muc_mav, key the room: {until U list
    # {jid affiliation ..}}), and every later join of it carries <mav/> in
    # its muc <x/>: since the version kept, or a bootstrap when none is.
    # The room's answer before our presence (a full list, or the changes
    # since) is laid over the kept list (mucaffver.tcl); its 110
    # self-presence names the version, which confirms the list when it is
    # ours; each later change it stamps with since and until moves it on.
    # Anything that does not follow (a since not ours, a change naming no
    # JID, a version we did not reach) forgets the list, so the next join
    # asks for all of it again. While confirmed, `members` answers from it
    # (owners, admins and members) instead of the three XEP-0045 queries.
    # Nothing is advertised; a room without the feature sees no <mav/>. A
    # room followed through MUC/Sub alone is remembered from its disco#info
    # too, and its kept version moves on from the changes MUC/Sub relays
    # (MavFollowed).

    method MavGet {roomJid} {
        set v ""
        catch {set v [[$client store] module_get_text [$client account_id] muc_mav [list $roomJid]]}
        if {[catch {dict size $v}] || ![dict exists $v until] || ![dict exists $v list]} { return "" }
        return $v
    }

    method MavPut {roomJid until list} {
        catch {[$client store] commit [list [::tacky::core::storage::op_module_put_text \
            [$client account_id] muc_mav [list $roomJid] [dict create until $until list $list]]]}
    }

    method MavForget {roomJid} {
        catch {[$client store] commit [list [::tacky::core::storage::op_module_delete \
            [$client account_id] muc_mav [list $roomJid]]]}
    }

    # The mav state a join starts from.
    method MavStart {roomJid} {
        set kept [$self MavGet $roomJid]
        if {$kept eq ""} {
            return [dict create asked 0 until "" list {} confirmed 0]
        }
        set until [dict get $kept until]
        dict create asked 1 until $until \
            list [if {$until ne ""} {dict get $kept list}] confirmed 0
    }

    # The room's disco#info said whether it versions its affiliations.
    method MavFeature {roomJid has} {
        if {[info exists Hidden($roomJid)]} return
        set kept [$self MavGet $roomJid]
        if {$has && $kept eq ""} {
            $self MavPut $roomJid "" {}
        } elseif {!$has && $kept ne ""} {
            $self MavForget $roomJid
            if {[info exists Rooms($roomJid)]} { dict set Rooms($roomJid) mav confirmed 0 }
        }
    }

    # A stanza of the room's (its message or an occupant's presence) read
    # for <mav/>; 1 when it was the join's answer, nothing else in it.
    method MavStanza {roomJid stanza} {
        if {![info exists Rooms($roomJid)]} { return 0 }
        set st [dict get $Rooms($roomJid) mav]
        if {![dict get $st asked]} { return 0 }
        set d [::tacky::mucaffver::parse $stanza]
        if {$d eq ""} { return 0 }
        set until [dict get $d until]
        switch -- [dict get $d kind] {
            full {
                dict set st list [::tacky::mucaffver::apply {} $d]
                dict set st until $until
                set answer 1
            }
            diff {
                # The same change told twice (an occupant's presence and the
                # room's message): applied once.
                if {$until ne "" && $until eq [dict get $st until]} { return 0 }
                set raw [llength [xsearch [lindex [xsearch $stanza x \
                    -ns http://jabber.org/protocol/muc#user] 0] item]]
                if {[dict get $d since] ne [dict get $st until]
                        || $raw != [llength [dict get $d items]]} {
                    $self MavLost $roomJid "a change since [dict get $d since]"
                    return [expr {[dict get $stanza tag] eq "message"
                        && ![dict get $Rooms($roomJid) joined]}]
                }
                dict set st list [::tacky::mucaffver::apply [dict get $st list] $d]
                dict set st until $until
                set answer [expr {[dict get $stanza tag] eq "message"
                    && ![dict get $Rooms($roomJid) joined]}]
            }
            version {
                if {$until ne [dict get $st until]} {
                    $self MavLost $roomJid "version $until"
                    return 0
                }
                dict set st confirmed 1
                set answer 0
            }
        }
        dict set Rooms($roomJid) mav $st
        if {$until ne ""} { $self MavPut $roomJid $until [dict get $st list] }
        return $answer
    }

    # A room we follow through MUC/Sub without being in it (no
    # join under way either) moves the version kept from an earlier join
    # on with each change MUC/Sub relays stamped since our version (§5.2.2,
    # the broadcast to those not in the room), so the next join asks for
    # less. XEP-0463 0.2.0 asks only in a join's presence, so a room never
    # joined has no list to move, and nothing is asked for one; a change
    # since another version (one missed while away) forgets the list, and
    # the next join asks for all of it.
    method MavFollowed {roomJid stanza} {
        if {[info exists Rooms($roomJid)]} return
        set d [::tacky::mucaffver::parse $stanza]
        if {$d eq "" || [dict get $d kind] ne "diff"} return
        set kept [$self MavGet $roomJid]
        if {$kept eq "" || [dict get $kept until] eq ""} return
        set until [dict get $d until]
        if {$until eq "" || $until eq [dict get $kept until]} return
        set raw [llength [xsearch [lindex [xsearch $stanza x \
            -ns http://jabber.org/protocol/muc#user] 0] item]]
        if {[dict get $d since] ne [dict get $kept until] || $raw != [llength [dict get $d items]]} {
            jlog debug "$roomJid: followed, a change since [dict get $d since]; all of them next join"
            $self MavPut $roomJid "" {}
            return
        }
        $self MavPut $roomJid $until [::tacky::mucaffver::apply [dict get $kept list] $d]
    }

    method MavLost {roomJid why} {
        jlog debug "$roomJid: affiliations version lost ($why); all of them next join"
        dict set Rooms($roomJid) mav confirmed 0
        dict set Rooms($roomJid) mav asked 0
        $self MavPut $roomJid "" {}
    }

    # The members `members` answers from the confirmed list, or NONE.
    method MavMembers {roomJid} {
        if {![info exists Rooms($roomJid)] || ![dict get $Rooms($roomJid) joined]
                || ![dict get $Rooms($roomJid) mav confirmed]} { return NONE }
        set out {}
        dict for {j a} [dict get $Rooms($roomJid) mav list] {
            if {$a in {owner admin member}} {
                lappend out [dict create jid [jid norm $j] affiliation $a nick ""]
            }
        }
        return $out
    }

    # -- XEP-0488 MUC Token Invite (since 1.2.0) ---------------------------
    #
    # Join-by-link (muctoken.tcl builds and reads the wire shapes,
    # urn:xmpp:muc-token-invite:0). create_invite_link asks the room for a
    # token that admits whoever presents it as a join's password (making
    # them a member), ?-expires seconds? its `delay`, ?-reusable 0|1? no
    # `counter` or 1 (single-use by default), and answers the xmpp: URI
    # carrying it; revoke_invite_link withdraws one (a token or that URI);
    # invite_links lists those the room lets us revoke; join_by_link joins
    # the room such a URI names, the token as the join's password (a MUX
    # room, its disco#info asked first: by mux's native join, the lobby
    # then joined without one), and answers the room's JID; an expired
    # token is told as such. A room whose
    # disco#info has answered without the feature is not asked. The URI is
    # all an invitee's client needs, whether it speaks this XEP or not.

    method create_invite_link {args} {
        array set opts {-command "" -onerror "" -expires "" -reusable 0}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client muc create_invite_link \
                $opts(-command) $opts(-onerror)]
        set room [$self TokenRoom $opts(-jid)]
        set req {}
        if {$opts(-expires) ne ""} {
            if {![string is entier -strict $opts(-expires)] || $opts(-expires) <= 0} {
                error "muc create_invite_link: -expires is a number of seconds"
            }
            lappend req -delay $opts(-expires)
        }
        if {![string is true -strict $opts(-reusable)]} { lappend req -counter 1 }
        set iq [::tacky::muctoken::request $room {*}$req]
        $client iq request -type set -to $room -payload [lindex [dict get $iq children] 0] \
            -command [mymethod OnTokenMade $room $opts(-command) $opts(-onerror)]
    }

    method OnTokenMade {room command onerror stanza} {
        if {[$self TokenRefused $onerror $stanza "The room made no invite link"]} return
        set t [::tacky::muctoken::parse_token $stanza]
        if {$t eq ""} {
            $self Refuse $onerror "The room answered without a token"
            return
        }
        if {$command ne ""} { {*}$command [::tacky::muctoken::uri $room [dict get $t token]] }
    }

    method revoke_invite_link {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client muc revoke_invite_link \
                $opts(-command) $opts(-onerror)]
        set room [$self TokenRoom $opts(-jid)]
        set token $opts(-token)
        set u [::tacky::muctoken::parse_uri $token]
        if {$u ne ""} { set token [dict get $u token] }
        if {[string trim $token] eq ""} { error "muc revoke_invite_link: -token is empty" }
        set iq [::tacky::muctoken::revoke $room $token]
        $client iq request -type set -to $room -payload [lindex [dict get $iq children] 0] \
            -command [mymethod OnTokenRevoked $opts(-command) $opts(-onerror)]
    }

    method OnTokenRevoked {command onerror stanza} {
        if {[$self TokenRefused $onerror $stanza "The room did not revoke the link"]} return
        if {$command ne ""} { {*}$command "" }
    }

    method invite_links {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client muc invite_links $opts(-command) $opts(-onerror)]
        set room [$self TokenRoom $opts(-jid)]
        set iq [::tacky::muctoken::list_request $room]
        $client iq request -type get -to $room -payload [lindex [dict get $iq children] 0] \
            -command [mymethod OnTokenList $room $opts(-command) $opts(-onerror)]
    }

    method OnTokenList {room command onerror stanza} {
        if {[$self TokenRefused $onerror $stanza "The room listed no invite links"]} return
        set out {}
        foreach t [::tacky::muctoken::parse_tokens $stanza] {
            set l [dict create token [dict get $t token] \
                uri [::tacky::muctoken::uri $room [dict get $t token]]]
            if {[dict get $t delay] ne ""} { dict set l expires_in [dict get $t delay] }
            if {[dict get $t counter] ne ""} { dict set l uses_left [dict get $t counter] }
            if {[dict get $t creator] ne ""} { dict set l creator [dict get $t creator] }
            lappend out $l
        }
        if {$command ne ""} { {*}$command $out }
    }

    method join_by_link {args} {
        array set opts {-command "" -onerror "" -nick ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client muc join_by_link $opts(-command) $opts(-onerror)]
        set u [::tacky::muctoken::parse_uri $opts(-uri)]
        if {$u eq ""} { error "muc join_by_link: not an invite link (xmpp:room?join;password=TOKEN)" }
        if {[catch {::tacky::InvitedRoom [dict get $u room]} room] || [jid resource [dict get $u room]] ne ""} {
            error "muc join_by_link: the link names no room"
        }
        set nick $opts(-nick)
        if {$nick eq ""} { catch {set nick [$client bookmarks default_nick]} }
        if {$nick eq ""} { set nick [jid username [$client cget -jid]] }
        # A MUX room (mux.tcl): its native join redeems the token and the
        # room is then joined with no password, so the token stays out of
        # the bookmark; any other room takes it as the password. A link
        # usually names a room this device has not seen: its disco#info is
        # asked first (and learnt by mux), unless it is known as MUX.
        if {![catch {$client mux IsMuxRoom $room} isMux] && $isMux} {
            $self LinkJoin $room [dict get $u token] $nick $opts(-command) $opts(-onerror) ""
            return
        }
        $client iq request -type get -to $room \
            -payload [j query -ns http://jabber.org/protocol/disco#info] \
            -command [mymethod LinkJoin $room [dict get $u token] $nick $opts(-command) $opts(-onerror)]
    }

    # join_by_link once the room is known: natively for a MUX room (its
    # disco#info answer $stanza learnt first), else with the token as the
    # password (also when the disco#info was refused or never came).
    method LinkJoin {room token nick command onerror stanza} {
        if {$stanza ne ""} { catch {$client mux LearnInfo $room $stanza} }
        if {![catch {$client mux IsMuxRoom $room} isMux] && $isMux} {
            $client mux JoinByLink $room $token $nick $command $onerror
            return
        }
        $self join -jid $room -nick $nick -password $token \
            -command [list apply {{cmd room r} { if {$cmd ne ""} { {*}$cmd $room } }} $command $room] \
            -onerror $onerror
    }

    # The room a token request goes to: a bare JID, and one whose
    # disco#info, if in, offers token invites.
    method TokenRoom {jid} {
        set room [jid norm $jid]
        if {![jid valid $room] || [jid resource $room] ne ""} {
            error "muc: -jid is a room's bare JID"
        }
        if {![$self MayHave $room urn:xmpp:muc-token-invite:0]} {
            error "The room does not hand out invite links (XEP-0488)"
        }
        return $room
    }

    # 1 when $stanza is a refusal (told to $onerror): an error iq, or, as the
    # specification's examples write it, a result carrying an <error/>.
    method TokenRefused {onerror stanza fallback} {
        if {[xsearch $stanza -get @type] ne "error" && [xsearch $stanza error] eq ""} { return 0 }
        set err [stanza_error $stanza]
        set text [dict get $err text]
        if {$text eq ""} {
            set text [switch -- [dict get $err condition] {
                forbidden { string cat "The room does not let us manage invite links" }
                item-not-found { string cat "No such invite link" }
                feature-not-implemented - service-unavailable {
                    string cat "The room does not hand out invite links (XEP-0488)" }
                default { string cat "$fallback ([dict get $err condition])" }
            }]
        }
        $self Refuse $onerror $text
        return 1
    }

    # -- XEP-0317 Hats (since 1.2.0) ---------------------------------------
    #
    # Each runs one of the room's XEP-0050 commands
    # urn:xmpp:hats:commands:<name> through the adhoc module (hats.tcl
    # builds and reads the forms): hats lists the hats the room has
    # (`list`), assigned_hats who wears which (`list-assigned`), create_hat
    # makes or updates one (`create`), destroy_hat removes one from the
    # room and everyone (`destroy`), assign_hat and unassign_hat put one on
    # a JID or take it off. A command is executed bare first; a room that
    # answers with a form (ejabberd's two-stage commands) gets it back
    # filled, with the session id it gave. The four that change something
    # answer the room's note, "" when it gives none. A refusal (not an
    # admin or owner, a room without hats) reaches -onerror in words.

    method hats {args} {
        $self HatsCommand $args list {}
    }

    method assigned_hats {args} {
        $self HatsCommand $args list-assigned {}
    }

    method create_hat {args} {
        set values [list hats#uri [dict get $args -uri] hats#title [dict get $args -title]]
        if {[dict exists $args -hue] && [dict get $args -hue] ne ""} {
            set hue [::tacky::hats::Hue [dict get $args -hue]]
            if {$hue eq ""} { error "muc create_hat: -hue is a hue angle, 0 to 360" }
            lappend values hats#hue $hue
        }
        $self HatsCommand $args create $values
    }

    method destroy_hat {args} {
        $self HatsCommand $args destroy [list hats#uri [dict get $args -uri]]
    }

    method assign_hat {args} {
        $self HatsCommand $args assign [list hats#jid [jid norm [jid bare [dict get $args -user]]] \
            hats#uri [dict get $args -uri]]
    }

    method unassign_hat {args} {
        $self HatsCommand $args unassign [list hats#jid [jid norm [jid bare [dict get $args -user]]] \
            hats#uri [dict get $args -uri]]
    }

    method HatsCommand {argv name values} {
        array set opts {-command "" -onerror ""}
        array set opts $argv
        set room [jid norm $opts(-jid)]
        if {![jid valid $room] || [jid resource $room] ne ""} {
            error "muc: -jid is a room's bare JID"
        }
        # Who hears a refusal (HatsRefused): the method's name beside the
        # caller's two callbacks.
        set method [dict get {list hats list-assigned assigned_hats create create_hat
            destroy destroy_hat assign assign_hat unassign unassign_hat} $name]
        set onerror [list $method $opts(-command) $opts(-onerror)]
        $client adhoc execute -jid $room -node [::tacky::hats::node $name] -action execute \
            -command [mymethod OnHatsStage $room $name $values 0 $opts(-command) $onerror] \
            -onerror [mymethod HatsRefused $onerror]
    }

    method OnHatsStage {room name values submitted command onerror stage} {
        set status [dict get $stage status]
        # A listing shown while the session is still open is the answer.
        if {$status eq "executing" && $name in {list list-assigned}
                && [dict get $stage form] ne ""
                && [dict get $stage form type] eq "result"} {
            set status completed
        }
        if {$status eq "executing" && !$submitted} {
            # The room's form for this command: filled and sent back.
            set action [if {"complete" in [dict get $stage actions]} {
                string cat complete
            } else {
                dict get $stage default
            }]
            set ex [list -jid $room -node [::tacky::hats::node $name] \
                -sessionid [dict get $stage sessionid] -action $action]
            if {[dict get $stage form] ne ""} {
                lappend ex -form [::tacky::hats::fill [dict get $stage form] $values]
            } else {
                lappend ex -values $values
            }
            $client adhoc execute {*}$ex \
                -command [mymethod OnHatsStage $room $name $values 1 $command $onerror] \
                -onerror [mymethod HatsRefused $onerror]
            return
        }
        if {$status ne "completed"} {
            $self HatsRefused $onerror "The room did not complete the hats command ($status)"
            return
        }
        foreach n [dict get $stage notes] {
            if {[dict get $n type] eq "error"} {
                $self HatsRefused $onerror [dict get $n text]
                return
            }
        }
        if {$name eq "destroy"} {
            $self HatGone $room [dict get $values hats#uri]
        }
        if {$name in {list list-assigned}} {
            set out [::tacky::hats::wire [::tacky::hats::parse_form [dict get $stage form]]]
        } else {
            set out [join [lmap n [dict get $stage notes] {dict get $n text}] "\n"]
        }
        if {$command ne ""} { {*}$command $out }
    }

    # A hat we destroyed, taken off everyone here (XEP-0317 §3.3: it goes
    # from every JID that wore it). The room is to send each wearer's
    # presence again, but ejabberd 26.09 leaves out a wearer whose only
    # hat it was, who would wear it here until their next presence: the
    # occupants are told again (<Presence>) and the absent lose it
    # (<PeopleChanged>), whatever the room sends after.
    method HatGone {room uri} {
        if {[info exists Rooms($room)]} {
            dict for {nick occ} [dict get $Rooms($room) occupants] {
                set hats [dict getdef $occ hats {}]
                set kept [lmap h $hats {
                    if {[dict get $h uri] eq $uri} continue
                    set h
                }]
                if {[llength $kept] == [llength $hats]} continue
                dict set occ hats $kept
                dict set Rooms($room) occupants $nick $occ
                $self emit muc <Presence> -jid $room -nick $nick \
                    -occupant [$self WithCaps $room $occ]
            }
        }
        set roster [$self AbsentOf $room]
        set changed 0
        dict for {k e} $roster {
            set hats [dict getdef $e hats {}]
            set kept [lmap h $hats {
                if {[dict get $h uri] eq $uri} continue
                set h
            }]
            if {[llength $kept] == [llength $hats]} continue
            dict set roster $k hats $kept
            set changed 1
        }
        if {$changed} {
            set Absent($room) $roster
            $self AbsentSave $room
            $self PeopleChanged $room
        }
    }

    method Refuse {onerror text} {
        if {$onerror ne ""} { {*}$onerror $text } else { jlog warn "muc: $text" }
    }

    # A hats command's refusal reaches -onerror; with a -command and no
    # -onerror it is an error <MethodError>, as a synchronous error of the
    # call would be, so a caller waiting on -command hears of it (a room
    # without XEP-0317 left it waiting).
    method HatsRefused {who text} {
        lassign $who method command onerror
        if {$onerror ne ""} {
            {*}$onerror $text
        } elseif {$command ne ""} {
            set acc [jid norm [jid bare [$client cget -jid]]]
            tacky emit error <MethodError> -module muc -method $method \
                -message $text -errorinfo $text -acc $acc
        } else {
            jlog warn "muc $method: $text"
        }
    }
}
