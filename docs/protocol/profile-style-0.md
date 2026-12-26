# Profile style (`https://ns.another.im/profile-style/0`)

> **Removed in 1.3.0.** This node is no longer written or read by libtacky:
> its data is the hosts', kept in the sync store or shared items
> ([sync-0.md](sync-0.md)). Its data is not carried over: each device
> deletes this node once, unread (sync-0.md section 7.2); the 1.2 line's
> `urn:tacky:` node is left to 1.2 devices. The rest of this file describes
> the format 1.3 betas wrote.

| | |
|---|---|
| **Namespace** | `https://ns.another.im/profile-style/0` (node and payload; the wallpaper in `#wallpaper`) |
| **Status** | Implemented, 🔵 MOSTLY in docs/features.md |
| **Since** | v1.3.0 |
| **Code** | Until 1.3.0: `tacky/xmpp/profilestyle.tcl` (`publish`, `clear`, `withdraw`, `refresh`, `visible`, `OnNotification`, `TakeStyle`, `OnDataResult`) |
| **Disco feature** | `https://ns.another.im/profile-style/0+notify` (`profilestyle.tcl:constructor`) |
| **Depends on** | XEP-0060, XEP-0163, XEP-0084 (whose data node it copies), XEP-0223 (the private case) |

## 1. Purpose and requirements

What a person shows on their profile beside the avatar (XEP-0084) and the
cover ([cover-0.md](cover-0.md)): a background (a pattern, a plain colour,
a wallpaper picture or none) and an accent colour. Kept to that minimum.

