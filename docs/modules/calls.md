### Adding and removing video in a running call

A 1:1 call can gain or lose a video content (a camera or a shared
screen) after it started, on a media backend with the `renegotiate`
capability: `remote` and `webrtc` (not `datachannel`), and `host` when
the app says its peer connections renegotiate (`-media-renegotiate 1`).
On `remote` and `host` it is the host's own renegotiation of its peer
connection:

- To add video, the host adds a video track, makes a new offer and sets
  it, then reports it with `local_description -type offer`. Tacky sends a
  Jingle content-add for the new m-section. The peer's content-accept
  comes back as `<MediaRemote> -type answer`. A content-reject, an error
  reply or 30 s of silence also comes back as an answer, with that
  m-section rejected (port 0). The audio is not touched.
- When the peer adds video, the host gets `<MediaRemote> -type offer` and
  answers it as it answered the first offer. A kept m-section becomes a
  content-accept. One the host stopped before answering becomes a
  content-reject.
- An offer with an m-section rejected is a content-remove. The peer's
  content-remove comes as an offer with that m-section rejected.
- Camera off needs no renegotiation: `set_mute -media video` keeps the
  content and tells the peer it is muted.

`<Renegotiated>` ends each exchange with `video_local` and `video_remote`.
It carries `rejected` when the host's own offer was not taken. Only one
renegotiation runs at a time, so offer only once the call is `<Active>`
and the previous one has ended. If the two sides add video at the same
moment, both are rejected; try again. With a peer that takes two videos (below)
the caller's goes through: the other's offer ends for it, comes back as
`<Renegotiated> -rejected 1`, and is made again after it (what a page does
then is below). `set_screen_share` needs a video content, so call it after
video was added, unless the screen goes beside the camera (below). A group call's leg
renegotiates as a 1:1 call does; a Matrix call does not.

Since 1.5.0 `<Renegotiated>` also comes, with both flags false, when the peer
accepts a video call without its video. The call goes on as a voice call, and
the answer the host applies has the video line rejected.

On `host` the same exchange runs over `media <HostCommand>` and `media
host_event`: the app's offer comes as a `localDescription` event of type
`offer`, the answer goes back as `setRemoteDescription` of type `answer`,
and the peer's offer comes as `setRemoteDescription` of type `offer`
followed by `setLocalDescription` of type `answer`, which the app answers
as it answered the first offer. When the app's offer crosses the peer's,
the peer's offer still comes, and the app's connection must roll its own
back to apply it (its offer gets `<Renegotiated> -rejected 1`). Tacky never adds a track to the
app's connection itself, so on `host` an SFU call still cannot add the
camera or a screen once it is under way.

On `webrtc` Tacky holds the peer connection, so the host only asks.
`set_video -on 1` on an audio call adds the camera: Tacky adds the video
track, sends the content-add and applies the answer, and `<VideoPreview>`,
`<VideoTrack>` and `<Renegotiated>` follow as for a video call. When the
peer adds video, Tacky accepts it with our camera off and tells the peer
it is muted; `set_video -on 1` turns the camera on. When video ends by
a content-reject or a content-remove, the camera is released, and
`<VideoEnded>` arrives once the call has no video left. On a backend
that cannot renegotiate, `set_video` on an audio call answers with
`<Renegotiated> -rejected 1` and the call continues.

On `webrtc` on desktop Linux, Tacky can also send a screen instead of the
camera: `set_video -on 1 -source screen` asks the desktop portal, where the
user picks a screen or a window, and sends it on the same video content
(an audio call gets one, as for the camera). `-source camera` goes back;
`-on 0 -source camera` goes back with the camera off, so the screen is
let go (the portal session ends) rather than kept muted.
`calls status` says `screen 1` where this works. Mark the content with
`set_screen_share` as for any shared screen. If the user cancels the
picker or stops sharing from the system, our video is muted and the host
gets `<ScreenShare>` for itself with `enabled 0` and a `<Warning>`. Turning
the camera on again opens the camera. Android, Windows and macOS have no
screen source yet, and the `remote` backend's host shares its own.

### The camera off

Since 1.5.0, on `webrtc` and `datachannel`, `set_video -on 0` lets the camera
go. The device closes (its light goes out) unless another call or a preview
still has it. The self-view's stream ends, the host gets
`<VideoPreviewEnded>`, and `video_preview` leaves the call's row. The same
happens on `set_mute` of the video and while the call is on hold. The peer is
told as before, and on `webrtc` it is sent black frames, not the last picture.

`set_video -on 1` opens the camera again, the one chosen last, also when it
was changed while off. `<VideoPreview>` comes with a new stream name. If no
camera opens, the host gets a `<Warning>`, our video stays off, and the call
goes on. A call answered or joined with the camera off does not open it at
all. With the `host` and `remote` backends the app or the page owns the
camera: stop the capture when the call's row says `video_muted`, or the
light stays on.

### Camera and screen at the same time

