# https://ns.another.im/matrix-rtc/0 — MatrixRTC calls through a gateway

Status: Implemented, the device side (since 1.3.0, work in progress). Code:
`tacky/xmpp/networks/matrix/matrixrtc.tcl` (the device: membership, focus, token,
ring, keys, the group-call rows), `tacky::matrixrtc` (the LiveKit
signalling, the frame cryptor and the key policy: the LiveKit client
`tacky-livekit` through `ext/livekit`),
`tacky::core::net::ws` (the SFU's WebSocket). A gateway that speaks this
extension is any XMPP service that federates with Matrix for the users of
its server and already is a Matrix gateway of
[megolm-0.md](megolm-0.md) §10; libtacky names none.

A MatrixRTC call is a call in a Matrix room (a DM or a group room) whose
media runs through a LiveKit SFU (the "focus"), not between the clients.
Each participant publishes a membership event in the room, learns the other
members' events and their focus, gets a LiveKit token, talks to the SFU
directly over a WebSocket and two PeerConnections, and encrypts every media
frame with a key of its own that it hands to the other participants over
Olm to-device messages. The gateway `G` moves membership events, delayed
events, OpenID tokens and ciphertext; it never holds a media key and never
sees a frame.

The Matrix side is MSC4143 (MatrixRTC), MSC4354 (sticky events), MSC4140
(delayed events), MSC4075 (call notifications), MSC4195 (MatrixRTC over
LiveKit), and the client-server API's OpenID endpoints of spec v1.19, as
deployed on 2026-11-11 (Element Call, Element X, lk-jwt-service). This
document is only the XMPP between the device and `G`. The legacy Matrix
VoIP module (`m.call.*` in a DM) keeps riding on megolm-0.md's room
`<event/>` (§6) under its `https://ns.another.im/megolm/0#calls` gate
(§10); the two coexist.

## Addresses

As in megolm-0.md §10: `G` the gateway's service JID, a Matrix user
`@u:srv` is `u%srv@G`, a room is `!opaque%srv@G` or `#alias%srv@G` (a MUC
room), a DM with `@u:srv` is the 1:1 chat with `u%srv@G`. The "chat JID"
below is the room's JID or, for a DM, the peer's `u%srv@G`. A device is its
full JID and its Matrix `device_id`, computed from the account's
`…megolm/0` PEP item and the resource (megolm-0.md §1.2); `G` binds the
two the same way, stores nothing, and is the only one to name the device
on the Matrix side.

## Discovery

- `G`, every `u%srv@G` and every room JID advertise
  `https://ns.another.im/matrix-rtc/0` in disco#info beside `https://ns.another.im/megolm/0`
  and the identity `gateway/matrix`. A Matrix chat on such a gateway is
  callable with MatrixRTC.
- The device advertises `https://ns.another.im/matrix-rtc/0` in its XEP-0115 caps only
  while it advertises `https://ns.another.im/megolm/0` (the installation setting
  `olm_enabled` not `0`, on when unset since 1.3.0, and a Matrix
  gateway found) and was built with MatrixRTC.
- **Capability gate.** `G` forwards the `<state/>` messages below only to
  resources whose caps carry the feature; an account with no such resource
  gets none, and the events are still stored. Every iq of this document
  from a resource whose caps lack the feature is answered
  `feature-not-implemented`; one that is not from a full JID of a user of
  the gateway's server is `not-allowed`. The legacy `m.call.*` forwarding
  keeps its own `https://ns.another.im/megolm/0#calls` gate.

## The Matrix event types carried

| Type | Kind | What it is |
|---|---|---|
| `org.matrix.msc3401.call.member` | state | Generation A membership (`SessionMembershipData`), state key `_<mxid>_<device_id>` plus `_<application><slot>` when the slot is not the room's call (`m.call`, slot `""`); a leave is the same state key with `{}` |
| `org.matrix.msc4143.rtc.member`, `m.rtc.member` | sticky (MSC4354) | Generation B membership (`RtcMembershipData`): `member {user_id device_id id membership}`, `sticky_key` = `member.id`; a leave is `member.membership` `leave` |
| `org.matrix.msc4143.rtc.slot`, `m.rtc.slot` | state | Generation B slot, state key `<application>#<slot>`; `encryption {type m.per_member}` in an encrypted room |
| `org.matrix.msc4075.rtc.notification`, `m.rtc.notification`, `org.matrix.msc4075.call.notify`, `m.call.notify` | timeline | The ring (MSC4075): `notification_type` `ring` or `notification`, `lifetime` ms, `sender_ts`, `m.mentions`, `m.relates_to` the sender's member event, `call_intent` |
| `org.matrix.msc4310.rtc.decline` | timeline | A decline of a ring |

These are "the RTC types" below. Media keys are **not** among them: they
travel as Olm to-device `io.element.call.encryption_keys` (stable name
`m.rtc.encryption_key`) inside `m.room.encrypted`, in megolm-0.md's
`<to-device/>` messages (§3), each content object unchanged. The content
is Element Call's: `room_id`, `media_key {index, key}` and the same object
as `keys` (Element Call before `media_key` reads `keys` as that object),
`member {claimed_device_id, id}`; the device reads `media_key`, else `keys`
as an object or an array's first, the key in standard or URL-safe base64,
padded or not (Element Call writes padded standard base64; the device
writes it unpadded).

## Transport

- What concerns a room rides on `<message>` (the RTC events to the device),
  so carbons and push behave as for any message of the chat; what concerns
  one device rides on `<iq>` (its sends, its delayed events, its tokens, its
  reads of room state).
- JSON crosses as an element's character data (XML-escaped), the Matrix
  content object as it is.
- Membership is not history: the gateway's messages carry
  `<no-store xmlns='urn:xmpp:hints'/>` and no `<body/>`, so no archive
  fills a chat with them.

## Device to gateway

All children are in `https://ns.another.im/matrix-rtc/0`. Errors carry the XMPP
condition and, where named, an application element in this namespace. A
malformed request (an unknown child or the wrong iq type, a `<room-state/>`
naming no type, a `sticky_ms` or `delay_ms` that is no count, content that
is no JSON object, a `<delayed/>` action not listed) is `bad-request`.

| iq | to | child | result | errors |
|---|---|---|---|---|
| set | chat JID | `<send type='T' state_key='K'? sticky_ms='N'? delay_ms='N'? txn='X'>JSON</send>` | `<sent event='$id' delay_id='D'?/>` | `forbidden` + `<power-level/>`; `not-acceptable` + `<state-key/>`, `<too-large/>` or `<bad-type/>`; `resource-constraint` + `<limit name='state'/>` or `<limit name='delayed'/>`; `feature-not-implemented` (a sticky send, 1.3.0); `item-not-found` |
| set | `G` | `<delayed id='D' action='restart\|send\|cancel'/>` | empty | `item-not-found`; `resource-constraint` + `<limit name='delayed'/>` |
| get | `G` | `<delayed/>` | `<delayed><item id room type state_key? due_ms/>…</delayed>` | `resource-constraint` + `<limit name='delayed'/>` |
| get | chat JID | `<room-state type='T'/>`, or `<room-state>` with one or more `<type>T</type>` children | `<room-state><state type id room sender ts state_key? sticky_ms?>JSON</state>…</room-state>` | `item-not-found` |
| get | `G` | `<transports/>` | `<transports format='legacy\|sticky\|auto'><transport type='livekit' livekit_service_url='…'/>…<transport type='m.livekit' url='…' server_name='…'/>…</transports>` | |
| get | `G` | `<openid/>` | `<openid access_token='…' token_type='Bearer' matrix_server_name='…' expires_in='N'/>` | `resource-constraint` + `<limit name='openid'/>` |
| get | `G` | `<livekit-token room='!r' slot_id='…' member_id='…' server_name='…' url='…'/>` | `<livekit-token jwt='…'/>` | `remote-server-not-found`, `remote-server-timeout`, `forbidden` |

### `<send/>`

One Matrix event of an RTC type into the chat's room, sent as the account's
user from this resource's device.

- `type` is one of the RTC types; any other is `not-acceptable` +
  `<bad-type/>`. Plain timeline events keep going through
  megolm-0.md's room `<event/>` (§6).
- A `<send/>` with none of `state_key`, `sticky_ms` or `delay_ms` is
  accepted only for the notification and decline types (timeline events);
  for any other type it is `not-acceptable` + `<bad-type/>`.
- `state_key` present: a state event with that key. The gateway takes the
  key only from this attribute and checks it. For
  `org.matrix.msc3401.call.member` it must be `_<own mxid>_<device id of
  this resource>`, optionally followed by `_<application><slot>`; anything
  else (another device's, another user's) is `not-acceptable` +
  `<state-key/>`. For the slot types it must be `<application>#<slot>`.
- `sticky_ms` present: an MSC4354 sticky event with that requested
  duration (the gateway clamps it to 3 600 000). For the member types the
  content's `member.user_id` must be the account's mxid, its
  `member.device_id` this resource's device and `sticky_key` equal to
  `member.id`, else `not-acceptable` + `<state-key/>`. A gateway of 1.3.0
  sends no sticky event yet: a sticky send that passes these checks is
  `feature-not-implemented` (the device writes generation A).
- `delay_ms` present: an MSC4140 delayed event, scheduled by the gateway
  instead of sent; the answer carries `delay_id` and no `event`. It may be
  combined with `state_key` and `sticky_ms` (applied when it fires).
  `delay_ms` above the gateway's maximum (24 h by default) is
  `not-acceptable`; more than its count per user (10 by default) is
  `resource-constraint` + `<limit name='delayed'/>`.
- The content is at most 16 KiB of JSON (`not-acceptable` + `<too-large/>`).
- In an encrypted room the RTC types are sent in the clear (membership is
  plaintext in MatrixRTC, as Element sends it). A notification the device
  wants sealed goes as a Megolm `<event/>` of megolm-0.md (§6) instead.
- `txn` deduplicates: a second `<send/>` with the same `txn` from the same
  device within 5 minutes is answered with the first one's result and sends
  nothing.
- The room's power levels decide as for any Matrix event; a refusal by
  them is `forbidden` + `<power-level/>`. Rooms the gateway creates give
  power level 0 to the member and notification types and 50 to the slot
  types.
- A DM that does not exist yet is created as for a first `<event/>`; an
  unknown room JID is `item-not-found`. (A `<room-state/>` of a DM that
  does not exist yet is an empty `<room-state/>`, not an error.)
- Rate: 60 sends a minute per user (`resource-constraint` + `<limit
  name='state'/>`).

Example, a generation A join with its dead man's switch:

```xml
<iq type='set' id='r1' to='bob%matrix.org@G'>
  <send xmlns='https://ns.another.im/matrix-rtc/0' type='org.matrix.msc3401.call.member'
        state_key='_@juliet:capulet.lit_ABCDEFGHIJ' delay_ms='8000' txn='t1'>{}</send>
</iq>
<iq type='result' id='r1' from='bob%matrix.org@G'>
  <sent xmlns='https://ns.another.im/matrix-rtc/0' delay_id='d-41'/>
</iq>
<iq type='set' id='r2' to='bob%matrix.org@G'>
  <send xmlns='https://ns.another.im/matrix-rtc/0' type='org.matrix.msc3401.call.member'
        state_key='_@juliet:capulet.lit_ABCDEFGHIJ' txn='t2'>{"application":"m.call","call_id":"",…}</send>
</iq>
<iq type='result' id='r2' from='bob%matrix.org@G'>
  <sent xmlns='https://ns.another.im/matrix-rtc/0' event='$Hk3…'/>
</iq>
```

### `<delayed/>`

The device's delayed events (MSC4140), kept by the gateway on disc with
the resource that made them.

- `restart` sets the row's due time to now plus its `delay_ms`; `send`
  fires it now; `cancel` removes it. An id that is not this account's (or
  is gone) is `item-not-found`. A fired event is sent with the room's auth
  at that moment; a failure is logged by the gateway and the row dropped.
