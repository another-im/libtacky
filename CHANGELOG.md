# Changelog

## Unreleased

- XEP-0390 Entity Capabilities 2.0 spoken beside XEP-0115: our sha-256 and sha3-256 hash set in presence, its hash nodes answered, peers' sets read first, verified and cached (`our_caps.hashes` in `account server_info`).
- XEP-0495 Happy Eyeballs: with the setting `happy_eyeballs` "1" the targets of each SRV priority are resolved and raced together (RFC 8305 order and delays) before the next priority; `tacky_stream_config_t` gains `happy_eyeballs` at its end (the struct grows from 168 to 176 bytes).
