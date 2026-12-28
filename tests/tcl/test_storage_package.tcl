# Tests the tacky::core::storage layer against a real store -- no mocks, because the point
# of this layer is the SQL, the binding of bytes and integers into STRICT
# tables and the exact Tcl shapes it hands back, and a mock would agree with
# it by construction. Run from anywhere:
#   tclsh9.0 tests/tcl/test_storage_package.tcl
# The sqlite3 package comes from _build/ext/sqlite3 (deps.mk `sqlite3`); as
# tests/run.tcl does, TACKY_EXT_DIR names another tree of extension
# directories to look in first.
set root [file normalize [file join [file dirname [info script]] .. ..]]
if {[info exists env(TACKY_EXT_DIR)] && $env(TACKY_EXT_DIR) ne ""} {
    lappend auto_path {*}[glob -nocomplain -type d [file join $env(TACKY_EXT_DIR) *]]
}
lappend auto_path [file join $root tacky] {*}[glob -nocomplain -type d [file join $root _build/ext *]]
package require tacky::core::storage
set fails 0
proc check {name cond} {
    if {[uplevel 1 [list expr $cond]]} { puts "ok   $name" } else { puts "FAIL $name"; incr ::fails }
}
# Run a script expected to fail; returns the error's -errorcode name (index 3).
proc failname {script} {
    if {![catch {uplevel 1 $script} msg opts]} { return "no error: $msg" }
    return [lindex [dict get $opts -errorcode] 3]
}
set dir [file join /tmp backend-tackystorage-[pid]]
file mkdir $dir

# ---- a transient store -------------------------------------------------------

tacky_store create S
set db [S db]
check "db is the sqlite3 command" {[info commands $db] ne "" && [$db onecolumn {SELECT 1}] == 1}
check "a fresh file is at schema v5" {[$db onecolumn {PRAGMA user_version}] == 5}
check "  with omemo_profiles and the unreadable columns on chat_message" \
    {[llength [$db eval {SELECT name FROM pragma_table_info('chat_message')
                         WHERE name IN ('omemo_profiles', 'unreadable', 'unreadable_run')}]] == 3}
check "WAL, foreign keys on, synchronous OFF (a transient store skips the fsync)" \
    {[$db onecolumn {PRAGMA journal_mode}] eq "wal" && [$db onecolumn {PRAGMA foreign_keys}] == 1
     && [$db onecolumn {PRAGMA synchronous}] == 0}
set tables [$db eval {SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name}]
foreach t {accounts roster roster_meta pep_items module_state app_state otr_key otr_fingerprint
           chat_message chat_fts message_reaction chat_own_read chat_notify webxdc_update webxdc_instance
           message_patch message_alias chat_archive_mark chat_unreadable_msg} {
    check "table $t exists" {$t in $tables}
}
foreach t {messages messages_fts stanza_ids message_events reactions presence sessions sm_unacked archive_sync} {
    check "dead table $t is not created" {$t ni $tables}
}
check "the media index and the FTS triggers are there" \
    {[$db onecolumn {SELECT count(*) FROM sqlite_master WHERE name = 'chat_message_media'}] == 1
     && [$db onecolumn {SELECT count(*) FROM sqlite_master WHERE type = 'trigger' AND name LIKE 'chat_fts_%'}] == 3}
set transientPath [$db onecolumn {SELECT file FROM pragma_database_list WHERE name = 'main'}]
check "a transient store is a real file, not :memory:" {[file exists $transientPath]}

# ---- accounts ----------------------------------------------------------------

set a [S account_id alice@example.com]
check "account_id creates and returns an id" {$a == 1}
check "account_id is idempotent" {[S account_id alice@example.com] == 1}
check "account_find on a stranger is empty" {[S account_find nobody@example.com] eq ""}
check "account_find finds" {[S account_find alice@example.com] == 1}
check "account_get on a stranger is empty" {[S account_get 99] eq ""}

check "submit returns nothing" {[S commit [list [::tacky::core::storage::op_account_settings $a -resource laptop -enabled 1 -password hunter2]]] eq ""}
set acc [S account_get $a]
check "settings round-trip" {[dict get $acc resource] eq "laptop" && [dict get $acc password] eq "hunter2"}
check "enabled decodes as a boolean" {[dict get $acc enabled] == 1}
check "jid comes back" {[dict get $acc jid] eq "alice@example.com"}
check "the account dict has exactly the keys it had, in order" \
    {[dict keys $acc] eq {account jid resource enabled password websocket_url host port tls proxy tor i2p sasl2 sasl_pin user_agent_id fast_token fast_token_mechanism fast_token_expiry fast_token_count oauth_token oauth_refresh_token oauth_token_endpoint oauth_client_id oauth_client_secret}}
check "unset columns read as empty" {[dict get $acc websocket_url] eq "" && [dict get $acc port] eq "" && [dict get $acc fast_token] eq ""}

# The trap this guards: toggling enabled must not wipe the password.
S commit [list [::tacky::core::storage::op_account_settings $a -enabled 0]]
set acc [S account_get $a]
check "partial update keeps password" {[dict get $acc password] eq "hunter2"}
check "partial update applied enabled" {[dict get $acc enabled] == 0}
S commit [list [::tacky::core::storage::op_account_settings $a -password ""]]
check "empty string clears password" {[dict get [S account_get $a] password] eq ""}
check "and it is NULL in the file, not ''" {[$db onecolumn {SELECT password IS NULL FROM accounts WHERE id = $a}] == 1}

S commit [list [::tacky::core::storage::op_account_settings $a -websocket_url wss://example.com/ws \
    -host xmpp.example.com -port 5223 -tls direct \
    -user_agent_id 0f3c2a4e-7b1d-4c6e-9a2f-1b2c3d4e5f60 -fast_token tok \
    -fast_token_mechanism HT-SHA-256-NONE -fast_token_expiry 2027-01-01T00:00:00Z]]
set acc [S account_get $a]
check "the endpoint and device columns round-trip" \
    {[dict get $acc websocket_url] eq "wss://example.com/ws" && [dict get $acc host] eq "xmpp.example.com"
     && [dict get $acc port] == 5223 && [dict get $acc tls] eq "direct"
     && [dict get $acc user_agent_id] eq "0f3c2a4e-7b1d-4c6e-9a2f-1b2c3d4e5f60" && [dict get $acc fast_token] eq "tok"
     && [dict get $acc fast_token_mechanism] eq "HT-SHA-256-NONE" && [dict get $acc fast_token_expiry] eq "2027-01-01T00:00:00Z"}
check "port is stored as an integer" {[$db onecolumn {SELECT typeof(port) FROM accounts WHERE id = $a}] eq "integer"}
S commit [list [::tacky::core::storage::op_account_settings $a -fast_token_count 7]]
check "the token's count round-trips as an integer" \
    {[dict get [S account_get $a] fast_token_count] == 7
     && [$db onecolumn {SELECT typeof(fast_token_count) FROM accounts WHERE id = $a}] eq "integer"}
