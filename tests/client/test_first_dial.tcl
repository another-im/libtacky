package require tcltest
namespace import ::tcltest::*
package require tacky::driver
package require tacky::xmpp::client

# What may make an account's first connection, counted by a listener in the
# server's place:
#
#   `conn set_online 0`  a word about the network, which a system can say
#                        wrongly: it holds back no dial the host asks for. One
#                        that fails is tried again by the offline hold's short
#                        steps (session/liveness.tcl OFFLINE_HOLD), away too.
#   a disabled account   no road dials it before `account enable`, however
#                        long: what `storage import -enable 0` restores.

set ::fd_argon2 $::tacky_backup::Argon2
set ::tacky_backup::Argon2 {m 8 t 1 p 1}
set fd_acc me@capulet.lit
set fd_off off@capulet.lit
set fd_key [string repeat k 32]
set fd_main [string repeat m 32]

proc ::tacky {args} {}

proc fd_accept {sock args} {
    incr ::fd_hits
    # Held open and never answered, one dial is one connection; hung up on,
    # the dial has failed.
    if {$::fd_hangup} { close $sock } else { lappend ::fd_open $sock }
}
proc fd_install {} {
    set at [file join $::fd_root i[incr ::fd_n]]
    set ::fd_at $at
    fd_start
}
proc fd_start {} {
    tacky_type create ::t -media-backend remote -transient 0 -config-dir $::fd_at/c \
        -data-dir $::fd_at/d -cache-dir $::fd_at/k
}
# The endpoint every account here has.
proc fd_way {} { list -host 127.0.0.1 -port $::fd_port }

# A plain backup of an enabled account and a disabled one.
proc fd_backup {} {
    set path [file join $::fd_root backup]
    set f [open $path w]
    puts -nonewline $f "<server-data xmlns='urn:xmpp:pie:0'><host jid='capulet.lit'>"
    foreach {name on} {me true off false} {
        puts -nonewline $f "<user name='$name' password='pw'><client xmlns='https://ns.another.im/pie/0'><account enabled='$on' host='127.0.0.1' port='$::fd_port'/></client></user>"
    }
    puts -nonewline $f "</host></server-data>"
    close $f
    return $path
}

# The connections the listener has seen once the loop ran for MS.
proc fd_hits {{ms 250}} {
    after $ms {set ::fd_tick 1}; vwait ::fd_tick
    return $::fd_hits
}
# The same, waiting up to ten seconds for the first.
proc fd_dialled {} {
    set until [expr {[clock milliseconds] + 10000}]
    while {!$::fd_hits && [clock milliseconds] < $until} { fd_hits 20 }
    return [expr {$::fd_hits > 0}]
}
# The same for the first failure to be waited out: the session is offline.
proc fd_failed {} {
    set until [expr {[clock milliseconds] + 10000}]
    while {[[t client $::fd_acc] conn state] ne "offline" && [clock milliseconds] < $until} { fd_hits 20 }
    return [[t client $::fd_acc] conn state]
}
# The sessions' clock moved on, and every deadline looked at.
proc fd_later {ms} {
    incr ::fd_shift $ms
    ::tacky::xmpp::session::liveness::TickAll
}

set fd_setup {
    set ::fd_root [file tempdir]
    set ::fd_n 0; set ::fd_hits 0; set ::fd_open {}; set ::fd_shift 0
    set ::fd_hangup 0
    set fd_server [socket -server fd_accept -myaddr 127.0.0.1 0]
    set ::fd_port [lindex [fconfigure $fd_server -sockname] 2]
    rename ::tacky::xmpp::session::liveness::Now ::fd_now
    proc ::tacky::xmpp::session::liveness::Now {} { expr {[::fd_now] + $::fd_shift} }
}
set fd_cleanup {
    catch {::t destroy}
    rename ::tacky::xmpp::session::liveness::Now {}
    rename ::fd_now ::tacky::xmpp::session::liveness::Now
    foreach s [list $fd_server {*}$::fd_open] { catch {close $s} }
    file delete -force $::fd_root
}

# -- the roads -------------------------------------------------------------------
#
# Each leaves ::t with an enabled account that road made or woke, `conn
# set_online 0` having been said before it.

