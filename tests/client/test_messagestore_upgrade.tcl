# The message store over a file brought up from each version it can start
# at (storage.tcl Migrate): the v3 -> v4 step and the omemo_profiles column
# added after the steps, and the notice (1.0.0-beta4) and location
# (1.0.0-beta8) columns added the same way, must leave every starting point
# able to store a row with its OMEMO versions, a location row, a notice and
# a run of unreadable messages beside it.
package require tcltest
namespace import ::tcltest::*
package require tacky::xmpp::client

set up_dir [file join [::tcltest::temporaryDirectory] msupgrade-[pid]]
file mkdir $up_dir

# The schema reverted to what each starting point had, applied to a fresh
# file (as tests/tcl/test_storage_package.tcl builds them).
# chat_message_unread (since 1.1.16) names columns a v3 file has not got:
# it goes first, as it was not there, and Migrate makes it again.
set up_V3 {DROP TABLE message_revision;
           DROP TABLE chat_unreadable_msg;
           DROP INDEX chat_message_unread;
           DROP INDEX chat_message_unreadable;
           ALTER TABLE chat_message DROP COLUMN unreadable;
           ALTER TABLE chat_message DROP COLUMN unreadable_run;
           ALTER TABLE chat_message DROP COLUMN omemo_profiles;
           ALTER TABLE chat_message DROP COLUMN notice;
           ALTER TABLE chat_message DROP COLUMN location;
           PRAGMA user_version = 3}
set up_V2 {DROP TABLE chat_archive_mark;
           ALTER TABLE chat_message DROP COLUMN edited_clock;
           ALTER TABLE chat_message DROP COLUMN edited_after;
           ALTER TABLE message_reaction DROP COLUMN clock;
           ALTER TABLE message_reaction DROP COLUMN after_ts;
           PRAGMA user_version = 2}
set up_V1 {DROP TABLE message_patch; DROP TABLE message_alias;
           ALTER TABLE chat_message DROP COLUMN mentions;
           ALTER TABLE accounts DROP COLUMN fast_token_count;
           PRAGMA user_version = 1}
set up_starts [dict create \
    fresh {} \
    v1 [list $up_V3 $up_V2 $up_V1] \
    v3 [list $up_V3] \
    v3-with-omemo-profiles [list $up_V3 {ALTER TABLE chat_message ADD COLUMN omemo_profiles TEXT NOT NULL DEFAULT ''}] \
    v4-without-omemo-profiles [list {ALTER TABLE chat_message DROP COLUMN omemo_profiles}] \
    v4-without-notice [list {DROP INDEX chat_message_unread; ALTER TABLE chat_message DROP COLUMN notice}] \
    v4-without-location [list {ALTER TABLE chat_message DROP COLUMN location}] \
    v4 [list {DROP TABLE message_revision; PRAGMA user_version = 4}]]

# A store file at $start, opened by this build, with a message store on it.
proc up_open {start} {
    set path [file join $::up_dir $start.db]
    file delete -force $path
    if {$start ne "fresh"} {
        tacky_store create up_mk -path $path
        up_mk account_id juliet@example.com
        up_mk destroy
        sqlite3 up_raw $path
        foreach sql [dict get $::up_starts $start] { up_raw eval $sql }
        up_raw close
    }
    tacky_store create up_store -path $path
    tacky_messagestore create up_ms -store up_store \
        -account [up_store account_id juliet@example.com]
}

proc up_close {} {
    catch {up_ms destroy}
    catch {up_store destroy}
}

