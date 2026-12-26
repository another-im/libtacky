# Catch-up end to end, on every server the rigs run (the owner's ruling of
# 2026-12-09, "we need e2e tests for catch-up", after field reports of lost
# history). Each case takes an account away, has the world go on without
# it -- a contact writing, our own other device writing, a room talking, a
# link cut, a session hibernated, a contact's new device -- brings it back,
# and holds it to one rule: the store has every message sent meanwhile,
# once each, in the order sent, each OMEMO one decrypted, no hole above the
# case's start, and the chat list one row for the chat whose last message
# is the newest sent.
#
# More than one page: the walk's pages are shortened to PAGE results
# (tacky_message ForwardPageMax and PeekPageMax), so a few dozen messages
# stand for the hours.
#
# The cases, by section:
#   1. one-to-one: plain, OMEMO 0.3, OMEMO 2, over a page each; a contact's
#      new device (a key change) during the absence; a session hibernated
#      with messages on its way (the push case), then resumed, or the app
#      started again on its store; messages arriving live while the
#      catch-up is still paging;
#   2. our other device: writing to a contact while this one is away;
#   3. rooms: over a page; our other device in the room (and talking)
#      during the absence; MUC/Sub (ejabberd); a link cut three times
#      during the room's catch-up, each resumed; a fresh bind;
#   4. a contact on another server (tests/servers/s2s_pair.sh: the peer
#      rig's E2E_REMOTE_*): OMEMO both ways over s2s, the device list and
#      bundles fetched across, a hibernated session, and what the server
#      archives of a message without a body.
#
# Accounts: e2ea (the one that goes away: the `tacky` front end, with a
# second device as a front end of its own), e2eb (its contact), e2ec (the
# rooms' owner); on the peer rig e2er. No other suite signs them in. Each
# case tags its bodies (Tag) and stores on disk under a directory of its
# own, so a front end may be killed and started again as an app is.
#
# A server's own limits are marked where they bite: MUC/Sub is ejabberd's
# alone; Openfire archives no message without a <body/> (its monitoring
# plugin's ArchiveInterceptor), which the probe case shows, orders its
# archive by the millisecond and no finer (only a later millisecond before
# an earlier one is out of order there), leaves a room hole its ids do not
# let a walk close (told, not failed), and routes a lost session's
# unacknowledged messages on at a moment of its own (the hibernated cases'
# order told, not failed). Run on Openfire with a production server's
# offline store (XMPP_OFFLINE=store_and_bounce; s2s_pair.sh sets it) as
# well as the rig's default (none).
#
# Two libtacky faults these cases found (2026-12-09, fixed with them): an
# untyped PEP notification (Openfire's) ended the offline window, so the
# flush was filed at its arrival, the newest messages under older ones and
# the chat list's last message stale; and a <delay/> written to the second
# (Prosody's resumed streams) filed queued messages above the one read just
# before the drop. E2E_DEBUG=1 traces the returning account's inbound
# messages (delay, origin-id, archive or live); E2E_MATCH runs some cases.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client
package require tacky::xmpp::component
if {[info exists ::env(E2E_MATCH)] && $::env(E2E_MATCH) ne ""} {
    ::tcltest::configure -match $::env(E2E_MATCH)
}

namespace eval ::test::catchup_e2e {

    variable HOST example.local
    variable TIMEOUT 90000
    variable A e2ea@example.local
    variable B e2eb@example.local
    variable C e2ec@example.local
    variable REMOTE [expr {[info exists ::env(E2E_REMOTE_DOMAIN)] ? $::env(E2E_REMOTE_DOMAIN) : "remote.local"}]
    variable R e2er@$REMOTE
    # The walk's page here: a case's absence of 50 is three pages and more.
    variable PAGE 20
    variable Seq 0
    variable Tag ""
    variable Dir ""
    variable Profile {}
    variable Knobs {}
    variable Proxies {}
    variable Extra {}
    variable Listeners {}
    variable Comp ""
    variable Pushes 0
    variable Pages 0
    variable OnPage {}
    variable Room ""

    testConstraint s2sRig [expr {[info exists ::env(E2E_REMOTE_PORT)] && $::env(E2E_REMOTE_PORT) ne ""}]
    testConstraint ejabberdOnly [expr {[info exists ::env(TACKY_SERVER)] && $::env(TACKY_SERVER) eq "ejabberd"}]
    # The ejabberd rig's rooms stamp occupant-ids (with_ejabberd.sh's
    # XMPP_MUC_OCCUPANT_ID=1, mod_muc_occupantid).
    testConstraint mucOccupantId [expr {[info exists ::env(XMPP_MUC_OCCUPANT_ID)] && $::env(XMPP_MUC_OCCUPANT_ID) eq "1"}]

    proc server {} { expr {[info exists ::env(TACKY_SERVER)] ? $::env(TACKY_SERVER) : ""} }

    proc settle {ms} {
        set v [namespace current]::_settled[incr [namespace current]::Seq]
        after $ms [list set $v 1]
        vwait $v
        unset $v
    }

