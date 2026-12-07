# lease.tcl - `tacky::xmpp::component::lease`, the lease that decides which
# of several instances of one component holds its XEP-0114 connection.
#
# ejabberd routes a component's domain to every stream connected for it (the
# local node's first, a random one among them per stanza), so a standby
# instance that is connected takes live traffic; Prosody refuses a second
# stream. One instance is active: the one holding the lease, a row (holder,
# expiry) in a store the instances share, renewed while it serves. The
# others poll it and connect only once they win it (README.md beside this
# file: The lease).
#
#   tacky::xmpp::component::lease new -backend B -command CB ?-holder ID?
#           ?-ttl 15000? ?-renew 5000? ?-poll MS? ?-handle H? ?-warm 0|1?
#           ?-clock CMD?                                     -> L
#       idle until `start`. -ttl is how long a holder owns the lease after
#       its last acquire or renew, -renew how often the holder renews it
#       (-ttl at least three times -renew), -poll how often a standby asks
#       for it (by default -renew). -holder names this instance (by default
#       host, pid and 8 random bytes). -handle is a tacky::xmpp::component
#       handle: connected on <Acquired> (after `warming H 1` under -warm 1),
#       closed on <Lost> before the event is delivered. -clock is a command
#       answering milliseconds (by default `clock milliseconds`).
#   tacky::xmpp::component::lease start L        poll for it from now on
#   tacky::xmpp::component::lease tick L         one step now (what the timers run)
#   tacky::xmpp::component::lease release L      give it up and stop polling
#   tacky::xmpp::component::lease status L       -> {state idle|standby|active
#                                        holder ID confirmed MS last_error TEXT}
#   tacky::xmpp::component::lease destroy L      release, close the backend, forget L
#
#   Events, `{*}CB L EVENT INFO` from the event loop (INFO a dict):
#     <Acquired> {holder ID}      this instance holds the lease: connect
#     <Lost> {holder ID reason R} it does not any more: close at once
#     <Standby> {holder ID}       another holds it (once per standby spell)
#
#   A holder stops believing it holds the lease when a renew answers lost,
#   or when, at a step, its renew is late by more than -ttl / 2 (the last
#   confirmed acquire or renew older than -renew + -ttl / 2: renews failing,
#   or the process stalled), which is still before the expiry the store
#   wrote (-ttl at least three times -renew).
#
#   The backends, command prefixes called as
#     {*}B acquire HOLDER TTL -> ok|held     ok also for the holder's own lease
#     {*}B renew HOLDER TTL   -> ok|lost     lost once it expired or is another's
#     {*}B release HOLDER                    only the holder's own
#     {*}B close                             (optional) at destroy
#   An error in a call is a failed step, kept as last_error.
#
#   tacky::xmpp::component::lease file PATH ?-clock CMD?           -> B
#       a file of one line (holder, expiry), for the instances of one host:
#       each call under a lock file made exclusively beside it (a dead
#       holder's broken after 10 s by one process alone), the file written
#       whole and renamed into place
#   tacky::xmpp::component::lease sqlite PATH ?-name default? ?-table component_lease?
#           ?-clock CMD?                                           -> B
#       a row of a SQLite table (its own connection, WAL, a busy timeout),
#       taken by one compare-and-set UPDATE

package require tacky::xmpp::component
package require tacky::crypto

namespace eval ::tacky::xmpp::component::lease {
    variable N 0
    variable Leases
    array set Leases {}
    variable Defaults {
        -backend "" -command "" -holder "" -ttl 15000 -renew 5000 -poll ""
        -handle "" -warm 0 -clock ""
    }
}

proc ::tacky::xmpp::component::lease::Arg {msg} {
    return -code error -level 2 -errorcode {TACKY COMPONENT ARG} $msg
}

proc ::tacky::xmpp::component::lease::Check {L} {
    variable Leases
    if {![info exists Leases($L)]} {
        return -code error -level 2 -errorcode {TACKY COMPONENT HANDLE} "no such lease: $L"
    }
}

proc ::tacky::xmpp::component::lease::G {L key} {
    variable Leases
    return [dict get $Leases($L) $key]
}

proc ::tacky::xmpp::component::lease::S {L key value} {
    variable Leases
    dict set Leases($L) $key $value
}

proc ::tacky::xmpp::component::lease::Now {L} {
    set c [G $L clock]
    if {$c eq ""} { return [tacky::clock milliseconds] }
    return [{*}$c]
}

proc ::tacky::xmpp::component::lease::Count {k v} {
    if {![string is entier -strict $v] || $v < 1} { Arg "$k: expected a positive integer but got \"$v\"" }
    return $v
}

# -- the public commands -----------------------------------------------------------

