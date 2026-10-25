# Matrix end-to-end encryption (urn:tacky:matrix-e2e:0, docs/protocol/
# matrix-e2e-0.md) against a real server: a gateway in the test itself
# serves on the rig's component listener as component.example.local
# (helpers.tcl: server_component), identity gateway/matrix, and stands in
# for a Matrix homeserver and its user @bob:matrix.org at once: it keeps the
# device keys and one-time keys romeo's device uploads, answers queries and
# claims, and bob's device is real crypto (tacky::olm with the protocol
# package, the code a device runs): he reads the room key romeo's device
# shares by Olm, decrypts the Megolm event, shares his own session back to
# romeo's device through the gateway's to-device queue and answers every
# text with "echo: " and the text. Everything crosses the server: iqs
# between the device's full JID and the gateway, room events as messages.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client
package require tacky::xmpp::component
package require tacky::olm
package require tacky::xmpp::matrix

namespace eval ::test::mx_int {

    variable NS urn:tacky:matrix-e2e:0
    variable HOST "example.local"
    variable TIMEOUT 15000
    variable ROMEO "romeo@example.local"
    variable ME "@romeo:example.local"
    variable BOB "@bob:matrix.org"
    variable C ""
    variable Events {}
    variable _n 0

    proc M {cmd args} { tailcall ::tacky::xmpp::matrix::$cmd {*}$args }
    proc onEvent {h ev} {
        variable Events
        lappend Events $ev
        set [namespace current]::tick 1
    }
    proc gw {} { return [dict get [server_component] domain] }
    proc bobJid {} { return bob%matrix.org@[gw] }
    proc attr {node name} {
        if {[dict exists $node attrs $name]} { return [dict get $node attrs $name] }
        return ""
    }
    proc child {node} { lindex [dict get $node children] 0 }

    # The gateway's tables, and bob's device.
    proc reset {} {
        variable G
        variable Bob
        catch {::tacky::olm account free [dict get $Bob acc]}
        set G [dict create devices {} otks {} device "" full "" room "" encrypted 0 seq 0 \
            texts {} sent {} evseq 0]
        set acc [::tacky::olm account new]
        ::tacky::olm account generate_one_time_keys $acc 3
        set otks [M one_time_keys_json $acc $::test::mx_int::BOB BOBDEVICEX]
        ::tacky::olm account mark_published $acc
        set Bob [dict create acc $acc keys [M device_keys $acc $::test::mx_int::BOB BOBDEVICEX] \
            otks [lmap k [M jkeys $otks] { M jget $otks $k }] olm "" in {} out "" key0 ""]
    }

    # The device's keys as the gateway holds them.
    proc deviceKeys {} {
        variable G
        dict get $G devices [dict get $G device]
    }

    proc onGet {h req} {
        variable NS
        variable G
        variable Bob
        set q [child $req]
        switch -- [dict get $q tag] {
            keys-query {
                tacky::xmpp::component reply $h $req [j keys-query -ns $NS {
                    foreach u [lmap c [dict get $q children] { attr $c id }] {
                        set dk [M jobj]
                        if {$u eq $::test::mx_int::BOB} {
                            set dk [M jput $dk BOBDEVICEX [dict get $Bob keys]]
                        } elseif {$u eq $::test::mx_int::ME} {
                            dict for {d t} [dict get $G devices] { set dk [M jput $dk $d $t] }
                        }
                        j user -id $u -stream_id 1 -fresh 1 -body [M jtext [M jobj device_keys $dk]]
                    }
                }]
            }
            keys-claim {
                tacky::xmpp::component reply $h $req [j keys-claim -ns $NS {
                    foreach k [dict get $q children] {
                        if {[attr $k user] ne $::test::mx_int::BOB || ![llength [dict get $Bob otks]]} {
                            j missing -user [attr $k user] -device [attr $k device]
                            continue
                        }
                        set ko [lindex [dict get $Bob otks] 0]
                        dict set Bob otks [lrange [dict get $Bob otks] 1 end]
                        j key -user $::test::mx_int::BOB -device BOBDEVICEX -algorithm signed_curve25519 \
                            -id signed_curve25519:x -fallback 0 -body [M jtext $ko]
                    }
                }]
            }
            room-info {
                if {[dict get $G room] eq ""} { tacky::xmpp::component fail item-not-found }
                tacky::xmpp::component reply $h $req [roomInfo]
            }
            event-id {
                set id [attr $q id]
                if {![dict exists $G sent $id]} { tacky::xmpp::component fail item-not-found }
                tacky::xmpp::component reply $h $req [j event-id -ns $NS -event [dict get $G sent $id] \
                    -room [dict get $G room]]
            }
            default { tacky::xmpp::component fail feature-not-implemented }
        }
    }

