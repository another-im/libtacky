# Polls (`urn:tacky:poll:0`)

| | |
|---|---|
| **Namespace** | `urn:tacky:poll:0` (elements on a `<message/>`, and a disco feature) |
| **Status** | Implemented |
| **Since** | v1.1.5 (reserved in the API since v0.9.9-alpha6; urn:tacky: name since v1.0.0-alpha7) |
| **Code** | `tacky/xmpp/modules/polls.tcl` (send, vote, close, `ParsePoll`, `ParseVote`, `ApplyVote`, `MergePoll`, `PollNode`, `FallbackBody`), `tacky/xmpp/modules/message.tcl` (ParsePatch's vote verdict, ParseMessage's and ParseCorrection's hooks), `tacky/xmpp/modules/messagestore.tcl` (the `poll` column, `applyVote`, `votesFor`, `poll_view`), `tacky/core/storage.tcl` (`poll_vote`, CONTENT_SQL) |
| **Disco feature** | `urn:tacky:poll:0` |
| **Depends on** | RFC 6121, XEP-0308, XEP-0359, XEP-0421 (rooms), XEP-0428, XEP-0334 (`<store/>`) |

## 1. Purpose and requirements

Polls in a chat, as Telegram has them: a question, 2 to 12 options, one or
several answers, closed by the author. No XEP covers polls (Goffi announced
one on standards@ on 2025-12-01; nothing was submitted). A gateway to
Telegram maps them both ways, and Telegram's tallies (anonymous polls have no
per-voter data) arrive as the author's results.

Requirements:

- A client without the extension sees the question and the options as text,
  and, with a gateway, live tallies through corrections. It cannot vote.
- A vote is bound to its voter: the bare JID in a one-to-one chat, the
  XEP-0421 occupant id in a room. A claimed name is never an identity.
- Only the author changes the poll.

## 2. Version history

- Reserved at v0.9.9-alpha6 (nothing was ever sent), defined at v1.1.5.

## 3. Wire format

### 3.1 The poll

```xml
<message type='chat' to='bob@example.net' id='P'>
  <body>📊 Lunch?
1. Pizza
2. Ramen
(several answers allowed)</body>
  <poll xmlns='urn:tacky:poll:0' multiple='1' anonymous='0' quiz='0'>
    <question>Lunch?</question>
    <option id='0'>Pizza</option>
    <option id='1'>Ramen</option>
  </poll>
  <fallback xmlns='urn:xmpp:fallback:0' for='urn:tacky:poll:0'/>
</message>
```

- `<question/>`: 1 to 300 characters. `<option/>`: 2 to 12, each 1 to 100
  characters, `id` the option's index from 0, in order.
- `multiple`, `anonymous`, `quiz`, `closed`: `1`/`true` or `0`/`false`,
  absent meaning false. `close-date`: an XEP-0082 date-time at which the
  author said it closes (shown, not enforced).
- The body is the fallback, marked whole: `📊 `, the question, each option
  numbered from 1, and `(several answers allowed)` for `multiple`.

### 3.2 A vote

```xml
<message type='chat' to='alice@example.org' id='v1'>
  <vote xmlns='urn:tacky:poll:0' poll='P'><choice>1</choice></vote>
  <store xmlns='urn:xmpp:hints'/>
</message>
```

- `poll` names the poll: its message id in a one-to-one chat (origin-id, else
  `id`), its room's XEP-0359 stanza-id in a room (the attach-to rule of
  XEP-0367 as anotherim-desktop applies it).
- `<choice/>`: an option id; none withdraws the voter's vote. More than one
  only for a `multiple` poll.
- No body in the clear: a client without the extension shows nothing.
- Under OMEMO the vote carries a body, the vote in words (`📊 Voted: Ramen
  (on: Lunch?)`, or `📊 Withdrew my vote on: Lunch?`) with the XEP-0428
  fallback for this namespace inside the envelope beside `<vote/>`: OMEMO
  0.3 encrypts the body alone, so a device that reads only 0.3 (the
  desktop, Conversations) gets that text instead of an empty message. A
  reader of the extension takes the `<vote/>` and never stores the words.

### 3.3 The author's correction: closed, results

