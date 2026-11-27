# directory.tcl - `tacky::xmpp::directory`, the people directory: an
# XEP-0114 component (tacky::xmpp::component) that finds a person's address
# by name, phone number or personal code, over a SQLite file of its own in
# which people list themselves (opt-in) and an admin imports a registry.
# README.md beside this file says what goes over the wire, what is kept and
# how to run it; `tackyd directory` runs it (tacky/programs/directory.tcl).
#
# The store (store.tcl):
#
#   tacky::xmpp::directory::open PATH ?-country-code CC?          -> S
#       open (or make) the file; CC, digits, is the country code a number
#       written without one is taken to be in
#   tacky::xmpp::directory::close S
#   tacky::xmpp::directory::phone TEXT ?CC?                       -> +DIGITS
#       a phone number as it is kept and matched; an error when it is none
#   tacky::xmpp::directory::search S {name N phone P code C}      -> {{jid J name N} ..}
#       at most 30 rows; every criterion given must hold; none given answers none
#   tacky::xmpp::directory::entry S JID                           -> dict | ""
#       {jid name phone code provisioned phone_provisioned listed_at}
#   tacky::xmpp::directory::listing S JID {name N phone P code C}
#           ?-self-phone 1? ?-self-code 1?
#       JID lists itself (replacing what it listed before); a phone or code
#       the registry gave another JID is a conflict, and with 0 a person
#       lists no phone (code) but the registry's; a refusal is the iq
#       failure rule's error (fail.tcl): bad-request, conflict or
#       not-allowed
#   tacky::xmpp::directory::unlist S JID
#   tacky::xmpp::directory::import S CHANNEL                      -> {imported N}
#       the registry's CSV (jid,name,phone,code), provisioned, all or nothing
#
# The service (service.tcl), on a handle of tacky::xmpp::component:
#
#   tacky::xmpp::directory::serve H S ?-rate 30? ?-domain-rate 90?
#           ?-global-rate 300? ?-local-only 1? ?-min-name 2?
#           ?-self-phone 1? ?-self-code 1? ?-name People?
#       disco (directory/user), jabber:iq:search, the listing iq
#       (https://ns.another.im/directory/0, and its first name
#       urn:tacky:directory:0 for 1.2.x hosts) and the ad-hoc commands list and unlist;
#       searches a minute per searcher, per searcher's domain and in all (0:
#       unbounded), only the server's own users searching, the fewest
#       letters of a name's longest word, and whether people list their
#       own phone and code (listing's options)
#   tacky::xmpp::directory::unserve H
#   tacky::xmpp::directory::status H   -> {searches N limited N listings N unlistings N}
#
# The program (`tackyd directory ...`):
#
#   tacky::xmpp::directory::main ARGV  -> exit status (run serves until killed)

package require tacky::xmpp::component
package require sqlite3

namespace eval ::tacky::xmpp::directory {}

source [file join [file dirname [info script]] store.tcl]
source [file join [file dirname [info script]] service.tcl]

# The program's usage, also its answer to a bad command line.
set ::tacky::xmpp::directory::USAGE {usage:
  tackyd directory run ?-domain D? ?-secret S? ?-host 127.0.0.1? ?-port 5347?
                       ?-server S? ?-db PATH? ?-country-code CC? ?-rate 30?
                       ?-domain-rate 90? ?-global-rate 300? ?-local-only 1?
                       ?-min-name 2? ?-self-phone 1? ?-self-code 1?
                       ?-name People? ?-log info?
  tackyd directory import FILE.csv|- ?-db PATH? ?-country-code CC?
-rate, -domain-rate and -global-rate are searches a minute per searcher,
per searcher's domain and in all (0: no bound for the last two);
-local-only 1 lets only the server's own users search; -min-name is the
fewest letters a name's longest word must have; -self-phone 0 and
-self-code 0 list a phone or personal code only from the registry import.
Environment: DIRECTORY_DOMAIN, COMPONENT_SECRET, DIRECTORY_HOST,
DIRECTORY_PORT, DIRECTORY_DB, DIRECTORY_COUNTRY_CODE, DIRECTORY_LOCAL_ONLY,
DIRECTORY_SELF_PHONE, DIRECTORY_SELF_CODE.}

proc ::tacky::xmpp::directory::Env {name {default ""}} {
    if {[info exists ::env($name)] && $::env($name) ne ""} { return $::env($name) }
    return $default
}

