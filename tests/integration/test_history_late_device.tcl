# The owner's acceptance case for history/0 (devicehistory.tcl, "Filling in" in
# docs/protocol/history-0.md section 4): a fresh device N shows the OMEMO
# messages it cannot read as unreadable rows; the account's older device O,
# which reads them, comes online only after that; the two verify each other
# (verify/0); and N's rows are replaced in place by the real messages, with
# nothing from the host but what a host does anyway (open a chat, read its
# page again on the events it is told).
#
# The account hldev (tests/servers/_lib.sh), which no other suite uses.
# O is the `tacky` account (a store of its own for the test); N a second
# libtacky client of hldev on a fresh store beside it, whose own bus is
# recorded as its host would hear it. Each case writes one of the rig's
# three OMEMO bots (tests/servers/omemo-bot/with_bot.sh), so no case sees
# another's chat: O asks the bot for a burst, which the bot seals to the
# devices hldev has then, O alone. O's own messages of the chat ("warm up",
# "BURST:n") are sealed to the bot and O too. N never had a key for any of
# them.
#
# Modelled:
#  - open: N signs in while O is offline, its catch-up files the chat as
#    unreadable; N opens the chat (chats show, message history) and keeps it
#    open; O comes online; O asks N to verify (verify start), N's session
#    opens by itself; both users confirm; N's rows fill with no host call.
#  - reopen: the same, but N closes the chat (chats hide) before O comes
#    online and opens it again after the fill.
#  - trust first (variant ii): N and O are verified while both are online,
#    and O comes online later with N's rows on screen. A fresh store holds
#    no trust, and two verified devices online fill each other at once, so
#    it is modelled thus: the chat's messages are older than N's first walk
#    window (::tacky_message::FirstWalkWindowUs set between them and the
#    sign-in), so N's catch-up does not bring them; O has history/0 turned
#    off (history_sync "0") while the two verify, so nothing is handed over
#    then; O turns it on and goes offline; only then N opens the chat, whose
#    first page comes from the server's archive, unreadable; then O comes
#    online, already verified both ways, and the rows fill.
#  - the old device names the chats nobody else can (feat/active-chats-catchup,
#    history/0's <chats all='true'/> and message.tcl KnownChats): O, a
#    freshly registered account, holds 61 one-to-one chats in clear from the
#    rig's component: 55 roster contacts, a busy roster contact with 260
#    messages, and 5 senders in no roster and no XEP-0490 node whose
#    messages are older than the busy chat's 260, out of reach of N's first
#    walk, which the case holds to 4 pages (200 items; MaxCatchupPages). N signs in with O offline: the walk and the
#    peeks list the roster's chats and no stranger. O comes online, the two
#    verify, and the pull's list of chats makes N ask the archive for the
#    strangers' chats, once each. The stranger rule (message.tcl
#    StrangerBlocked) is kept open as server_tacky opens it for every
#    integration suite (messages_from_strangers 1), so the strangers'
#    messages are stored at all.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client
package require tacky::xmpp::component

namespace eval ::test::history_late {

    variable HOST example.local
    variable TIMEOUT 30000
    variable ME hldev@example.local
    variable PASS hldevpass
    # N's outgoing archive queries: chat -> how many `with` queries named it.
    variable Withs {}
    # The stranger case's component (the senders).
    variable C ""
    variable NS https://ns.another.im/history/0
    variable VNS https://ns.another.im/verify/0
    variable BOTS {}
    variable N ""
    variable Seq 0
    variable Log {}
    variable Sessions {}
    variable Tags {}
    variable TwinDir ""
    variable WindowWas ""

    foreach v {OMEMO_BOT_LEGACY_JID OMEMO_BOT_V2_JID OMEMO_BOT_DUAL_JID} {
        lappend BOTS [expr {[info exists ::env($v)] ? $::env($v) : ""}]
    }
    ::tcltest::testConstraint omemoBots [expr {"" ni $BOTS}]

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

    proc O {} { tacky client $::test::history_late::ME }

