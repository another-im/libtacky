# The sqlite3 package (SQLCipher over tacky-crypto, built into
# _build/ext/sqlite3/ by deps.mk's `sqlite3`) under the machine's tclsh. Plain
# asserts, the shape of the other extension suites. In ext/sqlite3/tests
# until 2026-10-07; the store's package suites live with the core's since.
# Usage: tclsh9.0 test_sqlite3.tcl ?-allow-skip? /path/to/_build/ext/sqlite3 ?/path/to/sqlcipher-src?
# The SQLCipher tree (deps.mk passes SQLCIPHER_SRC, the tarball it fetches
# and unpacks under _build/sqlcipher/) holds the reference databases the
# known-answer section opens. Without it that section fails the suite: those
# databases are the only proof that a file stock SQLCipher wrote opens here,
# and a gate that forgot the argument used to pass with one line of output
# (review of tacky-crypto and tacky-keyring, 2026-10-07, S7). -allow-skip
# makes it a skip instead, counted in the summary line.
set allowSkip [expr {"-allow-skip" in $argv}]
set argv [lsearch -all -inline -not -exact $argv -allow-skip]
lappend auto_path [lindex $argv 0]
set sqlcipherSrc [lindex $argv 1]

set fails 0
set passes 0
set skips 0
proc check {name cond} {
    if {[uplevel 1 [list expr $cond]]} { puts "ok   $name"; incr ::passes } else { puts "FAIL $name"; incr ::fails }
}
proc fresh {path} {
    foreach f [list $path $path-wal $path-shm $path-journal] { file delete -force $f }
}
# A 32-byte key as `PRAGMA key` takes it raw: x'<64 hex>' (tacky/core/storage.tcl).
proc rawkey {hex} { return "x'$hex'" }
set key1 [rawkey [string repeat ab 32]]
set key2 [rawkey [string repeat cd 32]]
set dir [file join [pwd] .sqlite3-test-[pid]]
file mkdir $dir
set db1 [file join $dir store.db]

# ---- the package and the codec ------------------------------------------
set ver [package require sqlite3]
check "package version is SQLite's (3.x)" {[regexp {^3\.\d+\.\d+$} $ver]}
check "the load exports the package's command" {[llength [info commands sqlite3]] == 1}

sqlite3 db :memory:
set cv [db eval {PRAGMA cipher_version}]
check "PRAGMA cipher_version names SQLCipher 4.20.0" {[string match {4.20.0 *} [lindex $cv 0]]}
check "an in-memory database works" {[db eval {SELECT 1+1}] == 2}
check "the compile carries FTS5" {[db eval {SELECT count(*) FROM pragma_compile_options WHERE compile_options = 'ENABLE_FTS5'}] == 1}
check "the compile carries THREADSAFE=1" {[db eval {SELECT count(*) FROM pragma_compile_options WHERE compile_options = 'THREADSAFE=1'}] == 1}
check "the compile carries TEMP_STORE=2" {[db eval {SELECT count(*) FROM pragma_compile_options WHERE compile_options = 'TEMP_STORE=2'}] == 1}
# SQLITE_DQS=0: a double-quoted identifier is not a string literal.
check "double-quoted strings are refused (DQS=0)" {[catch {db eval {SELECT "not a column"}} e] && [string match {no such column*} $e]}
db close
# The key was compiled out of the Tcl layer (SQLITE_OMIT_CODEC_FROM_TCL): the
# `-key` option and the `rekey` method are inert, and the pragmas below are
# the interface. A file "keyed" through them stays plain SQLite.
set inert [file join $dir inert.db]
fresh $inert
sqlite3 db $inert -key abc
db eval {CREATE TABLE i(a); INSERT INTO i VALUES(1)}
db rekey def
db close
sqlite3 db $inert
check "the Tcl-level -key and rekey are inert (the pragmas key)" {[db eval {SELECT a FROM i}] == 1}
db close

