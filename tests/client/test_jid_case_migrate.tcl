# A store written before every JID was prepared (tacky::core::storage
# MigrateJids, tacky_storage PrepareStoreNames): its accounts, chats and the
# module state naming them are brought to `jid norm`'s form once, at the
# open, the two spellings of one chat merged with no message lost, and a
# per-account file named after another spelling renamed.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require sqlite3

# A fresh store at $path, made as an old build left it: its rows written by
# $script (the sqlite3 command is `db`, account 1 is Ivan@Example.com), the
# mark that it was prepared taken away.
proc jm_old_store {path script} {
    tacky_store create ::jm_s -path $path
    ::jm_s destroy
    sqlite3 db $path
    db eval {DELETE FROM app_state WHERE module = 'storage' AND key = 'jids_prepared'}
    db eval {INSERT INTO accounts (id, bare_jid, created_at) VALUES (1, 'Ivan@Example.com', 1)}
    uplevel 1 $script
    db close
}

proc jm_msg {chat ts body args} {
    set o [dict merge {origin_id "" server_id "" own_id "" from_jid ""} $args]
    dict with o {}
    db eval {INSERT INTO chat_message (account_id, chat_jid, timestamp, body, origin_id, server_id, own_id, from_jid)
             VALUES (1, $chat, $ts, $body, $origin_id, $server_id, $own_id, $from_jid)}
}

proc jm_setting {key value} {
    set v [encoding convertto utf-8 $value]
    db eval {INSERT OR REPLACE INTO module_state (account_id, module, key, value) VALUES (1, 'setting', $key, @v)}
}

proc jm_get_setting {key} {
    set v [db onecolumn {SELECT value FROM module_state WHERE account_id = 1 AND module = 'setting' AND key = $key}]
    encoding convertfrom utf-8 $v
}

# The store's rows after it is opened by this build.
proc jm_open_and_read {path script} {
    tacky_store create ::jm_s -path $path
    ::jm_s destroy
    sqlite3 db $path
    set out [uplevel 1 $script]
    db close
    return $out
}

test jidcase-migrate-merges-duplicate-chats {an old store's Bob@Example.com and bob@example.com are one chat after the open: every distinct message kept, one copy of a message both held (the earlier), a clash of instants moved on, the newer read point, the drafts and pins merged} \
    -setup {
        set path [file join [file tempdir jidcase] s.aps]
    } -cleanup {
        file delete -force [file dirname $path]
    } -body {
        jm_old_store $path {
            jm_msg Bob@Example.com 100 sent-a origin_id o1 from_jid Ivan@Example.com
            jm_msg bob@example.com 150 reply-a server_id s1 from_jid bob@example.com
            # The one message under both spellings: the copy at 120 is the later.
            jm_msg Bob@Example.com 110 sent-b origin_id o2 from_jid Ivan@Example.com
            jm_msg bob@example.com 120 sent-b origin_id o2 from_jid ivan@example.com
            # Two messages at one instant.
            jm_msg Bob@Example.com 200 clash-a origin_id o3
            jm_msg bob@example.com 200 clash-b origin_id o4
            # A room's key keeps its ?join, prepared.
            jm_msg Room@MUC.Example.com?join 300 in-room server_id r1
            db eval {INSERT INTO chat_own_read (account_id, chat_jid, read_ts) VALUES (1, 'Bob@Example.com', 200),
                                                                                (1, 'bob@example.com', 150)}
            db eval {INSERT INTO chat_notify (account_id, chat_jid, muted) VALUES (1, 'Bob@Example.com', 1),
                                                                                (1, 'Carol@Example.com', 1)}
            jm_setting draft:Bob@Example.com {500 newer}
            jm_setting draft:bob@example.com {400 older}
            jm_setting chatlist_pinned {Bob@Example.com bob@example.com Dave@Example.com}
            jm_setting chatsync_mutes {Erin@Example.com 1 erin@example.com 2}
            db eval {INSERT INTO module_state (account_id, module, key, value)
                     VALUES (1, 'omemo', 'device/Bob@Example.com/7', CAST('t' AS BLOB))}
        }
        jm_open_and_read $path {
            list \
                [db eval {SELECT bare_jid FROM accounts}] \
                [db eval {SELECT chat_jid, timestamp, body FROM chat_message ORDER BY chat_jid, timestamp}] \
                [db eval {SELECT DISTINCT from_jid FROM chat_message WHERE from_jid != '' ORDER BY 1}] \
                [db eval {SELECT chat_jid, read_ts FROM chat_own_read}] \
                [db eval {SELECT chat_jid, muted FROM chat_notify ORDER BY chat_jid}] \
                [jm_get_setting draft:bob@example.com] \
                [db eval {SELECT count(*) FROM module_state WHERE key LIKE 'draft:%'}] \
                [jm_get_setting chatlist_pinned] \
                [jm_get_setting chatsync_mutes] \
                [db eval {SELECT key FROM module_state WHERE module = 'omemo'}]
        }
    } -result {ivan@example.com {bob@example.com 100 sent-a bob@example.com 110 sent-b bob@example.com 150 reply-a bob@example.com 200 clash-b bob@example.com 201 clash-a room@muc.example.com?join 300 in-room} {bob@example.com ivan@example.com} {bob@example.com 200} {bob@example.com 1 carol@example.com 1} {500 newer} 1 {bob@example.com dave@example.com} {erin@example.com 2} device/bob@example.com/7}

