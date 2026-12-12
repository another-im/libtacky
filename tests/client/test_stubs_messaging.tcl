# What is left of the messaging features reserved in the wire API at
# 0.9.9-alpha6: none of them is reserved any more. WebXDC (XEP-0491) is
# live since 1.2.0: test_webxdc.tcl (XEP-0518 Payment Required, live from
# 1.2.0, is parked for 1.4 since 1.3.0), and here only what is still not
# advertised is checked. (XEP-0514 custom emoji, reserved here
# once, are not supported: `message send -custom_emoji` is gone.) (XEP-0377's
# blocking report is live
# since 1.1.9: test_blocking.tcl; XEP-0466 ephemeral messages and XEP-0441 MAM
# preferences, reserved here once, too: test_ephemeral.tcl,
# test_mamprefs.tcl.) Each such method answers one error and
# does nothing else. (Contact cards and polls, reserved here once, are live
# since 1.1.5: test_content.tcl; XEP-0511 link previews, reserved here at
# first, are live since 1.1.6: test_linkmeta.tcl, and here only a preview
# asked for under the default setting is refused on its token.) (jinglefile's XEP-0065 proxies and XEP-0260
# transport order, reserved here once, are live since 1.1.0:
# test_jinglefile_s5b.tcl; OTR v3 secret chats, module otr, since 1.1.0:
# test_otr.tcl.) (The XEP-0513 mention fields of `message
# send`, reserved here once, are live since 1.0.5: test_message_mentions.tcl.)
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::core::wire

set acc user@test.example.com
set common [tacky_env -mock conn -account $acc]


test stubs-no-reserved-feature-is-advertised \
    {our disco features name none of these (ephemeral messages, XEP-0466, are implemented since 1.1.9; XEP-0518's urn:xmpp:payment:0, advertised in 1.2, is not since 1.3.0): custom emoji (XEP-0514, not supported), link metadata's vocabularies (XEP-0511 defines no feature), room mention notifications (XEP-0452; XEP-0513's explicit mentions are implemented), link metadata, reporting, WebXDC (XEP-0491 defines no feature; pins are implemented, chatsync's https://ns.another.im/pins/0+notify; polls and contact cards since 1.1.5), XEP-0065's bytestreams (only their Jingle transport is spoken); OTR's XEP-0378 urn:xmpp:otr:0 is advertised since 1.3.11, test_otr.tcl} \
    {*}$common -body {
        set hits {}
        foreach f [dict get [$::_client caps own] features] {
            foreach pat {*mmn* *link-metadata* *ogp.me*
                         *rdf-syntax* *reporting* *webxdc* *bytestreams*
                         *markup:emoji* *xmpp:payment*} {
                if {[string match $pat $f]} { lappend hits $f }
            }
        }
        set hits
    } -result {}

test stubs-a-wire-frame-gets-the-reserved-error-on-its-token \
    {a link preview asked for under the default setting, through tacky::core::wire's dispatch, is answered with an error frame on its token} \
    -setup {
        set ::smFrames {}
        ::tacky::core::wire::install_emit {apply {{json} {lappend ::smFrames $json}}}
        set ::smdir [file join [temporaryDirectory] sm-[pid]]
        file mkdir $::smdir
        tacky_type create ::tacky::backend -media-backend remote -transient 1 \
            -config-dir $::smdir -data-dir $::smdir -cache-dir $::smdir
        ::tacky::backend account add -acc u@example.com
    } -cleanup {
        catch {::tacky::backend destroy}
        catch {rename ::tacky {}}
        file delete -force $::smdir
    } -body {
        ::tacky::core::wire::dispatch {["linkmeta","preview",{"acc":"u@example.com","url":"https://example.com/"},"t11"]}
        update
        lmap f $::smFrames {
            set d [::tacky::core::json::parse $f]
            if {[lindex $d 0] ne "error"} continue
            lrange $d 0 2
        }
    } -result [list \
        [list error t11 "linkmeta preview: link_previews is not always"]]

