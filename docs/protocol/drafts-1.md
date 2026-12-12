# Sealed drafts, first envelope (`https://ns.another.im/drafts/1`)

> **Removed in 1.3.11.** libtacky neither writes nor opens this envelope:
> a `<draft/>` of this namespace is refused as any element that is not a
> `<sealed/>` of [sealed-1.md](sealed-1.md). No tagged release wrote the
> name, so nothing is lost. The rest of this file describes the format as
> 1.3.10 still read it.

| | |
|---|---|
| **Namespace** | `https://ns.another.im/drafts/1` (an envelope element, no node of its own) |
| **Status** | Removed in v1.3.11 (Legacy before: read, never written). Superseded by [`https://ns.another.im/sealed/1`](sealed-1.md). |
| **Since** | v0.9.9-alpha3 (under an older prefix); read as `https://ns.another.im/drafts/1` since v1.3.0-beta4 (its `urn:` name of README.md's rename table from v1.0.0-alpha7) |
| **Code** | `tacky/xmpp/modules/pte_seal.tcl` (`::xmpp::client::pte_seal::seal`/`open`/`signature` with the default namespace), `tacky/xmpp/modules/chatsync.tcl:ApplyDraftItem` |
| **Disco feature** | none |
| **Depends on** | [drafts-0.md](drafts-0.md), [drafts-keys-0.md](drafts-keys-0.md) |

## 1. Purpose and requirements

The first sealed form of a [synced draft](drafts-0.md): the same cipher as
`sealed:1`, but as the item's payload itself (no XEP-0477 wrapper), with the
chat as its context and the draft's text as the plaintext. libtacky opened
it on the drafts node until 1.3.10 so a draft left by an old device was not
lost; it never wrote one.

## 2. Version history

- Written under an older prefix from v0.9.9-alpha3, as
  `urn:libtacky:drafts:1` from v0.9.9-alpha6, until v1.0.0-alpha5 moved the
  drafts to `sealed:1`.
- The reader was renamed to its `urn:` name in v1.0.0-alpha7 and to `https://ns.another.im/drafts/1` in v1.3.0-beta4. No
  tagged release ever wrote that name, and the namespace is part of the
  associated data, the signature and the key label, so an envelope written
  under an earlier name would not open under this one anyway: in practice
  the reader finds nothing.
- v1.3.11: no longer opened (`pte_seal.tcl` kindOf takes `sealed:1` only).

## 3. Wire format

```xml
<item id='romeo@example.net'>
  <draft xmlns='https://ns.another.im/drafts/1' ts='2026-10-05T09:12:44Z' usec='88120'>
    <payload iv='…'>…</payload>
    <key rid='1288811541'>…</key>
    <sig by='1288811541'>…</sig>
  </draft>
</item>
```

Elements and attributes as in [sealed-1.md §3](sealed-1.md#3-wire-format),
with these differences (`pte_seal.tcl:contextBytes`, `label`):

- the plaintext is the draft's text itself (UTF-8), not XML;
- `AAD = "https://ns.another.im/drafts/1" 0x00 chatJid 0x00 stamp`;
- key label `https://ns.another.im/drafts/1 key`;
- signed message `"https://ns.another.im/drafts/1" 0x00 accountBareJid 0x00
  deviceId(u32 BE) chatJid 0x00 stamp 0x00 …` followed by the same
  length-prefixed IV, ciphertext and keys.

## 4. Node and configuration

None of its own: it was an item of the drafts node ([drafts-0.md](drafts-0.md)).

## 5. Processing

`chatsync.tcl:ApplyDraftItem`: an item with no PTE element but a
`<draft xmlns='https://ns.another.im/drafts/1'/>` is read with the chat JID as context,
under the same stamp, signer and ordering rules as a sealed draft
([drafts-0.md §5](drafts-0.md#5-processing)). The plaintext is the text.

## 6. Business rules

Never written. A draft read from it is published again only when it is
next changed here, then as `sealed:1`.

## 7. Security considerations

As `sealed:1`, except that the node and item id are not bound: the chat JID
alone is the context, so the server could move an envelope only to an item
of the same chat.

## 8. Interoperability

None beyond libtacky's own old releases.
