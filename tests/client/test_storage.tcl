package require tcltest
namespace import ::tcltest::*
package require tacky::driver
package require tacky::xmpp::client
package require tacky::mockconn

# A garbage-content accounts.db is unreadable the same way a real
# SQLCipher-encrypted one is (any query against it throws), so it stands in
# for "locked" without needing a real encrypted db to test against.
proc storagetest_plantgarbage {path} {
    set fh [open $path wb]
    puts -nonewline $fh "not a real sqlite database"
    close $fh
}

proc storagetest_newdirs {} {
    set cfg [file tempdir tacky-storage-test]
    set data [file join $cfg data]
    set cache [file join $cfg cache]
    file mkdir $data $cache
    return [list $cfg $data $cache]
}

# tacky_type's own `tacky emit ...` calls need a `tacky` command to exist -
# tacky_driver create ::tacky -media-backend remote supplies a real one, but these tests construct
# tacky_type directly (to reach its private, non-dispatched methods) and so
# need a no-op stand-in instead. Idempotent and self-cleaning: never left
# behind for a later tacky_driver create ::tacky -media-backend remote test to trip over.
proc storagetest_stub_tacky {} {
    catch {rename ::tacky {}}
    proc ::tacky {args} {}
}
proc storagetest_unstub_tacky {} {
    catch {rename ::tacky {}}
}

# -- status: plaintext (transient) ------------------------------------------

test storage-status-plaintext-transient {a transient db is plaintext and every module is up} \
    -setup {
        tacky_driver create ::tacky -media-backend remote
    } -cleanup {
        tacky destroy
    } -body {
        list [tacky storage status] [tacky account list]
    } -result {plaintext {}}

test storage-store-has-codec {a store says whether its package carries the SQLCipher codec, as SQLCipher itself answers} \
    -setup {
        tacky_store ::_codec -path ""
    } -cleanup {
        ::_codec destroy
    } -body {
        # The build links SQLCipher (deps.mk), whose cipher_version answers;
        # a plain SQLite answers nothing and the store would say 0.
        list [::_codec has_codec] [expr {[[::_codec db] eval {PRAGMA cipher_version}] ne ""}]
    } -result {1 1}

# -- busy at open --------------------------------------------------------------

# A store opened while another connection holds its file locked waits for it
# (busy_timeout) from the first statement that reads, rather than failing with
# "database is locked": an export opening the account's files beside the live
# connection met that once (interop #29 batch 7, `storage export`). Another
# process holds the lock, as SQLite's locks are between connections and this
# interpreter would block on its own.
test storage-open-waits-for-a-lock-held-elsewhere {a store opened while another process holds its file exclusively waits for the lock rather than failing "database is locked"} \
    -setup {
        set dir [file tempdir tacky-storage-busy]
        set path [file join $dir busy.aps]
        # A real store, then out of WAL (where a writer never blocks a
        # reader) for the child's exclusive lock to keep readers out.
        tacky_store ::_busystore -path $path
        ::_busystore destroy
        sqlite3 ::_busy $path
        ::_busy eval {PRAGMA journal_mode = DELETE; CREATE TABLE t(x); INSERT INTO t VALUES (1)}
        ::_busy close
        set child [file join $dir hold.tcl]
        set fh [open $child w]
        puts $fh [list set auto_path $::auto_path]
        puts $fh [string map [list @P@ $path @D@ $dir] {
            package require sqlite3
            sqlite3 db {@P@}
            db eval {BEGIN EXCLUSIVE; INSERT INTO t VALUES (2)}
            close [open [file join {@D@} held] w]
            after 700
            db eval {COMMIT}
            db close
        }]
        close $fh
        exec [info nameofexecutable] $child &
        for {set i 0} {$i < 400 && ![file exists [file join $dir held]]} {incr i} { after 25 }
    } -cleanup {
        catch {::_busystore destroy}
        after 800
        file delete -force -- $dir
    } -body {
        set held [file exists [file join $dir held]]
        set ok [catch {tacky_store ::_busystore -path $path} err]
        list $held $ok [expr {$ok ? $err : [[::_busystore db] onecolumn {SELECT count(*) FROM t}]}]
    } -result {1 0 2}

# The open's migration of an existing file reads the schema, then writes
# (FillMessageIds' UPDATE, the FTS settings). As a deferred transaction, a
# commit by another connection in between -- the live account's, beside an
# export opening the same file -- made the write fail at once with "database
# is locked" (SQLITE_BUSY_SNAPSHOT, which no busy_timeout waits out;
# interop #34 batch 8, a sealed `storage export` right after a plain one on a
# fresh store). The migration now takes the write lock first.
test storage-open-migration-survives-a-commit-in-between {a store opened while another connection commits between the open's schema reads and its first write opens; the other writer waits for it rather than the open failing "database is locked"} \
    -setup {
        set dir [file tempdir tacky-storage-snap]
        set path [file join $dir snap.aps]
        tacky_store ::_snapstore -path $path
        [::_snapstore db] eval {INSERT INTO app_state (module, key, value) VALUES ('t', 'k', CAST('0' AS BLOB))}
        ::_snapstore destroy
        sqlite3 ::_other $path
        ::_other eval {PRAGMA busy_timeout = 100}
        set ::_otherSaid ""
        rename ::tacky::core::storage::FillMessageIds ::tacky::core::storage::FillMessageIds.real
        proc ::tacky::core::storage::FillMessageIds {db} {
            set ::_otherSaid [expr {[catch {::_other eval {UPDATE app_state SET value = CAST('1' AS BLOB)
                WHERE module = 't' AND key = 'k'}} e] ? "waited" : "committed"}]
            ::tacky::core::storage::FillMessageIds.real $db
        }
    } -cleanup {
        rename ::tacky::core::storage::FillMessageIds {}
        rename ::tacky::core::storage::FillMessageIds.real ::tacky::core::storage::FillMessageIds
        catch {::_snapstore destroy}
        catch {::_other close}
        file delete -force -- $dir
    } -body {
        set ok [catch {tacky_store ::_snapstore -path $path} err]
        list $ok [expr {$ok ? $err : "open"}] $::_otherSaid
    } -result {0 open waited}

# -- bursts: one commit for a run of writes ---------------------------------
# Each case's database in a directory of its own (file tempdir, unique per
# call): two runners of the suite on one checkout -- two gate lanes -- never
# open the same file. (`file tempfile` answers a channel, not a path: the
# old `[file tempfile _ tacky-burst].db` was "file5.db" in the working
# directory, the same name in every runner, and 'database is locked'.)

test storage-burst-one-commit {a hold gathers the writes of every transaction until settle commits them once; another connection sees none before, all after} \
    -setup {
        set dir [file tempdir tacky-burst]
        set path [file join $dir burst.db]
        tacky_store ::_burst -path $path
        set db [::_burst db]
        $db eval {CREATE TABLE burst_t(x)}
        sqlite3 ::_burst_other $path
    } -cleanup {
        ::_burst_other close
        ::_burst destroy
        file delete -force $dir
    } -body {
        $db commit_hook {expr {[incr ::commits] * 0}}
        set ::commits 0
        ::_burst hold
        set held [::_burst holding]
        $db transaction { $db eval {INSERT INTO burst_t VALUES (1)} }
        ::_burst submit {}
        $db transaction { $db eval {INSERT INTO burst_t VALUES (2)} }
        set before [::_burst_other eval {SELECT count(*) FROM burst_t}]
        set mine [$db eval {SELECT x FROM burst_t ORDER BY x}]
        set during $::commits
        ::_burst settle
        $db commit_hook {}
        list $held $during $before $mine $::commits [::_burst holding] \
            [::_burst_other eval {SELECT x FROM burst_t ORDER BY x}]
    } -result {1 0 0 {1 2} 1 0 {1 2}}

test storage-burst-failed-transaction-alone {a module transaction that fails inside a hold rolls back its own writes alone; the burst's others commit} \
    -setup {
        set dir [file tempdir tacky-burst]
        set path [file join $dir burst.db]
        tacky_store ::_burst -path $path
        set db [::_burst db]
        $db eval {CREATE TABLE burst_t(x)}
    } -cleanup {
        ::_burst destroy
        file delete -force $dir
    } -body {
        ::_burst hold
        $db transaction { $db eval {INSERT INTO burst_t VALUES (1)} }
        catch { $db transaction { $db eval {INSERT INTO burst_t VALUES (2)}; error boom } }
        $db transaction { $db eval {INSERT INTO burst_t VALUES (3)} }
        ::_burst settle
        ::_burst destroy
        tacky_store ::_burst -path $path
        [::_burst db] eval {SELECT x FROM burst_t ORDER BY x}
    } -result {1 3}

test storage-burst-close-settles {closing a store with a hold open commits it, as does an export} \
    -setup {
        set dir [file tempdir tacky-burst]
        set path [file join $dir burst.db]
        set copy [file join $dir burst-copy.db]
        tacky_store ::_burst -path $path
        [::_burst db] eval {CREATE TABLE burst_t(x)}
    } -cleanup {
        catch {::_burst destroy}
        file delete -force $dir
    } -body {
        ::_burst hold
        [::_burst db] eval {INSERT INTO burst_t VALUES (1)}
        ::_burst export_to $copy
        set exported [::_burst holding]
        ::_burst hold
        [::_burst db] eval {INSERT INTO burst_t VALUES (2)}
        ::_burst destroy
        tacky_store ::_burst -path $path
        list $exported [[::_burst db] eval {SELECT x FROM burst_t ORDER BY x}]
    } -result {0 {1 2}}

# -- the per-account files' old name ----------------------------------------

test storage-legacy-axst-files-are-renamed {an install from before the rename finds its .axst stores as .aps on the first start} \
    -setup {
        lassign [storagetest_newdirs] cfg data cache
        # A real store under the old name, with a WAL sidecar beside it, and
        # one whose .aps twin already exists and which must stay as it is.
        tacky_store ::_legacy -path [file join $data foo@example.com.axst]
        ::_legacy account_id foo@example.com
        ::_legacy destroy
        set fh [open [file join $data foo@example.com.axst-wal] wb]; close $fh
        set fh [open [file join $data bar@example.com.axst] wb]; puts -nonewline $fh old; close $fh
        set fh [open [file join $data bar@example.com.aps] wb]; puts -nonewline $fh new; close $fh
        tacky_driver create ::tacky -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
    } -cleanup {
        tacky destroy
        file delete -force $cfg
    } -body {
        set names [lsort [lmap f [glob -directory $data -tails *] {set f}]]
        set fh [open [file join $data bar@example.com.aps] rb]; set kept [read $fh]; close $fh
        list $names $kept [tacky storage status]
    } -result {{bar@example.com.aps bar@example.com.axst foo@example.com.aps foo@example.com.aps-wal} new plaintext}

# -- status: locked (non-transient, garbage accounts.db) --------------------

test storage-status-locked {a garbage accounts.db reports locked and defers setup} \
    -setup {
        lassign [storagetest_newdirs] cfg data cache
        storagetest_plantgarbage [file join $cfg accounts.db]
        tacky_driver create ::tacky -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
    } -cleanup {
        tacky destroy
        file delete -force $cfg
    } -body {
        tacky storage status
    } -result {locked}

test storage-locked-account-unavailable {other modules aren't installed while locked} \
    -setup {
        lassign [storagetest_newdirs] cfg data cache
        storagetest_plantgarbage [file join $cfg accounts.db]
        tacky_driver create ::tacky -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
    } -cleanup {
        tacky destroy
        file delete -force $cfg
    } -body {
        expr {[catch {tacky account list}] != 0}
    } -result {1}

test storage-unlock-wrong-passphrase-stays-locked {a passphrase that can't read it stays locked and is retryable} \
    -setup {
        lassign [storagetest_newdirs] cfg data cache
        storagetest_plantgarbage [file join $cfg accounts.db]
        tacky_driver create ::tacky -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
    } -cleanup {
        tacky destroy
        file delete -force $cfg
    } -body {
        set failed1 [expr {[catch {tacky storage unlock -passphrase one}] != 0}]
        set status1 [tacky storage status]
        set failed2 [expr {[catch {tacky storage unlock -passphrase two}] != 0}]
        set status2 [tacky storage status]
        list $failed1 $status1 $failed2 $status2
    } -result {1 locked 1 locked}

# -- unlock/encrypt/decrypt precondition errors -----------------------------

test storage-unlock-when-plaintext-errors {unlock when not locked is rejected} \
    -setup {
        tacky_driver create ::tacky -media-backend remote
    } -cleanup {
        tacky destroy
    } -body {
        catch {tacky storage unlock -passphrase x} err
        set err
    } -result {storage is not locked}

test storage-encrypt-when-locked-errors {encrypt requires plaintext} \
    -setup {
        lassign [storagetest_newdirs] cfg data cache
        storagetest_plantgarbage [file join $cfg accounts.db]
        tacky_driver create ::tacky -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
    } -cleanup {
        tacky destroy
        file delete -force $cfg
    } -body {
        catch {tacky storage encrypt -passphrase x} err
        set err
    } -result {storage is not plaintext}