check "a negative count is refused by the schema" \
    {[catch {S commit [list [::tacky::core::storage::op_account_settings $a -fast_token_count -1]]}] == 1}
S commit [list [::tacky::core::storage::op_account_settings $a -fast_token_count ""]]
check "an empty count clears it" {[dict get [S account_get $a] fast_token_count] eq ""}
S commit [list [::tacky::core::storage::op_account_settings $a -port "" -fast_token "" -fast_token_mechanism "" -fast_token_expiry ""]]
set acc [S account_get $a]
check "empty port and token clear them, the rest stays" \
    {[dict get $acc port] eq "" && [dict get $acc fast_token] eq "" && [dict get $acc host] eq "xmpp.example.com"}
check "an out-of-range port is refused by the schema" \
    {[catch {S commit [list [::tacky::core::storage::op_account_settings $a -port 70000]]}] == 1}
check "a bad tls value is refused by the schema" \
    {[catch {S commit [list [::tacky::core::storage::op_account_settings $a -tls tcp]]}] == 1}
check "a settings op on a missing account is NOT_FOUND" \
    {[failname {S commit [list [::tacky::core::storage::op_account_settings 99 -enabled 1]]}] eq "NOT_FOUND"}
check "a settings op with no fields still checks the account" \
    {[failname {S commit [list [::tacky::core::storage::op_account_settings 99]]}] eq "NOT_FOUND"
     && [catch {S commit [list [::tacky::core::storage::op_account_settings $a]]}] == 0}

set b [S account_id bob@example.com]
check "account_list has both, in order" {[llength [S account_list]] == 2 && [dict get [lindex [S account_list] 1] jid] eq "bob@example.com"}
check "account_list rows equal account_get rows" {[lindex [S account_list] 0] eq [S account_get $a]}

# ---- app state: arbitrary preferences, text and binary ------------------------

S commit [list [::tacky::core::storage::op_app_put tacky_setting theme dark] \
               [::tacky::core::storage::op_app_put tacky_setting lang en]]
check "app_get returns the value" {[S app_get tacky_setting theme] eq "dark"}
check "app_get_bytes is the same" {[S app_get_bytes tacky_setting theme] eq "dark"}
check "app_keys lists in order" {[S app_keys tacky_setting] eq {lang theme}}
check "app_keys filters by literal prefix" {[S app_keys tacky_setting th] eq {theme} && [S app_keys tacky_setting %] eq {}}
check "missing app key is empty" {[S app_get tacky_setting nope] eq ""}
S commit [list [::tacky::core::storage::op_app_delete tacky_setting lang]]
check "delete removes the key" {[S app_keys tacky_setting] eq {theme}}
S commit [list [::tacky::core::storage::op_app_put tacky_setting theme light]]
check "put replaces" {[S app_get tacky_setting theme] eq "light"}
check "app values are BLOBs in the file" {[$db onecolumn {SELECT typeof(value) FROM app_state WHERE key = 'theme'}] eq "blob"}

# ---- module state: binary must survive; this is the byte path OMEMO depends on

set blob [binary format c* {0 1 2 255 254 128 10 13 39 34 0}]
S commit [list [::tacky::core::storage::op_module_put $a omemo session/x@y/1 $blob]]
check "module bytes round-trip exactly" {[S module_get $a omemo session/x@y/1] eq $blob}
check "and are a BLOB in the file" {[$db onecolumn {SELECT typeof(value) FROM module_state WHERE key = 'session/x@y/1'}] eq "blob"}
# A byte array that has grown a string representation (here: it was
# compared) is still bound as a BLOB, not as text.
set shown $blob; string length $shown
S commit [list [::tacky::core::storage::op_module_put $a omemo session/x@y/shown $shown]]
check "a byte array with a string rep is still stored as a BLOB" \
    {[$db onecolumn {SELECT typeof(value) FROM module_state WHERE key = 'session/x@y/shown'}] eq "blob"
     && [S module_get $a omemo session/x@y/shown] eq $blob}
S commit [list [::tacky::core::storage::op_module_put $a omemo session/x@y/2 ab] \
               [::tacky::core::storage::op_module_put $a omemo prekey/7 cd] \
               [::tacky::core::storage::op_module_put $a omemo session/x_y/3 under]]
check "module_prefix filters and orders" {[dict keys [S module_prefix $a omemo session/x@y/]] eq {session/x@y/1 session/x@y/2 session/x@y/shown}}
check "module_prefix treats _ literally" {[dict keys [S module_prefix $a omemo session/x_]] eq {session/x_y/3}}
check "module_prefix with no prefix lists all, values as bytes" \
    {[llength [S module_prefix $a omemo]] == 10 && [dict get [S module_prefix $a omemo] session/x@y/1] eq $blob}
check "module state is per-account" {[S module_get $b omemo session/x@y/1] eq ""}
S commit [list [::tacky::core::storage::op_module_put_text $a attachment_key h1 "iv käy"]]
check "text module state round-trips through utf-8" {[S module_get_text $a attachment_key h1] eq "iv käy"}
check "missing text is empty" {[S module_get_text $a attachment_key nope] eq ""}
S commit [list [::tacky::core::storage::op_module_delete $a omemo prekey/7]]
check "module delete removes the key" {[S module_get $a omemo prekey/7] eq ""}

# ---- roster ----------------------------------------------------------------------

check "roster_version is empty before a push" {[S roster_version $a] eq ""}
S commit [list [::tacky::core::storage::op_roster_put $a romeo@example.com -name Romeo -subscription both \
                    -ask subscribe -groups {Friends Family} -approved 1] \
               [::tacky::core::storage::op_roster_put $a tybalt@example.com] \
               [::tacky::core::storage::op_roster_version $a ver-17]]
set romeo [S roster_item $a romeo@example.com]
check "a roster item round-trips with its exact shape" \
    {$romeo eq {jid romeo@example.com name Romeo subscription both ask subscribe groups {Friends Family} approved 1}}
check "a bare roster item takes the defaults" \
    {[S roster_item $a tybalt@example.com] eq {jid tybalt@example.com name {} subscription none ask {} groups {} approved 0}}
check "roster_items lists in JID order" {[lmap r [S roster_items $a] {dict get $r jid}] eq {romeo@example.com tybalt@example.com}}
check "roster_item on a stranger is empty" {[S roster_item $a nobody@example.com] eq ""}
check "roster_version round-trips" {[S roster_version $a] eq "ver-17"}
S commit [list [::tacky::core::storage::op_roster_put $a romeo@example.com -subscription to -groups {Friends}]]
check "roster put replaces the whole item" \
    {[S roster_item $a romeo@example.com] eq {jid romeo@example.com name {} subscription to ask {} groups Friends approved 0}}
