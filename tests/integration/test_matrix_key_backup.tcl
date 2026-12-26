# Matrix key backup (docs/protocol/matrix-e2e-0.md, "Key backup"; megolm-0 §10
# keeps <backup/> as a gateway feature under its namespace) against a
# real server: a gateway in the test serves on the rig's component listener
# (helpers.tcl: server_component, identity gateway/matrix) as the
# test_matrix_gateway.tcl one does, standing in for the homeserver, its
# /room_keys store and its user @bob:matrix.org, whose device is real
# crypto (tacky::olm and the protocol package). Romeo's device, the first
# of the account, cross-signs itself, makes the backup and puts bob's
# session up through the server; a second installation, a new device with
# a store of its own and no secrets, opens a message under that session
# only once the user types the recovery key. A gateway without the feature
# is no backup and changes nothing else. A new installation whose account's
# only cross-signed device is gone says cross-signing is unavailable after
# a wait, makes nothing unasked, and after the user's reset and
# backup_enable has a new identity and a new backup.
# protocols: olm
# Runs on every rig: a Matrix gateway (an XEP-0114 component) needs only the
# server's component listener, which each of them has.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client
package require tacky::xmpp::component
package require tacky::olm
package require tacky::xmpp::matrix
package require tacky::testhelpers::megolm

namespace eval ::test::mxb_int {

    variable NS https://ns.another.im/megolm/0
    variable HOST "example.local"
    variable TIMEOUT 60000
    variable ROMEO "romeo@example.local"
    variable ME "@romeo:example.local"
    variable BOB "@bob:matrix.org"
    variable C ""
    variable Events {}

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

    # The gateway's tables (G), its /room_keys store (B) and bob's device.
    proc reset {} {
        variable Installs 0
        variable G
        variable B
        variable Bob
        catch {::tacky::olm account free [dict get $Bob acc]}
        # From the clock: a fresh store reads the case before in the archive,
        # and a <to-device/> or an event of an id it has read is a repeat
        # (MongooseIM, which had the last case's answer archived by then).
        set from [clock milliseconds]
        set G [dict create device "" keys "" fallback "" seq $from evseq $from \
            room "!dm[clock clicks]:matrix.org"]
        set B [dict create on 1 versions {} cur "" keys {} seq 0 etag 0]
        set acc [::tacky::olm account new]
        ::tacky::olm account generate_one_time_keys $acc 3
        ::tacky::olm account mark_published $acc
        set Bob [dict create acc $acc keys [M device_keys $acc $::test::mxb_int::BOB BOBDEVICEX] out ""]
    }

    # ---- the gateway -------------------------------------------------------------

    proc onGet {h req} {
        variable NS
        variable G
        variable Bob
        set q [child $req]
        switch -- [dict get $q tag] {
            room-info {
                tacky::xmpp::component reply $h $req [roomInfo]
            }
            backup { backup $h $req $q get }
            default { tacky::xmpp::component fail feature-not-implemented }
        }
    }

    proc roomInfo {} {
        variable NS
        variable G
        j room-info -ns $NS -id [dict get $G room] -version 9 -direct 1 -power 100 \
            -encryption m.megolm.v1.aes-sha2 -rotation_period_ms 604800000 -rotation_period_msgs 100 {
            j member -id $::test::mxb_int::ME -membership join
            j member -id $::test::mxb_int::BOB -membership join
        }
    }

    proc onSet {h req} {
        variable NS
        variable G
        set q [child $req]
        switch -- [dict get $q tag] {
            encryption - redact {
                if {[dict get $q tag] eq "encryption"} {
                    tacky::xmpp::component reply $h $req [roomInfo]
                } else {
                    tacky::xmpp::component reply $h $req
                }
            }
            backup { backup $h $req $q set }
            default { tacky::xmpp::component fail feature-not-implemented }
        }
    }

