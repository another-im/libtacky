# files/direct: the parts of a direct transfer

`../jinglefile.tcl` is the facade: a file straight from device to device
(XEP-0234 over Jingle). A session is one record (`sessions.tcl`); the other
parts ask and write it there.

| file | what |
|---|---|
| `sessions.tcl` | a direct transfer's record, clocks and ends |
| `peers.tcl` | which device takes a file directly, and why none does |
| `offers.tcl` | a file of ours offered |
| `arrivals.tcl` | a file offered to us |
| `resume.tcl` | a file asked again, and a start kept |
| `bytes.tcl` | the bytes out and in, counted, judged, kept |
| `jet.tcl` | the file's key, sealed in the offer (OMEMO 2) |
| `switching.tcl` | from one transport to the next |
| `datachannel.tcl` | over a WebRTC data channel |
| `socks5.tcl` | over SOCKS5 |
| `inband.tcl` | over the stream itself (IBB) |
