# Polls (`https://ns.another.im/poll/0`): superseded

| | |
|---|---|
| **Namespace** | `https://ns.another.im/poll/0` |
| **Status** | Removed: superseded by `urn:fluux:poll:0` ([poll-fluux-0.md](poll-fluux-0.md)) at v1.2.0 |
| **Since** | v1.1.5 to v1.1.21 (reserved in the API since v0.9.9-alpha6) |

libtacky's own polls (a `<poll/>` with numbered options, bodyless `<vote/>`
messages naming the poll, the author's XEP-0308 corrections closing it or
bringing a gateway's results) were replaced at v1.2.0 by ProcessOne's
protocol, whose votes are XEP-0444 reactions, by the user's ruling of
2026-11-02 ("Fluux only"). Since then libtacky neither writes nor reads
this namespace and does not advertise it: such a poll is the text of its
body and a vote nothing. A poll row stored by 1.1.x stays a poll, read
with the numbered emojis 1️⃣ to 9️⃣ and its closed results; its votes (the
`poll_vote` table) are dropped when the store opens, and a 1.1.x backup's
`<vote/>`s are skipped. The text of this specification as it was is in the
history of this file (v1.1.21).
