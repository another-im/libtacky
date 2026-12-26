# Tests for a location in a message (XEP-0080 <geoloc/> in a <message>,
# message.tcl send_location, location.tcl ParseLocation): the stanza send_location
# writes, the `location` rows of a chat, what a received <geoloc/> or a
# geo: URI body is stored as, and a retry that keeps the <geoloc/>.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set NS_GEO http://jabber.org/protocol/geoloc

set acc user@test.example.com
set msg_common [tacky_env -mock conn -account $acc -extra-setup {
    $::_client omemo set_enabled -jid alice@example.com -value 0
    $::_client conn configure -bound-jid user@test.example.com/res
    $::_client conn fire_ready 0
}]

proc loc_latest {jid} {
    dict get [$::_client message messagestore get latest $jid] messages
}

test message-send-location-sends-geoloc-and-a-geo-uri {send_location writes a message with the <geoloc/> and a geo: URI body, and stores a location row} \
    {*}$msg_common -body {
        set ts [tacky message send_location -acc $acc -jid alice@example.com \
            -lat 52.52 -lon 13.405 -accuracy 20 -text Berlin]
        set st [lindex [$::_client conn get_written] end]
        set geo [lindex [xsearch $st geoloc -ns $::NS_GEO] 0]
        set row [lindex [loc_latest alice@example.com] 0]
        list [xsearch $st body -get body] [::tacky::core::xml::write $geo] \
            [expr {[dict get $row timestamp] == $ts}] [dict get $row content]
    } -result {{geo:52.52,13.405;u=20.0} {<geoloc xmlns='http://jabber.org/protocol/geoloc'><accuracy>20.0</accuracy><lat>52.52</lat><lon>13.405</lon><text>Berlin</text></geoloc>} 1 {type location body {geo:52.52,13.405;u=20.0} lat 52.52 lon 13.405 text Berlin accuracy 20.0 name {} address Berlin uri {}}}

test message-send-location-checks-the-coordinates {send_location refuses coordinates out of range, sending and storing nothing} \
    {*}$msg_common -body {
        set n [llength [$::_client conn get_written]]
        list [catch {tacky message send_location -acc $acc -jid alice@example.com -lat 100 -lon 0}] \
            [catch {tacky message send_location -acc $acc -jid alice@example.com -lat 1 -lon 1 -accuracy -1}] \
            [expr {[llength [$::_client conn get_written]] - $n}] [llength [loc_latest alice@example.com]]
    } -result {1 1 0 0}

test message-received-geoloc-message-is-a-location-row {a message carrying a <geoloc/> is stored as a location row, bodyless or not} \
    {*}$msg_common -body {
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id m1 {
            j geoloc -ns http://jabber.org/protocol/geoloc {
                j lat -body 48.85; j lon -body 2.35; j text -body Paris
            }
        }]
        set row [lindex [loc_latest alice@example.com] 0]
        dict get $row content
    } -result {type location body geo:48.85,2.35 lat 48.85 lon 2.35 text Paris name {} address Paris uri {}}

test message-received-geo-uri-body-is-a-location-row {a body that is only a geo: URI, as Conversations sends it, is a location; one inside other words stays text} \
    {*}$msg_common -body {
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id m1 {
            j body -body "geo:41.9,12.5;u=35"
        }]
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id m2 {
            j body -body "meet at geo:41.9,12.5 at noon"
        }]
        lmap r [loc_latest alice@example.com] { dict get $r content type }
    } -result {location text}

test message-location-row-is-resent-with-its-geoloc {a location send still pending is retried with its <geoloc/>} \
    {*}$msg_common -body {
        $::_client message messagestore store [list [dict create \
            timestamp 100 chat_jid alice@example.com \
            from_jid user@test.example.com/res body geo:1.5,2.5 \
            server_id "" own_id retry-loc raw_xml "" server_status pending \
            location {lat 1.5 lon 2.5 accuracy "" text ""}]]
        $::_client conn clear
        $::_client message RetryPending
        set st [lindex [$::_client conn get_written] end]
        list [xsearch $st body -get body] [xsearch $st geoloc -ns $::NS_GEO lat -get body]
    } -result {geo:1.5,2.5 1.5}
