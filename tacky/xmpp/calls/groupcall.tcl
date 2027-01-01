# Group calls: XEP-0272 Multiparty Jingle (Muji) with XEP-0482 call
# invites. Everyone taking part announces the call in their MUC presence,
# and every participant holds one Jingle session with every other: a mesh.
# Those sessions are ordinary tacky_calls legs (calls.tcl, "Group-call
# legs"); this module decides where the call is held, who calls whom and
# when, and which payload types are announced. Ported from upstream tacky's
# groupcall.tcl (e7b5109), with the gaps its review found closed (see
# "Tie-breaks" and "Held initiates" below).
#
# A call is a room, and its bare JID is the call's id (-jid below). Two
# kinds:
#
#   hosted   the room is the call's own, as Dino holds them: made for it
#            (members-only, real JIDs shown, not persistent, not public),
#            joined hidden (muc JoinHidden: none of its events reach the
#            host, the chat list or the store) under a random nick per
#            device, and pointed at by an invite posted to the chat it was
#            started from. The random nick is what makes it work for an
#            account with several devices: under a shared nick the room
#            shows one session's presence for all of them.
#   in-room  the call is held in a group chat we are in, under our nick
#            there, as Movim holds them. We join these; we never start one.
#
# A Matrix chat's call (a chat through a gateway that speaks
# https://ns.another.im/matrix-rtc/0) is a MatrixRTC call, not a Muji one: every verb
# below on such a chat is matrixrtc.tcl's (Way), and its events carry
# `-kind matrixrtc` and `-focus`, which this module's <State> leaves alone.
# Since 1.3.0 a MUX voice channel's call (a channel whose disco#info says
# https://ns.another.im/mux/voice/0) is muxvoice.tcl's the same way
# (Way), `-kind muxvoice`, its SFU half livekit.tcl's engine over
# tacky::livekit; `invite` on it sends XEP-0482 with a <voice channel/>, and
# `decline` of such an invite answers <reject> as for any call invite.
#
# tacky groupcall start        -acc A -chat $chat ?-video 0|1? ?-allow_clear 0|1?
# tacky groupcall join         -acc A -jid $room ?-video 0|1? ?-chat $chat? ?-id $inviteId? ?-allow_clear 0|1? ?-in_call 0|1?
# tacky groupcall join         -acc A -chat $chat -message_id $id ?-video 0|1? ?-allow_clear 0|1?
# tacky groupcall decline      -acc A -chat $chat -id $id ?-allow_clear 0|1?
# tacky groupcall leave        -acc A -jid $room   ;# or the chat of a start whose room is not made yet (since 1.5.0-rc2)
# tacky groupcall set_video    -acc A -jid $room -on 0|1
# tacky groupcall set_mute     -acc A -jid $room -enabled 0|1   ;# since 1.3.0
# tacky groupcall set_screen_share -acc A -jid $room -enabled 0|1 ?-audio 0|1?   ;# since 1.3.0, MatrixRTC; -audio since 1.3.0-rc1; Muji since 1.3.0-rc9
# tacky groupcall watch_stream -acc A -jid $channel (-occupant_id ID | -nick N) -enabled 0|1   ;# since 1.3.0-beta6, MUX voice; MatrixRTC since 1.3.0-rc11
# tacky groupcall set_deafen   -acc A -jid $room -enabled 0|1   ;# since 1.3.0-rc11, MatrixRTC and MUX voice
# tacky groupcall set_listen   -acc A -jid $room -occupant_id ID -enabled 0|1   ;# since 1.3.0-rc11, MatrixRTC and MUX voice
# tacky groupcall invite       -acc A -jid $room -to $bareJid ?-allow_clear 0|1?
# tacky groupcall status       -acc A -jid $room   ;# GroupcallStatus
# tacky groupcall participants -acc A -jid $room   ;# list<GroupcallParticipant>
# tacky groupcall list         -acc A              ;# list<GroupcallCall>
# tacky groupcall in_call      -acc A -jid $room   ;# bool
# tacky groupcall get          -acc A ?-jid $room? ?-chat $chat?  ;# list<GroupcallState>
#
# Events (schema/tacky.schema.json, module groupcall): <Changed> <Started>
# <StartFailed> <Joined> <PeerJoined> <PeerLeft> <Left> <Warning> <Invited>
# <VideoPreview> <State> <AudioLevels> <ScreenShare> <StreamWatch>.
# <Changed> is room-level and fires for every room we are in, in the call
# or not: what a "call in progress - join" banner watches. The per-leg media state is the calls module's (<Active>,
# <Ended>, <Failed>, <Warning>, <VideoTrack>, <VideoPreview>, <VideoEnded>),
# keyed by the sid <PeerJoined> handed out. <AudioLevels> (since 1.3.0) is
# the speaking indicator, at most four a second while we are in a call
# (LevelTick); a participant's mute (calls <PeerState>, XEP-0167) is their
# row's audio_muted and video_muted in <State>.
#
# <State> is all of that folded into one snapshot of the room's call, for a
# host that draws from one (upstream tacky's <State>, which quackchat's Qt
# and Android frontends read): phase idle (a call in a room of ours we are
# not in), joining, live or ended, and a row per occupant in the call, us
# left out, with their leg's state, reason, warning, video stream and
# security (the verdict and SAS of calls <Encryption> and <Security>). It
# goes out at most once per room per event-loop turn and only when it
# changed; ended once, with the reason ("" for our own leave); a last idle
# with count 0 and nobody in it says there is nothing left to show. It is
# built from this module's own events and the calls events of our legs
# (see "<State>" below) and changes nothing about them.
#
# Joining: <muji><preparing/></muji> goes out and we wait for our own echo
# (ECHO_TIMEOUT_MS); occupants still preparing then get PREPARE_TIMEOUT_MS.
# We announce the payload types the room agrees on (XEP-0272 §3: the
# intersection of what everyone announced, by codec, with the room's ids,
# cut down to what `tacky::media payloadTypes` says our backend does) and
# call everyone already announced: the joiner initiates, so no pair calls
# twice. Whoever announces after us calls us, through AcceptSession. leave
# clears the presence before terminating (§4). The <muji/> rides the room
# presence muc keeps for us (muc SetPresenceExtension), so our show and
# status stay on it.
#
# Sessions go to real JIDs (XEP-0272 v0.2), so in a semi-anonymous room a
# participant whose JID is hidden gets a <Warning> and no leg; a hosted
# call's room always shows them.
#
# Tie-breaks. Two participants who announce within one presence round trip
# of each other each see the other only once announced, and by the joiner
# rule each waits for the other to call. So a participant who announced
# after us and has not called within EXPECT_MS is called by whichever of
# the two has the lower real JID (the other waits twice as long before it
# does the same). Should both initiate at once anyway, the crossing
# initiates are settled as XEP-0166 §7.2.16 says, the lower sid winning
# (calls CrossesOurInitiate on one side, AcceptSession superseding our own
# unanswered leg on the other): one leg per pair either way.
#
# Redials. A leg that ends while both of us still announce the call (ICE
# failed, the setup timed out, our initiate was refused) is dialled again,
# by the same rule (MaybeRedial), up to MAX_REDIALS times in a row; one
# that failed closed on its seal is not (Sealed legs). One whose
# participant's OMEMO keys did not come in time failed on no seal: calls
# ends it with timeout, not security-error, and it is redialled.
#
# Held initiates. A joiner's session-initiate can reach us before the MUC
# broadcast of the presence that announces them: the two travel different
# paths. An initiate naming a call we are in, from a full JID that is not
# (yet) an announced participant's, is therefore not refused at once: the
# IQ is held for HOLD_MS, at most MAX_HELD per call (MAX_HELD_UNSEEN of them
# for senders not in the room at all, one per account), and answered once that
# presence arrives (the leg opens) or the wait runs out (item-not-found, as
# for any unknown sid).
#
# Admission to a hosted call's room. The starter, its owner, makes everyone
# in the chat an *admin* -- not an owner (upstream's and Dino's choice),
# which would let any participant reconfigure the room (make its JIDs
# hidden, open it), destroy it or throw the others out, but more than a
# member, so that every participant can let someone in. Whoever of us is in
# the call as owner or admin admits a late arrival to the chat
# (OnChatPresence) and whom it `invite`s, so the call stays open to the
# chat after the starter has left. An admin can grant no more than
# membership (XEP-0045 §9.3; admin is an owner's to give, §10.6), so the
# starter admits as admin and an admin as member (AdmitAs). The price: an
# admin may ban a member. A call from Dino gives us its own affiliation,
# and we admit with it whatever it allows; a member, as someone else's room
# may make us, admits nobody.
#
# Sealed legs. A one-to-one call seals its DTLS fingerprints with OMEMO once
# both sides announced a device in their JMI <propose/> and <proceed/>
# (calls.tcl, "OMEMO-verified DTLS"); a leg has no JMI, the room presence
# being its ring, so the device rides there: a <device xmlns=NS_OMEMO_DTLS
# id=.../> child of our <muji/>, as it is a child of <propose/>, in the
# <preparing/> presence and the announcing one alike. Monocles names its
# own as an attribute, <muji device='N'>, and reads only that: ours is
# written both ways, and theirs read from the child, else the attribute
# (since 1.5.0; anotherim-js #276). This is an
# extension of the draft that Dino 0.5 shares: it announces its device
# there too and seals its legs' fingerprints with OMEMO 0.3 -- but sends
# them in the clear when it has no session with the device we announced
# (tests/interop/dino, 2026-11-29), which fails that leg closed here as
# any unsealed answer to an announcement does. Movim announces nothing,
# and its legs are plaintext, taken only with the user's yes (Unencrypted
# calls). Ours is decided once per join (OwnDevice:
# an OMEMO identity on our published list, as calls OwnOmemoDevice asks),
# so every presence of the call says the same. A participant's device is
# taken only from the room's presence of them with their real full JID in
# it (OnPresence), kept with that JID, and handed to a leg only when the
# leg goes to that very JID and we announced ours (PeerDevice): Dial passes
# it to calls StartGroupSession, an inbound leg's OpenGroupLeg asks for it.
# Such a leg's session-initiate and session-accept carry the fingerprint
# sealed, a sealed one that will not open fails that leg closed
# (security-error, as a 1:1 call does), the call going on with the others,
# and a participant that announced nothing gets the plaintext, its answer
# taken only as Unencrypted calls says.
# Each leg's verdict and SAS (calls <Encryption>, <Security>) stand in its
# participant's row of <State>. A leg that failed closed on its seal, by
# our security-error or the participant's (calls TakeSealFailure), is not
# dialled again (Redials are for transport and ICE drops): its row stays
# failed with encryption `failed` and what was known of the device, for
# the host to show as not verified and the person to decide; a new leg
# comes only from the participant's own initiate or their next arrival.
# A seal only our own OMEMO session could not read (broken or missing,
# which the decrypt sets healing) is no such failure: we say
# security-error, and dial the leg again as a dropped one.
#
# Sealed invites (since 1.2.1). In a chat whose OMEMO is on
# (omemo IsEnabled), our XEP-0482 invites and answers (<invite/>,
# <accept/>, <reject/>, <left/>, <retract/>: start, invite, join, decline,
# leave) go inside an OMEMO 2 envelope (XEP-0420 <content/>, omemo
# encrypt_envelope) with nothing of them beside the ciphertext, never in
# the clear: the room's JID is where our microphone goes. OMEMO 0.3 seals
# a body's text alone, so the envelope goes to the chat's devices on a :2
# list and ours, one on the 0.3 list alone left out (Dino's today); a chat
# with no :2 device to reach gets nothing. `start` and `invite` refuse
# such a chat up front, errorcode {TACKY GROUPCALL ENCRYPTED}; an answer
# (join's accept, decline's reject, leave's left or retract) is withheld
# and a <Warning> says so, the join, the decline or the leave itself
# going on. A send whose keys are still being fetched waits for them
# (SEAL_RETRY_MS, at most SEAL_TRIES times), then is withheld as well. A
# contact with no OMEMO at all, where the chat's default turned it off
# (omemo DefaultPlaintext), and a chat whose OMEMO is off get them in the
# clear. An enveloped invite or answer is read as a clear one is
# (omemo SynthesisePlain puts the envelope's <content/> on the message
# message.tcl reads). Since 1.2.6 an answer goes the way its invite came:
# accept, reject and left to an invite that arrived in the clear (its row
# marked `clear`, message.tcl) go in the clear, as Dino sends its invites
# and as its 0.3-only devices can read them -- the invite told the room
# and the call already; an answer to a sealed invite, and anything of a
# call we started, go sealed as above. Since 1.4.0 the reading side
# holds the same line (message/callanswers.tcl, issue #96): an
# invite read under OMEMO 2 takes only an answer opened under OMEMO 2.
# Since 1.2.4 a sealed <invite/> carries XEP-0384's
# fallback body beside the ciphertext, as every OMEMO message does, so a
# push service that tells a message from a sealed signal by its body wakes
# the peer's phone for the call; the answers stay bodiless, signals. Since
# 1.3.0 meetings.tcl's XEP-0483 invitations and answers go the same way
# (Post, Seal).
#
# Unencrypted calls (since 1.3.0-rc9, the owner's rulings of 2026-11-30).
# No leg goes unencrypted without the user's yes, whatever the peer
# supports. Where a call cannot be encrypted -- an invite or answer to a
# chat whose OMEMO is on and whose peer has OMEMO 0.3 alone (Dino's); a leg
# whose participant announced an OMEMO device and then sent its DTLS
# fingerprint unsealed (Dino 0.5 with no OMEMO session with ours); a leg
# where either of us announced no device (a client without OMEMO, Movim's)
# -- the default is to refuse and fail closed. Where it can tell before
# (RefuseClearLeg: this build has no OMEMO, or the contact shows no OMEMO
# device at all), start, invite and join from a contact's chat refuse at
# once ({TACKY GROUPCALL ENCRYPTED}), so the host asks first: once a
# two-person call's only leg is refused the other side may leave (Dino
# does), and a yes after that dials nobody. Only `-allow_clear 1` on start,
# invite, join or decline, which a host passes after asking the user,
# lets it go: the message goes in the clear (Post's `unsealed`), and such a
# leg is taken as plaintext (calls OpenFingerprints asks AllowsClear), its
# row's encryption `clear`. Each time a <Warning> code `unencrypted` says
# what, and <State>'s `unencrypted` stays set for the call (MarkUnencrypted),
# for the host to show during the call. libtacky never does this on its
# own. The permission is the call's (AllowClear), gone when we leave it.
# A leg refused for want of it (the participant's fingerprint unsealed)
# says so with a <Warning> code `unsealed` naming the nick: the host may
# ask the user then, and `join -jid $room -allow_clear 1 -in_call 1` on the
# call we are in gives the permission and dials every such leg again
# (AllowClearNow); with -in_call 1 a yes that comes once we are out of the
# call (it raced the call's end) is refused {TACKY GROUPCALL NOT_IN_CALL}
# and joins nothing (since 1.3.0, FR13 A6).
#
# Video needs one camera feeding every leg: the backend's sharedCapture
# capability (webrtc, the host and remote backends, and datachannel since
# 1.2.0). Without it the camera reaches one leg, the others only receive,
# and a <Warning> says so.
# The whole call's self-view is a media preview (`preview` capability:
# tacky::media openPreview), held from joining to leaving; without it each
# leg's calls <VideoPreview> is the self-view. Where the backend is this
# process's own, our camera off ends it too (the camera closes with its last
# holder), and on opens it again.
#
# Per-room state ([dict] Rooms($room), only while we are in or joining):
#   state    : preparing|announced
#   video    : 1 if we offer video
#   mode     : mesh
#   payloads : media -> list of {id name clockrate ?channels?} we announced
#   peers    : nick -> {jid sid video}, the participants we have a leg with
#              or expect one from (sid "" until it exists, or once it ended)
#   timer    : the pending after id, "" when none: the wait for our own
#              <preparing/> echo, then the wait on peers still preparing
#   echoed   : 1 once the room echoed our <preparing/>
#   preview  : the media preview held for the self-view, "" when none
#   viewed   : 1 once there was one: our camera on opens it again
#   view     : its channel, {name $n} or {id $i}, {} until it is up
#   expect   : nick -> the after id of the fallback dial (Tie-breaks)
#   device   : the OMEMO device our <muji/> announces, "" for none (Sealed
#              legs)
#
# Muji($room): every tracked room's view of the call, nick -> {preparing
# 0|1 contents {media -> payload list} device D djid J}, whether we are in
# it or not; device the OMEMO device the occupant's <muji/> announced and
# djid the real full JID the room gave with it ("" for none).
#
# Calls($room): a hosted call we are entering or in: {chat id ours met
# admitted}, `id` the XEP-0482 invite id our accept/left/retract refer to,
# `ours` 1 if we started it, `met` 1 once anyone else was in it (leaving
# then says <left>, not <retract>), `admitted` the bare JIDs made members.
#
# Held($room): sid -> {from timer}, the held initiates. Superseded: sids of
# our own legs given up for a crossing initiate, whose ending is no news.
# Live/Asking/Gen/Doubt: whether a hosted call is still going (see there).