test storage-decrypt-when-plaintext-errors {decrypt requires unlocked} \
    -setup {
        tacky_driver create ::tacky -media-backend remote
    } -cleanup {
        tacky destroy
    } -body {
        catch {tacky storage decrypt} err
        set err
    } -result {storage is not unlocked}

# -- request_encrypt/request_decrypt/cancel_pending -----------------------------

test storage-request-encrypt-sets-pending-status \
    {request_encrypt records intent without touching any file; status reflects it immediately} \
    -setup {
        lassign [storagetest_newdirs] cfg data cache
        tacky_driver create ::tacky -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
    } -cleanup {
        tacky destroy
        file delete -force $cfg
    } -body {
        set before [tacky storage status]
        tacky storage request_encrypt
        list $before [tacky storage status] [file exists [file join $cfg .storage-pending]]
    } -result {plaintext pending-encrypt 1}

test storage-request-encrypt-requires-persistent-storage {transient mode has nothing to migrate} \
    -setup {
        tacky_driver create ::tacky -media-backend remote
    } -cleanup {
        tacky destroy
    } -body {
        catch {tacky storage request_encrypt} err
        set err
    } -result {local storage encryption requires persistent storage}

test storage-request-encrypt-requires-plaintext {request_encrypt requires plaintext, like encrypt itself} \
    -setup {
        lassign [storagetest_newdirs] cfg data cache
        storagetest_plantgarbage [file join $cfg accounts.db]
        tacky_driver create ::tacky -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
    } -cleanup {
        tacky destroy
        file delete -force $cfg
    } -body {
        catch {tacky storage request_encrypt} err
        set err
    } -result {storage is not plaintext}

test storage-request-encrypt-rejects-when-already-pending {a second request is rejected, not silently replaced} \
    -setup {
        lassign [storagetest_newdirs] cfg data cache
        tacky_driver create ::tacky -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        tacky storage request_encrypt
    } -cleanup {
        tacky destroy
        file delete -force $cfg
    } -body {
        catch {tacky storage request_encrypt} err
        set err
    } -result {a storage migration is already pending}

test storage-request-decrypt-requires-unlocked {request_decrypt requires unlocked, like decrypt itself} \
    -setup {
        lassign [storagetest_newdirs] cfg data cache
        tacky_driver create ::tacky -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
    } -cleanup {
        tacky destroy
        file delete -force $cfg
    } -body {
        catch {tacky storage request_decrypt} err
        set err
    } -result {storage is not unlocked}

test storage-cancel-pending-errors-when-nothing-pending {cancel_pending errors rather than silently no-op'ing} \
    -setup {
        tacky_driver create ::tacky -media-backend remote
    } -cleanup {
        tacky destroy
    } -body {
        catch {tacky storage cancel_pending} err
        set err
    } -result {nothing is pending}

test storage-cancel-pending-clears-marker {cancel_pending reverts status to the plain (unmigrated) state} \
    -setup {
        lassign [storagetest_newdirs] cfg data cache
        tacky_driver create ::tacky -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        tacky storage request_encrypt
    } -cleanup {
        tacky destroy
        file delete -force $cfg
    } -body {
        set before [tacky storage status]
        tacky storage cancel_pending
        list $before [tacky storage status]
    } -result {pending-encrypt plaintext}

test storage-cancel-pending-encrypt-completes-boot \
    {cancelling the pre-boot encrypt gate installs the modules the constructor deferred} \
    -setup {
        lassign [storagetest_newdirs] cfg data cache
        tacky_driver create ::tacky -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        tacky storage request_encrypt
        tacky destroy
    } -cleanup {
        catch {tacky destroy}
        file delete -force $cfg
    } -body {
        tacky_driver create ::tacky -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        set results {}
        lappend results relaunch=[tacky storage status]
        tacky storage cancel_pending
        lappend results settings-usable=[expr {![catch {tacky setting get -key log_to_file}]}]
        lappend results accounts-usable=[expr {![catch {tacky account list}]}]
        set results
    } -result {relaunch=pending-encrypt settings-usable=1 accounts-usable=1}

test storage-cancel-pending-decrypt-completes-boot \
    {cancelling the pre-boot decrypt gate installs the modules unlock deferred} \
    -setup {
        lassign [storagetest_newdirs] cfg data cache
        tacky_driver create ::tacky -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        tacky storage encrypt -passphrase cancelpass
        tacky storage request_decrypt
        tacky destroy
    } -cleanup {
        catch {tacky destroy}
        file delete -force $cfg
    } -body {
        tacky_driver create ::tacky -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        set results {}
        tacky storage unlock -passphrase cancelpass
        lappend results after-unlock=[tacky storage status]
        tacky storage cancel_pending
        lappend results after-cancel=[tacky storage status]
        lappend results settings-usable=[expr {![catch {tacky setting get -key log_to_file}]}]
        set results
    } -result {after-unlock=pending-decrypt after-cancel=unlocked settings-usable=1}

test storage-cancel-pending-decrypt-while-locked-stays-locked \
    {cancelling a decrypt before unlocking leaves storage locked, boot still deferred} \
    -setup {
        lassign [storagetest_newdirs] cfg data cache
        tacky_driver create ::tacky -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        tacky storage encrypt -passphrase cancelpass
        tacky storage request_decrypt
        tacky destroy
    } -cleanup {
        catch {tacky destroy}
        file delete -force $cfg
    } -body {
        tacky_driver create ::tacky -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        set results {}
        tacky storage cancel_pending
        lappend results status=[tacky storage status]
        lappend results settings-installed=[expr {![catch {tacky setting get -key log_to_file}]}]
        tacky storage unlock -passphrase cancelpass
        lappend results after-unlock=[tacky storage status]
        lappend results settings-usable=[expr {![catch {tacky setting get -key log_to_file}]}]
        set results
    } -result {status=locked settings-installed=0 after-unlock=unlocked settings-usable=1}

# -- stale pending markers self-heal at construction -------------------------

test storage-stale-encrypt-marker-cleaned-when-actually-locked \
    {an "encrypt" marker surviving a migration that actually completed (crash before marker cleanup) is discarded, not mistaken for a fresh request} \
    -setup {
        lassign [storagetest_newdirs] cfg data cache
        # A real completed encrypt: the db is genuinely locked, but the
        # marker never got cleaned up (simulating a crash in that window).
        storagetest_plantgarbage [file join $cfg accounts.db]
        set fh [open [file join $cfg .storage-pending] w]
        puts -nonewline $fh "encrypt"
        close $fh
        tacky_driver create ::tacky -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
    } -cleanup {
        tacky destroy
        file delete -force $cfg
    } -body {
        list [tacky storage status] [file exists [file join $cfg .storage-pending]]
    } -result {locked 0}

test storage-stale-decrypt-marker-cleaned-when-actually-plaintext \
    {a "decrypt" marker surviving a migration that actually completed is discarded on a now-plaintext db} \
    -setup {
        lassign [storagetest_newdirs] cfg data cache
        set fh [open [file join $cfg .storage-pending] w]
        puts -nonewline $fh "decrypt"
        close $fh
        tacky_driver create ::tacky -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
    } -cleanup {
        tacky destroy
        file delete -force $cfg
    } -body {
        list [tacky storage status] [file exists [file join $cfg .storage-pending]]
    } -result {plaintext 0}

# -- encrypt/decrypt disconnect connected accounts rather than erroring -----

test storage-encrypt-disconnects-connected-account \
    {encrypt destroys a live client instead of erroring, then proceeds} \
    -setup {
        storagetest_stub_tacky
        rename conn _real_conn
        rename mock_conn conn
        lassign [storagetest_newdirs] cfg data cache
        tacky_type create ::t -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        t account add -acc foo@example.com
        set client [t client foo@example.com]
        $client conn fire_state connected
    } -cleanup {
        t destroy
        storagetest_unstub_tacky
        rename conn mock_conn
        rename _real_conn conn
        file delete -force $cfg
    } -body {
        set failed [expr {[catch {t storage encrypt -passphrase testpass}] != 0}]
        # A destroyed (not merely disconnected) client is what actually
        # closes its db handle - see DisconnectAllAccounts in tacky/xmpp/client/installation.tcl for
        # why that matters (WAL checkpoint before the file gets swapped).
        set stillExists [expr {[info commands $client] ne ""}]
        # encrypt now reopens accounts.db against the freshly-swapped file
        # and proceeds straight into unlocked, in this same process - no
        # restart needed (that's the whole point of the pre-boot gate
        # redesign), so `status` reporting unlocked here is correct.
        list $failed $stillExists [t storage status]
    } -result {0 0 unlocked}

# Regression: a real per-account db opened the normal way (client.tcl sets
# WAL mode) leaves -wal/-shm sidecar files on disk. Merely disconnecting the
# client (not destroying it) left its db handle open through the whole
# migration; the sidecars were never checkpointed away, so they survived the
# swap still tied to the pre-migration (plaintext) page contents, corrupting
# the very next open with "file is not a database". Only reproduces with a
# real client (this test's whole point) - every other migration test here
# manipulates sqlite files directly and never opens one through client.tcl.
test storage-encrypt-checkpoints-live-wal-connection \
    {a live WAL-mode client survives being encrypted around, decrypted back, and relaunched} \
    -setup {
        storagetest_stub_tacky
        lassign [storagetest_newdirs] cfg data cache
        tacky_type create ::t -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        t account add -acc foo@example.com
        set client [t client foo@example.com]
        [$client store] commit [list [::tacky::core::storage::op_module_put_text \
            [$client account_id] scratch x hello]]
    } -cleanup {
        catch {t destroy}
        storagetest_unstub_tacky
        file delete -force $cfg
    } -body {
        set results {}
        lappend results walBefore=[file exists [file join $data foo@example.com.aps-wal]]

        t storage encrypt -passphrase walpass
        t destroy

        tacky_type create ::t -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        lappend results relaunchStatus=[t storage status]
        t storage unlock -passphrase walpass
        set openErr [catch {t client foo@example.com} client2]
        lappend results openAfterEncrypt=$openErr
        if {!$openErr} {
            lappend results rowsAfterEncrypt=[[$client2 store] module_get_text [$client2 account_id] scratch x]
            [$client2 store] commit [list [::tacky::core::storage::op_module_put_text \
                [$client2 account_id] scratch y world]]
        }

        t storage decrypt
        t destroy

        tacky_type create ::t -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        set openErr2 [catch {t client foo@example.com} client3]
        lappend results openAfterDecrypt=$openErr2
        if {!$openErr2} {
            lappend results rowsAfterDecrypt=[list \
                [[$client3 store] module_get_text [$client3 account_id] scratch x] \
                [[$client3 store] module_get_text [$client3 account_id] scratch y]]
        }
        set results
    } -result {walBefore=1 relaunchStatus=locked openAfterEncrypt=0 rowsAfterEncrypt=hello openAfterDecrypt=0 {rowsAfterDecrypt=hello world}}

# -- MigrateDbFiles / MigrateAttachFiles ------------------------------------

test storage-migrate-db-files {accounts.db plus one per account, none missing} \
    -setup {
        storagetest_stub_tacky
        lassign [storagetest_newdirs] cfg data cache
        tacky_type create ::t -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        t account add -acc foo@example.com
        t account add -acc bar@example.com
    } -cleanup {
        t destroy
        storagetest_unstub_tacky
        file delete -force $cfg
    } -body {
        set want [lsort [list [file join $cfg accounts.db] \
            [file join $data foo@example.com.aps] \
            [file join $data bar@example.com.aps]]]
        expr {[lsort [t storage MigrateDbFiles]] eq $want}
    } -result {1}

test storage-migrate-attach-files-empty {no attachments dir yet is an empty list, not an error} \
    -setup {
        storagetest_stub_tacky
        lassign [storagetest_newdirs] cfg data cache
        tacky_type create ::t -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
    } -cleanup {
        t destroy
        storagetest_unstub_tacky
        file delete -force $cfg
    } -body {
        t storage MigrateAttachFiles [dict create somehash x]
    } -result {}

test storage-migrate-attach-files-selects-matching-hashes-only \
    {only a file whose hash is a key in the given set is selected; a plain file is left alone} \
    -setup {
        storagetest_stub_tacky
        lassign [storagetest_newdirs] cfg data cache
        file mkdir [file join $data attachments]
        close [open [file join $data attachments omemohash.png] w]
        close [open [file join $data attachments plainhash.jpg] w]
        tacky_type create ::t -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
    } -cleanup {
        t destroy
        storagetest_unstub_tacky
        file delete -force $cfg
    } -body {
        lmap p [t storage MigrateAttachFiles [dict create omemohash x]] { file tail $p }
    } -result {omemohash.png}

# -- OmemoAttachUrlsByAccount / OmemoAttachKeys ------------------------------

# Plant one message carrying an attachment in an account's (plaintext) store,
# the way a download recorded against its history would leave it.
proc storagetest_plant_chat_message {jidStoreFile url} {
    set jid [file rootname [file tail $jidStoreFile]]
    tacky_store ::_storagetestmsgstore -path $jidStoreFile
    set atts [list [dict create url $url type file name f size "" mime ""]]
    tacky_messagestore ::_storagetestms -store ::_storagetestmsgstore \
        -account [::_storagetestmsgstore account_id $jid]
    ::_storagetestms store [list [dict create timestamp 1 chat_jid peer@example.com \
        from_jid peer@example.com body "" server_id "" own_id "" raw_xml "" \
        attachments $atts]]
    ::_storagetestms destroy
    ::_storagetestmsgstore destroy
}

