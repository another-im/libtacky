# Polls (`urn:fluux:poll:0`, ProcessOne's)

| | |
|---|---|
| **Namespace** | `urn:fluux:poll:0` (elements on a `<message/>`, an IQ payload and a disco feature), ProcessOne's, from Fluux Messenger's "Proto-XEP: Client-Side Polls via Reactions" |
| **Status** | Implemented |
| **Since** | v1.2.0 (in place of libtacky's own `https://ns.another.im/poll/0` of v1.1.5, [poll-0.md](poll-0.md)) |
| **Code** | `tacky/xmpp/messages/polls.tcl` (send, vote, close, results; `ParsePoll`, `OnStored`, `Verify`, `FetchPoll`, `OnResultsQuery`, `Ask`, `PollNode`, `ClosedNode`, `FallbackBody`, `ClosedBody`), `tacky/xmpp/messages/messagestore.tcl` (the `poll` column, `poll_view`), `tacky/xmpp/messages/store/reactionrows.tcl` (`reactionSets`), `tacky/xmpp/messages/store/pollrows.tcl` (`pollRows`, `setPoll`), `tacky/xmpp/messages/message.tcl` (ParseMessage's and ParseCorrection's hooks, OnInserted, EmitReactionPatch), `tacky/xmpp/messages/message/pages.tcl` (`storeFetched`), `tacky/xmpp/messages/mam.tcl` (`-ids`) |
| **Disco feature** | `urn:fluux:poll:0` |
| **Depends on** | XEP-0444 (the votes), XEP-0045, XEP-0421 (the voters and the creator in a room), XEP-0428, XEP-0334 (`<store/>`), XEP-0313 (the poll fetched by id), XEP-0359 |

This is how libtacky speaks a protocol that is not its own. The protocol is
ProcessOne's; where this text and Fluux Messenger's document differ on the
wire, theirs is right. What is libtacky's here is the reading of it: which
checks, which identities, what a host gets, and the one extension (§6).

## 1. Purpose and requirements

Polls in a room, as Fluux Messenger has them: a title, two or more options
each with an emoji, one answer or several, an optional description,
deadline and hidden results; the votes are the XEP-0444 reactions with the
options' emojis, so a client that knows no polls votes by reacting; the
creator closes the poll with the final tally. On 2026-11-02 the user chose
it over libtacky's own https://ns.another.im/poll/0 ("Fluux only"), which is gone.

Requirements:

- A client without the protocol sees the poll and its close as text and
  votes by reacting with an option's emoji.
- A vote is bound to its voter: the XEP-0421 occupant id in a room, the bare
  JID in a one-to-one chat. A claimed name is never an identity.
- Only the creator closes the poll, and a close is checked against the poll
  before it closes anything.

## 2. Version history

- `urn:fluux:poll:0` read and written since v1.2.0. https://ns.another.im/poll/0 (v1.1.5
  to v1.1.21) is neither written nor read since: such a poll is the text of
  its body, its votes nothing; the `poll_vote` table of a 1.1.x store is
  dropped when the store opens, and a 1.1.x backup's `<vote/>`s are skipped.
  A poll row of 1.1.x stays a poll, read with the numbered emojis and its
  closed results.

## 3. Wire format

### 3.1 The poll

```xml
<message type='groupchat' to='room@conference.example.org' id='P'>
  <body>📊 Poll: Lunch?
Pick one
1️⃣ Pizza
2️⃣ Sushi</body>
  <poll xmlns='urn:fluux:poll:0' allow-multiple='true' hide-results='true'
        deadline='2026-11-03T12:00:00Z'>
    <title>Lunch?</title>
    <description>Pick one</description>
    <option emoji='1️⃣'>Pizza</option>
    <option emoji='2️⃣'>Sushi</option>
  </poll>
  <fallback xmlns='urn:xmpp:fallback:0' for='urn:fluux:poll:0'><body/></fallback>
  <store xmlns='urn:xmpp:hints'/>
</message>
```

