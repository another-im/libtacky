# TURN credentials in the ICE URL, as tacky's extdisco builds them.
#
#   TACKY_WEBRTC_DUMMY_AUDIO=1 tclsh tests/ice_servers.tcl ?lib?
set tackyLib [expr {[info exists env(TACKY_LIB)] ? $env(TACKY_LIB)
    : [file join [file dirname [file dirname [file dirname [file normalize [info script]]]]] .. tacky_t lib]}]
lappend auto_path $tackyLib
package require tackymedia
set here [file dirname [file normalize [info script]]]
load [expr {$argc ? [lindex $argv 0] : [file join [file dirname $here] build libtacky_webrtc.so]}] Tackymediawebrtc
::tacky::media open webrtc
set failures 0
foreach {name servers} {
    stun-only   {stun:192.0.2.1:3478}
    turn-creds  {stun:192.0.2.1:3478 turn:1789622312%3Aabc:c2VjcmV0%2B%2F%3D@192.0.2.1:3478?transport=udp}
    ipv6        {stun:[2001:db8::1]:3478 turn:u:p@[2001:db8::1]:3478?transport=udp}
    turns-creds {turns:user%40example:pa%3Ass@turn.example.com:5349?transport=tcp}
} {
    if {[catch {::tacky::media createPeer p-$name -command {apply {{d} {}}} -ice-servers $servers} err]} {
        puts "FAIL $name: $err"
        incr failures
    } else {
        puts "ok   $name"
        ::tacky::media closePeer p-$name
    }
}
::tacky::media close
exit $failures
