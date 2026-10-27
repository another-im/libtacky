# Changes

## 1.2.0-beta1 (not yet tagged)

On 1.1.11 (develop 47df7fd7).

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

Rust
- The build image's Rust is 1.99.1 from rustup (it was Debian's 1.85), with
  llvm-tools for coverage; the wasm build keeps 1.85.1, the newest that
  links with Debian's emscripten. The Windows image moves from 1.98.1 to
  1.99.1.
- The crates still claim `rust-version` 1.85 (a host's wasm build uses it);
  every lock file is `cargo update`d within semver and that floor, the
  dev-only time 0.3.55 and rcgen 0.14.10 past it (RUSTSEC-2026-0009 retired;
  the tests need 1.88).
- Left at their majors: hickory-resolver 0.24 and the RustCrypto stack with
  crypto-bigint 0.6 (see audit.toml).
