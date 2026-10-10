# A media backend that will not open leaves media unavailable and the client
# starts all the same (2026-10-10: the call engine must never lock the user
# out of their messages). The Android apk named -media-backend webrtc over an
# archive without the binding, and the client's constructor, hence
# ::tacky::core::wire::boot, failed: the store never opened. Now the boot
# completes, the store opens, `media status` says backend "" and why, and a
# call started, answered or joined answers an error naming that reason.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::callshelpers
package require tacky::media
package require tacky::core::wire

set ::mu_missing /nonexistent/libtackymedia_webrtc.so

set mu_env [tacky_env -mock conn -capture-emit 1 \
    -backend-args [list -media-backend webrtc -webrtc-lib $::mu_missing] \
    -backend-client {
        -host test.example.com -port 5222
        -username user -password pass -resource res
        -owner ::tacky
    } -bound-jid user@test.example.com/res]

# The log lines a script writes.
proc mu_log {record} { lappend ::mu_lines [dict get $record -text] }
proc mu_logging {script} {
    set ::mu_lines {}
    set saved [jlog cget -logproc]
    jlog configure -logproc mu_log
    try { uplevel 1 $script } finally { jlog configure -logproc $saved }
    return $::mu_lines
}

test media-unavailable-client-constructs \
    {a webrtc backend with no library leaves media unavailable and the client up} \
    {*}$mu_env -body {
        set st [tacky media status]
        list [tacky media backend] [dict get $st backend] [dict get $st requested] \
            [dict get $st fallback] [dict get $st reason]
    } -result [list {} {} webrtc 0 "no library at $::mu_missing"]

test media-unavailable-calls-status-says-so \
    {calls status carries the same media status, so the host can show calls are off} \
    {*}$mu_env -body {
        set st [dict get [c.calls status] media]
        list [dict get $st backend] [dict get $st reason]
    } -result [list {} "no library at $::mu_missing"]

test media-unavailable-no-call-features \
    {with no backend, no Jingle RTP feature is advertised to peers} \
    {*}$mu_env -body {
        calls_features [::tacky::media capabilities]
    } -result {urn:xmpp:jingle:1}

test media-unavailable-start-errors \
    {calls start answers an error naming why, and proposes nothing to the peer} \
    {*}$mu_env -body {
        c.conn clear
        set rc [catch {c.calls start -to peer@example.com} err]
        list $rc $err [llength [c.conn get_written]] [c.calls list]
    } -result [list 1 "start: calls are unavailable, no media backend is open (webrtc: no library at $::mu_missing)" 0 {}]

test media-unavailable-accept-errors \
    {an incoming call still rings, and accepting it answers an error naming why} \
    {*}$mu_env -body {
        c.conn feed [calls_jmi_in propose mu-sid peer@example.com/phone]
        c.conn clear
        set rc [catch {c.calls accept -sid mu-sid} err]
        list $rc $err [llength [c.conn get_written]]
    } -result [list 1 "accept: calls are unavailable, no media backend is open (webrtc: no library at $::mu_missing)" 0]

test media-unavailable-groupcall-errors \
    {groupcall start and join answer the same error} \
    {*}$mu_env -body {
        set a [catch {c.groupcall start -chat room@muc.example.com} e1]
        set b [catch {c.groupcall join -jid call@muc.example.com} e2]
        list $a [string match {start: calls are unavailable*} $e1] \
            $b [string match {join: calls are unavailable*} $e2]
    } -result {1 1 1 1}

test media-unavailable-is-logged \
    {the backend that would not open and that calls are off are logged as errors} -body {
        set lines [mu_logging {
            tacky_type create ::tacky_mu -transient 1 \
                -media-backend webrtc -webrtc-lib $::mu_missing
            ::tacky_mu destroy
        }]
        list [llength [lsearch -all -glob $lines \
                "media backend webrtc would not open (no library at $::mu_missing)"]] \
            [llength [lsearch -all -glob $lines \
                "media is unavailable, calls are off: media backend webrtc would not open: no library at $::mu_missing"]]
    } -cleanup tacky_media_reopen -result {1 1}

test media-unavailable-closes-the-open-backend \
    {a backend that will not open leaves none open, not the one before it} -body {
        set before [::tacky::media backend]
        tacky_type create ::tacky_mu -transient 1 \
            -media-backend webrtc -webrtc-lib $::mu_missing
        set after [::tacky_mu media backend]
        ::tacky_mu destroy
        list [expr {$before ne ""}] $after
    } -cleanup tacky_media_reopen -result {1 {}}

test media-unavailable-bad-name-is-still-an-error \
    {a -media-backend that names no backend is the embedder's mistake and still fails} -body {
        set rc [catch {tacky_type create ::tacky_mu -transient 1 -media-backend nosuch}]
        catch {::tacky_mu destroy}
        set rc
    } -result 1

# The boot itself, as every host runs it: ::tacky::core::wire::boot creates
# ::tacky::backend behind the host's sink. Last in the file, since the sink
# is the ::tacky ensemble the fixture above names its backend with.
proc mu_sink {msg} { lappend ::mu_frames $msg }
proc mu_boot_cleanup {} {
    catch {::tacky::backend destroy}
    catch {rename ::tacky {}}
    catch {tacky_media_reopen}
}

# Whether the adapter over the binding is in this build: the Android case
# below takes the binding away from it, as an archive without one has it.
testConstraint muAdapter [expr {![catch {package require tacky::media::native}]}]

test media-unavailable-boot-completes \
    {wire boot with a webrtc backend that will not open completes, the store opens, media reports unavailable} \
    -setup {set ::mu_frames {}} -body {
        ::tacky::core::wire::boot mu_sink -transient 1 \
            -media-backend webrtc -webrtc-lib $::mu_missing
        ::tacky::backend setting set -key mu_probe -value kept
        set st [::tacky::backend media status]
        list [info commands ::tacky::backend] \
            [::tacky::backend setting get -key mu_probe] \
            [::tacky::backend media backend] [dict get $st reason]
    } -cleanup mu_boot_cleanup \
    -result [list ::tacky::backend kept {} "no library at $::mu_missing"]

test media-unavailable-boot-without-binding \
    {the apk's case: webrtc by bare name with the binding not in the archive boots, media unavailable} \
    -constraints muAdapter -setup {
        set ::mu_frames {}
        set ::mu_binding $::tacky::media::native::Binding
        set ::tacky::media::native::Binding 0
    } -body {
        ::tacky::core::wire::boot mu_sink -transient 1 \
            -media-backend webrtc -webrtc-lib libtackymedia_webrtc.so
        ::tacky::backend setting set -key mu_probe -value kept
        set st [::tacky::backend media status]
        list [::tacky::backend setting get -key mu_probe] \
            [::tacky::backend media backend] [dict get $st requested] [dict get $st reason]
    } -cleanup {
        set ::tacky::media::native::Binding $::mu_binding
        mu_boot_cleanup
    } -result {kept {} webrtc {its native binding is not in this build}}
