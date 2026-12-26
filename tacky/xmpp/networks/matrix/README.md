# matrix

What only a Matrix gateway has. Its encryption is ../../encryption/olm.

| file | |
|---|---|
| `matrixgateway.tcl` | which domain is a gateway and which the account's own, its rooms' facts, whether and how a chat of its is called; what the encryption asks (../../encryption/olm/bridge.tcl) |
| `matrixbackup.tcl` | the key backup on the Matrix server |
| `matrixcall.tcl` | calls with one Matrix user |
| `matrixrtc.tcl` | group calls (Element Call), over ../../calls/livekit.tcl |
