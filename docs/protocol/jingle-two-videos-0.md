# Two videos in one call (`https://ns.another.im/jingle/two-videos/0`)

| | |
|---|---|
| **Namespace** | `https://ns.another.im/jingle/two-videos/0` (a disco feature; no element) |
| **Status** | Implemented |
| **Since** | v1.5.0 |
| **Code** | `tacky/xmpp/calls/calls.tcl` ("Two videos": `AskTwoVideos`, `ScreenStart`, `ScreenOffer`, `ScreenStop`, `tacky/xmpp/calls/renegotiation.tcl` `HandlePeerContentAdd`), `tacky/xmpp/calls/groupcall.tcl` (`ShareLeg`, `LegShareWay`), tacky-media's `tacky_media_add_screen_track` (ABI 1.10) and `tacky_media_set_screen_enabled` (ABI 1.11) |
| **Disco feature** | the namespace itself |
| **Depends on** | XEP-0030, XEP-0166, XEP-0167, XEP-0338, XEP-0507 |

## 1. Purpose

A shared screen beside the camera in a one-to-one Jingle call, and in the
sessions of a Muji call. The exchange is plain Jingle: a content-add of a
second video. What no XEP says is whether the other side shows a second
video. Many clients take one, and answer another with a receive-only line
nobody sees, a content-reject or a failed call. XEP-0507 names what a video
shows and defines no feature. This one feature says it.

## 2. What the feature promises

In a running session the entity

- accepts a content-add of an RTP video content whose `senders` is the
  adding party alone and whose description carries XEP-0507's
  `<category name='slides'/>`, while a video content for the camera is
  there or not;
- shows it apart from the camera's video, or lets its user choose;
- takes it off at a content-remove, the rest of the session untouched.

An entity that cannot do all three on its present media stack does not
advertise it. libtacky does with the webrtc backend or a page, and only when
the host said that it shows both (`-media-sfu-caps` naming `twoVideos`); not
with datachannel or the embedding app's own media.

## 3. Rules for the sharer

- It reads the feature from the caps of the full JID it has the session with,
  or asks its disco#info, once per session. No feature, an error or no answer: one video, and the screen
  takes the camera's place as before. The client is never guessed from its
  name, and a gateway's contact is asked as anybody.
- The content is added when the share begins and removed when it ends, at
  once and whatever else the session is busy with. A later share is a new
  content.
- `<group/>` (BUNDLE) names it with the session's other contents: it uses
  their transport and their DTLS association. Its fingerprint, sealed with
  OMEMO where the session's was, is the session's own; a receiver uses the
  one it verified when the session was set up and no other.
- XEP-0167's `<mute/>` for the camera names the camera's content.

```xml
<jingle xmlns='urn:xmpp:jingle:1' action='content-add' sid='…'>
  <group xmlns='urn:xmpp:jingle:apps:grouping:0' semantics='BUNDLE'>
    <content name='0'/><content name='1'/><content name='2'/>
  </group>
  <content creator='initiator' name='2' senders='initiator'>
    <description xmlns='urn:xmpp:jingle:apps:rtp:1' media='video'>
      <payload-type id='96' name='VP8' clockrate='90000'/>
      <category xmlns='urn:xmpp:jingle:apps:category:0' name='slides'/>
    </description>
    <transport xmlns='urn:xmpp:jingle:transports:ice-udp:1' ufrag='…' pwd='…'>…</transport>
  </content>
</jingle>
```

A content-reject ends the share, and the session is one video from then on.
In a group call the leg puts the screen in the camera's place instead.

## 4. Both at once

One exchange runs at a time. When two content-adds cross, the session's
initiator wins (XEP-0166 §7.2.16): it answers the other's with `<conflict/>`
and `<tie-break/>` and goes on with its own. The responder drops its own
and, where the tie-break has not come yet, says so with a content-remove: an
initiator that took its change back meanwhile would accept what is dropped.
An initiator that did not has no such content and answers `<bad-request/>`,
which the responder ignores. The responder then answers the initiator's and
sends its own again afterwards. A responder's content-add that meets an ICE
restart is answered with the tie-break too.

While the media path is broken no content is added: a new line of libwebrtc's
never sends when its transport could not write as the line was made. A
content-add that comes then is answered once the path is back, after 3 seconds
at most, whatever the peer has said it takes. Another one meanwhile gets the
tie-break, or a content-reject where the peer has not the feature. Who added one and starts or gets
an ICE restart with it unanswered takes it back with a content-remove, follows
the restart and sends it again on the path that is back. All of the rest is between
two entities that have the feature; with any other nothing of libtacky's
Jingle changed.

## 5. Privacy

The answer tells a contact one more thing about the client, as any feature
does, and only entities the client already answers disco#info for. The
sharer's capture ends with the share, before the peer is told of it.

## 6. Version history

- v1.5.0: first version.
