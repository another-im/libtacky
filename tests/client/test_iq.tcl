package require tcltest
namespace import ::tcltest::*
package require tacky::xmpp::client

# --- test helpers ---

variable iq_test_sent {}

proc iqTestSendCmd {stanza} {
    lappend ::iq_test_sent $stanza
}

proc iqTestOwnJid {} {
    return user@server.example.org/res
}

set common {-setup {
    set iq_test_sent {}
    iq .iq -send-command iqTestSendCmd -own-jid-command iqTestOwnJid
} -cleanup {
    .iq destroy
}}

# --- handler tests ---

test iq-handler-register "handler registers request handler" {*}$common -body {
    set received {}
    .iq handler get jabber:iq:version {apply {{stanza} {
        lappend ::received $stanza
    }}}
    .iq feed [j iq -type get -id 1 -from user@example.org {
        j query -ns jabber:iq:version
    }]
    llength $received
} -result {1}

test iq-handler-get-and-set "handler distinguishes get and set" {*}$common -body {
    set got_get 0
    set got_set 0
    .iq handler get urn:test {apply {{stanza} { incr ::got_get }}}
    .iq handler set urn:test {apply {{stanza} { incr ::got_set }}}
    .iq feed [j iq -type get -id 1 {j query -ns urn:test}]
    .iq feed [j iq -type set -id 2 {j query -ns urn:test}]
    list $got_get $got_set
} -result {1 1}

test iq-unhandler "unhandler removes request handler" {*}$common -body {
    set received 0
    .iq handler get urn:test {apply {{stanza} { incr ::received }}}
    .iq feed [j iq -type get -id 1 {j query -ns urn:test}]
    .iq unhandler get urn:test
    .iq feed [j iq -type get -id 2 {j query -ns urn:test}]
    list $received [llength $iq_test_sent]
} -result {1 1}

# --- feed request tests ---

test iq-feed-unknown-request "feed sends error for unknown request" {*}$common -body {
    .iq feed [j iq -type get -id 123 -from user@example.org {
        j query -ns urn:unknown
    }]
    set sent [lindex $iq_test_sent 0]
    list [xsearch $sent -get @type] [xsearch $sent -get @to] [xsearch $sent -get @id]
} -result {error user@example.org 123}

test iq-feed-unknown-request-is-service-unavailable "an IQ get or set nobody handles is answered service-unavailable (RFC 6120 8.4)" {*}$common -body {
    .iq feed [j iq -type set -id 7 -from user@example.org/r {
        j query -ns urn:unknown
    }]
    set sent [lindex $iq_test_sent 0]
    list [xsearch $sent -get @type] [xsearch $sent error -get @type] \
        [dict get [lindex [xsearch $sent error 0] 0] tag] \
        [dict get [lindex [xsearch $sent error 0] 0] ns]
} -result {error cancel service-unavailable urn:ietf:params:xml:ns:xmpp-stanzas}

test iq-feed-unknown-request-no-from "feed sends error without to when no from" {*}$common -body {
    .iq feed [j iq -type get -id 123 {j query -ns urn:unknown}]
    set sent [lindex $iq_test_sent 0]
    list [xsearch $sent -get @type] [xsearch $sent -get @to]
} -result {error {}}

# --- feed response tests ---

test iq-feed-response-result "feed calls response handler for result" {*}$common -body {
    set received {}
    .iq request -to user@example.org -payload [j query -ns urn:test] \
        -command {apply {{stanza} { set ::received $stanza }}}
    set sentId [xsearch [lindex $iq_test_sent 0] -get @id]
    .iq feed [j iq -type result -id $sentId -from user@example.org {
        j query -ns urn:test
    }]
    expr {$received ne ""}
} -result {1}

test iq-feed-response-from-the-other-idn-spelling "an answer from the U-label of the domain a request went to as an A-label, or the other way round, is its answer" {*}$common -body {
    set received {}
    .iq request -to user@xn--mnchen-3ya.de -payload [j query -ns urn:test] \
        -command {apply {{stanza} { lappend ::received a }}}
    .iq request -to user@münchen.de/res -payload [j query -ns urn:test] \
        -command {apply {{stanza} { lappend ::received u }}}
    set idA [xsearch [lindex $iq_test_sent 0] -get @id]
    set idU [xsearch [lindex $iq_test_sent 1] -get @id]
    .iq feed [j iq -type result -id $idA -from user@MÜNCHEN.de]
    .iq feed [j iq -type result -id $idU -from user@xn--mnchen-3ya.de/res]
    set received
} -result {a u}

