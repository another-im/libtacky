# Contact cards (`urn:tacky:contact:0`)

| | |
|---|---|
| **Namespace** | `urn:tacky:contact:0` |
| **Status** | Reserved: in the API only, not on the wire. features.md: listed under the `urn:tacky:poll:0` row, 🔴 TODO |
| **Since** | libtacky v0.9.9-alpha6 (reserved; urn:tacky: name since v1.0.0-alpha7) |
| **Code** | `tacky/xmpp/modules/message.tcl:send_contact`, `tacky/xmpp/modules/reserved.tcl:tacky_not_implemented`; schema: `message send_contact`, `MessageContent.type` `contact` |
| **Disco feature** | none (never advertised while reserved; `tests/client/test_stubs_messaging.tcl` checks that no feature matches `urn:tacky:contact*`) |
| **Depends on** | RFC 5122 (the fallback URI) |

## 1. Purpose and requirements

Sharing a contact in a chat: a JID and a display name, shown by the receiver
as a card it can add. No XEP covers it. libtacky reserves
`urn:tacky:contact:0`, with the contact's `xmpp:` URI as the body a client
without the extension shows. The row the method will store has content type
`contact` with `jid` and `name`.

## 2. Version history

- Reserved at v0.9.9-alpha6 under an older prefix, as urn:libtacky:contact:0
  later in that release, and as urn:tacky:contact:0 since v1.0.0-alpha7.
  Nothing was ever sent under any of the names.

## 3. Wire format

None defined. `message send_contact` fails with `not implemented: message
send_contact (urn:tacky:contact:0; reserved in the API at 0.9.9-alpha6)`
(error code `TACKY NOT_IMPLEMENTED`), sends nothing and changes nothing
(`message.tcl:send_contact`).

Reserved arguments: `acc`, `jid` (the chat), `contact_jid` (the bare JID
shared), `name` (optional). It will answer the new row's id.

## 4. Node and configuration

Not applicable.

## 5. Processing

None.

## 6. Business rules

1. Nothing may be advertised or sent under this namespace until a
   specification replaces this page.
2. The fallback body is the contact's `xmpp:` URI.

## 7. Security considerations

To be written with the format. A card is the sender's claim: a receiver must
not treat the name it carries as verified, nor add the contact without the
user's action.

## 8. Interoperability

Other clients will see the `xmpp:` URI as text, which most render as a link.