proc ::tacky::xmpp::directory::main {argv} {
    variable USAGE
    set rest [lassign $argv cmd]
    array set opt [list -db [Env DIRECTORY_DB people.db] \
        -country-code [Env DIRECTORY_COUNTRY_CODE]]
    switch -- $cmd {
        run {
            array set opt [list -domain [Env DIRECTORY_DOMAIN] -secret [Env COMPONENT_SECRET] \
                -host [Env DIRECTORY_HOST 127.0.0.1] -port [Env DIRECTORY_PORT 5347] \
                -server "" -rate 30 -domain-rate 90 -global-rate 300 \
                -local-only [Env DIRECTORY_LOCAL_ONLY 1] -min-name 2 \
                -self-phone [Env DIRECTORY_SELF_PHONE 1] -self-code [Env DIRECTORY_SELF_CODE 1] \
                -name People -log info]
        }
        import {
            set rest [lassign $rest file]
            if {$file eq ""} { puts stderr $USAGE; return 2 }
        }
        default { puts stderr $USAGE; return 2 }
    }
    if {[llength $rest] % 2} { puts stderr $USAGE; return 2 }
    foreach {k v} $rest {
        if {![info exists opt($k)]} { puts stderr "unknown option $k\n$USAGE"; return 2 }
        set opt($k) $v
    }
    if {[catch {open $opt(-db) -country-code $opt(-country-code)} S]} {
        puts stderr "directory: $S"
        return 1
    }
    if {$cmd eq "import"} {
        try {
            if {$file eq "-"} {
                set chan stdin
            } else {
                set chan [::open $file r]
            }
            fconfigure $chan -encoding utf-8
            set r [import $S $chan]
            if {$chan ne "stdin"} { ::close $chan }
            puts "directory: imported [dict get $r imported] rows into $opt(-db)"
            return 0
        } trap {TACKY DIRECTORY IMPORT} {msg} {
            puts stderr "directory: nothing imported:\n$msg"
            return 1
        } on error {msg} {
            puts stderr "directory: $msg"
            return 1
        } finally {
            close $S
        }
    }
    foreach k {-domain -secret} {
        if {$opt($k) eq ""} { puts stderr "$k is required\n$USAGE"; return 2 }
    }
    # Nothing later needs the secret in the environment.
    unset -nocomplain ::env(COMPONENT_SECRET)
    set levels {debug 0 info 1 warn 2 error 3}
    if {![dict exists $levels $opt(-log)]} { puts stderr "-log is debug, info, warn or error"; return 2 }
    set ::tacky::xmpp::directory::LogLevel [dict get $levels $opt(-log)]
    set server [expr {$opt(-server) ne "" ? [list -server $opt(-server)] : {}}]
    set H [tacky::xmpp::component new -domain $opt(-domain) -secret $opt(-secret) \
        -host $opt(-host) -port $opt(-port) {*}$server -name $opt(-name) \
        -command ::tacky::xmpp::directory::OnEvent]
    if {[catch {serve $H $S -rate $opt(-rate) -domain-rate $opt(-domain-rate) \
            -global-rate $opt(-global-rate) -local-only $opt(-local-only) \
            -min-name $opt(-min-name) -self-phone $opt(-self-phone) \
            -self-code $opt(-self-code) -name $opt(-name)} err]} {
        puts stderr "directory: $err"
        tacky::xmpp::component destroy $H
        close $S
        return 2
    }
    tacky::xmpp::component connect $H
    vwait ::tacky::xmpp::directory::Stop
    return $::tacky::xmpp::directory::Stop
}

proc ::tacky::xmpp::directory::Say {level text} {
    variable LogLevel
    set levels {debug 0 info 1 warn 2 error 3}
    if {[dict get $levels $level] < $LogLevel} return
    puts stderr "[clock format [tacky::clock seconds] -format %Y-%m-%dT%H:%M:%SZ -gmt 1] $level $text"
}

proc ::tacky::xmpp::directory::OnEvent {H ev} {
    switch -- [dict get $ev type] {
        ready { Say info "connected as [dict get $ev domain]" }
        error {
            Say warn "component: [dict get $ev condition] [dict get $ev reason]"
            if {[dict get $ev fatal]} {
                Say error "the server refused the component"
                set ::tacky::xmpp::directory::Stop 1
            }
        }
        disconnected { Say warn "disconnected: [dict get $ev reason]" }
        log { Say [dict get $ev level] [dict get $ev text] }
    }
}

set ::tacky::xmpp::directory::LogLevel 1
package provide tacky::xmpp::directory 0.1