set storagetest_aesUrl \
    "aesgcm://example.com/upload/pic.png#[string repeat 00 12][string repeat 11 32]"
set storagetest_omemoHash [attachment_url_hash $storagetest_aesUrl]

test storage-omemo-attach-urls-by-account \
    {only aesgcm urls are picked up, keyed by account jid and url hash} \
    -setup {
        storagetest_stub_tacky
        lassign [storagetest_newdirs] cfg data cache
        tacky_type create ::t -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        t account add -acc foo@example.com
        storagetest_plant_chat_message [file join $data foo@example.com.aps] \
            $storagetest_aesUrl
    } -cleanup {
        t destroy
        storagetest_unstub_tacky
        file delete -force $cfg
    } -body {
        dict get [t storage OmemoAttachUrlsByAccount] foo@example.com \
            $storagetest_omemoHash
    } -result $storagetest_aesUrl

# OmemoAttachKeys only ever runs once genuinely unlocked (decrypt requires
# State=unlocked, which is what sets Passphrase) - so this goes through a
# real encrypt+unlock cycle rather than poking Passphrase from outside.
test storage-omemo-attach-keys \
    {attachment_key rows are read back per account, keyed by hash} \
    -setup {
        storagetest_stub_tacky
        lassign [storagetest_newdirs] cfg data cache
        tacky_type create ::t -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        t account add -acc foo@example.com
        t storage encrypt -passphrase testpass
        t destroy
        tacky_type create ::t -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        t storage unlock -passphrase testpass
        [t client foo@example.com] file StoreAttachKey keyedhash ivbytes keybytes
        t DisconnectAllAccounts
    } -cleanup {
        t destroy
        storagetest_unstub_tacky
        file delete -force $cfg
    } -body {
        dict get [t storage OmemoAttachKeys] keyedhash
    } -result {ivbytes keybytes}

# -- another account's key row, through its store on disk --------------------

# A cached file is the installation's and its key rows are each account's
# (atrest.tcl attachment_key). backend's attachKeyRows answers the other
# accounts' rows for a hash and attachKeyDrop deletes the ones that matched
# a file decrypted in place: a built client's through its file module, an
# account with no client through its .aps opened for the call
# (AccountStoreKeyRow), so a dormant account is never built for it.
proc storagetest_put_key_row {data jid hash iv key} {
    tacky_store ::_kr -path [file join $data $jid.aps]
    try {
        ::_kr commit [list [::tacky::core::storage::op_module_put_text \
            [::_kr account_id $jid] attachment_key $hash \
            [list [binary encode base64 $iv] [binary encode base64 $key]]]]
    } finally {
        ::_kr destroy
    }
}
proc storagetest_key_row {data jid hash} {
    tacky_store ::_kr -path [file join $data $jid.aps]
    try {
        return [::_kr module_get_text [::_kr account_id $jid] attachment_key $hash]
    } finally {
        ::_kr destroy
    }
}

test storage-attach-key-rows-of-dormant-accounts-come-from-their-stores \
    {a dormant account's key row is read and dropped through its .aps without its client being built; a built one's through its client} \
    -setup {
        storagetest_stub_tacky
        lassign [storagetest_newdirs] cfg data cache
        tacky_type create ::t -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        foreach jid {foo@example.com bar@example.com baz@example.com} { t account add -acc $jid }
        [t client foo@example.com] file StoreAttachKey h1 ivA keyA
        storagetest_put_key_row $data bar@example.com h1 ivA keyA
        storagetest_put_key_row $data baz@example.com h1 ivB keyB
    } -cleanup {
        catch {t destroy}
        storagetest_unstub_tacky
        file delete -force $cfg
    } -body {
        set all [lsort -index 0 -stride 2 [t attachKeyRows h1]]
        set others [lsort -index 0 -stride 2 [t attachKeyRows h1 foo@example.com]]
        set none [t attachKeyRows nosuchhash]
        t attachKeyDrop h1 {ivA keyA} foo@example.com
        list $all $others $none \
            built=[expr {[info commands t.client(bar@example.com)] ne ""
                || [info commands t.client(baz@example.com)] ne ""}] \
            bar=[storagetest_key_row $data bar@example.com h1] \
            baz=[expr {[storagetest_key_row $data baz@example.com h1] ne ""}] \
            foo=[[t client foo@example.com] file AttachKeyRow h1]
    } -result {{bar@example.com {ivA keyA} baz@example.com {ivB keyB} foo@example.com {ivA keyA}} {bar@example.com {ivA keyA} baz@example.com {ivB keyB}} {} built=0 bar= baz=1 {foo=ivA keyA}}

test storage-the-sweep-of-direct-transfers-spares-every-account {the first <Ready> of one account deletes what a crash left of direct transfers, and neither another account's receive under way nor a start another keeps, its client built or not} \
    -setup {
        storagetest_stub_tacky
        lassign [storagetest_newdirs] cfg data cache
        tacky_type create ::t -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        foreach jid {foo@example.com bar@example.com baz@example.com} { t account add -acc $jid }
    } -cleanup {
        catch {t destroy}
        storagetest_unstub_tacky
        file delete -force $cfg
    } -body {
        set dir [file join $cache attachments p2p]
        file mkdir $dir
        foreach n {crash.part staged.enc kept-bar.part kept-baz.part} { close [open [file join $dir $n] w] }
        # bar receives a file and keeps the start of another; baz, whose
        # client is not built, keeps one.
        set bar [t client bar@example.com]
        set var [$bar.jinglefile.sessions info vars Sessions]
        dict set $var s1 [$bar jinglefile NewSession s1 bob@example.com/r 0 recv]
        set live [$bar jinglefile OpenPart s1]
        $bar jinglefile StatePut p2p_partial k1 [file join $dir kept-bar.part]
        tacky_store ::_kr -path [file join $data baz@example.com.aps]
        ::_kr commit [list [::tacky::core::storage::op_module_put_text \
            [::_kr account_id baz@example.com] p2p_partial k2 [file join $dir kept-baz.part]]]
        ::_kr destroy
        [t client foo@example.com] jinglefile OnFreshStream
        list live=[file exists $live] [lsort [lmap f [glob -directory $dir *] {
            if {$f eq $live} continue
            file tail $f
        }]] built=[expr {[info commands t.client(baz@example.com)] ne ""}]
    } -result {live=1 {kept-bar.part kept-baz.part} built=0}

test storage-attach-key-rows-of-a-dormant-account-without-a-store \
    {an account with no .aps on disk yet, or any account of a transient backend without a client, has no row to give} \
    -setup {
        storagetest_stub_tacky
        lassign [storagetest_newdirs] cfg data cache
        tacky_type create ::t -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        tacky_type create ::tt -media-backend remote
        foreach jid {foo@example.com bar@example.com} { t account add -acc $jid; tt account add -acc $jid }
        [t client foo@example.com] file StoreAttachKey h1 ivA keyA
        [tt client foo@example.com] file StoreAttachKey h1 ivA keyA
        file delete -force {*}[glob -nocomplain [file join $data bar@example.com.aps*]]
    } -cleanup {
        catch {t destroy}
        catch {tt destroy}
        storagetest_unstub_tacky
        file delete -force $cfg
    } -body {
        list [t attachKeyRows h1 foo@example.com] [tt attachKeyRows h1 foo@example.com] \
            [file exists [file join $data bar@example.com.aps]] \
            [lsort -index 0 -stride 2 [tt attachKeyRows h1]]
    } -result {{} {} 0 {foo@example.com {ivA keyA}}}

# -- SealAttachFile (the actual attachment crypto) --------------------------

test storage-seal-attach-file-roundtrip \
    {sealing produces the share's ciphertext under the url's own key and iv, and a file already that ciphertext is not staged} \
    -setup {
        storagetest_stub_tacky
        lassign [storagetest_newdirs] cfg data cache
        tacky_type create ::t -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        set live [file join $data plain.bin]
        set fh [open $live wb]; puts -nonewline $fh "some attachment bytes"; close $fh
        set enc [file join $data enc.bin]
    } -cleanup {
        t destroy
        storagetest_unstub_tacky
        file delete -force $cfg
    } -body {
        set url "aesgcm://example.com/up/x.bin#[string repeat 00 12][string repeat 11 32]"
        set r [t storage SealAttachFile $live $enc $url]
        lassign $r iv key wrote
        set fh [open $enc rb]; set ct [read $fh]; close $fh
        set fh [open $live rb]; set pt [read $fh]; close $fh
        set again [t storage SealAttachFile $enc [file join $data again.bin] $url]
        list [expr {$ct ne $pt}] [::tacky::omemo::media_decrypt $key $iv $ct] \
            urlkey=[expr {[list $iv $key] eq [lrange [aesgcm_parse $url] 1 2]}] $wrote \
            [lindex $again 2] [file exists [file join $data again.bin]]
    } -result {1 {some attachment bytes} urlkey=1 1 0 0}

# -- Full encrypt/relaunch/unlock/decrypt cycle ------------------------------

test storage-full-migration-cycle \
    {a plaintext OMEMO attachment is sealed by encrypt and stays sealed under its key row through relaunch+unlock and decrypt; a plain attachment is never touched} \
    -setup {
        storagetest_stub_tacky
        lassign [storagetest_newdirs] cfg data cache
        tacky_type create ::t -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        t account add -acc foo@example.com

        # A plaintext-mode download of an OMEMO attachment, already on disk
        # and recorded against the account's message history - the case
        # `storage encrypt` has to retroactively pick up.
        set aesUrl "aesgcm://example.com/up/pic.png#[string repeat 00 12][string repeat 11 32]"
        set omemoHash [attachment_url_hash $aesUrl]
        file mkdir [file join $data attachments]
        set omemoFull [file join $data attachments $omemoHash.png]
        set fh [open $omemoFull wb]
        puts -nonewline $fh "plaintext attachment bytes"
        close $fh
        storagetest_plant_chat_message [file join $data foo@example.com.aps] $aesUrl

        # A plain (non-OMEMO) attachment alongside it - must never be touched.
        set plainFull [file join $data attachments plainhash.jpg]
        set fh [open $plainFull wb]
        puts -nonewline $fh "plain jpg bytes"
        close $fh
    } -cleanup {
        catch {t destroy}
        catch {t2 destroy}
        storagetest_unstub_tacky
        file delete -force $cfg
    } -body {
        set results {}

        t storage encrypt -passphrase "correct horse battery staple"
        set fh [open $omemoFull rb]; set ct [read $fh]; close $fh
        lappend results changed=[expr {$ct ne "plaintext attachment bytes"}]
        set fh [open $plainFull rb]; set plainStillPlain [read $fh]; close $fh
        lappend results plain-untouched=[expr {$plainStillPlain eq "plain jpg bytes"}]

        # The per-account file is keyed by the DEK the passphrase unwraps,
        # never by the passphrase itself; tacky_storage hands the key out
        # while unlocked.
        tacky_store ::_fullcycle -path [file join $data foo@example.com.aps] \
            -rawkey [t storage rawkey]
        set keyText [::_fullcycle module_get_text [::_fullcycle account_id foo@example.com] \
            attachment_key $omemoHash]
        set gotKey [expr {$keyText ne ""}]
        lassign $keyText ivB64 keyB64
        set gotIv [binary decode base64 $ivB64]
        set gotKeyBytes [binary decode base64 $keyB64]
        lappend results keyrow=$gotKey
        lappend results recovers=[expr {
            [::tacky::omemo::media_decrypt $gotKeyBytes $gotIv $ct] eq "plaintext attachment bytes"
        }]
        ::_fullcycle destroy

        t destroy
        tacky_type create ::t2 -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        lappend results relaunch-status=[t2 storage status]
        t2 storage unlock -passphrase "correct horse battery staple"
        lappend results unlocked-status=[t2 storage status]

        t2 storage decrypt
        set fh [open $omemoFull rb]; set after [read $fh]; close $fh
        lappend results still-sealed=[expr {$after eq $ct}]

        tacky_store ::_fullcycle2 -path [file join $data foo@example.com.aps]
        lappend results keyrows-after-decrypt=[expr {[llength \
            [::_fullcycle2 module_prefix [::_fullcycle2 account_id foo@example.com] \
                attachment_key]] / 2}]
        ::_fullcycle2 destroy

        set results
    } -result [list changed=1 plain-untouched=1 keyrow=1 recovers=1 \
        relaunch-status=locked unlocked-status=unlocked still-sealed=1 \
        keyrows-after-decrypt=1]

proc up_readb_storage {path} {
    set f [open $path rb]
    try { return [read $f] } finally { close $f }
}

