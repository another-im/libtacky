# tacky_extdisco's fallback to the MUC2 service (extdisco.tcl's header,
# "The MUC2 service's TURN"): our server lists no XEP-0215 services, so the
# MUC2 service of our domain that offers them is asked instead, and its
# answer used as the server's would be; a server with services of its own
# keeps them. The full tier finds the service in the domain's disco walk
# (tacky_search), the call tier walks the domain itself.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set ::EDF_NS urn:xmpp:extdisco:2
set ::EDF_MUC2 https://ns.another.im/muc2/0
set ::EDF_SVC muc2.test.example.com

proc edf_setup {} {
    set ::edf_saved [list $::tacky_extdisco::TIMEOUT_MS $::tacky_extdisco::EXPIRY_MARGIN_MS \
        $::tacky_extdisco::CACHE_PLAIN_MS]
    set ::tacky_extdisco::TIMEOUT_MS 300
    set ::edf_got {}
}
proc edf_cleanup {} {
    lassign $::edf_saved ::tacky_extdisco::TIMEOUT_MS ::tacky_extdisco::EXPIRY_MARGIN_MS \
        ::tacky_extdisco::CACHE_PLAIN_MS
    unset -nocomplain ::edf_saved ::edf_got
}

set full_env [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
} -bound-jid user@test.example.com/res -extra-setup edf_setup -extra-cleanup edf_cleanup]

set tier_env [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
    -tier call -owner ::tacky
} -bound-jid user@test.example.com/res -extra-setup edf_setup -extra-cleanup edf_cleanup]

proc edf_wait {script {ms 2000}} {
    set end [expr {[clock milliseconds] + $ms}]
    while {![uplevel 1 [list expr $script]] && [clock milliseconds] < $end} {
        set ::_edf_tick 0
        after 10 {set ::_edf_tick 1}
        vwait ::_edf_tick
    }
    uplevel 1 [list expr $script]
}

