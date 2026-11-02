# Changelog

## Unreleased

- XEP-0390 Entity Capabilities 2.0 spoken beside XEP-0115: our sha-256 and sha3-256 hash set in presence, its hash nodes answered, peers' sets read first, verified and cached (`our_caps.hashes` in `account server_info`).
- XEP-0495 Happy Eyeballs: with the setting `happy_eyeballs` "1" the targets of each SRV priority are resolved and raced together (RFC 8305 order and delays) before the next priority; `tacky_stream_config_t` gains `happy_eyeballs` at its end (the struct grows from 168 to 176 bytes).
- XEP-0509 Initial Authentication Pipelining: with the setting `iap` "1" a redial sends its SASL2 authentication with the stream open where an earlier stream advertised a config version, and authenticates again on a mismatch.
- XEP-0450 Automatic Trust Management over XEP-0434 trust messages (per account, off by default): `omemo set_auto_trust`, `auto_trust`, `trust_uri`, `apply_trust_uri` and `<TrustSynced>` are no longer stubs; trust messages are sent on a manual verification and applied from authenticated devices.
- XEP-0147: `account parse_uri` reads every query type of the registry (message, join, invite, subscribe, command, disco, pubsub, trust-message and the rest) with its registered keys in the new XmppLink `params`.
- XEP-0156: the JSON host-meta (`/.well-known/host-meta.json`) is asked, native and in the browser, when the XML one is not there or names no wss:// endpoint.
