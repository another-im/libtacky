# Chat list tags (`https://ns.another.im/tags/0`)

> **Removed in 1.3.0.** This node is no longer written or read by libtacky:
> its data is the hosts', kept in the sync store or shared items
> ([sync-0.md](sync-0.md)). Its data is not carried over: each device
> deletes this node once, unread (sync-0.md section 7.2); the 1.2 line's
> `urn:tacky:` node is left to 1.2 devices. The rest of this file describes
> the format 1.3 betas wrote.

> **Deprecated since 1.3.0-rc1: use workspaces.** The tags are drawn by
> hosts as workspaces (§3a) and the API is module `workspaces` (the same
> verbs and the same list); module `tags` keeps working for older hosts.
> The wire node and payload below are the workspaces' too.

| | |
|---|---|
| **Namespace** | `https://ns.another.im/tags/0` (node and payload) |
| **Status** | Implemented (docs/features.md: 🔵 MOSTLY) |
| **Since** | libtacky v0.9.9-alpha6 (https://ns.another.im/ name since v1.3.0-beta4, the `urn:` one of README.md's rename table from v1.0.0-alpha7) |
| **Code** | `tacky/xmpp/modules/tags.tcl` (the list), `tacky/xmpp/modules/chatlist.tcl` (declares the sync), `tacky/xmpp/modules/pte_seal.tcl` (`tacky_pte_list`) |
| **Disco feature** | `https://ns.another.im/tags/0+notify` (XEP-0163 notification filter; `tacky/xmpp/modules/pte_seal.tcl:tacky_pte_list` constructor). No plain feature. |
| **Depends on** | XEP-0060, XEP-0163, XEP-0223, XEP-0477, [sealed-1.md](sealed-1.md) |

## 1. Purpose and requirements

The user's custom chat-list tags (folders): named sets of display filters a
client narrows its list of conversations by. The list belongs to the
installation, over every account at once, and follows the user to their
other devices through each account's node.

- The three built-in tags (`all`, `unread`, `groupchats`) are fixed, never
  stored and never synced.
- The active tag is the device's own (setting `tags_active`), never synced.
- Two devices' lists are merged per tag, never one taken whole (since
  1.3.0-rc3): a workspace made on one device is not lost to a change
  another made while away.
- The server must not read the list nor plant one.
- A filter criterion a newer client wrote and this version does not know
  survives a round trip.

## 2. Version history

- Under `https://ns.another.im/` since v1.3.0-beta4, the `urn:` prefix of README.md's rename table from
  v1.0.0-alpha7; `urn:libtacky:tags:0` from
  v0.9.9-alpha6 to v1.0.0-alpha6. The old name is not read.
- Payload unchanged since v0.9.9-alpha6. The envelope was a bare
  `<draft/>` of the drafts:1 seal until v1.0.0-alpha5, which made it a
  XEP-0477 item under `sealed:1`; the old envelope was read for a while and
  is no longer read (since v1.0.0-rc1, where `tacky_pte_list` took over).
- Since 1.2.0 two more criteria, `chats` (`<chat/>`) and `exclude`
  (`<exclude/>`), the included and excluded chats, and the custom
  tags' order can be changed (`tags order`). The element names are new
  children of `<tag/>`; an older version keeps them as unknown criteria and
  ignores them when matching, so on it a tag of chosen chats alone shows
  every chat.
- Since 1.2.0 two more selectors, `bot` (`<bot/>`) and `channel`
  (`<channel/>`), booleans over the chat row's `bot` (a contact whose
  identity is client/bot) and `channel` (a room whose disco#info carries
  the `https://ns.another.im/room/1` form with `kind` channel). An older version keeps
  them as unknown criteria and ignores them when matching, so on it a
  People tag shows the bots too and a Channels tag every room.
