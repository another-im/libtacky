# tacky/xmpp/services/mucservice: `tacky::xmpp::mucservice`, a MUC service on a component

A component (`tacky::xmpp::component`) that serves multi-user chat rooms
(XEP-0045) loads `package require tacky::xmpp::mucservice` and calls
`tacky::xmpp::mucservice serve H BACKEND`. From then on the component
answers as a MUC service for the rooms the *backend* describes: the join
and its errors, occupants' presence, groupchat, private messages, invites,
moderation, disco, muc#admin and muc#owner, the room's vCard and its
archive. The backend is the truth about each room (who is a member, with
which rights and nick, what the archive holds); the service asks it and
puts the answer on the wire the way MUC clients expect it. A gateway
(rooms projected per user from another network) and a native group
service (rooms shared by XMPP users) are both backends.

Nothing here is in the wire schema; this file and the header of
mucservice.tcl are the contract. The wire behaviour follows XEP-0045 and
the client-behaviour list of the MUX design's legacy surface (identity
name = roomname, subject always, ids echoed on errors, self-ping answered
by the room, occupant ids everywhere).

## Files

| file | holds |
|---|---|
| mucservice.tcl | the public ensemble, the room queues and their coroutines, the backend calls, routing (rooms vs. the rest), helpers |
| occupants.tcl | occupant presence, the join (order and errors), leaving, ghosts, nick changes, occupants without a session and their eviction, XEP-0410 self-ping, the notifies |
| roommessages.tcl | groupchat reflection and stripping, subject, corrections and XEP-0424 retractions, reactions/markers/chat states, private messages, invites and declines, XEP-0425 moderation |
| admin.tcl | muc#admin lists and changes (hierarchy), muc#owner (form, configure, destroy), 104/172/173, XEP-0463, XEP-0486 vCard |
| room-disco.tcl | disco#info and #items of the service and of the rooms, x-roomuser-item |
| room-archive.tcl | XEP-0313 v2 (+ #extended) over the backend's history |
| membackend.tcl | `tacky::xmpp::mucservice::mem`: an in-memory backend (tests, small hosts) |

## Serving

    tacky::xmpp::mucservice serve H BACKEND ?-scope shared|user? ?-match CMD?
        ?-occupant-key BYTES? ?-occupant-id CMD? ?-history-default 20?
        ?-history-max 50? ?-max-occupants 0? ?-backend-timeout 30000?
        ?-name NAME? ?-mam-max 100? ?-context 0? ?-judge service|backend?
        ?-audience CMD?
    tacky::xmpp::mucservice configure H ?-option value ..?   -> the options (none given)
    tacky::xmpp::mucservice unserve H
    tacky::xmpp::mucservice reset H          -> sessions dropped
    tacky::xmpp::mucservice forget H -viewer JID
    tacky::xmpp::mucservice sessions H ROOM ?-viewer JID? ?-mid MID?   -> {FULLJID ..}

`serve` takes over H's message and presence handlers and its iq routes
for muc#admin, muc#owner, `urn:xmpp:mam:2`, `urn:xmpp:ping`, `vcard-temp`,
`urn:xmpp:message-moderate:1`, disco#info and disco#items. Whatever the
host registered there *before* serve keeps getting every stanza that is
not to a room (a gateway's 1:1 contacts, the component's own disco at D,
ad-hoc command nodes, an occupant's vCard, a room's disco#info or #items
with a node the service does not own such as a pubsub node), and `unserve`
puts it all back. An iq namespace the service does not route (a room's
`jabber:iq:register`, pubsub) never reaches it: the component dispatches it
to the host's handler as before.
Register your own handlers first, then serve. A room is a `local@D` that
`{*}MATCH ROOMJID` accepts (default: every `local@D`); D's own disco#info
stays the component's (serve adds `conference/text` and the MUC feature),
D's disco#items are the host's own items of the domain (`tacky::xmpp::component
disco H items`, on the first page) then the backend's public rooms.

- `-scope shared` (default): one room per JID, every XMPP session that
  joins is an occupant all others see. `-scope user`: a gateway's
  projection: each viewer (bare JID) has the room to itself, sees only
  what the backend shows it, and notifies name the viewer (`-viewer`).
- Occupant ids (XEP-0421) are HMAC-SHA256 under `-occupant-key` (random
  per run when not given: pass a stable one) of `"<room>\0<mid>"`, 24
  bytes, base64url, the same for every viewer; `-occupant-id CMD`
  (`{*}CMD ROOM MID -> ID`) overrides them.
- `-history-default` messages on a join that asks nothing, at most
  `-history-max` (and the room's `maxhistory`); `<history seconds/>` or
  `since` without `maxstanzas` gives the messages of that time up to
  `-history-max`; `-mam-max` per MAM page.
- `-context 1` gives `room`, `post`, `invite`, `moderate`, `author`,
  `affiliations` one more argument, CONTEXT (below); without it they are
  called as listed, so an older backend keeps working. `history` gets one
  only when `-audience` is set too (since 1.5.0), so a `-context 1`
  backend of before keeps working. In user scope the
  viewer of a call is the bare JID of CONTEXT's `from`.
- `-judge backend` makes the backend the judge of rights: a visitor's
  message and a subject go to `post`, a private message to `post pm`
  whatever `allowpm` says, an invite past `allowinvites` to `invite`, a
  session's moderate to `moderate`, muc#admin lists to `affiliations` and
  changes to `set_role`/`set_affiliation` without the service's hierarchy;
  the backend's refusal is the answer, in its words. The default
  (`service`) checks first, as XEP-0045 says.
- `-audience CMD` (since 1.5.0) says which of a room's sessions get a
  groupchat, for a host that serves one conversation to some sessions as a
  thread of a room and to others as a room of its own. **It avoids
  duplicates and is not access control: on an error everyone in the room
  gets the message, so a backend must not use it to hide a message from
  someone.** See "The audience" below. Without it every groupchat goes to
  every session, and nothing is called.
- `configure` changes these options after `serve` (but `-scope` and
  `-occupant-key`); a changed `-max-occupants` evicts at once.
- `forget -viewer` drops every session and room of a viewer whose account
  went, nothing sent to it (shared scope: the others see it leave);
  `sessions` lists a room's session JIDs.
- `reset H` is what a host does when its stream went (the server dropped
  every occupant with it): every room forgotten, nothing sent, the
  backend's `left` told for each session, the tasks under way ended; the
  handlers stay. `unserve` ends the tasks under way the same way, so
  `unserve` then `serve` on one handle starts clean.
- `-max-occupants N` (0: none) bounds the occupants shown *without* a
  session (remote members), every one of them counted; past it the least
  recently active that are no moderator (the role the backend gave) and not
  `protected` (member dict `protected 1`) leave (unavailable, no status),
  and come back when they act.
- `-backend-timeout` ms for any backend call: past it the request is
  answered `remote-server-timeout` (type wait) and the room goes on.

## The backend

A command prefix, called `{*}BACKEND METHOD ARG.. CB`; it answers by
calling `{*}CB RESULT` exactly once, now or later, with `{ok 1 value V}`
or `{ok 0 condition C ?type T? ?text TEXT? ?app NODE?}` (C an RFC 6120
condition: the service puts it on the wire as the stanza's error; NODE, since
1.5.0, the application's own condition, an element node dict that goes into
the `<error/>` after them). `tacky::xmpp::mucservice
sync CMD` turns a synchronous backend (`{*}CMD METHOD ARG..` returning V or
raising `tacky::xmpp::component fail C ?-type T? ?-text T? ?-app NODE?`) into one. A method a
backend does not have answers `feature-not-implemented`.

Names: ROOM is the prepared bare room JID; VIEWER the asker's prepared bare
JID; MID a member id, the prepared bare JID for an XMPP member or any
string the backend picks for a remote member (a gateway's "tg:42"); a
*member dict* is `{mid nick jid affiliation role hats sees_jids}` (any key
may be left out: affiliation none, the role from the affiliation, hats a
list of `{uri title ?hue?}`; `sees_jids 1|0` whether this member, as a
receiver, is shown other occupants' real JIDs, and when left out the room's
rule decides: a moderator, or anyone in a non-anonymous room). Since 1.3.0,
`self` is a list of element node dicts put into this member's presence to
its own sessions alone (MUX's `<permissions/>` in a channel, so a hat or
overwrite change reaches the member with the refresh's presence). Since
1.5.0, `admitted 1` is one the backend lets into a members-only room though
its affiliation is none (a guest with an invitation): it joins, reads the
archive and stays when the room is made members-only; without the key such
a join is registration-required whatever `admit` said.
`alone 1` (since 1.5.0), read in `admit`'s answer only, is about the
session that joins and not the member: it is shown its own occupant's
presence and no other's ("Alone" below).
`avatar_hash` is the member's photo as XEP-0153 names it (the hex SHA-1
of its vCard's PHOTO): its presence to every session carries
`<x xmlns='vcard-temp:x:update'><photo>HASH</photo></x>`, an empty
`<photo/>` for `""` (no photo), and nothing when the key is left out (a
photo the backend does not know), so that clients ask `room@D/nick` for
the vCard (the host's, as before serve); a later `occupant_changed` with
another `avatar_hash` sends the presence again.
`item` (since 1.5.0) is a list of element node dicts of the backend's own
inside the `<item/>` of the member's muc#user, in its presence to every
session, available or not (MUX marks a guest there: `<guest/>`). They add
and never replace: each needs a namespace of its own, and one in none, in
XEP-0045's (`http://jabber.org/protocol/muc` and its `#..`) or a stream's
(`jabber:..`), or one that cannot be written as XML, is left out while the
rest of the presence goes. `occupant_changed` with another `item` sends the
presence again (`{}` takes the nodes away; without the key they stay), and
at `affiliation_changed` the `member` the service asks for has the word.
Everybody in the room sees them: nothing private belongs there.

| method | answers | used for |
|---|---|---|
| `room ROOM VIEWER ?CONTEXT?` | ROOMINFO, or fail item-not-found / gone / forbidden / wait | every request to a room; CONTEXT `{purpose join\|disco\|items\|message\|admin\|owner\|mam\|vcard\|refresh from FULLJID}` lets it refuse disco of a room it still admits |
| `admit ROOM FULLJID NICK {password P}` | member dict of the joiner (mid, the nick it gets), with `created 1` when this join made the room ("Rooms made by presence") | the join verdict: forbidden, registration-required, not-authorized, conflict, not-acceptable, service-unavailable |
| `occupants ROOM VIEWER` | list of member dicts | members shown without a session, on the first join |
| `member ROOM VIEWER mid\|jid KEY` | member dict, or `{}` for none | rights of a sender, an admin target, x-roomuser-item |
| `affiliations ROOM VIEWER ?CONTEXT?` | `{{jid affiliation nick reason} ..}`, or `{items LIST extra NODES}` (NODES go in the muc#admin result beside the items) | muc#admin lists, XEP-0463 |
| `history ROOM VIEWER QUERY ?CONTEXT?` | `{messages {{id stamp stanza} ..} complete 0\|1 count N}` | join history, MAM; an unknown id is item-not-found |
| `post ROOM MID KIND STANZA ?CONTEXT?` | `{id ARCHIVE-ID}` (`""`: not archived), `{pending TOKEN}` (answered later by notify `posted`), or a refusal | every reflected stanza: KIND message, correct, retract, subject, reaction, marker, chatstate, pm |
| `author ROOM ID ?CONTEXT?` | `{mid M}` or `{occupant_id O}`, `{}` unknown, `{defer 1}` (no check: `post` judges) | correction and retraction checks after the service forgot; ID is an archive id or a client's id (which several members may have used: answer the asker's, CONTEXT `from`, when it is one of them) |
| `set_affiliation ROOM ACTOR JID AFF REASON` | anything; `{status TEXT}` is the removal's `<status/>` (a ban's end) | muc#admin |
| `set_role ROOM ACTOR MID ROLE REASON` | anything | muc#admin (none = kick) |
| `set_nick ROOM MID NICK` | `{nick N}` | nick changes (not-acceptable: nicks are fixed) |
| `configure ROOM ACTOR VALUES` | anything | muc#owner submit (VALUES: var → list of values; `{}`, an instant room, only for a locked room) |
| `destroy ROOM ACTOR ALTERNATE REASON` | anything | muc#owner destroy; the cancelled form of a locked room (both `""`) |
| `invite ROOM ACTOR INVITEE REASON ?CONTEXT?` | `{relay 0}` or `{delivered 1}` (the backend delivers it), `{to JID}` (relay there), anything else: relayed to INVITEE | mediated invites (a members-only room may add the invitee) |
| `moderate ROOM ACTOR ID REASON ?CONTEXT?` | `{id ARCHIVE-ID}` of the moderation | XEP-0425: the backend tombstones the message; a session must be a moderator, a request with no session in the room is the backend's verdict alone (ACTOR the member's mid) |
| `avatar ROOM VIEWER` | `{type T data BASE64}` or `{}` | XEP-0486 vCard |
| `set_avatar ROOM ACTOR TYPE DATA` | anything | an owner's vCard set |
| `rooms VIEWER` | `{{jid J name N} ..}` | disco#items of the service |
| `joined ROOM FULLJID MID` | ignored, not waited for | a session is in and has its burst (also after a resync) |
| `left ROOM FULLJID MID` | ignored | a session left or vanished (also at `reset`) |
| `bounced ROOM STANZA` | ignored, not waited for | an error message or presence to the room, after the service's ghost handling |
| `reflected ROOM STANZA LIVE MENTIONS` | ignored, not waited for | after every groupchat the service reflected: STANZA as it went out (from room/nick, the room's stanza-id, occupant-id and nick; no `to`), LIVE the full JIDs that got it, MENTIONS what the service read in it (below); for the backend's own fan-out (MUC/Sub, XEP-0452), which the service does not do; the room's own XEP-0425 retraction after `moderate` is not reported here (the backend answered it) |

ROOMINFO keys (all optional): `name description subject subject_nick lang`,
`public membersonly moderated changesubject allowinvites passwordprotected`
(booleans), `persistent` (a boolean, 1 when not given),
`anonymity semi|non`, `allowpm anyone|participants|moderators|none`,
`maxhistory`, `avatar_hash`, `contacts` (JIDs), `occupants_count`,
`locked` (a boolean, 0 when not given: "Rooms made by presence"),
`configurable` (since 1.5.0, read under `-judge backend` alone: the
`muc#roomconfig_*` variables this VIEWER may change; below),
`sender_jids` (since 1.5.0, a boolean, 0 when not given: "The sender's real
address" below),
`identities` (extra disco identities beside conference/text, `{{category C
type T ?name N?} ..}`: a room that is also a pubsub service),
`features` (extra disco features), `roominfo` (extra roominfo fields, var →
values), `forms` (extra disco forms, form dicts), `items occupants|none`
(the room's disco#items: its occupants to a session of the room, or, by
default, none), `url` and `vcard` (the room vCard's URL, and nodes of the
backend's own for it).

Who configures the room: an owner, with the whole form. Under `-judge
backend` the backend may say otherwise for each asker, owners too, by
`configurable` in its answer to `room` (purpose owner, asked for the form and
again for the submit): the form then holds those settings alone, a submit
that names another is forbidden, and an empty list is "no form for you". A
moderator who may only name the room gets `configurable
muc#roomconfig_roomname`. A backend that does not give the key keeps the rule
of the owner. `<destroy/>` is an owner's in any case.

CONTEXT (with `-context 1`) is the dict `{purpose P from FULLJID}` for
`room`, `{purpose admin|mav from FULLJID affiliation A}` for
`affiliations`, `{purpose join|mam from FULLJID}` for `history` (the
history of a join, or an archive query), and `{from FULLJID}` for `post`, `invite` and `author`, and
`{from FULLJID author MID}` for `moderate` (MID the message's author as
the recent messages or `author` say, "" unknown: the backend judges the
moderator against it and refuses in its words): why the
room is asked, and the resource that asked (empty for `refresh`, the
service's own look after a configuration change).

A refusal of `gone` or `redirect` names the new address: `{ok 0 condition
gone uri URI ?text TEXT?}` puts URI as the condition element's own text
(`<gone>xmpp:new@D?join</gone>`, RFC 6120 8.3.3.5 and 8.3.3.14) and TEXT
as a `<text/>`; without `uri`, `text` is the address and no `<text/>` is
sent. A synchronous backend raises `tacky::xmpp::component fail gone -text
URI` for the same.

MENTIONS of `reflected`: one dict per target, from XEP-0513 0.1.1 (XEP-0394
markup spans of `<mention type target/>`), 0.1.0 (`<mention occupantid|jid|
mentions/>`) and XEP-0372 references of type mention, merged when they name
the same: `{kind user mid M occupant_id O}` (mid when the service knows the
member: an occupant, a room/nick, a bare JID), `{kind user nick N}` for a
room/nick no occupant holds (the backend may know the nick),
`{kind everyone}` (#channel),
`{kind role role R}`, `{kind affiliation affiliation A}`, `{kind hat hat URI}`,
each with `active 1` or `noping 1` when the message says so. More than 64
mentions read as none.

QUERY keys: `max`, `last` (1: the last page), `start`/`end` (Unix seconds),
`before`/`after` (RSM ids), `before_id`/`after_id`/`ids` (XEP-0313
extended), `with`, `text` (XEP-0431 full-text search, offered in the MAM
form when the room's features name urn:xmpp:fulltext:0). Messages come back oldest first; each `stanza` is what
`post` was given (the reflected stanza without `to` and stanza-id), or any
stanza the backend made (a tombstone); the service adds the room's
stanza-id from `id` and the delay from `stamp`.

## Rooms made by presence

Since 1.5.0 a backend may let a join make the room (XEP-0045 10.1). It
needs `-context 1`, and does this; one that does none of it is served as
before.

1. `room` with purpose `join` for an address nobody uses, asked by someone
   who may create there, answers the ROOMINFO the room would have, with
   `locked 1`; for any other purpose, item-not-found. Who may not create is
   refused here. `-match` must accept such an address.
2. `admit` makes the room, locked, and answers the creator's member dict
   (affiliation owner) with `created 1`: the self-presence carries 201 beside
   110. A later join (another device, the same session again) is answered
   without `created`.
3. While it is locked, `room` answers the creator with `locked 1` and
   **everybody else, administrators too, item-not-found**, in the words it
   has for an address nobody uses; so does `admit`, and `rooms` leaves it
   out. ROOMINFO is what the creator's disco and the form are made of.
4. `configure ROOM ACTOR VALUES` unlocks it. VALUES is `{}` for the empty
   submit, an instant room. A refusal answers the submit, and the room stays
   locked.
5. `destroy ROOM ACTOR "" ""` is the submit of type `cancel`.
6. `left` tells it that a session left; when it was the last, the backend
   ends the room (nobody is told: nobody is there). A room it ends for
   another reason, a time limit say, is notify `destroyed`.

What the service does with a locked room:

- a groupchat of any kind, a private message, an invitation, a muc#admin
  change, a moderation and a vCard set of the creator's are not-acceptable,
  "Finish making the room first.", and `post`, `invite`, `moderate` and the
  `set_` methods are not called, so nothing is archived. The same from
  anybody else is item-not-found. For each the service asks `room` again
  (purpose message, admin or vcard) and gives its refusal; an answer without
  `locked` is a room the backend unlocked some other way, and the request
  goes on (a notify `config_changed` tells the creator's sessions of it);
- after **every** submit that unlocks it, the empty one too, the creator's
  sessions get 104, and 172 when the room is non-anonymous now and was
  offered semi-anonymous. The room's info is asked again first (`refresh`);
- a cancelled submit is answered, then the creator's sessions get the
  unavailable with `<destroy/>`;
- the owner's form may be asked for right after the join, before the 201 was
  read: it is answered after the join's burst ("Order and concurrency").

A room not locked is configured as ever: an empty submit and a cancelled one
are answered and change nothing.

## The audience

`-audience CMD` is called `{*}CMD ROOM STANZA SESSIONS CB`: STANZA the
groupchat as it is about to go out (from room/nick, the room's stanza-id
when it has one, its `<thread/>`; no `to`), SESSIONS the full JIDs of all
the room's sessions (of the viewer's, in user scope). It answers as the
backend does, now or later: `{*}CB {ok 1 value {FULLJID ..}}`, those of
SESSIONS that get it; `tacky::xmpp::mucservice sync CMD` makes a prefix of a
synchronous command that returns the list.

- One call a stanza, whatever the number of sessions; none when the room
  has no session but the sender's. The room's queue waits for the answer,
  as for the backend's.
- Asked for: the reflection of a session's post of every KIND (message,
  correct, retract, subject, reaction, marker, chatstate), at once or by
  notify `posted`; the notifies `message` (the room's own too),
  `subject_changed` and `retracted`; the XEP-0425 retraction after
  `moderate`. A retraction, a correction or a reaction names its message by
  id and may carry no thread: the host knows where that message went.
- Not asked for: what belongs to a session's being in the room (presences,
  a join's history and subject, the config change's status message) and
  private messages.
- **The session that sent a post always gets its reflection**, whatever CMD
  answers: a XEP-0045 client shows its message as unsent until it comes. The
  sender's other sessions are CMD's to choose. A moderator's session is not
  such a sender: its answer is the iq's result.
- The answer is intersected with the sessions in the room when it comes: a
  full JID that is none of them is ignored. An empty list is an answer:
  nobody but the sender.
- An error, a refusal, no answer within `-backend-timeout`, or anything
  but a list of full JIDs is logged, and the stanza goes to everyone, as
  without the option.
- `reflected`'s LIVE names those who got it.
- **A host that uses `-audience` must split the archive the same way.** A
  join's history and MAM come from `history`; with `-context 1` and
  `-audience` its CONTEXT names the asking session, and the host leaves out for it what
  `-audience` does not send it live, or the messages come back as
  duplicates with the next join or catch-up.

## Alone

Since 1.5.0 `admit` may answer with `alone 1` in the member dict: this
session is shown its own occupant's presence and nobody else's. It is for a
client that reads a room's members another way (by pages, say) and joins
many large rooms, for which the presences of a join are the greater part of
the traffic. The key is each session's own: another session of the same
member, or anybody else's, that was let in without it is told of everybody
as ever, and where no session has it nothing on the wire differs.

- A session let in alone gets, at its join, its own presence with 110, the
  history and the subject. Later it gets what happens to its own occupant, by
  whichever session of the member's or by the backend: a new show or right,
  a nick change (303, then the new presence), a kick, a ban, the end of the
  room. Of the others it gets no join, no change and no leave, nor the
  presence that otherwise comes before the first message of an occupant not
  shown yet.
- Everything else is as for every session: groupchats, reactions, chat states
  and private messages, both ways. A message from `room/nick` may be from an
  occupant it was never shown: its `<occupant-id/>` and `<nick/>` say who that
  is.
- The room itself knows its occupants as ever, `occupants` is asked for, and
  the others see the session's occupant as they see any.
- Each join takes the answer it gets, a resync (a join again from a joined
  session) too: let in without the key the second time, the session is sent
  every occupant; let in with it, only its own presence. What a client was
  shown before that is no more kept up, as the join's answer is the whole
  of what it is shown.
- It saves traffic and is not access control: the members can still be asked
  for (muc#admin), and messages name their authors.

## The sender's real address

Since 1.5.0 a groupchat can name its author's real JID, as an OMEMO client
wants it in a non-anonymous room. ROOMINFO's `sender_jids 1` asks for it, a
room at a time, and nothing else turns it on. The copy to a session then
ends in

    <x xmlns='http://jabber.org/protocol/muc#user'><item jid='romeo@example.org'/></x>

- **Only to a receiver whose own member dict says `sees_jids 1`**, the
  author's own sessions included. Here a dict that says nothing is a no,
  whatever the room's anonymity or the receiver's role.
- The JID is bare: the member dict's `jid`, else the address the message
  came from. An author with neither (a remote member) is not named. The
  member dict's `item` nodes are in the item as they are in presence.
- It is in every groupchat that has an author: a session's post, at once or
  by `posted`, and the notifies `message` and `retracted` with a MID. The
  room's own messages, the subject and private messages have none.
- **`post`, `-audience` and `reflected` get the stanza without it**, so
  neither an archive nor a copy the backend sends elsewhere (MUC/Sub,
  another room) has the JID unless the backend writes it there, for a
  receiver it has checked itself.
- A join's history and MAM come from `history`, whose stanzas the backend
  may dress for the VIEWER in the same way. For an asker who is shown no
  real JIDs (`sees_jids 0`; without the key, by the room's rule) the service
  takes everything of muc#user out of them.
- What a client writes of muc#user in a message is taken out always, also
  inside a message it forwards (XEP-0297).

## Notifies

    tacky::xmpp::mucservice notify H EVENT ROOM ARG.. ?-viewer JID? ?-opt v ..?
    tacky::xmpp::mucservice state H ready|loading ?-viewer JID? ?-text TEXT? ?-hold-joins MS?

| EVENT | ARGs and options | what the sessions get |
|---|---|---|
| `occupant_changed` | MID INFO (member dict, or "" gone) `-codes -actor -reason -status -affiliation` | its presence (a new one first), or its unavailable with the codes (307, 301, 321, 322, 333), its sessions out; for a member with no session (active elsewhere) the service shows it as an occupant until the notify with "" |
| `affiliation_changed` | JID AFF `-actor -reason -status` | 301 for outcast, 321 out of a members-only room, else its presence again |
| `config_changed` | `-codes {104}` | the status message; the room's info fetched again |
| `destroyed` | `-alternate -reason` | one unavailable with `<destroy/>` each |
| `message` | MID STANZA `-id ARCHIVE-ID -nick -stamp` | the stanza from room/<nick> with the room's identity (the author shown first; a `<nick/>` of the backend's kept, the author's added only without one); MID "" is the room's own message, from the bare room JID |
| `posted` | TOKEN `-id ARCHIVE-ID` or `-condition C ?-text T? ?-app NODE?` | the post answered `{pending TOKEN}` reflected now, or bounced to its sender |
| `nick_changed` | MID NICK | 303 then the new presence (per room: a backend whose nicks span several rooms notifies each of them) |
| `subject_changed` | TEXT `-nick` | the subject message |
| `retracted` | ID `-moderator MID` or `-mid MID`, `-reason` | XEP-0425 retraction by the room, or the author's XEP-0424 |

`state loading` (for one viewer, or for all) answers joins, disco, MAM,
admin and owner requests `service-unavailable` of type wait, never
item-not-found: a gateway whose rooms are not loaded yet, a warm standby.
With `-hold-joins MS` a join waits instead: `state ready` takes it as it
came, and one still waiting after MS is refused so. The `room` answer of a
backend still loading should be that refusal too (`{ok 0 condition
resource-constraint type wait}`), never item-not-found.

## Order and concurrency

Each room (each viewer's room in user scope) has a queue of tasks, run one
at a time in a coroutine; a backend call inside a task waits for its answer.
Presences, messages, admin and owner sets, moderation and notifies are
tasks; disco, MAM, admin and owner gets and vCard gets run beside the queue
(they change nothing), and the self-ping is answered at once from the
service's state. One read may wait: the owner's form asked by a session
whose own join is still in the queue, when the backend answers `room` with
item-not-found or `locked 1`, is asked again behind that join (a room made
by presence); any other answer goes out at once. So a join's answer is
always, in order: XEP-0463 lists (when `<mav/>` asked and the version
differs) → the other occupants' presences → its own presence (110, 201 when
this join made the room, 100 when non-anonymous, 210 when the nick is not
the one asked, the join's id echoed, `<mav until/>`) → the history → the
subject (always, even empty) → live traffic.

## Rules worth knowing

- Join errors carry `<x xmlns='…/muc'/>`, `<error by=room>`, the join's id,
  and XEP-0045's types (not-acceptable is cancel there). A presence without
  `<x muc/>` from outside is kicked (110 307 333). A join again from a
  joined session is a full resync.
- The nick the backend's `admit` gives is the occupant's; when it is no
  valid nick (a resourcepart) the join is refused not-acceptable, never
  taken under the nick asked. Nicks of occupants shown without a session,
  of `set_nick` answers and of renames must be valid nicks too.
- Same bare JID, same nick, several sessions; groupchat goes to all.
- Reflection keeps the client's id, adds `<stanza-id by=room>` (the archive
  id), `<occupant-id/>` and XEP-0172 `<nick/>`; it strips the client's
  occupant-id, stanza-id by the room, muc#user (at any depth), hats, nick, delay and any
  XEP-0425 `<moderated/>` (also inside a `<retract/>`: a moderation is the
  room's), and a `<subject/>` beside a body (a subject change has none).
  Visitors may react, mark and type, not speak; a member without a session
  may post; anyone else not-acceptable.
- Real JIDs (presence `<item jid/>`, the muc#admin role lists) go to a
  receiver whose member dict said `sees_jids 1`, never to one that said
  `sees_jids 0`, whatever its role; a backend that says nothing gets
  XEP-0045's rule (moderators, or everyone in a non-anonymous room). A
  backend whose permission to see JIDs is not the moderator role (a
  projected moderator that may kick but not see JIDs) says it per member:
  this deviates from XEP-0045's "moderators see JIDs" on purpose.
- A groupchat with a body is a message (or a correction) whatever else it
  carries, and needs the right to speak; a `<retract/>` in it is dropped.
  A retraction may carry XEP-0424's fallback body (marked `<fallback
  for='urn:xmpp:message-retract:1'/>`), which the room replaces with its
  own words.
- Corrections and XEP-0424 retractions must be the author's (occupant id,
  from the recent messages or the backend's `author`). The room's archive
  id names its author; a client's id names only the sender's own
  messages, since any member may pick the same id.
- muc#admin: role changes need a moderator, moderator grants an admin, and
  nobody below an admin's or owner's affiliation touches their role;
  affiliation changes need an admin, and owner/admin changes an owner.
  Lists: affiliations to admins (members to members in a members-only
  room), roles to moderators (under `-judge backend` to the room's
  occupants and members, the JIDs in them as presence shows them). XEP-0463's lists on a join go to owners and
  admins only (under `-judge backend`, as `affiliations` with purpose `mav`
  answers), never to a receiver that said `sees_jids 0`; anyone else's
  self-presence carries no `<mav until/>`, so its client asks muc#admin.
- One message carries at most 5 `<invite/>`s (more: policy-violation,
  none relayed).
- A `<decline/>` is relayed only from a JID the room invited (an invite
  the backend took, whoever delivered it) to the one who invited it, once
  and within a week; any other is dropped without an answer.
- MAM is at the room's bare JID only, for anyone who is not an outcast (a
  members-only room: its members).
- Not here: MUC/Sub, XEP-0488 tokens, hats administration, registration,
  voice requests. A backend adds disco features and forms through
  ROOMINFO, and answers other iqs through the component's own `handle`
  (registered before serve).