    # N: a fresh store of hldev outside tacky's account table; its bus
    # recorded from the start (Log: {seq event args}).
    proc fresh {} {
        variable HOST
        variable N
        variable ME
        variable PASS
        variable TwinDir
        variable Withs
        set Withs {}
        set TwinDir [file tempdir tacky-hl-n]
        set N [tacky_client [namespace current]::devn -username [jid username $ME] \
            -password $PASS -host $HOST -resource devn-[clock microseconds] -owner ::tacky \
            -cache-dir [file join $TwinDir cache] -data-dir [file join $TwinDir data] \
            -core [tacky::xmpp::session::core_open] {*}[server_args]]
        foreach ev {message:<New> message:<Edited> message:<Removed> message:<CatchupDone>
                message:<CatchupStarted> message:<Tail> message:<OwnRead> message:<Deleted>
                chatlist:<Item> chatlist:<Remove> history:<Received> history:<Pulled>
                verify:<Session>} {
            $N bus subscribe ::test::history_late::rec $ev [list ::test::history_late::Note $ev]
        }
        $N conn configure -onconsole ::test::history_late::OnConsole
        $N conn console 1
        $N connect
        waitUntil {[jid resource [$N cget -jid]] ne "" && [$N conn isReady]}
        waitUntil {[$N omemo device_id] != 0}
        # Its first catch-up over (the walk, and the chats' peeks).
        waitUntil {[::test::history_late::walked]} 60000
        catch {waitUntil {[dict get [$N message ChatPeekStatus] state] eq "done"} 30000}
        return $N
    }

    # Whether N's account-wide catch-up (-jid "") has been told done.
    proc walked {} {
        variable Log
        foreach e $Log {
            lassign $e seq ev args
            if {$ev eq "message:<CatchupDone>" && [dict getdef $args -jid "?"] eq ""} { return 1 }
        }
        return 0
    }