proc ::tacky::xmpp::component::lease::new {args} {
    variable N
    variable Leases
    variable Defaults
    if {[llength $args] % 2} {
        Arg "wrong # args: should be \"tacky::xmpp::component::lease new -backend B -command CB ?-option value ...?\""
    }
    set o $Defaults
    foreach {k v} $args {
        if {![dict exists $Defaults $k]} { Arg "unknown option $k" }
        dict set o $k $v
    }
    foreach k {-backend -command} {
        if {[dict get $o $k] eq ""} { Arg "$k is required" }
    }
    set ttl [Count -ttl [dict get $o -ttl]]
    set renew [Count -renew [dict get $o -renew]]
    if {$ttl < 3 * $renew} { Arg "-ttl must be at least three times -renew ($ttl < 3 * $renew)" }
    set poll [dict get $o -poll]
    if {$poll eq ""} { set poll $renew }
    set poll [Count -poll $poll]
    set warm [dict get $o -warm]
    if {![string is boolean -strict $warm]} { Arg "-warm: expected boolean value but got \"$warm\"" }
    set H [dict get $o -handle]
    if {$H ne ""} { tacky::xmpp::component status $H }
    set holder [dict get $o -holder]
    if {$holder eq ""} {
        set holder [info hostname]:[pid]:[binary encode hex [tacky::crypto::random 8]]
    }
    set L tackylease[incr N]
    set Leases($L) [dict create backend [dict get $o -backend] cmd [dict get $o -command] \
        holder $holder ttl $ttl renew $renew poll $poll handle $H warm [expr {$warm ? 1 : 0}] \
        clock [dict get $o -clock] state idle confirmed "" told 0 last_error "" \
        timer "" events {} deliver ""]
    return $L
}

proc ::tacky::xmpp::component::lease::start {L} {
    Check $L
    if {[G $L state] ne "idle"} return
    S $L state standby
    S $L told 0
    Schedule $L 0
    return
}

proc ::tacky::xmpp::component::lease::tick {L} {
    Check $L
    Step $L
    return
}

proc ::tacky::xmpp::component::lease::release {L} {
    Check $L
    Unschedule $L
    set was [G $L state]
    S $L state idle
    if {$was eq "active"} {
        if {[catch {{*}[G $L backend] release [G $L holder]} err]} { S $L last_error $err }
        Close $L
        Emit $L <Lost> [dict create holder [G $L holder] reason released]
    }
    return
}

proc ::tacky::xmpp::component::lease::status {L} {
    Check $L
    set c [G $L confirmed]
    if {$c ne ""} { set c [expr {[Now $L] - $c}] }
    return [dict create state [G $L state] holder [G $L holder] confirmed $c \
        last_error [G $L last_error]]
}

proc ::tacky::xmpp::component::lease::destroy {L} {
    variable Leases
    Check $L
    if {[G $L state] eq "active"} {
        catch {{*}[G $L backend] release [G $L holder]}
        Close $L
    }
    Unschedule $L
    if {[G $L deliver] ne ""} { tacky::clock after cancel [G $L deliver] }
    catch {{*}[G $L backend] close}
    unset Leases($L)
    return
}

# -- the steps -----------------------------------------------------------------------

proc ::tacky::xmpp::component::lease::Schedule {L ms} {
    Unschedule $L
    S $L timer [tacky::clock after $ms [list ::tacky::xmpp::component::lease::Fire $L]]
}

proc ::tacky::xmpp::component::lease::Unschedule {L} {
    set t [G $L timer]
    if {$t ne ""} { tacky::clock after cancel $t }
    S $L timer ""
}

proc ::tacky::xmpp::component::lease::Fire {L} {
    variable Leases
    if {![info exists Leases($L)]} return
    S $L timer ""
    Step $L
}