    # Romeo's device DEV as the gateway reads it from his PEP node (§2, a
    # homeserver's /keys/query): 1 once its item is there.
    proc readRomeo {dev} {
        variable G
        variable C
        variable NS
        variable ROMEO
        set ::test::mxb_int::_items ""
        tacky::xmpp::component request $C [j iq -type get -to $ROMEO {
            j pubsub -ns http://jabber.org/protocol/pubsub { j items -node $NS }
        }] -command [list apply {{r} { set ::test::mxb_int::_items $r }}]
        set end [expr {[clock milliseconds] + 10000}]
        while {$::test::mxb_int::_items eq "" && [clock milliseconds] < $end} {
            set tid [after 50 [list set [namespace current]::tick 0]]
            vwait [namespace current]::tick
            after cancel $tid
        }
        set r $::test::mxb_int::_items
        if {$r eq "" || ![dict get $r ok]} { return 0 }
        foreach ps [xsearch [dict get $r node] pubsub] {
            foreach its [xsearch $ps items] {
                foreach it [xsearch $its item] {
                    if {[attr $it id] ne $dev} continue
                    foreach c [dict get [child $it] children] {
                        switch -- [dict get $c tag] {
                            keys { dict set G keys [M jparse [dict get $c body]] }
                            fallback { dict set G fallback [M jparse [dict get $c body]] }
                        }
                    }
                    dict set G device $dev
                    return 1
                }
            }
        }
        return 0
    }
    # Bob's node at his JID on the gateway (§10).
    proc onPubsub {h req} {
        variable NS
        variable Bob
        if {[attr $req to] ne [bobJid]} { tacky::xmpp::component fail item-not-found }
        tacky::xmpp::component reply $h $req [j pubsub -ns http://jabber.org/protocol/pubsub {
            j items -node $NS {
                j item -id BOBDEVICEX {
                    j device -ns $NS -id BOBDEVICEX { j keys -body [M jtext [dict get $Bob keys]] }
                }
            }
        }]
    }

    # <backup/>: the homeserver's /room_keys.
    proc backup {h req q type} {
        variable NS
        variable B
        if {![dict get $B on]} { tacky::xmpp::component fail feature-not-implemented }
        set op [child $q]
        switch -- $type/[dict get $op tag] {
            get/version {
                set cur [dict get $B cur]
                if {$cur eq ""} { tacky::xmpp::component fail item-not-found }
                set v [dict get $B versions $cur]
                tacky::xmpp::component reply $h $req [j backup -ns $NS {
                    j version -id $cur -algorithm [dict get $v algorithm] -count [count] \
                        -etag [dict get $B etag] -body [M jtext [dict get $v auth]]
                }]
            }
            set/version {
                # The new version's id (dict incr answers the whole dict).
                dict incr B seq
                set id [dict get $B seq]
                dict set B versions $id [dict create algorithm [attr $op algorithm] auth [M jparse [dict get $op body]]]
                dict set B cur $id
                tacky::xmpp::component reply $h $req [j backup -ns $NS { j version -id $id }]
            }
            set/keys {
                if {[attr $op version] ne [dict get $B cur]} {
                    tacky::xmpp::component fail conflict -app [j wrong-version -ns $NS -current [dict get $B cur]]
                }
                set rooms [M jget [M jparse [dict get $op body]] rooms]
                foreach room [M jkeys $rooms] {
                    set ss [M jget $rooms $room sessions]
                    foreach sid [M jkeys $ss] { dict set B keys $room $sid [M jget $ss $sid] }
                }
                dict incr B etag
                tacky::xmpp::component reply $h $req [j backup -ns $NS {
                    j keys -version [dict get $B cur] -count [count] -etag [dict get $B etag]
                }]
                set [namespace current]::tick 1
            }
            get/keys {
                set room [attr $op room]
                set all [dict getdef $B keys $room {}]
                if {[attr $op session] ne ""} {
                    set sid [attr $op session]
                    set all [expr {[dict exists $all $sid] ? [dict create $sid [dict get $all $sid]] : {}}]
                }
                if {![dict size $all] || [attr $op version] ne [dict get $B cur]} {
                    tacky::xmpp::component fail item-not-found
                }
                set ss [M jobj]
                dict for {sid kbd} $all { set ss [M jput $ss $sid $kbd] }
                tacky::xmpp::component reply $h $req [j backup -ns $NS {
                    j keys -version [dict get $B cur] -more 0 \
                        -body [M jtext [M jobj rooms [M jobj $room [M jobj sessions $ss]]]]
                }]
            }
            default { tacky::xmpp::component fail bad-request }
        }
    }
    proc count {} {
        variable B
        set n 0
        dict for {room ss} [dict get $B keys] { incr n [dict size $ss] }
        return $n
    }

    # Bob's Megolm event TEXT to romeo, under his one session: its key goes
    # by Olm to the device registered now only the first time.
    proc bobSays {text} {
        variable Bob
        variable G
        variable C
        variable NS
        if {[dict get $Bob out] eq ""} {
            set g [::tacky::olm group new]
            dict set Bob out $g
            set dev [dict get $G device]
            set dk [dict get $G keys]
            set curve [M jval $dk keys curve25519:$dev]
            # Romeo's fallback key (§4.3).
            set fb [dict get $G fallback]
            set otk [M jval $fb [lindex [M jkeys $fb] 0] key]
            set s [::tacky::olm session outbound [dict get $Bob acc] $curve $otk]
            set me [::tacky::olm account identity [dict get $Bob acc]]
            set plain [M olm_wrap $::test::mxb_int::BOB [dict get $me ed25519] $::test::mxb_int::ME \
                [M jval $dk keys ed25519:$dev] m.room_key \
                [M room_key [dict get $G room] [::tacky::olm group id $g] [::tacky::olm group session_key $g]]]
            set enc [::tacky::olm session encrypt $s [encoding convertto utf-8 $plain]]
            set olmc [M olm_event [dict get $me curve25519] $curve [dict get $enc type] [dict get $enc body]]
            dict incr G seq
            tacky::xmpp::component send $C [j message -type chat -from [bobJid] -to $::test::mxb_int::ROMEO \
                    -id td[dict get $G seq] {
                j to-device -ns $NS -type m.room.encrypted -txn t[dict get $G seq] {
                    j device -id $dev -body [M jtext $olmc]
                }
                j store -ns urn:xmpp:hints
            }]
        }
        set g [dict get $Bob out]
        set content [M jobj msgtype [M jstr m.text] body [M jstr $text]]
        set ct [::tacky::olm group encrypt $g [encoding convertto utf-8 [M megolm_wrap [dict get $G room] \
            m.room.message $content]]]
        set me [::tacky::olm account identity [dict get $Bob acc]]
        set ev [M megolm_event [dict get $me curve25519] BOBDEVICEX [::tacky::olm group id $g] $ct]
        dict incr G evseq
        set evid "\$b[dict get $G evseq]"
        tacky::xmpp::component send $C [j message -type chat -to $::test::mxb_int::ROMEO -from [bobJid] -id x$evid {
            j body -body "Encrypted message (Matrix)"
            j encryption -ns urn:xmpp:eme:0 -namespace $NS -name Matrix
            j event -ns $NS -type m.room.encrypted -id $evid -room [dict get $G room] \
                -sender $::test::mxb_int::BOB -body [M jtext $ev]
            j store -ns urn:xmpp:hints
        }]
        return $evid
    }

    proc onUserDisco {h kind to node from} {
        variable NS
        if {$kind ne "info"} { return {} }
        dict create identities {{category account type registered}} features [list $NS]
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
            tacky::xmpp::component disco $C entity [namespace current]::onUserDisco
            tacky::xmpp::component handle $C iq get $NS [namespace current]::onGet
            tacky::xmpp::component handle $C iq set $NS [namespace current]::onSet
            tacky::xmpp::component handle $C iq get http://jabber.org/protocol/pubsub [namespace current]::onPubsub
            tacky::xmpp::component handle $C message [list apply {{h node} {}}]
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

    # One installation of romeo's (a transient store: a new Matrix device
    # each time), registered with the gateway.
    proc install {} {
        variable HOST
        variable ROMEO
        componentUp
        # A first installation of romeo's in this suite starts from an
        # account with no Matrix identity: an earlier suite's device left
        # its cross-signing keys in romeo's megolm/0 node and their seeds
        # sealed to itself, which a new device can neither use nor replace
        # by itself (cross-signing unavailable until a reset), and with no
        # cross-signing no backup is made. The second installation keeps
        # what the first made.
        variable Installs
        if {[incr Installs] == 1} { ::mg::purge $ROMEO }
        server_tacky
        tacky setting set -key olm_enabled -value 1
        tacky account add -acc $ROMEO -password romeopass -domain $HOST -username romeo
        tacky account enable -acc $ROMEO
        wait_events {
            {conn <State> -acc romeo@example.local -state connected}
            {message <CatchupDone> -acc romeo@example.local -jid ""}
        }
        set acc [tacky client $ROMEO]
        if {[$acc roster subscription -jid [gw]] ni {to both}} {
            $acc roster subscribe -jid [gw]
            if {[until { $acc roster subscription -jid [gw] } to] ni {to both}} {
                error "the gateway never approved the subscription"
            }
        }
        ::tacky::disco::ask $acc [gw] [list $acc matrixgateway OnDisco [gw]]
        if {[until { $acc matrix IsMatrix [bobJid] } 1] ne 1} { error "the gateway is not seen as Matrix" }
        # The account's gateway chosen: not before the services walk is
        # over (matrix ChooseGateway), which can be after bob's first
        # message is in; backup_restore before it is NOT_READY.
        if {[until { expr {[$acc matrixgateway OwnGateway] ne ""} } 1] ne 1} { error "the device never chose its gateway" }
        if {[until { expr {[dict get [$acc matrix own_keys] device_id] ne ""} } 1] ne 1} {
            error "the device never had its keys"
        }
        # Its keys in its PEP node, read by the gateway for bob's Olm to
        # reach it: this installation's device, not the one before it.
        set dev [dict get [$acc matrix own_keys] device_id]
        if {[until { ::test::mxb_int::readRomeo $dev } 1] ne 1} {
            error "the device's item never reached its node"
        }
        return $acc
    }

    proc uninstall {} {
        catch {server_tacky_destroy}
        catch {tacky destroy}
    }

    proc cleanup {} {
        # Romeo's subscription to the gateway goes with the suite (a later
        # suite on the rig must not find him registered with its domain).
        catch {
            set acc [tacky client romeo@example.local]
            if {[$acc roster subscription -jid [gw]] ne ""} {
                $acc roster remove -jid [gw]
                set end [expr {[clock milliseconds] + 3000}]
                while {[clock milliseconds] < $end && [$acc roster subscription -jid [gw]] ne ""} {
                    after 100 {set ::test::mxb_int::_tick 1}
                    vwait ::test::mxb_int::_tick
                }
            }
        }
        catch {tacky setting set -key olm_enabled -value ""}
        uninstall
    }

    proc rows {acc chat} {
        lmap r [$acc message messagestore rows $chat] {
            if {[dict get $r kind] ne "message" || [dict get $r notice] ne ""} continue
            set r
        }
    }
    proc rowOf {acc evid} {
        foreach x [rows $acc [bobJid]] { if {[dict get $x origin_id] eq $evid} { return $x } }
        return ""
    }
    proc field {acc evid f} {
        set x [rowOf $acc $evid]
        expr {$x eq "" ? "-" : [dict get $x $f]}
    }

    set common {
        -constraints withServer
        -setup { ::test::mxb_int::reset }
        -cleanup { ::test::mxb_int::cleanup }
    }

    test matrix-int-backup-made-filled-and-read-by-a-new-installation \
        {romeo's first device makes the backup (its auth_data signed by the master key) and puts bob's session up; a new installation, a device with nothing of the first's, keeps bob's next message under that session a placeholder until the user types the recovery key, then reads it} \
        {*}$common \
        -body {
            variable B
            variable G
            set acc [::test::mxb_int::install]
            set ready [until { dict get [$acc matrix backup_status] state } ready]
            set ev1 [bobSays "before the move"]
            set read1 [until { field $acc $ev1 body } "before the move"]
            set up [until { expr {[count] >= 1 && [dict get [$acc matrix backup_status] backed_up] == [dict get [$acc matrix backup_status] total]} } 1]
            set auth [dict get $B versions [dict get $B cur] auth]
            set mpub [dict get [$acc matrix own_keys] master_key]
            set signed [M verify_json $auth $::test::mxb_int::ME ed25519:$mpub $mpub]
            set key [$acc matrix backup_recovery_key]
            set dev1 [dict get $G device]
            uninstall
            set acc [::test::mxb_int::install]
            set newDev [expr {[dict get $G device] ne $dev1}]
            set ev2 [bobSays "after the move"]
            set held [until { field $acc $ev2 unreadable } matrix_key]
            set st [dict get [$acc matrix backup_status] key_held]
            $acc matrix backup_restore -recovery_key $key
            set read2 [until { field $acc $ev2 body } "after the move"]
            list $ready $read1 $up $signed $newDev $held $st $read2 [field $acc $ev2 unreadable] \
                [until { dict get [$acc matrix backup_status] state } ready] \
                [dict get [$acc matrix backup_status] key_held]
        } -result {ready {before the move} 1 1 1 matrix_key 0 {after the move} {} ready 1}

    test matrix-int-backup-a-gateway-without-it \
        {the gateway answers <backup/> feature-not-implemented: the state is unavailable, bob's message reads as before} \
        {*}$common \
        -setup { ::test::mxb_int::reset; dict set ::test::mxb_int::B on 0 } \
        -body {
            set acc [::test::mxb_int::install]
            set ev [bobSays "no backup"]
            list [until { field $acc $ev body } "no backup"] \
                [until { dict get [$acc matrix backup_status] state } unavailable] \
                [dict get [$acc matrix backup_status] enabled]
        } -result {{no backup} unavailable 1}

    # The account's first installation cross-signs and makes the backup,
    # then is gone for good (its store dropped, never online again). A
    # fresh installation finds the account's cross-signing keys in its
    # node and no seeds anywhere it can open: after the wait
    # (XSIGN_WAIT_MS) it says `unavailable` and makes nothing unasked.
    # The user's reset_cross_signing makes a new identity but leaves the
    # account's backup alone (its recovery key may still be in the user's
    # hands): only backup_enable replaces it. Only the first installation
    # starts from a purged account (install); the second needs what the
    # first left.
    test matrix-int-backup-cross-signing-lost-and-reset \
        {the account's only cross-signed device is gone: a new installation says cross-signing is unavailable after the wait and makes no keys and no backup on its own; reset_cross_signing makes a new master key and leaves the old backup; backup_enable then makes a new one} \
        {*}$common \
        -body {
            variable B
            set acc [::test::mxb_int::install]
            set ready1 [until { dict get [$acc matrix backup_status] state } ready]
            set master1 [dict get [$acc matrix own_keys] master_key]
            set seq1 [dict get $B seq]
            set cur1 [dict get $B cur]
            uninstall
            set acc [::test::mxb_int::install]
            set t0 [clock milliseconds]
            set word [until { dict get [$acc matrix own_keys] cross_signing } unavailable]
            set waited [expr {[clock milliseconds] - $t0}]
            set own [$acc matrix own_keys]
            set before [list [dict get $own cross_signing_ready] [dict get $own master_key] \
                [expr {[dict get $B seq] == $seq1}] [dict get [$acc matrix backup_status] state]]
            puts "xsign-lost: unavailable after ${waited} ms (XSIGN_WAIT_MS $::tacky::xmpp::client::matrix::XSIGN_WAIT_MS), backup [$acc matrix backup_status]"
            $acc matrix reset_cross_signing
            set word2 [until { dict get [$acc matrix own_keys] cross_signing } ready]
            set master2 [dict get [$acc matrix own_keys] master_key]
            # No backup made unasked after the reset: still installation
            # 1's version, its key not held, for a few seconds.
            set kept 1
            set end [expr {[clock milliseconds] + 5000}]
            while {[clock milliseconds] < $end} {
                set st [$acc matrix backup_status]
                if {[dict get $B seq] != $seq1 || [dict get $B cur] ne $cur1
                        || [dict get $st state] ne "waiting" || [dict get $st key_held] != 0} { set kept 0 }
                set tid [after 100 [list set [namespace current]::tick 0]]
                vwait [namespace current]::tick
                after cancel $tid
            }
            puts "xsign-lost: after the reset backup [$acc matrix backup_status]"
            $acc matrix backup_enable
            set made [until { expr {[dict get [$acc matrix backup_status] state] eq "ready" && [dict get $B seq] > $seq1} } 1]
            set st [$acc matrix backup_status]
            puts "xsign-lost: after backup_enable $st, versions seq [dict get $B seq] cur [dict get $B cur] (first $cur1)"
            list $ready1 [expr {$master1 ne ""}] $word $before $word2 \
                [expr {$master2 ne "" && $master2 ne $master1}] \
                [dict get [$acc matrix own_keys] cross_signing_ready] $kept $made \
                [expr {[dict get $B cur] ne $cur1}] [dict get $st key_held]
        } -result {ready 1 unavailable {0 {} 1 waiting} ready 1 1 1 1 1 1}

    cleanupTests
}