test jidcase-migrate-is-once-and-idempotent {the open marks the store prepared, and a second run of the step changes nothing} \
    -setup {
        set path [file join [file tempdir jidcase] s.aps]
    } -cleanup {
        file delete -force [file dirname $path]
    } -body {
        jm_old_store $path {
            jm_msg Bob@Example.com 100 a origin_id o1
            jm_msg bob@example.com 100 b origin_id o2
        }
        set first [jm_open_and_read $path {
            list [db eval {SELECT chat_jid, timestamp, body FROM chat_message ORDER BY timestamp}] \
                [db eval {SELECT count(*) FROM app_state WHERE module = 'storage' AND key = 'jids_prepared'}]
        }]
        sqlite3 db $path
        db eval {DELETE FROM app_state WHERE module = 'storage' AND key = 'jids_prepared'}
        db close
        set second [jm_open_and_read $path {
            db eval {SELECT chat_jid, timestamp, body FROM chat_message ORDER BY timestamp}
        }]
        list $first $second
    } -result {{{bob@example.com 100 b bob@example.com 101 a} 1} {bob@example.com 100 b bob@example.com 101 a}}

test jidcase-migrate-merges-account-rows {two account rows of one JID become the older, the other's rows moved to it} \
    -setup {
        set path [file join [file tempdir jidcase] s.aps]
    } -cleanup {
        file delete -force [file dirname $path]
    } -body {
        jm_old_store $path {
            db eval {INSERT INTO accounts (id, bare_jid, created_at) VALUES (2, 'ivan@example.com', 2)}
            db eval {INSERT INTO chat_message (account_id, chat_jid, timestamp, body) VALUES (2, 'bob@example.com', 5, 'two')}
            jm_msg bob@example.com 6 one
        }
        jm_open_and_read $path {
            list [db eval {SELECT id, bare_jid FROM accounts}] \
                [db eval {SELECT account_id, timestamp, body FROM chat_message ORDER BY timestamp}]
        }
    } -result {{1 ivan@example.com} {1 5 two 1 6 one}}

