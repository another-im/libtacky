# A status that ends by itself (`https://ns.another.im/pep-expiry/0`)

| | |
|---|---|
| **Namespace** | `https://ns.another.im/pep-expiry/0` (the `<expires/>` element) |
| **Status** | Implemented. features.md: 🔵 MOSTLY |
| **Since** | libtacky v1.1.0-beta1 |
| **Code** | `tacky/xmpp/people/pepexpiry.tcl`, `tacky/xmpp/people/mood.tcl`, `tacky/xmpp/people/activity.tcl` |
| **Disco feature** | none |
| **Depends on** | XEP-0082 (DateTime), XEP-0107 User Mood, XEP-0108 User Activity, XEP-0163 PEP |

## 1. Purpose and requirements

A mood or an activity often holds for a while only ("in a meeting until
six"). This extension lets the publisher say when the status ends, so that
readers stop showing it at that moment even if the publisher is offline, and
the publisher takes it off the server once it is due.

Requirements: other clients must see a normal status (no breakage); a
status another device of the account published since must never be cleared
by the expiry of an older one.

## 2. Version history

- `:0` (v1.1.0-beta1): the only version.

## 3. Wire format

One optional element inside the XEP-0107 `<mood/>` or the XEP-0108
`<activity/>` payload, after the value and the `<text/>`
(`mood.tcl:ItemFor`, `activity.tcl:ItemFor`, `pepexpiry.tcl:pep_expiry_node`):

```xml
<iq type='set' id='m1'>
  <pubsub xmlns='http://jabber.org/protocol/pubsub'>
    <publish node='http://jabber.org/protocol/mood'>
      <item id='current'>
        <mood xmlns='http://jabber.org/protocol/mood'>
          <stressed/>
          <text>In a meeting</text>
          <expires xmlns='https://ns.another.im/pep-expiry/0' at='2026-10-21T18:00:00Z'/>
        </mood>
      </item>
    </publish>
  </pubsub>
</iq>
```

```xml
<activity xmlns='http://jabber.org/protocol/activity'>
  <working><in_a_meeting/></working>
  <text>Planning</text>
  <expires xmlns='https://ns.another.im/pep-expiry/0' at='2026-10-21T18:30:00.500000Z'/>
</activity>
```

`at` is a XEP-0082 DateTime in UTC. The writer keeps the expiry to the
millisecond and writes fractional seconds (six digits) only when they are
not zero (`mam.tcl:FormatTimestampISO`). A reader takes the first
`<expires/>` of this namespace among the payload's children; an `at` that
does not parse, or is not after the epoch, counts as no expiry
(`pepexpiry.tcl:pep_expiry_parse`).

## 4. Node and configuration

No node of its own: the element rides in the XEP-0107 node
`http://jabber.org/protocol/mood` and the XEP-0108 node
`http://jabber.org/protocol/activity`, item id `current`, published with the
server's default access model (presence), no publish-options
(`mood.tcl:Publish`, `activity.tcl:Publish`).

## 5. Processing

### 5.1 Writer

- `mood set -expires US` / `activity set -expires US`: US is microseconds
  since the epoch, in the future, or 0 for none; a past or malformed value is
  an error, and so (since 1.2.1) is one past 9999-12-31T23:59:59Z, which a
  four-digit XEP-0082 year cannot write (`pepexpiry.tcl:pep_expiry_check`).
- When the server has accepted the publish, the expiry is remembered in the
  account's setting `<module>_expiry_pending` (`mood_expiry_pending`,
  `activity_expiry_pending`); a publish without expiry, or a clear, empties it
  (`tacky_pep_expiry published`).
- At the expiry, when online, and otherwise at the next sign-in
  (`pubsub:<OwnInfo>`), the device fetches its own node (`max_items 1`) and
  publishes the empty payload (`<mood/>`, `<activity/>`) only when the item
  there still carries an `at` equal to the pending one
  (`pepexpiry.tcl:ClearOnServer`, `OnFetched`). Another `at`, or no item,
  means another device replaced or cleared it: the pending expiry is
  forgotten, nothing is published. `item-not-found` forgets it too; any
  other error tries again at the next sign-in. Since 1.2.1 a notification of
  our own node whose item expires otherwise, or not at all, while the pending
  expiry is still ahead forgets it at once (`pepexpiry.tcl:watch`).

### 5.2 Reader

- A status whose `at` is already past when it arrives is no status
  (`pepstatus.tcl:remember`, `Expired`); one kept in the store reads as none once
  past (`mood get`, `list`).
- A timer per publishing JID fires `<Changed>` with an empty status at the
  expiry (`pepexpiry.tcl:watch`, `Fire`; `pepstatus.tcl:OnExpired`), only if the
  kept status still carries that expiry. Timers are set again from the store
  when the client is built (`pepstatus.tcl:WatchKept`), so a restart neither loses
  nor delays the change; a long wait is cut into 24-hour steps.
- The `<expires/>` element is never read as the mood's value or its specific
  mood: children of other namespaces are skipped (`pep_own_child`).

## 6. Business rules

- One expiry per status; a new publish replaces it (and its timer).
- The expiry is account-wide like the mood itself: our own other devices see
  it through the PEP event and run their own timer.
- Clearing on the server is the publishing device's job only; readers never
  publish.

## 7. Security considerations

- The element is in clear like the status it qualifies; the server and every
  subscriber see when the status ends.
- A publisher can set an expiry it then fails to honour on the server (it is
  offline); readers of this extension still stop showing the status.
- A server (or the publisher) can strip or alter `<expires/>`; the effect is
  limited to how long a status is shown.
- The compare-before-clear rule keeps one device's expiry from clearing a
  status another device published later, short of an exact `at` collision.

## 8. Interoperability

XEP-0107 and XEP-0108 allow children of other namespaces; other clients
ignore `<expires/>` and show the status as a normal one until the publisher
clears it (at the expiry, or at its next sign-in). Statuses from other
clients carry no expiry and behave as before.
