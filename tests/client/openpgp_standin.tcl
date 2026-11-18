# A test-only stand-in for the ensemble tacky::crypto::openpgp (lane LT1's
# binding over rPGP: round-notes/dg/LT1.md has its API), so modules/ox.tcl
# and modules/chatmail.tcl run their suites before that binding is merged.
# Installed only when tacky::crypto has no `openpgp` command (or
# TACKY_OPENPGP_STANDIN=1 asks for it); with the real one it installs
# nothing, and the suites run on that.
#
# Not OpenPGP: a key is "TPGP" + 1 byte kind (P public, S secret) + 20
# random bytes (the key id) + the user id; the fingerprint is the upper-case
# hex of the id; a message is "TPGM" + a dict (recipients' ids, the signer's
# id, the plaintext) written as a Tcl list -- nothing is secret. What it
# keeps of the real thing: the commands, their argument orders, result
# shapes and errorcodes {TACKY OPENPGP <NAME>}; a message opens only with a
# secret key it was encrypted to; a signature names its signer's fingerprint
# and is valid only against that signer's public key in -verify;
# secret_encrypt needs the same passphrase back.
#
#   keygen NAME ADDR -> {secret S public P fpr F}
#   fingerprint PUBLIC|SECRET -> F
#   public SECRET -> P   (the real binding derives it with info; here too)
#   armor BYTES / dearmor TEXT
#   encrypt PLAIN -to {P ...} -sign S ?-compress 0|1? ?-format auto|v1|v2? -> MESSAGE
#   decrypt MESSAGE -key S ?-verify {P ...}? ?-max BYTES? -> {plain B signed_by F valid 0|1 skipped {I ...}}
#       (signed_by "" unless the signature verified)
#   sign DATA -key S -> SIG ; verify DATA SIG P -> 0|1
#   secret_encrypt S PASS -> BLOB ; secret_decrypt BLOB PASS -> S
#   info P -> {fpr F userids {U} created 0 algo ed25519 subkeys {cv25519}}
package provide tacky::openpgpstandin 0.1
package require tacky::crypto

namespace eval ::tacky::crypto::openpgp_standin {
    variable installed 0
    # 1: decrypt answers as the binding did before LT1's d21caa9f, signed_by
    # the issuer a signature claims even when it does not verify (valid 0):
    # what a suite sets to show the Tcl side never trusts signed_by alone.
    variable OldContract 0
}

proc ::tacky::crypto::openpgp_standin::Fail {name text} {
    return -code error -errorcode [list TACKY OPENPGP $name] $text
}

proc ::tacky::crypto::openpgp_standin::Key {bytes} {
    if {[string range $bytes 0 3] ne "TPGP" || [string length $bytes] < 25} {
        Fail KEY "not an OpenPGP key"
    }
    dict create kind [string index $bytes 4] id [string range $bytes 5 24] uid [string range $bytes 25 end]
}

proc ::tacky::crypto::openpgp_standin::Hex {id} { string toupper [binary encode hex $id] }

