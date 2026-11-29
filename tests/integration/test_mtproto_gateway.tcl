# Telegram secret chats (https://ns.another.im/mtproto/1, docs/protocol/
# mtproto-1.md) against a real server: a gateway in the test itself
# serves on the rig's component listener as component.example.local
# (helpers.tcl: server_component), identity gateway/telegram, and stands in
# for Telegram and for its user Alice's app at once: it answers dh-config with
# Telegram's known good prime, takes the device's <request>, and Alice's own
# engine (tacky::xmpp::mtproto, the same code a device runs) accepts it, so
# the key, every seal and every sequence number cross the server between two
# real engines while the gateway relays only opaque bytes, iq by iq, as §2
# says. Alice answers every text with "echo: " and the text, and can offer a
# chat of her own. Romeo's device is a libtacky client on the rig, subscribed
# to the gateway as a transport's user would be.
# protocols: mtproto
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client
package require tacky::xmpp::component
package require tacky::xmpp::mtproto

namespace eval ::test::mtg_int {

    variable NS https://ns.another.im/mtproto/1
    variable HOST "example.local"
    variable TIMEOUT 15000
    variable ROMEO "romeo@example.local"
    variable C ""
    variable Events {}
    variable _n 0
    # Telegram's known good 2048-bit prime (security_guidelines), g 3.
    variable P [binary decode hex [string cat \
        C71CAEB9C6B1C9048E6C522F70F13F73980D40238E3E21C14934D037563D930F \
        48198A0AA7C14058229493D22530F4DBFA336F6E0AC925139543AED44CCE7C37 \
        20FD51F69458705AC68CD4FE6B6B13ABDC9746512969328454F18FAF8C595F64 \
        2477FE96BB2A941D5BCD1D4AC8CC49880708FA9B378E3C4F3A9060BEE67CF9A4 \
        A4A695811051907E162753B56B0F6B410DBA74D8A84B2A14B3144E0EF1284754 \
        FD17ED950D5965B4B9DD46582DB1178D169C6BC465B0D6FF9CA3928FEF5B9AE4 \
        E418FC15E83EBEA0F87FA9FF5EED70050DED2849F47BF959D956850CE929851F \
        0D8115F635B105EE2E4E15D04B2454BF6F4FADF034B10403119CD8E3B92FCC5B]]
    # chat id -> {owner FULL engine STATE seq N texts {what Alice read}
    #             state waiting|ready|ended}
    variable Chats
    array set Chats {}
    variable NextChat 4100
    # The device's full JID, as the gateway saw it on its first iq.
    variable Device ""
    # Every <discard/> taken, {chat delete_history}.
    variable Discards {}

    proc onEvent {h ev} {
        variable Events
        lappend Events $ev
        set [namespace current]::tick 1
    }

    proc gw {} { return [dict get [server_component] domain] }
    proc alice {} { return alice@[gw] }
    proc bare {jid} { lindex [split $jid /] 0 }
    proc attr {node name} {
        if {[dict exists $node attrs $name]} { return [dict get $node attrs $name] }
        return ""
    }
    proc child {node} { lindex [dict get $node children] 0 }
    proc chatJid {id} { return alice+e2e-$id@[gw] }
    proc chatOf {to} {
        if {[regexp {^alice\+e2e-([0-9]+)@} $to -> id]} { return $id }
        return ""
    }

    # Alice's app sends BODIES (the engine's sealed output) into chat ID,
    # each an iq set from her chat JID to the owner, one after another.
    proc deliver {id bodies} {
        variable Chats
        variable C
        variable NS
        foreach b $bodies {
            set c $Chats($id)
            set n [expr {[dict get $c seq] + 1}]
            dict set Chats($id) seq $n
            set tag [expr {[dict getdef $b service 1] ? "service" : "message"}]
            set node [j iq -type set -to [dict get $c owner] -from [chatJid $id] {
                j $tag -ns $NS -seq $n -random_id [dict get $b random_id] -date [clock seconds] -qts $n {
                    j data -body [binary encode base64 [dict get $b data]]
                }
            }]
            tacky::xmpp::component request $C $node -command [list apply {{args} {}}]
        }
    }

