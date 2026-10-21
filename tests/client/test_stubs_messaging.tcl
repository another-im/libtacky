# The messaging features reserved in the wire API at 0.9.9-alpha6 and not
# implemented yet (tacky/xmpp/modules/reserved.tcl): ephemeral messages
# (XEP-0466), spam reporting (XEP-0377), contact cards,
# polls, WebXDC (XEP-0491), OTR v3 secret chats (module otr; the
# implementation is on branch otr-v3-secret-chats), the SOCKS5 path of direct
# file transfer (XEP-0065 proxies and the XEP-0260 transport order, in
# jinglefile) and XEP-0518 Payment Required (module payment). Each such method answers one
# error and does nothing else. (The XEP-0513 mention fields of `message
# send`, reserved here once, are live since 1.0.5: test_message_mentions.tcl.)
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::core::wire

set acc user@test.example.com
set common [tacky_env -mock conn -account $acc]

proc sm_reserved {what ref} {
    return "not implemented: $what ($ref; reserved in the API at 0.9.9-alpha6)"
}

# Every reserved call with plausible arguments, and the error it answers.
set ::sm_calls [list \
    {ephemeral set_timer} {-jid alice@example.com -seconds 86400} [sm_reserved "ephemeral set_timer" XEP-0466] \
    {ephemeral get_timer} {-jid alice@example.com} [sm_reserved "ephemeral get_timer" XEP-0466] \
    {blocking report} {-jid spam@example.com -reason spam -text hi -ids {a b}} [sm_reserved "blocking report" XEP-0377] \
    {message send_contact} {-jid alice@example.com -contact_jid bob@example.com -name Bob} [sm_reserved "message send_contact" urn:tacky:contact:0] \
    {polls send} {-jid alice@example.com -question Lunch? -options {pizza sushi} -multiple 0} [sm_reserved "polls send" urn:tacky:poll:0] \
    {polls vote} {-jid alice@example.com -id p1 -choices {1}} [sm_reserved "polls vote" urn:tacky:poll:0] \
    {polls close} {-jid alice@example.com -id p1} [sm_reserved "polls close" urn:tacky:poll:0] \
    {webxdc send_app} {-jid alice@example.com -path /tmp/app.xdc} [sm_reserved "webxdc send_app" XEP-0491] \
    {webxdc send_update} {-jid alice@example.com -app_id m1 -payload {{"a":1}}} [sm_reserved "webxdc send_update" XEP-0491] \
    {webxdc updates} {-jid alice@example.com -app_id m1 -since 0} [sm_reserved "webxdc updates" XEP-0491] \
    {otr start} {-jid alice@example.com/phone} [sm_reserved "otr start" "OTR v3 secret chats"] \
    {otr end} {-jid alice@example.com/phone} [sm_reserved "otr end" "OTR v3 secret chats"] \
    {otr forget} {-jid alice@example.com/phone} [sm_reserved "otr forget" "OTR v3 secret chats"] \
    {otr state} {-jid alice@example.com/phone} [sm_reserved "otr state" "OTR v3 secret chats"] \
    {otr fingerprint} {} [sm_reserved "otr fingerprint" "OTR v3 secret chats"] \
    {otr verify} {-jid alice@example.com/phone -value 1} [sm_reserved "otr verify" "OTR v3 secret chats"] \
    {otr smp_start} {-jid alice@example.com/phone -secret s3cret -question {Our first city?}} [sm_reserved "otr smp_start" "OTR v3 secret chats"] \
    {otr smp_respond} {-jid alice@example.com/phone -secret s3cret} [sm_reserved "otr smp_respond" "OTR v3 secret chats"] \
    {otr accept} {-jid alice@example.com/phone} [sm_reserved "otr accept" "OTR v3 secret chats"] \
    {otr decline} {-jid alice@example.com/phone} [sm_reserved "otr decline" "OTR v3 secret chats"] \
    {otr smp_abort} {-jid alice@example.com/phone} [sm_reserved "otr smp_abort" "OTR v3 secret chats"] \
    {otr resources} {-jid alice@example.com} [sm_reserved "otr resources" "OTR v3 secret chats"] \
    {otr pull} {-event State -jid alice@example.com/phone} [sm_reserved "otr pull" "OTR v3 secret chats"] \
    {jinglefile proxies} {} [sm_reserved "jinglefile proxies" XEP-0065] \
    {jinglefile set_proxy} {-jid proxy.test.example.com} [sm_reserved "jinglefile set_proxy" XEP-0065] \
    {jinglefile proxy} {} [sm_reserved "jinglefile proxy" XEP-0065] \
    {jinglefile set_transports} {-transports {datachannel socks5 ibb}} [sm_reserved "jinglefile set_transports" XEP-0260] \
    {jinglefile transports} {} [sm_reserved "jinglefile transports" XEP-0260] \
    {payment invoices} {} [sm_reserved "payment invoices" XEP-0518] \
    {payment get_invoice} {-jid bot@example.com -service chat -target bot@example.com} [sm_reserved "payment get_invoice" XEP-0518] \
    {payment pay} {-session inv1 -proof_type lightning-preimage -proof abc} [sm_reserved "payment pay" XEP-0518] \
    {payment dismiss} {-session inv1} [sm_reserved "payment dismiss" XEP-0518]]