# ---- a keyed file: written, refused under the wrong key, read back --------
fresh $db1
sqlite3 db $db1
db eval "PRAGMA key = \"$key1\""
check "the provider is ours" {[db eval {PRAGMA cipher_provider}] eq "tacky-crypto"}
check "the provider reports tacky-crypto's version" {[string match {tacky-crypto *} [lindex [db eval {PRAGMA cipher_provider_version}] 0]]}
check "journal_mode=WAL takes on a keyed file" {[db eval {PRAGMA journal_mode=WAL}] eq "wal"}
db eval {PRAGMA foreign_keys = ON; PRAGMA synchronous = FULL}
db eval {CREATE TABLE t(id INTEGER PRIMARY KEY, body TEXT)}
db eval {INSERT INTO t(body) VALUES('the quick brown fox'), ('lazy dog')}
db eval {CREATE VIRTUAL TABLE t_fts USING fts5(body, content='t', content_rowid='id')}
db eval {INSERT INTO t_fts(rowid, body) SELECT id, body FROM t}
check "FTS5 matches" {[db eval {SELECT rowid FROM t_fts WHERE t_fts MATCH 'fox'}] == 1}
check "a transaction commits" {[db transaction { db eval {INSERT INTO t(body) VALUES('third')} }; db eval {SELECT count(*) FROM t}] == 3}
db close
check "the file is on disk" {[file size $db1] > 0}
set head [open $db1 rb]; set magic [read $head 16]; close $head
check "the file does not start with SQLite's plaintext header" {$magic ne "SQLite format 3\0"}

sqlite3 db $db1
db eval "PRAGMA key = \"$key2\""
set rc [catch {db eval {SELECT count(*) FROM sqlite_master}} e]
check "the wrong key fails on sqlite_master" {$rc == 1}
check "... with 'file is not a database'" {[string match {*file is not a database*} $e]}
db close

sqlite3 db $db1
set rc [catch {db eval {SELECT count(*) FROM sqlite_master}} e]
check "no key fails the same way" {$rc == 1 && [string match {*file is not a database*} $e]}
db close

sqlite3 db $db1
db eval "PRAGMA key = \"$key1\""
check "the right key reads the rows back" {[db eval {SELECT body FROM t ORDER BY id}] eq {{the quick brown fox} {lazy dog} third}}
check "the right key reads the FTS index back" {[db eval {SELECT rowid FROM t_fts WHERE t_fts MATCH 'dog'}] == 2}
check "WAL persisted on the file" {[db eval {PRAGMA journal_mode}] eq "wal"}

# ---- PRAGMA rekey: the copy's rekey the export path uses (tacky/core/storage.tcl)
db eval "PRAGMA rekey = \"$key2\""
db close
sqlite3 db $db1
db eval "PRAGMA key = \"$key1\""
check "the old key is refused after rekey" {[catch {db eval {SELECT count(*) FROM sqlite_master}} e] && [string match {*file is not a database*} $e]}
db close
sqlite3 db $db1
db eval "PRAGMA key = \"$key2\""
check "the new key reads after rekey" {[db eval {SELECT count(*) FROM t}] == 3}

# ---- VACUUM INTO makes a copy under the same key
set db2 [file join $dir copy.db]
fresh $db2
db eval "VACUUM INTO '$db2'"
db close
sqlite3 db $db2
db eval "PRAGMA key = \"$key2\""
check "VACUUM INTO's copy opens under the source's key" {[db eval {SELECT count(*) FROM t}] == 3}
db close

# ---- a plaintext file stays plaintext, and the key is per connection
set db3 [file join $dir plain.db]
fresh $db3
sqlite3 db $db3
db eval {CREATE TABLE p(a); INSERT INTO p VALUES(7)}
db close
set head [open $db3 rb]; set magic [read $head 16]; close $head
check "an unkeyed file is plain SQLite" {$magic eq "SQLite format 3\0"}
sqlite3 db $db3
check "a plain file reads without a key" {[db eval {SELECT a FROM p}] == 7}
db close

# ---- the busy timeout and two connections on one file
sqlite3 a $db3
sqlite3 b $db3
a timeout 100
b timeout 100
a eval {BEGIN IMMEDIATE; INSERT INTO p VALUES(8)}
check "a second writer waits and fails busy" {[catch {b eval {BEGIN IMMEDIATE}} e] && [string match {*locked*} $e]}
a eval {COMMIT}
check "after the commit the second writer proceeds" {[b eval {SELECT count(*) FROM p}] == 2}
a close
b close

