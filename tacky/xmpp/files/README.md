# files

Sharing files and sending them.

| file | |
|---|---|
| `file.tcl` | upload, download, the encryption of a file, what is kept on disk |
| `io.tcl` | bytes on disk, and their hashes |
| `names.tcl` | a file's name: shown, stored, its kind and type |
| `urls.tcl` | what a file's url is and what is in it |
| `datauris.tcl` | the small picture in a message, as a `data:` URI |
| `trustedsenders.tcl` | whose files are fetched unasked, a list all devices share |
| `autofetch.tcl` | whether a file is fetched by itself |
| `uploadservice.tcl` | XEP-0363: the service, a slot, a file deleted there |
| `drawnthumbs.tcl` | small pictures a host drew, kept |
| `hashes.tcl` | what a share said its file hashes to, and the verdict |
| `atrest.tcl` | a file on disk: where, sealed or not, its key, its end |
| `sweep.tcl` | the walk that seals or opens every kept file |
| `reading.tcl` | a kept file described, read, exported, opened elsewhere |
| `transfers.tcl` | every transfer under way: its record, watch, waiters, end |
| `downloads.tcl` | a download up to its bytes in a .part |
| `landing.tcl` | arrived bytes opened, judged, kept |
| `staging.tcl` | temporary files of uploads, and a crash's litter |
| `uploads.tcl` | an upload from a file to its url |
| `jinglefile.tcl` | a file straight from device to device; its parts are in `direct/` |
| `s5b.tcl` | its way over SOCKS5 |
| `ibb.tcl` | its slowest way, inside the stream |
| `share.tcl` | the files a message names, read and written (package `tacky::xmpp`, no module) |
| `stickers.tcl` | sticker packs |

| XEP | |
|---|---|
| 0047 In-Band Bytestreams, 0261 Jingle IBB Transport | `ibb.tcl` |
| 0065 SOCKS5 Bytestreams | `s5b.tcl` |
| 0234 Jingle File Transfer, 0260 Jingle SOCKS5 Bytestreams Transport, 0343 WebRTC Data Channels in Jingle, 0391 Jingle Encrypted Transports, 0396 JET-OMEMO | `jinglefile.tcl` |
| 0264 Thumbnails | `datauris.tcl` |
| 0300 Hashes | `file.tcl`, `io.tcl` |
| 0363 HTTP File Upload | `file.tcl` |
| 0448 Encrypted File Sharing, 0454 OMEMO Media Sharing | `file.tcl`, `urls.tcl` |
| 0103 URL Address Information, 0385 SIMS, 0446 File Metadata, 0447 Stateless File Sharing | `share.tcl` |
| 0449 Stickers | `stickers.tcl` |
