# Integration rigs

The integration suites (`tests/integration`) run against real servers, one
rig per server: the server in a container, the OMEMO echo bots beside it
(`tests/servers/with_<server>.sh`). A case a server cannot pass is marked
off it (`notProsody`, `notEjabberd`, ...) and skipped there; each
launcher's header says what its server lacks.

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

| suite | cases | Prosody | ejabberd | MongooseIM |
|---|---:|---:|---:|---:|
| test_album.tcl | 6 | 0 / 0 / 6 | 0 / 0 / 6 | 0 / 0 / 6 |
| test_apps.tcl | 3 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_avatar.tcl | 11 | 11 / 0 / 0 | 11 / 0 / 0 | 11 / 0 / 0 |
| test_blocking.tcl | 4 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 |
| test_bookmarks.tcl | 2 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_calls.tcl | 4 | 0 / 0 / 4 | 0 / 0 / 4 | 0 / 0 / 4 |
| test_caps2.tcl | 2 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_catchup.tcl | 5 | 4 / 1 / 0 | 5 / 0 / 0 | 5 / 0 / 0 |
| test_catchup_history.tcl | 19 | 12 / 0 / 7 | 12 / 0 / 7 | 12 / 0 / 7 |
| test_catchup_rooms.tcl | 6 | 0 / 6 / 0 | 4 / 0 / 2 | 4 / 0 / 2 |
| test_clients.tcl | 4 | 4 / 0 / 0 | 0 / 4 / 0 | 0 / 4 / 0 |
| test_component.tcl | 6 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 |
| test_connection.tcl | 11 | 11 / 0 / 0 | 11 / 0 / 0 | 11 / 0 / 0 |
| test_connection_interrupts.tcl | 17 | 14 / 0 / 3 | 14 / 0 / 3 | 14 / 0 / 3 |
| test_ephemeral.tcl | 6 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 |
| test_fast.tcl | 6 | 6 / 0 / 0 | 6 / 0 / 0 | 0 / 6 / 0 |
| test_flaky_send.tcl | 9 | 9 / 0 / 0 | 9 / 0 / 0 | 9 / 0 / 0 |
| test_gateway_register.tcl | 1 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 |
| test_groupcall.tcl | 29 | 0 / 0 / 29 | 0 / 1 / 28 | 0 / 2 / 27 |
| test_groupcall_video.tcl | 8 | 0 / 0 / 8 | 0 / 0 / 8 | 0 / 0 / 8 |
| test_jinglefile_jet2.tcl | 2 | 0 / 0 / 2 | 0 / 0 / 2 | 0 / 0 / 2 |
| test_jinglefile_p2p.tcl | 2 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_jinglefile_s5b.tcl | 3 | 0 / 0 / 3 | 0 / 0 / 3 | 0 / 0 / 3 |
| test_matrix_gateway.tcl | 8 | 8 / 0 / 0 | 8 / 0 / 0 | 8 / 0 / 0 |
| test_mds.tcl | 5 | 3 / 2 / 0 | 5 / 0 / 0 | 2 / 3 / 0 |
| test_message.tcl | 14 | 14 / 0 / 0 | 13 / 1 / 0 | 14 / 0 / 0 |
| test_microblog.tcl | 2 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_mood_geoloc.tcl | 5 | 5 / 0 / 0 | 5 / 0 / 0 | 3 / 2 / 0 |
| test_mtproto_direct.tcl | 5 | 4 / 0 / 1 | 4 / 0 / 1 | 4 / 0 / 1 |
| test_mtproto_gateway.tcl | 3 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_muc_captcha.tcl | 4 | 2 / 2 / 0 | 2 / 0 / 2 | 2 / 2 / 0 |
| test_muc_edit.tcl | 4 | 4 / 0 / 0 | 4 / 0 / 0 | 2 / 2 / 0 |
| test_muc_hats.tcl | 2 | 0 / 2 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_muc_invite.tcl | 5 | 4 / 1 / 0 | 5 / 0 / 0 | 5 / 0 / 0 |
| test_muc_mention.tcl | 1 | 1 / 0 / 0 | 0 / 1 / 0 | 1 / 0 / 0 |
| test_muc_own_nick.tcl | 3 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_muc_removal.tcl | 3 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_mucsub.tcl | 9 | 0 / 9 / 0 | 9 / 0 / 0 | 0 / 9 / 0 |
| test_oauth.tcl | 11 | 7 / 4 / 0 | 4 / 7 / 0 | 0 / 11 / 0 |
| test_omemo.tcl | 11 | 11 / 0 / 0 | 11 / 0 / 0 | 11 / 0 / 0 |
| test_omemo2_interop.tcl | 16 | 0 / 0 / 16 | 0 / 0 / 16 | 0 / 0 / 16 |
| test_omemo_link.tcl | 1 | 1 / 0 / 0 | 1 / 0 / 0 | 0 / 1 / 0 |
| test_omemo_peers.tcl | 2 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_otr.tcl | 5 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 |
| test_people_directory.tcl | 3 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_pep_statuses.tcl | 8 | 8 / 0 / 0 | 8 / 0 / 0 | 8 / 0 / 0 |
| test_polls.tcl | 3 | 3 / 0 / 0 | 3 / 0 / 0 | 0 / 3 / 0 |
| test_pte_reseal.tcl | 2 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_pubsub_generic.tcl | 2 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_push.tcl | 4 | 4 / 0 / 0 | 4 / 0 / 0 | 0 / 4 / 0 |
| test_register.tcl | 5 | 0 / 5 / 0 | 5 / 0 / 0 | 0 / 5 / 0 |
| test_register_invite.tcl | 3 | 2 / 1 / 0 | 2 / 1 / 0 | 3 / 0 / 0 |
| test_roster.tcl | 2 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_schedule.tcl | 6 | 1 / 0 / 5 | 1 / 0 / 5 | 1 / 0 / 5 |
| test_selfchat.tcl | 1 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 |
| test_sm_window.tcl | 2 | 1 / 0 / 1 | 1 / 0 / 1 | 1 / 0 / 1 |
| test_spaces.tcl | 2 | 0 / 2 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_stickers.tcl | 3 | 0 / 0 / 3 | 0 / 0 / 3 | 0 / 0 / 3 |
| test_stories.tcl | 1 | 0 / 0 / 1 | 0 / 0 / 1 | 0 / 0 / 1 |
| test_strangers.tcl | 2 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_tacky_avatar.tcl | 5 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 |
| test_tier_keep.tcl | 7 | 2 / 5 / 0 | 7 / 0 / 0 | 2 / 5 / 0 |
| test_vcard4.tcl | 5 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 |
| **total** | **351** | **222 / 40 / 89** | **244 / 15 / 92** | **203 / 59 / 89** |

