### Delta Chat

A server that runs a Delta Chat gateway (a server-side component) makes every account a
Delta Chat address: `ann@example.net` is reachable from any Delta Chat app.
The gateway is only the post office. The device does the rest: it holds the
account's OpenPGP key, writes and reads the mail, and encrypts it.

- The key: `ox ensure` makes it once and publishes the public half; other
  devices of the account get it when the user has verified them, or with
  the code from `ox backup` (`ox restore`). Show the code once.
- Contacts are JIDs of the gateway (`bob\40example.org@delta.example.net`),
  groups its rooms. Write to them as to anyone: `message send`, files,
  replies, edits, reactions and retractions all work.
- Invite and Join: `chatmail invite` gives a code and a link to show as a
  QR code; `chatmail join` takes one scanned or pasted. Both sides end up
  verified (`<Verified>`), which is the lock on their messages. A code
  works for anyone who scans it for 7 days; `invite` again makes a new one.
- `chatmail prefs` sets what the gateway lets in: classic mail (none,
  contacts, all), strangers' first messages, read receipts.

The first message to a new contact goes in the clear, as Delta Chat's do;
after that everything is encrypted. A group message is never sent in the
clear. A member of your own server without a key (someone on a plain XMPP
client) does not hold up a group: the message is encrypted to everyone
else, and they get the "encrypted message" notice. A member elsewhere
without a key does: the message fails, naming them.

#### Companion

An OpenPGP client of the user's (Gajim and Profanity with XEP-0374, Dino
with the older XEP-0027) shares the account's key but cannot read Delta
Chat mail. A libtacky device with the installation setting
`chatmail_companion` set translates for it:

- `ox` (or any true value): XEP-0374; `legacy`: XEP-0027; `both`. Unset or
  `0` is off.
- Every 1:1 mail from a contact goes to the user's other devices again in
  that form, from the contact's JID; files are uploaded again, encrypted.
- What the client writes to a contact's JID is mailed by the companion.
  While no companion is online the gateway answers the client with an
  error after a while.
- The companion hands the gateway each contact's key, so an XEP-0374
  client finds it. A XEP-0027 client has no key lookup: import the key
  from `chatmail contact -jid … -export 1` (field `key`).
- Text and files only: no groups, reactions or receipts.

The gateway can be the companion instead, for users who opt in there
(mail-0.md "Companion").

