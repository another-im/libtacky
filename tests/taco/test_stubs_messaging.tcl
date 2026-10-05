# The messaging features reserved in the wire API at 0.9.9-alpha6 and not
# implemented yet (lib/taco/modules/reserved.tcl): ephemeral messages
# (XEP-0466), spam reporting (XEP-0377), location (XEP-0080), contact cards,
# polls and WebXDC (XEP-0491). Each such method answers one
# error and does nothing else; the reserved arguments of `message send`
# (XEP-0513 mention fields, -forwarded) are accepted and ignored.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require json
package require tackywire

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
    {message send_location} {-jid alice@example.com -lat 52.52 -lon 13.40 -accuracy 20 -text Berlin} [sm_reserved "message send_location" XEP-0080] \
    {message send_contact} {-jid alice@example.com -contact_jid bob@example.com -name Bob} [sm_reserved "message send_contact" urn:another-im:contact:0] \
    {polls send} {-jid alice@example.com -question Lunch? -options {pizza sushi} -multiple 0} [sm_reserved "polls send" urn:another-im:poll:0] \
    {polls vote} {-jid alice@example.com -id p1 -choices {1}} [sm_reserved "polls vote" urn:another-im:poll:0] \
    {chats pin_message} {-jid alice@example.com -timestamp 1} [sm_reserved "chats pin_message" urn:another-im:pins:0] \
    {chats unpin_message} {-jid alice@example.com -timestamp 1} [sm_reserved "chats unpin_message" urn:another-im:pins:0] \
    {chats pinned_messages} {-jid alice@example.com} [sm_reserved "chats pinned_messages" urn:another-im:pins:0] \
    {polls close} {-jid alice@example.com -id p1} [sm_reserved "polls close" urn:another-im:poll:0] \
    {webxdc send_app} {-jid alice@example.com -path /tmp/app.xdc} [sm_reserved "webxdc send_app" XEP-0491] \
    {webxdc send_update} {-jid alice@example.com -app_id m1 -payload {{"a":1}}} [sm_reserved "webxdc send_update" XEP-0491] \
    {webxdc updates} {-jid alice@example.com -app_id m1 -since 0} [sm_reserved "webxdc updates" XEP-0491]]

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
    } -result {14 {}}

test stubs-a-tokened-call-answers-the-error-on-onerror-and-never-the-command \
    {with -command and -onerror, as tackywire calls a request, the error reaches -onerror and -command never runs} \
    {*}$common -body {
        set ::sm_got {}
        foreach {call opts want} $::sm_calls {
            tacky {*}$call -acc $acc {*}$opts \
                -command [list apply {{r} { lappend ::sm_got ok }}] \
                -onerror [list apply {{w m} { lappend ::sm_got [expr {$m eq $w}] }} $want]
        }
        list [llength $::sm_got] [lsort -unique $::sm_got]
    } -result {14 1}

test stubs-reserved-calls-send-store-and-advertise-nothing \
    {the reserved calls write no stanza, store no row, and leave what caps advertises unchanged} \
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
            [expr {[dict get [$::_client caps own] features] eq $before}]
    } -result {0 0 1}

test stubs-no-reserved-feature-is-advertised \
    {our disco features name none of the reserved protocols: ephemeral, explicit or room mentions, link metadata, location, reporting, WebXDC, Tacky's own poll, pins, forwarded and contact namespaces} \
    {*}$common -body {
        set hits {}
        foreach f [dict get [$::_client caps own] features] {
            foreach pat {*ephemeral* *mention* *mmn* *link-metadata* *geoloc*
                         *reporting* *webxdc* urn:another-im:poll* urn:another-im:pins*
                         urn:another-im:forwarded* urn:another-im:contact*} {
                if {[string match $pat $f]} { lappend hits $f }
            }
        }
        set hits
    } -result {}

test stubs-send-with-explicit-mention-fields-sends-the-plain-message \
    {message send takes a mention's reserved XEP-0513 fields (kind, jid, occupant_id, role) and drops them: the stanza and the row are those of the XEP-0372 mention alone} \
    {*}$common -body {
        $::_client omemo set_enabled -jid alice@example.com -value 0
        tacky message send -acc $acc -chat alice@example.com -body "hi Bob" \
            -mentions [list [dict create begin 3 end 6 uri xmpp:bob@example.com \
                kind user jid bob@example.com occupant_id occ1 role participant]]
        set st [lindex [$::_client conn get_written] end]
        set ref [lindex [xsearch $st reference -ns urn:xmpp:reference:0] 0]
        set row [lindex [sm_latest alice@example.com] 0]
        list [xsearch $st body -get body] \
            [xsearch $ref -get {@type @begin @end @uri}] \
            [llength [xsearch $st reference]] [dict get $row mentions] \
            [dict exists $row forwarded]
    } -result {{hi Bob} {mention 3 6 xmpp:bob@example.com} 1 {{begin 3 end 6 uri xmpp:bob@example.com}} 0}

test stubs-send-with-forwarded-sends-the-plain-message \
    {message send -forwarded 1 is accepted and ignored: the message goes out and is stored as without it, unlabelled} \
    {*}$common -body {
        $::_client omemo set_enabled -jid alice@example.com -value 0
        tacky message send -acc $acc -chat alice@example.com -body "look at this" -forwarded 1
        set st [lindex [$::_client conn get_written] end]
        set row [lindex [sm_latest alice@example.com] 0]
        set extra [lmap c [xsearch $st *] {
            set ns [dict getdef $c ns ""]
            if {[string match *another-im* $ns] || [string match *forward* $ns]} { set ns } else continue
        }]
        list [xsearch $st body -get body] $extra [dict get $row content body] \
            [dict get $row server_status] [dict exists $row forwarded]
    } -result {{look at this} {} {look at this} pending 0}

test stubs-a-wire-frame-gets-the-reserved-error-on-its-token \
    {a request frame for a reserved method, through tackywire's dispatch, is answered with an error frame carrying the reserved error} \
    -setup {
        set ::smFrames {}
        ::tacky::wire::install_emit {apply {{json} {lappend ::smFrames $json}}}
        set ::smdir [file join [temporaryDirectory] sm-[pid]]
        file mkdir $::smdir
        taco_type create ::taco -media-backend datachannel -transient 1 \
            -config-dir $::smdir -data-dir $::smdir -cache-dir $::smdir
        ::taco account add -acc u@example.com
    } -cleanup {
        catch {::taco destroy}
        catch {rename ::tacky {}}
        file delete -force $::smdir
    } -body {
        ::tacky::wire::dispatch {["polls","send",{"acc":"u@example.com","jid":"a@example.com","question":"q","options":["x","y"],"multiple":false},"t1"]}
        ::tacky::wire::dispatch {["webxdc","updates",{"acc":"u@example.com","jid":"a@example.com","app_id":"m1"},"t2"]}
        ::tacky::wire::dispatch {["blocking","report",{"acc":"u@example.com","jid":"s@example.com","reason":"abuse"},"t3"]}
        update
        lmap f $::smFrames {
            set d [::json::json2dict $f]
            if {[lindex $d 0] ne "error"} continue
            lrange $d 0 2
        }
    } -result [list \
        [list error t1 [sm_reserved "polls send" urn:another-im:poll:0]] \
        [list error t2 [sm_reserved "webxdc updates" XEP-0491]] \
        [list error t3 [sm_reserved "blocking report" XEP-0377]]]