S commit [list [::tacky::core::storage::op_roster_remove $a tybalt@example.com]]
check "roster remove" {[llength [S roster_items $a]] == 1}
S commit [list [::tacky::core::storage::op_roster_version $a ""]]
check "an empty roster version clears it" {[S roster_version $a] eq ""}
S commit [list [::tacky::core::storage::op_roster_clear $a]]
check "roster clear" {[S roster_items $a] eq {}}

# ---- PEP items --------------------------------------------------------------------

S commit [list [::tacky::core::storage::op_pep_put $a bob@example.com urn:node item2 $blob 1700000000001] \
               [::tacky::core::storage::op_pep_put $a bob@example.com urn:node item1 "<metadata/>"]]
check "pep_items lists in id order with the payload bytes" \
    {[S pep_items $a bob@example.com urn:node] eq [list item1 "<metadata/>" item2 $blob]}
check "pep_item is the bytes" {[S pep_item $a bob@example.com urn:node item2] eq $blob}
check "pep_item_text decodes" {[S pep_item_text $a bob@example.com urn:node item1] eq "<metadata/>"}
check "a missing item is empty" {[S pep_item $a bob@example.com urn:node nope] eq "" && [S pep_item_text $a bob@example.com urn:node nope] eq ""}
check "pep_item_at is the item's at, empty when absent" \
    {[S pep_item_at $a bob@example.com urn:node item2] == 1700000000001
     && [S pep_item_at $a bob@example.com urn:node nope] eq ""}
check "pep_item_ids is ids and at, newest first, past an offset" \
    {[lmap {i at} [S pep_item_ids $a bob@example.com urn:node] { set i }] eq {item1 item2}
     && [S pep_item_ids $a bob@example.com urn:node 1] eq {item2 1700000000001}
     && [S pep_item_ids $a bob@example.com urn:node 2] eq {}}
check "at is stored as an integer" {[$db onecolumn {SELECT typeof(at) FROM pep_items WHERE item_id = 'item2'}] eq "integer"}
S commit [list [::tacky::core::storage::op_pep_put $a bob@example.com urn:node item1 replaced 5]]
check "pep put replaces payload and at" \
    {[S pep_item_text $a bob@example.com urn:node item1] eq "replaced"
     && [$db onecolumn {SELECT at FROM pep_items WHERE item_id = 'item1'}] == 5}
S commit [list [::tacky::core::storage::op_pep_remove $a bob@example.com urn:node item1]]
check "pep remove" {[dict keys [S pep_items $a bob@example.com urn:node]] eq {item2}}
S commit [list [::tacky::core::storage::op_pep_put $a bob@example.com urn:other x y]]
S commit [list [::tacky::core::storage::op_pep_clear $a bob@example.com urn:node]]
check "pep clear empties one node only" \
    {[S pep_items $a bob@example.com urn:node] eq {} && [S pep_items $a bob@example.com urn:other] eq {x y}}

# ---- groups are atomic ----------------------------------------------------------

S commit [list [::tacky::core::storage::op_app_put atomic k v]]
check "an unknown op is ARG" {[failname {S submit [list [::tacky::core::storage::op_app_put atomic k2 v2] {op no_such_op}]}] eq "ARG"}
check "and the op before it did not land" {[S app_get atomic k2] eq ""}
check "a NOT_FOUND in a group rolls the whole group back" \
    {[failname {S submit [list [::tacky::core::storage::op_app_put atomic k3 v3] [::tacky::core::storage::op_account_remove 99]]}] eq "NOT_FOUND"
     && [S app_get atomic k3] eq ""}
check "a constraint failure is BACKEND with the sqlite message" \
    {[catch {S submit [list [::tacky::core::storage::op_module_put 99 m k v]]} msg opts] == 1
     && [lindex [dict get $opts -errorcode] 3] eq "BACKEND" && [string match "*FOREIGN KEY*" $msg]}
check "an empty submit is fine" {[S submit {}] eq ""}
check "submit nests inside a caller's transaction" \
    {[catch {$db transaction { S submit [list [::tacky::core::storage::op_app_put atomic k4 v4]] }}] == 0 && [S app_get atomic k4] eq "v4"}

# ---- removing an account cascades ---------------------------------------------------

S commit [list [::tacky::core::storage::op_roster_put $b nurse@x] [::tacky::core::storage::op_pep_put $b p n i x] \
               [::tacky::core::storage::op_module_put $b m k v] \
               [::tacky::core::storage::op_roster_version $b v1]]
$db eval {INSERT INTO chat_message (account_id, chat_jid, timestamp, body) VALUES ($b, 'x@y', 1, 'hi')}
# A store from before OTR's removal still has its rows in the two tables kept.
$db eval {INSERT INTO otr_key (account_id, dsa_private, created_ts) VALUES ($b, X'6b', 1)}
$db eval {INSERT INTO otr_fingerprint (account_id, peer_bare, fingerprint, trust, first_seen_ts, last_seen_ts)
          VALUES ($b, 'peer@x', 'CCCC', 'untrusted', 1, 1)}
S commit [list [::tacky::core::storage::op_account_remove $b]]
check "the account is gone" {[S account_find bob@example.com] eq "" && [llength [S account_list]] == 1}
check "and every row of it with it" \
    {[$db onecolumn {SELECT count(*) FROM roster WHERE account_id = $b}] == 0
     && [$db onecolumn {SELECT count(*) FROM roster_meta WHERE account_id = $b}] == 0
     && [$db onecolumn {SELECT count(*) FROM pep_items WHERE account_id = $b}] == 0
     && [$db onecolumn {SELECT count(*) FROM module_state WHERE account_id = $b}] == 0
     && [$db onecolumn {SELECT count(*) FROM otr_key WHERE account_id = $b}] == 0
     && [$db onecolumn {SELECT count(*) FROM otr_fingerprint WHERE account_id = $b}] == 0
     && [$db onecolumn {SELECT count(*) FROM chat_message WHERE account_id = $b}] == 0}
check "the other account's rows stay" {[llength [S module_prefix $a omemo]] > 0}
check "removing it again is NOT_FOUND" {[failname {S commit [list [::tacky::core::storage::op_account_remove $b]]}] eq "NOT_FOUND"}

# ---- export_to -------------------------------------------------------------------

set copy [file join $dir copy.db]
S export_to $copy
check "export_to writes a plaintext copy, born private" {[file exists $copy] && [format %o [expr {[file attributes $copy -permissions] & 0o777}]] eq "600"}
tacky_store create C -path $copy
check "the copy opens and has the rows" {[C account_find alice@example.com] == 1 && [C module_get $a omemo session/x@y/1] eq $blob}
C destroy
check "export_to refuses to overwrite" {[failname {S export_to $copy}] eq "OPEN"}
set hasCodec [S has_codec]
S destroy
check "a transient store's file is gone after destroy" {![file exists $transientPath] && ![file exists $transientPath-wal]}

