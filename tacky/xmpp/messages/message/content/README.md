# messages/message/content: what a message carries

A file an element, its number in the first line: how it is read into the
row, and how it is written. No state here, and nothing is sent.

| file | what |
|---|---|
| `parse.tcl` | the whole message read into its row: the order, what of the body each element takes away. A part (`tacky_message_parse`); start here |
| `words.tcl` | the body's words: what it may hold, its links, where a search matched |
| `fallback.tcl` | XEP-0428 Fallback Indication, the whole body's |
| `mentions.tcl` | XEP-0513 Explicit Mentions |
| `references.tcl` | XEP-0372 References: a mention's older form |
| `mentionuri.tcl` | the uri of a mention (RFC 5122) |
| `mentionspans.tcl` | mentions as places in a body: checked, moved, kept through a correction |
| `captions.tcl` | XEP-0367 Message Attaching: words for an earlier message's files |
| `forwards.tcl` | XEP-0297 Stanza Forwarding: what of a row goes with it |
| `spoilers.tcl` | XEP-0382 Spoiler messages |
| `silent.tcl` | a message announced quietly (https://ns.another.im/hints/0) |
| `location.tcl` | XEP-0080 User Location: a shared place |
| `quickresponses.tcl` | XEP-0439 Quick Responses: buttons |
| `webappmarks.tcl` | which buttons open a web app (https://ns.another.im/mtproto/1) |
| `owncontent.tcl` | service messages, cards and polls in a row |
| `invitations.tcl` | XEP-0249 Direct MUC Invitations, and a room's own (XEP-0045 7.8.2) |
| `callinvites.tcl` | XEP-0482 Call Invites, and a meeting's links (XEP-0483) |

Files a message shares:

| file | what |
|---|---|
| `attachments.tcl` | a row's attachments, whichever form brought them |
| `sfs.tcl` | XEP-0447 Stateless file sharing |
| `sims.tcl` | XEP-0385 Stateless Inline Media Sharing |
| `oob.tcl` | XEP-0066 Out of Band Data |
| `filemetadata.tcl` | XEP-0446 File metadata element |
| `thumbnails.tcl` | XEP-0264 Jingle Content Thumbnails |
| `bobdata.tcl` | XEP-0231 Bits of Binary: the bytes the message brings itself |
| `animation.tcl` | a GIF, or a clip drawn as one (https://ns.another.im/animation/0) |
| `directfile.tcl` | XEP-0358 Publishing Available Jingle Sessions: a file sent from device to device |
| `stickershare.tcl` | XEP-0449 Stickers, in a message |
