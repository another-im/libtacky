# roster identify over a real server: a room (asked as the xmpp: link
# without ?join that once put a room into a roster), a name no room has at
# the MUC service, a person on this server, the server itself, an address
# at a server that does not exist, and one that is no address at all. The
# disco#info answers are the server's own (its MUC service, its answer for
# a stranger's bare JID, its s2s refusal), not an in-process peer's.
#
# Two accounts no other suite uses (identa asks; identb owns the room and is
# the person asked about; tests/servers/_lib.sh).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::identify_int {

    variable HOST example.local
    variable TIMEOUT 30000
    variable A identa@example.local
    variable B identb@example.local
    variable ROOM ""
    variable Seq 0

    proc c {acc} { tacky client $acc }

    # Run $script and wait for the event $spec names (tacky listen's words).
    proc awaitEvent {args} {
        variable TIMEOUT
        set script [lindex $args end]
        set spec [lrange $args 0 end-1]
        set var [namespace current]::_ev[incr [namespace current]::Seq]
        set $var ""
        set tag [tacky listen {*}$spec [list apply {{var a} {
            if {[set $var] eq ""} { set $var $a }
        }} $var]]
        try {
            uplevel 1 $script
            wait_var $var $TIMEOUT
        } finally {
            tacky unlisten $tag
        }
        return [set $var]
    }

    proc call {args} {
        variable TIMEOUT
        set var [namespace current]::_call[incr [namespace current]::Seq]
        set $var ""
        {*}$args \
            -command [list apply {{var r} { set $var [list ok $r] }} $var] \
            -onerror [list apply {{var m} { set $var [list error $m] }} $var]
        wait_var $var $TIMEOUT
        return [set $var]
    }

    # What identa's roster identify answers for $address: the fields named.
    proc identify {address args} {
        variable A
        lassign [call tacky roster identify -acc $A -address $address] ok r
        if {$ok ne "ok"} { error "identify $address: $r" }
        lmap k $args { dict get $r $k }
    }

    proc setup {} {
        variable HOST
        variable A
        variable B
        variable ROOM
        server_tacky
        foreach acc [list $A $B] {
            set user [jid username $acc]
            tacky account add -acc $acc -password ${user}pass -domain $HOST -username $user
            tacky account enable -acc $acc
        }
        wait_events [lmap acc [list $A $B] { list message <CatchupDone> -acc $acc -jid "" }] 30000
        set ROOM "ident-[clock microseconds]@conference.$HOST"
        awaitEvent muc <Joined> -acc $B -jid $ROOM {
            [c $B] muc join -jid $ROOM -nick owner
        }
        lassign [call [c $B] muc create_instant -jid $ROOM] ok err
        if {$ok ne "ok"} { error "the room was not unlocked: $err" }
    }

    proc cleanup {} {
        server_tacky_destroy
    }

    set common {
        -constraints withServer
        -setup { ::test::identify_int::setup }
        -cleanup { ::test::identify_int::cleanup }
    }

    test identify-int-a-room-link-without-join-is-a-room \
        {xmpp:room@conference without ?join names a room, as its disco#info says: never a person} \
        {*}$common \
        -body {
            variable ROOM
            set r [identify xmpp:$ROOM kind jid protocol exists]
            list [lindex $r 0] [expr {[lindex $r 1] eq $ROOM}] {*}[lrange $r 2 end]
        } -result {room 1 muc 1}

    test identify-int-a-name-no-room-has-is-still-a-room \
        {a name at the MUC service that no room has is a room that does not exist yet} \
        {*}$common \
        -body {
            variable HOST
            identify nosuch-[clock microseconds]@conference.$HOST kind protocol exists
        } -result {room muc 0}

    test identify-int-a-person-on-this-server-is-a-user \
        {another account on the server, a stranger to us, is a user} \
        {*}$common \
        -body {
            variable B
            identify $B kind jid
        } -result {user identb@example.local}

    test identify-int-the-server-is-a-service \
        {the server's own domain is a service, its identity server} \
        {*}$common \
        -body {
            variable HOST
            identify $HOST kind category
        } -result {service server}

    test identify-int-a-server-that-does-not-exist-is-unreachable \
        {an address at a domain no DNS knows is unreachable, by the server's own refusal} \
        {*}$common \
        -body {
            set r [identify friend@no-such-domain-[clock microseconds].invalid kind reason]
            list [lindex $r 0] [expr {[lindex $r 1] in {remote-server-not-found remote-server-timeout}}]
        } -result {unreachable 1}

    test identify-int-an-address-with-a-space-is-invalid \
        {an address with a space inside is no address, and nothing is asked} \
        {*}$common \
        -body {
            identify "user name@example.local" kind reason
        } -result {invalid syntax}
}