# (Its client is built for the walk; one that is there already is not enough.)
test storage-keep-decrypted-reaches-a-disabled-account-s-files \
    {keep_attachments_decrypted turned off seals the plaintext OMEMO file of a disabled account whose client nobody built, and turned on opens it again, after a restart too} \
    -setup {
        storagetest_stub_tacky
        lassign [storagetest_newdirs] cfg data cache
        proc storagetest_start {} {
            upvar cfg cfg data data cache cache
            tacky_type create ::t -media-backend remote -transient 0 \
                -config-dir $cfg -data-dir $data -cache-dir $cache
        }
        proc storagetest_swept {} {
            set c [t client foo@example.com]
            for {set i 0} {$i < 1000 && [$c file Sweeping]} {incr i} { update }
        }
        storagetest_start
        t account add -acc foo@example.com -enabled 0
        t setting set -key keep_attachments_decrypted -value 1
        set aesUrl "aesgcm://example.com/up/pic.png#[string repeat 00 12][string repeat 11 32]"
        set omemoFull [file join $data attachments [attachment_url_hash $aesUrl].png]
        file mkdir [file dirname $omemoFull]
        set fh [open $omemoFull wb]; puts -nonewline $fh "plaintext attachment bytes"; close $fh
        storagetest_plant_chat_message [file join $data foo@example.com.aps] $aesUrl
        t destroy
    } -cleanup {
        catch {t destroy}
        rename storagetest_start {}
        rename storagetest_swept {}
        storagetest_unstub_tacky
        file delete -force $cfg
    } -body {
        set res {}
        foreach v {0 1} {
            storagetest_start
            lappend res built=[expr {[info commands ::t.client(foo@example.com)] ne ""}]
            t setting set -key keep_attachments_decrypted -value $v
            lappend res there=[expr {[info commands ::t.client(foo@example.com)] ne ""}]
            storagetest_swept
            lappend res plain=[expr {[up_readb_storage $omemoFull] eq "plaintext attachment bytes"}]
            t destroy
        }
        set res
    } -result {built=0 there=1 plain=0 built=0 there=1 plain=1}

# OMEMO files are ciphertext under their key rows in every storage mode
# (files/file.tcl), so `encrypt` seals only what is still plaintext and
# `decrypt` leaves every file as it is.
test storage-encrypt-keeping-decrypted-leaves-files-plaintext \
    {with keep_attachments_decrypted on, encrypt leaves a plaintext OMEMO file as it is, with no key row} \
    -setup {
        storagetest_stub_tacky
        lassign [storagetest_newdirs] cfg data cache
        tacky_type create ::t -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        t account add -acc foo@example.com
        t setting set -key keep_attachments_decrypted -value 1
        set aesUrl "aesgcm://example.com/up/pic.png#[string repeat 00 12][string repeat 11 32]"
        set omemoHash [attachment_url_hash $aesUrl]
        file mkdir [file join $data attachments]
        set omemoFull [file join $data attachments $omemoHash.png]
        set fh [open $omemoFull wb]; puts -nonewline $fh "plaintext attachment bytes"; close $fh
        storagetest_plant_chat_message [file join $data foo@example.com.aps] $aesUrl
    } -cleanup {
        catch {t destroy}
        storagetest_unstub_tacky
        file delete -force $cfg
    } -body {
        t storage encrypt -passphrase "correct horse battery staple"
        tacky_store ::_kd -path [file join $data foo@example.com.aps] -rawkey [t storage rawkey]
        set rows [llength [::_kd module_prefix [::_kd account_id foo@example.com] attachment_key]]
        ::_kd destroy
        list plain=[expr {[up_readb_storage $omemoFull] eq "plaintext attachment bytes"}] rows=$rows
    } -result {plain=1 rows=0}

# Two accounts holding one url hold one file: encrypt sealed it once per
# account under a fresh key each time, into the same staged path, so only the
# last account's row opened it (the files audit, 3). It is sealed once now,
# under the url's own key, and both accounts get that row.
test storage-encrypt-two-accounts-one-file \
    {storage encrypt over a plaintext OMEMO file two accounts share seals it once under the url's key, both rows opening it} \
    -setup {
        storagetest_stub_tacky
        lassign [storagetest_newdirs] cfg data cache
        tacky_type create ::t -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        t account add -acc foo@example.com
        t account add -acc bar@example.com
        set url "aesgcm://example.com/up/pic.png#[string repeat 00 12][string repeat 11 32]"
        set h [attachment_url_hash $url]
        file mkdir [file join $data attachments]
        set full [file join $data attachments $h.png]
        set fh [open $full wb]; puts -nonewline $fh "shared plaintext"; close $fh
        storagetest_plant_chat_message [file join $data foo@example.com.aps] $url
        storagetest_plant_chat_message [file join $data bar@example.com.aps] $url
    } -cleanup {
        catch {t destroy}
        storagetest_unstub_tacky
        file delete -force $cfg
    } -body {
        t storage encrypt -passphrase "correct horse battery staple"
        set ct [up_readb_storage $full]
        lassign [aesgcm_parse $url] - uiv ukey
        set res [list urlkey=[expr {![catch {::tacky::omemo::media_decrypt $ukey $uiv $ct} p]
            && $p eq "shared plaintext"}]]
        foreach jid {foo@example.com bar@example.com} {
            tacky_store ::_k -path [file join $data $jid.aps] -rawkey [t storage rawkey]
            set row [::_k module_get_text [::_k account_id $jid] attachment_key $h]
            ::_k destroy
            lassign $row ivB keyB
            lappend res $jid=[expr {![catch {::tacky::omemo::media_decrypt \
                [binary decode base64 $keyB] [binary decode base64 $ivB] $ct} p]
                && $p eq "shared plaintext"}]
        }
        set res
    } -result {urlkey=1 foo@example.com=1 bar@example.com=1}

test storage-full-migration-cycle-sealed-files \
    {encrypt seals a plaintext OMEMO file and skips one already sealed; decrypt leaves both ciphertext with their key rows} \
    -setup {
        storagetest_stub_tacky
        lassign [storagetest_newdirs] cfg data cache
        tacky_type create ::t -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        t account add -acc foo@example.com

        # One OMEMO file still plaintext (from the keep-decrypted era) ...
        set aesUrl "aesgcm://example.com/up/pic.png#[string repeat 00 12][string repeat 11 32]"
        set omemoHash [attachment_url_hash $aesUrl]
        file mkdir [file join $data attachments]
        set omemoFull [file join $data attachments $omemoHash.png]
        set fh [open $omemoFull wb]; puts -nonewline $fh "plaintext attachment bytes"; close $fh
        storagetest_plant_chat_message [file join $data foo@example.com.aps] $aesUrl

        # ... and one already sealed under a key row, as downloads are kept.
        set aesUrl2 "aesgcm://example.com/up/sealed.png#[string repeat 22 12][string repeat 33 32]"
        set sealedHash [attachment_url_hash $aesUrl2]
        set enc [::tacky::omemo::media_encrypt "already sealed bytes"]
        set sealedFull [file join $data attachments $sealedHash.png]
        set fh [open $sealedFull wb]; puts -nonewline $fh [dict get $enc ct]; close $fh
        storagetest_plant_chat_message [file join $data foo@example.com.aps] $aesUrl2
        tacky_store ::_otfstore -path [file join $data foo@example.com.aps]
        ::_otfstore commit [list [::tacky::core::storage::op_module_put_text \
            [::_otfstore account_id foo@example.com] attachment_key $sealedHash \
            [list [binary encode base64 [dict get $enc iv]] [binary encode base64 [dict get $enc key]]]]]
        ::_otfstore destroy
    } -cleanup {
        catch {t destroy}
        catch {t2 destroy}
        storagetest_unstub_tacky
        file delete -force $cfg
    } -body {
        set results {}
        t storage encrypt -passphrase "correct horse battery staple"
        set ct [up_readb_storage $omemoFull]
        lappend results sealed=[expr {$ct ne "plaintext attachment bytes"}] \
            untouched=[expr {[up_readb_storage $sealedFull] eq [dict get $enc ct]}]
        tacky_store ::_otf2 -path [file join $data foo@example.com.aps] -rawkey [t storage rawkey]
        set acc [::_otf2 account_id foo@example.com]
        lappend results rows=[expr {[llength [::_otf2 module_prefix $acc attachment_key]] / 2}]
        lassign [::_otf2 module_get_text $acc attachment_key $omemoHash] ivB64 keyB64
        lappend results recovers=[expr {[::tacky::omemo::media_decrypt \
            [binary decode base64 $keyB64] [binary decode base64 $ivB64] $ct] eq "plaintext attachment bytes"}]
        ::_otf2 destroy

        t destroy
        tacky_type create ::t2 -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        t2 storage unlock -passphrase "correct horse battery staple"
        t2 storage decrypt
        lappend results still-sealed=[expr {[up_readb_storage $omemoFull] eq $ct}] \
            still-sealed2=[expr {[up_readb_storage $sealedFull] eq [dict get $enc ct]}]
        tacky_store ::_otf3 -path [file join $data foo@example.com.aps]
        lappend results rows-after=[expr {[llength [::_otf3 module_prefix \
            [::_otf3 account_id foo@example.com] attachment_key]] / 2}]
        ::_otf3 destroy
        set results
    } -result {sealed=1 untouched=1 rows=2 recovers=1 still-sealed=1 still-sealed2=1 rows-after=2}

# -- End-to-end pending-encrypt/pending-decrypt via the gate -----------------

test storage-pending-encrypt-end-to-end \
    {request_encrypt, relaunch, status is pending-encrypt, encrypt resolves it and proceeds straight to unlocked} \
    -setup {
        lassign [storagetest_newdirs] cfg data cache
        tacky_driver create ::tacky -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        tacky storage request_encrypt
        tacky destroy
    } -cleanup {
        catch {tacky destroy}
        file delete -force $cfg
    } -body {
        set results {}
        tacky_driver create ::tacky -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        lappend results relaunch=[tacky storage status]
        tacky storage encrypt -passphrase pendingpass
        lappend results after=[tacky storage status]
        lappend results marker=[file exists [file join $cfg .storage-pending]]
        set results
    } -result {relaunch=pending-encrypt after=unlocked marker=0}

test storage-pending-decrypt-end-to-end \
    {request_decrypt while unlocked, relaunch, unlocking reveals pending-decrypt, decrypt resolves it and proceeds straight to plaintext} \
    -setup {
        lassign [storagetest_newdirs] cfg data cache
        tacky_driver create ::tacky -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        tacky storage encrypt -passphrase pendingpass
        # encrypt itself proceeds straight to unlocked - request a decrypt
        # in this same session, then relaunch to simulate the real
        # request-now/act-next-launch flow.
        tacky storage request_decrypt
        tacky destroy
    } -cleanup {
        catch {tacky destroy}
        file delete -force $cfg
    } -body {
        set results {}
        tacky_driver create ::tacky -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        lappend results relaunch=[tacky storage status]
        tacky storage unlock -passphrase pendingpass
        lappend results after-unlock=[tacky storage status]
        tacky storage decrypt
        lappend results after-decrypt=[tacky storage status]
        lappend results marker=[file exists [file join $cfg .storage-pending]]
        set results
    } -result {relaunch=locked after-unlock=pending-decrypt after-decrypt=plaintext marker=0}

# -- the swap left half done ---------------------------------------------------
# A swap that fails part-way (a rename Windows refused) leaves a manifest
# whose first pairs are done: some live files are the new ones, the rest
# wait in the stage. The next attempt used to begin by deleting the stage,
# losing them; now it refuses, and the next launch's tacky_storage_resume
# finishes the swap (upstream tacky de21519).

test storage-unfinished-swap-is-left-to-the-next-launch \
    {a swap that fails part-way says to restart, is never restaged over, and the next launch completes it} \
    -setup {
        lassign [storagetest_newdirs] cfg data cache
        tacky_driver create ::tacky -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        tacky account add -acc foo@example.com
        rename ::tacky_storage_resume ::_real_storage_resume
        set ::_failSwap 1
        proc ::tacky_storage_resume {dir} {
            if {$::_failSwap
                    && [file exists [file join $dir .storage-migrate manifest]]} {
                error "disk said no"
            }
            ::_real_storage_resume $dir
        }
    } -cleanup {
        catch {tacky destroy}
        rename ::tacky_storage_resume {}
        rename ::_real_storage_resume ::tacky_storage_resume
        file delete -force $cfg
    } -body {
        set results {}
        catch {tacky storage encrypt -passphrase swappass} err
        lappend results $err
        catch {tacky storage encrypt -passphrase swappass} err
        lappend results $err
        lappend results [file exists [file join $cfg .storage-migrate manifest]]
        catch {tacky destroy}
        set ::_failSwap 0
        tacky_driver create ::tacky -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        lappend results [tacky storage status]
        tacky storage unlock -passphrase swappass
        lappend results [tacky account list]
    } -result {{storage migration could not finish (disk said no); restart to complete it} {a storage migration is unfinished; restart to complete it} 1 locked foo@example.com}

