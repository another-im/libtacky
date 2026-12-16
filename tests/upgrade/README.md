# Upgrade tests

An installation made by an older libtacky, opened by this checkout as a
host opens it. Nothing is hand-made: the old version's own library writes
the stores, the vault and the server's PEP state, through its public API
and the stanzas a network would bring.

## In-process (no server)

    tests/upgrade/run.sh OLD_TREE STORE_DIR MODE [fill|check|both]

- `OLD_TREE`: a built libtacky checkout of 1.3.0 or later
  (`docker/run.sh docker/in-image.sh another-tacky` there). Nothing is
  written into it.
- `STORE_DIR`: where the installation is made (wiped by `fill`); `check`
  works on `STORE_DIR.work`, so it can be run again.
- `MODE`: `open`, `private` or `default`: the five privacy keys of the
  installation all 1, all 0, or untouched.

`fill.tcl` runs in OLD_TREE's container, `check.tcl` (twice: the first start
and a second one) in this checkout's. Each assertion is one line
`PASS|FAIL|INFO name` in `STORE_DIR.work/check-{first,second}.txt`, a FAIL
with its expected and seen values and a severity. `dump.tcl DIR ?NAME?`
prints a manifest.

    tests/upgrade/chain.sh OLD_TREE MID_TREE STORE_DIR MODE   # 1.3 -> rc -> here
    tests/upgrade/multi.sh OLD_TREE WORKDIR                   # two devices of one account

## On a rig

    XMPP_PORT=52222 XMPP_HTTP_PORT=52280 XMPP_COMPONENT_PORT=52347 \
    tests/servers/with_ejabberd.sh tests/servers/omemo-bot/with_bot.sh \
        tests/upgrade/live.sh OLD_TREE STORE_DIR

The old version signs in with a persistent store, talks to the OMEMO bot
and to romeo and signs off; romeo writes while it is away; this checkout
starts on the same store, catches up and talks to the bot again; a fresh
second device joins; the upgraded one starts once more. Results:
`STORE_DIR/live-*.txt`.

## Files

- `common.tcl`: bootstrap onto the tree at /src, the in-process server.
- `peers.tcl`: the OMEMO peers, kept across runs as tacky-omemo's bytes.
- `snapshot.tcl`: what an installation holds, read through the API.
- `fill.tcl`, `fill_content.tcl`: the old side; `trust.tcl` for multi.sh.
- `check.tcl`, `compare.tcl`, `behaviour.tcl`: the new side.
- `live.tcl`: the rig phases.
