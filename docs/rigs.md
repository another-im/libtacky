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

| suite | cases | Prosody | ejabberd | MongooseIM | Openfire |
|---|---:|---:|---:|---:|---:|
| test_account_password.tcl | 2 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_album.tcl | 6 | 0 / 0 / 6 | 0 / 0 / 6 | 0 / 1 / 5 | 0 / 1 / 5 |
| test_apps.tcl | 3 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_avatar.tcl | 11 | 11 / 0 / 0 | 11 / 0 / 0 | 11 / 0 / 0 | 10 / 1 / 0 |
| test_blocking.tcl | 4 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 3 / 1 / 0 |
| test_bookmarks.tcl | 2 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_bookmarks_autojoin.tcl | 6 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 |
| test_calls.tcl | 4 | 0 / 0 / 4 | 0 / 0 / 4 | 0 / 0 / 4 | 0 / 0 / 4 |
| test_caps2.tcl | 2 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_carbons.tcl | 5 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 |
| test_catchup.tcl | 5 | 4 / 1 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 |
| test_catchup_history.tcl | 19 | 12 / 0 / 7 | 12 / 0 / 7 | 12 / 0 / 7 | 12 / 1 / 6 |
| test_catchup_rooms.tcl | 6 | 3 / 1 / 2 | 4 / 0 / 2 | 3 / 1 / 2 | 1 / 5 / 0 |
| test_chatstates.tcl | 5 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 |
| test_clients.tcl | 4 | 0 / 0 / 4 | 0 / 0 / 4 | 0 / 4 / 0 | 0 / 4 / 0 |
| test_component.tcl | 6 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 5 / 1 / 0 |
| test_connection.tcl | 11 | 11 / 0 / 0 | 11 / 0 / 0 | 11 / 0 / 0 | 11 / 0 / 0 |
| test_connection_interrupts.tcl | 17 | 14 / 0 / 3 | 14 / 0 / 3 | 14 / 0 / 3 | 14 / 0 / 3 |
| test_corrections.tcl | 6 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 |
| test_delay.tcl | 3 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_entity_answers.tcl | 7 | 7 / 0 / 0 | 7 / 0 / 0 | 7 / 0 / 0 | 7 / 0 / 0 |
| test_ephemeral.tcl | 6 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 5 / 1 / 0 |
| test_fast.tcl | 6 | 6 / 0 / 0 | 6 / 0 / 0 | 0 / 6 / 0 | 0 / 6 / 0 |
| test_flaky_send.tcl | 9 | 9 / 0 / 0 | 9 / 0 / 0 | 9 / 0 / 0 | 9 / 0 / 0 |
| test_gateway_register.tcl | 1 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 |
| test_groupcall.tcl | 29 | 0 / 0 / 29 | 0 / 1 / 28 | 0 / 2 / 27 | 0 / 1 / 28 |
| test_groupcall_video.tcl | 8 | 0 / 0 / 8 | 0 / 0 / 8 | 0 / 0 / 8 | 0 / 0 / 8 |
| test_jinglefile_jet2.tcl | 2 | 0 / 0 / 2 | 0 / 0 / 2 | 0 / 0 / 2 | 0 / 0 / 2 |
| test_jinglefile_p2p.tcl | 2 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_jinglefile_s5b.tcl | 3 | 0 / 1 / 2 | 0 / 0 / 3 | 0 / 0 / 3 | 0 / 0 / 3 |
| test_matrix_gateway.tcl | 8 | 8 / 0 / 0 | 8 / 0 / 0 | 8 / 0 / 0 | 8 / 0 / 0 |
| test_mds.tcl | 5 | 5 / 0 / 0 | 5 / 0 / 0 | 1 / 4 / 0 | 1 / 4 / 0 |
| test_message.tcl | 14 | 14 / 0 / 0 | 13 / 1 / 0 | 14 / 0 / 0 | 11 / 3 / 0 |
| test_message_delete.tcl | 1 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 |
| test_microblog.tcl | 2 | 2 / 0 / 0 | 2 / 0 / 0 | 1 / 1 / 0 | 1 / 1 / 0 |
| test_mood_geoloc.tcl | 5 | 5 / 0 / 0 | 5 / 0 / 0 | 3 / 2 / 0 | 2 / 3 / 0 |
| test_mtproto_direct.tcl | 5 | 4 / 0 / 1 | 4 / 0 / 1 | 3 / 1 / 1 | 4 / 0 / 1 |
| test_mtproto_gateway.tcl | 3 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_muc_captcha.tcl | 4 | 2 / 2 / 0 | 2 / 0 / 2 | 2 / 2 / 0 | 2 / 2 / 0 |
| test_muc_config.tcl | 5 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 |
| test_muc_edit.tcl | 4 | 4 / 0 / 0 | 4 / 0 / 0 | 2 / 2 / 0 | 4 / 0 / 0 |
| test_muc_hats.tcl | 2 | 0 / 2 / 0 | 2 / 0 / 0 | 1 / 1 / 0 | 0 / 2 / 0 |
| test_muc_invite.tcl | 5 | 4 / 1 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 4 / 1 / 0 |
| test_muc_mention.tcl | 1 | 1 / 0 / 0 | 0 / 1 / 0 | 0 / 1 / 0 | 0 / 1 / 0 |
| test_muc_moderation.tcl | 9 | 9 / 0 / 0 | 9 / 0 / 0 | 9 / 0 / 0 | 9 / 0 / 0 |
| test_muc_own_nick.tcl | 3 | 3 / 0 / 0 | 3 / 0 / 0 | 1 / 2 / 0 | 2 / 1 / 0 |
| test_muc_removal.tcl | 3 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_mucsub.tcl | 9 | 0 / 9 / 0 | 9 / 0 / 0 | 0 / 9 / 0 | 0 / 9 / 0 |
| test_oauth.tcl | 11 | 7 / 4 / 0 | 4 / 7 / 0 | 0 / 11 / 0 | 0 / 11 / 0 |
| test_omemo.tcl | 11 | 11 / 0 / 0 | 11 / 0 / 0 | 11 / 0 / 0 | 11 / 0 / 0 |
| test_omemo2_interop.tcl | 16 | 0 / 0 / 16 | 0 / 0 / 16 | 0 / 0 / 16 | 0 / 0 / 16 |
| test_omemo_link.tcl | 1 | 1 / 0 / 0 | 1 / 0 / 0 | 0 / 1 / 0 | 0 / 1 / 0 |
| test_omemo_peers.tcl | 2 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_omemo_trust_start.tcl | 1 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 |
| test_otr.tcl | 5 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 3 / 2 / 0 |
| test_people_directory.tcl | 3 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_pep_access.tcl | 4 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 |
| test_pep_statuses.tcl | 8 | 8 / 0 / 0 | 8 / 0 / 0 | 8 / 0 / 0 | 8 / 0 / 0 |
| test_polls.tcl | 3 | 3 / 0 / 0 | 3 / 0 / 0 | 0 / 3 / 0 | 3 / 0 / 0 |
| test_pte_reseal.tcl | 2 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_pubsub_generic.tcl | 2 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_push.tcl | 4 | 4 / 0 / 0 | 4 / 0 / 0 | 0 / 4 / 0 | 4 / 0 / 0 |
| test_reactions.tcl | 5 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 |
| test_receipts.tcl | 4 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 |
| test_register.tcl | 5 | 2 / 3 / 0 | 5 / 0 / 0 | 0 / 5 / 0 | 0 / 5 / 0 |
| test_register_invite.tcl | 3 | 2 / 1 / 0 | 2 / 1 / 0 | 1 / 2 / 0 | 1 / 2 / 0 |
| test_replies.tcl | 6 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 |
| test_retraction.tcl | 6 | 5 / 1 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 |
| test_roster.tcl | 2 | 2 / 0 / 0 | 2 / 0 / 0 | 1 / 1 / 0 | 0 / 2 / 0 |
| test_schedule.tcl | 6 | 1 / 0 / 5 | 1 / 0 / 5 | 1 / 0 / 5 | 1 / 0 / 5 |
| test_selfchat.tcl | 1 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 |
| test_sm_window.tcl | 2 | 1 / 0 / 1 | 1 / 0 / 1 | 1 / 0 / 1 | 1 / 0 / 1 |
| test_spaces.tcl | 2 | 1 / 1 / 0 | 2 / 0 / 0 | 1 / 1 / 0 | 2 / 0 / 0 |
| test_stickers.tcl | 3 | 0 / 0 / 3 | 0 / 0 / 3 | 0 / 0 / 3 | 0 / 0 / 3 |
| test_stories.tcl | 1 | 0 / 0 / 1 | 0 / 0 / 1 | 0 / 0 / 1 | 0 / 0 / 1 |
| test_strangers.tcl | 2 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_stream_caps.tcl | 2 | 0 / 0 / 2 | 0 / 0 / 2 | 0 / 0 / 2 | 0 / 0 / 2 |
| test_tacky_avatar.tcl | 5 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 |
| test_tier_keep.tcl | 7 | 7 / 0 / 0 | 7 / 0 / 0 | 2 / 5 / 0 | 5 / 2 / 0 |
| test_two_devices.tcl | 4 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 |
| test_vcard4.tcl | 5 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 |
| **total** | **432** | **309 / 27 / 96** | **323 / 11 / 98** | **270 / 72 / 90** | **270 / 74 / 88** |

