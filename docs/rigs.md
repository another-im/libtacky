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
| test_album.tcl | 8 | 0 / 0 / 8 | 0 / 0 / 8 | 0 / 1 / 7 | 0 / 1 / 7 |
| test_apps.tcl | 3 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_avatar.tcl | 12 | 12 / 0 / 0 | 12 / 0 / 0 | 12 / 0 / 0 | 11 / 1 / 0 |
| test_blocking.tcl | 4 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 3 / 1 / 0 |
| test_bookmarks.tcl | 5 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 |
| test_bookmarks_autojoin.tcl | 10 | 10 / 0 / 0 | 10 / 0 / 0 | 10 / 0 / 0 | 10 / 0 / 0 |
| test_calls.tcl | 12 | 0 / 0 / 12 | 0 / 0 / 12 | 0 / 0 / 12 | 0 / 0 / 12 |
| test_calls_crossversion.tcl | 7 | 0 / 0 / 7 | 0 / 0 / 7 | 0 / 0 / 7 | 0 / 0 / 7 |
| test_calls_elsewhere.tcl | 5 | 4 / 0 / 1 | 4 / 0 / 1 | 4 / 0 / 1 | 4 / 0 / 1 |
| test_caps2.tcl | 2 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_carbons.tcl | 5 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 |
| test_catchup.tcl | 5 | 4 / 1 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 |
| test_catchup_history.tcl | 19 | 12 / 0 / 7 | 12 / 0 / 7 | 12 / 0 / 7 | 12 / 1 / 6 |
| test_catchup_rooms.tcl | 6 | 3 / 1 / 2 | 4 / 0 / 2 | 3 / 1 / 2 | 1 / 5 / 0 |
| test_chat_unread.tcl | 1 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 |
| test_chatstates.tcl | 5 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 |
| test_chatstyle.tcl | 2 | 1 / 0 / 1 | 1 / 0 / 1 | 1 / 0 / 1 | 1 / 0 / 1 |
| test_clients.tcl | 6 | 0 / 0 / 6 | 0 / 0 / 6 | 0 / 6 / 0 | 0 / 6 / 0 |
| test_clock_skew.tcl | 3 | 2 / 0 / 1 | 2 / 0 / 1 | 2 / 0 / 1 | 2 / 0 / 1 |
| test_component.tcl | 6 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 5 / 1 / 0 |
| test_component_lease.tcl | 3 | 2 / 1 / 0 | 2 / 1 / 0 | 1 / 2 / 0 | 1 / 2 / 0 |
| test_connection.tcl | 12 | 12 / 0 / 0 | 12 / 0 / 0 | 12 / 0 / 0 | 12 / 0 / 0 |
| test_connection_interrupts.tcl | 17 | 14 / 0 / 3 | 14 / 0 / 3 | 14 / 0 / 3 | 14 / 0 / 3 |
| test_corrections.tcl | 7 | 7 / 0 / 0 | 7 / 0 / 0 | 6 / 1 / 0 | 6 / 1 / 0 |
| test_delay.tcl | 3 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_entity_answers.tcl | 7 | 7 / 0 / 0 | 7 / 0 / 0 | 7 / 0 / 0 | 7 / 0 / 0 |
| test_ephemeral.tcl | 6 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 5 / 1 / 0 |
| test_fast.tcl | 6 | 6 / 0 / 0 | 6 / 0 / 0 | 0 / 6 / 0 | 0 / 6 / 0 |
| test_file.tcl | 6 | 0 / 0 / 6 | 0 / 0 / 6 | 0 / 0 / 6 | 0 / 0 / 6 |
| test_file_senders.tcl | 1 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 |
| test_flaky_send.tcl | 9 | 9 / 0 / 0 | 9 / 0 / 0 | 9 / 0 / 0 | 9 / 0 / 0 |
| test_gateway_register.tcl | 1 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 |
| test_gateway_upload.tcl | 3 | 0 / 0 / 3 | 0 / 0 / 3 | 0 / 0 / 3 | 0 / 0 / 3 |
| test_groupcall.tcl | 29 | 0 / 0 / 29 | 0 / 1 / 28 | 0 / 2 / 27 | 0 / 1 / 28 |
| test_groupcall_video.tcl | 8 | 0 / 0 / 8 | 0 / 0 / 8 | 0 / 0 / 8 | 0 / 0 / 8 |
| test_history_relay.tcl | 1 | 0 / 0 / 1 | 0 / 0 / 1 | 0 / 0 / 1 | 0 / 0 / 1 |
| test_history_transfer.tcl | 1 | 0 / 0 / 1 | 0 / 0 / 1 | 0 / 0 / 1 | 0 / 0 / 1 |
| test_jinglefile_jet2.tcl | 2 | 0 / 0 / 2 | 0 / 0 / 2 | 0 / 0 / 2 | 0 / 0 / 2 |
| test_jinglefile_p2p.tcl | 7 | 6 / 0 / 1 | 6 / 0 / 1 | 6 / 0 / 1 | 6 / 0 / 1 |
| test_jinglefile_s5b.tcl | 3 | 0 / 0 / 3 | 0 / 0 / 3 | 0 / 0 / 3 | 0 / 0 / 3 |
| test_matrix_gateway.tcl | 13 | 13 / 0 / 0 | 13 / 0 / 0 | 13 / 0 / 0 | 13 / 0 / 0 |
| test_matrix_key_backup.tcl | 2 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_mds.tcl | 6 | 6 / 0 / 0 | 6 / 0 / 0 | 2 / 4 / 0 | 1 / 5 / 0 |
| test_message.tcl | 14 | 14 / 0 / 0 | 13 / 1 / 0 | 14 / 0 / 0 | 11 / 3 / 0 |
| test_message_delete.tcl | 1 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 0 / 1 / 0 |
| test_microblog.tcl | 5 | 5 / 0 / 0 | 5 / 0 / 0 | 0 / 5 / 0 | 2 / 3 / 0 |
| test_mix.tcl | 6 | 0 / 6 / 0 | 6 / 0 / 0 | 0 / 6 / 0 | 0 / 6 / 0 |
| test_mls.tcl | 3 | 0 / 0 / 3 | 0 / 0 / 3 | 0 / 0 / 3 | 0 / 0 / 3 |
| test_mood_geoloc.tcl | 7 | 7 / 0 / 0 | 7 / 0 / 0 | 3 / 4 / 0 | 2 / 5 / 0 |
| test_mtproto_direct.tcl | 5 | 4 / 0 / 1 | 4 / 0 / 1 | 3 / 1 / 1 | 4 / 0 / 1 |
| test_mtproto_gateway.tcl | 3 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_muc_captcha.tcl | 5 | 2 / 3 / 0 | 2 / 0 / 3 | 2 / 3 / 0 | 2 / 3 / 0 |
| test_muc_config.tcl | 5 | 5 / 0 / 0 | 5 / 0 / 0 | 4 / 1 / 0 | 4 / 1 / 0 |
| test_muc_edit.tcl | 4 | 4 / 0 / 0 | 4 / 0 / 0 | 2 / 2 / 0 | 4 / 0 / 0 |
| test_muc_ghost.tcl | 5 | 0 / 5 / 0 | 0 / 0 / 5 | 0 / 5 / 0 | 0 / 5 / 0 |
| test_muc_hats.tcl | 3 | 0 / 3 / 0 | 3 / 0 / 0 | 1 / 2 / 0 | 0 / 3 / 0 |
| test_muc_invite.tcl | 10 | 9 / 1 / 0 | 9 / 1 / 0 | 9 / 1 / 0 | 8 / 2 / 0 |
| test_muc_membership.tcl | 2 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_muc_mention.tcl | 3 | 3 / 0 / 0 | 2 / 1 / 0 | 0 / 3 / 0 | 0 / 3 / 0 |
| test_muc_moderation.tcl | 10 | 10 / 0 / 0 | 10 / 0 / 0 | 10 / 0 / 0 | 10 / 0 / 0 |
| test_muc_own_nick.tcl | 3 | 3 / 0 / 0 | 3 / 0 / 0 | 1 / 2 / 0 | 2 / 1 / 0 |
| test_muc_own_presence.tcl | 2 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_muc_readers.tcl | 2 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_muc_rejoin.tcl | 9 | 9 / 0 / 0 | 9 / 0 / 0 | 9 / 0 / 0 | 9 / 0 / 0 |
| test_muc_removal.tcl | 3 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_muc_server_joins.tcl | 15 | 0 / 0 / 15 | 0 / 0 / 15 | 0 / 0 / 15 | 0 / 0 / 15 |
| test_mucservice.tcl | 6 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 |
| test_mucsub.tcl | 10 | 0 / 10 / 0 | 10 / 0 / 0 | 0 / 10 / 0 | 0 / 10 / 0 |
| test_oauth.tcl | 12 | 8 / 4 / 0 | 4 / 8 / 0 | 0 / 12 / 0 | 0 / 12 / 0 |
| test_omemo.tcl | 11 | 11 / 0 / 0 | 11 / 0 / 0 | 11 / 0 / 0 | 11 / 0 / 0 |
| test_omemo2_interop.tcl | 21 | 0 / 0 / 21 | 0 / 0 / 21 | 0 / 0 / 21 | 0 / 0 / 21 |
| test_omemo_link.tcl | 1 | 1 / 0 / 0 | 1 / 0 / 0 | 0 / 1 / 0 | 0 / 1 / 0 |
| test_omemo_peers.tcl | 2 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_omemo_trust_start.tcl | 2 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_otr.tcl | 7 | 7 / 0 / 0 | 7 / 0 / 0 | 7 / 0 / 0 | 5 / 2 / 0 |
| test_people_directory.tcl | 3 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_pep_access.tcl | 4 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 3 / 1 / 0 |
| test_pep_statuses.tcl | 8 | 8 / 0 / 0 | 8 / 0 / 0 | 8 / 0 / 0 | 8 / 0 / 0 |
| test_pins_sync.tcl | 4 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 |
| test_polls.tcl | 4 | 4 / 0 / 0 | 4 / 0 / 0 | 0 / 4 / 0 | 4 / 0 / 0 |
| test_pte_reseal.tcl | 2 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_pubsub_generic.tcl | 2 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_push.tcl | 4 | 4 / 0 / 0 | 4 / 0 / 0 | 0 / 4 / 0 | 4 / 0 / 0 |
| test_push_public.tcl | 4 | 4 / 0 / 0 | 4 / 0 / 0 | 1 / 3 / 0 | 4 / 0 / 0 |
| test_reactions.tcl | 5 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 4 / 1 / 0 |
| test_receipts.tcl | 4 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 |
| test_register.tcl | 6 | 3 / 3 / 0 | 6 / 0 / 0 | 0 / 6 / 0 | 0 / 6 / 0 |
| test_register_invite.tcl | 3 | 2 / 1 / 0 | 2 / 1 / 0 | 1 / 2 / 0 | 1 / 2 / 0 |
| test_replies.tcl | 6 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 |
| test_retraction.tcl | 8 | 7 / 1 / 0 | 8 / 0 / 0 | 7 / 1 / 0 | 7 / 1 / 0 |
| test_roster.tcl | 2 | 2 / 0 / 0 | 2 / 0 / 0 | 1 / 1 / 0 | 0 / 2 / 0 |
| test_schedule.tcl | 6 | 1 / 0 / 5 | 1 / 0 / 5 | 1 / 0 / 5 | 1 / 0 / 5 |
| test_selfchat.tcl | 1 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 |
| test_shared_pins.tcl | 6 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 |
| test_sm_window.tcl | 2 | 1 / 0 / 1 | 1 / 0 / 1 | 1 / 0 / 1 | 1 / 0 / 1 |
| test_spaces.tcl | 3 | 1 / 2 / 0 | 3 / 0 / 0 | 1 / 2 / 0 | 3 / 0 / 0 |
| test_stickers.tcl | 8 | 0 / 0 / 8 | 0 / 0 / 8 | 0 / 0 / 8 | 0 / 0 / 8 |
| test_stories.tcl | 2 | 0 / 0 / 2 | 0 / 0 / 2 | 0 / 0 / 2 | 0 / 0 / 2 |
| test_strangers.tcl | 4 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 |
| test_stream_caps.tcl | 2 | 0 / 0 / 2 | 0 / 0 / 2 | 0 / 0 / 2 | 0 / 0 / 2 |
| test_subscription_one_action.tcl | 1 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 |
| test_tacky_avatar.tcl | 5 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 |
| test_tier_keep.tcl | 7 | 7 / 0 / 0 | 7 / 0 / 0 | 2 / 5 / 0 | 5 / 2 / 0 |
| test_two_devices.tcl | 4 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 3 / 1 / 0 |
| test_vcard4.tcl | 6 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 |
| test_webxdc.tcl | 1 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 |
| **total** | **605** | **403 / 42 / 160** | **424 / 14 / 167** | **345 / 109 / 151** | **347 / 109 / 149** |