tacky::type tacky_groupcall {
    option -client -readonly yes

    typevariable NS         urn:xmpp:jingle:muji:0
    typevariable NS_JINGLE  urn:xmpp:jingle:1
    typevariable NS_RTP     urn:xmpp:jingle:apps:rtp:1
    typevariable NS_INVITES urn:xmpp:call-invites:0
    typevariable NS_MUC_USER http://jabber.org/protocol/muc#user
    typevariable NS_OMEMO_DTLS http://gultsch.de/xmpp/drafts/omemo/dlts-srtp-verification

    typevariable PREPARE_TIMEOUT_MS 5000
    typevariable ECHO_TIMEOUT_MS 10000
    # How long Announce waits for our own OMEMO device to be listed, and
    # how often it looks (Unencrypted calls).
    typevariable OWN_DEVICE_WAIT_MS 15000
    typevariable OWN_DEVICE_POLL_MS 250
    # How long a call message to a group chat we are entering waits for the
    # room's self-presence (SendToChat), and how often it looks.
    typevariable JOIN_WAIT_MS 10000
    typevariable JOIN_POLL_MS 250
    typevariable HOLD_MS 5000
    typevariable MAX_HELD 16
    # Of those, the most held for senders not in the room at all (Hold).
    typevariable MAX_HELD_UNSEEN 4
    typevariable EXPECT_MS 4000
    # How long a room's disco#info is waited for (AskRoom), and how often
    # in a row one that went unanswered is asked again (OnRoomInfo).
    typevariable ASK_TIMEOUT_MS 5000
    typevariable ASK_RETRIES 2
    # When a room that still answered after someone left is asked once more
    # (AskAgain).
    typevariable RECHECK_MS 3000
    # How often in a row a leg that ended is dialled again (MaybeRedial).
    typevariable MAX_REDIALS 3
    # A sealed invite or answer whose keys are being fetched is tried again
    # this often, at most this many times (Deliver).
    typevariable SEAL_RETRY_MS 500
    typevariable SEAL_TRIES 20
    # As many again, at most, while a room has not said whether it is
    # encrypted (MODE_TRIES * SEAL_RETRY_MS: two minutes).
    typevariable MODE_TRIES 240
    # The speaking indicator's pace (<AudioLevels>): every leg's audio
    # level asked this often while we are in a call, said only when it
    # changed (at two decimals).
    typevariable LEVEL_MS 250
    # The mesh's size (Size, since 1.3.0-rc9): everyone sends to everyone,
    # so each of us uploads one stream per other participant. From
    # LARGE_AUDIO people (LARGE_VIDEO in a call we joined with video, us
    # counted) a <Warning> code call-large says so once per join; at
    # MAX_PARTICIPANTS the call is full: a join that would make one more
    # gives up (<Left> "the call is full"), and a newcomer's leg beyond
    # it is refused. A call that size belongs in a MUX voice channel or a
    # MatrixRTC call, on an SFU.
    typevariable LARGE_AUDIO 6
    typevariable LARGE_VIDEO 4
    typevariable MAX_PARTICIPANTS 8

    typevariable ROOM_CONFIG {
        muc#roomconfig_membersonly    1
        muc#roomconfig_whois          anyone
        muc#roomconfig_persistentroom 0
        muc#roomconfig_publicroom     0
        muc#roomconfig_allowinvites   1
    }

    variable client
    variable Rooms -array {}
    variable Muji -array {}
    variable Calls -array {}
    # chat -> the invite id of the start under way there: `start` has
    # returned and the call's room is not made yet (StartWanted).
    variable Starting -array {}
    variable Held -array {}
    variable Superseded -array {}
    variable Live -array {}
    variable Asking -array {}
    variable Gen -array {}
    # room -> 1: someone left the call and its room has not answered since.
    variable Doubt -array {}
    variable NotHosted -array {}
    # room -> the chat it came up for: a liveness question that came up
    # while the chat synced (message Quiet) -- a walk over a call's invite
    # and its patches asked it at each one -- asked once the sync settles
    # (OnSettled).
    variable HeldAsk -array {}
    variable NoVideoWarned -array {}
    # room -> 1: the call-large <Warning> said for this join (Size).
    variable LargeWarned -array {}
    # room -> 1: the user let this call go unencrypted where it cannot be
    # sealed (-allow_clear 1 on start, invite or join; Unencrypted calls);
    # Unencrypted(room) -> 1 once something of it did.
    variable AllowClear -array {}
    variable Unencrypted -array {}
    # sid -> 1: a leg calls refused because its participant sent its
    # fingerprint unsealed and the user had not allowed it (AllowsClear);
    # ClearAsk(room) -> {nick 1 ..}: such legs, dialled again when the user
    # allows it mid-call (join -allow_clear 1).
    variable RefusedClear -array {}
    variable ClearAsk -array {}
    # <State> (see there): what the snapshot needs beyond the call's own
    # state, the flush due per room and the last state sent.
    variable StateX -array {}
    variable LegX -array {}
    variable LegEnd -array {}
    # sid -> 1: a leg OnLegEnded found failed on its seal, for its <PeerLeft>.
    variable SealFail -array {}
    variable SidRoom -array {}
    # sid -> 1: a leg muted (or unmuted) before its session was on the
    # wire, its participant to be told at <Active> (MuteLeg).
    variable Untold -array {}
    # sid -> 1: a leg our screen share could not be said on yet (no video
    # until its renegotiation, ShareLeg); room -> 1 while OnLegScreen
    # ends a share the portal ended.
    variable ShareDue -array {}
    variable ShareStopping -array {}
    variable Dirty -array {}
    variable Sent -array {}
    # <AudioLevels>: room -> the poll's after id, and the last levels said.
    variable LevelTimer -array {}
    variable LevelSent -array {}

    constructor args {
        $self configurelist $args
        set client $options(-client)
        # The legs are ours (calls.tcl). A component may have no calls.
        if {[$client has calls]} { $client calls LegOwner $self }
        $client bus subscribe $self calls:<Ended>  [mymethod OnLegEnded ended]
        $client bus subscribe $self calls:<Failed> [mymethod OnLegEnded failed]
        $client bus subscribe $self calls:<Active> [mymethod OnLegActive]
        $client bus subscribe $self calls:<Renegotiated> [mymethod OnLegRenegotiated]
        $client bus subscribe $self calls:<ScreenShare> [mymethod OnLegScreen]
        foreach bus {muc mucHidden} {
            $client bus subscribe $self $bus:<Unavailable> [mymethod OnOccupantGone]
            $client bus subscribe $self $bus:<Left>        [mymethod OnRoomLeft]
            # A destroyed room is left too, told as <Destroyed> alone.
            $client bus subscribe $self $bus:<Destroyed>   [mymethod OnRoomLeft]
            $client bus subscribe $self $bus:<NickChanged> [mymethod OnNickChanged]
            $client bus subscribe $self $bus:presence      [mymethod OnPresence]
        }
        $client bus subscribe $self muc:<Presence>    [mymethod OnChatPresence]
        $client bus subscribe $self <Disconnect>      [mymethod OnDisconnect]
        $client bus subscribe $self <Ready>           [mymethod OnDisconnect]
        $client bus subscribe $self <Closing>         [mymethod OnClosing]
        $client bus subscribe $self message:<Settled> [mymethod OnSettled]
        # After the subscriptions above, so each event is seen once this
        # module has acted on it.
        foreach ev {<Changed> <Started> <Joined> <PeerJoined> <PeerLeft>
                    <Warning> <VideoPreview> <Left>} {
            $client bus subscribe $self groupcall:$ev [mymethod StateOn $ev]
        }
        foreach ev {<Active> <Warning> <VideoTrack> <VideoEnded> <Ended> <Failed>
                    <Encryption> <Security> <PeerState>} {
            $client bus subscribe $self calls:$ev [mymethod StateOnLeg $ev]
        }
        foreach bus {muc mucHidden} {
            $client bus subscribe $self $bus:<NickChanged> [mymethod StateOnRoom]
        }
        $client bus subscribe $self <Disconnect> [mymethod StateOnStream]
        $client bus subscribe $self <Ready>      [mymethod StateOnStream]
        $client caps addFeature $NS
        $client caps addFeature $NS_INVITES
    }

    destructor {
        catch {$client calls LegOwner ""}
        catch {$client bus unsubscribe $self}
        foreach room [array names Dirty] { catch {tacky::clock after cancel $Dirty($room)} }
        foreach room [array names LevelTimer] { catch {tacky::clock after cancel $LevelTimer($room)} }
        foreach room [array names Rooms] {
            catch {tacky::clock after cancel [dict get $Rooms($room) timer]}
            catch {dict for {n t} [dict get $Rooms($room) expect] { tacky::clock after cancel $t }}
        }
        foreach room [array names Held] {
            dict for {sid h} $Held($room) { catch {tacky::clock after cancel [dict get $h timer]} }
        }
        # Every timer of ours, the idle answers an offline question gets
        # (AskRoom, start, join) among them, would fire into an instance
        # that is gone: a background error at every client teardown.
        cancel_instance_timers $selfns
    }

    # =========================================================================
    # Public API
    # =========================================================================

    tackymethod start {args} {
        array set opts {-chat "" -video 0 -allow_clear 0}
        array set opts $args
        set allow [expr {[string is true -strict $opts(-allow_clear)] ? 1 : 0}]
        if {$opts(-chat) eq ""} { error "start: -chat required" }
        # A chat whose calls go another way (Way).
        if {[set way [$self Way $opts(-chat)]] ne ""} {
            return [{*}$way Start -chat $opts(-chat) -video $opts(-video)]
        }
        if {[set why [$client calls Blocked]] ne ""} { error "start: $why" }
        calls_require_media start
        set chat [ChatBare $opts(-chat)]
        # A secret or a carried chat takes no invite of ours.
        $client message RefuseSecret $opts(-chat) "a group call"
        # The invite would go in the clear beside an OMEMO chat, or to no
        # device that can read it: refused before a room is made, unless
        # the user allowed it (Unencrypted calls).
        if {!$allow} {
            $self Seal [$self SealKey $chat]
            $self RefuseClearLeg $chat
        }
        set video [expr {$opts(-video) ? 1 : 0}]
        set spec [dict create chat $chat video $video \
            id [RandomHex 16] nick [RandomHex 4] allow_clear $allow]
        # Offline, the room would wait on a stream that may be a while
        # coming: the request itself fails (its reply the error), as a
        # host's token expects; <StartFailed> is for what fails after the
        # reply (upstream tacky c301fa2).
        if {![$client iq IsLive]} { error "not connected" }
        # A start of this chat still under way gives way to this one.
        set Starting($chat) [dict get $spec id]
        # One call per chat at a time: if the room of the chat's newest call
        # is still there, someone is in it, and starting means joining it.
        # Only a hosted call's room counts, on a service the chat could have
        # put it on (MayAsk, HostedShape): anyone in the chat may post an
        # invite naming any room, and following it would send our
        # microphone where they chose.
        foreach stored [list $chat?join $chat] {
            set newest [$client message messagestore newestInvite $stored call]
            if {$newest eq ""} continue
            lassign $newest ts room
            if {![$self MayAsk $stored $room] || [info exists NotHosted($room)]} break
            $self AskRoom $room [mymethod StartAsked $spec $stored $ts]
            return
        }
        $self Create $spec
        return
    }

    tackymethod join {args} {
        set args [$client message RowArgs $args 0 -message_id]
        array set opts {-jid "" -video 0 -chat "" -id "" -timestamp "" -allow_downgrade 0 -allow_clear 0 -in_call 0}
        array set opts $args
        set allow [expr {[string is true -strict $opts(-allow_clear)] ? 1 : 0}]
        set inCall [expr {[string is true -strict $opts(-in_call)] ? 1 : 0}]
        if {[set why [$client calls Blocked]] ne ""} { error "join: $why" }
        # A voice channel joined below its pinned frame encryption, as the
        # user chose: for a way that pins one.
        set down [expr {[string is true -strict $opts(-allow_downgrade)] ? [list -allow_downgrade 1] : {}}]
        # A call invite stored as a message: its call, and the chat to tell.
        if {$opts(-timestamp) ne ""} {
            set at [$client message messagestore inviteAt $opts(-chat) $opts(-timestamp)]
            if {$at eq "" || [dict getdef [dict get $at invite] kind ""] ne "call"} {
                error "join: no call invite at $opts(-timestamp) in $opts(-chat)"
            }
            if {[dict getdef [dict get $at invite] sid ""] ne ""} {
                error "join: the invite at $opts(-timestamp) is to a one-to-one call (calls accept -sid [dict get $at invite sid])"
            }
            set opts(-jid) [dict get $at invite room]
            set opts(-id) [dict getdef [dict get $at invite] id ""]
            # Dino's <invite id/> where it gave one, else the message's, as
            # in `decline`: our accept and left name it.
            if {$opts(-id) eq ""} { set opts(-id) [$client message CallInviteRef $opts(-chat) $opts(-timestamp)] }
            # An invite to a voice channel (its <voice/>): its way asks the
            # channel's disco#info before anything is sent.
            if {[dict getdef [dict get $at invite] voice 0] && [set way [$self Way $opts(-jid) voice]] ne ""} {
                return [{*}$way JoinVerb -jid $opts(-jid) -video $opts(-video) {*}$down]
            }
        }
        set target [if {$opts(-jid) ne ""} {string cat $opts(-jid)} else {string cat $opts(-chat)}]
        if {[set way [$self Way $target]] ne ""} {
            return [{*}$way JoinVerb -jid $opts(-jid) -video $opts(-video) -chat $opts(-chat) {*}$down]
        }
        if {$opts(-jid) eq ""} { error "join: -jid required" }
        if {![jid valid $opts(-jid)]} { error "join: \"$opts(-jid)\" is not a JID" }
        calls_require_media join
        # A call from a contact whose legs could not be encrypted: asked
        # first (Unencrypted calls), unless we are in it already.
        if {!$allow && $opts(-chat) ne ""
                && ![info exists Rooms([jid norm [jid bare $opts(-jid)]])]
                && ![info exists Calls([jid norm [jid bare $opts(-jid)]])]} {
            $self RefuseClearLeg [ChatBare $opts(-chat)]
        }
        set room [jid norm [jid bare $opts(-jid)]]
        set video [expr {$opts(-video) ? 1 : 0}]
        if {[info exists Rooms($room)] || [info exists Calls($room)]} {
            # Already in it: -allow_clear 1 is the user's yes to a <Warning>
            # code unsealed, given mid-call (Unencrypted calls).
            if {$allow} { $self AllowClearNow $room }
            return
        }
        # -in_call 1: the user's yes is for the call we are in (a <Warning>
        # code unsealed answered mid-call). One that raced the call's end
        # would otherwise join the room afresh, unencrypted legs allowed
        # (FR13 A6): refused, nothing joined.
        if {$inCall} {
            return -code error -errorcode {TACKY GROUPCALL NOT_IN_CALL} \
                "join: not in the call of $room (any more)"
        }
        if {$allow} { set AllowClear($room) 1 } else { unset -nocomplain AllowClear($room) }
        if {[$client muc is_joined -jid $room] && ![$client muc IsHidden $room]} {
            $client message SettleCall $room joined
            $self BeginJoin $room $video
            return
        }
        # A hosted call's room is never one of our group chats: anyone who
        # can post an invite may name one, and entering it hidden would
        # drop its messages and leave it with the call.
        if {[$client muc IsKnown $room] || [$client muc Subscribed $room]
                || ([catch {$client bookmarks Row $room} bm] == 0 && $bm ne "")} {
            error "join: $room is one of your group chats, not a call's room"
        }
        # A call a chat invited us to only on a service that chat could
        # have put it on, as `start` and Liveness judge (MayAsk): anyone in
        # the chat may post an invite naming any room, and joining sends our
        # presence, real JID and microphone where they chose. A room the host names with no
        # -chat is the host's own choice, as `muc join` is.
        if {$opts(-chat) ne "" && ![$self MayAsk $opts(-chat) $room]} {
            error "join: $room is not on a service this chat's calls use"
        }
        # A hosted call: its room, under a nick no other device of ours has.
        set chat [if {$opts(-chat) ne ""} {ChatBare $opts(-chat)}]
        if {![$client iq IsLive]} {
            tacky::clock after idle [mymethod EmitLeftOffline $room $chat]
            return
        }
        set Calls($room) [dict create chat $chat id $opts(-id) ours 0 \
            met 0 admitted {} video $video \
            clear [$self InviteClear $opts(-chat) $opts(-id) $opts(-timestamp)]]
        # Joining from here on, though nothing is emitted until we are in.
        $self Touch $room
        $client muc JoinHidden -jid $room -nick [RandomHex 4] \
            -history {maxstanzas 0} -command [mymethod OnHostedJoined $room $video]
        return
    }

    method EmitLeftOffline {room chat} {
        $client emit groupcall <Left> -jid $room -reason "not connected" \
            {*}[expr {$chat eq "" ? {} : [list -chat $chat]}]
    }

    # Turn down a stored call invite: the chat hears <reject>, the row says
    # declined. Nothing for a row that is no pending call invite.
    tackymethod decline {args} {
        set args [$client message RowArgs $args]
        array set opts {-chat "" -timestamp "" -allow_clear 0}
        array set opts $args
        set at [$client message messagestore inviteAt $opts(-chat) $opts(-timestamp)]
        if {$at eq "" || [dict getdef [dict get $at invite] kind ""] ne "call"
                || [dict get $at state] ne ""} return
        # A way with a decline of its own answers 1.
        set way [$self Way [dict getdef [dict get $at invite] room ""]]
        if {$way ne "" && [{*}$way Decline -chat $opts(-chat) -timestamp $opts(-timestamp)]} return
        $client message messagestore setInviteState $opts(-chat) $opts(-timestamp) declined
        $client message EmitMessagePatch $opts(-chat) $opts(-timestamp)
        # Dino's <invite id/> where it gave one; else the message's id as
        # XEP-0482 0.1.0 §3.1 has it (message CallInviteRef).
        set id [dict getdef [dict get $at invite] id ""]
        if {$id eq ""} { set id [$client message CallInviteRef $opts(-chat) $opts(-timestamp)] }
        if {$id ne ""} {
            $self SendToChat [ChatBare $opts(-chat)] [j reject -ns $NS_INVITES -id $id] \
                "" [dict get $at invite room] [dict getdef [dict get $at invite] clear 0] \
                [expr {[string is true -strict $opts(-allow_clear)] ? 1 : 0}]
        }
        return
    }

    tackymethod in_call {args} {
        array set opts {-jid ""}
        array set opts $args
        if {![jid valid $opts(-jid)]} { return 0 }
        if {[set way [$self Way $opts(-jid)]] ne ""} { return [{*}$way InCall -jid $opts(-jid)] }
        info exists Rooms([jid norm [jid bare $opts(-jid)]])
    }

    tackymethod leave {args} {
        array set opts {-jid ""}
        array set opts $args
        regsub {\?join$} $opts(-jid) {} opts(-jid)
        if {![jid valid $opts(-jid)]} return
        if {[set way [$self Way $opts(-jid)]] ne ""} { return [{*}$way LeaveVerb -jid $opts(-jid)] }
        set room [jid norm [jid bare $opts(-jid)]]
        # A chat whose call is being started: the start goes no further.
        $self DropStart $room left
        if {![info exists Rooms($room)]} {
            # Still entering a hosted call's room: stop there.
            unset -nocomplain AllowClear($room)
            if {[info exists Calls($room)]} {
                $client emit groupcall <Left> -jid $room -reason "left" \
                    {*}[$self ChatArgs $room]
                unset Calls($room)
                if {[$client muc IsKnown $room]} { $client muc leave -jid $room }
            }
            return
        }
        # XEP-0272 §4: the muji-less presence goes first, so nobody joining
        # right now initiates to a session that is being torn down.
        $client muc SetPresenceExtension $room $NS {}
        $self Farewell $room
        $self Leave $room "left"
        return
    }

    tackymethod set_video {args} {
        array set opts {-jid "" -on 1}
        array set opts $args
        if {![jid valid $opts(-jid)]} return
        if {[set way [$self Way $opts(-jid)]] ne ""} {
            return [{*}$way SetVideo -jid $opts(-jid) -on $opts(-on)]
        }
        set room [jid norm [jid bare $opts(-jid)]]
        if {![info exists Rooms($room)]} {
            # Its room is still being entered (`join`): the call begins so.
            if {![info exists Calls($room)]} return
            if {$opts(-on)} { dict set Calls($room) video 1 }
            dict set StateX($room) camera [expr {$opts(-on) ? 1 : 0}]
            $self Touch $room
            return
        }
        # A camera turned on in a call joined without one (since
        # 1.3.0-rc9): each leg gets a video content (calls set_video on an
        # audio leg renegotiates where the backend can), our <muji/> names
        # video from now on and later legs carry it.
        if {$opts(-on) && ![dict get $Rooms($room) video]} {
            dict set Rooms($room) video 1
            if {[dict get $Rooms($room) state] eq "announced"} { $self ReannounceIfChanged $room }
        }
        # Said before the legs: a share this ends on one leg ends on the
        # others (OnLegScreen), their camera as asked here.
        dict set StateX($room) camera [expr {$opts(-on) ? 1 : 0}]
        # While a leg shares our screen beside the camera (calls.tcl, "Two
        # videos") the camera is turned alone: a leg that has the screen in
        # the camera's place keeps it, and gets the camera as asked here once
        # the share ends (ShareLeg).
        set sharing [$self BesideLegs $room]
        # Otherwise our video off ends a share the backend captures, for the
        # call and not only on the legs that carry it by now (issue #139): with
        # nobody else in the call yet, or a leg still coming up, none said
        # <ScreenShare> 0, and whoever came next was sent the screen.
        if {!$opts(-on) && !$sharing && [$self SharesNatively]} {
            $self set_screen_share -jid $room -enabled 0
        }
        dict for {nick peer} [dict get $Rooms($room) peers] {
            if {[dict get $peer sid] eq ""} continue
            if {$sharing && [$client calls ShareWay [dict get $peer sid]] eq "instead"} continue
            if {[catch {$client calls set_video -sid [dict get $peer sid] -on $opts(-on)} err]} {
                jlog debug "groupcall: camera of leg [dict get $peer sid] in $room not set: $err"
            }
        }
        $self ViewFollows $room
        $self Touch $room
        return
    }

    # Our microphone off or on in the call (since 1.3.0). A Muji call's
    # legs each tell their participant with XEP-0167's <mute/> or
    # <unmute/> (calls set_mute -media audio), the backend's capture going
    # silent with it; a leg that comes up later is muted as it goes active
    # (OnLegActive). A MatrixRTC call's is livekit.tcl SetMute (the SFU
    # told). <State>'s `muted` says it, for a host that owns its
    # microphone's track to follow.
    tackymethod set_mute {args} {
        array set opts {-jid "" -enabled 1}
        array set opts $args
        if {![jid valid $opts(-jid)]} { error "set_mute: -jid required" }
        if {[set way [$self Way $opts(-jid)]] ne ""} {
            return [{*}$way SetMute -jid $opts(-jid) -enabled $opts(-enabled)]
        }
        set room [jid norm [jid bare $opts(-jid)]]
        if {![info exists Rooms($room)] && ![info exists Calls($room)]} return
        set on [expr {$opts(-enabled) ? 1 : 0}]
        dict set StateX($room) muted $on
        # Its room is still being entered (`join`): the call begins so
        # (LegState).
        if {![info exists Rooms($room)]} {
            $self Touch $room
            return
        }
        dict for {nick peer} [dict get $Rooms($room) peers] {
            $self MuteLeg $room [dict get $peer sid]
        }
        $self Touch $room
        return
    }

    # A new leg as the call stands: muted already, its microphone starts
    # silent, and with the camera turned off its camera starts off (the
    # audit of 2026-12-07, H2: it went out live), its participant told
    # where its session is on the wire (else at <Active>). From
    # <PeerJoined>, and for a leg the peer opened from LegOpened, its call
    # made only after <PeerJoined>.
    method LegState {room sid} {
        if {![info exists StateX($room)]} return
        if {[dict getdef $StateX($room) muted 0]} { $self MuteLeg $room $sid }
        if {![dict getdef $StateX($room) camera 1]} { $self MuteLeg $room $sid video }
    }

    # calls.tcl OpenGroupLeg: the call of a leg the peer opened is made.
    method LegOpened {args} {
        array set opts {-room "" -sid ""}
        array set opts $args
        if {![jid valid $opts(-room)]} return
        $self LegState [jid norm [jid bare $opts(-room)]] $opts(-sid)
    }

    # A leg's audio as the call's mute has it (calls MuteLeg). A leg whose
    # session is not on the wire yet starts silent, and its participant
    # is told once the leg is active (Untold, OnLegActive).
    # With $media video, the leg's camera as set_video left it.
    method MuteLeg {room sid {media audio}} {
        if {$sid eq ""} return
        if {$media eq "video"} {
            set on [expr {[info exists StateX($room)] ? ![dict getdef $StateX($room) camera 1] : 0}]
        } else {
            set on [expr {[info exists StateX($room)] ? [dict getdef $StateX($room) muted 0] : 0}]
        }
        if {[catch {$client calls MuteLeg $sid $media $on} told]} {
            jlog debug "groupcall: $media mute of leg $sid in $room not set: $told"
            return
        }
        set left [lsearch -all -inline -not -exact [expr {[info exists Untold($sid)] ? $Untold($sid) : {}}] $media]
        if {!$told} { lappend left $media }
        if {[llength $left]} { set Untold($sid) $left } else { unset -nocomplain Untold($sid) }
    }

    # Share our screen in the call, or stop (since 1.3.0): a MatrixRTC
    # call's (livekit.tcl SetScreenShare). A Muji call's legs share it
    # one by one, as set_video turns the camera (since 1.3.0-rc9, ShareLeg):
    # on a backend in this process that captures the screen (webrtc's one
    # shared portal screen feeds every leg) each leg's video sends the
    # screen (calls set_video -source screen, a video content added to an
    # audio leg), and on every backend each leg's video is marked a screen
    # (calls set_screen_share, XEP-0507), the host switching the pixels
    # where it owns them; a leg that comes up later, or whose video comes
    # only with its renegotiation, is shared then (OnLegActive,
    # OnLegRenegotiated). Stopping gives each leg back the camera as
    # set_video left it. The share is <State>'s `screen` and a
    # <ScreenShare> with -self 1; a participant's shared screen is a
    # <ScreenShare> with their nick and leg (OnLegScreen). A screen that
    # ends by itself (the portal's share stopped) ends the call's share.
    # -audio 1 (since 1.3.0-rc1): the screen's sound too, where the page
    # captures the screen (the remote backend) and the picked capture has
    # one; a native backend shares the picture only.
    tackymethod set_screen_share {args} {
        array set opts {-jid "" -enabled 1 -parent_window "" -audio 0}
        array set opts $args
        if {![jid valid $opts(-jid)]} { error "set_screen_share: -jid required" }
        if {![string is boolean -strict $opts(-audio)]} { error "set_screen_share: -audio is 0 or 1" }
        if {[set way [$self Way $opts(-jid)]] ne ""} {
            return [{*}$way SetScreenShare -jid $opts(-jid) -enabled $opts(-enabled) \
                -parent_window $opts(-parent_window) -audio [expr {$opts(-audio) ? 1 : 0}]]
        }
        set room [jid norm [jid bare $opts(-jid)]]
        if {![info exists Rooms($room)]} { error "set_screen_share: not in a call in $room" }
        set on [expr {[string is true -strict $opts(-enabled)] ? 1 : 0}]
        if {![info exists StateX($room)]} { set StateX($room) {} }
        if {$on == [dict getdef $StateX($room) screen 0]} return
        dict set StateX($room) screen $on
        dict set StateX($room) screen_parent $opts(-parent_window)
        dict for {nick peer} [dict get $Rooms($room) peers] {
            $self ShareLeg $room [dict get $peer sid]
        }
        $self EmitOwnScreen $room $on
        $self Touch $room
        return
    }

    # Our own share's <ScreenShare>, as MatrixRTC says ours.
    method EmitOwnScreen {room on} {
        set me ""
        catch {set me [$client muc my_nick -jid $room]}
        $client emit groupcall <ScreenShare> -jid $room -enabled $on -self 1 \
            -nick $me -peer [jid bare [$client cget -jid]] -sid ""
    }

    # A leg's video as the call's share has it (set_screen_share). The
    # category is said only on a leg with video (calls set_screen_share
    # refuses one without): a leg whose video is still being added, or
    # whose session is not up, is marked ShareDue and shared once it is
    # (OnLegActive, OnLegRenegotiated).
    method ShareLeg {room sid} {
        if {$sid eq "" || ![info exists StateX($room)]} return
        set on [dict getdef $StateX($room) screen 0]
        # A participant who takes two videos gets the screen beside the
        # camera (calls.tcl, "Two videos"); one who has not said yet, once
        # they have (LegShareWay).
        if {!$on && [$client calls SharesBeside $sid]} {
            $client calls set_screen_share -sid $sid -enabled 0
            unset -nocomplain ShareDue($sid)
            return
        }
        set way ""
        if {$on} { set way [$client calls ShareWay $sid] }
        switch -- $way {
            wait {
                set ShareDue($sid) 1
                return
            }
            beside {
                if {[catch {$client calls set_screen_share -sid $sid -enabled 1 \
                        -parent_window [dict getdef $StateX($room) screen_parent ""]} err]} {
                    jlog debug "groupcall: share of leg $sid in $room not started yet: $err"
                    set ShareDue($sid) 1
                    return
                }
                unset -nocomplain ShareDue($sid)
                return
            }
        }
        if {[$self SharesNatively]} {
            if {$on} {
                set err ""
                catch {$client calls set_video -sid $sid -on 1 -source screen \
                    -parent_window [dict getdef $StateX($room) screen_parent ""]} err
            } else {
                set cam [dict getdef $StateX($room) camera \
                    [expr {[info exists Rooms($room)] ? [dict get $Rooms($room) video] : 0}]]
                catch {$client calls set_video -sid $sid -on $cam -source camera}
            }
        }
        if {[catch {$client calls set_screen_share -sid $sid -enabled $on} err]} {
            jlog debug "groupcall: share of leg $sid in $room not said yet: $err"
            if {$on} { set ShareDue($sid) 1 } else { unset -nocomplain ShareDue($sid) }
            return
        }
        unset -nocomplain ShareDue($sid)
    }

    # How many legs of the call have our screen beside the camera.
    method BesideLegs {room} {
        set n 0
        dict for {nick peer} [dict get $Rooms($room) peers] {
            if {[$client calls SharesBeside [dict get $peer sid]]} { incr n }
        }
        return $n
    }

    # calls LegTold: the leg's participant said whether it takes two videos,
    # or ($refused) turned our screen beside the camera away.
    method LegShareWay {sid {refused 0}} {
        if {![info exists SidRoom($sid)] || (!$refused && ![info exists ShareDue($sid)])} return
        set room $SidRoom($sid)
        if {[info exists StateX($room)] && [dict getdef $StateX($room) screen 0]} { $self ShareLeg $room $sid }
    }

    # Whether a share's pixels are the backend's, sent in place of the camera.
    method SharesNatively {} {
        expr {![catch {$client calls NativeBackend} n] && $n
            && ![catch {::tacky::media capability screenCapture} cap] && $cap}
    }

    # A leg's renegotiation over: a share waiting on its video said now.
    method OnLegRenegotiated {args} {
        set sid [dict getdef $args -sid ""]
        if {![info exists ShareDue($sid)] || ![info exists SidRoom($sid)]} return
        if {![dict getdef $args -video_local 0]} return
        $self ShareLeg $SidRoom($sid) $sid
    }

    # A leg's <ScreenShare>: a participant's shared screen said for the
    # call, with their nick; our own screen gone by itself (the portal's
    # share stopped, calls OnScreenEnded) ends the call's share, every
    # other leg back to the camera.
    method OnLegScreen {args} {
        set sid [dict getdef $args -sid ""]
        if {![info exists SidRoom($sid)]} return
        set room $SidRoom($sid)
        if {![info exists Rooms($room)]} return
        set ours [expr {[jid norm [dict get $args -jid]] eq [jid norm [jid bare [$client cget -jid]]]}]
        if {!$ours} {
            set nick ""
            dict for {n peer} [dict get $Rooms($room) peers] {
                if {[dict get $peer sid] eq $sid} { set nick $n; break }
            }
            # Beside their camera: a stream of its own.
            if {[dict exists $args -mid] && [info exists LegX($sid)]} {
                dict set LegX($sid) screen ""
                if {[dict get $args -enabled]} {
                    dict set LegX($sid) screen \
                        [dict getdef $args -name [dict getdef $args -id [dict get $args -mid]]]
                }
                $self Touch $room
            }
            $client emit groupcall <ScreenShare> -jid $room -enabled [dict get $args -enabled] \
                -self 0 -nick $nick -peer [jid bare [dict get $args -jid]] -sid $sid
            return
        }
        if {[dict get $args -enabled] || ![dict getdef $StateX($room) screen 0]} return
        # Our set_screen_share turning legs off says it itself.
        if {[info exists ShareStopping($room)]} return
        set ShareStopping($room) 1
        dict set StateX($room) screen 0
        dict for {nick peer} [dict get $Rooms($room) peers] {
            if {[dict get $peer sid] ne $sid} { $self ShareLeg $room [dict get $peer sid] }
        }
        unset ShareStopping($room)
        $self EmitOwnScreen $room 0
        $self Touch $room
    }

    # calls CameraLost: a leg's camera did not open and its video is off.
    # The call's camera is off once no leg sends (one camera feeds them all,
    # so each leg says so in turn): <State>'s `camera`, and a later leg's.
    method LegCameraLost {sid} {
        if {![info exists SidRoom($sid)]} return
        set room $SidRoom($sid)
        if {![info exists Rooms($room)] || ![info exists StateX($room)]} return
        dict for {nick peer} [dict get $Rooms($room) peers] {
            if {[$client calls VideoOn [dict get $peer sid]]} return
        }
        dict set StateX($room) camera 0
        $self ViewFollows $room
        $self Touch $room
    }

    # Watch a member's shared screen, or stop (since 1.3.0-beta6; a
    # MatrixRTC call's since 1.3.0-rc11): a MUX voice channel's call and a
    # MatrixRTC call show a screen only to whoever asks (muxvoice.tcl,
    # matrixrtc.tcl, livekit.tcl WatchStream); <StreamWatch> tells it,
    # naming the sharer by nick and occupant id.
    # The member is -occupant_id (exact, as the <State> rows carry it), or
    # -nick (the first member with it). A Muji call shows every screen.
    tackymethod watch_stream {args} {
        array set opts {-jid "" -nick "" -occupant_id "" -enabled 1}
        array set opts $args
        if {![jid valid $opts(-jid)]} { error "watch_stream: -jid required" }
        if {$opts(-nick) eq "" && $opts(-occupant_id) eq ""} { error "watch_stream: -occupant_id or -nick required" }
        set way [$self Way $opts(-jid)]
        if {$way eq ""} {
            error "watch_stream: a MatrixRTC or MUX voice call only; a Muji call shows every shared screen"
        }
        return [{*}$way WatchStream -jid $opts(-jid) -nick $opts(-nick) \
            -occupant_id $opts(-occupant_id) -enabled $opts(-enabled)]
    }

    # Hear nobody in the call, or hear them again (since 1.3.0-rc11): a
    # MatrixRTC call's (matrixrtc.tcl Deafen) or a MUX voice channel's
    # (muxvoice set_deafen, which also says it in the channel's <state/>);
    # every member's audio unsubscribed at every SFU of the call, and
    # deafened is muted too, the undeafen putting the microphone back as
    # it was. A Muji call has none.
    tackymethod set_deafen {args} {
        array set opts {-jid "" -enabled 1}
        array set opts $args
        if {![jid valid $opts(-jid)]} { error "set_deafen: -jid required" }
        set on [expr {[string is true -strict $opts(-enabled)] ? 1 : 0}]
        set way [$self Way $opts(-jid)]
        if {$way eq ""} { error "set_deafen: a MatrixRTC or MUX voice call only" }
        {*}$way Deafen -jid $opts(-jid) -enabled $on
    }

    # One member's sound off for us alone, or on again (since 1.3.0-rc11,
    # "mute for me"): a MatrixRTC call's (matrixrtc.tcl Listen) or a MUX
    # voice channel's (muxvoice set_listen); their audio unsubscribed at
    # the SFU they publish on, nobody told. -occupant_id as the member's
    # <State> row carries it. A Muji call has none.
    tackymethod set_listen {args} {
        array set opts {-jid "" -occupant_id "" -enabled 1}
        array set opts $args
        if {![jid valid $opts(-jid)]} { error "set_listen: -jid required" }
        if {$opts(-occupant_id) eq ""} { error "set_listen: -occupant_id required" }
        set on [expr {[string is true -strict $opts(-enabled)] ? 1 : 0}]
        set way [$self Way $opts(-jid)]
        if {$way eq ""} { error "set_listen: a MatrixRTC or MUX voice call only" }
        {*}$way Listen -jid $opts(-jid) -occupant_id $opts(-occupant_id) -enabled $on
    }

    # The video module's hook after the preferred camera changes. The legs
    # switch through calls apply_preferred_camera; this reaches the
    # self-view, which may be all there is while we are alone in the call.
    tackymethod apply_preferred_camera {args} {
        array set opts {-id ""}
        array set opts $args
        if {[catch {::tacky::media capability videoDevice} has] || !$has} return
        foreach room [array names Rooms] {
            set name [dict get $Rooms($room) preview]
            if {$name eq ""} continue
            if {[catch {::tacky::media setVideoDevice $name -id $opts(-id)} err]} {
                $client emit groupcall <Warning> -jid $room -reason "camera: $err"
            }
        }
        return
    }

    tackymethod invite {args} {
        array set opts {-jid "" -to "" -allow_clear 0}
        array set opts $args
        if {$opts(-jid) eq "" || $opts(-to) eq ""} {
            error "invite: -jid and -to required"
        }
        set allow [expr {[string is true -strict $opts(-allow_clear)] ? 1 : 0}]
        if {![jid valid $opts(-jid)] || ![jid valid $opts(-to)]} {
            error "invite: -jid and -to must be JIDs"
        }
        if {[set way [$self Way $opts(-jid)]] ne ""} {
            return [{*}$way Invite -jid $opts(-jid) -to $opts(-to)]
        }
        set room [jid norm [jid bare $opts(-jid)]]
        set to [jid norm [jid bare $opts(-to)]]
        $client message RefuseSecret $to "a group call"
        if {!$allow} {
            $self Seal $to
            $self RefuseClearLeg $to
        } elseif {[info exists Rooms($room)] || [info exists Calls($room)]} {
            set AllowClear($room) 1
        }
        # A hosted call's room lets in only its members.
        if {[info exists Calls($room)]} { $self Admit $room [list $to] }
        set id ""
        if {[info exists Calls($room)]} { set id [dict get $Calls($room) id] }
        if {$id eq ""} { set id [RandomHex 16] }
        $self SendToChat $to [$self InviteNode $room $id] chat $room 0 \
            [expr {$allow ? 1 : ""}]
        return
    }

    tackymethod status {args} {
        array set opts {-jid ""}
        array set opts $args
        if {[set way [$self Way $opts(-jid)]] ne ""} { return [{*}$way Status -jid $opts(-jid)] }
        set room [if {[jid valid $opts(-jid)]} {jid norm [jid bare $opts(-jid)]}]
        set count [$self CallSize $room]
        set joined [expr {[info exists Rooms($room)]
                          && [dict get $Rooms($room) state] eq "announced"}]
        return [dict create active [expr {$count > 0}] joined $joined \
            count $count mode mesh]
    }

    tackymethod participants {args} {
        array set opts {-jid ""}
        array set opts $args
        if {![jid valid $opts(-jid)]} { return {} }
        if {[set way [$self Way $opts(-jid)]] ne ""} { return [{*}$way Participants -jid $opts(-jid)] }
        set room [jid norm [jid bare $opts(-jid)]]
        if {![info exists Muji($room)]} { return {} }
        set legs {}
        foreach row [$client calls list] {
            dict set legs [dict get $row sid] [dict get $row state]
        }
        set out {}
        dict for {nick info} $Muji($room) {
            set sid ""
            set state none
            if {[info exists Rooms($room)]
                    && [dict exists $Rooms($room) peers $nick]} {
                set sid [dict get $Rooms($room) peers $nick sid]
                if {$sid ne "" && [dict exists $legs $sid]} {
                    set state [dict get $legs $sid]
                } elseif {$sid ne ""} {
                    set state ended
                } else {
                    set state expected
                }
            }
            set contents [dict get $info contents]
            lappend out [dict create \
                nick $nick \
                jid [$client muc RealJid $room $nick] \
                sid $sid state $state \
                audio [dict exists $contents audio] \
                video [dict exists $contents video] \
                preparing [dict get $info preparing]]
        }
        return $out
    }

    tackymethod list {args} {
        set out {}
        foreach room [lsort [array names Rooms]] {
            if {[dict get $Rooms($room) state] ne "announced"} continue
            lappend out [dict create jid $room \
                chat [$self ChatOf $room] hosted [info exists Calls($room)] \
                count [$self CallSize $room] \
                video [dict get $Rooms($room) video] \
                mode [dict get $Rooms($room) mode] \
                preview [dict get $Rooms($room) view]]
        }
        foreach way [$self Ways] { lappend out {*}[{*}$way List] }
        return $out
    }

    # The <State> of every call with something to show, as it stands now:
    # what a host re-seeds from. -jid one room's; -chat only those of that
    # chat (bare or ?join).
    tackymethod get {args} {
        array set opts {-jid "" -chat ""}
        array set opts $args
        if {$opts(-jid) ne ""} {
            if {![jid valid $opts(-jid)]} { return {} }
            set rooms [list [jid norm [jid bare $opts(-jid)]]]
        } else {
            set rooms [lsort -unique [concat [array names Rooms] \
                [array names Calls] [array names Muji] [array names Sent]]]
        }
        set chat [if {$opts(-chat) ne ""} {ChatBare $opts(-chat)}]
        set out {}
        if {$opts(-jid) ne ""} {
            if {[set way [$self Way $opts(-jid)]] ne ""} { return [{*}$way Get -jid $opts(-jid)] }
        } elseif {$chat ne ""} {
            if {[set way [$self Way $chat]] ne ""} { return [{*}$way Get -chat $chat] }
        } else {
            foreach way [$self Ways] { lappend out {*}[{*}$way Get] }
        }
        foreach room $rooms {
            set st [$self StateOf $room]
            if {$st eq ""} continue
            if {$chat ne "" && [dict get $st chat] ne $chat} continue
            lappend out $st
        }
        return $out
    }

    # How many group calls we are in, start or enter, of every kind: what
    # `storage close_main` waits for beside `calls live_count` (tacky_type
    # MainTierBusy), which knows a call by its one-to-one legs alone.
    method live_count {} {
        set n [llength [lsort -unique [concat [array names Rooms] [array names Calls] \
            [array names Starting]]]]
        foreach way [$self Ways] { incr n [{*}$way LiveCount] }
        return $n
    }

    # The audio module's hook: the capture volume changed, for the calls that
    # go another way. A Muji call's legs are calls' (apply_volume).
    method ApplyVolume {kind} {
        if {$kind ne "capture"} return
        foreach way [$self Ways] { {*}$way ApplyGain }
    }

    # The way a group call at JID (a chat or a call's room, bare or ?join)
    # goes when it is not Muji: its owner's command (client/ask.tcl
    # groupWay), "" for a Muji call. KIND `voice` where an invite says the
    # room is a voice channel. An owner that cannot say is an error, and the
    # verb with it: the call goes no other way in its stead.
    #
    # The verbs of such a command, their arguments the host's own here:
    #   Start, JoinVerb (-allow_downgrade for a way that pins an encryption),
    #   LeaveVerb, SetVideo, SetMute, SetScreenShare, WatchStream, Deafen,
    #   Listen, Invite, InCall, Status, Participants, Get (-jid, -chat or
    #   neither: all of them)
    #   Decline         1 when it declined the invite, 0 to have it answered
    #                   as any call invite is
    #   List            its calls, as `list` answers them
    #   LeaveAll REASON
    #   ApplyGain       the microphone's volume changed (audio set_volume)
    #   Liveness ROOM CHAT   1, 0 or "", as this module's
    method Way {jid {kind ""}} {
        if {$jid eq ""} { return "" }
        $client ask of groupWay $jid $kind
    }
    # Every one there is.
    method Ways {} {
        lmap {owner way} [$client ask each groupWay ""] { if {$way eq ""} continue; set way }
    }

    # =========================================================================
    # tacky_calls hook: an inbound session-initiate with <muji room/>
    # =========================================================================

    # Whether $peer may open a leg of $room's call with this session: our
    # video intent (0/1) to open it with, "" to refuse, or "hold" to keep the
    # IQ until the participant's presence settles it (Held initiates; calls
    # then calls ResumeHeld or RefuseHeld). Refused: a call we are not in, a
    # sender who is no participant (their full JID must be exactly an
    # occupant's real JID), one we already hold a leg with -- unless that is
    # ours and still unanswered, which a crossing initiate supersedes
    # (Tie-breaks; calls has refused the one that loses already).
    method AcceptSession {args} {
        array set opts {-room "" -peer "" -sid "" -video 0}
        array set opts $args
        if {![jid valid $opts(-room)] || ![jid valid $opts(-peer)]} { return "" }
        set room [jid norm [jid bare $opts(-room)]]
        if {![info exists Rooms($room)]} { return "" }
        set nick [$self NickOf $room $opts(-peer)]
        set ready [expr {$nick ne "" && [info exists Muji($room)]
                         && [dict exists $Muji($room) $nick]
                         && ![dict get $Muji($room) $nick preparing]}]
        if {!$ready || [dict get $Rooms($room) state] ne "announced"} {
            return [$self Hold $room $opts(-sid) $opts(-peer) [expr {$nick eq ""}]]
        }
        if {[dict exists $Rooms($room) peers $nick]} {
            set old [dict get $Rooms($room) peers $nick sid]
            if {$old ne "" && ![$self Supersede $room $nick $old]} { return "" }
        }
        # One leg too many: the call is full (Size).
        if {[$self LegCount $room $nick] >= $MAX_PARTICIPANTS - 1} {
            jlog inform "groupcall: $room: the call is full, $nick's leg refused"
            return ""
        }
        $self CancelExpect $room $nick
        set tries [expr {[dict exists $Rooms($room) peers $nick]
            ? [dict getdef [dict get $Rooms($room) peers $nick] tries 0] : 0}]
        dict set Rooms($room) peers $nick \
            [dict create jid $opts(-peer) sid $opts(-sid) video $opts(-video) tries $tries]
        $client emit groupcall <PeerJoined> -jid $room -nick $nick \
            -peer $opts(-peer) -sid $opts(-sid) -video $opts(-video)
        $self Met $room
        return [dict get $Rooms($room) video]
    }

    # The OMEMO device a leg with $peer, of $room's call, is sealed for: the
    # one their <muji/> announced, when the room gave it with this very
    # real JID and we announced ours too; "" otherwise (Sealed legs).
    method PeerDevice {args} {
        array set opts {-room "" -peer ""}
        array set opts $args
        if {![jid valid $opts(-room)] || ![jid valid $opts(-peer)]} { return "" }
        set room [jid norm [jid bare $opts(-room)]]
        if {![info exists Rooms($room)] || [dict get $Rooms($room) device] eq ""} { return "" }
        set nick [$self NickOf $room $opts(-peer)]
        if {$nick eq "" || ![info exists Muji($room)] || ![dict exists $Muji($room) $nick]} {
            return ""
        }
        set info [dict get $Muji($room) $nick]
        set djid [dict getdef $info djid ""]
        if {$djid eq "" || [jid norm $djid] ne [jid norm $opts(-peer)]} { return "" }
        return [dict getdef $info device ""]
    }

    # Our device for this join's <muji/>, "" when there is none to announce:
    # no OMEMO here, no identity yet, or one not on our published list.
    method OwnDevice {} {
        if {![$client has omemo]} { return "" }
        set dev [$client omemo listed_device_id]
        return [expr {$dev == 0 ? "" : $dev}]
    }

    # Our leg $old with $nick gives way to a new initiate of theirs unless
    # its media is up: 1, and it is hung up as no news. Either it is ours,
    # unanswered, and their initiate crossed it (Tie-breaks), or it is one
    # they opened and have given up on -- their side failed (a DTLS
    # handshake that died at once, say) while ours still waits on ICE, and
    # they are dialling again (MaybeRedial). A leg whose media is up stays:
    # 0, one session per pair.
    method Supersede {room nick old} {
        set leg [$client calls LegState $old]
        if {$leg eq ""} { return 1 }
        if {[dict get $leg state] eq "active"} { return 0 }
        set Superseded($old) 1
        $client calls hangup -sid $old
        return 1
    }

    # Keep an initiate from someone not (yet) an announced participant
    # until their presence arrives or HOLD_MS passes. $unseen: the sender
    # is not in the room at all yet (their initiate overtook their
    # presence, or they are no participant and never will be). Anyone can
    # send that, so such holds share MAX_HELD_UNSEEN of the MAX_HELD slots,
    # one per sender's account, and cannot crowd out the occupants still
    # preparing.
    method Hold {room sid from {unseen 0}} {
        if {![info exists Held($room)]} { set Held($room) {} }
        if {[dict size $Held($room)] >= $MAX_HELD} { return "" }
        set from [jid norm $from]
        if {$unseen} {
            set bare [jid bare $from]
            set n 0
            dict for {- h} $Held($room) {
                if {![dict get $h unseen]} continue
                if {[jid bare [dict get $h from]] eq $bare} { return "" }
                incr n
            }
            if {$n >= $MAX_HELD_UNSEEN} { return "" }
        }
        dict set Held($room) $sid [dict create from $from unseen $unseen \
            timer [tacky::clock after $HOLD_MS [mymethod OnHoldTimeout $room $sid]]]
        jlog debug "groupcall: $room: holding $from's initiate ($sid) for their presence"
        return hold
    }

    method OnHoldTimeout {room sid} {
        if {![info exists Held($room)] || ![dict exists $Held($room) $sid]} return
        dict unset Held($room) $sid
        $client calls RefuseHeld $sid
    }

    # The participant whose real JID is $real announced: their held
    # initiates are taken up again.
    method ReleaseHeld {room real} {
        if {![info exists Held($room)]} return
        # Both sides normalised (Hold keeps the sender so): a room that
        # writes the real JID in another case is still the same sender.
        set real [jid norm $real]
        dict for {sid h} $Held($room) {
            if {[dict get $h from] ne $real} continue
            tacky::clock after cancel [dict get $h timer]
            dict unset Held($room) $sid
            $client calls ResumeHeld $sid
        }
    }

    # Out of the call: what is held is refused.
    method DropHeld {room} {
        if {![info exists Held($room)]} return
        set held $Held($room)
        unset Held($room)
        dict for {sid h} $held {
            tacky::clock after cancel [dict get $h timer]
            $client calls RefuseHeld $sid
        }
    }

    # =========================================================================
    # Presence: the room's view of the call
    # =========================================================================

    # Every available MUC presence muc took in (muc:presence and
    # mucHidden:presence), after it recorded the occupant -- a leg needs
    # their real JID.
    method OnPresence {args} {
        set room [dict get $args -jid]
        set nick [dict get $args -nick]
        set stanza [dict get $args -stanza]
        set isSelf [dict get $args -self]
        set mucX [xsearch $stanza x -ns $NS_MUC_USER -get node]
        set muji [xsearch $stanza muji -ns $NS -get node]

        # A nick shared with another session of ours: the room shows theirs,
        # so nobody -- us included -- ever sees our <muji>, and the peers
        # would refuse a session from a JID that is not the occupant's.
        if {$isSelf && [info exists Rooms($room)]
                && [dict get $Rooms($room) state] eq "preparing"} {
            set mine [jid norm [$client cget -jid]]
            set others {}
            xsearch $mucX item -script it {
                set ij [xsearch $it -get @jid]
                if {$ij ne "" && [jid valid $ij] && [jid norm $ij] ne $mine} {
                    lappend others $ij
                }
            }
            if {[llength $others]} {
                $self GiveUp $room "another device of yours\
                    ([lindex $others 0]) is in this room as $nick, and the\
                    room shows its presence instead of this one"
                return
            }
        }

        if {$muji eq ""} {
            $self OnMujiGone $room $nick $isSelf
            return
        }
        # <preparing/> inherits muji's namespace on the wire; matched by tag.
        set preparing [expr {[xsearch $muji preparing -get node] ne ""}]
        set contents [$self ParseContents $muji]
        if {!$preparing && ![dict size $contents]} {
            # A <muji/> naming nothing announces nothing.
            $self OnMujiGone $room $nick $isSelf
            return
        }
        # Their OMEMO device (Sealed legs), only with the real JID the room
        # gives in this presence: a device nobody can be tied to is none.
        set dev ""
        set djid ""
        if {!$isSelf} {
            set real [$client muc RealJid $room $nick]
            set d [if {[xsearch $muji device -ns $NS_OMEMO_DTLS -get node] ne ""} {
                xsearch $muji device -ns $NS_OMEMO_DTLS -get @id
            } else {
                xsearch $muji -get @device
            }]
            if {$real ne "" && [jid resource $real] ne ""
                    && [::tacky::xmpp::isint $d] && $d > 0} {
                set dev $d
                set djid $real
            }
        }
        set was [expr {[info exists Muji($room)] && [dict exists $Muji($room) $nick]
            ? [dict getdef [dict get $Muji($room) $nick] device ""] : ""}]
        dict set Muji($room) $nick [dict create preparing $preparing contents $contents \
            device $dev djid $djid]
        # Their keys fetched now, while the leg is still being set up.
        if {$dev ne "" && $dev ne $was && [info exists Rooms($room)]
                && [dict get $Rooms($room) device] ne ""} {
            $client omemo prepare_chat -jid [jid bare $djid]
        }

        if {$isSelf} {
            $self OnOwnEcho $room $preparing
            return
        }
        $self EmitChanged $room
        if {![info exists Rooms($room)]} return
        switch -- [dict get $Rooms($room) state] {
            preparing {
                # Someone we were waiting on is done, or someone new started
                # preparing: whether we can announce now.
                $self MaybeAnnounce $room
            }
            announced {
                if {$preparing} return
                # Done preparing after us: they call us (the joiner rule);
                # remember them, recompute the codec set the room agrees on,
                # take up an initiate of theirs we held, and arm the
                # fallback should neither of us call (Tie-breaks).
                $self ReannounceIfChanged $room
                set real [$client muc RealJid $room $nick]
                if {$real ne ""} { $self ReleaseHeld $room $real }
                if {![dict exists $Rooms($room) peers $nick]} {
                    if {[$self NotePeer $room $nick] ne ""} {
                        $self ArmExpect $room $nick
                    }
                }
            }
        }
    }

    # A presence of ours came back from the room.
    method OnOwnEcho {room preparing} {
        $self EmitChanged $room
        if {![info exists Rooms($room)]} return
        if {[dict get $Rooms($room) state] eq "preparing" && $preparing} {
            if {![dict get $Rooms($room) echoed]} {
                dict set Rooms($room) echoed 1
                tacky::clock after cancel [dict get $Rooms($room) timer]
                dict set Rooms($room) timer ""
            }
            $self MaybeAnnounce $room
        }
    }

    method OnEchoTimeout {room} {
        if {![info exists Rooms($room)]} return
        dict set Rooms($room) timer ""
        if {[dict get $Rooms($room) echoed]} return
        $self GiveUp $room "the room never showed our call presence"
    }

    # A join that cannot go on: take the <preparing/> back and report it.
    method GiveUp {room reason} {
        jlog error "groupcall: $room: $reason"
        $client muc SetPresenceExtension $room $NS {}
        $self Farewell $room
        $self Leave $room $reason
        $self EmitChanged $room
    }

    # Announce as soon as no other occupant is still preparing, else wait
    # for the echo that clears them, bounded by PREPARE_TIMEOUT_MS.
    method MaybeAnnounce {room} {
        if {[dict get $Rooms($room) state] ne "preparing"} return
        if {![dict get $Rooms($room) echoed]} return
        set myNick [$client muc my_nick -jid $room]
        set waiting 0
        dict for {nick info} $Muji($room) {
            if {$nick ne $myNick && [dict get $info preparing]} { incr waiting }
        }
        if {$waiting} {
            if {[dict get $Rooms($room) timer] eq ""} {
                dict set Rooms($room) timer \
                    [tacky::clock after $PREPARE_TIMEOUT_MS [mymethod OnPrepareTimeout $room]]
            }
            return
        }
        $self Announce $room
    }

    method OnPrepareTimeout {room} {
        if {![info exists Rooms($room)]} return
        dict set Rooms($room) timer ""
        if {[dict get $Rooms($room) state] ne "preparing"} return
        jlog debug "groupcall: $room: announcing without the peers still preparing"
        $self Announce $room
    }

    # Publish our contents and connect to everyone already in.
    method Announce {room} {
        tacky::clock after cancel [dict get $Rooms($room) timer]
        dict set Rooms($room) timer ""
        # Our OMEMO device not on our published list yet (a join right
        # after signing in, the list's publish still on its way): announced
        # without one, every leg would be plaintext and refused (Unencrypted
        # calls). Waited for, OWN_DEVICE_WAIT_MS at most, then announced
        # as it stands.
        if {[dict get $Rooms($room) device] eq "" && [$client has omemo]} {
            set dev [$self OwnDevice]
            if {$dev ne ""} {
                dict set Rooms($room) device $dev
            } elseif {[dict getdef $Rooms($room) ownWait 0] * $OWN_DEVICE_POLL_MS < $OWN_DEVICE_WAIT_MS} {
                dict incr Rooms($room) ownWait
                dict set Rooms($room) timer \
                    [tacky::clock after $OWN_DEVICE_POLL_MS [mymethod Announce $room]]
                return
            } else {
                jlog warn "groupcall: $room: no OMEMO device of ours listed; announcing without one"
            }
        }
        # Nothing to announce without the backend's payload types. Take the
        # <preparing/> back and give up, or the join would wait forever.
        if {[catch {$self AgreedPayloads $room} payloads]} {
            $self GiveUp $room "media backend failed: $payloads"
            return
        }
        # Everyone already in, us the one too many: the call is full.
        if {[$self CallSize $room] >= $MAX_PARTICIPANTS} {
            $self GiveUp $room "the call is full"
            return
        }
        dict set Rooms($room) payloads $payloads
        dict set Rooms($room) state announced
        $client muc SetPresenceExtension $room $NS \
            [list [$self ContentsNode $payloads [dict get $Rooms($room) device]]]
        $client emit groupcall <Joined> -jid $room {*}[$self ChatArgs $room]
        $client message PatchCallRows $room

        set myNick [$client muc my_nick -jid $room]
        # An initiate held while we prepared, from a participant who is in.
        foreach nick [dict keys $Muji($room)] {
            if {$nick eq $myNick || [dict get $Muji($room) $nick preparing]} continue
            set real [$client muc RealJid $room $nick]
            if {$real ne ""} { $self ReleaseHeld $room $real }
            if {![info exists Rooms($room)]} return
        }
        dict for {nick info} $Muji($room) {
            if {$nick eq $myNick || [dict get $info preparing]} continue
            if {[dict exists $Rooms($room) peers $nick]
                    && [dict get $Rooms($room) peers $nick sid] ne ""} continue
            set real [$self NotePeer $room $nick]
            if {$real eq ""} continue
            $self Dial $room $nick $real
        }
        $self EmitChanged $room
    }

    # A leg from us to $nick, at $real.
    method Dial {room nick real} {
        if {[$self LegCount $room $nick] >= $MAX_PARTICIPANTS - 1} {
            jlog inform "groupcall: $room: the call is full, no leg to $nick"
            return
        }
        set info [dict get $Muji($room) $nick]
        set tries [expr {[dict exists $Rooms($room) peers $nick]
            ? [dict getdef [dict get $Rooms($room) peers $nick] tries 0] : 0}]
        set video [expr {[dict get $Rooms($room) video]
                         && [dict exists $info contents video]}]
        set sid [$client calls StartGroupSession -room $room -peer $real \
            -video $video -device [$self PeerDevice -room $room -peer $real]]
        dict set Rooms($room) peers $nick \
            [dict create jid $real sid $sid video $video tries $tries]
        $client emit groupcall <PeerJoined> -jid $room -nick $nick \
            -peer $real -sid $sid -video $video
        $self Met $room
    }

    # A participant with no leg yet. "" real JID: the room hides it, which
    # is as far as we get with them.
    method NotePeer {room nick} {
        set real [$client muc RealJid $room $nick]
        dict set Rooms($room) peers $nick [dict create jid $real sid "" video 0]
        if {$real eq ""} {
            $client emit groupcall <Warning> -jid $room \
                -reason "$nick: JID hidden by the room, cannot connect"
        }
        return $real
    }

    # The fallback dial (Tie-breaks): EXPECT_MS for the lower real JID of
    # the pair, twice that for the higher.
    method ArmExpect {room nick {factor 1}} {
        set real [dict get $Rooms($room) peers $nick jid]
        set mine [jid norm [$client cget -jid]]
        set ms [expr {$factor * ([string compare $mine [jid norm $real]] < 0
                      ? $EXPECT_MS : 2 * $EXPECT_MS)}]
        $self CancelExpect $room $nick
        dict set Rooms($room) expect $nick [tacky::clock after $ms [mymethod OnExpectTimeout $room $nick]]
    }

    method CancelExpect {room nick} {
        if {![info exists Rooms($room)]
                || ![dict exists $Rooms($room) expect $nick]} return
        tacky::clock after cancel [dict get $Rooms($room) expect $nick]
        dict unset Rooms($room) expect $nick
    }

    method OnExpectTimeout {room nick} {
        if {![info exists Rooms($room)]} return
        dict unset Rooms($room) expect $nick
        if {[dict get $Rooms($room) state] ne "announced"} return
        if {![dict exists $Rooms($room) peers $nick]
                || [dict get $Rooms($room) peers $nick sid] ne ""} return
        if {![info exists Muji($room)] || ![dict exists $Muji($room) $nick]
                || [dict get $Muji($room) $nick preparing]} return
        set real [$client muc RealJid $room $nick]
        if {$real eq ""} return
        jlog debug "groupcall: $room: $nick announced after us and never called; calling them"
        $self Dial $room $nick $real
    }

    # The room's codec set moved under us: say what we can still do. Live
    # legs keep what they negotiated.
    method ReannounceIfChanged {room} {
        if {[catch {$self AgreedPayloads $room} payloads]} return
        if {$payloads eq [dict get $Rooms($room) payloads]} return
        dict set Rooms($room) payloads $payloads
        $client muc SetPresenceExtension $room $NS \
            [list [$self ContentsNode $payloads [dict get $Rooms($room) device]]]
    }

    # An occupant's presence lost its <muji>, or they left.
    method OnMujiGone {room nick isSelf} {
        if {![info exists Muji($room)] || ![dict exists $Muji($room) $nick]} return
        dict unset Muji($room) $nick
        if {$isSelf} {
            # Our own leave echo, or another client of ours cleared it -- but
            # while a new join of ours has not seen its own <preparing/> back,
            # it is the echo of the leave before it, and no news.
            if {[info exists Rooms($room)]
                    && ([dict get $Rooms($room) state] ne "preparing"
                        || [dict get $Rooms($room) echoed])} {
                $self Leave $room "left"
            }
            $self EmitChanged $room
            return
        }
        if {[info exists Rooms($room)]
                && [dict exists $Rooms($room) peers $nick]} {
            $self CancelExpect $room $nick
            set peer [dict get $Rooms($room) peers $nick]
            dict unset Rooms($room) peers $nick
            set sid [dict get $peer sid]
            if {$sid ne ""} {
                set Superseded($sid) 1
                $client calls hangup -sid $sid
            }
            $client emit groupcall <PeerLeft> -jid $room -nick $nick \
                -peer [dict get $peer jid] -sid $sid -reason "left the call"
        }
        $self EmitChanged $room
    }

    method OnOccupantGone {args} {
        set room [jid norm [dict get $args -jid]]
        set nick [dict get $args -nick]
        set isSelf [expr {$nick eq [$client muc my_nick -jid $room]}]
        $self OnMujiGone $room $nick $isSelf
    }

    # An occupant renamed, us included: their entry in the call (and a
    # peer's leg) goes with them, so nobody is counted twice.
    method OnNickChanged {args} {
        set room [jid norm [dict get $args -jid]]
        set old [dict get $args -oldNick]
        set new [dict get $args -newNick]
        if {[info exists Muji($room)] && [dict exists $Muji($room) $old]} {
            dict set Muji($room) $new [dict get $Muji($room) $old]
            dict unset Muji($room) $old
        }
        if {[dict get $args -self]} return
        if {[info exists Rooms($room)] && [dict exists $Rooms($room) peers $old]} {
            dict set Rooms($room) peers $new [dict get $Rooms($room) peers $old]
            dict unset Rooms($room) peers $old
            if {[dict exists $Rooms($room) expect $old]} {
                dict set Rooms($room) expect $new [dict get $Rooms($room) expect $old]
                dict unset Rooms($room) expect $old
                tacky::clock after cancel [dict get $Rooms($room) expect $new]
                $self ArmExpect $room $new
            }
        }
    }

    # We are out of the room: the call is gone with it.
    method OnRoomLeft {args} {
        set room [jid norm [dict get $args -jid]]
        if {![info exists Rooms($room)] && [info exists Calls($room)]} {
            $client emit groupcall <Left> -jid $room -reason "left the room" \
                {*}[$self ChatArgs $room]
            unset Calls($room)
        }
        if {[info exists Rooms($room)]} { $self Leave $room "left the room" }
        if {[info exists Muji($room)]} {
            unset Muji($room)
            $self EmitChanged $room
        }
    }

    # The legs are tacky_calls' to end when the next stream comes up (or to
    # keep, if it resumes); only the room state is ours to drop, and nothing
    # goes on the wire. A reconnecting client never sees <Disconnect>, so a
    # fresh stream (<Ready>, never fired on resumption) ends it too: by then
    # the server has taken our presence out of every room, and the call
    # with it.
    method OnDisconnect {args} {
        array unset Live *
        array unset Doubt *
        $self DropStarts disconnected
        foreach room [array names Rooms] {
            $self Leave $room "disconnected" 0
        }
        foreach room [array names Calls] {
            $client emit groupcall <Left> -jid $room -reason "disconnected" \
                {*}[$self ChatArgs $room]
            unset Calls($room)
        }
        array unset Muji *
    }

    # The client is going (tacky_client shutdown): out of every call while
    # the link can still carry it -- the muji-less presence, the chat's
    # <left/> or <retract/>, each leg's hang-up (calls.tcl ends them on the
    # same event, whichever hears it first) and a hosted room's leave -- as
    # `leave` does, with the shutdown's reason on <Left>.
    method OnClosing {args} { $self LeaveAll [dict get $args -reason] }

    # Out of every call as OnClosing says, REASON on <Left>; also what
    # account.tcl asks when the account's connections move behind a proxy.
    method LeaveAll {reason} {
        $self DropStarts $reason
        foreach room [array names Rooms] {
            $client muc SetPresenceExtension $room $NS {}
            $self Farewell $room
            $self Leave $room $reason
        }
        foreach room [array names Calls] {
            $client emit groupcall <Left> -jid $room -reason $reason \
                {*}[$self ChatArgs $room]
            unset Calls($room)
            unset -nocomplain AllowClear($room)
            if {[$client muc IsKnown $room]} { $client muc leave -jid $room }
        }
        # And the calls that go another way, whose media could not follow a
        # proxy either.
        foreach way [$self Ways] { {*}$way LeaveAll $reason }
    }

    # =========================================================================
    # Legs ending on their own
    # =========================================================================

    # A leg ended without the peer leaving the call: report it gone. The
    # participant stays known, with no leg; they may call again, and a
    # crossing leg we gave up (Superseded) is no news at all.
    method OnLegEnded {how args} {
        set sid [dict get $args -sid]
        # A leg that failed closed on its seal (Sealed legs) is not dialled
        # again: the same seal would fail the same way, or a server in the
        # middle would get as many tries as it likes.
        set sealFailed [expr {$how eq "failed"
            && ![catch {$client calls TakeSealFailure $sid} f] && $f}]
        set unsealed [info exists RefusedClear($sid)]
        unset -nocomplain RefusedClear($sid)
        if {[info exists Superseded($sid)]} {
            unset Superseded($sid)
            return
        }
        foreach room [array names Rooms] {
            dict for {nick peer} [dict get $Rooms($room) peers] {
                if {[dict get $peer sid] ne $sid} continue
                dict set Rooms($room) peers $nick sid ""
                set reason [if {$how eq "failed" && [dict exists $args -reason]} {
                    dict get $args -reason
                } else {
                    string cat "session ended"
                }]
                if {$sealFailed} { set SealFail($sid) 1 }
                $client emit groupcall <PeerLeft> -jid $room -nick $nick \
                    -peer [dict get $peer jid] -sid $sid -reason $reason
                # A peer that refuses our session does not see us in the
                # call. The usual cause: another session of ours shares the
                # nick and the room shows its presence, not ours -- which our
                # own echo does not always reveal. Not a conflict: that is ours
                # losing to one of theirs it crossed (Tie-breaks), whose own
                # initiate may come after the refusal.
                if {[string match "session-initiate rejected*" $reason]
                        && $reason ne "session-initiate rejected: conflict"} {
                    set me [$client muc my_nick -jid $room]
                    $client emit groupcall <Warning> -jid $room \
                        -reason "$nick does not see you in the call; is another\
                            device of yours in this room as $me?"
                }
                if {$sealFailed} {
                    $self CancelExpect $room $nick
                    # Refused only for want of the user's yes: the host may
                    # ask it now (join -allow_clear 1 dials them again).
                    if {$unsealed} {
                        dict set ClearAsk($room) $nick 1
                        $client emit groupcall <Warning> -jid $room -code unsealed \
                            -nick $nick -reason "the call with $nick cannot be encrypted:\
                                no sound with them unless you allow an\
                                unencrypted call"
                    }
                } else {
                    $self MaybeRedial $room $nick
                }
                return
            }
        }
    }

    # Both of us still in the call, and no leg: it is dialled again, by the
    # same rule as a late announcement (ArmExpect: the lower real JID first,
    # the other twice as late), each try waiting twice as long as the last,
    # at most MAX_REDIALS times in a row. A leg that comes up starts the
    # count again (OnLegActive).
    method MaybeRedial {room nick} {
        if {[dict get $Rooms($room) state] ne "announced"} return
        if {![info exists Muji($room)] || ![dict exists $Muji($room) $nick]
                || [dict get $Muji($room) $nick preparing]} return
        set tries [dict getdef [dict get $Rooms($room) peers $nick] tries 0]
        if {$tries >= $MAX_REDIALS} {
            jlog inform "groupcall: $room: $nick unreachable after $tries tries; waiting for them"
            return
        }
        if {[dict get $Rooms($room) peers $nick jid] eq ""} return
        dict set Rooms($room) peers $nick tries [expr {$tries + 1}]
        $self ArmExpect $room $nick [expr {1 << $tries}]
    }

    method OnLegActive {args} {
        set sid [dict get $args -sid]
        foreach room [array names Rooms] {
            dict for {nick peer} [dict get $Rooms($room) peers] {
                if {[dict get $peer sid] eq $sid} {
                    dict set Rooms($room) peers $nick tries 0
                    # A mute (or unmute) set before this leg's session was
                    # on the wire, told now (MuteLeg).
                    if {[info exists Untold($sid)]} {
                        foreach media $Untold($sid) { catch {$client calls TellMute $sid $media} }
                        unset Untold($sid)
                    }
                    # Our screen shared before this leg came up.
                    if {[info exists ShareDue($sid)]
                            || ([info exists StateX($room)] && [dict getdef $StateX($room) screen 0])} {
                        $self ShareLeg $room $sid
                    }
                    return
                }
            }
        }
    }

    # =========================================================================
    # <State>
    # =========================================================================

    # The snapshot is made from what the module holds anyway (Rooms, Muji,
    # Calls, muc's occupants) and from what only the events carry, kept
    # here from them:
    #
    #   StateX($room)  : {since video camera muted warning}: when we
    #                    announced and with what video (<Joined>), the
    #                    camera's toggle (set_video; the join's video until
    #                    then), our microphone's mute (set_mute), the
    #                    call's last <Warning>. Gone with <Left>.
    #   LegX($sid)     : {active warning stream security} of a leg of ours:
    #                    active 1 once its calls <Active> came (connecting
    #                    until then), its last <Warning> (cleared by
    #                    <Active>), its incoming <VideoTrack> (a frame
    #                    stream's name, or on the host backend the track's
    #                    id) until <VideoEnded>, and what its calls
    #                    <Encryption> and <Security> said (encryption device
    #                    fingerprint trust sas sas_emoji sas_names), {}
    #                    before either.
    #   SidRoom($sid)  : the room a leg is in, from <PeerJoined>.
    #   LegEnd($room)  : nick -> {leg ended|failed reason R}, a participant
    #                    whose leg ended while they stay in the call
    #                    (<PeerLeft> with any reason but "left the call"),
    #                    until a new leg (<PeerJoined>).
    #   Dirty($room)   : the flush due (Touch), an after-idle id.
    #   Sent($room)    : the last state sent, "ended" after an ended one.

    method StateOn {ev args} {
        if {![dict exists $args -jid]} return
        # A call that goes another way says its kind; its state is its own.
        if {[dict getdef $args -kind ""] ne ""} return
        set room [jid norm [dict get $args -jid]]
        switch -- $ev {
            <Joined> {
                dict set StateX($room) since [tacky::clock microseconds]
                if {[info exists Rooms($room)]} {
                    dict set StateX($room) video [dict get $Rooms($room) video]
                }
                $self LevelArm $room
            }
            <Warning> { dict set StateX($room) warning [dict get $args -reason] }
            <PeerJoined> {
                set sid [dict get $args -sid]
                set SidRoom($sid) $room
                set LegX($sid) {active 0 warning "" stream "" security {} audio_muted 0 video_muted 0}
                if {[info exists LegEnd($room)]} {
                    dict unset LegEnd($room) [dict get $args -nick]
                }
                $self LegState $room $sid
            }
            <PeerLeft> {
                set sid [dict get $args -sid]
                set sec [expr {[info exists LegX($sid)]
                    ? [dict get $LegX($sid) security] : {}}]
                unset -nocomplain LegX($sid) SidRoom($sid)
                set nick [dict get $args -nick]
                set reason [dict get $args -reason]
                if {[info exists SealFail($sid)]} {
                    # Failed on its seal: the row keeps saying so, with
                    # whatever of the device was known, for the host to
                    # show as not verified (Sealed legs).
                    unset SealFail($sid)
                    dict set sec encryption failed
                    dict unset sec sas
                    dict unset sec sas_emoji
                    dict unset sec sas_names
                    dict set LegEnd($room) $nick \
                        [dict merge $sec [list leg failed reason $reason]]
                } elseif {$reason eq "left the call"} {
                    if {[info exists LegEnd($room)]} { dict unset LegEnd($room) $nick }
                } elseif {$reason eq "session ended"} {
                    dict set LegEnd($room) $nick {leg ended reason ""}
                } else {
                    dict set LegEnd($room) $nick [list leg failed reason $reason]
                }
            }
            <Left> {
                $self StateGone $room [dict get $args -reason] \
                    [dict getdef $args -chat ""]
                return
            }
        }
        $self Touch $room
    }

    # Our leg's own events: only for a leg of a group call.
    method StateOnLeg {ev args} {
        set sid [dict getdef $args -sid ""]
        if {![info exists SidRoom($sid)]} return
        set room $SidRoom($sid)
        switch -- $ev {
            <Active> {
                dict set LegX($sid) active 1
                dict set LegX($sid) warning ""
            }
            <Warning> { dict set LegX($sid) warning [dict get $args -reason] }
            <VideoTrack> {
                if {[dict getdef $args -direction ""] ne "incoming"} return
                dict set LegX($sid) stream \
                    [dict getdef $args -name [dict getdef $args -id ""]]
            }
            <VideoEnded> { dict set LegX($sid) stream "" }
            <PeerState> {
                # Their XEP-0167 mute, as the leg's session-info said it.
                if {![info exists LegX($sid)]} return
                foreach key {audio_muted video_muted} {
                    if {[dict exists $args -$key]} {
                        dict set LegX($sid) $key [expr {[dict get $args -$key] ? 1 : 0}]
                    }
                }
            }
            <Encryption> - <Security> {
                if {![info exists LegX($sid)]} return
                set sec [dict get $LegX($sid) security]
                foreach key {encryption device fingerprint trust sas sas_emoji sas_names} {
                    if {[dict exists $args -$key]} {
                        dict set sec $key [dict get $args -$key]
                    }
                }
                dict set LegX($sid) security $sec
            }
            <Ended> - <Failed> { unset -nocomplain LegX($sid) SidRoom($sid) Untold($sid) ShareDue($sid) }
        }
        $self Touch $room
    }

    method StateOnRoom {args} { $self Touch [dict get $args -jid] }

    # A stream gone or new: the rooms forgot their calls without a word
    # (OnDisconnect), so every state sent is due again.
    method StateOnStream {args} {
        foreach room [array names Sent] { $self Touch $room }
    }

    # Out of the call, or never in: the ended state now, ahead of <Left>,
    # then whatever the room still shows.
    method StateGone {room reason chat} {
        set x [expr {[info exists StateX($room)] ? $StateX($room) : {}}]
        set st [$self EmptyState $room]
        if {$chat ne ""} { dict set st chat $chat }
        set video [dict getdef $x video [expr {[info exists Calls($room)]
            ? [dict getdef $Calls($room) video 0] : 0}]]
        dict set st phase ended
        dict set st reason [if {$reason ne "left"} {string cat $reason}]
        dict set st since [dict getdef $x since 0]
        dict set st warning [dict getdef $x warning ""]
        dict set st video $video
        dict set st camera [dict getdef $x camera $video]
        dict set st muted [dict getdef $x muted 0]
        unset -nocomplain StateX($room) LegEnd($room)
        $self LevelStop $room
        foreach sid [array names SidRoom] {
            if {$SidRoom($sid) eq $room} { unset -nocomplain SidRoom($sid) LegX($sid) }
        }
        $self SendState $st
        set Sent($room) ended
        $self Touch $room
    }

    # The speaking indicator: while we are in $room's call,
    # each leg's audio level (calls AudioLevel: tacky::media audioLevel of
    # its pc, measured by a native backend or reported by the host or the
    # page) every LEVEL_MS, said as <AudioLevels> when it changed: ours
    # (the capture, the same on every leg) and every participant's with a
    # level known. Nothing is said while nothing is known.
    method LevelArm {room} {
        if {[info exists LevelTimer($room)]} return
        set LevelTimer($room) [tacky::clock after $LEVEL_MS [mymethod LevelTick $room]]
    }

    method LevelStop {room} {
        if {[info exists LevelTimer($room)]} { tacky::clock after cancel $LevelTimer($room) }
        unset -nocomplain LevelTimer($room) LevelSent($room)
    }

    method LevelTick {room} {
        unset -nocomplain LevelTimer($room)
        if {![info exists Rooms($room)] || ![info exists StateX($room)]} {
            $self LevelStop $room
            return
        }
        set own -1
        set levels {}
        dict for {nick peer} [dict get $Rooms($room) peers] {
            set sid [dict get $peer sid]
            if {$sid eq ""} continue
            if {[catch {$client calls AudioLevel $sid} l]} continue
            set local [dict getdef $l local -1]
            set remote [dict getdef $l remote -1]
            if {$local >= 0 && $local > $own} { set own $local }
            if {$remote < 0} continue
            set real [$client muc RealJid $room $nick]
            lappend levels [dict create nick $nick \
                jid [if {$real ne ""} {jid bare $real}] \
                level [format %.2f $remote]]
        }
        if {$own >= 0} { set own [format %.2f $own] }
        set said [list $own $levels]
        if {($own >= 0 || [llength $levels])
                && (![info exists LevelSent($room)] || $LevelSent($room) ne $said)} {
            set LevelSent($room) $said
            $client emit groupcall <AudioLevels> -jid $room -self $own -levels $levels
        }
        $self LevelArm $room
    }

    # $room's <State> goes out at the end of this turn, if it changed.
    method Touch {room} {
        set room [jid norm $room]
        if {[info exists Dirty($room)]} return
        set Dirty($room) [tacky::clock after idle [mymethod Flush $room]]
    }

    method Flush {room} {
        unset -nocomplain Dirty($room)
        set st [$self StateOf $room]
        if {$st eq ""} {
            if {![info exists Sent($room)]} return
            unset Sent($room)
            $self SendState [$self EmptyState $room]
            return
        }
        if {[info exists Sent($room)] && $Sent($room) eq $st} return
        set Sent($room) $st
        $self SendState $st
    }

    method SendState {st} {
        set flags {}
        dict for {key value} $st { lappend flags -$key $value }
        $client emit groupcall <State> {*}$flags
    }

    method EmptyState {room} {
        return [dict create jid $room chat [$self ChatOf $room] \
            hosted [info exists Calls($room)] phase idle reason "" warning "" \
            since 0 video 0 camera 0 muted 0 preview {} count 0 participants {} unencrypted 0]
    }

    # The room's call as it stands, "" when there is nothing to show: we
    # are neither in it nor entering it, and the room is no group chat of
    # ours with anyone in its call.
    method StateOf {room} {
        set inCall [info exists Rooms($room)]
        set entering [expr {!$inCall && [info exists Calls($room)]}]
        set shown [expr {[$client muc is_joined -jid $room]
                         && ![$client muc IsHidden $room]}]
        if {!$inCall && !$entering && !$shown} { return "" }
        if {$inCall} {
            set phase [expr {[dict get $Rooms($room) state] eq "announced"
                             ? "live" : "joining"}]
        } else {
            set phase [expr {$entering ? "joining" : "idle"}]
        }
        set people {}
        if {[info exists Muji($room)]} {
            set myNick ""
            catch {set myNick [$client muc my_nick -jid $room]}
            dict for {nick info} $Muji($room) {
                if {$nick eq $myNick} continue
                lappend people [$self ParticipantOf $room $nick $info $inCall]
            }
        }
        set count [$self CallSize $room]
        if {$phase eq "idle" && $count == 0 && ![llength $people]} { return "" }

        set x [expr {[info exists StateX($room)] ? $StateX($room) : {}}]
        set st [$self EmptyState $room]
        dict set st phase $phase
        dict set st count $count
        dict set st participants $people
        dict set st warning [dict getdef $x warning ""]
        if {$inCall} {
            set video [dict get $Rooms($room) video]
            dict set st since [dict getdef $x since 0]
            dict set st preview [dict get $Rooms($room) view]
        } elseif {$entering} {
            set video [dict getdef $Calls($room) video 0]
        } else {
            set video 0
        }
        dict set st video $video
        dict set st camera [dict getdef $x camera $video]
        dict set st muted [dict getdef $x muted 0]
        if {$inCall} {
            dict set st screen [dict getdef $x screen 0]
            # The legs share one capture, so one self-view.
            dict for {nick peer} [dict get $Rooms($room) peers] {
                if {![$client calls SharesBeside [dict get $peer sid]]} continue
                set view [$client calls ScreenPreview [dict get $peer sid]]
                if {$view eq ""} continue
                dict set st screen_preview [dict create name $view]
                break
            }
        }
        dict set st unencrypted [info exists Unencrypted($room)]
        return $st
    }

    # One occupant announcing the call (or preparing to). Out of the call,
    # everyone is expected.
    method ParticipantOf {room nick info inCall} {
        set real [$client muc RealJid $room $nick]
        set p [dict create nick $nick \
            jid [if {$real ne ""} {jid bare $real}] \
            joined [expr {![dict get $info preparing]}] \
            video [dict exists [dict get $info contents] video] \
            leg expected reason "" warning "" stream "" audio_muted 0 video_muted 0]
        if {!$inCall} { return $p }
        if {$real eq ""} {
            if {[dict get $Rooms($room) state] eq "announced"} {
                dict set p leg failed
                dict set p reason "the room hides their address"
            }
            return $p
        }
        set sid ""
        if {[dict exists $Rooms($room) peers $nick]} {
            set sid [dict get $Rooms($room) peers $nick sid]
        }
        if {$sid eq ""} {
            if {[info exists LegEnd($room)] && [dict exists $LegEnd($room) $nick]} {
                set p [dict merge $p [dict get $LegEnd($room) $nick]]
            }
            return $p
        }
        dict set p leg connecting
        if {[info exists LegX($sid)]} {
            if {[dict get $LegX($sid) active]} { dict set p leg active }
            dict set p warning [dict get $LegX($sid) warning]
            dict set p stream [dict get $LegX($sid) stream]
            if {[dict getdef $LegX($sid) screen ""] ne ""} { dict set p screen [dict get $LegX($sid) screen] }
            dict set p audio_muted [dict get $LegX($sid) audio_muted]
            dict set p video_muted [dict get $LegX($sid) video_muted]
            set p [dict merge $p [dict get $LegX($sid) security]]
        }
        return $p
    }

    # =========================================================================
    # XEP-0482 invites
    # =========================================================================

    # Someone else's call invite, just stored in $chat, live: say so, so a
    # host can ring. The row is the lasting record; this is the moment.
    # Invites arrive as messages (callinvites.tcl ParseCallInvite), and the
    # answers to them patch those rows (message/callanswers.tcl).
    method OnInvited {chat ts} {
        set at [$client message messagestore inviteAt $chat $ts]
        if {$at eq ""} return
        set call [dict get $at invite]
        $client emit groupcall <Invited> -jid [dict get $call room] \
            -from [dict getdef $call inviter ""] -chat $chat -timestamp $ts \
            -video [dict getdef $call video 0]
    }

    # =========================================================================
    # Helpers
    # =========================================================================

    # Drop our room state and hang up every leg. The presence is the
    # caller's business: leave sends it, the other exits already lost it.
    method Leave {room reason {hangup 1}} {
        set state $Rooms($room)
        # Our presence there stops carrying <muji/> (sent already by leave
        # and GiveUp; here only forgotten, so a later `muc status` or a
        # rejoin after a fresh stream does not say it again).
        $client muc SetPresenceExtension $room $NS {} 0
        tacky::clock after cancel [dict get $state timer]
        dict for {n t} [dict get $state expect] { tacky::clock after cancel $t }
        unset Rooms($room)
        catch {$client HoldActive "muji $room" 0}
        unset -nocomplain LargeWarned($room) AllowClear($room) Unencrypted($room) ClearAsk($room)
        $self DropHeld $room
        if {[dict get $state preview] ne ""} {
            catch {::tacky::media closePreview [dict get $state preview]}
        }
        if {$hangup} {
            dict for {nick peer} [dict get $state peers] {
                set sid [dict get $peer sid]
                if {$sid ne ""} {
                    set Superseded($sid) 1
                    $client calls hangup -sid $sid
                }
            }
        }
        # A hosted call's room is the call's alone: out of the call, out of it.
        # Before anybody asks it who is there, or it would name us.
        if {[info exists Calls($room)] && [$client muc IsKnown $room]} { $client muc leave -jid $room }
        # Others may still be in it.
        $self ForgetLiveness $room gone
        # Still preparing counts: a host showing "joining" waits for it.
        $client emit groupcall <Left> -jid $room -reason $reason {*}[$self ChatArgs $room]
        $client message PatchCallRows $room
        unset -nocomplain Calls($room)
    }

    method EmitChanged {room} {
        $self Size $room
        set st [$self status -jid $room]
        $client emit groupcall <Changed> -jid $room \
            -active [dict get $st active] -count [dict get $st count] \
            -joined [dict get $st joined] {*}[$self ChatArgs $room]
    }

    # -chat and the chat a call belongs to, for an event; nothing when none.
    method ChatArgs {room} {
        set chat [$self ChatOf $room]
        return [expr {$chat eq "" ? {} : [list -chat $chat]}]
    }

    # The chat a call belongs to: a hosted call's own, else the room itself
    # when that is a group chat (an in-room call).
    method ChatOf {room} {
        if {[info exists Calls($room)]} { return [dict get $Calls($room) chat] }
        if {[$client muc is_joined -jid $room] && ![$client muc IsHidden $room]} {
            return $room
        }
        return ""
    }

    # Occupants announcing contents (not merely preparing), us included.
    # Our legs in $room's call with anyone but $nick (who would be one
    # more), for the cap (MAX_PARTICIPANTS).
    method LegCount {room {nick ""}} {
        if {![info exists Rooms($room)]} { return 0 }
        set n 0
        dict for {other peer} [dict get $Rooms($room) peers] {
            if {$other ne $nick && [dict get $peer sid] ne ""} { incr n }
        }
        return $n
    }

    # The call-large <Warning>, once per join, when the call we are in
    # has grown to LARGE_AUDIO people (LARGE_VIDEO with our video).
    method Size {room} {
        if {![info exists Rooms($room)] || [info exists LargeWarned($room)]} return
        if {[dict get $Rooms($room) state] ne "announced"} return
        set n [$self CallSize $room]
        set large [expr {[dict get $Rooms($room) video] ? $LARGE_VIDEO : $LARGE_AUDIO}]
        if {$n < $large} return
        set LargeWarned($room) 1
        $client emit groupcall <Warning> -jid $room -code call-large \
            -reason "$n people in a call where everyone sends to everyone: sound and video may suffer (at most $MAX_PARTICIPANTS)"
    }

    method CallSize {room} {
        if {![info exists Muji($room)]} { return 0 }
        set n 0
        dict for {nick info} $Muji($room) {
            if {![dict get $info preparing]} { incr n }
        }
        return $n
    }

    # The nick whose real JID is $fullJid, "" if nobody's. Occupants of a
    # non-anonymous room carry their full JID, so the match is exact.
    method NickOf {room fullJid} {
        set want [jid norm $fullJid]
        foreach occ [$client muc occupants -jid $room] {
            set j [dict get $occ jid]
            if {$j ne "" && [jid valid $j] && [jid norm $j] eq $want} {
                return [dict get $occ nick]
            }
        }
        return ""
    }

    # media -> payload list, from a <muji> node's contents. Content
    # elements come in the jingle namespace (Dino, Movim) or inherit muji's
    # (the XEP's examples); either is fine. A payload-type without a name,
    # or with an id or clock rate that is not a number, is skipped.
    method ParseContents {muji} {
        set out {}
        xsearch $muji content -script content {
            set d [xsearch $content description -ns $NS_RTP -get node]
            if {$d eq ""} continue
            set media [xsearch $d -get @media]
            if {$media ni {audio video}} continue
            set pts {}
            xsearch $d payload-type -script pt {
                lassign [xsearch $pt -get {@id @name @clockrate @channels}] id name rate ch
                if {![::tacky::xmpp::isint $id] || $name eq ""
                        || ![::tacky::xmpp::isint $rate]} continue
                set entry [dict create id $id name $name clockrate $rate]
                if {[::tacky::xmpp::isint $ch]} { dict set entry channels $ch }
                lappend pts $entry
            }
            dict set out $media $pts
        }
        return $out
    }

    # XEP-0272 §3: the intersection of what everyone in announced, keeping
    # their ids, cut down to what our backend does. With nobody in yet it
    # is ours. Video is announced only if we offer it.
    method AgreedPayloads {room} {
        set mine [::tacky::media payloadTypes]
        set myNick [$client muc my_nick -jid $room]
        set media {audio}
        if {[dict get $Rooms($room) video]} { lappend media video }
        set out {}
        foreach kind $media {
            set ours [expr {[dict exists $mine $kind] ? [dict get $mine $kind] : {}}]
            set agreed {}
            set anyone 0
            dict for {nick info} $Muji($room) {
                if {$nick eq $myNick || [dict get $info preparing]} continue
                if {![dict exists $info contents $kind]} continue
                set theirs [dict get $info contents $kind]
                set agreed [expr {$anyone ? [Intersect $agreed $theirs] : $theirs}]
                set anyone 1
            }
            dict set out $kind [expr {$anyone ? [Intersect $agreed $ours] : $ours}]
        }
        return $out
    }

    # =========================================================================
    # Joining
    # =========================================================================

    # Our <preparing/>, in a room we are in.
    method BeginJoin {room video} {
        if {$video && ![catch {::tacky::media capability sharedCapture} shared] && !$shared} {
            # The camera opens for the first leg; the others receive video
            # and send none (their calls <Warning> says so).
            $client emit groupcall <Warning> -jid $room -reason \
                "this media backend sends the camera to one participant at most"
        }
        set device [$self OwnDevice]
        set Rooms($room) [dict create state preparing video $video mode mesh \
            payloads {} peers {} echoed 0 preview "" view {} expect {} \
            device $device \
            timer [tacky::clock after $ECHO_TIMEOUT_MS [mymethod OnEchoTimeout $room]]]
        if {![info exists Muji($room)]} { set Muji($room) {} }
        # In a call the session stays active for the server (XEP-0352,
        # client HoldActive) until Leave: ejabberd's mod_client_state holds
        # back a newcomer's <muji/> presence while we are inactive, and its
        # session-initiate (an IQ, which flushes nothing) was then refused
        # as from someone not in the call.
        catch {$client HoldActive "muji $room" 1}
        $client muc SetPresenceExtension $room $NS [list [$self PreparingNode $device]]
        if {!$video} return
        # Turned off while the room was entered: it opens with set_video.
        if {[info exists StateX($room)] && ![dict getdef $StateX($room) camera 1]
                && [$client calls NativeBackend]} {
            dict set Rooms($room) viewed 1
            return
        }
        $self OpenPreview $room
    }

    # The self-view, held from joining to leaving. A camera that will not
    # open is a warning; the call goes on without it.
    method OpenPreview {room} {
        if {[catch {::tacky::media capability preview} has] || !$has} return
        set name "groupcall:$client:$room"
        set cam ""
        catch {set cam [[$client cget -owner] video get_preferred_camera]}
        dict set Rooms($room) preview $name
        dict set Rooms($room) viewed 1
        # -emit and -room are for the remote backend, which tells the page
        # (calls <MediaPreviewOpen>) under the call's room.
        if {[catch {::tacky::media openPreview $name \
                -command [mymethod OnPreviewEvent $room $name] -device-id $cam \
                -emit [list $client emit calls] -room $room} err]} {
            if {[info exists Rooms($room)]} { dict set Rooms($room) preview "" }
            $client emit groupcall <Warning> -jid $room -reason "camera: $err"
        }
    }

    # The self-view as the camera is, where the backend is this process's
    # own: closed with our camera off, or it would hold the device open, and
    # opened again with it. An app or a page shows and hides its own.
    method ViewFollows {room} {
        if {![info exists Rooms($room)] || ![$client calls NativeBackend]} return
        set on [dict getdef $StateX($room) camera [dict get $Rooms($room) video]]
        set name [dict get $Rooms($room) preview]
        if {!$on && $name ne ""} {
            catch {::tacky::media closePreview $name}
            dict set Rooms($room) preview ""
            dict set Rooms($room) view {}
        } elseif {$on && $name eq "" && [dict getdef $Rooms($room) viewed 0]} {
            $self OpenPreview $room
        }
    }

    method OnPreviewEvent {room name ev} {
        if {![info exists Rooms($room)] || [dict get $Rooms($room) preview] ne $name} return
        switch -- [dict get $ev type] {
            videoChannel {
                set view [dict filter [dict get $ev channel] key name id]
                dict set Rooms($room) view $view
                set flags {}
                dict for {key value} $view { lappend flags -$key $value }
                $client emit groupcall <VideoPreview> -jid $room \
                    {*}[$self ChatArgs $room] {*}$flags
            }
            deviceFallback {
                $client emit groupcall <Warning> -jid $room \
                    -reason "camera device unavailable, using default"
            }
            error {
                if {![dict exists $ev fatal] || ![dict get $ev fatal]} return
                dict set Rooms($room) preview ""
                catch {::tacky::media closePreview $name}
                $client emit groupcall <Warning> -jid $room \
                    -reason "camera: [dict get $ev reason]"
            }
        }
    }

    # =========================================================================
    # Hosted calls
    # =========================================================================

    # A hosted call's room, made and configured for $spec: on the chat's
    # own service first, since everyone in the chat can reach it; ours when
    # that refuses us, or for a 1:1 chat.
    method Create {spec} {
        set chat [dict get $spec chat]
        if {[$client muc is_joined -jid $chat] && ![$client muc IsHidden $chat]} {
            $self CreateOn $spec [jid domain $chat] chat
        } else {
            $client muc FindService -command [mymethod OnOwnService $spec ""]
        }
    }

    method CreateOn {spec service where} {
        set room "[RandomHex 6]@$service"
        $client muc CreateRoom -jid $room -nick [dict get $spec nick] \
            -config $ROOM_CONFIG \
            -command [mymethod OnCreated $spec] \
            -onerror [mymethod OnCreateFailed $spec $service $where]
    }

    # The chat's service would not have us: ours, if that is another one.
    method OnCreateFailed {spec service where reason} {
        if {![$self StartWanted $spec]} return
        if {$where eq "chat"} {
            $client muc FindService -command [mymethod OnOwnService $spec $service]
            return
        }
        $self StartFailed $spec "no room for the call: $reason"
    }

    method OnOwnService {spec tried service} {
        if {![$self StartWanted $spec]} return
        if {$service eq "" || $service eq $tried} {
            $self StartFailed $spec "no group chat service to hold the call"
            return
        }
        $self CreateOn $spec $service own
    }

    # A start is under way from `start`'s return until the call's room is
    # made (OnCreated), a call going already is joined (StartAsked), or it
    # failed; what answers in between goes on only while it is still wanted:
    # leave, or another call (LeaveAll), may have dropped it. Without that a
    # call answered meanwhile got a second one beside it, on the same
    # microphone (since 1.5.0-rc2).
    method StartWanted {spec} {
        set chat [dict get $spec chat]
        expr {[info exists Starting($chat)] && $Starting($chat) eq [dict get $spec id]}
    }

    method DropStart {chat reason} {
        if {![info exists Starting($chat)]} return
        unset Starting($chat)
        jlog inform "groupcall: $chat: the call being started is given up: $reason"
        $client emit groupcall <StartFailed> -chat $chat -reason $reason
    }

    method DropStarts {reason} {
        foreach chat [array names Starting] { $self DropStart $chat $reason }
    }

    method StartFailed {spec reason} {
        if {![$self StartWanted $spec]} return
        unset Starting([dict get $spec chat])
        jlog warn "groupcall: [dict get $spec chat]: $reason"
        $client emit groupcall <StartFailed> -chat [dict get $spec chat] -reason $reason
    }

    # The room is up and ours: let the chat in, take our place, tell the chat.
    method OnCreated {spec room} {
        if {![$self StartWanted $spec]} {
            # Dropped meanwhile: the room goes with us, nobody was told of it.
            $client muc leave -jid $room
            return
        }
        set chat [dict get $spec chat]
        unset Starting($chat)
        set id [dict get $spec id]
        set Calls($room) [dict create chat $chat id $id ours 1 met 0 admitted {} \
            video [dict get $spec video]]
        if {[dict getdef $spec allow_clear 0]} { set AllowClear($room) 1 }
        $client emit groupcall <Started> -jid $room -chat $chat
        $self AdmitChat $room
        $self BeginJoin $room [dict get $spec video]
        $self SendToChat $chat [$self InviteNode $room $id [dict get $spec video]] "" $room
    }

    # =========================================================================
    # Whether a hosted call is still going
    # =========================================================================

    # A hosted call's room is gone once empty, so a disco#info on it says
    # whether anyone is in the call. Live($room) is the last answer; Gen
    # counts how often it was forgotten, so an answer to a question asked
    # before someone went in or out is stale and asked again.

    # 1 or 0 as the room last said, "" while unknown -- and then it is
    # asked, and the call's rows re-sent once it answers. A call we are in
    # is live.
    #
    # Only a hosted call's room says anything by being there: a group chat
    # (an in-room call, Movim's) answers disco#info whether or not anyone is
    # in its call. So a room is believed live only when it is on a service
    # the chat could have put it on (MayAsk) and its disco#info shows a
    # hosted call's shape (HostedShape); any other answer marks it
    # NotHosted, and its rows' `live` stays absent. An in-room call we are
    # in the room of reads from the room's presence (CallSize).
    method Liveness {room {chat ""}} {
        if {[set way [$self Way $room]] ne ""} { return [{*}$way Liveness $room $chat] }
        set room [jid norm $room]
        if {[info exists Rooms($room)]} { return 1 }
        if {[$client muc is_joined -jid $room] && ![$client muc IsHidden $room]} {
            return [expr {[$self CallSize $room] > 0}]
        }
        if {[info exists Live($room)]} { return $Live($room) }
        if {[info exists NotHosted($room)]} { return "" }
        if {$chat ne "" && ![$self MayAsk $chat $room]} { return "" }
        # A question an archived row raised stays held until the sync
        # settles (OnSettled), however often the row is read meanwhile; a
        # live invite during a sync is asked about at once.
        if {[info exists HeldAsk($room)]
                && ![catch {$client message Quiet $chat} quiet] && $quiet} {
            return ""
        }
        if {![catch {$client message HoldsForArchived $chat} hold] && $hold} {
            set HeldAsk($room) $chat
            return ""
        }
        $self AskRoom $room
        return ""
    }

    # A sync settled: the rooms asked about while it ran are asked now,
    # unless an answer or a call of ours came meanwhile. A chat-less ask
    # waits only for the account's sync.
    method OnSettled {args} {
        foreach {room chat} [array get HeldAsk] {
            if {![catch {$client message Quiet $chat} quiet] && $quiet} continue
            unset HeldAsk($room)
            if {[info exists Live($room)] || [info exists NotHosted($room)]
                    || [info exists Rooms($room)]} continue
            $self AskRoom $room
        }
    }

    # Whether $room is on a service a hosted call for $chat would be made
    # on: a group chat's own service, a service of the contact's domain for
    # a 1:1 chat, or one of our own domain's. A call invite naming any other
    # room is someone's word we do not act on (start never follows it) and
    # do not reveal ourselves to (no disco#info goes there).
    method MayAsk {chat room} {
        if {[catch {ChatBare $chat} bare] || ![jid valid $room]} { return 0 }
        set rd [string tolower [jid domain $room]]
        set mine [string tolower [jid domain [$client cget -jid]]]
        set domains [list $mine]
        if {[string match {*\?join} $chat]} {
            lappend allowed [string tolower [jid domain $bare]]
        } else {
            lappend domains [string tolower [jid domain $bare]]
        }
        lappend allowed {*}$domains
        if {$rd in $allowed} { return 1 }
        foreach d $domains {
            if {[string match *.$d $rd]} { return 1 }
        }
        return 0
    }

    # A hosted call's room, by its disco#info features: temporary (gone once
    # empty), members-only and showing real JIDs, the room `start` makes
    # and Dino makes.
    proc HostedShape {features} {
        expr {"muc_temporary" in $features && "muc_membersonly" in $features
              && "muc_nonanonymous" in $features && "muc_persistent" ni $features}
    }

    # Someone went in ($what `in`) or out (`gone`) of the call in $room.
    method ForgetLiveness {room {what in}} {
        set room [jid norm $room]
        unset -nocomplain Live($room)
        incr Gen($room)
        if {$what eq "gone"} { set Doubt($room) 1 }
    }

    # A room that still answered after someone left it, asked once more: the
    # chat hears of the leave in one room while it is on its way to another,
    # and the last one's could still be missing there. Nobody would say so
    # again. Not when somebody went in or out since (that asks by itself).
    method AskAgain {room gen} {
        if {[info exists Rooms($room)] || $gen != $Gen($room)
                || ![info exists Live($room)] || !$Live($room)} return
        $self AskRoom $room
    }

    # Ask $room, then call $cmd with the answer: 1, 0, or "" for an answer
    # that says neither (anything but a result, item-not-found or gone).
    # Questions in flight are shared. $tries: how often this question went
    # unanswered already (OnRoomInfo).
    method AskRoom {room {cmd ""} {tries 0}} {
        set inFlight [info exists Asking($room)]
        lappend Asking($room)
        if {$cmd ne ""} { lappend Asking($room) $cmd }
        if {$inFlight} return
        if {![$client iq IsLive]} {
            tacky::clock after idle [mymethod OnRoomInfo $room "" $tries ""]
            return
        }
        set gen [expr {[info exists Gen($room)] ? $Gen($room) : 0}]
        $client iq request -type get -to $room -timeout $ASK_TIMEOUT_MS \
            -payload [j query -ns http://jabber.org/protocol/disco#info] \
            -command [mymethod OnRoomInfo $room $gen $tries]
    }

    method OnRoomInfo {room gen tries stanza} {
        if {![info exists Asking($room)]} return
        set live ""
        set cond ""
        if {$stanza ne "" && [xsearch $stanza -get @type] eq "result"} {
            set features [xsearch $stanza query -ns http://jabber.org/protocol/disco#info feature -gather @var]
            set live [expr {[HostedShape $features] ? 1 : "room"}]
        } elseif {$stanza ne ""} {
            set cond [dict get [stanza_error $stanza] condition]
            if {$cond in {item-not-found gone}} { set live 0 }
        }
        set waiters $Asking($room)
        unset Asking($room)
        # No answer within ASK_TIMEOUT_MS (the iq module's timeout answers
        # remote-server-timeout): ask again at once, so the rows and the
        # waiters get the room's word instead of waiting on a lost
        # question. Servers do lose them: ejabberd leaves unanswered a
        # disco#info that reaches a temporary room while the last
        # occupant's leave is tearing it down, which is when everyone
        # leaving a call asks; under the iq's one-minute default the call's
        # rows read unknown, and `start` waited, that long.
        if {$cond eq "remote-server-timeout" && $tries < $ASK_RETRIES} {
            incr tries
            $self AskRoom $room "" $tries
            foreach cmd $waiters { $self AskRoom $room $cmd $tries }
            return
        }
        set now [expr {[info exists Gen($room)] ? $Gen($room) : 0}]
        if {$live ne "" && $gen ne "" && $gen != $now} {
            $self AskRoom $room
            foreach cmd $waiters { $self AskRoom $room $cmd }
            return
        }
        if {$live eq "room"} {
            # A group chat, or a room someone keeps: no call's liveness.
            set NotHosted($room) 1
            set live ""
        }
        if {$live ne ""} {
            set was [if {[info exists Live($room)]} {string cat $Live($room)}]
            set Live($room) $live
            if {[info exists Doubt($room)]} {
                unset Doubt($room)
                if {$live} { tacky::clock after $RECHECK_MS [mymethod AskAgain $room $now] }
            }
            if {$was ne $live} { $client message PatchCallRows $room }
        }
        foreach cmd $waiters { {*}$cmd $live }
    }

    # start, once the chat's newest call's room has answered.
    method StartAsked {spec stored ts live} {
        if {![$self StartWanted $spec]} return
        if {$live eq "1"} {
            if {[catch {$self join -chat $stored -message_id [$client message messagestore idAt $stored $ts] \
                    -video [dict get $spec video] -allow_clear [dict getdef $spec allow_clear 0]} err]} {
                $self StartFailed $spec $err
            }
            unset -nocomplain Starting([dict get $spec chat])
        } else {
            $self Create $spec
        }
    }

    method OnHostedJoined {room video result} {
        # A later join of the same room stands, and has its own answer.
        if {[dict getdef $result error ""] eq "superseded"} return
        if {![info exists Calls($room)]} {
            # Left while we were getting in.
            if {![dict exists $result error]} { $client muc leave -jid $room }
            return
        }
        set reason ""
        if {[dict exists $result error]} {
            set reason [switch -- [dict get $result error] {
                registration-required { format "you are not on this call's guest list" }
                item-not-found        { format "the call has ended" }
                forbidden             { format "you are not allowed into this call" }
                default               { format "cannot enter the call: [dict get $result error]" }
            }]
        } elseif {[dict get $result created]} {
            # A fresh room: the call's had gone.
            $client muc leave -jid $room
            set reason "the call has ended"
        }
        if {$reason ne ""} {
            $client emit groupcall <Left> -jid $room -reason $reason \
                {*}[$self ChatArgs $room]
            # A room that refused us (a MUC join error, such as a MUX voice
            # channel's feature-not-implemented): the join failed to start,
            # said as `start`'s failures are, for a host that waits on it.
            if {[dict exists $result error]} {
                set chat [dict get $Calls($room) chat]
                $client emit groupcall <StartFailed> \
                    -chat [if {$chat eq ""} {string cat $room} else {string cat $chat}] -reason $reason
            }
            unset Calls($room)
            if {$reason eq "the call has ended"} {
                set Live($room) 0
                $client message SettleCall $room ended
                $client message PatchCallRows $room
            }
            return
        }
        # Settled before our <accept> echoes back, which would otherwise
        # read as another device of ours answering.
        $client message SettleCall $room joined
        set id [dict get $Calls($room) id]
        if {$id ne ""} {
            $self SendToChat [dict get $Calls($room) chat] \
                [j accept -ns $NS_INVITES -id $id] "" $room \
                [dict getdef $Calls($room) clear 0]
        }
        # The camera may have been asked for meanwhile (set_video).
        $self BeginJoin $room [dict get $Calls($room) video]
    }

    # Tell the chat we are out: <retract> for a call of ours nobody came to,
    # which takes the invite back, else <left>.
    method Farewell {room} {
        if {![info exists Calls($room)]} return
        set call $Calls($room)
        if {[dict get $call id] eq ""} return
        set tag [expr {[dict get $call ours] && ![dict get $call met] ? "retract" : "left"}]
        $self SendToChat [dict get $call chat] \
            [j $tag -ns $NS_INVITES -id [dict get $call id]] "" $room \
            [dict getdef $call clear 0]
    }

    method Met {room} {
        if {[info exists Calls($room)]} { dict set Calls($room) met 1 }
    }

    # A message carrying $node to a chat: to the room for a group chat we
    # are in, else to the contact (type chat). A group chat echoes it back
    # to us; a 1:1 one does not, so an invite of ours there is stored here
    # (message StoreOwnInvite), where the next start looks for it. $room is
    # the call's, for a <Warning> when the message is withheld (see the
    # header, "Sealed invites"). $clear 1: an answer to an invite that came
    # in the clear, sent in the clear (InviteClear).
    method SendToChat {chat node {msgType ""} {room ""} {clear 0} {allowClear ""} {waited 0}} {
        if {$chat eq ""} return
        if {$msgType eq ""} {
            # A group chat of ours we are (re-)entering just now: never a
            # type chat message to the room's bare JID (a room refuses it,
            # MongooseIM with not-acceptable "private messages to the
            # conference"); waited for, JOIN_WAIT_MS at most, then sent
            # as a groupchat.
            if {[$client muc IsKnown $chat] && ![$client muc IsHidden $chat]
                    && ![$client muc is_joined -jid $chat]} {
                if {$waited < $JOIN_WAIT_MS} {
                    tacky::clock after $JOIN_POLL_MS [mymethod SendToChat $chat $node "" \
                        $room $clear $allowClear [expr {$waited + $JOIN_POLL_MS}]]
                    return
                }
                set msgType groupchat
            } else {
                set msgType [expr {[$client muc is_joined -jid $chat]
                                && ![$client muc IsHidden $chat] ? "groupchat" : "chat"}]
            }
        }
        if {$allowClear eq ""} { set allowClear [$self AllowsClear $room] }
        $self Deliver $chat $node $msgType $room 0 $clear $allowClear
    }

    # Whether the call invite a join answers (the row at $ts in $chat, else
    # the rows of $chat or its room?join carrying invite $id) came in the
    # clear (message.tcl marks it `clear`): its accept and left go the same
    # way (see the header, "Sealed invites").
    method InviteClear {chat id ts} {
        if {$chat eq ""} { return 0 }
        set ms [list $client message messagestore]
        if {$ts ne ""} {
            set at [{*}$ms inviteAt $chat $ts]
            return [expr {$at ne "" && [dict getdef [dict get $at invite] clear 0]}]
        }
        if {$id eq ""} { return 0 }
        set bare [ChatBare $chat]
        foreach key [list $bare?join $bare] {
            foreach row [{*}$ms invitesById $key $id] {
                set at [{*}$ms inviteAt $key [lindex $row 0]]
                if {$at ne "" && [dict getdef [dict get $at invite] clear 0]} { return 1 }
            }
        }
        return 0
    }

    # SendToChat's message, sealed in an OMEMO chat (Seal), tried again
    # while its keys are fetched; withheld, never sent in the clear, when
    # it cannot be sealed.
    method Deliver {chat node msgType room tries {clear 0} {allowClear 0}} {
        set tag [dict get $node tag]
        $self Post $chat [list $node] $msgType [dict create id [RandomHex 8] \
            clear $clear ring [expr {$tag eq "invite"}] outer {} \
            withheld [mymethod Withheld $room $node] \
            allow_clear $allowClear unsealed [mymethod SentClear $room $node] \
            store [expr {$msgType eq "chat" && $tag eq "invite"}] \
            call [if {$tag eq "invite" && [info exists Rooms($room)]} {string cat $room}]] $tries
    }

    # A call message carrying $nodes to $chat ($msgType chat or groupchat),
    # the way Deliver sends one (see the header, "Sealed invites"): sealed
    # in an OMEMO 2 envelope when Seal says so, in the clear when it says
    # clear or $spec's `clear` is 1, tried again while its keys are fetched
    # (SEAL_RETRY_MS, SEAL_TRIES), else withheld, never in the clear --
    # unless $spec's allow_clear is 1 (the user allowed it, Unencrypted
    # calls): then it goes in the clear and its `unsealed` command (given
    # the reason) says so. $spec:
    # id (the message's), ring (XEP-0384's fallback body beside the
    # ciphertext), outer (children beside the $nodes or the ciphertext
    # both, e.g. an origin-id), withheld (a command prefix given the reason),
    # store (message StoreOwnInvite for our 1:1 invite), call (our call an
    # invite is to: over before the invite could go, it does not go), asked
    # (Post's own: the tries spent waiting for the room's mode, which are
    # none of its keys', issue #170). Also meetings.tcl's
    # (XEP-0483 invitations and answers).
    #
    # Into a room that takes nothing in the clear (a MUX channel, an
    # encrypted lobby, a lobby that has not said its mode yet: message
    # sealing mustEncrypt) only what such a room lets pass goes unsealed (mux-0
    # §6.1 item 6: a call's invitation and its answers, RingsAlone).
    # Anything else -- a meeting's invitation or answer, with its address
    # and words -- is sealed or withheld there whatever $spec's clear and
    # allow_clear say (since 1.5.0-rc1).
    method Post {chat nodes msgType spec {tries 0}} {
        if {[dict getdef $spec call ""] ne "" && ![info exists Rooms([dict get $spec call])]} {
            jlog inform "groupcall: an invite to $chat not sent: the call is over"
            return
        }
        set key [if {$msgType eq "groupchat"} {string cat "$chat?join"} else {string cat $chat}]
        set allow [dict getdef $spec allow_clear 0]
        set sealOnly [expr {$msgType eq "groupchat" && ![RingsAlone $nodes] && [$self TakesNoClear $key]}]
        # A chat set to OpenPGP takes nothing in the clear either, a call's
        # invitation and the answer to one that came so with the rest.
        if {[$client has message] && [$client message OpenpgpChosen $key]} { set sealOnly 1 }
        if {$sealOnly} { set allow 0 }
        if {[dict get $spec clear] && !$sealOnly} {
            set how clear
        } elseif {[catch {$self Seal $key} how]} {
            if {!$allow} {
                {*}[dict get $spec withheld] $how
                return
            }
            {*}[dict get $spec unsealed] $how
            set how clear
        }
        if {$how eq "clear" && $sealOnly} {
            {*}[dict get $spec withheld] "$chat is end-to-end encrypted: not sent without encryption"
            return
        }
        set enc ""
        if {$how eq "seal"} {
            # Inside the envelope every element names its namespace
            # (XEP-0420): one written without, a fallback <body/>, is the
            # stanza's, jabber:client.
            set sealedNodes [lmap n $nodes {
                if {[dict get $n ns] eq ""} { dict set n ns jabber:client }
                set n
            }]
            try {
                set enc [{*}[$client message Sealer $key] encrypt_envelope $key $sealedNodes]
            } trap TACKY_OMEMO_NOT_READY {} {
                set how wait
            } trap TACKY_OMEMO_TERMINAL {err} {
                if {!$allow} {
                    {*}[dict get $spec withheld] [Unreadable $key $err]
                    return
                }
                {*}[dict get $spec unsealed] [Unreadable $key $err]
                set how clear
            }
        }
        set modeless [expr {$how eq "wait" && !$allow && [$self ModeUnsaid $key]}]
        if {$modeless} {
            if {[dict getdef $spec asked 0] >= $MODE_TRIES} {
                {*}[dict get $spec withheld] "[ChatBare $key] does not say whether it is encrypted"
                return
            }
            dict incr spec asked
        } elseif {$how eq "wait"} {
            if {$tries >= $SEAL_TRIES} {
                if {!$allow} {
                    {*}[dict get $spec withheld] [Unreadable $key "its OMEMO keys did not come"]
                    return
                }
                {*}[dict get $spec unsealed] [Unreadable $key "its OMEMO keys did not come"]
                set how clear
            }
        }
        if {$how eq "wait"} {
            # Back in a room whose join's answer is slow: not counted (muc
            # RejoinAsks).
            if {!$modeless && ([catch {$client muc RejoinAsks $chat} once] || !$once)} { incr tries }
            tacky::clock after $SEAL_RETRY_MS [mymethod Post $chat $nodes $msgType $spec $tries]
            return
        }
        set id [dict get $spec id]
        set outer [dict get $spec outer]
        set plain [j message -to $chat -type $msgType -id $id {
            foreach n $nodes { j #as-is $n }
            foreach n $outer { j #as-is $n }
            j store -ns urn:xmpp:hints
        }]
        if {$enc eq ""} {
            $client write $plain
        } else {
            # XEP-0420 section 9: only the server's elements beside the
            # envelope; XEP-0380's marker names OMEMO 2, and the <store/>
            # hint keeps a bodiless message in the archive and offline.
            # An invite is what rings: it carries XEP-0384's fallback body
            # beside the ciphertext as any OMEMO message does, so a push
            # service that tells a message from a sealed signal by a
            # body (anotherim-server's mod_apush since sealed signals,
            # Prosody's cloud_notify) wakes the peer's phone for it; our
            # reader never shows it (omemo.tcl SynthesisePlain takes the
            # envelope). The answers -- accept, reject, left, retract --
            # are signals and stay bodiless.
            set ring [dict get $spec ring]
            $client write [j message -to $chat -type $msgType -id $id {
                j #as-is $enc
                if {$ring} { j body -body [$client message SealedFallback $enc] }
                j #as-is [$client message SealedMarker $enc]
                foreach n $outer { j #as-is $n }
                j store -ns urn:xmpp:hints
            }]
        }
        if {[dict get $spec store]} {
            $client message StoreOwnInvite $chat $plain
        }
    }

    # Whether $nodes are a call's invitation or answers and nothing else:
    # XEP-0482's elements naming a Muji room or nothing, which ring and
    # say no words. One that carries an address or a meeting (XEP-0483's
    # <external/>, <meeting/>) or stands beside a body or a link is
    # content.
    proc RingsAlone {nodes} {
        foreach n $nodes {
            if {[dict getdef $n ns ""] ni {urn:xmpp:call-invites:0 urn:xmpp:call-message:1}} { return 0 }
            foreach k [dict getdef $n children {}] {
                if {[dict get $k tag] ni {muji jingle}} { return 0 }
            }
        }
        return 1
    }

    # Whether $key is a room that has not said yet whether it is encrypted
    # (chat_state's mode_pending).
    method ModeUnsaid {key} {
        if {![string match {*\?join} $key] || ![$client has omemo]} { return 0 }
        expr {![catch {dict get [$client omemo ChatState $key] reason} reason] && $reason eq "mode_pending"}
    }

    # Whether nothing with content goes to $key's chat in the clear
    # (message sealing mustEncrypt). An error is no permission.
    method TakesNoClear {key} {
        if {![$client has message]} { return 0 }
        expr {[catch {$client message MustEncrypt $key} m] || $m}
    }

    # How a call message to $key (a contact's bare JID, room?join for a
    # group chat) goes: clear (OMEMO off for the chat, or a contact with no
    # OMEMO at all), seal (inside an OMEMO 2 envelope), wait (its keys are
    # being fetched); or raise {TACKY GROUPCALL ENCRYPTED} when nothing of
    # the chat's can read it sealed.
    method Seal {key} {
        if {![$client has omemo] && !([$client has message] && [$client message CanSeal $key])} { return clear }
        # An error is no "off".
        set sealer [$client message Sealer $key]
        if {![catch {{*}$sealer IsEnabled $key} on] && !$on} { return clear }
        set why [{*}$sealer envelope_check $key]
        if {$why eq ""} { return seal }
        lassign $why code msg
        if {[lindex $code 0] eq "TACKY_OMEMO_NOT_READY"} { return wait }
        if {![catch {{*}$sealer DefaultPlaintext $key} plain] && $plain} { return clear }
        return -code error -errorcode {TACKY GROUPCALL ENCRYPTED} [Unreadable $key $msg]
    }

    # The key Seal and Deliver take for a chat `start` names.
    method SealKey {chat} {
        if {[$client muc is_joined -jid $chat] && ![$client muc IsHidden $chat]} {
            string cat "$chat?join"
        } else {
            string cat $chat
        }
    }

    # A contact's call whose legs we can tell would go unencrypted (this
    # build has no OMEMO, or the contact shows no OMEMO device at all) is
    # refused unless the user allowed it (Unencrypted calls): the host
    # asks, and passes -allow_clear 1. A group chat's members are not
    # judged here; their legs are, one by one, as they come.
    method RefuseClearLeg {chat} {
        if {$chat eq "" || ![jid valid $chat]} return
        set chat [jid norm [jid bare $chat]]
        if {[$client muc IsKnown $chat] || [$client muc is_joined -jid $chat]} return
        if {[$client has omemo]} {
            if {[catch {$client omemo PeerSupport $chat} sup] || $sup ne "no"} return
        }
        return -code error -errorcode {TACKY GROUPCALL ENCRYPTED} \
            "the contact's client cannot encrypt a call, and it does not go unencrypted unless you allow it"
    }

    # Words a host can show for a call message that cannot go sealed.
    proc Unreadable {key why} {
        if {[string match {*\?join} $key]} {
            set who "no member of [ChatBare $key] can receive an encrypted call invite"
        } else {
            set who "the contact's client cannot receive an encrypted call invite"
        }
        return "$who, and it is not sent in the clear ($why)"
    }

    # Whether the user let $room's call go unencrypted (-allow_clear 1 on
    # its start, invite or join): calls asks it for a leg whose participant
    # announced an OMEMO device and sent its fingerprint unsealed (Dino 0.5
    # with no session with ours).
    # With $sid (calls' leg), a refusal is remembered for OnLegEnded's
    # <Warning> code unsealed.
    method AllowsClear {room {sid ""}} {
        set ok [expr {$room ne "" && [jid valid $room]
                      && [info exists AllowClear([jid norm [jid bare $room]])]}]
        if {!$ok && $sid ne ""} { set RefusedClear($sid) 1 }
        return $ok
    }

    # The user allowed $room's call to go unencrypted while in it (join
    # -allow_clear 1 after a <Warning> code unsealed): from now on, and
    # every leg refused for an unsealed fingerprint is dialled again.
    method AllowClearNow {room} {
        set AllowClear($room) 1
        if {![info exists ClearAsk($room)]} return
        set nicks [dict keys $ClearAsk($room)]
        unset ClearAsk($room)
        if {![info exists Rooms($room)] || ![info exists Muji($room)]
                || [dict get $Rooms($room) state] ne "announced"} return
        foreach nick $nicks {
            if {![dict exists $Rooms($room) peers $nick]
                    || [dict get $Rooms($room) peers $nick sid] ne ""
                    || ![dict exists $Muji($room) $nick]
                    || [dict get $Muji($room) $nick preparing]} continue
            set real [dict get $Rooms($room) peers $nick jid]
            if {$real eq ""} continue
            dict set Rooms($room) peers $nick tries 0
            $self Dial $room $nick $real
        }
    }

    # A call message sent in the clear because the user allowed it: the
    # call is marked unencrypted and a <Warning> code `unencrypted` says
    # what went so.
    method SentClear {room node why} {
        jlog inform "groupcall: <[dict get $node tag]/> sent in the clear, as allowed: $why"
        $self MarkUnencrypted $room "the call's <[dict get $node tag]/> went unencrypted: $why"
    }

    # $room's call has something unencrypted the user allowed: <State>'s
    # `unencrypted`, and a <Warning> code unencrypted (each new reason).
    method MarkUnencrypted {room why} {
        if {$room eq ""} return
        set room [jid norm [jid bare $room]]
        set Unencrypted($room) 1
        $client emit groupcall <Warning> -jid $room -code unencrypted -reason $why
        $self Touch $room
    }

    # A call message that could not go sealed: not sent, and said so.
    method Withheld {room node why} {
        jlog warn "groupcall: <[dict get $node tag]/> withheld: $why"
        if {$room ne ""} {
            $client emit groupcall <Warning> -jid $room -reason $why \
                {*}[if {[dict get $node tag] eq "invite"} {list -code invite-withheld}]
        }
    }

    # id is what accept/reject/left/retract refer to, and Dino drops an
    # invite without one; video says what we joined with; multi, that this
    # is a group call.
    method InviteNode {room id {video ""}} {
        if {$video eq ""} {
            set video [expr {[info exists Rooms($room)] && [dict get $Rooms($room) video]}]
        }
        set room [jid norm $room]
        return [j invite -ns $NS_INVITES -id $id \
            -video [expr {$video ? "true" : "false"}] -multi true {
            j muji -ns $NS -room $room
        }]
    }

    # Everyone in the call's chat, let into its room (see the header,
    # "Admission"): a group chat's occupants whose real JIDs show,
    # and its member lists when we may read them; a 1:1 chat's contact.
    method AdmitChat {room} {
        set chat [dict get $Calls($room) chat]
        if {$chat eq ""} return
        if {![$client muc is_joined -jid $chat]} {
            $self Admit $room [list $chat]
            return
        }
        set jids {}
        foreach occ [$client muc occupants -jid $chat] {
            set j [dict get $occ jid]
            if {$j ne "" && [jid valid $j]} { lappend jids [jid bare $j] }
        }
        $self Admit $room $jids
        $client muc members -jid $chat \
            -command [mymethod OnChatMembers $room] -onerror {apply {{args} {}}}
    }

    method OnChatMembers {room items} {
        set jids {}
        foreach item $items {
            if {[dict exists $item jid] && [dict get $item jid] ne ""} {
                lappend jids [dict get $item jid]
            }
        }
        $self Admit $room $jids
    }

    method Admit {room jids} {
        if {![info exists Calls($room)]} return
        set me [$client bare]
        set as [$self AdmitAs $room]
        foreach bare $jids {
            if {![jid valid $bare]} continue
            set bare [jid norm [jid bare $bare]]
            if {$bare eq $me || $bare in [dict get $Calls($room) admitted]} continue
            dict lappend Calls($room) admitted $bare
            $client muc affiliation -jid $room -target $bare -affiliation $as \
                -onerror [mymethod OnAdmitRefused $room $bare]
        }
    }

    # The affiliation we let someone into $room's call with: admin from its
    # owner, so they too can admit late arrivals; member from anyone else,
    # an admin granting no more (the header, "Admission").
    method AdmitAs {room} {
        expr {[$client muc my_affiliation -jid $room] eq "owner" ? "admin" : "member"}
    }

    method OnAdmitRefused {room bare text} {
        jlog debug "groupcall: $room: $bare not admitted: $text"
        if {[info exists Calls($room)]} {
            set adm [dict get $Calls($room) admitted]
            set at [lsearch -exact $adm $bare]
            if {$at >= 0} { dict set Calls($room) admitted [lreplace $adm $at $at] }
        }
    }

    # Someone entering a chat whose hosted call we are in is let into its
    # room, so a late arrival can still come to the call -- while our
    # affiliation there lets us: owner or admin, which every participant
    # the starter admitted is, so it holds after the starter has left.
    method OnChatPresence {args} {
        set chat [jid norm [dict get $args -jid]]
        set occ [dict get $args -occupant]
        if {![dict exists $occ jid] || [dict get $occ jid] eq ""
                || ![jid valid [dict get $occ jid]]} return
        foreach room [array names Calls] {
            if {[dict get $Calls($room) chat] ne $chat} continue
            if {![info exists Rooms($room)]} continue
            if {[$client muc my_affiliation -jid $room] ni {owner admin}} continue
            $self Admit $room [list [jid bare [dict get $occ jid]]]
        }
    }

    # $device: our OMEMO device to announce beside it, "" for none (Sealed
    # legs).
    proc DeviceAttr {device} { expr {$device eq "" ? {} : [list -device $device]} }
    method PreparingNode {{device ""}} {
        return [j muji -ns $NS {*}[DeviceAttr $device] {
            j preparing
            if {$device ne ""} { j device -ns $NS_OMEMO_DTLS -id $device }
        }]
    }

    # <muji> with one <content> per media, in the jingle namespace so Dino
    # reads it (Movim does the same). The content name is the media name,
    # which is also the leg's m-line label (tacky_calls MID / VIDEO_MID):
    # XEP-0272 §3 matches session contents to conference ones by name.
    method ContentsNode {payloads {device ""}} {
        return [j muji -ns $NS {*}[DeviceAttr $device] {
            dict for {media pts} $payloads {
                j content -ns $NS_JINGLE -creator initiator -name $media {
                    j description -ns $NS_RTP -media $media {
                        foreach pt $pts {
                            set attrs [list -id [dict get $pt id] \
                                -name [dict get $pt name] \
                                -clockrate [dict get $pt clockrate]]
                            if {[dict exists $pt channels]} {
                                lappend attrs -channels [dict get $pt channels]
                            }
                            j payload-type {*}$attrs
                        }
                    }
                }
            }
            if {$device ne ""} { j device -ns $NS_OMEMO_DTLS -id $device }
        }]
    }

    # Entries of $keep whose codec (name, clock rate, channels) $other also
    # lists; $keep's ids survive.
    proc Intersect {keep other} {
        set keys {}
        foreach pt $other { lappend keys [CodecKey $pt] }
        set out {}
        foreach pt $keep {
            if {[CodecKey $pt] in $keys} { lappend out $pt }
        }
        return $out
    }

    proc CodecKey {pt} {
        set ch [expr {[dict exists $pt channels] ? [dict get $pt channels] : 1}]
        return [list [string tolower [dict get $pt name]] \
            [dict get $pt clockrate] $ch]
    }

    proc RandomHex {bytes} {
        binary scan [tacky::omemo::random $bytes] H* hex
        return $hex
    }

    # A chat as the calls name it: bare, without ?join.
    proc ChatBare {chat} {
        set chat [regsub {\?join$} $chat {}]
        if {![jid valid $chat]} { error "\"$chat\" is not a chat" }
        return [jid norm [jid bare $chat]]
    }
}
