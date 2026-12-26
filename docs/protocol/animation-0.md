# Animations (`https://ns.another.im/animation/0`)

| | |
|---|---|
| **Namespace** | `https://ns.another.im/animation/0` (an element in a XEP-0446 `<file/>`) |
| **Status** | Implemented (read and written; written by libtacky since v1.3.0 and by tackygram) |
| **Since** | v1.1.15 |
| **Code** | `tacky/xmpp/messages/message/content/filemetadata.tcl`: read by `MergeFileMetadata` (for `ExtractSfsAttachments` and `ExtractSimsAttachments`); `tacky/xmpp/messages/message/content/animation.tcl` (`AnimationMime`, `AnimationNode`); written by `tacky/xmpp/messages/message/shares.tcl` (`sfs`, `sims`, `simsBare`) for `send_file -animation` and `send_album` |
| **Disco feature** | none |
| **Depends on** | XEP-0446 (the `<file/>` it sits in), XEP-0447 or XEP-0385 (the share) |

## 1. Purpose

A GIF in the sense chat networks use the word: a short clip drawn in place,
playing at once, muted and looping, with no controls, no name and no running
time. Telegram keeps every GIF as a silent MP4 (a document with
`documentAttributeAnimated`); a gateway that shares it as a plain
`video/mp4` gets it drawn as a video file to open and play. The hint says
the file is an animation, so a reader draws it as Telegram (and every XMPP
client for an `image/gif`) does, without converting it.

Requirements:

- A client that does not know the hint sees a normal video share and
  plays it on demand; nothing breaks and no fallback is needed.
- The file and its metadata are unchanged: the media type stays the
  file's own (`video/mp4`), the name stays the download name, width and
  height still lay the clip out.

## 2. Version history

- v1.1.15: first version.
- v1.3.0: libtacky writes it too (`message send_file -animation 1`, an
  album file's `animation` 1), on image/gif, video/webm and video/mp4
  only. The wire format is unchanged.

No XEP has the meaning. XEP-0446 describes a file (type, name, date, size,
hashes, description, pixels, length, thumbnail) and says nothing of how it
is drawn; XEP-0447's `disposition` has only `inline` and `attachment`, and
`inline` on a video already means a round video note to libtacky and its
hosts (`MergeMediaKind`). A real GIF picture (`image/gif`) needs no hint:
every reader animates it.

## 3. Wire format

An empty element, a child of the XEP-0446 `<file/>` of a share:

```xml
<message to='alice@example.org' type='chat' id='tg-1001-77'>
  <body>https://upload.example.org/abc/IMG_5649.MOV</body>
  <x xmlns='jabber:x:oob'><url>https://upload.example.org/abc/IMG_5649.MOV</url></x>
  <file-sharing xmlns='urn:xmpp:sfs:0' disposition='attachment'>
    <file xmlns='urn:xmpp:file:metadata:0'>
      <media-type>video/mp4</media-type>
      <name>IMG_5649.MOV</name>
      <size>183402</size>
      <width>480</width>
      <height>854</height>
      <length>2400</length>
      <hash xmlns='urn:xmpp:hashes:2' algo='sha-256'>...</hash>
      <animation xmlns='https://ns.another.im/animation/0'/>
    </file>
    <sources>
      <url-data xmlns='http://jabber.org/protocol/url-data'
                target='https://upload.example.org/abc/IMG_5649.MOV'/>
    </sources>
  </file-sharing>
  <fallback xmlns='urn:xmpp:fallback:0' for='urn:xmpp:sfs:0'><body/></fallback>
</message>
```

- It carries no attributes and no content; anything inside is ignored.
- In XEP-0385 the same element goes in the share's XEP-0234 `<file/>`.
- Under OMEMO it is wherever the share is (inside the envelope).

## 4. Processing

Sender:

- libtacky (since 1.3.0) adds it when the host sends a file with
  `message send_file -animation 1`, or an album file with `animation` 1.
  The file goes as it is, never converted, and only a file whose media
  type is `image/gif`, `video/webm` or `video/mp4` goes so (the path's
  extension, else the host's `mime`, else the name's or the url's); any
  other type, or a voice or video note, is refused before anything is
  stored or sent. WebM is the form to prefer when a host has the choice.
- It is written in every `<file/>` of the share: the XEP-0447 one (in
  the clear, inside the OMEMO 2 envelope, a direct file's announcement)
  and the XEP-0385 one beside the OOB. Beside a legacy OMEMO (0.3)
  ciphertext it goes only with the rest of the cleartext metadata
  (`legacy_file_metadata` 1); with that off a 0.3 reader gets the
  aesgcm:// body alone and sees a plain file.
- Our own row's attachment is `kind` `animation`, as the receiver's is,
  so a retry or a forward of it carries the hint again.
- The hint is XMPP's: an MTProto secret chat sends the clip as
  Telegram's animated document (`documentAttributeAnimated`), an
  encrypted Matrix chat and a mail chat as the plain video or picture
  file. An OTR secret chat carries no file.
- tackygram adds it to the share of a Telegram animation (its engine's
  medium `animation`: a document with `documentAttributeAnimated` that is
  a video, or an `image/gif`).

Receiver (`filemetadata.tcl MergeFileMetadata`):

- A share whose `<file/>` has the element and whose media type is
  `video/*` or `image/gif` is an attachment of `kind` `animation`
  (`Attachment.kind`, the same kind a Telegram secret chat's GIF has had
  since 1.1.3). The kind wins over the disposition: an `inline` video with
  the hint is an animation, not a video note.
- On any other media type the hint is ignored and the share is read as
  without it.
- The host draws an `animation` video playing, muted and looping, with no
  controls, name, running time or size, a tap opening it in the viewer;
  before it is fetched (under the host's auto-download policy) its
  thumbnail or a placeholder. An `image/gif` is a picture as before.

## 5. Security considerations

- The hint is a drawing hint from the sender and grants nothing. A peer
  can mark any clip so; the worst it does is play a muted clip in place,
  which the host fetches only under its usual auto-download rules.

## 6. Interoperability

- A client without the hint shows a video share.
- Telegram's GIFs keep their name and size as XEP-0446 states them, so a
  reader that offers a download names it as Telegram does.