# ---- a file-backed store: created private, survives a reopen ------------------------

set path [file join $dir a.db]
tacky_store create F -path $path
check "a new store file is 0600" {[format %o [expr {[file attributes $path -permissions] & 0o777}]] eq "600"}
check "a file-backed store is WAL with synchronous FULL" \
    {[[F db] onecolumn {PRAGMA journal_mode}] eq "wal" && [[F db] onecolumn {PRAGMA synchronous}] == 2}
set fa [F account_id alice@example.com]
F commit [list [::tacky::core::storage::op_app_put setting theme dark] [::tacky::core::storage::op_module_put $fa m k $blob]]
F destroy
tacky_store create F -path $path
check "rows survive a reopen" {[F app_get setting theme] eq "dark" && [F module_get $fa m k] eq $blob}
check "and the version is still 5" {[[F db] onecolumn {PRAGMA user_version}] == 5}
F destroy
# A store made before the token's count had a column gets it at open.
sqlite3 mk $path
mk eval {ALTER TABLE accounts DROP COLUMN fast_token_count}
mk close
tacky_store create F -path $path
check "a store without fast_token_count gains it, its rows intact" \
    {[dict get [F account_get $fa] fast_token_count] eq "" && [dict get [F account_get $fa] jid] eq "alice@example.com"
     && [[F db] onecolumn {PRAGMA user_version}] == 5}
F commit [list [::tacky::core::storage::op_account_settings $fa -fast_token_count 2]]
check "  and takes a count" {[dict get [F account_get $fa] fast_token_count] == 2}
F destroy
# And one made before the XEP-0493 columns gets them the same way.
sqlite3 mk $path
mk eval {ALTER TABLE accounts DROP COLUMN oauth_token; ALTER TABLE accounts DROP COLUMN oauth_client_id;
         ALTER TABLE accounts DROP COLUMN oauth_client_secret}
mk close
tacky_store create F -path $path
F commit [list [::tacky::core::storage::op_account_settings $fa -oauth_token at -oauth_client_id cid -oauth_client_secret cs]]
check "a store without the OAuth columns gains them, and they take a token and a client id" \
    {[dict get [F account_get $fa] oauth_token] eq "at" && [dict get [F account_get $fa] oauth_client_id] eq "cid"
     && [dict get [F account_get $fa] oauth_client_secret] eq "cs"
     && [dict get [F account_get $fa] fast_token_count] == 2}
F commit [list [::tacky::core::storage::op_account_settings $fa -oauth_token ""]]
check "  and an empty token clears it" {[dict get [F account_get $fa] oauth_token] eq ""}
F destroy
# And one made before the i2p column: it gains it, off for the rows it has.
sqlite3 mk $path
mk eval {UPDATE accounts SET tor = 1 WHERE id = $fa; ALTER TABLE accounts DROP COLUMN i2p}
mk close
tacky_store create F -path $path
check "a store without the i2p column gains it, off for its rows, tor as it was" \
    {[dict get [F account_get $fa] i2p] == 0 && [dict get [F account_get $fa] tor] == 1
     && "i2p" in [[F db] eval {SELECT name FROM pragma_table_info('accounts')}]}
F commit [list [::tacky::core::storage::op_account_settings $fa -tor 0 -i2p 1]]
check "  and takes i2p" {[dict get [F account_get $fa] i2p] == 1 && [dict get [F account_get $fa] tor] == 0}
F commit [list [::tacky::core::storage::op_account_settings $fa -i2p ""]]
check "  and an empty i2p is NULL, read as off" {[dict get [F account_get $fa] i2p] == 0
    && [[F db] onecolumn {SELECT i2p IS NULL FROM accounts WHERE id = $fa}] == 1}
F destroy
# And one made before the sasl2 column (1.3.7) and the pin (1.3.8): it
# gains both, NULL for the rows it has -- SASL2 when offered, held to a pin
# the first sign-in records.
sqlite3 mk $path
mk eval {ALTER TABLE accounts DROP COLUMN sasl2}
mk eval {ALTER TABLE accounts DROP COLUMN sasl_pin}
mk close
tacky_store create F -path $path
check "a store without the sasl2 and sasl_pin columns gains them, NULL for its rows" \
    {[dict get [F account_get $fa] sasl2] eq "" && [dict get [F account_get $fa] sasl_pin] eq ""
     && "sasl2" in [[F db] eval {SELECT name FROM pragma_table_info('accounts')}]
     && "sasl_pin" in [[F db] eval {SELECT name FROM pragma_table_info('accounts')}]}
F commit [list [::tacky::core::storage::op_account_settings $fa -sasl_pin {sasl2 1 mechanism scram cb {} ssdp 0}]]
check "  and takes a pin, and an empty one is NULL" \
    {[dict get [F account_get $fa] sasl_pin] eq {sasl2 1 mechanism scram cb {} ssdp 0}
     && [F commit [list [::tacky::core::storage::op_account_settings $fa -sasl_pin ""]]] eq ""
     && [[F db] onecolumn {SELECT sasl_pin IS NULL FROM accounts WHERE id = $fa}] == 1}
F commit [list [::tacky::core::storage::op_account_settings $fa -sasl2 0]]
check "  and takes sasl2 0" {[dict get [F account_get $fa] sasl2] == 0
    && [dict get [lindex [F account_list] 0] sasl2] == 0}
F commit [list [::tacky::core::storage::op_account_settings $fa -sasl2 ""]]
check "  and an empty sasl2 is NULL, read as such" {[dict get [F account_get $fa] sasl2] eq ""
    && [[F db] onecolumn {SELECT sasl2 IS NULL FROM accounts WHERE id = $fa}] == 1}
F destroy
check "a keyed transient store is refused" {[catch {tacky_store create T -transient 1 -rawkey [string repeat k 32]}] == 1}
check "-passphrase and -rawkey are exclusive" {[catch {tacky_store create T -path [file join $dir x.db] -passphrase p -rawkey [string repeat k 32]}] == 1}
check "neither left a handle" {[info commands T] eq ""}

# What a v3 file is: this schema without v5's revision table, v4's unreadable columns and table
# (and 1.1.16's chat_message_unread, which names them),
# and without omemo_profiles, which a v3 file only has from a test build that
# added it in place (the case below that puts it back).
set V3_SQL {DROP TABLE message_revision;
            DROP TABLE chat_unreadable_msg;
            DROP INDEX chat_message_unread;
            DROP INDEX chat_message_unreadable;
            ALTER TABLE chat_message DROP COLUMN unreadable;
            ALTER TABLE chat_message DROP COLUMN unreadable_run;
            ALTER TABLE chat_message DROP COLUMN omemo_profiles;
            PRAGMA user_version = 3}
