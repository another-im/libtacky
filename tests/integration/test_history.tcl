# The archive of one's own devices (history.tcl,
# https://ns.another.im/history/0) against a real server: two devices of
# one account find each other through caps, and the queries and pages go
# as iqs between the two full JIDs over the server's routing, sealed.
#
# The history account (htdev, tests/servers/_lib.sh), which no other suite
# uses. Device A is the `tacky` account, a store on disk; device B a second
# libtacky client of htdev beside it with a store of its own. The omemo-bot
# (tests/servers/omemo-bot/with_bot.sh in the chain) writes A OMEMO
# messages before B exists; B's catch-up finds them in the archive, sealed
# to A alone, and keeps them as a run of unreadable messages. What A holds
# and the server does not (an older history) is put into A's store.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::history_int {

    variable HOST example.local
    variable TIMEOUT 30000
    variable ME htdev@example.local
    variable NS https://ns.another.im/history/0
    variable BOT ""
    variable B ""
    variable Seq 0
    variable Events {}
    variable Console {}
    variable Tags {}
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
        set dir [file tempdir tacky-h-twin]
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
        variable Tags
        set Events {}
        set Console {}
        set Tags {}
        server_tacky
        tacky account add -acc $ME -password htdevpass -domain example.local -username htdev
        tacky account enable -acc $ME
        wait_events [list [list message <CatchupDone> -acc $ME -jid ""]] $TIMEOUT
        waitUntil {[[tacky client $ME] omemo device_id] != 0}
        # Both devices' events come here: -device tells whose they speak of.
        foreach ev {Received Progress Pulled Asked Waiting} {
            lappend Tags [tacky listen history <$ev> [list apply {{name ev} {
                lappend ::test::history_int::Events [list $name {*}[dict remove $ev -acc]]
            }} $ev]]
        }
        tacky account xml_console -acc $ME -enabled 1
        lappend Tags [tacky listen account <XmlConsole> -acc $ME ::test::history_int::OnConsole]
    }

    proc cleanup {} {
        variable B
        variable Tags
        foreach t $Tags { catch {tacky unlisten $t} }
        set Tags {}
        if {$B ne ""} { catch {$B omemo retireDevice}; catch {$B destroy} }
        set B ""
        server_tacky_destroy
        variable TwinDir
        if {$TwinDir ne ""} { catch {file delete -force $TwinDir} }
        set TwinDir ""
    }

    # The events named $name so far, of both devices (A verifies B too,
    # so it asks B as B asks it); with $dev only those that speak of it.
    proc evs {name {dev ""}} {
        variable Events
        lmap e $Events {
            if {[lindex $e 0] ne $name} continue
            if {$dev ne "" && [dict getdef [lrange $e 1 end] -device ""] != $dev} continue
            lrange $e 1 end
        }
    }

    # Whether client $c pinned a key for our device $dev (asking for its
    # bundle when not), and holds its seal key when $seal.
    proc knows {c dev {seal 0}} {
        variable ME
        set h [$c omemo handle]
        if {[$c omemo Fingerprint $ME $dev] eq ""} {
            foreach p [$c omemo ListedProfiles $ME $dev] { catch {$c omemo FetchBundle $ME $dev $p} }
            return 0
        }
        if {$seal && [$c pte_seal VerifiedKey $h $dev] eq ""} { return 0 }
        return 1
    }

    # Whether client $c sees our resource $full advertising the feature.
    proc speaks {c full} {
        variable ME
        variable NS
        set res [jid resource $full]
        set entry [dict getdef [$c presence resources -jid $ME] $res {}]
        expr {$NS in [dict getdef [dict getdef $entry client {}] features {}]}
    }

    # The messages of $chat in client $c whose text starts with $prefix:
    # {text transferred_from} each.
    proc rowsOf {c chat prefix} {
        set out {}
        foreach m [$c message messagestore rows $chat] {
            set text [string trimright [dict get $m body]]
            if {$text eq "" || ![string match $prefix* $text]} continue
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

    # The bot writes A $n messages, sealed to the devices htdev has now.
    proc burst {A n} {
        variable ME
        variable BOT
        set v [namespace current]::_prep[incr [namespace current]::Seq]
        set $v 0
        $A omemo prepare_chat -jid $BOT -command [list apply {{v args} { set $v 1 }} $v]
        catch {waitUntil "\[set $v\]" 15000}
        tacky message send -acc $ME -chat $BOT -body "warm up"
        waitUntil {[llength [rowsOf $A $BOT "warm up"]] >= 2}
        set before [llength [rowsOf $A $BOT "burst "]]
        tacky message send -acc $ME -chat $BOT -body "BURST:$n"
        waitUntil {[llength [rowsOf $A $BOT "burst "]] >= $before + $n}
    }

    # B signs in beside A; each knows the other's keys and sees it speak this.
    proc second {A} {
        variable B
        set B [twin devb devb-[clock microseconds]]
        waitUntil {[$B omemo device_id] != 0}
        set devA [$A omemo device_id]
        set devB [$B omemo device_id]
        waitUntil {[knows $B $devA 1] && [knows $A $devB 1]} 45000
        waitUntil {[speaks $B [$A cget -jid]] && [speaks $A [$B cget -jid]]}
        return $B
    }

    # How many stanzas of ours A wrote or read whose child is <$tag/>, and
    # how many of any that hold $needle in clear.
    proc wire {tag {needle ""}} {
        variable Console
        variable NS
        set n 0
        set clear 0
        foreach line $Console {
            lassign $line dir xml
            if {[string first $NS $xml] < 0} continue
            if {[regexp "<$tag\[ >/\]" $xml]} { incr n }
            if {$needle ne "" && [string first $needle $xml] >= 0} { incr clear }
        }
        list $n $clear
    }

    proc old {chat i args} {
        set ts [expr {1600000000000000 + $i * 1000000}]
        dict merge [dict create timestamp $ts chat_jid $chat from_jid $chat from_resource phone \
            body "old $i" server_id old-$chat-$i own_id "" origin_id oo-$chat-$i raw_xml "" encryption omemo] $args
    }

    set common {
        -constraints {withServer omemoBot}
        -setup { ::test::history_int::setup }
        -cleanup { ::test::history_int::cleanup }
    }

    test history-int-an-unverified-device-is-told-nothing \
        {B's catch-up leaves the bot's messages to A unreadable; while neither verified the other B asks nobody anything; once B alone verified A it asks, and A, which did not verify B, refuses without a question to its user: B keeps nothing} \
        {*}$common \
        -body {
            variable ME
            variable BOT
            set A [tacky client $ME]
            burst $A 3
            set B [second $A]
            waitUntil {[unreadable $B $BOT] >= 3} 45000
            $B history ask
            settle 4000
            set quiet [wire info]
            $B omemo trust -jid $ME -device [$A omemo device_id] -state trusted
            waitUntil {[lindex [wire query] 0] >= 1} 20000
            settle 3000
            list quiet $quiet kept [rowsOf $B $BOT "burst "] asked [evs Asked] waiting [evs Waiting] \
                received [evs Received] pages [lindex [wire page] 0] \
                still [expr {[unreadable $B $BOT] >= 3}]
        } -result {quiet {0 0} kept {} asked {} waiting {} received {} pages 0 still 1}

    test history-int-a-verified-device-is-filled-in-after-the-yes \
        {with A and B verified for each other, B's question makes A ask its user and B wait; after `allow` B gets what it could not read, by ids, marked as handed over by A, and no stanza carries a body in clear; with the yes taken back B's next run stays} \
        {*}$common \
        -body {
            variable ME
            variable BOT
            set A [tacky client $ME]
            burst $A 3
            set burst [rowsOf $A $BOT "burst "]
            set B [second $A]
            set devA [$A omemo device_id]
            set devB [$B omemo device_id]
            waitUntil {[unreadable $B $BOT] >= 3} 45000
            # Nothing to pull beyond what the archive has: the asking by ids alone.
            $A omemo trust -jid $ME -device $devB -state trusted
            $B omemo trust -jid $ME -device $devA -state trusted
            waitUntil {[llength [evs Asked $devB]] && [llength [evs Waiting $devA]]} 30000
            set asked [lindex [evs Asked $devB] 0]
            set waiting [lindex [evs Waiting $devA] 0]
            set before [rowsOf $B $BOT "burst "]
            $A history allow -device $devB
            set start [clock milliseconds]
            waitUntil {[llength [rowsOf $B $BOT "burst "]] == 3} 30000
            set took [expr {[clock milliseconds] - $start}]
            waitUntil {[llength [evs Received $devA]]} 5000
            set received [lindex [evs Received $devA] 0]
            set kept [rowsOf $B $BOT "burst "]
            waitUntil {[llength [evs Pulled $devA]]} 60000
            lassign [wire page "burst "] pages clear
            # A's user takes the yes back; a message A holds and B cannot
            # read is asked for and not told.
            $A history deny -device $devB
            set sid fresh-[clock microseconds]
            $A message messagestore store [list [dict create timestamp [clock microseconds] \
                chat_jid $BOT from_jid $BOT from_resource bot body "after the yes went" \
                server_id $sid own_id "" origin_id o-$sid raw_xml "" encryption omemo]]
            $B message messagestore absorbUnreadable $BOT \
                [dict create timestamp [clock microseconds] server_id $sid origin_id o-$sid from_jid $BOT] not_for_us
            variable Events
            set Events {}
            $B history ask
            settle 5000
            list before $before asked [expr {[dict get $asked -device] == $devB}] \
                waiting [expr {[dict get $waiting -device] == $devA}] \
                kept [expr {$kept eq [lmap r $burst { list [lindex $r 0] $devA }]}] \
                within15s [expr {$took <= 15000}] \
                received [expr {[dict get $received -count] >= 3}] [expr {[dict get $received -device] == $devA}] \
                pages [expr {$pages >= 1}] clear $clear \
                after [rowsOf $B $BOT "after the yes"] [evs Received $devA]
        } -result {before {} asked 1 waiting 1 kept 1 within15s 1 received 1 1 pages 1 clear 0 after {} {}}

    test history-int-a-fresh-device-pulls-the-whole-history-in-pages \
        {A holds an older history the server's archive does not: 600 OMEMO messages of one chat, a few of another, a secret chat's and one said under OTR. B, verified and allowed, pulls it by itself: both chats whole, in several pages, marked as handed over by A; the secret chat's and the OTR message never come; nothing of it goes in clear} \
        {*}$common \
        -body {
            variable ME
            set A [tacky client $ME]
            $A setting set -key history_sync -value auto
            set ms [list $A message messagestore]
            set rows {}
            for {set i 1} {$i <= 600} {incr i} { lappend rows [old old@example.local $i] }
            {*}$ms store $rows
            {*}$ms store [list [old few@example.local 1] [old few@example.local 2] \
                [old few@example.local 3 encryption otr body "said under OTR"]]
            set db [set [{*}$ms info vars db]]
            set a [set [{*}$ms info vars account]]
            set chats [encoding convertto utf-8 [list secret@example.local/desk]]
            $db eval {INSERT OR REPLACE INTO module_state(account_id, module, key, value) VALUES ($a, 'otr', 'chats', @chats)}
            {*}$ms store [list [old secret@example.local/desk 1 body "in the secret chat"]]
            set B [second $A]
            set devA [$A omemo device_id]
            set devB [$B omemo device_id]
            $A omemo trust -jid $ME -device $devB -state trusted
            $B omemo trust -jid $ME -device $devA -state trusted
            waitUntil {[llength [evs Pulled $devA]]} 240000
            set got [rowsOf $B old@example.local "old "]
            lassign [wire page "old 300"] pages clear
            list pulled [dict get [lindex [evs Pulled $devA] 0] -kept] \
                old [llength $got] [llength [lsearch -all -inline -index 1 $got $devA]] \
                few [lmap r [rowsOf $B few@example.local ""] { lindex $r 0 }] \
                secret [rowsOf $B secret@example.local/desk ""] \
                pages [expr {$pages >= 4}] clear $clear asked [evs Asked $devB] \
                done [dict get [lindex [$B history devices] 0] pull]
        } -result {pulled 602 old 600 600 few {{old 1} {old 2}} secret {} pages 1 clear 0 asked {} done done}

    test history-int-a-device-back-from-being-away-answers \
        {B wants a message while A is away: nobody answers and nothing is kept on the server; when A is back B asks it by itself and is told} \
        {*}$common \
        -body {
            variable ME
            variable BOT
            variable Events
            set A [tacky client $ME]
            $A setting set -key history_sync -value auto
            set B [second $A]
            set devA [$A omemo device_id]
            set devB [$B omemo device_id]
            $A omemo trust -jid $ME -device $devB -state trusted
            $B omemo trust -jid $ME -device $devA -state trusted
            waitUntil {[llength [evs Pulled $devA]]} 60000
            # A reads a message B cannot, then goes away.
            set sid away-[clock microseconds]
            $A message messagestore store [list [dict create timestamp [clock microseconds] \
                chat_jid $BOT from_jid $BOT from_resource bot body "read while the other was away" \
                server_id $sid own_id "" origin_id o-$sid raw_xml "" encryption omemo]]
            set fullA [$A cget -jid]
            tacky account disable -acc $ME
            waitUntil {![speaks $B $fullA]} 20000
            $B message messagestore absorbUnreadable $BOT \
                [dict create timestamp [clock microseconds] server_id $sid origin_id o-$sid from_jid $BOT] not_for_us
            set Events {}
            $B history ask
            settle 4000
            set away [rowsOf $B $BOT "read while"]
            tacky account enable -acc $ME
            waitUntil {[llength [rowsOf $B $BOT "read while"]] == 1} 60000
            list away $away back [rowsOf $B $BOT "read while"] [expr {[lindex [rowsOf $B $BOT "read while"] 0 1] == $devA}]
        } -match glob -result {away {} back {{{read while the other was away} *}} 1}
}

cleanupTests
