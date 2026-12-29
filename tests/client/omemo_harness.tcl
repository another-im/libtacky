# Test harness for tacky_omemo: a stand-in client and a stand-in server.
#
# tacky_omemo talks to its client through a small surface -- store, account_id,
# bus, iq, pubsub, caps, emit, write, message, setting, cget -jid -- and this
# file provides exactly that, with the real `iq`, `tacky_client_bus`,
# `tacky_store` and `tacky_setting` underneath. It was written because tacky_client
# could not be constructed under Tcl 9 at all until Phase 3 removed its sqlite
# handle.
#
# It stays now that it can. test_omemo.tcl asserts on one
# stanza or one event at a time and a whole client underneath would only get in
# the way. What a stand-in cannot vouch for -- that tacky_client installs the
# module, that the client's own dispatch routes an <encrypted/> message to it,
# that a PEP event arrives through the real pubsub module, that a decrypted body
# reaches the message store -- is test_omemo_client.tcl's job, against the real
# thing. Note in particular that the `feed` below is two cases written from the
# same reading of the code it drives, so its agreeing with that code proves
# nothing; that is exactly the seam the other suite covers.
#
# The peers -- a contact's device, another device of ours -- are
# `omemo_test_peer`s: a device of another client, on the same ratchet, which
# keeps its own lists and bundles and encrypts and decrypts the way such a
# client does.
#
# The server side is a dict of PEP nodes. `answer` walks the IQs the client
# wrote and replies the way a PEP service would: items for a node it has,
# item-not-found for one it does not, an ack for a publish (which it records
# and stores, so a later fetch sees it).
package provide tacky::omemoharness 0.1

package require tacky::core::type
package require tacky::xmpp::client
# The fake server answers no disco#info of the account's own, so a bundle
# would wait for its features (publish.tcl AwaitFeatures); the case of that
# wait sets its own.
set ::xmpp::client::omemo::FEATURES_WAIT_MS 0
package require tacky::omemo 0.2
package require tacky::omemov2standin
package require tcltest

# The fake server answers no archive query unless a test does, so a client's
# catch-up never ends here: the warm-up fetches that wait for its end
# (omemo.tcl WarmBundles) go at once. test_omemo_warmup.tcl has them wait.
set ::xmpp::client::omemo::WARM_HOLD_MS 0

