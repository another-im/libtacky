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

| suite | cases | Prosody | ejabberd | MongooseIM | Openfire | mux |
|---|---:|---:|---:|---:|---:|---:|
| test_account_appearance.tcl | 6 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 |
| test_account_password.tcl | 4 | 3 / 1 / 0 | 4 / 0 / 0 | 2 / 2 / 0 | 2 / 2 / 0 | 4 / 0 / 0 |
| test_album.tcl | 9 | 0 / 0 / 9 | 0 / 0 / 9 | 0 / 1 / 8 | 0 / 1 / 8 | 0 / 0 / 9 |
| test_anonymous.tcl | 7 | 0 / 1 / 6 | 0 / 0 / 7 | 0 / 1 / 6 | 0 / 1 / 6 | 0 / 0 / 7 |
| test_apps.tcl | 3 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_avatar.tcl | 12 | 12 / 0 / 0 | 12 / 0 / 0 | 12 / 0 / 0 | 11 / 1 / 0 | 12 / 0 / 0 |
| test_blocking.tcl | 4 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 3 / 1 / 0 | 4 / 0 / 0 |
| test_bookmarks.tcl | 5 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 |
| test_bookmarks_autojoin.tcl | 10 | 10 / 0 / 0 | 10 / 0 / 0 | 10 / 0 / 0 | 10 / 0 / 0 | 10 / 0 / 0 |
| test_calls.tcl | 12 | 0 / 0 / 12 | 0 / 0 / 12 | 0 / 0 / 12 | 0 / 0 / 12 | 0 / 0 / 12 |
| test_calls_crossversion.tcl | 7 | 0 / 0 / 7 | 0 / 0 / 7 | 0 / 0 / 7 | 0 / 0 / 7 | 0 / 0 / 7 |
| test_calls_elsewhere.tcl | 17 | 14 / 1 / 2 | 15 / 0 / 2 | 14 / 1 / 2 | 14 / 1 / 2 | 15 / 0 / 2 |
| test_caps2.tcl | 2 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_carbons.tcl | 5 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 |
| test_catchup.tcl | 5 | 4 / 1 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 |
| test_catchup_history.tcl | 20 | 13 / 0 / 7 | 13 / 0 / 7 | 13 / 0 / 7 | 13 / 1 / 6 | 13 / 0 / 7 |
| test_catchup_rooms.tcl | 7 | 4 / 1 / 2 | 5 / 0 / 2 | 4 / 1 / 2 | 1 / 6 / 0 | 5 / 0 / 2 |
| test_chat_unread.tcl | 1 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 |
| test_chatstates.tcl | 5 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 |
| test_chatstyle.tcl | 2 | 1 / 0 / 1 | 1 / 0 / 1 | 1 / 0 / 1 | 1 / 0 / 1 | 1 / 0 / 1 |
| test_clients.tcl | 6 | 0 / 0 / 6 | 0 / 0 / 6 | 0 / 6 / 0 | 0 / 6 / 0 | 0 / 0 / 6 |
| test_clock_skew.tcl | 3 | 2 / 0 / 1 | 2 / 0 / 1 | 2 / 0 / 1 | 2 / 0 / 1 | 2 / 0 / 1 |
| test_component.tcl | 6 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 5 / 1 / 0 | 6 / 0 / 0 |
| test_component_lease.tcl | 3 | 2 / 1 / 0 | 2 / 1 / 0 | 1 / 2 / 0 | 1 / 2 / 0 | 3 / 0 / 0 |
| test_connection.tcl | 12 | 12 / 0 / 0 | 12 / 0 / 0 | 12 / 0 / 0 | 12 / 0 / 0 | 12 / 0 / 0 |
| test_connection_interrupts.tcl | 17 | 14 / 0 / 3 | 14 / 0 / 3 | 14 / 0 / 3 | 14 / 0 / 3 | 14 / 0 / 3 |
| test_corrections.tcl | 7 | 7 / 0 / 0 | 7 / 0 / 0 | 6 / 1 / 0 | 6 / 1 / 0 | 7 / 0 / 0 |
| test_cover.tcl | 4 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 |
| test_delay.tcl | 3 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_entity_answers.tcl | 7 | 7 / 0 / 0 | 7 / 0 / 0 | 7 / 0 / 0 | 7 / 0 / 0 | 7 / 0 / 0 |
| test_ephemeral.tcl | 6 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 5 / 1 / 0 | 6 / 0 / 0 |
| test_fast.tcl | 6 | 6 / 0 / 0 | 6 / 0 / 0 | 0 / 6 / 0 | 0 / 6 / 0 | 6 / 0 / 0 |
| test_file.tcl | 9 | 0 / 0 / 9 | 0 / 0 / 9 | 0 / 0 / 9 | 0 / 0 / 9 | 0 / 0 / 9 |
| test_file_senders.tcl | 1 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 |
| test_flaky_send.tcl | 9 | 9 / 0 / 0 | 9 / 0 / 0 | 9 / 0 / 0 | 9 / 0 / 0 | 9 / 0 / 0 |
| test_gateway_register.tcl | 1 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 |
| test_gateway_upload.tcl | 3 | 0 / 0 / 3 | 0 / 0 / 3 | 0 / 0 / 3 | 0 / 0 / 3 | 0 / 0 / 3 |
| test_groupcall.tcl | 29 | 0 / 0 / 29 | 0 / 1 / 28 | 0 / 2 / 27 | 0 / 1 / 28 | 0 / 0 / 29 |
| test_groupcall_video.tcl | 8 | 0 / 0 / 8 | 0 / 0 / 8 | 0 / 0 / 8 | 0 / 0 / 8 | 0 / 0 / 8 |
| test_history_relay.tcl | 1 | 0 / 0 / 1 | 0 / 0 / 1 | 0 / 0 / 1 | 0 / 0 / 1 | 0 / 0 / 1 |
| test_history_transfer.tcl | 1 | 0 / 0 / 1 | 0 / 0 / 1 | 0 / 0 / 1 | 0 / 0 / 1 | 0 / 0 / 1 |
| test_identify.tcl | 6 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 |
| test_jinglefile_jet2.tcl | 2 | 0 / 0 / 2 | 0 / 0 / 2 | 0 / 0 / 2 | 0 / 0 / 2 | 0 / 0 / 2 |
| test_jinglefile_p2p.tcl | 7 | 2 / 0 / 5 | 2 / 0 / 5 | 2 / 0 / 5 | 2 / 0 / 5 | 2 / 0 / 5 |
| test_jinglefile_s5b.tcl | 3 | 0 / 0 / 3 | 0 / 0 / 3 | 0 / 0 / 3 | 0 / 0 / 3 | 0 / 0 / 3 |
| test_matrix_gateway.tcl | 13 | 13 / 0 / 0 | 13 / 0 / 0 | 13 / 0 / 0 | 13 / 0 / 0 | 13 / 0 / 0 |
| test_matrix_key_backup.tcl | 2 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_mds.tcl | 6 | 6 / 0 / 0 | 6 / 0 / 0 | 2 / 4 / 0 | 1 / 5 / 0 | 6 / 0 / 0 |
| test_megolm_dm.tcl | 8 | 0 / 0 / 8 | 0 / 0 / 8 | 0 / 0 / 8 | 0 / 0 / 8 | 0 / 0 / 8 |
| test_megolm_keys.tcl | 10 | 0 / 0 / 10 | 0 / 0 / 10 | 0 / 0 / 10 | 0 / 0 / 10 | 0 / 0 / 10 |
| test_megolm_migration.tcl | 7 | 0 / 0 / 7 | 0 / 0 / 7 | 0 / 0 / 7 | 0 / 0 / 7 | 0 / 0 / 7 |
| test_megolm_mux.tcl | 9 | 0 / 0 / 9 | 0 / 0 / 9 | 0 / 0 / 9 | 0 / 0 / 9 | 0 / 0 / 9 |
| test_megolm_room.tcl | 4 | 0 / 0 / 4 | 0 / 0 / 4 | 0 / 0 / 4 | 0 / 0 / 4 | 0 / 0 / 4 |
| test_megolm_todevice.tcl | 4 | 0 / 0 / 4 | 0 / 0 / 4 | 0 / 0 / 4 | 0 / 0 / 4 | 0 / 0 / 4 |
| test_megolm_trust.tcl | 6 | 0 / 0 / 6 | 0 / 0 / 6 | 0 / 0 / 6 | 0 / 0 / 6 | 0 / 0 / 6 |
| test_message.tcl | 14 | 14 / 0 / 0 | 13 / 1 / 0 | 14 / 0 / 0 | 11 / 3 / 0 | 14 / 0 / 0 |
| test_message_delete.tcl | 1 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 0 / 1 / 0 | 1 / 0 / 0 |
| test_microblog.tcl | 5 | 5 / 0 / 0 | 5 / 0 / 0 | 0 / 5 / 0 | 2 / 3 / 0 | 5 / 0 / 0 |
| test_mix.tcl | 6 | 0 / 6 / 0 | 6 / 0 / 0 | 0 / 6 / 0 | 0 / 6 / 0 | 6 / 0 / 0 |
| test_mls.tcl | 7 | 0 / 0 / 7 | 0 / 0 / 7 | 0 / 0 / 7 | 0 / 0 / 7 | 0 / 0 / 7 |
| test_mood_geoloc.tcl | 7 | 7 / 0 / 0 | 7 / 0 / 0 | 3 / 4 / 0 | 2 / 5 / 0 | 7 / 0 / 0 |
| test_mtproto_direct.tcl | 5 | 4 / 0 / 1 | 4 / 0 / 1 | 3 / 1 / 1 | 4 / 0 / 1 | 4 / 0 / 1 |
| test_mtproto_gateway.tcl | 3 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_muc_captcha.tcl | 5 | 2 / 3 / 0 | 2 / 0 / 3 | 2 / 3 / 0 | 2 / 3 / 0 | 2 / 0 / 3 |
| test_muc_config.tcl | 5 | 5 / 0 / 0 | 5 / 0 / 0 | 4 / 1 / 0 | 4 / 1 / 0 | 5 / 0 / 0 |
| test_muc_edit.tcl | 4 | 4 / 0 / 0 | 4 / 0 / 0 | 2 / 2 / 0 | 4 / 0 / 0 | 4 / 0 / 0 |
| test_muc_ghost.tcl | 5 | 0 / 5 / 0 | 0 / 0 / 5 | 0 / 5 / 0 | 0 / 5 / 0 | 0 / 0 / 5 |
| test_muc_hats.tcl | 3 | 0 / 3 / 0 | 3 / 0 / 0 | 1 / 2 / 0 | 0 / 3 / 0 | 3 / 0 / 0 |
| test_muc_invite.tcl | 11 | 9 / 2 / 0 | 10 / 1 / 0 | 9 / 2 / 0 | 8 / 3 / 0 | 11 / 0 / 0 |
| test_muc_membership.tcl | 2 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_muc_mention.tcl | 4 | 4 / 0 / 0 | 3 / 1 / 0 | 0 / 4 / 0 | 0 / 4 / 0 | 4 / 0 / 0 |
| test_muc_moderation.tcl | 10 | 10 / 0 / 0 | 10 / 0 / 0 | 10 / 0 / 0 | 10 / 0 / 0 | 10 / 0 / 0 |
| test_muc_own_nick.tcl | 5 | 5 / 0 / 0 | 5 / 0 / 0 | 3 / 2 / 0 | 4 / 1 / 0 | 5 / 0 / 0 |
| test_muc_own_presence.tcl | 2 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_muc_readers.tcl | 3 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_muc_rejoin.tcl | 18 | 18 / 0 / 0 | 18 / 0 / 0 | 18 / 0 / 0 | 18 / 0 / 0 | 18 / 0 / 0 |
| test_muc_removal.tcl | 3 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_muc_server_joins.tcl | 15 | 0 / 0 / 15 | 0 / 0 / 15 | 0 / 0 / 15 | 0 / 0 / 15 | 0 / 0 / 15 |
| test_mucservice.tcl | 6 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 |
| test_mucsub.tcl | 14 | 0 / 14 / 0 | 14 / 0 / 0 | 0 / 14 / 0 | 0 / 14 / 0 | 14 / 0 / 0 |
| test_mute_sync.tcl | 2 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_mux_create.tcl | 2 | 0 / 0 / 2 | 0 / 0 / 2 | 0 / 0 / 2 | 0 / 0 / 2 | 0 / 0 / 2 |
| test_mux_mls_create.tcl | 6 | 0 / 0 / 6 | 0 / 0 / 6 | 0 / 0 / 6 | 0 / 0 / 6 | 0 / 0 / 6 |
| test_mux_omemo.tcl | 7 | 0 / 0 / 7 | 0 / 0 / 7 | 0 / 0 / 7 | 0 / 0 / 7 | 0 / 0 / 7 |
| test_mux_subreq.tcl | 1 | 0 / 0 / 1 | 0 / 0 / 1 | 0 / 0 / 1 | 0 / 0 / 1 | 0 / 0 / 1 |
| test_oauth.tcl | 12 | 8 / 4 / 0 | 4 / 8 / 0 | 0 / 12 / 0 | 0 / 12 / 0 | 12 / 0 / 0 |
| test_omemo.tcl | 11 | 11 / 0 / 0 | 11 / 0 / 0 | 11 / 0 / 0 | 11 / 0 / 0 | 11 / 0 / 0 |
| test_omemo2_interop.tcl | 22 | 0 / 0 / 22 | 0 / 0 / 22 | 0 / 0 / 22 | 0 / 0 / 22 | 0 / 0 / 22 |
| test_omemo_link.tcl | 1 | 1 / 0 / 0 | 1 / 0 / 0 | 0 / 1 / 0 | 0 / 1 / 0 | 1 / 0 / 0 |
| test_omemo_peers.tcl | 2 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_omemo_trust_start.tcl | 2 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_otr.tcl | 7 | 7 / 0 / 0 | 7 / 0 / 0 | 7 / 0 / 0 | 5 / 2 / 0 | 7 / 0 / 0 |
| test_own_notify.tcl | 5 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 |
| test_people_directory.tcl | 3 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_pep_access.tcl | 4 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 3 / 1 / 0 | 4 / 0 / 0 |
| test_pep_statuses.tcl | 8 | 8 / 0 / 0 | 8 / 0 / 0 | 8 / 0 / 0 | 8 / 0 / 0 | 8 / 0 / 0 |
| test_pins_sync.tcl | 4 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 |
| test_polls.tcl | 4 | 4 / 0 / 0 | 4 / 0 / 0 | 0 / 4 / 0 | 4 / 0 / 0 | 4 / 0 / 0 |
| test_profilestyle.tcl | 4 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 |
| test_pte_reseal.tcl | 2 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_pubsub_generic.tcl | 2 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_push.tcl | 4 | 4 / 0 / 0 | 4 / 0 / 0 | 0 / 4 / 0 | 4 / 0 / 0 | 4 / 0 / 0 |
| test_push_public.tcl | 4 | 4 / 0 / 0 | 4 / 0 / 0 | 1 / 3 / 0 | 4 / 0 / 0 | 4 / 0 / 0 |
| test_reactions.tcl | 5 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 4 / 1 / 0 | 5 / 0 / 0 |
| test_receipts.tcl | 4 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 |
| test_register.tcl | 6 | 3 / 3 / 0 | 6 / 0 / 0 | 0 / 6 / 0 | 0 / 6 / 0 | 6 / 0 / 0 |
| test_register_invite.tcl | 3 | 2 / 1 / 0 | 2 / 1 / 0 | 1 / 2 / 0 | 1 / 2 / 0 | 3 / 0 / 0 |
| test_replies.tcl | 6 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 |
| test_retraction.tcl | 8 | 7 / 1 / 0 | 8 / 0 / 0 | 7 / 1 / 0 | 7 / 1 / 0 | 8 / 0 / 0 |
| test_room_resume.tcl | 1 | 0 / 1 / 0 | 1 / 0 / 0 | 0 / 1 / 0 | 0 / 1 / 0 | 1 / 0 / 0 |
| test_roster.tcl | 2 | 2 / 0 / 0 | 2 / 0 / 0 | 1 / 1 / 0 | 0 / 2 / 0 | 2 / 0 / 0 |
| test_schedule.tcl | 6 | 1 / 0 / 5 | 1 / 0 / 5 | 1 / 0 / 5 | 1 / 0 / 5 | 1 / 0 / 5 |
| test_selfchat.tcl | 1 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 |
| test_shared_pins.tcl | 6 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 |
| test_sm_window.tcl | 2 | 1 / 0 / 1 | 1 / 0 / 1 | 1 / 0 / 1 | 1 / 0 / 1 | 1 / 0 / 1 |
| test_spaces.tcl | 3 | 1 / 2 / 0 | 3 / 0 / 0 | 1 / 2 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_special_jids.tcl | 3 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_stickers.tcl | 8 | 0 / 0 / 8 | 0 / 0 / 8 | 0 / 0 / 8 | 0 / 0 / 8 | 0 / 0 / 8 |
| test_stories.tcl | 2 | 0 / 0 / 2 | 0 / 0 / 2 | 0 / 0 / 2 | 0 / 0 / 2 | 0 / 0 / 2 |
| test_strangers.tcl | 4 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 |
| test_stream_caps.tcl | 2 | 0 / 0 / 2 | 0 / 0 / 2 | 0 / 0 / 2 | 0 / 0 / 2 | 0 / 0 / 2 |
| test_subscription_one_action.tcl | 1 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 |
| test_tags.tcl | 3 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_tier_keep.tcl | 7 | 7 / 0 / 0 | 7 / 0 / 0 | 2 / 5 / 0 | 5 / 2 / 0 | 7 / 0 / 0 |
| test_two_devices.tcl | 4 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 3 / 1 / 0 | 4 / 0 / 0 |
| test_vcard4.tcl | 6 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 |
| test_webxdc.tcl | 1 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 |
| **total** | **748** | **453 / 51 / 244** | **482 / 14 / 252** | **393 / 120 / 235** | **394 / 121 / 233** | **495 / 0 / 253** |

