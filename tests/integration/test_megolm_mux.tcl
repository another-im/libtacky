# megolm/0 in a MUX room (docs/protocol/megolm-0.md §5.2; mux-0 §6.1, §6.2):
# a MUX service of mux's feat/megolm-0 on the rig's component port, mga's
# room (open), mgb a member by mux join, and legacy peers: mgc as a plain
# XEP-0045 client (a raw session: no Megolm, no OMEMO) and the OMEMO bot
# (tests/servers/omemo-bot, OMEMO 2) by MUC joins.
#
#   megolm-mux-channel        §5.2 a text channel made with requires megolm/0
#                             is Megolm: its item says so, mga's text is a
#                             groupchat Megolm event mgb reads
#   megolm-mux-refuses-plain  §5.2 the service refuses a body without the
#                             Megolm event there: not-acceptable +
#                             <not-encrypted/>
#   megolm-mux-refuses-omemo  §5.2 and one carrying an OMEMO <encrypted/>
#   megolm-mux-omemo-refuses-megolm  §5.2 an OMEMO channel refuses a Megolm event
#   megolm-mux-legacy-fallback §5.2 the legacy client in the Megolm channel sees
#                             the fallback body and the XEP-0380 hint, not the text
#   megolm-mux-legacy-lobby   §5.2 the lobby stays the legacy client's: its plain
#                             text there reaches mga, and mga's reaches it
#   megolm-mux-legacy-omemo   §5.2 in an OMEMO channel our device speaks OMEMO to
#                             the OMEMO bot, which reads it and answers encrypted
#   megolm-mux-no-to-device   mux-0 §6.2 item 4: a <to-device/> to a channel is refused
#   megolm-mux-sas-declined   §8.1 mgb, who met mga in the Megolm channel only,
#                             asks to verify mga (no device named: the one
#                             here); mga declines: mgb's verification leaves
#                             its wait, cancelled m.user (since 1.3.1)
#
# Needs MUX_E2E=1 (tests/servers/with_mux.sh, MUX_SRC a checkout of mux's
# feat/megolm-0) and MUX_MEGOLM=1, which says the service has the channel mode.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::testhelpers::megolm
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::megolm_mux {
    variable A mga@example.local
    variable B mgb@example.local
    variable C mgc@example.local
    variable Raw ""
    variable BOT [expr {[info exists ::env(OMEMO_BOT_V2_JID)] ? $::env(OMEMO_BOT_V2_JID) : ""}]

    testConstraint muxMegolm [expr {[info exists ::env(MUX_E2E)] && $::env(MUX_E2E) eq "1"
        && [info exists ::env(MUX_MEGOLM)] && $::env(MUX_MEGOLM) eq "1"
        && [info exists ::env(XMPP_COMPONENT_DOMAIN)]}]
    testConstraint botV2 [expr {$BOT ne ""}]

    # DEVICE 1: each account's Megolm device published first (the device's
    # cases); 0 for the service's cases, which need none.
    proc up {{device 1}} {
        variable A
        variable B
        foreach acc [list $A $B] { ::mg::purge $acc }
        server_tacky
        foreach acc [list $A $B] {
            if {$device} {
                ::mg::account $acc
            } else {
                set u [jid username $acc]
                tacky account add -acc $acc -password ${u}pass -domain [jid domain $acc] -username $u
                tacky account enable -acc $acc
                catch {[::mg::c $acc] conn console_backlog 600}
                wait_events [list [list message <CatchupDone> -acc $acc -jid ""]] 30000
            }
        }
        foreach acc [list $A $B] { ::mg::waitUntil {[tacky omemo device_id -acc $acc] ne ""} }
    }
    proc down {} {
        variable Raw
        if {$Raw ne ""} { ::mg::rawClose $Raw }
        set Raw ""
        ::mg::down
    }

    proc joined {acc jid} { expr {![catch {tacky muc is_joined -acc $acc -jid $jid} j] && $j} }

    # mga's fresh open room with a Megolm text channel beside the template's
    # OMEMO one; mgb joined natively, both in the lobby and both channels
    # (bookmarks with autojoin). {room megolm omemo}. OWNER and MEMBER the
    # other way round make it mgb's (the service lets one user make ten
    # rooms in a month, and mga makes ten in this suite).
    proc roomUp {{owner ""} {member ""}} {
        if {$owner eq ""} { set owner $::test::megolm_mux::A }
        if {$member eq ""} { set member $::test::megolm_mux::B }
        set A $owner
        set B $member
        set svc $::env(XMPP_COMPONENT_DOMAIN)
        set r [::mg::call [::mg::c $A] mux create -service $svc -name "MG [clock milliseconds]" \
            -template team -join_model open]
        if {[lindex $r 0] ne "ok"} { error "create: $r" }
        set made [lindex $r 1]
        set room [dict get $made room]
        set omemo ""
        foreach ch [dict get $made channels] {
            if {[dict get $ch jid] ne $room && [dict get $ch kind] eq "text"} { set omemo [dict get $ch jid]; break }
        }
        set m [::mg::call [::mg::c $A] mux create_channel -room $room -slug mg[incr ::mg::Seq] \
            -name Megolm -kind text -requires [list $::mg::NS]]
        if {[lindex $m 0] ne "ok"} { error "create_channel: $m" }
        set mg [dict get [lindex [dict get [lindex $m 1] channels] 0] jid]
        set j [::mg::call [::mg::c $B] mux join -room $room -nick [jid username $B]]
        if {[lindex $j 0] ne "ok"} { error "mgb's join: $j" }
        foreach acc [list $A $B] {
            foreach x [list $room $omemo $mg] { tacky bookmarks item -acc $acc -jid $x -autojoin 1 }
        }
        foreach acc [list $A $B] {
            foreach x [list $room $omemo] { ::mg::waitUntil {[joined $acc $x]} }
            # The Megolm channel's MUC face (mux-0 §6.2 item 3): joined as
            # the OMEMO one is; a device case fails later when it is not.
            catch {::mg::waitUntil {[joined $acc $mg]} 15000}
        }
        ::mg::settle 2000
        return [list $room $mg $omemo]
    }

    # mgc as a plain XEP-0045 client: a raw session joining JIDS by MUC
    # presence (the lobby first: an open room's MUC join is a membership).
    proc legacy {args} {
        variable Raw
        variable C
        set Raw [::mg::raw $C legacy-[clock microseconds]]
        $Raw write [j presence]
        foreach x $args {
            $Raw write [j presence -to $x/mgc { j x -ns http://jabber.org/protocol/muc { j history -maxstanzas 0 } }]
            ::mg::waitUntil "\[llength \[::test::megolm_mux::rawFrom presence $x/mgc\]\] > 0" 15000
        }
        return $Raw
    }
    # What the raw session got of TAG from FROM (a full or a bare JID).
    proc rawFrom {tag from} {
        variable Raw
        lmap s $::mg::RawIn($Raw) {
            if {[dict get $s tag] ne $tag} continue
            set f [::mg::attr $s from]
            if {$f ne $from && [jid bare $f] ne $from} continue
            set s
        }
    }
    # The raw session's groupchat to CHAN with CHILDREN (a script of j
    # calls); the service's error answer to it, "" when none came.
    proc rawSay {chan script} {
        variable Raw
        set id rs[incr ::mg::Seq]
        $Raw write [j message -type groupchat -to $chan -id $id $script]
        ::mg::settle 2500
        foreach s [rawFrom message $chan] {
            if {[::mg::attr $s id] eq $id && [::mg::attr $s type] eq "error"} { return [errorParts $s] }
        }
        return ""
    }
    # The raw session's groupchats from CHAN carrying a Megolm event.
    proc rawEvents {chan} {
        lmap s [rawFrom message $chan] {
            if {![llength [xsearch $s event -ns $::mg::NS]]} continue
            set s
        }
    }
    # ACC's row of CHAN that is the bot's echo of T ("[bot rx=... got=...] T").
    proc echoRow {acc chan t} {
        foreach r [::mg::rows $acc $chan?join] {
            set b [dict get $r body]
            if {[string index $b 0] eq "\[" && [string match "* $t" $b]} { return $r }
        }
        return ""
    }
    proc errorParts {s} {
        set e [lindex [xsearch $s error] 0]
        lmap x [dict get $e children] { if {[dict get $x tag] eq "text"} continue; dict get $x tag }
    }

    set common {
        -constraints {withServer megolm muxMegolm}
        -setup { ::test::megolm_mux::up }
        -cleanup { ::test::megolm_mux::down }
    }
    # The service's own rules: no Megolm device needed on our side.
    set service {
        -constraints {withServer muxMegolm}
        -setup { ::test::megolm_mux::up 0 }
        -cleanup { ::test::megolm_mux::down }
    }

    test megolm-mux-channel-item {§5.2: a channel made with requires megolm/0 lists the requirement in its item (MuxChannel requires)} \
        {*}$service -body {
            variable A
            lassign [roomUp] room mg omemo
            set chans [lindex [::mg::call [::mg::c $A] mux channels -room $room] 1]
            set ch [lindex [lmap c $chans { if {[dict get $c jid] eq $mg} { set c } else continue }] 0]
            list [expr {$::mg::NS in [dict getdef $ch requires {}]}] [dict get $ch kind]
        } -result {1 text}

    test megolm-mux-channel-rotation-periods {§5.2, since 1.3.0-rc11: create_channel's -rotation_period_ms and -rotation_period_msgs reach the service (mux-0's megolm-rotation-period-ms and -msgs) and come back in the channel's item (MuxChannel); out of the service's bounds the creation is refused; update_channel's change is refused in the service's words (chosen when a channel is made)} \
        {*}$service -body {
            variable A
            set svc $::env(XMPP_COMPONENT_DOMAIN)
            set r [::mg::call [::mg::c $A] mux create -service $svc -name "MR [clock milliseconds]" -join_model open]
            if {[lindex $r 0] ne "ok"} { error "create: $r" }
            set room [dict get [lindex $r 1] room]
            set m [::mg::call [::mg::c $A] mux create_channel -room $room -slug mr[incr ::mg::Seq] \
                -kind text -requires [list $::mg::NS] -rotation_period_ms 3600000 -rotation_period_msgs 25]
            if {[lindex $m 0] ne "ok"} { error "create_channel: $m" }
            set mg [dict get [lindex [dict get [lindex $m 1] channels] 0] jid]
            set chans [lindex [::mg::call [::mg::c $A] mux channels -room $room] 1]
            set ch [lindex [lmap c $chans { if {[dict get $c jid] eq $mg} { set c } else continue }] 0]
            set bad [::mg::call [::mg::c $A] mux create_channel -room $room -slug mr[incr ::mg::Seq] \
                -kind text -requires [list $::mg::NS] -rotation_period_ms 5]
            set upd [::mg::call [::mg::c $A] mux update_channel -jid $mg -rotation_period_msgs 5]
            list [dict getdef $ch rotation_period_ms ""] [dict getdef $ch rotation_period_msgs ""] \
                [lindex $bad 0] [string match *megolm-rotation-period-ms* [lindex $bad 1]] \
                [lindex $upd 0] [lindex $upd 1]
        } -result {3600000 25 error 1 error {The rotation periods are chosen when a channel is made}}

    test megolm-mux-channel {§5.2: a channel made with requires megolm/0 is a Megolm channel: its item requires the namespace, mga's text is a groupchat Megolm event mgb reads} \
        {*}$common -body {
            variable A
            variable B
            lassign [roomUp] room mg omemo
            set t [::mg::say "in the megolm channel"]
            tacky message send -acc $A -chat $mg?join -body $t
            set row [::mg::waitRow $B $mg?join $t]
            set ev [lindex [::mg::eventsOut $A $mg] end]
            set chans [lindex [::mg::call [::mg::c $A] mux channels -room $room] 1]
            set req [lmap c $chans { if {[dict get $c jid] eq $mg} { dict getdef $c requires {} } else continue }]
            list [dict get $row encryption] [dict get $ev type] [dict get $ev evtype] \
                [expr {[string first $t [dict get $ev xml]] < 0}] [expr {$::mg::NS in [lindex $req 0]}]
        } -result {matrix groupchat m.room.encrypted 1 1}

    test megolm-mux-refuses-plain {§5.2: a plain body in the Megolm channel is refused not-acceptable with <not-encrypted/>} \
        {*}$service -body {
            lassign [roomUp] room mg omemo
            legacy $room $mg
            rawSay $mg { j body -body "in the clear" }
        } -result {not-acceptable not-encrypted}

    test megolm-mux-refuses-omemo {§5.2: an OMEMO <encrypted/> in the Megolm channel is refused too} \
        {*}$service -body {
            lassign [roomUp] room mg omemo
            legacy $room $mg
            rawSay $mg {
                j encrypted -ns urn:xmpp:omemo:2 { j header -sid 1 { j keys -jid mga@example.local { j key -rid 2 -body AAAA } } ; j payload -body AAAA }
                j body -body "OMEMO fallback"
            }
        } -result {not-acceptable not-encrypted}

    test megolm-mux-omemo-refuses-megolm {§5.2: an OMEMO channel refuses a Megolm event (one channel, one mode)} \
        {*}$service -body {
            lassign [roomUp] room mg omemo
            legacy $room $omemo
            lindex [rawSay $omemo {
                j body -body "Encrypted message"
                j event -ns $::mg::NS -type m.room.encrypted -body "{}"
            }] 0
        } -result not-acceptable

    test megolm-mux-legacy-fallback {§5.2: the legacy client in the Megolm channel gets mga's event as its fallback body with the EME hint naming megolm/0, never the text} \
        {*}$common -body {
            variable A
            lassign [roomUp] room mg omemo
            legacy $room $mg
            set t [::mg::say "not for plain eyes"]
            tacky message send -acc $A -chat $mg?join -body $t
            ::mg::waitUntil {[llength [rawEvents $mg]] > 0} 20000
            set s [lindex [rawEvents $mg] end]
            set eme [lindex [xsearch $s encryption -ns urn:xmpp:eme:0] 0]
            set body [xsearch $s body -get body]
            list [expr {$body ne "" && [string first $t $body] < 0}] [::mg::attr $eme namespace]
        } -result [list 1 $::mg::NS]

    test megolm-mux-legacy-lobby {§5.2: the lobby stays the legacy client's: its plain text reaches mga, and mga's plain text reaches it} \
        {*}$service -body {
            variable A
            lassign [roomUp] room mg omemo
            legacy $room
            set t [::mg::say "hello from an old client"]
            rawSay $room [list j body -body $t]
            set row [::mg::waitRow $A $room?join $t]
            set t2 [::mg::say "hello old friend"]
            tacky message send -acc $A -chat $room?join -body $t2
            ::mg::waitUntil "\[lsearch -exact \[lmap s \[::test::megolm_mux::rawFrom message $room\] { xsearch \$s body -get body }\] [list $t2]\] >= 0" 15000
            list [dict get $row encryption] [tacky omemo is_enabled -acc $A -jid $room]
        } -result {{} 0}

    test megolm-mux-legacy-omemo {§5.2: in the OMEMO channel mga's device speaks OMEMO to the OMEMO bot (a legacy OMEMO client by MUC joins): the bot reads it and its encrypted echo is mga's OMEMO row} \
        -constraints {withServer megolm muxMegolm botV2} -setup { ::test::megolm_mux::up } -cleanup { ::test::megolm_mux::down } -body {
            variable A
            variable BOT
            lassign [roomUp] room mg omemo
            # The bot joins the lobby (a membership, the room open) and the channel.
            foreach x [list $room $omemo] {
                tacky message send -acc $A -chat $BOT -body "JOIN:$x"
                ::mg::waitUntil "\[::mg::rowWith $A $BOT [list JOINED:$x]\] ne {}" 30000
            }
            ::mg::waitUntil "\[lsearch -exact \[lmap m \[dict get \[tacky omemo room_status -acc $A -jid $omemo\] members\] { dict get \$m jid }\] [list $BOT]\] >= 0" 30000
            ::mg::settle 2000
            set t [::mg::say "omemo for the bot"]
            tacky message send -acc $A -chat $omemo?join -body $t
            ::mg::waitUntil {[echoRow $A $omemo $t] ne ""} 30000
            set echo [echoRow $A $omemo $t]
            list [dict get $echo encryption] [llength [::mg::eventsOut $A $omemo]]
        } -result {omemo 0}

    test megolm-mux-sas-declined {§8.1 in a MUX room: mgb, who knows mga from the Megolm channel alone, verifies mga (verify_user with no device: the one here, to-device); mga sees the request and declines (sas_cancel): mgb's verification is cancelled m.user, told by <Sas>} \
        {*}$common -body {
            variable A
            variable B
            # mgb's room: mga's ten are the suite's other cases'.
            lassign [roomUp $B $A] room mg omemo
            variable SasSeen {}
            set tags {}
            foreach acc [list $A $B] {
                lappend tags [tacky listen matrix <Sas> -acc $acc \
                    [list apply {{acc ev} { lappend ::test::megolm_mux::SasSeen [list $acc [dict get $ev -txn] [dict get $ev -stage] [dict get $ev -reason]] }} $acc]]
            }
            try {
                set t [::mg::say "in the channel"]
                tacky message send -acc $A -chat $mg?join -body $t
                ::mg::waitRow $B $mg?join $t
                set r [::mg::call [::mg::c $B] matrix verify_user -mxid [::mg::userId $A]]
                if {[lindex $r 0] ne "ok"} { error "verify_user: $r" }
                set txn [dict get [lindex $r 1] txn]
                ::mg::waitUntil {[list $A $txn requested {}] in $::test::megolm_mux::SasSeen} 15000
                ::mg::call [::mg::c $A] matrix sas_cancel -txn $txn
                ::mg::waitUntil {[list $B $txn cancelled m.user] in $::test::megolm_mux::SasSeen} 15000
                list [expr {[dict get [lindex $r 1] device] eq [::mg::ownDevice $A]}] \
                    [lindex [lmap x $SasSeen { if {[lindex $x 0] eq $B} { lrange $x 2 3 } else continue }] end]
            } finally {
                foreach tg $tags { tacky unlisten $tg }
            }
        } -result {1 {cancelled m.user}}

    test megolm-mux-no-to-device {mux-0 §6.2 item 4: a <to-device/> sent to a channel is refused} \
        {*}$service -body {
            lassign [roomUp] room mg omemo
            legacy $room $mg
            lindex [rawSay $mg {
                j to-device -ns $::mg::NS -type m.room.encrypted -txn x1 { j device -id AAAAAAAAAAAAAAAA -body "{}" }
            }] 0
        } -result not-acceptable
}

namespace delete ::test::megolm_mux
cleanupTests
