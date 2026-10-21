# Polls (`urn:tacky:poll:0`)

| | |
|---|---|
| **Namespace** | `urn:tacky:poll:0` |
| **Status** | Reserved: in the API only, not on the wire. features.md: 🔴 TODO |
| **Since** | libtacky v0.9.9-alpha6 (reserved; urn:tacky: name since v1.0.0-alpha7) |
| **Code** | `tacky/xmpp/modules/polls.tcl`, `tacky/xmpp/modules/reserved.tcl:tacky_not_implemented`; schema: module `polls`, type `Poll`, `MessageContent.type` `poll` |
| **Disco feature** | none (never advertised while reserved; `tests/client/test_stubs_messaging.tcl` checks that no feature matches `urn:tacky:poll*`) |
| **Depends on** | none yet |

## 1. Purpose and requirements

No XEP covers polls. libtacky reserves `urn:tacky:poll:0` for them, with a
plain-text body as the fallback a client without the extension shows. The
wire API was frozen at 0.9.9-alpha6 with the methods, the event and the types
in place, so a host can be written against them now; nothing is sent.

Planned model (`polls.tcl` header, the schema): a poll is a message whose
content type is `poll`; votes and the close are messages naming the poll's
id, folded into it like reactions; each change is announced as `polls
<Updated>` with the whole poll.

## 2. Version history

- Reserved at v0.9.9-alpha6 under an older prefix, as urn:libtacky:poll:0
  later in that release, and as urn:tacky:poll:0 since v1.0.0-alpha7. Nothing
  was ever sent under any of the names.

## 3. Wire format

None defined. Every method fails with the error
`not implemented: polls <method> (urn:tacky:poll:0; reserved in the API at
0.9.9-alpha6)` (error code `TACKY NOT_IMPLEMENTED`), sends no stanza, stores
nothing and emits no event (`reserved.tcl:tacky_not_implemented`,
`polls.tcl:send`, `vote`, `close`).

The reserved API, for when the wire format is written:

| method | arguments | will answer |
|---|---|---|
| `polls send` | `acc`, `jid`, `question`, `options`, `multiple` | the poll message's id |
| `polls vote` | `acc`, `jid`, `id`, `choices` (option indexes; replaces our earlier vote; empty withdraws) | |
| `polls close` | `acc`, `jid`, `id` (only the author may close) | |

Type `Poll`: `id`, `question`, `options` (in order, voted by index from 0),
`multiple`, `closed`, `votes` (each voter's choices, keyed by bare JID in a
one-to-one chat and by occupant id in a room).

## 4. Node and configuration

Not applicable.

## 5. Processing

None. A received stanza in this namespace is not recognised.

## 6. Business rules

1. Nothing may be advertised or sent under this namespace until a
   specification replaces this page.
2. The implementation ships its wire format in this file in the same commit.

## 7. Security considerations

To be written with the format. Points known from the planned model: a vote
must be bound to its voter (bare JID or occupant id, never a claimed name);
only the poll's author may close it.

## 8. Interoperability

Other clients will see the fallback body.
