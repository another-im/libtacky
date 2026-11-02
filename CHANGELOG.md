# Changes

## Unreleased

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
