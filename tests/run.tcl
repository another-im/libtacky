# Run Tacky's backend test suites, one per interpreter, and report totals.
#
#   tclsh9.0 tests/run.tcl ?-v? ?-skips? ?-j N? ?-integration? ?-slowest N?
#                          ?-plan N? ?-match GLOB? ?pattern ...?
#
# The suites are the test_*.tcl files of the suite directories: tests/client
# (the client's, and the HTTP conformance suite test_https.tcl) and
# tests/http (the HTTP library's unit and parallel suites). A pattern
# chooses among them: `test_http*.tcl` matches file names in every suite
# directory, `http` runs one directory's suites, `http/test_http_url.tcl`
# (or any glob after the slash) the matching ones of that directory only.
# Several patterns run the suites any of them chooses, each once (until
# 2026-10-26 a second pattern was ignored without a word).
# Each suite runs in its own directory, where its helpers are found.
#
# -v prints each failing test's expected/actual result and stack trace as
# tcltest reports it, instead of only the per-suite totals. -skips prints
# every skipped test with the constraint that skipped it (tcltest's
# "++++ name SKIPPED: constraint" lines), so "52 skipped" has names.
#
# -match GLOB runs only the tests whose names GLOB matches (tcltest's
# -match; several globs as one list), in each chosen suite: for working on a
# few tests. Such a run's suite times are not kept.
#
# -integration runs tests/integration/ instead: the suites that dial a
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
# tests/client/.tmp/run-<pid>-<microseconds>/ (the pid alone repeats across
# containers, whose process numbers start low), so two suites' makeFile/removeFile never meet,
# and neither do two runners in one checkout: the run removes its own
# directory at the end and nothing else (2026-09-29: a second runner's
# end-of-run delete of the whole .tmp/ took a running suite's scratch
# files from under it, and test_file.tcl failed with ENOENT from
# makeFile); the working directory is
# still the suite's own directory, where its helpers are found. The whole run is CPU-bound
# in one interpreter per suite, so N cores make it about N times faster;
# `make test-tacky` passes JOBS. A suite that opens a fixed port would fail
# beside itself -- none does today; the loopback peers take port 0.
#
# Longest first. Every suite's wall time is kept in _build/suite-times.tsv
# (SUITE_TIMES names another file; integration suites per server), and the
# next run starts the suites in the order of those times, longest first, a
# suite with no time yet before all of them: with -j N the run then ends
# when its longest suite does rather than when the one that happened to be
# last alphabetically does. Only the start order changes; every suite still
# runs, and the report stays in the suites' own order, now with each one's
# time.
#
# -slowest N prints the N slowest single tests of the run (each test is
# timed in its child: tcltest's `test`, through an execution trace), for
# finding the fixed sleeps worth a condition wait.
#
# -plan N runs nothing: it splits the chosen suites into N shards of about
# equal time by those same times (longest first, each to the shard with the
# least so far) and prints one line per shard, its suites' paths relative to
# tests/ -- what tests/servers/sharded.sh gives each of N integration rigs.
# With -integration the times are the server's that XMPP_SERVER names.
#
# One process per suite, on purpose. The suites install global commands (`c`,
# `store`, `::_client`) and snit types with fixed names; sourcing them all into
# one interpreter makes an earlier suite's leftovers decide a later suite's
# result, and a suite that fails to load takes the rest of the run with it.

set here [file normalize [file dirname [info script]]]
# What the suites print comes as UTF-8 (the child script below) and goes
# out the same way.
fconfigure stdout -encoding utf-8
set root [file dirname $here]
set suiteDirs [list [file join $here client] [file join $here http]]
set verbose 0
set skips 0
set integration 0
set loadOnly 0
set slowest 0
set plan 0
set match ""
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
        -slowest     { set slowest [lindex $args 1]; set args [lrange $args 1 end] }
        -plan        { set plan [lindex $args 1]; set args [lrange $args 1 end] }
        -match       { set match [lindex $args 1]; set args [lrange $args 1 end] }
        default      { error "unknown option [lindex $args 0]" }
    }
    set args [lrange $args 1 end]
}
set patterns [expr {[llength $args] ? $args : {test_*.tcl}}]

