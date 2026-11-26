# A chat's groups as folders (`https://ns.another.im/folders/0`)

| | |
|---|---|
| **Namespace** | `https://ns.another.im/folders/0` (a XEP-0402 bookmark extension, and an iq payload to a gateway) |
| **Status** | Implemented |
| **Since** | libtacky v1.3.0 |
| **Code** | `tacky/xmpp/modules/bookmarks.tcl` (`set_groups`, `FoldersIn`, `FoldersMerge`; `get`'s `groups`), `tacky/xmpp/modules/chatlist.tcl` (the room row's `groups`), `tacky/xmpp/modules/roster.tcl` (`item`, `TellFolders`, `OnFoldersInfo`) |
| **Disco feature** | `https://ns.another.im/folders/0` on a gateway that takes the iq (§3). A client announces nothing. |
| **Depends on** | RFC 6121 roster groups, XEP-0402 (or XEP-0048 in XEP-0049 storage, where a conference's other children are kept the same way), XEP-0100 |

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
- a gateway that carries its network's folders writes them as the
  contacts' roster groups and the rooms' bookmark groups, and takes the
  user's change of either by an iq (§3).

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

## 3. Telling a gateway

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

## 4. Security

- The bookmark extension is the account's own (its bookmarks node is
  private); it names groups only and joins or leaves nothing.
- The iq goes only to a gateway the user registered with, which already
  holds the chats and their folders on the other network; it tells the
  gateway nothing the user did not ask it to do there.
- A gateway takes the iq only from its registered user's bare JID, and
  only for a chat on its own domain of that user.
