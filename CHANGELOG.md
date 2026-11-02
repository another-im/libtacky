# Changelog

## Unreleased

- Group calls on the datachannel backend send the camera to every participant: rtc-mv shares one capture of a camera among every sender on it (a V4L2 device takes one streaming owner, so the camera reached the first leg only), and libtackymedia declares `sharedCapture`.
- XEP-0166 for file transfers: a `session-info` with a payload a transfer does not know is refused `unsupported-info` (an empty one, a ping, acked); a responder's `transport-replace` crossing the initiator's own is refused `tie-break`, the initiator's staying in charge. The XEP-0166 row is MOSTLY.
- Calls and group calls checked against Dino's, Movim's and Conversations' sources (unit tests in Dino's and Movim's wire shapes; tests/interop/calls.md says what was checked and how to run a live call); the gap found: a peer's `content-add` (how Dino and Conversations add video to an audio call) is still rejected.
