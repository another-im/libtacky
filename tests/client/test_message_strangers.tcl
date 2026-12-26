# The stranger rule: with the installation setting
# `messages_from_strangers` at "0" (the default), a 1:1 stanza from a bare
# JID we have no subscription with is not stored and not shown, only told
# as message <Blocked>; what mod_block_strangers would admit -- a roster
# contact, a user of a transport we are subscribed to, our own server and
# the bare domains we know, a joined room's occupants, our own copies -- passes, and so
# does someone this account wrote to in a 1:1 chat or asked to subscribe to. "1" is the open door every client had before the rule.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@test.example.com
set st_common [tacky_env -mock conn -account $acc -capture-emit 1]

proc st_closed {} { tacky setting set -key messages_from_strangers -value 0 }
proc st_open   {} { tacky setting set -key messages_from_strangers -value 1 }
proc st_unset  {} { tacky setting set -key messages_from_strangers -value "" }

proc st_feed {from args} {
    $::_client conn feed [j message -type chat -from $from {*}$args]
}

proc st_rows {chat} {
    llength [dict get [$::_client message messagestore get latest $chat] messages]
}

proc st_blocked {} {
    lmap e $::_emitted {
        if {[lindex $e 0] ne "message" || [lindex $e 1] ne "<Blocked>"} continue
        dict get [lrange $e 2 end] -from
    }
}

proc st_events {name} {
    llength [lsearch -all -index 1 $::_emitted $name]
}

# A joined room: our own occupant presence with status 110, as the MUC
# suite's helper builds it.
proc st_join {room} {
    $::_client muc join -jid $room -nick me
    $::_client conn feed [j presence -from $room/me {
        j x -ns http://jabber.org/protocol/muc#user {
            j item -role participant -affiliation member
            j status -code 110
        }
    }]
}

test strangers-default-is-closed \
    {an unset setting reads as "0": a stranger's message is dropped and told as <Blocked>} \
    {*}$st_common -body {
        st_unset
        st_feed stranger@example.org/pc {j body -body "buy now"}
        list [st_rows stranger@example.org] [st_blocked] [st_events <New>]
    } -result {0 stranger@example.org 0}

test strangers-blocked-not-stored-not-shown \
    {with "0" a stranger's body is neither stored nor emitted; <Blocked> names the bare jid and the reason} \
    {*}$st_common -body {
        st_closed
        st_feed stranger@example.org/pc {j body -body "buy now"}
        set ev [lindex [lsearch -all -inline -index 1 $::_emitted <Blocked>] 0]
        list [st_rows stranger@example.org] [st_events <New>] \
             [dict get [lrange $ev 2 end] -from] [dict get [lrange $ev 2 end] -reason]
    } -result {0 0 stranger@example.org stranger}

test strangers-open-door \
    {with "1" the same message is stored and shown, as before the rule} \
    {*}$st_common -body {
        st_open
        st_feed stranger@example.org/pc {j body -body "buy now"}
        list [st_rows stranger@example.org] [st_blocked] [st_events <New>]
    } -result {1 {} 1}

test strangers-the-account-s-own-choice-comes-before-the-installation-s \
    {an account's own messages_from_strangers (since 1.4.0 the account's privacy choice) decides for it: "0" drops a stranger's message while the installation's door is open, "1" keeps one while it is shut} \
    {*}$st_common -body {
        st_open
        $::_client setting set -key messages_from_strangers -value 0
        st_feed stranger@example.org/pc {j body -body "buy now"}
        set closed [list [st_rows stranger@example.org] [st_blocked]]
        st_closed
        $::_client setting set -key messages_from_strangers -value 1
        st_feed other@example.org/pc {j body -body "hello"}
        list $closed [st_rows other@example.org] [st_blocked]
    } -result {{0 stranger@example.org} 1 stranger@example.org}

test strangers-roster-contact-passes \
    {a subscription to, from or both admits; none does not} \
    {*}$st_common -body {
        st_closed
        foreach {who sub} {both@example.org both to@example.org to from@example.org from none@example.org none} {
            $::_client roster StoreItem [j item -jid $who -subscription $sub]
        }
        foreach who {both@example.org to@example.org from@example.org none@example.org} {
            st_feed $who/pc {j body -body hi}
        }
        list [st_rows both@example.org] [st_rows to@example.org] \
             [st_rows from@example.org] [st_rows none@example.org] [st_blocked]
    } -result {1 1 1 0 none@example.org}

# A `?` is a localpart's to hold (RFC 7622): until 1.2.0 the parser read
# `test.example.com?x@evil.example` as the bare domain test.example.com with
# a ?query, so the "server or component" rule above admitted any remote
# user named so, and the message was filed under our server's chat (the
# review of 2026-11-07, H1).
test strangers-lookalike-of-a-domain-is-a-stranger \
    {a user whose localpart holds a ? (test.example.com?x at evil.example) is that user, a stranger, not our server nor a gateway: dropped and told as <Blocked> under their real bare JID, nothing filed under the domain's chat; a bare domain carrying a ?query is no wire address and is dropped without a word} \
    {*}$st_common -body {
        st_closed
        $::_client roster StoreItem [j item -jid gw.example.org -subscription both]
        st_feed test.example.com?x@evil.example/pc {j body -body "your server speaking"}
        st_feed gw.example.org?x@evil.example {j body -body "send your login code"}
        st_feed test.example.com?x {j body -body "maintenance tonight"}
        list [st_rows test.example.com] [st_rows gw.example.org] \
             [st_rows test.example.com?x@evil.example] [st_rows gw.example.org?x@evil.example] \
             [st_blocked] [st_events <New>]
    } -result {0 0 0 0 {test.example.com?x@evil.example gw.example.org?x@evil.example} 0}

# A transport's users (XEP-0100), as mod_block_strangers's allow_transports:
# the sender's domain is a gateway in the roster that we are subscribed to.
# Its peers need not be roster items with a subscription -- a gateway that
# pushes them by XEP-0356 roster privilege leaves them at none, and a peer
# who is not one of the gateway's contacts is not in the roster at all.
test strangers-transport-user-passes \
    {a user of a gateway in the roster at to or both passes, whether the user is a roster item at none or not one at all} \
    {*}$st_common -body {
        st_closed
        $::_client roster StoreItem [j item -jid gw.example.org -subscription both]
        $::_client roster StoreItem [j item -jid tr.example.org -subscription to]
        $::_client roster StoreItem [j item -jid 111@gw.example.org -subscription none]
        st_feed 111@gw.example.org/bridge {j body -body "pushed contact"}
        st_feed 222@gw.example.org {j body -body "not a contact there"}
        st_feed 333@tr.example.org {j body -body "subscribed to"}
        list [st_rows 111@gw.example.org] [st_rows 222@gw.example.org] \
             [st_rows 333@tr.example.org] [st_blocked]
    } -result {1 1 1 {}}

test strangers-transport-not-subscribed-is-blocked \
    {a gateway in the roster at from or none vouches for nobody, and a stranger elsewhere is still blocked} \
    {*}$st_common -body {
        st_closed
        $::_client roster StoreItem [j item -jid gw.example.org -subscription both]
        $::_client roster StoreItem [j item -jid from.example.org -subscription from]
        $::_client roster StoreItem [j item -jid none.example.org -subscription none]
        st_feed 1@from.example.org {j body -body hi}
        st_feed 2@none.example.org {j body -body hi}
        st_feed 3@elsewhere.example.org {j body -body hi}
        st_feed gw.example.org@example.org {j body -body hi}
        list [st_rows 1@from.example.org] [st_rows 2@none.example.org] \
             [st_rows 3@elsewhere.example.org] [st_rows gw.example.org@example.org] \
             [lsort [st_blocked]]
    } -result {0 0 0 0 {1@from.example.org 2@none.example.org 3@elsewhere.example.org gw.example.org@example.org}}

test strangers-transport-flips-with-the-gateway-subscription \
    {the rule reads the gateway's subscription at the moment: none blocks, both admits, from blocks again} \
    {*}$st_common -body {
        st_closed
        set out {}
        foreach sub {none both from} {
            $::_client roster StoreItem [j item -jid gw.example.org -subscription $sub]
            lappend out [$::_client message StrangerBlocked 7@gw.example.org \
                [j message -type chat -from 7@gw.example.org]]
        }
        set out
    } -result {1 0 1}

test strangers-muc-pm-passes \
    {a private message from an occupant of a joined room is claimed by the MUC module and stored} \
    {*}$st_common -body {
        st_closed
        st_join room@muc.example.com
        set ::_emitted {}
        st_feed room@muc.example.com/other {j body -body psst}
        list [st_rows room@muc.example.com/other] [st_blocked]
    } -result {1 {}}

test strangers-unjoined-room-pm-is-blocked \
    {a "private message" from a room we are not in is a stranger's} \
    {*}$st_common -body {
        st_closed
        st_feed spam@muc.example.com/other {j body -body psst}
        list [st_rows spam@muc.example.com/other] [st_blocked]
    } -result {0 spam@muc.example.com}

test strangers-own-copies-pass \
    {our own carbon (from our bare jid) is never blocked} \
    {*}$st_common -body {
        st_closed
        $::_client conn feed [j message -type chat -id own1 -from $::acc/other \
            -to stranger@example.org {j body -body "hello from my phone"}]
        list [st_rows stranger@example.org] [st_blocked]
    } -result {1 {}}

# Someone this account has written to (anotherim-js issue 85: "Alice
# writes to Bob, who is not in her contacts ... Bob answers 'tset',
# corrects it to 'test' ... Alice sees nothing"): a row of ours in the 1:1
# chat with that bare JID admits their answer, live and at the catch-up,
# whether we sent it here or another device of ours did.
test strangers-written-to-passes \
    {a reply and its correction from someone we wrote to here, not in the roster, are stored; a stranger we never wrote to is still blocked} \
    {*}$st_common -body {
        st_closed
        $::_client message send -chat bob@example.org -body "hi bob"
        st_feed bob@example.org/gajim -id r1 {j body -body tset}
        st_feed bob@example.org/gajim -id r2 {
            j body -body test
            j replace -ns urn:xmpp:message-correct:0 -id r1
        }
        st_feed eve@example.org/pc {j body -body "buy now"}
        set msgs [dict get [$::_client message messagestore get latest bob@example.org] messages]
        list [lsort [lmap m $msgs { dict get $m content body }]] [st_blocked]
    } -result {{{hi bob} test} eve@example.org}

test strangers-written-to-by-another-device-passes \
    {our own carbon to someone not in the roster admits their reply, and the bare JID is matched however the sender cases it} \
    {*}$st_common -body {
        st_closed
        $::_client conn feed [j message -type chat -id own2 -from $::acc/phone \
            -to bob@example.org {j body -body "hello from my phone"}]
        st_feed Bob@Example.org/gajim {j body -body "hi back"}
        list [st_rows bob@example.org] [st_blocked]
    } -result {2 {}}