test iq-feed-response-error "feed calls response handler for error" {*}$common -body {
    set received_type {}
    .iq request -to user@example.org -payload [j query -ns urn:test] \
        -command {apply {{stanza} { set ::received_type [xsearch $stanza -get @type] }}}
    set sentId [xsearch [lindex $iq_test_sent 0] -get @id]
    .iq feed [j iq -type error -id $sentId -from user@example.org]
    set received_type
} -result {error}

test iq-feed-response-cleanup "feed removes response handler after call" {*}$common -body {
    set call_count 0
    .iq request -to user@example.org -payload [j query -ns urn:test] \
        -command {apply {{stanza} { incr ::call_count }}}
    set sentId [xsearch [lindex $iq_test_sent 0] -get @id]
    .iq feed [j iq -type result -id $sentId -from user@example.org]
    .iq feed [j iq -type result -id $sentId -from user@example.org]
    set call_count
} -result {1}

test iq-feed-response-no-to-with-from "feed routes response with from when request had no to" {*}$common -body {
    set received {}
    .iq request -payload [j query -ns urn:test] \
        -command {apply {{stanza} { set ::received $stanza }}}
    set sentId [xsearch [lindex $iq_test_sent 0] -get @id]
    # Real servers include from= in responses to server-directed requests
    .iq feed [j iq -type result -id $sentId -from server.example.org {
        j query -ns urn:test
    }]
    expr {$received ne ""}
} -result {1}

test iq-feed-response-no-to-no-from "feed routes response without from when request had no to" {*}$common -body {
    set received {}
    .iq request -payload [j query -ns urn:test] \
        -command {apply {{stanza} { set ::received $stanza }}}
    set sentId [xsearch [lindex $iq_test_sent 0] -get @id]
    .iq feed [j iq -type result -id $sentId {j query -ns urn:test}]
    expr {$received ne ""}
} -result {1}

test iq-feed-response-exact-from-preferred "feed prefers exact from match over empty fallback" {*}$common -body {
    set result_a {}
    set result_b {}
    .iq request -to user@example.org -payload [j query -ns urn:a] \
        -command {apply {{stanza} { set ::result_a got }}}
    .iq request -payload [j query -ns urn:b] \
        -command {apply {{stanza} { set ::result_b got }}}
    set sentA [lindex $iq_test_sent 0]
    set sentB [lindex $iq_test_sent 1]
    set idA [xsearch $sentA -get @id]
    set idB [xsearch $sentB -get @id]
    # Response from user@example.org should hit the exact match, not the fallback
    .iq feed [j iq -type result -id $idA -from user@example.org]
    list $result_a $result_b
} -result {got {}}

test iq-feed-response-no-handler "feed ignores response without handler" {*}$common -body {
    .iq feed [j iq -type result -id 999 -from user@example.org]
    llength $iq_test_sent
} -result {0}

test iq-feed-response-own-bare-matches-no-to "own bare jid answers server-directed request" {*}$common -body {
    set received {}
    .iq request -payload [j query -ns urn:test] \
        -command {apply {{stanza} { set ::received got }}}
    set sentId [xsearch [lindex $iq_test_sent 0] -get @id]
    .iq feed [j iq -type result -id $sentId -from user@server.example.org]
    set received
} -result {got}

test iq-feed-response-own-full-jid-answers-server-directed "this session's own full JID answers a request with no to, and one to our bare JID, as ejabberd answers <remove/>; another of our resources answers neither" {*}$common -body {
    set ::received {}
    foreach to {"" user@server.example.org} {
        foreach from {user@server.example.org/other user@SERVER.example.org/res} {
            set args [expr {$to eq "" ? {} : [list -to $to]}]
            .iq request {*}$args -payload [j query -ns urn:test] \
                -command [list apply {{from stanza} { lappend ::received $from }} $from]
            set sentId [xsearch [lindex $iq_test_sent end] -get @id]
            .iq feed [j iq -type result -id $sentId -from $from]
        }
    }
    set ::received
} -result {user@SERVER.example.org/res user@SERVER.example.org/res}

test iq-feed-response-no-from-matches-own-bare "no-from response answers own-bare-directed request" {*}$common -body {
    set received {}
    .iq request -to user@server.example.org -payload [j query -ns urn:test] \
        -command {apply {{stanza} { set ::received got }}}
    set sentId [xsearch [lindex $iq_test_sent 0] -get @id]
    .iq feed [j iq -type result -id $sentId]
    set received
} -result {got}