- `get` lists this account's rows, `due_ms` the time left.
- **The dead man's switch.** When the resource that made a row goes
  offline, the gateway fires the row after its `delay_ms` even if nobody
  restarts it. Rows go when the account is deleted and when the user leaves
  the row's room.
- Rate: 120 actions and lists a minute per user (`resource-constraint` +
  `<limit name='delayed'/>`, as for the count of rows).

### `<room-state/>`

The current events of the asked types in the chat's room: for a state type
every current state event of it (all state keys), for a sticky type every
unexpired sticky event (the map MSC4354 keeps, `sticky_ms` the time left).
It is the device's `/sync` for calls: asked at a join and after a stream
that could not be resumed. An empty `<room-state/>` answer means no event
of those types.

### `<transports/>`

The gateway's own foci and the write format, one round trip of
configuration:

- `<transport type='livekit' livekit_service_url='…'/>`: a generation A
  focus (an lk-jwt-service; `/sfu/get` below).
- `<transport type='m.livekit' url='wss://…' server_name='…'/>`: a
  generation B transport (MSC4143's `/rtc/transports` entry).
- `format`: `legacy` (write generation A), `sticky` (write generation B),
  `auto` (follow the room's live members, generation A when there are none).

With no transport the account can still join calls (the focus comes from
the other members' events) but not start one.

### `<openid/>`

A Matrix OpenID token for the account's user, as the client-server API's
`POST /user/{userId}/openid/request_token` gives one: 32 random bytes,
unguessable, one hour, good only for the federation endpoint
`GET /_matrix/federation/v1/openid/userinfo?access_token=…`, which the
gateway serves unauthenticated (`200 {"sub": "@user:server"}` or `401
M_UNKNOWN_TOKEN`). Rate: 10 a minute per user (`resource-constraint` +
`<limit name='openid'/>`).

### `<livekit-token/>`

Generation B (MSC4195): the gateway asks the transport's owner
(`server_name`) for a LiveKit JWT over federation (`POST
/_matrix/federation/v1/rtc/livekit/get_token`, signed) for the room, slot
and member id, and answers it. Rate: 10 a minute per user. A gateway that
does not do this yet answers `feature-not-implemented`.

## Gateway to device

```xml
<message type='chat' from='bob%matrix.org@G' to='juliet@capulet.lit/phone'>
  <state xmlns='https://ns.another.im/matrix-rtc/0' type='org.matrix.msc3401.call.member'
         id='$Ev1' room='!r:matrix.org' sender='@bob:matrix.org' ts='1762860000000'
         state_key='_@bob:matrix.org_BOBPHONEAA'>{"application":"m.call",…}</state>
  <x xmlns='p1:matrix' room_id='!r:matrix.org'/>
  <no-store xmlns='urn:xmpp:hints'/>
  <no-copy xmlns='urn:xmpp:hints'/>
</message>
```

- `type='groupchat'` from the room JID for a MUC-mapped room, `type='chat'`
  from the peer's JID for a DM; to the full JID of each of the account's
  resources whose caps carry the feature (the gate above), one message
  each, with `<no-copy xmlns='urn:xmpp:hints'/>` so carbons do not take
  it to the resources that lack the feature.
- One per RTC event the room takes (from Matrix or from the account's own
  devices: the device's own events are echoed, unlike `<event/>`'s, since
  a device needs its own event id for the ring's `m.relates_to` and to see
  a competing write of its own state key).
- Attributes: `type`, `id` (the event id), `room`, `sender`, `ts`
  (`origin_server_ts`), `state_key` for a state event, `sticky_ms` (the
  stickiness left, as MSC4354 computes it) for a sticky one. Empty content
  `{}` is a generation A leave and is forwarded too.
- **Owner check at the edge.** A generation A member event whose state
  key is not `_<sender>_…` (nor `<sender>` or `<sender>_…`, older
  clients' forms; the sender is matched whole, a localpart may hold `_`),
  and a generation B member event whose `member.user_id` is not its sender
  or whose `sticky_key` is not `member.id`, is stored (the room version
  allows it) and not forwarded. The device checks again.
- An RTC event that arrives Megolm-encrypted (a notification in an
  encrypted room) is an `m.room.encrypted` `<event/>` of megolm-0.md (§6),
  as before; the device opens it and treats it as if it came here.
- Beyond 600 forwarded RTC events a minute from one remote server, the rest
  are stored and not forwarded.

## On the device

What `tacky/xmpp/networks/matrix/matrixrtc.tcl` does with the above (`proc` and
`method` names are its own):

- **Membership** (`MembersOf`, `MemberOfA`, `MemberOfB`): both generations
  are read and merged on `(user, device)`, the newer event winning. A
  generation A member is live until `created_ts + expires` (4 hours when
  `expires` is absent; `created_ts` the event's `ts` when absent); a
  generation B member until its `sticky_ms` runs out, and only while the
  room's slot is open. Every `<state/>` is checked again for its owner
  (`OwnerOk`) and dropped when it fails; a `<state/>` whose sender is not
  the chat's gateway is dropped. A generation A state key is read as
  `_<mxid>_<device>` or the older `<mxid>_<device>` (each with an optional
  `_<application><slot>`), as the gateway forwards them; the oldest form,
  `<mxid>` alone with a list of memberships, is not read.
- **Hashes** (`LivekitRoom`, `RtcIdentity`): the generation B LiveKit room
  is `unpadded_base64(sha256(canonical_json([room_id, slot_id])))`, the
  participant identity `unpadded_base64(sha256(canonical_json([sender,
  member.id])))`; generation A uses `livekit_alias` (else the room id) and
  `<mxid>:<device_id>`.
- **Focus** (`ChooseFocus`, `SubFoci`): generation A `oldest_membership`
  takes the oldest live member's first `foci_preferred` entry (everyone is
  on it). Under `multi_sfu` (Element Call since 0.28, and what we write)
  each member publishes on its own focus and subscribes on everyone's: we
  publish on the first `livekit` entry of `<transports/>` (the oldest
  member's when the gateway names none) and hold one subscriber-only
  connection per other focus the members publish on (a `multi_sfu`
  member's first entry with a `livekit_service_url`, an
  `oldest_membership` member's the oldest member's), each with its own
  token from that focus's `/sfu/get` and its frames through the call's one
  frame E2EE; one that cannot be reached within the resume budget is given
  up with `groupcall <Warning>` `sfu-unreachable`. No live member takes
  the first `livekit` entry of `<transports/>`;
  generation B takes the oldest member's `transports.published` entry of a
  type we subscribe to, else ours. A focus URL must be `https` (`wss` for
  generation B), carry no credentials, and name no private or loopback
  address unless the installation setting `matrix_rtc_private_focus` is
  `1` (which allows private addresses, never plain `http` or `ws`). The
  SFU URL the JWT service answers must be `wss` under the same rule. No focus: `groupcall <Warning>` `no-focus` and no join.
  An SFU that answers our WebSocket with an HTTP status (LiveKit over a limit of its own: a plain 500): `sfu-refused` with
  `status`, and out of the call.
  The publisher's or the subscriber's connection asked for and not up:
  `media-down` after 5 s, a resume after 20 s, then two joins of the SFU
  anew, and out of the call; 150 s of it at most. Under `multi_sfu` the
  subscriber of our own SFU is said to be down (`sfu-unreachable`) and the
  call goes on while another member's SFU is heard; those connections
  themselves are dialled again on `failed` alone, not watched.
- **Token** (`FetchToken`): generation A `<openid/>`, then `POST
  {livekit_service_url}/sfu/get` with `{"room", "openid_token":
  {access_token, token_type, matrix_server_name, expires_in}, "device_id"}`
  over `tacky::http` (10 s, a 16 KiB answer at most, no redirect),
  answering `{url, jwt}`; generation B `<livekit-token/>`. The JWT is kept
  in memory only.
- **Join** (`Join`): `<room-state/>` for the member and slot types,
  `<transports/>`, the focus; then (generation B with no open slot) the
  slot; then the delayed leave (`<send … delay_ms='8000'>{}`, restarted
  every 5 s with `<delayed action='restart'/>`, made again when the gateway
  answers `item-not-found`), then our membership event (`application m.call`, `call_id ""`, `scope m.room`,
  `device_id`, `membershipID`, `created_ts`, `expires` 14 400 000,
  `focus_active {type livekit focus_selection oldest_membership}`,
  `foci_preferred` the focus we use, `m.call.intent`), then the token (for
  a DM the gateway creates with that send, once the echo names its room),
  then the SFU. A
  gateway that answers `<send delay_ms/>` with an error gets no delayed
  leave, and our membership is sent again before `expires` runs out. The
  write format is `<transports/>`'s, or the live members' under `auto`. A
  generation B write answered `feature-not-implemented` (a gateway that
  sends no sticky event, 1.3.0) is written as generation A when the focus
  is the gateway's generation A one, and fails the join when it is a
  generation B member's. A `resource-constraint` names its `<limit/>` in
  the warning.
- **Leave** (`Leave`): our membership event empty (generation A) or with
  `membership leave` (generation B), the delayed leave cancelled, the SFU
  left. A generation A membership of ours is sent again shortly before its
  `expires` runs out while we are in the call, whether or not the delayed
  leave is in place. A dropped SFU socket is resumed after 0.5, 1, 2, 4 and
  then 7 s, the call left once 30 s since the drop would be passed.
- **Ring** (`OnNotification`): a `ring` notification from a live member,
  within `min(sender_ts, ts) + lifetime` (20 s of clock slack), while we
  are not in the call, writes the chat's XEP-0482-shaped invite row
  (`kind call`, `room` the chat JID, `id` `<room_id>#<slot>`) and rings
  (`groupcall <Invited>`). Our own start sends one notification
  (`org.matrix.msc4075.rtc.notification`, `notification_type ring`,
  `lifetime 30000`, `m.mentions` `{user_ids: [peer]}` in a DM and `{room:
  true}` in a room, `m.relates_to` our member event, `call_intent`).
- **Decline** (`Decline`, `OnDecline`): declining a ring sends
  `org.matrix.msc4310.rtc.decline` with `m.relates_to {rel_type
  m.reference, event_id <the ring>}` as a timeline `<send/>` (no
  `state_key`, `sticky_ms` or `delay_ms`; no `msc4354_sticky_key`, as the
  gateway sends no sticky event), and the row reads `declined`. A decline
  from our own other device settles our row. A decline of the ring we sent
  (its event id from our `<sent/>`), from someone not in the call: in a DM,
  from the peer, it ends our call (`groupcall <Left>` and the ended
  `<State>` with reason `declined`, the chat's call row `declined`,
  outgoing); in a room it only marks that member (`<State>` `declined`).
- **A legacy call crossing** (`Crossing`, `Busy`; matrixcall.tcl's
  `Invited`): a legacy call (`m.call.*` under megolm-0.md's `#calls` gate) and a
  MatrixRTC call in the same DM, the first one rings and the second is
  turned away, told as `groupcall <Warning>` `-code call-crossed`:

  | first | then | what happens |
  |---|---|---|
  | the peer's `m.call.invite` (ringing or up) | the peer's RTC ring | the ring declined (MSC4310, above), its row `declined` |
  | the peer's RTC ring (ringing), or our MatrixRTC call (joining or in it) | the peer's `m.call.invite` | answered `m.call.hangup` `reason user_busy` (the spec's busy; `m.call.reject` carries no reason), never rung |
  | our `m.call.invite`, unanswered | the peer's RTC ring | ours hung up (`m.call.hangup`), the peer's MatrixRTC call joined: the peer answered in the only kind it speaks (Element X has no legacy calls) |
  | our MatrixRTC call | the peer's `m.call.invite` | as the second row |

- **Screen sharing** (`SetScreenShare`, `TheirScreen`): LiveKit's alone,
  nothing on this extension's wire. Ours is one more send-only video track
  `screen` on the publisher, announced in an AddTrackRequest with
  `source SCREEN_SHARE` and encrypted as the camera's; stopping mutes it at
  the SFU and takes it off the pc, the line inactive in the publisher's
  next offer. Since 1.5.0 the webrtc backend does the same where it
  captures a screen (a video track of its own beside the camera's, so the
  screen is shared with the camera on or off and either is turned without
  the other; `calls status` screen_with_camera); a backend in this
  process without that track has one video sender, shares only in a call
  joined without the camera, and stopping leaves the track muted and lets
  the screen go. The publisher makes one offer at a time: one wanted while
  another is unanswered goes when the answer is in. A
  participant's track whose ParticipantUpdate `source` is SCREEN_SHARE,
  unmuted, is their shared screen (`groupcall <ScreenShare>`). Since
  1.3.0-rc11 it is watched by choice, as in a MUX voice channel: its
  tracks are unsubscribed at the SFU as they appear, and `groupcall
  watch_stream` subscribes them (`<StreamWatch>`, the participant's
  `screen` stream once it plays).
- **Deafen and mute for me** (`SetDeafen`, `SetListen`; `groupcall
  set_deafen`, `set_listen`, since 1.3.0-rc11): LiveKit's alone, nothing
  goes to the room. Deafened, every member's audio is unsubscribed at the
  SFU (and our microphone muted until the undeafen); one member's sound
  off for us unsubscribes their audio alone.
- **Every SFU of the call** (multi_sfu, since 1.3.0-rc11): the speakers
  (`<AudioLevels>`), the mutes, the shared screens and their watch, and
  the deafen and mute-for-me gates cover the subscriber connections at
  the other members' SFUs as the call's own: a member's view is what every
  SFU lists of them (a member there only as a subscriber, with no tracks,
  changes nothing), and each (un)subscription goes to the SFU that carries
  the track. A connection given up takes what it carried with it.

- **Keys** (`OnKey`, `RunKeyActions`): our media key is 32 random bytes
  (Element Call's are 16; both are taken),
  sent Olm-encrypted (`SendOlm` of the matrix module) as
  `io.element.call.encryption_keys` to every device of every live member,
  blocked devices left out, and since 1.5 those of a member whose identity
  changed ([megolm-0.md](megolm-0.md) §8.2, §9), who is to the key policy as
  one who left; a joiner gets the current key, a leave makes a
  new one (index + 1 mod 256), used 5 s after it goes out. A key is taken
  only from an Olm message (one in the clear is dropped), for a room we
  are in a call in, whose `claimed_device_id` is the Olm-authenticated
  device, that device being a live member of the call. Keys are never
  stored.

## Not here

The media itself (LiveKit's protocol between the device and the SFU, and
LiveKit's frame encryption: `tacky::matrixrtc`), the in-room event key
transport (legacy), MSC4195's delegated delayed leave, the gateway's
sticky-event federation (its own business).
