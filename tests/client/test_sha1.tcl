# tacky/xmpp/base/sha1.tcl: SHA-1 by tacky::crypto, the same digest tcllib's Tcl
# one gives, which stays behind it for a build without the extension.
package require tcltest
namespace import ::tcltest::*
package require tacky::xmpp::client

# $n bytes, the same for the same seed.
proc sha1_bytes {n seed} {
    expr {srand($seed)}
    set l {}
    for {set i 0} {$i < $n} {incr i} { lappend l [expr {int(rand() * 256)}] }
    binary format c* $l
}

test sha1-known-answers {the digests of FIPS 180: "", "abc" and the 448-bit message} -body {
    lmap t {"" abc abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq} { ::tacky::xmpp::sha1hex $t }
} -result {da39a3ee5e6b4b0d3255bfef95601890afd80709 a9993e364706816aba3e25717850c26c9cd0d89d 84983e441c3bd26ebaae4aa1f95129e5e54670f1}

test sha1-the-digest-of-urls-is-the-one-tcl-made {over 3,000 urls and paths, of ASCII, Cyrillic, accents and emoji, the hash a file is kept under is what tcllib's SHA-1 gives} -body {
    expr {srand(7)}
    set differ {}
    for {set i 0} {$i < 3000} {incr i} {
        set u [lindex {https://up.example/ aesgcm://h/ p2p: /home/me/ mxc://m/ -} [expr {$i % 6}]]
        set n [expr {int(rand() * 200)}]
        for {set k 0} {$k < $n} {incr k} {
            append u [format %c [expr {[lindex {32 192 1040 128512} [expr {int(rand() * 4)}]] + int(rand() * 60)}]]
        }
        if {[attachment_url_hash $u] ne [::sha1::sha1 -hex -- [encoding convertto utf-8 $u]]} { lappend differ $u }
    }
    set differ
} -result {}

test sha1-the-digest-of-pictures-is-the-one-tcl-made {the digest of random bytes of each length about a block's and a padding's edge, and of a picture's size, is what tcllib gives, raw and in hex} -body {
    set differ {}
    set lens {997 4096 20001 65537}
    for {set n 0} {$n <= 200} {incr n} { lappend lens $n }
    foreach n $lens {
        set b [sha1_bytes $n [expr {$n + 1}]]
        set want [::sha1::sha1 -bin -- $b]
        if {[::tacky::xmpp::sha1 $b] ne $want || [::tacky::xmpp::sha1hex $b] ne [binary encode hex $want]} {
            lappend differ $n
        }
    }
    set differ
} -result {}

test sha1-hex-is-text-to-the-store {the hex digest binds as TEXT: a key of the store is found by it} -setup {
    sqlite3 sha1_db :memory:
} -cleanup { sha1_db close } -body {
    sha1_db eval {CREATE TABLE t (k TEXT) STRICT}
    set k [::tacky::xmpp::sha1hex abc]
    sha1_db eval {INSERT INTO t VALUES ('a9993e364706816aba3e25717850c26c9cd0d89d')}
    sha1_db eval {SELECT typeof($k), count(*) FROM t WHERE k = $k}
} -result {text 1}

test sha1-without-the-extension-the-tcl-one-answers {a build whose tacky::crypto does not compute it gets tcllib's digest} -setup {
    set was $::tacky::xmpp::Sha1Native
    set ::tacky::xmpp::Sha1Native ""
    rename ::tacky::crypto::digest ::sha1_kept
    proc ::tacky::crypto::digest args { error "unknown hash function" }
} -cleanup {
    rename ::tacky::crypto::digest {}
    rename ::sha1_kept ::tacky::crypto::digest
    set ::tacky::xmpp::Sha1Native $was
} -body {
    list [::tacky::xmpp::sha1hex abc] $::tacky::xmpp::Sha1Native [::tacky::bob::cid abc]
} -result {a9993e364706816aba3e25717850c26c9cd0d89d 0 sha1+a9993e364706816aba3e25717850c26c9cd0d89d@bob.xmpp.org}

cleanupTests
