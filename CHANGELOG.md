# Changes

## Unreleased (1.3.0)

Host-visible
- Per-chat style, synced and sealed (urn:tacky:chatstyle:0,
  docs/protocol/chatstyle-0.md): `chats set_style`, `clear_style`,
  `style`, `styles`, ChatEntry.style and the event `chats <ChatStyles>`.
  A chat's wallpaper (pattern, plain, image, none), accent, dim and blur,
  and the account's default under no jid, on every device of the
  account; a picture goes up encrypted to the personal storage, its key
  only in the sealed item, and each device fetches and checks it once.
  Without a personal storage the call fails "no personal storage" and
  the rest of the style still syncs.
- Delta Chat through the domain's mail gateway (urn:tacky:mail:0,
  docs/protocol/mail-0.md): module `chatmail` (`status`, `contact`,
  `invite`, `join`, `prefs`, `create_group`, `add_member`,
  `remove_member`, `rename_group`, `set_group_avatar`; events `<SecureJoin>`, `<Verified>`, `<NoKey>`) and
  the account's OpenPGP key, module `ox` (XEP-0373: `status`, `ensure`,
  `backup`, `restore`; `<State>`). Delta Chat chats are ordinary chats;
  their rows carry `encryption` `openpgp`, and `untrusted_sender` true
  while the signing key is not one SecureJoin verified; a mail this
  device cannot open (no key yet, not fetched, not decrypted) is the
  notice `unreadable:urn:xmpp:openpgp:0`, no lock. Installation
  setting `mail_enabled` (unset is on). A build with `WITH_OPENPGP=0`
  advertises neither `urn:tacky:mail:0` nor the XEP-0373 key list's
  `+notify`, and `ox ensure`/`backup`/`restore`, `chatmail invite`,
  `join` and the group verbs answer `{TACKY NOT_BUILT openpgp}`.
- XEP-0374 (module `ox`): `<signcrypt/>` messages composed and opened
  with the account's key; a received 1:1 one is an `openpgp` row; disco
  `urn:xmpp:openpgp:0` where OpenPGP is built.
- Packages with no XMPP session for the Delta Chat gateway: `tacky::xmpp::chatmail`
  gains `decrypt` (a mail opened and read with the rules of who signed it);
  the new `tacky::xmpp::chatmail::ox` holds XEP-0374 `signcrypt`/`opencrypt`
  and XEP-0027's `legacy_encrypt`/`legacy_decrypt` on keys and bytes. The
  modules call them; both are in the handbook's Tcl reference. The
  translation for the user's other OpenPGP clients is the gateway's alone
  (mail-0.md "Companion"); a device has no such mode.
- `tacky::crypto::openpgp encrypt -format auto|v1|v2` (C ABI: flags in
  `compress`, `TACKY_CRYPTO_OPENPGP_V1`/`_V2`): `v1` writes v3 PKESKs
  naming the key ids and SEIPDv1 AES-256, what GnuPG reads; XEP-0374 and
  XEP-0027 (`chatmail::ox`) use it, chatmail keeps `auto`. Held to GnuPG
  2.4 by tacky-crypto/tests/openpgp_gnupg.rs where gpg is installed.
- `-timestamp` removed from every method; use `-id` (`-message_id` for
  `groupcall join` and `message select_action`). A call that still passes
  it is an error ("-timestamp was removed in 1.3.0"), and `message retry`
  no longer reads a number no row has as its id as a stamp. The 32
  methods: calls hide, chats pin_message/unpin_message/view, chatsync
  pin_message/unpin_message, file request_direct, groupcall join/decline,
  muc accept_invite/decline_invite and message clear_reactions, edit,
  forward, mark_displayed, mark_own_read, mark_p2p_received,
  mark_p2p_state, moderate, raw_xml, react, readers, resend, retract,
  retry, retry_upload, revisions, select_action, send_direct, set_caption,
  thread_id, uploaded. Events still carry `-timestamp` beside `-id`, and
  `schedule`'s and `geoloc publish`'s own stamps stay.
- Matrix is on by default: `matrix_e2e_enabled` unset is `1` (it was
  `0` in 1.2). An account whose server has no Matrix gateway registers
  no device, uploads no keys and advertises neither
  `urn:tacky:matrix-e2e:0` nor `urn:tacky:matrix-rtc:0` until one is
  found among its server's items (a roster transport only when the
  server lists none); `0` still turns
  it all off. The cross-signing seeds still reach only the own devices
  the user verified.
- XEP-0495 Happy Eyeballs is on by default: the installation setting
  `happy_eyeballs` unset (or anything but `0`) now races each SRV
  priority's targets; `0` turns it off (before, only `1` turned it on).
  A proxied account still never races: it dials the proxy once.
- Matrix key backup (`m.megolm_backup.v1.curve25519-aes-sha2`): the
  account's Megolm sessions go up encrypted to the gateway's server-side
  key backup and a new device reads its history back from it. On by
  default while Matrix E2EE is on; the key is sealed to the account's
  verified devices and shown as a recovery key only on request.
  `matrix backup_status`, `backup_enable`, `backup_disable`,
  `backup_recovery_key`, `backup_restore ?-recovery_key?`, event
  `matrix <BackupChanged>`, type `MatrixBackupStatus`. A gateway without
  it answers feature-not-implemented and nothing changes. Tried against
  a fake gateway only.
- The Matrix gateway is the one the account's server lists; a roster
  transport is taken only when the server lists none, and once registered
  the gateway is pinned to the account (another listed later is logged,
  never switched to).
- A Matrix row opened with a session restored from the key backup has
  `sender_fp` `backup` and `untrusted_sender` true: the backup's data is
  not authenticated, so it names no sending device. Such a session never
  replaces one that came over Olm or from a verified device.
- A typed Matrix recovery key (`matrix backup_restore -recovery_key`) is
  blanked in a `<MethodError>` trace and the logs, as a password is.
- Matrix key backup: a put refused `conflict`/`item-not-found` again and
  again asks the version after the back-off (reset only by a put that
  goes up), and a device makes a backup unasked once a connection.
