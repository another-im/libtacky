# A gateway room's kind (`https://ns.another.im/room/1`)

| | |
|---|---|
| **Namespace** | `https://ns.another.im/room/1` (the FORM_TYPE of a XEP-0128 form in a room's disco#info) |
| **Status** | Implemented (read only; tackygram writes it) |
| **Since** | v1.2.0-beta5 (under the `urn:tacky:` prefix until v1.3.0-beta4) |
| **Code** | `tacky/xmpp/rooms/muc/roominfo.tcl` (`NS_ROOM_KIND`, `ParseRoomInfo`, `LearnKind`, `KindOf`), `tacky/xmpp/rooms/muc/membership.tcl` (`MembershipNotices`), `tacky/xmpp/messages/chatlist.tcl` (`ChatEntry.channel`, the `channel` tag rule) |
| **Disco feature** | none |
| **Depends on** | XEP-0045, XEP-0030, XEP-0128 |

## 1. Purpose

A gateway's room stands for a chat of the other network, which may be a
group, a supergroup, a forum or a broadcast channel. A client shows a
broadcast channel differently (a chat-list `channel` row, no join and
leave notices of its own), so the room says what it is.

## 2. Wire format

A second form in the room's disco#info, beside `muc#roominfo`:

```xml
<query xmlns='http://jabber.org/protocol/disco#info'>
  <identity category='conference' type='text' name='News'/>
  <feature var='http://jabber.org/protocol/muc'/>
  <x xmlns='jabber:x:data' type='result'>
    <field var='FORM_TYPE' type='hidden'><value>https://ns.another.im/room/1</value></field>
    <field var='kind'><value>channel</value></field>
  </x>
</query>
```

- `kind`: `group`, `supergroup`, `forum`, `channel` or `gigagroup` from a
  Telegram gateway; any other word of 1 to 32 letters is kept as it is.
- Other fields may follow; nothing here reads them.

## 3. Processing (client)

- The first such form of an answer is read; `kind` is trimmed and lower
  case, and anything that is not 1 to 32 letters a-z reads as none.
- Only `kind` is kept, per room in the account's store (`muc_kind`), so a
  row says `channel` across restarts before the room answers again; an
  answer without the form forgets it. A change is published as
  `muc:<Kind>`.
- `ChatEntry.channel` is 1 for a room whose kind is `channel`.
- A room with any kind tells joins, leaves and nick changes by its
  network's own service messages, so no membership notice of ours is
  filed for it.
