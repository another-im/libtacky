# people

Contacts: who they are, whether they are there, what they show of themselves.

| file | |
|---|---|
| `roster.tcl` | the contact list, requests, invitations by link |
| `presence.tcl` (presencemod) | who is online, with which devices, since when |
| `blocking.tcl` | blocking, and reporting spam |
| `nick.tcl` | the name a person gives themselves |
| `avatar.tcl` | pictures of people |
| `vcard.tcl` | profiles |
| `color.tcl` | one colour for a name, the same in every client |
| `status.tcl` | one line of status, as every client can see it |
| `mood.tcl` | a mood |
| `activity.tcl` | what somebody is doing |
| `tune.tcl` | what somebody is listening to |
| `geoloc.tcl` | where somebody is |
| `pepstatus.tcl` | what those four share: the last word of each contact |
| `pepexpiry.tcl` | a status that ends by itself (pep-expiry-0.md) |
| `microblog.tcl` | public posts, comments and likes |
| `shareditems.tcl` (shared) | what we show to some contacts and not to others: a cover, a style |

| XEP | |
|---|---|
| 0012 Last Activity, 0319 Last User Interaction | `presence.tcl` |
| 0054 vcard-temp, 0292 vCard4 | `vcard.tcl` |
| 0080 User Location | `geoloc.tcl` |
| 0084 User Avatar, 0153 vCard-Based Avatars, 0222 Persistent Storage of Public Data via PubSub, 0398 Avatar to vCard Conversion | `avatar.tcl`, `vcard.tcl` |
| 0107 User Mood | `mood.tcl` |
| 0108 User Activity | `activity.tcl` |
| 0118 User Tune | `tune.tcl` |
| 0172 User Nickname | `nick.tcl` |
| 0191 Blocking Command, 0377 Spam Reporting | `blocking.tcl` |
| 0237 Roster Versioning, 0379 Pre-Authenticated Subscription | `roster.tcl` |
| 0277 Microblogging, 0470 Pubsub Attachments, 0472 Social Feed | `microblog.tcl` |
| 0392 Consistent Color Generation | `color.tcl` |