- Written: a title of 1 to 300 characters, 2 to 20 options of 1 to 100
  characters, a description of at most 1024. The emojis are 1️⃣ to 9️⃣ in
  order unless the sender gives its own (`-emojis`), one emoji each
  (XEP-0444's rule for a reaction), all different; past nine options its own
  are required. `allow-multiple` and `hide-results` are written only when
  true, `deadline` (XEP-0082, to the second) only when set.
- The body is the fallback: `📊 Poll: ` and the title, the description on
  its own line, then each option's emoji and label. The XEP-0428 fallback
  marks it whole; `<store/>` asks for it to be archived.
- Read: `allow-multiple` and `hide-results` true for `true` or `1`. An option
  without an emoji or a label is skipped, and a poll with fewer than two
  left (or more than 20) is no poll: its body is plain text. Text past the
  limits is cut; an unreadable `deadline` is none.

### 3.2 A vote

A vote is the voter's XEP-0444 reaction set on the poll: in a room naming
the poll's stanza-id, in a one-to-one chat its message id (XEP-0444's
rules, as for any reaction).

```xml
<message type='groupchat' to='room@conference.example.org' id='v1'>
  <reactions xmlns='urn:xmpp:reactions:0' id='room-stanza-id-of-P'>
    <reaction>2️⃣</reaction>
    <reaction>👍</reaction>
  </reactions>
  <store xmlns='urn:xmpp:hints'/>
</message>
```

### 3.3 The close

```xml
<message type='groupchat' to='room@conference.example.org' id='c1'>
  <body>📊 Poll closed: Lunch?
1️⃣ Pizza: 3
2️⃣ Sushi: 7</body>
  <poll-closed xmlns='urn:fluux:poll:0' message-id='P'>
    <title>Lunch?</title>
    <tally emoji='1️⃣' label='Pizza' count='3' voters='alice,bob,carol'/>
    <tally emoji='2️⃣' label='Sushi' count='7' voters='…'/>
  </poll-closed>
  <fallback xmlns='urn:xmpp:fallback:0' for='urn:fluux:poll:0'><body/></fallback>
  <store xmlns='urn:xmpp:hints'/>
</message>
```

- `message-id` names the poll by its sender's id for it (the poll's
  origin-id, else its `id`), not the room's stanza-id: Fluux's document
  §8.2.
- libtacky writes one `<tally/>` per option, in option order, with the
  option's label, its count and, when anyone chose it, `voters`: the
  voters' names as the room shows them (nicks), comma-separated.
- Read: a tally without an emoji is skipped, a count that is not a
  non-negative integer is 0, at most 20 tallies.

### 3.4 The results IQ

```xml
<iq type='get' to='alice@example.org/phone' id='q1'>
  <poll-results xmlns='urn:fluux:poll:0' message-id='P' room='room@conference.example.org'/>
</iq>

<iq type='result' to='bob@example.net/pc' id='q1'>
  <poll-results xmlns='urn:fluux:poll:0' message-id='P' closed='false'>
    <tally emoji='1️⃣' label='Pizza' count='3'/>
    <tally emoji='2️⃣' label='Sushi' count='7'/>
  </poll-results>
</iq>
```

An unknown poll is answered `item-not-found` (type cancel).

The IQ is not encrypted. For a poll that went encrypted (its `<poll/>`
inside the envelope) libtacky answers each `<tally/>` with `emoji` and
`count` only, no `label`: the asker holds the option texts from the poll
it read, and matches tallies by emoji (as it does every answer).

Inside OMEMO the `<poll/>`, `<poll-closed/>` and their fallbacks are content:
inside the XEP-0420 envelope of OMEMO 2 with the body; `<store/>` stays
outside. OMEMO 0.3 carries the body alone, which is the fallback text. A
reaction goes as the reactions module sends every reaction: since 1.5.0
inside an OMEMO 2 envelope where every device of the chat is on OMEMO 2, in
the clear where one is on 0.3 alone, as every one was before.

## 4. Processing

### 4.1 Sending (`polls.tcl`)

