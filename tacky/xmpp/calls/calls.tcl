# Voice calls (XEP-0166/0167/0176). Signaling - Jingle, JMI, SDP conversion,
# call state - lives here; the media itself is behind `tacky::media`, whose
# active backend owns ICE/DTLS/RTP and the mic/speaker/camera path. XEP-0353
# Jingle Message Initiation rings the right device without GUI-side resource
# discovery.
#
# tacky calls start  -acc $jid -to <bare jid> ?-command $cb?   ;# returns sid
# tacky calls accept -acc $jid -sid $sid   ;# leaves a group or voice call we are in first (OneCall)
# tacky calls reject -acc $jid -sid $sid ?-reason decline?
# tacky calls hangup -acc $jid -sid $sid ?-reason success?
#
# tacky calls set_hold -acc $jid -sid $sid -on 0|1              ;# XEP-0167 hold/unhold
# tacky calls set_mute -acc $jid -sid $sid -on 0|1 ?-media audio|video?  ;# mute/unmute
#
# tacky calls set_devices         -acc $jid -sid $sid ?-input $id? ?-output $id?
#   ;# per-call device override; does not touch the persisted preference.
#
# tacky calls list   -acc $jid ?-command $cb?
#   ;# -> one dict per live call: sid peer direction state peer_ringing
#
# tacky calls set_screen_share -acc $jid -sid $sid -enabled 0|1
#   ;# XEP-0507 (since 1.2.0): the video contents' category told the peer
# tacky calls conference_info  -acc $jid -sid $sid
#   ;# XEP-0298 Coin (since 1.2.0): what the call's mixer last said
#
# tacky listen calls <Renegotiated>    $cmd  ;# -sid $sid -video_local B -video_remote B ?-rejected 1 -reason R?
#   ;# (since 1.2.0) a content-add / content-accept / content-reject /
#   ;# content-remove exchange is over: video added to or taken from a
#   ;# running call, see "Renegotiation" below; or (since 1.5.0) the peer
#   ;# took our video call without its video
#
# Enumeration and the persisted preferred device + volume live on the
# process-global `audio` module (see tacky/xmpp/calls/audio.tcl). Volume
# has no per-call override — `tacky audio set_volume` is the only knob.
#
# tacky listen calls <Outgoing>        $cmd  ;# -sid $sid -to $jid -video 0|1
# tacky listen calls <Incoming>        $cmd  ;# -sid $sid -from $jid -video 0|1
#   (a XEP-0353 propose, or since 1.3.0 an XEP-0482 <invite><jingle sid/>:
#   see "XEP-0482 invites to a direct Jingle session" below)
# tacky listen calls <Ringing>         $cmd  ;# -sid $sid          (caller side: peer device alerting)
# tacky listen calls <Active>          $cmd  ;# -sid $sid -since $us  (RTP flowing; -since is when it
#                                            ;#   first did, in microseconds, kept across an ICE restart)
# tacky listen calls <Ended>           $cmd  ;# -sid $sid -outcome $o -direction in|out -duration_ms $n -video $b -peer $jid -timestamp $t ?-reason tie-break?  (terminal — normal teardown)
# tacky listen calls <Failed>          $cmd  ;# same fields, -outcome failed, -reason $text  (terminal — unrecoverable)
#
# -outcome names how it ended: ended (connected, then hung up; -duration_ms
# is the connected time), missed (incoming, nobody here answered), unanswered
# (outgoing, the peer never answered), declined (incoming: by us; outgoing: by
# the peer; the record's reason other_device when another device of ours
# declined it), failed, other_device (a sibling device of ours took or ended
# it). The same record goes into the peer's chat as a history row through
# `message log_call`, whose content is {type call state direction duration_ms
# video sid reason}: what a front end draws as "Outgoing call, 3 min" or
# "Missed call" in the conversation, Dino-style. Local only: MAM never
# returns a call, so each device logs the calls it saw. An unanswered call
# rings for RING_TIMEOUT_MS and is then missed (incoming: rejected with
# <timeout/>, so the caller hears it at once) or retracted and unanswered
# (outgoing). One call at a time: a propose while any call is up (a group
# call's legs included) is rejected with <busy/> and missed without
# ringing. A ring nobody here answered -- retracted, timed out or turned
# away busy -- also goes on the bus as calls:<Missed> (-sid -from -video
# -reason -timestamp), which notify.tcl turns into notify <MissedCall> by
# the chat's mute.
# tacky listen calls <Warning>         $cmd  ;# -sid $sid -reason $text  (non-fatal; call continues)
# tacky listen calls <PeerState>       $cmd  ;# -sid $sid -held B -audio_muted B -video_muted B
#                                            ;#   (the peer's XEP-0167 hold and mute, whole state)
# tacky listen calls <Encryption>      $cmd  ;# -sid $sid -encryption omemo -device D -fingerprint F -trust T
#                                            ;#   (the peer's DTLS fingerprint was opened with OMEMO)
# tacky listen calls <Security>        $cmd  ;# -sid $sid -encryption none|omemo|clear -device D -fingerprint F -trust T
#                                            ;#   -sas {i0 .. i6} -sas_emoji {..} -sas_names {..} -dtls_local L -dtls_remote R
#                                            ;#   (both DTLS fingerprints are known: the short authentication
#                                            ;#   string the two sides compare aloud, see "The SAS" below;
#                                            ;#   on a gateway's call its network's emoji instead, -sas {}
#                                            ;#   and the names empty, see "A gateway's SAS")
#
# Caller:
#   start
#     -> state=proposed, emit <Outgoing>
#     -> send <message><propose sid/></message> to bare JID
#   <- <message><ringing sid/></message> from full JID
#     -> emit <Ringing> (informational; internal state stays proposed)
#   <- <message><proceed sid/></message> from full JID
#     -> state=proceeded, peer=full JID
#     -> $client extdisco fetch (XEP-0215; async) returns ICE server list
#     -> createPeer + sendrecv audio track, attachAudio,
#        setLocalDescription
#     -> localDescription(offer)       -> send <jingle action=session-initiate>
#     -> iceCandidate * N              -> send <jingle action=transport-info>
#   <- <jingle action=session-accept>  -> setRemoteDescription sdp answer
#   <- <jingle action=transport-info>  -> addRemoteCandidate
#     -> connectionState connected     -> emit <Active>
#
#   hangup while proposed: send <message><retract/></message>
#   hangup after proceed:  pc + media teardown + <jingle action=session-terminate>
#
# A contact with no device that announces XEP-0353 (since 1.5.0, "The direct
# start" below) is proposed to all the same, and with no answer at all within
# DIRECT_START_MS the session-initiate goes to its best device that takes
# calls:
#     -> state stays proposed, the media set up as after a proceed
#     -> send <jingle action=session-initiate> to that full JID
#   <- <jingle action=session-info><ringing/> -> emit <Ringing>
#   <- <jingle action=session-accept>  -> state=proceeded, as above from here
#
# Callee:
#   <- <message><propose sid/></message>
#     -> from a stranger with the rule closed: dropped, nothing sent,
#        message <Blocked> -reason stranger (below)
#     -> state=ringing, peer=msg @from
#     -> send <message><ringing sid/></message> (XEP-0353 §4 alerting)
#     -> emit <Incoming>
#   accept
#     -> state=proceeded, send <message><proceed sid/></message>
#   <- <jingle action=session-initiate>
#     -> $client extdisco fetch (XEP-0215; async) returns ICE server list
#     -> createPeer, setRemoteDescription sdp offer, then
#        setLocalDescription unless the backend declares `autoAnswer`
#        (see StartIncomingMedia)
#     -> track $tr                     -> attachAudio / attachVideo* on $tr
#     -> localDescription(answer)      -> send <jingle action=session-accept>
#     -> iceCandidate * N              -> send <jingle action=transport-info>
#   <- <jingle action=transport-info>  -> addRemoteCandidate
#
#   reject while ringing:  send <message><reject/></message>
#   hangup after proceed:  pc + media teardown + <jingle action=session-terminate>
#
# Calls from strangers. The installation setting `calls_from_strangers`
# (`0` or `1`, since 1.2.0) is the stranger rule (message.tcl
# StrangerBlocked) for a propose; unset, it follows `messages_from_strangers`.
# At 0 a propose from a stranger -- who is one is the message rule's own
# judgement: not a roster item at to, from or both, not a user of a gateway
# we are subscribed to, not our server or a bare domain we know, not a room of ours -- is
# dropped before anything goes back: no <ringing/>, which would tell the
# caller this device is online and its full JID, no <reject/>, no <Incoming>,
# no missed-call row; it is told as message <Blocked> -from $bare -reason
# stranger, as a message is. The setting is read at each propose. On a
# fresh stream the roster is the one the session fetches: a propose the
# stored roster would turn away -- from the catch-up's archive, which
# answers first, or live -- waits for that fetch, at most ROSTER_WAIT_MS,
# and every JMI message of a call not held here waits behind it, read
# after it in order (AwaitRoster, Deferred). A contact added while this
# device was off the stream rings; one still unknown is a stranger. In the
# call tier the rule is the hints' ("The call tier" below).
#
# Both sides:
#   <- <jingle action=session-terminate> -> destroy media + pc
#                                        -> emit <Ended>
#   <- fresh (non-resumed) stream        -> destroy media + pc
#                                        -> emit <Ended>
#
# Some notes about order:
#   - session-initiate / session-accept are shipped from
#     OnLocalDescription, not from OnGatheringState. The SDP at that
#     point has no candidates yet — those arrive asynchronously and
#     are trickled via OnLocalCandidate → transport-info.
#   - No end-of-candidates marker is sent or expected. XEP-0176 defines
#     none (its trickle has no end, and the Jingle transport-info has no
#     element for RFC 8840's a=end-of-candidates), so a backend keeps
#     accepting addRemoteCandidate until the pc closes and ICE succeeds on
#     what arrived or fails by its own timer; our gathering-complete is
#     not signalled either (OnGatheringState).
#   - Every trickled candidate carries our ufrag and pwd (XEP-0176 §5.3).
#     New credentials from the peer are an ICE restart, followed where
#     the backend declares iceRestart (HandleTransportInfo).
#   - Inbound transport-info before a remote description is on the pc
#     (pc == -1 in the JMI-ringing window or the extdisco fetch, and on
#     the caller's side anything before the session-accept) is buffered
#     into `pending_remote_candidates` of the call's record, not dropped.
#     The buffer is drained right after set-remote-description on either
#     side: the callee's offer (StartIncomingMedia), the caller's answer
#     (HandleSessionAccept).
#
# Sender binding: every inbound stanza for a call must come from that
# call's peer - bare match during the JMI window (any of the callee's
# resources may answer), exact full JID once latched. The sid is no
# secret: the propose goes to the bare JID, so all of the peer's
# resources and every server on the path see it.
#
# Driven calls: a call with a Matrix user through a gateway (matrix.tcl)
# is one of these calls with the Matrix VoIP module's events as its
# signalling, translated by the driver in matrixcall.tcl through the seam
# below ("The signalling seam"); its sid is the Matrix call_id. A call with
# a mail contact (deltachat.tcl) is another, its driver deltachatcall.tcl.
#
# Group-call legs: tacky_groupcall (XEP-0272 Muji) runs one session per
# pair of participants through this module. A leg skips JMI -- the room's
# presence is the ring -- and goes to the participant's real full JID; it
# carries `group`, the room's bare JID: its session-initiate gets a <muji
# room/>, and its pc is created with -room and -participant (media_remote's
# and media_host's events name them). An inbound session-initiate with a
# <muji room/> for a sid we do not hold is not refused out of hand:
# groupcall's AcceptSession admits it (a callee leg in `proceeded`, as a
# JMI-accepted call would be), refuses it (item-not-found, as for any
# unknown sid), or holds it (HeldInitiates) until the participant's presence
# settles it, ResumeHeld or RefuseHeld; what the same sender sends for that
# sid meanwhile waits with it. Legs emit no <Outgoing>/<Incoming>, send no
# JMI <finish/> and leave no call row in any chat: the media events are the
# same, and groupcall reports the call.
# A leg is sealed as a one-to-one call is (OMEMO-verified DTLS below) when
# both ends announced an OMEMO device in their room presence, the <muji/>
# taking the place of the JMI <propose/>/<proceed/> (groupcall's header,
# "Sealed legs"): groupcall hands the participant's device over with
# -device, or answers PeerDevice for an inbound leg, only when it announced
# ours as well (NoteLegDevice). The two announcements alone decide it: a
# 1:1 chat's OMEMO switch has no say over a leg (WantsOmemo), since our
# presence announced the device to everyone in the room and a participant
# who announced theirs fails closed on a fingerprint we left unsealed; nor
# has its OMEMO mode: the draft's seal is OMEMO 0.3 alone, so
# under "OMEMO 2 alone" every leg with that participant would fail as a
# seal failure and never be dialled again (omemo encryptFor).
#
#   $client calls StartGroupSession -room $room -peer $fullJid ?-video 0|1? ?-device $dev?  ;# -> sid
#   $client calls LegState $sid   ;# {state S}, "" if gone
#   $client calls TakeSealFailure $sid  ;# 1 once if the failed leg failed on its seal
#
# What is known of a call is its record: record.tcl, a line a field.
#
# What other files ask of this one beside the commands
# (test_calls_record.tcl keeps the list true):
#   the client and the call tier   OnMessage ObserveArchive Observes WalkOver
#       undecided Rejudge ReleaseDeferred DropDeferred NoteSettled live_count
#       RingMs ToServerClock FromServerClock SealedDomains
#   the account, as it closes      EndAll
#   the messages                   ObserveArchive OnInviteRing
#       OnInviteRetracted OnInviteAnsweredElsewhere
#   the files                      FromRoomOccupant signalling
#   a driver (Matrix, Delta Chat)  AddDriver RemoveDriver OnMessage OnJingleIq
#       ForeignEnd DriverState DriverRing DriverPeerOptions LocalSdp
#   the other kinds of call        Blocked
#   groupcall.tcl, of its legs     AudioLevel Blocked LegOwner LegState
#       MuteLeg NativeBackend RefuseHeld ResumeHeld ScreenPreview ShareWay
#       SharesBeside StartGroupSession TakeSealFailure TellMute VideoOn
#
# The pc handle is this instance plus the sid, so two accounts in one
# process that end up on either side of the same call do not collide.
# Media events for a pc come back to OnMediaEvent with that sid bound, so
# there is no id to map back.
#
# The `remote` backend (tacky/media/media_remote.tcl) is the browser client's
# seam: the page holds the RTCPeerConnection, this module keeps every line
# of the signalling, and the two meet on four `calls` events and these four
# reports, which reach the backend through this module because the page
# knows a call by its sid and nothing else:
#
# tacky calls local_description -acc $jid -sid $sid -sdp $sdp -type offer|answer
# tacky calls local_candidate  -acc $jid -sid $sid -candidate "candidate:..." -mid $mid
# tacky calls media_state      -acc $jid -sid $sid -state $s  ;# RTCPeerConnectionState
# tacky calls media_received   -acc $jid -sid $sid ;# since 1.5-rc10, optional: the peer's media comes, pc connected or not
# tacky calls media_failed     -acc $jid -sid $sid -reason $text
# tacky calls media_track      -acc $jid -sid $sid -track $id -kind audio|video -mid $mid
#                                  ;# since 1.3.0: a track an SFU subscriber pc receives
# tacky calls audio_level      -acc $jid -sid $sid -local $l -remote $l
#                                  ;# since 1.3.0, optional: the pc's audio levels
#
# A report for a call with no open pc -- torn down already, never asked
# for, or on a backend that is not `remote` -- is stale rather than wrong,
# and is dropped quietly.
#
# OMEMO-verified DTLS (Daniel Gultsch's draft, the namespace in NS_OMEMO_DTLS;
# what Conversations, Dino and Monal do). The media is DTLS-SRTP either way;
# what a server on the path could do is swap the fingerprint in the Jingle
# signalling and sit in the middle. So each side announces its OMEMO device
# in its JMI message -- <device xmlns=... id=.../> in the <propose/> and the
# <proceed/> -- and, once both have, the <fingerprint xmlns=dtls:0> in a
# session-initiate or session-accept is replaced by one in the draft's
# namespace, same hash and setup, holding an OMEMO <encrypted/> whose
# payload is the fingerprint text (never both: a transport carrying both
# fails the call closed when the peer announced a device, and is taken as
# plaintext from one that announced none). From a peer that seals under
# OMEMO 2 the payload may be the whole <fingerprint/> element instead (since
# 1.5.0), whose sealed hash and setup are then the ones taken
# (jingle_sealed_fingerprint); we send the text. It is sealed for the one
# device that announced itself, whose key alone is waited for (#206): the
# description goes to its full JID, and no other device ever reads it, as
# Conversations has it. The receiver opens it with the peer's session,
# puts the plaintext back where jinglesdp reads it, and the media backend --
# libdatachannel or the browser's RTCPeerConnection -- verifies the handshake
# against a value the server never saw. Every description of
# the call is held to its OMEMO device, by id and identity key
# (WrongSealer), as Conversations has it. The sealing device and its trust go
# out as <Encryption>; a fingerprint that cannot be opened fails the call
# closed (<Failed>, session-terminate security-error), as a message that
# cannot be encrypted is never sent in the clear. Nothing is announced when
# OMEMO is off for the chat or the build has no ratchet, and a peer that
# announced nothing gets what it always got.
#
# The SAS. Every DTLS-SRTP call also gets a short authentication string:
# once our own fingerprint and the peer's are both known, SHA-256 over the
# two (colons stripped, upper-cased, the two sorted so both sides compute
# the same) yields seven six-bit indices into the sixty-four SAS emoji Matrix
# standardised, and <Security> carries them with the OMEMO verdict. Read
# aloud and compared over the call itself, they catch a fingerprint swapped
# in the signalling whether or not OMEMO sealed it -- ZRTP's idea, Jitsi's
# emoji -- and give an OMEMO-verified call the words the badge stands on.
#
# Every content counts (since 1.2.13): each side's
# fingerprints are those of all its contents -- audio, video, data -- the
# same digits once (calls_fingerprints, calls_sas_from), where only the
# first content's counted before, so a fingerprint swapped on a second
# content passed under the seven. Not versioned, no feature advertised: a
# side whose contents share one certificate, as libtacky's one peer
# connection, a browser's and Dino's always do, gives exactly the input
# it gave before, so a peer before 1.2.13 shows the same seven; the input
# differs only where a side really used two certificates, and there the
# older peer's seven covered the first alone, which is the gap closed. A
# peer fingerprint new to the call once the SAS is fixed (a later
# description or transport-info) fails the call closed, as one changed
# on the first content always did.
#
# The SAS commitment (since 1.3.5, docs/protocol/jingle-sas-commit-0.md;
# the audit of 2026-12-07). Seven emoji over the fingerprints alone are 42
# bits, and a party in the middle picks its fingerprints after seeing the
# others'. So each side makes its DTLS certificate before its pc (the
# media backend's `certificate`: webrtc and datachannel) and binds it
# first: the caller's <propose/> carries SHA-256 over a fresh nonce and its
# fingerprint (<commit/>), the callee's <proceed/> its own nonce and
# fingerprint (<nonce/>, <fingerprint/>), and the caller's
# session-initiate reveals its nonce (<reveal/>). The callee checks the
# reveal and the initiate's fingerprint against the commitment, the caller
# the accept's fingerprint against the bound one, each its own description
# against its certificate (CheckSasBinding, CheckOwnBinding): any mismatch,
# or no reveal, fails the call closed. The SAS is then eight emoji over
# both nonces and every fingerprint (calls_sas_committed). A peer or a
# backend without it gets the older seven, and <Security> and `list` say
# which (sas_committed) for the host to show the older code as weaker.
#
# A gateway's SAS. A call to a gateway's user (tackygram, a Telegram user
# behind <id>@telegram.example/tg) has its DTLS leg end at the gateway, not
# at the person, who compares the emoji their own network shows for its key
# (Telegram's four). The gateway sends those in a session-info,
#   <sas xmlns='https://ns.another.im/jingle/gateway-sas/0' network='telegram'>
#     <emoji>..</emoji> (1 to 8 of them)
#   </sas>
# which is acknowledged and, once the peer's domain has said it is a
# gateway (a disco#info identity of category gateway, asked once per
# domain) and is one this account uses (tier.tcl ownGateway: a disco#info
# is any server's on the way to write), becomes the call's SAS in place of the
# DTLS one: <Security>
# again with -sas {} (no indices: not our table), -sas_emoji the gateway's
# and -sas_names empty, and the same in `list`. Taken once per call; from
# a peer that is not a gateway it changes nothing, so no ordinary contact
# can replace the SAS two people compare. No XEP defines this; ours.
#
# The call asks its peer's domain whether it is a gateway
# as it is made (LearnGateway: disco ask, kept per domain; no emoji are
# shown before the answer, nor where none comes), and a gateway's
# call carries `gateway` (the identity's type, `telegram`) in <Security> and
# `list`. Until the gateway's emoji come such a call has no SAS at all
# (-sas, -sas_emoji and -sas_names empty): our seven cover only the leg to
# the gateway, which nobody on the other network can compare. Its contents
# change as any peer's do (the SAS is the only thing a gateway's call has of
# its own): a content-add either way is plain XEP-0166, which a gateway
# takes, or rejects with the call going on as it was.
#
# The call tier (the two-tier store). A client built while
# storage is in its `call` state -- accounts.db open, every <jid>.aps shut,
# the person not there to open them: a call answered on a phone's lock
# screen, or rung in a desktop's tray before anyone has unlocked -- carries
# this module and none that reads the account's own store (client.tcl
# CALL_MODULES, -tier call). So what a call takes from omemo and message
# is asked of tier.tcl, group calls and file transfers say themselves
# what is theirs, and without them:
#   - No OMEMO device is announced in our <propose/> or <proceed/>
#     (OwnOmemoDevice), so the peer sends its DTLS fingerprint in the
#     clear, as it does to a client with no ratchet; a device the peer
#     announced is not acted on (NoteAnnouncedDevice, WantsOmemo). A
#     description whose fingerprint came only sealed fails the call closed
#     (OpenFingerprints), as one that will not open does: the identity and
#     the sessions that open it are in the store that is shut. DTLS still
#     encrypts the media, and <Security> says encryption none beside the
#     SAS, which the two can read to each other.
#   - The stranger rule holds too since 1.5.0-rc1 (before, whoever called
#     rang). The setting and the roster are in the store that is shut, so
#     it is read from the hints the full client left (lockedinbox.tcl
#     stranger_caller). They are as old as the lock: a caller they do not
#     name waits for the server's roster, asked for then, and for the
#     session's archive walk, ROSTER_WAIT_MS at most (Defer), and is then
#     judged by what is known: one not named by then is turned away,
#     whatever could not be read. Everyone rings only with no hints of the rule. A refused one
#     is told as message <Blocked>,
#     once, for a host that rang by the push alone, and gets no answer; the
#     propose is in the archive, where the unlock's full client judges it
#     by its own rule. One refused while something was not read yet
#     (client.tcl CallersSure) rings after all when a later answer names
#     its caller within the ring (Rejudge), and else waits for the unlock's
#     rule too, which has a missed call for whom it knows and nothing for
#     a stranger (client.tcl CallInboxCalls). A room's occupant is still turned away:
#     the rooms we know are in the store too, so the muc#user <x/> a room
#     puts on a private message (XEP-0045 §7.5), the sign message.tcl's
#     PeerChat reads, is what tells one (HandleJmiPropose). A group call is
#     not had at all: a room's invite to one never reaches this module
#     (client.tcl MessageChain) and a <muji/> initiate is refused as an
#     unknown session (OpenGroupLeg); a file is not either (jinglefile).
#   - A propose is judged stale by the message module's own rule
#     (::tacky_message::trusted_stamp), over offline and resume windows
#     this module keeps for itself (StampWindow): one that waited in
#     offline storage longer than a ring is missed and never rings at a
#     lock-screen wake, and outside those windows a caller cannot backdate
#     its own, as in the full tier. The stamp is on the server's clock
#     and the age on ours, so the rule needs the offset between them
#     (XEP-0202): the call tier reads the copy the full tier keeps in
#     accounts.db and measures its own at each fresh <Ready> (caps time,
#     CallTierOffset); the bound is the ring after the shift, and only
#     with no offset known at all does the verdict forgive
#     StaleSkewAllowanceUs of skew (a phone two minutes fast would
#     read a propose held ten seconds as 130 and miss its ring).
#   - The call's history row goes to the backend (tacky_type
#     NoteCallRecord), which keeps it in memory until a full client of the
#     account is built and writes it there (Finish). `history` is refused:
#     it is the message store's to answer.
# A call-tier client is promoted -- destroyed, and built again full -- when
# the person opens the messages, but never while a call of its own is up
# (live_count, tacky_type PromoteClients).

