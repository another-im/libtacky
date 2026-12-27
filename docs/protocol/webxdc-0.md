# A WebXDC update's place in the app (`https://ns.another.im/webxdc/0`)

| | |
|---|---|
| **Namespace** | `https://ns.another.im/webxdc/0` (an element inside XEP-0491's `<x xmlns='urn:xmpp:webxdc:0'/>`) |
| **Status** | Implemented |
| **Since** | v1.5 |
| **Code** | `tacky/xmpp/messages/webxdc.tcl` (`update_children`, `parse_update`, `clean_href`) |
| **Disco feature** | none |
| **Depends on** | XEP-0491 (0.1.4) |

## 1. Purpose

WebXDC's `sendUpdate` takes an `href` beside its `info`: the page of the app
that opens when the reader taps the info in the chat. XEP-0491 has no element
for it, so it goes in one of ours. A client that does not know the element
opens the app at its start.

## 2. Wire format

```xml
<message type='chat' to='juliet@capulet.lit' id='wx-1'>
  <thread>018fe972-ea89-7f4b-90f8-729b85b7f32d</thread>
  <x xmlns='urn:xmpp:webxdc:0'>
    <json xmlns='urn:xmpp:json:0'>{"event":7}</json>
    <notify>{"xmpp:juliet@capulet.lit":"You are invited","*":"A new event"}</notify>
    <href xmlns='https://ns.another.im/webxdc/0'>index.html#event-7</href>
  </x>
  <body>Romeo added an event.</body>
</message>
```

`<href/>` holds a reference relative to the app's `index.html`, at most 2048
characters. One with a scheme, a host, an absolute path, a `..` segment, white
space, a control character or a backslash is ignored; the rest of the update
is taken.

`<notify/>` is not ours: Monocles sends it in XEP-0491's namespace, and it is
read and written in that form. Its text is a JSON object of address and words;
`*` is everybody.

Where the chat is encrypted, the whole `<x/>` is inside the encryption, as
XEP-0491's own elements are.

## 3. Version history

- v1.5: first version.