```xml
<message type='chat' to='bob@example.net' id='c1'>
  <body>📊 Lunch? (closed)
1. Pizza: 2
2. Ramen: 5 ✓</body>
  <replace xmlns='urn:xmpp:message-correct:0' id='P'/>
  <poll xmlns='urn:tacky:poll:0' multiple='1' closed='1'>
    <question>Lunch?</question>
    <option id='0'>Pizza</option>
    <option id='1'>Ramen</option>
    <results total='7'>
      <option id='0' voters='2'/>
      <option id='1' voters='5' chosen='1' correct='1'/>
    </results>
    <solution>Ramen is warmer.</solution>
  </poll>
  <fallback xmlns='urn:xmpp:fallback:0' for='urn:tacky:poll:0'/>
</message>
```

- A XEP-0308 correction of the poll by its author carries the whole poll
  element as it now stands. `closed='1'` closes it for good.
- `<results/>` (optional): the author's tally, `total` the number of voters,
  each `<option/>` its `voters`; `chosen='1'` marks the reader's own vote as
  the author knows it (a gateway telling one user), `correct='1'` a quiz's
  right answer once revealed. `<solution/>`: a quiz's explanation, once
  revealed.
- The body is the fallback with the counts, `✓` on a correct option.

Inside OMEMO 2 every element above is content: inside the XEP-0420 envelope
(the `<store/>` and `<no-push/>` hints stay outside). A legacy OMEMO (0.3)
reader gets the fallback body of a poll and the words of a vote (§3.2).

## 4. Processing

### 4.1 Sending (`polls.tcl`)

- `polls send -acc -jid CHAT -question Q -options {..} ?-multiple 0|1?
  ?-anonymous 0|1?`: checked against §3.1's limits, stored first and sent as
  `message send` is; answers the row's stamp. The content is `poll`.
- `polls vote -acc -jid CHAT -id P -choices {..}`: refused for a poll not
  stored, closed, choices out of range or several on a single-answer poll;
  applied to our own row at once (`<Updated>`), then sent.
- `polls close -acc -jid CHAT -id P`: only for our own poll: the correction
  of §3.3 with `closed='1'` (and no results).

### 4.2 Receiving

- A poll (§3.1) that passes the limits is content `poll`; a malformed one is
  the plain text of its body.
- A vote is never stored as a message, counted as unread or notified. It is
  applied to the poll the id names when the voter is identified (a
  one-to-one chat: the sender's bare JID; a room: its occupant id, and a vote
  without one is dropped, as a reaction is), the poll is not closed and the
  choices are valid; the last vote per voter (by stamp) wins. A vote whose
  poll is not stored yet (an archive page walked backwards) is kept in
  `poll_vote` under the id it named, as a reaction is (at most 500 such per
  chat), and counts once the poll arrives. Under OMEMO, a vote
  for an encrypted poll is taken only from inside the same encryption.
- A correction of the poll is taken only from its author (the rule of every
  correction, XEP-0308 and the same encryption and fingerprint for an
  encrypted poll). One carrying `<poll/>` replaces the poll's state; its
  `<results/>` are taken only there. A closed poll never reopens. The row
  does not gain a revision in its history for a results-only change.
- Each change emits `polls <Updated> -jid CHAT -timestamp TS -poll POLL` and
  `message <Edited>` of the row.

### 4.3 What a host gets

`Poll`: `id`, `question`, `options`, `multiple`, `anonymous`, `quiz`,
`closed`, `close_date`, `votes` (voter → choices, when tacky counts),
`counts` and `total` (the author's results when given, else tacky's count),
`results` (whether they are the author's), `my_choices`, and for a quiz once
revealed `correct` and `solution`.

## 5. Business rules

1. Votes, the author's results-only corrections and a poll's close are never
   unread and never notify.
2. `anonymous` is a request to a gateway; a vote sent by tacky is visible to
   the chat whatever it says.
3. tacky creates no quiz.

## 6. Security considerations

- A vote is the voter's word bound to its JID or occupant id; the server can
  forge votes in the clear, as it can any cleartext message.
- The author's results are the author's word; a gateway's results are the
  network's tally, which tacky cannot check.
- Limits bound what a poll costs to store and draw.

## 7. Interoperability

Other clients see the fallback body and, with a gateway, the tallies as edits
of it. A Telegram gateway maps Telegram polls: `<poll/>` to
`InputMediaPoll`, a vote to `messages.sendVote`, the close to
`messages.editMessage`, and Telegram's `updateMessagePoll` to the author's
results correction.
