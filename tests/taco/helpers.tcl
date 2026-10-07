# The tacky test fixture: the three interchangeable front ends, and the
# layered environment (mock conn, client, avatarcache) a test runs against.
# Ways of blocking on the event loop live in wait.tcl.
package provide tacky::testhelpers 0.1
package require tcltest
package require libtacky
package require taco
package require tacky::mockconn
package require tacky::testwait

::tcltest::testConstraint hasThread [expr {
    ![catch {package require Thread}]
    && !([info exists ::env(NO_THREADED)] && $::env(NO_THREADED))
}]

# OMEMO 2 is behind a switch (omemo.tcl V2_ENABLED, off on master since
# 2026-10-01): a test of :2 behaviour runs under `omemoV2` and is skipped
# while the switch is off, one of what legacy-only does instead under
# `omemoLegacyOnly`, so flipping the switch flips which of the two run.
::tcltest::testConstraint omemoV2 [expr {!!$::taco::omemo::V2_ENABLED}]
::tcltest::testConstraint omemoLegacyOnly [expr {!$::taco::omemo::V2_ENABLED}]

# The libwebrtc implementation of the media header a webrtc build made:
# $TACKY_WEBRTC_LIB (deps.mk's test-tacky sets it to WEBRTC_SO), else
# dist/'s, where `make webrtc` puts it.
proc tacky_webrtc_lib {} {
    if {[info exists ::env(TACKY_WEBRTC_LIB)]} { return $::env(TACKY_WEBRTC_LIB) }
    return [file join [file dirname [file dirname [file dirname [file normalize [info script]]]]] \
        dist libanother_rtc_webrtc[info sharedlibextension]]
}
set ::tacky_webrtc_lib [tacky_webrtc_lib]

# The native media backend this build carries for real, through the binding
# tackymedia::rtc (ext/tackymedia): another-rtc when libanother_rtc is linked
# into it (MEDIA_BACKEND=another-rtc), webrtc when none is and the libwebrtc
# implementation is there to open (MEDIA_BACKEND=webrtc), else "". On
# webrtc the library runs on libwebrtc's dummy audio module and its
# synthetic camera, as another-rtc's suites run on rtc-ma's null backend and
# rtc-mv's test camera: no suite here wants a real device. A suite that
# needs a backend for real -- a peer connection, a device, a data channel
# over loopback -- runs under the `nativeMedia` constraint, over whichever
# this is.
proc tacky_native_backend {} {
    if {[catch {package require tackymedia::rtc}]} { return "" }
    if {$::tacky::media::rtc::linked} { return another-rtc }
    if {[file exists $::tacky_webrtc_lib]} { return webrtc }
    return ""
}
if {[tacky_native_backend] eq "webrtc"} {
    set ::env(ANOTHER_RTC_WEBRTC_DUMMY_AUDIO) 1
    set ::env(ANOTHER_RTC_WEBRTC_FAKE_CAMERA) 1
}
::tcltest::testConstraint nativeMedia [expr {[tacky_native_backend] ne ""}]

# The media backend a fixture runs on when the suite names none (taco_type
# takes none for granted, ROBOTS.md §10.80): another-rtc where it opens --
# libanother_rtc linked into the binding, or tests/taco/mock_rtc.tcl
# installed in its place, which the call suites drive -- else webrtc where
# the build carries that, and otherwise remote, which opens on every build
# and needs nothing native (the page's backend: its commands leave as
# events). Asked when the taco is made, so a suite that installs the mock
# after building its tacky_env still gets another-rtc. -real 1 asks for the
# real binding only: a taco in another thread (the threaded front end) sees
# none of this interpreter's mock.
proc tacky_test_backend {{real 0}} {
    # taco requires the native backends' adapter only when one is asked for
    # (its loaders, lib/taco/modules/media.tcl); the question here is
    # whether to ask, so the adapter is loaded to answer it -- over the
    # real binding or mock_rtc.tcl's.
    catch {package require tackymedia::native}
    if {!$real && ![catch {::tacky::media::native::Compiled} c] && $c} { return another-rtc }
    set native [tacky_native_backend]
    if {$native ne ""} { return $native }
    return remote
}

