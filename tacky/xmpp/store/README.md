# store

What this device keeps: the databases and their lock, the settings, backups, and what is imported from elsewhere.

| file | |
|---|---|
| `storage.tcl` | lock and unlock, the PIN and the device key, the two tiers (the wire module `storage`) |
| `setting.tcl` | the settings of the installation and of each account |
| `backup.tcl` | the portable backup: the whole installation in one file, plain or sealed |
| `conversations-import.tcl` (cebimport) | a Conversations backup (.ceb) read into an account |
| `cleanup.tcl` | throws away, once, what the 1.3 betas kept |
| `keypair.tcl` | a key pair for one purpose, made once and kept |
| `appdirs.tcl` | where config, data and cache lie on each system |

| XEP | |
|---|---|
| 0227 Portable Import/Export | `backup.tcl` |

The databases themselves are tacky/core/storage.tcl, the key vault tacky/core/keyring.tcl.
