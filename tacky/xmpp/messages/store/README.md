# messages/store: the parts of the message store

`../messagestore.tcl` is being cut into parts; it sources them after its
type. Until the cutting is over it holds the rest.

| file | what |
|---|---|
| `sql.tcl` | the columns of a row, the conditions statements share, the calls that run one |
| `holes.tcl` | holes: where history may be missing, and when two pages meet |
| `insert.tcl` | a message stored: is it a copy, where does it stand, its row |
| `paging.tcl` | a page of a chat |
| `threads.tcl` | threads (XEP-0201): roots, titles, unread |
| `fulltext.tcl` | search by words |
| `idlookup.tcl` | which row an id names |
| `sendstates.tcl` | how far a message of ours got |
| `readpoints.tcl` | how far we and a room's occupants have read |
| `expiry.tcl` | messages that disappear |
| `unread.tcl` | what is unread, and the notification policy |
| `reactionrows.tcl` | reactions, and which of two changes wins |
| `pollrows.tcl` | polls |
| `pendingpatches.tcl` | a change that came before its message |
| `copies.tcl` | what a copy from the archive tells of a row held |
| `revisions.tcl` | corrections, retractions, and what was said before |
| `rowmarks.tcl` | one column of a row set |
| `runs.tcl` | a day's unreadable messages as one row |
| `placeholders.tcl` | a message that cannot be read yet |
| `handover.tcl` | history from and for another device of ours |
| `captionrows.tcl` | captions, and what is still to attach |
| `removal.tcl` | clear, delete, put away; the files no row shows |
| `inviterows.tcl` | invitations as rows |
| `mediarows.tcl` | calls and media, across chats or of one |
| `chatrows.tcl` | the chat list's questions, and other facts of a chat |
| `cursors.tcl` | where a page of the archive starts |
| `dress.tcl` | a row as the message a host is given |
