# tacky::driver drives backend in this interpreter: the global `tacky` object every
# backend module emits through, which the test suites (helpers.tcl) and
# examples/tacky-tk build with it.
# Run from anywhere:
#   tclsh9.0 tests/tcl/test_driver.tcl
set root [file normalize [file join [file dirname [info script]] .. ..]]
# _build/ext/* holds every Tcl 9 extension of ours (sqlite3, keyring, omemo, rtc, rtcma);
# backend needs the first three to load.
lappend auto_path [file join $root tacky] [file join $root tacky stubs] \
                  [file join $root tests driver] \
                  {*}[glob -nocomplain -type d [file join $root _build/ext *]]
set fails 0
proc check {name cond} {
    if {[uplevel 1 [list expr $cond]]} { puts "ok   $name" } else { puts "FAIL $name"; incr ::fails }
}
if {[catch {package require tacky::driver} e]} { puts "FAIL load: $e"; exit 1 }
check "tacky::driver loads" {[package present tacky::driver] eq "0.1"}
check "tacky_driver defined" {[info commands ::tacky_driver] ne ""}
check "tacky_init defined" {[info procs ::tacky_init] ne ""}

# The real thing: tacky_init builds the global router over a live backend backend.
set dir [file join /tmp tackydriver-test-[pid]]
file mkdir $dir
if {[catch {tacky_init -media-backend remote -config-dir $dir -data-dir $dir -cache-dir $dir} e]} {
    puts "FAIL tacky_init: [string range $e 0 200]"
    incr fails
} else {
    check "global tacky object exists" {[info commands ::tacky] ne ""}
    tacky account add -acc alice@example.com
    check "router reaches backend" {[tacky account list] eq {alice@example.com}}
    set got ""
    tacky listen setting <Changed> [list apply {{args} {set ::got $args}}]
    tacky setting set -key theme -value dark
    check "events route back" {[string match "*theme*" $::got]}
    catch {tacky destroy}
}
file delete -force $dir
puts "\n[expr {$fails ? "FAILED $fails" : "all ok"}]"
exit [expr {$fails > 0}]