test iq-feed-response-spoofed-from-ignored "response from an unrelated sender does not match" {*}$common -body {
    set received {}
    .iq request -to room@muc.example.org -payload [j query -ns urn:a] \
        -command {apply {{stanza} { set ::received got }}}
    .iq request -payload [j query -ns urn:b] \
        -command {apply {{stanza} { set ::received got }}}
    set idA [xsearch [lindex $iq_test_sent 0] -get @id]
    set idB [xsearch [lindex $iq_test_sent 1] -get @id]
    .iq feed [j iq -type result -id $idA -from evil@evil.example]
    .iq feed [j iq -type result -id $idB -from evil@evil.example]
    set received
} -result {}

# --- request tests ---

test iq-request-basic "request sends iq stanza" {*}$common -body {
    .iq request -to user@example.org -payload [j query -ns urn:test]
    set sent [lindex $iq_test_sent 0]
    list [xsearch $sent -get @type] [xsearch $sent -get @to] [xsearch $sent query -get ns]
} -result {get user@example.org urn:test}

test iq-request-type-set "request with -type set" {*}$common -body {
    .iq request -type set -to user@example.org -payload [j query -ns urn:test]
    set sent [lindex $iq_test_sent 0]
    xsearch $sent -get @type
} -result {set}

test iq-request-no-to "request without -to omits to attribute" {*}$common -body {
    .iq request -payload [j query -ns urn:test]
    set sent [lindex $iq_test_sent 0]
    xsearch $sent -get @to
} -result {}

test iq-request-custom-id "request with custom -id" {*}$common -body {
    .iq request -id my-custom-id -payload [j query -ns urn:test]
    set sent [lindex $iq_test_sent 0]
    xsearch $sent -get @id
} -result {my-custom-id}

test iq-request-auto-id "request generates unique ids" {*}$common -body {
    .iq request -payload [j query -ns urn:test]
    .iq request -payload [j query -ns urn:test]
    set id1 [xsearch [lindex $iq_test_sent 0] -get @id]
    set id2 [xsearch [lindex $iq_test_sent 1] -get @id]
    expr {$id1 ne $id2}
} -result {1}

# --- respond tests ---

test iq-respond-basic "respond sends result iq" {*}$common -body {
    set request [j iq -type get -id 123 -from user@example.org {j query -ns urn:test}]
    .iq respond -for $request -payload [j query -ns urn:test]
    set sent [lindex $iq_test_sent 0]
    list [xsearch $sent -get @type] [xsearch $sent -get @to] [xsearch $sent -get @id]
} -result {result user@example.org 123}

test iq-respond-error "respond with -type error" {*}$common -body {
    set request [j iq -type get -id 123 -from user@example.org {j query -ns urn:test}]
    .iq respond -type error -for $request -payload [j error -type cancel]
    set sent [lindex $iq_test_sent 0]
    xsearch $sent -get @type
} -result {error}

test iq-respond-no-from "respond without from omits to" {*}$common -body {
    set request [j iq -type get -id 123 {j query -ns urn:test}]
    .iq respond -for $request -payload [j query -ns urn:test]
    set sent [lindex $iq_test_sent 0]
    xsearch $sent -get @to
} -result {}

# --- response timeouts ---

# The clock only runs while the session is up, so these arm it explicitly.
proc iqTestLiveRequest {args} {
    .iq live 1
    .iq request {*}$args
}

proc iqTestWait {var ms} {
    set after_id [after $ms [list set ::$var timeout]]
    vwait ::$var
    after cancel $after_id
}

test iq-timeout-answers-handler "an unanswered request gets a timeout error stanza" {*}$common -body {
    set ::iq_to {}
    iqTestLiveRequest -to peer@example.org -timeout 30 \
        -payload [j query -ns urn:test] \
        -command {apply {{stanza} {set ::iq_to $stanza}}}
    iqTestWait iq_to 2000
    list [xsearch $::iq_to -get @type] \
        [xsearch $::iq_to error * -get tag] \
        [xsearch $::iq_to error text -get body] \
        [xsearch $::iq_to -get @from]
} -result {error remote-server-timeout {No response from the server} peer@example.org}

test iq-timeout-cancelled-by-response "a response stops the timer" {*}$common -body {
    set ::iq_calls {}
    iqTestLiveRequest -to peer@example.org -timeout 30 \
        -payload [j query -ns urn:test] \
        -command {apply {{stanza} {lappend ::iq_calls [xsearch $stanza -get @type]}}}
    set id [xsearch [lindex $::iq_test_sent end] -get @id]
    .iq feed [j iq -type result -id $id -from peer@example.org]
    # Well past the timeout: the handler must not fire a second time.
    set ::iq_idle 0
    iqTestWait iq_idle 200
    set ::iq_calls
} -result {result}

