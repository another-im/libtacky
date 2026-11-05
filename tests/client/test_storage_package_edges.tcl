# tacky::core::storage's op builders and the store's edges that tests/tcl/test_storage_package.tcl
# covers only outside tcltest: each op submitted against a real transient
# store and read back through the store's own methods, since the point of
# the layer is the SQL boundary and a mock would agree with it.
package require tcltest
namespace import ::tcltest::*
package require tacky::core::storage

set store_common {
    -setup {
        tacky_store create S
        set a [S account_id alice@example.com]
    }
    -cleanup {
        S destroy
        unset -nocomplain a
    }
}

# -- the handle ------------------------------------------------------------------

test tackystorage-db-is-the-sqlite3-command {db hands out the sqlite3 command the modules run their own SQL through} \
    {*}$store_common -body {
        set db [S db]
        S commit [list [::tacky::core::storage::op_app_put m k v]]
        list [$db onecolumn {SELECT count(*) FROM app_state WHERE module = 'm'}] \
            [expr {[$db onecolumn {PRAGMA user_version}] == $::tacky::core::storage::SCHEMA_VERSION}]
    } -result {1 1}

test tackystorage-submit-inside-the-callers-transaction {a submit inside a module's own transaction joins it, and a rollback undoes both} \
    {*}$store_common -body {
        set db [S db]
        catch {
            $db transaction {
                $db eval {INSERT INTO chat_message (account_id, chat_jid, timestamp, body) VALUES ($a, 'x@y', 1, 'hi')}
                S submit [list [::tacky::core::storage::op_app_put m k v]]
                error boom
            }
        }
        list [$db onecolumn {SELECT count(*) FROM chat_message}] [S app_get m k]
    } -result {0 {}}

test tackystorage-transient-store-vanishes {a transient store is a private temp file that goes with the handle} -body {
    tacky_store create T -transient 1
    set path [[T db] onecolumn {SELECT file FROM pragma_database_list WHERE name = 'main'}]
    set before [list [file exists $path] [format %o [expr {[file attributes $path -permissions] & 0o777}]]]
    T destroy
    list {*}$before [file exists $path] [file exists $path-wal]
} -result {1 600 0 0}

test tackystorage-closed-store-refuses {a destroyed store's command is gone, and a store refuses after its handle closed} \
    -body {
        tacky_store create T
        T Close
        list [catch {T account_list} msg opts] [lindex [dict get $opts -errorcode] 3]
    } -cleanup {
        catch {T destroy}
    } -result {1 CLOSED}

# -- app state ---------------------------------------------------------------

test tackystorage-app-delete-removes-one-key {op_app_delete forgets one key and leaves its neighbours} \
    {*}$store_common -body {
        S commit [list [::tacky::core::storage::op_app_put tacky_setting theme dark] \
                       [::tacky::core::storage::op_app_put tacky_setting lang en]]
        S commit [list [::tacky::core::storage::op_app_delete tacky_setting lang]]
        list [S app_keys tacky_setting] [S app_get tacky_setting lang] \
            [S app_get_bytes tacky_setting theme]
    } -result {theme {} dark}

test tackystorage-app-delete-of-a-missing-key-is-harmless {deleting a key that was never put commits and changes nothing} \
    {*}$store_common -body {
        S commit [list [::tacky::core::storage::op_app_put tacky_setting theme dark]]
        S commit [list [::tacky::core::storage::op_app_delete tacky_setting nope]]
        S app_keys tacky_setting
    } -result {theme}

test tackystorage-app-state-is-bytes {a binary app value comes back byte for byte} \
    {*}$store_common -body {
        set blob [binary format c* {0 255 10 13 0}]
        S commit [list [::tacky::core::storage::op_app_put ui geometry $blob]]
        list [expr {[S app_get ui geometry] eq $blob}] [string length [S app_get_bytes ui geometry]]
    } -result {1 5}

# -- roster ------------------------------------------------------------------

test tackystorage-roster-version-round-trips {op_roster_version stores the ver a roster push carried; an empty one clears it} \
    {*}$store_common -body {
        set before [S roster_version $a]
        S commit [list [::tacky::core::storage::op_roster_version $a ver-17]]
        set mid [S roster_version $a]
        S commit [list [::tacky::core::storage::op_roster_version $a ""]]
        list $before $mid [S roster_version $a]
    } -result {{} ver-17 {}}

