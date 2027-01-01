# Integration rigs

The integration suites (`tests/integration`) run against real servers, one
rig per server: the server in a container, the OMEMO echo bots beside it
(`tests/servers/with_<server>.sh`). A case a server cannot pass is marked
off it (`notProsody`, `notEjabberd`, ...) and skipped there; each
launcher's header says what its server lacks.

Prosody, ejabberd and Openfire are the primary servers: the release gate
(`make gate`, `docker/gate.sh`, `make test-tacky-rigs`) runs their rigs, and
a failure on any of them fails it (Openfire since 2026-12-14). MongooseIM,
ejabberd's relative, runs apart (`make test-tacky-mongooseim`, or
`tests/servers/sharded.sh mongooseim`) and informs the gate without failing
it; its gaps are filled where that is cheap.

The ejabberd rig runs ProcessOne's 26.12 with the modules of
[anotherim-server](https://dev.another.im/another-im/anotherim-server)
202612.1 (Client Access Management, Megolm's claim service), when that image
is on the machine; `EJABBERD_SERVER_IMAGE=` leaves them out. An older
release: `XMPP_IMAGE=ghcr.io/processone/ejabberd:26.09`.

`XMPP_APUSH=1` starts anotherim-server's own image instead, ejabberd's or
Prosody's, with its push module on: `test_push_ours.tcl` and
`test_push_killed.tcl` (a phone killed while open) run there alone, and
`test_push_wakes.tcl` on any of them. `RIG_RESTARTS=_build/restarts` lets a
suite have the server started again.

The Matrix gateway suites (`test_matrix_gateway.tcl`,
`test_matrix_key_backup.tcl`) run on every rig: each brings up a Matrix
gateway (an XEP-0114 component) of its own on the server's component
listener. So do the Megolm suites with no gateway (`test_megolm_*.tcl`).

Two rigs federate over s2s on the loopback with `tests/servers/s2s_pair.sh`
(the first rig Openfire, ejabberd or Prosody on example.local with the OMEMO
bots, the peer ejabberd or Prosody on remote.local; the suites get the peer
as `E2E_REMOTE_*`, the `s2sRig` constraint). Openfire's offline store is off
on its rig unless `XMPP_OFFLINE` names one; the pair turns on a production
server's (`store_and_bounce`). `test_catchup_e2e.tcl` runs on every rig and
pair.

`tools/rig-matrix.py` writes both tables below, and `make stats` runs it.
Do not edit them by hand.

## By the sources

What each suite asks of each server, read from the cases' constraints.
"Marked" means the server lacks a feature the case needs. "Depends" means
the rig or the build decides when the suite loads (media, uploads, a
server module).

<!-- stats:rigs -->
Each cell: cases that run / are marked off this server / depend on the
rig or build (and `?` for cases whose constraints this reader could not
resolve).

| suite | cases | Prosody | ejabberd | MongooseIM | Openfire | pod |
|---|---:|---:|---:|---:|---:|---:|
| test_account_password.tcl | 7 | 3 / 2 / 2 | 3 / 0 / 4 | 3 / 3 / 1 | 3 / 0 / 4 | 3 / 0 / 4 |
| test_active_chats.tcl | 9 | 0 / 0 / 9 | 0 / 0 / 9 | 0 / 0 / 9 | 0 / 0 / 9 | 0 / 0 / 9 |
| test_album.tcl | 10 | 0 / 0 / 10 | 0 / 0 / 10 | 0 / 1 / 9 | 0 / 0 / 10 | 0 / 0 / 10 |
| test_album_devices.tcl | 2 | 0 / 0 / 2 | 0 / 0 / 2 | 0 / 0 / 2 | 0 / 0 / 2 | 0 / 0 / 2 |
| test_anonymous.tcl | 7 | 0 / 1 / 6 | 0 / 0 / 7 | 0 / 1 / 6 | 0 / 1 / 6 | 0 / 0 / 7 |
| test_apps.tcl | 4 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 |
| test_avatar.tcl | 14 | 13 / 0 / 1 | 13 / 0 / 1 | 13 / 0 / 1 | 13 / 0 / 1 | 13 / 0 / 1 |
| test_avatar_offline.tcl | 1 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 |
| test_blocking.tcl | 4 | 3 / 0 / 1 | 3 / 0 / 1 | 3 / 0 / 1 | 3 / 0 / 1 | 3 / 0 / 1 |
| test_bookmarks.tcl | 5 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 |
| test_bookmarks_autojoin.tcl | 10 | 10 / 0 / 0 | 10 / 0 / 0 | 10 / 0 / 0 | 10 / 0 / 0 | 10 / 0 / 0 |
| test_calls.tcl | 15 | 0 / 0 / 15 | 0 / 0 / 15 | 0 / 0 / 15 | 0 / 0 / 15 | 0 / 0 / 15 |
| test_calls_crossversion.tcl | 11 | 0 / 0 / 11 | 0 / 0 / 11 | 0 / 0 / 11 | 0 / 0 / 11 | 0 / 0 / 11 |
| test_calls_elsewhere.tcl | 18 | 4 / 1 / 13 | 5 / 0 / 13 | 5 / 0 / 13 | 4 / 1 / 13 | 5 / 0 / 13 |
| test_caps2.tcl | 2 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_carbons.tcl | 5 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 |
| test_catchup.tcl | 8 | 4 / 1 / 3 | 4 / 0 / 4 | 4 / 0 / 4 | 4 / 0 / 4 | 4 / 0 / 4 |
| test_catchup_e2e.tcl | 23 | 15 / 0 / 8 | 15 / 0 / 8 | 15 / 0 / 8 | 15 / 0 / 8 | 15 / 0 / 8 |
| test_catchup_gaps.tcl | 2 | 1 / 1 / 0 | 2 / 0 / 0 | 1 / 1 / 0 | 1 / 1 / 0 | 2 / 0 / 0 |
| test_catchup_history.tcl | 20 | 16 / 0 / 4 | 16 / 0 / 4 | 16 / 0 / 4 | 16 / 1 / 3 | 16 / 0 / 4 |
| test_catchup_rooms.tcl | 8 | 1 / 2 / 5 | 2 / 0 / 6 | 1 / 2 / 5 | 1 / 2 / 5 | 2 / 0 / 6 |
| test_catchup_walk.tcl | 5 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 |
| test_chat_unread.tcl | 1 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 |
| test_chatlist_sync.tcl | 6 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 |
| test_chatstates.tcl | 6 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 |
| test_clients.tcl | 6 | 0 / 0 / 6 | 0 / 0 / 6 | 0 / 6 / 0 | 0 / 0 / 6 | 0 / 0 / 6 |
| test_clock_skew.tcl | 3 | 2 / 0 / 1 | 2 / 0 / 1 | 2 / 0 / 1 | 2 / 0 / 1 | 2 / 0 / 1 |
| test_component.tcl | 7 | 6 / 0 / 1 | 6 / 0 / 1 | 6 / 0 / 1 | 6 / 0 / 1 | 6 / 0 / 1 |
| test_component_lease.tcl | 3 | 2 / 1 / 0 | 2 / 1 / 0 | 2 / 1 / 0 | 1 / 2 / 0 | 3 / 0 / 0 |
| test_connection.tcl | 12 | 12 / 0 / 0 | 12 / 0 / 0 | 12 / 0 / 0 | 12 / 0 / 0 | 12 / 0 / 0 |
| test_connection_interrupts.tcl | 17 | 14 / 0 / 3 | 14 / 0 / 3 | 14 / 0 / 3 | 14 / 0 / 3 | 14 / 0 / 3 |
| test_corrections.tcl | 10 | 10 / 0 / 0 | 10 / 0 / 0 | 8 / 2 / 0 | 9 / 1 / 0 | 10 / 0 / 0 |
| test_delay.tcl | 3 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_entity_answers.tcl | 7 | 7 / 0 / 0 | 7 / 0 / 0 | 7 / 0 / 0 | 7 / 0 / 0 | 7 / 0 / 0 |
| test_ephemeral.tcl | 6 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 5 / 1 / 0 | 6 / 0 / 0 |
| test_fast.tcl | 7 | 0 / 0 / 7 | 0 / 0 / 7 | 0 / 4 / 3 | 0 / 0 / 7 | 0 / 0 / 7 |
| test_file.tcl | 11 | 0 / 0 / 11 | 0 / 0 / 11 | 0 / 0 / 11 | 0 / 0 / 11 | 0 / 0 / 11 |
| test_file_senders.tcl | 2 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_flaky_send.tcl | 9 | 9 / 0 / 0 | 9 / 0 / 0 | 9 / 0 / 0 | 9 / 0 / 0 | 9 / 0 / 0 |
| test_gateway_register.tcl | 1 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 |
| test_gateway_upload.tcl | 3 | 0 / 0 / 3 | 0 / 0 / 3 | 0 / 0 / 3 | 0 / 0 / 3 | 0 / 0 / 3 |
| test_groupcall.tcl | 29 | 0 / 0 / 29 | 0 / 1 / 28 | 0 / 2 / 27 | 0 / 1 / 28 | 0 / 0 / 29 |
| test_groupcall_omemo.tcl | 7 | 0 / 0 / 7 | 0 / 0 / 7 | 0 / 0 / 7 | 0 / 0 / 7 | 0 / 0 / 7 |
| test_groupcall_video.tcl | 13 | 0 / 0 / 13 | 0 / 0 / 13 | 0 / 0 / 13 | 0 / 0 / 13 | 0 / 0 / 13 |
| test_history.tcl | 4 | 0 / 0 / 4 | 0 / 0 / 4 | 0 / 0 / 4 | 0 / 0 / 4 | 0 / 0 / 4 |
| test_history_late_device.tcl | 4 | 0 / 0 / 4 | 0 / 0 / 4 | 0 / 0 / 4 | 0 / 0 / 4 | 0 / 0 / 4 |
| test_identify.tcl | 6 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 |
| test_interop_dino.tcl | 8 | 0 / 0 / 8 | 0 / 0 / 8 | 0 / 0 / 8 | 0 / 0 / 8 | 0 / 0 / 8 |
| test_interop_movim.tcl | 3 | 0 / 0 / 3 | 0 / 0 / 3 | 0 / 0 / 3 | 0 / 0 / 3 | 0 / 0 / 3 |
| test_interop_qxmpp.tcl | 6 | 0 / 0 / 6 | 0 / 0 / 6 | 0 / 0 / 6 | 0 / 0 / 6 | 0 / 0 / 6 |
| test_jinglefile_jet2.tcl | 2 | 0 / 0 / 2 | 0 / 0 / 2 | 0 / 0 / 2 | 0 / 0 / 2 | 0 / 0 / 2 |
| test_jinglefile_p2p.tcl | 7 | 2 / 0 / 5 | 2 / 0 / 5 | 2 / 0 / 5 | 2 / 0 / 5 | 2 / 0 / 5 |
| test_jinglefile_s5b.tcl | 3 | 0 / 0 / 3 | 0 / 0 / 3 | 0 / 0 / 3 | 0 / 1 / 2 | 0 / 0 / 3 |
| test_matrix_gateway.tcl | 13 | 13 / 0 / 0 | 13 / 0 / 0 | 13 / 0 / 0 | 13 / 0 / 0 | 13 / 0 / 0 |
| test_matrix_key_backup.tcl | 3 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_mds.tcl | 13 | 7 / 0 / 6 | 7 / 0 / 6 | 7 / 0 / 6 | 6 / 1 / 6 | 7 / 0 / 6 |
| test_meetings.tcl | 2 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_megolm_dm.tcl | 9 | 0 / 0 / 9 | 0 / 0 / 9 | 0 / 0 / 9 | 0 / 0 / 9 | 0 / 0 / 9 |
| test_megolm_keys.tcl | 10 | 0 / 0 / 10 | 0 / 0 / 10 | 0 / 0 / 10 | 0 / 0 / 10 | 0 / 0 / 10 |
| test_megolm_mux.tcl | 11 | 0 / 0 / 11 | 0 / 0 / 11 | 0 / 0 / 11 | 0 / 0 / 11 | 0 / 0 / 11 |
| test_megolm_room.tcl | 6 | 0 / 0 / 6 | 0 / 0 / 6 | 0 / 0 / 6 | 0 / 0 / 6 | 0 / 0 / 6 |
| test_megolm_todevice.tcl | 4 | 0 / 0 / 4 | 0 / 0 / 4 | 0 / 0 / 4 | 0 / 0 / 4 | 0 / 0 / 4 |
| test_megolm_trust.tcl | 9 | 0 / 0 / 9 | 0 / 0 / 9 | 0 / 0 / 9 | 0 / 0 / 9 | 0 / 0 / 9 |
| test_megolm_voice.tcl | 13 | 0 / 0 / 13 | 0 / 0 / 13 | 0 / 0 / 13 | 0 / 0 / 13 | 0 / 0 / 13 |
| test_message.tcl | 14 | 11 / 0 / 3 | 11 / 1 / 2 | 11 / 0 / 3 | 11 / 0 / 3 | 11 / 0 / 3 |
| test_message_delete.tcl | 1 | 0 / 0 / 1 | 0 / 0 / 1 | 0 / 0 / 1 | 0 / 0 / 1 | 0 / 0 / 1 |
| test_microblog.tcl | 7 | 7 / 0 / 0 | 7 / 0 / 0 | 2 / 5 / 0 | 4 / 3 / 0 | 7 / 0 / 0 |
| test_mood_geoloc.tcl | 7 | 2 / 0 / 5 | 2 / 0 / 5 | 2 / 4 / 1 | 2 / 0 / 5 | 2 / 0 / 5 |
| test_mtproto_gateway.tcl | 4 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 |
| test_muc_captcha.tcl | 6 | 2 / 4 / 0 | 2 / 0 / 4 | 2 / 4 / 0 | 2 / 4 / 0 | 2 / 0 / 4 |
| test_muc_config.tcl | 5 | 5 / 0 / 0 | 5 / 0 / 0 | 4 / 1 / 0 | 4 / 1 / 0 | 5 / 0 / 0 |
| test_muc_edit.tcl | 6 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 |
| test_muc_ghost.tcl | 5 | 0 / 5 / 0 | 0 / 0 / 5 | 0 / 5 / 0 | 0 / 5 / 0 | 0 / 0 / 5 |
| test_muc_hats.tcl | 3 | 0 / 3 / 0 | 3 / 0 / 0 | 1 / 2 / 0 | 0 / 3 / 0 | 3 / 0 / 0 |
| test_muc_invite.tcl | 11 | 9 / 2 / 0 | 9 / 1 / 1 | 9 / 1 / 1 | 8 / 2 / 1 | 10 / 0 / 1 |
| test_muc_membership.tcl | 2 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_muc_mention.tcl | 4 | 1 / 0 / 3 | 0 / 1 / 3 | 0 / 2 / 2 | 0 / 1 / 3 | 1 / 0 / 3 |
| test_muc_moderation.tcl | 12 | 12 / 0 / 0 | 12 / 0 / 0 | 12 / 0 / 0 | 12 / 0 / 0 | 12 / 0 / 0 |
| test_muc_own_nick.tcl | 6 | 6 / 0 / 0 | 6 / 0 / 0 | 4 / 2 / 0 | 5 / 1 / 0 | 6 / 0 / 0 |
| test_muc_own_presence.tcl | 2 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_muc_pm_nick.tcl | 3 | 3 / 0 / 0 | 3 / 0 / 0 | 2 / 1 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_muc_readers.tcl | 4 | 4 / 0 / 0 | 4 / 0 / 0 | 2 / 2 / 0 | 2 / 2 / 0 | 4 / 0 / 0 |
| test_muc_rejoin.tcl | 26 | 23 / 0 / 3 | 23 / 0 / 3 | 22 / 1 / 3 | 23 / 0 / 3 | 23 / 0 / 3 |
| test_muc_removal.tcl | 3 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_muc_server_joins.tcl | 15 | 0 / 0 / 15 | 0 / 0 / 15 | 0 / 0 / 15 | 0 / 0 / 15 | 0 / 0 / 15 |
| test_muc_threads.tcl | 3 | 3 / 0 / 0 | 3 / 0 / 0 | 2 / 1 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_mucservice.tcl | 7 | 7 / 0 / 0 | 7 / 0 / 0 | 7 / 0 / 0 | 7 / 0 / 0 | 7 / 0 / 0 |
| test_mucsub.tcl | 22 | 0 / 22 / 0 | 22 / 0 / 0 | 0 / 22 / 0 | 0 / 22 / 0 | 22 / 0 / 0 |
| test_mute_sync.tcl | 6 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 |
| test_mux_create.tcl | 2 | 0 / 0 / 2 | 0 / 0 / 2 | 0 / 0 / 2 | 0 / 0 / 2 | 0 / 0 / 2 |
| test_mux_leave.tcl | 4 | 0 / 0 / 4 | 0 / 0 / 4 | 0 / 0 / 4 | 0 / 0 / 4 | 0 / 0 / 4 |
| test_mux_mention.tcl | 1 | 0 / 0 / 1 | 0 / 0 / 1 | 0 / 0 / 1 | 0 / 0 / 1 | 0 / 0 / 1 |
| test_mux_omemo.tcl | 9 | 0 / 0 / 9 | 0 / 0 / 9 | 0 / 0 / 9 | 0 / 0 / 9 | 0 / 0 / 9 |
| test_mux_perms.tcl | 1 | 0 / 0 / 1 | 0 / 0 / 1 | 0 / 0 / 1 | 0 / 0 / 1 | 0 / 0 / 1 |
| test_mux_subreq.tcl | 2 | 0 / 0 / 2 | 0 / 0 / 2 | 0 / 0 / 2 | 0 / 0 / 2 | 0 / 0 / 2 |
| test_mux_voice.tcl | 33 | 0 / 0 / 33 | 0 / 0 / 33 | 0 / 0 / 33 | 0 / 0 / 33 | 0 / 0 / 33 |
| test_mux_voice_blocked.tcl | 5 | 0 / 0 / 5 | 0 / 0 / 5 | 0 / 0 / 5 | 0 / 0 / 5 | 0 / 0 / 5 |
| test_mux_voice_peer.tcl | 1 | 0 / 0 / 1 | 0 / 0 / 1 | 0 / 0 / 1 | 0 / 0 / 1 | 0 / 0 / 1 |
| test_oauth.tcl | 12 | 8 / 4 / 0 | 4 / 8 / 0 | 0 / 12 / 0 | 0 / 12 / 0 | 12 / 0 / 0 |
| test_omemo.tcl | 11 | 11 / 0 / 0 | 11 / 0 / 0 | 11 / 0 / 0 | 11 / 0 / 0 | 11 / 0 / 0 |
| test_omemo2_interop.tcl | 22 | 0 / 0 / 22 | 0 / 0 / 22 | 0 / 0 / 22 | 0 / 0 / 22 | 0 / 0 / 22 |
| test_omemo_atm.tcl | 5 | 4 / 0 / 1 | 4 / 0 / 1 | 4 / 0 / 1 | 4 / 0 / 1 | 4 / 0 / 1 |
| test_omemo_first_line.tcl | 1 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 |
| test_omemo_flood.tcl | 1 | 0 / 0 / 1 | 0 / 0 / 1 | 0 / 0 / 1 | 0 / 0 / 1 | 0 / 0 / 1 |
| test_omemo_link.tcl | 1 | 0 / 0 / 1 | 0 / 0 / 1 | 0 / 1 / 0 | 0 / 0 / 1 | 0 / 0 / 1 |
| test_omemo_new_device.tcl | 1 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 |
| test_omemo_peers.tcl | 2 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_omemo_trust_start.tcl | 6 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 |
| test_otr.tcl | 7 | 5 / 0 / 2 | 5 / 0 / 2 | 5 / 0 / 2 | 5 / 0 / 2 | 5 / 0 / 2 |
| test_own_notify.tcl | 5 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 |
| test_ox.tcl | 3 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_pep_access.tcl | 4 | 3 / 0 / 1 | 3 / 0 / 1 | 3 / 0 / 1 | 3 / 0 / 1 | 3 / 0 / 1 |
| test_pep_statuses.tcl | 8 | 8 / 0 / 0 | 8 / 0 / 0 | 8 / 0 / 0 | 8 / 0 / 0 | 8 / 0 / 0 |
| test_polls.tcl | 4 | 4 / 0 / 0 | 4 / 0 / 0 | 0 / 4 / 0 | 4 / 0 / 0 | 4 / 0 / 0 |
| test_pte_reseal.tcl | 2 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_pubsub_generic.tcl | 2 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_push.tcl | 4 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 |
| test_push_killed.tcl | 2 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_push_ours.tcl | 9 | 0 / 0 / 9 | 0 / 0 / 9 | 0 / 0 / 9 | 0 / 0 / 9 | 0 / 0 / 9 |
| test_push_public.tcl | 4 | 2 / 0 / 2 | 2 / 0 / 2 | 2 / 0 / 2 | 2 / 0 / 2 | 2 / 0 / 2 |
| test_push_wakes.tcl | 17 | 5 / 0 / 12 | 5 / 0 / 12 | 5 / 0 / 12 | 5 / 0 / 12 | 5 / 0 / 12 |
| test_reactions.tcl | 5 | 4 / 0 / 1 | 4 / 0 / 1 | 4 / 0 / 1 | 4 / 0 / 1 | 4 / 0 / 1 |
| test_receipts.tcl | 4 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 |
| test_register.tcl | 6 | 3 / 3 / 0 | 5 / 0 / 1 | 0 / 6 / 0 | 3 / 2 / 1 | 5 / 0 / 1 |
| test_register_invite.tcl | 3 | 0 / 1 / 2 | 0 / 1 / 2 | 0 / 2 / 1 | 0 / 0 / 3 | 0 / 0 / 3 |
| test_replies.tcl | 6 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 |
| test_retraction.tcl | 8 | 7 / 1 / 0 | 7 / 0 / 1 | 7 / 1 / 0 | 7 / 0 / 1 | 7 / 0 / 1 |
| test_room_first_line.tcl | 8 | 8 / 0 / 0 | 8 / 0 / 0 | 8 / 0 / 0 | 8 / 0 / 0 | 8 / 0 / 0 |
| test_room_rate.tcl | 2 | 0 / 0 / 2 | 0 / 0 / 2 | 0 / 0 / 2 | 0 / 0 / 2 | 0 / 0 / 2 |
| test_room_resume.tcl | 1 | 0 / 1 / 0 | 1 / 0 / 0 | 0 / 1 / 0 | 0 / 1 / 0 | 1 / 0 / 0 |
| test_roster.tcl | 2 | 1 / 0 / 1 | 1 / 0 / 1 | 0 / 1 / 1 | 0 / 1 / 1 | 1 / 0 / 1 |
| test_sasl2_switch.tcl | 8 | 1 / 0 / 7 | 1 / 0 / 7 | 1 / 0 / 7 | 1 / 0 / 7 | 1 / 0 / 7 |
| test_sealed_only.tcl | 2 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_selfchat.tcl | 3 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_shared_pins.tcl | 6 | 4 / 0 / 2 | 4 / 0 / 2 | 4 / 0 / 2 | 4 / 0 / 2 | 4 / 0 / 2 |
| test_sm_window.tcl | 2 | 1 / 0 / 1 | 1 / 0 / 1 | 1 / 0 / 1 | 1 / 0 / 1 | 1 / 0 / 1 |
| test_spaces.tcl | 3 | 1 / 2 / 0 | 3 / 0 / 0 | 1 / 2 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_special_jids.tcl | 3 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_stickers.tcl | 8 | 0 / 0 / 8 | 0 / 0 / 8 | 0 / 1 / 7 | 0 / 1 / 7 | 0 / 0 / 8 |
| test_strangers.tcl | 5 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 |
| test_stream_caps.tcl | 2 | 0 / 0 / 2 | 0 / 0 / 2 | 0 / 0 / 2 | 0 / 0 / 2 | 0 / 0 / 2 |
| test_subscription_one_action.tcl | 1 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 |
| test_sync_store.tcl | 8 | 7 / 0 / 1 | 7 / 0 / 1 | 7 / 0 / 1 | 7 / 0 / 1 | 7 / 0 / 1 |
| test_ticks.tcl | 3 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_tier_keep.tcl | 11 | 9 / 0 / 2 | 9 / 0 / 2 | 3 / 8 / 0 | 9 / 0 / 2 | 9 / 0 / 2 |
| test_two_devices.tcl | 8 | 7 / 0 / 1 | 7 / 0 / 1 | 6 / 1 / 1 | 6 / 1 / 1 | 7 / 0 / 1 |
| test_vcard4.tcl | 6 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 |
| test_verify.tcl | 3 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_wake_unread.tcl | 7 | 0 / 0 / 7 | 0 / 0 / 7 | 0 / 0 / 7 | 0 / 0 / 7 | 0 / 0 / 7 |
| test_webxdc.tcl | 5 | 1 / 0 / 4 | 1 / 0 / 4 | 1 / 0 / 4 | 1 / 0 / 4 | 1 / 0 / 4 |
| **total** | **1009** | **498 / 57 / 454** | **526 / 14 / 469** | **461 / 116 / 432** | **477 / 75 / 457** | **537 / 0 / 472** |

Dead cases, marked off every server: none.
<!-- /stats:rigs -->

## Openfire and MongooseIM

Each launcher's header lists what its server lacks and the faults the
suites ran into. The cases marked off these two servers in the round of
2026-12-14 (1.4.0-rc3's rigs: Openfire 34 failed, MongooseIM 15), each for
a server's limit no client can work around; no upstream issue is known
for any of them unless one is named.

| case(s) | marked | why |
|---|---|---|
| `test_calls_elsewhere.tcl` (11 off-the-stream and callee-offline cases), `test_clock_skew.tcl` stored-propose-rings, `test_omemo_atm.tcl` bob-away, `test_megolm_keys.tcl` fallback-offline, `test_megolm_todevice.tcl` offline-catchup, `test_shared_pins.tcl` 1to1 reconnect and room history | `notOpenfire` | Openfire 5.1.2 archives only messages with a `<body/>` (the [monitoring plugin](https://github.com/igniterealtime/openfire-monitoring-plugin)'s ArchiveInterceptor), rooms included, and its rig's offline store is off (it flushes copies with no stanza-id, archived twice): a bodiless call message, trust message, to-device key or pin marker never reaches a session that was away. |
| `test_wake_unread.tcl` (all 7) | `notOpenfire` | Openfire stamps no XEP-0359 stanza-id on a one-to-one message it delivers, though it advertises `urn:xmpp:mam:2`; a XEP-0490 read point names one. |
| `test_sync_store.tcl` whitelist-names-the-reader | `notOpenfire` | A whitelist node's member is still refused (stored as outcast), as `test_pep_access.tcl` found. |
| `test_stickers.tcl` room-without-archive-reply | `notOpenfire notMongoose` | Neither server can keep a room out of its archive (MongooseIM's form has no field for it; Openfire stamps stanza-ids whatever `muc#roomconfig_enablelogging` says), as in `test_muc_readers.tcl`. |
| `test_jinglefile_s5b.tcl` through-mod-proxy65 | `notOpenfire` | Openfire's XEP-0065 proxy (on its rig since 2026-12-14: found, its streamhost answered, the direct case passing) takes neither side's SOCKS5 connection; not settled. |
| `test_active_chats.tcl` (all 9) | `notOpenfire` | The seeding's senders are a component's JIDs, and Openfire archives nothing they write to an account (a MAM query `with` one counts 0), besides stamping no stanza-id for the read points. |

What was ours or the rig's, and is fixed: `test_muc_threads.tcl` read its
counts doubled on both servers because both cases used one room and these
servers keep a room's archive after the room is gone (each case has a room
of its own now); `test_catchup_history.tcl` counted rows with no server id
as one id twice (Openfire); `test_muc_edit.tcl`'s private-chat case makes
its room semi-anonymous where the server's instant room is not (Openfire);
`test_subscription_one_action.tcl` and `test_special_jids.tcl` expect each
server's own answer (no pre-approval on either; a roster name's newline
a space on both); MongooseIM's rig serves RFC 7395 over TLS on a port of
its own (`XMPP_WS_URL`, `test_sasl2_switch.tcl`) and allows outgoing s2s,
so a domain nobody knows is refused as unreachable (`test_identify.tcl`).
Four more MongooseIM failures of the same round, which came only late in
a long run: `test_mds.tcl`'s two 1:1 cases read the node as soon as B's
read point moved, which A's displayed marker moves too (its carbon), and
MongooseIM's refusal of publish-options on a node that exists makes the
item take five round trips, over a second late in a run (the cases wait
for the item now); `test_own_notify.tcl` and `test_stickers.tcl`'s OMEMO
room read the peer's device list before the peer had published it (each
case's devices are new, and accounts that are no contacts get no event of
a list, which is asked again only after 30 s), so the cases wait for the
lists. And one was the library's: a resumed stream knew nothing of the
account's PEP service until the next fresh one, so a private publish (a
read point, a bookmark) waited a minute and was refused; the features
known before the drop hold again at the resume since 1.4.0-rc4.

Openfire's coverage (2026-12-14): every case marked `notOpenfire` was run
on its rig with the mark lifted. Those it passed run there now: seven of
`test_muc_server_joins.tcl` (Openfire answers as ejabberd does), two of
`test_register.tcl` and the metadata case of `test_microblog.tcl`; its rig
serves XEP-0065 (`test_jinglefile_s5b.tcl`). The rest stay marked, each
with its reason beside the case and in `with_openfire.sh`'s header: no
SASL2, FAST, OAuth, XEP-0158 registration forms, client access lists, MUC/Sub,
hats, moderation, mention notifications or room proof of work; the body-only
archive and the missing one-to-one stanza-id; PEP caps filtering and the
outcast member; the ejabberd-only admin API.

**anotherim-server's Openfire** (2026-12-25): the same launcher runs that
image in place of the plain 5.1.2,
`OPENFIRE_IMAGE=localhost/...:TAG tests/servers/with_openfire.sh ...`
(`tests/servers/openfire/ours.sh`: the image as it is, with its own settings
and a few lines of the rig's after them, a PostgreSQL beside it). The marks:
`notPlainOpenfire` is for what 5.1.2 lacks and that image has (the case runs
on the image), `notOpenfire` for what neither has, `notOurOpenfire` for what
that image does otherwise. The image keeps messages for an account that is
away and hands them over live, beside its archive, so a case that counts what
the archive's walk brought is skipped there (`walkBringsAll`). It has no
MUC/Sub, hats, OAuth, archive preferences, mention notifications for the
absent, CAPTCHA rooms, or XEP-0065 proxy.

**MongooseIM 6.13.0** (2026-12-25): the rig builds it from the source tag,
with FAST on. Every case marked `notMongoose` was tried with the mark
lifted. What the server has now runs there: push (`test_push*.tcl`), the
read points (`test_mds.tcl`), the active chats, rooms after a cut that was
resumed, a file named outside ASCII. Four of its ways hid faults of the
library behind a mark or a wait in the case, mended since 1.5.0-rc3: a FAST
token taken with no proof shut the account out; push named on the server's
address alone was read as no push; a refused upload of a file named with a
space or in Cyrillic was not tried again; a bookmark written as the account
closed was taken back for the refusal of its publish-options. Three things
to know of an account there: its rooms put it out at every resumed stream
(the bookmark joins them again at once), an archived correction in a room is
tied to nobody (no occupant ids) and shows as a message of its own, and
mod_pubsub_old shows a private node's items to every contact whose client
asks for the node, the list of allowed readers or not (seen for read points;
bookmarks with their room passwords by the look of it, unproven; the
library's own stores are sealed).

Whom that server wakes is the admin's choice. By default a phone is woken for
a message with a written body, when its account is signed out or its app had
said it was in the background. A phone that lost its link is not woken until
its session ends (ten minutes unless set), and a call wakes nobody. Push rules
(since 6.9) change both, and we advise them to anyone who runs MongooseIM with
mobile clients; they take the place of the default, so all three are needed:

```toml
[[modules.mod_event_pusher.push.rules]]
  conditions = [{ hint = "no_store" }]
  action = "skip"

# A message. unack_msg: the phone lost its link and its session is held.
[[modules.mod_event_pusher.push.rules]]
  conditions = [
    { event = "msg", body = "non_empty", user_status = "offline" },
    { event = "msg", body = "non_empty", user_status = "online", client_state = "inactive" },
    { event = "unack_msg", body = "non_empty" }
  ]
  action = "push"
  content = "message"

# A call (XEP-0353): it has no body, so it needs a rule of its own.
[[modules.mod_event_pusher.push.rules]]
  conditions = [
    { event = "msg", jingle = true, user_status = "offline" },
    { event = "msg", jingle = true, user_status = "online", client_state = "inactive" },
    { event = "unack_msg", jingle = true }
  ]
  action = "push"
  content = "jingle"
```

An app that was in the background when its link was lost is woken twice for a
message, once by each condition: the server cannot tell the two apart. The
second wake finds nothing new.

The rig runs either way: as it comes by default, by these rules with
`XMPP_PUSH_RULES=1`. `test_push_wakes.tcl` holds both answers.

What stays marked, by what is missing: MUC/Sub, OAuth, client lists
(XEP-0494), hats, moderation, occupant ids, CAPTCHA and invitation forms, a
room without an archive, status 104, a node's metadata and an item's
publisher, and a sign-in by a token alone.

## Measured

The last recorded run of every rig (`tests/servers/sharded.sh`, then
`make stats RIG_LOGS=_build/shards`). Its first table is the README's rig
table.

<!-- stats:rigs-measured -->
Measured on 2027-01-01 at commit `57c3af35c` by tests/servers/sharded.sh: Prosody 5 rigs, ejabberd 5 rigs, MongooseIM 4 rigs, Openfire 2 rigs.

| server | passed | failed | skipped |
|---|---:|---:|---:|
| Prosody | 912 | 0 | 179 |
| ejabberd | 966 | 0 | 125 |
| MongooseIM | 779 | 1 | 310 |
| Openfire | 814 | 1 | 275 |

Per suite (passed / failed / skipped), with what the skips named:

| suite | Prosody | ejabberd | MongooseIM | Openfire |
|---|---|---|---|---|
| test_account_password.tcl | 5 / 0 / 2 (notProsody 2) | 6 / 0 / 1 (onProsody 1) | 3 / 0 / 4 (notMongoose 3, onProsody 1) | 6 / 0 / 1 (onProsody 1) |
| test_active_chats.tcl | 9 / 0 / 0 | 9 / 0 / 0 | 9 / 0 / 0 | 9 / 0 / 0 |
| test_album.tcl | 10 / 0 / 0 | 10 / 0 / 0 | 9 / 0 / 1 (notMongoose 1) | 10 / 0 / 0 |
| test_album_devices.tcl | 8 / 0 / 0 | 8 / 0 / 0 | 8 / 0 / 0 | 8 / 0 / 0 |
| test_anonymous.tcl | 1 / 0 / 6 (anonymousPowRig 1, anonymousRig 4, anonymousSasl2Rig 1) | 4 / 0 / 3 (anonymousPowRig 1, anonymousSasl2Rig 1, noAnonymousRig 1) | 0 / 0 / 7 (anonymousPowRig 1, anonymousRig 4, anonymousSasl2Rig 1, noAnonymousRig 1) | 4 / 0 / 3 (anonymousSasl2Rig 1, noAnonymousRig 1, notOpenfire 1) |
| test_apps.tcl | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 |
| test_avatar.tcl | 14 / 0 / 0 | 14 / 0 / 0 | 14 / 0 / 0 | 14 / 0 / 0 |
| test_avatar_offline.tcl | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 |
| test_blocking.tcl | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 |
| test_bookmarks.tcl | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 |
| test_bookmarks_autojoin.tcl | 10 / 0 / 0 | 10 / 0 / 0 | 10 / 0 / 0 | 10 / 0 / 0 |
| test_calls.tcl | 14 / 0 / 1 (turnRig 1) | 15 / 0 / 0 | 14 / 0 / 1 (turnRig 1) | 14 / 0 / 1 (turnRig 1) |
| test_calls_crossversion.tcl | 0 / 0 / 11 (crossPeer 11) | 0 / 0 / 11 (crossPeer 11) | 0 / 0 / 11 (crossPeer 11) | 0 / 0 / 11 (crossPeer 11) |
| test_calls_elsewhere.tcl | 17 / 0 / 1 (notProsody 1) | 18 / 0 / 0 | 18 / 0 / 0 | 17 / 0 / 1 (notOpenfire 1) |
| test_caps2.tcl | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_carbons.tcl | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 |
| test_catchup.tcl | 7 / 0 / 1 (notProsody 1) | 8 / 0 / 0 | 8 / 0 / 0 | 4 / 0 / 4 (walkBringsAll 4) |
| test_catchup_e2e.tcl | 15 / 0 / 10 (ejabberdOnly 2, s2sRig 8) | 16 / 0 / 9 (mucOccupantId 1, s2sRig 8) | 15 / 0 / 10 (ejabberdOnly 2, s2sRig 8) | 15 / 0 / 10 (ejabberdOnly 2, s2sRig 8) |
| test_catchup_gaps.tcl | 1 / 0 / 1 (notProsody 1) | 2 / 0 / 0 | 1 / 0 / 1 (notMongoose 1) | 1 / 0 / 1 (notOpenfire 1) |
| test_catchup_history.tcl | 20 / 0 / 0 | 20 / 0 / 0 | 20 / 0 / 0 | 16 / 0 / 4 (notOpenfire 1, walkBringsAll 3) |
| test_catchup_rooms.tcl | 7 / 0 / 7 (notProsody 7) | 14 / 0 / 0 | 7 / 0 / 7 (notMongoose 7) | 6 / 0 / 8 (notOpenfire 8) |
| test_catchup_walk.tcl | 14 / 0 / 0 | 14 / 0 / 0 | 14 / 0 / 0 | 14 / 0 / 0 |
| test_chat_unread.tcl | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 |
| test_chatlist_sync.tcl | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 |
| test_chatstates.tcl | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 |
| test_clients.tcl | 6 / 0 / 0 | 6 / 0 / 0 | 0 / 0 / 6 (notMongoose 6) | 6 / 0 / 0 |
| test_clock_skew.tcl | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_component.tcl | 7 / 0 / 0 | 7 / 0 / 0 | 7 / 0 / 0 | 7 / 0 / 0 |
| test_component_lease.tcl | 2 / 0 / 1 (notProsody 1) | 2 / 0 / 1 (notEjabberd 1) | 2 / 0 / 1 (notMongoose 1) | 1 / 0 / 2 (notOpenfire 2) |
| test_connection.tcl | 12 / 0 / 0 | 12 / 0 / 0 | 12 / 0 / 0 | 12 / 0 / 0 |
| test_connection_interrupts.tcl | 15 / 0 / 2 (separateBind 1, serverCsi 1) | 15 / 0 / 2 (noServerCsi 1, separateBind 1) | 15 / 0 / 2 (noServerCsi 1, separateBind 1) | 15 / 0 / 2 (noServerCsi 1, separateBind 1) |
| test_corrections.tcl | 11 / 0 / 0 | 11 / 0 / 0 | 8 / 0 / 3 (notMongoose 3) | 10 / 0 / 1 (notOpenfire 1) |
| test_delay.tcl | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_entity_answers.tcl | 7 / 0 / 0 | 7 / 0 / 0 | 7 / 0 / 0 | 7 / 0 / 0 |
| test_ephemeral.tcl | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 5 / 0 / 1 (notOpenfire 1) |
| test_fast.tcl | 6 / 0 / 1 (unprovenFast 1) | 6 / 0 / 1 (unprovenFast 1) | 3 / 0 / 4 (notMongoose 4) | 6 / 0 / 1 (unprovenFast 1) |
| test_file.tcl | 11 / 0 / 0 | 11 / 0 / 0 | 11 / 0 / 0 | 11 / 0 / 0 |
| test_file_senders.tcl | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_flaky_send.tcl | 18 / 0 / 0 | 18 / 0 / 0 | 18 / 0 / 0 | 18 / 0 / 0 |
| test_gateway_register.tcl | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 |
| test_gateway_upload.tcl | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_groupcall.tcl | 31 / 0 / 0 | 30 / 0 / 1 (withServer 1) | 29 / 0 / 2 (withServer 2) | 30 / 0 / 1 (withServer 1) |
| test_groupcall_omemo.tcl | 7 / 0 / 0 | 7 / 0 / 0 | 7 / 0 / 0 | 7 / 0 / 0 |
| test_groupcall_video.tcl | 13 / 0 / 0 | 13 / 0 / 0 | 13 / 0 / 0 | 13 / 0 / 0 |
| test_history.tcl | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 |
| test_history_late_device.tcl | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 |
| test_identify.tcl | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 |
| test_interop_dino.tcl | 0 / 0 / 8 (withServer 8) | 0 / 0 / 8 (withServer 8) | 0 / 0 / 8 (withServer 8) | 0 / 0 / 8 (withServer 8) |
| test_interop_movim.tcl | 0 / 0 / 3 (withServer 3) | 0 / 0 / 3 (withServer 3) | 0 / 0 / 3 (withServer 3) | 0 / 0 / 3 (withServer 3) |
| test_interop_qxmpp.tcl | 0 / 0 / 6 (qxmppRig 6) | 0 / 0 / 6 (qxmppRig 6) | 0 / 0 / 6 (qxmppRig 6) | 0 / 0 / 6 (qxmppRig 6) |
| test_jinglefile_jet2.tcl | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_jinglefile_p2p.tcl | 6 / 0 / 1 (turnRig 1) | 7 / 0 / 0 | 6 / 0 / 1 (turnRig 1) | 6 / 0 / 1 (turnRig 1) |
| test_jinglefile_s5b.tcl | 3 / 0 / 0 | 3 / 0 / 0 | 0 / 0 / 3 (proxy65 3) | 0 / 0 / 3 (proxy65 3) |
| test_matrix_gateway.tcl | 13 / 0 / 0 | 13 / 0 / 0 | 13 / 0 / 0 | 13 / 0 / 0 |
| test_matrix_key_backup.tcl | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_mds.tcl | 13 / 0 / 0 | 13 / 0 / 0 | 13 / 0 / 0 | 12 / 0 / 1 (notOpenfire 1) |
| test_meetings.tcl | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_megolm_dm.tcl | 8 / 0 / 1 (uploadOnDomain 1) | 8 / 0 / 1 (uploadOnDomain 1) | 8 / 0 / 1 (uploadOnDomain 1) | 8 / 0 / 1 (uploadOnDomain 1) |
| test_megolm_keys.tcl | 9 / 0 / 1 (claimRig 1) | 9 / 0 / 1 (claimRig 1) | 9 / 0 / 1 (claimRig 1) | 9 / 0 / 1 (claimRig 1) |
| test_megolm_mux.tcl | 0 / 0 / 11 (muxMegolm 11) | 0 / 0 / 11 (muxMegolm 11) | 0 / 0 / 11 (muxMegolm 11) | 0 / 0 / 11 (muxMegolm 11) |
| test_megolm_room.tcl | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 |
| test_megolm_todevice.tcl | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 |
| test_megolm_trust.tcl | 9 / 0 / 0 | 9 / 0 / 0 | 9 / 0 / 0 | 9 / 0 / 0 |
| test_megolm_voice.tcl | 0 / 0 / 13 (megolmVoiceRig 13) | 0 / 0 / 13 (megolmVoiceRig 13) | 0 / 0 / 13 (megolmVoiceRig 13) | 0 / 0 / 13 (megolmVoiceRig 13) |
| test_message.tcl | 14 / 0 / 0 | 13 / 0 / 1 (notEjabberd 1) | 14 / 0 / 0 | 14 / 0 / 0 |
| test_message_delete.tcl | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 |
| test_microblog.tcl | 7 / 0 / 0 | 7 / 0 / 0 | 2 / 0 / 5 (notMongoose 5) | 4 / 0 / 3 (notOpenfire 3) |
| test_mood_geoloc.tcl | 7 / 0 / 0 | 7 / 0 / 0 | 3 / 0 / 4 (notMongoose 4) | 7 / 0 / 0 |
| test_mtproto_gateway.tcl | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 |
| test_muc_captcha.tcl | 2 / 0 / 4 (notProsody 4) | 4 / 0 / 2 (noRoomPow 2) | 2 / 0 / 4 (notMongoose 4) | 2 / 0 / 4 (notOpenfire 4) |
| test_muc_config.tcl | 5 / 0 / 0 | 5 / 0 / 0 | 4 / 0 / 1 (notMongoose 1) | 4 / 0 / 1 (notOpenfire 1) |
| test_muc_edit.tcl | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 |
| test_muc_ghost.tcl | 0 / 0 / 5 (notProsody 5) | 4 / 0 / 1 (captchaLimit 1) | 0 / 0 / 5 (notMongoose 5) | 0 / 0 / 5 (notOpenfire 5) |
| test_muc_hats.tcl | 0 / 0 / 3 (notProsody 3) | 3 / 0 / 0 | 1 / 0 / 2 (notMongoose 2) | 0 / 0 / 3 (notOpenfire 3) |
| test_muc_invite.tcl | 9 / 0 / 2 (notProsody 2) | 10 / 0 / 1 (notEjabberd 1) | 10 / 0 / 1 (notMongoose 1) | 9 / 0 / 2 (notOpenfire 2) |
| test_muc_membership.tcl | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_muc_mention.tcl | 4 / 0 / 0 | 3 / 0 / 1 (notEjabberd 1) | 2 / 0 / 2 (notMongoose 2) | 3 / 0 / 1 (notOpenfire 1) |
| test_muc_moderation.tcl | 12 / 0 / 0 | 12 / 0 / 0 | 12 / 0 / 0 | 12 / 0 / 0 |
| test_muc_own_nick.tcl | 6 / 0 / 0 | 6 / 0 / 0 | 4 / 0 / 2 (notMongoose 2) | 5 / 0 / 1 (notOpenfire 1) |
| test_muc_own_presence.tcl | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_muc_pm_nick.tcl | 3 / 0 / 0 | 3 / 0 / 0 | 2 / 0 / 1 (notMongoose 1) | 3 / 0 / 0 |
| test_muc_readers.tcl | 4 / 0 / 0 | 4 / 0 / 0 | 2 / 0 / 2 (notMongoose 2) | 2 / 0 / 2 (notOpenfire 2) |
| test_muc_rejoin.tcl | 32 / 0 / 0 | 32 / 0 / 0 | 31 / 0 / 1 (notMongoose 1) | 32 / 0 / 0 |
| test_muc_removal.tcl | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_muc_server_joins.tcl | 10 / 0 / 5 (notProsody 5) | 9 / 0 / 6 (notEjabberd 6) | 0 / 0 / 15 (notMongoose 15) | 7 / 0 / 8 (notOpenfire 8) |
| test_muc_threads.tcl | 3 / 0 / 0 | 3 / 0 / 0 | 2 / 0 / 1 (withServer 1) | 3 / 0 / 0 |
| test_mucservice.tcl | 7 / 0 / 0 | 7 / 0 / 0 | 7 / 0 / 0 | 7 / 0 / 0 |
| test_mucsub.tcl | 0 / 0 / 22 (notProsody 22) | 22 / 0 / 0 | 0 / 0 / 22 (notMongoose 22) | 0 / 0 / 22 (notOpenfire 22) |
| test_mute_sync.tcl | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 |
| test_mux_create.tcl | 2 / 0 / 0 | 2 / 0 / 0 | 0 / 0 / 2 (muxRig 2) | 0 / 0 / 2 (muxRig 2) |
| test_mux_leave.tcl | 4 / 0 / 0 | 4 / 0 / 0 | 0 / 0 / 4 (muxRig 4) | 0 / 0 / 4 (muxRig 4) |
| test_mux_mention.tcl | 0 / 0 / 1 (muxClear 1) | 0 / 0 / 1 (muxClear 1) | 0 / 0 / 1 (muxRig 1) | 0 / 0 / 1 (muxRig 1) |
| test_mux_omemo.tcl | 7 / 0 / 2 (anonRig 1, s2sRig 1) | 8 / 0 / 1 (s2sRig 1) | 0 / 0 / 9 (muxRig 9) | 0 / 0 / 9 (muxRig 9) |
| test_mux_perms.tcl | 1 / 0 / 0 | 1 / 0 / 0 | 0 / 0 / 1 (muxSelfPerms 1) | 0 / 0 / 1 (muxSelfPerms 1) |
| test_mux_subreq.tcl | 2 / 0 / 0 | 2 / 0 / 0 | 0 / 0 / 2 (muxRig 2) | 0 / 0 / 2 (muxRig 2) |
| test_mux_voice.tcl | 33 / 0 / 0 | 33 / 0 / 0 | 0 / 0 / 32 (muxVoiceRig 32) | 0 / 0 / 32 (muxVoiceRig 32) |
| test_mux_voice_blocked.tcl | 0 / 0 / 5 (rigPod 5) | 0 / 0 / 5 (rigPod 5) | 0 / 0 / 5 (muxVoiceRig 5) | 0 / 0 / 5 (muxVoiceRig 5) |
| test_mux_voice_peer.tcl | 0 / 0 / 1 (muxVoicePeer 1) | 0 / 0 / 1 (muxVoicePeer 1) | 0 / 0 / 1 (muxVoicePeer 1) | 0 / 0 / 1 (muxVoicePeer 1) |
| test_oauth.tcl | 8 / 0 / 4 (notProsody 4) | 4 / 0 / 8 (notEjabberd 8) | 0 / 0 / 12 (notMongoose 12) | 0 / 0 / 12 (notOpenfire 12) |
| test_omemo.tcl | 11 / 0 / 0 | 11 / 0 / 0 | 11 / 0 / 0 | 11 / 0 / 0 |
| test_omemo2_interop.tcl | 22 / 0 / 0 | 22 / 0 / 0 | 22 / 0 / 0 | 22 / 0 / 0 |
| test_omemo_atm.tcl | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 |
| test_omemo_first_line.tcl | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_omemo_flood.tcl | 0 / 0 / 1 (c2sShaped 1) | 0 / 0 / 1 (c2sShaped 1) | 0 / 0 / 1 (c2sShaped 1) | 0 / 0 / 1 (c2sShaped 1) |
| test_omemo_link.tcl | 1 / 0 / 0 | 1 / 0 / 0 | 0 / 0 / 1 (notMongoose 1) | 1 / 0 / 0 |
| test_omemo_new_device.tcl | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 |
| test_omemo_peers.tcl | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_omemo_trust_start.tcl | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 |
| test_otr.tcl | 7 / 0 / 0 | 7 / 0 / 0 | 7 / 0 / 0 | 7 / 0 / 0 |
| test_own_notify.tcl | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 |
| test_ox.tcl | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_pep_access.tcl | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 |
| test_pep_statuses.tcl | 8 / 0 / 0 | 8 / 0 / 0 | 8 / 0 / 0 | 8 / 0 / 0 |
| test_polls.tcl | 4 / 0 / 0 | 4 / 0 / 0 | 0 / 0 / 4 (withServer 4) | 4 / 0 / 0 |
| test_pte_reseal.tcl | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_pubsub_generic.tcl | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_push.tcl | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 |
| test_push_killed.tcl | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_push_ours.tcl | 14 / 0 / 1 (ejabberdRig 1) | 15 / 0 / 0 | 0 / 0 / 15 (apushRig 15) | 0 / 0 / 15 (apushRig 15) |
| test_push_public.tcl | 2 / 0 / 2 (stockPush 2) | 2 / 0 / 2 (stockPush 2) | 4 / 0 / 0 | 4 / 0 / 0 |
| test_push_wakes.tcl | 26 / 0 / 7 (ejabberdRig 1, mongooseRig 4, noApush 2) | 27 / 0 / 6 (mongooseRig 4, noApush 2) | 31 / 0 / 2 (ejabberdRig 1, followRig 1) | 20 / 0 / 13 (ejabberdRig 1, kickRig 8, mongooseRig 4) |
| test_reactions.tcl | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 |
| test_receipts.tcl | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 |
| test_register.tcl | 3 / 0 / 3 (notProsody 3) | 6 / 0 / 0 | 0 / 0 / 6 (notMongoose 6) | 4 / 0 / 2 (notOpenfire 2) |
| test_register_invite.tcl | 2 / 0 / 1 (notProsody 1) | 2 / 0 / 1 (notEjabberd 1) | 1 / 0 / 2 (notMongoose 2) | 2 / 0 / 1 (notOurOpenfire 1) |
| test_replies.tcl | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 |
| test_retraction.tcl | 7 / 0 / 1 (notProsody 1) | 8 / 0 / 0 | 7 / 0 / 1 (notMongoose 1) | 8 / 0 / 0 |
| test_room_first_line.tcl | 8 / 0 / 0 | 8 / 0 / 0 | 8 / 0 / 0 | 8 / 0 / 0 |
| test_room_rate.tcl | 0 / 0 / 12 (roomRate 12) | 0 / 0 / 12 (roomRate 12) | 0 / 0 / 12 (roomRate 12) | 0 / 0 / 12 (roomRate 12) |
| test_room_resume.tcl | 0 / 0 / 4 (notProsody 4) | 4 / 0 / 0 | 0 / 0 / 4 (notMongoose 4) | 0 / 0 / 4 (notOpenfire 4) |
| test_roster.tcl | 2 / 0 / 0 | 2 / 0 / 0 | 1 / 0 / 1 (notMongoose 1) | 1 / 0 / 1 (notOpenfire 1) |
| test_sasl2_switch.tcl | 6 / 0 / 2 (noSasl2Rig 2) | 6 / 0 / 2 (noSasl2Rig 2) | 6 / 0 / 2 (noSasl2Rig 2) | 6 / 0 / 2 (noSasl2Rig 2) |
| test_sealed_only.tcl | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 |
| test_selfchat.tcl | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_shared_pins.tcl | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 |
| test_sm_window.tcl | 1 / 0 / 1 (smShaped 1) | 1 / 0 / 1 (smShaped 1) | 1 / 0 / 1 (smShaped 1) | 1 / 0 / 1 (smShaped 1) |
| test_spaces.tcl | 1 / 0 / 2 (notProsody 2) | 3 / 0 / 0 | 1 / 0 / 2 (notMongoose 2) | 3 / 0 / 0 |
| test_special_jids.tcl | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_stickers.tcl | 8 / 0 / 0 | 8 / 0 / 0 | 7 / 0 / 1 (notMongoose 1) | 7 / 0 / 1 (notOpenfire 1) |
| test_strangers.tcl | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 |
| test_stream_caps.tcl | 2 / 0 / 0 | 2 / 0 / 0 | 0 / 0 / 2 (rawStream 2) | 1 / 1 / 0 |
| test_subscription_one_action.tcl | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 |
| test_sync_store.tcl | 8 / 0 / 0 | 8 / 0 / 0 | 8 / 0 / 0 | 8 / 0 / 0 |
| test_ticks.tcl | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_tier_keep.tcl | 11 / 0 / 0 | 11 / 0 / 0 | 3 / 0 / 8 (notMongoose 8) | 11 / 0 / 0 |
| test_two_devices.tcl | 10 / 0 / 0 | 10 / 0 / 0 | 9 / 0 / 1 (notMongoose 1) | 9 / 0 / 1 (notOpenfire 1) |
| test_vcard4.tcl | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 |
| test_verify.tcl | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_wake_unread.tcl | 7 / 0 / 0 | 7 / 0 / 0 | 6 / 1 / 0 | 7 / 0 / 0 |
| test_webxdc.tcl | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 |

Skipped on every rig measured (92):

- `test_anonymous.tcl` anonymous-int-signs-in-over-sasl2-with-bind-2 (MongooseIM: anonymousSasl2Rig; Openfire: anonymousSasl2Rig; Prosody: anonymousSasl2Rig; ejabberd: anonymousSasl2Rig)
- `test_calls_crossversion.tcl` cx-int-camera-then-screen-on-one-video (MongooseIM: crossPeer; Openfire: crossPeer; Prosody: crossPeer; ejabberd: crossPeer)
- `test_calls_crossversion.tcl` cx-int-from-peer (MongooseIM: crossPeer; Openfire: crossPeer; Prosody: crossPeer; ejabberd: crossPeer)
- `test_calls_crossversion.tcl` cx-int-peer-is-callable (MongooseIM: crossPeer; Openfire: crossPeer; Prosody: crossPeer; ejabberd: crossPeer)
- `test_calls_crossversion.tcl` cx-int-quit (MongooseIM: crossPeer; Openfire: crossPeer; Prosody: crossPeer; ejabberd: crossPeer)
- `test_calls_crossversion.tcl` cx-int-relay-only (MongooseIM: crossPeer; Openfire: crossPeer; Prosody: crossPeer; ejabberd: crossPeer)
- `test_calls_crossversion.tcl` cx-int-video (MongooseIM: crossPeer; Openfire: crossPeer; Prosody: crossPeer; ejabberd: crossPeer)
- `test_calls_crossversion.tcl` cx-int-voice (MongooseIM: crossPeer; Openfire: crossPeer; Prosody: crossPeer; ejabberd: crossPeer)
- `test_calls_crossversion.tcl` cx-int-voice-comes-back-after-a-udp-outage (MongooseIM: crossPeer; Openfire: crossPeer; Prosody: crossPeer; ejabberd: crossPeer)
- `test_calls_crossversion.tcl` cx-int-voice-heard-both-ways-after-a-udp-outage (MongooseIM: crossPeer; Openfire: crossPeer; Prosody: crossPeer; ejabberd: crossPeer)
- `test_calls_crossversion.tcl` cx-int-voice-heard-both-ways-after-a-udp-outage-host-pairs (MongooseIM: crossPeer; Openfire: crossPeer; Prosody: crossPeer; ejabberd: crossPeer)
- `test_calls_crossversion.tcl` cx-int-voice-omemo (MongooseIM: crossPeer; Openfire: crossPeer; Prosody: crossPeer; ejabberd: crossPeer)
- `test_catchup_e2e.tcl` catchup-e2e-room-mucsub-omemo-while-away (MongooseIM: ejabberdOnly; Openfire: ejabberdOnly; Prosody: ejabberdOnly; ejabberd: mucOccupantId)
- `test_catchup_e2e.tcl` catchup-e2e-s2s-device-list-and-bundles (MongooseIM: s2sRig; Openfire: s2sRig; Prosody: s2sRig; ejabberd: s2sRig)
- `test_catchup_e2e.tcl` catchup-e2e-s2s-hibernated-then-app-restarted (MongooseIM: s2sRig; Openfire: s2sRig; Prosody: s2sRig; ejabberd: s2sRig)
- `test_catchup_e2e.tcl` catchup-e2e-s2s-omemo-legacy-local-to-remote-over-a-page (MongooseIM: s2sRig; Openfire: s2sRig; Prosody: s2sRig; ejabberd: s2sRig)
- `test_catchup_e2e.tcl` catchup-e2e-s2s-omemo-legacy-remote-to-local-over-a-page (MongooseIM: s2sRig; Openfire: s2sRig; Prosody: s2sRig; ejabberd: s2sRig)
- `test_catchup_e2e.tcl` catchup-e2e-s2s-omemo-v2-local-to-remote-over-a-page (MongooseIM: s2sRig; Openfire: s2sRig; Prosody: s2sRig; ejabberd: s2sRig)
- `test_catchup_e2e.tcl` catchup-e2e-s2s-omemo-v2-remote-to-local-over-a-page (MongooseIM: s2sRig; Openfire: s2sRig; Prosody: s2sRig; ejabberd: s2sRig)
- `test_catchup_e2e.tcl` catchup-e2e-s2s-omemo-v2-without-subscription (MongooseIM: s2sRig; Openfire: s2sRig; Prosody: s2sRig; ejabberd: s2sRig)
- `test_catchup_e2e.tcl` catchup-e2e-s2s-remote-hibernated-then-app-restarted (MongooseIM: s2sRig; Openfire: s2sRig; Prosody: s2sRig; ejabberd: s2sRig)
- `test_connection_interrupts.tcl` auth-int-interrupt-004 (MongooseIM: separateBind; Openfire: separateBind; Prosody: separateBind; ejabberd: separateBind)
- `test_interop_dino.tcl` dino-first-call-fails-closed-by-default (MongooseIM: withServer && dinoRig; Openfire: withServer && dinoRig; Prosody: withServer && dinoRig; ejabberd: withServer && dinoRig)
- `test_interop_dino.tcl` dino-first-call-with-allow-clear (MongooseIM: withServer && dinoRig; Openfire: withServer && dinoRig; Prosody: withServer && dinoRig; ejabberd: withServer && dinoRig)
- `test_interop_dino.tcl` dino-joins-our-call (MongooseIM: withServer && dinoRig; Openfire: withServer && dinoRig; Prosody: withServer && dinoRig; ejabberd: withServer && dinoRig)
- `test_interop_dino.tcl` dino-omemo-chat-refuses-the-invite (MongooseIM: withServer && dinoRig; Openfire: withServer && dinoRig; Prosody: withServer && dinoRig; ejabberd: withServer && dinoRig)
- `test_interop_dino.tcl` dino-room-call-first-time-sealed (MongooseIM: withServer && dinoRig; Openfire: withServer && dinoRig; Prosody: withServer && dinoRig; ejabberd: withServer && dinoRig)
- `test_interop_dino.tcl` dino-starts-in-a-room (MongooseIM: withServer && dinoRig; Openfire: withServer && dinoRig; Prosody: withServer && dinoRig; ejabberd: withServer && dinoRig)
- `test_interop_dino.tcl` dino-three-way (MongooseIM: withServer && dinoRig; Openfire: withServer && dinoRig; Prosody: withServer && dinoRig; ejabberd: withServer && dinoRig)
- `test_interop_dino.tcl` dino-unsealed-asks-and-dino-leaves (MongooseIM: withServer && dinoRig; Openfire: withServer && dinoRig; Prosody: withServer && dinoRig; ejabberd: withServer && dinoRig)
- `test_interop_movim.tcl` movim-leg-refused-without-allow-clear (MongooseIM: withServer && movimRig; Openfire: withServer && movimRig; Prosody: withServer && movimRig; ejabberd: withServer && movimRig)
- `test_interop_movim.tcl` movim-starts-we-join (MongooseIM: withServer && movimRig; Openfire: withServer && movimRig; Prosody: withServer && movimRig; ejabberd: withServer && movimRig)
- `test_interop_movim.tcl` movim-three-way (MongooseIM: withServer && movimRig; Openfire: withServer && movimRig; Prosody: withServer && movimRig; ejabberd: withServer && movimRig)
- `test_interop_qxmpp.tcl` qxmpp-a-refusal-of-ours-reaches-theirs (MongooseIM: qxmppRig; Openfire: qxmppRig; Prosody: qxmppRig; ejabberd: qxmppRig)
- `test_interop_qxmpp.tcl` qxmpp-a-refusal-of-theirs-reaches-ours (MongooseIM: qxmppRig; Openfire: qxmppRig; Prosody: qxmppRig; ejabberd: qxmppRig)
- `test_interop_qxmpp.tcl` qxmpp-held-until-the-sender-is-verified (MongooseIM: qxmppRig; Openfire: qxmppRig; Prosody: qxmppRig; ejabberd: qxmppRig)
- `test_interop_qxmpp.tcl` qxmpp-one-account-on-both (MongooseIM: qxmppRig; Openfire: qxmppRig; Prosody: qxmppRig; ejabberd: qxmppRig)
- `test_interop_qxmpp.tcl` qxmpp-ours-verified-theirs-learns-it (MongooseIM: qxmppRig; Openfire: qxmppRig; Prosody: qxmppRig; ejabberd: qxmppRig)
- `test_interop_qxmpp.tcl` qxmpp-theirs-verified-ours-learns-it (MongooseIM: qxmppRig; Openfire: qxmppRig; Prosody: qxmppRig; ejabberd: qxmppRig)
- `test_megolm_dm.tcl` megolm-dm-image-preview (MongooseIM: uploadOnDomain; Openfire: uploadOnDomain; Prosody: uploadOnDomain; ejabberd: uploadOnDomain)
- `test_megolm_keys.tcl` megolm-keys-server-claim (MongooseIM: claimRig; Openfire: claimRig; Prosody: claimRig; ejabberd: claimRig)
- `test_megolm_mux.tcl` megolm-mux-channel (MongooseIM: muxMegolm; Openfire: muxMegolm; Prosody: muxMegolm; ejabberd: muxMegolm)
- `test_megolm_mux.tcl` megolm-mux-channel-item (MongooseIM: muxMegolm; Openfire: muxMegolm; Prosody: muxMegolm; ejabberd: muxMegolm)
- `test_megolm_mux.tcl` megolm-mux-channel-rotation-periods (MongooseIM: muxMegolm; Openfire: muxMegolm; Prosody: muxMegolm; ejabberd: muxMegolm)
- `test_megolm_mux.tcl` megolm-mux-legacy-fallback (MongooseIM: muxMegolm; Openfire: muxMegolm; Prosody: muxMegolm; ejabberd: muxMegolm)
- `test_megolm_mux.tcl` megolm-mux-legacy-lobby (MongooseIM: muxMegolm; Openfire: muxMegolm; Prosody: muxMegolm; ejabberd: muxMegolm)
- `test_megolm_mux.tcl` megolm-mux-legacy-omemo (MongooseIM: muxMegolm; Openfire: muxMegolm; Prosody: muxMegolm; ejabberd: muxMegolm)
- `test_megolm_mux.tcl` megolm-mux-no-to-device (MongooseIM: muxMegolm; Openfire: muxMegolm; Prosody: muxMegolm; ejabberd: muxMegolm)
- `test_megolm_mux.tcl` megolm-mux-omemo-refuses-megolm (MongooseIM: muxMegolm; Openfire: muxMegolm; Prosody: muxMegolm; ejabberd: muxMegolm)
- `test_megolm_mux.tcl` megolm-mux-refuses-omemo (MongooseIM: muxMegolm; Openfire: muxMegolm; Prosody: muxMegolm; ejabberd: muxMegolm)
- `test_megolm_mux.tcl` megolm-mux-refuses-plain (MongooseIM: muxMegolm; Openfire: muxMegolm; Prosody: muxMegolm; ejabberd: muxMegolm)
- `test_megolm_mux.tcl` megolm-mux-sas-declined (MongooseIM: muxMegolm; Openfire: muxMegolm; Prosody: muxMegolm; ejabberd: muxMegolm)
- `test_megolm_voice.tcl` megolm-voice-authenticated (MongooseIM: megolmVoiceRig; Openfire: megolmVoiceRig; Prosody: megolmVoiceRig; ejabberd: megolmVoiceRig)
- `test_megolm_voice.tcl` megolm-voice-blocked (MongooseIM: megolmVoiceRig; Openfire: megolmVoiceRig; Prosody: megolmVoiceRig; ejabberd: megolmVoiceRig)
- `test_megolm_voice.tcl` megolm-voice-build (MongooseIM: megolmVoiceRig; Openfire: megolmVoiceRig; Prosody: megolmVoiceRig; ejabberd: megolmVoiceRig)
- `test_megolm_voice.tcl` megolm-voice-chat (MongooseIM: megolmVoiceRig; Openfire: megolmVoiceRig; Prosody: megolmVoiceRig; ejabberd: megolmVoiceRig)
- `test_megolm_voice.tcl` megolm-voice-held (MongooseIM: megolmVoiceRig; Openfire: megolmVoiceRig; Prosody: megolmVoiceRig; ejabberd: megolmVoiceRig)
- `test_megolm_voice.tcl` megolm-voice-inactive (MongooseIM: megolmVoiceRig; Openfire: megolmVoiceRig; Prosody: megolmVoiceRig; ejabberd: megolmVoiceRig)
- `test_megolm_voice.tcl` megolm-voice-leave (MongooseIM: megolmVoiceRig; Openfire: megolmVoiceRig; Prosody: megolmVoiceRig; ejabberd: megolmVoiceRig)
- `test_megolm_voice.tcl` megolm-voice-newcomer (MongooseIM: megolmVoiceRig; Openfire: megolmVoiceRig; Prosody: megolmVoiceRig; ejabberd: megolmVoiceRig)
- `test_megolm_voice.tcl` megolm-voice-rejoin (MongooseIM: megolmVoiceRig; Openfire: megolmVoiceRig; Prosody: megolmVoiceRig; ejabberd: megolmVoiceRig)
- `test_megolm_voice.tcl` megolm-voice-resume (MongooseIM: megolmVoiceRig; Openfire: megolmVoiceRig; Prosody: megolmVoiceRig; ejabberd: megolmVoiceRig)
- `test_megolm_voice.tcl` megolm-voice-room (MongooseIM: megolmVoiceRig; Openfire: megolmVoiceRig; Prosody: megolmVoiceRig; ejabberd: megolmVoiceRig)
- `test_megolm_voice.tcl` megolm-voice-two (MongooseIM: megolmVoiceRig; Openfire: megolmVoiceRig; Prosody: megolmVoiceRig; ejabberd: megolmVoiceRig)
- `test_megolm_voice.tcl` megolm-voice-unpublished (MongooseIM: megolmVoiceRig; Openfire: megolmVoiceRig; Prosody: megolmVoiceRig; ejabberd: megolmVoiceRig)
- `test_muc_captcha.tcl` muc-captcha-int-ejabberd-autojoin-not-asked-again-after-a-restart (MongooseIM: notMongoose; Openfire: notOpenfire; Prosody: notProsody; ejabberd: noRoomPow)
- `test_muc_captcha.tcl` muc-captcha-int-ejabberd-image-captcha-is-the-hosts (MongooseIM: notMongoose; Openfire: notOpenfire; Prosody: notProsody; ejabberd: noRoomPow)
- `test_muc_ghost.tcl` muc-ghost-int-captcha-limiter-join-is-retried (MongooseIM: notMongoose; Openfire: notOpenfire; Prosody: notProsody; ejabberd: captchaLimit)
- `test_mux_mention.tcl` mux-mention-1 (MongooseIM: muxRig; Openfire: muxRig; Prosody: muxClear; ejabberd: muxClear)
- `test_mux_omemo.tcl` mux-omemo-7 (MongooseIM: muxRig; Openfire: muxRig; Prosody: s2sRig; ejabberd: s2sRig)
- `test_mux_voice_blocked.tcl` mux-voice-blocked-for-good (MongooseIM: muxVoiceRig; Openfire: muxVoiceRig; Prosody: rigPod; ejabberd: rigPod)
- `test_mux_voice_blocked.tcl` mux-voice-blocked-let-in (MongooseIM: muxVoiceRig; Openfire: muxVoiceRig; Prosody: rigPod; ejabberd: rigPod)
- `test_mux_voice_blocked.tcl` mux-voice-blocked-listener (MongooseIM: muxVoiceRig; Openfire: muxVoiceRig; Prosody: rigPod; ejabberd: rigPod)
- `test_mux_voice_blocked.tcl` mux-voice-blocked-ordinary (MongooseIM: muxVoiceRig; Openfire: muxVoiceRig; Prosody: rigPod; ejabberd: rigPod)
- `test_mux_voice_blocked.tcl` mux-voice-blocked-slow (MongooseIM: muxVoiceRig; Openfire: muxVoiceRig; Prosody: rigPod; ejabberd: rigPod)
- `test_mux_voice_peer.tcl` mux-voice-peer (MongooseIM: muxVoicePeer; Openfire: muxVoicePeer; Prosody: muxVoicePeer; ejabberd: muxVoicePeer)
- `test_omemo_flood.tcl` omemo-flood-int-our-sends-not-held-up (MongooseIM: c2sShaped; Openfire: c2sShaped; Prosody: c2sShaped; ejabberd: c2sShaped)
- `test_room_rate.tcl` room-rate-here-file (MongooseIM: roomRate; Openfire: roomRate; Prosody: roomRate; ejabberd: roomRate)
- `test_room_rate.tcl` room-rate-here-forward (MongooseIM: roomRate; Openfire: roomRate; Prosody: roomRate; ejabberd: roomRate)
- `test_room_rate.tcl` room-rate-here-forwardfile (MongooseIM: roomRate; Openfire: roomRate; Prosody: roomRate; ejabberd: roomRate)
- `test_room_rate.tcl` room-rate-here-omemo-forward (MongooseIM: roomRate; Openfire: roomRate; Prosody: roomRate; ejabberd: roomRate)
- `test_room_rate.tcl` room-rate-here-omemo-text (MongooseIM: roomRate; Openfire: roomRate; Prosody: roomRate; ejabberd: roomRate)
- `test_room_rate.tcl` room-rate-here-text (MongooseIM: roomRate; Openfire: roomRate; Prosody: roomRate; ejabberd: roomRate)
- `test_room_rate.tcl` room-rate-s2s-file (MongooseIM: roomRate; Openfire: roomRate; Prosody: roomRate; ejabberd: roomRate)
- `test_room_rate.tcl` room-rate-s2s-forward (MongooseIM: roomRate; Openfire: roomRate; Prosody: roomRate; ejabberd: roomRate)
- `test_room_rate.tcl` room-rate-s2s-forwardfile (MongooseIM: roomRate; Openfire: roomRate; Prosody: roomRate; ejabberd: roomRate)
- `test_room_rate.tcl` room-rate-s2s-omemo-forward (MongooseIM: roomRate; Openfire: roomRate; Prosody: roomRate; ejabberd: roomRate)
- `test_room_rate.tcl` room-rate-s2s-omemo-text (MongooseIM: roomRate; Openfire: roomRate; Prosody: roomRate; ejabberd: roomRate)
- `test_room_rate.tcl` room-rate-s2s-text (MongooseIM: roomRate; Openfire: roomRate; Prosody: roomRate; ejabberd: roomRate)
- `test_sasl2_switch.tcl` sasl2-int-default-signs-in-without-sasl2 (MongooseIM: noSasl2Rig; Openfire: noSasl2Rig; Prosody: noSasl2Rig; ejabberd: noSasl2Rig)
- `test_sasl2_switch.tcl` sasl2-int-required-is-refused-without-sasl2-then-signs-in-turned-off (MongooseIM: noSasl2Rig; Openfire: noSasl2Rig; Prosody: noSasl2Rig; ejabberd: noSasl2Rig)
- `test_sm_window.tcl` sm-window-shaped-server (MongooseIM: smShaped; Openfire: smShaped; Prosody: smShaped; ejabberd: smShaped)

Failed in this run:

- MongooseIM `test_wake_unread.tcl` wake-unread-offline-displayed-omemo
- Openfire `test_stream_caps.tcl` streamcaps-archive-walk-goes-past
<!-- /stats:rigs-measured -->
