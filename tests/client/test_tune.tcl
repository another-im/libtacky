# Tests for tacky_tune (XEP-0118 User Tune over PEP): publishing (the XEP's
# payload, the rate limit, clear), receiving contacts' tunes (malformed and
# oversized input), the store across restarts, and the `tune_notify`
# setting that turns receiving off.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set NS_TUNE http://jabber.org/protocol/tune

set tune_common [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
} -bound-jid user@test.example.com/res -extra-setup {
    foreach who {alice bob} {
        c roster StoreItem [j item -jid $who@example.com -subscription both]
    }
    set ::tune_events {}
    tacky listen tune <Changed> {apply {{ev} {
        lappend ::tune_events [list [dict get $ev -jid] [dict get $ev -active] \
            [dict get $ev -artist] [dict get $ev -title]]
    }}}
    set ::tune_interval $::tacky_tune::MinIntervalMs
    set ::tacky_tune::MinIntervalMs 300
} -extra-cleanup {
    set ::tacky_tune::MinIntervalMs $::tune_interval
}]

proc tune_push {from node} {
    j message -from $from {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node http://jabber.org/protocol/tune {
                j item -id current { j #as-is $node }
            }
        }
    }
}

proc tune_node {fields} {
    j tune -ns http://jabber.org/protocol/tune {
        foreach {k v} $fields { j $k -body $v }
    }
}

proc tune_publishes {} {
    set out {}
    foreach iq [c.conn get_written] {
        if {[xsearch $iq pubsub publish -get @node] eq $::NS_TUNE} { lappend out $iq }
    }
    return $out
}

proc tune_answer {iq type {script {}}} {
    c.conn feed [j iq -type $type -id [xsearch $iq -get @id] -from user@test.example.com $script]
    update
}

proc tune_wait {ms} {
    after $ms {set ::tune_tick 1}
    vwait ::tune_tick
}

proc tune_payload {iq} {
    ::tacky::core::xml::write [lindex [xsearch $iq pubsub publish item tune] 0]
}

test tune-notify-is-in-our-caps-by-default {receiving is on by default: tune+notify in our caps} \
    {*}$tune_common -body {
        expr {"http://jabber.org/protocol/tune+notify" in [dict get [c caps own] features]}
    } -result 1

test tune-nothing-published-unless-asked {a client publishes no tune by itself} \
    {*}$tune_common -body {
        c.conn fire_state connected
        c.conn fire_ready 0
        update
        llength [tune_publishes]
    } -result 0