- One style per account, published for everyone (public). The private
  case (the account's own devices only) is deprecated since 1.3.0-rc7: it
  is still read, and a host withdraws it.
- Contacts learn of a public one by `+notify`; the owner's devices of
  either the same way.
- The wallpaper's bytes stay out of the style item, as an avatar's stay out
  of its metadata.
- No style, or an empty one: the reader's own (its accent, no wallpaper).

No XEP covers it: XEP-0084 carries the avatar only, XEP-0392 derives a
colour rather than letting one be chosen, and vCard4 (XEP-0292) has no
field for a look. The wallpaper is carried as XEP-0084 carries an avatar.

### Kept apart: the public copy of the account's appearance

The account's accent and background are the user's own, always synced
privately among their devices: sealed on the account's default chat style
([chatstyle-0.md](chatstyle-0.md) §3, `color`, `wallpaper`, `<image/>`),
which only the account's own OMEMO devices can open. That is their source
of truth.

This node is only their optional public copy. A host publishes it when
the account's publish flag ([style-publish-0.md](style-publish-0.md),
the host's "Publish appearance" switch, off by default) is on, and keeps it in step with the
accent and background; when the flag goes off it calls `withdraw`, which
leaves nothing of the style on the server. libtacky never publishes a
profile style by itself.

Nothing flows the other way: a contact's published style never changes
our accent. Which look a chat takes (the contact's published one, the
account's default, or the chat's own) is the viewer's per-chat `look`
(chatstyle-0 §3), sealed as well.

## 2. Version history

New in v1.3.0. Since 1.3.0-rc7: `background`, `withdraw`, and `access
private` deprecated (still read), `<Failed>`; `withdraw`
never widens a node, and a wallpaper taken away deletes its data node.

## 3. Wire format

The style node, `https://ns.another.im/profile-style/0`, holds one item,
id `current`:

```xml
<iq type='set' id='s1'>
  <pubsub xmlns='http://jabber.org/protocol/pubsub'>
    <publish node='https://ns.another.im/profile-style/0'>
      <item id='current'>
        <style xmlns='https://ns.another.im/profile-style/0'
               accent='#c9a0dc' access='public' background='image'>
          <wallpaper id='8ad1f3e0c7b6...' bytes='98114' type='image/jpeg'
                     width='1080' height='1920'/>
        </style>
      </item>
    </publish>
    <publish-options>
      <x xmlns='jabber:x:data' type='submit'>
        <field var='FORM_TYPE' type='hidden'>
          <value>http://jabber.org/protocol/pubsub#publish-options</value>
        </field>
        <field var='pubsub#access_model'><value>open</value></field>
      </x>
    </publish-options>
  </pubsub>
</iq>
```

- `accent`: `#rgb` or `#rrggbb`, lower-case, or `auto` (the reader derives
  it from the wallpaper). Absent: the reader's own accent.
- `access`: `public` or `private`, a note for the owner's other devices
  (which switch the owner chose); the node's access model is what holds.
  Readers other than the owner ignore it.
- `background` (since 1.3.0-rc7): what the profile is drawn over,
  `pattern`, `plain`, `image` or `none`. `image` only together with a
  `<wallpaper/>`; a `<wallpaper/>` without `background` (an older
  publisher's) reads as `image`. A value out of the set, and `image`
  without a wallpaper, are left out. Absent with no wallpaper: the
  reader's own.
- `<wallpaper/>`, at most one: `id` the SHA-1 of the image's bytes in
  lower-case hex, the item id in the data node; `bytes`, `type`, `width`,
  `height` as XEP-0084's `<info/>`, `type` one of `image/png`,
  `image/jpeg`, `image/webp`, `image/gif` (any other type, `image/svg+xml`
  among them, is read as none and the host sniffs the bytes).
- A `<style/>` with no accent, background or wallpaper is no style.

The wallpaper's data node, `https://ns.another.im/profile-style/0#wallpaper`,
item id the SHA-1, payload the bytes in base64, as XEP-0084's data node:

```xml
<item id='8ad1f3e0c7b6...'>
  <data xmlns='https://ns.another.im/profile-style/0#wallpaper'>/9j/4AAQ...</data>
</item>
```

## 4. Access

Both nodes carry `pubsub#access_model` in publish-options on every publish:

- public: `open`.
- private: `whitelist` with `pubsub#persist_items` true, through
  `pubsub.tcl:publishPrivate`, so a server without publish-options gets
  nothing rather than an open node. The owner is the whitelist's only
  member: the account's own devices read it, nobody else.

A node whose configuration differs is reconfigured by the pubsub module's
precondition recovery (`pubsub.tcl:OnOptionsPublished`).

Switching:

- public to private: an empty `<style/>` is published at `open` first, so
  every contact told of the old style drops it; then the wallpaper's bytes
  (if any) and the style at `whitelist`.
- private to public: the wallpaper's bytes are published again at `open`
  (which reconfigures the data node), then the style.
- a wallpaper taken away (`-wallpaper ""`, a background of pattern, plain
  or none; since 1.3.0-rc7): after the style, the data node is deleted by
  an XEP-0060 §8.4 owner delete (`item-not-found` counts as done), so the
  old picture's bytes are no longer readable there.

A refused `publish` or `withdraw` answers its `-onerror` and is told as
`<Failed>` (`op`, `condition`, `error`); libtacky sends nothing again by
itself. `refresh` with our own JID reads back what our node holds.

Withdrawing (`withdraw`, since 1.3.0-rc7; the "Publish appearance" switch
turned off):

1. A public style (or one this device does not know): an empty
   `<style/>`, so every contact told of the old style drops it. It goes
   without publish-options, so the node keeps the access model it has: a
   node at `whitelist` is never opened for it (since 1.3.0-rc7; before,
   it asked `open` and the precondition recovery reconfigured a whitelist
   node to open first, showing its old item). A precondition-not-met
   answer leads to the deletes, never to a configure. A private style is
   not emptied (only our own devices read it): withdraw starts at 2.

   ```xml
   <publish node='https://ns.another.im/profile-style/0'>
     <item id='current'><style xmlns='https://ns.another.im/profile-style/0'/></item>
   </publish>
   ```
2. The data node and then the style node deleted, XEP-0060 §8.4 owner
   deletes on the account's own PEP service; `item-not-found` counts as
   done:

   ```xml
   <iq type='set' id='w2'>
     <pubsub xmlns='http://jabber.org/protocol/pubsub#owner'>
       <delete node='https://ns.another.im/profile-style/0#wallpaper'/>
     </pubsub>
   </iq>
   <iq type='set' id='w3'>
     <pubsub xmlns='http://jabber.org/protocol/pubsub#owner'>
       <delete node='https://ns.another.im/profile-style/0'/>
     </pubsub>
   </iq>
   ```
3. Our local copy is forgotten and `<Update>` told for our own JID.
   Contacts see the delete notification (or the empty style) and drop
   theirs; afterwards a read of either node answers `item-not-found`.

## 5. Rules

- Publishing: a wallpaper at most 128 KiB (131,072 bytes), so the data
  item's stanza (base64) stays well under the 256 KiB ejabberd and Prosody
  take by default; a larger one is refused before anything is sent
  (`{TACKY PROFILESTYLE TOO_LARGE}`). The data item first, the style only
  after the server's result. A publish names only what changes; the rest
  is kept from our cached style.
- Reading: a notification is taken from our own account or a roster
  contact only, from the bare JID (`pubsub.tcl` `-contacts`); `refresh`
  reads anyone's node (a stranger's profile page), and `item-not-found`,
  `forbidden`, `not-authorized` or `not-allowed` (ejabberd's answer for a
  whitelist node) mean no style.
- A value out of its set is left out.
- A contact's wallpaper is fetched by its item id only while the host shows
  the contact (`visible`), else when it is next shown; our own always.
- Bytes whose SHA-1 is not the announced id are dropped, as are those over
  1 MiB. A `url` in a `<wallpaper/>` is never fetched.
- Wallpapers are kept once per SHA-1, shared by every JID naming them, and
  dropped when none does.
- A retract of `current`, a purge or a delete of the style node removes the
  style.

## 6. Precedence in a host

Libtacky only carries the style; a host decides where it draws. The
another.im app draws a contact's profile page over that contact's profile
style. A chat takes the look its per-chat `look` names (chatstyle-0 §3):
`theirs` this profile style, `default` the account's default (its accent
and background), `own` the chat's own entry; with no `look`, own when the
entry has a look, else theirs when the contact publishes one, else
default. Below that the workspace's appearance, then the app's. Our own
account's accent and background come from chatstyle-0, never from this
node, even when it is published.

