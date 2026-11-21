# https://ns.another.im/otr/0 — this device speaks OTR v3

Status: Implemented (since 1.2.0). Code: `tacky/xmpp/modules/otr.tcl`
(the constructor and `OnSetting` advertise it, `capable` and
`CapableResources` read it), `tacky/xmpp/modules/chatlist.tcl` (the row's
`otr_capable`).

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

The account advertises the feature while the installation setting
`otr_enabled` is on (unset is on), and withdraws it when the setting turns
to 0 (`otr.tcl` OnSetting): the caps hash changes, and peers learn it from
the next presence.

## Read

A contact's device online whose caps list the feature is `capable`; `otr
start` with the contact's bare JID asks the most available such device,
and only when none has it the most available device at all.

## Fallback

A peer without this feature may still speak OTR. Two signs are taken
instead:

- **The whitespace tag.** A plaintext message from a contact (not a room,
  not a carbon) whose body carries OTR's whitespace tag offering version 3
  marks the contact as speaking OTR (`otr.tcl` WhitespaceOffer,
  NoteTagged): remembered per bare JID in the account's store, module
  state `otr` key `tagged`, and kept.
- **The query.** With neither sign a client may send `?OTRv3?` anyway:
  any OTR client answers it; one without OTR shows the text.
