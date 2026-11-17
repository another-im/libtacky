# XEP-0503 Server-side Spaces (since 1.2.0, tacky/xmpp/modules/spaces.tcl):
# list, create, join, leave, delete, add_room and remove_room against an
# in-process pubsub service that keeps its nodes in memory (no rig server
# names its nodes spaces: Prosody 13 has no pubsub service on the rig, and
# ejabberd's is the one integration/test_spaces.tcl drives).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@example.com
set sp_env [tacky_env -mock conn -account $acc -extra-setup { fake_reset }]
set SERVICE pubsub.example.com
set PS http://jabber.org/protocol/pubsub

# -- the fake service ---------------------------------------------------------
#
# ::fake: nodes {node {type T title T access A items {{id ID node XML} ..}
# subs {jid state} owner JID}}; answered: the ids answered already.

proc fake_reset {} {
    set ::fake [dict create nodes {} answered {} refuse "" features {} filtered 0]
}

proc fake_node {node type title {owner owner@example.com} {access open}} {
    dict set ::fake nodes $node [dict create type $type title $title \
        access $access items {} subs {} owner $owner]
}

proc fake_item {node id xml} {
    set items [dict get $::fake nodes $node items]
    lappend items [list $id [::tacky::core::xml::parse $xml]]
    dict set ::fake nodes $node items $items
}