## 7. Interoperability and the future

A client that does not read the namespace sees nothing; nothing is mirrored
into vCard. Later versions may add attributes and children: a reader
ignores what it does not know. A style shared by two people (one sets the
look for both, the other may keep their own) would be a further item or
node naming its members, not a change to `current`.

## 8. Privacy

| The user's choice | Who sees the accent and background | What the server sees |
|---|---|---|
| `publish` off (the default) | the account's own OMEMO devices only (chatstyle-0, sealed) | the sealed item's size, stamp and the own device ids it is sealed to; the picture as an encrypted file of N bytes on the upload service. Not the colour, not the picture, not that a switch exists |
| `publish` on | everyone who can read the account's PEP (access `open`): contacts by `+notify`, anyone by `refresh` | everything public: the accent, the background word, the wallpaper's bytes and their SHA-1 |
| turned off again (`withdraw`) | nobody, once contacts took the empty style or the delete | that the nodes were emptied and deleted; what a contact or the server kept from before is out of our hands |
| per-chat `look` | the viewer's own devices only (chatstyle-0, sealed) | nothing: not which chats take whose look |

Nothing else of the account's appearance goes to a contact: the label
(the account's name among the user's accounts) is never published, and a
chat's own look is never sent to its peer. `access private` keeps the
style off contacts but in a node the server reads in the clear; it is
deprecated for that reason, and a host withdraws it.
