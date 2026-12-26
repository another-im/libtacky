# rooms

Rooms, and the bookmarks that keep them. `muc.tcl` is being cut into parts (`muc/`).

| file | |
|---|---|
| `muc.tcl` | join and leave, who is there, roles, settings, private messages |
| `mucsub.tcl` | a room's messages without being in it |
| `bookmarks.tcl` | the rooms of the account, and which to join by itself |
| `spaces.tcl` | rooms grouped by a server |
| `hats.tcl` | titles a room gives its people |
| `mentionnotice.tcl` (mucmention) | a room's word that somebody named us there |
| `affiliationversions.tcl` (mucaffver) | a room's long member list, only what changed of it |
| `roominvite.tcl` (muctoken) | a link that lets its holder in |
| `captcha.tcl` | the question a room or a server asks of a stranger |

| XEP | |
|---|---|
| 0045 Multi-User Chat, 0249 Direct Invitations, 0410 Self-Ping, 0421 Occupant IDs, 0486 MUC Avatars | `muc.tcl` |
| 0048 Bookmarks, 0049 Private XML Storage, 0402 PEP Native Bookmarks, 0469 Pinning | `bookmarks.tcl` |
| 0158 CAPTCHA Forms | `captcha.tcl` |
| 0317 Hats | `hats.tcl` |
| 0452 Mention Notifications | `mentionnotice.tcl` |
| 0463 Affiliations Versioning | `affiliationversions.tcl` |
| 0488 Token Invite | `roominvite.tcl` |
| 0503 Server-side Spaces | `spaces.tcl` |

MUC/Sub is ejabberd's own; MUX rooms with channels are in ../mux.
