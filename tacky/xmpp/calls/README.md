# calls

Calls, one to one and in groups. Over 5,000 lines of code for now: `calls.tcl`; it is being cut into parts.

| file | |
|---|---|
| `calls.tcl` | a call: ringing, answering, holding, video, screen |
| `record.tcl` | the record of every call under way: its fields, who writes each, and the calls lately over |
| `tier.tcl` | what a locked phone's client answers another way than the full one |
| `signalling.tcl` | the stream or a driver (a Matrix chat, a mail contact): whose words a call goes by |
| `clock.tcl` | how long a call waited before it reached us; the two clocks |
| `mixer.tcl` | what the mixer of a call says of it |
| `category.tcl` | whether a video of a call is a camera or a screen |
| `pagereports.tcl` | what the page's media engine reports of a call |
| `overview.tcl` | the calls there are, how one runs, those there were |
| `candidates.tcl` | the ICE candidates of a call, ours and theirs |
| `holdmute.tcl` | hold and mute, ours and theirs |
| `pictures.tcl` | our camera and screen, the pictures that come, a call's devices |
| `peerconnection.tcl` | a call's peer connection: the media engine's side of it |
| `legs.tcl` | the legs of a group call: what is asked of `groupcall.tcl`, whose they are |
| `ending.tcl` | how a call ends: what the peer, the host and the history are told, and in what order |
| `openings.tcl` | our `<propose/>` and `<proceed/>`, and their wait for our own OMEMO list |
| `callers.tcl` | who calls: a caller judged, and what waits for the roster to judge him by |
| `emoji.tcl` | the emoji of a call two people compare, and a gateway's in their place |
| `elsewhere.tcl` | what the archive and our other devices say of a call |
| `fingerprints.tcl` | whether a call is sealed with OMEMO; its DTLS fingerprints sealed, opened and judged |
| `renegotiation.tcl` | a video added to a running call or taken off it, by us or by them |
| `jinglenodes.tcl` | Jingle nodes and SDP taken apart and put together |
| `jingleseal.tcl` | the OMEMO seal of a DTLS fingerprint, both ways |
| `groupcall.tcl` | a call of many, each connected with each |
| `livekit.tcl` | a call over a LiveKit server; its engine, which ../mux and ../networks/matrix use |
| `meetings.tcl` | a link to a meeting on some web service |
| `jinglesdp.tcl` | Jingle to SDP and back |
| `jinglecategory.tcl` | what a stream shows: a camera or a screen |
| `coin.tcl` | who is in a call that somebody mixes |
| `media.tcl` | which media engine the process uses |
| `audio.tcl` | microphones and speakers |
| `video.tcl` | cameras |

| XEP | |
|---|---|
| 0166 Jingle, 0353 Jingle Message Initiation | `calls.tcl` |
| 0167 Jingle RTP Sessions, 0176 Jingle ICE-UDP, 0293 RTP Feedback, 0294 RTP Header Extensions, 0320 DTLS-SRTP in Jingle, 0338 Jingle Grouping, 0339 Source-Specific Media | `jinglesdp.tcl` |
| 0272 Muji, 0482 Call Invites | `groupcall.tcl` |
| 0298 Coin | `coin.tcl` |
| 0483 HTTP Online Meetings | `meetings.tcl` |
| 0507 Jingle Content Category | `jinglecategory.tcl` |

The engines themselves are tacky/media.
