# The messaging features reserved in the wire API at 0.9.9-alpha6 and not
# implemented yet (tacky/xmpp/modules/reserved.tcl): WebXDC (XEP-0491),
# XEP-0518 Payment Required (module payment) and XEP-0514 custom emoji
# (message send -custom_emoji; implemented for 1.1.9 and taken out again
# before its release, the user 2026-10-27), whose wire forms
# test_skeletons_messaging.tcl reads. (XEP-0377's blocking report is live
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

proc sm_reserved {what ref {since 0.9.9-alpha6}} {
    return "not implemented: $what ($ref; reserved in the API at $since)"
}

# Every reserved call with plausible arguments, and the error it answers.
set ::sm_calls [list \
    {webxdc send_app} {-jid alice@example.com -path /tmp/app.xdc} [sm_reserved "webxdc send_app" XEP-0491] \
    {webxdc send_update} {-jid alice@example.com -app_id m1 -payload {{"a":1}}} [sm_reserved "webxdc send_update" XEP-0491] \
    {webxdc updates} {-jid alice@example.com -app_id m1 -since 0} [sm_reserved "webxdc updates" XEP-0491] \
    {payment invoices} {} [sm_reserved "payment invoices" XEP-0518] \
    {payment get_invoice} {-jid bot@example.com -service chat -target bot@example.com} [sm_reserved "payment get_invoice" XEP-0518] \
    {payment pay} {-session inv1 -proof_type lightning-preimage -proof abc} [sm_reserved "payment pay" XEP-0518] \
    {payment dismiss} {-session inv1} [sm_reserved "payment dismiss" XEP-0518] \
    {message send} {-chat alice@example.com -body {hi :party:} -custom_emoji {{begin 3 end 10 name party algo sha-256 hash AAAA}}} [sm_reserved "message send -custom_emoji" XEP-0514 1.1.6]]

proc sm_latest {jid} {
    dict get [$::_client message messagestore get latest $jid] messages
}

test stubs-every-reserved-method-raises-the-reserved-error \
    {each reserved method, called plainly, fails with "not implemented: <call> (<XEP or namespace>; reserved in the API at <release>)", 0.9.9-alpha6 or 1.1.6} \
    {*}$common -body {
        set bad {}
        foreach {call opts want} $::sm_calls {
            set code [catch {tacky {*}$call -acc $acc {*}$opts} err]
            if {$code != 1 || $err ne $want} { lappend bad [list $call $code $err] }
        }
        list [expr {[llength $::sm_calls] / 3}] $bad
    } -result {8 {}}

test stubs-a-tokened-call-answers-the-error-on-onerror-and-never-the-command \
    {with -command and -onerror, as tacky::core::wire calls a request, the error reaches -onerror and -command never runs} \
    {*}$common -body {
        set ::sm_got {}
        foreach {call opts want} $::sm_calls {
            tacky {*}$call -acc $acc {*}$opts \
                -command [list apply {{r} { lappend ::sm_got ok }}] \
                -onerror [list apply {{w m} { lappend ::sm_got [expr {$m eq $w}] }} $want]
        }
        list [llength $::sm_got] [lsort -unique $::sm_got]
    } -result {8 1}