test iq-timeout-off-while-disconnected "no clock runs before the session is up" {*}$common -body {
    set ::iq_to {}
    .iq request -to peer@example.org -timeout 30 \
        -payload [j query -ns urn:test] \
        -command {apply {{stanza} {set ::iq_to $stanza}}}
    set ::iq_idle 0
    iqTestWait iq_idle 200
    set ::iq_to
} -result {}

test iq-timeout-armed-on-connect "connecting starts the clock on a buffered request" {*}$common -body {
    set ::iq_to {}
    .iq request -to peer@example.org -timeout 30 \
        -payload [j query -ns urn:test] \
        -command {apply {{stanza} {set ::iq_to $stanza}}}
    .iq live 1
    iqTestWait iq_to 2000
    xsearch $::iq_to error * -get tag
} -result {remote-server-timeout}

test iq-timeout-disabled "a zero timeout waits forever" {*}$common -body {
    set ::iq_to {}
    iqTestLiveRequest -to peer@example.org -timeout 0 \
        -payload [j query -ns urn:test] \
        -command {apply {{stanza} {set ::iq_to $stanza}}}
    set ::iq_idle 0
    iqTestWait iq_idle 200
    set ::iq_to
} -result {}

test iq-timeout-disconnect-stops-clock "disconnecting stops a running clock" {*}$common -body {
    set ::iq_to {}
    iqTestLiveRequest -to peer@example.org -timeout 50 \
        -payload [j query -ns urn:test] \
        -command {apply {{stanza} {set ::iq_to $stanza}}}
    .iq live 0
    set ::iq_idle 0
    iqTestWait iq_idle 300
    set ::iq_to
} -result {}

test iq-response-matches-without-case "a response is matched to its request whatever the case of the JIDs' localpart and domain" {*}$common -body {
    set got {}
    .iq request -to Alice@Example.ORG/Phone -id c1 -payload [j query -ns urn:test] \
        -command {apply {{stanza} { lappend ::got [xsearch $stanza -get @type] }}}
    .iq feed [j iq -type result -id c1 -from alice@example.org/Phone]
    set got
} -result {result}

test iq-response-from-an-idn-own-domain-is-matched "with our own domain written as an A-label, an answer from the domain to a request sent with no to is ours, in either form of the domain" {*}$common -body {
    rename iqTestOwnJid iqTestOwnJidSaved
    proc iqTestOwnJid {} { return user@xn--mnchen-3ya.de/res }
    try {
        set got {}
        foreach {id from} {d1 xn--mnchen-3ya.de d2 münchen.de} {
            .iq request -id $id -payload [j query -ns urn:test] \
                -command {apply {{stanza} { lappend ::got [xsearch $stanza -get @type] }}}
            .iq feed [j iq -type result -id $id -from $from]
        }
    } finally {
        rename iqTestOwnJid ""
        rename iqTestOwnJidSaved iqTestOwnJid
    }
    set got
} -result {result result}

test iq-response-resource-keeps-its-case "a resource is compared as it is, so a different resource's answer is not the one asked for" {*}$common -body {
    set got {}
    .iq request -to alice@example.org/Phone -id c2 -payload [j query -ns urn:test] \
        -command {apply {{stanza} { lappend ::got [xsearch $stanza -get @type] }}}
    .iq feed [j iq -type result -id c2 -from alice@example.org/phone]
    set got
} -result {}

test iq-timeout-flapping-link-still-ends \
    "a link that drops and comes back faster than either clock still ends the request at its deadline" \
    {*}$common -body {
        .iq configure -offline-timeout 100
        set ::iq_to {}
        iqTestLiveRequest -to peer@example.org -timeout 100 \
            -payload [j query -ns urn:test] \
            -command {apply {{stanza} {set ::iq_to $stanza}}}
        # Every 40 ms the other clock, for well past timeout + offline.
        for {set i 0} {$i < 20 && $::iq_to eq ""} {incr i} {
            set ::iq_idle 0
            iqTestWait iq_idle 40
            .iq live [expr {$i % 2}]
        }
        xsearch $::iq_to error * -get tag
    } -result {remote-server-timeout}

test iq-timeout-held-runs-no-clock \
    "while the session is held (suspended) nothing times out, and the answer after the thaw is taken" \
    {*}$common -body {
        .iq configure -offline-timeout 50
        set ::iq_calls {}
        iqTestLiveRequest -to peer@example.org -timeout 50 \
            -payload [j query -ns urn:test] \
            -command {apply {{stanza} {lappend ::iq_calls [xsearch $stanza -get @type]}}}
        set id [xsearch [lindex $::iq_test_sent end] -get @id]
        .iq live held
        set ::iq_idle 0
        iqTestWait iq_idle 300
        set during $::iq_calls
        .iq live 1
        .iq feed [j iq -type result -id $id -from peer@example.org]
        list $during $::iq_calls
    } -result {{} result}

