# trust.tcl -- run by an OLD tree on an installation fill.tcl made: verify
# every own device of juliet's that is no harness peer (the other
# installation of the two-device scenario), against the server state in
# DIR, which it writes back.   tclsh9.0 /upgrade/trust.tcl DIR
source [file join [file dirname [info script]] common.tcl]
source [file join [file dirname [info script]] peers.tcl]
source [file join [file dirname [info script]] snapshot.tcl]
lassign $::UPG_ARGV DIR
srv_load $DIR
boot_backend $DIR
tacky storage unlock -key [string repeat 1 32] -mainKey [string repeat 2 32]
foreach acc $::ACCS { up $acc }
settle 20
foreach d [lindex [try_call omemo own_devices -acc $::JUL] 1] {
    set dev [dict get $d device]
    if {[dict get $d this] || $dev in [list $::JDEV_VERIFIED $::JDEV_UNDECIDED $::JDEV_DECLINED]} continue
    if {[catch {acall omemo trust -acc $::JUL -jid $::JUL -device $dev -state trusted} e]} {
        upg_log "trust $dev failed: $e"
    } else { upg_log "verified the other installation's device $dev" }
}
settle
# The manifest again, now that the other device is verified here.
set m [read_manifest $DIR]
dict set m acc.$::JUL omemo [snap_omemo $::JUL]
write_manifest $DIR $m
srv_save $DIR
tacky destroy
exit 0
