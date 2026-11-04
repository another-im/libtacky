### Adding and removing video in a running call

A 1:1 call can gain or lose a video content (a camera or a shared
screen) after it started. This works on the `remote` media backend only
(the `renegotiate` capability). It is the host's own renegotiation of its
peer connection:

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
moment, both are rejected; try again. `set_screen_share` needs a video
content, so call it after video was added. A group call's leg and a Matrix
call do not renegotiate.
