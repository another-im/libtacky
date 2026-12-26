# Tests for tacky_geoloc (XEP-0080 User Location over PEP, kept to a
# whitelist): the privacy gate and its refusals, the allowed list as the
# node's members (a reader taken off by deleting the node), publishing and
# stopping, receiving, fetching and storing contacts' locations.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set NS_GEO http://jabber.org/protocol/geoloc
set NS_OWNER http://jabber.org/protocol/pubsub#owner
set PEP_FEATURES {
    http://jabber.org/protocol/pubsub#publish
    http://jabber.org/protocol/pubsub#publish-options
    http://jabber.org/protocol/pubsub#access-whitelist
    http://jabber.org/protocol/pubsub#modify-affiliations
}

set geo_common [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
} -bound-jid user@test.example.com/res -extra-setup {
    foreach who {alice bob carol} {
        c roster StoreItem [j item -jid $who@example.com -subscription both]
    }
    set ::geo_events {}
    tacky listen geoloc <Changed> {apply {{ev} {
        lappend ::geo_events [list [dict get $ev -jid] [dict get $ev -active] \
            [dict get $ev -lat] [dict get $ev -lon]]
    }}}
}]

# Our own PEP service's disco#info answer (pubsub.tcl asks it on <Ready>).
proc geo_own_info {pep features} {
    foreach iq [c.conn get_written] {
        if {[xsearch $iq query -ns http://jabber.org/protocol/disco#info] ne ""
                && [xsearch $iq -get @to] eq "user@test.example.com"} {
            c.conn feed [j iq -type result -id [xsearch $iq -get @id] -from user@test.example.com {
                j query -ns http://jabber.org/protocol/disco#info {
                    j identity -category account -type registered
                    if {$pep} { j identity -category pubsub -type pep }
                    foreach f $features { j feature -var $f }
                }
            }]
            return
        }
    }
    error "no own disco#info asked"
}

proc geo_last {} { lindex [c.conn get_written] end }

proc geo_answer {iq type {script {}}} {
    c.conn feed [j iq -type $type -id [xsearch $iq -get @id] -from user@test.example.com $script]
    update
}

# The owner affiliations answer: {jid affiliation ...}.
proc geo_affiliations {iq list} {
    geo_answer $iq result [list j pubsub -ns $::NS_OWNER [list j affiliations -node $::NS_GEO \
        [join [lmap {who aff} $list {list j affiliation -jid $who -affiliation $aff}] \n]]]
}

proc geo_item_not_found {iq} {
    geo_answer $iq error {
        j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }
    }
}

# The publish-options of a publish iq as a dict var -> value.
proc geo_options {iq} {
    set out {}
    foreach f [xsearch $iq pubsub publish-options x field] {
        dict set out [xsearch $f -get @var] [xsearch $f value -get body]
    }
    return $out
}

