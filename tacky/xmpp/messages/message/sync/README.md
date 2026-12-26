# messages/message/sync: the archives, read after a connect

XEP-0313, Message Archive Management: what came while we were away, and a
new account's past. Parts of the message module; `../../mam.tcl` asks the
archive, `../../messagestore.tcl` keeps the rows and the holes.

| file | what |
|---|---|
| `syncs.tcl` | the syncs in flight, each with its `<CatchupStarted>` and `<CatchupDone>`; whether a chat is still being read |
| `accountwalk.tcl` | the account's archive: its newest page, the walk forward from where the store ends, a new account's first walk, the gap before our presence |
| `roomwalks.tcl` | the joined rooms' own archives, a few at a time behind the account's |
| `chatpeek.tcl` | the newest page of each contact there is no row of |
| `archivepage.tcl` | one page filed: each result to its chat or dropped, and what the page proves |
| `walkstarts.tcl` | where a walk may go on from; the clocks; a wake's rows |
| `unreadspans.tcl` | where an archive is unread: a hole among the rows, or the archive's id where no place among them says it |
