# A bot's keyboard (`https://ns.another.im/keyboard/1`)

| | |
|---|---|
| **Namespace** | `https://ns.another.im/keyboard/1` |
| **Status** | Implemented (the reading side; a gateway such as tackygram writes it) |
| **Since** | v1.4.0 |
| **Code** | `tacky/xmpp/modules/message.tcl` (`ParseQuick`, `KeyboardRows`, `QuickLink`, `QuickFors`, `select_action`, `ActionPmBounced`, `ActionAnswered`), `tacky/xmpp/modules/messagestore.tcl` (`Message.keyboard`) |
| **Disco feature** | none |
| **Depends on** | XEP-0439, XEP-0428, XEP-0045 |

## 1. Purpose

XEP-0439 gives a message a flat list of actions. A bot's keyboard (a
Telegram inline keyboard over a gateway) has rows, and link buttons in
between the callback ones. This extension carries that layout beside the
XEP-0439 actions, and the bot's short answer to a press (a toast or an
alert). A client that does not know it still has the XEP-0439 actions and
the body's lines.

## 2. The layout

```xml
<message type='chat' from='bot@gw.example'>
  <body>Ready?

[Yes] [No]
Docs: https://example.org/docs</body>
  <action xmlns='urn:xmpp:tmp:quick-response' id='4711:eWVz' label='Yes'/>
  <action xmlns='urn:xmpp:tmp:quick-response' id='4711:bm8' label='No'/>
  <fallback xmlns='urn:xmpp:fallback:0' for='urn:xmpp:tmp:quick-response'><body start='8' end='18'/></fallback>
  <keyboard xmlns='https://ns.another.im/keyboard/1'>
    <row><button action='4711:eWVz'/><button action='4711:bm8'/></row>
    <row><button url='https://example.org/docs' label='Docs'/></row>
  </keyboard>
  <fallback xmlns='urn:xmpp:fallback:0' for='https://ns.another.im/keyboard/1'><body start='18' end='49'/></fallback>
</message>
```

- `<row>`s in order, `<button>`s in order in each. A button has exactly
  one of `action` (the id of one of the message's XEP-0439 `<action/>`s,
  drawn with that action's label) and `url` (a link button, with `label`).
- A button naming no action of the message counts for nothing, and an
  action named twice counts once. Actions the keyboard names nowhere are
  drawn after its rows.
- A link is `http` or `https`, at most 2048 characters, with a host, no
  userinfo (`user@`), no space, control or bidi-override character.
  Anything else is left out. Pressing a link button opens it as a link in
  a message is opened; nothing is sent.
- At most 16 rows of 8 buttons, 100 buttons in all.
- The body's link lines are marked by a XEP-0428 fallback for this
  namespace. A client goes without them only when it took every link
  button of the keyboard; when it left one out, the lines stay.
- A XEP-0308 correction carries the message's whole set again; one with
  no actions and no keyboard takes them away.

## 3. In a room

The same elements on an occupant's groupchat message. A press goes to the
sender, as XEP-0439 has it, which in a room is the occupant: a private
message (XEP-0045 §7.5), never a groupchat, so neither the members nor the
room's archive learn who pressed what.

```xml
<message type='chat' to='-100123@gw.example/QuizBot' id='p1'>
  <action-selected xmlns='urn:xmpp:tmp:quick-response' id='4711:eWVz'/>
  <x xmlns='http://jabber.org/protocol/muc#user'/>
</message>
```

The nick is the one the message came under, and the press goes only while
the same occupant holds it: by the message's XEP-0421 occupant id where it
has one, else (a room without occupant ids) only when the nick's holder has
been present since before the message, since a nick left and taken again is
somebody else. Otherwise the client sends nothing and says the sender is no
longer in the room. A room that has nobody under the nick bounces the
press. An answer (section 4) is taken from that same occupant alone. A room message's `<response/>`s are not kept:
choosing one would post to every member.

## 4. The answer

The sender may answer a press with words to show for it, from where the
press went (the contact, or the occupant):

```xml
<message type='chat' from='-100123@gw.example/QuizBot'>
  <body>You voted Yes</body>
  <answer xmlns='https://ns.another.im/keyboard/1' action='4711:eWVz' alert='0'/>
  <x xmlns='http://jabber.org/protocol/muc#user'/>
  <no-store xmlns='urn:xmpp:hints'/>
</message>
```

- `action` is the pressed id; `alert='1'` asks for a dialog the user
  dismisses, anything else a passing notice.
- A client shows the words with the sender's name, so they never pass for
  its own notices, and takes the same answer delivered twice as one.
- A client that matches it to a press of its own (same id, from where that
  press went, within 5 minutes) shows the words and stores no message.
  Otherwise (another device pressed, or it came late) it is an ordinary
  message, and its body says the same.

## 5. libtacky

`Message.keyboard` (rows of KeyboardButton), actions on a room's plain
messages, `message select_action` on a room's chat, `message
<ActionRefused>` for the room's bounce and `message <ActionAnswered>` for
an answer. Nothing of it is advertised: a sender writes it beside
XEP-0439, which is.