- `polls send -acc -jid CHAT -question Q -options {..} ?-emojis {..}?
  ?-description D? ?-allow_multiple 0|1? ?-hide_results 0|1? ?-deadline US?
  ?-silent 0|1?`: checked against §3.1, stored first and sent as `message
  send` is; answers the row's stamp. The content is `poll`.
- `polls vote -acc -jid CHAT -id P -choices {..}`: refused for a poll not
  stored, closed, past its deadline, a choice out of range or several on a
  single-answer poll. Our reaction set on the poll becomes our reactions
  that are none of the poll's emojis followed by the chosen options' emojis
  (Fluux's §4.1 and §4.2: what toggling leaves is the host's choice, which
  `-choices` states whole); empty withdraws the vote. Sent and applied as
  `message react` is.
- `polls close -acc -jid CHAT -id P`: only for our own poll: the message of
  §3.3 with the tally as it stands (§4.3), a row of its own, which closes the
  poll here at once (its check, §4.2, passes for ours).
- `polls results -acc -jid ROOM -id P -command CB`: the IQ of §3.4 to the
  creator's real JID, found among the room's occupants by the poll's
  occupant id (else its nick, in a room that vouches for no ids); refused in
  a one-to-one chat and where the room shows no real JID. The answer (only
  tallies of the poll's emojis) is kept on the poll as `answer` and counts
  while no reaction is newer than it; an answer saying `closed='true'`
  closes the poll with those tallies. Answers the Poll; for our own poll at
  once.

### 4.2 Receiving

- A `<poll/>` (§3.1) is content `poll`: the row keeps it in its `poll`
  column. A correction of it by its author (XEP-0308, the rule of every
  correction) replaces the title and options and keeps what came after it
  (closed, results, answer). Fluux sends no such correction (its §11.4).
- A `<poll-closed/>` is a message of its own: a row whose content is `poll`
  with `closes` naming the poll, the tallies as its options, shown on trust
  until checked. When a poll the id names is stored, the close is checked
  (Fluux's §5.6): the same author as the poll (ours to ours; in a room the
  same XEP-0421 occupant id, and in a room that vouches for none the same
  nick; in a one-to-one chat the same bare JID; a poll that came encrypted
  only by a close inside the same encryption, from the same device when
  known, and one read under OMEMO 2 only by a close opened under OMEMO 2),
  the same title, and no tally of an emoji the poll has not (a subset is
  fine). Our own close as `polls close` stores it is ours and checked
  already: it closes our poll whatever it went under (parked while OMEMO
  was not ready, or under 0.3 alone), only ours. Passed: the close is `verified`, and the poll is closed,
  for good, with the close's tallies as its counts (a later close of a
  closed poll changes nothing). Failed: the close is no poll but the text
  of its body.
- A close whose poll is not stored (a late joiner) is checked when a poll
  row naming the id is stored (whatever brings it: a page of the room's
  archive walked back, or the query below). Once a session per poll, the
  chat's archive is asked for it by the `ids` field (XEP-0313 1.1
  §4.1.3; `{urn:xmpp:mam:2}ids` through 1.2.25, which no archive took)
  with `message-id`, `max` 1 (Fluux's §5.7 and §8.1), where the archive's
  disco#info lists `urn:xmpp:mam:2#extended` (an archive without it is not
  asked and the close stays on trust); a result that carries that id (as stanza-id, origin-id or `id`) is
  stored as a page's message is, holes on both sides, and one that carries
  none (an archive that ignored the field and answered with its newest) is
  not stored. An archive that matches the field against its own ids alone
  does not find a poll by its sender's id: the close then waits for the
  poll's page.
- A `<poll-results/>` get is answered for a poll of ours in the room it
  names when the asker's bare JID is the real JID of one of the room's
  occupants as the room shows them now; anyone else, or a poll not ours,
  gets `item-not-found`. A poll of ours that went encrypted is answered
  without labels (§3.4).