test tune-set-is-the-xeps-example {tune set publishes the XEP's example payload, its fields in the XEP's order} \
    {*}$tune_common -body {
        set ::r none
        c tune set -title "Heart of the Sunrise" -artist Yes -length 686 -rating 8 \
            -source Yessongs -track 3 -uri http://www.yesworld.com/lyrics/Fragile.html#9 \
            -command {apply {{r} { set ::r [list ok $r] }}}
        set iq [lindex [tune_publishes] end]
        tune_answer $iq result
        set g [c tune get -jid user@test.example.com]
        list [xsearch $iq pubsub publish item -get @id] [tune_payload $iq] \
            [llength [xsearch $iq pubsub publish-options]] $::r \
            [dict get $g active] [dict get $g length] [dict get $g rating] [dict get $g track] \
            $::tune_events
    } -result {current {<tune xmlns='http://jabber.org/protocol/tune'><artist>Yes</artist><length>686</length><rating>8</rating><source>Yessongs</source><title>Heart of the Sunrise</title><track>3</track><uri>http://www.yesworld.com/lyrics/Fragile.html#9</uri></tune>} 0 {ok {}} 1 686 8 3 {{user@test.example.com 1 Yes {Heart of the Sunrise}}}}

test tune-set-numeric-looking-text-verbatim {a title, artist or track that reads as a number is published as written} \
    {*}$tune_common -body {
        c tune set -title 1e5 -artist 0x10 -track 007
        tune_payload [lindex [tune_publishes] end]
    } -result {<tune xmlns='http://jabber.org/protocol/tune'><artist>0x10</artist><title>1e5</title><track>007</track></tune>}

test tune-set-refuses-bad-fields {no field, a length past 65535, a rating outside 1..10 or an oversized text is an error, and nothing is written} \
    {*}$tune_common -body {
        set r {}
        lappend r [catch {c tune set}]
        lappend r [catch {c tune set -title x -length 70000}]
        lappend r [catch {c tune set -title x -rating 11}]
        lappend r [catch {c tune set -title x -rating 0}]
        lappend r [catch {c tune set -title [string repeat x 1100]}]
        lappend r [llength [tune_publishes]]
    } -result {1 1 1 1 1 0}

test tune-clear-publishes-an-empty-tune {tune clear publishes an empty <tune/> (the XEP's example) and forgets ours} \
    {*}$tune_common -body {
        c tune set -title A
        tune_answer [lindex [tune_publishes] end] result
        tune_wait 350
        c tune clear
        set iq [lindex [tune_publishes] end]
        tune_answer $iq result
        list [tune_payload $iq] [dict get [c tune get -jid user@test.example.com] active] \
            [lindex $::tune_events end]
    } -result {{<tune xmlns='http://jabber.org/protocol/tune'/>} 0 {user@test.example.com 0 {} {}}}

test tune-rate-limit-the-last-wins {inside the window publishes wait; the last call goes out at the window's end and every call is answered by it} \
    {*}$tune_common -body {
        set ::answers {}
        foreach t {One Two Three} {
            c tune set -title $t -command [list apply {{t r} { lappend ::answers $t }} $t]
        }
        set first [llength [tune_publishes]]
        tune_answer [lindex [tune_publishes] end] result
        set early [llength [tune_publishes]]
        tune_wait 450
        set iqs [tune_publishes]
        tune_answer [lindex $iqs end] result
        list $first $early [llength $iqs] [xsearch [lindex $iqs end] pubsub publish item tune title -get body] \
            $::answers [dict get [c tune get -jid user@test.example.com] title]
    } -result {1 1 2 Three {One Two Three} Three}

test tune-rate-limit-clear-replaces-a-waiting-set {a clear inside the window replaces the set that waited} \
    {*}$tune_common -body {
        c tune set -title One
        tune_answer [lindex [tune_publishes] end] result
        c tune set -title Two
        c tune clear
        tune_wait 450
        set iqs [tune_publishes]
        list [llength $iqs] [tune_payload [lindex $iqs end]]
    } -result {2 {<tune xmlns='http://jabber.org/protocol/tune'/>}}

test tune-rate-limit-refusal-reaches-every-caller {a refused publish reaches the -onerror of every call it carried} \
    {*}$tune_common -body {
        set ::errs {}
        c tune set -title One
        foreach t {Two Three} {
            c tune set -title $t -onerror [list apply {{t m} { lappend ::errs $t }} $t]
        }
        tune_wait 450
        tune_answer [lindex [tune_publishes] end] error {
            j error -type wait { j resource-constraint -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }
        set ::errs
    } -result {Two Three}

test tune-a-refusal-without-onerror-is-a-method-error \
    {with a -command and no -onerror, a refused publish is an error <MethodError> naming the method and the account, never silence} \
    {*}$tune_common -body {
        set ::got NONE
        set me [method_errors {
            c tune set -title One -command {apply {{r} { set ::got $r }}}
            tune_answer [lindex [tune_publishes] end] error {
                j error -type wait { j resource-constraint -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }
        }]
        set e [lindex $me 0]
        list $::got [llength $me] [dict get $e -module] [dict get $e -method] [dict get $e -acc]
    } -result {NONE 1 tune set user@test.example.com}

test tune-contact-is-stored-and-announced-once {a contact's tune is kept and announced once; the same again is no event} \
    {*}$tune_common -body {
        c.conn feed [tune_push alice@example.com [tune_node {artist Yes title Roundabout length 510 rating 9}]]
        c.conn feed [tune_push alice@example.com [tune_node {artist Yes title Roundabout length 510 rating 9}]]
        set g [c tune get -jid alice@example.com]
        list [dict get $g active] [dict get $g artist] [dict get $g length] [dict get $g rating] \
            [expr {[dict get $g received] > 0}] $::tune_events
    } -result {1 Yes 510 9 1 {{alice@example.com 1 Yes Roundabout}}}

test tune-malformed-input {a bad length or rating reads as 0, an oversized text is cut, an unknown element ignored; a tune with none of the fields is none} \
    {*}$tune_common -body {
        c.conn feed [tune_push alice@example.com [tune_node [list title T length -5 rating 99 \
            artist [string repeat a 2000] genre Rock]]]
        set g [c tune get -jid alice@example.com]
        c.conn feed [tune_push bob@example.com [tune_node {composer Bach}]]
        list [dict get $g length] [dict get $g rating] [string length [dict get $g artist]] \
            [dict get [c tune get -jid bob@example.com] active]
    } -result {0 0 1024 0}

test tune-only-a-web-page-is-a-tunes-uri {of a contact's tune's uri only an http or https one reaches the host, in <Changed> and in get; a tune of another alone is none; one kept by an earlier version is not told either} \
    {*}$tune_common -body {
        set ::uris {}
        tacky listen tune <Changed> {apply {{ev} { lappend ::uris [dict get $ev -uri] }}}
        set out {}
        foreach uri {javascript:alert(1) file:///etc/passwd data:text/html,x "https://a.example/ b" HTTPS://a.example/x http://a.example/y} {
            c.conn feed [tune_push alice@example.com [tune_node [list title $uri uri $uri]]]
            lappend out [dict get [c tune get -jid alice@example.com] uri]
        }
        c.conn feed [tune_push bob@example.com [tune_node {uri javascript:alert(1)}]]
        lappend out [dict get [c tune get -jid bob@example.com] active]
        set kept [dict create artist A length 0 rating 0 source "" title "" track "" uri file:///etc/passwd]
        lappend out [dict get [::tacky_tune::Entry bob@example.com $kept 1] uri]
        list $out $::uris
    } -result {{{} {} {} {} HTTPS://a.example/x http://a.example/y 0 {}} {{} {} {} {} HTTPS://a.example/x http://a.example/y}}

test tune-empty-retract-stranger {an empty <tune/> and a retraction say none; a stranger's tune is dropped} \
    {*}$tune_common -body {
        c.conn feed [tune_push alice@example.com [tune_node {title A}]]
        c.conn feed [tune_push alice@example.com [tune_node {}]]
        set a [dict get [c tune get -jid alice@example.com] active]
        c.conn feed [tune_push bob@example.com [tune_node {title B}]]
        c.conn feed [j message -from bob@example.com {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node http://jabber.org/protocol/tune { j retract -id current }
            }
        }]
        c.conn feed [tune_push stranger@example.com [tune_node {title S}]]
        list $a [c tune list] [llength $::tune_events]
    } -result {0 {} 4}

test tune-survives-a-restart {the tunes kept are read back by a fresh client on the same store} \
    {*}[tacky_env -mock conn \
        -extra-setup {tacky_store create tstore} \
        -extra-cleanup {catch {t2 destroy}; catch {t1 destroy}; tstore destroy}] \
    -body {
        tacky_client create t1 -store tstore -host test.example.com -port 5222 \
            -username user -password pass -resource res
        t1 roster StoreItem [j item -jid alice@example.com -subscription both]
        t1 configure -jid user@test.example.com/res
        t1.conn feed [tune_push alice@example.com [tune_node {artist Yes title Siberian\ Khatru}]]
        t1 destroy
        tacky_client create t2 -store tstore -host test.example.com -port 5222 \
            -username user -password pass -resource res
        t2 configure -jid user@test.example.com/res
        set g [t2 tune get -jid alice@example.com]
        list [dict get $g active] [dict get $g artist] [dict get $g title] [llength [t2 tune list]]
    } -result {1 Yes {Siberian Khatru} 1}

test tune-notify-off {tune_notify 0 takes +notify out of our caps, sends our presence again, forgets contacts' tunes and ignores new ones; 1 turns it back on} \
    {*}$tune_common -body {
        c.conn fire_state connected
        c.conn feed [tune_push alice@example.com [tune_node {title A}]]
        c.conn feed [tune_push user@test.example.com [tune_node {title Mine}]]
        set n [llength [c.conn get_written]]
        c setting set -key tune_notify -value 0
        set caps [expr {"http://jabber.org/protocol/tune+notify" in [dict get [c caps own] features]}]
        set sent [lmap st [lrange [c.conn get_written] $n end] {dict get $st tag}]
        c.conn feed [tune_push bob@example.com [tune_node {title B}]]
        set kept [lmap e [c tune list] {dict get $e jid}]
        c setting set -key tune_notify -value 1
        list $caps [expr {"presence" in $sent}] $kept \
            [expr {"http://jabber.org/protocol/tune+notify" in [dict get [c caps own] features]}]
    } -result {0 1 user@test.example.com 1}

test tune-notify-off-at-start {an account with tune_notify 0 never advertises tune+notify} \
    {*}[tacky_env -mock conn \
        -extra-setup {tacky_store create nstore} \
        -extra-cleanup {catch {n2 destroy}; catch {n1 destroy}; nstore destroy}] \
    -body {
        tacky_client create n1 -store nstore -host test.example.com -port 5222 \
            -username user -password pass -resource res
        n1 setting set -key tune_notify -value 0
        n1 destroy
        tacky_client create n2 -store nstore -host test.example.com -port 5222 \
            -username user -password pass -resource res
        expr {"http://jabber.org/protocol/tune+notify" in [dict get [n2 caps own] features]}
    } -result 0