package require tacky::media

# The Jingle, SDP and seal procs, there before anything runs: other modules
# call them too.
foreach part {jinglenodes.tcl jingleseal.tcl} {
    source [file join [file dirname [file normalize [info script]]] $part]
}
unset part

tacky::type tacky_calls {
    option -client -readonly yes

    # The handles we name our own tracks with. They double as the Jingle
    # <content name=...> we expect back, since the m-line labels the rtc
    # backend writes match; a peer using its own mids is dispatched by
    # media kind instead. The codecs and payload types behind them belong
    # to the media backend.
    typevariable MID       audio
    typevariable VIDEO_MID video

    # Ceiling on candidates buffered during the JMI window; a peer trickles
    # a handful, so anything past this is not worth keeping.
    typevariable MAX_PENDING_CANDIDATES 64

    # How long ICE may stay disconnected before we warn. A peer hanging up
    # closes its side first, and its session-terminate lands inside this;
    # ICE that recovers by itself does too.
    typevariable DISCONNECT_GRACE_MS 2000

    # A caller whose backend can (restartIce) restarts ICE once the media
    # path has stayed disconnected past the grace, or when it failed (BUG_84:
    # a path inside the LAN that iOS closes under an app denied the local
    # network, with no relay gathered beside it). The restart has this long
    # to connect again; a `failed` meanwhile is the old credentials' and
    # waits for it. A connect gives the call its restarts back.
    typevariable RESTART_WAIT_MS 10000
    typevariable MAX_ICE_RESTARTS 3
    # How often a path no restart will help is looked at, once a restart had
    # its time.
    typevariable PATH_LOOK_MS 1000
    # How long the path has, once the peer answers again, to come back by
    # itself before it is restarted (ProbePeer).
    typevariable PATH_SETTLE_MS 2000
    # And this much more where our pc has said `failed`, or the peer's media
    # arrives. libwebrtc looks at the path no more then, and is back once the
    # peer looks: every 4 to 6 s (RFC 7675 §5.1), if it has not failed too. The
    # restart keeps RESTART_LEFT_MS of the call's time for itself.
    typevariable PATH_FAILED_SETTLE_MS 4000
    typevariable RESTART_LEFT_MS 5000
    # What a server answers for a peer that is not there (PeerProbed).
    typevariable PEER_AWAY {service-unavailable recipient-unavailable
        remote-server-not-found remote-server-timeout}
    # The peer's media came this long ago at most: it arrives now (MediaArrives).
    typevariable MEDIA_FRESH_MS 2500
    # New ICE credentials of ours in one call, for a restart of ours or after
    # one of the peer's: this many in this long, whatever comes. Two sides that
    # take each other's answers for restarts stop here.
    typevariable MAX_RENEWS 6
    typevariable RENEW_PERIOD_MS 60000

    # After the media path was interrupted (the <Warning>), a pc that says
    # connected again is not taken at its word where the backend counts the
    # RTP it receives (webrtc): the call is <Active> again only once the
    # peer's packets arrive, looked at every MEDIA_CHECK_MS. Connected with
    # nothing arriving for MEDIA_RESUME_MS, the caller restarts ICE
    # (RestartIce), and a call whose media has not come back
    # MEDIA_DEAD_MS after the interruption fails (MediaFailed: the peer
    # told, the media torn down, <Failed>), never left connected and
    # silent.
    typevariable MEDIA_CHECK_MS 500
    typevariable MEDIA_RESUME_MS 3000
    typevariable MEDIA_DEAD_MS 30000

    # Every action XEP-0166 §7.2 defines; anything else is bad-request.
    typevariable JINGLE_ACTIONS {
        content-accept content-add content-modify content-reject
        content-remove description-info security-info session-accept
        session-info session-initiate session-terminate transport-accept
        transport-info transport-reject transport-replace
    }

    # How long a description waits for the peer's OMEMO keys before the call
    # fails closed: this many steps of this many milliseconds. The keys were
    # asked for when the device was announced, so the wait is for a fetch
    # already in flight, not for one that starts here.
    typevariable KEY_WAIT_STEP_MS 250
    typevariable KEY_WAIT_STEPS   20

    variable client
    # Our video tracks added mid-call get fresh handles (NativeVideoOn).
    variable VideoSeq 0
    variable KeyWaits 0
    variable ProbeCount 0
    # How much of one held sid is kept beside its initiate.
    typevariable MAX_HELD_STANZAS 64
    typevariable HELD_PROPOSE_MS 3000
    # How long an opening waits for our own OMEMO list on a stream that is up,
    # and how often it looks (openings.tcl).
    typevariable OWN_LIST_WAIT_MS 5000
    typevariable OWN_LIST_POLL_MS 50
    typevariable REFUSED_MAX 64
    typevariable ROSTER_WAIT_MS 5000

    component record -public record
    delegate method NoteSettled to record as settle

    component tier -public tier
    delegate method FromRoomOccupant to tier as room
    delegate method EncryptedPeer to tier as sealedPeer

    component signalling -public signalling
    delegate method AddDriver to signalling
    delegate method RemoveDriver to signalling
    delegate method DriverCmd to signalling
    delegate method DriverLabel to signalling
    delegate method PeerDriver to signalling
    delegate method DriverOf to signalling
    delegate method OtherWay to signalling
    delegate method DriverSeals to signalling
    delegate method SealedDomains to signalling
    delegate method SendJmi to signalling
    delegate method SendJingle to signalling
    delegate method LocalSdp to signalling
    delegate method DriverState to signalling
    delegate method ForeignEnd to signalling

    component clock -public clock
    delegate method TrustedAge to clock
    delegate method StaleLimitUs to clock
    delegate method OffsetFresh to clock
    delegate method KnownOffset to clock
    delegate method FromServerClock to clock
    delegate method ToServerClock to clock
    delegate method LearnCallTierOffset to clock
    delegate method CallTierFresh to clock
    delegate method CallTierStamp to clock
    delegate method CallTierOffset to clock
    delegate method OpenStampWindow to clock
    delegate method NoteStampInbound to clock
    delegate method OnStampDrop to clock
    delegate method OnStampMessage to clock

    component mixer -public mixer
    delegate method OnFocus to mixer
    delegate method OnConferenceIq to mixer

    component category -public category
    delegate method CategoryField to category
    delegate method NotePeerCategory to category
    delegate method HandleDescriptionInfo to category

    component pagereports -public pagereports
    delegate method RemotePc to pagereports

    component overview -public overview
    delegate method live_count to overview
    delegate method ScreenWithCamera to overview
    delegate method AudioLevel to overview

    component candidates -public candidates
    delegate method OnLocalCandidate to candidates
    delegate method OnGatheringState to candidates
    delegate method DrainRemoteCandidates to candidates
    delegate method ReleaseRtcpCandidates to candidates
    delegate method HandleTransportInfo to candidates

    component holdmute -public holdmute
    delegate method SessionFor to holdmute
    delegate method SetMuted to holdmute
    delegate method TellMute to holdmute
    delegate method TellDue to holdmute
    delegate method MuteLeg to holdmute
    delegate method ContentsOf to holdmute
    delegate method SendSessionInfo to holdmute
    delegate method HandleSessionInfo to holdmute
    delegate method ApplyLocalMedia to holdmute
    delegate method MaySend to holdmute
    delegate method MayHear to holdmute

    component pictures -public pictures
    delegate method ScreenParent to pictures
    delegate method EndShare to pictures
    delegate method VideoDeviceId to pictures
    delegate method NativeCameraUp to pictures
    delegate method OnTrack to pictures
    delegate method OnVideoChannel to pictures
    delegate method OnDeviceFallback to pictures
    delegate method OnDeviceLost to pictures
    delegate method ScreenLost to pictures
    delegate method CameraLost to pictures
    delegate method VideoOn to pictures
    delegate method PreviewEnded to pictures

    component peerconnection -public peerconnection
    delegate method can to peerconnection
    delegate method media to peerconnection
    delegate method NativeBackend to peerconnection
    delegate method CreatePc to peerconnection
    delegate method AttachMedia to peerconnection
    delegate method AttachVideoSender to peerconnection
    delegate method AttachVideoReceiver to peerconnection
    delegate method VideoEventArgs to peerconnection
    delegate method TeardownMedia to peerconnection
    delegate method AudioSide to peerconnection

    component legs -public legs
    delegate method LegOwner to legs
    delegate method LegMayClear to legs
    delegate method LegIsClear to legs
    delegate method LegCameraLost to legs
    delegate method SendAsGroupCall to legs
    delegate method NoteSealFailure to legs
    delegate method HeldTakes to legs
    delegate method StartGroupSession to legs
    delegate method LegState to legs
    delegate method OneCall to legs
    delegate method TakeSealFailure to legs
    delegate method OpenGroupLeg to legs
    delegate method ResumeHeld to legs
    delegate method RefuseHeld to legs
    delegate method LegTold to legs

    component ending -public ending
    delegate method Finish to ending
    delegate method Outcome to ending
    delegate method NoteMissed to ending
    delegate method EndSession to ending
    delegate method FailCall to ending
    delegate method Cleanup to ending

    component openings -public openings

    component callers -public callers
    delegate method Doubt to callers
    delegate method DoubtedSince to callers
    delegate method ForgetDoubt to callers
    delegate method RefusedFirst to callers
    delegate method DoubtOver to callers
    delegate method Rejudge to callers
    delegate method undecided to callers
    delegate method DropWaiting to callers
    delegate method DeferMessage to callers
    delegate method DeferPage to callers
    delegate method RosterAwaited to callers
    delegate method AwaitRoster to callers
    delegate method OnRosterChanged to callers
    delegate method ReleaseDeferred to callers

    component emoji -public emoji
    delegate method SasJmiElements to emoji
    delegate method NoteSasCommit to emoji
    delegate method NoteSasNonce to emoji
    delegate method CheckSasBinding to emoji
    delegate method CheckOwnBinding to emoji
    delegate method UpdateSecurity to emoji
    delegate method SasFields to emoji
    delegate method HandleGatewaySas to emoji
    delegate method LearnGateway to emoji

    component elsewhere -public elsewhere
    delegate method ObserveArchive to elsewhere
    delegate method ObserveSibling to elsewhere
    delegate method Observes to elsewhere
    delegate method WalkOver to elsewhere
    delegate method DropDeferred to elsewhere

    component fingerprints -public fingerprints
    delegate method OwnOmemoDevice to fingerprints
    delegate method WantsOmemo to fingerprints
    delegate method NoteSealed to fingerprints
    delegate method NoteAnnouncedDevice to fingerprints
    delegate method SealFingerprints to fingerprints
    delegate method OpenFingerprints to fingerprints
    delegate method WrongSealer to fingerprints
    delegate method NoteRemoteFingerprints to fingerprints

    component renegotiation -public renegotiation
    delegate method HandleContentRemove to renegotiation
    delegate method Established to renegotiation
    delegate method RenegBlocked to renegotiation
    delegate method RenegBusy to renegotiation
    delegate method PathDown to renegotiation
    delegate method YieldToRestart to renegotiation
    delegate method KeepShare to renegotiation
    delegate method OurCreator to renegotiation
    delegate method TheirCreator to renegotiation
    delegate method NextSdpVersion to renegotiation
    delegate method VideoSenders to renegotiation
    delegate method Renegotiated to renegotiation
    delegate method SyncNativeVideo to renegotiation
    delegate method LocalRenegotiation to renegotiation
    delegate method RefuseOwnAdd to renegotiation
    delegate method HandleContentAccept to renegotiation
    delegate method HandleContentReject to renegotiation
    delegate method HandlePeerContentAdd to renegotiation
    delegate method OfferRemoval to renegotiation
    delegate method PeerRenegotiationAnswer to renegotiation
    delegate method RenegOfferFailed to renegotiation
    delegate method YieldLost to renegotiation
    delegate method RenegSettled to renegotiation
    delegate method RenegNext to renegotiation

    constructor args {
        $self configurelist $args
        set client $options(-client)
        install record using tacky_calls_record $self.record -client $client -calls $self
        install tier using tacky_calls_tier $self.tier -client $client -calls $self
        install signalling using tacky_calls_signalling $self.signalling -client $client -calls $self
        install clock using tacky_calls_clock $self.clock -client $client -calls $self
        install mixer using tacky_calls_mixer $self.mixer -client $client -calls $self
        install category using tacky_calls_category $self.category -client $client -calls $self
        install pagereports using tacky_calls_pagereports $self.pagereports -client $client -calls $self
        install overview using tacky_calls_overview $self.overview -client $client -calls $self
        install candidates using tacky_calls_candidates $self.candidates -client $client -calls $self
        install holdmute using tacky_calls_holdmute $self.holdmute -client $client -calls $self
        install pictures using tacky_calls_pictures $self.pictures -client $client -calls $self
        install peerconnection using tacky_calls_peerconnection $self.peerconnection -client $client -calls $self
        install legs using tacky_calls_legs $self.legs -client $client -calls $self
        install ending using tacky_calls_ending $self.ending -client $client -calls $self
        install openings using tacky_calls_openings $self.openings -client $client -calls $self
        install callers using tacky_calls_callers $self.callers -client $client -calls $self
        install emoji using tacky_calls_emoji $self.emoji -client $client -calls $self
        install elsewhere using tacky_calls_elsewhere $self.elsewhere -client $client -calls $self
        install fingerprints using tacky_calls_fingerprints $self.fingerprints -client $client -calls $self
        install renegotiation using tacky_calls_renegotiation $self.renegotiation -client $client -calls $self
        $client iq handler set $::tacky_jingle::NS_JINGLE [mymethod OnJingleIq]
        $client iq handler set $::coin::NS_INFO [mymethod OnConferenceIq]
        $client caps addFeature $::coin::NS_COIN
        $client bus subscribe $self <Ready> [mymethod OnFreshStream]
        $client bus subscribe $self <Closing> [mymethod OnClosing]
        $client bus subscribe $self <CapsResolved> [mymethod OnCapsResolved]

        foreach feature [calls_features [::tacky::media capabilities]] {
            $client caps addFeature $feature
        }
        if {[$tier canSeal]} {
            $client bus subscribe $self omemo:<SelfReady> [list $openings SayOpenings]
            $client caps addFeature $::tacky_jingle::NS_OMEMO_DTLS
        }
        $tier clockEvents
    }

    destructor {
        catch {$client bus unsubscribe $self}
        catch {$client iq unhandler set $::tacky_jingle::NS_JINGLE}
        foreach sid [$record sids] {
            $self TeardownMedia $sid
        }
        # Every timer of ours -- a ring or setup watch, a description
        # waiting for its keys, the call tier's stamp window -- would
        # otherwise fire into a command that no longer exists, a background
        # error on a client being torn down.
        cancel_instance_timers $selfns
        catch {$signalling destroy}
        catch {$clock destroy}
        catch {$mixer destroy}
        catch {$category destroy}
        catch {$pagereports destroy}
        catch {$overview destroy}
        catch {$candidates destroy}
        catch {$holdmute destroy}
        catch {$pictures destroy}
        catch {$peerconnection destroy}
        catch {$legs destroy}
        catch {$tier destroy}
        catch {$openings destroy}
        catch {$ending destroy}
        catch {$callers destroy}
        catch {$emoji destroy}
        catch {$record destroy}
        catch {$elsewhere destroy}
        catch {$fingerprints destroy}
        catch {$renegotiation destroy}
    }

    # =========================================================================
    # Public API
    # =========================================================================

    tackymethod start {args} {
        array set opts {-to "" -video 0}
        array set opts $args
        if {$opts(-to) eq ""} { error "start: -to required" }
        if {[set why [$self Blocked]] ne ""} { error "start: $why" }
        calls_require_media start

        set bare [jid bare $opts(-to)]
        # A chat whose calls a driver signals ("The signalling seam") is
        # rung only where it has a way: an encrypted Matrix chat through a
        # gateway that carries the events of a call (matrixgateway.tcl
        # CallRefused), or an invite to it would ring into silence.
        set driver [$self PeerDriver $bare]
        if {$driver ne "" && [set why [{*}[$self DriverCmd $driver] NoWay $bare]] ne ""} {
            error "start: $why"
        }
        # One call on one microphone: a group or voice call we are in goes
        # first (OneCall).
        $self OneCall "another call was started"
        set sid [$self NewSid]
        set wantVideo [expr {$opts(-video) ? 1 : 0}]
        # Their call rings here already ("Calls that cross" below): ours
        # with the lower sid wins, and theirs is over before ours goes out.
        set lost 0
        foreach theirs [$self RingsFrom $bare] {
            if {[string compare $sid $theirs] < 0} { $self DropCrossed $theirs } else { set lost 1 }
        }
        $record new $sid $bare out proposed video_local $wantVideo driver $driver
        $self ArmRingTimer $sid
        $client emit calls <Outgoing> -sid $sid -to $bare -video $wantVideo
        if {$lost && [$record get $sid driver] ne ""} {
            # After the host has the sid.
            tacky::clock after 0 [mymethod LoseCrossed $sid]
            return $sid
        }
        if {$driver ne ""} {
            {*}[$self DriverCmd $driver] Way $bare [mymethod Propose $sid $driver]
        } else {
            $self Propose $sid "" jingle
        }
        return $sid
    }

    # Our propose, WAY the call's signalling: `jingle`, or `event` for the
    # words of DRIVER, which the peer's chat is of (a Matrix chat's m.call.*
    # events, matrixgateway.tcl CallWay). Until it is known the call is one its
    # driver has not heard of, and ends without a word to anyone. "": there
    # is none, WHY.
    method Propose {sid driver way {why ""}} {
        if {![$record has $sid] || [$record get $sid state] ne "proposed"} return
        if {$way eq ""} {
            $self Finish $sid failed $why -event Failed
            return
        }
        if {$way ne "event"} { set driver "" }
        $record set $sid driver $driver
        $self LearnGateway $sid
        $openings SendOpening $sid propose
    }

    # -- Calls that cross (XEP-0353 §4.1; anotherim-js #279) ---------------
    #
    # Two people calling each other at once are left with one call, the one
    # with the lower sid. The side that reads the other's propose while its
    # own is out settles it there (HandleJmiPropose), and says nothing on
    # the wire for its own when that one loses. So a side whose user presses
    # Call while the other's call rings here has read that propose before
    # its own went out, and settles it as it places the call (start):
    #   - ours lower: theirs is rejected with <tie-break/>, which stops the
    #     ring here and on our other devices, and ours goes out;
    #   - theirs lower: it rings on, the call that goes on. Ours goes out all
    #     the same, and the peer turns it away with a <tie-break/>, or rings
    #     when theirs was over by then. A Matrix peer has no word for a call
    #     it does not take (it ignores the invite), so to one none is sent
    #     and ours ends at once (LoseCrossed).
    # Whichever of the two is answered first ends the other: accept retracts
    # ours, and a <proceed/> to ours rejects theirs. A call dropped so ends
    # with <Ended> -reason tie-break and leaves no row in the chat, here
    # (Finish) or on our other devices (ObserveSibling): the other call's
    # row is the one of the two people's call.

    # The sids of $bare's calls ringing here (an XEP-0482 invite's aside,
    # which knows no tie-break).
    method RingsFrom {bare} {
        set out {}
        dict for {sid call} [$record all] {
            if {![dict get $call initiator] && [dict get $call state] eq "ringing"
                    && ![dict exists $call invite] && [jid matches-bare [dict get $call peer] $bare]} {
                lappend out $sid
            }
        }
        return $out
    }

    # Their ringing call lost to ours.
    method DropCrossed {sid} {
        set peer [$record get $sid peer]
        $self SendJmi $peer $sid [$self BuildJmiMessage $peer reject $sid 0 0 expired 1]
        $self Finish $sid declined tie-break
    }

    # Our call lost to theirs with no word to the peer.
    method LoseCrossed {sid} {
        if {![$record has $sid] || [$record get $sid state] ne "proposed"} return
        $self Finish $sid unanswered tie-break
    }

    # Theirs is being answered while ours to the same account still waits.
    method RetractCrossed {bare} {
        dict for {sid call} [$record all] {
            if {![dict get $call initiator] || [dict get $call state] ne "proposed"
                    || ![jid matches-bare [dict get $call peer] $bare]} continue
            if {![$self DropDirect $sid cancel]} continue
            $self SendJmi $bare $sid [$self BuildJmiMessage $bare retract $sid 0 0 expired 1]
            $self Finish $sid unanswered tie-break
        }
    }

    # Why calls are ruled out, as a sentence, or "" when they are not. An
    # account whose connections go through a proxy, Tor or I2P (account.tcl,
    # proxy.tcl) does: ICE sends UDP, which a SOCKS5 CONNECT tunnel cannot
    # carry, so the media -- and with it the user's address -- would go
    # around the proxy. Group calls ask the same (groupcall.tcl).
    method Blocked {} {
        if {[catch {$client cget -proxy} route] || $route eq ""} { return "" }
        return "calls are unavailable while the account's connections go through a proxy"
    }

    # The ring's length: the installation setting `offer_timeout`, the one
    # a direct file's offer waits by too (setting.tcl
    # tacky_offer_timeout_ms; 60 s unset). Set here (ms) it stands in for
    # the setting: the suites' seam.
    typevariable RING_TIMEOUT_MS ""
    # Answered, a call has this long to reach a media path: a session
    # that never comes after proceed, or an accept that never comes after
    # the initiate, would otherwise leave it proceeded (or new) for good.
    typevariable SETUP_TIMEOUT_MS 60000
    # Our full JID on the stream we have or had last (OnFreshStream).
    variable StreamJid ""
    # How long a contact none of whose devices announces XEP-0353 has to
    # answer our <propose/> (ringing, proceed or reject) before the session
    # is started with its best device directly ("The direct start" below).
    typevariable DIRECT_START_MS 5000
    # How often a direct start that waits for a device's features looks
    # again beside <CapsResolved>: caps says nothing when it gives one up.
    typevariable DIRECT_RECHECK_MS 1000

    # The XEP-0166 conditions that say a session broke rather than ended
    # (success, decline, busy, cancel, gone, expired): a peer that ends a
    # session with one of them failed, and the call fails here too, not
    # reads as hung up or unanswered.
    typevariable FAULTS {
        connectivity-error failed-application failed-transport general-error
        incompatible-parameters media-error security-error timeout
        unsupported-applications unsupported-transports
    }

    # Nobody answers forever. Incoming, the caller usually retracts; if it
    # never does, the ring stops here and the call is missed. Outgoing, we
    # retract ourselves, which is what the peer's devices need to stop
    # ringing, and the call was unanswered.
    # $ms: what is left of a ring that started elsewhere (ObserveArchive).
    method ArmRingTimer {sid {ms ""}} {
        if {$ms eq ""} { set ms [$self RingMs] }
        $record timer $sid watch $ms [mymethod OnRingTimeout $sid]
    }

    method RingMs {} {
        if {$RING_TIMEOUT_MS ne ""} { return $RING_TIMEOUT_MS }
        return [tacky_offer_timeout_ms $client]
    }

    # The same slot as the ring timer (Cleanup cancels it): once a call is
    # answered, the ring is over and the setup is what is timed.
    method ArmSetupTimer {sid {ms ""}} {
        if {$ms eq ""} { set ms $SETUP_TIMEOUT_MS }
        $record timer $sid watch $ms [mymethod OnSetupTimeout $sid]
    }

    # A driver's own length of the ring of our call SID, which its peer is
    # rung by the offer itself (OnSetupTimeout): MS from now, where the
    # setup watch would give it SETUP_TIMEOUT_MS from our proceed.
    method DriverRing {sid ms} {
        if {![$record has $sid]} return
        set call [$record get $sid]
        if {[dict get $call driver] eq "" || ![dict get $call initiator] || [dict get $call accepted]
                || [dict get $call state] ni {proceeded new connecting}} return
        $self ArmSetupTimer $sid $ms
    }

    # More options for the pc of a driver's call SID, as createPeer takes
    # them (a backend ignores what it does not know).
    method DriverPeerOptions {sid opts} {
        if {![$record has $sid] || [$record get $sid driver] eq ""} return
        $record set $sid pc_opts $opts
    }

    method OnSetupTimeout {sid} {
        if {![$record has $sid]} return
        if {[$record get $sid state] ni {proceeded new connecting}} return
        # A Matrix callee is rung by the invite itself (the driver proceeds
        # our propose at once), so an invite nobody answered within the
        # setup watch is a ring that ran out, not a media path that failed:
        # unanswered, and the peer's devices told to stop ringing
        # (<expired/> is the driver's invite_timeout).
        set call [$record get $sid]
        if {[dict get $call driver] ne "" && [dict get $call initiator] && ![dict get $call accepted]} {
            $self Finish $sid unanswered "rang out" -say expired
            return
        }
        # Both of our devices proceeded and the caller took the other one
        # without a word to this one: nothing here failed, and no
        # session-terminate goes for a sid the caller holds with our other
        # device.
        if {![dict get $call initiator] && [dict getdef $call sibling_proceeded 0]
                && ![dict get $call jingle]} {
            $self Finish $sid other_device "" -silent 1
            return
        }
        set why "no media path within [expr {$SETUP_TIMEOUT_MS / 1000}] s"
        if {[$ending GiveBack $sid timeout connectivity-error]} {
            $self Finish $sid failed $why -event Failed -silent 1
            return
        }
        $self FailCall $sid $why timeout
    }

    method OnRingTimeout {sid} {
        if {![$record has $sid]} return
        set call [$record get $sid]
        if {[dict get $call state] eq "ringing" && [dict exists $call invite]} {
            # An XEP-0482 invite's ring: XEP-0482 has no word for a ring
            # that ran out, and its row stays pending as a group call's does.
            $self NoteMissed $sid [dict get $call peer] [dict get $call video_remote] timeout
            $self Finish $sid missed "rang out"
            return
        }
        switch -- [dict get $call state] {
            ringing  {
                # XEP-0353 §4: a <reject/> with <timeout/>, so the caller
                # learns at once rather than when its own ring runs out.
                $self SendJmi [dict get $call peer] $sid [$self BuildJmiMessage [dict get $call peer] reject $sid 0 0 timeout]
                $self NoteMissed $sid [dict get $call peer] [dict get $call video_remote] timeout
                $self Finish $sid missed "rang out"
            }
            proposed {
                if {![$self DropDirect $sid expired]} return
                set call [$record get $sid]
                $self SendJmi [dict get $call peer] $sid [$self BuildJmiMessage [dict get $call peer] retract $sid 0]
                $self Finish $sid unanswered "rang out"
            }
        }
    }

    tackymethod accept {args} {
        array set opts {-sid ""}
        array set opts $args
        if {![$record has $opts(-sid)]} {
            error "accept: no such call $opts(-sid)"
        }
        if {[set why [$self Blocked]] ne ""} { error "accept: $why" }
        calls_require_media accept
        set call [$record get $opts(-sid)]
        set state [dict get $call state]
        # Answering is the user's choice, from whichever path (a host's
        # button, a notification's Answer, a headset or the car): a group or
        # voice call we are in goes first, so one microphone carries one
        # call (OneCall).
        if {$state eq "ringing" && ![$legs is $opts(-sid)]} {
            $self OneCall "another call was answered"
            $self RetractCrossed [jid bare [dict get $call peer]]
        }
        if {$state eq "ringing" && [dict exists $call invite]} {
            # An XEP-0482 invite to a direct Jingle session: our <accept/>
            # with its <jingle sid/>, and its initiate comes as after a
            # proceed (OnInviteRing).
            $self AnswerInvite $opts(-sid) accept
            $record set $opts(-sid) state proceeded
            $self ArmSetupTimer $opts(-sid)
            return
        }
        if {$state eq "ringing"} {
            # JMI: tell the caller we're picking up; flip to proceeded.
            # Media setup is deferred until session-initiate arrives.
            $record set $opts(-sid) state proceeded
            $openings SendOpening $opts(-sid) proceed
            $self ArmSetupTimer $opts(-sid)
            return
        }
        # If session-initiate already landed, HandleSessionInitiate did
        # all the work; nothing left to do here.
        return
    }

    tackymethod reject {args} {
        array set opts {-sid "" -reason decline}
        array set opts $args
        if {![$record stands $opts(-sid)]} return
        $openings AnswerUnsaid $opts(-sid)
        set call [$record get $opts(-sid)]
        set state [dict get $call state]
        if {$state eq "ringing" && [dict exists $call invite]} {
            $self AnswerInvite $opts(-sid) reject
            $self Finish $opts(-sid) declined
            return
        }
        if {$state eq "ringing"} {
            set peer [dict get $call peer]
            set why [expr {$opts(-reason) in {busy decline} ? $opts(-reason) : "decline"}]
            $self SendJmi $peer $opts(-sid) [$self BuildJmiMessage $peer reject $opts(-sid) 0 0 $why]
            $self Finish $opts(-sid) declined
            return
        }
        if {$state eq "proposed"} {
            $self RetractProposed $opts(-sid) [dict get $call peer]
            return
        }
        $self EndSession $opts(-sid) $opts(-reason)
    }

    tackymethod hangup {args} {
        array set opts {-sid "" -reason success}
        array set opts $args
        if {![$record stands $opts(-sid)]} return
        $openings AnswerUnsaid $opts(-sid)
        set call [$record get $opts(-sid)]
        if {[dict get $call state] eq "proposed"} {
            $self RetractProposed $opts(-sid) [dict get $call peer]
            return
        }
        # A ring has no session to end.
        if {[dict get $call state] eq "ringing"} {
            $self reject -sid $opts(-sid) -reason $opts(-reason)
            return
        }
        $self EndSession $opts(-sid) $opts(-reason)
    }

    tackymethod status {args} { $overview status {*}$args }
    tackymethod list {args} { $overview list {*}$args }
    tackymethod history {args} { $overview history {*}$args }

    # hide -chat J -id ID
    # Take one ended call off the history list (the FFI app's swipe to
    # delete). The message row that logs it stays in the chat; the set lives
    # in the account's settings (`calls_hidden`), newest HiddenMax kept.
    typevariable HiddenMax 2000

    tackymethod hide {args} { $overview hide {*}$args }
    tackymethod set_video {args} { $pictures set_video {*}$args }

    tackymethod set_hold {args} { $holdmute set_hold {*}$args }
    tackymethod set_mute {args} { $holdmute set_mute {*}$args }
    tackymethod set_devices {args} { $pictures set_devices {*}$args }
    tackymethod apply_preferred_camera {args} { $pictures apply_preferred_camera {*}$args }
    tackymethod apply_preferred_device {args} { $pictures apply_preferred_device {*}$args }
    tackymethod apply_volume {args} { $pictures apply_volume {*}$args }

    tackymethod local_description {args} { $pagereports local_description {*}$args }
    tackymethod local_candidate {args} { $pagereports local_candidate {*}$args }
    tackymethod media_state {args} { $pagereports media_state {*}$args }
    tackymethod media_received {args} { $pagereports media_received {*}$args }
    tackymethod media_failed {args} { $pagereports media_failed {*}$args }
    tackymethod media_track {args} { $pagereports media_track {*}$args }
    tackymethod audio_level {args} { $pagereports audio_level {*}$args }
    tackymethod stats {args} { $overview stats {*}$args }

    tackymethod data_state {args} { $pagereports data_state {*}$args }
    tackymethod data_message {args} { $pagereports data_message {*}$args }
    tackymethod data_low {args} { $pagereports data_low {*}$args }
    tackymethod frame_state {args} { $pagereports frame_state {*}$args }

    # Fires once per setLocalDescription, and on the responder once more
    # when an `autoAnswer` backend generates the answer inside
    # setRemoteDescription. The SDP here has no candidates yet — those
    # arrive asynchronously and are trickled separately.
    method OnLocalDescription {sid sdp sdpType} {
        set call [$record get $sid]
        set me [$client cget -jid]
        set isInitiator [dict get $call initiator]

        # A backend declaring `sdpSanitize` advertises more on the wire
        # than it honours. rtc-ma sends raw RTP (no media handler on the
        # track) and honours neither negotiated RTP header extensions nor
        # transport-cc feedback, while libdatachannel auto-echoes the
        # remote offer's extmaps into our answer — notably sdes:mid, which
        # libwebrtc peers then expect for transceiver routing in
        # UNIFIED_PLAN and without which they drop every packet we send.
        # See the SDP sanitization block in include/rtcma.h.
        if {[$peerconnection can sdpSanitize]} {
            regsub -all -line {^a=extmap(-allow-mixed)?.*\n}      $sdp "" sdp
            regsub -all -line {^a=rtcp-fb:[^ ]+ transport-cc.*\n} $sdp "" sdp
        }

        jlog debug "SDP $sdpType to [dict get $call peer] (sid=$sid)\n$sdp"
        set prevSdp [dict get $call local_sdp]
        $record set $sid local_sdp $sdp

        # A renegotiation ("Renegotiation" below): the host's answer to the
        # peer's content-add or content-remove, or its own offer once the
        # session stands. A second answer of the callee's with none under
        # way is no second session-accept.
        set reneg [dict get $call reneg]
        if {$sdpType eq "answer" && $reneg ne "" && [dict get $reneg by] eq "peer"} {
            $self PeerRenegotiationAnswer $sid $sdp
            return
        }
        if {$sdpType eq "offer"} {
            $record set $sid offering 0
            $record set $sid restart_late 0
        }
        # A page's own offer crossing the caller's ICE restart is one too.
        if {$sdpType eq "offer" && [$self Established $sid] && ([dict get $call restarting] == 0
                || ![$peerconnection can ownsPc] && (!$isInitiator || [$self CrossesRestart $sid $sdp]))} {
            $self LocalRenegotiation $sid $sdp $prevSdp
            return
        }
        # The answer to the peer's ICE restart (restarting 1) is one: its
        # new credentials go back below (SendIceCredentials). Dropped here,
        # the callee answered every restart with the credentials of its
        # session-accept, and the restart never completed (the G06 gate,
        # libtacky on both sides).
        if {$sdpType eq "answer" && !$isInitiator && [dict get $call answered]
                && [dict get $call restarting] != 1} {
            jlog debug "call $sid: an answer with no renegotiation under way is dropped"
            return
        }

        # SDP->Jingle (creator stays "initiator" on both sides — the
        # responder echoes the initiator's content names verbatim).
        set jingle [::jinglesdp::from_sdp $sdp \
            -creator initiator -initiator $isInitiator]
        # Our ICE credentials per content, for the transport-info that
        # trickles each candidate (XEP-0176 §5.3: ufrag and pwd go with
        # every candidate).
        $record set $sid local_ice [calls_ice_credentials $jingle]
        # Our own restart's offer (RestartIce): its credentials go out, and
        # the peer's that come back are the answer (FollowIceRestart).
        if {[dict get $call restarting] == 2 && $sdpType eq "offer"} {
            $record set $sid restarting 3
            $record set $sid restart_heard 0
            $self SendIceCredentials $sid [mymethod RestartHeard $sid]
            return
        }
        # The answer to a peer's ICE restart: its new credentials go out
        # in a transport-info; the session itself is not renegotiated.
        if {[dict get $call restarting] == 1 && $sdpType eq "answer"} {
            $record set $sid restarting 0
            $self SendIceCredentials $sid
            $self RenegSettled $sid
            return
        }
        # The caller's side of one: our new offer is set, and the peer's
        # description is the answer to it (FollowIceRestart).
        if {[dict get $call restarting] == 1 && $sdpType eq "offer" && $isInitiator} {
            $self ApplyRestartAnswer $sid
            return
        }
        # Our half of the SAS, read before the fingerprint is sealed:
        # every content's, the first also on its own for
        # <Security>'s -dtls_local.
        set ownFps [calls_fingerprints $jingle]
        set why [$self CheckOwnBinding $sid $ownFps]
        if {$why ne ""} {
            $self FailCall $sid $why security-error
            return
        }
        if {[llength $ownFps]} {
            $record set $sid dtls_local [lindex $ownFps 0]
            $record set $sid dtls_local_all $ownFps
            $self UpdateSecurity $sid
        }

        if {$sdpType eq "offer"} {
            $record set $sid jingle 1
            $self NoteContents $sid $jingle
            set jingle [jingle_action $jingle session-initiate $sid initiator $me]
            set room [dict get $call group]
            if {$room ne ""} {
                # XEP-0272: a session of a Muji conference says which.
                dict set jingle children [linsert [dict get $jingle children] 0 \
                    [j muji -ns $::tacky_jingle::NS_MUJI -room $room]]
            }
            # Our SAS nonce, committed to in the propose, revealed now the
            # callee's is in (the file header, "The SAS commitment").
            set call [$record get $sid]
            if {[dict get $call sas_nonce] ne "" && [dict get $call sas_peer_nonce] ne ""} {
                dict lappend jingle children \
                    [j reveal -ns $::tacky_jingle::NS_SAS_COMMIT -body [dict get $call sas_nonce]]
            }
        } elseif {$sdpType eq "answer"} {
            set jingle [jingle_action $jingle session-accept $sid responder $me]
            $record set $sid answered 1
            $self RenegSettled $sid
            if {[regexp -line {^a=setup:(active|passive)} $sdp -> role]} {
                $record set $sid our_setup $role
            }
        } else {
            return
        }
        $self ShipDescription $sid $jingle $sdpType $KEY_WAIT_STEPS
        # A caller that only takes video sends none, so no track of its
        # brought our camera up (pictures OnTrack).
        if {$sdpType eq "answer" && [$record has $sid] && [$record get $sid video_local]} {
            $self NativeCameraUp $sid
        }
    }

    # Send the session-initiate or session-accept, sealing its fingerprints
    # first when this call is OMEMO-verified. The peer's keys are usually in
    # hand -- omemo prepareDevice asked for them when the device was announced --
    # but an encrypt can still say not ready, in which case the description
    # waits a step and tries again. It is sealed for the device in the call
    # alone, whose key is the only one waited for (#206). A call whose key
    # never comes fails closed rather than go out with a fingerprint the
    # server could swap.
    method ShipDescription {sid jingle sdpType tries {cb ""}} {
        if {![$record has $sid]} return
        set call [$record get $sid]
        # A content-add taken back while it waited for the keys.
        if {[xsearch $jingle -get @action] eq "content-add"} {
            set reneg [dict get $call reneg]
            if {$reneg eq "" || [dict get $reneg by] ne "us"
                    || [xsearch $jingle content -gather @name] ne [dict get $reneg names]
                    || [llength [dict get $reneg dropped]]} return
        }
        # Nor a content the peer took back meanwhile: only what is left of
        # an answer to its content-add is accepted.
        if {[xsearch $jingle -get @action] eq "content-accept"} {
            set names [xsearch $jingle content -gather @name]
            set left [lmap name $names {
                if {[dict getdef $call contents $name removed 1]} continue
                set name
            }]
            if {![llength $left]} return
            if {$left ne $names} { set jingle [calls_jingle_only $jingle $left] }
        }
        # The chat was encrypted since the call began: no session is opened
        # in the clear in it. One that stands already goes on.
        if {$cb eq "" && [dict get $call driver] eq "" && [$self EncryptedPeer [dict get $call peer]]} {
            $self FailCall $sid "the chat is encrypted now" security-error
            return
        }
        if {[$self WantsOmemo $sid]} {
            set peer [jid bare [dict get $call peer]]
            # A group-call leg is sealed whatever the 1:1 chat's OMEMO mode:
            # under "OMEMO 2 alone" the 0.3 seal the draft has would be refused
            # TERMINAL, the leg failing closed as a seal failure.
            set anyMode [$legs is $sid]
            set dev [dict get $call omemo_device]
            set failed [catch {$self SealFingerprints $jingle $peer $dev $anyMode} sealed err]
            set barred [expr {$failed && [dict get $err -errorcode] eq {TACKY_OMEMO_TERMINAL DEVICE}}]
            if {$failed && !$barred} {
                if {[dict get $err -errorcode] eq "TACKY_OMEMO_NOT_READY" && $tries > 0} {
                    $record timer $sid keys[incr KeyWaits] $KEY_WAIT_STEP_MS \
                        [mymethod ShipDescription $sid $jingle $sdpType [expr {$tries - 1}] $cb]
                    return
                }
                # A group-call leg whose keys did not come in time (a loaded
                # server, a long device list) failed on no seal: it fails
                # with timeout, which neither side takes for a seal failure,
                # and groupcall dials it again (MaybeRedial, bounded), each
                # try finding the fetch further along. It never goes out
                # unsealed. A refused encrypt (TERMINAL) stays a seal failure.
                set why [expr {[dict get $err -errorcode] eq "TACKY_OMEMO_NOT_READY"
                               && $anyMode ? "timeout" : "security-error"}]
                $self FailCall $sid "OMEMO keys for $peer unavailable: $sealed" $why
                return
            }
            # The device that announced itself is the one that opens it, and
            # one not to be encrypted to (undecided beside a verified one,
            # declined) is not sealed for: the call ends here, where the
            # reason is known (BUG_84). A device whose key could not be had,
            # or that is not listed yet, is waited for as a not-ready
            # encrypt is.
            if {$barred || $dev ni [jingle_sealed_rids $sealed]} {
                set trust [$client omemo trustOf $peer $dev]
                if {$trust eq "" && $tries > 0} {
                    $record timer $sid keys[incr KeyWaits] $KEY_WAIT_STEP_MS \
                        [mymethod ShipDescription $sid $jingle $sdpType [expr {$tries - 1}] $cb]
                    return
                }
                # The reason is the host's; the peer, and every server on the
                # path, gets a bare security-error, not our trust decision
                # about their device in clear.
                lassign [calls_unsealed_reason $peer $dev $trust] why text
                # A key still not in after the wait is the same timeout as a
                # not-ready encrypt for a group-call leg (above); a key
                # undecided, declined or changed is the person's to settle.
                set jr [expr {$trust eq "" && $anyMode ? "timeout" : "security-error"}]
                $self FailCall $sid $why $jr ""
                return
            }
            # Sealed for the identity key the call has, or the one it has from
            # here on.
            set key [dict getdef [$client omemo Row $peer $dev] key ""]
            set why [$self WrongSealer $sid $dev $key]
            if {$why ne ""} {
                $self FailCall $sid $why security-error ""
                return
            }
            $record set $sid omemo_key $key
            set jingle $sealed
        }
        if {$cb ne ""} {
            # A content-add or content-accept: its own answer's handler.
        } elseif {$sdpType eq "offer" && [dict get $call direct] == 1} {
            set cb [mymethod OnDirectAck $sid [dict get $call direct_try]]
        } elseif {$sdpType eq "offer"} {
            set cb [mymethod OnInitiateAck $sid]
        } else {
            set cb [mymethod OnAcceptAck $sid]
        }
        $self SendJingle $sid $jingle $cb
    }

    # An error after the peer's session-accept, our own timeout for a peer that
    # never answered the initiate among them, ends nothing: the call is on.
    method OnInitiateAck {sid stanza} {
        if {[xsearch $stanza -get @type] eq "error"} {
            if {[$record has $sid] && [$record get $sid accepted]} {
                jlog inform "call $sid: an error to our session-initiate after its session-accept ignored"
                return
            }
            set cond [dict get [::tacky::xmpp::stanza_error $stanza] condition]
            $self Finish $sid failed "session-initiate rejected: $cond" -event Failed -silent 1
        }
    }

    method OnAcceptAck {sid stanza} {
        if {[xsearch $stanza -get @type] eq "error" && [$record has $sid]} {
            $client emit calls <Warning> -sid $sid -reason "session-accept rejected"
        }
    }

    # Backend state strings: new, connecting, connected, disconnected,
    # failed, closed. The internal `state` dict field tracks the full
    # lifecycle; only the connected/closed/failed transitions are surfaced
    # as <Active>/<Ended>/<Failed>. new/connecting are backend internals,
    # too short-lived to be useful to a GUI, and intentionally not emitted.
    # The pre-media transitions (<Outgoing>, <Incoming>, <Ringing>) are
    # emitted from the JMI handlers, not from here.
    method OnPcState {sid state} {
        if {![$record has $sid]} return
        set down [$self PathDown $sid]
        if {$state eq "connected"} {
            $record set $sid broken_at 0
            $record set $sid probe ""
            $record untimer $sid settle
        } elseif {[$record get $sid media_up]} {
            $record set $sid broken_at [tacky::clock milliseconds]
        }
        $record set $sid media_up [expr {$state eq "connected"}]
        if {$down && $state eq "connected"} { $self RenegSettled $sid }
        # ICE lost consent. The backend recovers or moves on to failed by
        # itself, so warn if it lasts (DISCONNECT_GRACE_MS) and leave the
        # call running. Any other state, or the call ending, takes the
        # warning back before it is said.
        if {$state eq "disconnected"} {
            if {![$record timed $sid lost]} {
                $record timer $sid lost $DISCONNECT_GRACE_MS [mymethod WarnInterrupted $sid]
            }
            return
        }
        $record untimer $sid lost
        # A failed path the caller restarts (or a restart still waiting) is
        # not the end of the call yet, and the call keeps its state.
        $record set $sid pc_failed [expr {$state eq "failed"}]
        if {$state eq "failed" && ([$self RestartIce $sid] || [$self AwaitRestart $sid])} {
            if {[$record has $sid] && [$record get $sid state] eq "active"
                    && ![$record getdef $sid warned 0]} { $self SayInterrupted $sid }
            return
        }
        set mapped [$self MapPcState $state]
        if {$mapped eq ""} return
        # A direct start's pc before anybody answered: the call is still
        # proposed, and rings out or is retracted as such.
        if {$mapped in {new connecting} && [$record get $sid direct] == 1} return
        set was [$record get $sid state]
        $record set $sid state $mapped
        switch -- $mapped {
            new        -
            connecting { return }
            active     {
                # The setup is over, and its watch: a path that breaks later
                # has its own (NoteInterrupted, ArmRestartWait).
                $record untimer $sid watch
                # Back up: on the new credentials, or on the old path by
                # itself. A restart of ours still waiting for the peer's
                # answer is let finish: a path that came back by itself in
                # the middle of an outage (a late check answered) is no
                # sign the outage is over, and the answer, once it comes,
                # is what puts the call on a path that works; its wait
                # (RestartTimedOut) leaves a call whose media is up alone.
                if {[$record get $sid restarting] == 0} { $record untimer $sid restart }
                $record set $sid ice_restarts 0
                # The first time only: a reconnect after an ICE restart
                # keeps the stamp, so the host's timer runs from the start.
                if {[$record get $sid answered_ts] eq ""} {
                    $record set $sid answered_ts [tacky::clock microseconds]
                }
                # Back after an interruption: active once media flows.
                if {[$self AwaitMedia $sid]} {
                    $record set $sid state connecting
                    return
                }
                # Told once: a path that flapped back before any <Warning>
                # changes nothing the host was told (the G06 gate's
                # <Active> in the middle of an outage, 2 s before its
                # Warning).
                if {$was eq "active" && ![$record getdef $sid warned 0]} return
                $record unset $sid warned
                $client emit calls <Active> -sid $sid \
                    -since [$record get $sid answered_ts]
                $self TellDue $sid
            }
            ended      {
                # The peer is told in Jingle too, as on a fatal media error:
                # Finish's JMI <finish/> alone leaves a peer that ends sessions
                # only on session-terminate (another.im's Android app) in the
                # call, its video frozen.
                # The media path closed under us before it ever connected:
                # that is a failure, whatever the backend calls it.
                $self Finish $sid [$self Outcome $sid failed] "media path closed" \
                    {*}[$ending IfSession $sid success]
            }
            failed     { $self MediaFailed $sid }
        }
    }

    method MediaFailed {sid {why "media path failed (ICE/DTLS)"}} {
        $self Finish $sid failed $why -event Failed {*}[$ending IfSession $sid connectivity-error]
    }

    method WarnInterrupted {sid} {
        $self SayInterrupted $sid
        if {[$record has $sid]} { $self RestartIce $sid }
    }

    method SayInterrupted {sid} {
        $record set $sid warned 1
        $self NoteInterrupted $sid
        $client emit calls <Warning> -sid $sid -reason "media path interrupted"
    }

    # The media path broke: from now on the call must show the peer's
    # packets again to be <Active> (MediaCheck), and fails at MEDIA_DEAD_MS
    # if it does not. Where the backend counts no RTP (-1: datachannel, the
    # host app's, the page's) the pc's word is all there is.
    method NoteInterrupted {sid} {
        if {![$record has $sid] || [$record timed $sid dead]} return
        set pc [$record get $sid pc]
        if {$pc eq -1 || [$peerconnection media $sid rtpReceived] < 0} return
        $record timer $sid dead $MEDIA_DEAD_MS [mymethod MediaDead $sid]
        $record set $sid media_rx [$peerconnection media $sid rtpReceived]
        if {![$record timed $sid check]} {
            $record timer $sid check $MEDIA_CHECK_MS [mymethod MediaCheck $sid]
        }
    }

    # The peer's media arrives while the engine calls the path broken: counted
    # by us (MediaCheck) or said by the page (`media_received`). An offer of a
    # restart nobody answered keeps some engines from ever saying connected
    # again (Firefox), and both sides hear each other: so the media's word
    # goes before the engine's. The break counts from here on.
    method MediaArrived {sid} {
        if {![$record has $sid] || [$record get $sid media_up] || [$record get $sid answered_ts] eq ""} return
        set now [tacky::clock milliseconds]
        $record set $sid media_at $now
        $record set $sid broken_at $now
        if {[$record timed $sid dead]} {
            $record untimer $sid dead
            $record timer $sid dead $MEDIA_DEAD_MS [mymethod MediaDead $sid]
        }
        if {![$record getdef $sid warned 0]} return
        $record unset $sid warned
        $record set $sid state active
        $client emit calls <Active> -sid $sid -since [$record get $sid answered_ts]
        $self TellDue $sid
    }

    # Whether it arrives now, and did not only since the break.
    method MediaArrives {sid} {
        set at [$record get $sid media_at]
        expr {$at && [tacky::clock milliseconds] - $at < $MEDIA_FRESH_MS}
    }

    # The pc says connected after an interruption: <Active> waits for the
    # peer's packets (MediaCheck); 1 while it does, 0 for a call that has
    # nothing to wait for.
    method AwaitMedia {sid} {
        if {![$record timed $sid dead]} { return 0 }
        $record set $sid media_connected_at [tacky::clock milliseconds]
        if {![$record timed $sid check]} {
            $record timer $sid check $MEDIA_CHECK_MS [mymethod MediaCheck $sid]
        }
        return 1
    }

    method MediaCheck {sid} {
        set call [$record get $sid]
        set pc [dict get $call pc]
        if {$pc eq -1} return
        set rx [$peerconnection media $sid rtpReceived]
        set more [expr {$rx > [dict get $call media_rx]}]
        $record set $sid media_rx $rx
        if {$more && ![dict get $call media_up]} {
            $self MediaArrived $sid
            if {[$record has $sid]} { $record timer $sid check $MEDIA_CHECK_MS [mymethod MediaCheck $sid] }
            return
        }
        if {$more} {
            jlog inform "call $sid: the peer's media arrives again"
            $self CancelMediaWatch $sid
            $record set $sid state active
            # Told already where it came before the engine said connected.
            if {[$record getdef $sid warned 0]} {
                $record unset $sid warned
                $client emit calls <Active> -sid $sid -since [dict get $call answered_ts]
            }
            $self TellDue $sid
            return
        }
        if {[dict get $call media_up] && [tacky::clock milliseconds] - [dict get $call media_connected_at] >= $MEDIA_RESUME_MS} {
            # Connected and silent: the path the agent kept carries nothing.
            # A new one (an ICE restart, the caller's to start) is tried, and
            # the wait starts over once it connects.
            if {[$self RestartIce $sid]} {
                jlog inform "call $sid: connected but no media for [expr {$MEDIA_RESUME_MS / 1000}] s; restarting ICE"
                $record set $sid media_connected_at [tacky::clock milliseconds]
            }
        }
        $record timer $sid check $MEDIA_CHECK_MS [mymethod MediaCheck $sid]
    }

    # MEDIA_DEAD_MS after the interruption the peer's media has not come
    # back: the call fails rather than stay up and silent.
    method MediaDead {sid} {
        jlog inform "call $sid: no media [expr {$MEDIA_DEAD_MS / 1000}] s after the path broke; ending it"
        $self CancelMediaWatch $sid
        $self MediaFailed $sid "media did not come back after the path broke"
    }

    method CancelMediaWatch {sid} {
        $record untimer $sid dead
        $record untimer $sid check
    }

    # Restart ICE on a call whose media path broke (RESTART_WAIT_MS): the
    # caller sets an offer under new credentials, which go to the peer in a
    # transport-info (OnLocalDescription), and the peer's new ones that come
    # back are the answer to it (FollowIceRestart). Only the caller starts
    # one, so two never cross; the callee follows. 1 while a restart is
    # under way (this one or an earlier one still waiting), else 0.
    #
    # A page makes one only with a peer that follows it (FollowsRestarts). An
    # offer nobody answers harms the call that was: Firefox never says
    # connected again, Chromium sends from a new port that the other side's
    # Firefox drops, and a rollback mends neither. One answered while the old
    # path is there does the same: Chromium stays on it and never tries the new
    # one, with Firefox waiting for that, and an engine of ours does as Chromium
    # does. So a restart is made only where the path does not come back by
    # itself (ProbePeer).
    # -now 1: the peer has just renewed its side, so neither is asked.
    method RestartIce {sid args} {
        if {![$record has $sid]} { return 0 }
        set call [$record get $sid]
        if {[$record timed $sid restart]} { return 1 }
        if {![dict get $call initiator] || ![dict get $call accepted]
                || [dict get $call pc] eq -1 || [dict get $call restarting]
                || [dict get $call ice_restarts] >= $MAX_ICE_RESTARTS
                || ![$peerconnection can restartIce]
                || [$peerconnection can pageReports] && ![$self FollowsRestarts $sid]} { return 0 }
        if {[dict get $call media_up]} {
            # Connected and silent (MediaCheck): the peer is there, and an
            # engine of ours restarts at once. A page counts no packets.
            if {[$peerconnection can pageReports] && ![dict getdef $args -now 0]} { return 0 }
        } elseif {![dict getdef $args -now 0] && [dict get $call probe] ne "over"} {
            $self ProbePeer $sid
            return 1
        }
        # A content-add waiting for its answer has the pc's offer: the
        # restart follows it (RenegNext), which RENEG_TIMEOUT_MS bounds.
        # One the peer may hold for the path goes back now.
        if {([$self TwoVideoPeer $sid] || [$peerconnection can pageReports])
                && [$self RenegBusy $sid] && ![$self YieldToRestart $sid]} {
            if {![$record has $sid]} { return 0 }
            $record set $sid restart_due 1
            # What is before it may never end (a camera prompt nobody answers).
            $self ArmRestartWait $sid
            return 1
        }
        # An engine of ours is bound by MAX_ICE_RESTARTS from connect to connect.
        if {[$peerconnection can pageReports] && ![$self MayRenew $sid]} { return 0 }
        $record set $sid probe ""
        $record set $sid ice_restarts [expr {[dict get $call ice_restarts] + 1}]
        $record set $sid restarting 2
        $self ArmRestartWait $sid
        jlog inform "call $sid: media path broke, restarting ICE\
            ([$record get $sid ice_restarts] of $MAX_ICE_RESTARTS)"
        $peerconnection media $sid setLocalDescription -type offer -ice-restart 1
        return 1
    }

    # A restart waits for the peer to answer an empty session-info, a
    # ping (XEP-0166 §7.2.9): a network that is gone takes the signalling with
    # it, an offer then would reach the peer when the old path is back too, and
    # only harm it. Answered, the path has PATH_SETTLE_MS; gone still, the
    # restart is made, and its offer is answered at once. An error is an answer
    # too. No answer, no restart: the old path may still come back, and the call
    # ends in its time (RestartTimedOut). Monal answers none, and follows no
    # restart either.
    #
    # A ping or its answer can be lost with a stream, ours or the peer's. So it
    # is asked again (ProbeAgain) on a fresh stream of ours (OnFreshStream), as
    # a wait runs out, and a moment after a server said that the peer is away.
    method ProbePeer {sid} {
        $self ArmRestartWait $sid
        if {[$record get $sid probe] eq ""} { $self Probe $sid }
    }

    method Probe {sid} {
        $record set $sid probe [set id [incr ProbeCount]]
        $holdmute SendSessionInfo $sid {} [mymethod PeerProbed $sid $id]
    }

    method ProbeAgain {sid} {
        if {![string is integer -strict [$record get $sid probe]]} return
        $record untimer $sid settle
        if {[$self PathBack $sid]} {
            $record set $sid probe ""
            return
        }
        $self Probe $sid
    }

    # Any answer says that the peer is there, but one a server gives in its
    # place: an offer now would reach nobody.
    method PeerProbed {sid id stanza} {
        if {![$record has $sid] || [$record get $sid probe] ne $id} return
        if {[xsearch $stanza -get @type] eq "error"
                && [dict get [::tacky::xmpp::stanza_error $stanza] condition] in $PEER_AWAY} {
            $record timer $sid settle $PATH_SETTLE_MS [mymethod ProbeAgain $sid]
            return
        }
        $record set $sid probe settling
        $record timer $sid settle $PATH_SETTLE_MS [mymethod PathSettled $sid]
    }

    # Whether a restart is not needed any more. Media that comes while the engine
    # calls the path broken may come one way only; the call of a peer that is not
    # known to follow restarts ends at RESTART_WAIT_MS all the same, so it is
    # still offered one.
    method PathBack {sid} {
        expr {[$record get $sid media_up] || [$self FollowsRestarts $sid] && [$self MediaArrives $sid]}
    }

    method PathSettled {sid {longer 1}} {
        if {[$record get $sid probe] ne "settling"} return
        if {[$self PathBack $sid]} {
            $record set $sid probe ""
            return
        }
        # Longer where the path is likely to come back: our engine's failed waits
        # for the peer to look, and media that arrives says that it is coming.
        if {$longer && ([$record get $sid pc_failed] || [$self MediaArrives $sid])} {
            set left [expr {$MEDIA_DEAD_MS - [$self BrokenFor $sid] - $RESTART_LEFT_MS}]
            $record timer $sid settle [expr {max(0, min($PATH_FAILED_SETTLE_MS, $left))}] [mymethod PathSettled $sid 0]
            return
        }
        jlog inform "call $sid: the peer answers and the media path is still gone"
        $record set $sid probe over
        $record untimer $sid restart
        if {![$self RestartIce $sid] && [$record has $sid] && [$record get $sid pc_failed]} {
            $self MediaFailed $sid
        }
    }

    # Whether the peer is known to follow an ICE restart: it restarted in this
    # call, or answered one. Nothing in XEP-0176 or 0371 says whether one can.
    method FollowsRestarts {sid} { $record get $sid followed }

    # Whether we may take new ICE credentials once more (MAX_RENEWS), counted.
    method MayRenew {sid} {
        set now [tacky::clock milliseconds]
        set had [lmap at [$record get $sid renewed] {
            if {$now - $at >= $RENEW_PERIOD_MS} continue
            set at
        }]
        if {[llength $had] >= $MAX_RENEWS} {
            jlog warn "call $sid: $MAX_RENEWS ICE restarts in [expr {$RENEW_PERIOD_MS / 1000}] s; no more for now"
            return 0
        }
        $record set $sid renewed [list {*}$had $now]
        return 1
    }

    # A restart, ours or the peer's, has RESTART_WAIT_MS to connect: a
    # `failed` meanwhile waits for it (RestartIce answers 1). No longer than
    # the call may be without its path.
    method ArmRestartWait {sid {wait ""}} {
        if {[$record timed $sid restart]} return
        if {$wait eq ""} { set wait $RESTART_WAIT_MS }
        set left [expr {$MEDIA_DEAD_MS - [$self BrokenFor $sid]}]
        $record timer $sid restart [expr {max(0, min($wait, $left))}] [mymethod RestartTimedOut $sid]
    }

    # How long the path that was there has been gone, in ms; 0 while it is.
    method BrokenFor {sid} {
        set at [$record get $sid broken_at]
        expr {$at ? [tacky::clock milliseconds] - $at : 0}
    }

    # The callee's path failed. The restart is the caller's, and may be on its
    # way over the same broken network: waited for where the caller makes one
    # (FollowsRestarts). Any other's call ends here. 1 while it waits.
    method AwaitRestart {sid} {
        set call [$record get $sid]
        if {[dict get $call initiator] || ![dict get $call answered] || [dict get $call answered_ts] eq ""
                || ![$peerconnection can iceRestart] || ![$self FollowsRestarts $sid]
                || [$self BrokenFor $sid] >= $MEDIA_DEAD_MS} { return 0 }
        $self ArmRestartWait $sid
        return 1
    }

    # The restart did not bring the path back in time. A path that came back
    # by itself meanwhile is left be, the restart given up. Gone still, up to
    # MEDIA_DEAD_MS: ours that the peer has not even acknowledged is on its way
    # and waited for, one it answered is made again, and the callee waits for
    # the caller's next. A peer that acknowledged ours and sent no credentials
    # knows no restart, and the old path is all there is: over once the engine
    # says so. So is a call that never connected. None of them ends while the
    # peer's media arrives.
    #
    # All that is for a peer that follows restarts (FollowsRestarts). Any other's
    # call ends here: an offer it may not answer takes the old path from it. Only
    # where it answered the ping in this time it is still offered the restart.
    method RestartTimedOut {sid} {
        set call [$record get $sid]
        set follows [$self FollowsRestarts $sid]
        if {!$follows && [dict get $call probe] eq "settling" && ![dict get $call media_up]} {
            $self ArmRestartWait $sid
            return
        }
        set ours [expr {[dict get $call restarting] in {2 3}}]
        set on [expr {$follows && ![dict get $call media_up] && [dict get $call answered_ts] ne ""
            && [$self BrokenFor $sid] < $MEDIA_DEAD_MS}]
        if {$on && ([dict get $call probe] ne ""
                || [dict get $call restarting] == 3 && ![dict get $call restart_heard])} {
            $self ArmRestartWait $sid
            # One that waits for our own stream goes out with it.
            if {[$client iq IsLive]} { $self ProbeAgain $sid }
            return
        }
        if {$on && $ours && ![dict get $call pc_failed]} {
            $self ArmRestartWait $sid $PATH_LOOK_MS
            return
        }
        # Ours (2 and 3) as the peer's (1), which the page or the engine never
        # answered: a restart whose answer never came must not block the next.
        if {[dict get $call restarting] == 3} { $record set $sid restart_late 1 }
        $record set $sid restarting 0
        $self RenegSettled $sid
        if {![$record has $sid] || [$record get $sid media_up] || [$record timed $sid restart]} return
        if {$follows && [$self MediaArrives $sid]} {
            $self ArmRestartWait $sid $PATH_LOOK_MS
            return
        }
        jlog inform "call $sid: the ICE restart did not reconnect"
        if {$on && !$ours && ([$self RestartIce $sid] || [$self AwaitRestart $sid])} return
        $self MediaFailed $sid
    }

    # The peer's word on the transport-info of our restart: any says that it
    # got there.
    method RestartHeard {sid stanza} {
        if {[$record has $sid]} { $record set $sid restart_heard 1 }
    }

    method MapPcState {state} {
        switch -- $state {
            new          { return new }
            connecting   { return connecting }
            connected    { return active }
            failed       { return failed }
            closed       { return ended }
            disconnected { return "" }
            default      { return "" }
        }
    }

    # =========================================================================
    # Incoming JMI <message> dispatch (XEP-0353)
    # =========================================================================

    # Returns 1 if the stanza was claimed (had a JMI child), 0 otherwise.
    #
    # Carbons (XEP-0280) arrive unwrapped (client UnwrapCarbon, which
    # refuses one not from our own account): a sent carbon is a sibling
    # device's own JMI message, from our bare JID; a received carbon is the
    # peer's message to a sibling, addressed to that sibling's full JID,
    # and is not ours to act on -- the peer's retract to the device that
    # proceeded late (HandleJmiProceed) must not end the call on the one
    # that took it.
    method OnMessage {stanza} {
        set ns $::tacky_jingle::NS_JMI
        # Every message passes here, and few are a call's: one look first.
        set jmi 0
        foreach child [dict get $stanza children] {
            if {[dict get $child ns] eq $ns} { set jmi 1; break }
        }
        if {!$jmi} { return 0 }
        foreach action {propose proceed accept ringing reject retract finish} {
            set child [xsearch $stanza $action -ns $ns -get node]
            if {$child eq ""} continue
            set sid [xsearch $child -get @id]
            # An error is an answer to a message of ours, and may bring it
            # back whole (RFC 6120 8.3.1): nobody's word on any call.
            if {[xsearch $stanza -get @type] eq "error"} {
                $self JmiRefused $action $sid [xsearch $stanza -get @from] \
                    [lindex [xsearch $stanza error * -gather tag] 0]
                return 1
            }
            # Behind the archive pages waiting for the roster (Deferred),
            # in the order it came.
            if {![$record has $sid] && [$self DeferMessage $stanza]} { return 1 }
            set from [xsearch $stanza -get @from]
            set to [xsearch $stanza -get @to]
            set myJid [$client cget -jid]
            if {$from ne "" && $to ne "" && [jid valid $from] && [jid valid $to]
                    && ![jid matches-bare $from $myJid] && [jid resource $to] ne ""
                    && [jid norm $to] ne [jid norm $myJid]} {
                # Not ours to act on, but the call is the account's: its
                # row here (ObserveSibling).
                $self ObserveSibling $action $child $from $to [tacky::clock microseconds]
                return 1
            }
            if {[$self OtherWay $sid $stanza]} {
                jlog inform "call $sid: a $action from $from that is not of the call's signalling ignored"
                return 1
            }
            $tier doubtOver $action $sid $from
            if {$action in {proceed accept reject} && [jid valid $from] && [jid matches-bare $from $myJid]
                    && [jid norm $from] ne [jid norm $myJid]} { $openings AnswerUnsaid $sid }
            # A sibling's own word on a call this device does not hold: its
            # outgoing propose, retract or finish, its proceed or reject of
            # a call that never rang here (ObserveSibling).
            if {[jid valid $from] && [jid matches-bare $from $myJid]
                    && [jid norm $from] ne [jid norm $myJid] && ![$record has $sid]} {
                $self ObserveSibling $action $child $from $to [tacky::clock microseconds]
            }
            switch -- $action {
                propose { $self HandleJmiPropose $stanza $sid $from }
                proceed { $self HandleJmiProceed $stanza $sid $from }
                accept  { $self HandleJmiAccept  $stanza $sid $from }
                ringing { $self HandleJmiRinging $stanza $sid $from }
                reject  { $self HandleJmiReject  $stanza $sid $from }
                retract { $self HandleJmiRetract $stanza $sid $from }
                finish  { $self HandleJmiFinish  $stanza $sid $from }
            }
            return 1
        }
        return 0
    }

    method HandleJmiPropose {stanza sid from} {
        # Carbon of our own outbound propose: drop.
        set myBare [jid bare [$client cget -jid]]
        if {[jid bare $from] eq $myBare} return
        # A call this device already finished (Settled): its propose again,
        # resent from a stream's queue or read from the archive, is over.
        if {[$record settled $sid] && ![$record has $sid]} {
            jlog debug "call propose $sid from [jid bare $from] dropped: the call is over here"
            return
        }
        # In an encrypted Matrix chat a call is inside the encryption, and
        # one in the clear is no peer's, as an m.call.* in the clear is not
        # (matrix.tcl): the gateway could write it, and be its other end.
        set driver [dict getdef $stanza driver_call ""]
        if {$driver eq "" && [$self EncryptedPeer $from]} {
            jlog inform "call propose $sid in the clear in the encrypted chat with [jid bare $from] ignored"
            return
        }
        # Duplicate or sid collision: ignore -- unless it is our own
        # propose's sid coming from the account we are calling, which is
        # the tie-break below with the sids equal.
        if {[$record has $sid]} {
            set ours [$record get $sid]
            if {![dict get $ours initiator] || [dict get $ours state] ne "proposed"
                    || ![jid matches-bare $from [dict get $ours peer]]} return
        }
        # The stranger rule (message.tcl StrangerBlocked)
        # holds for a call as for a message: JMI reaches this module before
        # the message module, and a propose from anyone would ring, answer
        # <ringing/> -- telling the sender this device is online -- and
        # leave a missed-call row, as often as anyone cares to send one.
        set bare [jid bare $from]
        # A room's occupant (room/nick of a room we are in, joining,
        # bookmarked or subscribed to) is not a caller: a 1:1 call is
        # placed between accounts, and the room's bare JID, which the
        # stranger rule admits for the room's sake, would let anyone in a
        # public room ring us, learn from our <ringing/> that this device
        # is online and leave a missed call under the room, with a fresh
        # sid as often as they like. Dropped unanswered, whatever the
        # rule; a group call is the room's own (groupcall.tcl).
        set judged [$callers judge $from $stanza]
        if {$judged eq "occupant"} {
            jlog debug "call propose from $from dropped: an occupant of a room, not an account"
            return
        }
        # The rule is the call's own setting, calls_from_strangers, where
        # the host wrote it (message CallStrangerBlocked): a host that lets
        # strangers write but not ring must be able to say so here, before
        # <ringing/> answers, not after <Incoming> -- the caller would have
        # learnt this device is online and its full JID by then.
        if {$judged eq "stranger"} {
            jlog debug "call propose from $bare dropped: no subscription and calls from strangers are off"
            if {![$tier turned $sid $from $stanza]} return
            $client emit message <Blocked> -from $bare -reason stranger
            return
        }

        set ns $::tacky_jingle::NS_JMI
        set child [xsearch $stanza propose -ns $ns -get node]
        set hasVideo [$self ProposeHasVideo $child]

        # A propose that waited in offline storage longer than a call
        # rings is over: it is logged as missed and does not ring, nor
        # tell the caller we are here. Only our server's stamp (or our
        # account's) is taken; a sender's own <delay/> says nothing. The
        # age is on our clock (TrustedAge), the bound the ring after the
        # shift; with no offset known at all the verdict forgives the skew
        # an absent one may hide (StaleLimitUs): a call missed for a clock
        # set wrong is worse than a ring for one the caller gave up, whose
        # retract follows in the same flush.
        set age [$self TrustedAge $stanza]
        # Before this session's answer the offset in hand is an earlier
        # session's, and a clock set since (hours, a manual time zone put
        # right) outdates it by more than the allowance: one that would
        # make the propose older than its stamp as written is not believed
        # until it is measured again, as with no offset at all.
        if {$age ne "" && ![$self OffsetFresh]} {
            set off [$self KnownOffset]
            if {[string is wide -strict $off] && $off > 0} {
                set age [expr {max(0, $age - $off)}]
            }
        }
        # From a server's offline store, after the archive has brought the
        # same call and its row is filed (ObserveSibling): over, and no
        # second row, as ObserveArchive has it.
        if {$driver eq "" && $age ne "" && [$tier logged $from $sid]} {
            jlog debug "call propose $sid from $bare dropped: the call is in the history"
            $self NoteSettled $sid
            return
        }
        # A driver's call rings for what its own protocol leaves of the
        # ring, which the driver judged by that protocol's own word of when
        # the call began (`driver_ring_ms` on what it feeds): none left is
        # the stale call, `driver_age_us` old, and unlike a propose out of
        # offline storage, whose retract follows it, nothing else will say
        # that somebody called.
        set ringMs ""
        set told 0
        if {$driver ne "" && [dict exists $stanza driver_ring_ms]} {
            set ringMs [dict get $stanza driver_ring_ms]
            set age ""
            if {$ringMs <= 0} {
                set age [expr {max([dict getdef $stanza driver_age_us 0], [$self StaleLimitUs] + 1)}]
                # `driver_untold`: old history, a row and no news.
                set told [expr {![dict exists $stanza driver_untold]}]
            }
        }
        if {$age ne "" && $age > [$self StaleLimitUs]} {
            jlog inform "call propose $sid from [jid bare $from] is [expr {$age / 1000000}] s old; not ringing"
            $ending Over $sid $from $hasVideo missed stale -driver $driver -told $told
            return
        }

        # Through a proxy a call cannot be had (Blocked): the caller is
        # told at once rather than left ringing, and the call is logged
        # as missed so the user learns someone tried.
        if {[$self Blocked] ne ""} {
            jlog inform "call propose $sid from [jid bare $from] refused: the account's connections go through a proxy"
            $self SendJmi $from $sid [$self BuildJmiMessage $from reject $sid 0 0 unsupported-transports]
            $ending Over $sid $from $hasVideo missed proxy -driver $driver
            return
        }

        # Crossing proposes (XEP-0353 §3.6): we are calling this account
        # too. The lower sid (i;octet) wins, and on equal sids the lower
        # JID; the loser's propose is rejected with <tie-break/> by the
        # side that receives it. Ours winning, theirs is rejected here and
        # never rings; theirs winning, ours is given up and theirs rings.
        dict for {ours call} [$record all] {
            if {![dict get $call initiator] || [dict get $call state] ne "proposed"} continue
            if {![jid matches-bare $from [dict get $call peer]]} continue
            set cmp [string compare $ours $sid]
            if {$cmp == 0} {
                set cmp [string compare [jid norm [$client cget -jid]] [jid norm $from]]
            }
            if {$cmp < 0} {
                $self SendJmi $from $sid [$self BuildJmiMessage $from reject $sid 0 0 expired 1]
                return
            }
            $self DropDirect $ours cancel
            $self Finish $ours unanswered tie-break
        }

        # One call at a time: with any other up -- ringing, proposed or
        # connected, a group call's legs included -- this one is turned
        # away with <busy/> (XEP-0353 §4) and never rings; it is missed,
        # and the caller knows why at once.
        if {[$record count] > 0} {
            $self SendJmi $from $sid [$self BuildJmiMessage $from reject $sid 0 0 busy]
            $ending Over $sid $from $hasVideo missed busy -driver $driver
            return
        }

        $record new $sid $from in ringing driver $driver
        $record set $sid video_remote $hasVideo
        $self LearnGateway $sid
        $self NoteAnnouncedDevice $sid $child
        $self NoteSasCommit $sid $child
        # We answer video symmetrically: if they offered it, we intend to
        # send it too (the GUI can still mute the camera).
        $record set $sid video_local $hasVideo

        $self ArmRingTimer $sid $ringMs

        # XEP-0353 §4: tell the initiator this device is alerting the user.
        $self SendJmi $from $sid [$self BuildJmiMessage $from ringing $sid 0]
        $client emit calls <Incoming> -sid $sid -from [jid bare $from] \
            -video $hasVideo
    }

    method HandleJmiRinging {stanza sid from} {
        if {![$record has $sid]} return
        set call [$record get $sid]
        # A device that starts ringing once another took the direct start: no
        # <proceed/> of that one told it, so we do.
        if {[dict get $call direct] == 2 && [jid matches-bare $from [dict get $call peer]]
                && [jid resource $from] ne "" && $from ne [dict get $call peer]} {
            $self SendJmi $from $sid [$self BuildJmiMessage $from retract $sid 0 0 cancel]
            return
        }
        if {[dict get $call state] ne "proposed"
                || ![dict get $call initiator]} return
        if {![$self JmiPeerMatches $sid $from]} return
        if {[dict get $call direct] == 1 && $from ni [dict get $call direct_rang]} {
            $record set $sid direct_rang [linsert [dict get $call direct_rang] end $from]
        }
        # The state stays proposed, so this is the only trace `list` has.
        $record set $sid peer_ringing 1
        $client emit calls <Ringing> -sid $sid
    }

    method HandleJmiProceed {stanza sid from} {
        if {![$record has $sid]} return
        set call [$record get $sid]
        set state [dict get $call state]
        set myJid [$client cget -jid]
        set myBare [jid bare $myJid]

        # Carbon of someone else's proceed on a call we're ringing on
        # (another device of ours answered): drop our ringing state.
        if {$state eq "ringing" && [jid bare $from] eq $myBare \
                && $from ne $myJid} {
            $self Finish $sid other_device
            return
        }
        # Another device of ours proceeded too, after this one did: the
        # caller takes one of us, and which is its word (a session-initiate
        # here, else its retract or nothing). Noted, so that this device,
        # if not taken, ends as answered elsewhere rather than as missed or
        # failed.
        if {$state eq "proceeded" && ![dict get $call initiator]
                && [jid bare $from] eq $myBare && $from ne $myJid} {
            $record set $sid sibling_proceeded 1
            return
        }
        # We're the original caller: latch full JID, then fetch the
        # server's STUN/TURN list (XEP-0215). StartOutgoingMedia runs in
        # the extdisco callback once the iceServers list is in hand.
        # A second resource of the peer's proceeding after another did (a
        # race the carbons of the first proceed did not win): that device
        # is told the call went elsewhere, so it does not wait for a
        # session-initiate that will not come.
        if {[dict get $call initiator] && $state ne "proposed"
                && [jid matches-bare $from [dict get $call peer]]
                && [jid resource $from] ne "" && $from ne [dict get $call peer]} {
            $self SendJmi $from $sid [$self BuildJmiMessage $from retract $sid 0 0 cancel]
            return
        }
        if {$state eq "proposed" && [dict get $call initiator]} {
            if {![$self JmiPeerMatches $sid $from]} return
            if {[dict get $call direct] == 1 && ![$self DirectProceeds $sid $stanza $from]} return
            $record set $sid peer $from
            $record set $sid state proceeded
            $self ArmSetupTimer $sid
            foreach theirs [$self RingsFrom [jid bare $from]] { $self DropCrossed $theirs }
            $self NoteAnnouncedDevice $sid \
                [xsearch $stanza proceed -ns $::tacky_jingle::NS_JMI -get node]
            $self NoteSasNonce $sid \
                [xsearch $stanza proceed -ns $::tacky_jingle::NS_JMI -get node]
            $client extdisco fetch -command [mymethod StartOutgoingMedia $sid]
        }
    }

    # Our JMI message $action could not be delivered. A <propose/>, by the
    # contact's server: the call we placed failed, unless a session started
    # directly is on its way to a device. A <proceed/>: the caller is gone or
    # knows no such call, told now and not when the setup watch runs out. The
    # others end what is over here already. Nothing goes back.
    method JmiRefused {action sid from cond} {
        if {![$self PeerMatches $sid $from]} return
        set call [$record get $sid]
        set state [dict get $call state]
        if {$action eq "propose" && $state eq "proposed" && [dict get $call direct] == 0
                && [jid resource $from] eq ""} {
            $self Finish $sid failed "the call could not be placed ($cond)" -event Failed
        } elseif {$action eq "proceed" && $state eq "proceeded"
                && ![dict get $call initiator] && ![dict get $call jingle]} {
            if {[dict getdef $call sibling_proceeded 0]} {
                $self Finish $sid other_device
                return
            }
            $self Finish $sid failed "the caller could not be answered ($cond)" -event Failed
        }
    }

    # -- The direct start (since 1.5.0) -----------------------------------
    #
    # XEP-0353 speaks of the "(intentionally) missing discovery of this
    # protocol", so a contact whose devices announce Jingle calls and not
    # urn:xmpp:jingle-message:0 can be called (caps callable): it may answer
    # a <propose/> without having said so, or not know it at all. So the call
    # starts as any does, with the <propose/>, and when nothing answers it
    # for DIRECT_START_MS -- no <ringing/>, <proceed/> or <reject/> -- the
    # session-initiate goes to the contact's best device that takes calls
    # (DirectResource). Never where some device of the contact announces
    # XEP-0353: that one is asked and waited for as ever, as is a contact
    # with nothing online, a phone the push has yet to wake. Nor while the
    # features of any device online are still being asked for (caps
    # StillAsked): it may be one that announces it and seals its calls. The
    # start then waits for its answer, or for caps to give it up, as long as
    # the call rings.
    #
    # Until the accept the call stays `proposed` (`direct` 1), its peer that
    # device: the ring goes on to run out at its time, and the <propose/>
    # stands, since a device may still answer that one. What comes then:
    #   - its session-accept takes the call (DirectTaken): from there it is a
    #     call like any other, and every other device online, or one that
    #     starts to ring later, gets a <retract/> of its own, no <proceed/> of
    #     the taker's having told it (a client may ring for the <propose/>
    #     without a <ringing/>). Not the bare JID: the archive would say to
    #     the contact's other devices that they missed a call they took.
    #   - a late <proceed/> from another device: the person answered there,
    #     so the direct session is ended (<cancel/>) and the call goes to
    #     that device, with a peer connection of its own (DropDirect).
    #   - one from the same device, which so knows both: before the
    #     session-initiate went out, that is a proceed like any; after it,
    #     the session is the one the device is taking, if it acknowledged it,
    #     and else started afresh once it has refused it (OnDirectAck).
    #   - a hangup, a <reject/>, a ring that ran out or our losing a
    #     tie-break: the direct session is ended, and the rest is as for any
    #     proposed call, the <retract/> stopping whatever rings.
    #   - the device refusing the session-initiate with an error: the next
    #     device that can be called this way is tried, one that rang or is
    #     asked by the <propose/> alone is waited for (DirectOthers), as is
    #     the same device when it only wants its <proceed/> first
    #     (unexpected-request). With none of these nobody is left to answer,
    #     and the call fails at once.
    #   - its session-terminate for a fault (it cannot take the call): the
    #     same, since a phone the push has yet to wake may (DirectRefused);
    #     for anything else, a decline, the call's end.
    # One row and one end, whatever was tried: the sid is the same.
    #
    # OMEMO: no <proceed/>, so no device of the peer's to seal for, and the
    # session goes out as to any peer that announced none, encryption
    # `none`. A server that strips XEP-0353 from the contact's features and
    # holds its answers back could so have a call unsealed that would have
    # been sealed: there is no direct start to a contact whose calls were
    # sealed before, nor to one with a device the user verified
    # (DirectForbidden), and the call rings out as a proposed one. A device that does announce one, in its late
    # proceed, is held to it: its accept has to be sealed. Nor is there a
    # SAS commitment, whose nonces the two JMI messages carry: the SAS is
    # the older seven.
    #
    # The microphone and the camera are attached with the peer connection,
    # as after a proceed, so they open while the call rings. Nothing of
    # them leaves before the session-accept: the pc has no description of
    # the peer's until HandleSessionAccept applies it, so neither ICE nor
    # DTLS has anyone to run with, and what the device trickles before is
    # held (HandleTransportInfo).
    method ArmDirectStart {sid} {
        if {![$record has $sid]} return
        set call [$record get $sid]
        if {[dict get $call driver] ne ""
                || [$self DirectResource [dict get $call peer] [dict get $call video_local]] eq ""} return
        $record timer $sid direct $DIRECT_START_MS [mymethod DirectStart $sid]
    }

    # The full JID a direct start goes to: of the contact's devices online
    # whose caps have what a call needs (caps CALL_FEATURES) and DTLS-SRTP,
    # without which our description is nothing to it (caps callable), for a video
    # call one that takes video first, then the highest priority. "" when
    # there is none, or when any device announces XEP-0353. Those in $refused
    # said no to this call already.
    method DirectResource {bare video {refused {}}} {
        if {[catch {$client presence resources -jid $bare} resources]} { return "" }
        set best ""
        set bestRank {}
        set needs [list {*}$::tacky_caps::CALL_FEATURES $::tacky_jingle::NS_DTLS]
        dict for {res entry} $resources {
            set have [dict getdef $entry client features {}]
            if {$::tacky_jingle::NS_JMI in $have} { return "" }
            if {$res eq "" || [llength [calls_lsubtract $needs $have]]
                    || "[jid bare $bare]/$res" in $refused} continue
            set rank [list [expr {$video && "urn:xmpp:jingle:apps:rtp:video" in $have}] \
                [dict getdef $entry priority 0]]
            if {$best eq "" || [lindex $rank 0] > [lindex $bestRank 0]
                    || ([lindex $rank 0] == [lindex $bestRank 0]
                        && [lindex $rank 1] > [lindex $bestRank 1])} {
                set best $res
                set bestRank $rank
            }
        }
        if {$best eq ""} { return "" }
        return [jid bare $bare]/$best
    }

    # Why the contact's call may not be started unsealed, "" when it may: its
    # calls were sealed with us before (the record behind OpenFingerprints'
    # warning, but one that cannot be read, the call tier's shut store among
    # them, forbids too), or the user verified a device of it and the chat's
    # OMEMO is on, where a call answered on any other device fails as well
    # (calls_unsealed_reason); nor before our OMEMO identity is loaded, when
    # neither can be told.
    method DirectForbidden {peer} {
        set bare [jid norm [jid bare $peer]]
        if {[$fingerprints sealedNow $bare]} { return "calls with $bare were sealed before" }
        set why [$tier directBarred $bare]
        if {$why ne ""} { return $why }
        set omemo [$tier sealer]
        if {[$tier canSeal] && ![{*}$omemo IdentityLoaded]} {
            return "the OMEMO identity is not loaded, so whether a device of $bare is verified is not known"
        }
        if {$omemo ne "" && [{*}$omemo usableAnnounced $bare] && [{*}$omemo AnyVerified $bare]} {
            return "a device of $bare is verified"
        }
        return ""
    }

    # Whether a device of the contact's online has not said its features yet.
    method DirectUnknown {bare} {
        if {[catch {$client presence resources -jid $bare} resources]} { return 0 }
        foreach res [dict keys $resources] {
            if {$res ne "" && [$client caps StillAsked [jid bare $bare]/$res]} { return 1 }
        }
        return 0
    }

    # <CapsResolved> -jid J: a direct start that waited for it.
    method OnCapsResolved {args} {
        set jid [dict getdef $args -jid ""]
        if {![jid valid $jid]} return
        foreach sid [$record sids] {
            if {![$record has $sid] || ![dict getdef [$record get $sid] direct_wait 0]
                    || ![jid matches-bare $jid [$record get $sid peer]]} continue
            $record untimer $sid direct
            $self DirectStart $sid
        }
    }

    # DIRECT_START_MS after the <propose/>: nothing answered. Asked again
    # which device: one that announces XEP-0353 may have come online since.
    method DirectStart {sid} {
        if {![$record has $sid]} return
        $record unset $sid direct_wait
        set call [$record get $sid]
        if {[dict get $call state] ne "proposed" || [dict get $call peer_ringing]} return
        # Their own call rings here: they know XEP-0353, announced or not.
        if {[llength [$self RingsFrom [dict get $call peer]]]} return
        set to [$self DirectResource [dict get $call peer] [dict get $call video_local] \
            [dict get $call direct_refused]]
        if {$to eq ""} return
        set why [$self DirectForbidden [dict get $call peer]]
        if {$why ne ""} {
            jlog inform "call $sid: no answer to the propose and no session started directly: $why, and it would go unsealed"
            return
        }
        if {[$self DirectUnknown [dict get $call peer]]} {
            if {![dict getdef $call direct_told 0]} {
                jlog inform "call $sid: no answer to the propose, and a device of [dict get $call peer] has not said its features yet: no session started directly before it does"
            }
            $record set $sid direct_told 1
            $record set $sid direct_wait 1
            $record timer $sid direct $DIRECT_RECHECK_MS [mymethod DirectStart $sid]
            return
        }
        jlog inform "call $sid: no answer to the propose, starting the session with $to directly"
        $record set $sid peer $to
        $record set $sid direct 1
        $client extdisco fetch -command [mymethod DirectMedia $sid [dict get $call direct_try]]
    }

    # The ICE servers of direct start $try are in: a start given up
    # meanwhile, or taken over by a proceed, has no use for them.
    method DirectMedia {sid try iceServers} {
        if {![$self DirectLive $sid $try]} return
        $self StartOutgoingMedia $sid $iceServers
    }

    method DirectLive {sid try} {
        expr {[$record has $sid] && [$record get $sid direct] == 1
              && [$record get $sid direct_try] == $try}
    }

    # A JMI message of our proposed call from any of the contact's devices:
    # a direct start has latched the peer to one, the <propose/> has not.
    method JmiPeerMatches {sid from} {
        if {[$self PeerMatches $sid $from]} { return 1 }
        expr {[$record has $sid] && [$record get $sid direct] == 1
              && [jid valid $from] && [jid matches-bare $from [$record get $sid peer]]}
    }

    # The direct start is given up, and the call is a proposed one again,
    # as it was: its peer connection closed, the session, if its initiate
    # went out, ended with $reason ("" where the device has none to end).
    # What is the call's and not the session's stays.
    # Whether the call still stands, as TeardownMedia says it.
    method DropDirect {sid reason} {
        if {![$record has $sid]} { return 0 }
        if {[$record get $sid direct] != 1} { return 1 }
        if {[$record get $sid jingle] && $reason ne ""} {
            $self SendTerminate $sid [$record get $sid peer] $reason
        }
        if {![$self TeardownMedia $sid]} { return 0 }
        $record untimer $sid lost
        $record untimer $sid restart
        $self CancelMediaWatch $sid
        $record again $sid
        return 1
    }

    # The answer to direct start $try's session-initiate.
    method OnDirectAck {sid try stanza} {
        if {![$self DirectLive $sid $try]} return
        set proceed [$record get $sid direct_proceed]
        set from [$record get $sid peer]
        if {[xsearch $stanza -get @type] ne "error"} {
            $record set $sid direct_acked 1
            if {$proceed ne ""} { $self DirectProceeds $sid $proceed $from }
            return
        }
        set cond [dict get [::tacky::xmpp::stanza_error $stanza] condition]
        jlog inform "call $sid: $from refused the session started directly ($cond)"
        $record set $sid direct_refused [linsert [$record get $sid direct_refused] end $from]
        # Our own word for no answer (iq.tcl) is no refusal either: the ring
        # is as good as over by then.
        if {$proceed eq "" && $cond ni {unexpected-request remote-server-timeout}
                && ![$self DirectOthers $sid]} {
            $self Finish $sid failed "session-initiate rejected: $cond" -event Failed -silent 1
            return
        }
        if {![$self DropDirect $sid ""]} return
        if {$proceed ne ""} {
            $self HandleJmiProceed $proceed $sid $from
        } elseif {$cond ni {unexpected-request remote-server-timeout}} {
            $self DirectStart $sid
        }
    }

    # Whether another device of the contact's than those that refused the
    # session may still take the call: one rang, or one online announces
    # XEP-0353 and so has the <propose/>, can be started directly as well, or
    # has not said its features yet (DirectStart then waits or starts).
    method DirectOthers {sid} {
        set call [$record get $sid]
        if {[dict get $call peer_ringing]} { return 1 }
        set bare [jid bare [dict get $call peer]]
        set refused [dict get $call direct_refused]
        if {[$self DirectUnknown $bare]
                || [$self DirectResource $bare [dict get $call video_local] $refused] ne ""} { return 1 }
        if {[catch {$client presence resources -jid $bare} resources]} { return 0 }
        dict for {res entry} $resources {
            if {$::tacky_jingle::NS_JMI in [dict getdef $entry client features {}]
                    && "$bare/$res" ni $refused} { return 1 }
        }
        return 0
    }

    # A <proceed/> during a direct start: 1 when the call goes on from it as
    # from any, the direct start given up; 0 when it is the direct session
    # that goes on, or waits for its ack, or when the call is over by then.
    method DirectProceeds {sid stanza from} {
        set call [$record get $sid]
        if {$from ne [dict get $call peer] || ![dict get $call jingle]} {
            return [$self DropDirect $sid cancel]
        }
        # Noted at once: its accept, or a fingerprint in a transport-info,
        # may come before the ack. Our nonce was not revealed in the
        # initiate, so the proceed's is not noted: no commitment on this call.
        $self NoteAnnouncedDevice $sid \
            [xsearch $stanza proceed -ns $::tacky_jingle::NS_JMI -get node]
        if {![dict get $call direct_acked]} {
            $record set $sid direct_proceed $stanza
            return 0
        }
        $self DirectTaken $sid
        return 0
    }

    # The direct session is the call now: what the setup watch times, and
    # over for every other device: those that rang, and those online, which
    # may ring without having said so.
    method DirectTaken {sid} {
        $record set $sid direct 2
        if {[$record get $sid state] eq "proposed"} { $record set $sid state proceeded }
        $self ArmSetupTimer $sid
        set peer [$record get $sid peer]
        set others [$record get $sid direct_rang]
        catch {
            foreach res [dict keys [$client presence resources -jid [jid bare $peer]]] {
                if {$res ne ""} { lappend others [jid bare $peer]/$res }
            }
        }
        foreach full [lsort -unique $others] {
            if {[jid norm $full] eq [jid norm $peer]} continue
            # That device's alone: a carbon of it, or the archive's copy,
            # would tell the one in the call that the call was retracted.
            set msg [$self BuildJmiMessage $full retract $sid 0 0 cancel]
            dict set msg children [list [xsearch $msg retract -get node] \
                [j private -ns urn:xmpp:carbons:2] [j no-copy -ns urn:xmpp:hints] \
                [j no-store -ns urn:xmpp:hints]]
            $self SendJmi $full $sid $msg
        }
    }

    # The device of a direct start ended the session before taking it. 1
    # when the call goes on all the same, proposed: the device could not take
    # it (a fault), but another may still ring for the <propose/>; or the
    # session is one given up already.
    method DirectRefused {sid jingle} {
        set call [$record get $sid]
        if {[dict get $call direct_try] && ![dict get $call jingle]
                && [dict get $call state] eq "proposed"} { return 1 }
        if {[dict get $call direct] != 1} { return 0 }
        foreach tag [xsearch $jingle reason * -gather tag] {
            if {$tag in $FAULTS} {
                jlog inform "call $sid: [dict get $call peer] cannot take the session started directly ($tag)"
                $self DropDirect $sid ""
                return 1
            }
        }
        return 0
    }

    # Caller side: extdisco callback. Builds the pc with whatever ICE
    # servers the server advertised (empty list = host candidates only),
    # adds the sendrecv audio track, attaches media, and kicks off
    # offer generation. A hangup arriving during the fetch can have
    # removed this sid from Calls — bail in that case.
    #
    # Run from the extdisco callback, after the proceed was taken: a media
    # setup that raises (the backend refusing the pc, a track, the offer)
    # fails the call at once (MediaSetupFailed) rather than reach bgerror
    # and leave the call to the setup timer, a minute on with no event.
    method StartOutgoingMedia {sid iceServers} {
        if {![$record has $sid]} return
        if {[set iceServers [$self RelayServers $sid $iceServers]] eq "-"} return
        if {[catch {$self SetUpOutgoingMedia $sid $iceServers} err]} {
            $self MediaSetupFailed $sid $err
        }
    }

    # ice_relay_only (extdisco.tcl): the call's pc is relay-only, over the
    # TURN services alone. None listed: the call fails relay-unavailable
    # (the peer told <failed-transport/>) rather than go direct, and "-"
    # is answered. Else the servers the pc takes: all of them, or the TURN
    # ones under the setting.
    method RelayServers {sid iceServers} {
        $record set $sid relay_only 0
        if {![$client extdisco relayOnly]} { return $iceServers }
        set turn [extdisco_turn_only $iceServers]
        if {[llength $turn] == 0} {
            jlog inform "call $sid: ice_relay_only, and the server lists no TURN service"
            $self FailCall $sid relay-unavailable failed-transport
            return -
        }
        $record set $sid relay_only 1
        return $turn
    }

    # A call whose media could not be set up: failed, the peer told.
    method MediaSetupFailed {sid err} {
        jlog warn "call $sid: media setup failed: $err"
        if {[$record has $sid]} {
            $self FailCall $sid "media setup failed: $err" general-error
        }
    }

    method SetUpOutgoingMedia {sid iceServers} {
        set pc [$self CreatePc $sid $iceServers]
        if {$pc eq ""} return
        $peerconnection media $sid addTrack $MID -kind audio -direction sendrecv
        if {![$record has $sid]} return
        $self AttachMedia $sid $MID
        if {![$record has $sid]} return
        if {[$record get $sid video_local]} {
            $peerconnection media $sid addTrack $VIDEO_MID -kind video -direction sendrecv
            if {![$record has $sid]} return
            $self AttachVideoSender $sid $VIDEO_MID
            if {![$record has $sid]} return
            $self AttachVideoReceiver $sid $VIDEO_MID
            if {![$record has $sid]} return
        }
        # No type: with no remote description set, this is the offer.
        $peerconnection media $sid setLocalDescription
    }

    method HandleJmiReject {stanza sid from} {
        if {![$record has $sid]} return
        set call [$record get $sid]
        set state [dict get $call state]
        set myJid [$client cget -jid]
        set myBare [jid bare $myJid]

        # Another of our devices turned the call away while we were
        # ringing: drop locally, a decline of ours made elsewhere
        # (declined, reason other_device; its proceed is other_device), or
        # it dropped theirs for the call our user placed there (tie-break).
        if {$state eq "ringing" && [jid bare $from] eq $myBare \
                && $from ne $myJid} {
            $self Finish $sid declined [expr {[xsearch $stanza reject tie-break -get node] eq ""
                ? "other_device" : "tie-break"}]
            return
        }
        # Caller side: callee declined our propose, or lost it to the
        # tie-break of proposes that crossed (their own rings instead).
        # Its <reason/> may say more: <busy/> a callee in another call
        # (outcome busy, since 1.3.0; declined before), <timeout/> a ring
        # that ran out there, which nobody declined.
        # The device that took the call, and no other, may give it back until
        # it has our session (Conversations' callee does so; ending.tcl GiveBack).
        set back [expr {$state in {proceeded new connecting} && [dict get $call initiator]
            && ![dict get $call accepted] && [dict get $call driver] eq "" && ![$legs is $sid]}]
        if {$back || ($state eq "proposed" && [dict get $call initiator])} {
            if {![$self [expr {$back ? "PeerMatches" : "JmiPeerMatches"}] $sid $from]} return
            if {!$back && ![$self DropDirect $sid cancel]} return
            set child [xsearch $stanza reject -ns $::tacky_jingle::NS_JMI -get node]
            if {[xsearch $child tie-break -get node] ne ""} {
                $self Finish $sid unanswered tie-break -silent $back
                return
            }
            switch -- [lindex [xsearch $child reason * -get tag] 0] {
                busy    { $self Finish $sid busy busy -silent $back }
                timeout {
                    # Taken there, and no session came in time: no ring that ran out.
                    if {$back} {
                        $self Finish $sid failed "the peer reported timeout" -event Failed -silent 1
                    } else { $self Finish $sid unanswered timeout }
                }
                default { $self Finish $sid declined "" -silent $back }
            }
        }
    }

    # <accept/> is the old namespace's word (urn:xmpp:jingle:jingle-message:0
    # and the schema XEP-0353 still carries) for a device telling its own
    # account it took the call: from a sibling while we ring, the call
    # went to another device. From anyone else it means nothing here; the
    # <proceed/> that follows it is what counts.
    method HandleJmiAccept {stanza sid from} {
        if {![$record has $sid]} return
        set myJid [$client cget -jid]
        if {[$record get $sid state] eq "ringing"
                && [jid matches-bare $from $myJid] && $from ne $myJid} {
            $self Finish $sid other_device
        }
    }

    # <finish/> (§3.5): the peer says the session is over. Normally its
    # session-terminate said so first and the call is gone; if we still
    # hold it -- the terminate lost, or never sent -- it ends here, failed
    # if its <reason/> names one of FAULTS (the peer's media path broke).
    # A finish from a sibling of ours is about a call that device had.
    method HandleJmiFinish {stanza sid from} {
        if {![$self PeerMatches $sid $from]} return
        set call [$record get $sid]
        if {[dict get $call state] in {proposed ringing}} return
        set child [xsearch $stanza finish -ns $::tacky_jingle::NS_JMI -get node]
        set reason [lindex [xsearch $child reason * -get tag] 0]
        if {$reason in $FAULTS} {
            $self Finish $sid failed "the peer reported $reason" -event Failed -silent 1
            return
        }
        set ifUnanswered [expr {[dict get $call initiator] ? "unanswered" : "missed"}]
        $self Finish $sid [$self Outcome $sid $ifUnanswered] finished -silent 1
    }
    typevariable OBSERVED_MAX 256
    # What the stale verdict forgives while no offset is known
    # (StaleLimitUs): the skew message.tcl forgives its windows.
    typevariable StaleSkewAllowanceUs [expr {5 * 60 * 1000000}]

    method HandleJmiRetract {stanza sid from} {
        if {![$self PeerMatches $sid $from]} return
        set call [$record get $sid]
        # Caller cancelled before we proceeded: we missed it. After we
        # proceeded and before its session-initiate came, the caller gave
        # up all the same (or another of our devices took it, and this one
        # proceeded late): the call ends now rather than when the setup
        # watch runs out.
        if {[dict get $call initiator]} return
        switch -- [dict get $call state] {
            ringing   {
                $self NoteMissed $sid $from [dict get $call video_remote] retracted
                $self Finish $sid missed
            }
            proceeded {
                if {[dict get $call jingle]} return
                if {[dict getdef $call sibling_proceeded 0]} {
                    $self Finish $sid other_device
                } else {
                    $self Finish $sid missed retracted
                }
            }
        }
    }

    # -- XEP-0482 invites to a direct Jingle session (since 1.3.0) --------
    #
    # <invite><jingle sid jid?/></invite> in a 1:1 chat (callinvites.tcl
    # ParseCallInvite stores it as a call_invite row with the sid and no
    # room) rings, live and undelayed, as a XEP-0353 propose does: a call
    # ringing with that sid, its peer the JID the session-initiate will come
    # from (the <jingle/>'s jid, else the invite's sender), told as
    # <Incoming>. The stranger rule, the proxy block and one call at a time
    # hold as for a propose, but nothing answers a ring that does not
    # happen (XEP-0482 has no busy). `accept` sends the chat XEP-0482's
    # <accept id><jingle sid jid?/></accept> and waits for the initiate as
    # after a proceed; `reject` sends <reject id/>; the inviter's
    # <retract/> (message/callanswers.tcl) stops the ring, missed,
    # and another device of ours answering it stops it, other_device
    # (OnInviteAnsweredElsewhere). The
    # answers go the way the invite came, sealed or in the clear
    # (groupcall SendToChat), and move its row to joined or declined.
    method OnInviteRing {chat ts} {
        if {[string match {*\?join} $chat] || [jid resource $chat] ne ""} return
        if {![$tier invite]} return
        set at [$client message messagestore inviteAt $chat $ts]
        if {$at eq ""} return
        set inv [dict get $at invite]
        set sid [dict getdef $inv sid ""]
        set peer [dict getdef $inv peer ""]
        if {$sid eq "" || $peer eq "" || [$record has $sid]} return
        set id [dict getdef $inv id ""]
        if {$id eq "" && [catch {$client message CallInviteRef $chat $ts} id]} { set id "" }
        if {$id eq ""} return
        # In the clear in a chat a driver seals, it is no peer's, as a
        # propose there is not (HandleJmiPropose).
        if {[dict getdef $inv clear 0] && [$self EncryptedPeer $chat]} {
            jlog inform "call invite $sid in the clear in the sealed chat $chat ignored"
            return
        }
        if {[$callers judge $chat [j message -type chat -from $peer]] ne ""} {
            jlog debug "call invite $sid from $chat not rung: calls from strangers are off"
            return
        }
        if {[$self Blocked] ne "" || [$record count] > 0} {
            jlog inform "call invite $sid from $chat not rung: [if {[$record count]} {string cat "a call is up"} else {$self Blocked}]"
            return
        }
        set video [expr {[dict getdef $inv video 0] ? 1 : 0}]
        $record new $sid $peer in ringing video_local $video
        $record set $sid video_remote $video
        $self LearnGateway $sid
        $record set $sid invite [dict create chat $chat ts $ts id $id \
            clear [dict getdef $inv clear 0] jingle_jid [dict getdef $inv jingle_jid ""]]
        $self ArmRingTimer $sid
        $client emit calls <Incoming> -sid $sid -from $chat -video $video
    }

    # The inviter took invite $id in $chat back: its ring, if it still rings
    # (or we accepted and no session came yet), is missed.
    method OnInviteRetracted {chat id} {
        dict for {sid call} [$record all] {
            if {![dict exists $call invite]} continue
            set inv [dict get $call invite]
            if {[dict get $inv chat] ne $chat || [dict get $inv id] ne $id} continue
            if {[dict get $call state] ni {ringing proceeded} || [dict get $call jingle]} continue
            $self NoteMissed $sid [dict get $call peer] [dict get $call video_remote] retracted
            $self Finish $sid missed retracted
            return
        }
    }

    # Another device of ours answered invite $id in $chat (its <accept/>
    # or <reject/>, a carbon or the archive's copy: message.tcl
    # ApplyCallVerdict): the ring here stops as a XEP-0353 sibling's
    # proceed stops it, other_device, nothing sent and no missed call, so
    # `accept` here can no longer send a second <accept/>.
    method OnInviteAnsweredElsewhere {chat id} {
        dict for {sid call} [$record all] {
            if {![dict exists $call invite]} continue
            set inv [dict get $call invite]
            if {[dict get $inv chat] ne $chat || [dict get $inv id] ne $id} continue
            if {[dict get $call state] ne "ringing"} continue
            $self Finish $sid other_device
            return
        }
    }

    # Our XEP-0482 answer ($tag accept or reject) to the invite call $sid
    # rang for, to its chat, and its row moved.
    method AnswerInvite {sid tag} {
        set call [$record get $sid]
        set inv [dict get $call invite]
        set jjid [dict get $inv jingle_jid]
        set node [j $tag -ns urn:xmpp:call-invites:0 -id [dict get $inv id] {
            if {$tag eq "accept"} {
                if {$jjid ne ""} {
                    j jingle -ns urn:xmpp:call-invites:0 -sid $sid -jid $jjid
                } else {
                    j jingle -ns urn:xmpp:call-invites:0 -sid $sid
                }
            }
        }]
        set chat [dict get $inv chat]
        if {![$self SendAsGroupCall $chat $node [dict get $inv clear]]} {
            $client write [j message -to $chat -type chat -id [string range [$self NewSid] 3 end] {
                j #as-is $node
                j store -ns urn:xmpp:hints
            }]
        }
        catch {$client message SetCallInviteState $chat [dict get $inv ts] \
            [expr {$tag eq "accept" ? "joined" : "declined"}]}
    }

    # One JMI message. $reason is a XEP-0166 condition for the <reason/>
    # a retract (cancel), reject (busy, decline, expired) or finish
    # (success, connectivity-error) carries; $tieBreak adds <tie-break/>
    # to a reject (§3.6). Every one carries the <store/> hint (§5), so the
    # archive and offline storage keep what each device needs to see.
    method BuildJmiMessage {to action sid wantDescription {wantVideo 0} {reason ""} {tieBreak 0}} {
        set ns $::tacky_jingle::NS_JMI
        # The two messages that open a call announce our OMEMO device, so
        # the other side knows whom to seal its fingerprint for.
        set device ""
        if {$action in {propose proceed}} { set device [$self OwnOmemoDevice $to] }
        set sasEls [$self SasJmiElements $action $sid]
        if {$reason eq "" && $action eq "retract"} { set reason cancel }
        return [j message -to $to -type chat {
            j $action -ns $ns -id $sid {
                if {$wantDescription} {
                    j description \
                        -ns $::tacky_jingle::NS_RTP \
                        -media audio
                    if {$wantVideo} {
                        j description \
                            -ns $::tacky_jingle::NS_RTP \
                            -media video
                    }
                }
                if {$device ne ""} {
                    j device -ns $::tacky_jingle::NS_OMEMO_DTLS -id $device
                }
                foreach el $sasEls { j #as-is $el }
                if {$reason ne ""} {
                    j reason -ns $::tacky_jingle::NS_JINGLE { j $reason }
                }
                if {$tieBreak} {
                    j tie-break
                }
            }
            j store -ns urn:xmpp:hints
        }]
    }

    # Does an inbound JMI <propose> advertise a video <description>?
    method ProposeHasVideo {child} {
        foreach d [xsearch $child description \
                       -ns $::tacky_jingle::NS_RTP -gather node] {
            if {[xsearch $d -get @media] eq "video"} { return 1 }
        }
        return 0
    }

    # =========================================================================
    # Incoming Jingle IQ dispatch
    # =========================================================================

    method OnJingleIq {stanza} {
        set jingle [xsearch $stanza jingle -ns $::tacky_jingle::NS_JINGLE -get node]
        if {$jingle eq ""} {
            $self IqError $stanza bad-request
            return
        }
        set action [xsearch $jingle -get @action]
        set sid [xsearch $jingle -get @sid]
        set from [xsearch $stanza -get @from]
        # XEP-0298: a mixer's conference information, its <jingle sid/>
        # naming the session and no action.
        if {$action eq "" && [xsearch $stanza conference-info -ns $::coin::NS_INFO] ne ""} {
            $self OnConferenceIq $stanza
            return
        }

        # A file transfer (XEP-0234: a file-transfer description in the
        # session-initiate, or a sid jinglefile.tcl holds) is that module's,
        # never a call (signalling claim). The call tier has no jinglefile,
        # and an initiate of one is an unknown session like any other it
        # never agreed to.
        if {![$record has $sid]
                && [$signalling handedOver $stanza $jingle $action $sid $from]} return

        # A held group-call initiate's sender says more about that sid: it
        # waits with the initiate (ResumeHeld), so no candidate is lost.
        if {[$self HeldTakes $stanza $sid $from $action]} return
        if {[$self OtherWay $sid $stanza]} {
            jlog inform "call $sid: a $action from $from that is not of the call's signalling refused"
            $self IqError $stanza unknown-session
            return
        }
        if {$action eq "session-initiate"} {
            $self HandleSessionInitiate $stanza $jingle $sid $from
            $self NotePeerCategory $sid $jingle $from
            $self OnFocus $sid $from $jingle
            return
        }
        if {$action ni $JINGLE_ACTIONS} {
            $self IqError $stanza bad-request
            return
        }
        # Every other action is about a session: an unknown sid and a
        # sender that is not the session's peer get the same answer
        # (XEP-0166 §7.2.x, unknown-session), so a guessed sid is never
        # confirmed and nothing is acked before its sender is checked.
        if {![$self PeerMatches $sid $from]} {
            $self IqError $stanza unknown-session
            return
        }
        switch -- $action {
            session-accept    {
                $self HandleSessionAccept $stanza $jingle $sid $from
                $self NotePeerCategory $sid $jingle $from
                $self OnFocus $sid $from $jingle
            }
            session-terminate { $self HandleSessionTerminate $stanza $jingle $sid $from }
            transport-info    { $self HandleTransportInfo   $stanza $jingle $sid $from }
            default           { $self HandleMidSession $stanza $jingle $action $sid $from }
        }
    }

    # The actions of a session under way that a call does not drive
    # itself. Each needs the session to exist on the wire (our
    # session-initiate sent, or the peer's taken); before that it is out of
    # order.
    method HandleMidSession {stanza jingle action sid from} {
        if {![$record get $sid jingle]} {
            $self IqError $stanza out-of-order
            return
        }
        # The fingerprint of a content added is not taken (the session has
        # one: renegotiation.tcl), but a device not in the call adds none.
        if {$action in {content-add content-accept}} {
            set why [$self WrongSealer $sid [jingle_sealers $jingle]]
            if {$why ne ""} {
                $self AckIq $stanza
                $self FailCall $sid $why security-error ""
                return
            }
        }
        switch -- $action {
            session-info {
                # XEP-0298: a session-info turning the call into a
                # conference or back, its one payload the focus element.
                set kids [dict get $jingle children]
                if {[llength $kids] == 1 && [coin::parse_focus $jingle] ne ""} {
                    $self AckIq $stanza
                    $self OnFocus $sid $from $jingle
                } else {
                    $self HandleSessionInfo $stanza $jingle $sid
                }
            }
            content-add {
                # XEP-0166 §7.2.1: acknowledge, then accept or reject
                # ("Renegotiation" below).
                $self HandlePeerContentAdd $stanza $jingle $sid $from
            }
            content-modify {
                $self HandleContentModify $stanza $jingle $sid
            }
            content-remove {
                $self HandleContentRemove $stanza $jingle $sid
            }
            transport-replace {
                # §7.2.14: acknowledge, then accept or reject. ice-udp is
                # the one transport a call runs on.
                $self AckIq $stanza
                $self SendContentAction $sid transport-reject \
                    [$self ContentRefs $jingle 1] failed-transport
            }
            description-info {
                $self HandleDescriptionInfo $stanza $jingle $sid $from
            }
            security-info {
                # Nothing a call does is carried in either, so the payload
                # is not understood (§7.2.5, §7.2.13).
                $self IqError $stanza unsupported-info
            }
            content-accept {
                $self HandleContentAccept $stanza $jingle $sid $from
            }
            content-reject {
                $self HandleContentReject $stanza $jingle $sid
            }
            transport-accept - transport-reject {
                # Answers to a transport-replace, which a call never sends.
                $self IqError $stanza out-of-order
            }
        }
    }

    # content-modify (§7.2.4) changes who sends on a content. A direction
    # inside the one negotiated is taken -- we stop sending where we are no
    # longer a sender -- and one that would need media nobody negotiated
    # (a peer connection cannot grow a direction without an offer) is
    # answered with a contrary content-modify restoring the current one,
    # which the XEP allows. A content we do not have is bad-request.
    method HandleContentModify {stanza jingle sid} {
        set changes {}
        foreach {- c} [jingle_contents $jingle] {
            set name [$self KnownContent $sid $c]
            set senders [xsearch $c -get @senders]
            if {$name eq "" || $senders ni {both initiator responder none}} {
                $self IqError $stanza bad-request
                return
            }
            lappend changes $name $senders
        }
        $self AckIq $stanza
        set refused {}
        foreach {name senders} $changes {
            set content [$record get $sid contents $name]
            if {[calls_senders_within $senders [dict get $content negotiated]]} {
                $record set $sid contents $name senders $senders
            } else {
                lappend refused [list [dict get $content creator] $name ""] \
                    [dict get $content senders]
            }
        }
        foreach {ref senders} $refused {
            $self SendContentAction $sid content-modify [list $ref] "" $senders
        }
        $self ApplyLocalMedia $sid
    }

    # The name of the session's content a <content/> element refers to
    # (name, and creator when given), or "".
    method KnownContent {sid c} {
        set name [xsearch $c -get @name]
        if {![$record has $sid contents $name]} { return "" }
        set creator [xsearch $c -get @creator]
        if {$creator ne "" && $creator ne [$record get $sid contents $name creator]} {
            return ""
        }
        return $name
    }

    # Record the contents of a session description (an initiate either
    # way, or the accept that may narrow its directions): name -> creator,
    # media, senders, the senders negotiated, and whether it was removed.
    method NoteContents {sid jingle} {
        foreach {name c} [jingle_contents $jingle] {
            if {$name eq ""} continue
            set senders [xsearch $c -get @senders]
            if {$senders ni {both initiator responder none}} { set senders both }
            set media [xsearch $c description -ns $::tacky_jingle::NS_RTP -get @media]
            if {[$record has $sid contents $name]} {
                # The accept: its directions are the ones negotiated, so
                # far as they stay inside the offer's.
                set offered [$record get $sid contents $name negotiated]
                if {![calls_senders_within $senders $offered]} { set senders $offered }
                $record set $sid contents $name senders $senders
                $record set $sid contents $name negotiated $senders
                continue
            }
            set creator [xsearch $c -get @creator]
            if {$creator ni {initiator responder}} { set creator initiator }
            $record set $sid contents $name [dict create creator $creator \
                media $media senders $senders negotiated $senders removed 0 screen ""]
        }
    }

    # {creator name ?transport?} of each <content/> in a jingle node, for
    # an answer that names them back. With $withTransport the content's
    # transport element rides along, as a transport-reject quotes it.
    method ContentRefs {jingle {withTransport 0}} {
        set out {}
        foreach {name c} [jingle_contents $jingle] {
            set creator [xsearch $c -get @creator]
            if {$name eq ""} continue
            if {$creator ni {initiator responder}} { set creator initiator }
            set t ""
            if {$withTransport} { set t [xsearch $c transport -get node] }
            lappend out [list $creator $name $t]
        }
        return $out
    }

    # A content-level action of ours (content-reject, transport-reject,
    # content-modify) naming $refs, with an optional <reason/>.
    method SendContentAction {sid action refs {reason ""} {senders ""}} {
        set jingle [j jingle -ns $::tacky_jingle::NS_JINGLE {
            foreach ref $refs {
                lassign $ref creator name transport
                set sOpts {}
                if {$senders ne ""} { set sOpts [list -senders $senders] }
                j content -creator $creator -name $name {*}$sOpts {
                    if {$transport ne ""} { j #as-is $transport }
                }
            }
            if {$reason ne ""} {
                j reason { j $reason }
            }
        }]
        set jingle [jingle_action $jingle $action $sid]
        $self SendJingle $sid $jingle
    }

    method HandleSessionInitiate {stanza jingle sid from} {
        # JMI is mandatory: a session-initiate must be preceded by our
        # own <proceed>. Otherwise the user never agreed to ring and
        # we reject the IQ — the call never existed locally.
        # The refusal is service-unavailable (XEP-0166 §6.3.2's immediate
        # error for a session we will not take, as jinglefile answers), not
        # unknown-session, which says the sid was a session once (§8): a
        # plain-Jingle caller (Psi, Pidgin, older Gajim, a gateway) would read
        # "session does not exist" for a fresh sid.
        # A group call's leg (<muji room/>) groupcall refuses stays
        # unknown-session, as its peers expect (the file header). A sender
        # that isn't our peer gets the same answer as a sid we never saw,
        # so a guessed sid can't be confirmed.
        if {![$self PeerMatches $sid $from]} {
            # Crossing initiates (XEP-0166 §7.2.16, no session yet): an
            # initiate of ours in flight to the same resource and this one
            # with the higher sid, i;octet, loses to ours. The lower one
            # would win by the XEP, but a session nobody here agreed to
            # ring is still not one (JMI above), so it is refused like any
            # other -- unless it is a group call's leg, which groupcall
            # admits, refuses or holds (OpenGroupLeg).
            if {[$self CrossesOurInitiate $sid $from]} {
                $self IqError $stanza tie-break
                return
            }
            switch -- [$self OpenGroupLeg $stanza $jingle $sid $from] {
                held   { return }
                opened {}
                default {
                    set muji [llength [xsearch $jingle muji -ns $::tacky_jingle::NS_MUJI]]
                    $self IqError $stanza [expr {$muji ? "unknown-session" : "service-unavailable"}]
                    return
                }
            }
        }
        set call [$record get $sid]
        # Our own call's sid coming back as an initiate: in a session the
        # initiator's action overrules the responder's (§7.2.16).
        if {[dict get $call initiator]} {
            $self IqError $stanza [expr {[dict get $call state] eq "proposed"
                ? "out-of-order" : "tie-break"}]
            return
        }
        if {[dict get $call state] ne "proceeded"} {
            $self IqError $stanza out-of-order
            return
        }
        # The initiator attribute names who opened the session (§7.1);
        # a call is opened by the peer that proceeded to it, so any other
        # value is a third party we do not take.
        set named [xsearch $jingle -get @initiator]
        if {$named ne "" && (![jid valid $named] || [jid norm $named] ne [jid norm $from])} {
            jlog warn "session-initiate from $from (sid=$sid) names initiator $named"
            $self IqError $stanza bad-request
            $self Finish $sid failed "session-initiate names another initiator" -event Failed -silent 1
            return
        }
        # A sealed fingerprint is opened first, then held against what the
        # caller committed to (CheckSasBinding); either failing ends the
        # call here, with the peer told why, before any media exists.
        set opened [$self OpenFingerprints $sid $jingle $from]
        if {[lindex $opened 0] eq "failed"} {
            $record set $sid peer $from
            $record set $sid jingle 1
            $self AckIq $stanza
            $self FailCall $sid [lindex $opened 1] security-error "" \
                [expr {[lindex $opened 2] ne "heal"}]
            return
        }
        set jingle [lindex $opened 1]
        # An offer with no codec we can decode in one of its descriptions
        # is a well-formed session we cannot take: it is acknowledged and
        # terminated with failed-application (XEP-0167 §5), not refused
        # as a malformed stanza.
        set filtered [$self FilterCodecs $jingle]
        set none [calls_codecless $jingle $filtered]
        if {$none ne ""} {
            $record set $sid peer $from
            $record set $sid jingle 1
            $self AckIq $stanza
            $self FailCall $sid "no $none codec in common" failed-application
            return
        }
        # A call carries media, never a data channel: SCTP is not
        # negotiated on its pc (calls_without_datachannels).
        set filtered [calls_without_datachannels $filtered]
        # Strip payload-types the backend cannot decode before to_sdp, so
        # the answer only offers what we can actually play back. A
        # description or transport that will not convert is the peer's
        # doing: the IQ is refused (XEP-0166 §7.2.2, bad-request), which is
        # the session never having existed on its side, and the call fails
        # here instead of staying proceeded with nothing to apply.
        # The offer is the initiator's: -initiator 1 reads its senders
        # from the initiator's side (jinglesdp's flag is the author's).
        if {[catch {::jinglesdp::to_sdp $filtered -initiator 1} sdp]} {
            jlog warn "session-initiate from $from (sid=$sid) is malformed: $sdp"
            $self IqError $stanza bad-request
            $self Finish $sid failed "malformed session-initiate: $sdp" -event Failed -silent 1
            return
        }
        # A Matrix peer's offer is applied as it came, the Jingle view
        # having passed the checks above (the seam, "The signalling seam").
        if {[dict exists $stanza remote_sdp]} { set sdp [dict get $stanza remote_sdp] }
        jlog debug "SDP offer from $from (sid=$sid)\n$sdp"
        $record set $sid peer $from
        $record set $sid state new
        $record set $sid jingle 1
        $record set $sid remote_jingle $filtered
        $self NoteContents $sid $filtered
        $self NoteRemoteIce $sid $filtered
        $self AckIq $stanza
        # Fetch ICE servers (XEP-0215) before standing up the pc.
        # StartIncomingMedia drives the rest in the extdisco callback.
        $client extdisco fetch \
            -command [mymethod StartIncomingMedia $sid $sdp]
    }

    # Callee side: extdisco callback. Stands up the pc, applies the
    # remote offer, and drains any transport-info that arrived while
    # the fetch was outstanding. A hangup during the fetch can have
    # removed this sid — bail then.
    # A media setup that raises fails the call at once, as the caller's
    # does (StartOutgoingMedia): the initiate is acked already.
    method StartIncomingMedia {sid sdp iceServers} {
        if {![$record has $sid]} return
        if {[set iceServers [$self RelayServers $sid $iceServers]] eq "-"} return
        if {[catch {$self SetUpIncomingMedia $sid $sdp $iceServers} err]} {
            $self MediaSetupFailed $sid $err
        }
    }

    method SetUpIncomingMedia {sid sdp iceServers} {
        # A fingerprint the offer lacked and a transport-info brought
        # while the fetch ran (XEP-0320 allows either) goes into the offer
        # before it is applied.
        if {[$record get $sid pending_fingerprints] ne ""} {
            set merged [calls_merge_fingerprints [$record get $sid remote_jingle] \
                [$record get $sid pending_fingerprints]]
            if {![catch {::jinglesdp::to_sdp $merged -initiator 1} again]} {
                set sdp $again
                $record set $sid remote_jingle $merged
            }
        }
        set pc [$self CreatePc $sid $iceServers]
        if {$pc eq ""} return
        # Apply the offer; `track` events fire async to drive AttachMedia.
        # A backend that rejects it reports an error, and OnMediaError has
        # already emitted <Failed>, terminated and cleaned up by the time
        # this returns — hence the re-check below.
        if {[$peerconnection remote $sid offer $sdp] eq "gone"} return
        # An `autoAnswer` backend has applied its own answer as part of
        # setRemoteDescription(offer) and calling setLocalDescription now
        # would run in signaling state Stable, where an unspecified type
        # means Offer — generating a fresh offer that silently overwrites
        # that answer. libdatachannel does this
        # (config.disableAutoNegotiation is false by default); libwebrtc
        # does not, and needs the explicit answer.
        if {![$peerconnection can autoAnswer]} {
            $peerconnection media $sid setLocalDescription -type answer
            if {![$record has $sid]} return
        }
        $self DrainRemoteCandidates $sid
    }

    method HandleSessionAccept {stanza jingle sid from} {
        set call [$record get $sid]
        set pc [dict get $call pc]
        # Only the initiator is accepted (§7.2.10), and only once. An
        # accept before we've stood up the pc (still fetching ICE servers,
        # or never offered at all) has nothing to apply to either.
        if {![dict get $call initiator] || $pc eq -1 || [dict get $call accepted]} {
            $self IqError $stanza out-of-order
            return
        }
        # The responder attribute names who answered (§7.1): the
        # resource we sent the initiate to, or nobody. Movim (0.35) names
        # the initiator there, us: no third party, so taken as unnamed
        # (tests/interop/movim, 2026-11-29); anyone else fails the call.
        set named [xsearch $jingle -get @responder]
        if {$named ne "" && [jid valid $named]
                && [jid norm $named] eq [jid norm [$client cget -jid]]} {
            jlog debug "session-accept from $from (sid=$sid) names us its responder; taken as unnamed"
            set named ""
        }
        if {$named ne "" && (![jid valid $named] || [jid norm $named] ne [jid norm $from])} {
            jlog warn "session-accept from $from (sid=$sid) names responder $named"
            $self IqError $stanza bad-request
            $self FailCall $sid "session-accept names another responder" failed-application
            return
        }
        set opened [$self OpenFingerprints $sid $jingle $from]
        if {[lindex $opened 0] eq "failed"} {
            $self AckIq $stanza
            $self FailCall $sid [lindex $opened 1] security-error "" \
                [expr {[lindex $opened 2] ne "heal"}]
            return
        }
        set jingle [lindex $opened 1]
        if {[$record get $sid pending_fingerprints] ne ""} {
            set jingle [calls_merge_fingerprints $jingle [$record get $sid pending_fingerprints]]
        }
        # No data channel on a call's pc, in the answer either.
        set jingle [calls_without_datachannels $jingle]
        # An accept that will not convert is refused as bad-request, and
        # since the session exists on both sides by now it is terminated
        # too, with the reason that names the fault (XEP-0166 §7.4).
        # The answer is the responder's, so -initiator 0.
        if {[catch {::jinglesdp::to_sdp $jingle -initiator 0} sdp]} {
            jlog warn "session-accept from $from (sid=$sid) is malformed: $sdp"
            $self IqError $stanza bad-request
            $self FailCall $sid "malformed session-accept: $sdp" failed-application
            return
        }
        # The contents it takes of those we offered. A Matrix answer's lines
        # are the peer's SDP's own (the seam), a rejected one among them.
        lassign [$self AcceptedContents $sid $jingle] why left
        if {[dict exists $stanza remote_sdp]} {
            set sdp [dict get $stanza remote_sdp]
        } elseif {$why ne ""} {
            $self AckIq $stanza
            $self FailCall $sid "session-accept rejected: $why" failed-application
            return
        } elseif {[$record get $sid local_sdp] ne ""} {
            # The answer keeps every m-line of the offer, in the offer's
            # order whatever the accept's, those of the contents left out
            # rejected (RFC 3264 6), as a content-accept of some of ours has
            # it (HandleContentAccept).
            set jingle [calls_jingle_without $jingle $left]
            set sdp [calls_sdp_align $sdp [$record get $sid local_sdp] $left]
        }
        # applying_accept tells OnMediaError that a refusal reported
        # while the call is on the stack is this handler's to act on; it
        # goes on every path, a backend that throws (gone under us)
        # included, or a later refusal would be ignored for good.
        $record set $sid applying_accept 1
        set raised [catch {$peerconnection remote $sid answer $sdp} applied]
        if {![$record has $sid]} return
        $record unset $sid applying_accept
        set err [if {$raised} { $peerconnection TakeSdpError $sid } else { lindex $applied 1 }]
        if {$raised && $err eq ""} { set err $applied }
        # The accept will not apply: the call cannot connect, so the
        # session ends with the backend's words as the reason the host
        # shows. The stanza itself was well formed, so it
        # is acked and the session-terminate alone says no, as on a
        # refusal the backend reports later (OnMediaError): the peer
        # hears one refusal, not an IQ error and a terminate.
        if {$err ne ""} {
            $self AckIq $stanza
            $self FailCall $sid "session-accept rejected: $err" failed-application $err
            return
        }
        $record set $sid accepted 1
        if {[$record get $sid direct] == 1} { $self DirectTaken $sid }
        $record set $sid remote_jingle $jingle
        $self NoteContents $sid $jingle
        $self NoteRemoteIce $sid $jingle
        if {$why eq ""} { foreach name $left { $record unset $sid contents $name } }
        $record set $sid video_remote [lindex [$self VideoSenders $sid] 1]
        $self AckIq $stanza
        $self DrainRemoteCandidates $sid
        $self ReleaseRtcpCandidates $sid $sdp
        if {$why eq "" && [llength $left]} { $self VideoLeftOut $sid }
        $self TellStanding $sid
        $self TellDue $sid
        $self RenegSettled $sid
    }

    # A call that went to another device after a direct start was given up:
    # the hold and the mutes set meanwhile were told to the first one, so the
    # one that took the call is told what stands.
    method TellStanding {sid} {
        if {![$record has $sid] || ![$record get $sid direct_try]} return
        if {[$record get $sid held]} {
            $self SendSessionInfo $sid [list [j hold -ns $::tacky_jingle::NS_RTP_INFO]]
        }
        $self TellDue $sid 1
        foreach media {audio video} {
            if {[$record has $sid] && [$record get $sid ${media}_muted]} { $self TellMute $sid $media }
        }
    }

    # {why left} of the peer's session-accept $jingle: `left` the contents
    # of our offer it does not take (XEP-0166 7.2.8 asks for one or more,
    # not for all): not named, or named without an RTP description or an
    # ice-udp transport, which makes no line of the answer (jinglesdp); and `why` it cannot be taken, "" when it can: a content
    # we did not offer, one named twice, or no audio, without which there is
    # no call.
    method AcceptedContents {sid jingle} {
        set offered [$record get $sid contents]
        # Before our offer is out there is nothing to hold it against; the
        # backend has the say then, as it had.
        if {![dict size $offered]} { return [list "" {}] }
        set names {}
        set taken {}
        set audio 0
        foreach {name c} [jingle_contents $jingle] {
            if {![dict exists $offered $name]} { return [list "content '$name' was not offered" {}] }
            if {$name in $names} { return [list "content '$name' is named twice" {}] }
            lappend names $name
            if {[xsearch $c description -ns $::tacky_jingle::NS_RTP -get node] eq ""
                    || [xsearch $c transport -ns $::tacky_jingle::NS_ICE_UDP -get node] eq ""} continue
            lappend taken $name
            if {[dict get $offered $name media] eq "audio"} { set audio 1 }
        }
        if {!$audio} { return [list "it takes no audio" {}] }
        list "" [calls_lsubtract [dict keys $offered] $taken]
    }

    # Our video call's accept left the video out: a voice call, and the host
    # is told so (<Renegotiated>), its flags and a native backend's as after
    # a content-reject. A backend that renegotiates let the rejected line's
    # camera go; another keeps the sender until the pc closes, so it is
    # turned off, which lets the camera go.
    method VideoLeftOut {sid} {
        if {[$peerconnection can ownsPc] && [$record get $sid vsend]
                && ![$peerconnection can renegotiate]} {
            $peerconnection media $sid setVideoEnabled -on 0
            if {![$record has $sid]} return
        }
        $self Renegotiated $sid
    }

    # Whether the caller's page made $sdp by itself (a camera, a screen) and
    # not for the <MediaRestartIce> under way: it has the credentials we had,
    # or it comes after the restart's own.
    method CrossesRestart {sid sdp} {
        if {![$peerconnection can pageReports]} { return 0 }
        if {[$record get $sid restarting] == 3} { return 1 }
        set had [$record get $sid local_ice]
        dict for {name cred} [calls_ice_credentials [::jinglesdp::from_sdp $sdp -creator initiator -initiator 1]] {
            if {[dict exists $had $name] && [dict get $had $name] eq $cred} { return 1 }
        }
        return 0
    }

    # The peer restarted ICE on the contents in $restart (name ->
    # transport with the new credentials and candidates). The callee
    # applies the initiator's description with them as the offer it is,
    # and answers it. The caller holds the responder's answer, which a pc
    # takes only against an offer of its own: it sets a new offer first,
    # and the description is applied as the answer to that once it is set
    # (OnLocalDescription, ApplyRestartAnswer), never as an offer, which
    # would make the caller answer its own callee.
    method FollowIceRestart {sid restart} {
        set call [$record get $sid]
        set pc [dict get $call pc]
        if {$pc eq -1 || [dict get $call remote_jingle] eq ""
                || ![$peerconnection can iceRestart]} {
            jlog inform "call $sid: the peer restarted ICE, which this backend cannot follow"
            $client emit calls <Warning> -sid $sid \
                -reason "the peer restarted ICE; this media backend cannot follow"
            return
        }
        set page [$peerconnection can pageReports]
        # The callee's page still answers the restart before: that answer goes
        # out first, or this one's would find none asked for.
        set answering [expr {$page && ![dict get $call initiator] && [dict get $call restarting] == 1}]
        # The pc has another offer on it: after that one (RenegNext). Ours
        # that lost to the peer's action goes back now.
        # So does one the peer holds for the path.
        if {$answering || (([$self TwoVideoPeer $sid] || $page)
                && [$self RenegBusy $sid] && ![$self YieldLost $sid]
                && ![$self YieldToRestart $sid])} {
            if {![$record has $sid]} return
            $record set $sid restart_held \
                [calls_join_restarts [dict get $call restart_held] $restart]
            return
        }
        # The answer to our restart after its wait was over: the pc still has
        # that offer.
        set late [expr {[dict get $call restarting] == 0 && [dict get $call restart_late]}]
        # Credentials the caller's page did not ask for. The callee may have
        # restarted by itself: answered once in RENEW_PERIOD_MS, under new
        # credentials of ours, as Firefox takes no other answer. A callee that
        # follows restarts and starts none (ours) answers those in turn, and
        # any more are that: passed over, for a restart of ours, whose answer
        # is known for one. What is passed over is noted, for its candidates
        # name it again and are neither a restart nor that answer.
        set stray [expr {$page && !$late && [dict get $call initiator] && [dict get $call restarting] == 0}]
        set again [expr {$stray && [dict get $call followed_at] ne ""
            && [tacky::clock milliseconds] - [dict get $call followed_at] < $RENEW_PERIOD_MS}]
        # The answer to a restart of ours costs no new credentials.
        set asked [expr {$late || [dict get $call restarting] == 3}]
        if {$again || !$asked && ![$self MayRenew $sid]} {
            $self NoteRemoteIce $sid [calls_replace_transports [dict get $call remote_jingle] $restart]
            if {$again} {
                # None may be left to make: the call goes on for the wait.
                $record untimer $sid restart
                if {![$self RestartIce $sid -now 1] && [$record has $sid] && ![$record get $sid media_up]} {
                    $self ArmRestartWait $sid
                }
            }
            return
        }
        if {$stray} { $record set $sid followed_at [tacky::clock milliseconds] }
        set call [$record get $sid]
        set remote [calls_replace_transports [dict get $call remote_jingle] $restart]
        # The description keeps its author: the initiator's offer on the
        # callee's side, the responder's answer on the caller's.
        set author [expr {[dict get $call initiator] ? 0 : 1}]
        if {[catch {::jinglesdp::to_sdp $remote -initiator $author} sdp]} {
            $client emit calls <Warning> -sid $sid -reason "ICE restart not applied: $sdp"
            return
        }
        $record set $sid remote_jingle $remote
        $self NoteRemoteIce $sid $remote
        $record set $sid followed 1
        $self ArmRestartWait $sid
        # The peer's answer to our own restart: our offer is set already.
        if {$asked} {
            $record set $sid restart_answer $sdp
            $self ApplyRestartAnswer $sid
            return
        }
        $record set $sid restarting 1
        if {[dict get $call initiator]} {
            $record set $sid restart_answer $sdp
            # Both at once: the offer asked for already serves the peer's too.
            if {[dict get $call restarting] == 2} return
            $peerconnection media $sid setLocalDescription -type offer
            return
        }
        # The offer keeps every line of the last description, as above.
        if {[dict get $call local_sdp] ne ""} {
            set sdp [calls_sdp_align $sdp [dict get $call local_sdp] {} [$self NextSdpVersion $sid]]
        }
        switch -- [lindex [$peerconnection remote $sid offer $sdp] 0] {
            gone  return
            error {
                $record set $sid restarting 0
                $self RenegSettled $sid
                return
            }
        }
        if {![$peerconnection can autoAnswer]} {
            $peerconnection media $sid setLocalDescription -type answer
        }
    }

    # The caller's restart, its new offer set: the peer's description with
    # the new credentials goes on as the answer, and our credentials go
    # back to the peer.
    method ApplyRestartAnswer {sid} {
        set sdp [$record get $sid restart_answer]
        $record set $sid restart_answer ""
        $record set $sid restarting 0
        $record set $sid restart_late 0
        $self RenegSettled $sid
        if {$sdp eq ""} return
        # Our offer keeps the line of a video that was left out, rejected or
        # removed, which the session's description no longer has.
        set sdp [calls_sdp_answer $sdp [$record get $sid local_sdp] {} [$self NextSdpVersion $sid]]
        $self KeepShare $sid
        if {![$record has $sid]} return
        if {[$peerconnection remote $sid answer $sdp] ne "ok"} return
        $self SendIceCredentials $sid
    }

    # Our current credentials, one transport-info with a content per
    # content we hold credentials for and no candidate: the answer to the
    # peer's ICE restart. Our new candidates trickle after it.
    method SendIceCredentials {sid {cb ""}} {
        set call [$record get $sid]
        set jingle [j jingle -ns $::tacky_jingle::NS_JINGLE {
            dict for {name cred} [dict get $call local_ice] {
                # A line of ours the peer was not told of yet (KeepShare).
                if {[dict size [dict get $call contents]] && ![dict exists $call contents $name]} continue
                lassign $cred ufrag pwd
                set creator initiator
                if {[dict exists $call contents $name creator]} {
                    set creator [dict get $call contents $name creator]
                }
                j content -creator $creator -name $name {
                    j transport -ns $::tacky_jingle::NS_ICE_UDP \
                        -ufrag $ufrag -pwd $pwd
                }
            }
        }]
        set jingle [jingle_action $jingle transport-info $sid]
        $self SendJingle $sid $jingle $cb
    }

    method NoteRemoteIce {sid jingle} {
        $record set $sid remote_ice [calls_ice_credentials $jingle]
    }

    method HandleSessionTerminate {stanza jingle sid from} {
        # The sender was checked before anything was acked (OnJingleIq).
        $self AckIq $stanza
        if {[$self DirectRefused $sid $jingle]} return
        # The peer's <reason/> child names why (XEP-0166 §7.4): one of
        # FAULTS fails the call; otherwise a peer that ends a call it never
        # let connect declined it if we called, and took its call back if
        # we were the one ringing.
        set reason [lindex [lsearch -all -inline -not -exact \
            [xsearch $jingle reason * -gather tag] text] 0]
        if {$reason in $FAULTS} {
            if {$reason eq "security-error" && [$legs is $sid]} { $self NoteSealFailure $sid }
            set why "the peer reported $reason"
            set text [xsearch $jingle reason text -get body]
            if {$text ne ""} { append why ": $text" }
            $self Finish $sid failed $why -event Failed -silent 1
            return
        }
        set ifUnanswered [expr {[$record get $sid initiator] ? "declined" : "missed"}]
        if {$reason in {decline busy}} { set ifUnanswered declined }
        # A callee in another call: busy, for the caller (since 1.3.0).
        if {$reason eq "busy" && [$record get $sid initiator]} { set ifUnanswered busy }
        set call [$record get $sid]
        if {[dict get $call state] eq "ringing" && $ifUnanswered eq "missed"} {
            $self NoteMissed $sid $from [dict get $call video_remote] retracted
        }
        $self Finish $sid [$self Outcome $sid $ifUnanswered] $reason -silent 1
    }

    # The shared codec filter (jingle_filter_codecs), kept as a method
    # because the suites call it by this name.
    method FilterCodecs {jingle} {
        return [jingle_filter_codecs $jingle]
    }

    # Bare <iq type='result'/> ack. Built by hand because $client iq respond
    # currently requires a -payload.
    method AckIq {stanza} {
        # The driver's synthesized iq: nothing to answer on the wire.
        if {[dict exists $stanza driver_call]} return
        lassign [xsearch $stanza -get {@from @id}] from id
        set ackArgs [list -type result -id $id]
        if {$from ne ""} { lappend ackArgs -to $from }
        $client write [j iq {*}$ackArgs]
    }

    # An IQ error (jingle_iq_error).
    method IqError {stanza condition} {
        # The driver's synthesized iq: the refusal is the driver's to act
        # on (a hangup to the Matrix peer), not the wire's.
        if {[dict exists $stanza driver_call]} {
            set sid [xsearch $stanza jingle -ns $::tacky_jingle::NS_JINGLE -get @sid]
            jlog debug "call $sid: a [dict get $stanza driver_call] peer's action refused: $condition"
            catch {{*}[$self DriverCmd [dict get $stanza driver_call]] Refused $sid $condition}
            return
        }
        jingle_iq_error $client $stanza $condition
    }

    # Is an unknown session-initiate from $from crossing one of ours to the
    # same resource, and the one that loses (the higher sid, i;octet)?
    method CrossesOurInitiate {sid from} {
        dict for {ours call} [$record all] {
            if {![dict get $call initiator] || ![dict get $call jingle]} continue
            if {[dict get $call peer] ne $from} continue
            if {[string compare $sid $ours] > 0} { return 1 }
        }
        return 0
    }

    # Cancel a call that never got past our own <propose>. There is no
    # session to terminate yet, so XEP-0353 wants a retract.
    method RetractProposed {sid peer} {
        if {![$self DropDirect $sid cancel]} return
        set peer [jid bare $peer]
        if {[$openings DropUnsaid $sid] eq ""} {
            $self SendJmi $peer $sid [$self BuildJmiMessage $peer retract $sid 0]
        }
        $self Finish $sid unanswered
    }

    # The client is going (tacky_client shutdown): every call ends while
    # the link is still up to say so -- a ringing one is declined, a
    # proposed one retracted, the rest (a group call's legs among them)
    # terminated with <gone/> -- and is logged as any hang-up of ours. One
    # that cannot be ended properly is dropped, and the rest still end.
    method OnClosing {args} { $self EndAll }

    # Every call ends as OnClosing says; also what account.tcl asks when
    # the account's connections move behind a proxy, which a call's media
    # cannot follow.
    method EndAll {} {
        foreach sid [$record sids] {
            if {[catch {$self reject -sid $sid -reason gone} err]} {
                jlog warn "call $sid: ending it on close: $err"
                catch {$self TeardownMedia $sid}
                catch {$self Cleanup $sid}
            }
        }
    }

    # A fresh (non-resumed) stream. A session goes on over it while we have
    # the address the peer knows us by: its media is peer to peer, and its
    # Jingle finds us as before. Under another resource the peer's words
    # would go nowhere and ours be a stranger's, so it ends here. A plain
    # disconnect is left alone, and so is a resumed stream (never here).
    #
    # No session yet:
    #   rings here         rings on, one call to the host. Its ring's end, a
    #                      word that comes live or the archive's
    #                      (ObserveArchive) ends it, and our <proceed/> goes
    #                      from the resource we have by then
    #   answered here      waits on for the caller's session-initiate
    #                      whatever our address is (issue #197): the
    #                      <proceed/> may be on its way again from this
    #                      stream. The setup watch ends it if none comes
    #   proposed by us     taken back at the peer's devices
    #
    # A group call's leg ends: the room is joined anew and its legs with it
    # (groupcall.tcl OnDisconnect).
    method OnFreshStream {args} {
        set me [jid norm [$client cget -jid]]
        set same [expr {$me eq $StreamJid}]
        set StreamJid $me
        $openings anew
        foreach sid [$record sids] {
            if {![$record has $sid]} continue
            set call [$record get $sid]
            if {[dict get $call state] eq "ringing" || [$openings waitsOn $sid]} continue
            if {[$self OutlivesStream $sid $call $same]} {
                $self ProbeAgain $sid
                continue
            }
            # A direct start's is Finish's to send.
            if {[dict get $call state] eq "proposed" && [dict get $call direct] != 1} {
                set peer [jid bare [dict get $call peer]]
                $self SendJmi $peer $sid [$self BuildJmiMessage $peer retract $sid 0]
            }
            $self Finish $sid [$self Outcome $sid failed] "stream lost" -silent 1
        }
        $tier fresh
        $self AwaitRoster
    }

    # Whether CALL, neither ringing nor waiting to be said, goes on over a
    # fresh stream; SAME: our full JID is what it was.
    method OutlivesStream {sid call same} {
        if {[$legs is $sid] || [dict get $call state] eq "proposed"} { return 0 }
        if {$same} { return 1 }
        return [expr {![dict get $call initiator] && ![dict get $call jingle]}]
    }

    method SendTerminate {sid peer reason {text ""}} {
        $self SendJingle $sid [jingle_terminate_payload $sid $reason $text]
    }

    # Bare match while peer is still a bare JID (the JMI window: we
    # proposed to the account, any of its resources may answer), exact
    # full JID once the session is latched to one resource.
    method PeerMatches {sid from} {
        if {![$record has $sid] || ![jid valid $from]} { return 0 }
        set peer [$record get $sid peer]
        if {![jid matches-bare $from $peer]} { return 0 }
        set res [jid resource $peer]
        if {$res eq ""} { return 1 }
        return [expr {[jid resource $from] eq $res}]
    }

    method NewSid {} {
        binary scan [tacky::omemo::random 16] H* hex
        return "tk-$hex"
    }

    # How long an offer of ours waits for its answer (renegotiation.tcl).
    typevariable RENEG_TIMEOUT_MS 30000
    # How long a content-add of the peer's waits for a broken path.
    typevariable HELD_PATH_MS 3000

    # -- Two videos: a screen beside the camera (since 1.5.0, issue #101;
    #    docs/protocol/jingle-two-videos-0.md) -------------------------------
    #
    # The shared screen is a video content of its own beside the camera's:
    # a content-add with senders the sharer's alone and XEP-0507's category
    # slides, taken off with a content-remove. Only to a peer whose
    # disco#info says NS_TWO_VIDEOS, asked of its full JID as the pc is made
    # (`two`: "" not known yet, 0, 1), or its caps, where they are known; to
    # any other the screen takes the camera's place as before (set_video
    # -source screen). ScreenBeside says which of the two a call has; `calls
    # status -sid`, CallRow and <ScreenWithCamera> tell the host.
    #
    # Everything here that changes how a renegotiation goes on the wire --
    # the tie-break, what waits for the exchange under way, an offer made
    # again -- is for a TwoVideoPeer alone. Any other is dealt with as
    # before 1.5.0.
    #
    #   share        : 1 while we share so; share_track our track's handle,
    #                  share_name its content (its mid, once offered),
    #                  share_tries the offers that lost to the peer's
    #   peer_screen  : the content of the peer's screen, once accepted;
    #                  peer_screen_track its track, peer_screen_view the
    #                  -name or -id its frames are shown by
    #   offering     : a native backend was asked for an offer not here yet
    #   held_add     : the peer's content-add that came meanwhile, or while
    #                  our pc was on the peer's change before it, or the media
    #                  path broken (HoldForPath, any peer's)
    #   offer_due, video_due, removals, restart_due, restart_held : what
    #                  waits for the exchange under way (RenegNext)
    #
    # ScreenStop is the one way a share ends. The track goes first, and the
    # capture with it, whatever the pc or the wire is busy with; then the
    # peer is told, then the pc offers again. The camera is never touched.

    typevariable TIE_WAIT_MS 1500
    typevariable MAX_SHARE_TRIES 5
    typevariable TWO_WAIT_MS 3000

    # Whether this backend sends a screen beside the camera on a call's pc:
    # only for a host that said it shows two videos (twoVideos in
    # -media-sfu-caps), without which nothing here is announced or done.
    method ShareOwnTrack {} {
        if {![$peerconnection can twoVideos]} { return 0 }
        expr {![$peerconnection can ownsPc] || [$self ScreenWithCamera]}
    }

    method TwoVideoPeer {sid} { expr {[$record get $sid two] eq "1"} }

    method ScreenBeside {sid} {
        expr {[$self TwoVideoPeer $sid] && ![$record get $sid share_refused] && [$record get $sid driver] eq ""
            && [$self ShareOwnTrack]}
    }

    # How a group call's leg shares the screen: `beside` the camera,
    # `instead` of it, or `wait`, the participant not having answered yet.
    method ShareWay {sid} {
        if {![$record has $sid] || ![$self ShareOwnTrack]} { return instead }
        if {[$self ScreenBeside $sid]} { return beside }
        expr {[$record get $sid two] eq "" && [$record timed $sid two] ? "wait" : "instead"}
    }

    method SharesBeside {sid} { expr {[$record has $sid] && [$record get $sid share]} }
    method ScreenPreview {sid} { $record getdef $sid screen_preview "" }

    # The device in the call, by its full JID, is asked whether it shows two
    # videos.
    method AskTwoVideos {sid} {
        $record set $sid two ""
        if {[$record get $sid driver] ne "" || ![$peerconnection can twoVideos]} return
        set peer [$record get $sid peer]
        # A contact's device whose caps are resolved has said it already.
        if {![$legs is $sid]
                && ![catch {$client presence resources -jid [jid bare $peer]} res]
                && [llength [set have [dict getdef $res [jid resource $peer] client features {}]]]} {
            $self NoteTwoVideos $sid [expr {$::tacky_jingle::NS_TWO_VIDEOS in $have}]
            return
        }
        if {[catch {::tacky::disco::ask $client $peer [mymethod TwoVideosSaid $sid $peer] -fresh 1} err]} {
            jlog debug "call $sid: $peer not asked whether it takes two videos: $err"
            $record set $sid two 0
            return
        }
        # A leg's share waits this long for the answer, no longer (ShareWay).
        if {[$legs is $sid] && [$record get $sid two] eq ""} {
            $record timer $sid two $TWO_WAIT_MS [mymethod TwoVideosLate $sid]
        }
    }

    method TwoVideosLate {sid} {
        if {![$record has $sid]} return
        $self LegTold $sid
    }

    method TwoVideosSaid {sid peer stanza} {
        if {![$record has $sid] || [$record get $sid peer] ne $peer} return
        set have {}
        if {[xsearch $stanza -get @type] eq "result"} {
            set have [xsearch $stanza query -ns http://jabber.org/protocol/disco#info feature -gather @var]
        }
        $self NoteTwoVideos $sid [expr {$::tacky_jingle::NS_TWO_VIDEOS in $have}]
    }

    method NoteTwoVideos {sid two} {
        $record set $sid two $two
        $record untimer $sid two
        if {[$self ScreenBeside $sid]} { $client emit calls <ScreenWithCamera> -sid $sid -enabled 1 }
        $self LegTold $sid
    }

    method ScreenStart {sid parent} {
        $record set $sid share 1
        $record set $sid share_tries 0
        $record set $sid share_parent $parent
        $client emit calls <ScreenShare> -sid $sid -jid [jid bare [$client cget -jid]] -enabled 1
        if {[$record has $sid]} { $self RenegNext $sid }
    }

    # Our share is over, by the host, by itself, by the peer or with a
    # refusal ($quiet: the caller says so).
    method ScreenStop {sid {quiet 0}} {
        if {![$record get $sid share]} return
        set track [$record get $sid share_track]
        set name [$record get $sid share_name]
        $record set $sid share 0
        foreach key {share_track share_name screen_preview} { $record set $sid $key "" }
        if {$track ne "" && [$record get $sid pc] ne -1} {
            # Gone already where a description took its line.
            if {[catch {$peerconnection media $sid removeTrack $track} err]} {
                jlog debug "call $sid: screen track $track: $err"
            }
            if {![$record has $sid]} return
            if {[$peerconnection can ownsPc]} { $record set $sid offer_due 1 }
        }
        set reneg [$record get $sid reneg]
        if {$name eq "" || ![$record has $sid contents $name]
                || [$record get $sid contents $name removed]} {
            # Not offered yet, or taken off by the peer.
        } elseif {$reneg ne "" && [dict get $reneg by] eq "us" && $name in [dict get $reneg names]} {
            if {[dict get $reneg names] eq [list $name]} {
                $self RefuseOwnAdd $sid "the share ended" [expr {![dict get $reneg lost]}]
            } else {
                # Offered with the camera: that one goes on.
                $record set $sid reneg dropped [list $name]
                $record set $sid contents $name removed 1
                $self SendContentAction $sid content-remove [list [list [$self OurCreator $sid] $name ""]]
            }
        } else {
            $record set $sid contents $name removed 1
            $record set $sid remote_jingle \
                [calls_jingle_without [$record get $sid remote_jingle] [list $name]]
            $self SendContentAction $sid content-remove [list [list [$self OurCreator $sid] $name ""]]
        }
        if {![$record has $sid]} return
        if {!$quiet} {
            $client emit calls <ScreenShare> -sid $sid -jid [jid bare [$client cget -jid]] -enabled 0
        }
        if {[$record has $sid]} { $self RenegSettled $sid }
    }

    # The peer did not take the screen beside the camera: the share ends and
    # this call offers it no more. A group call's leg puts it in the camera's
    # place instead (LegTold), the call's share going on.
    method ScreenRefused {sid why} {
        if {![$record get $sid share]} return
        $record set $sid share_refused 1
        set leg [$legs is $sid]
        $self ScreenStop $sid $leg
        if {![$record has $sid]} return
        $client emit calls <ScreenWithCamera> -sid $sid -enabled 0
        if {!$leg} {
            $client emit calls <Warning> -sid $sid -reason "the screen was not shared: $why"
        }
    }

    # Whether our screen's content may be sent on (hold, content-modify).
    method ScreenMay {sid} {
        set name [$record get $sid share_name]
        if {$name eq "" || ![$record has $sid contents $name]} { return 1 }
        set c [$record get $sid contents $name]
        expr {![dict get $c removed] && [dict get $c senders] in [list both [$self OurCreator $sid]]}
    }

    # The page and the app pause their own.
    method ApplyScreen {sid} {
        if {[$record get $sid share_track] eq "" || ![$peerconnection can ownsPc]} return
        set on [expr {![$record get $sid held] && [$self ScreenMay $sid]}]
        if {$on == [$record get $sid share_on]} return
        $record set $sid share_on $on
        $peerconnection media $sid setScreenEnabled -on $on
    }

    # A content-add's video marked slides that only the peer sends on is its
    # screen, where this backend shows it apart.
    method IsScreenContent {sid c} {
        if {![$peerconnection can twoVideos]
                || [xsearch $c -get @senders] ne [$self TheirCreator $sid]} { return 0 }
        set d [lindex [xsearch $c description -ns $::tacky_jingle::NS_RTP] 0]
        expr {$d ne "" && [xsearch $d -get @media] eq "video"
            && [jinglecategory::content [jinglecategory::parse $d]] eq "screen"}
    }

    method ShowPeerScreen {sid} {
        set call [$record get $sid]
        $client emit calls <ScreenShare> -sid $sid -jid [jid bare [dict get $call peer]] -enabled 1 \
            -mid [dict get $call peer_screen] {*}[dict get $call peer_screen_view]
    }

    method PeerScreenOver {sid} {
        set mid [$record get $sid peer_screen]
        $record set $sid peer_screen ""
        $record set $sid peer_screen_track ""
        $record set $sid peer_screen_view {}
        $client emit calls <ScreenShare> -sid $sid -jid [jid bare [$record get $sid peer]] \
            -enabled 0 -mid $mid
    }

    # $jingle without the contents that are a screen beside the camera.
    method WithoutScreens {sid jingle} {
        set names {}
        dict for {name c} [$record get $sid contents] {
            if {[dict getdef $c screen ""] ne ""} { lappend names $name }
        }
        calls_jingle_without $jingle $names
    }

    # Our screen in a new local offer: {sdp added dead}, its section marked
    # a=content:slides, share_name learnt, and the added sections that bring
    # nothing (a screen taken off since, its line inactive, on a native pc also
    # before it was ever offered) left out as dead.
    method ScreenInOffer {sid sdp added} {
        set call [$record get $sid]
        set native [$peerconnection can ownsPc]
        if {![llength $added] || ![$peerconnection can twoVideos]} {
            return [list $sdp $added {}]
        }
        set dead {}
        set found ""
        set sections {}
        foreach s [dict get [calls_sdp_split $sdp] sections] {
            set mid [dict get $s mid]
            if {$mid ni $added || [dict get $s media] ne "video"} continue
            # A native pc's new line that only sends is the screen's (its
            # msid is no sign: a track offered again has another there).
            if {$native} {
                set ours [expr {"a=sendonly" in [dict get $s lines]}]
            } else {
                set track [lindex [regexp -inline -line {^a=msid:\S+ (\S+)} [join [dict get $s lines] \n]] 1]
                set ours [expr {$track eq "screen" || "slides" in [split [string range \
                    [lsearch -inline [dict get $s lines] a=content:*] 10 end] ,]}]
            }
            if {"a=inactive" in [dict get $s lines] && ($native || [dict exists $call contents $mid])} {
                lappend dead $mid
            } elseif {$ours && [dict get $call share] && $found eq ""
                    && [dict get $call share_track] ne ""} {
                set found $mid
            } elseif {$ours} {
                lappend dead $mid
            }
        }
        if {$found ne ""} {
            $record set $sid share_name $found
            set sdp [calls_sdp_mark $sdp $found a=content:slides]
        }
        list $sdp [calls_lsubtract $added $dead] $dead
    }

    # Our screen on a track of its own, and the offer it (or one taken off)
    # needs. The page captures, adds and offers by itself.
    method ScreenOffer {sid} {
        set native [$peerconnection can ownsPc]
        if {[$record get $sid share] && [$record get $sid share_track] eq ""} {
            set track [expr {$native
                ? "screen-[string index [$self OurCreator $sid] 0][incr VideoSeq]" : "screen"}]
            $record set $sid share_track $track
            $record set $sid share_on 1
            if {[catch {
                $peerconnection media $sid addTrack $track -kind video -direction sendonly -source screen
                if {$native} {
                    $self ScreenParent $sid [$record get $sid share_parent]
                    $self ApplyScreen $sid
                    $peerconnection media $sid attachVideoSender $track -device-id screen
                }
            } err]} {
                if {![$record has $sid]} return
                $client emit calls <Warning> -sid $sid -reason "the screen was not shared: $err"
                if {[$record has $sid]} { $self ScreenStop $sid }
                return
            }
            # Told at once that nothing is captured (OnDeviceLost).
            if {![$record has $sid] || ![$record get $sid share]} return
            $record set $sid offer_due $native
        }
        if {!$native || ![$record get $sid offer_due]} {
            $record set $sid offer_due 0
            return
        }
        $record set $sid offer_due 0
        $record set $sid offering 1
        $peerconnection media $sid setLocalDescription -type offer
    }

    tackymethod set_screen_share {args} { $category set_screen_share {*}$args }

    tackymethod conference_info {args} { $mixer conference_info {*}$args }
}

# The parts, after the type whose procs they call.
source [file join [file dirname [file normalize [info script]]] record.tcl]
source [file join [file dirname [file normalize [info script]]] signalling.tcl]
source [file join [file dirname [file normalize [info script]]] tier.tcl]
source [file join [file dirname [file normalize [info script]]] clock.tcl]
source [file join [file dirname [file normalize [info script]]] mixer.tcl]
source [file join [file dirname [file normalize [info script]]] category.tcl]
source [file join [file dirname [file normalize [info script]]] pagereports.tcl]
source [file join [file dirname [file normalize [info script]]] overview.tcl]
source [file join [file dirname [file normalize [info script]]] candidates.tcl]
source [file join [file dirname [file normalize [info script]]] holdmute.tcl]
source [file join [file dirname [file normalize [info script]]] pictures.tcl]
source [file join [file dirname [file normalize [info script]]] peerconnection.tcl]
source [file join [file dirname [file normalize [info script]]] legs.tcl]
source [file join [file dirname [file normalize [info script]]] ending.tcl]
source [file join [file dirname [file normalize [info script]]] openings.tcl]
source [file join [file dirname [file normalize [info script]]] callers.tcl]
source [file join [file dirname [file normalize [info script]]] emoji.tcl]
source [file join [file dirname [file normalize [info script]]] elsewhere.tcl]
source [file join [file dirname [file normalize [info script]]] fingerprints.tcl]
source [file join [file dirname [file normalize [info script]]] renegotiation.tcl]