proc edf_stamp {secondsFromNow} {
    clock format [expr {[clock seconds] + $secondsFromNow}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1
}

proc edf_fetch {} {
    c extdisco fetch -command {apply {{s} { lappend ::edf_got $s }}}
}

# The written iqs that carry CHILD in NS, and their addressees.
proc edf_requests {child ns} {
    set out {}
    foreach w [c.conn get_written] {
        if {[dict get $w tag] eq "iq" && [xsearch $w $child -ns $ns -get node] ne ""} {
            lappend out $w
        }
    }
    return $out
}
proc edf_to {child ns} {
    lmap w [edf_requests $child $ns] { xsearch $w -get @to }
}
proc edf_last {child ns {to ""}} {
    set hit ""
    foreach w [edf_requests $child $ns] {
        if {$to eq "" || [xsearch $w -get @to] eq $to} { set hit $w }
    }
    if {$hit eq ""} { error "no $child request[expr {$to ne "" ? " to $to" : ""}] was written" }
    return $hit
}

proc edf_reply {req from script} {
    c.conn feed [j iq -type result -from $from -to user@test.example.com/res \
        -id [xsearch $req -get @id] $script]
}
proc edf_error {req from} {
    c.conn feed [j iq -type error -from $from -to user@test.example.com/res \
        -id [xsearch $req -get @id] {
        j error -type cancel { j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
    }]
}

# Answer a disco#items of the domain with ITEMS and each disco#info that
# follows from FEATURES ({jid {var ..} ..}); an item missing there refuses.
proc edf_walk {items features} {
    set req [edf_last query http://jabber.org/protocol/disco#items test.example.com]
    edf_reply $req test.example.com [list j query -ns http://jabber.org/protocol/disco#items \
        [join [lmap i $items { list j item -jid $i }] \n]]
    foreach i $items {
        set ireq [edf_last query http://jabber.org/protocol/disco#info $i]
        if {[dict exists $features $i]} {
            edf_reply $ireq $i [list j query -ns http://jabber.org/protocol/disco#info \
                [join [concat [list {j identity -category conference -type text}] \
                    [lmap f [dict get $features $i] { list j feature -var $f }]] \n]]
        } else {
            edf_error $ireq $i
        }
    }
}

# The full tier's walk, done: a MUC2 service with XEP-0215, an upload
# service and a plain MUC service.
proc edf_full_walk {{svcFeatures ""}} {
    if {$svcFeatures eq ""} { set svcFeatures [list $::EDF_MUC2 $::EDF_NS] }
    edf_walk [list upload.test.example.com conference.test.example.com $::EDF_SVC] \
        [dict create upload.test.example.com urn:xmpp:http:upload:0 \
            conference.test.example.com http://jabber.org/protocol/muc \
            $::EDF_SVC $svcFeatures]
}

proc edf_turn_answer {req {user u} {expires 3600}} {
    edf_reply $req $::EDF_SVC [list j services -ns $::EDF_NS [list \
        j service -type turn -host turn.test.example.com -port 3479 -transport udp \
            -username $user -password p -expires [edf_stamp $expires] -restricted true]]
}

test extdisco-fallback-server-without-extdisco-asks-the-muc2-service \
    {a server that refuses XEP-0215 has the fetch asked of the MUC2 service the domain walk found, and the service's TURN is what the fetch answers} \
    {*}$full_env -body {
        edf_full_walk
        edf_fetch
        edf_error [edf_last services $::EDF_NS test.example.com] test.example.com
        set before $::edf_got
        edf_turn_answer [edf_last services $::EDF_NS $::EDF_SVC]
        list $before [edf_to services $::EDF_NS] $::edf_got
    } -result {{} {test.example.com muc2.test.example.com} turn:u:p@turn.test.example.com:3479?transport=udp}

test extdisco-fallback-an-empty-services-answer-falls-back-too \
    {a server that answers an empty <services/> (the feature on, nothing configured) is treated as one without it} \
    {*}$full_env -body {
        edf_full_walk
        edf_fetch
        edf_reply [edf_last services $::EDF_NS test.example.com] test.example.com \
            [list j services -ns $::EDF_NS]
        edf_turn_answer [edf_last services $::EDF_NS $::EDF_SVC]
        set ::edf_got
    } -result turn:u:p@turn.test.example.com:3479?transport=udp

test extdisco-fallback-a-server-with-services-keeps-them \
    {a server that lists services of its own is used alone: the MUC2 service is never asked, also when what the server lists is unusable} \
    {*}$full_env -body {
        edf_full_walk
        edf_fetch
        edf_reply [edf_last services $::EDF_NS test.example.com] test.example.com [list \
            j services -ns $::EDF_NS {j service -type stun -host stun.test.example.com -port 3478}]
        edf_fetch
        # The kept answer; then one whose only service has expired.
        c bus publish <Ready>
        edf_full_walk
        edf_fetch
        edf_reply [edf_last services $::EDF_NS test.example.com] test.example.com [list \
            j services -ns $::EDF_NS [list j service -type turn -host turn.test.example.com \
                -port 3478 -username u -password p -expires [edf_stamp -60]]]
        list [edf_to services $::EDF_NS] $::edf_got
    } -result {{test.example.com test.example.com} {stun:stun.test.example.com:3478 stun:stun.test.example.com:3478 {}}}

test extdisco-fallback-restricted-credentials-are-asked-of-the-service \
    {a restricted service the MUC2 service lists without credentials has them asked of the service, not of our server} \
    {*}$full_env -body {
        edf_full_walk
        edf_fetch
        edf_error [edf_last services $::EDF_NS test.example.com] test.example.com
        edf_reply [edf_last services $::EDF_NS $::EDF_SVC] $::EDF_SVC [list \
            j services -ns $::EDF_NS {j service -type turn -host turn.test.example.com -port 3479 -restricted true}]
        set creq [edf_last credentials $::EDF_NS]
        edf_reply $creq $::EDF_SVC [list j credentials -ns $::EDF_NS [list \
            j service -type turn -host turn.test.example.com -username cu -password cp \
                -expires [edf_stamp 3600]]]
        list [xsearch $creq -get @to] $::edf_got
    } -result {muc2.test.example.com turn:cu:cp@turn.test.example.com:3479}

test extdisco-fallback-the-services-answer-is-kept-and-refreshed-before-expiry \
    {the service's answer is kept until its credentials near their expiry, then the next fetch asks the server and the kept service again, with no new walk, and hands out the new credentials} \
    {*}$full_env -body {
        set ::tacky_extdisco::EXPIRY_MARGIN_MS 1000
        edf_full_walk
        edf_fetch
        edf_error [edf_last services $::EDF_NS test.example.com] test.example.com
        edf_turn_answer [edf_last services $::EDF_NS $::EDF_SVC] u1 2
        set n [llength [c.conn get_written]]
        edf_fetch
        set cached [expr {[llength [c.conn get_written]] == $n}]
        edf_wait 0 1200
        c.conn clear
        edf_fetch
        edf_error [edf_last services $::EDF_NS test.example.com] test.example.com
        edf_turn_answer [edf_last services $::EDF_NS $::EDF_SVC] u2
        list $cached [edf_to services $::EDF_NS] \
            [llength [edf_requests query http://jabber.org/protocol/disco#items]] $::edf_got
    } -result {1 {test.example.com muc2.test.example.com} 0 {turn:u1:p@turn.test.example.com:3479?transport=udp turn:u1:p@turn.test.example.com:3479?transport=udp turn:u2:p@turn.test.example.com:3479?transport=udp}}

test extdisco-fallback-a-service-gone-leaves-calls-without-turn \
    {a MUC2 service that refuses or never answers resolves the fetch with no servers, as a server without XEP-0215 did before} \
    {*}$full_env -body {
        edf_full_walk
        edf_fetch
        edf_error [edf_last services $::EDF_NS test.example.com] test.example.com
        edf_error [edf_last services $::EDF_NS $::EDF_SVC] $::EDF_SVC
        c.conn clear
        edf_fetch
        edf_error [edf_last services $::EDF_NS test.example.com] test.example.com
        set asked [edf_to services $::EDF_NS]
        set done [edf_wait {[llength $::edf_got] == 2}]
        list $asked $done $::edf_got
    } -result {{test.example.com muc2.test.example.com} 1 {{} {}}}

test extdisco-fallback-no-muc2-service-with-extdisco-answers-none \
    {a domain whose MUC2 service does not offer XEP-0215 asks nobody else: the fetch answers no servers at once} \
    {*}$full_env -body {
        edf_full_walk [list $::EDF_MUC2]
        edf_fetch
        edf_error [edf_last services $::EDF_NS test.example.com] test.example.com
        list [edf_to services $::EDF_NS] $::edf_got
    } -result {test.example.com {{}}}

test extdisco-fallback-a-server-that-times-out-is-not-passed-over \
    {a server that does not answer in time resolves the fetch with none: the MUC2 service is asked only when the server said it has nothing} \
    {*}$full_env -body {
        edf_full_walk
        edf_fetch
        set done [edf_wait {[llength $::edf_got] > 0}]
        list $done [edf_to services $::EDF_NS] $::edf_got
    } -result {1 test.example.com {{}}}

test extdisco-fallback-a-fresh-session-looks-for-the-service-again \
    {the service found is kept for the session alone: after a fresh <Ready> the new walk's service is the one asked} \
    {*}$full_env -body {
        edf_full_walk
        edf_fetch
        edf_error [edf_last services $::EDF_NS test.example.com] test.example.com
        edf_turn_answer [edf_last services $::EDF_NS $::EDF_SVC]
        c.conn clear
        c bus publish <Ready>
        edf_walk [list voice.test.example.com] \
            [dict create voice.test.example.com [list $::EDF_MUC2 $::EDF_NS]]
        edf_fetch
        edf_error [edf_last services $::EDF_NS test.example.com] test.example.com
        edf_to services $::EDF_NS
    } -result {test.example.com voice.test.example.com}

test extdisco-fallback-the-call-tier-walks-the-domain-itself \
    {a call-tier client, without the search module's walk, finds the MUC2 service by its own disco#items and disco#info within the fetch, and keeps it for the next fetch} \
    {*}$tier_env -body {
        set hadSearch [c has search]
        # Nothing kept, so the second fetch asks again on the same session.
        set ::tacky_extdisco::CACHE_PLAIN_MS 0
        edf_fetch
        edf_error [edf_last services $::EDF_NS test.example.com] test.example.com
        edf_walk [list conference.test.example.com $::EDF_SVC] \
            [dict create conference.test.example.com http://jabber.org/protocol/muc \
                $::EDF_SVC [list $::EDF_MUC2 $::EDF_NS]]
        edf_reply [edf_last services $::EDF_NS $::EDF_SVC] $::EDF_SVC [list \
            j services -ns $::EDF_NS {j service -type stun -host stun.muc2.test.example.com -port 3479}]
        set c1 [llength [edf_requests query http://jabber.org/protocol/disco#items]]
        edf_fetch
        edf_error [edf_last services $::EDF_NS test.example.com] test.example.com
        set c2 [llength [edf_requests query http://jabber.org/protocol/disco#items]]
        list $hadSearch $c1 $c2 [edf_to services $::EDF_NS] [lindex $::edf_got 0]
    } -result {0 1 1 {test.example.com muc2.test.example.com test.example.com muc2.test.example.com} stun:stun.muc2.test.example.com:3479}

test extdisco-fallback-the-call-tier-walk-that-finds-none-is-kept \
    {a call-tier walk that finds no MUC2 service with XEP-0215 answers no servers and is not repeated on the same session} \
    {*}$tier_env -body {
        edf_fetch
        edf_error [edf_last services $::EDF_NS test.example.com] test.example.com
        edf_walk [list conference.test.example.com] \
            [dict create conference.test.example.com http://jabber.org/protocol/muc]
        edf_fetch
        edf_error [edf_last services $::EDF_NS test.example.com] test.example.com
        list [llength [edf_requests query http://jabber.org/protocol/disco#items]] $::edf_got
    } -result {1 {{} {}}}

test extdisco-fallback-a-service-of-another-domain-is-never-asked \
    {the domain's walk listing a MUC2 service with XEP-0215 on another server (or on a domain that only ends like ours) has no fetch go to it; the one under our domain listed after them is asked} \
    {*}$full_env -body {
        set foreign {muc2.elsewhere.example muc2.eviltest.example.com user@test.example.com}
        set f [list $::EDF_MUC2 $::EDF_NS]
        set features {}
        foreach j $foreign { dict set features $j $f }
        edf_walk $foreign $features
        edf_fetch
        edf_error [edf_last services $::EDF_NS test.example.com] test.example.com
        set alone [list [edf_to services $::EDF_NS] $::edf_got]
        # A fresh session's walk lists ours as well, after them.
        c bus publish <Ready>
        edf_walk [concat $foreign [list $::EDF_SVC]] [dict set features $::EDF_SVC $f]
        set ::edf_got {}
        edf_fetch
        edf_error [edf_last services $::EDF_NS test.example.com] test.example.com
        edf_turn_answer [edf_last services $::EDF_NS $::EDF_SVC]
        list $alone [lrange [edf_to services $::EDF_NS] 1 end] [llength $::edf_got]
    } -result {{test.example.com {{}}} {test.example.com muc2.test.example.com} 1}

test extdisco-fallback-the-call-tier-walk-asks-nothing-of-another-domain \
    {the call tier's own walk asks no disco#info of an item on another server, so a foreign MUC2 service neither learns of the call nor hands out its relays} \
    {*}$tier_env -body {
        edf_fetch
        edf_error [edf_last services $::EDF_NS test.example.com] test.example.com
        set req [edf_last query http://jabber.org/protocol/disco#items test.example.com]
        edf_reply $req test.example.com [list j query -ns http://jabber.org/protocol/disco#items {
            j item -jid muc2.elsewhere.example
            j item -jid muc2.eviltest.example.com
        }]
        set asked [lmap t [edf_to query http://jabber.org/protocol/disco#info] {
            expr {[string match muc2.* $t] ? $t : [continue]}
        }]
        list $asked [edf_to services $::EDF_NS] $::edf_got
    } -result {{} test.example.com {{}}}

cleanupTests
