# Test harness for taco_omemo: a stand-in client and a stand-in server.
#
# taco_omemo talks to its client through a small surface -- store, account_id,
# bus, iq, pubsub, caps, emit, write, message, setting, cget -jid -- and this
# file provides exactly that, with the real `iq`, `taco_client_bus`,
# `taco_store` and `taco_setting` underneath. It was written because taco_client
# could not be constructed under Tcl 9 at all until Phase 3 removed its sqlite
# handle (ROBOTS.md §7.4).
#
# It stays now that it can (ROBOTS.md §10.25). test_omemo.tcl asserts on one
# stanza or one event at a time and a whole client underneath would only get in
# the way. What a stand-in cannot vouch for -- that taco_client installs the
# module, that the client's own dispatch routes an <encrypted/> message to it,
# that a PEP event arrives through the real pubsub module, that a decrypted body
# reaches the message store -- is test_omemo_client.tcl's job, against the real
# thing. Note in particular that the `feed` below is two cases written from the
# same reading of the code it drives, so its agreeing with that code proves
# nothing; that is exactly the seam the other suite covers.
#
# The server side is a dict of PEP nodes. `answer` walks the IQs the client
# wrote and replies the way a PEP service would: items for a node it has,
# item-not-found for one it does not, an ack for a publish (which it records
# and stores, so a later fetch sees it).
package provide tacky::omemoharness 0.1

package require snit
package require taco
package require tackyomemo
package require tcltest

# OMEMO 2 is behind a switch (omemo.tcl V2_ENABLED, off on master since
# 2026-10-01): a test of :2 behaviour runs under `omemoV2` and is skipped
# while the switch is off, one of what legacy-only does instead under
# `omemoLegacyOnly`, so flipping the switch flips which of the two run.
::tcltest::testConstraint omemoV2 [expr {!!$::taco::omemo::V2_ENABLED}]
::tcltest::testConstraint omemoLegacyOnly [expr {!$::taco::omemo::V2_ENABLED}]

snit::type omemo_test_client {
    option -jid -default ""
    # What the client calls itself (taco's -client-name): the default device label.
    option -client-name -default ""

    component iq -public iq
    component bus -public bus
    component setting -public setting
    component omemo -public omemo

    variable Store ""
    variable AccountId ""
    variable Written {}
    variable Emitted {}
    variable Delivered {}
    variable Features {}
    variable PubsubHandlers

    # -store shares a store between two clients (a "restart").
    option -store -default "" -readonly yes

    constructor args {
        $self configurelist $args
        array set PubsubHandlers {}
        if {$options(-store) ne ""} {
            set Store $options(-store)
        } else {
            set Store [taco_store $self.store]
        }
        set AccountId [$Store account_id [jid bare $options(-jid)]]
        install bus using taco_client_bus $self.bus
        install iq using iq $self.iq -send-command [mymethod write] \
            -own-jid-command [mymethod cget -jid]
        install setting using taco_setting $self.setting \
            -store $Store -account $AccountId -taco $self
        install omemo using taco_omemo $self.omemo -client $self
    }

    destructor {
        catch {$self.omemo destroy}
        catch {$self.setting destroy}
        catch {$self.iq destroy}
        catch {$self.bus destroy}
        if {[info commands $self.store] ne ""} { catch {$self.store destroy} }
    }

    # ---- what taco_client offers a module ----
    method store {} { return $Store }
    method account_id {} { return $AccountId }
    method write {stanza} { lappend Written $stanza }
    method emit {module event args} {
        $bus publish ${module}:${event} {*}$args
        lappend Emitted [list $module $event {*}$args]
    }
    method pubsub {cmd node args} {
        switch -- $cmd {
            handler   { set PubsubHandlers($node) [lindex $args end] }
            unhandler { unset -nocomplain PubsubHandlers($node) }
        }
    }
    method caps {cmd feat} { lappend Features $feat }
    method message {cmd stanza} { lappend Delivered $stanza }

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

    method ready {} { $iq live 1; $bus publish <Ready> }
    method disconnect {} { $iq live 0; $bus publish <Disconnect> }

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
snit::type omemo_fake_server {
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
    variable Held {}
    # Every set on $node (a publish, a retract, a delete) is answered with
    # the error $condition; and the owner deletes and retractions done, in
    # order: {jid delete node} or {jid retract node itemId}.
    method refuse {node condition} { dict set Refused $node $condition }
    method removals {} { return $Removals }
    variable Refused {}
    variable Removals {}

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

    method Reply {s jid} {
        set id [xsearch $s -get @id]
        set type_ [xsearch $s -get @type]
        set from [expr {$jid eq "" ? {} : [list -from $jid]}]
        set items [lindex [xsearch $s pubsub items] 0]
        set publish [lindex [xsearch $s pubsub publish] 0]
        set configure [lindex [xsearch $s pubsub configure] 0]
        if {$type_ eq "get" && $items ne ""} {
            set node [xsearch $items -get @node]
            if {![dict exists $Nodes [list $jid $node]]} {
                return [j iq {*}$from -type error -id $id {
                    j error -type cancel {
                        j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas
                    }
                }]
            }
            set want [xsearch $items item -get @id]
            set out {}
            foreach it [dict get $Nodes [list $jid $node]] {
                if {$want eq "" || [xsearch $it -get @id] eq $want} { lappend out $it }
            }
            return [j iq {*}$from -type result -id $id {
                j pubsub -ns http://jabber.org/protocol/pubsub {
                    j items -node $node { foreach it $out { j #as-is $it } }
                }
            }]
        }
        set setNode [lindex [concat [xsearch $s pubsub publish -get @node] \
            [xsearch $s pubsub retract -get @node] [xsearch $s pubsub delete -get @node]] 0]
        if {$type_ eq "set" && [dict exists $Refused $setNode]} {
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
            set item [lindex [xsearch $publish item] 0]
            set itemId [xsearch $item -get @id]
            $self put $jid $node $itemId [lindex [dict get $item children] 0]
            lappend Publishes [list $jid $node $itemId]
            return [j iq {*}$from -type result -id $id]
        }
        if {$configure ne ""} {
            # A node already open: MakeNodeOpen has nothing to do.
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
