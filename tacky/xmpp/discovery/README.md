# discovery

What an address, a server or a service is and can do, and publishing (PubSub, PEP).

| file | |
|---|---|
| `disco.tcl` | asks what an entity is, and answers what we are |
| `caps.tcl` | the same without asking each time: hashes in the presence |
| `caps2.tcl` | their second form |
| `adhoc.tcl` | commands: running another's, offering our own |
| `search.tcl` | the services of a server, finding people, addresses on a gateway |
| `identify.tcl` | what an address that was typed in is: a person, a room, a service, nothing |
| `extdisco.tcl` | the STUN and TURN servers for a call |
| `pubsub.tcl` | nodes and their events, our own PEP service, publishing for the other modules |

| XEP | |
|---|---|
| 0030 Service Discovery, 0092 Software Version, 0128 Service Discovery Extensions, 0199 Ping, 0202 Entity Time | `disco.tcl` |
| 0050 Ad-Hoc Commands | `adhoc.tcl` |
| 0055 Jabber Search, 0100 Gateway Interaction | `search.tcl` |
| 0060 Publish-Subscribe, 0163 PEP, 0223 Private PEP storage | `pubsub.tcl` |
| 0115 Entity Capabilities, 0232 Software Information | `caps.tcl` |
| 0215 External Service Discovery | `extdisco.tcl` |
| 0390 Entity Capabilities 2.0 | `caps2.tcl` |