proc geo_push {from script} {
    j message -from $from [list j event -ns http://jabber.org/protocol/pubsub#event \
        [list j items -node http://jabber.org/protocol/geoloc \
            [list j item -id current [list j geoloc -ns http://jabber.org/protocol/geoloc $script]]]]
}

test geoloc-notify-is-in-our-caps {our caps ask for location notifications} \
    {*}$geo_common -body {
        expr {"http://jabber.org/protocol/geoloc+notify" in [dict get [c caps own] features]}
    } -result 1

# -- the privacy gate ------------------------------------------------------

test geoloc-publish-refused-before-the-server-says-publish-options {with the server's PEP features not known yet, a publish is refused and nothing is written} \
    {*}$geo_common -body {
        set n [llength [c.conn get_written]]
        set code [catch {c geoloc publish -lat 52.5 -lon 13.4} err]
        list $code [string match "*publish-options*not published*" $err] \
            [expr {[llength [c.conn get_written]] - $n}]
    } -result {1 1 0}

test geoloc-publish-refused-without-publish-options {a server whose PEP does not name publish-options is refused: it could publish at its default access model} \
    {*}$geo_common -body {
        geo_own_info 1 {http://jabber.org/protocol/pubsub#publish http://jabber.org/protocol/pubsub#access-whitelist}
        set n [llength [c.conn get_written]]
        set code [catch {c geoloc publish -lat 52.5 -lon 13.4} err]
        list $code [string match "*publish-options*" $err] [expr {[llength [c.conn get_written]] - $n}]
    } -result {1 1 0}

test geoloc-publish-refused-when-the-node-cannot-be-a-whitelist {a server that answers the whitelist precondition with a node form offering no whitelist refuses the reconfiguration, and nothing is published} \
    {*}$geo_common -body {
        geo_own_info 1 {http://jabber.org/protocol/pubsub#publish http://jabber.org/protocol/pubsub#publish-options}
        set ::err ""
        c geoloc publish -lat 1 -lon 2 -onerror {apply {{m} { set ::err $m }}}
        geo_affiliations [geo_last] {user@test.example.com owner}
        set n [llength [c.conn get_written]]
        geo_answer [geo_last] error {
            j error -type cancel {
                j conflict -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j precondition-not-met -ns http://jabber.org/protocol/pubsub#errors
            }
        }
        geo_answer [geo_last] result {
            j pubsub -ns http://jabber.org/protocol/pubsub#owner {
                j configure -node http://jabber.org/protocol/geoloc {
                    j x -ns jabber:x:data -type form {
                        j field -var pubsub#access_model -type list-single {
                            j value -body presence
                            j option { j value -body presence }
                            j option { j value -body open }
                        }
                    }
                }
            }
        }
        geo_answer [geo_last] error {
            j error -type modify { j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }
        set kinds [lmap s [lrange [c.conn get_written] $n end] {
            expr {[xsearch $s pubsub publish] ne "" ? "publish" : [xsearch $s -get @type]}
        }]
        list [string match "Could not publish the location*" $::err] $kinds $::geo_events
    } -result {1 {get set} {}}

test geoloc-publish-refused-without-pep {a server with no PEP is refused} \
    {*}$geo_common -body {
        geo_own_info 0 {}
        list [catch {c geoloc publish -lat 52.5 -lon 13.4} err] [string match "*no PEP*" $err]
    } -result {1 1}

test geoloc-publish-refused-offline {no stream, no publish} \
    {*}$geo_common -body {
        geo_own_info 1 $::PEP_FEATURES
        c.conn fire_state waiting
        list [catch {c geoloc publish -lat 52.5 -lon 13.4} err] $err
    } -result {1 {geoloc publish: Not connected}}

test geoloc-publish-checks-the-coordinates {lat and lon out of range, or not numbers, and a negative accuracy are errors} \
    {*}$geo_common -body {
        geo_own_info 1 $::PEP_FEATURES
        lmap a {{-lat 91 -lon 0} {-lat 0 -lon 181} {-lat x -lon 0} {-lon 0} {-lat 1 -lon 1 -accuracy -3}} {
            catch {c geoloc publish {*}$a}
        }
    } -result {1 1 1 1 1}

# -- publishing ----------------------------------------------------------

test geoloc-publish-sets-the-allowed-list-then-publishes-as-a-whitelist {the node's affiliations are read and set to the allowed list before the item goes out with access_model whitelist} \
    {*}$geo_common -body {
        geo_own_info 1 $::PEP_FEATURES
        c setting set -key geoloc_allowed -value {alice@example.com bob@example.com}
        set ::r none
        c geoloc publish -lat 52.52 -lon 13.405 -accuracy 12 -text "Alexanderplatz" \
            -locality Berlin -country Germany -timestamp 1760000000000000 \
            -command {apply {{r} { set ::r [list ok $r] }}}
        set get [geo_last]
        geo_affiliations $get {user@test.example.com owner bob@example.com member carol@example.com outcast}
        set set [geo_last]
        set changes [lmap a [xsearch $set pubsub affiliations affiliation] {
            list [xsearch $a -get @jid] [xsearch $a -get @affiliation]
        }]
        geo_answer $set result
        set pub [geo_last]
        set geo [lindex [xsearch $pub pubsub publish item geoloc -ns $::NS_GEO] 0]
        set before $::r
        geo_answer $pub result
        list [xsearch $get -get {@type @to}] [xsearch $get pubsub -get ns] \
            [xsearch $set -get @type] $changes \
            [xsearch $pub pubsub publish -get @node] [geo_options $pub] \
            [::tacky::core::xml::write $geo] $before $::r \
            [lindex $::geo_events end]
    } -result {{get user@test.example.com} http://jabber.org/protocol/pubsub#owner set {{alice@example.com member}} http://jabber.org/protocol/geoloc {FORM_TYPE http://jabber.org/protocol/pubsub#publish-options pubsub#persist_items true pubsub#access_model whitelist} {<geoloc xmlns='http://jabber.org/protocol/geoloc'><accuracy>12.0</accuracy><country>Germany</country><lat>52.52</lat><locality>Berlin</locality><lon>13.405</lon><text>Alexanderplatz</text><timestamp>2025-10-09T08:53:20Z</timestamp></geoloc>} none {ok {}} {user@test.example.com 1 52.52 13.405}}

test geoloc-publish-with-the-list-already-set-sends-no-affiliations {when the node's members are the allowed list already, the publish follows the read at once} \
    {*}$geo_common -body {
        geo_own_info 1 $::PEP_FEATURES
        c setting set -key geoloc_allowed -value {alice@example.com}
        c geoloc publish -lat 1 -lon 2
        geo_affiliations [geo_last] {user@test.example.com owner alice@example.com member}
        set pub [geo_last]
        list [xsearch $pub pubsub publish -get @node] [dict get [geo_options $pub] pubsub#access_model]
    } -result {http://jabber.org/protocol/geoloc whitelist}

test geoloc-first-publish-creates-the-node-then-applies-the-list-and-publishes-again {with no node yet the publish makes it a whitelist, the list goes on it, and the item is published again for the members} \
    {*}$geo_common -body {
        geo_own_info 1 $::PEP_FEATURES
        c setting set -key geoloc_allowed -value {alice@example.com}
        set ::r none
        c geoloc publish -lat 1 -lon 2 -command {apply {{r} { set ::r ok }}}
        geo_item_not_found [geo_last]
        set pub1 [geo_last]
        geo_answer $pub1 result
        set afterFirst $::r
        set get [geo_last]
        geo_affiliations $get {user@test.example.com owner}
        set set [geo_last]
        geo_answer $set result
        set pub2 [geo_last]
        geo_answer $pub2 result
        list [dict get [geo_options $pub1] pubsub#access_model] $afterFirst \
            [xsearch $get pubsub affiliations -get @node] \
            [xsearch $set pubsub affiliations affiliation -get {@jid @affiliation}] \
            [dict get [geo_options $pub2] pubsub#access_model] $::r
    } -result {whitelist none http://jabber.org/protocol/geoloc {alice@example.com member} whitelist ok}

test geoloc-affiliations-refused-means-not-published {a server that cannot read the node's affiliations fails the publish: the item never goes out} \
    {*}$geo_common -body {
        geo_own_info 1 $::PEP_FEATURES
        set ::err ""
        set n [llength [c.conn get_written]]
        c geoloc publish -lat 1 -lon 2 -onerror {apply {{m} { set ::err $m }}}
        geo_answer [geo_last] error {
            j error -type cancel { j feature-not-implemented -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }
        set written [lmap s [lrange [c.conn get_written] $n end] {
            expr {[xsearch $s pubsub publish] ne "" ? "publish" : "other"}
        }]
        list [string match "*not published*" $::err] $written $::geo_events
    } -result {1 other {}}

test geoloc-precondition-reconfigures-the-node-to-the-whitelist {a node that exists under another access model is configured to the whitelist before the item goes out, never published bare} \
    {*}$geo_common -body {
        geo_own_info 1 $::PEP_FEATURES
        c geoloc publish -lat 1 -lon 2
        geo_affiliations [geo_last] {user@test.example.com owner}
        geo_answer [geo_last] error {
            j error -type cancel {
                j conflict -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j precondition-not-met -ns http://jabber.org/protocol/pubsub#errors
            }
        }
        set cfgGet [geo_last]
        geo_answer $cfgGet result {
            j pubsub -ns http://jabber.org/protocol/pubsub#owner {
                j configure -node http://jabber.org/protocol/geoloc {
                    j x -ns jabber:x:data -type form {
                        j field -var FORM_TYPE -type hidden { j value -body http://jabber.org/protocol/pubsub#node_config }
                        j field -var pubsub#access_model -type list-single {
                            j value -body presence
                            j option { j value -body presence }
                            j option { j value -body whitelist }
                        }
                        j field -var pubsub#persist_items -type boolean { j value -body 1 }
                    }
                }
            }
        }
        set cfgSet [geo_last]
        set access [lmap f [xsearch $cfgSet pubsub configure x field] {
            if {[xsearch $f -get @var] ne "pubsub#access_model"} continue
            xsearch $f value -get body
        }]
        geo_answer $cfgSet result
        set pub [geo_last]
        list $access [dict get [geo_options $pub] pubsub#access_model]
    } -result {whitelist whitelist}

test geoloc-stop-publishes-an-empty-geoloc-under-the-whitelist {stop publishes an empty <geoloc/> with the same options and forgets our own location} \
    {*}$geo_common -body {
        geo_own_info 1 $::PEP_FEATURES
        c.conn feed [geo_push user@test.example.com { j lat -body 1; j lon -body 2 }]
        c geoloc stop
        set pub [geo_last]
        set geo [lindex [xsearch $pub pubsub publish item geoloc -ns $::NS_GEO] 0]
        geo_answer $pub result
        list [llength [dict get $geo children]] [dict get [geo_options $pub] pubsub#access_model] \
            [dict get [c geoloc get -jid user@test.example.com] active] [lindex $::geo_events end]
    } -result {0 whitelist 0 {user@test.example.com 0 {} {}}}

# -- the allowed list ------------------------------------------------------

test geoloc-set-allowed-keeps-and-applies-the-list {set_allowed keeps the normalised list, our own JID left out, and adds the node's members on a live stream} \
    {*}$geo_common -body {
        geo_own_info 1 $::PEP_FEATURES
        set ::r none
        c geoloc set_allowed -jids {Bob@Example.com alice@example.com user@test.example.com bob@example.com} \
            -command {apply {{r} { set ::r ok }}}
        set get [geo_last]
        geo_affiliations $get {user@test.example.com owner}
        set set [geo_last]
        geo_answer $set result
        list [c geoloc allowed] [lmap a [xsearch $set pubsub affiliations affiliation] {
            list [xsearch $a -get @jid] [xsearch $a -get @affiliation]
        }] $::r [c setting get -key geoloc_allowed_dirty]
    } -result {{alice@example.com bob@example.com} {{alice@example.com member} {bob@example.com member}} ok 0}

test geoloc-a-reader-taken-off-deletes-the-node-and-publishes-afresh {a member no longer listed is taken off by deleting the node, never by an affiliation its own subscription outlives, and the location we share is published again to the list} \
    {*}$geo_common -body {
        geo_own_info 1 $::PEP_FEATURES
        c.conn feed [geo_push user@test.example.com { j lat -body 10; j lon -body 20 }]
        c setting set -key geoloc_allowed -value {alice@example.com carol@example.com}
        set ::r none
        c geoloc set_allowed -jids {alice@example.com} -command {apply {{r} { set ::r ok }}}
        geo_affiliations [geo_last] {user@test.example.com owner alice@example.com member carol@example.com member}
        set del [geo_last]
        geo_answer $del result
        set afterDelete $::r
        # The fresh publish: the list read on a node that is gone ...
        geo_item_not_found [geo_last]
        set pub1 [geo_last]
        geo_answer $pub1 result
        # ... the list on the new node, and the item again for its members.
        geo_affiliations [geo_last] {user@test.example.com owner}
        set set [geo_last]
        geo_answer $set result
        set pub2 [geo_last]
        list [xsearch $del pubsub -get ns] [xsearch $del pubsub delete -get @node] $afterDelete \
            [dict get [geo_options $pub1] pubsub#access_model] \
            [xsearch $set pubsub affiliations affiliation -get {@jid @affiliation}] \
            [xsearch $pub2 pubsub publish item geoloc lat -get body] \
            [dict get [geo_options $pub2] pubsub#access_model]
    } -result {http://jabber.org/protocol/pubsub#owner http://jabber.org/protocol/geoloc ok whitelist {alice@example.com member} 10.0 whitelist}

test geoloc-our-own-node-delete-event-is-no-stop {the <delete/> event our server pushes us for our own delete (taking a reader off) is no stop: the location stays ours and goes out again on the new node} \
    {*}$geo_common -body {
        geo_own_info 1 $::PEP_FEATURES
        c.conn feed [geo_push user@test.example.com { j lat -body 10; j lon -body 20 }]
        c setting set -key geoloc_allowed -value {alice@example.com carol@example.com}
        c geoloc set_allowed -jids {alice@example.com}
        geo_affiliations [geo_last] {user@test.example.com owner alice@example.com member carol@example.com member}
        set del [geo_last]
        set ::geo_events {}
        # Prosody 13 pushes the owner's <delete/> event before the result.
        c.conn feed [j message -from user@test.example.com {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j delete -node http://jabber.org/protocol/geoloc
            }
        }]
        geo_answer $del result
        geo_item_not_found [geo_last]
        set pub1 [geo_last]
        geo_answer $pub1 result
        geo_affiliations [geo_last] {user@test.example.com owner}
        geo_answer [geo_last] result
        set pub2 [geo_last]
        list $::geo_events [xsearch $pub1 pubsub publish item geoloc lat -get body] \
            [xsearch $pub2 pubsub publish item geoloc lat -get body] \
            [dict get [c geoloc get -jid user@test.example.com] active]
    } -result {{} 10.0 10.0 1}

test geoloc-a-list-with-no-node-to-go-on-stays-to-be-applied {a list read on a node that does not exist is not marked applied: it goes on the node the next publish makes} \
    {*}$geo_common -body {
        geo_own_info 1 $::PEP_FEATURES
        set ::r none
        c geoloc set_allowed -jids {alice@example.com} -command {apply {{r} { set ::r ok }}}
        geo_item_not_found [geo_last]
        list $::r [c setting get -key geoloc_allowed_dirty]
    } -result {ok 1}

test geoloc-a-reader-taken-off-before-a-publish-deletes-the-node-first {a publish whose list dropped a member deletes the node before the item goes out on a new one} \
    {*}$geo_common -body {
        geo_own_info 1 $::PEP_FEATURES
        c setting set -key geoloc_allowed -value {alice@example.com}
        c geoloc publish -lat 1 -lon 2
        geo_affiliations [geo_last] {user@test.example.com owner alice@example.com member carol@example.com member}
        set del [geo_last]
        geo_answer $del result
        set pub [geo_last]
        list [xsearch $del pubsub delete -get @node] [xsearch $pub pubsub publish -get @node] \
            [dict get [geo_options $pub] pubsub#access_model]
    } -result {http://jabber.org/protocol/geoloc http://jabber.org/protocol/geoloc whitelist}

# Answer every geoloc iq written from index $from on that is not in $skip
# (ids already answered), until none is left: a publish, an affiliations
# set or a delete with a result, an affiliations read with item-not-found.
# Answers the publishes seen, each "loc" or "empty", in wire order.
proc geo_drain {from {skip {}}} {
    set done $skip
    set pubs {}
    for {set round 0} {$round < 20} {incr round} {
        set more 0
        foreach iq [lrange [c.conn get_written] $from end] {
            set id [xsearch $iq -get @id]
            if {[dict get $iq tag] ne "iq" || $id in $done} continue
            lappend done $id
            if {[xsearch $iq pubsub publish -get @node] eq $::NS_GEO} {
                lappend pubs [expr {[xsearch $iq pubsub publish item geoloc lat -get body] ne "" ? "loc" : "empty"}]
                geo_answer $iq result
            } elseif {[xsearch $iq pubsub affiliations -get @node] eq $::NS_GEO && [xsearch $iq -get @type] eq "get"} {
                geo_item_not_found $iq
            } else {
                geo_answer $iq result
            }
            set more 1
            break
        }
        if {!$more} break
    }
    return $pubs
}

test geoloc-stop-after-a-reader-taken-off-is-the-last-word {set_allowed dropping a reader deletes the node and starts publishing the location afresh; a stop called before that publish went out is not overtaken by it: nothing but the empty <geoloc/> goes out, and our own location stays stopped (interop#1 S8)} \
    {*}$geo_common -body {
        geo_own_info 1 $::PEP_FEATURES
        c.conn feed [geo_push user@test.example.com { j lat -body 10; j lon -body 20 }]
        c setting set -key geoloc_allowed -value {alice@example.com}
        c geoloc set_allowed -jids {}
        geo_affiliations [geo_last] {user@test.example.com owner alice@example.com member}
        set del [geo_last]
        set mark [llength [c.conn get_written]]
        geo_answer $del result
        c geoloc stop
        list [geo_drain $mark [list [xsearch $del -get @id]]] [dict get [c geoloc get -jid user@test.example.com] active]
    } -result {empty 0}

test geoloc-stop-after-list-changes-back-to-back-is-the-last-word {set_allowed [] (a reader taken off: the node deleted, the location about to go out afresh), set_allowed [the reader] and stop called back to back: neither list change publishes the location after the stop, so the empty <geoloc/> is the last item (interop#1 S8)} \
    {*}$geo_common -body {
        geo_own_info 1 $::PEP_FEATURES
        c.conn feed [geo_push user@test.example.com { j lat -body 10; j lon -body 20 }]
        c setting set -key geoloc_allowed -value {alice@example.com}
        c geoloc set_allowed -jids {}
        geo_affiliations [geo_last] {user@test.example.com owner alice@example.com member}
        set del [geo_last]
        set mark [llength [c.conn get_written]]
        geo_answer $del result
        c geoloc set_allowed -jids {alice@example.com}
        set get [geo_last]
        c geoloc stop
        geo_affiliations $get {user@test.example.com owner}
        list [geo_drain $mark [list [xsearch $del -get @id] [xsearch $get -get @id]]] \
            [dict get [c geoloc get -jid user@test.example.com] active]
    } -result {empty 0}

test geoloc-set-allowed-refuses-a-full-jid {only bare JIDs may be allowed} \
    {*}$geo_common -body {
        list [catch {c geoloc set_allowed -jids {alice@example.com/phone}}] [c geoloc allowed]
    } -result {1 {}}

test geoloc-set-allowed-offline-is-applied-at-the-next-sign-in {a list set with no stream is kept and applied once our PEP is known again} \
    {*}$geo_common -body {
        c.conn fire_state waiting
        set ::r none
        set n [llength [c.conn get_written]]
        c geoloc set_allowed -jids {alice@example.com} -command {apply {{r} { set ::r ok }}}
        set offline [expr {[llength [c.conn get_written]] - $n}]
        set dirty [c setting get -key geoloc_allowed_dirty]
        c.conn fire_state connected
        geo_own_info 1 $::PEP_FEATURES
        set get [geo_last]
        geo_affiliations $get {user@test.example.com owner}
        set set [geo_last]
        geo_answer $set result
        list $::r $offline $dirty [xsearch $get pubsub affiliations -get @node] \
            [xsearch $set pubsub affiliations affiliation -get {@jid @affiliation}] \
            [c setting get -key geoloc_allowed_dirty]
    } -result {ok 0 1 http://jabber.org/protocol/geoloc {alice@example.com member} 0}

test geoloc-a-reader-taken-off-while-the-stream-is-down-goes-at-the-resume {a list set while the link is down is applied when the stream resumes: the node, whose reader is no longer listed, is read and deleted; a resume with nothing to apply asks nothing} \
    {*}$geo_common -body {
        c.conn fire_state connected
        geo_own_info 1 $::PEP_FEATURES
        set out {}
        foreach change {0 1} {
            c bus publish <Interrupted>
            c.conn fire_state waiting
            if {$change} { c geoloc set_allowed -jids {alice@example.com} }
            set n [llength [c.conn get_written]]
            c.conn fire_state connected
            c.conn fire_ready 1
            update
            set asked [lmap iq [lrange [c.conn get_written] $n end] {
                if {[xsearch $iq pubsub affiliations -get @node] ne $::NS_GEO} continue
                set iq
            }]
            lappend out [llength $asked]
        }
        geo_affiliations [lindex $asked 0] {user@test.example.com owner alice@example.com member bob@example.com member}
        set del [geo_last]
        geo_answer $del result
        lappend out [xsearch $del pubsub delete -get @node] [c setting get -key geoloc_allowed_dirty]
    } -result {0 1 http://jabber.org/protocol/geoloc 0}

test geoloc-someone-added-gets-the-current-location {adding a JID to the list while sharing publishes the location again, still as a whitelist} \
    {*}$geo_common -body {
        geo_own_info 1 $::PEP_FEATURES
        c.conn feed [geo_push user@test.example.com { j lat -body 10; j lon -body 20 }]
        c geoloc set_allowed -jids {alice@example.com}
        geo_affiliations [geo_last] {user@test.example.com owner}
        geo_answer [geo_last] result
        set pub [geo_last]
        list [xsearch $pub pubsub publish item geoloc lat -get body] \
            [dict get [geo_options $pub] pubsub#access_model]
    } -result {10.0 whitelist}

# -- receiving -------------------------------------------------------------

test geoloc-contact-location-is-stored-and-announced {a contact's location is kept with its fields and announced once} \
    {*}$geo_common -body {
        set loc {
            j accuracy -body 25
            j country -body Netherlands
            j lat -body 52.37
            j locality -body Amsterdam
            j lon -body 4.89
            j text -body "Dam square"
            j timestamp -body 2026-10-12T09:30:00Z
        }
        c.conn feed [geo_push Alice@Example.com $loc]
        c.conn feed [geo_push alice@example.com $loc]
        set g [c geoloc get -jid alice@example.com]
        list [dict get $g active] [dict get $g lat] [dict get $g lon] [dict get $g accuracy] \
            [dict get $g text] [dict get $g locality] [dict get $g country] \
            [expr {[dict get $g timestamp] == [ParseTimestamp 2026-10-12T09:30:00Z]}] \
            [expr {[dict get $g received] > 0}] $::geo_events
    } -result {1 52.37 4.89 25.0 {Dam square} Amsterdam Netherlands 1 1 {{alice@example.com 1 52.37 4.89}}}

test geoloc-invalid-coordinates-are-ignored {an item without a valid lat and lon is dropped and the kept location stays} \
    {*}$geo_common -body {
        c.conn feed [geo_push alice@example.com { j lat -body 1; j lon -body 2 }]
        c.conn feed [geo_push alice@example.com { j lat -body 95; j lon -body 2 }]
        c.conn feed [geo_push alice@example.com { j lat -body north; j lon -body 2 }]
        c.conn feed [geo_push alice@example.com { j text -body nowhere }]
        list [dict get [c geoloc get -jid alice@example.com] lat] [llength $::geo_events]
    } -result {1.0 1}

test geoloc-empty-geoloc-and-retraction-stop {an empty <geoloc/> and a retraction each say there is no location now} \
    {*}$geo_common -body {
        c.conn feed [geo_push alice@example.com { j lat -body 1; j lon -body 2 }]
        c.conn feed [geo_push alice@example.com {}]
        c.conn feed [geo_push bob@example.com { j lat -body 3; j lon -body 4 }]
        c.conn feed [j message -from bob@example.com {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node http://jabber.org/protocol/geoloc { j retract -id current }
            }
        }]
        list [dict get [c geoloc get -jid alice@example.com] active] \
            [dict get [c geoloc get -jid bob@example.com] active] [llength $::geo_events] [c geoloc list]
    } -result {0 0 4 {}}

test geoloc-from-a-stranger-is-dropped {a location event from a JID outside the roster files nothing} \
    {*}$geo_common -body {
        c.conn feed [geo_push stranger@example.com { j lat -body 1; j lon -body 2 }]
        list [c geoloc list] $::geo_events
    } -result {{} {}}

test geoloc-list-and-restart {geoloc list answers ours and contacts' by JID, and a fresh client on the same store reads them back} \
    {*}[tacky_env -mock conn \
        -extra-setup {tacky_store create gstore} \
        -extra-cleanup {catch {g2 destroy}; catch {g1 destroy}; gstore destroy}] \
    -body {
        tacky_client create g1 -store gstore -host test.example.com -port 5222 \
            -username user -password pass -resource res
        g1 roster StoreItem [j item -jid bob@example.com -subscription both]
        g1 configure -jid user@test.example.com/res
        g1.conn feed [geo_push bob@example.com { j lat -body 3; j lon -body 4 }]
        g1.conn feed [geo_push user@test.example.com { j lat -body 5; j lon -body 6 }]
        g1 destroy
        tacky_client create g2 -store gstore -host test.example.com -port 5222 \
            -username user -password pass -resource res
        g2 configure -jid user@test.example.com/res
        lmap e [g2 geoloc list] { list [dict get $e jid] [dict get $e lat] [dict get $e lon] }
    } -result {{bob@example.com 3.0 4.0} {user@test.example.com 5.0 6.0}}

test geoloc-own-publish-and-its-echo-are-one-change {our publish and the server's echo of it to this device are one <Changed>} \
    {*}$geo_common -body {
        geo_own_info 1 $::PEP_FEATURES
        c geoloc publish -lat 52.52 -lon 13.405 -accuracy 12 -text Here -locality Berlin \
            -country Germany -timestamp 1760000000654321
        geo_affiliations [geo_last] {user@test.example.com owner}
        set pub [geo_last]
        geo_answer $pub result
        c.conn feed [j message -from user@test.example.com {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node http://jabber.org/protocol/geoloc {
                    j #as-is [lindex [xsearch $pub pubsub publish item] 0]
                }
            }
        }]
        list [llength $::geo_events] [dict get [c geoloc get -jid user@test.example.com] timestamp]
    } -result {1 1760000000000000}

test geoloc-fetch-keeps-the-location-and-subscribes {fetch reads a contact's node, keeps and announces the location, and subscribes our bare JID to the node} \
    {*}$geo_common -body {
        set ::r ""
        c geoloc fetch -jid alice@example.com -command {apply {{r} { set ::r $r }}}
        set get [geo_last]
        c.conn feed [j iq -type result -id [xsearch $get -get @id] -from alice@example.com {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node http://jabber.org/protocol/geoloc {
                    j item -id current {
                        j geoloc -ns http://jabber.org/protocol/geoloc { j lat -body 5; j lon -body 6 }
                    }
                }
            }
        }]
        update
        set sub [geo_last]
        list [xsearch $get -get {@type @to}] [xsearch $get pubsub items -get @node] \
            [xsearch $sub -get {@type @to}] [xsearch $sub pubsub subscribe -get {@node @jid}] \
            [dict get $::r active] [dict get $::r lat] $::geo_events
    } -result {{get alice@example.com} http://jabber.org/protocol/geoloc {set alice@example.com} {http://jabber.org/protocol/geoloc user@test.example.com} 1 5.0 {{alice@example.com 1 5.0 6.0}}}

test geoloc-a-refusal-without-onerror-is-a-method-error \
    {with a -command and no -onerror, a read that failed (the contact's server timed out) is an error <MethodError> naming the method and the account, never silence} \
    {*}$geo_common -body {
        set ::r NONE
        set me [method_errors {
            c geoloc fetch -jid alice@example.com -command {apply {{r} { set ::r $r }}}
            set get [geo_last]
            c.conn feed [j iq -type error -id [xsearch $get -get @id] -from alice@example.com {
                j error -type wait { j remote-server-timeout -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }]
            update
        }]
        set e [lindex $me 0]
        list $::r [llength $me] [dict get $e -module] [dict get $e -method] [dict get $e -acc]
    } -result {NONE 1 geoloc fetch user@test.example.com}

test geoloc-fetch-refused-forgets-the-location {a refused read means we may not see a location there: the kept one is forgotten and nothing is subscribed} \
    {*}$geo_common -body {
        c.conn feed [geo_push alice@example.com { j lat -body 1; j lon -body 2 }]
        set ::r ""
        c geoloc fetch -jid alice@example.com -command {apply {{r} { set ::r $r }}}
        set get [geo_last]
        c.conn feed [j iq -type error -id [xsearch $get -get @id] -from alice@example.com {
            j error -type auth { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        update
        list [dict get $::r active] [dict get [c geoloc get -jid alice@example.com] active] \
            [expr {[geo_last] eq $get}] [lindex $::geo_events end]
    } -result {0 0 1 {alice@example.com 0 {} {}}}
