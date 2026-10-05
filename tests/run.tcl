# Run Tacky's taco test suites, one per interpreter, and report totals.
#
#   tclsh9.0 tests/run.tcl ?-v? ?-skips? ?-j N? ?-integration? ?pattern?
#
# -v prints each failing test's expected/actual result and stack trace as
# tcltest reports it, instead of only the per-suite totals. -skips prints
# every skipped test with the constraint that skipped it (tcltest's
# "++++ name SKIPPED: constraint" lines), so "52 skipped" has names.
#
# -integration runs tests/taco_integration/ instead: the suites that dial a
# real XMPP server. They are opt-in and need one running -- normally started
# by tests/servers/with_prosody.sh or with_ejabberd.sh, which then run this
# script with XMPP_SERVER (the server's name, for per-server constraints) and
# SPOOF_SSL_CERT (the PEM of the certificate it was given) in the
# environment. Without both the run refuses rather than dialling nothing.
# -load-only, with -integration, sources the suites with no server named:
# every test is then skipped on its `withServer` constraint, which proves the
# files load and is what `make test-tacky` checks about them.
#
# -j N runs N suites at a time (default: every core, `nproc`; until 2026-09-29
# it was 1, one after another). Each child gets a tcltest tmpdir of its own under
# tests/taco/.tmp/run-<pid>-<microseconds>/ (the pid alone repeats across
# containers, whose process numbers start low), so two suites' makeFile/removeFile never meet,
# and neither do two runners in one checkout: the run removes its own
# directory at the end and nothing else (2026-09-29: a second runner's
# end-of-run delete of the whole .tmp/ took a running suite's scratch
# files from under it, and test_file.tcl failed with ENOENT from
# makeFile); the working directory is
# still tests/taco, where the helpers are found. The whole run is CPU-bound
# in one interpreter per suite, so N cores make it about N times faster;
# `make test-tacky` passes JOBS. A suite that opens a fixed port would fail
# beside itself -- none does today; the loopback peers take port 0.
#
# One process per suite, on purpose. The suites install global commands (`c`,
# `store`, `::_client`) and snit types with fixed names; sourcing them all into
# one interpreter makes an earlier suite's leftovers decide a later suite's
# result, and a suite that fails to load takes the rest of the run with it.

set here [file normalize [file dirname [info script]]]
set root [file dirname $here]
set suiteDir [file join $here taco]
set verbose 0
set skips 0
set integration 0
set loadOnly 0
# Every core by default (the user, 2026-09-29: "use all cores while running
# tcltests"); -j N still names a count, -j 1 the old serial run.
set jobs [expr {[catch {exec nproc} n] || ![string is integer -strict $n] ? 4 : $n}]
set jobsGiven 0
set args $argv
while {[llength $args] && [string match -* [lindex $args 0]]} {
    switch -- [lindex $args 0] {
        -v           { set verbose 1 }
        -skips       { set skips 1 }
        -integration { set integration 1 }
        -load-only   { set loadOnly 1 }
        -j           { set jobs [lindex $args 1]; set jobsGiven 1; set args [lrange $args 1 end] }
        default      { error "unknown option [lindex $args 0]" }
    }
    set args [lrange $args 1 end]
}
set pattern [expr {[llength $args] ? [lindex $args 0] : "test_*.tcl"}]

set server ""
if {$integration} {
    set suiteDir [file join $here taco_integration]
    foreach v {XMPP_SERVER SPOOF_SSL_CERT} {
        if {$loadOnly} break
        if {![info exists env($v)] || $env($v) eq ""} {
            puts stderr "run.tcl -integration: $v is not set; start a server with\
                tests/servers/with_prosody.sh or with_ejabberd.sh, which set it"
            exit 2
        }
    }
    if {!$loadOnly} { set server $env(XMPP_SERVER) }
    # One suite at a time unless -j says otherwise: every suite logs in as
    # the same few accounts on the one server (romeo, juliet, test), so two
    # at once take each other's sessions, messages and PEP nodes, and on
    # 2026-10-01 a parallel run failed 50 of the 77 tests a serial run passed.
    if {!$jobsGiven} { set jobs 1 }
}

