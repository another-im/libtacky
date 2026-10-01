# Every request anotherim-desktop sends gets a reply.
#
# This is the one failure the host cannot recover from and cannot report: a
# request carries a token, `TackyBackend` waits for that token forever, and a
# method that returns without calling back leaves the UI spinning with nothing
# in the log (README.md 4.5). Reasoning about it does not work -- a method can
# answer on one path and fall silent on another (no connection, no such room,
# an empty argument), and the silent path is the one a user meets first.
#
# So the whole surface is driven for real, through the same JSON dispatcher the
# embedded transport uses, against a taco with no connection: for each of the
# 125 requests the client makes (or a contract promises it:
# qt_surface.tcl's pending block), dispatch the frame the client would send and
# require a ["result",token,...] or ["error",token,msg] back. Either answers the
# token; only silence is a bug. The surface itself is recorded in
# qt_surface.tcl and re-derived from the client's sources by
# `make check-qt-surface`, so this suite covers what the client calls today
# rather than what it called when the suite was written.
#
# Notifies get no token and so cannot hang anything, but a renamed or removed
# method is still a feature that silently stops working. They are checked for
# existing: dispatch must not come back with snit's "bad option" / "not a valid
# method", whatever else it says.

package require tcltest
namespace import ::tcltest::*
package require json
package require taco
package require tackywire
package require tacky::qtsurface

# ---------------------------------------------------------------------------
# The environment. Not tacky_env: that installs libtacky's `tacky` front end,
# and what is under test here is the JSON dispatcher that the Qt client's
# transport drives, which needs tackywire's `tacky` instead.
# ---------------------------------------------------------------------------

set ::qsAcc  alice@example.com
set ::qsPeer bob@example.com
set ::qsRoom room@conference.example.com

# Every frame the backend produced, newest last.
set ::qsFrames {}
proc qsSink {json} { lappend ::qsFrames $json }

proc qsSetup {} {
    set ::qsDir [file join [temporaryDirectory] qt-surface-[pid]]
    file delete -force $::qsDir
    file mkdir $::qsDir
    # Install the emit sink before taco exists: the constructor emits for
    # accounts it already knows about.
    ::tacky::wire::install_emit qsSink
    # -transfer none: the sink answers no <Transfer>, and a host that never
    # answers is a transfer that waits for its timeout (TRANSFER.md §3) --
    # `file download` owes its reply now, as it did when the connection was
    # refused in-process.
    taco_type create ::taco -media-backend datachannel -transient 1 -transfer none \
        -config-dir $::qsDir -data-dir $::qsDir -cache-dir $::qsDir
    # Added but deliberately not enabled. The modules a request routes to are
    # built the moment an account is named, and none of them needs a stream to
    # owe the caller an answer -- which is the point: "not connected" is the
    # state every one of these has to answer in, and the one the client is in
    # while it waits for the first connection.
    taco account add -acc $::qsAcc -password secret
    # An offline request waits out `iq -offline-timeout` before it answers,
    # which is two minutes by design (one worst-case reconnect) and would make
    # this suite take half an hour. Shorten it to something the event loop can
    # get through; what is under test is that the answer comes at all.
    [taco client $::qsAcc] iq configure -offline-timeout 300
}

proc qsCleanup {} {
    catch {taco destroy}
    catch {rename ::tacky {}}
    catch {namespace delete ::tacky::wire::out}
    catch {file delete -force $::qsDir}
    set ::qsFrames {}
}

