# urn:tacky:mail:0 — Delta Chat (chatmail) mail relayed by a gateway

Status: Implemented on the device (since 1.3.0); the gateway is a server-side component of the domain. Code: `tacky/xmpp/modules/chatmail.tcl` (the device),
`tacky/xmpp/chatmail/` (the chatmail MIME, Autocrypt, SecureJoin and groups,
no XMPP), `tacky/xmpp/modules/ox.tcl` (the user's OpenPGP key, XEP-0373),
`tacky::crypto::openpgp` (the cryptography). A gateway that relays this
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
urn:tacky:mtproto-e2e:0 every mail rides in a `<message>`: the server
archives it (XEP-0313), copies it to the user's other devices (XEP-0280),
pushes it, and a device that was offline reads it from the archive. Nothing
of a mail is kept per user at the gateway once the server took the stanza.
Hints (below) are iqs.

## Addresses

- The contact `bob@example.org` is `bob\40example.org@D` (XEP-0106: the
  whole address escaped into the local part). The device unescapes the local
  part of a JID of D to get the address and escapes an address to write to
  it (chatmail.tcl `AddrJid`, `JidAddr`). An address of the user's own
  domain is never a contact: it is the user's XMPP contact.
- A group (Chat-Group-ID, `[0-9A-Za-z_-]{11,32}`) is the room `<id>@D`. A
  local part without `\40` names a room, one with it a contact.
- The user's own address is the bare JID, lower-cased.
- Message-IDs (`id` below) are RFC 5322 msg-ids without the angle brackets.

## Discovery

- D, every contact JID and every room advertise `urn:tacky:mail:0` in
  disco#info (so the contacts' XEP-0115 caps carry it). A device treats a
  1:1 chat with a contact of such a domain, or a room of it, as a *mail
  chat* (chatmail.tcl `Capable`, `DiscoDomain`, as mtproto.tcl's).
- The device advertises `urn:tacky:mail:0` in its caps while the
  installation setting `mail_enabled` is not `0` (default on). With it off
  the module ignores `<mail>` (the stanza is stored as any other client
  would: the body).

## Gateway → device: a mail that came in

Every mail the gateway let in, as a `<message>` to the user's bare JID:
`type='chat'` from the contact's JID for a 1:1 mail, `type='groupchat'`
from `<group>@D/<nick>` for a group mail (the room's occupants; the sender's
address is `<mail from>`, never the nick).

```xml
<message type='chat' from='bob\40example.org@delta.example.net' to='ann@example.net'
         id='Mr.Xa7…@example.org'>
  <mail xmlns='urn:tacky:mail:0' id='Mr.Xa7…@example.org' from='bob@example.org'
        date='2026-11-17T12:00:00Z' size='4711' group='abcDEF12345'? chat='true' classic='false'>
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
  (RFC 3339, UTC); `size` the mail's size in bytes; `group` the group id when
  the gateway found one (`Chat-Group-ID`, or the `Gr.<id>.` Message-ID);
  `chat` `true` when `Chat-Version` was present; `classic` `true` for mail
  without it. Unknown attributes and children are ignored.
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
  `fail`, `none`) and the domain they were checked for.
- **Encrypted mail** (`multipart/encrypted`, RFC 3156): `<encrypted>`
  holds the second part (`application/octet-stream`, the OpenPGP message,
  binary, base64 here, ASCII armor removed) when it is at most 64 KiB, else
  `<encrypted url='https://…' size='n'/>` names a blob the gateway put into
  the server's XEP-0363 upload service (ciphertext; the device fetches it
  with the account's HTTP, at most `size` bytes and at most the account's
  download bound, and decrypts). The XEP-0380 `<encryption>` and the fallback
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
- A mail sent by the user from another mail client (or from a Delta Chat
  app holding the same key) never reaches the gateway as incoming.

## Device → gateway: a mail the user sends

A `<message>` from the user's device to the contact's JID (`type='chat'`)
or the room (`type='groupchat'`):

```xml
<message type='chat' to='bob\40example.org@delta.example.net' id='Mr.Qz9…@example.net'>
  <mail xmlns='urn:tacky:mail:0' id='Mr.Qz9…@example.net'>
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
  Message-ID the device chose, `Mr.<rand>@<user's domain>` for a 1:1 mail,
  `Gr.<group id>.<rand>@<user's domain>` in a group; `<rand>` at least 11
  characters of `[0-9A-Za-z_-]`. The gateway writes this Message-ID (the
  device also put it inside the encrypted part, RFC 9788, and the user's
  other devices learn it from the carbon). A gateway refuses another shape
  or a Message-ID it has sent already (`bad-request`), and writes its own
  when `<mail>` has no `id`. A device retrying a mail that failed sends the
  same Message-ID again (the row is keyed by it on every device of the
  user); the gateway takes it as a new attempt, since the first one ended.
- `<to>`: the recipients' addresses, one each. For a 1:1 mail it may be left
  out (the contact). In a group: every member but the user, own-domain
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
    reaction, an RFC 8098 MDN), used as the mail's body as given. The device
    sends cleartext only to a contact it has no key for (a first contact, a
    classic mailer) and for the `vc-request`/`vg-request` step. `<mime>` is
    for **text alone** (and those control mails): it never carries a file,
    so it stays small.
  - neither: the gateway composes the cleartext MIME itself from the
    stanza's `<body>`, XEP-0066/0447 files (which it fetches), XEP-0461,
    XEP-0444, XEP-0308, XEP-0424 and XEP-0333. That is an ordinary XMPP
    message of any client (no `<mail>` at all), and also a libtacky
    device's cleartext mail **with a file**: the device uploads the file as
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

### What the device puts inside an encrypted mail

The OpenPGP message (signed with the user's key, encrypted to every
recipient's key and to the user's own key) holds the whole chatmail MIME
with RFC 9788 header protection: the inner entity's `Content-Type` carries
`protected-headers="v1"; hp="cipher"`; its headers are `From` (with the
name), `To` (the members), `Date` (true), `Message-ID`, `Subject`,
`Chat-Version`, every `Chat-*` header, `Secure-Join*`, `In-Reply-To`,
`References`, `Autocrypt` (the user's key, `prefer-encrypt=mutual`),
`Autocrypt-Gossip` (in groups and SecureJoin messages: one per recipient,
the recipients' keys), `Ephemeral-Timer`, `Chat-Disposition-Notification-To`,
and `HP-Outer: Subject: [...]`, `HP-Outer: To: "hidden-recipients": ;`,
`HP-Outer: Message-ID: <…>` for the headers the gateway writes outside.
The gateway never sees any of them.

## Device → gateway: hints

`<iq type='set'>` from a device of the user (the gateway takes hints only
from the user's own full JIDs; the bare JID is the account), payload in
`urn:tacky:mail:0`, answered by an empty `result` or an error:

| to | child | meaning |
|---|---|---|
| a contact | `<name>Bob Example</name>` | the display name the device read from a decrypted `From` (or a contact card). The gateway shows it (roster name, vCard `FN`, nick in rooms). Empty clears |
| a contact | `<avatar type='image/jpeg' sha1='hex'>base64</avatar>` or `<avatar/>` | the profile image the device read (`Chat-User-Avatar`), at most 64 KiB; empty clears. The gateway publishes it (XEP-0084, XEP-0153) |
| a room | `<members><member addr='bob@example.org' name='Bob'/>…</members>` | the group's member list the device read (the sender, `To`, `Chat-Group-Member-Added/-Removed`); replaces the gateway's occupants. The user is left out; own-domain members are listed by address |
| a room | `<name>Our Group</name>` | the group's name (`Chat-Group-Name`): the room's name and subject |
| a room | `<avatar …/>` | the group's image (`Chat-Group-Avatar`), as above |
| D | `<prefs classic='none\|contacts\|all' strangers='true\|false' mdn='true\|false'/>` | the user's settings (frames `prefs.set`); any attribute may be left out. `<iq type='get'>` with `<prefs/>` answers the current ones in the same element |
| D | `<invite inv='INVITENUMBER' expires='unix seconds' group='id'?/>` | a SecureJoin code the device made: a cleartext `vc-request`/`vg-request` naming `inv` gets in until `expires` (at most 7 days; at most 16 live per user) |
| D | `<key/>` | the user published (or removed) a key: the gateway reads PEP again at once |
| a contact | `<relay from='addr' id='ID'><openpgp xmlns='urn:xmpp:openpgp:0'>…</openpgp></relay>` or the same around `<x xmlns='jabber:x:encrypted'>…</x>` | a companion's relay ("Companion" below): the gateway sends the element to the user as a message from the contact. `from` must be the contact's address |
| a contact | `<contactkey addr='addr' fpr='FPR'>base64</contactkey>` | a companion's copy of the key it encrypts to for the contact: the gateway serves it at the contact's JID as XEP-0373 nodes |

Errors: `bad-request` (malformed, a value out of range), `forbidden` (not the
user's own device, or a domain the gateway does not serve), `item-not-found`
(no such room for the user), `not-acceptable` + `<too-large/>` (an avatar
over the bound), `resource-constraint` (too many live invites),
`service-unavailable` (the gateway's mail engine is down: retry later).

## Companion

The user's OpenPGP clients cannot read Delta Chat's MIME: Gajim and
Profanity speak XEP-0374 (`<openpgp xmlns='urn:xmpp:openpgp:0'>` around a
`<signcrypt/>`), Dino the older XEP-0027 (`<x xmlns='jabber:x:encrypted'>`,
ASCII armor without its header and footer lines, of the body alone). A
*companion* translates between the two. There are two:

- **The device companion**: a libtacky device of the user with the
  installation setting `chatmail_companion` (`ox`, any true value; `legacy`
  for XEP-0027; `both`). The OpenPGP client shares the account's key with
  it; the gateway holds no key and sees no plaintext. Plaintext exists only
  on the user's devices. Text and files only: no groups, reactions,
  receipts or SecureJoin from such a client. The rest of this section is
  this companion's wire.
- **The gateway companion**: for a user with no libtacky device who opts in
  at the gateway (its ad-hoc command). The gateway makes a key pair for the
  user, adds its public key to the user's XEP-0373 list (beside the
  client's own key, which it never removes) and puts it in the user's
  Autocrypt header, so contacts encrypt to it. It decrypts the user's Delta
  Chat mail, reads it with the same packages a device uses
  (`tacky::xmpp::chatmail`, `tacky::xmpp::chatmail::ox`) and delivers it
  encrypted to the client's own keys; what the client writes to a contact
  it opens and mails encrypted to the contact. The gateway reads that
  user's messages: the trade-off the opt-in names. None of the hints below
  are used; the gateway's own documentation has the details.

**A mail in.** For every encrypted 1:1 mail from a contact the companion
opens (live, or from the archive since it was turned on; once per
Message-ID), it sends the hint, to the contact's JID:

```xml
<iq type='set' to='bob\40example.org@delta.example.net' id='r1'>
  <relay xmlns='urn:tacky:mail:0' from='bob@example.org' id='ox-Mr.Xa7…@example.org'>
    <openpgp xmlns='urn:xmpp:openpgp:0'>base64</openpgp>
  </relay>
</iq>
```

- The `<openpgp/>` is a XEP-0374 `<signcrypt/>` to the user's bare JID,
  encrypted to the user's own key and signed with it; its payload the
  mail's text as `<body/>`. Each file is its own relay: uploaded again to
  the user's upload service encrypted (XEP-0454, an `aesgcm://` url), the
  url as the `<body/>` and a `jabber:x:oob` beside it, as Gajim and Dino
  send files.
- XEP-0027 (`legacy`): `<x xmlns='jabber:x:encrypted'>` of the text instead,
  to the user's key; a file is uploaded as an OpenPGP message of it to the
  user's key named `<file>.pgp` (Dino's form) and its https url is the text.
- `id`: `ox-<Message-ID>` (`pgp-<Message-ID>` for XEP-0027), files after a
  text `ox-<Message-ID>.<n>`. Never the Message-ID itself: the gateway's
  stanza of the mail already has it as its id and `<origin-id/>`.
- The gateway sends the element in `<message type='chat' from='<contact JID>'
  to='<user bare JID>' id='ID'>` with an `<origin-id/>`, the XEP-0380 hint
  and a notice `<body/>`; the server archives and copies it to every device.
- A device with mail on (the companion included) drops an `<openpgp/>` or
  `jabber:x:encrypted` without `<mail/>` from or to a gateway's JID: the
  mail is its row.

Both forms are written as GnuPG reads them, whatever the user's key
advertises: v3 PKESKs naming the key id and SEIPDv1 (AES-256 with its MDC),
never SEIPDv2, which the GnuPG-based clients do not open. Mail to Delta
Chat keeps chatmail's choice (SEIPDv2 when every key advertises it).

**A message out.** The user's client writes to the contact's JID as to
anyone. The gateway cannot read it and holds it, without `<mail/>`, for a
while. The server's carbon of it reaches the companion, which opens it with
the user's key (a XEP-0374 one must be signed by the user's key and name
the contact's JID in `<to/>`; XEP-0027 signs nothing a client checks, so
the companion takes the server's own carbon as it is), fetches its file
(`aesgcm://`, or the https url of a `.pgp` message to the user's key), and
mails it as any device's mail, its stanza `id` and `<origin-id/>` the
client's message id and `<mail id/>` a Message-ID of its own. That send
releases the held copy. When no companion sends in time, the gateway
answers the client's message with an error. A companion mails each client
id once.

**Keys.** A XEP-0374 client encrypts to a contact only with a key it reads
from the contact JID's PEP (XEP-0373 4). The companion hands the gateway
the key it encrypts to for each contact once per key (`<contactkey/>`
above, when it learns or changes one, and all it knows when turned on);
the gateway serves it. XEP-0027 has no key discovery: the user imports the
key into the client's keyring from `chatmail contact -jid … -export 1`
(the `key` field, armored).

## SecureJoin through the gateway

The steps are Delta Chat's (securejoin.delta.chat; chatmail core
src/securejoin.rs); the gateway relays them as any mail, with one rule: the
first step is cleartext, so it gets in only for an announced INVITENUMBER.

1. The inviter's device makes INVITENUMBER and AUTH (random, 16 bytes,
   base64url without padding) and the code
   `OPENPGP4FPR:<FPR>#a=<addr>&n=<name>&i=<inv>&s=<auth>` (a group adds
   `&g=<group name>&x=<group id>`; values percent-encoded; shown also as
   `https://i.delta.chat/#<FPR>&a=…`), sends `<invite inv expires/>` to D and
   keeps the pending invite 7 days.
2. The joiner's device parses the code (either scheme; `v=3` codes are read
   and answered with the classic `vc-request`) and sends a cleartext mail:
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

Every encrypted step carries `Autocrypt-Gossip` for its recipient (Delta
Chat ignores a step without the recipient's own key gossiped). A device
answers each step only once per invite; every step is a `chatmail
<SecureJoin>` event for the host, and no step is a row in the chat: the
cleartext `vc-request` reaches the device with its `Secure-Join` and
`Secure-Join-Invitenumber` headers among the `<mail>`'s and its body is not
stored. For a group the joiner's steps go to the inviter's contact JID (not
the room), and the inviter's `vg-member-added` is the group's member-added
mail itself (encrypted, to the room, every member gossiped), which also
carries `Secure-Join: vg-member-added` for older chatmail cores. A code with
`v=3` and an `i=` is answered with this classic exchange (Delta Chat still
takes it); one without an INVITENUMBER needs SecureJoin v3's symmetric
first step, which this version does not speak (`{CHATMAIL REFUSED v3}`).

## Receipts

A Delta Chat read receipt is an RFC 8098 MDN. For cleartext mail the gateway
turns XEP-0333 `<displayed/>` into one and back. An encrypted mail's MDN is
the device's: an encrypted `multipart/report` mail it sends when the user
displays a message that asked (`Chat-Disposition-Notification-To` inside),
never a XEP-0333 marker; an incoming one becomes the `<displayed/>` of the
message it names on the device.

## Files

- A photo is always over 64 KiB, so the url form is the common case: the
  device puts its ciphertext (the whole OpenPGP message, as one `.pgp`
  file) into the user's own XEP-0363 service and sends
  `<encrypted url size/>`; the gateway fetches it (its `fetch.allow` learns
  the slot). The other way the device fetches the gateway's url, bounded by
  `size`, and a mail it cannot fetch is kept as its notice, never dropped.

- Inside an encrypted mail a file is a MIME part of the encrypted message
  (so the device's `<encrypted>` grows past 64 KiB and goes by `url`).
  The device stores a received file as it stores an OMEMO file it decrypted
  (sealed at rest unless the user keeps attachments decrypted).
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
- A signature counts only when it verified (`valid`), against the sender's
  verified or Autocrypt key, or else against the mail's own inner
  `Autocrypt` key for the sender (a first contact, a changed key) -- that
  fallback never for a sender with a verified key, and a key first seen in
  the mail signs only that row: it authorizes no group change and no
  gossip. Never a gossiped key. Unsigned mail is shown without the lock and
  teaches no key.
- A Delta Chat row is retracted only by an encrypted `Chat-Delete` signed
  by the row's signer, never by a plain XEP-0424 `<retract/>`.
- In a room a display nick that is not the signer's known name shows as
  the address.
- Gossip and contact-card keys come only from signed mail, and gossip only
  for the mail's inner recipients.
- In a 1:1 chat `<mail from>` must be the chat's contact; a room nick that
  is an address must be the signer's.
- SecureJoin: every encrypted step must be signed by the expected key
  (the code's fingerprint, or the joiner's announced one); the key that
  ends up verified is the one whose fingerprint was checked, and a group
  join ends only on the inviter's signed `vg-member-added`.
- Group members, name and picture change only by signed mail of a current
  member, once per Message-ID, and a member change older (by its signed
  Date) than the last one taken is ignored.
- A group mail is never sent in the clear. A keyless member of the user's
  own domain is the one recipient not encrypted to (listed in `<to>`, the
  gateway hands them the ciphertext); nothing goes in the clear for them.
  A keyless remote member blocks the send.

## What the gateway sees

For encrypted mail: the envelope (sender, recipients, size, time) that SMTP
shows any MX, the outer `Message-ID` (which carries a group id), the
reduced `From`, the `Autocrypt` header, and, in SecureJoin's first step,
the INVITENUMBER (never AUTH). It never sees a text, a name of the user's
contacts unless the device gives it in a hint, a file, a reaction, a group
member list unless hinted, or a key but public ones. Cleartext chat mail
and classic mail it reads, as any mail server would. A gateway (or the
server) can strip or replace the `Autocrypt` header of a first contact:
the defence is SecureJoin (the fingerprint in the code) and the verified
state the device shows. For a user who opted in to the gateway companion
("Companion") it reads everything that user's devices would.

## Errors on a sent mail

The error message for a mail that finally failed carries the RFC 6120
condition: `recipient-unavailable` (5.1.x: no such address),
`not-acceptable` (5.7.x: refused by policy, e.g. a chatmail relay refusing
cleartext), `policy-violation` + `<too-large xmlns='urn:tacky:mail:0'/>`
(the size bound), `remote-server-timeout` (the two days ran out),
`bad-request` (the stanza itself), `service-unavailable` (the gateway's
engine is down), and `<text>` with the remote server's answer. The device
marks the row failed with the text as its reason.
