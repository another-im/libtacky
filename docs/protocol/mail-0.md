# https://ns.another.im/mail/0 — Delta Chat (chatmail) mail relayed by a gateway

Status: Implemented on the device (since 1.5.0; off until the account turns it on), the wire as 1.3.0's betas had it; the gateway is a server-side component of the domain. Code: `tacky/xmpp/networks/deltachat/deltachat.tcl` (the device),
`tacky/xmpp/networks/deltachat/` (the chatmail MIME, Autocrypt, SecureJoin and groups,
no XMPP), `tacky/xmpp/encryption/openpgp/openpgp.tcl` (the user's OpenPGP key, XEP-0373),
`tacky::openpgp` (the cryptography). A gateway that relays this
extension is the mail edge of an XMPP domain: it takes SMTP for the domain's
addresses and sends the domain's users' mail out. libtacky names none.

A user's bare JID is their mail address. A Delta Chat contact
`bob@example.org` is a JID of the gateway's domain D, and a Delta Chat group
is a room of D. The OpenPGP key is the user's (XEP-0373: the public key in
PEP, the secret key on the devices and, encrypted with a backup code, in the
§5 node). The gateway holds no key: it is a courier for the encrypted mail
and renders only cleartext mail itself. The device composes and reads the
chatmail MIME (chatmail spec 0.37), keeps the Autocrypt peer state and runs
SecureJoin.

## Transport: message, not iq

A mail is readable by every device that holds the key, so unlike
https://ns.another.im/mtproto-e2e/0 every mail rides in a `<message>`: the server
archives it (XEP-0313), copies it to the user's other devices (XEP-0280),
pushes it, and a device that was offline reads it from the archive. Nothing
of a mail is kept per user at the gateway once the server took the stanza.
Hints (below) are iqs.

## Addresses

- The contact `bob@example.org` is `bob\40example.org@D` (XEP-0106: the
  whole address escaped into the local part). The device unescapes the local
  part of a JID of D to get the address and escapes an address to write to
  it (deltachat.tcl `JidOf`, `AddrOf`). An address of the user's own domain
  is the user's XMPP contact, and beside that a contact here when a key is
  known for it: somebody who uses only a Delta Chat app on this server. With
  no key known nothing is sent to it here.
- A group (Chat-Group-ID, `[0-9A-Za-z_-]{11,32}`) is the room whose local
  part is the id written so that its case survives a server's folding
  (since 1.5.0-rc1; the library's `jid escape_exact`, megolm-0 1.1's
  rule): a capital is `\xx`, the hex of its byte, everything else of an id
  stands for itself, so `AbC…` is `\41b\43…@D` and `abc…` is `abc…@D`, two
  groups. A local part is read back with `jid unescape_exact` and counts
  only in that one spelling. Until 1.5.0-rc1 the room was the id in lower
  case, and two ids differing in case were one room: a device keeps such a
  room, which its record names, at its old address, and a gateway reads the
  unescaped spelling for rooms that exist, without case as before. A local
  part with `\40` names a contact.
