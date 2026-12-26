# https://ns.another.im/otr/0 — this device speaks OTR v3

> **Removed in 1.4.0.** libtacky neither advertises nor reads this
> feature: XEP-0378's `urn:xmpp:otr:0` (advertised and read since 1.4.0)
> says the same. A 1.3.10 device advertises only ours, so it is no longer
> `otr_capable` from its caps; its whitespace tag still marks it, and a
> bare `otr start` asks its most available device. The rest of this file
> describes the feature as 1.2.0 to 1.3.10 used it.

Status: Removed in 1.4.0 (implemented since 1.2.0). Code:
`tacky/xmpp/encryption/otr/otr.tcl` (`NS_CAPS`: XEP-0378's feature only),
`tacky/xmpp/messages/chatlist.tcl` (the row's `otr_capable`).

## XEP-0378

XEP-0378 (OTR Discovery, 0.1, Deferred) defines one disco feature,
`urn:xmpp:otr:0`, for "this entity supports OTR". It does not say which
OTR version; that is left to OTR's own negotiation, as it is here. Since
1.4.0 a device advertises only

    <feature var='urn:xmpp:otr:0'/>

and a peer's device whose caps carry it counts as taking OTR. The rest of
this file describes ours as it was, which meant version 3 only.

A disco feature, nothing more: a device whose XEP-0030 disco#info (and so
its XEP-0115 caps hash) lists

    <feature var='https://ns.another.im/otr/0'/>

takes OTR version 3 secret chats as XEP-0364 carries them: an `?OTRv3?`
query, or a D-H Commit, sent `type='chat'` to that full JID is answered by
the key exchange once its user accepts. Only version 3 is meant; the
version a session uses is still OTR's own negotiation.

## Why

OTR has no discovery of its own: a client learns the peer speaks it only
by asking (the query, which a client without OTR shows as text) or from
the whitespace tag OTR appends to a plaintext message. A front end that
offers more than one kind of secret chat wants to know, before it sends
anything, which kind the peer takes.

## Sent

The account advertises the feature, with XEP-0378's, while the
installation setting `otr_enabled` is on (unset is on), and withdraws both
when the setting turns to 0 (`otr.tcl` OnSetting): the caps hash changes, and peers learn it from
the next presence.

## Read

A contact's device online whose caps list the feature or XEP-0378's is
`capable`; `otr
start` with the contact's bare JID asks the most available such device,
and only when none has it the most available device at all.

## Fallback

A peer with neither feature may still speak OTR. Two signs are taken
instead:

- **The whitespace tag.** A plaintext message from a contact (not a room,
  not a carbon) whose body carries OTR's whitespace tag offering version 3
  marks the contact as speaking OTR (`otr.tcl` WhitespaceOffer,
  NoteTagged): remembered per bare JID in the account's store, module
  state `otr` key `tagged`, and kept.
- **The query.** With neither sign a client may send `?OTRv3?` anyway:
  any OTR client answers it; one without OTR shows the text.
