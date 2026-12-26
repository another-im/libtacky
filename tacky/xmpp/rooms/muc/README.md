# rooms/muc: the parts of the room module

`../muc.tcl` is being cut into parts; it sources them at its end and
installs each as a component. Until the cutting is over its own file holds
the rest: the record of a room we are in, and what still reads it.

| file | what |
|---|---|
| `roomadmin.tcl` | what owners, admins and moderators do: roles, affiliations, the lists, the configuration, registration, the room's avatar (XEP-0045, XEP-0486) |
| `service.tcl` | our server's room service found, and a hidden room made there |
| `membership.tcl` | who joined, left or was put out, as rows of the chat |
| `selfping.tcl` | whether a room still has us (XEP-0410) |
| `ownpresence.tcl` | our presence in the rooms and our nick there |
| `invites.tcl` | invitations, sent and received (XEP-0045, XEP-0249) |
| `stay.tcl` | what we are in a room, and how a stay or a join of it ends |
| `join.tcl` | a join, from its asking to the room's answer, and the leave |
| `streams.tcl` | what the end and the return of a stream do to the rooms |
| `occupantids.tcl` | whose an occupant id is, and those that change hands (XEP-0421) |
| `absent.tcl` | who belongs to a room and is not in it |
| `subscribernicks.tcl` | who writes to a room under a nick and is not in it, by its list of subscribers (MUC/Sub) |
| `people.tcl` | the people of a room as a host lists them |
| `gate.tcl` | what is written to a room, and when it may go |
| `roomincoming.tcl` | a room's message sorted to who it is for, and a room's errors |
| `followed.tcl` | a room followed over MUC/Sub and not joined |
| `roominfo.tcl` | what a room is, by its own word: whether it is one, private or open, and who may read it |