- A person is an OpenPGP key and may have several addresses (below, "Several
  addresses"): one contact JID, of the address the device first knew.
- The user's own address is the bare JID, lower-cased.
- Message-IDs (`id` below) are RFC 5322 msg-ids without the angle brackets.

## Discovery

- D, every contact JID and every room advertise `https://ns.another.im/mail/0` in
  disco#info (so the contacts' XEP-0115 caps carry it). A device treats a
  1:1 chat with a contact of such a domain, or a room of it, as a *mail
  chat* (mtproto.tcl `Capable`, `DiscoDomain`, as mtproto.tcl's).
- The device advertises `https://ns.another.im/mail/0` in its caps while the
  account has Delta Chat on (its setting `chatmail_enabled`, off by
  default). With it off a `<mail>` is an unknown element: the stanza is
  stored as any other client would, the body or the XEP-0380 notice. A
  notice opens in place once the module is on and the key there.
- A device remembers a gateway it found, so that a chat there is a mail
  chat before the next session's disco#info has answered.

### The account's own gateway

Saying the feature makes a domain a mail gateway for the device: its
contacts are mail chats and its `<mail/>`s are mail. Nothing more. The
account's **own** gateway is the one its own server lists (disco#items)
with the feature: the user's rooms, invites and joins are there, and the
hints about the user go there alone (`<key/>`, `<members/>`, `<name/>`,
`<avatar/>`, `<invite/>`, the prefs). Another domain that says the feature
(a second one the server lists, a name under the server's domain that a
chat names) serves its own contacts and is sent none of these. With two
listed the device picks once, the first by name, and keeps the choice while
the server lists it (`chatmail status` `gateway`, `gateways`). A group
recorded at a domain stays there; a group first heard of is at the
account's own gateway, whichever gateway's contact brought its mail. With
none listed the account has no gateway (`{CHATMAIL NO_GATEWAY}`).

## Gateway → device: a mail that came in

Every mail the gateway let in, as a `<message>` to the user's bare JID:
`type='chat'` from the contact's JID for a 1:1 mail, `type='groupchat'`
from `<group>@D/<nick>` for a group mail (the room's occupants; the sender's
address is `<mail from>`, never the nick).

```xml
<message type='chat' from='bob\40example.org@delta.example.net' to='ann@example.net'
         id='Mr.Xa7…@example.org'>
  <mail xmlns='https://ns.another.im/mail/0' id='Mr.Xa7…@example.org' from='bob@example.org'
        date='2026-11-17T12:00:00Z' received='2026-11-17T12:00:03Z' size='4711' group='abcDEF12345'? chat='true' classic='false'>
    <to>ann@example.net</to>
    <header name='Autocrypt'>addr=bob@example.org; prefer-encrypt=mutual; keydata=…</header>
    <header name='Chat-Version'>1.0</header>
    <header name='In-Reply-To'>Mr.Abc…@example.net</header>
    <auth spf='pass' dkim='pass' domain='example.org'/>
    <encrypted>base64 of the OpenPGP message</encrypted>
  </mail>
  <encryption xmlns='urn:xmpp:eme:0' namespace='urn:xmpp:openpgp:0' name='OpenPGP'/>
  <body>Encrypted message from Delta Chat</body>
  <origin-id xmlns='urn:xmpp:sid:0' id='Mr.Xa7…@example.org'/>
  <store xmlns='urn:xmpp:hints'/>
</message>
```

- `<mail>` attributes: `id` the Message-ID; `from` the envelope sender's
  address (the `From` addr-spec, lower-cased); `date` the outer `Date`
  (RFC 3339, UTC), random within days on an encrypted mail; `received` when
  the gateway got the mail, by its clock (RFC 3339; since 1.5.0, a gateway
  may leave it out); `size` the mail's size in bytes; `group` the group id when
  the gateway found one (`Chat-Group-ID`, or the `Gr.<id>.` Message-ID);
  `chat` `true` when `Chat-Version` was present; `classic` `true` for mail
  without it. Unknown attributes and children are ignored.
- `contact='true'` on a `<mail>` to the device (since libtacky 1.5.0): the
  sender is a contact of the user's. The gateway puts an empty
  `<mail contact='true'/>` into the presence `subscribe` it sends for a
  contact too, which libtacky then approves without a question, also before
  the user's subscription to the gateway itself is through. A message the
  gateway opened itself, which goes out as an ordinary chat message, may carry
  the same empty `<mail contact='true'/>`: it stays the plain message it is. Left out for a stranger, or where the
  gateway does not know. Being registered with the gateway makes nobody a
  contact, since anybody can write a mail: with messages from strangers off
  libtacky shows a mail with this word, or one from somebody in the roster,
  written to first or met by an invitation, and drops the others until their
  sender is let in. The gateway sends no contact request and no roster push
  for a stranger; libtacky asks the user itself, once, at a stranger's first
  mail. The yes is a presence `subscribe` (and `subscribed`) to the sender's
  address, which makes them a contact at the gateway.
- `<to>`: one per recipient the envelope named (the gateway's own users and
  the others the mail was addressed to), lower-cased addr-specs.
- `<header name='…'>value</header>`: the outer headers the device needs,
  as received (unfolded, RFC 2047 left as is): `Autocrypt`, `Secure-Join`,
  `Secure-Join-Invitenumber`, `Chat-Version`, `In-Reply-To`, `References`,
  `Subject`, `Chat-Group-ID`, `Chat-Group-Name`,
  `Chat-Disposition-Notification-To`, `Ephemeral-Timer`, and
  `Autocrypt-Gossip` (repeated, one element each). A header may repeat.
  Anything else is optional.
- `<auth spf dkim domain/>`: the gateway's SPF and DKIM verdicts (`pass`,
  `fail`, `none`) and the domain they were checked for. A device reads no
  outer `Autocrypt` header of a mail whose `dkim` is `fail`, and the inner one
  of such a mail changes no key held for the sender.
- **Encrypted mail** (`multipart/encrypted`, RFC 3156): `<encrypted>`
  holds the second part (`application/octet-stream`, the OpenPGP message)
  in base64, in its ASCII armor as the mail has it or binary (a device reads
  both, and sends binary: the gateway armors what goes out), when it is at most 64 KiB, else
  `<encrypted url='https://…' size='n'/>` names a blob the gateway put into
  the server's XEP-0363 upload service (ciphertext; the device fetches it
  with the account's HTTP, at most `size` bytes and at most the account's
  download bound, and decrypts). `<encrypted size='n'/>` with neither is a
  ciphertext the gateway could not hand on: the device keeps the mail as
  its notice. The XEP-0380 `<encryption>` and the fallback
  `<body>` are for other clients; a libtacky device stores the row from the
  decrypted content (below) and never from the hint.
- **Cleartext chat mail and classic mail**: the gateway renders it as plain
  XMPP so that any client reads it: `<body>` (the footer after `-- ` cut;
  for classic mail the Subject as the first line, HTML made text, quotes
  cut), files by XEP-0066 + XEP-0447, a reply by XEP-0461, a reaction by
  XEP-0444, an edit by XEP-0308, a deletion by XEP-0424, an MDN by XEP-0333
  `<displayed/>`. The `<mail>` element rides along: the device only feeds its
  Autocrypt state from it (and learns the Message-ID of the row).
- The stanza's `id` and its `<origin-id>` are the Message-ID, so a
  reference by XEP-0461/0444/0308/0424/0333 to a mail (the device's or the
  gateway's) names the Message-ID. The server stamps `<stanza-id>` as usual.
- Beside `<mail>` a contact's message may carry its name (`<nick>`,
  XEP-0172), and a cleartext mail handed on over 30 s after it was sent a
  `<delay>` (XEP-0203); an encrypted one never, its time is `received`.
- A mail sent by the user from another mail client (or from a Delta Chat
  app holding the same key) never reaches the gateway as incoming.