test stubs-reserved-calls-send-store-and-advertise-nothing \
    {the reserved calls write no stanza, store no row (a secret chat's full JID included), and leave what caps advertises unchanged} \
    {*}$common -body {
        $::_client conn configure -bound-jid user@test.example.com/res
        $::_client conn fire_ready 0
        set before [dict get [$::_client caps own] features]
        set n [llength [$::_client conn get_written]]
        foreach {call opts want} $::sm_calls {
            catch {tacky {*}$call -acc $acc {*}$opts}
        }
        list [expr {[llength [$::_client conn get_written]] - $n}] \
            [llength [sm_latest alice@example.com]] \
            [llength [sm_latest alice@example.com/phone]] \
            [expr {[dict get [$::_client caps own] features] eq $before}]
    } -result {0 0 0 1}

test stubs-no-reserved-feature-is-advertised \
    {our disco features name none of the reserved protocols (ephemeral messages, XEP-0466, are implemented since 1.1.9): custom emoji (XEP-0514), link metadata's vocabularies (XEP-0511 defines no feature), room mention notifications (XEP-0452; XEP-0513's explicit mentions are implemented), link metadata, reporting, WebXDC (pins are implemented, chatsync's urn:tacky:pins:0+notify; polls and contact cards since 1.1.5), OTR, XEP-0065's bytestreams (only their Jingle transport is spoken), payment} \
    {*}$common -body {
        set hits {}
        foreach f [dict get [$::_client caps own] features] {
            foreach pat {*mmn* *link-metadata* *ogp.me*
                         *rdf-syntax* *reporting* *webxdc* *otr* *bytestreams*
                         *payment* *markup:emoji*} {
                if {[string match $pat $f]} { lappend hits $f }
            }
        }
        set hits
    } -result {}

test stubs-a-wire-frame-gets-the-reserved-error-on-its-token \
    {a request frame for a reserved method, through tacky::core::wire's dispatch, is answered with an error frame carrying the reserved error} \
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
        ::tacky::core::wire::dispatch {["webxdc","send_app",{"acc":"u@example.com","jid":"a@example.com","path":"/tmp/x.xdc"},"t1"]}
        ::tacky::core::wire::dispatch {["webxdc","updates",{"acc":"u@example.com","jid":"a@example.com","app_id":"m1"},"t2"]}
        ::tacky::core::wire::dispatch {["payment","pay",{"acc":"u@example.com","session":"inv1","proof_type":"lightning-preimage","proof":"abc"},"t8"]}
        ::tacky::core::wire::dispatch {["payment","invoices",{"acc":"u@example.com"},"t9"]}
        ::tacky::core::wire::dispatch {["linkmeta","preview",{"acc":"u@example.com","url":"https://example.com/"},"t11"]}
        ::tacky::core::wire::dispatch {["message","send",{"acc":"u@example.com","chat":"a@example.com","body":"x","custom_emoji":[{"begin":0,"end":1,"algo":"sha-256","hash":"AAAA"}]},"t12"]}
        update
        lmap f $::smFrames {
            set d [::tacky::core::json::parse $f]
            if {[lindex $d 0] ne "error"} continue
            lrange $d 0 2
        }
    } -result [list \
        [list error t1 [sm_reserved "webxdc send_app" XEP-0491]] \
        [list error t2 [sm_reserved "webxdc updates" XEP-0491]] \
        [list error t8 [sm_reserved "payment pay" XEP-0518]] \
        [list error t9 [sm_reserved "payment invoices" XEP-0518]] \
        [list error t11 "linkmeta preview: link_previews is not always"] \
        [list error t12 [sm_reserved "message send -custom_emoji" XEP-0514 1.1.6]]]

test stubs-a-send-without-custom-emoji-is-sent-as-before \
    {message send with an empty -custom_emoji, the 1.1.5 call, stores its row and writes its stanza as a send without it does} \
    {*}$common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        $::_client conn configure -bound-jid user@test.example.com/res
        $::_client conn fire_ready 0
        set n [llength [$::_client conn get_written]]
        tacky message send -acc $acc -chat bob@example.com -body plain -custom_emoji {}
        set msgs [lmap s [lrange [$::_client conn get_written] $n end] {
            if {[dict get $s tag] ne "message"} continue
            xsearch $s body -get body
        }]
        list $msgs [dict get [lindex [sm_latest bob@example.com] end] content body]
    } -result {plain plain}

# XEP-0514 was implemented for 1.1.9 and taken out before that release (the
# user, 2026-10-27). The audit of that day (H2) measured its parse at seconds
# a message for 64 emoji x 75 hashes over thousands of <file-sharing/>s; with
# the markup unread again such a message is its body text, in normal time.
test stubs-a-custom-emoji-flood-is-only-its-text \
    {a contact's message of 64 emoji spans of 75 hashes each beside 2000 empty <file-sharing/>s is stored as its body text, with no custom emoji, in well under a second} \
    {*}$common -body {
        $::_client conn configure -bound-jid user@test.example.com/res
        $::_client conn fire_ready 0
        $::_client roster StoreItem [j item -jid carol@example.com -subscription both]
        $::_client omemo set_enabled -jid carol@example.com -value 0
        set body [string repeat x 64]
        set spans {}
        for {set i 0} {$i < 64} {incr i} {
            set hashes {}
            for {set h 0} {$h < 75} {incr h} { lappend hashes sha-256 [binary encode base64 [format %032d $h]] }
            lappend spans [dict create begin $i end [expr {$i + 1}] name e$i hashes $hashes]
        }
        set markup [emojimarkup::markup $spans]
        set stanza [j message -type chat -id flood1 -from carol@example.com/pc -to user@test.example.com/res {
            j body -body $body
        }]
        set kids [dict get $stanza children]
        lappend kids $markup
        for {set i 0} {$i < 2000} {incr i} { lappend kids [j file-sharing -ns urn:xmpp:sfs:0] }
        dict set stanza children $kids
        set t0 [clock microseconds]
        $::_client conn feed $stanza
        update
        set ms [expr {([clock microseconds] - $t0) / 1000}]
        set row [lindex [sm_latest carol@example.com] end]
        list [dict get $row content body] [dict exists $row custom_emoji] [expr {$ms < 1000 ? "fast" : "slow $ms ms"}]
    } -result [list [string repeat x 64] 0 fast]
