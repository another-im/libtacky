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
# tacky listen muc <SubjectFailed> $cmd       ;# -jid $room -error $condition -text $t
#   The room did not take a subject of ours (muc subject): its error message.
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
#   $client bus subscribe $tag muc:roominfo $cmd
#     ;# -jid $room -stanza $stanza: a room's answer to disco#info, raw, for
#     ;# a module's own elements in it, before anything else goes by it
#   $client bus subscribe $tag muc:<Heard> $cmd
#     ;# -jid $room: whether the room has said what it is may have changed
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

    # room -> who is in it and who belongs, as a room we have to do with shows
    # it, from the join's beginning on (RecordBegin): myOccupantId, subject,
    # occupants (nick -> occupantDict), members, memberList, memberSerial ("Who
    # reads the room"). What we are in it is muc/stay.tcl's, how we came in
    # muc/join.tcl's, what it said of itself Said.
    # Each occupantDict: {nick $n jid $fullJid role $r affiliation $a show $s
    # status $st occupant_id $id}, occupant_id as the stanza had it (Shown
    # withholds it where the room does not vouch)
    variable Rooms -array {}
    # Subjects we sent, by their message's id: {room sent-ms}; ten minutes.
    variable SentSubjects {}

    # room -> the same of a room we follow over MUC/Sub (muc/followed.tcl) and
    # are not in: subject, occupants, myOccupantId (learnt from the echo of our
    # own send), members, memberList, memberSerial, membersAskedAt. Not
    # "joined": everything that needs our presence in the room looks at Rooms
    # alone, whose live traffic takes over while we are in it.
    variable SubRooms -array {}
    # roomJid -> {realBareJid 1 ..}: the members a MUX room marked as
    # guests (NoteGuest).
    variable Guests -array {}

    # How long a room has to answer a join.
    typevariable JoinTimeoutMs 60000
    # The most of a subscribed room's messages held for its disco#info
    # (HoldForSubRoomInfo); past it they are read at once.
    typevariable SUB_HELD_MAX 500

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
    # How long a change of our idle time alone waits (muc/ownpresence.tcl).
    typevariable OwnIdleMs 5000
    # Signs that a room we think we are in no longer has us, each answered
    # with a self-ping rather than the idle wait: a MUC/Sub
    # message from it (HeardAsSubscriber: ejabberd sends none to an account
    # any of whose resources is an occupant), and a message of ours to it that
    # nothing from the room followed within ReflectWaitMs (NoteOwnGroupchat:
    # the room reflects an occupant's groupchat; one from a subscriber that
    # is no occupant it takes, and sends back to no one of ours). A room
    # is pinged so at most once per PingRetryMs (HintPinged: room -> ms).
    typevariable ReflectWaitMs 20000
    typevariable HeldSendMs 30000

    # A `members` call's three lists as they come in, by tag.
    variable MembersPending -array {}

    variable MembersSerial 0

    # Cap on occupants tracked per room; new ones past it are dropped.
    typevariable MaxOccupants 10000

    # Counts every member list asked, for all rooms and joins: a reply is
    # taken only by the ask it answers (Rooms memberSerial), not by a later
    # join's whose entry starts afresh.
    variable MemberSerial 0

    # 1 while an <Unavailable> in its grace is told (emit says no change).
    variable QuietPeople 0
    typevariable AbsentMax 2000
    # roomJid -> {nick usSince}: when each occupant now present came in
    # (our clock, microseconds), for a room that vouches for no occupant
    # ids (HereSince): XEP-0308 §5 takes a correction there from the same
    # nick only for a message sent since that occupant joined.
    variable HereSince -array {}
    # room -> {nick -> the caps ver (caps peerKey) of the occupant's latest
    # presence}: what compose.tcl asks (OccupantFeatures) before it asks a
    # room's private chat for receipts and markers. Memory only; a nick
    # gone from the room answers unknown, and a room's map is started again
    # past twice MaxOccupants.
    variable OccVers -array {}

    option -client -readonly yes

    # What a room's owners, admins and moderators do (muc/roomadmin.tcl).
    component admin
    delegate method OnActionResult to admin
    delegate method request_voice to admin
    delegate method answer_voice_request to admin
    delegate method kick to admin
    delegate method role to admin
    delegate method affiliation to admin
    delegate method get_list to admin
    delegate method get_config to admin
    delegate method set_config to admin
    delegate method cancel_config to admin
    delegate method create_instant to admin
    delegate method set_avatar to admin
    delegate method get_registration to admin
    delegate method set_registration to admin
    delegate method discover_rooms to admin
    delegate method reserved_nick to admin

    # Our server's rooms, and one of our own made there (muc/service.tcl).
    component services
    delegate method ServiceForget to services
    delegate method CreateRoom to services
    delegate method FindService to services

    # Who joined and left, as rows of the chat (muc/membership.tcl).
    component membership
    delegate method UnavailableMembership to membership
    delegate method AffiliationMembership to membership
    delegate method PriorClass to membership
    delegate method MembershipState to membership
    delegate method KeepMembership to membership
    delegate method OwnEvent to membership

    # Whether a room still has us (XEP-0410, muc/selfping.tcl).
    component selfping
    delegate method HeardWas to selfping
    delegate method PingIsOut to selfping
    delegate method FoundOut to selfping
    delegate method PingSoon to selfping
    delegate method CancelPingTimer to selfping
    delegate method EnsurePingTimer to selfping
    delegate method SelfPing to selfping
    delegate method PingOwed to selfping
    delegate method Touch to selfping
    delegate method HeardAt to selfping
    delegate method PingOnHint to selfping
    delegate method HeardAsSubscriber to selfping
    delegate method NoteOwnGroupchat to selfping

    # Our presence in the rooms, our nick there (muc/ownpresence.tcl).
    component ownpresence
    delegate method NicksWrittenNow to ownpresence
    delegate method OwnAgain to ownpresence
    delegate method OwnFresh to ownpresence
    delegate method OwnOwedNow to ownpresence
    delegate method NickSettled to ownpresence
    delegate method NickOver to ownpresence
    delegate method NickTo to ownpresence
    delegate method OwnWent to ownpresence
    delegate method OwnChildren to ownpresence
    delegate method nick to ownpresence
    delegate method status to ownpresence
    delegate method OnSetting to ownpresence
    delegate method SetPresenceExtension to ownpresence
    delegate method NickAskedAt to ownpresence

    # XEP-0317, the commands (hats.tcl).
    component hatverbs
    delegate method hats to hatverbs
    delegate method assigned_hats to hatverbs
    delegate method create_hat to hatverbs
    delegate method destroy_hat to hatverbs
    delegate method assign_hat to hatverbs
    delegate method unassign_hat to hatverbs

    # XEP-0488, invite links (roominvite.tcl).
    component links
    delegate method create_invite_link to links
    delegate method revoke_invite_link to links
    delegate method invite_links to links
    delegate method join_by_link to links

    # XEP-0452 (mentionnotice.tcl).
    component mentions
    delegate method OnMentionNotification to mentions
    delegate method TellMention to mentions

    # XEP-0463 (affiliationversions.tcl).
    component mav
    delegate method MavFollowed to mav
    delegate method MavFeature to mav
    delegate method MavStanza to mav
    delegate method MavRequest to mav

    # Invitations, sent and received (muc/invites.tcl).
    component invites
    delegate method OnDecline to invites
    delegate method VetInvite to invites
    delegate method RequestPending to invites
    delegate method NamesOccupant to invites
    delegate method IsContact to invites
    delegate method InviteBounced to invites
    delegate method AskInvitingAgain to invites
    delegate method InviteCameIn to invites
    delegate method UndoAcceptedInvite to invites
    delegate method invite to invites
    delegate method direct_invite to invites
    delegate method InviteByRoom to invites
    delegate method decline to invites
    delegate method accept_invite to invites
    delegate method decline_invite to invites
    delegate method ArchivedInvite to invites
    delegate method ArchiveVetted to invites
    delegate method OnInvite to invites
    delegate method OnDirectInvite to invites
    delegate method RoomKnownOrAdmitted to invites

    # What we are in a room, and how it ends (muc/stay.tcl).
    component stay
    delegate method Standing to stay
    delegate method DestroyTold to stay
    delegate method PastStayOf to stay
    delegate method Here to stay
    delegate method WasHidden to stay
    delegate method TellFailedJoin to stay
    delegate method StaysOver to stay
    delegate method NotePastStay to stay
    delegate method Entered to stay
    delegate method NextStream to stay
    delegate method TellNeverIn to stay
    delegate method ToldOf to stay
    delegate method Told to stay
    delegate method JoinResult to stay
    delegate method ForgetHidden to stay
    delegate method HiddenCaller to stay
    delegate method EndLeftJoin to stay
    delegate method Gap to stay
    delegate method StateOf to stay
    delegate method NickIs to stay
    delegate method Stream to stay
    delegate method EndJoinResult to stay
    delegate method Begin to stay
    delegate method TakeJoinResult to stay
    delegate method Again to stay
    delegate method In to stay
    delegate method Move to stay
    delegate method Has to stay
    delegate method Pending to stay
    delegate method Leaving to stay
    delegate method Ends to stay
    delegate method SerialOf to stay
    delegate method SerialIs to stay
    delegate method NickIn to stay
    delegate method Meant to stay
    delegate method RefusedAsItIs to stay
    delegate method MeantOrIn to stay
    delegate method TakesFromOutside to stay
    delegate method WaitsOutside to stay
    delegate method OutForNow to stay
    delegate method HeldForJoin to stay
    delegate method MarkedHidden to stay
    delegate method IsHidden to stay
    delegate method SelfLeft to stay
    delegate method CleanupRoom to stay
    delegate method LastIdentity to stay
    delegate method InRoomNow to stay
    delegate method IsKnown to stay
    delegate method IsLeaving to stay

    # A join, from its asking to its answer, and the leave (muc/join.tcl).
    component joins
    delegate method ReservedNodeGone to joins
    delegate method JoinGone to joins
    delegate method LeftBehind to joins
    delegate method JoinAlso to joins
    delegate method SendJoinPresence to joins
    delegate method ArmJoinTimer to joins
    delegate method WroteLive to joins
    delegate method SetJoinClock to joins
    delegate method JoinCarried to joins
    delegate method JoinsForget to joins
    delegate method JoinsOver to joins
    delegate method JoinsAsked to joins
    delegate method JoinBegin to joins
    delegate method JoinEnd to joins
    delegate method PasswordOf to joins
    delegate method IsJoining to joins
    delegate method Unsent to joins
    delegate method TakeJoinBack to joins
    delegate method join to joins
    delegate method JoinIfExists to joins
    delegate method JoinHidden to joins
    delegate method CancelJoinTimer to joins
    delegate method OnConnState to joins
    delegate method HoldJoin to joins
    delegate method ResumeJoin to joins
    delegate method FailJoin to joins
    delegate method AnswerJoin to joins
    delegate method leave to joins
    delegate method OnSelfPresence to joins
    delegate method Abandon to joins

    # A stream that ends, comes fresh or is resumed (muc/streams.tcl).
    component streams
    delegate method OnDisconnect to streams
    delegate method OnFreshStream to streams
    delegate method ReplayPm to streams
    delegate method HeldSendsGo to streams
    delegate method FailHeldPms to streams
    delegate method TakeHeldPm to streams
    delegate method LeaveStale to streams
    delegate method OnResumed to streams

    # Whose an occupant id is (XEP-0421, muc/occupantids.tcl).
    component occids
    delegate method LearnOccupant to occids
    delegate method OccupantJid to occids
    delegate method SameOccupant to occids
    delegate method OccupantIsMe to occids
    delegate method NoteTaken to occids
    delegate method TakenOccupant to occids
    delegate method OccupantIdTaken to occids
    delegate method SenderRealJid to occids
    delegate method KnownOccupantId to occids
    delegate method OccupantRealJid to occids

    # Who writes under a nick without being in the room (muc/subscribernicks.tcl).
    component subnicks
    delegate method SubscriberJid to subnicks
    delegate method AskSubscribers to subnicks
    delegate method NoteSubscribers to subnicks
    delegate method ForgetSubscribers to subnicks

    # Who belongs to a room and is not in it (muc/absent.tcl).
    component absentees
    delegate method AbsentFrom to absentees
    delegate method RecentSenders to absentees
    delegate method ListsKnown to absentees
    delegate method AbsentKey to absentees
    delegate method PersonIdentity to absentees
    delegate method AbsentLinkAll to absentees
    delegate method LeavesOf to absentees
    delegate method Myself to absentees
    delegate method PeopleFetchSoon to absentees
    delegate method SnapshotOf to absentees
    delegate method AbsentExpire to absentees
    delegate method AbsentHideJids to absentees
    delegate method SeesRealJids to absentees
    delegate method AbsentOf to absentees
    delegate method AbsentPut to absentees
    delegate method AbsentFlush to absentees
    delegate method ForgetPeople to absentees
    delegate method AbsentName to absentees
    delegate method AskAbsentAgain to absentees
    delegate method OnSubscriberChanged to absentees
    delegate method OnAbsentSubscribers to absentees
    delegate method LeavesDrop to absentees
    delegate method SnapshotTake to absentees
    delegate method SetPeopleTimes to absentees
    delegate method HatGone to absentees

    # The people of a room, as a host lists them (muc/people.tcl).
    component peoplelist
    delegate method AddPersonField to peoplelist
    delegate method PeopleChanged to peoplelist
    delegate method people to peoplelist
    delegate method person to peoplelist
    delegate method person to peoplelist
    delegate method WithPersonFields to peoplelist

    # What is written to a room, and when it may go (muc/gate.tcl).
    component gates
    delegate method RoomAnswered to gates
    delegate method WaitersPass to gates
    delegate method PmGate to gates
    delegate method LineGate to gates
    delegate method GapClosed to gates
    delegate method FailGateLater to gates
    delegate method WaitersFail to gates
    delegate method WaitersIn to gates
    delegate method WaitersToGate to gates
    delegate method AskWaitersAgain to gates
    delegate method AskRoom to gates

    # What comes from a room, sorted (muc/roomincoming.tcl).
    component incoming
    delegate method RoomAffiliationNotice to incoming
    delegate method OnSubjectMessage to incoming
    delegate method ThreadSubject to incoming
    delegate method OnMessage to incoming
    delegate method Stranger to incoming
    delegate method StrangerFrom to incoming
    delegate method IsOwn to incoming
    delegate method OnGroupchatMessage to incoming
    delegate method OwnByRealJid to incoming

    # A room followed over MUC/Sub alone (muc/followed.tcl).
    component followed
    delegate method FollowedAnew to followed
    delegate method FollowedAsked to followed
    delegate method FollowedInfo to followed
    delegate method Subscribed to followed
    delegate method SubscribedNick to followed
    delegate method SubscribedRooms to followed
    delegate method RoomGone to followed
    delegate method SubRoom to followed
    delegate method FollowedOver to followed
    delegate method HoldForSubRoomInfo to followed
    delegate method NoteSubscribedOccupantId to followed
    delegate method OnSubscribedSubject to followed
    delegate method OnSubscribedConfig to followed
    delegate method OnSubscribedPresence to followed
    delegate method FollowedAffil to followed

    # What a room is, by its own word (muc/roominfo.tcl).
    component roominfo
    delegate method AskInfo to roominfo
    delegate method HasSaid to roominfo
    delegate method HeardAnew to roominfo
    delegate method FetchRoomInfo to roominfo
    delegate method InfoIsOut to roominfo
    delegate method InfoUnheard to roominfo
    delegate method AskInfoOver to roominfo
    delegate method OnlyWasOpen to roominfo
    delegate method AwayOpen to roominfo
    delegate method IsContactNotRoom to roominfo
    delegate method ParseRoomInfo to roominfo
    delegate method InfoOf to roominfo
    delegate method RoomInfoOf to roominfo
    delegate method room_info to roominfo
    delegate method MayHave to roominfo
    delegate method SaidOrdinary to roominfo
    delegate method Restating to roominfo
    delegate method InfoAwaited to roominfo
    delegate method SpaceOf to roominfo
    delegate method LearnKind to roominfo
    delegate method KindOf to roominfo
    delegate method LearnName to roominfo
    delegate method NameOf to roominfo
    delegate method RoomLocked to roominfo
    delegate method SubmitOut to roominfo
    delegate method OnOwnerResult to roominfo
    delegate method OnCancelResult to roominfo
    delegate method ConfigChanged to roominfo
    delegate method TrustsOccupantId to roominfo
    delegate method ShowsRealJids to roominfo
    delegate method KeptFeatures to roominfo
    delegate method KeepFeatures to roominfo
    delegate method ForgetFeatures to roominfo
    delegate method PrivacyOf to roominfo
    delegate method Heard to roominfo
    delegate method LearnFeatures to roominfo
    delegate method TellHeard to roominfo
    delegate method RoomReasons to roominfo
    delegate method RejoinAsks to roominfo
    delegate method AskInfoAgain to roominfo

    constructor args {
        $self configurelist $args
        set client $options(-client)
        install roominfo using tacky_muc_roominfo $self.roominfo -client $client -muc $self
        install followed using tacky_muc_followed $self.followed -client $client -muc $self
        install incoming using tacky_muc_incoming $self.incoming -client $client -muc $self
        install gates using tacky_muc_gates $self.gates -client $client -muc $self
        install peoplelist using tacky_muc_peoplelist $self.peoplelist -client $client -muc $self
        install absentees using tacky_muc_absentees $self.absentees -client $client -muc $self
        install subnicks using tacky_muc_subnicks $self.subnicks -client $client -muc $self
        install occids using tacky_muc_occids $self.occids -client $client -muc $self
        install streams using tacky_muc_streams $self.streams -client $client -muc $self
        install joins using tacky_muc_joins $self.joins -client $client -muc $self
        install stay using tacky_muc_stay $self.stay -client $client -muc $self
        install invites using tacky_muc_invites $self.invites -client $client -muc $self
        install mav using tacky_muc_mav $self.mav -client $client -muc $self
        install mentions using tacky_muc_mentions $self.mentions -client $client -muc $self
        install links using tacky_muc_links $self.links -client $client -muc $self
        install hatverbs using tacky_muc_hatverbs $self.hatverbs -client $client -muc $self
        install ownpresence using tacky_muc_ownpresence $self.ownpresence -client $client -muc $self
        install selfping using tacky_muc_selfping $self.selfping -client $client -muc $self
        install membership using tacky_muc_membership $self.membership -client $client -muc $self
        install services using tacky_muc_services $self.services -client $client -muc $self
        install admin using tacky_muc_admin $self.admin -client $client -muc $self
        $client bus subscribe $self <Disconnect> [list $streams OnDisconnect]
        $client bus subscribe $self <Resumed> [list $streams OnResumed]
        $client bus subscribe $self <Ready> [list $streams OnFreshStream]
        $client bus subscribe $self conn:<State> [list $joins OnConnState]
        # Our presence's changes reach the rooms (the header).
        $client bus subscribe $self presence:<Own> [list $ownpresence OwnChanged]
        $client bus subscribe $self messagestore:<Inserted> [list $absentees OnStoreInserted]
        $client bus subscribe $self message:<Cleared> [list $absentees OnStoreInserted]
        $client bus subscribe $self <DiscoChanged> [list $ownpresence OwnCapsChanged]
        # XEP-0045 6.1 and XEP-0249 2: a client that joins rooms and takes
        # direct invitations says so.
        $client caps addFeature http://jabber.org/protocol/muc
        $client caps addFeature jabber:x:conference
    }

    destructor {
        catch {$client bus unsubscribe $self}
        catch {$admin destroy}
        foreach r [array names Rooms] { $joins CancelJoinTimer $r }
        catch {$services destroy}
        catch {$membership destroy}
        catch {$selfping destroy}
        catch {$ownpresence destroy}
        catch {$hatverbs destroy}
        catch {$links destroy}
        catch {$mentions destroy}
        catch {$mav destroy}
        catch {$invites destroy}
        catch {$stay destroy}
        catch {$joins destroy}
        catch {$streams destroy}
        catch {$occids destroy}
        catch {$subnicks destroy}
        catch {$absentees destroy}
        catch {$peoplelist destroy}
        catch {$gates destroy}
        catch {$incoming destroy}
        catch {$followed destroy}
        catch {$roominfo destroy}
    }

    # =====================================================================
    # Room information (XEP-0045 6.4: the room's disco#info)
    # =====================================================================
    # Asked on joining (before the join presence), again once in when the
    # room did not answer then (a room the join creates), and whenever the
    # room says its configuration changed. Each answer is told as
    # <RoomInfo> and kept for room_info.

    # What an answer to that says by its identities, which is what an address
    # is: {answered conference text gateway account name}. answered 0: no
    # result, nothing said. conference: a room or a room service (XEP-0045),
    # text: one for text; name, the first such one's. account: a user's
    # (XEP-0030's account, or the pep service of one).
    proc InfoSays {stanza} {
        set says [dict create answered 0 conference 0 text 0 gateway 0 account 0 name ""]
        if {[xsearch $stanza -get @type] ne "result"} { return $says }
        set query [lindex [xsearch $stanza query -ns http://jabber.org/protocol/disco#info] 0]
        if {$query eq ""} { return $says }
        dict set says answered 1
        xsearch $query identity -script i {
            set type_ [xsearch $i -get @type]
            switch -- [xsearch $i -get @category] {
                conference {
                    if {![dict get $says conference]} { dict set says name [xsearch $i -get @name] }
                    dict set says conference 1
                    if {$type_ eq "text"} { dict set says text 1 }
                }
                gateway { dict set says gateway 1 }
                account { dict set says account 1 }
                pubsub { if {$type_ eq "pep"} { dict set says account 1 } }
            }
        }
        return $says
    }

    # The room's disco#info answered with an error or timed out: asked
    # again, InfoRetryMs apart, while we stay in the room and it has not
    # answered (what it vouches for waits on it: TrustsOccupantId). The
    # waits grow to half an hour, about 45 minutes in all. item-not-found
    # and gone are a room the join creates (asked
    # again once in) or none at all.
    typevariable InfoRetryMs {5000 30000 120000 600000 1800000}

    # Whether a disco#info answer is a user account's (identity account,
    # or a PEP service, and no conference): a JID that is no room
    # (XEP-0045 6.4: a room answers with a conference identity).
    proc IsAccountInfo {stanza} {
        set says [InfoSays $stanza]
        expr {[dict get $says account] && ![dict get $says conference]}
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
        if {[$stay MarkedHidden $roomJid]} { return "" }
        if {[info exists Rooms($roomJid)]} { return Rooms }
        if {[info exists SubRooms($roomJid)]} { return SubRooms }
        return ""
    }

    # How far before the newest stored row a join without the room's
    # archive asks the history from (ReadRoomHistory), in seconds.
    typevariable RoomHistoryMarginS 300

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
        if {[$stay MarkedHidden $roomJid]} return
        $absentees PeopleFetchSoon $roomJid
        set info [$roominfo InfoOf $roomJid]
        if {[dict get $info fetched] && ![dict getdef $info conference 1]} {
            $roominfo ForgetFeatures $roomJid
            $roominfo TellHeard $roomJid
        } elseif {[dict get $info fetched]} {
            set was [$roominfo RoomReasons $roomJid 1]
            $roominfo KeepFeatures $roomJid [dict get $info features]
            set reasons [$roominfo RoomReasons $roomJid]
            if {$reasons ne $was} {
                $client bus publish muc:<PrivacyChanged> -jid $roomJid \
                    -was $was -reasons $reasons
            }
            # Its first word here: what waited to know goes on (Heard).
            if {$was eq "unknown"} { $roominfo TellHeard $roomJid }
        }
        set home [$self MembersHome $roomJid]
        if {$home eq ""} return
        upvar 0 ${home}($roomJid) room
        if {[llength [$roominfo RoomReasons $roomJid]]} {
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
                && (($home eq "Rooms" && [$stay Has $roomJid]) || [$self SubChannel $roomJid])} {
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
        expr {[$self MembersHome $roomJid] eq "SubRooms" && [$client ask of listsFromOutside $roomJid]}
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
              && [$followed Subscribed $roomJid]}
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
            if {[$stay MarkedHidden $roomJid]} return
            $followed SubRoom $roomJid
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
    # once we are in (omemo PlanRoom). A followed
    # channel that refused is not asked again for MEMBERS_AGAIN_MS: what
    # waits for it is driven again by each answer.
    typevariable MEMBERS_AGAIN_MS 10000
    method FetchMembers {roomJid} {
        set home [$self MembersHome $roomJid]
        set alone [$self FollowedAlone $roomJid]
        if {$home ne "Rooms" && !$alone && ![$self SubChannel $roomJid]} return
        if {$home eq "Rooms" && ![$stay Here $roomJid]} return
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
        if {[llength [$roominfo RoomReasons $roomJid]]} { return 0 }
        set real [$occids OccupantRealJid $occ]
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
        $peoplelist PeopleChanged $roomJid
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
        if {$list in {presence partial} && ![$stay Here $roomJid]} { set list none }
        return [dict create list $list members [dict get $room members]]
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
        set cached [$mav MavMembers $roomJid]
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
                dict set st error [$admin ActionErrorText \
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
        list [dict get $occ occupant_id] [$occids OccupantRealJid $occ]
    }

    # The nick of the occupant here a XEP-0513 mention names: the one under
    # $occId where the room vouches for occupant ids, else the one whose
    # real JID is $real; "" when neither is here.
    method NickOfMention {roomJid occId real} {
        set roomJid [jid norm $roomJid]
        set occs [$self OccupantsOf $roomJid]
        if {$occId ne "" && [$roominfo TrustsOccupantId $roomJid]} {
            dict for {nick occ} $occs {
                if {[dict get $occ occupant_id] eq $occId} { return $nick }
            }
            return ""
        }
        if {$real eq ""} { return "" }
        dict for {nick occ} $occs {
            if {[$occids OccupantRealJid $occ] eq $real} { return $nick }
        }
        return ""
    }

    # Every event of a hidden room goes to the bus alone, as mucHidden:<Event>:
    # bookmarks, the stores and the host never hear of it. Hidden only
    # while we are in it, or reporting it gone (its state already dropped):
    # a room we are subscribed to is never a hidden room's leftover.
    method emit {module event args} {
        set room [if {[dict exists $args -jid]} {dict get $args -jid}]
        if {$room ne "" && [$stay MarkedHidden $room]
                && ([info exists Rooms($room)] || ![$followed Subscribed $room])} {
            $client bus publish mucHidden:$event {*}$args
            return
        }
        $client emit $module $event {*}$args
        if {$room eq ""} return
        switch -- $event {
            <Presence> {
                if {[dict exists $args -nick] && [dict exists $args -occupant]} {
                    $absentees LeaveBack $room [dict get $args -nick] [dict get $args -occupant]
                }
            }
            <Joined> {
                $absentees SnapshotDrop $room 0
                $absentees PeopleFetchSoon $room
            }
            <AffiliationChanged> {
                catch {$absentees AbsentAffiliation $room [dict get $args -target] \
                    [dict get $args -affiliation]}
            }
        }
        if {$event in {<Presence> <Unavailable> <NickChanged>
                <Joined> <Left> <Destroyed> <AffiliationChanged>}
                && !$QuietPeople} {
            $peoplelist PeopleChanged $room
        }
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

    method subject {args} {
        array set opts $args
        # The room's only word on one it does not take is an error message
        # with its id: told as <SubjectFailed> (SubjectRefused).
        set now [tacky::clock milliseconds]
        set SentSubjects [dict filter $SentSubjects script {- v} { expr {$now - [lindex $v 1] <= 600000} }]
        set id [new_wire_id]
        dict set SentSubjects $id [list [jid norm $opts(-jid)] $now]
        $client write [j message -to $opts(-jid) -type groupchat -id $id {
            j subject -body $opts(-body)
        }]
    }

    # An error to a subject of ours, from the room itself: told, and 1. (An
    # occupant's comes from an address with a resource.)
    method SubjectRefused {from stanza} {
        set id [xsearch $stanza -get @id]
        if {$id eq "" || ![dict exists $SentSubjects $id] || [jid resource $from] ne ""
                || [jid norm $from] ne [lindex [dict get $SentSubjects $id] 0]} { return 0 }
        dict unset SentSubjects $id
        $self emit muc <SubjectFailed> -jid [jid norm $from] {*}[::tacky::xmpp::refusal::told $stanza]
        return 1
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
        set before [$stay SerialOf [jid norm $opts(-jid)]]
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
                    ? [$stay SerialIs $roomJid $before] : ![$stay DestroyTold $roomJid]} {
                $self RoomDestroyed $roomJid $altRoom $reason
            }
            $stay DestroyTold $roomJid 0
        }
        $admin OnActionResult $command $onerror $stanza
    }

    # The room is gone (its <destroy/>, or our destroy_room's answer): a
    # join it cuts short is a failed join, and we are out of it.
    method RoomDestroyed {roomJid altRoom reason} {
        $stay Ends $roomJid destroyed -text "The room was destroyed" -answer destroyed \
            -altRoom $altRoom -reason $reason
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

    # The same of a room we follow (SubRooms), whose entry is made, begins again
    # on another stream, and goes with what muc/followed.tcl keeps of it.
    method SubBegin {roomJid} {
        set SubRooms($roomJid) [dict create subject "" occupants {} myOccupantId "" members {}]
    }

    method SubFresh {roomJid} {
        dict set SubRooms($roomJid) occupants {}
        dict set SubRooms($roomJid) members {}
        dict set SubRooms($roomJid) memberList none
    }

    method SubEnd {roomJid} { unset -nocomplain SubRooms($roomJid) }

    method SubOccupants {roomJid} { dict get $SubRooms($roomJid) occupants }

    method SubPut {roomJid nick occupant} { dict set SubRooms($roomJid) occupants $nick $occupant }

    method SubDrop {roomJid nick} { dict unset SubRooms($roomJid) occupants $nick }

    method SubOurIdIs {roomJid occId} { dict set SubRooms($roomJid) myOccupantId $occId }

    # One of them as last heard of; gone; all of them.
    method PutOccupant {roomJid nick occupant} { dict set Rooms($roomJid) occupants $nick $occupant }

    # When they came in (HereSince) goes with them, or it would grow by every
    # nick that ever came by.
    method DropOccupant {roomJid nick} {
        dict unset Rooms($roomJid) occupants $nick
        if {[info exists HereSince($roomJid)]} { dict unset HereSince($roomJid) $nick }
    }

    method NoOccupants {roomJid} {
        dict set Rooms($roomJid) occupants [dict create]
        unset -nocomplain HereSince($roomJid)
    }

    # Its subject; a room's we follow too, for after we leave it.
    method SubjectIs {roomJid subject} {
        if {[info exists Rooms($roomJid)]} { dict set Rooms($roomJid) subject $subject }
        if {[info exists SubRooms($roomJid)]} { dict set SubRooms($roomJid) subject $subject }
    }

    # Our occupant id in it, as our own presence has it.
    method OurIdIs {roomJid occId} { dict set Rooms($roomJid) myOccupantId $occId }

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
        if {[$roominfo TrustsOccupantId $roomJid]} {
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
    # compose.tcl asks it of a private chat's partner (SignalsAsked).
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
        if {![info exists Rooms($jid)]} { return [$followed SubscribedNick $jid] }
        return [$stay NickIn $jid]
    }

    # Our own XEP-0421 occupant-id in the room, captured from self-presence.
    # Non-empty iff the room vouches for occupant ids (TrustsOccupantId: its
    # disco#info answered and advertises urn:xmpp:occupant-id:0) and
    # stamped one on our presence; "" otherwise -- in a room that does not,
    # or has not answered yet, an occupant-id is whatever the sender wrote.
    tackymethod my_occupant_id {args} {
        set jid [jid norm [dict get $args -jid]]
        if {![$roominfo TrustsOccupantId $jid]} {return ""}
        if {[info exists Rooms($jid)]} { return [dict get $Rooms($jid) myOccupantId] }
        return [dict get $SubRooms($jid) myOccupantId]
    }

    # What a room is and who is in it, from the join's beginning on: its record,
    # and what the parts keep of it.
    method RecordBegin {roomJid occupants hidden} {
        $roominfo InfoBegin $roomJid $hidden
        set Rooms($roomJid) [dict create myOccupantId "" subject "" occupants $occupants \
            members {} memberList none memberSerial 0]
    }

    method PartsBegin {roomJid} {
        $selfping PingBegin $roomJid
        $ownpresence OwnBegin $roomJid
        $mav MavBegin $roomJid
    }

    method PartsEnd {roomJid} {
        unset -nocomplain Rooms($roomJid)
        $roominfo InfoEnd $roomJid
        $selfping PingEnd $roomJid
        $ownpresence OwnEnd $roomJid
        $mav MavEnd $roomJid
    }

    # A stay is over: what was heard in it. The next asks the room's lists
    # again.
    method StayForgotten {roomJid} {
        unset -nocomplain HereSince($roomJid)
        $absentees AskAbsentAgain $roomJid
    }

    # Our occupant id in it, "" where the room does not vouch for its ids.
    method VouchedId {roomJid} {
        if {[$roominfo TrustsOccupantId $roomJid]} { dict get $Rooms($roomJid) myOccupantId }
    }

    # A room we follow over MUC/Sub (SubRooms); our affiliation there.
    method Follows {roomJid} { info exists SubRooms($roomJid) }

    # Our nick and our occupant id in a room we have a record of, or follow.
    method OurNickIn {roomJid} {
        if {[info exists Rooms($roomJid)]} { return [$stay NickIn $roomJid] }
        $followed SubscribedNick $roomJid
    }

    method OurIdIn {roomJid} {
        if {[info exists Rooms($roomJid)]} { return [dict get $Rooms($roomJid) myOccupantId] }
        if {[info exists SubRooms($roomJid)]} { dict get $SubRooms($roomJid) myOccupantId }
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
        return [$stay Has $jid]
    }

    # Every room this client is in or joining, as {room nick ...}: what a
    # client handing its stream over leaves (tacky_client HandOver).
    method Occupancies {} {
        set out {}
        foreach jid [array names Rooms] {
            lappend out $jid [$stay NickIn $jid]
        }
        return $out
    }

    tackymethod rooms {args} {
        set result {}
        foreach jid [array names Rooms] {
            if {[$stay Has $jid] && ![$stay MarkedHidden $jid]} {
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
            $selfping Touch $roomJid
            # A hidden room (a group call's) is tacky's own: no avatar of
            # it is fetched or shown, as nothing else it says is.
            if {[$stay MarkedHidden $roomJid]} return
            $client avatar OnVCardPresence $roomJid $stanza
            return
        }

        set roomJid [jid norm [jid bare $from]]
        set nick [jid resource $from]

        # Only process if we're tracking this room
        if {![info exists Rooms($roomJid)]} {
            $joins AbandonedJoinAnswered $roomJid $nick $stanza
            return
        }
        $selfping Touch $roomJid

        set type_ [xsearch $stanza -get @type]

        # Handle error presences early
        if {$type_ eq "error"} {
            $joins OnPresenceError $roomJid $nick $stanza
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
            $joins OnSelfPresence $roomJid $nick $stanza $mucX $codes
        } else {
            $self OnOccupantPresence $roomJid $nick $stanza $mucX
        }
    }

    # Whether a nick is ours is asked in three ways, and which one a place
    # uses is part of what it means:
    #   NamesUs   is this presence about us: to the letter, or as the server
    #             writes our nick where 110 says that it is ours
    #   SameNick  is this the answer to what we asked (a join, a change of
    #             nick) under a nick the server may write its own way
    #   eq        the rest: two nicks of ours as we wrote them, or two as the
    #             server wrote them (`stray`, the roster's)

    # Whether two nicks are one as a server's resourceprep writes it: what it
    # maps to nothing (an emoji's VS16 or ZWJ) out, the rest in NFKC. No nick
    # ("") is none's.
    proc SameNick {a b} {
        if {$a eq "" || $b eq ""} { return 0 }
        expr {$a eq $b || [::jid::Nfkc [::jid::NickMapped $a]] eq [::jid::Nfkc [::jid::NickMapped $b]]}
    }

    # Whether $nick is the one we have in the room, or asked for: as the
    # server writes it (SameNick) where 110 says that the presence is ours,
    # to the letter without, as another occupant may have a nick like ours.
    method NamesUs {roomJid nick codes} {
        set mine [$stay NickIn $roomJid]
        expr {$nick eq $mine || 110 in $codes && [SameNick $nick $mine]}
    }

    # What the room said of our own standing in it, for mux (the end of a
    # MUX membership): muc:<OwnStanding> -jid -affiliation -destroyed, from
    # a presence of our own occupant in a room we are in or joining, never
    # from another occupant's.
    method OwnStanding {roomJid affiliation {destroyed 0}} {
        if {[$stay MarkedHidden $roomJid]} return
        $client bus publish muc:<OwnStanding> -jid $roomJid -affiliation $affiliation \
            -destroyed $destroyed
    }

    # The raw presence, for a module reading its own elements in it
    # (muc:presence, mucHidden:presence for a hidden room).
    method PublishStanza {roomJid nick isSelf stanza} {
        if {![info exists Rooms($roomJid)]} return
        set bus [expr {[$stay MarkedHidden $roomJid] ? "mucHidden" : "muc"}]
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
        } elseif {[$stay Has $roomJid]
                && [dict get $Rooms($roomJid) occupants $nick affiliation] ne ""} {
            # An occupant's affiliation changed while we are in (a join's
            # own presences are first seen, never a change).
            $membership AffiliationMembership $roomJid $nick [$occids OccupantRealJid $occupant] \
                [MemberClass [dict get $Rooms($roomJid) occupants $nick affiliation]] \
                [dict get $occupant affiliation] $stanza \
                [xsearch $mucX item actor -get @nick]
        }
        $self NoteOccupantVer $roomJid $nick $stanza
        dict set Rooms($roomJid) occupants $nick $occupant
        if {[$stay Pending $roomJid]} { $stay ToldOf $roomJid 1 }
        $occids LearnOccupant $roomJid $occupant
        $mav MavStanza $roomJid $stanza
        $self NoteOccupant $roomJid $occupant
        if {![$stay MarkedHidden $roomJid]} {
            $client avatar OnVCardPresence [xsearch $stanza -get @from] $stanza
        }
        $self emit muc <Presence> -jid $roomJid -nick $nick \
            -occupant [$self WithCaps $roomJid $occupant]
        # Ours without 110 (a role or affiliation change some servers send
        # so) moves the others' caps all the same.
        if {[$stay Has $roomJid] && [$self NamesUs $roomJid $nick {}]} {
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
        set nick [$stay NickIn $roomJid]
        dict for {onick occ} [dict get $Rooms($roomJid) occupants] {
            if {$onick eq $nick} continue   ;# (the roster's own key)
            $self emit muc <Presence> -jid $roomJid -nick $onick \
                -occupant [$self WithCaps $roomJid $occ]
        }
    }

    method OnUnavailable {roomJid nick stanza mucX} {
        $mav MavStanza $roomJid $stanza
        set codes [$self ParseStatusCodes $mucX]
        # 110 marks presence about us, but some servers leave it off a
        # removal (MongooseIM's kick carries only 307). A room's nick is
        # one occupant's, so unavailable from our own nick is about us --
        # once the room has us under it: while a join is pending, one with
        # no status code is the occupant there before us (Prosody 13's "you
        # are joining pre-existing session", our other device's nick), not
        # us.
        set isSelf [expr {110 in $codes
            || ([$self NamesUs $roomJid $nick $codes]
                && ([$stay Has $roomJid] || [llength $codes]))}]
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
        if {110 in $codes && [$stay Pending $roomJid]
                && (![$self NamesUs $roomJid $nick $codes]
                    || [string match ml* [xsearch $stanza -get @id]]
                    || $nick eq [$joins StrayOf $roomJid]
                    || (![$stay Leaving $roomJid] && 332 ni $codes
                        && ![llength [xsearch $mucX destroy]]))} {
            $joins EarlierStayOver $roomJid $nick $codes $mucX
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
        if {!$isSelf && 303 ni $codes && [$stay Has $roomJid]
                && [SameNick $nick [$ownpresence NickTo $roomJid]]} {
            jlog debug "$roomJid: $nick, which our nick change joins, is not leaving"
            return
        }

        # Nick change (status 303)
        if {303 in $codes
                && [$self Renamed $roomJid $nick $isSelf $occupant $codes $mucX $stanza]} return

        # Remove from occupants, in place: a copy of them held here would
        # have the write copy the whole room for each occupant leaving.
        set prev [dict getdef [dict get $Rooms($roomJid) occupants] $nick $occupant]
        $self DropOccupant $roomJid $nick

        # Kicked (307)
        if {307 in $codes && !(333 in $codes)} {
            $self emit muc <Kicked> -jid $roomJid -nick $nick -actor $actor -reason $reason
        }

        # Banned (301)
        if {301 in $codes} {
            $self emit muc <Banned> -jid $roomJid -nick $nick -actor $actor -reason $reason
        }

        if {$isSelf} {
            $self WeAreOut $roomJid $nick $occupant $codes
        } else {
            $self OccupantOut $roomJid $nick $occupant $prev $codes $reason $mucX $stanza
        }
    }

    # An occupant, or we ($isSelf), under another nick from now on (303). 1
    # when that is all there is to it, 0 when it reads as a departure.
    method Renamed {roomJid nick isSelf occupant codes mucX stanza} {
        set newNick [xsearch $mucX item -get @nick]
        if {!$isSelf && [$stay Has $roomJid]} {
            $membership UnavailableMembership $roomJid $nick $occupant $codes $mucX $stanza
        }
        # A subscriber under the old nick is this occupant (AbsentLink).
        if {!$isSelf} {
            set was [dict getdef [dict get $Rooms($roomJid) occupants] $nick $occupant]
            if {[$occids OccupantRealJid $was] eq ""
                    && [dict get [$self Shown $roomJid $was] occupant_id] ne ""} {
                $absentees AbsentLink $roomJid $nick [dict get $was occupant_id]
            }
        }
        # Remove old nick from occupants (in place, as below)
        $self DropOccupant $roomJid $nick

        if {$newNick ne "" && [jid valid $roomJid/$newNick]} {
            if {$isSelf} {
                $stay NickIs $roomJid $newNick
                # Our subscription under the old nick is us under the
                # new one (AbsentSelfRenamed).
                if {[$absentees AbsentSelfRenamed $roomJid $nick $newNick]} {
                    $peoplelist PeopleChanged $roomJid
                }
            }
            $self emit muc <NickChanged> -jid $roomJid -oldNick $nick -newNick $newNick -self $isSelf
            return 1
        }
        # A 303 naming no new nick (or none a room could give) has
        # nothing to rename to. Ours stays until the room's presence
        # under the new one (with 110) sets it -- we are still in the
        # room; another occupant's reads as a departure.
        jlog debug "$roomJid: status 303 for $nick without a usable new nick"
        if {$isSelf} { return 1 }
        return 0
    }

    # The room has us no more: put out, or as we asked.
    method WeAreOut {roomJid nick occupant codes} {
        set ours [$self NamesUs $roomJid $nick $codes]
        $stay SelfLeft $roomJid \
            [expr {![$stay Leaving $roomJid]}] $codes
        # Put out for good: a subscription to the room goes with it
        # (a ban), or is the mucsub module's to judge (a kick).
        if {301 in $codes} {
            $followed RoomGone $roomJid banned
        } elseif {307 in $codes && !(333 in $codes)} {
            $followed RoomGone $roomJid kicked
        }
        # Put out for our affiliation (banned, or no member any more).
        if {$ours && (301 in $codes || 321 in $codes)} {
            $self OwnStanding $roomJid [dict get $occupant affiliation]
        }
    }

    # Another occupant is out ($prev as they were here, $occupant as the
    # presence describes them).
    method OccupantOut {roomJid nick occupant prev codes reason mucX stanza} {
        if {[$stay Has $roomJid] && 303 ni $codes} {
            $membership UnavailableMembership $roomJid $nick $occupant $codes $mucX $stanza
        }
        $self NoteUnavailable $roomJid $occupant
        set QuietPeople [expr {![$stay MarkedHidden $roomJid]
            && [$absentees NoteLeave $roomJid $nick $prev $occupant $codes]}]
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

    proc MemberClass {affil} {
        switch -- $affil {
            owner - admin - member { return in }
            none { return out }
            outcast { return outcast }
        }
        return ""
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
        $client ask of marksGuests $roomJid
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
        if {![$roominfo TrustsOccupantId $roomJid]} {
            dict set occupant occupant_id ""
        }
        # XEP-0317: hats only from a room that has them; anywhere else a
        # <hats/> is what the occupant put in their own presence.
        set hats [dict getdef $occupant hats {}]
        dict unset occupant hats
        if {[llength $hats] && [$roominfo HasHats $roomJid]} {
            dict set occupant hats [::tacky::hats::wire $hats]
        }
        return $occupant
    }

    method ParseStatusCodes {mucX} {
        set codes {}
        xsearch $mucX status -script snode {
            set code [xsearch $snode -get @code]
            if {[regexp {^[0-9]{3}$} $code]} { lappend codes [scan $code %d] }
        }
        return $codes
    }

    method MyOccupantField {jid field} {
        if {![info exists Rooms($jid)]} {return ""}
        set nick [$stay NickIn $jid]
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
        list [$stay NickIn $jid] \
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
        if {![$stay Has $roomJid]} {
            return $caps
        }
        set myRole [$self MyOccupantField $roomJid role]
        set myAffil [$self MyOccupantField $roomJid affiliation]
        set real [dict getdef $e jid ""]
        if {$real eq "" || $real eq [lindex [$absentees Myself $roomJid] 0]} { return $caps }
        set caps [$self OccupantCaps $myRole $myAffil [dict create role none \
            affiliation [dict getdef $e affiliation none] jid $real]]
        foreach k {kick make_moderator revoke_moderator grant_voice revoke_voice} {
            dict set caps $k 0
        }
        if {[dict getdef $e subscribed 0]
                && ($myRole eq "moderator" || $myAffil in {owner admin})
                && "urn:xmpp:mucsub:0" in [dict get [$roominfo InfoOf $roomJid] features]} {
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
        set myNick [$stay NickIn $roomJid]
        if {$myNick eq "" || [dict get $occupant nick] eq $myNick} {
            dict set occupant caps [$self EmptyCaps]
            return $occupant
        }
        set myRole [$self MyOccupantField $roomJid role]
        set myAffil [$self MyOccupantField $roomJid affiliation]
        dict set occupant caps [$self OccupantCaps $myRole $myAffil $occupant]
        return $occupant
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

    method Refuse {onerror text} {
        if {$onerror ne ""} { {*}$onerror $text } else { jlog warn "muc: $text" }
    }
}

# The parts, once the type and its namespace are there.
source [file join [file dirname [info script]] muc/roomadmin.tcl]
source [file join [file dirname [info script]] muc/service.tcl]
source [file join [file dirname [info script]] muc/membership.tcl]
source [file join [file dirname [info script]] muc/selfping.tcl]
source [file join [file dirname [info script]] muc/ownpresence.tcl]
source [file join [file dirname [info script]] muc/invites.tcl]
source [file join [file dirname [info script]] muc/stay.tcl]
source [file join [file dirname [info script]] muc/join.tcl]
source [file join [file dirname [info script]] muc/streams.tcl]
source [file join [file dirname [info script]] muc/occupantids.tcl]
source [file join [file dirname [info script]] muc/absent.tcl]
source [file join [file dirname [info script]] muc/subscribernicks.tcl]
source [file join [file dirname [info script]] muc/people.tcl]
source [file join [file dirname [info script]] muc/gate.tcl]
source [file join [file dirname [info script]] muc/roomincoming.tcl]
source [file join [file dirname [info script]] muc/followed.tcl]
source [file join [file dirname [info script]] muc/roominfo.tcl]
