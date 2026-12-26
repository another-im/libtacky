# Interactive verification of an own device (`https://ns.another.im/verify/0`)

| | |
|---|---|
| **Namespace** | `https://ns.another.im/verify/0` (the `<verify/>` and `<info/>` elements on the wire; `<request/>`, `<accept/>`, `<reveal/>`, `<confirm/>`, `<scanned/>` and `<cancel/>` inside the sealed envelope) |
| **Status** | Implemented. features.md: 🔵 MOSTLY (unit suite and the two-device rig on ejabberd; not tried between two real devices) |
| **Since** | libtacky v1.4.0 |
| **Code** | `tacky/xmpp/devices/verify.tcl`, `tacky/xmpp/encryption/sas.tcl` (`verify_sas`) |
| **Disco feature** | `https://ns.another.im/verify/0` (verify.tcl constructor, `caps addFeature`) |
| **Depends on** | XEP-0384 OMEMO (the identity keys each device pinned for the other, and `omemo trust`), `https://ns.another.im/sealed/1` and `https://ns.another.im/drafts-keys/0` (the envelopes and the keys they are sealed to), XEP-0147 (the code's URI) |

## 1. Purpose and requirements

A new device of the account is verified by comparing its OMEMO key with
one the user already trusts. Reading two 64-digit fingerprints side by
side is what nobody does, and a QR code needs a camera on one side. This
protocol lets two devices of one account show the same eight emoji when,
and only when, each holds the other's real key; the user says "they
match" on both, and each device marks the other verified.

No XEP covers it: XEP-0434 and XEP-0450 carry a trust decision already
made (by a fingerprint or a code), and XEP-0116's short authentication
string belonged to the retired ESessions. So the namespace is ours.

Requirements:

- A server that served either device another key for the other gets two
  different sets of emoji, whatever it does to the messages, except with
  one chance in 2^48.
- A device is marked verified only when its own user and the other
  device's user both confirmed (or by a scanned code, section 3.6).
- Only the account's own devices take part, each message signed by the
  sender's OMEMO identity under the key the other pinned for it and
  sealed to the receiver's seal key: the server reads nothing and can
  forge nothing.
- The device asked opens its window by itself; nothing waits for a second
  press there.
- A device that cannot speak this still gets the fingerprints and the
  code, one way.
- Bounded state and work per device.

## 2. Version history

- 0 (libtacky 1.4.0): first version.

## 3. Wire format

### 3.1 Transport

Every message is an `<iq type='set'/>` from one full JID of the account to
another:

```xml
<iq type='set' from='a@x/one' to='a@x/two' id='1'>
  <verify xmlns='https://ns.another.im/verify/0' sid='S'>
    <sealed xmlns='https://ns.another.im/sealed/1' ts='...' usec='...'>...</sealed>
  </verify>
</iq>
```

`S` is the session id: 32 lowercase hex digits (16 random bytes) chosen
by the device that started, the *initiator*; the other is the
*responder*. `<sealed/>` is sealed-1.md's envelope under the context
`{https://ns.another.im/verify/0, S}` (the node and item of its associated
data and signature), sealed to one recipient, the other device, under its
drafts-keys/0 seal key (the key whose signature verifies under the
identity this device pinned for that device), and signed by the sender's
OMEMO identity. The other device need not be trusted: the pinned key is
what is being compared.

The answer is an empty result, or one of these errors:

| condition | when |
|---|---|
| `forbidden` | `from` is not another full JID of this account, or not the JID the session is bound to (3.5) |
| `bad-request` | no `<verify/>`, a malformed `sid`, no `<sealed/>`, a malformed attribute, an unknown element |
| `item-not-found` | the envelope is not sealed to this device, does not open, is not signed by a device of ours under the key pinned for it, or names an unknown session; the text is not one element of the namespace with the same `sid`; a request whose `device` is not its signer or whose `to` is not this device |
| `not-acceptable` | the envelope's stamp is more than 5 minutes from this device's clock; the message is out of order for the session's state; a request under a sid seen before; a request from a device whose key changed |
| `conflict` | glare (3.7) |
| `resource-constraint` | four sessions run already, or the device asked six times within the hour |

### 3.2 The sealed text

One element of the namespace with the session's `sid`:

| element | sent by | meaning |
|---|---|---|
| `<request device='I' to='R' commit='HEX'/>` | initiator | start. `I` this device's OMEMO id, `R` the device asked, `commit` the lowercase hex of SHA-256(`"https://ns.another.im/verify/0 commit\n" S "\n" I "\n" nonceI`) |
| `<accept nonce='HEX'/>` | responder | its nonce: 32 random bytes as 64 lowercase hex digits; sent by the device at once, no user step |
| `<reveal nonce='HEX'/>` | initiator | its nonce, after the accept; the responder checks it against the commitment |
| `<confirm/>` | either | this device's user said the emoji (or the fingerprints) match |
| `<scanned mac='B64'/>` | either | this device scanned the other's code (3.6) |
| `<cancel reason='R'/>` | either | ends the session on both; `R` one of `user`, `mismatch`, `timeout`, `error`, `conflict` |

For instance, the first message's text:

```xml
<request xmlns='https://ns.another.im/verify/0' sid='0f1e...' device='1234' to='5678'
         commit='9a3c...'/>
```

### 3.3 The exchange

```
initiator I                                responder R
  request(commit)  ----------------------->   session made, window opens
                   <-----------------------   result
                   <-----------------------   accept(nonceR)
  result           ----------------------->
  reveal(nonceI)   ----------------------->   commitment checked
                   <-----------------------   result
  both show the emoji; each user compares
  confirm          ----------------------->   (either order)
                   <-----------------------   confirm
```

The initiator sends the request to the resources of ours online that
advertise the feature: to the one OMEMO last saw device R send from alone
when it is online and advertises it, else to each of them; only R's
device opens it, the others answer `item-not-found`. It sends it at
`start`, again when a resource of ours with the feature comes online or a
session (a new stream, not a resume) starts, and every 20 seconds while
nobody answered with a result.

The responder, on a request it can open and accept, makes its session,
answers the iq with a result and sends its `<accept/>` to the request's
`from`. The initiator answers the accept and sends its `<reveal/>`; it now
holds both nonces and shows the emoji (state `ready`). The responder
checks SHA-256 of its commitment input with the revealed nonce against
`commit` (a mismatch: it cancels with `error`), and shows the emoji.

### 3.4 The emoji

```
SHA-256( "https://ns.another.im/verify/0" "\n" account "\n" S "\n"
         I "\n" fpI "\n" R "\n" fpR "\n" nonceI "\n" nonceR )
```

`account` the bare JID, `I` and `R` the device ids in decimal, `fpI` and
`fpR` the identity keys' fingerprints in lowercase hex as `omemo
trust_list` shows them, the nonces in lowercase hex. Each side puts its
own key for itself and the key it pinned for the other. The first 48
bits, six at a time, are eight indices into the sixty-four SAS emoji of
Matrix's table (sas.tcl, the same table and reading as
jingle-sas-commit-0.md).

The initiator commits to its nonce before it sees the responder's, and
the responder sends its nonce before it sees the initiator's, so neither
side, nor a server sitting between them, can choose a nonce that makes two
different key pairs give the same emoji: a substitution passes with
probability 2^-48.

### 3.5 Confirming, and the end

Each device shows the emoji and both fingerprints. Its user's "match"
(`verify confirm`) sends `<confirm/>`, taken only in state `ready`. A
device marks the other verified (trusted, not blind; an internal call:
since 1.4.0 the host's `omemo trust` refuses to trust an own device, so
this window, a scanned code and a device link are the only ways one
becomes trusted) when it has its own user's confirm and the other's `<confirm/>`, and only
while the key it pinned for that device is still the one the session
started with and not changed since (else it cancels with `error`); the
session is then `done` and `mutual`. A `<confirm/>` is believed because
its envelope is signed by the very key the user just compared. "They
don't match" (`verify cancel -reason mismatch`) and closing the window
(`user`) send `<cancel/>`; any cancel ends both.

A session is bound to one full JID on each side: the initiator's to the
JID that answered the request with a result (or, if the accept comes
first, the one of its targets it came from), the responder's to the
request's `from`. Later messages are taken from that JID only.

Every incoming message is checked against the session's state:

| message | taken when |
|---|---|
| `<accept/>` | initiator, state `waiting`, no accept yet |
| `<reveal/>` | responder, state `waiting` |
| `<confirm/>` | state `ready`, not confirmed by the other side yet |
| `<scanned/>` | state `ready` |
| `<cancel/>` | any; an ended session's is answered and changes nothing |

Anything else is `not-acceptable`. An error answer to an accept, reveal
or confirm (not a time-out) ends the session as `error`.

### 3.6 The code

Each device's session carries a code to show, the Conversations-shaped
URI that apps show for an OMEMO key, with two parameters of ours:

```
xmpp:a@x?omemo-sid-<own device>=<own fingerprint>;verify=<S>;vsec=<secret>
```

`vsec` is 32 random bytes of this device and this session, base64url
without padding. It is on the screen only, never on the wire.

The scanning device takes a code only if it names this account and
carries the key pinned there for the session's device (`omemo-sid-<D>`
equal to the pin); a XEP-0434 trust-message URI (`xmpp:a@x?trust-message;...`)
must trust that pinned key and not distrust it. Such a URI is read
before anything is applied: one refused changes no trust and keeps no
key for a device yet to come. Taken, the rest of its keys are applied
with `omemo apply_trust_uri` (a device the user declined stays
declined). It then marks the shown device verified, and when the code
carries `verify=S` and a `vsec` and its session is `ready`, it sends

```
<scanned mac='B64'/>   mac = HMAC-SHA-256(vsec, "https://ns.another.im/verify/0" 0x00
                             account 0x00 S 0x00 shownDevice 0x00 shownFp 0x00
                             scannerDevice 0x00 scannerFp)
```

The shown device computes the MAC under its own `vsec` with the key it
pinned for the scanner and compares in constant time. Equal: the secret
was only on its screen, so the MAC is the scanner's word for its own key;
it marks the scanner verified, answers with a result, and both are `done`
and `mutual` with nobody pressing anything. Unequal: it answers
`not-acceptable` and cancels with `error`.

A scan with no live session on the other side (a code without our
parameters, a session `waiting` or `manual`) verifies one way: `done`
with `mutual` false.

### 3.7 Sessions, limits, other clients

- One session per other device, four at most at once. A session ends ten
  minutes after it started (cancel `timeout`). An ended session is listed
  for a minute.
- A device takes six requests an hour from one device
  (`resource-constraint` past that). The sids seen are remembered for the
  process's life (512 of them), and an envelope's stamp must be within
  five minutes of this device's clock.
- Glare (both pressed Verify): a device that has sent a request to D and
  gets D's request while its own is not accepted yet keeps the session of
  the lower device id's request. The higher id ends its own session
  (cancelled `conflict`, nothing sent) and takes the incoming request; the
  lower id answers the other's request `conflict` and keeps its own; the
  higher id, told `conflict`, stops sending its request. A new request
  from a device this one already answers as responder replaces that
  session (the other device started again).
- `manual`: the other device cannot speak this. It has no seal key (a
  client that is not libtacky), or the resource OMEMO last saw it send
  from is online with capabilities that lack the feature, or that
  resource answered the request `service-unavailable` or
  `feature-not-implemented`. Nothing is sent; the window offers the
  fingerprints and the code, and `confirm` marks the device verified one
  way at once (`done`, `mutual` false). A request from that device
  meanwhile shows it speaks this after all (its seal key or its
  capabilities were not in yet): the manual session ends (cancelled
  `conflict`, nothing sent) and the request runs, so the user compares
  the emoji in one window, not the fingerprints and then the emoji.
- A device whose key changed (`compromised`, or a new key claimed beside
  the pin): `start` first pins the key it claims, leaving the device
  undecided (an `untrusted` one stays untrusted): pressing Verify is the
  user's word that the new key is the one to compare. The session then
  runs over the new key. The other device does the same when its user
  presses Verify there; until then it cannot read this device's request,
  signed by a key it has not pinned (it answers `item-not-found`, or
  `not-acceptable` while its row waits on the change), so the session
  stays `waiting` and the request goes out again. `start` fails
  KEY_CHANGED only when no new key is known. An `untrusted` device may be
  verified: the user's newer word.
- Events never carry a nonce or the code's secret except inside `uri`,
  which a host must not log; nothing of them is logged.

### 3.8 Which device a resource is

```xml
<iq type='get' to='a@x/two' id='2'><info xmlns='https://ns.another.im/verify/0'/></iq>
<iq type='result' from='a@x/two' id='2'><info xmlns='https://ns.another.im/verify/0' device='5678'/></iq>
```

Answered to another full JID of the account only (`forbidden` otherwise).
Asked of a resource of ours online that advertises the feature when OMEMO
has not seen any device send from it. It is a hint for the reminder
(section 4) and proves nothing. A device whose OMEMO is not up yet answers
`service-unavailable`; an `<info/>` not answered with a device is asked
again 5 s later, four times in all, while the resource stays online.

## 4. The reminder

`verify undecided` lists the account's other devices the user never
decided about (listed, their key in, trust `undecided`) and, since they
need the window again, those whose key changed (trust `compromised`, or a
new key claimed: `new_fingerprint`). A device trusted (verified, or blind
before 1.4.0) or refused, with its key unchanged, is decided; blind
trust's policy (an undecided device OMEMO encrypts to with no user step)
decides nothing. A device already trusted gets no offer at all.

`verify <Undecided>` names such devices when this device sees them
online: when a resource of ours becomes available (after a new session,
for each already online as its presence arrives), the device it is (the
one OMEMO last saw sending from that resource, else its `<info/>`) is
told once, never again while it stays online, and again after it went
offline and came back or after this device's new session. Devices seen
within two seconds are told together. A device decided meanwhile, or in a
running session, is left out; an offline one is not told of (nothing can
be compared with it), though `verify undecided` lists it.

## 5. Security considerations

- The emoji bind both keys as each device pinned them. A server that
  served device A a key of its own for B, and B one for A, makes the two
  sets differ; it can choose neither nonce after seeing the other
  (commitment first), so it has one guess in 2^48.
- A server can drop messages. Dropping the last `<confirm/>` leaves one
  side verified and the other not (`ready` until the user cancels or ten
  minutes pass): the user sees the second device still waiting, and a new
  session verifies it. Nothing is ever verified on one confirm alone.
- A server can add a device to the account and have it start a session:
  the window pops up on the user's devices for a device nobody asked
  for. The emoji can only match on a device that holds the key the other
  side pinned, which the server's device does, so the user's own
  comparison is the defence: the device asking must be in the user's hand.
  A host should name the device (its label, its short key) and never
  confirm on its own.
- A `<scanned/>` MAC is accepted only under the secret this device showed
  on its screen for this session, so it proves the scanner saw the
  screen; the scanner's key in it must be the one pinned for it here.
- The server sees that two devices of the account exchanged a few iqs,
  when and of what size, nothing of their content.
- Messages are taken only from the full JID the session is bound to and
  only when signed by the session's device under its pinned key, in the
  order of the exchange. A replayed request (a sid seen) or a stale one
  (five minutes) is refused; a replayed confirm or accept finds the
  session past that step.
- The state is bounded: four sessions, an ended one kept a minute, six
  requests an hour per device, 512 sids.
- From 1.4.0 an own device becomes trusted only through a comparison:
  this window, a scanned code or a device link (the host's `omemo trust
  -state trusted` and `omemo accept_identity` refuse one, `OWN_VERIFY`).
  The only exposure left is an own device trusted before 1.4.0 by a bare
  tap, which keeps counting for history-0 and the synced lists; taking
  its trust back (`omemo trust -state undecided|untrusted`) ends that.
- Later: contacts' devices over messages, not iqs (their full JIDs are
  not known in advance and their devices may be offline).