test tackystorage-roster-clear-empties-one-account {op_roster_clear drops every item of the account and leaves another's roster alone} \
    {*}$store_common -body {
        set b [S account_id bob@example.com]
        S commit [list [::tacky::core::storage::op_roster_put $a romeo@x -subscription both] \
                       [::tacky::core::storage::op_roster_put $a tybalt@x -subscription to] \
                       [::tacky::core::storage::op_roster_put $b nurse@x -subscription both]]
        S commit [list [::tacky::core::storage::op_roster_clear $a]]
        list [llength [S roster_items $a]] [lmap r [S roster_items $b] {dict get $r jid}]
    } -result {0 nurse@x}

test tackystorage-roster-clear-drops-the-version {op_roster_clear takes the account's roster version with its items (XEP-0237), and leaves another account's} \
    {*}$store_common -body {
        set b [S account_id bob@example.com]
        S commit [list [::tacky::core::storage::op_roster_put $a romeo@x] [::tacky::core::storage::op_roster_version $a v3] \
                       [::tacky::core::storage::op_roster_version $b w7]]
        S commit [list [::tacky::core::storage::op_roster_clear $a]]
        list [S roster_version $a] [S roster_version $b]
    } -result {{} w7}

test tackystorage-roster-full-replace-in-one-group {a clear, the new items and the new version in one group leave exactly the new roster} \
    {*}$store_common -body {
        S commit [list [::tacky::core::storage::op_roster_put $a old@x] [::tacky::core::storage::op_roster_version $a v1]]
        S commit [list [::tacky::core::storage::op_roster_clear $a] \
                       [::tacky::core::storage::op_roster_put $a new@x -subscription both] \
                       [::tacky::core::storage::op_roster_version $a v2]]
        list [lmap r [S roster_items $a] {dict get $r jid}] [S roster_version $a]
    } -result {new@x v2}

test tackystorage-roster-item-shape {a roster item reads back as the dict the modules expect, groups as a list, approved as a boolean} \
    {*}$store_common -body {
        S commit [list [::tacky::core::storage::op_roster_put $a romeo@x -name Romeo -subscription both \
            -ask subscribe -groups {Friends {Old Friends}} -approved yes]]
        S roster_item $a romeo@x
    } -result {jid romeo@x name Romeo subscription both ask subscribe groups {Friends {Old Friends}} approved 1}

# -- ops are dicts -----------------------------------------------------------

test tackystorage-op-is-a-dict {an op is a plain dict {op name field value ...}, and a hand-built one is accepted} \
    {*}$store_common -body {
        S commit [list [::tacky::core::storage::op_roster_version $a v9]]
        S commit [list [dict create op set_roster_version account $a version ""]]
        list [dict get [::tacky::core::storage::op_roster_version $a v9] op] [S roster_version $a]
    } -result {set_roster_version {}}

test tackystorage-op-account-settings-carries-only-what-was-given {op_account_settings names only the fields passed, enabled as 0/1} \
    -body {
        list [::tacky::core::storage::op_account_settings 3 -enabled yes -password ""] \
             [::tacky::core::storage::op_account_settings 3]
    } -result {{op set_account_settings account 3 password {} enabled 1} {op set_account_settings account 3}}

test tackystorage-unknown-op-fails-the-group {an op the store does not know fails the whole group with ARG and nothing lands} \
    {*}$store_common -body {
        set rc [catch {S submit [list [::tacky::core::storage::op_app_put m k v] {op frobnicate}]} msg opts]
        list $rc [lindex [dict get $opts -errorcode] 3] [S app_get m k]
    } -result {1 ARG {}}

# -- submit returns nothing ----------------------------------------------------

test tackystorage-submit-returns-nothing {submit and commit return nothing: the write is on disk when they return} \
    {*}$store_common -body {
        list [S submit [list [::tacky::core::storage::op_app_put m k v]]] [S commit [list [::tacky::core::storage::op_app_put m k2 v]]] \
            [S submit {}] [S app_keys m]
    } -result {{} {} {} {k k2}}

# -- account removal -----------------------------------------------------------

test tackystorage-remove-account-cascades {op_account_remove takes every row of the account, and only that account's} \
    {*}$store_common -body {
        set b [S account_id bob@example.com]
        S commit [list [::tacky::core::storage::op_roster_put $a romeo@x] [::tacky::core::storage::op_roster_put $b nurse@x] \
                       [::tacky::core::storage::op_module_put $a m k v] [::tacky::core::storage::op_module_put $b m k v] \
                       [::tacky::core::storage::op_pep_put $a p n i x] [::tacky::core::storage::op_pep_put $b p n i x]]
        S commit [list [::tacky::core::storage::op_account_remove $a]]
        list [S account_find alice@example.com] [llength [S roster_items $a]] [S module_get $a m k] [S pep_items $a p n] \
             [llength [S roster_items $b]] [S module_get $b m k] [S pep_items $b p n]
    } -result {{} 0 {} {} 1 v {i x}}