    # What Alice's app read: her texts answered with "echo: ".
    proc aliceReads {id data} {
        variable Chats
        lassign [::tacky::xmpp::mtproto::receive [dict get $Chats($id) engine] $data [clock seconds]] st items
        dict set Chats($id) engine $st
        set out {}
        foreach it $items {
            lappend out {*}[dict getdef $it send {}]
            if {[dict get $it kind] ne "message"} continue
            set text [dict getdef [dict get $it msg] message ""]
            dict lappend Chats($id) texts $text
            lassign [::tacky::xmpp::mtproto::send [dict get $Chats($id) engine] \
                [dict create _ decryptedMessage message "echo: $text"]] st data rid
            dict set Chats($id) engine $st
            lappend out [dict create data $data random_id $rid service 0]
        }
        deliver $id $out
    }

    proc onGet {h req} {
        variable NS
        variable P
        variable Device
        set Device [attr $req from]
        set q [child $req]
        switch -- [dict get $q tag] {
            dh-config {
                tacky::xmpp::component reply $h $req [j dh-config -ns $NS -version 1 -g 3 \
                    -p [binary encode base64 $P] \
                    -random [binary encode base64 [::tacky::crypto::random 256]]]
            }
            chats {
                tacky::xmpp::component reply $h $req [j chats -ns $NS]
            }
            default { tacky::xmpp::component fail feature-not-implemented }
        }
    }

    proc onSet {h req} {
        variable NS
        variable P
        variable Chats
        variable NextChat
        variable Device
        variable Discards
        set Device [attr $req from]
        set q [child $req]
        set to [attr $req to]
        switch -- [dict get $q tag] {
            request {
                if {[bare $to] ne [alice]} { tacky::xmpp::component fail item-not-found }
                set id [incr NextChat]
                set ga [binary decode base64 [attr $q g_a]]
                set e [::tacky::xmpp::mtproto::create -role recipient -p $P -g 3 \
                    -random [::tacky::crypto::random 256] -peer_value $ga]
                lassign [::tacky::xmpp::mtproto::accept $e $ga [clock seconds]] e bodies
                set Chats($id) [dict create owner [attr $req from] engine $e seq 0 texts {} state ready]
                tacky::xmpp::component reply $h $req [j chat -ns $NS -id $id -access_hash 77 \
                    -date [clock seconds] -state waiting -admin me]
                # Alice's app accepts at once.
                set d [::tacky::xmpp::mtproto::describe $e]
                tacky::xmpp::component request $h [j iq -type set -to [attr $req from] -from [chatJid $id] {
                    j state -ns $NS -kind ready -g_a_or_b [binary encode base64 [dict get $e g_a]] \
                        -key_fingerprint [dict get $d fp] -date [clock seconds]
                }] -command [list apply {{args} {}}]
                deliver $id $bodies
            }
            accept {
                set id [chatOf $to]
                if {![info exists Chats($id)]} { tacky::xmpp::component fail item-not-found }
                set e [dict get $Chats($id) engine]
                if {[catch {
                    ::tacky::xmpp::mtproto::established $e [binary decode base64 [attr $q g_b]] \
                        [attr $q key_fingerprint] [clock seconds]
                } r]} {
                    tacky::xmpp::component fail not-acceptable -text $r
                }
                lassign $r e bodies
                dict set Chats($id) engine $e
                dict set Chats($id) owner [attr $req from]
                dict set Chats($id) state ready
                tacky::xmpp::component reply $h $req [j chat -ns $NS -id $id -state ready -date [clock seconds]]
                deliver $id $bodies
            }
            send - service {
                set id [chatOf $to]
                if {![info exists Chats($id)]} { tacky::xmpp::component fail item-not-found }
                if {[dict get $Chats($id) owner] ne [attr $req from]} {
                    tacky::xmpp::component fail not-allowed -app [j not-owner -ns $NS]
                }
                tacky::xmpp::component reply $h $req [j sent -ns $NS -date [clock seconds]]
                set data [binary decode base64 [lindex [lmap c [dict get $q children] {
                    if {[dict get $c tag] ne "data"} continue
                    dict get $c body
                }] 0]]
                after idle [list [namespace current]::aliceReads $id $data]
            }
            discard {
                set id [chatOf $to]
                lappend Discards [list $id [attr $q delete_history]]
                if {[info exists Chats($id)]} { dict set Chats($id) state ended }
                tacky::xmpp::component reply $h $req
            }
            read - typing {
                tacky::xmpp::component reply $h $req
            }
            resume {
                tacky::xmpp::component reply $h $req [j chats -ns $NS]
            }
            default { tacky::xmpp::component fail feature-not-implemented }
        }
    }