test storage-encrypt-refuses-to-restage-over-a-manifest \
    {a leftover manifest and its staged file survive a new attempt, which is refused} \
    -setup {
        lassign [storagetest_newdirs] cfg data cache
        tacky_driver create ::tacky -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        set stageDir [file join $cfg .storage-migrate]
        file mkdir $stageDir
        set staged [file join $stageDir b.db]
        set fh [open $staged w]; puts -nonewline $fh "new-b"; close $fh
        set manifestFile [file join $stageDir manifest]
        set fh [open $manifestFile w]; puts $fh [list $staged [file join $cfg b.db]]; close $fh
    } -cleanup {
        catch {tacky destroy}
        file delete -force $cfg
    } -body {
        set r [catch {tacky storage encrypt -passphrase swappass} err]
        list $r $err [file exists $manifestFile] [file exists $staged] [tacky storage status]
    } -result {1 {a storage migration is unfinished; restart to complete it} 1 1 plaintext}

# -- tacky_storage_resume (crash-recovery swap) ------------------------------

test storage-resume-no-manifest {no staged migration is a clean no-op} \
    -setup {
        lassign [storagetest_newdirs] cfg data cache
    } -cleanup {
        file delete -force $cfg
    } -body {
        tacky_storage_resume $cfg
        set ok 1
    } -result {1}

test storage-resume-swaps-staged-files {a leftover manifest gets its renames finished} \
    -setup {
        lassign [storagetest_newdirs] cfg data cache
        set stageDir [file join $cfg .storage-migrate]
        file mkdir $stageDir
        set liveA [file join $cfg a.db]
        set liveB [file join $cfg b.db]
        set stagedA [file join $stageDir a.db]
        set stagedB [file join $stageDir b.db]
        set fhA [open $stagedA w]; puts -nonewline $fhA "new-a"; close $fhA
        set fhB [open $stagedB w]; puts -nonewline $fhB "new-b"; close $fhB
        set fhLiveA [open $liveA w]; puts -nonewline $fhLiveA "old-a"; close $fhLiveA
        set manifestFile [file join $stageDir manifest]
        set fhM [open $manifestFile w]
        puts $fhM [list $stagedA $liveA $stagedB $liveB]
        close $fhM
    } -cleanup {
        file delete -force $cfg
    } -body {
        tacky_storage_resume $cfg
        set fhA [open $liveA r]; set contentA [read $fhA]; close $fhA
        set fhB [open $liveB r]; set contentB [read $fhB]; close $fhB
        list $contentA $contentB \
            [file exists $stageDir] [file exists $stagedA] [file exists $manifestFile]
    } -result {new-a new-b 0 0 0}

test storage-resume-deletes-stale-wal-sidecars \
    {a live path's leftover -wal/-shm files (from a session that didn't get a clean checkpoint) are deleted once the swap lands, so they can't be replayed against the new file's different page contents} \
    -setup {
        lassign [storagetest_newdirs] cfg data cache
        set stageDir [file join $cfg .storage-migrate]
        file mkdir $stageDir
        set live [file join $cfg a.db]
        set staged [file join $stageDir a.db]
        close [open $staged w]
        close [open $live w]
        close [open $live-wal w]
        close [open $live-shm w]
        set manifestFile [file join $stageDir manifest]
        set fhM [open $manifestFile w]
        puts $fhM [list $staged $live]
        close $fhM
    } -cleanup {
        file delete -force $cfg
    } -body {
        tacky_storage_resume $cfg
        list [file exists $live] [file exists $live-wal] [file exists $live-shm]
    } -result {1 0 0}

# A crash (or a rename Windows refuses) after the first rename and before the
# last leaves a manifest whose first pair is done: its staged file is gone and
# the live one is already the new copy. The resume has to carry on from there
# rather than fail on the missing file at every launch.
test storage-resume-finishes-a-half-applied-manifest {a manifest whose first renames already landed is finished from where it stopped, on this launch and without complaint} \
    -setup {
        lassign [storagetest_newdirs] cfg data cache
        set stageDir [file join $cfg .storage-migrate]
        file mkdir $stageDir
        set liveA [file join $cfg a.db]
        set liveB [file join $cfg b.db]
        set stagedA [file join $stageDir a.db]
        set stagedB [file join $stageDir b.db]
        # a.db was swapped before the crash; b.db was not.
        set fh [open $liveA w]; puts -nonewline $fh "new-a"; close $fh
        set fh [open $liveA-wal w]; puts -nonewline $fh "old-a-wal"; close $fh
        set fh [open $stagedB w]; puts -nonewline $fh "new-b"; close $fh
        set fh [open $liveB w]; puts -nonewline $fh "old-b"; close $fh
        set fh [open $liveB-journal w]; puts -nonewline $fh "old-b-journal"; close $fh
        set fh [open [file join $stageDir manifest] w]
        puts $fh [list $stagedA $liveA $stagedB $liveB]
        close $fh
    } -cleanup {
        file delete -force $cfg
    } -body {
        tacky_storage_resume $cfg
        set fh [open $liveA r]; set a [read $fh]; close $fh
        set fh [open $liveB r]; set b [read $fh]; close $fh
        list $a $b [file exists $liveA-wal] [file exists $liveB-journal] [file exists $stageDir]
    } -result {new-a new-b 0 0 0}

test storage-resume-deletes-a-stage-without-a-manifest {a migration that never reached its manifest leaves nothing behind on the next launch} \
    -setup {
        lassign [storagetest_newdirs] cfg data cache
        set stageDir [file join $cfg .storage-migrate]
        file mkdir $stageDir
        set fh [open [file join $stageDir accounts.db] w]; puts -nonewline $fh "plaintext copy"; close $fh
    } -cleanup {
        file delete -force $cfg
    } -body {
        tacky_storage_resume $cfg
        file exists $stageDir
    } -result 0

test storage-failed-decrypt-leaves-no-plaintext-copy {a decrypt whose staging fails deletes the plaintext copies it had staged and stays unlocked} \
    -setup {
        storagetest_stub_tacky
        lassign [storagetest_newdirs] cfg data cache
        tacky_type create ::t -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        t storage encrypt -passphrase "correct horse battery staple"
        t account add -acc foo@example.com
        # accounts.db is staged first, in plaintext; the account's store,
        # which no key opens, then makes the staging fail.
        storagetest_plantgarbage [file join $data foo@example.com.aps]
    } -cleanup {
        catch {t destroy}
        storagetest_unstub_tacky
        file delete -force $cfg
    } -body {
        list [catch {t storage decrypt}] [file exists [file join $cfg .storage-migrate]] \
            [t storage status] [file exists [file join $cfg accounts.db.keys]]
    } -result {1 0 unlocked 1}

# ============================================================================
# The lock: a DEK wrapped in accounts.db.keys, PIN and device slots, `lock`
# and the inactivity timer, the contract the hosts keep.
# ============================================================================

# A `tacky` stand-in that records emits, for the <Locked>/<Unlocked> events.
proc storagetest_record_tacky {} {
    catch {rename ::tacky {}}
    set ::storagetest_emits {}
    proc ::tacky {args} { lappend ::storagetest_emits $args }
}

# Block on the event loop for $ms milliseconds; the inactivity timer is an
# `after`, so nothing fires without this.
proc storagetest_sleep {ms} {
    set ::storagetest_wake 0
    after $ms {set ::storagetest_wake 1}
    vwait ::storagetest_wake
}

set storagetest_key32 [string repeat K 32]

test storage-encrypt-with-pin-only {encrypt takes a pin; the keyring is written; a relaunch is locked and the pin opens it} \
    -setup {
        lassign [storagetest_newdirs] cfg data cache
        tacky_driver create ::tacky -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
    } -cleanup {
        catch {tacky destroy}
        file delete -force $cfg
    } -body {
        set results {}
        tacky storage encrypt -pin 482913
        lappend results status=[tacky storage status]
        lappend results info=[tacky storage info]
        lappend results keys=[file exists [file join $cfg accounts.db.keys]]
        tacky destroy
        tacky_driver create ::tacky -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        lappend results relaunch=[tacky storage status]
        lappend results relaunch-info=[tacky storage info]
        lappend results no-passphrase=[catch {tacky storage unlock -passphrase 482913} err] $err
        lappend results wrong-pin=[catch {tacky storage unlock -pin 000000} err] $err
        tacky storage unlock -pin 482913
        lappend results unlocked=[tacky storage status] lockedBy=[dict get [tacky storage info] lockedBy]
        lappend results accounts-usable=[expr {![catch {tacky account list}]}]
        set results
    } -result [list status=unlocked \
        {info=status unlocked slots pin hardware {} autolock 900 lockedBy {} autolockVerified 1 split 0 tier main mainSlots pin mainHardware {}} keys=1 \
        relaunch=locked {relaunch-info=status locked slots pin hardware {} autolock 900 lockedBy startup autolockVerified 1 split 0 tier none mainSlots pin mainHardware {}} \
        no-passphrase=1 {storage has no passphrase slot} \
        wrong-pin=1 {incorrect pin} \
        unlocked=unlocked lockedBy= accounts-usable=1]

test storage-encrypt-takes-one-secret {encrypt wants exactly one of -passphrase, -pin or -key (the device key, since 1.0.0-beta7)} \
    -setup {
        lassign [storagetest_newdirs] cfg data cache
        tacky_driver create ::tacky -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
    } -cleanup {
        tacky destroy
        file delete -force $cfg
    } -body {
        set results {}
        lappend results [catch {tacky storage encrypt} err] $err
        lappend results [catch {tacky storage encrypt -passphrase a -pin 1} err] $err
        lappend results [catch {tacky storage encrypt -pin 1 -key $storagetest_key32} err] $err
        lappend results [tacky storage status]
        set results
    } -result [list 1 {exactly one of -passphrase, -pin, -key is required} \
        1 {exactly one of -passphrase, -pin, -key is required} \
        1 {exactly one of -passphrase, -pin, -key is required} plaintext]

test storage-lock-and-unlock-at-run-time {lock drops the key and refuses reads; unlock brings the same modules back; both emit} \
    -setup {
        storagetest_record_tacky
        lassign [storagetest_newdirs] cfg data cache
        tacky_type create ::t -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        t storage encrypt -passphrase pw
        t account add -acc foo@example.com
        set ::storagetest_emits {}
    } -cleanup {
        t destroy
        storagetest_unstub_tacky
        file delete -force $cfg
    } -body {
        set results {}
        t storage lock
        lappend results status=[t storage status]
        lappend results lockedBy=[dict get [t storage info] lockedBy]
        lappend results reads-refused=[catch {t account list} err]
        lappend results err=[string match "*storage is locked*" $err]
        lappend results relock=[catch {t storage lock} err] $err
        lappend results emits=$::storagetest_emits
        set ::storagetest_emits {}
        lappend results wrong=[catch {t storage unlock -passphrase nope} err] $err
        t storage unlock -passphrase pw
        lappend results status=[t storage status]
        lappend results accounts=[t account list]
        lappend results emits=$::storagetest_emits
        set results
    } -result [list status=locked lockedBy=manual reads-refused=1 err=1 \
        relock=1 {storage is already locked} \
        {emits={emit storage <Locked> -reason manual}} \
        wrong=1 {incorrect passphrase} status=unlocked accounts=foo@example.com \
        {emits={emit storage <Unlocked> -tier main}}]

test storage-lock-refused-on-plaintext {a plaintext store has nothing to lock with} \
    -setup {
        tacky_driver create ::tacky -media-backend remote
    } -cleanup {
        tacky destroy
    } -body {
        list [catch {tacky storage lock} err] $err [tacky storage status] \
            [catch {tacky storage set_pin -pin 1234} err] $err \
            [catch {tacky storage set_autolock -seconds 60} err] $err \
            [tacky storage info]
    } -result {1 {storage is plaintext} plaintext 1 {storage is not unlocked} 1 {storage is plaintext} {status plaintext slots {} hardware {} autolock 0 lockedBy {} autolockVerified 1 split 0 tier none mainSlots {} mainHardware {}}}

