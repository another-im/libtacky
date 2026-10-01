# Embedded backend entry: speaks JSON to a host via a native emit callback
# instead of length-prefixed stdio (cf. examples/tackyd-json/tackyd-json.tcl).
#
# Runs on a dedicated backend thread. The host (the C shim, or a Tcl test)
# must define `tacky_native_emit {json}` before calling tacky_embed_init;
# every event/result is delivered by calling it with one complete JSON
# message string. Requests are delivered by calling
# `::tacky::wire::dispatch {json}` on this thread.
#
# Incoming (::tacky::wire::dispatch): ["module","method",{args}]       fire-and-forget
#                                     ["module","method",{args},token] request/response
# Outgoing (tacky_native_emit):       ["event","module","Event",{args}] broadcast
#                                     ["result",token,data]              success reply
#                                     ["error",token,message]            error reply
#
# Schema conversion, token wiring, dispatch, the argv split and a bgerror
# that reaches jlog (a host embedding us has no console to lose background
# errors to) live in the tackywire package, shared with the daemon; only the
# sink differs.

package require taco
package require tackywire

::tacky::wire::install_emit tacky_native_emit
# In the host's process: `tackyd shutdown` refuses rather than exits
# (::tacky::wire::dispatch), since exiting would end the host, not the backend.
set ::tacky::wire::embedded 1

# Create the taco backend. Pass taco_type constructor args (e.g. -transient 0)
# and jlog's --debug-* flags; without the latter the host's stdout is the only
# sink, which on a service process is nowhere.
# tacky_native_emit must already be defined, since the constructor may emit.
proc tacky_embed_init {args} {
    lassign [::tacky::wire::split_argv $args] debug tacoArgs
    # Before taco: its constructor logs, and the sink has to exist by then.
    jlog configureDebug {*}$debug
    taco_type create taco {*}$tacoArgs
}
