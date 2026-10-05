# OMEMO test peer

A containerised OMEMO echo bot peer plus a standalone Python smoke test.
The scripts run under whichever of podman and docker is installed
(`CONTAINER_ENGINE` overrides), using the detection in `tests/servers/_lib.sh`.

## How to run

Run from the libtacky root. To verify the bot itself works:

```
tests/servers/with_prosody.sh \
  tests/servers/omemo-bot/with_bot.sh \
    tests/servers/omemo-bot/run-smoke.sh
```

To run the OMEMO integration suites against it:

```
tests/servers/with_prosody.sh \
  tests/servers/omemo-bot/with_bot.sh \
    tclsh9.0 tests/run.tcl -integration test_omemo.tcl

tests/servers/with_prosody.sh \
  tests/servers/omemo-bot/with_bot.sh \
    tclsh9.0 tests/run.tcl -integration test_omemo_peers.tcl
```

Those two suites live in `tests/taco_integration/`; `with_ejabberd.sh` in
place of `with_prosody.sh` runs them against ejabberd. The workspace's `make
-f build.mk test-tacky-prosody` / `test-tacky-ejabberd` run the whole
integration set this way, bot included; they are opt-in and never part of
`make test`.

`with_bot_logs.sh` in place of `with_bot.sh` dumps the bot's log tail after
the command finishes; `DUMP_BOT_LOGS=1` does the same from `with_bot.sh`'s
teardown.

## Accounts

- `bot@example.local` / `botpass` — registered on the prosody container by
  `with_bot.sh` before the bot starts.
- `test@example.local` / `testpass` — already created by `_lib.sh`'s
  `USERS` list when prosody starts.

## OMEMO version

`slixmpp-omemo==1.0.0` only wires the oldmemo backend into its internal
SessionManager (see `xep_0384.py:482-486` in the upstream wheel — twomemo
is commented out pending SCE). So the bot publishes a device_list under
`eu.siacs.conversations.axolotl` and never under `urn:xmpp:omemo:2`.
