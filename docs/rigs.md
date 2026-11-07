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
No run recorded yet.
<!-- /stats:rigs-measured -->