Dead cases, marked off every server: none.
<!-- /stats:rigs -->

## Measured

The last recorded run of every rig (`tests/servers/sharded.sh`, then
`make stats RIG_LOGS=_build/shards`). Its first table is the README's rig
table.

<!-- stats:rigs-measured -->
Measured on 2026-11-28 at commit `a5c12d68` by tests/servers/sharded.sh: Prosody 1 rig, ejabberd 1 rig.

| server | passed | failed | skipped |
|---|---:|---:|---:|
| Prosody | 77 | 0 | 23 |
| ejabberd | 92 | 0 | 8 |

Per suite (passed / failed / skipped), with what the skips named:

| suite | Prosody | ejabberd |
|---|---|---|
| test_catchup_rooms.tcl | 6 / 0 / 1 (notProsody 1) | 7 / 0 / 0 |
| test_chatstyle.tcl | 1 / 0 / 1 (personalStorageService 1) | 1 / 0 / 1 (personalStorageService 1) |
| test_file.tcl | 9 / 0 / 0 | 9 / 0 / 0 |
| test_flaky_send.tcl | 18 / 0 / 0 | 18 / 0 / 0 |
| test_identify.tcl | 6 / 0 / 0 | 6 / 0 / 0 |
| test_mls.tcl | 0 / 0 / 7 (mlsBuilt 7) | 0 / 0 / 7 (mlsBuilt 7) |
| test_muc_readers.tcl | 3 / 0 / 0 | 3 / 0 / 0 |
| test_muc_rejoin.tcl | 25 / 0 / 0 | 25 / 0 / 0 |
| test_mucsub.tcl | 0 / 0 / 14 (notProsody 14) | 14 / 0 / 0 |
| test_mute_sync.tcl | 2 / 0 / 0 | 2 / 0 / 0 |
| test_profilestyle.tcl | 4 / 0 / 0 | 4 / 0 / 0 |
| test_tags.tcl | 3 / 0 / 0 | 3 / 0 / 0 |