proc sm_latest {jid} {
    dict get [$::_client message messagestore get latest $jid] messages
}

test stubs-every-reserved-method-raises-the-reserved-error \
    {each reserved method, called plainly, fails with "not implemented: <call> (<XEP or namespace>; reserved in the API at 0.9.9-alpha6)"} \
    {*}$common -body {
        set bad {}
        foreach {call opts want} $::sm_calls {
            set code [catch {tacky {*}$call -acc $acc {*}$opts} err]
            if {$code != 1 || $err ne $want} { lappend bad [list $call $code $err] }
        }
        list [expr {[llength $::sm_calls] / 3}] $bad
    } -result {32 {}}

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
    } -result {32 1}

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
    {our disco features name none of the reserved protocols: ephemeral, room mention notifications (XEP-0452; XEP-0513's explicit mentions are implemented), link metadata, reporting, WebXDC, Tacky's own poll and contact namespaces (pins are implemented, chatsync's urn:tacky:pins:0+notify), OTR, SOCKS5 bytestreams and their Jingle transport, payment} \
    {*}$common -body {
        set hits {}
        foreach f [dict get [$::_client caps own] features] {
            foreach pat {*ephemeral* *mmn* *link-metadata*
                         *reporting* *webxdc* urn:tacky:poll*
                         urn:tacky:contact* *otr* *bytestreams* *s5b*
                         *payment*} {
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
        ::tacky::core::wire::dispatch {["polls","send",{"acc":"u@example.com","jid":"a@example.com","question":"q","options":["x","y"],"multiple":false},"t1"]}
        ::tacky::core::wire::dispatch {["webxdc","updates",{"acc":"u@example.com","jid":"a@example.com","app_id":"m1"},"t2"]}
        ::tacky::core::wire::dispatch {["blocking","report",{"acc":"u@example.com","jid":"s@example.com","reason":"abuse"},"t3"]}
        ::tacky::core::wire::dispatch {["otr","smp_start",{"acc":"u@example.com","jid":"a@example.com/phone","secret":"s","question":"q"},"t4"]}
        ::tacky::core::wire::dispatch {["otr","state",{"acc":"u@example.com","jid":"a@example.com/phone"},"t5"]}
        ::tacky::core::wire::dispatch {["jinglefile","set_transports",{"acc":"u@example.com","transports":["socks5","ibb"]},"t6"]}
        ::tacky::core::wire::dispatch {["jinglefile","proxies",{"acc":"u@example.com"},"t7"]}
        ::tacky::core::wire::dispatch {["payment","pay",{"acc":"u@example.com","session":"inv1","proof_type":"lightning-preimage","proof":"abc"},"t8"]}
        ::tacky::core::wire::dispatch {["payment","invoices",{"acc":"u@example.com"},"t9"]}
        update
        lmap f $::smFrames {
            set d [::tacky::core::json::parse $f]
            if {[lindex $d 0] ne "error"} continue
            lrange $d 0 2
        }
    } -result [list \
        [list error t1 [sm_reserved "polls send" urn:tacky:poll:0]] \
        [list error t2 [sm_reserved "webxdc updates" XEP-0491]] \
        [list error t3 [sm_reserved "blocking report" XEP-0377]] \
        [list error t4 [sm_reserved "otr smp_start" "OTR v3 secret chats"]] \
        [list error t5 [sm_reserved "otr state" "OTR v3 secret chats"]] \
        [list error t6 [sm_reserved "jinglefile set_transports" XEP-0260]] \
        [list error t7 [sm_reserved "jinglefile proxies" XEP-0065]] \
        [list error t8 [sm_reserved "payment pay" XEP-0518]] \
        [list error t9 [sm_reserved "payment invoices" XEP-0518]]]