test iq-timeout-held-time-moves-the-deadline \
    "a request held past its deadline still gets its clock after the thaw rather than failing on it" \
    {*}$common -body {
        .iq configure -offline-timeout 50
        set ::iq_to {}
        iqTestLiveRequest -to peer@example.org -timeout 100 \
            -payload [j query -ns urn:test] \
            -command {apply {{stanza} {set ::iq_to $stanza}}}
        .iq live held
        set ::iq_idle 0
        iqTestWait iq_idle 300
        .iq live 1
        set ::iq_idle 0
        iqTestWait iq_idle 30
        set early $::iq_to
        iqTestWait iq_to 2000
        list $early [xsearch $::iq_to error * -get tag]
    } -result {{} remote-server-timeout}

# --- a request the stream refuses to write (XEP-0478) ---

# The session's refusal as it raises it: ARG with the stream's words.
proc iqTestRefusingSend {stanza} {
    return -code error -errorcode {TACKY tacky::core 1 ARG} \
        "send: the element is 5000 bytes written, over the 4096 this stream's server accepts in one element"
}

test iq-request-refused-by-the-stream-is-answered-policy-violation-once \
    "a request the stream refuses is answered once, policy-violation with the refusal's words, and never times out" \
    -setup {
        iq .iq -send-command iqTestRefusingSend -own-jid-command iqTestOwnJid
    } -cleanup {
        .iq destroy
    } -body {
        set ::iq_calls {}
        .iq live 1
        set r [.iq request -to peer@example.org -timeout 30 -payload [j query -ns urn:test] \
            -command {apply {{stanza} {lappend ::iq_calls $stanza}}}]
        set sync [llength $::iq_calls]
        set ::iq_idle 0
        iqTestWait iq_idle 200
        set a [lindex $::iq_calls 0]
        list $r $sync [llength $::iq_calls] [xsearch $a -get @type] [xsearch $a -get @from] \
            [xsearch $a error -get @type] [xsearch $a error * -get tag] \
            [string match "Not sent: send: the element is 5000 bytes*over the 4096*" [xsearch $a error text -get body]]
    } -result {1 0 1 error peer@example.org modify policy-violation 1}

# The real session's refusal of a stanza over the server's limit carries
# TOO_LARGE after the ARG (session.tcl send): it is answered the same way,
# not raised to the requester, whose error branch would otherwise never
# run (interop #29 c1753, 0048-2: a bookmarks write left pending).
proc iqTestTooLargeRequest {stanza} {
    return -code error -errorcode {TACKY tacky::core 1 ARG TOO_LARGE} "send: too large"
}

test iq-request-refused-too-large-is-answered-policy-violation \
    "a request the stream refuses as ARG TOO_LARGE is answered once, policy-violation, not raised" \
    -setup {
        iq .iq -send-command iqTestTooLargeRequest -own-jid-command iqTestOwnJid
    } -cleanup {
        .iq destroy
    } -body {
        set ::iq_calls {}
        .iq live 1
        set raised [catch {.iq request -to peer@example.org -timeout 30 -payload [j query -ns urn:test] \
            -command {apply {{stanza} {lappend ::iq_calls $stanza}}}} r]
        set ::iq_idle 0
        iqTestWait iq_idle 200
        set a [lindex $::iq_calls 0]
        list $raised [llength $::iq_calls] [xsearch $a -get @type] \
            [xsearch $a error * -get tag] [xsearch $a error text -get body]
    } -result {0 1 error policy-violation {Not sent: send: too large}}

# --- a result the stream refuses to write (XEP-0478) ---

proc iqTestTooLargeError {stanza} {
    return -code error -errorcode {TACKY tacky::core 1 ARG TOO_LARGE} "send: too large"
}

proc iqTestTooLargeOnce {stanza} {
    if {[xsearch $stanza -get @type] eq "result"} {
        return -code error -errorcode {TACKY tacky::core 1 ARG TOO_LARGE} \
            "send: the <iq type='result'/> element is 5000 bytes written, over the 4096 this stream's server accepts in one element"
    }
    lappend ::iq_test_sent $stanza
}

test iq-respond-result-over-the-limit-is-answered-policy-violation \
    "a result the stream refuses as too large is replaced by a policy-violation error carrying the refusal's words" \
    -setup {
        set ::iq_test_sent {}
        iq .iq -send-command iqTestTooLargeOnce -own-jid-command iqTestOwnJid
    } -cleanup {
        .iq destroy
    } -body {
        .iq respond -for [j iq -type get -id q1 -from peer@example.org/a] -payload [j query -ns urn:test]
        set a [lindex $::iq_test_sent 0]
        list [llength $::iq_test_sent] [xsearch $a -get @type] [xsearch $a -get @id] [xsearch $a -get @to] \
            [xsearch $a query -get tag] [xsearch $a error -get @type] [xsearch $a error * -get tag] \
            [string match "Not sent: send: *5000 bytes written, over the 4096*" [xsearch $a error text -get body]]
    } -result {1 error q1 peer@example.org/a {} modify policy-violation 1}

