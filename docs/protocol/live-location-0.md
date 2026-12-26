# Live location (`https://ns.another.im/live-location/0`)

| | |
|---|---|
| **Namespace** | `https://ns.another.im/live-location/0` (an element beside a XEP-0080 `<geoloc/>` in a `<message/>`) |
| **Status** | Implemented (read only: libtacky sends no live location) |
| **Since** | v1.1.5 |
| **Code** | `tacky/xmpp/messages/content.tcl` (`content::parse_live`), `tacky/xmpp/people/geoloc.tcl` (`geoloc_parse`), `tacky/xmpp/messages/message/content/location.tcl` (`ParseLocation`), `tacky/xmpp/messages/message.tcl` (ParseCorrection's columns), `tacky/xmpp/messages/store/revisions.tcl` (applyEditAt's `norevision`), `tacky/xmpp/messages/messagestore.tcl` (content `location`) |
| **Disco feature** | none |
| **Depends on** | XEP-0080 (1.10), XEP-0308, XEP-0428, RFC 5870 |

## 1. Purpose

A location that moves for a while, as Telegram's live location: one message
whose place is corrected as it moves, then stopped. A gateway sends it; our
client draws "Live until 18:00 · updated 14:02" and "Ended" once stopped.
Sending one from XMPP is not offered (no reliable GPS on a desktop, and a
background location stream is a privacy feature of its own).

## 2. Version history

- v1.1.5: first version.

## 3. Wire format

The first message is a location share (libtacky's `send_location` form) with
`<live/>` beside its `<geoloc/>`:

```xml
<message type='chat' from='4711@telegram.example.org' id='tg-4711-930'>
  <body>geo:52.5163,13.3777;u=20</body>
  <geoloc xmlns='http://jabber.org/protocol/geoloc'>
    <lat>52.5163</lat><lon>13.3777</lon><accuracy>20</accuracy>
  </geoloc>
  <live xmlns='https://ns.another.im/live-location/0' until='2026-10-26T18:00:00Z' heading='90'/>
  <fallback xmlns='urn:xmpp:fallback:0' for='http://jabber.org/protocol/geoloc'/>
</message>
```

Each move is a XEP-0308 correction of it with the new `<geoloc/>`, body and
`<live/>` (a sender throttles them, a gateway to one per 30 s, say). The stop is a
last correction with `stopped='1'` (and `until` the moment it stopped).

- `until`: XEP-0082 date-time, when it ends; required.
- `heading`: degrees from north, an integer 0..359; optional.
- `stopped`: `1`/`true` when it ended; optional.

## 4. Processing

- A location row whose `<geoloc/>` has a `<live/>` has content `location`
  with `live_until` (and `heading`, `live_stopped`).
- A correction of a location row by its author (the rule of every
  correction) that carries a `<geoloc/>` replaces the place and the live
  fields. It does not add a revision to the row's history, so preserve_history
  does not keep a position per move; `edited_ts` says when it last moved.
  The row comes again as `message <Edited>`.
- A move or stop never notifies or counts as unread; the servers skip its
  push (`<no-push/>` of `https://ns.another.im/hints/0`, [hints-0.md](hints-0.md) §4.3).
- Past `until` a host shows it ended even without the stop.

## 5. Security considerations

A live location is a stream of where someone is. Only its sender's
corrections move it. Nothing of it is fetched from anywhere: no map tiles.

## 6. Interoperability

Other clients see a `geo:` message that is edited from time to time.
