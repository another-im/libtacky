### Delta Chat

A server that runs a Delta Chat gateway (a server-side component) makes every account a
Delta Chat address: `ann@example.net` is reachable from any Delta Chat app.
The gateway is only the post office. The device does the rest: it holds the
account's OpenPGP key, writes and reads the mail, and encrypts it.

It is off until the user wants it, per account:
`setting set -acc ann@example.net -key chatmail_enabled -value 1`. That turns
the account's OpenPGP key (`ox`) on with it. Off, nothing of it is loaded,
advertised or published, and `chatmail` answers `{TACKY MODULE_OFF chatmail}`.
A build can leave it out (`WITH_CHATMAIL=0`).

- The key: call `ox ensure` after turning it on. It makes the key once and publishes the public half; other
  devices of the account get it when the user has verified them, or with
  the code from `ox backup` (`ox restore`). Show the code once.
- What others see: the public key is on the account's PEP, open to anyone,
  since the gateway puts it into every mail. disco#info names
  `https://ns.another.im/mail/0`, but not OpenPGP for XMPP (XEP-0373,
  XEP-0374) unless `openpgp_enabled` is on too. The one trace of it there is
  `urn:xmpp:openpgp:0:public-keys+notify`, by which this device hears that its
  key was taken off or a contact's revoked. A message under XEP-0374 that
  comes all the same is read.
- Contacts are JIDs of the gateway (`bob\40example.org@delta.example.net`),
  groups its rooms. Somebody on your own server who uses a Delta Chat app is
  such a contact too, once their key is known. Write to them as to anyone: `message send`, files,
  albums, replies, edits, reactions, forwards and retractions all work.
  Polls do not, and a file is at most about 34 MiB: both are refused.
- A file of more than about 140 kB comes from a Delta Chat app in two mails and
  is one message all the same. The words come first, with an attachment whose
  `url` is '' and whose `name` and `size` are what the sender says is to come:
  draw it as a waiting tile. When the file is here the row changes, once
  (`message <Edited>`); the same row changes when the words come after the file.
- A file without a caption is a row with an empty body.
- A text over 128 Ki characters is cut there, and its last line then says so, in
  English and in brackets, with the length of the whole.
- A Delta Chat user may have several mail addresses. They are one contact and
  one chat all the same, known by their key: a message goes to every address,
  and one from any of them is in that chat. `chatmail contact` names the
  addresses (`addrs`).
- Invite and Join: `chatmail invite` gives a code and a link to show as a
  QR code; `chatmail join` takes one scanned or pasted. Both sides end up
  verified (`<Verified>`), told by `verified` of `chatmail contact`. A row says
  `untrusted_sender` when it is not signed by the key known as its sender's: the
  verified one, one accepted, or the first one seen of somebody the user has
  written to. So a contact's messages lose the mark with the first message to
  them, read again. A code
  works for anyone who scans it for 7 days; `invite` again makes a new one.
  A group's code from an app that leaves out the invite number is refused
  (`{CHATMAIL REFUSED v3}`).
- `chatmail prefs` sets what the gateway lets in: classic mail (none,
  contacts, all), strangers' first messages, read receipts.

Nothing is sent in the clear (since 1.5.0), as in Delta Chat itself. You
write to someone once their key is here: after an invite was exchanged
(`chatmail invite`, `join`), or after their first encrypted mail came. A
message to an address with no key is refused before it is written,
`{CHATMAIL NO_KEY address}`: say "exchange invites first"; an ordinary mail
address is not written to from here. A message written while an invite
exchange is still under way waits (the row is `pending` with `fail_reason`
`key`), may be deleted, and leaves in its order when the key is in; after
two days without one it fails. In a chat that was encrypted, with the key
not on this device, a
message fails (`fail_reason` `openpgp`) rather than go in the clear, and
turned off, Delta Chat's encrypted chats can be read and not written to
(`{MESSAGE CARRIER_OFF chatmail}`). A group message is never sent in the
clear. A member of your own server without a key (someone on a plain XMPP
client) does not hold up a group: the message is encrypted to everyone
else, and they get the "encrypted message" notice. A member elsewhere
without a key does: the message fails, naming them.

#### When something is not here yet

A mail that came before the device had the account's key, or whose
ciphertext could not be fetched, is a placeholder: `encryption`
`unreadable:urn:xmpp:openpgp:0`, `unreadable` `waiting`. It becomes the
message, with an `<Edited>` and the chat's `<CatchupDone>`, when the key comes
or the server answers. It may move up to when it was written: then a
`<Removed>` and a `<New>` with the same id follow. It is no new message, so
ring for it no second time. When that is above what the user has read already it
stays unread all the same: `unread_again` `waited`, read like a corrected
message (docs/corrections.md).

A message to a group from somebody not known to be in it waits the same way
in the chat with them, until a member's message says they are. At most 200 of
these wait, 20 of one sender, for 14 days.

