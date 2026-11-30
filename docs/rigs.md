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

| suite | cases | Prosody | ejabberd | MongooseIM | Openfire | pod |
|---|---:|---:|---:|---:|---:|---:|
| test_account_password.tcl | 4 | 3 / 1 / 0 | 4 / 0 / 0 | 2 / 2 / 0 | 2 / 2 / 0 | 4 / 0 / 0 |
| test_album.tcl | 9 | 0 / 0 / 9 | 0 / 0 / 9 | 0 / 1 / 8 | 0 / 1 / 8 | 0 / 0 / 9 |
| test_anonymous.tcl | 7 | 0 / 1 / 6 | 0 / 0 / 7 | 0 / 1 / 6 | 0 / 1 / 6 | 0 / 0 / 7 |
| test_apps.tcl | 3 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_avatar.tcl | 12 | 12 / 0 / 0 | 12 / 0 / 0 | 12 / 0 / 0 | 11 / 1 / 0 | 12 / 0 / 0 |
| test_avatar_offline.tcl | 1 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 |
| test_blocking.tcl | 4 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 3 / 1 / 0 | 4 / 0 / 0 |
| test_bookmarks.tcl | 5 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 |
| test_bookmarks_autojoin.tcl | 10 | 10 / 0 / 0 | 10 / 0 / 0 | 10 / 0 / 0 | 10 / 0 / 0 | 10 / 0 / 0 |
| test_calls.tcl | 12 | 0 / 0 / 12 | 0 / 0 / 12 | 0 / 0 / 12 | 0 / 0 / 12 | 0 / 0 / 12 |
| test_calls_crossversion.tcl | 10 | 0 / 0 / 10 | 0 / 0 / 10 | 0 / 0 / 10 | 0 / 0 / 10 | 0 / 0 / 10 |
| test_calls_elsewhere.tcl | 17 | 14 / 1 / 2 | 15 / 0 / 2 | 14 / 1 / 2 | 14 / 1 / 2 | 15 / 0 / 2 |
| test_caps2.tcl | 2 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_carbons.tcl | 5 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 |
| test_catchup.tcl | 5 | 4 / 1 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 |
| test_catchup_history.tcl | 20 | 13 / 0 / 7 | 13 / 0 / 7 | 13 / 0 / 7 | 13 / 1 / 6 | 13 / 0 / 7 |
| test_catchup_rooms.tcl | 7 | 4 / 1 / 2 | 5 / 0 / 2 | 4 / 1 / 2 | 1 / 6 / 0 | 5 / 0 / 2 |
| test_chat_unread.tcl | 1 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 |
| test_chatstates.tcl | 5 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 |
| test_clients.tcl | 6 | 0 / 0 / 6 | 0 / 0 / 6 | 0 / 6 / 0 | 0 / 6 / 0 | 0 / 0 / 6 |
| test_clock_skew.tcl | 3 | 2 / 0 / 1 | 2 / 0 / 1 | 2 / 0 / 1 | 2 / 0 / 1 | 2 / 0 / 1 |
| test_component.tcl | 6 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 5 / 1 / 0 | 6 / 0 / 0 |
| test_component_lease.tcl | 3 | 2 / 1 / 0 | 2 / 1 / 0 | 1 / 2 / 0 | 1 / 2 / 0 | 3 / 0 / 0 |
| test_connection.tcl | 12 | 12 / 0 / 0 | 12 / 0 / 0 | 12 / 0 / 0 | 12 / 0 / 0 | 12 / 0 / 0 |
| test_connection_interrupts.tcl | 17 | 14 / 0 / 3 | 14 / 0 / 3 | 14 / 0 / 3 | 14 / 0 / 3 | 14 / 0 / 3 |
| test_corrections.tcl | 7 | 7 / 0 / 0 | 7 / 0 / 0 | 6 / 1 / 0 | 6 / 1 / 0 | 7 / 0 / 0 |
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
| test_groupcall_omemo.tcl | 5 | 0 / 0 / 5 | 0 / 0 / 5 | 0 / 0 / 5 | 0 / 0 / 5 | 0 / 0 / 5 |
| test_groupcall_video.tcl | 10 | 0 / 0 / 10 | 0 / 0 / 10 | 0 / 0 / 10 | 0 / 0 / 10 | 0 / 0 / 10 |
| test_history.tcl | 4 | 0 / 0 / 4 | 0 / 0 / 4 | 0 / 0 / 4 | 0 / 0 / 4 | 0 / 0 / 4 |
| test_identify.tcl | 6 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 |
| test_interop_dino.tcl | 8 | 0 / 0 / 8 | 0 / 0 / 8 | 0 / 0 / 8 | 0 / 0 / 8 | 0 / 0 / 8 |
| test_interop_movim.tcl | 3 | 0 / 0 / 3 | 0 / 0 / 3 | 0 / 0 / 3 | 0 / 0 / 3 | 0 / 0 / 3 |
| test_jinglefile_jet2.tcl | 2 | 0 / 0 / 2 | 0 / 0 / 2 | 0 / 0 / 2 | 0 / 0 / 2 | 0 / 0 / 2 |
| test_jinglefile_p2p.tcl | 7 | 2 / 0 / 5 | 2 / 0 / 5 | 2 / 0 / 5 | 2 / 0 / 5 | 2 / 0 / 5 |
| test_jinglefile_s5b.tcl | 3 | 0 / 0 / 3 | 0 / 0 / 3 | 0 / 0 / 3 | 0 / 0 / 3 | 0 / 0 / 3 |
| test_matrix_gateway.tcl | 13 | 13 / 0 / 0 | 13 / 0 / 0 | 13 / 0 / 0 | 13 / 0 / 0 | 13 / 0 / 0 |
| test_matrix_key_backup.tcl | 3 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 | 3 / 0 / 0 |
| test_mds.tcl | 6 | 6 / 0 / 0 | 6 / 0 / 0 | 2 / 4 / 0 | 1 / 5 / 0 | 6 / 0 / 0 |
| test_megolm_dm.tcl | 9 | 0 / 0 / 9 | 0 / 0 / 9 | 0 / 0 / 9 | 0 / 0 / 9 | 0 / 0 / 9 |
| test_megolm_keys.tcl | 10 | 0 / 0 / 10 | 0 / 0 / 10 | 0 / 0 / 10 | 0 / 0 / 10 | 0 / 0 / 10 |
| test_megolm_mux.tcl | 9 | 0 / 0 / 9 | 0 / 0 / 9 | 0 / 0 / 9 | 0 / 0 / 9 | 0 / 0 / 9 |
| test_megolm_room.tcl | 4 | 0 / 0 / 4 | 0 / 0 / 4 | 0 / 0 / 4 | 0 / 0 / 4 | 0 / 0 / 4 |
| test_megolm_todevice.tcl | 4 | 0 / 0 / 4 | 0 / 0 / 4 | 0 / 0 / 4 | 0 / 0 / 4 | 0 / 0 / 4 |
| test_megolm_trust.tcl | 7 | 0 / 0 / 7 | 0 / 0 / 7 | 0 / 0 / 7 | 0 / 0 / 7 | 0 / 0 / 7 |
| test_megolm_voice.tcl | 12 | 0 / 0 / 12 | 0 / 0 / 12 | 0 / 0 / 12 | 0 / 0 / 12 | 0 / 0 / 12 |
| test_message.tcl | 14 | 14 / 0 / 0 | 13 / 1 / 0 | 14 / 0 / 0 | 11 / 3 / 0 | 14 / 0 / 0 |
| test_message_delete.tcl | 1 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 0 / 1 / 0 | 1 / 0 / 0 |
| test_microblog.tcl | 5 | 5 / 0 / 0 | 5 / 0 / 0 | 0 / 5 / 0 | 2 / 3 / 0 | 5 / 0 / 0 |
| test_mood_geoloc.tcl | 7 | 7 / 0 / 0 | 7 / 0 / 0 | 3 / 4 / 0 | 2 / 5 / 0 | 7 / 0 / 0 |
| test_mtproto_gateway.tcl | 4 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 |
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
| test_mux_omemo.tcl | 7 | 0 / 0 / 7 | 0 / 0 / 7 | 0 / 0 / 7 | 0 / 0 / 7 | 0 / 0 / 7 |
| test_mux_perms.tcl | 1 | 0 / 0 / 1 | 0 / 0 / 1 | 0 / 0 / 1 | 0 / 0 / 1 | 0 / 0 / 1 |
| test_mux_subreq.tcl | 1 | 0 / 0 / 1 | 0 / 0 / 1 | 0 / 0 / 1 | 0 / 0 / 1 | 0 / 0 / 1 |
| test_mux_voice.tcl | 20 | 0 / 0 / 20 | 0 / 0 / 20 | 0 / 0 / 20 | 0 / 0 / 20 | 0 / 0 / 20 |
| test_mux_voice_peer.tcl | 1 | 0 / 0 / 1 | 0 / 0 / 1 | 0 / 0 / 1 | 0 / 0 / 1 | 0 / 0 / 1 |
| test_oauth.tcl | 12 | 8 / 4 / 0 | 4 / 8 / 0 | 0 / 12 / 0 | 0 / 12 / 0 | 12 / 0 / 0 |
| test_omemo.tcl | 11 | 11 / 0 / 0 | 11 / 0 / 0 | 11 / 0 / 0 | 11 / 0 / 0 | 11 / 0 / 0 |
| test_omemo2_interop.tcl | 22 | 0 / 0 / 22 | 0 / 0 / 22 | 0 / 0 / 22 | 0 / 0 / 22 | 0 / 0 / 22 |
| test_omemo_link.tcl | 1 | 1 / 0 / 0 | 1 / 0 / 0 | 0 / 1 / 0 | 0 / 1 / 0 | 1 / 0 / 0 |
| test_omemo_peers.tcl | 2 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_omemo_trust_start.tcl | 2 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| test_otr.tcl | 7 | 7 / 0 / 0 | 7 / 0 / 0 | 7 / 0 / 0 | 5 / 2 / 0 | 7 / 0 / 0 |
| test_own_notify.tcl | 5 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 | 5 / 0 / 0 |
| test_pep_access.tcl | 4 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 3 / 1 / 0 | 4 / 0 / 0 |
| test_pep_statuses.tcl | 8 | 8 / 0 / 0 | 8 / 0 / 0 | 8 / 0 / 0 | 8 / 0 / 0 | 8 / 0 / 0 |
| test_polls.tcl | 4 | 4 / 0 / 0 | 4 / 0 / 0 | 0 / 4 / 0 | 4 / 0 / 0 | 4 / 0 / 0 |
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
| test_strangers.tcl | 4 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 |
| test_stream_caps.tcl | 2 | 0 / 0 / 2 | 0 / 0 / 2 | 0 / 0 / 2 | 0 / 0 / 2 | 0 / 0 / 2 |
| test_subscription_one_action.tcl | 1 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 |
| test_sync_store.tcl | 6 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 |
| test_tier_keep.tcl | 7 | 7 / 0 / 0 | 7 / 0 / 0 | 2 / 5 / 0 | 5 / 2 / 0 | 7 / 0 / 0 |
| test_two_devices.tcl | 4 | 4 / 0 / 0 | 4 / 0 / 0 | 4 / 0 / 0 | 3 / 1 / 0 | 4 / 0 / 0 |
| test_vcard4.tcl | 6 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 | 6 / 0 / 0 |
| test_webxdc.tcl | 1 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 | 1 / 0 / 0 |
| **total** | **757** | **433 / 45 / 279** | **456 / 14 / 287** | **374 / 113 / 270** | **374 / 115 / 268** | **469 / 0 / 288** |

