package provide tackymedia::datachannel::video 0.0

# Every command in this namespace refuses rather than returning a plausible
# value: a stub that silently succeeds turns a missing feature into corrupt
# state somewhere downstream (ROBOTS.md 2.4).
#
# Refusing has to be done twice over, because there are two ways to reach these
# commands and until 2026-09-18 only one of them refused. The ensemble below
# catches `rtcmv foo`. But every call site in the tree uses the qualified proc
# form -- `::tacky::media::datachannel::video::sender::new` -- and an ensemble's -unknown never
# sees that: Tcl resolves it as a command that does not exist and raises
# "invalid command name", which reads like a typo in our own code rather than
# a missing extension. So each command the tree calls is defined here as a proc
# that refuses with the same message. The list is exactly what
# `grep -rho '::tacky::media::datachannel::video::[a-z:-]*' lib/` finds; a call site for something not
# listed still gets "invalid command name", which is then true.
#
# tests/taco/mock_rtc.tcl renames these aside and back, so a mocked suite is
# unaffected.
namespace eval ::tacky::media::datachannel::video {
    # Read by the another-rtc media backend's capabilities: a stub is a library the
    # build does not have, and saying so beats refusing later. mock_rtc.tcl
    # clears it while installed, since a mock stands in for the real thing.
    variable stub 1
}
namespace eval ::tacky::media::datachannel::video {
    proc unknown {args} {
        return -code error "rtcmv is not available in this build;\
            install the real extension to enable it"
    }
}
namespace ensemble create -command ::tacky::media::datachannel::video -unknown ::tacky::media::datachannel::video::unknown -subcommands {}

foreach _cmd {
    set-log-level enumerate-cameras
    sender::new sender::attach sender::start sender::reopen
    sender::set-enabled sender::set-bitrate sender::request-keyframe
    sender::preview-stream sender::detach sender::destroy
    receiver::new receiver::attach receiver::start receiver::stream
    receiver::detach receiver::destroy
    stream::sweep
} {
    namespace eval [namespace qualifiers ::tacky::media::datachannel::video::$_cmd] {}
    proc ::tacky::media::datachannel::video::$_cmd {args} [list ::tacky::media::datachannel::video::unknown]
}
unset _cmd