proc ::tacky::xmpp::component::lease::Step {L} {
    Unschedule $L
    set b [G $L backend]
    set holder [G $L holder]
    set ttl [G $L ttl]
    switch -- [G $L state] {
        idle return
        active {
            set now [Now $L]
            set age [expr {$now - [G $L confirmed]}]
            if {$age > [G $L renew] + $ttl / 2} {
                # Too late to be sure: another may have taken it already.
                catch {{*}$b release $holder}
                Lose $L "no renew confirmed for $age ms"
                return
            }
            if {[catch {{*}$b renew $holder $ttl} r]} {
                S $L last_error $r
                Schedule $L [expr {max(1, [G $L renew] / 4)}]
                return
            }
            if {$r eq "ok"} {
                S $L confirmed $now
                Schedule $L [G $L renew]
                return
            }
            if {$r ne "lost"} { S $L last_error "renew answered \"$r\"" }
            Lose $L "the lease expired or was taken"
        }
        standby {
            set now [Now $L]
            if {[catch {{*}$b acquire $holder $ttl} r]} {
                S $L last_error $r
                Schedule $L [G $L poll]
                return
            }
            if {$r eq "ok"} {
                S $L state active
                S $L confirmed $now
                S $L told 0
                Schedule $L [G $L renew]
                set H [G $L handle]
                if {$H ne ""} {
                    if {[G $L warm]} { catch {tacky::xmpp::component warming $H 1} }
                    if {[catch {tacky::xmpp::component connect $H} err]} { S $L last_error $err }
                }
                Emit $L <Acquired> [dict create holder $holder]
                return
            }
            if {$r ne "held"} { S $L last_error "acquire answered \"$r\"" }
            if {![G $L told]} {
                S $L told 1
                Emit $L <Standby> [dict create holder $holder]
            }
            Schedule $L [G $L poll]
        }
    }
}

# No longer the holder: the handle closed now, the host told, polling again.
proc ::tacky::xmpp::component::lease::Lose {L reason} {
    S $L state standby
    S $L confirmed ""
    S $L told 0
    Close $L
    Emit $L <Lost> [dict create holder [G $L holder] reason $reason]
    Schedule $L [G $L poll]
}

proc ::tacky::xmpp::component::lease::Close {L} {
    set H [G $L handle]
    if {$H ne ""} {
        if {[catch {tacky::xmpp::component close $H} err]} { S $L last_error $err }
    }
}

# -- events --------------------------------------------------------------------------

proc ::tacky::xmpp::component::lease::Emit {L event info} {
    variable Leases
    dict lappend Leases($L) events [list $event $info]
    if {[G $L deliver] eq ""} {
        S $L deliver [tacky::clock after 0 [list ::tacky::xmpp::component::lease::Deliver $L]]
    }
}

proc ::tacky::xmpp::component::lease::Deliver {L} {
    variable Leases
    if {![info exists Leases($L)]} return
    S $L deliver ""
    # Read through a cursor (ehead), as component.tcl's Deliver: a pop held
    # the queue while the event was delivered, and each event queued
    # meanwhile copied the rest of it.
    while {[info exists Leases($L)]} {
        set i [dict getdef $Leases($L) ehead 0]
        if {$i >= [llength [G $L events]]} {
            S $L events {}
            S $L ehead 0
            return
        }
        set item [lindex [G $L events] $i]
        incr i
        if {$i >= 64 && 2 * $i >= [llength [G $L events]]} {
            S $L events [lrange [G $L events] $i end]
            set i 0
        }
        S $L ehead $i
        lassign $item event info
        if {[catch {{*}[G $L cmd] $L $event $info} msg opts]} {
            catch {{*}[interp bgerror {}] $msg $opts}
        }
    }
}

# -- the file backend ----------------------------------------------------------------

proc ::tacky::xmpp::component::lease::file {path args} {
    set clk ""
    foreach {k v} $args {
        switch -- $k {
            -clock { set clk $v }
            default { Arg "unknown option $k" }
        }
    }
    if {$path eq ""} { Arg "file: a path is required" }
    return [list ::tacky::xmpp::component::lease::File $path $clk]
}

proc ::tacky::xmpp::component::lease::Clock {clk} {
    if {$clk eq ""} { return [tacky::clock milliseconds] }
    return [{*}$clk]
}

# The lock beside PATH, made exclusively and holding a token of its own;
# answers {LOCK TOKEN} for Unlock. One older than 10 s is a dead holder's
# and broken, without a check-then-delete race between processes: the
# lock is read (its token, then its age, so both are of one file), and
# only the breaker whose hard link of it under a name made of that token
# and age is first may delete it, once the link proves it is still that
# file; the others wait for the lock as for a live one. A link left by a
# breaker that died is removed after 10 s.
proc ::tacky::xmpp::component::lease::Lock {path} {
    set lock $path.lock
    set token [pid].[binary encode hex [tacky::crypto::random 8]]
    for {set i 0} {$i < 500} {incr i} {
        if {![catch {::open $lock {WRONLY CREAT EXCL}} ch]} {
            puts -nonewline $ch $token
            ::close $ch
            return [list $lock $token]
        }
        set seen [ReadLock $lock]
        if {![catch {::file mtime $lock} m] && [tacky::clock seconds] - $m > 10} {
            set claim $lock.break.[string range [binary encode hex $seen] 0 63].$m
            if {![catch {::file link -hard $claim $lock}]} {
                if {[ReadLock $claim] eq $seen && ![catch {::file mtime $claim} cm] && $cm == $m} {
                    catch {::file delete $lock}
                }
                catch {::file delete $claim}
                continue
            }
            # another breaker is at it; one that died left its link
            if {![catch {::file stat $claim st}] && [tacky::clock seconds] - $st(ctime) > 10} {
                catch {::file delete $claim}
            }
        }
        tacky::clock after 2
    }
    error "the lease file $path is locked"
}

