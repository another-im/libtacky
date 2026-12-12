# Appearance publish flag (`https://ns.another.im/style-publish/0`)

> **Removed in 1.3.0.** This node is no longer written or read by libtacky:
> its data is the hosts', kept in the sync store or shared items
> ([sync-0.md](sync-0.md)). Its data is not carried over: each device
> deletes this node once, unread (sync-0.md section 7.2); the 1.2 line's
> `urn:tacky:` node is left to 1.2 devices. The rest of this file describes
> the format 1.3 betas wrote.

| | |
|---|---|
| **Namespace** | `https://ns.another.im/style-publish/0` (node and payload) |
| **Status** | Implemented (docs/features.md: 🔵 MOSTLY, the chatstyle/0 row) |
| **Since** | libtacky v1.3.0-rc7 |
| **Code** | `tacky/xmpp/modules/chatsync.tcl` (`set_style -publish`, `SetPublish`, `PublishItem`, `ApplyPublishItem`, `LoadPublish`), `tacky/xmpp/modules/pte_seal.tcl` (`tacky_pte_list`) |
| **Disco feature** | `https://ns.another.im/style-publish/0+notify` (XEP-0163 notification filter; `tacky/xmpp/modules/pte_seal.tcl:tacky_pte_list` constructor). No plain feature. |
| **Depends on** | XEP-0060, XEP-0163, XEP-0223, XEP-0477, [sealed-1.md](sealed-1.md), [chatstyle-0.md](chatstyle-0.md), [profile-style-0.md](profile-style-0.md) |

## 1. Purpose and requirements

The host's "Publish appearance" switch: whether it publishes the
account's accent and background to contacts as its profile style
([profile-style-0.md](profile-style-0.md)). The same on every device of
the account.

- The newest explicit flip wins. An edit of the chat styles
  ([chatstyle-0.md](chatstyle-0.md)) never moves it: a device that was
  offline and sends its newer styles list on reconnect must not turn the
  switch back (finding R15-4).
- The server must not read or plant it.
- libtacky never publishes a profile style because of it.

## 2. Version history

- `https://ns.another.im/style-publish/0`: the only version (since
  1.3.0-rc7). Before it, 1.3.0-rc7 dev builds kept the flag as
  `publish='1'` on the chat styles list's default entry; see §5,
  migration.
- Since 1.3.11 an own device counts as one the user verified when it is
  trusted here, here as for every `-signer verified` list
  ([sealed-1.md §5.2](sealed-1.md#52-reading)), and only a comparison
  trusts one (the verify window, a scanned code, a device link, or such a
  verification synced); one trusted before 1.3.11 without a comparison
  still counts, and one the blind-trust setting alone covers (undecided)
  does not. The wire is unchanged.

## 3. Wire format

The plaintext (the payload sealed into the item), built by
`chatsync.tcl:PublishItem`:

```xml
<publish xmlns='https://ns.another.im/style-publish/0' on='1'/>
```

- `on`: `1` (publish) or `0` (do not). An off is an item too, so it
  carries its own stamp. Any other value: the item is not read.

On the node it is a XEP-0477 item under `https://ns.another.im/sealed/1`,
item id `current`, stamped with the flag's own stamp, with the
publish-options of [chatpins-0.md](chatpins-0.md) section 3.

## 4. Node and configuration

As [chatpins-0.md](chatpins-0.md) section 4, under the node
`https://ns.another.im/style-publish/0`.

## 5. Processing

Declared by `chatsync.tcl` (constructor) as `pte_seal sync style-publish`
with `-signer verified`, `-stamp publishTs`, `-snapshot PublishItem`,
`-apply ApplyPublishItem`.

Writer:

- The flag and its stamp live in the account's settings
  `chatsync_style_publish` (`0` or `1`; unset before any choice) and
  `chatsync_style_publish_ts` (microseconds).
- `chats set_style -publish 0|1` (no `-jid`) stamps the flag past both the
  clock and the stamp it had, the same value again included (an explicit
  choice), and publishes it. It sends no chat styles list. A flag never
  chosen (stamp 0) is never published.
- `clear_style` of the account's default leaves the flag.

Reader (`pte_seal.tcl:tacky_pte_list Apply`, then
`chatsync.tcl:ApplyPublishItem`):

1. As [chatstyle-0.md](chatstyle-0.md) §5 step 1.
2. A stamp no newer than `chatsync_style_publish_ts` is ignored.
3. The plaintext must be `<publish/>` of this namespace with `on` as §3
   says, else the item is not read.
4. The flag and its stamp are taken. When the flag moved,
   `chats <ChatStyles>` says every style again. Nothing is published back.

The host reads the flag as `publish` on the account's default
(`chats style`, `chats styles`, `ChatStyle.publish`); with the flag on and
no default style, the default shows `publish` alone.

Migration from the dev builds' `publish='1'` on the chat styles list, while
no flag of its own is kept here (stamp 0):

- A store whose default entry holds `publish` (`LoadPublish`): the flag is
  taken from it with stamp 1, and the entry no longer holds it. The styles
  list's stamp stays, so the next styles edit sends the list without it.
- A newer styles list read with `publish='1'` on its default
  (`ApplyStylesItem`): the flag is taken as on with stamp 1 and goes up to
  this node.
- Stamp 1 is older than any explicit flip, so a flag item on the node
  wins over it. Once a flag is kept here, `publish` on a styles list is
  ignored.

A dev build that predates this node reads the new styles list without
`publish` and shows the switch off; its next connect check withdraws the
public copy (no tagged release wrote the old flag).

## 6. Business rules

- One flag per account, on the account's default only (`-publish` with a
  `-jid` is refused).
- Last explicit flip wins, by stamp. Equal stamps are ignored.

## 7. Security considerations

As [chatpins-0.md](chatpins-0.md) section 7: the server sees the node,
the stamp, the size and the recipient devices. The node's existence and
its item's updates show the server that the user flips the switch, not
which way (the public profile-style node itself shows that). A forged or
replayed older item is never applied; only a device the user verified can
sign one.

## 8. Interoperability

No other client reads this node, and no standard one exists.
