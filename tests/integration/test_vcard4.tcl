# Profiles against a real server (XEP-0292 vCard4 over PEP with XEP-0054
# vcard-temp): romeo writes his profile with `vcard set`, juliet (a contact)
# reads it with `vcard get -jid` and hears it through +notify, and search1a,
# no contact of his, reads what a stranger may: nothing but the name while
# the profile is for contacts, everything once it is public. Prosody's
# mod_vcard_legacy converts vcard-temp from the vCard4 node (XEP-0398) and
# ejabberd's mod_vcard keeps its own, so both of `set`'s paths run.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::vcard4_int {

    variable HOST "example.local"
    variable ROMEO "romeo@example.local"
    variable JULIET "juliet@example.local"
    variable STRANGER "search1a@example.local"

    proc setup {} {
        variable ROMEO
        variable JULIET
        variable STRANGER
        variable HOST
        server_tacky
        tacky account add -acc $ROMEO -password romeopass -domain $HOST -username romeo
        tacky account add -acc $JULIET -password julietpass -domain $HOST -username juliet
        tacky account add -acc $STRANGER -password search1apass -domain $HOST -username search1a
        set seen [expect_events [list [list presence <Changed> -acc $JULIET -jid $ROMEO]]]
        foreach a [list $ROMEO $JULIET $STRANGER] { tacky account enable -acc $a }
        wait_events [lmap a [list $ROMEO $JULIET $STRANGER] { list conn <State> -acc $a -state connected }]
        server_befriend $ROMEO $JULIET
        wait_expected $seen
        # romeo's session must hold juliet's caps for his PEP items to reach
        # her by +notify (helpers.tcl).
        server_resend_presence $ROMEO $JULIET
    }

    proc cleanup {} {
        catch {tacky destroy}
    }

    variable _n 0
    proc call {args} {
        set var [namespace current]::_call[incr [namespace current]::_n]
        set $var ""
        tacky {*}$args \
            -command [list apply {{var r} { set $var [list ok $r] }} $var] \
            -onerror [list apply {{var m} { set $var [list error $m] }} $var]
        wait_var $var 20000
        lassign [set $var] status r
        if {$status ne "ok"} { error $r }
        return $r
    }

    proc pick {p keys} { lmap k $keys { dict get $p $k } }

    set common {
        -constraints withServer
        -setup { ::test::vcard4_int::setup }
        -cleanup { ::test::vcard4_int::cleanup }
    }

    test vcard4-int-a-contact-reads-the-profile {romeo's contacts-only profile reaches juliet by +notify and by get, every field, from his vCard4 item} {*}$common -body {
        variable ROMEO
        variable JULIET
        set tag [clock microseconds]
        set seen [expect_events [list [list vcard <Changed> -acc $JULIET -jid $ROMEO]]]
        set own [call vcard set -acc $ROMEO -access contacts -fn "Romeo $tag" -given Romeo \
            -family Montague -nickname romeo -email [list romeo@verona.example] \
            -tel [list +39-045-000] -urls [list https://verona.example/romeo] \
            -org Montague -title Heir -bday 1597-07-01 -desc "Line one\nLine two" \
            -tz Europe/Rome -pronouns he/him -locality Verona -country Italy]
        wait_expected $seen 15000
        set heard [tacky vcard get -acc $JULIET -jid $ROMEO -cached 1]
        set p [call vcard get -acc $JULIET -jid $ROMEO]
        list [pick $own {source access fn}] [dict get $heard fn] \
            [pick $p {source fn given family nickname email tel urls org title bday desc tz pronouns locality country fetched}]
    } -result [list {vcard4 contacts {Romeo *}} {Romeo *} {vcard4 {Romeo *} Romeo Montague romeo romeo@verona.example +39-045-000 https://verona.example/romeo Montague Heir 1597-07-01 {Line one
Line two} Europe/Rome he/him Verona Italy 1}] -match glob

    test vcard4-int-a-stranger-reads-only-the-name-of-a-contacts-profile {while romeo's profile is for contacts, a stranger reads no email, phone or time zone} {*}$common -body {
        variable ROMEO
        variable STRANGER
        call vcard set -acc $ROMEO -access contacts -fn "Romeo M" -email [list romeo@verona.example] \
            -tel [list +39-045-000] -tz Europe/Rome
        set p [call vcard get -acc $STRANGER -jid $ROMEO]
        list [expr {[dict get $p fn] in {{Romeo M} {}}}] [pick $p {email tel tz}]
    } -result {1 {{} {} {}}}

    test vcard4-int-a-public-profile-is-anyones {once romeo's profile is public a stranger reads every field} {*}$common -body {
        variable ROMEO
        variable STRANGER
        set own [call vcard set -acc $ROMEO -access public -fn "Romeo Public" \
            -email [list romeo@verona.example] -tz Europe/Rome -pronouns he/him]
        set p [call vcard get -acc $STRANGER -jid $ROMEO]
        # Back to contacts for the next run.
        call vcard set -acc $ROMEO -access contacts
        list [dict get $own access] [pick $p {fn email tz}]
    } -result {public {{Romeo Public} romeo@verona.example Europe/Rome}}

    test vcard4-int-visibility-basic-shows-the-nick-to-strangers {with set_visibility basic a stranger reads romeo's nick (and his avatar metadata once published), with contacts he is refused; the vCard4 item stays for contacts under basic} {*}$common -body {
        variable ROMEO
        variable STRANGER
        call nick publish -acc $ROMEO -nick "Romeo V"
        call vcard set_visibility -acc $ROMEO -level basic
        set ok [catch {call pubsub items -acc $STRANGER -jid $ROMEO -node http://jabber.org/protocol/nick} basic]
        set v4 [catch {call pubsub items -acc $STRANGER -jid $ROMEO -node urn:xmpp:vcard4} m4]
        call vcard set_visibility -acc $ROMEO -level contacts
        set no [catch {call pubsub items -acc $STRANGER -jid $ROMEO -node http://jabber.org/protocol/nick} m]
        list $ok [string match "*Romeo V*" $basic] $v4 $no [tacky vcard visibility -acc $ROMEO]
    } -result {0 1 1 1 contacts}

    test vcard4-int-own-profile-reads-back {romeo's own get, held and asked afresh, has what he wrote and the access he chose} {*}$common -body {
        variable ROMEO
        call vcard set -acc $ROMEO -access contacts -fn "Romeo Own" -email {} -pronouns they/them
        set held [tacky vcard get -acc $ROMEO]
        set fresh [call vcard get -acc $ROMEO -jid $ROMEO]
        list [pick $held {fn email pronouns access}] [pick $fresh {source fn pronouns access fetched}]
    } -result {{{Romeo Own} {} they/them contacts} {vcard4 {Romeo Own} they/them contacts 1}}

    proc settle {ms} {
        set v [namespace current]::_settled
        set $v 0
        after $ms [list set $v 1]
        vwait $v
    }

    test vcard4-int-fields-then-name-keeps-the-name {the older writers, set_fields then set_name, from no vCard4 item: the name set last is the one anyone reads, from the vCard4 item and from vcard-temp (Prosody converts each write into the item; libtacky must not echo it back nor let a retried publish land after the name)} {*}$common -body {
        variable ROMEO
        variable JULIET
        catch {call pubsub delete -acc $ROMEO -node urn:xmpp:vcard4}
        call vcard get -acc $ROMEO -jid $ROMEO
        set tag [clock microseconds]
        call vcard set_fields -acc $ROMEO -email [list fields$tag@verona.example] -title Heir
        call vcard set_name -acc $ROMEO -fn "Romeo $tag" -given Romeo -family Montague -nickname romeo
        # What romeo's session has still to send (a mirror, a retry after a
        # configure) goes out within this; the last item is what stays.
        settle 3000
        set temp [call vcard fetch -acc $JULIET -jid $ROMEO]
        set p [call vcard get -acc $JULIET -jid $ROMEO]
        call vcard set -acc $ROMEO -access contacts
        list [expr {[dict get $temp fn] eq "Romeo $tag"}] [expr {[dict get $p fn] eq "Romeo $tag"}] \
            [expr {[dict get $p email] eq "fields$tag@verona.example"}] [dict get $p title]
    } -result {1 1 1 Heir}
}
