# One action on each side ends in subscription both (the user's report of
# 2026-11-18, docs.modernxmpp.org, RFC 6121 3.1 and 3.4): A adds B
# (`roster add`: the item, a subscribe, and a pre-approval where the server
# offers urn:xmpp:features:pre-approval), B accepts once (`roster approve`,
# which asks back), and both rosters read both with no question put to A --
# A's server answers B's subscribe through the pre-approval, or A's client
# does as one it asked for first (<Subscribe> preauth 1, reason asked).
#
# subonea and suboneb are accounts no other suite signs in to.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::subone {
    variable HOST example.local
    variable A subonea@example.local
    variable B suboneb@example.local
    variable TIMEOUT 30000
    # Every roster <Subscribe> of either account: {acc jid type preauth reason nick}.
    variable said {}

    proc settle {ms} {
        set v ::test::subone::_tick
        set $v 0
        after $ms [list set $v 1]
        vwait $v
    }
    proc until {script ms} {
        set end [expr {[clock milliseconds] + $ms}]
        while {![uplevel 1 [list expr $script]]} {
            if {[clock milliseconds] > $end} { return 0 }
            settle 50
        }
        return 1
    }
    proc sub {acc jid} {
        if {[catch {[tacky client $acc] roster subscription -jid $jid} s]} { return "" }
        return $s
    }
    # The subscription notices of $acc's chat with $jid: {type body} each.
    proc notices {acc jid} {
        set out {}
        foreach m [dict get [[tacky client $acc] message messagestore get latest $jid] messages] {
            set c [dict get $m content]
            if {[string match subscription_* [dict get $c type]]} {
                lappend out [list [dict get $c type] [dict get $c body]]
            }
        }
        return $out
    }
    proc heard {ev} {
        lappend ::test::subone::said [list [dict get $ev -acc] [dict get $ev -jid] \
            [dict get $ev -type] [dict get $ev -preauth] [dict get $ev -reason] [dict get $ev -nick]]
    }

    proc setup {} {
        variable A
        variable B
        variable HOST
        variable TIMEOUT
        variable said
        set said {}
        server_tacky
        foreach acc [list $A $B] {
            set user [jid username $acc]
            tacky account add -acc $acc -password ${user}pass -domain $HOST -username $user
        }
        tacky listen roster <Subscribe> ::test::subone::heard
        tacky account enable -acc $A
        tacky account enable -acc $B
        wait_events [list \
            [list message <CatchupDone> -acc $A -jid ""] \
            [list message <CatchupDone> -acc $B -jid ""]] $TIMEOUT
    }

    proc cleanup {} {
        catch {server_tacky_destroy}
        catch {tacky destroy}
    }
}

test subone-add-then-accept-once-is-both \
    {A adds B, B accepts once: both rosters read both, and A is asked nothing; A's request carries A's published nick (XEP-0172) though the host gave none} \
    -constraints withServer \
    -setup ::test::subone::setup -cleanup ::test::subone::cleanup -body {
        namespace upvar ::test::subone A A B B TIMEOUT TIMEOUT said said
        set pre [expr {"urn:xmpp:features:pre-approval" in [[tacky client $A] conn features]}]
        set ::test::subone::nicked ""
        [tacky client $A] nick publish -nick "Ayy Bee" \
            -command {apply {{r} { set ::test::subone::nicked ok }}} \
            -onerror {apply {{m} { set ::test::subone::nicked $m }}}
        ::test::subone::until {$::test::subone::nicked ne ""} $TIMEOUT
        # A: one action.
        tacky roster add -acc $A -jid $B -name Bee -status "hi, it is A"
        ::test::subone::until {[llength [lsearch -all -inline -index 0 $said $B]] > 0} $TIMEOUT
        set askB [lsearch -inline -index 0 $said $B]
        # B: one action, on the request it was shown.
        tacky roster approve -acc $B -jid $A
        set ok [::test::subone::until {[::test::subone::sub $A $B] eq "both"
            && [::test::subone::sub $B $A] eq "both"} $TIMEOUT]
        # Anything A was asked would have come by now.
        ::test::subone::settle 1000
        set askedA [lmap e [lsearch -all -inline -index 0 $said $A] {
            if {[lindex $e 2] ne "subscribe" || [lindex $e 3]} continue
            set e
        }]
        # The chats say it in rows (since 1.2.22): B's the request with its
        # line and that B accepted it; A's that B added A. $pre: RFC 6121
        # §3.4 pre-approval, which MongooseIM 6.10.0 and Openfire 5.1.2 do
        # not offer; the one action works without it.
        list $pre $::test::subone::nicked [lrange $askB 1 5] $ok [::test::subone::sub $A $B] [::test::subone::sub $B $A] $askedA \
            [::test::subone::notices $B $A] [::test::subone::notices $A $B]
    } -result [list [expr {$::env(TACKY_SERVER) ni {mongoose openfire}}] ok [list subonea@example.local subscribe 0 {} {Ayy Bee}] 1 both both {} \
        {{subscription_request {Subscription request: hi, it is A}} {subscription_approved {Contact request accepted}}} \
        {{subscription_accepted {Added to contacts}}}]

cleanupTests