set server ""
if {$integration} {
    set suiteDirs [list [file join $here integration]]
    foreach v {XMPP_SERVER SPOOF_SSL_CERT} {
        if {$loadOnly || $plan} break
        if {![info exists env($v)] || $env($v) eq ""} {
            puts stderr "run.tcl -integration: $v is not set; start a server with\
                tests/servers/with_prosody.sh or with_ejabberd.sh, which set it"
            exit 2
        }
    }
    if {!$loadOnly && !$plan} { set server $env(XMPP_SERVER) }
    if {$plan && [info exists env(XMPP_SERVER)]} { set server $env(XMPP_SERVER) }
    # One suite at a time unless -j says otherwise: every suite logs in as
    # the same few accounts on the one server (romeo, juliet, test), so two
    # at once take each other's sessions, messages and PEP nodes, and on
    # 2026-10-01 a parallel run failed 50 of the 77 tests a serial run passed.
    if {!$jobsGiven} { set jobs 1 }
}

# The suites the pattern chooses (the header says how), as full paths.
proc suitesOf {dirs pattern} {
    global here
    set parts [file split $pattern]
    if {[llength $parts] > 1} {
        set dirs [list [file join $here [lindex $parts 0]]]
        set pattern [file join {*}[lrange $parts 1 end]]
    } elseif {[file isdirectory [file join $here $pattern]]} {
        set dirs [list [file join $here $pattern]]
        set pattern test_*.tcl
    }
    set suites {}
    foreach dir $dirs {
        lappend suites {*}[lsort [glob -nocomplain -directory $dir $pattern]]
    }
    return $suites
}
set suites {}
foreach pattern $patterns {
    foreach suite [suitesOf $suiteDirs $pattern] {
        if {$suite ni $suites} { lappend suites $suite }
    }
}

# The suites' wall times from earlier runs (see the header): one line per
# suite, its path under tests/ (with "@server" for an integration suite)
# and seconds.
set timesFile [expr {[info exists env(SUITE_TIMES)] && $env(SUITE_TIMES) ne ""
    ? [file normalize $env(SUITE_TIMES)] : [file join $root _build suite-times.tsv]}]
proc timesRead {file} {
    set times [dict create]
    if {![catch {open $file r} f]} {
        foreach line [split [read $f] \n] {
            if {[llength [split $line \t]] == 2} {
                lassign [split $line \t] k v
                if {[string is double -strict $v]} { dict set times $k $v }
            }
        }
        close $f
    }
    return $times
}
proc suiteKey {suite} {
    global here server
    set rel [string range $suite [string length $here]+1 end]
    return [expr {$server ne "" ? "$rel@$server" : $rel}]
}
set times [timesRead $timesFile]
# Longest first, a suite with no time yet before them all (in its own order).
proc byTime {a b} {
    global times
    set ta [expr {[dict exists $times [suiteKey $a]] ? [dict get $times [suiteKey $a]] : Inf}]
    set tb [expr {[dict exists $times [suiteKey $b]] ? [dict get $times [suiteKey $b]] : Inf}]
    expr {$ta > $tb ? -1 : $ta < $tb ? 1 : 0}
}

