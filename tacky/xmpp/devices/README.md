# devices

What one person's devices share, and how they come to trust each other.

| file | |
|---|---|
| `sync.tcl` | the store all devices of the account keep together (sync-0.md) |
| `pte.tcl` | the wrapper of an encrypted PubSub item |
| `seal.tcl` (pte_seal) | our way to seal what is in it, for our own devices |
| `verify.tcl` | comparing two devices of one's own (verify-0.md) |
| `link.tcl` (omemolink) | a new device linked by a QR code, verified by the same scan |
| `devicehistory.tcl` (history) | asking another device for old messages this one cannot read (history-0.md) |
| `clientaccess.tcl` (clients) | the clients signed in to the account, and shutting one out |

| XEP | |
|---|---|
| 0477 Pubsub Targeted Encryption | `pte.tcl`, `seal.tcl` |
| 0494 Client Access Management | `clientaccess.tcl` |