Dead cases, marked off every server: none.
<!-- /stats:rigs -->

## Measured

The last recorded run of every rig (`tests/servers/sharded.sh`, then
`make stats RIG_LOGS=_build/shards`). Its first table is the README's rig
table.

<!-- stats:rigs-measured -->
Measured on 2026-11-30 at commit `3884429b` by tests/servers/sharded.sh: Prosody 4 rigs, ejabberd 4 rigs.

| server | passed | failed | skipped |
|---|---:|---:|---:|
| Prosody | 655 | 3 | 120 |
| ejabberd | 682 | 14 | 82 |

Per suite (passed / failed / skipped), with what the skips named:

| suite | Prosody | ejabberd |
|---|---|---|
| test_account_password.tcl | 3 / 0 / 1 (notProsody 1) | 4 / 0 / 0 |
| test_album.tcl | 9 / 0 / 0 | 9 / 0 / 0 |
| test_anonymous.tcl | 1 / 0 / 6 (anonymousPowRig 1, anonymousRig 4, anonymousSasl2Rig 1) | 4 / 0 / 3 (anonymousPowRig 1, anonymousSasl2Rig 1, noAnonymousRig 1) |
| test_apps.tcl | 3 / 0 / 0 | 3 / 0 / 0 |
| test_avatar.tcl | 12 / 0 / 0 | 12 / 0 / 0 |
| test_avatar_offline.tcl | 1 / 0 / 0 | 1 / 0 / 0 |
| test_blocking.tcl | 4 / 0 / 0 | 4 / 0 / 0 |
| test_bookmarks.tcl | 5 / 0 / 0 | 5 / 0 / 0 |
| test_bookmarks_autojoin.tcl | 10 / 0 / 0 | 10 / 0 / 0 |
| test_calls.tcl | 11 / 0 / 1 (turnRig 1) | 12 / 0 / 0 |
| test_calls_crossversion.tcl | 0 / 0 / 10 (crossPeer 10) | 0 / 0 / 10 (crossPeer 10) |
| test_calls_elsewhere.tcl | 16 / 0 / 1 (notProsody 1) | 17 / 0 / 0 |
| test_caps2.tcl | 2 / 0 / 0 | 2 / 0 / 0 |
| test_carbons.tcl | 5 / 0 / 0 | 5 / 0 / 0 |
| test_catchup.tcl | 4 / 0 / 1 (notProsody 1) | 5 / 0 / 0 |
| test_catchup_history.tcl | 20 / 0 / 0 | 20 / 0 / 0 |
| test_catchup_rooms.tcl | 6 / 0 / 1 (notProsody 1) | 7 / 0 / 0 |
| test_chat_unread.tcl | 1 / 0 / 0 | 1 / 0 / 0 |
| test_chatstates.tcl | 5 / 0 / 0 | 5 / 0 / 0 |
| test_clients.tcl | 6 / 0 / 0 | 6 / 0 / 0 |
| test_clock_skew.tcl | 3 / 0 / 0 | 3 / 0 / 0 |
| test_component.tcl | 6 / 0 / 0 | 6 / 0 / 0 |
| test_component_lease.tcl | 2 / 0 / 1 (notProsody 1) | 2 / 0 / 1 (notEjabberd 1) |
| test_connection.tcl | 12 / 0 / 0 | 11 / 1 / 0 |
| test_connection_interrupts.tcl | 15 / 0 / 2 (separateBind 1, serverCsi 1) | 15 / 0 / 2 (noServerCsi 1, separateBind 1) |
| test_corrections.tcl | 7 / 0 / 0 | 7 / 0 / 0 |
| test_delay.tcl | 3 / 0 / 0 | 3 / 0 / 0 |
| test_entity_answers.tcl | 7 / 0 / 0 | 7 / 0 / 0 |
| test_ephemeral.tcl | 6 / 0 / 0 | 6 / 0 / 0 |
| test_fast.tcl | 6 / 0 / 0 | 6 / 0 / 0 |
| test_file.tcl | 9 / 0 / 0 | 8 / 1 / 0 |
| test_file_senders.tcl | 1 / 0 / 0 | 1 / 0 / 0 |
| test_flaky_send.tcl | 18 / 0 / 0 | 18 / 0 / 0 |
| test_gateway_register.tcl | 1 / 0 / 0 | 1 / 0 / 0 |
| test_gateway_upload.tcl | 3 / 0 / 0 | 3 / 0 / 0 |
| test_groupcall.tcl | 31 / 0 / 0 | 29 / 1 / 1 (withServer 1) |
| test_groupcall_omemo.tcl | 5 / 0 / 0 | 5 / 0 / 0 |
| test_groupcall_video.tcl | 10 / 0 / 0 | 10 / 0 / 0 |
| test_history.tcl | 4 / 0 / 0 | 4 / 0 / 0 |
| test_identify.tcl | 6 / 0 / 0 | 6 / 0 / 0 |
| test_interop_dino.tcl | 0 / 0 / 8 (withServer 8) | 0 / 0 / 8 (withServer 8) |
| test_interop_movim.tcl | 0 / 0 / 3 (withServer 3) | 0 / 0 / 3 (withServer 3) |
| test_jinglefile_jet2.tcl | 2 / 0 / 0 | 2 / 0 / 0 |
| test_jinglefile_p2p.tcl | 6 / 0 / 1 (turnRig 1) | 7 / 0 / 0 |
| test_jinglefile_s5b.tcl | 3 / 0 / 0 | 3 / 0 / 0 |
| test_matrix_gateway.tcl | 13 / 0 / 0 | 4 / 9 / 0 |
| test_matrix_key_backup.tcl | 3 / 0 / 0 | 3 / 0 / 0 |
| test_mds.tcl | 6 / 0 / 0 | 6 / 0 / 0 |
| test_megolm_dm.tcl | 8 / 0 / 1 (uploadOnDomain 1) | 8 / 0 / 1 (uploadOnDomain 1) |
| test_megolm_keys.tcl | 9 / 0 / 1 (claimRig 1) | 9 / 0 / 1 (claimRig 1) |
| test_megolm_mux.tcl | 0 / 0 / 9 (muxMegolm 9) | 0 / 0 / 9 (muxMegolm 9) |
| test_megolm_room.tcl | 4 / 0 / 0 | 4 / 0 / 0 |
| test_megolm_todevice.tcl | 4 / 0 / 0 | 4 / 0 / 0 |
| test_megolm_trust.tcl | 7 / 0 / 0 | 7 / 0 / 0 |
| test_megolm_voice.tcl | 0 / 0 / 12 (megolmVoiceRig 12) | 0 / 0 / 12 (megolmVoiceRig 12) |
| test_message.tcl | 14 / 0 / 0 | 13 / 0 / 1 (notEjabberd 1) |
| test_message_delete.tcl | 1 / 0 / 0 | 1 / 0 / 0 |
| test_microblog.tcl | 5 / 0 / 0 | 5 / 0 / 0 |
| test_mood_geoloc.tcl | 7 / 0 / 0 | 7 / 0 / 0 |
| test_mtproto_gateway.tcl | 4 / 0 / 0 | 4 / 0 / 0 |
| test_muc_captcha.tcl | 2 / 0 / 3 (notProsody 3) | 3 / 0 / 2 (roomPow 2) |
| test_muc_config.tcl | 5 / 0 / 0 | 5 / 0 / 0 |
| test_muc_edit.tcl | 4 / 0 / 0 | 4 / 0 / 0 |
| test_muc_ghost.tcl | 0 / 0 / 5 (notProsody 5) | 0 / 0 / 5 (roomPow 5) |
| test_muc_hats.tcl | 0 / 0 / 3 (notProsody 3) | 3 / 0 / 0 |
| test_muc_invite.tcl | 9 / 0 / 2 (notProsody 2) | 10 / 0 / 1 (notEjabberd 1) |
| test_muc_membership.tcl | 2 / 0 / 0 | 2 / 0 / 0 |
| test_muc_mention.tcl | 4 / 0 / 0 | 3 / 0 / 1 (notEjabberd 1) |
| test_muc_moderation.tcl | 10 / 0 / 0 | 10 / 0 / 0 |
| test_muc_own_nick.tcl | 5 / 0 / 0 | 5 / 0 / 0 |
| test_muc_own_presence.tcl | 2 / 0 / 0 | 2 / 0 / 0 |
| test_muc_readers.tcl | 3 / 0 / 0 | 3 / 0 / 0 |
| test_muc_rejoin.tcl | 25 / 0 / 0 | 25 / 0 / 0 |
| test_muc_removal.tcl | 3 / 0 / 0 | 3 / 0 / 0 |
| test_muc_server_joins.tcl | 10 / 0 / 5 (notProsody 5) | 9 / 0 / 6 (notEjabberd 6) |
| test_mucservice.tcl | 5 / 1 / 0 | 6 / 0 / 0 |
| test_mucsub.tcl | 0 / 0 / 14 (notProsody 14) | 14 / 0 / 0 |
| test_mute_sync.tcl | 2 / 0 / 0 | 2 / 0 / 0 |
| test_mux_create.tcl | 2 / 0 / 0 | 2 / 0 / 0 |
| test_mux_omemo.tcl | 5 / 0 / 2 (anonRig 1, s2sRig 1) | 6 / 0 / 1 (s2sRig 1) |
| test_mux_perms.tcl | 0 / 0 / 1 (muxSelfPerms 1) | 0 / 0 / 1 (muxSelfPerms 1) |
| test_mux_subreq.tcl | 1 / 0 / 0 | 1 / 0 / 0 |
| test_mux_voice.tcl | 18 / 0 / 2 (muxVoiceChat 2) | 18 / 0 / 2 (muxVoiceChat 2) |
| test_mux_voice_peer.tcl | 0 / 0 / 1 (muxVoicePeer 1) | 0 / 0 / 1 (muxVoicePeer 1) |
| test_oauth.tcl | 8 / 0 / 4 (notProsody 4) | 4 / 0 / 8 (notEjabberd 8) |
| test_omemo.tcl | 11 / 0 / 0 | 11 / 0 / 0 |
| test_omemo2_interop.tcl | 22 / 0 / 0 | 22 / 0 / 0 |
| test_omemo_link.tcl | 1 / 0 / 0 | 1 / 0 / 0 |
| test_omemo_peers.tcl | 2 / 0 / 0 | 2 / 0 / 0 |
| test_omemo_trust_start.tcl | 2 / 0 / 0 | 2 / 0 / 0 |
| test_otr.tcl | 6 / 1 / 0 | 6 / 1 / 0 |
| test_own_notify.tcl | 5 / 0 / 0 | 5 / 0 / 0 |
| test_pep_access.tcl | 4 / 0 / 0 | 4 / 0 / 0 |
| test_pep_statuses.tcl | 8 / 0 / 0 | 8 / 0 / 0 |
| test_polls.tcl | 4 / 0 / 0 | 4 / 0 / 0 |
| test_pte_reseal.tcl | 2 / 0 / 0 | 2 / 0 / 0 |
| test_pubsub_generic.tcl | 2 / 0 / 0 | 2 / 0 / 0 |
| test_push.tcl | 4 / 0 / 0 | 4 / 0 / 0 |
| test_push_public.tcl | 4 / 0 / 0 | 4 / 0 / 0 |
| test_reactions.tcl | 5 / 0 / 0 | 5 / 0 / 0 |
| test_receipts.tcl | 4 / 0 / 0 | 4 / 0 / 0 |
| test_register.tcl | 3 / 0 / 3 (notProsody 3) | 6 / 0 / 0 |
| test_register_invite.tcl | 2 / 0 / 1 (notProsody 1) | 2 / 0 / 1 (notEjabberd 1) |
| test_replies.tcl | 6 / 0 / 0 | 6 / 0 / 0 |
| test_retraction.tcl | 7 / 0 / 1 (notProsody 1) | 8 / 0 / 0 |
| test_room_resume.tcl | 0 / 0 / 4 (notProsody 4) | 4 / 0 / 0 |
| test_roster.tcl | 2 / 0 / 0 | 2 / 0 / 0 |
| test_schedule.tcl | 1 / 0 / 5 (scheduleServer 5) | 6 / 0 / 0 |
| test_selfchat.tcl | 1 / 0 / 0 | 1 / 0 / 0 |
| test_shared_pins.tcl | 6 / 0 / 0 | 6 / 0 / 0 |
| test_sm_window.tcl | 1 / 0 / 1 (smShaped 1) | 1 / 0 / 1 (smShaped 1) |
| test_spaces.tcl | 1 / 0 / 2 (notProsody 2) | 3 / 0 / 0 |
| test_special_jids.tcl | 3 / 0 / 0 | 3 / 0 / 0 |
| test_stickers.tcl | 7 / 1 / 0 | 7 / 1 / 0 |
| test_strangers.tcl | 4 / 0 / 0 | 4 / 0 / 0 |
| test_stream_caps.tcl | 0 / 0 / 2 (ejabberdOnly 2) | 2 / 0 / 0 |
| test_subscription_one_action.tcl | 1 / 0 / 0 | 1 / 0 / 0 |
| test_sync_store.tcl | 6 / 0 / 0 | 6 / 0 / 0 |
| test_tier_keep.tcl | 7 / 0 / 0 | 7 / 0 / 0 |
| test_two_devices.tcl | 4 / 0 / 0 | 4 / 0 / 0 |
| test_vcard4.tcl | 6 / 0 / 0 | 6 / 0 / 0 |
| test_webxdc.tcl | 1 / 0 / 0 | 1 / 0 / 0 |