foreach start [dict keys $up_starts] {
    test messagestore-upgrade-$start-stores-versions-and-runs \
        "a store brought up from $start is at v5 and keeps a row's OMEMO versions beside a location row, a notice and a run row that have none" \
        -setup [list up_open $start] -cleanup up_close -body {
            set db [up_store db]
            up_ms store [list [dict create timestamp 999000 chat_jid alice@example.com \
                from_jid alice@example.com/phone body geo:1,2 server_id s0 own_id "" raw_xml "" \
                location [dict create lat 1.0 lon 2.0 accuracy "" text ""]]]
            up_ms store [list [dict create timestamp 1000000 chat_jid alice@example.com \
                from_jid alice@example.com/phone body hi server_id s1 own_id "" raw_xml "" \
                encryption omemo omemo_profiles v2]]
            up_ms store [list [dict create timestamp 1000200 chat_jid alice@example.com \
                notice [dict create type omemo_session jid alice@example.com device 7 \
                    profile legacy direction out]]]
            up_ms absorbUnreadable alice@example.com \
                [dict create timestamp 1000500 server_id s2 from_jid alice@example.com/phone] \
                not_for_us
            set rows [dict get [up_ms get latest alice@example.com] messages]
            list [$db onecolumn {PRAGMA user_version}] \
                [lmap m $rows { list [dict get $m content type] [dict getdef $m omemo_profiles ""] \
                    [dict getdef $m unreadable ""] }] \
                [up_ms unreadCount alice@example.com] \
                [dict get [up_ms lastMessage alice@example.com] content type]
        } -result {5 {{location {} {}} {text v2 {}} {omemo_session {} {}} {unreadable {} run}} 2 text}
}

test messagestore-upgrade-keeps-reactions-of-unknown-seal {a store from before reactions said who sealed them keeps its set, tells nothing of its seal, and a sealed one replaces it for good} \
    -setup {
        set path [file join $up_dir seal.db]
        file delete -force $path
        tacky_store create up_mk -path $path
        set a [up_mk account_id juliet@example.com]
        [up_mk db] eval {INSERT INTO chat_message (account_id, chat_jid, timestamp, body, server_id, encryption)
                         VALUES ($a, 'bob@example.com', 7, 'old', 's1', 'omemo');
                         INSERT INTO message_reaction (account_id, chat_jid, target_id, sender_id, sender_label, emojis, ts)
                         VALUES ($a, 'bob@example.com', 's1', 'bob@example.com', 'bob', '👍', 9);
                         ALTER TABLE message_reaction DROP COLUMN seal}
        up_mk destroy
        tacky_store create up_store -path $path
        tacky_messagestore create up_ms -store up_store -account $a
    } -cleanup up_close -body {
        set b bob@example.com
        set out [list [up_ms reactionsForMessage $b 7]]
        up_ms applyReaction $b s1 $b bob 0 🎉 5 server {} $b
        up_ms applyReaction $b s1 $b bob 0 🙈 99 server {} -
        lappend out [up_ms reactionsForMessage $b 7]
    } -result {{👍 {reactors bob mine 0}} {🎉 {reactors bob mine 0}}}

test messagestore-upgrade-keeps-a-test-builds-versions {a v3 store whose rows got omemo_profiles in place keeps them through the v3 -> v4 step} \
    -setup {
        set path [file join $up_dir kept.db]
        file delete -force $path
        tacky_store create up_mk -path $path
        set a [up_mk account_id juliet@example.com]
        [up_mk db] eval {INSERT INTO chat_message (account_id, chat_jid, timestamp, body, encryption)
                         VALUES ($a, 'alice@example.com', 7, 'old', 'omemo')}
        up_mk destroy
        sqlite3 up_raw $path
        up_raw eval $up_V3
        up_raw eval {ALTER TABLE chat_message ADD COLUMN omemo_profiles TEXT NOT NULL DEFAULT '';
                     UPDATE chat_message SET omemo_profiles = 'v2 legacy'}
        up_raw close
        tacky_store create up_store -path $path
        tacky_messagestore create up_ms -store up_store \
            -account [up_store account_id juliet@example.com]
    } -cleanup up_close -body {
        lmap m [dict get [up_ms get latest alice@example.com] messages] {
            list [dict get $m content body] [dict getdef $m omemo_profiles ""] [dict getdef $m unreadable ""]
        }
    } -result {{old {v2 legacy} {}}}

