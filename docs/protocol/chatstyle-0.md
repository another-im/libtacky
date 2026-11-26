# Chat styles (`https://ns.another.im/chatstyle/0`)

| | |
|---|---|
| **Namespace** | `https://ns.another.im/chatstyle/0` (node and payload) |
| **Status** | Implemented (docs/features.md: 🔵 MOSTLY) |
| **Since** | libtacky v1.3.0 |
| **Code** | `tacky/xmpp/modules/chatsync.tcl` (`set_style`, `clear_style`, `style`, `styles`, `StylesItem`, `ApplyStylesItem`, `StartImage`, `FetchImage`), `tacky/xmpp/modules/pte_seal.tcl` (`tacky_pte_list`), `tacky/xmpp/modules/file.tcl` (`upload -encrypt 1 -personal 1`, `keep`, `download`, `KeepHostOk`) |
| **Disco feature** | `https://ns.another.im/chatstyle/0+notify` (XEP-0163 notification filter; `tacky/xmpp/modules/pte_seal.tcl:tacky_pte_list` constructor). No plain feature. |
| **Depends on** | XEP-0060, XEP-0163, XEP-0223, XEP-0477, XEP-0363, XEP-0454 (aesgcm URLs), [sealed-1.md](sealed-1.md), [storage-0.md](storage-0.md) |

## 1. Purpose and requirements

The look a user chose for a chat -- its wallpaper (a pattern, a plain
colour, a picture or none), an accent colour, how far the wallpaper is
dimmed and blurred -- and an account-wide default, the same on every
device of the account.

- One list per account; a newer list replaces the older one whole.
- The server must not read the list, plant or change a style, nor see the
  picture.
- The picture's bytes are not in PEP: a PEP item is bounded by the stanza
  size and is read again by every device at every connect.
- The style is the account's own: nothing is sent to the chat's peer.
- A device without an OMEMO identity keeps its styles to itself.

## 2. Version history

- `https://ns.another.im/chatstyle/0`: the only version (since 1.3.0). Always sealed
  under `https://ns.another.im/sealed/1`, read only when signed by this device or one
  the user verified.

## 3. Wire format

The plaintext (the payload sealed into the item), built by
`tacky/xmpp/modules/chatsync.tcl:StylesXml`:

```xml
<styles xmlns='https://ns.another.im/chatstyle/0'>
  <chat jid='council@rooms.example.org?join' wallpaper='plain' accent='#c9a0dc'/>
  <chat jid='romeo@example.net' wallpaper='image' accent='#7fb3d5' dim='0.2' blur='0'>
    <image url='aesgcm://storage.example.net/f/9c1e/wallpaper.jpg#0a0a...abab'
           type='image/jpeg' size='412033' width='1600' height='1200'
           hash='sha-256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU='/>
  </chat>
  <chat wallpaper='pattern' color='#c9a0dc' label='Work'/>
</styles>
```

- One `<chat/>` per chat with a style of its own, by JID; the one without
  `jid` is the account's default, written last. `jid` is a chat JID as the
  chat list keys it: a bare JID for a one-to-one chat (a gateway's chats
  included), `room@service?join` for a room, `room@service/nick` for a
  room's private chat.
- `wallpaper`: `pattern`, `plain`, `image` or `none`. `accent`: `#rgb` or
  `#rrggbb`, lower-case, or `auto` (the host derives it from the picture).
  `dim`, `blur`: a number from 0 to 1. Each only when chosen.