- Since 1.3.0 `<chat/>` and `<exclude/>` take an optional `acc`
  attribute, the bare JID of the account the chat was picked on
  (`chat_accounts`, `exclude_accounts` in the TagFilter). An older version
  ignores the attribute and keeps the JID, so on it the pick holds on every
  account (an excluded chat is left out on every account); the chat is
  never lost. Caveat: an older version that saves the tag again writes the
  `<chat/>` without `acc`, and the pick falls back to every account for
  all devices.
- Since 1.3.0-rc1 the workspace keys (§3a): new children of `<tag/>`
  (`symbol`, `color`, `notify`, `auto`, `skip_accounts`, `types`,
  `skip_types`, `domains`, `skip_domains`, `pins`), each one element with text,
  the lists' values between spaces, and `<gone/>` children of `<tags/>`.
  An older version keeps each new `<tag/>` child as an unknown criterion
  (one text value, written back as it came) and ignores it when
  matching, so on it a workspace with kinds, domains or accounts left
  out shows more chats; it drops `<gone/>` when it saves the list again,
  which a newer reader makes up for by keeping the dismissed keys of
  both sides (§5).
- Since 1.3.0-rc3 the lists are merged (§5): `<tag/>` takes a `ts`
  attribute, the stamp of the tag's last change, and `<removed id='I'
  ts='T'/>` children of `<tags/>` name the tags removed (180 days). An
  older version ignores both, drops them when it saves, and still takes a
  newer list whole; a tag it removes comes back from a device that merges
  (nothing is lost), and a tag it never saw is kept by the merge. A tag
  without `ts` counts as changed at its list's stamp.
- Since 1.3.0 a workspace's appearance (§3d): new children of `<tag/>`
  (`theme`, `accent`, `shape`, `wallpaper`); an older version keeps them
  as unknown criteria (written back as they came) and ignores them.
- Since 1.3.0-rc4 the category rules (§3b): a new child of `<tag/>`,
  `room_categories`, one element with text. An older version keeps it as
  an unknown criterion (written back as it came) and ignores it when
  matching, so on it a workspace of rules alone (no selector, no
  `<chat/>`) shows every chat, and one with other rules does not show the
  rules' channels unless those rules take them.
- Since 1.3.0-rc5 Default (§3c): a tag with `<auto>default</auto>`.
  An older version drops the `auto` value it does not know and shows
  Default as a workspace of its own, named `Chats`; when it saves the
  list again the tag goes without `auto`, and a newer device then takes
  it as any other workspace (only the id says it was Default).
- Since 1.3.0-rc7 workspaces are the user's alone, with one switch, and a
  workspace's description (§3e): `<switch/>` and a `ts` on `<gone/>`
  beside the tags, `<description/>` in a tag. No workspace is made by
  itself any more; the ones an older version made are taken away or made
  ordinary (`workspaces migrate`) and their keys written `<gone/>`, which
  an older version's `ensure` refuses. An older version keeps
  `<description/>` as an unknown criterion and writes it back; it drops
  `<switch/>` when it saves the list and reads a `<gone/>` by its text
  alone. A newer device keeps the switch through the merge. (The
  development builds' `<auto_workspaces/>` and `<back/>` were never
  released and are not read.)
- Since 1.3.0-rc7 empty workspaces go (§3f): no wire change; a removal
  as any other. An older version keeps a workspace it would have shown
  empty, and takes the removal through its newer-list-wins read.
- Since 1.1.0-beta1 a list is read only when signed by this device or one
  the user verified; before, any own device OMEMO would encrypt to. The
  wire is unchanged.
- Since 1.3.11 an own device counts as one the user verified when it is
  trusted here, here as for every `-signer verified` list
  ([sealed-1.md §5.2](sealed-1.md#52-reading)), and only a comparison
  trusts one (the verify window, a scanned code, a device link, or such a
  verification synced); one trusted before 1.3.11 without a comparison
  still counts, and one the blind-trust setting alone covers (undecided)
  does not. The wire is unchanged.

## 3. Wire format

The plaintext, built by `tacky/xmpp/modules/tags.tcl:Serialize` (the
criteria in key order; `accounts` and `groups` as one element per value,
named in the singular):

```xml
<tags xmlns='https://ns.another.im/tags/0'>
  <tag id='t5c1e09ab' name='Work'>
    <account>me@work.example</account>
    <group>Colleagues</group>
    <group>Clients</group>
    <jid>*@work.example</jid>
    <kind>chat</kind>
    <muted>0</muted>
    <unread>1</unread>
  </tag>
  <tag id='t3a9b0c11' name='Family'>
    <chat>mum@example.com</chat>
    <chat acc='me@home.example'>family@muc.example.com</chat>
    <exclude>uncle@example.com</exclude>
  </tag>
  <tag id='t0d44f7e2' name='Rooms'>
    <kind>muc</kind>
  </tag>
  <tag id='t7be0a512' name='Bots'>
    <bot>1</bot>
    <kind>chat</kind>
  </tag>
  <tag id='t19c3d0f4' name='Channels'>
    <channel>1</channel>
    <kind>muc</kind>
  </tag>
