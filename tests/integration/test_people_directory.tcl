# The people directory (tacky/xmpp/directory) against a real server: the
# directory serves on the rig's component listener as component.example.local
# (helpers.tcl: server_component) over a scratch SQLite file, and two rig
# users talk to it through the server with the client's own methods -- the
# server's disco#items lists it and the client's service walk finds it as
# directory/user; romeo lists himself (`search listing`) and juliet finds him
# (`search submit`) by name, by phone in another spelling and by personal
# code, with jid and name only in the answer; juliet's listing with romeo's
# code is refused conflict and one naming romeo is refused forbidden; the
# ad-hoc command lists through the server too; and after romeo's `search
# unlist` nobody finds him.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client
package require tacky::xmpp::component
package require tacky::xmpp::directory

namespace eval ::test::people_int {

    variable HOST "example.local"
    variable TIMEOUT 10000
    variable ROMEO "romeo@example.local"
    variable JULIET "juliet@example.local"
    variable C ""
    variable S ""
    variable DB ""
    variable Events {}
    variable _n 0

    proc onEvent {h ev} {
        variable Events
        lappend Events $ev
        set [namespace current]::tick 1
    }

    proc componentUp {} {
        variable C
        variable S
        variable DB
        variable Events
        variable TIMEOUT
        if {$C ne "" && [dict get [tacky::xmpp::component status $C] ready]} return
        if {$C eq ""} {
            set DB [file join [file tempdir] people-int-[pid].sqlite]
            set S [tacky::xmpp::directory::open $DB -country-code 372]
            set c [server_component]
            set C [tacky::xmpp::component new -domain [dict get $c domain] \
                -secret [dict get $c secret] -host [server_address] -port [dict get $c port] \
                -name People -backoff {500} -command [namespace current]::onEvent]
            tacky::xmpp::directory::serve $C $S
        }
        tacky::xmpp::component connect $C
        set end [expr {[clock milliseconds] + $TIMEOUT}]
        while {![dict get [tacky::xmpp::component status $C] ready]} {
            if {[clock milliseconds] > $end} { error "the directory never became ready: $Events" }
            set tid [after 50 [list set [namespace current]::tick 0]]
            vwait [namespace current]::tick
            after cancel $tid
        }
    }

    proc componentDown {} {
        variable C
        variable S
        variable DB
        if {$C eq ""} return
        catch {tacky::xmpp::directory::unserve $C}
        catch {tacky::xmpp::component destroy $C}
        catch {tacky::xmpp::directory::close $S}
        catch {file delete $DB $DB-wal $DB-shm}
        set C ""
    }

    proc bringUp {} {
        variable HOST
        componentUp
        server_tacky
        foreach {acc user pass} {romeo@example.local romeo romeopass juliet@example.local juliet julietpass} {
            tacky account add -acc $acc -password $pass -domain $HOST -username $user
            tacky account enable -acc $acc
        }
        # Signed in and caught up within the suites' budget: on a rig that has
        # run the whole tree (one rig, as make test-tacky-prosody runs it) the
        # first catch-up takes longer than wait_events' ten seconds
        # (2026-11-07).
        wait_events {
            {conn <State> -acc romeo@example.local -state connected}
            {message <CatchupDone> -acc romeo@example.local}
            {conn <State> -acc juliet@example.local -state connected}
            {message <CatchupDone> -acc juliet@example.local}
        } 30000
    }

    proc cleanup {} { catch {tacky destroy} }

    # {ok VALUE} or {error TEXT} of a callback call (test_component.tcl's).
    proc ask {script} {
        variable TIMEOUT
        set var [namespace current]::_ask_[incr [namespace current]::_n]
        set $var ""
        set ok [list apply {{var args} { set $var [list ok [lindex $args 0]] }} $var]
        set err [list apply {{var args} { set $var [list error [lindex $args 0]] }} $var]
        uplevel 1 [string map [list %OK [list $ok] %ERR [list $err]] $script]
        wait_var $var $TIMEOUT
        set r [set $var]
        unset $var
        return $r
    }

    proc dir {} { return [dict get [server_component] domain] }