- Matrix key backup: a `backup_disable` (or another device's sealed off)
  wins over a create in flight: the version it made is deleted.
- A file's caption in an encrypted Matrix chat is Matrix's own (MSC2530,
  spec v1.10): the file event's `body` beside its `filename`, a reply on
  that event, an album's caption on its last file, where 1.2 sent a text
  after the file. A received `body` beside a `filename` that differs is
  the row's body, its caption.
- `message send_location` into an encrypted Matrix chat sends an
  `m.location` (geo_uri and MSC3488's location, the place's name) where
  it was refused `{MATRIX REFUSED location}`; an `m.location` received
  is a location row as an XMPP peer's `<geoloc/>` makes, also when its
  key comes late.
- `stickers send` into an encrypted Matrix chat sends an `m.sticker`
  (body the sticker's name, info its type and size, the picture an
  EncryptedFile uploaded as a file's) where it was refused; an
  `m.sticker` received is a XEP-0449 sticker row with no pack.
- `message forward` into an encrypted Matrix chat (from any chat but an
  OTR or MTProto one) sends what was said as it is, as Element forwards:
  an `m.text` of its words, a file as a media event of its own,
  encrypted and uploaded anew; the forward header stays on our row. A
  forward out of an encrypted Matrix chat into another chat is still
  refused `{MATRIX REFUSED forward}`.
- A Matrix reaction is taken back from any of the account's devices:
  a device keeps our reaction made elsewhere under its carbon's XMPP id
  until the gateway's `<sent/>` (now sent to every device of the
  account bound to the gateway) tells its event id, or asks
  `<event-id/>` before redacting; a peer's reaction or reply to our
  message sent from another device is matched by that event id.
- A Matrix chat whose room a device knows only from the Megolm session
  of our own carbon counts as encrypted (it counted as plain, and that
  device's next send went the plain way).
- MatrixRTC: `groupcall decline` of a Matrix ring sends MSC4310's
  decline to the room, and the callee's decline of a call we started in
  a Matrix DM ends it (`<Left>` and `<State>` reason `declined`, the call
  row `declined`); in a room the decliners are listed in the state's new
  `declined`.
- MatrixRTC and legacy Matrix calls crossing in one DM: the first one
  rings and the second is turned away (a legacy invite answered busy, a
  MatrixRTC ring declined), told as `groupcall <Warning>` with the new
  code `call-crossed`; our unanswered legacy call gives way to the
  peer's MatrixRTC call, which is joined. Before, the newer call won.
- MatrixRTC screen sharing: `groupcall set_screen_share -jid -enabled`
  shares the screen as LiveKit's second video track (TrackSource
  SCREEN_SHARE), `groupcall <ScreenShare>` tells ours and a participant's,
  and GroupcallState gains `screen` (ours) and each participant `screen`
  (their screen's stream). The page captures it on the new
  `calls <MediaAddScreen>` / `<MediaRemoveScreen>`; on webrtc only in a
  call joined without the camera (one video sender per pc); the host app
  is refused. `tacky::media removeTrack` is new (the page only).
- MatrixRTC reads an older client's call membership under
  `<mxid>_<device>`, writes generation A when the gateway refuses a
  sticky (generation B) membership, and names a gateway's limit in the
  warning, as matrix-rtc-0.md has the gateway's wire.
- MatrixRTC: our unanswered legacy call in a DM gives way to an RTC call
  only when the DM's peer rings it; a third member of the room rings as
  anyone does.
- `groupcall set_mute -jid -enabled` mutes our microphone in a group
  call, and GroupcallState gains `muted`: a Muji call's legs each send
  XEP-0167's `<mute/>` (a leg that comes up later starts muted), a
  MatrixRTC call tells the SFU (LiveKit's mute of our audio track), so
  Element Call shows us muted; a backend that owns the microphone stops
  sending it, a host or page that owns its track follows `muted`.
- MatrixRTC: the camera turned on in a call joined without it is
  announced to the SFU, and `video`/`camera` on in the state, only once
  the backend's new offer carries the video; a backend that cannot add
  it (the page's `calls media_failed` after `<MediaAddVideo>`, or an
  offer without it) leaves the camera off with a `groupcall <Warning>`.
  Before, the SFU held a dead video track and the state said on.
- MLS: a member's message found in the room's archive before that
  member's OMEMO identity was fetched (a commit of the same page added
  it) is held as a sealed placeholder and read once the identity is here,
  instead of being counted unread for good (interop #39 section 5, bug 4).
- MLS: a one-time key package 42 days old (half of OpenMLS's 84-day
  lifetime) is retracted and replaced at the next top-up, so an adder
  does not find only expired ones and fall back to the last-resort
  package (mls-0.md §3.2).
- MLS: welcomes for a room not joined yet are held per sender (four
  rooms each, 64 in all) instead of in one 16-room list, so one account
  naming many rooms no longer pushes a member's welcome out.
- MLS: `omemo wipe_own_device` and `wipe_own_devices` retract the MLS
  key packages of every device they take off all our OMEMO lists, so a
  member whose copy of our device list is older adds no dead device to
  a new group.
- MLS: a room's MLS message (application or commit) that comes from no
  room this client knows, such as a user JID's chat message, makes no
  room state and sends no `hello` back; it is an unreadable row.
- urn:tacky:history-transfer:0 (new module `historytransfer`, spec
  docs/protocol/history-transfer-0.md): a device of the account that
  read the OMEMO history hands it to another device of the account
  that could not, after both screens showed the same seven emoji (a
  code from a committed per-transfer key exchange, `sas` indices,
  `sas_emoji`, `sas_names`) and both users said yes; OMEMO trust is
  left as it was, secret chats and non-OMEMO rows never go, and a
  device that keeps asking is backed off. Methods `devices`, `request`,
  `confirm`, `cancel`, `part_uploaded`, `part_fetched`, `part_failed`;
  events `<Accepted>`, `<Requested>`, `<Progress>`, `<Upload>`,
  `<Download>`, `<Done>`, `<Failed>`; a handed-over row has
  `Message.transferred_from` (the sending device's id) and no
  `sender_fp`. Contributed (PR #40), with the review's changes.
  The read mark after a transfer stops below a message the receiving
  device got itself and has not read (never at a notice, a call log or a
  retraction, which are never unread); `mls` rows go and are kept as
  `omemo` ones are.
  From asxpi's later review fixes: each chat that gained rows is told
  message `<CatchupDone>` with the count, so a host reads an open chat
  again (a handed-over row never alerts); the sender's `<Done>` waits
  for the receiver's new `<done/>`, that it kept the rows (`<Progress>`
  phase `wait` until then); a device answers at most 5 requests with
  its transfer key in 10 minutes, whoever asks (`busy`), and a request
  not revealed yet gives way to the next (its device not backed off; a
  request refused for the gap or the count displaces nothing); a part is held to the size and
  rows its ticket names; a run of unreadable messages is read again off
  what it still counts and stands at the last of them.
- urn:tacky:history-relay:0 (new module `historyrelay`, spec
  docs/protocol/history-relay-0.md): a device asks the account's other
  devices that the user verified (OMEMO's own verification, both ways)
  for the messages it cannot read, by their ids, after a catch-up, when
  such a device comes online or is verified, after a history transfer,
  or on `historyrelay ask`; a verified device answers by itself, at most
  2000 messages an hour, sealed to a one-time key of the request and
  padded; an unverified device is told nothing. OMEMO and MLS rows
  only, never a secret chat's; a kept row has `Message.transferred_from` (the
  holder's device id) and no `sender_fp`. Event `<Relayed>` (`count`,
  `chats`, `device`); the setting `history_relay` `0` turns both sides
  off. Contributed (asxpi), with the design's changes. From asxpi's
  later commits: it also asks 10 s after each session's start (runs an
  earlier build left stale settled first), looks again every 15 s, 20
  times, while there is nobody to ask, asks again for what an answer
  left out for its size, and tells each chat message `<CatchupDone>`
  as a transfer does.
- historyrelay: a resource of the account that claims a verified device
  in `<info/>` and then does not answer as that device no longer keeps
  the device's own resource from being asked: its claim is forgotten, and
  a resource let be matches no device.
- A row another device of ours handed over (`Message.transferred_from`)
  that stands above the read mark is no longer counted unread (`chats`
  entries, `chatlist` unread and mentions), as it never alerted: the
  badge and the alerts agree. A store's `chat_message_unread` index is
  made again once, with the column.
- Matrix key backup: a session restored from the backup no longer
  cancels this device's key request to its own verified devices; when one
  of them answers (or the sender's device shares the key over Olm), the
  rows opened from the backup are re-marked with the sending device's key
  (`sender_fp` no longer `backup`).
- historyrelay: a holder's own message that has no stanza-id yet (sent
  before its catch-up filled one) is found by its origin-id and sender
  and handed over, where it was `<missing/>`, and the asker keeps it under
  the stanza-id it asked by.
- historyrelay: `<info/>` waits 30 s (was 5 s), long enough behind a large
  answer on a shaped stream; an `<info/>` or a request not answered in
  time lets that device be a minute (was 10) and asks it the same again.
- XEP-0369 MIX channels (module `mix`, reserved since 1.1.6): `mix join`
  and `leave` through the account's own server (XEP-0405 MIX-PAM),
  `list`, `create`, `destroy`, `info`, `participants`, `messages` (the
  channel's MAM archive), `set_nick`, `register_nick`, `retract`,
  `invite`, `config`, `set_config`, `access`, `set_access`; events
  `<Changed>`, `<ParticipantsChanged>`, `<PresenceChanged>` (XEP-0403)
  and `<Invited>` (XEP-0407). A channel's chat is `channel?join`, its
  rows as a room's (sender `channel/nick`, the participant id as
  `occupant_id`), `message send` to it writes to the channel; the chat
  list names it kind `mix`, source `mix`. OMEMO is refused in a channel.
- `roster get` leaves out the XEP-0369 channels the server keeps in the
  roster; the roster get carries `<annotate/>` once the account's server
  names urn:xmpp:mix:pam:2 (the roster fetched again whole once per
  store, when the server is first seen a PAM one; later sign-ins ask
  with their roster version).
- urn:xmpp:mix:core:1 and urn:xmpp:mix:pam:2 are advertised.
- MIX: a channel message is ours only from our own participant id; a
  `<submission-id/>` only picks which pending send it confirms, so
  another participant's forged one stays their row under their nick.
  Only the channel's own `<mix/>` stamp is read (core:0 beside a
  sender's core:1 on ejabberd 26.09, else the namespace the channel is
  seen to stamp alone, kept with the channel in the store, so a restart
  does not read a sender's own `<mix/>` first).
- XEP-0503 spaces: `spaces list` keeps what it read and follows the
  space nodes' notifications (`<Changed>` on each), answering later
  calls with nothing sent; `spaces browse -jid SERVICE` lists another
  service's spaces (XEP-0462 filter where offered); Space has `banner`
  and `subnodes`; `ChatEntry.space_verified` says whether the room's
  space lists it (§5.5).
- XEP-0503 §5.5: a room's claimed space is checked only against our own
  server's pubsub service or a space we keep; a claim naming another
  service is left `space_verified` false and nothing is sent to it.
- XEP-0463: a room followed through MUC/Sub without joining keeps its
  affiliations version moving with the changes the room relays, so its
  next join asks only for what changed since.
- With `omemo auto_trust` on, the account's disco#info (and caps ver)
  names `urn:xmpp:tm:1` and `urn:xmpp:atm:1` (XEP-0434, XEP-0450), and
  no longer does once it is turned off.
- With auto trust on, a XEP-0450 trust message kept by the archive (sent
  while the account was offline, by its other devices or a contact's) is
  read by the catch-up as a live one would be, each stanza once:
  `<TrustSynced>` and the trust changes follow it.
- `microblog create_feed` makes a community's feed with
  `pubsub#deliver_payloads false` (XEP-0472's base profile); its
  notifications name the item alone and are fetched before `<Post>`.
- The account's first new post on its microblog writes the node's
  XEP-0277 metadata item (id 0, a `<feed/>`) when the node lacks one;
  `microblog feed` reads it (MicroblogFeed `atom_id`, `author`,
  `author_jid`, `updated`, and its title where the node has none).
- `microblog publish -geoloc {lat lon}` puts the post's place in its
  entry (XEP-0277 §6); MicroblogPost gains `lat` and `lon`.
- `microblog publish -xhtml` publishes rich content (`<content
  type='xhtml'>`, any feed). MicroblogPost `xhtml` is now sanitised to
  XEP-0071's recommended elements and safe links, bounded, and comes
  from the content as well as the title (before: the title's markup as
  it came).
- `microblog publish` refuses a post without enclosures to a gallery
  feed (XEP-0472's gallery profile, read from the node's disco#info).
- `microblog posts` takes `-after` (an RSM page forwards); new
  `microblog posts_page` answers a MicroblogPage: the posts with the
  service's RSM `first`, `last` and `count`. Offline, `after` = the
  last id answered gives the next (older) kept posts and `before` =
  the first the newer ones.
- `microblog react` and `microblog attachments` take `-item`: any
  pubsub item of the node named, not only a post (XEP-0470). A peer's
  reaction is read up to 64 UTF-8 bytes, as `react` takes one (it was
  64 characters).
- The account's store keeps the posts of its own, its contacts' and
  followed feeds (at most 512 a feed, 64 KiB a post: a bigger one is
  told but not kept); `microblog posts` and
  `posts_page` answer from it while not connected, and `<Post>` is told
  once per post and version (a read also tells what is new to it); a
  purge or delete of the feed, or a read of its newest posts that shows
  a kept one gone (retracted while away), drops it, told `<Retracted>`.
- `stories publish` gives the stories node XEP-0501's `pubsub#type` and
  `pubsub#item_expire` (from `-expires`); a contact's story expires by
  their node's `pubsub#item_expire` (its disco#info meta-data), a day
  when it names none (`Story.expires`); a retraction that comes while
  that is asked takes the story out of what waits for it.
- An own story published on another device is kept as this device's
  own are and retracted from here when it expires (its published time
  and the node's `pubsub#item_expire`).
- `stories mark_viewed` is the account's: views go to its other devices
  through a sealed list of ours, `urn:tacky:stories-viewed:0`
  (docs/protocol/stories-viewed-0.md), joined by union, each until its
  story expires, at most 512 written and read (the latest to expire), so
  two devices over that agree after one round.
- `stories <Retracted>` also tells a kept story that expired, at its
  expiry or at the first `<Ready>` after it, and one pushed out of the
  store: at most 512 are kept, 64 of one person's (one contact's burst
  no longer takes everyone else's); one never kept is not told
  `<Published>`.
- XEP-0482: an invite to a direct Jingle session (`<invite><jingle
  sid/></invite>`) is a `call_invite` row carrying `sid` (no room) and,
  live in a 1:1 chat, rings as `calls <Incoming>`; `calls accept` and
  `calls reject` answer it with XEP-0482's `<accept/>` and `<reject/>`
  and the session-initiate with that sid is taken as after a proceed.
  `groupcall join` on such a row says to use `calls accept`.
- XEP-0482: an invite to a direct Jingle session whose `<jingle jid/>`
  names another account than the inviter's is no call invite (no row,
  no ring): the session's peer is always the account the stranger rule
  (`calls_from_strangers`, which governs these invites too) judged and
  `calls <Incoming>` names.
- XEP-0482: another device of ours accepting or rejecting an invite to a
  direct Jingle session stops its ring here at once (`calls <Ended>`
  outcome `other_device`, no missed call), and `calls accept` here can
  no longer send a second `<accept/>`.
- XEP-0298: a conference-info user whose entity is not an `xmpp:`,
  `sip:`, `sips:` or `tel:` URI (an `xmpp:` one must name a valid JID)
  is dropped from `calls conference_info` and `<ConferenceInfo>`, with
  a log line.
- XEP-0298: a conference-info document is read to its first 1024 users,
  kept or dropped (256 kept at most, as before), its dropped users told
  in one log line, and a user entity with a control character in it is
  dropped.
- XEP-0507: a video content's categories are written as RFC 4796's
  `a=content:` into the SDP handed to the media backend, and an SDP's
  `a=content:` (a Matrix peer's) is read as the video's categories, so
  it reaches `CallRow.category`.
- XEP-0483: `meetings services` also walks the server's disco#items
  (the first 50 items) for meeting providers and answers their types
  too; new `meetings providers` answers each provider (MeetingProvider:
  jid, types), and `meetings create` takes `-to`, defaulting to the
  provider of its type.
- XEP-0483: meeting invitations, sent and received (the newest 256),
  are kept in the account's store, so `<Answered>` and `<Retracted>`
  after a restart are still told and `accept` still carries the meeting.
- XEP-0483: `meetings accept`, `reject`, `leave` and `retract` naming a
  known invitation with `-jid` another chat than its own are refused
  (`MEETINGS NOT_FOUND`), nothing sent: the meeting's URL, its bearer
  secret, and an answer in the clear never go to another chat.
- XEP-0483: invitations are named as XEP-0482 0.1.0 section 3.1 has
  answers name them: in a room the room's stanza-id, elsewhere the
  origin-id, else the message id. `meetings <Invited>` in a room tells
  the stanza-id (it told the message id), our answers name it, and an
  answer to our invitation to a room naming its stanza-id is
  `<Answered>`; an answer naming the message id still finds it.
- XEP-0483: in a chat whose OMEMO is on, meeting invitations and answers
  go inside an OMEMO 2 envelope as group call invites do (the invite
  with XEP-0384's fallback body beside it) instead of being refused;
  `MEETINGS ENCRYPTED` now means only that no device of the chat can
  read an envelope (OMEMO 0.3 alone). An answer to an invitation that
  came in the clear goes in the clear.
- XEP-0518: held invoices outlive a restart (`payment invoices` lists
  them again, `pay` takes them, a pending retry is armed again); at
  most 64 are held, the oldest going first, a lapsed one dropped; a
  refused message's invoice goes once its row is no longer failed
  `payment-required`.
- XEP-0518: a refused IQ's caller waits while its invoice is held, and
  the paid retry's answer (result or error) is its; only a request the
  host asked for waits, and no longer than its own timeout, at which (or
  at `dismiss`, a lapse, the account's disable or close) it hears the
  refusal, the invoice staying for `pay`; the library's own requests
  (disco, archive paging) hear the refusal at once. With nobody waiting
  the paid retry's result is `<Receipt>` (reference "").
- XEP-0518 section 7: a XEP-0158 CAPTCHA form with the
  `urn:xmpp:payment:0` field is `<InvoiceRequired>` of kind `captcha`
  with the challenge's id (`-challenge`, `Invoice.challenge`); `pay`
  answers the form with the session in that field. The other fields
  stay the host's (`captcha answer`, which drops the invoice).
- XEP-0491: in a chat or room whose OMEMO is on, `webxdc send_update`
  and `send_realtime` seal the update or data in an OMEMO 2 envelope
  instead of refusing; `WEBXDC ENCRYPTED` is left for a chat none of
  whose devices reads OMEMO 2. An update sent while the keys are being
  fetched waits for them, realtime data does not.
- XEP-0509 (setting `iap` `1`, still off by default): the server's
  config version and offer are kept in the account's store, so the
  first dial after a restart pipelines too; dropped on a mismatch or a
  changed server. Nothing new for the host to store.
- JIDs are prepared with NFC and checked against PRECIS (RFC 8264) by
  tacky-core's Unicode tables: a decomposed JID is the precomposed one,
  and a part holding an unassigned, default-ignorable or control code
  point, a lone joiner or an unjoined Hangul jamo, or a localpart
  holding a compatibility form, is no JID. New core commands
  `tacky::core::text::normalize` and `tacky::core::text::precis`, and
  the C calls `tacky_text_*` (tacky_ffi.h).
- RFC 7622: a received JID is no longer held to PRECIS, so an occupant
  or contact whose name a stringprep server let through (a middle dot,
  a katakana middle dot, a tatweel, a Hangul filler) is shown again as
  in 1.2; the PRECIS check applies to what we write (`account add` and
  sign-in, invitation links, our nick at `muc join`).
- A `<delay/>` naming our server or account in the offline flush or a
  resumed stream's queue is believed only from a minute before the
  previous stream was last heard alive (on our clock, a believed stamp
  moved onto it by the server offset first; five
  minutes when its offset is unknown); an earlier one is a peer's
  backdating and the row takes the arrival time.
- A peer's XEP-0232 software information form is read from its caps:
  the presence's `client` gains `software`, `software_version`, `os` and
  `os_version`, and `caps software_version` answers from the form when
  the resource has one (new reply field `source`: softwareinfo or
  version), asking XEP-0092 only otherwise.
- BLAKE2b-256 and BLAKE2b-512 (XEP-0300) are computed, checked on
  received files and advertised; `tacky::crypto::digest`, `hmac`,
  `pbkdf2` and `digest_file` take `blake2b-256` and `blake2b-512`, and
  tacky_crypto.h has `TACKY_CRYPTO_BLAKE2B_256` (6) and `_512` (7).
  Outgoing files are still hashed with sha-256 alone.
- MLS for rooms, experimental (`urn:tacky:mls:0`, docs/protocol/mls-0.md):
  the `mls` module (`available`, `enable`, `disable`, `status`, `members`,
  `<Status>`), only in a build made with `WITH_MLS=1` (off by default;
  native and Android). `enable` is refused with `not_available`,
  `not_private`, `members_without_mls`, `members_untrusted` or
  `too_many_devices` (the JIDs on the lines after the reason); MlsStatus
  and `<Status>` carry `on`, `ready`, `members`, `people`, `epoch`,
  `strangers` and `full`; `members` answers MlsMember (`jid`, `device`,
  `fingerprint`, `trust`). Its rows are `Message.encryption` `mls`, with
  the sender's OMEMO fingerprint as `sender_fp` and `untrusted_sender` as
  OMEMO's; a sealed message this device is in no group for is
  `unreadable:urn:tacky:mls:0`. A notice of type `mls_stranger` (`jid`,
  `device`, `by`) tells a device a member added whose JID has no
  affiliation. `library version` lists `mls` in `known` always and in
  `protocols` when built; `tacky_protocols()` has `TACKY_PROTOCOL_MLS`
  (0x40; OpenPGP's is 0x20).
  A welcome is taken only for a room the client is in, for that room's
  group, made by the account that sent it, a member of the room, and only
  when the device asked for one (no group yet, its own group's first
  commit unapplied, or a `rejoin` it said, the welcome then coming from a
  leaf of its group for a later epoch); a device says `rejoin` only for a
  message from an occupant of its group that does not open (mls-0.md §3.4,
  §3.5).
  A commit that does not apply drops nothing: a device's own pending
  commit still counts when the room hands it back, and a device making the
  room's group keeps it, says `hello` (`<Status>` `ready` 0, what is sent
  held) and sends its first commit again when no welcome comes within 2
  minutes (mls-0.md §3.7).
  A groupchat message to an MLS room is sealed when it has any child not
  on the list that stays outside, not only a known content child: a
  bodiless live location, or an extension added later, no longer goes in
  the clear (mls-0.md §3.3).
  What an MLS message in a room is goes by the message itself, not the
  `type` its sender wrote: a commit sent as `application` is taken as a
  commit, an application message sent as `commit` is opened, and a commit
  of ours that no longer applies when the room hands it back no longer
  leaves what is sent to the room waiting until a restart (mls-0.md §3.3).
  `enable` on a device that is out of a room's existing group (it held
  one, turned MLS off, said `hello`, or saw the room's MLS messages) no
  longer makes a second group: it says `hello` and waits, and makes the
  group only when no welcome comes within 2 minutes (mls-0.md §3.8).
  A device whose leaf is in a room's group but whose welcome never
  opened (a key package another welcome used, a welcome lost) is added
  again: its `hello` makes the next speaker remove that leaf and add it
  anew in one commit, and a member's welcome that does not join makes it
  say `hello` at once (mls-0.md §3.5).
  A commit of ours that the room has not handed back, and the welcome it
  owes, are kept with the room's state: after a restart the room's echo
  still counts and the welcome goes; a commit the room never hands back
  is written again after 30 s, 1, 2, 4 and 8 minutes, then dropped and
  its change made again, so what is sent to the room no longer waits for
  good (mls-0.md §3.7).
  A device reads its key-package node back once a session: a live item
  the node lacks (a publish that failed, an item the server evicted, a
  node purged) is published again, and an item of the device it holds no
  more (a retract that failed) is retracted (mls-0.md §3.2).
  A member's message that comes before this device fetched the sender
  device's OMEMO identity is no longer opened and lost: the identity is
  fetched and the message read then (one from the archive is counted as
  unread, for the history relay); the identities of a group's leaves are
  fetched at a welcome and after each commit, and a leaf is not removed
  for a credential not checked yet (mls-0.md §3.3).
  A device a member adds whose credential does not check is counted in
  `strangers` and told as an `mls_stranger` notice with `jid` '' and
  `device` 0; the notice's `by` is the committer's JID only when its own
  credential checks, '' otherwise (mls-0.md §4).
  An MLS welcome from a room member who is no contact is no longer
  dropped by the stranger rule (`messages_from_strangers` off): a bare
  welcome (no body, hints, ids and a delay only) for a room the account
  knows passes, live and from the archive, and the mls module checks the
  sender as before (mls-0.md §3.4).
  mls-0.md §3 states the wire format OpenMLS already used: every message
  of a group, commits and proposals included, is a `PrivateMessage`
  (RFC 9420 §6.3) and a `PublicMessage` is refused; base64 is strict, no
  whitespace or line breaks.
- `newtimestamp` (Message, message `<Confirmed>`) is still sent in 1.3,
  deprecated, and goes in 1.4; the schema said 1.3. Name the row by `id`.
- `message send_file -animation 1` and an album file's `animation` 1 send
  a GIF, WebM or MP4 as an animation: its share's XEP-0446 `<file/>`
  carries `<animation xmlns='urn:tacky:animation:0'/>` (animation-0.md),
  in the clear or inside OMEMO, and our row is `kind` `animation`. Any
  other media type is refused in words; nothing is converted. A Telegram
  secret chat sends it as an animated document; Matrix and mail chats send
  the plain file.
- XEP-0439 Quick Responses are sent: `message send -responses {value …}
  -actions {{id I label L} …}` writes them beside the body with their
  lines ("[Yes] [No]") after the words and the XEP-0428 fallback naming
  them, inside the OMEMO 2 envelope in an encrypted chat; our row keeps
  `actions`/`responses`. `message edit` takes the same arguments (an empty
  list takes them away, one not given is kept). Refused in a room and in a
  secret chat; Matrix and mail chats get the lines as text. A peer's press
  of an action of ours is the new event `message <ActionSelected>`
  {chat id message_id from}.
- A tag's chosen and excluded chats can be per account: TagFilter's
  `chat_accounts` and `exclude_accounts` (chat bare JID to account bare
  JIDs), synced as urn:tacky:tags:0's `<chat acc='...'/>` and
  `<exclude acc='...'/>` (docs/protocol/tags-0.md); `tags set` refuses a
  key not in `chats` or `exclude`. A version before 1.3.0 ignores `acc`.
- Members-only rooms get a notice row when who belongs changes: content
  type `muc_membership`, kind `joined`, `left`, `removed`, `banned` or
  `renamed`, with `nick`, `jid` (where the room says it) and `new_nick`,
  and an English body ("Anna joined", "Anna is now Annie"). Never for a
  join's or a rejoin's presences, a plain coming or going, or ourselves.
- The browser build carries Matrix end-to-end encryption and MatrixRTC
  (tacky-olm and tacky-matrixrtc; 1.2 left them out): the LiveKit JWT
  POST goes through the host's transfer, and the page reaches the frame
  transform through `tacky_wasm_frame_transform`.

Internal
- `tacky::crypto::x25519` and `tacky::crypto::hkdf`;
  `absorbUnreadable` no longer counts in a run a message the chat holds
  readable under the same ids.
- The reference Tk client (examples/tacky-tk) marks a chat read by the
  newest row's id: it still passed `-timestamp` to `message
  mark_own_read`, refused since 1.3.0; its smoke test marks read too.
- `tacky::olm backup new|public|encrypt|decrypt|recovery_key|recovery_secret`
  over six new C functions of tacky-olm (vodozemac's `pk_encryption`),
  held against libolm's vectors.
- A connection race (XEP-0495's over an SRV group, RFC 8305's over one
  host's addresses) cuts its losing attempts once it has a winner or is
  given up: their sockets are closed then, not at their own 10 s bound
  (Unix; Windows' connect cannot be cut yet).

- tacky-mls (OpenMLS 0.9 with RustCrypto) and ext/mls (`tacky::mls`),
  `make mls` / `make test-mls`, built by `all` with `WITH_MLS=1`.
  `join H WELCOME GROUP` refuses a welcome for another group before
  anything changes, and `welcome_sender H WELCOME GROUP` says who signed a
  welcome and its epoch without taking it (nothing used up).

- XEP-0198 audited against 1.6.3: a resume dials the `location` the
  server's `<enabled/>` named first, once, and the configured endpoint at
  once when that dial does not get through (§5; not for a WebSocket URL);
  a graceful close (`account disable`, `conn close`) sends an `<a/>` of
  what the host made durable before the footer (§4); an SM-ID over 4000
  bytes is not kept, the stream running without resumption (§5); the
  condition of a refused `<enable/>` or `<resume/>` is in the log (§6).
- XEP-0494 audited against 0.1.0: `Client.self` (0, 1 or 2) says which
  row is this device and how sure (the bound resource among the
  urn:tacky:client-access:0 sessions, else the one connected row naming
  this session's software and device); `clients revoke` refuses this
  device in words unless the new `force`, asking the list first. Errors
  are words naming the condition. A list is bounded (500 rows, ids of
  1,024 characters at most and listed once, texts cut at 1,024, 16 auth
  names, 64 sessions and push services a row); a type or permission word
  the XEP does not name is "".

Build
- FreeBSD 15 (preliminary, PR #36): `gmake HOST=1 MEDIA_BACKEND=none
  floor` builds the crates and the Tcl extensions and the reference Tk
  client runs, no container and no media backend
  (docs/building-freebsd.md); keyring.c leaves strict POSIX off there so
  the profile lock's `flock` builds.

Rigs
- The ejabberd rig runs mod_mix (with 26.09's crash on `<create/>`
  fixed, tests/servers/ejabberd/mod_mix.erl) and mod_mix_pam;
  integration/test_mix.tcl.

## Unreleased (1.3.0, from develop since 1.2.25)

Host-visible
- A contact's row follows every change of their presence: a change
  coalesced under a presence flood whose row was built meanwhile for
  anyone else (a `chatlist get` read for a tray or an unread count, a
  pin's or a tag's check) no longer goes unsaid. Before, the build took
  the place of the `chatlist <Item>` the change owed, so after a fresh
  session's clear the host's row stayed offline while `presence get` and
  `presence resources` said online.
- `muc people` lists who belongs to a room and is not in it, in any room
  (before, only a members-only, non-anonymous room's members): the
  affiliation lists where the room lets us read them (an owner or admin,
  or a member of a non-anonymous room), the room's MUC/Sub subscribers
  where we are subscribed or moderate (by nick alone where the room shows
  no real JID; ejabberd's subscribers node keeps them current), members
  seen leaving with the nick, occupant id and hats they last had, and,
  where no list can be read or the new `senders` asks, the room's recent
  senders in the local archive. They are kept in the account's store
  (module state `muc_people`), so a reconnect or a restart lists them at
  once, and a room we are out of still has them. Nothing is a real JID
  the room did not give us. MucPerson gains `hats`, `subscribed` and
  `sender`; the absent have their `nick` and, where the room vouches for
  ids, `occupant_id`.
- Each person once: occupants with one real JID, or one occupant id the
  room vouches for (another device under another nick), are one entry,
  the other nicks in `also`; the key is `occ:<id>` for an occupant known
  by id alone.
- The list stays put: a plain leave (no status code) is listed as present
  for 5 s and is no change at all when they are back by then; after a
  stay that the stream or the room ended unasked (a fresh stream's leave
  and rejoin), those who were in the room stay listed until we are in
  again, a minute at most. Before, a phone's reconnect emptied it and a
  flapping occupant vanished and came back.
- A mention (`message send`) by the real JID of someone not in a room
  that vouches for occupant ids goes out with the occupant id the room
  last gave them (XEP-0513), where before it was the reference alone.
- A message pinned on another device of the account (`chats
  pin_message`, urn:tacky:pins:0) shows pinned here when this device did
  not hold that message yet: `chats <PinnedMessages>` is told again as
  soon as the message is stored (live, a catch-up's or a history page,
  any batch), and a pin still naming nothing here once a sync settles is
  asked of the chat's archive by its ids (XEP-0313 ids field, once a
  session, at most 64), so it lands. Before, the pin stayed at timestamp
  0 until the chat was read again, and for a message older than this
  device's history for good.
- A pin carries the message's other ids beside the one it is named by
  (`<also id/>` children of `<message/>` in urn:tacky:pins:0, optional):
  a message sent from the phone in a 1:1 chat has no stanza-id there,
  while the desktop pins it by the stanza-id its carbon brought, so the
  phone never found it. Pin, unpin and the lookup match any of the ids;
  older readers ignore `<also/>`.
- `omemo trust_list` rows of our own devices and `omemo own_devices`
  rows gain `resource` and `resource_seen`: the XMPP resource the device
  was last seen sending from (a sent carbon, our own message from
  another resource, an archived copy, under the device's OMEMO sid) and
  when, kept in the store, the newest sighting winning; this device's is
  the resource bound now. So a host can show which session is which
  device where every install publishes the same label. Display only: it
  moves no trust.
- XEP-0513 0.1.1 mentions (the r14 protocol audit, PA1 #4): read in a
  XEP-0394 `<markup/>` span (`<mention type target active/>`) beside the
  0.1.0 form, and sent so: a person known by occupant id as `#occupant`
  over the reference's span, a group as `#channel` or the role's over its
  span (0.1.0's `<mention mentions/>` when it marks none). 0.1.1 names
  nobody by JID, so a person known by bare JID alone (a 1:1, a room that
  vouches for no ids) goes out as the XEP-0372 reference alone. New read
  kinds `affiliation` (#owners, #admins, #members, #none) and `hat`
  (#hats, the hat's uri), which set `mentions_me` when we hold the
  affiliation or wear the hat, from a moderator, admin or owner as the
  other groups; `urn:xmpp:mentions:0#associations` and `#hats` are
  advertised. A 0.1.1 mention breaking its type's target rule is none.
- A file whose url the body repeats for clients without OOB
  (XEP-0428 `<fallback for='jabber:x:oob'/>`, Fluux's
  "caption\nurl") shows its caption alone, not the url in it (PA1 #3);
  our own url bodies beside an OOB now carry that fallback too (not an
  aesgcm:// one).
- Archive tombstones (PA1 #5): XEP-0424's `<retracted/>`, XEP-0425's
  moderated one and the legacy `moderate:0` form, met in a MAM page or
  the catch-up, retract the row with the same archive id, with the
  room's moderator and reason; one whose message is not stored is
  stored as a tombstone in its place. A room's only from the room's
  archive; a 1:1's from our own, for a row of the tombstone's author.
- An uploaded file under OMEMO 2 marks its aesgcm:// body as the
  XEP-0447 share's fallback inside the envelope (PA1 #7), as a direct
  file's and a sticker's were.
- Message.reply_fallback (PA1 #15): true on a reply whose marked quote
  tacky took out of the body (XEP-0428 for urn:xmpp:reply:0), and on our
  own replies, so a host strips no leading `>` lines of its own. Stored
  with the row (column `reply_fallback`, added in place) and in backups
  (`reply-fallback`, pie-0).
- BLAKE2b-256 and BLAKE2b-512 (XEP-0414, PA1 #17): file hashes in them
  are checked and the functions advertised; tacky::crypto's digest,
  digest_file, hmac and pbkdf2 take `blake2b-256` and `blake2b-512`
  (tacky-crypto over the `blake2` crate).
- Our availability reaches the rooms we are in (XEP-0045 7.7): the join
  and every later presence to a room carry our show, status, XEP-0319
  idle time, XEP-0115 and caps 2.0 `<c/>` and the XEP-0153 photo hash,
  and a change of any of them (`presence set`, `set_idle`, the mood, our
  photo, our features) goes to each room once, on a live stream (at the
  resume when the link was down). Before, occupants on every client saw
  us plain available in every room, with no status text, no caps and no
  photo hash. `muc status` still sets a room's own show and status, kept
  for that room in place of ours.
- A change of our own disco features (a setting, a module turned on)
  sends our presence again with the new caps ver, once per turn
  (XEP-0115 §6.1); before, only tune did.
- A fresh session (a reconnect that could not resume) forgets every
  contact's presence before its own goes out, with `presence <Changed>
  -action clear` as a disconnect has; before, a contact who went offline
  while we were away could stay online, and callable, until they next
  sent a presence (RFC 6121 §4.3.2).
- Our presence says our photo's hash only once this session's own vCard
  has answered (XEP-0153 §4.2); the bind's presence says "not ready" (an
  empty `vcard-temp:x:update`) again, and the hash follows a second
  later. Before, the last session's hash went out at the bind.
- A contact whose XEP-0115 `<c/>` names a hash other than sha-1 has its
  full JID asked its own disco#info (§5.4), kept for that resource for
  the session, so its `client`, `callable` and feature checks work;
  before, it resolved to nothing.
- A room vouches for XEP-0421 occupant ids only once its disco#info has
  answered and lists urn:xmpp:occupant-id:0 (§7 MUST); an id on our own
  self-presence no longer stands in before then, and a disco#info lost
  to an error or a timeout is asked again (5 s, then 30 s).
- Only this device's own sends move its read point (XEP-0490 §5.1): a
  message of ours from another device (a sent carbon, a room's echo of
  it, an archive page holding it) no longer marks the chat read here,
  so a bot, a web tab or a watch on the account writing once leaves the
  backlog above it unread on every other device until that device's own
  XEP-0490 item or displayed marker says otherwise.
- A send of ours that moves the read point past messages of the other
  side (a notification's Reply is `message send`) reads them as
  `mark_displayed` does: the XEP-0333 `displayed` for the newest
  received markable one (under the same rules: `send_chat_markers`, a
  1:1 peer who sees our presence, a room that takes our markers) and the
  XEP-0490 item for our other devices. A 1:1 read up to a message of
  ours (`mark_displayed` after `mark_own_read`) marks the newest received
  markable message above it, where before nothing was marked; a `chats
  view` that moves nothing still marks what a `mark_own_read` alone
  passed. Each is marked once a process.
- A bounce (`type='error'`) from our own JID, or with no `from` (our
  server's), fails the send of ours it names: a refused note to self, or
  a send whose bounce our server sent, no longer stays "sent". The chat
  is the self chat, else the one chat a pending or just-acked send of
  ours with that id is in.
- A message to a room's private chat (room/nick) or another full JID
  asks for an XEP-0184 receipt and XEP-0333 markers only where the
  partner's caps list them, or while its caps are unknown.
- Message ids and origin-ids (messages, files, albums, forwards,
  corrections, retractions, reactions, markers, chat states, shared
  pins) are random UUIDs (RFC 9562 v4), no longer the send's
  `clock microseconds`: they say nothing of when we sent and cannot be
  guessed (XEP-0359 §2.1, §3). The row's key (`timestamp`) is unchanged.
- A query of an archive by message id (`mam query -ids`, a poll's close
  verified by the archive) sends XEP-0313's `ids` field (it went as
  `{urn:xmpp:mam:2}ids`, which ejabberd refused with bad-request), and
  only to an archive whose disco#info lists `urn:xmpp:mam:2#extended`;
  elsewhere it fails `feature-not-implemented` without asking, and a
  close stays shown on trust.
- A room archive's results are taken from the room's bare JID alone
  (XEP-0313 §8.2): an occupant (room/nick) whose private message
  carries a `<result/>` naming an open query is dropped.
- A room archive's copy confirms a send of ours left pending only when
  it is ours (our nick, or our occupant id): another occupant's message
  carrying the same origin-id no longer confirms our row with their
  stanza-id and occupant id.

Fixes (the session against RFC 6120, RFC 5802 and XEP-0198/0077; the
protocol audit of 2026-11-20, PA2)
- SCRAM SASLpreps the password and the username (RFC 4013 as a query,
  RFC 5802 §2.2), and so do the XEP-0480 upgrade hashes: a password with
  a no-break space, a soft hyphen, a ligature, fullwidth or decomposed
  letters signs in to a server that stored the prepared form (Prosody,
  ejabberd), where every SCRAM sign-in failed with not-authorized and a
  -PLUS-only server left no PLAIN to fall back to. When the prepared form
  differs and is refused, the raw bytes are tried once on the same stream
  and kept for the session, so an account that signed in before keeps
  signing in. ASCII passwords go out as before. tacky-core gains
  `tacky_saslprep` (stringprep's tables, unicode-normalization's NFKC),
  Tcl `tacky::core::text::saslprep`.
- A password change, and a registration with a password, are refused
  over a stream that is not encrypted (`-allow-plain`) or whose
  certificate only the user's time-limited exception accepts (a pin is
  fine), the error saying why (XEP-0077 §3.3, §11): the R3 rule the
  sign-in already kept.
- A stream the server ends with `<conflict/>` (another session took its
  place, or a cap on sessions kicked the oldest) is redialled under the
  backoff with the same resource; the third within five minutes ends
  with an auth error saying so, not retried until the host connects
  again. Before, each was an instant redial with a new resource, which
  against ejabberd's max_user_sessions kicked another of the user's
  devices each time, for ever. A bind refused with `<conflict/>` still
  rerolls the resource.
- SASL's temporary-auth-failure, aborted and malformed-request are no
  verdict on the credential: under -autoreconnect a conn_error and a
  redial after the backoff, the fourth in a row final (RFC 6120
  §6.5.12). Before, an auth backend's hiccup left every reconnecting
  device "Sign-in refused" until the user acted. not-authorized,
  credentials-expired, account-disabled and the rest stay final.
- The reconnect backoff is jittered (each wait drawn from the upper half
  of its entry; the first retry still within a second), a
  `<system-shutdown/>` adds up to 20 s more, and the cap on instant
  failures doubles after the first three in a row instead of holding a
  foreground session at 5 s for ever (RFC 6120 §3.3).
- Every stream header carries xml:lang from the user's language (the
  `language` setting, else the locale), the STARTTLS preamble the core
  writes included (`tacky_stream_config_t` gains `lang`, the connect
  dict's key of the same name), so the server's error texts come in it
  (RFC 6120 §4.7.4).
- RFC 3921's `<session/>` is asked for after the bind when the server
  lists it without `<optional/>` (a legacy server refusing the roster
  until then).
- A graceful close with stream management on sends a last `<a/>` with
  the durable count before the footer (XEP-0198 §4), so the server
  neither resends what was handled nor bounces it to its sender.
- A resume goes first to the `<enabled location/>` the server named,
  under see-other-host's rules, and at once to the usual endpoint when
  that fails (XEP-0198 §3): a cluster's resume no longer lands on another
  node and fails.
- The roster get carries `ver` only where the server advertised roster
  versioning (RFC 6121 §2.6.1 MUST NOT). A Bind 2 session whose server
  has not said yet waits up to 1.5 s for its own features (Prosody sends
  them right behind the success) instead of sending `ver` blind.
- A certificate that verifies against the roots for one of its own
  DNS-IDs and names the domain as an SRV-ID (`_xmpp-client.` or
  `_xmpps-client.`) or an XmppAddr is the domain's on an XMPP stream
  (RFC 6120 §13.7.2.1, RFC 6125), where it failed hostname_mismatch.
- Through a SOCKS5 proxy the SRV lookup stays skipped (it would leave
  the proxy); a failed dial of `<domain>:5222` now says the server must
  be named in the account's host setting.
- A gateway's room (its service a gateway, XEP-0100) whose autojoin was
  refused as gone (item-not-found, gone) is no longer left as a deleted
  room (issue #51: Telegram groups read "deleted" after Telegram was
  unlinked and linked again, until the app restarted): it is joined
  again after 30 s, 2 min and 10 min, and every room of that gateway
  refused for good is joined again at once when the gateway's presence
  is available again or a registration with it completes. A room's own
  `<destroy/>` stays final, as do a MUC service's refusals (since 1.3.0).
Fixes (the session after the re-review of 2026-11-20, RV26)
- A stream the server ends with `<conflict/>` for another that bound
  our resource asks for another resource again, once per five-minute
  window, before the backoff redial: two devices on one `-client-name`
  replaced each other on servers that bind without Bind 2 until one
  gave up. The give-up after three still comes; its `conn <AuthError>`
  says `replaced` 1 (the field to match, not the message).
- The resume id goes with a stream `<conflict/>`: the redial binds at
  once instead of a `<resume/>` refused.
- The SASLprep raw retry is kept only when its dial gets to Ready: one
  refused as well no longer makes every later dial hash the raw bytes.
- The `<enabled location/>` is not followed by an account that names
  its host or a proxy, and a certificate refused there asks nothing;
  the usual endpoint follows.
- A refused RFC 3921 `<session/>` iq is logged and passed over, not a
  redial into the same refusal for ever.
- A password change with no connection says the account is not
  connected (it said the stream was not encrypted).
- A registration whose password the stream cannot carry is refused
  before the proof of work is solved, not after.
- A roster get held for a Bind 2 server's features and cut short by an
  interruption goes out on the resumed stream.
- tacky-core: a WebSocket's polite close waits for the framing
  `<close/>` only; an IBB `<close/>` read just before no longer ends it.
Tests
- test_presence_flood: presence-coalesce-row-read-meanwhile-still-emits
  and presence-coalesce-fresh-session-row-read-meanwhile (a `chatlist
  get` while changes are pending, and after a fresh session's clear).
- test_bookmarks: a gateway's room refused item-not-found joined again at
  each step of the backoff and then no more, a MUC service's room not; a
  gateway's refused rooms joined at once on its presence coming back and
  on a registration with it, another service's and a destroyed room not.
- RV26 lane A: test_session_stream (a replaced stream asks once per
  window, again after it, drops its resume id), test_conn, test_client_conflict,
  test_session_sasl, test_session_sm, test_session_bind, test_client,
  test_register, test_roster_push, conn.rs; rig test_connection: two devices
  on one resource both stay online. Each unit test fails on the old code.
- test_pins: a pin told again when its message comes later (a quiet
  batch store and live), nothing told for a message no pin names, the
  origin-id published beside the stanza-id and kept from a remote list,
  a pin by another device's stanza-id resolved, unpinned and not pinned
  twice through the origin-id, and an unresolved pin held through the
  catch-up, then asked of the archive once by its ids and resolved by
  what comes. Each fails on the old code.
- Rig test_pins_sync (new; accounts pinsync, pinpeer): a pin on device A
  shows on device B live and after B was offline, and a message B sent
  itself, pinned on A by its carbon's stanza-id, is found on B by the
  origin-id beside it (that case fails on the old code on ejabberd 26.09).
- test_session_sasl: the RFC 4013 examples, SCRAM against a peer
  holding the prepared password, the raw retry for one holding the raw
  one, the passing refusals retried and the fourth final, a sign-in
  starting their count over. test_session_stream: a replaced stream
  backed off and the third the end, xml:lang on every header and in the
  connect dict. test_session_liveness: the growing instant-failure cap,
  the jitter's bounds, the shutdown spread. test_session_sm: the last
  `<a/>` at close, the resume at the `<enabled location/>`.
  test_session_bind: RFC 3921's session iq, the stream conflict retried.
  test_roster_push: no `ver` unadvertised, the Bind 2 wait for the
  server's features. test_client, test_register: no password over an
  unprotected stream; the conn's -lang from the setting. tacky-core:
  saslprep, SRV-ID and XmppAddr, the proxied SRV hint.
- test_muc: subscribers listed (by nick in a semi-anonymous room), asked
  only where readable, kept by the subscribers node; affiliation lists
  asked by an owner, not by a plain member; the leave grace, a flap, a
  kick at once; a lost stay's occupants kept until the rejoin, our own
  leave keeping no one; archive senders as the fallback and on `senders`,
  occupant ids only where vouched; hats and id kept for the absent and
  stored; one person by occupant id; the real-JID test now merges the
  second nick. test_mucsub: the subscribers node reaches the muc module.
  test_message_mentions: someone gone named by their last occupant id.
- test_omemo_devices: an own device's resource from its message, newest
  wins over an older archived one, dated by the archive, kept across a
  restart, never this device's echo or a resource-less from, gone with
  the device. test_omemo_client: a sent carbon names its resource.
  test_omemo_wipe: own_devices carries it, this device the bound one.
- test_message_mentions: 0.1.1 sends (the 0.1.0 send pins moved), 0.1.1
  reads of #occupant, groups by role, affiliation and hat, the target
  rule, active and a styled span. test_message: the OOB fallback both
  ways, archive tombstones in a 1:1 and a room. test_omemo_client: the
  OMEMO 2 upload's fallback. test_message_reply: reply_fallback.
  test_file: BLAKE2b checked (an unknown function is md5 now), Kaidan's
  share hashed in it; tacky-crypto's hash tests with RFC 7693's vector.
- test_muc: the join carries our presence, a change reaches every room
  once (a joining one once in), nothing for no change or while down then
  at the resume, the photo hash and a new caps ver reach the rooms, a
  room's own `muc status` kept; occupant ids wait for the room's
  disco#info, asked again after an error, never trusted without the
  feature. test_presence: a fresh session forgets the contacts, the photo
  hash waits for each session's vCard. test_caps: a hash we do not do
  asks the full JID (once per ver, dropped with the resource; never a
  stranger or an occupant), a feature change sends our presence once.
  The rig's new test_muc_own_presence (the join's show and status, a
  later change and our caps ver seen by another occupant).
- test_message: carbons, room echoes and archive pages of ours leave the
  chat unread; a send marks the received message above it displayed
  once, publishes it to XEP-0490, and marks nothing with nothing
  received above; a read up to our own newest marks the peer's message;
  bounces from our own JID and with no `from`; private-chat receipts by
  the occupant's caps; another occupant's archived copy leaves our
  pending send. test_mam: an occupant's forged result, the `ids` field
  and `#extended` (own archive, a room's, one without). test_polls: the
  by-id fetch answers the room's disco first, and an archive without
  `#extended` is not asked. Rig: test_polls (a message by its id from
  the room's archive), test_mds (a reply on one device reads the chat for
  the others).

Fixes (the protocol audit PA2 of 2026-11-20)
- An avatar published with a second rendition (a JPEG beside the PNG)
  shows on ejabberd again. Its PEP nodes keep one item by default, so
  the JPEG's data item evicted the PNG the metadata names and every
  contact saw a letter tile. The data items now ask the node to keep as
  many items as there are renditions (`pubsub#max_items`, beside the
  access model; a node configured otherwise is reconfigured) and go out
  the PNG last, so a node that keeps one keeps the PNG; where the server
  still keeps one (ejabberd's force_node_config takes our configuration
  and keeps its own), the metadata names the PNG alone and the rest of
  the session publishes the PNG alone. A reader whose
  fetch of the named rendition finds nothing takes the next rendition
  the metadata lists, by its id, and a newest item that is another
  listed rendition is that rendition at once.
- HTTP upload discovery asks the account's domain itself first, then
  the items it lists: an upload service on the VirtualHost (Prosody's
  mod_http_file_share) is found. Before, every file send failed "no
  upload service advertised by server" there.
- A subscription request carries our nick (XEP-0172), our published
  nick or else our vCard NICKNAME, when the host gives none: add,
  subscribe, accepting a request (the ask back), an accepted invitation
  and a gateway's user. Other clients showed a bare address on the
  request. Broadcast presence still carries none.
- A Jingle call initiate with no XEP-0353 proceed of ours (a plain
  Jingle caller) is refused service-unavailable, as file transfers are,
  instead of unknown-session ("session does not exist" for a fresh sid).
  A group call's leg (`<muji/>`) and actions for an unknown sid stay
  unknown-session.
- An OMEMO 2 1:1 envelope without the `<from/>` affix (a SHOULD) opens;
  a present wrong one is still refused, and a room's envelope still
  needs it. Before, such a sender's every message read as undecryptable.
- A XEP-0215 STUN/TURN service listed without a port is used at its
  type's default (3478, or 5349 for stuns/turns) instead of dropped.
- An OMEMO 0.3 heartbeat carries the `<store/>` hint 0.3 asks for, so an
  offline device takes its ratchet step from its archive; OMEMO 2
  heartbeats stay unstored.

Tests (the protocol audit fixes)
- test_avatar_xep0084: publish order and max_items, a reconfigured data
  node, a node that keeps one (PNG alone in the metadata and after), the
  JPEG taken when the node kept only it, the next rendition by id after
  item-not-found, giving up when none is there. The rig's test_avatar
  (Prosody and ejabberd): a JPEG with its PNG reaches the contact, and
  every rendition the metadata lists is in the data node.
  test_file: the domain probed first. test_roster: our nick on
  subscribes by default, the vCard fallback; the rig's
  test_subscription_one_action: the request carries the published nick.
  test_calls,
  test_calls_tier, test_calls_media, test_calls_category,
  test_calls_group: the initiate refusal. test_sce and fixtures/sce: a 1:1 envelope without from, a
  group one refused (new vector no_from_groupchat). test_extdisco_timeout:
  default ports. test_omemo: the 0.3 heartbeat stored, the OMEMO 2 one not.

Fixes (the re-review RV26 of 2026-11-20: message flow, read point, tombstones)
- Our own send in an OTR or Telegram secret chat, or in an encrypted Matrix
  chat, moves the read point to it again, as in 1.2.25 (M9).
- A room archive's tombstone names no moderator or reason of its own: the
  room's archived moderation broadcast (from its bare JID) names them, and
  an occupant's archived message carrying a tombstone with a body is the
  message it says (M10). Before, an occupant could have its own message
  read "moderated by X: Y".
- A chat with no read point here and no XEP-0490 item on the node (a fresh
  device, a chat only older clients read) is read up to the newest message
  of ours the catch-up brings, once the node's answer is in; with an item or
  a read point of its own, a message of ours moves nothing (M11).
- A scheduled message another device changed keeps its timestamp here, so
  `schedule edit`, `cancel` and `send_now` by it still find it (L17).
- Our archive's tombstone of a 1:1 message of ours whose row never got the
  archive's id retracts that row, found by our own id (L19).
- A 1:1 tombstone whose archive id another author's row took from a forged
  live copy takes the id off that row first, as any archive copy does, and
  is no longer lost as its duplicate (L20).
- An XEP-0428 fallback for jabber:x:oob hides only the url: its range counts
  when its text, trimmed, is one of the message's OOB urls (L21).
- A build without the native CSPRNG says once in the log that its stanza
  ids come from rand() and can be guessed (L22).

Fixes (the re-review RV26 of 2026-11-20: pins, core, crypto, OMEMO)
- A pinned message another device lacks is asked of the archive by the
  pin's id alone, one query per pin, one message (RV26 H3): the
  origin-id and our own id beside it are no stanza-id of the archive,
  and ejabberd refused the whole query. An archive that takes no `ids`
  field (ejabberd through 26.09 lists no `urn:xmpp:mam:2#extended`) is
  paged to it instead (RSM after the pinned id, then before what came).
  Test: test_pins; rig test_pins_sync on Prosody and ejabberd 26.09.
- A room's pin names and finds its message by the room's stanza-id (or
  our own send's id) alone, with no `<also/>`: an occupant's origin-id
  no longer stands for a pinned message a device lacks (RV26 L15).
- A pin keeps at most four `<also/>` ids, and a room we are neither in
  nor have bookmarked is not asked for its pins (RV26 L16).
- An OMEMO 2 key exchange without the `<from/>` affix that would make a
  session where there was none, under an identity key pinned for another
  bare JID, is refused (the sce placeholder) and leaves no session (RV26
  M2): a server could send a contact's first exchange on as someone
  else's, and the contact's text read as theirs. A from-less message
  under a session there is still opens. Test: test_omemo.
- The resource an own device was last seen on (`trust_list`,
  `own_devices`) is noted only from a message that opened under that
  device's session, and only for a device on our own list (RV26 L9):
  any resource of ours could label any device id and leave a row per id.
- A contact's avatar metadata listing many renditions the data node does
  not hold is tried by id for at most four besides the one picked (RV26
  L10), not one ask per `<info/>`.
- HTTP upload discovery asks the account's domain itself when the
  server's disco#items fails (RV26 L11); what that does not find is still
  not kept for the session.
- A server certificate is no longer taken for the account's domain on an
  SRV-ID or XmppAddr when an intermediate of its chain carries
  nameConstraints (RV26 L8): webpki applies those to DNS-IDs only, so a
  sub-CA constrained to its own names could vouch for any domain so.
  Test: tacky-core certtrust.
- C ABI break (RV26 M7): `tacky_stream_config_t` grew from 176 to 192
  bytes (LP64) with `lang` at its end, and the struct has no size or
  version field, so a host that fills it itself (an out-of-tree consumer
  of tacky-core's `tacky_core.h`) must be rebuilt against the new header:
  one built against 1.2.25 passes a short struct whose missing `lang`
  `tacky_stream_connect` reads past its end. libtacky's own hosts
  (ext/core, the Tcl extension) are rebuilt with it. Appended as
  `happy_eyeballs` was in 1.2.0; the header says so above the struct.
- Rust: `tacky_crypto::hash::Hash` is `#[non_exhaustive]` (RV26 M8), so a
  `match` on it outside tacky-crypto needs a wildcard arm; the two
  BLAKE2b variants of 1.3.0 would otherwise have broken an exhaustive one,
  and the next hash will not. The C ABI is unchanged (codes 6 and 7 were
  added). Test: a compile_fail doctest in hash.rs.

Fixes (the re-review RV26 of 2026-11-20: rooms, presence, mentions, caps)
- Mentions go out in both XEP-0513 forms while readers move to 0.1.1
  (RV26 H2): 0.1.0's `<mention/>` under the message as up to 1.2.25 (a
  person by occupantid or bare jid, a group by `mentions`, with begin and
  end over a span) beside 0.1.1's markup span. mod_apush, the Matrix
  gateway and libtacky up to 1.2.25 read only 0.1.0, so an @all or a role
  mention with a span no longer reached them. A 0.1.0 and a 0.1.1
  mention naming the same over one span read as one.
- A change of our idle time alone (`presence set_idle`) reaches the rooms
  we are in 5 s later, with whatever it is then (RV26 M3): every room
  rebroadcasts our presence to all its occupants, and a host that marks us
  idle at each switch to the background sent one presence a room per app
  switch. Idle and back within 5 s sends the rooms nothing; a show or
  status change still goes at once.
- New installation setting `room_presence_status` (`0` or `1`, unset is
  `1`; RV26 M4): at 0 rooms get our show alone, no status text and no
  XEP-0319 idle time, which strangers in an open room now see since the
  XEP-0045 §7.7 fix. `muc status` with neither show nor status drops the
  room's own and the room follows our presence again (before, a room's
  own status could not be undone).
- `muc people` keeps no real JID a room no longer shows us (RV26 M5):
  in a room that is not non-anonymous, once we are no moderator, admin or
  owner (or it refuses its affiliation lists), the absent lose the JIDs
  learnt before, in memory and on disk. A destroyed room's people, and a
  room's whose bookmark is removed with it left, are dropped from the
  store. An absent member under the nick of someone present whose JID the
  room hides is listed once.
- `muc people`: an absent person known by nick alone (no real JID, no
  occupant id: a semi-anonymous room without XEP-0421) not seen for 30
  days is dropped (RV18 M6); before, every nick a leaver ever used stayed
  listed, and stored, for good.
- A room whose disco#info fails is asked again for longer (RV26 M6): 5 s,
  30 s, 2 min, 10 min and 30 min while we stay, where two tries in 35 s
  left a slow room's stay never trusting its occupant ids (our other
  device's messages under another nick read as someone else's). The
  join's history stored before the answer is not read again.
- An error out of a leave's `<Unavailable>` no longer silences every
  room's `<PeopleChanged>` for the rest of the session (RV26 L12).
- A caps `ver` starting with `jid:` is refused (RV26 L13): a contact
  could hold another's own disco#info query (XEP-0115 §5.4, under the
  key `jid:<full JID>`) until it timed out.
- `muc people` in a room with no list to read reads its recent senders
  once, until a row is stored in the room or it is cleared, not at every
  call (RV26 L14).
- A room send still pending is confirmed by its copy under the nick it
  went out under, though we hold another nick there now and the room
  has not vouched for its ids (RV26 L18); before, the copy was a second
  row and the retry sent the message again.

## 1.2.25 — 2026-11-20

Built on 1.2.24 (cea7a6f1). A patch of the 1.2 line, OMEMO: sealed
receipts and markers this device cannot open are no longer chat rows,
our own devices see a new install sooner, and a device that never
answers stops getting keys.

Host-visible
- An OMEMO stanza with no `<body/>` beside its ciphertext that this
  device cannot open (a sealed receipt, marker, reaction or retraction
  keyed for our other devices but not this one, or one whose key or
  payload does not open) is no longer a chat row. Before, a reinstalled
  device met one per message it received: our other devices' sealed
  delivery receipts came back as sent carbons and were stored as our own
  outgoing "[OMEMO] Message not encrypted for this device", and the
  catch-up counted their archived markers in the day's "N messages could
  not be decrypted". Live, carbon (sent or received), archive and room
  copies are dropped alike: no placeholder, no run, no
  `omemo <DecryptFailed>`. Every OMEMO message carries XEP-0384's
  fallback body, so a message that does not open is still its
  placeholder; `untrusted` is still told. Rows already stored stay.
- Our own devices see a new install sooner: our device list is read
  again after a stream resume (XEP-0198) and when an own device the
  list does not name writes (XEP-0384 §6, once a connection); a
  publish's ack no longer writes an older list over a newer one, and a
  prune goes out on the list read from the server. Before, a desktop
  whose stream resumed across sleeps kept keying without the new
  install for days.
- A device unheard for 300 of our messages over at least 30 days (no
  message, key exchange or heartbeat) is left out of sends until it
  writes again, for contacts and our own devices alike (Gajim 300,
  Smack 400). A contact none of whose usable devices is left keeps them
  all. Trust and the lists are untouched.

Tests
- test_omemo (4 new) and test_omemo_client (bodiless not_for_us live,
  received and sent carbon, archived); test_omemo_devices (the own
  list's re-reads, the prune, unheard devices) and the rig's
  test_omemo2_interop; the rig's test_mood_geoloc has
  its contacts send their presence again once subscribed both ways, so
  ejabberd's mod_caps holds their caps and the mood reaches them.

## 1.2.24 — 2026-11-19

Built on 1.2.23 (eb5362b2). A patch of the 1.2 line: the r14 review's
fixes (direct files whose offer runs out, call rows, room joins behind
a CAPTCHA, room read markers, MUC/Sub overflow) and replies in Prosody's
rooms without an archive.

Host-visible
- A reply to a room's message that has no stanza-id carries its
  `<reply/>` and its quote in any room. The rule is now per message
  (`reply::pick_id`'s `settled`): a row filed with no stanza-id is named
  by its origin-id whatever the room advertises, so Prosody 13's rooms
  with archiving off (which list urn:xmpp:sid:0 but stamp nothing) are
  covered too. A row with a stanza-id is answered by it alone, as
  before. Nothing for a host to change.
- A direct file whose receiver lets the offer run out still arrives:
  the receiver ends the session `timeout` (its row says `expired`), not
  `decline`, and the sender sends the file through the server.
- A call is logged once when the archive shows it again: the archive's
  propose is skipped when the chat holds a row for its sid, an end from
  this device's own full JID counts as this device's, and the calls the
  call tier finished are settled in the full client.
- A call answered on another device while this one was away no longer
  flashes the call screen when the archive splits it across two pages:
  a propose whose end may be on the next page waits for it (or three
  seconds), then rings for what is left of the ring.
- An autojoin room's join that failed on an image CAPTCHA the user was
  shown is not retried; the user's own join is the next. A room's proof
  of work is unchanged.
- A room's read marker goes only while we are its occupant; otherwise
  the read is held and marked once the room takes us.
- MUC/Sub events of a room our subscriptions do not list, past the
  hundred held while the service is asked, are logged as dropped, with
  their count.

Tests
- test_muc's rooms that list urn:xmpp:sid:0 and stamp nothing (5 new);
  test_stickers' reply-without-archive case runs on Prosody again.
- The review's fixes: test_jinglefile_timers (1 new), test_calls (5
  new), test_storage_call_state (1), test_bookmarks (1),
  test_muc_readers (1), test_mucsub (1); the rig's test_jinglefile_p2p
  p2p-int-receiver-expiry-first-goes-by-upload.

## 1.2.23 — 2026-11-18

Built on 1.2.22 (b3647f6d). A patch of the 1.2 line: one clock for
every row and every age, so calls ring on a device whose clock is off
and the catch-up keeps its order under clock skew (libtacky PR #49
with its review's fixes), and replies in rooms that keep no archive.

Host-visible
- One clock for every row and every age (PR #49; the user's iPhone of
  2026-11-18, two minutes fast; anotherim-swift #68). A stamp our
  server or the archive wrote is on the server's clock; a row's time,
  our own sends and the age of a call's propose are on the device's.
  The server's time (XEP-0202, `caps time`, asked of our domain at
  every fresh `<Ready>`) gives the offset that moves each trusted stamp
  onto the device's clock, so what the catch-up, the offline flush or
  MAM brings sorts in true order with what came live, and a propose the
  server held ten seconds no longer reads as minutes old: the call
  rings on a phone whose clock is fast. The call tier reads the offset
  both tiers keep in accounts.db and measures its own. The server needs
  mod_time (XEP-0202); without it calls still ring (the stale verdict
  forgives 5 minutes of skew while no offset was ever learnt) and rows
  keep the server's stamps as before. A measured offset within 5 s of
  none, or of the one in hand, changes nothing; one beyond 12 h is not
  believed; a kept offset that would age a propose waits for this
  session's answer; one archive run files all its pages by one offset.
  Archive bounds asked from a row's stamp (gateway history, history
  paging without an id, goto), a mention's stamp and the call tier's
  archive cursor follow the same clock. Rows stored by earlier versions
  keep the time they were filed at. Nothing for a host to change; the
  wire contract is unchanged.
- A reply in a room that keeps no archive carries its `<reply/>` and its
  quote. Such a room vouches for no stanza-id, so a text or sticker
  answer went out with neither; it now names the message by its
  sender's origin-id (XEP-0461 §3, as Conversations does), and a
  received reply in a room resolves by the room's stanza-id first, then
  by the sender's id among that occupant's rows without one. Rooms that
  stamp stanza-ids are answered by them alone, as before. Prosody's
  rooms with archiving off still list urn:xmpp:sid:0 though they stamp
  nothing, and there a reply still goes without.

Tests
- Rig suite test_clock_skew (a device two minutes fast on a real
  server; the ejabberd rig loads mod_time); test_stickers' room cases
  (a sticker answering in a room; a reply in a room without an archive,
  on ejabberd).

## 1.2.22 — 2026-11-18

Built on 1.2.21 (a84bb9aa). A patch of the 1.2 line: contacts in one
action each side and contact requests as rows of the chat, room read
markers to private rooms only by default, readers carry when they
read, a 1:1 chat's peer is a reader, and a sticker can answer a
message.

Host-visible
- Contacts in one action each side (the user's report of 2026-11-18,
  docs.modernxmpp.org): `roster add` also pre-approves the contact
  (RFC 6121 3.4) where the server advertises
  urn:xmpp:features:pre-approval (not a gateway or service, a
  transport's user, one at from or both or approved already, or one
  expected); `roster approve` also asks for their presence back unless
  we see them or asked already (`reciprocate` 0 only grants); a
  subscribe from someone we see, asked first or pre-approved is
  answered here without a question (`roster <Subscribe>` preauth 1,
  reason `asked`; never one the account blocks, never a stranger).
  A adds, B accepts once: both read both.
- A contact request is a row of the chat (the user's ruling of
  2026-11-18): notices `subscription_request` (with the request's
  line, `status`, which `roster add -status` sends),
  `subscription_approved` ("Contact request accepted", our `approve`)
  and `subscription_accepted` ("Added to contacts", their answer to
  ours). Unlike other notices they date and preview the chat, so it
  stays in the chat list once answered; a request the server repeats
  at each login is one row; none for a gateway's user or a request
  answered unasked.
- Room read markers go to private rooms alone by default: a room gets
  our XEP-0333 `displayed` when its disco#info says members-only and
  non-anonymous, as Conversations does; a room at a gateway the
  account is registered with counts as private unless it says
  `muc_public` or `muc_semianonymous`. The new installation setting
  `room_markers_public` (`1`; unset `0`) sends them to every room. A
  read made before the room's disco#info is known waits for it.
  `send_chat_markers` `0` still sends none anywhere; markers coming in
  are counted in every room as before, and our room messages stay
  `<markable/>` everywhere.
- When each reader read: `MessageReader.read_at` and
  `message <Readers>` `read_at`, in microseconds, is when the reader's
  read point last moved, the time of the marker that moved it (its
  XEP-0203 or archive stamp from history and catch-up, else its
  arrival), never in the future; 0 for a reader kept before (no time
  known). The store's `chat_reader` gains the column in place.
- A 1:1 chat's peer is its reader: `message readers` in a 1:1 chat
  answers the peer once their `displayed` marker covers the message
  (reader `jid:<bare>`, nick the roster's name, real_jid their bare
  JID, read_at when the marker came), and `<Readers>` tells it moving.
  A room's private chat still answers none.
- A sticker can answer a message: `stickers send` takes `reply_to_id`
  (or the deprecated `reply_to_ts`) as `message send` does; the
  sticker goes with a XEP-0461 `<reply/>` and its row answers the
  target. A sticker sent as a reply in the clear no longer carries a
  reply fallback span over its url (a reader that strips the quote cut
  the url).

## 1.2.21 — 2026-11-18

Built on 1.2.20 (846c3950). A patch of the 1.2 line: a call answered
on another device stops ringing on one that was off the stream, one
offer timeout for calls and direct files, and a direct file shows one
line on the devices it did not go to.

Host-visible
- A call answered, declined or retracted on another device while this
  one was off the stream is read from the archive on its next session
  and never rings (`<Ended>` with the sid, `other_device` or a missed
  call); one nobody answered yet rings for what is left of the
  caller's ring. A finished call's propose never rings again.
- One offer timeout for calls and direct files (#41): the installation
  setting `offer_timeout` (seconds, 10 to 600, unset 60) is how long a
  call rings and how long a direct file's offer waits for the
  receiver's Accept. The sender's transport minute starts at the
  accept; an offer not accepted in time is ended `timeout`, the file
  goes through the server on the same row, and the receiver's offer
  row ends `expired`.
- A direct file's announcement marks its body as the share's XEP-0428
  fallback inside the OMEMO 2 envelope too, and a received one whose
  body is that fallback keeps no body: the user's other devices show
  the file row alone, one line.
- A direct file goes to the contact's device someone is likeliest to
  be at: highest priority, then available before away, not idle
  (XEP-0319) before idle, then the one that came online last.

## 1.2.20 — 2026-11-18

Built on 1.2.19 (52fc173b). A patch of the 1.2 line: rooms get our
read markers again, and a room's words filed as a 1:1 chat go back to
the room.

Host-visible
- Rooms get our read markers again: what we send a room carries
  XEP-0333 `<markable/>`, and `message mark_displayed` in a room sends
  one groupchat `<displayed/>` (with `<store/>`) naming the room's
  stanza-id of the newest markable message of someone else up to our
  read point, once per message, beside the XEP-0490 publish. Under
  `send_chat_markers` like a 1:1 marker; gateways' rooms included,
  whose gateways take it as a read. Other clients' `message readers`
  list us.
- A 1:1 chat with a known room's JID holding the room's words (a room's
  notice tapped opened it) is archived and removed, its words the
  room's; no such chat is made again (a gateway's history paging and a
  1:1 page of a room's bare JID file none of the room's traffic).

Build
- OpenBSD 8 builds (PR #45, desa): tcl.mk detects sed's in-place flag
  there, embeds the script zip with `.incbin` and takes Tcl's
  `libtcl90.a`; keyring.c sets `_BSD_SOURCE` for `flock`.

## 1.2.19 — 2026-11-18

Built on 1.2.18 (ebe85f55). A patch of the 1.2 line: a device left out
of a room without a word finds out and goes back in, and reads what it
missed.

Host-visible
- An autojoin room whose join failed (a CAPTCHA limit, a CAPTCHA that
  failed or expired, a timeout) is joined again after 30 s, doubling to
  30 min, also on a resumed stream; a refusal the room decided is final.
- A room we think we are in is self-pinged at once when a MUC/Sub event
  arrives from it or our own groupchat is not reflected within 20 s;
  out, it is rejoined and its gap read.
- A MUC/Sub event from a room another device subscribed to is held, the
  service asked for our subscriptions, and the event read, not dropped
  until the next connect.
- A room left unheard is caught up from the last message heard as an
  occupant, not from the newest MUC/Sub row.

## 1.2.18 — 2026-11-17

Built on 1.2.17 (b051de68). A patch of the 1.2 line.

Host-visible
- An accepted direct file offer reports `active` and its progress from
  the accept on, not `offered` until it is done.

## 1.2.17 — 2026-11-17

Built on 1.2.16 (db2a901b). A patch of the 1.2 line: an account on a
server without an App Server of ours can push through a public one,
and a peer with no name reads as the local part of their address.

Host-visible
- `push support` answers the account's standard XEP-0357 (`supported`)
  apart from the App Servers of ours its server lists, so a host tells
  "no XEP-0357" from "no App Server".
- `push set_public_target -serviceJid -node -module ?-tag?` registers
  with a public App Server (its command urn:tacky:push:register:0) and
  declares the target with the secret it answers; its enable carries
  pushModule, the secret and apushTag only, never the mute lists. A
  refused command names its condition; `remove_target` withdraws it.
- A 1:1 peer with no roster name and no nick is named by the local
  part of their JID, not the bare JID, in chatlist's `me_text` and in
  `<Notify>`'s and `<MissedCall>`'s `-nick` (and a /me body). The
  author table itself is unchanged.
- The XML console blanks a secret or password field in a data form we
  send.

## 1.2.16 — 2026-11-17

Built on 1.2.15 (1bc86866). A patch of the 1.2 line: an OAuth sign-in
can be carried across a restart of the host, and the web build's file
cache is smaller.

Host-visible
- `oauth_begin` also answers `oauth_pending`, the sign-in begun (its
  state, flow and, in the code flow, the PKCE verifier and client).
  `oauth_finish -oauth_pending` takes it back in a process that never
  began the sign-in, as an installed web app reloaded after the
  provider's page is; one oauth_begin did not make, another account's
  or one naming a plain token endpoint elsewhere is refused. It is not
  sealed: keep it as a password. Logs and traces blank it.
- The decrypted-file read cache holds at most 32 MiB in the wasm build
  (256 MiB elsewhere): there it is the page's heap, which an iPhone
  tab's memory budget kills past its limit.

## 1.2.15 — 2026-11-17

Built on 1.2.14 (add7174f). A patch of the 1.2 line: a room that asks
a CAPTCHA keeps our join beside our own MUC/Sub subscribe, and its
challenges never read as a person's chat.

Host-visible
- A MUC/Sub subscribe to a room whose join is in flight waits for the
  join to end. A room's CAPTCHA challenge to a subscribe alone is
  neither solved nor handed to the host: the subscribe fails with "The
  room asks a CAPTCHA to subscribe" and that room is asked again only
  after a day (a subscribe let through the CAPTCHA kills an ejabberd
  26.09 room).
- The call tier's notice (`callinbox notice`) no longer tells of a
  XEP-0158 challenge, which named the room as a person's chat.
- `TidyRoomChats` also takes back a 1:1 chat with a room's address
  that holds the room's own challenges.

## 1.2.14 — 2026-11-16

Built on 1.2.13 (5efd5be2). A patch of the 1.2 line: large files go
through a piece at a time, catch-up and stream management lose no
message to a bad row or a quick double reconnect, a sleep is noticed
within seconds, and the interop batch 8 fixes.

Host-visible
- Large files are encrypted, decrypted and written out a piece at a
  time (JET, OMEMO media, XEP-0454 downloads, `file export`): a 750 MB
  file peaks at about 7 MB resident instead of 2.6 GB. New C ABI in
  tacky-crypto: `tacky_crypto_gcm_stream_new/_update/_tag/_free`
  (AES-GCM in pieces, byte for byte the same as gcm_seal/gcm_open);
  `tacky::crypto` gains `aead_seal_file` and `aead_open_file`.
- The built-in Unread tag counts a chat marked unread
  (`marked_unread`), as the hosts draw it.
- Message gains a `fault` key: a stored row that cannot be read, or an
  archived message that could not be filed (`fault filed`), shows as a
  fault row instead of failing its whole page. Its text is an English
  fallback; hosts key on `fault` and word their own. A storage error
  (locked or failing database) is not a fault: it raises again in
  catch-up and row reads instead of being lost.
- Wake check: a sleep is noticed within 5 s while in front (30 s while
  the host says away through CSI, none in the offline hold): a link is
  probed, a reconnect wait dials at once. Only a wall-clock jump against
  the monotonic clock counts as a sleep, not a stalled event loop.
- `http download` asks a 429 or 503 again (twice at most, after
  Retry-After); `message upload_slot -own` gives a host the account's
  own upload service as the fallback when a gateway's slot fails.
- `stickers catalogue` takes `pages` and `after`, so a host pages a
  gateway's catalogue itself; a page that fails is an error, never a
  shorter list. A pack imported from a gateway is kept restricted and
  never published to contacts.
- A file keeps the name the host gives (`send_file -name` beside
  `-path`, the new optional `file upload -name`): a Cyrillic or other
  non-Latin name is no longer turned into underscores (forge #39).
- `retry_upload` on a direct file the contact declined offers it
  directly again and waits for Accept; it never falls back to the
  server upload (forge #38).
- A file saved with `file export` gets a new file's mode (the umask);
  files are written through a private 0600 `.part` of their own,
  never over a user's `<name>.part`.

Security
- OMEMO: a receipt or reaction opened live is remembered by its
  stanza-id (the origin-id only for an own carbon, per device), so a
  reused origin-id can no longer drop a real message from catch-up; an
  OMEMO 2 chat holds a receipt or reaction for its keys (up to 15 s)
  and never sends it clear; an older trust message never undoes a
  newer trust decision, and one stamped far ahead counts as now. The
  GCM stream wipes its key material when dropped.
- Gateways: a gateway's upload slot on a foreign host is PUT as public
  only (no private-network address, the same for every redirect), or the
  file goes to the account's own service; a log line shows a URL's
  scheme and host only, never a signed path.

Fixes
- Stream management never acks stanzas the host has not had, and keeps
  a `<failed h/>` across a dial (two quick reconnects lost messages).
- Catch-up: a first walk cut short is continued; a room walk clears the
  holes it read through; the walk starts 10 s below the anchor to catch
  late-archived messages; of two corrections with one stamp the later
  wins; a reused origin-id with other text is a new message, an
  encrypted archive copy under another id is not.
- Strangers: messages the stranger rule dropped are fetched once the
  sender becomes a contact (the list kept in memory, bounded per hour).
- Interop batch 8: a request the stream dropped at its flush is answered
  as refused (a refused bookmark is put back, not resent); an open's
  migration takes the write lock first (export beside a live account);
  a bodiless OMEMO 2 message opened live is not read again from the
  archive; only a stanza over the stream's limit is answered as refused.
- A file for a gateway contact is checked against our own service's
  limit before it is encrypted; a cancelled gateway PUT ends at once; a
  contact's new caps ver drops its kept disco answer.

## 1.2.13 — 2026-11-12

Built on 1.2.12 (06250dac). A patch of the 1.2 line: the peer IP
exposure findings of the network audit (2026-11-12). No contact learns
this device's address unless the user taps, and a host can keep calls
and direct files on TURN relays alone. Also two interop ledger fixes:
the call SAS over every content, and refused bookmarks.

Host-visible
- A direct (Jingle) file offer is never accepted by itself any more —
  hosts must show Accept for every offer. Accepting stands up a
  transport that tells the sender this device's public and LAN
  addresses, so `file accept` (or `decline`) is the user's tap whoever
  sent it and whatever `attachment_autofetch` and its cap say. The
  offer's thumbnail still follows the autofetch policy; an HTTP file's
  auto-download is unchanged.
- New installation setting `ice_relay_only` (`0` or `1`, unset `0`): at
  `1` calls (one-to-one and group-call legs) and data channels use only
  the TURN services the account's server lists (XEP-0215), with the ICE
  transport policy relay on every backend; no host or server-reflexive
  candidate is sent and a relay's raddr is hidden. No TURN service: a
  call fails `relay-unavailable` (calls `<Failed>`, the peer gets
  `<failed-transport/>`), a sender's data channel is skipped for the
  next transport and a receiver's becomes IBB. SOCKS5 then offers no
  listener and dials only our own server's proxy.
- The host media protocol: createPeer `relayOnly`, `<MediaOpen>`
  `relay_only` (the page opens its pc with iceTransportPolicy 'relay').
- tacky-media ABI 1.5: relay_only (`tacky_media_peer_config.relay_only`),
  read only from a backend opened at 1.5 or later; the ext binding refuses
  relay-only on an older backend rather than gather every address.

Security
- A call's SAS covers every content's DTLS fingerprint, not the first
  content's alone (interop #29); with one certificate per side it is the
  same SAS as before, and a fingerprint that changes after the SAS is
  fixed fails the call closed.

Fixes
- A bookmark write the server refuses for good is dropped and its row
  put back as it was (a new room removed), told as `<Changed>` beside
  the `-onerror`, and never sent again later (interop #29); an iq over
  the server's XEP-0478 limit (`ARG TOO_LARGE`) is answered to its
  `-command` as policy-violation instead of raised past it.

Tests
- The ejabberd rig serves STUN and TURN (ejabberd_stun with use_turn,
  mod_stun_disco), so its calls and data channels get relay candidates;
  two rig cases prove relay-only calls and files connecting through it.

## 1.2.12 — 2026-11-12

Built on 1.2.11 (a9ad459b). A patch of the 1.2 line: the Matrix device
audit's fixes (AUDIT-B of 2026-11-02, the device's half; the gateway's
half is the server's), joined with develop's own Matrix review in the
same places. Matrix end-to-end encryption stays experimental and off
unless a host sets `matrix_e2e_enabled`.

Security
- Matrix: a master key is verified only while it is the one verified. A
  keys answer with no master key, or the gateway's own master key for
  our user, no longer leaves the user verified and lets the next key
  pass (B1, Critical); our own user is verified by our own seeds alone,
  and a verified user's changed master key clears the verification and
  is told as `<KeyChanged>` with `device` "".
- Matrix: a placeholder decrypted once its key comes goes through the
  live path's checks, so a late edit can no longer rewrite another
  member's message under their name (B2, Critical); edits and reactions
  are judged as live ones, and a room key from another device never
  re-binds a session (B4).
- Matrix: an `<event/>` is opened only from a gateway our server or the
  roster names, and a room id changes only its own chat (B3, B8); a
  room's members are asked again after its MUC presence changes and a
  leave rotates the room key (B5); the room key goes in iqs under the
  gateway's 64 KiB limit and counts as shared only from a result (B6);
  the cross-signing seeds are sealed only to own devices the user
  verified (B7).
- Matrix: a forwarded redaction is applied only from the row's sender or
  a member at the room's redact level (`<room-info redact=''/>`,
  `<member power=''/>`).

Host-visible
- A scheduled send into an encrypted Matrix chat is refused
  ({SCHEDULE UNSUPPORTED}; `schedule supported` says reason `matrix`)
  rather than sent at once.
- A Matrix room joined that the device has not heard of is asked its
  `<room-info/>` at once, so the first message into an encrypted room is
  Megolm; the verified users list from another of our devices verifies
  those users' cross-signed devices too.

Fixes
- Matrix: a stale or empty keys answer changes nothing (B9); a withheld
  is taken only from the session's sender (B10); an Olm message that
  opens nowhere keeps the sessions, a new one at most hourly, five per
  device (B11, B19); a SAS verifies the key it MACed (B12); an Olm item
  waiting for its sender's keys stays in the inbox (B14); verification
  requests, waiting sessions and key requests are bounded (B17, B20,
  B21); items for a retired device id are drained (B24).

## 1.2.11 — 2026-11-11

Built on 1.2.10 (2afde863). A patch of the 1.2 line: uploads through a
gateway's own service, hickory 0.26 with SRV on iOS, the interop runs'
batch 7 findings (issue 29) and the MUC fuzzer's next ones.

Host-visible
- Apple hosts link `-framework SystemConfiguration` beside CoreFoundation
  (tcl.mk's macOS and iOS libraries, the generated Package.swift,
  docs/building.md): tacky-core reads the resolver configuration from
  the system's dynamic store, so iOS, which has no /etc/resolv.conf and
  fell back to the domain on 5222, looks up SRV records as every other
  platform does. hickory-resolver is 0.26.3; the five hickory-proto
  advisories are gone from audit.toml, which allows RUSTSEC-2026-0387
  alone.
- A file sent to a user or a room behind a gateway the account is
  registered with (its domain in the roster at to or both, with a disco
  identity of category gateway) goes to the gateway's own XEP-0363
  service when the peer's bare JID lists `urn:xmpp:http:upload:0`, in
  the clear over TLS whatever `file_never_plain` says (the gateway is
  the recipient's side); a PUT there that fails goes once to the
  account's own service, the gateway's `<file-too-large/>` fails the
  upload (`file exceeds gateway limit`), and an OMEMO chat or a
  scheduled file keeps to the account's own service. `file upload`
  takes `peer`, `message upload_slot` takes `at`; an album's files to
  such a peer keep the one-album form. The account's own upload probe
  passes over any gateway identity. No setting.
- `stickers catalogue` reads a service that pages its items (XEP-0059
  inside `<pubsub/>`) page by page, so a gateway listing its user's
  sticker sets (`-jid` the gateway) is listed whole.
- SCRAM: on a stream whose certificate only the user's time-limited
  exception accepts (R3), a server asking for fewer than 4096
  iterations ends the sign-in with an auth error naming the count,
  before any proof is sent. A verified or pinned certificate takes any
  count as before.
- XEP-0264 thumbnails named by a cid (XEP-0231) are fetched only for a
  message that came in clear, never for one read inside encryption; the
  host derives the thumbnail from the downloaded file then.
- A JID with a Unicode noncharacter (U+FDD0..U+FDEF, U+xFFFE, U+xFFFF)
  in any part is invalid: refused on the way in, and `jid why` names
  the part.
- iOS build: an optional Mac Catalyst slice (`IOS_SDKS=... maccatalyst`,
  experimental; the default slices unchanged).
- A download answered 429 or 503 is asked again after its
  `Retry-After` (60 s at most; 3 s then 6 s without one), twice at
  most; the http done event, the transfer result and `file
  transfer_done` carry `retry_after`.

Fixes
- XEP-0084 avatars published by url: four url fetches at once per
  account, the rest queued; a url that gives no image is followed by
  one try of the data node's item.
- A backup holding a row stored at time zero (written by 1.2.8 or
  earlier) restores again.
- An IQ answer held while the stream was down that the next stream's
  smaller XEP-0478 limit refuses goes out as policy-violation instead
  of no answer.
- A store's connection waits up to 5 s for a lock held elsewhere (an
  export beside the live account) from its first read, rather than
  failing "database is locked".
- MUC and bookmarks (fuzzer): an abandoned join's stay is followed
  through its renames, a left join the room never answers ends with
  `<Left>`, a library join left before the room's disco#info sends
  nothing, autojoin turned on while a leave is out joins again, and a
  purge keeps the rooms being written.
- A reply quoting a message the store lacks, with no `to`, reads with
  no author.

## 1.2.10 — 2026-11-11

Built on 1.2.9 (862ed8ad). A patch of the 1.2 line: the interop VM
runs' wave 3 (issue 29) and the MUC fuzzer's next findings, bookmarks
against the rooms among them.

Host-visible
- XEP-0470 attachments: an item is taken only when the service stamped
  it with its publisher, or, unstamped, when the service says it checks
  ids itself (urn:xmpp:pubsub-attachments:1 in its disco#info, asked once
  a session); other unstamped items are left out of `microblog
  attachments` and their reactions. `MicroblogAttachment.verified` says
  so. Our attachments nodes ask the service to stamp items
  (pubsub#itemreply publisher). A service that does neither, MongooseIM
  6.10's among them, shows no reactions.
- `muc join` on a roster contact's JID is refused before anything is
  written, unless a bookmark names it as a room; a join whose disco#info
  answers for a user account is given up, its presence taken back.
  Either fails with "This is a contact, not a group chat" and `<Error>`
  not-acceptable, and the JID stays a contact for the session.
- `file keep` takes the storage service's answer only as an https URL on
  a host within the storage service's, the upload service's or the
  account's domain; otherwise the call fails (docs/protocol/storage-0.md).
- Tcl hosts and modules: new `$client pubsub keeps NODE` (a module that
  keeps a node's current item in the store; mood, activity, tune and
  geoloc do) and `$client readyAdopted` (whether the last `<Ready>` was
  an adopted stream's).

Fixes
- A contact's mood, activity, tune or location node deleted, purged or
  emptied while we were signed out is learnt after the next sign-in:
  30 s after a fresh `<Ready>` each kept publisher no event came from is
  asked for the node's newest item.
- SOCKS5 file transfer: our end is shut for writing after the last byte
  and the socket takes 4 KiB a write, so a relay that holds the tail
  until a side closes (Prosody's mod_proxy65) passes it on; the
  integration test runs on Prosody again.
- An album sent file by file sends its caption after every file's
  message, not only after the last file's.
- MUC (fuzzer): no self-ping and no presence of ours between a nick
  change and the room's answer; a join left before any answer is not
  asked again; joins given up are remembered and a late answer to one
  leaves the room; an earlier stay's 110 removal or a pre-existing
  session's unavailable no longer ends a pending join.
- Bookmarks (fuzzer): no event of a room is acted on while our own write
  of it is out, so the echo of an earlier publish no longer rejoins a
  room just left; a room that removed us is rejoined at most once per
  60 s, never dropped.

Build
- audit.toml lets through the four hickory-proto 0.24.4 advisories
  published on 2026-11-11 (RUSTSEC-2026-0487, -0489, -0490: zone-text
  parsing tacky-core never does; -0491: a transient allocation of up to
  about 18 MB per hostile DNS answer), fixed only in 0.26.2; the hickory
  0.26 port stays the follow-up.

## 1.2.9 — 2026-11-11

Built on 1.2.8 (dfeb738e). A patch of the 1.2 line: files are never
uploaded in the clear (an encrypted upload in chats without OMEMO too)
and a failed upload goes straight to the contact's device; a retraction
or a correction that cannot go says so, and a refused correction is
rolled back; a secret chat (OTR) holds OTR's rows alone, is listed among
the newest from its start and stops waiting for a device that does not
answer; and the fixes of the interop VM runs' batch 7 (issue 29).

Host-visible
- The installation setting `file_never_plain` (`0` or `1`, unset is
  on): every file sent through an upload goes up encrypted (XEP-0454
  aesgcm://) in chats without OMEMO too -- one-to-one, rooms, channels,
  gateway users -- so the server holds no file in the clear. Without
  OMEMO the url and its key travel in the clear in the message: the file
  is protected at rest on the server, not from whoever reads the message
  (the server's operator included). Such a share carries no thumbnail,
  no hash and no XEP-0447/SIMS source; its name, size and type only with
  `legacy_file_metadata` "1". An album of encrypted files goes one file
  per message. `message upload_slot` answers `encrypt` 1 under it. A
  gateway that cannot open aesgcm:// (tackygram before 0.4.3) refuses
  the message and the row fails with its words. At `0` a plain chat
  uploads in the clear as before.
- The installation setting `file_direct_fallback` (`0` or `1`, unset is
  on): an upload that fails for any reason but the user's cancel goes
  straight to the contact's device (Jingle file transfer) where a
  one-to-one chat with a contact allows it; before only an upload the
  server takes no part of did. At `0` the row fails and its `<Status>`
  carries `direct` (`1`: `message send_direct` can send it now; `0`: no
  device of the contact can take it now; absent in a room, to a gateway's
  user, a stranger or oneself). A file over the server's known limit is
  not uploaded at all, and fails in the file module's words ("file
  exceeds server limit (N > M)"). New `message send_direct -chat -id`.
- `message retract` and `message edit` are never silent: no message at
  the stamp, a row not ours (in a room, another's is `moderate`'s), no id
  that names it, or (edit) OMEMO unable to seal it, is an error with its
  errorcode, `TACKY_MESSAGE RETRACT|EDIT NO_MESSAGE|NOT_OURS|NO_ID|ENCRYPTION`
  (anotherim-js#99).
- A correction that comes back refused (the peer's server, an address
  with no account, a gateway's room) is rolled back: the row gets back
  what it said, told as `<Edited>`, and the new event message
  `<EditRefused>` (`jid`, `timestamp`, `id`, `condition`, `error`) says
  why. With `preserve_history` on the revisions read original, edit,
  edit back.
- The notice for a message in an encryption we cannot read names it
  once, cleaned of control characters and cut at 64 characters: "[name]
  This message is encrypted in a way this client cannot read." for every
  method (XEP-0380).
- omemo `<DecryptFailed>` is told for an archived OMEMO 2 message refused
  by its SCE envelope (a forged or replayed one), as for a live one.
- otr: `message history` of a secret chat answers from this device's
  store and never asks the archive; a secret chat with no message yet is
  dated by its start, accept or request; a key exchange nobody answers
  gives up after 60 s with otr `<Error>` "no answer from the device" (at
  once "the device could not be reached" on the server's bounce), then
  `<State>` plaintext. A secret chat holds only OTR rows: anything else
  filed under the device's JID (by 1.2.8) moves to the archive table,
  nothing deleted.

Fixes
- XEP-0434: an envelope with more than one `<trust-message/>` is refused
  whole; a newly verified device of our own is made known to each
  contact whose device we verified (XEP-0450).
- A live 1:1 message's `<delay/>` from its sender leaves no hole above
  it in the chat; only our server's offline mark does (B7-9).
- A subscribed room's first message waits for the room's disco#info, so
  its occupant id counts and the author's correction applies (B7-8); a
  `<destroy/>` on the MUC/Sub config node ends the subscription (B7-7).
- XEP-0082 dates before 1582 are read in the proleptic Gregorian
  calendar, year 0000 and 24:00:00 refused; a trusted stamp before 1970
  is none (B7-13).
- A SIMS/SFS `<size/>` is taken only as plain digits (B7-14); a
  FORM_TYPE that is not hidden sets no upload limit (B7-11); a XEP-0221
  media size outside 1..65535 is refused (B7-5).
- Jingle: a transport-info for a content the session lacks is refused
  (B7-3), a malformed `<rtcp-fb-trr-int/>` too (B7-2), and disco#info
  names the rtcp-fb, rtp-hdrext, RFC 5576 and RFC 5888 features we map
  (B7-1).

## 1.2.8 — 2026-11-10

Built on 1.2.7 (49b4c635). A patch of the 1.2 line: a room's invitation
that reached a device as a 1:1 chat with the room (an Android QA run of
1.2.7) is filed as the room's again, the call tier tells it as the
room's invite, a direct invitation carries a fallback body, no clear
file metadata goes beside an OMEMO 0.3 file unless opted in, and the
fixes of the interop VM runs (issues 9, 24 and 25): OMEMO device lists
after a block, avatars removed by deleting the node, names in
vcard-temp, id-less duplicates, `<invalid-from/>`, sealed retractions.

Host-visible
- The call tier (store at `call`) tells a room's relayed invitation as
  notify `<Sealed>` kind `invite` with chat `room?join`, the chat the full
  client files it in; before, kind `chat` named the room's bare JID, so a
  notice opened a conversation with the room itself. A bodyless relayed
  invitation is told too.
  A XEP-0249 direct invitation is told as `<Sealed>` kind `invite` too,
  its chat the inviter's bare JID, where the full client files it.
- `muc direct_invite` (XEP-0249) sends a body beside the `<x/>`, "<account>
  invites you to the room <room>" with the reason after it, marked as a
  XEP-0428 fallback for `jabber:x:conference`, so clients without
  XEP-0249 show it and a server archives and stores it offline like any
  message. The password is never in it. A receiving libtacky files the
  invite as before, one row in the inviter's chat in its own words.
- The installation setting `legacy_file_metadata` is off while unset
  (interop issue 1, S3): a file sent under OMEMO 0.3 goes as its
  aesgcm:// body alone, with no XEP-0385 SIMS name, size or media type in
  the clear beside the ciphertext, and a 0.3 reader shows it unnamed. Set
  it to `1` to send the SIMS as since 1.2.1. A direct file's bare
  `<jinglepub/>` is sent either way.

Fixes
- A 1:1 chat with a room's own JID comes back as the room's, once per
  client after the first catch-up of the account archive: when it holds
  only that room's relayed invites, our own sends (which the room
  refused) and holes, and the JID is a room (on record, or answering
  disco#info as a conference), its invites are filed in `room?join` with
  the state they had, the 1:1 chat is cleared (archived, never deleted)
  and told removed. Anyone else's message in it, or a JID that is not a
  conference, keeps it.
- A peer's OMEMO device list that came back refused (Prosody answers a
  blocked JID so) is asked for again by a send once the refusal is 30 s
  old; before, every send failed "no devices" until the next connection,
  though the block was lifted.
- A contact's avatar goes when its XEP-0084 metadata node is deleted or
  purged or its current item retracted (Dino removes its avatar so).
- On a server that advertises XEP-0398 but converts only the avatar
  (ejabberd, anotherim-server), `vcard set` writes the name to
  vcard-temp too, so clients that read only vcard-temp (Kaidan) show it.
- A contact's vCard4 event that clears a name no longer gets it back from
  the older vcard-temp copy we hold: that copy is asked for again.
- Two copies of an id-less message (no id, origin-id or stanza-id) less
  than a second apart are one row wherever the second's edge falls;
  before, copies either side of it were two rows (interop issue 24,
  C19.1).
- A stream ended with `<invalid-from/>` drops the unacknowledged stanzas
  whose 'from' is not the account's, and only those; before, the stanza
  written last was dropped, the forged one replayed on the new session,
  and the second error dropped more of ours (interop issue 24, C21.1).
- A sealed draft not applied because it is not newer than the one here
  leaves a debug line naming the chat and the stamp (interop issue 24,
  M18).
- In an OMEMO 2 chat a retraction is sealed even when a device of our
  own account is on OMEMO 0.3 alone (it gets the bare `<retract/>` by
  carbon); only the peer's devices decide whether it must go in the
  clear (interop issue 25, S14). At `retract_hint` 0 it stays clear as
  before.

## 1.2.7 — 2026-11-10

Built on 1.2.6 (c0f69597). A patch of the 1.2 line: a destroyed room is
left as a room we leave is, and a call's end is told to the peer before
the media is closed.

Host-visible
- A destroyed room no longer reads as joined (anotherim-js#95): after the
  room's `<destroy/>`, ours or another owner's, bookmarks `<RoomState>`
  tells it `idle` (`disconnected` while its bookmark's autojoin could not
  be cleared), and the chat list's row (`ChatEntry.room_state`) is told
  again. Before, `bookmarks get`, `<RoomState>` and the row kept `joined`
  until the next session. muc `<Destroyed>` itself is unchanged: told
  once, with `-acc`, in ejabberd's order too; no `<Left>` follows it.

Fixes
- The library drops a destroyed room's state as it does a room we leave:
  the presence-only occupants (author), the occupants' avatar rows and
  parked hashes, the join history, room walk and frontier (message), the
  room and its occupant ids (omemo), the muted rooms (push, recomputed), a
  call room (groupcall) and a join's proof of work (captcha). Each kept it
  until the session ended.
- A call's end is told to the peer before the media is closed, so a slow
  audio device cannot hold back the hang-up: on our hang-up or decline, a
  failed or closed media path, a fatal media error, an offer we could not
  apply and a Matrix invite that rang out, the session-terminate is queued
  first and the media dropped after. Before, a close that stalled in the
  media engine held the terminate back, and the peer (Dino after an
  answered XEP-0353 call) kept ringing or talking.

## 1.2.6 — 2026-11-10

Built on 1.2.5 (64746ee1). A patch of the 1.2 line: the room invite and
moderation fixes of the second interop batch (issue 28), and two from an
Android log. A room's password no longer reaches a row, a preview, a
notification or the XML view; a store an earlier build left with a room
filed as a contact is tidied once.

Host-visible
- An invite row's body (`invite` content) is always tacky's own words,
  never the body it came with: ejabberd writes the room's password into
  the body of an invite it relays. The password stays in the stored
  invite for `muc accept_invite` and in `muc <Invite>`'s `-password`.
- `message raw_xml` of a room invite hides the password (`<password/>`,
  XEP-0249's password attribute and its words in the body read
  `[hidden]`). Once, at the client's start, rows an earlier build kept
  are redacted, and a plain chat with a room's own JID that holds only
  that room's relayed invites, for a room on record, is cleared (archived
  under `preserve_history`) and removed from the chat list.
- New `Message.moderated_by` and `Message.retract_reason` (XEP-0425):
  the moderator and reason of a room message a moderator retracted, kept
  on the tombstone, so they survive a reload and come with a moderation
  through the archive; in backups too. Absent on rows stored before.
- A mediated invite a semi-anonymous room relays naming the inviter by
  the room's own occupant JID (Prosody) comes as `muc <Invite>`
  `-request 1`, shown for the user to accept or decline, never joined
  unasked; before, it was told as `message <Blocked>` with the room's
  JID. Such invites the account archive kept while we were away become
  the same request once the room answers as a conference, and more
  invites from a room whose request is pending merge into it.
- With the store at `call`, a request for a module the call tier has not
  is refused as such (`<module> <method>: the main tier is closed`), and a
  notify for one is dropped, where both failed with a bare Tcl error.

Fixes
- A room invite is never filed as a 1:1 message in a chat keyed by the
  room's JID (a 1:1 archive page drops it; catch-up and live files it
  under the room's invites as before).
- `muc affiliation -target` is sent bare (XEP-0045 9.1, 9.3): a ban of
  an occupant's full real JID was refused by Prosody (jid-malformed) and
  silently did not happen.
- A group call answer (accept, decline, left) to an invite that came in
  the clear goes in the clear, so a peer on OMEMO 0.3 alone stops
  ringing; an invite that came sealed is answered sealed, as before.
- A MUC service whose rooms refused the reserved-nick node
  (`x-roomuser-item`, ejabberd) is not asked it again for its other rooms.

## 1.2.5 — 2026-11-09

Built on 1.2.4 (b8f48832). A patch of the 1.2 line: the fixes of the
interop inspection of issue 9 (files from Kaidan, Dino and Conversations,
the trust sync, the stored record of our own OMEMO sends), a data:
thumbnail on file shares, and two dependencies moved, from Veronika
Kossmann's pull requests 30 and 33. Every store written before opens as it
did.

Host-visible
- New `Attachment.unreadable` (`cipher` or `source`): a XEP-0448 share
  whose encrypted source cannot be opened is an attachment with no url
  and this field, never the OOB or body url beside it, which is the
  ciphertext's (interop issue 9, C40).
- The stored readable record of an own OMEMO send (`raw_xml`, the XML
  view) is the wire stanza with its ciphertext opened: the body and what
  the OMEMO 2 envelope sealed (a file's XEP-0447 share with its XEP-0448
  source), the fallback body left out. It was a second build in the clear
  (C41).
- Auto-download from contacts means mutual contacts (subscription both):
  under `attachment_autofetch` and `attachment_autofetch_stickers`
  `contacts`, a sender at `to` or `from` alone is refused as a stranger
  is (`file download -auto`, `http download -auto`, a XEP-0234 offer's
  auto-accept and thumbnail, a XEP-0231 thumbnail, stickers); the
  refusal reads "is not a mutual contact". The account itself and its
  own server's services pass as before.

Files
- XEP-0448 shares encrypted with AES-256-CBC and PKCS #7 (Kaidan, QXmpp)
  open: kept as `aescbc://` urls, fetched and decrypted in memory, and
  kept only when a hash the share announced matches the plaintext (CBC
  has no tag); Kaidan 0.16's 32-byte iv is cut to its first 16 bytes (C40).
- XEP-0396 offers name AES-128-GCM `urn:xmpp:ciphers:aes-128-gcm-nopadding`,
  the spelling of the XEP's example and the only one Dino and Conversations
  write or accept; either spelling is taken on receipt. JET-OMEMO 2 keeps
  `:0` (P4).
- No `<checksum/>` session-info after the last byte of a XEP-0234
  transfer: the hash was always the offer's, and it raced the receiver's
  terminate (an unknown-session error in every direct transfer).
- File shares (XEP-0447, plain and sealed) carry a `data:` thumbnail of at
  most 16 KiB beside the `cid:` one, as Dino and Kaidan show previews;
  inside the envelope for a sealed share.

OMEMO
- Taking back the verification of a device (Verified, then trusted
  blind) reaches the account's other devices: published on
  urn:tacky:omemo-trust:0 as `undecided` with `blind='1'`; a reader keeps a
  trusted device trusted blind and its verification dropped, and never
  upgrades from it (an older reader takes it as a plain undecided). A
  decision equal to the kept one is published again when the row's level
  moved without a decision (C42).

Toolchain
- SQLCipher 4.20.0 (SQLite 3.54.1), was 4.14.0 (3.51.3). The provider
  table and its constants are unchanged, so the tacky-crypto provider is
  the same code; upstream's fixes to `sqlcipher_export` (a defensive-mode
  bypass, alias escaping), `hexkey` URIs and rekey error paths come with
  it. A store 1.2.4 wrote under a raw key opens, takes a write and
  exports under 4.20.0 (tests/tcl/fixtures/store-1.2.4-rawkey.db).
- LibreSSL 4.4.0, was 4.3.2, fetched from cdn.openbsd.org, in all five
  pins (deps.mk, the Android, iOS and Windows builds, tacky-media): the
  DTLS fixes of 4.3.3 and 4.4.0 (a size check in
  dtls1_preprocess_fragment, buffered handshake messages capped, an
  overread on an interrupted retransmission) reach libdatachannel's
  DTLS-SRTP. Our DTLS MTU patch is still needed and applies; a build
  test holds the four other pins to deps.mk's.
- A LibreSSL rebuild removes its CMake tree with the source, so a
  version move in a warm tree no longer fails at the configure.

## 1.2.4 — 2026-11-09

Built on 1.2.3 (c95b3d9d), with the same toolchain. A patch of the 1.2
line: "mark as unread", calls with peers that do not multiplex RTCP, and
retractions sealed under OMEMO 2 (interop issues 9 and 1).

Host-visible
- New request `chatlist mark_unread {acc, jid, on}`: "mark as unread"
  sets `ChatEntry.marked_unread`, a flag beside `unread` (which stays the
  real count), and re-emits the row. The mark goes when the chat is read
  here, when our read point moves past the moment of the mark (another
  device's included), or by `on` false. Synced between the account's
  devices sealed on a private node, urn:tacky:chatunread:0
  (docs/protocol/chatunread-0.md); a secret chat's mark stays on the
  device.
- New setting `retract_hint` (`0` or `1`, unset is `1`): in a chat on
  OMEMO 2, on keeps a bare `<retract id/>` beside the sealed retraction,
  by which the server's archive deletes the original; `0` leaves nothing
  outside the envelope (the archive keeps the ciphertext), and a
  retraction that cannot be sealed is not sent.
- `calls <Failed>` also when the media backend refuses the peer's
  session-accept (the call's first answer): `reason` is `session-accept
  rejected: ` and the backend's words.
- `bookmarks set_notification` with a category (a scoped write, value
  not `unspecified`) also writes the attribute-free setting with the same
  value where the bookmark has none (XEP-0492 §3's fallback, which every
  other client reads; an alpha1 conference/text setting counts as it); an
  unscoped write that replaces an alpha1 setting keeps its `<advanced/>`
  (interop issue 1, C8).

Calls
- C36: a call with a peer that does not multiplex RTCP (Kaidan 0.16)
  connects: RTCP on its own ICE component where the answer has no
  `<rtcp-mux/>` (webrtc's rtcp_mux_policy negotiate), the caller holding
  its RTCP candidates until the answer says which. A refused first answer
  fails the call with a session-terminate `<failed-application/>` (the
  IQ acked) instead of ringing on; so does a backend that throws on it.

OMEMO
- S14: a retraction in a chat on OMEMO 2 rides inside the envelope (a
  chat with a 0.3 device alone keeps it in the clear); one whose keys are
  not there yet is held up to 30 s, then goes as the bare `<retract/>`
  only, never with a clear fallback body.
- A group-call invite sealed in OMEMO carries the standard OMEMO fallback
  body, so it still wakes a phone on a server that does not push a
  body-less payload.
- M27: the stored, readable XML of an OMEMO message names the OMEMO
  version the wire used (it said 0.3's for OMEMO 2).
- Receipts, chat markers and reactions in a 1:1 OMEMO 2 chat are sealed
  only where both our server and the peer's name
  `urn:tacky:push:sealed-signals:0` (no server does yet); otherwise they
  stay in the clear as before.

## 1.2.3 — 2026-11-08

Built on 1.2.2 (203bcc86), with the same toolchain. A patch of the 1.2
line: pinned chats re-arranged and shared pins, "pin for everyone".

Host-visible
- Shared pins, "pin for everyone" (urn:tacky:pin:0, docs/protocol/pin-0.md):
  `chats pin_shared`, `unpin_shared`, `shared_pins` and `chats <SharedPins>`
  (type `SharedPin`). In a 1:1 chat either party pins while the
  subscription is mutual, in a room a moderator, admin or owner; anyone
  allowed to pin may unpin. The account's own pins (`pin_message`) are
  unchanged. Not allowed is an error, and so is an OMEMO chat whose keys
  are still being fetched (try again), and so is a stream not connected
  (`CHATS NOT_CONNECTED`); a marker bounced by the peer or room puts the
  entry back and tells `<SharedPins>`. A room's pins come from its history
  only where it stamps occupant ids (XEP-0421).
- New request `chatlist move {acc, jid, place}`: a pinned chat goes to
  another 1-based place of the pin list (as ChatEntry.pinned counts), the
  others shifting; a place out of range is clamped to the first or the
  foot. Every pinned row is re-emitted with its place and the new order is
  synced on urn:tacky:chatpins:0 as a pin is; a move to the same place
  changes nothing. Fails on a chat with no row and on one not pinned.
- A secret chat's pin keeps its place among the others through another
  device's list (it went to the foot before), and a pin, unpin or move
  that changes only where a secret chat's pin sits is kept on this device:
  no new stamp, nothing published.
- A pin change made here no longer tells `chatlist <Remove>` for a chat
  pinned on another device that has no row here.

## 1.2.2 — 2026-11-08

Built on 1.2.1 (8919dc12), with the same toolchain. A patch of the 1.2
line: auto-download from contacts only, destroyed rooms that came back
(interop issue 1, comments 1014 and 1015) and room joins across a bad
link.

Host-visible
- `attachment_autofetch` and `attachment_autofetch_stickers` take
  `contacts` (unset, the default of both), `never` or `anyone`. The older
  `everyone` reads as `contacts` and is rewritten as `contacts` when the
  store opens; stickers came from everyone by default before. `anyone` is
  new and carries a warning (any sender learns the user's IP address and
  that they are online): hosts should not offer it.
- Under `contacts` a room's occupant is no contact, whoever the room says
  is behind the nick; a service of the account's own server (no localpart,
  no resource, the account's domain or below, such as the sticker
  catalogue's pubsub service) counts as one.
- New event `muc <Gone>`: a room the library would have joined by itself
  answered item-not-found or gone, so it was not joined (and so not
  created again); `<Error>` follows, the bookmark is left as it is.
- A destroy (ours or another owner's) clears the room's bookmark autojoin
  and keeps the bookmark; `destroy_room` tells `<Destroyed>` once on the
  room's answer and leaves the room.
- `muc join`'s 60 seconds run on a live stream: a join asked while the
  link is down, or unanswered when it goes, waits for the link as a
  request does (iq -offline-timeout), and not at all while suspended.

Rooms
- C34: bookmarks' autojoin (at sign-in, after a fresh stream or a removal,
  turned on by another device) asks the room's disco#info before the join
  presence; a destroyed room is no longer recreated empty on every
  sign-in. The host's own joins still create a room.
- A room joined while the link was down, or just before it went, is no
  longer given up as silent (remote-server-timeout) when the link comes
  back; a phone that slept with a join pending waits out what the
  monotonic clock says is left.
- Catch-up: a room walk waits for every room peek still out, so the room
  with the newest message still walks first when the joins peek late
  (after their disco#info check).

Drafts
- C3.1: a draft holding a character XML cannot carry (a pasted U+0001) is
  published without it, as a sent body is; the draft is kept here as
  typed, and a refused write is logged, not raised as a bgerror.

## 1.2.1 — 2026-11-08

Built on 1.2.0 (1dae0a6c), with the same toolchain. A patch of the 1.2
line: the forge issues #20-#23, modern XMPP's asks, the interop issue 1
(the AI interop runs against slixmpp of 2026-11-04 to 2026-11-07) and the
duplicates the 1.2.0 rigs left open.

Host-visible
- `message forward` answers the forwarded row's timestamp in the target
  chat (`timestamp_us`), as `send` does; before, the answer meant nothing.
- `bookmarks item` and `remove`: a write still waiting behind the room's
  write on the wire is superseded by a newer one of the same room and its
  caller answered "".
- `groupcall start` and `invite` in a chat whose OMEMO is on and has no
  OMEMO 2 device: errorcode `{TACKY GROUPCALL ENCRYPTED}`; an answer there
  is withheld with a groupcall `<Warning>`. `meetings` in such a chat:
  `MEETINGS ENCRYPTED`.
- `MucSubscriber` jid and `<SubscriberChanged>` user_jid are "" in a room
  that names its subscribers by nick alone.
- `call_invite` state: our own invite reads `joined` only while this
  device is in the call; another device's reads `elsewhere`, one sent
  while not in it `pending`.
- `avatar publish` refuses an image over 72 KiB
  (`{TACKY AVATAR TOO_LARGE}`); `mam query` answers the RSM `count`;
  `roster <Subscribe> -reason`; `ChatEntry` name from a room's disco#info.
- New: `vcard set_visibility` / `visibility` (contacts, basic, public over
  XEP-0222 access models); installation setting `legacy_file_metadata`.
- The software version answered (XEP-0092, XEP-0232) is the release, not
  0.1; the caps node is the library's home.

Issues
- #20: a receipt or marker naming a bounced row of ours clears its
  failure; a bounce after the peer's receipt fails nothing.
- #21: a room whose bookmark names none is named by its disco#info.
- #22: `<Subscribe> -reason` says why a subscribe came pre-approved.
- #23: a chat list row follows `<Expired>` and a tail's `<Removed>`.
- A room mention's notification no longer fails on a stored row without
  an author.

Modern XMPP
- Presence leaves out `<priority/>` when it is 0.
- Avatar images capped at 72 KiB each; profile visibility (above).

Security (interop issue 1)
- S1: call invites and answers ride inside the OMEMO 2 envelope in a chat
  whose OMEMO is on, refused where nothing can read them sealed; meeting
  messages refused there (the URL is a bearer secret).
- S2: an OMEMO 2 message's `<active/>`, receipt request and `<markable/>`
  go inside its envelope.
- S3: `legacy_file_metadata` 0 keeps an upload's SIMS from beside an
  OMEMO 0.3 ciphertext (unset is 1, as before).
- S4 a JID answering as no room keeps no room features (a fake join could
  turn 1:1 OMEMO off); S5 CAPTCHA inline images checked; S6 spans strip
  only a hidden link's own fallback; S7 no roster steps for a gateway JID
  with a node or resource; S8 a stale geoloc republish never overtakes a
  stop; S9 OTR ssid, fingerprints and SMP question built without `expr`;
  S10 a link address with a port or a decoded query refused; S13 no
  credentials in sm `<Ack>` or the XML console. S11, S12 were fixed in 1.2.0.

Correctness (interop issue 1)
- C1-C20: a jinglepub with a bad from keeps its message; IBB errors close
  the stream; mentions keep their words past stripped characters; a
  subject-only reply fallback keeps the body; service notices raise no
  `<Notify>`; room captions fold by stanza-id; XEP-0482 rejects by the
  right id; XEP-0492 `<advanced/>` kept on a rewrite; our own geoloc node
  delete is no stop; the attachments node made with max_items max; ids
  never through `expr`; the XEP-0153 deviation documented; SIMS carries
  hash and desc; album sources mark the fallback; thumbnails capped at
  64 KiB; vcard-4.0 and eme:0 advertised; the microblog asks
  notify_retract; two messages with different ids are not deduplicated; a
  :0 moderation outside a room dropped.
- Minor items M2-M25: adhoc nodes of another JID left out, thread parent
  not the thread, XEP-0470 namespace only, payment asks disco first,
  microblog comments node, story author, roster pushes from strangers
  answered with an error, resumed self-pings after the replay, RSM count,
  software version, OTR whitespace tag cut, one vCard get in flight,
  bookmark nick only for new ones, sealed-list drops logged, tags reload
  after an import, a refused invite's bookmark taken back, unsigned OMEMO 2
  labels kept, link descriptions whole links only, pep-expiry bounds,
  live-location corrections, poll fallback `<body/>`, nick-only MUC/Sub.
- Docs brought up to date (RFC 5929, XEP-0493 issuer check, XEP-0450,
  token linking, XEP-0441, room passwords, vCard conversion on ejabberd).

Duplicates and ordering
- Matrix: a send on the wire is marked wired, so a catch-up walk ending
  before the gateway's `<sent/>` no longer sends it again (the peer read
  it twice).
- Catch-up: a 1:1 message MongooseIM archives twice (a closing session's
  unacked copy re-routed) is a duplicate of the first copy's row.
- Bookmarks: one write of a room on the wire at a time; a newer write
  supersedes a waiting one and cuts a publish chain short, so an older
  write cannot land after a newer one; a retract answered item-not-found
  is the removal done.
- Replies find a 1:1 message by its id attribute (wire_id), and backups
  carry wire_id (`wire-id` on `<row/>`).
- A store rename that fails halfway never opens a main file apart from
  its -wal (copied back, else the store is held split until the next
  start).

## 1.2.0 — 2026-11-07

Built on 1.2.0-rc5 (fba31ad7), with the same toolchain. The final of 1.2.

What 1.2 brings, for a host on 1.1.x (the details are in the rc and beta
sections below):
- Catch-up reworked: peek, then walk. The newest page is read and drawn
  first, then the archive walked in order; no message lost under clock
  skew, drops or trims (a model-based fuzzer keeps it so); a short absence
  costs about what it missed (bounded peeks, no history replay for a room
  that archives); a phone's lock and unlock keep the stream.
- Read points: the call tier follows XEP-0490 from the full client's read
  points, so a chat read elsewhere withdraws a locked phone's notice
  (`notify <SealedRead>`).
- Connection: XEP-0495 Happy Eyeballs (`happy_eyeballs`), XEP-0509 IAP
  (`iap`), Caps 2.0, far fewer requests at a connect.
- Matrix end-to-end encryption through a gateway that speaks
  `urn:tacky:matrix-e2e:0` (tacky-olm, vodozemac 0.11.2), experimental and
  off unless a host sets `matrix_e2e_enabled`; the gateway ships in 1.3.
- Polls are ProcessOne's `urn:fluux:poll:0`; `urn:tacky:poll:0` and 1.1.x
  votes are gone.
- XEP-0232 software information (`software_info_public`, off by default).
- The stranger rule: someone this account wrote to or asked to subscribe
  to is no stranger; `calls_from_strangers` for calls alone.
- The installation-wide `offline` setting is gone: `account disable` is the
  offline mode, per account.
- `message delete` for chosen rows of this device's history.
- Also: video added to a running call and screen share on Linux, bot and
  channel rows and tag keys, normalised JIDs (stores migrated once), a
  row's `id` (stamps as keys deprecated, removed in 1.3), certificate
  exceptions bound to the certificate shown, the three reviews of
  2026-11-07 fixed (below), rigs on MongooseIM and Openfire; Rust 1.99.1,
  floor 1.91.

Security
- A `?` in a remote user's localpart (RFC 7622 allows it) no longer parses
  as our server's, or a gateway's, bare domain with a query: such a sender
  passed the stranger rule as a server, could forge XEP-0191 blocking
  pushes (an `<unblock/>` emptied the list), had its proof of work solved
  as our server's and its PEP events filed as the gateway's. A wire from
  or to carrying Tacky's own `?query` is refused at the door.
- OMEMO keys a 1:1 sender by the prepared bare JID: a key exchange from a
  contact's JID in another case met a fresh TOFU row beside the verified
  one and was shown clean; rows an older build keyed by a wire spelling
  are merged under the prepared JID at load.
- Backup import judges a user's JID prepared: a fullwidth slash in a user
  name, one file name as written, became a path out of the data directory
  once prepared; `jid valid` and `valid-account` judge the prepared form too.

Session
- The iq id count goes with a stream kept across a tier switch: the next
  client's requests are numbered above the last one's, so an answer to
  the old client's request still on its way (a catch-up page, a roster
  get) is dropped as unrequested instead of reaching a request of the new
  client made under the same id (the review of 2026-11-07, A-H1).
- The hold on the acks after a burst whose commit failed goes with the
  kept stream too: the next client acks nothing on it either, so the
  rolled-back stanzas are sent again on the stream after it instead of
  being acked by the call tier's (or the unlocked client's) first Durable
  and lost (A-H2).
- A request answered by its timeout is withdrawn from the stream's
  queues (`conn withdraw`, session `withdraw`): an account removal or
  password change made with the link down and told as failed is no
  longer carried out when the link returns, nor replayed on the next
  session, and a room's self-pings are not made while the link is down,
  so none pile up ahead of the user's sends (A-M1).
- A fresh session no longer joins again a room the user left while the
  link was down: the old session's held join of a room marked leaving is
  dropped (A-M2, a narrow regression of 8e5d3b8b).
- `account unregister` no longer takes a bare stream footer (or a
  WebSocket close) as "account removed" before the server has
  acknowledged the <remove/>: a proxy's or a restart's close in the round
  trip leaves the request waiting, and the dial after it refused with
  SASL not-authorized answers it; the handbook says which ends count
  (A-M3).

Stream
- A stanza over a stream-reader cap (nested past depth 100, over 256
  attributes on a tag, over 65,536 elements or over 1 MiB) no longer ends
  the connection. The reader now skips such a top-level stanza to its foot
  without building it and hands back a flagged stub, which the session
  counts for XEP-0198, acks and drops. Before, the cut connection carried no
  stream error, so the server kept the session, replayed the unacked stanza
  on resume, and the stream died again -- and once resumption lapsed,
  offline storage, MAM, carbons and MUC history brought it back at every
  login: any sender could loop every device of an account for as long as the
  stanza stayed in the archive. The catch-up walks past a stub in the
  archive. A stanza past a hard 16 MiB ceiling, or with a single token over
  1 MiB, still ends the stream, now as its own CLOSED code (oversize, 8),
  and the session does not resume after it, so the server does not replay
  it. A keepalive after a stanza near the byte cap is no longer charged to
  that stanza.

Requests
- A refusal that comes after the call returned (a server's error answer,
  or a failure found once the call's work had started) of a call made with
  a `-command` and no `-onerror` is now an `error <MethodError>` naming
  the module, the method and the account, as a synchronous error is and as
  the register and hats refusals above are; it was dropped or only logged,
  and the caller never heard back. Modules: captcha, microblog, mood,
  status, activity, tune, geoloc, nick, avatar, vcard, clients, meetings,
  blocking, disco, caps, spaces, stickers, stories, search, linkmeta,
  payment, push, mam, roster, account, adhoc, mucsub, pubsub, mtproto,
  omemo, polls, bookmarks, muc, message, file.

Catch-up
- A walk from a send still pending or from before a sleep continues after
  the stored message at or below that moment, not from a time of our
  clock, which a server more than 5 (30) minutes behind filtered short:
  the messages it stamped below were never fetched, and nothing marked
  them. With none stored, the time is put on the server's clock
  (XEP-0202, asked once a session and kept) or taken 2 hours earlier.
- An account with no archive (its disco#info lists none, or the archive
  is refused as service-unavailable or feature-not-implemented) is not
  asked at the catch-up and gets no holes, those of earlier runs taken
  back (`<CatchupDone> -reason no-archive`); paging back to such a hole no
  longer stops the chat there. A room the same.
- A room read from its archive is joined with no history only while it
  says it keeps one (urn:xmpp:mam:2, now remembered with its features);
  otherwise the join asks for the time since its newest stored message.
- Messages that share one archive stamp keep their order when they are
  older than a row already stored at it: an archive stamping milliseconds
  (Openfire's), where a burst the peek page cut shares a stamp, stored
  them upside down below that row; each now goes just above the row before
  it, within a millisecond. And a page paged back into whose rows tie a
  stored row's stamp goes under that row when it is the newer one, not
  above it.

Rooms
- In a room that vouches for no XEP-0421 occupant ids (MongooseIM), a live
  correction, author's retraction or reaction from an occupant is taken by
  its nick, as XEP-0308 §5, XEP-0424 and XEP-0444 have it there: a
  correction or retraction only for a message that came while the same
  occupant was present (a nick that left and came back, or another one,
  may not); history and the archive still cannot say who held a nick, and
  stay dropped. Until now all three were dropped there, and the other
  occupants never saw an edit, a retraction or a reaction.
- A room that said it archives (urn:xmpp:mam:2 in its disco#info, as kept
  from an earlier connection) is joined with no history to replay even
  before anything of it is stored here: the catch-up's first archive page
  brings the same messages. On Prosody, which stamps a join's history to
  the second and its archive to the microsecond, the two together filed
  the newest messages ahead of older ones from the same second, and a read
  point set on another device left those older ones unread.
- `muc affiliation` takes our own change into the room's member list on
  the room's result, not only when the room tells its occupants about it:
  Openfire tells no one when someone outside the room gains or loses an
  affiliation, so a private room's OMEMO readers missed a new member.
- A join asks the room for our reserved nick first (XEP-0045 7.12, disco#info
  node x-roomuser-item), once a session and beside the room's disco#info,
  so it costs the join no round trip. A join the room refuses its nick
  (conflict, or not-acceptable from a room that locks nicks down) goes once
  more under the reserved nick the room named, and is answered with it.
  `muc reserved_nick` still asks on request.

Bookmarks
- A bookmark is the local copy's until the server has answered its write:
  each publish or retract is noted in the store until then, sent again on
  the next stream before its fetch, and the fetch keeps the noted rooms
  as they are here. On a server that refuses publish-options (MongooseIM's
  mod_pubsub_old: four round trips per publish) a disconnect in the middle
  lost the bookmark on the server, and the next stream's fetch then
  dropped the local row too. Private XML (XEP-0048) writes the noted rooms
  with its fetch's write-back. A refusal settles a write, as before; one
  of type wait (the request's own timeout) and an undefined-condition (our
  own answer for a request given up at `account disable`) are tried again.
- A remove of a room whose publish is still under way (MongooseIM's
  four round trips) waits for that publish's answer: sent at once, the
  retract reached the server before the chain's last publish, which put
  the item back, and the next fetch brought the room back too.

Avatars
- An avatar image is fetched once per contact and hash: the same XEP-0084
  metadata told again before the bytes land asks the data node nothing
  more. Prosody notifies a contact's publish twice (to our bare and our
  full JID), and each made its own identical data fetch.

Strangers
- The archive catch-up judges the written-to rule over a page as a whole
  and keeps what it dropped for the rest of the run: a reply above our
  own older message to its sender (a first walk reads newest first) is
  no longer dropped.
- With `messages_from_strangers` at 0, someone this account has written to
  in a one-to-one chat (a message of ours in that chat, sent here or by
  another device of ours) or asked to subscribe to (a roster item at none
  with ask="subscribe") is no stranger: their reply, its correction and a
  call from them are no longer dropped, live or at the catch-up
  (anotherim-js issue 85). Replies older builds dropped are not fetched
  again.

History
- `message delete {acc, chat, ids}` deletes chosen messages, one or any
  number, from this device's history, beside `clear_history`: they leave
  every read, search, media list and preview, the chat's row is
  re-emitted, and message `<Deleted> {acc, jid, ids}` says which rows went
  (a file's folded caption with it). With `preserve_history` on they move
  to the store's archive with their revisions and files; off, they are
  deleted with them (a WebXDC app with its state). A send of ours still on
  its way is cancelled and never sent. Unlike a cleared chat's rows they
  do not come back: their ids are kept (table message_deleted, carried by
  the portable backup, with the body's hash beside an origin-id) and the
  copy a catch-up, a carbon or a room's reflection brings again is dropped
  -- in a one-to-one chat the sender's copy from another resource too,
  when its text is the deleted one's -- as is a late correction, reaction
  or vote naming one. The read watermark is left where it is. Local only,
  nothing is retracted. Limits: the kept ids are never pruned (up to three
  rows a message, until the account goes); turning `preserve_history` off
  later drops a deleted row's archived copy but not the reactions, patches
  and aliases naming it, and a correction of a correction naming only an
  alias is held as a pending patch; a copy carrying a stanza-id a peer
  forged to name a deleted message is dropped as that message.
- Captions are found by their index (chat_message_attached): a chat page
  no longer reads the whole chat once per row to look for them.

OMEMO
- Our own other device is written in OMEMO 2 when a send to a 0.3-only
  peer finds its legacy bundle failed this connection; until now it was
  left out of every such send, and its copy was unreadable.
- A verification taken back (`undecided`) is kept across the trust-list
  compaction, so an own device offline across it cannot bring the older
  `trusted` back onto the node.
- A new-device question already answered on another device of ours is no
  longer asked at a start and then closed by itself (the user,
  2026-11-07: the phone, started cold after the desktop verified a
  contact's new device). `omemo pull -event <NewDevice>` at a start
  answered from the store before the session's read of the account's
  trust list (urn:tacky:omemo-trust:0) brought that decision; a pull
  while that read is out now waits for it (20 s at most), and a device
  whose key comes in after our other device's decision about it is
  decided at once rather than told and then decided.

Calls
- A group-call leg whose participant's OMEMO keys did not come within the
  wait (a loaded server, a long device list) fails with `timeout`, not
  `security-error`: neither side takes it for a seal failure, so it is
  dialled again like a dropped leg (at most three times, each wait twice
  the last) instead of never, and the mesh of a three-party call no longer
  stays one leg short. It never goes out unsealed; a seal that will not
  open, or a device undecided, declined or changed, still fails closed and
  is not redialled.
- A sealed fingerprint our own OMEMO session could not read (a broken or
  missing session, which the decrypt sets healing: `[OMEMO] Could not
  decrypt message`) no longer counts as a seal failure on our side: the
  leg still fails with `security-error`, and we dial it again after the
  redial wait, by when the heal has gone out, instead of leaving the
  participant without a leg for good. A
  seal not for this device, one whose payload fails its tag, an untrusted
  device and every mismatch against what was announced stay seal failures,
  not redialled.

PEP
- `pubsub set_configuration` sends its values alone when the service
  refuses the node's own form back (not-acceptable or bad-request; Openfire
  5.1 over the empty pubsub#collection it offers), as the publish path
  already did: a node's access model could not be changed on Openfire.
- When a server refuses a node's own configuration form sent back with our
  fields in it (Openfire offers pubsub#collection empty and refuses that
  very value), the configuration goes again as our fields alone, which the
  service merges (XEP-0060 8.2.4); a node stuck at another access model
  (an OMEMO bundle locked to whitelist, a vCard4 made public) is reopened.

Registration
- A refusal of `register invite` or `register create_account` (a server
  without XEP-0401's commands answers item-not-found, as Openfire does)
  called with a `-command` and no `-onerror` is now an `error
  <MethodError>`, as a synchronous error of the call is; it was only
  logged, and the caller never heard back. The same for a room's refusal
  of a XEP-0317 hats command (`muc create_hat` and the rest).

Matrix
- `matrix_e2e_enabled` unset is now 0: Matrix end-to-end encryption is
  neither advertised nor registered until a host turns it on as an
  experimental setting; the Matrix gateway ships in 1.3.

Native
- webrtc: attaching a video sender, or switching to or from the screen, on
  a pc whose video sender failed to be made or was taken away by a
  renegotiation no longer crashes the process through a NULL sender, nor
  holds the camera open with nothing sent; it is `error op
  attachVideoSender fatal 0` (C review M1, L4).
- webrtc: a PipeWire screen buffer whose rows are shorter than the frame's
  width, or whose rows run past the chunk or the buffer, is dropped instead
  of read past its end (C review L1).
- tacky::crypto: the OTR and IGE handle tables free through closers of
  their own type, not typed free functions called through a cast (undefined
  behaviour, refused by -fsanitize=function and CFI; C review L3).
- keyring: the "already open by" message reads the holder's stamp the way
  the lock is opened, not following a link (or reparse point) and only from
  a regular file, so it cannot echo a file planted at the lock's name (C
  review L6, AUDIT-2026-10-13).
- tacky::crypto::mtproto: dh_check, dh_keypair, seal and open read their
  integer argument before taking the bytes of the one before it, so one
  value passed as both no longer has its byte array freed under the
  pointer (as omemo.c since d82a60fa; Rust review L2).
- tacky::crypto: a panic tacky-crypto caught, or a NULL it was handed, in
  the OTR and MTProto commands raises `{TACKY tacky::crypto 4 INTERNAL}`
  instead of CRYPTO, so a bug on this side no longer reads as the peer's
  failed proof or a message key mismatch; no randomness says so (Rust
  review L1).
- Docs: the certificate exception is described as what it is since
  1.2.0-rc3, bound to the one leaf the user was shown (tacky_core.h,
  view.rs, transport.rs, tacky/http/README.md, HANDBOOK), not as accepting
  any certificate for its host (Rust review A-L2, B-L5).
- `ring` (RUSTSEC-2025-0007, unmaintained) stays in tacky-core's
  Cargo.lock as rustls-webpki's optional dependency, which nothing enables:
  it is not compiled on any target or feature set; tacky-core/Cargo.toml
  says why (Rust review L3).
- tacky_core.h: the wake may also run on the host's thread inside
  tacky_stream_send and tacky_stream_open, when an element would take the
  unwritten bytes past 8 MiB and so ends the connection, and
  TACKY_STREAM_E_CLOSED lists every call that still answers (release,
  set_max_bytes and finish were missing; Rust review A-L3, A-N4).
- stream: after the host's polite close no ELEMENT or FOOTER follows, as
  tacky_core.h says: what the I/O thread had queued before it took the
  close is dropped, as an impolite close drops it, instead of being parsed
  and delivered in the grace (Rust review A-L4).
- TLS: a platform root store that loaded empty is no longer kept for the
  process: the next connection (the stream, `tacky_net_tls_*`, host-meta)
  reads it again, so a sandbox or a machine given its certificates after
  the first dial, a pinned self-hosted server among them, connects without
  a restart (AUDIT-2026-10-13, Rust review B-L1).
- TLS: a Unicode (U-label) domain is verified as its A-label (IDNA, UTS
  #46): `user@münchen.example` resolved its SRV records and then failed
  every candidate with "bad server name"; the stream, host-meta, a wss
  URL's host and `tacky_net_tls_*` take it now, and a pin or exception
  written for the U-label matches. A refused certificate's report names the
  host as TLS saw it, the A-label (Rust review B-L2).
- `tacky::core::net::tls::socket -proxy P` (the dict
  `net::socket::connect` takes) dials through that SOCKS5 proxy by
  tacky-core's own connect, the host asked of the proxy and never resolved
  here; without it the command was `::socket`, so a host following the
  handbook's `http::register https 443 tacky::core::net::tls::socket` on a
  proxied account reached the server, and the resolver, directly. Such a
  dial blocks until made (30 s at most) and takes no socket option but
  -async (Rust review B-L3).
- tacky::core::stream connect holds every string it takes from inside a
  config value (an override's host and fingerprints, the proxy's host and
  login) until the core has read them, so one Tcl value handed for two keys
  and re-typed by the second cannot free one under the call (C review L2).
- webrtc: letting the shared screen go (the last pc holding it closed or
  moved to the camera) no longer holds every media op while the portal's
  producer stops: its frames are cut off at once and the stop, which can sit
  in a D-Bus call to xdg-desktop-portal for up to 25 s, finishes on a
  thread of its own (C review L5).

Lows of the Tcl review (2026-11-07)
- An autojoin room whose join is already in flight (the fresh stream's
  rejoin after <Left>, a join of the host's) is not joined a second time
  when the session's bookmark fetch lands: the room got two join presences
  after every non-resumed reconnect, and replayed its history twice
  (C-L1).
- A bookmark removed (`bookmarks remove`, the GUI's Leave Room), retracted
  by another device or set to autojoin off while its room's join is still
  in flight leaves the room: the join used to complete into a room the
  user had left, unbookmarked, until the next fresh stream (C-L2).
- A room join the old stream had written and the server had acked, still
  unanswered when a non-resumed reconnect came, is written again on the
  fresh stream (as its join asked it, password and history kept) instead
  of timing out after 60 s as "Room server unreachable"; one written while
  no stream was up goes out once, from the session's queue (C-L3).
- A room's refusal of a nick a later join superseded (join as A, then as
  B, then the 409 for A) no longer fails the join as B and drops the
  room's tracking, which left us in the room as B with its messages
  dropped (C-L4).
- Status codes in an occupant's bodyless groupchat message are no longer
  taken as the room's configuration change (<ConfigChanged>, a disco#info
  asked again, the host told that logging or anonymity changed): only the
  room's own message, from its bare JID, says so (C-L5).
- A roster contact's message carrying muc#user status 101 is no longer
  told as a room affiliation change (<AffiliationChanged>, and as the room
  gone for an outcast): a person is not a room, and the message goes to
  the message module (C-L6).
- Both of our devices answering one call: the one the caller does not take
  ends as other_device ("answered on another device") on the caller's
  retract, or at the setup watch when the caller says nothing, instead of
  a missed call, or a failed one with a session-terminate for a sid the
  caller holds with the other device (C-L7).
- OMEMO: a plain message (no key exchange) whose session's identity is not
  the device row's pin, which a store whose rows disagree can hold, is
  told untrusted with its chain put back, instead of raising on the key
  exchange's saved state and reading as malformed (D-L1).
- OMEMO: a device-list notification from someone with no subscription whom
  this account wrote to (the stranger rule's written-to case since 1.2.0)
  is taken, as their messages are; a new device of theirs was seen only at
  our next send (D-L3).
- A live one-to-one message whose body travels with a receipt or a chat
  marker (a bridge, a client that piggybacks <received/> or <displayed/>)
  is stored as well as taken as the marker: the body was dropped live,
  though the archive's copy of it was kept (B-L1).
- The XEP-0231 thumbnails archived rows name while their chat is quiet are
  held at most 200, the newest kept: a long walk of thumbnailed rows asked
  one BoB fetch per row at once at its settle (L-RVL4).
- Polls: in a room whose poll row has no occupant id the creator is asked
  by nick, which someone else may hold by now; that answer is kept and
  shown but no longer closes the poll for good with its tallies (B-L2).
- An automatic download of an mxc:// url is made only for a Matrix chat's
  sender: an mxc:// share in any other chat had the account's Matrix
  gateway fetch from a homeserver the sender chose; one the user asks for
  still goes (B-L3).
- Session: a stanza routed to the newly bound JID between an RFC 6120 bind
  and XEP-0198's <enabled/> (a message, a roster push, an iq get) is held
  and handed to the host once the stream is ready, uncounted, instead of
  being dropped without a word (A-L1).
- Session: a server that binds and then drops the connection without a
  stream error, again and again, is backed off as one ending each stream
  with the same error: the waits climb the backoff instead of redialling
  every second for ever (A-L3).
- The call tier's throwaway stores (tacky-call-*.aps and their -wal and
  -shm) a crash or a kill left in the cache directory are deleted once the
  next process holds the profile's lock; they could not be read (their key
  died with them) but piled up (E-L1).
- Catch-up: a walk frontier refused as the anchor (stamped above every
  stored row) keeps its origin when the run rewrites it, so the complete
  end still takes back the brackets the walks since the last complete one
  left; they were swept again as stale holes, extra fetches only (L-RVL1).
- A catch-up or a first walk no longer stores an archived message from a
  JID the account blocks (XEP-0191, bare, full or domain): the server
  keeps such messages from us live, but its archive brought back those
  from before the block, stored and alerted on (B-L6).
- A stanza held across a tier switch is reported handled only once the
  adopting client has put it through its handler, so a Durable the adopter
  makes meanwhile no longer acks held stanzas it has not stored yet
  (A-L2).
- The read points the full client hands the call tier as the main tier
  closes include the XEP-0490 items it read and did not apply (a stanza-id
  by a third party, a secret chat's): the call tier took them as new at
  every lock and told a spurious notify <SealedRead> (B-L5).
- Stores: merging two account rows of one JID (an account added under two
  spellings) no longer deletes the dropped account's messages that fall at
  the instant of another message of the kept one: they move a microsecond
  on, and only the same message is kept once (E-L3).
- HANDBOOK: `message history` says a page drawn while a catch-up covers
  the chat may span stretches the walk has yet to fill, to be read again
  at <CatchupDone> (L-RVL3).

Tests
- The rig suites that want one live session of each peer (test_caps2,
  test_jinglefile_s5b, _p2p, _jet2, test_mtproto_direct) sign in accounts
  of their own: on a rig running the whole tree they met a session of
  romeo or juliet an earlier suite left for resumption and failed their
  setups.
- test_mucsub too: its offline subscriber missed a line when the suite
  followed test_groupcall or test_flaky_send on an ejabberd rig.
- test_stickers and test_message's mixed-case case too: on MongooseIM
  they met romeo's sessions and OMEMO devices of earlier suites.
- test_bookmarks too: its sign-out case compares the whole list, and
  romeo's carried the rooms test_flaky_send and test_muc_own_nick left.
- test_ephemeral too, and test_message's forged stanza-id case waits for
  the <New> of its own body.
- The Openfire rig names stka, test_stickers' own account, among its
  admins, as the ejabberd rig does: a catalogue node it owns was not
  listed there.

Interop (the AI runs of 2026-11-07 on Prosody, ejabberd and anotherim-server)
- Jingle file transfer: after the receiver's `<received/>` the sender keeps
  the session for the receiver's `session-terminate`, which it now
  acknowledges (XEP-0166 6.7) instead of refusing it unknown-session, and
  ends it with its own `<success/>` 5 s later when none comes; the host
  hears `done` at the receipt as before.
- Rooms: a relayed invite whose inviter the room names by occupant JID
  (Prosody, XEP-0045 7.8.2) is declined to that occupant JID; its bare JID,
  the room's own, had the decline sent to the room, which told nobody.
  Such an invite's `inviter` reads `""`, as the schema has it for an
  inviter the room hides, not the room's JID.
- Retractions: one its sender may not make (a peer naming our message, our
  other device naming the peer's, an occupant naming another's line) is
  dropped; it was stored as a message showing its fallback body (XEP-0424
  6.1: such a body is never shown).
- Reactions: an error answering our reaction puts our set on the message
  back as it was, with `message <Reactions>` (XEP-0444 3.3), in a
  one-to-one chat, a private message and, through the room's error, a
  room; a newer reaction of ours since stays, and an occupant echoing the
  reaction's id changes nothing.
- Chat markers: XEP-0333's `received` is kept beside XEP-0184's receipt
  (1.0.0 dropped it); features.md says why. No change on the wire.
- Corrections, retractions and reactions naming a one-to-one message by its
  id attribute where its `<origin-id/>` differs (slixmpp's; XEP-0424 5.2
  has a retraction name the id attribute) land on it, live and when they
  come before it; the row keeps that id (`chat_message.wire_id`, added in
  place). Only the origin-id was kept, and such a patch named nothing.

## 1.2.0-rc5 — 2026-11-07

Built on 1.2.0-rc4 (6f79790c), with the same toolchain.

Catch-up
- The catch-up no longer loses messages under clock skew, drops and
  trims: the walk's frontier is written when the run starts and a room's
  start is stored, so a link cut before the peek answers leaves the next
  connect anchored below what was still to read; a room's peek gap is
  judged by the start's id, not by stamps from two clocks; a walk whose
  anchor the archive trimmed reads from the archive's start; a capped
  first walk brackets the chats it did not reach, and a message the
  server held for us gets a hole above it; history sweeps where its rows
  are stored, stops at rows its page did not bring, and opening a chat
  fetches what lies above its top hole. A model-based fuzzer
  (tests/client/catchup_fuzz.tcl: random absences, drops, late answers,
  trims and skew on a virtual clock) checks that no archived message is
  lost; test_catchup_fuzz replays the seeds that lost messages before.
- A message the server held for us that is stored below the gap a capped
  catch-up left keeps its own mark of what follows it, so the next
  connect's walk no longer sweeps that mark away and leaves the messages
  just above it unfetched and unmarked.
- Opening a chat asks the archive for what lies above its newest message
  only when no catch-up covering it runs, once at a time; a room's walk
  from a pending send or a wake is judged by the archive's start, not by
  comparing the server's clock with ours; a stored walk frontier the
  store has no rows for is replaced when the run starts.
- A walk whose archive refuses the id it continues after (item-not-found:
  the room's newest stored message moderated away, or retracted from an
  archive that drops it) goes on after the stored message before it, up
  to twenty tried, the chat's oldest last, rather than reading the whole
  archive from its start (8,780 rows for the user's team@ room). The
  account's walk does the same. ejabberd 26.09 drops a moderated message
  too but answers after its id by its stamp, so it never refused.
- A chat opened while the catch-up runs draws every message stored for it
  at once. The run's first page brackets each chat's rows on it with a
  gap below, and the chat's newest page ended at that gap: after an
  unlock the open chat showed "Loading" over its one newest message, its
  known history gone until the walk had read through (ten seconds on a
  busy account). The page now spans the run's gaps, which the run fills
  behind it; with no run covering the chat the page back fills a gap
  from the archive, as before.

Connect volume
- A reconnect after a short absence costs about the messages it missed: the
  catch-up's first page of the account archive, and of each room's at the
  join, is asked from a little before the newest message stored rather
  than as the archive's newest 250 (or 50) rows whatever the absence, and
  a room whose archive has been read here is joined with no history to
  replay. Five minutes away on a busy account was 1000+ stanzas and 10 MB
  at every connect of every device, the same room pages and the same
  replayed history each time; the gap is closed by the stored id alone,
  so a server clock far off costs a walk, never a message.
- A room's join still unacknowledged when a session ended (`account
  disable`, a phone's lock) is no longer repeated raw by the next fresh
  session beside the join bookmarks makes, which had the room replay its
  history again (20 lines of up to 50 KB at every unlock): the session
  hands such joins to the room module, which drops one for an autojoin
  room or a room it is already in or joining and joins any other through
  `muc join`, history rule included. A leave and the messages are still
  replayed.
- A synced list of the account (trust decisions, encrypted chats, pinned
  chats, tags) that could not be opened when it was read at the connect is
  opened again when our own devices change, not fetched from the server
  again: the trust list alone was 47 KB twice at every connect of a desktop.
  The mute list, pins and drafts do the same (17.5 KB more per connect).
- The OMEMO trust list no longer grows for good: a decision about a device
  on none of its owner's lists goes once those lists are read, unless the
  user verified or refused it, which is kept for ever; at the first connect
  after the upgrade the same goes for JIDs that are no contact, gateway user
  or room member. A list of 200 devices' history with 10 left keeps 39.
- Sticker packs: the account no longer advertises urn:xmpp:stickers:0+notify,
  which had every contact's packs pushed at every sign-in (11 events, 84 KB)
  though none was read. Our own devices still follow each other live through
  an explicit subscription to our own node; a contact's pack is fetched on
  demand, and `stickers fetch_pack` keeps what it read for the session.

Connection
- `account unregister` is answered as success only by the ends a removal
  comes with (the footer, `conflict`, `not-authorized`); any other stream
  error in that round trip (a server's restart, a timeout, a reset, a
  redirect) leaves the request waiting, as a dropped link does, instead
  of disabling an account the server still has.
- A `policy-violation` over the server's own queue to us ("Too many
  unacked stanzas") drops none of our stanzas; the queue is replayed.

Matrix
- tacky-olm moves to vodozemac 0.11.2 (from 0.10.0) for RUSTSEC-2026-0451:
  every Olm ratchet step left the new root and chain key in freed memory.
  The commands and the pickles are unchanged.

Read points
- A chat read on another device while this one heard nothing of it (its
  stream down, the XEP-0490 event lost with the session) is told as
  `notify <SealedRead>` once the main tier closes: the call tier starts
  from the read points the full client knew, so its first fetch of the
  node finds the point moved, where it took the node as it found it and
  the host's "30 new messages" from before the lock stayed and grew (the
  user, 2026-11-06). A point the node gained since a whole fetch counts
  as moved too.

Stores
- The migration of capitalised JIDs no longer fails the open where a
  moved message's new stamp was taken in the old spelling (every later
  open failing the same way); should it fail for any reason, it is
  undone, logged, and the store opens unmigrated for the next open to
  try again. A message's earlier forms go with it when it is moved or
  merged.
- The first open after the upgrade is faster: a store of 200 chats and
  60,000 messages, half the chats in capitals, migrates in 440 ms rather
  than 1,520 ms on a desktop (about 4.5 s rather than 15 s on a phone
  ten times slower), with the same rows.
- A store file that cannot take its prepared name at the start (on
  Windows a file another program holds open) no longer stops the
  backend: the failure is logged, the store opens under its old name
  with its sidecars, and the next start renames it.
- A document an older build exported for an account or chats spelt in
  capitals restores under the prepared JIDs: the store's file, the
  account the API finds, one chat for both spellings, the roster and the
  PEP items.

## 1.2.0-rc4 — 2026-11-06

Built on 1.2.0-rc3 (28ab9df0), with the same toolchain.

Addresses
- Every bare JID argument is normalised on entry (RFC 7622: localpart and
  domain case-insensitive, the resource as given), stored and emitted in
  that one spelling; accounts and chats stored with capitals are migrated
  once, duplicate chats merged; an address `jid valid` refuses (a
  localpart with " & ' : < > or a control character, a part over 1023
  bytes, a control character in the resource) is refused at the API,
  nothing stored under it or sent to it (issue 19).
- For a host: every event carries the normalised `-acc` and chat JIDs
  from the first one after the upgrade, so a host that keyed its state by
  its own spelling sees that one spelling only; `account list` is the
  source of truth. A jid argument may be spelt in any case, replies and
  events use the prepared form. The migration (accounts.db, the account's
  store, its file renamed) runs once at the first open of the store.

Messages
- A message has an id of its own, `Message.id`: opaque, unique within the
  account, given when the row is stored and kept while it lives. Its
  stamp was its only name, and the stamp moves: the store bumps a row a
  microsecond off a taken one, a send of ours takes the server's stamp
  when it is confirmed, a row is relocated to the archive's, and every
  host had to follow `newtimestamp` by hand. A store from before gets an
  id on every row at its first open.
- Every method that names a message takes `-id` (`-message_id` where
  `-id` names something else: `select_action`'s action, `groupcall
  join`'s call; `-reply_to_id` for a send's reply). `-timestamp` is still
  accepted, deprecated, until 1.3; given with `-id` the two must name one
  row. `schedule` keeps its own key.
- Every event that names a row carries its id (`-message_id` on
  `<Expired>`, `<Notify>` and `file <Update>`, whose `id` is another);
  `reply_to_id`, `thread_root_id`, `caption_id` and
  `PinnedMessage.message_id` beside their stamps. `newtimestamp` is
  deprecated.
- Forwarding a forwarded message keeps the original author, chat and
  date, as the first forward did: one `<forwarded/>` names the original's
  author (or the name alone a gateway gave), its stamp and its ids, and the
  stand-in line names them too, not whoever forwarded it last.
- An encrypted picture forwarded into a chat that is not encrypted (a
  plain room, say) comes to the host again as `<Edited>` once its fresh
  url is on the row, as a sent file does: the `<New>` had the share with
  no url yet and the status after it carries none, so the picture could
  not be opened until the chat was read again from the store. The row
  keeps the forward's caption once uploaded instead of the url.

Connection
- A stanza the server ends the stream over (a stream error naming what a
  stanza said: `invalid-from`, `policy-violation`, ...) is not written
  again on every new stream: the element written last before the error
  is taken off stream management's queue and its row fails with the
  condition as `fail_reason` (sm `<Refused>` `-condition`), the rest is
  replayed once. One forged `from` through the XML console made a
  reconnect a second for ever on ejabberd (interop 2026-11-05, RFC 6120).
- The redial backs off across the same stream error: a stream ended with
  the same condition within a minute of its bind counts on from the
  attempts before it, so the waits climb `-backoff` instead of starting
  over at every bind (interop 2026-11-05, RFC 6120 3.3).
- Stream management counts and keeps stanzas only: a console's top-level
  element of another kind is written, not counted toward `h` and not
  replayed (interop 2026-11-05, XEP-0198).
- `account unregister` (XEP-0077 3.2) answers on ejabberd. Its result
  comes from the session's own full JID, which the iq matcher dropped, and
  the stream error that follows, `<conflict/>` "User removed", was read as
  a resource conflict: the account minted a resource, redialled and looped
  on not-authorized, and the request timed out unanswered. An answer from
  this session's full JID is now the server's (only the server can write
  it); the server ending the stream while the removal is out (a stream
  error or its footer) is success too, as 3.2 says a server SHOULD; the
  account is then disabled and dials no more; and the `<remove/>` goes
  with no `to` (interop 2026-11-05).
- SCRAM over a WebSocket (RFC 7395) offered no -PLUS says gs2 `n`, no
  longer `y`: that TLS is the HTTP server's, and the XMPP server behind it
  is handed no binding, so `y` claimed a downgrade that was none, and
  ejabberd (anotherim-server with it) refused every sign-in over wss://
  with "Invalid channel binding". A TCP stream that could bind and is
  offered no -PLUS still says `y` (RFC 5802 §6) (interop 2026-11-05).
- XEP-0440 rules 4 and 5 over SASL2: a server offering SCRAM-*-PLUS with no
  `<sasl-channel-binding/>`, or naming channel-binding types with no -PLUS
  mechanism, gets no `<authenticate/>`; the dial ends in an auth error naming
  the rule, without a redial, whatever credential is held. Both are a list
  edited on the way or a broken server; until now the first was bound to
  the exporter and the second answered with gs2 `y`. RFC 6120 SASL, a
  stream in the clear and the browser's wss:// are unchanged (interop
  2026-11-05).
- The installation settings `happy_eyeballs` (XEP-0495) and `iap`
  (XEP-0509) reach the connection: they were read through an object that
  has no settings, so `1` was never passed and every dial went as with
  `0`. Both are read again at every `account enable` and handed to the
  clients already built when either changes, so a setting changed while an
  account is enabled counts from its next connect (interop 2026-11-05).
- XEP-0478: a result over the server's `<max-bytes/>` (a disco#info answer
  to a server advertising a small limit) is answered `policy-violation`
  with its size instead of being dropped, so the requester is told rather
  than left to time out; a stanza refused over the limit is named by tag,
  type and id in the refusal's words (interop 2026-11-05).
- A SASL2 + Bind 2 session keeps what the server offered before
  authentication, since nothing restarts the stream: roster versioning and
  pre-approval, which ejabberd and anotherim-server advertise only there,
  are in `conn features` and `conn <Features>` from the ready on, and the
  server's own features after the bind (Prosody's right behind the
  `<success/>`) replace the inline list as they come, with `conn
  <Features>` said again (interop 2026-11-05, RFC 6121, XEP-0386).
- Roster versioning on Bind 2: every roster get of such a session carries
  `ver`, `""` on a fresh store and the last push's version after, where
  none did on Prosody, ejabberd or anotherim-server; `roster preapprove`
  works where the server advertised pre-approval (interop 2026-11-05,
  XEP-0237, RFC 6121 2.6 and 3.4).
- A gateway just registered with, or an inviter whose invitation was
  accepted, is approved when its subscribe arrives, never through the
  server's pre-approval, now that a Bind 2 session sees pre-approval
  advertised: a gateway's subscribe beats it, and ejabberd 26.09 then
  leaves the gateway at `to` (interop 2026-11-05, RFC 6121 3.4).
  `roster preapprove` still uses it where advertised.

vCard and backup
- No echo of a converted vCard4 item (interop 2026-11-05, XEP-0054 on
  Prosody): after `set_fields`, `set_name` or `set_nick`, a vCard4 item
  that already holds the change, as one a server converted from our
  vcard-temp and announced to us does, is not published back. Our vCard4
  publishes go out one at a time, each built from the card as held when it
  leaves: a mirror refused with precondition-not-met and sent again after
  its node was configured no longer lands after the next change and puts
  the nameless card back over the named one.
- XEP-0227 (interop 2026-11-05, on anotherim-server, ejabberd and
  Prosody): our vcard-temp is exported as the `<vCard xmlns='vcard-temp'/>`
  child of `<user/>` (§4.7), no longer as a PEP node named `vcard-temp`
  that a server importing the file would have created open to everyone,
  and an import reads that child back (a photo past the element bound
  read past, not a failed restore). The vCard4 node is configured at the
  profile's access, presence for contacts and open for public, instead of
  open whatever it was; every node but bookmarks (whitelist) at presence,
  the server's default it was published at.

Wire
- A forward's inner `<message/>` carries `xmlns='jabber:client'`
  (XEP-0297 §3.2); without it the stanza was in `urn:xmpp:forward:0`, and
  slixmpp, Conversations and Gajim found no message in it. Read either
  way, as before (interop 2026-11-05).
- `file slot` and `message upload_slot` refuse a size of 0 with
  `file is empty` before any `<request/>`, as `send_file` and
  `file upload` refuse an empty file (XEP-0363); `upload_slot` under
  OMEMO no longer asks a 16-byte slot for the tag alone (interop
  2026-11-05).
- A peer can no longer choose the stanza-id of its message (XEP-0359):
  of two stanza-ids by our account the last, the server's own, is taken
  (Prosody delivers a sender's forged one ahead of it; logged); a live
  1:1 message naming the stanza-id of another stored message is stored
  as new without it instead of dropped as that message's copy; and the
  archive's result id replaces a different one a row took from its live
  copy, or moves off a row of another message that held it, at catch-up
  (interop 2026-11-05).

Rooms
- Our other device in a room under a nick of its own (the user renamed it
  there) is us here too: its messages are outgoing, never unread, never an
  alert. Until the room's disco#info answers (late, or an error) the
  occupant id on our own self-presence vouches for the room's XEP-0421 ids,
  so a join's history no longer falls back to the nick alone; and live, an
  occupant whose real JID the room shows as ours is ours where no id
  decides.
- A nick changed through a room's bookmark on another device of ours
  (`bookmarks nick`) follows here: the bookmark's notification, or the
  session's fetch when the notification was missed, renames us in the room
  (XEP-0045 §7.6); a room we are not in is joined under it as before.

Presence
- Our own presence is kept in accounts.db too, so the call tier (the
  session a locked phone or a sleeping desktop keeps up for its calls)
  says the show, status and priority the user set instead of a plain
  available: an away chosen here turned online at each bind of the
  call tier, and at the idle time the locked page sends. A show set in
  the call tier is the next full client's; a status following the mood
  goes out as the full tier last sent it.

Catch-up
- A start on ejabberd no longer reads the account's synced nodes twice.
  The pass that seals them again for a new device of ours took
  ejabberd's item-not-found (its `<text/>` written first) for a failure,
  never kept the devices it covered, and so ran at every start, 0.5 to
  5 s after `<Ready>`: 20 gets of urn:tacky nodes and 142 KB of answers
  per start with a 47 KB trust list, now 9 and 71 KB. The archive's peek
  was, and stays, written ahead of all of them.

Matrix
- `urn:tacky:matrix-secrets:0` and `urn:tacky:matrix-verified:0` are read
  only when the account speaks Matrix: a gateway registered with or found
  to speak the protocol, or Matrix keys kept. An account without one asks
  nothing of nodes it never had; one that finds a gateway reads them then.

Startup
- The call tier's throwaway store is made in the cache directory
  (`-cache-dir`) rather than the system's temporary directory: an Android
  app has no TMPDIR, and where Tcl's fallback was not the app's to write
  every start of a split store failed its first unlock with "can't create
  temporary file: permission denied", the store opening only at the
  fingerprint's promotion.

Certificates
- A certificate pinned with `trust_certificate` (or accepted with
  `ignore_certificate_errors`) holds after a restart: the client a start,
  an unlock or the call tier builds for the account dials with the
  account's answers, where until now only an `enable` or an answer handed
  them over, and the next process refused the pinned certificate as
  `UnknownIssuer` and retried every five seconds while `certificates`
  still listed the pin.

## 1.2.0-rc3 — 2026-11-05

Built on 1.2.0-rc2 (fe57dd98), with the same toolchain.

Catch-up
- Peek, then walk: at every `<Ready>` and `<Resumed>` the account's
  archive is read newest page first (250, and up to two pages more while
  a page holds only our own devices' rows), filed and told at once, then
  walked forward from the anchor in order as before. On a day's backlog of
  the user's mix the newest message from a peer draws in 188 ms after one
  archive answer, against 3.7 s after 23 pages; the account's
  `<CatchupDone>` stays where the walk ends.
- An OMEMO message the peek cannot open out of order is stored as a
  placeholder (`Message.unreadable` `sealed`) and opened in place
  (`<Edited>`) when the walk reaches it in order; it counts and alerts
  then, once. The ratchet is asked what an unwrap would cost before any
  key is derived, so reading ahead never spends the keys of the messages
  still to come.
- Holes go below the peek's rows where the archive is unknown, so paging
  back fills before the walk arrives; a complete walk takes them back. The
  walk's frontier is stored with the page it follows (one commit), so a
  drop, a kill or a restart mid-walk continues where it stopped.
- Rooms: a joined room's newest page is read at the join and drawn under
  the same rule; its walk waits in line behind the account's instead of
  starting beside it, and keeps its own frontier across drops.
- Quiet while syncing: markers, XEP-0490 publishes, vCard, disco, poll,
  gateway, thumbnail and group-call liveness asks that an archived row
  sets off wait for the walk's settle and go once. A host's
  `mark_displayed` still goes at once.
- A row stored already is a duplicate by its archive id, told before its
  payload is read.
- An OMEMO heartbeat is no longer stored in the archive (1202 → 2 a day
  on the measured backlog); the answer to a key exchange still is.

Calls
- `calls_from_strangers` drops a stranger's call before any answer;
  nothing tells them the device is online (issue 15). The installation
  setting (`0` or `1`) is the stranger rule for a call propose alone, so
  a host can let strangers write but not ring; unset, it follows
  `messages_from_strangers`, as every call did before. At 0 no
  `<ringing/>`, `<reject/>`, `<Incoming>` or call record, only message
  `<Blocked>` with reason `stranger`.

Call tier / notices
- At each `<Ready>` the call tier asks where the chats were read
  (XEP-0490) and tells notify `<SealedRead>` for a chat read elsewhere
  while it had no session, so a room read on the desktop withdraws the
  locked phone's notice.
- A correction, a retraction, a reaction or a room's history sent again
  at a join is no new message for notify `<Sealed>`.

Certificates
- An "ignore for seven days" exception is bound to the certificate the
  user was shown; another one on that host is refused and reported as
  changed before any authentication starts (issue 16).
  `ignore_certificate_errors` takes the fingerprint of the last
  `<CertificateUntrusted>` for the host (an error when there was none),
  `changed`/`previous_sha256` cover a live exception as they cover a pin,
  and `CertificateTrust.ignore_sha256` names the certificate. An exception
  stored by an older build names none and is read as ended: the next
  connect asks again. C ABI: `tacky_trust_override_t` gains
  `ignore_sha256_hex` (connect's `ignore_sha256`, tls `-ignore-sha256`).
  `ignore_certificate_errors` (account and setting) takes an optional
  `sha256`, the event's: a dialog answered after another certificate was
  refused on the host is an error instead of an exception for one the
  user never saw. A certificate refused again after another is reported
  again, so the last event is always the one an answer binds to;
  `untrust_certificate` and account removal forget the refusals shown.

Disappearing messages
- A message's timer travels inside the OMEMO 2 envelope, so the server
  no longer sees it on a message; OMEMO 0.3 and clear chats carry it
  beside the message as before (issue 17). The timer's negotiation
  (`set_timer`) still goes in the clear: sealed, it is an empty message
  to every reader before this one, and a room admin's change would be
  lost there. A sealed negotiation from a peer is read, so sealing it
  can follow once readers are out there.

Link previews
- No page is fetched for a send that cannot carry the preview, OMEMO 0.3
  above all (issue 18): under OMEMO a send fetches its link only when its
  recipients would get an OMEMO 2 envelope, and not while the chat's keys
  are still to come.

Internals
- omemo: our own devices are written in the profile the peers' devices
  take where they are listed under it, so a message to an OMEMO 0.3 peer
  is one element, not two.
- messagestore: a room's pending invite reads the account's invites, not
  the chat's every row.

Tests
- The catch-up against a real archive on both rigs:
  test_catchup_history.tcl (history whole, in order, once, across drops,
  resumes and restarts) and test_catchup_rooms.tcl (five rooms beside a
  1:1 backlog); twelve catch-up accounts on the rigs.
- bench_catchup measures when the newest peer row and an open chat draw,
  and what the archive holds.
- Issues 15 to 18: unit cases each; on the ejabberd rig a message's
  disappearing timer sealed under OMEMO 2 and its negotiation in the
  clear.

## 1.2.0-rc2 — 2026-11-04

Built on 1.2.0-rc1 (9c847b7c), with the same toolchain.

OMEMO
- A room send leaves out a member with no usable key and goes to the
  others (issue 12; the rule since 1.1.19, now pinned case by case): under
  blind trust a member whose keys were never verified nor refused is
  encrypted to; a refused, changed or (blind trust off) undecided key is
  skipped, and so is an undecided device of a member who verified another.
  The send fails only when no other member is reached.
- `OmemoRoomStatus.unreachable_sent` (bool): true when the members in
  `unreachable` were left out of a send that went to the others, false
  when they stopped it. A host can now tell "not delivered to" from
  "not sent" without the event.

Chat list / messages
- A read or displayed mark on a captioned picture re-emits its chat row
  (issue 14): the picture and its folded caption are one row, and the
  list showed delivered until it was reloaded. No schema or wire change.

Internals
- bus: unsubscribe touches only the tag's own events.
- storage: a transient store skips the fsync.

Tests
- Issue 13 as reported: a comment then three forwards into an OMEMO room
  leave in order (fixed since 1.1.19).
- Issue 12's room send rule, one unit case per rule, and an integration
  case with a member without OMEMO on a real server.
- Faster suites: cheap Argon2 for the Tcl suites (tacky-keyring's
  `test-kdf` feature, refused in release), OTR DSA keys from a pool, the
  native media backend worked out once per suite, in-process peers do not
  wait out the close.
- The storage suite wants a transient store at synchronous OFF and a
  file-backed one at FULL, as the fsync skip has it.

## 1.2.0-rc1 — 2026-11-04

Built on 1.2.0-beta5 (d2df40f2), with the same toolchain. The first release
candidate of 1.2: no change since 1.2.0-beta5; what 1.2 brings is in the
beta sections below.

## 1.2.0-beta5 — 2026-11-04

Built on 1.2.0-beta4 (9309bf43), with the same toolchain.

Chat list
- A chat row says whether its contact is a bot: `ChatEntry.bot` is 1 when
  the contact's devices or a disco#info answer of theirs have the identity
  client/bot (any server's bot, a gateway's among them). Never for a room,
  a room PM or a secret chat.
- A room row says whether the room is a broadcast channel:
  `ChatEntry.channel` is 1 when the room's disco#info carries the
  `urn:tacky:room:1` form with `kind` channel. A plain room, a group, a
  supergroup and a forum are not channels.
- Both are kept in the account's store, so they hold across restarts
  before any answer comes; a later answer that says otherwise changes them,
  and a change re-emits the row so the host can re-filter. With `kind`, a
  host can offer People, Bots, Groups and Channels folders, so a "people"
  folder no longer lists bots.

Tags
- Two more filter keys, `bot` and `channel` (0 or 1), selectors beside
  `kind`: People {kind chat, bot 0}, Bots {kind chat, bot 1}, Groups
  {kind muc, channel 0}, Channels {kind muc, channel 1}. `tags set` takes
  them as booleans; a chosen chat is still shown whatever they say. An
  older version ignores them. The built-in tags are unchanged.

Wire
- A room's disco#info is read for the gateway's second XEP-0128 form,
  FORM_TYPE `urn:tacky:room:1`; only its `kind` is kept, for joined and
  subscribed (MUC/Sub) rooms alike.
- The synced tags list carries `<bot/>` and `<channel/>` beside `<kind/>`.

## 1.2.0-beta4 — 2026-11-04

Built on 1.2.0-beta3 (2b531cc6), with the same toolchain.

Calls
- Video joins a running audio call: `calls set_video -on 1` on the webrtc
  backend (desktop and Android) adds the camera, and the page (remote
  backend) adds video by a new offer of its own; `<Renegotiated>` says how it
  ended, and a refused add leaves the call going on as audio.
- The peer's video added to our call is accepted with our camera off (we
  send `<mute/>` for it, as Conversations does); `set_video -on 1` turns the
  camera on. When no video is left, `<VideoEnded>`.
- Screen share on desktop Linux: `calls set_video -on 1 -source screen`
  captures the screen through the desktop portal and PipeWire, loaded at run
  time (no new link dependency); `-source camera` goes back. `calls status`
  has a `screen` field (1 where a screen can be captured; 0 on Android,
  Windows and macOS so far). A screen that ends by itself mutes our video and
  reports `<ScreenShare>` enabled 0 with a `<Warning>`. Going back with the
  camera off (`set_video -on 0 -source camera`) lets the screen go, so the
  portal session and the system's "sharing" indicator end with it.
- `set_screen_share` marks the added content as a screen (slides), and a
  peer's content-add that carries slides is reported as `<ScreenShare>`.
- Media ABI 1.4: the capabilities `renegotiate` and `screenCapture`, and
  the video device "screen"; a removed or refused video releases its camera
  and streams.

Wire
- Jingle content-add, content-accept, content-reject and content-remove for
  video in a running call; a new content's transport takes the session's
  verified fingerprint, and the stanzas are sealed as the descriptions are.
  One renegotiation runs at a time; a crossing content-add is refused.

## 1.2.0-beta3 — 2026-11-03

Built on 1.2.0-beta2 (2f42a2f2), with the same toolchain.

Connection
- A phone's lock and unlock keep the account's XMPP stream: the call tier
  and the full client hand it over, so there is no fresh bind, no presence
  flood and no presence of ours the contacts see; the contacts' presences
  are replayed, and they show online the moment the unlock is done.
- A fresh bind sends its initial presence after the roster, carbons and the
  archive catch-up only (3 requests before it, about 35 until now); the
  other modules' requests follow it.
- Each entity's disco#info is asked once a session and its answer shared
  between modules (`disco ask`).
- Fewer requests at every connect: an OMEMO device whose bundle was refused
  is not fetched again for 7 days (a send still fetches it), a room without
  an avatar is not asked for one at each join, an unchanged push target is
  not enabled twice, a gateway's registration asked by several callers is
  one request, and our vCard photo's hash outlives a client rebuild, so the
  bind presence is not sent twice. A quieter log.
- A liveness probe is answered only by what was read after it, so a dead
  socket's backlog no longer keeps the session "connected"; an offline hold
  with a resume id redials at 5, 10 and 20 s and then each minute, inside
  the server's resumption window.

Call tier
- The call tier asks for XEP-0490 events, so a room read on another device
  withdraws the locked phone's notice of that room (notify <SealedRead>).

Rooms
- muc keeps a room's member list and privacy (OMEMO reads them from it),
  and a member list reply from an earlier join is no longer taken.

Wire
- XEP-0372 mention URIs are RFC 5122 on the wire (the localpart and
  resource percent-encoded) and read as such; hosts still see and pass
  `xmpp:` and the plain JID. A client on an older libtacky stops matching an
  encoded mention of a nick with a space or another escaped character.

## 1.2.0-beta2 — 2026-11-02

Built on 1.2.0-beta1 (a0e177f2), with the same toolchain.

Fixes
- A bodiless message under a XEP-0466 timer that shares a file (the
  announcement of an album in anotherim-desktop's form, which carries the
  chat's timer like every send under one) is that share again, not an
  implicit timer negotiation: it was dropped, and the album's sources and
  caption had nothing to attach to (the caption a text row of its own).

## 1.2.0-beta1 — 2026-11-02

Built on 1.1.21 (84cbed8b).
Built with Rust 1.99.1 (the crates' rust-version 1.91), emsdk 6.0.13 for the
wasm build, Tcl 9.0 and SQLCipher 4.14.0.

Secret chats
- OTR stanzas carry `urn:tacky:push-hint:0` `<no-push kind='otr'/>`, so no
  push service learns when a secret chat talks; OtrState gains `smp` and
  `smp_question`, ChatEntry `otr_fingerprint_changed`.
- MTProto secret chats directly between two XMPP devices, experimental
  (`urn:tacky:mtproto-direct:0`): `mtproto start` on an ordinary contact,
  `mtproto devices`, `mtproto verify`; ChatEntry `mtproto_direct`,
  `mtproto_direct_capable`, `mtproto_device`, `mtproto_verified`.
- A direct MTProto chat carries files, stickers and GIFs (AES-256-IGE
  ciphertext on the sender's XEP-0363 service, the media sealed as
  Telegram's apps do); its row is MOSTLY.
- Signal E2E through a gateway: the design and the module's API stubs; the
  session layer is not in this release (`urn:tacky:signal-e2e:0`,
  docs/protocol/signal-e2e-0.md; WIP).
- docs/proposals/relayed-e2e.md: the structural split of the relayed
  end-to-end layers assessed, not started.
- OTR is announced: `urn:tacky:otr:0` in disco#info and caps while
  otr_enabled is on (docs/protocol/otr-0.md). ChatEntry `otr_capable` (a
  device online announces it) and `otr_tagged` (a message of theirs carried
  OTR's v3 whitespace tag, remembered); `otr start` with a bare JID asks a
  device that announces OTR first.

Tags
- TagFilter `chats` (always shown) and `exclude` (never shown), and the
  custom tags' order (`tags order`), for a folder editor.

Groups served by a gateway
- OMEMO is impossible in a gateway's room, and a room's first send waits
  until its service has said whether it is a gateway.
- A room error naming one of our messages fails that row.
- A reply to one of our messages counts as a mention.
- A room that answers `<gone/>` is tried once and not rejoined.
- Mention offsets count code points beyond the BMP.
- `muc` never takes a gateway's conference service as the MUC service.
- `muc search -jid ROOM -text T`: a room's members found by name
  (XEP-0055 at the room's JID, MucFound).

OMEMO and media
- OMEMO 2: an envelope's XEP-0420 `<time/>` more than a day after the
  stanza's time, or more than 30 days before a stamp the server vouches
  for, is refused as the `sce` placeholder (`tacky::xmpp::sce::unwrap`
  takes `-behind`).
- XEP-0448: an aes-128-gcm source (16-byte key, 12-byte iv) is read beside
  aes-256-gcm; aes-256-cbc-pkcs7 is still not read.
- XEP-0454: a kept file's new url becomes an `aesgcm://` link only when it
  is https, as an upload slot's already did.
- XEP-0128 / XEP-0232: the installation setting `software_info_public` (0 by
  default) puts a software information form (software and version, never the
  OS) in every account's disco#info, hashed into the caps ver; the disco
  module gains `disco remove form`.
- The walk that brings the cached OMEMO files in line with
  `keep_attachments_decrypted` tells its progress (`file <Sweep>`: mode,
  done, total), and an unsealing walk a restart cut short walks again at
  the account's next start; a key row whose file is gone is dropped by it.
- XEP-0453: schema/tacky.doap names every XEP's version (its row's, else
  tools/xep-versions.tsv, refreshed from xmpp.org's xeplist.xml by
  `tools/doap.py --refresh`) and the README's release.
- Feature table: XEP-0384, XEP-0420, XEP-0454, XEP-0128 and XEP-0453 MOSTLY;
  XEP-0232 new (WIP); XEP-0448 stays WIP.

Matrix (through a gateway that speaks `urn:tacky:matrix-e2e:0`)
- End-to-end encryption on the device: the crate `tacky-olm` (vodozemac's
  Olm, Megolm, SAS and Ed25519 behind a C ABI) bound as `tacky::olm`, the
  protocol package `tacky::xmpp::matrix` and the module `matrix`: DMs and
  rooms in Megolm (send, reply, edit, retract), placeholders decrypted in
  place when a key comes, key requests between our verified devices,
  cross-signing with the seeds synced sealed, SAS emoji verification.
  `matrix state`, `set_encrypted`, `members`, `devices`, `trust`,
  `verify_user`, `sas_*`, `own_keys`, `reset_cross_signing`,
  `request_keys`, `pull`; ChatEntry `matrix`; Message.encryption `matrix`,
  `unreadable` `matrix_key`; settings `matrix_e2e_enabled`,
  `matrix_encrypt_dms`. Not in the browser build.
- Reactions in encrypted Matrix chats (`m.reaction` inside Megolm both
  ways, taken back by redaction), no longer refused.
- Files in encrypted Matrix chats as Matrix's EncryptedFile, thumbnails
  and albums too, kept at rest as the attachment mode says.
- 1:1 calls with a Matrix user over the Matrix VoIP events (WIP).
- The module asks disco#info only of transports we are registered with.

- Group calls on the datachannel backend send the camera to every participant: rtc-mv shares one capture of a camera among every sender on it (a V4L2 device takes one streaming owner, so the camera reached the first leg only), and libtackymedia declares `sharedCapture`.
- XEP-0166 for file transfers: a `session-info` with a payload a transfer does not know is refused `unsupported-info` (an empty one, a ping, acked); a responder's `transport-replace` crossing the initiator's own is refused `tie-break`, the initiator's staying in charge. The XEP-0166 row is MOSTLY.
- Calls and group calls checked against Dino's, Movim's and Conversations' sources (unit tests in Dino's and Movim's wire shapes; tests/interop/calls.md says what was checked and how to run a live call); the gap found: a peer's `content-add` (how Dino and Conversations add video to an audio call) is still rejected.

Rooms
- XEP-0317 Hats MOSTLY: occupants' hats read from presence
  (`Occupant.hats`), the room's hat commands.
- XEP-0401 ad-hoc account invitations MOSTLY: `register invite` runs the
  server's `urn:xmpp:invite#invite` command and answers its XEP-0445 link.
- XEP-0452 MUC mention notifications MOSTLY: a room's forwarded mention is
  told as `message <Mentioned>`.
- XEP-0463 affiliations versioning WIP: a room that offers it is
  remembered with its version and list, and later joins ask for the diff.
- XEP-0488 token invites WIP: `muc create_invite_link`, join by link.
- XEP-0503 server-side spaces WIP: spaces as pubsub nodes on the account's
  server, a room's space on its chat-list row (`ChatEntry.space`).

Apps, payments and meetings
- XEP-0491 WebXDC (WIP): `webxdc send_app` sends a .xdc under a fresh
  thread (the app_id); a received app's row has `media` `webxdc` beside
  `file`; state updates are sent (`send_update`, now with `info`,
  `document` and `summary`), filed per instance and told as
  `webxdc <Update>` (WebxdcUpdate gains `info`, `document`, `summary`,
  `timestamp`, `is_own`); realtime data is sent (`send_realtime`) and told
  live as `<Realtime>`. `message media -kind webxdc`.
- XEP-0518 Payment Required (WIP), as the payer: a refusal with an invoice
  is held and told as `payment <InvoiceRequired>` (a message row fails
  `payment-required`); `pay` retries the refused stanza with the proof,
  `get_invoice` asks ahead; `<PaymentPending>` and `<Receipt>`;
  `urn:xmpp:payment:0` is advertised.
- XEP-0483 HTTP Online Meetings (WIP): `meetings services` and `create`
  ask the server for a meeting link; `invite`, `accept`, `reject`, `leave`
  and `retract` send XEP-0482 invitations and answers; `<Invited>`,
  `<Answered>` and `<Retracted>`; a meeting invitation's OOB link is no
  file attachment; `urn:xmpp:http:online-meetings:invite:0` is advertised.
- XEP-0507 Jingle Content Category (WIP): `calls set_screen_share` marks
  the video slides or speaker in a description-info and tells
  `<ScreenShare>`; the peer's categories are `CallRow.category`.
- XEP-0298 Coin (WIP), as a participant: a mixing peer's focus element and
  its RFC 4575 documents, merged by version, are `calls conference_info`
  and `<ConferenceInfo>`; `urn:xmpp:coin:1` is advertised.

Social
- XEP-0060 MOSTLY: the generic pubsub client, the new module `pubsub` on
  any service or our own PEP (subscribe, unsubscribe, subscriptions, create,
  delete, purge, items with XEP-0059 pages, publish with publish-options,
  retract, configuration and affiliations); subscriptions kept in the store.
- XEP-0277 microblogging WIP, as XEP-0472's microblog profile: posts as
  Atom entries edited in place and retracted with their comments node,
  comments, `<Post>`/`<Retracted>`; XEP-0472 (any feed, the social feed
  feature advertised) and XEP-0470 attachments (`microblog react`) new as
  WIP.
- XEP-0501 stories WIP: `stories publish` uploads and publishes, retracts
  at expiry (kept across restarts), `delete`, `list`, `mark_viewed`.

Connection and trust
- XEP-0390 Entity Capabilities 2.0 spoken beside XEP-0115: our sha-256 and sha3-256 hash set in presence, its hash nodes answered, peers' sets read first, verified and cached (`our_caps.hashes` in `account server_info`).
- XEP-0495 Happy Eyeballs: with the setting `happy_eyeballs` "1" the targets of each SRV priority are resolved and raced together (RFC 8305 order and delays) before the next priority; `tacky_stream_config_t` gains `happy_eyeballs` at its end (the struct grows from 168 to 176 bytes).
- XEP-0509 Initial Authentication Pipelining: with the setting `iap` "1" a redial sends its SASL2 authentication with the stream open where an earlier stream advertised a config version, and authenticates again on a mismatch.
- XEP-0450 Automatic Trust Management over XEP-0434 trust messages (per account, off by default): `omemo set_auto_trust`, `auto_trust`, `trust_uri`, `apply_trust_uri` and `<TrustSynced>` are no longer stubs; trust messages are sent on a manual verification and applied from authenticated devices.
- XEP-0147: `account parse_uri` reads every query type of the registry (message, join, invite, subscribe, command, disco, pubsub, trust-message and the rest) with its registered keys in the new XmppLink `params`.
- XEP-0156: the JSON host-meta (`/.well-known/host-meta.json`) is asked, native and in the browser, when the XML one is not there or names no wss:// endpoint.

Polls
- ProcessOne's polls (`urn:fluux:poll:0`, Fluux Messenger's proto-XEP,
  docs/protocol/poll-fluux-0.md) are libtacky's poll protocol and
  `urn:tacky:poll:0` is gone: `polls send`, `vote` (the voter's XEP-0444
  reactions on the poll), `close` (`<poll-closed/>` with the tally, checked
  against its poll on receipt), `results` (the `<poll-results/>` IQ);
  Poll gains `allow_multiple`, `hide_results`, `deadline`, `verified` and
  options with counts and voters. Rooms, and 1:1 chats as an extension;
  1.1.x votes are not carried over (see Review). The poll protocol's
  votes and closes no longer carry `urn:tacky:push-hint:0`.

Accounts
- The installation-wide offline mode is gone: the `offline` setting is no
  longer read, and `account disable` is the offline mode, per account; it
  disables the account's declared push targets on the server (XEP-0357)
  before the stream closes.
- `setting get_many -keys {..}`: several settings in one request, a map of
  each key to what `setting get` answers for it, for a host that reads
  dozens at start.

Review
- The release's review round fixed, in Matrix's end-to-end encryption, two
  Critical and five High findings: a user's verified state without a master
  key, an encrypted chat falling back to the clear, the sender, replay and
  routing checks, placeholders, plain call events in an encrypted DM, the
  SAS key binding, and the deletion of an Olm session by a forged message.
- OTR: the SMP flood is bounded, and a chat whose peer's fingerprint
  changed is held; while the main tier is locked an OTR message's sealed
  notice is of kind `secret`.
- XEP-0450: trust messages go to authenticated devices only.
- Microblog retractions and comments check their nodes; WebXDC updates are
  refused in encrypted chats.
- An OMEMO message is resent after a restart; a room's error is laid to the
  right message; push targets are disabled and enabled again with the
  account; a payment is no longer armed by a chat state; the scheduler's
  results are handled; the camera share's races are closed.
- With polls Fluux-only, 1.1.x poll votes (`poll_vote`) are dropped when a
  store opens.
- Happy Eyeballs' race checks the TLS name of the domain on every target,
  and a host-meta's WebSocket endpoint on another host is refused.

Performance (measured at user scale)
- A day's catch-up (15 pages of 250 on a keyed 60k store) 3237 -> 2788 ms,
  its SQL halved (408 -> 192 ms): every store keeps 100 prepared
  statements, the sqlite3 package's default was 10.
- `chatlist get` over 60 chats on a 60k store 25.8 -> 8.9 ms warm, 30.5 ->
  14.2 ms cold: unread rows counted by a seek per chat, each installation
  setting read once per list.
- The stream reader on big WebSocket reads 439 -> 39 µs a 7.6 KB stanza
  (the input was drained per parser event); JSON to the host about 30 %
  faster; Matrix keys queries faster.
- `setting get_many` answers several settings in one request (the
  sixty settings a host reads at start: 740 -> 169 µs in the backend).
- The backend's start 331 -> 302 ms; the browser build's file system 2.58
  -> 1.84 MB gzipped (every single-byte encoding kept).

Link previews
- A page declaring its charset by its IANA name (windows-1251, iso-8859-2,
  KOI8-R, Shift_JIS, EUC-JP and the like) is read in that charset on every
  platform instead of as UTF-8.

Rust
- The build image's Rust is 1.99.1 from rustup (rustup-init 1.29.2, pinned
  by checksum; it was Debian's 1.85), with the llvm-tools coverage-rust now
  takes; the Windows image moves from 1.98.1 to 1.99.1. The same toolchain,
  with the wasm32-unknown-emscripten std, builds the wasm floor: Debian
  trixie's emscripten 3.1.69 (binaryen 120), which linked only a Rust up to
  1.85.1 there (a second toolchain until now), gives way to emsdk 6.0.13
  (LLVM, binaryen 133 and emcc pinned by the emsdk tag and its commit
  35659964), its cache complete with the zlib port and writable, so
  docker/in-image.sh seeds no copy of it any more; clang-19, which came in
  with Debian's emscripten, is installed by name for the fuzz targets. The
  wasm crates link there with -C panic=abort, as in the app's web image
  since 2026-11-02.
- The crates' `rust-version` is 1.91 (it was 1.85, for that 1.85.1 worker
  toolchain): one floor for libtacky and the app, which declares 1.91 too,
  above the 1.88 the tests already needed (time and rcgen). With it
  tacky-core's lock moves from icu 2.1 to icu 2.4 (icu_collections,
  _locale_core, _normalizer and _properties with their data, _provider) and
  idna_adapter 1.2.1 to 1.2.2, which need 1.86 to 1.88; nothing else moves
  between 1.88 and 1.91, and the other nine locks do not move. vodozemac
  0.11 (1.89) is now within the floor but stays at 0.10, an API change.
- Every lock file (the five crates' and their fuzz packages', ten) is
  `cargo update`d within semver and that floor, on 1.1.20's: aws-lc-rs
  1.19.0 with aws-lc-sys 0.47.0, tokio 1.54.1, hickory-resolver 0.24.4,
  webpki-roots 1.0.11, log 0.4.35, utf8_iter 1.1.0. The dev-only time
  0.3.55 and rcgen 0.14.10 (with yasna 0.6) are taken with
  `cargo update --precise` and stay there, so RUSTSEC-2026-0009 is
  retired. `make audit`: no advisory.
- No crate changes major version. Left at theirs: hickory-resolver 0.24
  (0.26 is async-only and reads Android's and Apple's DNS settings through
  their platform APIs) and the RustCrypto 0.10 generation with crypto-bigint
  0.6 (0.7 comes with rand_core 0.10, aes 0.9, sha2 0.11, curve25519-dalek 5
  and the rest; audit.toml keeps both advisories with their reasons).
- What 1.99.1 refuses or warns about, fixed with no behaviour change, all in
  tests and fuzz: explicit reborrows in tacky-omemo's tests/wipe.rs
  (dangerous_implicit_autorefs is deny), a for loop in tacky-crypto's
  tests/consumers.rs, two dead assignments in tacky-core's
  tests/cov_stream.rs, the fuzz package following Writer::stanza's Result.