Dead cases, marked off every server: none.
<!-- /stats:rigs -->

## Measured

The last recorded run of every rig (`tests/servers/sharded.sh`, then
`make stats RIG_LOGS=_build/shards`). Its first table is the README's rig
table.

<!-- stats:rigs-measured -->
Measured on 2026-11-07 at commit `bf0f47c4` by tests/servers/sharded.sh: Prosody 2 rigs, ejabberd 2 rigs, MongooseIM 2 rigs, Openfire 2 rigs.

| server | passed | failed | skipped |
|---|---:|---:|---:|
| Prosody | 406 | 0 | 37 |
| ejabberd | 427 | 1 | 15 |
| MongooseIM | 350 | 8 | 85 |
| Openfire | 343 | 14 | 86 |

Per suite (passed / failed / skipped), with what the skips named:

| suite | Prosody | ejabberd | MongooseIM | Openfire |
|---|---|---|---|---|
| test_account_password.tcl | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_album.tcl | 6 / 0 / 0 | 6 / 0 / 0 | 5 / 0 / 1 (notMongoose 1) | 5 / 0 / 1 (notOpenfire 1) |
| test_apps.tcl | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_avatar.tcl | 11 / 0 / 0 | 11 / 0 / 0 | 11 / 0 / 0 | 10 / 0 / 1 (notOpenfire 1) |
| test_blocking.tcl | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 3 / 0 / 1 (notOpenfire 1) |
| test_bookmarks.tcl | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_bookmarks_autojoin.tcl | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 |
| test_calls.tcl | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 |
| test_caps2.tcl | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_carbons.tcl | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 |
| test_catchup.tcl | 4 / 0 / 1 (notProsody 1) | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 |
| test_catchup_history.tcl | 19 / 0 / 0 | 18 / 1 / 0 | 19 / 0 / 0 | 18 / 0 / 1 (notOpenfire 1) |
| test_catchup_rooms.tcl | 5 / 0 / 1 (notProsody 1) | 6 / 0 / 0 | 5 / 0 / 1 (notMongoose 1) | 1 / 0 / 5 (notOpenfire 5) |
| test_chatstates.tcl | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 |
| test_clients.tcl | 4 / 0 / 0 | 4 / 0 / 0 | 0 / 0 / 4 (notMongoose 4) | 0 / 0 / 4 (notOpenfire 4) |
| test_component.tcl | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 5 / 0 / 1 (notOpenfire 1) |
| test_connection.tcl | 11 / 0 / 0 | 11 / 0 / 0 | 11 / 0 / 0 | 11 / 0 / 0 |
| test_connection_interrupts.tcl | 15 / 0 / 2 (separateBind 1, serverCsi 1) | 15 / 0 / 2 (noServerCsi 1, separateBind 1) | 15 / 0 / 2 (noServerCsi 1, separateBind 1) | 16 / 0 / 1 (noServerCsi 1) |
| test_corrections.tcl | 6 / 0 / 0 | 6 / 0 / 0 | 4 / 2 / 0 | 6 / 0 / 0 |
| test_delay.tcl | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_entity_answers.tcl | 7 / 0 / 0 | 7 / 0 / 0 | 7 / 0 / 0 | 7 / 0 / 0 |
| test_ephemeral.tcl | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 5 / 0 / 1 (notOpenfire 1) |
| test_fast.tcl | 6 / 0 / 0 | 6 / 0 / 0 | 0 / 0 / 6 (notMongoose 6) | 0 / 0 / 6 (notOpenfire 6) |
| test_flaky_send.tcl | 18 / 0 / 0 | 18 / 0 / 0 | 18 / 0 / 0 | 11 / 7 / 0 |
| test_gateway_register.tcl | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 |
| test_groupcall.tcl | 31 / 0 / 0 | 30 / 0 / 1 (withServer 1) | 29 / 0 / 2 (withServer 2) | 30 / 0 / 1 (withServer 1) |
| test_groupcall_video.tcl | 8 / 0 / 0 | 8 / 0 / 0 | 8 / 0 / 0 | 8 / 0 / 0 |
| test_jinglefile_jet2.tcl | 2 / 0 / 0 | 2 / 0 / 0 | 1 / 1 / 0 | 2 / 0 / 0 |
| test_jinglefile_p2p.tcl | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_jinglefile_s5b.tcl | 2 / 0 / 1 (notProsody 1) | 3 / 0 / 0 | 0 / 0 / 3 (proxy65 3) | 0 / 0 / 3 (proxy65 3) |
| test_matrix_gateway.tcl | 8 / 0 / 0 | 8 / 0 / 0 | 8 / 0 / 0 | 8 / 0 / 0 |
| test_mds.tcl | 5 / 0 / 0 | 5 / 0 / 0 | 1 / 0 / 4 (notMongoose 4) | 1 / 0 / 4 (notOpenfire 4) |
| test_message.tcl | 14 / 0 / 0 | 13 / 0 / 1 (notEjabberd 1) | 14 / 0 / 0 | 11 / 0 / 3 (notOpenfire 3) |
| test_message_delete.tcl | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 0 / 1 / 0 |
| test_microblog.tcl | 2 / 0 / 0 | 2 / 0 / 0 | 1 / 0 / 1 (notMongoose 1) | 1 / 0 / 1 (notOpenfire 1) |
| test_mood_geoloc.tcl | 5 / 0 / 0 | 5 / 0 / 0 | 3 / 0 / 2 (notMongoose 2) | 2 / 0 / 3 (notOpenfire 3) |
| test_mtproto_direct.tcl | 5 / 0 / 0 | 5 / 0 / 0 | 4 / 0 / 1 (notMongoose 1) | 5 / 0 / 0 |
| test_mtproto_gateway.tcl | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_muc_captcha.tcl | 2 / 0 / 2 (notProsody 2) | 3 / 0 / 1 (roomPow 1) | 2 / 0 / 2 (notMongoose 2) | 2 / 0 / 2 (notOpenfire 2) |
| test_muc_config.tcl | 5 / 0 / 0 | 5 / 0 / 0 | 4 / 1 / 0 | 4 / 1 / 0 |
| test_muc_edit.tcl | 4 / 0 / 0 | 4 / 0 / 0 | 2 / 0 / 2 (withServer 2) | 4 / 0 / 0 |
| test_muc_hats.tcl | 0 / 0 / 2 (notProsody 2) | 2 / 0 / 0 | 1 / 0 / 1 (notMongoose 1) | 0 / 0 / 2 (notOpenfire 2) |
| test_muc_invite.tcl | 4 / 0 / 1 (notProsody 1) | 5 / 0 / 0 | 5 / 0 / 0 | 4 / 0 / 1 (notOpenfire 1) |
| test_muc_mention.tcl | 1 / 0 / 0 | 0 / 0 / 1 (notEjabberd 1) | 0 / 0 / 1 (notMongoose 1) | 0 / 0 / 1 (notOpenfire 1) |
| test_muc_moderation.tcl | 9 / 0 / 0 | 9 / 0 / 0 | 9 / 0 / 0 | 9 / 0 / 0 |
| test_muc_own_nick.tcl | 3 / 0 / 0 | 3 / 0 / 0 | 1 / 0 / 2 (notMongoose 2) | 2 / 0 / 1 (notOpenfire 1) |
| test_muc_removal.tcl | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_mucsub.tcl | 0 / 0 / 9 (notProsody 9) | 9 / 0 / 0 | 0 / 0 / 9 (notMongoose 9) | 0 / 0 / 9 (notOpenfire 9) |
| test_oauth.tcl | 7 / 0 / 4 (notProsody 4) | 4 / 0 / 7 (notEjabberd 7) | 0 / 0 / 11 (notMongoose 11) | 0 / 0 / 11 (notOpenfire 11) |
| test_omemo.tcl | 11 / 0 / 0 | 11 / 0 / 0 | 11 / 0 / 0 | 11 / 0 / 0 |
| test_omemo2_interop.tcl | 16 / 0 / 0 | 16 / 0 / 0 | 16 / 0 / 0 | 16 / 0 / 0 |
| test_omemo_link.tcl | 1 / 0 / 0 | 1 / 0 / 0 | 0 / 0 / 1 (notMongoose 1) | 0 / 0 / 1 (notOpenfire 1) |
| test_omemo_peers.tcl | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_omemo_trust_start.tcl | 1 / 0 / 0 | 1 / 0 / 0 | 0 / 1 / 0 | 1 / 0 / 0 |
| test_otr.tcl | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 3 / 0 / 2 (notOpenfire 2) |
| test_people_directory.tcl | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_pep_access.tcl | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 2 / 2 / 0 |
| test_pep_statuses.tcl | 8 / 0 / 0 | 8 / 0 / 0 | 8 / 0 / 0 | 8 / 0 / 0 |
| test_polls.tcl | 3 / 0 / 0 | 3 / 0 / 0 | 0 / 0 / 3 (withServer 3) | 3 / 0 / 0 |
| test_pte_reseal.tcl | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_pubsub_generic.tcl | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_push.tcl | 4 / 0 / 0 | 4 / 0 / 0 | 0 / 0 / 4 (notMongoose 4) | 4 / 0 / 0 |
| test_reactions.tcl | 5 / 0 / 0 | 5 / 0 / 0 | 4 / 1 / 0 | 4 / 1 / 0 |
| test_receipts.tcl | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 |
| test_register.tcl | 2 / 0 / 3 (notProsody 3) | 5 / 0 / 0 | 0 / 0 / 5 (notMongoose 5) | 0 / 0 / 5 (notOpenfire 5) |
| test_register_invite.tcl | 2 / 0 / 1 (notProsody 1) | 2 / 0 / 1 (notEjabberd 1) | 1 / 0 / 2 (notMongoose 2) | 1 / 0 / 2 (notOpenfire 2) |
| test_replies.tcl | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 |
| test_retraction.tcl | 5 / 0 / 1 (notProsody 1) | 6 / 0 / 0 | 4 / 2 / 0 | 5 / 1 / 0 |
| test_roster.tcl | 2 / 0 / 0 | 2 / 0 / 0 | 1 / 0 / 1 (notMongoose 1) | 0 / 0 / 2 (notOpenfire 2) |
| test_schedule.tcl | 1 / 0 / 5 (scheduleServer 5) | 6 / 0 / 0 | 1 / 0 / 5 (scheduleServer 5) | 1 / 0 / 5 (scheduleServer 5) |
| test_selfchat.tcl | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 |
| test_sm_window.tcl | 1 / 0 / 1 (smShaped 1) | 1 / 0 / 1 (smShaped 1) | 1 / 0 / 1 (smShaped 1) | 1 / 0 / 1 (smShaped 1) |
| test_spaces.tcl | 1 / 0 / 1 (notProsody 1) | 2 / 0 / 0 | 1 / 0 / 1 (notMongoose 1) | 2 / 0 / 0 |
| test_stickers.tcl | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_stories.tcl | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 |
| test_strangers.tcl | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_stream_caps.tcl | 0 / 0 / 2 (ejabberdOnly 2) | 2 / 0 / 0 | 0 / 0 / 2 (ejabberdOnly 2) | 0 / 0 / 2 (ejabberdOnly 2) |
| test_tacky_avatar.tcl | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 |
| test_tier_keep.tcl | 7 / 0 / 0 | 7 / 0 / 0 | 2 / 0 / 5 (notMongoose 5) | 5 / 0 / 2 (notOpenfire 2) |
| test_two_devices.tcl | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 3 / 1 / 0 |
| test_vcard4.tcl | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 |