proc fd_road_import {} {
    fd_install
    t conn set_online -online 0
    t storage import -path [fd_backup] -passphrase pw
}
proc fd_road_enable {} {
    fd_install
    t conn set_online -online 0
    t account add -acc $::fd_acc -password pw {*}[fd_way]
    t account enable -acc $::fd_acc
}
proc fd_road_add {} {
    fd_install
    t conn set_online -online 0
    t account add -acc $::fd_acc -password pw {*}[fd_way] -enabled 1
}
# The client is there already, off, when the word is said.
proc fd_road_built {} {
    fd_install
    t account add -acc $::fd_acc -password pw {*}[fd_way]
    t client $::fd_acc
    t conn set_online -online 0
    t account enable -acc $::fd_acc
}
proc fd_road_disconnected {} {
    fd_install
    t account add -acc $::fd_acc -password pw {*}[fd_way]
    t account disconnect -acc $::fd_acc
    t client $::fd_acc
    t conn set_online -online 0
    t account set -acc $::fd_acc -enabled 1
    t account connect -acc $::fd_acc
}
proc fd_road_uri {} {
    fd_install
    t conn set_online -online 0
    t account add -acc $::fd_acc -password pw {*}[fd_way] -enabled 1
    t account add_from_uri -uri "xmpp:$::fd_acc?login;token=t;ua=7a0c4b52-9c0f-4c4e-9a63-3b1f6f0f2f11;mech=HT-SHA-256-NONE"
}
proc fd_road_resume {} {
    fd_install
    t account add -acc $::fd_acc -password pw {*}[fd_way]
    t conn set_online -online 0
    t account enable -acc $::fd_acc
    t conn suspend
    t conn resume
}
proc fd_locked {split} {
    fd_install
    t storage encrypt -passphrase pw
    t storage set_device_key -key $::fd_key
    t account add -acc $::fd_acc -password pw {*}[fd_way]
    if {$split} { t storage split -passphrase pw -mainKey $::fd_main }
    t conn set_online -online 0
    t account enable -acc $::fd_acc
    t destroy
    fd_start
    t conn set_online -online 0
}
proc fd_road_unlock {} {
    fd_locked 0
    t storage unlock -passphrase pw
}
proc fd_road_call_tier {} {
    fd_locked 1
    t storage unlock -key $::fd_key
    if {[t storage state] ne "call"} { error "not the call tier: [t storage state]" }
}
proc fd_road_main_tier {} {
    fd_road_call_tier
    t storage unlock -passphrase pw
    if {[t storage state] ne "unlocked"} { error "not unlocked: [t storage state]" }
}

