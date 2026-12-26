# shut.tcl DIR -- the old tree again, on a split store, with the device's key
# alone: the call tier. What comes to juliet then is sealed into accounts.db,
# told of (and, since 1.5, that written down), and the process is killed.
source [file join [file dirname [info script]] server.tcl]
lassign $::UPG_ARGV DIR
world_load $DIR
world_backend $DIR
tacky storage unlock -key [string repeat 1 32]
upg_log "shut: [tacky storage status], tier [[client_of $::JUL] tier]"
world_up [list $::JUL] 1500
set ::Heard {}
line $::TYB "to the shut store, one"
line $::TYB "to the shut store, two"
run 800
dict set ::Notes locked {"to the shut store, one" "to the shut store, two"}
dict set ::Notes sealed [llength [lsearch -all -index 1 $::Heard <Sealed>]]
upg_log "told while shut: [dict get $::Notes sealed]"
world_save $DIR
exit 0
