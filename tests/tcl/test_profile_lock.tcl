# One live backend per profile directory, enforced across processes. Run from
# anywhere:
#   tclsh9.0 another-tacky/tests/tcl/test_profile_lock.tcl
#
# What is being defended is in ext/keyring/keyring.c: a profile holds
# the account's XMPP resource, so two hosts on one directory bind the same full
# JID and the server drops one of them -- and backend's answer to <conflict/>,
# reroll_resource, cannot break the tie, because it persists the new resource
# into the store the rival reads it from. They knock each other offline for as
# long as both run, so the collision has to be refused rather than recovered.
set root [file normalize [file join [file dirname [info script]] .. ..]]
lappend auto_path [file join $root tacky] [file join $root tacky stubs] \
                  {*}[glob -nocomplain -type d [file join $root _build/ext *]]
package require tacky::xmpp::client
package require tacky::keyring::native

set ::events {}
proc tacky {sub args} {
    if {$sub eq "emit"} { lappend ::events $args }
    return
}

set fails 0
proc check {name cond} {
    if {[uplevel 1 [list expr $cond]]} { puts "ok   $name" } else { puts "FAIL $name"; incr ::fails }
}

set dir [file join /tmp backend-lock-[pid]]
file delete -force -- $dir
file mkdir $dir

# A separate process that tries to take the lock once and reports what
# happened: the symbolic error name, or OK. Separate because the whole point is
# a lock the operating system holds against other processes.
proc childTry {dir} {
    global root
    set f [file join $dir try.tcl]
    set fh [open $f w]
    puts $fh [string map [list @ROOT@ $root @DIR@ $dir] {
        lappend auto_path [file join {@ROOT@} tacky] [file join {@ROOT@} tacky stubs] \
            {*}[glob -nocomplain -type d [file join {@ROOT@} _build/ext *]]
        package require tacky::keyring::native
        if {[catch {::tacky::keyring::native::lock_profile {@DIR@} rival} e opts]} {
            puts [lindex [dict get $opts -errorcode] 3]
        } else {
            puts OK
        }
    }]
    close $fh
    return [string trim [exec [info nameofexecutable] $f]]
}

# A process that takes the lock, says so, and then waits to be killed. Used to
# show that the lock dies with its holder.
proc childHold {dir} {
    global root
    set f [file join $dir hold.tcl]
    set fh [open $f w]
    puts $fh [string map [list @ROOT@ $root @DIR@ $dir] {
        lappend auto_path [file join {@ROOT@} tacky] [file join {@ROOT@} tacky stubs] \
            {*}[glob -nocomplain -type d [file join {@ROOT@} _build/ext *]]
        package require tacky::keyring::native
        ::tacky::keyring::native::lock_profile {@DIR@} holder
        set fh [open [file join {@DIR@} held] w]; close $fh
        vwait forever
    }]
    close $fh
    set pid [exec [info nameofexecutable] $f &]
    for {set i 0} {$i < 200} {incr i} {
        if {[file exists [file join $dir held]]} { return $pid }
        after 25
    }
    error "child never took the lock"
}

# --- the bare lock ------------------------------------------------------

check "a free profile locks" {[childTry $dir] eq "OK"}

set h [::tacky::keyring::native::lock_profile $dir parent]
check "a held profile is refused" {[childTry $dir] eq "LOCK_HELD"}
check "and the refusal names the holder" {
    [catch {::tacky::keyring::native::lock_profile $dir second} e] && [string match "*parent (pid [pid])*" $e]
}
::tacky::keyring::native::unlock_profile $h
check "and frees on unlock" {[childTry $dir] eq "OK"}

# --- the property a pidfile would not have ------------------------------
#
# SIGKILL leaves no chance to clean up. The kernel drops the lock anyway, so
# there is no stale state to detect and no recovery path to get wrong.

file delete -force -- [file join $dir held]
set pid [childHold $dir]
check "a live holder is refused" {[childTry $dir] eq "LOCK_HELD"}
exec kill -9 $pid
for {set i 0} {$i < 200 && [childTry $dir] ne "OK"} {incr i} { after 25 }
check "SIGKILL leaves no stale lock" {[childTry $dir] eq "OK"}

# --- through backend -------------------------------------------------------

tacky_type create ::t -media-backend remote -config-dir $dir -data-dir $dir -cache-dir $dir
check "backend holds its profile" {[childTry $dir] eq "LOCK_HELD"}
check "a second backend on it is refused" {
    [catch {tacky_type create ::t2 -media-backend remote -config-dir $dir -data-dir $dir -cache-dir $dir} e]
        && [string match "*already open*" $e]
}
t destroy
check "and releases it on destroy" {[childTry $dir] eq "OK"}

# A transient session has no profile to guard and must not trip over the lock.
tacky_type create ::t3 -media-backend remote
check "a transient backend needs no lock" {[info commands ::t3] ne ""}
t3 destroy

file delete -force -- $dir
puts ""
if {$fails} { puts "$fails FAILED"; exit 1 }
puts "all ok"