# taco_type's options for $backend: webrtc's library is named, as a package
# names the one beside its executable.
proc tacky_backend_args {backend} {
    if {$backend eq "webrtc"} {
        return [list -media-backend webrtc -webrtc-lib $::tacky_webrtc_lib]
    }
    return [list -media-backend $backend]
}

# Open the fixture's backend again on ::tacky::media itself, after a test
# that put another in its place; webrtc's library by path, as taco's loader
# opens it.
proc tacky_media_reopen {} {
    set backend [tacky_test_backend]
    if {$backend eq "webrtc"} {
        ::tacky::media::native::RegisterWebrtc
        ::tacky::media open webrtc -lib $::tacky_webrtc_lib
    } else {
        ::tacky::media open $backend
    }
}

# Create the fixture's taco as $type, on tacky_test_backend's backend unless
# the arguments name one.
proc tacky_fixture_create {type args} {
    if {"-media-backend" ni $args && "-media" ni $args} {
        set args [concat [tacky_backend_args \
            [tacky_test_backend [expr {$type ne "tacky_type"}]]] $args]
    }
    return [$type create ::tacky {*}$args]
}

# The two interchangeable tacky front ends: the type that creates one, and
# the constraint gating it. tacky_env builds a single mode; tacky_test fans a
# test out over all of them.
proc tacky_modes {} {
    return {
        direct   {tacky_type          {}}
        threaded {tacky_threaded_type hasThread}
    }
}

# Emit one test per mode, each constrained to its front end.
#
# Takes tacky_env's options plus -modes, and builds each test's environment
# with tacky_env, so the two fixtures no longer each create `tacky` their own
# way. A test can now fan out over the front ends and take a captured emit
# stream, or narrow itself to one front end with -modes.
#
# -mock and -account stay direct-only, and tacky_env says so: the threaded
# front end holds the client in another interpreter. Pair them with
# -modes direct.
#
# The caller's -setup/-cleanup become the env's extra layers: setup runs after
# every layer is up, cleanup before any is torn down. Same order as before.
proc tacky_test {name desc args} {
    set modes [dict keys [tacky_modes]]
    set user_setup {}
    set user_cleanup {}
    set user_constraints {}
    set env_opts {}
    set rest {}
    for {set i 0} {$i < [llength $args]} {incr i} {
        set opt [lindex $args $i]
        switch -- $opt {
            -modes       { set modes [lindex $args [incr i]] }
            -setup       { set user_setup [lindex $args [incr i]] }
            -cleanup     { set user_cleanup [lindex $args [incr i]] }
            -constraints { set user_constraints [lindex $args [incr i]] }
            -extra-setup - -extra-cleanup {
                error "tacky_test: use -setup/-cleanup, not $opt"
            }
            -mock - -stub-emit - -capture-emit - -account - -taco-client -
            -bound-jid - -avatarcache - -taco-args {
                lappend env_opts $opt [lindex $args [incr i]]
            }
            default { lappend rest $opt }
        }
    }
    foreach mode $modes {
        if {![dict exists [tacky_modes] $mode]} {
            error "tacky_test -modes: unknown mode \"$mode\",\
                expected one of [dict keys [tacky_modes]]"
        }
        lassign [dict get [tacky_modes] $mode] _type constraint
        test $mode/$name $desc \
            -constraints [concat $user_constraints $constraint] \
            {*}[tacky_env -mode $mode {*}$env_opts \
                -extra-setup $user_setup -extra-cleanup $user_cleanup] \
            {*}$rest
    }
}