Skipped on every rig measured (2):

- `test_muc_captcha.tcl` muc-captcha-int-ejabberd-room-proof-of-work-is-solved (MongooseIM: notMongoose; Openfire: notOpenfire; Prosody: notProsody; ejabberd: roomPow)
- `test_sm_window.tcl` sm-window-shaped-server (MongooseIM: smShaped; Openfire: smShaped; Prosody: smShaped; ejabberd: smShaped)

Failed in this run:

- ejabberd `test_catchup_history.tcl` catchup-hist-whole-over-twenty-pages
- MongooseIM `test_corrections.tcl` corrections-int-a-room-correction-patches-the-occupants-row
- MongooseIM `test_corrections.tcl` corrections-int-a-fresh-join-folds-the-room-archive
- MongooseIM `test_jinglefile_jet2.tcl` jet2-int-omemo2-file
- MongooseIM `test_muc_config.tcl` muc-config-int-a-new-name-is-told
- MongooseIM `test_omemo_trust_start.tcl` omemo-trust-start-int-decided-elsewhere-not-asked
- MongooseIM `test_reactions.tcl` reactions-int-a-room-reaction-reaches-the-writer
- MongooseIM `test_retraction.tcl` retraction-int-a-room-retraction-by-its-author
- MongooseIM `test_retraction.tcl` retraction-int-a-moderator-retracts-anothers-line-with-a-reason
- Openfire `test_flaky_send.tcl` flaky-omemo-ack-lost-fresh-session
- Openfire `test_flaky_send.tcl` flaky-omemo-ack-lost-resumed
- Openfire `test_flaky_send.tcl` flaky-omemo-restart-while-out
- Openfire `test_flaky_send.tcl` flaky-edit-while-down-omemo-fresh
- Openfire `test_flaky_send.tcl` flaky-edit-while-down-omemo-resumed
- Openfire `test_flaky_send.tcl` flaky-edit-ack-lost-omemo-fresh
- Openfire `test_flaky_send.tcl` flaky-burst-omemo-fresh
- Openfire `test_message_delete.tcl` delete-int-deleted-row-not-back-after-a-reconnect
- Openfire `test_muc_config.tcl` muc-config-int-a-moderated-room-hears-a-voice-request
- Openfire `test_pep_access.tcl` pep-access-int-a-whitelist-node-is-the-owners-until-a-member-is-named
- Openfire `test_pep_access.tcl` pep-access-int-a-changed-access-model-applies-at-once
- Openfire `test_reactions.tcl` reactions-int-a-fresh-store-applies-the-archived-reaction
- Openfire `test_retraction.tcl` retraction-int-a-moderator-retracts-anothers-line-with-a-reason
- Openfire `test_two_devices.tcl` two-devices-int-a-private-message-stays-on-its-device
<!-- /stats:rigs-measured -->
