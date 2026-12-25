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
# process-global `audio` module (see tacky/xmpp/modules/audio.tcl). Volume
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
#     into [dict get $Calls $sid pending_remote_candidates], not dropped.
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
# a mail contact (chatmail.tcl) is another, its driver chatmailcall.tcl.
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
# seal failure and never be dialled again (omemo encryptAnyMode).
#
#   $client calls StartGroupSession -room $room -peer $fullJid ?-video 0|1? ?-device $dev?  ;# -> sid
#   $client calls LegState $sid   ;# {initiator accepted state jingle}, "" if gone
#   $client calls TakeSealFailure $sid  ;# 1 once if the failed leg failed on its seal
#
# Per-call state ([dict get $Calls $sid] dict):
#   peer       : remote JID (bare until proceeded, then full)
#   initiator  : 1 for caller, 0 for callee
#   group      : the room of a group-call leg, "" for a one-to-one call
#   state      : proposed|ringing|proceeded|new|connecting|active|ended|failed
#   peer_ringing : 1 once a peer device answered <ringing> (caller side);
#     a field, not a state, because the state machine does not move for it
#   started_ts / answered_ts : when it was proposed, and when media first
#     connected ("" until then); the logged duration runs from the latter
#   ring_timer : the unanswered-call timeout's `after` token
#   pc         : tacky::media pc handle (-1 = not created)
#   jingle     : 1 once a session-initiate has gone out or come in, so a
#     fatal media error afterwards owes the peer a session-terminate
#   track      : media handle of the audio track (-1 = not added/received)
#   pending_remote_candidates : list of [list mid candidate], present
#     only while inbound trickle has outpaced the remote description;
#     drained and unset by DrainRemoteCandidates once one is on the pc
#     (StartIncomingMedia on the callee, HandleSessionAccept on the
#     caller)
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
# (jingle_sealed_fingerprint); we send the text. The receiver opens it with the peer's session,
# puts the plaintext back where jinglesdp reads it, and the media backend --
# libdatachannel or the browser's RTCPeerConnection -- verifies the handshake
# against a value the server never saw. The sealing device and its trust go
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
# domain), becomes the call's SAS in place of the DTLS one: <Security>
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
# CALL_MODULES, -tier call). So what a call takes from omemo, message,
# jinglefile and groupcall is asked of `$client has` first, and without
# them:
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
#     it is read from the hints the full client left (callinbox.tcl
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

    typevariable NS_ICE_UDP    urn:xmpp:jingle:transports:ice-udp:1
    typevariable NS_DTLS       urn:xmpp:jingle:apps:dtls:0
    # The draft's namespace, typo included: it is what is on the wire.
    typevariable NS_OMEMO_DTLS http://gultsch.de/xmpp/drafts/omemo/dlts-srtp-verification
    # The SAS commitment (the file header, "The SAS commitment").
    typevariable NS_SAS_COMMIT https://ns.another.im/jingle/sas-commit/0
    # A shared screen beside the camera ("Two videos").
    typevariable NS_TWO_VIDEOS https://ns.another.im/jingle/two-videos/0
    # How long a description waits for the peer's OMEMO keys before the call
    # fails closed: this many steps of this many milliseconds. The keys were
    # asked for when the device was announced, so the wait is for a fetch
    # already in flight, not for one that starts here.
    typevariable KEY_WAIT_STEP_MS 250
    typevariable KEY_WAIT_STEPS   20

    variable client
    variable Calls           ;# sid -> dict (see file header)
    # Our video tracks added mid-call get fresh handles (NativeVideoOn).
    variable VideoSeq 0
    variable RenegSeq 0
    variable SdpErrors       ;# sid -> reason, see TakeSdpError
    # sid -> {from initiate {stanza jingle} rest {stanza ...}}: a group-call
    # initiate groupcall holds (file header, "Group-call legs"), and what its
    # sender sent for the same sid since.
    variable HeldInitiates [dict create]
    # sid -> 1: a group-call leg that failed closed on its seal (FailCall
    # with security-error, or the participant's own security-error), until
    # groupcall takes it (TakeSealFailure) on that leg's <Failed>.
    variable SealFailed [dict create]
    # How much of one held sid is kept beside its initiate.
    typevariable MAX_HELD_STANZAS 64
    # A gateway's SAS (file header, "A gateway's SAS"), and domain -> 1|0:
    # whether its disco#info named it a gateway.
    typevariable NS_GW_SAS https://ns.another.im/jingle/gateway-sas/0
    variable GatewayDomain [dict create]
    # Those asked in vain, asked anew at the next call.
    variable GatewayUntold [dict create]
    # sid -> microseconds: a call this device finished (Finish), kept for
    # two rings, so that its propose coming again -- a stream-management
    # queue the server resends at a timeout, the archive's copy
    # (ObserveArchive) -- never rings a second time.
    variable Settled [dict create]
    # sid -> list of {outcome O reason R at US from F}: how the archive says
    # a call we never saw ended (another device of ours took or declined it,
    # or the caller gave up), for its propose found in a page read after
    # this one (ObserveArchive). A list, since the sid alone is anyone's to
    # write: an end counts only from our own account or the propose's
    # sender (ArchivedEnd; the audit of 2026-12-07, F2).
    variable ArchivedEnds [dict create]
    # bare -> 1: peers a 1:1 call was sealed with this session (NoteSealed).
    variable SealedPeers [dict create]
    # sid -> {msg from age child at}: an archived propose a forward walk's
    # page left open, waiting for the next page (ObserveArchive's $more),
    # and the timer that rings them if it does not come.
    variable HeldProposes [dict create]
    variable HeldTimer ""
    typevariable HELD_PROPOSE_MS 3000
    # From a fresh <Ready> until that session's roster fetch lands (roster
    # <Changed> -action clear, or <Unavailable>), or ROSTER_WAIT_MS: the
    # catch-up's archive pages (ObserveArchive) and the JMI messages of
    # calls this device does not hold (OnMessage), kept in the order they
    # came, {archive results more} | {message stanza}. The catch-up's
    # first page comes before the roster's answer, and the stranger rule
    # (HandleJmiPropose) read on the roster stored at the last session
    # turned away a contact added while this device was off the stream
    # (a call from them rang nowhere and logged nothing). In the call tier
    # from its start, with no timer, until the first caller its hints do
    # not name (Defer).
    variable RosterPending 0
    variable Deferred {}
    variable DeferTimer ""
    # {bare sid} -> 1: the calls the call tier refused, each told as
    # message <Blocked> once though the archive's walk brings it again.
    variable Refused [dict create]
    typevariable REFUSED_MAX 64
    # sid -> {msg from at}: those of them refused while the hints may have
    # lacked the caller, for Rejudge; `at` is when the ring began.
    variable Doubted [dict create]
    typevariable ROSTER_WAIT_MS 5000

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set Calls [dict create]
        set SdpErrors [dict create]
        $client iq handler set urn:xmpp:jingle:1 [mymethod OnJingleIq]
        $client iq handler set $::coin::NS_INFO [mymethod OnConferenceIq]
        $client caps addFeature $::coin::NS_COIN
        $client bus subscribe $self <Ready> [mymethod OnFreshStream]
        $client bus subscribe $self <Closing> [mymethod OnClosing]
        $client bus subscribe $self <CapsResolved> [mymethod OnCapsResolved]
        if {[$client has message]} {
            $client bus subscribe $self roster:<Changed> [mymethod OnRosterChanged]
            $client bus subscribe $self roster:<Unavailable> [mymethod ReleaseDeferred]
        } else {
            set RosterPending 1
        }

        foreach feature [calls_features [::tacky::media capabilities]] {
            $client caps addFeature $feature
        }
        # Claimed only with a ratchet behind it, as omemo.tcl claims its own,
        # and an omemo module to run it: the call tier has none.
        if {[$client has omemo] && [::xmpp::client::omemo::extension_present]} {
            $client bus subscribe $self omemo:<SelfReady> [mymethod SayOpenings]
            $client caps addFeature $NS_OMEMO_DTLS
        }
        # The call tier keeps the stamp windows the message module would
        # (StampWindow).
        if {![$client has message]} {
            $client bus subscribe $self <Ready> [mymethod OpenStampWindow offline]
            $client bus subscribe $self <Resumed> [mymethod OpenStampWindow resume]
            $client bus subscribe $self <Interrupted> [mymethod OnStampDrop]
            $client bus subscribe $self <Disconnect> [mymethod OnStampDrop]
            $client bus subscribe $self <Message> [mymethod OnStampMessage]
            $client bus subscribe $self <Presence> [mymethod NoteStampInbound]
        }
    }

    destructor {
        catch {$client bus unsubscribe $self}
        catch {$client iq unhandler set urn:xmpp:jingle:1}
        foreach sid [dict keys $Calls] {
            $self TeardownMedia $sid
        }
        # Every timer of ours -- a ring or setup watch, a description
        # waiting for its keys, the call tier's stamp window -- would
        # otherwise fire into a command that no longer exists, a background
        # error on a client being torn down.
        cancel_instance_timers $selfns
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
        # gateway that carries the events of a call (matrix.tcl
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
        dict set Calls $sid [$self NewCallDict $bare 1 proposed $wantVideo "" $driver]
        $self ArmRingTimer $sid
        $client emit calls <Outgoing> -sid $sid -to $bare -video $wantVideo
        if {$lost && [dict get $Calls $sid driver] ne ""} {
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
    # events, matrix.tcl CallWay). Until it is known the call is one its
    # driver has not heard of, and ends without a word to anyone. "": there
    # is none, WHY.
    method Propose {sid driver way {why ""}} {
        if {![dict exists $Calls $sid] || [dict get $Calls $sid state] ne "proposed"} return
        if {$way eq ""} {
            $self Finish $sid failed $why Failed
            return
        }
        if {$way ne "event"} { set driver "" }
        dict set Calls $sid driver $driver
        $self LearnGateway $sid
        $self SendOpening $sid propose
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
        dict for {sid call} $Calls {
            if {![dict get $call initiator] && [dict get $call state] eq "ringing"
                    && ![dict exists $call invite] && [jid matches-bare [dict get $call peer] $bare]} {
                lappend out $sid
            }
        }
        return $out
    }

    # Their ringing call lost to ours.
    method DropCrossed {sid} {
        set peer [dict get $Calls $sid peer]
        $self SendJmi $peer $sid [$self BuildJmiMessage $peer reject $sid 0 0 expired 1]
        $self Finish $sid declined tie-break
    }

    # Our call lost to theirs with no word to the peer.
    method LoseCrossed {sid} {
        if {![dict exists $Calls $sid] || [dict get $Calls $sid state] ne "proposed"} return
        $self Finish $sid unanswered tie-break
    }

    # Theirs is being answered while ours to the same account still waits.
    method RetractCrossed {bare} {
        dict for {sid call} $Calls {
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

    # =========================================================================
    # The signalling seam (a driver per call)
    # =========================================================================
    #
    # A call may be this module's call in every respect -- the same record,
    # states, methods and events -- except that its signalling is not JMI
    # and Jingle on the stream but the words of another protocol, which a
    # driver translates: the Matrix VoIP module's room events with a Matrix
    # user through a gateway in an encrypted chat (matrixcall.tcl, owned by
    # matrix.tcl; in a chat that is not encrypted it is an ordinary call
    # since 1.5.0, unless the gateway knows the events alone, matrix.tcl
    # CallWay), or a mail contact's three encrypted mails (chatmailcall.tcl,
    # since 1.5.0). A module that has one registers it (AddDriver) and takes
    # it away when it goes. The call's `driver` names it, "" for the
    # stream, and a call takes only its own kind of signalling: what comes
    # on the stream can be a gateway's own words, and never moves a driven
    # call (OtherWay). Every JMI message and every Jingle iq of a call
    # leaves through SendJmi / SendJingle, which hand a driven call's to its
    # driver, and the driver feeds synthesized JMI messages and Jingle iqs
    # back through OnMessage and OnJingleIq, marked `driver_call` with its
    # name so AckIq and IqError put nothing on the wire for them. A
    # description the driver feeds carries the peer's SDP as it came
    # (`remote_sdp`), which the handlers apply in place of jinglesdp's
    # rendering once the Jingle checks passed, and our own SDP is kept on
    # the call (`local_sdp`) for the driver to send as it is.
    # (matrix-e2ee-design.md §10.2.)
    #
    # What a driver answers (CMD is a command prefix):
    #   CMD Claims BARE          whether a chat's calls can be its own
    #   CMD Sealed BARE          whether nothing of a call may be said to
    #                            BARE on the stream (an encrypted chat)
    #   CMD NoWay BARE           why a call to BARE cannot be placed, "" when
    #                            it may be tried
    #   CMD Way BARE CB          the way of a call to BARE: {*}CB jingle,
    #                            {*}CB event (its own words) or {*}CB "" WHY
    #   CMD Holds SID            whether it holds a call the module does not
    #   CMD Jmi SID STANZA       a JMI message of its call
    #   CMD Jingle SID JINGLE CB a Jingle iq of its call; CB hears a result
    #   CMD GatheringDone SID    the backend has no more candidates
    #   CMD Refused SID COND     the module refused what it fed
    #   CMD SealedDomains        (optional) the domains all of whose users it
    #                            seals, kept for the call tier (EncryptedPeer)

    # NAME -> {CMD LABEL}: the drivers there are, in the order they came.
    variable Drivers {}

    # A module's driver, under NAME (what `driver` and `driver_call` say);
    # LABEL is how its calls are called in an error's words.
    method AddDriver {name cmd {label ""}} {
        if {$label eq ""} { set label $name }
        dict set Drivers $name [list $cmd $label]
    }

    method RemoveDriver {name} { dict unset Drivers $name }

    method DriverCmd {name} { lindex [dict getdef $Drivers $name ""] 0 }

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
        if {[dict exists $Calls $sid]} { return [$self DriverCmd [dict get $Calls $sid driver]] }
        dict for {name d} $Drivers {
            if {![catch {{*}[lindex $d 0] Holds $sid} held] && $held} { return [lindex $d 0] }
        }
        return ""
    }

    # Whether STANZA is of the other kind than call SID, which we hold.
    method OtherWay {sid stanza} {
        expr {[dict exists $Calls $sid]
            && [dict get $Calls $sid driver] ne [dict getdef $stanza driver_call ""]}
    }

    # Whether Jingle must not be spoken with $peer: a chat a driver knows
    # encrypted.
    method EncryptedPeer {peer} {
        # The call tier has no driver: the hints the full client left say
        # whose calls are none of the stream's (client.tcl CallSealed).
        if {![$client has message]} {
            return [expr {![catch {$client CallSealed $peer} sealed] && $sealed}]
        }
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
        if {[dict exists $Calls $sid] && [dict get $Calls $sid driver] ne ""} {
            {*}[$self DriverOf $sid] Jingle $sid $jingle $cb
            return
        }
        set args [list -type set -to [dict get $Calls $sid peer] -payload $jingle]
        if {$cb ne ""} { lappend args -command $cb }
        $client iq request {*}$args
    }

    # The driver's questions: our last SDP, and where a call stands.
    method LocalSdp {sid} {
        if {![dict exists $Calls $sid]} { return "" }
        dict get $Calls $sid local_sdp
    }

    # {state S initiator B jingle B accepted B video B} or "" for no call.
    method DriverState {sid} {
        if {![dict exists $Calls $sid]} { return "" }
        set call [dict get $Calls $sid]
        dict create state [dict get $call state] initiator [dict get $call initiator] \
            jingle [dict get $call jingle] accepted [dict get $call accepted] \
            video [expr {[dict get $call video_local] || [dict get $call video_remote]}]
    }

    # The driver ends a call without a word to the peer: another device of
    # ours took it (the caller's select_answer named another party), or
    # ours lost a glare to the peer's call.
    method ForeignEnd {sid outcome {reason ""}} {
        if {![dict exists $Calls $sid]} return
        if {![$self TeardownMedia $sid]} return
        $self Finish $sid $outcome $reason
    }

    # Per-call state dict. peer is bare until proceeded, then full JID.
    # driver       : the name of the driver that signals the call ("The
    #                signalling seam"), "" for one of the stream
    # local_sdp    : our last local description, as the backend made it
    # video_local  : 1 if this side offered/wants to send video
    # video_remote : 1 if the peer sends video: on its call, its propose
    #                advertised media=video; on ours, a video content of its
    #                session-accept names it a sender (0 until then)
    #                (both follow a renegotiation: "Renegotiation" below)
    # had_video    : 1 once either was, for the call's history row
    # answered     : 1 once the callee's session-accept went out
    # our_setup    : the DTLS role (active|passive) of that accept
    # reneg        : the renegotiation under way, "" for none
    # sdp_version  : the origin version of the last description we built
    # vtrack       : media handle of the video track, -1 when absent
    # vsend/vrecv  : 1 once we have asked the backend for that half and it
    #                has not reported the attach failed
    # video_track, video_preview : the frame channel (its name, or the
    #                host's id) of the peer's video and of our self-view
    # omemo_device : the OMEMO device the peer announced in its JMI message,
    #                "" for a peer that announced none; once a sealed
    #                fingerprint has been opened, the device that sealed it
    # encryption   : none, or omemo once the peer's fingerprint was opened
    # omemo_fingerprint / omemo_trust : identity fingerprint and trust of
    #                that device, for the badge
    # started_ts   : when the call was proposed, either way (microseconds)
    # answered_ts  : when media connected, "" until then; what the logged
    #                duration is measured from
    # ring_timer   : the `after` token of the unanswered-call timeout
    # direct       : 1 while a session started without a <proceed/> waits for
    #                its accept, 2 once the peer took it, else 0 ("The direct
    #                start"); direct_try counts the starts, direct_acked is 1
    #                once the session-initiate was acknowledged, direct_rang
    #                the full JIDs that rang for the <propose/> since, and
    #                direct_proceed a <proceed/> waiting for that ack
    # two .. restart_held : see "Two videos"
    method NewCallDict {peer initiator state wantVideo {group ""} {driver ""}} {
        return [dict create \
            peer $peer initiator $initiator state $state peer_ringing 0 \
            group $group driver $driver local_sdp "" \
            pc -1 track -1 jingle 0 accepted 0 contents {} \
            local_ice {} remote_ice {} remote_jingle "" restarting 0 restart_answer "" \
            ice_restarts 0 media_up 0 \
            pending_fingerprints "" \
            held 0 audio_muted 0 video_muted 0 \
            peer_held 0 peer_audio_muted 0 peer_video_muted 0 \
            screen 0 peer_category "" focus 0 conference "" \
            video_local $wantVideo video_remote 0 had_video $wantVideo \
            vtrack -1 vsend 0 vrecv 0 vsource camera video_track "" video_preview "" \
            answered 0 our_setup "" reneg "" sdp_version 2 \
            omemo_device "" encryption none omemo_fingerprint "" omemo_trust "" \
            dtls_local "" dtls_remote "" dtls_local_all {} dtls_remote_all {} sas {} \
            sas_nonce "" sas_peer_commit "" sas_peer_nonce "" sas_committed 0 \
            sas_cert "" sas_cert_fp "" sas_peer_fp "" \
            gateway "" \
            two "" two_timer "" share 0 share_track "" share_name "" share_parent "" share_tries 0 share_on 1 share_refused 0 \
            screen_preview "" peer_screen "" peer_screen_track "" peer_screen_view {} \
            offering 0 offer_due 0 video_due "" held_add "" removals {} \
            restart_due 0 restart_held {} next_timer "" \
            direct 0 direct_try 0 direct_acked 0 direct_rang {} direct_proceed "" \
            started_ts [tacky::clock microseconds] answered_ts "" ring_timer ""]
    }

    # One leg of a group call, from us to a participant's real full JID. No
    # JMI: the peer announced itself in the room, so this goes straight to
    # the ICE servers, the media and the session-initiate. Returns the sid.
    method StartGroupSession {args} {
        array set opts {-room "" -peer "" -video 0 -device ""}
        array set opts $args
        if {![jid valid $opts(-room)] || ![jid valid $opts(-peer)]
                || [jid resource $opts(-peer)] eq ""} {
            error "StartGroupSession: -room must be a room and -peer a full JID"
        }
        if {[set why [$self Blocked]] ne ""} { error "StartGroupSession: $why" }
        set sid [$self NewSid]
        dict set Calls $sid [$self NewCallDict $opts(-peer) 1 proceeded \
            [expr {$opts(-video) ? 1 : 0}] [jid norm [jid bare $opts(-room)]]]
        $self NoteLegDevice $sid $opts(-device)
        $self LearnGateway $sid
        $self ArmSetupTimer $sid
        $client extdisco fetch -command [mymethod StartOutgoingMedia $sid]
        return $sid
    }

    # What groupcall needs of a leg to settle crossing initiates.
    method LegState {sid} {
        if {![dict exists $Calls $sid]} { return "" }
        set call [dict get $Calls $sid]
        return [dict create initiator [dict get $call initiator] \
            accepted [dict get $call accepted] state [dict get $call state] \
            jingle [dict get $call jingle]]
    }

    # =====================================================================
    # How a call ends, and what is left of it
    # =====================================================================
    # Every terminal path funnels through Finish, which names the outcome:
    #   ended        connected, then hung up by either side; has a duration
    #   missed       incoming, and nobody here answered (caller gave up, or
    #                it rang out)
    #   unanswered   outgoing, and the peer never answered
    #   declined     incoming: we declined (reason other_device: another
    #                device of ours did); outgoing: the peer declined
    #   busy         outgoing: the peer turned it away because it was in
    #                another call (its <reject/> or session-terminate
    #                named <busy/>; since 1.3.0, declined before)
    #   failed       media or negotiation failed, here or at the peer (a
    #                terminate or finish naming one of FAULTS), or the
    #                stream went away
    #   other_device another device of ours took, or ended, the call (one
    #                it turned away is declined, reason other_device)
    # <Ended> (or <Failed>) carries it, and the chat keeps a row of it
    # through message log_call, so history reads "Outgoing call, 3 min" or
    # "Missed call" the way Dino's does. A call that never rang here
    # (a sid we only saw a sibling device act on) is still logged as
    # other_device, since it was a call to this account.
    # The ring's length: the installation setting `offer_timeout`, the one
    # a direct file's offer waits by too (setting.tcl
    # tacky_offer_timeout_ms; 60 s unset). Set here (ms) it stands in for
    # the setting: the suites' seam.
    typevariable RING_TIMEOUT_MS ""
    # Answered, a call has this long to reach a media path: a session
    # that never comes after proceed, or an accept that never comes after
    # the initiate, would otherwise leave it proceeded (or new) for good.
    typevariable SETUP_TIMEOUT_MS 60000
    # How long a contact none of whose devices announces XEP-0353 has to
    # answer our <propose/> (ringing, proceed or reject) before the session
    # is started with its best device directly ("The direct start" below).
    typevariable DIRECT_START_MS 5000
    # How often a direct start that waits for a device's features looks
    # again beside <CapsResolved>: caps says nothing when it gives one up.
    typevariable DIRECT_RECHECK_MS 1000

    # Whether $sid is a call that is not being told as over: one the host
    # ends inside <Ended> or <Failed> has ended.
    method Standing {sid} {
        expr {[dict exists $Calls $sid] && ![dict exists $Calls $sid over]}
    }

    method Finish {sid outcome {reason ""} {event Ended}} {
        if {![$self Standing $sid]} return
        # Whatever the outcome, the media goes with the call, here, before
        # the host is told (since 1.3.0): a pc left open past its call kept
        # the microphone capturing and sending for minutes. The paths that
        # end the session themselves (EndSession, a peer's terminate or
        # finish, a media failure) closed it already; a pc still open here
        # is a session nobody ended on the wire, so the peer is told first,
        # terminate before close as EndSession does, or its side would run
        # on until its consent checks gave up.
        set call [dict get $Calls $sid]
        if {[dict get $call pc] ne -1 && [dict get $call jingle]} {
            $self SendTerminate $sid [dict get $call peer] \
                [expr {$outcome eq "failed" ? "general-error" : "success"}]
        }
        if {![$self TeardownMedia $sid]} return
        set call [dict get $Calls $sid]
        set now [tacky::clock microseconds]
        set answered [dict get $call answered_ts]
        set durationMs [expr {$answered eq "" ? 0 : ($now - $answered) / 1000}]
        set direction [expr {[dict get $call initiator] ? "out" : "in"}]
        set video [expr {[dict get $call video_local] || [dict get $call video_remote]
            || [dict get $call had_video] ? 1 : 0}]
        set record [dict create state $outcome direction $direction \
            duration_ms $durationMs video $video sid $sid reason $reason]
        # The record is there while the host hears of the end, `over` in it.
        dict set Calls $sid over 1
        set args [list -sid $sid -outcome $outcome -direction $direction \
            -duration_ms $durationMs -video $video -peer [jid bare [dict get $call peer]] \
            -timestamp [dict getdef $call ended_ts $now]]
        if {$event eq "Failed"} {
            $client emit calls <Failed> {*}$args -reason $reason
        } else {
            if {$reason eq "tie-break"} { lappend args -reason $reason }
            $client emit calls <Ended> {*}$args
        }
        # XEP-0353 §3.5: once a Jingle session existed, both parties say
        # it is over with <finish/>, so every device of both -- and the
        # archive -- knows the call ended, whoever tore it down. A call
        # another device of ours took is that device's to finish.
        if {[dict get $call direct] == 1} {
            # A direct start nobody took: to every device our <propose/>
            # reached the call was only ever proposed, so it is retracted.
            set bare [jid bare [dict get $call peer]]
            $self SendJmi $bare $sid [$self BuildJmiMessage $bare retract $sid 0]
        } elseif {[dict get $call jingle] && $outcome ne "other_device" && $reason ne "other_device"
                && [dict get $call group] eq ""
                && [jid resource [dict get $call peer]] ne ""} {
            set why [expr {$outcome eq "failed" ? "connectivity-error" : "success"}]
            $self SendJmi [dict get $call peer] $sid [$self BuildJmiMessage [dict get $call peer] finish $sid 0 0 $why]
        }
        $self Cleanup $sid
        $self NoteSettled $sid
        # A group call's leg is one of many, and the call is groupcall's to
        # report: no row in the participant's chat.
        if {[dict get $call group] ne ""} return
        # Nor for one dropped for the other of two that crossed.
        if {$reason eq "tie-break"} return
        set chat [jid bare [dict get $call peer]]
        # The call tier has no message store to write the row to: the
        # backend holds it until there is one (the file header, "The call
        # tier"; tacky_type NoteCallRecord).
        if {![$client has message]} {
            if {[catch {[$client cget -owner] NoteCallRecord \
                    [jid bare [$client cget -jid]] $chat $record} err]} {
                jlog warn "call $sid not kept for the history: $err"
            }
            return
        }
        if {[catch {$client message log_call -chat $chat -call $record} err]} {
            jlog warn "call $sid not logged: $err"
        }
    }

    # A finished call's sid, and the old ones forgotten (Settled).
    method NoteSettled {sid} {
        set now [tacky::clock microseconds]
        set keep [expr {2 * [$self RingMs] * 1000}]
        dict for {s at} $Settled {
            if {$now - $at > $keep} { dict unset Settled $s }
        }
        dict set Settled $sid $now
    }

    # The calls not over yet, ringing ones included: what tacky_type's
    # PromoteClients waits for before it rebuilds a call-tier client full,
    # since the rebuild ends the session every one of them runs on. Cleanup
    # drops a call in the frame that ends it, so every one held counts.
    method live_count {} {
        return [dict size $Calls]
    }

    # An answered call ended: by us, by the peer, or by the media path. One
    # that never connected is judged by who was waiting on whom.
    method Outcome {sid ifUnanswered} {
        set call [dict get $Calls $sid]
        if {[dict get $call answered_ts] ne ""} { return ended }
        return $ifUnanswered
    }

    # The XEP-0166 conditions that say a session broke rather than ended
    # (success, decline, busy, cancel, gone, expired): a peer that ends a
    # session with one of them failed, and the call fails here too, not
    # reads as hung up or unanswered.
    typevariable FAULTS {
        connectivity-error failed-application failed-transport general-error
        incompatible-parameters media-error security-error timeout
        unsupported-applications unsupported-transports
    }

    # A ring nobody here answered: the caller gave up (retracted), it rang
    # out (timeout) or it was turned away because a call was up (busy, and
    # it never rang). On the bus for the notify module, which alerts the
    # user by the chat's mute policy as it would for a message; <Ended>
    # and the chat's row say the rest. In the call tier, which has no notify
    # module, the client tells of it (client.tcl CallMissed). AT is when it
    # was missed, now for none.
    method NoteMissed {sid from video reason {at ""}} {
        if {$at eq ""} { set at [tacky::clock microseconds] }
        $client bus publish calls:<Missed> -sid $sid -from [jid bare $from] \
            -video $video -reason $reason -timestamp $at
    }

    # Nobody answers forever. Incoming, the caller usually retracts; if it
    # never does, the ring stops here and the call is missed. Outgoing, we
    # retract ourselves, which is what the peer's devices need to stop
    # ringing, and the call was unanswered.
    # $ms: what is left of a ring that started elsewhere (ObserveArchive).
    method ArmRingTimer {sid {ms ""}} {
        if {$ms eq ""} { set ms [$self RingMs] }
        set t [dict getdef $Calls $sid ring_timer ""]
        if {$t ne ""} { tacky::clock after cancel $t }
        dict set Calls $sid ring_timer \
            [tacky::clock after $ms [mymethod OnRingTimeout $sid]]
    }

    method RingMs {} {
        if {$RING_TIMEOUT_MS ne ""} { return $RING_TIMEOUT_MS }
        return [tacky_offer_timeout_ms $client]
    }

    # The same slot as the ring timer (Cleanup cancels it): once a call is
    # answered, the ring is over and the setup is what is timed.
    method ArmSetupTimer {sid {ms ""}} {
        if {$ms eq ""} { set ms $SETUP_TIMEOUT_MS }
        set t [dict get $Calls $sid ring_timer]
        if {$t ne ""} { tacky::clock after cancel $t }
        dict set Calls $sid ring_timer \
            [tacky::clock after $ms [mymethod OnSetupTimeout $sid]]
    }

    # A driver's own length of the ring of our call SID, which its peer is
    # rung by the offer itself (OnSetupTimeout): MS from now, where the
    # setup watch would give it SETUP_TIMEOUT_MS from our proceed.
    method DriverRing {sid ms} {
        if {![dict exists $Calls $sid]} return
        set call [dict get $Calls $sid]
        if {[dict get $call driver] eq "" || ![dict get $call initiator] || [dict get $call accepted]
                || [dict get $call state] ni {proceeded new connecting}} return
        $self ArmSetupTimer $sid $ms
    }

    # More options for the pc of a driver's call SID, as createPeer takes
    # them (a backend ignores what it does not know).
    method DriverPeerOptions {sid opts} {
        if {![dict exists $Calls $sid] || [dict get $Calls $sid driver] eq ""} return
        dict set Calls $sid pc_opts $opts
    }

    method OnSetupTimeout {sid} {
        if {![dict exists $Calls $sid]} return
        dict set Calls $sid ring_timer ""
        if {[dict get $Calls $sid state] ni {proceeded new connecting}} return
        # A Matrix callee is rung by the invite itself (the driver proceeds
        # our propose at once), so an invite nobody answered within the
        # setup watch is a ring that ran out, not a media path that failed:
        # unanswered, and the peer's devices told to stop ringing
        # (<expired/> is the driver's invite_timeout).
        set call [dict get $Calls $sid]
        if {[dict get $call driver] ne "" && [dict get $call initiator] && ![dict get $call accepted]} {
            $self SendTerminate $sid [dict get $call peer] expired
            if {![$self TeardownMedia $sid]} return
            $self Finish $sid unanswered "rang out"
            return
        }
        # Both of our devices proceeded and the caller took the other one
        # without a word to this one: nothing here failed, and no
        # session-terminate goes for a sid the caller holds with our other
        # device.
        if {![dict get $call initiator] && [dict getdef $call sibling_proceeded 0]
                && ![dict get $call jingle]} {
            if {![$self TeardownMedia $sid]} return
            $self Finish $sid other_device
            return
        }
        set why "no media path within [expr {$SETUP_TIMEOUT_MS / 1000}] s"
        if {[$self GiveBack $sid timeout connectivity-error]} {
            $self Finish $sid failed $why Failed
            return
        }
        $self FailCall $sid $why timeout
    }

    method OnRingTimeout {sid} {
        if {![dict exists $Calls $sid]} return
        set call [dict get $Calls $sid]
        dict set Calls $sid ring_timer ""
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
                set call [dict get $Calls $sid]
                $self SendJmi [dict get $call peer] $sid [$self BuildJmiMessage [dict get $call peer] retract $sid 0]
                $self Finish $sid unanswered "rang out"
            }
        }
    }

    tackymethod accept {args} {
        array set opts {-sid ""}
        array set opts $args
        if {![dict exists $Calls $opts(-sid)]} {
            error "accept: no such call $opts(-sid)"
        }
        if {[set why [$self Blocked]] ne ""} { error "accept: $why" }
        calls_require_media accept
        set call [dict get $Calls $opts(-sid)]
        set state [dict get $call state]
        # Answering is the user's choice, from whichever path (a host's
        # button, a notification's Answer, a headset or the car): a group or
        # voice call we are in goes first, so one microphone carries one
        # call (OneCall).
        if {$state eq "ringing" && [dict get $call group] eq ""} {
            $self OneCall "another call was answered"
            $self RetractCrossed [jid bare [dict get $call peer]]
        }
        if {$state eq "ringing" && [dict exists $call invite]} {
            # An XEP-0482 invite to a direct Jingle session: our <accept/>
            # with its <jingle sid/>, and its initiate comes as after a
            # proceed (OnInviteRing).
            $self AnswerInvite $opts(-sid) accept
            dict set Calls $opts(-sid) state proceeded
            $self ArmSetupTimer $opts(-sid)
            return
        }
        if {$state eq "ringing"} {
            # JMI: tell the caller we're picking up; flip to proceeded.
            # Media setup is deferred until session-initiate arrives.
            dict set Calls $opts(-sid) state proceeded
            $self SendOpening $opts(-sid) proceed
            $self ArmSetupTimer $opts(-sid)
            return
        }
        # If session-initiate already landed, HandleSessionInitiate did
        # all the work; nothing left to do here.
        return
    }

    # The account's live group calls left (groupcall LeaveAll: a Muji call's
    # farewell, a MatrixRTC or MUX voice call's <leave/> and LiveKit leave,
    # <Left> with REASON and <State> ended), before a one-to-one call is
    # answered or started. A client without groupcall (the call tier) has
    # none.
    method OneCall {reason} {
        if {![$client has groupcall]} return
        if {[catch {$client groupcall LeaveAll $reason} err]} {
            jlog warn "calls: the group calls were not left: $err"
        }
    }

    tackymethod reject {args} {
        array set opts {-sid "" -reason decline}
        array set opts $args
        if {![$self Standing $opts(-sid)]} return
        $self AnswerUnsaid $opts(-sid)
        set call [dict get $Calls $opts(-sid)]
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
        $self EndSession $opts(-sid) [dict get $call peer] $opts(-reason)
    }

    tackymethod hangup {args} {
        array set opts {-sid "" -reason success}
        array set opts $args
        if {![$self Standing $opts(-sid)]} return
        $self AnswerUnsaid $opts(-sid)
        set call [dict get $Calls $opts(-sid)]
        if {[dict get $call state] eq "proposed"} {
            $self RetractProposed $opts(-sid) [dict get $call peer]
            return
        }
        # A ring has no session to end.
        if {[dict get $call state] eq "ringing"} {
            $self reject -sid $opts(-sid) -reason $opts(-reason)
            return
        }
        $self EndSession $opts(-sid) [dict get $call peer] $opts(-reason)
    }

    # A call of theirs we took and whose session has not come: there is none to
    # terminate. The calling device is told <reject/>, as Conversations (2.19,
    # rejectCallFromProceed) and Dino have it, and <finish/>, for Monal takes no
    # <reject/> after a <proceed/>, and the other two do not know <finish/>.
    # 0 for any other call, and for one another device of ours took as well:
    # a <reject/> could end it there. Where that device's <proceed/> has not
    # reached us yet the <reject/> does go: Conversations and we heed it from
    # the device the caller went with alone, Dino from any of the account's.
    method GiveBack {sid reason finish} {
        set call [dict get $Calls $sid]
        if {[dict get $call initiator] || [dict get $call state] ne "proceeded" || [dict get $call jingle]
                || [dict get $call driver] ne "" || [dict get $call group] ne "" || [dict exists $call invite]
                || [dict getdef $call sibling_proceeded 0]} { return 0 }
        set peer [dict get $call peer]
        set why [expr {$reason in {busy timeout} ? $reason : "decline"}]
        $self SendJmi $peer $sid [$self BuildJmiMessage $peer reject $sid 0 0 $why]
        $self SendJmi $peer $sid [$self BuildJmiMessage $peer finish $sid 0 0 $finish]
        return 1
    }

    # End a session that reached Jingle: tell the peer, drop the media, and
    # report it gone. The peer first, here and wherever a call ends with a
    # session-terminate: closing the pc is a call into the media engine on
    # this thread (webrtc's Close waits on its own threads, the audio
    # device's stop among them), and the terminate written before it is the
    # stream's I/O thread's to send however long that takes.
    method EndSession {sid peer reason} {
        if {[$self GiveBack $sid $reason success]} {
            $self Finish $sid declined $reason
            return
        }
        $self SendTerminate $sid $peer $reason
        if {![$self TeardownMedia $sid]} return
        # Hung up before it connected: we gave up on a callee who had not
        # picked up, or turned away a caller we had already told to proceed.
        set ifUnanswered [expr {[dict get $Calls $sid initiator] ? "unanswered" : "declined"}]
        $self Finish $sid [$self Outcome $sid $ifUnanswered] $reason
    }

    # What calls run on: the media backend open, the one the embedder asked
    # for, whether the open one is the fallback and why the primary would
    # not initialise (`media status`), and every backend in the build
    # (`media backends`). A frontend that shows "calls on the fallback"
    # reads it here.
    # screen: set_video -source screen works here (since 1.2.0).
    # screen_with_camera (since 1.5.0, issue #101): in a call on an SFU
    # (MatrixRTC, a MUX voice channel) the screen is shared while the
    # camera is on and either is turned without the other. The page does
    # (it captures both itself, and adds and removes its screen's track);
    # a backend in this process does when the screen has a track of its
    # own beside the camera's (`screenTrack`); the host app's media, which
    # takes no track of ours mid-call, and a backend with one video sender
    # do not. In a Muji call the same holds where the backend also does it on
    # a call's own pc (ShareOwnTrack), leg by leg, a participant who takes one
    # video seeing the screen in the camera's place. With -sid it is said of
    # that one-to-one call: the peer has to take two as well ("Two videos").
    tackymethod status {args} {
        array set opts {-sid ""}
        array set opts $args
        if {$opts(-sid) ne "" && ![dict exists $Calls $opts(-sid)]} { error "status: no such call $opts(-sid)" }
        return [dict create media [::tacky::media status] \
            backends [::tacky::media backends] \
            screen [expr {[$self NativeBackend] && [::tacky::media capability screenCapture]}] \
            screen_with_camera [if {$opts(-sid) eq ""} { $self ScreenWithCamera } else { $self ScreenBeside $opts(-sid) }]]
    }

    method ScreenWithCamera {} {
        set b [::tacky::media backend]
        if {$b in {"" host} || ![::tacky::media capability renegotiate]} { return 0 }
        if {![$self NativeBackend]} { return 1 }
        expr {[::tacky::media capability screenCapture] && [::tacky::media capability screenTrack]}
    }

    # Every call in flight, one dict each, unordered. The only way to
    # learn a sid you did not see <Outgoing>/<Incoming> for, which is what
    # a client that restarted needs. Cleanup drops a session in the same
    # frame that ends it, so nothing terminal is ever in here. peer is
    # bare, as the events report it, even once proceed has latched a full
    # JID.
    tackymethod list {args} {
        set out {}
        dict for {sid call} $Calls {
            if {[dict get $call initiator]} {
                set direction outgoing
            } else {
                set direction incoming
            }
            lappend out [dict create \
                sid          $sid \
                peer         [jid bare [dict get $call peer]] \
                direction    $direction \
                state        [dict get $call state] \
                peer_ringing [dict get $call peer_ringing] \
                group        [dict get $call group] \
                video_local  [dict get $call video_local] \
                video_remote [dict get $call video_remote] \
                held         [dict get $call held] \
                audio_muted  [dict get $call audio_muted] \
                video_muted  [dict get $call video_muted] \
                peer_held    [dict get $call peer_held] \
                peer_audio_muted [dict get $call peer_audio_muted] \
                peer_video_muted [dict get $call peer_video_muted] \
                encryption   [dict get $call encryption] \
                omemo_trust  [dict get $call omemo_trust] \
                gateway      [dict get $call gateway] \
                sas_committed [dict get $call sas_committed] \
                screen       [expr {[dict get $call screen] || [dict get $call share]}] \
                screen_with_camera [$self ScreenBeside $sid] \
                {*}[$self CategoryField $sid $call] \
                {*}[ShownFields $call] \
                {*}[$self SasFields $call]]
        }
        return $out
    }

    # What <Active>, <VideoTrack> and <VideoPreview> told, for a host whose
    # screen is made anew in a call: CallRow.since, video_track and
    # video_preview, each only while there is one.
    proc ShownFields {call} {
        set out {}
        if {[dict get $call answered_ts] ne ""} { lappend out since [dict get $call answered_ts] }
        foreach {key up} {video_track vrecv video_preview vsend} {
            if {[dict get $call $up] && [dict get $call $key] ne ""} { lappend out $key [dict get $call $key] }
        }
        foreach key {screen_preview peer_screen} {
            if {[dict get $call $key] ne ""} { lappend out $key [dict get $call $key] }
        }
        set stream [lindex [dict get $call peer_screen_view] 1]
        if {[dict get $call peer_screen] ne "" && $stream ne ""} { lappend out peer_screen_track $stream }
        return $out
    }

    # Mute / unmute the local camera on a live video call. Video is
    # negotiated at start/answer; this only toggles capture.
    # history ?-limit N? ?-before TS?
    # Ended calls, newest first, as the message rows that log them (content
    # type `call`); -before pages back from a row's timestamp. What a call
    # history screen lists; the live ones are `list`.
    #
    # Rows the user removed from the list (`hide`) are left out, and the page
    # is topped up from further back so a hidden row does not shorten it.
    tackymethod history {args} {
        array set opts {-limit 50 -before ""}
        array set opts $args
        # The rows are the message store's, shut in the call tier.
        if {![$client has message]} {
            error "history: the call history is in the account's store, which is not open"
        }
        set hidden [$self HiddenCalls]
        if {[dict size $hidden] == 0} {
            return [$client message call_history -limit $opts(-limit) -before $opts(-before)]
        }
        set out {}
        set before $opts(-before)
        # Bounded: a long run of hidden rows ends the page short, not the loop never.
        for {set round 0} {$round < 10} {incr round} {
            set page [$client message call_history -limit $opts(-limit) -before $before]
            foreach row $page {
                if {![dict exists $hidden [HiddenKey $row]]} { lappend out $row }
            }
            if {[llength $out] >= $opts(-limit) || [llength $page] < $opts(-limit)} break
            set before [dict get [lindex $page end] timestamp]
        }
        return [lrange $out 0 [expr {$opts(-limit) - 1}]]
    }

    # hide -chat J -id ID
    # Take one ended call off the history list (the FFI app's swipe to
    # delete). The message row that logs it stays in the chat; the set lives
    # in the account's settings (`calls_hidden`), newest HiddenMax kept.
    typevariable HiddenMax 2000

    tackymethod hide {args} {
        set args [$client message RowArgs $args]
        set key "[jid norm [jid bare [dict get $args -chat]]]/[dict get $args -timestamp]"
        set keys [dict keys [$self HiddenCalls]]
        if {$key ni $keys} { lappend keys $key }
        if {[llength $keys] > $HiddenMax} {
            set keys [lrange $keys end-[expr {$HiddenMax - 1}] end]
        }
        $client setting set -key calls_hidden -value $keys
        return
    }

    # The hidden set as a dict (key -> 1), from the account's settings.
    method HiddenCalls {} {
        set out {}
        if {[catch {$client setting get -key calls_hidden} raw]} { return $out }
        foreach key $raw { dict set out $key 1 }
        return $out
    }

    proc HiddenKey {row} {
        return "[jid norm [jid bare [dict get $row chat_jid]]]/[dict get $row timestamp]"
    }

    # The camera on or off on a live video call: set_mute's video half,
    # so the peer hears of it too (a <mute/> for the video content, once
    # the session exists). On an audio call whose media backend is this
    # process's own (datachannel, webrtc: not the page's or the app's,
    # which renegotiate by themselves) the camera on adds a video content
    # (since 1.2.0): a video track on the live pc and a new offer,
    # which "Renegotiation" below turns into a content-add; <Renegotiated>
    # tells how it ended. Off stays the mute, as Conversations does it.
    #
    # -source screen|camera (since 1.2.0, an in-process backend
    # declaring screenCapture): what the camera on sends, the screen the
    # user picks (the desktop portal) or the camera, on the same video
    # content; no -source keeps the one it has. -on 0 ends a share whatever
    # -source says (since 1.5.0; before, only with -source camera): the
    # screen is released (the portal session ends) and the camera left off,
    # and the next on without a -source is the camera. The content's
    # category is set_screen_share's to say, but for a share ended here with
    # no -source camera. A screen that ends by itself (the picker
    # cancelled, the share stopped from the system) mutes our video, says
    # <ScreenShare> for us with -enabled 0 and a <Warning>; the next camera
    # on is the camera. A share given up for a camera that does not open
    # ends the same way (CameraLost).
    tackymethod set_video {args} {
        array set opts {-sid "" -on 1 -source "" -parent_window ""}
        array set opts $args
        set sid $opts(-sid)
        set source $opts(-source)
        if {$source ni {"" camera screen}} { error "set_video: -source must be camera or screen" }
        if {$source eq "screen"} {
            if {![$self NativeBackend]} {
                error "set_video: -source screen is for an in-process media backend; the host shares its own screen"
            }
            if {![::tacky::media capability screenCapture]} {
                error "set_video: this media backend captures no screen"
            }
        }
        if {![dict exists $Calls $sid]} return
        # No media yet: the camera's word is kept for when it comes
        # (AttachVideoSender), as a group call's later leg needs (H2).
        if {[dict get $Calls $sid pc] eq -1} {
            $self SetMuted $sid video [expr {$opts(-on) ? 0 : 1}]
            return
        }
        # The screen has a track of its own here ("Two videos"): the camera
        # is turned alone.
        if {[dict get $Calls $sid share] && $source eq "screen"} {
            if {!$opts(-on)} { $self ScreenStop $sid }
            return
        }
        if {!$opts(-on)} { dict set Calls $sid video_due "" }
        if {$source eq "screen" && $opts(-on)} { $self ScreenParent [dict get $Calls $sid pc] $opts(-parent_window) }
        if {$opts(-on) && [$self NativeVideoOn $sid $source]} return
        if {!$opts(-on)} {
            # Off first, so the source switched to below starts muted: a
            # screen given up for the camera is released (its stream and
            # portal session closed), not kept muted until the next on.
            $self SetMuted $sid video 1
            if {![dict exists $Calls $sid]} return
            if {![$self NativeBackend]} return
            if {$source ne "camera"} {
                if {[dict get $Calls $sid vsource] eq "screen"} { $self EndShare $sid }
                return
            }
            $self SwitchSource $sid camera
            return
        }
        if {[$self NativeBackend]} {
            # The screen lost: the camera comes back unless the screen is asked for.
            if {$source eq "" && [dict get $Calls $sid vsource] eq "lost"} { set source camera }
            if {$source ne ""} { $self SwitchSource $sid $source }
            # A backend that said at once that nothing opened (CameraLost,
            # ScreenLost): the video stays off.
            if {![dict exists $Calls $sid] || [dict get $Calls $sid vsource] eq "lost"} return
        }
        $self SetMuted $sid video 0
        if {[dict exists $Calls $sid]} { $self NativeCameraUp $sid }
        return
    }

    # The window the screen picker comes up over: the host's
    # handle for xdg-desktop-portal's ScreenCast.Start (`wayland:<xdg-foreign
    # handle>`, `x11:<XID in hex>`), told to the media backend before the
    # screen is asked for; "" leaves the picker unparented. A backend that
    # has no portal takes nothing.
    method ScreenParent {pc window} {
        if {[catch {::tacky::media setScreenParent $pc -window $window} err]} {
            jlog debug "the screen picker's parent window not set: $err"
        }
    }

    # The sender's source becomes $source; with no sender yet it is what
    # the one attached later sends (AttachVideoSender).
    method SwitchSource {sid source} {
        if {[dict get $Calls $sid vsource] eq $source} return
        dict set Calls $sid vsource $source
        if {![dict get $Calls $sid vsend]} return
        ::tacky::media setVideoDevice [dict get $Calls $sid pc] -id [$self VideoDeviceId $sid]
    }

    # Our share of the screen over, our video off: the sender goes back to
    # the camera, muted, which releases the screen, and a content marked a
    # screen is marked the camera's again.
    method EndShare {sid} {
        $self SetMuted $sid video 1
        if {![dict exists $Calls $sid]} return
        $self SwitchSource $sid camera
        if {![dict exists $Calls $sid] || ![dict get $Calls $sid screen]} return
        if {![dict get $Calls $sid jingle] || ![llength [$self ContentsOf $sid video]]} return
        $self set_screen_share -sid $sid -enabled 0
    }

    # The device the call's sender opens: the screen, or the preferred camera.
    method VideoDeviceId {sid} {
        if {[dict get $Calls $sid vsource] eq "screen"} { return screen }
        set camId ""
        catch {set camId [[$client cget -owner] video get_preferred_camera]}
        return $camId
    }

    # The backends whose pcs live in this process: set_video drives their
    # renegotiation itself.
    method NativeBackend {} {
        expr {[::tacky::media backend] in {datachannel webrtc}}
    }

    # set_video -on 1 on a native backend's call with no video content: one
    # is added (1), or the call cannot take one and <Renegotiated> says so
    # (1); 0 for a call that has video already, or another backend.
    method NativeVideoOn {sid {source ""}} {
        if {![$self NativeBackend] || ![dict get $Calls $sid jingle]} { return 0 }
        if {[llength [$self ContentsOf $sid video]]} { return 0 }
        # Our offer is on its way already (its localDescription to come).
        if {[dict get $Calls $sid vsend]} { return 1 }
        set why [$self RenegBlocked $sid]
        # The screen's own exchange under way: the camera right after it.
        if {$why ne "" && [$self TwoVideoPeer $sid] && [$self RenegBusy $sid]} {
            dict set Calls $sid video_due [if {$source eq ""} {string cat camera} else {string cat $source}]
            return 1
        }
        if {$why ne ""} {
            jlog inform "call $sid: no video added: $why"
            $self Renegotiated $sid -rejected 1 -reason $why
            return 1
        }
        set pc [dict get $Calls $sid pc]
        set track $VIDEO_MID-[incr VideoSeq]
        dict set Calls $sid video_muted 0
        dict set Calls $sid vsource [if {$source eq ""} {string cat camera} else {string cat $source}]
        # Never on the line of the peer's screen; said only for a host of two
        # videos, any other has libwebrtc's way as before.
        ::tacky::media addTrack $pc $track -kind video -direction sendrecv \
            {*}[if {[::tacky::media capability twoVideos]} { list -own-line 1 }]
        if {![dict exists $Calls $sid]} { return 1 }
        $self AttachVideoSender $sid $track
        if {![dict exists $Calls $sid]} { return 1 }
        dict set Calls $sid offering [$self TwoVideoPeer $sid]
        ::tacky::media setLocalDescription $pc -type offer
        return 1
    }

    # The camera of a video content the peer added, answered with it off
    # (PeerRenegotiationAnswer), comes up once we may send on it.
    method NativeCameraUp {sid} {
        if {![$self NativeBackend] || ![::tacky::media capability renegotiate]} return
        set call [dict get $Calls $sid]
        if {[dict get $call pc] eq -1} return
        if {[dict get $call vsend] || ![llength [$self ContentsOf $sid video]]} return
        if {![$self MaySend $sid video]} return
        set track [dict get $call vtrack]
        if {$track eq -1} { set track $VIDEO_MID }
        $self AttachVideoSender $sid $track
    }

    # =====================================================================
    # Hold and mute (XEP-0167 §7, session-info)
    # =====================================================================
    # set_hold puts the call on hold: we stop sending and stop listening,
    # and the peer is told <hold/> (<unhold/> after). set_mute stops
    # sending one medium, or both when -media is left out, and the peer is
    # told <mute/> naming the contents of that medium (no name: all of
    # them), <unmute/> after. Locally the mic and the speaker go to zero
    # gain and the camera stops, where the backend owns its devices; the
    # host and remote backends' hosts mute their own tracks. The peer's
    # own hold and mute arrive as <PeerState> and are in `list`.
    typevariable NS_RTP_INFO urn:xmpp:jingle:apps:rtp:info:1

    tackymethod set_hold {args} {
        array set opts {-sid "" -on 1}
        array set opts $args
        set sid [$self SessionFor set_hold $opts(-sid)]
        set on [expr {$opts(-on) ? 1 : 0}]
        if {[dict get $Calls $sid held] == $on} return
        dict set Calls $sid held $on
        $self ApplyLocalMedia $sid
        $self SendSessionInfo $sid [list [j [expr {$on ? "hold" : "unhold"}] -ns $NS_RTP_INFO]]
        return
    }

    tackymethod set_mute {args} {
        array set opts {-sid "" -on 1 -media ""}
        array set opts $args
        set sid [$self SessionFor set_mute $opts(-sid)]
        if {$opts(-media) ni {"" audio video}} {
            error "set_mute: -media must be audio or video"
        }
        if {$opts(-media) ne "" && [llength [$self ContentsOf $sid $opts(-media)]] == 0} {
            error "set_mute: call $sid has no $opts(-media)"
        }
        set medias [expr {$opts(-media) eq "" ? {audio video} : [list $opts(-media)]}]
        # An unnamed mute would say the screen beside them is muted too.
        set named [expr {$opts(-media) ne "" || [dict get $Calls $sid share]}]
        foreach media $medias {
            $self SetMuted $sid $media [expr {$opts(-on) ? 1 : 0}] [expr {!$named}]
        }
        if {!$named} {
            # One unnamed <mute/> covers every content (XEP-0167 §7).
            $self SendSessionInfo $sid [list [j [expr {$opts(-on) ? "mute" : "unmute"}] \
                -ns $NS_RTP_INFO -creator initiator]]
        }
        return
    }

    # The call a hold or mute is for: it must exist and have a session on
    # the wire to send session-info in.
    method SessionFor {verb sid} {
        if {![dict exists $Calls $sid]} { error "$verb: no such call $sid" }
        if {![dict get $Calls $sid jingle]} { error "$verb: call $sid has no session yet" }
        return $sid
    }

    # Mute or unmute one medium: the flag, the backend, and -- unless the
    # caller sends one unnamed element for both -- a <mute/> or <unmute/>
    # per content of that medium.
    method SetMuted {sid media on {quiet 0}} {
        set key ${media}_muted
        if {[dict get $Calls $sid $key] == $on} return
        dict set Calls $sid $key $on
        $self ApplyLocalMedia $sid
        if {$media eq "video" && !$on} { $self NativeCameraUp $sid }
        if {$quiet} return
        $self TellMute $sid $media
    }

    # The peer told a medium's mute as it stands, a <mute/> or <unmute/>
    # per content of it; nothing while the session is not on the wire.
    method TellMute {sid media} {
        if {![dict exists $Calls $sid] || ![dict get $Calls $sid jingle]} return
        set tag [expr {[dict get $Calls $sid ${media}_muted] ? "mute" : "unmute"}]
        set payload {}
        foreach {name creator} [$self ContentsOf $sid $media] {
            lappend payload [j $tag -ns $NS_RTP_INFO -creator $creator -name $name]
        }
        if {[llength $payload]} { $self SendSessionInfo $sid $payload }
    }

    # A group-call leg's mute (groupcall set_mute): set_mute
    # of one medium, but also on a leg whose session is not on the wire
    # yet, whose media then starts silent (AttachMedia). 1 when the peer
    # could be told, 0 when the caller is to TellMute once it can.
    method MuteLeg {sid media on} {
        if {![dict exists $Calls $sid]} { return 1 }
        $self SetMuted $sid $media [expr {$on ? 1 : 0}]
        return [dict get $Calls $sid jingle]
    }

    # name creator ... of the session's contents of $media, not removed; a
    # screen beside the camera ("Two videos") is no such content.
    method ContentsOf {sid media} {
        set out {}
        dict for {name content} [dict get $Calls $sid contents] {
            if {[dict get $content media] ne $media || [dict get $content removed]
                    || [dict getdef $content screen ""] ne ""} continue
            lappend out $name [dict get $content creator]
        }
        return $out
    }

    method SendSessionInfo {sid payload} {
        set jingle [j jingle -ns urn:xmpp:jingle:1 {
            foreach p $payload { j #as-is $p }
        }]
        dict set jingle attrs action session-info
        dict set jingle attrs sid $sid
        $self SendJingle $sid $jingle
    }

    # Hot-swap mic / speaker for a live call. Empty id = system default.
    # A backend with nothing attached yet ignores it; one that refuses the
    # device answers with an error event, which OnMediaError turns into a
    # <Warning>.
    tackymethod set_devices {args} {
        array set opts {-sid "" -input __unset__ -output __unset__}
        array set opts $args
        if {![dict exists $Calls $opts(-sid)]} return
        set pc [dict get $Calls $opts(-sid) pc]
        if {$pc eq -1} return
        if {![::tacky::media capability audioDevices]} return
        if {$opts(-input) ne "__unset__"} {
            ::tacky::media setAudioDevice $pc -kind capture -id $opts(-input)
        }
        if {$opts(-output) ne "__unset__"} {
            ::tacky::media setAudioDevice $pc -kind playback -id $opts(-output)
        }
        return
    }

    # Hook called by the global `video` module after the preferred
    # camera changes - hot-swap the camera on every live video call.
    tackymethod apply_preferred_camera {args} {
        array set opts {-id ""}
        array set opts $args
        if {![::tacky::media capability videoDevice]} return
        foreach sid [dict keys $Calls] {
            if {![dict get $Calls $sid vsend]} continue
            # A call sharing its screen keeps it.
            if {[dict get $Calls $sid vsource] ne "camera"} continue
            ::tacky::media setVideoDevice [dict get $Calls $sid pc] -id $opts(-id)
        }
        return
    }

    # Hook called by the global `audio` module after the preferred
    # device changes — hot-swap every live call on this client.
    tackymethod apply_preferred_device {args} {
        array set opts {-kind "" -id ""}
        array set opts $args
        set flag [expr {$opts(-kind) eq "capture" ? "-input" : "-output"}]
        foreach sid [dict keys $Calls] {
            $self set_devices -sid $sid $flag $opts(-id)
        }
        return
    }

    # Hook called by the global `audio` module after the volume changes —
    # hot-swap every live call on this client. Values in [0.0, 1.0]. A call
    # with no audio attached yet is a no-op in the backend; a value the
    # backend rejects surfaces as <Warning> and the call keeps running.
    tackymethod apply_volume {args} {
        array set opts {-kind "" -volume ""}
        array set opts $args
        if {![::tacky::media capability audioVolume]} return
        foreach sid [dict keys $Calls] {
            set pc [dict get $Calls $sid pc]
            if {$pc eq -1} continue
            # A side held or muted stays silent; it gets the new gain when
            # it comes back (ApplyLocalMedia reads the preference then).
            if {$opts(-kind) eq "capture" ? ![$self MaySend $sid audio] : ![$self MayHear $sid audio]} continue
            ::tacky::media setAudioVolume $pc \
                -kind $opts(-kind) -volume $opts(-volume)
        }
        return
    }

    # =========================================================================
    # The page's reports (remote backend)
    # =========================================================================

    tackymethod local_description {args} {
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

    tackymethod local_candidate {args} {
        array set opts {-sid "" -candidate "" -mid ""}
        array set opts $args
        set pc [$self RemotePc $opts(-sid)]
        if {$pc eq ""} return
        ::tacky::media::remote::event $pc iceCandidate \
            candidate $opts(-candidate) mid $opts(-mid)
        return
    }

    tackymethod media_state {args} {
        array set opts {-sid "" -state ""}
        array set opts $args
        set pc [$self RemotePc $opts(-sid)]
        if {$pc eq ""} return
        ::tacky::media::remote::event $pc connectionState state $opts(-state)
        return
    }

    tackymethod media_failed {args} {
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
    tackymethod media_track {args} {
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
    tackymethod audio_level {args} {
        array set opts {-sid "" -local -1 -remote -1}
        array set opts $args
        set pc [$self RemotePc $opts(-sid)]
        if {$pc eq ""} return
        ::tacky::media::remote::event $pc audioLevel \
            local $opts(-local) remote $opts(-remote)
        return
    }

    # A call's audio levels now (tacky::media audioLevel of its pc), for
    # groupcall's speaking indicator: {local L remote L}, -1 unknown.
    method AudioLevel {sid} {
        if {![dict exists $Calls $sid]} { return {local -1 remote -1} }
        set pc [dict get $Calls $sid pc]
        if {$pc eq -1} { return {local -1 remote -1} }
        ::tacky::media audioLevel $pc
    }

    # stats -sid S (since 1.3.0): what the media engine knows of a call's
    # pc now, for a host's quality bars and statistics: CallStats. A local
    # reading, nothing on the wire. A field the backend does not measure is
    # left out rather than guessed: the native backends' tacky_media_stats
    # (webrtc fills them all; datachannel the candidate pair and state, no
    # RTP counter, level, loss, jitter or round trip), the host app's and
    # the page's only the audio levels they report (audio_level). A call
    # with no pc yet (ringing, proposed) answers its sid, backend and state.
    tackymethod stats {args} {
        array set opts {-sid ""}
        array set opts $args
        if {![dict exists $Calls $opts(-sid)]} { error "stats: no such call $opts(-sid)" }
        set sid $opts(-sid)
        set call [dict get $Calls $sid]
        set out [dict create sid $sid backend [::tacky::media backend] state [dict get $call state]]
        set pc [dict get $call pc]
        if {$pc eq -1} { return $out }
        set st [::tacky::media stats $pc]
        # The binding's name -> ours, a count (-1 not kept) or a measure.
        foreach {from to kind} {
            connectionState      connection           text
            rtpPacketsSent       packets_sent         count
            rtpPacketsReceived   packets_received     count
            rtpBytesSent         bytes_sent           count
            rtpBytesReceived     bytes_received       count
            rtpPacketsLost       packets_lost         count
            rtpRemotePacketsLost remote_packets_lost  count
            audioLevelSent       audio_level_sent     level
            audioLevelReceived   audio_level_received level
            jitterMs             jitter_ms            measure
            rttMs                rtt_ms               measure
            videoFramesSent      video_frames_sent    count
            videoFramesReceived  video_frames_received count
            localAddress         local_address        text
            remoteAddress        remote_address       text
        } {
            if {![dict exists $st $from]} continue
            set v [dict get $st $from]
            switch -- $kind {
                text    { if {$v eq ""} continue }
                count   { if {![string is wide -strict $v] || $v < 0} continue }
                level   {
                    if {![string is double -strict $v] || $v < 0} continue
                    set v [expr {min(1.0, double($v))}]
                }
                measure {
                    if {![string is double -strict $v] || $v < 0} continue
                    set v [expr {double($v)}]
                }
            }
            dict set out $to $v
        }
        # The peer's video as decoded now, while there is any.
        if {[dict getdef $st videoWidthReceived 0] > 0 && [dict getdef $st videoHeightReceived 0] > 0} {
            dict set out video_width [dict get $st videoWidthReceived]
            dict set out video_height [dict get $st videoHeightReceived]
            dict set out video_fps [expr {double([dict getdef $st videoFpsReceived 0])}]
        }
        # The selected pair, from the candidates' SDP form: host, srflx,
        # prflx or relay, and the transport (udp, tcp).
        foreach side {local remote} {
            set c [dict getdef $st ${side}Candidate ""]
            if {[regexp {\mtyp\s+(host|srflx|prflx|relay)\M} $c -> type]} {
                dict set out ${side}_candidate_type $type
            }
            if {$side eq "local" && [regexp -nocase {^(?:a=)?candidate:\S+\s+\d+\s+(udp|tcp)\M} $c -> proto]} {
                dict set out transport [string tolower $proto]
            }
        }
        return $out
    }

    # The data channel's three reports (JINGLE-FT.md §2.3): a file transfer's
    # pc reports through here too, since the page knows a pc by its sid.
    tackymethod data_state {args} {
        array set opts {-sid "" -state ""}
        array set opts $args
        set pc [$self RemotePc $opts(-sid)]
        if {$pc eq ""} return
        ::tacky::media::remote::event $pc dataState state $opts(-state)
        return
    }

    tackymethod data_message {args} {
        array set opts {-sid "" -b64 ""}
        array set opts $args
        set pc [$self RemotePc $opts(-sid)]
        if {$pc eq ""} return
        ::tacky::media::remote::event $pc dataMessage b64 $opts(-b64)
        return
    }

    tackymethod data_low {args} {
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
    tackymethod frame_state {args} {
        array set opts {-sid "" -track "" -participant "" -state ""}
        array set opts $args
        if {[::tacky::media backend] ne "remote"} return
        ::tacky::media::remote::frame_report $opts(-sid) $opts(-track) \
            $opts(-participant) $opts(-state)
        return
    }

    # The pc a page's report is for, or "" when it does not count: no such
    # call, no pc asked for yet, or a backend that is not the page's.
    method RemotePc {sid} {
        if {[::tacky::media backend] ne "remote"} { return "" }
        if {![dict exists $Calls $sid]} {
            # A file transfer's pc reports through these same four methods
            # (the page knows a pc by its sid alone); jinglefile.tcl holds
            # those sids, matrixrtc.tcl a MatrixRTC call's two and
            # muxvoice.tcl a voice channel's two. The call tier has none of them.
            set pc ""
            if {[$client has jinglefile]} { set pc [$client jinglefile RemotePc $sid] }
            if {$pc eq "" && [$client has matrixrtc]} { set pc [$client matrixrtc RemotePc $sid] }
            if {$pc eq "" && [$client has muxvoice]} { set pc [$client muxvoice RemotePc $sid] }
            return $pc
        }
        set pc [dict get $Calls $sid pc]
        if {$pc eq -1} { return "" }
        return $pc
    }

    # =========================================================================
    # PC + media plumbing
    # =========================================================================

    # Create a fresh pc and bind its events to this sid. Caller side then
    # adds tracks and attaches media; callee side drives
    # setRemoteDescription and attaches from the `track` events.
    # The pc is the call's only once createPeer took it: a backend that
    # refuses it (an ICE URL it cannot parse) raises, and the call is then
    # failed by its caller with no pc of its own to close.
    method CreatePc {sid iceServers} {
        set pc $self/$sid
        # A second pc of a call (a direct start given up, then a proceed) has
        # a name of its own: what the first still has queued is not its.
        if {[dict get $Calls $sid direct_try]} { append pc "#[dict get $Calls $sid direct_try]" }
        # -sid, -emit and -video are for the remote backend, whose events
        # go out on this client's `calls` module under the call's sid; the
        # others ignore them (media.tcl, createPeer).
        # A group-call leg also names its room and participant, which the
        # page and the app use to share one capture between a room's legs.
        set group {}
        if {[dict get $Calls $sid group] ne ""} {
            set group [list -room [dict get $Calls $sid group] \
                -participant [dict get $Calls $sid peer]]
        }
        ::tacky::media createPeer $pc \
            -command [mymethod OnMediaEvent $sid] -ice-servers $iceServers \
            -relay-only [dict getdef $Calls $sid relay_only 0] \
            -sid $sid -emit [list $client emit calls] \
            -video [dict get $Calls $sid video_local] {*}$group \
            {*}[dict getdef $Calls $sid pc_opts {}] \
            {*}[expr {[dict get $Calls $sid sas_cert] ne ""
                ? [list -certificate [dict get $Calls $sid sas_cert]] : ""}]
        dict set Calls $sid pc $pc
        $self AskTwoVideos $sid
        return $pc
    }

    # Attach the mic + speaker to a track. The persisted
    # audio_input_device / audio_output_device settings pin specific
    # endpoints; a backend that cannot open one falls back to its default
    # and says so with deviceFallback, so a stale setting - a device that
    # went away, or an id stored against another backend - can't brick
    # every call.
    method AttachMedia {sid track} {
        set backend [$client cget -owner]
        dict set Calls $sid track $track
        # A call held or muted before its media came up starts silent.
        set inVol [expr {[$self MaySend $sid audio] ? [$backend audio get_volume -kind capture] : 0.0}]
        set outVol [expr {[$self MayHear $sid audio] ? [$backend audio get_volume -kind playback] : 0.0}]
        ::tacky::media attachAudio [dict get $Calls $sid pc] $track \
            -input         [$backend audio get_preferred_device -kind capture] \
            -output        [$backend audio get_preferred_device -kind playback] \
            -input-volume  $inVol \
            -output-volume $outVol
    }

    # Camera -> the peer, plus a self-view: the backend answers with a
    # preview videoChannel, which OnVideoChannel turns into <VideoPreview>.
    method AttachVideoSender {sid track} {
        if {[dict get $Calls $sid vsend]} return
        if {[dict get $Calls $sid vsource] eq "lost"} { dict set Calls $sid vsource camera }
        set camId [$self VideoDeviceId $sid]
        dict set Calls $sid vsend 1
        dict set Calls $sid video_preview ""
        ::tacky::media attachVideoSender [dict get $Calls $sid pc] $track \
            -device-id $camId
        # The camera muted (or the call held) before it came up stays off.
        if {[dict exists $Calls $sid] && ![$self MaySend $sid video]} {
            ::tacky::media setVideoEnabled [dict get $Calls $sid pc] -on 0
        }
    }

    # The peer's camera -> a frame channel. The backend answers with an
    # incoming videoChannel, which OnVideoChannel turns into <VideoTrack>.
    method AttachVideoReceiver {sid track} {
        if {[dict get $Calls $sid vrecv]} return
        dict set Calls $sid vtrack $track
        dict set Calls $sid vrecv 1
        dict set Calls $sid video_track ""
        ::tacky::media attachVideoReceiver [dict get $Calls $sid pc] $track
    }

    # Turn a backend video channel descriptor into calls-event -flag args.
    # A frame stream is named; a host-rendered channel just carries its id.
    method VideoEventArgs {ch} {
        set out {}
        foreach key {name id} {
            if {[dict exists $ch $key]} {
                lappend out -$key [dict get $ch $key]
            }
        }
        return $out
    }

    # Free media + pc for one call. The backend owns the ordering its own
    # handles need; all this decides is whether the video half was ever up,
    # since <VideoEnded> is owed only then. Whether the call still stands: a
    # host may end it inside that event, and then nothing is left to end: the
    # outcome is the host's.
    method TeardownMedia {sid} {
        if {![dict exists $Calls $sid]} { return 0 }
        set call [dict get $Calls $sid]
        set hadVideo [expr {[dict get $call vsend] || [dict get $call vrecv]}]
        if {[dict get $call pc] ne -1} {
            ::tacky::media closePeer [dict get $call pc]
        }
        dict set Calls $sid pc     -1
        dict set Calls $sid track  -1
        dict set Calls $sid vtrack -1
        dict set Calls $sid vsend  0
        dict set Calls $sid vrecv  0
        foreach key {share_track share_name screen_preview peer_screen peer_screen_track} {
            dict set Calls $sid $key ""
        }
        dict set Calls $sid share 0
        if {$hadVideo} {
            $client emit calls <VideoEnded> -sid $sid -mid $VIDEO_MID
        }
        dict exists $Calls $sid
    }

    # =========================================================================
    # tacky::media events (async, delivered on the Tcl main thread)
    # =========================================================================

    # One sink per call; $sid was bound at createPeer. A call torn down
    # while the backend still had events queued is gone from Calls, and the
    # check here is what every handler below relies on to assume it is not.
    method OnMediaEvent {sid ev} {
        if {![dict exists $Calls $sid]} return
        # SDP is logged where it is sent.
        if {[dict get $ev type] ne "localDescription"} {
            jlog debug "media event (sid=$sid): [dict remove $ev pc]"
        }
        # A relay-only pc's (ice_relay_only): whatever its backend gathered
        # beside the relays never reaches the peer.
        set relay [dict getdef $Calls $sid relay_only 0]
        switch -- [dict get $ev type] {
            localDescription {
                set sdp [dict get $ev sdp]
                if {$relay} { set sdp [extdisco_relay_sdp $sdp] }
                $self OnLocalDescription $sid $sdp [dict get $ev sdpType]
            }
            iceCandidate {
                set cand [dict get $ev candidate]
                if {$relay && [set cand [extdisco_relay_candidate $cand]] eq ""} {
                    jlog debug "call $sid: a candidate that is no relay's dropped (ice_relay_only)"
                    return
                }
                $self OnLocalCandidate $sid $cand [dict get $ev mid]
            }
            connectionState { $self OnPcState $sid [dict get $ev state] }
            gatheringState  { $self OnGatheringState $sid [dict get $ev state] }
            track           { $self OnTrack $sid $ev }
            videoChannel    { $self OnVideoChannel $sid $ev }
            deviceFallback  { $self OnDeviceFallback $sid $ev }
            deviceLost      { $self OnDeviceLost $sid $ev }
            error           { $self OnMediaError $sid $ev }
        }
    }

    # Fires once per setLocalDescription, and on the responder once more
    # when an `autoAnswer` backend generates the answer inside
    # setRemoteDescription. The SDP here has no candidates yet — those
    # arrive asynchronously and are trickled separately.
    method OnLocalDescription {sid sdp sdpType} {
        set call [dict get $Calls $sid]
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
        if {[::tacky::media capability sdpSanitize]} {
            regsub -all -line {^a=extmap(-allow-mixed)?.*\n}      $sdp "" sdp
            regsub -all -line {^a=rtcp-fb:[^ ]+ transport-cc.*\n} $sdp "" sdp
        }

        jlog debug "SDP $sdpType to [dict get $call peer] (sid=$sid)\n$sdp"
        set prevSdp [dict get $call local_sdp]
        dict set Calls $sid local_sdp $sdp

        # A renegotiation ("Renegotiation" below): the host's answer to the
        # peer's content-add or content-remove, or its own offer once the
        # session stands. A second answer of the callee's with none under
        # way is no second session-accept.
        set reneg [dict get $call reneg]
        if {$sdpType eq "answer" && $reneg ne "" && [dict get $reneg by] eq "peer"} {
            $self PeerRenegotiationAnswer $sid $sdp
            return
        }
        if {$sdpType eq "offer"} { dict set Calls $sid offering 0 }
        if {$sdpType eq "offer" && [dict get $call restarting] == 0 && [$self Established $sid]} {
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
        dict set Calls $sid local_ice [calls_ice_credentials $jingle]
        # Our own restart's offer (RestartIce): its credentials go out, and
        # the peer's that come back are the answer (FollowIceRestart).
        if {[dict get $call restarting] == 2 && $sdpType eq "offer"} {
            dict set Calls $sid restarting 3
            $self SendIceCredentials $sid
            return
        }
        # The answer to a peer's ICE restart: its new credentials go out
        # in a transport-info; the session itself is not renegotiated.
        if {[dict get $call restarting] == 1 && $sdpType eq "answer"} {
            dict set Calls $sid restarting 0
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
            dict set Calls $sid dtls_local [lindex $ownFps 0]
            dict set Calls $sid dtls_local_all $ownFps
            $self UpdateSecurity $sid
        }

        if {$sdpType eq "offer"} {
            dict set Calls $sid jingle 1
            $self NoteContents $sid $jingle
            dict set jingle attrs action session-initiate
            dict set jingle attrs sid $sid
            dict set jingle attrs initiator $me
            if {[dict get $call group] ne ""} {
                # XEP-0272: a session of a Muji conference says which.
                dict set jingle children [linsert [dict get $jingle children] 0 \
                    [j muji -ns urn:xmpp:jingle:muji:0 -room [dict get $call group]]]
            }
            # Our SAS nonce, committed to in the propose, revealed now the
            # callee's is in (the file header, "The SAS commitment").
            set call [dict get $Calls $sid]
            if {[dict get $call sas_nonce] ne "" && [dict get $call sas_peer_nonce] ne ""} {
                dict lappend jingle children \
                    [j reveal -ns $NS_SAS_COMMIT -body [dict get $call sas_nonce]]
            }
        } elseif {$sdpType eq "answer"} {
            dict set jingle attrs action session-accept
            dict set jingle attrs sid $sid
            dict set jingle attrs responder $me
            dict set Calls $sid answered 1
            $self RenegSettled $sid
            if {[regexp -line {^a=setup:(active|passive)} $sdp -> role]} {
                dict set Calls $sid our_setup $role
            }
        } else {
            return
        }
        $self ShipDescription $sid $jingle $sdpType $KEY_WAIT_STEPS
    }

    # Send the session-initiate or session-accept, sealing its fingerprints
    # first when this call is OMEMO-verified. The peer's keys are usually in
    # hand -- WarmOmemo asked for them when the device was announced -- but
    # an encrypt can still say not ready, in which case the description
    # waits a step and tries again. A call whose keys never come fails
    # closed rather than go out with a fingerprint the server could swap.
    method ShipDescription {sid jingle sdpType tries {cb ""}} {
        if {![dict exists $Calls $sid]} return
        set call [dict get $Calls $sid]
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
            set anyMode [expr {[dict get $call group] ne ""}]
            if {[catch {$self SealFingerprints $jingle $peer $anyMode} sealed err]} {
                if {[dict get $err -errorcode] eq "TACKY_OMEMO_NOT_READY" && $tries > 0} {
                    tacky::clock after $KEY_WAIT_STEP_MS \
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
            # an encrypt leaves out a device not to be encrypted to (one
            # undecided beside a verified one, a declined one): sent anyway,
            # the call would fail on the peer's side alone (BUG_84). A key
            # not in yet is waited for as a not-ready encrypt is.
            set dev [dict get $call omemo_device]
            if {$dev ni [jingle_sealed_rids $sealed]} {
                set trust [$client omemo trustOf $peer $dev]
                if {$trust eq "" && $tries > 0} {
                    tacky::clock after $KEY_WAIT_STEP_MS \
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

    # =========================================================================
    # OMEMO-verified DTLS (see the file header)
    # =========================================================================

    # Our device id for a JMI message to $peer, or "" when there is nothing
    # to announce: no ratchet, no identity yet, an identity not on our
    # published device list yet, or OMEMO switched off for this chat. An
    # announced device obliges the peer to seal for it (WantsOmemo), and
    # one the peer's fetch of our list does not name fails its call closed.
    method OwnOmemoDevice {peer} {
        # The call tier has no OMEMO (the file header, "The call tier"):
        # announcing nothing is what makes the peer send in the clear.
        if {![$client has omemo]} { return "" }
        if {![$client omemo usable [jid bare $peer]]} { return "" }
        set dev [$client omemo listed_device_id]
        return [expr {$dev == 0 ? "" : $dev}]
    }

    # The two messages that open a call, our <propose/> and our <proceed/>,
    # name our OMEMO device (OwnOmemoDevice), and a fresh stream has our list
    # still to read, a first sign-in our device still to put on it: gone
    # without it, the peer sealed nothing for us, or got from us an answer it
    # had to refuse, and the call ended for want of a seal. So one asked for
    # in that moment waits for the list, OWN_LIST_WAIT_MS of a stream that is
    # up at most, and then goes with what is known (`unlisted`, for the
    # reason told if the call ends by it: OpenFingerprints). A server that
    # never lists us (no PEP) is waited for once a stream.
    #
    # Nothing of such a call is on the wire: a new stream does not end it
    # (OnFreshStream), hung up it is declined as the ring it is to everybody
    # else (AnswerUnsaid) or, a call of ours, gone without a word
    # (RetractProposed), and another device of ours may still take it.
    typevariable OWN_LIST_WAIT_MS 5000
    typevariable OWN_LIST_POLL_MS 50
    # sid -> {propose|proceed UNTIL TIMER}
    variable Unsaid [dict create]
    variable ListGivenUp 0

    method SendOpening {sid action} {
        set call [dict get $Calls $sid]
        if {[dict get $call driver] eq "" && !$ListGivenUp && [$client has omemo]
                && [$client omemo awaitsListing] && [$client omemo usable [jid bare [dict get $call peer]]]} {
            $self AwaitListing $sid $action
        } else {
            $self WriteOpening $sid $action
        }
    }

    method AwaitListing {sid action {until ""}} {
        $self DropUnsaid $sid
        if {$until eq ""} { set until [expr {[tacky::clock milliseconds] + $OWN_LIST_WAIT_MS}] }
        dict set Unsaid $sid [list $action $until \
            [tacky::clock after $OWN_LIST_POLL_MS [mymethod LookForListing $sid]]]
    }

    method LookForListing {sid} {
        if {![dict exists $Unsaid $sid]} return
        lassign [dict get $Unsaid $sid] action until
        if {![catch {$client conn state} state] && $state ne "connected"} {
            # Said once a stream is up again.
            $self AwaitListing $sid $action
        } elseif {[$client omemo awaitsListing] && [tacky::clock milliseconds] < $until} {
            $self AwaitListing $sid $action $until
        } else {
            $self SayOpening $sid
        }
    }

    method WriteOpening {sid action} {
        set peer [dict get $Calls $sid peer]
        if {$action eq "propose"} {
            $self SendJmi $peer $sid \
                [$self BuildJmiMessage $peer propose $sid 1 [dict get $Calls $sid video_local]]
            $self ArmDirectStart $sid
        } else {
            $self SendJmi $peer $sid [$self BuildJmiMessage $peer proceed $sid 0]
        }
    }

    # What $sid opens with goes now, unless the call went on without it.
    method SayOpening {sid} {
        set action [$self DropUnsaid $sid]
        if {$action eq "" || ![dict exists $Calls $sid] || [dict get $Calls $sid state] ne
                [expr {$action eq "propose" ? "proposed" : "proceeded"}]} return
        if {[$client omemo awaitsListing]} {
            set ListGivenUp 1
            dict set Calls $sid unlisted 1
        }
        $self WriteOpening $sid $action
    }

    # Our list may be read (omemo:<SelfReady>).
    method SayOpenings {args} {
        if {![dict size $Unsaid] || [$client omemo awaitsListing]} return
        foreach sid [dict keys $Unsaid] { $self SayOpening $sid }
    }

    # $sid waits no more: what it waited to say, "" for one that did not wait.
    method DropUnsaid {sid} {
        if {![dict exists $Unsaid $sid]} { return "" }
        lassign [dict get $Unsaid $sid] action - timer
        tacky::clock after cancel $timer
        dict unset Unsaid $sid
        return $action
    }

    # Call $sid, whose <proceed/> was never sent, is ended by the user or
    # taken by another device of ours: it rings, for all anybody knows, and
    # ends as one that does.
    method AnswerUnsaid {sid} {
        if {[lindex [dict getdef $Unsaid $sid {}] 0] ne "proceed"} return
        $self DropUnsaid $sid
        if {[dict get $Calls $sid state] eq "proceeded"} { dict set Calls $sid state ringing }
    }

    # Whether this call's descriptions are sealed: the peer announced a
    # device, and OMEMO is not switched off for the chat on our side. The
    # announcement outranks the chat's default (omemo usableAnnounced): a
    # peer whose device list the server withholds would otherwise make the
    # chat's default plaintext, and the call with it.
    method WantsOmemo {sid} {
        if {![$client has omemo]} { return 0 }
        set call [dict get $Calls $sid]
        # A group-call leg: both ends announced a device, which is all
        # (the file header, "Group-call legs").
        if {[dict get $call group] ne ""} {
            return [expr {[dict get $call omemo_device] ne ""}]
        }
        return [expr {[dict get $call omemo_device] ne ""
                      && [$client omemo usableAnnounced [jid bare [dict get $call peer]]]}]
    }

    # -- The SAS commitment (the file header) ------------------------------

    # A DTLS certificate made now for call $sid, before its pc, so that its
    # fingerprint can be bound in the JMI first (the backend's
    # `certificate` capability; the native ones): 1 when it was, 0 when
    # this backend cannot, or the call is a group leg, a Matrix call or a
    # gateway's, which take no commitment.
    method SasCertificate {sid} {
        set call [dict get $Calls $sid]
        if {[dict get $call group] ne "" || [dict get $call driver] ne ""} { return 0 }
        if {[dict get $call sas_cert] ne ""} { return 1 }
        if {[catch {::tacky::media capability certificate} has] || !$has} { return 0 }
        if {[catch {::tacky::media generateCertificate} cert]} {
            jlog warn "call $sid: no certificate made ahead, the SAS is the older one: $cert"
            return 0
        }
        dict set Calls $sid sas_cert [dict get $cert pem]
        dict set Calls $sid sas_cert_fp [calls_fp_normalise [dict get $cert fingerprint]]
        return 1
    }

    # The elements our JMI $action of call $sid carries for it: the
    # caller's propose its commitment, SHA-256 over a fresh nonce and the
    # fingerprint of the certificate made for the call; the callee's
    # proceed, when the propose carried one, its own nonce and the
    # fingerprint of its certificate, both fixed before it learns the
    # caller's nonce. None where no certificate could be made ahead.
    method SasJmiElements {action sid} {
        if {$action ni {propose proceed} || ![dict exists $Calls $sid]} { return {} }
        if {$action eq "proceed" && [dict get $Calls $sid sas_peer_commit] eq ""} { return {} }
        if {![$self SasCertificate $sid]} { return {} }
        if {[dict get $Calls $sid sas_nonce] eq ""} {
            dict set Calls $sid sas_nonce [calls_sas_nonce]
        }
        set call [dict get $Calls $sid]
        if {$action eq "propose"} {
            return [list [j commit -ns $NS_SAS_COMMIT -hash sha-256 \
                -body [calls_sas_commitment [dict get $call sas_nonce] [dict get $call sas_cert_fp]]]]
        }
        return [list [j nonce -ns $NS_SAS_COMMIT -body [dict get $call sas_nonce]] \
            [j fingerprint -ns $NS_SAS_COMMIT -hash sha-256 -body [calls_fp_colons [dict get $call sas_cert_fp]]]]
    }

    # The callee: the commitment in the caller's propose, when well formed.
    method NoteSasCommit {sid child} {
        set c [xsearch $child commit -ns $NS_SAS_COMMIT -get node]
        if {$c eq "" || [xsearch $c -get @hash] ne "sha-256"} return
        set h [string tolower [string trim [xsearch $c -get body]]]
        if {![regexp {^[0-9a-f]{64}$} $h]} return
        dict set Calls $sid sas_peer_commit $h
    }

    # The caller: the callee's nonce and bound fingerprint in its proceed,
    # answering our commitment. From here the SAS is the committed one, and
    # the callee's description must carry exactly that fingerprint.
    method NoteSasNonce {sid child} {
        if {[dict get $Calls $sid sas_nonce] eq ""} return
        set n [string tolower [string trim [xsearch $child nonce -ns $NS_SAS_COMMIT -get body]]]
        set f [xsearch $child fingerprint -ns $NS_SAS_COMMIT -get node]
        if {![regexp {^[0-9a-f]{64}$} $n] || $f eq "" || [xsearch $f -get @hash] ne "sha-256"} return
        set fp [calls_fp_normalise [xsearch $f -get body]]
        if {[string length $fp] != 64} return
        dict set Calls $sid sas_peer_nonce $n
        dict set Calls $sid sas_peer_fp $fp
        dict set Calls $sid sas_committed 1
    }

    # The binding checked against a description of the peer's, once its
    # fingerprints are in the clear (OpenFingerprints): the caller's revealed
    # nonce and its fingerprint against its commitment (the callee, at the
    # session-initiate), or the callee's fingerprint against the one its
    # proceed bound (the caller, at the session-accept). "" when all is well
    # or nothing was bound, else why the call fails closed.
    method CheckSasBinding {sid jingle} {
        set call [dict get $Calls $sid]
        set fps [lsort -unique [lmap fp [calls_fingerprints $jingle] { calls_fp_normalise $fp }]]
        if {[dict get $call initiator]} {
            if {[dict get $call sas_peer_fp] eq "" || ![llength $fps]} { return "" }
            if {$fps ne [list [dict get $call sas_peer_fp]]} {
                return "the peer's DTLS fingerprint is not the one its proceed bound"
            }
            return ""
        }
        if {[dict get $call sas_peer_commit] eq "" || [dict get $call sas_nonce] eq ""
                || [dict get $call sas_committed]} { return "" }
        set n [string tolower [string trim [xsearch $jingle reveal -ns $NS_SAS_COMMIT -get body]]]
        if {$n eq ""} { return "the caller committed to a SAS nonce and did not reveal it" }
        if {![regexp {^[0-9a-f]{64}$} $n] || [llength $fps] != 1
                || [calls_sas_commitment $n [lindex $fps 0]] ne [dict get $call sas_peer_commit]} {
            return "the caller's SAS nonce and DTLS fingerprint do not match its commitment"
        }
        dict set Calls $sid sas_peer_nonce $n
        dict set Calls $sid sas_committed 1
        return ""
    }

    # Our own description's fingerprints against the certificate bound for
    # the call: a backend that did not use it would have us show a SAS over
    # a fingerprint the peer was never promised. "" or why.
    method CheckOwnBinding {sid fps} {
        set bound [dict get $Calls $sid sas_cert_fp]
        if {$bound eq "" || ![dict get $Calls $sid sas_committed]} { return "" }
        set mine [lsort -unique [lmap fp $fps { calls_fp_normalise $fp }]]
        if {$mine ne [list $bound]} { return "our DTLS fingerprint is not the one bound for the call" }
        return ""
    }

    # Peers a 1:1 call of ours was sealed with (OpenFingerprints): kept in
    # the account's store where there is one (not on the call tier), and
    # for the session here.
    method NoteSealed {bare} {
        set bare [jid norm $bare]
        dict set SealedPeers $bare 1
        catch {
            [$client store] commit [list [::tacky::core::storage::op_module_put_text \
                [$client account_id] calls_sealed [list $bare] 1]]
        }
    }

    method SealedBefore {bare} {
        set bare [jid norm $bare]
        if {[dict exists $SealedPeers $bare]} { return 1 }
        set v ""
        catch {set v [[$client store] module_get_text [$client account_id] calls_sealed [list $bare]]}
        return [expr {$v ne ""}]
    }

    # The <device/> a peer's JMI child carries, or "".
    method AnnouncedDevice {child} {
        set dev [xsearch $child device -ns $NS_OMEMO_DTLS -get @id]
        if {![::tacky::xmpp::isint $dev] || $dev <= 0} { return "" }
        return $dev
    }

    # The peer announced a device: remember it and start fetching its keys
    # now, during the ringing, so the description finds them in the cache.
    # Without OMEMO (the call tier) there is nothing to seal for it, and
    # our <proceed/> announcing no device tells the peer not to seal either.
    method NoteAnnouncedDevice {sid child} {
        if {![$client has omemo]} return
        set dev [$self AnnouncedDevice $child]
        if {$dev eq ""} return
        dict set Calls $sid omemo_device $dev
        set peer [jid bare [dict get $Calls $sid peer]]
        if {[$client omemo usableAnnounced $peer]} {
            $client omemo prepare_chat -jid $peer
        }
    }

    # Whether the group-call leg $sid, just failed, failed closed on its
    # seal (SealFailed): 1 once, 0 otherwise. groupcall asks it on the leg's
    # <Failed> and does not dial such a leg again (its header, "Sealed
    # legs").
    method TakeSealFailure {sid} {
        if {![dict exists $SealFailed $sid]} { return 0 }
        dict unset SealFailed $sid
        return 1
    }

    # A group-call leg's participant announced device $dev in its room
    # presence and we announced ours there (groupcall decided both, "" when
    # either did not): the leg is sealed, and the participant's keys are
    # fetched now, as NoteAnnouncedDevice does for a JMI announcement.
    method NoteLegDevice {sid dev} {
        if {![$client has omemo] || ![dict exists $Calls $sid]} return
        if {![::tacky::xmpp::isint $dev] || $dev <= 0} return
        dict set Calls $sid omemo_device $dev
        $client omemo prepare_chat -jid [jid bare [dict get $Calls $sid peer]]
    }

    # Every DTLS fingerprint in a jingle node, sealed for $peer: the
    # plaintext <fingerprint xmlns=dtls:0> becomes one in the draft's
    # namespace with the same hash and setup, holding an OMEMO <encrypted/>
    # whose payload is the fingerprint text. Raises TACKY_OMEMO_NOT_READY or
    # TACKY_OMEMO_TERMINAL exactly as `omemo encrypt` does.
    method SealFingerprints {jingle peer {anyMode 0}} {
        set encrypt [expr {$anyMode ? [list $client omemo encryptAnyMode $peer] : ""}]
        return [jingle_seal_fingerprints $client $jingle $peer $encrypt]
    }

    # The inverse, on a session-initiate or session-accept from the peer. A
    # transport carrying the draft's <fingerprint/> and no plaintext one is
    # opened with the peer's OMEMO session and the plaintext is put back
    # where jinglesdp reads it, so the media backend verifies the DTLS
    # handshake against a value the server never saw. One carrying both is
    # taken as plaintext only from a peer that announced no device; from one
    # that did, the plaintext beside the seal is what a server rewriting the
    # stanza would add, and the call fails closed. Returns {ok $jingle} or
    # {failed $reason ?heal?} (jingle_open_transport); a verification lands
    # on the call dict and goes out as <Encryption>.
    method OpenFingerprints {sid jingle from} {
        set sealedAny [jingle_has_sealed_fingerprint $jingle]
        if {[jingle_has_doubled_fingerprint $jingle] && [dict exists $Calls $sid]
                && [$self WantsOmemo $sid]} {
            return [list failed "a DTLS fingerprint came both plain and sealed"]
        }
        # The call tier (the file header): the OMEMO identity and sessions
        # that open a seal are in the store that is shut. A fingerprint that
        # came only sealed fails the call closed, as one that will not open
        # does; one beside its plaintext is read as the plaintext, as from
        # any peer we announced no device to.
        if {![$client has omemo] && [jingle_has_sealed_only_fingerprint $jingle]} {
            return [list failed "cannot open a sealed DTLS fingerprint without the message store"]
        }
        set opened [jingle_open_fingerprints $client $jingle [jid bare $from]]
        if {[lindex $opened 0] eq "failed"} { return $opened }
        lassign $opened - jingle verified
        # A peer that announced a device in JMI seals its fingerprint for
        # us, as we seal ours for it (ShipDescription): a description
        # carrying none sealed at all is one the server may have
        # rewritten, and the call fails closed rather than verify DTLS
        # against it, as one carrying both did above.
        if {$verified eq "" && !$sealedAny && [dict exists $Calls $sid]
                && [$self WantsOmemo $sid]
                && [dict get $Calls $sid group] eq ""} {
            if {[dict getdef [dict get $Calls $sid] unlisted 0]} {
                return [list failed "the server did not answer for our own OMEMO device list, so the call could not be encrypted"]
            }
            return [list failed "the peer announced an OMEMO device but sent its DTLS fingerprint unsealed"]
        }
        # A group call's leg goes unencrypted only on the user's say (the
        # owner's ruling of 2026-11-30): its first fingerprint, plaintext
        # (the participant announced an OMEMO device and sent it unsealed,
        # Dino 0.5 with no session with ours; or one of us announced none),
        # fails the leg closed unless groupcall's -allow_clear let it, after
        # the host asked; then it is taken and said so: encryption `clear`
        # on the leg, a <Warning>, and the call marked unencrypted.
        if {$verified eq "" && [dict exists $Calls $sid]
                && [dict get $Calls $sid group] ne ""
                && [dict getdef [dict get $Calls $sid] encryption ""] ni {omemo clear}
                && [llength [calls_fingerprints $jingle]]} {
            set group [dict get $Calls $sid group]
            set why [expr {[$self WantsOmemo $sid]
                ? "the peer announced an OMEMO device but sent its DTLS fingerprint unsealed"
                : "the leg cannot be encrypted: no OMEMO device of both of us in the call"}]
            if {![$client has groupcall]
                    || [catch {$client groupcall AllowsClear $group $sid} ok] || !$ok} {
                return [list failed $why]
            }
            dict set Calls $sid encryption clear
            $client emit calls <Encryption> -sid $sid -encryption clear \
                -device "" -fingerprint "" -trust ""
            $client emit calls <Warning> -sid $sid -reason "unencrypted: $why"
            catch {$client groupcall MarkUnencrypted $group \
                "a participant's leg is unencrypted: their client cannot encrypt the call with ours"}
        }
        # A peer that sealed a call with us before, now announcing no
        # device and sending in the clear: a server on the way can strip
        # the JMI <device/> and so the seal with it (the audit of
        # 2026-12-07, E5). The peer's client may simply have lost OMEMO,
        # so the call goes on, but not silently.
        if {$verified eq "" && !$sealedAny && [dict exists $Calls $sid]
                && [dict get $Calls $sid group] eq ""
                && [dict get $Calls $sid omemo_device] eq ""
                && [llength [calls_fingerprints $jingle]]
                && [$self SealedBefore [jid bare $from]]} {
            $client emit calls <Warning> -sid $sid -reason "unsealed: [jid bare $from] sealed its calls with us before and announced no OMEMO device this time (a server on the way may have removed it); compare the SAS"
        }
        if {$verified ne ""} {
            lassign $verified dev fp trust
            if {[dict exists $Calls $sid] && [dict get $Calls $sid group] eq ""} {
                $self NoteSealed [jid bare $from]
            }
            dict set Calls $sid encryption omemo
            dict set Calls $sid omemo_device $dev
            dict set Calls $sid omemo_fingerprint $fp
            dict set Calls $sid omemo_trust $trust
            $client emit calls <Encryption> -sid $sid -encryption omemo \
                -device $dev -fingerprint $fp -trust $trust
        }
        # The peer's half of the SAS, plaintext or just opened. One a
        # transport-info gave first (XEP-0320) is already on the dict and
        # may already stand in a <Security>: a description naming another
        # fails the call closed, as a transport-info naming another after
        # the description does (TakeTransportFingerprint), so no order of
        # the two gets the backend verifying DTLS against a value the SAS
        # the host shows was not computed from. The same one again is
        # nothing new.
        # What the peer bound for the SAS (the file header, "The SAS
        # commitment"), before its fingerprint counts.
        if {[dict exists $Calls $sid]} {
            set why [$self CheckSasBinding $sid $jingle]
            if {$why ne ""} { return [list failed $why] }
        }
        set peerFps [calls_fingerprints $jingle]
        if {[llength $peerFps] && [dict exists $Calls $sid]} {
            set peerFp [lindex $peerFps 0]
            set known [dict get $Calls $sid dtls_remote]
            if {$known ne "" && [string toupper $peerFp] ne [string toupper $known]} {
                return [list failed "the peer's DTLS fingerprint in the description differs from the one its transport-info gave"]
            }
            set why [$self NoteRemoteFingerprints $sid $peerFps]
            if {$why ne ""} { return [list failed $why] }
            dict set Calls $sid dtls_remote $peerFp
            $self UpdateSecurity $sid
        }
        return [list ok $jingle]
    }

    # Once both fingerprints are known the SAS is fixed for the call, and
    # <Security> tells the hosts everything the badge and the emoji need in
    # one event. Emitted once: the second fingerprint arrives with the
    # OMEMO verdict already on the dict (OpenFingerprints sets it first),
    # a description is not renegotiated mid-call, and a later description
    # or transport-info naming a fingerprint other than the one on the
    # dict fails the call rather than moving the SAS.
    method UpdateSecurity {sid} {
        if {![dict exists $Calls $sid]} return
        set call [dict get $Calls $sid]
        if {[dict get $call dtls_local] eq "" || [dict get $call dtls_remote] eq ""
                || [llength [dict get $call sas]] > 0} return
        if {[dict get $call sas_committed]} {
            set sas [calls_sas_committed [list [dict get $call sas_nonce] [dict get $call sas_peer_nonce]] \
                [dict get $call dtls_local_all] [dict get $call dtls_remote_all]]
        } else {
            set sas [calls_sas_from [dict get $call dtls_local_all] [dict get $call dtls_remote_all]]
        }
        dict set Calls $sid sas $sas
        $self EmitSecurity $sid
    }

    # The peer's fingerprints $fps (a description's or a transport-info's,
    # in the clear) joined to the ones the call knows, for the SAS: one
    # not among them before the SAS is fixed counts, one after it would be
    # a key the seven on the screen do not cover, and is the reason the
    # call fails closed ("" when nothing is wrong).
    method NoteRemoteFingerprints {sid fps} {
        set all [dict get $Calls $sid dtls_remote_all]
        set seen [lmap fp $all { calls_fp_normalise $fp }]
        set grew 0
        foreach fp $fps {
            set n [calls_fp_normalise $fp]
            if {$n eq "" || $n in $seen} continue
            lappend seen $n
            lappend all $fp
            set grew 1
        }
        if {$grew && [llength [dict get $Calls $sid sas]] > 0} {
            return "a DTLS fingerprint came after the SAS was fixed"
        }
        dict set Calls $sid dtls_remote_all $all
        return ""
    }

    method EmitSecurity {sid} {
        set call [dict get $Calls $sid]
        set fields {}
        foreach {k v} [$self SasFields $call] { lappend fields -$k $v }
        $client emit calls <Security> -sid $sid \
            -encryption [dict get $call encryption] \
            -device [dict get $call omemo_device] \
            -fingerprint [dict get $call omemo_fingerprint] \
            -trust [dict get $call omemo_trust] \
            {*}$fields -gateway [dict getdef $call gateway ""] \
            -dtls_local [dict get $call dtls_local] -dtls_remote [dict get $call dtls_remote] \
            -sas_committed [dict get $call sas_committed]
    }

    # The call's SAS as <Security> and `list` carry it: sas, sas_emoji,
    # sas_names. A gateway's (file header, "A gateway's SAS") once taken:
    # its emoji, no indices, no names.
    method SasFields {call} {
        set ext [dict getdef $call sas_gateway {}]
        if {[llength $ext]} {
            return [list sas {} sas_emoji $ext sas_names [lrepeat [llength $ext] ""]]
        }
        # A gateway's user whose network's emoji have not come: none. Ours
        # cover only the leg to the gateway, which nobody on the other
        # network can compare.
        # Nor while nobody has said whether the peer is one: emoji that match
        # on a call that is not end to end would say what is not so.
        if {[dict getdef $call gateway ""] ne "" || ![$self GatewayTold $call]} {
            return [list sas {} sas_emoji {} sas_names {}]
        }
        set sas [dict get $call sas]
        return [list sas $sas sas_emoji [calls_sas_emoji $sas] sas_names [calls_sas_names $sas]]
    }

    # A gateway's SAS in a session-info: acknowledged when well formed (1
    # to 8 <emoji/>, each 1 to 16 characters), taken once the peer's domain
    # is known to be a gateway, and only the first per call.
    method HandleGatewaySas {stanza sas sid} {
        set emoji [xsearch $sas emoji -gather body]
        if {[llength $emoji] < 1 || [llength $emoji] > 8} {
            $self IqError $stanza bad-request
            return
        }
        foreach e $emoji {
            if {[string length $e] < 1 || [string length $e] > 16} {
                $self IqError $stanza bad-request
                return
            }
        }
        $self AckIq $stanza
        set domain [jid domain [dict get $Calls $sid peer]]
        if {[dict exists $GatewayDomain $domain]} {
            $self TakeGatewaySas $sid $emoji [expr {[dict get $GatewayDomain $domain] ne ""}]
            return
        }
        # Kept until the domain has said what it is (GatewayAsked).
        dict set Calls $sid sas_offered $emoji
        $self LearnGateway $sid
    }

    method TakeGatewaySas {sid emoji gw} {
        if {![dict exists $Calls $sid]} return
        if {!$gw} {
            jlog inform "call $sid: a gateway SAS from a peer that is not a gateway, ignored"
            return
        }
        if {[llength [dict getdef [dict get $Calls $sid] sas_gateway {}]]} return
        jlog inform "call $sid: the gateway's SAS taken ([llength $emoji] emoji)"
        dict set Calls $sid sas_gateway $emoji
        $self EmitSecurity $sid
    }

    # Whether it is known if the call's peer is a gateway's user. A driver's
    # call ends its media at the peer, whatever carried the words.
    method GatewayTold {call} {
        expr {[dict get $call driver] ne ""
            || [dict exists $GatewayDomain [jid domain [dict get $call peer]]]}
    }

    # Whether the call's peer is a gateway's user (its domain's disco#info
    # names an identity of category gateway), asked as the call is made, a
    # group call's leg too and in either tier, and kept per domain in
    # GatewayDomain: such a call shows no SAS of ours (SasFields), the
    # gateway's network's emoji in its place.
    method LearnGateway {sid} {
        set domain [jid domain [dict get $Calls $sid peer]]
        if {$domain eq ""} return
        if {[dict exists $GatewayDomain $domain]} {
            $self NoteGateway $sid [dict get $GatewayDomain $domain]
            return
        }
        if {[dict exists $Calls $sid gateway_asked]} return
        dict set Calls $sid gateway_asked 1
        if {[catch {::tacky::disco::ask $client $domain [mymethod GatewayAsked $sid $domain] \
                -fresh [dict exists $GatewayUntold $domain]} err]} {
            jlog debug "call $sid: $domain not asked whether it is a gateway: $err"
            if {[dict exists $Calls $sid]} { dict unset Calls $sid gateway_asked }
        }
    }

    method GatewayAsked {sid domain stanza} {
        if {[dict exists $Calls $sid]} { dict unset Calls $sid gateway_asked }
        if {[xsearch $stanza -get @type] ne "result"} {
            # A refusal is the domain's answer. A timeout is none, nor is
            # an error said in its name (its server cannot be reached: type
            # cancel too): the call goes on with no emoji, and the next one
            # asks again, whatever disco keeps.
            if {![calls_domain_refused $stanza]} {
                dict set GatewayUntold $domain 1
                return
            }
            set gw ""
        } else {
            set ids {}
            foreach i [xsearch $stanza query -ns http://jabber.org/protocol/disco#info identity -gather node] {
                lappend ids [dict create category [xsearch $i -get @category] type [xsearch $i -get @type]]
            }
            set gw [calls_gateway_type $ids]
        }
        dict set GatewayDomain $domain $gw
        dict unset GatewayUntold $domain
        $self NoteGateway $sid $gw
        if {[dict exists $Calls $sid sas_offered]} {
            set emoji [dict get $Calls $sid sas_offered]
            dict unset Calls $sid sas_offered
            $self TakeGatewaySas $sid $emoji [expr {$gw ne ""}]
        }
    }

    # The call's peer is a gateway of $gwtype, or, "", an account of its own:
    # a <Security> already out is told again, with the SAS there is to show.
    method NoteGateway {sid gwtype} {
        if {![dict exists $Calls $sid]} return
        # A Matrix call's media ends at the Matrix user, not at the gateway.
        if {[dict get $Calls $sid driver] ne ""} return
        if {$gwtype ne ""} {
            if {[dict get $Calls $sid gateway] eq $gwtype} return
            jlog inform "call $sid: the peer is a $gwtype gateway's user"
            dict set Calls $sid gateway $gwtype
        }
        if {[llength [dict get $Calls $sid sas]] > 0 || [llength [dict getdef [dict get $Calls $sid] sas_gateway {}]]} {
            $self EmitSecurity $sid
        }
    }

    # A call this side cannot continue: say so, drop the media, and tell the
    # peer with the reason that names the fault.
    # $seal 0: a security-error that is no seal failure for groupcall (a
    # sealed fingerprint our broken OMEMO session could not open, which the
    # decrypt sets healing): the leg is dialled again (TakeSealFailure).
    method FailCall {sid reason {jingleReason general-error} {text ""} {seal 1}} {
        set call [dict get $Calls $sid]
        if {$jingleReason eq "security-error" && $seal && [dict get $call group] ne ""} {
            dict set SealFailed $sid 1
        }
        $self SendTerminate $sid [dict get $call peer] $jingleReason $text
        if {![$self TeardownMedia $sid]} return
        $self Finish $sid failed $reason Failed
    }

    # Trickle a single ICE candidate to the peer. The API carries the SDP
    # attribute form ("candidate:foo bar baz..."); we strip the
    # "candidate:" prefix so jinglesdp::BuildCandidate sees the same
    # shape it parses out of SDP. An empty mid falls back to the bundle
    # group's audio MID.
    method OnLocalCandidate {sid cand mid} {
        set call [dict get $Calls $sid]
        set me [$client cget -jid]
        set isInitiator [dict get $call initiator]

        set value $cand
        if {[string match "candidate:*" $value]} {
            set value [string range $value 10 end]
        }
        if {$mid eq ""} { set mid $MID }

        set candNode [::jinglesdp::BuildCandidate $value]
        if {$candNode eq ""} return

        # A candidate for RTCP's own component (a backend that multiplexes
        # RTCP only where the peer does, rtcp_mux_policy negotiate): the
        # caller holds them until the peer's answer says whether it
        # multiplexes, and sends them only if it does not, so a peer that
        # does is never handed a component it has no use for.
        # ReleaseRtcpCandidates lets them go.
        if {$isInitiator && [xsearch $candNode -get @component] ne "1"} {
            switch -- [dict getdef $call remote_rtcp_mux ""] {
                "" {
                    set held [dict getdef $call held_rtcp {}]
                    lappend held [list $cand $mid]
                    dict set Calls $sid held_rtcp $held
                    return
                }
                1 { return }
            }
        }

        # The content's credentials, or the first content's under BUNDLE
        # (one transport for all); none before our description exists.
        set ice [dict get $call local_ice]
        set cred {}
        if {[dict exists $ice $mid]} {
            set cred [dict get $ice $mid]
        } elseif {[dict size $ice]} {
            set cred [lindex [dict values $ice] 0]
        }
        set tOpts {}
        if {[llength $cred] == 2} {
            set tOpts [list -ufrag [lindex $cred 0] -pwd [lindex $cred 1]]
        }
        set jingle [j jingle -ns urn:xmpp:jingle:1 {
            j content -creator initiator -name $mid {
                j transport -ns urn:xmpp:jingle:transports:ice-udp:1 {*}$tOpts {
                    j #as-is $candNode
                }
            }
        }]
        dict set jingle attrs action transport-info
        dict set jingle attrs sid $sid
        if {$isInitiator} {
            dict set jingle attrs initiator $me
        } else {
            dict set jingle attrs responder $me
        }
        $self SendJingle $sid $jingle
    }

    # Informational only — kept for visibility / future logging hooks. No
    # wire effect; the SDP ships from OnLocalDescription and candidates
    # trickle via OnLocalCandidate.
    method OnGatheringState {sid state} {
        # A Matrix peer is told when no more candidates come (the VoIP
        # module's end-of-candidates); Jingle has no word for it.
        if {$state eq "complete" && [dict exists $Calls $sid] && [dict get $Calls $sid driver] ne ""} {
            catch {{*}[$self DriverOf $sid] GatheringDone $sid}
        }
        return
    }

    # An error after the peer's session-accept, our own timeout for a peer that
    # never answered the initiate among them, ends nothing: the call is on.
    method OnInitiateAck {sid stanza} {
        if {[xsearch $stanza -get @type] eq "error"} {
            if {[dict exists $Calls $sid] && [dict get $Calls $sid accepted]} {
                jlog inform "call $sid: an error to our session-initiate after its session-accept ignored"
                return
            }
            if {![$self TeardownMedia $sid]} return
            $self Finish $sid failed "session-initiate rejected" Failed
        }
    }

    method OnAcceptAck {sid stanza} {
        if {[xsearch $stanza -get @type] eq "error" && [dict exists $Calls $sid]} {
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
        if {![dict exists $Calls $sid]} return
        dict set Calls $sid media_up [expr {$state eq "connected"}]
        # ICE lost consent. The backend recovers or moves on to failed by
        # itself, so warn if it lasts (DISCONNECT_GRACE_MS) and leave the
        # call running. Any other state, or the call ending, takes the
        # warning back before it is said.
        if {$state eq "disconnected"} {
            if {![dict exists $Calls $sid disconnect_timer]} {
                dict set Calls $sid disconnect_timer \
                    [tacky::clock after $DISCONNECT_GRACE_MS [mymethod WarnInterrupted $sid]]
            }
            return
        }
        $self CancelInterrupted $sid
        # A failed path the caller restarts (or a restart still waiting) is
        # not the end of the call yet, and the call keeps its state.
        if {$state eq "failed" && [$self RestartIce $sid]} return
        set mapped [$self MapPcState $state]
        if {$mapped eq ""} return
        # A direct start's pc before anybody answered: the call is still
        # proposed, and rings out or is retracted as such.
        if {$mapped in {new connecting} && [dict get $Calls $sid direct] == 1} return
        set was [dict get $Calls $sid state]
        dict set Calls $sid state $mapped
        switch -- $mapped {
            new        -
            connecting { return }
            active     {
                # The setup is over, and its watch: a path that breaks later
                # has its own (NoteInterrupted, ArmRestartWait).
                set t [dict get $Calls $sid ring_timer]
                if {$t ne ""} {
                    tacky::clock after cancel $t
                    dict set Calls $sid ring_timer ""
                }
                # Back up: on the new credentials, or on the old path by
                # itself. A restart of ours still waiting for the peer's
                # answer is let finish: a path that came back by itself in
                # the middle of an outage (a late check answered) is no
                # sign the outage is over, and the answer, once it comes,
                # is what puts the call on a path that works; its wait
                # (RestartTimedOut) leaves a call whose media is up alone.
                if {[dict get $Calls $sid restarting] == 0} { $self CancelRestartWait $sid }
                dict set Calls $sid ice_restarts 0
                # The first time only: a reconnect after an ICE restart
                # keeps the stamp, so the host's timer runs from the start.
                if {[dict get $Calls $sid answered_ts] eq ""} {
                    dict set Calls $sid answered_ts [tacky::clock microseconds]
                }
                # Back after an interruption: active once media flows.
                if {[$self AwaitMedia $sid]} {
                    dict set Calls $sid state connecting
                    return
                }
                # Told once: a path that flapped back before any <Warning>
                # changes nothing the host was told (the G06 gate's
                # <Active> in the middle of an outage, 2 s before its
                # Warning).
                if {$was eq "active" && ![dict getdef $Calls $sid warned 0]} return
                dict unset Calls $sid warned
                $client emit calls <Active> -sid $sid \
                    -since [dict get $Calls $sid answered_ts]
            }
            ended      {
                # The peer is told in Jingle too, as on a fatal media error:
                # Finish's JMI <finish/> alone leaves a peer that ends sessions
                # only on session-terminate (another.im's Android app) in the
                # call, its video frozen.
                set call [dict get $Calls $sid]
                if {[dict get $call jingle]} {
                    $self SendTerminate $sid [dict get $call peer] success
                }
                if {![$self TeardownMedia $sid]} return
                # The media path closed under us before it ever connected:
                # that is a failure, whatever the backend calls it.
                $self Finish $sid [$self Outcome $sid failed] "media path closed"
            }
            failed     { $self MediaFailed $sid }
        }
    }

    method MediaFailed {sid {why "media path failed (ICE/DTLS)"}} {
        set call [dict get $Calls $sid]
        if {[dict get $call jingle]} {
            $self SendTerminate $sid [dict get $call peer] connectivity-error
        }
        if {![$self TeardownMedia $sid]} return
        $self Finish $sid failed $why Failed
    }

    method WarnInterrupted {sid} {
        if {![dict exists $Calls $sid disconnect_timer]} return
        dict unset Calls $sid disconnect_timer
        $client emit calls <Warning> -sid $sid -reason "media path interrupted"
        dict set Calls $sid warned 1
        $self NoteInterrupted $sid
        $self RestartIce $sid
    }

    # The media path broke: from now on the call must show the peer's
    # packets again to be <Active> (MediaCheck), and fails at MEDIA_DEAD_MS
    # if it does not. Where the backend counts no RTP (-1: datachannel, the
    # host app's, the page's) the pc's word is all there is.
    method NoteInterrupted {sid} {
        if {![dict exists $Calls $sid] || [dict exists $Calls $sid media_dead_timer]} return
        set pc [dict get $Calls $sid pc]
        if {$pc eq -1 || [::tacky::media rtpReceived $pc] < 0} return
        dict set Calls $sid media_dead_timer \
            [tacky::clock after $MEDIA_DEAD_MS [mymethod MediaDead $sid]]
        dict set Calls $sid media_rx [::tacky::media rtpReceived $pc]
    }

    # The pc says connected after an interruption: <Active> waits for the
    # peer's packets (MediaCheck); 1 while it does, 0 for a call that has
    # nothing to wait for.
    method AwaitMedia {sid} {
        if {![dict exists $Calls $sid media_dead_timer]} { return 0 }
        dict set Calls $sid media_connected_at [tacky::clock milliseconds]
        if {![dict exists $Calls $sid media_check_timer]} {
            dict set Calls $sid media_check_timer \
                [tacky::clock after $MEDIA_CHECK_MS [mymethod MediaCheck $sid]]
        }
        return 1
    }

    method MediaCheck {sid} {
        if {![dict exists $Calls $sid media_check_timer]} return
        dict unset Calls $sid media_check_timer
        set call [dict get $Calls $sid]
        set pc [dict get $call pc]
        if {$pc eq -1} return
        set rx [::tacky::media rtpReceived $pc]
        if {$rx > [dict get $call media_rx]} {
            jlog inform "call $sid: the peer's media arrives again"
            $self CancelMediaWatch $sid
            dict set Calls $sid state active
            dict unset Calls $sid warned
            $client emit calls <Active> -sid $sid -since [dict get $call answered_ts]
            return
        }
        # Gone again meanwhile: the next connect looks anew.
        if {![dict get $call media_up]} return
        if {[tacky::clock milliseconds] - [dict get $call media_connected_at] >= $MEDIA_RESUME_MS} {
            # Connected and silent: the path the agent kept carries nothing.
            # A new one (an ICE restart, the caller's to start) is tried, and
            # the wait starts over once it connects.
            if {[$self RestartIce $sid]} {
                jlog inform "call $sid: connected but no media for [expr {$MEDIA_RESUME_MS / 1000}] s; restarting ICE"
                dict set Calls $sid media_connected_at [tacky::clock milliseconds]
            }
        }
        dict set Calls $sid media_check_timer \
            [tacky::clock after $MEDIA_CHECK_MS [mymethod MediaCheck $sid]]
    }

    # MEDIA_DEAD_MS after the interruption the peer's media has not come
    # back: the call fails rather than stay up and silent.
    method MediaDead {sid} {
        if {![dict exists $Calls $sid media_dead_timer]} return
        dict unset Calls $sid media_dead_timer
        jlog inform "call $sid: no media [expr {$MEDIA_DEAD_MS / 1000}] s after the path broke; ending it"
        $self CancelMediaWatch $sid
        $self MediaFailed $sid "media did not come back after the path broke"
    }

    method CancelMediaWatch {sid} {
        foreach k {media_dead_timer media_check_timer} {
            if {![dict exists $Calls $sid $k]} continue
            tacky::clock after cancel [dict get $Calls $sid $k]
            dict unset Calls $sid $k
        }
    }

    # Restart ICE on a call whose media path broke (RESTART_WAIT_MS): the
    # caller sets an offer under new credentials, which go to the peer in a
    # transport-info (OnLocalDescription), and the peer's new ones that come
    # back are the answer to it (FollowIceRestart). Only the caller starts
    # one, so two never cross; the callee follows. 1 while a restart is
    # under way (this one or an earlier one still waiting), else 0.
    method RestartIce {sid} {
        if {![dict exists $Calls $sid]} { return 0 }
        set call [dict get $Calls $sid]
        if {[dict exists $call restart_timer]} { return 1 }
        if {![dict get $call initiator] || ![dict get $call accepted]
                || [dict get $call pc] eq -1 || [dict get $call restarting]
                || [dict get $call ice_restarts] >= $MAX_ICE_RESTARTS
                || ![::tacky::media capability restartIce]} { return 0 }
        # A content-add waiting for its answer has the pc's offer: the
        # restart follows it (RenegNext), which RENEG_TIMEOUT_MS bounds.
        if {[$self TwoVideoPeer $sid] && [$self RenegBusy $sid]} {
            dict set Calls $sid restart_due 1
            return 1
        }
        dict set Calls $sid ice_restarts [expr {[dict get $call ice_restarts] + 1}]
        dict set Calls $sid restarting 2
        $self ArmRestartWait $sid
        jlog inform "call $sid: media path broke, restarting ICE\
            ([dict get $Calls $sid ice_restarts] of $MAX_ICE_RESTARTS)"
        ::tacky::media setLocalDescription [dict get $call pc] -type offer -ice-restart 1
        return 1
    }

    # A restart, ours or the peer's, has RESTART_WAIT_MS to connect: a
    # `failed` meanwhile waits for it (RestartIce answers 1).
    method ArmRestartWait {sid} {
        if {[dict exists $Calls $sid restart_timer]} return
        dict set Calls $sid restart_timer \
            [tacky::clock after $RESTART_WAIT_MS [mymethod RestartTimedOut $sid]]
    }

    # The restart did not bring the path back in time. A path that came back
    # by itself meanwhile is left be, the restart given up.
    method RestartTimedOut {sid} {
        if {![dict exists $Calls $sid restart_timer]} return
        dict unset Calls $sid restart_timer
        # Ours (2) as the peer's (3): a restart whose answer never came while
        # the path recovered on its own must not block the next.
        if {[dict get $Calls $sid restarting] in {2 3}} { dict set Calls $sid restarting 0 }
        $self RenegSettled $sid
        if {[dict get $Calls $sid media_up]} return
        jlog inform "call $sid: the ICE restart did not reconnect"
        $self MediaFailed $sid
    }

    method CancelRestartWait {sid} {
        if {![dict exists $Calls $sid restart_timer]} return
        tacky::clock after cancel [dict get $Calls $sid restart_timer]
        dict unset Calls $sid restart_timer
    }

    method CancelInterrupted {sid} {
        if {![dict exists $Calls $sid disconnect_timer]} return
        tacky::clock after cancel [dict get $Calls $sid disconnect_timer]
        dict unset Calls $sid disconnect_timer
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

    # The backend reports the media kind: a real peer's offer carries its
    # own BUNDLE mids, not our "audio"/"video" labels, so the mid is only
    # good for reporting.
    method OnTrack {sid ev} {
        set call [dict get $Calls $sid]
        set tr [dict get $ev track]
        if {[dict get $ev kind] eq "video"} {
            # The peer's screen beside its camera.
            if {[dict getdef $call contents [dict getdef $ev mid ""] screen ""] eq "peer"} {
                if {[dict get $call peer_screen_track] ne ""} return
                dict set Calls $sid peer_screen_track $tr
                ::tacky::media attachVideoReceiver [dict get $call pc] $tr
                return
            }
            if {[dict get $call vtrack] ne -1} return
            $self AttachVideoReceiver $sid $tr
            # A camera muted on a backend that renegotiates waits for the
            # unmute (NativeCameraUp): a content the peer added mid-call is
            # answered with ours off (MuteUnsentVideo), and stays so.
            if {[dict get $call video_local] && !([dict get $call video_muted]
                    && [$self NativeBackend] && [::tacky::media capability renegotiate])} {
                $self AttachVideoSender $sid $tr
            }
            return
        }
        if {[dict get $call track] ne -1} return
        $self AttachMedia $sid $tr
    }

    # A frame channel came up: <VideoTrack> for the peer's camera,
    # <VideoPreview> for our own self-view.
    method OnVideoChannel {sid ev} {
        set args [$self VideoEventArgs [dict get $ev channel]]
        set track [dict getdef $ev track ""]
        if {$track ne "" && [dict get $ev direction] eq "preview"
                && $track eq [dict get $Calls $sid share_track]} {
            dict set Calls $sid screen_preview [lindex $args 1]
            $client emit calls <VideoPreview> -sid $sid -direction preview {*}$args -source screen
            return
        }
        if {$track ne "" && [dict get $ev direction] ne "preview"
                && $track eq [dict get $Calls $sid peer_screen_track]} {
            dict set Calls $sid peer_screen_view $args
            if {[dict get $Calls $sid peer_screen] ne ""} { $self ShowPeerScreen $sid }
            return
        }
        dict set Calls $sid [expr {[dict get $ev direction] eq "preview" ? "video_preview" : "video_track"}] \
            [lindex $args 1]
        if {[dict get $ev direction] eq "preview"} {
            jlog debug "<VideoPreview> (sid=$sid) $args"
            $client emit calls <VideoPreview> -sid $sid \
                -direction preview {*}$args
            return
        }
        jlog debug "<VideoTrack> (sid=$sid) $args"
        $client emit calls <VideoTrack> -sid $sid -mid [dict get $ev mid] \
            -direction incoming {*}$args
    }

    # The backend could not open the device we asked for and used its
    # default. The call is fine; the user just isn't on the endpoint they
    # picked, so say so.
    method OnDeviceFallback {sid ev} {
        set what [expr {[dict get $ev kind] eq "playback" ? "output" : "input"}]
        if {[dict get $ev kind] eq "camera"} { set what camera }
        $client emit calls <Warning> -sid $sid \
            -reason "$what device unavailable, using default"
    }

    # The device a side had open stopped mid-call (a headset unplugged, a
    # resume from sleep) and a first restart did not bring it back: both
    # backends keep restarting it and say this once; a device picked again
    # (set_devices) moves the side at once. The user is told, as for a side
    # that never opened.
    method OnDeviceLost {sid ev} {
        if {[dict get $ev kind] eq "camera" && [dict get $ev id] eq "screen"} {
            if {[dict get $Calls $sid share]} {
                set why [dict get $ev reason]
                jlog inform "call $sid: screen share ended: $why"
                $client emit calls <Warning> -sid $sid -reason "screen sharing ended: $why"
                if {[dict exists $Calls $sid]} { $self ScreenStop $sid }
                return
            }
            $self ScreenLost $sid [dict get $ev reason]
            # The sender off the ended screen and the screen let go, as
            # EndShare does: left there, this call kept the next call's
            # capture open, and showed it once its video was unmuted. The
            # camera opens with that unmute, not here. (A screen that never
            # started, OnMediaError's, holds nothing.)
            if {[dict exists $Calls $sid] && [dict get $Calls $sid vsource] eq "lost"} {
                $self SwitchSource $sid camera
            }
            return
        }
        $client emit calls <Warning> -sid $sid \
            -reason "[$self AudioSide $ev] device lost: [dict get $ev reason]"
    }

    # The shared screen ended by itself (set_video -source screen): the
    # sender sends nothing now, so our video is muted (the peer told), the
    # category goes back to the camera's, and the host hears it as
    # <ScreenShare> for us, -enabled 0. The next camera on opens the camera.
    method ScreenLost {sid reason} {
        if {[dict get $Calls $sid vsource] ne "screen"} return
        dict set Calls $sid vsource lost
        jlog inform "call $sid: screen share ended: $reason"
        $client emit calls <Warning> -sid $sid -reason "screen sharing ended: $reason"
        $self VideoLost $sid
        return
    }

    # A native backend switched to the camera (a share given up for it, or
    # the camera asked for again) and none opened: it sends nothing, the
    # screen released, so our video is off and said to be, as when the
    # screen ends by itself; the next camera on tries again. With our video
    # off already nobody asked for the camera: nothing to tell.
    method CameraLost {sid reason} {
        dict set Calls $sid vsource lost
        jlog inform "call $sid: camera not opened, video off: $reason"
        if {[dict get $Calls $sid video_muted]} return
        $client emit calls <Warning> -sid $sid -reason $reason
        $self VideoLost $sid
        if {[$client has groupcall]} { $client groupcall LegCameraLost $sid }
    }

    # Whether the call's sender is attached and not muted.
    method VideoOn {sid} {
        if {![dict exists $Calls $sid]} { return 0 }
        expr {[dict get $Calls $sid vsend] && ![dict get $Calls $sid video_muted]}
    }

    # Nothing is sent on our video any more: muted, the peer told, and the
    # host hears that we share nothing.
    method VideoLost {sid} {
        if {[llength [$self ContentsOf $sid video]] && [dict get $Calls $sid jingle]} {
            $self SetMuted $sid video 1
        } else {
            dict set Calls $sid video_muted 1
        }
        if {![dict exists $Calls $sid]} return
        if {[dict get $Calls $sid screen]} {
            $self set_screen_share -sid $sid -enabled 0
        } else {
            $client emit calls <ScreenShare> -sid $sid -jid [jid bare [$client cget -jid]] -enabled 0
        }
    }

    # Backend errors. Each op the module drives has its own report, since
    # the text and the consequence differ; anything else falls through to
    # the generic rule - fatal ends the call, advisory warns and it runs on.
    method OnMediaError {sid ev} {
        set op [dict get $ev op]
        set reason [dict get $ev reason]
        # An offer asked for that will not come.
        if {$op eq "setLocalDescription" && [dict get $Calls $sid offering]} {
            dict set Calls $sid offering 0
            $self RenegSettled $sid
        }
        switch -- $op {
            setRemoteDescription {
                # Advisory: the description was applied, but something
                # beside it was not (webrtc: an offered line it has no
                # track to send on). The call goes on, receiving there.
                if {[dict exists $ev fatal] && ![dict get $ev fatal]} {
                    $client emit calls <Warning> -sid $sid -reason $reason
                    return
                }
                # Recorded for the handler that issued it: with a backend
                # that reports synchronously it is still on the stack and
                # can answer the IQ accordingly.
                dict set SdpErrors $sid $reason
                if {[dict exists $ev sdpType]
                        && [dict get $ev sdpType] eq "answer"} {
                    # The peer's session-accept, the first answer of the
                    # call (no media yet, no renegotiation or ICE restart
                    # of ours under way): with it refused the call can
                    # never connect, so it fails now, and the peer hears
                    # why (an answer with no rtcp-mux for a backend that requires it
                    # would ring on forever).
                    # HandleSessionAccept does the same for a backend
                    # that reports while the accept is still on the stack.
                    set call [dict get $Calls $sid]
                    if {[dict get $call initiator] && [dict get $call answered_ts] eq ""
                            && [dict get $call reneg] eq ""
                            && [dict get $call restarting] == 0} {
                        if {[dict exists $call applying_accept]} return
                        dict unset SdpErrors $sid
                        $self FailCall $sid "session-accept rejected: $reason" \
                            failed-application $reason
                        return
                    }
                    $client emit calls <Warning> -sid $sid \
                        -reason "session-accept rejected: $reason"
                    return
                }
                # The peer's renegotiation offer, reported after the call
                # that applied it returned: its contents are rejected and
                # the call goes on (OfferToHost takes a synchronous one).
                set reneg [dict get $Calls $sid reneg]
                if {$reneg ne "" && [dict get $reneg by] eq "peer"} {
                    dict unset SdpErrors $sid
                    $self RenegOfferFailed $sid $reason
                    return
                }
                # An offer we cannot apply is fatal, and the
                # session-initiate is already acked — the peer thinks the
                # call is live, so terminate rather than leave it to
                # time out.
                set peer [dict get $Calls $sid peer]
                $self SendTerminate $sid $peer general-error
                if {![$self TeardownMedia $sid]} return
                $self Finish $sid failed "remote offer rejected: $reason" Failed
                return
            }
            addRemoteCandidate {
                # Stale, duplicate, wrong ufrag: skipped like an
                # unparsable one, since the others may still connect.
                jlog debug "transport-info: candidate rejected: $reason"
                return
            }
            attachAudio {
                # Advisory: one side found no device at all. The call
                # runs on with the other, and picking a device
                # (set_devices) opens it. A fatal one falls through.
                if {![dict getdef $ev fatal 0]} {
                    $client emit calls <Warning> -sid $sid -reason \
                        "[$self AudioSide $ev] device could not be opened: $reason"
                    return
                }
            }
            setAudioDevice {
                $client emit calls <Warning> -sid $sid \
                    -reason "[$self AudioSide $ev] device unavailable: $reason"
                return
            }
            setAudioVolume {
                $client emit calls <Warning> -sid $sid \
                    -reason "[$self AudioSide $ev] volume rejected: $reason"
                return
            }
            attachVideoSender {
                dict set Calls $sid vsend 0
                # A screen that would not start (no portal, no PipeWire):
                # as one that ended.
                if {[dict get $Calls $sid vsource] eq "screen"} {
                    $self ScreenLost $sid $reason
                    return
                }
                $client emit calls <Warning> -sid $sid \
                    -reason "video sender: $reason"
                return
            }
            setVideoDevice {
                if {[dict get $Calls $sid vsource] eq "screen"} {
                    $self ScreenLost $sid $reason
                    return
                }
                if {[$self NativeBackend]} {
                    $self CameraLost $sid $reason
                    return
                }
            }
            attachVideoReceiver {
                dict set Calls $sid vrecv 0
                dict set Calls $sid vtrack -1
                $client emit calls <Warning> -sid $sid \
                    -reason "video receiver: $reason"
                return
            }
        }
        if {[dict exists $ev fatal] && [dict get $ev fatal]} {
            # Once Jingle has started the peer thinks the call is live, so
            # it is told; before that there is no session to terminate.
            set call [dict get $Calls $sid]
            if {[dict get $call jingle]} {
                $self SendTerminate $sid [dict get $call peer] general-error
            }
            if {![$self TeardownMedia $sid]} return
            $self Finish $sid failed $reason Failed
            return
        }
        $client emit calls <Warning> -sid $sid -reason $reason
    }

    method AudioSide {ev} {
        switch -- [dict getdef $ev kind ""] {
            capture { return input }
            camera  { return camera }
            default { return output }
        }
    }

    # Did the setRemoteDescription just issued for $sid fail? Only a
    # backend reporting synchronously can answer in time; with an async one
    # the IQ is already acked and OnMediaError's report is the whole story.
    # Each setRemoteDescription clears the record before it is issued: an
    # async backend's report of an earlier one, which nothing took (a
    # renegotiation answer the app could not apply), is not the next one's.
    method TakeSdpError {sid} {
        if {![dict exists $SdpErrors $sid]} { return "" }
        set err [dict get $SdpErrors $sid]
        dict unset SdpErrors $sid
        return $err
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
        set ns urn:xmpp:jingle-message:0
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
            if {$RosterPending && ![dict exists $Calls $sid]
                    && ([llength $Deferred] || [$self NeedsRoster $stanza])} {
                $self Defer [list message $stanza]
                return 1
            }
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
            $self DoubtOver $action $sid $from
            if {$action in {proceed accept reject} && [jid valid $from] && [jid matches-bare $from $myJid]
                    && [jid norm $from] ne [jid norm $myJid]} { $self AnswerUnsaid $sid }
            # A sibling's own word on a call this device does not hold: its
            # outgoing propose, retract or finish, its proceed or reject of
            # a call that never rang here (ObserveSibling).
            if {[jid valid $from] && [jid matches-bare $from $myJid]
                    && [jid norm $from] ne [jid norm $myJid] && ![dict exists $Calls $sid]} {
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
        if {[dict exists $Settled $sid] && ![dict exists $Calls $sid]} {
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
        if {[dict exists $Calls $sid]} {
            set ours [dict get $Calls $sid]
            if {![dict get $ours initiator] || [dict get $ours state] ne "proposed"
                    || ![jid matches-bare $from [dict get $ours peer]]} return
        }
        # The stranger rule (message.tcl StrangerBlocked, MEDIA.md §5.4)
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
        if {[jid resource $from] ne "" && [$self FromRoomOccupant $from $stanza]} {
            jlog debug "call propose from $from dropped: an occupant of a room, not an account"
            return
        }
        # The rule is the call's own setting, calls_from_strangers, where
        # the host wrote it (message CallStrangerBlocked): a host that lets
        # strangers write but not ring must be able to say so here, before
        # <ringing/> answers, not after <Incoming> -- the caller would have
        # learnt this device is online and its full JID by then.
        if {[$self StrangerCall $from $stanza]} {
            jlog debug "call propose from $bare dropped: no subscription and calls from strangers are off"
            if {![$client has message]} {
                set age [$self TrustedAge $stanza]
                $self Doubt $sid $from $stanza \
                    [expr {[tacky::clock microseconds] - ($age eq "" ? 0 : $age)}]
                if {[dict exists $Refused [list $bare $sid]]} return
                if {[dict size $Refused] >= $REFUSED_MAX} {
                    dict unset Refused [lindex [dict keys $Refused] 0]
                }
                dict set Refused [list $bare $sid] 1
            }
            $client emit message <Blocked> -from $bare -reason stranger
            return
        }

        set ns urn:xmpp:jingle-message:0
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
        if {$driver eq "" && $age ne "" && [$client has message]
                && ![catch {$client message CallLogged $from $sid} logged] && $logged} {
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
            dict set Calls $sid [$self NewCallDict $from 0 ringing 0 "" $driver]
            dict set Calls $sid video_remote $hasVideo
            dict set Calls $sid started_ts [expr {[tacky::clock microseconds] - $age}]
            if {$told} { $self NoteMissed $sid $from $hasVideo stale }
            $self Finish $sid missed stale
            return
        }

        # Through a proxy a call cannot be had (Blocked): the caller is
        # told at once rather than left ringing, and the call is logged
        # as missed so the user learns someone tried.
        if {[$self Blocked] ne ""} {
            jlog inform "call propose $sid from [jid bare $from] refused: the account's connections go through a proxy"
            $self SendJmi $from $sid [$self BuildJmiMessage $from reject $sid 0 0 unsupported-transports]
            dict set Calls $sid [$self NewCallDict $from 0 ringing 0 "" $driver]
            dict set Calls $sid video_remote $hasVideo
            $self NoteMissed $sid $from $hasVideo proxy
            $self Finish $sid missed proxy
            return
        }

        # Crossing proposes (XEP-0353 §3.6): we are calling this account
        # too. The lower sid (i;octet) wins, and on equal sids the lower
        # JID; the loser's propose is rejected with <tie-break/> by the
        # side that receives it. Ours winning, theirs is rejected here and
        # never rings; theirs winning, ours is given up and theirs rings.
        dict for {ours call} $Calls {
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
        if {[dict size $Calls] > 0} {
            $self SendJmi $from $sid [$self BuildJmiMessage $from reject $sid 0 0 busy]
            dict set Calls $sid [$self NewCallDict $from 0 ringing 0 "" $driver]
            dict set Calls $sid video_remote $hasVideo
            $self NoteMissed $sid $from $hasVideo busy
            $self Finish $sid missed busy
            return
        }

        dict set Calls $sid [$self NewCallDict $from 0 ringing 0 "" $driver]
        dict set Calls $sid video_remote $hasVideo
        $self LearnGateway $sid
        $self NoteAnnouncedDevice $sid $child
        $self NoteSasCommit $sid $child
        # We answer video symmetrically: if they offered it, we intend to
        # send it too (the GUI can still mute the camera).
        dict set Calls $sid video_local $hasVideo

        $self ArmRingTimer $sid $ringMs

        # XEP-0353 §4: tell the initiator this device is alerting the user.
        $self SendJmi $from $sid [$self BuildJmiMessage $from ringing $sid 0]
        $client emit calls <Incoming> -sid $sid -from [jid bare $from] \
            -video $hasVideo
    }

    # Whether a JMI message from the full JID $from is a room occupant's: a
    # room the message module knows (joined, joining, bookmarked or
    # subscribed: message IsKnownRoom). The call tier knows no room, all of
    # that being in the store that is shut, and reads the muc#user <x/> the
    # room puts on an occupant's private message (XEP-0045 §7.5), as
    # message.tcl's PeerChat also does; a room that leaves it off is not
    # told from an account there. jinglefile.tcl asks it of a file offer.
    method FromRoomOccupant {from stanza} {
        if {![$client has message]} {
            return [expr {[llength [xsearch $stanza x -ns http://jabber.org/protocol/muc#user]] > 0}]
        }
        set bare [jid norm [jid bare $from]]
        expr {![catch {$client message IsKnownRoom $bare} room] && $room}
    }

    method HandleJmiRinging {stanza sid from} {
        if {![dict exists $Calls $sid]} return
        set call [dict get $Calls $sid]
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
            dict set Calls $sid direct_rang [linsert [dict get $call direct_rang] end $from]
        }
        # The state stays proposed, so this is the only trace `list` has.
        dict set Calls $sid peer_ringing 1
        $client emit calls <Ringing> -sid $sid
    }

    method HandleJmiProceed {stanza sid from} {
        if {![dict exists $Calls $sid]} return
        set call [dict get $Calls $sid]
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
            dict set Calls $sid sibling_proceeded 1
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
            dict set Calls $sid peer $from
            dict set Calls $sid state proceeded
            $self ArmSetupTimer $sid
            foreach theirs [$self RingsFrom [jid bare $from]] { $self DropCrossed $theirs }
            $self NoteAnnouncedDevice $sid \
                [xsearch $stanza proceed -ns urn:xmpp:jingle-message:0 -get node]
            $self NoteSasNonce $sid \
                [xsearch $stanza proceed -ns urn:xmpp:jingle-message:0 -get node]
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
        set call [dict get $Calls $sid]
        set state [dict get $call state]
        if {$action eq "propose" && $state eq "proposed" && [dict get $call direct] == 0
                && [jid resource $from] eq ""} {
            $self Finish $sid failed "the call could not be placed ($cond)" Failed
        } elseif {$action eq "proceed" && $state eq "proceeded"
                && ![dict get $call initiator] && ![dict get $call jingle]} {
            if {[dict getdef $call sibling_proceeded 0]} {
                $self Finish $sid other_device
                return
            }
            $self Finish $sid failed "the caller could not be answered ($cond)" Failed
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
    #   - the device refusing the session-initiate with an error (it wants a
    #     <proceed/> of its own first, say): the call waits on, as proposed.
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
        if {![dict exists $Calls $sid]} return
        set call [dict get $Calls $sid]
        if {[dict get $call driver] ne ""
                || [$self DirectResource [dict get $call peer] [dict get $call video_local]] eq ""} return
        dict set Calls $sid direct_timer \
            [tacky::clock after $DIRECT_START_MS [mymethod DirectStart $sid]]
    }

    # The full JID a direct start goes to: of the contact's devices online
    # whose caps have what a call needs (caps CALL_FEATURES) and DTLS-SRTP,
    # without which our description is nothing to it (caps callable), for a video
    # call one that takes video first, then the highest priority. "" when
    # there is none, or when any device announces XEP-0353.
    method DirectResource {bare video} {
        if {[catch {$client presence resources -jid $bare} resources]} { return "" }
        set best ""
        set bestRank {}
        set needs [list {*}$::tacky_caps::CALL_FEATURES $NS_DTLS]
        dict for {res entry} $resources {
            set have [dict getdef $entry client features {}]
            if {"urn:xmpp:jingle-message:0" in $have} { return "" }
            if {$res eq "" || [llength [calls_lsubtract $needs $have]]} continue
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
        if {[dict exists $SealedPeers $bare]} { return "calls with $bare were sealed before" }
        if {![$client has message] || [catch {
            [$client store] module_get_text [$client account_id] calls_sealed [list $bare]
        } sealed]} {
            return "whether calls with $bare were sealed before cannot be read"
        }
        if {$sealed ne ""} { return "calls with $bare were sealed before" }
        if {[$client has omemo] && [::xmpp::client::omemo::extension_present]
                && ![$client omemo IdentityLoaded]} {
            return "the OMEMO identity is not loaded, so whether a device of $bare is verified is not known"
        }
        if {[$client has omemo] && [$client omemo usableAnnounced $bare]
                && [$client omemo AnyVerified $bare]} {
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
        foreach sid [dict keys $Calls] {
            if {![dict exists $Calls $sid] || ![dict getdef [dict get $Calls $sid] direct_wait 0]
                    || ![jid matches-bare $jid [dict get $Calls $sid peer]]} continue
            tacky::clock after cancel [dict getdef $Calls $sid direct_timer ""]
            $self DirectStart $sid
        }
    }

    # DIRECT_START_MS after the <propose/>: nothing answered. Asked again
    # which device: one that announces XEP-0353 may have come online since.
    method DirectStart {sid} {
        if {![dict exists $Calls $sid]} return
        dict unset Calls $sid direct_timer
        dict unset Calls $sid direct_wait
        set call [dict get $Calls $sid]
        if {[dict get $call state] ne "proposed" || [dict get $call peer_ringing]} return
        # Their own call rings here: they know XEP-0353, announced or not.
        if {[llength [$self RingsFrom [dict get $call peer]]]} return
        set to [$self DirectResource [dict get $call peer] [dict get $call video_local]]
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
            dict set Calls $sid direct_told 1
            dict set Calls $sid direct_wait 1
            dict set Calls $sid direct_timer \
                [tacky::clock after $DIRECT_RECHECK_MS [mymethod DirectStart $sid]]
            return
        }
        jlog inform "call $sid: no answer to the propose, starting the session with $to directly"
        dict set Calls $sid peer $to
        dict set Calls $sid direct 1
        $client extdisco fetch -command [mymethod DirectMedia $sid [dict get $call direct_try]]
    }

    # The ICE servers of direct start $try are in: a start given up
    # meanwhile, or taken over by a proceed, has no use for them.
    method DirectMedia {sid try iceServers} {
        if {![$self DirectLive $sid $try]} return
        $self StartOutgoingMedia $sid $iceServers
    }

    method DirectLive {sid try} {
        expr {[dict exists $Calls $sid] && [dict get $Calls $sid direct] == 1
              && [dict get $Calls $sid direct_try] == $try}
    }

    # A JMI message of our proposed call from any of the contact's devices:
    # a direct start has latched the peer to one, the <propose/> has not.
    method JmiPeerMatches {sid from} {
        if {[$self PeerMatches $sid $from]} { return 1 }
        expr {[dict exists $Calls $sid] && [dict get $Calls $sid direct] == 1
              && [jid valid $from] && [jid matches-bare $from [dict get $Calls $sid peer]]}
    }

    # The direct start is given up, and the call is a proposed one again,
    # as it was: its peer connection closed, the session, if its initiate
    # went out, ended with $reason ("" where the device has none to end).
    # What is the call's and not the session's stays.
    # Whether the call still stands, as TeardownMedia says it.
    method DropDirect {sid reason} {
        if {![dict exists $Calls $sid]} { return 0 }
        if {[dict get $Calls $sid direct] != 1} { return 1 }
        if {[dict get $Calls $sid jingle] && $reason ne ""} {
            $self SendTerminate $sid [dict get $Calls $sid peer] $reason
        }
        if {![$self TeardownMedia $sid]} { return 0 }
        $self CancelInterrupted $sid
        $self CancelRestartWait $sid
        $self CancelMediaWatch $sid
        set call [dict get $Calls $sid]
        set again [$self NewCallDict [jid bare [dict get $call peer]] 1 proposed [dict get $call video_local]]
        foreach key {ring_timer started_ts had_video peer_ringing gateway held audio_muted video_muted
                screen vsource sas_nonce sas_cert sas_cert_fp} {
            dict set again $key [dict get $call $key]
        }
        dict set again direct_try [expr {[dict get $call direct_try] + 1}]
        dict set Calls $sid $again
        return 1
    }

    # The answer to direct start $try's session-initiate.
    method OnDirectAck {sid try stanza} {
        if {![$self DirectLive $sid $try]} return
        set proceed [dict get $Calls $sid direct_proceed]
        set from [dict get $Calls $sid peer]
        if {[xsearch $stanza -get @type] ne "error"} {
            dict set Calls $sid direct_acked 1
            if {$proceed ne ""} { $self DirectProceeds $sid $proceed $from }
            return
        }
        jlog inform "call $sid: $from refused the session started directly ([lindex [xsearch $stanza error * -gather tag] 0])"
        if {![$self DropDirect $sid ""]} return
        if {$proceed ne ""} { $self HandleJmiProceed $proceed $sid $from }
    }

    # A <proceed/> during a direct start: 1 when the call goes on from it as
    # from any, the direct start given up; 0 when it is the direct session
    # that goes on, or waits for its ack, or when the call is over by then.
    method DirectProceeds {sid stanza from} {
        set call [dict get $Calls $sid]
        if {$from ne [dict get $call peer] || ![dict get $call jingle]} {
            return [$self DropDirect $sid cancel]
        }
        # Noted at once: its accept, or a fingerprint in a transport-info,
        # may come before the ack. Our nonce was not revealed in the
        # initiate, so the proceed's is not noted: no commitment on this call.
        $self NoteAnnouncedDevice $sid \
            [xsearch $stanza proceed -ns urn:xmpp:jingle-message:0 -get node]
        if {![dict get $call direct_acked]} {
            dict set Calls $sid direct_proceed $stanza
            return 0
        }
        $self DirectTaken $sid
        return 0
    }

    # The direct session is the call now: what the setup watch times, and
    # over for every other device: those that rang, and those online, which
    # may ring without having said so.
    method DirectTaken {sid} {
        dict set Calls $sid direct 2
        if {[dict get $Calls $sid state] eq "proposed"} { dict set Calls $sid state proceeded }
        $self ArmSetupTimer $sid
        set peer [dict get $Calls $sid peer]
        set others [dict get $Calls $sid direct_rang]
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
        set call [dict get $Calls $sid]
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
        if {![dict exists $Calls $sid]} return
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
        dict set Calls $sid relay_only 0
        if {![$client extdisco relayOnly]} { return $iceServers }
        set turn [extdisco_turn_only $iceServers]
        if {[llength $turn] == 0} {
            jlog inform "call $sid: ice_relay_only, and the server lists no TURN service"
            $self FailCall $sid relay-unavailable failed-transport
            return -
        }
        dict set Calls $sid relay_only 1
        return $turn
    }

    # A call whose media could not be set up: failed, the peer told.
    method MediaSetupFailed {sid err} {
        jlog warn "call $sid: media setup failed: $err"
        if {[dict exists $Calls $sid]} {
            $self FailCall $sid "media setup failed: $err" general-error
        }
    }

    method SetUpOutgoingMedia {sid iceServers} {
        set pc [$self CreatePc $sid $iceServers]
        ::tacky::media addTrack $pc $MID -kind audio -direction sendrecv
        $self AttachMedia $sid $MID
        if {![dict exists $Calls $sid]} return
        if {[dict get $Calls $sid video_local]} {
            ::tacky::media addTrack $pc $VIDEO_MID -kind video -direction sendrecv
            $self AttachVideoSender $sid $VIDEO_MID
            $self AttachVideoReceiver $sid $VIDEO_MID
        }
        # No type: with no remote description set, this is the offer.
        ::tacky::media setLocalDescription $pc
    }

    method HandleJmiReject {stanza sid from} {
        if {![dict exists $Calls $sid]} return
        set call [dict get $Calls $sid]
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
        # it has our session (Conversations' callee does so; GiveBack).
        set back [expr {$state in {proceeded new connecting} && [dict get $call initiator]
            && ![dict get $call accepted] && [dict get $call driver] eq "" && [dict get $call group] eq ""}]
        if {$back || ($state eq "proposed" && [dict get $call initiator])} {
            if {![$self [expr {$back ? "PeerMatches" : "JmiPeerMatches"}] $sid $from]} return
            if {$back} {
                if {![$self TeardownMedia $sid]} return
            } elseif {![$self DropDirect $sid cancel]} return
            set child [xsearch $stanza reject -ns urn:xmpp:jingle-message:0 -get node]
            if {[xsearch $child tie-break -get node] ne ""} {
                $self Finish $sid unanswered tie-break
                return
            }
            switch -- [lindex [xsearch $child reason * -get tag] 0] {
                busy    { $self Finish $sid busy busy }
                timeout {
                    # Taken there, and no session came in time: no ring that ran out.
                    if {$back} {
                        $self Finish $sid failed "the peer reported timeout" Failed
                    } else { $self Finish $sid unanswered timeout }
                }
                default { $self Finish $sid declined }
            }
        }
    }

    # <accept/> is the old namespace's word (urn:xmpp:jingle:jingle-message:0
    # and the schema XEP-0353 still carries) for a device telling its own
    # account it took the call: from a sibling while we ring, the call
    # went to another device. From anyone else it means nothing here; the
    # <proceed/> that follows it is what counts.
    method HandleJmiAccept {stanza sid from} {
        if {![dict exists $Calls $sid]} return
        set myJid [$client cget -jid]
        if {[dict get $Calls $sid state] eq "ringing"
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
        set call [dict get $Calls $sid]
        if {[dict get $call state] in {proposed ringing}} return
        if {![$self TeardownMedia $sid]} return
        set child [xsearch $stanza finish -ns urn:xmpp:jingle-message:0 -get node]
        set reason [lindex [xsearch $child reason * -get tag] 0]
        if {$reason in $FAULTS} {
            $self Finish $sid failed "the peer reported $reason" Failed
            return
        }
        set ifUnanswered [expr {[dict get $call initiator] ? "unanswered" : "missed"}]
        $self Finish $sid [$self Outcome $sid $ifUnanswered] finished
    }

    # The archive's end of call $sid proposed by $from: the first one
    # written from our own account (another device's answer) or by the
    # propose's sender (its retract or finish); "" for none. A retract or
    # finish from anyone else names a sid only, and ends nothing. A retract
    # counts where nothing else does, whichever was read first; but another
    # device's answer stamped after it only crossed it, and the call was missed.
    method ArchivedEnd {sid from myJid} {
        if {![dict exists $ArchivedEnds $sid]} { return "" }
        set missed ""
        set others {}
        foreach end [dict get $ArchivedEnds $sid] {
            set own [jid matches-bare [dict get $end from] $myJid]
            if {!$own && ![jid matches-bare [dict get $end from] $from]} continue
            if {[dict get $end outcome] ne "missed"} {
                lappend others [expr {$own && [dict get $end outcome] ne "self"}] $end
            } elseif {$missed eq "" || [dict get $end stamp] < [dict get $missed stamp]} {
                set missed $end
            }
        }
        foreach {answer end} $others {
            if {!$answer || $missed eq "" || [dict get $end stamp] <= [dict get $missed stamp]} { return $end }
        }
        return $missed
    }

    # The archive's JMI messages (XEP-0353 §5, the <store/> hint every one
    # carries): the account walk's pages (message.tcl OnPeek, OnCatchup) and
    # the call tier's (client.tcl OnCallInboxWalk), their <result/> nodes as
    # they came. A device that was not on the stream when a call came -- its
    # app killed, a push the only word of it, a session the server could not
    # resume -- never had the propose live: the server routed it to the
    # account's devices online then. The push rang the phone all the same,
    # and only this tells it what became of the call.
    #
    # Only a propose younger than a ring counts; anything older is history
    # this device never rang for. Such a propose
    #   - that the archive also shows over -- another device of ours took
    #     it (<proceed/>, <accept/>) or declined it (<reject/>), the
    #     caller's <finish/> after a session, the caller's <retract/> to us
    #     -- ends here at once: <Ended> -sid with other_device, or missed
    #     with calls:<Missed> for a retract, and its row, never a ring;
    #   - that nothing shows over rings as a live one would, for what is
    #     left of the caller's ring.
    # Its end may come in a page read before or after the propose's
    # (ArchivedEnds), and a call ringing here is ended by the archive's word
    # as by the live one (OnMessage). A call this device finished (Settled)
    # or holds is never rung again. The stranger and room rules are the
    # live propose's (HandleJmiPropose).
    #
    # $more is 1 for a forward walk's page that is not its last: a propose
    # nothing in it ends is held (HeldProposes) until the next page, whose
    # ends are read first, or HELD_PROPOSE_MS, then rings for what is left
    # of the ring, so a propose at a page's foot with our other device's
    # proceed at the next page's head does not flash the call screen and a
    # <ringing/> to the caller.
    #
    # $whole is 1 at the true end of the call tier's walk (WalkOver).
    method ObserveArchive {results {more 0} {whole 0}} {
        if {$RosterPending && ([llength $Deferred] || [$self PageNeedsRoster $results])} {
            $self Defer [list archive $results $more $whole]
            return
        }
        set myJid [$client cget -jid]
        if {$myJid eq ""} return
        set myBare [jid bare $myJid]
        set now [tacky::clock microseconds]
        set ringMs [$self RingMs]
        set horizon [expr {$ringMs * 1000}]
        set reach [$self StaleLimitUs]
        dict for {s ends} $ArchivedEnds {
            set ends [lmap end $ends { if {$now - [dict get $end at] > $horizon} continue; set end }]
            if {[llength $ends]} { dict set ArchivedEnds $s $ends } else { dict unset ArchivedEnds $s }
        }
        set ns urn:xmpp:jingle-message:0
        set proposes {}
        set history {}
        foreach node $results {
            set fwd [lindex [xsearch $node forwarded -ns urn:xmpp:forward:0] 0]
            if {$fwd eq ""} continue
            set msg [lindex [xsearch $fwd message] 0]
            if {$msg eq "" || [xsearch $msg -get @type] in {groupchat error}} continue
            # A catch-up's page is mostly not calls: the JMI child first,
            # before the stamp and the addresses are read.
            set jmi ""
            foreach action {propose proceed accept reject retract finish} {
                set child [xsearch $msg $action -ns $ns -get node]
                if {$child ne ""} { set jmi [list $action $child]; break }
            }
            if {$jmi eq ""} continue
            # The archive's stamp, on the server's clock, against now on
            # ours: moved by the offset as known (FromServerClock). Read as
            # written, with none: a propose then skipped for its age has
            # rung through the flush already when it was live.
            set stamp [$self FromServerClock \
                [ParseTimestamp [xsearch $fwd delay -ns urn:xmpp:delay -get @stamp]]]
            if {$stamp eq ""} continue
            set age [expr {max(0, $now - $stamp)}]
            set msg [$client ingressAddresses $msg]
            if {$msg eq ""} continue
            set from [xsearch $msg -get @from]
            set to [xsearch $msg -get @to]
            if {![jid valid $from]} continue
            # Whatever its age, the account's call history (ObserveSibling),
            # read once this page's rings and ends are settled below.
            lassign $jmi action child
            lappend history [list $action $child $from $to [expr {min($stamp, $now)}] $msg]
            # As a propose in the flush is judged (StaleLimitUs): the ring,
            # plus the skew until this session's offset is in. A server that
            # keeps no propose offline (the ejabberd rig, no mod_offline)
            # hands it to this path alone, and with the device's clock fast
            # and no offset yet the call was skipped without a word.
            if {$age > $reach} continue
            set own [jid matches-bare $from $myJid]
            foreach action {propose proceed accept reject retract finish} {
                set child [xsearch $msg $action -ns $ns -get node]
                if {$child eq ""} continue
                set sid [xsearch $child -get @id]
                if {$sid eq ""} break
                if {$action eq "propose"} {
                    if {!$own} { lappend proposes [list $sid $msg $from $age $child] }
                    break
                }
                # A call held here: the archive's word is the live one's.
                if {[dict exists $Calls $sid]} {
                    # Live, a <finish/> does not end a ring; here it says that
                    # the session was had, by another device of ours.
                    if {$action eq "finish" && [$self PeerMatches $sid $from]} { $self AnswerUnsaid $sid }
                    if {$action eq "finish" && [dict get $Calls $sid state] eq "ringing"
                            && [$self PeerMatches $sid $from]} {
                        $self Finish $sid other_device
                        break
                    }
                    $self OnMessage $msg
                    break
                }
                $self DoubtOver $action $sid $from
                set end ""
                if {$own && $action in {proceed accept reject}
                        && [jid norm $from] eq [jid norm $myJid]} {
                    # This device's own answer, from before a restart or
                    # a call tier's rebuild (this module never saw it):
                    # the call is ours, not another device's, and its row,
                    # if any, is written.
                    set end [list self ""]
                } elseif {$own && $action eq "reject"} {
                    # Another device of ours turned it away: declined
                    # there, reason other_device, or for a call that
                    # crossed it.
                    set end [list declined [expr {[xsearch $child tie-break -get node] eq ""
                        ? "other_device" : "tie-break"}]]
                } elseif {$own && $action in {proceed accept}} {
                    set end [list other_device ""]
                } elseif {!$own && $action eq "finish"} {
                    set end [list other_device ""]
                } elseif {!$own && $action eq "retract"
                        && ([jid resource $to] eq "" || [jid norm $to] eq [jid norm $myJid])} {
                    # To our bare JID, or to us: the caller gave up. One
                    # to a sibling's full JID is that device's (OnMessage).
                    set end [list missed retracted]
                }
                if {$end ne ""} {
                    lassign $end outcome reason
                    dict lappend ArchivedEnds $sid [dict create outcome $outcome \
                        reason $reason at $now from $from stamp [expr {min($stamp, $now)}]]
                }
                break
            }
        }
        # The proposes an earlier page held (L1) are judged now, with
        # this page's ends in ArchivedEnds, aged by the wait.
        if {$HeldTimer ne ""} {
            tacky::clock after cancel $HeldTimer
            set HeldTimer ""
        }
        # How far the archive is read: this page's last stamp, the call tier's
        # walk going forward only (client.tcl CallInboxWalkPage); the full
        # tier's pages, some newest first, do not ask.
        set upto ""
        if {[llength $results]} {
            catch {set upto [$self FromServerClock [ParseTimestamp \
                [xsearch [lindex $results end] forwarded -ns urn:xmpp:forward:0 \
                    delay -ns urn:xmpp:delay -get @stamp]]]}
        }
        set full [$client has message]
        set aged {}
        set held {}
        dict for {sid h} $HeldProposes {
            lassign $h msg from age child at
            set age [expr {$age + max(0, $now - $at)}]
            if {$age > $reach} { lappend aged $sid; continue }
            lappend held [list $sid $msg $from $age $child]
        }
        set HeldProposes [dict create]
        foreach p [concat $held $proposes] {
            lassign $p sid msg from age child
            if {[dict exists $Calls $sid] || [dict exists $Settled $sid]} continue
            # A call the history holds a row of already: the call tier's
            # (its ledger, written at the promotion) or this device's
            # before a restart. Never rung or logged again.
            if {[$client has message]
                    && ![catch {$client message CallLogged $from $sid} logged] && $logged} {
                $self NoteSettled $sid
                continue
            }
            set end [$self ArchivedEnd $sid $from $myJid]
            if {$end ne "" && [dict get $end outcome] eq "self"} {
                jlog inform "call $sid from [jid bare $from]: answered here before, not ringing"
                dict unset ArchivedEnds $sid
                $self NoteSettled $sid
                continue
            }
            # Taken back past what is read (MissedOpen): held till then.
            if {!$full && !$whole && $end ne "" && [dict get $end outcome] eq "missed"
                    && ($upto eq "" || [dict get $end stamp] > $upto)} {
                dict set HeldProposes $sid [list $msg $from $age $child $now]
                continue
            }
            if {$end ne ""} {
                if {[jid resource $from] ne "" && [$self FromRoomOccupant $from $msg]} continue
                set bare [jid bare $from]
                if {[$self StrangerCall $from $msg]} {
                    if {[dict get $end outcome] eq "missed"} {
                        $self Doubt $sid $from $msg [expr {$now - $age}]
                        dict unset Doubted $sid
                    }
                    continue
                }
                dict unset ArchivedEnds $sid
                set video [$self ProposeHasVideo $child]
                dict set Calls $sid [$self NewCallDict $from 0 ringing 0]
                dict set Calls $sid video_remote $video
                dict set Calls $sid started_ts [expr {$now - $age}]
                jlog inform "call $sid from $bare: over in the archive ([dict get $end outcome]), not ringing"
                dict set Calls $sid ended_ts [dict get $end stamp]
                if {[dict get $end outcome] eq "missed"} {
                    $self NoteMissed $sid $from $video [dict get $end reason] [dict get $end stamp]
                }
                $self Finish $sid [dict get $end outcome] [dict get $end reason]
                continue
            }
            # A forward walk's page with more to come: the end may sit at
            # the top of the next page. The ring
            # waits for that page, or HELD_PROPOSE_MS, whichever first.
            if {$more} {
                dict set HeldProposes $sid [list $msg $from $age $child $now]
                continue
            }
            jlog inform "call $sid from [jid bare $from]: a propose [expr {$age / 1000000}] s old in the archive rings"
            $self HandleJmiPropose $msg $sid $from
            if {[dict exists $Doubted $sid]} { dict set Doubted $sid at [expr {$now - $age}] }
            if {[dict exists $Calls $sid] && [dict get $Calls $sid state] eq "ringing"} {
                # The ring left; the skew forgiven above is forgiven here
                # too, or a propose let in by it would ring out at once.
                if {$reach > $horizon} { set age [expr {max(0, $age - $StaleSkewAllowanceUs)}] }
                $self ArmRingTimer $sid [expr {max(0, $ringMs - $age / 1000)}]
            }
        }
        if {[dict size $HeldProposes]} {
            set HeldTimer [tacky::clock after $HELD_PROPOSE_MS [mymethod ObserveArchive {} 0]]
        }
        foreach h $history {
            lassign $h action child from to at msg
            $self ObserveSibling $action $child $from $to $at $msg
        }
        foreach sid $aged { if {!$full && [dict exists $Observed $sid]} { $self FileObserved $sid } }
        if {!$full} { $self TellMissed $upto $whole }
    }

    # The account's calls on this device's history. A call another device
    # of ours made, took or turned
    # away, or one that came while this device was off the stream, never
    # reached Finish here: its row is filed from its JMI messages, which
    # carry the <store/> hint (§5) and so are in the account's archive and
    # carbon-copied (XEP-0280) to every device online. Fed by OnMessage
    # with a sibling's own messages and the peer's to a sibling's full JID,
    # stamped now, and by ObserveArchive with every archived one, whatever
    # its age, stamped by the archive; in any order (a newest-first page
    # brings a call's end before its propose). A sid this device holds or
    # finished (Calls, Settled), a ringing propose ObserveArchive holds for
    # its next page (HeldProposes), or one the chat's history has a row of
    # (CallLogged: this device's own, before a restart) gets no second row.
    #
    # The row, once the propose and the call's end are both known:
    #   outgoing (our propose): the peer's <reject/> declined (unanswered
    #     for <timeout/>; none at all for <tie-break/>), our <retract/> unanswered, a
    #     <finish/> after the peer's <proceed/> ended with the span between
    #     them (failed for a fault, FAULTS); without one, ended too, its
    #     length unknown (0): only a session both sides had is finished, and
    #     one with no proceed was started directly ("The direct start");
    #   incoming (the peer's propose): our other device's <proceed/>,
    #     <accept/> other_device, its <reject/> declined with reason
    #     other_device, as the ring here ends live;
    #     this device's own <reject/> declined, its <proceed/> and a
    #     <finish/> ended; a <finish/> with no proceed other_device (a
    #     session started directly with that device); the caller's
    #     <retract/> missed (one to a sibling's full JID is that sibling's).
    # The stranger and room rules hold for an incoming row as for a ring.
    # Nothing rings, alerts or is told on the bus: the row is history.
    # The call tier has no history to file it in, and the promoted client's
    # archive walk reads the same messages; but nothing else tells its host
    # that somebody called, so there a missed call is told (NoteMissed),
    # once the caller's <retract/> is read. In the archive's order what
    # answered the call comes before it. A propose with neither an answer nor
    # an end is not told: a caller whose link died leaves one, and so does a
    # call another device of ours is on, taken in a session started directly,
    # which no <proceed/> or <accept/> names on any server.
    variable Observed [dict create]
    # sid -> the stamp of its end: a call the call tier takes for missed and
    # tells of once the archive is read up to there (TellMissed), since the
    # caller's <retract/> may be known before the propose is read and what
    # answered the call after it: a walk begun again from its cursor's stamp.
    variable MissedOpen [dict create]
    typevariable OBSERVED_MAX 256

    method ObserveSibling {action child from to at {msg ""}} {
        set sid [xsearch $child -get @id]
        if {$sid eq "" || ![jid valid $from]} return
        if {$to ne "" && ![jid valid $to]} return
        if {[dict exists $Calls $sid]} return
        set myJid [$client cget -jid]
        if {$myJid eq ""} return
        set own [jid matches-bare $from $myJid]
        if {$own && ($to eq "" || [jid matches-bare $to $myJid]) && $action ne "accept"} return
        if {[dict exists $Observed $sid]} {
            set e [dict get $Observed $sid]
        } else {
            set e [dict create peer "" dir "" video 0 proposed "" answered "" \
                proceeds {} end "" filed 0 msg "" answered_by "" retracted "" others {}]
        }
        if {[dict get $e filed]} return
        set peer [if {$own} {string cat $to} else {string cat $from}]
        if {$peer ne "" && ![jid matches-bare $peer $myJid]} {
            # One call, one peer: a message naming another is not this
            # call's (a sid reused, or forged).
            if {[dict get $e peer] ne "" && ![jid matches-bare $peer [dict get $e peer]]} return
            dict set e peer [jid norm [jid bare $peer]]
        }
        # Another device's answer the archive stamped after the caller's
        # <retract/> only crossed it (ArchivedEnd), whichever is read first.
        # Of one that came live the archive's time is not known: as read.
        if {$own && $msg ne "" && $action in {proceed accept reject} && [jid norm $from] ne [jid norm $myJid]} {
            if {[dict get $e retracted] ne "" && $at > [dict get $e retracted]} return
            dict set e others [jid norm $from] $at
        }
        set ns urn:xmpp:jingle-message:0
        # Dropped for the other of two calls that crossed, by our device's
        # word or by the peer's of our call: no row. A caller's <retract/>
        # of its own call is no such word, or it could ring with no trace.
        if {[xsearch $child tie-break -get node] ne "" && ($action eq "reject"
                || ($action eq "retract" && $own))} {
            dict set e filed 1
        }
        switch -- $action {
            propose {
                dict set e dir [expr {$own ? "out" : "in"}]
                dict set e video [$self ProposeHasVideo $child]
                dict set e proposed $at
                if {$msg ne ""} { dict set e msg $msg }
                if {$msg eq "" && !$own} {
                    dict set e msg [j message -from $from -to $to -type chat]
                }
            }
            proceed - accept {
                if {$own} {
                    dict set e dir in
                    dict set e proceeds [jid norm $from] $at
                } elseif {[dict get $e answered] eq ""} {
                    dict set e dir out
                    dict set e answered $at
                    dict set e answered_by [jid norm $from]
                }
            }
            reject {
                if {$own} {
                    dict set e dir in
                    # This device's own (before a restart) plain, another
                    # device's declined there (reason other_device).
                    set why [expr {[jid norm $from] eq [jid norm $myJid] ? "" : "other_device"}]
                    dict set e end [list declined $why $at]
                } else {
                    dict set e dir out
                    set why [lindex [xsearch $child reason * -get tag] 0]
                    if {$why eq "timeout"} {
                        dict set e end [list unanswered timeout $at]
                    } elseif {$why eq "busy"} {
                        dict set e end [list busy busy $at]
                    } else {
                        dict set e end [list declined "" $at]
                    }
                }
            }
            retract {
                if {$own} {
                    # Our caller's word to a second resource of the peer that
                    # proceeded late (HandleJmiProceed): the call went on.
                    # So too the word to one that rang after a direct start
                    # was taken, which no <proceed/> names (answered_by "").
                    set by [dict getdef $e answered_by ""]
                    if {[jid resource $to] ne "" && [jid norm $to] ne $by} return
                    dict set e dir out
                    if {[dict get $e end] eq ""} {
                        dict set e end [list unanswered "" $at]
                    }
                } else {
                    dict set e dir in
                    # To a sibling's full JID: that sibling lost the race to
                    # another of ours, which took the call with its proceed
                    # or a session started directly. The call went on.
                    set proceeds [dict get $e proceeds]
                    if {[jid resource $to] ne "" && ([dict size $proceeds] > 1
                            || [jid norm $to] ne [jid norm $myJid])} return
                    if {$msg ne ""} {
                        dict set e retracted $at
                        dict for {res when} [dict get $e others] {
                            if {$when <= $at} continue
                            dict unset e proceeds $res
                            if {[dict get $e end] eq [list declined other_device $when]} { dict set e end "" }
                        }
                    }
                    if {[dict get $e end] eq ""} {
                        dict set e end [list missed retracted $at]
                    }
                }
            }
            finish {
                set why [lindex [xsearch $child reason * -get tag] 0]
                if {[dict get $e end] eq "" || [lindex [dict get $e end] 0] eq "missed"} {
                    dict set e end [list [expr {$why in $FAULTS ? "failed" : "finished"}] $why $at]
                }
            }
        }
        if {![dict exists $Observed $sid] && [dict size $Observed] >= $OBSERVED_MAX} {
            dict unset Observed [lindex [dict keys $Observed] 0]
        }
        dict set Observed $sid $e
        if {![dict get $e filed]} { $self FileObserved $sid }
    }

    # The row of an observed call, once there is one to file
    # (ObserveSibling).
    method FileObserved {sid {read 0}} {
        set e [dict get $Observed $sid]
        if {[dict get $e proposed] eq "" || [dict get $e peer] eq ""} return
        if {[dict exists $Settled $sid] || [dict exists $HeldProposes $sid]
                || [dict exists $Calls $sid]} return
        set myJid [jid norm [$client cget -jid]]
        set dir [dict get $e dir]
        set end [dict get $e end]
        set proceeds [dict get $e proceeds]
        set outcome ""
        set reason ""
        set at ""
        set duration 0
        if {$dir eq "out"} {
            if {$end eq ""} return
            lassign $end outcome reason at
            if {$outcome in {finished failed}} {
                set answered [dict get $e answered]
                if {$outcome eq "finished"} {
                    set outcome ended
                }
                if {$answered ne ""} {
                    set duration [expr {max(0, ($at - $answered) / 1000)}]
                }
            }
        } else {
            # Another device of ours took it: as the ring here ends live.
            set taker ""
            dict for {res when} $proceeds {
                if {$res ne $myJid} { set taker $when; break }
            }
            if {$taker ne "" && ![dict exists $proceeds $myJid]} {
                set outcome other_device
                set at $taker
            } elseif {$end ne ""} {
                lassign $end outcome reason at
                if {$outcome in {finished failed}} {
                    if {[dict exists $proceeds $myJid]} {
                        if {$outcome eq "finished"} { set outcome ended }
                        set duration [expr {max(0, ($at - [dict get $proceeds $myJid]) / 1000)}]
                    } else {
                        # Finished, so someone took it, and nobody's proceed:
                        # another device of ours, in a session the caller
                        # started directly ("The direct start").
                        set outcome other_device
                        set reason ""
                    }
                }
            } else {
                return
            }
            # $read: the archive was read up to its end (TellMissed).
            if {!$read && $outcome eq "missed" && ![$client has message]} {
                dict set MissedOpen $sid $at
                return
            }
            set msg [dict get $e msg]
            set from [xsearch $msg -get @from]
            if {[jid valid $from]} {
                if {[jid resource $from] ne "" && [$self FromRoomOccupant $from $msg]} {
                    dict set Observed $sid filed 1
                    return
                }
                if {[$self StrangerCall $from $msg]} {
                    dict set Observed $sid filed 1
                    # As one just taken back is (ObserveArchive): the hints may
                    # lack the caller, and the unlock judges again.
                    if {$outcome eq "missed" && ![dict size $proceeds] && ![$client has message]} {
                        $self Doubt $sid $from $msg [dict get $e proposed]
                        dict unset Doubted $sid
                    }
                    return
                }
            }
        }
        dict set Observed $sid filed 1
        set chat [dict get $e peer]
        if {![$client has message]} {
            if {$outcome eq "missed" && ![dict size $proceeds] && ![$self EncryptedPeer $chat]} {
                $self NoteMissed $sid $chat [dict get $e video] $reason $at
            }
            return
        }
        if {![catch {$client message CallLogged $chat $sid} logged] && $logged} return
        set record [dict create state $outcome direction $dir duration_ms $duration \
            video [dict get $e video] sid $sid reason $reason]
        jlog inform "call $sid with $chat ($dir) on another device or before this one came: $outcome"
        if {[catch {$client message LogCall $chat $record $at} err]} {
            jlog warn "call $sid not logged: $err"
        }
    }

    # How long a propose waited before it reached us, in microseconds on
    # our clock, read from the one <delay/> the message module trusts
    # (TrustedStamp: our server's stamp inside the offline or resume
    # window, or our own account's), so a caller cannot write our domain
    # on its own propose to log a missed call without ringing; "" when no
    # trusted stamp names an age, or the stamp is unreadable or in the
    # future. The stamp is written on the server's clock and the rule
    # hands it back on ours (trusted_stamp's server_offset_us, the offset
    # XEP-0202 measured): with the device's clock two minutes fast and no
    # offset, a propose the server held ten seconds would read as 130
    # seconds old here. In the call tier the rule
    # is the same proc's, over this module's own windows and offset
    # (StampWindow, CallTierOffset).
    method TrustedAge {stanza} {
        set from [xsearch $stanza -get @from]
        if {![jid valid $from]} { return "" }
        set chat [jid norm [jid bare $from]]
        if {[$client has message]} {
            set ts [$client message TrustedStamp $chat $stanza]
            if {$ts eq ""} { return "" }
            # Filed by the offset in force for the rows; judged by this
            # session's answer when it is in but waits for a run's end
            # (message.tcl VerdictOffset).
            set applied ""
            catch {set applied [$client message ServerOffset]}
            set verdict [$self KnownOffset]
            if {![string is wide -strict $applied]} { set applied 0 }
            if {![string is wide -strict $verdict]} { set verdict 0 }
            set ts [expr {min($ts + $applied - $verdict, [tacky::clock microseconds])}]
        } else {
            set ts [$self CallTierStamp $chat $stanza]
        }
        if {$ts eq ""} { return "" }
        return [expr {max(0, [tacky::clock microseconds] - $ts)}]
    }

    # The age past which a propose is missed without a ring: a ring, plus
    # StaleSkewAllowanceUs while no offset is known at all and this
    # session's answer is not in (the first session, a server without
    # urn:xmpp:time): that leaves the whole skew, and a propose within the
    # allowance rings as a live one. With an offset (this session's, or one
    # kept from an earlier session, the best guess for the stamp; one kept
    # that would age the propose is not believed before this session's
    # answer, HandleJmiPropose) the bound is the ring after the shift. The allowance is the skew
    # the message module forgives its windows (ResumeSkewUs). What a caller
    # writing our domain on its own propose can do is unchanged: outside
    # the windows the stamp is its claim and the propose rings; inside
    # them it could log a missed call only by backdating past this limit,
    # as it could past the ring before.
    method StaleLimitUs {} {
        set limit [expr {[$self RingMs] * 1000}]
        # Once any offset is known the bound is the ring after the shift;
        # the allowance stands in for an offset never learnt.
        if {![$self OffsetFresh] && [$self KnownOffset] eq ""} { incr limit $StaleSkewAllowanceUs }
        return $limit
    }

    # Whether this session's own XEP-0202 answer is in: the message
    # module's in the full tier, this module's in the call tier.
    method OffsetFresh {} {
        if {[$client has message]} {
            if {[catch {$client message ServerOffsetAnswered} fresh]} { return 0 }
            return $fresh
        }
        return $ServerOffsetFresh
    }

    # The offset as known in this tier: the message module's in the full
    # tier, CallTierOffset here; "" when none.
    method KnownOffset {} {
        if {[$client has message]} {
            if {[catch {$client message VerdictOffset} off]} { return "" }
            return $off
        }
        return [$self CallTierOffset]
    }

    # $us, a stamp on the server's clock, on ours, by the offset as known
    # in this tier (message.tcl FromServerClock in the full tier,
    # CallTierOffset here); as written when none is known.
    method FromServerClock {us} {
        if {$us eq ""} { return "" }
        set off [$self KnownOffset]
        if {![string is wide -strict $off]} { return $us }
        return [expr {$us - $off}]
    }

    # The inverse: $us on our clock, on the server's (the call tier's
    # archive cursor read back as a `start` bound, client.tcl).
    method ToServerClock {us} {
        if {$us eq ""} { return "" }
        set off [$self KnownOffset]
        if {![string is wide -strict $off]} { return $us }
        return [expr {$us + $off}]
    }

    # =========================================================================
    # The call tier's stamp windows (the file header, "The call tier")
    # =========================================================================
    # What message.tcl's LiveStamp keeps, kept here because the call tier
    # has no message module to keep it, and read by the same rule
    # (::tacky_message::trusted_stamp): our server's stamp is believed only
    # in the offline window, the flush of XEP-0160 offline storage after a
    # fresh session's initial presence, and our server's or our account's
    # only in the resume window, the queue a resumed stream resends. Each
    # ends OfflineWindowMs after the last stanza in (OfflineWindowCapMs at
    # the latest), at a drop, or at the first live message from another
    # party with no stamp the rule believes, as the message module's do.
    # What it cannot have is the previous session's last activity, kept in
    # the store (message/activity): its offline floor is the bound the
    # message module takes on an account's first session, the session's
    # start less OfflineFloorBoundUs. The floor keeps a row from sorting
    # under the whole history; for a propose, older than a ring is missed
    # however much older, and what bounds a caller writing our domain on
    # its own is the window, in the full tier as here.
    variable StampWindow {}
    variable StampTimer ""
    variable StampOpenMs 0
    variable StampLastMs 0
    variable StampSessionUs ""
    variable StampDropUs ""
    # The call tier's copy of what message.tcl's ServerOffset keeps: our
    # server's clock less ours in microseconds (XEP-0202), "" until read or
    # learnt; whether accounts.db was read for it (once, at first need);
    # whether this session's own answer is in (OffsetFresh).
    variable ServerOffsetUs ""
    variable ServerOffsetRead 0
    variable ServerOffsetFresh 0
    # What the stale verdict forgives while no offset is known
    # (StaleLimitUs): the skew message.tcl forgives its windows.
    typevariable StaleSkewAllowanceUs [expr {5 * 60 * 1000000}]

    method CallTierStamp {chat stanza} {
        set myJid [$client cget -jid]
        if {$myJid eq ""} { return "" }
        ::tacky_message::trusted_stamp $stanza [jid bare $myJid] \
            [dict replace $StampWindow chat $chat server_offset_us [$self CallTierOffset]]
    }

    # The offset in the call tier: this session's answer when in, else the
    # copy the full tier (or an earlier call-tier session) kept in
    # accounts.db, which this client has open as its -call-store
    # (serverclock.tcl call_store_offset); "" when none is known. The
    # account's own store, where the message module keeps its own, is shut.
    method CallTierOffset {} {
        if {$ServerOffsetUs ne ""} { return $ServerOffsetUs }
        if {$ServerOffsetRead} { return "" }
        set ServerOffsetRead 1
        set cs ""
        catch {set cs [$client cget -call-store]}
        set ServerOffsetUs [::tacky_serverclock::call_store_offset $cs [$client cget -jid]]
        return $ServerOffsetUs
    }

    # A fresh stream in the call tier (OnFreshStream): ask the server its
    # time, as the message module does at its <Ready>. The answer comes
    # after the flush that follows our presence as likely as before it, so
    # the verdict on a propose in the flush is made under StaleLimitUs's
    # allowance; what is learnt is kept in accounts.db for the next wake.
    method LearnCallTierOffset {} {
        set ServerOffsetFresh 0
        catch {$client caps time -slack 1 -command [mymethod OnCallTierTime] \
            -onerror [list apply {{e} {}}]}
    }

    method OnCallTierTime {answer} {
        set off [::tacky_serverclock::settle_offset \
            [expr {[dict get $answer offset_ms] * 1000}] [$self CallTierOffset] \
            [expr {[dict getdef $answer slack_ms 0] * 1000}]]
        if {$off eq ""} return
        set ServerOffsetUs $off
        set ServerOffsetFresh 1
        set cs ""
        catch {set cs [$client cget -call-store]}
        ::tacky_serverclock::keep_call_store_offset $cs [$client cget -jid] $ServerOffsetUs
    }

    # <Ready> (offline) or <Resumed> (resume).
    method OpenStampWindow {kind args} {
        $self CloseStampWindow
        set now [tacky::clock microseconds]
        if {$kind eq "resume"} {
            set StampWindow [dict create resume 1 \
                session_start_us $StampSessionUs resume_floor_us $StampDropUs]
        } else {
            set StampSessionUs $now
            set StampWindow [dict create offline 1 offline_floor_us \
                [expr {$now - $::tacky_message::OfflineFloorBoundUs}]]
        }
        set StampDropUs ""
        set StampOpenMs [tacky::clock milliseconds]
        set StampLastMs $StampOpenMs
        set StampTimer [tacky::clock after $::tacky_message::OfflineWindowMs [mymethod StampWindowTick]]
    }

    method StampWindowTick {} {
        set StampTimer ""
        set now [tacky::clock milliseconds]
        set quiet [expr {$now - $StampLastMs}]
        set wait [expr {min($::tacky_message::OfflineWindowMs - $quiet,
            $StampOpenMs + $::tacky_message::OfflineWindowCapMs - $now)}]
        if {$wait <= 0} {
            $self CloseStampWindow
            return
        }
        set StampTimer [tacky::clock after $wait [mymethod StampWindowTick]]
    }

    method CloseStampWindow {} {
        set StampWindow {}
        if {$StampTimer ne ""} {
            tacky::clock after cancel $StampTimer
            set StampTimer ""
        }
    }

    method NoteStampInbound {args} {
        set StampLastMs [tacky::clock milliseconds]
    }

    # The first drop since the last <Ready> or <Resumed>: what a resume
    # resends was queued after it.
    method OnStampDrop {args} {
        if {$StampDropUs eq ""} { set StampDropUs [tacky::clock microseconds] }
        $self CloseStampWindow
    }

    # Every message as it came in (client.tcl's <Message>, a carbon
    # unwrapped): it keeps the window open, and one from another party
    # that is no JMI message and carries no stamp the rule believes is
    # live, so what was held for us has been handed over.
    method OnStampMessage {stanza} {
        $self NoteStampInbound
        if {$StampWindow eq {}} return
        set from [xsearch $stanza -get @from]
        if {![jid valid $from] || [jid matches-bare $from [$client cget -jid]]} return
        if {[xsearch $stanza -get @type] eq "groupchat"} return
        if {[llength [xsearch $stanza * -ns urn:xmpp:jingle-message:0]]} return
        if {[$self CallTierStamp [jid norm [jid bare $from]] $stanza] ne ""} return
        $self CloseStampWindow
    }

    method HandleJmiRetract {stanza sid from} {
        if {![$self PeerMatches $sid $from]} return
        set call [dict get $Calls $sid]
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
    # <invite><jingle sid jid?/></invite> in a 1:1 chat (message.tcl
    # ParseCallInvite stores it as a call_invite row with the sid and no
    # room) rings, live and undelayed, as a XEP-0353 propose does: a call
    # ringing with that sid, its peer the JID the session-initiate will come
    # from (the <jingle/>'s jid, else the invite's sender), told as
    # <Incoming>. The stranger rule, the proxy block and one call at a time
    # hold as for a propose, but nothing answers a ring that does not
    # happen (XEP-0482 has no busy). `accept` sends the chat XEP-0482's
    # <accept id><jingle sid jid?/></accept> and waits for the initiate as
    # after a proceed; `reject` sends <reject id/>; the inviter's
    # <retract/> (message.tcl ApplyCallVerdict) stops the ring, missed,
    # and another device of ours answering it stops it, other_device
    # (OnInviteAnsweredElsewhere). The
    # answers go the way the invite came, sealed or in the clear
    # (groupcall SendToChat), and move its row to joined or declined.
    method OnInviteRing {chat ts} {
        if {[string match {*\?join} $chat] || [jid resource $chat] ne ""} return
        if {![$client has message]} return
        set at [$client message messagestore inviteAt $chat $ts]
        if {$at eq ""} return
        set inv [dict get $at invite]
        set sid [dict getdef $inv sid ""]
        set peer [dict getdef $inv peer ""]
        if {$sid eq "" || $peer eq "" || [dict exists $Calls $sid]} return
        set id [dict getdef $inv id ""]
        if {$id eq "" && [catch {$client message CallInviteRef $chat $ts} id]} { set id "" }
        if {$id eq ""} return
        # In the clear in a chat a driver seals, it is no peer's, as a
        # propose there is not (HandleJmiPropose).
        if {[dict getdef $inv clear 0] && [$self EncryptedPeer $chat]} {
            jlog inform "call invite $sid in the clear in the sealed chat $chat ignored"
            return
        }
        if {[tacky_stranger $client $chat [j message -type chat -from $peer] 1 1]} {
            jlog debug "call invite $sid from $chat not rung: calls from strangers are off"
            return
        }
        if {[$self Blocked] ne "" || [dict size $Calls] > 0} {
            jlog inform "call invite $sid from $chat not rung: [if {[dict size $Calls]} {string cat "a call is up"} else {$self Blocked}]"
            return
        }
        set video [expr {[dict getdef $inv video 0] ? 1 : 0}]
        dict set Calls $sid [$self NewCallDict $peer 0 ringing $video]
        dict set Calls $sid video_remote $video
        $self LearnGateway $sid
        dict set Calls $sid invite [dict create chat $chat ts $ts id $id \
            clear [dict getdef $inv clear 0] jingle_jid [dict getdef $inv jingle_jid ""]]
        $self ArmRingTimer $sid
        $client emit calls <Incoming> -sid $sid -from $chat -video $video
    }

    # The inviter took invite $id in $chat back: its ring, if it still rings
    # (or we accepted and no session came yet), is missed.
    method OnInviteRetracted {chat id} {
        dict for {sid call} $Calls {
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
        dict for {sid call} $Calls {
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
        set call [dict get $Calls $sid]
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
        if {[$client has groupcall]} {
            $client groupcall SendToChat $chat $node chat "" [dict get $inv clear]
        } else {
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
        set ns urn:xmpp:jingle-message:0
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
                        -ns urn:xmpp:jingle:apps:rtp:1 \
                        -media audio
                    if {$wantVideo} {
                        j description \
                            -ns urn:xmpp:jingle:apps:rtp:1 \
                            -media video
                    }
                }
                if {$device ne ""} {
                    j device -ns $NS_OMEMO_DTLS -id $device
                }
                foreach el $sasEls { j #as-is $el }
                if {$reason ne ""} {
                    j reason -ns urn:xmpp:jingle:1 { j $reason }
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
                       -ns urn:xmpp:jingle:apps:rtp:1 -gather node] {
            if {[xsearch $d -get @media] eq "video"} { return 1 }
        }
        return 0
    }

    # =========================================================================
    # Incoming Jingle IQ dispatch
    # =========================================================================

    method OnJingleIq {stanza} {
        set jingle [xsearch $stanza jingle -ns urn:xmpp:jingle:1 -get node]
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
        # never a call. The call tier has no jinglefile, and an initiate of
        # one is an unknown session like any other it never agreed to.
        if {![dict exists $Calls $sid] && [$client has jinglefile]
                && [$client jinglefile ClaimsJingle $jingle $sid $from]} {
            $client jinglefile OnJingleIq $stanza $jingle $action $sid $from
            return
        }

        # A held group-call initiate's sender says more about that sid: it
        # waits with the initiate (ResumeHeld), so no candidate is lost.
        if {[dict exists $HeldInitiates $sid]
                && [jid valid $from] && [jid norm $from] eq [dict get $HeldInitiates $sid from]
                && $action ne "session-initiate"} {
            if {[llength [dict get $HeldInitiates $sid rest]] >= $MAX_HELD_STANZAS} {
                $self IqError $stanza resource-constraint
                return
            }
            dict with HeldInitiates $sid { lappend rest $stanza }
            return
        }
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
        if {![dict get $Calls $sid jingle]} {
            $self IqError $stanza out-of-order
            return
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

    # An empty session-info is a ping (XEP-0166 §7.2.9) and is answered.
    # XEP-0167's informational payloads (§7) are applied and answered: the
    # peer's hold and mute land on the call and go out as <PeerState>,
    # <active/> clears both, and <ringing/> is the peer's device alerting,
    # as XEP-0353's <ringing/> is. A mute naming a content the session
    # lacks is bad-request; any other payload is unsupported-info, and
    # nothing of a stanza carrying one is applied.
    method HandleSessionInfo {stanza jingle sid} {
        set kids [dict get $jingle children]
        if {[llength $kids] == 1 && [dict get [lindex $kids 0] ns] eq $NS_GW_SAS
                && [dict get [lindex $kids 0] tag] eq "sas"} {
            $self HandleGatewaySas $stanza [lindex $kids 0] $sid
            return
        }
        set changes {}
        foreach p [dict get $jingle children] {
            set tag [dict get $p tag]
            if {[dict get $p ns] ne $NS_RTP_INFO
                    || $tag ni {active hold unhold mute unmute ringing}} {
                $self IqError $stanza unsupported-info
                return
            }
            switch -- $tag {
                active  { lappend changes peer_held 0 peer_audio_muted 0 peer_video_muted 0 }
                hold    { lappend changes peer_held 1 }
                unhold  { lappend changes peer_held 0 }
                ringing { lappend changes ringing 1 }
                mute - unmute {
                    set on [expr {$tag eq "mute"}]
                    if {[xsearch $p -get @name] eq ""} {
                        lappend changes peer_audio_muted $on peer_video_muted $on
                        continue
                    }
                    set name [$self KnownContent $sid $p]
                    if {$name eq ""} {
                        $self IqError $stanza bad-request
                        return
                    }
                    # A screen beside the camera is not the camera.
                    if {[dict getdef $Calls $sid contents $name screen ""] ne ""} continue
                    set media [dict get $Calls $sid contents $name media]
                    if {$media in {audio video}} {
                        lappend changes peer_${media}_muted $on
                    }
                }
            }
        }
        $self AckIq $stanza
        set before [$self PeerStateOf $sid]
        foreach {key value} $changes {
            if {$key eq "ringing"} {
                if {[dict get $Calls $sid initiator] && ![dict get $Calls $sid peer_ringing]} {
                    dict set Calls $sid peer_ringing 1
                    $client emit calls <Ringing> -sid $sid
                }
                continue
            }
            dict set Calls $sid $key $value
        }
        set after [$self PeerStateOf $sid]
        if {$after ne $before} {
            $client emit calls <PeerState> -sid $sid {*}$after
        }
    }

    method PeerStateOf {sid} {
        set call [dict get $Calls $sid]
        return [list -held [dict get $call peer_held] \
            -audio_muted [dict get $call peer_audio_muted] \
            -video_muted [dict get $call peer_video_muted]]
    }

    # content-modify (§7.2.4) changes who sends on a content. A direction
    # inside the one negotiated is taken -- we stop sending where we are no
    # longer a sender -- and one that would need media nobody negotiated
    # (a peer connection cannot grow a direction without an offer) is
    # answered with a contrary content-modify restoring the current one,
    # which the XEP allows. A content we do not have is bad-request.
    method HandleContentModify {stanza jingle sid} {
        set changes {}
        foreach c [dict get $jingle children] {
            if {[dict get $c tag] ne "content"} continue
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
            set content [dict get $Calls $sid contents $name]
            if {[calls_senders_within $senders [dict get $content negotiated]]} {
                dict set Calls $sid contents $name senders $senders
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

    # content-remove (§7.2.6): the content's media stops both ways. A
    # session left with no content is void and is terminated.
    method HandleContentRemove {stanza jingle sid} {
        set names {}
        foreach c [dict get $jingle children] {
            if {[dict get $c tag] ne "content"} continue
            set name [$self KnownContent $sid $c]
            if {$name eq ""} {
                $self IqError $stanza bad-request
                return
            }
            lappend names $name
        }
        $self AckIq $stanza
        # Our own content-add the peer takes back before answering it.
        set reneg [dict get $Calls $sid reneg]
        if {$reneg ne "" && [dict get $reneg by] eq "us"
                && [llength [calls_lsubtract $names [dict get $reneg names]]] == 0} {
            $self RefuseOwnAdd $sid "the peer removed the content"
            return
        }
        foreach name $names {
            dict set Calls $sid contents $name removed 1
        }
        if {[$self TwoVideoPeer $sid]} {
            dict set Calls $sid remote_jingle \
                [calls_jingle_without [dict get $Calls $sid remote_jingle] $names]
        }
        # A screen beside the camera: ours is let go now (the pc hears of it
        # in our own next offer), theirs is over.
        if {[dict get $Calls $sid share_name] in $names} {
            set names [calls_lsubtract $names [list [dict get $Calls $sid share_name]]]
            $self ScreenStop $sid
        }
        if {[dict get $Calls $sid peer_screen] in $names} { $self PeerScreenOver $sid }
        if {![dict exists $Calls $sid]} return
        set left 0
        dict for {name content} [dict get $Calls $sid contents] {
            if {![dict get $content removed]} { incr left }
        }
        if {$left == 0} {
            $self EndSession $sid [dict get $Calls $sid peer] success
            return
        }
        if {[llength $names]} { $self OfferRemoval $sid $names }
        $self ApplyLocalMedia $sid
    }

    # The name of the session's content a <content/> element refers to
    # (name, and creator when given), or "".
    method KnownContent {sid c} {
        set name [xsearch $c -get @name]
        if {![dict exists $Calls $sid contents $name]} { return "" }
        set creator [xsearch $c -get @creator]
        if {$creator ne "" && $creator ne [dict get $Calls $sid contents $name creator]} {
            return ""
        }
        return $name
    }

    # Record the contents of a session description (an initiate either
    # way, or the accept that may narrow its directions): name -> creator,
    # media, senders, the senders negotiated, and whether it was removed.
    method NoteContents {sid jingle} {
        foreach c [dict get $jingle children] {
            if {[dict get $c tag] ne "content"} continue
            set name [xsearch $c -get @name]
            if {$name eq ""} continue
            set senders [xsearch $c -get @senders]
            if {$senders ni {both initiator responder none}} { set senders both }
            set media [xsearch $c description -ns urn:xmpp:jingle:apps:rtp:1 -get @media]
            if {[dict exists $Calls $sid contents $name]} {
                # The accept: its directions are the ones negotiated, so
                # far as they stay inside the offer's.
                set offered [dict get $Calls $sid contents $name negotiated]
                if {![calls_senders_within $senders $offered]} { set senders $offered }
                dict set Calls $sid contents $name senders $senders
                dict set Calls $sid contents $name negotiated $senders
                continue
            }
            set creator [xsearch $c -get @creator]
            if {$creator ni {initiator responder}} { set creator initiator }
            dict set Calls $sid contents $name [dict create creator $creator \
                media $media senders $senders negotiated $senders removed 0 screen ""]
        }
    }

    # Whether we (send) or the peer (recv) may send $media on this call
    # by its contents' senders: some content of that media names that
    # party and was not removed. A call with no content of the media yet
    # (before the descriptions) is not held back by this.
    method ContentAllows {sid media direction} {
        set contents [dict get $Calls $sid contents]
        set mine [expr {[dict get $Calls $sid initiator] ? "initiator" : "responder"}]
        set theirs [expr {$mine eq "initiator" ? "responder" : "initiator"}]
        set party [expr {$direction eq "send" ? $mine : $theirs}]
        set seen 0
        dict for {name content} $contents {
            if {[dict get $content media] ne $media || [dict getdef $content screen ""] ne ""} continue
            set seen 1
            if {[dict get $content removed]} continue
            if {[dict get $content senders] in [list both $party]} { return 1 }
        }
        return [expr {!$seen}]
    }

    # Bring the backend in line with what this call may send and hear
    # now: hold, mute and the contents' directions (content-modify,
    # content-remove). The
    # mic and the speaker go through their gain, since a pc cannot drop a
    # direction without renegotiating, and the camera through
    # setVideoEnabled; a backend whose host owns its devices (no
    # audioVolume) is left to the host.
    method ApplyLocalMedia {sid} {
        if {![dict exists $Calls $sid]} return
        set call [dict get $Calls $sid]
        set pc [dict get $call pc]
        if {$pc eq -1} return
        set audioSend [$self MaySend $sid audio]
        set audioHear [$self MayHear $sid audio]
        if {[dict get $call track] ne -1 && [::tacky::media capability audioVolume]} {
            set backend [$client cget -owner]
            ::tacky::media setAudioVolume $pc -kind capture \
                -volume [expr {$audioSend ? [$backend audio get_volume -kind capture] : 0.0}]
            ::tacky::media setAudioVolume $pc -kind playback \
                -volume [expr {$audioHear ? [$backend audio get_volume -kind playback] : 0.0}]
        }
        if {[dict get $call vsend]} {
            ::tacky::media setVideoEnabled $pc -on [$self MaySend $sid video]
        }
        $self ApplyScreen $sid
    }

    # And our own hold and mute (set_hold, set_mute): held, we neither
    # send nor listen; muted, that medium is not sent.
    method MaySend {sid media} {
        set call [dict get $Calls $sid]
        if {[dict get $call held] || [dict get $call ${media}_muted]} { return 0 }
        return [$self ContentAllows $sid $media send]
    }

    method MayHear {sid media} {
        if {[dict get $Calls $sid held]} { return 0 }
        return [$self ContentAllows $sid $media recv]
    }

    # {creator name ?transport?} of each <content/> in a jingle node, for
    # an answer that names them back. With $withTransport the content's
    # transport element rides along, as a transport-reject quotes it.
    method ContentRefs {jingle {withTransport 0}} {
        set out {}
        foreach c [dict get $jingle children] {
            if {[dict get $c tag] ne "content"} continue
            set creator [xsearch $c -get @creator]
            set name [xsearch $c -get @name]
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
        set jingle [j jingle -ns urn:xmpp:jingle:1 {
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
        dict set jingle attrs action $action
        dict set jingle attrs sid $sid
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
                    set muji [llength [xsearch $jingle muji -ns urn:xmpp:jingle:muji:0]]
                    $self IqError $stanza [expr {$muji ? "unknown-session" : "service-unavailable"}]
                    return
                }
            }
        }
        set call [dict get $Calls $sid]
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
            if {![$self TeardownMedia $sid]} return
            $self Finish $sid failed "session-initiate names another initiator" Failed
            return
        }
        # A sealed fingerprint is opened first, then held against what the
        # caller committed to (CheckSasBinding); either failing ends the
        # call here, with the peer told why, before any media exists.
        set opened [$self OpenFingerprints $sid $jingle $from]
        if {[lindex $opened 0] eq "failed"} {
            dict set Calls $sid peer $from
            dict set Calls $sid jingle 1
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
            dict set Calls $sid peer $from
            dict set Calls $sid jingle 1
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
            if {![$self TeardownMedia $sid]} return
            $self Finish $sid failed "malformed session-initiate: $sdp" Failed
            return
        }
        # A Matrix peer's offer is applied as it came, the Jingle view
        # having passed the checks above (the seam, "The signalling seam").
        if {[dict exists $stanza remote_sdp]} { set sdp [dict get $stanza remote_sdp] }
        jlog debug "SDP offer from $from (sid=$sid)\n$sdp"
        dict set Calls $sid peer $from
        dict set Calls $sid state new
        dict set Calls $sid jingle 1
        dict set Calls $sid remote_jingle $filtered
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
        if {![dict exists $Calls $sid]} return
        if {[set iceServers [$self RelayServers $sid $iceServers]] eq "-"} return
        if {[catch {$self SetUpIncomingMedia $sid $sdp $iceServers} err]} {
            $self MediaSetupFailed $sid $err
        }
    }

    method SetUpIncomingMedia {sid sdp iceServers} {
        # A fingerprint the offer lacked and a transport-info brought
        # while the fetch ran (XEP-0320 allows either) goes into the offer
        # before it is applied.
        if {[dict get $Calls $sid pending_fingerprints] ne ""} {
            set merged [calls_merge_fingerprints [dict get $Calls $sid remote_jingle] \
                [dict get $Calls $sid pending_fingerprints]]
            if {![catch {::jinglesdp::to_sdp $merged -initiator 1} again]} {
                set sdp $again
                dict set Calls $sid remote_jingle $merged
            }
        }
        set pc [$self CreatePc $sid $iceServers]
        # Apply the offer; `track` events fire async to drive AttachMedia.
        # A backend that rejects it reports an error, and OnMediaError has
        # already emitted <Failed>, terminated and cleaned up by the time
        # this returns — hence the re-check below.
        dict unset SdpErrors $sid
        ::tacky::media setRemoteDescription $pc -sdp $sdp -type offer
        if {![dict exists $Calls $sid]} return
        $self TakeSdpError $sid
        # An `autoAnswer` backend has applied its own answer as part of
        # setRemoteDescription(offer) and calling setLocalDescription now
        # would run in signaling state Stable, where an unspecified type
        # means Offer — generating a fresh offer that silently overwrites
        # that answer. libdatachannel does this
        # (config.disableAutoNegotiation is false by default); libwebrtc
        # does not, and needs the explicit answer.
        if {![::tacky::media capability autoAnswer]} {
            ::tacky::media setLocalDescription $pc -type answer
            if {![dict exists $Calls $sid]} return
        }
        $self DrainRemoteCandidates $sid
    }

    # The candidates that arrived (and were buffered) before a remote
    # description was on this side's pc go to it in the order they came:
    # the callee's right after the offer is applied (StartIncomingMedia),
    # the caller's after the answer (HandleSessionAccept), since a callee
    # that trickles before our session-initiate reaches it, or before its
    # own accept, has nothing to wait for. A rejected one isn't fatal to a
    # description that just applied cleanly; OnMediaError logs and skips
    # it.
    method DrainRemoteCandidates {sid} {
        if {![dict exists $Calls $sid pending_remote_candidates]} return
        set pc [dict get $Calls $sid pc]
        foreach entry [dict get $Calls $sid pending_remote_candidates] {
            lassign $entry name full
            if {![dict exists $Calls $sid contents $name]} {
                jlog debug "call $sid: a held candidate for content '$name', not the session's, dropped"
                continue
            }
            ::tacky::media addRemoteCandidate $pc \
                -candidate $full -mid $name
        }
        dict unset Calls $sid pending_remote_candidates
    }

    method HandleSessionAccept {stanza jingle sid from} {
        set call [dict get $Calls $sid]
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
        if {[dict get $Calls $sid pending_fingerprints] ne ""} {
            set jingle [calls_merge_fingerprints $jingle [dict get $Calls $sid pending_fingerprints]]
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
        } elseif {[dict get $Calls $sid local_sdp] ne ""} {
            # The answer keeps every m-line of the offer, in the offer's
            # order whatever the accept's, those of the contents left out
            # rejected (RFC 3264 6), as a content-accept of some of ours has
            # it (HandleContentAccept).
            set jingle [calls_jingle_without $jingle $left]
            set sdp [calls_sdp_align $sdp [dict get $Calls $sid local_sdp] $left]
        }
        # applying_accept tells OnMediaError that a refusal reported
        # while the call is on the stack is this handler's to act on; it
        # goes on every path, a backend that throws (gone under us)
        # included, or a later refusal would be ignored for good.
        dict set Calls $sid applying_accept 1
        dict unset SdpErrors $sid
        set raised [catch {
            ::tacky::media setRemoteDescription $pc -sdp $sdp -type answer
        } thrown]
        if {![dict exists $Calls $sid]} return
        dict unset Calls $sid applying_accept
        set err [$self TakeSdpError $sid]
        if {$raised && $err eq ""} { set err $thrown }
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
        dict set Calls $sid accepted 1
        if {[dict get $Calls $sid direct] == 1} { $self DirectTaken $sid }
        dict set Calls $sid remote_jingle $jingle
        $self NoteContents $sid $jingle
        $self NoteRemoteIce $sid $jingle
        if {$why eq ""} { foreach name $left { dict unset Calls $sid contents $name } }
        dict set Calls $sid video_remote [lindex [$self VideoSenders $sid] 1]
        $self AckIq $stanza
        $self DrainRemoteCandidates $sid
        $self ReleaseRtcpCandidates $sid $sdp
        if {$why eq "" && [llength $left]} { $self VideoLeftOut $sid }
        $self TellStanding $sid
        $self RenegSettled $sid
    }

    # A call that went to another device after a direct start was given up:
    # the hold and the mutes set meanwhile were told to the first one, so the
    # one that took the call is told what stands.
    method TellStanding {sid} {
        if {![dict exists $Calls $sid] || ![dict get $Calls $sid direct_try]} return
        if {[dict get $Calls $sid held]} {
            $self SendSessionInfo $sid [list [j hold -ns $NS_RTP_INFO]]
        }
        foreach media {audio video} {
            if {[dict exists $Calls $sid] && [dict get $Calls $sid ${media}_muted]} { $self TellMute $sid $media }
        }
    }

    # {why left} of the peer's session-accept $jingle: `left` the contents
    # of our offer it does not take (XEP-0166 7.2.8 asks for one or more,
    # not for all): not named, or named without an RTP description or an
    # ice-udp transport, which makes no line of the answer (jinglesdp); and `why` it cannot be taken, "" when it can: a content
    # we did not offer, one named twice, or no audio, without which there is
    # no call.
    method AcceptedContents {sid jingle} {
        set offered [dict get $Calls $sid contents]
        # Before our offer is out there is nothing to hold it against; the
        # backend has the say then, as it had.
        if {![dict size $offered]} { return [list "" {}] }
        set names {}
        set taken {}
        set audio 0
        foreach c [dict get $jingle children] {
            if {[dict get $c tag] ne "content"} continue
            set name [xsearch $c -get @name]
            if {![dict exists $offered $name]} { return [list "content '$name' was not offered" {}] }
            if {$name in $names} { return [list "content '$name' is named twice" {}] }
            lappend names $name
            if {[xsearch $c description -ns $::tacky_jingle::NS_RTP -get node] eq ""
                    || [xsearch $c transport -ns $NS_ICE_UDP -get node] eq ""} continue
            lappend taken $name
            if {[dict get $offered $name media] eq "audio"} { set audio 1 }
        }
        if {!$audio} { return [list "it takes no audio" {}] }
        list "" [calls_lsubtract [dict keys $offered] $taken]
    }

    # Our video call's accept left the video out: a voice call, and the host
    # is told so (<Renegotiated>), its flags and a native backend's as after
    # a content-reject. A backend that renegotiates let the rejected line's
    # camera go; another holds it until the pc closes, so it is turned off.
    method VideoLeftOut {sid} {
        if {[$self NativeBackend] && [dict get $Calls $sid vsend]
                && ![::tacky::media capability renegotiate]} {
            ::tacky::media setVideoEnabled [dict get $Calls $sid pc] -on 0
            if {![dict exists $Calls $sid]} return
        }
        $self Renegotiated $sid
    }

    # The peer's answer is applied: whether it multiplexes RTCP (its SDP
    # has a=rtcp-mux, which jinglesdp writes for <rtcp-mux/> or a BUNDLE
    # group) decides what becomes of the RTCP candidates OnLocalCandidate
    # held, and of any still to come.
    method ReleaseRtcpCandidates {sid sdp} {
        if {![dict exists $Calls $sid]} return
        set mux [regexp -line {^a=rtcp-mux\r?$} $sdp]
        dict set Calls $sid remote_rtcp_mux $mux
        set held [dict getdef [dict get $Calls $sid] held_rtcp {}]
        dict unset Calls $sid held_rtcp
        if {$mux} return
        foreach c $held {
            if {![dict exists $Calls $sid]} return
            $self OnLocalCandidate $sid {*}$c
        }
    }

    # Trickled candidates (XEP-0176), and what else a transport-info may
    # carry: new credentials, which are an ICE restart (§5.4 -- the peer
    # generated a new ufrag and pwd), and a DTLS fingerprint (XEP-0320
    # lets one travel here rather than in the description).
    #
    # A restart is followed where the backend can renegotiate (the
    # iceRestart capability): the peer's last description with the new
    # credentials and candidates is applied, as the offer it is on the
    # callee's side and as the answer to a new offer of ours on the
    # caller's (FollowIceRestart), and our credentials go back in a
    # transport-info (OnLocalDescription).
    # A backend that cannot is told nothing, and the new generation's
    # candidates are not handed to an agent still on the old credentials;
    # the call is warned and lives or dies on the old path. A caller whose
    # backend can starts one itself when the path breaks (RestartIce).
    method HandleTransportInfo {stanza jingle sid from} {
        # Once the session is on the wire every content named has to be
        # one of its own, the creator too when given, as for content-modify
        # and content-remove: a candidate for a content never negotiated
        # has no m-section to go to, and is refused before anything is
        # applied. Before that (a Matrix peer's candidates ahead of its
        # offer) they are held, and DrainRemoteCandidates drops the ones
        # the session turns out not to have.
        foreach c [dict get $jingle children] {
            if {![dict get $Calls $sid jingle]} break
            if {[dict get $c tag] ne "content"} continue
            if {[$self KnownContent $sid $c] eq ""} {
                jlog debug "transport-info from $from (sid=$sid): content '[xsearch $c -get @name]' is not the session's"
                $self IqError $stanza bad-request
                return
            }
        }
        if {[calls_first_fingerprint $jingle] ne ""
                || [xsearch $jingle content transport fingerprint \
                        -ns $NS_OMEMO_DTLS -get node] ne ""} {
            if {![$self TakeTransportFingerprint $stanza $jingle $sid $from]} return
            if {![dict exists $Calls $sid]} return
        }
        set pc [dict get $Calls $sid pc]
        # A candidate has nowhere to go until a remote description is on
        # the pc: none at all while it is -1 (the JMI window, the extdisco
        # fetch), and on the caller's side none until the session-accept
        # is applied -- a pc holding only our offer rejects it. Both are
        # buffered in arrival order; DrainRemoteCandidates empties the
        # buffer once the description is applied.
        set hold [expr {$pc eq -1 || ([dict get $Calls $sid initiator]
                                      && ![dict get $Calls $sid accepted])}]
        set restart {}
        set remoteIce [dict get $Calls $sid remote_ice]
        xsearch $jingle content -script content {
            set name [xsearch $content -get @name]
            set transport [xsearch $content transport \
                -ns urn:xmpp:jingle:transports:ice-udp:1 -get node]
            if {$transport eq ""} continue
            lassign [xsearch $transport -get {@ufrag @pwd}] ufrag pwd
            # A restart is new credentials, both of them. A transport that
            # repeats the peer's ufrag without its pwd is no restart: its
            # candidates go to the agent as ever. One naming another ufrag
            # without a pwd cannot be followed, and its candidates belong
            # to credentials the agent does not have.
            if {$ufrag ne "" && [dict exists $remoteIce $name]} {
                set known [dict get $remoteIce $name]
                if {$pwd ne "" && [list $ufrag $pwd] ne $known} {
                    dict set restart $name $transport
                    continue
                }
                if {$pwd eq "" && $ufrag ne [lindex $known 0]} {
                    jlog debug "transport-info: candidates under an unknown ufrag without a pwd skipped"
                    continue
                }
            }
            xsearch $transport candidate -script cand {
                if {[catch {::jinglesdp::CandidateToSdp $cand} value]} {
                    jlog debug "transport-info: skipping unusable candidate"
                    continue
                }
                set full "candidate:$value"
                if {$hold} {
                    set buffered {}
                    if {[dict exists $Calls $sid pending_remote_candidates]} {
                        set buffered [dict get $Calls $sid pending_remote_candidates]
                    }
                    if {[llength $buffered] >= $MAX_PENDING_CANDIDATES} {
                        jlog debug "transport-info: candidate buffer full"
                        continue
                    }
                    dict update Calls $sid call {
                        dict lappend call pending_remote_candidates \
                            [list $name $full]
                    }
                } else {
                    ::tacky::media addRemoteCandidate $pc \
                        -candidate $full -mid $name
                }
            }
        }
        $self AckIq $stanza
        if {[dict size $restart]} {
            $self FollowIceRestart $sid $restart
        }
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
        set call [dict get $Calls $sid]
        set pc [dict get $call pc]
        if {$pc eq -1 || [dict get $call remote_jingle] eq ""
                || ![::tacky::media capability iceRestart]} {
            jlog inform "call $sid: the peer restarted ICE, which this backend cannot follow"
            $client emit calls <Warning> -sid $sid \
                -reason "the peer restarted ICE; this media backend cannot follow"
            return
        }
        # The pc has another offer on it: after that one (RenegNext). Ours
        # that lost to the peer's action goes back now.
        if {[$self TwoVideoPeer $sid] && [$self RenegBusy $sid] && ![$self YieldLost $sid]} {
            dict set Calls $sid restart_held \
                [calls_join_restarts [dict get $call restart_held] $restart]
            return
        }
        set call [dict get $Calls $sid]
        set remote [calls_replace_transports [dict get $call remote_jingle] $restart]
        # The description keeps its author: the initiator's offer on the
        # callee's side, the responder's answer on the caller's.
        set author [expr {[dict get $call initiator] ? 0 : 1}]
        if {[catch {::jinglesdp::to_sdp $remote -initiator $author} sdp]} {
            $client emit calls <Warning> -sid $sid -reason "ICE restart not applied: $sdp"
            return
        }
        dict set Calls $sid remote_jingle $remote
        $self NoteRemoteIce $sid $remote
        $self ArmRestartWait $sid
        # The peer's answer to our own restart: our offer is set already.
        if {[dict get $call restarting] == 3} {
            dict set Calls $sid restart_answer $sdp
            $self ApplyRestartAnswer $sid
            return
        }
        dict set Calls $sid restarting 1
        if {[dict get $call initiator]} {
            dict set Calls $sid restart_answer $sdp
            ::tacky::media setLocalDescription $pc -type offer
            return
        }
        # The offer keeps every line of the last description, as above.
        if {[dict get $call local_sdp] ne ""} {
            set sdp [calls_sdp_align $sdp [dict get $call local_sdp] {} [$self NextSdpVersion $sid]]
        }
        dict unset SdpErrors $sid
        ::tacky::media setRemoteDescription $pc -sdp $sdp -type offer
        if {![dict exists $Calls $sid]} return
        if {[$self TakeSdpError $sid] ne ""} {
            dict set Calls $sid restarting 0
            return
        }
        if {![::tacky::media capability autoAnswer]} {
            ::tacky::media setLocalDescription $pc -type answer
        }
    }

    # The caller's restart, its new offer set: the peer's description with
    # the new credentials goes on as the answer, and our credentials go
    # back to the peer.
    method ApplyRestartAnswer {sid} {
        set pc [dict get $Calls $sid pc]
        set sdp [dict get $Calls $sid restart_answer]
        dict set Calls $sid restart_answer ""
        dict set Calls $sid restarting 0
        $self RenegSettled $sid
        if {$sdp eq ""} return
        # Our offer keeps the line of a video that was left out, rejected or
        # removed, which the session's description no longer has.
        set sdp [calls_sdp_align $sdp [dict get $Calls $sid local_sdp] {} [$self NextSdpVersion $sid]]
        dict unset SdpErrors $sid
        ::tacky::media setRemoteDescription $pc -sdp $sdp -type answer
        if {![dict exists $Calls $sid]} return
        if {[$self TakeSdpError $sid] ne ""} return
        $self SendIceCredentials $sid
    }

    # Our current credentials, one transport-info with a content per
    # content we hold credentials for and no candidate: the answer to the
    # peer's ICE restart. Our new candidates trickle after it.
    method SendIceCredentials {sid} {
        set call [dict get $Calls $sid]
        set jingle [j jingle -ns urn:xmpp:jingle:1 {
            dict for {name cred} [dict get $call local_ice] {
                lassign $cred ufrag pwd
                set creator initiator
                if {[dict exists $call contents $name creator]} {
                    set creator [dict get $call contents $name creator]
                }
                j content -creator $creator -name $name {
                    j transport -ns urn:xmpp:jingle:transports:ice-udp:1 \
                        -ufrag $ufrag -pwd $pwd
                }
            }
        }]
        dict set jingle attrs action transport-info
        dict set jingle attrs sid $sid
        $self SendJingle $sid $jingle
    }

    method NoteRemoteIce {sid jingle} {
        dict set Calls $sid remote_ice [calls_ice_credentials $jingle]
    }

    # A DTLS fingerprint in a transport-info (XEP-0320), sealed or not.
    # The first one known for the call is the peer's: it is opened as a
    # description's would be, counts for the SAS, and waits to go into the
    # description it was missing from. The same one again is nothing new;
    # a different one mid-call is a key swapped under the session and
    # fails it closed. Returns 0 when the stanza has been answered.
    method TakeTransportFingerprint {stanza jingle sid from} {
        # Only the contents that carry one: a content with no fingerprint
        # beside a sealed one is not a seal being stripped here.
        set kids {}
        foreach c [dict get $jingle children] {
            if {[dict get $c tag] ne "content"} continue
            if {[xsearch $c transport fingerprint -get node] ne ""} { lappend kids $c }
        }
        set only $jingle
        dict set only children $kids
        set known [dict get $Calls $sid dtls_remote]
        if {$known eq ""} {
            set opened [$self OpenFingerprints $sid $only $from]
        } else {
            set opened [jingle_open_fingerprints $client $only [jid bare $from]]
        }
        if {[lindex $opened 0] eq "failed"} {
            $self AckIq $stanza
            $self FailCall $sid [lindex $opened 1] security-error "" \
                [expr {[lindex $opened 2] ne "heal"}]
            return 0
        }
        set plain [lindex $opened 1]
        set fp [calls_first_fingerprint $plain]
        if {$known ne "" && [string toupper $fp] ne [string toupper $known]} {
            $self AckIq $stanza
            $self FailCall $sid "the peer's DTLS fingerprint changed in a transport-info" security-error
            return 0
        }
        # Another content's: counted for the SAS while it
        # is not fixed, a key swapped under it once it is.
        if {$known ne ""} {
            set why [$self NoteRemoteFingerprints $sid [calls_fingerprints $plain]]
            if {$why ne ""} {
                $self AckIq $stanza
                $self FailCall $sid "the peer's DTLS fingerprint changed in a transport-info: $why" security-error
                return 0
            }
        }
        if {$known eq ""} {
            set byName {}
            foreach c [dict get $plain children] {
                set node [xsearch $c transport fingerprint -ns $NS_DTLS -get node]
                if {$node ne ""} { dict set byName [xsearch $c -get @name] $node }
            }
            dict set Calls $sid pending_fingerprints $byName
        }
        return 1
    }

    method HandleSessionTerminate {stanza jingle sid from} {
        # The sender was checked before anything was acked (OnJingleIq).
        $self AckIq $stanza
        if {[$self DirectRefused $sid $jingle]} return
        if {![$self TeardownMedia $sid]} return
        # The peer's <reason/> child names why (XEP-0166 §7.4): one of
        # FAULTS fails the call; otherwise a peer that ends a call it never
        # let connect declined it if we called, and took its call back if
        # we were the one ringing.
        set reason [lindex [lsearch -all -inline -not -exact \
            [xsearch $jingle reason * -gather tag] text] 0]
        if {$reason in $FAULTS} {
            if {$reason eq "security-error" && [dict get $Calls $sid group] ne ""} {
                dict set SealFailed $sid 1
            }
            set why "the peer reported $reason"
            set text [xsearch $jingle reason text -get body]
            if {$text ne ""} { append why ": $text" }
            $self Finish $sid failed $why Failed
            return
        }
        set ifUnanswered [expr {[dict get $Calls $sid initiator] ? "declined" : "missed"}]
        if {$reason in {decline busy}} { set ifUnanswered declined }
        # A callee in another call: busy, for the caller (since 1.3.0).
        if {$reason eq "busy" && [dict get $Calls $sid initiator]} { set ifUnanswered busy }
        set call [dict get $Calls $sid]
        if {[dict get $call state] eq "ringing" && $ifUnanswered eq "missed"} {
            $self NoteMissed $sid $from [dict get $call video_remote] retracted
        }
        $self Finish $sid [$self Outcome $sid $ifUnanswered] $reason
    }

    # =========================================================================
    # Helpers
    # =========================================================================

    # A session-initiate carrying <muji room/>, for a sid we do not hold:
    # groupcall says whether its sender is a participant of that room's
    # call with no leg to us yet. `opened`: a callee leg in `proceeded` now
    # exists, and the normal path takes it from there; `held`: the IQ waits
    # (ResumeHeld / RefuseHeld); anything else refuses it.
    # The call tier has no groupcall (the file header, "The call tier"): a
    # room's call is not answered there, and its initiate is refused.
    method OpenGroupLeg {stanza jingle sid from} {
        set room [xsearch $jingle muji -ns urn:xmpp:jingle:muji:0 -get @room]
        if {$room eq "" || ![jid valid $room] || $sid eq ""
                || [dict exists $Calls $sid] || [dict exists $HeldInitiates $sid]
                || ![jid valid $from] || [jid resource $from] eq ""} { return "" }
        if {![$client has groupcall]} {
            jlog inform "group-call initiate from $from (sid=$sid) refused: the call tier holds no group call"
            return ""
        }
        set hasVideo 0
        xsearch $jingle content -script content {
            set d [xsearch $content description \
                -ns urn:xmpp:jingle:apps:rtp:1 -get node]
            if {$d ne "" && [xsearch $d -get @media] eq "video"} { set hasVideo 1 }
        }
        if {[catch {$client groupcall AcceptSession \
                -room $room -peer $from -sid $sid -video $hasVideo} answer]} {
            jlog warn "group-call initiate from $from (sid=$sid): $answer"
            return ""
        }
        if {$answer eq "hold"} {
            dict set HeldInitiates $sid [dict create from [jid norm $from] \
                initiate [list $stanza $jingle] rest {}]
            return held
        }
        if {$answer eq ""} { return "" }
        dict set Calls $sid [$self NewCallDict $from 0 proceeded \
            [expr {$answer ? 1 : 0}] [jid norm [jid bare $room]]]
        dict set Calls $sid video_remote $hasVideo
        $self LearnGateway $sid
        # Sealed when both of us announced a device in the room (the file
        # header, "Group-call legs"); the fingerprint is opened next.
        if {![catch {$client groupcall PeerDevice -room $room -peer $from} dev]} {
            $self NoteLegDevice $sid $dev
        }
        # The call's mute and camera, as on a leg we dial.
        catch {$client groupcall LegOpened -room $room -sid $sid}
        if {![dict exists $Calls $sid]} { return "" }
        $self ArmSetupTimer $sid
        return opened
    }

    # groupcall settled a held initiate: taken up again, as if it had just
    # arrived, then whatever its sender sent meanwhile.
    method ResumeHeld {sid} {
        if {![dict exists $HeldInitiates $sid]} return
        set held [dict get $HeldInitiates $sid]
        dict unset HeldInitiates $sid
        lassign [dict get $held initiate] stanza jingle
        $self HandleSessionInitiate $stanza $jingle $sid [xsearch $stanza -get @from]
        foreach later [dict get $held rest] { $self OnJingleIq $later }
    }

    # ... or refused: the initiate as an unknown sid, and the rest with it.
    method RefuseHeld {sid} {
        if {![dict exists $HeldInitiates $sid]} return
        set held [dict get $HeldInitiates $sid]
        dict unset HeldInitiates $sid
        $self IqError [lindex [dict get $held initiate] 0] unknown-session
        foreach later [dict get $held rest] { $self IqError $later unknown-session }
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
            set sid [xsearch $stanza jingle -ns urn:xmpp:jingle:1 -get @sid]
            jlog debug "call $sid: a [dict get $stanza driver_call] peer's action refused: $condition"
            catch {{*}[$self DriverCmd [dict get $stanza driver_call]] Refused $sid $condition}
            return
        }
        jingle_iq_error $client $stanza $condition
    }

    # Cancel a call that never got past our own <propose>. There is no
    # session to terminate yet, so XEP-0353 wants a retract.
    # Is an unknown session-initiate from $from crossing one of ours to the
    # same resource, and the one that loses (the higher sid, i;octet)?
    method CrossesOurInitiate {sid from} {
        dict for {ours call} $Calls {
            if {![dict get $call initiator] || ![dict get $call jingle]} continue
            if {[dict get $call peer] ne $from} continue
            if {[string compare $sid $ours] > 0} { return 1 }
        }
        return 0
    }

    method RetractProposed {sid peer} {
        if {![$self DropDirect $sid cancel]} return
        set peer [jid bare $peer]
        if {[$self DropUnsaid $sid] eq ""} {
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
        foreach sid [dict keys $Calls] {
            if {[catch {$self reject -sid $sid -reason gone} err]} {
                jlog warn "call $sid: ending it on close: $err"
                catch {$self TeardownMedia $sid}
                catch {$self Cleanup $sid}
            }
        }
    }

    # A fresh (non-resumed) stream invalidates every sid we hold: nothing can
    # route back to a session that died with the old stream. Resumption never
    # lands here, and a plain disconnect is deliberately left alone - the
    # media path is peer to peer and can outlive the outage. What only rings
    # is no session: ours is taken back at the peer's devices, theirs rings
    # on, one call to the host. Its ring's end, a word that comes live or the
    # archive's (ObserveArchive) ends it, and our <proceed/> goes from the
    # resource we have by then.
    method OnFreshStream {args} {
        set ListGivenUp 0
        foreach sid [dict keys $Calls] {
            if {![dict exists $Calls $sid]} continue
            set call [dict get $Calls $sid]
            if {[dict get $call state] eq "ringing"} continue
            if {[dict exists $Unsaid $sid]} {
                $self AwaitListing $sid [lindex [dict get $Unsaid $sid] 0]
                continue
            }
            # A direct start's is Finish's to send.
            if {[dict get $call state] eq "proposed" && [dict get $call direct] != 1} {
                set peer [jid bare [dict get $call peer]]
                $self SendJmi $peer $sid [$self BuildJmiMessage $peer retract $sid 0]
            }
            if {![$self TeardownMedia $sid]} continue
            $self Finish $sid [$self Outcome $sid failed] "stream lost"
        }
        # The call tier measures the server's clock itself (the full
        # tier's message module does it at its own <Ready>).
        if {![$client has message]} { $self LearnCallTierOffset }
        $self AwaitRoster
    }

    # Whether a JMI message's propose would be turned away as a stranger's
    # on the roster as stored: only that waits for the session's fetch,
    # and what comes after it waits behind it (Deferred), so that a
    # retract or another device's answer is read after its propose.
    method NeedsRoster {msg} {
        if {[xsearch $msg propose -ns urn:xmpp:jingle-message:0 -get node] eq ""} { return 0 }
        set from [xsearch $msg -get @from]
        if {![jid valid $from] || [jid matches-bare $from [$client cget -jid]]} { return 0 }
        if {![$client has message]} {
            return [$self HintsStranger $from]
        }
        tacky_stranger $client [jid bare $from] $msg 1 1
    }

    # The hints' word on a caller, in the call tier; where they cannot be
    # read nobody rings, and the call leaves its trace for the unlock (Doubt).
    method HintsStranger {from} {
        if {[catch {$client CallStranger $from} blocked opts]} {
            if {[lrange [dict get $opts -errorcode] 0 1] eq "TCL LOOKUP"} { return 0 }
            jlog warn "call tier: whether $from is a stranger could not be told, not rung: $blocked"
            return 1
        }
        return [expr {$blocked eq "1"}]
    }

    # Whether the call $msg proposes from $from is turned away: by the
    # message module's rule, in the call tier by the hints', whatever they
    # may lack (Doubt).
    method StrangerCall {from msg} {
        if {![$client has message]} {
            return [$self HintsStranger $from]
        }
        tacky_stranger $client [jid bare $from] $msg 1 1
    }

    # The call tier turned $from's call away, its propose $msg, rung since
    # $at: where the hints may lack the caller it is kept for the unlock to
    # judge and for a later answer to name them (Rejudge).
    method Doubt {sid from msg at} {
        if {[$client CallersSure] || [dict exists $Doubted $sid]} return
        if {[dict size $Doubted] >= $REFUSED_MAX} {
            dict unset Doubted [lindex [dict keys $Doubted] 0]
        }
        dict set Doubted $sid [dict create msg $msg from $from at $at]
        $client CallUnsure [jid bare $from] $sid [$self ProposeHasVideo \
            [xsearch $msg propose -ns urn:xmpp:jingle-message:0 -get node]] $at
    }

    # A later word on a call turned away: given up by its caller, it rings
    # no more and stays a missed call; answered or turned away by a device
    # of ours, it was none.
    method DoubtOver {action sid from} {
        if {[$client has message] || ![jid valid $from]} return
        set own [jid matches-bare $from [$client cget -jid]]
        if {$own && $action in {proceed accept reject}} {
            dict unset Doubted $sid
            $client CallUnsureDrop $sid
        } elseif {$action in {retract finish} && [dict exists $Doubted $sid]
                && [jid matches-bare $from [dict get $Doubted $sid from]]} {
            dict unset Doubted $sid
        }
    }

    # The hints name someone they did not (the roster's late answer, a page
    # of the walk, our other device writing to them): a call of theirs
    # turned away before that rings for what is left of its ring.
    method Rejudge {} {
        set ringMs [$self RingMs]
        dict for {sid d} $Doubted {
            dict with d {}
            set left [expr {$ringMs - ([tacky::clock microseconds] - $at) / 1000}]
            if {$left <= 0} { dict unset Doubted $sid; continue }
            if {[$self StrangerCall $from $msg]} continue
            dict unset Doubted $sid
            $client CallUnsureDrop $sid
            jlog inform "call $sid from [jid bare $from]: turned away before the caller was known, rings"
            $self HandleJmiPropose $msg $sid $from
            if {[dict exists $Calls $sid] && [dict get $Calls $sid state] eq "ringing"} {
                $self ArmRingTimer $sid $left
            }
        }
    }

    # The missed calls of MissedOpen whose end is at UPTO or before, how far
    # the archive is read, or all at its true end (WHOLE): told, unless an
    # answer came with it. The rest wait for the next page or walk.
    method TellMissed {upto whole} {
        dict for {sid at} $MissedOpen {
            if {!$whole && ($upto eq "" || $at > $upto)} continue
            dict unset MissedOpen $sid
            if {![dict exists $Observed $sid]} {
                jlog warn "call $sid, missed, is not told: too many calls came since (OBSERVED_MAX)"
            } elseif {![dict get $Observed $sid filed]} {
                $self FileObserved $sid 1
            }
        }
    }

    # Whether the call $sid is held here or over here, or another device's
    # answer to it was seen (ObserveSibling), for the calls the call tier could not judge
    # (client.tcl CallInboxCalls).
    method Observes {sid} {
        expr {[dict exists $Calls $sid] || [dict exists $Settled $sid]
            || ([dict exists $Observed $sid] && [dict size [dict get $Observed $sid proceeds]])}
    }

    # Whether a call waits to be judged (Deferred), and the call tier's
    # <CatchupDone> with it (client.tcl CallInboxWalkDone).
    method undecided {} { expr {[llength $Deferred] > 0} }

    # The call tier's walk is over: a propose held for its next page
    # (HeldProposes) is judged now, behind what waits for the roster.
    # $whole: it reached the archive's end, or there is none.
    method WalkOver {{whole 1}} {
        if {![dict size $HeldProposes] && ![dict size $MissedOpen] && ![llength $Deferred]} return
        $self ObserveArchive {} 0 $whole
    }

    # What waits is judged here no more (client.tcl CallsLeftUndecided).
    method DropDeferred {} {
        if {$DeferTimer ne ""} { tacky::clock after cancel $DeferTimer }
        set DeferTimer ""
        set RosterPending 0
        set Deferred {}
        if {$HeldTimer ne ""} { tacky::clock after cancel $HeldTimer }
        set HeldTimer ""
        set HeldProposes [dict create]
        set Doubted [dict create]
    }

    # ITEM waits for the roster (Deferred); the call tier asks for it now.
    method Defer {item} {
        lappend Deferred $item
        if {[$client has message] || $DeferTimer ne ""} return
        set DeferTimer [tacky::clock after $ROSTER_WAIT_MS [mymethod ReleaseDeferred]]
        $client CallRosterAsk
    }

    method PageNeedsRoster {results} {
        foreach node $results {
            set fwd [lindex [xsearch $node forwarded -ns urn:xmpp:forward:0] 0]
            if {$fwd eq ""} continue
            set msg [lindex [xsearch $fwd message] 0]
            if {$msg eq "" || [xsearch $msg -get @type] in {groupchat error}} continue
            if {[xsearch $msg propose -ns urn:xmpp:jingle-message:0 -get node] eq ""} continue
            set msg [$client ingressAddresses $msg]
            if {$msg ne "" && [$self NeedsRoster $msg]} { return 1 }
        }
        return 0
    }

    # A fresh stream's roster fetch (roster.tcl OnReady) is on its way:
    # a propose that would judge a caller by the stored roster waits for
    # it (Deferred). An anonymous account fetches none.
    method AwaitRoster {} {
        if {![$client has message]} {
            set RosterPending 1
            # What the last stream left waiting is asked about on this one.
            if {$DeferTimer ne ""} { $client CallRosterAsk }
            return
        }
        if {![catch {$client anonymous} anon] && $anon} return
        if {$DeferTimer ne ""} { tacky::clock after cancel $DeferTimer }
        set RosterPending 1
        set DeferTimer [tacky::clock after $ROSTER_WAIT_MS [mymethod ReleaseDeferred]]
    }

    method OnRosterChanged {args} {
        if {[dict getdef $args -action ""] eq "clear"} { $self ReleaseDeferred }
    }

    # The roster is in (or will not come this session): what waited is
    # read now, in its order.
    method ReleaseDeferred {args} {
        if {$DeferTimer ne ""} {
            tacky::clock after cancel $DeferTimer
            set DeferTimer ""
        }
        if {!$RosterPending} return
        set RosterPending 0
        set deferred $Deferred
        set Deferred {}
        foreach d $deferred {
            set rest [lassign $d kind]
            if {[catch {
                switch -- $kind {
                    archive { $self ObserveArchive {*}$rest }
                    message { $self OnMessage {*}$rest }
                }
            } err]} {
                jlog warn "calls: a JMI message held for the roster not read: $err"
            }
        }
        if {![$client has message]} { $client CallsDecided }
    }

    method SendTerminate {sid peer reason {text ""}} {
        $self SendJingle $sid [jingle_terminate_payload $sid $reason $text]
    }

    # Bare match while peer is still a bare JID (the JMI window: we
    # proposed to the account, any of its resources may answer), exact
    # full JID once the session is latched to one resource.
    method PeerMatches {sid from} {
        if {![dict exists $Calls $sid] || ![jid valid $from]} { return 0 }
        set peer [dict get $Calls $sid peer]
        if {![jid matches-bare $from $peer]} { return 0 }
        set res [jid resource $peer]
        if {$res eq ""} { return 1 }
        return [expr {[jid resource $from] eq $res}]
    }

    method Cleanup {sid} {
        dict unset SdpErrors $sid
        $self DropUnsaid $sid
        if {![dict exists $Calls $sid]} return
        set timer [dict get $Calls $sid ring_timer]
        if {$timer ne ""} { tacky::clock after cancel $timer }
        set timer [dict getdef $Calls $sid direct_timer ""]
        if {$timer ne ""} { tacky::clock after cancel $timer }
        set reneg [dict get $Calls $sid reneg]
        if {$reneg ne "" && [dict exists $reneg timer]} { tacky::clock after cancel [dict get $reneg timer] }
        $self CancelTwoWait $sid
        set timer [dict get $Calls $sid next_timer]
        if {$timer ne ""} { tacky::clock after cancel $timer }
        $self CancelInterrupted $sid
        $self CancelRestartWait $sid
        $self CancelMediaWatch $sid
        dict unset Calls $sid
    }

    method NewSid {} {
        binary scan [tacky::omemo::random 16] H* hex
        return "tk-$hex"
    }

    # -- Renegotiation: content-add, content-accept, content-reject and
    #    content-remove (XEP-0166 7.2.1-7.2.6; since 1.2.0) ----------
    #
    # A running call (one-to-one, or a group call's leg) gains or loses a
    # video content (a camera, or a shared screen) the way a browser's
    # peer connection does it: the host renegotiates. Its new local offer,
    # reported as the first one was (local_description -type offer), is
    # compared with the session: an
    # m-section whose name the session lacks goes out in a content-add,
    # one it had that the offer rejects (port zero) or leaves out in a
    # content-remove. The peer's content-accept becomes the answer the host
    # applies (<MediaRemote> -type answer: the peer's description with the
    # accepted contents, in the offer's order); a content-reject, an error
    # reply or RENEG_TIMEOUT_MS of silence an answer with those m-sections
    # rejected, so the pc is stable again and the audio goes on. The peer's
    # content-add is the mirror: an offer for the host (<MediaRemote> -type
    # offer, the peer's description with the new contents after the ones
    # it has), whose answer is a content-accept for each new m-section it
    # kept and a content-reject for each it rejected. The peer's
    # content-remove is an offer with that m-section rejected, whose answer
    # says nothing to the peer. Each ends in <Renegotiated> -video_local
    # -video_remote, with -rejected 1 -reason when our own offer was not
    # taken.
    #
    # One renegotiation at a time (`reneg`: by us|peer, the names, and for
    # ours the offer and its timer, for the peer's the description with the
    # new contents). Of two content-adds that cross, each side rejects the
    # other's; with a peer that takes two videos (since 1.5.0, "Two videos")
    # the initiator's wins (XEP-0166 7.2.16): the
    # initiator answers the other's with <tie-break/>, and the responder
    # drops its own and takes the initiator's (YieldOwnAdd); a native
    # backend's is offered again afterwards, the page and the app offer
    # theirs again once their pc rolled it back. Our offer crossing the
    # peer's is left unanswered for the same rollback. Only a call on a
    # backend that renegotiates (`renegotiate`) does any of this, once its
    # session stands (the accept sent or taken); a Matrix call or a session not
    # yet accepted rejects a content-add. Since 1.3.0-rc9 a group call's
    # leg renegotiates as a 1:1 call does: a participant turning their
    # camera on in an audio Muji call (Dino's way, a content-add on each
    # leg, as Conversations does in a one-to-one call) is seen, and
    # groupcall set_video adds ours to every leg. The new contents ride
    # the session's DTLS association (BUNDLE, and one certificate per pc): their fingerprint is the session's, verified --
    # and OMEMO-opened where it came sealed -- when the session was set up,
    # whatever the stanza carried; ours are sealed as the descriptions were
    # (ShipDescription). Camera off is no renegotiation: set_mute -media
    # video keeps the content (XEP-0167 7's mute), as Conversations does.

    typevariable RENEG_TIMEOUT_MS 30000

    # The session stands: its pc is up with both descriptions on it.
    method Established {sid} {
        set call [dict get $Calls $sid]
        if {![dict get $call jingle] || [dict get $call pc] eq -1
                || [dict get $call remote_jingle] eq ""} { return 0 }
        if {[dict get $call initiator]} { return [dict get $call accepted] }
        return [dict get $call answered]
    }

    # Why the call cannot renegotiate now, "" when it can.
    method RenegBlocked {sid} {
        set call [dict get $Calls $sid]
        if {[dict get $call driver] ne ""} {
            return "a [lindex [dict get $Drivers [dict get $call driver]] 1] call does not renegotiate"
        }
        if {![::tacky::media capability renegotiate]} { return "the media backend does not renegotiate" }
        if {![$self Established $sid]} { return "the session is not established" }
        if {[dict get $call restarting]} { return "an ICE restart is under way" }
        if {[$self RenegBusy $sid]} { return "a renegotiation is under way" }
        return ""
    }

    # An exchange not over: one on the wire, or an offer of ours its native
    # backend is still making.
    method RenegBusy {sid} {
        expr {[dict get $Calls $sid reneg] ne "" || [dict get $Calls $sid offering]}
    }

    method OurCreator {sid} {
        expr {[dict get $Calls $sid initiator] ? "initiator" : "responder"}
    }

    method TheirCreator {sid} {
        expr {[dict get $Calls $sid initiator] ? "responder" : "initiator"}
    }

    # The peer's description as an SDP the host can take, and the DTLS role
    # an answer of the peer's states (an offer's actpass is not one): the
    # caller has the peer's own, the callee the other side of its accept.
    method RemoteSdp {sid jingle answer} {
        set call [dict get $Calls $sid]
        set author [expr {[dict get $call initiator] ? 0 : 1}]
        set sdp [::jinglesdp::to_sdp $jingle -initiator $author]
        if {$answer} {
            set role [expr {[dict get $call our_setup] eq "passive" ? "active" : "passive"}]
            if {[dict get $call initiator]} {
                set t [calls_session_transport [dict get $call remote_jingle]]
                set role [xsearch $t fingerprint -get @setup]
                if {$role ni {active passive}} { set role active }
            }
            regsub -all -line {^a=setup:actpass} $sdp "a=setup:$role" sdp
        }
        return $sdp
    }

    method NextSdpVersion {sid} {
        set v [expr {[dict get $Calls $sid sdp_version] + 1}]
        dict set Calls $sid sdp_version $v
        return $v
    }

    # {local remote}: whether the call has a video content we send on, and
    # one the peer does, by its contents' senders.
    method VideoSenders {sid} {
        set mine [$self OurCreator $sid]
        set theirs [$self TheirCreator $sid]
        set local 0
        set remote 0
        # A content still waiting for its answer does not count yet.
        set pending {}
        set reneg [dict get $Calls $sid reneg]
        if {$reneg ne ""} { set pending [dict get $reneg names] }
        dict for {name c} [dict get $Calls $sid contents] {
            if {[dict get $c media] ne "video" || [dict get $c removed]
                    || [dict getdef $c screen ""] ne ""} continue
            if {$name in $pending} continue
            if {[dict get $c senders] in [list both $mine]} { set local 1 }
            if {[dict get $c senders] in [list both $theirs]} { set remote 1 }
        }
        list $local $remote
    }

    # Where the call stands on video, once a renegotiation is over, or once
    # its session-accept left our video out (VideoLeftOut).
    method Renegotiated {sid args} {
        if {![dict exists $Calls $sid]} return
        lassign [$self VideoSenders $sid] local remote
        set reneg [dict get $Calls $sid reneg]
        dict set Calls $sid video_local $local
        dict set Calls $sid video_remote $remote
        if {$local || $remote} { dict set Calls $sid had_video 1 }
        if {$reneg eq ""} { $self SyncNativeVideo $sid $local $remote }
        $client emit calls <Renegotiated> -sid $sid -video_local $local \
            -video_remote $remote {*}$args
        $self RenegSettled $sid
    }

    # A native backend let go of what a renegotiation rejected or removed
    # (the camera of a sender, the stream of a receiver: the header's
    # renegotiate): the call's flags follow, so a later content attaches
    # afresh, and a call left with no video at all says <VideoEnded> as a
    # call's teardown does.
    method SyncNativeVideo {sid local remote} {
        if {![$self NativeBackend]} return
        set call [dict get $Calls $sid]
        set had [expr {[dict get $call vsend] || [dict get $call vrecv]}]
        if {!$local} { dict set Calls $sid vsend 0 }
        if {!$remote} {
            dict set Calls $sid vrecv 0
            dict set Calls $sid vtrack -1
        }
        if {$had && !$local && !$remote} {
            $client emit calls <VideoEnded> -sid $sid -mid $VIDEO_MID
        }
    }

    # The host's new offer, the session standing. $prevSdp is the local
    # description it replaces.
    method LocalRenegotiation {sid sdp prevSdp} {
        set call [dict get $Calls $sid]
        lassign [calls_offer_changes [dict get $call contents] $sdp] added removed
        lassign [$self ScreenInOffer $sid $sdp $added] sdp added dead
        if {[set held [dict get $call held_add]] ne ""} {
            # The initiator's content-add came while this offer was made.
            dict set Calls $sid held_add ""
            $self YieldNative $sid $sdp [concat $added $dead]
            if {[dict exists $Calls $sid]} { $self HandlePeerContentAdd {*}$held }
            return
        }
        set why [$self RenegBlocked $sid]
        if {$why ne ""} {
            set reneg [dict get $call reneg]
            if {$reneg ne "" && [dict get $reneg by] eq "peer"} {
                # The host applying the peer's offer rolls this one back,
                # and an answer would find no offer of its to answer.
                dict set Calls $sid local_sdp $prevSdp
                $self Renegotiated $sid -rejected 1 -reason $why
                return
            }
            $self AnswerOwnOffer $sid $sdp $added -rejected 1 -reason $why
            return
        }
        if {[llength $removed]} {
            set refs {}
            foreach name $removed {
                dict set Calls $sid contents $name removed 1
                lappend refs [list [dict get $Calls $sid contents $name creator] $name ""]
            }
            dict set Calls $sid remote_jingle \
                [calls_jingle_without [dict get $Calls $sid remote_jingle] $removed]
            $self SendContentAction $sid content-remove $refs
        }
        if {![llength $added]} {
            # Nothing for the peer to accept: a removal, or an offer that
            # changes nothing a content says.
            $self AnswerOwnOffer $sid $sdp $dead
            return
        }
        set jingle [::jinglesdp::from_sdp $sdp -creator [$self OurCreator $sid] \
            -initiator [dict get $call initiator]]
        set jingle [calls_jingle_only $jingle $added]
        # A name the session had and removed is a new content now.
        foreach name $added { dict unset Calls $sid contents $name }
        $self NoteContents $sid $jingle
        set share [dict get $Calls $sid share_name]
        if {$share in $added} { dict set Calls $sid contents $share screen us }
        dict set jingle attrs action content-add
        dict set jingle attrs sid $sid
        set timer [tacky::clock after $RENEG_TIMEOUT_MS [mymethod OnRenegTimeout $sid]]
        set id [incr RenegSeq]
        dict set Calls $sid reneg [dict create by us id $id names $added offer $sdp timer $timer \
            prev $prevSdp lost 0 dropped {}]
        $self ShipDescription $sid $jingle content $KEY_WAIT_STEPS \
            [mymethod OnContentAddAck $sid $id]
    }

    # The answer to the host's offer that the peer's description makes,
    # each m-section named in $reject (and any the description lacks)
    # rejected; then <Renegotiated> with $args.
    method AnswerOwnOffer {sid offer reject args} {
        set call [dict get $Calls $sid]
        set pc [dict get $call pc]
        if {$pc ne -1 && [dict get $call remote_jingle] ne ""} {
            if {[catch {$self RemoteSdp $sid [dict get $call remote_jingle] 1} base]} {
                jlog warn "call $sid: no answer for the host's offer: $base"
            } else {
                set answer [calls_sdp_align $base $offer $reject [$self NextSdpVersion $sid]]
                dict unset SdpErrors $sid
                ::tacky::media setRemoteDescription $pc -sdp $answer -type answer
                if {![dict exists $Calls $sid]} return
                $self TakeSdpError $sid
            }
        }
        $self Renegotiated $sid {*}$args
    }

    method OnContentAddAck {sid id stanza} {
        if {[xsearch $stanza -get @type] ne "error"} return
        if {![dict exists $Calls $sid]} return
        set reneg [dict get $Calls $sid reneg]
        if {$reneg eq "" || [dict get $reneg by] ne "us" || [dict get $reneg id] ne $id} return
        if {[xsearch $stanza error tie-break -ns urn:xmpp:jingle:errors:1] ne ""
                && [$self TwoVideoPeer $sid] && [$self AwaitTheirs $sid]} return
        set cond [lindex [xsearch $stanza error * -gather tag] 0]
        $self RefuseOwnAdd $sid "the peer refused the content-add ($cond)"
    }

    method OnRenegTimeout {sid} {
        if {![dict exists $Calls $sid]} return
        set reneg [dict get $Calls $sid reneg]
        if {$reneg eq "" || [dict get $reneg by] ne "us"} return
        dict unset reneg timer
        dict set Calls $sid reneg $reneg
        $self RefuseOwnAdd $sid "no answer to the content-add" 1
    }

    # Our content-add was not taken: its contents go, the host gets an
    # answer with their m-sections rejected, and with $withdraw the peer a
    # content-remove for them (it never answered, so may yet hold them).
    method RefuseOwnAdd {sid reason {withdraw 0}} {
        set reneg [dict get $Calls $sid reneg]
        if {[dict exists $reneg timer]} { tacky::clock after cancel [dict get $reneg timer] }
        dict set Calls $sid reneg ""
        set names [dict get $reneg names]
        set share [dict get $Calls $sid share_name]
        # <Renegotiated> -rejected is the camera's; a share says its own end.
        set cams {}
        foreach name $names {
            if {[dict getdef $Calls $sid contents $name screen ""] eq ""} { lappend cams $name }
        }
        if {$withdraw} {
            set refs [lmap name $names {list [$self OurCreator $sid] $name ""}]
            $self SendContentAction $sid content-remove $refs
        }
        foreach name $names { dict unset Calls $sid contents $name }
        jlog inform "call $sid: video not added: $reason"
        if {$share ne "" && $share in $names} {
            # The capture goes before the pc is told.
            $self ScreenRefused $sid $reason
            if {![dict exists $Calls $sid]} return
        }
        # The offer answered here had all there was to offer.
        dict set Calls $sid offer_due 0
        $self AnswerOwnOffer $sid [dict get $reneg offer] $names \
            {*}[expr {[llength $cams] ? [list -rejected 1 -reason $reason] : {}}]
        if {[dict exists $Calls $sid] && $share ne "" && $share in $names} { $self LegTold $sid 1 }
    }

    # The peer's content-accept of our content-add: the contents it names
    # (all or some of ours) join the session, and the host gets the answer.
    method HandleContentAccept {stanza jingle sid from} {
        set reneg [dict get $Calls $sid reneg]
        if {$reneg eq "" || [dict get $reneg by] ne "us"} {
            $self IqError $stanza out-of-order
            return
        }
        set contents {}
        set names {}
        set seen {}
        foreach c [dict get $jingle children] {
            if {[dict get $c tag] ne "content"} continue
            set name [xsearch $c -get @name]
            if {$name ni [dict get $reneg names] || $name in $seen} {
                $self IqError $stanza bad-request
                return
            }
            lappend seen $name
            # Taken back since (ScreenStop), the content-remove on its way.
            if {$name in [dict get $reneg dropped]} continue
            lappend names $name
            lappend contents $c
        }
        if {![llength $seen]} {
            $self IqError $stanza bad-request
            return
        }
        set call [dict get $Calls $sid]
        set contents [calls_on_session_transport $contents \
            [calls_session_transport [dict get $call remote_jingle]]]
        set merged [calls_jingle_with [dict get $call remote_jingle] $contents]
        if {[catch {$self RemoteSdp $sid $merged 1} base]} {
            jlog warn "content-accept from $from (sid=$sid) is malformed: $base"
            $self IqError $stanza bad-request
            $self RefuseOwnAdd $sid "malformed content-accept" 1
            return
        }
        $self AckIq $stanza
        if {[dict exists $reneg timer]} { tacky::clock after cancel [dict get $reneg timer] }
        dict set Calls $sid reneg ""
        set rejected [calls_lsubtract [dict get $reneg names] $names]
        foreach name $rejected { dict unset Calls $sid contents $name }
        dict set Calls $sid remote_jingle $merged
        set accepted [calls_jingle_only $merged $names]
        $self NoteContents $sid $accepted
        set answer [calls_sdp_align $base [dict get $reneg offer] $rejected \
            [$self NextSdpVersion $sid]]
        dict unset SdpErrors $sid
        ::tacky::media setRemoteDescription [dict get $call pc] -sdp $answer -type answer
        if {![dict exists $Calls $sid]} return
        $self TakeSdpError $sid
        $self NotePeerCategory $sid $accepted $from
        dict set Calls $sid share_tries 0
        set share [dict get $Calls $sid share_name]
        set refused 0
        if {$share ne "" && $share in [dict get $reneg names]} {
            if {$share in $names && [$self ScreenMay $sid]} {
                dict set Calls $sid had_video 1
                $self ApplyScreen $sid
            } else {
                set refused 1
                $self ScreenRefused $sid "the peer took no second video"
            }
        }
        if {![dict exists $Calls $sid]} return
        $self Renegotiated $sid
        if {$refused && [dict exists $Calls $sid]} { $self LegTold $sid 1 }
    }

    # The peer's content-reject: of our content-add, or out of order.
    method HandleContentReject {stanza jingle sid} {
        set reneg [dict get $Calls $sid reneg]
        if {$reneg eq "" || [dict get $reneg by] ne "us"} {
            $self IqError $stanza out-of-order
            return
        }
        $self AckIq $stanza
        set why [lindex [xsearch $jingle reason * -gather tag] 0]
        if {$why eq ""} { set why "no reason" }
        $self RefuseOwnAdd $sid "the peer rejected the content ($why)"
    }

    # The peer's content-add: an offer for the host, or rejected outright.
    method HandlePeerContentAdd {stanza jingle sid from} {
        set contents {}
        set names {}
        foreach c [dict get $jingle children] {
            if {[dict get $c tag] ne "content"} continue
            set name [xsearch $c -get @name]
            if {$name eq "" || $name in $names} {
                $self IqError $stanza bad-request
                return
            }
            # The party that adds a content creates it (XEP-0166 7.2.1).
            if {[xsearch $c -get @creator] eq ""} {
                dict set c attrs creator [$self TheirCreator $sid]
            }
            lappend names $name
            lappend contents $c
        }
        if {![llength $contents]} {
            $self IqError $stanza bad-request
            return
        }
        set refs [$self ContentRefs $jingle]
        # Crossing an action of ours (XEP-0166 7.2.16): the initiator's wins.
        # A peer that has not said it takes two videos gets what it always
        # got: a content-reject, either way round.
        set reneg [dict get $Calls $sid reneg]
        if {![$self TwoVideoPeer $sid]} {
        } elseif {[dict get $Calls $sid offering] || ($reneg ne "" && [dict get $reneg by] eq "us")} {
            if {[dict get $Calls $sid initiator]} {
                $self IqError $stanza tie-break
                return
            }
            if {[dict get $Calls $sid offering]} {
                # Our offer is being made: taken once it is there to drop.
                if {[dict get $Calls $sid held_add] ne ""} {
                    $self IqError $stanza tie-break
                    return
                }
                dict set Calls $sid held_add [list $stanza $jingle $sid $from]
                return
            }
            $self YieldOwnAdd $sid
            if {![dict exists $Calls $sid]} return
        } elseif {[dict get $Calls $sid restarting] && [$self Established $sid]} {
            # An ICE restart of ours or theirs has the pc: to be tried again.
            $self IqError $stanza tie-break
            return
        }
        set why [$self RenegBlocked $sid]
        # A content of a name the session has, or one that is no audio or
        # video RTP description, is nothing a call takes.
        if {$why eq ""} {
            foreach c $contents name $names {
                set media [xsearch $c description -ns urn:xmpp:jingle:apps:rtp:1 -get @media]
                if {$media ni {audio video}} {
                    set why "a content that is no audio or video"
                } elseif {[dict exists $Calls $sid contents $name]
                        && ![dict get $Calls $sid contents $name removed]} {
                    set why "a content name the session has"
                } elseif {[$self IsScreenContent $sid $c]
                        && ([dict get $Calls $sid peer_screen] ne "" || [incr screens] > 1)} {
                    set why "a second shared screen"
                }
            }
        }
        if {$why ne ""} {
            jlog inform "call $sid: the peer's content-add rejected: $why"
            $self AckIq $stanza
            $self SendContentAction $sid content-reject $refs failed-application
            return
        }
        set call [dict get $Calls $sid]
        set contents [calls_on_session_transport $contents \
            [calls_session_transport [dict get $call remote_jingle]]]
        set merged [calls_jingle_with [dict get $call remote_jingle] $contents]
        if {[catch {$self RemoteSdp $sid $merged 0} base]} {
            jlog warn "content-add from $from (sid=$sid) is malformed: $base"
            $self IqError $stanza bad-request
            return
        }
        $self AckIq $stanza
        set offer [calls_sdp_align $base [dict get $call local_sdp] {} [$self NextSdpVersion $sid]]
        set added [calls_jingle_only $merged $names]
        foreach name $names { dict unset Calls $sid contents $name }
        $self NoteContents $sid $added
        foreach c $contents {
            if {[$self IsScreenContent $sid $c]} {
                dict set Calls $sid contents [xsearch $c -get @name] screen peer
                dict set Calls $sid peer_screen_track ""
                dict set Calls $sid peer_screen_view {}
            }
        }
        dict set Calls $sid reneg [dict create by peer kind add names $names \
            merged $merged added $added from $from]
        $self OfferToHost $sid $offer
    }

    # The peer's content-remove, applied: an offer for the host with those
    # m-sections rejected, when the call renegotiates at all.
    method OfferRemoval {sid names} {
        set call [dict get $Calls $sid]
        if {[$self RenegBlocked $sid] ne ""} {
            # Another exchange has the pc: after it (RenegNext).
            if {[$self TwoVideoPeer $sid]} {
                dict set Calls $sid removals [lsort -unique [concat [dict get $call removals] $names]]
            }
            return
        }
        set remote [calls_jingle_without [dict get $call remote_jingle] $names]
        if {[catch {$self RemoteSdp $sid $remote 0} base]} return
        dict set Calls $sid remote_jingle $remote
        set offer [calls_sdp_align $base [dict get $call local_sdp] $names [$self NextSdpVersion $sid]]
        dict set Calls $sid reneg [dict create by peer kind remove names $names]
        $self OfferToHost $sid $offer
    }

    method OfferToHost {sid offer} {
        set pc [dict get $Calls $sid pc]
        dict unset SdpErrors $sid
        ::tacky::media setRemoteDescription $pc -sdp $offer -type offer
        if {![dict exists $Calls $sid]} return
        set err [$self TakeSdpError $sid]
        if {$err ne ""} {
            if {[dict get $Calls $sid reneg] ne ""} { $self RenegOfferFailed $sid $err }
            return
        }
        # Failed already, reported as it was applied (OnMediaError).
        if {[dict get $Calls $sid reneg] eq ""} return
        if {![::tacky::media capability autoAnswer]} {
            ::tacky::media setLocalDescription $pc -type answer
        }
    }

    # The host's answer to the peer's offer: a content-accept for each new
    # m-section it kept, a content-reject for each it rejected; a removal's
    # answer has nothing to tell the peer.
    method PeerRenegotiationAnswer {sid sdp} {
        set reneg [dict get $Calls $sid reneg]
        dict set Calls $sid reneg ""
        # The peer's offer may have given the pc a track of ours or its own
        # (a content-add's new audio line starts with the microphone live
        # and the speaker at full volume): hold and mute apply to it as to
        # the others.
        $self ApplyLocalMedia $sid
        if {[dict get $reneg kind] ne "add"} {
            $self Renegotiated $sid
            return
        }
        set theirs [$self TheirCreator $sid]
        set jingle [::jinglesdp::from_sdp $sdp -creator $theirs \
            -initiator [dict get $Calls $sid initiator]]
        set names [dict get $reneg names]
        set jingle [calls_jingle_only $jingle $names]
        set kept {}
        foreach c [dict get $jingle children] {
            if {[dict get $c tag] eq "content"} { lappend kept [xsearch $c -get @name] }
        }
        set rejected [calls_lsubtract $names $kept]
        foreach name $rejected { dict unset Calls $sid contents $name }
        # Taken back by the peer before this answer (HandleContentRemove).
        set gone {}
        dict for {name c} [dict get $Calls $sid contents] {
            if {[dict get $c removed] && [$self TwoVideoPeer $sid]} { lappend gone $name }
        }
        dict set Calls $sid remote_jingle \
            [calls_jingle_without [dict get $reneg merged] [concat $rejected $gone]]
        set kept [calls_lsubtract $kept $gone]
        set jingle [calls_jingle_only $jingle $kept]
        if {[llength $kept]} {
            $self NoteContents $sid $jingle
            dict set jingle attrs action content-accept
            dict set jingle attrs sid $sid
            $self ShipDescription $sid $jingle content $KEY_WAIT_STEPS \
                [mymethod OnContentAcceptAck $sid]
            if {![dict exists $Calls $sid]} return
            $self NotePeerCategory $sid \
                [calls_jingle_only [dict get $reneg added] $kept] [dict get $reneg from]
            $self MuteUnsentVideo $sid $kept
            foreach name $kept {
                if {[dict getdef $Calls $sid contents $name screen ""] ne "peer"} continue
                dict set Calls $sid peer_screen $name
                dict set Calls $sid had_video 1
                $self ShowPeerScreen $sid
            }
        }
        if {[llength $rejected]} {
            $self SendContentAction $sid content-reject \
                [lmap n $rejected {list $theirs $n ""}] decline
        }
        $self Renegotiated $sid
    }

    # A native backend answers the peer's video content sendrecv with no
    # camera on it (the user did not ask for one): the content is ours to
    # send on, muted, and the peer is told so (XEP-0167 7's <mute/>), as
    # Conversations answers; set_video -on 1 brings the camera up
    # (NativeCameraUp). The page and the app answer with their own camera.
    method MuteUnsentVideo {sid names} {
        if {![$self NativeBackend] || [dict get $Calls $sid vsend]} return
        set mine [$self OurCreator $sid]
        set payload {}
        foreach name $names {
            set c [dict get $Calls $sid contents $name]
            if {[dict get $c media] ne "video"} continue
            if {[dict get $c senders] ni [list both $mine]} continue
            lappend payload [j mute -ns $NS_RTP_INFO -creator [dict get $c creator] -name $name]
        }
        if {![llength $payload]} return
        dict set Calls $sid video_muted 1
        $self SendSessionInfo $sid $payload
    }

    # The peer's renegotiation offer did not apply on the backend (one that
    # says so after the call returned, as webrtc does): its new contents
    # are rejected and the call goes on as it was.
    method RenegOfferFailed {sid reason} {
        set reneg [dict get $Calls $sid reneg]
        dict set Calls $sid reneg ""
        jlog warn "call $sid: the peer's renegotiation did not apply: $reason"
        $self RenegSettled $sid
        if {[dict get $reneg kind] ne "add"} return
        foreach name [dict get $reneg names] { dict unset Calls $sid contents $name }
        dict set Calls $sid remote_jingle [calls_jingle_without \
            [dict get $Calls $sid remote_jingle] [dict get $reneg names]]
        $self SendContentAction $sid content-reject \
            [lmap n [dict get $reneg names] {list [$self TheirCreator $sid] $n ""}] \
            failed-application
    }

    method OnContentAcceptAck {sid stanza} {
        if {[xsearch $stanza -get @type] eq "error" && [dict exists $Calls $sid]} {
            $client emit calls <Warning> -sid $sid -reason "content-accept rejected"
        }
    }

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
    #   held_add     : the initiator's content-add that came meanwhile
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
        if {![::tacky::media capability twoVideos]} { return 0 }
        expr {![$self NativeBackend] || [$self ScreenWithCamera]}
    }

    method TwoVideoPeer {sid} { expr {[dict get $Calls $sid two] eq "1"} }

    method ScreenBeside {sid} {
        expr {[$self TwoVideoPeer $sid] && ![dict get $Calls $sid share_refused] && [dict get $Calls $sid driver] eq ""
            && [$self ShareOwnTrack]}
    }

    # How a group call's leg shares the screen: `beside` the camera,
    # `instead` of it, or `wait`, the participant not having answered yet.
    method ShareWay {sid} {
        if {![dict exists $Calls $sid] || ![$self ShareOwnTrack]} { return instead }
        if {[$self ScreenBeside $sid]} { return beside }
        expr {[dict get $Calls $sid two] eq "" && [dict get $Calls $sid two_timer] ne "" ? "wait" : "instead"}
    }

    method SharesBeside {sid} { expr {[dict exists $Calls $sid] && [dict get $Calls $sid share]} }
    method ScreenPreview {sid} { dict getdef $Calls $sid screen_preview "" }

    method AskTwoVideos {sid} {
        dict set Calls $sid two ""
        if {[dict get $Calls $sid driver] ne "" || ![::tacky::media capability twoVideos]} return
        set peer [dict get $Calls $sid peer]
        # A contact's device whose caps are resolved has said it already.
        if {[dict get $Calls $sid group] eq ""
                && ![catch {$client presence resources -jid [jid bare $peer]} res]
                && [llength [set have [dict getdef $res [jid resource $peer] client features {}]]]} {
            $self NoteTwoVideos $sid [expr {$NS_TWO_VIDEOS in $have}]
            return
        }
        if {[catch {::tacky::disco::ask $client $peer [mymethod TwoVideosSaid $sid $peer] -fresh 1} err]} {
            jlog debug "call $sid: $peer not asked whether it takes two videos: $err"
            dict set Calls $sid two 0
            return
        }
        # A leg's share waits this long for the answer, no longer (ShareWay).
        if {[dict get $Calls $sid group] ne "" && [dict get $Calls $sid two] eq ""} {
            $self CancelTwoWait $sid
            dict set Calls $sid two_timer [tacky::clock after $TWO_WAIT_MS [mymethod TwoVideosLate $sid]]
        }
    }

    method CancelTwoWait {sid} {
        if {[dict get $Calls $sid two_timer] eq ""} return
        tacky::clock after cancel [dict get $Calls $sid two_timer]
        dict set Calls $sid two_timer ""
    }

    method TwoVideosLate {sid} {
        if {![dict exists $Calls $sid]} return
        dict set Calls $sid two_timer ""
        $self LegTold $sid
    }

    method TwoVideosSaid {sid peer stanza} {
        if {![dict exists $Calls $sid] || [dict get $Calls $sid peer] ne $peer} return
        set two 0
        if {[xsearch $stanza -get @type] eq "result"} {
            set two [expr {$NS_TWO_VIDEOS in [xsearch $stanza \
                query -ns http://jabber.org/protocol/disco#info feature -gather @var]}]
        }
        $self NoteTwoVideos $sid $two
    }

    method NoteTwoVideos {sid two} {
        dict set Calls $sid two $two
        $self CancelTwoWait $sid
        if {[$self ScreenBeside $sid]} { $client emit calls <ScreenWithCamera> -sid $sid -enabled 1 }
        $self LegTold $sid
    }

    # A group call's leg knows how it shares now; $refused 1: its own share
    # beside the camera was not taken.
    method LegTold {sid {refused 0}} {
        if {![dict exists $Calls $sid] || [dict get $Calls $sid group] eq "" || ![$client has groupcall]} return
        $client groupcall LegShareWay $sid $refused
    }

    method ScreenStart {sid parent} {
        dict set Calls $sid share 1
        dict set Calls $sid share_tries 0
        dict set Calls $sid share_parent $parent
        $client emit calls <ScreenShare> -sid $sid -jid [jid bare [$client cget -jid]] -enabled 1
        if {[dict exists $Calls $sid]} { $self RenegNext $sid }
    }

    # Our share is over, by the host, by itself, by the peer or with a
    # refusal ($quiet: the caller says so).
    method ScreenStop {sid {quiet 0}} {
        if {![dict get $Calls $sid share]} return
        set track [dict get $Calls $sid share_track]
        set name [dict get $Calls $sid share_name]
        dict set Calls $sid share 0
        foreach key {share_track share_name screen_preview} { dict set Calls $sid $key "" }
        if {$track ne "" && [dict get $Calls $sid pc] ne -1} {
            # Gone already where a description took its line.
            if {[catch {::tacky::media removeTrack [dict get $Calls $sid pc] $track} err]} {
                jlog debug "call $sid: screen track $track: $err"
            }
            if {[$self NativeBackend]} { dict set Calls $sid offer_due 1 }
        }
        set reneg [dict get $Calls $sid reneg]
        if {$name eq "" || ![dict exists $Calls $sid contents $name]
                || [dict get $Calls $sid contents $name removed]} {
            # Not offered yet, or taken off by the peer.
        } elseif {$reneg ne "" && [dict get $reneg by] eq "us" && $name in [dict get $reneg names]} {
            if {[dict get $reneg names] eq [list $name]} {
                $self RefuseOwnAdd $sid "the share ended" [expr {![dict get $reneg lost]}]
            } else {
                # Offered with the camera: that one goes on.
                dict set Calls $sid reneg dropped [list $name]
                dict set Calls $sid contents $name removed 1
                $self SendContentAction $sid content-remove [list [list [$self OurCreator $sid] $name ""]]
            }
        } else {
            dict set Calls $sid contents $name removed 1
            dict set Calls $sid remote_jingle \
                [calls_jingle_without [dict get $Calls $sid remote_jingle] [list $name]]
            $self SendContentAction $sid content-remove [list [list [$self OurCreator $sid] $name ""]]
        }
        if {![dict exists $Calls $sid]} return
        if {!$quiet} {
            $client emit calls <ScreenShare> -sid $sid -jid [jid bare [$client cget -jid]] -enabled 0
        }
        if {[dict exists $Calls $sid]} { $self RenegSettled $sid }
    }

    # The peer did not take the screen beside the camera: the share ends and
    # this call offers it no more. A group call's leg puts it in the camera's
    # place instead (LegTold), the call's share going on.
    method ScreenRefused {sid why} {
        if {![dict get $Calls $sid share]} return
        dict set Calls $sid share_refused 1
        set leg [expr {[dict get $Calls $sid group] ne ""}]
        $self ScreenStop $sid $leg
        if {![dict exists $Calls $sid]} return
        $client emit calls <ScreenWithCamera> -sid $sid -enabled 0
        if {!$leg} {
            $client emit calls <Warning> -sid $sid -reason "the screen was not shared: $why"
        }
    }

    # Whether our screen's content may be sent on (hold, content-modify).
    method ScreenMay {sid} {
        set name [dict get $Calls $sid share_name]
        if {$name eq "" || ![dict exists $Calls $sid contents $name]} { return 1 }
        set c [dict get $Calls $sid contents $name]
        expr {![dict get $c removed] && [dict get $c senders] in [list both [$self OurCreator $sid]]}
    }

    # The page and the app pause their own.
    method ApplyScreen {sid} {
        if {[dict get $Calls $sid share_track] eq "" || ![$self NativeBackend]} return
        set on [expr {![dict get $Calls $sid held] && [$self ScreenMay $sid]}]
        if {$on == [dict get $Calls $sid share_on]} return
        dict set Calls $sid share_on $on
        ::tacky::media setScreenEnabled [dict get $Calls $sid pc] -on $on
    }

    # A content-add's video marked slides that only the peer sends on is its
    # screen, where this backend shows it apart.
    method IsScreenContent {sid c} {
        if {![::tacky::media capability twoVideos]
                || [xsearch $c -get @senders] ne [$self TheirCreator $sid]} { return 0 }
        set d [lindex [xsearch $c description -ns urn:xmpp:jingle:apps:rtp:1] 0]
        expr {$d ne "" && [xsearch $d -get @media] eq "video"
            && [jinglecategory::content [jinglecategory::parse $d]] eq "screen"}
    }

    method ShowPeerScreen {sid} {
        set call [dict get $Calls $sid]
        $client emit calls <ScreenShare> -sid $sid -jid [jid bare [dict get $call peer]] -enabled 1 \
            -mid [dict get $call peer_screen] {*}[dict get $call peer_screen_view]
    }

    method PeerScreenOver {sid} {
        set mid [dict get $Calls $sid peer_screen]
        dict set Calls $sid peer_screen ""
        dict set Calls $sid peer_screen_track ""
        dict set Calls $sid peer_screen_view {}
        $client emit calls <ScreenShare> -sid $sid -jid [jid bare [dict get $Calls $sid peer]] \
            -enabled 0 -mid $mid
    }

    # $jingle without the contents that are a screen beside the camera.
    method WithoutScreens {sid jingle} {
        set names {}
        dict for {name c} [dict get $Calls $sid contents] {
            if {[dict getdef $c screen ""] ne ""} { lappend names $name }
        }
        calls_jingle_without $jingle $names
    }

    # Our screen in a new local offer: {sdp added dead}, its section marked
    # a=content:slides, share_name learnt, and the added sections that bring
    # nothing (a screen taken off since, its line inactive) left out as dead.
    method ScreenInOffer {sid sdp added} {
        set call [dict get $Calls $sid]
        set native [$self NativeBackend]
        if {![llength $added] || ![::tacky::media capability twoVideos]} {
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
            if {[dict exists $call contents $mid] && "a=inactive" in [dict get $s lines]} {
                lappend dead $mid
            } elseif {$ours && [dict get $call share] && $found eq ""
                    && [dict get $call share_track] ne ""} {
                set found $mid
            } elseif {$ours} {
                lappend dead $mid
            }
        }
        if {$found ne ""} {
            dict set Calls $sid share_name $found
            set sdp [calls_sdp_mark $sdp $found a=content:slides]
        }
        list $sdp [calls_lsubtract $added $dead] $dead
    }

    # Our content-add lost to the initiator's action, which is on its way:
    # the pc keeps our offer until that comes and rolls it back
    # (YieldOwnAdd). Nothing within TIE_WAIT_MS: offered again, or, on the
    # page and the app, refused. 0 once it lost too often.
    method AwaitTheirs {sid} {
        set reneg [dict get $Calls $sid reneg]
        if {[dict get $Calls $sid initiator]
                || [dict get $Calls $sid share_tries] >= $MAX_SHARE_TRIES} { return 0 }
        dict set Calls $sid share_tries [expr {[dict get $Calls $sid share_tries] + 1}]
        if {[dict exists $reneg timer]} { tacky::clock after cancel [dict get $reneg timer] }
        dict set reneg timer [tacky::clock after $TIE_WAIT_MS [mymethod TheirsNeverCame $sid]]
        dict set reneg lost 1
        dict set Calls $sid reneg $reneg
        # The restart it lost to is here already.
        if {[dict size [dict get $Calls $sid restart_held]]} {
            $self YieldOwnAdd $sid
            $self RenegNext $sid
        }
        return 1
    }

    method TheirsNeverCame {sid} {
        if {![dict exists $Calls $sid]} return
        set reneg [dict get $Calls $sid reneg]
        if {$reneg eq "" || [dict get $reneg by] ne "us"} return
        dict unset reneg timer
        dict set Calls $sid reneg $reneg
        if {[$self NativeBackend]} {
            $self YieldOwnAdd $sid
            $self RenegNext $sid
        } else {
            $self RefuseOwnAdd $sid "the peer's own change came first"
        }
    }

    method YieldLost {sid} {
        set reneg [dict get $Calls $sid reneg]
        if {[dict get $Calls $sid offering] || $reneg eq "" || [dict get $reneg by] ne "us"
                || ![dict get $reneg lost]} { return 0 }
        $self YieldOwnAdd $sid
        return 1
    }

    # Our content-add dropped for the peer's action: its contents go. The
    # page's and the app's pc rolls the offer back as it is given the peer's.
    # A native one is answered with the lines rejected instead: libwebrtc's
    # rollback takes the picture of every line the pc receives on away for
    # good. Our screen moves to a line of the next offer first
    # (republishTrack), so its capture and the user's pick stay; our camera
    # is turned on again after the exchange.
    method YieldOwnAdd {sid} {
        set reneg [dict get $Calls $sid reneg]
        if {[dict exists $reneg timer]} { tacky::clock after cancel [dict get $reneg timer] }
        dict set Calls $sid reneg ""
        if {[$self NativeBackend]} {
            $self YieldNative $sid [dict get $reneg offer] [dict get $reneg names]
            return
        }
        dict set Calls $sid local_sdp [dict get $reneg prev]
        foreach name [dict get $reneg names] { dict unset Calls $sid contents $name }
        dict set Calls $sid share_name ""
        $self Renegotiated $sid -rejected 1 -reason "the peer's own change came first"
    }

    # The offer $offer of a native pc, its lines $names new, given up.
    method YieldNative {sid offer names} {
        set call [dict get $Calls $sid]
        set share [dict get $call share_name]
        if {$share ne "" && $share in $names} {
            if {[catch {::tacky::media republishTrack [dict get $call pc] [dict get $call share_track]} err]} {
                jlog warn "call $sid: the shared screen could not be offered again: $err"
                $self ScreenStop $sid
            } else {
                dict set Calls $sid share_name ""
                dict set Calls $sid offer_due 1
            }
        }
        if {![dict exists $Calls $sid]} return
        foreach name $names {
            if {$name eq $share} continue
            if {[dict get $call vsend] && ![dict get $call video_muted]} {
                dict set Calls $sid video_due [expr {[dict get $call vsource] eq "screen" ? "screen" : "camera"}]
            }
        }
        foreach name $names { dict unset Calls $sid contents $name }
        $self AnswerOwnOffer $sid $offer $names
    }

    # An exchange is over: what waited for it, once the event under way is
    # dealt with.
    method RenegSettled {sid} {
        if {![dict exists $Calls $sid] || [dict get $Calls $sid next_timer] ne ""} return
        set call [dict get $Calls $sid]
        if {![dict get $call offer_due] && [dict get $call video_due] eq "" && ![dict get $call restart_due]
                && ![dict size [dict get $call restart_held]] && ![llength [dict get $call removals]]
                && [dict get $call held_add] eq ""
                && !([dict get $call share] && [dict get $call share_track] eq "")} return
        dict set Calls $sid next_timer [tacky::clock after 0 [mymethod RenegNext $sid 1]]
    }

    method RenegNext {sid {timer 0}} {
        if {![dict exists $Calls $sid]} return
        if {$timer} { dict set Calls $sid next_timer "" }
        if {[$self RenegBlocked $sid] ne ""} return
        if {[set held [dict get $Calls $sid held_add]] ne ""} {
            dict set Calls $sid held_add ""
            $self HandlePeerContentAdd {*}$held
            return
        }
        if {[dict size [set held [dict get $Calls $sid restart_held]]]} {
            dict set Calls $sid restart_held {}
            $self FollowIceRestart $sid $held
            return
        }
        if {[dict get $Calls $sid restart_due]} {
            dict set Calls $sid restart_due 0
            $self RestartIce $sid
            if {![dict exists $Calls $sid] || [$self RenegBlocked $sid] ne ""} return
        }
        if {[llength [set names [dict get $Calls $sid removals]]]} {
            dict set Calls $sid removals {}
            $self OfferRemoval $sid $names
            if {![dict exists $Calls $sid] || [$self RenegBlocked $sid] ne ""} return
        }
        if {[set source [dict get $Calls $sid video_due]] ne ""} {
            dict set Calls $sid video_due ""
            # The peer's own camera may have brought the content meanwhile.
            $self set_video -sid $sid -on 1 -source $source
            if {![dict exists $Calls $sid] || [$self RenegBlocked $sid] ne ""} return
        }
        $self ScreenOffer $sid
    }

    # Our screen on a track of its own, and the offer it (or one taken off)
    # needs. The page captures, adds and offers by itself.
    method ScreenOffer {sid} {
        set pc [dict get $Calls $sid pc]
        set native [$self NativeBackend]
        if {[dict get $Calls $sid share] && [dict get $Calls $sid share_track] eq ""} {
            set track [expr {$native
                ? "screen-[string index [$self OurCreator $sid] 0][incr VideoSeq]" : "screen"}]
            dict set Calls $sid share_track $track
            dict set Calls $sid share_on 1
            if {[catch {
                ::tacky::media addTrack $pc $track -kind video -direction sendonly -source screen
                if {$native} {
                    $self ScreenParent $pc [dict get $Calls $sid share_parent]
                    $self ApplyScreen $sid
                    ::tacky::media attachVideoSender $pc $track -device-id screen
                }
            } err]} {
                if {![dict exists $Calls $sid]} return
                $client emit calls <Warning> -sid $sid -reason "the screen was not shared: $err"
                if {[dict exists $Calls $sid]} { $self ScreenStop $sid }
                return
            }
            # Told at once that nothing is captured (OnDeviceLost).
            if {![dict exists $Calls $sid] || ![dict get $Calls $sid share]} return
            dict set Calls $sid offer_due $native
        }
        if {!$native || ![dict get $Calls $sid offer_due]} {
            dict set Calls $sid offer_due 0
            return
        }
        dict set Calls $sid offer_due 0
        dict set Calls $sid offering 1
        ::tacky::media setLocalDescription $pc -type offer
    }

    # -- XEP-0507 Jingle Content Category (since 1.2.0) -------------------
    #
    # set_screen_share marks the call's video contents with their category
    # (modules/jinglecategory.tcl: slides for a shared screen, speaker for
    # the camera) in a description-info naming each content, its RTP
    # <description media='video'/> carrying only the <category/> (XEP-0166
    # 7.2.5's informational payload; XEP-0507 defines no exchange of its
    # own, and our session-initiate and session-accept carry none, a video
    # with no category being the camera), and tells <ScreenShare> for us.
    # The pixels are the host's to switch (its capture into the same
    # track), but where the backend captures the screen (set_video -source
    # screen) -enabled 0 ends that capture too, our video off (since 1.5.0):
    # nobody is told a share is over while it goes on. The peer's categories,
    # in its session-initiate or session-accept (NotePeerCategory) or a
    # description-info (HandleDescriptionInfo), are CallRow.category and a
    # change of them <ScreenShare> for the peer. Nothing is advertised:
    # XEP-0507 defines no feature.
    tackymethod set_screen_share {args} {
        set sid [$self SessionFor set_screen_share [dict get $args -sid]]
        set on [expr {[string is true -strict [dict get $args -enabled]] ? 1 : 0}]
        if {[dict get $Calls $sid share]} {
            if {!$on} { $self ScreenStop $sid }
            return
        }
        if {$on && [dict get $Calls $sid vsource] ne "screen" && ![dict get $Calls $sid screen]
                && [$self ScreenBeside $sid]} {
            $self ScreenStart $sid [dict getdef $args -parent_window ""]
            return
        }
        if {!$on && [dict get $Calls $sid vsource] eq "screen" && [$self NativeBackend]} {
            $self EndShare $sid
            return
        }
        set refs [$self ContentsOf $sid video]
        if {![llength $refs]} { error "set_screen_share: call $sid has no video" }
        if {[dict get $Calls $sid screen] == $on} return
        dict set Calls $sid screen $on
        set names [jinglecategory::for_content [expr {$on ? "screen" : "camera"}]]
        set jingle [j jingle -ns urn:xmpp:jingle:1 {
            foreach {name creator} $refs {
                j content -creator $creator -name $name {
                    j description -ns urn:xmpp:jingle:apps:rtp:1 -media video {
                        foreach n [jinglecategory::nodes $names] { j #as-is $n }
                    }
                }
            }
        }]
        dict set jingle attrs action description-info
        dict set jingle attrs sid $sid
        # Through the seam: a Matrix call's driver has no form for it, and
        # the gateway's JID is no Jingle peer.
        $self SendJingle $sid $jingle
        $client emit calls <ScreenShare> -sid $sid -jid [jid bare [$client cget -jid]] -enabled $on
        return
    }

    # CallRow.category: what the peer's video shows, on a call with video.
    method CategoryField {sid call} {
        set video 0
        dict for {name c} [dict get $call contents] {
            if {[dict get $c media] eq "video" && ![dict get $c removed]
                    && [dict getdef $c screen ""] eq ""} { set video 1; break }
        }
        if {!$video} { return {} }
        list category [expr {[dict get $call peer_category] eq "screen" ? "screen" : "camera"}]
    }

    # The categories the peer's video descriptions in $jingle carry: screen
    # when one is slides, camera for speaker or main, "" when none says.
    proc PeerVideoCategory {jingle} {
        set out ""
        foreach c [dict get $jingle children] {
            if {[dict get $c tag] ne "content"} continue
            foreach d [xsearch $c description -ns urn:xmpp:jingle:apps:rtp:1] {
                if {[xsearch $d -get @media] ne "video"} continue
                set k [jinglecategory::content [jinglecategory::parse $d]]
                if {$k eq "screen"} { return screen }
                if {$k ne ""} { set out $k }
            }
        }
        return $out
    }

    # Only the call's peer's: a session-initiate is read here after its
    # handler, which may have refused it (a third party naming our sid).
    method NotePeerCategory {sid jingle from} {
        if {![$self PeerMatches $sid $from]} return
        set k [PeerVideoCategory [$self WithoutScreens $sid $jingle]]
        if {$k eq ""} return
        $self SetPeerCategory $sid $k
    }

    method SetPeerCategory {sid k} {
        set was [expr {[dict get $Calls $sid peer_category] eq "screen"}]
        dict set Calls $sid peer_category $k
        set now [expr {$k eq "screen"}]
        if {$now != $was} {
            $client emit calls <ScreenShare> -sid $sid \
                -jid [jid bare [dict get $Calls $sid peer]] -enabled $now
        }
    }

    # A description-info: the peer's categories, when that is all it says
    # (every content's description a video one carrying nothing but
    # <category/>); anything else is not understood (XEP-0166 7.2.5).
    method HandleDescriptionInfo {stanza jingle sid from} {
        set ok 0
        foreach c [dict get $jingle children] {
            if {[dict get $c tag] ne "content"} continue
            set d [lindex [xsearch $c description -ns urn:xmpp:jingle:apps:rtp:1] 0]
            if {$d eq "" || [xsearch $d -get @media] ne "video"} { set ok 0; break }
            set others [lmap k [dict get $d children] {
                if {[dict get $k ns] eq $::jinglecategory::NS} continue
                set k
            }]
            if {[llength $others] || ![llength [jinglecategory::parse $d]]} { set ok 0; break }
            set ok 1
        }
        if {!$ok} {
            $self IqError $stanza unsupported-info
            return
        }
        $self AckIq $stanza
        set jingle [$self WithoutScreens $sid $jingle]
        if {[xsearch $jingle content] eq ""} return
        $self SetPeerCategory $sid [PeerVideoCategory $jingle]
    }

    # -- XEP-0298 Coin (since 1.2.0) --------------------------------------
    #
    # A call's peer that mixes it says so with <conference-info
    # xmlns='urn:xmpp:coin:1' isfocus='true'/> in its session-initiate,
    # session-accept or a session-info (OnFocus), and sends RFC 4575
    # conference-info documents in IQ sets, with or without a <jingle sid/>
    # naming the session (OnConferenceIq). A document is taken only from the
    # call's peer, the one its sid names or else its one call with that
    # peer; it is merged by version into the call's ConferenceInfo (state
    # full replaces it, partial updates users and their endpoints by
    # entity, a user or endpoint state deleted removes it, a document state
    # deleted empties it; an older or equal version is ignored), answered by
    # conference_info and told as <ConferenceInfo>. A user whose entity is
    # no xmpp:, sip:, sips: or tel: URI is dropped by coin::parse_info;
    # whose a URI is stays the mixer's word, not verified.
    # urn:xmpp:coin:1 is advertised; we mix
    # nothing ourselves (group calls are XEP-0272 Muji).
    method OnFocus {sid from jingleNode} {
        if {![$self PeerMatches $sid $from]} return
        set f [coin::parse_focus $jingleNode]
        if {$f eq ""} return
        if {[dict get $Calls $sid focus] == $f} return
        dict set Calls $sid focus $f
        $client emit calls <ConferenceInfo> -sid $sid -info [$self ConferenceOf $sid]
    }

    method OnConferenceIq {stanza} {
        set from [xsearch $stanza -get @from]
        set sid [xsearch $stanza jingle -ns urn:xmpp:jingle:1 -get @sid]
        if {$sid eq ""} {
            set found {}
            dict for {s call} $Calls {
                if {[$self PeerMatches $s $from]} { lappend found $s }
            }
            if {[llength $found] == 1} { set sid [lindex $found 0] }
        }
        if {$sid eq "" || ![$self PeerMatches $sid $from]} {
            $self IqError $stanza unknown-session
            return
        }
        set doc [coin::parse_info $stanza]
        if {$doc eq ""} {
            $self IqError $stanza bad-request
            return
        }
        $self AckIq $stanza
        if {[$self MergeConference $sid $doc]} {
            $client emit calls <ConferenceInfo> -sid $sid -info [$self ConferenceOf $sid]
        }
    }

    # Merge a parsed document into the call's; 1 when it changed anything.
    method MergeConference {sid doc} {
        set cur [dict get $Calls $sid conference]
        set v [dict get $doc version]
        if {$cur ne "" && [::tacky::xmpp::isint $v]
                && [::tacky::xmpp::isint [dict get $cur version]]
                && $v <= [dict get $cur version]} {
            return 0
        }
        switch -- [dict get $doc state] {
            deleted {
                set new [dict replace $doc users {}]
            }
            partial {
                if {$cur eq ""} {
                    set new [dict replace $doc state full]
                    dict set new users [lmap u [dict get $doc users] {
                        if {[dict get $u state] eq "deleted"} continue
                        set u
                    }]
                } else {
                    set new $cur
                    foreach k {entity version subject display user_count} {
                        if {[dict get $doc $k] ne ""} { dict set new $k [dict get $doc $k] }
                    }
                    dict set new users [coin_merge_list [dict get $cur users] \
                        [dict get $doc users] user]
                }
            }
            default {
                set new [dict replace $doc users [lmap u [dict get $doc users] {
                    if {[dict get $u state] eq "deleted"} continue
                    set u
                }]]
            }
        }
        dict set Calls $sid conference $new
        return 1
    }

    # The call's ConferenceInfo as the wire answers it.
    method ConferenceOf {sid} {
        set c [dict get $Calls $sid conference]
        set out [dict create focus [dict get $Calls $sid focus] users {}]
        if {$c eq ""} { return $out }
        dict set out entity [dict get $c entity]
        dict set out subject [dict get $c subject]
        foreach k {version user_count} {
            if {[::tacky::xmpp::isint [dict get $c $k]]} { dict set out $k [dict get $c $k] }
        }
        dict set out users [lmap u [dict get $c users] {
            dict create entity [dict get $u entity] display [dict get $u display] \
                endpoints [lmap ep [dict get $u endpoints] {
                    dict create entity [dict get $ep entity] display [dict get $ep display] \
                        status [dict get $ep status] \
                        media [lmap m [dict get $ep media] {
                            dict create id [dict get $m id] type [dict get $m type] \
                                display [dict get $m display] status [dict get $m status]
                        }]
                }]
        }]
        return $out
    }

    tackymethod conference_info {args} {
        set sid [dict get $args -sid]
        if {![dict exists $Calls $sid]} { error "conference_info: no such call $sid" }
        $self ConferenceOf $sid
    }
}

# =========================================================================
# The short authentication string (the file header, "The SAS") lives in
# modules/sas.tcl: calls_sas, calls_sas_emoji and
# calls_sas_names. Only what reads the Jingle stays here.
# =========================================================================

# The disco features calls may claim on a backend with capabilities $caps
# (tacky::media capabilities), the way jinglefile claims its data channel
# only when the backend has one: Jingle itself always (a file goes over
# IBB with no media at all); RTP, audio, JMI, DTLS-SRTP and ICE-UDP only
# when the backend carries an audio call;
# video only when it carries a video one too. DTLS and ICE-UDP are also
# what a data channel runs on.
# An error for $verb when no media backend is open: the one asked for would
# not open at startup (tacky/xmpp/modules/media.tcl), and a call started or
# answered now could only fail later, at its first peer connection.
proc calls_require_media {verb} {
    if {[::tacky::media backend] ne ""} return
    set st [::tacky::media status]
    set why [dict get $st reason]
    if {[dict get $st requested] ne ""} {
        set why "[dict get $st requested]: $why"
    }
    error "$verb: calls are unavailable, no media backend is open ($why)"
}

# The type of the first gateway identity among a disco#info's (dicts with
# category and type): `telegram` for tackygram, `gateway` for one that names
# no type; "" when none is a gateway.
proc calls_gateway_type {identities} {
    foreach id $identities {
        if {[dict getdef $id category ""] ne "gateway"} continue
        set type [dict getdef $id type ""]
        return [if {$type eq ""} {string cat gateway} else {string cat $type}]
    }
    return ""
}

# Whether the error $stanza is a domain's own word that it answers no
# disco#info, not another's that it could not be asked.
proc calls_domain_refused {stanza} {
    foreach condition {service-unavailable feature-not-implemented item-not-found not-allowed} {
        if {[llength [xsearch $stanza error $condition]]} {
            return [expr {[xsearch $stanza error -get @type] eq "cancel"}]
        }
    }
    return 0
}

# The restart transports $more (content name -> ice-udp transport) over
# those held, $held: new credentials replace a content's, more candidates
# under the same ones join them.
proc calls_join_restarts {held more} {
    dict for {name t} $more {
        if {[dict exists $held $name]
                && [xsearch [dict get $held $name] -get @ufrag] eq [xsearch $t -get @ufrag]} {
            set old [dict get $held $name]
            dict set old children [concat [dict get $old children] [dict get $t children]]
            dict set held $name $old
        } else {
            dict set held $name $t
        }
    }
    return $held
}

proc calls_features {caps} {
    set has [list apply {{caps flag} {
        expr {[dict exists $caps $flag] && [dict get $caps $flag]}
    }} $caps]
    set out [list urn:xmpp:jingle:1]
    if {[{*}$has audioCalls]} {
        lappend out urn:xmpp:jingle:apps:rtp:1 urn:xmpp:jingle:apps:rtp:audio \
            urn:xmpp:jingle-message:0
        if {[{*}$has videoCalls]} { lappend out urn:xmpp:jingle:apps:rtp:video }
        if {[{*}$has twoVideos]} { lappend out https://ns.another.im/jingle/two-videos/0 }
        # What jinglesdp maps both ways on every RTP description, each a
        # MUST to advertise when supported: rtcp-fb and trr-int (XEP-0293
        # §4), rtp-hdrext (XEP-0294 §4), ssrc and ssrc-group (XEP-0339 §3).
        lappend out urn:xmpp:jingle:apps:rtp:rtcp-fb:0 \
            urn:xmpp:jingle:apps:rtp:rtp-hdrext:0 urn:ietf:rfc:5576
    }
    if {[{*}$has audioCalls] || [{*}$has dataChannel]} {
        # <group/> (XEP-0338 §3) rides on a data channel's session as well.
        lappend out urn:xmpp:jingle:apps:dtls:0 urn:xmpp:jingle:transports:ice-udp:1 \
            urn:ietf:rfc:5888
    }
    return $out
}

# Whether a content's senders $new asks for no direction beyond $negotiated
# (XEP-0166 senders: both, initiator, responder, none).
proc calls_senders_within {new negotiated} {
    set roles {both {initiator responder} initiator initiator responder responder none {}}
    foreach r [dict get $roles $new] {
        if {$r ni [dict get $roles $negotiated]} { return 0 }
    }
    return 1
}

# content name -> {ufrag pwd} of every ice-udp transport in a jingle node
# (inside a data-channel wrapper too) that has both.
proc calls_ice_credentials {jingle} {
    set out {}
    foreach c [dict get $jingle children] {
        if {[dict get $c tag] ne "content"} continue
        set t [xsearch $c transport -ns $::tacky_jingle::NS_ICE_UDP -get node]
        if {$t eq ""} continue
        lassign [xsearch $t -get {@ufrag @pwd}] ufrag pwd
        if {$ufrag eq "" || $pwd eq ""} continue
        dict set out [xsearch $c -get @name] [list $ufrag $pwd]
    }
    return $out
}

# $jingle with the ice-udp transport of each content named in $byName
# replaced: the new ufrag, pwd and candidates, the old fingerprint and
# options kept (an ICE restart does not touch DTLS).
proc calls_replace_transports {jingle byName} {
    set out {}
    foreach c [dict get $jingle children] {
        if {[dict get $c tag] eq "content" && [dict exists $byName [xsearch $c -get @name]]} {
            set fresh [dict get $byName [xsearch $c -get @name]]
            set kids {}
            foreach k [dict get $c children] {
                if {[dict get $k tag] eq "transport" && [dict get $k ns] eq $::tacky_jingle::NS_ICE_UDP} {
                    foreach a {ufrag pwd} {
                        dict set k attrs $a [xsearch $fresh -get @$a]
                    }
                    set tk {}
                    foreach t [dict get $k children] {
                        if {[dict get $t tag] ne "candidate"} { lappend tk $t }
                    }
                    foreach t [dict get $fresh children] {
                        if {[dict get $t tag] eq "candidate"} { lappend tk $t }
                    }
                    dict set k children $tk
                }
                lappend kids $k
            }
            dict set c children $kids
        }
        lappend out $c
    }
    dict set jingle children $out
    return $jingle
}

# $jingle with a DTLS fingerprint put in each ice-udp transport that has
# none: the one $byName (content name -> fingerprint node) has for that
# content, or the first it has (BUNDLE: one DTLS association for all).
proc calls_merge_fingerprints {jingle byName} {
    if {[dict size $byName] == 0} { return $jingle }
    set first [lindex [dict values $byName] 0]
    set out {}
    foreach c [dict get $jingle children] {
        if {[dict get $c tag] eq "content"} {
            set name [xsearch $c -get @name]
            set fp [if {[dict exists $byName $name]} {dict get $byName $name} else {string cat $first}]
            set kids {}
            foreach k [dict get $c children] {
                if {[dict get $k tag] eq "transport" && [dict get $k ns] eq $::tacky_jingle::NS_ICE_UDP
                        && [xsearch $k fingerprint -ns $::tacky_jingle::NS_DTLS -get node] eq ""} {
                    dict lappend k children $fp
                }
                lappend kids $k
            }
            dict set c children $kids
        }
        lappend out $c
    }
    dict set jingle children $out
    return $jingle
}

# The first DTLS fingerprint of a (plaintext) jingle node, as "HASH DIGITS"
# is read by jinglesdp: the digits alone, or "" when there is none.
# Every DTLS fingerprint of a jingle node, one per content that carries
# one, in content order, the same digits twice once (calls_fp_normalise):
# the SAS's input.
proc calls_fingerprints {jingle} {
    set out {}
    set seen {}
    foreach content [dict get $jingle children] {
        if {[dict get $content tag] ne "content"} continue
        foreach t [dict get $content children] {
            if {[dict get $t tag] ne "transport"} continue
            set fp [string trim [xsearch $t fingerprint -ns urn:xmpp:jingle:apps:dtls:0 -get body]]
            if {$fp eq ""} continue
            set n [calls_fp_normalise $fp]
            if {[dict exists $seen $n]} continue
            dict set seen $n 1
            lappend out $fp
        }
    }
    return $out
}

proc calls_first_fingerprint {jingle} {
    foreach content [dict get $jingle children] {
        if {[dict get $content tag] ne "content"} continue
        foreach t [dict get $content children] {
            if {[dict get $t tag] ne "transport"} continue
            set fp [xsearch $t fingerprint -ns urn:xmpp:jingle:apps:dtls:0 -get body]
            if {$fp ne ""} { return [string trim $fp] }
        }
    }
    return ""
}

# =========================================================================
# What a 1:1 call shares with the other Jingle users (jinglefile.tcl): the
# OMEMO sealing of DTLS fingerprints both ways, the codec filter and the two
# IQ replies. Procs, not methods, so another snit type can call them; the
# namespaces are the module's typevariables spelled out.
# =========================================================================

namespace eval ::tacky_jingle {
    variable NS_ICE_UDP    urn:xmpp:jingle:transports:ice-udp:1
    variable NS_DTLS       urn:xmpp:jingle:apps:dtls:0
    variable NS_OMEMO_DTLS http://gultsch.de/xmpp/drafts/omemo/dlts-srtp-verification
    variable NS_RTP        urn:xmpp:jingle:apps:rtp:1
    variable ERRORS {
        out-of-order     {unexpected-request wait}
        tie-break        {conflict cancel}
        unknown-session  {item-not-found cancel}
        unsupported-info {feature-not-implemented modify}
    }
}

# Every DTLS fingerprint in a jingle node, sealed for $peer (a bare JID):
# the plaintext <fingerprint xmlns=dtls:0> becomes one in the draft's
# namespace with the same hash and setup, holding an OMEMO <encrypted/>
# whose payload is the fingerprint text. Raises TACKY_OMEMO_NOT_READY or
# TACKY_OMEMO_TERMINAL exactly as `omemo encrypt` does.
proc jingle_seal_fingerprints {client jingle peer {encrypt ""}} {
    set out {}
    foreach content [dict get $jingle children] {
        if {[dict get $content tag] eq "content"} {
            set kids {}
            foreach k [dict get $content children] {
                if {[dict get $k tag] eq "transport"
                        && [dict get $k ns] eq $::tacky_jingle::NS_ICE_UDP} {
                    set k [jingle_seal_transport $client $k $peer $encrypt]
                }
                lappend kids $k
            }
            dict set content children $kids
        }
        lappend out $content
    }
    dict set jingle children $out
    return $jingle
}

# The OMEMO devices every sealed fingerprint in a jingle node was wrapped for
# (the <key rid/> of each <encrypted/>), with repeats.
proc jingle_sealed_rids {jingle} {
    xsearch $jingle content transport fingerprint -ns $::tacky_jingle::NS_OMEMO_DTLS \
        encrypted header key -gather @rid
}

# Why $peer's device $dev, the one that announced itself in the call, was not
# sealed for: {reason-here text-for-the-peer}. $trust is omemo trustOf's.
proc calls_unsealed_reason {peer dev trust} {
    switch -- $trust {
        undecided {
            list "$peer is on a new device ($dev) whose OMEMO key you have not\
                    verified: verify it and call again" \
                "the other side has not verified this device's OMEMO key"
        }
        untrusted {
            list "$peer is on a device ($dev) whose OMEMO key you declined" \
                "the other side declined this device's OMEMO key"
        }
        compromised {
            list "$peer is on a device ($dev) whose OMEMO key changed: verify it\
                    and call again" \
                "the other side has not verified this device's new OMEMO key"
        }
        "" {
            list "the OMEMO key of $peer's device $dev did not arrive" \
                "the other side has no OMEMO key for this device"
        }
        default {
            list "no OMEMO session with $peer's device $dev" \
                "the other side has no OMEMO session with this device"
        }
    }
}

# $encrypt, a command prefix taking the fingerprint text and returning the
# <encrypted/>, is `omemo encrypt` for $peer by default (OMEMO 0.3, as the
# draft has it); jinglefile passes an OMEMO 2 one for a peer that reads it.
proc jingle_seal_transport {client transport peer {encrypt ""}} {
    if {$encrypt eq ""} { set encrypt [list $client omemo encrypt $peer] }
    set kids {}
    foreach k [dict get $transport children] {
        if {[dict get $k tag] eq "fingerprint"
                && [dict get $k ns] eq $::tacky_jingle::NS_DTLS} {
            set enc [{*}$encrypt [dict get $k body]]
            set attrs {}
            foreach a {hash setup} {
                if {[dict exists $k attrs $a]} {
                    lappend attrs -$a [dict get $k attrs $a]
                }
            }
            set k [j fingerprint -ns $::tacky_jingle::NS_OMEMO_DTLS {*}$attrs {
                j #as-is $enc
            }]
        }
        lappend kids $k
    }
    dict set transport children $kids
    return $transport
}

# The inverse, on a description from $peer (bare): a transport carrying the
# draft's <fingerprint/> and no plaintext one is opened with the peer's
# OMEMO session and the plaintext put back where jinglesdp reads it. One
# carrying both is taken as plaintext here; OpenFingerprints has already
# failed the call for it when the peer announced a device. Returns
# {ok $jingle {device fingerprint trust}} with the verification when one
# was opened, {ok $jingle ""} when nothing was sealed, or {failed $reason}.
#
# A description is verified only when every transport in it was sealed and
# opened: DTLS runs against one fingerprint (libdatachannel takes the first
# m-section's), so a sealed one on one content beside a plaintext one -- or
# none -- on another is a server keeping the badge while it replaces the key
# the handshake checks, and fails closed. So does one whose transports were
# sealed by two different devices: the badge names one device, and the
# other's key would go unnamed.
# Cancel every `after` whose script is a mymethod of the instance whose
# namespace is $selfns (`${selfns}::my METHOD ...`): for a destructor, which
# leaves the instance command gone and any timer still pointing at it a
# background error in waiting.
proc cancel_instance_timers {selfns} {
    foreach id [tacky::clock after info] {
        if {[catch {lindex [tacky::clock after info $id] 0} script]} continue
        if {[catch {lindex $script 0} head] || $head ne "${selfns}::my"} continue
        tacky::clock after cancel $id
    }
}

# Whether any ICE transport of a jingle node carries a sealed
# (OMEMO-verified DTLS) fingerprint.
proc jingle_has_sealed_fingerprint {jingle} {
    foreach content [dict getdef $jingle children {}] {
        if {[dict get $content tag] ne "content"} continue
        foreach k [dict getdef $content children {}] {
            if {[dict get $k tag] eq "transport"
                    && [xsearch $k fingerprint -ns $::tacky_jingle::NS_OMEMO_DTLS -get node] ne ""} {
                return 1
            }
        }
    }
    return 0
}

# Whether any ICE transport of a jingle node carries a sealed DTLS
# fingerprint and no plaintext one: what only an OMEMO session opens.
proc jingle_has_sealed_only_fingerprint {jingle} {
    foreach content [dict getdef $jingle children {}] {
        if {[dict get $content tag] ne "content"} continue
        foreach k [dict getdef $content children {}] {
            if {[dict get $k tag] eq "transport"
                    && [xsearch $k fingerprint -ns $::tacky_jingle::NS_OMEMO_DTLS -get node] ne ""
                    && [xsearch $k fingerprint -ns $::tacky_jingle::NS_DTLS -get node] eq ""} {
                return 1
            }
        }
    }
    return 0
}

# Whether any ICE transport of a jingle node carries both a plaintext and
# a sealed DTLS fingerprint.
proc jingle_has_doubled_fingerprint {jingle} {
    foreach content [dict getdef $jingle children {}] {
        if {[dict get $content tag] ne "content"} continue
        foreach k [dict getdef $content children {}] {
            if {[dict get $k tag] eq "transport"
                    && [xsearch $k fingerprint -ns $::tacky_jingle::NS_OMEMO_DTLS -get node] ne ""
                    && [xsearch $k fingerprint -ns $::tacky_jingle::NS_DTLS -get node] ne ""} {
                return 1
            }
        }
    }
    return 0
}

proc jingle_open_fingerprints {client jingle peer} {
    set verified ""
    set unsealed 0
    set out {}
    foreach content [dict get $jingle children] {
        if {[dict get $content tag] eq "content"} {
            set kids {}
            foreach k [dict get $content children] {
                if {[dict get $k tag] eq "transport"
                        && [dict get $k ns] eq $::tacky_jingle::NS_ICE_UDP} {
                    set r [jingle_open_transport $client $k $peer]
                    if {[lindex $r 0] eq "failed"} { return $r }
                    lassign $r - k v
                    if {$v eq ""} {
                        incr unsealed
                    } elseif {$verified ne "" && [lindex $v 0] != [lindex $verified 0]} {
                        return [list failed "fingerprints sealed by two devices"]
                    } else {
                        set verified $v
                    }
                }
                lappend kids $k
            }
            dict set content children $kids
        }
        lappend out $content
    }
    if {$verified ne "" && $unsealed} {
        return [list failed "a sealed fingerprint beside a transport not sealed"]
    }
    dict set jingle children $out
    return [list ok $jingle $verified]
}

# The digits a DTLS fingerprint of each hash we take from a sealed element
# has, in bytes (jingle_sealed_element).
namespace eval ::tacky_jingle {
    variable HASH_BYTES {sha-256 32 sha-384 48 sha-512 64}
}

# What a peer sealed in a transport's <fingerprint/>, $d as omemo
# decryptElement opened it: {ok {hash H setup S} digits} or {failed $reason}.
# Two forms, and nothing else:
#   - the digits as text, the draft's (OMEMO 0.3's payload, an OMEMO 2
#     envelope's <body/>): hash and setup are the outer element's $sealed,
#     which the draft leaves unprotected;
#   - under OMEMO 2, the whole XEP-0320 <fingerprint/> as the one element of
#     the envelope's <content/>, so that hash and setup are sealed too
#     (Psi's iris, docs/xsf-proposals/protoxep-omemo-dtls-verification.md):
#     both are taken from inside alone (jingle_sealed_element).
proc jingle_sealed_fingerprint {sealed d} {
    set content [dict getdef $d content {}]
    if {![llength $content]} {
        set body [string trim [dict get $d plaintext]]
        if {![regexp {^[0-9A-Fa-f]{2}(:[0-9A-Fa-f]{2})+$} $body]} {
            return [list failed "sealed fingerprint is not a fingerprint"]
        }
        set attrs {}
        foreach a {hash setup} {
            if {[dict exists $sealed attrs $a]} { dict set attrs $a [dict get $sealed attrs $a] }
        }
        return [list ok $attrs $body]
    }
    if {[llength $content] != 1 || [dict getdef $d has_body 0]} {
        return [list failed "sealed fingerprint is not a fingerprint alone"]
    }
    return [jingle_sealed_element $sealed [lindex $content 0]]
}

# The sealed element $inner: a XEP-0320 <fingerprint/> naming a hash we take
# (RFC 8122 forbids md2 and md5; sha-1 no peer has a reason to use), a DTLS
# role and digits of that hash's length. The outer element's attributes are
# the server's to write: they stand in for nothing, and one that says
# something else than the seal is a description rewritten on the way.
proc jingle_sealed_element {sealed inner} {
    if {[dict get $inner tag] ne "fingerprint" || [dict get $inner ns] ne $::tacky_jingle::NS_DTLS
            || [llength [dict get $inner children]]} {
        return [list failed "sealed fingerprint is not a fingerprint"]
    }
    set hash [string tolower [dict getdef $inner attrs hash ""]]
    if {![dict exists $::tacky_jingle::HASH_BYTES $hash]} {
        return [list failed "sealed fingerprint's hash '$hash' is not supported"]
    }
    set setup [dict getdef $inner attrs setup ""]
    if {$setup ni {active passive actpass}} {
        return [list failed "sealed fingerprint names no DTLS role"]
    }
    set body [string trim [dict get $inner body]]
    if {![regexp {^[0-9A-Fa-f]{2}(:[0-9A-Fa-f]{2})+$} $body]
            || [llength [split $body :]] != [dict get $::tacky_jingle::HASH_BYTES $hash]} {
        return [list failed "sealed fingerprint is not a $hash one"]
    }
    foreach {a v} [list hash $hash setup $setup] {
        if {[dict exists $sealed attrs $a] && [string tolower [dict get $sealed attrs $a]] ne $v} {
            return [list failed "sealed fingerprint's $a differs from the one beside the seal"]
        }
    }
    return [list ok [dict create hash $hash setup $setup] $body]
}

# {ok $transport {device fingerprint trust}} with the plaintext restored,
# {ok $transport ""} for one that was never sealed, or {failed $reason}
# ({failed $reason heal} when our OMEMO session could not open it).
proc jingle_open_transport {client transport peer} {
    set NS_DTLS $::tacky_jingle::NS_DTLS
    set NS_OMEMO_DTLS $::tacky_jingle::NS_OMEMO_DTLS
    set sealed [xsearch $transport fingerprint -ns $NS_OMEMO_DTLS -get node]
    if {$sealed eq ""
            || [xsearch $transport fingerprint -ns $NS_DTLS -get node] ne ""} {
        return [list ok $transport ""]
    }
    set enc ""
    foreach k [dict get $sealed children] {
        if {[dict get $k tag] ne "encrypted"} continue
        if {$enc ne ""} {
            return [list failed "sealed fingerprint carries two <encrypted/>"]
        }
        set enc $k
    }
    if {$enc eq ""} {
        return [list failed "sealed fingerprint carries no <encrypted/>"]
    }
    if {[llength [xsearch $transport fingerprint -ns $NS_OMEMO_DTLS -gather node]] > 1} {
        return [list failed "a transport carries two sealed fingerprints"]
    }
    set d [$client omemo decryptElement $enc $peer]
    if {[dict get $d status] ne "ok"} {
        set who [expr {[dict get $d device] ne "" ? " (device [dict get $d device])" : ""}]
        # A session of ours that is broken or missing (crypto, no_session:
        # the decrypt has set its heal off) or an account not ready yet is
        # no tampered seal: "heal", for a group-call leg that is dialled
        # again once the session is whole. A payload that failed its tag,
        # a seal not for us and the rest stay what they are.
        set heal [expr {[dict get $d status] eq "not_ready"
            || [dict getdef $d cause ""] in {crypto no_session} ? "heal" : ""}]
        return [list failed \
            "sealed fingerprint could not be opened$who: [dict get $d reason]" $heal]
    }
    # A device's trust does not stop its messages being read (omemo.tcl
    # Unwrap); a call sealed by a device the user refused is refused still,
    # as a JET transfer from one is (jinglefile.tcl).
    if {[dict getdef $d trust ""] in {untrusted compromised}} {
        return [list failed "sealed fingerprint from device [dict get $d device], marked [dict get $d trust]"]
    }
    set r [jingle_sealed_fingerprint $sealed $d]
    if {[lindex $r 0] eq "failed"} { return $r }
    lassign $r - opened body
    set attrs {}
    dict for {a v} $opened { lappend attrs -$a $v }
    set plain [j fingerprint -ns $NS_DTLS {*}$attrs -body $body]
    set kids {}
    foreach k [dict get $transport children] {
        if {[dict get $k tag] eq "fingerprint" && [dict get $k ns] eq $NS_OMEMO_DTLS} {
            lappend kids $plain
        } else {
            lappend kids $k
        }
    }
    dict set transport children $kids
    return [list ok $transport \
        [list [dict get $d device] [dict get $d fingerprint] [dict get $d trust]]]
}

# Walk a session-initiate's Jingle tree and drop, from each rtp
# <description>, every <payload-type> the backend cannot decode. Mirrors
# gajim's codec filter: keep the negotiation honest about what we can
# actually play. Otherwise a backend that auto-answers accepts everything
# the peer offered and is then free to be sent RTP in any of it -- rtc-ma's
# opus_decode -4 on every packet. A backend with no opinion for a kind (an
# empty list) has everything left in.
proc jingle_filter_codecs {jingle} {
    set codecs [::tacky::media codecs]
    set jc {}
    foreach c [dict get $jingle children] {
        if {[dict get $c tag] eq "content"} {
            set cc {}
            foreach d [dict get $c children] {
                if {[dict get $d tag] eq "description"
                        && [dict get $d ns] eq $::tacky_jingle::NS_RTP} {
                    set media ""
                    if {[dict exists $d attrs media]} {
                        set media [dict get $d attrs media]
                    }
                    set keep {}
                    if {[dict exists $codecs $media]} {
                        set keep [dict get $codecs $media]
                    }
                    if {[llength $keep]} {
                        dict set d children \
                            [jingle_keep_payload_types [dict get $d children] $keep]
                    }
                }
                lappend cc $d
            }
            dict set c children $cc
        }
        lappend jc $c
    }
    dict set jingle children $jc
    return $jingle
}

# $jingle without its webrtc-datachannel contents, which to_sdp would turn
# into an m=application section. A call's pc takes no data channel (it is
# created without -data, so nobody reads one): were SCTP negotiated on it,
# a channel the peer opened would sit unread, and under the datachannel
# backend its full receive queue blocks one of libdatachannel's pool
# threads for good, and the pc's teardown behind it.
proc calls_without_datachannels {jingle} {
    set kept {}
    foreach c [dict get $jingle children] {
        if {[dict get $c tag] eq "content"
                && [xsearch $c transport -ns $::jinglesdp::NS_DATACHANNEL -get node] ne ""} continue
        lappend kept $c
    }
    dict set jingle children $kept
    return $jingle
}

# The media of the first RTP description that offered payload-types and
# has none left once filtered, or "" when every one kept a codec.
proc calls_codecless {jingle filtered} {
    foreach c [dict get $jingle children] fc [dict get $filtered children] {
        if {[dict get $c tag] ne "content"} continue
        foreach d [dict get $c children] fd [dict get $fc children] {
            if {[dict get $d tag] ne "description"
                    || [dict get $d ns] ne $::tacky_jingle::NS_RTP} continue
            set before [llength [lsearch -all -index 1 \
                [lmap e [dict get $d children] { list x [dict get $e tag] }] payload-type]]
            set after [llength [lsearch -all -index 1 \
                [lmap e [dict get $fd children] { list x [dict get $e tag] }] payload-type]]
            if {$before > 0 && $after == 0} {
                set media [if {[dict exists $d attrs media]} {dict get $d attrs media} else {string cat rtp}]
                return $media
            }
        }
    }
    return ""
}

proc jingle_keep_payload_types {children keep} {
    set out {}
    foreach e $children {
        if {[dict get $e tag] eq "payload-type"} {
            set name ""
            if {[dict exists $e attrs name]} {
                set name [dict get $e attrs name]
            }
            if {[lsearch -exact -nocase $keep $name] < 0} continue
        }
        lappend out $e
    }
    return $out
}

# The <jingle action='session-terminate'> for $sid with $reason (XEP-0166
# 7.4), ready for `iq request -type set`.
proc jingle_terminate_payload {sid reason {text ""}} {
    set jingle [j jingle -ns urn:xmpp:jingle:1 {
        j reason {
            j $reason
            if {$text ne ""} { j text -body $text }
        }
    }]
    dict set jingle attrs action session-terminate
    dict set jingle attrs sid $sid
    return $jingle
}

# An IQ error answering $stanza: $condition either a stanza condition (RFC
# 6120 §8.3.3), of error type $type, or one of XEP-0166's Jingle conditions
# (§10), which travels beside the stanza condition and type
# ::tacky_jingle::ERRORS pairs it with, in its own namespace.
proc jingle_iq_error {client stanza condition {type cancel}} {
    set jcond ""
    if {[dict exists $::tacky_jingle::ERRORS $condition]} {
        set jcond $condition
        lassign [dict get $::tacky_jingle::ERRORS $condition] condition type
    }
    set payload [j error -type $type {
        j $condition -ns urn:ietf:params:xml:ns:xmpp-stanzas
        if {$jcond ne ""} {
            j $jcond -ns urn:xmpp:jingle:errors:1
        }
    }]
    $client iq respond -type error -for $stanza -payload $payload
}

# XEP-0298's partial merge (RFC 4575 section 4.6): $cur's users (or a
# user's endpoints, $kind endpoint) updated by $upd's, matched by entity: a
# deleted one goes, a partial user keeps its endpoints merged the same way,
# anything else replaces or joins the list.
proc coin_merge_list {cur upd kind} {
    # The bounds of one document (coin::parse_info) hold for the merge
    # too: a new entity past them is not taken.
    set max [expr {$kind eq "user" ? $::coin::MaxUsers : $::coin::MaxEndpoints}]
    foreach u $upd {
        set e [dict get $u entity]
        set i -1
        set n 0
        foreach c $cur {
            if {[dict get $c entity] eq $e} { set i $n; break }
            incr n
        }
        set st [dict getdef $u state ""]
        if {$st eq "deleted"} {
            if {$i >= 0} { set cur [lreplace $cur $i $i] }
            continue
        }
        if {$i >= 0 && $kind eq "user" && $st eq "partial"} {
            set old [lindex $cur $i]
            set m $old
            if {[dict get $u display] ne ""} { dict set m display [dict get $u display] }
            dict set m endpoints [coin_merge_list [dict get $old endpoints] \
                [dict get $u endpoints] endpoint]
            lset cur $i $m
        } elseif {$i >= 0} {
            lset cur $i $u
        } elseif {[llength $cur] < $max} {
            lappend cur $u
        }
    }
    return $cur
}

# -- Renegotiation helpers (tacky_calls, "Renegotiation") -------------------

# The words of $a that are not in $b, in $a's order.
proc calls_lsubtract {a b} {
    set out {}
    foreach x $a { if {$x ni $b} { lappend out $x } }
    return $out
}

# What a new local offer changes against a session's contents (name ->
# dict as NoteContents keeps them): {added removed}, the names of its live
# m-sections (port not zero) the session has not got live, and the live
# contents it rejects or leaves out.
proc calls_offer_changes {contents sdp} {
    set live {}
    foreach s [dict get [calls_sdp_split $sdp] sections] {
        if {![dict get $s rejected]} { lappend live [dict get $s mid] }
    }
    set added {}
    foreach mid $live {
        if {![dict exists $contents $mid] || [dict get $contents $mid removed]} {
            lappend added $mid
        }
    }
    set removed {}
    dict for {name c} $contents {
        if {![dict get $c removed] && $name ni $live} { lappend removed $name }
    }
    list $added $removed
}

# $jingle with only the contents named in $names; its groups as they are.
proc calls_jingle_only {jingle names} {
    set out {}
    foreach c [dict get $jingle children] {
        if {[dict get $c tag] eq "content" && [xsearch $c -get @name] ni $names} continue
        lappend out $c
    }
    dict set jingle children $out
    return $jingle
}

# $jingle without the contents named in $names, nor those names in its
# groups (a group left naming none goes).
proc calls_jingle_without {jingle names} {
    set out {}
    foreach c [dict get $jingle children] {
        set tag [dict get $c tag]
        if {$tag eq "content" && [xsearch $c -get @name] in $names} continue
        if {$tag eq "group"} {
            set kids {}
            foreach k [dict get $c children] {
                if {[xsearch $k -get @name] in $names} continue
                lappend kids $k
            }
            if {![llength $kids]} continue
            dict set c children $kids
        }
        lappend out $c
    }
    dict set jingle children $out
    return $jingle
}

# $jingle with the content nodes $contents after its own (one of a name it
# has replacing it), each new name added to every BUNDLE group it has.
proc calls_jingle_with {jingle contents} {
    set names [lmap c $contents {xsearch $c -get @name}]
    set jingle [calls_jingle_without $jingle $names]
    set out {}
    foreach c [dict get $jingle children] {
        if {[dict get $c tag] eq "group" && [xsearch $c -get @semantics] eq "BUNDLE"} {
            foreach name $names {
                dict lappend c children [j content -ns urn:xmpp:jingle:apps:grouping:0 -name $name]
            }
        }
        lappend out $c
    }
    dict set jingle children [concat $out $contents]
    return $jingle
}

# The ice-udp transport of the first content in $jingle that has one,
# without its candidates: the session's own, which BUNDLE puts every
# content on. "" when there is none.
proc calls_session_transport {jingle} {
    foreach c [dict get $jingle children] {
        if {[dict get $c tag] ne "content"} continue
        set t [xsearch $c transport -ns $::tacky_jingle::NS_ICE_UDP -get node]
        if {$t eq ""} continue
        set kids {}
        foreach k [dict get $t children] {
            if {[dict get $k tag] ne "candidate"} { lappend kids $k }
        }
        dict set t children $kids
        return $t
    }
    return ""
}

# The content nodes $contents on the session's transport $session: every
# DTLS fingerprint they carry (plain or sealed) replaced by the session's,
# and the session's ICE credentials where a content has none or no
# ice-udp transport at all. A pc has one certificate, verified when the
# session was set up; a content-add naming another is no way to swap it.
proc calls_on_session_transport {contents session} {
    if {$session eq ""} { return $contents }
    set fps {}
    foreach k [dict get $session children] {
        if {[dict get $k tag] eq "fingerprint"} { lappend fps $k }
    }
    set out {}
    foreach c $contents {
        set t [xsearch $c transport -ns $::tacky_jingle::NS_ICE_UDP -get node]
        if {$t eq "" || [xsearch $t -get @ufrag] eq ""} {
            set fresh $session
            if {$t ne ""} {
                foreach k [dict get $t children] {
                    if {[dict get $k tag] eq "candidate"} { dict lappend fresh children $k }
                }
            }
        } else {
            set fresh $t
            set kids {}
            foreach k [dict get $t children] {
                if {[dict get $k tag] ne "fingerprint"} { lappend kids $k }
            }
            dict set fresh children [concat $kids $fps]
        }
        set kids {}
        foreach k [dict get $c children] {
            if {[dict get $k tag] eq "transport"} continue
            lappend kids $k
        }
        lappend kids $fresh
        dict set c children $kids
        lappend out $c
    }
    return $out
}

# An SDP split at its m-lines: {head LINES sections {{media M port P mid
# MID lines LINES rejected R} ...}}, a section's mid its a=mid or, as jinglesdp reads
# it, its media kind, and rejected as jinglesdp reads that too (port zero,
# but not a=bundle-only's).
proc calls_sdp_split {sdp} {
    set head {}
    set sections {}
    set cur ""
    foreach raw [split $sdp "\n"] {
        set line [string trimright $raw "\r"]
        if {$line eq ""} continue
        if {[string match "m=*" $line]} {
            if {$cur ne ""} { lappend sections $cur }
            set parts [split [string range $line 2 end] " "]
            set cur [dict create media [lindex $parts 0] port [lindex $parts 1] \
                mid "" lines [list $line]]
            continue
        }
        if {$cur eq ""} {
            lappend head $line
            continue
        }
        if {[regexp {^a=mid:(\S+)} $line -> mid]} { dict set cur mid $mid }
        dict lappend cur lines $line
    }
    if {$cur ne ""} { lappend sections $cur }
    set out {}
    foreach s $sections rejected [::jinglesdp::Rejected [::jinglesdp::ParseSdp $sdp]] {
        if {[dict get $s mid] eq ""} { dict set s mid [dict get $s media] }
        dict set s rejected $rejected
        lappend out $s
    }
    dict create head $head sections $out
}

# $sdp with the attribute $line in the section $mid, unless it has one of
# that name.
proc calls_sdp_mark {sdp mid line} {
    set name [lindex [split $line :] 0]:
    set split [calls_sdp_split $sdp]
    set lines [dict get $split head]
    foreach s [dict get $split sections] {
        lappend lines {*}[dict get $s lines]
        if {[dict get $s mid] eq $mid && [lsearch [dict get $s lines] $name*] < 0} { lappend lines $line }
    }
    return "[join $lines "\r\n"]\r\n"
}

# A section rejected (RFC 3264 6: port zero), its mid kept.
proc calls_sdp_rejected {section} {
    set parts [split [string range [lindex [dict get $section lines] 0] 2 end] " "]
    set formats [lrange $parts 3 end]
    if {![llength $formats]} { set formats 0 }
    dict set section port 0
    dict set section rejected 1
    dict set section lines [list \
        "m=[lindex $parts 0] 0 [lindex $parts 2] [join $formats { }]" \
        "c=IN IP4 0.0.0.0" "a=mid:[dict get $section mid]" "a=inactive"]
    return $section
}

# $sdp with its m-sections in the order of $template's (RFC 3264 8: a
# description keeps every m-line of the last, in place), its own the
# template lacks after them; a mid of the template's $sdp has not, or one
# named in $reject, rejected; a=group:BUNDLE without those; and the
# origin's version $version when one is given.
proc calls_sdp_align {sdp template {reject {}} {version ""}} {
    set ours [calls_sdp_split $sdp]
    set byMid {}
    foreach s [dict get $ours sections] { dict set byMid [dict get $s mid] $s }
    set sections {}
    set seen {}
    foreach s [dict get [calls_sdp_split $template] sections] {
        set mid [dict get $s mid]
        lappend seen $mid
        if {[dict exists $byMid $mid] && $mid ni $reject} {
            lappend sections [dict get $byMid $mid]
        } elseif {[dict exists $byMid $mid]} {
            lappend sections [calls_sdp_rejected [dict get $byMid $mid]]
        } else {
            lappend sections [calls_sdp_rejected $s]
        }
    }
    foreach s [dict get $ours sections] {
        if {[dict get $s mid] in $seen} continue
        if {[dict get $s mid] in $reject} { set s [calls_sdp_rejected $s] }
        lappend sections $s
    }
    set live {}
    foreach s $sections {
        if {![dict get $s rejected]} { lappend live [dict get $s mid] }
    }
    set lines {}
    foreach line [dict get $ours head] {
        if {[string match "a=group:BUNDLE*" $line]} {
            set named [lrange [split $line " "] 1 end]
            set bundled [lmap mid $live { if {$mid ni $named} continue; set mid }]
            if {![llength $bundled]} continue
            set line "a=group:BUNDLE [join $bundled { }]"
        } elseif {$version ne "" && [string match "o=*" $line]} {
            set o [split [string range $line 2 end] " "]
            set line "o=[join [lreplace $o 2 2 $version] { }]"
        }
        lappend lines $line
    }
    foreach s $sections { lappend lines {*}[dict get $s lines] }
    return "[join $lines "\r\n"]\r\n"
}