# What the lock file LOCK holds, "" when it is gone or unreadable.
proc ::tacky::xmpp::component::lease::ReadLock {lock} {
    if {[catch {
        set ch [::open $lock r]
        try { read $ch } finally { ::close $ch }
    } s]} { return "" }
    return $s
}

# The lock Lock answered given up: deleted only while it is still ours
# (a lock broken as stale and taken by another is that one's).
proc ::tacky::xmpp::component::lease::Unlock {held} {
    lassign $held lock token
    if {[ReadLock $lock] eq $token} { catch {::file delete $lock} }
}

proc ::tacky::xmpp::component::lease::File {path clk op args} {
    if {$op eq "close"} return
    set holder [lindex $args 0]
    set ttl [lindex $args 1]
    set held [Lock $path]
    try {
        set now [Clock $clk]
        set cur ""
        set exp 0
        if {[::file exists $path]} {
            set ch [::open $path r]
            set line [string trim [read $ch]]
            ::close $ch
            if {[string is list $line] && [llength $line] == 2
                    && [string is entier -strict [lindex $line 1]]} {
                lassign $line cur exp
            }
        }
        switch -- $op {
            acquire {
                if {$cur ne "" && $cur ne $holder && $exp > $now} { return held }
                Write $path [list $holder [expr {$now + $ttl}]]
                return ok
            }
            renew {
                if {$cur ne $holder || $exp <= $now} { return lost }
                Write $path [list $holder [expr {$now + $ttl}]]
                return ok
            }
            release {
                if {$cur eq $holder} { ::file delete $path }
                return
            }
            default { error "lease file: unknown operation \"$op\"" }
        }
    } finally {
        Unlock $held
    }
}

proc ::tacky::xmpp::component::lease::Write {path line} {
    set tmp $path.[pid].tmp
    set ch [::open $tmp w]
    puts $ch $line
    ::close $ch
    ::file rename -force $tmp $path
}

# -- the SQLite backend --------------------------------------------------------------

proc ::tacky::xmpp::component::lease::sqlite {path args} {
    variable N
    set name default
    set table component_lease
    set clk ""
    foreach {k v} $args {
        switch -- $k {
            -name { set name $v }
            -table { set table $v }
            -clock { set clk $v }
            default { Arg "unknown option $k" }
        }
    }
    if {![regexp {^[A-Za-z_][A-Za-z0-9_]*$} $table]} { Arg "-table must be an SQL identifier, not \"$table\"" }
    package require sqlite3
    set db ::tacky::xmpp::component::lease::db[incr N]
    sqlite3 $db $path
    $db timeout 5000
    $db eval "PRAGMA journal_mode = WAL;
        CREATE TABLE IF NOT EXISTS $table (
            name TEXT PRIMARY KEY,
            holder TEXT NOT NULL,
            expires INTEGER NOT NULL)"
    return [list ::tacky::xmpp::component::lease::Sqlite $db $table $name $clk]
}

proc ::tacky::xmpp::component::lease::Sqlite {db table name clk op args} {
    if {$op eq "close"} {
        $db close
        return
    }
    set holder [lindex $args 0]
    set ttl [lindex $args 1]
    set now [Clock $clk]
    if {$ttl ne ""} { set exp [expr {$now + $ttl}] }
    switch -- $op {
        acquire {
            $db eval "INSERT OR IGNORE INTO $table (name, holder, expires) VALUES (:name, '', 0)"
            $db eval "UPDATE $table SET holder = :holder, expires = :exp
                WHERE name = :name AND (holder = :holder OR expires <= :now)"
            return [expr {[$db changes] == 1 ? "ok" : "held"}]
        }
        renew {
            $db eval "UPDATE $table SET expires = :exp
                WHERE name = :name AND holder = :holder AND expires > :now"
            return [expr {[$db changes] == 1 ? "ok" : "lost"}]
        }
        release {
            $db eval "UPDATE $table SET holder = '', expires = 0
                WHERE name = :name AND holder = :holder"
            return
        }
        default { error "lease sqlite: unknown operation \"$op\"" }
    }
}

namespace eval ::tacky::xmpp::component::lease {
    namespace ensemble create -command ::tacky::xmpp::component::lease \
        -map {new new start start tick tick release release status status destroy destroy
              file file sqlite sqlite}
}

package provide tacky::xmpp::component::lease 0.1