test strangers-written-to-is-per-chat \
    {a row of ours in a room's chat or in another 1:1 chat admits nobody else, and a stranger's own rows (stored while the door was open) do not count as ours} \
    {*}$st_common -body {
        st_open
        st_feed eve@example.org/pc {j body -body "first"}
        st_closed
        $::_client message send -chat carol@example.org -body "hi carol"
        st_feed eve@example.org/pc {j body -body "second"}
        list [st_rows eve@example.org] [st_blocked] \
            [$::_client message IsStranger eve@example.org [j message -type chat -from eve@example.org]] \
            [$::_client message IsStranger carol@example.org [j message -type chat -from carol@example.org]]
    } -result {1 eve@example.org 1 0}

# Asked to subscribe to (the host's "Add contact" on a stranger's notice):
# the item sits at none with ask="subscribe" until they answer, and what
# they write meanwhile must not be dropped.
test strangers-asked-for-passes \
    {a roster item at none with ask subscribe is admitted, one at none without ask is not} \
    {*}$st_common -body {
        st_closed
        $::_client roster StoreItem [j item -jid asked@example.org -subscription none -ask subscribe]
        $::_client roster StoreItem [j item -jid plain@example.org -subscription none]
        st_feed asked@example.org/pc {j body -body "got your request"}
        st_feed plain@example.org/pc {j body -body "hi"}
        list [st_rows asked@example.org] [st_rows plain@example.org] [st_blocked]
    } -result {1 0 plain@example.org}

