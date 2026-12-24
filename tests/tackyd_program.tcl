# dist/tackyd running programs (embed/tackyd_main.c): a script named on its
# command line, and a program attached to a copy of it, which is how a Tcl
# program on the tacky:: packages ships as one executable.
#
#   tclsh9.0 tests/tackyd_program.tcl path-to-tackyd path-to-tackyd-host
#
# tackyd-host is tackyd linked with an extension of the host's own
# (tests/tackyd_host.c, embed/tackyd.h).
#
# Covered: no script and no program is the usage and exit 2; a script runs
# with its arguments and finds the tacky:: packages and the extensions with
# nothing from the machine's Tcl; its exit status is the script's; a copy
# with a zip appended runs the zip's main.tcl from //zipfs:/main, every
# argument the program's (one that looks like an option too), sourcing its
# siblings; a zip without main.tcl leaves the copy a plain tackyd; a bare
# name runs the image's program of that name (stickers) unless a file of that
# name is there.

set bin [file normalize [lindex $argv 0]]
set dir [file join [file tempdir] tackyd-program-[pid]]
file mkdir $dir
set fails 0

proc check {name cond} {
    if {[uplevel 1 [list expr $cond]]} {
        puts "ok   $name"
    } else {
        puts "FAIL $name"
        incr ::fails
    }
}

# {status output} of running CMD, stderr folded into the output.
proc run {args} {
    set rc [catch {exec {*}$args 2>@1} out opts]
    set status 0
    if {$rc} {
        set code [dict get $opts -errorcode]
        set status [expr {[lindex $code 0] eq "CHILDSTATUS" ? [lindex $code 2] : -1}]
    }
    return [list $status $out]
}

proc write {path text} {
    file mkdir [file dirname $path]
    set f [open $path w]
    puts -nonewline $f $text
    close $f
}

# A copy of tackyd with the zip of DIR appended, made the way a program's
# build makes it: tackyd's own `zipfs mkzip`, then the bytes after the copy's.
proc program {out dir {from {}}} {
    if {$from eq ""} { set from $::bin }
    write $::dir/mkzip.tcl {lassign $argv out dir; zipfs mkzip $out $dir $dir}
    lassign [run $::bin $::dir/mkzip.tcl $out.zip $dir] status output
    if {$status != 0} { error "mkzip: $output" }
    file copy -force $from $out
    set o [open $out a]
    set z [open $out.zip r]
    fconfigure $o -translation binary
    fconfigure $z -translation binary
    fcopy $z $o
    close $z
    close $o
    file attributes $out -permissions 0755
    return $out
}

puts "-- no script"
lassign [run $bin] status out
check "usage and exit 2" {$status == 2 && [string match "usage:*" $out]}
lassign [run $bin -x] status out
check "an option is no script name" {$status == 2}