    proc roomInfo {} {
        variable NS
        variable G
        j room-info -ns $NS -id [dict get $G room] -version 9 -direct 1 -power 100 \
            -encryption m.megolm.v1.aes-sha2 -rotation_period_ms 604800000 -rotation_period_msgs 100 {
            j member -id $::test::mx_int::ME -membership join
            j member -id $::test::mx_int::BOB -membership join
        }
    }

    proc onSet {h req} {
        variable NS
        variable G
        variable Bob
        set q [child $req]
        switch -- [dict get $q tag] {
            device {
                dict set G device [attr $q id]
                dict set G full [attr $req from]
                tacky::xmpp::component reply $h $req [j device -ns $NS -id [attr $q id] \
                    -user $::test::mx_int::ME -stream_id 1]
            }
            keys-upload {
                set dev [dict get $G device]
                foreach c [dict get $q children] {
                    set obj [M jparse [dict get $c body]]
                    switch -- [dict get $c tag] {
                        device-keys {
                            if {[catch {M check_device_keys $obj $::test::mx_int::ME $dev}]} {
                                tacky::xmpp::component fail not-acceptable -app [j bad-signature -ns $NS]
                            }
                            dict set G devices $dev $obj
                        }
                        one-time-keys {
                            foreach k [M jkeys $obj] { dict lappend G otks [M jget $obj $k] }
                        }
                    }
                }
                tacky::xmpp::component reply $h $req [j keys-upload -ns $NS {
                    j count -algorithm signed_curve25519 -body [llength [dict get $G otks]]
                }]
            }
            signing-keys {
                tacky::xmpp::component reply $h $req
            }
            to-device {
                tacky::xmpp::component reply $h $req
                foreach u [dict get $q children] {
                    if {[attr $u id] ne $::test::mx_int::BOB} continue
                    foreach d [dict get $u children] {
                        bobToDevice [attr $q type] [M jparse [dict get $d body]]
                    }
                }
            }
            encryption {
                if {[dict get $G room] eq ""} { dict set G room "!dm[clock clicks]:matrix.org" }
                tacky::xmpp::component reply $h $req [roomInfo]
            }
            redact {
                tacky::xmpp::component reply $h $req [j sent -ns $NS -event "\$red1"]
            }
            resume {
                tacky::xmpp::component reply $h $req [j resume -ns $NS -device [dict get $G device] \
                    -queued 0 -count [llength [dict get $G otks]]]
            }
            default { tacky::xmpp::component fail feature-not-implemented }
        }
    }

    # Bob's device reads an Olm message of romeo's device.
    proc bobToDevice {type content} {
        variable Bob
        if {$type ne "m.room.encrypted"} return
        set me [::tacky::olm account identity [dict get $Bob acc]]
        set b [M olm_body $content [dict get $me curve25519]]
        set r [::tacky::olm session inbound [dict get $Bob acc] [dict get $b sender_key] [dict get $b body]]
        dict set Bob olm [dict get $r session]
        set dk [deviceKeys]
        set dev [M jval $dk device_id]
        set p [M olm_check [encoding convertfrom utf-8 [dict get $r plaintext]] $::test::mx_int::ME \
            [M jval $dk keys ed25519:$dev] $::test::mx_int::BOB [dict get $me ed25519]]
        if {[M jval $p type] eq "m.room_key"} {
            set c [M jget $p content]
            dict set Bob in [M jval $c session_id] [::tacky::olm inbound new [M jval $c session_key]]
        }
    }

