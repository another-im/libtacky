# A chat's groups as folders (`https://ns.another.im/folders/0`)

| | |
|---|---|
| **Namespace** | `https://ns.another.im/folders/0` (a XEP-0402 bookmark extension, a private PEP node of the account's for rooms with no bookmark, and an iq payload to a gateway) |
| **Status** | Implemented |
| **Since** | libtacky v1.3.0 |
| **Code** | `tacky/xmpp/modules/bookmarks.tcl` (`set_groups`, `FoldersIn`, `FoldersMerge`; `get`'s `groups`), `tacky/xmpp/modules/chatlist.tcl` (the room row's `groups`; `setLooseGroups`, `FoldersItem`, `ApplyFoldersItem` for a room with no bookmark, §3), `tacky/xmpp/modules/roster.tcl` (`item`, `TellFolders`, `OnFoldersInfo`) |
| **Disco feature** | `https://ns.another.im/folders/0` on a gateway that takes the iq (§4). A client announces only `https://ns.another.im/folders/0+notify` (XEP-0163, for §3's node). |
| **Depends on** | RFC 6121 roster groups, XEP-0402 (or XEP-0048 in XEP-0049 storage, where a conference's other children are kept the same way), XEP-0100; for §3 XEP-0060, XEP-0163, XEP-0223 and [sealed-1.md](sealed-1.md) |

## 1. Purpose

A contact is put in groups by its roster item (RFC 6121 §2.1.2.2). A
chat list that draws groups as folders (Telegram's) wants its rooms in
them too: a folder holds people, groups and channels alike. And a chat
on a gateway lives in the other network's folders, which should follow
the user's change in the XMPP client, as the client's groups follow a
change made on the other network.

So:

- a room's groups are kept in its bookmark (§2), every device of the
  account reading them, as a contact's are kept in its roster item;
- a room the account has no bookmark for (a room read by MUC/Sub alone,
  a MUX channel listed with no bookmark) keeps them in a private list of
  the account's (§3);
- a gateway that carries its network's folders writes them as the
  contacts' roster groups and the rooms' bookmark groups, and takes the
  user's change of either by an iq (§4).

## 2. A room's groups: the bookmark extension

Inside the room's bookmark's `<extensions/>`:

```xml
<conference xmlns='urn:xmpp:bookmarks:1' name='Book club' autojoin='true'>
  <nick>juliet</nick>
  <extensions>
    <folders xmlns='https://ns.another.im/folders/0'>
      <folder>Friends</folder>
      <folder>Reading</folder>
    </folders>
  </extensions>
</conference>
```

- One `<folder/>` per group, its text the group's name (as a roster
  `<group/>`'s). No attributes; no other children are written.
- No `<folders/>` (or an empty one) means the room is in no group.
- The writer replaces `<folders/>` whole and keeps every other extension
  (XEP-0402 §4.2): `bookmarks set_groups` (sorted, blank names and
  repeats left out).
- A reader takes every `<folder/>`'s trimmed text that is not empty,
  repeats left out, at most 64 (`FoldersIn`), as the room's `groups`: `bookmarks
  get` (Bookmark.groups) and the room's chat-list row (ChatEntry.groups),
  which a workspace's `groups` rule then takes as it takes a contact's.

## 3. A room with no bookmark: the account's private list

> **Superseded in 1.4.0** by the sync store's open tier, an entry
> `folders/<room>` `["name",…]` per room (the groups as below, sorted), a
> tombstone for a room whose groups went ([sync-0.md](sync-0.md) section
> 7.4), so groups changed for two rooms on two devices at once both hold.
> The store's open tier takes an item signed by any own device OMEMO
> encrypts to: the signer rule loosens from verified to usable by the
> owner's ruling. Each device of 1.4.0 reads the node below once to move
> its list into the store (section 7.5), and never reads, writes or
> advertises it again; once moved it deletes the node (an owner
> `<delete/>`, once per device; section 7.5; the bookmarks' folders/0
> extension of section 2 is no node and stays). A device of 1.3.10 puts it
> back at its next session as it last wrote it and goes on with it alone or with other
> 1.3.10 devices, getting no change from updated devices nor they from it,
> until it updates and its list is merged in. Sections 2 and 4 (the
> bookmark extension and the gateway's iq) are unchanged. The rest of this
> section describes the node as 1.3.10 used it.

A room listed in the chat list with no bookmark -- a room read by
MUC/Sub alone, or a MUX channel with no XEP-0045 face -- has nowhere to put §2's
extension. Its groups go to one list of the account's instead, on its
own PEP node `https://ns.another.im/folders/0`:

```xml
<chats xmlns='https://ns.another.im/folders/0'>
  <chat jid='myproject.secret@mux.example.org'>
    <folder>Work</folder>
  </chat>
</chats>
```

- One `<chat/>` per room in at least one group, `jid` the room's bare
  JID (lower case), one `<folder/>` per group as in §2, sorted. A room in
  no group is left out.
- The list is the plaintext of a XEP-0477 item under
  `https://ns.another.im/sealed/1`, item id `current`, stamped with the
  list's own stamp, published with the options of
  [chatpins-0.md](chatpins-0.md) section 3 (whitelist access,
  persistent, one item, `send_last_published_item` never): the server
  never reads it. A newer list (by its stamp) replaces the one a device
  holds whole; one no newer is ignored. A device without an OMEMO
  identity keeps its list to itself, as the pins.
- A reader takes each `<chat/>` whose `jid` is a room's bare JID (a
  local part, no resource), the first of a repeated one, and its groups
  as §2 does (trimmed, not empty, repeats left out, at most 64).
- `bookmarks set_groups` writes it for a room with no bookmark that the
  chat list has a row for (libtacky `chatlist setLooseGroups`); a room
  neither bookmarked nor listed is refused. The room's row
  (ChatEntry.groups) carries the groups. Once the room has a bookmark,
  the bookmark's groups are the row's.
- Nothing is told to a gateway: such a room is no gateway's.

## 4. Telling a gateway

A gateway that keeps its network's folders as groups announces the
feature on its domain:

```xml
<feature var='https://ns.another.im/folders/0'/>
```

When the user changes the groups of a chat on that gateway -- a
contact's roster item (`roster item -groups`, a list unlike the stored
one) or a room's bookmark (`bookmarks set_groups`) -- the client sends the
chat's whole new list to the gateway, after the roster set or the
bookmark publish:

```xml
<iq type='set' to='telegram.example.org' id='f1'>
  <folders xmlns='https://ns.another.im/folders/0' jid='12345@telegram.example.org'>
    <folder>Friends</folder>
    <folder>Work</folder>
  </folders>
</iq>
```

- `jid` is the chat's bare JID on the gateway's domain: a user's or a
  room's. An empty `<folders/>` takes the chat out of every folder.
- The client tells only a gateway the account is registered with (the
  gateway's domain in the roster at subscription `to` or `both`, as the
  blocklist's copies; roster `transportUser`), and only one whose
  disco#info lists the feature (`TellFolders`, `OnFoldersInfo`). A push
  from the server (the gateway's own change) is never told back.
- The gateway answers an empty result once the other network took it,
  or an error (a `<text/>` saying why). The client logs a refusal; the
  gateway's next sync puts the groups back as the other network has
  them, so nothing is left half-changed.

What the gateway does with the list is its network's matter. The
reference gateway (tackygram, Telegram) adds the chat to the folders the
list names and takes it out of those it leaves out, makes a folder for a
name that is none yet, and leaves a folder the chat would leave empty
as it is (Telegram refuses an empty folder).

## 5. Security

- The bookmark extension is the account's own (its bookmarks node is
  private); it names groups only and joins or leaves nothing. §3's list
  is sealed to the account's own devices and signed by one of them.
- The iq goes only to a gateway the user registered with, which already
  holds the chats and their folders on the other network; it tells the
  gateway nothing the user did not ask it to do there.
- A gateway takes the iq only from its registered user's bare JID, and
  only for a chat on its own domain of that user.
