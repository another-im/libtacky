# Profile cover (`https://ns.another.im/cover/0`)

> **Removed in 1.3.0.** This node is no longer written or read by libtacky:
> its data is the hosts', kept in the sync store or shared items
> ([sync-0.md](sync-0.md)). Its data is not carried over: each device
> deletes this node once, unread (sync-0.md section 7.2); the 1.2 line's
> `urn:tacky:` node is left to 1.2 devices. The rest of this file describes
> the format 1.3 betas wrote.

| | |
|---|---|
| **Namespace** | `https://ns.another.im/cover/0` (nodes `#data` and `#metadata`) |
| **Status** | Implemented, 🔵 MOSTLY in docs/features.md |
| **Since** | v1.3.0-rc2 |
| **Code** | Until 1.3.0: `tacky/xmpp/cover.tcl` (`publish`, `disable`, `refresh`, `visible`, `OnNotification`, `TakeMetadata`, `OnDataResult`) |
| **Disco feature** | `https://ns.another.im/cover/0#metadata+notify` (`cover.tcl:constructor`) |
| **Depends on** | XEP-0060, XEP-0163, XEP-0084 (whose shape it copies), XEP-0222 |

## 1. Purpose and requirements

A wide picture a person shows behind their avatar, name and address on
their profile. No XEP has one; it is published the way XEP-0084 publishes
an avatar, so a client that reads avatars needs little to read covers.

- One cover per account, a PNG, JPEG, WebP or GIF, sent as the publisher prepared it.
- Contacts learn of it by `+notify`, as of an avatar.
- The access model follows the profile's visibility, as the avatar's nodes do.
- No cover: a reader shows something of its own (the account's XEP-0392 colour).

## 2. Version history

New in v1.3.0-rc2.

## 3. Wire format

Two PEP nodes of the publisher's bare JID.

The data node, `https://ns.another.im/cover/0#data`; the item id is the
image's SHA-1 in lower-case hex, the payload its bytes in base64:

```xml
<iq type='set' id='c1'>
  <pubsub xmlns='http://jabber.org/protocol/pubsub'>
    <publish node='https://ns.another.im/cover/0#data'>
      <item id='8ad1f3e0c7b6...'>
        <data xmlns='https://ns.another.im/cover/0#data'>/9j/4AAQSkZJRgABAQ...</data>
      </item>
    </publish>
  </pubsub>
</iq>
```

Then, once the server has the data, the metadata node,
`https://ns.another.im/cover/0#metadata`, the item id the same SHA-1:

```xml
<iq type='set' id='c2'>
  <pubsub xmlns='http://jabber.org/protocol/pubsub'>
    <publish node='https://ns.another.im/cover/0#metadata'>
      <item id='8ad1f3e0c7b6...'>
        <metadata xmlns='https://ns.another.im/cover/0#metadata'>
          <info id='8ad1f3e0c7b6...' bytes='52114' type='image/jpeg' width='1080' height='360'/>
        </metadata>
      </item>
    </publish>
  </pubsub>
</iq>
```

- `id` (required): the SHA-1 of the image's bytes, the data item's id.
- `bytes`, `type`, `width`, `height`: as XEP-0084's `<info/>`; `type` one of
  `image/png`, `image/jpeg`, `image/webp`, `image/gif` (any other type,
  `image/svg+xml` among them, is read as none and the host sniffs the bytes).
- One `<info/>` is written. A reader takes the first that names an item of
  the data node by a SHA-1 (no `url`) and is at most 1 MiB; later
  versions may list more.
- An empty `<metadata/>` removes the cover. So does the current item
  retracted, or the node purged or deleted.
- Both publishes carry `pubsub#access_model` once the user has chosen a
  profile visibility (XEP-0222 publish-options): `presence` for contacts,
  `open` for basic and public.

## 4. Rules

- Publishing: at most 72 KiB (73,728 bytes) per image, keeping the stanza
  under 100 KiB; a larger one is refused before anything is sent. The data
  item first, the metadata only after the server's result
  (`cover.tcl:OnDataPublished`).
- Reading: a notification is taken from our own account or a roster
  contact only, from the bare JID (`pubsub.tcl` `-contacts`).
- A contact's image is fetched by its item id only while the host shows
  the contact (`visible`), else when it is next shown; our own always
  (`cover.tcl:TakeMetadata`).
- Bytes whose SHA-1 is not the announced id are dropped, as are those
  over 1 MiB (`cover.tcl:OnDataResult`).
- Images are kept once per SHA-1, shared by every JID naming them, and
  dropped when none does (`cover.tcl:Release`).
- A `url` in an `<info/>` is never fetched.

## 5. Interoperability

A client that does not read the namespace sees nothing. Nothing is
mirrored into vCard.
