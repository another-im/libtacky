# olm

Olm and Megolm (https://ns.another.im/megolm/0, docs/protocol/megolm-0.md), between XMPP accounts and with Matrix through a gateway. In a build with WITH_OLM=1 only.

| file | |
|---|---|
| `matrix.tcl` | the module `matrix`: this device, its keys and sessions, the chats under Megolm |
| `bridge.tcl` | whoever joins Megolm's chats to another network enrols here; what is asked of it, and what silence and a failure mean |
| `pool.tcl` | our one-time keys on our node: which claim service takes from it, filled, counted, emptied |
| `olmsessions.tcl` | our Olm sessions with single devices: made, used, opened, pruned |
| `todevice.tcl` | messages for one device, out and in: the inbox, what waits for its sender's keys |
| `claims.tcl` | one-time keys asked of others and given to them |
| `device.tcl` | this device: the Olm account, its id, its item in our node |
| `verification.tcl` | a device or a user verified by comparing emoji (SAS) |
| `secrets.tcl` | the signing keys' seeds and the users we verified, shared among our devices |
| `crosssign.tcl` | the account's own signing keys: made once, waited for, published, made anew |
| `users.tcl` | the users we know, by their nodes: their devices and signing keys, and the two spellings of a person |
| `devicetrust.tcl` | which device is trusted: by hand, by a comparison, by its OMEMO device; what a chat's devices come to |
| `roomsession.tcl` | our Megolm session of a room: whom its key goes to, when another takes its place |
| `keysin.tcl` | the keys of others' lines: which one stands, who is asked for one, the lines that wait |
| `eventfiles.tcl` | files, stickers and their pictures in lines of Megolm, out and in |
| `ownevents.tcl` | what we write into a chat: lines, corrections, reactions, retractions, and the events they are known by |
| `chatrooms.tcl` | which room a chat is, who is in it, whether what goes there is encrypted |
| `sendqueue.tcl` | the way out of a line: one job at a time a chat, its steps, the gate before the clear |
| `eventsin.tcl` | what comes into a chat, opened and read: live, from the archive, in its place |
| `rows.tcl` | the module's rows in the store, their indexes, and the one commit an Olm message is taken in |
| `matrix-answers.tcl` | what the module answers when the core asks (client/ask.tcl): whose a chat is, who writes there, what it opens |
| `olm-protocol.tcl` | the device's side of Matrix's encryption without XMPP (package `tacky::xmpp::matrix`) |
| `megolm-rules.tcl` | the rules of megolm/0 that need neither XMPP nor a store (package `tacky::xmpp::megolm`) |