Dead cases, marked off every server: none.
<!-- /stats:rigs -->

## Measured

The last recorded run of every rig (`tests/servers/sharded.sh`, then
`make stats RIG_LOGS=_build/shards`). Its first table is the README's rig
table.

<!-- stats:rigs-measured -->
Measured by tests/servers/sharded.sh: Prosody 3 rigs and ejabberd 3 rigs on 2026-11-23 at commit `f47e511b` (1.3.0-beta6; test_otr on both servers and test_file_senders on both pass alone); MongooseIM 2 rigs and Openfire 2 rigs on 1.2.14, their room suites and test_oauth again on `f47e511b`.

| server | passed | failed | skipped |
|---|---:|---:|---:|
| Prosody | 547 | 3 | 70 |
| ejabberd | 577 | 2 | 41 |
| MongooseIM | 408 | 1 | 110 |
| Openfire | 404 | 1 | 114 |

Per suite (passed / failed / skipped), with what the skips named:

| suite | Prosody | ejabberd | MongooseIM | Openfire |
|---|---|---|---|---|
| test_account_password.tcl | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_album.tcl | 8 / 0 / 0 | 8 / 0 / 0 | 6 / 0 / 1 (notMongoose 1) | 6 / 0 / 1 (notOpenfire 1) |
| test_apps.tcl | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_avatar.tcl | 12 / 0 / 0 | 12 / 0 / 0 | 11 / 0 / 0 | 10 / 0 / 1 (notOpenfire 1) |
| test_blocking.tcl | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 3 / 0 / 1 (notOpenfire 1) |
| test_bookmarks.tcl | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 |
| test_bookmarks_autojoin.tcl | 10 / 0 / 0 | 10 / 0 / 0 | 10 / 0 / 0 | 10 / 0 / 0 |
| test_calls.tcl | 11 / 0 / 1 (turnRig 1) | 12 / 0 / 0 | 9 / 0 / 1 (turnRig 1) | 9 / 0 / 1 (turnRig 1) |
| test_calls_crossversion.tcl | 0 / 0 / 7 (crossPeer 7) | 0 / 0 / 7 (crossPeer 7) | -- | -- |
| test_calls_elsewhere.tcl | 5 / 0 / 0 | 5 / 0 / 0 | -- | -- |
| test_caps2.tcl | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_carbons.tcl | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 |
| test_catchup.tcl | 4 / 0 / 1 (notProsody 1) | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 |
| test_catchup_history.tcl | 19 / 0 / 0 | 19 / 0 / 0 | 19 / 0 / 0 | 17 / 1 / 1 (notOpenfire 1) |
| test_catchup_rooms.tcl | 5 / 0 / 1 (notProsody 1) | 6 / 0 / 0 | 5 / 0 / 1 (notMongoose 1) | 1 / 0 / 5 (notOpenfire 5) |
| test_chat_unread.tcl | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 |
| test_chatstates.tcl | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 |
| test_chatstyle.tcl | 1 / 0 / 1 (personalStorageService 1) | 1 / 0 / 1 (personalStorageService 1) | -- | -- |
| test_clients.tcl | 6 / 0 / 0 | 6 / 0 / 0 | 0 / 0 / 4 (notMongoose 4) | 0 / 0 / 4 (notOpenfire 4) |
| test_clock_skew.tcl | 3 / 0 / 0 | 3 / 0 / 0 | -- | -- |
| test_component.tcl | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 5 / 0 / 1 (notOpenfire 1) |
| test_component_lease.tcl | 2 / 0 / 1 (notProsody 1) | 2 / 0 / 1 (notEjabberd 1) | -- | -- |
| test_connection.tcl | 12 / 0 / 0 | 12 / 0 / 0 | 11 / 0 / 0 | 11 / 0 / 0 |
| test_connection_interrupts.tcl | 15 / 0 / 2 (separateBind 1, serverCsi 1) | 15 / 0 / 2 (noServerCsi 1, separateBind 1) | 15 / 0 / 2 (noServerCsi 1, separateBind 1) | 16 / 0 / 1 (noServerCsi 1) |
| test_corrections.tcl | 7 / 0 / 0 | 7 / 0 / 0 | 6 / 0 / 1 (notMongoose 1) | 6 / 0 / 1 (notOpenfire 1) |
| test_delay.tcl | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_entity_answers.tcl | 7 / 0 / 0 | 7 / 0 / 0 | 7 / 0 / 0 | 7 / 0 / 0 |
| test_ephemeral.tcl | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 5 / 0 / 1 (notOpenfire 1) |
| test_fast.tcl | 6 / 0 / 0 | 6 / 0 / 0 | 0 / 0 / 6 (notMongoose 6) | 0 / 0 / 6 (notOpenfire 6) |
| test_file.tcl | 6 / 0 / 0 | 6 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 |
| test_file_senders.tcl | 0 / 1 / 0 | 0 / 1 / 0 | -- | -- |
| test_flaky_send.tcl | 18 / 0 / 0 | 18 / 0 / 0 | 18 / 0 / 0 | 18 / 0 / 0 |
| test_gateway_register.tcl | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 |
| test_gateway_upload.tcl | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_groupcall.tcl | 31 / 0 / 0 | 30 / 0 / 1 (withServer 1) | 29 / 0 / 2 (withServer 2) | 30 / 0 / 1 (withServer 1) |
| test_groupcall_video.tcl | 8 / 0 / 0 | 8 / 0 / 0 | 8 / 0 / 0 | 8 / 0 / 0 |
| test_history_relay.tcl | 1 / 0 / 0 | 1 / 0 / 0 | -- | -- |
| test_history_transfer.tcl | 1 / 0 / 0 | 1 / 0 / 0 | -- | -- |
| test_jinglefile_jet2.tcl | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_jinglefile_p2p.tcl | 6 / 0 / 1 (turnRig 1) | 7 / 0 / 0 | 4 / 0 / 1 (turnRig 1) | 4 / 0 / 1 (turnRig 1) |
| test_jinglefile_s5b.tcl | 3 / 0 / 0 | 3 / 0 / 0 | 0 / 0 / 3 (proxy65 3) | 0 / 0 / 3 (proxy65 3) |
| test_matrix_gateway.tcl | 13 / 0 / 0 | 13 / 0 / 0 | 8 / 0 / 0 | 8 / 0 / 0 |
| test_matrix_key_backup.tcl | 2 / 0 / 0 | 2 / 0 / 0 | -- | -- |
| test_mds.tcl | 6 / 0 / 0 | 6 / 0 / 0 | 1 / 0 / 4 (notMongoose 4) | 1 / 0 / 4 (notOpenfire 4) |
| test_message.tcl | 14 / 0 / 0 | 13 / 0 / 1 (notEjabberd 1) | 14 / 0 / 0 | 11 / 0 / 3 (notOpenfire 3) |
| test_message_delete.tcl | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 0 / 0 / 1 (notOpenfire 1) |
| test_microblog.tcl | 5 / 0 / 0 | 5 / 0 / 0 | 0 / 0 / 3 (notMongoose 3) | 1 / 0 / 2 (notOpenfire 2) |
| test_mix.tcl | 0 / 0 / 6 (notProsody 6) | 6 / 0 / 0 | -- | -- |
| test_mls.tcl | 0 / 0 / 3 (mlsBuilt 3) | 0 / 0 / 3 (mlsBuilt 3) | -- | -- |
| test_mood_geoloc.tcl | 7 / 0 / 0 | 7 / 0 / 0 | 3 / 0 / 4 (notMongoose 4) | 2 / 0 / 5 (notOpenfire 5) |
| test_mtproto_direct.tcl | 5 / 0 / 0 | 5 / 0 / 0 | 4 / 0 / 1 (notMongoose 1) | 5 / 0 / 0 |
| test_mtproto_gateway.tcl | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_muc_captcha.tcl | 2 / 0 / 3 (notProsody 3) | 3 / 0 / 2 (roomPow 2) | 2 / 0 / 2 (notMongoose 2) | 2 / 0 / 2 (notOpenfire 2) |
| test_muc_config.tcl | 5 / 0 / 0 | 5 / 0 / 0 | 4 / 0 / 1 (notMongoose 1) | 4 / 0 / 1 (notOpenfire 1) |
| test_muc_edit.tcl | 4 / 0 / 0 | 4 / 0 / 0 | 2 / 0 / 2 (withServer 2) | 4 / 0 / 0 |
| test_muc_ghost.tcl | 0 / 0 / 5 (notProsody 5) | 0 / 0 / 5 (roomPow 5) | -- | -- |
| test_muc_hats.tcl | 0 / 0 / 3 (notProsody 3) | 3 / 0 / 0 | 1 / 0 / 1 (notMongoose 1) | 0 / 0 / 2 (notOpenfire 2) |
| test_muc_invite.tcl | 9 / 0 / 1 (notProsody 1) | 9 / 0 / 1 (notEjabberd 1) | 8 / 0 / 1 (notMongoose 1) | 7 / 0 / 2 (notOpenfire 2) |
| test_muc_membership.tcl | 2 / 0 / 0 | 2 / 0 / 0 | -- | -- |
| test_muc_mention.tcl | 3 / 0 / 0 | 2 / 0 / 1 (notEjabberd 1) | 0 / 0 / 1 (notMongoose 1) | 0 / 0 / 1 (notOpenfire 1) |
| test_muc_moderation.tcl | 10 / 0 / 0 | 10 / 0 / 0 | 10 / 0 / 0 | 10 / 0 / 0 |
| test_muc_own_nick.tcl | 3 / 0 / 0 | 3 / 0 / 0 | 1 / 0 / 2 (notMongoose 2) | 2 / 0 / 1 (notOpenfire 1) |
| test_muc_own_presence.tcl | 2 / 0 / 0 | 2 / 0 / 0 | -- | -- |
| test_muc_readers.tcl | 2 / 0 / 0 | 2 / 0 / 0 | -- | -- |
| test_muc_rejoin.tcl | 13 / 0 / 0 | 13 / 0 / 0 | 13 / 0 / 0 | 13 / 0 / 0 |
| test_muc_removal.tcl | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_muc_server_joins.tcl | 10 / 0 / 5 (notProsody 5) | 9 / 0 / 6 (notEjabberd 6) | 0 / 0 / 15 (notMongoose 15) | 0 / 0 / 15 (notOpenfire 15) |
| test_mucservice.tcl | 6 / 0 / 0 | 6 / 0 / 0 | -- | -- |
| test_mucsub.tcl | 0 / 0 / 10 (notProsody 10) | 10 / 0 / 0 | 0 / 0 / 9 (notMongoose 9) | 0 / 0 / 9 (notOpenfire 9) |
| test_oauth.tcl | 8 / 0 / 4 (notProsody 4) | 4 / 0 / 8 (notEjabberd 8) | 0 / 0 / 11 (notMongoose 11) | 0 / 0 / 11 (notOpenfire 11) |
| test_omemo.tcl | 11 / 0 / 0 | 11 / 0 / 0 | 11 / 0 / 0 | 11 / 0 / 0 |
| test_omemo2_interop.tcl | 21 / 0 / 0 | 21 / 0 / 0 | 19 / 0 / 0 | 19 / 0 / 0 |
| test_omemo_link.tcl | 1 / 0 / 0 | 1 / 0 / 0 | 0 / 0 / 1 (notMongoose 1) | 0 / 0 / 1 (notOpenfire 1) |
| test_omemo_peers.tcl | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_omemo_trust_start.tcl | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_otr.tcl | 5 / 2 / 0 | 6 / 1 / 0 | 6 / 1 / 0 | 5 / 0 / 2 (notOpenfire 2) |
| test_people_directory.tcl | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_pep_access.tcl | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 3 / 0 / 1 (notOpenfire 1) |
| test_pep_statuses.tcl | 8 / 0 / 0 | 8 / 0 / 0 | 8 / 0 / 0 | 8 / 0 / 0 |
| test_pins_sync.tcl | 4 / 0 / 0 | 4 / 0 / 0 | -- | -- |
| test_polls.tcl | 4 / 0 / 0 | 4 / 0 / 0 | 0 / 0 / 3 (withServer 3) | 3 / 0 / 0 |
| test_pte_reseal.tcl | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_pubsub_generic.tcl | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_push.tcl | 4 / 0 / 0 | 4 / 0 / 0 | 0 / 0 / 4 (notMongoose 4) | 4 / 0 / 0 |
| test_push_public.tcl | 4 / 0 / 0 | 4 / 0 / 0 | -- | -- |
| test_reactions.tcl | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 4 / 0 / 1 (notOpenfire 1) |
| test_receipts.tcl | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 |
| test_register.tcl | 3 / 0 / 3 (notProsody 3) | 6 / 0 / 0 | 0 / 0 / 5 (notMongoose 5) | 0 / 0 / 5 (notOpenfire 5) |
| test_register_invite.tcl | 2 / 0 / 1 (notProsody 1) | 2 / 0 / 1 (notEjabberd 1) | 1 / 0 / 2 (notMongoose 2) | 1 / 0 / 2 (notOpenfire 2) |
| test_replies.tcl | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 |
| test_retraction.tcl | 7 / 0 / 1 (notProsody 1) | 8 / 0 / 0 | 7 / 0 / 1 (notMongoose 1) | 7 / 0 / 1 (notOpenfire 1) |
| test_roster.tcl | 2 / 0 / 0 | 2 / 0 / 0 | 1 / 0 / 1 (notMongoose 1) | 0 / 0 / 2 (notOpenfire 2) |
| test_schedule.tcl | 1 / 0 / 5 (scheduleServer 5) | 6 / 0 / 0 | 1 / 0 / 5 (scheduleServer 5) | 1 / 0 / 5 (scheduleServer 5) |
| test_selfchat.tcl | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 |
| test_shared_pins.tcl | 6 / 0 / 0 | 6 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 |
| test_sm_window.tcl | 1 / 0 / 1 (smShaped 1) | 1 / 0 / 1 (smShaped 1) | 1 / 0 / 1 (smShaped 1) | 1 / 0 / 1 (smShaped 1) |
| test_spaces.tcl | 1 / 0 / 2 (notProsody 2) | 3 / 0 / 0 | 1 / 0 / 1 (notMongoose 1) | 2 / 0 / 0 |
| test_stickers.tcl | 8 / 0 / 0 | 8 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_stories.tcl | 2 / 0 / 0 | 2 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 |
| test_strangers.tcl | 4 / 0 / 0 | 4 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_stream_caps.tcl | 0 / 0 / 2 (ejabberdOnly 2) | 2 / 0 / 0 | 0 / 0 / 2 (ejabberdOnly 2) | 0 / 0 / 2 (ejabberdOnly 2) |
| test_subscription_one_action.tcl | 1 / 0 / 0 | 1 / 0 / 0 | -- | -- |
| test_tacky_avatar.tcl | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 |
| test_tier_keep.tcl | 7 / 0 / 0 | 7 / 0 / 0 | 2 / 0 / 5 (notMongoose 5) | 5 / 0 / 2 (notOpenfire 2) |
| test_two_devices.tcl | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 3 / 0 / 1 (notOpenfire 1) |
| test_vcard4.tcl | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 |
| test_webxdc.tcl | 1 / 0 / 0 | 1 / 0 / 0 | -- | -- |

Skipped on every rig measured (2):

- `test_muc_captcha.tcl` muc-captcha-int-ejabberd-room-proof-of-work-is-solved (MongooseIM: notMongoose; Openfire: notOpenfire; Prosody: notProsody; ejabberd: roomPow)
- `test_sm_window.tcl` sm-window-shaped-server (MongooseIM: smShaped; Openfire: smShaped; Prosody: smShaped; ejabberd: smShaped)

Failed in this run:

- Prosody `test_file_senders.tcl` senders-int-room-file-from-a-contact-is-admitted
- Prosody `test_otr.tcl` otr-int-off-the-record-on-the-wire-and-in-both-archives
- Prosody `test_otr.tcl` otr-int-secret-chat-beside-omemo-history
- ejabberd `test_file_senders.tcl` senders-int-room-file-from-a-contact-is-admitted
- ejabberd `test_otr.tcl` otr-int-secret-chat-beside-omemo-history
- MongooseIM `test_otr.tcl` otr-int-secret-chat-beside-omemo-history
- Openfire `test_catchup_history.tcl` catchup-hist-drop-mid-walk
<!-- /stats:rigs-measured -->
