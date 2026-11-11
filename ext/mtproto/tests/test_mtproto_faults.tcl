# The tackymtproto extension's answers to what no input makes tacky-mtproto
# say: a panic caught below is INTERNAL, never a key mismatch or a bad
# group. Run under tests/c/fault_shim.c, which answers a call named in
# ::env(TACKY_FAULT) without calling the real one (deps.mk test-mtproto).
# These were test_crypto_faults.tcl's MTProto cases until 1.3.
#
#   LD_PRELOAD=libtackyfault.so tclsh9.0 test_mtproto_faults.tcl /path/to/_build/ext/mtproto
set extdir [file normalize [lindex $argv 0]]
lappend auto_path $extdir
package require tacky::mtproto 0.1

set fails 0
proc check {name cond} {
    if {[uplevel 1 [list expr $cond]]} { puts "ok   $name" } else { puts "FAIL $name"; incr ::fails }
}
# {errorcode message} of a script run under TACKY_FAULT=SPEC; {} when it
# did not raise.
proc faulted {spec script} {
    set ::env(TACKY_FAULT) $spec
    set rc [catch [list uplevel 1 $script] msg opts]
    unset ::env(TACKY_FAULT)
    return [expr {$rc ? [list [dict get $opts -errorcode] $msg] : {}}]
}
set INTERNAL {TACKY tacky::mtproto 4 INTERNAL}

set mkey [string repeat k 256]
set msealed [tacky::mtproto::seal $mkey 0 "a TL object"]
puts "-- a panic below the boundary is no forgery"
check "open: a caught panic is INTERNAL, not a key mismatch" {[faulted tacky_mtproto_open=-6 {tacky::mtproto::open $mkey 0 [string range $msealed 0 15] [string range $msealed 16 end]}] eq [list $INTERNAL "opening failed: internal error (tacky-mtproto code -6)"]}
check "dh_check: a caught panic is INTERNAL, not a bad group" {[lindex [faulted tacky_mtproto_dh_check=-6 {tacky::mtproto::dh_check $mkey 3}] 0] eq $INTERNAL}

puts "-- and all of it works again"
check "open answers" {[tacky::mtproto::open $mkey 0 [string range $msealed 0 15] [string range $msealed 16 end]] eq "a TL object"}

puts ""
if {$fails} { puts "$fails FAILED"; exit 1 }
puts "all ok"
