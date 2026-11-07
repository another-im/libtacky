# XEP-0184 Delivery Receipts and XEP-0333 Chat Markers in a 1:1 chat,
# end to end through a real server. rcpta and rcptb are contacts both
# ways; rcptc is a stranger to rcpta (no subscription either way, and no
# suite ever makes one). A send of rcpta's asks for a receipt and is
# markable; rcptb's client answers `received` when it arrives, and
# `displayed` when the user reads it, and rcpta's row moves to `delivered`
# and `read` (message <Status> remote_status). A receipt says we are
# online and reading, so it goes only to a party that sees our presence
# (XEP-0184 §8): rcptc, who does not, gets the message and says nothing.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::receipts_int {

    variable HOST example.local
    variable TIMEOUT 15000
    variable A rcpta@example.local
    variable B rcptb@example.local
    variable C rcptc@example.local
    variable Seq 0

    proc settle {ms} {
        set v [namespace current]::_settle[incr [namespace current]::Seq]
        set $v 0
        after $ms [list set $v 1]
        vwait $v
    }

    # Register a listener, run $script (its last arg) in the caller, and
    # return the event's arguments once it fires; an error on a timeout.
    proc awaitEvent {args} {
        variable TIMEOUT
        set script [lindex $args end]
        set spec [lrange $args 0 end-1]
        set var [namespace current]::_ev[incr [namespace current]::Seq]
        set $var ""
        set tag [tacky listen {*}$spec [list apply {{var argsL} { set $var $argsL }} $var]]
        try {
            uplevel 1 $script
            wait_var $var $TIMEOUT
        } on error {msg} {
            error "no [lrange $spec 0 1] within $TIMEOUT ms ($spec): $msg"
        } finally {
            tacky unlisten $tag
        }
        return [set $var]
    }

    # Every <Status> remote_status told for $acc's chat with $peer, while
    # $script runs and $ms after.
    proc statusesDuring {acc peer ms script} {
        set var [namespace current]::_st[incr [namespace current]::Seq]
        set $var {}
        set tag [tacky listen message <Status> -acc $acc -jid $peer [list apply {{var argsL} {
            if {[dict exists $argsL -remote_status] && [dict get $argsL -remote_status] ne ""} {
                lappend $var [dict get $argsL -remote_status]
            }
        }} $var]]
        try {
            uplevel 1 $script
            settle $ms
        } finally {
            tacky unlisten $tag
        }
        return [set $var]
    }

    proc row {acc chat body} {
        foreach m [dict get [[tacky client $acc] message messagestore get latest $chat] messages] {
            if {[::test::helpers::msgText $m] eq $body} { return $m }
        }
        error "$acc has no row \"$body\" in $chat"
    }

    # The three accounts up, every OMEMO off (the receipts are what is
    # tested, not the encryption), rcpta and rcptb contacts both ways.
    proc setup {} {
        variable HOST
        variable A
        variable B
        variable C
        variable TIMEOUT
        server_tacky
        foreach acc [list $A $B $C] {
            set user [lindex [split $acc @] 0]
            tacky account add -acc $acc -password ${user}pass -domain $HOST -username $user
        }
        foreach acc [list $A $B $C] { tacky account enable -acc $acc }
        wait_events [list \
            [list message <CatchupDone> -acc $A -jid ""] \
            [list message <CatchupDone> -acc $B -jid ""] \
            [list message <CatchupDone> -acc $C -jid ""]] $TIMEOUT
        server_befriend $A $B
        foreach {acc peer} [list $A $B $B $A $A $C $C $A] {
            [tacky client $acc] omemo set_enabled -jid $peer -value 0
        }
    }

    proc cleanup {} {
        catch {tacky setting set -key send_chat_markers -value 1}
        server_tacky_destroy
    }

    # rcpta sends $body to $peer and waits until $peer has it; answers
    # rcpta's row id and $peer's row id.
    proc sendAndWait {peer body} {
        variable A
        set heard [awaitEvent message <New> -acc $peer -jid $A {
            set sent [awaitEvent message <New> -acc $A -jid $peer {
                tacky message send -acc $A -chat $peer -body $body
            }]
        }]
        list [dict get $sent -message id] [dict get $heard -message id]
    }

    set common {
        -constraints withServer
        -setup { ::test::receipts_int::setup }
        -cleanup { ::test::receipts_int::cleanup }
    }

    # The send goes out with <request/> and <markable/>; rcptb's client
    # answers with one `received` (receipt and marker in one stanza), and
    # rcpta's row reads `delivered`, as its <Status> said.
    test receipts-int-a-contact-receipts-what-arrives \
        {a send to a contact turns delivered when the contact's client receipts it} \
        {*}$common \
        -body {
            variable A
            variable B
            set st [awaitEvent message <Status> -acc $A -jid $B -remote_status delivered {
                lassign [sendAndWait $B "receipt please"] aid bid
            }]
            list [dict get $st -remote_status] [dict get $st -id] \
                [dict get [row $A $B "receipt please"] remote_status] \
                [expr {[dict get $st -id] eq $aid}]
        } -match glob -result {delivered * delivered 1}

    # A `displayed` marker covers every message up to the one it names
    # (XEP-0333 §4): rcptb reads the second of two, and both of rcpta's
    # rows read `read`.
    test receipts-int-displayed-reads-up-to-the-marked-message \
        {marking the newer of two sends read turns both read on the sender's side} \
        {*}$common \
        -body {
            variable A
            variable B
            awaitEvent message <Status> -acc $A -jid $B -remote_status delivered {
                sendAndWait $B "first unread"
            }
            awaitEvent message <Status> -acc $A -jid $B -remote_status delivered {
                lassign [sendAndWait $B "second unread"] aid bid
            }
            set got [statusesDuring $A $B 1500 {
                tacky message mark_displayed -acc $B -chat $A -id $bid
            }]
            list [lsort -unique $got] \
                [dict get [row $A $B "first unread"] remote_status] \
                [dict get [row $A $B "second unread"] remote_status]
        } -result {read read read}

    # XEP-0184 §8: a receipt tells that we are online, which only a party
    # that sees our presence may learn. rcptc has no subscription to
    # rcpta's presence, nor rcpta to rcptc's: rcptc's client receives the message and
    # answers nothing, read or not; rcpta's row never moves.
    test receipts-int-a-stranger-gets-no-receipt-or-marker \
        {a stranger who cannot see our presence is sent neither a receipt nor a displayed marker} \
        {*}$common \
        -body {
            variable A
            variable C
            set got [statusesDuring $A $C 2500 {
                lassign [sendAndWait $C "to a stranger"] aid cid
                tacky message mark_displayed -acc $C -chat $A -id $cid
            }]
            list $got [dict get [row $A $C "to a stranger"] remote_status] \
                [expr {[tacky roster subscription -acc $C -jid $A] ni {from both}}]
        } -result {{} none 1}

    # send_chat_markers "0": no receipt and no marker from this
    # installation (rcptb's side), so rcpta's row stays as the server left
    # it; back on, the next read marks everything up to it read.
    test receipts-int-markers-off-says-nothing-until-back-on \
        {with send_chat_markers 0 the contact's client neither receipts nor marks; back on, a read reaches the sender} \
        {*}$common \
        -body {
            variable A
            variable B
            tacky setting set -key send_chat_markers -value 0
            set off [statusesDuring $A $B 2500 {
                lassign [sendAndWait $B "quietly"] aid bid
                tacky message mark_displayed -acc $B -chat $A -id $bid
            }]
            tacky setting set -key send_chat_markers -value 1
            set on [awaitEvent message <Status> -acc $A -jid $B -remote_status read {
                tacky message mark_displayed -acc $B -chat $A -id $bid
            }]
            list $off [dict get $on -id] [expr {[dict get $on -id] eq $aid}] \
                [dict get [row $A $B "quietly"] remote_status]
        } -match glob -result {{} * 1 read}
}

cleanupTests
