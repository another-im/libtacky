# Tests for tacky_bookmarks: the room actions that go through the bookmark
# (nick, leave, force_join) and the failures of a publish or retract.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set bookmarks_common [tacky_env -mock conn -own-pep 1 -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
}]

proc bma_insert {jid args} {
    array set opts {name "" autojoin 0 nick "" password ""}
    array set opts $args
    c bookmarks Put [dict create jid $jid name $opts(name) autojoin $opts(autojoin) \
        nick $opts(nick) password $opts(password) extensions_xml ""]
}

proc bma_row {jid} { c bookmarks Row $jid }

# Every stanza written since the last `c.conn clear`, by tag.
proc bma_written {tag} {
    lmap s [c.conn get_written] {
        if {[dict get $s tag] ne $tag} continue
        set s
    }
}

# Answer the last written iq (sent to our own server) with $type.
proc bma_answer {type script} {
    set req [lindex [bma_written iq] end]
    c.conn feed [uplevel 1 [list j iq -type $type -id [xsearch $req -get @id] $script]]
}

test bookmarks-nick-updates-row-and-room {nick stores the new nick, republishes it and changes it in the room} \
    {*}$bookmarks_common \
    -body {
        bma_insert room@muc.example.com name Room nick old autojoin 1
        c.conn clear
        c bookmarks nick -jid Room@muc.example.com/whatever -nick new
        set iq [lindex [bma_written iq] end]
        set pres [lindex [bma_written presence] end]
        list [dict get [bma_row room@muc.example.com] nick] \
             [xsearch $iq pubsub publish item conference nick -get body] \
             [xsearch $pres -get @to]
    } -result {new new room@muc.example.com/new}

test bookmarks-leave-clears-autojoin {leave turns autojoin off in the bookmark and leaves the room} \
    {*}$bookmarks_common \
    -body {
        bma_insert room@muc.example.com name Room nick me autojoin 1
        c muc join -jid room@muc.example.com -nick me
        c.conn feed [j presence -from room@muc.example.com/me {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role participant -affiliation member
                j status -code 110
            }
        }]
        c.conn clear
        c bookmarks leave -jid room@muc.example.com?join
        set iq [lindex [bma_written iq] end]
        set pres [lindex [bma_written presence] end]
        list [dict get [bma_row room@muc.example.com] autojoin] \
             [xsearch $iq pubsub publish item conference -get @autojoin] \
             [xsearch $pres -get @to] [xsearch $pres -get @type]
    } -result {0 false room@muc.example.com/me unavailable}

