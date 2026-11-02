# Changes

## Unreleased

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