# What a v2 file is: a v3 one without v3's patch clock columns and table.
set V2_SQL {DROP TABLE chat_archive_mark;
            ALTER TABLE chat_message DROP COLUMN edited_clock;
            ALTER TABLE chat_message DROP COLUMN edited_after;
            ALTER TABLE message_reaction DROP COLUMN clock;
            ALTER TABLE message_reaction DROP COLUMN after_ts;
            PRAGMA user_version = 2}

# ---- v1 -> v3: a store from before the message tables is brought up -----------------

set v1 [file join $dir v1.db]
file delete -force $v1
tacky_store create F -path $v1
set fa [F account_id alice@example.com]
[F db] eval {INSERT INTO chat_message (account_id, chat_jid, timestamp, body) VALUES ($fa, 'b@x', 7, 'kept')}
F destroy
# What a v1 file is: this schema without v3's and v2's columns and tables.
sqlite3 mk $v1
mk eval $V3_SQL
mk eval $V2_SQL
mk eval {DROP TABLE message_patch; DROP TABLE message_alias;
         ALTER TABLE chat_message DROP COLUMN mentions;
         ALTER TABLE accounts DROP COLUMN fast_token_count; PRAGMA user_version = 1}
mk close
tacky_store create F -path $v1
set fdb [F db]
check "a v1 store opens at v5" {[$fdb onecolumn {PRAGMA user_version}] == 5}
check "  with the mentions column" {"mentions" in [$fdb eval {SELECT name FROM pragma_table_info('chat_message')}]}
check "  and the patch and alias tables" {[$fdb onecolumn {SELECT count(*) FROM sqlite_master
    WHERE type = 'table' AND name IN ('message_patch', 'message_alias')}] == 2}
check "  and its rows as they were" {[$fdb eval {SELECT body, mentions FROM chat_message WHERE chat_jid = 'b@x'}] eq {kept {}}}
check "  and the fast_token_count column" {"fast_token_count" in [$fdb eval {SELECT name FROM pragma_table_info('accounts')}]}
check "  and v3's clock columns" {"edited_clock" in [$fdb eval {SELECT name FROM pragma_table_info('chat_message')}]
    && "clock" in [$fdb eval {SELECT name FROM pragma_table_info('message_reaction')}]}
check "  and v4's unreadable columns and table, and omemo_profiles" \
    {[llength [$fdb eval {SELECT name FROM pragma_table_info('chat_message')
                          WHERE name IN ('omemo_profiles', 'unreadable', 'unreadable_run')}]] == 3
     && [$fdb onecolumn {SELECT count(*) FROM sqlite_master
                         WHERE type = 'table' AND name = 'chat_unreadable_msg'}] == 1}
check "  its row's version unknown and not a run" \
    {[$fdb eval {SELECT omemo_profiles, unreadable, unreadable_run FROM chat_message WHERE chat_jid = 'b@x'}] eq {{} {} {}}}
F destroy

# ---- a v2 store from before the invite columns gains them in place ----------------

set v2 [file join $dir v2-invites.db]
file delete -force $v2
tacky_store create F -path $v2
set fa [F account_id alice@example.com]
[F db] eval {INSERT INTO chat_message (account_id, chat_jid, timestamp, body) VALUES ($fa, 'b@x', 8, 'kept')}
F destroy
sqlite3 mk $v2
mk eval $V3_SQL
mk eval $V2_SQL
mk eval {DROP INDEX chat_message_invite_room;
         ALTER TABLE chat_message DROP COLUMN invite;
         ALTER TABLE chat_message DROP COLUMN invite_room;
         ALTER TABLE chat_message DROP COLUMN invite_id;
         ALTER TABLE chat_message DROP COLUMN invite_state}
mk close
tacky_store create F -path $v2
set fdb [F db]
check "a v2 store without the invite columns gains them, at v5" \
    {[$fdb onecolumn {PRAGMA user_version}] == 5
     && [llength [$fdb eval {SELECT name FROM pragma_table_info('chat_message')
                             WHERE name IN ('invite', 'invite_room', 'invite_id', 'invite_state')}]] == 4}
check "  and the room index" {[$fdb onecolumn {SELECT count(*) FROM sqlite_master
    WHERE type = 'index' AND name = 'chat_message_invite_room'}] == 1}
check "  and its rows as they were" {[$fdb eval {SELECT body, invite, invite_state FROM chat_message WHERE chat_jid = 'b@x'}] eq {kept {} {}}}
F destroy

# ---- a store from before the pending-sends index gains it in place ----------------

set vp [file join $dir v4-pending-index.db]
file delete -force $vp
tacky_store create F -path $vp
F destroy
sqlite3 mk $vp
mk eval {DROP INDEX IF EXISTS chat_message_server_pending}
mk close
tacky_store create F -path $vp
check "a store without the pending-sends index gains it on opening" \
    {[[F db] onecolumn {SELECT count(*) FROM sqlite_master
        WHERE type = 'index' AND name = 'chat_message_server_pending'}] == 1}
F destroy

# ---- a store from before the index of unread sends gains it in place ----------------

set vu [file join $dir v5-own-unread-index.db]
file delete -force $vu
tacky_store create F -path $vu
F destroy
sqlite3 mk $vu
mk eval {DROP INDEX IF EXISTS chat_message_own_unread}
mk close
tacky_store create F -path $vu
check "a store without the index of unread sends gains it on opening" \
    {[[F db] onecolumn {SELECT count(*) FROM sqlite_master
        WHERE type = 'index' AND name = 'chat_message_own_unread'}] == 1}
F destroy

# ---- omemo_left_out (issue 12): a store from before it gains it in place ----

set vl [file join $dir v5-omemo-left-out.db]
file delete -force $vl
tacky_store create F -path $vl
set fa [F account_id alice@example.com]
[F db] eval {INSERT INTO chat_message (account_id, chat_jid, timestamp, body, encryption)
             VALUES ($fa, 'room@x?join', 8, 'kept', 'omemo')}
F destroy
sqlite3 mk $vl
mk eval {ALTER TABLE chat_message DROP COLUMN omemo_left_out}
mk close
tacky_store create F -path $vl
check "a store from before omemo_left_out gains it on opening, its rows leaving out no one" \
    {[[F db] eval {SELECT body, omemo_left_out FROM chat_message WHERE chat_jid = 'room@x?join'}] eq {kept {}}}
F destroy

# ---- omemo_profiles: added after the version steps, whatever the file came from ----

# A v3 file from before omemo_profiles: the v3 -> v4 step, then the column.
set v3 [file join $dir v3-omemo-profiles.db]
file delete -force $v3
tacky_store create F -path $v3
set fa [F account_id alice@example.com]
[F db] eval {INSERT INTO chat_message (account_id, chat_jid, timestamp, body, encryption)
             VALUES ($fa, 'b@x', 8, 'kept', 'omemo')}
