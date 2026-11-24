# backend boots, keeps accounts and settings, and survives a restart -- over the
# tree's own sqlite3 package (tacky::core::storage), under Tcl 9. Run from anywhere:
#   tclsh9.0 another-tacky/tests/tcl/test_boot.tcl
set root [file normalize [file join [file dirname [info script]] .. ..]]
# _build/ext/* holds every Tcl 9 extension of ours (sqlite3, keyring, omemo, rtc, rtcma);
# backend needs the first three to load.
lappend auto_path [file join $root tacky] [file join $root tacky stubs] \
                  {*}[glob -nocomplain -type d [file join $root _build ext *]]
package require tacky::xmpp::client

# tacky_type's `emit` hands events to the tacky::core::wire transport's global `tacky`
# command. The transport is not under test here, so record instead of dispatch.
set ::events {}
proc tacky {sub args} {
    if {$sub eq "emit"} { lappend ::events $args }
    return
}
set fails 0
proc check {name cond} {
    if {[uplevel 1 [list expr $cond]]} { puts "ok   $name" } else { puts "FAIL $name"; incr ::fails }
}
set dir [file join /tmp backend-boot-[pid]]
file mkdir $dir
if {[catch {tacky_type create ::t -media-backend remote -config-dir $dir -data-dir $dir -cache-dir $dir} e]} {
    puts "BOOT FAILED: [string range $e 0 400]"
    puts $::errorInfo
    exit 1
}
puts "-- booted --"
check "storage reports plaintext" {[t storage status] eq "plaintext"}
check "no accounts yet" {[t account list] eq ""}
t account add -acc alice@example.com -password secret
check "account added" {[t account list] eq {alice@example.com}}
check "exists" {[t account exists -acc alice@example.com]}
check "password stored" {[t account get -acc alice@example.com -field password] eq "secret"}
check "username derived" {[t account get -acc alice@example.com -field username] eq "alice"}
check "domain derived" {[t account get -acc alice@example.com -field domain] eq "example.com"}
check "not enabled by default" {[t account get -acc alice@example.com -field enabled] == 0}
set res [t account resource -acc alice@example.com]
check "resource generated" {[string match tacky.* $res]}
check "resource is stable" {[t account resource -acc alice@example.com] eq $res}
check "reroll changes it" {[t account reroll_resource -acc alice@example.com] ne $res}
t setting set -key theme -value dark
check "setting round-trips" {[t setting get -key theme] eq "dark"}
check "setting list" {[t setting list] eq {theme}}
check "adding an account emitted <Added>" {[lsearch -glob $::events "account <Added>*"] >= 0}
check "setting emitted <Changed>" {[lsearch -glob $::events "setting <Changed>*"] >= 0}
set full [t account get -acc alice@example.com]
check "get returns every field" {[dict get $full jid] eq "alice@example.com" && [dict exists $full resource]}
t account add -acc bob@example.com
check "two accounts" {[llength [t account list]] == 2}
t account remove -acc bob@example.com
check "removed" {[t account list] eq {alice@example.com}}
t destroy

# Restart against the same directory. This is what a plain sqlite3 handle gave
# for free and is the first thing a rewrite can silently lose: data that is
# written but never actually committed looks perfect until the process exits.
tacky_type create ::t2 -media-backend remote -config-dir $dir -data-dir $dir -cache-dir $dir
check "accounts survive a restart" {[t2 account list] eq {alice@example.com}}
check "settings survive a restart" {[t2 setting get -key theme] eq "dark"}
check "passwords survive a restart" {[t2 account get -acc alice@example.com -field password] eq "secret"}
t2 destroy

# An encrypted store must refuse to open without its passphrase, and must not
# be mistaken for a corrupt one -- that distinction is why a wrong key has its
# own error code all the way from SQLCipher to Tcl.
set encdir [file join /tmp backend-boot-enc-[pid]]
file mkdir $encdir
set st [tacky_store ${encdir}::s -path [file join $encdir a.db] -passphrase "right"]
$st commit [list [::tacky::core::storage::op_app_put setting k v]]
$st destroy
set rc [catch {tacky_store ${encdir}::s2 -path [file join $encdir a.db] -passphrase "wrong"} e]
check "wrong passphrase is refused" {$rc == 1}
check "and is named WRONG_KEY, not corruption" {[lindex $::errorCode 3] eq "WRONG_KEY"}
set st [tacky_store ${encdir}::s3 -path [file join $encdir a.db] -passphrase "right"]
check "right passphrase still opens it" {[$st app_get setting k] eq "v"}
$st destroy
file delete -force $encdir

# A component host loads tacky::xmpp::component with no client: in a fresh
# interpreter with only tacky/ and the extensions added to its own auto_path,
# the package and the session load, and the client does not come with them.
# tacky::core::type does: the shared XEP modules (tacky/xmpp/modules) the
# component loads are its types, the same ones a client loads.
set child [interp create]
$child eval [list lappend auto_path [file join $root tacky] \
    {*}[glob -nocomplain -type d [file join $root _build ext *]]]
set rc [catch {$child eval {package require tacky::xmpp::component}} e]
check "tacky::xmpp::component loads alone ($e)" {$rc == 0 && $e eq "0.1"}
check "the session came with it" {![catch {$child eval {package present tacky::xmpp::session}}]}
check "backend did not" {[catch {$child eval {package present tacky::xmpp::client}}]}
check "tacky::core::type came for the shared modules" {![catch {$child eval {package present tacky::core::type}}]}
check "a component can be made there" {![catch {$child eval {
    tacky::xmpp::component destroy [tacky::xmpp::component new -domain c.example.test -secret s -host 127.0.0.1 -command list]
}}]}
interp delete $child

puts "\n[expr {$fails ? "FAILED $fails" : "all ok"}]"
file delete -force $dir
exit [expr {$fails > 0}]