test jidcase-migrate-merged-account-keeps-a-message-at-the-same-instant \
    {merging two account rows of one JID, a message of the dropped one at the instant of another message of the kept one moves a microsecond on, and one that is the same message is kept once (the review's E-L3)} \
    -setup {
        set path [file join [file tempdir jidcase] s.aps]
    } -cleanup {
        file delete -force [file dirname $path]
    } -body {
        jm_old_store $path {
            db eval {INSERT INTO accounts (id, bare_jid, created_at) VALUES (2, 'ivan@example.com', 2)}
            jm_msg bob@example.com 6 one origin_id o1
            jm_msg bob@example.com 9 nine origin_id o9
            db eval {INSERT INTO chat_message (account_id, chat_jid, timestamp, body, origin_id) VALUES (2, 'bob@example.com', 6, 'two', 'o2')}
            db eval {INSERT INTO chat_message (account_id, chat_jid, timestamp, body, origin_id) VALUES (2, 'bob@example.com', 9, 'nine again', 'o9')}
        }
        jm_open_and_read $path {
            db eval {SELECT account_id, timestamp, body FROM chat_message ORDER BY timestamp}
        }
    } -result {1 6 one 1 7 two 1 9 nine}

# The whole install: accounts.db's row and the per-account file named after
# the host's spelling, as a build before kept them.
test jidcase-migrate-install-renames-the-store {an install whose account was added as Ivan@Example.com: listed, found and opened as ivan@example.com, its store file renamed with its sidecars, its chats merged} \
    -setup {
        catch {rename ::tacky {}}
        proc ::tacky {args} {}
        set cfg [file tempdir jidcase-install]
        set data [file join $cfg data]
        set cache [file join $cfg cache]
        file mkdir $data $cache
        set topts [list -media-backend remote -transient 0 -config-dir $cfg -data-dir $data -cache-dir $cache]
    } -cleanup {
        catch {t destroy}
        rename ::tacky {}
        file delete -force $cfg
    } -body {
        tacky_type create ::t {*}$topts
        t account add -acc ivan@example.com
        t client ivan@example.com
        t destroy
        # As the build before left them.
        set accdb [lindex [glob -directory $cfg -type f accounts.db] 0]
        sqlite3 db $accdb
        db eval {UPDATE accounts SET bare_jid = 'Ivan@Example.com'}
        db eval {DELETE FROM app_state WHERE module = 'storage' AND key = 'jids_prepared'}
        db close
        file rename [file join $data ivan@example.com.aps] [file join $data Ivan@Example.com.aps]
        sqlite3 db [file join $data Ivan@Example.com.aps]
        db eval {UPDATE accounts SET bare_jid = 'Ivan@Example.com'}
        db eval {DELETE FROM app_state WHERE module = 'storage' AND key = 'jids_prepared'}
        set id [db onecolumn {SELECT id FROM accounts}]
        db eval {INSERT INTO chat_message (account_id, chat_jid, timestamp, body) VALUES ($id, 'Bob@Example.com', 1, 'out'),
                                                                                      ($id, 'bob@example.com', 2, 'back')}
        db close
        # A sidecar goes with its file (an empty journal is no hot one).
        set fh [open [file join $data Ivan@Example.com.aps-journal] w]; close $fh
        # And the rename a crash cut short is finished first.
        set fh [open [file join $data zed@example.com.aps-shm.jidtmp] w]; close $fh

        tacky_type create ::t {*}$topts
        set c [t client IVAN@EXAMPLE.COM]
        set rows [lmap r [$c message messagestore rows] { list [dict get $r chat_jid] [dict get $r body] }]
        list [t account list] [lsort [glob -nocomplain -directory $data -tails *]] $rows \
            [$c cget -jid]
    } -result {ivan@example.com {ivan@example.com.aps ivan@example.com.aps-journal ivan@example.com.aps-shm ivan@example.com.aps-wal zed@example.com.aps-shm} {{bob@example.com out} {bob@example.com back}} ivan@example.com}

# An install as a build before left it: accounts.db's row and the store
# file under the host's spelling Ivan@Example.com, one chat in two spellings.
proc jm_old_install {cfg data topts} {
    tacky_type create ::t {*}$topts
    t account add -acc ivan@example.com
    t client ivan@example.com
    t destroy
    sqlite3 db [file join $cfg accounts.db]
    db eval {UPDATE accounts SET bare_jid = 'Ivan@Example.com'}
    db eval {DELETE FROM app_state WHERE module = 'storage' AND key = 'jids_prepared'}
    db close
    file rename [file join $data ivan@example.com.aps] [file join $data Ivan@Example.com.aps]
    sqlite3 db [file join $data Ivan@Example.com.aps]
    db eval {UPDATE accounts SET bare_jid = 'Ivan@Example.com'}
    db eval {DELETE FROM app_state WHERE module = 'storage' AND key = 'jids_prepared'}
    set id [db onecolumn {SELECT id FROM accounts}]
    db eval {INSERT INTO chat_message (account_id, chat_jid, timestamp, body) VALUES ($id, 'Bob@Example.com', 1, 'out'),
                                                                                  ($id, 'bob@example.com', 2, 'back')}
    db close
}

proc jm_rows {c} {
    lmap r [$c message messagestore rows] { list [dict get $r chat_jid] [dict get $r body] }
}

# The store files under either spelling, the directory in the way left out.
proc jm_store_files {data} {
    lsort [glob -nocomplain -directory $data -type f -tails *.aps*]
}

# A rename that fails (on Windows a file another process holds; here a
# directory in the way of the temporary name) does not stop the backend: the
# store opens under its old name, and the next start renames it.
test jidcase-migrate-failed-rename-opens-the-old-name {the store file cannot take the prepared name: the backend starts, the account's store opens under the old name with its rows, and the next start renames it} \
    -setup {
        catch {rename ::tacky {}}
        proc ::tacky {args} {}
        set cfg [file tempdir jidcase-install]
        set data [file join $cfg data]
        set cache [file join $cfg cache]
        file mkdir $data $cache
        set topts [list -media-backend remote -transient 0 -config-dir $cfg -data-dir $data -cache-dir $cache]
    } -cleanup {
        catch {t destroy}
        rename ::tacky {}
        file delete -force $cfg
    } -body {
        jm_old_install $cfg $data $topts
        set fh [open [file join $data Ivan@Example.com.aps-journal] w]; close $fh
        file mkdir [file join $data ivan@example.com.aps.jidtmp]

        tacky_type create ::t {*}$topts
        set c [t client ivan@example.com]
        set first [list [t account list] [file tail [[$c store] cget -path]] [jm_rows $c] [jm_store_files $data]]
        t destroy

        file delete [file join $data ivan@example.com.aps.jidtmp]
        tacky_type create ::t {*}$topts
        set c [t client ivan@example.com]
        list $first [file tail [[$c store] cget -path]] [jm_rows $c] [lsearch -all -inline [jm_store_files $data] Ivan*]
    } -result [list {ivan@example.com Ivan@Example.com.aps {{bob@example.com out} {bob@example.com back}} {Ivan@Example.com.aps Ivan@Example.com.aps-journal Ivan@Example.com.aps-shm Ivan@Example.com.aps-wal}} ivan@example.com.aps {{bob@example.com out} {bob@example.com back}} {}]

test jidcase-migrate-failed-sidecar-rename-keeps-the-store-together {a sidecar that cannot take the prepared name: the ones moved before it go back, the main file stays, the store opens under the old name, and the next start renames them all} \
    -setup {
        catch {rename ::tacky {}}
        proc ::tacky {args} {}
        set cfg [file tempdir jidcase-install]
        set data [file join $cfg data]
        set cache [file join $cfg cache]
        file mkdir $data $cache
        set topts [list -media-backend remote -transient 0 -config-dir $cfg -data-dir $data -cache-dir $cache]
    } -cleanup {
        catch {t destroy}
        rename ::tacky {}
        file delete -force $cfg
    } -body {
        jm_old_install $cfg $data $topts
        # -shm moves before -journal, which cannot.
        foreach sfx {-shm -journal} {
            set fh [open [file join $data Ivan@Example.com.aps$sfx] w]; close $fh
        }
        file mkdir [file join $data ivan@example.com.aps-journal.jidtmp]

        tacky_type create ::t {*}$topts
        set c [t client ivan@example.com]
        set first [list [file tail [[$c store] cget -path]] [jm_rows $c] [jm_store_files $data]]
        t destroy

        file delete [file join $data ivan@example.com.aps-journal.jidtmp]
        tacky_type create ::t {*}$topts
        set c [t client ivan@example.com]
        list $first [file tail [[$c store] cget -path]] [jm_rows $c] [jm_store_files $data]
    } -result [list {Ivan@Example.com.aps {{bob@example.com out} {bob@example.com back}} {Ivan@Example.com.aps Ivan@Example.com.aps-journal Ivan@Example.com.aps-shm Ivan@Example.com.aps-wal}} ivan@example.com.aps {{bob@example.com out} {bob@example.com back}} {ivan@example.com.aps ivan@example.com.aps-journal ivan@example.com.aps-shm ivan@example.com.aps-wal}]

test jidcase-migrate-failed-rename-account-remove {an account removed while its store kept the old name: the file under that name goes too} \
    -setup {
        catch {rename ::tacky {}}
        proc ::tacky {args} {}
        set cfg [file tempdir jidcase-install]
        set data [file join $cfg data]
        set cache [file join $cfg cache]
        file mkdir $data $cache
        set topts [list -media-backend remote -transient 0 -config-dir $cfg -data-dir $data -cache-dir $cache]
    } -cleanup {
        catch {t destroy}
        rename ::tacky {}
        file delete -force $cfg
    } -body {
        jm_old_install $cfg $data $topts
        file mkdir [file join $data ivan@example.com.aps.jidtmp]
        tacky_type create ::t {*}$topts
        t client ivan@example.com
        t account remove -acc ivan@example.com
        list [t account list] [jm_store_files $data]
    } -result {{} {}}

# The store file at $path with a row (`late`, in bob@example.com) committed
# to its -wal and not checkpointed into it, as a crash or a kill leaves it.
proc jm_late_wal {path} {
    sqlite3 db $path
    db eval {PRAGMA journal_mode = WAL}
    db eval {PRAGMA wal_autocheckpoint = 0}
    set id [db onecolumn {SELECT id FROM accounts}]
    db eval {INSERT INTO chat_message (account_id, chat_jid, timestamp, body) VALUES ($id, 'bob@example.com', 3, 'late')}
    file copy -force -- $path $path.snap
    file copy -force -- $path-wal $path-wal.snap
    db close
    file rename -force -- $path.snap $path
    file rename -force -- $path-wal.snap $path-wal
    file delete -- $path-shm
}

# `file copy` failing for a target matching $pattern while $script runs.
proc jm_without_copy {pattern script} {
    set map [namespace ensemble configure ::file -map]
    proc ::jm_copy {args} [string map [list @P@ [list $pattern] @R@ [list [dict get $map copy]]] {
        if {[string match @P@ [lindex $args end]]} { error "copy refused (test)" }
        @R@ {*}$args
    }]
    namespace ensemble configure ::file -map [dict replace $map copy ::jm_copy]
    try {
        uplevel 1 $script
    } finally {
        namespace ensemble configure ::file -map $map
        rename ::jm_copy {}
    }
}

# The Tcl review of 2026-11-07, E-L4: the main file's move fails after its
# -wal moved, and the -wal's move back fails too (a directory in the way of
# each temporary name). The -wal is copied back, so the store opens under
# its old name with what the -wal holds, and the next start renames it.
test jidcase-migrate-failed-rename-copies-the-wal-back {the main file cannot take the prepared name and its -wal cannot be moved back: the -wal is copied back, the store opens under the old name with the rows committed there, and the next start renames it with them} \
    -setup {
        catch {rename ::tacky {}}
        proc ::tacky {args} {}
        set cfg [file tempdir jidcase-install]
        set data [file join $cfg data]
        set cache [file join $cfg cache]
        file mkdir $data $cache
        set topts [list -media-backend remote -transient 0 -config-dir $cfg -data-dir $data -cache-dir $cache]
    } -cleanup {
        catch {t destroy}
        rename ::tacky {}
        file delete -force $cfg
    } -body {
        jm_old_install $cfg $data $topts
        jm_late_wal [file join $data Ivan@Example.com.aps]
        file mkdir [file join $data ivan@example.com.aps.jidtmp] [file join $data Ivan@Example.com.aps-wal.jidtmp]

        tacky_type create ::t {*}$topts
        set c [t client ivan@example.com]
        set first [list [file tail [[$c store] cget -path]] [jm_rows $c] [lsearch -all -inline [jm_store_files $data] ivan*]]
        t destroy

        file delete [file join $data ivan@example.com.aps.jidtmp] [file join $data Ivan@Example.com.aps-wal.jidtmp]
        tacky_type create ::t {*}$topts
        set c [t client ivan@example.com]
        list $first [file tail [[$c store] cget -path]] [jm_rows $c] [lsearch -all -inline [jm_store_files $data] Ivan*]
    } -result [list {Ivan@Example.com.aps {{bob@example.com out} {bob@example.com back} {bob@example.com late}} {}} ivan@example.com.aps {{bob@example.com out} {bob@example.com back} {bob@example.com late}} {}]

# And the -wal cannot be copied back either: the store is not opened this
# run (not without its -wal), and the next start brings the two together.
test jidcase-migrate-split-store-is-not-opened {the main file cannot take the prepared name and its -wal can neither be moved nor copied back: the account's store is not opened that run, and the next start renames the main file to its -wal with every row} \
    -setup {
        catch {rename ::tacky {}}
        proc ::tacky {args} {}
        set cfg [file tempdir jidcase-install]
        set data [file join $cfg data]
        set cache [file join $cfg cache]
        file mkdir $data $cache
        set topts [list -media-backend remote -transient 0 -config-dir $cfg -data-dir $data -cache-dir $cache]
    } -cleanup {
        catch {t destroy}
        rename ::tacky {}
        file delete -force $cfg
    } -body {
        jm_old_install $cfg $data $topts
        jm_late_wal [file join $data Ivan@Example.com.aps]
        file mkdir [file join $data ivan@example.com.aps.jidtmp] [file join $data Ivan@Example.com.aps-wal.jidtmp]

        jm_without_copy *Ivan@Example.com.aps-wal {
            tacky_type create ::t {*}$topts
        }
        set refused [catch {t client ivan@example.com} err]
        set first [list $refused [string match "*split by a failed rename*" $err] [jm_store_files $data]]
        t destroy

        file delete [file join $data ivan@example.com.aps.jidtmp] [file join $data Ivan@Example.com.aps-wal.jidtmp]
        tacky_type create ::t {*}$topts
        set c [t client ivan@example.com]
        list $first [file tail [[$c store] cget -path]] [jm_rows $c] [lsearch -all -inline [jm_store_files $data] Ivan*]
    } -result [list {1 1 {Ivan@Example.com.aps ivan@example.com.aps-wal}} ivan@example.com.aps {{bob@example.com out} {bob@example.com back} {bob@example.com late}} {}]

# What an older build left of such a split: it opened the main file
# without its -wal, which made a fresh -wal under the old name, and the
# moved one stayed under the new name. That one is stale; the next start
# moves the store over it instead of keeping the old name forever.
test jidcase-migrate-stale-wal-of-a-split-is-replaced {a -wal under the prepared name beside a main file still under the old one with a -wal of its own: the stale one is replaced, the store renamed with the rows of its own -wal} \
    -setup {
        catch {rename ::tacky {}}
        proc ::tacky {args} {}
        set cfg [file tempdir jidcase-install]
        set data [file join $cfg data]
        set cache [file join $cfg cache]
        file mkdir $data $cache
        set topts [list -media-backend remote -transient 0 -config-dir $cfg -data-dir $data -cache-dir $cache]
    } -cleanup {
        catch {t destroy}
        rename ::tacky {}
        file delete -force $cfg
    } -body {
        jm_old_install $cfg $data $topts
        jm_late_wal [file join $data Ivan@Example.com.aps]
        set fh [open [file join $data ivan@example.com.aps-wal] wb]; puts -nonewline $fh [string repeat x 4096]; close $fh

        tacky_type create ::t {*}$topts
        set c [t client ivan@example.com]
        list [file tail [[$c store] cget -path]] [jm_rows $c] [lsearch -all -inline [jm_store_files $data] Ivan*]
    } -result [list ivan@example.com.aps {{bob@example.com out} {bob@example.com back} {bob@example.com late}} {}]

# A stamp free in the target chat may still be taken in the chat the row
# leaves: Bob@Example.com holds 200 and 201, bob@example.com 200.
test jidcase-migrate-stamp-clash-in-both-spellings {a moved message's new stamp, free in the prepared chat, held by a neighbour in the old spelling: every message kept, the store opens} \
    -setup {
        set path [file join [file tempdir jidcase] s.aps]
    } -cleanup {
        file delete -force [file dirname $path]
    } -body {
        jm_old_store $path {
            jm_msg Bob@Example.com 200 clash-a origin_id o3
            jm_msg Bob@Example.com 201 clash-c origin_id o5
            jm_msg bob@example.com 200 clash-b origin_id o4
        }
        jm_open_and_read $path {
            list [db eval {SELECT chat_jid, timestamp, body FROM chat_message ORDER BY timestamp}] \
                [db eval {SELECT count(*) FROM app_state WHERE module = 'storage' AND key = 'jids_prepared'}]
        }
    } -result {{bob@example.com 200 clash-b bob@example.com 201 clash-c bob@example.com 202 clash-a} 1}

test jidcase-migrate-failure-opens-unmigrated {an error inside the step undoes it: the store opens as it was, unmarked, and the next open migrates it} \
    -setup {
        set path [file join [file tempdir jidcase] s.aps]
    } -cleanup {
        file delete -force [file dirname $path]
    } -body {
        jm_old_store $path {
            jm_msg Bob@Example.com 100 a origin_id o1
            jm_setting draft:Bob@Example.com {5 text}
            db eval {CREATE TRIGGER jm_refuse BEFORE UPDATE OF chat_jid ON chat_message
                     BEGIN SELECT RAISE(ABORT, 'refused by the test'); END}
        }
        set first [jm_open_and_read $path {
            list [db eval {SELECT bare_jid FROM accounts}] \
                [db eval {SELECT chat_jid FROM chat_message}] \
                [db eval {SELECT key FROM module_state WHERE module = 'setting'}] \
                [db eval {SELECT count(*) FROM app_state WHERE module = 'storage' AND key = 'jids_prepared'}] \
                [db eval {SELECT name FROM pragma_table_info('chat_message') WHERE name = 'id'}]
        }]
        sqlite3 db $path
        db eval {DROP TRIGGER jm_refuse}
        db close
        set second [jm_open_and_read $path {
            list [db eval {SELECT bare_jid FROM accounts}] [db eval {SELECT chat_jid FROM chat_message}]
        }]
        list $first $second
    } -result {{Ivan@Example.com Bob@Example.com draft:Bob@Example.com 0 id} {ivan@example.com bob@example.com}}

test jidcase-migrate-by-account-and-twice-in-one-spelling {rows move per account, and a message one old spelling holds twice is kept once, the earlier} \
    -setup {
        set path [file join [file tempdir jidcase] s.aps]
    } -cleanup {
        file delete -force [file dirname $path]
    } -body {
        jm_old_store $path {
            db eval {INSERT INTO accounts (id, bare_jid, created_at) VALUES (2, 'zed@example.com', 2)}
            jm_msg Bob@Example.com 10 first origin_id o9
            jm_msg Bob@Example.com 20 again origin_id o9
            jm_msg Bob@Example.com 30 other from_jid Bob@Example.com
            db eval {INSERT INTO chat_message (account_id, chat_jid, timestamp, body, origin_id, from_jid)
                     VALUES (2, 'Bob@Example.com', 10, 'zed', 'o9', 'Bob@Example.com')}
        }
        jm_open_and_read $path {
            db eval {SELECT account_id, chat_jid, timestamp, body, from_jid FROM chat_message ORDER BY account_id, timestamp}
        }
    } -result {1 bob@example.com 10 first {} 1 bob@example.com 30 other bob@example.com 2 bob@example.com 10 zed bob@example.com}

test jidcase-migrate-marked-unread-quiet-and-styles {R8 B-L1: the settings chatlist_unread, notify_quiet and chatsync_styles (dicts keyed by chat JID) are prepared too, an entry under the prepared JID winning; the default style's "" key stays} \
    -setup {
        set path [file join [file tempdir jidcase] s.aps]
    } -cleanup {
        file delete -force [file dirname $path]
    } -body {
        jm_old_store $path {
            jm_setting chatlist_unread {Bob@Example.com 5 Room@MUC.Example.com?join 6}
            jm_setting notify_quiet {Bob@Example.com 1 bob@example.com 2}
            jm_setting chatsync_styles {{} {bg dark} Carol@Example.com {bg rose}}
        }
        jm_open_and_read $path {
            list [jm_get_setting chatlist_unread] [jm_get_setting notify_quiet] [jm_get_setting chatsync_styles]
        }
    } -result {{bob@example.com 5 room@muc.example.com?join 6} {bob@example.com 2} {{} {bg dark} carol@example.com {bg rose}}}

test jidcase-migrate-revisions-follow-their-message {a message's earlier forms go with it when its stamp moves, and to the copy kept when it is merged; the other message at the old stamp keeps only its own} \
    -setup {
        set path [file join [file tempdir jidcase] s.aps]
    } -cleanup {
        file delete -force [file dirname $path]
    } -body {
        jm_old_store $path {
            # Moved: 200 is taken by another message in bob@example.com.
            jm_msg Bob@Example.com 200 moved origin_id o1
            jm_msg bob@example.com 200 stays origin_id o2
            # Merged: the later copy of o3 goes, its forms to the kept one.
            jm_msg Bob@Example.com 300 kept origin_id o3
            jm_msg bob@example.com 310 copy origin_id o3
            foreach {chat ts body} {Bob@Example.com 200 moved-was bob@example.com 200 stays-was
                                    bob@example.com 310 copy-was} {
                db eval {INSERT INTO message_revision (account_id, chat_jid, target_ts, ts, kind, body)
                         VALUES (1, $chat, $ts, 1, 'original', $body)}
            }
        }
        jm_open_and_read $path {
            list [db eval {SELECT timestamp, body FROM chat_message ORDER BY timestamp}] \
                [db eval {SELECT chat_jid, target_ts, body FROM message_revision ORDER BY target_ts}]
        }
    } -result {{200 stays 201 moved 300 kept} {bob@example.com 200 stays-was bob@example.com 201 moved-was bob@example.com 300 copy-was}}

test jidcase-migrate-rekeys-deleted-message-ids {the ids of messages deleted here (message_deleted) follow their chat and author to the prepared spelling} \
    -setup {
        set path [file join [file tempdir jidcase] s.aps]
    } -cleanup {
        file delete -force [file dirname $path]
    } -body {
        jm_old_store $path {
            db eval {INSERT INTO message_deleted (account_id, chat_jid, wire_id, kind, from_jid, from_resource, deleted_at)
                     VALUES (1, 'Bob@Example.com', 's9', 'server', '', '', 1),
                            (1, 'Bob@Example.com', 'o9', 'origin', 'Bob@Example.com', 'phone', 1)}
        }
        jm_open_and_read $path {
            db eval {SELECT chat_jid, wire_id, from_jid FROM message_deleted ORDER BY wire_id}
        }
    } -result {bob@example.com o9 bob@example.com bob@example.com s9 {}}

test jidcase-migrate-mtproto-e2e-0-chats-renamed {a Telegram secret chat of https://ns.another.im/mtproto-e2e/0, <peer>@D/e2e-<C>, is <peer>+e2e-<C>@D after the open (docs/protocol/mtproto-1.md): its mtproto_chat row, its files, its messages and the settings naming it; the contact's own chat and a direct chat stay} \
    -setup {
        set path [file join [file tempdir jidcase] s.aps]
    } -cleanup {
        file delete -force [file dirname $path]
    } -body {
        jm_old_store $path {
            set blob [encoding convertto utf-8 {gw tg.example}]
            foreach {chat id} {romeo@tg.example/e2e-7001 7001 romeo@tg.example/e2e--5 -5 bob@example.com/mtproto-3 3} {
                db eval {INSERT INTO mtproto_chat (account_id, chat_jid, chat_id, peer, state, state_blob)
                         VALUES (1, $chat, $id, 'romeo@tg.example', 'ready', @blob)}
            }
            set k [binary decode hex 00]
            db eval {INSERT INTO mtproto_file (account_id, tg_id, chat_jid, key, iv, url)
                     VALUES (1, 9, 'romeo@tg.example/e2e-7001', @k, @k, 'mtproto:9/abc/f.bin')}
            jm_msg romeo@tg.example/e2e-7001 100 secret from_jid romeo@tg.example
            jm_msg romeo@tg.example 200 plain from_jid romeo@tg.example
            db eval {UPDATE chat_message SET encryption = 'mtproto' WHERE body = 'secret'}
            jm_setting chatlist_pinned [list romeo@tg.example/e2e-7001 romeo@tg.example]
            jm_setting draft:romeo@tg.example/e2e-7001 {1 hi}
        }
        jm_open_and_read $path {
            list [db eval {SELECT chat_jid FROM mtproto_chat ORDER BY chat_id}] \
                [db eval {SELECT chat_jid, url FROM mtproto_file}] \
                [db eval {SELECT chat_jid, body FROM chat_message ORDER BY timestamp}] \
                [jm_get_setting chatlist_pinned] \
                [db eval {SELECT key FROM module_state WHERE key LIKE 'draft:%'}]
        }
    } -result {{romeo+e2e--5@tg.example bob@example.com/mtproto-3 romeo+e2e-7001@tg.example} {romeo+e2e-7001@tg.example mtproto:9/abc/f.bin} {romeo+e2e-7001@tg.example secret romeo@tg.example plain} {romeo+e2e-7001@tg.example romeo@tg.example} draft:romeo+e2e-7001@tg.example}

# An rc7 store's version 0 secret chat, as that build left it: its
# mtproto_chat row, a file, two messages of the mtproto encryption and a
# notice row, and the settings naming the chat. Its JIDs were prepared
# (jids_prepared): only the secret chats' rename is left.
proc jm_v0_chat {chat id} {
    db eval {INSERT OR IGNORE INTO app_state (module, key, value) VALUES ('storage', 'jids_prepared', CAST('1' AS BLOB))}
    set blob [encoding convertto utf-8 {gw tg.example}]
    db eval {INSERT INTO mtproto_chat (account_id, chat_jid, chat_id, peer, state, state_blob)
             VALUES (1, $chat, $id, 'romeo@tg.example', 'ready', @blob)}
    set k [binary decode hex 00]
    db eval {INSERT INTO mtproto_file (account_id, tg_id, chat_jid, key, iv, url)
             VALUES (1, $id, $chat, @k, @k, 'mtproto:' || $id || '/abc/f.bin')}
    jm_msg $chat [expr {$id * 10 + 1}] "secret-$id-a" from_jid romeo@tg.example
    jm_msg $chat [expr {$id * 10 + 2}] "secret-$id-b" from_jid ivan@example.com
    db eval {UPDATE chat_message SET encryption = 'mtproto' WHERE chat_jid = $chat}
}

proc jm_v0_settings {chats} {
    set dict {}
    set unread {}
    set styles [dict create "" {bg dark}]
    set pins {}
    foreach c $chats {
        dict set dict $c 1
        dict set unread $c 1700000000000000
        dict set styles $c {bg rose}
        dict set pins $c {{id p1 at 1}}
    }
    jm_setting chatlist_pinned [linsert $chats end romeo@tg.example]
    jm_setting chatlist_closed $chats
    jm_setting chatlist_unread $unread
    jm_setting notify_quiet $dict
    jm_setting notify_until $dict
    jm_setting chatsync_styles $styles
    jm_setting chatsync_pins $pins
    jm_setting chatsync_mutes $dict
    foreach c $chats { jm_setting draft:$c {1 hi} }
}

# The store's rows that name a secret chat, as {table/setting rows} pairs.
proc jm_v0_read {} {
    set out {}
    lappend out chats [db eval {SELECT chat_jid FROM mtproto_chat ORDER BY chat_id}]
    lappend out files [db eval {SELECT chat_jid, url FROM mtproto_file ORDER BY tg_id}]
    lappend out messages [db eval {SELECT chat_jid, body, encryption FROM chat_message ORDER BY timestamp}]
    foreach k {chatlist_pinned chatlist_closed chatlist_unread notify_quiet notify_until chatsync_styles
               chatsync_pins chatsync_mutes} {
        lappend out $k [jm_get_setting $k]
    }
    lappend out drafts [db eval {SELECT key FROM module_state WHERE key LIKE 'draft:%' ORDER BY key}]
    return $out
}

test jidcase-migrate-mtproto-v0-renamed-at-every-open {R8 B-M2/B-L1: an rc7-shaped store's version 0 secret chat (its row, file, messages, draft and the settings naming it: pinned, closed, marked unread, quiet, muted until, style, pinned messages, mutes) is renamed at an open after one whose rename failed (tried again: no mark gates it), and a v0 chat an older build made in the file since is renamed at the next open; nothing lost, nothing named by its old key} \
    -setup {
        set path [file join [file tempdir jidcase] s.aps]
    } -cleanup {
        file delete -force [file dirname $path]
    } -body {
        set a romeo@tg.example/e2e-7001
        set b romeo@tg.example/e2e-7002
        jm_old_store $path {
            jm_v0_chat $a 7001
            jm_v0_settings [list $a]
            db eval {CREATE TRIGGER jm_refuse BEFORE UPDATE OF chat_jid ON mtproto_chat
                     BEGIN SELECT RAISE(ABORT, 'refused by the test'); END}
        }
        set first [jm_open_and_read $path {
            set r [dict get [jm_v0_read] chats]
            db eval {DROP TRIGGER jm_refuse}
            set r
        }]
        set second [jm_open_and_read $path { jm_v0_read }]
        # An older build run on the file again: a new v0 chat, its settings.
        sqlite3 db $path
        jm_v0_chat $b 7002
        jm_setting chatlist_pinned [list $b romeo+e2e-7001@tg.example romeo@tg.example]
        jm_setting notify_quiet [list $b 1 romeo+e2e-7001@tg.example 1]
        jm_setting draft:$b {2 hey}
        db close
        set third [jm_open_and_read $path { jm_v0_read }]
        list $first $second [dict get $third chats] [dict get $third files] [dict get $third messages] \
            [dict get $third chatlist_pinned] [dict get $third notify_quiet] [dict get $third drafts] \
            [expr {[string first /e2e- $second] < 0 && [string first /e2e- $third] < 0}]
    } -result {romeo@tg.example/e2e-7001 {chats romeo+e2e-7001@tg.example files {romeo+e2e-7001@tg.example mtproto:7001/abc/f.bin} messages {romeo+e2e-7001@tg.example secret-7001-a mtproto romeo+e2e-7001@tg.example secret-7001-b mtproto} chatlist_pinned {romeo+e2e-7001@tg.example romeo@tg.example} chatlist_closed romeo+e2e-7001@tg.example chatlist_unread {romeo+e2e-7001@tg.example 1700000000000000} notify_quiet {romeo+e2e-7001@tg.example 1} notify_until {romeo+e2e-7001@tg.example 1} chatsync_styles {{} {bg dark} romeo+e2e-7001@tg.example {bg rose}} chatsync_pins {romeo+e2e-7001@tg.example {{id p1 at 1}}} chatsync_mutes {romeo+e2e-7001@tg.example 1} drafts draft:romeo+e2e-7001@tg.example} {romeo+e2e-7001@tg.example romeo+e2e-7002@tg.example} {romeo+e2e-7001@tg.example mtproto:7001/abc/f.bin romeo+e2e-7002@tg.example mtproto:7002/abc/f.bin} {romeo+e2e-7001@tg.example secret-7001-a mtproto romeo+e2e-7001@tg.example secret-7001-b mtproto romeo+e2e-7002@tg.example secret-7002-a mtproto romeo+e2e-7002@tg.example secret-7002-b mtproto} {romeo+e2e-7002@tg.example romeo+e2e-7001@tg.example romeo@tg.example} {romeo+e2e-7002@tg.example 1 romeo+e2e-7001@tg.example 1} {draft:romeo+e2e-7001@tg.example draft:romeo+e2e-7002@tg.example} 1}