if {$plan} {
    # Longest-processing-time first: each suite, longest first, to the shard
    # with the least time so far. A suite with no time counts as the median
    # of the known ones (60 s when none is known).
    set known [lsort -real [lmap s $suites {
        if {![dict exists $times [suiteKey $s]]} continue
        dict get $times [suiteKey $s]
    }]]
    set guess [expr {[llength $known] ? [lindex $known [expr {[llength $known] / 2}]] : 60}]
    set bins [lrepeat $plan {}]
    set load [lrepeat $plan 0.0]
    foreach s [lsort -command byTime $suites] {
        set t [expr {[dict exists $times [suiteKey $s]] ? [dict get $times [suiteKey $s]] : $guess}]
        set i 0
        for {set j 1} {$j < $plan} {incr j} {
            if {[lindex $load $j] < [lindex $load $i]} { set i $j }
        }
        lset bins $i [concat [lindex $bins $i] [list [string range $s [string length $here]+1 end]]]
        lset load $i [expr {[lindex $load $i] + $t}]
    }
    foreach b $bins l $load {
        puts stderr [format "shard: %d suites, about %.0f s" [llength $b] $l]
        puts [join $b " "]
    }
    exit 0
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
    # UTF-8 to the runner, whatever the locale: a failing test's report
    # quotes its body, and under the image's C locale Tcl 9's stdout is
    # iso8859-1 with the strict profile, so a body with Cyrillic in it
    # (test_muc_edit.tcl) failed the write, and the suite with it ("error
    # writing stdout: invalid or incomplete multibyte or wide character",
    # first seen when MongooseIM failed such a test).
    fconfigure stdout -encoding utf-8
    fconfigure stderr -encoding utf-8
    lappend auto_path {*}[split $::env(TACKY_AUTOPATH) "\n"]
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
    cd $::env(TACKY_SUITE_DIR)
    # tcltest fixed its temporary directory at load time, to whatever the
    # runner's cwd was; the suites' makeFile/viewFile paths must agree with
    # the cwd they now run in.
    ::tcltest::configure -tmpdir $::env(TACKY_TMPDIR)
    if {$::env(TACKY_MATCH) ne ""} { ::tcltest::configure -match $::env(TACKY_MATCH) }
    ::tcltest::configure -verbose [concat [expr {$::env(TACKY_VERBOSE) ? "error" : ""}] \
        [expr {$::env(TACKY_SKIPS) ? "skip" : ""}]]
    # The integration suites are constrained on `withServer` and on the
    # server's name, so a test a server is known not to pass is skipped rather
    # than failed (test_all.tcl in legacy-tacky drew the same lines).
    if {$::env(TACKY_SERVER) ne ""} {
        ::tcltest::testConstraint withServer 1
        foreach {name server} {notProsody prosody notEjabberd ejabberd notMongoose mongoose notOpenfire openfire} {
            ::tcltest::testConstraint $name [expr {$::env(TACKY_SERVER) ne $server}]
        }
        # What Openfire 5.1.2 lacks and anotherim-server's image of it has
        # (with_openfire.sh, OPENFIRE_IMAGE).
        ::tcltest::testConstraint notPlainOpenfire [expr {[::tcltest::testConstraint notOpenfire]
            || ([info exists ::env(XMPP_OPENFIRE_OURS)] && $::env(XMPP_OPENFIRE_OURS) eq "1")}]
        ::tcltest::testConstraint notOurOpenfire [expr {![info exists ::env(XMPP_OPENFIRE_OURS)]
            || $::env(XMPP_OPENFIRE_OURS) ne "1"}]
    }
    # Procedure coverage (tests/cov.tcl), when TACKY_COVER names a directory.
    if {$::env(TACKY_COVER_SCRIPT) ne ""} { source $::env(TACKY_COVER_SCRIPT) }
    # A suite that ends in tcltest's cleanupTests has its counts zeroed
    # before @@DONE reads them (2026-10-21: test_jinglefile_p2p.tcl's two
    # failures showed as "0 tests" and never reached the totals); what the
    # counters held at each such call is kept and added in when the call
    # zeroed them.
    array set ::_tackyCounted {Total 0 Passed 0 Failed 0 Skipped 0}
    trace add execution ::tcltest::cleanupTests enter [list apply {{args} {
        set ::_tackyHeld [array get ::tcltest::numTests]
    }}]
    trace add execution ::tcltest::cleanupTests leave [list apply {{args} {
        if {$::tcltest::numTests(Total) != 0} return
        foreach k {Total Passed Failed Skipped} {
            incr ::_tackyCounted($k) [dict get $::_tackyHeld $k]
        }
    }}]
    # -slowest: each test's wall time, as "@@TIME <ms> <name>" lines.
    if {$::env(TACKY_TEST_TIMES)} {
        trace add execution ::tcltest::test enter [list apply {{cmd op} {
            lappend ::_tackyTestStart [clock microseconds]
        }}]
        trace add execution ::tcltest::test leave [list apply {{cmd code result op} {
            set t0 [lindex $::_tackyTestStart end]
            set ::_tackyTestStart [lrange $::_tackyTestStart 0 end-1]
            puts "@@TIME [expr {([clock microseconds] - $t0) / 1000}] [lindex $cmd 1]"
        }}]
    }
    # Every event told compared with the schema (tests/eventcheck.tcl).
    if {$::env(TACKY_EVENT_SCRIPT) ne ""} { source $::env(TACKY_EVENT_SCRIPT) }
    if {[catch {source $::env(TACKY_SUITE)} e]} {
        puts "@@LOAD $::env(TACKY_SUITE) [string map [list \n { }] [string range $e 0 120]]"
        exit 2
    }
    puts "@@DONE [lmap k {Total Passed Failed Skipped} {
        expr {$::_tackyCounted($k) + $::tcltest::numTests($k)}
    }]"
    if {$::env(TACKY_COVER_SCRIPT) ne ""} { ::tacky_cov::dump }
    if {$::env(TACKY_EVENT_SCRIPT) ne ""} {
        foreach gap [dict keys $::tacky_eventcheck::gaps] { puts "@@EVENT $gap" }
    }
}
close $f

