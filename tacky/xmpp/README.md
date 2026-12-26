# tacky/xmpp

The XMPP of libtacky, in folders by what a file is for. Each folder's
README.md says what every file is and which XEP is where. A name in brackets
is the module's, where it is not the file's: `lockedinbox.tcl` (callinbox) is
`$client callinbox` and the type `tacky_callinbox`.

| folder | |
|---|---|
| `base/` | addresses, XML nodes, forms, errors, the log |
| `session/` | the stream: connect, sign in, resume |
| `store/` | what this device keeps, and its lock |
| `client/` | the installation, and the client of one account |
| `account/` | signing up and in, invitations, the server |
| `discovery/` | what an address is and can do; PubSub |
| `encryption/` | OMEMO, OpenPGP, OTR, MTProto, Olm and Megolm |
| `devices/` | what one person's devices share |
| `messages/` | messages, the archive, the list of chats |
| `notify/` | notices, push, mutes, the locked phone |
| `rooms/` | rooms and bookmarks |
| `people/` | contacts, presence, profiles, posts |
| `files/` | sharing and sending files |
| `calls/` | calls |
| `mux/` | MUX: rooms with channels and voice |
| `networks/` | what only one foreign network's gateway has: Telegram, Matrix, Delta Chat |
| `services/` | a component (XEP-0114) and a room service of one's own; no client in them |

- `xmpp.tcl` is the package `tacky::xmpp`: what needs no session and no client.
- `pkgIndex.tcl` names the other packages.
- `modules.tcl` lists the modules a client loads. A new file has its line
  there, if it is a module, and in its folder's README.

The aim is that `base` needs no other folder, and `session` and `store` need
only `base`. It is not so yet: `base/bob.tcl`, `base/log.tcl` and much of
`store` still call upwards. A file has at most 10,000 lines of code
(tests/client/test_layout.tcl).

A module cut into parts has a type for each, and a part touches no variable
but its own: tests/client/test_parts.tcl reads every method for one that is
another type's, and for a local with the name of a component.