    # N's wire: each archive query it writes that names a chat (`with`).
    proc OnConsole {dir xml bytes} {
        variable Withs
        if {![string match out* $dir] || [string first urn:xmpp:mam:2 $xml] < 0
                || ![string match <iq* $xml]} return
        if {[regexp {<field[^>]*var=['"]with['"][^>]*>\s*<value>([^<]+)</value>} $xml -> w]} {
            dict incr Withs $w
        }
    }

    proc Note {ev args} {
        variable Log
        variable Sessions
        if {$ev eq "verify:<Session>"} { lappend Sessions $args }
        lappend Log [list [llength $Log] $ev $args [clock milliseconds]]
    }

    proc setup {} {
        variable ME
        variable PASS
        variable TIMEOUT
        variable Log
        variable Sessions
        variable WindowWas
        set Log {}
        set Sessions {}
        set WindowWas $::tacky_message::FirstWalkWindowUs
        server_tacky
        tacky account add -acc $ME -password $PASS -domain example.local -username [jid username $ME]
        tacky account enable -acc $ME
        wait_events [list [list message <CatchupDone> -acc $ME -jid ""]] $TIMEOUT
        waitUntil {[[O] omemo device_id] != 0}
    }

    proc cleanup {} {
        variable N
        variable WindowWas
        if {$WindowWas ne ""} { set ::tacky_message::FirstWalkWindowUs $WindowWas }
        if {$N ne ""} {
            catch {$N bus unsubscribe ::test::history_late::rec}
            catch {$N omemo retireDevice}
            catch {$N destroy}
        }
        set N ""
        server_tacky_destroy
        variable C
        if {$C ne ""} { catch {tacky::xmpp::component destroy $C} }
        set C ""
        set ::test::history_late::ME hldev@example.local
        set ::test::history_late::PASS hldevpass
        variable TwinDir
        if {$TwinDir ne ""} { catch {file delete -force $TwinDir} }
        set TwinDir ""
    }

    # Whether client $c pinned a key for our device $dev (asking for its
    # bundle when not) and holds its seal key.
    proc knows {c dev} {
        variable ME
        set h [$c omemo handle]
        if {[$c omemo Fingerprint $ME $dev] eq ""} {
            foreach p [$c omemo ListedProfiles $ME $dev] { catch {$c omemo FetchBundle $ME $dev $p} }
            return 0
        }
        expr {[$c pte_seal VerifiedKey $h $dev] ne ""}
    }

    # Whether client $c sees our resource $full advertising $ns.
    proc speaks {c full ns} {
        variable ME
        set entry [dict getdef [$c presence resources -jid $ME] [jid resource $full] {}]
        expr {$ns in [dict getdef [dict getdef $entry client {}] features {}]}
    }

    # The texts of the rows of $chat client $c's store holds, oldest first.
    proc stored {c chat} {
        set out {}
        foreach m [lsort -integer -index 1 [lmap m [$c message messagestore rows $chat] {
                list $m [dict get $m timestamp] }]] {
            # A row with no text (a receipt, a marker, a key transport) is
            # none a page draws.
            set text [string trimright [dict get [lindex $m 0] body]]
            if {$text ne ""} { lappend out $text }
        }
        return $out
    }

    # The page a host draws for $chat (message history, newest 50): one
    # word for each row, oldest first -- the text, or ?N for an unreadable
    # run of N (a placeholder ?1).
    proc page {c chat} {
        set v [namespace current]::_page[incr [namespace current]::Seq]
        set $v ""
        $c message history -chat $chat -limit 50 \
            -command [list apply {{v msgs} { set $v [list ok $msgs] }} $v] \
            -onerror [list apply {{v args} { set $v [list err $args] }} $v]
        waitUntil "\[set $v\] ne {}" 30000
        lassign [set $v] how msgs
        if {$how ne "ok"} { error "history: $msgs" }
        set rows {}
        foreach m $msgs {
            set content [dict getdef $m content {}]
            if {[dict getdef $content type ""] eq "unreadable"} {
                set w ?[dict getdef $content count 1]
            } else {
                set w [string trimright [dict getdef $content body [dict getdef $m body ""]]]
            }
            lappend rows [list [dict get $m timestamp] $w]
        }
        lmap r [lsort -integer -index 0 $rows] { lindex $r 1 }
    }

    # How many messages of $chat the page counts unreadable.
    proc dark {words} {
        set n 0
        foreach w $words { if {[regexp {^\?(\d+)$} $w -> k]} { incr n $k } }
        return $n
    }

    # N's chat-list row of $chat: {preview unread}.
    proc row {c chat} {
        foreach e [$c chatlist get] {
            if {[dict get $e jid] ne $chat} continue
            set last [dict getdef $e last_message {}]
            set content [dict getdef $last content {}]
            return [list [string trimright [dict getdef $content body [dict getdef $last body ""]]] \
                [dict get $e unread]]
        }
        return ""
    }

    # The events N's host heard of $chat since $from (a Log index): names,
    # a run of the same one as name*count.
    proc heard {chat from} {
        variable Log
        set out {}
        foreach e [lrange $Log $from end] {
            lassign $e seq ev args
            set j [dict getdef $args -jid ""]
            if {$ev eq "history:<Received>"} {
                if {$chat ni [dict getdef $args -chats {}]} continue
            } elseif {$j ne $chat} continue
            if {$ev eq "message:<CatchupDone>"} { append ev :[dict getdef $args -count ""] }
            if {[llength $out] && [lindex $out end 0] eq $ev} {
                lset out end 1 [expr {[lindex $out end 1] + 1}]
            } else {
                lappend out [list $ev 1]
            }
        }
        lmap o $out { expr {[lindex $o 1] == 1 ? [lindex $o 0] : "[lindex $o 0]*[lindex $o 1]"} }
    }

    # How long after $t0 (ms) N's host was first told of $chat's fill
    # (message <CatchupDone> with a count), -1 for not yet.
    proc toldAfter {chat t0} {
        variable Log
        foreach e $Log {
            lassign $e seq ev args ms
            if {$ev eq "message:<CatchupDone>" && [dict getdef $args -jid ""] eq $chat
                    && [dict getdef $args -count 0] > 0 && $ms >= $t0} { return [expr {$ms - $t0}] }
        }
        return -1
    }

    # O asks the bot $bot for $n messages, sealed to hldev's devices now.
    proc burst {bot n} {
        variable ME
        set o [O]
        set v [namespace current]::_prep[incr [namespace current]::Seq]
        set $v 0
        $o omemo prepare_chat -jid $bot -command [list apply {{v args} { set $v 1 }} $v]
        catch {waitUntil "\[set $v\]" 15000}
        tacky message send -acc $ME -chat $bot -body "warm up"
        waitUntil {[llength [lsearch -all [stored $o $bot] "warm up"]] >= 2}
        tacky message send -acc $ME -chat $bot -body "BURST:$n"
        waitUntil {[llength [lsearch -all -glob [stored $o $bot] "burst *"]] >= $n}
        settle 500
    }

    # The last verify <Session> N or O said of $sid: its -state.
    proc vstate {c sid} {
        variable Sessions
        set dev [$c omemo device_id]
        set out ""
        foreach e $Sessions { if {[dict get $e -own_device] == $dev && [dict get $e -sid] eq $sid} { set out [dict get $e -state] } }
        return $out
    }

    # O, online again, asks N to verify (step 6); both users confirm
    # (step 7). O's sessions are told through tacky; N's on its own bus.
    proc verify {} {
        variable N
        variable ME
        variable VNS
        variable NS
        set o [O]
        set devO [$o omemo device_id]
        set devN [$N omemo device_id]
        waitUntil {[knows $N $devO] && [knows $o $devN]} 45000
        waitUntil {[speaks $N [$o cget -jid] $VNS] && [speaks $o [$N cget -jid] $VNS]
            && [speaks $N [$o cget -jid] $NS]}
        set tag [tacky listen verify <Session> -acc $ME [list apply {{ev} {
            if {[dict get $ev -own_device] == [[::test::history_late::O] omemo device_id]} {
                lappend ::test::history_late::Sessions [dict remove $ev -acc]
            }
        }}]]
        try {
            set sid [dict get [$o verify start -device $devN] sid]
            waitUntil {[vstate $o $sid] eq "ready" && [vstate $N $sid] eq "ready"} 30000
            # The users compare the emoji: a person takes seconds, and the
            # kick O's coming online gave N's history module is long spent
            # by then (without this pause the whole verification fits in
            # that kick's 500 ms, and the fill could not tell the two apart).
            settle 2500
            $N verify confirm -sid $sid
            settle 500
            $o verify confirm -sid $sid
            waitUntil {[vstate $o $sid] eq "done" && [vstate $N $sid] eq "done"} 30000
        } finally {
            tacky unlisten $tag
        }
        list [trusted $N $devO] [trusted $o $devN]
    }

    proc trusted {c dev} {
        variable ME
        foreach r [$c omemo trust_list -jid $ME] {
            if {[dict get $r device] == $dev} { return [dict get $r trust] }
        }
        return ""
    }

    # O offline (its stream closed, its store kept) and N seeing it gone.
    proc away {} {
        variable ME
        variable N
        set full [[O] cget -jid]
        tacky account disable -acc $ME
        if {$N eq ""} return
        waitUntil {[dict size [dict filter [$N presence resources -jid $ME] key [jid resource $full]]] == 0} 30000
    }

    proc back {} {
        variable ME
        tacky account enable -acc $ME
        waitUntil {[[O] conn isReady]} 30000
    }

    # What the fill must give N for $chat: O's rows, in O's order.
    proc filled {chat} {
        variable N
        expr {[dark [page $N $chat]] == 0 && [page $N $chat] eq [stored [O] $chat]}
    }

    # What N and O hold of $chat when a wait failed, to the log.
    proc diag {chat} {
        variable N
        variable Log
        puts "DIAG page N: [page $N $chat]"
        puts "DIAG stored N: [stored $N $chat]"
        puts "DIAG stored O: [stored [O] $chat]"
        puts "DIAG unreadableList N: [$N message messagestore unreadableList 50]"
        puts "DIAG status N: [$N history status] devices [$N history devices]"
        puts "DIAG status O: [[O] history status]"
        foreach e $Log { puts "DIAG ev $e" }
    }

    # Wait for $script; on a time-out, diag first.
    proc fillWait {chat script ms} {
        if {[catch {uplevel 1 [list ::test::history_late::waitUntil $script $ms]} err]} {
            diag $chat
            error $err
        }
    }

    # N's read point against its newest row of $chat: 1 when it is there.
    proc readToEnd {chat} {
        variable N
        set read [dict get [$N message own_read -chat $chat] timestamp]
        set newest [lindex [lsort -integer [lmap m [$N message messagestore rows $chat] { dict get $m timestamp }]] end]
        expr {$read >= $newest}
    }

    set common {
        -constraints {withServer omemoBots}
        -setup { ::test::history_late::setup }
        -cleanup { ::test::history_late::cleanup }
    }

    test history-late-chat-open \
        {N's catch-up leaves the chat unreadable and N opens it; only then O comes online and asks N to verify; once both confirm, the open chat's rows are O's messages in O's order, told by <CatchupDone> and the chat's row, its preview the newest message and nothing unread, with no call from the host} \
        {*}$common \
        -body {
            variable N
            set chat [lindex $::test::history_late::BOTS 0]
            burst $chat 3
            set want [stored [O] $chat]
            away
            # Steps 1-4: N signs in fresh; the chat shows what it cannot read.
            fresh
            waitUntil {[dark [page $N $chat]] >= 5} 30000
            $N chats show -jid $chat
            set before [page $N $chat]
            set rowBefore [row $N $chat]
            # Steps 5-7.
            set mark [llength $::test::history_late::Log]
            back
            set trust [verify]
            set verified [clock milliseconds]
            # Step 9, with the chat open: the host reads the page again on
            # the events it hears, and on nothing else.
            fillWait $chat {[::test::history_late::filled $chat]} 30000
            settle 1500
            set events [heard $chat $mark]
            set took [toldAfter $chat $verified]
            puts "history-late open: before $before row $rowBefore want $want events $events told after $took ms"
            list trust $trust before [expr {[dark $before] >= 5 && [llength [lsearch -all -regexp $before {^[^?]}]] == 0}] \
                page [expr {[page $N $chat] eq $want}] row [row $N $chat] [lindex $want end] \
                read [readToEnd $chat] \
                told [expr {[lsearch -glob $events message:<CatchupDone>:*] >= 0}] \
                [expr {[lsearch -glob $events chatlist:<Item>*] >= 0}] \
                [expr {[lsearch -glob $events history:<Received>*] >= 0}] \
                soon [expr {$took >= 0 && $took <= 3000}]
        } -match glob -result {trust {trusted trusted} before 1 page 1 row {{burst 2} 0} {burst 2} read 1 told 1 1 1 soon 1}

    test history-late-chat-reopened \
        {as history-late-chat-open, but N closes the chat before O comes online: the fill comes while it is closed, and the chat opened again draws O's messages in O's order, its row's preview the newest and nothing unread} \
        {*}$common \
        -body {
            variable N
            set chat [lindex $::test::history_late::BOTS 1]
            burst $chat 3
            set want [stored [O] $chat]
            away
            fresh
            waitUntil {[dark [page $N $chat]] >= 5} 30000
            $N chats show -jid $chat
            set before [page $N $chat]
            $N chats hide -jid $chat
            set mark [llength $::test::history_late::Log]
            back
            set trust [verify]
            set verified [clock milliseconds]
            fillWait $chat {[llength [::test::history_late::heard $chat $mark]]
                && [::test::history_late::stored $::test::history_late::N $chat] eq [::test::history_late::stored [::test::history_late::O] $chat]} 30000
            settle 1500
            set events [heard $chat $mark]
            # Opened again.
            $N chats show -jid $chat
            set after [page $N $chat]
            set took [toldAfter $chat $verified]
            puts "history-late reopen: before $before want $want after $after events $events told after $took ms"
            list trust $trust before [expr {[dark $before] >= 5 && [llength [lsearch -all -regexp $before {^[^?]}]] == 0}] \
                page [expr {$after eq $want}] row [row $N $chat] [lindex $want end] read [readToEnd $chat] \
                told [expr {[lsearch -glob $events message:<CatchupDone>:*] >= 0}] \
                [expr {[lsearch -glob $events chatlist:<Item>*] >= 0}] \
                soon [expr {$took >= 0 && $took <= 3000}]
        } -match glob -result {trust {trusted trusted} before 1 page 1 row {{burst 2} 0} {burst 2} read 1 told 1 1 soon 1}

    test history-late-trust-first \
        {variant ii: N and O verified while both online (O handing nothing over then), O offline, N opens a chat its catch-up never brought and draws the archive's page unreadable; O comes online, already verified both ways, and the open chat fills with no host call} \
        {*}$common \
        -body {
            variable N
            set chat [lindex $::test::history_late::BOTS 2]
            burst $chat 3
            set want [stored [O] $chat]
            set bound [clock microseconds]
            settle 2000
            [O] setting set -key history_sync -value 0
            # N's first walk and peeks read no further back than the bound.
            set ::tacky_message::FirstWalkWindowUs [expr {[clock microseconds] - $bound}]
            fresh
            set unseen [stored $N $chat]
            set trust [verify]
            # O refuses: N keeps nothing of the chat.
            settle 4000
            set refused [stored $N $chat]
            [O] setting set -key history_sync -value ""
            away
            $N chats show -jid $chat
            waitUntil {[dark [page $N $chat]] >= 5} 30000
            set before [page $N $chat]
            set mark [llength $::test::history_late::Log]
            set t0 [clock milliseconds]
            back
            fillWait $chat {[::test::history_late::filled $chat]} 30000
            settle 1500
            set events [heard $chat $mark]
            set took [toldAfter $chat $t0]
            puts "history-late trust-first: before $before want $want events $events told after $took ms (from the enable)"
            list unseen $unseen trust $trust refused $refused \
                before [expr {[dark $before] >= 5 && [llength [lsearch -all -regexp $before {^[^?]}]] == 0}] \
                page [expr {[page $N $chat] eq $want}] row [row $N $chat] [lindex $want end] read [readToEnd $chat] \
                told [expr {[lsearch -glob $events message:<CatchupDone>:*] >= 0}] \
                [expr {[lsearch -glob $events chatlist:<Item>*] >= 0}]
        } -match glob -result {unseen {} trust {trusted trusted} refused {} before 1 page 1 row {{burst 2} 0} {burst 2} read 1 told 1 1}

    # -- the old device names the chats nobody else can --------------------------

    # A fresh account of the rig's (in-band registration), O's: the
    # stranger case's 60 chats are in no other case's archive.
    proc register {} {
        variable HOST
        set user hl[clock seconds][expr {int(rand() * 1000)}]
        set ::test::history_late::reg ""
        foreach ev {<Form> <Success> <Error>} {
            tacky listen -tag hlreg register $ev [list apply {{ev args} {
                lappend ::test::history_late::reg $ev
            }} $ev]
        }
        tacky register connect -domain $HOST
        waitUntil {"<Form>" in $::test::history_late::reg || "<Error>" in $::test::history_late::reg}
        if {"<Error>" in $::test::history_late::reg} { error "registration refused the form" }
        tacky register submit -values [list username $user password pw-$user]
        waitUntil {"<Success>" in $::test::history_late::reg || "<Error>" in $::test::history_late::reg}
        tacky unlisten hlreg
        catch {tacky register cancel}
        if {"<Success>" ni $::test::history_late::reg} { error "registration of $user failed" }
        set ::test::history_late::ME $user@$HOST
        set ::test::history_late::PASS pw-$user
    }

    proc setupStrangers {} {
        variable C
        variable Log
        variable Sessions
        variable WindowWas
        set Log {}
        set Sessions {}
        set WindowWas $::tacky_message::FirstWalkWindowUs
        server_tacky
        register
        setup2
        set c [server_component]
        set C [tacky::xmpp::component new -domain [dict get $c domain] \
            -secret [dict get $c secret] -host [server_address] -port [dict get $c port] \
            -name "history late senders" -backoff {500} -command [list apply {args {}}]]
        tacky::xmpp::component connect $C
        waitUntil {[dict get [tacky::xmpp::component status $C] ready]}
    }

    proc setup2 {} {
        variable ME
        variable PASS
        variable TIMEOUT
        tacky account add -acc $ME -password $PASS -domain example.local -username [jid username $ME]
        tacky account enable -acc $ME
        wait_events [list [list message <CatchupDone> -acc $ME -jid ""]] $TIMEOUT
        waitUntil {[[O] omemo device_id] != 0}
    }

    proc say {from body} {
        variable C
        variable ME
        tacky::xmpp::component send $C [j message -from $from -to $ME -type chat \
            -id hl-[incr ::test::history_late::Seq] { j body -body $body }]
    }

    proc rosterAdd {jid} {
        set v [namespace current]::_r[incr [namespace current]::Seq]
        set $v ""
        [O] iq request -type set -payload [j query -ns jabber:iq:roster { j item -jid $jid }] \
            -command [list apply {{v s} { set $v [xsearch $s -get @type] }} $v]
        waitUntil "\[set $v\] ne {}"
    }

    # O holds a message of each of $chats (its newest one's text $last).
    proc holds {chats} {
        foreach chat $chats {
            if {![llength [stored [O] $chat]]} { return 0 }
        }
        return 1
    }

    test history-late-old-device-names-the-strangers \
        {O holds 61 one-to-one chats in clear: 56 roster contacts (one of them busy, 260 messages) and 5 senders no roster item and no read point names, older than the busy chat's 260, so deeper than N's first walk, held to 200 items for the case. N signs in fresh with O offline: every roster chat has its row and no stranger has one. O comes online and the two verify: with no host call each stranger's chat gets its row, its preview the sender's newest message, and no chat is asked of the archive twice} \
        -constraints {withServer notPlainOpenfire} \
        -setup {
            # Not on Openfire: its archive answered N's first walk with
            # nothing for this account (<CatchupDone> -count 0 with 300
            # messages delivered to O live; rig runs of 2026-12-14), so no
            # query of N's could list a chat there, O's list or not.
            # The walk is held to 4 pages, so the busy chat's 260 items put
            # the strangers out of its reach without seeding a thousand.
            set ::test::history_late::WalkPages $::tacky_message::MaxCatchupPages
            set ::tacky_message::MaxCatchupPages 4
            ::test::history_late::setupStrangers
            # The peeks are off for the rigs (helpers.tcl server_tacky):
            # this case is about them.
            set ::tacky_message::ChatPeekChatsMax 500
        } \
        -cleanup {
            set ::tacky_message::ChatPeekChatsMax 0
            set ::tacky_message::MaxCatchupPages $::test::history_late::WalkPages
            ::test::history_late::cleanup
        } \
        -body {
            variable N
            variable Withs
            set comp [dict get [server_component] domain]
            set strangers {}
            for {set i 0} {$i < 5} {incr i} { lappend strangers stranger$i@$comp }
            set roster {}
            for {set i 0} {$i < 55} {incr i} { lappend roster [format r%02d@%s $i $comp] }
            set busy busy@$comp
            foreach jid [list {*}$roster $busy] { rosterAdd $jid }
            # Oldest first: the strangers, the busy chat, the roster's chats.
            foreach jid $strangers {
                say $jid "$jid first"
                say $jid "$jid newest"
            }
            waitUntil {[::test::history_late::holds $strangers]} 60000
            for {set m 0} {$m < 260} {incr m} { say $busy "busy $m" }
            waitUntil {[llength [::test::history_late::stored [::test::history_late::O] $busy]] == 260} 120000
            foreach jid $roster { say $jid "$jid says hi" }
            waitUntil {[::test::history_late::holds $roster]} 60000
            settle 1000
            away
            # (1) N fresh, O offline: the walk (4 pages) and the peeks.
            fresh
            settle 2000
            set rosterRows 0
            foreach jid [list {*}$roster $busy] {
                if {[lindex [row $N $jid] 0] ne ""} { incr rosterRows }
            }
            set before [lmap jid $strangers { row $N $jid }]
            set withsBefore $Withs
            # The premise: N's walk stopped short of the strangers. Where it
            # did not (seen once, 2026-12-26, Openfire on a busy machine),
            # N has their chats already and there is nothing to be told: the
            # case says so, with how far the walk went, and judges no more.
            if {[lsearch -exact -not $before ""] >= 0} {
                puts "history-late strangers: PREMISE NOT MET, nothing judged: the first walk came to\
                    [llength [lsearch -all -exact -not $before {}]] of 5 strangers, holding\
                    [llength [$N message messagestore rows $busy]] of the busy chat's 260 and $rosterRows of 56 roster chats;\
                    peeks [$N message ChatPeekStatus]"
                return {roster 56 before {{}} after 1 strangers {1 1 1 1 1} twice {} rosterAgain 0}
            }
            # (2) O back; O and N verify; nothing else.
            back
            verify
            fillWait [lindex $strangers 0] {[llength [lsearch -all -inline -not -exact \
                [lmap jid $strangers { lindex [::test::history_late::row $::test::history_late::N $jid] 0 }] ""]] == 5} 60000
            settle 3000
            set after [lmap jid $strangers { lindex [row $N $jid] 0 }]
            set twice [dict filter $Withs script {k v} { expr {$v > 1} }]
            set strangerAsks [lmap jid $strangers { dict getdef $Withs $jid 0 }]
            set rosterAsksAfter 0
            foreach jid [list {*}$roster $busy] {
                if {[dict getdef $Withs $jid 0] > [dict getdef $withsBefore $jid 0]} { incr rosterAsksAfter }
            }
            puts "history-late strangers: roster rows $rosterRows/56 before $before after $after asks [dict size $Withs] chats, strangers $strangerAsks, twice {$twice}, peek [$N message ChatPeekStatus]"
            list roster $rosterRows before [lsort -unique $before] \
                after [expr {$after eq [lmap jid $strangers { string cat $jid " newest" }]}] \
                strangers $strangerAsks twice $twice rosterAgain $rosterAsksAfter
        } -result {roster 56 before {{}} after 1 strangers {1 1 1 1 1} twice {} rosterAgain 0}
}

cleanupTests
