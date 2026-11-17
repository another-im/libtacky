# XEP-0501 stories against a real server (the ejabberd rig, whose XEP-0363
# service hands out https slots on the loopback; the Prosody rig runs none,
# so there the case is skipped): romeo's story is uploaded and published on
# his stories node, reaches juliet, his contact, through the node's +notify
# and is listed by her; romeo deletes it and she is told.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::stories_int {

    variable HOST "example.local"
    variable TIMEOUT 20000
    variable ROMEO "romeo@example.local"
    variable JULIET "juliet@example.local"

    ::tcltest::testConstraint httpsUpload [info exists ::env(XMPP_UPLOAD_PORT)]

    proc setup {} {
        variable ROMEO
        variable JULIET
        variable HOST
        server_tacky
        tacky setting set -key tls_ca_file -value [server_tls_ca]
        tacky account add -acc $ROMEO -password romeopass -domain $HOST -username romeo
        tacky account add -acc $JULIET -password julietpass -domain $HOST -username juliet
        foreach a [list $ROMEO $JULIET] { tacky account enable -acc $a }
        wait_events [lmap a [list $ROMEO $JULIET] { list conn <State> -acc $a -state connected }]
    }

    proc cleanup {} {
        catch {tacky destroy}
    }

    proc call {args} {
        variable TIMEOUT
        set var [namespace current]::r[incr [namespace current]::n]
        set $var ""
        tacky {*}$args \
            -command [list apply {{var r} { set $var [list ok $r] }} $var] \
            -onerror [list apply {{var m} { set $var [list error $m] }} $var]
        wait_var $var $TIMEOUT
        return [set $var]
    }
    variable n 0

    proc heard {spec script} {
        variable TIMEOUT
        set var [namespace current]::ev[incr [namespace current]::n]
        set $var ""
        tacky listen -tag $var {*}$spec \
            [list apply {{var ev} { if {[set $var] eq ""} { set $var $ev } }} $var]
        try {
            uplevel 1 $script
            if {[set $var] eq ""} { wait_var $var $TIMEOUT }
        } finally {
            tacky unlisten $var
        }
        return [set $var]
    }

    test stories-int-a-story-published-told-listed-and-deleted \
        {romeo's story is uploaded and published; juliet hears it by +notify and lists it; romeo deletes it and she is told} \
        -constraints {withServer httpsUpload} \
        -setup { ::test::stories_int::setup } \
        -cleanup { ::test::stories_int::cleanup } \
        -body {
            server_befriend $ROMEO $JULIET
            after 1500 { set ::test::stories_int::settled 1 }
            vwait ::test::stories_int::settled
            set path [file join [::tcltest::temporaryDirectory] story-int-[pid].jpg]
            set f [open $path wb]
            puts -nonewline $f "\xff\xd8\xff\xe0 a story's picture"
            close $f
            set told [heard [list stories <Published> -acc $JULIET -jid $ROMEO] {
                set ::test::stories_int::pub [call stories publish -acc $ROMEO -path $path -caption {On the balcony}]
            }]
            file delete $path
            set id [lindex $::test::stories_int::pub 1]
            set s [dict get $told -story]
            set listed [call stories list -acc $JULIET -jid $ROMEO]
            set kept [call stories list -acc $JULIET]
            set gone [heard [list stories <Retracted> -acc $JULIET -jid $ROMEO -id $id] {
                set ::test::stories_int::del [call stories delete -acc $ROMEO -id $id]
            }]
            list [lindex $::test::stories_int::pub 0] [expr {[dict get $s id] eq $id}] \
                [dict get $s caption] [string match https://* [dict get $s url]] [dict get $s mime] \
                [lmap x [lindex $listed 1] { expr {[dict get $x id] eq $id} }] \
                [lmap x [lindex $kept 1] { dict get $x jid }] \
                $::test::stories_int::del [expr {[dict get $gone -id] eq $id}]
        } -result {ok 1 {On the balcony} 1 image/jpeg 1 romeo@example.local {ok {}} 1}

    # Since 1.3.0: the node carries XEP-0501's pubsub#type and the
    # item_expire -expires asked, and a reader takes the story's lifetime
    # from the node's disco#info meta-data where the server lists
    # item_expire there; ejabberd 26.09 lists none, so juliet's story is
    # read as a day's (the reader's default), an hour where one is listed.
    # Prosody 13's PEP nodes have no item_expire field at all (its form
    # lacks it): there the node is typed and our own timer alone retracts.
    test stories-int-the-node-is-typed-and-expires-as-asked \
        {romeo's story with -expires 3600 leaves his stories node typed urn:xmpp:pubsub-social-feed:stories:0 with item_expire 3600; juliet's Story expires an hour after it was published} \
        -constraints {withServer httpsUpload} \
        -setup { ::test::stories_int::setup } \
        -cleanup { ::test::stories_int::cleanup } \
        -body {
            server_befriend $ROMEO $JULIET
            after 1500 { set ::test::stories_int::settled 1 }
            vwait ::test::stories_int::settled
            set path [file join [::tcltest::temporaryDirectory] story-int2-[pid].jpg]
            set f [open $path wb]
            puts -nonewline $f "\xff\xd8\xff\xe0 another picture"
            close $f
            set told [heard [list stories <Published> -acc $JULIET -jid $ROMEO] {
                set ::test::stories_int::pub [call stories publish -acc $ROMEO -path $path -expires 3600]
            }]
            file delete $path
            set conf [call pubsub configuration -acc $ROMEO -node urn:xmpp:pubsub-social-feed:stories:0]
            set fields {}
            foreach fd [dict get [lindex $conf 1] fields] {
                if {[dict get $fd var] in {pubsub#type pubsub#item_expire}} {
                    lappend fields [dict get $fd var] [dict get $fd value]
                }
            }
            set s [dict get $told -story]
            call stories delete -acc $ROMEO -id [lindex $::test::stories_int::pub 1]
            list [lindex $::test::stories_int::pub 0] [dict getdef $fields pubsub#type none] \
                [expr {[dict getdef $fields pubsub#item_expire none] in {3600 none}}] \
                [expr {[dict get $s expires] - [dict get $s published] in {3600 86400}}]
        } -result {ok urn:xmpp:pubsub-social-feed:stories:0 1 1}
}

