# Profile style (`https://ns.another.im/profile-style/0`)

| | |
|---|---|
| **Namespace** | `https://ns.another.im/profile-style/0` (node and payload; the wallpaper in `#wallpaper`) |
| **Status** | Implemented, 🔵 MOSTLY in docs/features.md |
| **Since** | v1.3.0 |
| **Code** | `tacky/xmpp/modules/profilestyle.tcl` (`publish`, `clear`, `refresh`, `visible`, `OnNotification`, `TakeStyle`, `OnDataResult`) |
| **Disco feature** | `https://ns.another.im/profile-style/0+notify` (`profilestyle.tcl:constructor`) |
| **Depends on** | XEP-0060, XEP-0163, XEP-0084 (whose data node it copies), XEP-0223 (the private case) |

## 1. Purpose and requirements

What a person shows on their profile beside the avatar (XEP-0084) and the
cover ([cover-0.md](cover-0.md)): a wallpaper and an accent colour. Kept to
that minimum.

- One style per account, published for everyone (public) or for the
  account's own devices only (private).
- Contacts learn of a public one by `+notify`; the owner's devices of
  either the same way.
- The wallpaper's bytes stay out of the style item, as an avatar's stay out
  of its metadata.
- No style, or an empty one: the reader's own (its accent, no wallpaper).

No XEP covers it: XEP-0084 carries the avatar only, XEP-0392 derives a
colour rather than letting one be chosen, and vCard4 (XEP-0292) has no
field for a look. The wallpaper is carried as XEP-0084 carries an avatar.

### Kept apart from the account's colour

How a user tells their own accounts apart -- one colour per account,
tinting its label, a ring on its chats' avatars and its sending chip --
is the user's alone: synced among their devices on the account's default
chat style (sealed, private; [chatstyle-0.md](chatstyle-0.md) §3, `color`),
never published.

The relation goes one way: an account with no colour of its own may take
this profile style's accent, else its XEP-0392 colour. Nothing set as an
account's colour is ever published here.

## 2. Version history

New in v1.3.0.

## 3. Wire format

The style node, `https://ns.another.im/profile-style/0`, holds one item,
id `current`:

```xml
<iq type='set' id='s1'>
  <pubsub xmlns='http://jabber.org/protocol/pubsub'>
    <publish node='https://ns.another.im/profile-style/0'>
      <item id='current'>
        <style xmlns='https://ns.another.im/profile-style/0'
               accent='#c9a0dc' access='public'>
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
- `<wallpaper/>`, at most one: `id` the SHA-1 of the image's bytes in
  lower-case hex, the item id in the data node; `bytes`, `type`, `width`,
  `height` as XEP-0084's `<info/>`, `type` an `image/*`.
- A `<style/>` with neither accent nor wallpaper is no style.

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
style, and a chat from the first of: the chat's own style
([chatstyle-0.md](chatstyle-0.md)), the workspace's appearance, the app's.
An account's colour is in neither chain.

## 7. Interoperability and the future

A client that does not read the namespace sees nothing; nothing is mirrored
into vCard. Later versions may add attributes and children: a reader
ignores what it does not know. A style shared by two people (one sets the
look for both, the other may keep their own) would be a further item or
node naming its members, not a change to `current`.
