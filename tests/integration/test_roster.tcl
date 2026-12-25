# Roster versioning (RFC 6121 2.6, XEP-0237) and subscription pre-approval
# (RFC 6121 3.4) on a session signed in with SASL2 and bound inside it
# (XEP-0386 Bind 2), where no stream restart follows the authentication:
# what the server offered before it stands for the session, and its own
# features after the bind (Prosody's right behind the <success/>,
# ejabberd's after the bind, often after the roster get) are read as they
# come. Every roster get carries ver: "" on the first fetch of a fresh
# store, the last push's version on the next session's.
#
# Not on Openfire (`notOpenfire`): 5.1.2 has no SASL2 and no Bind 2, and
# advertises no pre-approval (urn:xmpp:features:pre-approval); its roster
# versioning on a plain bind works (the first get says ver="", a push
# moves it), which is not what these cases look at.
#
# MongooseIM 6.10.0 offers no pre-approval (no
# urn:xmpp:features:pre-approval among its stream features, so the client
# rightly refuses preapprove): that case is notMongoose.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::rosterver {
    variable HOST example.local
    variable A rosterver@example.local
    # The ver attribute of each roster get the account wrote ("MISSING"
    # for a get without one).
    variable gets {}

    proc settle {ms} {
        set v ::test::rosterver::_tick
        set $v 0
        after $ms [list set $v 1]
        vwait $v
    }
    proc until {script ms} {
        set end [expr {[clock milliseconds] + $ms}]
        while {![uplevel 1 [list expr $script]]} {
            if {[clock milliseconds] > $end} { return 0 }
            settle 20
        }
        return 1
    }

    proc onSend {cmd op} {
        variable gets
        set node [lindex $cmd 2]
        if {[dict get $node tag] ne "iq" || [dict getdef [dict get $node attrs] type ""] ne "get"} return
        foreach c [dict get $node children] {
            if {[dict get $c tag] eq "query" && [dict get $c ns] eq "jabber:iq:roster"} {
                lappend gets [dict getdef [dict get $c attrs] ver MISSING]
            }
        }
    }

    proc connected {} {
        variable A
        expr {![catch {[tacky client $A] conn state} s] && $s eq "connected"}
    }

    proc setup {} {
        variable HOST
        variable A
        variable gets
        set gets {}
        server_tacky
        trace add execution ::tacky::xmpp::session::send enter ::test::rosterver::onSend
        tacky account add -acc $A -password rosterverpass -domain $HOST -username rosterver
        tacky account enable -acc $A
        until {[connected] && [llength $gets] > 0} 20000
    }

    proc cleanup {} {
        variable A
        catch {trace remove execution ::tacky::xmpp::session::send enter ::test::rosterver::onSend}
        catch {[tacky client $A] roster remove -jid rv-contact@$::test::rosterver::HOST}
        catch {settle 500}
        catch {server_tacky_destroy}
    }
}

test rosterver-bind2-get-carries-ver \
    {on a SASL2 + Bind 2 session the first roster get of a fresh store says ver="", and after a push the next session's get says the push's version} \
    -constraints {withServer notPlainOpenfire} \
    -setup ::test::rosterver::setup -cleanup ::test::rosterver::cleanup -body {
        namespace upvar ::test::rosterver A A HOST HOST gets gets
        set c [tacky client $A]
        set bind2 [dict get [$c conn status] link bind2]
        set first [lindex $gets 0]
        set store [$c store]
        set acc [$c account_id]
        # A fresh item: the server pushes it with a new version.
        set before [$store roster_version $acc]
        $c roster item -jid rv-contact@$HOST -name "Roster Ver"
        ::test::rosterver::until {[$store roster_version $acc] ne $before
            && [$c roster subscription -jid rv-contact@$HOST] ne ""} 10000
        set pushed [$store roster_version $acc]
        set gets {}
        tacky account disable -acc $A
        ::test::rosterver::settle 500
        tacky account enable -acc $A
        ::test::rosterver::until {[::test::rosterver::connected] && [llength $gets] > 0} 20000
        list $bind2 $first [expr {$pushed ne ""}] [expr {[lindex $gets 0] eq $pushed}]
    } -result {1 {} 1 1}

test rosterver-bind2-features-name-rosterver-and-pre-approval \
    {the conn's features on a Bind 2 session name roster versioning and pre-approval once the server's own have come, and preapprove sends without an error} \
    -constraints {withServer notOpenfire notMongoose} \
    -setup ::test::rosterver::setup -cleanup ::test::rosterver::cleanup -body {
        namespace upvar ::test::rosterver A A HOST HOST
        set c [tacky client $A]
        ::test::rosterver::until {"urn:xmpp:features:pre-approval" in [$c conn features]
            && "urn:xmpp:features:rosterver" in [$c conn features]} 5000
        set f [$c conn features]
        list [expr {"urn:xmpp:features:rosterver" in $f}] [expr {"urn:xmpp:features:pre-approval" in $f}] \
            [catch {tacky roster preapprove -acc $A -jid rv-contact@$HOST} msg] $msg
    } -result {1 1 0 {}}

cleanupTests