F destroy
sqlite3 mk $v3
mk eval $V3_SQL
mk close
tacky_store create F -path $v3
set fdb [F db]
check "a v3 store without omemo_profiles opens at v5 with it and the unreadable columns" \
    {[$fdb onecolumn {PRAGMA user_version}] == 5
     && [llength [$fdb eval {SELECT name FROM pragma_table_info('chat_message')
                             WHERE name IN ('omemo_profiles', 'unreadable', 'unreadable_run')}]] == 3}
check "  its rows as they were, their version unknown" \
    {[$fdb eval {SELECT body, encryption, omemo_profiles, unreadable FROM chat_message WHERE chat_jid = 'b@x'}] eq {kept omemo {} {}}}
F destroy

# A v3 file a test build of the indicator gave omemo_profiles in place: the
# step leaves the column and its values alone.
set v3 [file join $dir v3-with-omemo-profiles.db]
file delete -force $v3
tacky_store create F -path $v3
set fa [F account_id alice@example.com]
[F db] eval {INSERT INTO chat_message (account_id, chat_jid, timestamp, body, encryption)
             VALUES ($fa, 'b@x', 8, 'kept', 'omemo')}
F destroy
sqlite3 mk $v3
mk eval $V3_SQL
mk eval {ALTER TABLE chat_message ADD COLUMN omemo_profiles TEXT NOT NULL DEFAULT '';
         UPDATE chat_message SET omemo_profiles = 'v2 legacy' WHERE chat_jid = 'b@x'}
mk close
tacky_store create F -path $v3
set fdb [F db]
check "a v3 store that already has omemo_profiles opens at v5" \
    {[$fdb onecolumn {PRAGMA user_version}] == 5
     && [llength [$fdb eval {SELECT name FROM pragma_table_info('chat_message')
                             WHERE name IN ('omemo_profiles', 'unreadable', 'unreadable_run')}]] == 3}
check "  with its rows' versions kept" \
    {[$fdb eval {SELECT body, omemo_profiles, unreadable FROM chat_message WHERE chat_jid = 'b@x'}] eq {kept {v2 legacy} {}}}
F destroy

# A v4 file from a test build of the unreadable runs, without omemo_profiles:
# no step, the column in place.
set v4 [file join $dir v4-omemo-profiles.db]
file delete -force $v4
tacky_store create F -path $v4
set fa [F account_id alice@example.com]
[F db] eval {INSERT INTO chat_message (account_id, chat_jid, timestamp, encryption, unreadable, unreadable_run)
             VALUES ($fa, 'b@x', 8, 'omemo', 'run', 'not_for_us 2')}
F destroy
sqlite3 mk $v4
mk eval {ALTER TABLE chat_message DROP COLUMN omemo_profiles}
mk close
tacky_store create F -path $v4
set fdb [F db]
check "a v5 store without omemo_profiles gains it, still at v5" \
    {[$fdb onecolumn {PRAGMA user_version}] == 5
     && "omemo_profiles" in [$fdb eval {SELECT name FROM pragma_table_info('chat_message')}]}
check "  its run row as it was, without a version" \
    {[$fdb eval {SELECT unreadable, unreadable_run, omemo_profiles FROM chat_message WHERE chat_jid = 'b@x'}] eq {run {not_for_us 2} {}}}
F destroy
tacky_store create F -path $v4
check "  and opening it again changes nothing" \
    {[[F db] onecolumn {PRAGMA user_version}] == 5
     && [[F db] eval {SELECT count(*) FROM pragma_table_info('chat_message') WHERE name = 'omemo_profiles'}] == 1}
F destroy

# A store of 1.5-rc6: webxdc_update without `notify` and `notice`. It gains them and
# its index in place, no update of it still to be told; the older build's own
# write (which names its columns) still works beside them.
set xdc [file join $dir webxdc-notify.db]
file delete -force $xdc
tacky_store create F -path $xdc
set fa [F account_id alice@example.com]
F destroy
sqlite3 mk $xdc
mk eval {DROP INDEX webxdc_update_notify; ALTER TABLE webxdc_update DROP COLUMN notify; ALTER TABLE webxdc_update DROP COLUMN notice}
set xdcOld {INSERT INTO webxdc_update (account_id, chat_jid, instance, serial, timestamp, msg_id, sender,
    is_own, payload, info, document, summary, href) VALUES ($fa, 'b@x', 'app', $serial, 5, $serial, 'b@x', 0, '', '', '', '', '')}
set serial 1
mk eval $xdcOld
mk close
tacky_store create F -path $xdc
set fdb [F db]
set serial 2
$fdb eval $xdcOld
check "a store of before webxdc_update's notify and notice gains them and the index, still at v5, nothing to be told" \
    {[$fdb onecolumn {PRAGMA user_version}] == 5
     && [$fdb eval {SELECT serial, notify, notice FROM webxdc_update ORDER BY serial}] eq {1 {} {} 2 {} {}}
     && [$fdb exists {SELECT 1 FROM sqlite_master WHERE type = 'index' AND name = 'webxdc_update_notify'}]}
F destroy

# ---- v2 -> v3: the clock a correction's or reaction's time is on ------------------

set v2 [file join $dir v2.db]
file delete -force $v2
tacky_store create F -path $v2
set fa [F account_id alice@example.com]
[F db] eval {INSERT INTO chat_message (account_id, chat_jid, timestamp, body, edited_ts)
             VALUES ($fa, 'b@x', 9, 'kept', 7)}
[F db] eval {INSERT INTO message_reaction (account_id, chat_jid, target_id, sender_id, emojis, ts)
             VALUES ($fa, 'b@x', 's1', 'c@x', 'x', 5)}
F destroy
sqlite3 mk $v2
mk eval $V3_SQL
mk eval $V2_SQL
mk close
tacky_store create F -path $v2
set fdb [F db]
check "a v2 store opens at v5" {[$fdb onecolumn {PRAGMA user_version}] == 5}
check "  with the edit's clock and mark, empty on the rows it had" \
    {[$fdb eval {SELECT body, edited_ts, edited_clock, edited_after FROM chat_message WHERE chat_jid = 'b@x'}] eq {kept 7 {} 0}}
check "  and the reaction's" \
    {[$fdb eval {SELECT emojis, ts, clock, after_ts FROM message_reaction WHERE chat_jid = 'b@x'}] eq {x 5 {} 0}}
check "  and the chats' marks" {[$fdb onecolumn {SELECT count(*) FROM sqlite_master
    WHERE type = 'table' AND name = 'chat_archive_mark'}] == 1}
F destroy

# ---- v3 -> v4: the OMEMO messages this device cannot read --------------------------