    # Romeo's room events: bob reads them and answers each text with an echo.
    proc onMessage {h node} {
        variable NS
        variable G
        set ev ""
        foreach c [dict get $node children] {
            if {[dict get $c tag] eq "event"} { set ev $c }
        }
        if {$ev eq "" || [attr $ev type] ne "m.room.encrypted"} return
        dict incr G evseq
        set evid "\$e[dict get $G evseq]"
        dict set G sent [attr $node id] $evid
        tacky::xmpp::component send $h [j message -to [attr $node from] {
            j sent -ns $NS -id [attr $node id] -event $evid -room [dict get $G room]
            j no-store -ns urn:xmpp:hints
        }]
        after idle [list [namespace current]::bobReads [M jparse [dict get $ev body]]]
    }

    proc bobReads {content} {
        variable Bob
        variable G
        set sid [M jval $content session_id]
        if {![dict exists $Bob in $sid]} return
        set r [::tacky::olm inbound decrypt [dict get $Bob in $sid] [M jval $content ciphertext]]
        set p [M megolm_check [encoding convertfrom utf-8 [dict get $r plaintext]] [dict get $G room]]
        set text [M jval $p content body]
        dict lappend G texts $text
        bobSays "echo: $text"
    }

    # Bob writes to romeo: his session's key shared to romeo's device first.
    proc bobSays {text} {
        variable Bob
        variable G
        variable C
        variable NS
        if {[dict get $Bob out] eq ""} {
            set g [::tacky::olm group new]
            dict set Bob out $g
            dict set Bob key0 [::tacky::olm group session_key $g]
            set dk [deviceKeys]
            set dev [M jval $dk device_id]
            set curve [M jval $dk keys curve25519:$dev]
            set otk [M jval [lindex [dict get $G otks] 0] key]
            dict set G otks [lrange [dict get $G otks] 1 end]
            set s [::tacky::olm session outbound [dict get $Bob acc] $curve $otk]
            set me [::tacky::olm account identity [dict get $Bob acc]]
            set plain [M olm_wrap $::test::mx_int::BOB [dict get $me ed25519] $::test::mx_int::ME \
                [M jval $dk keys ed25519:$dev] m.room_key \
                [M room_key [dict get $G room] [::tacky::olm group id $g] [dict get $Bob key0]]]
            set enc [::tacky::olm session encrypt $s [encoding convertto utf-8 $plain]]
            set content [M olm_event [dict get $me curve25519] $curve [dict get $enc type] [dict get $enc body]]
            dict incr G seq
            tacky::xmpp::component request $C [j iq -type set -to [dict get $G full] {
                j to-device -ns $NS -seq [dict get $G seq] -type m.room.encrypted \
                    -sender $::test::mx_int::BOB -message_id m[dict get $G seq] -body [M jtext $content]
            }] -command [list apply {{args} { lappend ::test::mx_int::IqAnswers $args }}]
        }
        set g [dict get $Bob out]
        set ct [::tacky::olm group encrypt $g [encoding convertto utf-8 [M megolm_wrap [dict get $G room] \
            m.room.message [M jobj msgtype [M jstr m.text] body [M jstr $text]]]]]
        set me [::tacky::olm account identity [dict get $Bob acc]]
        set ev [M megolm_event [dict get $me curve25519] BOBDEVICEX [::tacky::olm group id $g] $ct]
        dict incr G evseq
        set evid "\$b[dict get $G evseq]"
        dict set G bobEvents $text $evid
        tacky::xmpp::component send $C [j message -type chat -to $::test::mx_int::ROMEO -from [bobJid] -id x$evid {
            j body -body "Encrypted message (Matrix)"
            j encryption -ns urn:xmpp:eme:0 -namespace $NS -name Matrix
            j event -ns $NS -type m.room.encrypted -id $evid -room [dict get $G room] \
                -sender $::test::mx_int::BOB -body [M jtext $ev]
            j store -ns urn:xmpp:hints
        }]
    }

    proc onPresence {h node} {
        set u [lindex [split [attr $node from] /] 0]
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
                -name Matrix -backoff {500} -command [namespace current]::onEvent]
            tacky::xmpp::component disco $C identity gateway matrix -name Matrix
            tacky::xmpp::component disco $C feature $NS
            tacky::xmpp::component handle $C iq get $NS [namespace current]::onGet
            tacky::xmpp::component handle $C iq set $NS [namespace current]::onSet
            tacky::xmpp::component handle $C message [namespace current]::onMessage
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