Dead cases, marked off every server: none.
<!-- /stats:rigs -->

## Measured

The last recorded run of every rig (`tests/servers/sharded.sh`, then
`make stats RIG_LOGS=_build/shards`). Its first table is the README's rig
table.

<!-- stats:rigs-measured -->
Measured on 2026-11-07 at commit `95daaab5` by tests/servers/sharded.sh: Prosody 3 rigs, ejabberd 3 rigs.

| server | passed | failed | skipped |
|---|---:|---:|---:|
| Prosody | 300 | 0 | 62 |
| ejabberd | 338 | 0 | 24 |

Per suite (passed / failed / skipped), with what the skips named:

| suite | Prosody | ejabberd |
|---|---|---|
| test_album.tcl | 0 / 0 / 6 (httpsUpload 6) | 6 / 0 / 0 |
| test_apps.tcl | 3 / 0 / 0 | 3 / 0 / 0 |
| test_avatar.tcl | 11 / 0 / 0 | 11 / 0 / 0 |
| test_blocking.tcl | 4 / 0 / 0 | 4 / 0 / 0 |
| test_bookmarks.tcl | 2 / 0 / 0 | 2 / 0 / 0 |
| test_calls.tcl | 4 / 0 / 0 | 4 / 0 / 0 |
| test_caps2.tcl | 2 / 0 / 0 | 2 / 0 / 0 |
| test_catchup.tcl | 4 / 0 / 1 (notProsody 1) | 5 / 0 / 0 |
| test_catchup_history.tcl | 19 / 0 / 0 | 19 / 0 / 0 |
| test_catchup_rooms.tcl | 0 / 0 / 6 (notProsody 6) | 6 / 0 / 0 |
| test_clients.tcl | 4 / 0 / 0 | 0 / 0 / 4 (notEjabberd 4) |
| test_component.tcl | 6 / 0 / 0 | 6 / 0 / 0 |
| test_connection.tcl | 11 / 0 / 0 | 11 / 0 / 0 |
| test_connection_interrupts.tcl | 15 / 0 / 2 (separateBind 1, serverCsi 1) | 15 / 0 / 2 (noServerCsi 1, separateBind 1) |
| test_ephemeral.tcl | 6 / 0 / 0 | 6 / 0 / 0 |
| test_fast.tcl | 6 / 0 / 0 | 6 / 0 / 0 |
| test_flaky_send.tcl | 18 / 0 / 0 | 18 / 0 / 0 |
| test_gateway_register.tcl | 1 / 0 / 0 | 1 / 0 / 0 |
| test_groupcall.tcl | 31 / 0 / 0 | 30 / 0 / 1 (withServer 1) |
| test_groupcall_video.tcl | 8 / 0 / 0 | 8 / 0 / 0 |
| test_jinglefile_jet2.tcl | 2 / 0 / 0 | 2 / 0 / 0 |
| test_jinglefile_p2p.tcl | 2 / 0 / 0 | 2 / 0 / 0 |
| test_jinglefile_s5b.tcl | 0 / 0 / 3 (proxy65 3) | 3 / 0 / 0 |
| test_matrix_gateway.tcl | 8 / 0 / 0 | 8 / 0 / 0 |
| test_mds.tcl | 3 / 0 / 2 (notProsody 2) | 5 / 0 / 0 |
| test_message.tcl | 14 / 0 / 0 | 13 / 0 / 1 (notEjabberd 1) |
| test_microblog.tcl | 2 / 0 / 0 | 2 / 0 / 0 |
| test_mood_geoloc.tcl | 5 / 0 / 0 | 5 / 0 / 0 |
| test_mtproto_direct.tcl | 4 / 0 / 1 (httpsUpload 1) | 5 / 0 / 0 |
| test_mtproto_gateway.tcl | 3 / 0 / 0 | 3 / 0 / 0 |
| test_muc_captcha.tcl | 2 / 0 / 2 (notProsody 2) | 3 / 0 / 1 (roomPow 1) |
| test_muc_edit.tcl | 4 / 0 / 0 | 4 / 0 / 0 |
| test_muc_hats.tcl | 0 / 0 / 2 (notProsody 2) | 2 / 0 / 0 |
| test_muc_invite.tcl | 4 / 0 / 1 (notProsody 1) | 5 / 0 / 0 |
| test_muc_mention.tcl | 1 / 0 / 0 | 0 / 0 / 1 (notEjabberd 1) |
| test_muc_own_nick.tcl | 3 / 0 / 0 | 3 / 0 / 0 |
| test_muc_removal.tcl | 3 / 0 / 0 | 3 / 0 / 0 |
| test_mucsub.tcl | 0 / 0 / 9 (notProsody 9) | 9 / 0 / 0 |
| test_oauth.tcl | 7 / 0 / 4 (notProsody 4) | 4 / 0 / 7 (notEjabberd 7) |
| test_omemo.tcl | 11 / 0 / 0 | 11 / 0 / 0 |
| test_omemo2_interop.tcl | 16 / 0 / 0 | 16 / 0 / 0 |
| test_omemo_link.tcl | 1 / 0 / 0 | 1 / 0 / 0 |
| test_omemo_peers.tcl | 2 / 0 / 0 | 2 / 0 / 0 |
| test_otr.tcl | 5 / 0 / 0 | 5 / 0 / 0 |
| test_people_directory.tcl | 3 / 0 / 0 | 3 / 0 / 0 |
| test_pep_statuses.tcl | 8 / 0 / 0 | 8 / 0 / 0 |
| test_polls.tcl | 3 / 0 / 0 | 3 / 0 / 0 |
| test_pte_reseal.tcl | 2 / 0 / 0 | 2 / 0 / 0 |
| test_pubsub_generic.tcl | 2 / 0 / 0 | 2 / 0 / 0 |
| test_push.tcl | 4 / 0 / 0 | 4 / 0 / 0 |
| test_register.tcl | 0 / 0 / 5 (notProsody 5) | 5 / 0 / 0 |
| test_register_invite.tcl | 2 / 0 / 1 (notProsody 1) | 2 / 0 / 1 (notEjabberd 1) |
| test_roster.tcl | 2 / 0 / 0 | 2 / 0 / 0 |
| test_schedule.tcl | 1 / 0 / 5 (scheduleServer 5) | 1 / 0 / 5 (scheduleServer 5) |
| test_selfchat.tcl | 1 / 0 / 0 | 1 / 0 / 0 |
| test_sm_window.tcl | 1 / 0 / 1 (smShaped 1) | 1 / 0 / 1 (smShaped 1) |
| test_spaces.tcl | 0 / 0 / 2 (notProsody 2) | 2 / 0 / 0 |
| test_stickers.tcl | 0 / 0 / 3 (httpsUpload 3) | 3 / 0 / 0 |
| test_stories.tcl | 0 / 0 / 1 (httpsUpload 1) | 1 / 0 / 0 |
| test_strangers.tcl | 2 / 0 / 0 | 2 / 0 / 0 |
| test_tacky_avatar.tcl | 5 / 0 / 0 | 5 / 0 / 0 |
| test_tier_keep.tcl | 2 / 0 / 5 (notProsody 5) | 7 / 0 / 0 |
| test_vcard4.tcl | 5 / 0 / 0 | 5 / 0 / 0 |

Skipped on every rig measured (8):

- `test_connection_interrupts.tcl` auth-int-interrupt-004 (Prosody: separateBind; ejabberd: separateBind)
- `test_muc_captcha.tcl` muc-captcha-int-ejabberd-room-proof-of-work-is-solved (Prosody: notProsody; ejabberd: roomPow)
- `test_schedule.tcl` schedule-int-a-message-goes-at-its-time (Prosody: scheduleServer; ejabberd: scheduleServer)
- `test_schedule.tcl` schedule-int-a-silent-message-arrives-silent (Prosody: scheduleServer; ejabberd: scheduleServer)
- `test_schedule.tcl` schedule-int-edit-and-cancel (Prosody: scheduleServer; ejabberd: scheduleServer)
- `test_schedule.tcl` schedule-int-send-now (Prosody: scheduleServer; ejabberd: scheduleServer)
- `test_schedule.tcl` schedule-int-the-server-schedules (Prosody: scheduleServer; ejabberd: scheduleServer)
- `test_sm_window.tcl` sm-window-shaped-server (Prosody: smShaped; ejabberd: smShaped)

Failed in this run: none.
<!-- /stats:rigs-measured -->