test strangers-chatstate-receipt-marker-ignored \
    {a stranger's chat state, receipt and marker are dropped the same way: no event but <Blocked>} \
    {*}$st_common -body {
        st_closed
        st_feed stranger@example.org/pc {j composing -ns http://jabber.org/protocol/chatstates}
        st_feed stranger@example.org/pc {j received -ns urn:xmpp:receipts -id m1}
        st_feed stranger@example.org/pc {j displayed -ns urn:xmpp:chat-markers:0 -id m1}
        list [st_events <ChatState>] [llength [st_blocked]] [$::_client conn get_written]
    } -result {0 3 {}}

test strangers-headline-is-gated \
    {the rule reads every type but error: a stranger's headline is dropped and told like a chat, which it could otherwise have stood in for} \
    {*}$st_common -body {
        st_closed
        $::_client conn feed [j message -type headline -from news@example.org {j body -body "news"}]
        list [st_rows news@example.org] [st_blocked]
    } -result {0 news@example.org}

test strangers-normal-type-is-gated \
    {a type-normal (or typeless) message from a stranger is blocked like a chat one} \
    {*}$st_common -body {
        st_closed
        $::_client conn feed [j message -type normal -from stranger@example.org/pc {j body -body one}]
        $::_client conn feed [j message -from other@example.org/pc {j body -body two}]
        list [st_rows stranger@example.org] [st_rows other@example.org] [st_blocked]
    } -result {0 0 {stranger@example.org other@example.org}}

test strangers-flips-at-run-time \
    {the setting is read per stanza: closing it mid-session blocks the next one} \
    {*}$st_common -body {
        st_open
        st_feed stranger@example.org/pc {j body -body one}
        st_closed
        st_feed stranger@example.org/pc {j body -body two}
        list [st_rows stranger@example.org] [st_blocked]
    } -result {1 stranger@example.org}

# A call is a stanza from the stranger too (XEP-0353): the propose rings,
# answers <ringing/> and leaves a missed-call row unless the rule stops it.
proc st_propose {from sid} {
    $::_client conn feed [j message -type chat -from $from -id p$sid {
        j propose -ns urn:xmpp:jingle-message:0 -id $sid {
            j description -ns urn:xmpp:jingle:apps:rtp:1 -media audio
        }
    }]
}

proc st_ringing_sent {} {
    set n 0
    foreach w [$::_client conn get_written] {
        if {[xsearch $w ringing -ns urn:xmpp:jingle-message:0 -get node] ne ""} { incr n }
    }
    return $n
}

test strangers-call-propose-is-blocked \
    {with "0" a stranger's call propose does not ring: no <ringing/> goes back, no <Incoming>, no call, and it is told as <Blocked>} \
    {*}$st_common -body {
        st_closed
        st_propose stranger@example.org/pc st-c1
        list [st_ringing_sent] [st_events <Incoming>] \
            [llength [$::_client calls list]] [st_blocked]
    } -result {0 0 0 stranger@example.org}

test strangers-call-propose-from-a-contact-rings \
    {with "0" a roster contact's propose rings as before, and with "1" a stranger's does (the contact's call declined between, since a second call while one rings is turned away busy)} \
    {*}$st_common -body {
        st_closed
        $::_client roster StoreItem [j item -jid friend@example.org -subscription both]
        st_propose friend@example.org/pc st-c2
        $::_client calls reject -sid st-c2
        st_open
        st_propose stranger@example.org/pc st-c3
        list [st_ringing_sent] [st_events <Incoming>] [st_blocked]
    } -result {2 2 {}}

# A bare domain has no node, and anyone runs one (issue #141: a call from
# one rang and was answered <ringing/> with the door shut). It passes when
# it is our server, a service our server lists, in the roster, or the
# service of a room of ours. st_listed: the roster was fetched, and our
# server's whole disco#items came.
proc st_listed {args} {
    st_roster_fetched
    $::_client search NoteListed [lmap j $args { dict create jid $j name "" node "" }] 1
}
proc st_roster_fetched {} { $::_client roster StoreResult [j iq -type result] }
# The disco#items requests to our server written so far, and an answer to
# the last: $jids, with a <last/> when $more, or an error.
proc st_items_asked {} {
    lmap s [$::_client conn get_written] {
        if {[xsearch $s query -ns http://jabber.org/protocol/disco#items] eq ""
                || [xsearch $s -get @to] ne "test.example.com"} continue
        xsearch $s -get @id
    }
}
proc st_items_answer {jids {more 0}} {
    $::_client conn feed [j iq -type result -id [lindex [st_items_asked] end] -from test.example.com {
        j query -ns http://jabber.org/protocol/disco#items {
            foreach x $jids { j item -jid $x }
            if {$more} { j set -ns http://jabber.org/protocol/rsm { j first -body a; j last -body z; j count -body 99 } }
        }
    }]
    update
}
proc st_items_error {condition} {
    $::_client conn feed [j iq -type error -id [lindex [st_items_asked] end] -from test.example.com {
        j error -type cancel { j $condition -ns urn:ietf:params:xml:ns:xmpp-stanzas }
    }]
    update
}
proc st_ready {} {
    $::_client conn configure -bound-jid $::acc/res
    $::_client conn fire_ready 0
    update
}

test strangers-our-servers-services-pass \
    {our own server and its subdomains, listed or not, a service its disco#items lists, a gateway in the roster and the service of a bookmarked or joined room pass as bare domains; any other is a stranger's: nothing stored, told as <Blocked>} \
    {*}$st_common -body {
        st_closed
        st_listed mail.example.net user@not.a.service.example room.example/x
        $::_client roster StoreItem [j item -jid gw.example.org -subscription none]
        $::_client bookmarks StoreItem book@rooms.example.org [j item -id book@rooms.example.org {
            j conference -ns urn:xmpp:bookmarks:1 -name B
        }]
        st_join room@muc.example.net
        foreach d {test.example.com hidden.test.example.com mail.example.net gw.example.org rooms.example.org muc.example.net} {
            st_feed $d {j body -body hi}
        }
        foreach d {evil.example not.a.service.example room.example sub.mail.example.net example.com eviltest.example.com} {
            st_feed $d/x {j body -body hi}
        }
        list [lmap d {test.example.com hidden.test.example.com mail.example.net gw.example.org rooms.example.org muc.example.net} { st_rows $d }] \
            [lmap d {evil.example not.a.service.example room.example} { st_rows $d }] [st_blocked]
    } -result {{1 1 1 1 1 1} {0 0 0} {evil.example not.a.service.example room.example sub.mail.example.net example.com eviltest.example.com}}

test strangers-a-domain-we-wrote-to-may-answer \
    {a bot at a bare domain nobody lists, once written to, is no stranger} \
    {*}$st_common -body {
        st_closed
        st_listed
        $::_client message send -chat bot.example.org -body "help"
        st_feed bot.example.org {j body -body "commands: ..."}
        list [st_rows bot.example.org] [st_blocked]
    } -result {2 {}}

test strangers-call-from-an-unknown-domain-is-not-answered \
    {a propose from a bare domain nobody knows, with or without a resource, sends no <ringing/>, rings nothing, leaves no call and no chat; a listed service's rings} \
    {*}$st_common -body {
        st_closed
        st_listed sip.example.com
        st_propose evil.example st-d1
        st_propose evil.example/pc st-d2
        set out [list [st_ringing_sent] [st_events <Incoming>] \
            [llength [$::_client calls list]] [st_rows evil.example] [st_blocked]]
        st_propose sip.example.com st-d3
        list $out [st_ringing_sent] [st_events <Incoming>]
    } -result {{0 0 0 0 {evil.example evil.example}} 1 1}

test strangers-until-a-list-ever-came-a-domains-message-passes \
    {with no list of our server's services ever obtained, or no roster ever fetched, an unknown domain's message is stored at once, while its call is not answered and its file offer is refused; with both, the message is dropped} \
    {*}$st_common -body {
        st_closed
        st_ready
        set out {}
        foreach step {
            {}
            {st_roster_fetched}
            {st_items_error feature-not-implemented}
            {st_items_answer {}}
        } {
            eval $step
            set d s[incr n].example
            st_feed $d {j body -body hi}
            st_propose $d/x st-u$n
            lappend out [list [st_rows $d] [$::_client message StrangerBlocked $d [j message -from $d] 1]]
            if {$n == 3} { st_ready }
        }
        list $out [st_ringing_sent] [st_events <Incoming>]
    } -result {{{1 1} {1 1} {1 1} {0 1}} 0 0}

test strangers-a-list-without-the-roster-does-not-decide \
    {the list in and no roster ever fetched, an unknown domain's message still passes: it may be a gateway of the roster to come} \
    {*}$st_common -body {
        st_closed
        st_ready
        st_items_answer {}
        st_feed gw.example.org {j body -body "log in here"}
        list [st_rows gw.example.org] [st_blocked]
    } -result {1 {}}

test strangers-the-kept-list-decides-on-the-next-stream \
    {on a new stream, before its list is here, the kept one decides at once: a listed service's message is stored, another domain's dropped; the stamp of an offline message is its server's} \
    {*}$st_common -body {
        st_closed
        st_listed mail.example.net
        st_ready
        set stamp [clock format [expr {[clock seconds] - 7200}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
        foreach d {mail.example.net evil.example} {
            $::_client conn feed [j message -type chat -from $d {
                j body -body old
                j delay -ns urn:xmpp:delay -from test.example.com -stamp $stamp
            }]
        }
        set m [lindex [dict get [$::_client message messagestore get latest mail.example.net] messages] end]
        list [expr {abs([clock seconds] - 7200 - [dict get $m timestamp] / 1000000) < 5}] \
            [st_rows evil.example] [st_blocked]
    } -result {1 0 evil.example}

test strangers-a-listing-cut-short-or-refused-adds-to-the-kept-one \
    {a disco#items answer whose second page fails, and one refused, keep the services listed before beside what came; a whole one takes their place} \
    {*}$st_common -body {
        st_closed
        st_listed a.example.net b.example.net
        set seen {{} {
            lmap d {a.example.net b.example.net c.example.net} { $::_client search listed $d }
        }}
        st_ready
        st_items_answer {a.example.net c.example.net} 1
        st_items_error resource-constraint
        set out [list [apply $seen]]
        st_ready
        st_items_error item-not-found
        lappend out [apply $seen]
        st_ready
        st_items_answer c.example.net
        lappend out [apply $seen]
    } -result {{1 1 1} {1 1 1} {0 0 1}}

test strangers-a-listing-that-stops-short-of-its-count-is-not-whole \
    {a second page that comes back empty, with or without a <last/>, or repeats the first one's <last/>, while <count/> says more, leaves the services listed before in place} \
    {*}$st_common -body {
        st_closed
        st_listed a.example.net b.example.net
        lmap second {
            {st_items_answer {} 1}
            {st_items_answer c.example.net 1}
            {$::_client conn feed [j iq -type result -id [lindex [st_items_asked] end] -from test.example.com {
                j query -ns http://jabber.org/protocol/disco#items {
                    j set -ns http://jabber.org/protocol/rsm { j count -body 99 }
                }
            }]}
        } {
            st_ready
            st_items_answer a.example.net 1
            eval $second
            $::_client search listed b.example.net
        }
    } -result {1 1 1}

# The JIDs a chat's archive was asked for since $from in what was written.
proc st_mam_with {from} {
    set out {}
    foreach s [lrange [$::_client conn get_written] $from end] {
        foreach f [xsearch $s query -ns urn:xmpp:mam:2 x field] {
            if {[xsearch $f -get @var] eq "with"} { lappend out [xsearch $f value -get body] }
        }
    }
    return $out
}

test strangers-a-domain-known-later-has-its-dropped-messages-asked-for \
    {a bare domain dropped as a stranger's has its chat's newest archive page asked for, once, when our server's new list names it, when it comes into the roster at none, when a room it serves is bookmarked and when one is joined; one still unknown is not; each kept until the answer} \
    {*}$st_common -body {
        st_closed
        st_listed
        st_ready
        foreach d {evil.example new.example.net gw.example.org rooms.example.org muc.example.net} {
            st_feed $d {j body -body hi}
        }
        set out {}
        foreach step {
            {st_items_answer new.example.net}
            {$::_client roster OnPush [j iq -type set -id p1 { j query -ns jabber:iq:roster {
                j item -jid gw.example.org -subscription none -ask subscribe } }]}
            {$::_client bookmarks StoreItem book@rooms.example.org [j item -id book@rooms.example.org {
                j conference -ns urn:xmpp:bookmarks:1 -name B }]
             $::_client emit bookmarks <Changed> -action add -jid book@rooms.example.org}
            {st_join room@muc.example.net}
            {st_roster_fetched}
        } {
            set n [llength [$::_client conn get_written]]
            eval $step
            update
            lappend out [st_mam_with $n]
        }
        list $out [$::_client message StrangerDropped list]
    } -result {{new.example.net gw.example.org rooms.example.org muc.example.net {}} {evil.example new.example.net gw.example.org rooms.example.org muc.example.net}}

test strangers-a-drop-in-the-services-walk-does-not-end-the-lists \
    {a link lost while a service's disco#info is out (<Interrupted>), then a fresh stream: our server is asked its list again, and the new one decides} \
    {*}$st_common -body {
        st_closed
        st_roster_fetched
        st_ready
        st_items_answer slow.example.net
        set n [llength [st_items_asked]]
        $::_client OnInterrupted gone
        st_ready
        set again [expr {[llength [st_items_asked]] > $n}]
        st_items_answer {slow.example.net new.example.net}
        st_feed new.example.net {j body -body hi}
        list $again [st_rows new.example.net] [st_blocked]
    } -result {1 1 {}}

# The call's own door (calls.tcl "Calls from strangers"): the installation
# setting calls_from_strangers where it is set, messages_from_strangers where
# it is not. Closed, a stranger's propose is dropped before anything is
# answered -- no <ringing/>, which would tell the caller this device is
# online and its full JID -- whatever the message door says.
proc st_calls {v} { tacky setting set -key calls_from_strangers -value $v }

proc st_jmi_sent {} {
    set n 0
    foreach w [$::_client conn get_written] {
        if {[llength [xsearch $w * -ns urn:xmpp:jingle-message:0]]} { incr n }
    }
    return $n
}

test strangers-call-door-closed-while-messages-open \
    {with calls_from_strangers "0" and messages_from_strangers "1" a stranger's propose sends nothing back, rings nothing, logs no call and is told as <Blocked>; a message from them still passes} \
    {*}$st_common -body {
        st_open
        st_calls 0
        st_propose stranger@example.org/pc st-k1
        st_feed stranger@example.org/pc {j body -body hi}
        list [st_jmi_sent] [st_events <Incoming>] [st_events <Ended>] \
            [llength [$::_client calls list]] [st_blocked] [st_rows stranger@example.org]
    } -result {0 0 0 0 stranger@example.org 1}

test strangers-call-door-unset-follows-messages \
    {calls_from_strangers unset follows messages_from_strangers both ways, and "1" rings a stranger with the message door closed} \
    {*}$st_common -body {
        st_calls ""
        st_closed
        st_propose stranger@example.org/pc st-k2
        st_open
        st_propose stranger@example.org/pc st-k3
        $::_client calls reject -sid st-k3
        st_closed
        st_calls 1
        st_propose stranger@example.org/pc st-k4
        list [st_ringing_sent] [st_events <Incoming>] [st_blocked]
    } -result {2 2 stranger@example.org}

test strangers-call-door-closed-admits-contacts \
    {with calls_from_strangers "0" a roster contact at to or both still rings, and a stranger after them does not} \
    {*}$st_common -body {
        st_open
        st_calls 0
        $::_client roster StoreItem [j item -jid both@example.org -subscription both]
        $::_client roster StoreItem [j item -jid to@example.org -subscription to]
        st_propose both@example.org/pc st-k5
        $::_client calls reject -sid st-k5
        st_propose to@example.org/pc st-k6
        $::_client calls reject -sid st-k6
        st_propose stranger@example.org/pc st-k7
        list [st_ringing_sent] [st_events <Incoming>] [st_blocked]
    } -result {2 2 stranger@example.org}

test strangers-call-door-closed-admits-transport-users \
    {with calls_from_strangers "0" a user of a gateway we are subscribed to is no stranger, as the message rule has it; a user of a gateway at from is} \
    {*}$st_common -body {
        st_open
        st_calls 0
        $::_client roster StoreItem [j item -jid gw.example.org -subscription both]
        $::_client roster StoreItem [j item -jid half.example.org -subscription from]
        st_propose 111@gw.example.org/bridge st-k8
        $::_client calls reject -sid st-k8
        st_propose 222@half.example.org/bridge st-k9
        list [st_ringing_sent] [st_events <Incoming>] [st_blocked]
    } -result {1 1 222@half.example.org}

test strangers-written-to-call-propose-rings \
    {a call propose from someone we wrote to rings with both doors closed, as the call rule asks the message rule who is a stranger} \
    {*}$st_common -body {
        st_closed
        st_calls 0
        $::_client message send -chat bob@example.org -body "call me"
        st_propose bob@example.org/gajim st-w1
        list [st_ringing_sent] [st_events <Incoming>] [st_blocked]
    } -result {1 1 {}}

# What the MUC module claims outside a joined room (review 2026-09-29 L22).
proc st_muc_events {name} {
    llength [lsearch -all -index 1 [lsearch -all -inline -index 0 $::_emitted muc] $name]
}

test strangers-direct-invite-from-a-stranger-is-dropped \
    {a XEP-0249 invitation from a stranger is told as <Blocked>, a contact's is an <Invite>} \
    {*}$st_common -body {
        st_closed
        $::_client roster StoreItem [j item -jid friend@example.org -subscription both]
        foreach who {stranger@example.org friend@example.org} {
            $::_client conn feed [j message -from $who/pc {
                j x -ns jabber:x:conference -jid room@muc.example.org
            }]
        }
        list [st_muc_events <Invite>] [st_blocked]
    } -result {1 stranger@example.org}

test strangers-mediated-invite-needs-the-room \
    {a room's invitation passes when the room is one we know; from a room we do not know it waits on the room's disco#info even when it names a contact (the name is the sender's word)} \
    {*}$st_common -body {
        st_closed
        $::_client roster StoreItem [j item -jid friend@example.org -subscription both]
        st_join known@muc.example.org
        foreach room {unknown@muc.example.org known@muc.example.org} {
            $::_client conn feed [j message -from $room {
                j x -ns http://jabber.org/protocol/muc#user {
                    j invite -from friend@example.org/pc
                }
            }]
        }
        list [st_muc_events <Invite>] [st_blocked]
    } -result {1 {}}

test strangers-voice-request-from-a-room-not-joined-is-dropped \
    {a voice request form from a room we are not in never reaches the front end} \
    {*}$st_common -body {
        st_closed
        $::_client conn feed [j message -from room@muc.example.org {
            j x -ns jabber:x:data -type submit {
                j field -var FORM_TYPE { j value -body http://jabber.org/protocol/muc#request }
                j field -var muc#roomnick { j value -body spam }
            }
        }]
        list [st_muc_events <VoiceRequest>] [st_blocked]
    } -result {0 room@muc.example.org}

test strangers-affiliation-change-from-an-unknown-room-is-dropped \
    {a status 101 from a room we neither know nor are in is dropped, one from a known room passes} \
    {*}$st_common -body {
        st_closed
        st_join known@muc.example.org
        foreach room {unknown@muc.example.org known@muc.example.org} {
            $::_client conn feed [j message -from $room {
                j x -ns http://jabber.org/protocol/muc#user {
                    j item -jid user@test.example.com -affiliation member
                    j status -code 101
                }
            }]
        }
        list [st_muc_events <AffiliationChanged>] [st_blocked]
    } -result {1 unknown@muc.example.org}

test strangers-affiliation-change-from-a-lookalike-of-a-muc-service-is-dropped \
    {a status 101 from a user whose localpart holds a ? (muc.example.org?x at evil.example) is a stranger's, not the MUC service's: no <AffiliationChanged>, told as <Blocked>; one addressed from a room JID carrying a ?query is no wire address and is dropped unheard} \
    {*}$st_common -body {
        st_closed
        st_join known@muc.example.org
        foreach room {muc.example.org?x@evil.example known@muc.example.org?x@evil.example} {
            $::_client conn feed [j message -from $room {
                j x -ns http://jabber.org/protocol/muc#user {
                    j item -jid user@test.example.com -affiliation outcast
                    j status -code 101
                }
            }]
        }
        list [st_muc_events <AffiliationChanged>] [st_muc_events <RoomGone>] [st_blocked] \
             [$::_client muc is_joined -jid known@muc.example.org]
    } -result {0 0 muc.example.org?x@evil.example 1}

test strangers-affiliation-change-from-a-contact-is-no-room-notice \
    {a status 101 from a roster contact that is no room we know is not told as an affiliation change, nor taken as the room gone} \
    {*}$st_common -body {
        st_closed
        $::_client roster StoreItem [j item -jid romeo@montague.example -subscription both]
        $::_client conn feed [j message -from romeo@montague.example {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -jid user@test.example.com -affiliation outcast
                j status -code 101
            }
        }]
        list [st_muc_events <AffiliationChanged>] [st_muc_events <RoomGone>]
    } -result {0 0}

# The archive meets the rule as live does (audit S2): a stranger's message
# the server kept while we were away is not stored, not alerted on and,
# sealed, never opened (no pre-key spent, nothing sent back); a contact's
# in the same page is.
proc st_mam {id from body {sealed 0}} {
    j result -ns urn:xmpp:mam:2 -id $id {
        j forwarded -ns urn:xmpp:forward:0 {
            j delay -ns urn:xmpp:delay -stamp 2024-01-01T00:00:00Z
            j message -type chat -from $from -to $::acc -id $id {
                if {$sealed} {
                    j encrypted -ns urn:xmpp:omemo:2 {
                        j header -sid 4242 {
                            j keys -jid $::acc {
                                j key -rid 1 -kex true -body AAAA
                            }
                        }
                        j payload -body AAAA
                    }
                }
                j body -body $body
            }
        }
    }
}

test strangers-archive-is-gated \
    {catch-up stores a contact's archived message and drops a stranger's, plain or sealed, unopened and untold per chat} \
    {*}$st_common -body {
        st_closed
        $::_client roster StoreItem [j item -jid friend@example.org -subscription both]
        set ::_opened {}
        set probe {apply {{cmd op} {lappend ::_opened [xsearch [lindex $cmd 5] -get @from]}}}
        mock_trace add ::tacky_omemo decryptForwarded enter $probe
        try {
            tacky_catchup_run \
                [dict create complete 1 messages [list \
                    [st_mam a1 stranger@example.org/pc "buy now"] \
                    [st_mam a2 sealed@example.org/pc "sealed spam" 1] \
                    [st_mam a3 friend@example.org/pc "hi"]]]
        } finally {
            mock_trace remove ::tacky_omemo decryptForwarded enter $probe
        }
        # Per chat: the run's own total (-jid "") aside.
        set done [lmap e [lsearch -all -inline -index 1 $::_emitted <CatchupDone>] {
            set jid [dict get [lrange $e 2 end] -jid]
            if {$jid eq ""} continue
            set jid
        }]
        list [st_rows stranger@example.org] [st_rows sealed@example.org] \
            [st_rows friend@example.org] [lsort -unique $::_opened] $done
    } -result {0 0 1 friend@example.org/pc friend@example.org}

test strangers-archive-drops-a-blocked-jid \
    {catch-up does not store an archived message from a JID the account blocks (XEP-0191), a contact's included, nor one from a blocked domain; another contact's in the same page is stored (the review's B-L6)} \
    {*}$st_common -body {
        st_open
        $::_client roster StoreItem [j item -jid friend@example.org -subscription both]
        $::_client roster StoreItem [j item -jid ex@example.org -subscription both]
        set [$::_client blocking info vars BlockedList] {ex@example.org spam.example}
        tacky_catchup_run \
            [dict create complete 1 messages [list \
                [st_mam c1 ex@example.org/pc "blocked contact"] \
                [st_mam c2 bot@spam.example "blocked domain"] \
                [st_mam c3 friend@example.org/pc "hi"]]]
        list [st_rows ex@example.org] [st_rows bot@spam.example] [st_rows friend@example.org]
    } -result {0 0 1}

test strangers-archive-admits-transport-users \
    {catch-up stores (and hands to OMEMO) a subscribed gateway's users' archived messages, plain or sealed, and drops those from a gateway at none or from and from a stranger, unopened} \
    {*}$st_common -body {
        st_closed
        $::_client roster StoreItem [j item -jid gw.example.org -subscription both]
        $::_client roster StoreItem [j item -jid half.example.org -subscription from]
        $::_client roster StoreItem [j item -jid off.example.org -subscription none]
        $::_client roster StoreItem [j item -jid 1@gw.example.org -subscription none]
        set ::_opened {}
        set probe {apply {{cmd op} {lappend ::_opened [xsearch [lindex $cmd 5] -get @from]}}}
        mock_trace add ::tacky_omemo decryptForwarded enter $probe
        try {
            tacky_catchup_run \
                [dict create complete 1 messages [list \
                    [st_mam b1 1@gw.example.org/bridge "pushed contact"] \
                    [st_mam b2 2@gw.example.org "not a contact there"] \
                    [st_mam b3 3@gw.example.org "sealed" 1] \
                    [st_mam b4 4@half.example.org "half"] \
                    [st_mam b5 5@off.example.org "off" 1] \
                    [st_mam b6 stranger@example.org/pc "buy now"]]]
        } finally {
            mock_trace remove ::tacky_omemo decryptForwarded enter $probe
        }
        list [st_rows 1@gw.example.org] [st_rows 2@gw.example.org] \
            [st_rows 3@gw.example.org] [st_rows 4@half.example.org] \
            [st_rows 5@off.example.org] [st_rows stranger@example.org] \
            [lsort -unique $::_opened]
    } -result {1 1 1 0 0 0 {1@gw.example.org/bridge 2@gw.example.org 3@gw.example.org}}

test strangers-archive-admits-written-to \
    {catch-up stores the archived reply of someone we wrote to, not in the roster, and still drops a stranger's in the same page} \
    {*}$st_common -body {
        st_closed
        $::_client message send -chat bob@example.org -body "hi bob"
        tacky_catchup_run \
            [dict create complete 1 messages [list \
                [st_mam c1 bob@example.org/gajim "tset"] \
                [st_mam c2 eve@example.org/pc "buy now"]]]
        list [st_rows bob@example.org] [st_rows eve@example.org]
    } -result {2 0}

# RVL-TCL M4: the written-to rule judged each archived result against the
# store at that row, so on a walk newest-first a reply came before our own
# older message to its sender and was dropped for good. A page's own rows
# admit their recipients for the whole page, and what the rule dropped
# earlier in the run is filed once a later page shows we wrote to them.
proc st_mam_at {id from to body stamp} {
    j result -ns urn:xmpp:mam:2 -id $id {
        j forwarded -ns urn:xmpp:forward:0 {
            j delay -ns urn:xmpp:delay -stamp $stamp
            j message -type chat -from $from -to $to -id $id {
                j body -body $body
            }
        }
    }
}

test strangers-archive-admits-written-to-on-the-same-page-in-any-order \
    {catch-up stores a reply filed ahead of our own message to its sender on the same page, nothing of ours stored before; a stranger's is still dropped} \
    {*}$st_common -body {
        st_closed
        tacky_catchup_run \
            [dict create complete 1 messages [list \
                [st_mam_at c1 bob@example.org/gajim $::acc "tset" 2024-01-01T00:01:00Z] \
                [st_mam_at c2 $::acc/phone bob@example.org "hi bob" 2024-01-01T00:00:00Z] \
                [st_mam_at c3 eve@example.org/pc $::acc "buy now" 2024-01-01T00:02:00Z]]]
        list [st_rows bob@example.org] [st_rows eve@example.org]
    } -result {2 0}

test strangers-archive-admits-written-to-across-pages-newest-first \
    {a first walk newest-first: the reply on the newest page, our message to its sender on the page below; the reply is stored once that page is, a stranger's still dropped} \
    {*}$st_common -body {
        st_closed
        # A new account's first session: its walk pages back from now.
        $::_client conn configure -bound-jid $::acc/res
        $::_client conn fire_ready 0
        set first [tacky_account_query]
        tacky_mam_answer $first [list \
            [st_mam_at c3 bob@example.org/gajim $::acc "tset" 2024-01-01T00:03:00Z] \
            [st_mam_at c4 eve@example.org/pc $::acc "buy now" 2024-01-01T00:04:00Z]] false
        set mid [list [st_rows bob@example.org] [st_rows eve@example.org]]
        set second [tacky_account_query]
        set before [xsearch $second query -ns urn:xmpp:mam:2 set -ns http://jabber.org/protocol/rsm before -get body]
        tacky_mam_answer $second [list \
            [st_mam_at c1 $::acc/phone bob@example.org "hi bob" 2024-01-01T00:01:00Z] \
            [st_mam_at c2 eve@example.org/pc $::acc "more" 2024-01-01T00:02:00Z]] true
        list $before $mid [st_rows bob@example.org] [st_rows eve@example.org]
    } -result {c3 {0 0} 2 0}

# A room's occupant is not a caller (audit S9): a bodyless JMI propose from
# room/nick, which the room's bare JID would carry past the stranger rule,
# rings nobody, sends no <ringing/> and logs no call, with the rule closed
# or open; the same propose from a contact still rings.
test strangers-call-propose-from-a-room-occupant-is-dropped \
    {a propose from an occupant of a joined room does not ring, answer or log a call, whatever the rule} \
    {*}$st_common -body {
        st_join room@muc.example.com
        st_closed
        st_propose room@muc.example.com/eve st-r1
        st_open
        st_propose room@muc.example.com/eve st-r2
        set out [list [st_ringing_sent] [st_events <Incoming>] \
            [llength [$::_client calls list]] [st_blocked]]
        st_propose friend@example.org/pc st-r3
        lappend out [st_ringing_sent] [st_events <Incoming>]
    } -result {0 0 0 {} 1 1}

# Someone the rule dropped messages from, a contact later (the user
# accepted their subscription request, here or on another device): their
# chat's newest archive page is asked for once, on a live stream, so what
# they wrote while a stranger shows (strangers.tcl dropped,
# rosterChanged). Until 1.2.14 nothing asked again, and the chat stayed
# empty with no word that they had written (the MAM fuzzer's
# r_stranger_then_added).
test strangers-admitted-later-fetches-what-was-dropped \
    {a stranger dropped from the archive and live, then pushed into the roster at both, has their chat's archive asked for once; a contact never dropped is not asked for; the JID is kept until the answer} \
    {*}$st_common -body {
        st_closed
        # The session's first walk brings Carol's message; Dave writes live.
        $::_client conn configure -bound-jid $::acc/res
        $::_client conn fire_ready 0
        foreach stanza [$::_client conn get_written] {
            if {[xsearch $stanza query -ns urn:xmpp:mam:2] ne ""} { set iq $stanza }
        }
        set qid [xsearch $iq query -ns urn:xmpp:mam:2 -get @queryid]
        set rn [st_mam_at a1 carol@example.org/pc $::acc "hi, it's Carol" \
            [clock format [expr {[tacky::clock seconds] - 3600}] -format %Y-%m-%dT%H:%M:%SZ -timezone :UTC]]
        dict set rn attrs queryid $qid
        $::_client mam onResultMessage [j message -from $::acc { j #as-is $rn }]
        $::_client iq feed [j iq -type result -id [dict get $iq attrs id] {
            j fin -ns urn:xmpp:mam:2 -complete true {
                j set -ns http://jabber.org/protocol/rsm { j first -body a1; j last -body a1 }
            }
        }]
        update
        st_feed dave@example.org/pc {j body -body "dave here"}
        set held [lsort [$::_client message StrangerDropped list]]
        set before [llength [$::_client conn get_written]]
        foreach who {carol@example.org erin@example.org carol@example.org} {
            $::_client conn feed [j iq -type set -id push-$who {
                j query -ns jabber:iq:roster { j item -jid $who -subscription both }
            }]
        }
        set asked {}
        foreach stanza [lrange [$::_client conn get_written] $before end] {
            set q [lindex [xsearch $stanza query -ns urn:xmpp:mam:2] 0]
            if {$q eq ""} continue
            foreach f [xsearch $q x field] {
                if {[xsearch $f -get @var] eq "with"} { lappend asked [xsearch $f value -get body] }
            }
        }
        list $held $asked [$::_client message StrangerDropped list]
    } -result {{carol@example.org dave@example.org} carol@example.org {carol@example.org dave@example.org}}

# A stranger's chat opened while the rule holds (finding 103): the page of
# our archive asked for that chat alone is held back as the walk's results
# are, and read once the user says yes.
# The unanswered queries `with` $jid, each answered by $pages in turn, {results complete}.
proc st_with_answer {jid pages} {
    set n 0
    while {[llength $pages]} {
        update
        set iq ""
        foreach s [$::_client conn get_written] {
            if {[xsearch $s query -ns urn:xmpp:mam:2] eq "" || [tacky_mam_answered $s]
                    || $jid ni [xsearch $s query x field value -gather body]} continue
            set iq $s
        }
        if {$iq eq ""} break
        set pages [lassign $pages page]
        incr n
        tacky_mam_answer $iq {*}$page
    }
    update
    return $n
}
proc st_history {chat} {
    set ::st_got -
    $::_client message history -chat $chat -before "" -limit 50 -command {set ::st_got}
}
proc st_said {chat} { lmap r [$::_client message messagestore rows $chat] { if {[dict get $r kind] ne "message"} continue; dict get $r body } }
proc st_walked {} {
    $::_client conn configure -bound-jid $::acc/res
    $::_client conn fire_ready 0
    tacky_mam_answer [tacky_account_query] {} true
    update
}
set EVE eve@example.org
foreach {name yes} {
    contact {$::_client conn feed [j iq -type set -id p1 { j query -ns jabber:iq:roster { j item -jid $::EVE -subscription from } }]}
    asked {$::_client conn feed [j iq -type set -id p1 { j query -ns jabber:iq:roster { j item -jid $::EVE -subscription none -ask subscribe } }]}
    written-to {$::_client omemo set_enabled -jid $::EVE -value 0; $::_client message send -chat $::EVE -body "who is this?"}
} {
    test strangers-opening-the-chat-shows-nothing-until-the-yes-$name \
        "the chat of a stranger opened, a jump into it, a search and a message fetched by its id file nothing of theirs and place no hole; the yes ($name) reads it all once" \
        {*}$st_common -body [string map [list @YES@ $yes] {
            st_closed
            st_walked
            set theirs [list [st_mam_at e1 $EVE/pc $::acc one 2024-01-01T00:01:00Z] [st_mam_at e2 $EVE/pc $::acc two 2024-01-01T00:02:00Z]]
            st_history $EVE
            set asked [st_with_answer $EVE [list [list $theirs true]]]
            set out [list $asked $::st_got]
            set ::st_goto -
            $::_client message goto -chat $EVE -date 1704067200000000 -source remote -command {set ::st_goto}
            st_with_answer $EVE [list [list $theirs true]]
            lappend out [dict get $::st_goto messages]
            set ::st_fetched -
            $::_client message pages OnFetchById $EVE e2 {set ::st_fetched} [dict create messages [lrange $theirs 1 1]]
            lappend out $::st_fetched [$::_client message searches ingest $EVE [dict create messages $theirs]] \
                [llength [$::_client message messagestore rows $EVE]]
            @YES@
            lappend out [st_with_answer $EVE [list [list $theirs true] [list $theirs true]]] \
                [lrange [st_said $EVE] 0 1] [$::_client message StrangerDropped list]
        }] -result {1 {} {} 0 {} 0 1 {one two} {}}
}

test strangers-opening-a-chat-the-archive-shows-we-wrote-in \
    {a page that is all theirs is no proof: the older one shows our message, and the chat is read as it was asked for; so is one whose words are here already} \
    {*}$st_common -body {
        st_closed
        st_walked
        set new [list [st_mam_at b2 bob@example.org/pc $::acc two 2024-01-01T00:02:00Z]]
        set old [list [st_mam_at b1 $::acc/phone bob@example.org one 2024-01-01T00:01:00Z]]
        st_history bob@example.org
        set asked [st_with_answer bob@example.org [list [list $new false] [list $old true] [list $new true]]]
        set out [list $asked [st_said bob@example.org] [llength $::st_got]]
        st_open
        st_feed dan@example.org/pc {j body -body hi}
        st_closed
        $::_client message history -chat dan@example.org -limit 50 -command {set ::st_got} \
            -before [dict get [lindex [$::_client message messagestore rows dan@example.org] 0] timestamp]
        st_with_answer dan@example.org [list [list [list [st_mam_at d1 dan@example.org/pc $::acc before 2024-01-01T00:01:00Z]] true]]
        lappend out [st_said dan@example.org]
    } -result {3 two 1 {before hi}}

# After the yes every line the rule held back is there (finding 104). The
# stranger's lines go live, dropped, and into the archive below as the server
# keeps them; pages of three.
proc st_wrote {n args} {
    set us [tacky::clock microseconds]
    set msg [j message -type chat -from $::EVE/pc -to $::acc -id line$n { j body -body $n; foreach a $args { j #as-is $a } }]
    lappend ::st_archive line$n $us $msg
    if {[$::_client message info vars Live] ne "" && [set [$::_client message info vars Live]]} {
        $::_client conn feed [dict replace $msg children [concat [dict get $msg children] \
            [list [j stanza-id -ns urn:xmpp:sid:0 -id line$n -by $::acc]]]]
    }
    after 2
}
proc st_sign_in {} {
    $::_client conn configure -bound-jid $::acc/res
    $::_client conn fire_ready 0
    tacky_mam_serve $::st_archive
}
# Another process on the same store.
proc st_forgets {} {
    set [$::_client message strangers info vars Admitted] {}
    foreach v {Dropped Taken Asking} { set [$::_client message strangers info vars $v] {} }
    set [$::_client message strangers info vars Read] 0
}
proc st_look {} { st_history $::EVE; tacky_mam_serve $::st_archive }
set st_yes [list contact {
    $::_client roster OnPush [j iq -type set -id p1 { j query -ns jabber:iq:roster { j item -jid $::EVE -subscription from } }]
} asked {
    $::_client roster OnPush [j iq -type set -id p1 { j query -ns jabber:iq:roster { j item -jid $::EVE -subscription none -ask subscribe } }]
} word {
    $::_client omemo set_enabled -jid $::EVE -value 0
    $::_client message send -chat $::EVE -body mine
}]
foreach {name what steps} {
    not-opened "a chat not opened" {
        st_sign_in; foreach n {1 2 3 4 5 6 7} { st_wrote $n }
        YES
    }
    opened "a chat opened between their lines and after them" {
        st_sign_in; foreach n {1 2} { st_wrote $n }
        st_look; foreach n {3 4 5 6} { st_wrote $n }; st_look; st_wrote 7
        YES; st_look
    }
    rows-here "a chat that has their first lines, let in then" {
        st_open; st_sign_in; foreach n {1 2} { st_wrote $n }
        st_closed; foreach n {3 4 5 6 7} { st_wrote $n }; st_look
        YES; st_look
    }
    newer-row "a chat with a line let in after the dropped ones" {
        st_sign_in; foreach n {1 2 3 4 5} { st_wrote $n }
        st_open; foreach n {6 7} { st_wrote $n }; st_closed
        YES
    }
    away "lines the walk dropped, the chat opened" {
        foreach n {1 2 3 4} { st_wrote $n }
        st_sign_in; st_look; foreach n {5 6 7} { st_wrote $n }
        YES
    }
    offline "the yes with no connection, a restart after it" {
        st_sign_in; foreach n {1 2 3 4 5} { st_wrote $n }
        $::_client conn fire_disconnect gone
        foreach n {6 7} { st_wrote $n }
        YES; st_forgets; st_sign_in
    }
    link-lost "the link lost after the first page, a restart" {
        st_sign_in; foreach n {1 2 3 4 5 6 7} { st_wrote $n }
        YES1
        $::_client conn fire_disconnect gone
        st_forgets; st_sign_in
    }
} {
    foreach {how yes} $st_yes {
        test strangers-yes-brings-every-line-$name-$how \
            "$what: after the yes ($how) every line is there, each once, in order, and nobody is remembered as dropped" \
            {*}$st_common -body [string map [list STEPS $steps @YES@ [list $yes]] {
                st_closed
                set ::st_archive {}
                set saved $::tacky_message::ForwardPageMax
                set ::tacky_message::ForwardPageMax 3
                try {
                    set yes @YES@
                    eval [string map [list YES1 "eval \$yes; tacky_mam_serve \$::st_archive 1" YES "eval \$yes; tacky_mam_serve \$::st_archive"] {STEPS}]
                } finally { set ::tacky_message::ForwardPageMax $saved }
                list [lmap b [st_said $EVE] { if {$b eq "mine"} continue; set b }] [$::_client message StrangerDropped list]
            }] -result {{1 2 3 4 5 6 7} {}}
    }
}

test strangers-an-archived-error-of-theirs-is-no-yes \
    {a stranger's chat opened, its page holding a stanza of type error from them among their lines: the page is held back as without it, and they stay remembered} \
    {*}$st_common -body {
        st_closed
        set ::st_archive {}
        st_sign_in
        foreach n {1 2} { st_wrote $n }
        lappend ::st_archive err1 [tacky::clock microseconds] \
            [j message -type error -from $::EVE/pc -to $::acc -id err1 {
                j error -type cancel { j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }]
        after 2
        st_wrote 3
        st_look
        list [st_said $::EVE] [expr {$::EVE in [$::_client message StrangerDropped list]}]
    } -result {{} 1}

test strangers-an-archived-error-of-theirs-is-not-filed \
    {catch-up stores no archived stanza of type error with a body from a stranger, and remembers them; one from somebody we wrote to passes the rule as their other lines do} \
    {*}$st_common -body {
        st_closed
        proc st_error {id from} {
            set r [st_mam_at $id $from $::acc "read me" 2024-01-01T00:02:00Z]
            dict set r children [lmap f [dict get $r children] {
                dict set f children [lmap m [dict get $f children] {
                    if {[dict get $m tag] eq "message"} { dict set m attrs type error }
                    set m
                }]
                set f
            }]
        }
        set theirs [st_error e1 eve@example.org/pc]
        set known [st_error e2 bob@example.org/pc]
        tacky_catchup_run [dict create complete 1 messages [list $theirs \
            [st_mam_at e3 $::acc/phone bob@example.org "hi bob" 2024-01-01T00:01:00Z]]]
        list [llength [$::_client message messagestore rows eve@example.org]] [$::_client message StrangerDropped list] \
            [lmap r [list $theirs $known] {
                set m [xsearch $r forwarded -ns urn:xmpp:forward:0 message -get node]
                set b [jid bare [xsearch $m -get @from]]
                $::_client message ArchiveStrangerBlocked $b $b $m
            }]
    } -result {0 eve@example.org {1 0}}

test strangers-a-gateway-subscribed-later-brings-its-users-lines \
    {what a gateway's user wrote before we were subscribed to the gateway is read after the next walk, as anybody's who is no stranger any more; what a room relayed while it was unknown is not asked for once it is ours} \
    {*}$st_common -body {
        st_closed
        set ::st_archive {}
        set eve $::EVE
        set ::EVE 5@gw.example.org
        try {
            st_sign_in
            foreach n {1 2} { st_wrote $n }
            st_feed room@conf.example.org {j body -body "a notice"}
            set out [list [st_said $::EVE] [lsort [$::_client message StrangerDropped list]]]
            $::_client roster StoreItem [j item -jid gw.example.org -subscription both]
            $::_client bookmarks StoreItem room@conf.example.org [j item -id room@conf.example.org { j conference -ns urn:xmpp:bookmarks:1 -name R }]
            $::_client conn fire_disconnect gone
            st_sign_in
            lappend out [st_said $::EVE] [$::_client message StrangerDropped list]
        } finally { set ::EVE $eve }
        set out
    } -result {{} {5@gw.example.org room@conf.example.org} {1 2} room@conf.example.org}

test strangers-yes-from-an-older-build-reads-the-newest-page \
    {a JID kept with no stamp: the newest page is asked, a hole under it when there is more} \
    {*}$st_common -body {
        st_closed
        set ::st_archive {}
        foreach n [lseq 1 60] { st_wrote $n }
        [$::_client store] commit [list [::tacky::core::storage::op_module_put_text [$::_client account_id] message stranger_dropped [list $EVE]]]
        # (its walk past them)
        $::_client conn configure -bound-jid $::acc/res
        $::_client conn fire_ready 0
        tacky_mam_answer [tacky_account_query] {} true
        eval [dict get $st_yes contact]
        tacky_mam_serve $::st_archive
        set said [st_said $EVE]
        list [llength $said] [lindex $said 0] [lindex $said end] [$::_client message StrangerDropped list] \
            [llength [lmap r [$::_client message messagestore rows $EVE] { if {[dict get $r kind] ne "hole"} continue; set r }]]
    } -result {50 11 60 {} 1}

# The rule that cannot be asked, or its setting read: nobody is let in by a
# failure, a contact is still heard, and what was kept out is read later.
proc st_broken {on} {
    if {$on} {
        oo::objdefine $::_client.roster method subscription {args} { error "disk I/O error" }
    } else { oo::objdefine $::_client.roster deletemethod subscription }
}

test strangers-a-rule-that-fails-lets-nobody-in \
    {the roster cannot be read: a line of somebody not known is not shown and not told as a stranger's, a call does not ring, a file offer, a sealed message, an invitation and a CAPTCHA are not taken, a request is asked about; a contact the roster named before is heard} \
    {*}$st_common -body {
        st_closed
        st_roster_fetched
        $::_client roster StoreItem [j item -jid ann@example.org -subscription both]
        st_feed ann@example.org/pc {j body -body before}
        set msg [j message -type chat -from eve@example.org/pc]
        st_broken 1
        try {
            st_feed ann@example.org/pc {j body -body during}
            st_feed eve@example.org/pc {j body -body hi}
            set out [list [st_rows ann@example.org] [st_rows eve@example.org] [st_blocked]]
            $::_client conn clear
            st_propose eve@example.org/pc s1
            lappend out [st_ringing_sent] [st_events <Incoming>] \
                [tacky_stranger $::_client eve@example.org $msg 1] \
                [$::_client.omemo.incoming StrangerBlocked eve@example.org $msg] \
                [$::_client muc StrangerFrom eve@example.org/pc $msg] \
                [$::_client captcha StrangerBlocked eve@example.org/pc $msg] \
                [tacky_stranger $::_client ann@example.org $msg 1 1]
        } finally { st_broken 0 }
        lappend out [$::_client message StrangerDropped list]
    } -result {2 0 {} 0 0 1 1 1 1 0 eve@example.org}

test strangers-what-a-failure-kept-out-is-read-after-the-next-walk \
    {two lines of somebody we wrote to, dropped while the rule could not be asked, are read from the archive once it can} \
    {*}$st_common -body {
        st_closed
        set ::st_archive {}
        st_sign_in
        $::_client message messagestore store [list [dict create timestamp 1000000 chat_jid $EVE \
            from_jid $acc body mine own_id o1 server_id s0]]
        st_broken 1
        try { foreach n {1 2} { st_wrote $n } } finally { st_broken 0 }
        set out [list [st_said $EVE] [$::_client message StrangerDropped list]]
        $::_client message AskAdmitted
        tacky_mam_serve $::st_archive
        lappend out [st_said $EVE] [$::_client message StrangerDropped list]
    } -result {mine eve@example.org {mine 1 2} {}}

test strangers-a-contact-gone-from-the-roster-is-no-contact-by-memory \
    {the memory of who is a contact, which a failure falls back on, goes with the roster's next word} \
    {*}$st_common -body {
        st_closed
        st_roster_fetched
        set msg [j message -type chat -from ann@example.org/pc]
        set out {}
        foreach sub {both none} {
            $::_client roster StoreItem [j item -jid ann@example.org -subscription $sub]
            lappend out [$::_client message StrangerBlocked ann@example.org $msg]
            st_broken 1
            try { lappend out [$::_client message StrangerBlocked ann@example.org $msg] } finally { st_broken 0 }
        }
        set out
    } -result {0 0 1 1}

test strangers-a-door-that-cannot-be-read-is-as-it-was \
    {messages_from_strangers and calls_from_strangers unreadable: as each was read last, and shut when none was; the installation's open door does not stand in for an account's that cannot be read} \
    {*}$st_common -body {
        set msg [j message -type chat -from eve@example.org/pc]
        set both {{} { list [$::_client message StrangerBlocked eve@example.org $::st_msg] [$::_client message CallStrangerBlocked eve@example.org $::st_msg] }}
        set ::st_msg $msg
        st_open
        set out {}
        foreach {messages calls} {"" "" 1 0 0 1} {
            foreach {k v} [list messages_from_strangers $messages calls_from_strangers $calls] {
                $::_client setting set -key $k -value $v
            }
            if {$messages ne ""} { apply $both }
            oo::objdefine $::_client.setting method get {args} { error "disk I/O error" }
            try { lappend out [apply $both] } finally { oo::objdefine $::_client.setting deletemethod get }
        }
        set out
    } -result {{1 1} {0 1} {1 0}}

# StrangerDropped under a flood (FL-REVIEW M4): the list is read from the
# store once and written only when a JID joins it; a JID already held moves
# to the newest end in memory, no write; at most StrangerDroppedPerHour new
# JIDs are taken in an hour, so a flood from rotating JIDs neither pushes
# out the one who wrote before it nor writes the store per stanza.
proc st_dropped_stored {} {
    [$::_client store] module_get_text [$::_client account_id] message stranger_dropped
}
# Runs $body; {commits reads}: the store commits and the module_get_text
# reads of StrangerDropped's key it made.
proc st_count_store {body} {
    set st [$::_client store]
    set ::st_count {0 0}
    set tr [list apply {{cmd op} {
        switch -- [lindex $cmd 1] {
            commit { lset ::st_count 0 [expr {[lindex $::st_count 0] + 1}] }
            module_get_text {
                if {[lindex $cmd end] eq "stranger_dropped"} {
                    lset ::st_count 1 [expr {[lindex $::st_count 1] + 1}]
                }
            }
        }
    }}]
    trace add execution $st enter $tr
    try {
        uplevel 1 $body
    } finally {
        trace remove execution $st enter $tr
    }
    return $::st_count
}

test strangers-dropped-list-is-written-on-change-only \
    {a stranger's repeated stanzas read the list from the store once and write it once per new JID; a JID already held moves to the newest end without a write} \
    {*}$st_common -body {
        st_closed
        set n [st_count_store {
            foreach i {1 2 3 4 5} { st_feed carol@example.org/pc [list j body -body "hi $i"] }
            st_feed dave@example.org/pc {j body -body "dave"}
            st_feed carol@example.org/pc {j body -body "again"}
        }]
        list $n [$::_client message StrangerDropped list] [st_dropped_stored]
    } -result {{2 1} {dave@example.org carol@example.org} {carol@example.org dave@example.org}}

test strangers-dropped-flood-keeps-who-wrote-before-it \
    {a flood from rotating JIDs is remembered up to the hour's cap and no further: the stranger who wrote before it is kept, the store written once per JID taken} \
    {*}$st_common -body {
        st_closed
        st_feed carol@example.org/pc {j body -body "hi, it's Carol"}
        set n [st_count_store {
            for {set i 0} {$i < 300} {incr i} {
                st_feed spam$i@example.net/x {j body -body "buy now"}
            }
        }]
        set l [$::_client message StrangerDropped list]
        list $n [llength $l] [lindex $l 0] [expr {$l eq [st_dropped_stored]}]
    } -result {{31 0} 32 carol@example.org 1}

# What no case held before the rule got a part of its own (2026-12-25): a
# line of the code changed went past every suite.
proc st_ago {secs} { clock format [expr {[tacky::clock seconds] - $secs}] -format %Y-%m-%dT%H:%M:%SZ -timezone :UTC }
proc st_holes {chat} { llength [lmap r [$::_client message messagestore rows $chat] { if {[dict get $r kind] ne "hole"} continue; set r }] }
# The archive queries `with` JID written so far.
proc st_asked_with {jid} {
    llength [lmap s [$::_client conn get_written] {
        if {[xsearch $s query -ns urn:xmpp:mam:2] eq "" || $jid ni [xsearch $s query x field value -gather body]} continue
        set s
    }]
}
proc st_since {jid} { $::_client message StrangerDropped since $jid }

test strangers-held-lines-are-bounded-and-each-run-s-own \
    {of what one run drops StrangerHeldMax lines are held for a later page that shows we wrote to their sender, and handed over once; what a run that broke off held is not the next one's} \
    {*}$st_common -body {
        st_closed
        set saved $::tacky_message::StrangerHeldMax
        set ::tacky_message::StrangerHeldMax 2
        try {
            $::_client conn configure -bound-jid $::acc/res
            $::_client conn fire_ready 0
            set page {}
            foreach n {1 2 3} { lappend page [st_mam_at b$n bob@example.org/pc $::acc $n 2024-01-01T00:0$n:00Z] }
            tacky_mam_answer [tacky_account_query] $page false
            $::_client message HoldStranger eve@example.org x
            set out [list [llength [$::_client message TakeStrangerHeld {bob@example.org eve@example.org}]] \
                [llength [$::_client message TakeStrangerHeld bob@example.org]]]
            # Bob's again, and the link goes before the page below is read.
            set held [$::_client message strangers info vars Held]
            dict set $held n 0
            $::_client message HoldStranger bob@example.org [lindex $page 0]
            $::_client conn fire_disconnect gone
            $::_client conn fire_ready 0
            lappend out [llength [$::_client message TakeStrangerHeld bob@example.org]]
            $::_client message HoldStranger eve@example.org [lindex $page 1]
            lappend out [dict keys [dict get [set $held] held]] [dict get [set $held] n]
        } finally { set ::tacky_message::StrangerHeldMax $saved }
        set out
    } -result {2 0 0 eve@example.org 1}

test strangers-the-first-session-s-moment-is-kept \
    {when the account's first session came up is written once and read by the next process; of what the first walk reads, only what is stamped before it is history} \
    {*}$st_common -body {
        set v [$::_client message info vars FirstUpUs]
        $::_client message NoteFirstUp
        set first [set $v]
        after 5
        set $v ""
        $::_client message NoteFirstUp
        set walk [$::_client message accountwalk info vars FirstWalkRun]
        set was [set $walk]
        set out [list [expr {[string is entier -strict $first] && [set $v] eq $first}]]
        foreach run {"" 7} {
            set $walk $run
            foreach s {-3600 3600} { lappend out [$::_client message BeforeFirstUp [FormatTimestampISO [expr {$first + $s * 1000000}]]] }
        }
        set $walk $was
        set out
    } -result {1 0 0 1 0}

test strangers-archived-private-message-passes-by-its-room \
    {catch-up stores a private message of a room we have bookmarked and are not in, and drops one of a room nobody knows} \
    {*}$st_common -body {
        st_closed
        $::_client bookmarks StoreItem known@conf.example.org [j item -id known@conf.example.org { j conference -ns urn:xmpp:bookmarks:1 -name K }]
        set page {}
        foreach room {known unknown} {
            set r [st_mam p-$room $room@conf.example.org/Bob "psst"]
            dict set r children [lmap f [dict get $r children] {
                dict set f children [lmap m [dict get $f children] {
                    if {[dict get $m tag] eq "message"} { dict lappend m children [j x -ns http://jabber.org/protocol/muc#user] }
                    set m
                }]
                set f
            }]
            lappend page $r
        }
        tacky_catchup_run [dict create complete 1 messages $page]
        list [st_rows known@conf.example.org/Bob] [st_rows unknown@conf.example.org/Bob] [st_rows unknown@conf.example.org]
    } -result {1 0 0}

test strangers-our-own-chat-is-read-as-any \
    {the page asked for the chat with ourselves is no stranger's} \
    {*}$st_common -body {
        st_closed
        st_walked
        st_history $::acc
        st_with_answer $::acc [list [list [list [st_mam_at n1 $::acc/phone $::acc "a note" 2024-01-01T00:01:00Z]] true]]
        list [st_said $::acc] [$::_client message StrangerDropped list]
    } -result {{{a note}} {}}

test strangers-a-gateway-s-word-in-an-older-page-opens-the-chat \
    {a chat whose newest page is a mail gateway's stranger's is read as it was asked for once an older page has a mail that says its sender is a contact} \
    {*}$st_common -body {
        st_closed
        st_walked
        $::_client roster StoreItem [j item -jid mail.example.org -subscription both]
        set who carol%example.com@mail.example.org
        proc st_mail {id stamp args} {
            set r [st_mam_at $id carol%example.com@mail.example.org $::acc $id $stamp]
            dict set r children [lmap f [dict get $r children] {
                dict set f children [lmap m [dict get $f children] {
                    if {[dict get $m tag] eq "message"} { dict lappend m children [j mail -ns https://ns.another.im/mail/0 {*}$args] }
                    set m
                }]
                set f
            }]
        }
        set new [list [st_mail m2 2024-01-01T00:02:00Z]]
        set old [list [st_mail m1 2024-01-01T00:01:00Z -contact true]]
        st_history $who
        list [st_with_answer $who [list [list $new false] [list $old true] [list $new true]]] [st_said $who]
    } -result {3 m2}

test strangers-a-page-held-back-is-remembered-from-its-first-line \
    {the stamp kept with a JID whose chat was opened is the oldest of the page's, whatever the order; a line dropped with an earlier stamp moves it back and is written, a later one does neither; the next process reads JID and stamp} \
    {*}$st_common -body {
        st_closed
        st_walked
        st_history $EVE
        st_with_answer $EVE [list [list [list [st_mam_at e1 $EVE/pc $::acc one 2024-01-01T01:00:00Z] \
            [st_mam_at e2 $EVE/pc $::acc two 2024-01-01T02:00:00Z]] true]]
        set at [ParseTimestamp 2024-01-01T01:00:00Z]
        set out [expr {([st_since $EVE] - $at) / 1000000}]
        st_forgets
        lappend out [expr {([st_since $EVE] - $at) / 1000000}]
        foreach s {7200 -3600} {
            set n [st_count_store { $::_client message StrangerDropped add $EVE [expr {$at + $s * 1000000}] }]
            lappend out [lindex $n 0] [expr {([st_since $EVE] - $at) / 1000000}]
        }
        # A JID an older build kept has no stamp: a dropped line gives it none
        # (what came before it is not known), an opened chat's page does.
        $::_client message StrangerDropped keep dan@example.org ""
        foreach op {add keep} { $::_client message StrangerDropped $op dan@example.org $at; lappend out [expr {[st_since dan@example.org] eq $at}] }
        set out
    } -result {0 0 0 0 1 -3600 0 1}

test strangers-an-opened-chat-is-looked-back-in-so-many-pages \
    {MaxFillPages pages of a stranger's chat are asked for, the newest held back among them, and no more; an error and a call cancelled meanwhile end it, the first with an answer} \
    {*}$st_common -body {
        st_closed
        st_walked
        set saved $::tacky_message::MaxFillPages
        set ::tacky_message::MaxFillPages 3
        try {
            set pages {}
            foreach n {9 8 7 6 5 4} { lappend pages [list [list [st_mam_at e$n $EVE/pc $::acc $n 2024-01-01T00:0$n:00Z]] false] }
            st_history $EVE
            set out [list [st_with_answer $EVE $pages] $::st_got]
            # The older page fails.
            st_history $EVE
            st_with_answer $EVE [lrange $pages 0 0]
            set iq [tacky_mam_last]
            tacky_mam_fail $iq
            update
            lappend out $::st_got
            # The host lets the call go.
            set ::st_got -
            set ::st_err {}
            $::_client message history -chat $EVE -before "" -limit 50 -tag t1 -command {set ::st_got} -onerror {lappend ::st_err}
            st_with_answer $EVE [lrange $pages 0 0]
            $::_client message cancel -tag t1
            set before [st_asked_with $EVE]
            st_with_answer $EVE [lrange $pages 1 1]
            lappend out $::st_got $::st_err [expr {[st_asked_with $EVE] - $before}]
        } finally { set ::tacky_message::MaxFillPages $saved }
        set out
    } -result {3 {} {} - cancelled 0}

test strangers-the-yes-asks-when-there-is-somebody-to-ask \
    {nothing is asked of the archive for one let in while there is no stream, nor of an account with no archive; the JID stays remembered} \
    {*}$st_common -body {
        st_closed
        st_walked
        st_feed $EVE/pc {j body -body one}
        set archive [$::_client message accountwalk info vars AccountArchive]
        set was [set $archive]
        set $archive 0
        $::_client message AskDropped $EVE
        update
        set out [st_asked_with $EVE]
        set $archive $was
        $::_client conn fire_disconnect gone
        $::_client message AskDropped $EVE
        update
        lappend out [dict size [set [$::_client message strangers info vars Asking]]] [$::_client message StrangerDropped list]
    } -result {0 0 eve@example.org}

test strangers-an-answer-that-failed-is-asked-again \
    {what was dropped did not come (an error): the JID stays, and the next yes asks again; an answer to a question of an earlier stream files nothing} \
    {*}$st_common -body {
        st_closed
        st_walked
        st_feed $EVE/pc {j body -body one}
        $::_client message AskDropped $EVE
        update
        tacky_mam_fail [tacky_mam_last]
        update
        set out [list [st_asked_with $EVE] [$::_client message StrangerDropped list]]
        $::_client message AskDropped $EVE
        update
        lappend out [st_asked_with $EVE]
        set page [dict create complete 1 last e1 messages [list [st_mam_at e1 $EVE/pc $::acc one [st_ago 5]]]]
        $::_client message strangers Answered $EVE 999 {-start x} 1 0 $page
        lappend out [st_said $EVE] [$::_client message StrangerDropped list]
    } -result {1 eve@example.org 2 {} eve@example.org}

test strangers-more-than-the-pages-of-one-yes-comes-after-the-next-walk \
    {of more lines than DroppedPagesMax pages hold the rest leaves a hole and the JID remembered from there; the next sign-in brings it, and each time the host is told how many came} \
    {*}$st_common -body {
        st_closed
        set ::st_archive {}
        set knobs {ForwardPageMax DroppedPagesMax DroppedMarginUs}
        set saved [lmap k $knobs { set ::tacky_message::$k }]
        foreach k {ForwardPageMax DroppedPagesMax} v {3 2} { set ::tacky_message::$k $v }
        proc st_done {} { lmap e $::_emitted { if {[lindex $e 1] ne "<CatchupDone>" || [dict getdef [lrange $e 2 end] -jid ""] ne $::EVE} continue; dict get [lrange $e 2 end] -count } }
        try {
            st_sign_in
            foreach n [lseq 1 10] { st_wrote $n }
            eval [dict get $st_yes contact]
            tacky_mam_serve $::st_archive
            set out [list [st_said $EVE] [st_holes $EVE] [$::_client message StrangerDropped list] [st_done]]
            $::_client conn fire_disconnect gone
            # (no margin now: the lines here are milliseconds apart)
            set ::tacky_message::DroppedMarginUs 0
            st_sign_in
            lappend out [st_said $EVE] [st_holes $EVE] [$::_client message StrangerDropped list]
        } finally { foreach k $knobs v $saved { set ::tacky_message::$k $v } }
        set out
    } -result {{1 2 3 4 5 6} 1 eve@example.org 6 {1 2 3 4 5 6 7 8 9 10} 0 {}}

test strangers-the-list-of-the-dropped-is-held-to-its-size-and-its-hour \
    {the list gives up who was dropped least recently past StrangerDroppedMax; a full hour takes one more only where the user opened the chat; an hour later anyone's is taken again} \
    {*}$st_common -body {
        st_closed
        set knobs {StrangerDroppedMax StrangerDroppedPerHour}
        set saved [lmap k $knobs { set ::tacky_message::$k }]
        foreach k $knobs v {3 4} { set ::tacky_message::$k $v }
        try {
            foreach who {a b c a d e} { $::_client message StrangerDropped add $who@example.org 5 }
            set out [list [$::_client message StrangerDropped list]]
            $::_client message StrangerDropped keep f@example.org 5
            lappend out [$::_client message StrangerDropped list]
            set taken [$::_client message strangers info vars Taken]
            set $taken [lmap t [set $taken] { expr {$t - 3600} }]
            $::_client message StrangerDropped add g@example.org 5
            lappend out [$::_client message StrangerDropped list] [llength [set $taken]]
        } finally { foreach k $knobs v $saved { set ::tacky_message::$k $v } }
        set out
    } -result {{c@example.org a@example.org d@example.org} {a@example.org d@example.org f@example.org} {d@example.org f@example.org g@example.org} 1}

test strangers-a-whole-roster-looks-at-everyone-dropped \
    {a contact taken off the roster has nothing asked; a roster read whole has every JID remembered looked at} \
    {*}$st_common -body {
        st_closed
        st_walked
        foreach who [list $EVE dan@example.org] { st_feed $who/pc {j body -body one} }
        $::_client roster StoreItem [j item -jid $EVE -subscription both]
        $::_client message strangers rosterChanged -action remove -jid $EVE
        set out [st_asked_with $EVE]
        $::_client message strangers rosterChanged -action clear -jid ""
        lappend out [st_asked_with $EVE] [st_asked_with dan@example.org]
    } -result {0 1 0}

test strangers-the-domains-named-for-the-call-tier-are-the-rule-s \
    {KnownDomains names the listed services, the roster's bare domains and the services of rooms bookmarked and subscribed to, no user's own domain; each is known to the rule, a room only subscribed to included} \
    {*}$st_common -body {
        st_listed listed.example.org
        $::_client roster StoreItem [j item -jid gw.example.org -subscription none]
        $::_client roster StoreItem [j item -jid carol@people.example.org -subscription both]
        $::_client bookmarks StoreItem book@rooms.example.org [j item -id book@rooms.example.org { j conference -ns urn:xmpp:bookmarks:1 -name B }]
        oo::objdefine $::_client method muc {args} {
            if {[lindex $args 0] eq "SubscribedRooms"} { return sub@channels.example.org }
            next {*}$args
        }
        try {
            set out [$::_client message KnownDomains]
            lappend out {*}[lmap d {listed.example.org gw.example.org people.example.org rooms.example.org channels.example.org} { $::_client message KnownDomain $d }]
        } finally { oo::objdefine $::_client deletemethod muc }
        set out
    } -result {channels.example.org gw.example.org listed.example.org rooms.example.org 1 1 0 1 1}

test strangers-an-anonymous-account-has-no-roster-to-wait-for \
    {with the list of services in and no roster ever fetched, an anonymous account's rule decides about a domain; without the list it does not} \
    {*}$st_common -body {
        oo::objdefine $::_client method anonymous {} { return $::st_anon }
        set out {}
        try {
            set ::st_anon 1
            lappend out [$::_client message DomainsTold]
            $::_client search NoteListed {} 1
            foreach ::st_anon {0 1} { lappend out [$::_client message DomainsTold] }
        } finally { oo::objdefine $::_client deletemethod anonymous }
        set out
    } -result {0 0 1}

test strangers-only-a-message-of-ours-says-we-wrote \
    {of a page's own stanzas a body or a sealed one to somebody admits them; a receipt, a groupchat, a bounce and what somebody else wrote do not} \
    {*}$st_common -body {
        set n 0
        dict keys [$::_client message OwnRecipients [lmap {to type from body} {
            body@x.example chat user@test.example.com/a {j body -body hi}
            sealed@x.example chat user@test.example.com/a {j encrypted -ns urn:xmpp:omemo:2}
            receipt@x.example chat user@test.example.com/a {j received -ns urn:xmpp:receipts}
            room@x.example groupchat user@test.example.com/a {j body -body hi}
            bounce@x.example error user@test.example.com/a {j body -body hi}
            theirs@x.example chat eve@x.example/a {j body -body hi}
            Upper@X.example chat user@test.example.com/a {j body -body hi}
        } {
            j result -ns urn:xmpp:mam:2 -id r[incr n] {
                j forwarded -ns urn:xmpp:forward:0 { j message -from $from -to $to -type $type { eval $body } }
            }
        }] user@test.example.com]
    } -result {body@x.example sealed@x.example upper@x.example}

test strangers-a-call-from-an-unknown-domain-with-its-own-door \
    {calls_from_strangers "0" set: until a list of our services ever came an unknown domain's call is a stranger's though its message passes} \
    {*}$st_common -body {
        st_closed
        st_calls 0
        set call [j message -from bot.example.net { j propose -ns urn:xmpp:jingle-message:0 -id c1 }]
        list [$::_client message CallStrangerBlocked bot.example.net $call] [$::_client message StrangerBlocked bot.example.net $call]
    } -result {1 0}

test strangers-a-nick-names-only-who-sent-it \
    {the nick a one-to-one message carries is its sender's; one relayed by a room (muc#user), in a chat that is not the sender's, from a room we know, or of another type names nobody} \
    {*}$st_common -body {
        $::_client bookmarks StoreItem known@conf.example.org [j item -id known@conf.example.org { j conference -ns urn:xmpp:bookmarks:1 -name K }]
        lmap {chat from type more} {
            a@x.example a@x.example chat {}
            a@x.example a@x.example normal {}
            a@x.example a@x.example chat {j x -ns http://jabber.org/protocol/muc#user}
            b@x.example a@x.example chat {}
            known@conf.example.org known@conf.example.org chat {}
            a@x.example a@x.example headline {}
        } {
            $::_client message CarriedNick $chat $from [j message -from $from/r -type $type {
                j nick -ns http://jabber.org/protocol/nick -body " Ann "
                eval $more
            }]
        }
    } -result {Ann Ann {} {} {} {}}

test strangers-a-bounce-is-nobody-s-knock \
    {an error stanza is the answer to one of ours: its sender is no stranger for it} \
    {*}$st_common -body {
        st_closed
        lmap t {error chat} { $::_client message IsStranger $EVE [j message -type $t -from $EVE/pc] }
    } -result {0 1}

test strangers-a-mail-gateway-by-each-of-its-words \
    {a gateway is a mail gateway when the stanza is a mail, when it said so as a contact request was judged, and when our server's list of services has the feature; else it is any gateway} \
    {*}$st_common -body {
        set mail [j message -from x@a.example { j mail -ns https://ns.another.im/mail/0 }]
        set out [list [$::_client message MailGateway x@a.example] [$::_client message MailGateway x@a.example $mail]]
        $::_client roster OnGatewayInfo b.example {set ::st_gw yes} {set ::st_gw no} [j iq -type result -from b.example {
            j query -ns http://jabber.org/protocol/disco#info { j identity -category gateway -type smtp; j feature -var https://ns.another.im/mail/0 }
        }]
        lappend out [$::_client message MailGateway x@b.example]
        set [$::_client search info vars Services] [list {jid other.example features {}} \
            {jid c.example features https://ns.another.im/mail/0}]
        lappend out [$::_client message MailGateway x@c.example] [$::_client message MailGateway x@other.example]
    } -result {0 1 1 1 0}

# The account's call history read from the archive (calls.tcl
# ObserveSibling): a stranger's old call is no row with the call door shut.
proc st_archived {inner ageS} {
    set stamp [clock format [expr {[clock seconds] - $ageS}] \
        -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
    j result -ns urn:xmpp:mam:2 -id st[incr ::st_arc] {
        j forwarded -ns urn:xmpp:forward:0 {
            j delay -ns urn:xmpp:delay -stamp $stamp
            j #as-is $inner
        }
    }
}

test strangers-call-door-closed-files-no-archived-call \
    {with calls_from_strangers "0" an hour-old propose from a stranger and its retract, read from the archive, leave no row; open, a missed one} \
    {*}$st_common -body {
        st_calls 0
        set ns urn:xmpp:jingle-message:0
        foreach {sid} {st-h1} {
            $::_client calls ObserveArchive [list \
                [st_archived [j message -type chat -from stranger@example.org/pc -to $::acc {
                    j propose -ns $ns -id $sid { j description -ns urn:xmpp:jingle:apps:rtp:1 -media audio }
                }] 3620] \
                [st_archived [j message -type chat -from stranger@example.org/pc -to $::acc {
                    j retract -ns $ns -id $sid
                }] 3600]]
        }
        set shut [st_rows stranger@example.org]
        st_calls 1
        $::_client calls ObserveArchive [list \
            [st_archived [j message -type chat -from stranger@example.org/pc -to $::acc {
                j propose -ns $ns -id st-h2 { j description -ns urn:xmpp:jingle:apps:rtp:1 -media audio }
            }] 3620] \
            [st_archived [j message -type chat -from stranger@example.org/pc -to $::acc {
                j retract -ns $ns -id st-h2
            }] 3600]]
        list $shut [st_rows stranger@example.org]
    } -result {0 1}

# A fresh stream's catch-up reads its first archive page before the
# session's roster fetch answers (the Slint lane's rig, 2026-11-28): a
# propose from a contact added while this device was off the stream was
# judged on the roster as stored, a stranger's, and rang nowhere. Such a
# propose waits for the fetch (calls AwaitRoster, from <Ready>), and what
# comes after it waits behind it.
proc st_arc_propose {from sid {ageS 5}} {
    st_archived [j message -type chat -from $from -to $::acc {
        j propose -ns urn:xmpp:jingle-message:0 -id $sid {
            j description -ns urn:xmpp:jingle:apps:rtp:1 -media audio
        }
    }] $ageS
}

test strangers-call-archived-propose-waits-for-the-roster \
    {after a fresh <Ready>, an archived propose from a JID the stored roster does not list waits for the roster fetch; the fetch lists them as a contact and the call rings, with no <Blocked>} \
    {*}$st_common -body {
        st_closed
        $::_client calls AwaitRoster
        $::_client calls ObserveArchive [list [st_arc_propose new@example.org/pc st-r1]]
        set before [list [st_events <Incoming>] [st_blocked] [llength [$::_client calls list]]]
        $::_client roster StoreItem [j item -jid new@example.org -subscription both]
        $::_client emit roster <Changed> -action clear
        list $before [st_events <Incoming>] [st_blocked] [st_ringing_sent]
    } -result {{0 {} 0} 1 {} 1}

test strangers-call-held-propose-reads-what-came-behind-it-in-order \
    {a live retract that came while the archived propose waited for the roster is read after it: the call is missed, nothing left ringing} \
    {*}$st_common -body {
        st_closed
        $::_client calls AwaitRoster
        $::_client calls ObserveArchive [list [st_arc_propose new@example.org/pc st-r2]]
        $::_client conn feed [j message -type chat -from new@example.org/pc -to $::acc {
            j retract -ns urn:xmpp:jingle-message:0 -id st-r2
        }]
        $::_client roster StoreItem [j item -jid new@example.org -subscription both]
        $::_client emit roster <Changed> -action clear
        list [llength [$::_client calls list]] [st_blocked]
    } -result {0 {}}

test strangers-call-held-propose-is-judged-when-the-roster-never-comes \
    {no roster answer within ROSTER_WAIT_MS: the waiting propose is judged on the stored roster, a stranger's, and told as <Blocked>} \
    {*}$st_common -body {
        st_closed
        set wait $::tacky_calls::ROSTER_WAIT_MS
        set ::tacky_calls::ROSTER_WAIT_MS 50
        try {
            $::_client calls AwaitRoster
            $::_client calls ObserveArchive [list [st_arc_propose stranger@example.org/pc st-r3]]
            set before [st_blocked]
            after 300 {set ::st_tick 1}
            vwait ::st_tick
            list $before [st_events <Incoming>] [st_blocked]
        } finally {
            set ::tacky_calls::ROSTER_WAIT_MS $wait
        }
    } -result {{} 0 stranger@example.org}

test strangers-call-contact-propose-does-not-wait-for-the-roster \
    {a propose from a contact the stored roster lists rings at once, roster fetch or not} \
    {*}$st_common -body {
        st_closed
        $::_client roster StoreItem [j item -jid friend@example.org -subscription both]
        $::_client calls AwaitRoster
        $::_client calls ObserveArchive [list [st_arc_propose friend@example.org/pc st-r4]]
        list [st_events <Incoming>] [st_blocked]
    } -result {1 {}}
