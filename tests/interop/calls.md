# Calls and Jingle against other clients

## Dino, live, on this machine (since 2026-11-29)

`tests/interop/dino/run.sh` runs Dino 0.5 (the Arch package) headless in a
container beside the ejabberd rig (port 5222: Dino has no port setting):
Xvfb, PipeWire with a 660 Hz microphone and a recorded speaker, dunst for
its notifications, OCR and xdotool for the few clicks. Our side is the rig
suite `tests/integration/test_interop_dino.tcl` (skipped without
`DINO_INTEROP`), romeo and juliet on the webrtc backend with a 440 Hz
tone. Each side's sound is checked at the other. Cases:

- `dino-omemo-chat-refuses-the-invite`: a chat with Dino whose OMEMO is on
  gets no call invite (Dino has OMEMO 0.3 alone): refused, or withheld
  with a `<Warning>` while Dino's lists are still asked for.
- `dino-joins-our-call`: a call started here in the clear rings Dino,
  which answers; the leg is sealed (`encryption omemo`) and carries sound
  both ways.
- `dino-three-way`: Dino and two of ours, a live leg between every pair.
- `dino-starts-in-a-room`: Dino starts an audio call in a private room
  of ours (members only, JIDs shown); both of ours join from its invite.

Found: Dino 0.5 announces an OMEMO device in its `<muji/>` (as we do) and
seals its fingerprint with OMEMO 0.3, but sends it in the clear when it
has no session with the device we announced; that leg then fails closed
here (security-error). The suite sends each of ours an OMEMO message to
Dino first, which gives it the sessions.

Everything lands in `_build/interop-dino/<time>/`: Dino's
`--print-xmpp` log, its notifications, screenshots, the suite's log.

## Movim, live, on this machine (since 2026-11-29)

`tests/interop/movim/run.sh` runs Movim 0.35 (its release on PHP 8.5,
PostgreSQL, caddy, its daemon; Containerfile) beside the ejabberd rig, its
user signed in in Chromium (Playwright with a fake camera and microphone,
`movim-act.mjs`, from the image `BROWSER_IMAGE`). Our side is
`tests/integration/test_interop_movim.tcl` (skipped without
`MOVIM_INTEROP`). Cases: `movim-starts-we-join` (Movim's call in a
private group chat, romeo joins it, sound both ways) and
`movim-three-way` (two of ours in Movim's call). Movim keeps its call in
the group chat itself; we join such calls and never start one there.

Found and fixed: Movim's session-accept names the initiator (us) as its
`responder`; calls.tcl failed every such leg ("session-accept names
another responder"), so no call with Movim ever went live. It is now taken
as naming nobody. `MOVIM_HOLD=SECONDS run.sh` keeps the rig and Movim up
with no suite, for working out a new step by hand (`eval`, `goto`,
`click-text`, `shot` requests).

## The rest

Conversations has no group calls (one-to-one Jingle only). The rigs
(`tests/integration/test_calls.tcl`, `test_groupcall.tcl`,
`test_groupcall_video.tcl`, `test_jinglefile_*.tcl`, with
`omemo-bot/with_bot.sh`) only ever put libtacky on both ends. This note says
what has been checked against the other clients and how to check the rest.

## What was checked, and how (2026-11-02, 1.2.0-beta1)

Read in the clients' sources, not run:

- **Dino** (`xmpp-vala/src/module/xep/0272_muji.vala`,
  `0166_jingle/jingle_module.vala`, `0482_call_invites.vala`,
  `libdino/src/service/call_*.vala`): Muji presence (an 8-hex nick, the
  join presence carrying `<muji><preparing/></muji>`, then `<content name>`
  with no creator, payload types with `<parameter/>` and `<rtcp-fb/>`), the
  joiner calling those already in, a leg's `<muji room/>` inside
  `<jingle/>`, call invites (`urn:xmpp:call-invites:0` `<invite video multi>`
  with `<muji room/>`, `accept`/`reject`/`retract`/`left`, and a duplicate in
  `urn:xmpp:call-message:1` we need not read). Unit tests in the shapes
  Dino writes: `test_groupcall.tcl` `groupcall-dino-shaped-*`.
- **Movim** (`src/Movim/Librairies/SDPtoJingle.php`,
  `src/Moxl/Stanza/{Presence,Jingle}.php`): Muji contents named by SDP mid
  and carrying a transport (read by their description's `media`, as ours
  are), `<mute/>`/`<unmute/>` without `creator`, named by mid (taken).
- **Conversations** (`JingleRtpConnection.java`): adds video to an audio
  call with `content-add`, which libtacky rejects (below).

Known gap found that way: Dino and Conversations turn video on in an
audio call by `content-add`; libtacky answers `content-reject`, so the
call stays audio. Accepting it needs a renegotiation (the webrtc backend
can, datachannel cannot) and a decision on asking the user first, as
Conversations does.

## Running one by hand

1. A server both clients reach: `tests/servers/with_ejabberd.sh bash` on a
   port base of your own (`XMPP_PORT=15222 XMPP_HTTP_PORT=15280
   XMPP_COMPONENT_PORT=15347`) keeps the rig up with its accounts
   (romeo, juliet, test @ example.local, see the script) until the shell
   exits; point the other client at the host's address and that port, and
   accept the rig's self-signed certificate there. A TURN server
   (`coturn`) beside it is needed once either side is behind NAT.
2. libtacky's side: the desktop app (anotherim-js) on a build of this tree,
   or `tests/tackyd.tcl` with `jlog` at debug, which logs every SDP and
   Jingle stanza (`SDP offer to ...`).
3. Per client, at least:
   - 1:1 audio, then video, each way (JMI `propose`/`proceed`, ICE
     candidates trickled, DTLS role, media both ways); hold and mute each
     way (`calls <PeerState>`); hang up from either side.
   - Conversations: its BUNDLE and rtcp-mux; Dino: no BUNDLE, one ICE per
     content.
   - Group call with Dino: start in Dino (a hosted room), join from us by
     its invite; start here (`groupcall start`), join from Dino; a third
     participant arriving late; one leaving.
   - Group call with Movim in a group chat both are in.
   - Direct file (XEP-0234) each way: data channel (Conversations), SOCKS5
     and IBB (Dino, Gajim).
4. Write the result into docs/features.md's rows (XEP-0166, 0167, 0272,
   0482, 0234) with the client's version and the date.