    # Juliet's search: {reported-vars {{jid name} ..}} or the error.
    proc find {values} {
        variable JULIET
        lassign [ask {
            [tacky client $JULIET] search submit -service [dir] -values $values -command %OK -onerror %ERR
        }] how r
        if {$how ne "ok"} { return [list error $r] }
        list [lmap c [dict get $r reported] {lindex $c 0}] \
            [lmap row [dict get $r rows] {list [dict get $row jid] [dict get [dict get $row fields] name]}]
    }

    set common {
        -constraints withServer
        -setup { ::test::people_int::bringUp }
        -cleanup { ::test::people_int::cleanup }
    }

    test people-int-the-server-lists-the-directory \
        {the server's disco#items names the directory, and the client's walk finds it as directory/user People with search and the listing namespace} \
        {*}$common \
        -body {
            variable ROMEO
            set acc [tacky client $ROMEO]
            set var [namespace current]::_svc
            set $var ""
            set tag [tacky listen search <Services> -acc $ROMEO [list apply {{var a} { set $var $a }} $var]]
            $acc search services -refresh 1
            wait_var $var 10000
            tacky unlisten $tag
            set found ""
            foreach s [$acc search services] {
                if {[dict get $s jid] eq [dir]} { set found $s }
            }
            list [dict get $found category] [dict get $found type] [dict get $found name] \
                [expr {"jabber:iq:search" in [dict get $found features]}] \
                [expr {"https://ns.another.im/directory/0" in [dict get $found features]}]
        } -result {directory user People 1 1}

    test people-int-list-search-refuse-unlist \
        {romeo lists himself; juliet finds him by name, phone and code; her listing with his code is conflict, one naming him forbidden; after unlist nobody finds him} \
        {*}$common \
        -body {
            variable ROMEO
            variable JULIET
            set listed [ask {
                [tacky client $ROMEO] search listing -service [dir] -name "Romeo Montague" \
                    -phone "+372 5123 4567" -code 38001011234 -command %OK -onerror %ERR
            }]
            set byName [find {name mont}]
            set byPhone [find {phone {5123 4567}}]
            set byCode [find {code 38001011234}]
            set dup [ask {
                [tacky client $JULIET] search listing -service [dir] -name "Juliet Capulet" \
                    -code 38001011234 -command %OK -onerror %ERR
            }]
            # A listing that names someone else, sent raw.
            set raw [ask {
                [tacky client $JULIET] iq request -type set -to [dir] -payload [j listing \
                    -ns https://ns.another.im/directory/0 -jid $ROMEO { j name -body "Romeo M" }] \
                    -command %OK
            }]
            set rawErr [::tacky::xmpp::stanza_error [lindex $raw 1]]
            set unlisted [ask {
                [tacky client $ROMEO] search unlist -service [dir] -command %OK -onerror %ERR
            }]
            set gone [find {code 38001011234}]
            list $listed $byName $byPhone $byCode $dup [dict get $rawErr condition] $unlisted $gone
        } -result [list {ok {}} \
            {{jid name} {{romeo@example.local {Romeo Montague}}}} \
            {{jid name} {{romeo@example.local {Romeo Montague}}}} \
            {{jid name} {{romeo@example.local {Romeo Montague}}}} \
            {error {This personal code is listed by another account}} \
            forbidden {ok {}} {{jid name} {}}]

    test people-int-the-list-command \
        {juliet lists herself with the ad-hoc command through the server and is found} \
        {*}$common \
        -body {
            variable JULIET
            lassign [ask {
                [tacky client $JULIET] adhoc execute -jid [dir] -node list -command %OK -onerror %ERR
            }] how first
            if {$how ne "ok"} { error "list was refused: $first" }
            lassign [ask {
                [tacky client $JULIET] adhoc execute -jid [dir] -node list \
                    -sessionid [dict get $first sessionid] -action complete \
                    -values {name {Juliet Capulet} phone 55551111} -command %OK -onerror %ERR
            }] how last
            if {$how ne "ok"} { error "the listing was refused: $last" }
            list [dict get $last status] [find {phone +37255551111}]
        } -result {completed {{jid name} {{juliet@example.local {Juliet Capulet}}}}}

    componentDown
}