set v3 [file join $dir v3.db]
file delete -force $v3
tacky_store create F -path $v3
set fa [F account_id alice@example.com]
[F db] eval {INSERT INTO chat_message (account_id, chat_jid, timestamp, body) VALUES ($fa, 'b@x', 10, 'kept')}
F destroy
sqlite3 mk $v3
mk eval $V3_SQL
mk close
tacky_store create F -path $v3
set fdb [F db]
check "a v3 store opens at v5" {[$fdb onecolumn {PRAGMA user_version}] == 5}
check "  with the unreadable columns, empty on the rows it had" \
    {[$fdb eval {SELECT body, unreadable, unreadable_run FROM chat_message WHERE chat_jid = 'b@x'}] eq {kept {} {}}}
check "  and the table of the messages a run counts" {[$fdb onecolumn {SELECT count(*) FROM sqlite_master
    WHERE type = 'table' AND name = 'chat_unreadable_msg'}] == 1}
F destroy

# ---- v4 -> v5: the earlier forms of a message ------------------------------------

set v4 [file join $dir v4.db]
file delete -force $v4
tacky_store create F -path $v4
set fa [F account_id alice@example.com]
[F db] eval {INSERT INTO chat_message (account_id, chat_jid, timestamp, body) VALUES ($fa, 'b@x', 11, 'kept')}
F destroy
sqlite3 mk $v4
mk eval {DROP TABLE message_revision; PRAGMA user_version = 4}
mk close
tacky_store create F -path $v4
set fdb [F db]
check "a v4 store opens at v5" {[$fdb onecolumn {PRAGMA user_version}] == 5}
check "  with the revision table, empty" {[$fdb onecolumn {SELECT count(*) FROM message_revision}] == 0}
check "  and its rows as they were" {[$fdb eval {SELECT body FROM chat_message WHERE chat_jid = 'b@x'}] eq {kept}}
F destroy

# ---- the schema reset: a store from before it is refused, named ---------------------

foreach {label version setup} {
    "a v12 store" 12 {CREATE TABLE accounts (id INTEGER PRIMARY KEY, bare_jid TEXT NOT NULL UNIQUE, created_at INTEGER NOT NULL) STRICT}
    "a v6 file without the marks" 6 {CREATE TABLE accounts (id INTEGER PRIMARY KEY) STRICT}
    "a first-alpha v1 store without the OTR tables" 1 {CREATE TABLE accounts (id INTEGER PRIMARY KEY) STRICT}
    "a v0 file with tables" 0 {CREATE TABLE something (id INTEGER PRIMARY KEY)}
} {
    set old [file join $dir old-$version.db]
    file delete -force $old
    sqlite3 mk $old
    mk eval $setup
    mk eval "PRAGMA user_version = $version"
    mk close
    set rc [catch {tacky_store create O -path $old} msg opts]
    check "$label is refused" {$rc == 1 && [lindex [dict get $opts -errorcode] 3] eq "SCHEMA"}
    check "  naming the file and the reset" {[string match "*$old*" $msg] && [string match "*predates the schema reset*" $msg]}
    check "  and the file is left as it was" {[info commands O] eq "" && [file exists $old]}
    sqlite3 mk $old
    check "  at its own version" {[mk onecolumn {PRAGMA user_version}] == $version}
    mk close
}

# ---- the release line that wrote the store (anotherim-js #162) ----------------------

set fresh [file join $dir line-fresh.db]
file delete -force $fresh
tacky_store create L -path $fresh
check "a new store is marked as the 1.3 line's" {[[L db] onecolumn {SELECT CAST(value AS TEXT) FROM app_state WHERE module = 'storage' AND key = 'store_line'}] eq "13"}
L destroy
# What 0.8.18 (1.2.26) left of a store 1.3.0-rc1 had written: 1.3's columns
# and indexes, no mark; and what 1.2.27 leaves of a 1.2 store, its mark 12.
# Both open here (going back to the 0.9 beta brings the chat list back) and
# are this line's from then on.
foreach {label sql} {
    "a 1.3 store 1.2.26 opened (no mark)" {DELETE FROM app_state WHERE module = 'storage' AND key = 'store_line'}
    "a 1.2 store marked by 1.2.27" {UPDATE app_state SET value = CAST('12' AS BLOB) WHERE module = 'storage' AND key = 'store_line'}
} {
    set back [file join $dir line-back.db]
    file delete -force $back $back-wal $back-shm
    tacky_store create B -path $back
    set ba [B account_id alice@example.com]
    [B db] eval {INSERT INTO chat_message (account_id, chat_jid, timestamp, body) VALUES ($ba, 'b@x', 11, 'kept')}
    B destroy
    sqlite3 mk $back
    mk eval $sql
    mk close
    tacky_store create B -path $back
    check "$label opens, its rows as they were" {[[B db] eval {SELECT body FROM chat_message}] eq {kept}}
    check "  and is marked as the 1.3 line's" {[[B db] onecolumn {SELECT CAST(value AS TEXT) FROM app_state WHERE module = 'storage' AND key = 'store_line'}] eq "13"}
    check "  with 1.3's unread index" {[string first transferred_from [[B db] onecolumn {SELECT sql FROM sqlite_master WHERE name = 'chat_message_unread'}]] >= 0}
    B destroy
}

foreach {label line sql} {
    "a store marked by a 1.4 line" 1.4 {
        UPDATE app_state SET value = CAST('14' AS BLOB) WHERE module = 'storage' AND key = 'store_line'}
    "a store at a later user_version" "schema v6" {PRAGMA user_version = 6}
} {
    set newer [file join $dir line-newer.db]
    file delete -force $newer $newer-wal $newer-shm
    tacky_store create N -path $newer
    set na [N account_id alice@example.com]
    [N db] eval {INSERT INTO chat_message (account_id, chat_jid, timestamp, body) VALUES ($na, 'b@x', 11, 'kept')}
    N destroy
    sqlite3 mk $newer
    mk eval $sql
    set before [mk eval {SELECT name, sql FROM sqlite_master ORDER BY name}]
    set beforeVer [mk onecolumn {PRAGMA user_version}]
    set beforeMark [mk eval {SELECT CAST(value AS TEXT) FROM app_state WHERE module = 'storage' AND key = 'store_line'}]
    mk close
    set rc [catch {tacky_store create N -path $newer} msg opts]
    check "$label is refused as NEWER" {$rc == 1 && [lindex [dict get $opts -errorcode] 3] eq "NEWER"}
    check "  saying a newer libtacky ($line) wrote it" \
        {[string match "*written by a newer libtacky ($line)*" $msg] && [string match "*$newer*" $msg]}
    sqlite3 mk $newer
    check "  and the file is left as it was" \
        {[info commands N] eq "" && [mk eval {SELECT name, sql FROM sqlite_master ORDER BY name}] eq $before
         && [mk onecolumn {PRAGMA user_version}] == $beforeVer
         && [mk eval {SELECT CAST(value AS TEXT) FROM app_state WHERE module = 'storage' AND key = 'store_line'}] eq $beforeMark
         && [mk eval {SELECT body FROM chat_message}] eq {kept}}
    mk close
}