puts "-- a script"
write $dir/s.tcl {
    package require tacky::xmpp::component
    puts [list $argv [package present tacky::core] [tacky::core::json::object a 1] \
        [string match //zipfs:/libtacky/* [info library]] [llength [lsearch -all -not -glob $auto_path //zipfs:*]]]
}
lassign [run $bin $dir/s.tcl -data x y] status out
check "runs with its arguments" {$status == 0 && [lindex $out 0] eq {-data x y}}
check "the packages and extensions are the image's" {[lrange $out 1 2] eq {0.1 {{"a":1}}}}
check "the Tcl library is the image's, auto_path nothing outside it" {[lrange $out 3 4] eq {1 0}}
# A child interpreter (snit compiles its types in one) gets the image's Tcl
# library too, not an installed Tcl's: the build image has one, a shipped
# program's machine need not.
write $dir/child.tcl {
    interp create c
    puts [list [c eval {info library}] [info library]]
}
lassign [run $bin $dir/child.tcl] status out
check "a child interpreter finds the image's Tcl library" {$status == 0
    && [lindex $out 0] eq "//zipfs:/libtacky/tcl_library" && [lindex $out 0] eq [lindex $out 1]}
write $dir/e.tcl {exit 7}
check "the exit status is the script's" {[lindex [run $bin $dir/e.tcl] 0] == 7}

puts "-- a program"
write $dir/app/main.tcl {
    source [file join [file dirname [info script]] lib.tcl]
    puts [list $argv [info script] [helper]]
}
write $dir/app/lib.tcl {proc helper {} { return sibling }}
set prog [program $dir/prog $dir/app]
lassign [run $prog -data /var/lib/x --flag] status out
check "main.tcl runs with every argument" {$status == 0 && [lindex $out 0] eq {-data /var/lib/x --flag}}
check "from //zipfs:/main, its siblings beside it" {[lrange $out 1 2] eq {//zipfs:/main/main.tcl sibling}}
lassign [run $prog] status out
check "with none too" {$status == 0 && [lindex $out 0] eq {}}
write $dir/other/readme.txt "no main here"
set plain [program $dir/plain $dir/other]
lassign [run $plain $dir/s.tcl q] status out
check "a zip without main.tcl leaves a plain tackyd" {$status == 0 && [lindex $out 0] eq {q}}

puts "-- a program of the image: stickers"
lassign [run $bin stickers] status out
check "a bare name the image carries is that program (stickers: its usage, exit 2)" \
    {$status == 2 && [string match "usage: tackyd stickers publish*" $out]}
lassign [run $bin stickers publish -acc nobody -password p -dir $dir -name N] status out
check "tackyd stickers publish refuses an -acc that is no bare JID (exit 2)" \
    {$status == 2 && [string match "*-acc must be a bare JID*" $out]}
lassign [run $bin stickers publish -acc a@example.test -password p -dir $dir/none -name N] status out
check "and a -dir that is not there (exit 1, before any sign-in)" \
    {$status == 1 && [string match "*not a directory*" $out]}
file mkdir $dir/noimages
lassign [run $bin stickers publish -acc a@example.test -password p -dir $dir/noimages -name N] status out
check "and a -dir with no images (exit 1)" {$status == 1 && [string match "*no images*" $out]}
puts "-- the protocols built in, as the library's C entry tells them"
write $dir/protocols.tcl {
    package require tacky::core::build
    puts [::tacky::core::build::protocols]
    puts [expr {[::tacky::core::build::has chatmail] == [::tacky::core::build::has openpgp]}]
}
lassign [run $bin $dir/protocols.tcl] status out
check "a program of tackyd's has the protocols of the build, Delta Chat with OpenPGP" \
    {$status == 0 && "omemo" in [lindex [split $out \n] 0] && [lindex [split $out \n] 1] eq "1"}
puts "-- the no-XMPP OpenPGP package in a bare tackyd"
lassign [run $bin [file join [file dirname [file normalize [info script]]] tcl test_ox_package.tcl]] status out
check "tacky::xmpp::ox with tacky::crypto only: round trips (tests/tcl/test_ox_package.tcl)" \
    {$status == 0 && [string match "*, 0 failed" $out]}
if {$status != 0} { puts $out }
puts "-- the no-XMPP Delta Chat package in a bare tackyd"
lassign [run $bin [file join [file dirname [file normalize [info script]]] tcl test_chatmail_package.tcl]] status out
check "tacky::xmpp::chatmail with tacky::crypto only: round trips (tests/tcl/test_chatmail_package.tcl)" \
    {$status == 0 && [string match "*, 0 failed" $out]}
if {$status != 0} { puts $out }
lassign [run $bin directory] status out
check "directory is no program of the image" \
    {$status != 0 && [string match "*directory*" $out] && ![string match "usage:*" $out]}
lassign [run $bin nosuchprogram] status out
check "a bare name the image does not carry is a script name" {$status != 0 && [string match "*nosuchprogram*" $out]}
set old [pwd]
cd $dir
write $dir/stickers {puts "the file wins"}
lassign [run $bin stickers] status out
cd $old
check "a file of that name wins" {$status == 0 && $out eq "the file wins"}

puts "-- a host's own extension (embed/tackyd.h)"
set host [file normalize [lindex $argv 1]]
write $dir/host.tcl {
    package require tackydhost
    interp create child
    load {} Tackydhost child
    puts [list [tackydhost] [child eval {package provide tackydhost}] $argv]
}
lassign [run $host $dir/host.tcl a -b] status out
check "its package is there after the library's, for a child interpreter too" {$status == 0 && $out eq {0.1 1.0 {a -b}}}
lassign [run [program $dir/hostprog $dir/app $host] x] status out
check "with a program attached" {$status == 0 && [lindex $out 0] eq {x}}
lassign [run env TACKYD_HOST_FAIL=1 $host $dir/host.tcl] status out
check "an Init that fails is told" {$status != 0 && [string match "*the host's extension refuses*" $out]}
lassign [run $bin $dir/host.tcl] status out
check "plain tackyd has none of it" {$status != 0 && [string match "*tackydhost*" $out]}

file delete -force $dir
puts ""
if {$fails} { puts "$fails FAILED"; exit 1 }
puts "all ok"