# ---- the provider's own entry points, through the pragmas that reach them
sqlite3 db $db3
db eval "PRAGMA key = \"$key1\""
check "PRAGMA cipher names the provider's cipher (get_cipher)" {[db eval {PRAGMA cipher}] eq "AES-256-CBC"}
check "PRAGMA cipher_fips_status is 0 (fips_status)" {[db eval {PRAGMA cipher_fips_status}] eq "0"}
# The pragma answers the provider's return code: 0 is SQLITE_OK.
check "PRAGMA cipher_add_random takes a hex blob (add_random)" \
    {[db eval "PRAGMA cipher_add_random = \"x'[string repeat 5a 32]'\""] eq "0"}
check "... and refuses anything else before the provider sees it" \
    {[db eval {PRAGMA cipher_add_random = 'not hex'}] eq "1"}
check "the defaults are SQLCipher 4's: HMAC-SHA512 and PBKDF2-HMAC-SHA512" \
    {[db eval {PRAGMA cipher_hmac_algorithm}] eq "HMAC_SHA512" && [db eval {PRAGMA cipher_kdf_algorithm}] eq "PBKDF2_HMAC_SHA512"}
db close

# ---- the other two digests, and page sizes, on files this provider writes
# Each is written, read back under the same settings, and refused under
# SQLCipher 4's defaults: the settings reach the file, not just the pragma.
# A passphrase, not a raw key, so the KDF runs with the digest named. (Not
# 512: SQLite turns a 512-byte page with more than 32 reserved bytes into
# 1024 (btree.c, sqlite3BtreeSetPageSize) while SQLCipher's codec stays at
# 512, and the file it writes reads back as malformed, HMAC or not. That is
# SQLCipher's and SQLite's, not the provider's, which only ever sees the
# lengths the codec hands it; the store keeps 4096.)
set n 0
foreach {hmac kdf page} {
    HMAC_SHA1   PBKDF2_HMAC_SHA1   1024
    HMAC_SHA256 PBKDF2_HMAC_SHA256 8192
    HMAC_SHA512 PBKDF2_HMAC_SHA512 65536
    HMAC_SHA256 PBKDF2_HMAC_SHA1   2048
} {
    set f [file join $dir digest-[incr n].db]
    fresh $f
    set settings "PRAGMA key = 'pass-$n'; PRAGMA cipher_page_size = $page; PRAGMA kdf_iter = 1000;
                  PRAGMA cipher_hmac_algorithm = $hmac; PRAGMA cipher_kdf_algorithm = $kdf;"
    sqlite3 db $f
    db eval $settings
    db eval {CREATE TABLE d(x); INSERT INTO d VALUES(randomblob(3000)), (randomblob(70000)), ('tail')}
    set want [db eval {SELECT hex(x) FROM d}]
    db close
    check "$hmac/$kdf at $page bytes: the file is whole pages of $page" \
        {[file size $f] > $page && [file size $f] % $page == 0}
    sqlite3 db $f
    db eval $settings
    check "$hmac/$kdf at $page bytes reads back" {[db eval {SELECT hex(x) FROM d}] eq $want}
    check "$hmac/$kdf at $page bytes passes cipher_integrity_check" {[db eval {PRAGMA cipher_integrity_check}] eq ""}
    db close
    sqlite3 db $f
    db eval "PRAGMA key = 'pass-$n'"
    check "$hmac/$kdf at $page bytes is refused under the defaults" \
        {[catch {db eval {SELECT count(*) FROM d}} e] && [string match {*file is not a database*} $e]}
    db close
}

# ---- a raw key with its salt: the salt is the file's first 16 bytes
set salt [string repeat 0f1e2d3c 4]
set f [file join $dir salted.db]
fresh $f
sqlite3 db $f
db eval "PRAGMA key = \"x'[string repeat ab 32]$salt'\""
db eval {CREATE TABLE s(a); INSERT INTO s VALUES(42)}
db close
set h [open $f rb]; binary scan [read $h 16] H* head; close $h
check "a raw key's explicit salt heads the file" {$head eq $salt}
sqlite3 db $f
db eval "PRAGMA key = \"x'[string repeat ab 32]$salt'\""
check "the raw key with its salt reads back" {[db eval {SELECT a FROM s}] == 42}
db close
sqlite3 db $f
db eval "PRAGMA key = \"$key1\""
check "the raw key alone reads back too (the salt comes from the file)" {[db eval {SELECT a FROM s}] == 42}
db close