# ---- keys: only with the codec ------------------------------------------------------

if {$hasCodec} {
    puts "-- sqlite3 has the codec: keyed stores"
    set enc [file join $dir enc.db]
    set dek [binary format H* [string repeat 0badcafe 8]]
    set other [binary format H* [string repeat deadbeef 8]]
    tacky_store create E -path $enc -rawkey $dek
    set ea [E account_id alice@example.com]
    E commit [list [::tacky::core::storage::op_module_put $ea m k $blob] [::tacky::core::storage::op_app_put s k v]]
    E destroy
    check "an encrypted file is not readable as plain SQLite" \
        {[catch {sqlite3 rd $enc; rd eval {SELECT count(*) FROM sqlite_master}} m] == 1 && [string match "*not a database*" $m]}
    catch {rd close}
    check "the wrong key is WRONG_KEY" {[failname {tacky_store create E2 -path $enc -rawkey $other}] eq "WRONG_KEY"}
    check "no key on an encrypted file is WRONG_KEY" {[failname {tacky_store create E2 -path $enc}] eq "WRONG_KEY"}
    check "a raw key of the wrong length is refused before the file is touched" \
        {[failname {tacky_store create E2 -path $enc -rawkey shortkey}] eq "OPEN"}
    check "the failed opens left no handle" {[info commands E2] eq ""}
    tacky_store create E -path $enc -rawkey $dek
    check "the right key opens it with its rows" {[E module_get $ea m k] eq $blob && [E app_get s k] eq "v"}
    # export: encrypted -> plaintext, plaintext -> encrypted under another key
    set plain [file join $dir dec.db]
    E export_to $plain
    tacky_store create P -path $plain
    check "export_to without a key decrypts the copy" {[P module_get $ea m k] eq $blob}
    set reenc [file join $dir reenc.db]
    P export_to $reenc -rawkey $other
    P destroy
    check "export_to -rawkey encrypts the copy under that key" \
        {[failname {tacky_store create R -path $reenc}] eq "WRONG_KEY"
         && [catch {tacky_store create R -path $reenc -rawkey $other}] == 0 && [R module_get $ea m k] eq $blob}
    R destroy
    E destroy
    # a passphrase-keyed legacy file
    set pw [file join $dir pw.db]
    tacky_store create W -path $pw -passphrase "right"
    W commit [list [::tacky::core::storage::op_app_put setting k v]]
    W destroy
    check "wrong passphrase is refused as WRONG_KEY" {[failname {tacky_store create W2 -path $pw -passphrase "wrong"}] eq "WRONG_KEY"}
    check "an unkeyed open of a passphrase file is WRONG_KEY" {[failname {tacky_store create W2 -path $pw}] eq "WRONG_KEY"}
    tacky_store create W -path $pw -passphrase "right"
    check "right passphrase still opens it" {[W app_get setting k] eq "v"}
    W destroy
    # A store 1.2.4's build wrote (SQLCipher 4.14.0, SQLite 3.51.3) under a
    # raw key: an account, a module blob, a setting and 200 more rows. The
    # package's SQLCipher moved to 4.20.0 in 1.2.5; every store written
    # before has to open, read, take a write and export as it did.
    set old [file join $dir store-1.2.4.db]
    file copy -force [file join [file dirname [info script]] fixtures store-1.2.4-rawkey.db] $old
    file attributes $old -permissions 0600
    check "1.2.4's store is refused under another key" {[failname {tacky_store create O -path $old -rawkey $other}] eq "WRONG_KEY"}
    tacky_store create O -path $old -rawkey $dek
    set oa [O account_find alice@example.com]
    check "1.2.4's store opens under its raw key, at schema v5, with its rows" \
        {$oa ne "" && [[O db] onecolumn {PRAGMA user_version}] == 5
         && [O module_get $oa m k] eq $blob && [O app_get s k] eq "v"
         && [O app_get row 199] eq [string repeat "row 199 " 20]}
    check "... every page's HMAC verifies and SQLite's own check passes" \
        {[[O db] eval {PRAGMA cipher_integrity_check}] eq "" && [[O db] eval {PRAGMA integrity_check}] eq "ok"}
    O commit [list [::tacky::core::storage::op_app_put s k2 v2]]
    set o2 [file join $dir store-1.2.4-pw.db]
    O export_to $o2 -passphrase "moved on"
    O destroy
    tacky_store create O -path $old -rawkey $dek
    check "... takes a write that reads back" {[O app_get s k2] eq "v2" && [O app_get s k] eq "v"}
    O destroy
    tacky_store create O -path $o2 -passphrase "moved on"
    check "... and exports (sqlcipher_export) to a copy under a passphrase that opens with every row" \
        {[O module_get $oa m k] eq $blob && [O app_get s k2] eq "v2" && [O app_get row 0] eq [string repeat "row 0 " 20]}
    O destroy
} else {
    puts "-- sqlite3 has no codec: keyed stores are refused, not written in the clear"
    set enc [file join $dir enc.db]
    check "a raw key is refused without the codec" {[failname {tacky_store create E -path $enc -rawkey [string repeat k 32]}] eq "OPEN"}
    check "and no handle is left" {[info commands E] eq ""}
    tacky_store create E -path $enc
    check "export_to -rawkey is refused without the codec" {[failname {E export_to [file join $dir e2.db] -rawkey [string repeat k 32]}] eq "OPEN"}
    check "and the target was not left behind" {![file exists [file join $dir e2.db]]}
    E destroy
}

# ---- what is deleted is gone from the file -----------------------------------

set scrub [file join $dir scrub.db]
tacky_store create Z -path $scrub
check "secure_delete is on" {[[Z db] onecolumn {PRAGMA secure_delete}] == 1}
# Large enough to spill onto overflow pages, which a delete hands to the
# free list as they are unless secure_delete zeroes them.
set marker [string repeat MARKERMARKERMARKER 600]
Z commit [list [::tacky::core::storage::op_app_put setting app_lock_pin $marker]]
Z commit [list [::tacky::core::storage::op_app_put setting app_lock_pin ""]]
Z destroy
proc filehas {path needle} {
    if {![file exists $path]} { return 0 }
    set f [open $path rb]; set data [read $f]; close $f
    expr {[string first $needle $data] >= 0}
}
check "an overwritten value is not left in the file" {![filehas $scrub MARKERMARKERMARKER]}
check "  nor in its write-ahead log" {![filehas $scrub-wal MARKERMARKERMARKER]}
tacky_store create Z -path $scrub
check "the log is truncated when the store opens" {![file exists $scrub-wal] || [file size $scrub-wal] == 0}
Z destroy

puts "\n[expr {$fails ? "FAILED $fails" : "all ok"}]"
file delete -force $dir
exit [expr {$fails > 0}]