tacky::type omemo_test_client {
    option -jid -default ""
    # What the client calls itself (backend's -client-name): the default device label.
    option -client-name -default ""

    component iq -public iq
    component bus -public bus
    component ask -public ask
    component setting -public setting
    component omemo -public omemo

    variable Store ""
    variable AccountId ""
    variable Written {}
    variable Emitted {}
    variable Delivered {}
    variable Features {}
    variable PeerFeatures {}
    variable Subs {}
    variable PubsubHandlers

    # -store shares a store between two clients (a "restart").
    option -store -default "" -readonly yes

    # tacky_client's own bare JID.
    method bare {} { jid norm [jid bare $options(-jid)] }

    constructor args {
        $self configurelist $args
        array set PubsubHandlers {}
        if {$options(-store) ne ""} {
            set Store $options(-store)
        } else {
            set Store [tacky_store $self.store]
        }
        set AccountId [$Store account_id [jid bare $options(-jid)]]
        install bus using tacky_client_bus $self.bus
        install ask using tacky_client_ask $self.ask -client $self
        install iq using iq $self.iq -send-command [mymethod write] \
            -own-jid-command [mymethod cget -jid]
        install setting using tacky_setting $self.setting \
            -store $Store -account $AccountId -owner $self
        install omemo using tacky_omemo $self.omemo -client $self
    }

    destructor {
        catch {$self.omemo destroy}
        catch {$self.ask destroy}
        catch {$self.pubsub destroy}
        catch {$self.setting destroy}
        catch {$self.iq destroy}
        catch {$self.bus destroy}
        if {[info commands $self.store] ne ""} { catch {$self.store destroy} }
    }

    # ---- what tacky_client offers a module ----
    method store {} { return $Store }
    method account_id {} { return $AccountId }
    method write {stanza} { lappend Written $stanza }
    method emit {module event args} {
        $bus publish ${module}:${event} {*}$args
        lappend Emitted [list $module $event {*}$args]
    }
    # Handlers are kept here (feed dispatches to them); a publish goes
    # through the real pubsub module's (publishItem, publishPrivate), made
    # on first use so its <Ready> disco#info is never written.
    # What our server's disco#info said (own_info): "" not asked, "?" asked
    # and no answer yet, else its features.
    variable OwnInfo ""
    method own_info {features} {
        set OwnInfo $features
        if {$features ni {"" "?"}} { $bus publish pubsub:<OwnInfo> -pep supported -features $features }
    }
    method pubsub {cmd {node ""} args} {
        switch -- $cmd {
            ownAwaited { return [expr {$OwnInfo eq "?"}] }
            ownFeature {
                if {$OwnInfo in {"" "?"}} { return unknown }
                return [expr {$node in $OwnInfo ? "supported" : "unsupported"}]
            }
            handler   { set PubsubHandlers($node) [lindex $args end] }
            unhandler { unset -nocomplain PubsubHandlers($node) }
            publishItem - publishPrivate {
                if {[info commands $self.pubsub] eq ""} {
                    tacky_pubsub $self.pubsub -client $self
                }
                $self.pubsub $cmd $node {*}$args
            }
        }
    }
    # What tacky_pubsub asks of its client: no roster here.
    method kind {} { return component }
    method caps {cmd args} {
        switch -- $cmd {
            peerHas {
                # What a test said a peer's caps resolved to (peer_features).
                lassign $args jid wanted
                if {![dict exists $PeerFeatures $jid]} { return 0 }
                foreach f $wanted {
                    if {$f ni [dict get $PeerFeatures $jid]} { return 0 }
                }
                return 1
            }
            default { lappend Features [lindex $args 0] }
        }
    }
    # A peer's resolved caps, for caps peerHas; a roster subscription, for
    # roster subscription (none set: no roster here, as before).
    method peer_features {jid features} { dict set PeerFeatures $jid $features }
    method set_subscription {jid sub} { dict set Subs $jid $sub }
    method roster {cmd args} {
        if {$cmd ne "subscription"} { error "omemo_test_client: no roster $cmd" }
        set jid [dict get $args -jid]
        if {![dict exists $Subs $jid]} { error "omemo_test_client: no roster" }
        return [dict get $Subs $jid]
    }
    # (No stream here: what waits for a stanza to be handled runs at once.)
    method afterStanza {cmd} { uplevel #0 $cmd }
    method asOne {cmd} { uplevel #0 $cmd }
    method message {cmd args} {
        # (No row there is, and no room to wait: strays.tcl seen, incoming.tcl
        # UnlistedMay.)
        if {$cmd in {messagestore KeyWaitRoom}} { return 0 }
        $self Deliver $cmd {*}$args
    }
    method Deliver {cmd stanza} { lappend Delivered $stanza }

    # ---- the inbound side of client.tcl's dispatch, reduced ----
    method feed {stanza} {
        switch -- [dict get $stanza tag] {
            iq { $iq feed $stanza }
            message {
                set node [xsearch $stanza event items -get @node]
                if {$node ne "" && [info exists PubsubHandlers($node)]} {
                    {*}$PubsubHandlers($node) $stanza
                    return
                }
                if {[$omemo OnMessage $stanza]} return
                lappend Delivered $stanza
            }
        }
    }

    method ready {} { $iq live 1; $omemo AskAhead; $bus publish <Ready> }
    method disconnect {} { $iq live 0; $bus publish <Disconnect> }
    # A stream resumed (XEP-0198): nothing dropped, <Resumed> told.
    method resumed {} { $iq live 1; $bus publish <Resumed> }

    # ---- inspection ----
    method written {} { return $Written }
    method emitted {} { return $Emitted }
    method delivered {} { return $Delivered }
    method features {} { return $Features }
    method clear {} { set Written {}; set Emitted {}; set Delivered {} }

    # Events of one name, as {-key value ...} dicts.
    method events {event} {
        set out {}
        foreach e $Emitted {
            if {[lindex $e 1] eq $event} { lappend out [lrange $e 2 end] }
        }
        return $out
    }
}

# A PEP service: nodes per JID, answering the client's IQs.
tacky::type omemo_fake_server {
    # {jid node} -> list of item nodes (each a <item id=..> node dict)
    variable Nodes
    # Published {jid node itemId} in order, for assertions.
    variable Publishes {}
    variable Answered
    # Nodes whose fetches are swallowed, to exercise the client's deadlines.
    variable Muted {}

    constructor {} {
        set Nodes [dict create]
        array set Answered {}
    }

    # Put one item under a node, replacing an item with the same id.
    method put {jid node itemId payload} {
        set items [dict getdef $Nodes [list $jid $node] {}]
        set kept {}
        foreach it $items {
            if {[xsearch $it -get @id] ne $itemId} { lappend kept $it }
        }
        lappend kept [j item -id $itemId { j #as-is $payload }]
        dict set Nodes [list $jid $node] $kept
    }
    method drop {jid node} { dict unset Nodes [list $jid $node] }
    method has {jid node} { dict exists $Nodes [list $jid $node] }
    method item {jid node {itemId ""}} {
        foreach it [dict getdef $Nodes [list $jid $node] {}] {
            if {$itemId eq "" || [xsearch $it -get @id] eq $itemId} {
                return [lindex [dict get $it children] 0]
            }
        }
        return ""
    }
    method publishes {} { return $Publishes }
    method clear_publishes {} { set Publishes {} }
    method mute {node} { lappend Muted $node }
    method unmute {node} { set Muted [lsearch -all -inline -not -exact $Muted $node] }
    # Publishes to $node go unanswered until `unhold`, then are answered.
    method hold {node} { lappend Held $node }
    method unhold {node} { set Held [lsearch -all -inline -not -exact $Held $node] }
    # What $client has written and is not answered yet never will be.
    method swallow {client} {
        foreach s [$client written] { set Answered([xsearch $s -get @id]) 1 }
    }
    # A client started anew counts its request ids from the start again.
    method forget_answered {} { array unset Answered }
    variable Held {}
    # Every set on $node (a publish, a retract, a delete) is answered with
    # the error $condition; and the owner deletes and retractions done, in
    # order: {jid delete node} or {jid retract node itemId}.
    # With an item's id, only what publishes that item.
    method refuse {node condition {item ""}} {
        dict set Refused $node $condition
        dict set RefusedItem $node $item
    }
    variable RefusedItem {}
    # `refuse` undone: sets on $node are answered again.
    method accept {node} { dict unset Refused $node; dict unset RefusedRead $node }
    # A read of $node's items answered with error $condition (a server
    # without PEP: feature-not-implemented).
    method refuse_read {node condition} { dict set RefusedRead $node $condition }
    variable RefusedRead {}
    # Every disco#items is answered with error {type condition}; "" ends it.
    method refuse_items {error} { set RefusedItems $error }

    # 1: disco#items on a node of an account is item-not-found though the
    # node is there and listed (Openfire 5.1.2); 0 ends it.
    method hide_node_items {on} { set HiddenItems $on }
    variable RefusedItems ""
    variable HiddenItems 0
    # A read of $node's items is answered with a passing error (type wait).
    method fail_read {node condition} { dict set FailedRead $node $condition }
    method mend_read {node} { dict unset FailedRead $node }
    variable FailedRead {}
    method removals {} { return $Removals }
    # A node's affiliations beside its owner (XEP-0060 8.9), as other
    # devices of the account set them: {jid affiliation ...}. A query of a
    # node that is not there is item-not-found.
    method affiliate {jid node affs} { dict set Affiliations [list $jid $node] $affs }
    method affiliations {jid node} { dict getdef $Affiliations [list $jid $node] {} }
    # Every owner request of TYPE (get, set) for $node's affiliations is
    # answered with error $condition, "" ends it.
    method refuse_affiliations {node type condition} {
        dict set RefusedAffiliations [list $node $type] $condition
    }
    variable Affiliations {}
    variable RefusedAffiliations {}
    variable Refused {}
    # ejabberd 1: a node it does not have is answered as ejabberd 26.09
    # answers it, the <text/> ahead of the condition.
    method ejabberd {on} { set Ejabberd $on }
    variable Ejabberd 0
    variable Removals {}
    # mongoose 1: the server behaves as MongooseIM 6.10's mod_pubsub_old
    # does -- a publish with publish-options to a node that exists is
    # refused precondition-not-met whatever its configuration, and a fetch
    # of a node's configuration answers undefined-condition -- and every
    # publish ({jid node itemId withOptions}) and configuration submitted
    # ({jid node {var value ...}}) is kept for assertions.
    method mongoose {on} { set Mongoose $on }
    method publish_log {} { return $PublishLog }
    method configured {} { return $Configured }
    # What $node's configuration form says, {var value ...} (unset: that it
    # is open, and nothing else).
    method form {node fields} { dict set Forms $node $fields }
    variable Forms {}
    variable Mongoose 0
    variable PublishLog {}
    variable Configured {}

    # Answer every IQ the client has written and not yet been answered.
    # Returns how many. $own is the client's bare JID, for IQs with no @to.
    method answer {client own} {
        set n 0
        foreach s [$client written] {
            if {[dict get $s tag] ne "iq"} continue
            set id [xsearch $s -get @id]
            if {$id eq "" || [info exists Answered($id)]} continue
            # A publish held back is answered once the node is let go.
            if {[xsearch $s pubsub publish -get @node] in $Held} continue
            set Answered($id) 1
            if {[xsearch $s pubsub items -get @node] in $Muted} continue
            set to [xsearch $s -get @to]
            set jid [expr {$to eq "" ? $own : [jid bare $to]}]
            set reply [$self Reply $s $jid]
            if {$reply eq ""} continue
            incr n
            $client feed $reply
        }
        return $n
    }

    # Every IQ to a JID at $domain (or to the bare JID $domain names) is
    # answered as ejabberd answers one to a domain that does not answer: a
    # wait-type remote-server-timeout; `unresolved` the same with
    # remote-server-not-found (a domain that does not resolve); `reachable`
    # undoes either.
    method unreachable {domain} { lappend Unreachable $domain }
    method unresolved {domain} { lappend Unresolved $domain }
    method reachable {domain} {
        set Unreachable [lsearch -all -inline -not -exact $Unreachable $domain]
        set Unresolved [lsearch -all -inline -not -exact $Unresolved $domain]
    }
    variable Unreachable {}
    variable Unresolved {}

    method Reply {s jid} {
        set id [xsearch $s -get @id]
        set type_ [xsearch $s -get @type]
        set from [expr {$jid eq "" ? {} : [list -from $jid]}]
        if {$jid ne "" && ![catch {jid domain $jid} dom]} {
            set cond ""
            if {$dom in $Unreachable || [jid bare $jid] in $Unreachable} {
                set cond remote-server-timeout
            } elseif {$dom in $Unresolved || [jid bare $jid] in $Unresolved} {
                set cond remote-server-not-found
            }
            if {$cond ne ""} {
                return [j iq {*}$from -type error -id $id {
                    j error -type [expr {$cond eq "remote-server-timeout" ? "wait" : "cancel"}] {
                        j $cond -ns urn:ietf:params:xml:ns:xmpp-stanzas
                    }
                }]
            }
        }
        set items [lindex [xsearch $s pubsub items] 0]
        set publish [lindex [xsearch $s pubsub publish] 0]
        set configure [lindex [xsearch $s pubsub configure] 0]
        set aff [lindex [xsearch $s pubsub affiliations] 0]
        if {$aff ne ""} {
            set node [xsearch $aff -get @node]
            set cond [dict getdef $RefusedAffiliations [list $node $type_] ""]
            if {$cond eq "" && ![dict exists $Nodes [list $jid $node]]} { set cond item-not-found }
            if {$cond ne ""} {
                return [j iq {*}$from -type error -id $id {
                    j error -type cancel { j $cond -ns urn:ietf:params:xml:ns:xmpp-stanzas }
                }]
            }
            set affs [$self affiliations $jid $node]
            if {$type_ eq "set"} {
                xsearch $aff affiliation -script a {
                    set who [xsearch $a -get @jid]
                    if {[xsearch $a -get @affiliation] eq "none"} {
                        dict unset affs $who
                    } else {
                        dict set affs $who [xsearch $a -get @affiliation]
                    }
                }
                $self affiliate $jid $node $affs
                return [j iq {*}$from -type result -id $id]
            }
            return [j iq {*}$from -type result -id $id {
                j pubsub -ns http://jabber.org/protocol/pubsub#owner {
                    j affiliations -node $node {
                        j affiliation -jid $jid -affiliation owner
                        dict for {who a} $affs { j affiliation -jid $who -affiliation $a }
                    }
                }
            }]
        }
        if {$type_ eq "get" && $items ne ""} {
            set node [xsearch $items -get @node]
            if {[dict exists $FailedRead $node]} {
                set cond [dict get $FailedRead $node]
                return [j iq {*}$from -type error -id $id {
                    j error -type wait { j $cond -ns urn:ietf:params:xml:ns:xmpp-stanzas }
                }]
            }
            if {[dict exists $RefusedRead $node]} {
                set cond [dict get $RefusedRead $node]
                return [j iq {*}$from -type error -id $id {
                    j error -type cancel { j $cond -ns urn:ietf:params:xml:ns:xmpp-stanzas }
                }]
            }
            if {![dict exists $Nodes [list $jid $node]]} {
                set ej $Ejabberd
                return [j iq {*}$from -type error -id $id {
                    j error -type cancel {
                        if {$ej} {
                            j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body "Node not found"
                        }
                        j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas
                    }
                }]
            }
            set want [xsearch $items item -gather @id]
            set out {}
            foreach it [dict get $Nodes [list $jid $node]] {
                if {$want eq "" || [xsearch $it -get @id] in $want} { lappend out $it }
            }
            return [j iq {*}$from -type result -id $id {
                j pubsub -ns http://jabber.org/protocol/pubsub {
                    j items -node $node { foreach it $out { j #as-is $it } }
                }
            }]
        }
        set setNode [lindex [concat [xsearch $s pubsub publish -get @node] \
            [xsearch $s pubsub retract -get @node] [xsearch $s pubsub delete -get @node]] 0]
        if {$type_ eq "set" && [dict exists $Refused $setNode]
                && ([set only [dict getdef $RefusedItem $setNode ""]] eq ""
                    || $only in [xsearch $s pubsub publish item -get @id])} {
            return [j iq {*}$from -type error -id $id {
                j error -type auth {
                    j [dict get $Refused $setNode] -ns urn:ietf:params:xml:ns:xmpp-stanzas
                }
            }]
        }
        set notFound [j iq {*}$from -type error -id $id {
            j error -type cancel {
                j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }]
        set retract [lindex [xsearch $s pubsub retract] 0]
        if {$type_ eq "set" && $retract ne ""} {
            set node [xsearch $retract -get @node]
            set itemId [xsearch $retract item -get @id]
            set items [dict getdef $Nodes [list $jid $node] {}]
            set kept [lmap it $items {
                if {[xsearch $it -get @id] eq $itemId} continue
                set it
            }]
            if {![dict exists $Nodes [list $jid $node]] || [llength $kept] == [llength $items]} {
                return $notFound
            }
            dict set Nodes [list $jid $node] $kept
            lappend Removals [list $jid retract $node $itemId]
            return [j iq {*}$from -type result -id $id]
        }
        set delete [lindex [xsearch $s pubsub delete] 0]
        if {$type_ eq "set" && $delete ne ""} {
            set node [xsearch $delete -get @node]
            if {![dict exists $Nodes [list $jid $node]]} { return $notFound }
            dict unset Nodes [list $jid $node]
            lappend Removals [list $jid delete $node]
            return [j iq {*}$from -type result -id $id]
        }
        # disco#info on a node of an account: there or item-not-found.
        set info [lindex [xsearch $s query -ns http://jabber.org/protocol/disco#info] 0]
        if {$type_ eq "get" && $info ne "" && [xsearch $info -get @node] ne ""} {
            set node [xsearch $info -get @node]
            if {![dict exists $Nodes [list $jid $node]]} { return $notFound }
            return [j iq {*}$from -type result -id $id {
                j query -ns http://jabber.org/protocol/disco#info -node $node {
                    j identity -category pubsub -type leaf
                }
            }]
        }
        # disco#items on a node of an account: its items by name (XEP-0060
        # §5.5); refuse_items answers either kind with an error instead.
        set asked [lindex [xsearch $s query -ns http://jabber.org/protocol/disco#items] 0]
        if {$type_ eq "get" && $asked ne "" && $RefusedItems ne ""} {
            lassign $RefusedItems errType cond
            return [j iq {*}$from -type error -id $id {
                j error -type $errType { j $cond -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }]
        }
        if {$type_ eq "get" && $asked ne "" && [xsearch $asked -get @node] ne ""} {
            set node [xsearch $asked -get @node]
            if {$HiddenItems || ![dict exists $Nodes [list $jid $node]]} { return $notFound }
            return [j iq {*}$from -type result -id $id {
                j query -ns http://jabber.org/protocol/disco#items -node $node {
                    foreach it [dict get $Nodes [list $jid $node]] {
                        j item -jid $jid -name [xsearch $it -get @id]
                    }
                }
            }]
        }
        # disco#items on an account: its nodes.
        if {$type_ eq "get" && [llength [xsearch $s query -ns http://jabber.org/protocol/disco#items]]} {
            return [j iq {*}$from -type result -id $id {
                j query -ns http://jabber.org/protocol/disco#items {
                    foreach key [dict keys $Nodes] {
                        lassign $key owner node
                        if {$owner eq $jid} { j item -jid $jid -node $node }
                    }
                }
            }]
        }
        if {$type_ eq "set" && $publish ne ""} {
            set node [xsearch $publish -get @node]
            set withOptions [llength [xsearch $s pubsub publish-options]]
            set itemId [xsearch $publish item -get @id]
            if {$Mongoose} {
                lappend PublishLog [list $jid $node $itemId $withOptions]
                if {$withOptions && [dict exists $Nodes [list $jid $node]]} {
                    return [j iq {*}$from -type error -id $id {
                        j error -type cancel {
                            j conflict -ns urn:ietf:params:xml:ns:xmpp-stanzas
                            j precondition-not-met -ns http://jabber.org/protocol/pubsub#errors
                        }
                    }]
                }
            }
            set item [lindex [xsearch $publish item] 0]
            set itemId [xsearch $item -get @id]
            $self put $jid $node $itemId [lindex [dict get $item children] 0]
            lappend Publishes [list $jid $node $itemId]
            return [j iq {*}$from -type result -id $id]
        }
        if {$configure ne "" && $Mongoose} {
            if {$type_ eq "get"} {
                return [j iq {*}$from -type error -id $id {
                    j error -type wait {
                        j undefined-condition -ns urn:ietf:params:xml:ns:xmpp-stanzas
                        j text -ns urn:ietf:params:xml:ns:xmpp-stanzas
                    }
                }]
            }
            set fields {}
            foreach f [xsearch $configure x field] {
                set var [xsearch $f -get @var]
                if {$var eq "FORM_TYPE"} continue
                lappend fields $var [xsearch $f value -get body]
            }
            lappend Configured [list $jid [xsearch $configure -get @node] $fields]
            return [j iq {*}$from -type result -id $id]
        }
        if {$configure ne "" && [dict exists $Forms [xsearch $configure -get @node]]} {
            set node [xsearch $configure -get @node]
            return [j iq {*}$from -type result -id $id {
                j pubsub -ns http://jabber.org/protocol/pubsub#owner {
                    j configure -node $node {
                        j x -ns jabber:x:data -type form {
                            foreach {var value} [dict get $Forms $node] {
                                j field -var $var { j value -body $value }
                            }
                        }
                    }
                }
            }]
        }
        if {$configure ne ""} {
            # A node's form, already open.
            return [j iq {*}$from -type result -id $id {
                j pubsub -ns http://jabber.org/protocol/pubsub#owner {
                    j configure -node [xsearch $configure -get @node] {
                        j x -ns jabber:x:data -type form {
                            j field -var pubsub#access_model -type list-single {
                                j value -body open
                            }
                        }
                    }
                }
            }]
        }
        return ""
    }
}

# Another client's device, on the same ratchet (tacky::omemo::ratchet), the way
# such a client would drive it: what its account knows of lists and
# bundles is set by hand (set_device_list, set_bundle), and it encrypts to
# every device of the JIDs named and of its own account but itself,
# starting a session from a bundle where it has none. Its methods answer
# what a test asks of a peer: a bundle to publish, an <encrypted/> to send
# (as a dict, encToNode's), what it reads of one, an empty message, a
# signature. It speaks both profiles through the binding's `-profile v2`
# forms (Contract A of the OMEMO 2 work; omemo_v2_standin.tcl until the
# binding has them), one identity under both: a :2 payload is whatever bytes
# the test hands it -- an SCE envelope (envelope, below) for a message.
tacky::type omemo_test_peer {
    option -jid -readonly yes
    option -device -readonly yes

    variable Store
    # {jid profile} -> devices; {jid device profile} -> bundle
    # (bundleFromNode's dict); {jid device profile} -> session.
    variable Lists {}
    variable Bundles {}
    variable Sessions {}

    constructor args {
        $self configurelist $args
        set Store [tacky::omemo::ratchet store new]
    }
    destructor {
        dict for {k s} $Sessions { catch {tacky::omemo::ratchet session free $s} }
        catch {tacky::omemo::ratchet store free $Store}
    }

    method account_jid {} { return $options(-jid) }
    method device_id {} { return $options(-device) }
    method fingerprint {} { binary encode hex [tacky::omemo::ratchet store identity $Store] }
    method sign {bytes {p legacy}} {
        tacky::omemo::ratchet store sign $Store $bytes {*}[::xmpp::client::omemo::popt $p]
    }
    # The identity key in profile $p's encoding (raw).
    method identity {{p legacy}} {
        tacky::omemo::ratchet store identity $Store {*}[::xmpp::client::omemo::popt $p]
    }

    # The bundle it publishes under profile $p (the keys are the same; 0.3
    # writes them with the 0x05 type byte, :2 as the 32 bytes).
    method bundle {p} {
        set popt [::xmpp::client::omemo::popt $p]
        set t [expr {$p eq "v2" ? "" : "\x05"}]
        set b [tacky::omemo::ratchet store bundle $Store {*}$popt]
        set spk [dict get $b signed_prekey]
        dict create profile $p identity_key $t[tacky::omemo::ratchet store identity $Store {*}$popt] \
            signed_pre_key $t[dict get $spk key] signed_pre_key_id [dict get $spk id] \
            signature [dict get $spk signature] \
            prekeys [lmap k [dict get $b prekeys] { dict create id [dict get $k id] key $t[dict get $k key] }]
    }

    # Its ratchet's records, as tacky-omemo writes them: the store, and its
    # session with $jid/$dev (test_cebimport.tcl turns them into what a
    # Conversations backup holds).
    method store_bytes {} { tacky::omemo::ratchet store to_bytes $Store }
    method session_bytes {jid dev {p legacy}} {
        tacky::omemo::ratchet session to_bytes [dict get $Sessions [list $jid $dev $p]]
    }

    method set_device_list {jid p devices} { dict set Lists [list $jid $p] $devices }
    # $bundle as bundleFromNode makes one; its profile says which it is.
    method set_bundle {jid dev bundle} {
        dict set Bundles [list $jid $dev [dict get $bundle profile]] $bundle
    }
    method forget_session {jid dev {p legacy}} { dict unset Sessions [list $jid $dev $p] }

    method Session {jid dev p} {
        if {[dict exists $Sessions [list $jid $dev $p]]} { return [dict get $Sessions [list $jid $dev $p]] }
        if {![dict exists $Bundles [list $jid $dev $p]]} { error "no $p session with and no bundle of $jid/$dev" }
        set b [dict get $Bundles [list $jid $dev $p]]
        # A pre-key no other test peer has taken from this bundle: two
        # devices drawing the same one at random (1 in 100) made the second
        # one's first message unreadable once the first had used it up.
        set pks [dict get $b prekeys]
        set ident [list [dict get $b identity_key] $p]
        set taken [dict getdef $::omemo_test_peer_taken $ident {}]
        set free [lmap k $pks { if {[dict get $k id] in $taken} continue; set k }]
        if {![llength $free]} { set free $pks }
        set pk [lindex $free [expr {int(rand() * [llength $free])}]]
        # A test that wants that draw (two senders on one pre-key) names
        # the id.
        if {[info exists ::omemo_test_peer_prekey]} {
            foreach k $pks { if {[dict get $k id] == $::omemo_test_peer_prekey} { set pk $k } }
        }
        dict lappend ::omemo_test_peer_taken $ident [dict get $pk id]
        set s [tacky::omemo::ratchet session initiate $Store \
            -identity [::xmpp::client::omemo::raw [dict get $b identity_key]] \
            -signed_prekey [dict create id [dict get $b signed_pre_key_id] \
                key [::xmpp::client::omemo::raw [dict get $b signed_pre_key]] signature [dict get $b signature]] \
            -prekey [dict create id [dict get $pk id] key [::xmpp::client::omemo::raw [dict get $pk key]]] \
            {*}[::xmpp::client::omemo::popt $p]]
        dict set Sessions [list $jid $dev $p] $s
        return $s
    }

    # {status ok enc E}: $plaintext (bytes) for every device of $jids and of
    # its own account under $p. Under :2 $plaintext is the payload as it is
    # sealed, an SCE envelope for a message (envelope).
    method encrypt {p jids plaintext} {
        set sealed [tacky::omemo::ratchet payload seal $plaintext {*}[::xmpp::client::omemo::popt $p]]
        set enc [$self Wrap $p $jids [dict get $sealed key_material]]
        dict create status ok enc [dict replace $enc iv [dict getdef $sealed iv ""] \
            payload [dict get $sealed ciphertext]]
    }

    # The SCE envelope bytes of a message from this peer to $to (Contract
    # B), the body $text and $extra beside it in <content/>.
    method envelope {text to {extra {}}} {
        ::tacky::xmpp::sce::serialize [::tacky::xmpp::sce::wrap \
            [list [j body -ns jabber:client -body $text] {*}$extra] -to $to -from $options(-jid)]
    }

    # {status ok enc E key K iv V}: a JET key transport of a fresh $len-byte
    # key, the file's IV in the header's <iv/>.
    method key_transport_encrypt {p jids len} {
        set key [tacky::crypto::random $len]
        set iv [tacky::crypto::random 12]
        dict create status ok key $key iv $iv enc [dict replace [$self Wrap $p $jids $key] iv $iv]
    }

    # {status ok enc E}: an empty message to one device, over a session
    # started afresh from its bundle (a heal) or the one there is.
    method heal {jid dev {p legacy}} {
        dict unset Sessions [list $jid $dev $p]
        $self heartbeat $jid $dev $p
    }
    method heartbeat {jid dev {p legacy}} {
        set material [expr {$p eq "v2" ? [binary format x32] : ""}]
        dict create status ok enc [dict replace [$self Wrap $p {} $material [list [list $jid $dev]]] \
            iv [expr {$p eq "v2" ? "" : [string repeat \x02 12]}]]
    }

    method Wrap {p jids material {targets ""}} {
        if {$targets eq ""} {
            foreach jid [lsort -unique [concat $jids [list $options(-jid)]]] {
                foreach dev [dict getdef $Lists [list $jid $p] {}] {
                    if {$jid eq $options(-jid) && $dev == $options(-device)} continue
                    lappend targets [list $jid $dev]
                }
            }
        }
        set keys {}
        foreach t $targets {
            lassign $t jid dev
            set w [tacky::omemo::ratchet session encrypt_key [$self Session $jid $dev $p] $Store $material]
            lappend keys [dict create device $dev kex [dict get $w prekey] \
                jid [expr {$p eq "v2" ? $jid : ""}] data [dict get $w bytes]]
        }
        dict create profile $p sender_device $options(-device) keys $keys iv "" payload ""
    }

    # What it reads of an <encrypted/> (encFromNode's dict) from $jid:
    # {status S profile P plaintext T is_key_transport K key M
    #  session_established E}, S ok, not_for_us, no_session, crypto or
    # duplicate. Under :2 the plaintext is the payload's bytes, the
    # envelope (read_envelope parses one).
    method decrypt {jid enc} {
        set p [dict get $enc profile]
        set popt [::xmpp::client::omemo::popt $p]
        set d [dict create status ok profile $p plaintext "" \
            is_key_transport 0 key "" session_established 0]
        set mine ""
        foreach k [dict get $enc keys] {
            if {[dict get $k device] != $options(-device)} continue
            if {$p eq "v2" && [dict get $k jid] ne $options(-jid)} continue
            set mine $k
        }
        if {$mine eq ""} { return [dict set d status not_for_us] }
        set dev [dict get $enc sender_device]
        set key [list $jid $dev $p]
        try {
            if {[dict exists $Sessions $key]} {
                set r [tacky::omemo::ratchet session decrypt_key [dict get $Sessions $key] $Store \
                    [dict get $mine data] [dict get $mine kex]]
            } elseif {[dict get $mine kex]} {
                set r [tacky::omemo::ratchet session accept $Store [dict get $mine data] {*}$popt]
                dict set Sessions $key [dict get $r session]
                dict set d session_established 1
            } else {
                return [dict set d status no_session]
            }
        } trap {TACKY tacky::omemo} {err opts} {
            return [dict set d status [dict get {CRYPTO crypto STATE duplicate ENCODING crypto GAP crypto PREKEY crypto} \
                [lindex [dict get $opts -errorcode] 3]]]
        }
        if {[dict get $r used_prekey]} { tacky::omemo::ratchet store refill_prekeys $Store }
        if {[dict get $mine kex]} { dict set d session_established 1 }
        set material [dict get $r key_material]
        if {[dict get $enc payload] eq ""} {
            return [dict replace $d is_key_transport 1 key $material]
        }
        dict set d plaintext [tacky::omemo::ratchet payload open $material [dict get $enc iv] \
            [dict get $enc payload] {*}$popt]
        return $d
    }

    # The body text of an envelope this peer read from $from (decrypt's
    # plaintext under :2), and the rest of its content: {body nodes}.
    method read_envelope {bytes from} {
        set env [::tacky::xmpp::sce::unwrap $bytes -from $from -to $options(-jid)]
        set body ""
        set rest {}
        foreach c [dict get $env content] {
            if {[dict get $c tag] eq "body"} { set body [dict get $c body]; continue }
            lappend rest $c
        }
        list $body $rest
    }
}

# A peer device: `omemo_peer romeo@montague.lit 4242`.
# The pre-key ids test peers took, by bundle (its identity key and profile).
set ::omemo_test_peer_taken [dict create]
proc omemo_peer {jid dev} { omemo_test_peer %AUTO% -jid $jid -device $dev }