# ---- files the LibreSSL provider wrote ------------------------------------
# fixtures/*.db were written once by sqlcipher_libressl.c, the provider
# before this one (develop at e42b238d, LibreSSL 4.3.2), forty rows each:
# passphrase.db under SQLCipher 4's defaults (PBKDF2-HMAC-SHA512 of 256,000
# rounds, HMAC-SHA512, 4096-byte pages), rawkey-sha256.db under a raw key
# with HMAC-SHA256 and 1024-byte pages. Every store written before the move
# has to open the same way.
proc fixture {name} {
    set f [file join $::dir $name]
    file copy -force [file join [file dirname [info script]] fixtures $name] $f
    return $f
}
proc rows {db} { $db eval {SELECT count(*), sum(length(b)), max(body) FROM t} }
sqlite3 db [fixture passphrase.db]
db eval {PRAGMA key = 'written by libressl'}
check "LibreSSL's passphrase file opens: 40 rows, as written" {[rows db] eq {40 5740 {row 9}}}
check "... every page's HMAC-SHA512 verifies" {[db eval {PRAGMA cipher_integrity_check}] eq ""}
check "... and SQLite's own check passes" {[db eval {PRAGMA integrity_check}] eq "ok"}
db eval {INSERT INTO t(body, b) VALUES('row 41', zeroblob(1))}
db close
sqlite3 db [file join $dir passphrase.db]
db eval {PRAGMA key = 'written by libressl'}
check "... and takes a write that reads back" {[rows db] eq {41 5741 {row 9}}}
db close
sqlite3 db [fixture passphrase.db]
db eval {PRAGMA key = 'written by tacky'}
check "... and refuses another passphrase" \
    {[catch {db eval {SELECT count(*) FROM t}} e] && [string match {*file is not a database*} $e]}
db close
sqlite3 db [fixture rawkey-sha256.db]
db eval "PRAGMA key = \"x'[string repeat 5c 32]'\"; PRAGMA cipher_page_size = 1024;
         PRAGMA cipher_hmac_algorithm = HMAC_SHA256; PRAGMA cipher_kdf_algorithm = PBKDF2_HMAC_SHA256"
check "LibreSSL's raw-key file opens under HMAC-SHA256: 40 rows" {[rows db] eq {40 5740 {row 9}}}
check "... every page's HMAC-SHA256 verifies" {[db eval {PRAGMA cipher_integrity_check}] eq ""}
db close