# ---------------------------------------------------------------------------
# What the client sends with each request. Keys are the client's own, read off
# the call sites; values are whatever is well-formed, since no method here is
# expected to succeed. `avatar/publish` must carry real base64: the argument
# schema decodes it before taco sees it.
# ---------------------------------------------------------------------------
proc qsArgs {module method} {
    set A $::qsAcc
    set P $::qsPeer
    set R $::qsRoom
    switch -- $module/$method {
        account/get                 { return [list acc $A] }
        adhoc/list                  { return [list acc $A jid sip.example.com] }
        adhoc/execute               { return [list acc $A jid sip.example.com node register] }
        color/batch                 { return [list jids [list $P] nicks [list Romeo]] }
        disco/info                  { return [list acc $A jid sip.example.com] }
        disco/items                 { return [list acc $A jid sip.example.com] }
        gateway/resolve             { return [list acc $A address +37255500001] }
        # A port nothing listens on: the builtin transfer answers with the
        # connection error, which is a reply (TRANSFER.md).
        http/request                { return [list method POST url http://127.0.0.1:9/v1/token \
                                                   type application/json body {} timeout_ms 1000] }
        presence/get                { return [list acc $A jid $P] }
        presence/own                { return [list acc $A] }
        search/services             { return [list acc $A] }
        search/form                 { return [list acc $A service vjud.example.com] }
        search/submit               { return [list acc $A service vjud.example.com \
                                                   form {type submit fields {}} values {}] }
        account/add_from_uri        { return {uri xmpp:someone@example.com?register} }
        # The client sends only `acc`; the timeout is this file's, so that the
        # link session's connect attempt answers inside the bound below rather
        # than after its 30 s default.
        account/link_device         { return [list acc $A timeout 500] }
        account/list                { return [list enabled 1] }
        audio/enumerate_devices     { return {} }
        storage/export              { return {path /tmp/qs-backup.xml passphrase hunter2} }
        storage/import              { return {path /nonexistent-backup.xml passphrase hunter2} }
        storage/inspect_backup      { return {path /nonexistent-backup.xml} }
        audio/get_preferred_device  { return {kind capture} }
        audio/get_volume            { return {kind capture} }
        author/get                  { return [list acc $A chat $P] }
        avatar/data                 { return [list acc $A hash 0123456789abcdef] }
        avatar/disable              { return [list acc $A] }
        blocking/list               { return [list acc $A] }
        blocking/supported          { return [list acc $A] }
        avatar/publish              { return [list acc $A type image/png \
                                                   width 16 height 16 \
                                                   data [binary encode base64 "not a png"]] }
        bookmarks/default_nick      { return [list acc $A] }
        calls/list                  { return [list acc $A] }
        calls/start                 { return [list acc $A to $P video 0] }
        chatlist/get                { return [list acc $A] }
        file/download               { return [list acc $A url https://example.com/x.png] }
        file/export                 { return [list acc $A url https://example.com/x.png \
                                                   to /tmp/qs-export.png] }
        file/plain_copy             { return [list acc $A url https://example.com/x.png] }
        file/read                   { return [list acc $A url https://example.com/x.png \
                                                   offset 0 length -1] }
        message/media               { return [list acc $A chat $P kind media limit 60 before 0] }
        message/media_counts        { return [list acc $A chat $P] }
        log/getfile                 { return {} }
        mam/fulltext_supported      { return [list acc $A chat $P] }
        message/goto                { return [list acc $A chat $P limit 50 \
                                                   tag $P/goto date 1 source local] }
        message/goto_reply          { return [list acc $A chat $P limit 50 \
                                                   tag $P/goto reply_id abc reply_to 1] }
        message/history             { return [list acc $A chat $P limit 50 tag $P/old] }
        message/rawxml              { return [list acc $A chat $P timestamp 1] }
        message/search              { return [list acc $A query hello limit 50 \
                                                   tag search source local] }
        media/backend               { return {} }
        message/thread_id           { return [list acc $A chat $P timestamp 1] }
        message/threads             { return [list acc $A chat $P] }
        muc/affiliation             { return [list acc $A jid $R target $P \
                                                   affiliation member] }
        muc/config_get              { return [list acc $A jid $R] }
        muc/config_set              { return [list acc $A jid $R form {type submit fields {}}] }
        muc/create_instant          { return [list acc $A jid $R] }
        muc/destroy_room            { return [list acc $A jid $R] }
        muc/discover_rooms          { return [list acc $A jid conference.example.com] }
        muc/get_subject             { return [list acc $A jid $R] }
        muc/is_joined               { return [list acc $A jid $R] }
        muc/kick                    { return [list acc $A jid $R nick someone] }
        muc/my_nick                 { return [list acc $A jid $R] }
        muc/occupants               { return [list acc $A jid $R] }
        muc/role                    { return [list acc $A jid $R nick someone \
                                                   role participant] }
        nick/get                    { return [list acc $A jid $P] }
        nick/publish                { return [list acc $A nick Alice] }
        nick/set                    { return [list acc $A nick Alice] }
        omemo/blind_trust           { return [list acc $A] }
        omemo/device_id             { return [list acc $A] }
        omemo/is_enabled            { return [list acc $A jid $P] }
        omemo/own_fingerprint       { return [list acc $A] }
        omemo/trust_list            { return [list acc $A jid $P] }
        register/form               { return {token 1} }
        register/media              { return {token 1 var url} }
        roster/accept_invite        { return [list acc $A uri "xmpp:someone@example.com?roster;preauth=abc"] }
        roster/invite               { return [list acc $A] }
        setting/get                 { return {key theme} }
        storage/cancel_pending      { return {} }
        storage/decrypt             { return {passphrase hunter2} }
        storage/encrypt             { return {passphrase hunter2} }
        storage/request_decrypt     { return {} }
        storage/request_encrypt     { return {} }
        storage/status              { return {} }
        storage/unlock              { return {passphrase hunter2} }
        vcard/clear_name            { return [list acc $A] }
        vcard/fetch                 { return [list acc $A jid $P] }
        vcard/get                   { return [list acc $A jid $P] }
        vcard/set_name              { return [list acc $A fn "Alice A" given Alice family A] }
        video/enumerate_cameras     { return {} }
        video/get_preferred_camera  { return {} }
    }
    # Deliberately not a silent default: an unargued request is usually a new
    # entry in qt_surface.tcl that nobody taught this file about, and guessing
    # {} would test it against arguments the client never sends.
    error "no test arguments recorded for $module/$method"
}

# The two that rewrite every store on disk, so they run after the reads.
proc qsMutates {module method} {
    expr {$module eq "storage" && $method in {encrypt decrypt unlock}}
}

# ---------------------------------------------------------------------------
# Driving one request: hand the dispatcher the frame the client would send and
# wait, bounded, for a frame carrying our token back.
# ---------------------------------------------------------------------------

proc qsJsonArgs {d} {
    set pairs {}
    dict for {k v} $d {
        if {[string is entier -strict $v]} {
            lappend pairs $k $v
        } else {
            lappend pairs $k [::json::write string $v]
        }
    }
    return [::json::write object {*}$pairs]
}

# Returns "" when no reply arrived inside $ms, else the frame.
proc qsRequest {module method token {ms 3000}} {
    set frame [::json::write array \
        [::json::write string $module] \
        [::json::write string $method] \
        [qsJsonArgs [qsArgs $module $method]] \
        $token]
    # A throw out of dispatch is a reply as far as the host is concerned only
    # if something answered the token first, so record it and look anyway.
    set threw ""
    if {[catch {::tacky::wire::dispatch $frame} err]} { set threw $err }

    set deadline [expr {[clock milliseconds] + $ms}]
    while {[clock milliseconds] < $deadline} {
        foreach f $::qsFrames {
            set parts [::json::json2dict $f]
            if {[lindex $parts 0] in {result error} && [lindex $parts 1] == $token} {
                return $parts
            }
        }
        # An async method answers off the event loop, so the loop has to run.
        # `update` alone spins without ever advancing a timer, which is what a
        # reconnect backoff or a request timeout sits on.
        set ::qsTick 0
        after 20 {set ::qsTick 1}
        vwait ::qsTick
    }
    if {$threw ne ""} { return [list threw $token $threw] }
    return ""
}

# ---------------------------------------------------------------------------
# The tests
# ---------------------------------------------------------------------------

test qt-surface-requests-all-answered \
    {every request anotherim-desktop sends is answered, with a result or an error} \
    -setup qsSetup -cleanup qsCleanup -body {
        set silent {}
        set answered 0
        set token 0
        # Reads first, then the two that rewrite the stores.
        set order {}
        foreach e [::qtsurface::entries request] {
            lassign $e _ m me
            if {![qsMutates $m $me]} { lappend order $e }
        }
        foreach e [::qtsurface::entries request] {
            lassign $e _ m me
            if {[qsMutates $m $me]} { lappend order $e }
        }
        foreach e $order {
            lassign $e _ module method
            set reply [qsRequest $module $method [incr token]]
            if {$reply eq ""} {
                lappend silent $module/$method
            } elseif {[lindex $reply 0] eq "threw"} {
                lappend silent "$module/$method (threw with no reply:\
                    [lindex $reply 2])"
            } else {
                incr answered
            }
        }
        if {[llength $silent]} {
            return "unanswered: [join $silent {, }]"
        }
        return "all $answered answered"
    } -result {all 85 answered}

test qt-surface-no-internal-errors \
    {an error reply names a condition, not a Tcl internal} \
    -setup qsSetup -cleanup qsCleanup -body {
        # A reply satisfies the host either way, so these hide easily; but an
        # error reply is shown to the user and read by whoever is debugging,
        # and "can't read opts(-query)" or "invalid command name ::tacky::media::datachannel::video::..."
        # sends both to the wrong place. Two real ones were found this way: a
        # missing argument dereferenced straight out of the opts array, and the
        # a/v stubs refusing through their ensemble only, so every qualified
        # call raised "invalid command name" instead of the refusal they were
        # written to give (ROBOTS.md 2.4).
        set leaks {
            {*can't read "*} {*invalid command name*} {*no such element in array*}
            {*no such variable*} {*expected integer but got*}
            {*called "*" with too many arguments*}
        }
        set bad {}
        set token 0
        foreach e [::qtsurface::entries request] {
            lassign $e _ module method
            if {[qsMutates $module $method]} continue
            set reply [qsRequest $module $method [incr token]]
            if {[lindex $reply 0] ne "error"} continue
            set msg [lindex $reply 2]
            foreach pat $leaks {
                if {[string match $pat $msg]} {
                    lappend bad "$module/$method: $msg"
                    break
                }
            }
        }
        join $bad "\n"
    } -result {}

test qt-surface-notifies-all-exist \
    {every notify anotherim-desktop sends reaches a method that exists} \
    -setup qsSetup -cleanup qsCleanup -body {
        # snit reports an unknown method or a rejected option this way; any
        # other error is the method running and failing for want of a
        # connection, which is not what this checks.
        set shapes {
            {*bad option*} {*is not a valid*} {*unknown method*}
            {*invalid command name*} {*wrong # args*} {*no such method*}
        }
        set broken {}
        foreach e [::qtsurface::entries notify] {
            lassign $e _ module method
            set frame [::json::write array \
                [::json::write string $module] \
                [::json::write string $method] \
                [::json::write object]]
            if {![catch {::tacky::wire::dispatch $frame} err]} { continue }
            foreach pat $shapes {
                if {[string match $pat $err]} {
                    lappend broken "$module/$method: $err"
                    break
                }
            }
        }
        join $broken "\n"
    } -result {}