test messagestore-upgrade-a-1.0.5-store-gains-the-sticker-columns {a v5 store from before stickers gains chat_message's sticker columns and the pack tables in place, stays at v5, and keeps a sticker row} \
    -setup {
        set path [file join $up_dir stickers.db]
        file delete -force $path
        tacky_store create up_mk -path $path
        up_mk account_id juliet@example.com
        up_mk destroy
        sqlite3 up_raw $path
        up_raw eval {DROP TABLE sticker; DROP TABLE sticker_pack;
                     ALTER TABLE chat_message DROP COLUMN sticker;
                     ALTER TABLE chat_message DROP COLUMN sticker_pack}
        up_raw close
        tacky_store create up_store -path $path
        tacky_messagestore create up_ms -store up_store \
            -account [up_store account_id juliet@example.com]
    } -cleanup up_close -body {
        set db [up_store db]
        up_ms store [list [dict create timestamp 5 chat_jid alice@example.com \
            from_jid alice@example.com/phone body 😘 server_id s5 own_id "" raw_xml "" \
            sticker 1 sticker_pack P \
            attachments [list [dict create url https://h.example/k.png type image mime image/png name k.png]]]]
        set m [lindex [dict get [up_ms get latest alice@example.com] messages] 0]
        list [$db onecolumn {PRAGMA user_version}] \
            [$db onecolumn {SELECT count(*) FROM sqlite_master WHERE name IN ('sticker', 'sticker_pack')}] \
            [dict get $m sticker] [dict get $m sticker_pack] [dict get $m content type]
    } -result {5 2 1 P media}

test messagestore-upgrade-a-1.1.3-store-gains-silent {a v5 store from before 1.1.4 gains chat_message's silent column in place, stays at v5, and stores a silent row; no scheduled_message table is made (scheduled messages were removed in 1.4.0)} \
    -setup {
        set path [file join $up_dir silent.db]
        file delete -force $path
        tacky_store create up_mk -path $path
        up_mk account_id juliet@example.com
        up_mk destroy
        sqlite3 up_raw $path
        up_raw eval {ALTER TABLE chat_message DROP COLUMN silent}
        up_raw close
        tacky_store create up_store -path $path
        tacky_messagestore create up_ms -store up_store \
            -account [up_store account_id juliet@example.com]
    } -cleanup up_close -body {
        set db [up_store db]
        up_ms store [list [dict create timestamp 5 chat_jid alice@example.com \
            from_jid alice@example.com/phone body hush server_id s5 own_id "" raw_xml "" silent 1]]
        set m [lindex [dict get [up_ms get latest alice@example.com] messages] 0]
        list [$db onecolumn {PRAGMA user_version}] \
            [$db onecolumn {SELECT count(*) FROM sqlite_master WHERE name = 'scheduled_message'}] \
            [dict get $m silent]
    } -result {5 0 1}

# A store an earlier version (1.1.4 to 1.3) kept scheduled messages in:
# adoptScheduled moves them into the history once and drops the table. The
# one its scheduler released is sent; the one never taken fails `delivery`
# (a resend sends it now), the one whose file was not up fails `upload`
# with the file's path (retry_upload); nothing goes out on its own.
test messagestore-upgrade-scheduled-rows-move-into-the-history {an earlier version's scheduled_message rows move into the history (a released one sent, the others failed, never sent) and the table goes} \
    -setup {
        set path [file join $up_dir scheduled.db]
        file delete -force $path
        tacky_store create up_mk -path $path
        set acc [up_mk account_id juliet@example.com]
        up_mk destroy
        sqlite3 up_raw $path
        up_raw eval {CREATE TABLE scheduled_message (
            account_id INTEGER NOT NULL, chat_jid TEXT NOT NULL, origin_id TEXT NOT NULL,
            schedule_id TEXT NOT NULL DEFAULT '', scheduler TEXT NOT NULL DEFAULT '',
            at_us INTEGER NOT NULL, state TEXT NOT NULL DEFAULT 'submitting',
            error TEXT NOT NULL DEFAULT '', silent INTEGER NOT NULL DEFAULT 0,
            msg TEXT NOT NULL, stanza TEXT NOT NULL DEFAULT '', created INTEGER NOT NULL,
            changed INTEGER NOT NULL DEFAULT 0,
            PRIMARY KEY (account_id, chat_jid, origin_id)) STRICT}
        foreach {oid state ts at msg} [list \
                o-sent released 100 900 [dict create timestamp 100 from_jid juliet@example.com \
                    body "went" own_id o-sent encryption "" silent 0] \
                o-text scheduled 200 2000000000000000 [dict create timestamp 200 \
                    from_jid juliet@example.com body "later" own_id o-text encryption omemo silent 1] \
                o-file preparing 300 2000000000000001 [dict create timestamp 300 \
                    from_jid juliet@example.com body "" own_id o-file encryption "" \
                    attachments [list [dict create name a.png mime image/png size 4 url ""]] \
                    _paths [list /tmp/a.png]]] {
            up_raw eval {INSERT INTO scheduled_message (account_id, chat_jid, origin_id, at_us,
                state, msg, created) VALUES ($acc, 'romeo@example.net', $oid, $at, $state, $msg, 1)}
        }
        up_raw close
        tacky_store create up_store -path $path
        tacky_messagestore create up_ms -store up_store \
            -account [up_store account_id juliet@example.com]
    } -cleanup up_close -body {
        set db [up_store db]
        set n [up_ms adoptScheduled]
        set again [up_ms adoptScheduled]
        set rows {}
        $db eval {SELECT body, server_status, fail_reason, silent, attachments FROM chat_message
                  WHERE chat_jid = 'romeo@example.net' AND kind = 'message'} {
            lappend rows [list $body $server_status $fail_reason $silent \
                [lmap a $attachments { dict getdef $a path "" }]]
        }
        list $n $again [lsort $rows] \
            [$db onecolumn {SELECT count(*) FROM sqlite_master WHERE name = 'scheduled_message'}]
    } -result {3 0 {{later failed delivery 1 {}} {went {} {} 0 {}} {{} failed upload 0 /tmp/a.png}} 0}

test messagestore-upgrade-a-1.0.8-store-gains-the-pack-published-columns {a sticker_pack table from before 1.0.9 gains published and replaces in place, its packs not published, and the version stays} \
    -setup {
        set path [file join $up_dir packs.db]
        file delete -force $path
        tacky_store create up_mk -path $path
        up_mk account_id juliet@example.com
        up_mk destroy
        sqlite3 up_raw $path
        up_raw eval {DROP TABLE sticker; DROP TABLE sticker_pack;
                     CREATE TABLE sticker_pack (
                         account_id  INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
                         id          TEXT    NOT NULL,
                         hash        TEXT    NOT NULL,
                         name        TEXT    NOT NULL DEFAULT '',
                         summary     TEXT    NOT NULL DEFAULT '',
                         restricted  INTEGER NOT NULL DEFAULT 0 CHECK (restricted IN (0,1)),
                         position    INTEGER NOT NULL,
                         xml         TEXT    NOT NULL,
                         PRIMARY KEY (account_id, id)
                     ) STRICT;
                     INSERT INTO sticker_pack (account_id, id, hash, position, xml)
                         VALUES (1, 'P', 'P=', 1, '<pack/>')}
        up_raw close
        tacky_store create up_store -path $path
        tacky_messagestore create up_ms -store up_store \
            -account [up_store account_id juliet@example.com]
    } -cleanup up_close -body {
        set db [up_store db]
        list [$db onecolumn {PRAGMA user_version}] \
            [$db eval {SELECT id, published, replaces FROM sticker_pack}] \
            [$db onecolumn {SELECT count(*) FROM sqlite_master WHERE name = 'sticker'}]
    } -result {5 {P 0 {}} 1}

test messagestore-upgrade-mtproto-file-keyed-by-chat {AUDIT 2026-10-25 #13: an mtproto_file table keyed by the file id alone is rebuilt under (account, chat, id), its rows kept; then two chats hold a reference of one id each} \
    -setup {
        set path [file join $up_dir mtfile.db]
        file delete -force $path
        tacky_store create up_mk -path $path
        up_mk account_id juliet@example.com
        up_mk destroy
        sqlite3 up_raw $path
        up_raw eval {DROP TABLE mtproto_file;
                     CREATE TABLE mtproto_file (
                         account_id INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
                         tg_id INTEGER NOT NULL, chat_jid TEXT NOT NULL,
                         random_id INTEGER NOT NULL DEFAULT 0, access_hash INTEGER NOT NULL DEFAULT 0,
                         dc_id INTEGER NOT NULL DEFAULT 0, size INTEGER NOT NULL DEFAULT 0,
                         key_fingerprint INTEGER NOT NULL DEFAULT 0, kind TEXT NOT NULL DEFAULT 'encrypted',
                         key BLOB NOT NULL, iv BLOB NOT NULL, plain_size INTEGER NOT NULL DEFAULT 0,
                         mime TEXT NOT NULL DEFAULT '', name TEXT NOT NULL DEFAULT '', url TEXT NOT NULL DEFAULT '',
                         PRIMARY KEY (account_id, tg_id)) STRICT;
                     CREATE INDEX mtproto_file_chat ON mtproto_file (account_id, chat_jid);
                     INSERT INTO mtproto_file (account_id, tg_id, chat_jid, key, iv, url)
                         VALUES (1, 77, 'a@tg/e2e-1', X'01', X'02', 'mtproto:77/a.bin')}
        up_raw close
        tacky_store create up_store -path $path
        tacky_messagestore create up_ms -store up_store \
            -account [up_store account_id juliet@example.com]
    } -cleanup up_close -body {
        set db [up_store db]
        set acc [up_store account_id juliet@example.com]
        up_store commit [list [::tacky::core::storage::op_mtproto_file_put $acc \
            [dict create tg_id 77 chat_jid b@tg/e2e-2 key x iv y url mtproto:77/b/b.bin]]]
        list [$db eval {SELECT name FROM pragma_table_info('mtproto_file') WHERE pk > 0 ORDER BY pk}] \
            [$db eval {SELECT chat_jid, url FROM mtproto_file ORDER BY chat_jid}] \
            [dict get [up_store mtproto_file $acc mtproto:77/a.bin] chat_jid] \
            [$db onecolumn {SELECT count(*) FROM sqlite_master WHERE name = 'mtproto_file_old'}]
    } -result {{account_id chat_jid tg_id} {a@tg/e2e-1 mtproto:77/a.bin b@tg/e2e-2 mtproto:77/b/b.bin} a@tg/e2e-1 0}

test messagestore-upgrade-mtproto-file-gains-source {since 1.2.0: an mtproto_file table of 1.1.x (keyed by chat, no source column) gains source, its rows kept with source empty; a direct chat's reference keeps its ciphertext url there} \
    -setup {
        set path [file join $up_dir mtsource.db]
        file delete -force $path
        tacky_store create up_mk -path $path
        up_mk account_id juliet@example.com
        up_mk destroy
        sqlite3 up_raw $path
        up_raw eval {DROP TABLE mtproto_file;
                     CREATE TABLE mtproto_file (
                         account_id INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
                         tg_id INTEGER NOT NULL, chat_jid TEXT NOT NULL,
                         random_id INTEGER NOT NULL DEFAULT 0, access_hash INTEGER NOT NULL DEFAULT 0,
                         dc_id INTEGER NOT NULL DEFAULT 0, size INTEGER NOT NULL DEFAULT 0,
                         key_fingerprint INTEGER NOT NULL DEFAULT 0, kind TEXT NOT NULL DEFAULT 'encrypted',
                         key BLOB NOT NULL, iv BLOB NOT NULL, plain_size INTEGER NOT NULL DEFAULT 0,
                         mime TEXT NOT NULL DEFAULT '', name TEXT NOT NULL DEFAULT '', url TEXT NOT NULL DEFAULT '',
                         PRIMARY KEY (account_id, chat_jid, tg_id)) STRICT;
                     CREATE INDEX mtproto_file_chat ON mtproto_file (account_id, chat_jid);
                     INSERT INTO mtproto_file (account_id, tg_id, chat_jid, key, iv, url)
                         VALUES (1, 77, 'a@tg/e2e-1', X'01', X'02', 'mtproto:77/a.bin')}
        up_raw close
        tacky_store create up_store -path $path
        tacky_messagestore create up_ms -store up_store \
            -account [up_store account_id juliet@example.com]
    } -cleanup up_close -body {
        set acc [up_store account_id juliet@example.com]
        up_store commit [list [::tacky::core::storage::op_mtproto_file_put $acc \
            [dict create tg_id 5 chat_jid r@m/mtproto-9 key x iv y url mtproto:5/t/c.bin \
                source https://upload.example/get/1/c.bin]]]
        list [dict get [up_store mtproto_file $acc mtproto:77/a.bin] source] \
            [dict get [up_store mtproto_file $acc mtproto:5/t/c.bin] source]
    } -result {{} https://upload.example/get/1/c.bin}

test messagestore-upgrade-a-1.1.5-rc1-die-reads-as-its-body {a store of 1.1.5-rc1 keeps its dice column, which nothing reads or writes: a die's row reads as a text row of its body, and new rows store beside it} \
    -setup {
        set path [file join $up_dir dice.db]
        file delete -force $path
        tacky_store create up_mk -path $path
        set a [up_mk account_id juliet@example.com]
        up_mk destroy
        sqlite3 up_raw $path
        up_raw eval {ALTER TABLE chat_message ADD COLUMN dice TEXT NOT NULL DEFAULT ''}
        up_raw eval {INSERT INTO chat_message (account_id, chat_jid, timestamp, from_jid, body, dice)
                     VALUES ($a, 'alice@example.com', 7, 'alice@example.com/phone', '🎲 4', 'emoji 🎲 value 4')}
        up_raw close
        tacky_store create up_store -path $path
        tacky_messagestore create up_ms -store up_store \
            -account [up_store account_id juliet@example.com]
    } -cleanup up_close -body {
        up_ms store [list [dict create timestamp 9 chat_jid alice@example.com \
            from_jid alice@example.com/phone body hi server_id s9 own_id "" raw_xml ""]]
        set rows [dict get [up_ms get latest alice@example.com] messages]
        list [lmap m $rows {
                list [dict get $m content type] [dict get $m content body] \
                    [dict exists $m content emoji] [dict exists $m dice]
            }] \
            [dict get [up_ms lastMessage alice@example.com] content type] \
            [[up_store db] eval {SELECT dice FROM chat_message ORDER BY timestamp}]
    } -result {{{text {🎲 4} 0 0} {text hi 0 0}} text {{emoji 🎲 value 4} {}}}

# XEP-0425 (since 1.2.6): who moderated a message and why are the row's,
# so they outlast the live <Retracted> event: a store closed and opened
# again still has them, and a store from before 1.2.6 gains the columns
# in place.
test messagestore-moderation-survives-a-reload {a moderated tombstone's moderated_by and retract_reason read back after the store is closed and opened again; a plain retraction has neither} \
    -setup {
        set path [file join $up_dir moderation.db]
        file delete -force $path
        tacky_store create up_store -path $path
        tacky_messagestore create up_ms -store up_store \
            -account [up_store account_id juliet@example.com]
    } -cleanup up_close -body {
        set room room@muc.example.com?join
        foreach {ts sid} {10 s10 11 s11} {
            up_ms store [list [dict create timestamp $ts chat_jid $room \
                from_jid room@muc.example.com/other body spam server_id $sid own_id "" raw_xml ""]]
        }
        up_ms applyRetractAt $room 10 20 room@muc.example.com/mod "kiwi spam"
        up_ms applyRetractAt $room 11 21
        up_close
        tacky_store create up_store -path $path
        tacky_messagestore create up_ms -store up_store \
            -account [up_store account_id juliet@example.com]
        lmap m [dict get [up_ms get latest $room] messages] {
            list [dict get $m retracted] [dict getdef $m moderated_by -] [dict getdef $m retract_reason -]
        }
    } -result {{1 room@muc.example.com/mod {kiwi spam}} {1 - -}}

test messagestore-upgrade-a-1.2.5-store-gains-the-moderation-columns {a v5 store from before 1.2.6 gains chat_message's moderated_by and retract_reason in place, stays at v5, and keeps a moderation} \
    -setup {
        set path [file join $up_dir moderation-old.db]
        file delete -force $path
        tacky_store create up_mk -path $path
        up_mk account_id juliet@example.com
        up_mk destroy
        sqlite3 up_raw $path
        up_raw eval {ALTER TABLE chat_message DROP COLUMN moderated_by;
                     ALTER TABLE chat_message DROP COLUMN retract_reason}
        up_raw close
        tacky_store create up_store -path $path
        tacky_messagestore create up_ms -store up_store \
            -account [up_store account_id juliet@example.com]
    } -cleanup up_close -body {
        set room room@muc.example.com?join
        up_ms store [list [dict create timestamp 10 chat_jid $room \
            from_jid room@muc.example.com/other body spam server_id s10 own_id "" raw_xml ""]]
        up_ms applyRetractAt $room 10 20 room@muc.example.com/mod spam
        set m [lindex [dict get [up_ms get latest $room] messages] 0]
        list [[up_store db] onecolumn {PRAGMA user_version}] \
            [dict get $m moderated_by] [dict get $m retract_reason]
    } -result {5 room@muc.example.com/mod spam}

test messagestore-upgrade-a-1.2-unread-index-gains-transferred-from {a store whose chat_message_unread predates transferred_from (1.2.x) has it made again with the column, and a handed-over row above the read mark is not counted unread} \
    -setup {
        set path [file join $up_dir unread-old.db]
        file delete -force $path
        tacky_store create up_mk -path $path
        up_mk account_id juliet@example.com
        up_mk destroy
        sqlite3 up_raw $path
        up_raw eval {DROP INDEX chat_message_unread;
                     CREATE INDEX chat_message_unread
                         ON chat_message (account_id, chat_jid, timestamp, mentions_me, kind, attached_ts,
                                          call, own_id, retracted, unreadable, notice)
                         WHERE kind = 'message' AND attached_ts = 0 AND call = '' AND own_id = ''
                           AND retracted = 0 AND unreadable = '' AND notice = ''}
        up_raw close
        tacky_store create up_store -path $path
        tacky_messagestore create up_ms -store up_store \
            -account [up_store account_id juliet@example.com]
    } -cleanup up_close -body {
        set db [up_store db]
        up_ms store [list [dict create timestamp 10 chat_jid alice@example.com \
            from_jid alice@example.com/phone body live server_id s10 own_id "" raw_xml ""]]
        up_ms store [list [dict create timestamp 20 chat_jid alice@example.com \
            from_jid alice@example.com/phone body handed server_id s20 own_id "" raw_xml ""]]
        $db eval {UPDATE chat_message SET transferred_from = 777 WHERE timestamp = 20}
        list [expr {[string first transferred_from [$db onecolumn {SELECT sql FROM sqlite_master
                        WHERE type = 'index' AND name = 'chat_message_unread'}]] >= 0}] \
            [up_ms unreadCount alice@example.com] [dict get [up_ms unreadTallies] alice@example.com unread]
    } -result {1 1 1}


test messagestore-upgrade-a-1.2.21-store-gains-reader-read-at {a v5 store from before 1.2.22 gains chat_reader's read_at in place, stays at v5; a kept reader answers read_at 0 and a new read stores its time} \
    -setup {
        set path [file join $up_dir reader-old.db]
        file delete -force $path
        tacky_store create up_mk -path $path
        set a [up_mk account_id juliet@example.com]
        [up_mk db] eval {INSERT INTO chat_reader (account_id, chat_jid, reader, nick, real_jid, read_ts)
                         VALUES ($a, 'room@muc.example.com?join', 'occ:old', 'old', '', 5)}
        up_mk destroy
        sqlite3 up_raw $path
        up_raw eval {ALTER TABLE chat_reader DROP COLUMN read_at}
        up_raw close
        tacky_store create up_store -path $path
        tacky_messagestore create up_ms -store up_store \
            -account [up_store account_id juliet@example.com]
    } -cleanup up_close -body {
        set room room@muc.example.com?join
        up_ms noteReader $room occ:new new "" 7 1000
        list [[up_store db] onecolumn {PRAGMA user_version}] \
            [lmap r [up_ms readers $room] { list [dict get $r reader] [dict get $r read_at] }]
    } -result {5 {{occ:new 1000} {occ:old 0}}}

test messagestore-upgrade-a-1.3-store-gains-the-unreadable-sender-columns {a v5 store whose chat_unreadable_msg predates from_resource and occupant_id gains both in place, stays at v5; a kept entry lists them empty and a new one keeps its room sender} \
    -setup {
        set path [file join $up_dir unreadable-old.db]
        file delete -force $path
        tacky_store create up_mk -path $path
        set a [up_mk account_id juliet@example.com]
        [up_mk db] eval {INSERT INTO chat_unreadable_msg (account_id, chat_jid, timestamp, server_id, from_jid, reason)
                         VALUES ($a, 'room@muc.example.com?join', 5, 's-old', 'room@muc.example.com', 'not_for_us')}
        up_mk destroy
        sqlite3 up_raw $path
        up_raw eval {ALTER TABLE chat_unreadable_msg DROP COLUMN from_resource;
                     ALTER TABLE chat_unreadable_msg DROP COLUMN occupant_id}
        up_raw close
        tacky_store create up_store -path $path
        tacky_messagestore create up_ms -store up_store \
            -account [up_store account_id juliet@example.com]
    } -cleanup up_close -body {
        set room room@muc.example.com?join
        up_ms absorbUnreadable $room [dict create timestamp 9000000 server_id s-new \
            from_jid room@muc.example.com from_resource alice occupant_id occ-a] not_for_us
        list [[up_store db] onecolumn {PRAGMA user_version}] [up_ms unreadableList 10]
    } -result {5 {{room@muc.example.com?join s-new {} room@muc.example.com alice occ-a} {room@muc.example.com?join s-old {} room@muc.example.com {} {}}}}

test messagestore-upgrade-a-1.4.2-store-gains-the-live-unreadable-mark {a v5 store from before chat_message's unreadable_live and chat_unreadable_msg's live gains both and the index in place, stays at v5; what it kept unreadable counts for nothing, a new live one counts and is the preview} \
    -setup {
        set path [file join $up_dir unreadable-live-old.db]
        file delete -force $path
        tacky_store create up_mk -path $path
        tacky_messagestore create up_ms -store up_mk -account [up_mk account_id juliet@example.com]
        set old [dict create chat_jid alice@example.com from_jid alice@example.com own_id "" raw_xml "" \
            encryption omemo body unreadable]
        up_ms absorbUnreadable alice@example.com [dict merge $old {timestamp 1000000 server_id s1}] not_for_us
        up_ms store [list [dict merge $old {timestamp 2000000 server_id s2 unreadable crypto}]]
        up_ms destroy
        up_mk destroy
        sqlite3 up_raw $path
        up_raw eval {DROP INDEX chat_unreadable_msg_live; DROP INDEX chat_message_unreadable_live;
                     ALTER TABLE chat_unreadable_msg DROP COLUMN live;
                     ALTER TABLE chat_message DROP COLUMN unreadable_live}
        up_raw close
        tacky_store create up_store -path $path
        tacky_messagestore create up_ms -store up_store \
            -account [up_store account_id juliet@example.com]
    } -cleanup up_close -body {
        set out [list [[up_store db] onecolumn {PRAGMA user_version}] \
            [up_ms unreadCount alice@example.com] [up_ms lastMessage alice@example.com] [up_ms unreadTallies]]
        up_ms absorbUnreadable alice@example.com [dict merge $old \
            {timestamp 3000000 server_id s3 unreadable_live 1}] not_for_us
        lappend out [up_ms unreadCount alice@example.com] \
            [dict get [up_ms lastMessage alice@example.com] unreadable] [up_ms unreadTallies] \
            [[up_store db] onecolumn {SELECT count(*) FROM sqlite_master
                WHERE name IN ('chat_unreadable_msg_live', 'chat_message_unreadable_live')}]
    } -result {5 0 {} {} 1 run {alice@example.com {unread 1 mentions 0 again 0}} 2}

test messagestore-upgrade-a-1.5-rc6-store-gains-the-mark-of-a-line-its-room-has-shown {a v5 store from before chat_message's room_shown gains it in place and stays at v5; a line acked before that is looked for as it was, and one marked since is not, in the next process too} \
    -setup {
        set path [file join $up_dir room-shown-old.db]
        file delete -force $path
        tacky_store create up_mk -path $path
        tacky_messagestore create up_ms -store up_mk -account [up_mk account_id juliet@example.com]
        foreach {id ts} {l1 1000000 l2 2000000} {
            up_ms store [list [dict create chat_jid room@muc.example.com?join from_jid room@muc.example.com/me \
                own_id $id raw_xml "" body $id timestamp $ts server_status ""]]
        }
        up_ms destroy
        up_mk destroy
        sqlite3 up_raw $path
        up_raw eval {ALTER TABLE chat_message DROP COLUMN room_shown}
        up_raw close
        proc up_open {} {
            upvar 1 path path
            tacky_store create up_store -path $path
            tacky_messagestore create up_ms -store up_store -account [up_store account_id juliet@example.com]
        }
        proc up_unseen {} { lmap r [up_ms ackedUnseen room@muc.example.com?join 0] { dict get $r own_id } }
        up_open
    } -cleanup { up_close; rename up_open {}; rename up_unseen {} } -body {
        set out [list [[up_store db] onecolumn {PRAGMA user_version}] [up_unseen]]
        up_ms markRoomShown room@muc.example.com?join l1
        up_ms destroy
        up_store destroy
        up_open
        lappend out [up_unseen]
    } -result {5 {l1 l2} l2}

file delete -force $up_dir
