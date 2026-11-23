# OMEMO test peers

Containerised OMEMO echo bots, one per kind of client OMEMO meets in the
wild, plus a standalone Python smoke test of them.
The scripts run under whichever of podman and docker is installed
(`CONTAINER_ENGINE` overrides), using the detection in `tests/servers/_lib.sh`.

## How to run

Run from the libtacky root. To verify the bots themselves work (each mode
against a client of each mode, then a room with the legacy and the v2 bot):

```
tests/servers/with_prosody.sh \
  tests/servers/omemo-bot/with_bot.sh \
    tests/servers/omemo-bot/run-smoke.sh
```

To run the OMEMO integration suites against them:

```
tests/servers/with_prosody.sh \
  tests/servers/omemo-bot/with_bot.sh \
    tclsh9.0 tests/run.tcl -integration test_omemo.tcl

tests/servers/with_prosody.sh \
  tests/servers/omemo-bot/with_bot.sh \
    tclsh9.0 tests/run.tcl -integration test_omemo_peers.tcl

tests/servers/with_prosody.sh \
  tests/servers/omemo-bot/with_bot.sh \
    tclsh9.0 tests/run.tcl -integration test_omemo2_interop.tcl
```

Those suites live in `tests/integration/`; `with_ejabberd.sh` in
place of `with_prosody.sh` runs them against ejabberd. `make
test-tacky-prosody` / `test-tacky-ejabberd`, from the repository root, run
the whole integration set this way, bot included; they are opt-in and
never part of `make test`.

`with_bot_logs.sh` in place of `with_bot.sh` dumps the bot's log after
the command finishes; `DUMP_BOT_LOGS=1` does the same from `with_bot.sh`'s
teardown. Both read the log bot.py writes inside the container
(`/tmp/omemo-bot.log`), and so does the wait for `OMEMO bot online`: the
engine's own log (`podman logs`) is journald under podman, which drops lines
when a user's containers log more than 10000 in 30 s, as a debug Prosody does
during a whole suite. When the bot does not come online, the error names the
last step it logged (dial, TLS, authentication, binding or the OMEMO set-up).

## Bots and modes

One container runs every bot `OMEMO_BOTS` names (`user:password:mode ...`),
by default:

| account | mode | speaks | like |
|---|---|---|---|
| `bot@example.local` / `botpass` | `legacy` | OMEMO 0.3 (`eu.siacs.conversations.axolotl`) | Gajim |
| `bot-v2@example.local` / `botpass` | `v2` | OMEMO 2 (`urn:xmpp:omemo:2`, XEP-0420 envelope) | Kaidan |
| `bot-dual@example.local` / `botpass` | `dual` | both, each peer device under the best both speak | Conversations with OMEMO 2 |

`OMEMO_BOTS="bot:botpass:legacy"` runs the legacy bot alone, as before.
`with_bot.sh` registers the bots and exports `OMEMO_BOT_JID` (the legacy
bot, what test_omemo*.tcl call "the bot"), `OMEMO_BOT_LEGACY_JID`,
`OMEMO_BOT_V2_JID`, `OMEMO_BOT_DUAL_JID` (each when that bot runs; the
suites' constraints `botLegacy`, `botV2`, `botDual` follow them) and
`OMEMO_BOT_CONTAINER`. The image is tagged by a hash of this directory, so
rigs of different checkouts side by side never retag each other's image.

What a bot does with a message it can open (see bot.py):

- `<text>`: echoes it, encrypted its way.
- `INFO:<text>`: answers `INFO:<text> rx=<p> got=<list>` -- `rx` the version
  that opened our message (`legacy` or `v2`), `got` the versions of every
  `<encrypted/>` our stanza carried, in order (`legacy,v2`).
- `BURST:<n>`: sends `burst 0` .. `burst <n-1>` unprompted.
- An OMEMO 2 envelope with an empty body, or whose content attaches to
  another message (`<attach-to/>`: an album's announcement, its source
  messages, a caption): answers `CONTENT:<name>=<n>,... rx=<p>`, the
  envelope's `<content/>` children but the body counted by local name,
  sorted, rather than echoing it.
- `JOIN:<room>` (also unencrypted), or a XEP-0045 mediated or XEP-0249
  direct invite: joins the room (it must be a member of a members-only one).
- In a room: every live message from someone else that is not another
  bot's echo is answered there as `[<user> rx=<p> got=<list>] <text>`,
  encrypted to every occupant the bot can reach; one with no device in a
  version the bot speaks is left out (logged).

## Accounts

- The bots above, registered on the server container by `with_bot.sh`
  before they start.
- `test@example.local` / `testpass`, `omemo2@example.local` /
  `omemo2pass` (test_omemo2_interop.tcl's own) and the smoke test's
  `smoke-legacy`, `smoke-v2`, `smoke-dual` (`smokepass`) -- already created
  by `_lib.sh`'s `USERS` list when the server starts.

## OMEMO versions

Pinned in requirements.txt: slixmpp 1.8.5, slixmpp-omemo 2.2.0, python-omemo
(`OMEMO`) 2.1.0, `Oldmemo[xml]` 2.1.0 and `Twomemo[xml]` 2.1.0.

slixmpp-omemo 2.2.0 loads both backends into one SessionManager and
publishes both, but implements no XEP-0420: its `encrypt_message` never
encrypts under `urn:xmpp:omemo:2` and its `decrypt_message` raises
`NotImplementedError` on a `:2` payload. `omemo_peer.py` (shared by the bots
and the smoke test) therefore keeps its plugin for the PEP side only, loads
the mode's backends alone (and drops the `+notify` of a version the mode
does not speak), and does the rest itself: it builds the XEP-0420
`<envelope xmlns='urn:xmpp:sce:1'>` (content with the body as
`jabber:client`, rpad, time, to, from; bare JIDs, the room's as `to` in a
groupchat) around twomemo's payload, and reads one under libtacky's rules
(rpad and from required, from the sender's bare JID -- the real JID in a
room; to required in a groupchat and matching whenever present; time
within an hour). Stanzas carry legacy's `<encrypted/>` before `:2`'s.
