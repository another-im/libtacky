#!/usr/bin/env tclsh9.0
#
# examples/component/echo.tcl -- a minimal XEP-0114 external component.
#
# It shows the whole surface a component host touches: connect, one disco
# identity, one two-stage ad-hoc command ("greet": a form asking a name,
# then a note greeting it), and every message it receives echoed straight
# back to its sender with the roles swapped (to <-> from). It is here to be
# read, not to be a real bot; tacky/xmpp/services/component/README.md is the contract
# for everything it calls.
#
# Run it against a rig (examples/component/README.md says how):
#
#     tclsh9.0 examples/component/echo.tcl -domain component.example.local \
#         -secret tacky-component-secret -host 127.0.0.1 -port 5347
#
# Or, to load-check it without dialling anything (builds the handle against
# a bogus host, never connects, then exits):
#
#     tclsh9.0 examples/component/echo.tcl -check

set here [file normalize [file dirname [info script]]]
# examples/component/ -> the repository root
set root [file dirname [file dirname $here]]
lappend auto_path [file join $root tacky]
lappend auto_path {*}[glob -nocomplain -type d [file join $root _build ext *]]

package require tacky::xmpp::component

# -- options -------------------------------------------------------------------

# The rigs' defaults; a rig's own environment (tests/servers/_lib.sh,
# passed into the image by in_image.sh) overrides them.
proc env {name default} {
    if {[info exists ::env($name)] && $::env($name) ne ""} { return $::env($name) }
    return $default
}
array set opts [list \
    -domain component.example.local \
    -secret [env XMPP_COMPONENT_SECRET tacky-component-secret] \
    -host   [env XMPP_CONNECT_HOST 127.0.0.1] \
    -port   [env XMPP_COMPONENT_PORT 5347] \
    -check  0]
set opts(-check) [expr {"-check" in $argv}]
set rest [lsearch -all -inline -not -exact $argv -check]
if {[llength $rest] % 2} {
    puts stderr "wrong # args: should be \"echo.tcl ?-domain D? ?-secret S? ?-host HOST? ?-port PORT? ?-check?\""
    exit 1
}
foreach {k v} $rest {
    if {![info exists opts($k)]} {
        puts stderr "unknown option $k"
        exit 1
    }
    set opts($k) $v
}

# -- events ----------------------------------------------------------------------

proc onEvent {h ev} {
    switch -- [dict get $ev type] {
        ready        { puts "ready as [dict get $ev domain]" }
        state        { puts "state [dict get $ev state]" }
        error        { puts "error [dict get $ev condition] fatal [dict get $ev fatal]" }
        disconnected { puts "disconnected: [dict get $ev reason]" }
        log {
            if {[dict get $ev level] in {error warn}} {
                puts stderr "log [dict get $ev level]: [dict get $ev text]"
            }
        }
    }
}

# -- message echo: the roles swapped, nothing else done to it -------------------

proc onMessage {h node} {
    set from ""
    set to ""
    if {[dict exists $node attrs from]} { set from [dict get $node attrs from] }
    if {[dict exists $node attrs to]} { set to [dict get $node attrs to] }
    if {$from eq "" || $to eq ""} return
    set body ""
    foreach c [dict get $node children] {
        if {[dict get $c tag] eq "body"} { set body [dict get $c body] }
    }
    if {$body eq ""} return
    tacky::xmpp::component send $h [j message -to $from -from $to -type chat { j body -body $body }]
}

# -- the "greet" ad-hoc command: two stages ---------------------------------------
#
#   execute  -> executing, a form asking for a name, the only action complete
#   complete -> completed, a note greeting the submitted name (or "you")

proc greet {h req} {
    switch -- [dict get $req action] {
        execute {
            return [dict create status executing actions {complete} default complete \
                form {type form fields {
                    {var name type text-single label Name required 1 value {}}
                }}]
        }
        cancel {
            return [dict create status canceled]
        }
        default {
            set name "you"
            if {[dict exists $req values name]} {
                set vs [dict get $req values name]
                if {[llength $vs]} { set name [lindex $vs 0] }
            }
            return [dict create status completed \
                notes [list [dict create type info text "Hello, $name!"]]]
        }
    }
}

# -- boot ------------------------------------------------------------------------

set H [tacky::xmpp::component new -domain $opts(-domain) -secret $opts(-secret) \
    -host $opts(-host) -port $opts(-port) -command onEvent -name "echo example"]

tacky::xmpp::component disco $H identity automation bot -name "libtacky echo example"
tacky::xmpp::component adhoc $H command greet -name "Say hello" -command greet
tacky::xmpp::component handle $H message onMessage

if {$opts(-check)} {
    puts "loaded: $H (not connecting, -check)"
    tacky::xmpp::component destroy $H
    exit 0
}

tacky::xmpp::component connect $H
vwait forever