foreach {road what} {
    import       {a restored account}
    enable       {an account added, then enabled}
    add          {an account added enabled}
    built        {an account enabled whose client was there, disabled, when the word was said}
    disconnected {an account back from `account disconnect`}
    uri          {an enabled account linked again}
    resume       {a suspended account resumed}
    unlock       {a locked store's accounts}
    call_tier    {the call tier's start}
    main_tier    {the main tier opened over the call tier}
} {
    test first-dial-no-network-$road "$what dials at once though the host said there is no network; a dial that fails waits offline and goes again after five seconds" \
        -setup $fd_setup -cleanup $fd_cleanup -body {
            set ::fd_hangup 1
            fd_road_$road
            set out [list [fd_dialled] [fd_failed]]
            set ::fd_hits 0
            fd_later 4000
            lappend out [fd_hits]
            fd_later 1500
            lappend out [fd_dialled]
        } -result {1 offline 0 1}
}

test first-dial-failed-steps {an account that never connected, the user away and the host's word 0 (a process a push woke), tries again after 5, 10, 20 and 60 seconds, not after ten minutes} \
    -setup $fd_setup -cleanup $fd_cleanup -body {
        set ::fd_hangup 1
        fd_install
        t conn set_active -active 0
        t conn set_online -online 0
        t storage import -path [fd_backup] -passphrase pw
        set out [list [fd_dialled] [fd_failed]]
        foreach step {5000 10000 20000 60000 60000} {
            set ::fd_hits 0
            fd_later [expr {$step - 1000}]
            lappend out [fd_hits 150]
            fd_later 1200
            lappend out [fd_dialled]
            fd_failed
        }
        set out
    } -result {1 offline 0 1 0 1 0 1 0 1 0 1}

test first-dial-asked-again {`account connect` while a failed first dial waits goes at once} \
    -setup $fd_setup -cleanup $fd_cleanup -body {
        set ::fd_hangup 1
        fd_road_enable
        set out [list [fd_dialled] [fd_failed]]
        set ::fd_hits 0
        t account connect -acc $fd_acc
        lappend out [fd_dialled]
    } -result {1 offline 1}

test first-dial-network-back {`conn set_online 1` ends the wait of a failed first dial} \
    -setup $fd_setup -cleanup $fd_cleanup -body {
        set ::fd_hangup 1
        fd_road_import
        set out [list [fd_dialled] [fd_failed]]
        set ::fd_hits 0
        t conn set_online -online 1
        lappend out [fd_dialled]
    } -result {1 offline 1}

# -- a disabled account -------------------------------------------------------------

test first-dial-import-default {`storage import` connects the enabled accounts as it did, and names them; -enable 1 says the same} \
    -setup $fd_setup -cleanup $fd_cleanup -body {
        set out {}
        foreach enable {{} {-enable 1}} {
            set ::fd_hits 0
            fd_install
            set r [t storage import -path [fd_backup] -passphrase pw {*}$enable]
            lappend out [fd_dialled] [dict get $r enabled] [t account list -enabled 1] [lsort [dict get $r accounts]]
            t destroy
        }
        set out
    } -result {1 me@capulet.lit me@capulet.lit {me@capulet.lit off@capulet.lit} 1 me@capulet.lit me@capulet.lit {me@capulet.lit off@capulet.lit}}

test first-dial-import-disabled {`storage import -enable 0` restores every account disabled and names those the backup had enabled; no road dials one before `account enable`} \
    -setup $fd_setup -cleanup $fd_cleanup -body {
        fd_install
        set r [t storage import -path [fd_backup] -passphrase pw -enable 0]
        set out [list [dict get $r enabled] [t account list -enabled 1] [fd_hits]]
        foreach step {
            {fd_later 61000}
            {t conn set_online -online 0}
            {t conn set_online -online 1}
            {t conn network_changed}
            {t conn network_changed -acc $::fd_acc}
            {t conn suspend}
            {t conn resume}
            {t conn resume -acc $::fd_acc}
            {t conn set_active -active 0}
            {t conn set_active -active 1}
            {t account set -acc $::fd_acc -host 127.0.0.1}
            {catch {t account connect -acc $::fd_acc}}
            {t storage lock}
            {t storage unlock -passphrase pw}
            {t conn set_online -online 1}
            {fd_later 700000}
            {t destroy; fd_start; t storage unlock -passphrase pw}
            {t conn network_changed}
            {fd_later 700000}
        } {
            eval $step
            if {[fd_hits 60]} { lappend out "dialled after: $step"; break }
        }
        lappend out [t account list -enabled 1]
        t account enable -acc $fd_acc
        lappend out [fd_dialled] [t account list -enabled 1]
    } -result {me@capulet.lit {} 0 {} 1 me@capulet.lit}

test first-dial-import-enable-value {-enable wants a boolean, and says so before anything changes} \
    -setup $fd_setup -cleanup $fd_cleanup -body {
        fd_install
        list [catch {t storage import -path [fd_backup] -passphrase pw -enable maybe} err] $err \
            [t storage status] [t account list] [fd_hits]
    } -result {1 {-enable must be a boolean, got "maybe"} plaintext {} 0}

test first-dial-uri-new {`account add_from_uri` leaves a new account disabled: nothing dials it before `account enable`} \
    -setup $fd_setup -cleanup $fd_cleanup -body {
        fd_install
        t account add_from_uri -uri "xmpp:$fd_acc?login;token=t;ua=7a0c4b52-9c0f-4c4e-9a63-3b1f6f0f2f11;mech=HT-SHA-256-NONE"
        t account set -acc $fd_acc {*}[fd_way]
        t conn set_online -online 1
        t conn network_changed
        t conn resume
        fd_later 700000
        set out [list [t account list -enabled 1] [fd_hits]]
        t account enable -acc $fd_acc
        lappend out [fd_dialled]
    } -result {{} 0 1}

rename ::tacky {}
set ::tacky_backup::Argon2 $::fd_argon2
cleanupTests