proc ::tacky::crypto::openpgp_standin::cmd {sub args} {
    switch -- $sub {
        keygen {
            lassign $args name addr
            set id [::tacky::crypto::random 20]
            set uid [encoding convertto utf-8 "$name <$addr>"]
            return [dict create secret "TPGPS$id$uid" public "TPGPP$id$uid" fpr [Hex $id]]
        }
        fingerprint {
            return [Hex [dict get [Key [lindex $args 0]] id]]
        }
        public {
            set k [Key [lindex $args 0]]
            return "TPGPP[dict get $k id][dict get $k uid]"
        }
        armor {
            set b [lindex $args 0]
            set kind [expr {[string index $b 4] eq "S" ? "PRIVATE KEY BLOCK" : [string index $b 3] eq "M" ? "MESSAGE" : "PUBLIC KEY BLOCK"}]
            return "-----BEGIN PGP $kind-----\n\n[binary encode base64 -maxlen 64 $b]\n-----END PGP $kind-----\n"
        }
        dearmor {
            set t [lindex $args 0]
            if {![regexp {\n\n(.*?)\n-----END} $t -> b64]} { Fail ARMOR "not ASCII armor" }
            return [binary decode base64 [string map {"\n" ""} $b64]]
        }
        encrypt {
            set plain [lindex $args 0]
            set o [dict merge {-to {} -sign "" -compress 1 -claim "" -format auto} [lrange $args 1 end]]
            if {[dict get $o -format] ni {auto v1 v2}} { Fail ARG "bad format" }
            if {![llength [dict get $o -to]]} { Fail ARG "no recipient" }
            set rcpts [lmap p [dict get $o -to] { dict get [Key $p] id }]
            set signer ""
            if {[dict get $o -sign] ne ""} {
                set s [Key [dict get $o -sign]]
                if {[dict get $s kind] ne "S"} { Fail KEY "-sign needs a secret key" }
                set signer [dict get $s id]
            }
            # -claim FPR (the stand-in's alone): a signature that does not
            # verify but whose issuer subpacket names FPR.
            if {[dict get $o -claim] ne ""} { set signer "claim:[string toupper [dict get $o -claim]]" }
            return "TPGM[list $rcpts $signer $plain]"
        }
        decrypt {
            set msg [lindex $args 0]
            set o [dict merge {-key "" -verify {} -max 67108864} [lrange $args 1 end]]
            if {[string range $msg 0 3] ne "TPGM" || [catch {lassign [string range $msg 4 end] rcpts signer plain}]
                    || [catch {llength [string range $msg 4 end]} n] || $n != 3} {
                Fail MESSAGE "not an OpenPGP message"
            }
            set k [Key [dict get $o -key]]
            if {[dict get $k kind] ne "S"} { Fail KEY "-key needs a secret key" }
            if {[dict get $k id] ni $rcpts} { Fail DECRYPT "no key to open the message" }
            if {[string length $plain] > [dict get $o -max]} { Fail MESSAGE "the plaintext is over -max" }
            # LT1's contract (d21caa9f): signed_by only for a signature that
            # verified, valid 1 exactly then; skipped the -verify keys that
            # do not parse.
            set valid 0
            set skipped {}
            if {[string match claim:* $signer]} {
                set claimed [string range $signer 6 end]
                return [dict create plain $plain valid 0 skipped {} \
                    signed_by [expr {$::tacky::crypto::openpgp_standin::OldContract ? $claimed : ""}]]
            }
            set i -1
            foreach p [dict get $o -verify] {
                incr i
                if {[catch {Key $p} pk]} { lappend skipped $i; continue }
                if {[dict get $pk id] eq $signer && $signer ne ""} { set valid 1 }
            }
            return [dict create plain $plain signed_by [expr {$valid ? [Hex $signer] : ""}] valid $valid skipped $skipped]
        }
        sign {
            set k [Key [dict get [lrange $args 1 end] -key]]
            return "TPGS[dict get $k id][::tacky::crypto::digest sha-256 [lindex $args 0]]"
        }
        verify {
            lassign $args data sig pub
            set k [Key $pub]
            expr {$sig eq "TPGS[dict get $k id][::tacky::crypto::digest sha-256 $data]"}
        }
        secret_encrypt {
            lassign $args sec pass
            Key $sec
            return "TPGB[binary encode hex [::tacky::crypto::digest sha-256 [encoding convertto utf-8 $pass]]]$sec"
        }
        secret_decrypt {
            lassign $args blob pass
            if {[string range $blob 0 3] ne "TPGB"} { Fail MESSAGE "not a key backup" }
            set h [binary encode hex [::tacky::crypto::digest sha-256 [encoding convertto utf-8 $pass]]]
            if {[string range $blob 4 67] ne $h} { Fail DECRYPT "wrong passphrase" }
            return [string range $blob 68 end]
        }
        info {
            set k [Key [lindex $args 0]]
            return [dict create fpr [Hex [dict get $k id]] userids [list [encoding convertfrom utf-8 [dict get $k uid]]] \
                created 0 algo ed25519 subkeys {cv25519}]
        }
        default { Fail ARG "unknown subcommand $sub" }
    }
}

if {[info commands ::tacky::crypto::openpgp] eq ""
        || ([info exists ::env(TACKY_OPENPGP_STANDIN)] && $::env(TACKY_OPENPGP_STANDIN) eq "1")} {
    catch {rename ::tacky::crypto::openpgp ""}
    proc ::tacky::crypto::openpgp {sub args} { ::tacky::crypto::openpgp_standin::cmd $sub {*}$args }
    set ::tacky::crypto::openpgp_standin::installed 1
}