- The creator's answer is kept on the poll (`answer`) and counts while the
  poll is open and no reaction is newer than it. An answer saying closed
  closes a poll that came in the clear (where the poll row has the
  creator's occupant id, not a nick match); it never closes one that came
  encrypted: that takes the creator's `<poll-closed/>` inside the same
  encryption. A poll closed by an answer takes the tallies of a verified
  close that comes later (a close of a poll closed by a close changes
  nothing).
- A room's poll of someone else's stored more than a minute after it was
  sent (from an archive, a late join) and not closed has its creator asked
  for the tally, as `polls results` does, once a session, where the room
  shows the creator's real JID.
- Each change emits `polls <Updated> -jid CHAT -timestamp TS -poll POLL`
  and `message <Edited>` of the row: a reaction on the poll that changes
  nothing else too.

### 4.3 The tally, and what a host gets

The reactions on the poll are read per reactor (`message_reaction`, the
newest set per reactor under any of the poll's ids). A reactor votes for
each option whose emoji is in its set; on a single-answer poll for the last
such option in option order alone (Fluux's §7.2: a legacy client's two
reactions count once, as a replaced vote). Reactions of other emojis count
for nothing. `total` is the number of voters (each once).

The counts are the creator's when it gave them: a closed poll's are its
close's tallies (or a 1.1.x poll's closed results); else, while the poll
is open, the creator's answer while no reaction is newer than it; else the
reactions' (so a closed poll whose close gave no tallies shows the
reactions, not an earlier answer).

`Poll`: `id`, `question`, `description`, `options` (each `emoji`, `label`,
`count`, `voters`), `allow_multiple`, `hide_results`, `deadline`, `closed`,
`votes` (voter → option indexes, from the reactions), `total`, `results`
(whether the counts are the creator's), `my_choices`; on a close's row
`closes` and `verified`.

## 5. Business rules

1. A vote is a reaction: it is never a row, unread or notified, and it is
   seen by everyone in the chat. There are no anonymous polls.
2. `hide_results` is the host's to honour: the counts are given whatever it
   says.
3. A close is an ordinary message (unread, notified as the chat's messages
   are), as Fluux Messenger shows it.
4. libtacky enforces the deadline on its own vote only, as Fluux does.

## 6. One-to-one chats (an extension)

Fluux's document is about rooms, and Fluux Messenger draws polls in rooms
only. libtacky carries the same elements on a `type='chat'` message: the
voter is the contact's bare JID, the reactions name the poll's message id,
a close is checked by bare JID. A Fluux Messenger contact sees such a poll
as its fallback text. `polls results` is for rooms (in a one-to-one chat
both ends hold the reactions).

## 7. Security considerations

- A vote is the voter's word bound to its occupant id or JID; the room can
  forge votes, as it can any message. Single-answer voting is the tally's
  rule, not the voter's: a voter's extra reactions count once.
- A close is the creator's word, checked against the poll; one shown on
  trust (its poll not stored) is marked `verified` false, and the host shows
  it as such.
- A results answer is the creator's word, asked of the real JID the room
  shows for it, and only tallies of the poll's emojis are kept.
- The results IQ is answered to the room's occupants only, so a poll's
  tally does not leave the room's members. It is a clear IQ, readable and
  writable by the servers on its path: for an encrypted poll it carries no
  option text, and its word on closing is ignored (only the sealed close
  closes such a poll). Its counts are readable there: where the votes go
  sealed (§3) an answer still shows how many chose each emoji, never who.
- Limits bound what a poll costs to store and draw; the archive and creator
  questions are at most 64 a session.

## 8. Interoperability

- Fluux Messenger: polls, votes, closes and the results IQ both ways in
  rooms, written to its document and its SDK's tests (not yet tried against
  a running Fluux Messenger).
- Clients without the protocol: the fallback texts, and reactions as votes.
- A Telegram gateway maps Telegram polls onto this protocol: the poll as
  `<poll/>` from the poll's author (its occupant id in a room), Telegram
  votes as the voters' reactions, the close (or Telegram's final tally) as
  `<poll-closed/>`; Telegram's anonymous polls and quizzes have no form
  here.