test iq-respond-other-refusals-are-raised \
    "a refusal that is not TOO_LARGE, or of an error answer, is raised to the caller as before and nothing else is sent" \
    -setup {
        set ::iq_test_sent {}
        iq .iq -send-command iqTestRefusingSend -own-jid-command iqTestOwnJid
        iq .iq2 -send-command iqTestTooLargeError -own-jid-command iqTestOwnJid
    } -cleanup {
        .iq destroy
        .iq2 destroy
    } -body {
        set req [j iq -type get -id q2 -from peer@example.org/a]
        set plain [catch {.iq respond -for $req -payload [j query -ns urn:test]} e1 o1]
        set err [catch {.iq2 respond -type error -for $req -payload [j error -type cancel]} e2 o2]
        list $plain [dict get $o1 -errorcode] $err [dict get $o2 -errorcode] [llength $::iq_test_sent]
    } -result {1 {TACKY tacky::core 1 ARG} 1 {TACKY tacky::core 1 ARG TOO_LARGE} 0}

test iq-request-other-send-failures-still-raise "a send failure that is no refusal is raised, and nothing answers later" \
    -setup {
        iq .iq -send-command {apply {{stanza} { return -code error -errorcode {TACKY tacky::core -3 CLOSED} gone }}} \
            -own-jid-command iqTestOwnJid
    } -cleanup {
        .iq destroy
    } -body {
        set ::iq_calls {}
        .iq live 1
        set c [catch {.iq request -to peer@example.org -timeout 30 -payload [j query -ns urn:test] \
            -command {apply {{stanza} {lappend ::iq_calls $stanza}}}} err]
        set ::iq_idle 0
        iqTestWait iq_idle 200
        list $c $err [llength $::iq_calls]
    } -result {1 gone 0}

# --- failing every pending request (the account is going away) ---

test iq-failall-answers-every-pending-request-once \
    "failAll answers each pending request once with undefined-condition and the text, and a late answer reaches no one" \
    {*}$common -body {
    set ::iq_calls {}
    foreach to {peer@example.org other@example.org} {
        iqTestLiveRequest -to $to -timeout 30 -payload [j query -ns urn:test] \
            -command [list apply {{to stanza} {lappend ::iq_calls [list $to \
                [xsearch $stanza -get @type] [xsearch $stanza -get @from] \
                [xsearch $stanza error -get @type] [xsearch $stanza error * -get tag] \
                [xsearch $stanza error text -get body]]}} $to]
    }
    set id [xsearch [lindex $::iq_test_sent 0] -get @id]
    .iq failAll "account removed"
    .iq feed [j iq -type result -id $id -from peer@example.org]
    # Well past the timeout: no timer answers them again.
    set ::iq_idle 0
    iqTestWait iq_idle 200
    lsort $::iq_calls
} -result {{other@example.org error other@example.org cancel undefined-condition {account removed}} {peer@example.org error peer@example.org cancel undefined-condition {account removed}}}

test iq-failall-with-nothing-pending-does-nothing "failAll with no request out answers nothing" \
    {*}$common -body {
    .iq failAll "account removed"
    llength $::iq_test_sent
} -result {0}

# --- refuse (the account disabled) ---

test iq-refuse-answers-at-once-and-sends-nothing "with -refuse set a request is not sent and is answered with that text once its caller is done" \
    {*}$common -body {
    .iq configure -refuse "account disabled"
    set ::got {}
    .iq request -type get -to test.example.com -payload [j ping -ns urn:xmpp:ping] \
        -command {apply {{st} {
            lappend ::got [xsearch $st -get @type] [xsearch $st error * -get tag] \
                [xsearch $st error text -get body]
        }}}
    set before $::got
    update
    list $before $::got [llength $::iq_test_sent]
} -result {{} {error undefined-condition {account disabled}} 0}

test iq-refuse-cleared-sends-again "with -refuse cleared the next request goes out as before" \
    {*}$common -body {
    .iq configure -refuse "account disabled"
    .iq request -type get -to test.example.com -payload [j ping -ns urn:xmpp:ping]
    update
    .iq configure -refuse ""
    .iq request -type get -to test.example.com -payload [j ping -ns urn:xmpp:ping]
    llength $::iq_test_sent
} -result {1}