## Device → gateway: a mail the user sends

A `<message>` from the user's device to the contact's JID (`type='chat'`)
or the room (`type='groupchat'`):

```xml
<message type='chat' to='bob\40example.org@delta.example.net' id='Mr.Qz9…@example.net'>
  <mail xmlns='https://ns.another.im/mail/0' id='Mr.Qz9…@example.net'>
    <to>bob@example.org</to>
    <header name='In-Reply-To'>Mr.Xa7…@example.org</header>
    <header name='References'>Mr.Xa7…@example.org</header>
    <encrypted>base64 of the OpenPGP message</encrypted>
  </mail>
  <encryption xmlns='urn:xmpp:eme:0' namespace='urn:xmpp:openpgp:0' name='OpenPGP'/>
  <origin-id xmlns='urn:xmpp:sid:0' id='Mr.Qz9…@example.net'/>
  <request xmlns='urn:xmpp:receipts'/>
  <store xmlns='urn:xmpp:hints'/>
</message>
```

- `id` on `<mail>` (also the stanza `id` and `<origin-id>`): the
  Message-ID the device chose, `Mr.<rand>@<user's domain>`, `<rand>` at least
  11 characters of `[0-9A-Za-z_-]`. In a group too: the room is the stanza's
  `to`, and the outer mail names no group. (`Gr.<group id>.<rand>@<user's
  domain>`, which the 1.3 betas wrote in a group, is taken as well, and read.) The gateway writes this Message-ID (the
  device also put it inside the encrypted part, RFC 9788, and the user's
  other devices learn it from the carbon). A gateway refuses another shape
  or a Message-ID it has sent already (`bad-request`), and writes its own
  when `<mail>` has no `id`. A device retrying a mail that failed sends the
  same Message-ID again (the row is keyed by it on every device of the
  user); the gateway takes it as a new attempt, since the first one ended.
- `<to>`: the recipients' addresses, one each. For a 1:1 mail it may be left
  out (the contact); a contact with several addresses has one `<to>` for each,
  the stanza going to the one contact JID. In a group: every address of every member but the user, own-domain
  members included (the gateway delivers those over XMPP or drops them, never
  by SMTP).
- `<from name='Ann'/>`: the display name for the outer `From`, for
  **cleartext** mail only. An encrypted mail carries no name outside: the
  name is in the protected `From` inside.
- `<header name='…'>`: what the outer message needs beyond what the gateway
  writes: `In-Reply-To`, `References`, and for a cleartext group mail
  `Chat-Group-ID` and `Chat-Group-Name`; for the cleartext SecureJoin step
  `Secure-Join` and `Secure-Join-Invitenumber`; for a cleartext mail any
  `Chat-*`, `Autocrypt-Gossip` or `Ephemeral-Timer` it needs. Names outside
  `Chat-*`, `In-Reply-To`, `References`, `Secure-Join*`, `Autocrypt-Gossip`,
  `Ephemeral-Timer` are refused (`bad-request`).
- Exactly one body source:
  - `<encrypted>base64</encrypted>` (the OpenPGP message, at most 64 KiB) or
    `<encrypted url='https://…' size='n'/>` after the device's own XEP-0363
    upload: the gateway wraps it as `multipart/encrypted` (RFC 3156) with
    `Subject: [...]`, `To: "hidden-recipients": ;` (the envelope keeps the
    recipients), and the outer `From` the bare address.
  - `<mime>base64</mime>`: a cleartext MIME entity the device composed (its
    own `Content-Type` and body: `text/plain`, `multipart/mixed`, an RFC 9078
    reaction, an RFC 8098 MDN), used as the mail's body as given. A
    libtacky device composes one mail in the clear only (since 1.5.0): the
    legacy `vc-request`/`vg-request` step. To a contact it has no key for
    it writes nothing ({CHATMAIL NO_KEY}); while a SecureJoin with them is
    under way the message waits on the device for the key. `<mime>` is
    for **text alone**: it never carries a file, so it stays small.
  - neither: the gateway composes the cleartext MIME itself from the
    stanza's `<body>`, XEP-0066/0447 files (which it fetches), XEP-0461,
    XEP-0444, XEP-0308, XEP-0424 and XEP-0333. That is an ordinary XMPP
    message of any client (no `<mail>` at all); until 1.5.0-rc1 also a libtacky
    device's cleartext mail **with a file**: the device uploaded the file as
    it is to the user's own XEP-0363 service and sends the plain form (the
    body, `<x xmlns='jabber:x:oob'>` and `<file-sharing/>` with the url)
    with a `<mail>` carrying only its `id`, `<to>`s, `<from name/>` and the
    `<header>`s (`Chat-*` such as `Chat-Content: sticker` or
    `Chat-Voice-Message`, `In-Reply-To`, `References`); the gateway writes
    those headers into the MIME it makes.
