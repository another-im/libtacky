# The no-XMPP package of the two OpenPGP forms of XMPP clients, loaded the
# way a program without a client loads it: tacky::crypto and
# tacky::xmpp::chatmail::ox, no client, no session, no component, no store.
# Round trips with real keys (tacky::crypto::openpgp keygen):
#   - a XEP-0374 <signcrypt/> composed and opened (signer, <to/>, payload,
#     content, a stale time refused);
#   - a XEP-0027 body composed and parsed, Dino's .pgp file url, a file.
# Run either way:
#   dist/tackyd tests/tcl/test_ox_package.tcl   (tests/tackyd_program.tcl does)
#   tclsh9.0 tests/tcl/test_ox_package.tcl      (the checkout's tacky/ and _build/ext)
# Without OpenPGP in the build (WITH_OPENPGP=0) the crypto cases are skipped.
if {[catch {package require tacky::xmpp::chatmail::ox}]} {
    set root [file normalize [file join [file dirname [info script]] .. ..]]
    if {[info exists env(TACKY_EXT_DIR)] && $env(TACKY_EXT_DIR) ne ""} {
        lappend auto_path {*}[glob -nocomplain -type d [file join $env(TACKY_EXT_DIR) *]]
    }
    lappend auto_path [file join $root tacky] {*}[glob -nocomplain -type d [file join $root _build/ext *]]
}
package require tacky::crypto
package require tacky::xmpp::chatmail::ox

set fails 0
set passes 0
proc check {name cond} {
    if {[uplevel 1 [list expr $cond]]} {
        puts "ok   $name"
        incr ::passes
    } else {
        puts "FAIL $name"
        incr ::fails
    }
}
proc errcode {script} {
    if {![catch {uplevel 1 $script} msg opts]} { return "no error" }
    dict get $opts -errorcode
}

set OX ::tacky::xmpp::chatmail::ox

puts "-- loaded alone"
set loaded [package names]
check "no client, session, component or store package loaded" \
    {[lmap p {tacky::xmpp::client tacky::xmpp::session tacky::xmpp::component tacky::core::storage tacky::xmpp::directory} {
        expr {[catch {package present $p}] ? "" : $p}
    }] eq {{} {} {} {} {}}}

set now [clock seconds]

puts "-- XEP-0374 padding"
# A padding length drawn as 0 (a random byte of 0 or 201: 1 in 128) is no
# padding; it once asked tacky::crypto::random for 0 bytes, and the send
# failed.
rename ::tacky::crypto::random ::rfls_random
proc ::tacky::crypto::random {n} { if {$n == 1} { return \x00 }; ::rfls_random $n }
set e [catch {${OX}::Rpad} pad]
rename ::tacky::crypto::random {}
rename ::rfls_random ::tacky::crypto::random
check "a padding drawn as 0 bytes is empty" {!$e && $pad eq ""}
set bad 0
for {set i 0} {$i < 200} {incr i} {
    if {![regexp {^[A-Za-z0-9]{0,200}$} [${OX}::Rpad]]} { incr bad }
}
check "a padding is 0 to 200 letters" {$bad == 0}

set pgp [expr {[info commands ::tacky::crypto::openpgp] ne ""
    && ![catch {::tacky::crypto::openpgp available} a] && $a == 1}]
if {!$pgp} {
    puts "-- OpenPGP is not in this build: the crypto cases are skipped"
} else {
    set ann [::tacky::crypto::openpgp keygen Ann ann@example.net]
    set bob [::tacky::crypto::openpgp keygen Bob bob@example.org]
    set annPub [dict get $ann public]
    set annSec [dict get $ann secret]
    set bobPub [dict get $bob public]
    set bobSec [dict get $bob secret]

    set other [::tacky::crypto::openpgp keygen Carol carol@example.org]

    puts "-- XEP-0374"
    set el [$OX signcrypt {ann@example.net} [$OX payload "secret hi"] [list $annPub $bobPub] $bobSec]
    check "signcrypt is an <openpgp/> of base64" \
        {[dict get $el tag] eq "openpgp" && [dict get $el ns] eq "urn:xmpp:openpgp:0"}
    set r [$OX opencrypt $el $annSec [list $bobPub]]
    check "opencrypt: <to/>, the signer, the body" \
        {[dict get $r to] eq {ann@example.net} && [dict get $r signer] eq [string toupper [dict get $bob fpr]]
         && [dict get [$OX content [dict get $r payload]] text] eq "secret hi"}
    check "  with no key to verify, no signer" {[dict get [$OX opencrypt $el $annSec {}] signer] eq ""}
    check "  a stale time is refused" {[errcode {$OX opencrypt $el $annSec {} [expr {$now + 3 * 86400}]}] eq {OX STALE}}
    check "  not ours: {OX DECRYPT}" {[errcode {$OX opencrypt $el [dict get $other secret] {}}] eq {OX DECRYPT}}
    set u https://up.example.net/a/pic.jpg
    set r [$OX opencrypt [$OX signcrypt {ann@example.net} [$OX payload "" $u] [list $annPub] $bobSec] $annSec {}]
    check "a file: the url as body and oob, read as urls" \
        {[$OX content [dict get $r payload]] eq [list text "" urls [list $u]]}
    check "stamp and scantime agree" {[$OX scantime [$OX stamp $now]] == $now}

    puts "-- XEP-0027"
    set x [$OX legacy_encrypt "legacy hello" [list $annPub] $bobSec]
    check "legacy_encrypt: <x xmlns='jabber:x:encrypted'/> without armor lines" \
        {[dict get $x ns] eq "jabber:x:encrypted" && ![string match *BEGIN* [dict get $x body]]}
    check "legacy_decrypt reads the text" {[$OX legacy_decrypt $x $annSec] eq [list text "legacy hello" urls {}]}
    set x [$OX legacy_encrypt "https://up.example.net/b/doc.pdf.pgp" [list $annPub] $bobSec]
    check "  Dino's file is its url" \
        {[$OX legacy_decrypt $x $annSec] eq [list text "" urls https://up.example.net/b/doc.pdf.pgp]}
    check "  not ours: {OX DECRYPT}" {[errcode {$OX legacy_decrypt $x [dict get $other secret]}] eq {OX DECRYPT}}
    check "a file both ways" \
        {[$OX file_decrypt [$OX file_encrypt "\x00\x01bytes" [list $annPub] $bobSec] $annSec] eq "\x00\x01bytes"}
}

puts "$passes passed, $fails failed"
exit [expr {$fails > 0}]
