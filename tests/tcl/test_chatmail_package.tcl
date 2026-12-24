# The no-XMPP package a Delta Chat gateway runs on, loaded the
# way such a program loads it: tacky::crypto and tacky::xmpp::chatmail
# (tacky::openpgp once it decrypts), no client, no session, no component, no
# store. Round trips with real keys (tacky::openpgp keygen):
#   - a chatmail message composed by bob, encrypted to ann and bob and
#     signed, opened by `chatmail decrypt` with the Autocrypt peer state ann
#     keeps for bob (a plain dict): the first mail signed by its own
#     Autocrypt key (not authorized), the next by the key held (authorized),
#     a forged inner From unsigned; the peer state's update/key/recommend;
#   - a SecureJoin code and a step mail's headers read back; a group id.
# Run either way:
#   dist/tackyd tests/tcl/test_chatmail_package.tcl   (tests/tackyd_program.tcl does)
#   tclsh9.0 tests/tcl/test_chatmail_package.tcl      (the checkout's tacky/ and _build/ext)
# Without OpenPGP in the build (WITH_OPENPGP=0) the crypto cases are skipped.
if {[catch {package require tacky::xmpp::chatmail}]} {
    set root [file normalize [file join [file dirname [info script]] .. ..]]
    if {[info exists env(TACKY_EXT_DIR)] && $env(TACKY_EXT_DIR) ne ""} {
        lappend auto_path {*}[glob -nocomplain -type d [file join $env(TACKY_EXT_DIR) *]]
    }
    lappend auto_path [file join $root tacky] {*}[glob -nocomplain -type d [file join $root _build/ext *]]
}
package require tacky::crypto
package require tacky::xmpp::chatmail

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

set CM ::tacky::xmpp::chatmail

puts "-- loaded alone"
set loaded [package names]
check "no client, session, component or store package loaded" \
    {[lmap p {tacky::xmpp::client tacky::xmpp::session tacky::xmpp::component tacky::core::storage tacky::xmpp::directory} {
        expr {[catch {package present $p}] ? "" : $p}
    }] eq {{} {} {} {} {}}}

puts "-- the Autocrypt peer state, a plain dict"
set now [clock seconds]
set st [$CM autocrypt state]
check "an empty state recommends disable and has no key" \
    {[$CM autocrypt recommend $st] eq "disable" && [$CM autocrypt key $st] eq {}}

puts "-- SecureJoin and groups"
set code [$CM securejoin code -fpr [string repeat AB 20] -addr bob@example.org -name Bob \
    -inv [$CM securejoin token] -auth [$CM securejoin token]]
set p [$CM securejoin parse $code]
check "a SecureJoin code parses back" {[dict get $p addr] eq "bob@example.org" && [dict get $p name] eq "Bob"
    && [dict get $p fpr] eq [string repeat AB 20]}
check "a step's headers read as the step" \
    {[dict get [$CM securejoin step {secure-join vc-auth-required}] step] eq "auth-required"}
set gid [$CM groups newId]
check "a group id and its Message-ID" {[$CM groups idOk $gid] && [$CM groups ofMsgid [$CM groups msgid example.org $gid]] eq $gid}

set pgp [expr {![catch {package require tacky::openpgp}]}]
if {!$pgp} {
    puts "-- OpenPGP is not in this build: the crypto cases are skipped"
} else {
    set ann [::tacky::openpgp keygen Ann ann@example.net]
    set bob [::tacky::openpgp keygen Bob bob@example.org]
    set annPub [dict get $ann public]
    set annSec [dict get $ann secret]
    set bobPub [dict get $bob public]
    set bobSec [dict get $bob secret]

    puts "-- chatmail: compose, encrypt, decrypt, read"
    proc mail {from text args} {
        upvar #0 bobPub bobPub annPub annPub bobSec bobSec
        set opts [dict create from [dict create name Bob addr $from] to {ann@example.net} \
            msgid [::tacky::xmpp::chatmail::groups msgid example.org] date [clock seconds] text $text \
            autocrypt [::tacky::xmpp::chatmail::autocrypt header bob@example.org $bobPub]]
        set opts [dict merge $opts $args]
        set c [::tacky::xmpp::chatmail compose $opts]
        ::tacky::openpgp encrypt [dict get $c message] -to [list $annPub $bobPub] -sign $bobSec
    }
    set ct [mail bob@example.org "hello ann ✓"]
    set o [$CM decrypt $ct $annSec -sender bob@example.org -peer $st]
    set r [dict get $o read]
    check "a first mail opens and reads: text, From, its Autocrypt header" \
        {[dict get $r text] eq "hello ann ✓" && [dict get $r from addr] eq "bob@example.org"
         && [dict get [$CM autocrypt parse [dict get $r autocrypt]] keydata] eq $bobPub}
    check "  signed by the key in its own Autocrypt header, which authorizes nothing" \
        {[dict get $o signer] eq [string toupper [dict get $bob fpr]] && [dict get $o signer_key] eq $bobPub
         && [dict get $o authorized] == 0}
    set st [$CM autocrypt update $st bob@example.org [$CM autocrypt parse [dict get $r autocrypt]] \
        [dict get $r date] $now]
    check "the peer state takes the key: key, recommend encrypt" \
        {[dict get [$CM autocrypt key $st] key] eq $bobPub && [dict get [$CM autocrypt key $st] source] eq "autocrypt"
         && [$CM autocrypt recommend $st] eq "encrypt"}
    set o [$CM decrypt [mail bob@example.org "second"] $annSec -sender bob@example.org -peer $st]
    check "the next mail is signed by the key held: authorized" \
        {[dict get $o authorized] == 1 && [dict get [dict get $o read] text] eq "second"}
    set o [$CM decrypt [mail mallory@example.org "forged"] $annSec -sender bob@example.org -peer $st]
    check "an inner From that is not the sender: unsigned" \
        {[dict get $o signer] eq "" && [dict get $o authorized] == 0}
    set o [$CM decrypt [mail bob@example.org "mine"] $bobSec -sender bob@example.org -self $bobPub -own 1]
    check "our own copy, verified against our key" {[dict get $o authorized] == 1}
    set ct [mail bob@example.org "a reply" in_reply_to Mr.abc@example.net \
        files [list [dict create name a.txt mime text/plain data "file bytes"]]]
    set r [dict get [$CM decrypt $ct $annSec -sender bob@example.org -peer $st] read]
    check "a reply with a file reads back" \
        {[dict get $r in_reply_to] eq "Mr.abc@example.net" && [llength [dict get $r files]] == 1
         && [dict get [lindex [dict get $r files] 0] data] eq "file bytes"}
    set other [::tacky::openpgp keygen Carol carol@example.org]
    check "a mail not for this key: {CHATMAIL DECRYPT}" \
        {[errcode {$CM decrypt $ct [dict get $other secret] -sender bob@example.org}] eq {CHATMAIL DECRYPT}}
    check "an unknown option is refused" {[errcode {$CM decrypt $ct $annSec -nope 1}] eq {CHATMAIL USAGE}}
}

puts "$passes passed, $fails failed"
exit [expr {$fails > 0}]
