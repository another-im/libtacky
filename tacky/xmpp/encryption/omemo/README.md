# omemo

OMEMO: encryption for all devices of both sides.

| file | |
|---|---|
| `omemo.tcl` | devices, keys, sessions, trust, and the messages both ways. The ratchet is Rust, tacky-omemo |
| `codec.tcl` | OMEMO's elements read and written, both versions |
| `outside.tcl` | what may stand beside a ciphertext and still be read |
| `trustsending.tcl` | trust messages sent when the user decides, and read from devices that count (XEP-0450); the protocol is `autotrust.tcl` |
| `decisions.tcl` | what the user decided about devices, kept and synced with our other devices |
| `chatchoice.tcl` | the chats' switches and modes, synced with our other devices |
| `migrate.tcl` | all that an account from before 1.4.0 needs once: the old lists, spellings and room memory. It goes as one file, one day |
| `inventory.tcl` | what our account published under both versions, read from the server: `own_devices`, and what a wipe goes by |
| `wipe.tcl` | our published identities wiped by hand, one or all |
| `retire.tcl` | this device signed out: off both lists, its bundles removed |
| `signals.tcl` | opened messages that have no row of their own, known again when another copy comes |
| `bindings.tcl` | signatures of this device and what other keys are bound to it: Megolm devices, voice |
| `alive.tcl` | which devices are still written to: an own one with no bundle, silent or idle, any one unheard for long; the budget of pre-keys |
| `spent.tcl` | spent pre-keys held for their deadline; heals, beats and a republish held until the archive walk ends |
| `trust.tcl` | what the user trusts: the verdicts, the new-device prompt, the trust list, a new key accepted |
| `host.tcl` | what a host asks and sets for a chat: on or off, the mode, its state and versions, a chat made ready |
| `devices.tcl` | the devices we know: their rows, which of them count, their sessions, a changed key |
| `bundles.tcl` | bundles: one request for many who wait, eight on the wire, urgent first; checked and pinned; warmed up |
| `publish.tcl` | our own device list and bundles put up, compared with what the server holds first; the bundle before the list |
| `lists.tcl` | device lists: read, heard by +notify, kept for the connection, refused or absent and read again; labels; a new device waits for ours |
| `identity.tcl` | this device's identity: the ratchet store, the device id, the signed pre-key's week; what one commit writes |
| `roomsender.tcl` | who wrote a room's message: occupant-ids paired with real JIDs, kept |
| `roomstatus.tcl` | trust lists and a room's status told to the host: at once, or once what comes in is in |
| `roomplan.tcl` | a room's members, whom a send there reaches, and what it waits for: the room's word, its member list, keys |
| `room.tcl` | what a room is: whether it is one, whether it may be encrypted and is, held on once it was; a gateway's room |
| `plan.tcl` | whom a message goes to: each device's profile, who is left out and why, what is still to be fetched |
| `sealer.tcl` | the sealer's face and its work: keys wrapped, the element made, empty messages, a session keyed anew |
| `unwrap.tcl` | one key read through the ratchet: whose it is, whether it is the pin's, what it moved kept or undone |
| `strays.tcl` | what a device wrote that its owner's list does not name: read, marked, the device kept apart from all others |
| `heal.tcl` | broken sessions healed by a key exchange of ours, and heartbeats; both bounded |
| `find.tcl` | which `<encrypted/>` of a stanza is read, and the encryptions we cannot read, named |
| `incoming.tcl` | a live message's gates; one held while its sender's list is read again; one that waits for its sender's key |
| `read.tcl` | from an `<encrypted/>` to what is shown: live, archived, a room's; the envelope opened; what is no message opened |
| `trustmessages.tcl` (tm) | what one device tells another about whom it trusts |
| `autotrust.tcl` (atm) | how that is acted on |

| XEP | |
|---|---|
| 0384 OMEMO, 0454 OMEMO Media Sharing (the keys), 0396 JET-OMEMO (with ../../files/jinglefile) | `omemo.tcl` |
| 0434 Trust Messages | `trustmessages.tcl` |
| 0450 Automatic Trust Management | `autotrust.tcl` |

`trustmessages.tcl` and `autotrust.tcl` are no modules: package `tacky::xmpp`, namespaces `::tacky::tm` and `::tacky::atm`.