Skipped on every rig measured (8):

- `test_chatstyle.tcl` chatstyle-int-picture-travels (Prosody: personalStorageService; ejabberd: personalStorageService)
- `test_mls.tcl` mls-int-a-device-away-during-the-enable-joins-from-the-archives (Prosody: mlsBuilt; ejabberd: mlsBuilt)
- `test_mls.tcl` mls-int-a-device-that-left-and-came-back-is-added-again (Prosody: mlsBuilt; ejabberd: mlsBuilt)
- `test_mls.tcl` mls-int-a-file-goes-up-encrypted-and-only-inside (Prosody: mlsBuilt; ejabberd: mlsBuilt)
- `test_mls.tcl` mls-int-a-key-package-item-is-readable-by-a-non-contact (Prosody: mlsBuilt; ejabberd: mlsBuilt)
- `test_mls.tcl` mls-int-a-new-device's-hello-is-answered-once (Prosody: mlsBuilt; ejabberd: mlsBuilt)
- `test_mls.tcl` mls-int-enable-the-room-relays-the-commit-and-both-read (Prosody: mlsBuilt; ejabberd: mlsBuilt)
- `test_mls.tcl` mls-int-the-member's-early-hello-takes-nobody-out-after-the-idle-time (Prosody: mlsBuilt; ejabberd: mlsBuilt)

Failed in this run: none.
<!-- /stats:rigs-measured -->