- `color`, on the account's default only (since 1.3.0): the account's
  colour among the user's accounts, `#rgb` or `#rrggbb` lower-case, how
  the user tells them apart (a host tints the account's label, a ring on
  its chats' avatars and its sending chip with it). The user's alone,
  never published to contacts (what contacts see is
  [profile-style-0.md](profile-style-0.md)) and no part of the chat's
  look: a host does not draw the chat in it. Absent, a host may take the
  profile style's accent, else the account's XEP-0392 colour; nothing goes
  the other way. On a chat's entry it is left out.
- `label`, on the account's default only (since 1.3.0): the account's
  name among the user's accounts, what a host shows where it tells them
  apart (the label after a chat's name, its sending chip) in place of its
  own derivation. At most 64 characters, one line: control characters
  and runs of white space read as one space, trimmed; a longer one is
  left out. The user's alone, never published to contacts, as `color`
  is. On a chat's entry it is left out.
- `<image/>`, at most one, with `wallpaper='image'`: `url` the picture's
  `aesgcm://` URL (XEP-0454: the `https://` URL it is fetched as, its
  fragment the hex IV and key), `type` `image/jpeg`, `image/png` or
  `image/webp`, `size` the picture's bytes, `width` and `height` in pixels
  (0 when unknown), `hash` `sha-256:` and the base64 SHA-256 of the
  picture's bytes.

On the node the item is a XEP-0477 item under `https://ns.another.im/sealed/1`, item id
`current`, stamped with the list's stamp, exactly as
[chatpins-0.md](chatpins-0.md) §3 shows for its node.

## 4. Node and configuration

- Node `https://ns.another.im/chatstyle/0` on the account's own PEP service, one item,
  id `current`.
- Publish-options as every synced list's (`pte_seal.tcl:privateOptions`
  with 1): `pubsub#persist_items` true, `pubsub#max_items` 1,
  `pubsub#send_last_published_item` never, `pubsub#access_model`
  whitelist. Published only through `pubsub.tcl:publishPrivate`.
- Changes reach other devices as PEP notifications (`+notify` in caps),
  taken only from the account's own bare JID.
- The picture: on the account's personal storage service
  (`https://ns.another.im/storage/0`, [storage-0.md](storage-0.md)), an ordinary
  XEP-0363 upload of the ciphertext.

## 5. Processing

Declared by `chatsync.tcl` (constructor) as `pte_seal sync chatstyle` with
`-signer verified`, `-stamp stylesTs`, `-snapshot StylesItem`, `-apply
ApplyStylesItem`.

Writer:

- The styles and their stamp live in the account's settings
  `chatsync_styles` (chat JID, `""` for the default, to its style) and
  `chatsync_styles_ts` (microseconds).
- `set_style` and `clear_style` stamp the list past both the clock and the
  stamp it had and publish it; a call that changes nothing published
  publishes nothing (the same values, or only a secret chat's style).
- `set_style -image PATH`: the file must be a JPEG, PNG or WebP by its own
  first bytes and at most 4 MiB. The other options apply and go up at
  once. Then, when discovery found a personal storage service, the file is
  encrypted like an OMEMO media share (AES-256-GCM, a fresh key and IV,
  `file upload -encrypt 1 -personal 1`); when that service gives no slot or
  takes no PUT, it goes to the transient upload service and is copied into
  the storage with `file keep`. The `aesgcm://` URL, with the type, size,
  dimensions and the plaintext's hash, goes on the style with
  `wallpaper='image'`, which is published again. Without a storage
  service the call fails `no personal storage`; the rest of the style
  stands. A wallpaper change for the chat while the picture goes up wins:
  the upload's end puts nothing on the style.

Reader (`pte_seal.tcl:tacky_pte_list Apply`, then
`chatsync.tcl:ApplyStylesItem`):

1. The item must be a PTE element under `https://ns.another.im/sealed/1`, `by` this
   account, stamped, verifying and opening as [sealed-1.md](sealed-1.md)
   says, signed by this device or another of ours the user verified;
   otherwise it is refused and logged with a fixed reason, never its
   content.
2. A stamp no newer than `chatsync_styles_ts` is ignored.
3. The plaintext must be `<styles xmlns='https://ns.another.im/chatstyle/0'/>`, else
   the item is not read. A `<chat/>` whose `jid` is no chat JID, a
   repeated one and any past the 500th chat are left out; so is an
   attribute out of its set or bounds, and an `<image/>` whose url is not
   `aesgcm://`, whose type, size or hash is not as §3 says.
4. The list replaces the styles here whole, with the item's stamp; this
   device's secret chats keep theirs. Nothing is published back. Every
   chat whose style moved has its row said again, and `chats <ChatStyles>`
   carries the whole list.
5. Each picture not in the file store yet is fetched once (on the apply,
   after the upload here, and at every `<Ready>` for one still missing):
   only when its URL's host is within the domain of the storage service,
   of the upload service or of the account (`file KeepHostOk`, the rule of
   storage-0.md §6), else it is never fetched, left out of what the host
   sees, and logged once. The bytes are checked against the GCM tag and
   the style's `hash` (`file ExpectHashes`) and kept as any OMEMO file is
   (encrypted at rest by default). The row and `<ChatStyles>` are said
   again once it is in.

## 6. Business rules

- At most 500 chats with a style of their own (the default not counted):
  the 501st is refused in words, a change to one of the 500 is not.
- `wallpaper`, `accent`, `dim` and `blur` are at most 64 bytes each (their
  value sets make them shorter); the picture's url at most 1024 bytes.
- The plaintext item at most 131072 bytes, so the sealed item (base64,
  one key per device) fits ejabberd's default stanza limit of 256 KiB; a
  change that would pass it is refused in words.
- One picture per chat. A changed picture is a new URL and is fetched
  again.
- Nothing is ever deleted on the storage service: `-wallpaper` other than
  `image`, and `clear_style`, drop the reference only; the service's own
  quota rules apply.
- A host decodes the picture; libtacky reads only its first bytes for the
  type and size.

## 7. Security considerations

- The server learns the node, the item's size, the stamp and the own
  device ids the item is sealed to (as for every sealed node), not which
  chats have which style; from the storage service, that a file of N
  bytes was uploaded, its name `wallpaper.<ext>`. The key never leaves the
  sealed item.
- It cannot plant, alter or replay a list: the signature binds the content,
  node, item id and stamp to a device of ours the user verified, and an
  older stamp than the one kept here is never applied.
- A forged or altered item still could not make a device fetch from a
  third party: the picture's host must be the account's own services'.
- A swapped file on the storage fails the GCM tag or the hash and is not
  kept.
- It can withhold the item or the file, or delete the node; the styles
  here stay and go back up with the next change.

## 8. Interoperability

No other client reads this node; it is whitelist, so contacts never see it.
A device without an OMEMO identity neither reads nor writes it. A server
without a personal storage service syncs the styles without pictures.