Skipped on every rig measured (60):

- `test_anonymous.tcl` anonymous-int-signs-in-over-sasl2-with-bind-2 (Prosody: anonymousSasl2Rig; ejabberd: anonymousSasl2Rig)
- `test_anonymous.tcl` anonymous-int-solves-the-servers-proof-of-work (Prosody: anonymousPowRig; ejabberd: anonymousPowRig)
- `test_calls_crossversion.tcl` cx-int-from-peer (Prosody: crossPeer; ejabberd: crossPeer)
- `test_calls_crossversion.tcl` cx-int-peer-is-callable (Prosody: crossPeer; ejabberd: crossPeer)
- `test_calls_crossversion.tcl` cx-int-quit (Prosody: crossPeer; ejabberd: crossPeer)
- `test_calls_crossversion.tcl` cx-int-relay-only (Prosody: crossPeer; ejabberd: crossPeer)
- `test_calls_crossversion.tcl` cx-int-video (Prosody: crossPeer; ejabberd: crossPeer)
- `test_calls_crossversion.tcl` cx-int-voice (Prosody: crossPeer; ejabberd: crossPeer)
- `test_calls_crossversion.tcl` cx-int-voice-comes-back-after-a-udp-outage (Prosody: crossPeer; ejabberd: crossPeer)
- `test_calls_crossversion.tcl` cx-int-voice-heard-both-ways-after-a-udp-outage (Prosody: crossPeer; ejabberd: crossPeer)
- `test_calls_crossversion.tcl` cx-int-voice-heard-both-ways-after-a-udp-outage-host-pairs (Prosody: crossPeer; ejabberd: crossPeer)
- `test_calls_crossversion.tcl` cx-int-voice-omemo (Prosody: crossPeer; ejabberd: crossPeer)
- `test_connection_interrupts.tcl` auth-int-interrupt-004 (Prosody: separateBind; ejabberd: separateBind)
- `test_interop_dino.tcl` dino-first-call-fails-closed-by-default (Prosody: withServer && dinoRig; ejabberd: withServer && dinoRig)
- `test_interop_dino.tcl` dino-first-call-with-allow-clear (Prosody: withServer && dinoRig; ejabberd: withServer && dinoRig)
- `test_interop_dino.tcl` dino-joins-our-call (Prosody: withServer && dinoRig; ejabberd: withServer && dinoRig)
- `test_interop_dino.tcl` dino-omemo-chat-refuses-the-invite (Prosody: withServer && dinoRig; ejabberd: withServer && dinoRig)
- `test_interop_dino.tcl` dino-room-call-first-time-sealed (Prosody: withServer && dinoRig; ejabberd: withServer && dinoRig)
- `test_interop_dino.tcl` dino-starts-in-a-room (Prosody: withServer && dinoRig; ejabberd: withServer && dinoRig)
- `test_interop_dino.tcl` dino-three-way (Prosody: withServer && dinoRig; ejabberd: withServer && dinoRig)
- `test_interop_dino.tcl` dino-unsealed-asks-and-dino-leaves (Prosody: withServer && dinoRig; ejabberd: withServer && dinoRig)
- `test_interop_movim.tcl` movim-leg-refused-without-allow-clear (Prosody: withServer && movimRig; ejabberd: withServer && movimRig)
- `test_interop_movim.tcl` movim-starts-we-join (Prosody: withServer && movimRig; ejabberd: withServer && movimRig)
- `test_interop_movim.tcl` movim-three-way (Prosody: withServer && movimRig; ejabberd: withServer && movimRig)
- `test_megolm_dm.tcl` megolm-dm-image-preview (Prosody: uploadOnDomain; ejabberd: uploadOnDomain)
- `test_megolm_keys.tcl` megolm-keys-server-claim (Prosody: claimRig; ejabberd: claimRig)
- `test_megolm_mux.tcl` megolm-mux-channel (Prosody: muxMegolm; ejabberd: muxMegolm)
- `test_megolm_mux.tcl` megolm-mux-channel-item (Prosody: muxMegolm; ejabberd: muxMegolm)
- `test_megolm_mux.tcl` megolm-mux-legacy-fallback (Prosody: muxMegolm; ejabberd: muxMegolm)
- `test_megolm_mux.tcl` megolm-mux-legacy-lobby (Prosody: muxMegolm; ejabberd: muxMegolm)
- `test_megolm_mux.tcl` megolm-mux-legacy-omemo (Prosody: muxMegolm; ejabberd: muxMegolm)
- `test_megolm_mux.tcl` megolm-mux-no-to-device (Prosody: muxMegolm; ejabberd: muxMegolm)
- `test_megolm_mux.tcl` megolm-mux-omemo-refuses-megolm (Prosody: muxMegolm; ejabberd: muxMegolm)
- `test_megolm_mux.tcl` megolm-mux-refuses-omemo (Prosody: muxMegolm; ejabberd: muxMegolm)
- `test_megolm_mux.tcl` megolm-mux-refuses-plain (Prosody: muxMegolm; ejabberd: muxMegolm)
- `test_megolm_voice.tcl` megolm-voice-authenticated (Prosody: megolmVoiceRig; ejabberd: megolmVoiceRig)
- `test_megolm_voice.tcl` megolm-voice-blocked (Prosody: megolmVoiceRig; ejabberd: megolmVoiceRig)
- `test_megolm_voice.tcl` megolm-voice-build (Prosody: megolmVoiceRig; ejabberd: megolmVoiceRig)
- `test_megolm_voice.tcl` megolm-voice-chat (Prosody: megolmVoiceRig; ejabberd: megolmVoiceRig)
- `test_megolm_voice.tcl` megolm-voice-held (Prosody: megolmVoiceRig; ejabberd: megolmVoiceRig)
- `test_megolm_voice.tcl` megolm-voice-leave (Prosody: megolmVoiceRig; ejabberd: megolmVoiceRig)
- `test_megolm_voice.tcl` megolm-voice-newcomer (Prosody: megolmVoiceRig; ejabberd: megolmVoiceRig)
- `test_megolm_voice.tcl` megolm-voice-rejoin (Prosody: megolmVoiceRig; ejabberd: megolmVoiceRig)
- `test_megolm_voice.tcl` megolm-voice-resume (Prosody: megolmVoiceRig; ejabberd: megolmVoiceRig)
- `test_megolm_voice.tcl` megolm-voice-room (Prosody: megolmVoiceRig; ejabberd: megolmVoiceRig)
- `test_megolm_voice.tcl` megolm-voice-two (Prosody: megolmVoiceRig; ejabberd: megolmVoiceRig)
- `test_megolm_voice.tcl` megolm-voice-unpublished (Prosody: megolmVoiceRig; ejabberd: megolmVoiceRig)
- `test_muc_captcha.tcl` muc-captcha-int-ejabberd-join-and-follow-together (Prosody: notProsody; ejabberd: roomPow)
- `test_muc_captcha.tcl` muc-captcha-int-ejabberd-room-proof-of-work-is-solved (Prosody: notProsody; ejabberd: roomPow)
- `test_muc_ghost.tcl` muc-ghost-int-both-out (Prosody: notProsody; ejabberd: roomPow)
- `test_muc_ghost.tcl` muc-ghost-int-captcha-limiter-join-is-retried (Prosody: notProsody; ejabberd: roomPow)
- `test_muc_ghost.tcl` muc-ghost-int-mucsub-after-the-phone-leaves-fills-the-hole (Prosody: notProsody; ejabberd: roomPow)
- `test_muc_ghost.tcl` muc-ghost-int-pc-out-phone-in (Prosody: notProsody; ejabberd: roomPow)
- `test_muc_ghost.tcl` muc-ghost-int-unreflected-send-sends-the-pc-back-in (Prosody: notProsody; ejabberd: roomPow)
- `test_mux_omemo.tcl` mux-omemo-7 (Prosody: s2sRig; ejabberd: s2sRig)
- `test_mux_perms.tcl` mux-perms-1 (Prosody: muxSelfPerms; ejabberd: muxSelfPerms)
- `test_mux_voice.tcl` mux-voice-chat (Prosody: muxVoiceChat; ejabberd: muxVoiceChat)
- `test_mux_voice.tcl` mux-voice-chat-out (Prosody: muxVoiceChat; ejabberd: muxVoiceChat)
- `test_mux_voice_peer.tcl` mux-voice-peer (Prosody: muxVoicePeer; ejabberd: muxVoicePeer)
- `test_sm_window.tcl` sm-window-shaped-server (Prosody: smShaped; ejabberd: smShaped)

