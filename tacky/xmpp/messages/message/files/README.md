# messages/message/files: sending files

What happens to a row of ours that carries files, from the send to the
server's ack. Who may see a file is decided here: each file's head says
where, and in which order. The bytes are the folder `files/`'s, at the top.

| file | what |
|---|---|
| `httpupload.tcl` | a file goes up and its message out; encrypted or not at all |
| `hostupload.tcl` | a host puts a file up itself, or ahead of its message |
| `directs.tcl` | a file goes, or comes, straight from device to device |
| `albums.tcl` | several files as one album |
| `followups.tcl` | what follows a file: its caption, an album's sources |
| `forwarding.tcl` | a message sent on to another chat |
| `stickercopy.tcl` | the picture an encrypted sticker carries for readers without stickers |

| XEP | |
|---|---|
| 0234 Jingle File Transfer | `directs.tcl` |
| 0297 Stanza Forwarding | `forwarding.tcl` |
| 0363 HTTP File Upload | `httpupload.tcl`, `hostupload.tcl` |
| 0367 Message Attaching | `followups.tcl` |
| 0447 Stateless File Sharing | `albums.tcl` |
| 0449 Stickers | `stickercopy.tcl` |
