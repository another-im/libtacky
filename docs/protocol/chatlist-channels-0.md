# Channels in the chat list (`https://ns.another.im/chatlist-channels/0`)

| | |
|---|---|
| **Namespace** | `https://ns.another.im/chatlist-channels/0` (a XEP-0402 bookmark extension) |
| **Status** | Implemented |
| **Since** | libtacky v1.3.0-rc2 |
| **Code** | `tacky/xmpp/modules/bookmarks.tcl` (`set_listed`, `ListedIn`, `ListedMerge`; `get`'s `listed`) |
| **Disco feature** | None: nothing is announced, the element lives in the account's own bookmarks. |
| **Depends on** | XEP-0402 (or XEP-0048 in XEP-0049 storage, where the conference's other children are kept the same way) |

## 1. Purpose

A MUX room is one row of a chat list: its lobby, the channel whose JID is
the room's. Which of the room's other channels (text or voice) the user
also wants as rows of their own is a choice every device of the account
should share. A voice channel has no XEP-0045 face and no bookmark of its
own, so the choice is kept in the room's bookmark, which every member
holds.

## 2. Wire format

Inside the room's bookmark's `<extensions/>`:

```xml
<conference xmlns='urn:xmpp:bookmarks:1' name='Team' autojoin='true'>
  <nick>juliet</nick>
  <extensions>
    <channels xmlns='https://ns.another.im/chatlist-channels/0'>
      <channel jid='team.dev@mux.example.org'/>
      <channel jid='team.voice@mux.example.org'/>
    </channels>
  </extensions>
</conference>
```

- One `<channel/>` per channel shown, in the order the user set. `jid` is
  the channel's bare JID. No other attributes or children are written.
- No `<channels/>` (or an empty one) means only the lobby is shown.
- The writer replaces `<channels/>` whole and keeps every other extension
  (XEP-0402 §4.2). The room's own JID and repeats are never written.

## 3. Reading

A reader takes every `<channel/>` whose `jid` is a valid bare JID, in
order, repeats left out; anything else is ignored (and dropped by the
next `set_listed`, kept by any other write). A channel named here that the room
no longer lists is the client's to leave out of its list.

## 4. Security

The list is the account's own (its bookmarks node is private); it names
JIDs only and makes nothing joined or left by itself.
