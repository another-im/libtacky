# Changes

## 1.2.0-beta1 (not yet tagged)

On 1.1.21 (84cbed8b).

Secret chats
- OTR stanzas carry `urn:tacky:push-hint:0` `<no-push kind='otr'/>`, so no
  push service learns when a secret chat talks; OtrState gains `smp` and
  `smp_question`, ChatEntry `otr_fingerprint_changed`.
- MTProto secret chats directly between two XMPP devices, experimental
  (`urn:tacky:mtproto-direct:0`): `mtproto start` on an ordinary contact,
  `mtproto devices`, `mtproto verify`; ChatEntry `mtproto_direct`,
  `mtproto_direct_capable`, `mtproto_device`, `mtproto_verified`.

Tags
- TagFilter `chats` (always shown) and `exclude` (never shown), and the
  custom tags' order (`tags order`), for a folder editor.

Groups served by a gateway
- OMEMO is impossible in a gateway's room, and a room's first send waits
  until its service has said whether it is a gateway.
- A room error naming one of our messages fails that row.
- A reply to one of our messages counts as a mention.
- A room that answers `<gone/>` is tried once and not rejoined.
- Mention offsets count code points beyond the BMP.
- `muc` never takes a gateway's conference service as the MUC service.
- `muc search -jid ROOM -text T`: a room's members found by name
  (XEP-0055 at the room's JID, MucFound).

OMEMO and media
- OMEMO 2: an envelope's XEP-0420 `<time/>` more than a day after the
  stanza's time, or more than 30 days before a stamp the server vouches
  for, is refused as the `sce` placeholder (`tacky::xmpp::sce::unwrap`
  takes `-behind`).
- XEP-0448: an aes-128-gcm source (16-byte key, 12-byte iv) is read beside
  aes-256-gcm; aes-256-cbc-pkcs7 is still not read.
- XEP-0454: a kept file's new url becomes an `aesgcm://` link only when it
  is https, as an upload slot's already did.
- XEP-0128 / XEP-0232: the installation setting `software_info_public` (0 by
  default) puts a software information form (software and version, never the
  OS) in every account's disco#info, hashed into the caps ver; the disco
  module gains `disco remove form`.
- XEP-0453: schema/tacky.doap names every XEP's version (its row's, else
  tools/xep-versions.tsv, refreshed from xmpp.org's xeplist.xml by
  `tools/doap.py --refresh`) and the README's release.
- Feature table: XEP-0384, XEP-0420, XEP-0454, XEP-0128 and XEP-0453 MOSTLY;
  XEP-0232 new (WIP); XEP-0448 stays WIP.

Matrix (through a gateway that speaks `urn:tacky:matrix-e2e:0`)
- End-to-end encryption on the device: the crate `tacky-olm` (vodozemac's
  Olm, Megolm, SAS and Ed25519 behind a C ABI) bound as `tacky::olm`, the
  protocol package `tacky::xmpp::matrix` and the module `matrix`: DMs and
  rooms in Megolm (send, reply, edit, retract), placeholders decrypted in
  place when a key comes, key requests between our verified devices,
  cross-signing with the seeds synced sealed, SAS emoji verification.
  `matrix state`, `set_encrypted`, `members`, `devices`, `trust`,
  `verify_user`, `sas_*`, `own_keys`, `reset_cross_signing`,
  `request_keys`, `pull`; ChatEntry `matrix`; Message.encryption `matrix`,
  `unreadable` `matrix_key`; settings `matrix_e2e_enabled`,
  `matrix_encrypt_dms`. Not in the browser build.
- Reactions in encrypted Matrix chats (`m.reaction` inside Megolm both
  ways, taken back by redaction), no longer refused.
- Files in encrypted Matrix chats as Matrix's EncryptedFile, thumbnails
  and albums too, kept at rest as the attachment mode says.
- 1:1 calls with a Matrix user over the Matrix VoIP events (WIP).
- The module asks disco#info only of transports we are registered with.

- Group calls on the datachannel backend send the camera to every participant: rtc-mv shares one capture of a camera among every sender on it (a V4L2 device takes one streaming owner, so the camera reached the first leg only), and libtackymedia declares `sharedCapture`.
- XEP-0166 for file transfers: a `session-info` with a payload a transfer does not know is refused `unsupported-info` (an empty one, a ping, acked); a responder's `transport-replace` crossing the initiator's own is refused `tie-break`, the initiator's staying in charge. The XEP-0166 row is MOSTLY.
- Calls and group calls checked against Dino's, Movim's and Conversations' sources (unit tests in Dino's and Movim's wire shapes; tests/interop/calls.md says what was checked and how to run a live call); the gap found: a peer's `content-add` (how Dino and Conversations add video to an audio call) is still rejected.

Rust
- The build image's Rust is 1.99.1 from rustup (rustup-init 1.29.2, pinned
  by checksum; it was Debian's 1.85), with the llvm-tools coverage-rust now
  takes; the Windows image moves from 1.98.1 to 1.99.1. The same toolchain,
  with the wasm32-unknown-emscripten std, builds the wasm floor: Debian
  trixie's emscripten 3.1.69 (binaryen 120), which linked only a Rust up to
  1.85.1 there (a second toolchain until now), gives way to emsdk 6.0.13
  (LLVM, binaryen 133 and emcc pinned by the emsdk tag and its commit
  35659964), its cache complete with the zlib port and writable, so
  docker/in-image.sh seeds no copy of it any more; clang-19, which came in
  with Debian's emscripten, is installed by name for the fuzz targets. The
  wasm crates link there with -C panic=abort, as in the app's web image
  since 2026-11-02.
- The crates' `rust-version` is 1.91 (it was 1.85, for that 1.85.1 worker
  toolchain): one floor for libtacky and the app, which declares 1.91 too,
  above the 1.88 the tests already needed (time and rcgen). With it
  tacky-core's lock moves from icu 2.1 to icu 2.4 (icu_collections,
  _locale_core, _normalizer and _properties with their data, _provider) and
  idna_adapter 1.2.1 to 1.2.2, which need 1.86 to 1.88; nothing else moves
  between 1.88 and 1.91, and the other nine locks do not move. vodozemac
  0.11 (1.89) is now within the floor but stays at 0.10, an API change.
- Every lock file (the five crates' and their fuzz packages', ten) is
  `cargo update`d within semver and that floor, on 1.1.20's: aws-lc-rs
  1.19.0 with aws-lc-sys 0.47.0, tokio 1.54.1, hickory-resolver 0.24.4,
  webpki-roots 1.0.11, log 0.4.35, utf8_iter 1.1.0. The dev-only time
  0.3.55 and rcgen 0.14.10 (with yasna 0.6) are taken with
  `cargo update --precise` and stay there, so RUSTSEC-2026-0009 is
  retired. `make audit`: no advisory.
- No crate changes major version. Left at theirs: hickory-resolver 0.24
  (0.26 is async-only and reads Android's and Apple's DNS settings through
  their platform APIs) and the RustCrypto 0.10 generation with crypto-bigint
  0.6 (0.7 comes with rand_core 0.10, aes 0.9, sha2 0.11, curve25519-dalek 5
  and the rest; audit.toml keeps both advisories with their reasons).
- What 1.99.1 refuses or warns about, fixed with no behaviour change, all in
  tests and fuzz: explicit reborrows in tacky-omemo's tests/wipe.rs
  (dangerous_implicit_autorefs is deny), a for loop in tacky-crypto's
  tests/consumers.rs, two dead assignments in tacky-core's
  tests/cov_stream.rs, the fuzz package following Writer::stanza's Result.
