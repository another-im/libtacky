# mux

MUX (https://ns.another.im/mux/0), our extension: a room with channels, voice and its own rights.

| file | |
|---|---|
| `mux.tcl` | rooms, channels, members, their rights and what each subscribes to |
| `roomway.tcl` | the ways into a room that are not XEP-0045's: invitations by a token, links, a guest's rejoin |
| `memberevents.tcl` | a room's own word on who joined, left or was renamed, as a notice in the chat |
| `muxvoice.tcl` | voice channels, over ../calls/livekit.tcl |