# The child script. Written once to a temp file and re-run per suite; the suite
# name arrives in the environment because tcltest parses argv itself and rejects
# a bare filename with "missing value for option".
set child [file join [file dirname [file normalize [info nameofexecutable]]] ""]
# Named per process and start: two runners in one checkout (a second terminal, a
# concurrent build's test step) otherwise write the same file, and every suite
# the later one starts after the earlier one deletes it reports "no result".
# The pid alone is not enough: two runners in two containers of the same
# checkout (a unit run beside an integration run) are both pid 2 under --init.
set childScript [file join $here .run-one-[pid]-[clock microseconds].tcl]
set f [open $childScript w]
puts $f {
    set ::argv {}; set ::argc 0
    lappend auto_path {*}[split $::env(TACO_AUTOPATH) "\n"]
    # tcltest is not simply `package require`-able here. Debian's Tcl 9.1
    # ships /usr/lib/tcl9.1/tcl9/tcltest-2.5.11.tm, whose filename and internal
    # `package provide` disagree (2.5.11 vs 2.6.0) *and* which fails during its
    # own initialisation: defining `Option -outfile` fires a write trace that
    # calls `debug`, before `-debug` is a registered option. The copy shipped
    # with Tcl 8.6 is pure Tcl, is guarded with `package vsatisfies ... 9.0-`,
    # and loads cleanly under both interpreters -- so try every candidate and
    # keep the first that actually works.
    if {[catch {package require tcltest}]} {
        set loaded 0
        set candidates {}
        foreach dir [::tcl::tm::path list] {
            lappend candidates {*}[lsort [glob -nocomplain [file join $dir tcltest-*.tm]]]
        }
        lappend candidates {*}[lsort [glob -nocomplain \
            /usr/share/tcltk/tcl8.6/tcl8/tcltest-*.tm]]
        foreach tm $candidates {
            if {![regexp {tcltest-([0-9.]+)\.tm$} [file tail $tm] -> ver]} { continue }
            catch {namespace delete ::tcltest}
            package forget tcltest
            package ifneeded tcltest $ver [list source $tm]
            if {![catch {package require tcltest $ver}]} { set loaded 1; break }
        }
        if {!$loaded} { error "no working tcltest found" }
    }
    cd $::env(TACO_DIR)
    # tcltest fixed its temporary directory at load time, to whatever the
    # runner's cwd was; the suites' makeFile/viewFile paths must agree with
    # the cwd they now run in.
    ::tcltest::configure -tmpdir $::env(TACO_TMPDIR)
    ::tcltest::configure -verbose [concat [expr {$::env(TACO_VERBOSE) ? "error" : ""}] \
        [expr {$::env(TACO_SKIPS) ? "skip" : ""}]]
    # The integration suites are constrained on `withServer` and on the
    # server's name, so a test a server is known not to pass is skipped rather
    # than failed (test_all.tcl in legacy-tacky drew the same lines).
    if {$::env(TACO_SERVER) ne ""} {
        ::tcltest::testConstraint withServer 1
        foreach {name server} {notProsody prosody notEjabberd ejabberd notMongoose mongoose} {
            ::tcltest::testConstraint $name [expr {$::env(TACO_SERVER) ne $server}]
        }
    }
    # Procedure coverage (tests/cov.tcl), when TACO_COVER names a directory.
    if {$::env(TACO_COVER_SCRIPT) ne ""} { source $::env(TACO_COVER_SCRIPT) }
    if {[catch {source $::env(TACO_SUITE)} e]} {
        puts "@@LOAD $::env(TACO_SUITE) [string map [list \n { }] [string range $e 0 120]]"
        exit 2
    }
    puts "@@DONE $::tcltest::numTests(Total) $::tcltest::numTests(Passed) $::tcltest::numTests(Failed) $::tcltest::numTests(Skipped)"
    if {$::env(TACO_COVER_SCRIPT) ne ""} { ::taco_cov::dump }
}
close $f

set env(TACO_DIR) $suiteDir
set env(TACO_VERBOSE) $verbose
set env(TACO_SKIPS) $skips
set env(TACO_SERVER) $server
# TACO_COVER=DIR in the environment: every suite's child records which of
# lib/'s procedures it called into DIR/<suite>.tsv (tests/cov.tcl; deps.mk
# `coverage-tcl` reads them).
set env(TACO_COVER_SCRIPT) [expr {[info exists env(TACO_COVER)] && $env(TACO_COVER) ne ""
    ? [file join $here cov.tcl] : ""}]
