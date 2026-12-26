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

## The world: both ways, and what was asked

    tests/upgrade/world/world.sh STORE_DIR plain|split FILL_TREE VISIT_TREE ...
    tests/upgrade/world/both.sh OLD_TREE WORKDIR [plain|split]

Five accounts of one installation talk to each other and to contacts played
by hand, over an in-process server with a real archive for each account and
each room (`world/server.tcl`, which writes down every question asked of
one). `fill.tcl` (the old tree) leaves chats, two private rooms and an open
one, an album and files in the clear and sealed, corrections, retractions,
reactions, replies, OMEMO 0.3 and 2, Megolm with lines that wait for a key,
OTR, calls, pins, a mute, drafts in the sync store, read and unread lines, a
line whose store failed, a line held for its sender's device list, and an
archive walk cut after two pages by the end of the process; `split` keeps
it all encrypted in two tiers and has messages come while the main one is
shut (`shut.tcl`). `visit.tcl` opens it with the next tree, lets it catch up
and has everybody write to everybody.

`both.sh` makes one store and opens it NEW, OLD, NEW, and beside it OLD, OLD,
OLD: what the new version finds, asks and leaves is held to what the old one
would (PASS or FAIL a line, exit status 1 on a FAIL). `compare.tcl` shows
the facts side by side, two snapshots row by row, or the questions of one
visit.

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