    # Alice's app asks the device for a chat of her own.
    proc offer {} {
        variable Chats
        variable NextChat
        variable C
        variable NS
        variable P
        variable Device
        set id [incr NextChat]
        set e [::tacky::xmpp::mtproto::create -role creator -p $P -g 3 \
            -random [::tacky::crypto::random 256]]
        set Chats($id) [dict create owner $Device engine $e seq 0 texts {} state waiting]
        tacky::xmpp::component request $C [j iq -type set -to $Device -from [chatJid $id] {
            j offer -ns $NS -id $id -access_hash 88 -admin 5 -date [clock seconds] \
                -g_a [binary encode base64 [dict get $e g_a]]
        }] -command [list apply {{args} {}}]
        return [chatJid $id]
    }

    proc onPresence {h node} {
        set u [bare [attr $node from]]
        switch -- [attr $node type] {
            subscribe {
                tacky::xmpp::component send $h [j presence -type subscribed -to $u]
                tacky::xmpp::component send $h [j presence -to $u]
            }
            probe { tacky::xmpp::component send $h [j presence -to $u] }
        }
    }

    proc componentUp {} {
        variable C
        variable Events
        variable TIMEOUT
        variable NS
        if {$C ne "" && [dict get [tacky::xmpp::component status $C] ready]} return
        if {$C eq ""} {
            set c [server_component]
            set C [tacky::xmpp::component new -domain [dict get $c domain] \
                -secret [dict get $c secret] -host [server_address] -port [dict get $c port] \
                -name Telegram -backoff {500} -command [namespace current]::onEvent]
            tacky::xmpp::component disco $C identity gateway telegram -name Telegram
            tacky::xmpp::component disco $C feature $NS
            tacky::xmpp::component handle $C iq get $NS [namespace current]::onGet
            tacky::xmpp::component handle $C iq set $NS [namespace current]::onSet
            tacky::xmpp::component handle $C presence [namespace current]::onPresence
        }
        tacky::xmpp::component connect $C
        set end [expr {[clock milliseconds] + $TIMEOUT}]
        while {![dict get [tacky::xmpp::component status $C] ready]} {
            if {[clock milliseconds] > $end} { error "the gateway never became ready: $Events" }
            set tid [after 50 [list set [namespace current]::tick 0]]
            vwait [namespace current]::tick
            after cancel $tid
        }
    }

    proc componentDown {} {
        variable C
        if {$C eq ""} return
        catch {tacky::xmpp::component destroy $C}
        set C ""
    }

    # Wait until SCRIPT (evaluated in the caller) answers WANT, or TIMEOUT.
    proc until {script want} {
        variable TIMEOUT
        set end [expr {[clock milliseconds] + $TIMEOUT}]
        while {[set got [uplevel 1 $script]] ne $want} {
            if {[clock milliseconds] > $end} { return $got }
            set tid [after 50 [list set [namespace current]::tick 0]]
            vwait [namespace current]::tick
            after cancel $tid
        }
        return $got
    }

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

    proc bringUp {} {
        variable HOST
        variable ROMEO
        variable Chats
        variable Discards
        variable NextChat
        array unset Chats
        set Discards {}
        set NextChat 4100
        componentUp
        server_tacky
        tacky account add -acc $ROMEO -password romeopass -domain $HOST -username romeo
        tacky account enable -acc $ROMEO
        wait_events {
            {conn <State> -acc romeo@example.local -state connected}
            {message <CatchupDone> -acc romeo@example.local}
        }
        set acc [tacky client $ROMEO]
        if {[$acc roster subscription -jid [gw]] ni {to both}} {
            $acc roster subscribe -jid [gw]
            if {[until { $acc roster subscription -jid [gw] } to] ni {to both}} {
                error "the gateway never approved the subscription"
            }
        }
    }