- The gateway writes `From`, `To` (cleartext), `Date`, `Message-ID`,
  `Subject` (`[...]` for encrypted; `Message from <name>` or the group's name
  for cleartext), `Chat-Version: 1.0`, `MIME-Version`, `Autocrypt` (the
  user's key from PEP, `prefer-encrypt=mutual`), DKIM-signs and queues. The
  outer `Date` of an encrypted mail may be any time within the last 7 days
  (the chatmail header confidentiality policy); the true one is inside.
- `<body>`: only for a mail without `<mail>` or with `<mime>` (the text, for
  the user's other clients and the archive). An encrypted mail carries none:
  the user's libtacky devices render it from the ciphertext (encrypted to
  the user's own key too), other clients show the XEP-0380 notice.
- The gateway answers when the mail's fate is known: a XEP-0184
  `<received id='<stanza id>'/>` from the contact or room to the sending
  full JID when the recipients' MX took it (once per message, at the first
  MX), and a `<message type='error' id='<stanza id>'>` with the condition
  (below) and `<text>` naming the remote answer when it finally did not.
  After a restart the gateway may know no more which device sent a mail: a
  1:1 mail's answer then goes to the bare JID, a group mail's is the room's to
  tell. The Message-ID does not say which of the two a mail is.
- One message holds at most 512 children and 4096 elements.

### A mail worth nothing later: `expires`

`<mail expires='SECONDS'>` on a mail the device sends (a whole number, 1 to
172800): the gateway stops trying to deliver it after that many seconds and
answers `remote-server-timeout`. Without it the usual two days hold; an
older gateway ignores it. The device sets 120 on the three mails of a call
(below, "Calls").

### Local members

A group mail is always encrypted, to every member with a key and to the
user's own key. A member of the user's own domain (the address's domain is
the account's, which the gateway serves) may have no key: a plain XMPP
client. Such a member does not block the send: the device leaves them out
of the encryption but still lists them in `<to>`, and the gateway, which
never mails an own-domain address, hands them the same ciphertext over XMPP
(their client shows the XEP-0380 notice). A **remote** member without a key
still blocks: the row fails with "no key yet for <address>", naming the
remote members alone, and nothing goes out. `Autocrypt-Gossip` carries only
the members with keys. Once a local member's key is known, the next mail is
encrypted to it too.

### Several addresses

Delta Chat lists a person's addresses in their key, by the notation
`relays@chatmail.at` (comma-separated) of its direct key signature (chatmail
core src/key.rs, src/pgp.rs).

- The device mails all of a key's list, five at most, and only its list where
  it has one, once the key is proven the contact's: by a mail they signed (not one
  whose `dkim` is `fail`) or by SecureJoin. The list of a key from a header in
  the clear, from gossip or from a contact card moves no mail. A mail has at most 480 `<to>`, everybody's first address before
  anybody's second.
- A mail is of whoever signed it. From an address of no contact, or another
  contact's, it comes from that address's JID like any mail; the device files
  it in the chat of the contact whose key signed it. An address in a list is
  its holder's claim: it proves nothing of who writes from there, and no two
  contacts become one by an address.
- A *keyupdate* (core src/keyupdate.rs) is an encrypted mail nobody signed, a
  `multipart/report` that names no message, with the new key in its
  `Autocrypt` header inside. It is the one unsigned mail that teaches
  something, and only addresses: of a key the device holds (the same primary
  fingerprint), by a direct signature of that key that verifies and is newer
  than the one known. The key itself stays as it is kept, so nothing left out
  of that copy (a revoked subkey) and no longer expiry comes with it; a
  revoked key teaches nothing. It is no row.

### What the device puts inside an encrypted mail

The OpenPGP message (signed with the user's key, encrypted to every
recipient's key and to the user's own key) holds the whole chatmail MIME
with RFC 9788 header protection: the inner entity's `Content-Type` carries
`protected-headers="v1"; hp="cipher"`; its headers are `From` (with the
name), `To` (the members), `Date` (true), `Message-ID`, `Subject`,
`Chat-Version`, every `Chat-*` header, `Secure-Join*`, `In-Reply-To`,
`References`, `Autocrypt` (the user's key, `prefer-encrypt=mutual`),
`Autocrypt-Gossip` (in groups and SecureJoin messages: one per recipient,
the recipients' keys), in a group the member list (below), `Ephemeral-Timer`,
`Chat-Disposition-Notification-To`,
and `HP-Outer: Subject: [...]`, `HP-Outer: To: "hidden-recipients": ;`,
`HP-Outer: Message-ID: <…>` for the headers the gateway writes outside.
The gateway never sees any of them.

A group mail states the member list as Delta Chat does (chatmail core
src/mimefactory.rs), so that it settles whatever order the mails come in:

- `To`: every member but the user (the user alone when nobody else is left).
  A member the mail removes is mailed, so in `<to>`, but not in `To`.
- `Chat-Group-Past-Members`: who was removed in the last 60 days.
- `Chat-Group-Member-Timestamps`: unix seconds, for each address of `To` when
  they were added (0 when nobody said), then for each past member when they
  were removed. Left out when no member's mail came for 60 days: a list from
  a restored backup is no news.
- `Chat-Group-Member-Fpr`: the fingerprints of the keys the mail is encrypted
  to, in the order of `To`, then the past members' when all are known. Left
  out when a member of `To` has no key (a local member, above): a reader
  matches them by their places.

A mail that adds or removes somebody names their key beside the address
(`Chat-Group-Member-Added-Fpr`, `Chat-Group-Member-Removed-Fpr`), and a
removal is of the member with that key where it names one. The name goes with
`Chat-Group-Name-Timestamp`, when it was given: the newest wins, whichever
mail comes last, and of two given at one time the lesser. A mail that states
no time renames only when it says so (`Chat-Group-Name-Changed`), as of its
Date.

One difference from core is meant: a core whose own list was not confirmed for
60 days takes the next member's `To` for the list. The device does not; it
only stops stating times, and goes on merging what members state.

## Device → gateway: hints

`<iq type='set'>` from a device of the user (the gateway takes hints only
from the user's own full JIDs; the bare JID is the account), payload in
`https://ns.another.im/mail/0`, answered by an empty `result` or an error:

| to | child | meaning |
|---|---|---|
| a contact | `<name>Bob Example</name>` | the display name the device read from a decrypted `From` (or a contact card). The gateway shows it (roster name, vCard `FN`, nick in rooms). Empty clears |
| a contact | `<avatar type='image/jpeg' sha1='hex'>base64</avatar>` or `<avatar/>` | the profile image the device read (`Chat-User-Avatar`), at most 64 KiB; empty clears. The gateway publishes it (XEP-0084, XEP-0153) |
| a room | `<members><member fpr='HEX' name='Bob'><addr>bob@example.org</addr><addr>bob@relay.example</addr></member>…</members>` | the group's member list the device read (the sender, `To`, `Chat-Group-Member-Added/-Removed`); replaces the gateway's occupants. A member is a key with its addresses, the first the one of their contact JID (the occupant's); one without a key known is `<member addr='…' name='…'/>`. The user is left out. To a gateway that answers `bad-request` the device tells every member the second way, for the session |
| a room | `<name>Our Group</name>` | the group's name (`Chat-Group-Name`): the room's name and subject |
| a room | `<avatar …/>` | the group's image (`Chat-Group-Avatar`), as above |
| D | `<prefs classic='none\|contacts\|all' strangers='true\|false' mdn='true\|false'/>` | the user's settings (frames `prefs.set`); any attribute may be left out. `<iq type='get'>` with `<prefs/>` answers the current ones in the same element |
| D | `<invite inv='INVITENUMBER' expires='unix seconds' group='id'?/>` | a SecureJoin code the device made: a cleartext `vc-request`/`vg-request` naming `inv` gets in until `expires` (at most 7 days; at most 16 live per user; `inv` at most 128 characters) |
| D | `<key/>` | the user published (or removed) a key: the gateway reads PEP again at once |

Errors: `bad-request` (malformed, a value out of range), `forbidden` (not the
user's own device, or a domain the gateway does not serve), `item-not-found`
(no such room for the user), `not-acceptable` + `<too-large/>` (an avatar
over the bound), `resource-constraint` (too many live invites),
`service-unavailable` (the gateway's mail engine is down: retry later).

## Companion

The user's other OpenPGP clients cannot read Delta Chat's MIME: Gajim and
Profanity speak XEP-0374 (`<openpgp xmlns='urn:xmpp:openpgp:0'>` around a
`<signcrypt/>`), Dino the older XEP-0027 (`<x xmlns='jabber:x:encrypted'>`).
The gateway can translate for them: the *companion*. It exists only at the
gateway; a device keeps none.

- **Opt-in at the gateway**, per user (its ad-hoc command); off by default.
- **The gateway holds a companion key** for that user: it makes the key
  pair, adds the public key to the user's XEP-0373 list (beside the
  clients' own keys, which it never removes) and puts it in the user's
  Autocrypt header, so contacts encrypt to it. It decrypts the user's mail
  with it, reads it with the packages a device uses
  (`tacky::xmpp::chatmail`, `tacky::xmpp::ox`) and delivers it
  to the user's clients encrypted to their own keys, written as GnuPG
  reads it (v3 PKESKs, SEIPDv1). What a client writes to a contact's JID
  it opens, and mails encrypted to the contact and signed with the
  companion key. The gateway reads that user's messages: the trade-off the
  opt-in names.
- **What the device sees: nothing new.** No hint of this protocol is
  involved. A message with `<mail/>` is chatmail's as before; an
  `<openpgp/>` from a contact's JID is an ordinary XEP-0374 message to the
  device (module `ox`), whose key is one of the user's.

The gateway's own documentation has the details.

## SecureJoin through the gateway

The steps are Delta Chat's (securejoin.delta.chat; chatmail core
src/securejoin.rs); the gateway relays them as any mail. There are two ways
in. Since 1.5.0 a contact's code (`v=3`) is answered by SecureJoin v3, whose
every step is an `<encrypted>` mail like any other. A group's code, and any
without `v=3`, goes the classic way, with one rule for the gateway: its first
step is cleartext, so it gets in only for an announced INVITENUMBER.

**SecureJoin v3** (a contact alone):

1. The inviter's code is the classic one with `v=3`, which core writes as
   `https://i.delta.chat/#<FPR>&v=3&i=<inv>&s=<auth>&a=<addr>&r=<more>&n=<name>`:
   `r` further addresses of the inviter, five in all with `a`; `i` may be
   missing.
2. The joiner's device sends `Secure-Join: vc-request-pubkey` with
   `Secure-Join-Auth`, to every address of the code (one `<to>` each, the
   stanza to the first's contact), encrypted under the passphrase
   `securejoin/<FPR>/<auth>` (the fingerprint in capitals; a salted S2K, SEIPD
   version 2), unsigned and with no key of its own.
3. The inviter's device finds the invite whose passphrase opens it, checks that
   the AUTH inside is that invite's and the `From` inside the sender's, and
   answers `vc-pubkey` under the same passphrase, signed, with its key in the
   `Autocrypt` header inside.
4. The joiner's device takes the answer from any address of the code, dated after
   the join, signed by the key it brings, when that is the code's. From here on
   it is steps 4 to 6 below. The request named no key: the first one that comes
   back with the AUTH from that address is the one it stood for.

A mail under a passphrase is never a row, and one no open join or invite
of the device opens is dropped: another device of the user's may have the
code. A device tries only a single salted passphrase, the form core writes,
since each such mail is tried with every open invite.

**The classic exchange:**

1. The inviter's device makes INVITENUMBER and AUTH (random, 16 bytes,
   base64url without padding) and the code
   `OPENPGP4FPR:<FPR>#a=<addr>&n=<name>&i=<inv>&s=<auth>` (a group adds
   `&g=<group name>&x=<group id>`; values percent-encoded; shown also as
   `https://i.delta.chat/#<FPR>&a=…`), sends `<invite inv expires/>` to D and
   keeps the pending invite 7 days.
2. The joiner's device parses the code (either scheme) and sends a cleartext mail:
   `<mime>` a `multipart/mixed` with a `text/plain` part `Secure-Join:
   vc-request` (or `vg-request`), and `<header name='Secure-Join'>` +
   `<header name='Secure-Join-Invitenumber'>`; no name. The gateway adds the
   joiner's `Autocrypt` header.
3. The inviter's device checks INVITENUMBER, learns the joiner's key from
   `Autocrypt`, and sends an encrypted `vc-auth-required` (`vg-auth-required`).
4. The joiner's device checks the inviter's fingerprint against the code's
   (the signature's key), and sends encrypted `vc-request-with-auth`
   (`vg-…`) with `Secure-Join-Auth` and `Secure-Join-Fingerprint` (its own).
5. The inviter's device checks AUTH and that the fingerprint is the signing
   key's, marks the joiner verified, and sends `vc-contact-confirm` (a group:
   adds the joiner and sends `vg-member-added` with
   `Chat-Group-Member-Added` to the whole group).
6. The joiner's device marks the inviter verified (group: on
   `vg-member-added` naming itself).

An invite code, its INVITENUMBER and AUTH, stays good for any number of
joiners until it expires (7 days), as Delta Chat's QR codes do; `chatmail
invite` again makes a new one (a device keeps its 16 newest).

Every step encrypted to a key carries `Autocrypt-Gossip` for its recipient (Delta
Chat ignores a step without the recipient's own key gossiped). A device
answers each step only once per invite; every step is a `chatmail
<SecureJoin>` event for the host, and no step is a row in the chat: the
cleartext `vc-request` reaches the device with its `Secure-Join` and
`Secure-Join-Invitenumber` headers among the `<mail>`'s and its body is not
stored. For a group the joiner's steps go to the inviter's contact JID (not
the room), and the inviter's `vg-member-added` is the group's member-added
mail itself (encrypted, to the room, every member gossiped), which also
carries `Secure-Join: vg-member-added` for older chatmail cores. A group's code
with `v=3` and an `i=` is answered with this classic exchange (Delta Chat
still takes it); one without an INVITENUMBER needs v3 for a group, which this
version does not speak (`{CHATMAIL REFUSED v3}`).

## Receipts

A Delta Chat read receipt is an RFC 8098 MDN. For cleartext mail the gateway
turns XEP-0333 `<displayed/>` into one and back. An encrypted mail's MDN is
the device's: an encrypted `multipart/report` mail it sends when the user
displays a message that asked (`Chat-Disposition-Notification-To` inside),
never a XEP-0333 marker; an incoming one becomes the `<displayed/>` of the
message it names on the device. One receipt may name several mails read
at once (`Original-Message-ID` and `Additional-Message-IDs`): `displayed` is
then of the newest. A group mail's receipt goes to its sender alone.

## Files

- A photo is always over 64 KiB, so the url form is the common case: the
  device puts its ciphertext (the whole OpenPGP message, as one `.pgp`
  file) into the user's own XEP-0363 service and sends
  `<encrypted url size/>`; the gateway fetches it (its `fetch.allow` learns
  the slot). The other way the device fetches the gateway's url, bounded by
  `size` and by 48 MiB, three at a time. A mail it cannot fetch is kept as
  a placeholder and asked for again at the next sign-in, until the server
  says it is gone.

- Inside an encrypted mail a file is a MIME part of the encrypted message
  (so the device's `<encrypted>` grows past 64 KiB and goes by `url`).
  The device stores a received file as it stores an OMEMO file it decrypted
  (sealed at rest unless the user keeps attachments decrypted).
- Core sends a file of more than 140 000 bytes as two mails. The first has the
  text and, inside the encryption, `Chat-Post-Message-ID` (the Message-ID of the
  second) and `Chat-Post-Message-Metadata` (JSON: `size`, `filename`, ...). The
  second has the file, an empty text and `Chat-Is-Post-Message: 1`, which is
  outside too. The gateway hands on both as any mail, in either order. The device
  makes one message of them, only when one key signed both and both are of one
  chat, and shows the metadata's name and size until the file is there; it
  decides nothing by them. Replies, reactions and deletions name the second.
- A cleartext mail's files are the gateway's (XEP-0066 + XEP-0447 through
  the user's upload service).
- An `<encrypted url>` is always https (or what the user's own upload
  service hands out) and names ciphertext only.

## What the device trusts

The gateway is the adversary the device defends against, so on an
encrypted mail the device takes nothing of the gateway's but the envelope:

- The headers are the inner, protected ones alone (RFC 9788); the outer
  `<header>`s of an encrypted mail fill in nothing, and its outer
  `Autocrypt` header is not read. Outer `Autocrypt` counts for cleartext
  mail only; two `Autocrypt` headers count for none.
- A chat in which an encrypted mail came or went takes no cleartext mail
  from the device any more, whatever this device knows of the contact's
  key, whether or not its gateway answers, and with Delta Chat off: the
  message fails, or is refused.
- What a mail teaches (a key, a group's members and name, a SecureJoin
  step) it teaches once, by its Message-ID, live or from the archive, and
  in the order of the signed Dates: a mail replayed or read late undoes
  nothing a newer one settled.
- One mail is bounded: 48 MiB, a plaintext at most 32 times its ciphertext
  (or 1 MiB), nesting 8 deep, 128 entities, 2 MiB of headers in all, 1000
  addresses; what is over is refused whole and kept as the notice. So are
  the peers (5000), groups (2000, 1000 members each) and receipts (1000) a
  device keeps.
- A signature counts only when it verified (`valid`), against the sender's
  key held here, or else against the mail's own inner `Autocrypt` key for the
  sender (a first contact, a changed key) -- that fallback never for a sender
  with a verified key, and a key first seen in the mail signs only that row:
  it authorizes no group change and no gossip. The outer `Autocrypt` of a
  cleartext mail gives a key where none is held and never replaces one: a
  contact's new key comes in a mail it signed, or by SecureJoin, and the host
  is told (`<KeyChanged>`). A gossiped key is never one. Unsigned mail is
  shown without the lock and teaches no key (a keyupdate teaches addresses).
- A row is `untrusted_sender` unless the key that signed it is the sender's
  known one: verified, accepted by the user, or the first one held of somebody
  the user wrote to. So is an unsigned one, one by a new key, and in a room one
  by a key that is not known as that member's (a key known by the group's word
  alone does not count).
- A mail whose `dkim` is `fail` is the sender's only when a key held for them
  before it signed it. Any other, unsigned or by a new key, is a notice,
  whatever it carries: no message, reaction, receipt, correction or retraction
  comes of it, and it teaches nothing.
- A signature counts for whom the mail is written to: the account must be in
  the protected `To` or `Cc`, and among the intended recipients where the
  signature names any (RFC 9580 5.2.3.36). Words signed for somebody else and
  encrypted anew to the account are shown unsigned; a mail of the account's
  own handed into another chat than the one it names is a notice.
- A chat's encryption is settled by a mail arriving encrypted, whether it
  opened or not. In an encrypted chat a clear `<displayed/>` or
  `<reactions/>` for an encrypted message and a clear `<ephemeral/>` are left
  out. The gateway's delivery receipt counts.
- A correction applies when its signed Date is not older than the last one
  taken for the message.
- A Delta Chat row is retracted only by an encrypted `Chat-Delete` signed
  by the row's signer, never by a plain XEP-0424 `<retract/>`.
- In a room a display nick that is not the signer's known name shows as
  the address.
  A name that holds another address, that another member has, or that somebody
  else wrote under in that room before stands with the signer's address.
- Gossip and contact-card keys come only from signed mail, and gossip only
  for the mail's inner recipients.
- In a 1:1 chat `<mail from>` must be the chat's contact; a room nick that
  is an address must be the signer's.
- SecureJoin: a step answers a join only when it is dated after it, a
  request-with-auth counts only from a joiner whose request was answered with
  that invite, one older than the last taken from the joiner is ignored, one
  that fails DKIM (`dkim='fail'`) is refused, and a joiner's cleartext request
  (or its sealed one, v3) is answered at most once in 20 seconds. Every encrypted step must be signed
  by the expected key (the code's fingerprint, or the joiner's announced
  one); the key that ends up verified is the one whose fingerprint was
  checked, whichever address of theirs a step came from, and a group join ends only on the inviter's signed
  `vg-member-added`.
- No step replaces a verified key. A joiner with another key than the one
  verified for the address is told to the host (`<KeyChanged>`, `verified` 1)
  and stays as it was until the user takes the key (`chatmail accept_key`); a
  code naming another key than the one known for its address, verified or not, is
  refused (`{CHATMAIL KEY_DIFFERS fpr}`) until the
  user agrees (`chatmail join -replace_key 1`).
- Which chat a mail is in, its protected headers say: today's Delta Chat
  names no group outside, so a group's mail comes as `type='chat'` from its
  sender and is filed in the group's room; a private mail handed into a room
  is filed in the chat with its sender.
- A mail nobody signed names no group: it is shown in the chat with its
  envelope's sender.
- A group's state (members, name, picture) comes by a mail signed with a key
  the device knew before that mail as the sender's: verified, accepted by the
  user, or the first one held of somebody the user wrote to. A group only an
  unknown sender speaks of is shown and takes no message
  (`{CHATMAIL GROUP_UNKNOWN}`) until somebody known states its members; that
  list then replaces the unknown's whole, as the inviter's does after a join.
- From then on current members alone change it, once per Message-ID, each
  member's coming and going by the newest signed Date, or by
  `Chat-Group-Member-Timestamps` and `Chat-Group-Past-Members` where they are:
  then the times alone say who is in, the later of added and removed, and at
  one time added. A mail that removes the account names it in
  `Chat-Group-Past-Members` and not in `To`; it counts as written to it.
  A member's key is also known *for that group* when a known member's signed
  mail gossiped it or named it in `Chat-Group-Member-Fpr`. Such a key speaks
  in that group alone: it verifies nobody, replaces no key held, and counts
  nowhere else. What somebody not in the group writes to it waits as a
  placeholder, and what a removed member writes after the removal is a notice, by the
  Date they signed; of somebody never known in the group no Date lets a mail in.
  At most 200 such mails, 64 MiB of ciphertext and 14 days wait per account, and
  20 and 8 MiB of one sender's address, whose own oldest go first;
  a Message-ID stands for one of them, and
  past that the oldest stays a notice for good (the archive still has it).
- A mail that cannot be opened yet stands at `received`, once opened at the
  Date its sender signed; either only when it is earlier than where the
  message stands, by a week at most. It is not alerted again.
- A group mail is never sent in the clear. A keyless member of the user's
  own domain is the one recipient not encrypted to (listed in `<to>`, the
  gateway hands them the ciphertext); nothing goes in the clear for them.
  A keyless remote member blocks the send.

## Calls

A call with a Delta Chat contact (chatmail core 2.73: `src/calls.rs`) is
three encrypted mails like any other; the gateway cannot tell them from
messages and needs nothing for them but `expires`. 1:1 only. Inside, in the
protected headers:

| mail | headers | |
|---|---|---|
| start | `Chat-Content: call`, `Chat-Webrtc-Room: <the SDP offer>`, `Chat-Webrtc-Has-Video-Initially: 0\|1` | its Message-ID is the call's id |
| accept | `Chat-Content: call-accepted`, `Chat-Webrtc-Accepted: <the SDP answer>`, `In-Reply-To: <the call>` | hidden |
| end | `Chat-Content: call-ended`, `In-Reply-To: <the call>` | decline, cancel, hang-up; hidden |

An SDP is one RFC 2047 B word. Offer and answer are complete: the device
gathers its candidates before it sends either, and nothing trickles over
mail. The device writes no In-Reply-To outside the encryption for these.

What the device holds to (`tacky/xmpp/networks/deltachat/deltachatcall.tcl`):

- The mail authenticates the call: the DTLS fingerprints are inside the
  signature. A start mail rings only when signed by a key known before it
  for the chat's contact; an accept counts only from the contact called,
  signed so, once, for a call that is not over; an end only from the call's
  other side or the user's own other device. Anything else moves nothing.
- It rings for 120 s from the signed Date. The caller's clock may be off by
  120 s either way. A Date more than 240 s behind now never rings, whatever
  the gateway's or server's stamps say; one more than 120 s ahead of the
  mail's arrival is not believed. A mail the server held longer than 120 s
  does not ring. What does not ring is a missed call.
- One ring per Message-ID (the protected one), kept across restarts.
- A start mail that did not come live rings only after the chat's catch-up,
  so that an end or the user's other device's accept settles it first.
- A locked device (storage `call`) cannot open the mail and does not ring;
  it tells of an encrypted message. It takes no call in the clear from a
  contact of D either: with a device key that could only be the gateway's.
- TURN and STUN are the account's own (XEP-0215); under `ice_relay_only`
  the description carries relay candidates alone.

With a gateway-held key (the user's choice, "Companion") the gateway turns
the three mails into Jingle and back for a client without the module; that
is the gateway's and nothing of this wire.

### Where a ciphertext is fetched from

An `<encrypted url='https://…'>` names where the mail's ciphertext lies,
and the gateway chooses it: the device fetches any https host it names, for
a mail of a contact the user admits (never for a stranger's), at most three
at a time, up to the size the element states and 48 MiB, under the
account's certificate rules. Beyond the account's own server (its domain or
below) an address of the device itself or of a private network is refused, a
redirect's too, as with automatic downloads (not where an account's proxy or
the host application makes the connection). The host learns the device's address and when
it fetched; what it serves is opened only as OpenPGP for the user's key. A
limit of 1.5: the device does not hold the gateway to its own or the
account's upload service.

## What the gateway sees

For encrypted mail: the envelope (sender, recipients, size, time) that SMTP
shows any MX, the outer `Message-ID` (which names no group), the room the user
writes to, the reduced `From`, the `Autocrypt` header, and, in the classic
SecureJoin's first step, the INVITENUMBER (never AUTH). It never sees a text, a name of the user's
contacts unless the device gives it in a hint, a file, a reaction, a group
member list unless hinted, or a key but public ones. What the device
hints, always and without being asked, so that a plain client of the same
user sees a room and a name: for each group its member addresses with the
names their mails gave, its name and its picture; for each contact the
name and picture their mails gave; that an invite of the user's exists
(its number, never its secret); and that the user's key is published. A
gateway that is hinted learns exactly these from inside the encrypted
mail, and nothing of a message's words. Cleartext chat mail
and classic mail it reads, as any mail server would. A gateway (or the
server) can strip or replace the `Autocrypt` header of a first contact:
the defence is SecureJoin (the fingerprint in the code) and the verified
state the device shows. For a user who opted in to the gateway companion
("Companion") it reads everything that user's devices would.

## Errors on a sent mail

The error message for a mail that finally failed carries the RFC 6120
condition: `recipient-unavailable` (5.1.x: no such address),
`not-acceptable` (5.7.x: refused by policy, e.g. a chatmail relay refusing
cleartext), `policy-violation` + `<too-large xmlns='https://ns.another.im/mail/0'/>`
(the size bound), `remote-server-timeout` (the two days ran out),
`undefined-condition` (a failure the gateway cannot name),
`bad-request` (the stanza itself), `service-unavailable` (the gateway's
engine is down), and `<text>` with the remote server's answer. The device
marks the row failed with the text as its reason.
