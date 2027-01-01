# messages/message: the parts of the message module

`../message.tcl` is being cut into parts that each own their state; it
sources them at its end and installs each as a component. Until the
cutting is over the module's own file holds the rest. What a message's body
and elements are read into, and written from, is in `content/`.

| file | what |
|---|---|
| `changes.tcl` | our corrections (XEP-0308), retractions (XEP-0424) and reactions (XEP-0444) until the server has them: kept in the store, sent in the order of the chat's lines, put back when refused |
| `sync/` | the archives (XEP-0313) read after a connect |
| `ids.tcl` | whose stanza-ids are believed, what is taken on trust until they have answered (XEP-0359); after it pure procs: the ids we make, a stored stanza's, whether two copies are one message |
| `sender.tcl` | who sent a room's message, whether it is ours, and who may change it |
| `stamps.tcl` | when a stanza that came was sent: whose <delay/> is believed, in the offline and resume windows and a room's join history |
| `strangers.tcl` | who is a stranger, the domains and rooms we know, what the rule kept out and how it comes once the user says yes |
| `unlisted.tcl` | events of rooms (MUC/Sub) that no list of our subscriptions names yet |
| `sending.tcl` | a line of ours from the call to the wire: what it answers, a caption, a place, a card, a sticker, buttons, a link's preview |
| `compose.tcl` | the stanza of a message of ours, the first time and each time after; what goes in an envelope and what beside it |
| `roomlost.tcl` | a room's line that was acked, then refused with the app dead: looked for in the room's archive after a restart, sent again |
| `roompace.tcl` | how fast a room takes our messages: what one refused for now (type wait) waits, then goes one by one |
| `replies.tcl` | what a reply of ours names and quotes (XEP-0461), and the quote of one that could not leave yet |
| `shares.tcl` | how a file is told of in a message (XEP-0385, XEP-0447, XEP-0448): in the clear, in an envelope, beside a ciphertext |
| `sealing.tcl` | which encryption a message or a file goes under, by the chat as it is now, and who makes it; the last gates |
| `sealedonly.tcl` | `require_encryption`: what goes encrypted or not at all, kept over restarts and retries |
| `writers.tcl` | who writes a chat's messages: the message module, a secret chat's module, one whose own events its lines are, or one that carries the chat |
| `lobby.tcl` | what waits until a room has said what it is (mux-0 6.4): rows whose stamp may yet fall to the clear, uploads not begun |
| `pmchats.tcl` | a room's private chat follows its occupant from nick to nick |
| `sealedsignals.tcl` | receipts (XEP-0184) and markers (XEP-0333) that go sealed where they can: held for their keys, given up on |
| `tickwait.tcl` | a sealed receipt or marker that waits a moment, and is not sent when another device of ours, or a later marker, has said it |
| `roominvites.tcl` | invitations to a room as rows of the history (XEP-0045, XEP-0249): which chat one is filed in, two of one room made one, what each reads once we are in or out |
| `callanswers.tcl` | invites to a call as rows of the history and what is answered to them (XEP-0482): who may answer which, and what the row reads then |
| `callrows.tcl` | rows this device writes into a chat itself, nobody's message: a call that ended, the notice of an OMEMO 0.3 session |
| `tidying.tcl` | what an older version left in the store, put right once: a room's password in its invite, a room's chat filed as a person's, corrections counted as unreadable |
| `chatthreads.tcl` | a chat's threads (XEP-0201): their list, the thread a message opens, a thread's title, and that any of it moved |
| `searches.tcl` | a search of the messages, stored ones and the archive (XEP-0431): what a hit is and where it matched |
| `pages.tcl` | a page of a chat for the host: the store's, and where a hole ends it the archive's (XEP-0313); a jump, a message by its id, the media browser, the tags a host cancels by |
| `chatstates.tcl` | who is typing, theirs told and ours sent (XEP-0085), and which chats take it |
| `markers.tcl` | receipts and markers (XEP-0184, XEP-0333): what the other side had and read of ours, who read a room, and what we tell them |
| `files/` | sending files: see its README |
| `kept.tcl` | a table a part keeps in the account's store for the next start |

Pure procs, with no state, called by their bare names:

| file | what |
|---|---|
| `bounded.tcl` | a dict held to its newest entries |
| `chatjid.tcl` | what a chat's address says: a room, a private chat in one, a person; and who an author is in each |
| `stanzas.tcl` | a message as a tree: a stored one parsed again, two copies compared |
| `occupantid.tcl` | who an occupant is by the room's word (XEP-0421) |
| `reactions.tcl` | what a reaction may be (XEP-0444) |
| `envelopes.tcl` | the envelopes we make, what a stanza says beside one, a file's key or a clear link in a row |
| `retractions.tcl` | the tombstone an archive keeps in a message's place (XEP-0424, XEP-0425) |