test bookmarks-forcejoin-uses-stored-nick-and-password {force_join joins with the bookmark's nick and password} \
    {*}$bookmarks_common \
    -body {
        bma_insert room@muc.example.com nick stored password pw autojoin 0
        c.conn clear
        c bookmarks force_join -jid room@muc.example.com
        set p [lindex [bma_written presence] end]
        list [xsearch $p -get @to] \
             [xsearch $p x -ns http://jabber.org/protocol/muc password -get body] \
             [dict get [bma_row room@muc.example.com] autojoin] \
             [llength [lmap iq [bma_written iq] {
                 if {[xsearch $iq pubsub] eq ""} continue
                 set iq
             }]]
    } -result {room@muc.example.com/stored pw 0 0}

test bookmarks-forcejoin-unknown-room-default-nick {force_join on a room with no bookmark joins with the default nick and no password} \
    {*}$bookmarks_common \
    -body {
        c.conn clear
        c bookmarks force_join -jid other@muc.example.com
        set p [lindex [bma_written presence] end]
        list [xsearch $p -get @to] \
             [llength [xsearch $p x -ns http://jabber.org/protocol/muc password]] \
             [bma_row other@muc.example.com]
    } -result {other@muc.example.com/user 0 {}}

test bookmarks-publish-error-raises {a refused bookmark publish raises with the room and the condition} \
    {*}$bookmarks_common \
    -body {
        c.conn clear
        c bookmarks item -jid room@muc.example.com -name Room -autojoin 1
        list [catch {bma_answer error {
            j error -type cancel {
                j not-allowed -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }} msg] $msg
    } -result {1 {Could not save bookmark for room@muc.example.com: not-allowed}}

test bookmarks-a-refusal-without-onerror-is-a-method-error \
    {with a -command and no -onerror, a refused publish is an error <MethodError> naming the method, as a refused request is, not a raise} \
    {*}$bookmarks_common \
    -body {
        c.conn clear
        set ::got NONE
        set me [method_errors {
            c bookmarks item -jid room@muc.example.com -name Room -command {apply {{r} { set ::got $r }}}
            set raised [catch {bma_answer error {
                j error -type cancel { j not-allowed -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }}]
            c bookmarks request -command {apply {{r} { set ::got $r }}}
            bma_answer error { j error -type cancel { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas } }
        }]
        list $::got $raised [lmap e $me { list [dict get $e -module] [dict get $e -method] [dict get $e -message] }]
    } -result {NONE 0 {{bookmarks item {Could not save bookmark for room@muc.example.com: not-allowed}} {bookmarks request {Could not fetch bookmarks: forbidden}}}}

test bookmarks-publish-result-is-quiet {an accepted bookmark publish raises nothing} \
    {*}$bookmarks_common \
    -body {
        c.conn clear
        c bookmarks item -jid room@muc.example.com -name Room
        bma_answer result {}
    } -result {}

test bookmarks-retract-error-raises {a refused retract raises, so the lost removal is not silent} \
    {*}$bookmarks_common \
    -body {
        bma_insert room@muc.example.com name Room
        c.conn clear
        c bookmarks remove -jid room@muc.example.com
        list [catch {bma_answer error {
            j error -type auth {
                j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }} msg] $msg
    } -result {1 {Could not remove bookmark for room@muc.example.com: forbidden}}

test bookmarks-retract-error-without-condition {an error reply with no condition element reads unknown} \
    {*}$bookmarks_common \
    -body {
        bma_insert room@muc.example.com name Room
        c.conn clear
        c bookmarks remove -jid room@muc.example.com
        list [catch {bma_answer error {}} msg] $msg
    } -result {1 {Could not remove bookmark for room@muc.example.com: unknown}}

# A retract the server answers item-not-found has what it asked: the item
# is not there (a publish chain cut short by the remove never put it on the
# server, Openfire's case, or another device removed it first).
test bookmarks-retract-of-no-item-is-done {a retract answered item-not-found is the removal done: the caller hears "", nothing raised} \
    {*}$bookmarks_common \
    -body {
        bma_insert room@muc.example.com name Room
        c.conn clear
        set ::got NONE
        c bookmarks remove -jid room@muc.example.com \
            -command {apply {{args} { set ::got [list ok {*}$args] }}} \
            -onerror {apply {{msg} { set ::got [list error $msg] }}}
        bma_answer error {
            j error -type cancel {
                j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }
        list $::got [llength [c bookmarks get]]
    } -result {{ok {}} 0}

test bookmarks-retract-result-is-quiet {an accepted retract raises nothing} \
    {*}$bookmarks_common \
    -body {
        bma_insert room@muc.example.com name Room
        c.conn clear
        c bookmarks remove -jid room@muc.example.com
        bma_answer result {}
    } -result {}

# -- set_nick_all: one publish per bookmark, as item makes it -----------------

test bookmarks-setnickall-publishes-each-bookmark-alone {every bookmark is republished in its own publish, one item each, with the whitelist publish-options} \
    {*}$bookmarks_common \
    -body {
        bma_insert a@muc.example.com nick old
        bma_insert b@muc.example.com nick old
        c.conn clear
        c bookmarks set_nick_all -nick new
        lmap iq [bma_written iq] {
            list [llength [xsearch $iq pubsub publish item]] \
                 [xsearch $iq pubsub publish item -get @id] \
                 [xsearch $iq pubsub publish item conference nick -get body] \
                 [xsearch $iq pubsub publish-options x field @var pubsub#access_model value -get body]
        }
    } -result {{1 a@muc.example.com new whitelist} {1 b@muc.example.com new whitelist}}

test bookmarks-setnickall-without-bookmarks-publishes-nothing {with no bookmarks there is nothing to republish, and no itemless publish goes out} \
    {*}$bookmarks_common \
    -body {
        c.conn clear
        c bookmarks set_nick_all -nick new
        bma_written iq
    } -result {}

test bookmarks-setnickall-refusal-raises {a refused republish of the nick is not silent} \
    {*}$bookmarks_common \
    -body {
        bma_insert room@muc.example.com nick old
        c.conn clear
        c bookmarks set_nick_all -nick new
        list [catch {bma_answer error {
            j error -type cancel { j not-allowed -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }} msg] $msg
    } -result {1 {Could not save bookmark for room@muc.example.com: not-allowed}}

test bookmarks-item-answers-its-caller {item, a request on the wire, answers -command when the server takes the publish and -onerror when it refuses} \
    {*}$bookmarks_common \
    -body {
        set ::bma_got {}
        c.conn clear
        c bookmarks item -jid a@muc.example.com -name A \
            -command {apply {{r} { lappend ::bma_got ok }}} \
            -onerror {apply {{m} { lappend ::bma_got [list err $m] }}}
        bma_answer result {}
        c bookmarks item -jid b@muc.example.com -name B \
            -command {apply {{r} { lappend ::bma_got ok }}} \
            -onerror {apply {{m} { lappend ::bma_got [list err $m] }}}
        bma_answer error { j error -type cancel { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas } }
        set ::bma_got
    } -result {ok {err {Could not save bookmark for b@muc.example.com: forbidden}}}

# -- another device's changes (XEP-0402 events on our own node) ---------------

proc bma_joined {jid nick} {
    c muc join -jid $jid -nick $nick
    c.conn feed [j presence -from $jid/$nick {
        j x -ns http://jabber.org/protocol/muc#user {
            j item -role participant -affiliation member
            j status -code 110
        }
    }]
}

proc bma_event {script} {
    c.conn feed [j message -from user@test.example.com {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node urn:xmpp:bookmarks:1 $script
        }
    }]
}

proc bma_item {jid autojoin} {
    return [list j item -id $jid [list j conference -ns urn:xmpp:bookmarks:1 \
        -autojoin $autojoin [list j nick -body me]]]
}

test bookmarks-event-turning-autojoin-off-leaves-the-room \
    {an update from another device that turns autojoin off leaves the room we are in} \
    {*}$bookmarks_common \
    -body {
        c configure -jid user@test.example.com/res
        bma_insert room@muc.example.com nick me autojoin 1
        bma_joined room@muc.example.com me
        c.conn clear
        bma_event [bma_item room@muc.example.com false]
        set pres [lindex [bma_written presence] end]
        list [dict get [bma_row room@muc.example.com] autojoin] \
             [xsearch $pres -get @to] [xsearch $pres -get @type]
    } -result {0 room@muc.example.com/me unavailable}

test bookmarks-event-turning-autojoin-on-joins-the-room \
    {an update from another device that turns autojoin on joins the room} \
    {*}$bookmarks_common \
    -body {
        c configure -jid user@test.example.com/res
        bma_insert room@muc.example.com nick me autojoin 0
        c.conn clear
        bma_event [bma_item room@muc.example.com true]
        muc_room_there room@muc.example.com
        set pres [lindex [bma_written presence] end]
        list [xsearch $pres -get @to] [expr {[xsearch $pres x -ns http://jabber.org/protocol/muc] ne ""}]
    } -result {room@muc.example.com/me 1}

test bookmarks-own-autojoin-echo-changes-nothing \
    {the echo of our own `leave` (autojoin already off in the row) neither joins nor leaves} \
    {*}$bookmarks_common \
    -body {
        c configure -jid user@test.example.com/res
        bma_insert room@muc.example.com nick me autojoin 0
        c.conn clear
        bma_event [bma_item room@muc.example.com false]
        llength [bma_written presence]
    } -result 0

test bookmarks-retract-from-another-device-leaves-the-room \
    {a retraction of a bookmark we hold leaves its room; the echo of our own remove -leave 0 does not} \
    {*}$bookmarks_common \
    -body {
        c configure -jid user@test.example.com/res
        bma_insert a@muc.example.com nick me autojoin 1
        bma_insert b@muc.example.com nick me autojoin 1
        bma_joined a@muc.example.com me
        bma_joined b@muc.example.com me
        c bookmarks remove -jid b@muc.example.com -leave 0
        c.conn clear
        bma_event { j retract -id a@muc.example.com; j retract -id b@muc.example.com }
        list [lmap p [bma_written presence] { xsearch $p -get @to }] \
            [c muc is_joined -jid b@muc.example.com] [bma_row a@muc.example.com]
    } -result {a@muc.example.com/me 1 {}}

test bookmarks-purge-drops-every-bookmark-and-leaves-their-rooms \
    {a purge (or delete) of the bookmarks node drops every row and leaves the rooms they kept} \
    {*}$bookmarks_common \
    -body {
        c configure -jid user@test.example.com/res
        set ::actions {}
        tacky listen bookmarks <Changed> {apply {{ev} { lappend ::actions [dict get $ev -action] }}}
        bma_insert a@muc.example.com nick me autojoin 1
        bma_insert b@muc.example.com nick me autojoin 0
        bma_joined a@muc.example.com me
        c.conn clear
        c.conn feed [j message -from user@test.example.com {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j purge -node urn:xmpp:bookmarks:1
            }
        }]
        set purged [list [llength [c bookmarks Rows]] \
            [lmap p [bma_written presence] { xsearch $p -get @to }] $::actions]
        bma_insert c@muc.example.com nick me
        c.conn feed [j message -from user@test.example.com {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j delete -node urn:xmpp:bookmarks:1
            }
        }]
        list $purged [llength [c bookmarks Rows]]
    } -result {{0 a@muc.example.com/me clear} 0}

test bookmarks-purge-from-another-account-is-dropped \
    {a purge of the bookmarks node from anyone but us changes nothing} \
    {*}$bookmarks_common \
    -body {
        c configure -jid user@test.example.com/res
        bma_insert a@muc.example.com nick me
        c.conn feed [j message -from mallory@example.com {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j purge -node urn:xmpp:bookmarks:1
            }
        }]
        llength [c bookmarks Rows]
    } -result 1

test bookmarks-compat-reads-the-accounts-feature \
    {compat answers whether the account announces urn:xmpp:bookmarks:1#compat} \
    {*}$bookmarks_common \
    -body {
        c configure -jid user@test.example.com/res
        # Our own disco#info not answered yet on this stream.
        c pubsub OnDisconnect
        set before [c bookmarks compat]
        c pubsub OnOwnInfo [j iq -type result {
            j query -ns http://jabber.org/protocol/disco#info {
                j identity -category pubsub -type pep
                j feature -var urn:xmpp:bookmarks:1#compat
            }
        }]
        list $before [c bookmarks compat]
    } -result {unknown supported}

test bookmarks-publish-precondition-configures-the-node-privately \
    {a publish refused with precondition-not-met is not retried bare: the node's configuration is asked for} \
    {*}$bookmarks_common \
    -body {
        c configure -jid user@test.example.com/res
        c bookmarks item -jid room@muc.example.com -name Room -onerror {apply {{m} {}}}
        bma_answer error {
            j error -type cancel {
                j conflict -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j precondition-not-met -ns http://jabber.org/protocol/pubsub#errors
            }
        }
        set iq [lindex [bma_written iq] end]
        list [xsearch $iq -get @type] [xsearch $iq pubsub -get ns] \
            [xsearch $iq pubsub configure -get @node]
    } -result {get http://jabber.org/protocol/pubsub#owner urn:xmpp:bookmarks:1}

# -- Another device's nick change through the bookmark -------------------------

# In room@muc.example.com as $nick (our self-presence fed back).
proc bma_joined {nick} {
    c muc join -jid room@muc.example.com -nick $nick
    c.conn feed [j presence -from room@muc.example.com/$nick {
        j x -ns http://jabber.org/protocol/muc#user {
            j item -role participant -affiliation member
            j status -code 110
        }
    }]
}

# Our own bookmarks node's event for the room: nick $nick, name $name.
proc bma_event {nick {name Room} {autojoin true}} {
    c.conn feed [j message -from user@test.example.com {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node urn:xmpp:bookmarks:1 {
                j item -id room@muc.example.com {
                    j conference -ns urn:xmpp:bookmarks:1 -autojoin $autojoin -name $name {
                        j nick -body $nick
                    }
                }
            }
        }
    }]
}

# The `to` of every presence written since the last clear.
proc bma_presence_to {} {
    lmap p [bma_written presence] { xsearch $p -get @to }
}

test bookmarks-nick-from-another-device-renames-us-in-the-room \
    {a bookmark event from another device of ours with a new nick, in the room under the old one: we take the new nick there} \
    {*}$bookmarks_common \
    -body {
        c configure -jid user@test.example.com/res
        bma_insert room@muc.example.com name Room nick old autojoin 1
        bma_joined old
        c.conn clear
        bma_event new
        list [bma_presence_to] [dict get [bma_row room@muc.example.com] nick]
    } -result {room@muc.example.com/new new}

test bookmarks-nick-our-own-echo-renames-nothing \
    {the event of our own nick change (the row says it already) sends no second presence} \
    {*}$bookmarks_common \
    -body {
        c configure -jid user@test.example.com/res
        bma_insert room@muc.example.com name Room nick old autojoin 1
        bma_joined old
        c bookmarks nick -jid room@muc.example.com -nick new
        c.conn clear
        bma_event new
        bma_presence_to
    } -result {}

test bookmarks-nick-unchanged-leaves-a-service-given-nick \
    {an event that changes the bookmark but not its nick leaves the nick the service gave us alone} \
    {*}$bookmarks_common \
    -body {
        c configure -jid user@test.example.com/res
        bma_insert room@muc.example.com name Room nick me autojoin 1
        bma_joined me-given
        c.conn clear
        bma_event me "Renamed room"
        bma_presence_to
    } -result {}

test bookmarks-nick-from-another-device-outside-the-room-joins-under-it-later \
    {a new nick for a room we are not in sends nothing now, and the room is joined under it} \
    {*}$bookmarks_common \
    -body {
        c configure -jid user@test.example.com/res
        bma_insert room@muc.example.com name Room nick old autojoin 0
        c.conn clear
        bma_event new Room false
        set now [bma_presence_to]
        c bookmarks force_join -jid room@muc.example.com
        list $now [bma_presence_to]
    } -result {{} room@muc.example.com/new}

test bookmarks-nick-changed-while-away-renames-us-at-the-fetch \
    {the session's fetch finds a nick another device set while we did not hear its event: in the room under the old one, we take it} \
    {*}$bookmarks_common \
    -body {
        c configure -jid user@test.example.com/res
        bma_insert room@muc.example.com name Room nick old autojoin 1
        bma_joined old
        c bookmarks request
        set req [lindex [bma_written iq] end]
        c.conn clear
        c.conn feed [j iq -type result -id [xsearch $req -get @id] {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:bookmarks:1 {
                    j item -id room@muc.example.com {
                        j conference -ns urn:xmpp:bookmarks:1 -autojoin true -name Room {
                            j nick -body new
                        }
                    }
                }
            }
        }]
        bma_presence_to
    } -result {room@muc.example.com/new}

# -- A write cut off before the server answered it ---------------------------

# The account on PEP with publish-options, as its disco#info says.
proc bma_on_pep {} {
    c configure -jid user@test.example.com/res
    c pubsub OnOwnInfo [j iq -type result {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category pubsub -type pep
            j feature -var http://jabber.org/protocol/pubsub#publish-options
        }
    }]
}

# The last written iq whose <pubsub/> holds a $child (publish, retract,
# items, configure) of the bookmarks node.
proc bma_pubsub_iq {child} {
    set found ""
    foreach iq [bma_written iq] {
        if {[xsearch $iq pubsub $child -get @node] eq "urn:xmpp:bookmarks:1"} { set found $iq }
    }
    return $found
}

# Answer the bookmarks fetch of the stream with a list of $rooms.
proc bma_fetch_answer {rooms} {
    set req [bma_pubsub_iq items]
    c.conn feed [j iq -type result -id [xsearch $req -get @id] {
        j pubsub -ns http://jabber.org/protocol/pubsub {
            j items -node urn:xmpp:bookmarks:1 {
                foreach r $rooms {
                    j item -id $r {
                        j conference -ns urn:xmpp:bookmarks:1 -autojoin false -name Other
                    }
                }
            }
        }
    }]
}

# A new stream: the old one gone, the next ready.
proc bma_new_stream {} {
    c bus publish <Disconnect>
    c.conn clear
    c bus publish <Ready>
    # Our own disco#info answered on the new stream: a private publish
    # waits for it (pubsub publishPrivate).
    bma_on_pep
}

test bookmarks-publish-cut-mid-chain-is-sent-again-and-kept \
    {a publish cut off after the server refused its publish-options and gave the node's form (MongooseIM's chain) goes again on the next stream once our disco#info says publish-options (after its fetch), and the fetch does not drop the room} \
    {*}$bookmarks_common \
    -body {
        bma_on_pep
        c.conn clear
        c bookmarks item -jid room@muc.example.com -name Room -onerror {apply {{m} {}}}
        bma_answer error {
            j error -type cancel {
                j conflict -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j precondition-not-met -ns http://jabber.org/protocol/pubsub#errors
            }
        }
        bma_answer error {
            j error -type cancel {
                j undefined-condition -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }
        # Step 3, the node's configuration, is on the wire: the stream goes.
        set step3 [xsearch [bma_pubsub_iq configure] -get @type]
        bma_new_stream
        set sent [lmap iq [bma_written iq] {
            if {[xsearch $iq pubsub publish -get @node] eq "urn:xmpp:bookmarks:1"} {
                list publish [xsearch $iq pubsub publish item -get @id]
            } elseif {[xsearch $iq pubsub items -get @node] eq "urn:xmpp:bookmarks:1"} {
                list fetch
            } else continue
        }]
        bma_fetch_answer {other@muc.example.com}
        list $step3 $sent [lmap r [c bookmarks Rows] { dict get $r jid }]
    } -result {set {fetch {publish room@muc.example.com}} {other@muc.example.com room@muc.example.com}}

test bookmarks-pending-write-is-kept-in-the-store \
    {the unanswered write is noted in the store, so a restart has it, and the server's answer settles it} \
    {*}$bookmarks_common \
    -body {
        bma_on_pep
        c.conn clear
        c bookmarks item -jid room@muc.example.com -name Room
        set noted [dict keys [[c bookmarks S] module_get_text [c account_id] bookmarks pending]]
        bma_answer result {}
        list $noted [[c bookmarks S] module_get_text [c account_id] bookmarks pending]
    } -result {room@muc.example.com {}}

test bookmarks-retract-cut-off-keeps-the-room-gone \
    {a remove the server never answered is sent again on the next stream, and the fetch still naming the room does not bring it back} \
    {*}$bookmarks_common \
    -body {
        bma_on_pep
        bma_insert room@muc.example.com name Room
        c.conn clear
        c bookmarks remove -jid room@muc.example.com -leave 0
        bma_new_stream
        set again [xsearch [bma_pubsub_iq retract] pubsub retract item -get @id]
        bma_fetch_answer {room@muc.example.com}
        list $again [llength [c bookmarks Rows]]
    } -result {room@muc.example.com 0}

test bookmarks-answered-write-leaves-the-fetch-the-truth \
    {once the server answered a write, the next fetch is the list: a room the server no longer has goes} \
    {*}$bookmarks_common \
    -body {
        bma_on_pep
        c.conn clear
        c bookmarks item -jid room@muc.example.com -name Room
        bma_answer result {}
        bma_new_stream
        set again [bma_pubsub_iq publish]
        bma_fetch_answer {}
        list $again [llength [c bookmarks Rows]]
    } -result {{} 0}

test bookmarks-write-timed-out-stays-pending \
    {a write the iq gave up on (a wait error, the request's timeout) stays noted for the next stream} \
    {*}$bookmarks_common \
    -body {
        bma_on_pep
        c.conn clear
        c bookmarks item -jid room@muc.example.com -name Room -onerror {apply {{m} {}}}
        bma_answer error {
            j error -type wait {
                j remote-server-timeout -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }
        dict keys [[c bookmarks S] module_get_text [c account_id] bookmarks pending]
    } -result {room@muc.example.com}

test bookmarks-write-given-up-on-by-the-client-stays-pending \
    {a write our own iq layer gave up on (the account disabled: iq failAll) stays noted for the next stream} \
    {*}$bookmarks_common \
    -body {
        bma_on_pep
        c.conn clear
        c bookmarks item -jid room@muc.example.com -name Room -onerror {apply {{m} {}}}
        c iq failAll "account closed"
        dict keys [[c bookmarks S] module_get_text [c account_id] bookmarks pending]
    } -result {room@muc.example.com}

# -- A room whose join is in flight (the Tcl review's Lows, 2026-11-07) -------

# Join presences written to $room/$nick since the last clear.
proc bma_join_presences {room nick} {
    set n 0
    foreach st [bma_written presence] {
        if {[xsearch $st -get @to] eq "$room/$nick" && [xsearch $st -get @type] eq ""
                && [xsearch $st x -ns http://jabber.org/protocol/muc] ne ""} {
            incr n
        }
    }
    return $n
}

test bookmarks-autojoin-skips-a-room-still-joining \
    {an autojoin room whose join is in flight (a fresh stream's rejoin after <Left>) is not joined a second time by the bookmark fetch} \
    {*}$bookmarks_common \
    -body {
        c configure -jid user@test.example.com/res
        bma_insert room@muc.example.com nick me autojoin 1
        c.conn clear
        c bookmarks AutojoinOne room@muc.example.com
        c bookmarks AutojoinAll
        muc_room_there room@muc.example.com
        bma_join_presences room@muc.example.com me
    } -result 1

test bookmarks-remove-leaves-a-room-still-joining \
    {a bookmark removed while its room's join is in flight leaves the room: the join does not complete into a room the user left} \
    {*}$bookmarks_common \
    -body {
        c configure -jid user@test.example.com/res
        bma_insert room@muc.example.com nick me autojoin 1
        c muc join -jid room@muc.example.com -nick me -onerror {apply {{m} {}}}
        c.conn clear
        c bookmarks remove -jid room@muc.example.com
        set pres [lindex [bma_written presence] end]
        list [xsearch $pres -get @to] [xsearch $pres -get @type]
    } -result {room@muc.example.com/me unavailable}

test bookmarks-autojoin-off-leaves-a-room-still-joining \
    {another device turning autojoin off while the room's join is in flight leaves the room} \
    {*}$bookmarks_common \
    -body {
        c configure -jid user@test.example.com/res
        bma_insert room@muc.example.com nick me autojoin 1
        c muc join -jid room@muc.example.com -nick me -onerror {apply {{m} {}}}
        c.conn clear
        bma_event me Room false
        set pres [lindex [bma_written presence] end]
        list [xsearch $pres -get @to] [xsearch $pres -get @type]
    } -result {room@muc.example.com/me unavailable}
# -- One write of a room on the wire at a time --------------------------------

# The bookmarks node's publishes, retracts and configurations written so
# far, in order (a publish by its item's name).
proc bma_order {} {
    lmap iq [bma_written iq] {
        if {[xsearch $iq pubsub publish -get @node] eq "urn:xmpp:bookmarks:1"} {
            list publish [xsearch $iq pubsub publish item conference -get @name]
        } elseif {[xsearch $iq pubsub retract -get @node] eq "urn:xmpp:bookmarks:1"} {
            list retract
        } elseif {[xsearch $iq pubsub configure -get @node] eq "urn:xmpp:bookmarks:1"} {
            list configure [xsearch $iq -get @type]
        } else continue
    }
}

# Answer $iq (a written request) with $type.
proc bma_answer_iq {iq type script} {
    c.conn feed [uplevel 1 [list j iq -type $type -id [xsearch $iq -get @id] $script]]
}

# MongooseIM's refusal of publish-options on a node that exists.
set bma_precondition {
    j error -type cancel {
        j conflict -ns urn:ietf:params:xml:ns:xmpp-stanzas
        j precondition-not-met -ns http://jabber.org/protocol/pubsub#errors
    }
}

# -- A remove while the room's publish is still on its way -------------------

test bookmarks-remove-waits-for-the-publish-chain-of-the-room \
    {a remove of a room whose publish chain (MongooseIM's refused options, form, configure, publish again) is still under way goes out only once the chain has its answer, so the chain's last publish cannot put the item back after the retract} \
    {*}$bookmarks_common \
    -body {
        bma_on_pep
        c.conn clear
        c bookmarks item -jid room@muc.example.com -name Room -onerror {apply {{m} {}}}
        bma_answer error {
            j error -type cancel {
                j conflict -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j precondition-not-met -ns http://jabber.org/protocol/pubsub#errors
            }
        }
        bma_answer error {
            j error -type cancel {
                j undefined-condition -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }
        # The node's configuration is on the wire when the user removes it:
        # the retract waits for its answer, and the chain stops there.
        c bookmarks remove -jid room@muc.example.com -leave 0
        set early [bma_pubsub_iq retract]
        bma_answer result {}
        set order [bma_order]
        bma_answer result {}
        list $early $order [llength [c bookmarks Rows]] \
            [[c bookmarks S] module_get_text [c account_id] bookmarks pending]
    } -result {{} {{publish Room} {configure get} {configure set} retract} 0 {}}

test bookmarks-chain-cut-by-the-accounts-end-stays-pending \
    {the account disabled with the bookmark's publish at any step of a chain (conflict with precondition-not-met, as MongooseIM and Openfire answer any node that exists, ejabberd and Prosody one configured otherwise): the row stays and the write stays noted, whichever of the stream's end and the requests' comes first; before, the service's refusal of the options took the room back} \
    {*}$bookmarks_common \
    -body {
        bma_on_pep
        set out {}
        set n 0
        foreach first {gone failed} {
            # The step cut: the node's form asked, the configuration sent, the
            # publish again, and that one refused too, the bare publish.
            foreach steps {1 2 3 4} {
                set room r[incr n]@muc.example.com
                c.conn clear
                c bookmarks item -jid $room -name Room -onerror {apply {{m} {}}}
                bma_answer error $::bma_precondition
                if {$steps >= 2} {
                    bma_answer error {
                        j error -type cancel {
                            j undefined-condition -ns urn:ietf:params:xml:ns:xmpp-stanzas
                        }
                    }
                }
                if {$steps >= 3} { bma_answer result {} }
                if {$steps >= 4} { bma_answer error $::bma_precondition }
                c iq configure -refuse "account disabled"
                if {$first eq "gone"} { c bus publish <Disconnect> }
                c iq failAll "account disabled"
                if {$first eq "failed"} { c bus publish <Disconnect> }
                update
                c iq configure -refuse ""
                lappend out [expr {[bma_row $room] ne ""}] \
                    [dict exists [[c bookmarks S] module_get_text [c account_id] bookmarks pending] $room]
                bma_on_pep
            }
        }
        set out
    } -result [lrepeat 16 1]

test bookmarks-a-second-publish-waits-for-the-chain-of-the-room \
    {a publish of a room whose publish chain is under way waits for the step on the wire, and the chain goes no further: the older publish cannot land after the newer one} \
    {*}$bookmarks_common \
    -body {
        bma_on_pep
        c.conn clear
        set heard {}
        c bookmarks item -jid room@muc.example.com -name A \
            -command {apply {{r} {lappend ::heard A-ok}}} -onerror {apply {{m} {lappend ::heard A-$m}}}
        bma_answer error $::bma_precondition
        # The node's form is asked when the room is renamed.
        set form [lindex [bma_written iq] end]
        c bookmarks item -jid room@muc.example.com -name B \
            -command {apply {{r} {lappend ::heard B-ok}}} -onerror {apply {{m} {lappend ::heard B-$m}}}
        set before [bma_order]
        bma_answer_iq $form error {
            j error -type cancel {
                j undefined-condition -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }
        set after [bma_order]
        bma_answer result {}
        list $before $after $heard \
            [[c bookmarks S] module_get_text [c account_id] bookmarks pending]
    } \
    -result {{{publish A} {configure get}} {{publish A} {configure get} {publish B}} {A-ok B-ok} {}}

test bookmarks-a-waiting-publish-is-not-undone-by-the-earlier-ones-event \
    {the event of the room's earlier publish, coming back before its answer (Prosody), neither changes the local row nor what the waiting publish sends} \
    {*}$bookmarks_common \
    -body {
        bma_on_pep
        c.conn clear
        c bookmarks item -jid room@muc.example.com -name A -onerror {apply {{m} {}}}
        set first [lindex [bma_written iq] end]
        c bookmarks item -jid room@muc.example.com -name B -onerror {apply {{m} {}}}
        c.conn feed [j message -from user@test.example.com {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node urn:xmpp:bookmarks:1 {
                    j item -id room@muc.example.com {
                        j conference -ns urn:xmpp:bookmarks:1 -autojoin false -name A
                    }
                }
            }
        }]
        set row [dict get [bma_row room@muc.example.com] name]
        bma_answer_iq $first result {}
        list $row [bma_order] [dict get [bma_row room@muc.example.com] name]
    } -result {B {{publish A} {publish B}} B}

test bookmarks-a-publish-waits-for-the-retract-of-the-room \
    {a publish of a room whose retract is on the wire goes once the retract has its answer} \
    {*}$bookmarks_common \
    -body {
        bma_on_pep
        bma_insert room@muc.example.com name Room
        c.conn clear
        c bookmarks remove -jid room@muc.example.com -leave 0
        c bookmarks item -jid room@muc.example.com -name Again -onerror {apply {{m} {}}}
        set before [bma_order]
        bma_answer result {}
        set after [bma_order]
        bma_answer result {}
        list $before $after [dict get [bma_row room@muc.example.com] name] \
            [[c bookmarks S] module_get_text [c account_id] bookmarks pending]
    } -result {retract {retract {publish Again}} Again {}}

test bookmarks-a-newer-write-supersedes-the-one-waiting \
    {of the writes asked while one of the room is on the wire only the last goes: a remove after a rename sends the retract alone, and the rename's caller hears ""} \
    {*}$bookmarks_common \
    -body {
        bma_on_pep
        bma_insert room@muc.example.com name Room
        c.conn clear
        set heard {}
        c bookmarks item -jid room@muc.example.com -name A -onerror {apply {{m} {}}}
        set first [lindex [bma_written iq] end]
        c bookmarks item -jid room@muc.example.com -name B \
            -command {apply {{r} {lappend ::heard B-ok}}} -onerror {apply {{m} {lappend ::heard B-$m}}}
        c bookmarks remove -jid room@muc.example.com -leave 0
        bma_answer_iq $first result {}
        set order [bma_order]
        bma_answer result {}
        list $order $heard [bma_row room@muc.example.com] \
            [[c bookmarks S] module_get_text [c account_id] bookmarks pending]
    } \
    -result {{{publish A} retract} B-ok {} {}}

test bookmarks-a-chain-of-a-stream-gone-stops \
    {a publish chain whose stream ended goes no further when a late answer comes: the next stream sends the write again on its own} \
    {*}$bookmarks_common \
    -body {
        bma_on_pep
        c.conn clear
        c bookmarks item -jid room@muc.example.com -name A -onerror {apply {{m} {}}}
        bma_answer error $::bma_precondition
        set form [lindex [bma_written iq] end]
        bma_new_stream
        set fresh [bma_order]
        c.conn clear
        catch {bma_answer_iq $form result {}}
        bma_order
        list $fresh [bma_order]
    } -result {{{publish A}} {}}