</tags>
```

- `<tag/>`: `id` (`t` and 8 lowercase hex digits, made by
  `tags.tcl:NewId`, kept through edits and across devices) and `name`; one
  child element per criterion, every criterion required to hold (AND), no
  children matching everything.
- Criteria (`tags.tcl:Normalize`): `account` (a bare JID, lowercased;
  repeated for several), `group` (a roster group, any of them; repeated),
  `jid` (a glob over the chat's bare JID, case-insensitive), `kind` (`chat`
  or `muc`), `muted` and `unread` (`0` or `1`), `bot` and `channel` (`0`
  or `1`, since 1.2.0; below), `chat` (a chat always
  shown: a bare JID, lowercased, a room without `?join`; repeated) and
  `exclude` (a chat never shown, likewise; repeated).
- `acc` on `<chat/>` and `<exclude/>` (since 1.3.0): the account the chat
  was picked on, a bare JID, lowercased. A chat picked on several accounts
  is one element per account, the same chat JID in each; a chat with no
  `acc` holds on every account, and a chat written once without `acc`
  holds on every account whatever its other elements say. Read into the
  TagFilter as `chat_accounts` / `exclude_accounts`, `{chat: [account]}`;
  a key of those must be a chat of `chats` / `exclude`.
- Matching (`tags.tcl:Matches`): `exclude`, `account`, `unread` and `muted`
  hold for every chat, a listed one too ("exclude muted" and "exclude read"
  leave out an included chat as well; an `<exclude acc/>` only on the
  accounts it names); a chat named by a `<chat/>` is then shown (a
  `<chat acc/>` only on the rows of the accounts it names); any other is shown when the selectors `group`,
  `jid`, `kind`, `bot` and `channel` all hold, and -- when the tag has no
  selector -- only when it names no `<chat/>`. A tag with no `<chat/>` and
  no `<exclude/>` is the plain AND of the criteria, as before 1.2.0.
- `unread` `1` holds for a chat with unread messages or one the user marked
  unread (`ChatEntry.marked_unread`, since 1.2.14), `0` for a chat with
  neither.
- `bot` and `channel` compare the chat row's flag of the same name
  (`ChatEntry.bot`, `ChatEntry.channel`; a row without it is neither) with
  the criterion, after `kind` and before `jid`. `bot` is true for a 1:1
  chat whose contact has a disco identity of category `client` type `bot`
  (from the caps of a device online, or a disco#info answer of theirs; any
  server's bot, a gateway's among them); `channel` is true for a room
  whose disco#info carries an XEP-0128 form with FORM_TYPE
  `https://ns.another.im/room/1` and `kind` = `channel` (a gateway's broadcast
  channel; the form is tackygram's, documented in its docs/rooms.md). Both
  are learnt as answers come and kept in the account's store, so they
  hold across restarts; a contact or room not yet heard from is neither.
  With `kind`, they make the four kinds of chat a client's tag editor
  offers:

  | Kind of chat | Criteria |
  |---|---|
  | People | `<kind>chat</kind><bot>0</bot>` |
  | Bots | `<kind>chat</kind><bot>1</bot>` |
  | Groups | `<kind>muc</kind><channel>0</channel>` |
  | Channels | `<kind>muc</kind><channel>1</channel>` |

  A tag of `<kind>chat</kind>` alone (an older "Private") still shows bots
  and people alike, and `<kind>muc</kind>` alone (the built-in
  `groupchats`) every room.
