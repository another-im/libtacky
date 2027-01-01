# Changes

## 1.5 — not released

Changes since 1.5-rc9.

For the host application
- shared: `publish` of a key to another audience answers only once the old item is gone; when the server will not take it away the answer is the error `TACKY SHARED OLD_COPY`: the new item is published, the old one can still be read. `retract` answers success only when no copy is left: `TACKY SHARED OLD_COPY` when the item is gone and an old copy is not, a plain error when the item itself was refused. A cover or style moved to a smaller audience with an earlier version may have left a public copy: publish or retract it once (#204)
- meetings: `<Invited>` says what the invitation came under (`encryption`, "" for the clear) (#200)
- meetings: an invitation is a card in the history: `Message.meeting` has its id, type, link, description and what became of it (`pending`, `accepted`, `rejected`, `left`, `retracted`), after a restart and for one that came while the client was away. Our own invitations are messages of the chat too: pending while keys are fetched, failed when they cannot go. New event `<Withheld>`: an answer could not go encrypted (#201)
- calls: a page (`-media remote`) that names `iceRestart` in `-media-sfu-caps` restarts ICE in a one-to-one call: `<MediaRestartIce>` comes for the call's `sid`, which only an SFU's publisher heard before. It may also say `calls media_received` while packets come and its connection does not say `connected`. Only with a peer that has restarted ICE itself in the call. Without the word nothing changes (docs/modules/calls.md) (#189)
- file: `trust_sender` by `room` and `occupant_id` keeps a room that speaks itself (a gateway's broadcast channel, the author of its posts) by its occupant id. It was kept as the room's JID, which admitted any member's files once the room was left, and could not be taken off again: `untrust_sender` takes a room's JID now. `trust_sender` by a room's JID is refused as before. `library version` has the feature `trust_room_voice`
- muxvoice, matrix: a call whose media connection does not come up is told: `<Warning>` `code` `media-down` and the phase `joining` after five seconds, `live` and no `warning` once it is up. A first join was `live` while nobody heard us, or we heard nobody. The connection is tried again, and after about two and a half minutes the call ends: `<Left>` and the ended `<State>` have the same code (#208)
- message: `require_encryption`, encrypted or not at all, for every way of sending: `send`, `edit`, `react`, `set_caption`, `forward`, `send_contact`, `send_location`, `retry`, `resend`, `retry_upload`, `stickers send`, `polls send`, `webxdc send_app`, `send_update` and `send_realtime`. What it stops fails with a `fail_reason` of its own, `not_encrypted`; a file of `send_file` or `send_album` stopped by it said `upload` until now (#205)
- matrix: `MatrixMember` has `identity` (`verified`, `changed`, `unverified`) and `master_key`, in `matrix members` and `matrix state`, after a restart too. `accept_identity` takes a changed user's new key unverified, that one key alone. A message that only such a user could read fails with `fail_reason` `identity_changed`, `resend` sends it once the user decided. Show these, or a chat with somebody who set up their account anew stands still (#207)

Fixes
- calls: after a network gap of about 13 seconds a Firefox user heard nothing more from an app that had called. ICE is restarted only once the peer answers again and the old path has not come back by itself; with a peer that has followed a restart in the call already, it is held for up to 30 seconds (#189)
- matrix: a verified user whose whole identity was replaced got the next message on the new device, which nobody had verified, without a question, and a message that waited over a break did too. No device of theirs gets a room key now until they are verified again or accepted; in a room the others read on. So too where only a device of theirs had been verified (#207)
- matrix: our media key of a call went to the new device of such a user. It is withheld now, and an identity that changes during a call makes a new key (#207)
- matrix: a contact verified by one device alone who installed the app anew got messages no device of theirs could read, and they were shown as sent. Such a message fails now with `fail_reason` `matrix` and says to verify the contact or trust a device; `resend` sends it then. In a room where others read it goes, with `<KeyWithheld>` (#207)
- matrix: a room key said by an error to be undelivered counted as never given, so a device that had it read on after it was blocked (#207)
- matrix: a change or a login of a Matrix contact while we were away went unnoticed for up to an hour: what was read in an earlier session is read again at the first `matrix state` or message, at most 50 members a message in a big room beside the verified ones, and a server that does not answer holds a message for five seconds, a verified member's alone for longer (#207)
- meetings: an invitation in the clear with the id of a sealed message was told as if it were that message's. It is not told now, and an invitation of ours that went sealed is answered by a sealed answer only (#200)
- meetings: `providers` and `services` answered, and a background error came with it, when the server's items were known already (#202)
- calls: a mute asked for before the call has begun is kept, and the call begins muted. `groupcall set_mute` was dropped without a word while a call's room was being entered, and the microphone went out live; the same for its camera. `calls set_mute` was refused while a call rings (#203)
- calls: a call answered as the connection broke was lost when the client came back on a new stream, not a resumed one: it refused the session it had asked for. It goes on, and so does a call under way when the server gives the same resource again; under another one it ends as before (#197)
- shared: an item moved to a smaller audience whose old copy the server would not take away stayed public for good. The old audience is remembered, over a restart too, and the copy is asked away again at the next `publish` or `retract` of the key and at the next sign-in; so are bytes the server kept; those another device had put for the item go at a start an hour or more later. A publish whose answer never came is taken for one that may have been done. Two requests for one key at once are done one after the other: a publish and a `retract` right after it could both be answered ok with the item left there. The picture of an item whose publish was never answered was deleted at the next publish of any other (#204)
- calls: before a call's description went out, the keys of all devices of both accounts were waited for; with some seventy old devices that took many seconds, or the call failed. It waits for the key of the device in the call alone, which is asked for first, and is sealed for that device (#206)
- calls: the OMEMO device in a call is checked through the whole call, as Conversations does
- read points: a device in the background that had just read them for another device's pings waited up to a minute at the next chat read there; 15 quiet seconds now start the wait over
- archive: after an absence ejabberd was asked for one whole page too many, where the walk meets the newest page (#190)
- sasl: over a WebSocket Openfire 5.1 refused the right password: it offers channel binding there and cannot check it. SCRAM is tried once more without, unless the account is pinned to channel binding
- session: Openfire can lose the way to a new sign-in whose old session is just closing: it took everything and answered nothing, and the client stayed "connected" for good. Five seconds after a sign-in the server is asked for a word; when it acks and sends nothing for 10 seconds the client signs in again, at most twice in a row
- ephemeral: in a chat set to OpenPGP the timer of a message stood beside the ciphertext as well, for the server to read; it is inside alone, as with OMEMO 2
- microblog: the last reaction to somebody else's post could not be taken back on Prosody (#198)
- microblog: the account's microblog is made with `pubsub#type`, as XEP-0472 asks (#199)
- audio: `set_volume` is applied to every live call, of any kind

## 1.5-rc9 — 2026-12-30

Changes since 1.5-rc8.

For the host application
- vcard: `set_visibility` calls `-onerror` when one of the nodes could not be changed, and names it; it answered success. `visibility` goes on saying the wider of the two levels until all of it is changed (#193)
- matrix: the handbook says what the answer of `set_encrypted` means: the switch has begun. It is done when `<State>` has `encrypted` 1 (#195)

Fixes
- message: what was read on one device is told at once to our others that are inactive (XEP-0352). Plain ejabberd and Openfire held it back until the app was opened there, so the phone in the pocket kept its count and its notice. The reading device pings them (XEP-0199), only those that run this library, also where the server gives a message no stanza-id and its displayed marker is all they hear. The same for a chat marked unread by hand, and for the mark taken away. Several chats read at once are all told, where ejabberd kept the last alone (a device whose store is locked still hears of the last alone, and of the rest when it is unlocked)
- message: in a MUX channel a line said in the same second as one that had just come live, read from the archive after a lock, stood above it (since 1.5-rc7; lines stored so before stay where they are)
- mam: on ejabberd two messages of one microsecond have one archive id. When a page ended between them, the second was never fetched (#190)
- webrtc: a call joined with the microphone off let its first few milliseconds out (#191)
- calls: who answered a video call with the camera on was not seen by a caller that takes video and sends none, until the camera was switched off and on again
- muxvoice: a guest without OMEMO who joined a member who was alone in the voice channel was never let in (#192)
- omemo: on Openfire up to 5.1 a new device stood on no OMEMO list for half a minute or more, and nobody could write to it encrypted meanwhile (since 1.5-rc7). Its first bundle was published before the server had said what it takes, with a value such an Openfire never answers. A bundle that goes unanswered for 5 seconds is now looked for and published again
- account: each installation asks for a resource of its own, the client's name and a random number. All of an account's devices asked for the same one, so on a server without Bind 2 each threw the one before off. One stored already stays
- shared: an item published to another audience stayed readable for the old one when the server's event came before its answer (#194)

## 1.5-rc8 — 2026-12-29

Changes since 1.5-rc7.

For the host application
- wire: `ErrorDetail` has `text`, the words a server, room or service gave with its refusal, at most 500 characters, absent when it gave none. They are a stranger's: show them quoted, and keep them out of logs (#187)
- muc: `<SubjectFailed>` says that a room did not take a subject of ours, with the condition and the room's words. Nobody was told (#187)
- chatlist: `unread_more` on a row says that `unread` is of a part, because the archive holds more than this device has read of it, as on a new device. Draw "11+". It goes once the history down to the read point is here (#188)
- mux: `<ChannelsChanged>` with nothing named no longer comes after a lock on the same session. What changed during the lock is told by name (#186)
- disco, mucsub: `disco info` and `mucsub supported` of a service (an address with no `@`) are answered from what it said on this session, for an hour, after a lock too; each question went to the server (#186)

Fixes
- message: a new device that has read only the newest part of the archive keeps, for every chat, the mark that there is more below. A lock or a reconnect soon after took it from the quiet ones, and `unread_more` with it (#188)
- client: a room's own presence, which announces its avatar, is not held in memory with the contacts' while the device is locked. It named the room

Build
- `tackyd-json.exe`, the JSON daemon for Windows x64, one file: `make docker-windows` builds it, `make release-tackyd-windows` packages it, and `make release-windows` does so too. Checked under Wine only, not yet on a real Windows

## 1.5-rc7 — 2026-12-29

Changes since 1.5-rc6.

For the host application
- conn: `<AuthError>` has the `code` `DOWNGRADE_REFUSED` also when the server's SCRAM challenge shows the connection was tampered with (XEP-0474, XEP-0515). The sign-in was stopped before too, with no code, which reads as a wrong password. Say that it may be an attack
- conn: `<Bound>` says `session_since`, when the server's session was bound. A resume, `storage close_main` and the unlock leave it, a fresh bind gives a new one. A page loaded anew can `pull` `<Bound>` and, where the value is the one it knew, keep what the server said on that session; `connected_since` moves at each resume and could not say it
- matrix, muxvoice: a call whose media server refused the connection is told with the `<Warning>` `code` `sfu-refused`, and `status`, the HTTP status it answered; it was in English words alone. A browser does not say why a connection did not open: there the code comes without a status, also for a server that could not be reached

Fixes
- message: an unlock on the session that was there before the lock reads the account's archive and each room's on from where they were read to. It asked for the newest page of each again, with five minutes before the last row, and for a whole page of a room whose lines make no row; and it waited a second for a presence that does not come. A room is read on only from where its archive was read to, never from a line that came since; one that was left, or whose history was cleared, is joined as new
- mucsub: a room's message that came under a lock is filed at the time it came. It was filed at the time of the unlock, and what the archive brought of the same time stood above it
- muc: a room joined at an unlock on a slow connection no longer ends up not joined. The room's answers to the join and the leave before a second lock were taken for those to the new join: the ids of our joins began at 1 again with each unlock
- disco, avatar: what servers and gateways said of themselves (for an hour), and which contacts said they have no picture, is kept over a lock on the same session, in the encrypted store. Every unlock asked them all again. A gateway that said other capabilities meanwhile is asked, and a picture set meanwhile comes with its event
- message: a read point of another device that names a message which makes no row here (a receipt, a reaction) is looked up in the archive once, not at every start and unlock. The same 32 were asked for each time, and in an account with more the others never
- webxdc, notify: what an app's update says to somebody (`notify`) is told once after the catch-up when the update came while they were not connected, by the rules for a missed message: the chat's mute and mentions, read elsewhere, nothing from before the account was set up here. It was told only when the update came live, so whoever was away never heard of it
- webxdc, notify: in a one-to-one chat an app's `notify` that names our address alerts as a message of that contact does, by the chat's mute and quiet; it counted as a mention, which both let through
- webxdc: a `webxdc_info` row names who sent the update: `own`, `jid` in a one-to-one chat, `nick` and `occupant_id` in a room. Show the sender with the words; the row said nobody's name. A thread with no app in the chat gets no row, it did for anybody's words; the info of an app that is read after its updates comes with the app
- webxdc: the info rows an archive brings are not told as message `<New>`, as none of its lines is; each was told, on a new device one for every update
- message: deleting a WebXDC app's message takes the `webxdc_info` rows of that app with it (`<Deleted>` names them); they stayed and opened nothing
- message: a forward into a room whose members do not see each other's addresses says `someone` also where the author's name is the first part of their address in other letter case ("Anna.Smith" for anna.smith@…); it gave the name, and so that part of the address
- message: an album sent into a room that has not said yet whether it is encrypted, new here or its settings just changed, waits for the room and then goes as one album; it went as separate messages. A room that does not say fails it with a word, as a file
- message: where an album goes into a room file by file, the files keep their order; the one that was up first went first
- message: a row from a device its owner's OMEMO device list does not name has `untrusted_sender` true and the new `untrusted_reason` `unlisted`: "device not confirmed". Mark it plainly, on our own lines too, and do not fetch its files unasked
- omemo: a message written on a device that has signed out since is read, and marked, on a device that was offline meanwhile, in one-to-one chats and in the copies of our own messages; it stayed "Message from a device the sender does not list" for ever. Such a device is never trusted or written to, and only its words and files count; at most eight an address, and only after its owner's device list was read again
- omemo: what a device wrote before its owner's device list was read (after every start) is marked in the store at once, and unmarked when the list names the device; a correction, retraction or receipt from it waits for the list, two minutes at most; a call does not. They acted at once, for a device on no list too, and a device whose list never came was one like any other after a restart
- omemo: what a device known from before writes after it left its owner's device list has the same mark, until a list names it again; it had none
- omemo: a device known from before is not shown as "not confirmed" after a restart while its owner's device list is not in: only a list that leaves it out shows the mark. A line it corrected loses the mark with the others, however old the line is
- omemo: a message from a device off its owner's list that came just after that list was read is opened within half a minute. The list was not asked for again so soon, and nothing asked later: the message waited minutes for its key
- omemo: a message that came both from the server's offline store and from the archive while its sender's device list was read is no longer lost. The one copy's row said "Waiting for the key", the other copy used the key up and was dropped as a duplicate, and the row was taken off the chat; seen with Openfire
- message: a message that waited two minutes for a device list and still cannot be read is not tried again each second
- groupcall: joining from an invitation whose `<invite/>` has no id of its own tells the caller so (`<accept/>`), and leaving does too (`<left/>`). They name the invitation's message, as `<reject/>` did already (#171)
- message: a line of ours a room showed without a stanza-id (its archive off, or failing for a moment) is not sent again on the next new stream. It was, since 1.5-rc5, when the archive had other lines of ours: everybody saw it twice. That the room showed it is kept with the message (`chat_message.room_shown`, added to the store in place)
- message: what stands above a line we wrote from another device is not unread here, by that line alone: live, and in the archive. It counted as unread till that device's XEP-0490 item came, or for good when it sent none; XEP-0490 (section 5.1) would leave it so. Nothing is published or marked for it, and reading the chat here still marks what it passed
- message: after a catch-up, lines with one stamp stand in the archive's order when the edge of a page falls between them, also on the first sync of a new device. The later ones could stand above the earlier, seen on servers whose archive stamps milliseconds (Openfire)
- groupcall: a call's row no longer stays `live` after everyone has left. The word of the last one's leave could be here before the call's room knew of it, and was not asked again; now it is, 3 seconds later. In a one-to-one chat the last one out asked before leaving and was told of itself
- calls, webrtc: when the other side turned its camera on while our connection was lost for more than 3 seconds, our own camera was never seen by it in that call. It is now, as a second video content of the call
- matrix, muxvoice: one offer of the media server that our side could not answer no longer keeps back the answers to those after it. In a busy call whoever joined from then on was neither heard nor seen
- matrix, muxvoice: a media server that comes and goes no longer has the account's own server dialled at once each time; that is done once until the account is connected again, and a connection that is up is checked once a drop, not twice
- matrix: a call begun in a chat's new room while we are in one in its old room still rings when the gateway could not say at once which room it is, or when our call ended first
- matrix: a message no longer waits up to a minute for the key of a device that the server still shows online and whose connection is dead; after 5 seconds the device's fallback key is used
- omemo: a new device is on the account's lists sooner, so fewer messages of its first moment are unreadable on it. It asks for the lists before anything else and, where the server lets it, writes them right behind its keys. Before, each step waited for the server's answer, behind the first page of the archive
- omemo: a new device puts itself on the lists once. It did so twice when the server told it the old list while its own was on the way
- omemo: a message that starts a session, arriving just after the catch-up, opens when another one used the same one-time key during it. The key was thrown away as the catch-up ended, though the server still gave it out, and that contact's messages could not be read until the session was made anew
- message: a one-to-one line that follows another within seconds stands below it also when the link dropped between them, or the server's clock is up to five seconds off ours. One read live stands at its arrival and one from the archive or the offline store at the server's stamp (whole seconds on Prosody with an SQL store other than SQLite), so the later could stand above the earlier, for good. A live line, in a room too, goes below what the archive has brought already, though that is stamped a little after now
- muc: an anonymous login refused by an encrypted channel of MUX 0.4 is told the service's words (join it with an account), as with older MUX; it was told the channel is of a kind this client cannot join
- mam: on a server that does not announce `urn:xmpp:sid:0`, one place in the archive it no longer knows (expired, removed) does not turn every later page of the session to go by time. Where the archive stamps whole seconds and one second held more messages than a page, the reading stopped there and the messages after it were not shown
- chats: a pin for everybody that the room we are in refused is taken back here (`<SharedPins>`); it stayed shown to us alone. Say that it was refused where a pin you just made goes
- conn: in a browser a server that names its TLS version (XEP-0515) is signed in to; the page is not told its own version, and each such sign-in was refused as an attack. No server is known to send it yet
- account: a device signed in by its token stays connected after `change_password` on a server that ends the account's streams then, as ejabberd does. It signed in again with what it had before, was refused, and asked to be linked anew until the next start
- message: far fewer encrypted receipts in the archive. In a one-to-one OMEMO 2 chat a device waits a moment (under two seconds) before it says "delivered", and does not when another device of the account has said it, or when a read mark says it to a contact whose devices online are all on libtacky. Read marks made within half a second are one, for the newest message. Every device answered every message, so a contact with three devices put three receipts for each into the archive, and a catch-up had to open them all. Receipts and marks in the clear are as they were
- log: at level debug a stanza costs a quarter to a seventh of the time it did, 0.5 ms for an encrypted message instead of 3.5. Its secrets were looked for twice, and by every rule in texts that can hold none. The same is blanked as before
- message: after an absence the newest page of the archive, 250 messages, and that of a room, 50, are fetched once. The catch-up reads the newest first and then everything from where the last one ended, and fetched them a second time as it came up to them. Not where the archive's order is not certain (Openfire, an archive without stanza ids): there it goes as before

## 1.5-rc6 — 2026-12-28

Changes since 1.5-rc5.

For the host application
- webxdc: the info of an app's update is a row of the chat's history, content type `webxdc_info` (`app_id`, `body`, `href`): from nobody, never unread, notified or the chat's preview. Draw it, and open the app at `href` when it is tapped
- webxdc: `send_update` takes `href`, the page of the app its info opens, and `notify`, whom it tells what (JSON of address and text, in the form Monocles sends); the rows of `updates` have `href`
- webxdc: an app's update that came live and says something to us is told as notify `<Notify>` with `app_id`, by the chat's mute and mentions as a message is
- groupcall: the `<Warning>` of an invitation that was not sent has the `code` `invite-withheld`

Fixes
- muxvoice: deafened right as a channel is joined, or moved to another one deafened, nobody is heard any more. The media server subscribed us after we had asked it not to (#168)
- groupcall: started in a room that takes long to say whether it is encrypted, the call's invitation waits for the room, two minutes at most, instead of being dropped after ten seconds. It does not go once the call is over (#170)
- media, webrtc: closing the last backend at the moment of the ten-second sound statistics no longer crashes the program, which was seldom
- sync: the list of what the account's store holds is put up again when the server refused it for the moment, and when another device's copy of it could not be read; it stayed unsent until the next change, and our other devices did not hear of the last one
- webxdc: in a room without occupant ids `self_addr` is an opaque id of ours for that room, the same on all our devices and after a nick change, no longer xmpp:room/nick (XEP-0491)
- webxdc: elsewhere `self_addr` writes our JID percent-encoded, as Cheogram and Monocles do, so an app takes the same person on two clients for one
- omemo: a device of an account whose list names more than 128 devices no longer publishes the list over and over while it is connected, nor takes other devices off it. Our own list is read up to 512 devices; a device that finds it full leaves it alone, with a warning in the log

## 1.5-rc5 — 2026-12-27

Changes since 1.5-rc4.

For the host application
- matrix: `groupcall join` and `start` in a Matrix room or chat that is not encrypted are refused with the `<Warning>` `code` `room-unencrypted`. Element Call sends its media in the clear there and played our encrypted sound as a loud noise; no call of ours goes without encryption. A call asked for while the room is still being joined waits for the join, 15 s at most; one to somebody we have no chat with begins the chat encrypted first

Security
- message: a forward into a room whose members do not see each other's addresses, or into a private chat there, no longer tells them the author's: it names the author as the roster does, `someone` without a name (`forward_from` is empty then, on our own row too)

Fixes
- matrix: a call from a device seen for the first time rings: its invite came before the key that opens it, and was taken for history
- message: a line to a room that the server took and the room refused (its rate) just as the app was killed was lost, with a tick on it: after a restart the lines of the last day the room never showed are looked for in its archive, and one that is surely not there is sent again. So is a line written again over a resumed stream when that second copy was refused
- message: after a restart, a line that only the archive could bring no longer stands above lines sent before it that had come live a moment earlier
- matrix: `groupcall join` and `start` go by the room a chat is now: one that was encrypted and is a new room without encryption is refused with `room-unencrypted` too
- message: an encrypted file can be forwarded into an unencrypted chat from a page: the host is asked with `<UploadNeeded>`, whose new `source` is the original's link, and answers with `uploaded` (an empty `url` for a failure; `size` and `hash` for a file it changed). `retry_upload` of a forward works without a local file
- matrix: in an unencrypted chat a MatrixRTC ring, whose call we cannot join, no longer turns away the same person's ordinary call
- matrix: a MatrixRTC call goes by the room the gateway names when it is joined or started, not by the one the chat was before: the two sides sat in different calls without sound. A call whose chat becomes another room is left, and our membership is not written into the new one
- groupcall: a member whose frames failed to open more than ten times in a row, by somebody else's frames on their track for a moment perhaps, is heard and seen again with the first frame that opens; they stayed silent until their next key
- groupcall: of two offers of the LiveKit server in a row only the last is answered; after a loss of the network it could end our session over the second answer
- groupcall: when a LiveKit call loses its server, or has it back, the XMPP connection is checked at once; it noticed the loss a minute later, and a Matrix room had us out of the call by then
- groupcall: after a short loss of the network in a LiveKit call our sound and picture reach the others again: the publisher restarts ICE when the session is resumed, and joins anew when its connection is not back in 10 s. A page (the `remote` media backend) is asked for the new offer with calls `<MediaRestartIce>`
- groupcall: a call key that comes before its sender's membership is held for it, not dropped; a member back after more than a minute offline stayed unheard
- groupcall: `video` of a participant is true once they turn their camera on, not only for who joined with it
- groupcall: a member of a Matrix call or a voice channel whose membership lapsed for a moment stayed silent and dark for us till they joined again: their tracks are theirs again when they are back, and a Matrix member's key is kept for a minute
- matrix: after our own membership of a call lapsed, our key goes to every member again, and the call has its delayed leave again (without one, a crash left us in the call for hours)
- matrix: the delayed leave of a call is pushed back in time also while the join is slow

## 1.5-rc4 — 2026-12-27

Changes since 1.5-rc3.

For the host application
- omemo: `<Listed>` says under which OMEMO versions others can write to this device now, once the server has its device list and bundle; also by `pull`. A message sent to the account before that cannot be read on this device
- omemo: `chat_state` can say `peer_supports` `unknown` for some seconds more, while a contact's device list is read once more before the first message; `<ChatState>` tells the change
- omemo: when a chat's encryption changes, `<ChatState>`, which says why, comes before `<Enabled>`; it came after
- matrix: a device of the user's own gets the keys of older messages only once its codes were compared, no longer because it was marked as trusted: `devices` says so in `compared`. Offer the comparison for one with `trust` `verified` and `compared` false; one marked before this version, or trusted before 1.4.0, has to be compared once
- matrix, ox: the account's own keys (Matrix signing keys, the key backup's key, the OpenPGP key) pass only between devices whose codes were compared. Devices trusted by a tap before 1.4.0 keep what they have; until compared once with `verify start` they share no change of these keys, and one without them stays at `cross_signing` `unavailable` or `backup_status` `waiting`
- omemo: `trust_list` of the account's own JID says `compared` for each device: offer the comparison for one with `verified` and not `compared`, it gets none of the account's own keys
- matrix: `trust` takes `compared_key`, the Ed25519 key the user compared: send it where your own window compares keys, never for a tap
- matrix: with `olm_enabled` 0, or no Olm in the build, a gateway's encrypted chats are known: `state` and the chat list's `matrix` have `encrypted`, `<State>` tells it. Show that nothing can be written there; `send` fails with `MESSAGE CARRIER_OFF matrix` (`TACKY NOT_BUILT olm` without Olm), a message already waiting with `fail_reason` `matrix`
- matrix: `set_encrypted` with `olm_enabled` 0 fails with `MATRIX NOT_READY` in a gateway's chat too
- calls: the `reason` of `<Failed>` for a refused offer names the error: `session-initiate rejected: bad-request`
- calls: `<VideoPreviewEnded>` tells when our self-view ends while the call goes on; a host that captures by itself has to stop its camera
- account: `oauth_begin` takes an optional `websocket_url` for an account not made yet, as `add` does: a domain without host-meta no longer waits 15 s
- conn: `<ConnError>` has the `code` `TOKEN_UNUSABLE` when a linked device reached only the server's WebSocket, which cannot take its token
- deltachat: `untrusted_sender` is 0 for a message signed by the key known as its sender's: verified, accepted, or the first one seen of a contact the user has written to; it was 1 until SecureJoin. It is 1 for one unsigned, by a new key, or in a group by a key known only from the group. No event tells when the first message to a contact changes it: read the page again

Security
- omemo: a message is marked `untrusted_sender` when the trust in its sender's device cannot be read, as with the other encryptions
- mucsub: a room somebody else subscribed the account to, which no bookmark or anything else of the account names, comes as an invitation (`muc <Invite>` with `request` 1) and no longer as a subscribed room with unread messages, unless `messages_from_strangers` is on. A host that subscribes to rooms should bookmark them, so that the user's other devices take them at once
- message: receipts, read markers and typing go only to who may see our presence, also where a message from an account is made to look like a room's private message; such a message stays in the chat with its sender
- calls: turning the camera off in a call closes it, on opens it again; a call entered with the camera off does not open it (#166)
- mux: whom a moderator moves to another voice channel begins there as they were: muted, deafened or with the camera off; the microphone went live. So does a mute or a camera turned off while a join waits for its answer
- notify: a line of a secret chat that came while offline or locked is told as `Secret message` too; `<Notify>` had its words. A spoiler's hint is not told of one either
- matrix: a file forwarded, or a sticker sent, to an encrypted Matrix chat leaves no copy in the clear in the cache folder; those of earlier versions are deleted at the start. Its `path` is empty: it shows by its `url`
- geoloc: a reader taken off with `set_allowed` while the connection was lost is taken off when it comes back; they could go on reading the location until the next sign-in
- nick: a nickname a contact publishes is cleaned of control, direction and invisible characters and cut at 256 characters, as one carried by a message is
- tune: the `uri` of a tune is an http or https one, else empty
- matrix: keys of messages from before a device was linked go to a device of the user's own, and are asked of one, only where codes were compared; trust taken back ends that until a new comparison, cross-signed or not
- sync: the keys that open older messages, kept for the user's other devices, are sealed to and taken from only those whose codes were compared
- matrix: with `olm_enabled` 0 the first message of a gateway's encrypted chat no longer goes to the gateway in the clear: it is asked first whether the chat is encrypted, and a chat once known so takes nothing in the clear
- omemo: `forget_inactive` no longer lets a contact's chat go on in the clear when his last known device goes: OMEMO is then switched on for the chat, until the user switches it off
- http: `upload` does not send a sign-in secret over a certificate accepted only by an exception, as `request` does not; it takes `secret_body` (#165)
- calls: the emoji a gateway sends for its network's call are shown only for a gateway the account itself uses (in the roster as one, or its Matrix gateway), and never for a contact with OMEMO; of any other nothing is shown
- file: a contact who asks again and again for a file sent to him directly no longer has it read whole each time
- notify: somebody the account does not know can no longer fill the inbox of a locked store: 200 messages or 1 MiB of one sender are kept, 10,000 or 16 MiB of all such senders; the archive brings the rest after the unlock
- file: on Windows the name of a file somebody sends can no longer put its download into a hidden stream of an empty file
- nick: the name a stranger's contact request carried is forgotten once the request is declined or the address blocked; at most 500 such names are kept
- log: the `data` of a failed call is left out of a trace, as its `body` is
- omemo: before the first message to a contact without OMEMO goes in the clear, its device list is read once more, 2 s later and for 5 s at most: a contact who has just signed in for the first time gets it encrypted. Files, albums and forwards too
- http: what a crash left on the disk of an `upload` of `data` is deleted at the next start
- deltachat: a mail of many levels, one part inside another, is read in the memory its content takes; a mail of 40 MiB in eight levels took 3 GB
- deltachat: the header of a call's mail that is made of thousands of pieces no longer holds the library for many seconds
- deltachat: a large mail at which the app ended three times stays the notice; it was opened again at every sign-in. While an invite is open a stranger's mail is opened up to 1 MiB
- deltachat: an encrypted mail in a contact's name that neither the contact's domain nor a key held for them signed is a notice and no message of theirs; so is a reaction, a receipt, a correction or a retraction that comes so
- deltachat: an unsigned mail makes no group chat and writes in none; it is shown in the chat with its sender
- deltachat: a member of a group who takes another member's name or address for his name is shown with his own address beside it
- deltachat: a large message's link that a gateway points at an address of the device itself or of a private network is not opened, the account's own server excepted

Fixes
- notify: with the inbox of a locked store full, `<Sealed>` and `<SealedRead>` still tell of new messages and of chats read elsewhere; they stopped
- omemo: on a server with a low rate limit a new device can be written to 0.1 to 1.3 s after its first sign-in, it took 5 to 8 s: its first bundles hold 25 pre-keys, filled up to 100 half a minute later, and what can wait goes behind them and the device lists
- omemo: a new device's keys are the same identity under both OMEMO versions for a client that compares them; one built on python-omemo that speaks both refused the messages of about every other new device
- caps: this client's own version is not asked for over the network
- avatar: on Openfire a nickname set right after a new picture no longer brings the old picture back in the vCard
- omemo: a message to a contact whose device list is being read again waits for that read, 5 s at most
- omemo: a device list read that begins as another ends no longer holds a message without a limit
- omemo: a message in a chat switched to encryption no longer fails when reading an absent device list fails for a passing reason
- omemo: a message to one device of a contact (a JID with a resource) goes once the device list is read; it stayed waiting
- matrix: `retry_upload` sends a forwarded file or a sticker whose upload failed; it said that the file is no longer here
- storage: `close_main` waits for a group call or a voice channel as for a call; it ended them when a phone locked
- files: turning the encryption of received files on or off reaches the files of a disabled account too
- rooms: the messages from before this device first joined a room are not counted as unread, unless a read point of another device says so; those written since are, also in a room that was empty until then
- message: on a server that puts no archive id on live messages (Openfire), a chat another device read up to the second of two messages with the same words is read up to that one, not up to the first
- omemo: a message written to a room in the clear while the connection is down goes encrypted, no longer also in the clear, when OMEMO is switched on for the room before the connection is back
- message: when a chat is encrypted while the connection is down, a message or correction that may already have reached the server goes again only if the archive does not have it, so the contact does not get it twice; and a refused correction or reaction is put back to the one before it where that one may have arrived
- session: `withdraw` answers two numbers, `{unwritten written}`: what no stream was given, and what may have arrived
- message: messages forwarded or written at once into a room that takes one at a time or so many a minute ("Traffic rate limit is exceeded") wait and go in order, instead of failing; one fails after 10 minutes in which the room took none
- message: lines of ours written at once into a room stand in the order the room has them, also where the server's ack of one came before the room showed it
- message: a contact's correction or retraction is taken also where the server writes the contact's JID in another case than before
- matrix: switching `olm_enabled` on works at once; a message sent before the next connection was not sealed and stayed waiting
- calls: Psi, and any client that holds an offer to XEP-0167's schema, takes our calls: the offer has no parameter without a name or a value (#133)
- calls: end a call at once with `<Failed>` when the only device that could take it refuses it, instead of ringing on for a minute; try the contact's next device first (#133)
- conn: a linked device on a network that blocks the XMPP ports keeps trying and signs in once they are reachable; it stopped for good
- calls: where the server binds another JID than the account was added by, a call taken while the store is locked reaches the history, and the messages of that time are kept for the unlock
- calls: in a group call on a slow server, two sides calling each other at once no longer warn of another device of yours in the room
- calls: a camera or a screen turned on in a voice call while its connection is lost is seen once it is back; it was never seen in that call, also after off and on. A page or an app that holds the connection itself has to wait with its offer until it is `connected` again
- calls: camera and screen together: both ending their shares at the same moment no longer leaves a later screen of one of them unseen by the other
- calls: camera and screen together: a screen stopped and shared again at once, or shared as the call finds a new path, is no longer refused for the rest of the call
- calls: camera and screen together: a share taken back at the moment the other side starts one no longer leaves an empty screen in the call or keeps the other from being seen
- calls: a camera turned on while the call finds a new path comes on after it, instead of being refused
- calls: a camera pressed several times quickly in a voice call is on or off as the last press said, and the other side is told when it is off
- calls: camera and screen together: a screen the other side starts and ends at once no longer takes the place of its camera's picture
- calls: camera and screen together, on the page: a screen stopped and shared again before its first offer was reported is no longer turned away by the other side
- calls: camera and screen together, on the page: a share offered at the moment the other side stops its screen and shares again is no longer ended; `<Renegotiated>` with `rejected` tells the page to offer it again
- deltachat: a part of a mail without headers of its own is shown whole; its first paragraph was taken for headers
- deltachat: a message reaches Delta Chat with the line breaks, indents and lines of `-- ` it was typed with
- deltachat: a large message whose link could not be fetched for a passing reason is tried again whatever the server's name is; it was given up where the name had "over" or "exceed" in it, as upload.hannover.example
- deltachat: an answer to an invite by a wrong key no longer fails the messages that wait for the contact's key; they wait on for the contact's own answer, 2 days at most
- deltachat: with strangers kept out, a contact's group message from another address of theirs that was read from the archive before they were known as a member waits for that as a live one does; it was lost
- deltachat: a read receipt that had not left when the application was locked or closed is sent at the next read, and goes to who asked for it first under that message's id
- deltachat: a large message whose link does not answer is asked for more and more rarely and given up after 24 tries, two weeks at the least; of more than 200 messages that wait the older ones have their turn too
- deltachat: past 2000 groups a new one takes the place of the one longest unheard of that you never wrote to; no new group was kept any more

## 1.5-rc3 — 2026-12-26

Changes since 1.5.0-rc2. Versions are named 1.5-rc3, 1.5, 1.5-1 from here on.

Closed issues
- calls: a call with Psi 2.0 in an OMEMO chat connects (#135)
- calls: ending a screen share with no camera to open ends the picture on the other side too (#139)
- history: a device of yours older than 1.4 is named once, by `<DeviceOutdated>` (#81)
- mux: the library goes on answering after Leave in a voice channel whose sound server was restarted (#106)

For the host application
- licence: GPL-3.0-only from this version on, was GPL-3.0-or-later
- storage: stores of 1.4.6 and 1.5.0-rc2 open as they are; going back to those versions works
- schema: regenerate host bindings from `schema/tacky.schema.json`; no method, event, argument or field was removed
- tcl: the files of `tacky/xmpp` are in other folders; `package require` names are unchanged, a program that sources files by path has to follow
- storage: `import` answers `BackupRestored`: the fields of before and `enabled`, the accounts the backup had enabled
- account: `link_device` and `parse_uri` answer `way` (`tor`, `i2p`, `proxy` or empty): ask the user before `account enable`
- account: `change_password` fails with `TACKY ACCOUNT PASSWORD_NEEDED` where the server wants the current password
- conn: `resume` with `acc` does not connect a disabled account
- message: a retraction refused after it was sent is undone and told as `<EditRefused>` with `change` `retract`
- message: `retry` and `retry_upload` encrypt where the chat is encrypted by now
- message: `history` of a stranger's chat not written to and with no messages here is an empty page while `messages_from_strangers` is off; what was held back comes after the yes, told by `<CatchupDone>`
- message: `history`, `goto`, `search` and `fetch` fail with "The messages could not be saved on this device" when the store fails; they were never answered
- message: `untrusted_sender` is set in more cases for Megolm; `sender_fp` can be `claimed:` and a key
- setting: `matrix_e2e_enabled` is now `olm_enabled`; the stored value stays, the old name is still taken by `get` and `set`
- matrix: with `olm_enabled` 0, sending to a Megolm chat fails with `MESSAGE CARRIER_OFF matrix`
- notify: `<MissedCall>` comes also while the main tier is locked, with an empty `nick`
- media: a host that names no `-media-backend` gets `auto`; it did not start before
- calls: `<Ended>` and `<Failed>` have `peer` and `timestamp`
- storage: `import` takes `enable`; with 0 every account is restored disabled

New
- account: `set` takes `resource`, the resource name asked of the server
- megolm: mentions in chats between XMPP accounts, in messages, captions and corrections
- message: `send_file` and `send_album` take `require_encryption`: encrypted or not at all
- notify: `told`, the host names the messages it has shown itself
- notify: `confirms`, a locked message counts as told only once the host says it was shown
- notify: `<Notify>` has `told`; `<Sealed>` has `again` and `more`
- sync: `set` and `delete` take `seen` and `seen_dev` and do not write over a newer entry; the answer has `written`

Security
- deltachat: a mail its domain did not sign changes no key held for its sender
- file: leave no decrypted copy on disk after a crash or a failed download
- matrix: do not upload the keys of chats known to be between XMPP accounts to the server's key backup
- megolm: encrypt only to verified devices once a contact is verified
- megolm: keep a chat encrypted once it was, whatever a gateway says of its room
- megolm: limit the one-time keys handed out
- megolm: mark messages as not trusted when their device, or another with the same key, is not trusted or not known
- megolm: take a claimed one-time key only from the device asked
- message: apply the rule for corrections to retractions in a room's private chat
- message: encrypt what still waits in a chat that was switched to encryption: messages, files, albums, direct transfers; a file already uploaded in the clear fails
- muc: hold messages and files for a room followed over MUC/Sub while it is being made private
- omemo: open an OMEMO 2 message of a room only in the room its envelope names
- omemo: settle whose a message is before anything of it is kept
- strangers: judge archived errors by the same rule as messages
- strangers: let nobody but contacts in when the rule cannot be evaluated

Fixes
- account: a QR-linked device on a server that cannot take its token says so, `<AuthError>` code `TOKEN_UNUSABLE`
- account: links accept the same room names as invitations
- album: send files announced before the chat was set to OpenPGP once the keys are here, not at the next connect
- avatar: keep a new picture set together with a nickname on servers that convert it into the vCard
- backup: list pictures of restored or handed-over chats in the chat's media
- backup: restore an account with its proxy, Tor, I2P, SASL2, sign-in pin and resource settings
- calls: a camera that does not open in a call answered before the unlock is a warning
- calls: decline a ringing call on all devices with `hangup`
- calls: do not accept a video the peer took back while keys were being fetched
- calls: do not end a connected call over a late error to our offer, or a short break in its first minute
- calls: end a call at the other side when it is given back before its session began
- calls: end the call with a reason when the call or the answer cannot be delivered
- calls: end and record a call once when the host hangs up inside an event
- calls: keep ringing when the connection is replaced; stop ringing at the other side for a call being placed
- calls: report a missed call when the caller ends the session while it rings
- calls: show the emoji only once the peer is known not to be behind a gateway
- calls: wait for our own OMEMO device list when a call starts right after connecting
- caps: answer the versions said in the last quarter of an hour, also while the phone is locked
- conn: retry a failed first connection without network after 5, 10, 20 and 60 seconds
- conn: a disabled account makes no connection, HTTP requests with its `acc` included
- files: a file on the device opens with the account disabled; one that is not there is refused with `account disabled`, code `TACKY ACCOUNT DISABLED`
- deltachat: fetch the file of a group message that comes as a second mail
- deltachat: show a stranger's request once per start or day, not at every reconnect
- file: do not delete another account's direct transfers or opened files
- file: keep a file readable when encrypting it at rest was interrupted
- file: retry an upload refused with 403 under a plain name
- groupcall: always answer a join of the call's room that ended early or was replaced
- jinglefile: answer an offer without a file description with bad-request
- jinglefile: go on over the next transport when a direct transfer stalls
- jinglefile: name the message a directly sent file answers
- jinglefile: refuse an in-band offer at once when this build cannot take it
- jinglefile: send the caption of a file sent directly with it, not at the next connect
- matrix: an account has one gateway, which may move to another address
- matrix: restore keys of XMPP chats an older version backed up when the user asks for a restore
- megolm: apply retractions whose key comes late
- megolm: fetch older messages for a newly linked device from the account's verified devices
- megolm: keep the user's trust decisions on devices
- megolm: keep room keys coming when one sender's keys cannot be read or the app stops while taking one in
- megolm: read every waiting copy of a message, and messages without `sender_key`
- megolm: remove one-time keys no service takes; renew the fallback key in long sessions
- megolm: send what was written offline at the next connect, also after a restart
- megolm: undo and report corrections and reactions that could not be sent
- message: ask again for what the store failed to keep; it was acknowledged and lost
- message: ask for missing parts of the archive after a sync that was cut short, refused, or ended within one second
- message: choose with more care where a read of the archive goes on from on servers that do not announce `urn:xmpp:sid:0`
- message: count receipts and markers in a room's private chat only for what that person was sent
- message: take two messages with one sender's id for one message only when their words and time agree
- message: encrypt a message once after its chat was moved from OpenPGP to OMEMO
- message: go back a full thousand messages at a new device's first sync on Openfire
- message: keep a live encrypted message whose opening failed, and open it later
- message: keep a message of a followed room that came before the room said what it is, when the store fails or the app ends
- message: keep the forward of a file uploaded again
- message: keep the quote of a reply that waited for keys
- message: read a page of the archive with one unreadable message in it
- message: read on by time where the archive of such a server does not go on from the message asked after
- message: store a message with a `<stanza-id/>` by no address
- message: undo a refused correction of a room's private message
- muc: ask for the member lists again after a room was left or its privacy changed
- muc: complete a join, a leave or a nick change when the server normalises the nick
- muc: do not come back to a room that was left while offline or that had lost us
- muc: do not join twice a room that let us in before it said what it is
- muc: give up a nick change the room never answers after two minutes
- muc: keep a room joined just before the app closed (MongooseIM)
- muc: keep a room that is destroyed or left and made again at once
- muc: keep an invitation, and the time for a CAPTCHA, when the connection drops
- muc: rejoin at once each time a server drops us from rooms on resume (MongooseIM)
- muc: tell the authors of a room's messages also below one written before we had a nick
- mucsub: send and read encrypted messages in a private room followed without joining
- mux: do not join a room's channels again behind the leave
- notify: do not repeat at a start what was already shown, also after the app was killed
- notify: a locked start on Prosody does not tell again messages the open app has had
- notify: do not withdraw a new notice because of an old read point
- notify: report mentions from MUX channels never opened, after a lost connection and at a start
- omemo: keep a message that waits for its sender's device list when the app is killed
- openpgp: do not send the link of a file that was uploaded in the clear
- otr: do not take a presence without a resource for a device
- chatlist: keep the order of chats pinned on two devices that were apart
- polls: keep the store hint of a poll sent again
- pubsub: ask for a node once instead of taking events kept for an earlier session (MongooseIM)
- push: find push on servers that announce it on their own address only (MongooseIM)
- push: keep the other targets after one is removed, and renew registrations on resume
- shared: ask for a contact's shared items on an event of an earlier session
- sign-in: acknowledge messages received just before signing out
- sign-in: use the password when a FAST token is accepted without proof (MongooseIM) or refused
- sign-in: keep trying for as long as the server answers `temporary-auth-failure`
- sign-in: use the password, not an unbound FAST token, on TCP where the account signs in with channel binding
- sign-in: leave `from` out of a WebSocket stream in the clear
- storage: keep the connection while the store is encrypted, decrypted or split
- vcard: keep a picture, a nickname and a name changed together in vcard-temp

Performance
Work compared with 1.5.0-rc2
- archive: shorter pages on slow devices, so that the connection stays responsive
- http: 60-80 % less for chunked downloads, 25-40 % less for others
- megolm: a sixteenth of the work to read a message in a room of 500, under half to send one
- message: a quarter less to read a message, a third less to show a page of history, an eighth less to send
- muc: a thirteenth of the work when 1,000 people of a private room of 2,000 drop out and return, a third when they leave
- omemo: half the work to join a room of 200 and write there first, a third of it in one of 500; about half for each later message
- start: an eighth more to load the code, a fifth more to open the store; three fifths more at the end of a catch-up with 200 new messages
- store: no full reads of a chat for unread counts, room markers, invitations and deleted files

Tests
- features: Call Invites, Trust Messages, Automatic Trust Management, megolm/0 and the LiveKit client are implemented and tested; the import from Conversations is confirmed by the maintainer
- servers: MongooseIM 6.13.0, with FAST, push and read points

## 1.5.0-rc2 — 2026-12-25

The second release candidate of 1.5: faults mended, two of them of security,
mentions in encrypted rooms that reach a sleeping phone, a bound on a
message's size, and a smaller default build. **A build now carries OMEMO alone unless
told otherwise** (the first entry): whoever builds libtacky and wants Matrix,
OTR, LiveKit or OpenPGP names them.

Breaking
- **A build carries OMEMO alone unless told otherwise.** Up to
  1.5.0-rc1 every protocol was on by default. Now Olm and Megolm (Matrix),
  OTR, MTProto (Telegram-style secret chats), the LiveKit client (MUX voice
  channels), OpenPGP, and what follows them, MatrixRTC and Delta Chat, are
  built only when named: `WITH_OLM=1 WITH_OTR=1 WITH_MTPROTO=1
  WITH_LIVEKIT=1 WITH_OPENPGP=1` gives the set as it was. Media and
  one-to-one Jingle calls are in every default build as before. A host
  that builds libtacky itself and wants one of them must say so; `library
  version` says what the library it runs on carries. The schema is the same.
- **Three replies that were one string are objects now**, as their data
  always was: over JSON they arrived as the text of a Tcl dict. In Tcl
  nothing changes.
  - `file slot`: `{put_url, get_url, headers, max_file_size, content_type}`
    (type `FileSlot`), `headers` a flat list of names and values, as
    `message upload_slot` answers it. A host that took the string apart reads
    the fields instead.
  - `chats mute` and `chats unmute`: the policy that holds now, the same
    object `notify get` answers (`NotifyGetReply`). A host that ignored the
    reply has nothing to do.

Added
- `push set_target` and `push set_public_target` take `-sealedMentions 1`
  (off unless asked): a mention inside an OMEMO or Megolm message is
  invisible to the server, so an encrypted room set to "mentions only" got no
  push for one. With the option the device is woken for them where the
  account's server names `https://ns.another.im/push/sealed/0`: one silent
  push for all such rooms, at most once in the server's window (the flag
  `apushSealed` in the enable; a target with an `apushEncryptionPublicKey`).
  `push decrypt_envelope` answers `fetch` true for it, kind `sealed`: the host
  shows nothing, connects, and lets `notify <Notify>` tell a mention. On other
  servers, and while `muc_legacy_mentions` is on, such rooms stay without a
  push, as before; `push target_states` says whether it is in force
  (`sealedMentions`).
- **An encrypted group message says beside the ciphertext whether it names
  somebody**: `<mention xmlns='https://ns.another.im/hints/0' any='1|0'/>`
  (docs/protocol/hints-0.md, 4.4), 1 for a mention of any kind or a reply, in
  OMEMO and in Megolm between XMPP accounts. A push service that knows it
  need not wake every phone of such a room to find out, and wakes at once for
  a 1. The servers learn that somebody is named, never who; in a room of a few
  that may be as good as a name. Such a wake brings `any`, `chat`, `name`,
  `id` and `t` in `push decrypt_envelope`, so a locked phone can say in which
  room somebody was mentioned.
- **A message has a size it is read up to: 256 KiB and 8192 elements**, live,
  from the archive, as a carbon and in a room; what most servers take from a
  client. A larger one is not dropped without a word: a notice stands in its
  place, with the sender and the time, `encryption` `unreadable:too-large`;
  draw it without a lock. The setting `message_max_kib` changes it (10 to
  1024, 0 for the stream's own 1 MiB). docs/using.md, "Large messages". A
  part of issue #157.
- **A mention in a MUX channel you never opened arrives after an absence too.**
  The service has the archive keep the copy it sends to whoever is named, and
  the catch-up now files it in its channel at the time it was said, told as
  `message <New>` with `mentions_me` 1, once however often it comes. Before,
  only a push told of it. At a new device's first reading such copies are
  history and are not told. It takes a MUX that marks the copy `<store/>`
  (after 0.4.0-rc1).
- **`mucservice`: a session can be let into a room without being shown its crowd.** `alone 1` in the member dict that a backend's `admit` answers has that session get its own occupant's presence and no other's, at the join and later; messages, reactions and chat states are not affected. It is each session's own, taken anew at every join. Without the key nothing on the wire differs. (tacky/xmpp/mucservice/README.md, "Alone")
- `groupcall leave` with a chat gives up the call being started there (`<StartFailed>` with reason `left`).
- `Attachment.outside`: the file's name, size and type came from outside the encryption (OMEMO 0.3); a host shows the name as unconfirmed.
- `MuxInvite.hats`: the hats an invite link gives, in `mux invite`, `mux invites` and a meeting's link (issue #163). 1.5.0-rc1 does not say them either.
- `MuxPreview.grant` and `MuxPreview.hats`: what a link makes of who joins by it, once the service sends it; empty until then.
- `file delete_upload`: takes a file this account uploaded off its server again, where the upload service offers it (xsf/xeps pull request
  1584, `urn:xmpp:http:upload:delete:0`); `unsupported` elsewhere. The key in an encrypted file's address never goes out.

Security
- **A build without Megolm sends nothing in the clear into a chat that was
  encrypted with it.** On a store used by a full build and then opened by one
  without `WITH_OLM=1` (the default since 1.5.0-rc2), such a chat was taken
  for an ordinary one. Writing, files, corrections, reactions and forwards
  there are refused with `{TACKY NOT_BUILT olm}` now, as in the other chats
  whose encryption a build lacks. (1.3.0 to 1.5.0-rc1 built with `WITH_OLM=0`
  have the fault.)
- **A server can no longer change or take back an encrypted reaction in
  somebody's name.** Since 1.5.0 a reaction goes inside the OMEMO 2
  envelope, but one in the clear, which the server can write, still
  replaced it. Now the store keeps who sealed each reaction: a clear one
  never replaces or takes back a sealed one of the same person, ours
  included, live or from the archive, in 1:1 chats, rooms and MUX
  channels, whichever comes first; and a sealed one is replaced only by
  one the same account sealed.
- Where a person sealed none on a message, a clear reaction to it is
  still taken, since clients before 1.5.0 and chats with an OMEMO 0.3
  device send them so; the server can write such a one. It is told:
  `Reaction.unsealed` names those of `reactors` whose reaction to an
  encrypted message came (or, ours, went) in the clear. Left out when
  there is none, and for reactions stored by an earlier version.
- Known limit: a sealed reaction changed or taken back later in the clear (on
  a device before 1.5.0-rc2, or in a chat whose encryption was switched off
  since) stays as it was for those who read the sealed one.
- Beside an OMEMO 0.3 ciphertext a server could give an encrypted file a preview picture, a description, a hash, a date and dimensions of its own, add a second file, make a file of sealed words or of a link, and name you in a mention. A file's name, size, type and length (and the animation mark) are now all that is read there, and only for a file whose address is in the sealed text (issue #160). 1.5.0-rc1 has the fault too.
- The hint of a spoiler beside an OMEMO 0.3 ciphertext is not read any more, only that the message is one: it is free text a server could write.
- A room invitation written beside a ciphertext (OMEMO 0.3 or 2, OpenPGP) no longer takes the place of the sealed words. 1.5.0-rc1 has the fault too.

Changed
- `shared audience` asks the server, and both it and `set_audience` say in `source` whose word the answer is: `server`, or `device` for
  this device's own last choice.
- `http request` takes `secret_body`: the body is a secret and is held to the same two rules, whatever it looks like. The library's own
  token requests use it, a call server's OpenID exchange too: that one is no longer sent over a certificate accepted only by an exception.
- **Reading messages costs what it did in 1.4 again.** 1.5 had come to spend about a fifth more time on each message of the archive than 1.4.6;
  the lookup of a node's children (`xsearch`), which every module makes many times a message, is done by the core extension now, 4 to 6
  times as fast. Drawing the chat list takes about half the time of 1.4.6.
- A refused upload slot (`slot refused: CONDITION`) carries the service's words after it, so an app can say that the storage for files is full.
- `message <EditRefused>` says what was refused in `change`: `edit`, `retract` or `reaction` (the last two are new). A host that shows its
  own words for it reads `change` first.
- `ox ensure` and `ox backup` answer {OX OFFLINE} whenever there is no connection, or it goes meanwhile, as `ox restore` does.

Fixed
- A device of the user's own that they had not verified could shut their
  verified devices out of what those share among themselves: trust decisions,
  chats' encryption choices, privacy choices, the Matrix cross-signing keys
  and the OpenPGP key. Once one own device was verified, another's copy on
  the server was skipped and never put right, and the verified devices took
  the store for empty. They now put their own copy back when they connect and
  when the user verifies a device.
- Nothing new is made over keys that are there but cannot be read: no second
  set of Matrix cross-signing keys, and no key backup against the user's
  "off", in the session that meets such a copy.
- Signing in was slow on an account with many devices of its own: the list of
  their trust was made anew at every change, for each of them over all their
  Matrix bindings, and once per signer of every sealed item; and while the
  sync store held one item it had refused, each new list made it read its
  whole verified tier again. The devices are now found by an index, and the
  tier is read again only when the trust or the key of a refused signer
  changed. On an account of about forty devices the library's own work at a
  sign-in fell to about a third. What was left was waiting for the server,
  and that is mended too (next entry): on a Prosody account with fifty devices
  the first catch-up ends 2.1 to 2.6 s after the connection where it took 4.5
  to 7.1, with about 100 requests before it in place of 226.
- Signing in on an account with dozens of devices of its own was slow on a
  server that answers one request at a time (Prosody): the keys of all of
  them, under both OMEMO versions, those of a contact's devices, and the
  synced data read again for each key that came stood in line before the
  message archive. They are now asked for once the archive has been read, or
  after ten seconds; our own OMEMO 2 keys come in one answer; and the synced
  data is read once. A message sent meanwhile still waits for the keys it
  needs and goes to every device. New devices may show their fingerprints a
  few seconds later at a sign-in.
- **A line written just after a room's service crashed and came back is no longer failed.** The room refuses it as from somebody outside
  while this device still thinks it is in; a gateway's and a MUX room's words for it were taken for a fault of the message itself. The
  line stays pending now, the room is asked at once whether it has us, and if not it is joined again and the line goes once. If it has
  us, the refusal was meant for the message, which fails with the room's words as before. The same when the server says that the room's
  service is not there. A line is held so three
  times at most, then it fails. A room that has just taken us is not joined again within a minute.
- **A room the user leaves while it is out is not joined again by itself**, and a message waiting for it fails with a word. The same when
  its bookmark is removed or its autojoin is switched off, here or on another device, and after a kick or a ban, until somebody joins it.
- **A message that mentions you in a MUX channel you never opened on this device now shows up.** With the channel's notifications at
  "mentions only" the service sends just those messages, and libtacky dropped them for a channel it did not know, or told
  `message <Mentioned>` and kept nothing. They are filed and told as `<New>` with `mentions_me` 1, so the chat has its last line and its
  counts, at the time it was said when it waited for the device. For such a channel `<Mentioned>` comes only when the message could not be
  filed; for other rooms nothing changes.
- **A new device reads the old OpenPGP messages once it has the key.** What it
  read before (with OpenPGP off, or without the account's key) stayed "cannot
  be read" after `ox restore`, also when the chat was fetched again. Now those
  rows open where they stand, with their edits, reactions and retractions, by
  themselves and a few at a time, whether the key comes by the code, from
  another device or with OpenPGP turned on. A host has nothing to call: each
  is `message <Edited>`, a receipt or an edit that is no message of its own
  `<Removed>`, each batch one `<CatchupDone>`; none is alerted for that was
  already told of as unreadable. Rows filed by earlier versions are asked for
  in the server's archive once more.
- A device that had already made an OpenPGP key of its own (`ox ensure -new 1`)
  opens the old messages too: `ox restore` with the earlier key's code is still
  refused there (`OTHER_KEY`) and the device keeps its key, but what was sealed
  to the earlier one opens in the same way. So after that error look at the
  chat again before telling the user that nothing came of it.
- Neither the log nor `error <Background>` can carry the OpenPGP secret key or
  its backup code when an error comes up while a key is backed up or restored.
- Very many old OpenPGP messages open over several sessions, each going on
  where the last stopped.
- `ox restore` answers `{OX NO_BACKUP}` only where the server says that there
  is no backup. One that could not be looked for is an error with the server's
  words and no code word (`{OX OFFLINE}` when the stream was lost), so do not
  tell the user then that there is none.
- `ox ensure`, `ox backup` and `ox restore` still under way when OpenPGP is
  turned off are answered with an error; they never were.
- The account's OpenPGP key reaches a device the user verified also when
  OpenPGP (or Delta Chat) is turned on there afterwards. `ox status` said
  `elsewhere` and `ox ensure` asked for the backup code until the next
  sign-in, with the key already in the device's store.
- OpenPGP turned off while an answer from the server is on its way raises no
  error any more.
- Delta Chat messages a device read while Delta Chat was off there open once it is turned on, the key is there and the account is connected.
- They open also in a chat with very much in the server's archive, over
  several sessions if need be, and such a chat holds up no other.
- A call started less than two minutes before Delta Chat is turned on rings
  then, as after any sign-in.
- In a Delta Chat group a message read late no longer puts an earlier key of a
  member back in place of a newer one.
- A call to a Delta Chat contact whose mail was refused went on ringing here
  until it ran out. It now ends at once as failed.
- In a Delta Chat group, a member you had added without ever writing to them
  (known from another group) could not leave: their own word on it was
  ignored, and they stayed in the list here.
- **An anonymous sign-in over SASL2 says its empty first message as XEP-0388 writes it**, an `<initial-response/>` with no text. It said
  "=", which is RFC 6120's way in `<auth/>` alone and still goes there; a server that holds to the text, Openfire's coming SASL2 for one,
  refused it with `incorrect-encoding`.
- **In a browser a Delta Chat message over about 48 kB opens, and ours goes.**
  Its ciphertext travels by link, and a browser worker refused both ways ("no
  transfer backend"): a contact's stayed "waiting" for good. It is now moved
  as a sealed file (`-transfer-sealed 1`), as Matrix's files are: the page
  gets ciphertext alone, by the `file <Transfer>` it answers already.
- **What a member writes in a Delta Chat group is shown though they are no
  contact.** With `messages_from_strangers` off (the default) such lines were
  dropped without a word, live and from the archive. They are now judged by
  the signature once opened: a member's, in that group, is shown. What the
  same person writes to the account alone is a stranger's as before.
- A Delta Chat text over 128 Ki characters is shown with a last line that says
  so and how long the whole was; it was cut without a word, and lost whole
  when one very long line followed a short one.
- A Delta Chat file whose message was taken back or deleted here before the
  file came leaves no bytes on the disk.
- **A correction made with no connection in an encrypted chat waits, as a reaction or a retraction does.** It was refused at once ("could
  not be encrypted: device list fetch in flight"). The message shows it at once; it leaves once, encrypted, when the keys are here, before
  what was written after it. If nobody can read it then, or the user switched the encryption off meanwhile, the message goes back to what
  it said, with `message <EditRefused>` (`-condition encrypt`).
- **A correction, a reaction or a retraction made with no connection is not lost when the app ends before the next one.** It is kept, and
  leaves once after the restart, in order with the messages before and after it, in 1:1 chats, rooms and channels, in the clear, under
  OMEMO and under OpenPGP. It does not go again when the server's archive or the room has it already, goes encrypted when the chat is by
  then, and does not go when the message was deleted here, taken back, or edited since on another device.
- A message still waiting for its keys that is corrected goes as it reads now, without a correction, and one taken back does not go at all.
- A retraction in an encrypted chat made with no connection waits for the connection; it went without encryption after 30 seconds.
- **Our encrypted reaction can be changed and taken back after an OMEMO 0.3 device joined the chat.** The change went in the clear alone,
  which those who had read the encrypted one refuse now. It goes in one message: encrypted for the OMEMO 2 devices, and beside it in the
  clear for the 0.3 one, which can read it no other way.
- **A `<delay/>` of the sender's own no longer passes the later holder of an occupant id off as the first.** Where a room gave somebody's
  occupant id to another person, a live message with an old `<delay/>` was judged by it, and a correction, retraction or reaction took
  effect on the first holder's messages. Only the archive's stamp and the room's own in the history of a join count now; any other such
  message is nobody's known.
- **A line in a room whose OMEMO switch is on and that never says what it is does not wait without end.** It fails `room_unknown` after 30 s
  of a live connection, as in a room not heard before, and its `error` names the switch; the room is asked again meanwhile. Such a line is
  never sent in the clear by a retry: `resend` with `plaintext` 1 alone does that.
- **A room's service that comes back late still gets the lines that waited.** The joins made by themselves are 10 and 30 minutes apart
  by then, so a line failed at its 30 minutes although the room would have taken us. The room is asked once more before that.
- **A message to a room's bare address is refused with words that name its chat**, `room@service?join` (errorcode
  `{TACKY_MESSAGE ROOM_ADDRESS}`): `send` and what sends through it, `send_file`, `send_album`, `forward`, `edit`, `react`. It was
  planned as a person's chat and failed "no devices on ... device lists". Only an address known here as a room's is refused; people at a
  gateway that also serves rooms, and roster contacts, are written to as before.
- A new device (or one that was away while the account joined a room on
  another) files the mentions in unopened MUX channels that it read in the
  archive before it had heard of the room.
- Reading and showing a message with very many marks, links or fallback spans
  costs less, and the number looked at is bounded (512 elements; 64 are kept,
  as before). Ordinary messages are read as they were. A part of issue #157.
- **A room converted to a MUX room keeps its alerts with MUX 0.4.0-rc2 too.**
  That service answers `mentions` as the level nobody chose, where it was
  `none`; the level the chat had here was then not carried over, and a room on
  "all messages" fell to mentions. (1.5.0-rc1 has the fault with such a
  service.)
- **A reaction changed or taken back while off line is no longer undone by the server's archive.** After a reconnect the archive's copy of
  our earlier reaction could take the place of the newer one, which then never left. The change is shown and sent; a later one from
  another device of ours still wins. (Also in 1.5.0-rc1, for a reaction waiting for its keys.)
- **A link corrected away before its message left no longer goes out as a preview.** A message whose preview was still being fetched,
  corrected to words without the link, carried the page's title and picture all the same. (Also in 1.5.0-rc1.)
- What waits in a room's private chat (a message not sent yet, a reaction) goes with it when the other person changes their nick; the
  reaction was dropped. (Also in 1.5.0-rc1.)
- A message written right after an open room was made private (by us with `muc set_config`, or by another owner) went out unencrypted, judged by what the room was before. It now waits until the room has described itself and goes encrypted. 1.5.0-rc1 and 1.4.6 have the fault too. (#158)
- A group call being started did not know of another call: a one-to-one call answered or placed before its room was made got the group call beside it, with an invite sent and the microphone open. The start is now given up, a room already made is left with nobody invited, and `<StartFailed>` says why. The same for a MUX voice channel whose join was not answered yet. 1.5.0-rc1 and 1.4.6 have the fault too. (#164)
- A group call being started no longer comes up on the next connection when the stream was lost meanwhile, and two starts in one chat make one call.
- **`shared set_audience` takes the right to read from everyone not chosen, whichever device gave it.** It took away only the readers
  this device had noted, answered success, and one allowed on another device read on. It now goes by the server's own list of both nodes
  (the items' and the bytes') and is an error when either cannot be read or changed. (Also in 1.5.0-rc1 and 1.4.6.)
- **A sign-in code in a JSON body is kept from a redirect's other host and from a certificate accepted only by an exception**, as one in
  a form body was. (Also in 1.5.0-rc1 and 1.4.6.)
- **A link, a code or an invitation whose address holds an invisible character or a text-direction override is refused**, in
  `account parse_uri` for every action and wherever else an address is read from one. (Also in 1.5.0-rc1 and 1.4.6.)
- **A second device no longer destroys a room the first has just made.** Openfire tells every session of the account that enters a room not
  configured yet that it made it (201), and the library, taking its own automatic join for the maker, gave the room up, which destroys it.
  It does so now only when neither the room's own answer nor anybody in it says that the room was there. (Also in 1.5.0-rc1.)
- After a server's clean restart the rooms are joined at once. They stood still for a minute: each had been asked what it is while the old
  connection was closing, and the question was not repeated on the new one.
- A message's text styling is worked out once, not some five times as it comes in, is listed and counted; it was most of what a long message
  cost. A message names at most 64 files by XEP-0066, as by the other ways.
- Adding somebody whose contact request waits approves it too. On a server without pre-approval (Openfire) it stayed unanswered, and the two
  were contacts one way only.
- **On Openfire the first of the messages that came while you were away was not shown.** It was stored, but the server gives its offline copy
  and its archive's times a millisecond or two apart, and the chat stopped at a gap in the history that was none. (Also in 1.5.0-rc1.)
- **A retraction that could not leave no longer shows the message as taken back.** Where nobody can read the retraction (OpenPGP; OMEMO with
  `retract_hint` off; Megolm) or the room does not take us, the message reads again as before and the host is told. In a Megolm chat a
  message reads as retracted once the redaction went.
- A reaction that was refused, or waited and could not leave, is put back with a word: `message <EditRefused>`.
- A message built so that the connection ended each time it was read, and with it every sign-in, as the archive brings it back, is skipped
  now like any other over the limits. A request whose answer is too large to read fails at once, as a passing fault. (Issue #157, a part.)
- A room muted for some hours, mentions kept, could stay silent long after the time was up while the app was closed: the server's list has no
  end for such a room. It is not put on the list now, and the device leaves its pushes out until the end. (Also in 1.5.0-rc1 and 1.4.6.)
- A chat unmuted, or made louder, just before the app is closed is told to the server at once, not two seconds later.
- Delta Chat: a member of a group whom you have no chat with no longer turns up as a contact with a request of his own, with messages from
  strangers off.
- While an open room is being made private (our `muc set_config`, or another owner's change) and has not yet said what it is now, a correction, a reaction or a retraction left unencrypted and a file or an album was uploaded unencrypted. All of it now waits for the room's answer, as messages do, and goes by it; `omemo chat_state` says `mode_pending` meanwhile. A file already uploaded in the clear by then fails, its link sent to nobody; tried again, it goes up encrypted. 1.5.0-rc1 has the fault too. (#158)
- After a reconnect that could not resume, a room whose join was still out is asked again whether it exists; an answer from the ended session could make us keep a room our own join had just created.
- A message written behind one that was taken back before it left went out only with the next one.
- Delta Chat: with strangers off, reading a group sent a read receipt to a member we have no chat with, by a mail to him alone, and the
  gateway then made him a contact. He gets none now; people we know get theirs as before.
- `message resend -plaintext 1` of a file that had gone up encrypted, a forwarded one too, sent its stored address, which carries the key,
  without encryption. It is refused now, as an album's was: nothing is sent, the row stays and its `error` says why. To send such a file
  without encryption, turn encryption off for the chat and send it anew.
- A call missed, answered on another device or declined there while this device was away no longer gets a second row, "missed", at the
  next sign-in on a server that keeps both an archive and offline messages (Openfire).
- Delta Chat: "messages from strangers" and "calls from strangers", when off, now hold for people who write through the mail gateway. Until
  now everybody was let in once the gateway itself was in the roster. A sender is let in when the gateway calls them a contact, or when they
  are in the roster, were written to first or came by an invitation. Anybody else's first mail is not shown but asks the user, once, as a
  contact request (`roster <Subscribe>` with `preauth` 0), about at most 20 new senders a day; after the yes what they wrote is there. Other gateways (Telegram) vouch for their users as before.
- A message the server's archive holds twice no longer comes back beside its correction, or after it was taken back (seen on Openfire).
- A slow answer to the question for the server's time no longer shifts the messages filed after it by some seconds, out of order.
- Four more places where one message could keep the client busy are bounded: a link repeated in the text beside its preview, mentions
  beside many hidden ranges, meeting links beside many files, and, with `muc_legacy_mentions` on, a room full of nicks that begin with
  ours. (#157)
- After a room's configuration changed, or it was made private while we were away, an error or a missing answer no longer counts as "still
  open": messages and files, one sent with no connection too, wait for the room's word and never go out unencrypted on the old one. 1.5.0-rc1 has the fault too. (#158)

Documentation
- docs/out-of-standard.md: everything of ours that no XMPP standard describes, on one page for people: what it does, why, and what somebody
  without it sees.

Tests
- The gate builds the default set too, as a third lane beside the two with
  every protocol.

## 1.5.0-rc1 — 2026-12-24

The first release candidate of 1.5, and its feature freeze: from here on only
faults are mended. (Betas 2 and 3 were never published; what they were to
bring is here.) A MUX room encrypted from its first line, reactions and voice
channels sealed, a locked phone that keeps strangers out, camera and screen
together, and messages that were lost, doubled or sent before a room had said
that it is encrypted. **By default a locked phone no longer rings for a
stranger** (under "Security"). OpenPGP and Delta Chat are in it as options,
off until an account turns them on; Delta Chat is experimental.

Breaking
- **Media in MUX voice channels is always encrypted; the way to turn it off
  is gone.** `mux create_channel` and `mux update_channel` with `voice_e2ee`
  `none` are an error (errorcode {TACKY MUX MODE}) and send nothing; take the
  switch out of the host's channel settings. A voice channel that is `none`
  already (made by an earlier version or another client) is still listed as
  such (`muxvoice channel`'s `e2ee`), but joining it is refused: a
  `groupcall <Warning>` with code `no-e2ee`, its `reason` saying that an
  admin can turn the encryption on, then `<Left>`. `groupcall join`'s
  `allow_downgrade` does not change that, and such a join is no longer
  `e2ee-downgrade`, so offer no "join anyway" for it. An admin turns the
  encryption on with `mux update_channel` `voice_e2ee` `pairwise`. A call
  under way stays encrypted whatever the channel says meanwhile, and ends
  rather than go on in the clear. Unencrypted text channels are not
  affected.
- **In a private group everyone now sees everyone's address.** Not
  libtacky's doing, but its hosts have to say it: from 0.4.0-beta2 on the
  service makes a private group's (and a team's) lobby encrypted unless it is
  asked not to, and OMEMO needs the members' addresses. Until then only the
  admins saw them. It is so for a group made by an older version of this
  library too.

Security
- `message upload_slot` is refused for a Delta Chat chat (`{CHATMAIL REFUSED}`):
  a slot would take the file unencrypted. Send it by path (`message send_file`).
- **A room that has never said what it is on this device takes nothing until
  it has** (in 1.4.5 too). On a new device a room is known by its bookmark
  alone: what was written before the room's first answer went in the clear
  once the room let us in, and its files had gone up unencrypted, though the
  room was a private one, where OMEMO is on by default, or a MUX room with an
  encrypted lobby. Now a message, a file, an album, and everything else with
  content waits until the room has said: a members-only room that shows every
  address gets it encrypted, any other in the clear as before, in the order
  written; the answer comes with the join, so a public room is no slower.
  Files are not uploaded before, and `upload_slot` and `upload_file` answer
  when the room has. `omemo chat_state` says `mode_pending` (`enabled` true,
  `peer_supports` `unknown`) and `omemo room_status` `enabled` with reasons
  `unknown`: draw neither a padlock nor an open one; `<ChatState>` and
  `<RoomStatus>` come when it ends. A room that says nothing for 30 s of a
  live connection fails what waited with the new `fail_reason`
  `room_unknown` (a MUX room's wait too, which said `encrypt`), an upload
  with words ending in `{MESSAGE ROOM_UNKNOWN}`; offline nothing fails for
  waiting. The user's switch is before the rule: with OMEMO switched off for
  the chat (`omemo set_enabled` 0, allowed while the room is unknown) it is
  written to in the clear at once. A room that answers that it does not do
  service discovery at all, while we are in it, goes in the clear; any other
  error and no answer are no answer.
- **A waiting message is judged when it leaves, not when it was written** (in
  1.4.5 too). One stored in the clear, by an older version or before the room
  turned private or OMEMO was switched on there, leaves encrypted when the
  room is one for OMEMO by then; if a file of it had gone up unencrypted it
  fails with words that say to send it again. `message resend` with
  `plaintext` 1 is still the user's way to send one message in the clear. A
  message written as encrypted never leaves in the clear, as before.
- **A chat set to OpenPGP lets nothing out another way.** `message resend` with `plaintext` 1 is refused for a row
  written under OpenPGP and in a chat set to it: the row stays failed and its
  `<Status>` has why in `error`, so offer no "send unencrypted" there; the way
  out is `ox set_enabled` 0. A message to one of the contact's devices (a full
  JID) follows the contact's choice. What was written before the choice and
  has not left goes under OpenPGP too (its `<Status>` says `encryption`
  `openpgp`), and a file that was going up in the clear fails, to be sent
  again. A room's direct invitation goes inside the encryption with its words
  and password, or is `muc <InviteFailed>` with the error `not-acceptable`. A
  call's or meeting's answer goes sealed or not at all, also where
  `allow_clear` was given. `message select_action` is an error there.
- **Receipts, read markers and retractions in an OpenPGP chat go inside the
  encryption, or are not sent**, whatever the servers name. `message retract`
  of a message sent under OpenPGP that cannot be encrypted is an error
  (errorcode {TACKY_MESSAGE RETRACT ENCRYPTION}) and the message stays. An
  edit or a retraction of one goes under OpenPGP also after the chat was
  turned off. Still in the clear, since a server has to read them or no
  envelope is meant for them: the id beside an encrypted retraction, for the
  server's archive (`retract_hint` 0 leaves it out), that the user is typing,
  and the signals that set up a call.
- A signed OpenPGP message brought back later no longer passes for new by a
  `<delay/>` its sender could have written: its time is held to our own
  server's stamp, or to the clock.
- A contact removed from the roster no longer learns that we are online by
  announcing a new OpenPGP key.
- An OpenPGP user id with a NUL in it is shown whole, the NUL replaced.
- **A certificate accepted for file transfers no longer replaces the one
  accepted for the connection, nor the other way round** (issue #155). A host
  name has one pin per use; the second used to take the first's place, and the
  first's certificate changing was then asked about as if it were new.
  `account <CertificateUntrusted>` says `changed` also when the known
  certificate is for the other use, and names that use in `previous_use`.
  `account certificates` may list a host twice, once per `pin_use`.
  `untrust_certificate` forgets both. What an older version stored is read as
  before.
- `omemo trust` takes the `fingerprint` the person was shown (issue #154).
  Under blind trust an undecided device's key can be replaced between the
  dialog and the tap; the call is then refused with {OMEMO
  FINGERPRINT_MISMATCH} and nothing changes, whatever the state asked for.
  Hosts should send it from every trust dialog.
- **A hostile OpenPGP key or message cannot hold the client**: sizes, parts,
  recipients, signatures, nested compression and passphrase costs are bounded
  before the work is done. No RSA, DSA or Elgamal secret key is ever made or
  taken. DSA, Elgamal, Ed448 and X448 keys, and RSA ones under 2048 or over
  4096 bits, are not read. Two advisories come with rPGP 0.22.1 and are let
  through in `audit.toml`: RUSTSEC-2023-0071 is in RSA's secret key operations,
  which are never done here, RUSTSEC-2026-0620 in code only a nightly Rust
  compiler builds. (rPGP 0.23 has neither, and needs three crates that exist
  only as pre-releases.)
- **A server cannot replay an OpenPGP message as a new one** or bring an old
  edit, reaction or pin back over a newer one: a signed message counts once, a
  change by the time its author signed. An envelope nobody signed, which
  anyone can make, is shown as untrusted and changes nothing of a sealed
  message, an app or a call.
- **A room that was encrypted with OMEMO here is never written to in the
  clear by what the room or its service says of itself later** (in 1.4.3
  too). When it is no longer members-only or non-anonymous, names itself a
  gateway or a clear channel, OMEMO stays on, a message written there fails
  `encrypt`, and only the user's `omemo set_enabled` 0 lets the chat go on
  in the clear; `omemo chat_state` gives the reason `room_was_encrypted`. So
  does a room the user switched OMEMO on in. A room never encrypted here, a
  gateway's and a public one somebody encrypts into go as before.
- **What is written to a MUX room waits until the room has said whether it is
  encrypted**, stored, over a restart and offline: then it goes encrypted, or
  as the chat's setting says into a clear one. A room that says nothing
  within 30 s of a live stream fails the line; offline nothing fails for
  waiting, in a channel neither. Files are not uploaded before
  (`upload_slot` and `upload_file` answer when the room has), and into a room
  that takes nothing in the clear a shared pin (`{CHATS ENCRYPT}`), a WebXDC
  update (`{WEBXDC ENCRYPTED}`) and a meeting's invitation or answer
  (`{MEETINGS ENCRYPTED}`) are never sent so. `chat_state` says
  `mode_pending` meanwhile.
- **What one stanza may cost is bounded further** (in 1.4.3 too): the
  thumbnails, pubsub events and status codes read of one message, every
  number by its length first, and what of a stanza goes into the log. One
  `muc#admin` set changes at most 200 affiliations or roles in
  `tacky::xmpp::mucservice`, and a `muc#maxhistoryfetch` that is empty or no
  number is refused there. `tacky::xmpp::isint`, `uint` and `isdecimal` read
  a number off the wire for any component.
- **One message can no longer hold the client for minutes.** Every span a
  message's XEP-0428 `<fallback/>`s name was looked up by walking its whole
  body, with no bound on their number: a message of a thousand spans over
  100,000 characters, from a contact or in a room, stopped the client for
  100 s, and again if the app was ended before it was through. At most 256
  spans are read of one message now; one that names more is shown whole.
- **A reaction in an OMEMO 2 chat is encrypted, in rooms and MUX channels
  too.** The servers saw every emoji, and which message it was for, in
  rooms, and in one-to-one chats unless both servers named
  `https://ns.another.im/hints/0#sealed-signals`. A reaction (a poll's vote is
  one) now goes inside the OMEMO 2 envelope wherever every device it is
  encrypted to is on OMEMO 2, whatever the servers name, when it is made,
  changed or taken back. Where one device, a member's or the account's own, is
  on OMEMO 0.3 alone, it goes in the clear as before, since 0.3 has nowhere
  for it. While keys are fetched it shows here and waits for them, over a
  restart too; where the encryption reaches nobody `react`, `clear_reactions`
  and `polls vote` fail and nothing is sent. Receipts and read markers go as
  before.
  Compatibility: 1.4.2 and 1.5.0-beta1 read sealed reactions, in one-to-one
  chats and rooms, live and from the archive. A client that cannot read OMEMO
  2 envelopes, or a device the message was not encrypted to, shows nothing: no
  text stands beside the envelope, so no "encrypted message" line and, on
  another.im servers, no push. A server whose push service counts every
  encrypted payload may wake the phone for one. A reaction in the clear is
  still taken after an encrypted one, because 1.4 and beta1 devices send
  theirs so; a server can therefore still make one up.
- **"No calls from strangers" holds on a locked device too.** With the main
  tier closed (`storage` in `call`) every caller rang, whatever
  `calls_from_strangers` said, and was answered `<ringing/>`, which told a
  stranger that the user is online. A stranger's call is now refused there
  without an answer and told to the host as `message <Blocked>` (`reason`
  `stranger`), so that one that rang by the push alone can stop. The rule
  is on unless strangers were allowed: an unset `calls_from_strangers`
  follows `messages_from_strangers`, whose default is off. Contacts,
  people behind a gateway in the roster and people the account wrote to
  ring as before; someone added or written to on another device since the
  lock rings after a look at the server's roster and archive (up to 5 s).
  Whoever none of them names is refused, also where one of them could not be
  read in that time. Such a call is not lost: it rings late, after its
  `<Blocked>`, if a later answer names the caller within the ring, and is
  otherwise judged again at the unlock, once the roster and the archive are
  read there: a missed call in the history (`reason` `stranger`) if the
  caller is known by then, and nothing for a stranger, as on an unlocked
  device. Until the main tier was closed once after
  the update, everyone rings. The walk's `message <CatchupDone>` comes
  after such a call is decided, so a host woken by a push alone that stops
  there loses no ring. Newly kept outside the main
  tier are the setting itself and the calls turned away in doubt: sealed, under
  keyed hashes of caller and call, 100 at most.
- **Nothing goes in the clear to a room that has not said what it is.** An
  address on a service known as MUX, a room's or a channel's, takes no words
  before its room has answered once: after an update, a restored backup, or
  while its server's rooms are being converted (`mux_encryption` `unknown`). A
  lobby encrypted in a way this version does not know is not written to at all
  (`unsupported`).

Added
- Camera and screen at the same time in one-to-one calls and Muji group calls too (issue #101), with a peer that says it takes two videos.
  The screen is a video of its own beside the camera's; `set_screen_share` starts and ends it alone, `set_video` turns the camera alone.
  Whether a call has both is `calls status -sid` `screen_with_camera`, `CallRow.screen_with_camera` and `<ScreenWithCamera>`; read it before
  offering both. Our screen's self-view is `CallRow.screen_preview` and `<VideoPreview>` `source screen`; the peer's is
  `<ScreenShare>` `mid` and `name`, `CallRow.peer_screen` and `peer_screen_track`, and in a group call the participant's `screen`.
  **Off until the host turns it on**: `-media-sfu-caps twoVideos` when Tacky is created, on the webrtc backend and on a page alike. Turn it on
  only with a call screen that shows the peer's second picture: a peer that shares this way no longer puts its screen in the camera's place.
  Without it nothing is announced and every call goes as before. The webrtc backend then shares on desktop Linux and shows a peer's screen
  everywhere.
- A disco feature of ours says that a client takes two videos: `https://ns.another.im/jingle/two-videos/0`
  (docs/protocol/jingle-two-videos-0.md). A peer without it gets what it got before: the screen in place of the camera.
- A page that said `twoVideos` gets `<MediaAddScreen>` and `<MediaRemoveScreen>` for a call's own connection too.
- tacky-media ABI 1.11: `tacky_media_set_screen_enabled` (optional), the shared screen's picture on or black, for a call on hold.
- An error reply can say what refused the request beside the message (issue
  #156): `["error", id, "text", {"condition": "forbidden", "type": "auth"}]`,
  and for an error of the library's own its code, `{"code": "CHATS ENCRYPT"}`.
  Only for a host started with `-error-detail 1` (`tackyd-json
  --error-detail 1`): turn it on once your reader takes a fourth element.
  A library before 1.5.0 does not start with the option.
  Without it every error reply has three, as in 1.4. `register <Error>` and
  `blocking <GatewayError>` always have the condition, the type and the
  server's text in fields of their own.
- `notify <Notify>` names a message's file (`file_kind`: picture, video,
  voice, audio, file) and its running time (`file_duration`, milliseconds), so
  a notice without text can be said in the reader's language. `notify
  <Sealed>`, on a locked phone, does so for messages that came in clear.
- **Calls with Delta Chat contacts** (module `chatmail`, since 1.5.0). A call with a contact of the mail gateway is
  an ordinary call for the host: `calls start`, `calls <Incoming>`, `accept`, `reject`, `hangup`, the same events,
  the same row in the chat; 1:1 only. Underneath it is three encrypted, signed mails as chatmail core 2.73 writes
  them (start with the whole SDP offer, accept with the whole answer, end), sent with `<mail expires='120'>`
  (mail-0.md). Both descriptions carry every candidate gathered, relays alone under `ice_relay_only`. The mail
  authenticates the call: a start mail rings only when signed by a key already known for the contact, an accept
  counts once and only from the contact called, an end only from the call's other side or our own other device.
  A call rings for two minutes from the signed Date (the caller's clock may be two minutes off), once per
  Message-ID across restarts; a start mail that did not come live rings only after the chat's catch-up, for the
  time that is left, or is a missed call.
- `chatmail judged` and `chatmail <Judged>`: how many mails are still being fetched or wait to ring, for a
  background job that a push woke.
- `calls <MediaOpen>` `candidate_channel` (the page's pc) and `createPeer`'s `candidateChannel` (the app's): the
  pc is of a call with a Delta Chat app and should speak its two data channels (`iceTrickling`, `mutedState`).
- The call module's signalling seam takes any module's driver (`calls AddDriver`); the Matrix call driver is one,
  unchanged in what it does.
- **Delta Chat groups go as today's app sends them**: a group message states who is in, who was removed and when, and the members' keys, so the
  member list settles whatever order the mails come in; its Message-ID no longer names the group to the gateway (`Mr.` everywhere; messages to a
  group therefore need gateway 0.2; an older one refuses them).
- A group's name is the one given last, not the one in the last message to arrive; who is removed goes by the key the message names.
- Being removed from a group by a current Delta Chat app is noticed. It was taken for a message to somebody else, and the group went on here.
- A member list written before its author heard of a removal brings nobody back.
- A message that could not be opened at first stands where it came in, and moves to when it was written once it opens: `message <Removed>` and
  `<New>` with one id, no second alert.
- Mails to a group from people nobody added are kept waiting within bounds: 200, 64 MiB, 14 days; then they stay the "encrypted message" notice.
- Somebody of the account's own domain is a Delta Chat contact when their key is known; without one a message to them fails rather than go in the clear.
- **Delta Chat invites of today's app are answered its way (SecureJoin v3)**, a contact's, both ways: every mail of the exchange is encrypted, a link
  without the invite number works, and our own codes say `v=3` beside the number an older app needs. Groups are still joined the classic way; a
  group's link without the number is refused (`{CHATMAIL REFUSED v3}`).
- **A Delta Chat contact with several mail addresses is one contact**, known by the key: messages go to every address they list, and what they write
  from any of them is in the one chat. Their app's notice of new addresses is understood and shown as nothing.
- A message that opened late, moved above what was read already, stays unread: `unread_again` has the new value `waited` (hosts that show a reason
  for it need a word for this one).
- `chatmail join` also answers `{CHATMAIL KEY_DIFFERS fpr}` where the contact's key was not verified (it asked for verified ones alone): a host that
  handles it needs no change.
- **Delta Chat: nothing is composed in the clear** but the legacy SecureJoin request. A message, file or sticker to
  a contact of the mail gateway of whom no key is known is refused before anything is written,
  `{CHATMAIL NO_KEY <address>}`. One written while an invite exchange with the contact is under way waits for the
  key: its row is `pending` with `fail_reason` `key`, stays over a restart, may be deleted, leaves in its order
  when the key is in, and fails after two days without one. In a chat that was encrypted, with the key missing on
  this device, a message is written and fails as before. What reads as a gateway's contact at a domain that has
  not answered yet is refused, `{CHATMAIL GATEWAY_UNKNOWN <domain>}`. `chatmail <NoKey>` is no longer sent.
- **Delta Chat: the account's own gateway** is the one its own server lists with the mail feature; rooms, joins,
  invites and hints about the user go there alone. Another domain that says the feature serves its own contacts
  and is sent nothing. `chatmail status` has `gateways` beside `gateway`; with two listed the choice is kept
  over restarts. A group stays at the domain its record names.
- **Delta Chat: a group's id keeps its case.** Two ids that differ only in case are two groups; a room's local
  part is the id's exact escape (a capital is `\xx`). Groups recorded before keep their address. The gateway
  must use the same rule (mail-0.md "Addresses").
- Delta Chat: a file without a caption no longer has its name as the message's words.
- Delta Chat: a received picture says its width and height, a video its length.
- Delta Chat: a file of more than about 140 kB, which Delta Chat sends as two mails, is one message: the words stand at once with the file's name and size, and the file takes its place when it comes.
- `jid escape_exact` and `jid unescape_exact`: a text as a localpart that stands for exactly that text, its
  case too (megolm-0 §1.1's rule, now the jid command's; megolm.tcl uses it).
- **`jid nick-safe NAME ?MAX?` and `jid nick-fold NICK`**: a foreign name as a
  room nick that a server with RFC 3454's tables (Unicode 3.2) routes, in the
  form the server hands it on, "" when nothing is left; and the form two nicks
  are the same by. The tables are read the first time a name is not ASCII.
- **`tacky::xmpp::component upload H service|slot|limit`**: upload slots
  (XEP-0363) for a component. It finds the service among the addresses given,
  keeps slots waiting while there is no stream or no service yet, asks again
  for one lost with its stream, and checks the answer.
- **`tacky::core::child`**, a package: a child process that speaks JSON lines,
  requests matched to answers by id, bounds both ways, an orderly stop with a
  deadline. The end is told once the child has gone.
- **`tacky::xmpp::share::read`, `::nodes`** (and `node`, `metadata`): the files a
  message shares, read from and written into its node: XEP-0447, 0446, 0385,
  0066, and 0449's sticker, every number and size bounded. The client
  keeps its own code for now.
- **A host's own C extension in tackyd**: a table `tackyd_packages`
  (`embed/tackyd.h`) linked with `dist/tackyd_main.o`; no copy of the file
  needed any more. `dist/embed-cflags` (in the packages:
  `share/libtacky/embed-cflags`) holds the flags the archive was built with.
- `tacky::xmpp::component handler H iq TYPE NS` (and `message`, `presence`): the
  handler there is now, the package's own too, to put one's own in front of it.
- `component disco H query ?-node N? ?-features {..}?`, `alias`, `unalias`,
  `serve`, `unserve`, and `remove identity|form|items` beside `remove feature`.
  The README shows a disco#info that depends on who asks.
- `-uri U` for `component error`, `component fail` and `::tacky::xmpp::fail`: the
  new address of a `gone` or `redirect`, a JID or a URI, checked and escaped.
- `component send H NODE -queue 0`: 1 when a ready stream took the stanza, 0
  when it was dropped for want of one; never sent on a later stream.
- `component new -addressing mark|drop`: messages and presences whose `to` is not
  the component's marked (`misaddressed 1` in the node) or dropped; the default,
  `deliver`, is as before.
- **A backend may put nodes of its own into an occupant's `<item/>`**: the member dict's `item` (MUX marks its guests there). They add
  to the item and cannot replace what the service writes in it.
- **A groupchat can name its sender's real address**, for the OMEMO clients of a non-anonymous room: ROOMINFO's `sender_jids 1`, off
  unless given, and only in the copies to receivers whose member dict says `sees_jids 1`. `post`, `-audience` and `reflected` get the
  stanza without it. A history the backend hands over loses its addresses for an asker who may not see them.
- **What a client writes of muc#user in a groupchat is taken out at any depth**, in a message it forwards too.
- **OpenPGP for XMPP is back (XEP-0373 and XEP-0374), as an option of each
  account, off until you turn it on.** `setting set -acc A -key
  openpgp_enabled -value 1` makes the module `ox`; while it is off nothing of
  it is loaded, advertised, published or fetched, and its methods answer
  `{TACKY MODULE_OFF ox}`. What a host needs:
  - `ox set_enabled -jid J -value 1` writes one contact's chat under OpenPGP;
    the first message makes the account's key and reads the contact's.
    Replies, edits, reactions, retractions, receipts, pins and files go
    inside the encryption. `ox chat_state` says whether a message could go
    and why not. **A chat set to OpenPGP never goes in the clear or under
    another encryption**: what cannot be encrypted fails (`fail_reason`
    `encrypt`, the reason in `error`), also after OpenPGP was turned off. (An
    edit or a retraction of an earlier OMEMO message goes as that message did.)
  - Rows have `encryption` `openpgp` and `sender_fp` `pgp:<fingerprint>`;
    `untrusted_sender` when no key known of the sender, or none the user lets
    count, signed it. An edit's time (`edited_ts`) is the one its author
    signed.
  - `ox trust_list` and `ox trust` are the contact's keys and the user's word
    on them, by OMEMO's rule: all are used until one is trusted. A key its
    holder revoked (`revoked`) is never used again; an expired one, or one
    nothing can be encrypted to (`encrypts` 0), is left out of a send. With
    no other key `ox chat_state` says `peer_key_unusable`.
  - `ox status`, `ox ensure`, `ox backup`, `ox restore`: the account's key,
    one for all its devices. A device the user verified gets it through the
    sync store; for any other, and after a restored account backup, which
    leaves the key out, there is the 24-character code. `ox ensure -new 1` is
    for a key that is lost. Events `<State>`, `<Enabled>`,
    `<TrustList>`.
  - Rooms are not covered, nor the chat with oneself; files are uploaded,
    never sent directly. Say to the user that OpenPGP has no forward secrecy:
    whoever gets the secret key reads every earlier message.
  - A key a 1.3 beta left on the server is taken off it at the first connect
    while OpenPGP is off; turned on, it is the account's key again.
  - Not yet tried against a real server or another client; the messages are
    read and written by GnuPG 2.4.
- **Build option `WITH_OPENPGP`** (default 1): the crate `tacky-openpgp` over
  rPGP 0.22.1 and the package `tacky::openpgp`; at 0 nothing of either is in
  the library. `library version` and `tacky_protocols()` name `openpgp`. A
  host of the browser build registers `Tackyopenpgp_Init` and links
  `libtacky_openpgp.a` when `TACKY_BUILD_OPENPGP` is 1. For Tcl programs: what
  the 1.3 betas had as `tacky::crypto::openpgp` is `tacky::openpgp`, and
  `tacky::xmpp::chatmail::ox` is `tacky::xmpp::ox`.
- **Delta Chat is back** (module `chatmail`, https://ns.another.im/mail/0,
  docs/protocol/mail-0.md), a module of its own over OpenPGP: a build option
  (`WITH_CHATMAIL`, which needs `WITH_OPENPGP`; the protocol `chatmail` in
  `library version`, `TACKY_PROTOCOL_CHATMAIL` 0x100) and off until an
  account turns it on (`setting set -acc A -key chatmail_enabled -value 1`;
  its OpenPGP key, `ox`, comes on with it). Off, there is no module and
  nothing is loaded, advertised, asked or published; its methods answer
  `{TACKY MODULE_OFF chatmail}`. 1:1 chats, groups, files, albums, forwards,
  replies, edits, retractions, reactions, receipts, the chat's timer and
  SecureJoin invites both ways, as in the 1.3 betas, and since then:
  - nothing goes in the clear into a chat that was encrypted, whatever this
    device knows of the contact's key: the message fails (`openpgp`), and
    with the module off or its gateway unknown it is refused
    (`{MESSAGE CARRIER_OFF chatmail}`);
  - what a mail teaches (keys, members, SecureJoin steps) is learnt from the
    archive too, once, in the order of the signed dates: a group or an
    invite answered while the device was away works, and a replayed or late
    mail undoes nothing;
  - a contact's changed key is told (`<KeyChanged>`); a cleartext header
    replaces no key; a verified contact's key is replaced only by the user's
    word (`chatmail accept_key`, `chatmail join -replace_key 1`,
    `{CHATMAIL KEY_DIFFERS fpr}`);
  - a group's members are stated by contacts the user knows, not by a
    stranger's mail (`{CHATMAIL GROUP_UNKNOWN}`); groups of today's Delta
    Chat, which names them only inside the encryption, land in their room;
  - a signature counts only for whom the mail is written to, a clear marker,
    reaction or timer does nothing to encrypted messages, and an old
    correction takes nothing back;
  - meetings, group calls, polls, contact cards and mini-app updates are
    refused in an encrypted mail chat, with the module off too;
  - a mail that came before the account's key, or whose ciphertext could not
    be fetched, is a placeholder (`unreadable` `waiting`) and becomes the
    message in its place later; a live one still being fetched is not lost
    with the process;
  - strangers' mail obeys `messages_from_strangers`; who answers an invite of
    ours gets through;
  - mails of a chat leave in the order they were written;
  - one hostile mail is bounded (48 MiB, 32 times its ciphertext, 128 parts,
    2 MiB of headers, 1000 addresses): a boundary of dashes held the 1.3
    betas' reader 22 s.
  - **experimental**: it has been tried with neither a real Delta Chat client
    nor a real gateway, and its groups were rewritten last. There are no calls
    yet. A member whom Delta Chat removes may still see the group as theirs,
    and an old list can bring a removed member back. Turning it on publishes
    the account's OpenPGP key. A device with the module off, or an older
    version, on the same account can write to such a contact in the clear.
    Until a SecureJoin a contact's key is taken on first use through the
    gateway, and an invite code lets in whoever holds it for 7 days.
- A module may carry a kind of chat its own way (message.tcl "Carriers") or
  be there only when an account turned it on (client.tcl `OPTIONAL`), with
  nothing of its name in the message module.
- **A chat's own notification level can be taken away** (issue #149).
  `notify forget {acc, chat}` removes it with a mute's end and its quiet
  setting, on the account's other devices too: a room follows its
  bookmark's setting (XEP-0492) again. `notify get` says where the level
  comes from (`source`: `own`, `bookmark` or `default`), and
  `bookmark_newer` whether the bookmark was changed after the own level was
  chosen. False for a level chosen before this version. The handbook now
  says that `sync <Synced>` and the session's first `bookmarks <Changed>`
  come in no promised order.
- **Camera and screen at the same time in a MUX voice channel and a
  MatrixRTC call (issue #101).** On the webrtc backend a shared screen took
  the call's one video sender, so it could be shared only in a call joined
  without the camera, and the camera could not be turned on while it was.
  The screen now has a video track of its own beside the camera's, where
  the backend captures a screen (desktop Linux): `groupcall
  set_screen_share` works with the camera on or off, `groupcall set_video`
  turns the camera alone, either can be started or stopped during the call
  without touching the other, and a share that ends by itself, cannot
  start, or is taken down by the server ends alone. Its frames are
  encrypted as the camera's. The screen's self-view is the new
  `screen_preview` of the call's `<State>`; `preview` stays the camera's.
  The page's backend (and the browser build) already shared both; the host
  app's media and the datachannel backend do not.
- **`calls status` says `screen_with_camera`.** 1 where a call on an SFU
  takes camera and screen together (the page's backend, and webrtc where it
  captures a screen), 0 elsewhere: read it before offering both. Without it
  `set_screen_share` with the camera on is an error, as before.
- tacky-media ABI 1.10: the capability `screenTrack`,
  `tacky_media_add_screen_track` and `tacky_media_remove_track` (optional
  symbols, libtackymedia_webrtc's); `tacky::media addTrack -source screen`,
  and `removeTrack` on a native backend that declares the capability.
- **`http request` takes a `proxy` (issue #152)**, for a request of no
  account: a host's own web sign-in can go through the proxy the user
  entered for the account to come. The same form and check as `account
  add`'s. Redirects go through it too, the host is named to it, and a bad or
  dead proxy is an error, never a direct request. With `acc` the account's
  own route applies. In the browser build, where the page makes the
  requests, a proxy is refused.
- **`history status` lists the account's outdated devices** (`outdated`:
  `device`, `jid`, `label`), those `history <DeviceOutdated>` tells of only
  once, for a host that missed the event.
- **One-time keys with a claim service that is not the server**
  (megolm-0 §4.1). On a server without the claim service, an entity its
  disco#items lists with `https://ns.another.im/megolm/0#claim` (the
  lowest JID of several) is the account's claim service: the device
  publishes its pool for it, retracts the keys its `<claimed/>` messages
  name, asks it at every connect which ones it handed out, and tops up,
  two hundred new keys a day at most. A claimer whose peer's server
  answers `service-unavailable` asks the service that server lists before
  the live claim and the fallback key. A pool key a pre-key message used
  is retracted when its item is still there, and a pool a listed service
  had is replaced before another claim service gets one. With a server that has the
  claim service it stays the one used.
- **A MUX room can be end-to-end encrypted from its first line** (mux-0 6.4,
  a service of 0.4.0-beta2 and later). `mux create -encryption omemo|none`
  chooses it for good, offered where the service's policy says so
  (`MuxPolicy.encrypted_lobby`; `create_by_presence` is new beside it); a room
  made otherwise than asked is the error `mode_mismatch`. The room's own chat
  says how its messages go wherever a channel's did: `ChatEntry.mux_encryption`,
  `mux room`, `mux channels`, `MuxCreated`, `MuxJoined`, `MuxPreview`. Known as
  encrypted, it stays so on this device, whatever the service says later
  (`<ModeConflict>`).
- **A group in which some encrypt and some do not**, once its server moved its
  rooms to MUX, goes on being encrypted into from here. The host may ask the
  user once: `ChatEntry.mux_lobby_choice`, `<LobbyChoice>`, `mux lobby_choice`.
- **A converted room goes on alerting as before**: nobody is subscribed to
  anything in it at first, so the first device to come sets the level its chat
  had (every message, mentions, or none).
- **`mucservice`: rooms made by presence (XEP-0045 10.1), where the backend
  offers them.** Its `admit` answers `created 1` for the join that made the
  room, which gives the creator 201 beside 110, and `room` says `locked 1`
  until the owner's form is submitted. Until then the room is its creator's
  alone: everybody else gets item-not-found for every request, the creator's
  messages are not-acceptable, and nothing is archived. An empty submit (an
  instant room) reaches the backend's `configure` and a cancelled one its
  `destroy`; 104 follows every submit that unlocks the room, with 172 when it
  became non-anonymous. The form may be asked for right after the join. A
  backend that offers none of this is served as before. The memory backend
  has `creating`.
- **`mucservice`: under `-judge backend` the backend may say who changes which
  setting** (ROOMINFO `configurable`): the owner's form then shows those
  alone, to a moderator too. Without the key the form is an owner's, as
  before; to destroy the room stays an owner's.
- **A component can be given several addresses of its server.**
  `tacky::xmpp::component new`'s `-host` is a list of `HOST`, `HOST:PORT` or
  `[V6]:PORT` (`-port` for those that name none): a cluster's nodes, tried
  in order, the wait of `-backoff` once each has been tried; a stream that ends
  goes on at the next. A refusal (a wrong secret, an unknown host) stays
  fatal and is not looked for elsewhere. `status`'s `address` is the one in
  use. A single host works as before. `-connect-timeout` counts for each
  address: with several, set it lower than its 20 s.
- **`-answer-policy`: a component's host is asked before the package answers
  by itself** (ping, version, time, disco#info and disco#items, bob, ad-hoc
  commands). The callback gets the asker, the address asked, the namespace
  and get or set, and answers `serve` or a stanza error condition with an
  optional text; an error in it refuses.
- For gateways: `jid escape` and `jid unescape` (XEP-0106); `gateway_jid`,
  `gateway_user_id`, `gateway_room_jid`, `gateway_room_id` and `user_jid`
  in `tacky::xmpp::megolm`; and
  `tacky::xmpp::component disco H remove feature`.
- **`calls list` tells what a screen made anew in a call has missed**: `since`
  (when the call first connected, as `<Active>`), `video_track` and
  `video_preview` (the `name` or `id` the last `<VideoTrack>` and
  `<VideoPreview>` told). Each is left out while there is none.

Changed
- With a peer that takes two videos, of two sides that add video at the same moment the caller's goes through and the other's follows
  (XEP-0166's tie-break), and an ICE restart waits for a content-add on its way. With any other peer nothing of a call's exchange changed.
- In a Muji call `set_video` off leaves a shared screen on while a participant has it beside our camera; with none, it ends the share as before.
- **A message refused because its sender's identity key changed says so.**
  `Message.unreadable` is `key_changed` for it, and so is `unreadable` in
  `notify <Notify>`. It is a warning; the other values are not. Until now such
  a row had no `unreadable` at all and could be told only by its words. It
  stays a row of its own that counts as unread, is the chat's preview and
  alerts like a message, and it is never part of a day's count of unreadable
  messages. Rows stored before stay as they are. A host that hides or greys
  rows with any `unreadable` value should show this one as a warning.
- **A mute of a chat that had no level of its own leaves none behind**
  (issue #149), whether it ends by itself, by `chats mute` with until 0 or
  by `chats unmute`. Before, the room never followed its bookmark again.
  A 1:1 chat that was quiet before the mute is quiet again after it. A
  mute set by an older version still leaves a level.
- **The end of a mute is told**: `notify <Settings>` and one chat list
  `<Item>` when a mute ends by itself, at that moment or at the next start.
- **A refused `adhoc list` or `adhoc execute` always names the stanza
  condition (issue #150)**, in parentheses after the server's text: `Node
  not found (item-not-found)`. It was there only when the server sent no
  text, so a host could not tell "no commands here" from "could not ask"
  without knowing each server's words. A XEP-0050 condition follows in
  parentheses of its own. The refusals of the requests that run such a
  command (a room's hats, `register invite` and `create_account`) end the
  same way.
- **The first line to a room never seen before waits until the room has said
  what it is** (its disco#info, which every join asks). It may be a MUX room
  that takes nothing in the clear (mux-0 §6.4). The wait ends with the answer,
  an error, or the request's timeout, and the lines go in their order. A room
  seen before waits for the join alone, as until now. Nothing to do for a host.
- In a room our join made (201), a line sent while the first configuration is
  on its way waits for the room's answer to it and for the disco#info after it.
- **A Matrix user's JID behind a gateway (`u%srv@G`) is written by one exact
  rule**, now in docs/protocol/megolm-0.md §1.1: every byte but a-z, 0-9 and
  the punctuation a server leaves alone is `\xx`, capitals and letters outside
  ASCII too, and a `#` or `!` in front, which is a room's. `@Bob:srv` and
  `@bob:srv` were one JID before, and `@#x:srv` had a room's. A JID there that
  is not written just so belongs to nobody, so that no one can stand beside a
  contact as a second one. A gateway must write the same: `Bob%srv` is read as
  `@bob:srv`, and a raw letter outside ASCII as no user.
- **A call to a Matrix user in a chat that is not encrypted is an ordinary
  call.** It goes as XEP-0353 and Jingle, which the gateway translates, and
  such a call from them is taken; before, it was sent as plain Matrix events
  (`m.call.*`). In an encrypted chat the call's events stay inside Megolm, as
  before, and nothing of a call goes in the clear: a chat not known to be
  encrypted is asked about first, a call offered in the clear in an encrypted
  chat does not ring, and one whose chat is encrypted before its session
  begins fails (`<Failed>`, "the chat is encrypted now"). A gateway that
  announces only the events, and whose users announce no XEP-0353, gets the
  events as before. `callable` is also 1 for an unencrypted chat with a
  gateway's user who announces calls. On an ordinary call through a gateway
  `gateway` is `matrix`, and there are no emoji to compare, as with any
  gateway. Nothing to do for a host.
- `calls start` to a Matrix user can now answer a sid and then tell
  `<Failed>` where it was an error before: when only the gateway's answer
  says that the chat is encrypted and it takes no calls there.

Fixed
- **What is written while an account is switched off is sent when it is on
  again** (`account disconnect`, then `connect`). A plain message stayed
  pending until the app was restarted, and an edit, a deletion or a reaction
  was shown as made and never sent. A call started meanwhile does not ring
  later.
- An OpenPGP message written while the contact's key was still being read is
  sent when it is in, or fails with a word; it stayed pending for good.
- A line written in a MUX room's encrypted lobby before the room had let us in
  waits for the member list, and is not sealed for our own devices alone.
- **A message written to a room this device is not in is no longer lost without a word.** After a server restart a group chat service
  may be back later than the server, and refuses the automatic join meanwhile. What was written then went out, was refused, and nobody
  heard of it. For a room bookmarked with autojoin such a message now stays pending while the service is away, and leaves once,
  in the order written, when the room has us; over a restart of the app too. It fails with the room's words when the room refuses for
  good (banned, members only, gone), when the user leaves the room, and 30 minutes after
  the first connection that found the room out, however often the connection drops and over a restart of the app. It can be edited, deleted
  or sent again while it waits. Private messages in rooms, reactions, corrections and retractions wait the same way.
- **A message the room may have is never sent a second time on a guess.** One whose echo was lost with the connection is looked up in the
  room's archive first, also when the session replays it. A room without an archive is asked by the history of the join; where that says
  nothing the message fails `delivery`, for the user to judge.
- **Rooms are joined again sooner after a server restart**: 5, 15 and 30 s after a service that is not there, then as before, each wait up
  to half as long again by chance, so that a server's users do not all come at once. Writing into a room that is out joins it at once.
- An encrypted room's members, and what a room is, are waited for from the join on, not from the moment the message was written: in a
  Megolm channel whose service was away it failed after 30 seconds.
- Hosts: a line may stay `pending` for minutes where it used to turn `failed` (`not-in-room`) at the refused join. `bookmarks <RoomState>` says `error` or `joining` meanwhile; showing that beside the pending line explains it.
- **Calls with Matrix users on an account's first connection.** A Matrix gateway found by the walk of the server's services was not noted as one that carries calls until the program was started again: its chats said `callable` 0 and `calls start` in an encrypted one was refused.
- **Edits, replies and reactions of ours in encrypted Matrix chats show as such in Element.** An encrypted event for a Matrix gateway carries its `m.relates_to` in the clear beside the ciphertext, as Matrix has it: before, Element Web showed an edit as a message of its own, a reply without what it answers and a reaction not at all. An event of others whose relation stands there alone is read by it, an edit only when its sender sealed it as one.
- **What the servers see of that is a change.** In an encrypted Matrix chat a reaction's emoji, and which message a reply, an edit or a reaction belongs to, are now visible to the gateway and the homeservers, as with Element; before, they went encrypted. What a message or an edit says stays encrypted. Encrypted chats between XMPP accounts are not affected.
- **Two accounts of one server in an encrypted Matrix room read each other.** Their keys were asked of the gateway, which serves other homeservers' users alone; they are read at the account's own JID now.
- **The archive on a new device.** Matrix messages a new device read before the account's gateway was known were given up as unreadable; they wait for their keys now, so that the account's other devices and the key backup open them.
- **A MatrixRTC call going on when the app starts is seen.** The state the gateway sends right after the connection was dropped until its features had been read.
- **Calls with Element Call: its sound and picture arrive.** Its call keys are 16 bytes long and were dropped as malformed; Element Call saw us, we did not see it.
- A profile can be saved and read on a server that keeps vCard4 over PEP and
  offers no vcard-temp (issue #153): `vcard set`, `get`, `set_name`,
  `set_nick` and `set_fields` use the vCard4 item alone, and the avatar's
  vcard-temp copy, which has nowhere to go there, is no failure. A card that
  could not be read for any other reason is still never written over.
- `groupcall set_video` off ends a shared screen for the whole call, also
  when nobody carried it yet: a participant who joined afterwards was sent the
  screen (issue #139).
- A message moderated on Prosody (mod_muc_moderation) names its moderator
  (`moderated_by`), which was empty, and is told once: `message <Retracted>`
  came again with every history page that held it.
- A file sent directly right after a sign-in waits for both of the contact's
  device lists, so its key goes under OMEMO 2 to a device that has it.
- **An OpenPGP key whose primary key only certifies** (often GnuPG's), brought
  in with `ox restore`, signs with its signing subkey: other clients could not
  check what we signed with it. A message signed by a primary key that may not
  sign now counts as signed by nobody (`untrusted_sender`).
- A message waiting for its signer's OpenPGP key to be read is no longer lost
  when the app ends meanwhile.
- **A member in none of a MUX room's channels hears at once that it was removed or banned, or that the room was destroyed**
  (issue #143): with MUX 0.4.0-beta1 and later, by the room's headline. The ban that is learnt at the
  next connection only: `mux <Left>` says `banned` there, no longer `removed`, for a public room of MUX 0.4.0-rc1. A private room
  does not say why.
- **A voice channel's join the user gives up no longer holds a place in the call.** The service had given out a token by then and
  counted the user as joined until that ran out. It gets a `<leave/>` as soon as it has answered the join; the answer starts no call.
  Not when a new join for the channel is on its way, and not when the user is in the call by another device.
- A locked device with strangers shut out no longer tells of an invitation
  that only names the inviting room itself, from a service the account does
  not know; the unlock judges it as before.
- An invitation's password goes to the room it invites to, and to a MUX
  room's address only where the service says it is a MUX one.
- An occupant id a room gives to somebody else is told apart in the room's
  archive too, not only live: its new holder's archived edits, deletions and
  reactions do not reach the messages of the one before.
- The first message of a new room member is opened after a restart also when
  the member's address has letters outside ASCII.
- A reaction made while a MUX room has not said yet whether it is encrypted
  is sent after a restart too. Before, it was shown here and never sent.
- At most 500 channels of one MUX room are kept; a channel that was only ever
  listed leaves the store when its room takes it off the list or is left.
- On a locked device the nick (`muc_legacy_mentions`) is looked for in the
  first 16384 characters of a room's message.
- **No false "1 encrypted message cannot be read on this device" where an edit
  was.** After a restart the archive's copy of an edit, a deletion, a reaction
  or a poll vote that had been read already was opened once more. Its key was
  used, so it counted as unreadable. Such messages are now remembered once they
  took effect, under OMEMO 2 and 0.3, in 1:1 chats, rooms and private messages
  of rooms.
- Notices of this kind that an edit left behind disappear at the first start,
  where it is certain that the edit was applied. Those left by a deletion or a
  reaction cannot be told from real ones and stay.
- A program run by `tackyd` can turn Delta Chat on: it did not know that the
  build has it, and `chatmail_enabled` did nothing. `openpgp_enabled` or
  `chatmail_enabled` 1 in a build without the module is an error now
  (`{TACKY NOT_BUILT openpgp}`, `{TACKY NOT_BUILT chatmail}`).
- **The first message of a new member is no longer lost.** A message from an
  OMEMO device this one did not know yet stayed "no key for this device yet"
  for good, though the key was fetched a moment later. That could happen to
  the first words of anybody who had just joined an encrypted room. The
  message now waits: its row says so (`Message.unreadable` `sealed`), is not
  counted as unread and does not alert. It opens in place (`message <Edited>`)
  with one alert when the key is in. It waits over a restart too, and also
  when it comes from the archive, in 1:1 chats and in a room's private chats.
  After a day without a key it becomes the placeholder it was before. A forged
  message gains nothing: nothing of it is read or spent while it waits.
- `file cancel` also stops an upload that waits for a room to say whether it is
  encrypted (`message upload_file`, a sent file or album). Before, it did
  nothing and the upload started later.
- "Not everyone here encrypts. Keep encrypting your messages?" is asked once
  per account when it was answered with yes: the answer reaches the account's
  other verified devices. A dismissed question may still come on each device.
- **No message of an encrypted room stays unread, and no empty bubble, after a
  restart** (in 1.4.4 too). What the newest page of a room's archive could not
  open in its turn was passed over by the room's own settle: a message could
  stay unread for good, and an edited one came back as an empty bubble.
- **A component that is told much and says nothing stays connected on
  Openfire.** Its keepalive counted from the last read alone, so one that
  kept reading never pinged, and Openfire closes a component it has read
  nothing from for six minutes. On a component's stream the interval now
  counts from the last read or the last write, whichever is longer ago.
- **An ad-hoc command's form shows in Cheogram and Monocles**, also where the
  stage has a note: both draw the first of the two alone, and a component
  wrote the note first. A step of a command that has ended or is not running
  is refused with words for the user beside the condition.
- **A Matrix one-time key's id is never published twice with different
  keys.** The Olm account was stored only once the server had answered a
  round of pool keys: a crash or a kill before that made the next start
  publish the same ids for new keys, and a session a contact opened with the
  first key could not be read. It is stored before they go out now.
- **Every device of a member follows a MUX room's channel list, and one that
  was offline hears that it may have changed.** Only the device that joined
  or created a room natively took the room's notifications of a channel made,
  renamed or removed; the account's other devices, and a member by any other
  way, never heard of one. A device follows the list now once the service
  says that we are a member (`mux room`, `mux permissions`, the room's own
  presence, the question at a new connection). `mux <ChannelsChanged>` with
  `changed` and `removed` both empty says that the list may have changed
  unheard: on a new connection to every room we are still a member of, and
  when this device begins to follow one. A host that has read `mux channels`
  for the room reads it again; nothing is asked of the room for the event.
- **A MUX membership that ends is told at once on every device.** A device in
  none of the room's channels learnt that we were removed or banned, or that
  the room was destroyed, only at its next new connection. A service that
  tells our account itself (MUX 0.4) is heard now: the room is asked whether
  it is so, then `mux <Left>` comes with the reason and the bookmarks go. A
  leave on another device of ours reads `left` there, no longer `removed`.
- **A release without its browser package no longer passes for a whole one.**
  `release` run directly in the EL9 image left `libtacky-wasm` out unsaid;
  it stops now unless `WASM=0` asks for that. `make release` was right and
  is unchanged. `tools/release/glibc-floor.sh` with no file to check fails.
- **A room's encrypted timer, retraction or reaction already read live is not
  opened again from the archive**, where it stood as an empty line in the
  chat until the catch-up reached it.
- **Messages a locked device has no key for can be counted.** `notify
  <Sealed>` told the first such message of a chat and was silent about the
  next ones until the chat was read. Each is told now, the later ones with
  the new field `quiet` 1: count them, raise no new alert. The unlock counts
  the same messages in the chat's `unread`. An encrypted message with no
  archive id that a resumed stream hands over twice is told once.
- A chat read on another device whose `<displayed/>` marker names a message
  this device cannot read, one of a day's run of them, is read here too; it
  stayed unread on a server without an archive.
- The chat list `<Item>` after a call that gives a room its first level of
  its own (`chats mute`, `chats unmute`, `notify set`), and at a start,
  showed the bookmark's level (issue #148).
- `chats mute` with until 0 told `notify <Settings>` with the mute it had
  just ended (issue #151). It tells the level that holds after the call.
- **A LiveKit publisher makes one offer at a time.** The camera added to a
  call and a shared screen asked for an offer while an earlier one was
  still unanswered; the answer to the first was then applied to the
  second (an error in the log and a delay), and a connection to the call's
  server resumed after a drop forgot an unanswered offer, so what it
  carried was never sent. One offer is now out at a time and the next
  waits for its answer, at most 10 s; a resumed connection makes the
  unanswered offer again; an answer the server names for an older offer is
  not applied.
- **A camera turned on just before or after a screen share is no longer
  said to have failed, and one that did fail can be tried again.** In a
  MatrixRTC call or a MUX voice channel on the page's backend (since
  1.3.0), a camera added to a call while a screen was being shared was
  judged by how many videos the next offer carried, against the screen
  shared by then: an offer made before the screen was there, or the
  screen's own, left the camera off with a warning while the page went on
  capturing it. The camera is now judged by the lines the offer itself
  names. A camera that really could not be added (permission refused) was
  asked of the page once per call; it is now asked again on the next
  `groupcall set_video`.
- **Ending a call whose video is encrypted for a media server no longer can
  end the process.** On the webrtc backend a call closed while an encrypted
  video frame waited to be sent, more likely on a loaded machine, could
  abort in libwebrtc: a thread of its own waited for itself. MatrixRTC,
  LiveKit and MUX voice calls with video were affected.
- **Messages whose sender gave them no id (a script, a bot) are stored once
  each on Openfire, and two equal ones are two.** Openfire puts no archive
  id on a live one-to-one message, so such a message and its copy from the
  archive were two rows after the next catch-up; and what a closing session
  had not acknowledged it hands over and archives once more, which made
  another one or two. A copy is now known by the whole stanza (sender's
  device, address, type and everything in it), by the server's own times
  for it, and by each row taking one archive id and standing for one live
  copy; where that does not decide, both rows stay. Rows stored twice by an
  earlier version are left as they are.
- **A second equal message within a second is no longer lost.** Two live
  messages with no id, the same words and the same sender less than a
  second apart ("ok", "ok") were taken for one and the second was dropped,
  on any server that puts no archive id on them, in rooms too. A server
  hands a connection each message once, so they are two. An invitation with
  no id sent twice in one second stays one.
- **A message of a burst is no longer lost at a page's edge of Openfire's
  archive.** Openfire (monitoring plugin 2.8.0) pages an archive by the
  message's number but orders a page by the millisecond, and the messages
  of one millisecond come in any order: a page could end on the later one,
  and the one before it was in no page after, nor missed by the server's
  "complete". A catch-up then ended as whole with a message gone, in a room
  or a one-to-one chat, and scrolling back could do the same. From an
  archive that stamps no finer than the millisecond a page is now followed
  from a message further inside the last one: one is read twice a page as a
  rule, more in a burst. Messages lost so by an earlier
  version are not looked for again.
- **The sound comes back in the same call after the sound server restarts.**
  On Linux, when PulseAudio or PipeWire's stand-in for it went away as a
  whole, the call stayed silent until its end; since 1.5.0-beta1 only a
  single refused stream recovered. The microphone and the speaker now
  return within a few seconds of the server, however often it goes, with
  nothing else in the call waiting for it. The devices picked are used
  again, also ones picked while the server was away; one that is no longer
  there gives way to the default, said as "input" or "output device
  unavailable, using default". A mute and the microphone's level stay as
  they were. A call that begins without its sound server gets its sound
  when the server comes.
- A call no longer ends the process when the sound server is up but has no
  default microphone or speaker yet, as one just started may.
- The app no longer freezes, rarely, when the sound server dies in the
  middle of a recording: libpulse and libwebrtc's recording thread waited
  for each other.
- With `MEDIA_BACKEND=datachannel`, a picked microphone or speaker that is
  gone when the sound server comes back no longer ends the process.
- **"Mentions only" in a MUX room no longer becomes "every message"** at the
  next start: the client renewed its subscription to follow its nick, which the
  service took for a wish.
- A room whose address has a dot in it is no longer taken for another room's
  channel: leaving `a` does not remove the bookmark of the room `a.b`.
- **`mucservice` passes a refusal's application condition on.** A backend's
  `component fail -app NODE` (or `app` in its answer, `-app` of notify
  `posted`) lost the node on the way to the wire.
- **An address with a dot is no longer taken for a channel by its form**
  (mux-0 §3: a room may be called `a.b`). An invitation to a hidden room `a.b`
  joined, or tried to join, the room `a`. Its token now decides which of the
  two it is for; without a token `a.b` is joined itself. `muc direct_invite`
  asks an unknown address of a MUX service what it is, and gives a room `a.b`
  a token of its own.
- **An autojoin bookmark never makes a room.** Where the room's disco#info said
  nothing (a service still starting), the join could make a room that was gone.
  It is now given up at once, and `muc <Gone>` is told.
- After `muc cancel_config` in a room our join made, the client asks whether it
  is still in the room, so a room that ended with it is left.
- The Matrix gateway suites run on every rig; a test of the Matrix key backup
  failed once in 256 runs.
- **A link to a room or a user at a Matrix gateway works.** Such a JID holds
  `#`, `%` and `\`, which were written into an `xmpp:` URI as they are: the
  links of posts and spaces and of a contact card, and part of an invitation's
  were cut short or refused. They are percent-encoded now (RFC 5122), and read
  back; ordinary JIDs' links are unchanged.
- **The video of a call offered by Firefox is no longer lost.** Firefox
  writes the video of a voice and video offer with port 0 and
  `a=bundle-only` (RFC 8843), which was read as a rejected section: the call
  had no video and its answer one section too few. The same holds for a
  camera the page adds during a call, and for the video a page publishes to a
  LiveKit server. A bundled section that leaves the transport to the first
  (RFC 8843) gets it in its Jingle content.
- **A Conversations contact is heard on a page in Firefox that plays the
  streams it is handed.** Conversations names its tracks in no stream (`msid`
  `- my-audio-track`), and Firefox then makes none; the SDP for the media
  engine leaves such an `msid` out.
- **No edit is lost in a room any more.** An edit that could not be proven to
  be from the author of the message it names was dropped by 1.5.0-beta1. It is
  now shown as a message of its own, and never changes the other message. The
  same person's next edits of that message change this one, so there is one
  bubble, not one for each edit. This also holds for an edit that came before
  its message, and for one that came with no occupant id at all.
- **People stay who they are when a room service changes its occupant ids**
  (ejabberd 26.12 does so once, with its update).
  - Where the room showed a person's real JID with both ids, their edits,
    deletions, captions, poll closes and reactions reach their older messages.
    A changed reaction or vote counts once.
  - Our own messages under our old id are ours in every room that shows us our
    own JID, hidden-JID rooms too. Our old reactions and votes can be taken
    back there.
  - In a room that shows no JIDs nothing can be proven for other people. An
    edit of an older message is a message of its own, a deletion of one does
    nothing, and an old reaction stays beside the new one.
- Somebody who is given another person's occupant id, in a room that shows
  JIDs, cannot edit, delete or react for that person.
- **A text that reads as a number stays as written, in the last places.** An
  OAuth token of digits alone was sent as the number (0012345 as 12345) and
  refused; a thread named `007` could not be marked read; the verification of
  a device of one's own at the resource `007` went to every device; and ids,
  addresses that are a bare domain, a machine's name of digits and refusals'
  words could be altered the same way.

Known
- A message that waits for a room whose service is away fails after 30 minutes
  also when the service came back shortly before and the next automatic join
  was still to come. Sending it again joins the room at once.
- An album written to a room that has not said yet what it is leaves as
  messages of their own.
- **On a locked phone a Delta Chat call does not ring.** From outside it is an encrypted mail like any other, and
  the key that could tell is closed. The notice of an encrypted message with the sender's name comes as for any
  message; unlock within two minutes and the call rings. There is no option to ring while locked: every way to do
  it lets a locked phone open all Delta Chat mail.
- The library's own media backends (webrtc, datachannel) do not carry Delta Chat's candidate data channel: its
  line is answered rejected, and the call uses the candidates of the two descriptions.
- Our own call placed on another device leaves no row on this one.
- Limits of Delta Chat in 1.5:
  - Joining a **group** by a link without the invite number is refused; a group is joined the classic way.
  - Groups need gateway 0.2 (message ids that no longer name the group): an older one refuses what is sent to a group.
  - A contact keeps the address they were first known by as their JID, also when they have left it; messages go to their addresses of today.
  - A message a contact writes from an address where another contact, verified, is known shows unsigned, in the chat with that other one.
  - A contact kept since a 1.3 beta is recognised at a new address only after their next signed message.
  - With strangers kept out, a stranger's small mail is still decrypted, though never shown and learnt from, to see whether a contact wrote it from
    a new address.
  - Mails to a group from people nobody added wait 200 at most, 20 of one address: many addresses together can still push out older ones.
  - A contact's list of addresses is their word: it may name some that are not theirs, and messages to them go there too; no event tells of it
    (`chatmail contact` has `addrs`).
  - A message that waited is ordered by its sender's clock, others by when they came; one passed as a notice opens as read.
  - The notice of what waited for a group stays in the chat with the address it came from.
  - What somebody wrote to a group before they left waits and then stays a notice when this device never heard that they were in it.
  - A device whose clock is over a minute behind can miss a removal right after an adding.
  - An older version on another device of the account shows the encrypted steps of an invite as messages it cannot read.
- In the browser build a panic of the OpenPGP library would end the worker
  with all its accounts. No key or message is known to cause one.
- A room on a service that never answers service discovery takes no message
  until OMEMO is switched off for the chat: each fails after 30 s, saying so.
- Tried with Delta Chat's own core 2.73 behind a real relay: a SecureJoin both
  ways, texts, replies, files up to 300 kB, and a call's start, answer and
  end. Not tried: its apps, groups, and a call with sound.
- A Delta Chat account whose key was replaced (`ox ensure -new 1`): a device
  that got only the new key cannot read mail sealed to the earlier one.
- Matrix: encryption, calls and the key backup were proven against Synapse
  and Element with a gateway that is withdrawn since; matrigram 0.1, which
  takes its place, carries chats, rooms, files and one-to-one calls, and no
  encryption yet. The key backup was tried with the gateway's part played by
  the test rig.
- Camera and screen together in a one-to-one or a Muji call were tried between
  two libtackys on Linux only. The datachannel backend, and an app with media of
  its own, still carry one video there.
- On Openfire a message with no id can still be stored twice when it is
  routed on again and its first copy is read after the second, when it came
  more than five seconds after the archive took it in, or when it is a room
  occupant's private message.
- A member on 1.4.2 or 1.5.0-beta1 can show an encrypted placeholder for a
  room reaction it has already applied, after a reconnection, until its
  catch-up has passed it.
- A locked phone on an Openfire server can still miss the notice of one
  message of a burst; the unlock brings the message. On a server without an
  archive a call of someone the phone does not know yet, waiting for a
  decision in the five seconds before the unlock, leaves no trace.
- With the datachannel backend the sound can take 10 s to return after the
  sound server restarted, and a device picked while it was away does not
  come back in that call.
- Calls to a Matrix contact by Jingle have not met a real gateway yet, and
  the encrypted lobby needs a MUX service of 0.4.0-beta2.
- A line written to a room the user switched OMEMO on in, which never says
  what it is, waits without end.

## 1.5.0-beta1 — 2026-12-24

The first beta of the 1.5 line: a call, push and notification round, MUX
channels that are not encrypted, new requests for signing out and for
checking a password or PIN, and the end of the 1.3 line's support.

Breaking
- **Update every device of the account: 1.5 does not support a device on
  1.3 beside it.** A device still on 1.3 goes on sending, receiving and
  calling, and keeps the lists it has, but its mutes, pinned chats, chats
  marked unread, groups, trusted senders, OMEMO choices and trust decisions,
  and its Matrix keys, no longer pass between it and the updated ones until
  it is updated; then they are merged in. Do not sign in on a new device
  with 1.3: it finds those lists empty. A 1.3 installation updates straight
  to 1.5 and keeps every list. Contacts on 1.3 are not affected.

Security
- **A bare domain is a stranger unless the account knows it (issue #141).**
  With strangers shut out, any domain's message was still kept and its call
  still rang and was answered `<ringing/>`, telling whoever runs it that the
  user is online. A sender without a node now passes only when it is the
  account's own server or a subdomain of it, a service that server lists, in
  the roster, the service of a room the account is in or has bookmarked, or
  one the account wrote to. Until the account's first list and roster are
  here a message from an unknown domain is kept as before, but its call or
  file offer is not answered. What was dropped from a domain that turns out
  to be known (a new list, the roster, a bookmark, a join) is asked of the
  archive then. A CAPTCHA from the server of someone we wrote
  to is still taken.
- **A room's private chat no longer gives our real address away (issue
  #140).** `webxdc describe` told an app opened in a private chat with a
  room's occupant our JID and our own nick; it now answers as in the room:
  our occupant id, else `xmpp:room/nick`, and our nick there. A reply to a
  message of our own in such a chat named our JID as its author
  (`<reply to>`), and so did a message of ours forwarded into a room or its
  private chats (the forwarded `from`): both name `room/nick` now, and a
  reply naming us so finds the message it answers.
- **Setting the disappearing-messages timer no longer shows it to the server
  in an OMEMO 2 chat (issue #17).** `ephemeral set_timer`'s message has the
  timer inside the envelope, in a one-to-one chat and in a room, as messages
  under the timer have since 1.2.0; where a device on OMEMO 0.3 alone is
  reached, its clear copy stands beside. It waits for keys being fetched, over a restart too, unless a
  newer change came meanwhile, and
  is an error where the encryption reaches nobody. A client older than 1.2.0
  shows it as an empty message.

Added
- **Unencrypted channels in MUX rooms.** A room can have text channels
  without end-to-end encryption, chosen when a channel is made
  (`mux create_channel -encryption none`, `https://ns.another.im/mux/clear/0`)
  and never changed after; any XMPP client joins one as an ordinary group
  chat. `MuxChannel.encryption`, `MuxChannelInfo.encryption` and
  `ChatEntry.mux_encryption` say how a channel's messages go before the
  first one is written, for the host to show. A channel once known as
  encrypted never gets a message in the clear here, whatever its service
  says later, also when it is deleted and made again under the same
  address; `mux <ModeConflict>` tells the host. A voice channel is never
  without media encryption. The mode asked for is checked with the service
  after the channel is made (`mode_mismatch`).
- **Named, sealed pushes on a Prosody server through push.another.im.** An
  account whose server runs a mod_apush (anotherim-server's
  `prosody/mod_apush`, beside Prosody's mod_cloud_notify) and names
  `https://ns.another.im/push/apush/0` in its disco#info gets the pushes our
  own servers give: `push set_public_target -options` (the envelope key,
  `apushCalls`, `apushRead`) and `-muteLists` send those fields and the mute
  lists in that enable (`-muteLists 0` keeps the muted chats from the
  account's server, the tigase filters below included), and the server
  seals each summary to the key, so the push names the sender and the chat,
  receipts, chat states and muted chats wake nothing, and calls and read
  pushes come. Without the feature the fields stay on the device, as before.
  `push support` answers `apush`.
- **A push route that fails is told to the host (`push <Refused>`,
  `push <Accepted>`).** A public target's register command refused or
  answered with no secret, and a declared target's automatic enable
  refused or not answered, are each `<Refused>` with the step, the
  condition, the server's text, whether asking again can help and when
  libtacky asks again; `<Accepted>` follows once the server takes it, or at
  once when only a renewal was refused and the target stands registered. An
  outage is no refusal and is not told: what it left unanswered goes when
  the stream is back.
  Before, both were only logged (a refused renewal is still answered as a
  success while the declared target stands). The node never goes with it.
- **`push set_target` and `set_public_target` take `-replaces OLDNODE`.**
  A rotated token or endpoint is declared and the target under the old
  node removed, once the new one is registered.
- **The tigase push filters.** Where the account's disco#info names
  tigase:push:filter:muted:0 (Prosody's mod_cloud_notify_filters), a
  target that takes no mute lists of ours, a public one first of all,
  carries the chats muted without an end, and is enabled again when they
  change, so the server stops waking the device for them; `-muteLists 0`
  declines it. Mentions-only rooms are not sent, that filter reading
  XEP-0372 references only, nor a mute with an end, which it cannot carry.
- **A room's message that names us reaches a locked device.** `<Sealed>`
  carries `mention`: 1 for a room's message that names us by a reference,
  a XEP-0513 mention, a reply to our nick or, with `muc_legacy_mentions`,
  our nick in its text. The call tier is in no room, so a room's message
  wrapped in a XEP-0452 mention notification or a MUC/Sub event, from a
  room we have joined, bookmarked or subscribed to, is told as that room's
  message; a host that drops room notices on a locked device can let
  mentions through. A mention of a whole group, and one inside an OMEMO
  message, which the call tier cannot read, comes with 0.
- **The call tier's archive walk says who, not only how many.** Each
  message a walk seals is told as `<Sealed>` with its ids, its archive id
  and its archive stamp, the same the unlock's `<Notify>` names, so a host
  can match what it already showed from a push. A chat the page or the
  XEP-0490 node shows read or written on another device is told as
  `<SealedRead>` instead, up to there; and what was told live, by an
  earlier walk or by the full client before the lock is not told again
  (but after a process killed in the middle: twice rather than never).
- **A message kept sealed while the main tier is closed names its sender
  by the name it carries.** The call tier has no roster, so a host told of
  a locked device's message (`notify <Sealed>`) only by its address: a
  Telegram contact through the gateway came up on the lock screen as
  "1332845929" (the owner's report of 2026-12-21). `<Sealed>` now carries
  `name`, the XEP-0172 `<nick/>` a 1:1 message gives its sender, trimmed
  and at most 256 characters, as the gateway puts on each of its
  contacts' messages; "" for a room's traffic, a secret chat's or a
  message with none. It is the sender's own word, for a host to show as
  it shows a stranger's name where it keeps no name of its own.
- **The client suites check every event they hear against the schema
  (issue #124).** An event, an argument or a field of a nested type that
  `schema/tacky.schema.json` lacks fails the run (`tests/eventcheck.tcl`).
- **`omemo retire`: a device that signs out leaves the account's OMEMO
  device lists (issue #119).** `account remove` left both lists naming
  the device and its bundles on the server, so contacts went on
  encrypting to it. A host now asks `omemo retire` first: it publishes
  both lists without this device, every other entry as it was read,
  removes its bundles and answers with a row per OMEMO version. A list
  that cannot be read fails the request with nothing changed; one the
  server refuses says so in its row and keeps its bundle, and one that other
  devices keep writing this one back to is `conflict`. A device
  another client adds meanwhile stays on. The device then stays off
  until the account is removed or starts a new session; a resumed
  stream does not put it back. `account remove` does
  not call it by itself.
- **`history <DeviceOutdated>`: the host is told which of the account's
  own devices runs a version before 1.4.0 (issue #81).** Such a device
  shares neither history nor trust decisions with a 1.4 one, and nothing
  said so. The event names the device, once until it is updated. It goes
  by the features the device announces; another client is never told of.
- **`push target_states` lists the account's declared push targets with their
  state (issue #117)**: `registered`, `pending` or `refused`, the last with
  the step, the condition, the server's text and whether asking again can
  help, for a host that starts after `push <Refused>` went by, or that wants
  to know which target it was about. The node, the device's token or
  endpoint, is in the answer.
- **The release packages bring the licences of the third-party code in
  them (issue #128).** `share/doc/libtacky/THIRD-PARTY` in every package,
  and `tackyd-json-<version>-<platform>.THIRD-PARTY` beside the daemon,
  hold the licence texts of what those binaries carry: Tcl, Tcllib, snit,
  SQLCipher and SQLite, LibreSSL, libwebrtc with its own libraries, libc++,
  the Rust standard library and the Rust crates. They are collected at
  release time from the pinned sources, and a component without a text
  stops the release. An app that ships the prebuilt library can ship this
  file.
- **`account check_password` tries a password before it replaces the saved
  one (issue #130).** It signs in once with it on a short stream of its
  own, by the account's endpoint, proxy, accepted certificates and sign-in
  rules, and answers `valid` 1, or 0 with the server's `condition` and
  `reason`. What leaves the question open (no network, a certificate not
  trusted, the server busy) is an error, never a no. Nothing is stored or
  bound, no FAST token is asked for, no device is registered
  and the account's own stream is not touched. It is one sign-in, never repeated by
  itself; as in any, a refused password that SASLprep changes is tried once
  more unprepared.
- **`storage verify` asks for the passphrase, the PIN or the device key
  again while the store is open (issue #129).** It answers when the secret
  opens the store, fails in `unlock`'s words when it does not, and changes
  nothing. On a split store the key is the main tier's. The library counts
  no wrong PINs, for `unlock` either: a host that limits them counts
  `incorrect pin` of both together. New in the C ABI:
  `tacky_keyring_check`.
- **A MUC service may choose which sessions get a groupchat.**
  `tacky::xmpp::mucservice serve ... -audience CMD` is asked once for each
  groupchat with the room's sessions and names those that get it, for a
  host that serves a conversation to some sessions as a thread and to
  others as a room; the sender's session always gets its reflection. It
  avoids duplicates and is not access control: when CMD fails, everyone
  gets the message. With it and `-context 1` the backend's `history` gets
  a CONTEXT too (`{purpose join|mam from FULLJID}`); a host without
  `-audience` is called as before.

Changed
- **`chatlist get` takes 60 % less CPU (issue #126).** What most chats
  have nothing of (a device online, a mood, a published nick, a mute of
  their own, a secret chat offer) is read once for the whole list rather
  than asked for every row: 200 one-to-one chats went from 48 ms to 19 ms
  a call. Nothing is cached between calls. A contact's mood or activity
  is read by its key, no longer found among everybody's.
- **`chats unmute` puts a room back to the level it had before the mute
  (issue #142)**, after a mute for good too, on every device of the account
  from 1.5.0 on (the synced entry's new member `before`, which older devices
  read past). It was always the room's default, mentions only, which now
  stays for a room whose earlier level is not known. A room that is not
  muted is left as it is.
- **The nodes the 1.3 line kept its lists on are deleted for good.** Since
  1.4 a device deleted them once, after its move into the sync store, and a
  1.3 device that put one back kept it. Now a node put back is deleted
  again, unread, once a session (docs/protocol/sync-0.md §7.5). The mute
  list's item is retracted rather than its node deleted: a 1.3 device
  without OMEMO unmuted every chat when the server told it of the deletion,
  as Prosody does.
- `history <DeviceOutdated>` now says that the device it names is not
  supported beside this one; show it to the user.

Removed
- `history <Waiting>`, `HistoryDevice.waiting` and `HistoryStatus.waiting`,
  with history/0's `<pending/>` and `<ready/>`: a device of 1.3 that asks its
  user before it hands over messages counts as one that refused.

Fixed
- **A line written before a MUX channel was known as encrypted no longer goes
  in the clear.** It is sent by the channel's mode at that moment; the same
  for a channel's address on a MUX service that has not said what it is, and
  for a channel with requirements this client does not know.
- **An edit in a room tells the reader only of what newly concerns
  them (the app's issue #287).** A peer's correction that made a
  message read already unread again (late, or a rewrite) counted it as
  a mention and alerted by the chat's policy as a mention: in a room on
  mentions only, the default, any old message edited there rang and
  showed "@" (a Matrix room through a gateway, whose edits come as
  XEP-0308 corrections). Such a row is now unread again but no mention,
  told only in a chat that tells every message. A room's correction is
  read for mentions as a message is: one that names us where the
  message did not (a mention of us, a reply to ours) makes the row
  unread again as `mention`, counts in `unread_mentions` and is told as
  a mention, also for a message still unread; one that names us no
  more stops counting there. A message and its correction read by one
  catch-up are one alert. A correction with the words alone, as many
  clients send it, keeps the mentions whose words still stand and the
  reply the message was. A silenced room tells none.
- **An edit keeps its mentions.** `message edit` and an edited caption
  sent the new words without the message's mentions, so readers that take
  a correction for the whole message saw them go. The correction now
  carries those whose words the new text still has, and
  `Message.mentions` follows every correction, ours and a peer's; it had
  kept the old text's offsets.
- **An invitation into a private MUX room reaches clients that ask before
  they join (anotherim-server issue #8).** Such a room is item-not-found
  to a stranger, so Gajim dropped `muc direct_invite`'s direct invitation
  before it could use the token in it. Into a MUX room neither public nor
  open, and a channel of it every member sees, the invitation now goes
  through the room (XEP-0045 7.8.2), which makes the invitee a member at
  once, or files a request when the inviter may not invite; a refusal is
  `<InviteFailed>`, and the inviter's 1:1 chat keeps the invitation. Open
  and public rooms, a channel of its own privacy and an explicit
  `-password` stay direct. The invitee's side: `muc accept_invite` of a
  relayed invite without a password asks the room what it is and joins a
  MUX one natively, and a relayed invitation from a room that hides itself
  is a request once its service answers as a conference or MUX one. The
  MUC service (`tacky::xmpp::mucservice`) relays an invitation's
  `<continue/>`.
- **An automatic enable refused for a while or not answered is sent
  again** after 30 s, 2, 8 and 30 min, then hourly, public targets too;
  before, one transient error left the account without a registration
  for as long as its session kept resuming.
- **`account remove` disables the account's push targets first**, ahead of
  the stream's close; the server kept pushing for an account the device
  could no longer open.
- **A resumed session re-sends nothing unchanged.** A host declaring its
  targets again after a resume sent the enable again and, for a public
  target, the register command (apushd takes ten an hour); now only a
  fresh session does, and a target declared or removed while the stream was
  down goes out when it resumes.
- **A removed target is forgotten once the server answers its disable**;
  one the stream lost, or the account's client did not hear before it
  closed, is disabled again when it is back, and one that times out after a
  while.
- **A public push target removed while its registration is on its way stays
  removed.** The App Server's late answer declared and enabled it again; now
  it is dropped, and that `set_public_target` answers an error.
- **No log line names a push node** (the device's token or endpoint), and
  a trace's `-node` and `-replaces`, and the node in a stanza dump and the
  XML console, are blanked.
- **A locked device is told of what the unlock alerts for.** The call
  tier has no roster and no OMEMO keys, so `notify <Sealed>` told of a
  stranger's message while `messages_from_strangers` is off and of an OMEMO
  message not keyed for this device, both of which the full tier then
  drops or files without an alert: the phone rang and after the unlock
  there was nothing. A full client now leaves its call tier a few hints as
  the main tier closes (in accounts.db beside the archive cursor, under the
  device key): the stranger rule's setting and who passes it, this device's
  OMEMO id, the rooms it knows with our nick and occupant id. Addresses,
  nicks and occupant ids are keyed hashes, an address's cut to 24 bits so
  that a match proves nothing; only with `muc_legacy_mentions` on is our
  nick kept as it is written. With them those messages are kept sealed as
  ever and told of no more. Whom we write to from another device
  meanwhile, and a contact a roster push brings, is no stranger from then
  on, and a room one of our devices bookmarks is ours, for a call tier
  started again too; what the closing client could not read makes nobody a
  stranger. Once the account's store has our server's list of its services,
  a bare domain not among them, not our own or under it, not in the roster
  and no service of a room of ours is a stranger to the call tier too (issue #141).
- **A locked phone's notice is no longer withdrawn by the receipt another
  device of ours sends by itself.** In the call tier a copy of our own
  send counted as the chat read or written there (`notify <SealedRead>`)
  whenever it carried an encrypted payload; an OMEMO 2 envelope seals the
  receipt and the `<received/>` marker the other device sends the moment
  a message lands, so each message's notice went 70-80 ms after it came
  (the owner's phone, 2026-12-22). An OMEMO 2 envelope now counts only
  with a body beside it, as our messages and Conversations' carry; a
  `<store/>` hint is no sign, our sealed receipts having one since 1.3.4.
  A read there still comes as the XEP-0490 position that device publishes.
- **Room service: a backend can let someone without an affiliation into a
  members-only room (another-im/mux#2).** A member dict's `admitted 1`
  (a guest who came with an invitation) passes the join, the archive and a
  room's change to members-only; the service refused the join after the
  backend had admitted the guest and spent the invitation.
- **A room message corrected while the reader was away is one corrected
  message, not one bubble per correction (issue #102).** A correction its
  reader could not tie to the message's author was kept as a message of
  its own: on a fresh stream the room vouches for no XEP-0421 occupant id
  until its disco#info answers, so a correction read before that (live,
  the join's history, the room's archive) went by its nick, which came in
  after the message, and was refused, or by nothing and was dropped. Such
  a correction now waits for the room's answer and is then applied as its
  author's; and a room's correction refused as not its author's is
  dropped, never a row. A correction whose message is not stored yet
  waits for it, as before, and one whose message never comes is never
  shown.
- **An autojoin room that asks a CAPTCHA no longer asks again at every
  start (anotherim-js #300).** The mark that kept such a room from being
  joined again while its question waited lived for one stream, so each
  reconnect, reload or restart joined it and the room sent a fresh
  challenge. The mark is now kept in the account's store for seven days
  from the room's last challenge, until the room lets us in or we leave
  it; meanwhile the library joins it neither on a fresh stream nor on a
  retry. The user's own join (force_join, autojoin turned on) still
  joins it.
- **Read points and drafts no longer stop going out from one device
  until a restart (issue #115).** A stream's fetch of the XEP-0490 node
  that never answered held every read of that stream back without a
  word, and the sync store (drafts) waited the same way on its read; a
  stream the conn had up again whose ready one of them never heard
  stayed marked down. The fetch and the store's read are now watched:
  asked again after 20 s (30 s for the store), and after three asks the
  reads go out against what is known here, the store's changes as after
  a failed read; a module marked down while the conn reports a stream
  ready since takes it as up. Every way a read point or a change is not
  published is logged at info.
- **A read point naming an archive id this device never got syncs on
  Openfire (issue #104).** Openfire stamps no stanza-id on a live 1:1
  message, only its archive has one, so an XEP-0490 item another device
  took from the archive named nothing here and the chat stayed unread.
  Once the account walk is done, such an item of a 1:1 chat is looked
  up in the account archive (the `ids` field where it lists
  `urn:xmpp:mam:2#extended`, else the message after the one before it,
  RSM pages of one), and the row stored live takes the id: by the
  sender's origin-id (or id) and words, else by its words alone within
  two minutes of the archive's stamp. A catch-up page also gives a live
  row without a stanza-id its archive's id. And a private PEP node the
  server configured on this stream after refusing the publish-options is
  published to as it took them, not configured again at every publish
  (each configuration reached every device as an event).
- Listing the audio devices where ALSA is installed but defines none
  (and no PulseAudio answers) gives two empty lists, as on a machine with
  no sound library, not an error (the datachannel media backend).
- **A call through a gateway takes and offers video as any other call.**
  Such a call kept the contents it started with: a content-add from the
  gateway was rejected, and `set_video` on an audio call answered
  `<Renegotiated>` with `rejected`. Both now go through; a gateway that
  cannot take video rejects it and the call goes on.
- **Calls whose DTLS fingerprint is sealed as a whole element under OMEMO 2
  connect (issue #135).** Such a peer puts the XEP-0320 `<fingerprint/>`
  itself in the OMEMO 2 envelope, where we took only its digits as text, and
  every call ended `security-error`. The element is now read, its hash and
  setup from inside the seal alone. An outer hash or setup that says
  otherwise, a second element, another namespace or a hash that is not
  SHA-256, SHA-384 or SHA-512 still ends the call.
- **A video call the peer accepts without its video goes on as a voice call
  (issue #137).** The answer had fewer lines than the offer and WebRTC
  refused it. The video is now rejected in the answer, the camera is let go
  and the host gets `<Renegotiated>` with both flags false. An accept with
  no audio, or with a content we did not offer, still ends the call.
- **`video_remote` is right on the caller's side (issue #138).** It stayed
  false for the whole of an outgoing video call; it now says what the peer's
  accept says. `CallRow.video_remote` is described, and the doc of
  `<VideoTrack>` says it promises no picture.
- **Two people calling each other at once are left with one call
  (anotherim-js #279).** Who pressed Call while the other's call rang
  could keep that ring with nobody behind it. The two are now settled as
  the call is placed: ours with the lower session id stops their ring,
  theirs with the lower one rings on and ours ends. Answering either ends
  the other. The dropped call ends with `calls <Ended>`'s new `reason`
  `tie-break` and leaves no row in the chat, on this device or the
  account's others.
- **Encrypted group calls with clients that name their OMEMO device in
  `<muji device='N'/>` (anotherim-js #276).** The attribute is read where
  the `<device/>` child is missing, and our presence carries both, so the
  legs with such a client are sealed both ways instead of unencrypted. A
  seal over the whole `<fingerprint/>` element is opened on a leg as in a
  one-to-one call.
- **A contact that supports calls but does not announce XEP-0353 can be
  called (issue #133).** `callable` no longer asks for
  `urn:xmpp:jingle-message:0` where the device announces DTLS-SRTP. The call starts with the usual `<propose/>`;
  where no device of the contact announces XEP-0353 and none answers within
  five seconds, the session is started with the best device directly, but
  not while a device online has yet to say what it supports. A
  device that answers late still gets the call, and a hangup stops both.
  Such a session is not sealed with OMEMO
  (`encryption` is `none`), so there is none with a contact whose calls were
  sealed before or who has a verified device: that call rings out. Contacts who announce XEP-0353 are called as before. A call another device
  of the account made that way is logged as ended, not as unanswered.
- **An upload the user stops is `cancelled`, not a failed one (issue
  #118).** `file cancel` on a file or an album still going up left the row
  with fail_reason `upload`, as a real failure does, so a host that did not
  compare the English word in `error` showed an error to the user who
  pressed Stop. The row and its `<Status>` now say fail_reason
  `cancelled`. Nothing retries it by itself; `retry_upload` still takes it.
- **A file forwarded out of an album no longer passes for the album's
  first.** `message forward` with `files` that left the first file out
  still sent the album's id (and a room's stanza-id) with the first chosen
  file, so a receiver or a gateway that forwards by the id could be
  pointed at the album's first file. The original's ids now go only when
  the first file goes; so too for an album whose first file has no url yet.
- **Why a file cannot go directly is said (issue #122).** `message
  send_direct` answered "no device of X can take the file directly now"
  whatever the cause. It now has errorcode {TACKY MESSAGE SEND_DIRECT
  <word>}, its text beginning `send_direct: <word>, `: `offline`,
  `unknown` (the contact's features are not known yet), `unsupported`, or
  `too-large` followed by the limit in bytes. A failed upload's `<Status>`
  with `direct` 0 carries the same word as `direct_reason`, and the limit
  as `direct_limit`. The error's old text is gone.
- **The first direct file after a sign-in goes directly in an OMEMO chat
  too (issue #132).** While the contact's keys were still being fetched
  the file was uploaded at once. It now waits for them up to 30 s, shown
  as a transfer the user can cancel, then is offered directly, else goes
  by upload as before.
- **A contact whose client answers slowly is not without features for the
  session (issue #121).** A disco#info answer that came more than 20 s
  after its query was thrown away and the client never asked again until
  its next presence, so files could not go directly and the contact could
  not be called. A late answer is now taken (up to five minutes after the
  timeout, its hash checked as ever), and a contact online who did not
  answer is asked again after 30 s, 2 min and 10 min: four queries at most
  for one client, and only when no client waits to be asked for the first
  time.
- **A forwarded encrypted file carries a hash (issue #131).** A file
  received and forwarded into an OMEMO chat went without one, which
  XEP-0448 requires, and Psi then showed it as `<uuid>.bin`. The forward
  now tells the SHA-256 of the plaintext, taken as the download is checked
  (a file downloaded by an older version is read once, at its first
  forward), else the hashes the original share gave (sha-1 included), but never one
  that a download did not match.
- **The chat list's row of a room without a bookmark says whether we are
  in it (issue #144).** `room_state`, `room_reason`, `room_error` and our
  `nick` there are on the row of every room, no longer a bookmarked one's
  alone. And a connection that is over with no resume to come (`account
  disable`) is told for every room we were in, as bookmarks `<RoomState>`
  `idle` and the row again; before, nothing said so and the host's row
  stayed `joined`.
- **message `<Threads>` is told when the chat's read point moves (issue
  #103)**, by another device's read or a send too, so an open list of
  threads no longer keeps old unread counts. Once per chat for a burst.
- **The schema has what the library sent undocumented (issue #124).**
  register's events (`<Form>`, `<MediaReady>`, `<Progress>`, `<Success>`,
  `<Error>`); `Message.chat_jid`, `from_resource` and `raw_xml` (which
  holds an encrypted message's text and file keys in the clear); `name`,
  the path of the socket the video is read from, and `id` of calls
  `<VideoTrack>` and `<VideoPreview>`. Found by the new check:
  `ChatEntry.muted`, `self`, `listed`, `notification` and `password`,
  `MessageContent.seconds` and `status`, `Attachment.thumb_url`,
  `Service.jid`, `name`, `category` and `type`, calls `<MediaRemote>`,
  `<MediaCandidate>`, `<MediaClose>`, `role` and `sid` of `<MediaOpen>`,
  `sid` of `<MediaData>`, and media `<HostCommand>`'s string fields.
  Nothing of what is sent changed.
- **A screen share given up for a camera that does not open is over
  (issue #139).** With no camera, or one another program held, ending a
  share by switching back to the camera left the screen on the sender
  and its capture running until the hang-up, while the user was told it
  had stopped. The screen is now taken off the sender and released
  whatever the camera does, our video is off and said to be (the peer's
  <mute/>, a <Warning>, <ScreenShare> with enabled 0), and the next
  camera on tries again. `calls set_video` with on 0 and
  `calls set_screen_share` with enabled 0 always end the capture, and so
  do groupcall's in a Muji, MatrixRTC or MUX voice call, also while the
  SFU's connection is being resumed; a share that ended on one leg of a
  Muji call ends on every leg.
- **A screen share the server of a voice channel takes down is over.** When
  a moderator muted it or sent us back to the audience, the capture ran on
  with nobody seeing it, the host went on showing the share, and it could
  not be shared again in that call. It now ends for the host too, and the
  next share is seen.
- **A share that ended by itself never shows another call's screen
  (issue #139).** A call whose share was stopped from the system stayed
  on the shared capture: a screen shared in a second call went to the
  first call's peer once its video was unmuted, and was captured until
  the first call ended. The ended screen is now let go at once, the
  camera staying shut until our video is turned on, and in a MatrixRTC
  or MUX voice call such a share now ends for the host and the others
  too.
- groupcall's `<Warning>` has the code `track-refused` when the call's
  LiveKit server does not take a track of ours for another reason than
  our permission.
- **A member let speak in a voice channel is heard without joining again
  (issue #105).** Whoever joined a MUX voice channel server-muted, or in
  a stage's audience, published no microphone when LiveKit granted the
  permission during the call; and one muted and let speak again within
  one call lost the microphone the SFU had taken down. Both are now
  published as the permission comes, the camera the same way, and a
  camera allowed while the microphone is not no longer waits for it. On
  the page's and the host app's media backends the SFU is joined anew
  for the second case, the call going on.
- **The app no longer freezes when the sound server fails an audio
  stream (issue #106).** On Linux, with PulseAudio or PipeWire's stand-in
  for it, a microphone or speaker the server refused or dropped as a call
  started left libwebrtc waiting for it without end, and the next call
  into it, Leave or a hang-up, froze the whole backend. The call now goes
  on without the device and a 1:1 call says it is lost. Sound comes back
  in the same call when the server lets the stream in after all; after a
  restart of the sound server, in the next call. A change of the
  microphone's level with the server gone no longer ends the process.
- **`mux leave` leaves a MUX room for good (issue #136).** It ended the
  membership but left us in the lobby of an open room, and the bookmarks'
  autojoin made us a member again at the next start. The lobby and the
  room's channels are now left and their bookmarks removed, on every join
  model, so the account stays out on all its devices; the chats and their
  history stay. An app that ends between the request and its answer finds
  at its next start, before any bookmark joins, that the room no longer
  has us.
- **A membership of a MUX room that somebody else ends is told (issue
  #143).** `mux <Left>` now comes when an admin removes or bans us or the
  room is destroyed; its new `reason` is `left`, `removed`, `banned` or
  `destroyed`. The service is asked when the room's lobby says we are out,
  and once at each new connection for every room we were a member of; its
  answer alone ends the membership, so a late presence about a removal
  that is over, an error, a timeout or another occupant's stanza does not.
  The room's bookmarks go as after our own leave, but stay with autojoin
  off where the lobby told us nothing and the service only says it has no
  such room, as one that lost its store does. `mux leave` of a room that no longer knows us ends as a
  leave does, with no error.
- **A second invitation to a room is no longer dropped after the first was
  accepted and the room left (issue #134).** The accepted invitation still
  counted as the room's pending request, and every later one was taken for
  a repeat of it. One that took us into its room is now used up, those of
  earlier versions too (marked once, at the first start). Repeats of an
  invitation still waiting make no new notice, as before.
- **A message that waits for a contact's device list says so (issue
  #120).** While one of a contact's two device lists could not be read,
  a message stayed pending without a word. OmemoChatState has
  `unknown_lists`, the versions whose list is not known yet, `omemo
  <ChatState>` tells when that changes or a read fails, and `omemo
  prepare_chat` now fails naming the list it could not read. The message
  still waits, so no device is left out.
- **A start no longer downloads the bundles of all our own devices again
  (issue #125).** Our known devices are checked to have a bundle still
  with one small request per OMEMO version, once a day, instead of two
  bundle requests per device at every start (12 other devices: 24
  requests, now 2 on the first start of a day and none after). A device
  whose bundle is gone still leaves the list.
- **A wipe of own OMEMO devices cut by a lost connection ends.** When the
  connection went while `omemo wipe_own_device` or `wipe_own_devices` was
  publishing a device list, the request was never answered, every later
  wipe was refused as already running until a restart, and a device that
  was wiping itself could stay off its own lists. The wipe is now
  answered with what the server did not confirm, and a device still in
  use is put back on its lists.
- **The Linux x86_64 release files start on Debian 12, Ubuntu 22.04 and
  EL9 (issue #127).** They were built on Debian trixie and asked for glibc
  2.38. `make release` builds `tackyd-json`, `libtacky.a` and
  `libtackymedia_webrtc.so` in a Rocky Linux 9 image now, so they need
  glibc 2.34, and it stops when one of them asks for a newer one.
- **`conn set_active` and `conn set_online` while the store is locked are
  no error (issue #116).** The word is kept for the accounts the unlock
  builds, with `acc` for that account alone.
- **A changed nickname, given or family name reaches vcard-temp on a server
  that advertises XEP-0398 and converts only the avatar (issue #123).**
  `vcard set` compared the full name alone; it compares all four fields.
- **An old list is deleted only when it was read and the store holds it.** A
  device that could not open the list on the server (signed by a device not
  verified there, not sealed to it, no OMEMO identity yet) marked the account
  as moved and deleted the node all the same, and the delete went out before
  the store's own publish was through. Such a node now stays for a device
  that can read it, the account is not told it moved, and the delete waits
  for the store. When the store is full the move is made again at the next
  session.
- **New Matrix keys are never made over the account's old ones.** A device
  updated from 1.3 that could not open the account's cross-signing keys on
  the server (the device that signed them not verified there) could make new
  ones. It now waits, and takes them once that device is verified.
- An account closed while its sync store was about to be read again logged a
  background error.
- **A message that comes in a 1:1 chat and cannot be read on this device
  is told (anotherim-js #271).** A live OMEMO message not encrypted for
  this device, or that would not decrypt, was only a grey row in the
  chat: no unread count, no notice, no place in the chat list. In a 1:1
  chat it now counts as unread, is the chat's preview until something
  newer comes, and alerts once until the chat is read, however many
  follow. `notify <Notify>` has `unreadable` (`not_for_us` or `crypto`),
  and `ChatEntry.last_message` may be the row that shows such a message.
  Rooms, room private messages, the archive, the server's offline queue
  and our own other devices' messages stay silent, as before. When
  another device of ours hands the message over later, it leaves the
  count and alerts nobody; reading it on another device reads it here.
  A phone whose store is locked is told as well: `notify <Sealed>` comes
  for a live 1:1 message with no key for this device, `unreadable` saying
  so, once a chat until it is read. And a message of a chat with mixed
  devices, whose OMEMO 0.3 part names other devices and whose OMEMO 2 part
  this one, is told there again; it was taken for one not for us.
- **An OMEMO key transport this device has no key for is no message any
  more.** One that came with a `<body/>` was shown as a message that
  cannot be read; an element with no payload never holds one.
- **A sign-up form without a FORM_TYPE keeps all its fields (issue
  #145).** A server's or a gateway's registration data form that left out
  its FORM_TYPE was answered with XEP-0077's legacy elements, and a field
  that is none of them, a required one too, was dropped without a word.
  Such a form now goes back as a data form with every field; the elements
  go only to a service that sent elements, which the form's `legacy` says
  (a host passes it back as it came, and `register form` has it too). A
  value for a field the form does not have is now said: `gateway register`
  answers an error naming it, `register submit` an `<Error>`, and nothing
  is sent.

Documentation
- The docs of `PushEnvelope.mention` and `notify set`, and docs/features.md,
  say that a mention inside an OMEMO 2 or MLS room message is invisible to
  the server, so a room on mentions only gets no push for it (issue #58).

Toolchain
- LibreSSL 4.4.1, was 4.4.0, in all five pins (deps.mk, the Android, iOS
  and Windows builds, tacky-media): an out-of-bounds read during a
  TLSv1.2 renegotiation, which libdatachannel's DTLS refuses, and the
  handshake with a peer that sends more than 32 signature algorithms.
  Our DTLS MTU patch is still needed and applies.

Known in this beta
- On Openfire a message whose sender gave it no id (a script, a bot) can be
  stored twice when the server archives it twice, as in 1.4.
- MongooseIM lists no private node to its owner, so an old list a 1.3
  device puts back there stays on the server, unread.

## 1.4.2 — 2026-12-17

A patch of the 1.4 line for the app's 0.10.2; no C ABI change and no
change to the wire schema's methods. A Conversations backup of any
realistic size imports with bounded memory, and two integration suites
no longer report a duplicate of their own making.

Fixed
- **A Conversations backup that inflates past 512 MiB imports.** The
  import held the whole inflated content as one string and refused more
  than 512 MiB of it, which a backup of years (Monocles' database of
  750 MB) passes. The content is now inflated and parsed a slice at a
  time, a message row is kept only as the few fields stored (a list, not a
  dict) and read as soon as its chat is known, so memory follows the
  messages kept, not the file: 2 GiB inflated reads with 40 MiB more at the
  peak, 200 000 messages with about 160 MiB. The bounds are 8 GiB inflated
  and 100 times the compressed bytes past 64 MiB (a zip bomb is refused as
  it inflates), 16 MiB a row or value, 64 MiB a statement of version 1;
  the TOO_LARGE words name the bound. `<ConversationsImportProgress>`'s
  `read` phase now counts the compressed bytes taken, and `decrypt` is the
  AES-GCM open alone.
- **The MUC/Sub and thread integration cases of a corrected reply no
  longer correct the wrong message on a loaded rig.** They took the next
  `<Confirmed>` of the room's chat as their send's; when stream
  management acked a send before the room's reflection came, that was the
  ack's (no stanza-id, so `thread_id` answered "") or the earlier root's
  told again with its stanza-id, and the test corrected the root with the
  reply's words: two rows in the thread. The library was right (the second
  `<Confirmed>` is documented since 1.3.0-rc7) and no user saw a
  duplicate from it; the cases now wait for their own row's `<Confirmed>`
  with its stanza-id, and the archive case is skipped on MongooseIM, whose
  rooms stamp no occupant ids, so a correction read from its archive is
  tied to no author and is not applied.

## 1.4.1 — 2026-12-17

A patch of the 1.4 line for the app's 0.10.0; no C ABI change. A
Conversations import can keep the OMEMO identity an account already has
here, and a host can require that a file uploaded ahead of its message
goes up encrypted or not at all. The wire schema only gains arguments
and one answer value changes (`replaced` where 1.4.0 said `imported`).

Added
- **A Conversations import can keep the OMEMO identity here.**
  `account import_conversations_backup` takes `omemo: keep | replace`
  (anotherim-js issue #239). `keep`, over an identity of another device
  here, imports the messages and chats alone: nothing of the backup's
  OMEMO is written (its device, pre-keys, sessions, its peers' keys and
  trust), so this account's identity, device id, pre-keys, sessions and
  every trust row stay byte for byte as they were and none of the
  importer's trust rules can be weakened; messages that came under OMEMO
  come in readable, as Conversations kept them decrypted, and marked
  OMEMO. `replace` is `replace_omemo` 1 by a new name; the two given and
  contradicting are refused before the file is read, and with nothing said
  the import is refused OMEMO_CONFLICT as before. `inspect_conversations_backup`
  answers `omemo_device`, the device id of the identity here (0 for none).
- **`message upload_file` can require encryption.** `encrypt: true`
  (anotherim-js issue #259) uploads only when the chat's file goes up
  encrypted at that moment; otherwise nothing is uploaded and the request
  is refused `{TACKY MESSAGE UPLOAD_CLEAR}` (its words name UPLOAD_CLEAR).
  A host uploading ahead of "Send unencrypted?" can no longer put a file up
  in the clear because a room opened between its `upload_encrypt` and the
  upload.

Changed
- **The import's `omemo` says what happened to the identity here.** The
  reply and `<ConversationsImported>` say `replaced` where an identity of
  another device gave way to the backup's (1.4.0 said `imported`), `kept`
  for `omemo: keep`, and `left_out` for `keep` where the account has no
  identity (the backup's not taken either).

## 1.4.0 — 2026-12-17

The 1.4 line: own devices verified by comparison and trusted only so,
another device's history unasked, the sync store's tiers with the old
lists folded in, WebXDC apps and a gateway's web apps, a file encrypted
exactly when its message is. The beta and release candidate sections
below hold each change. **The update from 1.3.x is one-way**, as
1.4.0-beta1 says: update every device of an account. No C ABI change
since 1.4.0-rc6. Since 1.4.0-rc6: the privacy choices are each
account's and the same on its verified devices; what was read under
OMEMO 2 is changed only by what came under OMEMO 2 (shared pins, call
invite answers, corrections and captions beside a 0.3 ciphertext, an
encrypted poll's results); a refused trust-message code changes nothing;
a history pull no longer ends at a page of chats with nothing to hand
over; the app's media backend may renegotiate; `message threads` has
`light`.

Upgrading: the privacy choices an installation held
(`messages_from_strangers`, `calls_from_strangers`, `send_chat_markers`,
`room_markers_public`, `send_chat_states`) become each account's at its
first sync read and are not changed by the update on a one-device
account; between devices that chose differently the more private value
wins, and a device where nothing was chosen takes the account's. A host
reads `setting privacy_status` for the values in force and writes with
`acc`. A pull of history that ended early since 1.4.0-rc3 begins again
once by itself.

Added
- **`message threads` takes `light`.** Each thread's id, parent, count,
  stamps and recent count alone, from one aggregate query: no root, newest
  row, title or unread count (`root_ts` 0, `title` and `unread` absent), for a
  timeline that draws a reply count under a root it already holds. Without
  it the reply is as before.
- **Video added to a running call on the app's media backend.** An app on
  the `host` backend whose peer connections renegotiate says so with the
  new tacky_type option `-media-renegotiate 1` (`open -renegotiate 1`),
  and the backend declares `renegotiate`: the app's own offer once a call
  stands becomes a `content-add` (or `content-remove`) and its answer a
  `setRemoteDescription` answer; the peer's `content-add` comes to the app
  as a `setRemoteDescription` offer and a `setLocalDescription` answer,
  and the app's answer becomes the `content-accept` or `content-reject`;
  each ends in `calls <Renegotiated>`, in a one-to-one call and a Muji
  call's leg alike. Without the option nothing changes: the peer's
  `content-add` is rejected. Tacky still adds no track to the app's
  connection itself, so an SFU call on `host` adds neither the camera nor
  a screen once under way, and `removeTrack` stays refused. An answer the
  app (or the page) could not apply leaves no error behind: the peer's
  next `content-add` or ICE restart is no longer refused for it.
Changed
- **The privacy choices are each account's, the same on all its devices
  (libtacky#88).** `messages_from_strangers`, `calls_from_strangers`,
  `send_chat_markers`, `room_markers_public` and `send_chat_states`, and
  the hosts' `contacts_first` and `send_idle`, are account settings now
  (`setting set -acc A`): two accounts in one client can differ, and the
  account's value is carried to its other devices in the sync store's
  verified tier, which only a device that counts as verified there can
  write (OMEMO trust `trusted`, a device the user trusted by hand without
  comparing keys included; not one trusted only by blind trust before
  verification), so a device the server adds never turns read receipts on
  elsewhere. Another
  device's change is told once as `setting <Changed>` with `synced` and
  `dev`. At each device's first read after the update, key by key: a
  device where nothing was chosen takes the account's value, told as
  synced, and puts no default (a new phone never resets the account);
  between a value chosen here and the account's the more private wins
  (devices already disagree; the first to update does not decide).
  `privacy_local` (an account setting, never synced) keeps a device's own
  values, and turned off again takes the account's without putting any. `setting privacy_status` names the devices that
  follow, so a host can say which device is on an older build, and each
  key's effective value (`values`) and its source (`sources`: account,
  installation or default), so a host never resolves "" itself. The
  installation's value stays the starting value of an account that has
  none, deciding until the account's first read; after it an unset
  account value is the key's default on every device. A write without
  `-acc` sets every account's value, a disabled account's too, when it
  changes the installation's. The first read ranks a value the account
  unset (a tombstone) like any other, and over a bucket an own device not
  verified here signed it puts only the private value, so no first read
  lowers what the verified devices hold (docs/protocol/sync-0.md §7.6,
  with the windows left). A host reads and writes the seven keys with
  `-acc` from now on.

Fixed
- **A pull of another device's history no longer ends at a page of chats
  with nothing to hand over** (issue #89). Since `all='true'` (rc3) the
  holder names every chat, counted 0 where it hands nothing over; the
  asker went on only after the last chat with a count, so a page of 500
  such chats (gateway contacts sort before names that start with a
  letter) ended the pull there, `<Pulled -kept 0>`, and the chats after it
  were neither pulled nor peeked in the archive. The list now goes on
  after the last chat named, bounded at 100,000 chats, and a pull begun
  since 2026-12-13 that had listed its chats (ended, or still walking
  them) is begun again once.
- **A corrected message is shown as read when the peer reads it.** A
  correction goes out under an id of its own, and the peer kept it as
  the message's: its `displayed` marker (and its receipt for the
  correction) named that id, which the sender's read lookup never
  matched, so the message stayed unread there, and the 1:1 reader did not
  move, until the peer read a later message. A marker or a receipt naming
  the id of our correction now moves the message it corrected, wherever
  the correction was sent or seen (its alias). `mark_displayed` names a
  corrected message by the id it came with, which its sender knows on
  every device and in every version.
- **A clear shared pin no longer pins or unpins a message read under
  OMEMO 2** (issue #91). A marker of `https://ns.another.im/pin/0` was
  judged by its sender alone, so one in the clear with the contact's or a
  moderator's address, which the server can write, set or took off the
  pin of a message that came sealed. A message read under OMEMO 2 now
  takes only a marker sealed under OMEMO 2, as a retraction since
  1.4.0-rc6; one read under 0.3 or in the clear still takes a clear one.
  A clear marker naming a message not stored yet counts only until that
  message turns out to have come under OMEMO 2, and leaves the sealed
  state beneath it. Where a chat reaches a device on 0.3 alone beside
  OMEMO 2 ones, a shared pin now goes sealed for the OMEMO 2 devices with
  its clear copy beside the ciphertext, instead of in the clear alone,
  which a 1.4.0 reader would refuse for such a message; a 1.3.x or
  earlier 1.4.0 candidate's clear marker there no longer counts for it.
  That form carries no XEP-0380 hint, which Gajim would show as a message
  it could not decrypt.
- **A corrected room message read from the archive is one message again
  (MUC/Sub).** A page of the account's archive with a subscribed room's
  copies was filed before the room had answered its disco#info, so its
  messages kept no XEP-0421 occupant id and their authors' corrections
  were dropped; a correction read later with the id (the room's archive,
  live) then matched no author and stayed a message of its own: a bot's
  answer and its corrected form showed twice in a thread. Such a page now
  waits for the room's answer, as its live events do, and a row stored
  without an occupant id takes its author's correction by the id its
  stanza carries once the room vouches for them.
- **A new OMEMO identity holds a spent one-time pre-key in its first
  catch-up (issue #97).** A new installation makes its key store only once
  our device lists answer, after the account's catch-up began, so the
  catch-up's hold of the pre-keys key exchanges spend (1.3.0-rc9) found no
  store, and each exchange left the holding to the catch-up: until that
  first catch-up was over, a second sender that drew the same pre-key as
  the first was unreadable. A store made during the catch-up (a first
  connection, a renewed identity) now holds them until it settles.
- **The results IQ of an encrypted poll (issue #95).** The
  `<poll-results/>` IQ goes in the clear: for a room's poll that went
  under OMEMO 2 its answer now names the options by emoji alone, without
  the option texts the envelope hid, and a clear answer saying closed no
  longer closes such a poll (its creator's sealed `<poll-closed/>` does,
  and a store where an answer closed one takes that close's tally). A
  closed poll whose close carries no tally shows the votes read, not an
  earlier answer's count. A late reader still sees the room's count.
- **A trust-message code refused in the verify window changes nothing.**
  `verify scan` applied a XEP-0434 trust-message URI before checking it
  held the key of the device being verified, so a code answered
  KEY_MISMATCH had already verified the other own devices it named (one
  the user declined among them) and kept unseen keys to trust their
  devices on arrival. The code is now read first and refused untouched
  (issue #90).
- **A Trust Message URI no longer lifts a declined device.**
  `omemo apply_trust_uri` (and the verify window's trust-message code)
  leaves a device the user declined untrusted, also one declined before
  its key came; its distrusts still apply, and the keys it keeps for
  devices yet to come are bounded as a trust message's are (issue #90).
- **A 0.3 pointer no longer rewrites or captions an OMEMO 2 message
  (issue #98).** Under OMEMO 0.3 only the body is sealed, and a
  correction's `<replace/>` or a caption's `<attach-to/>` lies beside the
  ciphertext, where a server can write one; a device on both lists has one
  fingerprint under both. A message read under OMEMO 2 now takes only a
  correction or a caption opened under OMEMO 2, as its retraction already
  did; the 0.3 one stays a message of its own. A message read under 0.3
  still takes the 0.3 forms Conversations, Dino, Gajim and Monal send. Our
  own close of our own such poll closes it here also when it went while
  OMEMO was not ready, or under 0.3 alone.
- **A clear answer no longer moves a sealed call invite, and a sealed
  answer from the archive is read (issue #96).** An XEP-0482 invite read
  under OMEMO 2 now takes only an `<accept/>`, `<reject/>`, `<retract/>`
  or `<left/>` opened under OMEMO 2, as a sealed message's retraction
  does since 1.4.0-rc6: the id of the invite's message (in a room its
  stanza-id) stands beside the ciphertext, and a clear answer naming it
  turned the invite into a missed call or one answered elsewhere. An
  answer beside a ciphertext is no longer read at all. A sealed answer
  brought by the account's or a room's archive now patches its invite
  instead of staying an empty message after a still pending one. An
  invite that came in the clear keeps taking clear answers (Dino's). A
  received XEP-0483 meeting invitation that came sealed is taken back
  only by a sealed retract.

## 1.4.0-rc6 — 2026-12-16

The sixth release candidate of the 1.4 line (there is no 1.4.0-rc5); no C
ABI change. A file goes up encrypted exactly when its message is, a clear
retraction or a clear .xdc can no longer touch what came sealed, the sync
store bounds stamps far ahead, and a room bot's XEP-0439 buttons can be
pressed. The update from 1.3.x stays one-way, as 1.4.0-beta1 says.

Added
- **A room occupant's XEP-0439 actions can be pressed.** The actions on
  an occupant's plain message in a room are pressed with a XEP-0045
  private message to that occupant, only while it still holds the nick
  (its XEP-0421 occupant id, else present since the message); the room's
  bounce is `<ActionRefused>` and a correction replaces the actions. A
  bot's answer is an ordinary message. Bot buttons are XEP-0439 alone:
  no extension of our own carries a keyboard layout.
- **`webxdc describe` and `webxdc file` take `id`**, the message whose card
  asks: they answer only when that message is the widget the instance
  serves, else `no app`, so a host keys its app cards per message and a
  later .xdc of the same thread, or a clear one in an encrypted chat, never
  shows or opens the instance's app (with `data`, the host's bytes are
  taken as that message's file).

Changed
- **A file goes up encrypted exactly when its message is (OMEMO).** A
  chat whose message goes in the clear, one-to-one or room, uploads in
  the clear: its https url with XEP-0066 OOB and the XEP-0447/SIMS share
  beside it. The installation setting `file_never_plain` is no longer
  read and leaves the schema (a host may keep the key for its own
  question). From 1.2.9 to 1.4.0-rc4 it uploaded such files encrypted
  with the aesgcm:// key in the clear beside the link, which kept the
  file from nobody who could read the message and showed other clients
  a link they could not open.

Fixed
- **A file sent directly keeps its thread on the receiver's side.** The
  announcement of a direct (XEP-0234) file carried the sender's XEP-0201
  `<thread/>`, but the receiver's row, made from the session-initiate,
  never took it: a threaded file showed on the timeline, and a WebXDC app
  sent directly was no instance there (no app to open). The announcement
  now puts a row in no thread into its thread, once (a later one never
  moves it), from the session's device only and, onto an encrypted file's
  row, only from inside the envelope; WebXDC looks at the row as at one
  just stored.
- **No old list or kept stamp far ahead freezes a list** (issue 86
  follow-up). A synced list (`pte_seal sync`) sealed more than half a day
  past now is refused, its stamp taken nowhere, so the list here still
  goes up over it, and such an item is not sealed again for a new device;
  chatsync's old mute list likewise. A list or record stamp an owner kept
  that far ahead (mute, pinned chats, unread marks, room groups, trusted
  senders, OMEMO chats, 1.3.10's trust list, the Matrix seeds, backup and
  verified users) is lowered to 1 at the next read and saved, so a real
  newer list or store entry wins; nothing is published for it.
- **A clear retraction no longer hides a sealed message.** A message read
  under OMEMO 2 is retracted only by a retraction its sender sealed under
  OMEMO 2 too (its `<retract/>` inside the envelope, as libtacky and
  Kaidan send it), live, by carbon, from the archive or waiting for its
  message; a `<retract/>` in the clear, or an archive's tombstone, is the
  server's to write and is dropped there, never a row. A message read
  under 0.3 still takes a clear retraction, which Dino, Gajim and Monal
  send (0.3 seals no `<retract/>`). A room's moderation, always in the
  clear, counts from the room's bare JID when it says `<moderated/>`.
  libtacky's own bare fallback (a retraction that could not be sealed)
  is still sent for other clients and the archive, and is not applied by
  libtacky on such a message.
- **A sync store stamp far ahead of now no longer stops the store or
  trust revocations** (issue 86). A stamp more than a day past now is
  never taken: such an entry is left out of the merge, such a head line or
  seal moves no clock, and a session's read puts the bucket (or head) up
  again without it, never on an event, so no two devices take turns.
  Through 1.4.0-rc4 one entry of another own device (blind trust is
  enough on the open tier; an unverified one's seal reached the verified
  tier through the head) stamped 10^30 moved the tier's clock there and
  every publish failed in the seal's date, for good; one stamped in the
  year 10000 stamped every later write, and every trust decision, in that
  year, so a contact's XEP-0450 distrust sent since was dropped as older.
  The clock follows another device's stamp up to half a day ahead, so
  writes here are never left out by a sibling a little behind. A clock,
  head line, trust decision or entry of this device kept so heals at the
  next start; another device's entry kept so stays, stamped so any real
  write beats it, and is not spread. A trust decision now orders trust messages from when it was
  taken here, never later than now. A seal that fails leaves its bucket
  waiting without stopping the others or `sync:<Settled>`. A device id
  past 31 bits in an entry or head line counts as 0.
- **A replay of an older sync item changes nothing (issue 87).** An entry
  a bucket's tombstone held until the 90-day horizon dropped it is not
  taken back from an older copy the server serves again, nor put up again
  from here, and a bucket emptied here keeps its horizon. An entry goes
  only for a copy sealed after the item that brought it here, so an older
  copy no longer deletes what the 1.3 lists' moves put in at their old
  stamps (a moved mute lost, the chat unmuted); stamps, and so the order
  of trust decisions, stay as they were. Entries the release candidates
  moved count as brought at the newest stamp the device had seen; an
  item sealed more than half a day ahead counts as brought now and
  deletes nothing.
- **A clear .xdc no longer replaces a sealed app** (issue 85). In a
  chat or room whose clear WebXDC updates are dropped (OMEMO on, a secret
  chat), a widget that came in the clear is no widget either: it neither
  starts an instance, nor takes its origin over, nor is served by `webxdc
  describe` and `webxdc file`, so a server backdating a clear .xdc into
  the archive under the instance's thread, or a clear `<retract/>` of the
  sealed widget followed by a clear .xdc, cannot put another app behind
  the sealed card. Only the widget an instance is pinned to (its
  origin's first) is its app: retracted or moderated, the instance has no
  app, and nothing falls through to a later .xdc of the same thread; a
  retracted message of the thread that was no widget is nothing to it. An instance pinned to us is
  never taken over by another sender's older widget, and a row offering
  one file both as an app and under another media type (so that an
  automatic fetch of the picture puts the app on disk) has no app. A pin
  taken from a clear widget (by 1.4.0-rc4, or while the chat was clear)
  is dropped and the origin found again; the pin now says whether its row
  came sealed. Whenever the app an instance serves changes (its origin moved,
  its widget retracted) every widget row of its thread is told again as
  message `<Edited>`, for a host to redraw its cards. Left as it is: an
  app sent in the clear before a chat's OMEMO was turned on no longer
  opens there; under OMEMO 0.3 the server can move a sealed .xdc the same
  peer sent under another instance's thread; in a room a member holding
  its keys, with the room's server backdating its sealed .xdc, can still
  take over an instance that is not ours.

## 1.4.0-rc4 — 2026-12-14

The fourth release candidate of the 1.4 line; no C ABI change. Read points
go out only when the node needs them, a resumed stream keeps its PEP
service, and a gateway's Retry can turn a notice into its file. Openfire
now gates a release beside Prosody and ejabberd. The update from 1.3.x
stays one-way, as 1.4.0-beta1 says.

Added
- **A correction can bring a file to a notice.** A sender's correction
  carrying files (XEP-0447, XEP-0385, XEP-0066) gives them to a row that
  held none, so a gateway's notice of a file it could not bridge becomes
  that file once its XEP-0439 Retry fetched it; a row's own files are
  never replaced. The sender's error bounce of a press of ours
  (`message select_action`) is the new event message `<ActionRefused>`
  with its condition and words (the newest 64 presses remembered, in
  memory only), so a host can stop waiting and say why.

Changed
- The XEP-0490 read points live in mds.tcl and the server clock offset
  in serverclock.tcl (a refactor; no behaviour change).

Fixed
- **No read point is published that the node did not need.** A read made
  while the stream is down, or before this stream's fetch of the node is
  answered, is held and weighed once the node is known; a point at or
  behind the node's item goes nowhere. Through 1.4.0-rc3 such reads went
  out later, or all again after a fresh bind, and the server took each as
  a read made now, withdrawing the account's notices of the chat on its
  other devices.
- **A resumed stream (XEP-0198) knows the account's PEP service again**:
  what its disco#info said before the drop holds at the `<Resumed>`, and
  private publishes made while the link was down go out then. Through
  1.4.0-rc3 a private publish after a resume (a read point, a bookmark,
  the sync store) waited a minute and was refused.

Tests
- Openfire's rig gates as Prosody's and ejabberd's do (`make gate`,
  `test-tacky-rigs`); MongooseIM runs apart and informs. Every Openfire
  and MongooseIM failure of 1.4.0-rc3's rigs triaged: ours or the rig's
  fixed, the servers' limits marked with their reasons (docs/rigs.md).
- test_webxdc.tcl: an app packed as the web toolchains pack one, sent into
  a public semi-anonymous room as an encrypted upload.

## 1.4.0-rc3 — 2026-12-14

The third release candidate of the 1.4 line; no C ABI change. A correction
that matters makes a read message unread again, a room's threads come as a
list, the settings are typed in the schema, and a fresh install lists every
contact's chat of the last 30 days. Payments, MLS, stories, OpenPGP and
Delta Chat stay parked; planned for 1.5. The update from 1.3.x stays
one-way, as 1.4.0-beta1 says.

Added
- **An edit that matters makes a read message unread again.** XEP-0308
  sets no limit on when a message is corrected or how much of it
  changes. A correction is still applied in place, but a peer's
  correction of a message you have read is now unread again when it
  comes more than an hour after the message, or rewrites it: more than
  30 % of the text by edit distance, a different number, a negation
  more or less. A typo fixed within the hour stays quiet, and so do
  words added at the end. The row carries `Message.unread_again`
  (`late` or `changed`), counts in `ChatEntry.unread`, `unread_mentions`
  and the new `unread_again`, `message own_read` names the first such
  row (`unread_again_id`, `unread_again_ts`) and `message mark_own_read`
  naming it reads it. `notify <Notify>` tells it once, quietly, with
  the new `edited`: at most one a message in five minutes, by the
  chat's policy as a mention. The read point (XEP-0490) does not move
  and nothing is sent; the state is this device's alone. Settings:
  `edit_attention_minutes` (60) and `edit_attention_percent` (30), 0
  for off. See docs/corrections.md.
- **A room's threads as a list** (XEP-0201), for a threaded view of any
  room: `message threads` gives each thread a title (a `<subject/>` sent
  in the thread, else its first words), its newest message, its unread
  and recent counts, and with `general` the messages in no thread as one
  more row; `history` and `goto` take `general` too. `mark_own_read`
  with `thread` reads one thread, and the chat's unread count follows.
  `ChatEntry.threaded` says a room calls itself threaded (a forum);
  message `<Threads>` tells a change. A subject-only room message with a
  `<thread/>` names that thread, not the room.
- **Typed settings.** The `setting` module's `settings` in the schema
  types every key libtacky reads: type (bool, int, string, enum),
  default, min/max or values, scope (installation or account), and
  `readonly_raw` (a destructive or plaintext switch, a path) or `secret`
  for a host's raw editor; `check-api` holds each default to its bounds,
  the handbook lists them, and the TypeScript bindings carry them as
  `SETTINGS`. `setting set` now refuses a value outside a typed key's
  bounds (errorcode `TACKY SETTING INVALID`, nothing written); empty
  still clears, and a key the schema does not type stays free-form.
- **Installation setting `profile_styles`** (the host's "Show profile
  styles", `0` or `1`, unset `1`). At `0` no account subscribes to,
  asks, keeps or tells anyone else's avatar (XEP-0084 and XEP-0153),
  mood, activity, tune or shared items (profile style, cover): their
  +notify leaves our caps. Turning it off drops what was kept of others,
  each told as its usual change with nothing, and sends our presence
  once; our own avatar, mood and items are unaffected.

Changed
- **A reply's quote keeps what was answered.** `Message.reply_body` is
  what the message said when the reply was made, from its kept forms;
  a correction after the reply no longer rewrites the quote. With
  `preserve_history` off it shows the words as they are, as before.
- `Message.edited_ts` is documented as the correction's own time: the
  archive's stamp or a delay our server or the room wrote, else the
  arrival, never a time the sender wrote. The behaviour is unchanged.
- The store gains `chat_message.unread_again`, added in place at the
  first open.

Fixed
- **An account at an IPv6 address** (`alice@[::1]`, RFC 7622's IP
  literal domain) is taken by `account add` and dials that address;
  `[::1]` was refused as an invalid JID, and the resolver and TLS were
  handed the brackets. localhost and IPv4 addresses were taken already
  (anotherim-js #228).
- **A fresh install lists every contact's chat of the last 30 days**
  (libtacky#82). The first walk reads 1,000 archive items, markers,
  receipts and reactions among them, and one busy chat could take them
  all within hours: a contact whose newest message was older had no row.
  After the walk each roster contact, and each chat our other devices'
  read points name (XEP-0490), that still has no row is asked for its own
  newest page (`with`, 10 results, four queries at a time). An existing
  store is peeked the same way once, after its next catch-up. The window
  is the new installation setting `first_sync_days` (unset 30), the first
  walk's too.
  Another device of ours, once verified, names the rest: a pull of its
  history asks its chats with `all='true'` (history/0, same namespace:
  every chat it has a message of, count 0 where it hands nothing over),
  and those inside the window with no row here are asked of the server's
  archive too, senders outside the roster among them.
- **A chat with a domain-only JID** (a component, bot or gateway such as
  `bot.example.org`). `gateway resolve` now takes a bare domain (with a
  dot, `localhost` or an IP literal) as XMPP instead of
  `not-an-address`. Its chat is no longer held for an OMEMO device list
  that a component never publishes; it goes in the clear unless the
  user turns OMEMO on.

## 1.4.0-rc2 — 2026-12-14

The second release candidate of the 1.4 line; no C ABI change. XEP-0450
automatic trust is on by default, and a bot's web apps no longer depend on
the Telegram secret-chats setting. The update from 1.3.x stays one-way, as
1.4.0-beta1 says.

Changed
- **Automatic trust is on by default** (XEP-0450 over XEP-0434 trust
  messages, `omemo auto_trust`). When you verify a contact's device, or a
  new device of your own, your contacts' devices that verified you learn
  it too: a contact who verified you no longer has to verify your new
  device again. An account that never touched the switch is on, a new
  one too; one turned off with `set_auto_trust` stays off. It works
  between OMEMO 2 devices; an own device is still trusted only through a
  comparison, and a contact's trust message still counts only for that
  contact's own keys.
- **A refused device of your own is told to your contacts** (XEP-0450
  §4.3.1): refusing one sends its distrust to each contact with a device
  you verified, as verifying one sends its key. Before, it went to your
  own devices alone.

Fixed
- **A bot's web apps no longer need Telegram secret chats on.** With
  `mtproto_enabled` at 0, a gateway contact's `mtproto_capable` was 0
  too, so a front end that follows it hid the bot's web apps. The word
  now follows only the gateway's https://ns.another.im/mtproto/1;
  `mtproto_enabled` still refuses secret chats (`start`, `accept`).

## 1.4.0-rc1 — 2026-12-13

The first release candidate of the 1.4 line; no C ABI change. It takes in
1.4.0-beta4 (tagged, never published: the webrtc backend's device module
only during a call) and adds the read state re-fetched when a session
becomes active, an album in the clear that Openfire's archive keeps, and a
clearer error for a send no trusted key reaches. The update from 1.3.x
stays one-way, as 1.4.0-beta1 says.

Fixed
- **No audio device module without a call** (the webrtc backend, since
  the module watch of 2026-12-07). The backend made libwebrtc's factory and
  its device module when it opened, at the client's start, and the
  module's watch asked it four times a second whether it played and
  recorded, a pair of info lines in the host's log each time. The
  microphone was never opened (the module only connected to the sound
  server), but the module and its watch ran with no call. The factory
  and module are now made by the first pc and dropped with the last; the
  device list without a call makes a module of its own and drops it; the
  watch asks nothing about a side no call started. libwebrtc's info and
  verbose lines reach the host as debug, its warnings as warnings and its
  errors as errors.
- **Read state: chats read on another device while this one was inactive
  are marked read when it becomes active** (XEP-0490 re-fetch). ejabberd's
  mod_client_state keeps one PEP event per sender and node for an inactive
  session, so of several chats read elsewhere meanwhile only the last
  arrived; at client `<Active>` the node urn:xmpp:mds:displayed:0 is read
  again and its items applied forward only.
- **An album in the clear reaches the account's other devices on
  Openfire.** Its announcement (the message that lists the files) had no
  body, and Openfire's archive (the monitoring plugin) keeps only messages
  with a `<body/>`, whatever their `<store/>` hint: a device that read the
  album from the archive (one off the stream when it was sent, the
  sender's or the peer's) got its files' source messages and no album, so
  nothing showed. The announcement now carries the stand-in body "An album
  of N files", marked whole as XEP-0447's fallback (XEP-0428), which
  readers with XEP-0447, ours included, do not show.

Changed
- An OMEMO send to a contact none of whose devices can be written to for
  their trust says so: errorcode {TACKY_OMEMO_TERMINAL UNDECIDED} while a
  key awaits the user's decision (blind trust off, or beside a verified
  key), {TACKY_OMEMO_TERMINAL UNTRUSTED} when every one was distrusted, and
  the failed row's `error` reads "no usable recipients for JID: 2 of its
  devices' keys await a trust decision (blind trust is off)" rather than
  "no usable recipients for JID" alone. `fail_reason` stays `encrypt`.

## 1.4.0-beta3 — 2026-12-12

The third beta of the 1.4 line; no C ABI change. A verify request from an
own device replaces a session of ours gone manual, so one window shows the
emoji; the notification hints move to one namespace,
https://ns.another.im/hints/0 (servers first); the people directory's
listing is removed; and the browser build keeps its largest functions out
of WebKit's optimizing wasm tier, which made Safari kill the tab. The
update from 1.3.x stays one-way, as 1.4.0-beta1 says.

Fixed
- **One verification window for one own device** (anotherim-js
  0.10.0-beta2 showed two). A session started while the other device's
  seal key or capabilities were not in yet went manual and then answered
  that device's own request `conflict`; the request now ends the manual
  session (cancelled `conflict`, nothing sent) and runs as the responder's
  session. docs/protocol/verify-0.md §3.7.
- **Safari no longer kills the browser build's tab** (iPhone: "A problem
  repeatedly occurred"). WebKit compiled Tcl's bytecode engine and
  SQLite's two big loops in its optimizing wasm tier at every page load,
  each just under its 100,000-byte limit, for gigabytes and minutes of
  CPU. platforms/wasm.mk now inlines into them (tclExecute.o at -O1 with
  every helper inlined; sqlite3VdbeExec and yy_reduce marked flatten),
  which puts all three over the limit: in WebKitGTK the tab peaks at
  441 MB logged out (2.75 GB before) and 583 MB at sign-in (3.18 GB),
  sign-in time unchanged, Tcl and SQL as fast; tacky.wasm grows 264 KB.
  tools/wasm-func-size.py fails the build if any of them shrinks back.

Changed
- One namespace for the notification hints, https://ns.another.im/hints/0
  (docs/protocol/hints-0.md, written as a XEP-0334 extension): `<silent/>`,
  `<no-push kind/>` and a server's `#sealed-signals` disco feature replace
  https://ns.another.im/silent/0, https://ns.another.im/push-hint/0 and
  https://ns.another.im/push/sealed-signals/0, meaning unchanged. Only the
  new names are written; the old ones are read (silent/0 also advertised,
  either sealed-signals name accepted) until the release after 1.4.0, then
  removed. Update servers first: a server that knows only the old names
  pushes a `<no-push/>` message and announces a `<silent/>` one loudly.

Removed
- The people directory's listing (the people directory is no longer part
  of the product): `search listing` and `search unlist` (the XEP-0077
  registration with a directory, since 1.4.0-beta1; the listing since
  1.0.8) are gone from the wire, the module and the handbook, and
  docs/protocol/directory-0.md with them; https://ns.another.im/directory/0
  stays retired. The XEP-0055 search stays as it was (`search services`,
  `search form`, `search submit` against any service with
  `jabber:iq:search`), and so do the gateways' XEP-0077 registration
  (`gateway registration`, `register`, `unregister`).

## 1.4.0-beta2 — 2026-12-12

The second beta of the 1.4 line; no C ABI change. Two fixes: a contact's
devices no longer drop out of the sends after the update from 1.3.x, and a
caption is no longer hidden by clients that honour XEP-0428 (libtacky#80).
The update from 1.3.x stays one-way, as 1.4.0-beta1 says.

Fixed
- **A contact's devices no longer drop out of the sends after the update
  from 1.3.x** (1.4.0-beta1: "Message not encrypted for this device" on
  the contact's side). An own device trusted by a bare tap signs for the
  trust decisions since 1.4.0, so its decisions, ignored on 1.3.x, apply
  at the update; 1.3.x never recorded a blind trust by hand, so a
  contact's verification came without the blind trusts of their other
  devices and ended blind trust for them on the device that read it. The
  move now carries those blind trusts as `blind` entries (a device that
  moved under beta1 does it once at its next session, which also restores
  the devices on our other devices), and a verification taken before the
  move leaves the contact's devices in use trusted blind instead of
  dropping them. A verification taken since ends blind trust as before.
  docs/protocol/omemo-trust-0.md §9.
- **A caption no longer marks its words as the file's fallback** (libtacky#80:
  Dino hid the caption). `send_file -caption`, `set_caption` and an album's
  caption sent `<attach-to/>` with the whole body marked a XEP-0428
  fallback for urn:xmpp:sfs:0, which XEP-0447 keeps for a restatement of
  the file; the caption is now `<attach-to/>` and its words alone, in the
  clear, in a room and under OMEMO, a retry included, and carries the
  `caption` push hint in the clear too, since the push service told a
  clear caption by that fallback. Captions in the old form are still
  read and shown.

## 1.4.0-beta1 — 2026-12-12

The first beta of the 1.4 line; no C ABI change. **The update is one-way.**
A device on 1.3.x beside updated devices of the same account stops syncing
with them, both ways, the mute list, pinned chats, chats marked unread,
groups of rooms, a MUX room's listed channels, the senders trusted for
auto-download, the per-chat OMEMO choices, the OMEMO trust decisions (XEP-0450
trust messages still cross) and the Matrix verification data, until it is
updated; its own lists are merged in when it is, and nothing is lost. Update
every device of an account. There is no way back: an updated device moves its
lists into the sync store and deletes the old nodes. An own device trusted on
1.3.x by a bare tap ("Trust blind" too) counts as verified after the update
(history transfer unasked, the verified sync tiers, the Matrix seeds) until
its trust is taken back. In it: own devices verify each other by eight emoji
(verify/0) and are trusted only through a comparison; history/0 asks nobody;
the sync store's three tiers with ten lists folded into them; WebXDC apps
(XEP-0491: describe, file, inspect over a bounded zip reader) and a Telegram
bot's web apps through the gateway; saved GIFs and apps kept in the account's
own PEP; `file upload` from the host's bytes; OTR by XEP-0378 and the people
directory by XEP-0077; scheduled messages, otr/0, directory/0 and the readers
of drafts/1 and p2p/0 removed.

Added
- Interactive verification of another device of the account
  (https://ns.another.im/verify/0, module `verify`): `verify start` asks
  our device, which opens its window by itself (`verify <Session>`); both
  show eight emoji over both pinned keys and two nonces (the initiator's
  committed first), and each marks the other verified only once both
  users confirmed. The session's code scanned on the other device verifies
  both at once; a device that cannot speak this gets the fingerprints and
  the code, one way. `verify undecided` and `<Undecided>` remind of own
  devices the user never decided about, each time one is seen online
  (docs/protocol/verify-0.md).
- The sync store has three tiers, one node each with the same format
  (the limits per node; the open tier's are larger, below): the open one of 1.3.0
  (https://ns.another.im/sync/0), `…/sync/0#verified` (written and believed
  only when signed by this device or one of ours the user verified) and
  `…/sync/0#secret` (sealed to verified devices as well). The space
  `tacky` is libtacky's own: its entries are kept, merged and published
  like a host's but never told to a host (no `sync <Changed>`). A bucket
  of the verified or secret tier signed by an own device not verified
  here is never merged; at a session's read a device holding entries of
  it publishes its own copy over it. The lists libtacky kept on nodes of
  their own move into it (Changed, below; docs/protocol/sync-0.md §3, §6,
  §7.4, §7.5). Devices of 1.3.10 ignore the two new nodes.
- Each old per-type node a device moved into the sync store is deleted
  by it once the move is done: an owner `<delete/>` of mute/0,
  chatpins/0, chatunread/0, folders/0 (the private list, never the
  bookmarks' extension), autofetch-senders/0, omemo-chats/0,
  omemo-trust/0, matrix-verified/0 and matrix-secrets/0, once per device
  and node (account setting `sync_old_deleted:<type>`), never before that
  device's move nor while its store is local. A node already gone counts
  as done; a refusal is tried again at the next session and left after a
  second. drafts-keys/0 and the bookmarks are never touched. A 1.3.10
  device of the account notices nothing (ejabberd sends no delete
  notification to `+notify` followers) and puts its node back at its next
  session; 1.4 does not delete it again, 1.5 cleans up for good
  (docs/protocol/sync-0.md §7.5).
- The sync store's open tier holds 4 MiB and 16384 entries, 128 KiB a
  bucket (1 MiB, 4096 and 48 KiB before; the owner's ruling); `sync
  status` says so. The verified and secret tiers keep the old limits. A
  1.3.10 device beside a store past its own limits loses nothing and drops
  nothing: it reads and merges, and its own writes are refused (`TACKY
  SYNC FULL`) until it updates (docs/protocol/sync-0.md §2).
  it publishes its own copy over it. No list moves yet; their owners
  follow (docs/protocol/sync-0.md §3, §6, §7.4, §7.5). Devices of 1.3.10
  ignore the two new nodes.
- WebXDC apps can be run: `webxdc describe` reads an instance's .xdc
  (through the file module, an encrypted-at-rest file decrypted in
  memory, or bytes or a path the host hands over) and answers its name,
  icon, source url, files, selfAddr and selfName (Cheogram's values) and
  its document and summary; `webxdc file` answers one of its files from
  memory, `webxdc inspect` reads a .xdc in no chat. The archive goes
  through a new bounded zip reader, `tacky::core::zip` (32 MiB, 2000
  entries, 16 MiB a file, 64 MiB together; bombs, traversal, encryption
  and zip64 refused).
- `file upload` takes the bytes from the host (`data`, base64, with
  `name`) instead of a `path`, at most 64 MiB: the browser build's page
  keeps a file's bytes itself. With `encrypt` 1 it answers the
  `aesgcm://` url, sending nothing to anyone.
- Two well-known `shared` keys of the sync store, kept by hosts:
  `gif/<sha256>` and `app/<sha256>`, an account's saved GIFs and saved
  WebXDC apps, each with the key and IV of its bytes, sealed once by the
  host and kept in parts as the account's own shared items
  `saved.<16 hex>.<n>` (audience the account alone)
  (docs/protocol/sync-0.md §7.1).
  An entry may carry `used` (when it was last sent): a host out of room
  removes whole items, the least recently used first, to save a new one.
- `shared fetch`: the bytes of our own shared items' blobs on the host's
  word, answering which hashes it fetched and which are missing. Our own
  keys starting `saved.` (those parts) are lazy: nothing fetches their
  bytes at sign-in, on a catch-up or on an event; every other key of ours
  is fetched as before (docs/protocol/sync-0.md §5).
- A `shared put_blob` or `shared publish` the server refuses over its
  quota of the account's PEP (`resource-constraint`) fails with words
  starting `storage full`.
- `shared put_blob` keeps an audience's data node under 900 items (a
  default ejabberd keeps 1000 and drops the oldest past it): one more is
  refused, nothing sent, with the same `storage full` words (errorcode
  `TACKY SHARED NODE_FULL`); about 63 MiB of saved items an account.
- A Telegram bot's web apps through the gateway, as part of
  https://ns.another.im/mtproto/1 (no new version: an older gateway marks
  nothing and refuses the iqs): a received message's buttons its
  `<webapps/>` marks carry `app` and `app_ref` (Message.actions,
  Message.responses); `mtproto webapp_open` asks the bot for the page of
  a button or of its menu or main app (an https url, a session, how often
  to keep it), `webapp_keep` and `webapp_send_data` keep it and send its
  data back, `webapp_list` says what the bot offers. Asked only of the
  chat's bare JID, a ref only of the sender of a received message that
  offered it in the clear. The url, a bearer secret, goes to the host
  alone and is blanked in the XML console and the logs. The four are
  answered in the browser build and a build without MTProto too. Only a
  bot on a gateway the account is registered with that lists mtproto/1
  offers them: anyone else's marks are not shown and requests to anyone
  else are refused (`not a web app gateway`)
  (docs/protocol/mtproto-1.md, "Web apps").
- XEP-0378 OTR discovery: `urn:xmpp:otr:0` is advertised while
  `otr_enabled` is on, and a contact's device announcing it is
  `otr_capable` (and the one a bare `otr start` asks first).

Removed
- https://ns.another.im/drafts/1 is no longer opened: a `<draft/>` of it is
  refused as any element but a sealed/1 `<sealed/>`. No tagged release
  wrote the name (docs/protocol/drafts-1.md).
- https://ns.another.im/p2p/0 is no longer read: an announcement of a
  direct file from a build before 1.1.0-beta1 is the text of its body
  (one naming an `id` shows an attachment with no address), and the `<p2p/>` beside a legacy OMEMO ciphertext is
  dropped (docs/protocol/p2p-0.md).
- https://ns.another.im/otr/0 is neither advertised nor read: XEP-0378's
  `urn:xmpp:otr:0` replaces it. A 1.3.10 device, which announces only
  ours, is `otr_capable` no more until it updates; its whitespace tag
  still marks it (docs/protocol/otr-0.md).
- https://ns.another.im/directory/0 is no longer sent: `search listing`
  and `search unlist` speak only XEP-0077 with the directory, and one
  that does not advertise `jabber:iq:register` (a directory before
  anotherim-server's XEP-0077 path) answers `-onerror`
  (docs/protocol/directory-0.md).
- Scheduled messages (https://ns.another.im/schedule/0, since 1.1.4) are
  gone: the module `schedule` (`supported`, `list`, `edit`, `cancel`,
  `send_now`, `<Changed>`), `at` on `message send`, `send_file`,
  `send_album`, `upload_slot` and `stickers send`, Message's
  `scheduled_at` and `schedule_id`, and the type ScheduleSupport. What a
  store kept for a scheduler moves into the history once, at the
  client's start: one already released as sent, any other failed
  (`delivery`, or `upload` when a file of it was not up, `error` "not
  sent: scheduled sending was removed"), never sent on its own; Retry or
  retry_upload sends it now. Silent messages stay
  (docs/protocol/schedule-0.md).


Changed
- The senders trusted for auto-download (`file trust_sender`) are synced
  as one entry each in the sync store's verified tier (`sender/<jid>`,
  `sender/<room>/<occupant-id>`), so two devices trusting different
  senders at once both keep them; an entry signed by an own device not
  verified here is not taken. Each device reads
  https://ns.another.im/autofetch-senders/0 once to move its list (when
  it had one, or no device of ours moved it yet), then neither reads nor
  writes it, and drops its `+notify`. Devices of
  1.3.10 keep their old list among themselves until they update
  (docs/protocol/sync-0.md §7.4, §7.5).
- The mute list moved into the sync store's open tier: one entry
  `mute/<chat>` per chat in space `tacky`, so two devices muting
  different chats at once keep both (the whole list on
  https://ns.another.im/mute/0 kept one side). Each device reads the old
  node once at its first session after the update, under its old rules,
  and puts its list in at the list's stamp, a newer entry winning; then
  never reads, writes or advertises it again. A device
  without an OMEMO identity no longer publishes its mute list in clear:
  it stays on the device. 1.3.10 devices keep the old node among
  themselves until they update; a room's XEP-0492 setting in its bookmark
  is untouched (docs/protocol/sync-0.md §7.4, mute-0.md).
- The Matrix cross-signing seeds (with the key backup's key) live in the
  sync store's secret tier (`matrix-secrets`) and the users we verified
  in its verified tier, one entry each (`matrix-verified/<mxid>`), so two
  devices verifying different users at once keep both. Each device reads
  https://ns.another.im/matrix-secrets/0 and matrix-verified/0 once to
  move them in, then never reads, publishes or advertises them again
  (1.3.10 devices go on with them alone). No device makes
  seeds while the secret tier's read failed or its entry there is not
  readable yet (docs/protocol/sync-0.md §7.4, megolm-0.md §8.2).
- A WebXDC update or realtime data arriving in the clear in a chat or room
  where ours would go sealed (its OMEMO on, the contact not one without
  any OMEMO) is dropped, never filed or told, live or from the archive.
  Updates sent in the clear before OMEMO was turned on in a chat are no
  longer taken from the archive by a device catching up afterwards, and
  Cheogram's clear updates in an OMEMO chat are not read.
- WebXDC realtime data is sent in the form Cheogram and Monocles send and
  read, `<x xmlns='urn:xmpp:webxdc:0'><data/></x>` in a no-store chat
  message (groupchat in a room), instead of XEP-0491's headline with a
  direct `<data/>`, which is still read. Cheogram's form was filed as an
  empty update before.
- `search listing` and `search unlist` list the account in a people
  directory by XEP-0077 (a submitted `jabber:iq:register` form,
  `<remove/>`) when the directory's disco#info has `jabber:iq:register`;
  never towards the account's own server or a JID that is not a bare
  domain. A directory without it is refused with nothing sent, the error
  saying why (Removed, below).
- A blind trust the user gives a contact's device (`omemo trust -state
  trusted -blind 1`, the new-device prompt's "Trust blind") goes to the
  account's other devices as a state `blind` of its trust entry (in the
  sync store's verified tier, below), so the prompt answered on one device
  is not asked again on the next: there the device becomes trusted, not
  verified, once that device has pinned the same key itself. A key
  verified there stays verified; between a blind trust and a refusal the
  newer wins. Blind trust the setting gives on its own is still not
  synced, and a `blind` entry about a device of the account's own is
  never applied (Host-visible, below). docs/protocol/omemo-trust-0.md.
- The chat list's pinned chats, chats marked unread and the groups of
  rooms with no bookmark, and a MUX room's channels listed in the chat
  list, move into the sync store's open tier, one entry per element
  (`chatpin/<chat>` `{"weight":N}`, `unread/<chat>` `{"ts":N}`,
  `folders/<room>`, `channels/<room>`), so changes made on two devices at
  once both hold (pins made at once are both kept). The open tier takes an
  entry from any own device OMEMO encrypts to: the signer rule loosens from
  verified to usable (the owner's ruling). Each device reads the old nodes
  (chatpins/0, chatunread/0, folders/0's private list) once, under their
  old rules, and the rooms' old `<channels/>` bookmark element once, to
  move them in, and never writes them again; a device of 1.3.10 keeps
  using them until it updates. A move writes only
  the moved chat's weight while there is room, and only the rows whose
  place moved are re-emitted. Secret chats' pins and marks stay on the
  device, and a device without an OMEMO identity keeps all of these to
  itself (its pins went up in clear before): `bookmarks set_listed` fails
  there with {TACKY SYNC FULL} or "no sync store" as the store says
  (docs/protocol/sync-0.md §7.4, §7.5).
- The per-chat OMEMO choices and the OMEMO trust decisions move into the
  sync store's verified tier, one entry per chat (`omemo-chat/<jid>`) and
  per device decided about (`omemo-trust/<jid>/<device>`, at the
  decision's own stamp), merged per entry: two devices changing different
  chats at once both keep theirs, and a compacted accepted key is a
  tombstone. The trust rules are unchanged (same key, waiting for the pin,
  a verification kept, newest per device). Each device reads
  https://ns.another.im/omemo-chats/0 and https://ns.another.im/omemo-trust/0
  once to move its lists in and then never writes them, nor advertises
  their `+notify`; a start's `pull` of `<NewDevice>` waits for that read.
  A 1.3.10 device keeps using the old nodes and no longer sees the updated
  devices' choices, nor they its, until it updates; their trust decisions
  reach each other only as XEP-0450 trust messages, when automatic trust
  is on (docs/protocol/omemo-chats-0.md, omemo-trust-0.md, sync-0.md §7.4,
  §7.5).

Host-visible
- history/0 asks nobody: a device of the account verified on both sides
  is answered at once. Removed: `history allow`, `history deny`, the event
  `history <Asked>`, and `HistoryDevice.allowed` and `.asked`;
  `HistoryStatus.mode` is `off` or `auto`. A yes or no an older version
  kept is deleted at the next session: taking a device's verification back
  is how one stops it, and `history_sync` "0" turns the protocol off. A
  holder before 1.4.0 still asks its user; the asker waits for it as
  before (`<Waiting>`, `HistoryDevice.waiting`). docs/protocol/history-0.md
  §3.4.
- The account's own devices are trusted only through a comparison (the
  owner's rulings of 2026-12-12): `omemo trust -state trusted`, with
  `-blind 1` or without, and `omemo accept_identity` on a device of the
  account's own fail with {OMEMO OWN_VERIFY} (the message starts with
  `OWN_VERIFY:` and names `verify start`) and change nothing; `untrusted`
  and `undecided` still go. An own device becomes trusted through the
  verify window (emoji, fingerprints, its code), `omemo apply_trust_uri`,
  a device link, a verification synced from an own device that counts
  (omemo-trust/0 non-blind, XEP-0450), the Matrix SAS, or a backup. A
  synced `blind` entry for an own device is not applied, and an own
  device's new key accepted on another device leaves it undecided.
  `verify start` on an own device whose key changed pins the claimed key
  (undecided) and verifies it; `verify undecided` and `<Undecided>` name
  such devices too. For own devices trusted is verified: an own device
  trusted here is answered and asked by history/0, signs the synced lists
  (`-signer verified`: omemo-trust, omemo-chats, chatpins, chatunread,
  folders, autofetch-senders, the Matrix lists) and gets the Matrix
  cross-signing seeds; one the blind-trust setting alone covers
  (undecided) counts for none of it, and a contact's devices and
  `trust_list`'s `verified` are unchanged. RISK: an own device trusted
  before 1.4.0 by a bare tap (blind or not) keeps counting; taking its
  trust back (`omemo trust -state undecided|untrusted`) ends that
  (history-0.md §5, omemo-trust-0.md §7, sealed-1.md §7, verify-0.md §5).
  A Conversations backup's TRUSTED own device is imported undecided.

Security
- `matrix trust -trust verified` on a Megolm device of the account's own
  Matrix user no longer trusts the OMEMO device bound to it (megolm-0
  §8.3): a bare tap is no comparison, so that OMEMO device stays as it was
  and is not answered by history/0, believed as a signer of the synced
  lists or given the Matrix seeds. A SAS or the cross-signing chain still
  crosses, a block too, and a contact's devices are unchanged. A tap
  stored before 1.4.0 does not cross either when the binding is judged
  again.

Fixed
- A sync store bucket put up over one its publisher could not read no
  longer deletes entries account-wide. On the verified and secret tiers
  a device that does not verify another own device put its copy over that
  device's bucket at a session's read, and on every tier a copy went up
  over a bucket still unreadable after the grace, sealed by a device no
  longer listed, or whose fetch failed in that session's read; that copy
  carried the publisher's `gc`, so every device merging it dropped (and
  told deleted) its own entries older than that horizon: synced senders,
  per-chat OMEMO choices, Matrix verifications written at their old
  stamps by a 1.4.0 move. Such a copy now carries no `gc` and is not
  compacted for 90 days after it went up, a mark kept per bucket across
  restarts (docs/protocol/sync-0.md §4, §6).
- The sync store's two-minute grace for a bucket or head this device
  cannot open now elapses for a device whose sessions are shorter than
  that: it was kept in memory and started again at every session's read,
  so a phone held its own changes to that bucket (and the head) back for
  good. The grace counts from the first read that found the item
  unreadable, across sessions and restarts (kept in the module state);
  it ends when the item opens, when this device's copy goes up over it,
  or when a whole read no longer finds it unreadable, and a failed read
  keeps it (docs/protocol/sync-0.md §4).
- A read of an old per-type node that failed (a timeout, the stream gone,
  any error but item-not-found) no longer counts as read for the move
  into the sync store: the mute list, the pinned chats, the chats marked
  unread, the rooms' groups, the auto-download senders and the OMEMO chat
  choices and trust decisions moved the device's stale list in, marked it
  moved and deleted the node, so what another device had removed came
  back account-wide. Nothing is moved, marked or deleted then; the next
  session reads the node again (pte_seal's legacy lists no longer call
  `-settled` for such a read; docs/protocol/sync-0.md §7.5).
- `verify <Undecided>` names a device of ours that signed in moments
  before this one asked it which device it is: its `<info/>` answered
  `service-unavailable` while its OMEMO was not up (Openfire and
  MongooseIM deliver its caps that early) and was never asked again, so
  the reminder stayed silent while it was online. An `<info/>` not
  answered with a device is asked again 5 s later, four times in all
  (docs/protocol/verify-0.md §3.8).

Tests
- test_omemo_trust_start's own devices wait, after verifying each other,
  until their synced items are sealed again for the other before they go:
  a bucket or head of the verified tier sealed before can't be opened
  there and holds that device's changes back for two minutes (sync-0.md
  §4), which failed the verified-tier cases on a loaded Prosody rig.
- The rig launchers keep every port they derive inside 1..65535: the
  XEP-0065 streamhost (ejabberd, Prosody) is the client port less 100
  when the client port plus 555 would pass 65535 (a client port above
  64980), and each launcher (Openfire and MongooseIM too) stops before it
  starts anything, naming the port, when a given or derived one is out of
  range.
- The Matrix gateway suites (test_matrix_gateway, test_matrix_key_backup)
  run on the ejabberd rig alone, marked off Prosody, MongooseIM and
  Openfire: the gateway is anotherim-server's mod_matrix_gw, an ejabberd
  module. The Megolm suites with no gateway still run on every server
  (docs/rigs.md).

## 1.3.10 — 2026-12-11

A patch of the 1.3 line, no C ABI change: XEP-0382 spoiler messages, a
peer's devices named by their resource, a room mention as the plain nick,
an OMEMO room message from a MUC/Sub copy read again from the room's
archive (issue #78), and chatlist get no longer failing over an old
Telegram secret chat's messages.

Added
- XEP-0382 spoiler messages, whole messages only (anotherim-js issue
  #217): `message send`, `send_file` and `edit` take `spoiler` and an
  optional `spoiler_hint`; the <spoiler/> goes inside an OMEMO 2 envelope,
  beside a 0.3 ciphertext and in the clear otherwise. Received ones (live,
  carbons, the archive, corrections adding or taking it away) set
  `Message.spoiler` and `spoiler_hint`; `<Notify>` shows the hint, else
  `Spoiler`, with `spoiler` true, never the words; a reply to one quotes
  nothing, its row's `reply_kind` `spoiler`. Kept in backups; the
  store gains two columns in place; `urn:xmpp:spoiler:0` is advertised.

Changed
- message send in a room writes a person's mention as the plain nick, as
  XEP-0513's example does: a span that starts with "@" loses it from the
  body (the reference and the <mention/> over the nick alone), and one that
  opens the message goes as "nick: ". Clients without explicit mentions
  alert on their nick in the text, which "@nick" did not match. Group
  mentions ("@all") go as given.
- omemo trust_list gives a peer's devices `resource` and `resource_seen`
  too, as it gave our own: the resource of the device's latest 1:1
  message (live, carbon-copied or archived, never a room's) that opened
  under its session, kept in the store. A host names a device without an
  OMEMO 2 label by that resource's client (presence resources). Display
  only, never a trust input.

Fixed
- chatlist get no longer fails whole over one chat. The messages of a
  Telegram secret chat of version 0 stay in the store under
  `<peer>@D/e2e-<C>` though the chat is not carried over, and `get` made a
  secret chat's row for that address and asked for the state of a chat
  nobody holds: `key ... not known in dictionary`, at every call (a
  phone's list stayed empty after each reload of its page but for what
  events brought, from 2026-12-02 to 12-11). An address mtproto claims
  with no chat held here has no row, in `get` as for a single entry, and
  a chat whose row cannot be made is left out with a warning.
- An OMEMO room message written while the account was away is read from
  the room's archive when its MUC/Sub copy in the account's own archive
  (ejabberd) came first and named no sender: it was counted in the day's
  unreadable run and its readable copy dropped, "can't be read on this
  device" for good (issue #78). It leaves the run when read; a live
  placeholder of such a message opens in place; one that the room's copy
  cannot read either counts, or stays, as not encrypted for this device
  or undecryptable, and is not read again.

Tests
- test_catchup_rooms covers an account whose first stream comes late
  (issue #72): rooms and the 1:1 come back whole once the server is in
  reach; it passed before too, so it stands as coverage.
- The ejabberd rig can stamp occupant ids (XMPP_MUC_OCCUPANT_ID=1), and
  test_catchup_e2e holds issue #78 there.
- test_muc_mention expects mentions as they now go out; test_catchup_rooms'
  MUC/Sub cases run only where the server has MUC/Sub; test_stickers'
  OMEMO room waits for both sides' keys before anyone speaks.

Docs
- features.md marks nine features DONE after hand runs in interop (PR 77).

## 1.3.9 — 2026-12-09

A patch of the 1.3 line, no C ABI change: catch-up fixes (a room's history
after an absence, offline messages behind a PEP notification, queued
messages stamped to the second), a room's private chat following its
occupant's nick, OMEMO 2 on Openfire before OF-3416, and debugtap write
answering as a request.

Added
- debugtap write answers as a request: 1 once the stanza is handed to the
  stream and its refusal as the error, so the XML console can say a raw
  stanza went (before, a notify that answered only a refusal). A host
  sending it as a notify still can.
- chatlist <Moved> `from` `to`: a chat is another chat JID from now on,
  told before its rows' <Remove> and <Item>.

Fixed
- A room's history is no longer torn after an absence: the room's walk
  starts below what our archive filed for the room while no device of
  the account was in it (ejabberd MUC/Sub copies), and a stream that drops
  and resumes asks again the room peeks and walks the drop cut (the
  report of 2026-12-09: a room on a PC back after eight hours, the phone's
  own messages and what was said around them missing). A store torn
  before this is not mended by it.
- Messages a server stored offline keep the time it stored them at when a
  contact's PEP notification comes before them: an untyped one (Openfire
  sends them so) no longer ends the offline window, which had the flush
  filed at its arrival, the newest of a chat's messages under older ones
  the archive dated before them and the chat list's last message stale
  (the report of 2026-12-09: an Openfire contact's OMEMO message pushed,
  not there on open).
- A message a server queued for a dropped stream, stamped to the second
  (Prosody's resumed streams and offline store), is filed after what was
  read in that second before the drop, not above it: the chat list's last
  message is the queued one.
- A room's private chat follows its occupant to a new nick: a 303 moves
  room/old to room/new (history, pin, unread mark, mute), and a private
  message under another nick with the occupant-id (or, where the room
  shows it, the real JID) of another private chat's other side joins that
  chat; a nick alone joins nothing, and our own nick change moves no chat.
  A correction under the new nick with the original's occupant-id patches
  it (the report of 2026-12-09: a private message after a nick change
  opened a new chat).
- OMEMO 2 reaches an account on Openfire before OF-3416 (every release
  through 5.1.x and 5.2.0 Alpha builds before 2026-10-20): such a server
  never answers a publish asking pubsub#max_items "max", so the account's
  OMEMO 2 bundle was never stored while its device list was, and a contact
  in OMEMO 2 only got "no usable recipients". A publish now asks "max"
  only of a server naming pubsub#config-node-max, else 1000, and one with
  "max" left unanswered before the server's features were known is sent
  once more with the number (the report of 2026-12-09: a bot on Openfire
  5.2.0 Alpha reachable over OMEMO 0.3 only).

## 1.3.8 — 2026-12-08

A patch of the 1.3 line. Embedders rebuild: `tacky_stream_config_t` gains
`public_only` at its end (an ABI append). Accounts remember how they
signed in (the sign-in pin) and refuse a weaker offer before anything is
sent, conn <AuthError> `code` DOWNGRADE_REFUSED; `account reset_sasl_pin`
forgets that history for an account whose server really changed. An
account whose `sasl2` was never set takes SASL2 when offered, so accounts
on servers without SASL2 sign in again after the update. A certificate
pinned by hand signs in with SCRAM or a bound FAST token only
(CERT_PINNED_ONLY).

Security
- A name-constrained trust anchor no longer vouches for an XMPP domain
  through an SRV-ID or XmppAddr.
- Android trusts the Conscrypt APEX roots alone (Android 14+) and never a
  root the user turned off.
- A redirect's or `<enabled location/>`'s target is dialled on the public
  internet only, unless the account's own endpoint is private
  (`tacky_stream_config_t.public_only`, ext/core key `public_only`).
- The XML console hides what the log blanks: upload PUT URLs, invitation
  and MUX tokens, XEP-0448 keys, ICE passwords.
- No machine hostname as the SASL2 device on a proxied, Tor or I2P account.
- Sign-in pin per account (`sasl_pin` in its row): after each sign-in the
  strongest it reached is kept (SASL2 used, PLAIN < SCRAM < SCRAM-PLUS,
  the channel binding named, XEP-0474's h=); an offer below it is refused
  before anything is sent, for a password, an OAuth or a FAST token alike:
  conn <AuthError> `code` DOWNGRADE_REFUSED. A server never lowers a pin.
- `sasl2` unset is now SASL2 when offered, held to the pin; the first
  sign-in records on trust, so accounts on servers without SASL2 sign in
  again after the update. `sasl2` 1 set explicitly still requires SASL2.
- `set -sasl2 0` on an account that used SASL2 needs `confirm_downgrade`
  1 and forgets the pin; `account reset_sasl_pin`; a changed endpoint
  forgets the pin. `account get` answers `sasl2_used` and `sasl_floor`.
- A TCP account put on a WebSocket by the host-meta fallback (XMPP ports
  blocked) is held to an explicit `sasl2` 1 there, and to its pin as far
  as a WebSocket can: SCRAM at least where the pin has SCRAM or better, no
  SASL2 or channel binding asked; nothing is recorded from it.
- SCRAM below 4096 iterations is refused whatever the certificate, and an
  XEP-0480 upgrade below 4096 or below the SCRAM count just used.
- The password-change stream signs in with the account's `sasl2` and pin.
- SASL2_REQUIRED no longer suggests turning the protocol off.
- OMEMO: a contact sending fresh key exchanges without end no longer
  floods our stream. Each spent pre-key republished both bundles at once
  (~17 KB per exchange), past ejabberd's default shaper, so our own
  messages waited ~30 s. Bundles now go up at most once in 5 minutes
  (30 s past 50 spent), a spent pre-key held until the bundle without it
  is up; one JID's live key exchanges spend at most 10 pre-keys in 10
  minutes (a stranger's 3), the rest undone and healed; at most 8 heals
  per JID a minute; a list re-read for unlisted devices once in 30 s.
- A pinned certificate no longer counts as verified for signing in: under
  a pin only SCRAM (-PLUS where it binds) or a channel-bound FAST token,
  never an OAuth token, HT-SHA-256-NONE or OAuth discovery; PLAIN only
  for an account with `sasl2` 0 (a LAN server with LDAP auth and a pinned
  self-signed certificate). Else conn <AuthError> `code` CERT_PINNED_ONLY.
- Pins are kept per use: one answering an HTTPS transfer's refusal no
  longer lets the account's XMPP connection through, and the other way
  round (`pin_use` in `account certificates`, `trust_certificate -source`).
  Pins stored before hold for both.
- XEP-0509 pipelining is held to the sign-in pin: a kept offer below it is
  not signed in from, and live features below it end with
  DOWNGRADE_REFUSED.
- A sign-in with an HT-SHA-256-NONE token asks for its replacement, bound
  where the stream can bind (its proof is the same at every sign-in).
- `oauth_begin` for an account not made yet takes `proxy`, `tor` and
  `i2p`: the discovery dial, the sign-in's HTTPS requests and the account
  `oauth_finish` makes go that route (they went directly).
- OMEMO: at the cap of 100 held spent pre-keys a key exchange no longer
  pushes out one our published bundle still offers (another sender's
  first message unreadable): room is made from those no bundle offers,
  else the exchange is undone and healed; at 75 such held the bundles go
  up again at once.

Fixed
- A room join under a nick the server cannot read (ejabberd and an emoji
  after Unicode 3.2, such as "🪚") fails with `nick_not_accepted` and muc
  <Error> / room_error `nick-not-accepted`, no longer with ejabberd's raw
  "Bad value of attribute 'to' ..."; the nick is not altered.
- A locked host no longer tells of a "new message" when a contact only
  reads, receives or reacts to ours in an OMEMO 2 chat: the call tier's
  notice (`callinbox::notice`) counts an OMEMO 2 payload as a message only
  with a body beside it, as mod_apush does (issue 76).
- A device back after another device of the account read a chat no
  longer alerts for it as unread: notify holds a catch-up's alerts (and
  live ones due meanwhile) until the stream's fetch of the XEP-0490 node
  has answered, at most 10 s; ejabberd answered the archive walk first,
  so ten notices with the whole count went out before the read point came.
- A send after a `mark_own_read` with no `mark_displayed` publishes the
  XEP-0490 read point and the displayed marker for the messages it passed,
  as a reply from a notification does; the account's other devices
  stayed unread before.
- A server that ends each stream right after the bind is backed off
  however it ends them.
- A pre-authentication `<limits/>` no longer holds for stanzas sent while
  offline.
- webrtc: a call's sound that stopped by itself (Windows after a resume
  from sleep, a headset or a monitor's speakers gone) comes back: the
  device module is watched and its playout or recording restarted,
  `deviceLost` said once when a first restart did not help.
- datachannel: the same for its audio. A capture or playback side whose
  device stopped by itself is reopened and started again (a pinned
  device gone gives way to the default, said as `deviceFallback`), the
  restarts 1 s doubling to 10 s apart; `deviceLost` is said once, when a
  first restart did not bring the sound back, no longer at every glitch.

## 1.3.7 — 2026-12-07

A patch of the 1.3 line: the sign-in protocol is an account's own choice.
After the update every account signs in over SASL2 only; a server without
it (Openfire, Prosody without mod_sasl2, ejabberd with LDAP auth) answers
SASL2_REQUIRED until the account's `sasl2` is set to 0.

Host-visible
- Accounts take `sasl2` (bool, default 1): 1 signs in over SASL2 only, a
  server without it refused before any credential is sent (conn
  <AuthError> `code` SASL2_REQUIRED); 0 over RFC 6120 SASL only (for
  ejabberd with LDAP: PLAIN alone, channel-binding types named), no FAST,
  Bind 2 or inline resume, SASL2_ONLY when a server offers SASL2 alone.
  Over a WebSocket 1 still falls back (ejabberd offers no SASL2 there).
  Existing accounts start at 1. `link_device` is refused under 0.
  Session option `-sasl2 auto|require|off`.

Security
- serde_json 1.0.157 (RUSTSEC-2026-0649, RUSTSEC-2026-0650).

## 1.3.6 — 2026-12-07

A patch of the 1.3 line: the fixes of the 2026-12-07 audit and the
import of a Conversations backup. 1.3.5 was not released.

Added
- A Conversations backup (.ceb, from Conversations, Monocles, Cheogram,
  blabber.im; file versions 1 and 2) is imported into an account with its
  history and its OMEMO 0.3 device (same id, identity, sessions):
  `account inspect_conversations_backup`, `import_conversations_backup`
  (a job: `<ConversationsImportProgress>`, then `<ConversationsImported>`).
  A peer device refused here stays refused; another OMEMO identity is
  replaced only with `replace_omemo`.
- `library version` answers `features` (`conversations_backup`).

Host-visible
- Calls: the SAS is committed (each side's DTLS certificate made before
  its pc, eight emoji, `sas_committed`); a peer that sealed calls before
  and now sends in the clear gets a `<Warning>`. tacky-media ABI 1.9
  (`tacky_media_generate_certificate`, capability `certificate`).
- `ice_relay_only` covers MatrixRTC and MUX voice calls.
- Storage: a plaintext accounts.db beside its keyrings moves them aside
  instead of deleting them (`storage <FoundPlaintext>`).

Wire
- MUX: a feed channel's bookmark is
  `https://ns.another.im/mux/pubsub-node-bookmark/0` (needs the MUX
  service 0.2.2).

Fixed
- Security audit 2026-12-07: OMEMO guest marks only in MUX rooms,
  identity keys pinned per JID in 0.3, per-sender replay lists and wiped
  spent pre-keys; a certificate exception survives no redirect;
  registration tokens only where a password may go; private PEP waits
  for publish-options; upload URLs, OTR keys and non-raster avatars no
  longer leak; ICE host names never looked up; bounded WebSocket,
  stream-reader and LiveKit decodes; a WebSocket heap corruption with
  more than 16 strings fixed.
- Room service (mucservice): visitors, members-only, last owner, ghosts
  and disco follow XEP-0045; the component lease breaks a dead lock
  safely; a MUX space node cannot claim another room.
- Messages: corrections and retractions keep to their author in rooms
  without occupant ids; forwards no longer take our roster's names;
  chat states and time/version only to parties who see our presence;
  non-ASCII `<delay/>` digits are no stamp.
- Calls: mute and hold hold on a peer's added line; group legs keep
  camera-off and mute; archived JMI retracts only from the caller.
- Sign-in with a nodeprep server that folds ß, final sigma or İ.
- OMEMO: a peer's device list read empty is read again after 30 s by a
  send that reaches no one.

## 1.3.4 — 2026-12-07

A patch of the 1.3 line: alerts after reading elsewhere and after a
catch-up, OMEMO 0.3 reactions, retractions and albums, file transfer
fallback, and a joined room's chat-list row.

Host-visible
- A catch-up's `<Notify>` names the message's `id` and `server_id`, as
  a live one does, so a push already shown rings once.
- `message:<Elsewhere>` carries `-at`, the stanza's trusted stamp.
- A room we are in is a chat-list row (source `free`) though no
  bookmark, message or subscription names it, until we leave or the
  room removes us; a MUX guest's lobby no longer shows "Loading..."
  for good (anotherim-js#202). A group call's hidden room is never a row.
- An album to a chat with an OMEMO 0.3 device is one album row on our
  side; the wire is unchanged (interop#88 bug 9).

Fixed
- The "read elsewhere" grace (`notify_grace_ms`) no longer swallows
  alerts: a held-back message is told of by the chat's next alert or
  catch-up while unread; the grace runs from the stanza's own stamp and
  ends when this device is used.
- OMEMO 0.3: a reaction or a retraction in the clear beside a 0.3
  ciphertext is applied; our retraction in a 0.3 chat or room goes
  sealed as a correction does (issue 75).
- A direct file whose data channel fails goes on to SOCKS5, then IBB,
  never a second data channel (Conversations and Monocles crashed on
  it); a refused replace moves on too (interop#88 bug 14).
- Our own nick change in a room that hides real JIDs leaves no ghost in
  `muc people` (interop#88 bug 3).
- A sealed (OMEMO 2) delivery receipt carries the `<store/>` hint
  (interop#88 bug 4).
- A kept server clock offset within the 5 s deadband gives way to a
  fresh XEP-0202 measurement (interop#88 bug 5).

## 1.3.3 — 2026-12-06

A patch of the 1.3 line: a correction in a room's private chat patches
its message, search and history answer from the store at once with no
network, and mutes reach the push server after a resumed stream.

Host-visible
- No network (conn state `offline`, the host's `conn set_online 0`):
  `message search -source both` answers from the store at once and
  `-source remote` fails at once, "the account is not connected";
  `message history` answers a page the archive would have to fill with
  the stored rows at once, or fails with the same words when there are
  none, never an empty page. Both used to wait for a session, up to
  the two minutes of iq's -offline-timeout, behind a spinner.
- A muted 1:1 chat's row says `notify` `none`, never `mentions`: the
  chat keeps its mentions flag through `chats mute`, and a host that
  read `mentions` let the chat's pushes through as a mentions-only
  room's.
- push: the apush mute lists are checked again on a resumed stream. A
  mute, an unmute or a timed mute's end while the stream was down went
  to the server only at the next change or fresh session.

Fixed
- A correction in a room's private chat patches the message it names
  (XEP-0308 goes by the full occupant JID there): the partner's
  correction was refused where the room stamps no occupant id on a
  private message, and shown as a second message. A carbon of our own
  other device's correction patches our rows alone. In a room that
  vouches for occupant ids, a row stored before its disco#info answered
  is patched by the live nick of the occupant present since before it.

## 1.3.2 — 2026-12-04

A patch of the 1.3 line: a renamed MUC/Sub subscriber is one person in
`muc people`, a row gone already is no error (a delete, a view), and a
mucservice backend can give its occupants' avatar hashes.

Host-visible
- message `delete`: an id no message of the chat has is a row gone
  already, skipped with the others deleted, no error (0 and no
  <Deleted> when none is known); `delete_files` of such an id answers
  0; `chats view` naming one reads nothing, quietly. A view's or a
  delete's row gone since the host drew it failed with "no message <id>
  in <chat>", a background error a host showed over an unrelated chat.
- The tidy of a 1:1 chat with a room's JID (TidyRoomChats) tells a view
  open on it `message <Cleared>`, so its rows, gone from the store, are
  no longer read or deleted by id.
- tacky::xmpp::mucservice: a member dict's `avatar_hash` puts the
  occupant's XEP-0153 photo hash (`vcard-temp:x:update`) into its
  presence, an empty `<photo/>` for `""`; `occupant_changed` with a new
  one sends the presence again. Without the key nothing changes. A
  gateway's occupants had no avatar in clients that ask an occupant's
  vCard only once its presence names a hash (tackygram#15).

Fixed
- A MUC/Sub subscriber who changed their nick is one person (issue 74):
  ejabberd keeps a subscription's old nick, so `muc people` listed the
  old nick as someone absent beside the occupant, one too many. Our own
  subscription now follows our nick (mucsub subscribes again under the
  new one with the nodes it holds), and another's subscription known by
  nick alone is linked to the occupant id the room vouches for, so
  `people` lists them once. Without real JIDs or trusted occupant ids,
  people stay apart.

## 1.3.1 — 2026-12-03

A patch of the 1.3 line. Calls no longer wait for keys for ever when
someone's app was in the background, and a participant who leaves and
joins again gets keys: a MUX voice, MatrixRTC or Muji call holds the
session active for the server (XEP-0352) until it ends, and an unwatch
of a voice channel during its call keeps the channel's occupancy. Also
Megolm emoji verification ends cleanly on every side, and a correction
of a reply keeps its reply.

Host-visible
- Megolm emoji verification (SAS): `MatrixSas.reason` (and `<Sas>`) may
  read m.accepted: another device of ours answered or ended the request,
  which is over on this one, nothing sent. An event of the flow that
  cannot be sent (a 1:1 that cannot carry it, a user met at no JID) ends
  the verification here, cancelled m.user with "not sent: <why>", rather
  than both sides waiting. A to-device request over ten minutes old or
  five minutes ahead (one read again from the archive at a catch-up) is
  not taken. `sas_cancel` on a request asked of us declines it, and the
  requester is told (m.user) in a 1:1 and in a MUX room; an unanswered
  request times out at the requester after ten minutes.

Fixed
- Group calls (Muji, XEP-0272): a participant who joins while another's
  app is out of focus gets into the call. A Muji call now holds the
  session active for the server (XEP-0352, client `HoldActive`) from its
  join to its leave, by error too, as a LiveKit call does. Before this,
  ejabberd's mod_client_state held back the newcomer's <muji/> presence at
  the inactive participant, whose side then refused the newcomer's
  session-initiate (an IQ, which flushes nothing) as from someone not in
  the call, and the newcomer retried for ever. Tests: test_groupcall
  a-muji-call-holds-the-session-active, test_groupcall_omemo
  in-room-inactive and hosted-third-inactive (each fails before on the
  ejabberd rig).
- MUX voice: a host's `muxvoice unwatch` of a voice channel it is in the
  call of (or asking to join) no longer drops the channel's occupancy
  subscription. The app unwatches the channel about 100 ms after its join,
  as its list's row turns into the call's, and the call then heard nobody
  join or leave: a newcomer's key waited on the occupancy refetch, a
  leaver stayed listed, and a participant who left and joined again got
  no key from the others. The unwatch now waits for the call's end.
  Tests: test_muxvoice an-unwatch-in-the-call-keeps-the-occupancy-until-it-ends,
  test_mux_voice mux-voice-unwatch-in-call (each fails before).
- MUX voice: the second to join a voice channel no longer waits for keys
  forever when the first has been in it with the app out of focus. A
  session in a LiveKit call (MUX voice, MatrixRTC) now tells the server
  it is active (XEP-0352) whatever the host says, until the call ends
  (client `HoldActive`). The host's own word is sent again then. Before
  this, ejabberd's mod_client_state held the channel's occupancy events
  like PEP and kept only the newest per node, so the first participant
  never saw the newcomer and never sealed its frame key to it. A key from
  someone the occupancy does not name yet now also has the occupancy
  read again, every 2 s while that key is held (pairwise and Megolm).
  Tests: test_mux_voice mux-voice-inactive (fails before), unit cases in
  test_muxvoice and test_lifecycle.
- A correction of a reply keeps its reply: the correction carries the
  XEP-0461 `<reply/>` the reply had, with an empty reply fallback, so a
  reader that takes a correction for the whole message (XEP-0308) keeps
  the link. A correction marking an empty quote is read as quoting
  nothing, so a `>` line its author put first stays theirs
  (anotherim-js #131).
- Megolm emoji verification in a chat every device of the account reads
  (a Megolm 1:1): a device of ours that had not answered a request no
  longer takes the requester's start as its own and shows emoji of its
  own beside the device that answered, nor cancels into the chat on an
  accept, key or MAC it was never part of. One SAS timeout failing in
  Tick no longer stops the others.

## 1.3.0 — 2026-12-02

The 1.3 line: MUX rooms, channels and voice (with guests over anonymous
accounts), Matrix through a gateway with Megolm and MatrixRTC calls,
Telegram secret chats (MTProto) and OTR beside OMEMO, each end-to-end
protocol a build option, the account's sync store (drafts, pins,
workspaces, chat styles) and shared items, MLS as an experimental build
option. The release candidates' sections below hold each change. Since
1.3.0-rc11: text that reads as a number kept as written, the personal
file storage removed, pictures as shared items, the chat with oneself
holding our own notes alone.

Upgrading from 1.2 (the app's 0.8): an account's unsent drafts and
pinned messages, which 1.2 keeps in the account's settings, go into the
sync store once at the first start (`draft/<chat>`, `pins/<chat>`,
docs/protocol/sync-0.md 7.3) before the cleanup deletes the settings;
rc9 and rc10 deleted them unread. A secret chat's (OTR, MTProto) never
goes into the store: its draft and pins stay in the account settings
where 1.2 kept them (`draft:<chat>`, `draft_cleared:<chat>`,
`chatsync_pins` with those chats alone), on the device and out of any
backup, for the host to read with `setting get` and take over. The
cleanup still deletes the 1.3 betas' own nodes
(`https://ns.another.im/drafts/0`, `pins/0`, `tags/0`, `chatstyle/0`,
`style-publish/0`, `profile-style/0`, `cover/0`, `autofetch/0`), which a
device of the account still on a 0.9 pre-release up to rc7 reads and
writes: such a device loses what it kept there, its profile style and
cover included. Pictures are not carried: a chat style's or a
workspace's picture saved before 1.3.0 (an `aesgcm://` URL on a personal
storage) is not read, and the user sets it again (sync-0 7.1).

Host-visible
- Text that reads as a number is kept as written. `expr`'s `?:`, which
  answers such a result as the number, chose some 300 values that can be
  text: a `notify <Notify>` body `0x10` read 16 and an EVM address its
  decimal value, `NaN` threw (no alert; a stored row of it could not be
  read, a backup holding it did not restore), and nicks, names, statuses,
  ids, JIDs, captions and error texts lost leading zeros, signs and hex.
- A PIN or passphrase that reads as a number (`012345`, `0123`) is used as
  typed by `split`, `unlock`, `export` and the main tier; before, its
  number form was (`split -pin 012345` failed, a main slot `set_pin`
  wrote never opened). A main slot an earlier version sealed under the
  number form opens to the text the call keyring takes, and is resealed
  under it; from `call` an alias the call keyring refuses (`0123456` for
  `123456`) is refused. `import` tries a refused passphrase once more
  under its number form, for a backup an earlier version sealed so: it
  therefore also takes other spellings of a numeric passphrase (`0x7b`,
  `+123` for `123`); the restored keyring is keyed to the text typed.
- A chat style's or a workspace's picture is a shared item of the
  account alone (docs/protocol/sync-0.md 7.1): `picture.<16 hex>`,
  audience `whitelist` with no members, one blob the host seals with
  AES-256-GCM, named by a `shared:` URL in the sealed store entry. Pictures
  of before (`aesgcm://` URLs on a personal storage) are not read.

Fixed
- A 1:1 page of our own archive (`message history`, `goto`, search,
  fetch) files only the messages between us and the chat it was asked
  for, as a room's and a contact's archive already did: the chat with
  oneself holds our own notes alone, and a peer chat's page keeps out a
  note to ourselves and a third party's message (issue #71).

Removed
- The personal file storage (https://ns.another.im/storage/0) is gone:
  no server offered it, and since 1.3.0-rc8 the refusal of `-personal 1`
  without it (NO_PERSONAL_STORAGE) broke Saved messages and the pictures
  hosts keep. Every file goes to the account's XEP-0363 service, the
  first item that advertises it. `file keep` is gone, `file services`
  answers no `storage` or `storage_max`, and `file upload` and `file
  slot` take no `-personal`: still passed, it is ignored with a log line,
  for this release only. A file over the service's max-file-size still
  fails `file exceeds server limit (SIZE > MAX)` before any slot is
  asked. docs/protocol/storage-0.md is removed.

Tests
- test_file's storage cases replaced: discovery stops at the first upload
  service, `-personal 1` uploads there, an over-size file fails before
  any slot, `file keep` is no method, a frame carrying `personal` is
  still admitted; the integration suite test_file uploads with
  `-personal 1` to the rig's XEP-0363 service and reads it back.
- test_calls_invite's held invite is stamped ten minutes ago, not on a
  fixed date that fell behind the 30-day offline floor.
- test_mux_omemo's anonymous-refusal case waits for the room's error as
  long as the suite's other waits (30 s, was 5 s).

## 1.3.0-rc11 — 2026-11-30

The 1.3 line's eleventh release candidate and the last before 1.3.0:
the final review's fixes (a 1.2 user's drafts and pins kept, the sync
store in backups again, Megolm trust as OMEMO's, OMEMO pre-keys and
mtproto/1 addresses held tighter, downloads that resume), a MatrixRTC
call across every SFU of the call, and the rigs' long-standing reds
fixed in the tests.

Upgrading from 1.2 (the app's 0.8): an account's unsent drafts and pinned
messages, which 1.2 keeps in the account's settings, go into the sync
store once at the first start (`draft/<chat>`, `pins/<chat>`,
docs/protocol/sync-0.md 7.3) before the cleanup deletes the settings;
rc9 and rc10 deleted them unread. A secret chat's (OTR, MTProto) never
goes into the store: its draft and pins stay in the account settings
where 1.2 kept them (`draft:<chat>`, `draft_cleared:<chat>`,
`chatsync_pins` with those chats alone), on the device and out of any
backup, for the host to read with `setting get` and take over. The
cleanup still deletes the 1.3 betas' own nodes
(`https://ns.another.im/drafts/0`, `pins/0`, `tags/0`, `chatstyle/0`,
`style-publish/0`, `profile-style/0`, `cover/0`, `autofetch/0`), which a
device of the account still on a 0.9 pre-release up to rc7 reads and
writes: such a device loses what it kept there, its profile style and
cover included.

Host-visible
- A backup carries the sync store again (drafts, pins, workspaces, chat
  styles since 1.3; in 1.2 they were account settings, which it carries):
  its buckets go into the document without what the device read of the
  node, a secret chat's entry left out, and a restore writes them as not
  yet published, so the new device sends them up and they merge with the
  account's by the newer stamp.
- `sync`: a stream that goes down while the connect's read of the store is
  on its way and is resumed reads the store again; before, the resume
  went `ready` with nothing read, and a later write here could publish
  the stale bucket over a newer one. An entry dropped by a bucket's `gc`
  is told as `sync <Changed> -deleted 1 -remote 1`. The tombstone horizon
  is bounded at now: an entry stamped ahead by a device whose clock is
  wrong no longer drops today's tombstones, and a `gc` set months ahead
  no longer drops entries other devices wrote since. A bucket publish
  refused for a reason that may pass is tried again (5 s, doubling up to
  10 minutes) rather than at the next write.
- `http download -resume` and `file download`: a 206 naming another
  validator than the If-Range sent (a server that honours Range but not
  If-Range, the file changed) and a 206 of unknown length read to the
  close are not appended: the download starts again from 0. A 416 naming
  the kept length is the file whole only within the call's size cap
  (bytes another download of the url kept may be past it): beyond it the
  download fails `too large` (an automatic fetch ends idle).
- `shared retract` of an item the server no longer holds is done whatever
  text the server's error carries (ejabberd's "Node not found" was taken
  for a failure).
- The one-time remote cleanup's failed deletes are tried again at the
  next session (the next `<Ready>` after the stream went down), as its
  docs said, not at the next start only.
- `matrix <DecryptFailed>` carries `code`, why in one word for a host to
  act on (`text` stays English for the user): `no_session`, `withheld`,
  `unknown_index` (the key this device holds starts after the message),
  `bad_message`, `session_damaged`, `other_room`, `other_chat`,
  `no_event_id`, `other_id`, `no_sender`, `other_sender`, `other_author`,
  `encryption_refused`, `retract_unknown`; with `withheld`, the sender's
  m.room_key.withheld code (`m.blacklisted`, `m.unverified`, ...) as
  `withheld`. A message before the first index of the key we hold now
  says so ("This device holds the key to later messages only") instead
  of "could not be decrypted".
- `mux create_channel` and `update_channel` take `rotation_period_ms`
  and `rotation_period_msgs`, a Megolm channel's room key rotation periods
  (the service's `megolm-rotation-period-ms` and `-msgs`); the MUX service
  takes them at creation only and refuses a change in its own words.
- `http download` takes `keep_partial` and `resume` (both with `path`): a
  download that stalls, times out, loses its connection or is cancelled
  leaves what arrived when the server named a validator, and a resume of
  the same url continues it with `Range: bytes=N-` and `If-Range` (a 206
  appended; a 200, a changed file, is the whole file from the start; a
  416 of the length already here is the file whole). The answer's
  `resumed` says from where; `http <Progress>` counts from there with the
  whole size. `file download` keeps its own .part the same way and
  continues it at the next download of the url; an encrypted share's
  ciphertext is resumed as bytes and decrypted and checked only whole.
- A MatrixRTC call has the MUX voice channel's controls (the owner's
  ruling of 2026-11-30): `groupcall set_deafen` (deafened is muted too,
  the undeafen puts the microphone back as it was) and `groupcall
  set_listen` ("mute for me", by the member's `occupant_id`, which a
  MatrixRTC call's <State> rows now carry: their member key
  user|device), both also on a voice channel (muxvoice's own verbs
  under groupcall); <State>'s new `deafened` and its `listen_off` say
  them. A shared screen in a MatrixRTC call is watched by choice as in a
  voice channel (`groupcall watch_stream`, <StreamWatch>, the rows'
  `watching`): it is no longer received until watched.
- A MatrixRTC call under `multi_sfu` covers every SFU of the call: a
  member speaking at another member's SFU is in <AudioLevels>, a screen
  shared there is <ScreenShare> and watched there, their mutes are their
  row's, and the deafen and mute-for-me reach that SFU too. Before, all
  four were the call's own connection's only. A member seen at our SFU as
  a subscriber alone (no tracks) no longer hides what they publish
  elsewhere.
- A shared screen the call's server sends on the transceiver of a camera
  unpublished before (LiveKit reuses it) is the member's screen; before,
  on the webrtc backend, its picture stayed their camera's stream and the
  watch never said it (a MatrixRTC call and a voice channel alike).
- Megolm trust works like OMEMO's (the owner's ruling of 2026-11-30,
  FR13 C1 and C3). A Megolm message received in a 1:1 chat or a
  XEP-0045 room whose OMEMO is on no longer switches the chat to Megolm:
  it is read and shown, the chat stays OMEMO, and the host is told once
  (`matrix <MegolmOffer>` jid, sender; `matrix state`'s `megolm_offer`)
  to offer the switch, which `matrix set_encrypted` makes. Before, the
  contact's server, or anyone holding the contact's password, could take
  a verified OMEMO chat (or a room, for every member) out of OMEMO. A chat
  without OMEMO still turns Megolm at the first message, and a MUX
  channel's mode is still its item's. Once the user verified a member
  (the master key, or any device: a SAS, cross-signing, a bound verified
  OMEMO device, by hand), a send gives the room key to none of that
  member's devices not verified: they get m.room_key.withheld
  m.unverified, the host hears `matrix <KeyWithheld>` (jid, mxid,
  devices), and `attention` counts them; a device verified later gets
  the key at the next send. Our own account is such a member once
  another device of ours is verified. A device new on our own account
  is `matrix <NewDevice>` too.
- `groupcall join` takes `in_call`: with `allow_clear`, the user's yes
  given mid-call (a <Warning> code `unsealed` answered) for the call we
  are in. Once we are out of that call (the yes raced its end) the join
  is refused ({TACKY GROUPCALL NOT_IN_CALL}) and nothing is joined.
  Without it a late yes joined the room afresh with unencrypted legs
  allowed (FR13 A6). A join without `in_call` is unchanged.
- A message sent again with `message resend -plaintext 1` into a MUX
  channel (not its lobby) is refused: the row stays failed with
  "a channel takes no message without encryption". The service refused
  such a message anyway, having read it (FR13 A1).

Fixed
- Cross-signing: a read of our own megolm/0 node that failed (a timeout,
  an error other than item-not-found) is no longer taken for a node
  without the account's keys. A device without the seeds made new ones
  then, replaced the account's cross-signing item and its sealed seeds,
  and every contact saw the master key change. The read is made again 30
  s later and nothing is made meanwhile (FR13 C2). A synced list
  (pte_seal) whose read failed is not taken as read either: nothing goes
  up over the node, its owner is not told it was read (the Matrix seeds'
  wait no longer ends `unavailable` on a failed read), and the node is
  read again on the refetch delays.
- An mtproto/1 secret chat's address whose rows are in the store is
  claimed even when the chat is no longer the module's and the
  transport's subscription is gone, or its domain's disco#info lacks the
  feature: nothing typed into it goes to the gateway in clear
  (FR13 C4).
- OMEMO: each one-time pre-key a live key exchange spends is held for
  SPENT_GRACE_MS from its own exchange and then wiped. Before, every key
  exchange read, a forged one included, restarted one timer for all of
  them, so the hold had no bound (FR13 C5). `tacky::omemo::ratchet store
  spent_prekeys` and `wipe_spent_prekey` (`tacky_omemo_store_spent_prekeys`,
  `tacky_omemo_store_wipe_spent_prekey`) are new for it.
- megolm/0: a room event's author is taken from the room's occupant list
  (the occupant id, then the nick) before the stanza's own
  `<x muc#user><item jid/>`, which a member writes (FR13 C6).
- megolm/0's live claim gives at most CLAIM_ALL_PER_MIN (60) fresh keys
  a minute in all, and its table of askers drops those idle for a minute
  instead of starting afresh past 256 askers, which gave each new asker a
  new allowance and a store commit (FR13 C7).
- `message history` and `message goto` refuse an empty `chat`
  ({TACKY MESSAGE ARGS}). Asked so, the archive was queried with no
  `with` and the account's whole newest page was filed under the empty
  chat JID: the readable messages, a run of the unreadable ones and a
  hole that every later catch-up placed again. This is where the rows
  PR #70 skips in `chatlist get` came from. The store refuses such a row
  now ({TACKY MESSAGESTORE NO_CHAT}), and the first open of a store moves
  the rows an older build filed so into `message_archive` (nothing they
  said is deleted). Their holes and unreadable bookkeeping are dropped.
- OMEMO: a peer's bundle fetched more than 4 minutes ago
  (BUNDLE_MAX_AGE_MS) is fetched again before a session is started from
  it. A one-time pre-key it offered may have been spent since by another
  sender's key exchange. The device holds a spent pre-key for 5 minutes
  only (rc9's grace), after which the first message from the old bundle
  read as unreadable until a heal. If the new fetch gets no answer, the
  bundle fetched before is kept and used.
- A room's refusal of a private message that was relayed for an earlier
  send of the row no longer fails it once it has been sent again (a
  Retry, a fresh stream's replay: the id is kept). Such a refusal is one
  the server held since before the latest send (its `<delay/>`), or a
  XEP-0280 `<received/>` carbon addressed to another resource of ours
  than the one the latest send went from. MongooseIM 6.10.0 relays a
  dead session's buffer, the first send's refusal among it, to the live
  session ten seconds on, and the retried PM failed with the first
  refusal's words. A refusal of the latest send fails the row as before.

Docs
- The `pte_seal` module's doc lists the synced lists 1.3 has (no `tags`;
  the auto-download senders since 1.3.0-beta6).
- history-0 §5 says that the holder keeps the answered query ids and the
  hourly bounds in memory only, and what a replay after its restart gets
  (FR13 C8).
- `mux create_channel` and `update_channel` no longer say Megolm channels
  are refused: only MLS and the retired mux-megolm/0 are; a channel
  requiring `https://ns.another.im/megolm/0` is made in Megolm mode.
- matrix.tcl's header, the `matrix` module's doc, matrix-e2e-0.md and the
  protocol table describe megolm/0 as it is (matrix-e2e/0 retired, neither
  spoken nor read); the rigs no longer register the unused `mgmig`.

Tests
- The rigs' long-standing reds, each the test's own: stickers' encrypted
  fallback asked for the file's name, which the hidden upload slot no
  longer carries since rc6; ejabberd's stream-error replay case listened
  for the refusal where rc5 no longer tells it (conn `-onrefused` now);
  test_otr's case beside OMEMO history depended on the suites before it;
  MongooseIM's and Openfire's test_muc_rejoin and test_muc_readers cases
  (MongooseIM's own allow-PM field, its resumed stream's unavailable
  presence, no archive switch in either server's room form), the server
  facts written in the launchers' headers.
- A rig case resumes a download from the rig's own upload service
  (test_file file-int-download-resumes-with-a-range).
- test_mux_omemo's guest cases follow the MUX service's ruling (JIDs
  only in OMEMO channels): a declared guest reads and writes an OMEMO
  channel; an anonymous login's join of one is refused at once,
  not-acceptable, the service's words reaching the host.

## 1.3.0-rc10 — 2026-11-30

The 1.3 line's tenth release candidate: two fixes on rc9.

Host-visible
- `chatlist get` lists the real chats when the store holds rows under an
  empty chat JID (a run this device cannot read, a hole a catch-up filed
  with no chat); before, the whole `get` failed with "Invalid JID: "
  (PR #70, desa).

Build
- tacky-media's datachannel backend: libdatachannel 0.24.6's C API
  globals are destroyed in the right order
  (`tacky-media/patches/libdatachannel-capi-exit-order.patch`, desa), so a
  process that exits with a call still open no longer crashes in the
  state callback that closing the call fires (seen with glibc 2.43 and
  gcc 16). The webrtc backend is unchanged.

## 1.3.0-rc9 — 2026-11-30

The 1.3 line's ninth release candidate. **Beta data from builds before
1.3.0-rc9 is not migrated:** pins, wallpapers and workspaces must be set
again and old Telegram secret chats started again. What the 1.3 betas
kept is deleted once per device without being read; the 1.2 line's
nodes are left to 1.2 devices, and no message is deleted. The one-time
move into the sync store is gone with it (no `sync status` `migrated`,
no `sync <Migrated>`). New: one archive of the account's own devices
(https://ns.another.im/history/0, module `history`) in place of the
history transfer and relay; Megolm between XMPP accounts with no gateway
(https://ns.another.im/megolm/0, replacing matrix-e2e/0): text, files
and their previews, the cross-signing reset, MUX channels in Megolm mode
with their voice and chat; a MUX voice channel's chat; simulcast on
LiveKit calls (tacky-media ABI 1.8); MatrixRTC calls under Element
Call's `multi_sfu`. A Muji call never goes unencrypted without the
user's yes (`-allow_clear`, and a refusal before the call when the
contact cannot encrypt). Fixes: a room's item-not-found is checked with
a self-ping before we count ourselves out, two invitations from one room
are one row, the first message into a Megolm room right after the join
is sent, and an OMEMO pre-key two senders drew is held 5 minutes outside
the catch-up too. curve25519-dalek 5.1 for RUSTSEC-2026-0620. The rigs
run on anotherim-server's ejabberd master image as on 26.09.

Host-visible
- Beta data from builds before 1.3.0-rc9 is not migrated: set pins,
  wallpapers and workspaces again; old Telegram secret chats must be
  started again. What 1.3 betas kept (their drafts, pins, tags and
  workspaces, chat styles, profile style and cover nodes, the device's
  copies of them, a matrix-e2e/0 device, version 0 secret chats' state) is
  deleted once per device without being read (docs/protocol/sync-0.md
  section 7.2); a delete that fails is tried at the next session and blocks
  nothing. The 1.2 line's `urn:tacky:*` nodes are neither read nor deleted:
  1.2 devices of the account keep using them. Messages are never deleted.
  The one-time move into the sync store is gone with it: no `sync status`
  `migrated`, no `sync <Migrated>`, nothing for a host to wait on.
- The first message written into a Megolm room or MUX Megolm channel at
  once after the join (a voice channel's chat, joined while its call runs)
  is sent: it waits for the room's member lists and disco#info, asked at
  the join, for up to 30 s, where before it failed at once (`the room:
  no_members`) and no member had a row.
- OMEMO: two members writing their first messages into a room at once no
  longer lose one of them now and then. When two senders drew the same
  one-time pre-key of a third member from its bundle (one in a hundred a
  pair), the second key exchange was unreadable and healed; the pre-key a
  key exchange spends is now held for 5 minutes after the last one also
  outside the catch-up walk (XEP-0384 §6), a replay of it still refused.
- `matrix RoomIdOf` of a MUX channel's bare JID (a voice channel no one
  joined as a room) is the channel's room id, as of its `?join` chat, not a
  1:1 chat's with the channel.
- A picture received in a Megolm chat (megolm/0, or a gateway's Matrix
  chat) shows its preview: the library fetches the event's thumbnail itself
  (its own encrypted file), under exactly the chat's automatic-download rule
  and at most 256 KiB, checks and decrypts it, and puts it on the row's
  `Attachment.thumb` as a `data:` URI with its width and height, told by
  `<Edited>`. Before, such a row had no thumbnail until the picture itself
  was downloaded.
- Two invitations from one room waiting in its chat are one row: a second
  pending mediated invitation from the same room is merged into the first,
  which takes its reason and password where it had none, and the copy is
  deleted locally (`message <Deleted>`). MongooseIM relays one of its own,
  with no reason, when an owner makes us a member of a members-only room,
  beside the owner's invitation.
- A joined room answering a presence of ours item-not-found is asked with
  a self-ping (XEP-0410) before we count ourselves out of it: one such
  answer is no proof (MongooseIM under load sends it to an occupant now
  and then, and the dropped room made a call's invite go to it as a chat
  message, which it refused). not-acceptable to the ping, or
  item-not-found from a room that is gone, still puts us out as before
  (an involuntary `<Left>`); a pong keeps us in. A `join` waiting on a
  nick change still fails at once.
- A MatrixRTC call in a gateway's DM or room (megolm/0): a member's call
  key that comes while our token is still asked (our membership already
  out, as Element Call answers it at once) is held for the call instead of
  dropped as one for a call we are not in; such a call used to show the
  member's frames as `missingKey` for good. Our call key's content carries
  `keys` as the same object as `media_key`, as Element Call writes it
  (Element Call before `media_key` read our array as no key at all), and a
  member's key is read from `keys` as an object too (theirs was dropped).
- A MatrixRTC call whose members write `multi_sfu` (Element Call 0.28 and
  later): we publish on our gateway's focus and write `multi_sfu`, and
  hold one subscriber connection per other SFU the members publish on,
  each with its own token, so a member on any SFU is seen and heard (its
  frames decrypted with the call's keys). Before, the device had one
  connection, and with a member on another SFU neither saw the other's
  media. A member's SFU that cannot be reached is given up with
  `groupcall <Warning>` code `sfu-unreachable`; its sound and picture are
  missing, the call goes on.
- A Muji call never goes unencrypted on its own (the owner's ruling of
  2026-11-30): a call invite or answer that cannot be sealed in a chat
  whose OMEMO is on (a peer with OMEMO 0.3 alone, as Dino) is still
  refused, and a leg whose participant announced an OMEMO device but sent
  its DTLS fingerprint unsealed (Dino 0.5 before any OMEMO session with
  us) still fails closed, now with `groupcall <Warning>` code `unsealed`
  naming the nick. `groupcall start`, `invite`, `join` and `decline` take
  `-allow_clear 1`, which a host passes only after asking the user: the
  message goes in the clear and such a leg is taken, its row's encryption
  `clear`; on a call we are already in, `join -jid $room -allow_clear 1`
  dials every leg refused that way again. Whatever went unencrypted says
  so: `<Warning>` code `unencrypted` each time, and `<State>`'s
  `unencrypted` for the rest of the call.
- A Muji call leg is never plaintext without the user's yes, whatever the
  peer supports (the owner's ruling of 2026-11-30, widening the one
  above): a leg where either side announced no OMEMO device (a client
  without OMEMO, as Movim) fails closed like Dino's unsealed one, with
  `<Warning>` code `unsealed`, and is taken as `clear` only under
  `allow_clear`. `start`, `invite` and `join` from a contact's chat refuse
  at once ({TACKY GROUPCALL ENCRYPTED}, "the contact's client cannot
  encrypt a call, ...") when the contact shows no OMEMO device at all or
  the build has no OMEMO, so the host asks before the call rather than
  after its only leg failed (the other side may have left by then; a yes
  in the call helps calls of three or more). A participant's `encryption`
  in a Muji call is `omemo`, `clear` or `failed`, no longer `none`.
- A Muji join right after signing in waits for our own OMEMO device to be
  on our published list before announcing itself (15 s at most, polled,
  per call; leaving ends the wait): announced without one, every leg of
  the call would be plaintext and, by the rule above, refused.
- A call invite or answer for a group chat we are still entering waits
  for the room's self-presence (10 s at most) and goes as a groupchat.
  Before, it went as a type chat message to the room's bare JID, which
  MongooseIM refuses ("not allowed to send private messages to the
  conference"), which is how the rig's MongooseIM-only "no invite row"
  flake shows. Still open: under load MongooseIM answers a presence of
  ours to the group chat item-not-found and we count ourselves out of it,
  so the invite still goes as a chat message there.
- A Muji `groupcall join` whose room refuses the MUC join (its error, such
  as a MUX voice channel's feature-not-implemented) says so with
  `<StartFailed>` beside its `<Left>`, as `start`'s failures do; a host
  waiting on `<StartFailed>` heard nothing before.
- A browser worker can send and fetch the files of a Megolm chat (megolm/0,
  and a gateway's encrypted Matrix files): a backend made with `-transfer
  memory -transfer-sealed 1` hands the page their ciphertext as `file
  <Transfer>` with the path in the worker's file system (a PUT reads it, a
  GET writes the body there) and the usual `transfer_progress` /
  `transfer_done`; the key never leaves Tacky. Before, such a file failed
  with "PUT: no transfer backend". Every other transfer of a file under
  `memory` is refused at once as before.
- A session-accept naming our own JID its responder (Movim 0.35 puts
  the initiator there) is taken as one naming nobody instead of failing
  the call ("session-accept names another responder"): every Muji leg we
  dialled to a Movim participant failed that way, so we could never join
  a Movim call. A responder naming anyone else still fails the call.
- `groupcall set_screen_share` works on a Muji call: every leg's video
  sends the screen where the backend captures one in this process (webrtc's
  one portal screen feeds every leg; an audio leg gets a video content) and
  is marked a screen (XEP-0507) on every backend, a leg that comes up later
  included; stopping gives each leg the camera back as `set_video` left it.
  `<State>`'s `screen` says ours, `<ScreenShare>` says ours (`self` 1) and a
  participant's (their nick and leg). Before, it was an error ("shares the
  screen on each leg").
- A Muji call has a size: from six people (four in a call we joined with
  video) `groupcall <Warning>` code `call-large` says once per join that the
  mesh may suffer, and at eight the call is full: a join gives up with
  `<Left>` reason `the call is full`, a newcomer's leg is refused.
- A group call's leg renegotiates as a one-to-one call does (on a backend
  with `renegotiate`: webrtc, the page's, the app's): a participant turning
  their camera on in an audio Muji call (Dino's way, a `content-add` on
  each leg) is now seen instead of answered
  `content-reject`, and `groupcall set_video -on 1` in a call joined
  without video adds our camera to every leg and names video in our
  `<muji/>` for later legs. datachannel still cannot renegotiate.
- **One archive of the account's own devices takes the place of the history
  transfer and the history relay** (https://ns.another.im/history/0,
  docs/protocol/history-0.md; module `history`). A device asks another
  device of the account as the server's archive is asked: a XEP-0313 query
  (the form's `with`, `start`, `end`, RSM pages) for a range of a chat,
  messages by their ids, or the list of chats; pages come gzipped, sealed
  to a one-time key of the query. The gate is OMEMO's verification of an
  own device on both sides and one yes per device on the device that is
  asked (`history <Asked>`, `allow`, `deny`; setting `history_sync` "auto"
  for no question, "0" for off). No code is compared any more. What a
  catch-up left unreadable is asked for 3 s after it, and each verified
  device's whole history is pulled once by itself, newest first, going on
  across sessions (`history ask`, `pull`, `status`, `devices`; events
  `<Received>`, `<Progress>`, `<Pulled>`, `<Waiting>`).
  **Removed:** the modules `historytransfer` (all methods and events, the
  type HistoryTransferDevice) and `historyrelay` (`ask`, `<Relayed>`), the
  namespaces history-transfer/0 and history-relay/0. They shipped in
  release candidates only; a
  device of one is neither asked nor answered. The setting `history_relay`
  "0" still turns the new module off where `history_sync` is unset.
  A host should ask for the device's own unlock before `account
  link_device` and `history allow`: a linked device is verified, and a
  verified, allowed device is handed the encrypted past.
- **A voice channel's chat** (mux-voice-0 §12, with a MUX service that has
  it): a voice channel whose `muxvoice channel` says `chat` 1 is a room
  too at its own JID. `muc join` of it joins the chat, in the call or not;
  it is an OMEMO channel as the room's text channels, and `groupcall`'s
  verbs on the JID stay the call's. `mux create_channel` and
  `update_channel` take `-voice_chat` (the service's default is on).
  Nothing joins the chat by itself: the host opens it when it shows it.
- **Simulcast** in calls on a LiveKit SFU (MUX voice channels, MatrixRTC):
  on a media backend with the new capability `simulcast` (webrtc,
  tacky-media ABI 1.8) the camera is sent as two layers, 320x240 and
  640x480, and the SFU forwards each subscriber the layer its link takes
  instead of the full picture to everyone. `tacky::media addTrack` takes
  `-layers 2|3` for a video track (`tacky_media_set_video_layers`, an
  optional symbol), `tacky::livekit session add_track` takes `-layers`
  (`tacky_livekit_session_add_track_layers`). Frames stay end-to-end
  encrypted on every layer. A shared screen, and the host's and the
  page's backends, send one layer as before.
- A member can join a room's voice channel without listing the room's
  channels first: `mux join` reads the room's channels itself again, so
  every channel is known from the join on (a voice channel as one, a text
  channel as an OMEMO channel before its first join), and while that
  answer is out `groupcall join` on a channel of the room asks the
  channel what it is. 1.3.0-rc8 dropped the read with the Megolm
  channels: `groupcall join` on a voice channel never listed (`mux
  channels`) nor asked (`muxvoice channel`) was made a Muji call, whose
  room join the channel refuses, and the call never began.
- `mux create_channel` and `mux update_channel` take a voice channel's
  options (mux-voice-0 §3.1): `-voice_max`, `-voice_video`,
  `-voice_screen`, `-voice_stage` and `-voice_e2ee`, sent as the
  `voice-*` fields; until now a client could make no stage channel.
- `muxvoice set_hand -raised 1` on a channel that is no stage is an
  error. Before, the hand was kept and sent in every later `<state/>`,
  which the service refuses whole off a stage: after one raised hand our
  mute and deafen no longer reached the others, and nothing said so. A
  refused `<state/>` is logged now.
- A MUX channel member learns a change of its permissions at once:
  `tacky::xmpp::mucservice` puts a member dict's `self` elements (the MUX
  service's `<permissions/>`) into the member's presence to its own
  sessions, so the service's refresh after a hat or overwrite change
  reaches the client, whose mux module raises `<PermissionsChanged>` from
  it. Before, the service's `self` was dropped and a change was learnt at
  the next `mux permissions`.
- Megolm between XMPP accounts, no gateway needed
  (`https://ns.another.im/megolm/0`, docs/protocol/megolm-0.md; it replaces
  matrix-e2e/0, which is neither read nor written). For a
  host no method is renamed: the module stays `matrix`, a Megolm row's
  `Message.encryption` stays `matrix`. What a host meets that is new:
  `matrix set_encrypted`, `state` and `members` take any chat (a contact's
  bare JID, a members-only non-anonymous room); `set_encrypted` answers at
  once and the chat turns Megolm (`<State>` encrypted 1) once the members'
  nodes are read, so a host shows the switch from `<State>`, not from the
  answer; `matrix state` says `can_encrypt` and a `reason` (`no_devices`,
  `anonymous_room`, `open_room`); a chat turned Megolm has its OMEMO switch
  off for good; `MatrixDevice` has `omemo_device`, `bound` and `gone`,
  `MatrixMember` `jid`, `OmemoTrust` `megolm_device`, and a bound pair has
  one trust word on both views (`matrix <DeviceTrust>`); a Megolm file's row
  url is `megolm+https://…#<iv, key, hash>`. Device ids are sixteen base32
  letters computed from the account, the resource and the Ed25519 key.
- A device that cannot get the account's cross-signing seeds says so:
  `matrix own_keys` has `cross_signing` (`ready`, `waiting`, `unavailable`)
  and `matrix <CrossSigning>` tells each change. `unavailable` is an
  account with cross-signing keys whose seeds no device of it gave this one
  in thirty seconds (a reinstall with the old device gone): a host offers
  `matrix reset_cross_signing` there, which is never run unasked; seeds that
  come later make it `ready` by themselves. Before, such a device waited
  silently for good, never cross-signed and made no key backup.
- A matrix-e2e/0 device is not carried over (megolm-0 §11): its rows are
  deleted once and a new device is made (peers verify it again); its old
  rows' messages stay. For operators: nothing is needed on the server for
  Megolm between XMPP accounts (PEP with open nodes, XEP-0280, XEP-0313);
  a server with anotherim-server's claim service (`megolm/0#claim`) lets a
  device keep a one-time-key pool there; a Matrix gateway of the old
  protocol does not speak to devices of this one, so the gateway module
  and the clients are upgraded together.
- A MUX voice channel of a Megolm channel (voice#e2ee `megolm`, the
  service's mux-voice-0 §9.2; docs/protocol/megolm-0.md §9) is a MatrixRTC
  session: `groupcall join` runs the frame cryptor under the key policy
  MatrixRTC's calls run, each frame key of ours sent over Olm to every
  other participant's device (the matrix module's to-device), none through
  the service. The devices are the occupancy's: each item's full JID,
  mapped to its user's published device; one that is no published device,
  or blocked, gets no key and none is taken from it; a participant gone,
  blocked or on a new device starts a new key. <State>'s `e2ee` and
  `keys.mode` say `megolm`, `keys.megolm` lists each other participant's
  device and trust (GroupcallKeyDevice), `keys.authenticated` is every one
  verified (no code in this mode). The channel's pin ranks `megolm` over
  `pairwise`. A device without Olm is refused (`<Warning>` no-e2ee).
  On a real server and LiveKit (test_megolm_voice): the call keys go to
  each device as matrix SendCallKey reads them, the channel's room id is
  its room's of megolm-0 §5 for every participant (asked as the channel's
  `?join` chat), what the room's list taught of the channel survives its
  disco#info (so `mux IsMegolmChannel` stays 1), and a newcomer's key that
  comes before the occupancy names it is held (at most 16 a call, 30 s)
  and taken only once that very device is named and resolved with the
  same identity key; before, nobody decoded a newcomer.
- A Megolm voice channel's chat (mux-voice-0 §12) is its Megolm timeline:
  `muc join` of the channel's JID joins it beside the call, and its
  messages are Megolm events of the channel's room.
- A MUX channel in Megolm mode (its requirements name
  `https://ns.another.im/megolm/0`, docs/protocol/megolm-0.md §5.2) keeps
  its XEP-0045 face (muc joins it; NoMucFace is 0), is no OMEMO channel,
  and its MuxChannel row says `rotation_period_ms` and
  `rotation_period_msgs` (the item's `<megolm/>`); `mux IsMegolmChannel` and
  `mux MegolmRotation` tell the matrix module.
- The key policy's driving (RunKeyActions, the membership and tick calls,
  the encryption_keys content and its reading) is livekit.tcl's, shared by
  matrixrtc.tcl and muxvoice.tcl; a call key's `key` is read in standard or
  URL-safe base64.

Build
- curve25519-dalek 5.1 (x25519-dalek 3) in tacky-crypto, tacky-omemo
  and tacky-olm, for RUSTSEC-2026-0620: the AVX-512 backend could
  multiply an attacker-chosen point wrongly. Only nightly or AVX-512
  target builds chose that backend; `make audit` passes again.

Tests
- `tests/integration/test_mux_voice_peer.tcl`: a native participant for a
  host app's MUX voice run (opt-in, `MUX_VOICE_PEER` names a directory
  both sides see): vox1 waits in a pairwise voice channel for the app as
  vox2 and checks its side (keys ready, the peer's packets arriving, no
  frame without a key or failing to decrypt).
- `tests/integration/test_megolm_voice.tcl`: a MUX voice channel in Megolm
  mode on real Olm and the MUX service's real LiveKit with the test tone
  (with_mux.sh, MUX_SRC, MUX_MEGOLM=1; accounts mgv1..mgv5): two hear
  each other through the frame cryptor; a newcomer holds only the newest
  key of each sender and everyone decodes everyone; its key is taken
  though it beats the occupancy; `authenticated` once every device is
  verified; a blocked device and a full JID that is no published device
  get no key and are not heard; a leave rotates to those who stay; a full
  rejoin and a signal resume keep the sound; the channel's chat is read
  and written as Megolm by the three in the call and a member outside it,
  a plain body refused.
- `test_mux_voice.tcl` has the chat's two cases (`MUX_VOICE_CHAT=1`, set
  by `with_mux.sh` for a service from source, `MUX_SRC`; skipped on the
  0.2.0-rc2 image): three in the call join the channel as a room and read
  each other's words under OMEMO, and a member out of the call still
  reads and writes there.
- `tests/integration/test_mux_voice.tcl`: MUX voice channels in this
  tree's own rigs, against the MUX service's real livekit-server
  (`tests/servers/with_mux.sh`, now on the 0.2.0-rc2 image, runs it with
  `MUX_VOICE=builtin`, the default, and gives every microphone the webrtc
  backend's 440 Hz test tone): three members in a pairwise call, the OMEMO
  binding, encrypted sound decoded both ways, mute for me, deafen,
  camera, server mute, move, ban, a stage channel's hand and speaker, a
  full rejoin with a new token, a signal resume, a 1.3 beta's `mls` pin.
  `test_mux_perms.tcl`: `<PermissionsChanged>` without asking (with the
  service from source, `MUX_SRC`). `tests/servers/sharded.sh` runs the
  `test_mux_*` suites on one more ejabberd and Prosody rig with the MUX
  component (`SHARD_MUX=0` leaves them out), and no longer takes
  `with_mux.sh` for a server; `with_prosody.sh` takes a peer rig
  (`XMPP_S2S_PEERS`, `XMPP_S2S_PEER_PORT`) as `with_ejabberd.sh` does.

- Rig suite test_groupcall_omemo: Muji legs sealed with OMEMO between three
  accounts of ours (in a room's call and a hosted three-way call, every leg
  `omemo` both ways with one SAS per pair) and XEP-0482 invites and answers
  inside an OMEMO 2 envelope from a one-to-one chat, read off each sender's
  wire; ejabberd 26.09, Prosody 13, MongooseIM, Openfire. Two screen-share
  cases in test_groupcall_video (webrtc's synthetic screen).
- Unencrypted Muji calls on the user's say: five unit cases in
  test_groupcall_omemo (refused without allow_clear, an invite and a start
  with it, an unsealed leg failed closed then taken, the mid-call yes
  dialling again), four Dino rig cases (a first call fails closed by
  default; with allow_clear it goes on unencrypted; Dino's room call
  joined by a new device of ours is sealed, since we dial Dino; Dino
  leaves once its only leg is refused, so a host should ask before
  starting, not after). The Dino rig overlays its container's scripts
  with the checkout's, opens the ringing chat before answering and leaves
  a failed case's call.
- tests/interop/dino and tests/interop/movim: live Muji calls with Dino
  0.5 (headless in a container) and Movim 0.35 (its daemon and pages in a
  container, Chromium driven by Playwright) beside the ejabberd rig, the
  rig suites test_interop_dino.tcl and test_interop_movim.tcl on our side,
  sound checked both ways: Dino answers our call, three-way, Dino starts
  in a private room; Movim starts in a group chat and we join, three-way.

## 1.3.0-rc8 — 2026-11-29

The 1.3 line's eighth release candidate, the 1.3 clean-up: MLS, MIX,
payment (XEP-0518), stories (XEP-0501), Delta Chat through the mail
gateway and OpenPGP (XEP-0373/0374) are parked for 1.4 (the tag
`park/mls-1.4`), the Signal stub and the MUX Megolm channels are gone,
the directory component moved to the server repository, and
`reply_to_ts` left the API. One sealed sync store and shared items
replace the per-feature nodes (drafts, pins, chat styles, tags,
workspaces, the profile style and cover move into it once, per device;
secret chats stay on the device). Telegram secret chats speak
https://ns.another.im/mtproto/1 and are bare JIDs of their own; a store's
version 0 chats are renamed when it opens, and an address of version 0
gets nothing in the clear. Also: a webrtc call comes back after a
network outage (ICE restart), room invitations from strangers follow
"Messages from strangers", a held rejoin no longer re-creates a
destroyed room, a contact offline at sign-in gets its picture, a stanza
the XML console cannot render no longer ends the stream, the EL9 webrtc
library loads on Rocky 9.3 again, and `CARGO_PROFILE` is `release` by
default.

Removed (breaking)
- The 1.3-only MUX Megolm channels (https://ns.another.im/mux-megolm/0)
  are gone, megolm/0 replacing them: `mux megolm_invite`, `megolm_remove`
  and `megolm_members`, the type MuxMegolmMember, ChatEntry `mux_megolm` and
  `mux_channel`, MuxChannel and MuxChannelInfo `megolm`, `matrix_jid`,
  `matrix_room` and `matrix_alias`; the device no longer advertises the
  feature, a channel requiring it is listed and refused
  feature-not-implemented, and the stored Matrix rooms of such channels
  are dropped at the store's open.
- `reply_to_ts` is gone from `message send`, `send_file`, `send_album` and
  `stickers send` (deprecated since 1.2.0): a call that gives it is refused,
  naming `reply_to_id`, which is the only way to name the message answered.
  The Message row keeps its `reply_to_ts` field.
- MLS (https://ns.another.im/mls/0 for rooms, mls/1 for MUX channels) is
  out of 1.3.0, parked for 1.4 (the tag `park/mls-1.4`): the crate
  tacky-mls, its binding, the `mls` module and its 15 methods and two
  events, the types MlsChannelDevice, MlsChannelStatus, MlsMember,
  MlsStatus and MlsVoiceKeys, ChatEntry `mux_mls`, MuxChannel and
  MuxChannelInfo `mls`, `mux update_channel -history_from_members`,
  ScheduleSupport reason `mls` and `{SCHEDULE MLS}`, groupcall's
  `e2ee-refused` warning, and the members' history relay of an MLS
  channel. `WITH_MLS=0` is still accepted, `WITH_MLS=1` is an error;
  `TACKY_PROTOCOL_MLS` stays reserved, never set. What a 1.3 beta stored:
  `encryption` `mls` rows stay readable, one still pending fails `encrypt`
  instead of going in the clear, the module's stored state is dropped at
  the store's open, a voice channel's `mls` pin reads as `pairwise`, and
  the account's key-package node is deleted once. A MUX channel requiring
  mls/1 is refused feature-not-implemented; a voice channel whose
  voice#e2ee is `mls`, no-e2ee.
- MIX (XEP-0369 MIX-CORE with XEP-0403, 0404, 0405, 0406, 0407 and 0408)
  is out of 1.3.0, parked for 1.4 (the tag `park/mls-1.4`): the `mix`
  module and its 16 methods and four events (`<Changed>`, `<Invited>`,
  `<ParticipantsChanged>`, `<PresenceChanged>`), the types MixChannel and
  MixParticipant, ChatEntry kind and source `mix`, OmemoRoomStatus reason
  `mix`, the XEP-0405 `<annotate/>` on the roster get, and the advertised
  urn:xmpp:mix:core:1 and urn:xmpp:mix:pam:2. What a 1.3 beta stored: a
  channel's `channel?join` rows stay readable (a `free` row of the chat
  list), a channel the server keeps in the roster is an ordinary roster
  item, and `roster get` lists it again. `roster identify` still answers
  protocol `mix` for a MIX service or channel.
- XEP-0518 Payment Required is out of 1.3.0, parked for 1.4 (tag
  `park/mls-1.4`): the `payment` module with `dismiss`, `get_invoice`,
  `invoices`, `pay` and the events `<InvoiceRequired>`, `<PaymentPending>`
  and `<Receipt>`, the types Invoice, PaymentOption and Receipt, a CAPTCHA
  form's payment field (no more `<InvoiceRequired>` kind `captcha`), and
  the `urn:xmpp:payment:0` feature. A host's IQ is no longer held over a
  payment refusal. A row a 1.3 beta failed `payment-required` keeps that
  reason (none is set now: a refusal fails by its condition); the held
  invoices are dropped at the store's open.
- XEP-0501 Pubsub Stories is out of 1.3.0, parked for 1.4 (tag
  `park/mls-1.4`): the `stories` module with `delete`, `list`,
  `mark_viewed`, `publish` and the events `<Published>` and `<Retracted>`,
  the type Story, the sealed viewed list
  `https://ns.another.im/stories-viewed/0` (and its +notify feature) and
  stories-viewed-0.md. The kept stories and views a 1.3 beta stored are
  dropped at the store's open. `microblog feeds` still lists a stories
  node among a service's social feeds.
- The `signal` module, a stub since 1.2.0 whose six methods (`devices`,
  `fingerprint`, `link`, `status`, `unlink`, `verify`) only answered "not
  implemented", is gone with its events `<IdentityChanged>` and `<State>`,
  the types SignalDevice, SignalSafetyNumber and SignalStatus, and its
  design document (`https://ns.another.im/signal-e2e/0`, never
  advertised). It is not parked.
- The directory component and the `-directory` backend role left libtacky
  for the server repository (anotherim-server's `directory/`, a component
  over `tacky::xmpp::component`, which stays): the people directory
  (`tacky::xmpp::directory`, `tackyd directory run|import`) and the
  personal-code lookup through a broker (`tacky_directory`, the backend's
  `-directory` option and `backend directory`), with
  `tacky::core::wire::fill_secrets` and tackyd-json's
  `-directory-secret-file`, `-directory-token-file`,
  `TACKYD_DIRECTORY_SECRET` and `TACKYD_DIRECTORY_TOKEN`. The client side
  stays: `search fields`, `search search`, `search listing` and `search
  unlist`; docs/protocol/directory-0.md keeps only the client's two iqs
  and discovery, the server repository holds the full protocol.
- Delta Chat through the domain's mail gateway (https://ns.another.im/mail/0)
  is out of 1.3.0, parked for 1.4 (the tag `park/mls-1.4`): the `chatmail`
  module and its 10 methods and three events (`<SecureJoin>`,
  `<Verified>`, `<NoKey>`), the types ChatmailContact, ChatmailInvite,
  ChatmailPrefs and ChatmailStatus, the installation setting
  `mail_enabled`, the package `tacky::xmpp::chatmail` (MIME, Autocrypt,
  SecureJoin, groups) and mail-0.md. The feature is no longer advertised;
  a gateway's cleartext rendering of a mail is an ordinary message. What a
  1.3 beta stored: `encryption` `openpgp` rows stay readable (a signed one
  untrusted), one still pending fails `encrypt` instead of going in the
  clear.
- OpenPGP (XEP-0373 and XEP-0374) is out of 1.3.0, parked for 1.4 (the
  tag `park/mls-1.4`): the `ox` module and its 4 methods and `<State>`,
  the types OxBackup, OxKeyState and OxStatus, the package
  `tacky::xmpp::chatmail::ox` (with XEP-0027's forms), the ensemble
  `tacky::crypto::openpgp`, tacky-crypto's feature `openpgp` with rPGP
  and its C ABI (`tacky_crypto_openpgp_*`; error codes -7 to -11 stay
  reserved), and the protocol `openpgp` in `library version` and
  `tacky::core::build::known`. `WITH_OPENPGP=0` is still accepted,
  `WITH_OPENPGP=1` is an error; `TACKY_PROTOCOL_OPENPGP` stays reserved,
  never set. A received `<openpgp/>` is the foreign-encryption notice
  `unreadable:urn:xmpp:openpgp:0` again, as in 1.2. What a 1.3 beta
  stored: `encryption` `openpgp` rows stay readable, always
  `untrusted_sender`, corrected and retracted by nothing; the account's
  key in the store and on PEP is left as it is, read by nothing.
- Telegram secret chats speak `https://ns.another.im/mtproto/1` (the
  name has no Telegram layer: the layer is agreed end to end in the chat
  by NotifyLayer, 144 announced, 46 the floor); version 0's
  `https://ns.another.im/mtproto-e2e/0` is no longer advertised or
  spoken, a gateway of it offers no secret chat (see below).
- The direct mode, Telegram-style secret chats between two XMPP devices
  (`https://ns.another.im/mtproto-direct/0`, experimental since 1.2.0),
  is parked to 1.4 (its code kept by the tag park/mls-1.4): the device
  neither advertises the namespace nor answers its iqs; `mtproto start`
  on a contact who is no gateway's user is {MTPROTO REFUSED
  unsupported}; gone from the API are `mtproto devices` and the type
  MtprotoDevice, ChatEntry `mtproto_direct`, `mtproto_direct_capable`
  and `mtproto_device`, MtprotoState `direct` and `device`,
  MtprotoChatInfo `direct`, mtproto <State> `-direct` and <Request>
  `-direct`/`-device`. A chat of it in a store loads `ended`, reason
  `parked` (in place of `lost`), its history kept and nothing sent.
  docs/protocol/mtproto-direct-0.md is a short note; the engine
  (tacky/xmpp/mtproto.tcl, tacky-mtproto) is unchanged and tested
  through the gateway mode (test_mtproto_protocol, test_mtproto,
  test_mtproto_gateway, the last with the direct suite's archive case).

Host-visible
- A Telegram secret chat relayed by a gateway is a bare JID of its own,
  `<peer>+e2e-<C>@<gateway>`, no longer a resource of the contact
  (`<peer>@<gateway>/e2e-<C>`): https://ns.another.im/mtproto/1,
  docs/protocol/mtproto-1.md. ChatEntry `jid`, every `mtproto` verb's
  `-chat` and the events name it; the gateway's nudge comes from it, so a
  push, a notification, an unread count, a block and the archive are the
  secret chat's by its JID alone. The store renames the chats of version
  0 whenever it opens with one (rows, files, messages, settings, the
  chat's marked-unread, quiet mode and style included; no
  mark, so a failed rename, or a chat an older build made since, is
  renamed at the next open); one still under its old key is not loaded,
  the gateway's iqs answered service-unavailable (retried), never
  `<not-owner/>`, which would end the chat on Telegram. An old address
  `<peer>@<gateway>/e2e-<C>` is still a secret chat's: nothing goes to it
  in clear (a message with content refused, a marker dropped). An old
  nudge in the archive is still no row. A gateway speaking only version 0
  offers no secret chat.
- **Breaking: one sync store and shared items replace the feature nodes.**
  Module `sync` (docs/protocol/sync-0.md): a host's key/value entries for
  the account's own devices (`set`, `get`, `delete`, `list` by pages,
  `status`; `<Changed>`, `<Synced>`, `<Failed>`, `<Migrated>`), sealed to
  them in one private node `https://ns.another.im/sync/0` of 64 buckets
  and a head, merged per key by a hybrid clock, tombstones kept 90 days,
  1 MiB and 4096 entries an account. Module `shared`: values shown to
  others (`put_blob`, `publish`, `retract`, `get`, `list`, `blob`,
  `visible`, `invisible`, `refresh`, `audience`, `set_audience`;
  `<Update>`, `<Blob>`, `<Failed>`), one PEP node per audience (open,
  presence, roster groups, whitelist) under `https://ns.another.im/shared/0`.
  Removed for them: `chats draft`, `drafts`, `pin_message`,
  `unpin_message`, `pinned_messages`, `set_style`, `clear_style`, `style`,
  `styles`, the events `chats <Draft>`, `<PinnedMessages>`,
  `<ChatStyles>`, ChatEntry's `draft`, `draft_ts` and `style`, and the
  modules `tags`, `workspaces`, `profilestyle` and `cover`. Drafts, the
  account's pinned messages, chat styles, workspaces, the profile style
  and the cover are the hosts' now; `message send` no longer clears a
  draft, a workspace's notify setting no longer reaches the push lists
  (a host mutes the chats with `chats mute`). Kept as they were: the
  mute list, the pinned chats, the chats marked unread, the OMEMO lists,
  `pin_shared`. Once per account the old nodes (drafts, pins, tags,
  chat style, publish flag, profile style, cover; under their 1.3 names
  and the 1.2 `urn:tacky:` ones, whose items open under
  `urn:tacky:sealed:1`) are read, written into the store and shared items
  under their old stamps (the well-known keys of sync-0.md section 7.2),
  read back, and only then deleted, with the 1.2 copies of the lists
  libtacky keeps (`urn:tacky:mute:0`, ...) once their 1.3 node holds an
  item. The move ends once, whatever it left: a node with an item another
  device may open, or that failed, is tried again alone in later
  sessions; one nobody can open is kept, never deleted. Every device moves
  its own copies (drafts, pins, chat styles, the tags list) once, in any
  state of the store, `local` too; a secret chat's (OTR, MTProto) never
  move. A shared item is published only when the account has none under
  its key, and never without its image (one over 72 KiB or not found
  keeps its old nodes; `<Migrated>` names it in `unmoved`). `sync status`
  `migrated` is the device's: true once its move is complete, for a host
  to hold its writes to the moved keys until then. The readers of a
  `roster` or `whitelist` audience are set by `set_audience` and on a node
  a publish makes, never by a later publish.
- `message fetch -acc -jid -id`: a message looked up in a chat's archive
  by its id and stored, what a host resolving a pinned message asks.
- `file upload` and `file slot` with `-personal 1` are refused when the
  server has no personal storage service (errorcode
  `{TACKY FILE NO_PERSONAL_STORAGE}`, or a failure whose message starts
  `NO_PERSONAL_STORAGE`) instead of going to the transient upload
  service, whose files expire.
- A one-to-one call's media goes the instant the call ends, whatever the
  outcome: `calls.tcl` Finish closes the call's pc itself, before `<Ended>`
  or `<Failed>`, and a session still open on the wire then (a path that
  ended the call without a session-terminate, such as `other_device`) is
  terminated first, so the peer's side ends at once too. Before, such a
  path left the pc running, the microphone capturing and both sides
  sending for minutes after both showed the call as over.
- A call the peer turns away because it is in another call (its XEP-0353
  `<reject/>` or its session-terminate naming `<busy/>`, a Matrix peer's
  `m.call.hangup` with `user_busy`) ends with outcome
  `busy` on the caller, in `calls <Ended>` and the chat's call row, instead
  of `declined` (reason `busy`), so a host can say the peer is busy.
  `calls <Ended>` and `<Failed>` declare their `sid`, `direction` and
  `outcome` in the schema.
- `calls stats -acc -sid` (CallStats): a one-to-one call's media
  statistics now, a local reading: `audio_level_sent` and
  `audio_level_received` (0 to 1, linear as WebRTC's audioLevel),
  `packets_sent`, `packets_received`, `bytes_sent`, `bytes_received`,
  `packets_lost`, `remote_packets_lost`, `jitter_ms`, `rtt_ms`, the
  selected pair's `local_candidate_type` and `remote_candidate_type`
  (host, srflx, prflx, relay), `transport`, `local_address`,
  `remote_address`, `connection`, and while video flows
  `video_frames_sent`, `video_frames_received`, `video_width`,
  `video_height`, `video_fps`. A field the backend does not measure is
  absent: webrtc fills all, datachannel the state and the pair, the host
  app's and the page's backends the levels they report. An error for a
  sid the account holds no call for. tacky-media's ABI is 1.7:
  `tacky_media_stats` gains `rtp_packets_lost`, `rtp_remote_packets_lost`,
  `jitter_ms`, `rtt_ms` and the received video's frames, size and rate
  (libtackymedia keeps none: -1); the binding asks a 1.6 library for the
  1.6 struct, and `tacky::media stats` answers the binding's dict.
- A one-to-one call on the webrtc backend comes back after a network
  outage, or fails cleanly. The caller restarts ICE when the media path
  has been interrupted: libtackymedia_webrtc now has the optional
  `tacky_media_restart_ice` (no ABI minor: resolved by name like
  `tacky_media_set_screen_parent`; the binding's `restart-ice` and
  capability `restartIce`), so `restartIce` holds on webrtc and the
  transport-info restart (XEP-0176 §5.9: new ufrag and pwd, candidates of
  the next generation) goes out, which the callee follows. After an
  interruption `<Active>` comes again only once the peer's RTP arrives
  (`tacky::media rtpReceived`); a pc that says connected with nothing
  arriving for 3 s makes the caller restart again, and a call with no
  media 30 s after the break fails (session-terminate
  connectivity-error, media torn down, `<Failed>` "media did not come
  back after the path broke"). Before, webrtc declared no restartIce: no
  Jingle went out, ICE reconnected on its own and `<Active>` was said
  again with or without media (the G06 calls gate: connected and silent
  after a 10 s outage). Datachannel and backends counting no RTP are as
  before.
- A contact's first OMEMO message is no longer lost when the device list
  we hold for them is older than their device. A live one-to-one key
  exchange from a device the sender's list does not name waits for the
  list read again (XEP-0384 §6) and is read once it is in: opened when the
  fresh list names the device, refused as `unlisted` as before when it
  still does not, or after `UNLISTED_HOLD_MS` (10 s) with no answer;
  messages held meanwhile keep their order. Before, the message became
  the "[OMEMO] Message from a device the sender does not list" row and
  only the next one read: what a user met writing to an account that had
  never signed in, whose list read as no node. A list read that way is no
  longer taken for long, either: it is read again when the contact's caps
  carry an OMEMO device list `+notify` (at its presence, or once they
  resolve) or when the subscription becomes mutual.
- A message archived across a reconnect is no longer lost. The account
  catch-up's queries go out at `<Ready>`, ahead of our initial presence,
  so a message the server archived after the newest page was cut but
  before the session was available came neither live nor on the page.
  A run whose latest query went out before the server reflected our
  initial presence now waits for that reflection (5 s at most without
  one), then asks the archive once more after the newest id its pages
  brought; the answer is filed inside the same run and counted in its
  `<CatchupDone>`. A resumed stream and a room ask nothing more.
- libtackymedia_webrtc.so built on Rocky Linux 9 loads on every EL9
  again: it links the system's shared unwinder, libgcc_s.so.1, instead of
  the static libgcc_eh.a, whose EL9 build calls `_dl_find_object` (EL9
  backports it into glibc 2.34 under the GLIBC_2.35 name), so the library
  asked for GLIBC_2.35 and failed to load on Rocky 9.3's glibc. Its floor
  is GLIBC_2.34. `make webrtc-el9` builds the EL9 lane's copy into
  dist/el9/ from a build tree of its own, so the Debian
  dist/libtackymedia_webrtc.so is left alone, with no Tcl binding, and
  `webrtc` on a machine with no tcl.h builds the library and skips the
  binding with a note. `webrtc-verify` refuses a floor above the building
  machine's glibc (2.34 for webrtc-el9), test-media-webrtc refuses a
  dist/el9 library above 2.34, and a new ctest throws a C++ exception
  through a probe linked as the library is.
- A contact offline at sign-in gets its picture. A server pushes a
  contact's last avatar metadata only with its presence (ejabberd 26.09
  pushes nothing for an offline one), and `avatar visible` only primed
  from the cache, so a contact with nothing cached showed initials for
  the whole session. Now a shown contact (a bare JID in the roster, or our
  own) with no avatar row is asked once per session: its
  `urn:xmpp:avatar:metadata` node, the image then fetched (data node or
  https url) and kept only when its SHA-1 is the announced id, and when
  the node has no avatar its vCard PHOTO. At most three asks are out at
  once, the JIDs marked last first; an answer of none is kept for the
  session, so scrolling and reconnects ask nothing again. Rooms and room
  occupants are not asked.
- A stanza the XML console could not render no longer ends the stream.
  With the console open or its backlog kept (`conn console 1`,
  `conn console_backlog N`), the session recorded a written stanza
  before counting it for XEP-0198. A stanza the console's redaction
  walk could not read (a child without all of its keys, beside a word
  the redaction looks for) made the record fail after the core had
  written it. So it was on the wire but not counted, the sender got an
  error (a queued one was dropped as `refused`), and the server's next
  `<a/>` was one above the client's count: the stream ended with
  `<handled-count-too-high/>` and the next one bound afresh. That fits
  a call's stream that ended so, mid-call, when its peer kept a backlog
  and answered `calls stats` over chat. Now a written stanza is counted
  first, and the
  console never fails: such an element shows as
  `<!-- an element not shown: a <tag/> the console could not render -->`,
  its text never.
- Room invitations from strangers are documented as they work: they follow
  the "Messages from strangers" setting (`messages_from_strangers`), the
  same one a stranger's 1:1 message does. With it on, a mediated
  invitation from a room we do not know and a XEP-0249 one from someone
  who is no contact come as `muc <Invite>` and are stored as the invite
  row. With it off or unset they are dropped unstored and told as
  `message <Blocked>` -reason stranger. The `<Invite>` doc used to say a
  direct invitation comes only from a contact. Six unit cases in
  test_muc_strangers.tcl cover both settings, mediated and direct. The
  server applies no strangers filter: anotherim-server has none, and
  libtacky asks the server for nothing for this setting.
- A fresh stream's rejoin of a room the old session still had a join
  presence unacked for (muc Rejoin, sm FreshReplay) goes through
  JoinIfExists: it waits for the room's disco#info and is not made when
  the room answers item-not-found or gone, so a room the old session
  destroyed is no longer made again on the server.

Build
- `CARGO_PROFILE` defaults to `release` (it was `debug`): a plain `make`
  builds the Rust crates with `--release` into `target/release`, and
  `_build/ext/` and `dist/libtacky.a` link that tacky-core. Hosts that
  built libtacky without naming the profile shipped a debug tacky-core,
  and sync and the UI were slow for it twice (2026-10-30, and the Slint
  port's Android builds). `CARGO_PROFILE=debug` still gives the debug
  build (with the keyring's cheap test KDF); `make rust` now honours the
  profile too, `coverage-all` builds its instrumented tree in debug, a
  change of profile relinks `_build/ext/core` and the archive (a stamp
  under the target tree), and the dist line names the profile it merged,
  with a warning for debug. The unit suites over the default tree derive
  keys at the full Argon2 cost.

## 1.3.0-rc7 — 2026-11-28

The 1.3 line's seventh release candidate: MUX channels are OMEMO
channels (the user's ruling of 2026-11-28: MLS and Megolm channels off,
every channel but a room's lobby members-only, non-anonymous and end to
end encrypted with OMEMO, guests encrypted to), MUX voice channels end to
end encrypted (pairwise frame keys bound to the members' OMEMO
identities, pinned against a downgrade, "mute for me"), the API freeze
clean-up (22 internal verbs and three dead fields gone), workspaces only
the user makes, the account's own appearance, room mentions only when
marked (issue #55), a PNG thumbnail for Dino (interop #66), and the fixes
of the review rounds and of interop #39, #52 and #57. WITH_MLS is 0 by
default.

Host-visible
- A MUX channel (a channel of a MUX room other than its lobby, known from
  its disco#info or the room's channel list) is always encrypted with
  OMEMO through the room path (member lists, affiliation notices, 321,
  MAM): `omemo is_enabled` is true whatever was chosen before (a kept or
  synced off switch is ignored), `set_enabled -value 0` is refused with
  errorcode `OMEMO CHANNEL_ENCRYPTED`, `OmemoRoomStatus.channel` is true
  and `offered` false (no switch to show), `OmemoChatState.reason` is
  `channel`. A send never goes in the clear: one written before the
  channel described itself waits for that (30 s at most, CHANNEL_WAIT_MS:
  a channel that never says what it is or who reads it fails its sends
  `encrypt` from then on), one to a channel its service does not make
  private (a service not migrated yet) fails `encrypt`. A channel joined
  natively alone (no XEP-0045 join) is followed for its disco#info and
  member lists; an archived or MUC/Sub copy whose occupant id was never
  paired with a JID is read as the member the service's muc#user item
  names. A
  member without an OMEMO device (a guest without a bundle) is left out
  and named, as in any OMEMO room (`unreachable`, `omemo_left_out`). The
  lobby stays as it was: semi-anonymous, in the clear.
- Every channel the room's channel list names is kept (`mux ChannelOf`),
  not only voice channels and those with a heading, so it is a channel
  before its first join; requirements the service dropped (an MLS or
  Megolm channel migrated to OMEMO) are forgotten, and the channel is an
  OMEMO channel again with its XEP-0045 face.
- `mux create_channel` and `mux update_channel` refuse a `-requires`
  naming MLS (https://ns.another.im/mls/1) or Megolm
  (https://ns.another.im/mux-megolm/0) before anything is sent (errorcode
  `TACKY MUX ENCRYPTION_OFF`). The MLS and Megolm modules stay, for a
  channel a service has not migrated yet. WITH_MLS is 0 by default
  (protocols.mk): a build carries MLS only when made with WITH_MLS=1, and
  `mls available` says false otherwise. In a WITH_MLS=1 build an MLS
  channel the service migrated is held by MLS's downgrade lock until
  `mls channel_unlock`, as before.
- A guest's session (`account add -anonymous`) has OMEMO for the session:
  an identity in its throwaway store, its OMEMO device list and bundle on
  its PEP (the one publish an anonymous account still makes), and it
  encrypts in a MUX channel; every other chat of a guest stays in the
  clear.
- A pairwise MUX voice call in a channel whose members see each other's
  JIDs binds each member's X25519 call key to their OMEMO identity: an
  XEdDSA signature by the OMEMO device over the channel, the occupant id
  and the key, sealed after each frame key (docs/protocol/mux-voice-omemo-0.md).
  groupcall `<State>`'s `keys` gains `omemo` (GroupcallKeyBinding per
  participant: verify none, ok, bad or unknown, the device's trust,
  verified) and `authenticated` (every other participant's key signed by
  a device this account trusts: no code to compare). A binding counts only
  when its JID is the one the room's channels pair with that participant's
  occupant id: another JID is `bad`, none known is `none`. In a lobby-like
  channel, and in a guest's own call, the code alone vouches, as before.
- A room message mentions us only when its sender marked it so
  (XEP-0372 reference, XEP-0513 mention) or it replies to a message of
  ours: our nick in the text no longer counts at all (the user's ruling
  of 2026-11-28, issue #55), so `mentions_me`, `unread_mentions` and the
  notifications follow only explicit mentions. The new installation
  setting `muc_legacy_mentions` (`1`; unset is `0`) brings the old rule
  back: our nick as a whole word anywhere in the text, caseless, never
  inside a link or a code span, nor where a longer present nick is
  written whole (`nick_named_in`; `nick_addressed_in` is gone). While it
  is on, every apush target's enable carries `apushNickMentions` `1`, for
  mod_apush to read a room's body it can read the same way; off, the
  server too counts explicit mentions and replies only.
- `push decrypt_envelope` names mod_apush's `mention`, `silent` and
  `quiet` flags in `PushEnvelope` and sends them as JSON booleans; they
  crossed as the string "true" before. `mention` marks a room's push that
  mentions or replies to us, and a room on mentions only is pushed for
  those alone (libtacky#58).
- API freeze clean-up (the user accepted the break, 2026-11-28; no host
  called any of it): the 22 internal schema verbs that only named the Tcl
  behind a front verb are gone from the schema and every binding --
  `chatsync clear_style draft drafts mute pin_message pinned_messages
  set_style style styles unmute unpin_message` (use `chats *`), `disco
  describe` (`disco info`), `mix describe destroy_channel` (`mix info`,
  `mix destroy`), `search gateway_prompt gateway_register
  gateway_registration gateway_translate gateway_unregister resolve`
  (`gateway *`), `storage destroy_store lock_info` (`storage destroy`,
  `storage info`); the Tcl methods behind them are internal (capitalised).
  Dead wire fields gone: `MuxInvite.landing_url` (the service never sends
  it since mux 0.2), `MuxChannelInfo.slow_mode` (always 0, no setting),
  `MuxRoom.mls` (always 0; a channel's `mls` now comes from its
  requirements only, the old `mls` attribute and form field are not
  read). Store migrations 1->5 are kept (lane FR2).
- Workspaces are the user's alone (lane WE; the user, 2026-11-27: "a
  workspace exists only because the user created it"): nothing makes one
  by itself any more. `tags`/`workspaces` `ensure` and `dismiss` are gone
  (and the unreleased `auto` switch with `<auto_workspaces/>` and
  `<back/>`). New `workspaces enabled ?-on B?`: the one Workspaces switch,
  synced beside the tags as `<switch/>`, newest choice winning; never set,
  it reads on while the list has a workspace the user made with a colour
  or a symbol (an older version's own, kept by `migrate` or not, and 0.8's
  tags do not count: an upgrade from 0.8 starts off), else off; off,
  no workspace's notification setting goes into the push mute lists. New
  `workspaces migrate -remove L -keep L`: the workspaces an older version
  made by itself (`auto` room or account) that the host judged untouched
  go, the others become ordinary workspaces; both keys are written
  `<gone/>` (stamped), so an older device neither makes them again nor
  takes a kept one away. Removing such a workspace in any way (`-gone 0`
  too, the sweep) writes its key gone. tags-0.md §3e.
- The people directory (`tackyd directory`) advertises and takes the
  listing namespace's first name `urn:tacky:directory:0` beside
  `https://ns.another.im/directory/0`, so libtacky 1.2.x hosts (the 0.8
  apps) can still list and unlist themselves by iq; since 1.3.0-beta4 it
  refused them. A server's directory built from a libtacky before 1.3
  takes the old name only: rebuild it from this release, as for
  mod_schedule, mod_apush, mod_client_access and apushd.
- MUX voice channels (lane FR2-V, FR review R4-V3): a channel's frame
  encryption is pinned. The strongest `voice#e2ee` a channel was seen
  with (mls > pairwise > none) is kept in the account's store, and a
  later join that would be weaker (above all a service now saying none)
  is refused with groupcall `<Warning>` code `e2ee-downgrade` and
  `pinned`, nothing sent to the channel; it joined in the clear before.
  `groupcall join -allow_downgrade 1` joins anyway on the user's explicit
  choice and pins the weaker mode; a stronger one seen later is the pin.
  The pin goes with the channel's removal, our leave of its room, or the
  room's destruction (mux-voice-0 §9).
- `cover` and `profilestyle` take a picture's type from an allowlist:
  image/png, image/jpeg, image/webp, image/gif. A contact's other type
  (image/svg+xml, which can carry script, or `image/x;anything`) reaches
  the host as "" (it sniffs the bytes), and `publish -type` refuses it
  (errorcode TYPE). Any `image/*` passed before.

- An MLS voice channel whose service refuses our join of its group (the
  rate of external joins, a ban) is a `<Warning>` with code `e2ee-refused`
  and the service's own words as `reason` ("Too many joins; try again in a
  minute"), no longer `no-e2ee` "the voice channel's encryption could not
  be set up" after the 20 s wait (`mls VoiceRefusal`, the channel's last
  refusal until a join goes through).

Added
- A file `file_never_plain` uploads encrypted in a chat without OMEMO
  or MLS now carries a tiny thumbnail: the host's `thumb-png` when it is
  at most 32 px a side and 2 KiB (`thumb_tiny_parts`), inline in a
  sourceless XEP-0385 SIMS with the picture's width and height, the
  name, size and type beside it only as `legacy_file_metadata` allows.
  The aesgcm:// key goes in the clear in that message anyway, so the
  picture tells nobody anything new; never the JPEG thumbnail, the hash
  or a source. Our reader draws it (blurred, the host's choice) until
  the file is fetched; Dino keeps to the body as before.
- `send_file` and `send_album`'s files take `thumb-png`: a second, small
  thumbnail the host made, a `data:image/png` of at most 64 px a side and
  8 KiB. Wherever the share sends a thumbnail (in the clear or inside the
  OMEMO 2 or MLS envelope; never an aesgcm:// share in the clear), its
  XEP-0447 metadata names that PNG first, then the JPEG ones as before:
  Dino 0.5 draws only a PNG `data:` thumbnail, the first it reads
  (interop#66). Our reader draws the largest inline thumbnail of several,
  so the JPEG still wins here.- `roster identify` waits at most 5 s for an address's disco#info (was
  15 s); remote-server-timeout and the 30 s unreachable are unchanged.
- `roster identify -account A -jid J` (new): what an address is before it
  is added as a contact or its link opened (AddressIdentity: kind invalid,
  unreachable, service, room, gateway, user or unknown, with protocol,
  `mux_room`, name), from the domain's and the bare JID's disco#info asked
  through the account's own server, kept ten minutes. `roster add` now
  refuses an address with a space, a resource or an empty localpart,
  sending nothing.
- MUX Megolm channels (`https://ns.another.im/mux-megolm/0`, the MUX
  component's mux-megolm-0.md): a channel whose `requires` names it is a
  Matrix room on the account's own gateway. `MuxChannel` gains `megolm`,
  `matrix_jid`, `matrix_room`, `matrix_alias`; the room's row
  (`matrix_jid?join`) `mux_room`, `mux_channel`, `mux_megolm`. The device
  advertises the feature with Matrix's, joins the room once a MUX room we
  are in lists it (the gateway's invite taken up with no request), leaves
  it with the MUX room, and reads the channel's archive after each join
  through the matrix module's archive path (results from anyone but the
  room's occupants dropped, a replay no second row). A room on another
  gateway is unsupported (`requires` names the feature). New verbs `mux
  megolm_invite`, `megolm_remove`, `megolm_members` (lane MG-LT).
- MUX Megolm channels: a device that never joined the MUX room itself (a
  member's second device) asks the room's own `<permissions/>` when the
  room lists a Megolm channel, once a stream and on a fresh stream, and
  joins the channel's Matrix room when they name it with an affiliation;
  it listed the channel and never joined (lane MG-L2).
- MUX Megolm channels: the creator of a MUX room is its member from the
  create's answer on, and so is a device the room's `<permissions/>` name
  with an affiliation: their Megolm channels' rooms are joined (the
  creator's device kept the mirror's invite as a row and never joined),
  and an invite to the room kept as a row before goes once it is joined
  (lane MG-DV).
- A MUX voice channel outside MLS is end-to-end encrypted when the
  service says `voice#e2ee` `pairwise` (mux-voice-0 §9.1, the service's
  new default): the same LiveKit frame cryptor as an MLS channel, each
  frame key sealed to each participant (an X25519 key pair per call, its
  public half in our `<join/>` and our occupancy item; HKDF-SHA256,
  AES-256-GCM) and relayed by the channel through `<keys/>`, which the
  service cannot read. A newcomer gets our current key, someone who held
  it leaving makes a new one. `<State>` of an encrypted voice call carries
  `keys` (GroupcallKeys: `state`, `missing`, `unknown`, and `sas`,
  `sas_emoji`, `sas_names`: the call's seven-emoji code over every
  participant's public key, the same on every screen unless a key was
  swapped on the way). A `<join/>` answer naming another mode than the
  channel's disco#info (none for pairwise or mls) is refused as a
  downgrade, `<Warning>` code `no-e2ee`; a device without a frame hook is
  refused a pairwise channel the same way, never joined in the clear.
- `muxvoice set_listen -jid C -occupant_id ID -enabled B` (new): "mute
  for me" in a MUX voice channel's call. One participant's sound
  (microphone and their screen's sound) unsubscribed at the SFU for us
  alone; nobody is told, nothing goes on the XMPP wire. Tracks of theirs
  that come later stay off, as do an undeafen and a watch of their
  screen (its video alone). On again, subscribed unless deafened or an
  unwatched screen's. Kept across a full SFU rejoin, cleared when the
  call ends; `GroupcallState.listen_off` lists the occupant ids.
- Profile style (lane AP): a `background` word on `<style/>` (`pattern`,
  `plain`, `image`, `none`; `profilestyle publish -background`, `get`
  answers it; a wallpaper without one reads as `image`, as older
  publishers wrote). New `profilestyle withdraw`: an empty style at
  access open, so contacts drop theirs, then XEP-0060 owner deletes of the
  `#wallpaper` data node and the style node; our copy forgotten. The
  profile style is now only the optional public copy of the account's
  appearance; `access private` is deprecated, still read
  (profile-style-0.md §1, §6, §8 Privacy).
- New `profilestyle <Failed>` (`op` publish or withdraw, `condition`,
  `error`): a refusal of either, beside its `-onerror`; `refresh` with our
  own JID reads back what our node holds (profile-style-0.md §4).
- `bookmarks set_groups` takes a room listed with no bookmark (an MLS
  channel of a MUX room, joined by its group and never bookmarked): its
  groups go to the account's private list, sealed on our own node
  `https://ns.another.im/folders/0` as the pins are, so every device of
  the account has them, and the room's row carries them as `groups` (a
  workspace's `groups` rule takes it). It was refused "no bookmark"; a
  room neither bookmarked nor listed still is (folders-0 section 3; lane
  CG).
- TagFilter `description`: a workspace's one-line description, kept
  through the wire, at most 200 characters.
- Empty workspaces go (tags-0.md §3f): soon after a chat stops being
  one of the list's (its row gone, closed, a room or a MUX room left,
  destroyed, a ban) or an account is removed here, every workspace that
  shows no chat is removed, synced as any removal (an older version's
  own one as deleted, so it does not come back). Kept: Default; one of rules that may take
  a chat yet (a selector, a roster group still there, a room's headings,
  every chat of accounts still here); one that may show chats of an
  account this device cannot read or names chats it has no row for; one
  changed in the last 24 hours that never had a chat. The one in front
  gives way to Default. New `workspaces sweep` (a host's sweep at start)
  and `workspaces <Swept> -removed` (told on the device that removed them
  alone), type WorkspaceGone (lane WC).
- `muc direct_invite` to a MUX room or channel with no password carries a
  single-use token of the room (`mux invite`, scoped to the channel when it
  is one): an invitation made nobody a member, and a private room's channel
  answered the invitee "No such room". The invitation has an id and an
  origin-id; one of ours read back from the archive with none (sent before)
  is ours, no longer an invitation to us notified after a restart.
  `muc accept_invite` of a MUX channel joins its room natively (a refusal
  is `mux <JoinRefused>`, nothing bookmarked), then the channel: an MLS one
  by its group, a plain one by its bookmark (lane MJ).
- Account appearance (lane AP): the account's default chat style is the
  account's own appearance, synced sealed to its own OMEMO devices only.
  Its `color` is the account's accent (the UI tint while the account is in
  focus, its marks among the user's accounts, what is published when the
  user switches publishing on); its `wallpaper` and picture its
  background. New `chats set_style -publish 0|1` on the default only: the
  host's "Publish appearance" switch, a synced flag, off by default;
  libtacky publishes nothing because of it. New `chats set_style -look
  theirs|default|own|""` on a chat only (`theirs` refused on a room or a
  room's private chat): which look the chat takes; an entry holding only
  a look is kept, synced and counted. `ChatStyle` carries `publish` and
  `look` (chatstyle-0.md §3, the host's rule when `look` is absent).

Fixed
- A reply whose words open with a quote of where the answered message
  begins no longer shows that quote under its banner: the sender left it
  unmarked (no XEP-0428), or put it in a second time after the quote it
  marked. `reply::echo_len` measures it (the `>` lines, one level off,
  white space collapsed, cut short or re-wrapped or nested), the message
  and a correction carrying `<reply/>` lose it, its span joins the
  stripped ranges so mentions still land, and `reply_fallback` is set. A
  quote of anything else stays the sender's words.
- A room whose missed lines are many (2000 in the rig) comes back whole
  at catch-up: `<Confirmed>` carries the server's id and is told again
  when the room's reflection fills it in after the stream-management ack.
- The WebRTC media backend builds for Windows again (MinGW): the test
  tone of its null audio device no longer uses `M_PI`.
- A device of the account whose seal key's PEP event never reached this
  one (a loaded server) is sealed to all the same: an own device trusted
  here, its OMEMO identity in, whose key is missing has the keys node
  https://ns.another.im/drafts-keys/0 read again 5 s later, and 15 s and
  45 s after that while it is still missing (at most three reads a
  connection), and every synced item goes up sealed to it then. Before,
  nothing this device synced (a workspace, pins, drafts) reached that
  device until its next sign-in (pte_seal.tcl AskMissingKeys; the rig's
  test_tags.tcl failure of 2026-11-28).- Drafts for a new own device: when a device of ours becomes a recipient
  (trusted, or taken by blind trust), only each chat's current draft here
  is sealed again for it, once per device. A draft cleared here whose
  retraction never reached the server is not brought back, a newer draft
  here goes up in place of the node's older one, and a newer edit or a
  clear that crossed the copy on the server is put right once it is up
  (`chatsync ResealDraft`, the new `current` hook of `pte_seal
  resealable`). A device whose drafts, mute list or pins on the server
  are sealed to other devices only reads those nodes again after 10 s,
  30 s, 2 and 10 min, as the synced lists do, so a fresh login reads the
  drafts written before it even when the copy's event is missed.
- Calls: a call from a contact added while this device was off the stream
  (the roster changed on the server meanwhile) rings when the device comes
  back during the ring, or is logged missed after it, with
  `messages_from_strangers`/`calls_from_strangers` at 0. The catch-up's
  first archive page came before the session's roster fetch answered,
  and the propose was judged on the roster as stored, a stranger's: it
  was dropped as `<Blocked>`, rang nowhere and logged nothing. A propose
  the stored roster would turn away now waits for the fetch (at most
  5 s), and the JMI messages after it wait behind it.
- An OpenPGP (XEP-0374) message no longer fails to go about one time in
  128: a padding length drawn as 0 asked tacky::crypto::random for no
  bytes, an error (tacky::xmpp::chatmail::ox Rpad; seen as an intermittent
  test_ox374.tcl failure of the full unit run).
- A guest (anonymous account) starts where the build's sqlite3 has no
  SQLCipher codec -- the web build's worker: its throwaway store, and the
  call tier's, open unkeyed there (`tacky_throwaway_key`,
  `tacky::core::storage::CodecPresent`) instead of being refused, so no
  guest could join from a browser (anotherim-js#172). With the codec they
  are keyed with 32 random bytes as before; an account's own store is
  never opened unkeyed this way.
- Room lines are gated as a room's private messages are (FX's leftover of
  interop #52): a groupchat line (`message send`, a retry, a correction)
  to a room whose join is out waits for the room's self-presence and goes
  once then, or fails not-in-room with the room's refusal; a room that is
  bookmarked but not joined is joined first (never created). The old
  session's line a fresh stream held for an autojoin room's rejoin (muc
  HeldSends) goes the same way: failed with the refusal when the rejoin is
  refused, never written to the room unjoined when the 30 s hold lapses,
  and one write per id when it is retried meanwhile; a line queued while
  no stream was up is held for the rejoin as a private message is (sm.tcl
  HoldRoomPms), not written ahead of it. Like a private message, a line
  to a room that is bookmarked but not joined now makes a join of it
  first. A room we are in, one neither joined nor bookmarked here, a
  MUC/Sub subscription and a MUX room or channel the muc module has no
  join of (mux joins natively; an MLS channel has no XEP-0045 face) are
  written to as before.
- MUX and MLS channels (interop #57): a MUX service's own
  headlines are no stranger's: the new room's space node, published before
  `<created/>` answers our `mux create`, and a voice channel's
  `#participants` retraction after we left its call were dropped as a
  stranger's and told as message `<Blocked>`, so a host listed a stranger
  row for the room (mux ServiceTraffic: a room or channel we know, a room
  of a service we are in a room of, or of one whose answer to our create is
  out). A reply quoting a room row of ours stored with no nick (a MUX
  channel's line sent before the session's native join said our nick)
  names us by our bare JID (`reply_author_jid`), another's such row by the
  reply's `to=`; it named the channel. The `mls_channel` notices `enabled`
  and `disabled` carry `nick` (the participant list's nick for the occupant
  `by` names, the list read again when it does not name it yet) and `own`
  (true when we did it). An MLS channel whose gate holds our sends for a
  member's device that member's device list as held here does not name (a
  member who is no contact, only the device's bundle fetched) has that list
  read, so the device is active and offered for a trust decision; and
  `omemo set_blind_trust` judges every MLS channel's gate again (it stayed
  `ready` with `untrusted` devices until the next commit). mucsub learns
  the subscription of a MUX room of another server it knows from an event
  of it, asking that service, as it does for our own domain's services.
- MUX voice channels (lane IS-E, interop #57): in an MLS voice channel
  a member's frame key that arrives after our device joined the voice
  channel's group but before our `<join/>` is answered is kept and set at
  the JoinResponse. It was dropped as a key for a call we are not in, and
  since nobody sends it again that member stayed missing for the whole
  call (the host's "Waiting for keys", the other side encrypted).
  And a device that leaves a voice call and joins it again takes its old
  leaf's place under the same credential and signature key, so the leaves
  read the same before and after its external commit: the members took it
  for no change and sent it no key, and it stayed at "Waiting for keys"
  after every rejoin. An external commit is now always one added for the
  voice keys (mlschannel GroupChanged).
- MUX voice channels (lane IS-E, interop #57): `muxvoice set_deafen`
  mutes too, as mux-voice-0's `<self-mute/><self-deaf/>` has it: the
  microphone goes off with the deafen in the same `<state/>`, and the
  undeafen puts it back as it was (left muted when it was muted before or
  a moderator holds it). It sent `<self-deaf/>` alone and left the
  microphone open. A `<moved/>` that arrives up to `MOVED_GRACE_MS` (5 s)
  after the SFU ended our call there (LiveKit's removal can overtake the
  service's headline) is still followed; it was dropped.
- MUX voice channels (lane IS-E, FX leftovers in livekit.tcl): a
  subscribed track whose LiveKit source the SFU has not named yet waits
  for the ParticipantUpdate (HOLD_MS at most, then played as before), so a
  shared screen that comes first is no longer filed as a camera (no
  `<StreamWatch>`) and its sound no longer plays unwatched as a
  microphone; a track reported again while held is held once, and an
  audio track already playing for that participant is not attached again.
- Matrix: a gateway that answers `<encryption/>` (or `<room-info/>`) with
  an empty result is taken as naming no room: `set_encrypted` says
  `<DecryptFailed>` -reason check and a new DM's first message fails,
  instead of a Tcl error in TakeRoomInfo (`key "attrs" not known`) that
  left the message pending. An empty answer to the device's `<device/>`
  registration is one naming no user id: the device stays unregistered,
  logged, instead of the same error.
- The "Publish appearance" flag (`chats set_style -publish`) is its own
  sealed synced item, `https://ns.another.im/style-publish/0`
  (docs/protocol/style-publish-0.md), with its own stamp: the newest
  explicit flip wins. It was a field of the whole chat styles list, so a
  device that was offline could turn it back with an unrelated styles
  edit on reconnect (finding R15-4; lane FR2-J). The styles list no
  longer carries `publish`; a dev build's `publish='1'` there, or in the
  store, is read once as the flag while no flag of its own is kept, with
  a stamp older than any explicit flip. `clear_style` of the default
  leaves the flag. The API is unchanged (`ChatStyle.publish` on the
  default, `chats <ChatStyles>` when another device's flag moves it).
- MatrixRTC calls and MUX voice channels (lane FR2-V): a camera, shared
  screen or screen sound added to an encrypted call under way whose frame
  transform is refused now stays out alone, never announced or offered,
  with groupcall `<Warning>` code `e2ee-track` and `track`, and the call
  goes on encrypted; it failed the whole call since 1.3.0-rc6. A
  backend that keeps its tracks (the native ones) has the refused sender
  turned off and held back: no later offer of that publisher is made (a
  later camera or screen is refused in words). The microphone and the
  camera at the join still fail the call closed (no-e2ee).
- Matrix (lane MG-DV): a room's member list follows a Matrix user's join
  or leave at once (a MUC presence asks the room's `<room-info/>` again,
  once for a burst), with `<Members>`; it changed only at our next send.
  A synced sealed list whose item is sealed to other devices of ours only
  fetches the node again after 10 s, 30 s, 2 and 10 min (once each a
  connection), so the copy another device seals again for this one is
  read even when its PEP event is missed: a second device linked to the
  first stayed without the Matrix cross-signing seeds and was never
  cross-signed.
- A workspace of one MUX room alone (its lobby or channels, an address
  pattern hitting that room, no category rules) set to Off or Mentions
  now applies that setting to every channel of the room in the push
  mute lists, as the app's own notices already did; channels the
  workspace held only through the room kept ringing by push.
- A workspace's Muted rule no longer takes a chat whose timed mute has
  run out while its row was not built again yet; the app already read
  the row that way.
- An encrypted SFU call (MatrixRTC, a MUX voice channel with mls or
  pairwise frame E2EE) whose frame transform or cryptor will not take on
  our publisher, the subscriber, or a camera or screen added later fails
  with `<Warning>` `-code no-e2ee` before that sender is offered or
  announced to the SFU; it went on, and the microphone, camera or screen
  went to the SFU in the clear while the call said it was encrypted. Each
  pc of such a call is created `-e2ee 1` (tacky::media createPeer), which
  the page's `<MediaOpen>` and the host's `createPeer` now carry as
  `e2ee`, so a page or app can fail a pc whose frame hook never came
  instead of taking it for a clear one.
- webrtc backend: closing a pc stops its senders before it lets go of the
  frame transform; frames encoded between the two left unencrypted.
- MUX voice frame keys: a member added to an MLS voice channel while our
  new key after a removal waits its second gets that new key, not only
  the one we were about to drop, so it hears us after the switch; a
  pairwise key made while the XMPP stream is down is no longer counted as
  sent, and goes out at the next sync once the stream is back; a key the
  voice channel's MLS group could not take (not ready, rejoining) is sent
  once the group is ready again; a rotation's delayed switch that outlives
  a full rejoin no longer moves the new session to a key it never made.
  Each left the others unable to decrypt us until the next membership
  change.
- LiveKit calls (MatrixRTC, MUX voice): a request made while the SFU's
  connection is being resumed (unmute, deafen's subscriptions, a track's
  settings, a candidate) goes out on the resumed connection; the resume
  dropped it, so an unmute pressed during a network hiccup left the
  microphone muted at the SFU while the app showed it on. The socket a
  resume leaves (a ping timeout, a failed pc, the SFU's RESUME) is closed
  instead of left open until the server dropped it.
- MatrixRTC: a ring answered on another device of ours stops ringing here
  and its row reads `elsewhere`; it rang to its end and was filed missed.
  A ring rings two minutes at most, whatever lifetime it claims; a
  membership's `created_ts` and `expires` are bounded by its event's own
  time (no earlier than four hours before it, no life past four hours
  after it) and a generation B membership's stickiness by an hour, so a
  member's figures no longer make it the oldest (whose focus is chosen)
  or a member for ever. Old generation B events are dropped (1024 kept
  per chat at most), and a call key sent again before our join is held
  once.
- tacky-livekit: an SFU description's track map decodes in O(n log n);
  one with many entries froze the event loop (quadratic).
- `profilestyle withdraw` never widens a node: a private style is withdrawn
  by the two owner deletes alone, and a public (or unknown) one is emptied
  by a publish without publish-options, so the node keeps its access
  model. It published the empty style asking `open`, and on a whitelist
  node the precondition recovery reconfigured the node to open first,
  showing the old private item to anyone (and leaving the node open when
  the stream dropped in between).
- `profilestyle publish` taking the wallpaper away (`-wallpaper ""`, the
  background set to pattern, plain or none) deletes the wallpaper's data
  node after the style; the last picture stayed readable there at access
  open until the switch went off.
- Our own nick in `muc join`, and a nick at the MUC service (a joiner's,
  a nick change, an occupant the backend names), is held to PRECIS once
  what stringprep maps to nothing (RFC 3454 B.1: U+FE0F, U+200D, U+200C,
  U+00AD, U+FE00-FE0F, ...) is taken out, as the servers' resourceprep
  does: "Anna ❤️" and ZWJ emoji nicks join again as in 1.2 (they answered
  "Invalid nickname" / jid-malformed); the nick goes and is kept as typed.
  Anything else PRECIS refuses still is. A room's refusal of our join
  sent from the nick as the server prepared it (VS16/ZWJ taken out: Prosody
  and ejabberd refuse emoji newer than Unicode 3.2, "Nickname must pass
  strict validation") fails the join; it was dropped as another nick's and
  the join waited out its timeout (lane FR-PLT).
- MLS (mls/0 rooms): a member list read in part -- one of the room's
  owner, admin and member lists refused or unanswered, or all three --
  takes nobody out of the group for missing from it, and draws no
  "not a member" notice; the next lookup reads the lists again. A speak
  whose owner/admin list a member may not read removed the owner's
  devices (lane FR-PLT).
- MLS: a message of ours that waited for the room's group and then does
  not seal fails (`encrypt`); it stayed `pending` (lane FR-PLT).
- MLS channels: the daily self-update (an empty commit, PCS) comes while
  connected too, looked at hourly; it came only with a new session, so a
  device kept connected or resumed never rotated its leaf. It waits while
  the channel's archive is walked or a commit of ours is out, and counts
  from the join's fresh leaf (a join no longer brings an extra commit at
  the next session). The module's one-off timers and per-room entries go
  with it (lane FR-PLT).
- History relay among MLS channel members: an answer fills only the
  message it was asked for under the sender that message came from here
  (its occupant id, else its nick, kept now with an unreadable message:
  `chat_unreadable_msg` gains `from_resource` and `occupant_id` in place);
  one naming another sender is dropped. A member's device could put words
  in another member's mouth (lane FR-PLT).
- A correction or a caption in the clear no longer rewrites an MLS row
  (`mls` joins omemo, matrix and openpgp there): one whose row named no
  sender fingerprint was applied, the padlock kept (lane FR-PLT).
- A room message that marks no mention and says "@ann.bee", "@Ann-Marie"
  or "@Ann Bee" with that occupant present no longer mentions "ann": the
  longest present nick at an "@" is the one addressed ("@ann, hi" still
  mentions ann). It alerted (and pushed, mentions-only rooms) for a message
  to someone else (lane FR-PLT).
- The XEP-0490 node's fetch answered with any error but a timeout
  (forbidden, a server fault) counts as "the node names no chat": a fresh
  device's catch-up seeds its read points from our own messages, as on
  item-not-found; every chat showed its whole history unread (lane FR-PLT).
- MUC service: a second session of an occupant that asks another nick is
  seated under the occupant's nick with 210; it took the new nick unseen
  by the others, sent under two nicks, and left the old one bound after
  both sessions were gone (lane FR-PLT).
- OpenPGP (XEP-0373/0374): our public-keys list keeps the keys other
  clients of the account put there (Gajim's, Profanity's) and is written
  again only when ours is missing from it, beside theirs; a list whose
  newest key was another client's was replaced with ours alone, and two
  clients could republish against each other. A peer's every announced
  key is read (at most 8): a message signed by any of them is signed by
  that peer, and `ox send` encrypts to all of them (lane FR-PLT).
- A private message the old session wrote to an autojoin room, held by a
  fresh session for the rejoin, fails `not-in-room` with the room's words
  when the room refuses that rejoin (members-only meanwhile:
  registration-required) or never answers it; it stayed `pending` with no
  `<Status>`. It leaves the hold then, and a send of the same id made again
  (`message retry`) takes the held copy's place: the PM was written twice
  at the next 110. A hold that lapses (HeldSendMs) before the room has us
  sends a PM through the gate, never to the room unjoined (interop #52
  after 1.3.0-rc6, scenario 0045-3 step 7a; lane FX-E).
- MLS: the archive's copy of a marker (hello, rejoin, leave) or commit is
  weighed on this device's clock, the archive's stamp less the server's
  XEP-0202 offset: with the device's clock more than two minutes behind
  the server's, the archive's copy of a hello said just after its add,
  read at a later catch-up, took the member out and added it again
  (interop #39 section 14; lane FX-E).
- Our own message from another device of ours that came with no id -- a
  sent carbon with an origin-id alone, an archive id alone, or none -- is
  ours (`is_outgoing` 1, never unread), as the archive's copy of one is
  since lane MJ: it was filed as come to us, counted unread and alerted as
  `notify <Notify>` with our own words the moment it was sent (lane PN).
- The browser build's frame transform (`tacky_wasm_frame_transform`) runs
  a frame only under a transform context still held (`cryptor transform`
  gave it, `cryptor release` has not taken it back) and only the cryptor's
  own transform function; anything else is dropped. A frame the page
  queued before a call left could reach it after the context was released
  and read the cryptor's freed memory (lane FX-D).
- A direct invitation of ours (`muc direct_invite`) that bounces -- from the
  invitee, or from the invitee's server when it cannot be reached over s2s
  (remote-server-timeout) -- is `muc <InviteFailed>` as a room's refusal of
  a mediated one is; it was dropped unseen, and the inviter never learnt
  that a friend on another server got nothing (lane FX-C, the MUX s2s
  suite's outage case).
- An MLS channel this device is a member of keeps its chat-list row when
  any event re-says that one row (`chatlist <Item>`, never `<Remove>`):
  the single-row path missed the MLS channels `chatlist get` lists, so the
  maker of a new channel (no bookmark, no history yet) lost its row at once
  and the app could not open it until a restart read the whole list again
  (lane FX-B).
- `mls <ChannelStatus>` is said when a commit moves an MLS channel's epoch
  or devices while it stays `ready` (another device joined or left): a
  host kept the old epoch and devices count, its sheet one device short,
  until it asked again or restarted (lane FX-B).
- Encrypted SFU calls (MUX voice `pairwise`/`mls`, MatrixRTC) on the native
  webrtc backend: our audio was never sent (each frame was dropped as an
  unknown codec: LiveKit's RED, or a frame naming no MIME type; an audio
  frame the cryptor does not name is now Opus, a video one is still
  dropped), and the track goes without RED (`disable_red`), which an
  encrypted payload does not survive at the SFU. The subscriber pc goes
  through the frame transform before its first track (`e2ee attach`), so a
  page's receivers decrypt from the first frame. Leaving closes the pcs
  before their frame hooks are cleared, so no frame on its way out leaves
  in the clear. `TACKY_MEDIA_WEBRTC_TONE_AUDIO=HZ` (a test rig's: a tone
  instead of the microphone, logged as a warning) (lanes CE, FX-A).
- A subscription request from a room or channel of ours (a MUX room's or
  channel's JID the account learnt, a room we are in, joining or subscribed
  to) is never a contact request: no `subscription_request` notice, and
  roster <Subscribe> says `preauth` 1, `reason` `room`; a MUX one is approved
  unasked, which ends the server's pending request repeated at every sign-in
  (lane SR).
- Workspaces no longer vanish between devices (lane WD; the user,
  2026-11-27: "in beta12 workspaces are disappearing too"). The sweep of
  empty workspaces takes a chat named by hand for gone only once this
  session saw it go: a room bookmarked here but joined on another device
  alone (a row here never one of the list's) kept its workspace less than
  a day. An auto workspace removed (a host's sweep of the untouched ones,
  the empty sweep) is written as gone, stamped, so a version before
  1.3.0-rc7 does not make it again at each start for this one to take
  away again.

## 1.3.0-rc6 — 2026-11-27

The 1.3 line's sixth release candidate: an encrypted file's upload slot
no longer names the file, no WebP thumbnails on the wire, the account's
own label in its chat style, MLS rooms after interop #39 (a device added
back at its next hello, corrections stay sealed), a MUX MLS channel
joined by its group instead of a nick refusal, a room's private
message after rc5 (interop #52), and the interop leftovers of #34 and
#40.

Host-visible
- The upload slot of an encrypted file for an OMEMO chat or an MLS room
  no longer names the file (since 1.2.14 it named it on purpose; interop
  #39 section 11): 16 random hex digits. Under OMEMO 2 alone or MLS also
  no extension and application/octet-stream, the name, type and size
  going only inside the envelope. When a device reads the message under
  OMEMO 0.3, which seals the body alone, the random name keeps the file's
  extension and the slot its type (`3f9a….jpg`, image/jpeg), so
  Conversations and Gajim still preview a picture: the server learns its
  kind, never its name. The sticker fallback follows the same rules.
  `message upload_slot` answers the type the PUT states as
  `content_type`; a host that PUTs itself must use it. `file upload`
  takes `-hide` (`1`, `name`, `0`; unset `1`). A plain file's slot is
  unchanged, and so is one encrypted only by `file_never_plain` in a
  chat with neither, whose message goes in the clear with the url its
  only name.
- A thumbnail sent to others is never WebP (Dino refuses one, interop
  #34 M32): a WebP thumbnail goes as none. `file set_thumbnail`
  defaults to image/jpeg.
- `muc join` of a MUX MLS channel (a bookmark's autojoin, a host's Join
  on its row) joins its group (`mls channel_join`) instead of failing
  with muc <Error> not-acceptable, which hosts read as a nick the room
  refused ("change your nickname"); nothing was sent. A join presence
  the service refuses with a `<requires/>` naming only MLS (a device
  that did not know the channel yet) goes the same way. One needing a
  feature this client lacks fails feature-not-implemented.

Added
- `chats set_style -label L` on the account's default (chatstyle-0
  `label`): the account's name among the user's accounts, beside its
  `color`, synced sealed to the account's devices and never published;
  one line, at most 64 characters, refused on a chat.

Fixed
- MLS rooms (interop #39, 2026-11-26): a device that said `leave`, or
  that another member took out, and turned MLS on again within two
  minutes of the commit that first added it was not added back (its hello
  was taken for a welcome on the way) and made a group of its own; its
  hello is now acted on at once (mls-11). A hello or a marker the room's
  archive hands over again later (a page of history read back) is weighed
  by its own time: one said just after the commit that added its device
  is still its welcome on the way, one said before a commit applied since
  is answered; and the first hello a device says after the add is taken
  for its welcome on the way however late it arrives (a server that held
  it back), a second one counts. So a working member is no longer taken
  out and added again after an idle while (section 11, the app as
  committer). A device that holds a stale group (it said `rejoin`, or a welcome is being looked at)
  keeps what its group cannot open for the welcome on its way, as a
  device with no group does, instead of storing it unreadable (mls-11's
  fA). A pending commit is written only once the room is joined (at its
  self-presence after a restart), so the room no longer bounces it and
  the welcome no longer comes a whole resend wait late (section 10's
  leftover). What was kept for a welcome is kept again after a restart
  when the archive hands it over, and every message counted unread says
  why in the log. mls-0 §3.3, §3.5, §3.7 and §5 (a welcome more than 60 s
  late leaves what was kept for it unreadable, mls-10) say so.
- MLS beside a room (mls/0): our own correction of a message in a room
  MLS seals leaves the row marked `encryption` `mls`; it was stamped
  empty, so a host drew the corrected line as not encrypted (interop #39
  section 11). A correction that waited for the group and went in the
  clear after `mls disable` loses the mark, as a message does.
- A room's private message (interop #52, what still went wrong on
  1.3.0-rc5): one written while the stream was down, or into a link that
  died, waits on a fresh session for the room's rejoin instead of going
  first and being refused (the session holds it with the room's
  messages); a room's refusal is matched to the row by our own id, so
  Prosody's (no muc#user <x/>) and one that comes while the room is being
  joined again fail the row instead of leaving it sent, and an ack or the
  archive's copy after it does not make it sent; a PM to a room the client
  joined and left this process joins it again under the old nick; to a
  room it has nothing of, the JID's disco#info is asked and a room fails
  the row `not-in-room` before anything is written; `muc pm` sends as
  `message send` does (an id, a row, the gate, a refusal on the row); a
  room/nick JID whose bare JID is no roster contact is no OMEMO chat (it
  failed "no devices on ...'s device lists").
- A room's private message sent just as a fresh session comes up
  (interop #52, comment 3512): the account's <State> connected reaches
  the host before the modules hear <Ready>, and a send made on it found
  the room still marked joined by the session gone and went ahead of the
  rejoin. A PM asked for in that gap now waits until the stream has said
  whether it resumed, then goes through the room gate as any other.
- Retry on a failed message: a copy of it that the archive (or a carbon)
  hands back stamped before the Retry is of the attempt that failed and
  no longer marks the retried row sent. ejabberd and Prosody both keep a
  room's refused private message in the sender's archive, so after a
  fresh session the catch-up "confirmed" a retried PM that was never
  written again.
- Interop leftovers (#34, #40): our other device's correction of a
  message not ours is dropped instead of stored as our own line; a room
  message's `readers` leave out its author; an SM `<a/>` at or below the
  last count is no answer and does not keep the link alive (the `<r/>`
  is asked again once); the `log` component works before the store's
  unlock; in a room keeping no archive our read marker names the message
  by its origin-id and occupants' markers are matched by it; every MLS
  unreadable path writes a debug line.

## 1.3.0-rc5 — 2026-11-26

The 1.3 line's fifth release candidate: one Default workspace named
Chats and a workspace's appearance, profile styles, a quiet
notification level, a room's groups written and told to its gateway,
MLS rooms with files always encrypted and nothing scheduled, a room's
private message sent from inside the room (interop #52), and change
password after a reconnect.

Host-visible
- A workspace's appearance (tags-0.md §3d): `workspaces set` takes
  `theme` (`auto`, `light`, `dark`), `accent` (`#rrggbb`), `shape`
  (`round`, `rounded`, `square`) and `wallpaper` (`pattern`, `plain`,
  `none`, or `image` and an aesgcm:// URL on the personal storage) in the
  filter, kept canonical and synced with the list; none is a criterion.
- Profile styles (`https://ns.another.im/profile-style/0`,
  docs/protocol/profile-style-0.md): module `profilestyle` with `publish`,
  `clear`, `get`, `wallpaper`, `refresh`, `visible`, `invisible` and
  `<Update>`, types `ProfileStyle` and `ProfileWallpaper`: a wallpaper (at
  most 128 KiB) and an accent on the profile, for everyone or only the
  account's own devices.
- `chats set_style` without `jid` (the account's default) takes `color`,
  and `ChatStyle` carries it: the account's colour among the user's
  accounts, synced sealed to its devices, never published; refused on a
  chat.
- Workspaces: one Default workspace, every chat of every account. The
  first `workspaces` verb on an installation makes it (the same id on
  every device), first among the user's workspaces and in front where
  `all` was; from then on `workspaces remove` refuses the last workspace,
  and a list left empty otherwise gets Default back. It syncs as any
  workspace; a rename or a removal on any device wins over a Default
  another device makes. It is named Chats (a host may draw the name in
  the user's language until the user renames it); one made by a
  development build under the name Default, never renamed, reads as
  Chats. An older version shows it as a workspace named Chats
  (docs/protocol/tags-0.md §3c).
- A room's groups written (https://ns.another.im/folders/0, docs/protocol/
  folders-0.md): `bookmarks set_groups` puts a room in groups as `roster
  item -groups` puts a contact, as <folders/> in its XEP-0402 bookmark,
  which `bookmarks get` and the room's row already read. A gateway's
  contact or room whose groups the user changes is told to its gateway
  when the gateway announces the namespace, so the folders on the other
  network follow (tackygram: Telegram's folders).
- MLS beside a room (mls/0): our own message to a room MLS seals is
  stored with `encryption` `mls`, as the others' are, where it was
  empty; one that waited for the group and went in the clear after
  `mls disable` loses the mark, with a message `<Status>` saying
  `encryption` "".
- The `sm` module's events, `<Ack>` and `<Refused>`, no longer reach
  the host: they were the modules' own (the schema said so), carried our
  outgoing stanzas, redacted, one event per acknowledged stanza batch,
  and no known host read them. A message's delivery is its `<Status>`
  and `<Confirmed>`, as before. The modules hear them on the client's
  bus (conn `-onacked`, `-onrefused`), with the stanzas as sent and no
  redaction.
- MLS rooms (mls/0) and MUX channels (mls/1): `message upload_encrypt`
  and `upload_slot`'s `encrypt` say 1 there whatever `file_never_plain`
  says, and our own file's row in a room says `mls` from the start.
- A quiet level (libtacky#57): `notify set -quiet 1` on a chat that is
  not muted keeps every message told of with no sound, a mention still
  ringing; `notify get`, `<Settings>` and ChatEntry carry `quiet`, a
  `<Notify>` of such a chat that does not mention us says `-quiet 1`. A
  mute ends it, a room's timed mute over it goes back to it (`back`
  `quiet`). Synced over the mute list (`quiet` on every chat not muted,
  mute-0.md) and pushed through a third apush list, `apushQuiet`.
- A room's folders (libtacky#56): `bookmarks get` answers `groups`, the
  folders a gateway wrote into the room's bookmark
  (https://ns.another.im/folders/0, docs/protocol/folders-0.md), and the
  room's ChatEntry carries them, so a workspace's `groups` takes rooms.

- `schedule`: a room or MUX channel MLS seals cannot be scheduled
  (`schedule supported` reason `mls`, a send with `at` refused
  {SCHEDULE MLS}, `edit` and `send_now` refused there), and a new
  notice type, `schedule_cancelled` (`count`, `reason` `mls`).

Fixed
- A room's private message from a device that was not in the room (only
  following it over MUC/Sub, or out of it since a reconnect that was not
  resumed) was refused by the room ("You are not allowed to send private
  messages": ejabberd checks the sending resource's role) while another
  device of the account sent fine (interop #52). The message now waits
  until this client is in the room: a join already out, else one started
  for it (the bookmark's nick and password, else the subscription's; a
  room that is gone is not created); a message the previous session left
  unsent waits for the room as its groupchat does. A refused join, or a
  refusal of the message as from outside the room, fails the row with the
  new fail_reason `not-in-room`; a refusal while in the room asks the room
  whether it still has us (XEP-0410).
- A message scheduled into a room or MUX channel MLS seals went out in
  the clear at its time: the server's scheduler sends what it was handed,
  outside the group. Such a send is now refused, as in a secret chat;
  what waits for a scheduler there when MLS comes on (at its status, a
  sign-in's list, a submit about to go, another device's item) is
  cancelled at the scheduler or dropped before it reaches one, and the
  chat says how many in a notice. mls-0 §5's limitation is gone.
- `account change_password` after a reconnect or a restart (#59): the
  account then signs in with its FAST token, and ejabberd takes a
  password change only on a stream signed in with the password (and a
  resumed stream keeps the first sign-in's mechanism), so the change
  failed with its "Account must me authenticated with current password".
  A change refused not-allowed now goes once more over a short stream of
  its own signed in with the current password (`old_password`, else the
  stored one): no FAST token, no stream management, closed at the
  answer, the account's stream untouched. A wrong current password fails
  as "The current password is not correct".
- Our nick in a room message's text no longer counts as a mention
  wherever it stands (issue #55: "Privet, Max", or a link with the nick
  in it, rang a mentions-only room). With no mention marked, the nick
  counts only where it addresses us: `@nick`, or opening the message
  before a colon or comma ("Max: ...", what Conversations and Gajim put
  in when one taps a name), never inside a link; a message that marks
  its mentions (XEP-0372 or XEP-0513) has said whom it names, and our
  nick in its text counts not at all.
- Files sent into a room or a MUX channel MLS seals went up as the chat's
  other settings said -- in the clear with `file_never_plain` off -- and
  their share as a chat without encryption sends it, with no thumbnail.
  Such a file is now always uploaded encrypted (XEP-0454) and its share
  goes as inside an OMEMO 2 envelope: the aesgcm:// body, the XEP-0447
  share with its XEP-0448 key and the thumbnail's bytes, no OOB, all of
  it inside the MLS envelope; nothing of the url, the key, the hash or
  the picture beside the ciphertext. Albums go one sealed message per
  file; an encrypted file forwarded in keeps its key inside and is not
  uploaded again; voice messages, retries and `upload_file` alike. A
  file that waited for the group and goes in the clear after `mls
  disable` drops its share and thumbnail, as `file_never_plain` sends
  one.
- MLS beside a room (mls/0): a device a member's commit adds no longer
  loses what the room relays before it has taken its welcome (interop #39
  section 8: the message the committer sends with the welcome, and a
  device added while away finding the commit and the messages after it in
  the room's archive before its welcome). While a welcome may be on its
  way (a commit of the room seen in the last minute, or a welcome waiting
  or being looked over) such a message is kept -- live: not shown; from
  the archive: a sealed placeholder row -- at most a minute and 256 at
  once, and read once the welcome is taken; one of an epoch before the
  welcome's is counted for the history relay (it cannot be read, by
  design), and when no welcome is taken in time it is the sender's line
  marked unreadable, as before.

Performance
- A `tacky::type` instance no longer has its constructor's body compiled
  again for each instance: the prelude's `namespace path` made Tcl
  recompile the body it ran in, so every client module, store and other
  type instance paid a full compile of its constructor. The body is now a
  private method (`<tacky-ctor>`) the constructor calls with the same
  arguments; a wrong call is refused in the same words.
- A transient store (the tests' stores, a session with no config dir)
  starts as a page copy of an empty store migrated once per process in
  memory, rather than running the schema again: same contents, a
  fraction of the work.

Tcl
- `tacky::clock` (package `tacky::core::clock`): the process's clock,
  with Tcl's words (`milliseconds`, `microseconds`, `seconds`, `after`
  with `idle` and `cancel`), which a suite can stop (`freeze`), move on
  with its timers run in order (`advance`), set wrong (`shift`) and give
  back (`thaw`). The message module, its store, and the client's and a
  component entity's `after` and `cancel` read the time and set their
  timers through it; on real time it maps straight onto `clock` and
  `after`. The message suite's offline and resume window tests now run a
  replay on a frozen clock instead of editing the module's variables.
- `mls` and `historyrelay` read the time and set their timers through
  `tacky::clock` as well; `mls SetClock` and the `historyrelay` type's
  `Skew`, each module's own test clock, are gone (the suites freeze and
  shift `tacky::clock` instead).
- The rest of the library reads the time and sets its timers through
  `tacky::clock` too (the session, `tacky::http`, the component,
  `mucservice`, `directory`, the stores and every client module), and
  `make check-api` refuses a `clock milliseconds`, `microseconds`,
  `seconds` or a timer of Tcl's `after` under `tacky/` outside
  `tacky/core/clock.tcl`. `tacky::clock after info` and `after cancel`
  of a script know the timers of a frozen clock as Tcl's do.
- The suites keep virtual time by `tacky::clock` alone: mock_stream's
  virtual mode freezes it and reads the session's monotonic and wall
  clocks from it (`mockstream::jump` moves it without running anything),
  and sm_fuzz, muc_fuzz and test_omemo_devices no longer rename Tcl's
  `after` and `clock`.

## 1.3.0-rc4 — 2026-11-24

The 1.3 line's fourth release candidate: MUX default subscriptions and
a workspace's category rules, room membership notices named (MUX joins
and leaves too), offline room members named again, and the performance
fixes of PR #54.

Host-visible
- MUX default subscriptions (the service's mux-0 §8.2): `mux
  default_subscriptions -room R` and `mux set_default_subscriptions -room R
  -rules {{hat URI ?category C? level L} ..} ?-version V?` read and replace a
  room's ordered rules (type MuxDefaultSubscriptions, MuxDefaultRule);
  `mux subscriptions -room R` lists ours; every MuxSubscription (join,
  set_subscription, subscriptions) carries `origin` (explicit: ours;
  default: the service's) and, for a rule's default, the rule's `hat`;
  `set_subscription -level default` hands a channel back to the rules; a
  headline `<subscriptions/>` from a room we know as MUX is
  `mux <SubscriptionsChanged> -room R -subscriptions {..}`.
- A MUX room's joins, leaves and nick changes are membership notices
  (`muc_membership` joined, left, renamed), as a members-only room's are:
  the service's bodiless `<event xmlns='https://ns.another.im/mux/0'/>`
  message from the member's occupant JID, live, on MUC/Sub's system node
  or from the lobby's archive, one row by its stanza-id. Only in a room
  known as MUX, only from an occupant JID, never beside a body (a
  member's message carrying the element stays a message), never ours.
  The XEP-0045 face of a MUX room no longer adds its own. A nick change
  reads by the nicks ("carol is now Caz") in every room.
- A room's membership notice (`muc_membership`) carries `name`, what to
  call the person as `muc people` names the absent (the roster's name,
  else the room nick, else their XEP-0172 or vCard name), and its English
  `body` uses it: an invitee given membership read "bob@example.com
  joined" where the roster names them Bob.
- A workspace's category rules (TagFilter `room_categories`, type
  TagCategoryRule): a MUX room on an account and headings of its
  channel list. Its channels under those headings are shown in the
  workspace as hand-picked chats are, and leave it when moved to
  another heading. ChatEntry gains `mux_category`, the heading as last
  learnt (the room's list, its notifications, the channel's
  disco#info). Synced in the tags/0 item as one `<room_categories/>`
  element; a version before it keeps the element and ignores it.
- An unanswered SM ack request no longer ends the session at the first
  `-ack-timeout` when the core read bytes after the `<r/>` and holds
  nothing unsent (`queued_out` 0): the ack gets one more timeout, once
  in a row (an `<a/>` resets it), logged at info. A process busy past
  the timeout keeps a healthy session; a server that keeps sending but
  never acks, or a one-way link, is dropped after up to two timeouts
  instead of one. It bounds such reconnects, not removes them: an `<a/>`
  queued behind more than one further timeout of work, with nothing read
  after, still ends the link. An ack after a hold is no RTT sample.
- A room send that finds the room's devices changed tells omemo
  `<TrustList>` (and may tell one more `<RoomStatus>`) for the room
  before the message is told as sent; the list followed at idle.
- A seal or unseal walk cancelled from inside a file's seal or unseal no
  longer tells a last file `<Sweep>` with an empty `mode`, and one
  started again there runs one chain of steps.
- `message own_read -count 0` answers the read watermark alone, without
  counting what is unread past it, for a host that reads only
  `timestamp`.
- `storage unlock` with no OMEMO file cached no longer reads the
  account's history for a seal walk that never completed (106 s -> 0.6 s
  on a 10 GB store); that walk's one file `<Sweep>` says `total 0`.
- Turning `preserve_history` off (purgeKept) drops a kept form's file
  unless a live row has that url as an attachment's value, as deleting
  messages does; a url found only inside a longer one (`f1.png` in
  `f1.png.thumb`) no longer keeps it. The live rows' read no longer
  grows with the number of kept files.

Fixes
- An MLS room or channel no longer takes a member's new device out
  (or leaves it out) because the JID's OMEMO device list held here was
  read before the device existed: a device off the list as held is
  judged on the list read again (`mls Reread`, at most once per 10
  minutes per device); a channel says verifying meanwhile, and `gone`
  only when the fresh list still leaves it out.
- A bounce from our own JID and a stanza the server refused find their
  chats through chat_message_pending, not by reading every row of the
  account.
- An archive page no longer reads every row of a chat we never wrote in
  to seed its read point (newestOwnTs asks chat_message_own_id first).
- A room's offline members are named again, not shown by address alone
  (the user, 2026-11-24, of a MUC/Sub room: "I surely know who
  bmt@another.im is"): `muc people` gives each absent person a `name`, the
  roster's name for their real JID, else the nick the room's lists, its
  subscribers or their last stay give, else the nick they publish or
  carried (XEP-0172), else their cached vCard's full name or nickname, ""
  for none; the absent are sorted by it. Nothing is asked of the network.
- A contact who approved us last now hears our avatar, nick, cover and
  mood on an ejabberd server too. ejabberd 26.09 keeps a contact's caps
  only from a presence that came while the subscription was from or both,
  so when two people added each other at once our presence could land on
  `to`, and their server never sent them our PEP until our next presence.
  When a contact's roster item goes to both (from `to` or `from`), our
  presence goes to them once, directed: the same show, status and caps
  as the broadcast; not before this stream said our presence, not to a
  contact we block. On stock ejabberd 20 of 20 fresh mutual subscriptions
  delivered (10 of 20 lost before); Prosody unchanged.

Store
- message_alias_target (account_id, chat_jid, target_id) is built at the
  first open of an existing store and told with storage `<Upgrading>`: a
  page's reactions no longer walk every alias of the chat per row (a
  page of 50 in a room of 22.5k aliases 7.5 s -> about 30 ms cold).
  One-time cost: 0.25 s on a 10 GB store (3.88M rows, 74.8k aliases),
  about 0.03 s at 400k rows.

## 1.3.0-rc3 — 2026-11-24

The 1.3 line's third release candidate: workspaces kept across devices
(the tags lists merged per workspace), and a store a later line wrote
refused instead of read half.

Host-visible
- A store a later release line has written is refused at open, with the
  new storage error NEWER ("the store was written by a newer libtacky
  (1.4)"); the file is left as it was. Each open marks the store with its
  line (13 here; 1.2.27 writes 12). A 1.2 store and a 1.3 store that
  1.2.26 opened open as before and become 13 (anotherim-js #162).
- A statement that names an index the store has in another shape runs
  without the hint ("no query solution", as "no such index" before), so
  no such index can take the chat list down.
- A storage backup leaves the store's line mark out, and an import skips
  one an older development build's document carries: the restored store
  is marked by the build that opens it.

Fixes
- Workspaces made on one device are no longer lost to a change another
  device made while it was away (or before its read of the node came
  back): that device's list, stamped newer, replaced the other's whole on
  every device (tester, 2026-11-24). The tags lists of two devices are now
  merged per tag: each `<tag/>` carries the stamp of its last change
  (`ts`), a removed tag leaves `<removed id ts/>` for 180 days, a tag
  either side has stays at its newer version unless a later removal names
  it, and a merge the node's list lacks goes up again
  (docs/protocol/tags-0.md §5). pte_seal's synced lists take `-older 1`,
  for an item older than the list here to be merged rather than ignored.
  An older version ignores the stamps and still takes a newer list whole;
  a tag it removes comes back from a device that merges.

Tests
- Rig suite test_tags: the workspaces list between two devices of one
  account through a real server (made, renamed, made on both sides while
  one was away, removed); ejabberd 26.09 and Prosody 13.

## 1.3.0-rc2 — 2026-11-24

The 1.3 line's second release candidate: profile covers; a MUX room's
channels listed alike on every device; every device of the account logs
the account's calls; MLS channels join from an invitation, and mls/0
rooms stop forking; faster first open of an old store and MLS messages.

Host-visible
- Profile covers (`https://ns.another.im/cover/0`, docs/protocol/cover-0.md):
  module `cover` with `publish`, `disable`, `metadata`, `data`, `refresh`,
  `visible`, `invisible` and `<Update>`, type `CoverMeta`. The picture is
  published as an avatar is (a data and a metadata PEP node, at most
  72 KiB, any image type) under the profile's visibility; contacts' covers
  arrive by `+notify` and are fetched while shown, our own always.
- `bookmarks set_listed -jid ROOM -channels {JID ..}` and Bookmark.listed:
  the MUX room's other channels a chat list shows as rows of their own,
  kept in the room's bookmark (`https://ns.another.im/chatlist-channels/0`,
  docs/protocol/chatlist-channels-0.md), so every device lists the same.
- A call another device of ours declined ends `declined` (the call
  record's reason `other_device`) instead of `other_device`, which hosts
  drew as answered elsewhere: live, from the archive and for a Matrix
  call's `m.call.reject`. One taken elsewhere stays `other_device`.

Fixes
- Calls on the account's other devices: a call another device of ours
  made, took or declined, and one that came while this device was off
  the stream (older than a ring), is a row in the chat's history here too
  (`content.type` call): an outgoing call from the other device cancelled,
  declined, unanswered or ended with its length; an incoming one answered
  elsewhere `other_device`, declined elsewhere `declined`; one nobody took
  missed. Filed from the XEP-0353 messages, live from their carbons and
  later from the archive; nothing rings, and a call already logged gets
  no second row.
- MLS channels: an invitation joins the channel (the MUX service's
  preview and the room's join with the token, then the channel's own
  external commit); a join that fails says why, and every MLS failure is
  logged.
- mls/0 beside a room: no more taking a working member out and adding it
  back on every hello; a device that turned MLS off and on again, or
  fell behind, rejoins the room's group instead of making one of its
  own; a welcome whose signer's key is not fetched yet waits for it.
- Speed: a 1.2 store's first open tells its column upgrades as
  `storage <Upgrading>` steps; looseCaptions and the invite tidy-up no
  longer scan a whole chat or every invite per chat (PR 52); MLS
  ciphertext digests are native, about 1,000 times faster.
- Rig suite test_room_resume: a room joined the app's way stays in the
  chat list across a resumed stream (interop #44).

## 1.3.0-rc1 — 2026-11-23

The 1.3 line's first release candidate: MUC2 is MUX (Multi-User
eXchange) under its new names; guests in MUX rooms over anonymous
accounts; MLS in MUX channels and voice, on in every build; workspaces
on the tags; forwarding and deleting some files of a message; albums in
OMEMO 2 chats; calls through a gateway; read markers to a gateway's
users (#53).

Breaking
<!-- rename-mux:keep-begin -->
- muc2 → mux: namespaces `https://ns.another.im/muc2/…` are
  `https://ns.another.im/mux/…`, the component is `mux.<domain>`, the
  modules are `mux` and `muxvoice` (their methods, events and types,
  `MuxRoom`, `mux <Joined>`), a chat entry's fields `mux_room` and
  `mux_kind`. `mucservice`, `mls/1` and released history are unchanged.
  No wire compatibility with the old names: a MUC2 service before the
  rename is not found; a channel's stored room and kind are learnt again
  from its disco#info.
<!-- rename-mux:keep-end -->
- `WITH_MLS` is on by default, in every build (native, Android, iOS,
  Windows, the browser); `WITH_MLS=0` leaves it out.

Host-visible
- Anonymous accounts (MUX guests): `account add -acc DOMAIN -anonymous 1
  -nick N` signs in with SASL ANONYMOUS, over XEP-0388 SASL2 with an
  inline Bind 2 where the server lists ANONYMOUS there, else RFC 6120
  SASL; never FAST, no resumption, nothing kept (no account row, a
  temporary store, no OMEMO, roster, archive or push). Event
  `account <Ready>` tells the JID at each bind; every MUX join carries
  `<guest/>`; calls that would publish the guest are refused
  `{TACKY ANONYMOUS}`. A server that asks a proof of work
  (`https://ns.another.im/pow/0`) has it solved first, event
  `conn <PowProgress>`; `conn <AuthError>` `code` `NO_ANONYMOUS`,
  `POW_REQUIRED`, `POW_REJECTED`.
- MUX guests on the host's side: MuxRoom.guests, MuxPolicy
  `anonymous_users` and `web` (the guests' web app, for a room's browser
  link WEB/m/ROOM/TOKEN), MuxPreview.guests; `mux create`/`update_room
  -guests`; a meeting answers its invite link (MuxCreated.invite); `mux
  revoke_invite -token`; MuxInvite.uses_left; `mux service -jid J` reads
  one service of any server.
- MLS in MUX text channels (`https://ns.another.im/mls/1`, the service
  as Delivery Service): `mls channel_join`, `channel_leave`,
  `channel_status`, `channel_members`, `channel_enable`,
  `channel_remove`, `channel_set`, `channel_invite`, `channel_unlock`,
  event `<ChannelStatus>`; members joined by their own external commit,
  each leaf checked against its OMEMO identity. MUX voice channels with
  MLS frame keys (`mls voice_keys`). History relay between a channel's
  vouched members. A channel's `requires` (mux-0 7.1).
- `groupcall set_screen_share -audio 1`: the screen's sound with its
  picture where the page captures the screen (the web client).
- `message forward -files` forwards only the chosen files of a message;
  `message delete_files` takes some files off one message on this device
  (anotherim-js #144).
- Albums in OMEMO 2 chats stay one album: files, announcement, sources
  and caption each sealed, where every device reads OMEMO 2.
- Calls through a gateway say `gateway` in `<Security>` and `list`, show
  no SAS of ours until the gateway sends its network's emoji (#156), and
  refuse a video they did not start with (#153).
- The screen picker opens over the host's window: `-parent_window`
  (`wayland:…`, `x11:…`) on calls `set_video` and groupcall
  `set_screen_share` (#155).
- Calls and direct transfers use the MUX service's TURN when the
  account's server lists none (XEP-0215).
- Workspaces on the tags: TagFilter `symbol`, `color`, `notify`, account,
  kind and domain rules, `tags ensure -auto` per account or MUX room, a
  workspace's own pins (`workspaces pin`, `unpin`, `move`), its
  notification setting reaching push. Module `workspaces`; `tags` is
  deprecated and keeps working.
- `account disconnect` / `account connect`: off the network for this
  process alone; events account `<Disconnected>`, `<Connected>`.
- storage `<Upgrading>` / `<Upgraded>` while an old store builds its new
  indexes (one slower first open).

Fixes
- Read markers and receipts reach a gateway's users (#53): Telegram
  contacts at subscription none now get `displayed`, so a chat read here
  is read on Telegram.
- A MUX voice channel's call on the page's media (the web client) now
  connects.
- `status set -emoji` takes a keycap (1️⃣, #️⃣, *️⃣).
- PR 52 (Sergei Poljanski) performance fixes: bursts told once at idle,
  fewer occupant re-tells, a streamed sealed export, index-backed reads.

Rigs and tests
- The ejabberd rig signs in anonymously (`XMPP_ANON_DOMAIN`, optional
  proof of work) and peers with a second rig over s2s
  (`XMPP_S2S_PEERS`); integration test_anonymous.
- PR 52's perf suites in the gate (work counted, not timed);
  tacky-crypto's generator tests also on wasm32 (`test-wasm-random`);
  test_file_senders starts from strangers.

## 1.3.0-beta6 — 2026-11-23

The 1.3 line's sixth beta: MUC2 voice channels on the new LiveKit
client library `tacky-livekit`; a room's files from mutual contacts
download by themselves again, and trusted senders; our own room
messages from another client stay ours (#50); one call on one
microphone; a one-time pre-key kept through the catch-up.

Host-visible
- Module `muc2voice`: a MUC2 voice channel
  (`https://ns.another.im/muc2/voice/0`) is a group call; groupcall's
  verbs on the channel's JID (`start`, `join`, `leave`, `set_mute`,
  `set_video`, `set_screen_share`, `status`, `participants`, `list`,
  `get`, `invite`, events with `kind` `muc2voice`), plus `muc2voice
  watch`/`unwatch` (who is in voice), `channel`, `set_deafen`,
  `set_hand`, `moderate` and event `<Moved>`. Types GroupcallVoice and
  Muc2VoiceInfo; GroupcallState gains `voice` and `e2ee`, its
  participants `voice` and `occupant_id`, a `call_invite` `voice`. The
  call runs on `tacky::livekit` and needs no MatrixRTC; it is left at
  once when we leave the room, it is destroyed, the channel is removed
  or the room puts us out. Another member's shared screen is watched
  by choice: `groupcall watch_stream -occupant_id` (or `-nick`)
  subscribes it at the SFU, event `<StreamWatch>` says when it plays
  and when the watch ends, GroupcallStateParticipant gains `watching`.
  `matrix_rtc_private_focus` 1 also lets a
  voice channel's SFU on a private or loopback host be dialled over
  plain `ws:` (a test rig).
- `calls accept` of a ringing one-to-one call and `calls start` first
  leave a group or voice call we are in (`groupcall` `<Left>`,
  `<State>` ended): one call on one microphone.
- Trusted senders: `file trust_sender`, `untrust_sender`,
  `trusted_senders`, event `file <TrustedSenders>`: people whose files
  and stickers come by themselves as a mutual contact's do, without a
  roster entry; a bare JID or a room occupant by its vouched occupant
  id; synced on the private node
  `https://ns.another.im/autofetch-senders/0`. `file sender_admitted`
  answers the sender half of the gate; `file download` and `http
  download` take `-occupant_id`.

Fixes
- A room's file or sticker from a mutual contact comes by itself again,
  as in a one-to-one chat: the occupant is judged by the real JID the
  room shows behind them (MUC, MUC2 channels, MUC/Sub and the archive's
  catch-up); since 1.2.2 no occupant counted. A hidden JID is no
  contact.
- OMEMO: a one-time pre-key two senders drew from one bundle opens for
  both in the account's catch-up: its secret is held until the catch-up
  walk settles (XEP-0384 §6). 1 pair in 100 lost the second sender's
  whole backlog to "could not decrypt". `store hold_spent_prekeys`,
  `tacky_omemo_store_hold_spent_prekeys`.
- A room message of ours from another client of the account (#50: the
  Telegram app behind a gateway's room) is ours when it comes from the
  archive or the join's history before the room vouched for occupant
  ids or before our own presence: held, and made ours once the room
  vouches.
- A call's server named by a numeric host other than a dotted quad
  (`127.1`, `0x7f.1`, `[::1]` spelt out, IPv4-mapped IPv6) counts as
  private or loopback; a LiveKit dial URL's access token is cut from
  logged and told failures.
- A MatrixRTC member's muted screen-share sound no longer counts as
  their `audio_muted`.

Build
- The LiveKit client is its own crate `tacky-livekit` (from
  tacky-matrixrtc; `tacky_livekit.h`, `libtacky_livekit.a`, binding
  `ext/livekit`, package `tacky::livekit`, which also provides
  `tacky::matrixrtc`). New knob `WITH_LIVEKIT` (on); `WITH_MATRIXRTC`
  needs and follows it, so `WITH_LIVEKIT=1 WITH_MATRIXRTC=0` keeps MUC2
  voice without Matrix calls. `library version` and `tacky_protocols()`
  name `livekit` (`TACKY_PROTOCOL_LIVEKIT` 0x80).

Tests
- test_catchup_history waits for the server to end the recipient's
  session before the backlog is written; test_file_senders waits for
  both rosters' `both` (`server_await_both`).

Known limits
- The voice leave on `calls accept`/`start` is per account: a voice
  call on one account and a call answered on another run side by side.
- A one-to-one call the peer declines or never answers has already
  dropped the voice call.

## 1.3.0-beta5 — 2026-11-22

The 1.3 line's fifth beta: module `muc2`, the client of a MUC2 service
(rooms with channels); the MUC2 security review's fixes in
`tacky::xmpp::mucservice`; a file upload that starts when the file is
picked; and libtacky packaged on its own, by version.

Host-visible
- Module `muc2` (tacky/xmpp/modules/muc2.tcl): the client of a MUC2
  service (`https://ns.another.im/muc2/0`): services, rooms and channels
  discovered, created, changed and removed, the native join and leave,
  subscriptions, members, the per-channel summary, the nick,
  permissions, overwrites, hats and invites; events `<RoomChanged>`,
  `<Joined>`, `<Left>`, `<PermissionsChanged>`, `<ChannelsChanged>` and
  `<JoinRefused>`; our own standing (member, affiliation, hats) in
  `muc2 room`; ChatEntry `muc2_room` and `muc2_kind` group a room's
  channels. `muc join_by_link` and `muc accept_invite` ask the room's
  disco#info first and join a MUC2 room natively.
- `message upload_file`: a file put up ahead of its send, as a composer
  does when a file is picked (the upload `send_file -path` would make,
  under the host's id, no row, nothing sent); answers `UploadedFile`
  {url hash encrypt} for a later `send_file -url` or `send_album`.
  `message upload_encrypt` says whether a chat's file goes up encrypted
  now, for a host to check again at Send.

Security
- mucservice (MUC2 security review): an invalid reserved nick refuses
  the join instead of taking the nick asked; who sees real JIDs is the
  backend's word per receiver (`sees_jids`); XEP-0463 lists on a join to
  owners and admins only; a groupchat with a body and a `<retract/>` is
  a message that needs the right to speak; message authors kept by
  archive id and by sender, so a reused id blocks nobody's corrections;
  `moderate` hears the author; declines only from invitees, at most 5
  invites a message; a client's `<moderated/>` and a `<subject/>` beside
  a body are dropped; room JIDs with a backslash or brace; role lists
  under `-judge backend` to occupants and members only; 172/173 from the
  room's anonymity, not the submitted whois.

Build
- Packaged apart by version: `make release` writes
  `libtacky-<version>-linux-x86_64.tar.zst` (an install prefix:
  `include/tacky/`, `lib/libtacky.a`, the webrtc media library,
  `libtacky.pc`, a CMake package, the script tree, the browser backend,
  `manifest.json` with version, commit, ABI, wire and the build
  switches), `-wasm.tar.zst`, `tackyd-json-<version>-linux-x86_64` and
  `SHA256SUMS`; `make install` honours `PREFIX`, `LIBDIR`, `DESTDIR`;
  `make fetch`, `OFFLINE=1` and `make vendor` build offline from a tag;
  `tools/release/upload.sh` attaches the packages to the forge page.
- `TACKY_ABI_VERSION` in `tacky.h` (1): the C ABI's version, apart from
  the wire API's and the release's.

Fixes
- muc2: the invite token is blanked in the stanza log and the debug tap;
  timed overwrites in whole seconds; `update_channel` hats with their
  privacy; a revoked invite told as one; `create` follows the new room's
  space node. pubsub: a kept subscription holds a set of kinds, so muc2
  and spaces both follow a room's space node.
- An offline build over `make vendor`'s tarball no longer fetches
  libc++ trees again.

Tests
- test_muc2, test_file_upload_flow and the rigs' test_file upload case; the
  MUC2 component's end-to-end suites (test_e2e, test_native) on ejabberd
  and Prosody.

## 1.3.0-beta4 — 2026-11-21

The 1.3 line's fourth beta: our namespaces move to
`https://ns.another.im/`, `tacky::xmpp::mucservice` serves XEP-0045 rooms
from a component over a backend, and `tacky::xmpp::component::lease` lets
one component instance of several hold the connection.

Breaking
- Every namespace of ours moved from `urn:tacky:*` to
  `https://ns.another.im/*` (`urn:tacky:A:B:n` is
  `https://ns.another.im/A/B/n`, a `#fragment` stays): disco features,
  elements, PEP nodes and ad-hoc nodes alike (table in
  docs/protocol/README.md). A hard switch with no dual read: no
  compatibility with 1.2 peers, and private PEP state a 1.2 device wrote
  (drafts, pins, mutes, OMEMO lists) is not read. Scheduled messages
  and push need an updated anotherim-server (mod_schedule, mod_apush,
  mod_client_access) and apushd that speak the new names
  (`https://ns.another.im/schedule/0`, `.../push/register/0`,
  `.../push-hint/0`).

Host-visible
- `tacky::xmpp::mucservice` (tacky/xmpp/mucservice/README.md): a
  component's XEP-0045 rooms over a backend the host writes (a command
  prefix answering through a callback; `mucservice sync` wraps a
  synchronous one). Joins with their status codes, history and subject,
  several sessions per nick, nick changes, groupchat reflection with the
  room's stanza-id and occupant id, corrections and retractions checked
  by occupant id, private messages, invites, the XEP-0410 self-ping,
  disco, muc#admin and muc#owner, destroy, XEP-0425 moderation,
  XEP-0463, the XEP-0486 vCard and a MAM v2 archive; `-scope user` for a
  gateway's per-account rooms. `tacky::xmpp::mucservice::mem` is an
  in-memory backend.
- For a backend's own protocol beside the MUC face: extra disco
  `identities`, foreign disco nodes and namespaces left to the host's
  handlers, a `reflected ROOM STANZA LIVE MENTIONS` hook after every
  groupchat (mentions read per XEP-0513 and XEP-0372), and `gone` /
  `redirect` carrying the new address (RFC 6120).
- mucservice for native services and gateways: `serve -context 1` tells
  the backend why a room is asked and who asked; `joined` and `bounced`
  notifies; `-judge backend` leaves speaking, PMs, invites, moderation and
  muc#admin to the backend's verdict; `configure`, `reset` for a lost
  stream, `unserve`; `state loading -hold-joins MS`; deferred and pending
  posts; disco#items of a room's occupants; MAM full-text search
  (XEP-0431) by the backend; the room vCard's `url`.
- `tacky::xmpp::component new -standby 1` and the new package
  `tacky::xmpp::component::lease`: of several instances for one domain
  only the lease holder (a lock file or a SQLite row taken by
  compare-and-set) is connected; `<Acquired>` connects, `<Lost>` closes
  at once, a holder late by half the ttl lets go. ejabberd shares a
  domain's traffic between every stream connected for it.
- `tacky::xmpp::component warming H 1|0` (`new -warming 1`): while an
  instance loads its state, requests get `wait` resource-constraint,
  presences are dropped or refused, messages are held and delivered
  when warming ends.

Fixes
- mucservice: `-max-occupants` counts occupants without a session and
  evicts non-moderators; a muc#admin role item by `jid` alone finds its
  occupant; a destroy's unavailable carries 110 to the receiver's own
  occupant (XEP-0045 10.9); `<history seconds/>` or `since` without
  `maxstanzas` replays that time's messages up to `-history-max`.

Tests
- test_mucservice, test_mucservice_admin, test_mucservice_hooks and
  test_mucservice_backend (fakepeer and the memory backend),
  test_component_warming, test_component_lease (file and SQLite backends
  on a fake clock, racing holders);
  integration test_mucservice and test_component_lease (without a lease
  ejabberd shares the traffic and Prosody refuses the second stream;
  under one the standby takes over after a release).

## 1.3.0-beta3 — 2026-11-21

The 1.3 line's third beta: XEP-0317 hats against 0.3.1, forwards that
keep captions and albums, shared pins without a body, a correction's
own `reply_fallback`.

Host-visible
- XEP-0317 hats (0.3.1): `muc room_info` says `hats` (the room has
  urn:xmpp:hats:0) and `hats_hash` (its muc#roominfo hats#hash, §2), so a
  host that keeps a room's hats reads them again when the hash changes.
  An occupant's hats are told (<Presence>) once the room's disco#info says
  it has hats, a presence read before that answer included, and hidden
  once it stops. After our own `destroy_hat` the hat is off every
  occupant and absent member here at once: ejabberd 26.09 sends no new
  presence for a wearer whose only hat it was. The same hat twice in one
  presence (its title in two xml:lang) is one hat.
- `message forward` of a file keeps its caption (anotherim-js #133): a
  caption attached to the file (XEP-0367, folded into its row; ours from
  `send_file -caption` too) goes as the original's words inside
  <forwarded/>, in the clear and inside an OMEMO envelope, and the target
  row shows it under the file. An album (one row, several files) sends
  one forward per file in their order, the caption with the last and the
  original's ids on the first; before, only the first file went.
- `Message.reply_fallback` follows a correction (anotherim-js #131): a
  reply's corrected words decide it anew, so a `>` line its author puts
  first in an edit is kept and shown, on both sides. True after any
  correction (ours, a peer's with no `<reply/>` or with its quote marked,
  a Matrix, OTR or mail edit) but one carrying `<reply/>` with an
  unmarked quote; a refused correction of ours puts it back with the
  words.

Protocol
- Shared pins (https://ns.another.im/pin/0) go without a body: 1.2.x sent the
  fallback "pinned a message" (XEP-0428), which clients that do not read
  the namespace showed as a message. Now they show nothing, as for a
  XEP-0444 reaction; <store/> keeps the marker in the archive and
  offline. Under OMEMO 2 the envelope holds the <pin/> alone (omemo
  encrypt_bodiless); where the chat reaches a device on OMEMO 0.3 alone
  the marker goes in the clear. A room's bodiless marker is taken live;
  1.2.x readers take a 1:1 one live and a room's from the archive. The
  1.2.x form is still read. docs/protocol/pin-0.md.

Tests
- test_muc_hats (ejabberd's hue='' as no hue; the rig's hue on the
  wearer's presence, a hat changed under its URI, a last hat destroyed),
  test_caption and test_message (captioned and album forwards, an OMEMO
  caption inside the envelope), test_shared_pins (the bodiless marker
  clear, under OMEMO 2 and for a 0.3 device, live and from the archive;
  the rig's two kinds of pins over a reconnect), test_message_reply (a
  correction's reply_fallback).
- Calls across releases (tests/servers/crossversion.sh): another
  release's checkout runs a call peer on its own library and this tree's
  test_calls_crossversion.tcl calls it and is called by it on one rig.
  Against v1.2.25: ejabberd 7/7, Prosody 6/6 (relay-only skipped); the
  JMI and Jingle on the wire are the same as 1.2.25's own.
## 1.3.0-beta2 — 2026-11-21

The 1.3 line's second beta: room management for members not in the
room (absent members' caps, an owner's make_* verbs, `left`).

Host-visible
- `muc people` says what we may do to someone not in the room: an absent
  person's `caps` (all false before) carry the affiliation verbs our own
  standing allows by their real JID while we are in the room -- `ban`,
  `grant_membership`, `revoke_membership` and the owner's new
  `make_member`, `make_admin` and `make_owner` -- and `unsubscribe` for a
  MUC/Sub subscriber of a room we moderate; never a role verb. An
  occupant's caps gain the same three and `revoke_moderator` (a moderator
  who is no admin or owner, XEP-0045 5.1.2). A member seen leaving says
  when (`left`, Unix seconds, kept in the store); one a list or the
  subscribers name alone has none.

Tests
- test_muc: the absent's caps for an owner, an admin and a member, an
  owner's caps on occupants, `left`, a subscriber's `unsubscribe`; the
  rig's test_mucsub reads the owner's caps on an absent subscriber.
- The rig's test_pep_statuses and test_vcard4 have juliet send romeo her
  presence again once subscribed both ways (server_resend_presence, as
  test_mood_geoloc since 1.2.25): their first cases were red on ejabberd
  every run, its mod_caps having skipped her caps when her presence
  crossed the approvals, so no PEP +notify (mood, vCard4) reached her.

## 1.3.0-beta1 — 2026-11-21

The 1.3 line's first beta: develop (1.2.25, 420aac60, and what came
after it) merged with integ/1.3 (MLS rooms, MatrixRTC, Matrix key backup,
Delta Chat and OpenPGP, MIX, chat styles, history transfer, the XEP-0198
1.6.3 and XEP-0494 audits) and every end-to-end protocol chosen at build
time. The commit history holds each change's full note.

Build options
- Each end-to-end protocol is a build switch (docs/building.md,
  protocols.mk): `WITH_OMEMO`, `WITH_OLM` (Matrix Olm/Megolm), `WITH_OTR`,
  `WITH_MTPROTO`, `WITH_MATRIXRTC` (follows `WITH_OLM`, needs it) and
  `WITH_OPENPGP` (Delta Chat, XEP-0373/0374) default to 1; `WITH_MLS`
  (rooms, experimental, native and Android only) defaults to 0. A
  protocol at 0 is not compiled or linked; its methods fail with the
  error code `TACKY NOT_BUILT <protocol>` and nothing of it is advertised.
  `make config`, `library version` and `tacky_protocols()` say what a
  build carries.

Breaking
- C ABI: `tacky_stream_config_t` grew from 176 to 192 bytes (LP64) with
  `lang` at its end, and has no size or version field: a host that fills
  it itself (an out-of-tree user of `tacky_core.h`) must be rebuilt, or
  `tacky_stream_connect` reads past a 1.2.x struct. libtacky's own hosts
  are rebuilt with it.
- Rust: `tacky_crypto::hash::Hash` is `#[non_exhaustive]`; a `match`
  outside tacky-crypto needs a wildcard arm. The C codes 6 and 7
  (BLAKE2b) are new; nothing else moved.
- `-timestamp` is gone from every method (32 of them); `-id` names the
  row (`-message_id` for `groupcall join` and `message select_action`).
  Events still carry `-timestamp` beside `-id`.
- Defaults: Matrix E2EE (`matrix_e2e_enabled` unset is 1, nothing
  registered without a gateway on the server) and XEP-0495 Happy
  Eyeballs (`happy_eyeballs` unset is on) are on.
- Message and origin ids are random UUIDs (RFC 9562 v4, XEP-0359), no
  longer the send's `clock microseconds`. The row key (`timestamp`) is
  unchanged. A build without the native CSPRNG says so once in the log.

New settings and fields
- Installation setting `room_presence_status` (`0` or `1`, unset `1`:
  at 0 rooms get our show alone, no status text or idle time). The
  `language` setting (a BCP 47 tag, else the locale), read before for
  server texts, now names every stream's xml:lang too.
- MucPerson `hats`, `subscribed`, `sender`, `also`; Message
  `reply_fallback`; `omemo trust_list` and `own_devices` rows `resource`
  and `resource_seen`; Mention kinds `affiliation` and `hat`;
  `conn <AuthError>` `replaced`.
- Installation settings `mail_enabled` (unset 1), `matrix_rtc_private_focus`
  (unset 0); Message `transferred_from`, ChatEntry `style`, Client `self`,
  GroupcallState `screen`/`declined`, MatrixBackupStatus.

Matrix (through a gateway)
- Key backup (`m.megolm_backup.v1.curve25519-aes-sha2`): `matrix backup_*`,
  `<BackupChanged>`; a restored session is `sender_fp` `backup`, untrusted.
- Captions as Matrix's own (MSC2530); `m.location`, `m.sticker` and
  forwards into encrypted Matrix chats; reactions withdrawn from any of
  our devices; the gateway is the one our server lists, pinned once
  registered.
- MatrixRTC: decline (MSC4310), crossed legacy/RTC calls, screen sharing
  (`groupcall set_screen_share`), `groupcall set_mute`, the camera turned
  on mid-call, older clients' memberships; the browser build carries
  Matrix E2EE and MatrixRTC.

MLS rooms (experimental, `WITH_MLS=1`)
- `https://ns.another.im/mls/0` (docs/protocol/mls-0.md) over OpenMLS 0.9
  (tacky-mls, ext/mls): rooms encrypted for their members' devices,
  welcomes held per sender, key packages renewed, archive messages from
  a leaf not pinned yet sealed until its key comes; wipes retract our
  MLS devices.

Delta Chat and OpenPGP (`WITH_OPENPGP`)
- Module `chatmail` (https://ns.another.im/mail/0, the domain's mail gateway:
  SecureJoin, groups, invites) and module `ox` (XEP-0373 key, XEP-0374
  `<signcrypt/>`), over rPGP in tacky-crypto (`tacky::crypto::openpgp`,
  `-format auto|v1|v2`); `tacky::xmpp::chatmail` and `chatmail::ox` for
  the gateway (XEP-0027 too). Own sends there move the read point.

Rooms, channels and more
- XEP-0369 MIX channels (`mix`, MIX-PAM roster annotation); XEP-0503
  spaces; XEP-0463 MUC/Sub without a join; members-only rooms tell who
  joined or left the member list.
- Chat styles synced and sealed (https://ns.another.im/chatstyle/0, `chats
  set_style`); history transfer and history relay between our own
  devices (https://ns.another.im/history-transfer/0, https://ns.another.im/history-relay/0).
- Microblog (community feeds, geoloc, XHTML, galleries, paging, kept
  posts) and stories (XEP-0501 node type, views shared by our devices);
  XEP-0482 Jingle invites, XEP-0483 meetings, XEP-0518 payments (incl.
  CAPTCHA forms), XEP-0491 under OMEMO, XEP-0439 responses sent,
  XEP-0298 checks, XEP-0507 categories, XEP-0509 kept across restarts.
- JIDs prepared with NFC and checked against PRECIS (RFC 8264) through
  tacky-core (`tacky::core::text::normalize|precis`, `tacky_text_*`); a
  peer's XEP-0232 software form read from its caps.
- XEP-0198 audited against 1.6.3 (counts, `max`, `<failed/>` conditions,
  inline enable) and XEP-0494 against 0.1.0 (`Client.self`, revoke
  `force`).

Rooms
- `muc people` lists who belongs to a room and is not in it, in any room:
  the affiliation lists where readable, MUC/Sub subscribers, leavers with
  the nick, occupant id and hats they had, else the room's recent
  senders (read once until a row is stored). Kept in the store, so a
  restart lists them at once. Each person once (one real JID or one
  vouched occupant id; other nicks in `also`). The list stays put across
  a 5 s leave and a reconnect's rejoin. No real JID the room no longer
  shows us is kept; nick-only entries age out after 30 days; a destroyed
  room's people are dropped.
- Mentions follow XEP-0513 0.1.1 (a span in XEP-0394 `<markup/>`), read
  and sent beside 0.1.0's form while readers move over; new groups
  #owners, #admins, #members, #none and #hats set `mentions_me` when
  they name us. Someone gone is mentioned by the occupant id they last
  had.
- Archive tombstones (XEP-0424 `<retracted/>`, XEP-0425 and the legacy
  `moderate:0`) in a MAM page or the catch-up retract the row with that
  archive id, with the moderator and reason the room's own broadcast
  names; a tombstone of a message not stored is stored in its place.
- Our availability reaches the rooms we are in (XEP-0045 §7.7): show,
  status, idle, caps and photo hash at the join and on each change, once
  per room; an idle change alone waits 5 s. `muc status` with no show or
  status gives the room back to our presence.
- A room vouches for occupant ids only once its disco#info lists
  urn:xmpp:occupant-id:0, asked again for up to about 45 minutes.
- A room archive's results come from its bare JID alone; a copy confirms
  only our own pending send, also under a nick we have since changed.
- A gateway's room refused as gone (issue #51, Telegram groups shown
  "deleted" after relinking) is joined again after 30 s, 2 min and
  10 min, and at once when the gateway is back or registered again. A
  room's own `<destroy/>` and a MUC service's refusals stay final.

Pins and read points
- A message pinned on another device shows pinned here once it is
  stored, and a pin naming nothing after a sync is asked of the archive
  by its id (paged where the archive has no `mam:2#extended`). A pin
  carries the message's other ids (`<also/>`, at most four; a room's by
  stanza-id alone).
- Only this device's own sends move its read point (XEP-0490 §5.1); a
  send that passes the other side's messages marks them displayed. A
  fresh device is read up to our newest message the catch-up brings.
- A bounce from our own JID or our server fails the send it names.
  Receipts and markers to a full JID only where its caps list them.

Protocol audit (RFC 6120/6121, RFC 5802, XEP-0198 and more)
- SCRAM SASLpreps the password and username (RFC 4013), with one raw
  retry kept only when it signs in; `tacky_saslprep`.
- No password change or registration over an unencrypted stream or one
  accepted only by a time-limited exception.
- A stream ended with `<conflict/>` is redialled under the backoff (a new
  resource once per five minutes), the third an auth error with
  `replaced`; temporary SASL failures are retried, the fourth final;
  the backoff is jittered and spreads a `<system-shutdown/>`.
- xml:lang on every stream header; RFC 3921 `<session/>` where required;
  a last `<a/>` at a graceful close; a resume at `<enabled location/>`;
  roster `ver` only where advertised.
- Certificates naming the domain as SRV-ID or XmppAddr are accepted
  (not through a name-constrained intermediate).
- A fresh session clears every contact's presence (`-action clear`);
  the photo hash waits for this session's vCard; a caps change resends
  our presence (a phone's lock or unlock, a tier switch, says none); a
  non-sha-1 caps hash asks the full JID's disco#info.
- MAM `ids` field and `#extended`; avatars with several renditions on
  ejabberd (`pubsub#max_items`, the next rendition on a miss); upload
  discovery on the domain itself; our nick on subscription requests
  (XEP-0172); a plain Jingle initiate refused service-unavailable;
  XEP-0215 default ports; BLAKE2b file hashes (XEP-0414).
- Fallbacks: an OOB url repeated in the body is hidden (XEP-0428),
  replies' quotes marked (`reply_fallback`), OMEMO 2 uploads' aesgcm
  body marked inside the envelope.

OMEMO
- An OMEMO 2 1:1 envelope without `<from/>` opens, but a from-less key
  exchange under an identity pinned for another JID is refused.
- Our own devices show the resource they last sent from.
- OMEMO 0.3 heartbeats carry `<store/>`.
- 1.2.25's fixes (no phantom rows for sealed receipts, own device list
  re-reads, unheard devices) are in this line too.

Tests
- Unit suites for each change (each fails on the old code); new rigs
  test_pins_sync and test_muc_own_presence; test_muc_mention checks both
  XEP-0513 forms on the wire; test_avatar, test_connection,
  test_subscription_one_action, test_polls, test_mds and test_file
  extended; from integ/1.3 test_mix (ejabberd runs mod_mix), test_mls,
  test_matrix_gateway, test_matrix_key_backup, test_muc_membership and
  test_history_transfer, and test_build_protocols for every WITH_* set.

Build
- FreeBSD 15, preliminary (`gmake HOST=1 MEDIA_BACKEND=none`).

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
  with a public App Server (its command https://ns.another.im/push/register/0) and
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
  https://ns.another.im/omemo-trust/0 as `undecided` with `blind='1'`; a reader keeps a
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
  devices sealed on a private node, https://ns.another.im/chatunread/0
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
  `https://ns.another.im/push/sealed-signals/0` (no server does yet); otherwise they
  stay in the clear as before.

## 1.2.3 — 2026-11-08

Built on 1.2.2 (203bcc86), with the same toolchain. A patch of the 1.2
line: pinned chats re-arranged and shared pins, "pin for everyone".

Host-visible
- Shared pins, "pin for everyone" (https://ns.another.im/pin/0, docs/protocol/pin-0.md):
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
  synced on https://ns.another.im/chatpins/0 as a pin is; a move to the same place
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
  `https://ns.another.im/matrix-e2e/0` (tacky-olm, vodozemac 0.11.2), experimental and
  off unless a host sets `matrix_e2e_enabled`; the gateway ships in 1.3.
- Polls are ProcessOne's `urn:fluux:poll:0`; `https://ns.another.im/poll/0` and 1.1.x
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
  trust list (https://ns.another.im/omemo-trust/0) brought that decision; a pull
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
  5 s after `<Ready>`: 20 gets of our PEP nodes and 142 KB of answers
  per start with a 47 KB trust list, now 9 and 71 KB. The archive's peek
  was, and stays, written ahead of all of them.

Matrix
- `https://ns.another.im/matrix-secrets/0` and `https://ns.another.im/matrix-verified/0` are read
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
  `https://ns.another.im/room/1` form with `kind` channel. A plain room, a group, a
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
  FORM_TYPE `https://ns.another.im/room/1`; only its `kind` is kept, for joined and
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
- OTR stanzas carry `https://ns.another.im/push-hint/0` `<no-push kind='otr'/>`, so no
  push service learns when a secret chat talks; OtrState gains `smp` and
  `smp_question`, ChatEntry `otr_fingerprint_changed`.
- MTProto secret chats directly between two XMPP devices, experimental
  (`https://ns.another.im/mtproto-direct/0`): `mtproto start` on an ordinary contact,
  `mtproto devices`, `mtproto verify`; ChatEntry `mtproto_direct`,
  `mtproto_direct_capable`, `mtproto_device`, `mtproto_verified`.
- A direct MTProto chat carries files, stickers and GIFs (AES-256-IGE
  ciphertext on the sender's XEP-0363 service, the media sealed as
  Telegram's apps do); its row is MOSTLY.
- Signal E2E through a gateway: the design and the module's API stubs; the
  session layer is not in this release (`https://ns.another.im/signal-e2e/0`,
  docs/protocol/signal-e2e-0.md; WIP).
- docs/proposals/relayed-e2e.md: the structural split of the relayed
  end-to-end layers assessed, not started.
- OTR is announced: `https://ns.another.im/otr/0` in disco#info and caps while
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

Matrix (through a gateway that speaks `https://ns.another.im/matrix-e2e/0`)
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
  `https://ns.another.im/poll/0` is gone: `polls send`, `vote` (the voter's XEP-0444
  reactions on the poll), `close` (`<poll-closed/>` with the tally, checked
  against its poll on receipt), `results` (the `<poll-results/>` IQ);
  Poll gains `allow_multiple`, `hide_results`, `deadline`, `verified` and
  options with counts and voters. Rooms, and 1:1 chats as an extension;
  1.1.x votes are not carried over (see Review). The poll protocol's
  votes and closes no longer carry `https://ns.another.im/push-hint/0`.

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