test storage-conn-words-said-while-locked-are-kept \
    {conn set_active and set_online while the store is locked, at the start or by lock, are no error and reach the clients the unlock builds; -acc reaches that account alone; the other fan-outs answer 0, a value that is no boolean is still refused (issue #116)} \
    -setup {
        storagetest_stub_tacky
        rename conn _real_conn
        rename mock_conn conn
        lassign [storagetest_newdirs] cfg data cache
        set opts [list -media-backend remote -transient 0 -config-dir $cfg -data-dir $data -cache-dir $cache]
        tacky_type create ::t {*}$opts
        t storage encrypt -passphrase pw
        t account add -acc a@example.com
        t account add -acc b@example.com
        t destroy
        tacky_type create ::t {*}$opts
    } -cleanup {
        t destroy
        storagetest_unstub_tacky
        rename conn mock_conn
        rename _real_conn conn
        file delete -force $cfg
    } -body {
        set out {}
        lappend out [t storage status] [t conn set_active -active 0] [t conn set_online -online 0] \
            [t conn network_changed] [t conn suspend] [t conn resume] \
            [catch {t conn set_active -active perhaps}] [catch {t conn set_active -acc a@example.com -active perhaps}] \
            [t active] [t online]
        t storage unlock -passphrase pw
        lappend out [[t client a@example.com] active] [[t client b@example.com] active]
        t storage lock
        t conn set_online -online 1
        t conn set_active -active 1
        t conn set_active -acc B@example.com -active 0
        t storage unlock -passphrase pw
        lappend out [t active] [[t client a@example.com] active] [[t client b@example.com] active]
    } -result {locked 0 0 0 0 0 1 1 0 0 0 0 1 1 0}

test storage-a-word-for-one-account-kept-while-locked-ends \
    {a word for one account said while the store was locked does not outlive a later one for every account, said after the unlock and before that account's client is built, nor the account: one added again under the JID starts from the word for every account (issue #116)} \
    -setup {
        storagetest_stub_tacky
        rename conn _real_conn
        rename mock_conn conn
        lassign [storagetest_newdirs] cfg data cache
        tacky_type create ::t -media-backend remote -transient 0 -config-dir $cfg -data-dir $data -cache-dir $cache
        t storage encrypt -passphrase pw
        t account add -acc a@example.com
        t account add -acc b@example.com
    } -cleanup {
        t destroy
        storagetest_unstub_tacky
        rename conn mock_conn
        rename _real_conn conn
        file delete -force $cfg
    } -body {
        t storage lock
        t conn set_active -acc a@example.com -active 0
        t conn set_active -acc b@example.com -active 0
        t storage unlock -passphrase pw
        t account remove -acc b@example.com
        t account add -acc b@example.com
        set out [[t client b@example.com] active]
        t conn set_active -active 1
        lappend out [[t client a@example.com] active]
    } -result {1 1}

test storage-lock-destroys-live-clients {lock destroys every client: a session with nowhere to write is worse than none} \
    -setup {
        storagetest_stub_tacky
        rename conn _real_conn
        rename mock_conn conn
        lassign [storagetest_newdirs] cfg data cache
        tacky_type create ::t -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        t storage encrypt -passphrase pw
        t account add -acc foo@example.com
        set client [t client foo@example.com]
        $client conn fire_state connected
    } -cleanup {
        t destroy
        storagetest_unstub_tacky
        rename conn mock_conn
        rename _real_conn conn
        file delete -force $cfg
    } -body {
        t storage lock
        set gone [expr {[info commands $client] eq ""}]
        t storage unlock -passphrase pw
        # The account is not enabled, so unlock reconnects nothing; a client
        # is built again on demand, keyed with the DEK fetched afresh.
        set client2 [t client foo@example.com]
        list $gone [expr {[info commands $client2] ne ""}] \
            [expr {[[$client2 store] db] ne ""}]
    } -result {1 1 1}

test storage-set-and-clear-pin {set_pin adds a slot the store then opens with; clear_pin removes it; autolock follows the pin slot} \
    -setup {
        lassign [storagetest_newdirs] cfg data cache
        tacky_driver create ::tacky -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        tacky storage encrypt -passphrase pw
    } -cleanup {
        tacky destroy
        file delete -force $cfg
    } -body {
        set results {}
        lappend results before=[dict get [tacky storage info] slots] [dict get [tacky storage info] autolock]
        tacky storage set_pin -pin 1234
        lappend results after=[dict get [tacky storage info] slots] [dict get [tacky storage info] autolock]
        tacky storage lock
        lappend results wrong=[catch {tacky storage unlock -pin 4321} err] $err
        tacky storage unlock -pin 1234
        lappend results pin-opens=[tacky storage status]
        tacky storage clear_pin
        lappend results cleared=[dict get [tacky storage info] slots] [dict get [tacky storage info] autolock]
        lappend results again=[catch {tacky storage clear_pin} err] $err
        lappend results empty=[catch {tacky storage set_pin -pin ""} err] $err
        set results
    } -result [list before=passphrase 0 {after=passphrase pin} 900 \
        wrong=1 {incorrect pin} pin-opens=unlocked cleared=passphrase 0 \
        again=1 {storage has no pin slot} empty=1 {pin must not be empty}]

test storage-clear-pin-never-leaves-no-slot {the last slot cannot be cleared: a store nobody can open is not something clear should make} \
    -setup {
        lassign [storagetest_newdirs] cfg data cache
        tacky_driver create ::tacky -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        tacky storage encrypt -pin 1234
    } -cleanup {
        tacky destroy
        file delete -force $cfg
    } -body {
        list [catch {tacky storage clear_pin} err] [string match "*only way to unlock*" $err] \
            [dict get [tacky storage info] slots]
    } -result {1 1 pin}

test storage-device-key-slot {set_device_key wraps the DEK under 32 host-held bytes; unlock -key opens it; the size is checked} \
    -setup {
        lassign [storagetest_newdirs] cfg data cache
        tacky_driver create ::tacky -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        tacky storage encrypt -pin 1234
    } -cleanup {
        tacky destroy
        file delete -force $cfg
    } -body {
        set results {}
        lappend results short=[catch {tacky storage set_device_key -key short} err] $err
        tacky storage set_device_key -key $storagetest_key32
        lappend results slots=[dict get [tacky storage info] slots]
        tacky storage lock
        lappend results wrong=[catch {tacky storage unlock -key [string repeat J 32]} err] $err
        tacky storage unlock -key $storagetest_key32
        lappend results opened=[tacky storage status]
        tacky storage clear_device_key
        lappend results slots=[dict get [tacky storage info] slots]
        lappend results again=[catch {tacky storage clear_device_key} err] $err
        set results
    } -result [list short=1 {key must be exactly 32 bytes} {slots=pin device} \
        wrong=1 {incorrect key} opened=unlocked slots=pin \
        again=1 {storage has no device slot}]

test storage-encrypt-with-a-device-key-alone {encrypt -key makes the device slot the first and only one: no passphrase, autolock never, a relaunch finds the store locked and unlock -key opens it, a wrong key or the pin path does not} \
    -setup {
        lassign [storagetest_newdirs] cfg data cache
        tacky_driver create ::tacky -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
    } -cleanup {
        catch {tacky destroy}
        file delete -force $cfg $data $cache
    } -body {
        set results {}
        tacky storage encrypt -key $storagetest_key32
        set i [tacky storage info]
        lappend results [tacky storage status] [dict get $i slots] [dict get $i autolock]
        tacky destroy
        tacky_driver create ::tacky -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        lappend results relaunch=[tacky storage status]
        lappend results wrong=[catch {tacky storage unlock -key [string repeat J 32]} err] $err
        lappend results pass=[catch {tacky storage unlock -passphrase x} err] $err
        tacky storage unlock -key $storagetest_key32
        lappend results [tacky storage status]
        # The only slot cannot go.
        lappend results last=[catch {tacky storage clear_device_key} err] [string match "*only way to unlock*" $err]
        set results
    } -result [list unlocked device 0 relaunch=locked wrong=1 {incorrect key} \
        pass=1 {storage has no passphrase slot} unlocked last=1 1]

test storage-encrypt-key-is-checked {encrypt -key wants exactly 32 bytes, takes no -deviceKey, and one secret only; the store stays plaintext} \
    -setup {
        lassign [storagetest_newdirs] cfg data cache
        tacky_driver create ::tacky -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
    } -cleanup {
        tacky destroy
        file delete -force $cfg $data $cache
    } -body {
        list [catch {tacky storage encrypt -key short} err] $err \
            [catch {tacky storage encrypt -key $storagetest_key32 -deviceKey $storagetest_key32} err] \
            [string match "*-deviceKey is not accepted by encrypt*" $err] \
            [catch {tacky storage encrypt -key $storagetest_key32 -pin 1} err] $err \
            [tacky storage status]
    } -result {1 {key must be exactly 32 bytes} 1 1 1 {exactly one of -passphrase, -pin, -key is required} plaintext}

test storage-device-key-first-then-a-pin {a store encrypted with a device key alone takes a pin beside it once open, and either opens it} \
    -setup {
        lassign [storagetest_newdirs] cfg data cache
        tacky_driver create ::tacky -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        tacky storage encrypt -key $storagetest_key32
    } -cleanup {
        tacky destroy
        file delete -force $cfg $data $cache
    } -body {
        tacky storage set_pin -pin 2468
        set slots [lsort [dict get [tacky storage info] slots]]
        tacky storage lock
        tacky storage unlock -pin 2468
        set a [tacky storage status]
        tacky storage lock
        tacky storage unlock -key $storagetest_key32
        list $slots $a [tacky storage status]
    } -result {{device pin} unlocked unlocked}

test storage-unlock-takes-exactly-one-secret {unlock refuses no secret and two secrets alike} \
    -setup {
        lassign [storagetest_newdirs] cfg data cache
        tacky_driver create ::tacky -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        tacky storage encrypt -pin 1234
        tacky storage lock
    } -cleanup {
        tacky destroy
        file delete -force $cfg
    } -body {
        list [catch {tacky storage unlock} err] $err \
            [catch {tacky storage unlock -pin 1234 -passphrase x} err] $err \
            [tacky storage status]
    } -result {1 {exactly one of -passphrase, -pin, -key is required} 1 {exactly one of -passphrase, -pin, -key is required} locked}

test storage-verify-checks-a-secret-and-changes-nothing \
    {storage verify answers for the open store's passphrase, PIN and device key, and refuses a wrong one, a slot that is not there and a bound PIN without its device key in unlock's own words; exactly one secret; the keyring, even one an unwrap would bring up to date, and autolockVerified stay as they were (issue #129)} \
    -setup {
        storagetest_stub_tacky
        lassign [storagetest_newdirs] cfg data cache
        tacky_type create ::t -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
    } -cleanup {
        t destroy
        storagetest_unstub_tacky
        file delete -force $cfg
    } -body {
        set key [string repeat k 32]
        set out {}
        lappend out [catch {t storage verify -passphrase pw} err] $err
        t storage encrypt -passphrase pw
        lappend out [catch {t storage verify -pin 1234} err] $err
        t storage set_pin -pin 1234 -deviceKey $key
        t storage set_device_key -key $key
        # A delay set without the key: an unwrap would find it unvouched.
        set keys [file join $cfg accounts.db.keys]
        ::tacky::core::keyring::set_autolock $keys 77
        set before [list [::tcltest::viewFile $keys] [t storage info]]
        foreach secret [list {-passphrase pw} {-passphrase nope} [list -pin 1234 -deviceKey $key] \
                [list -pin 0000 -deviceKey $key] {-pin 1234} [list -key $key] [list -key [string repeat x 32]] \
                {-passphrase pw -pin 1234} {}] {
            lappend out [catch {t storage verify {*}$secret} err] $err
        }
        lappend out [expr {[list [::tcltest::viewFile $keys] [t storage info]] eq $before}] [t storage status]
        # A format 1 keyring, which an unwrap brings up to date.
        set nonce [::tacky::core::keyring::random 24]
        ::tcltest::makeFile [format {{"version": 1, "autolock": null, "slots": {"device": {"kdf": {"kind": "none"}, "nonce": "%s", "wrapped": "%s"}}}} \
            [binary encode base64 $nonce] \
            [binary encode base64 [::tacky::core::keyring::seal $key $nonce device [t storage callkey]]]] accounts.db.keys $cfg
        set old [::tcltest::viewFile $keys]
        lappend out [catch {t storage verify -key $key} err] $err [expr {[::tcltest::viewFile $keys] eq $old}]
        t storage lock
        lappend out [catch {t storage verify -passphrase pw} err] $err
        join $out \n
    } -match glob -result [join {
        1 {storage is not unlocked} 1 {storage has no pin slot}
        0 {} 1 {incorrect passphrase} 0 {} 1 {incorrect pin} 1 {*bound to this device*} 0 {} 1 {incorrect key}
        1 {exactly one of -passphrase, -pin, -key is required} 1 {exactly one of -passphrase, -pin, -key is required}
        1 unlocked 0 {} 1 1 {storage is not unlocked}
    } \n]

test storage-slot-changes-need-the-store-unlocked {set_pin and friends need the DEK in hand} \
    -setup {
        lassign [storagetest_newdirs] cfg data cache
        tacky_driver create ::tacky -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        tacky storage encrypt -pin 1234
        tacky storage lock
    } -cleanup {
        tacky destroy
        file delete -force $cfg
    } -body {
        list [catch {tacky storage set_pin -pin 9} err] $err \
            [catch {tacky storage clear_pin} err] $err \
            [catch {tacky storage set_device_key -key $storagetest_key32} err] $err
    } -result {1 {storage is not unlocked} 1 {storage is not unlocked} 1 {storage is not unlocked}}

test storage-autolock-is-stored-not-run {set_autolock stores the host's delay, 0 included, and refuses a negative one; libtacky runs no timer of its own, so even a delay that has passed leaves the store unlocked until the host locks it} \
    -setup {
        lassign [storagetest_newdirs] cfg data cache
        tacky_driver create ::tacky -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        tacky storage encrypt -pin 1234
    } -cleanup {
        tacky destroy
        file delete -force $cfg
    } -body {
        tacky storage set_autolock -seconds 1
        set stored [dict get [tacky storage info] autolock]
        storagetest_sleep 1300
        set after [tacky storage status]
        tacky storage set_autolock -seconds 0
        list $stored $after [dict get [tacky storage info] autolock] \
            [catch {tacky storage set_autolock -seconds -5} err] $err \
            [catch {tacky storage touch} err] [string match {*touch*} $err]
    } -result {1 unlocked 0 1 {seconds must be a non-negative integer} 1 1}

test storage-autolock-persists-and-reads-while-locked {the delay lives in the keyring: a relaunch reports it before anything is unlocked, and it can be set then too} \
    -setup {
        lassign [storagetest_newdirs] cfg data cache
        tacky_driver create ::tacky -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        tacky storage encrypt -pin 1234
        tacky storage set_autolock -seconds 42
        tacky destroy
    } -cleanup {
        catch {tacky destroy}
        file delete -force $cfg
    } -body {
        tacky_driver create ::tacky -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        set results [list [tacky storage status] [dict get [tacky storage info] autolock]]
        tacky storage set_autolock -seconds 7
        lappend results [dict get [tacky storage info] autolock]
        tacky storage unlock -pin 1234
        lappend results [dict get [tacky storage info] autolock]
        set results
    } -result {locked 42 7 7}

test storage-autolock-unvouched-delay-is-reported-not-overridden \
    {audit of 2026-10-08, S1: a delay set unlocked is vouched for with the key; one the next unlock finds unvouched (set while locked here, as an edit of the file would be) is reported as such and stored as it is: what to do about it is the host's, which runs the timer} \
    -setup {
        lassign [storagetest_newdirs] cfg data cache
        tacky_driver create ::tacky -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        tacky storage encrypt -pin 1234
    } -cleanup {
        tacky destroy
        file delete -force $cfg
    } -body {
        set results {}
        tacky storage set_autolock -seconds 600
        tacky storage lock
        tacky storage unlock -pin 1234
        lappend results set-unlocked=[dict get [tacky storage info] autolockVerified]
        tacky storage lock
        # "Never", written while locked: what a hand-edit of the file does.
        tacky storage set_autolock -seconds 0
        tacky storage unlock -pin 1234
        lappend results set-locked=[dict get [tacky storage info] autolockVerified] [dict get [tacky storage info] autolock]
        # Set again while unlocked, it is vouched for again.
        tacky storage set_autolock -seconds 0
        lappend results reset=[dict get [tacky storage info] autolockVerified]
    } -result {set-unlocked=1 set-locked=0 0 reset=1}

test storage-clearing-the-pin-keeps-the-delay-vouched-for \
    {audit of 2026-10-08, S1 and S3: clear_pin passes the key, so the default delay that falls from 900 s to never with the pin slot stays vouched for at the next unlock} \
    -setup {
        lassign [storagetest_newdirs] cfg data cache
        tacky_driver create ::tacky -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        tacky storage encrypt -passphrase pw
    } -cleanup {
        tacky destroy
        file delete -force $cfg
    } -body {
        tacky storage set_pin -pin 1234
        tacky storage clear_pin
        tacky storage lock
        tacky storage unlock -passphrase pw
        list [dict get [tacky storage info] autolock] [dict get [tacky storage info] autolockVerified] [tacky storage status]
    } -result {0 1 unlocked}

test storage-legacy-passphrase-store-adopts-a-keyring \
    {a store keyed by its passphrase directly moves onto a DEK on its first unlock: accounts.db and the per-account file both, nothing changes for the user} \
    -setup {
        storagetest_stub_tacky
        lassign [storagetest_newdirs] cfg data cache
        # Yesterday's layout, built directly: no keyring, SQLCipher's own KDF.
        set legacy [tacky_store ::_legacy -path [file join $cfg accounts.db] -passphrase legacypw]
        ::_legacy account_id foo@example.com
        ::_legacy destroy
        set acct [tacky_store ::_legacyacct -path [file join $data foo@example.com.aps] -passphrase legacypw]
        ::_legacyacct commit [list [::tacky::core::storage::op_module_put_text \
            [::_legacyacct account_id foo@example.com] scratch x hello]]
        ::_legacyacct destroy
    } -cleanup {
        catch {t destroy}
        storagetest_unstub_tacky
        file delete -force $cfg
    } -body {
        set results {}
        tacky_type create ::t -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        lappend results status=[t storage status]
        lappend results info=[t storage info]
        lappend results pin=[catch {t storage unlock -pin 1234} err] $err
        lappend results wrong=[catch {t storage unlock -passphrase nope} err] $err
        lappend results still=[t storage status]
        t storage unlock -passphrase legacypw
        lappend results unlocked=[t storage status]
        lappend results slots=[dict get [t storage info] slots]
        lappend results keys=[file exists [file join $cfg accounts.db.keys]]
        lappend results account-row=[[[t client foo@example.com] store] module_get_text \
            [[t client foo@example.com] account_id] scratch x]
        t destroy

        # The passphrase no longer opens either file directly...
        lappend results direct=[catch {tacky_store ::_direct -path [file join $cfg accounts.db] -passphrase legacypw}]
        lappend results direct-code=[lindex $::errorCode 3]
        # ...but still unlocks the store, through the keyring now.
        tacky_type create ::t -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        lappend results relaunch=[t storage status]
        t storage unlock -passphrase legacypw
        lappend results relaunch-unlocked=[t storage status]
        lappend results account-row=[[[t client foo@example.com] store] module_get_text \
            [[t client foo@example.com] account_id] scratch x]
        set results
    } -result [list status=locked {info=status locked slots {} hardware {} autolock 0 lockedBy startup autolockVerified 1 split 0 tier none mainSlots {} mainHardware {}} \
        pin=1 {storage has no pin slot} wrong=1 {incorrect passphrase} still=locked \
        unlocked=unlocked slots=passphrase keys=1 account-row=hello \
        direct=1 direct-code=WRONG_KEY relaunch=locked relaunch-unlocked=unlocked account-row=hello]

# The adoption as a crash left it: the keyring written and marked, accounts.db
# already under the DEK, the account's store still under the passphrase. The
# mark used to be cleared before the per-account stores were rekeyed, and the
# resume on the next unlock rekeyed accounts.db alone, so such a store stayed
# under the passphrase for good and every open of it was "storage key is
# incorrect".
test storage-interrupted-adoption-rekeys-the-account-stores-on-the-next-unlock \
    {an adoption cut short after accounts.db is finished at the next passphrase unlock: the account store still under the passphrase is rekeyed and the mark cleared} \
    -setup {
        storagetest_stub_tacky
        lassign [storagetest_newdirs] cfg data cache
        set keys [file join $cfg accounts.db.keys]
        set dek [::tacky::core::keyring::new $keys [dict create kind passphrase secret legacypw]]
        ::tacky::core::keyring::set_pending_rekey $keys 1
        tacky_store ::_adopted -path [file join $cfg accounts.db] -rawkey $dek
        ::_adopted account_id foo@example.com
        ::_adopted destroy
        tacky_store ::_legacyacct -path [file join $data foo@example.com.aps] -passphrase legacypw
        ::_legacyacct commit [list [::tacky::core::storage::op_module_put_text \
            [::_legacyacct account_id foo@example.com] scratch x hello]]
        ::_legacyacct destroy
    } -cleanup {
        catch {t destroy}
        storagetest_unstub_tacky
        file delete -force $cfg
    } -body {
        tacky_type create ::t -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        t storage unlock -passphrase legacypw
        list [t storage status] [dict get [::tacky::core::keyring::info $keys] pending_rekey] \
            [[[t client foo@example.com] store] module_get_text \
                [[t client foo@example.com] account_id] scratch x]
    } -result {unlocked 0 hello}

# The other half of a decrypt cut short: accounts.db already rewritten in
# clear, the keyring not yet deleted, the decrypt's mark down. A keyring
# beside a store that opens with no key is then stale; it goes at the next
# start and the store is plaintext (OpenStore), rather than a lock screen
# asking for a secret nothing needs.
test storage-a-stale-keyring-beside-a-plaintext-store-goes \
    {a keyring beside an accounts.db that opens without a key, with the decrypt's mark, is deleted at start, and storage comes up plaintext with its rows} \
    -setup {
        storagetest_stub_tacky
        lassign [storagetest_newdirs] cfg data cache
        set keys [file join $cfg accounts.db.keys]
        tacky_store ::_plain -path [file join $cfg accounts.db]
        ::_plain account_id foo@example.com
        ::_plain destroy
        ::tacky::core::keyring::new $keys [dict create kind passphrase secret stalepw]
        close [open [file join $cfg .storage-decrypted] w]
    } -cleanup {
        catch {t destroy}
        storagetest_unstub_tacky
        file delete -force $cfg
    } -body {
        set before [file exists $keys]
        tacky_type create ::t -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        list $before [t storage status] [file exists $keys] [::tacky::core::keyring::exists $keys] \
            [expr {[t client foo@example.com] ne ""}] \
            [file exists [file join $cfg .storage-decrypted]]
    } -result {1 plaintext 0 0 1 0}

# Without the mark a plaintext accounts.db beside the keyring was not left by
# a decrypt (or by one of a version before the mark): a file restored from an
# old copy, or put there. The keyrings are the only copies of the keys the
# per-account stores are under, so they are moved aside, never deleted; the
# store opens plaintext and the host is told, so its policy can encrypt it
# again (audit 2026-12-07 L1).
test storage-keyrings-beside-a-plaintext-store-without-the-mark-are-moved-aside \
    {keyrings beside an accounts.db that opens without a key, and no decrypt's mark, are renamed aside with their bytes, storage comes up plaintext with its rows, foundPlaintext and <FoundPlaintext> say so, and an encrypt clears it} \
    -setup {
        storagetest_record_tacky
        lassign [storagetest_newdirs] cfg data cache
        set keys [file join $cfg accounts.db.keys]
        set mainKeys [file join $cfg data.keys]
        tacky_store ::_plain -path [file join $cfg accounts.db]
        ::_plain account_id foo@example.com
        ::_plain destroy
        ::tacky::core::keyring::new $keys [dict create kind passphrase secret keptpw]
        ::tacky::core::keyring::new $mainKeys [dict create kind passphrase secret keptpw]
        set bytes [lmap f [list $mainKeys $keys] {
            set fh [open $f rb]; set b [read $fh]; close $fh; set b
        }]
    } -cleanup {
        catch {t destroy}
        storagetest_unstub_tacky
        file delete -force $cfg
    } -body {
        tacky_type create ::t -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        update
        set moved [lsort [glob -nocomplain -directory $cfg *.keys.orphan-*]]
        set events [lmap e $::storagetest_emits {
            if {[lrange $e 0 2] ne {emit storage <FoundPlaintext>}} continue
            llength [dict get [lrange $e 3 end] -keyrings]
        }]
        set kept [lmap f $moved { set fh [open $f rb]; set b [read $fh]; close $fh; set b }]
        set r [list [t storage status] [file exists $keys] [file exists $mainKeys] \
            [llength $moved] [expr {[lsort $kept] eq [lsort $bytes]}] \
            [dict getdef [t storage info] foundPlaintext 0] $events \
            [expr {[t client foo@example.com] ne ""}]]
        t storage encrypt -passphrase newpw
        lappend r [t storage status] [dict getdef [t storage info] foundPlaintext 0] \
            [llength [glob -nocomplain -directory $cfg *.keys.orphan-*]]
    } -result {plaintext 0 0 2 1 1 2 1 unlocked 0 2}

# The mark is written before the swap and is gone once the keyrings are.
test storage-decrypt-marks-its-swap-and-clears-the-mark-after \
    {decrypt writes .storage-decrypted before its swap and deletes it with the keyrings} \
    -setup {
        lassign [storagetest_newdirs] cfg data cache
        tacky_driver create ::tacky -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        tacky storage encrypt -passphrase markpw
        rename ::tacky_storage_resume ::_real_storage_resume
        set ::_markAtSwap {}
        proc ::tacky_storage_resume {dir} {
            lappend ::_markAtSwap [file exists [file join $dir .storage-decrypted]]
            ::_real_storage_resume $dir
        }
    } -cleanup {
        rename ::tacky_storage_resume {}
        rename ::_real_storage_resume ::tacky_storage_resume
        catch {tacky destroy}
        file delete -force $cfg
    } -body {
        tacky storage decrypt
        list $::_markAtSwap [tacky storage status] \
            [file exists [file join $cfg .storage-decrypted]] \
            [file exists [file join $cfg accounts.db.keys]]
    } -result {1 plaintext 0 0}

# A mark left by a decrypt that crashed while staging, the live files still
# encrypted, is dropped at the next start; a plaintext file put beside the
# keyring later does not find it.
test storage-a-stale-decrypt-mark-beside-an-encrypted-store-goes \
    {a .storage-decrypted beside an encrypted accounts.db is deleted at start and the store is locked as usual} \
    -setup {
        lassign [storagetest_newdirs] cfg data cache
        tacky_driver create ::tacky -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        tacky storage encrypt -passphrase stalemarkpw
        tacky destroy
        close [open [file join $cfg .storage-decrypted] w]
    } -cleanup {
        catch {tacky destroy}
        file delete -force $cfg
    } -body {
        tacky_driver create ::tacky -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        list [tacky storage status] [dict get [tacky storage info] lockedBy] \
            [file exists [file join $cfg .storage-decrypted]]
    } -result {locked startup 0}

test storage-passphrase-unlock-rekeys-an-account-store-left-without-a-mark \
    {an account store an earlier version left under the passphrase, its mark already cleared, is rekeyed at the next passphrase unlock} \
    -setup {
        storagetest_stub_tacky
        lassign [storagetest_newdirs] cfg data cache
        set keys [file join $cfg accounts.db.keys]
        set dek [::tacky::core::keyring::new $keys [dict create kind passphrase secret legacypw]]
        tacky_store ::_adopted -path [file join $cfg accounts.db] -rawkey $dek
        ::_adopted account_id foo@example.com
        ::_adopted destroy
        tacky_store ::_legacyacct -path [file join $data foo@example.com.aps] -passphrase legacypw
        ::_legacyacct commit [list [::tacky::core::storage::op_module_put_text \
            [::_legacyacct account_id foo@example.com] scratch x hello]]
        ::_legacyacct destroy
    } -cleanup {
        catch {t destroy}
        storagetest_unstub_tacky
        file delete -force $cfg
    } -body {
        tacky_type create ::t -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        t storage unlock -passphrase legacypw
        [[t client foo@example.com] store] module_get_text \
            [[t client foo@example.com] account_id] scratch x
    } -result hello

test storage-adoption-keeps-its-mark-while-an-account-store-is-not-rekeyed \
    {an adoption whose per-account rekey fails says so and leaves the keyring marked, so the next passphrase unlock tries again} \
    -setup {
        storagetest_stub_tacky
        lassign [storagetest_newdirs] cfg data cache
        set legacy [tacky_store ::_legacy -path [file join $cfg accounts.db] -passphrase legacypw]
        ::_legacy account_id foo@example.com
        ::_legacy destroy
        storagetest_plantgarbage [file join $data foo@example.com.aps]
    } -cleanup {
        catch {t destroy}
        storagetest_unstub_tacky
        file delete -force $cfg
    } -body {
        tacky_type create ::t -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        set failed [catch {t storage unlock -passphrase legacypw} err]
        list $failed [string match "storage is unlocked, but re-keying failed for:*" $err] \
            [t storage status] \
            [dict get [::tacky::core::keyring::info [file join $cfg accounts.db.keys]] pending_rekey]
    } -result {1 1 unlocked 1}

test storage-decrypt-removes-the-keyring {turning encryption off deletes accounts.db.keys and lock is refused again} \
    -setup {
        lassign [storagetest_newdirs] cfg data cache
        tacky_driver create ::tacky -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        tacky storage encrypt -pin 1234
    } -cleanup {
        tacky destroy
        file delete -force $cfg
    } -body {
        tacky storage decrypt
        list [tacky storage status] [file exists [file join $cfg accounts.db.keys]] \
            [catch {tacky storage lock} err] $err
    } -result {plaintext 0 1 {storage is plaintext}}

test storage-destroy-removes-every-file-and-leaves-a-fresh-store \
    {destroy takes the database, the per-account stores and the keyring, and reopens empty} \
    -setup {
        lassign [storagetest_newdirs] cfg data cache
        tacky_driver create ::tacky -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        # `encrypt` leaves the store open, so there is nothing to unlock.
        tacky storage encrypt -pin 1234
        # A per-account store beside the installation-wide one, keyed by the
        # same DEK: destroy has to sweep it too, and cannot ask the store for
        # its name once the store is gone.
        set acct [file join $data someone@example.com.aps]
        set s [tacky_store ::_acct -path $acct -rawkey [tacky storage rawkey]]
        ::_acct destroy
    } -cleanup {
        catch {tacky destroy}
        file delete -force $cfg $data
    } -body {
        set before [list [file exists [file join $cfg accounts.db.keys]] \
                         [file exists $acct]]
        tacky storage destroy
        # The keyring and every per-account store are gone. accounts.db is
        # back, because the module reopens at the same path rather than
        # making the app restart -- what matters is that it is a fresh one,
        # so that is what is asserted rather than the file's absence.
        set after [list [file exists [file join $cfg accounts.db.keys]] \
                        [file exists $acct]]
        list $before $after [tacky storage status] \
            [dict get [tacky storage info] slots] [llength [tacky account list]]
    } -result {{1 1} {0 0} plaintext {} 0}

test storage-destroy-removes-staged-copies {destroy also takes what a migration or a restore left staged, which are copies of the stores} \
    -setup {
        lassign [storagetest_newdirs] cfg data cache
        tacky_driver create ::tacky -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        tacky storage encrypt -pin 1234
        foreach stage {.storage-migrate .aimbak-import} {
            file mkdir [file join $cfg $stage]
            set fh [open [file join $cfg $stage accounts.db] w]; puts -nonewline $fh copy; close $fh
        }
    } -cleanup {
        catch {tacky destroy}
        file delete -force $cfg $data
    } -body {
        tacky storage destroy
        list [file exists [file join $cfg .storage-migrate]] [file exists [file join $cfg .aimbak-import]]
    } -result {0 0}

test storage-destroy-works-while-locked \
    {being unable to unlock is the reason destroy is called, so it must not need an unlock} \
    -setup {
        lassign [storagetest_newdirs] cfg data cache
        tacky_driver create ::tacky -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        tacky storage encrypt -pin 1234
        tacky destroy
    } -cleanup {
        catch {tacky destroy}
        file delete -force $cfg $data
    } -body {
        tacky_driver create ::tacky -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        set locked [tacky storage status]
        tacky storage destroy
        list $locked [tacky storage status] \
            [file exists [file join $cfg accounts.db.keys]]
    } -result {locked plaintext 0}

test storage-destroy-refused-on-a-plaintext-store \
    {there is nothing to destroy and no lock to escape} \
    -setup {
        lassign [storagetest_newdirs] cfg data cache
        tacky_driver create ::tacky -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
    } -cleanup {
        catch {tacky destroy}
        file delete -force $cfg $data
    } -body {
        catch {tacky storage destroy} err
        set err
    } -result {storage is plaintext}

test storage-pin-bound-to-a-device-key \
    {a device-bound pin needs both halves: the copied keyring is worth nothing without the device} \
    -setup {
        lassign [storagetest_newdirs] cfg data cache
        tacky_driver create ::tacky -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        set dev [string repeat \x07 32]
        set other [string repeat \x08 32]
        tacky storage encrypt -passphrase hunter2
    } -cleanup {
        catch {tacky destroy}
        file delete -force $cfg $data
    } -body {
        # Binding is a second step over an ordinary slot, so the client can
        # add it when the device has somewhere to keep the bytes.
        tacky storage set_pin -pin 482915 -deviceKey $dev
        set results [list [dict get [tacky storage info] hardware]]
        tacky storage lock
        # The PIN alone is refused for the reason, not as a wrong PIN.
        catch {tacky storage unlock -pin 482915} err
        lappend results [string match "*device key*" $err]
        # The right PIN with someone else's device bytes: the copied file.
        catch {tacky storage unlock -pin 482915 -deviceKey $other} err2
        lappend results $err2
        # Both halves together.
        tacky storage unlock -pin 482915 -deviceKey $dev
        lappend results [tacky storage status]
        # And the passphrase is untouched throughout.
        tacky storage lock
        tacky storage unlock -passphrase hunter2
        lappend results [tacky storage status]
    } -result {pin 1 {incorrect pin} unlocked unlocked}

test storage-software-pin-refuses-a-device-key \
    {the two kinds of pin slot cannot be confused for one another} \
    -setup {
        lassign [storagetest_newdirs] cfg data cache
        tacky_driver create ::tacky -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        tacky storage encrypt -pin 482915
    } -cleanup {
        catch {tacky destroy}
        file delete -force $cfg $data
    } -body {
        set results [list [dict get [tacky storage info] hardware]]
        tacky storage lock
        catch {tacky storage unlock -pin 482915 -deviceKey [string repeat \x07 32]} err
        lappend results [string match "*not bound*" $err]
        tacky storage unlock -pin 482915
        lappend results [tacky storage status]
    } -result {{} 1 unlocked}

test storage-device-key-must-accompany-a-pin \
    {a device key goes with a pin, never with a passphrase} \
    -setup {
        lassign [storagetest_newdirs] cfg data cache
        tacky_driver create ::tacky -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        tacky storage encrypt -passphrase hunter2
        tacky storage lock
    } -cleanup {
        catch {tacky destroy}
        file delete -force $cfg $data
    } -body {
        catch {tacky storage unlock -passphrase hunter2 \
                   -deviceKey [string repeat \x07 32]} err
        set err
    } -result {-deviceKey goes with -pin, not with -passphrase}

test storage-empty-chat-rows-archived-once {the rows an older build filed under the empty chat JID are moved out at the first open: its messages (a readable one, a run of unreadable ones) to message_archive, nothing of them deleted, its holes and unreadable bookkeeping deleted, the other chats untouched; the open marks it done and a later one does not look again} \
    -setup {
        package require sqlite3
        set dir [file tempdir tacky-emptychat]
        set path [file join $dir s.aps]
    } -cleanup {
        catch {::ec_s destroy}
        catch {ec_db close}
        file delete -force $dir
    } -body {
        tacky_store create ::ec_s -path $path
        ::ec_s destroy
        sqlite3 ec_db $path
        ec_db eval {DELETE FROM app_state WHERE module = 'storage' AND key = 'empty_chat_archived'}
        ec_db eval {INSERT INTO accounts (id, bare_jid, created_at) VALUES (1, 'a@example.com', 1)}
        foreach {chat ts kind unreadable body sid} {
            ""                   100 message ""  hello  s1
            ""                   200 message run ""     ""
            ""                   300 hole    ""  ""     ""
            alice@example.com    100 message ""  kept   s2
            alice@example.com    150 hole    ""  ""     ""
        } {
            ec_db eval {INSERT INTO chat_message (account_id, chat_jid, timestamp, kind, unreadable, body, server_id, id)
                        VALUES (1, $chat, $ts, $kind, $unreadable, $body, $sid, $chat || $ts)}
        }
        ec_db eval {INSERT INTO chat_unreadable_msg (account_id, chat_jid, timestamp, server_id) VALUES (1, '', 200, 'u1')}
        ec_db close
        tacky_store create ::ec_s -path $path
        ::ec_s destroy
        sqlite3 ec_db $path
        set left [ec_db eval {SELECT chat_jid || ':' || timestamp || ':' || kind FROM chat_message ORDER BY chat_jid, timestamp}]
        set archived [ec_db eval {SELECT timestamp FROM message_archive WHERE account_id = 1 AND chat_jid = '' ORDER BY timestamp}]
        set body [dict get [ec_db onecolumn {SELECT row FROM message_archive WHERE chat_jid = '' AND timestamp = 100}] body]
        set unr [ec_db eval {SELECT count(*) FROM chat_unreadable_msg WHERE chat_jid = ''}]
        set marked [ec_db exists {SELECT 1 FROM app_state WHERE module = 'storage' AND key = 'empty_chat_archived'}]
        # A row written after the mark is not looked for again.
        ec_db eval {INSERT INTO chat_message (account_id, chat_jid, timestamp, kind) VALUES (1, '', 400, 'hole')}
        ec_db close
        tacky_store create ::ec_s -path $path
        ::ec_s destroy
        sqlite3 ec_db $path
        list $left $archived $body $unr $marked [ec_db eval {SELECT count(*) FROM chat_message WHERE chat_jid = ''}]
    } -result {{alice@example.com:100:message alice@example.com:150:hole} {100 200} hello 0 1 1}

test storage-parked-module-state-dropped-once {a 1.3 beta's state of the parked modules (mls, mux_megolm, payment, stories) is dropped at the first open, and the open marks it done: a later open does not scan module_state for them again} \
    -setup {
        package require sqlite3
        set dir [file tempdir tacky-parked]
        set path [file join $dir s.aps]
    } -cleanup {
        catch {::pk_s destroy}
        catch {pk_db close}
        file delete -force $dir
    } -body {
        tacky_store create ::pk_s -path $path
        ::pk_s destroy
        sqlite3 pk_db $path
        pk_db eval {DELETE FROM app_state WHERE module = 'storage' AND key = 'parked_state_dropped'}
        pk_db eval {INSERT INTO accounts (id, bare_jid, created_at) VALUES (1, 'a@example.com', 1)}
        foreach m {mls mux_megolm payment stories} {
            pk_db eval {INSERT INTO module_state (account_id, module, key, value) VALUES (1, $m, 'k', CAST('v' AS BLOB))}
        }
        pk_db close
        tacky_store create ::pk_s -path $path
        ::pk_s destroy
        sqlite3 pk_db $path
        set first [pk_db eval {SELECT count(*) FROM module_state WHERE module IN ('mls', 'mux_megolm', 'payment', 'stories')}]
        set marked [pk_db exists {SELECT 1 FROM app_state WHERE module = 'storage' AND key = 'parked_state_dropped'}]
        # A row written after the mark is not looked for again.
        pk_db eval {INSERT INTO module_state (account_id, module, key, value) VALUES (1, 'mls', 'k', CAST('v' AS BLOB))}
        pk_db close
        tacky_store create ::pk_s -path $path
        ::pk_s destroy
        sqlite3 pk_db $path
        list $first $marked [pk_db eval {SELECT count(*) FROM module_state WHERE module = 'mls'}]
    } -result {0 1 1}