set env(TACKY_VERBOSE) $verbose
set env(TACKY_MATCH) $match
set env(TACKY_SKIPS) $skips
set env(TACKY_SERVER) $server
set env(TACKY_TEST_TIMES) [expr {$slowest > 0}]
# The keyring's Argon2id at the least argon2 derives with (8 KiB, one pass)
# for every new slot: a debug build (CARGO_PROFILE=debug) has tacky-keyring's
# `test-kdf` (deps.mk TACKY_CORE_FEATURES), which reads this; the default
# release build ignores it and derives at the full cost. At the full
# 64 MiB and three passes a derivation is 134 ms there, and the storage and
# backup suites derive some 680 times: 201 s for the five at the full cost,
# 105 s at this (2026-11-03, -j 4). The runner's own value wins: TACKY_TEST_ARGON2= (empty) runs at the full cost.
# The sealed backup's parameters are its own (backup.tcl `Argon2`); the
# backup suites lower those themselves.
if {![info exists env(TACKY_TEST_ARGON2)]} { set env(TACKY_TEST_ARGON2) 8,1,1 }
# TACKY_COVER=DIR in the environment: every suite's child records which of
# tacky/'s procedures it called into DIR/<suite>.tsv (tests/cov.tcl; deps.mk
# `coverage-tcl` reads them).
set env(TACKY_COVER_SCRIPT) [expr {[info exists env(TACKY_COVER)] && $env(TACKY_COVER) ne ""
    ? [file join $here cov.tcl] : ""}]
