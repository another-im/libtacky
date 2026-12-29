# Tests for tacky_disco: XEP-0030 disco#info and disco#items on demand, as the
# front end asks them (`disco info`, `disco items`).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set disco_common [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
} -bound-jid user@test.example.com/res]

set gw sip.test.example.com

test disco-info-identities-and-features {disco info asks disco#info and hands back every identity in order and the features sorted} \
    {*}$disco_common \
    -body {
        set ::got ""
        c.conn clear
        c disco info -jid $gw -command {apply {{d} { set ::got $d }}}
        set iq [lindex [c.conn get_written] end]
        c.conn feed [j iq -type result -id [xsearch $iq -get @id] -from $gw {
            j query -ns http://jabber.org/protocol/disco#info {
                j identity -category gateway -type sip -name Telephone
                j identity -category conference -type text -name "Conferences"
                j feature -var http://jabber.org/protocol/muc
                j feature -var http://jabber.org/protocol/commands
            }
        }]
        update idletasks
        list [xsearch $iq -get @type] [xsearch $iq -get @to] [xsearch $iq query -get @node] \
            [dict get $::got identities] [dict get $::got features]
    } -result {get sip.test.example.com {} {{category gateway type sip name Telephone lang {}} {category conference type text name Conferences lang {}}} {http://jabber.org/protocol/commands http://jabber.org/protocol/muc}}

test disco-info-with-a-node {-node rides on the query (XEP-0030 3.2)} \
    {*}$disco_common \
    -body {
        set ::got ""
        c.conn clear
        c disco info -jid $gw -node http://jabber.org/protocol/commands -command {apply {{d} { set ::got $d }}}
        set iq [lindex [c.conn get_written] end]
        c.conn feed [j iq -type result -id [xsearch $iq -get @id] -from $gw {
            j query -ns http://jabber.org/protocol/disco#info -node http://jabber.org/protocol/commands {
                j identity -category automation -type command-list
            }
        }]
        update idletasks
        list [xsearch $iq query -get @node] [dict get $::got identities] [dict get $::got features]
    } -result {http://jabber.org/protocol/commands {{category automation type command-list name {} lang {}}} {}}

test disco-info-of-a-service-is-asked-once-a-session {a service's answer serves the next question, after the event loop is idle, for an hour; a node's own, a room's and a refused one are asked again} \
    {*}$disco_common \
    -body {
        proc ::dsAsked {} { llength [lmap st [c.conn get_written] {
            if {![llength [xsearch $st query -ns http://jabber.org/protocol/disco#info]]} continue
            set st }] }
        proc ::dsAsk {jid {node ""}} {
            set ::got ""
            c.conn clear
            c disco info -jid $jid -node $node -command {apply {{d} { set ::got [dict get $d features] }}} \
                -onerror {apply {{m} { set ::got error }}}
            set now $::got
            update
            list $now $::got [dsAsked]
        }
        proc ::dsAnswer {jid type} {
            set iq [lindex [c.conn get_written] end]
            c.conn feed [j iq -type $type -id [xsearch $iq -get @id] -from $jid {
                if {$type eq "result"} {
                    j query -ns http://jabber.org/protocol/disco#info { j feature -var urn:x }
                } else {
                    j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }
                }
            }]
            update
        }
        set out {}
        foreach {jid type} [list $gw result room@muc.example.com result bad.example.com error] {
            dsAsk $jid
            dsAnswer $jid $type
            lappend out [dsAsk $jid]
        }
        lappend out [dsAsk $gw n]
        set was $::tacky_disco::CARRY_MS
        set ::tacky_disco::CARRY_MS 0
        lappend out [dsAsk $gw]
        set ::tacky_disco::CARRY_MS $was
        set out
    } -result {{{} urn:x 0} {{} {} 1} {{} {} 1} {{} {} 1} {{} {} 1}}

test disco-info-error {a refusal reaches -onerror with the condition} \
    {*}$disco_common \
    -body {
        set ::err ""
        c.conn clear
        c disco info -jid nosuch.test.example.com -command {apply {{d} { error "not expected" }}} \
            -onerror {apply {{m} { set ::err $m }}}
        set iq [lindex [c.conn get_written] end]
        c.conn feed [j iq -type error -id [xsearch $iq -get @id] -from nosuch.test.example.com {
            j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        update idletasks
        set ::err
    } -result {The entity did not describe itself (item-not-found)}

test disco-items {disco items hands back {jid name node} rows in order, "" for what an item has not} \
    {*}$disco_common \
    -body {
        set ::got ""
        c.conn clear
        c disco items -jid $gw -node http://jabber.org/protocol/commands -command {apply {{l} { set ::got $l }}}
        set iq [lindex [c.conn get_written] end]
        c.conn feed [j iq -type result -id [xsearch $iq -get @id] -from $gw {
            j query -ns http://jabber.org/protocol/disco#items -node http://jabber.org/protocol/commands {
                j item -jid $gw -node register -name "Register"
                j item -jid $gw -node unlock
                j item -jid 100@$gw -name Bob
                j item -name "no jid, dropped"
            }
        }]
        update idletasks
        list [xsearch $iq query -get @node] $::got
    } -result {http://jabber.org/protocol/commands {{jid sip.test.example.com name Register node register} {jid sip.test.example.com name {} node unlock} {jid 100@sip.test.example.com name Bob node {}}}}

test disco-a-refusal-without-onerror-is-a-method-error \
    {with a -command and no -onerror, a refusal is an error <MethodError> naming the method and the account, never silence} \
    {*}$disco_common \
    -body {
        c.conn clear
        set me [method_errors {
            c disco Describe -jid nosuch.test.example.com -command {apply {{d} { error "not expected" }}}
            set iq [lindex [c.conn get_written] end]
            c.conn feed [j iq -type error -id [xsearch $iq -get @id] -from nosuch.test.example.com {
                j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }]
            update idletasks
        }]
        set e [lindex $me 0]
        list [llength $me] [dict get $e -module] [dict get $e -method] [dict get $e -acc]
    } -result {1 disco Describe user@test.example.com}

test disco-items-nothing-there-is-an-empty-list {item-not-found and feature-not-implemented are an empty list, the condition reported by <Empty> and never as an error} \
    {*}$disco_common \
    -body {
        set ::empties {}
        tacky listen disco <Empty> {apply {{ev} { lappend ::empties [list [dict get $ev -jid] [dict get $ev -node] [dict get $ev -condition]] }}}
        set out {}
        foreach {node condition} {nosuch item-not-found "" feature-not-implemented} {
            set ::got none
            set ::err ""
            c.conn clear
            c disco items -jid $gw {*}[expr {$node ne "" ? [list -node $node] : {}}] \
                -command {apply {{l} { set ::got $l }}} -onerror {apply {{m} { set ::err $m }}}
            set iq [lindex [c.conn get_written] end]
            c.conn feed [j iq -type error -id [xsearch $iq -get @id] -from $gw {
                j error -type cancel { j $condition -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }]
            update idletasks
            lappend out [list $::got $::err]
        }
        list $out $::empties
    } -result {{{{} {}} {{} {}}} {{sip.test.example.com nosuch item-not-found} {sip.test.example.com {} feature-not-implemented}}}

test disco-items-error {any other refusal reaches -onerror with the server's text} \
    {*}$disco_common \
    -body {
        set ::err ""
        c.conn clear
        c disco items -jid $gw -command {} -onerror {apply {{m} { set ::err $m }}}
        set iq [lindex [c.conn get_written] end]
        c.conn feed [j iq -type error -id [xsearch $iq -get @id] -from $gw {
            j error -type auth {
                j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body "Register first"
            }
        }]
        update idletasks
        set ::err
    } -result {Register first}

test disco-info-keeps-forms-and-languages {an identity's xml:lang and every XEP-0128 form of the answer reach -command} \
    {*}$disco_common \
    -body {
        set ::got ""
        c.conn clear
        c disco info -jid $gw -command {apply {{d} { set ::got $d }}}
        set iq [lindex [c.conn get_written] end]
        c.conn feed [j iq -type result -id [xsearch $iq -get @id] -from $gw {
            j query -ns http://jabber.org/protocol/disco#info {
                j identity -category gateway -type sip -name Telephone -xml:lang en
                # As the wire hands it over: xml:lang in the XML namespace.
                j #as-is [dict create tag identity ns http://jabber.org/protocol/disco#info \
                    body {} tail {} children {} attrs [list category gateway type sip \
                    name Telefon {http://www.w3.org/XML/1998/namespace lang} de]]
                j feature -var jabber:iq:gateway
                j x -ns jabber:x:data -type result {
                    j field -var FORM_TYPE -type hidden { j value -body http://jabber.org/network/serverinfo }
                    j field -var abuse-addresses -type list-multi {
                        j value -body mailto:abuse@example.com
                        j value -body xmpp:abuse@example.com
                    }
                }
            }
        }]
        update idletasks
        set form [lindex [dict get $::got forms] 0]
        list [lmap i [dict get $::got identities] { dict get $i lang }] \
            [llength [dict get $::got forms]] [dict get $form type] \
            [lmap f [dict get $form fields] { list [dict get $f var] [dict get $f value] }]
    } -result {{en de} 1 result {{FORM_TYPE http://jabber.org/network/serverinfo} {abuse-addresses {mailto:abuse@example.com xmpp:abuse@example.com}}}}

# -- XEP-0059: a paged listing is read to its end -------------------------------

test rsm-request-and-parse {rsm request builds the <set/> with what it is given; parse reads a page's set and distrusts a count that is no number} -body {
    set req [::tacky::rsm::request -max 10 -after abc]
    set q [j query -ns http://jabber.org/protocol/disco#items {
        j set -ns http://jabber.org/protocol/rsm {
            j first -index 0 -body a
            j last -body b
            j count -body "lots"
        }
    }]
    list [lmap c [dict get $req children] { list [dict get $c tag] [dict get $c body] }] \
        [::tacky::rsm::parse $q] \
        [::tacky::rsm::parse [j query -ns http://jabber.org/protocol/disco#items]] \
        [::tacky::rsm::more {first a first_index 0 last b count 2} 2] \
        [::tacky::rsm::more {first a first_index 0 last b count 3} 2]
} -result {{{max 10} {after abc}} {first a first_index 0 last b count {}} {} 0 1}

# Answer the last disco#items IQ with $jids and, when $last is not "", a
# <set/> saying last=$last count=$count.
proc disco_items_page {jids last count} {
    set iq [lindex [c.conn get_written] end]
    c.conn feed [j iq -type result -id [xsearch $iq -get @id] -from [xsearch $iq -get @to] {
        j query -ns http://jabber.org/protocol/disco#items {
            foreach ij $jids { j item -jid $ij }
            if {$last ne ""} {
                j set -ns http://jabber.org/protocol/rsm {
                    j first -index 0 -body [lindex $jids 0]
                    j last -body $last
                    if {$count ne ""} { j count -body $count }
                }
            }
        }
    }]
    update idletasks
    return $iq
}

test disco-items-follows-pages {a page whose <last/> leaves items to come is followed with <after/>, and -command hears every item once} \
    {*}$disco_common \
    -body {
        set ::got none
        c.conn clear
        c disco items -jid conference.test.example.com -command {apply {{l} { set ::got $l }}}
        set first [disco_items_page {a@c b@c} b@c 3]
        set second [disco_items_page {c@c} c@c 3]
        list [llength [xsearch $first query set]] \
            [xsearch $second query set -ns http://jabber.org/protocol/rsm after -get body] \
            [lmap i $::got { dict get $i jid }] [llength [c.conn get_written]]
    } -result {0 b@c {a@c b@c c@c} 2}

test disco-items-a-broken-page-is-truncated {a later page refused hands -command what came and reports <Truncated>, with the <count/> page 1 gave (M11)} \
    {*}$disco_common \
    -body {
        set ::got none
        set ::trunc {}
        tacky listen disco <Truncated> {apply {{ev} { set ::trunc [list [dict get $ev -received] [dict get $ev -count] [dict get $ev -reason]] }}}
        c.conn clear
        c disco items -jid conference.test.example.com -command {apply {{l} { set ::got $l }}}
        disco_items_page {a@c b@c} b@c 5
        set iq [lindex [c.conn get_written] end]
        c.conn feed [j iq -type error -id [xsearch $iq -get @id] -from conference.test.example.com {
            j error -type wait { j resource-constraint -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        update idletasks
        list [lmap i $::got { dict get $i jid }] $::trunc
    } -result {{a@c b@c} {2 5 resource-constraint}}

test disco-items-a-repeating-responder-stops {a page whose <last/> is the one asked after is not asked again} \
    {*}$disco_common \
    -body {
        set ::got none
        c.conn clear
        c disco items -jid conference.test.example.com -command {apply {{l} { set ::got $l }}}
        disco_items_page {a@c} a@c ""
        disco_items_page {a@c} a@c ""
        list [llength [c.conn get_written]] [lmap i $::got { dict get $i jid }]
    } -result {2 {a@c a@c}}

# -- disco ask: a module's disco#info, one request per entity a session ---------

# The disco#info gets written to $to.
proc disco_asks_to {to} {
    set out {}
    foreach st [c.conn get_written] {
        if {[dict get $st tag] ne "iq" || [xsearch $st -get @to] ne $to} continue
        if {[xsearch $st query -ns http://jabber.org/protocol/disco#info] eq ""} continue
        lappend out $st
    }
    return $out
}

proc disco_answer {iq type} {
    set to [xsearch $iq -get @to]
    if {$type eq "result"} {
        c.conn feed [j iq -type result -id [xsearch $iq -get @id] -from $to {
            j query -ns http://jabber.org/protocol/disco#info {
                j identity -category gateway -type telegram
            }
        }]
    } else {
        c.conn feed [j iq -type error -id [xsearch $iq -get @id] -from $to {
            j error -type $type {
                j [expr {$type eq "cancel" ? "item-not-found" : "resource-constraint"}] \
                    -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }]
    }
}

test disco-ask-shares-one-request-and-keeps-the-answer \
    {modules asking one entity while a request is out share it, and one asking after the answer is answered at once, without a request} \
    {*}$disco_common \
    -body {
        set ::got {}
        foreach who {a b c} {
            c disco ask tg.example -command [list apply {{who st} {
                lappend ::got [list $who [xsearch $st -get @type]]
            }} $who]
        }
        set out [llength [disco_asks_to tg.example]]
        disco_answer [lindex [disco_asks_to tg.example] 0] result
        c disco ask TG.example -command [list apply {{st} { lappend ::got [list d [xsearch $st -get @type]] }}]
        list $out [llength [disco_asks_to tg.example]] $::got
    } -result {1 1 {{a result} {b result} {c result} {d result}}}

test disco-ask-keeps-a-refusal-but-not-a-wait \
    {an entity's cancel error is kept as its answer for the session; a wait error is handed on and asked again next time} \
    {*}$disco_common \
    -body {
        c disco ask gone.example -command {apply {{st} {}}}
        disco_answer [lindex [disco_asks_to gone.example] 0] cancel
        c disco ask gone.example -command {apply {{st} {}}}
        c disco ask busy.example -command {apply {{st} {}}}
        disco_answer [lindex [disco_asks_to busy.example] 0] wait
        c disco ask busy.example -command {apply {{st} {}}}
        list [llength [disco_asks_to gone.example]] [llength [disco_asks_to busy.example]]
    } -result {1 2}

# L-19 of the tackygram 0.5 audit: a gateway's contact names new caps when
# the gateway's upload service turns on or off; the kept answer of that
# contact's bare JID is asked again, other entities' are kept.
test disco-ask-a-new-caps-ver-asks-the-sender-again \
    {a presence naming another caps ver than the same full JID named before drops the kept answer of its bare JID; the same ver, or a first one, keeps it} \
    {*}$disco_common \
    -body {
        foreach who {12345@tg.example tg.example} {
            c disco ask $who -command {apply {{st} {}}}
            disco_answer [lindex [disco_asks_to $who] end] result
        }
        set pres {apply {{ver} {
            c.conn feed [j presence -from 12345@tg.example -to user@example.com {
                j c -ns http://jabber.org/protocol/caps -hash sha-1 -node https://tackygram -ver $ver
            }]
        }}}
        {*}$pres AAAA
        {*}$pres AAAA
        c disco ask 12345@tg.example -command {apply {{st} {}}}
        set same [llength [lmap st [disco_asks_to 12345@tg.example] {
            if {[xsearch $st query -get @node] ne ""} continue; set st
        }]]
        {*}$pres BBBB
        c disco ask 12345@tg.example -command {apply {{st} {}}}
        c disco ask tg.example -command {apply {{st} {}}}
        # the caps module's own questions (node#ver) are not the kept ones
        set plain [lmap st [disco_asks_to 12345@tg.example] {
            if {[xsearch $st query -get @node] ne ""} continue; set st
        }]
        list $same [llength $plain] [llength [disco_asks_to tg.example]]
    } -result {1 2 1}

test disco-info-a-kept-answer-is-given-before-the-client-goes {a kept answer asked for in the turn the account closes reaches the host, once, and no background error follows} \
    {*}$disco_common \
    -body {
        set ::got {}
        set ask [list c disco info -jid tg.example -command {apply {{d} { lappend ::got ok }}} \
            -onerror {apply {{m} { lappend ::got error }}}]
        {*}$ask
        disco_answer [lindex [disco_asks_to tg.example] end] result
        update
        {*}$ask
        set before $::got
        c shutdown "account closed"
        set closed $::got
        update
        list $before $closed $::got
    } -result {ok {ok ok} {ok ok}}

# The TG5B review of 1.2.14, L6: a room occupant's presence is from
# room@service/nick, whose bare JID is the room; the occupant's new caps
# ver says nothing of the room, whose kept answer stays.
test disco-ask-an-occupant-s-new-caps-ver-keeps-the-room-s-answer \
    {an occupant naming one caps ver and then another keeps the room's kept disco answer} \
    {*}$disco_common \
    -body {
        c disco ask room@conf.example -command {apply {{st} {}}}
        disco_answer [lindex [disco_asks_to room@conf.example] end] result
        foreach ver {AAAA BBBB} {
            c.conn feed [j presence -from room@conf.example/nick -to user@example.com {
                j c -ns http://jabber.org/protocol/caps -hash sha-1 -node https://client -ver $ver
                j x -ns http://jabber.org/protocol/muc#user { j item -affiliation none -role participant }
            }]
        }
        c disco ask room@conf.example -command {apply {{st} {}}}
        llength [lmap st [disco_asks_to room@conf.example] {
            if {[xsearch $st query -get @node] ne ""} continue; set st
        }]
    } -result 1

test disco-ask-fresh-and-a-new-session-ask-again \
    {-fresh asks the entity again; so does the next session, and a dropped stream forgets the answers} \
    {*}$disco_common \
    -body {
        c disco ask tg.example -command {apply {{st} {}}}
        disco_answer [lindex [disco_asks_to tg.example] end] result
        c disco ask tg.example -fresh 1 -command {apply {{st} {}}}
        set fresh [llength [disco_asks_to tg.example]]
        disco_answer [lindex [disco_asks_to tg.example] end] result
        c.conn fire_ready 0
        c disco ask tg.example -command {apply {{st} {}}}
        set ready [llength [disco_asks_to tg.example]]
        disco_answer [lindex [disco_asks_to tg.example] end] result
        c.conn fire_disconnect gone
        c disco ask tg.example -command {apply {{st} {}}}
        list $fresh $ready [llength [disco_asks_to tg.example]]
    } -result {2 3 4}
