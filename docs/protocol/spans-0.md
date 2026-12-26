# Hidden links and spoilers (`https://ns.another.im/spans/0`)

| | |
|---|---|
| **Namespace** | `https://ns.another.im/spans/0` (an element on a `<message/>`) |
| **Status** | Implemented (read only: libtacky's composer writes none) |
| **Since** | v1.1.5 |
| **Code** | `tacky/xmpp/messages/content.tcl` (`content::parse_spans`; XEP-0394's `parse_markup` beside it), `tacky/xmpp/messages/message.tcl` (ParseMessage's hook: the fallback range stripped, offsets moved), `tacky/xmpp/messages/messagestore.tcl` (Message.spans) |
| **Disco feature** | none |
| **Depends on** | XEP-0428, XEP-0393 (beside it) |

## 1. Purpose

Two things XEP-0393 and XEP-0394 cannot say: a link whose text is not its
URL (Telegram's `text_url`), and a spoiler. The body keeps a readable form for
every other client; a reader of this extension draws them right.

## 2. Version history

- v1.1.5: first version.

## 3. Wire format

```xml
<body>Read the docs (https://ex.org/d) now, ending: the butler did it</body>
<spans xmlns='https://ns.another.im/spans/0'>
  <link start='0' end='13' href='https://ex.org/d'/>
  <spoiler start='46' end='63'/>
</spans>
<fallback xmlns='urn:xmpp:fallback:0' for='https://ns.another.im/spans/0'><body start='13' end='32'/></fallback>
```

- Offsets are code points of the body as sent (as XEP-0394 and XEP-0372
  count), `end` exclusive.
- `<link/>`: the text it covers is the link; `href` is an `http`, `https`,
  `mailto`, `tel`, `geo` or `xmpp` URI of at most 2048 characters. The body
  writes the URL after the text as ` (url)`, and that part is the XEP-0428
  fallback for this namespace (stripped by a reader of the extension). When
  the text is the URL itself nothing is added and there is no fallback.
- `<spoiler/>`: the text it covers is shown hidden until tapped. It stays in
  the body: a client without the extension shows it.
- At most 64 spans; overlapping ones are kept as they come.

## 4. Processing

- The fallback ranges for this namespace are removed from the body kept, and
  every span's offsets are moved onto that body (as mentions are). A range
  is removed only when it is exactly ` (href)` right after a `<link/>` that
  ends where it starts and whose `href` is kept; any other range, one past
  the body's end, and a `<fallback/>` naming no `<body/>` are ignored, the
  text staying in the body (a sender could otherwise hide words every other
  client shows). A span that falls outside the body kept, or inside a
  removed range, is dropped; a link with an `href` of another scheme is
  dropped.
- The row's `spans` lists `{kind link|spoiler begin end href?}`.
- `styled` (XEP-0393) is computed on the same body, so a host overlays both.
- The previews a reader writes itself, which show the words without the
  spans (a reply's quote of the message, an alert's text), cover each
  spoiler's words, so they are not read there before they are tapped.
  libtacky puts one cover, `███`, for each run of covered words, whatever
  its length; where it cannot lay the spans on the words it shows (a
  correction's earlier form, a file's caption) it covers all of them.

## 5. Security considerations

A hidden link hides where it goes: a host shows `href` before opening it
(on hover, long-press, or a confirmation), and never fetches it by itself.

## 6. Interoperability

Other clients see `text (url)` and the spoiler's words. A Telegram gateway
writes these for Telegram's `text_url` and `spoiler` entities and reads them
back into entities.
