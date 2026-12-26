# messages

A message there and back, the chats and their list. Over 5,000 lines of code for now: `message.tcl` and `messagestore.tcl`; they are being cut into parts.

| file | |
|---|---|
| `message.tcl` | sending, receiving, the archive's pages, edits, retractions, reactions, receipts, files in a message |
| `messagestore.tcl` | the messages on this device, what is known of the archive and where it has holes; its parts are in `store/` |
| `mam.tcl` | asks the archive |
| `mds.tcl` | the read points, on all devices alike |
| `contactarchive.tcl` (gwhistory) | a chat's history from the contact's own archive (a gateway's user) |
| `chatlist.tcl` | the list of chats as it is drawn |
| `chats.tcl` | the chats by their last message: which is looked at, hidden, moved, muted, and the pins both sides see |
| `author.tcl` | the name to show beside a message |
| `content.tcl` | our own contents: a contact card, a live location, a service message, hidden text |
| `reply.tcl` | replies, and the text that stands in for one |
| `styling.tcl` | *bold* and _italic_, read once for every client |
| `linkpreview.tcl` (linkmeta) | the preview of a link |
| `polls.tcl` | polls |
| `ephemeral.tcl` | messages that disappear |
| `webxdc.tcl` | small apps in a chat |

| XEP | |
|---|---|
| 0066 Out of Band Data, 0080 User Location, 0231 Bits of Binary, 0249 Direct Invitations, 0264 Thumbnails, 0297 Forwarding, 0358 Publishing Available Jingle Sessions, 0367 Attaching, 0372 References, 0382 Spoilers, 0385 SIMS, 0439 Quick Responses, 0446 File Metadata, 0447 Stateless File Sharing, 0449 Stickers, 0482 Call Invites, 0513 Mentions | `message/content/`, a file each; sent by `message.tcl`, with `../files/share.tcl` |
| 0085 Chat States, 0184 Receipts, 0201 Threads, 0203 Delayed Delivery, 0308 Correction, 0333 Markers, 0334 Hints, 0359 Stanza IDs, 0380 Explicit Message Encryption, 0394 Markup, 0424 Retraction, 0425 Moderation, 0444 Reactions | `message.tcl`, `message/` |
| 0245 The /me Command, 0393 Message Styling | `styling.tcl` |
| 0313 Message Archive Management, 0431 Full Text Search, 0441 Preferences | `mam.tcl` |
| 0426 Character Counting, 0428 Fallback Indication, 0461 Message Replies | `reply.tcl` |
| 0466 Ephemeral Messages | `ephemeral.tcl` |
| 0490 Message Displayed Synchronization | `mds.tcl` |
| 0491 WebXDC | `webxdc.tcl` |
| 0511 Link Metadata | `linkpreview.tcl` |