`<KeyChanged>` says a contact's mail is signed by another key than before. For
a verified contact nothing changes until the user says so; show it like a
changed safety number. When the contact asked to join by an invite of yours
with the new key, `chatmail accept_key -jid J -fpr F` takes it. A code that
names another key than the one known for its address, verified or not, is refused with
`{CHATMAIL KEY_DIFFERS fpr}`; ask, then `chatmail join -replace_key 1`. Ask it as
an open question, not as a step to confirm: the key held may be a wrong one too
(somebody can write in a person's name before they do), so the answer is to
compare with the person. A join once started takes the code's key for its
address for 7 days, and a code with a key a contact has is a join with that
contact, whatever address it names.

A group you hear of from somebody you never wrote to is shown, but writing
to it fails with `{CHATMAIL GROUP_UNKNOWN}` until a contact of yours writes
there or you join by an invite: its member list is only the stranger's word.

Nothing another part of the library writes goes into an encrypted chat in
the clear, with Delta Chat off either: meeting invitations, group calls,
polls, contact cards and mini-app updates are refused (`{CHATMAIL REFUSED ...}`
or `{MESSAGE CARRIER_OFF chatmail}`). An older libtacky, or another client on
the same account, does not know that rule.

What a contact's key is, and a group's members, each device learns from the
mail itself. A new device knows them once the archive has been read.

#### Calls

A call with a Delta Chat contact is an ordinary call for the host: `calls
start -to <the contact's JID>`, `calls <Incoming>`, `accept`, `reject`,
`hangup`, the same events and the same row in the chat. Only 1:1; a group
has none. Underneath it is three encrypted mails (start, accept, end), as
Delta Chat's own apps send them. It needs the contact's key, so the first
call comes after the first messages.

**On a locked phone a Delta Chat call does not ring.** From outside it is an
encrypted mail like any other, and the key that could tell is closed. You
get the notice of an encrypted message with the sender's name
(`notify <Sealed>`), like for any message, quiet where the chat is muted.
Unlock within two minutes of the call and it rings then, for the time that
is left; later it is a missed call in the chat. There is no option that
makes it ring while locked: every way to do that lets a locked phone open
all Delta Chat mail. Someone who wants every call to ring and trusts their
own server with their mail can let the gateway hold the key instead (its
own setting; mail-0.md "Companion"): the gateway then sees a call and rings
the phone as for any XMPP call. A device that has its own key never takes a
call from a gateway's contact in the clear, locked or not.

Other limits, said plainly:

- A call rings for two minutes from when the caller placed it, by the
  caller's clock, which may be two minutes off either way. A mail that took
  longer does not ring; it is a missed call.
- A call from someone whose key this device does not know yet (nobody you
  wrote to or joined with) does not ring. It shows as a line in the chat.
- Both sides put all their network addresses into the two mails; nothing
  is added later. Where the app or the page holds the connection (the
  `remote` and `host` media backends) `calls <MediaOpen>` says
  `candidate_channel`, and it should speak Delta Chat's two data channels
  (see that event). The library's own media backends cannot, so such a call
  may go through a relay where a direct path would have been found later.
- Your own call placed on another device shows no row on this one.
- A background job that a push woke asks `chatmail judged` before it ends:
  it says how many mails are still being fetched or wait to ring.
- Not tried yet with a real Delta Chat app (2026-12-24): the mails follow
  chatmail core 2.73/2.74's source.

#### Limits

- With Delta Chat turned off for the account, or from a second device that
  does not have it, a message to a gateway's contact whose chat was never
  encrypted goes out as an ordinary XMPP message. The gateway refuses it.
- A second invite exchange with the same contact counts only when its mail
  is dated later than the one that verified them before.
- Messages a device read while Delta Chat was off there show as ones it
  cannot read. Once it is on and the key is there they open in place, and the
  account's own messages of that time are read from the archive. A call that
  was started less than its ring ago, two minutes, rings then: it is still
  going on. Its own
  messages from before the contact's oldest one in a chat, and chats where
  only the account wrote, are not brought back.

- Groups need a gateway of version 0.2: an older one refuses what is sent to
  them.
- A group is joined by a link that has an invite number (`i=`); a contact's
  link works without.
- A contact keeps the address they were first known by as their JID, also when
  they have left it. Messages go to the addresses they have today.
- A message a contact writes from an address where another, verified contact is
  known shows unsigned, in the chat with that other one.
- A contact kept since a 1.3 beta is recognised at a new address only after
  their next signed message.
- With strangers kept out, a stranger's small mail is still decrypted, never
  shown and nothing learnt from it, to see whether a contact wrote it from a new
  address.
- Many addresses together can push older waiting messages out of the 200.
- A contact's list of addresses is their word: it may name some that are not
  theirs, and messages to them, a group's too, then go there as well. No event
  tells of a list that came or changed.
- A message that waited stands where its sender says it was written, by the
  sender's clock; every other one where it came in. So does one from the archive
  whose content is fetched from a link. One the user has passed as a notice
  opens as read.
- What waited in a group's name stays as an "encrypted message" notice in the
  chat with the address it came from, also when that is a contact's new one.
- What somebody wrote to a group before they left waits, and then stays a notice,
  when this device never heard that they were in it (they left over 60 days
  before the first message it has).
- A device whose clock is behind by more than a minute can miss that a member
  just added was removed again.
- A Delta Chat app does not say how large a picture or a video is. A picture's
  `width` and `height` are read from the picture (PNG, JPEG, WebP, GIF); a
  video's are 0, not known, also where the first of its two mails states them.
- No event says that a file which was to come did not: its second mail never
  came, could not be opened, or was signed with another key. The row's
  `timestamp` is when the file was announced, so a host says "to come" while the
  row is younger than 2 days and "the file did not come" after that. The tile
  stays: a file that comes late still fills it, by an edit.
- A message the user deleted before its file came does not come back.
- An older version on another device of the account shows the encrypted steps of
  an invite as messages it cannot read.

#### Other OpenPGP clients

Gajim, Profanity and Dino cannot read Delta Chat mail. The gateway can
translate for them if you turn that on there (mail-0.md "Companion");
this device does nothing different either way.