if {$env(TACO_COVER_SCRIPT) ne ""} { set env(TACO_COVER) [file normalize $env(TACO_COVER)] }
# _build/ext/* holds the Tcl 9 extensions built by deps.mk (sqlite3,
# tackyomemo, ...; taco cannot load without those two), and
# _build/ext/another_rtc/* the another-rtc backend's three (an another-rtc
# build), one directory per package either way.
# tests/taco stays on the path in integration mode: the helpers and wait
# primitives the integration suites share live there.
#
# TACO_EXT_DIR names another tree of the same shape to take them from first
# (coverage.mk's coverage-all: the instrumented build), and an extension it has
# not got still comes from _build/ext/ -- one directory per package, so the
# list simply leaves out the _build/ext/ copy of anything the other tree has
# (by its path under the tree: another_rtc/rtc and the like).
proc extPackageDirs {tree} {
    set dirs {}
    foreach d [lsort [glob -nocomplain -type d [file join $tree *] [file join $tree another_rtc *]]] {
        if {[file tail $d] eq "another_rtc"} continue
        lappend dirs $d
    }
    return $dirs
}
set extDirs {}
set extNames {}
if {[info exists env(TACO_EXT_DIR)] && $env(TACO_EXT_DIR) ne ""} {
    set covTree [file normalize $env(TACO_EXT_DIR)]
    foreach d [extPackageDirs $covTree] {
        lappend extDirs $d
        lappend extNames [string range $d [string length $covTree]+1 end]
    }
}
set buildTree [file join $root _build ext]
foreach d [extPackageDirs $buildTree] {
    if {[string range $d [string length $buildTree]+1 end] ni $extNames} { lappend extDirs $d }
}
set env(TACO_AUTOPATH) [join [list [file join $root lib] \
                                  [file join $root lib stubs] \
                                  {*}$extDirs \
                                  [file join $here taco] \
                                  $suiteDir] "
"]

set total 0; set passed 0; set failed 0; set skipped 0
set broken {}; set losers {}
set tclsh [info nameofexecutable]

# Each suite's child is spawned with the suite's name and tmpdir in its
# environment (the environment is copied at spawn, so the next spawn may
# change them) and read to EOF; `jobs` of them run at once. The results are
# reported in name order whatever the order they finish in.
set suites [lsort [glob -nocomplain -directory $suiteDir $pattern]]
set tmpRoot [file join $suiteDir .tmp run-[pid]-[clock microseconds]]
file mkdir $tmpRoot
array set out {}
set running {}
set queue $suites
proc spawn {suite} {
    global env tclsh childScript tmpRoot
    set name [file tail $suite]
    set env(TACO_SUITE) $name
    set env(TACO_TMPDIR) [file join $tmpRoot [file rootname $name]]
    file delete -force $env(TACO_TMPDIR)
    file mkdir $env(TACO_TMPDIR)
    set ch [open [list | $tclsh $childScript 2>@1] r]
    fconfigure $ch -blocking 0
    return $ch
}
while {[llength $queue] || [llength $running]} {
    while {[llength $queue] && [llength $running] < $jobs} {
        set suite [lindex $queue 0]; set queue [lrange $queue 1 end]
        lappend running [list $suite [spawn $suite]]
        set out($suite) ""
    }
    set still {}
    foreach pair $running {
        lassign $pair suite ch
        append out($suite) [read $ch]
        if {[eof $ch]} {
            fconfigure $ch -blocking 1
            catch {close $ch}
        } else {
            lappend still $pair
        }
    }
    set running $still
    if {[llength $running]} { after 50 }
}
file delete -force $tmpRoot

foreach suite $suites {
    set name [file tail $suite]
    set t 0; set p 0; set fl 0; set sk 0; set sawDone 0
    if {$verbose} {
        foreach line [split $out($suite) \n] {
            if {![string match "@@*" $line]} { puts $line }
        }
    } elseif {$skips} {
        foreach line [split $out($suite) \n] {
            if {[string match "++++ * SKIPPED:*" $line]} { puts "$name $line" }
        }
    }
    foreach line [split $out($suite) \n] {
        if {[regexp {^@@DONE (\d+) (\d+) (\d+) (\d+)$} $line -> t p fl sk]} { set sawDone 1 }
        if {[string match "@@LOAD *" $line]} {
            lappend broken [list $name [string range $line 7 end]]
        }
    }
    if {!$sawDone} {
        if {![llength $broken] || [lindex $broken end 0] ne $name} {
            lappend broken [list $name "no result (crash or timeout)"]
        }
        continue
    }
    incr total $t; incr passed $p; incr failed $fl; incr skipped $sk
    if {$fl > 0} { lappend losers [list $name $p $fl] }
    puts [format "%-28s %4d tests  %4d passed  %4d failed" $name $t $p $fl]
}
file delete -force $childScript

puts ""
puts "suites  [llength [glob -nocomplain -directory $suiteDir $pattern]] found, [llength $broken] would not load"
puts "total   $total"
puts "passed  $passed"
puts "failed  $failed"
puts "skipped $skipped"
if {[llength $losers]} {
    puts "\nsuites with failures:"
    foreach l [lsort -index 2 -integer -decreasing $losers] {
        puts [format "  %-28s %d passed, %d failed" {*}$l]
    }
}
if {[llength $broken]} {
    puts "\nsuites that would not load:"
    foreach b $broken { puts "  [lindex $b 0]: [lindex $b 1]" }
}
exit [expr {$failed > 0 || [llength $broken] > 0}]
