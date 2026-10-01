# libtacky is the GUI-side event router: it defines the three backend classes
# and creates the global `tacky` object that every taco module emits through.
# The trim dropped it as "GUI-side only", which was wrong twice over -- taco
# itself calls `tacky emit`, and most test suites require it via helpers.tcl.
# Run from anywhere:
#   tclsh9.0 another-tacky/tests/tcl/test_libtacky.tcl
set root [file normalize [file join [file dirname [info script]] .. ..]]
# ext-tcl9/* holds every Tcl 9 extension of ours (sqlite3, tackykeyring, tackyomemo, rtc, rtcma);
# taco needs the first three to load.
lappend auto_path [file join $root lib] [file join $root lib stubs] \
                  {*}[glob -nocomplain -type d [file join $root ext-tcl9 *]]
set fails 0
proc check {name cond} {
    if {[uplevel 1 [list expr $cond]]} { puts "ok   $name" } else { puts "FAIL $name"; incr ::fails }
}
if {[catch {package require libtacky} e]} { puts "FAIL load: $e"; exit 1 }
check "libtacky loads" {[package present libtacky] eq "0.1"}
foreach c {tacky_type tacky_threaded_type} {
    check "$c defined" {[info commands ::$c] ne ""}
}
foreach p {tacky_init tacky_init_threaded tacky_split_debug} {
    check "$p defined" {[info procs ::$p] ne ""}
}
lassign [tacky_split_debug {-debug-level 3 -config-dir /tmp/x}] dbg rest
check "split_debug separates flags" {$dbg eq {-debug-level 3} && $rest eq {-config-dir /tmp/x}}

# The real thing: tacky_init builds the global router over a live taco backend.
set dir [file join /tmp libtacky-test-[pid]]
file mkdir $dir
if {[catch {tacky_init -media-backend datachannel -config-dir $dir -data-dir $dir -cache-dir $dir} e]} {
    puts "FAIL tacky_init: [string range $e 0 200]"
    incr fails
} else {
    check "global tacky object exists" {[info commands ::tacky] ne ""}
    tacky account add -acc alice@example.com
    check "router reaches taco" {[tacky account list] eq {alice@example.com}}
    set got ""
    tacky listen setting <Changed> [list apply {{args} {set ::got $args}}]
    tacky setting set -key theme -value dark
    check "events route back" {[string match "*theme*" $::got]}
    catch {tacky destroy}
}
file delete -force $dir
puts "\n[expr {$fails ? "FAILED $fails" : "all ok"}]"
exit [expr {$fails > 0}]
