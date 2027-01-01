# The tacky test fixture: tacky::driver's in-process front end, and the
# layered environment (mock conn, client, avatarcache) a test runs against.
# Ways of blocking on the event loop live in wait.tcl.
package provide tacky::testhelpers 0.1
package require tcltest
package require tacky::driver
package require tacky::xmpp::client
package require tacky::omemov2standin
package require tacky::mockconn
package require tacky::testwait
package require tacky::testhelpers::mock

# The id (Message.id) of the row at stamp $ts of chat $chat in account
# $acc's store, "" when there is none: what `-id` takes, the one way to
# name a message since 1.3.0 removed `-timestamp`. row_id_of asks a client
# command directly.
proc row_id {acc chat ts} { row_id_of [tacky client $acc] $chat $ts }

# $room, joined by $client and known as open, answers the disco#info it was
# asked with an error: it says no more than it did before. Until the answer
# what has content waits (muc RejoinAsks).
proc room_asked_over {client room} {
    foreach st [$client conn get_written] {
        if {[dict get $st tag] ne "iq" || [xsearch $st -get @to] ne $room
                || [xsearch $st query -ns http://jabber.org/protocol/disco#info] eq ""} continue
        $client conn feed [j iq -type error -from $room -id [xsearch $st -get @id] {
            j error -type cancel { j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
    }
}
proc row_id_of {client chat ts} { $client message messagestore idAt $chat $ts }

# OTR's long-term DSA key, from a pool: a process makes its first eight for
# real and hands out a fresh import of them in turn after that, so any eight
# calls in a row are eight different keys (a test's own account, its peer,
# a man in the middle), each its own handle to free. A key is a search for
# two primes, about half a second, and every fixture's OTR module makes one
# (otr.tcl EnsureKey, its store being new): test_otr's 59 tests made 93 of
# them, 45 s of its 100 (2026-11-04).
namespace eval ::tacky_test_dsa {
    variable Pool {}
    variable Next 0
    variable Size 8
}
# Only where OTR is built (protocols.mk WITH_OTR): a build without it has no keys
# to make.
if {![catch {package require tacky::otr}]} {
    rename ::tacky::otr::dsa_generate ::tacky_test_dsa::generate
    proc ::tacky::otr::dsa_generate {} {
        namespace upvar ::tacky_test_dsa Pool Pool Next Next Size Size
        if {[llength $Pool] < $Size} {
            set k [::tacky_test_dsa::generate]
            lappend Pool [::tacky::otr::dsa_export $k]
            return $k
        }
        set k [::tacky::otr::dsa_import [lindex $Pool $Next]]
        set Next [expr {($Next + 1) % $Size}]
        return $k
    }
}

# The libwebrtc implementation of the media header a webrtc build made:
# $TACKY_WEBRTC_LIB (deps.mk's test-tacky sets it to WEBRTC_SO), else
# dist/'s, where `make webrtc` puts it.
proc tacky_webrtc_lib {} {
    if {[info exists ::env(TACKY_WEBRTC_LIB)]} { return $::env(TACKY_WEBRTC_LIB) }
    return [file join [file dirname [file dirname [file dirname [file normalize [info script]]]]] \
        dist libtackymedia_webrtc[info sharedlibextension]]
}
set ::tacky_webrtc_lib [tacky_webrtc_lib]

# The native media backend this build carries for real, through the binding
# tacky::media::rtc (ext/media): datachannel when libtackymedia is linked
# into it (MEDIA_BACKEND=datachannel), webrtc when none is and the libwebrtc
# implementation is there to open (MEDIA_BACKEND=webrtc), else "". On
# webrtc the library runs on libwebrtc's dummy audio module and its
# synthetic camera, as tacky-media's suites run on rtc-ma's null backend and
# rtc-mv's test camera: no suite here wants a real device. A suite that
# needs a backend for real -- a peer connection, a device, a data channel
# over loopback -- runs under the `nativeMedia` constraint, over whichever
# this is.
#
# Worked out once: the binding is on auto_path or it is not, for the
# process's whole life (mock_rtc.tcl defines its commands but never provides
# the package). Asked afresh, a build without it paid Tcl's `package unknown`
# scan of every auto_path directory on each fixture, a miss being cached by
# nothing.
proc tacky_native_backend {} {
    if {![info exists ::tacky_native_backend_is]} {
        set ::tacky_native_backend_is [expr {
            [catch {package require tacky::media::rtc}] ? ""
            : $::tacky::media::rtc::linked ? "datachannel"
            : [file exists $::tacky_webrtc_lib] ? "webrtc" : ""
        }]
    }
    return $::tacky_native_backend_is
}
if {[tacky_native_backend] eq "webrtc"} {
    set ::env(TACKY_MEDIA_WEBRTC_DUMMY_AUDIO) 1
    set ::env(TACKY_MEDIA_WEBRTC_FAKE_CAMERA) 1
}
::tcltest::testConstraint nativeMedia [expr {[tacky_native_backend] ne ""}]

# The end-to-end encryption protocols this build carries (protocols.mk's WITH_*,
# tacky::core::build): <protocol>Built for a test that holds only where the
# protocol is built, <protocol>Off for one only where it is not. A suite
# that needs one throughout says so in a `# protocols:` header line instead,
# and tests/run.tcl leaves it out of a build without it.
foreach _p [::tacky::core::build::known] {
    ::tcltest::testConstraint ${_p}Built [::tacky::core::build::has $_p]
    ::tcltest::testConstraint ${_p}Off [expr {![::tacky::core::build::has $_p]}]
}
unset _p

# The media backend a fixture runs on when the suite names none (tacky_type
# takes none for granted): datachannel where it opens --
# libtackymedia linked into the binding, or tests/client/mock_rtc.tcl
# installed in its place, which the call suites drive -- else webrtc where
# the build carries that, and otherwise remote, which opens on every build
# and needs nothing native (the page's backend: its commands leave as
# events). Asked when the backend is made, so a suite that installs the mock
# after building its tacky_env still gets datachannel.
proc tacky_test_backend {} {
    # backend requires the native backends' adapter only when one is asked for
    # (its loaders, tacky/xmpp/calls/media.tcl); the question here is
    # whether to ask, so the adapter is loaded to answer it -- over the
    # real binding or mock_rtc.tcl's.
    catch {package require tacky::media::native}
    if {![catch {::tacky::media::native::Compiled} c] && $c} { return datachannel }
    set native [tacky_native_backend]
    if {$native ne ""} { return $native }
    return remote
}

# tacky_type's options for $backend: webrtc's library is named, as a package
# names the one beside its executable.
proc tacky_backend_args {backend} {
    if {$backend eq "webrtc"} {
        return [list -media-backend webrtc -webrtc-lib $::tacky_webrtc_lib]
    }
    return [list -media-backend $backend]
}

# Open the fixture's backend again on ::tacky::media itself, after a test
# that put another in its place; webrtc's library by path, as backend's loader
# opens it.
proc tacky_media_reopen {args} {
    set backend [tacky_test_backend]
    if {$backend eq "webrtc"} {
        ::tacky::media::native::RegisterWebrtc
        ::tacky::media open webrtc -lib $::tacky_webrtc_lib {*}$args
    } else {
        ::tacky::media open $backend {*}$args
    }
}

# Create the fixture's backend as $type, on tacky_test_backend's backend unless
# the arguments name one.
proc tacky_fixture_create {type args} {
    if {"-media-backend" ni $args && "-media" ni $args} {
        set args [concat [tacky_backend_args [tacky_test_backend]] $args]
    }
    return [$type create ::tacky {*}$args]
}

# The tacky front ends: the type that creates one, and the constraint gating
# it. tacky_env builds a single mode; tacky_test fans a test out over all of
# them. One is left since the threaded front end went (2026-10-07); the
# suites' `-modes direct` and the direct/ prefix of every test name stay.
# The backend under the ::tacky driver. The driver answers a caller's
# -command or -onerror once per call and drops what follows, so a test
# counting a method's replies calls `tacky_call [tacky_backend] ...` with
# its own callbacks, as the wire does.
proc tacky_backend {} {
    set [info object namespace ::tacky]::Backend
}

# A fixture's `-backend-client` is none of the backend's own accounts' clients:
# what the backend sends to all of them (audio set_volume) passes it by. CLIENT
# made the live client of an account of its JID, until tacky_own_client_gone.
proc tacky_own_client {client} {
    set jid [jid bare [$client cget -jid]]
    if {$jid ni [tacky account list]} { tacky account add -acc $jid -password pass }
    set ::_own_client [tacky_backend].client($jid)
    interp alias {} $::_own_client {} [namespace origin $client]
    if {[tacky_call [tacky_backend] account live_client -acc $jid] eq ""} { error "no live client of $jid" }
}
proc tacky_own_client_gone {} {
    if {[info exists ::_own_client]} { interp alias {} $::_own_client {} }
    unset -nocomplain ::_own_client
}

proc tacky_modes {} {
    return {
        direct   {tacky_driver          {}}
    }
}

# Emit one test per mode, each constrained to its front end.
#
# Takes tacky_env's options plus -modes, and builds each test's environment
# with tacky_env, so the two fixtures no longer each create `tacky` their own
# way. A test can now fan out over the front ends and take a captured emit
# stream, or narrow itself to one front end with -modes.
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
            -mock - -stub-emit - -capture-emit - -account - -backend-client -
            -bound-jid - -avatarcache - -backend-args {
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

# Our own PEP's features as $client would have read them from its disco#info
# (pubsub SetOwn, nothing told on the bus): PEP with publish-options, unless
# already known.
proc tacky_own_pep_known {client} {
    if {[$client pubsub ownFeature http://jabber.org/protocol/pubsub#publish-options] ne "unknown"} return
    $client pubsub SetOwn supported {http://jabber.org/protocol/pubsub#publish-options}
}

# The row of JID, an account of $backend, says enabled, and nothing dials: its
# HTTP requests are made (httptransfer.tcl Admit).
proc tacky_account_on {jid {backend tacky}} {
    [$backend account cget -store] commit [list \
        [::tacky::core::storage::op_account_settings [$backend account Id $jid] -enabled 1]]
}

# The HTTP requests of a client made with no account row behind it are made
# as an enabled account's (httptransfer.tcl Admit refuses an account the
# backend does not know; test_off_http.tcl has that rule).
proc tacky_bare_clients_admitted {} {
    oo::objdefine [info object namespace [tacky_backend]]::transfer {
        method Admit {acc args} {
            if {$acc ne "" && ![[tacky_backend] account exists -acc $acc]} return
            next $acc {*}$args
        }
        export Admit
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
#   0. clock          tacky::clock at real time, its timers dropped after (always)
#   1. tacky          <mode's type> create ::tacky                       (always)
#   2. emit override  stub or capture tacky.emit             (-stub-emit/-capture-emit)
#   3. mock factory   swap mock_conn into place                          (-mock)
#   4. client         either via -account or -backend-client
#   5. bound-jid      configure bound-jid + fire_ready on the client     (-bound-jid)
#   6. avatarcache    instantiate avatarcache from given class           (-avatarcache)
#   7. extra-setup    user script appended after all layers (no auto-undo)
#
# Options:
#   -mode direct                  Which tacky front end (tacky_modes).
#   -mock {none|conn}             Default: none.
#   -stub-emit 0|1                Drop all emits.
#   -capture-emit 0|1             Append emits to ::_emitted (list of {module event args}).
#   -account JID                  `tacky account add -acc JID`; sets ::_client.
#   -backend-client {opts...}        `tacky_client c {*}$opts`.
#   -bound-jid JID                After client creation, configure bound-jid + fire_ready.
#   -own-pep 0|1                  The mock answers each fresh ready's disco#info of
#                                 our bare JID at once: PEP with publish-options, so
#                                 private publishes (pubsub publishPrivate) go out.
#   -avatarcache CLASS            `CLASS create avatarcache`; teardown destroys it.
#   -backend-args LIST               Extra tacky_type options for the ::tacky it
#                                 builds (direct mode), e.g. {-media remote}.
#   -extra-setup SCRIPT           Appended to setup body (no automatic undo).
#   -extra-cleanup SCRIPT         Runs before the layer-stack teardown.
#
# Mutually-exclusive pairs: -account/-backend-client, -stub-emit/-capture-emit.
proc tacky_env {args} {
    array set opts {
        -mode          direct
        -mock          none
        -stub-emit     0
        -capture-emit  0
        -account       ""
        -backend-client   ""
        -backend-args     ""
        -bound-jid     ""
        -own-pep       0
        -avatarcache   ""
        -extra-setup   ""
        -extra-cleanup ""
    }
    array set opts $args

    if {$opts(-account) ne "" && $opts(-backend-client) ne ""} {
        error "tacky_env: -account and -backend-client are mutually exclusive"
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
    if {$opts(-bound-jid) ne "" && $opts(-account) eq "" && $opts(-backend-client) eq ""} {
        error "tacky_env: -bound-jid requires -account or -backend-client"
    }

    # Each layer is {do undo}. Empty undo = no separate teardown.
    set layers {}

    # The process's clock (tacky::clock) is real time at every test's
    # start, and a test that froze it leaves no timer of it behind: undone
    # last, after the client its timers belong to has gone.
    lappend layers [list {tacky::clock thaw -drop} {tacky::clock thaw -drop}]

    # Qualify with :: so the instance is always created at global scope.
    # Without this, when tcltest runs the setup body in a test's
    # namespace (e.g. ::test::omemo_int), oo creates the instance there
    # and downstream snit code that hard-references "tacky" fails.
    lassign [dict get [tacky_modes] $opts(-mode)] modeType
    # tacky_type takes no media backend for granted: a
    # fixture that names none runs on tacky_test_backend's, chosen when the
    # backend is made (tacky_fixture_create).
    set backendArgs $opts(-backend-args)
    # The bytes of a transfer move through Tacky's own client, the backend's
    # default (`builtin`); named here all the same so a
    # suite that reads the fixture sees the choice. A suite names another
    # backend (test_transfer.tcl: host, none) with -backend-args.
    if {"-transfer" ni $backendArgs} {
        set backendArgs [list -transfer builtin {*}$backendArgs]
    }
    lappend layers [list \
        [list tacky_fixture_create $modeType {*}$backendArgs] {tacky destroy}]
    # The stranger rule (message.tcl StrangerBlocked) is on by default and
    # would drop the unrostered peers every suite talks to; the fixtures get
    # the open door, and the rule's own suite closes it again.
    lappend layers [list {catch {tacky setting set -key messages_from_strangers -value 1}} {}]
    # A new account's first archive walk waits for the bookmarks result or
    # 3 s (session/liveness.tcl); the suites fire ready and read the query at
    # once, so the fixtures walk at once. The wait has tests of its own in
    # test_message.tcl, which set the knob back for their span.
    lappend layers [list {set ::tacky_message::FirstWalkWaitMs 0} {set ::tacky_message::FirstWalkWaitMs 3000}]
    # The chats' peeks (chatpeek.tcl StartChatPeeks) ask the archive for each
    # roster contact with no row after a catch-up, queries the suites' mock
    # server would have to answer everywhere: off for the fixtures, on in
    # their own cases (test_message_chatpeek.tcl).
    lappend layers [list {set ::tacky_message::ChatPeekChatsMax 0} {set ::tacky_message::ChatPeekChatsMax 500}]
    # The gap query after our initial presence comes back (accountwalk.tcl
    # AskGap) is a query more at every fresh <Ready>, and the mock server
    # reflects no presence: off for the fixtures, on in its own cases.
    lappend layers [list {set ::tacky_message::GapCheck 0} {set ::tacky_message::GapCheck 1}]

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
    if {$opts(-own-pep)} {
        lappend layers [list \
            {set ::mockconn::OwnPep {http://jabber.org/protocol/pubsub#publish-options}} \
            {set ::mockconn::OwnPep ""}]
    }

    set clientRef ""
    if {$opts(-account) ne ""} {
        set acc $opts(-account)
        set clientRef {$::_client}
        # The row is disabled as added; the suites drive the client as an
        # enabled account's, dialling nothing (the mock), so both are told so.
        lappend layers [list [subst -nocommands {
            tacky account add -acc $acc
            set ::_client [tacky client $acc]
            tacky_account_on $acc
            \$::_client configure -enabled 1
        }] {unset -nocomplain ::_client}]
    } elseif {$opts(-backend-client) ne ""} {
        set clientRef c
        lappend layers [list \
            "[list tacky_client c {*}$opts(-backend-client)]\ntacky_bare_clients_admitted" \
            {c destroy}]
    }

    if {$opts(-bound-jid) ne ""} {
        set bj $opts(-bound-jid)
        lappend layers [list "$clientRef.conn configure -bound-jid $bj
$clientRef.conn fire_ready 0" {}]
    }

    # A client that has had no ready yet knows our own PEP's features too.
    if {$opts(-own-pep) && $clientRef ne ""} {
        lappend layers [list "tacky_own_pep_known $clientRef" {}]
    }

    if {$opts(-avatarcache) ne ""} {
        set ac $opts(-avatarcache)
        lappend layers [list "$ac create avatarcache" {avatarcache destroy}]
    }

    if {$opts(-extra-setup) ne ""} {
        lappend layers [list $opts(-extra-setup) {}]
    }

    # A fault (messagestore Fault: a row RowToDict could not read, an
    # archive result CatchupPage could not file) is met as a user's library
    # meets it, and fails the test that met it here, at cleanup, with its
    # trace. The record starts empty; a test that means to meet one takes
    # it itself (tacky_messagestore TakeFaults).
    set setupBody "tacky_messagestore TakeFaults\nset ::_tacky_env_stack {}\n"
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
        foreach _f [tacky_messagestore TakeFaults] {
            lappend _errs "fault at [dict get $_f what]: [dict get $_f error]\n[dict get $_f trace]"
        }
        unset -nocomplain _f
        if {[llength $_errs]} {
            set _msg "tacky_env cleanup: [join $_errs {; }]"
            unset _errs
            error $_msg
        }
        unset _errs
    }

    return [list -setup $setupBody -cleanup $cleanupBody]
}

# The error <MethodError> events $script raised (run in the caller's frame),
# each its -key value dict: under -capture-emit from ::_emitted, else heard.
# The user's tap on every direct file offer $who holds (state offered,
# incoming), through `file accept` as a host does it: since 1.2.13 no offer
# is accepted by itself. The jinglefile suites' pumps call it while
# $::tacky_tap_offers is 1 (the default; a test about an offer that waits
# sets it 0).
set ::tacky_tap_offers 1
proc tacky_tap_offers {who} {
    if {!$::tacky_tap_offers} return
    if {[catch {$who jinglefile sessions} sessions]} return
    dict for {sid s} $sessions {
        if {[dict get $s state] ne "offered" || [dict get $s initiator]} continue
        catch {$who file accept -id [dict get $s transfer_id]}
    }
}

proc method_errors {script} {
    if {[info exists ::_emitted]} {
        set from [llength $::_emitted]
        uplevel 1 $script
        return [lmap e [lrange $::_emitted $from end] {
            if {[lrange $e 0 1] ne {error <MethodError>}} continue
            lrange $e 2 end
        }]
    }
    set ::_method_errors {}
    set tag [tacky listen error <MethodError> [list apply {{a} { lappend ::_method_errors $a }}]]
    try {
        uplevel 1 $script
    } finally {
        tacky unlisten $tag
    }
    return $::_method_errors
}

# A join the library makes by itself (bookmarks' autojoin: muc JoinIfExists)
# sends its presence once the room's disco#info has answered: answer the
# last such query written to $room as a plain conference room would.
proc muc_room_there {room} {
    set q ""
    foreach st [c.conn get_written] {
        if {[dict get $st tag] eq "iq" && [xsearch $st -get @to] eq $room
                && [xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""
                && [xsearch $st query -get @node] eq ""} {
            set q $st
        }
    }
    if {$q eq ""} { error "muc_room_there: no disco#info asked of $room" }
    c.conn feed [j iq -type result -from $room -id [xsearch $q -get @id] {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category conference -type text
            j feature -var http://jabber.org/protocol/muc
        }
    }]
}

# ---- The account's catch-up on the wire ----------------------------------
#
# For a suite on `tacky_env -mock conn -account`: what the archive answers,
# fed to ::_client the way a server's answers come, so a test reaches the
# catch-up through its inputs rather than the message module's methods.
# Every query these answer is remembered by its queryid (unique to a
# client: mam.tcl's tag is random), so a later call knows a run's query
# from one already answered.
set ::_tackyMamAnswered {}

# The latest query of the account's own archive (no `to`), "" when none.
proc tacky_account_query {} {
    set found ""
    foreach st [$::_client conn get_written] {
        if {[xsearch $st query -ns urn:xmpp:mam:2] ne "" && [xsearch $st -get @to] eq ""} {
            set found $st
        }
    }
    return $found
}

proc tacky_mam_answered {iq} {
    dict exists $::_tackyMamAnswered [xsearch $iq query -ns urn:xmpp:mam:2 -get @queryid]
}

proc tacky_mam_rsm {iq which} {
    expr {[xsearch $iq query -ns urn:xmpp:mam:2 set -ns http://jabber.org/protocol/rsm $which] ne ""}
}

# The latest MAM query $client wrote, to any archive, "" when none.
proc tacky_mam_last {{client ""}} {
    if {$client eq ""} { set client $::_client }
    set found ""
    foreach st [$client conn get_written] {
        if {[xsearch $st query -ns urn:xmpp:mam:2] ne ""} { set found $st }
    }
    return $found
}

# The archive's answer to the MAM query $iq: $results (result nodes, a
# result's empty queryid set to the query's here), then a <fin/> with
# their first and last ids. A room's archive answers from the room; the
# account's from the bound bare JID ($::acc before a bind). $client is
# ::_client unless given.
proc tacky_mam_answer {iq results {complete true} {client ""}} {
    if {$client eq ""} { set client $::_client }
    set qid [xsearch $iq query -ns urn:xmpp:mam:2 -get @queryid]
    dict set ::_tackyMamAnswered $qid 1
    set to [xsearch $iq -get @to]
    set archive $to
    set bound [$client conn cget -bound-jid]
    if {$archive eq "" && $bound ne ""} { set archive [jid bare $bound] }
    if {$archive eq ""} { set archive $::acc }
    set ids {}
    foreach rn $results {
        if {[dict getdef [dict get $rn attrs] queryid ""] eq ""} { dict set rn attrs queryid $qid }
        lappend ids [xsearch $rn -get @id]
        $client mam onResultMessage [j message -from $archive { j #as-is $rn }]
    }
    set attrs [list -type result -id [dict get $iq attrs id]]
    if {$to ne ""} { lappend attrs -from $to }
    $client iq feed [j iq {*}$attrs {
        j fin -ns urn:xmpp:mam:2 -complete $complete {
            j set -ns http://jabber.org/protocol/rsm {
                if {[llength $ids]} { j first -body [lindex $ids 0]; j last -body [lindex $ids end] }
            }
        }
    }]
    update
}

# The archive failing the MAM query $iq: a stanza error of $condition and
# $type (wait: for now; cancel: for good).
proc tacky_mam_fail {iq {condition remote-server-timeout} {type wait} {client ""}} {
    if {$client eq ""} { set client $::_client }
    dict set ::_tackyMamAnswered [xsearch $iq query -ns urn:xmpp:mam:2 -get @queryid] 1
    set attrs [list -type error -id [dict get $iq attrs id]]
    set to [xsearch $iq -get @to]
    if {$to ne ""} { lappend attrs -from $to }
    $client iq feed [j iq {*}$attrs {
        j error -type $type { j $condition -ns urn:ietf:params:xml:ns:xmpp-stanzas }
    }]
    update
}

# The account's archive as a server holds it: $archive is {ID US MESSAGE ...},
# oldest first (US microseconds). Every MAM query not answered yet, to our own
# archive, is answered from it by its `with`, `start`, `end`, RSM's <after/>,
# <before/> and <max/>, until none is left or $most were. The JIDs asked `with`
# ("" for the walk), in order.
proc tacky_mam_serve {archive {most 100} {client ""}} {
    if {$client eq ""} { set client $::_client }
    set asked {}
    while {[llength $asked] < $most} {
        update
        set iq ""
        foreach s [$client conn get_written] {
            if {[dict get $s tag] ne "iq" || [xsearch $s query -ns urn:xmpp:mam:2] eq ""
                    || [xsearch $s -get @to] ne "" || [tacky_mam_answered $s]} continue
            set iq $s
            break
        }
        if {$iq eq ""} break
        set q [lindex [xsearch $iq query -ns urn:xmpp:mam:2] 0]
        set f {with "" start "" end ""}
        foreach n [xsearch $q x field] { dict set f [xsearch $n -get @var] [xsearch $n value -get body] }
        set hit {}
        foreach {id us msg} $archive {
            set with [dict get $f with]
            if {$with ne "" && $with ni [list [jid bare [xsearch $msg -get @from]] [jid bare [xsearch $msg -get @to]]]} continue
            if {[dict get $f start] ne "" && $us < [ParseTimestamp [dict get $f start]]} continue
            if {[dict get $f end] ne "" && $us > [ParseTimestamp [dict get $f end]]} continue
            lappend hit [list $id [j result -ns urn:xmpp:mam:2 -id $id {
                j forwarded -ns urn:xmpp:forward:0 {
                    j delay -ns urn:xmpp:delay -stamp [FormatTimestampISO $us]
                    j #as-is $msg
                }
            }]]
        }
        set rsm [lindex [xsearch $q set -ns http://jabber.org/protocol/rsm] 0]
        set max [xsearch $rsm max -get body]
        if {$max eq ""} { set max 50 }
        set after [xsearch $rsm after -get body]
        if {$after ne ""} { set hit [lrange $hit [lsearch -exact -index 0 $hit $after]+1 end] }
        set older [llength [xsearch $rsm before]]
        set before [xsearch $rsm before -get body]
        if {$before ne ""} { set hit [lrange $hit 0 [lsearch -exact -index 0 $hit $before]-1] }
        set page [if {$older} {lrange $hit end-[expr {$max - 1}] end} else {lrange $hit 0 $max-1}]
        lappend asked [dict get $f with]
        tacky_mam_answer $iq [lmap h $page {lindex $h 1}] [expr {[llength $page] == [llength $hit] ? "true" : "false"}] $client
    }
    return $asked
}

# Answer with $answerCmd (called with the query appended) each query
# $queryCmd returns while it is one not yet answered, until it returns ""
# or one already answered: the run stops asking. A run still asking after
# $limit answers is an error, not a silent stop.
proc tacky_mam_until_quiet {queryCmd answerCmd {limit 8}} {
    for {set n 0} {$n < $limit} {incr n} {
        set iq [{*}$queryCmd]
        if {$iq eq "" || [tacky_mam_answered $iq]} return
        {*}$answerCmd $iq
    }
    set iq [{*}$queryCmd]
    if {$iq ne "" && ![tacky_mam_answered $iq]} {
        error "tacky_mam_until_quiet: still asking after $limit answers"
    }
}

# Whether the account query $iq is a new account's first walk: it pages
# back from now and starts 30 days ago, where a peek starts just before the
# anchor of an earlier session.
proc tacky_is_first_walk {iq} {
    set from ""
    foreach f [xsearch [lindex [xsearch $iq query -ns urn:xmpp:mam:2] 0] x field] {
        if {[xsearch $f -get @var] eq "start"} { set from [xsearch $f value -get body] }
    }
    if {$from eq ""} { return 0 }
    expr {[ParseTimestamp $from] >= [tacky::clock microseconds] - 31 * 86400 * 1000000}
}

# The account's anchor: a row of an earlier session at the start of 1970,
# in a chat of its own, stored once.
proc tacky_catchup_anchor {} {
    if {[llength [dict get [$::_client message messagestore get latest anchor@example.com] messages]]} return
    $::_client message messagestore store [list [dict create timestamp 1000000 chat_jid anchor@example.com \
        from_jid anchor@example.com/x body anchor server_id anchor-s0 own_id "" raw_xml ""]]
}

# A catch-up run whose forward walk brings the rows of $mamResult (a dict:
# `messages`, result nodes; `complete`, 1 by default; or `error`): the run
# the test's own connect started while its query is out (a first walk
# takes the rows on its own page), else a connect of its own over the
# anchor (the stream up again when it was). The peek (a query with
# <before/>) finds nothing new: an empty page, the archive's start not
# claimed, and the walk follows. `complete` 0: the run ends short of now,
# its next page and the retry timing out. `error`: the walk's page and its
# retry time out.
proc tacky_catchup_run {mamResult} {
    set iq [tacky_account_query]
    if {$iq eq "" || [tacky_mam_answered $iq]} {
        tacky_catchup_anchor
        if {[$::_client conn connected_since] != 0} {
            $::_client conn fire_interrupted "connection reset"
        }
        if {[$::_client conn cget -bound-jid] eq ""} {
            $::_client conn configure -bound-jid $::acc/res
        }
        $::_client conn fire_ready 0
    }
    set iq [tacky_account_query]
    if {$iq eq "" || [tacky_mam_answered $iq]} { error "tacky_catchup_run: the connect asked the account's archive nothing" }
    for {set n 0} {[tacky_mam_rsm $iq before] && ![tacky_is_first_walk $iq]} {incr n} {
        if {$n == 4} { error "tacky_catchup_run: still peeking after $n pages" }
        tacky_mam_answer $iq {} false
        if {[tacky_account_query] eq $iq} { error "tacky_catchup_run: no walk followed the peek" }
        set iq [tacky_account_query]
    }
    if {[dict exists $mamResult error]} {
        tacky_mam_until_quiet tacky_account_query tacky_mam_fail
        return
    }
    set complete [dict getdef $mamResult complete 1]
    tacky_mam_answer $iq [dict getdef $mamResult messages {}] [expr {$complete ? "true" : "false"}]
    # A walk the caller goes on with (tacky_catchup_walk) is left asking.
    if {!$complete && ![dict getdef $mamResult walkOn 0]} {
        tacky_mam_until_quiet tacky_account_query tacky_mam_fail
    }
}

# A catch-up run whose forward walk brings $pages, a list of pages (each a
# list of result nodes), one after the other: each but the last answered
# as not reaching now, so the walk asks on after it.
proc tacky_catchup_walk {pages} {
    if {![llength $pages]} { set pages [list {}] }
    tacky_catchup_run [dict create messages [lindex $pages 0] \
        complete [expr {[llength $pages] == 1}] walkOn 1]
    foreach page [lrange $pages 1 end] {
        set iq [tacky_account_query]
        if {[tacky_mam_answered $iq]} { error "tacky_catchup_walk: the walk asked no next page" }
        tacky_mam_answer $iq $page [expr {$page eq [lindex $pages end] ? "true" : "false"}]
    }
}

# The room $room's archive answering its latest query, unanswered, with
# $results, complete: the page the room's catch-up asked at its join (its
# peek, or a first join's one page). The session comes up and the room is
# joined (our self-presence fed back) first when they are not.
proc tacky_room_page {room results} {
    if {[$::_client conn connected_since] == 0} {
        if {[$::_client conn cget -bound-jid] eq ""} {
            $::_client conn configure -bound-jid $::acc/res
        }
        $::_client conn fire_ready 0
    }
    set iq [tacky_room_query $room]
    if {$iq eq "" || [tacky_mam_answered $iq]} {
        $::_client muc join -jid $room -nick me
        $::_client conn feed [j presence -from $room/me {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role participant -affiliation member
                j status -code 110
            }
        }]
        update
        set iq [tacky_room_query $room]
    }
    if {$iq eq "" || [tacky_mam_answered $iq]} { error "tacky_room_page: $room asked its archive nothing" }
    tacky_mam_answer $iq $results true
}

# The latest MAM query written to $room, "" when none.
proc tacky_room_query {room} {
    set found ""
    foreach st [$::_client conn get_written] {
        if {[xsearch $st query -ns urn:xmpp:mam:2] ne "" && [xsearch $st -get @to] eq $room} {
            set found $st
        }
    }
    return $found
}

# The catch-up runs a host sees: from tacky_runs_listen on, each
# message <CatchupStarted> and <CatchupDone> by its -jid ("" for the
# account's archive, a room's chat jid for its own).
proc tacky_runs_listen {} {
    catch {tacky unlisten tackyruns}
    set ::_tackyRuns {}
    tacky listen -tag tackyruns message <CatchupStarted> \
        {apply {{ev} { lappend ::_tackyRuns [list started [dict get $ev -jid]] }}}
    tacky listen -tag tackyruns message <CatchupDone> \
        {apply {{ev} { lappend ::_tackyRuns [list done [dict get $ev -jid]] }}}
}

# 1 while a run of $jid's archive has started and not yet been told done.
proc tacky_run_open {jid} {
    set open 0
    foreach e $::_tackyRuns {
        if {[lindex $e 1] eq $jid} { set open [expr {[lindex $e 0] eq "started"}] }
    }
    return $open
}

# Our server answers the latest XEP-0202 time query $client wrote (a fresh
# <Ready> asks one: message.tcl's serverclock) with its clock $offMs from
# ours, so the offset the client measures is $offMs give or take the round
# trip's few milliseconds in a suite (well inside serverclock's 5 s
# deadband). An error when no query was written.
proc tacky_server_time {offMs {client ""}} {
    if {$client eq ""} { set client $::_client }
    set q ""
    foreach st [$client conn get_written] {
        if {[dict get $st tag] eq "iq" && [xsearch $st -get @type] eq "get"
                && [xsearch $st time -ns urn:xmpp:time] ne ""} {
            set q $st
        }
    }
    if {$q eq ""} { error "tacky_server_time: no XEP-0202 query written" }
    set ms [expr {[tacky::clock milliseconds] + $offMs}]
    set utc [format %s.%03dZ [clock format [expr {$ms / 1000}] \
        -format %Y-%m-%dT%H:%M:%S -gmt 1] [expr {$ms % 1000}]]
    set attrs [list -type result -id [dict get $q attrs id]]
    set to [xsearch $q -get @to]
    if {$to ne ""} { lappend attrs -from $to }
    $client iq feed [j iq {*}$attrs {
        j time -ns urn:xmpp:time { j tzo -body Z; j utc -body $utc }
    }]
    update
}

# An offset of our server's clock less ours, $offUs microseconds, as an
# earlier session of $client's account measured and kept it (module_state
# message/server_offset): what the client files by until its own
# measurement is in.
proc tacky_kept_server_offset {offUs {client ""}} {
    if {$client eq ""} { set client $::_client }
    [$client store] commit [list [::tacky::core::storage::op_module_put_text \
        [$client account_id] message server_offset $offUs]]
}