- An unknown child element is a criterion a newer client wrote: kept with
  its text, written back as it came, ignored when matching.
- Tags appear in the order the user put them (`tags order`), new ones
  last; the item carries them in that order.

### 3a. Workspaces (since 1.3.0-rc1)

A host may draw each custom tag as a workspace. The tag carries its look
and its rules:

```xml
<tags xmlns='https://ns.another.im/tags/0'>
  <gone>account old@example.com</gone>
  <gone>room me@example.com left@mux.example.com</gone>
  <tag id='t3f1c0a9b' name='me'>
    <account>me@example.com</account>
    <auto>account me@example.com</auto>
  </tag>
  <tag id='t6d02e7c4' name='Work'>
    <color>orange</color>
    <domains>corp.example *.corp.example</domains>
    <exclude>noisy@corp.example</exclude>
    <notify>mentions</notify>
    <skip_accounts>me@example.com</skip_accounts>
    <skip_types>bots</skip_types>
    <symbol>⚙</symbol>
    <types>people groups</types>
  </tag>
</tags>
```

- `symbol` one glyph (at most 4 characters, no space); `color` one of
  `blue green teal purple pink red orange grey`; `notify` one of `all
  mentions none` (applied by the host). A workspace whose rules take
  only the lobby or channels of one MUX room on one account, with no
  `room_categories`, holds every channel of that room
  (`tags.tcl:SingleMux`): its `notify` reaches each of them, in the host
  and in the push mute lists.
- `auto`: `account <acc>` or `room <acc> <room>`, bare lowercased JIDs:
  the workspace one per account or per MUX room joined that versions
  1.3.0-rc1..rc6 made by themselves (`tags ensure`), its id `t` and the
  first 8 hex digits of SHA-1(key) so two devices made the same tag.
  Since 1.3.0-rc7 none is made and `ensure` is gone; such a record is
  read until `workspaces migrate` takes it (§3e). `tags set` keeps it and
  ignores one sent.
- `skip_accounts`, `types`, `skip_types`, `domains`, `skip_domains`:
  one element each, the values between spaces. Kinds (`tags.tcl:ChatType`):
  `secret` (row kind `secret` or `mtproto`), `rooms` (a row with
  `mux_room`), `channels` / `groups` (kind `muc`, by
  `channel`), `bots` / `people` (anyone else, by `bot`). A domain is the
  chat JID's after `@`; `*.example.org` takes example.org and its
  subdomains.
- Matching order: `skip_accounts`, then as before `exclude`, `accounts`,
  `unread`, `muted`, then a chat in `chats` is shown; then `skip_types`
  and `skip_domains` leave out, `types` (any of them) and `domains` must
  hold, then the older selectors. `types` and `domains` are selectors: a
  tag of chosen chats with them is not those chats alone.
- `<gone>K</gone>` beside the tags: an auto key removed (`tags remove`;
  before 1.3.0-rc7 unless `-gone 0`, or `tags dismiss`); an older
  version's `ensure` never makes it again, and its merge drops a tag that
  carries it.
- `<tag ts='T'>`: the stamp (microseconds) of the tag's last change here,
  set by `tags.tcl:StampChanges` for every tag that differs from the list
  as last stamped. `<removed id='I' ts='T'/>` beside the tags: tag `I`
  removed at `T`, kept 180 days (`tags.tcl:PruneRemoved`).