# tacky_env — returns {-setup body -cleanup body} for a tcltest test.
#
# Layers are applied bottom-up. Each layer's undo is pushed onto
# ::_tacky_env_stack only after its do succeeds, so a partial setup
# failure leaves only the completed layers' undos on the stack.
# Cleanup walks the stack in reverse with `catch` around each step, so one
# failing undo cannot strand the rest (a mock left installed would follow the
# test into every later one in the file). Anything caught is re-raised at the
# end, as one error, once the stack is unwound.
#
# Layer order (bottom to top):
#   1. tacky          <mode's type> create ::tacky                       (always)
#   2. emit override  stub or capture tacky.emit             (-stub-emit/-capture-emit)
#   3. mock factory   swap mock_conn into place                          (-mock)
#   4. client         either via -account or -taco-client
#   5. bound-jid      configure bound-jid + fire_ready on the client     (-bound-jid)
#   6. avatarcache    instantiate avatarcache from given class           (-avatarcache)
#   7. extra-setup    user script appended after all layers (no auto-undo)
#
# Options:
#   -mode {direct|threaded|process}  Which tacky front end. Default: direct.
#   -mock {none|conn}             Default: none.
#   -stub-emit 0|1                Drop all emits.
#   -capture-emit 0|1             Append emits to ::_emitted (list of {module event args}).
#   -account JID                  `tacky account add -acc JID`; sets ::_client.
#   -taco-client {opts...}        `taco_client c {*}$opts`.
#   -bound-jid JID                After client creation, configure bound-jid + fire_ready.
#   -avatarcache CLASS            `CLASS create avatarcache`; teardown destroys it.
#   -taco-args LIST               Extra taco_type options for the ::tacky it
#                                 builds (direct mode), e.g. {-media remote}.
#   -extra-setup SCRIPT           Appended to setup body (no automatic undo).
#   -extra-cleanup SCRIPT         Runs before the layer-stack teardown.
#
# Mutually-exclusive pairs: -account/-taco-client, -stub-emit/-capture-emit.
proc tacky_env {args} {
    array set opts {
        -mode          direct
        -mock          none
        -stub-emit     0
        -capture-emit  0
        -account       ""
        -taco-client   ""
        -taco-args     ""
        -bound-jid     ""
        -avatarcache   ""
        -extra-setup   ""
        -extra-cleanup ""
    }
    array set opts $args

    if {$opts(-account) ne "" && $opts(-taco-client) ne ""} {
        error "tacky_env: -account and -taco-client are mutually exclusive"
    }
    if {$opts(-stub-emit) && $opts(-capture-emit)} {
        error "tacky_env: -stub-emit and -capture-emit are mutually exclusive"
    }
    if {$opts(-mock) ni {none conn}} {
        error "tacky_env -mock: expected {none|conn}, got $opts(-mock)"
    }
    if {![dict exists [tacky_modes] $opts(-mode)]} {
        error "tacky_env -mode: expected one of [dict keys [tacky_modes]],\
            got $opts(-mode)"
    }
    # The threaded and process front ends keep the client in another
    # interpreter: there `tacky client` returns nothing, and a conn swapped in
    # this one is never consulted. Both layers would come up quietly and then
    # fail somewhere less obvious, so refuse the combination here.
    if {$opts(-mode) ne "direct"} {
        foreach {opt val unset_val} [list \
            -mock    $opts(-mock)    none \
            -account $opts(-account) ""] {
            if {$val eq $unset_val} continue
            error "tacky_env: $opt needs -mode direct, got $opts(-mode) — the\
                $opts(-mode) front end keeps the client in another\
                interpreter, where an in-process client or conn swap is\
                invisible. From tacky_test, add -modes direct."
        }
    }
    if {$opts(-bound-jid) ne "" && $opts(-account) eq "" && $opts(-taco-client) eq ""} {
        error "tacky_env: -bound-jid requires -account or -taco-client"
    }

    # Each layer is {do undo}. Empty undo = no separate teardown.
    set layers {}

    # Qualify with :: so the instance is always created at global scope.
    # Without this, when tcltest runs the setup body in a test's
    # namespace (e.g. ::test::omemo_int), oo creates the instance there
    # and downstream snit code that hard-references "tacky" fails.
    lassign [dict get [tacky_modes] $opts(-mode)] modeType
    # taco_type takes no media backend for granted (ROBOTS.md §10.80): a
    # fixture that names none runs on tacky_test_backend's, chosen when the
    # taco is made (tacky_fixture_create).
    set tacoArgs $opts(-taco-args)
    # The bytes of a transfer move through Tacky's own client, the taco's
    # default (TRANSFER.md §8, `builtin`); named here all the same so a
    # suite that reads the fixture sees the choice. A suite names another
    # backend (test_transfer.tcl: host, none) with -taco-args.
    if {"-transfer" ni $tacoArgs} {
        set tacoArgs [list -transfer builtin {*}$tacoArgs]
    }
    lappend layers [list \
        [list tacky_fixture_create $modeType {*}$tacoArgs] {tacky destroy}]
    # The stranger rule (message.tcl StrangerBlocked) is on by default and
    # would drop the unrostered peers every suite talks to; the fixtures get
    # the open door, and the rule's own suite closes it again.
    lappend layers [list {catch {tacky setting set -key messages_from_strangers -value 1}} {}]
    # A new account's first archive walk waits for the bookmarks result or
    # 3 s (LIVENESS.md §5); the suites fire ready and read the query at
    # once, so the fixtures walk at once. The wait has tests of its own in
    # test_message.tcl, which set the knob back for their span.
    lappend layers [list {set ::taco_message::FirstWalkWaitMs 0} {set ::taco_message::FirstWalkWaitMs 3000}]

    if {$opts(-stub-emit)} {
        lappend layers [list \
            {oo::objdefine tacky method emit {module event args} {}} \
            {}]
    } elseif {$opts(-capture-emit)} {
        lappend layers [list {
            set ::_emitted {}
            oo::objdefine tacky method emit {module event args} {
                lappend ::_emitted [list $module $event {*}$args]
            }
        } {unset -nocomplain ::_emitted}]
    }

    switch -- $opts(-mock) {
        conn {
            lappend layers [list {mockconn::install} {mockconn::uninstall}]
        }
    }

    set clientRef ""
    if {$opts(-account) ne ""} {
        set acc $opts(-account)
        set clientRef {$::_client}
        lappend layers [list [subst -nocommands {
            tacky account add -acc $acc
            set ::_client [tacky client $acc]
        }] {unset -nocomplain ::_client}]
    } elseif {$opts(-taco-client) ne ""} {
        set clientRef c
        lappend layers [list \
            [list taco_client c {*}$opts(-taco-client)] \
            {c destroy}]
    }

    if {$opts(-bound-jid) ne ""} {
        set bj $opts(-bound-jid)
        lappend layers [list "$clientRef.conn configure -bound-jid $bj
$clientRef.conn fire_ready 0" {}]
    }

    if {$opts(-avatarcache) ne ""} {
        set ac $opts(-avatarcache)
        lappend layers [list "$ac create avatarcache" {avatarcache destroy}]
    }

    if {$opts(-extra-setup) ne ""} {
        lappend layers [list $opts(-extra-setup) {}]
    }

    set setupBody "set ::_tacky_env_stack {}\n"
    foreach layer $layers {
        lassign $layer do undo
        append setupBody $do \n
        if {$undo ne ""} {
            append setupBody "lappend ::_tacky_env_stack " [list $undo] \n
        }
    }

    # -extra-cleanup is caught for the same reason the undos are: raising here
    # would return before the layer stack unwound, and a mock left installed
    # follows the test into every later one in the file. Errors from either are
    # collected and re-raised together once everything is down.
    set cleanupBody "set _errs {}\n"
    if {$opts(-extra-cleanup) ne ""} {
        append cleanupBody "if {\[catch {\n" $opts(-extra-cleanup) \
            "\n} _e]} { lappend _errs \$_e }\n"
    }
    append cleanupBody {
        if {[info exists ::_tacky_env_stack]} {
            try {
                foreach _u [lreverse $::_tacky_env_stack] {
                    if {[catch {eval $_u} _e]} { lappend _errs $_e }
                }
            } finally {
                unset ::_tacky_env_stack
                unset -nocomplain _u _e
            }
        }
        if {[llength $_errs]} {
            set _msg "tacky_env cleanup: [join $_errs {; }]"
            unset _errs
            error $_msg
        }
        unset _errs
    }

    return [list -setup $setupBody -cleanup $cleanupBody]
}
