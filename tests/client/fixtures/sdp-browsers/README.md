# Offers and answers of real browsers

Made by `../browser.js offers`, 2026-12-24, by the browsers of Playwright's image v1.64.1:
**Chromium 156.0.8078.80** and **Firefox 157.0**, headless, without a network.

`<browser>-<version>-<kind>-<offer|answer>.sdp`: kind `voice` (a microphone), `video` (a
camera alone), `voice-video` (both). The offer is the `localDescription` of one
`RTCPeerConnection` once its candidates are gathered, the answer that of a second one of the same browser
that got the offer. Both have `bundlePolicy: "max-bundle"` and one stream with fake devices, as Element
Web asks for them. The lines end with LF here, with CRLF as the browsers write them.

- Without a network there are no candidates in them.
- `ice-ufrag`, `ice-pwd` and `fingerprint` are made up, with the length and alphabet of the real
  ones, as any address would be (addresses of the documentation's ranges). The rest is as the browser wrote it.
- That no original is left: the script keeps the 36 it replaced, runs
  `grep -rFn -f ORIGINALS DIR` over these files and deletes the list. Its last line of this run:

```
originals: 36, left in the files: none
```

What to look at: in `firefox-*-voice-video-offer.sdp` the second section is
`m=video 0 …` with `a=bundle-only` (RFC 8843, 6): offered, not rejected.
