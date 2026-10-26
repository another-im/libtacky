# Dice (`urn:tacky:dice:0`)

| | |
|---|---|
| **Namespace** | `urn:tacky:dice:0` (an element on a `<message/>`, and a disco feature) |
| **Status** | Implemented |
| **Since** | v1.1.5 |
| **Code** | `tacky/xmpp/modules/content.tcl` (`content::dice_range`, `dice_node`, `dice_body`, `roll`, `parse_dice`), `tacky/xmpp/modules/message.tcl` (`send_dice`, ParseMessage's hook), `tacky/xmpp/modules/message.tcl` (ParseCorrection: a re-roll), `tacky/xmpp/modules/messagestore.tcl` (content `dice`) |
| **Disco feature** | `urn:tacky:dice:0` |
| **Depends on** | XEP-0428, XEP-0308 (a gateway's re-roll) |

## 1. Purpose

Telegram's animated dice (🎲 🎯 🏀 ⚽ 🎳 🎰) in an XMPP chat: a die and its
value. The value is the sender's word, as any message is.

## 2. Version history

- v1.1.5: first version.

## 3. Wire format

```xml
<message type='chat' to='bob@example.net' id='d1'>
  <body>🎲 4</body>
  <dice xmlns='urn:tacky:dice:0' emoji='🎲' value='4'/>
  <fallback xmlns='urn:xmpp:fallback:0' for='urn:tacky:dice:0'/>
</message>
```

| emoji | values |
|---|---|
| 🎲 🎯 🎳 | 1–6 |
| 🏀 ⚽ | 1–5 |
| 🎰 | 1–64 |

These are Telegram's ranges. The body is the emoji, a space and the value,
marked whole as the fallback.

## 4. Processing

- Sender (`message send_dice -acc -jid CHAT -emoji E`): tacky rolls with the
  system's secure random generator, uniformly in the emoji's range; any other
  emoji is an error. The row's content is `dice {emoji value}`.
- Receiver: a `<dice/>` with a listed emoji and an integer value in its range
  is content `dice`; anything else is the plain text of the body.
- A gateway's chat: the network rolls. The gateway sends the die, ignores our
  value and corrects our message (XEP-0308, as our own message's echo) with
  the network's value; tacky accepts a correction of our own dice row from
  our own bare JID and the row then shows that value.

## 5. Security considerations

The value is not provably random: a sender can send any value in range. A
host must not present it as a fair draw between distrusting parties.

## 6. Interoperability

Other clients show "🎲 4". tackygram (0.3.5) bridges Telegram dice both ways.
