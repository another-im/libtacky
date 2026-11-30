# Synced drafts (`https://ns.another.im/drafts/0`)

> **Removed in 1.3.0.** This node is no longer written or read by libtacky:
> its data is the hosts', kept in the sync store or shared items
> ([sync-0.md](sync-0.md)). Its data is not carried over: each device
> deletes this node once, unread (sync-0.md section 7.2); the 1.2 line's
> `urn:tacky:` node is left to 1.2 devices. The rest of this file describes
> the format 1.3 betas wrote.

| | |
|---|---|
| **Namespace** | `https://ns.another.im/drafts/0` (PEP node and plaintext payload) |
| **Status** | Implemented, 🔵 MOSTLY in docs/features.md |
| **Since** | v0.9.9-alpha3 (under an older prefix); `https://ns.another.im/drafts/0` since v1.3.0-beta4 (its `urn:` name of README.md's rename table from v1.0.0-alpha7); sealed under `sealed:1` since v1.0.0-alpha5 |
| **Code** | `tacky/xmpp/modules/chatsync.tcl` (`draft`, `PublishDraft`, `ClearDraft`, `ApplyDraftItem`, `OnDraftEvent`) |
| **Disco feature** | `https://ns.another.im/drafts/0+notify` (`chatsync.tcl:constructor`) |
| **Depends on** | XEP-0163, XEP-0223, [sealed-1.md](sealed-1.md), [drafts-1.md](drafts-1.md) (legacy envelope) |

## 1. Purpose and requirements

A chat's unsent text follows the account across its devices. Each chat's
draft is one item; the newest stamp wins on every device. Drafts are never
published in clear: without an OMEMO identity to seal with, they stay on
the device.

## 2. Version history

- Under an older prefix since v0.9.9-alpha3: `<draft/>` published in clear,
  then sealed in the [`drafts:1`](drafts-1.md) envelope.
- `urn:libtacky:drafts:0` from v0.9.9-alpha6; sealed under `sealed:1` (PTE)
  since v1.0.0-alpha5; `https://ns.another.im/drafts/0` since v1.3.0-beta4 (its `urn:` name of README.md's rename table from v1.0.0-alpha7). The old
  node names are not read.
- A plaintext `<draft xmlns='https://ns.another.im/drafts/0'/>` item is no longer read
  (`ApplyDraftItem`; logged once a connection): the server could have
  written it.
- Since 1.3.0 a draft is sealed again for a new own device only as the
  chat's current draft here (§5), and a device the drafts are not sealed
  to reads the node again a while later.

## 3. Wire format

One item per chat, the item id the chat's key as the chat list has it: a
bare JID for a one-to-one chat or a room private message, `room@service?join`
for a room (`chatsync.tcl:IsChatJid`). The item's payload is a
[sealed](sealed-1.md) PTE element whose plaintext is (`PublishDraft`):

```xml
<draft xmlns='https://ns.another.im/drafts/0' ts='2026-10-21T14:03:07Z' usec='512077'>
  <body>See you at eight</body>
</draft>
```

On the wire:

```xml
<item id='romeo@example.net'>
  <encrypted xmlns='urn:xmpp:pte:0' by='juliet@example.org'
             type='https://ns.another.im/sealed/1'>
    <sealed xmlns='https://ns.another.im/sealed/1' ts='2026-10-21T14:03:07Z' usec='512077'>
      <payload iv='…'>…</payload>
      <key rid='1288811541'>…</key>
      <sig by='1288811541'>…</sig>
    </sealed>
  </encrypted>
</item>
```

The `<sealed/>` stamp equals the inner `<draft/>` stamp; only the sealed
(signed) one is read. A cleared draft is a retraction:

```xml
<iq type='set' id='r1'>
  <pubsub xmlns='http://jabber.org/protocol/pubsub'>
    <retract node='https://ns.another.im/drafts/0' notify='true'>
      <item id='romeo@example.net'/>
    </retract>
  </pubsub>
</iq>
```

## 4. Node and configuration

PEP node `https://ns.another.im/drafts/0`, private publish-options with
`pubsub#max_items` = `max` ([sealed-1.md §4](sealed-1.md#4-node-and-configuration)).
Read on `<Ready>`, events through `+notify`. Declared resealable with
`max` items (`pte_seal resealable`).

## 5. Processing

Writer (`draft`, `PublishDraft`):

- Setting a draft equal to the current one does nothing. Otherwise the stamp
  is `clock microseconds`, the draft is kept in the account's settings
  (`draft:<chat>` as `{ts text}`), `chats <Draft>` is emitted, and it is
  published sealed (`sealFor drafts`). No identity: nothing is published.
- An empty text clears the draft (`ClearDraft`): the clear's stamp is kept
  (`draft_cleared:<chat>`), and the item is retracted. `message send` clears
  the chat's draft. Without PEP nothing is retracted.

Reader (`ApplyDraftItem`), on the read and on events:

1. The item id must be a chat key (`IsChatJid`); a `urn:` id is refused and
   logged without the id.
2. A PTE element: `pteEnvelope` must accept it, context `{https://ns.another.im/drafts/0,
   chat}`. No PTE element: the legacy [`drafts:1`](drafts-1.md) envelope
   with the chat as context; a plaintext `drafts:0` item is ignored.
3. The stamp must be strictly newer than the local draft (an equal stamp is
   our own publish coming back) and strictly newer than the local clear.
4. `openSealed` (signer rule `usable`); `REFUSED` is logged and ignored,
   anything else marks the drafts unread, read again on `omemo <TrustList>`
   for our JID (`Reread`).
5. The plaintext must be a `<draft/>` of `https://ns.another.im/drafts/0`; its `<body/>`
   is the text. An empty body clears the draft.

A retraction event clears that chat's draft locally; a purge or delete event
clears every draft locally. Neither publishes anything.

Sealing again for a new own device ([sealed-1.md §5.4](sealed-1.md#54-sealing-again-for-a-new-device),
`chatsync.tcl:ResealDraft`): when a device of ours becomes a recipient (its
key in and OMEMO encrypting to it: trusted, or taken by blind trust), each
draft item on the node that lacks its key is published again under its own
stamp, once per new device, only when it is the chat's current draft here:

- a draft cleared here not older than the item, or an empty one, is left;
- a draft newer here goes up in the item's place, under its own stamp;
- once the copy is up, a change that crossed it is put right: a newer
  draft here (another device's, applied meanwhile) goes up again, and a
  draft cleared meanwhile, here or elsewhere, is retracted again.

A device whose read found drafts sealed to other devices only reads the
node again 10 s, 30 s, 2 and 10 min later, until they open, in case the
copy's event never comes.

## 6. Business rules

- Newest stamp wins; the local draft wins a tie.
- A clear beats any draft not newer than the clear (the echo of a draft
  already sent or emptied).
- Drafts are per account; the item id names the chat.

## 7. Security considerations

The server sees which chats have a draft (the item ids) and when they
change, not the text. It can retract or withhold a draft. A replay of an
older draft is not applied (stamp). See [sealed-1.md §7](sealed-1.md#7-security-considerations).

## 8. Interoperability

No other client reads the node. A device without an OMEMO identity keeps
its drafts to itself.