    proc waitUntil {script {ms 90000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {[clock milliseconds] < $deadline} {
            if {[uplevel 1 [list expr $script]]} return
            settle 100
        }
        error "never true within ${ms} ms: $script"
    }

    proc pass {acc} { return [lindex [split $acc @] 0]pass }
    proc c {acc} { tacky client $acc }

    # -- the case's front end ---------------------------------------------

    # The `tacky` front end on a store of the case's own (on disk, so a
    # killed one starts again on it), the walk's pages shortened.
    proc begin {} {
        variable Tag
        variable Dir
        variable Profile
        variable Knobs
        variable PAGE
        variable Pages
        set Tag e2e[clock microseconds]
        set Dir /tmp/catchup-e2e-[pid]-[incr [namespace current]::Seq]
        file delete -force $Dir
        file mkdir $Dir/cfg $Dir/data $Dir/cache
        set Profile [list -transient 0 -config-dir $Dir/cfg -data-dir $Dir/data -cache-dir $Dir/cache]
        set Knobs [list $::tacky_message::ForwardPageMax $::tacky_message::PeekPageMax]
        set ::tacky_message::ForwardPageMax $PAGE
        set ::tacky_message::PeekPageMax $PAGE
        set Pages 0
        server_tacky {*}$Profile
        if {[info exists ::env(E2E_REMOTE_CA)]} {
            # The peer rig's own CA, trusted beside the first rig's.
            tacky setting set -key tls_ca_file -value $::env(E2E_REMOTE_CA)
        }
    }

    proc cleanup {} {
        variable Knobs
        variable Proxies
        variable Extra
        variable Listeners
        variable Dir
        variable Comp
        variable OnPage
        variable Room
        variable C
        foreach l $Listeners { catch {tacky unlisten $l} }
        set Listeners {}
        set OnPage {}
        if {$Room ne ""} {
            catch {wait_call [c $C] muc destroy_room -jid $Room}
            set Room ""
        }
        foreach fe $Extra { catch {$fe destroy} }
        set Extra {}
        catch {server_tacky_destroy}
        foreach p $Proxies { catch {$p drain 2000}; catch {$p destroy} }
        set Proxies {}
        if {$Comp ne ""} { catch {tacky::xmpp::component destroy $Comp}; set Comp "" }
        if {[llength $Knobs]} {
            lassign $Knobs ::tacky_message::ForwardPageMax ::tacky_message::PeekPageMax
            set Knobs {}
        }
        if {$Dir ne ""} { file delete -force $Dir; set Dir "" }
    }

    # Account $acc on the front end, through a proxy of its own when
    # $proxied (returned, else ""); one of the peer rig's at that rig.
    proc add {acc {proxied 0}} {
        variable REMOTE
        variable Proxies
        set user [lindex [split $acc @] 0]
        set dom [lindex [split $acc @] 1]
        set via {}
        set port $::test::server::PORT
        if {$dom eq $REMOTE} {
            set port $::env(E2E_REMOTE_PORT)
            set via [list -host 127.0.0.1 -port $port]
        }
        set p ""
        if {$proxied} {
            set p [TcpProxy [namespace current]::proxy[incr [namespace current]::Seq] [server_address] $port]
            lappend Proxies $p
            set via [list -host 127.0.0.1 -port [$p port]]
        }
        tacky account add -acc $acc -password [pass $acc] -domain $dom -username $user {*}$via
        return $p
    }

    # Signed in, its account archive walked to the end.
    proc on {acc} {
        variable TIMEOUT
        if {[info exists ::env(E2E_DEBUG)]} {
            set c [c $acc]
            $c conn configure -onconsole [list apply {{dir xml args} {
                if {$dir ne "in" || ![string match <message* $xml]} return
                set stamp ""; set from ""; set oid ""; set res 0
                regexp {<delay[^>]*stamp=['"]([^'"]+)} $xml -> stamp
                regexp {<delay[^>]*from=['"]([^'"]+)} $xml -> from
                regexp {<origin-id[^>]*id=['"]([^'"]+)} $xml -> oid
                set res [string match *<result* $xml]
                puts stderr "WIRE [clock microseconds] mam=$res delay=$from@$stamp oid=$oid"
            }}]
            $c conn console 1
        }
        # The first walk ends at 20 pages, whole or not. Bursts in an archive
        # that stamps milliseconds take twice the pages (mam.tcl PageEdge),
        # and the earlier cases' 700 rows reach that on Openfire.
        set ::tacky_message::MaxCatchupPages 60
        await [list message <CatchupDone> -acc $acc -jid ""] {
            tacky account enable -acc $acc
        }
        waitUntil {[[::test::catchup_e2e::c $acc] message walkComplete]} $TIMEOUT
    }

    proc off {acc} {
        await [list conn <State> -acc $acc -state disconnected] {
            tacky account disable -acc $acc
        }
    }

    # Listen for the event $spec names, run $script, and wait for it.
    proc await {spec script} {
        variable TIMEOUT
        set v [namespace current]::_await[incr [namespace current]::Seq]
        set $v 0
        set tag [tacky listen {*}$spec [list apply {{v args} { set $v 1 }} $v]]
        try {
            uplevel 1 $script
            waitUntil "\[set $v\]" $TIMEOUT
        } finally {
            tacky unlisten $tag
            unset -nocomplain $v
        }
    }

    # Until the server has ended $full's session: a disco#info from $asker
    # to that resource answered with an error (RFC 6120 10.5.3.2).
    proc gone {asker full} {
        variable TIMEOUT
        set v [namespace current]::_gone[incr [namespace current]::Seq]
        set deadline [expr {[clock milliseconds] + $TIMEOUT}]
        while 1 {
            set $v ""
            [c $asker] iq request -type get -to $full \
                -payload [j query -ns http://jabber.org/protocol/disco#info] \
                -command [list apply {{v st} { set $v [xsearch $st -get @type] }} $v]
            waitUntil "\[set $v\] ne {}"
            if {[set $v] eq "error"} break
            if {[clock milliseconds] > $deadline} { error "$full still answers" }
            settle 500
        }
        unset $v
    }

    # Every account in $accs answers a ping once what it wrote before is
    # through, and none of their OMEMO sends to anyone is still pending.
    proc flush {accs} {
        foreach acc $accs {
            set dom [lindex [split $acc @] 1]
            wait_call [c $acc] iq request -type get -to $dom -payload [j ping -ns urn:xmpp:ping]
        }
        foreach acc $accs {
            waitUntil {[::test::catchup_e2e::unsent $acc] == 0}
        }
    }

    proc unsent {acc} {
        set n 0
        foreach r [[c $acc] message messagestore rows] {
            if {[dict get $r kind] eq "message" && [dict get $r server_status] eq "pending"} { incr n }
        }
        return $n
    }

    # Mutual contacts (a peer's device list is then readable under any
    # server's PEP defaults, Openfire's `presence` included).
    proc friends {a b} {
        if {[tacky roster subscription -acc $a -jid $b] eq "both"
                && [tacky roster subscription -acc $b -jid $a] eq "both"} return
        server_befriend $a $b 30000
    }

    # -- writing ------------------------------------------------------------

    # $n messages from $from to $to, bodies "$Tag $label $i": `plain` as a
    # plain client writes them (a receipt asked, markable, an origin-id),
    # `bare` with no id of any kind (a script, a bot), `omemo` through the
    # sender's own `message send`. Returns the bodies.
    proc write {from to n mode label {sendFe ""}} {
        variable Tag
        set out {}
        for {set i 0} {$i < $n} {incr i} {
            set body "$Tag $label $i"
            if {$mode eq "plain"} {
                set id $Tag-$label-$i
                [c $from] conn writeImmediate [j message -type chat -to $to -id $id {
                    j body -body $body
                    j request -ns urn:xmpp:receipts
                    j markable -ns urn:xmpp:chat-markers:0
                    j origin-id -ns urn:xmpp:sid:0 -id $id
                }]
            } elseif {$mode eq "bare"} {
                [c $from] conn writeImmediate [j message -type chat -to $to { j body -body $body }]
            } elseif {$sendFe ne ""} {
                $sendFe message send -acc $from -chat $to -body $body
            } else {
                tacky message send -acc $from -chat $to -body $body
            }
            lappend out $body
        }
        return $out
    }

    # $from's OMEMO chat with $to ready to encrypt for $to's device $dev
    # (under $mode: auto, legacy or modern), asked again until the list it
    # read names that device.
    proc omemoReady {from to dev {mode auto} {fe tacky}} {
        variable TIMEOUT
        set c [$fe client $from]
        if {$mode ne "auto"} { $fe omemo set_mode -acc $from -jid $to -mode $mode }
        set deadline [expr {[clock milliseconds] + $TIMEOUT}]
        while 1 {
            set v [namespace current]::_prep[incr [namespace current]::Seq]
            set $v 0
            $c omemo prepare_chat -jid $to -command [list apply {{v args} { set $v 1 }} $v]
            waitUntil "\[set $v\]"
            unset $v
            if {[dict get [$c omemo chat_state -jid $to] enabled] && $dev in [$c omemo device_list -jid $to]} return
            if {[clock milliseconds] > $deadline} {
                error "$from never saw $to's device $dev (listed: [$c omemo device_list -jid $to])"
            }
            settle 300
        }
    }

    proc deviceOf {acc {fe tacky}} {
        set c [$fe client $acc]
        waitUntil {[$c omemo device_id] ne "" && [$c omemo device_id] != 0}
        $c omemo device_id
    }

    # The anchor: one message from $from read by $acc while online (and,
    # under OMEMO, the session it opens), before $acc goes away.
    proc anchor {from acc {mode plain} {chat ""}} {
        variable Tag
        if {$chat eq ""} { set chat $from }
        set body "anchor $Tag"
        if {$mode in {plain bare}} {
            write $from $acc 1 $mode anchor
            set body "$Tag anchor 0"
        } else {
            tacky message send -acc $from -chat $acc -body $body
        }
        waitUntil {[::test::catchup_e2e::count $acc $chat $body] >= 1}
        return $body
    }

    # -- reading --------------------------------------------------------------

    proc msgRows {acc chat {fe tacky}} {
        lmap r [[$fe client $acc] message messagestore rows $chat] {
            if {[dict get $r kind] ne "message"} continue
            set r
        }
    }

    proc count {acc chat body {fe tacky}} {
        set n 0
        foreach r [msgRows $acc $chat $fe] {
            if {[dict get $r body] eq $body} { incr n }
        }
        return $n
    }

    # What is wrong with $acc's store of $chat against $want (the bodies
    # sent since the anchor $anchorBody, in order): {} when every one is
    # there once, in that order, decrypted (each an OMEMO row when $omemo),
    # with no placeholder and no hole after the anchor, and the chat list
    # holding the chat once with the newest of $want as its last message.
    proc verify {acc chat anchorBody want {omemo 0} {fe tacky} {ordered 1}} {
        variable Tag
        set c [$fe client $acc]
        set rows [msgRows $acc $chat $fe]
        set problems {}
        set ats ""
        foreach r $rows {
            if {[dict get $r body] eq $anchorBody} { set ats [dict get $r timestamp]; break }
        }
        if {$ats eq ""} { lappend problems "no anchor row" ; set ats 0 }
        set after [lmap r $rows { if {[dict get $r timestamp] < $ats} continue; set r }]
        set got {}
        set enc {}
        set ph 0
        foreach r $after {
            if {[dict get $r unreadable] ne "" || [dict get $r unreadable_run] ne ""} { incr ph; continue }
            if {[dict get $r body] in $want} {
                lappend got [dict get $r body]
                lappend enc [dict get $r encryption]
            }
        }
        set missing [lmap b $want { if {$b in $got} continue; set b }]
        if {[llength $missing]} {
            lappend problems "[llength $missing] of [llength $want] missing (first: [lindex $missing 0])"
        }
        set doubled [expr {[llength $got] - [llength [lsort -unique $got]]}]
        if {$doubled} { lappend problems "$doubled stored twice" }
        set firsts {}
        foreach b $got { if {$b ni $firsts} { lappend firsts $b } }
        set inOrder [lmap b $want { if {$b ni $firsts} continue; set b }]
        if {!$ordered} {
            # Told, not failed (the caller's reason).
            if {$firsts ne $inOrder} { puts stderr "E2EORDER [tcltest::configure -match]: out of order (not held against the server)" }
        } elseif {[server] eq "openfire"} {
            # Openfire's archive orders by the millisecond and no finer
            # (the rig's header): messages archived in one millisecond come
            # in any order. Only a later millisecond before an earlier one
            # is out of order there.
            set msOf {}
            foreach r $after { dict set msOf [dict get $r body] [expr {[dict get $r timestamp] / 1000}] }
            set prev 0
            foreach b $inOrder {
                set ms [dict get $msOf $b]
                if {$ms < $prev} { lappend problems "out of order"; break }
                set prev $ms
            }
        } elseif {$firsts ne $inOrder} { lappend problems "out of order" }
        if {$ph} { lappend problems "$ph placeholders (unreadable) after the anchor" }
        if {$omemo} {
            set clear [llength [lsearch -all -inline -not -exact $enc omemo]]
            if {$clear} { lappend problems "$clear rows not OMEMO" }
        }
        set holes [lmap h [$c message messagestore hole list $chat] { if {$h <= $ats} continue; set h }]
        if {[llength $holes]} { lappend problems "[llength $holes] holes after the anchor" }
        set entries [lmap e [$c chatlist get] { if {[dict get $e jid] ne $chat} continue; set e }]
        if {[llength $entries] != 1} {
            lappend problems "the chat list holds the chat [llength $entries] times"
        } elseif {[llength $want] && $ordered} {
            set last [dict getdef [lindex $entries 0] last_message {}]
            set text [::test::helpers::msgText $last]
            if {$text eq ""} { set text [dict getdef $last body ""] }
            if {$text ne [lindex $want end]} {
                lappend problems "the chat list's last message is \"$text\", not \"[lindex $want end]\""
            }
        }
        if {[llength $problems]} {
            puts stderr "E2EDUMP $acc $chat [tcltest::configure -match]: $problems"
            if {[llength $missing]} {
                foreach r [$c message messagestore rows] {
                    if {[dict get $r body] eq [lindex $missing 0]} {
                        puts stderr "  ELSEWHERE chat=[dict get $r chat_jid] kind=[dict get $r kind] ts=[dict get $r timestamp] retracted=[dict get $r retracted] status=[dict get $r server_status]"
                    }
                }
            }
            foreach r $after {
                puts stderr "  [dict get $r timestamp] [dict get $r server_id] [dict get $r origin_id]\
                    [dict get $r encryption] u=[dict get $r unreadable][dict get $r unreadable_run]\
                    [string range [dict get $r body] 0 60]"
            }
        }
        return $problems
    }

    # The sender's own rows of $sent that it holds as failed (a bounce:
    # Openfire's offline store over its quota answers with an error, though
    # the archive kept the message): {} when none.
    proc senderFailed {from to sent} {
        set n 0
        foreach r [msgRows $from $to] {
            if {[dict get $r body] in $sent && [dict get $r server_status] eq "failed"} { incr n }
        }
        expr {$n ? [list "the sender holds $n of [llength $sent] as failed"] : {}}
    }

    # -- watching the walk ------------------------------------------------------

    # $script runs once, when $acc's archive answers its $n-th page from now.
    proc atPage {acc n script} {
        variable Listeners
        variable OnPage
        variable Pages
        set Pages 0
        set OnPage [list $n $script]
        lappend Listeners [tacky listen mam <QueryEnd> -acc $acc {apply {{ev} {
            namespace eval ::test::catchup_e2e {
                variable Pages
                variable OnPage
                incr Pages
                if {[llength $OnPage] && $Pages == [lindex $OnPage 0]} {
                    set s [lindex $OnPage 1]
                    set OnPage {}
                    uplevel #0 $s
                }
            }
        }}}]
    }

    # -- a push service --------------------------------------------------------

    # The rig's component as the XEP-0357 app server: counts the server's
    # notifications (Pushes). The account then enables push to it, which on
    # Openfire also decides when a detached session may end (its
    # pushnotification plugin's termination delegate).
    proc pushService {acc} {
        variable Comp
        variable TIMEOUT
        set cd [server_component]
        set Comp [tacky::xmpp::component new -domain [dict get $cd domain] \
            -secret [dict get $cd secret] -host [server_address] -port [dict get $cd port] \
            -name "e2e push" -backoff {500} -command {apply {args {}}}]
        tacky::xmpp::component handle $Comp iq set http://jabber.org/protocol/pubsub \
            [list apply {{h node} {
                incr ::test::catchup_e2e::Pushes
                tacky::xmpp::component reply $h $node
            }}]
        tacky::xmpp::component connect $Comp
        waitUntil {[dict get [tacky::xmpp::component status $::test::catchup_e2e::Comp] ready]} $TIMEOUT
        set v [namespace current]::_push[incr [namespace current]::Seq]
        set $v ""
        [c $acc] push enable -serviceJid [dict get $cd domain] -node e2e-$acc \
            -command [list apply {{v args} { set $v ok }} $v] \
            -onerror [list apply {{v args} { set $v error }} $v]
        waitUntil "\[set $v\] ne {}"
        set r [set $v]
        unset $v
        return $r
    }

    # -- rooms -------------------------------------------------------------------

    proc newRoom {} {
        variable C
        variable Room
        variable TIMEOUT
        set Room "e2e-[clock microseconds]@conference.example.local"
        set c [c $C]
        $c muc join -jid $Room -nick owner
        wait_events [list [list muc <Joined> -acc $C -jid $Room]] $TIMEOUT
        wait_call $c muc create_instant -jid $Room
        return $Room
    }

    # The room kept when nobody is in it, set by its owner $c.
    proc persistent {c room} {
        set form [wait_call $c muc get_config -jid $room]
        wait_call $c muc set_config -jid $room \
            -form [::tacky::forms::apply $form {muc#roomconfig_persistentroom 1}]
    }

    proc joined {c room} { expr {![catch {$c muc is_joined -jid $room} j] && $j} }

    proc join {c room nick} {
        $c muc join -jid $room -nick $nick
        waitUntil {[::test::catchup_e2e::joined $c $room]}
    }

    proc leave {c room} {
        $c muc leave -jid $room
        waitUntil {![::test::catchup_e2e::joined $c $room]}
    }

    # Whether $room says that it archives and not whose its ids are
    # (MongooseIM's): where its walk came to is kept there (roomwalks.tcl
    # RoomPlace), and is no walk left unfinished.
    proc unsaid {c room} { expr {[$c message stanzaids unsaid $room] eq "1"} }

    # The room's archive read through on $c: no sync of it running or in
    # line, no walk left unfinished.
    proc synced {c room} {
        set chat $room?join
        expr {![$c message Syncing $chat] && ![$c message RoomSyncing $chat]
            && ([$c message RoomFrontier $chat get] eq "" || [unsaid $c $room])}
    }

    # $c says each of $bodies in the room, and the room has taken each.
    proc say {c room bodies} {
        foreach b $bodies {
            $c message send -chat $room?join -body $b
        }
        waitUntil {[::test::catchup_e2e::roomTaken $c $room $bodies]}
    }

    proc roomTaken {c room bodies} {
        set left $bodies
        foreach r [$c message messagestore rows $room?join] {
            if {[dict get $r body] in $left && [dict get $r server_status] eq ""} {
                set left [lsearch -all -inline -not -exact $left [dict get $r body]]
            }
        }
        expr {![llength $left]}
    }

    proc bodies {label n} {
        variable Tag
        set out {}
        for {set i 0} {$i < $n} {incr i} { lappend out "$Tag $label $i" }
        return $out
    }

    # A second device of $acc: a front end of its own (transient), signed
    # in and walked.
    proc twin {acc} {
        variable Extra
        set fe [namespace current]::twin[incr [namespace current]::Seq]
        tacky_type create $fe -transient 1 \
            {*}[tacky_backend_args [tacky_test_backend]] {*}[server_args backend]
        $fe setting set -key messages_from_strangers -value 1
        lappend Extra $fe
        set user [lindex [split $acc @] 0]
        set dom [lindex [split $acc @] 1]
        $fe account add -acc $acc -password [pass $acc] -domain $dom -username $user
        $fe account enable -acc $acc
        set c [$fe client $acc]
        waitUntil {[$c conn isReady] && [$c message walkComplete]}
        return $fe
    }

    # Whether $acc's archive holds a message whose origin-id is $id: one
    # query, filtered by nothing, its results read as they come.
    proc mamHas {acc id} {
        set v [namespace current]::_mamhas[incr [namespace current]::Seq]
        set $v 0
        set found [namespace current]::_found[incr [namespace current]::Seq]
        set $found 0
        set c [c $acc]
        set qid q[incr [namespace current]::Seq]
        $c conn configure -onconsole [list apply {{found id dir xml args} {
            if {$dir eq "in" && [string match *<result* $xml] && [string match *$id* $xml]} { set $found 1 }
        }} $found $id]
        $c conn console 1
        $c iq request -type set -to $acc -payload [j query -ns urn:xmpp:mam:2 -queryid $qid {
            j set -ns http://jabber.org/protocol/rsm { j before ; j max -body 200 }
        }] -command [list apply {{v args} { set $v 1 }} $v] -onerror [list apply {{v args} { set $v 1 }} $v]
        waitUntil "\[set $v\]"
        settle 300
        $c conn console 0
        set r [set $found]
        unset $v $found
        return $r
    }

    set common {
        -setup { ::test::catchup_e2e::begin }
        -cleanup { ::test::catchup_e2e::cleanup }
    }

    # == 1. One-to-one ===========================================================

    # $acc away while $from writes $n messages under $mode (plain, or OMEMO
    # with the chat's mode $omemoMode), then back: what the store holds.
    proc absence {from acc n mode {omemoMode auto}} {
        variable Tag
        add $acc
        add $from
        on $acc
        on $from
        friends $acc $from
        if {$mode eq "omemo"} { omemoReady $from $acc [deviceOf $acc] $omemoMode }
        set a [anchor $from $acc $mode]
        set full [[c $acc] cget -jid]
        off $acc
        gone $from $full
        set sent [write $from $acc $n $mode $mode]
        flush [list $from]
        on $acc
        settle 1000
        set p [verify $acc $from $a $sent [expr {$mode eq "omemo"}]]
        if {$mode eq "omemo"} { lappend p {*}[senderFailed $from $acc $sent] }
        return $p
    }

    test catchup-e2e-1to1-plain-over-a-page \
        {a contact's 50 plain messages written while the account was away (over two pages) are all stored, once each, in order} \
        -constraints {withServer} {*}$common -body {
            absence $::test::catchup_e2e::B $::test::catchup_e2e::A 50 plain
        } -result {}

    test catchup-e2e-1to1-omemo-legacy-over-a-page \
        {a contact's 50 OMEMO 0.3 messages written while the account was away are all stored once each, in order, decrypted} \
        -constraints {withServer} {*}$common -body {
            absence $::test::catchup_e2e::B $::test::catchup_e2e::A 50 omemo legacy
        } -result {}

    test catchup-e2e-1to1-omemo-v2-over-a-page \
        {a contact's 50 OMEMO 2 messages written while the account was away are all stored once each, in order, decrypted} \
        -constraints {withServer} {*}$common -body {
            absence $::test::catchup_e2e::B $::test::catchup_e2e::A 50 omemo modern
        } -result {}

    test catchup-e2e-1to1-omemo-contact-new-device \
        {the contact writes 10 OMEMO messages, then from a new device (a reinstall: a new key) 30 more, all while the account is away: back, all 40 are stored decrypted, once each, in order} \
        -constraints {withServer} {*}$common -body {
            variable A
            variable B
            variable Extra
            add $A
            add $B
            on $A
            on $B
            friends $A $B
            set dev [deviceOf $A]
            omemoReady $B $A $dev
            set a [anchor $B $A omemo]
            set full [[c $A] cget -jid]
            off $A
            gone $B $full
            set sent [write $B $A 10 omemo old]
            flush [list $B]
            off $B
            # The new install: a store of its own, a new device id.
            set fe [namespace current]::newdev[incr [namespace current]::Seq]
            tacky_type create $fe -transient 1 \
                {*}[tacky_backend_args [tacky_test_backend]] {*}[server_args backend]
            $fe setting set -key messages_from_strangers -value 1
            lappend Extra $fe
            $fe account add -acc $B -password [pass $B] -domain $::test::catchup_e2e::HOST -username e2eb
            $fe account enable -acc $B
            set nb [$fe client $B]
            waitUntil {[$nb conn isReady] && [$nb message walkComplete]}
            omemoReady $B $A $dev auto $fe
            lappend sent {*}[write $B $A 30 omemo new $fe]
            waitUntil {[llength [lmap r [$nb message messagestore rows $A] {
                if {[dict get $r server_status] ne "pending"} continue; set r }]] == 0}
            # The new install stays (its destroy would retire its device).
            $fe account disable -acc $B
            on $A
            settle 1500
            verify $A $B $a $sent 1
        } -result {}

    # The receiving session hibernated with messages on their way: its link
    # goes silent (the proxy's freeze: the phone's network gone under it),
    # the contact writes, the server queues them for the session and, with
    # push enabled, tells the push service; then $how: `resume`, the link
    # cut and the same process back (a XEP-0198 resume), or `restart`, the
    # app killed and started again on its store (a fresh bind; the server
    # ends the old session when it will).
    proc hibernated {from acc how {mode omemo}} {
        variable Pushes
        variable Profile
        variable REMOTE
        set Pushes 0
        set proxy [add $acc 1]
        add $from
        on $acc
        on $from
        friends $acc $from
        set pushed [expr {[lindex [split $acc @] 1] eq $REMOTE ? "remote" : [pushService $acc]}]
        if {$mode eq "omemo"} { omemoReady $from $acc [deviceOf $acc] }
        set a [anchor $from $acc $mode]
        waitUntil {[dict get [[::test::catchup_e2e::c $acc] conn status] unacked] == 0}
        $proxy freeze
        set sent [write $from $acc 30 $mode hib]
        flush [list $from]
        # The server writes them into the dead link; give it time to.
        settle 3000
        if {$how eq "resume"} {
            $proxy kill
        } else {
            catch {tacky destroy}
            $proxy kill
            server_tacky {*}$Profile
            if {[info exists ::env(E2E_REMOTE_CA)]} {
                tacky setting set -key tls_ca_file -value $::env(E2E_REMOTE_CA)
            }
        }
        if {$how ne "resume"} { on $acc } else {
            waitUntil {[[::test::catchup_e2e::c $acc] conn isReady]}
        }
        waitUntil {[::test::catchup_e2e::count $acc $from [lindex $sent end]] >= 1}
        set seen [llength [lmap b $sent { if {[::test::catchup_e2e::count $acc $from $b] == 0} continue; set b }]]
        puts stderr "e2e hibernated $how $mode: [llength $sent] sent, $seen stored at the first sight of the last"
        # What the server hands over late (a resumed queue, an offline
        # store flushed, an old session's queue routed on) has time to.
        settle 5000
        puts stderr "e2e hibernated $how $mode: pushes $Pushes (push enable: $pushed)"
        # Openfire, a session it could not resume (and a fresh bind after a
        # restart): what the old session held unacknowledged it routes on
        # (StreamManager onClose) with a <delay/> of its own, as offline
        # messages, at a moment of its choosing -- after the new session's
        # offline window has closed, so those rows are filed at their
        # arrival, after the archive's copies of the others. All there, once
        # each; their order is not held against the server.
        set rsrv [expr {[lindex [split $acc @] 1] eq $REMOTE ? $::env(E2E_REMOTE_SERVER) : [server]}]
        set ordered [expr {$rsrv ne "openfire"}]
        verify $acc $from $a $sent [expr {$mode eq "omemo"}] tacky $ordered
    }

    test catchup-e2e-1to1-hibernated-then-resumed \
        {OMEMO messages sent to a hibernated session (its link silent, the push service told) are all stored once each, decrypted, when the same process resumes} \
        -constraints {withServer} {*}$common -body {
            hibernated $::test::catchup_e2e::B $::test::catchup_e2e::A resume
        } -result {}

    test catchup-e2e-1to1-hibernated-then-app-restarted \
        {OMEMO messages sent to a hibernated session are all stored once each, decrypted, when the app is killed and started again on its store (a fresh bind)} \
        -constraints {withServer} {*}$common -body {
            hibernated $::test::catchup_e2e::B $::test::catchup_e2e::A restart
        } -result {}

    test catchup-e2e-1to1-plain-hibernated-then-app-restarted \
        {plain messages sent to a hibernated session are all stored once each when the app is killed and started again on its store} \
        -constraints {withServer} {*}$common -body {
            hibernated $::test::catchup_e2e::B $::test::catchup_e2e::A restart plain
        } -result {}

    # On Openfire neither copy of such a message names an id: the anchor's
    # live and archived ones, and the queue's, which the server routes on
    # and archives again (message.tcl IdlessCopy, LiveCopyOf). The newest
    # page at its real size, which holds both copies: with a page's border
    # between them, the later one read first, both are kept.
    test catchup-e2e-1to1-no-ids-hibernated-then-app-restarted \
        {the same with messages whose sender gave them no id: each stored once} \
        -constraints {withServer} {*}$common -body {
            variable Knobs
            set ::tacky_message::PeekPageMax [lindex $Knobs 1]
            hibernated $::test::catchup_e2e::B $::test::catchup_e2e::A restart bare
        } -result {}

    test catchup-e2e-1to1-live-while-paging \
        {while the walk is paging through 60 OMEMO messages the contact writes 10 more live: all 70 are stored once each, in order, decrypted} \
        -constraints {withServer} {*}$common -body {
            variable A
            variable B
            add $A
            add $B
            on $A
            on $B
            friends $A $B
            omemoReady $B $A [deviceOf $A]
            set a [anchor $B $A omemo]
            set full [[c $A] cget -jid]
            off $A
            gone $B $full
            set sent [write $B $A 60 omemo away]
            flush [list $B]
            set live [bodies live 10]
            atPage $A 1 [list ::test::catchup_e2e::write $B $A 10 omemo live]
            on $A
            waitUntil {[::test::catchup_e2e::count $::test::catchup_e2e::A $::test::catchup_e2e::B [lindex $live end]] >= 1}
            flush [list $B]
            settle 1500
            verify $A $B $a [concat $sent $live] 1
        } -result {}

    # == 2. Our other device ======================================================

    test catchup-e2e-own-device-writes-while-away \
        {while this device is away our other device and the contact exchange 25 OMEMO messages each: back, this device holds all 50 (ours as outgoing) once each, in order, decrypted} \
        -constraints {withServer} {*}$common -body {
            variable A
            variable B
            add $A
            add $B
            on $A
            on $B
            friends $A $B
            set devA [deviceOf $A]
            omemoReady $B $A $devA
            set a [anchor $B $A omemo]
            set fe [twin $A]
            set dev2 [deviceOf $A $fe]
            omemoReady $A $B [deviceOf $B] auto $fe
            # The other device's sends are keyed for this one too.
            waitUntil {$devA in [[$fe client $::test::catchup_e2e::A] omemo device_list -jid $::test::catchup_e2e::A]}
            set full [[c $A] cget -jid]
            off $A
            gone $B $full
            set sent {}
            for {set i 0} {$i < 25} {incr i} {
                # One at a time, each taken by the server before the next,
                # so the order is the archive's.
                lappend sent {*}[write $A $B 1 omemo mine$i $fe]
                waitUntil {[llength [lmap r [[$fe client $::test::catchup_e2e::A] message messagestore rows $::test::catchup_e2e::B] {
                    if {[dict get $r server_status] ne "pending"} continue; set r }]] == 0}
                lappend sent {*}[write $B $A 1 omemo theirs$i]
                flush [list $B]
            }
            on $A
            settle 1500
            verify $A $B $a $sent 1
        } -result {}

    # == 3. Rooms =================================================================

    # Every one of $want in the room's chat on $c once, no hole: {missing
    # doubled holes}.
    # {missing doubled} of the bodies $want in $c's store of the room.
    proc roomMissing {c room want} {
        set missing 0
        set doubled 0
        set rows [$c message messagestore rows $room?join]
        foreach b $want {
            set n 0
            foreach r $rows { if {[dict get $r kind] eq "message" && [dict get $r body] eq $b} { incr n } }
            if {$n == 0} { incr missing }
            if {$n > 1} { incr doubled }
        }
        list $missing $doubled
    }

    proc roomCheck {c room want} {
        lassign [roomMissing $c $room $want] missing doubled
        set holes [llength [$c message messagestore hole list $room?join]]
        if {$holes && [server] eq "openfire"} {
            # Openfire's room archive names a message by its log's numeric
            # id in <result id> while its stanza-id and RSM's first/last are
            # UUIDs (the rig's header): a walk cannot always tie its pages
            # to what it holds, and a hole stays though nothing is missing.
            # A server limitation; told, not failed.
            puts stderr "E2EROOM [tcltest::configure -match] openfire: $holes hole(s) left with nothing missing"
            set holes 0
        }
        set r [list $missing $doubled $holes]
        if {$r ne {0 0 0}} { puts stderr "E2EROOM [tcltest::configure -match] $r" }
        return $r
    }

    test catchup-e2e-room-over-a-page \
        {a room says 50 messages while the account is away: back and in the room again, it holds every one once, with no hole} \
        -constraints {withServer} {*}$common -body {
            variable A
            variable C
            add $A
            add $C
            on $A
            on $C
            set room [newRoom]
            set a [c $A]
            join $a $room e2ea
            set heard [bodies heard 1]
            say [c $C] $room $heard
            waitUntil {[::test::catchup_e2e::count $::test::catchup_e2e::A $room?join [lindex $heard 0]] == 1}
            waitUntil {[::test::catchup_e2e::synced $a $room]}
            off $A
            settle 1200
            set said [bodies away 50]
            say [c $C] $room $said
            on $A
            join $a $room e2ea
            waitUntil {[::test::catchup_e2e::synced $a $room]}
            roomCheck $a $room [concat $heard $said]
        } -result {0 0 0}

    test catchup-e2e-room-own-device-in-the-room-while-away \
        {while this device is away our other device is in the room, hears 30 messages and says 5, and leaves: back, this device holds all 35 once each, with no hole} \
        -constraints {withServer} {*}$common -body {
            variable A
            variable C
            add $A
            add $C
            on $A
            on $C
            set room [newRoom]
            set a [c $A]
            join $a $room e2ea
            set heard [bodies heard 1]
            say [c $C] $room $heard
            waitUntil {[::test::catchup_e2e::count $::test::catchup_e2e::A $room?join [lindex $heard 0]] == 1}
            waitUntil {[::test::catchup_e2e::synced $a $room]}
            off $A
            settle 1200
            set fe [twin $A]
            set p [$fe client $A]
            join $p $room e2ea
            set said [bodies room 30]
            say [c $C] $room $said
            set own [bodies phone 5]
            say $p $room $own
            leave $p $room
            settle 1200
            on $A
            join $a $room e2ea
            waitUntil {[::test::catchup_e2e::synced $a $room]}
            roomCheck $a $room [concat $heard $said $own]
        } -result {0 0 0}

    test catchup-e2e-room-mucsub-while-away \
        {an account following a room over MUC/Sub, away while the room says 40 messages and our other device is in it for some: back and joined, it holds every one once, with no hole} \
        -constraints {withServer ejabberdOnly} {*}$common -body {
            variable A
            variable C
            add $A
            add $C
            on $A
            on $C
            set room [newRoom]
            set a [c $A]
            wait_call $a mucsub subscribe -jid $room -nick e2ea
            join $a $room e2ea
            set heard [bodies heard 1]
            say [c $C] $room $heard
            waitUntil {[::test::catchup_e2e::count $::test::catchup_e2e::A $room?join [lindex $heard 0]] == 1}
            waitUntil {[::test::catchup_e2e::synced $a $room]}
            off $A
            settle 1200
            set out1 [bodies nobody 10]
            say [c $C] $room $out1
            set fe [twin $A]
            set p [$fe client $A]
            join $p $room e2ea
            set in [bodies phonein 20]
            say [c $C] $room $in
            set own [bodies phone 3]
            say $p $room $own
            leave $p $room
            settle 1200
            set out2 [bodies nobody2 10]
            say [c $C] $room $out2
            on $A
            join $a $room e2ea
            waitUntil {[::test::catchup_e2e::synced $a $room]}
            set r [roomCheck $a $room [concat $heard $out1 $in $own $out2]]
            catch {wait_call $a mucsub unsubscribe -jid $room}
            set r
        } -result {0 0 0}

    # Each of $want in $c's room as a row of its own, once, decrypted:
    # {missing doubled clear placeholders}, clear the rows of $want that
    # are no OMEMO rows, placeholders the room's placeholders and runs.
    proc roomOmemoCheck {c room want} {
        set missing 0
        set doubled 0
        set clear 0
        set ph 0
        set rows [$c message messagestore rows $room?join]
        foreach r $rows {
            if {[dict get $r kind] eq "message"
                    && ([dict get $r unreadable] ne "" || [dict get $r unreadable_run] ne "")} { incr ph }
        }
        foreach b $want {
            set n 0
            foreach r $rows {
                if {[dict get $r kind] ne "message" || [dict get $r body] ne $b} continue
                incr n
                if {[dict get $r encryption] ne "omemo"} { incr clear }
            }
            if {$n == 0} { incr missing }
            if {$n > 1} { incr doubled }
        }
        set r [list $missing $doubled $clear $ph]
        if {$r ne {0 0 0 0}} {
            puts stderr "E2EROOM [tcltest::configure -match] $r"
            foreach row $rows {
                if {[dict get $row kind] ne "message"} continue
                puts stderr "  [dict get $row timestamp] [dict get $row server_id] [dict get $row encryption]\
                    u=[dict get $row unreadable][dict get $row unreadable_run] [string range [dict get $row body] 0 60]"
            }
        }
        return $r
    }

    # libtacky issue #78: an OMEMO room (members-only, non-anonymous) the
    # account follows over MUC/Sub too. What the room says while it is away
    # comes back twice: first as the MUC/Sub copy in its own archive, read
    # at the reconnect before the room's disco#info says it vouches for
    # occupant ids, so its occupant-id is not believed and it names no
    # sender: counted in the day's run as unknown_sender; then from the
    # room's archive at the join, the same stanza-id and occupant-id, now
    # believed: decrypted, and out of the count. Needs the rooms'
    # occupant-ids (XMPP_MUC_OCCUPANT_ID=1: without them no archived room
    # message names its sender to libtacky).

    test catchup-e2e-room-mucsub-omemo-while-away \
        {an account following an OMEMO room over MUC/Sub, away while the room says 3 encrypted messages: back and joined, it holds each once, decrypted, and no unreadable run or placeholder (issue #78)} \
        -constraints {withServer ejabberdOnly mucOccupantId} {*}$common -body {
            variable A
            variable C
            add $A
            add $C
            on $A
            on $C
            friends $A $C
            set room [newRoom]
            set a [c $A]
            set o [c $C]
            set form [wait_call $o muc get_config -jid $room]
            set form [::tacky::forms::apply $form \
                {muc#roomconfig_membersonly 1 muc#roomconfig_whois anyone}]
            wait_call $o muc set_config -jid $room -form $form
            wait_call $o muc affiliation -jid $room -target $A -affiliation member
            wait_call $a mucsub subscribe -jid $room -nick e2ea
            join $a $room e2ea
            foreach x [list $a $o] {
                waitUntil {[dict get [$x omemo room_status -jid $room] eligible]}
            }
            set heard [bodies heard 1]
            say $o $room $heard
            waitUntil {[::test::catchup_e2e::count $::test::catchup_e2e::A $room?join [lindex $heard 0]] == 1}
            waitUntil {[::test::catchup_e2e::synced $a $room]}
            off $A
            settle 1200
            set said [bodies away 3]
            say $o $room $said
            on $A
            join $a $room e2ea
            waitUntil {[::test::catchup_e2e::synced $a $room]}
            set r [roomOmemoCheck $a $room [concat $heard $said]]
            catch {wait_call $a mucsub unsubscribe -jid $room}
            set r
        } -result {0 0 0 0}

    # The room's syncs on $acc from now: the $which-th starts cut the link
    # (each resumed after), $how `kill` (the proxy's).
    proc cutAt {acc room proxy which} {
        variable Listeners
        set ::test::catchup_e2e::Started 0
        set ::test::catchup_e2e::Kills 0
        lappend Listeners [tacky listen message <CatchupStarted> -acc $acc -jid $room?join \
            [list apply {{proxy which args} {
                incr ::test::catchup_e2e::Started
                if {$::test::catchup_e2e::Started in $which} {
                    after 30 [list apply {{proxy} {
                        incr ::test::catchup_e2e::Kills
                        catch {$proxy kill}
                    }} $proxy]
                }
            }} $proxy $which]]
    }

    proc roomAway {how} {
        variable A
        variable C
        variable Profile
        set proxy [add $A 1]
        add $C
        on $A
        on $C
        set room [newRoom]
        # The restart takes both accounts out of the room at once, and a
        # room that is not persistent ends with its last occupant, its
        # archive with it: the join after would make a new, empty one, and
        # what the walk had not read yet would be nowhere to be had.
        if {$how eq "restart"} { persistent [c $C] $room }
        set a [c $A]
        $a conn configure -backoff {50 100 200 400}
        join $a $room e2ea
        tacky bookmarks item -acc $A -jid $room -autojoin 1
        set heard [bodies heard 1]
        say [c $C] $room $heard
        waitUntil {[::test::catchup_e2e::count $::test::catchup_e2e::A $room?join [lindex $heard 0]] == 1}
        waitUntil {[::test::catchup_e2e::synced $a $room]}
        off $A
        settle 1200
        set said [bodies away 70]
        say [c $C] $room $said
        if {$how eq "cuts"} {
            # The bookmark joins the room at the sign-in: its peek, and the
            # walks after the first and the second resume, are cut.
            cutAt $A $room $proxy {1 3 5}
            tacky account enable -acc $A
            waitUntil {[[::test::catchup_e2e::c $::test::catchup_e2e::A] conn isReady]}
            if {[catch {waitUntil {$::test::catchup_e2e::Kills >= 3 && [[::test::catchup_e2e::c $::test::catchup_e2e::A] conn isReady]
                && [::test::catchup_e2e::synced [::test::catchup_e2e::c $::test::catchup_e2e::A] $room]} 120000}]} {
                error "the room's catch-up did not settle: $::test::catchup_e2e::Started syncs started,\
                    $::test::catchup_e2e::Kills cuts, ready [[c $A] conn isReady], synced [synced [c $A] $room]"
            }
            # Nothing runs either between the last resume and the bookmark's
            # join after it: whole by itself soon after is what is asked.
            catch {waitUntil {[::test::catchup_e2e::joined [::test::catchup_e2e::c $::test::catchup_e2e::A] $room]
                && [::test::catchup_e2e::roomMissing [::test::catchup_e2e::c $::test::catchup_e2e::A] $room $said] eq {0 0}
                && ![llength [[::test::catchup_e2e::c $::test::catchup_e2e::A] message messagestore hole list $room?join]]} 30000}
        } else {
            # A fresh bind halfway through the room's catch-up: the app
            # killed at the moment its newest page is stored (the peek,
            # whose bracket closes first), the walk through what is below
            # still to come, and started again on its store. Waited for by
            # vwait: a poll let the walk end before the kill, most times.
            variable Listeners
            variable TIMEOUT
            set v [namespace current]::_peeked[incr [namespace current]::Seq]
            lappend Listeners [tacky listen message <CatchupDone> -acc $A -jid $room?join \
                [list apply {{v args} { set $v 1 }} $v]]
            set late [after $TIMEOUT [list set $v 0]]
            tacky account enable -acc $A
            vwait $v
            after cancel $late
            if {![set $v]} { error "the room's newest page never came" }
            set left [lindex [roomMissing $a $room $said] 0]
            if {!$left || ![llength [$a message messagestore hole list $room?join]]} {
                error "not killed mid-way: $left of [llength $said] still to come"
            }
            catch {tacky destroy}
            $proxy kill
            server_tacky {*}$Profile
            on $A
            set a [c $A]
            if {![joined $a $room]} { join $a $room e2ea }
            waitUntil {[::test::catchup_e2e::synced $a $room]} 120000
            # The owner back, for the cleanup's destroy of the room.
            on $C
        }
        roomCheck [c $A] $room [concat $heard $said]
    }

    # MongooseIM (to 6.13.0) sends a resumed stream its own room's
    # unavailable presence (status 110) behind <resumed/> (the old stream's
    # process ends "resumed" and the room takes it for the occupant
    # leaving): the bookmark joins the room again at each resume, and its
    # catch-up is taken up where the cut left it.
    test catchup-e2e-room-link-cut-thrice-resumed \
        {back after a room said 70 messages, the link cut three times during the room's catch-up, each resumed: every message once, no hole} \
        {*}$common -constraints {withServer} -body {
            roomAway cuts
        } -result {0 0 0}

    test catchup-e2e-room-fresh-bind-mid-walk \
        {back after a room said 70 messages, the app killed with the room's newest page stored and its walk to come, and started again on its store (a fresh bind): every message once, no hole} \
        -constraints {withServer} {*}$common -body {
            roomAway restart
        } -result {0 0 0}

    # == 4. A contact on another server (s2s) ======================================

    test catchup-e2e-s2s-device-list-and-bundles \
        {across s2s each side reads the other's OMEMO device list and bundles: a session is built both ways and a message read each way} \
        -constraints {withServer s2sRig} {*}$common -body {
            variable A
            variable R
            add $A
            add $R
            on $A
            on $R
            friends $A $R
            omemoReady $R $A [deviceOf $A]
            omemoReady $A $R [deviceOf $R]
            set x [anchor $R $A omemo]
            set y "$::test::catchup_e2e::Tag back"
            tacky message send -acc $A -chat $R -body $y
            waitUntil {[::test::catchup_e2e::count $::test::catchup_e2e::R $::test::catchup_e2e::A $y] == 1}
            list [count $A $R $x] [count $R $A $y]
        } -result {1 1}

    # OMEMO 2 alone between strangers across s2s (the report of 2026-12-09:
    # a bot on Openfire 5.2.0 Alpha, before OF-3416, reachable over OMEMO
    # 0.3 only): each side reads the other's device list and bundle with
    # no presence subscription, so both must be published open, and the
    # bundles node with a max_items the server answers.
    test catchup-e2e-s2s-omemo-v2-without-subscription \
        {across s2s, with no presence subscription either way, an OMEMO 2 only chat is built both ways and a message read each way} \
        -constraints {withServer s2sRig} {*}$common -body {
            variable B
            variable REMOTE
            set S e2es@$REMOTE
            add $B
            add $S
            on $B
            on $S
            omemoReady $S $B [deviceOf $B] modern
            omemoReady $B $S [deviceOf $S] modern
            set x "$::test::catchup_e2e::Tag to local"
            set y "$::test::catchup_e2e::Tag to remote"
            tacky message send -acc $S -chat $B -body $x
            tacky message send -acc $B -chat $S -body $y
            waitUntil {[::test::catchup_e2e::count $::test::catchup_e2e::B $S $x] == 1
                && [::test::catchup_e2e::count $S $::test::catchup_e2e::B $y] == 1}
            set enc {}
            foreach {acc chat body} [list $B $S $x $S $B $y] {
                foreach r [msgRows $acc $chat] {
                    if {[dict get $r body] eq $body} { lappend enc [dict get $r encryption] }
                }
            }
            set unsubscribed [expr {[catch {tacky roster subscription -acc $B -jid $S} sub]
                || $sub in {none {}}}]
            list $unsubscribed $enc
        } -result {1 {omemo omemo}}

    foreach {mode name} {legacy legacy modern v2} {
        test catchup-e2e-s2s-omemo-$name-remote-to-local-over-a-page \
            "a contact on another server writes 50 OMEMO ($name) messages while the account is away: all stored once each, in order, decrypted" \
            -constraints {withServer s2sRig} {*}$common -body [string map [list MODE $mode] {
                absence $::test::catchup_e2e::R $::test::catchup_e2e::A 50 omemo MODE
            }] -result {}

        test catchup-e2e-s2s-omemo-$name-local-to-remote-over-a-page \
            "the account writes 50 OMEMO ($name) messages to a contact on another server who is away: the contact back, all stored once each, in order, decrypted" \
            -constraints {withServer s2sRig} {*}$common -body [string map [list MODE $mode] {
                absence $::test::catchup_e2e::A $::test::catchup_e2e::R 50 omemo MODE
            }] -result {}
    }

    test catchup-e2e-s2s-hibernated-then-app-restarted \
        {OMEMO messages from a contact on another server, sent to a hibernated session, are all stored once each, decrypted, when the app is killed and started again} \
        -constraints {withServer s2sRig} {*}$common -body {
            hibernated $::test::catchup_e2e::R $::test::catchup_e2e::A restart
        } -result {}

    test catchup-e2e-s2s-remote-hibernated-then-app-restarted \
        {OMEMO messages to a contact on another server whose session is hibernated are all stored there once each, decrypted, when that app is killed and started again} \
        -constraints {withServer s2sRig} {*}$common -body {
            hibernated $::test::catchup_e2e::A $::test::catchup_e2e::R restart
        } -result {}

    # What the server archives of a one-to-one message with no <body/>: an
    # OMEMO key transport or heartbeat (heal.tcl SendEmpty), or an OMEMO 2
    # message from a client that sends no fallback body. Written by hand
    # (an <encrypted/> stand-in with a <store/> hint) to the account while
    # it is away, from a local contact and from one on another server; then
    # the account's own archive asked for it. {local remote}: 1 when the
    # archive holds it. Openfire's monitoring plugin archives no message
    # without a body (ArchiveInterceptor), whatever its hints: a server
    # limitation, which libtacky's own OMEMO messages meet with XEP-0384's
    # fallback body.
    test catchup-e2e-bodyless-store-hinted-message-archived \
        {a message without a body but with a <store/> hint, sent to the account while it is away, is in the account's archive} \
        -constraints {withServer} {*}$common -body {
            variable A
            variable B
            variable R
            variable Tag
            add $A
            add $B
            set remote [testConstraint s2sRig]
            if {$remote} { add $R; on $R }
            on $A
            on $B
            set full [[c $A] cget -jid]
            off $A
            gone $B $full
            set senders [list $B]
            if {$remote} { lappend senders $R }
            foreach s $senders {
                [c $s] conn writeImmediate [j message -type chat -to $A -id $Tag-[lindex [split $s @] 0] {
                    j encrypted -ns urn:xmpp:omemo:2 {
                        j header -sid 1 { j keys -jid $::test::catchup_e2e::A { j key -rid 2 -kex true -body QUFBQQ== } }
                    }
                    j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:omemo:2
                    j store -ns urn:xmpp:hints
                    j origin-id -ns urn:xmpp:sid:0 -id $Tag-[lindex [split $s @] 0]
                }]
            }
            flush $senders
            settle 2000
            on $A
            set got {}
            foreach s $senders {
                set id $Tag-[lindex [split $s @] 0]
                lappend got [expr {[mamHas $A $id] ? 1 : 0}]
            }
            if {!$remote} { lappend got n/a }
            set got
        } -result [expr {[info exists ::env(TACKY_SERVER)] && $::env(TACKY_SERVER) eq "openfire"
                && ![info exists ::env(XMPP_OPENFIRE_OURS)]
            ? ([testConstraint s2sRig] ? {0 0} : {0 n/a})
            : ([testConstraint s2sRig] ? {1 1} : {1 n/a})}]
}