Failed in this run:

- Prosody `test_mucservice.tcl` mucservice-int-the-owner-sets-the-subject
- Prosody `test_otr.tcl` otr-int-secret-chat-beside-omemo-history
- Prosody `test_stickers.tcl` stickers-int-encrypted-sticker-goes-with-a-picture-fallback
- ejabberd `test_connection.tcl` stream-error-no-replay-loop
- ejabberd `test_file.tcl` file-int-omemo-slot-hides-the-name
- ejabberd `test_groupcall.tcl` groupcall-int-leave
- ejabberd `test_matrix_gateway.tcl` matrix-int-an-encrypted-dm-both-ways
- ejabberd `test_matrix_gateway.tcl` matrix-int-a-redaction-retracts-with-history
- ejabberd `test_matrix_gateway.tcl` matrix-int-a-file-from-bob-is-fetched-and-decrypted
- ejabberd `test_matrix_gateway.tcl` matrix-int-a-forward-is-what-was-said
- ejabberd `test_matrix_gateway.tcl` matrix-int-a-location-both-ways
- ejabberd `test_matrix_gateway.tcl` matrix-int-a-sticker-both-ways
- ejabberd `test_matrix_gateway.tcl` matrix-int-a-caption-is-the-files-body
- ejabberd `test_matrix_gateway.tcl` matrix-int-a-reaction-known-by-its-xmpp-id
- ejabberd `test_matrix_gateway.tcl` matrix-int-a-call-to-bob-in-the-encrypted-dm
- ejabberd `test_otr.tcl` otr-int-secret-chat-beside-omemo-history
- ejabberd `test_stickers.tcl` stickers-int-encrypted-sticker-goes-with-a-picture-fallback
<!-- /stats:rigs-measured -->
