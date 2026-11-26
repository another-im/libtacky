# A room's folders (`https://ns.another.im/folders/0`)

| | |
|---|---|
| **Namespace** | `https://ns.another.im/folders/0` (a XEP-0402 bookmark extension) |
| **Status** | Implemented (read) |
| **Since** | libtacky v1.3.0 |
| **Code** | `tacky/xmpp/modules/bookmarks.tcl` (`FoldersIn`; `get`'s `groups`), `tacky/xmpp/modules/chatlist.tcl` (the room row's `groups`) |
| **Disco feature** | None: the element lives in the account's own bookmarks. |
| **Depends on** | XEP-0402 |

## 1. Purpose

A contact's roster groups file it in folders; a room has no roster item.
A gateway that knows the folders a group or channel is in (tackygram: a
Telegram chat folder) writes them into the room's bookmark, so a client
files the room beside the folder's people.

## 2. Wire format

Inside the room's bookmark's `<extensions/>`:

```xml
<conference xmlns='urn:xmpp:bookmarks:1' name='Book club' autojoin='true'>
  <extensions>
    <folders xmlns='https://ns.another.im/folders/0'>
      <folder>Friends</folder>
      <folder>Reading</folder>
    </folders>
  </extensions>
</conference>
```

- One `<folder/>` per folder, its text the folder's name, as a roster
  `<group/>` names one. No attributes.
- No `<folders/>` (or an empty one) means the room is in no folder.
- A writer replaces `<folders/>` whole and keeps every other extension
  (XEP-0402 §4.2).

## 3. Reading

A reader takes every non-empty `<folder/>` (trimmed, repeats left out, at
most 64) as the room's groups: libtacky answers them as `Bookmark.groups`
and the room's `ChatEntry.groups`, so a workspace's `groups` rule matches a
room as it matches a contact.

## 4. Security

The element is in the account's own private bookmarks node; it names
folders only.
