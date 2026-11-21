# Messages a device cannot read, asked of another device of the account
# that the user verified (historyrelay.tcl, https://ns.another.im/history-relay/0),
# against a real server: the two devices find each other through caps, the
# request and the answer go as iqs between the two full JIDs over the
# server's routing, sealed.
#
# The history-transfer account (htdev, tests/servers/_lib.sh), which no
# other suite uses. Device A is the `tacky` account, a store on disk;
# device B a second libtacky client of htdev beside it with a store of its
# own (test_history_transfer.tcl makes it the same way). The omemo-bot
# (tests/servers/omemo-bot/with_bot.sh in the chain) writes A OMEMO
# messages before B exists; B's catch-up finds them in the archive, sealed
# to A alone, and keeps them as a run of unreadable messages. Once A and B
# hold each other verified, B asks A and keeps what A read, marked as
# handed over by A. With A's trust in B taken back, B is told nothing.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::history_relay_int {

    variable HOST example.local
    variable TIMEOUT 30000
    variable ME htdev@example.local
    variable BOT ""
    variable B ""
    variable Seq 0
    variable Events {}
    variable Console {}
    variable ConsoleTag ""
    variable TwinDir ""

    if {[info exists ::env(OMEMO_BOT_LEGACY_JID)] && $::env(OMEMO_BOT_LEGACY_JID) ne ""} {
        set BOT $::env(OMEMO_BOT_LEGACY_JID)
    } elseif {[info exists ::env(OMEMO_BOT_JID)]} {
        set BOT $::env(OMEMO_BOT_JID)
    }
    ::tcltest::testConstraint omemoBot [expr {$BOT ne ""}]

    proc settle {ms} {
        set v [namespace current]::_settled[incr [namespace current]::Seq]
        after $ms [list set $v 1]
        vwait $v
    }

    proc waitUntil {script {ms 30000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {[clock milliseconds] < $deadline} {
            if {[uplevel 1 [list expr $script]]} return
            settle 100
        }
        error "never true within ${ms} ms: $script"
    }

    # Another session of htdev outside tacky's account table.
    proc twin {name resource} {
        variable HOST
        set dir [file tempdir tacky-hr-twin]
        set [namespace current]::TwinDir $dir
        set c [tacky_client [namespace current]::$name -username htdev \
            -password htdevpass -host $HOST -resource $resource -owner ::tacky \
            -cache-dir [file join $dir cache] -data-dir [file join $dir data] \
            -core [tacky::xmpp::session::core_open] {*}[server_args]]
        $c connect
        waitUntil {[jid resource [$c cget -jid]] ne "" && [$c conn isReady]}
        return $c
    }

    proc OnConsole {ev} {
        variable Console
        lappend Console [list [dict get $ev -dir] [dict get $ev -xml]]
    }

    proc setup {} {
        variable ME
        variable TIMEOUT
        variable Events
        variable Console
        variable ConsoleTag
        set Events {}
        set Console {}
        server_tacky
        tacky account add -acc $ME -password htdevpass -domain example.local -username htdev
        tacky account enable -acc $ME
        wait_events [list [list message <CatchupDone> -acc $ME -jid ""]] $TIMEOUT
        waitUntil {[[tacky client $ME] omemo device_id] != 0}
        tacky listen historyrelay <Relayed> [list apply {{ev} {
            lappend ::test::history_relay_int::Events [dict remove $ev -acc]
        }}]
        tacky account xml_console -acc $ME -enabled 1
        set ConsoleTag [tacky listen account <XmlConsole> -acc $ME ::test::history_relay_int::OnConsole]
    }

    proc cleanup {} {
        variable B
        variable ConsoleTag
        if {$ConsoleTag ne ""} { catch {tacky unlisten $ConsoleTag} }
        set ConsoleTag ""
        if {$B ne ""} { catch {$B omemo retireDevice}; catch {$B destroy} }
        set B ""
        server_tacky_destroy
        variable TwinDir
        if {$TwinDir ne ""} { catch {file delete -force $TwinDir} }
        set TwinDir ""
    }

    # Whether client $c pinned a key for our device $dev (asking for its
    # bundle when not), and holds its seal key when $seal.
    proc knows {c dev {seal 0}} {
        set h [$c omemo handle]
        if {[$c historytransfer Pinned $h $dev] eq ""} { return 0 }
        if {$seal && [$c pte_seal VerifiedKey $h $dev] eq ""} { return 0 }
        return 1
    }

    # Whether client $c sees our resource $full advertising the relay.
    proc speaks {c full} {
        variable ME
        set res [jid resource $full]
        set entry [dict getdef [$c presence resources -jid $ME] $res {}]
        expr {"https://ns.another.im/history-relay/0" in [dict getdef [dict getdef $entry client {}] features {}]}
    }

    # The messages of $chat in client $c whose text starts with $prefix:
    # {text transferred_from} each.
    proc rowsOf {c chat prefix} {
        set out {}
        foreach m [dict get [$c message messagestore get latest $chat] messages] {
            set text [string trimright [::test::helpers::msgText $m]]
            if {![string match $prefix* $text]} continue
            lappend out [list $text [dict getdef $m transferred_from 0]]
        }
        lsort $out
    }

    # How many of $chat's messages client $c counts unreadable in its runs.
    proc unreadable {c chat} {
        set n 0
        foreach m [dict get [$c message messagestore get latest $chat] messages] {
            if {[dict getdef $m content type ""] eq "unreadable"} {
                incr n [dict getdef $m content count 0]
            }
        }
        return $n
    }

    set common {
        -constraints {withServer omemoBot}
        -setup { ::test::history_relay_int::setup }
        -cleanup { ::test::history_relay_int::cleanup }
    }

    test history-relay-int-a-verified-device-is-handed-what-it-could-not-read \
        {B's catch-up leaves the bot's messages to A unreadable; once A and B hold each other verified, B gets them from A within 15 s, marked as handed over by A, and no relay stanza carries a body in clear; with A's trust in B taken back, B's next run stays} \
        {*}$common \
        -body {
            variable ME
            variable B
            variable BOT
            variable Events
            variable Console
            set A [tacky client $ME]
            set devA [$A omemo device_id]
            # The bot writes A three messages, sealed to the devices htdev
            # has now: A alone.
            set v [namespace current]::_prep[incr [namespace current]::Seq]
            set $v 0
            $A omemo prepare_chat -jid $BOT -command [list apply {{v args} { set $v 1 }} $v]
            catch {waitUntil "\[set $v\]" 15000}
            tacky message send -acc $ME -chat $BOT -body "warm up"
            waitUntil {[llength [rowsOf $A $BOT "warm up"]] >= 2}
            tacky message send -acc $ME -chat $BOT -body "BURST:3"
            waitUntil {[llength [rowsOf $A $BOT "burst "]] == 3}
            set burst [rowsOf $A $BOT "burst "]
            # B signs in: its catch-up stores them as a run.
            set B [twin devb devb-[clock microseconds]]
            waitUntil {[$B omemo device_id] != 0}
            set devB [$B omemo device_id]
            waitUntil {[unreadable $B $BOT] >= 3} 45000
            set before [rowsOf $B $BOT "burst "]
            # Each holds the other verified, as omemo-link would leave them.
            waitUntil {[knows $B $devA 1] && [knows $A $devB]}
            waitUntil {[speaks $B [$A cget -jid]] && [speaks $A [$B cget -jid]]}
            $A omemo trust -jid $ME -device $devB -state trusted
            $B omemo trust -jid $ME -device $devA -state trusted
            set start [clock milliseconds]
            waitUntil {[llength [rowsOf $B $BOT "burst "]] == 3} 15000
            set took [expr {[clock milliseconds] - $start}]
            waitUntil {[llength $Events]} 5000
            set relayed [lindex $Events 0]
            set kept [rowsOf $B $BOT "burst "]
            # (The bot's echo of the warm-up came the same way: at least 3.)
            # No relay stanza A wrote or read holds a body in clear.
            set clear 0
            set relayStanzas 0
            foreach line $Console {
                lassign $line dir xml
                if {[string first https://ns.another.im/history-relay/0 $xml] < 0} continue
                incr relayStanzas
                if {[string first "burst " $xml] >= 0} { incr clear }
            }
            # A takes its trust in B back; a message A holds and B cannot
            # read is asked for and not told.
            $A omemo trust -jid $ME -device $devB -state untrusted
            set sid fresh-[clock microseconds]
            $A message messagestore store [list [dict create timestamp [clock microseconds] \
                chat_jid $BOT from_jid $BOT from_resource bot body "after the trust went" \
                server_id $sid own_id "" origin_id o-$sid raw_xml "" encryption omemo]]
            $B message messagestore absorbUnreadable $BOT \
                [dict create timestamp [clock microseconds] server_id $sid origin_id o-$sid from_jid $BOT] not_for_us
            set Events {}
            $B historyrelay ask
            settle 5000
            list before $before \
                kept [expr {$kept eq [lmap r $burst { list [lindex $r 0] $devA }]}] \
                within15s [expr {$took <= 15000}] \
                relayed [expr {[dict get $relayed -count] >= 3}] [expr {[dict get $relayed -device] == $devA}] \
                [expr {$BOT in [dict get $relayed -chats]}] \
                stanzas [expr {$relayStanzas >= 2}] clear $clear \
                after [rowsOf $B $BOT "after the trust"] [llength $Events] [expr {[unreadable $B $BOT] >= 1}]
        } -result {before {} kept 1 within15s 1 relayed 1 1 1 stanzas 1 clear 0 after {} 0 1}
}

cleanupTests