    # Romeo's subscription to the gateway goes with the suite: it lives in
    # the server's roster, and a later suite on the same rig
    # (test_schedule's not-registered case) found him registered with the
    # component's domain through it (the whole set of 2026-11-02, both
    # servers); test_matrix_gateway's cleanup does the same.
    proc cleanup {} {
        catch {
            set acc [tacky client romeo@example.local]
            if {[$acc roster subscription -jid [gw]] ne ""} {
                $acc roster remove -jid [gw]
                set end [expr {[clock milliseconds] + 3000}]
                while {[clock milliseconds] < $end && [$acc roster subscription -jid [gw]] ne ""} {
                    after 100 {set ::test::mtg_int::_tick 1}
                    vwait ::test::mtg_int::_tick
                }
            }
        }
        catch {tacky destroy}
    }

    proc bodies {acc chat} {
        lmap r [$acc message messagestore rows $chat] {
            if {[dict get $r kind] ne "message" || [dict get $r notice] ne ""} continue
            dict get $r body
        }
    }

    set common {
        -constraints withServer
        -setup { ::test::mtg_int::bringUp }
        -cleanup { ::test::mtg_int::cleanup }
    }

    test mtproto-int-start-agree-and-talk \
        {romeo starts a chat with alice through the gateway on the rig: dh-config, request, alice's app accepts; both hold one key; a text reaches alice's engine and her echo comes back as a row} \
        {*}$common \
        -body {
            variable ROMEO
            variable Chats
            set acc [tacky client $ROMEO]
            lassign [ask { $acc mtproto start -jid [alice] -command %OK -onerror %ERR }] how chat
            if {$how ne "ok"} { error "start: $chat" }
            set st [until { dict get [$acc mtproto state -chat $chat] state } ready]
            set id [chatOf $chat]
            set mine [dict get [$acc mtproto state -chat $chat] key_hash]
            set hers [dict get [::tacky::xmpp::mtproto::describe [dict get $Chats($id) engine]] key_hash]
            $acc message send -chat $chat -body "wherefore art thou"
            set back [until { bodies $acc $chat } [list "wherefore art thou" "echo: wherefore art thou"]]
            set gw [string map {. \\.} $::test::server::COMPONENT_DOMAIN]
            list [regexp "^alice\\+e2e-\[0-9\]+@$gw\$" $chat] $st \
                [expr {$mine eq $hers && $mine ne ""}] [dict get $Chats($id) texts] $back \
                [dict get [lindex [$acc message messagestore rows $chat] 0] encryption]
        } -result [list 1 ready 1 {{wherefore art thou}} \
            {{wherefore art thou} {echo: wherefore art thou}} mtproto]

    test mtproto-int-an-offer-accepted-and-ended \
        {alice's app offers a chat: romeo's device shows the request, accepts it, a text goes both ways; end discards it on the gateway, the history kept} \
        {*}$common \
        -body {
            variable ROMEO
            variable Chats
            variable Discards
            set acc [tacky client $ROMEO]
            # The gateway learns the device's full JID from its first iq.
            lassign [ask { $acc mtproto start -jid [alice] -command %OK -onerror %ERR }] how first
            until { dict get [$acc mtproto state -chat $first] state } ready
            set chat [offer]
            set offered [until { expr {[$acc mtproto isChat $chat] ? [dict get [$acc mtproto state -chat $chat] state] : ""} } offered]
            lassign [ask { $acc mtproto accept -chat $chat -command %OK -onerror %ERR }] how acc2
            set st [until { dict get [$acc mtproto state -chat $chat] state } ready]
            $acc message send -chat $chat -body "but soft"
            set back [until { bodies $acc $chat } [list "but soft" "echo: but soft"]]
            $acc mtproto end -chat $chat
            set ended [until { lindex $Discards end } [list [chatOf $chat] false]]
            list $offered $how $st $back $ended [dict get [$acc mtproto state -chat $chat] state] \
                [llength [bodies $acc $chat]]
        } -result [list offered ok ready {{but soft} {echo: but soft}} [list 4102 false] ended 2]

