# How many sealed receipts and markers an archive gets (message/tickwait.tcl):
# ticka and tickb, contacts with three devices each, all on OMEMO 2, write a
# hundred messages to each other, once with no chat open and once with the
# chat open on one device of each. Every message is ticked on the device that
# sent it, delivered or read as before, and within the time a tick may take;
# the archive holds about one bodiless envelope a message, not one from each
# device. Whether the server names #sealed-signals is not asked here: the
# clients take it as said, since what is tested is what any server does with
# such stanzas (their carbons, their archive). The last case has the device
# that would answer first die while it waits.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::testhelpers::mock
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::ticks_int {
    variable HOST example.local
    variable A ticka@example.local
    variable B tickb@example.local
    variable Extra {}
    variable Seq 0
    # The messages a case writes, half from each side.
    variable N 100

    proc settle {ms} {
        set v [namespace current]::_settle[incr [namespace current]::Seq]
        set $v 0
        after $ms [list set $v 1]
        vwait $v
    }

    proc waitUntil {script {ms 20000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {![uplevel 1 [list expr $script]]} {
            if {[clock milliseconds] > $deadline} { error "never true within $ms ms: $script" }
            settle 50
        }
    }

    proc peerOf {acc} {
        variable A; variable B
        expr {$acc eq $A ? $B : $A}
    }

    # A device more of $acc; ARGS over how it is dialled.
    proc device {acc name args} {
        variable HOST; variable Extra
        set user [lindex [split $acc @] 0]
        set c [tacky_client [namespace current]::$user$name -username $user -password ${user}pass \
            -host $HOST -resource $name -owner ::tacky \
            -core [tacky::xmpp::session::core_open] {*}[server_args] {*}$args]
        lappend Extra $c
        $c connect
        waitUntil {[jid resource [$c cget -jid]] ne "" && [$c conn isReady]}
        return $c
    }

    # Both accounts up, each with the devices MORE names for it beside its
    # first: {ACC NAME ARGS} each.
    proc setup {{more ""}} {
        variable HOST; variable A; variable B; variable Extra
        set Extra {}
        mock_rename ::tacky_message_sealedsignals ServerTakes ServerTakes.real
        mock_proc ::tacky_message_sealedsignals ServerTakes {domain} { return 1 }
        server_tacky
        foreach acc [list $A $B] {
            set user [lindex [split $acc @] 0]
            tacky account add -acc $acc -password ${user}pass -domain $HOST -username $user
            tacky account enable -acc $acc
        }
        wait_events [list \
            [list message <CatchupDone> -acc $A -jid ""] \
            [list message <CatchupDone> -acc $B -jid ""]] 20000
        server_befriend $A $B
        if {$more eq ""} {
            set more [list [list $A two] [list $A three] [list $B two] [list $B three]]
        }
        foreach d $more { device {*}$d }
        # Each device knows all of them, and whose client each is.
        foreach acc [list $A $B] {
            foreach c [clients $acc] {
                foreach jid [list $A $B] {
                    set n [llength [clients $jid]]
                    # Asked for, as a chat that is opened does: MongooseIM
                    # does not send every new device a contact's list.
                    $c omemo prepare_chat -jid $jid
                    waitUntil {[llength [$c omemo device_list -jid $jid]] >= $n} 30000
                    waitUntil {[known $c $jid] == $n} 30000
                }
            }
        }
        # Sessions both ways, before what is counted.
        foreach acc [list $A $B] {
            foreach c [clients $acc] {
                $c message send -chat [peerOf $acc] -body "warm [$c cget -jid]"
                settle 500
            }
        }
        foreach acc [list $A $B] {
            foreach c [clients $acc] {
                waitUntil {[$c omemo EnvelopeAlone [peerOf $acc]]} 30000
            }
        }
        settle 3000
    }

    proc known {c jid} {
        set n 0
        dict for {- e} [$c presence resources -jid $jid] {
            if {"https://ns.another.im/hints/0" in [dict getdef [dict get $e client] features {}]} { incr n }
        }
        return $n
    }

    proc clients {acc} {
        variable Extra
        set user [lindex [split $acc @] 0]
        list [tacky client $acc] {*}[lsearch -all -inline $Extra *::$user*]
    }

    proc cleanup {} {
        variable Extra
        foreach c $Extra {
            catch {$c omemo retireDevice}
            catch {$c destroy}
        }
        set Extra {}
        server_tacky_destroy
        catch {
            mock_rename ::tacky_message_sealedsignals ServerTakes {}
            mock_rename ::tacky_message_sealedsignals ServerTakes.real ServerTakes
        }
    }

    # {with a body, sealed with none} in $acc's archive since $start; Got has
    # {id kind from} of each stanza.
    proc archive {acc start} {
        variable Got {}
        variable Fin
        set c [tacky client $acc]
        $c bus subscribe ticksread <Message> [list apply {{args} {
            foreach res [xsearch [lindex $args end] result -ns urn:xmpp:mam:2] {
                if {![string match ticks* [xsearch $res -get @queryid]]} continue
                foreach m [xsearch $res forwarded -ns urn:xmpp:forward:0 message] {
                    lappend ::test::ticks_int::Got [list [xsearch $res -get @id] \
                        [expr {[llength [xsearch $m body]] ? "body" : [llength [xsearch $m encrypted payload]] ? "sealed" : "other"}] \
                        [xsearch $m -get @from]]
                }
            }
        }}]
        set after ""
        for {set page 0} {$page < 50} {incr page} {
            set Fin ""
            $c iq request -type set -timeout 0 -payload [j query -ns urn:xmpp:mam:2 -queryid ticks$page {
                j x -ns jabber:x:data -type submit {
                    j field -var FORM_TYPE -type hidden { j value -body urn:xmpp:mam:2 }
                    j field -var start { j value -body $start }
                }
                j set -ns http://jabber.org/protocol/rsm {
                    j max -body 100
                    if {$after ne ""} { j after -body $after }
                }
            }] -command [list apply {{st args} { set ::test::ticks_int::Fin $st }}]
            waitUntil {$::test::ticks_int::Fin ne ""}
            set fin [lindex [xsearch $Fin fin -ns urn:xmpp:mam:2] 0]
            if {$fin eq ""} { error "the archive did not answer: $Fin" }
            set last [xsearch $fin set -ns http://jabber.org/protocol/rsm last -get body]
            if {[xsearch $fin -get @complete] eq "true" || $last eq "" || $last eq $after} break
            set after $last
        }
        $c bus unsubscribe ticksread
        set kinds [lmap g [lsort -unique $Got] { lindex $g 1 }]
        list [llength [lsearch -all $kinds body]] [llength [lsearch -all $kinds sealed]]
    }

    # N messages, each side in turn, every $pace ms. With $open 1 the chat is
    # open on the first device of each, which marks what comes; the others are
    # not in use. Answers
    # {messages archived, sealed bodiless ones archived, messages with $tick
    # where they were sent, the longest wait for a tick in ms}.
    proc run {open pace tick} {
        variable A; variable B; variable N; variable Sent; variable Slow; variable Extra
        foreach c $Extra { $c set_active [expr {!$open}] }
        settle 1100
        set start [clock format [clock seconds] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
        settle 1100
        set tags {}
        array unset Sent
        set Slow 0
        foreach acc [list $A $B] {
            lappend tags [tacky listen message <Status> -acc $acc -jid [peerOf $acc] [list apply {{acc argsL} {
                variable Sent; variable Slow
                if {[dict getdef $argsL -remote_status none] ni {delivered read}} return
                set k $acc,[dict get $argsL -id]
                if {![info exists Sent($k)] || $Sent($k) == 0} return
                set Slow [expr {max($Slow, [clock milliseconds] - $Sent($k))}]
                set Sent($k) 0
            } ::test::ticks_int} $acc]]
            lappend tags [tacky listen message <New> -acc $acc -jid [peerOf $acc] [list apply {{acc open argsL} {
                variable Sent
                set m [dict get $argsL -message]
                if {[dict get $m is_outgoing]} {
                    set Sent($acc,[dict get $m id]) [clock milliseconds]
                } elseif {$open} {
                    after 0 [list tacky message mark_displayed -acc $acc -chat [::test::ticks_int::peerOf $acc] -id [dict get $m id]]
                }
            } ::test::ticks_int} $acc $open]]
        }
        for {set i 0} {$i < $N} {incr i} {
            set acc [lindex [list $A $B] [expr {$i / 5 % 2}]]
            tacky message send -acc $acc -chat [peerOf $acc] -body "tick $start $i"
            settle $pace
        }
        settle 6000
        foreach t $tags { tacky unlisten $t }
        set ticked 0
        foreach acc [list $A $B] {
            foreach m [dict get [[tacky client $acc] message messagestore get latest [peerOf $acc] 300] messages] {
                if {![string match "tick $start *" [::test::helpers::msgText $m]] || ![dict get $m is_outgoing]} continue
                if {[dict get $m remote_status] eq $tick || $tick eq "delivered" && [dict get $m remote_status] eq "read"} { incr ticked }
            }
        }
        lassign [archive $A $start] bodies sealed
        puts "ticks: open $open, a message each $pace ms: $bodies messages, $sealed sealed bodiless, $ticked ticked $tick, slowest tick $Slow ms"
        list $bodies $sealed $ticked $Slow
    }

    set common {
        -constraints withServer
        -setup { ::test::ticks_int::setup }
        -cleanup { ::test::ticks_int::cleanup }
    }

    test ticks-int-one-receipt-a-message \
        {no chat open: each of a hundred messages is delivered where it was sent, on the word of one device or two, not of all three} \
        {*}$common -body {
            lassign [run 0 300 delivered] bodies sealed ticked slow
            list $bodies [expr {$sealed >= 100 && $sealed <= 180}] $ticked [expr {$slow < 3000}]
        } -result {100 1 100 1}

    test ticks-int-an-open-chat-marks-for-all \
        {the chat open on one device of each: every message is read where it was sent, with fewer markers and receipts than messages} \
        {*}$common -body {
            lassign [run 1 300 read] bodies sealed ticked slow
            list $bodies [expr {$sealed >= 20 && $sealed <= 100}] $ticked [expr {$slow < 3000}]
        } -result {100 1 100 1}

    # The device in use waits the shorter time, so the other counts on it; one
    # that dies in its wait leaves no carbon, and the other's own wait ends.
    # Dies: its socket is cut on the way, its client gone with nothing sent
    # that waited. Last here: its session stays on the server for a while.
    test ticks-int-the-first-to-answer-dies-while-it-waits \
        {tickb's device in use is cut off and gone while its receipt waits: the message is ticked by the device not in use, once, by the end of that one's wait} \
        -constraints withServer \
        -setup {
            variable Proxy [TcpProxy [namespace current]::tickproxy [server_address] $::test::server::PORT]
            setup [list [list $::test::ticks_int::B two -connect-host 127.0.0.1 -port [$Proxy port]] \
                [list $::test::ticks_int::A two]]
        } -body {
            variable A; variable B; variable Extra; variable Proxy; variable Got; variable Times
            set used [lindex $Extra 0]
            set idle [tacky client $B]
            $used set_active 1
            $idle set_active 0
            settle 1100
            set start [clock format [clock seconds] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
            settle 1100
            array unset Times
            # What each row was told; ticka's other device tells of its own copy.
            array set Times {told {} came 0}
            set tags [list [tacky listen message <New> -acc $B -jid $A [list apply {{argsL} {
                set ::test::ticks_int::Times(came) [clock milliseconds]
            }}]] [tacky listen message <Status> -acc $A -jid $B [list apply {{argsL} {
                if {[dict getdef $argsL -remote_status none] ni {delivered read}} return
                lappend ::test::ticks_int::Times(told) [dict get $argsL -id] [clock milliseconds]
            }}]]]
            set waiting [lindex [$used message tickwait info vars Waiting] 0]
            tacky message send -acc $A -chat $B -body "who answers"
            set until [expr {[clock milliseconds] + 10000}]
            while {![dict size [set $waiting]] && [clock milliseconds] < $until} { settle 5 }
            set died [dict size [set $waiting]]
            $Proxy refuse 1
            $Proxy kill
            $used bus unsubscribe $used.message.tickwait
            $used destroy
            set Extra [lrange $Extra 1 end]
            set silent [expr {![llength $Times(told)]}]
            settle 5000
            foreach t $tags { tacky unlisten $t }
            lassign [archive $A $start] bodies
            # tickb's alone: ticka, who writes, marks what stood above as read.
            set from [lmap g [lsort -unique $Got] {
                lassign $g - kind who
                if {$kind ne "sealed" || [jid bare $who] ne $B} continue
                set who
            }]
            set ticks {}
            foreach m [dict get [[tacky client $A] message messagestore get latest $B 20] messages] {
                if {[::test::helpers::msgText $m] ne "who answers"} continue
                foreach {id at} $Times(told) { if {$id eq [dict get $m id]} { lappend ticks $at } }
            }
            set took [expr {[llength $ticks] ? [lindex $ticks 0] - $Times(came) : -1}]
            set end [lindex $::tacky_message_tickwait::WaitIdle 1]
            puts "ticks: the device in use died waiting ($died): [llength $from] receipt(s) in the archive, [llength $ticks] tick(s), $took ms after it came"
            # Half a second for the way back.
            list $died $silent $bodies [expr {$from eq [list [$idle cget -jid]]}] [llength $ticks] \
                [expr {$took >= 0 && $took <= $end + 500}]
        } -cleanup {
            cleanup
            catch {$Proxy destroy}
        } -result {1 1 1 1 1 1}
}

cleanupTests