- `<pins>`: the workspace's own pinned chats, first pinned first, one
  element, each pin `ACC/CHAT` between spaces: the account's bare JID,
  then after the first `/` the chat JID as the chat list keys it (bare,
  `room@service?join`, `room@service/nick`), its `%`, spaces and other
  blanks percent-encoded (`%25`, `%20`, `%09`, `%0A`, `%0D`). A word with
  no account before a `/` is left out. Example:
  `<pins>me@example.com/bob@example.org me@example.com/team@muc.example.org?join</pins>`.
  Changed by `workspaces pin`, `unpin` and `move` alone; `set` keeps it
  and ignores one sent. Absent: the workspace never had pins of its own
  and shows the pins of the account lists ([chatpins-0.md](chatpins-0.md),
  ChatEntry `pinned`) of the chats it shows; its first change takes those
  as its own, by place, an equal place in the order of the accounts
  (`tags.tcl:InheritedPins`). So every pin made before becomes a pin of
  every workspace that shows its chat, in the same order. Empty
  (`<pins/>`): every pin taken off. The account lists are not written by
  the workspace verbs: a pin made in one workspace is in no other, and an
  older device keeps showing and editing the account lists it had. An
  older version keeps `<pins>` as an unknown criterion's text and writes
  it back, except an empty one, which it drops (that workspace then shows
  the account lists' pins again). No limit on how many pins.

### 3b. Category rules (since 1.3.0-rc4)

A workspace may take the channels of a MUX room by the heading the
room's channel list puts them under (the space node item's `category`,
mux-0): a support desk's ticket channels while they are under "New" or
"In progress", gone when moved to "Archive".

```xml
<tag id='t2b8e11d0' name='Desk'>
  <room_categories>me@example.com/desk@mux.example.com/New me@example.com/desk@mux.example.com/In%20progress</room_categories>
</tag>
```

- One element; each word `ACC/ROOM/HEADING`: the account's bare JID, the
  room's (the lobby's) bare JID, and the heading as the room spells it,
  its `%`, spaces and other blanks percent-encoded as in `<pins>`. One
  word per heading; the words of one account and room are one rule
  (TagFilter `room_categories`, a list of `{acc, room, categories}`). A
  word without the three parts is left out.
- Matching (`tags.tcl:RuleHits`): a chat row with `mux_room` naming a
  rule's room, on the rule's account, whose `mux_category` is one of the
  rule's headings, is shown as a chat of `<chat/>` is: after
  `skip_accounts`, `exclude`, `accounts`, `unread` and `muted`, whatever
  the selectors say. A tag with rules counts as one that names chats: with
  no selector it shows the chats it names and the rules' channels alone.
- `mux_category` is learnt by the client from the room's channel list
  (`mux channels`), the space node's notifications (a channel moved to
  another heading) and the channel's disco#info (the `#channel` form's
  `category`), and kept in the account's store. A channel never learnt
  has none and no rule takes it. A host joins the rules' channels it has
  no row of yet from the room's list, as it joins a channel shown in the
  chat list ([chatlist-channels-0.md](chatlist-channels-0.md)).

On the node the item is a XEP-0477 item under `https://ns.another.im/sealed/1`, item id
`current`, published with the private options; see
[chatpins-0.md](chatpins-0.md) section 3 for the full publish, which differs
only in the node name.

### 3c. Default (since 1.3.0-rc5)

A host of workspaces always has one at least. The first `workspaces`
verb on an installation (setting `workspaces_default`, `1` since) makes
Default, a tag of every chat of every account:

```xml
<tag id='t7505d64a' name='Chats' ts='1'><auto>default</auto></tag>
```

- Its id is `t` and the first 8 hex digits of SHA-1(`default`), the same
  on every device, so devices that make it make one tag.