# ---- known answers: SQLCipher's reference databases -----------------------
# SQLCipher ships databases its reference provider (OpenSSL) wrote, one per
# major format (sqlcipher-resources/), and its sqlcipher-compatibility.test
# opens each with its release's settings and counts the rows; the counts
# below are that test's. For this provider they are known answers: PBKDF2
# (SHA-512, SHA-1), HMAC (SHA-512, SHA-1, none) and AES-256-CBC have to
# agree with OpenSSL's byte for byte, or page 1 is "not a database".
set res [file join $sqlcipherSrc sqlcipher-resources]
if {$sqlcipherSrc eq "" || ![file isdirectory $res]} {
    set why [expr {$sqlcipherSrc eq "" ? "no SQLCipher tree given (argument 2)" : "no sqlcipher-resources/ under $sqlcipherSrc"}]
    if {$allowSkip} {
        puts "SKIP the reference databases: $why (-allow-skip)"
        incr skips
    } else {
        puts "FAIL the reference databases: $why; -allow-skip runs the suite without them"
        incr fails
    }
} else {
    # Copies: cipher_migrate rewrites its file, and the tarball stays as fetched.
    proc ref {name} {
        set f [file join $::dir $name]
        file copy -force [file join $::res $name] $f
        return $f
    }
    sqlite3 db [ref sqlcipher-4.0-testkey.db]
    db eval {PRAGMA key = 'testkey'}
    check "4.0 reference: integrity ok and 78536 rows (PBKDF2/HMAC-SHA512)" \
        {[db eval {PRAGMA integrity_check; SELECT count(*) FROM t1}] eq {ok 78536}}
    check "4.0 reference: every page's HMAC verifies" {[db eval {PRAGMA cipher_integrity_check}] eq ""}
    db close
    sqlite3 db [ref sqlcipher-4.0-testkey.db]
    db eval {PRAGMA key = 'testkey2'}
    check "4.0 reference: a wrong passphrase is refused" \
        {[catch {db eval {SELECT count(*) FROM t1}} e] && [string match {*file is not a database*} $e]}
    db close

    set v3 {PRAGMA key = 'testkey'; PRAGMA cipher_page_size = 1024; PRAGMA kdf_iter = 64000;
            PRAGMA cipher_hmac_algorithm = HMAC_SHA1; PRAGMA cipher_kdf_algorithm = PBKDF2_HMAC_SHA1;}
    sqlite3 db [ref sqlcipher-3.0-testkey.db]
    db eval $v3
    check "3.0 reference: 78536 rows under 3.x settings (PBKDF2/HMAC-SHA1)" \
        {[db eval {SELECT count(*) FROM t1; SELECT DISTINCT * FROM t1}] eq {78536 1 1 one one 1 2 one two}}
    db close
    sqlite3 db [ref sqlcipher-3.0-testkey.db]
    db eval {PRAGMA key = 'testkey'; PRAGMA cipher_compatibility = 3}
    check "3.0 reference: cipher_compatibility = 3 is the same settings" {[db eval {SELECT count(*) FROM t1}] == 78536}
    db close
    sqlite3 db [ref sqlcipher-3.0-testkey.db]
    db eval {PRAGMA key = 'testkey'}
    check "3.0 reference: refused under 4.x defaults" \
        {[catch {db eval {SELECT count(*) FROM t1}} e] && [string match {*file is not a database*} $e]}
    db close

    sqlite3 db [ref sqlcipher-2.0-le-testkey.db]
    db eval {PRAGMA key = 'testkey'; PRAGMA kdf_iter = 4000; PRAGMA cipher_page_size = 1024;
             PRAGMA cipher_hmac_algorithm = HMAC_SHA1; PRAGMA cipher_kdf_algorithm = PBKDF2_HMAC_SHA1}
    check "2.0 reference: 78536 rows (4000 iterations)" {[db eval {SELECT count(*) FROM t1}] == 78536}
    db close

    sqlite3 db [ref sqlcipher-1.1.8-testkey.db]
    db eval {PRAGMA key = 'testkey'; PRAGMA cipher_use_hmac = OFF; PRAGMA kdf_iter = 4000;
             PRAGMA cipher_page_size = 1024; PRAGMA cipher_kdf_algorithm = PBKDF2_HMAC_SHA1}
    check "1.1.8 reference: 75709 rows with no HMAC at all" \
        {[db eval {SELECT count(*) FROM t1; SELECT DISTINCT * FROM t1}] eq {75709 1 1 one one 1 2 one two 1 2}}
    db close

    # cipher_migrate: a 3.x file rewritten in 4.x's format, which reads under
    # the defaults afterwards (SQLCipher's own migrate test, with the rows).
    set m [ref sqlcipher-3.0-testkey.db]
    sqlite3 db $m
    db eval {PRAGMA key = 'testkey'}
    check "cipher_migrate moves the 3.0 reference to 4.x (0 is success)" {[db eval {PRAGMA cipher_migrate}] eq "0"}
    db close
    sqlite3 db $m
    db eval {PRAGMA key = 'testkey'}
    check "... and it reads under the defaults afterwards" {[db eval {SELECT count(*) FROM t1}] == 78536}
    check "... with every page's HMAC-SHA512 in place" {[db eval {PRAGMA cipher_integrity_check}] eq ""}
    db close
}

# The suite itself, run again without the tree: it must fail rather than
# skip, and with -allow-skip pass with the skip counted. Only from a run
# that has the tree, so the children do not recurse.
if {$sqlcipherSrc ne ""} {
    set me [info script]
    set rc [catch {exec [info nameofexecutable] $me [lindex $argv 0] 2>@1} out]
    check "without the SQLCipher tree the suite fails, naming the section" \
        {$rc == 1 && [string match "*FAIL the reference databases: no SQLCipher tree given*" $out]}
    set rc [catch {exec [info nameofexecutable] $me -allow-skip [lindex $argv 0] 2>@1} out]
    check "... and with -allow-skip passes, the skip counted" \
        {$rc == 0 && [regexp {sqlite3: \d+ passed, 0 failed, 1 skipped} $out]}
}

file delete -force $dir
puts "sqlite3: $passes passed, $fails failed, $skips skipped"
exit [expr {$fails > 0}]
