# Unit tests for tacky_client_bus
package require tcltest
namespace import ::tcltest::*
package require tacky::xmpp::client

test bus-subscribe-publish {subscribe and publish delivers to subscriber} \
    -setup { tacky_client_bus create testbus } \
    -cleanup { testbus destroy } \
    -body {
        set got {}
        testbus subscribe _ <Foo> {apply {{args} { set ::got $args }}}
        testbus publish <Foo> -x 1
        set got
    } -result {-x 1}

test bus-unsubscribe-removes {unsubscribe stops delivery} \
    -setup { tacky_client_bus create testbus } \
    -cleanup { testbus destroy } \
    -body {
        set got {}
        testbus subscribe t1 <Foo> {apply {{args} { lappend ::got $args }}}
        testbus publish <Foo> -a 1
        testbus unsubscribe t1
        testbus publish <Foo> -b 2
        llength $got
    } -result {1}

test bus-unsubscribe-by-tag-multiple {unsubscribe removes all events for that tag} \
    -setup { tacky_client_bus create testbus } \
    -cleanup { testbus destroy } \
    -body {
        set got {}
        testbus subscribe t1 <A> {apply {{args} { lappend ::got A }}}
        testbus subscribe t1 <B> {apply {{args} { lappend ::got B }}}
        testbus publish <A>
        testbus publish <B>
        testbus unsubscribe t1
        testbus publish <A>
        testbus publish <B>
        set got
    } -result {A B}

test bus-multiple-subscribers {multiple subscribers on same event both fire} \
    -setup { tacky_client_bus create testbus } \
    -cleanup { testbus destroy } \
    -body {
        set got {}
        testbus subscribe t1 <Foo> {apply {{args} { lappend ::got s1 }}}
        testbus subscribe t2 <Foo> {apply {{args} { lappend ::got s2 }}}
        testbus publish <Foo>
        set got
    } -result {s1 s2}

test bus-publish-no-subscribers {publish with no subscribers is a no-op} \
    -setup { tacky_client_bus create testbus } \
    -cleanup { testbus destroy } \
    -body {
        testbus publish <NoSuchEvent> -data 123
    } -result {}

test bus-unsubscribe-nonexistent {unsubscribe unknown tag is a no-op} \
    -setup { tacky_client_bus create testbus } \
    -cleanup { testbus destroy } \
    -body {
        testbus unsubscribe nosuchtag
    } -result {}

test bus-unsubscribe-preserves-others {unsubscribe one tag preserves other tags on same event} \
    -setup { tacky_client_bus create testbus } \
    -cleanup { testbus destroy } \
    -body {
        set got {}
        testbus subscribe t1 <Foo> {apply {{args} { lappend ::got t1 }}}
        testbus subscribe t2 <Foo> {apply {{args} { lappend ::got t2 }}}
        testbus unsubscribe t1
        testbus publish <Foo>
        set got
    } -result {t2}

# A subscriber's error stays its own: the subscribers after it still get the
# event, publish returns normally, and the failure goes to -onerror.
test bus-subscriber-error-isolated {a failing subscriber does not stop the next one or the publisher} \
    -setup {
        tacky_client_bus create testbus -onerror {apply {{event msg opts} {
            lappend ::failed $event $msg
        }}}
    } \
    -cleanup { testbus destroy } \
    -body {
        set got {}
        set failed {}
        testbus subscribe t1 <Foo> {apply {{args} { error "store is locked" }}}
        testbus subscribe t2 <Foo> {apply {{args} { lappend ::got $args }}}
        set r [catch {testbus publish <Foo> -x 1} err]
        list $r $got $failed
    } -result {0 {{-x 1}} {<Foo> {store is locked}}}

test bus-subscriber-error-raised-after-all {with no -onerror every subscriber runs, and the first error is raised after them} \
    -setup { tacky_client_bus create testbus } \
    -cleanup { testbus destroy } \
    -body {
        set got {}
        testbus subscribe t1 <Foo> {apply {{args} { error boom }}}
        testbus subscribe t2 <Foo> {apply {{args} { error second }}}
        testbus subscribe t3 <Foo> {apply {{args} { lappend ::got ok }}}
        list [catch {testbus publish <Foo>} err] $err $got
    } -result {1 boom ok}

# The client's bus logs a subscriber's error, and its publisher goes on.
package require tacky::testhelpers
test bus-client-subscriber-error-is-logged {on a client, a failing subscriber is logged through jlog and the next one still runs} \
    {*}[tacky_env -mock conn -backend-client {
        -host test.example.com -port 5222 -username user -password pass -resource res
    }] -body {
        set ::got {}
        set ::logged {}
        set oldProc [jlog cget -logproc]
        jlog configure -logproc {apply {{args} { lappend ::logged $args }}}
        try {
            c bus subscribe t1 <Foo> {apply {{args} { error boom }}}
            c bus subscribe t2 <Foo> {apply {{args} { lappend ::got ok }}}
            set r [catch {c bus publish <Foo>}]
        } finally {
            jlog configure -logproc $oldProc
        }
        list $r $::got [string match "*a subscriber of <Foo> failed: boom*" $::logged]
    } -result {0 ok 1}