# $payload: a built node, or "" for an empty result.
proc reply {iq payload} {
    $::_client.conn feed [j iq -type result -from [xsearch $iq -get @to] -id [xsearch $iq -get @id] {
        if {$payload ne ""} { j #as-is $payload }
    }]
}

proc refuse {iq cond} {
    $::_client.conn feed [j iq -type error -from [xsearch $iq -get @to] -id [xsearch $iq -get @id] {
        j error -type cancel { j $cond -ns urn:ietf:params:xml:ns:xmpp-stanzas }
    }]
}

# Answer every iq to the service not answered yet, until none is left.
proc fake_run {} {
    for {set round 0} {$round < 20} {incr round} {
        set todo {}
        foreach st [$::_client.conn get_written] {
            if {[dict get $st tag] ne "iq" || [xsearch $st -get @to] ne $::SERVICE} continue
            set id [xsearch $st -get @id]
            if {$id in [dict get $::fake answered]} continue
            dict lappend ::fake answered $id
            lappend todo $st
        }
        if {![llength $todo]} return
        foreach st $todo { fake_answer $st }
    }
}

proc fake_answer {iq} {
    set me user@example.com
    set ps [lindex [xsearch $iq pubsub] 0]
    set info [lindex [xsearch $iq query -ns http://jabber.org/protocol/disco#info] 0]
    set disco_items [lindex [xsearch $iq query -ns http://jabber.org/protocol/disco#items] 0]
    if {$info ne "" && [xsearch $info -get @node] eq ""} {
        reply $iq [j query -ns http://jabber.org/protocol/disco#info {
            j identity -category pubsub -type service
            foreach f [dict get $::fake features] { j feature -var $f }
        }]
        return
    }
    if {$disco_items ne ""} {
        set filter [expr {[xsearch $disco_items filter -ns urn:xmpp:pubsub-filter:0] ne ""}]
        if {$filter} { dict set ::fake filtered 1 }
        reply $iq [j query -ns http://jabber.org/protocol/disco#items {
            dict for {n d} [dict get $::fake nodes] {
                if {$filter && [dict get $d type] ne "urn:xmpp:spaces:0"} continue
                j item -jid $::SERVICE -node $n -name [dict get $d title]
            }
            j item -jid elsewhere.example.com -node stray
        }]
        return
    }
    if {$info ne ""} {
        set node [xsearch $info -get @node]
        if {![dict exists $::fake nodes $node]} { refuse $iq item-not-found; return }
        set n [dict get $::fake nodes $node]
        reply $iq [j query -ns http://jabber.org/protocol/disco#info -node $node {
            j identity -category pubsub -type leaf
            j x -ns jabber:x:data -type result {
                j field -var FORM_TYPE -type hidden { j value -body http://jabber.org/protocol/pubsub#meta-data }
                j field -var pubsub#type { j value -body [dict get $n type] }
                j field -var pubsub#title { j value -body [dict get $n title] }
                j field -var pubsub#owner { j value -body [dict get $n owner] }
            }
        }]
        return
    }
    set op [lindex [dict get $ps children] 0]
    set what [dict get $op tag]
    set node [xsearch $op -get @node]
    if {$what in [dict get $::fake refuse]} { refuse $iq forbidden; return }
    switch -- $what {
        subscriptions - affiliations {
            set rows {}
            dict for {n d} [dict get $::fake nodes] {
                if {$what eq "subscriptions" && [dict exists $d subs $me]} {
                    lappend rows [list subscription $n [dict get $d subs $me]]
                }
                if {$what eq "affiliations" && [dict get $d owner] eq $me} {
                    lappend rows [list affiliation $n owner]
                }
            }
            reply $iq [j pubsub -ns $::PS {
                j $what {
                    foreach r $rows {
                        lassign $r tag n state
                        if {$tag eq "subscription"} {
                            j subscription -node $n -jid $me -subscription $state
                        } else {
                            j affiliation -node $n -affiliation $state
                        }
                    }
                }
            }]
        }
        items {
            if {![dict exists $::fake nodes $node]} { refuse $iq item-not-found; return }
            set items [dict get $::fake nodes $node items]
            reply $iq [j pubsub -ns $::PS {
                j items -node $node {
                    foreach it $items {
                        lassign $it id x
                        j item -id $id { j #as-is $x }
                    }
                }
            }]
        }
        create {
            set fields {}
            foreach f [xsearch $ps configure x field] {
                dict set fields [xsearch $f -get @var] [xsearch $f value -get body]
            }
            fake_node $node [dict getdef $fields pubsub#type ""] [dict getdef $fields pubsub#title ""] \
                $me [dict getdef $fields pubsub#access_model ""]
            dict set ::fake last_config $fields
            reply $iq {}
        }
        subscribe {
            if {![dict exists $::fake nodes $node]} { refuse $iq item-not-found; return }
            set state [expr {[dict get $::fake nodes $node access] eq "authorize" ? "pending" : "subscribed"}]
            dict set ::fake nodes $node subs [xsearch $op -get @jid] $state
            reply $iq [j pubsub -ns $::PS {
                j subscription -node $node -jid [xsearch $op -get @jid] -subscription $state
            }]
        }
        unsubscribe {
            set subs [dict get $::fake nodes $node subs]
            dict unset subs [xsearch $op -get @jid]
            dict set ::fake nodes $node subs $subs
            reply $iq {}
        }
        delete {
            set nodes [dict get $::fake nodes]
            dict unset nodes $node
            dict set ::fake nodes $nodes
            reply $iq {}
        }
        publish {
            set it [lindex [xsearch $op item] 0]
            set id [xsearch $it -get @id]
            set items [lsearch -all -inline -not -index 0 -exact [dict get $::fake nodes $node items] $id]
            lappend items [list $id [lindex [dict get $it children] 0]]
            dict set ::fake nodes $node items $items
            reply $iq {}
        }
        retract {
            set id [xsearch $op item -get @id]
            set items [lsearch -all -inline -not -index 0 -exact [dict get $::fake nodes $node items] $id]
            dict set ::fake nodes $node items $items
            reply $iq {}
        }
        default { refuse $iq feature-not-implemented }
    }
}

proc capture {} {
    set ::got NONE
    set ::err ""
    list -command [list apply {{r} { set ::got $r }}] \
        -onerror [list apply {{e} { set ::err $e }}]
}

proc call {args} {
    tacky spaces {*}$args -acc $::acc {*}[capture]
    fake_run
    if {$::err ne ""} { return "ERROR: $::err" }
    return $::got
}

set CONF urn:xmpp:bookmarks:1

test spaces-list-reads-the-spaces-we-belong-to \
    {list asks the service for our subscriptions and affiliations and answers each space's name and rooms, a node that is no space left out} \
    {*}$sp_env -body {
        fake_node dev urn:xmpp:spaces:0 {The developers corner}
        fake_node blog urn:xmpp:microblog:0 Blog
        fake_node mine urn:xmpp:spaces:0 Mine user@example.com
        dict set ::fake nodes dev subs user@example.com subscribed
        dict set ::fake nodes blog subs user@example.com subscribed
        fake_item dev socks@conference.example.com "<conference xmlns='$CONF' name='Socks'/>"
        fake_item dev talk@conference.example.com "<conference xmlns='$CONF'/>"
        fake_item dev urn:xmpp:spaces:avatar:metadata:0 "<metadata xmlns='urn:xmpp:avatar:metadata'><info id='a' bytes='1' type='image/png' url='https://example.com/a.png'/></metadata>"
        lmap s [call list] { list [dict get $s jid] [dict get $s name] [dict get $s rooms] [dict get $s avatar] [dict get $s state] }
    } -result {{pubsub.example.com/dev {The developers corner} {socks@conference.example.com talk@conference.example.com} https://example.com/a.png subscribed} {pubsub.example.com/mine Mine {} {} owner}}

test spaces-create-makes-a-public-space-and-joins-it \
    {create makes a node typed urn:xmpp:spaces:0, open, titled with the name, subscribes to it and answers its JID; <Changed> follows} \
    {*}$sp_env -body {
        set ::changes 0
        set tag [tacky listen spaces <Changed> [list apply {{a} { incr ::changes }}]]
        set jid [call create -name Friends]
        tacky unlisten $tag
        if {[string match ERROR* $jid]} { return $jid }
        set c [dict get $::fake last_config]
        set node [jid resource $jid]
        list [jid bare $jid] [string match space-* $node] [dict get $c pubsub#type] \
            [dict get $c pubsub#access_model] [dict get $c pubsub#title] \
            [dict get $::fake nodes $node subs user@example.com] $::changes
    } -result {pubsub.example.com 1 urn:xmpp:spaces:0 open Friends subscribed 1}

test spaces-a-private-space-waits-for-its-owner \
    {create -private 1 asks access model authorize; joining someone's private space answers pending} \
    {*}$sp_env -body {
        call create -name Secret -private 1
        set c [dict get $::fake last_config]
        fake_node club urn:xmpp:spaces:0 Club owner@example.com authorize
        list [dict get $c pubsub#access_model] [call join -jid pubsub.example.com/club]
    } -result {authorize pending}

test spaces-join-and-leave \
    {join subscribes our bare JID, leave unsubscribes it} \
    {*}$sp_env -body {
        fake_node dev urn:xmpp:spaces:0 Dev
        set a [call join -jid xmpp:pubsub.example.com?\;node=dev]
        set in [dict get $::fake nodes dev subs]
        set b [call leave -jid pubsub.example.com/dev]
        list $a $in $b [dict get $::fake nodes dev subs]
    } -result {subscribed {user@example.com subscribed} {} {}}

test spaces-rooms-are-added-and-removed \
    {add_room publishes a XEP-0402 conference item under the room's JID, remove_room retracts it, and list sees each} \
    {*}$sp_env -body {
        fake_node dev urn:xmpp:spaces:0 Dev user@example.com
        call add_room -jid pubsub.example.com/dev -room Socks@Conference.example.com -name Socks
        set one [dict get [lindex [call list] 0] rooms]
        set item [lindex [dict get $::fake nodes dev items] 0 1]
        call remove_room -jid pubsub.example.com/dev -room socks@conference.example.com
        list $one [dict get $item tag] [dict get $item ns] [xsearch $item -get @name] \
            [dict get [lindex [call list] 0] rooms]
    } -result {socks@conference.example.com conference urn:xmpp:bookmarks:1 Socks {}}

test spaces-delete-removes-the-node \
    {delete sends the owner's <delete/>, and the space is gone from list} \
    {*}$sp_env -body {
        fake_node dev urn:xmpp:spaces:0 Dev user@example.com
        set before [llength [call list]]
        set r [call delete -jid pubsub.example.com/dev]
        set ns ""
        foreach st [$::_client.conn get_written] {
            if {[xsearch $st pubsub delete] ne ""} { set ns [xsearch $st pubsub -get ns] }
        }
        list $before $r $ns [llength [call list]]
    } -result {1 {} http://jabber.org/protocol/pubsub#owner 0}

test spaces-a-refusal-reaches-the-onerror \
    {the service's forbidden on a publish reaches -onerror in words} \
    {*}$sp_env -body {
        fake_node dev urn:xmpp:spaces:0 Dev
        dict set ::fake refuse publish
        call add_room -jid pubsub.example.com/dev -room r@conference.example.com
    } -result {ERROR: The space did not take the room (forbidden)}

test spaces-a-refusal-without-onerror-is-a-method-error \
    {with a -command and no -onerror, the service's forbidden is an error <MethodError> naming the method and the account; it was only logged} \
    {*}$sp_env -body {
        fake_node dev urn:xmpp:spaces:0 Dev
        dict set ::fake refuse publish
        set ::got NONE
        set me [method_errors {
            tacky spaces add_room -jid pubsub.example.com/dev -room r@conference.example.com -acc $::acc \
                -command [list apply {{r} { set ::got $r }}]
            fake_run
        }]
        set e [lindex $me 0]
        list $::got [llength $me] [dict get $e -module] [dict get $e -method] [dict get $e -acc] [dict get $e -message]
    } -result {NONE 1 spaces add_room user@example.com {The space did not take the room (forbidden)}}

test spaces-a-jid-that-names-no-space-is-refused \
    {a bare service JID, or a room that is no bare JID, is refused to the caller before anything goes out} \
    {*}$sp_env -body {
        set n [llength [$::_client.conn get_written]]
        list [call join -jid pubsub.example.com] \
            [call add_room -jid pubsub.example.com/dev -room r@c.example/nick] \
            [expr {[llength [$::_client.conn get_written]] - $n}]
    } -result {{ERROR: spaces: a space's JID is its service and node, SERVICE/NODE} {ERROR: spaces add_room: -room is a room's bare JID} 0}

test spaces-list-when-the-service-refuses-both \
    {a service that answers neither subscriptions nor affiliations is an error in words} \
    {*}$sp_env -body {
        dict set ::fake refuse subscriptions
        set a [call list]
        dict set ::fake refuse {subscriptions affiliations}
        list $a [call list]
    } -result {{} {ERROR: The service listed no spaces (forbidden)}}

test spaces-a-rooms-parent-is-its-chat-rows-space \
    {a room whose disco#info names its space (a urn:xmpp:spaces:0 form's parent) carries it on its chat-list row and keeps it} \
    {*}$sp_env -body {
        set ::spc 0
        set tag [$::_client bus subscribe ::spc_probe muc:<Space> [list apply {{args} { incr ::spc }}]]
        $::_client muc join -jid lobby@conference.example.com -nick me
        set q ""
        foreach st [$::_client.conn get_written] {
            if {[xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""} { set q $st }
        }
        $::_client.conn feed [j iq -type result -from lobby@conference.example.com -id [xsearch $q -get @id] {
            j query -ns http://jabber.org/protocol/disco#info {
                j identity -category conference -type text
                j feature -var http://jabber.org/protocol/muc
                j feature -var urn:xmpp:spaces:0
                j x -ns jabber:x:data -type result {
                    j field -var FORM_TYPE -type hidden { j value -body urn:xmpp:spaces:0 }
                    j field -var parent { j value -body {xmpp:pubsub.example.com?;node=dev} }
                }
            }
        }]
        $::_client bus unsubscribe ::spc_probe
        list [$::_client muc SpaceOf lobby@conference.example.com] \
            [dict getdef [$::_client chatlist MakeEntry lobby@conference.example.com?join bookmarks {} {} {unread 0 mentions 0} {} {}] space NONE] \
            [[$::_client store] module_get_text [$::_client account_id] muc_space {lobby@conference.example.com}] \
            $::spc
    } -result {pubsub.example.com/dev pubsub.example.com/dev pubsub.example.com/dev 1}

# -- since 1.3.0: notifications, §5.5, browse ---------------------------------

# A notification of node $node from $from, its <event/>'s one child $child.
proc notify {from node child} {
    $::_client.conn feed [j message -from $from -to user@example.com {
        j event -ns http://jabber.org/protocol/pubsub#event { j #as-is $child }
    }]
}

proc written_now {} { llength [$::_client.conn get_written] }

test spaces-notifications-move-the-kept-spaces-on \
    {after one list, the space node's notifications (a room published, another retracted, the avatar and banner published, the title configured) are laid over what is kept, each tells <Changed>, and list answers from it with nothing sent} \
    {*}$sp_env -body {
        fake_node dev urn:xmpp:spaces:0 Dev
        dict set ::fake nodes dev subs user@example.com subscribed
        fake_item dev socks@conference.example.com "<conference xmlns='$CONF' name='Socks'/>"
        call list
        set ::changes 0
        set tag [tacky listen spaces <Changed> [list apply {{a} { incr ::changes }}]]
        notify $SERVICE dev [j items -node dev {
            j item -id talk@conference.example.com { j conference -ns $::CONF }
            j item -id urn:xmpp:spaces:avatar:metadata:0 {
                j metadata -ns urn:xmpp:avatar:metadata { j info -id a -bytes 1 -type image/png -url https://example.com/a.png }
            }
            j item -id urn:xmpp:spaces:banner:metadata:0 {
                j metadata -ns urn:xmpp:avatar:metadata { j info -id b -bytes 1 -type image/png -url https://example.com/b.png }
            }
        }]
        notify $SERVICE dev [j items -node dev { j retract -id socks@conference.example.com }]
        notify $SERVICE dev [j configuration -node dev {
            j x -ns jabber:x:data -type result {
                j field -var FORM_TYPE -type hidden { j value -body http://jabber.org/protocol/pubsub#node_config }
                j field -var pubsub#title { j value -body {Dev corner} }
            }
        }]
        tacky unlisten $tag
        set n [written_now]
        set s [lindex [call list] 0]
        list $::changes [expr {[written_now] - $n}] [dict get $s name] [dict get $s rooms] \
            [dict get $s avatar] [dict get $s banner]
    } -result {3 0 {Dev corner} talk@conference.example.com https://example.com/a.png https://example.com/b.png}

test spaces-a-notification-from-elsewhere-is-not-taken \
    {a notification naming the space's node from another JID than its service changes nothing kept; a delete from the service drops the space} \
    {*}$sp_env -body {
        fake_node dev urn:xmpp:spaces:0 Dev
        dict set ::fake nodes dev subs user@example.com subscribed
        call list
        notify mallory@example.net dev [j items -node dev {
            j item -id evil@conference.example.net { j conference -ns $::CONF }
        }]
        set a [dict get [lindex [call list] 0] rooms]
        notify $SERVICE dev [j delete -node dev]
        set n [written_now]
        set b [call list]
        list $a $b [expr {[written_now] - $n}]
    } -result {{} {} 0}

test spaces-the-next-session-lists-afresh \
    {a disconnect forgets that the kept spaces are whole: the next list asks the service again} \
    {*}$sp_env -body {
        fake_node dev urn:xmpp:spaces:0 Dev
        dict set ::fake nodes dev subs user@example.com subscribed
        call list
        $::_client bus publish <Disconnect>
        set n [written_now]
        call list
        expr {[written_now] - $n > 0}
    } -result 1

test spaces-joining-reads-the-space-into-what-is-kept \
    {joining a space after a list reads its name and rooms, so the next list has it with nothing sent} \
    {*}$sp_env -body {
        fake_node dev urn:xmpp:spaces:0 Dev
        fake_item dev socks@conference.example.com "<conference xmlns='$CONF'/>"
        call list
        call join -jid pubsub.example.com/dev
        set n [written_now]
        set l [call list]
        list [lmap s $l { list [dict get $s jid] [dict get $s rooms] [dict get $s state] }] [expr {[written_now] - $n}]
    } -result {{{pubsub.example.com/dev socks@conference.example.com subscribed}} 0}

test spaces-banner-and-subnodes-are-handed-over \
    {a space's banner URL and its XEP-0330 sub-nodes (as xmpp: URIs) are in the Space list answers} \
    {*}$sp_env -body {
        fake_node dev urn:xmpp:spaces:0 Dev
        dict set ::fake nodes dev subs user@example.com subscribed
        fake_item dev urn:xmpp:spaces:banner:metadata:0 "<metadata xmlns='urn:xmpp:avatar:metadata'><info id='b' bytes='1' type='image/png' url='https://example.com/b.png'/></metadata>"
        fake_item dev sub1 "<subscription xmlns='urn:xmpp:pubsub:subscription:0' server='pubsub.other.example' node='news'/>"
        set s [lindex [call list] 0]
        list [dict get $s banner] [dict get $s subnodes]
    } -result {https://example.com/b.png {{xmpp:pubsub.other.example?;node=news}}}

# A room's disco#info naming space $space; muc learns it.
proc room_claims {room space {service ""}} {
    if {$service eq ""} { set service $::SERVICE }
    $::_client muc join -jid $room -nick me
    set q ""
    foreach st [$::_client.conn get_written] {
        if {[xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""
                && [xsearch $st -get @to] eq $room} { set q $st }
    }
    $::_client.conn feed [j iq -type result -from $room -id [xsearch $q -get @id] {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category conference -type text
            j feature -var http://jabber.org/protocol/muc
            j feature -var urn:xmpp:spaces:0
            j x -ns jabber:x:data -type result {
                j field -var FORM_TYPE -type hidden { j value -body urn:xmpp:spaces:0 }
                j field -var parent { j value -body "xmpp:$service?;node=$space" }
            }
        }
    }]
}

proc verified_row {room} {
    dict getdef [$::_client chatlist MakeEntry $room?join bookmarks {} {} {unread 0 mentions 0} {} {}] \
        space_verified NONE
}

test spaces-a-rooms-claim-is-checked-against-its-space \
    {§5.5: a room whose disco#info names a space that lists it is verified once the space's items answer (asked once), a room the space does not list is not; the chat row says so and spaces:<Verified> tells the change} \
    {*}$sp_env -body {
        fake_node dev urn:xmpp:spaces:0 Dev
        fake_item dev lobby@conference.example.com "<conference xmlns='$CONF'/>"
        set ::told {}
        $::_client bus subscribe ::spv_probe spaces:<Verified> [list apply {{args} { lappend ::told [dict get $args -jid] }}]
        room_claims lobby@conference.example.com dev
        set before [verified_row lobby@conference.example.com]
        fake_run
        room_claims impostor@conference.example.com dev
        fake_run
        set asks 0
        foreach st [$::_client.conn get_written] {
            if {[xsearch $st pubsub items -get @node] eq "dev"} { incr asks }
        }
        $::_client bus unsubscribe ::spv_probe
        list $before [verified_row lobby@conference.example.com] \
            [verified_row impostor@conference.example.com] $asks $::told
    } -result {0 1 0 1 lobby@conference.example.com}

test spaces-a-claim-naming-another-service-is-not-asked \
    {§5.5: a room whose disco#info names a space on a service other than our own server's is left unverified and nothing is sent to that service, on this connection or the next (FABLE-REVIEW M9)} \
    {*}$sp_env -body {
        room_claims lobby@conference.example.com x beacon.attacker.example
        fake_run
        $::_client bus publish <Disconnect>
        room_claims lobby@conference.example.com x beacon.attacker.example
        fake_run
        set sent 0
        foreach st [$::_client.conn get_written] {
            if {[string match *attacker.example [xsearch $st -get @to]]} { incr sent }
        }
        list $sent [verified_row lobby@conference.example.com]
    } -result {0 0}

test spaces-a-kept-space-that-drops-a-room-unverifies-it \
    {a room verified against a kept space is no longer once the space's notification retracts it} \
    {*}$sp_env -body {
        fake_node dev urn:xmpp:spaces:0 Dev
        dict set ::fake nodes dev subs user@example.com subscribed
        fake_item dev lobby@conference.example.com "<conference xmlns='$CONF'/>"
        call list
        room_claims lobby@conference.example.com dev
        set a [$::_client spaces Verified lobby@conference.example.com]
        notify $SERVICE dev [j items -node dev { j retract -id lobby@conference.example.com }]
        list $a [$::_client spaces Verified lobby@conference.example.com]
    } -result {1 0}

test spaces-browse-asks-with-the-filter-where-the-service-has-it \
    {browse of a service advertising urn:xmpp:pubsub-filter:0 asks its disco#items with XEP-0462's filter and answers its spaces with their rooms; a node of another JID is not asked} \
    {*}$sp_env -body {
        dict set ::fake features urn:xmpp:pubsub-filter:0
        fake_node dev urn:xmpp:spaces:0 Dev
        fake_node blog urn:xmpp:microblog:0 Blog
        fake_item dev socks@conference.example.com "<conference xmlns='$CONF'/>"
        set l [call browse -jid $SERVICE]
        set stray 0
        foreach st [$::_client.conn get_written] {
            if {[xsearch $st -get @to] eq "elsewhere.example.com"} { incr stray }
        }
        list [dict get $::fake filtered] [lmap s $l { list [dict get $s jid] [dict get $s name] [dict get $s rooms] [dict get $s state] }] $stray
    } -result {1 {{pubsub.example.com/dev Dev socks@conference.example.com {}}} 0}

test spaces-browse-without-the-filter-tells-spaces-apart \
    {browse of a service without XEP-0462 lists every node and leaves out those whose disco#info is no space's; a space we belong to carries our state} \
    {*}$sp_env -body {
        fake_node dev urn:xmpp:spaces:0 Dev
        fake_node blog urn:xmpp:microblog:0 Blog
        dict set ::fake nodes dev subs user@example.com subscribed
        call list
        set l [call browse -jid $SERVICE]
        list [dict get $::fake filtered] [lmap s $l { list [dict get $s jid] [dict get $s state] }]
    } -result {0 {{pubsub.example.com/dev subscribed}}}
