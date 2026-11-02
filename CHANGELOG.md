# Changes

## Unreleased

Apps, payments and meetings
- XEP-0491 WebXDC (WIP): `webxdc send_app` sends a .xdc under a fresh
  thread (the app_id); a received app's row has `media` `webxdc` beside
  `file`; state updates are sent (`send_update`, now with `info`,
  `document` and `summary`), filed per instance and told as
  `webxdc <Update>` (WebxdcUpdate gains `info`, `document`, `summary`,
  `timestamp`, `is_own`); realtime data is sent (`send_realtime`) and told
  live as `<Realtime>`. `message media -kind webxdc`.
- XEP-0518 Payment Required (WIP), as the payer: a refusal with an invoice
  is held and told as `payment <InvoiceRequired>` (a message row fails
  `payment-required`); `pay` retries the refused stanza with the proof,
  `get_invoice` asks ahead; `<PaymentPending>` and `<Receipt>`;
  `urn:xmpp:payment:0` is advertised.
- XEP-0483 HTTP Online Meetings (WIP): `meetings services` and `create`
  ask the server for a meeting link; `invite`, `accept`, `reject`, `leave`
  and `retract` send XEP-0482 invitations and answers; `<Invited>`,
  `<Answered>` and `<Retracted>`; a meeting invitation's OOB link is no
  file attachment; `urn:xmpp:http:online-meetings:invite:0` is advertised.
