# Corrections (XEP-0308) on the receiving side

XEP-0308 gives a correction no time of its own and sets no limit on how
old the corrected message may be or how much of it changes. A message
read a month ago can be rewritten without the reader noticing. This is
what libtacky does about it. All of it is receive-side policy: the wire
stays plain XEP-0308, and other clients see nothing different.

## One message, corrected in place

A correction always rewrites the message it names, whenever it comes.
It never becomes a second message. (A late correction as a new reply
row was considered and dropped: a checklist ticked off over two weeks
would turn into a row per edit.) The earlier forms stay in
`message revisions` while `preserve_history` is on, the default.

## The correction's time

`Message.edited_ts` is when the correction the row shows was made, and
each form in `message revisions` has its own `timestamp`. The time
comes, in this order, from

1. the archive: the `<delay/>` of the MAM result that carried the
   correction (our server's archive, or the room's);
2. a XEP-0203 `<delay/>` on the live stanza written by our server or by
   the room (the offline flush, a resumed stream's queue);
3. the moment the stanza reached this device.

A `<delay/>` from anyone else, the sender included, is ignored, so the
sender's clock never counts. A host shows it beside the message's own
time: "01:25 (edited 01:26)", on another day "01:25 (edited 13 Dec)",
in another year with the year.

## Unread again

A peer's correction of a message we have read already makes that
message unread again when it matters:

- **mention**: in a room, it names us where the message did not: a
  mention of us (XEP-0372, XEP-0513) or a reply to a message of ours
  (XEP-0461), by the rule a new message is read by;
- **late**: the correction is stamped more than an hour after the
  message (the installation setting `edit_attention_minutes`, 60 by
  default; 0 turns the rule off);
- **changed**: it rewrites the message, whenever it comes. That is any
  of: an edit distance above 30 % of the longer text
  (`edit_attention_percent`; 0 turns the rule off, with the next two);
  a number that differs ("at 5" to "at 6"); a negation more or less
  ("can" to "can't", "приду" to "не приду").

A typo fixed within the hour stays quiet, as before. So do words added
at the end and nothing else (an answer streamed as corrections, a line
added to a list), a change of case or spacing, a live location's move,
a poll's tally and a bot's keyboard.

The distance is Levenshtein's over the lower-cased text with runs of
white space folded, the common start and end left out first. 30 % is
where a fix ends and a rewrite begins in practice: a typo is a few
percent, a word swapped in a sentence 10 to 20 %, a sentence said
again another way 50 % and more. A very short message crosses it with
one word ("yes" to "no" is 100 %), which is right: that is the whole
message. Past 500 changed characters on both sides the distance is
estimated from the words one side has and the other has not. The
negation words are a short list for English, Russian, Ukrainian,
Estonian and Spanish; it sees a "not" come or go and is no parser.

The row then carries `Message.unread_again` (`mention`, `late` or
`changed`, the first that holds; since 1.5.0 also `waited`, on a message no
correction touched: one that could not be read when it came and, once opened,
moved to when it was written, below what was read already), and

- it counts in `ChatEntry.unread` and in `unread_again`, and in
  `unread_mentions` (a host's mention badge) when it is `mention` alone:
  a late or changed correction is no mention, whether or not the message
  named us before. A row unread again as `mention` that a later
  correction names us in no more becomes `late` or `changed`, or is read
  again when its words are those that were read;
- `message own_read` names the oldest such row (`unread_again_id`,
  `unread_again_ts`), where a view opens as on the first unread;
- `message mark_own_read` naming the row reads it: the field goes,
  `<Edited>` tells the row and `<OwnRead>` the counts;
- `notify <Notify>` tells it once with `edited` and `quiet` set, and
  `mention` for `mention`: at most one alert a message in five
  minutes, by the chat's policy (a mention where mentions come through;
  any other in a chat that tells every message, never in a room on
  mentions only; a silenced chat tells nothing), not while the chat is
  looked at, and only for a correction that comes now.

A message still unread that a room's correction names us in now is told
the same way, as a mention, and counts in `unread_mentions` from then
on; one corrected to name us no more stops counting there. It is told
once: a correction that a catch-up brings is left to the alerts the
catch-up ends with, which tell the message as it is now, and those pass
over a message whose correction was told live. A correction
whose message is not here (older than this device's history) is held
for it and never told; if the message never comes, nothing shows.

Many clients send a correction with the new text and `<replace/>` alone.
One that marks no mention keeps the message's own whose words the new
text still has (a typo fixed in "@ann come here" still names ann), and
one with no `<reply/>` is still the reply the message was. One that marks
any is taken at its word, and one with a `<reply/>` makes the row that
reply. `Message.mentions` follows the words. A
correction that had to wait, for its message or for the room's
disco#info, is read for mentions when it is applied.

Until 1.5.0 every row made unread again counted as a mention and was
told as one, so a room on mentions only rang and showed "@" for an old
message edited there (the app's issue #287).

It is a set of rows beside the read point, not a move of it. The
XEP-0490 read point is linear; moving it back would make every later
message unread. Nothing is published and no XEP-0333 marker is sent.
The state is this device's alone: each device decides for itself from
the same stamps, and reading the row on one does not read it on
another (mentions have no state of their own to sync either; they
follow the read point).

Never marked: our own message; a correction from another device of
ours; a message still unread (it is read as it is now); a correction
stamped at or before our read point (we have read past it, here or on
another device, or it is old history on a new device); a correction
that lost to a newer one.

## What is refused

- **Another sender's.** One-to-one: the bare JID. A room: the XEP-0421
  occupant id; in a room that vouches for none, the nick of an occupant
  present since the message came, live only. A private message: the
  occupant's full JID. An encrypted message is corrected only under the
  same encryption and the same sender key, and one read under OMEMO 2
  only by a correction opened under OMEMO 2: a `<replace/>` beside an
  OMEMO 0.3 ciphertext is the server's to write there (issue #98). A
  message read under 0.3 takes the 0.3 form. A room's correction that cannot
  be proven to be of its sender's own message changes nothing in it and is
  a message of its own; the sender's next corrections of the same message
  go onto that one, so there is one bubble, not one for each (issue #102;
  1.5.0-beta1 dropped them). Two different occupant ids are one person's
  only where the room itself showed the same real JID with both (a service
  may change everybody's ids once); in a room that shows none such an edit
  stays a message of its own. Another refused correction from a peer (a 1:1
  partner naming our message, one the message's encryption does not take)
  is a message of its own too; one from another device of ours naming a
  1:1 partner's message is dropped. In a room whose disco#info
  has not answered on this stream yet, a correction carrying an occupant
  id waits for the answer and is then judged by it.
- **Of a retracted message.** It stays retracted (XEP-0424: a retraction
  covers the message with all its corrections).

A correction that names an earlier correction's id instead of the
message's is not refused. XEP-0308 has senders name the original every
time, but a chain is followed to the message it started from and applied
there in place, by the same rules as any correction: its own time, the
kept forms, the unread-again mark. It never becomes a message of its
own. One that arrives before the correction it names (an archive walked
backwards) is held until that one is applied, as a correction that
arrives before its message is.

## Quotes, forwards, search

A reply's quote (`Message.reply_body`) is what the message said when
the reply was made: the newest kept form stamped at or before the
reply. A correction after the reply does not change the quote; a reply
after the correction quotes the new words. With `preserve_history` off
no earlier form is kept and the quote shows the words as they are. A
forward is a copy and never follows. The search reads the words as
they are now; earlier forms are not indexed.

## Sending

`message edit` corrects any message of ours, however old, and always
names the original's id, as XEP-0308 says. There is no limit and no warning: the reader's
side decides what an old edit deserves.

The correction is the whole message again: the reply it is, its thread,
and since 1.5.0 its mentions, those whose words the new text still has.

## Read markers and receipts

A correction goes out under an id of its own. A peer that marks the
corrected message read (XEP-0333) or answers the correction's receipt
request (XEP-0184) may name that id: the id of a correction of ours
names the message it corrected,
on every device of ours that sent or saw the correction. Our own
`displayed` marker for a corrected message names the id the message
came with, which its sender knows on every device and in every
version. A room's marker names the room's stanza-id of the message,
which a correction does not change.

## Gateways

A gateway's edits (Telegram through tackygram, Matrix through
mod_matrix_gw) arrive as XEP-0308 corrections stamped by our server,
and an encrypted Matrix room's go through the same code, so the same
rules hold. OTR corrections are live-only and stamped on arrival; they
are applied in place and never mark a row.

## Other clients

Checked 2026-12-14. None has a time rule on receiving.

- Conversations: same direction and, in a room, the same occupant id;
  no limit; "edited" icon, the original time; any own text message can
  be corrected (`MessageParser.java`, `ConversationFragment.java`).
- Dino: same bare JID or occupant id; no time comparison anywhere. A
  correction shows as a new message only when its original is not found
  or it is refused; sending is limited to the last message
  (`libdino/src/service/message_correction.vala`).
- Gajim: each correction its own row, linked by the original's id;
  shown with the original's time and a "Message corrected" icon; sends
  only for messages younger than an hour
  (`MAX_MESSAGE_CORRECTION_DELAY = 3600`, `gajim/common/const.py`).
- Matrix has no limit and no edit of an edit; Telegram's limit is the
  server's `edit_time_limit`.