    test mtproto-int-the-nudge-is-an-event \
        {the gateway's offline nudge, an ordinary chat message with <notice/>, reaches romeo as mtproto <Nudge> and no row} \
        {*}$common \
        -body {
            variable ROMEO
            variable C
            variable NS
            set acc [tacky client $ROMEO]
            set ::test::mtg_int::nudged ""
            set tag [tacky listen mtproto <Nudge> [list apply {{a} { set ::test::mtg_int::nudged [dict get $a -chat] }}]]
            tacky::xmpp::component send $C [j message -type chat -to $ROMEO -from [chatJid 4999] -id nudge1 {
                j body -body "New message in your Telegram secret chat"
                j nick -ns http://jabber.org/protocol/nick -body "\U1F512 Alice"
                j notice -ns $NS
                j store -ns urn:xmpp:hints
            }]
            set got [until { set ::test::mtg_int::nudged } [chatJid 4999]]
            tacky unlisten $tag
            list $got [llength [$acc message messagestore rows [chatJid 4999]]] \
                [llength [$acc message messagestore rows [alice]]]
        } -result [list alice+e2e-4999@$::test::server::COMPONENT_DOMAIN 0 0]

    # The archive the server hands ACC with WITH since START: every
    # archived message of this query as {body carries-our-namespace}.
    proc archived {acc with start} {
        variable NS
        set ::test::mtg_int::arch {}
        set ::test::mtg_int::done ""
        $acc bus subscribe mtgarch <Message> [list apply {{ns args} {
            set stanza [lindex $args end]
            # Only this query's results: the account's own catch-up runs
            # beside it and may hand over earlier suites' messages too.
            if {[xsearch $stanza result -ns urn:xmpp:mam:2 -get @queryid] ne "mtgcheck"} return
            foreach m [xsearch $stanza result -ns urn:xmpp:mam:2 forwarded -ns urn:xmpp:forward:0 message] {
                lappend ::test::mtg_int::arch [list [xsearch $m body -get body] \
                    [expr {[xsearch $m * -ns $ns -get tag] ne ""}]]
            }
        }} $NS]
        $acc iq request -type set -payload [j query -ns urn:xmpp:mam:2 -queryid mtgcheck {
            j x -ns jabber:x:data -type submit {
                j field -var FORM_TYPE -type hidden { j value -body urn:xmpp:mam:2 }
                j field -var with { j value -body $with }
                j field -var start { j value -body $start }
            }
            j set -ns http://jabber.org/protocol/rsm { j max -body 100 }
        }] -command [list apply {{args} { set ::test::mtg_int::done 1 }}]
        wait_var ::test::mtg_int::done 10000
        $acc bus unsubscribe mtgarch
        return $::test::mtg_int::arch
    }

    test mtproto-int-the-server-keeps-nothing-of-it \
        {a chat's texts both ways leave nothing in romeo's archive, with the chat's JID or with alice, and no <message> of it reaches his client: it went by iq only (the case of the direct mode's suite, parked to 1.4, on the gateway's path)} \
        {*}$common \
        -body {
            variable ROMEO
            variable NS
            set acc [tacky client $ROMEO]
            set start [clock format [expr {[clock seconds] - 2}] \
                -format %Y-%m-%dT%H:%M:%SZ -timezone :UTC]
            set ::test::mtg_int::inbound {}
            $acc bus subscribe mtgspy <Message> [list apply {{args} {
                set s [lindex $args end]
                if {[dict get $s tag] eq "message"} { lappend ::test::mtg_int::inbound $s }
            }}]
            lassign [ask { $acc mtproto start -jid [alice] -command %OK -onerror %ERR }] how chat
            if {$how ne "ok"} { error "start: $chat" }
            until { dict get [$acc mtproto state -chat $chat] state } ready
            $acc message send -chat $chat -body "not for the archive"
            set back [until { bodies $acc $chat } [list "not for the archive" "echo: not for the archive"]]
            $acc bus unsubscribe mtgspy
            set leaked 0
            foreach s $::test::mtg_int::inbound {
                if {[string match "*for the archive*" [xsearch $s body -get body]]
                        || [xsearch $s * -ns $NS -get tag] ne ""} {
                    incr leaked
                }
            }
            set ours {{not for the archive} {echo: not for the archive}}
            set of {{items ours} {llength [lmap x $items {
                lassign $x b ns
                if {$b ni $ours && !$ns} continue
                set x
            }]}}
            list [llength $back] [apply $of [archived $acc $chat $start] $ours] \
                [apply $of [archived $acc [alice] $start] $ours] $leaked
        } -result {2 0 0 0}

    componentDown
}
