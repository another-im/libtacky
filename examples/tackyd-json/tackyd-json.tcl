#!/usr/bin/env tclsh9.0
# Child process entry point that speaks JSON over lenpipe.
#
# Incoming (stdin):  ["module","method",{args}]          fire-and-forget
#                    ["module","method",{args},token]     request/response
# Outgoing (stdout): ["event","module","Event",{args}]     broadcast
#                    ["result",token,data]                success reply
#                    ["error",token,message]              error reply

set _proj [file normalize [file join [file dirname [info script]] ..]]
lappend auto_path [file join $_proj lib]
# A coverage run (tests/cov.tcl) records this process too: the suite that
# spawned it leaves the recorder's path in the environment. Nothing else
# sets it, so an ordinary run never reads this.
if {[info exists env(TACO_COVER_SCRIPT)] && $env(TACO_COVER_SCRIPT) ne ""} {
    source $env(TACO_COVER_SCRIPT)
}
# Our Tcl 9 extensions (sqlite3, tackykeyring, tackyomemo, rtc, rtcma) live in _build/ext/ when running
# from a checkout. In the zippy-built binary they are static packages the shim
# registers instead, and _build/ext/ is excluded from the bundled tree, so this
# glob finds nothing there and costs nothing.
lappend auto_path {*}[glob -nocomplain -type d [file join $_proj _build ext *]]

package require taco
package require lenpipe
package require tackywire

# Schema conversion, token wiring and dispatch live in the tackywire package;
# the stdio transport is this file's.

proc pipesend {msg} {
    # -profile replace: a string Tcl holds that is not a character (a lone
    # surrogate from an older store) becomes U+FFFD rather than the strict
    # default's throw, which lost the frame and left its request unanswered.
    set bytes [encoding convertto -profile replace utf-8 $msg]
    puts stdout [string length $bytes]
    puts -nonewline stdout $bytes
    flush stdout
}

# Bring up the backend and run the event loop. `tacky` and the reader must
# already exist: the taco constructor emits for existing accounts.
proc main {argv} {
    # stdout is the wire; jlog configureDebug routes logs to stderr or the
    # --debug-file, never stdout.
    chan configure stdout -translation binary -buffering full
    lassign [::tacky::wire::split_argv $argv] debug tacoArgs
    jlog configureDebug {*}$debug
    taco_type create taco {*}[::tacky::wire::fill_secrets $tacoArgs]
    vwait forever
}

::tacky::wire::install_emit pipesend

lenpipe create _pipe stdin \
    -onmessage ::tacky::wire::dispatch \
    -oneof {apply {{} {
        taco destroy
        exit 0
    }}}

main $::argv