Since 1.5.0 a call can carry both, for a host that can show both. Say so when
you create Tacky: `-media-sfu-caps twoVideos` (a list, so it stands beside the
words an SFU call needs). Until then nothing of this section is there: peers
are not told that we take two videos, `calls status -sid` says 0, and a peer's
screen comes in its camera's place as before. Say it only once your call screen
shows the peer's second picture. The word is read when Tacky is created and
holds for every account; it cannot be changed later, only by creating Tacky
again.

With it said, a call still takes the peer too: read `screen_with_camera` in
`calls status -sid`, or in the call's row, before you offer it. It is
false at first and `<ScreenWithCamera>` says when it changes.

Where it is true, the words are those of a group call:

- `set_screen_share -enabled 1` starts the screen and `-enabled 0` ends it,
  with the camera on, off or never there. `parent_window` is the picker's.
- `set_video` turns the camera alone.
- Our screen's self-view is a `<VideoPreview>` with `source screen` and the
  row's `screen_preview`. The camera keeps its own.
- The peer's screen is a `<ScreenShare>` with `mid`, and with `name` once it
  has a stream; in the row, `peer_screen` and `peer_screen_track`. A
  `<ScreenShare>` without `mid` is the older kind: the screen is in the
  camera's place, on `<VideoTrack>`'s stream.

Where it is false nothing changed: the screen replaces the camera
(`set_video -source screen`, then `set_screen_share`). A peer that said it
takes two and turns the screen away ends the share with a `<Warning>`, and
the call is one video from then on.

Ending a share lets the capture go at once. A call on hold sends neither
picture, and keeps the capture. In a Muji call every participant gets the
screen the way their client takes it, so there `calls status` without a call
is what to read. `set_video` turns the camera while the share goes on, as long
as somebody there takes two videos; with nobody who does, our video off still
ends the share.

A page (the `remote` backend) that says `twoVideos` gets `<MediaAddScreen>`
and `<MediaRemoveScreen>` for a call's own peer connection. It must:

- put the screen on a transceiver of its own (`addTransceiver`, `sendonly`),
  since `addTrack` would take the line that brings the peer's screen;
- mark the line `a=content:slides` in the offer it reports, or give it a
  track id `screen`;
- offer only while its signalling state is `stable`;
- when a `<MediaRemote>` of type `offer` comes while its own offer is
  unanswered, end its own offer first, and make it again after the exchange.
  Not by a rollback, the browser's own when it is given the offer: Chromium
  (seen in 156) then goes on decoding a picture it already received but no
  longer shows it. Set an answer to its own offer instead, the peer's description in force with each
  new line rejected (port 0), then apply the peer's offer. A track that was
  offered goes on a new transceiver, so the user picks once. If more than one
  line was rejected so, add the ones the peer's offer lacks at its end,
  rejected, or the browser refuses it;
- show the line whose mid `<ScreenShare>` names apart from the camera's.

Between libtacky's own clients only this was tried. `datachannel` and `host`
stay with one video; `host` refuses the word.

### A contact that does not announce XEP-0353

A contact is `callable` when one of its online devices announces Jingle RTP
audio over ICE-UDP and `urn:xmpp:jingle-message:0`. Since 1.5.0 DTLS-SRTP
(`urn:xmpp:jingle:apps:dtls:0`) will do in place of the last: XEP-0353 leaves
its own discovery out on purpose, and some clients that support it do not
announce it.

Every call starts with the XEP-0353 `<propose/>`. When no device of the
contact announces XEP-0353 and none has answered after five seconds, Tacky
sends the session-initiate to the best device that takes calls. The host sees
the same call: it stays `proposed`, `<Ringing>` comes if the device says it
rings, and `<Active>`, `<Ended>` or `<Failed>` follow as ever. Only the media
starts earlier, so the microphone (and the camera of a video call) opens
while the call still rings; no sound or picture is sent before the contact
accepts.
A device that answers the `<propose/>` late gets the call. When a device
refuses the session-initiate with an error, Tacky tries the contact's next
device; when no other is ringing or left to try, the call ends at once with
`<Failed>` and a `-reason` such as `session-initiate rejected: bad-request`.
Such a session is not OMEMO-verified (`encryption` is `none`), since nobody
announced a device to seal for. So there is none with a contact whose calls
were sealed before, or who has a device the user verified while the chat's
OMEMO is on: that call rings out if nobody answers, and the log says why.

### Frame encryption on the app's or the page's WebRTC

Since 1.3.0 a call through an SFU encrypts every media frame with keys
Tacky manages, in LiveKit's frame format. With the `host` or `remote`
backend the frames are in the host's own WebRTC, so the host says what it
can do with `-media-frame-e2ee` when it creates Tacky:

- `cryptor`: its stack has a LiveKit-compatible frame cryptor
  (LiveKit's `LiveKitWebRTC` on iOS, livekit-client's e2ee worker in a
  browser). Tacky sends it the keys and tells it which track belongs to
  whom; the host reports each cryptor's state back.