    proc bringUp {} {
        variable HOST
        variable ROMEO
        reset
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
        # The gateway is asked once its subscription is in: as at a
        # reconnect, the module walks the roster's transports.
        $acc matrix Disco [gw]
        if {[until { $acc matrix IsMatrix [bobJid] } 1] ne 1} { error "the gateway is not seen as Matrix" }
        if {[until { expr {[dict get [$acc matrix own_keys] device_id] ne ""} } 1] ne 1} {
            error "the device never registered"
        }
    }

    proc cleanup {} { catch {tacky destroy} }

    proc rows {acc chat} {
        lmap r [$acc message messagestore rows $chat] {
            if {[dict get $r kind] ne "message" || [dict get $r notice] ne ""} continue
            set r
        }
    }
    proc bodies {acc chat} { lmap r [rows $acc $chat] { dict get $r body } }
    proc rowOf {acc evid} {
        foreach x [rows $acc [bobJid]] { if {[dict get $x origin_id] eq $evid} { return $x } }
        return ""
    }
    proc retractedOf {acc evid} {
        set x [rowOf $acc $evid]
        expr {$x eq "" ? "" : [dict get $x retracted]}
    }

    set common {
        -constraints withServer
        -setup { ::test::mx_int::bringUp }
        -cleanup { ::test::mx_int::cleanup }
    }

    test matrix-int-the-device-registers-and-uploads \
        {romeo's device registers with the gateway on the rig and uploads its self-signed device keys and 50 one-time keys} \
        {*}$common \
        -body {
            variable G
            variable ROMEO
            set acc [tacky client $ROMEO]
            until { llength [dict get $G otks] } 50
            set dev [dict get $G device]
            list [regexp {^[A-Z]{10}$} $dev] [string match romeo@example.local/* [dict get $G full]] \
                [dict exists [M check_device_keys [deviceKeys] $::test::mx_int::ME $dev] ed25519] \
                [llength [dict get $G otks]] [expr {[dict get [$acc matrix own_keys] device_id] eq $dev}]
        } -result {1 1 1 50 1}

    test matrix-int-an-encrypted-dm-both-ways \
        {romeo writes to bob: the DM is created encrypted, the room key reaches bob's device by Olm through the gateway, he reads the Megolm event and answers; his echo, keyed through the gateway's to-device queue, is a matrix row on romeo's device} \
        {*}$common \
        -body {
            variable G
            variable ROMEO
            set acc [tacky client $ROMEO]
            $acc message send -chat [bobJid] -body "wherefore art thou"
            set back [until { bodies $acc [bobJid] } [list "wherefore art thou" "echo: wherefore art thou"]]
            set echo [lindex [rows $acc [bobJid]] end]
            list [dict get $G texts] $back [dict get $echo encryption] \
                [expr {[dict get $echo sender_fp] eq [dict get [::tacky::olm account identity [dict get $::test::mx_int::Bob acc]] ed25519]}] \
                [dict get [lindex [rows $acc [bobJid]] 0] server_status] \
                [dict get [$acc matrix state -jid [bobJid]] encrypted]
        } -result {{{wherefore art thou}} {{wherefore art thou} {echo: wherefore art thou}} matrix 1 {} 1}

    test matrix-int-a-redaction-retracts-with-history \
        {bob redacts his echo: romeo's row is retracted with its text kept as a revision, no row gone} \
        {*}$common \
        -body {
            variable G
            variable ROMEO
            variable C
            variable NS
            set acc [tacky client $ROMEO]
            $acc message send -chat [bobJid] -body "but soft"
            until { expr {"echo: but soft" in [bodies $acc [bobJid]]} } 1
            set n [llength [rows $acc [bobJid]]]
            set evid [dict get $G bobEvents "echo: but soft"]
            tacky::xmpp::component send $C [j message -type chat -to $ROMEO -from [bobJid] -id red1 {
                j event -ns $NS -type m.room.redaction -id {$red9} -room [dict get $G room] \
                    -sender $::test::mx_int::BOB -redacts $evid -body "{}"
            }]
            set got [until { retractedOf $acc $evid } 1]
            set row [rowOf $acc $evid]
            list $got [expr {[llength [rows $acc [bobJid]]] == $n}] \
                [lindex [lmap v [$acc message revisions -chat [bobJid] -timestamp [dict get $row timestamp]] { dict get $v body }] 0]
        } -result {1 1 {echo: but soft}}

    componentDown
}
