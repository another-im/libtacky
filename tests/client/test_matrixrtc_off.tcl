# A build without MatrixRTC (protocols.mk WITH_MATRIXRTC=0, with Olm on;
# design 1.3 section 4.1a, since 1.3.0): the client has no matrixrtc module,
# advertises no https://ns.another.im/matrix-rtc/0 even with Matrix on and the gateway
# carrying it, and groupcall's start and join on a Matrix chat answer
# {TACKY NOT_BUILT matrixrtc} instead of making a Muji call there. Every
# test holds only where MatrixRTC is left out (matrixrtcOff); a build with
# it runs test_matrixrtc.tcl instead.
# protocols: olm
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::matrixfixture
package require tacky::callshelpers
package require tacky::mockmedia
package require tacky::olm
package require tacky::xmpp::matrix

namespace eval ::mxo {
    variable NS https://ns.another.im/matrix-rtc/0
    variable env [::mxg::makeEnv {} {
        mockmedia::reset
        ::tacky::media open mock
        set ::mxg::ExtraFeatures [list $::mxo::NS]
    }]
}

test matrixrtc-off-no-module-and-nothing-advertised \
    {without MatrixRTC the client has no matrixrtc module and no https://ns.another.im/matrix-rtc/0 in caps, Matrix on} \
    -constraints matrixrtcOff {*}$::mxo::env -body {
        ::mxg::up c
        list [c has matrixrtc] [c matrix Enabled] \
            [expr {$::mxo::NS in [set [c caps info vars features]]}]
    } -result {0 1 0}

test matrixrtc-off-start-on-a-matrix-chat-is-not-built \
    {groupcall start on a Matrix DM answers {TACKY NOT_BUILT matrixrtc}, nothing sent to the chat} \
    -constraints matrixrtcOff {*}$::mxo::env -body {
        ::mxg::up c
        ::mxg::dm
        set code [catch {c groupcall start -chat $::mxg::BOBJID} msg opts]
        list $code [dict get $opts -errorcode] \
            [string match {groupcall start: this build has no MatrixRTC*WITH_MATRIXRTC=0*} $msg]
    } -result {1 {TACKY NOT_BUILT matrixrtc} 1}

test matrixrtc-off-join-on-a-matrix-chat-is-not-built \
    {groupcall join on a Matrix DM's JID answers {TACKY NOT_BUILT matrixrtc}} \
    -constraints matrixrtcOff {*}$::mxo::env -body {
        ::mxg::up c
        ::mxg::dm
        set code [catch {c groupcall join -jid $::mxg::BOBJID} msg opts]
        list $code [dict get $opts -errorcode]
    } -result {1 {TACKY NOT_BUILT matrixrtc}}

test matrixrtc-off-a-plain-chat-is-a-muji-call-still \
    {an XMPP chat's groupcall start is not refused as MatrixRTC's in a build without it} \
    -constraints matrixrtcOff {*}$::mxo::env -body {
        ::mxg::up c
        set code [catch {c groupcall start -chat romeo@montague.lit} msg opts]
        expr {!$code || [lrange [dict getdef $opts -errorcode {}] 0 1] ne {TACKY NOT_BUILT}}
    } -result 1

test matrixrtc-off-screen-share-on-a-matrix-chat-is-not-built \
    {groupcall set_screen_share on a Matrix DM's JID answers {TACKY NOT_BUILT matrixrtc} (since 1.3.0)} \
    -constraints matrixrtcOff {*}$::mxo::env -body {
        ::mxg::up c
        ::mxg::dm
        set code [catch {c groupcall set_screen_share -jid $::mxg::BOBJID -enabled 1} msg opts]
        list $code [dict get $opts -errorcode]
    } -result {1 {TACKY NOT_BUILT matrixrtc}}
