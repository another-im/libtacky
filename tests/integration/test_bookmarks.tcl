# Bookmarks against a real server: XEP-0402 storage in PEP with the XEP-0492
# notification setting carried in the bookmark's <extensions/>. The front end
# here is transient (server_tacky), so a second front end for the same
# account starts with an empty store and sees only what the server kept.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::bookmarks_int {

    variable HOST "example.local"
    variable TIMEOUT 10000

    variable ROMEO "bmplain@example.local"
    variable ROOM "bmtest@conference.example.local"

    variable _awaitCounter 0

    # $beforeEnable runs once the front end exists and before the account
    # connects: the place to arm a wait for something the connect causes.
    proc bringUp {{beforeEnable {}}} {
        variable HOST
        variable ROMEO

        server_tacky
        tacky account add -acc $ROMEO -password bmplainpass \
            -domain $HOST -username bmplain
        uplevel 1 $beforeEnable
        tacky account enable -acc $ROMEO
        wait_events {
            {conn <State> -acc bmplain@example.local -state connected}
            {message <CatchupDone> -acc bmplain@example.local -jid ""}
        }
    }

    # The bookmark lives on the server: take it down again so the next test,
    # and the next run, start from nothing.
    proc cleanup {} {
        variable ROMEO
        variable ROOM
        catch {
            tacky bookmarks remove -acc $ROMEO -jid $ROOM
            set deadline [expr {[clock milliseconds] + 5000}]
            while {[serverItem $ROMEO] ne "" && [clock milliseconds] < $deadline} {
                after 100
            }
        }
        catch {tacky destroy}
    }

    # The room's <conference/> item as the server holds it, fetched through
    # the same stream the publish went out on, so it is ordered after it; ""
    # when the node or the item is not there.
    proc serverItem {acc} {
        variable ROOM
        variable TIMEOUT
        set var [namespace current]::_item_[incr [namespace current]::_awaitCounter]
        set $var ""
        [tacky client $acc] iq request -type get \
            -payload [j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:bookmarks:1 {
                    j item -id $ROOM
                }
            }] \
            -command [list apply {{var stanza} { set $var $stanza }} $var]
        wait_var $var $TIMEOUT
        set stanza [set $var]
        if {[xsearch $stanza -get @type] ne "result"} { return "" }
        return [lindex [xsearch $stanza pubsub items item conference] 0]
    }

    # Wait for the server's copy of the bookmark to carry (or not) a
    # notification setting.
    proc serverNotifyBecomes {acc want} {
        set deadline [expr {[clock milliseconds] + 5000}]
        while {[clock milliseconds] < $deadline} {
            set conf [serverItem $acc]
            set got ""
            if {$conf ne ""} {
                set got [lindex [xsearch $conf extensions notify \
                    -ns urn:xmpp:notification-settings:1 * -get tag] 0]
            }
            if {$got eq $want} { return 1 }
            after 100
        }
        return 0
    }

    set common {
        -constraints withServer
        -setup { ::test::bookmarks_int::bringUp }
        -cleanup { ::test::bookmarks_int::cleanup }
    }

    test bookmarks-int-notification-reaches-the-server \
        {set_notification republishes the bookmark with the setting inside <extensions/>} \
        {*}$common \
        -body {
            variable ROMEO
            variable ROOM

            tacky bookmarks item -acc $ROMEO -jid $ROOM -name "Bookmark test"
            if {![serverNotifyBecomes $ROMEO ""]} {
                error "the bookmark itself never reached the server"
            }
            tacky bookmarks set_notification -acc $ROMEO -jid $ROOM -value on-mention
            set stored [serverNotifyBecomes $ROMEO on-mention]

            tacky bookmarks set_notification -acc $ROMEO -jid $ROOM -value unspecified
            set removed [serverNotifyBecomes $ROMEO ""]

            list [tacky bookmarks get_notification -acc $ROMEO -jid $ROOM] $stored $removed
        } -result {unspecified 1 1}

    test bookmarks-int-notification-survives-a-fresh-front-end \
        {a second front end for the account reads the setting back from PEP} \
        {*}$common \
        -body {
            variable ROMEO
            variable ROOM

            tacky bookmarks item -acc $ROMEO -jid $ROOM -name "Bookmark test"
            tacky bookmarks set_notification -acc $ROMEO -jid $ROOM -value never
            if {![serverNotifyBecomes $ROMEO never]} {
                error "the setting never reached the server"
            }

            # A new transient front end: empty store, everything from PEP.
            tacky destroy
            # The initial fetch lands as one <Changed> -action clear for the
            # whole list, not one add per item.
            bringUp {
                set seen [expect_events {
                    {bookmarks <Changed> -acc bmplain@example.local -action clear}
                }]
            }
            wait_expected $seen

            tacky bookmarks get_notification -acc $ROMEO -jid $ROOM
        } -result never

    # The account signed out the moment the bookmark went out: on a server
    # that refuses publish-options (MongooseIM: four round trips) the chain
    # was cut after its first step, and the next session's fetch dropped
    # the local row too. Now the write waits in the store, goes again on
    # the next stream, and the fetch keeps the room meanwhile.
    test bookmarks-int-write-cut-by-a-sign-out-reaches-the-server \
        {a bookmark whose publish was cut off by account disable is published on the next session and kept locally} \
        {*}$common \
        -body {
            variable ROMEO
            variable ROOM
            variable TIMEOUT

            tacky bookmarks item -acc $ROMEO -jid $ROOM -name "Cut short"
            tacky account disable -acc $ROMEO
            set seen [expect_events [list [list message <CatchupDone> -acc $ROMEO -jid ""]]]
            tacky account enable -acc $ROMEO
            wait_expected $seen $TIMEOUT

            set deadline [expr {[clock milliseconds] + $TIMEOUT}]
            set conf ""
            while {[clock milliseconds] < $deadline} {
                set conf [serverItem $ROMEO]
                if {$conf ne ""} break
                after 200
            }
            list [expr {$conf eq "" ? "not on the server" : [xsearch $conf -get @name]}] \
                [lmap row [tacky bookmarks get -acc $ROMEO] { dict get $row jid }]
        } -result [list "Cut short" $::test::bookmarks_int::ROOM]

    # A remove right behind the bookmark's publish: on a server that
    # refuses publish-options (MongooseIM: four round trips) the retract
    # reached the server before the chain's last publish, which put the
    # item back. The remove now waits for the room's publish to be answered.
    test bookmarks-int-remove-during-the-publish-stays-removed \
        {a bookmark removed while its publish is still under way is gone from the server and locally once the remove is answered, and stays gone} \
        {*}$common \
        -body {
            variable ROMEO
            variable ROOM
            variable TIMEOUT
            set done [namespace current]::_removed
            set $done ""
            tacky bookmarks item -acc $ROMEO -jid $ROOM -name "Gone again"
            tacky bookmarks remove -acc $ROMEO -jid $ROOM -leave 0 \
                -command [list apply {{var args} { set $var ok }} $done] \
                -onerror [list apply {{var msg} { set $var $msg }} $done]
            wait_var $done $TIMEOUT
            # Long enough for a publish still on its way to land.
            set tick [namespace current]::_tick
            set $tick 0
            after 3000 [list set $tick 1]
            vwait $tick
            list [set $done] [expr {[serverItem $ROMEO] eq "" ? "gone" : "on the server"}] \
                [llength [tacky bookmarks get -acc $ROMEO]]
        } -result {ok gone 0}

    # Writes of one room asked back to back: one on the wire at a time, so
    # each lands in the order asked and the server keeps the last (a second
    # publish, or a publish behind a retract, could otherwise overtake the
    # one before on a server that answers out of order or in four steps).
    test bookmarks-int-writes-back-to-back-keep-the-last \
        {a rename, a second rename, a remove and the bookmark again, asked without waiting, leave the server and the local list with the last} \
        {*}$common \
        -body {
            variable ROMEO
            variable ROOM
            variable TIMEOUT
            set done [namespace current]::_last
            set $done ""
            tacky bookmarks item -acc $ROMEO -jid $ROOM -name "First"
            tacky bookmarks item -acc $ROMEO -jid $ROOM -name "Second"
            tacky bookmarks remove -acc $ROMEO -jid $ROOM -leave 0
            tacky bookmarks item -acc $ROMEO -jid $ROOM -name "Last" \
                -command [list apply {{var args} { set $var ok }} $done] \
                -onerror [list apply {{var msg} { set $var $msg }} $done]
            wait_var $done $TIMEOUT
            # Long enough for a write still on its way to land.
            set tick [namespace current]::_tick
            set $tick 0
            after 3000 [list set $tick 1]
            vwait $tick
            set conf [serverItem $ROMEO]
            list [set $done] [expr {$conf eq "" ? "not on the server" : [xsearch $conf -get @name]}] \
                [lmap row [tacky bookmarks get -acc $ROMEO] { dict get $row name }]
        } -result {ok Last Last}
}