- `transform`: its stack hands each encoded frame to a function Tacky
  gives it, and the keys stay inside Tacky.

A host that names neither cannot join an encrypted SFU call; Tacky warns
instead of sending clear frames. The verbs and events are in the handbook
(`media <HostCommand>`, `calls <MediaFrameKey>` and the rest).

An SFU call runs two peer connections, one that only sends and one that
only receives. Tacky names the leg when it asks for each (`sfu publisher`
or `sfu subscriber`), and the host can say what its connections handle
with `-media-sfu-caps`: `multiReceive` (many incoming tracks on one
connection), `recvonlyOffer` (the server's offers of receive-only lines)
and `sendonly`.

The page reports each track its receiving connection gets with
`calls media_track`; the track id it gives is what that participant's
tile shows (their `stream` in `groupcall <State>`). Turning the camera on
in a call joined without it adds a video line to the sending connection:
the page is asked with `calls <MediaAddVideo>` and answers with a new
offer. The `host` backend adds no track to a connection that is up,
so there the camera stays off and Tacky warns.

### Who speaks, who is muted

Since 1.3.0 a group call says who speaks with `groupcall <AudioLevels>`,
at most four times a second, and each participant's row in
`groupcall <State>` says whether their microphone and camera are muted.
A Matrix call takes both from its server. A Muji call takes the mute from
each leg's Jingle and the levels from the media: the webrtc backend
measures them, the app and the page may report them (`media host_event`
`audioLevel`, `calls audio_level`), and datachannel does not.

### When the network drops

When a call's media path breaks (ICE disconnected for 2 s), Tacky says so
with `calls <Warning>` "media path interrupted". The caller then restarts
ICE: new credentials go to the peer in a Jingle transport-info, and their
candidates follow with a later generation (XEP-0176 §5.9). The callee
follows the restart and answers with its own credentials. On the webrtc
backend the call is `<Active>` again only once the peer's packets arrive,
not when ICE merely says connected. If it connects with nothing arriving,
the caller tries another restart. A restart the peer answered that has not
connected in 10 seconds is made again, three times at most; one the peer has
not even acknowledged is on its way still, and is waited for. A callee whose
own path fails waits for the caller's restart, where the caller made one before
in this call. With a peer that restarted or answered a restart in this call, a
call whose media has not come back 30 seconds after the break fails; with any
other about 10 seconds after the restart was due: the peer gets a session-terminate, the
media is closed, and the host hears `<Failed>`. A peer that acknowledges a
restart and sends no credentials knows none: that call fails once the restart
had its 10 seconds and the engine has given the old path up. On webrtc a camera or a
screen turned on meanwhile is added when the path is back, unless it is
turned off again first. A page or an app that holds the connection should
do the same: a line libwebrtc is given while the connection state is
`disconnected` or `failed` may never send, for as long as the line is there.
The peer's own camera is answered after three seconds at most, the path back
or not. Ours then goes on a second video content of the call.
Datachannel cannot restart
ICE and counts no packets, so there a call lives or dies on its old path.

A page (`remote`) restarts too, since 1.5-rc10, where it is opened with
`-media-sfu-caps` naming `iceRestart`, and only with a peer that made one in
this call. With any other peer the call
ends as before: an offer that nobody answers can silence a call whose old path
comes back. For the same reason the restart waits: Tacky first asks whether
the peer is there with an empty session-info (XEP-0166's ping), which goes
unanswered while the network is gone, and gives the path 2 seconds after the
answer to come back by itself. As the caller the page then hears
`<MediaRestartIce>`, makes an offer with `createOffer({iceRestart: true})`
and reports it with `local_description`; the peer's new credentials come
as the `<MediaRemote>` answer. An offer of its own made at that moment, for
a camera or a screen, ends as `<Renegotiated> -rejected 1` ("an ICE restart
is under way") and is made again after that answer. As the callee it gets the
peer's restart as a `<MediaRemote>` offer and answers it as any other. A
page counts no packets for Tacky: its `media_state connected` is what makes
the call `<Active>` again. A browser may go on saying `disconnected` though
sound and picture are back. So the page looks once a second, while its
connection says anything but `connected`, whether `getStats` counts more
incoming packets than a moment ago, and says so with `calls media_received`.
A call whose media arrives is not ended, and is `<Active>` again.

### Call statistics

Since 1.3.0 `calls stats` reads a one-to-one call's media as the engine
measures it now: the audio levels both ways (0 to 1, linear), RTP packets
and bytes, packets lost, jitter and the round trip in milliseconds, and
the selected candidate pair (host, srflx, prflx or relay, and udp or
tcp). While video flows it adds the frame counts and the peer's picture
size and rate. It is a local reading; nothing goes on the wire, and once
a second is enough for a quality indicator. The webrtc backend fills
every field. Datachannel gives the state and the candidate pair only,
and the app's and the page's backends give only the levels they report.
A field the engine does not measure is left out, never guessed.