if {$env(TACKY_COVER_SCRIPT) ne ""} { set env(TACKY_COVER) [file normalize $env(TACKY_COVER)] }
# _build/ext/* holds the Tcl 9 extensions built by deps.mk (sqlite3,
# omemo, ...; backend cannot load without those two, and media in a
# build with a native media backend), one directory per extension.
# tests/client stays on the path in integration mode: the helpers and wait
# primitives the integration suites share live there.
#
# TACKY_EXT_DIR names another tree of the same shape to take them from first
# (coverage.mk's coverage-all: the instrumented build), and an extension it has
# not got still comes from _build/ext/ -- one directory per package, so the
# list simply leaves out the _build/ext/ copy of anything the other tree has
# (by its name under the tree).
proc extPackageDirs {tree} {
    return [lsort [glob -nocomplain -type d [file join $tree *]]]
}
set extDirs {}
set extNames {}
if {[info exists env(TACKY_EXT_DIR)] && $env(TACKY_EXT_DIR) ne ""} {
    set covTree [file normalize $env(TACKY_EXT_DIR)]
    foreach d [extPackageDirs $covTree] {
        lappend extDirs $d
        lappend extNames [string range $d [string length $covTree]+1 end]
    }
}
set buildTree [file join $root _build ext]
foreach d [extPackageDirs $buildTree] {
    if {[string range $d [string length $buildTree]+1 end] ni $extNames} { lappend extDirs $d }
}
set env(TACKY_AUTOPATH) [join [list [file join $root tacky] \
                                  {*}$extDirs \
                                  [file join $here client] \
                                  [file join $here driver] \
                                  {*}$suiteDirs] "
"]

# The suites of an end-to-end encryption protocol this build leaves out
# (protocols.mk's WITH_*, since 1.3.0): a suite names what it needs in a header
# line `# protocols: otr` (several, space-separated, each needed); one
# whose protocol has no binding among the extensions above (a build
# without it removes its _build/ext/ directory) is not run, and is reported
# by name as not built, neither passed nor failed.
set builtProtocols [lmap p {omemo olm otr mtproto livekit matrixrtc openpgp chatmail} {
    if {$p ni [lmap d $extDirs {file tail $d}]} continue
    set p
}]
proc suiteProtocols {suite} {
    set f [open $suite]
    set head [read $f 16384]
    close $f
    if {[regexp -line {^#\s*protocols:\s*(.*)$} $head -> need]} { return [string trim $need] }
    return {}
}
set offSuites {}
set suites [lmap suite $suites {
    set missing [lmap p [suiteProtocols $suite] {
        if {$p in $builtProtocols} continue
        set p
    }]
    if {[llength $missing]} {
        lappend offSuites [list [file tail $suite] $missing]
        continue
    }
    set suite
}]

set total 0; set passed 0; set failed 0; set skipped 0
set broken {}; set losers {}; set testTimes {}; set eventGaps {}
set tclsh [info nameofexecutable]

# Each suite's child is spawned with the suite's name and tmpdir in its
# environment (the environment is copied at spawn, so the next spawn may
# change them) and read to EOF; `jobs` of them run at once. The results are
# reported in the suites' order (by directory, then name) whatever the order
# they finish in.
set tmpRoot [file join [lindex $suiteDirs 0] .tmp run-[pid]-[clock microseconds]]
file mkdir $tmpRoot
array set out {}
array set took {}
set running {}
set queue [lsort -command byTime $suites]
proc spawn {suite} {
    global env tclsh childScript tmpRoot
    set name [file tail $suite]
    set env(TACKY_SUITE) $name
    set env(TACKY_SUITE_DIR) [file dirname $suite]
    set env(TACKY_TMPDIR) [file join $tmpRoot [file rootname $name]]
    file delete -force $env(TACKY_TMPDIR)
    file mkdir $env(TACKY_TMPDIR)
    # tests/eventcheck.tcl, in the client suites alone.
    set env(TACKY_EVENT_SCRIPT) [expr {[file tail [file dirname $suite]] eq "client"
        && !([info exists env(TACKY_EVENT_CHECK)] && $env(TACKY_EVENT_CHECK) eq "0")
        ? [file join [file dirname [file dirname $suite]] eventcheck.tcl] : ""}]
    set ch [open [list | $tclsh $childScript 2>@1] r]
    fconfigure $ch -blocking 0 -encoding utf-8
    return $ch
}
while {[llength $queue] || [llength $running]} {
    while {[llength $queue] && [llength $running] < $jobs} {
        set suite [lindex $queue 0]; set queue [lrange $queue 1 end]
        lappend running [list $suite [spawn $suite] [clock milliseconds]]
        set out($suite) ""
    }
    set still {}
    foreach pair $running {
        lassign $pair suite ch t0
        append out($suite) [read $ch]
        if {[eof $ch]} {
            fconfigure $ch -blocking 1
            catch {close $ch}
            set took($suite) [expr {([clock milliseconds] - $t0) / 1000.0}]
            # On a rig, an hour long: how each suite went, as it ends.
            if {$integration} {
                set counts "no result"
                regexp -line {^@@DONE (\d+ \d+ \d+ \d+)$} $out($suite) -> counts
                set reds [lsort -unique [lmap {- red} \
                    [regexp -all -inline -line {^==== (\S+) FAILED$} $out($suite)] { set red }]]
                puts stderr "[clock format [clock seconds] -format %T] [file tail $suite]: $counts\
                    (total passed failed skipped), $took($suite) s [join $reds]"
            }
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
        if {[regexp {^@@EVENT (.*)$} $line -> gap]} { dict lappend eventGaps $gap $name }
        if {[regexp {^@@TIME (\d+) (.*)$} $line -> ms test]} {
            lappend testTimes [list $ms $name $test]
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
    puts [format "%-28s %4d tests  %4d passed  %4d failed  %6.1f s" $name $t $p $fl $took($suite)]
    # Only a suite that ran to its end, every test of it, has a time worth
    # starting by.
    if {$match eq ""} { dict set times [suiteKey $suite] $took($suite) }
}
file delete -force $childScript

# The times, merged into what the file holds now (another runner may have
# written it meanwhile) and put in place by a rename, never half-written.
if {[llength $suites] && [catch {
    set merged [timesRead $timesFile]
    foreach suite $suites {
        if {[info exists took($suite)] && [dict exists $times [suiteKey $suite]]} {
            dict set merged [suiteKey $suite] [dict get $times [suiteKey $suite]]
        }
    }
    file mkdir [file dirname $timesFile]
    set tmp $timesFile.[pid].[clock microseconds]
    set f [open $tmp w]
    dict for {k v} $merged { puts $f "$k\t$v" }
    close $f
    file rename -force $tmp $timesFile
} e]} {
    puts stderr "run.tcl: suite times not kept: $e"
}

if {$slowest > 0 && [llength $testTimes]} {
    puts "\nslowest tests:"
    foreach row [lrange [lsort -integer -index 0 -decreasing $testTimes] 0 $slowest-1] {
        lassign $row ms name test
        puts [format "  %8.1f s  %-28s %s" [expr {$ms / 1000.0}] $name $test]
    }
}

puts ""
puts "suites  [llength $suites] found, [llength $broken] would not load"
puts "total   $total"
puts "passed  $passed"
puts "failed  $failed"
puts "skipped $skipped"
if {[llength $offSuites]} {
    puts "\nsuites not run, their protocol not built ([llength $offSuites]; built: [join $builtProtocols { }]):"
    foreach o $offSuites { puts "  [lindex $o 0]: [join [lindex $o 1] { }]" }
}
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
if {[dict size $eventGaps]} {
    puts "\nevents told with what schema/tacky.schema.json does not have (tests/eventcheck.tcl):"
    foreach gap [lsort [dict keys $eventGaps]] {
        set in [lsort -unique [dict get $eventGaps $gap]]
        set more [expr {[llength $in] > 3 ? " and [expr {[llength $in] - 3}] more" : ""}]
        puts "  $gap  ([join [lrange $in 0 2] {, }]$more)"
    }
}
exit [expr {$failed > 0 || [llength $broken] > 0 || [dict size $eventGaps] > 0}]