test iq-refuse-answers-once-across-failall "a refused request that failAll answers first is not answered again" \
    {*}$common -body {
    .iq configure -refuse "account disabled"
    set ::got {}
    .iq request -type get -to test.example.com -payload [j ping -ns urn:xmpp:ping] \
        -command {apply {{st} { lappend ::got [xsearch $st error text -get body] }}}
    .iq failAll "account removed"
    update
    set ::got
} -result {{account removed}}

# --- the id count across a kept stream (the review of 2026-11-07, A-H1) ---

test iq-seed-starts-the-ids-above-the-count-given "seed N numbers the next request N+1; a seed below what was given already changes nothing" {*}$common -body {
    .iq request -type get -payload [j query -ns urn:test]
    set first [xsearch [lindex $iq_test_sent end] -get @id]
    .iq seed 40
    .iq request -type get -payload [j query -ns urn:test]
    set seeded [xsearch [lindex $iq_test_sent end] -get @id]
    .iq seed 3
    .iq request -type get -payload [j query -ns urn:test]
    list $first $seeded [xsearch [lindex $iq_test_sent end] -get @id] [.iq counter]
} -result {1 41 42 42}

test iq-an-answer-to-an-earlier-module-s-id-is-unrequested "with the count carried on, an answer under an id the earlier module gave reaches no handler of this one" {*}$common -body {
    iq .old -send-command iqTestSendCmd -own-jid-command iqTestOwnJid
    .old request -type get -payload [j query -ns urn:test:old]
    set oldId [xsearch [lindex $iq_test_sent end] -get @id]
    .iq seed [.old counter]
    .old destroy
    set ::got {}
    .iq request -type get -payload [j query -ns urn:test:new] \
        -command {apply {{st} { lappend ::got [xsearch $st 0 -get ns] }}}
    set newId [xsearch [lindex $iq_test_sent end] -get @id]
    .iq feed [j iq -type result -id $oldId -from server.example.org { j query -ns urn:test:old }]
    set stray $::got
    .iq feed [j iq -type result -id $newId -from server.example.org { j query -ns urn:test:new }]
    list [expr {$newId != $oldId}] $stray $::got
} -result {1 {} urn:test:new}

# --- a request given up on is withdrawn (the review of 2026-11-07, A-M1) ---

proc iqTestWithdraw {id to} { lappend ::iq_test_withdrawn [list $id $to] }

test iq-timeout-withdraws-the-request "a request its timeout answers is withdrawn from the stream, by its id and to, and one answered in time is not" {*}$common -body {
    set ::iq_test_withdrawn {}
    .iq configure -withdraw-command iqTestWithdraw
    .iq live 1
    set ::got {}
    .iq request -type set -to server.example.org -timeout 20 \
        -payload [j query -ns jabber:iq:register] \
        -command {apply {{st} { lappend ::got [dict get [stanza_error $st] condition] }}}
    set timedOut [xsearch [lindex $iq_test_sent end] -get @id]
    .iq request -type get -timeout 20 -payload [j query -ns urn:test] \
        -command {apply {{st} { lappend ::got [xsearch $st -get @type] }}}
    set answered [xsearch [lindex $iq_test_sent end] -get @id]
    .iq feed [j iq -type result -id $answered -from server.example.org]
    after 60 {set ::iq_test_wait 1}
    vwait ::iq_test_wait
    list $::got $::iq_test_withdrawn
} -result {{result remote-server-timeout} {{1 server.example.org}}}

test iq-offline-timeout-withdraws-the-request "a request made with no session, answered by the offline deadline, is withdrawn: the one waiting for the link" {*}$common -body {
    set ::iq_test_withdrawn {}
    .iq configure -withdraw-command iqTestWithdraw -offline-timeout 20
    .iq live 0
    set ::got {}
    .iq request -type set -payload [j query -ns jabber:iq:register { j remove }] \
        -command {apply {{st} { lappend ::got [dict get [stanza_error $st] condition] }}}
    after 60 {set ::iq_test_wait 1}
    vwait ::iq_test_wait
    list $::got $::iq_test_withdrawn
} -result {remote-server-timeout {{1 {}}}}

test iq-failall-withdraws-every-request "failAll withdraws every request it answers" {*}$common -body {
    set ::iq_test_withdrawn {}
    .iq configure -withdraw-command iqTestWithdraw
    .iq request -type get -payload [j query -ns urn:test:a]
    .iq request -type get -to room@muc.example.org -payload [j query -ns urn:test:b]
    .iq failAll "account closed"
    lsort $::iq_test_withdrawn
} -result {{1 {}} {2 room@muc.example.org}}

