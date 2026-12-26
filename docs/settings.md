# Settings

Set at run time with `setting set`, read with `setting get`; kept in the
installation's store:

```json
["setting", "set", {"key": "message_max_kib", "value": "512"}, 1]
```

Those marked *account* also take `acc`, for one account alone. Yes/no
settings are `1` and `0`.

## Privacy

| key | default | what it does |
|---|---|---|
| `messages_from_strangers` | 0 | accept messages from people who are not contacts (*account*) |
| `calls_from_strangers` | as messages | let strangers ring (*account*) |
| `send_chat_markers` | 1 | send read receipts (*account*) |
| `room_markers_public` | 0 | send them to public rooms too (*account*) |
| `send_chat_states` | 1 | send "typing" (*account*) |
| `send_idle`, `contacts_first` | 1, 0 | carried for the app: idle time, ask to be added before writing (*account*) |
| `privacy_local` | 0 | do not share these choices with the account's other devices (*account*) |
| `room_presence_status` | 1 | show status text and idle time in rooms |
| `ice_relay_only` | 0 | calls through TURN only, so the other side does not see the address |
| `software_version_private` | 1 | do not tell the software version |
| `software_info_public` | 0 | tell the software and system in service discovery |

## Encryption

| key | default | what it does |
|---|---|---|
| `omemo.blind_trust` | 1 | trust a contact's new devices until one is verified (*account*) |
| `omemo.device_label` | client's name | name of this device (*account*) |
| `openpgp_enabled` | 0 | OpenPGP (*account*) |
| `chatmail_enabled` | 0 | Delta Chat through a mail gateway (*account*) |
| `otr_enabled` | 1 | OTR secret chats |
| `mtproto_enabled` | 1 | Telegram-style secret chats |
| `olm_enabled` | 1 | Matrix encryption (`matrix_e2e_enabled` before 1.5-rc3, still taken) |
| `matrix_encrypt_dms` | 1 | encrypt new Matrix direct chats |
| `legacy_file_metadata` | 0 | show a file's name, size and type outside OMEMO 0.3 |
| `retract_hint` | 1 | tell the server that a message was retracted (*account*) |
| `keep_attachments_decrypted` | 0 | keep downloaded files unencrypted on disk |

A protocol that is not built in stays off whatever its setting says.

## Messages and files

| key | default | what it does |
|---|---|---|
| `message_max_kib` | 256 | largest message read, in KiB (10 to 1024, 0 for 1 MiB) |
| `first_sync_days` | 30 | how many days of history a new account reads |
| `preserve_history` | 1 | keep earlier versions of edited messages; 0 deletes them |
| `edit_attention_minutes` | 60 | an edit later than this marks the message unread; 0 is off |
| `edit_attention_percent` | 30 | so does one that changes more of the text than this; 0 is off |
| `muc_legacy_mentions` | 0 | our nick anywhere in a room message is a mention |
| `link_previews` | `sender` | `never`, `sender` (show what others send), `always` (make them too) |
| `attachment_autofetch` | `contacts` | download files from `contacts`, `anyone` or `never` |
| `attachment_autofetch_stickers` | `contacts` | the same for stickers |
| `attachment_autofetch_max` | 5242880 | largest file downloaded by itself, in bytes |
| `attachment_autofetch_foreign` | 0 | also from servers other than our own |
| `file_transfer_p2p` | 0 | send files directly first |
| `file_direct_fallback` | 1 | send directly when the upload fails |
| `file_transfer_ports` | any | ports for direct transfers, `lo-hi` |
| `profile_styles` | 1 | show contacts' avatars, moods and activities |
| `tune_notify` | 1 | show what contacts listen to (*account*) |

## Notifications and calls

| key | default | what it does |
|---|---|---|
| `notify_delay_ms` | 500 | wait this long for a read on another device |
| `notify_grace_ms` | 120000 | stay quiet this long after activity on another device |
| `push_mute_debounce_ms` | 2000 | wait before telling the server of a changed mute |
| `offer_timeout` | 60 | how long a call rings, in seconds |
| `video_camera` | system's | camera for calls |

## Connection and debugging

| key | default | what it does |
|---|---|---|
| `happy_eyeballs` | 1 | try several servers at once |
| `iap` | 0 | send the sign-in in one go when reconnecting |
| `tls_ca_file` | none | an additional CA file |
| `language` | system's | language told to the server |
| `matrix_rtc_private_focus` | 0 | allow Matrix call servers on private addresses, for tests |
| `xml_console_backlog` | 0 | how many stanzas the XML console keeps |

## Set elsewhere

Proxy, Tor, I2P, the server's address and SASL2 are set per account
(`account add`, `account set`). So is `resource`, for those who want to name
it themselves; with Bind 2 the server adds an end of its own to the name.

Directories, the media backend and other start options are arguments of
`tacky_create` ([using.md](using.md)); what is built in is chosen
with the options under [Building](../README.md#building). The full description of each
setting is in the [handbook](../HANDBOOK.md#setting).

What an app offers on its own, its look for instance, is in that app's
documentation.
