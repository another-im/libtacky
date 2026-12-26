# Contact cards (`https://ns.another.im/contact/0`)

| | |
|---|---|
| **Namespace** | `https://ns.another.im/contact/0` (an element on a `<message/>`, and a disco feature) |
| **Status** | Implemented |
| **Since** | v1.1.5 (reserved in the API since v0.9.9-alpha6; https://ns.another.im/ name since v1.3.0-beta4, the `urn:` one of README.md's rename table from v1.0.0-alpha7) |
| **Code** | `tacky/xmpp/messages/content.tcl` (`content::contact_node`, `contact_body`, `contact_card`, `parse_contact`), `tacky/xmpp/messages/message.tcl` (`send_contact`, ParseMessage's hook), `tacky/xmpp/messages/store/dress.tcl` (RowToDict: content `contact`); schema: `message send_contact`, `MessageContent` `contact` |
| **Disco feature** | `https://ns.another.im/contact/0`: this client reads cards |
| **Depends on** | RFC 6121, RFC 5122 (the `xmpp:` URI of the fallback), XEP-0428 |

## 1. Purpose and requirements

Sharing a person in a chat: a JID, a name and phone numbers, shown by the
receiver as a card with "Message" and "Add contact". No XEP covers it.
Telegram's shared contacts (a phone number, a name, perhaps a user id) cross a
gateway in this form.

Requirements:

- A client without the extension shows readable text with the JID as a link.
- The card is the sender's claim: nothing is added to the roster without the
  user's action, and the name is never taken for a verified name.

## 2. Version history

- Reserved at v0.9.9-alpha6 (nothing was ever sent), defined at v1.1.5.

## 3. Wire format

```xml
<message type='chat' to='alice@example.org' id='a1'>
  <body>👤 Reed Bauer
+49 30 1234567
xmpp:4711@telegram.example.org</body>
  <contact xmlns='https://ns.another.im/contact/0' jid='4711@telegram.example.org' name='Reed Bauer'>
    <tel>+49 30 1234567</tel>
  </contact>
  <fallback xmlns='urn:xmpp:fallback:0' for='https://ns.another.im/contact/0'/>
</message>
```

- `<contact/>` is a direct child of the message (inside the XEP-0420 envelope
  under OMEMO 2, where every content element goes).
- `jid` (optional): a bare JID. `name` (optional): at most 256 characters.
  `<tel/>` (0 to 8): a phone number as text, at most 64 characters each.
- At least one of `jid` and `<tel/>` is present.
- The body is the fallback, marked whole by XEP-0428: `👤 ` and the name (or
  the JID when there is no name), then each phone on a line, then
  `xmpp:<jid>` when there is a JID.

## 4. Processing

Sender (`message send_contact -acc -jid CHAT ?-contact_jid J? ?-name N? ?-tel {..}?`):
the row is stored first and sent as `send` is (retried, encrypted); its
content is `contact {jid name tel}`.

Receiver: a message with a `<contact/>` that has a valid bare `jid` or at
least one `<tel/>` is stored with content `contact`. A `jid` that is not a
valid bare JID is dropped (the card keeps its phones; with none it is plain
text). A name over 256 characters is cut, phones past the eighth ignored.
The body is kept as it came, for search and for a host that draws no card.

## 5. Business rules

1. Nothing in a card is acted on without the user: no subscription, no
   roster change, no vCard fetch of the JID.
2. The card's name is shown as the sender's word ("shared by …").

## 6. Security considerations

A card is the sender's claim. A JID in it can name anyone; a gateway user's
JID names whoever the gateway says. A host that offers "Add contact" sends
the ordinary subscription request the user would have sent by hand.

## 7. Interoperability

Other clients show the fallback body: the name, the phones, and the
`xmpp:` URI most render as a link. A Telegram gateway can bridge Telegram's
shared contacts both ways in this form.