test iq-take-hands-over-a-pending-request-uncalled "take answers the handler an answer is for, from the entity asked or our server for a request to it, and leaves feed nobody to call; a stranger's answer, a request and an unknown id take nothing" {*}$common -body {
    set ::took 0
    .iq request -type get -to bot@example.org -id t1 -payload [j query -ns urn:test] \
        -command {apply {{s} { incr ::took }}}
    .iq request -type get -id t2 -payload [j query -ns urn:test] \
        -command {apply {{s} { incr ::took 10 }}}
    set out [list [.iq take [j iq -type error -id t1 -from mallory@example.org]] \
        [.iq take [j iq -type get -id t1 -from bot@example.org]] \
        [.iq take [j iq -type result -id nope -from bot@example.org]]]
    lappend out [expr {[.iq take [j iq -type error -id t1 -from bot@example.org]] ne ""}] \
        [expr {[.iq take [j iq -type result -id t2 -from server.example.org]] ne ""}]
    .iq feed [j iq -type result -id t1 -from bot@example.org]
    .iq feed [j iq -type result -id t2]
    lappend out $::took
} -result {{} {} {} 1 1 0}

# --- held requests (XEP-0518, payment.tcl; FABLE-REVIEW M7) ---

proc iqTestRefusal {id} {
    j iq -type error -id $id -from bot@example.org {
        j error -type auth { j payment-required -ns urn:xmpp:payment:0 }
    }
}

proc iqTestAsk {id args} {
    set ::iq_got {}
    .iq request -type set -to bot@example.org -id $id -payload [j query -ns urn:test] \
        -command [list apply {{id s} { lappend ::iq_got [list $id [xsearch $s -get @type] \
            [xsearch $s error * -get tag]] }} $id] {*}$args
}

test iq-hold-only-a-host-request "hold withholds a refusal only from a request made with -payable 1 or while a host's call ran (tacky_call); the library's own request is not held, its refusal reaching its handler at once" {*}$common -body {
    iqTestAsk h1 -payable 1
    iqTestAsk h2
    set ::tacky_host_calls 1
    try { iqTestAsk h3 } finally { set ::tacky_host_calls 0 }
    set held [list [expr {[.iq hold [iqTestRefusal h1]] ne ""}] [.iq hold [iqTestRefusal h2]] \
        [expr {[.iq hold [iqTestRefusal h3]] ne ""}]]
    .iq feed [iqTestRefusal h1]
    .iq feed [iqTestRefusal h2]
    list $held $::iq_got
} -result {{1 {} 1} {{h2 error payment-required}}}

test iq-a-held-request-hears-its-refusal-at-its-own-timeout "a held request whose paid retry never came is answered with the refusal it was held on at its own timeout, not a timeout error" {*}$common -body {
    iqTestAsk h1 -payable 1 -timeout 20
    .iq live 1
    .iq hold [iqTestRefusal h1]
    set before $::iq_got
    set ::iq_wait 0
    after 200 { set ::iq_wait 1 }
    vwait ::iq_wait
    list $before $::iq_got
} -result {{} {{h1 error payment-required}}}

test iq-failall-and-the-end-answer-held-requests "failAll answers a held request with its refusal; so does the module's end" {*}$common -body {
    iqTestAsk h1 -payable 1
    .iq hold [iqTestRefusal h1]
    .iq failAll "account closed"
    set a $::iq_got
    iqTestAsk h2 -payable 1
    .iq hold [iqTestRefusal h2]
    .iq destroy
    iq .iq -send-command iqTestSendCmd -own-jid-command iqTestOwnJid
    list $a $::iq_got
} -result {{{h1 error payment-required}} {{h2 error payment-required}}}

test iq-unhold-hands-the-handler-back-and-answer-held-answers-it "unhold gives the held handler back with its request gone (the clock stopped); answerHeld answers it the refusal now, once; a handler given to hold replaces the request's" {*}$common -body {
    iqTestAsk h1 -payable 1
    set k [.iq hold [iqTestRefusal h1]]
    set h [.iq unhold $k]
    set gone [list [.iq unhold $k] [.iq peek [iqTestRefusal h1]]]
    iqTestAsk h2 -payable 1
    set k2 [.iq hold [iqTestRefusal h2]]
    .iq answerHeld $k2
    .iq answerHeld $k2
    set answered $::iq_got
    iqTestAsk h3
    set k3 [.iq hold [iqTestRefusal h3] [list apply {{s} { lappend ::iq_got replaced }}]]
    .iq answerHeld $k3
    list [expr {$h ne ""}] $gone $answered $::iq_got
} -result {1 {{} {}} {{h2 error payment-required}} replaced}