- It goes first among the tags the user had, and takes the front where
  the built-in `all` was (the 0.9 betas' Everything); a tag chosen before
  stays in front.
- Its own stamp is `1`, older than any change: a rename or a removal made
  on any device wins over a Default another device makes. A list never
  written (a new installation) is not written for it: the first read of
  the node merges it in.
- From then on `remove` refuses the last tag (`the last workspace cannot
  be removed: I`); a list left empty otherwise -- a sweep (§3f), a
  `migrate`, a list from another device -- gets Default
  back, stamped as a change (newer than the removals that emptied it).
- A removed Default is not written as `<gone/>`: its `<removed/>` keeps it
  away. `migrate` passes it over; `set` keeps the key.
- The name is `Chats`; a host may draw that name in the user's language
  until the user renames it. The 1.3.0-rc5 development builds named it
  `Default`: a tag with `<auto>default</auto>` read under that name and
  stamped `1` (never changed) is taken as `Chats`, and goes up so with
  the list's next change.

### 3e. Workspaces are the user's, one switch, and a description (since 1.3.0-rc7)

```xml
<tags xmlns='https://ns.another.im/tags/0'>
  <switch on='1' ts='1795750000000000'/>
  <gone ts='1795751000000000'>room me@example.com left@mux.example.com</gone>
  <tag id='t6d02e7c4' name='Work' ts='1795752000000000'>
    <description>The team and the customers</description>
  </tag>
</tags>
```

The user, 2026-11-27: a workspace exists only because the user made it
(a host's "+", its editor, a chat's "Move to workspace › New
workspace"), and one switch, Workspaces, says whether they are used at
all.

- No workspace is made by itself: `tags ensure`, `dismiss` and the
  development builds' `auto` switch are gone.
- `<switch on='B' ts='T'/>`: the Workspaces switch, set by `workspaces
  enabled -on B` at `T`; the newest `ts` wins in the merge (§5). Off, a
  host shows one list with every chat and no workspace UI; the
  workspaces stay in the list, and no workspace's `notify` goes into the
  push mute lists (`tags.tcl:notifyFilters`). Absent (never set), it reads on while the
  list has a workspace the user made with a `<color/>` or `<symbol/>`
  -- not Default, not one with an `auto` room or account key, not one
  `migrate` made ordinary (its id is that of a `<gone/>` key) -- and
  off otherwise (a new installation: off). A workspace editor gives
  every workspace a colour; a tag of a version before 1.3.0-rc1 (0.8's
  tags) can carry neither, so an upgrade from 0.8 starts off (the user,
  2026-11-28). The user's removal of the last such workspace while it reads on
  writes it on, so the rail does not go with it.
- The workspaces an older version made by itself (`auto` room or
  account): `workspaces migrate -remove L -keep L`, the host's judgement
  (it knows the names they were made with): those the user never changed
  go, the others become ordinary workspaces -- `auto` dropped, the
  account written as `<account/>`, a room's own JID among its `<chat/>`s
  -- showing what they showed. One to remove that carries anything
  beyond its auto key, its one account and a room's chats is kept
  instead. Both keys are written `<gone ts='T'>K</gone>`: an older
  version's `ensure` refuses a gone key and its merge drops a tag that
  carries one, so it neither makes them again nor (for a kept one) holds
  a second copy; a newer device that meets an older device's stale copy
  of a kept one (the same id, still `auto`) keeps its own, stamped past
  the copy. A host calls it whenever the list has such workspaces it can
  judge (an older device may make more); the ones it cannot judge (an
  account not on that device) stay as they are.
- Any removal of such a workspace (`remove`, `-gone 0` too, the sweep of
  §3f) writes its key as `<gone ts='T'/>` the same way.
- `<description>`: one line the host draws under the workspace's name,
  blanks folded, at most 200 characters (`set` refuses more). Not a
  criterion: matching ignores it.

### 3f. Empty workspaces go (since 1.3.0-rc7)

No new element: a workspace that shows no chat is taken out of the list
as any removal is (`<removed id ts/>`; one an older version made by
itself also `<gone/>`, §3e), and the other devices take the removal
through the merge (§5). The user, 2026-11-27: "when you leave a MUX,
clean up the workspaces where it was the only thing; and cleaning up
empty workspaces in general is a good idea".

- When: soon (1.5 s, one sweep for a burst) after a chat stops being one
  of the list's on this device (`chatlist.tcl:NoteLive`: its row gone, the
  chat closed, a room left, destroyed or a ban took us out, a MUX room's
  every channel at once) or an account is removed here; and when a host
  asks (`workspaces sweep`, once at its start after the first chat list).
- A chat of the list (`chatlist.tcl:Live`): any row not closed; a room's
  row only while we are in it or on our way in, set to join, invited or
  subscribed (MUC/Sub). A room left whose
  bookmark or history stays is not one.
- Removed: every workspace showing no such chat (`tags.tcl:Matches`),
  except:
  - Default (§3c), never;
  - one that may show a chat of an account this device cannot read now,
    or names by hand a chat this device did not see go this session (a
    list from another device names chats of accounts this one may not
    have, and a row here that never was a chat of the list -- a room
    another device is in that this one never joined -- says nothing of
    the other devices);
  - one whose rules may take a chat yet: a selector (`types`, `domains`,
    `jid`, `kind`, `bot`, `channel`); `groups` while one of its named
    accounts has a contact in one of them (always, without named accounts
    or with one this device cannot read); `room_categories` while their
    room is one of the list's; no selector and no chat by hand ("every
    chat") while one account it names is here, or always when it names
    none;
  - one changed in the last 24 hours that never had a chat as far as this
    device knows (the user may be about to fill it).
- The one in front on this device gives way to Default. The device that
  removed them tells its host `workspaces <Swept>` with their ids and
  names (a host says so once); another device sees `<Changed>` only.

### 3d. Appearance (since 1.3.0)

A workspace may carry its own look, which a host applies while it is in
front. Each key is one element, its text the value; each absent is the
host's own.

```xml
<tag id='t6d02e7c4' name='Work'>
  <accent>#c9a0dc</accent>
  <shape>rounded</shape>
  <theme>dark</theme>
  <wallpaper>image aesgcm://storage.example.com/f/9c1e/w.jpg#0a0a...abab</wallpaper>
</tag>
```

- `theme`: `auto` (the system's light or dark), `light` or `dark`.
- `accent`: `#rrggbb`, lower-case: the host's accent while the workspace
  is in front, its outgoing bubbles' with it.
- `shape`: `round`, `rounded` or `square`, every avatar the workspace
  shows. Absent, the host's default (another.im: people round, rooms a
  rounded square).
- `wallpaper`: `pattern`, `plain`, `none`, or `image`, a space and the
  picture's `aesgcm://` URL (XEP-0454) on the account's XEP-0363 upload
  service, which the host uploads encrypted
  (`file upload -encrypt 1`) and every device fetches by that
  URL; the key rides in the URL, and the list is sealed to the account's
  own devices.
- None of them is a criterion: matching ignores them.
- A host draws a chat from the first of: the chat's own style
  ([chatstyle-0.md](chatstyle-0.md)), the workspace's appearance, its own.
  An account's colour (chatstyle-0 `color`) is no part of that chain.
- An older version keeps each as an unknown criterion's text and writes it
  back as it came.

## 4. Node and configuration

- Node `https://ns.another.im/tags/0` on each signed-in account's own PEP service, one
  item, id `current`.
- Publish-options (`pte_seal.tcl:privateOptions` with 1):
  `pubsub#persist_items` true, `pubsub#max_items` 1,
  `pubsub#send_last_published_item` never, `pubsub#access_model`
  whitelist; through `pubsub.tcl:publishPrivate` only (never without PEP
  and publish-options, never a bare publish).
- PEP notifications with `+notify`; events from the account's own bare JID
  only.

## 5. Processing

Declared by `tacky/xmpp/modules/chatlist.tcl` (constructor), on every
account whose client has a backend holding the tags, as `pte_seal sync
tags` with: `-signer verified`, `-stamp {tags ts}`, `-snapshot {tags
snapshot}`, `-apply {tags applyRemote}`, `-merge 1` and `-older 1` (an
item older than the list here is opened and merged too); no `-ahead` (the
default: publish when the stamp here is newer than the node's).

Writer:

- The list is the installation setting `tags_custom` (the plaintext above)
  with `tags_ts`, its stamp in microseconds (`tags.tcl:Save`).
- `tags set` and `tags remove` stamp past the clock and the old stamp
  (`tags.tcl:Changed`) and have every account's node publish
  (`tags.tcl:Publish`).
- A list never written (stamp 0) is not published.
- After the read on `<Ready>` the list goes up when its stamp is newer than
  anything the node showed.

Reader (`pte_seal.tcl:tacky_pte_list Apply`, then `tags.tcl:applyRemote`
and `tags.tcl:Parse`):

1. Sealed, by this account, stamped, signed by this device or another of ours the user verified (`-signer verified`;
   one blind trust alone takes is ignored, `UNVERIFIED`, and read again once
   verified),
   opened (see [sealed-1.md](sealed-1.md)); otherwise refused with a fixed
   reason.
2. A stamp equal to `tags_ts` is ignored (ours).
3. The plaintext must be `<tags xmlns='https://ns.another.im/tags/0'/>`. A `<tag/>`
   with no `id`, no `name`, a built-in's id or an id seen before is left
   out, as is a `<removed/>` naming a built-in. Criteria are normalised
   leniently: a known key with a value that is none of its own is dropped;
   an unknown key is kept as its text.
4. The list is merged with ours (`tags.tcl:Merge`): each tag either side
   has is kept at the version with the newer `ts` (equal: the newer
   list's) unless a `<removed/>` of either side stamped no older names it;
   the order is the newer list's, a tag only the older one has placed
   after the tag it follows there; the `<gone/>` keys of both are kept (an
   older version drops them when it saves), and an auto workspace whose key
   either side holds as gone is left out (made again on one device before
   it heard the other deleted it). What the merge changes here is
   announced (`tags <Changed>`) and passed on to every other account's
   node (`tags.tcl:Publish $from`). A newer list the merge adds nothing to
   gives its stamp; a merge the node's list lacks is stamped past both and
   goes up on that node too (`-merge`), so all devices and accounts
   converge on the union.

## 6. Business rules

- `tags set` refuses an unknown criterion from a host (strict), and a
  `chat_accounts` / `exclude_accounts` that is no dict or names a chat its
  list does not; the
  criteria another device's newer client wrote into the tag being edited
  stay as they came (`tags.tcl:set`).
- Removing the active tag sets this device's active tag back to `all`. A
  remote list that drops the active tag makes `tags active` answer `all`.
  On an installation of workspaces (§3c) it is the first tag left instead.
- On an installation of workspaces at least one tag remains (§3c).
- A workspace that shows no chat is removed by the sweep (§3f).
- The matching rule is `tags.tcl:Matches`; a client applying tags to its
  own rows mirrors it key for key, and a key added here is added there in
  the same release.

## 7. Security considerations

- The server sees the node, item id, stamp, size and recipient device ids,
  not the tags' names or filters (which may carry contact JIDs and group
  names).
- It cannot plant, alter or move a list between nodes (signature and
  associated data, [sealed-1.md](sealed-1.md)), nor have a device it added
  to our OMEMO device list sign one: the signer must be this device or one
  the user verified (since 1.1.0-beta1; 1.0.x took any own device OMEMO
  would encrypt to).
- It can withhold the item or replay an older one of ours; a replayed
  list undoes no change made since (each tag's newer version and every
  removal of the last 180 days win), and can at most bring back a tag
  removed longer ago. With several accounts, any one
  account's server can hold back only its own copy: the newest list from
  any account wins.

## 8. Interoperability

No other client reads this node; the node is whitelist. Without an OMEMO
identity on an account, the list is neither published there nor read from
there; with no account able to seal, the list stays on the installation.
