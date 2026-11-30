# The account's sync store and shared items (sync.tcl, shared.tcl,
# syncmigrate.tcl; docs/protocol/sync-0.md) through a real server: an entry
# written on device A reaches device B live and after B was away, a delete
# too; an item shared with contacts (and its bytes) reaches a contact, in
# the presence audience and in a whitelist naming the contact; the one-time
# move takes an old sealed node, 1.3 and 1.2 names, into the store and
# deletes it once the store reads back; a pin list written early on the
# other device (before it saw the move done) is merged with the moved one
# rather than lost to it, or it to the moved one.
#
# Accounts no other suite uses (pinsync, twice; pinpeer, its contact;
# tests/servers/_lib.sh). Device A is the `tacky` account, device B a
# second libtacky client of pinsync beside it with a store of its own.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::sync_store_int {

    variable HOST example.local
    variable TIMEOUT 20000
    variable ME pinsync@example.local
    variable PEER pinpeer@example.local
    variable B ""
    variable Seq 0
    variable BChanged {}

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

    proc twin {name resource} {
        variable HOST
        set c [tacky_client [namespace current]::$name -username pinsync \
            -password pinsyncpass -host $HOST -resource $resource -owner ::tacky \
            -core [tacky::xmpp::session::core_open] {*}[server_args]]
        $c connect
        waitUntil {[jid resource [$c cget -jid]] ne "" && [$c conn isReady]}
        return $c
    }

    proc onB {args} {
        variable BChanged
        lappend BChanged [list [dict get $args -key] [dict get $args -value] [dict get $args -deleted] \
            [dict get $args -remote]]
    }

    proc newB {} {
        variable B
        variable BChanged
        set BChanged {}
        set B [twin devb devb-[clock microseconds]]
        $B bus subscribe [namespace current] sync:<Changed> [namespace current]::onB
        # B's identity comes up; A seals the store again to it.
        waitUntil {[dict get [$B sync status] state] eq "ready"} 30000
        settle 2000
    }

    proc setup {} {
        variable HOST
        variable ME
        variable PEER
        variable TIMEOUT
        server_tacky
        # A bucket sealed by a device of an earlier case (gone, never to seal
        # it again for A) holds A's changes back this long only.
        set ::tacky_sync::UNREAD_GRACE_MS 3000
        tacky account add -acc $ME -password pinsyncpass -domain $HOST -username pinsync
        tacky account add -acc $PEER -password pinpeerpass -domain $HOST -username pinpeer
        tacky account enable -acc $ME
        tacky account enable -acc $PEER
        wait_events [list \
            [list message <CatchupDone> -acc $ME -jid ""] \
            [list message <CatchupDone> -acc $PEER -jid ""]] $TIMEOUT
        if {[tacky roster subscription -acc $ME -jid $PEER] ne "both"} {
            server_befriend $ME $PEER
            waitUntil {[tacky roster subscription -acc $ME -jid $PEER] eq "both"
                       && [tacky roster subscription -acc $PEER -jid $ME] eq "both"}
        }
        waitUntil {[dict get [[tacky client $ME] sync status] state] eq "ready"} 30000
        newB
    }

    proc cleanup {} {
        variable B
        if {$B ne ""} { catch {$B destroy} }
        set B ""
        server_tacky_destroy
        set ::tacky_sync::UNREAD_GRACE_MS 120000
    }

    proc A {} { tacky client $::test::sync_store_int::ME }

    proc bValue {key} {
        variable B
        dict get [$B sync get -ns shared -key $key] value
    }
}

namespace eval ::test::sync_store_int {

test sync-int-entry-reaches-the-other-device {an entry written on A reaches B live, told as a remote change, and its value is B's} \
    -constraints withServer -setup ::test::sync_store_int::setup -cleanup ::test::sync_store_int::cleanup -body {
        set key int/[clock microseconds]
        [A] sync set -ns shared -key $key -value {{"text":"live"}}
        waitUntil {[bValue $key] eq {{"text":"live"}}}
        list [bValue $key] [expr {[list $key {{"text":"live"}} 0 1] in $BChanged}]
    } -result {{{"text":"live"}} 1}

test sync-int-device-away-reads-it-at-connect {an entry written while B was away is B's once it connects again, read from the head and the changed bucket} \
    -constraints withServer -setup ::test::sync_store_int::setup -cleanup ::test::sync_store_int::cleanup -body {
        variable B
        $B destroy
        set B ""
        set key away/[clock microseconds]
        [A] sync set -ns shared -key $key -value later
        waitUntil {[[A] sync quiet]}
        newB
        waitUntil {[bValue $key] eq "later"}
        bValue $key
    } -result later

test sync-int-delete-reaches-the-other-device {a key deleted on A is deleted on B} \
    -constraints withServer -setup ::test::sync_store_int::setup -cleanup ::test::sync_store_int::cleanup -body {
        variable B
        set key del/[clock microseconds]
        [A] sync set -ns org.example.test -key $key -value x
        waitUntil {[dict get [$B sync get -ns org.example.test -key $key] exists]}
        [A] sync delete -ns org.example.test -key $key
        waitUntil {[dict get [$B sync get -ns org.example.test -key $key] deleted]}
        dict get [$B sync get -ns org.example.test -key $key] exists
    } -result 0

test shared-int-contact-reads-item-and-bytes {an item A shares with its contacts (presence) and the bytes it names reach the contact: refresh, then the bytes while shown} \
    -constraints withServer -setup ::test::sync_store_int::setup -cleanup ::test::sync_store_int::cleanup -body {
        variable ME
        variable PEER
        set bytes [string repeat \x89PNG 200]
        set ::ssi_blob ""
        [A] shared put_blob -data $bytes -type image/png -command {apply {{r} { set ::ssi_blob $r }}}
        waitUntil {$::ssi_blob ne ""}
        set h [dict get $::ssi_blob hash]
        set ::ssi_item ""
        [A] shared publish -key cover -value "{\"image\":\"$h\"}" -blobs [list $h] \
            -command {apply {{r} { set ::ssi_item $r }}}
        waitUntil {$::ssi_item ne ""}
        set p [tacky client $PEER]
        set ::ssi_list ""
        $p shared refresh -jid $ME -command {apply {{r} { set ::ssi_list $r }}}
        waitUntil {$::ssi_list ne ""}
        $p shared visible -jid $ME
        waitUntil {[$p shared blob -hash $h] ne ""}
        list [dict get [$p shared get -jid $ME -key cover] value] [dict get [$p shared get -jid $ME -key cover] audience] \
            [expr {[$p shared blob -hash $h] eq $bytes}]
    } -result [list "{\"image\":\"[binary encode hex [::tacky::crypto::digest sha-256 [string repeat \x89PNG 200]]]\"}" presence 1]

test shared-int-whitelist-names-the-reader {an item A shares with a whitelist naming its contact is the contact's to read} \
    -constraints withServer -setup ::test::sync_store_int::setup -cleanup ::test::sync_store_int::cleanup -body {
        variable ME
        variable PEER
        set ::ssi_item ""
        set ::ssi_err ""
        [A] shared publish -key profile-style -value {{"accent":"#123456"}} -audience whitelist \
            -command {apply {{r} { set ::ssi_item $r }}} -onerror {apply {{m} { set ::ssi_err $m }}}
        waitUntil {$::ssi_item ne "" || $::ssi_err ne ""}
        if {$::ssi_err ne ""} { return "publish: $::ssi_err" }
        set ::ssi_aud ""
        [A] shared set_audience -audience whitelist -members [list $PEER] \
            -command {apply {{r} { set ::ssi_aud ok }}} -onerror {apply {{m} { set ::ssi_aud "error: $m" }}}
        waitUntil {$::ssi_aud ne ""}
        if {$::ssi_aud ne "ok"} { return "set_audience: $::ssi_aud" }
        set p [tacky client $PEER]
        set ::ssi_list ""
        $p shared refresh -jid $ME -command {apply {{r} { set ::ssi_list $r }}}
        waitUntil {$::ssi_list ne ""}
        list [dict get [$p shared get -jid $ME -key profile-style] value] [dict get [$p shared get -jid $ME -key profile-style] audience]
    } -result {{{"accent":"#123456"}} whitelist}

test sync-int-the-move-takes-old-nodes-and-deletes-them {a sealed draft on the 1.3 drafts node and one on the 1.2 name are moved into the store, read back, and both nodes deleted} \
    -constraints withServer -setup ::test::sync_store_int::setup -cleanup ::test::sync_store_int::cleanup -body {
        set a [A]
        set ts [expr {[clock microseconds] - 1000000}]
        set h [$a omemo handle]
        set recipients [$a pte_seal SealRecipients]
        set new https://ns.another.im/drafts/0
        set urn urn:tacky:drafts:0
        set newItem [::xmpp::client::pte::wrap [$a bare] https://ns.another.im/sealed/1 \
            [::xmpp::client::pte_seal::seal [list $new romeo@example.local] $ts \
                "<draft xmlns='$new'><body>from 1.3</body></draft>" $recipients $h https://ns.another.im/sealed/1]]
        set urnItem [::xmpp::client::pte::wrap [$a bare] urn:tacky:sealed:1 \
            [::xmpp::client::pte_seal::seal [list $urn juliet@example.local] $ts \
                "<draft xmlns='$urn'><body>from 1.2</body></draft>" $recipients $h urn:tacky:sealed:1]]
        set ::ssi_pub 0
        foreach {node id item} [list $new romeo@example.local $newItem $urn juliet@example.local $urnItem] {
            $a pubsub publishPrivate $node [j item -id $id { j #as-is $item }] \
                [::xmpp::client::pte_seal::privateOptions max] {apply {{st} { incr ::ssi_pub }}}
        }
        waitUntil {$::ssi_pub == 2}
        # Run the move again on this account: the marker taken away.
        $a sync put tacky migrated "" [expr {[clock microseconds] + 1}] 0 1
        set ::ssi_moved ""
        $a bus subscribe ::ssi sync:<Migrated> {apply {{args} { set ::ssi_moved $args }}}
        set ::ssi_log {}
        set savedLog [jlog cget -logproc]
        jlog configure -logproc [list apply {{r} { lappend ::ssi_log [dict get $r -text] }}]
        $a syncmigrate start
        set code [catch {waitUntil {$::ssi_moved ne ""} 70000} err]
        jlog configure -logproc $savedLog
        if {$code} {
            return [list timeout [$a sync status] [$a sync quiet] \
                [set [$a sync info vars UnreadBids]] [set [$a sync info vars Dirty]] \
                [set [$a sync info vars InFlight]] [set [$a sync info vars HeadUnread]] \
                A=[$a omemo device_id] B=[$::test::sync_store_int::B omemo device_id] \
                Brec=[$::test::sync_store_int::B pte_seal RecipientIds] Arec=[$a pte_seal RecipientIds] \
                [lsearch -all -inline -regexp $::ssi_log {sync|pte_seal}]]
        }
        set ::ssi_left {}
        foreach node [list $new $urn] {
            set ::ssi_r($node) ""
            $a pubsub items -node $node -command [list apply {{n r} { set ::ssi_r($n) ok }} $node] \
                -onerror [list apply {{n m} { set ::ssi_r($n) gone }} $node]
        }
        waitUntil {$::ssi_r($new) ne "" && $::ssi_r($urn) ne ""}
        list [dict get [$a sync get -ns shared -key draft/romeo@example.local] value] \
            [dict get [$a sync get -ns shared -key draft/juliet@example.local] value] \
            $::ssi_r($new) $::ssi_r($urn) [dict get [$a sync status] migrated]
    } -result {{{"text":"from 1.3"}} {{"text":"from 1.2"}} gone gone 1}

test sync-int-the-move-merges-another-devices-early-pins {before the move, device B (no longer seeing it done) pins a message in a chat the old pins node has a pin for: B's entry goes up pre; A's move merges the old list into it instead of losing to it, both devices hold both pins, and the old node is deleted} \
    -constraints withServer -setup ::test::sync_store_int::setup -cleanup ::test::sync_store_int::cleanup -body {
        variable B
        set a [A]
        set ts [expr {[clock microseconds] - 1000000}]
        set chat romeo-[clock microseconds]@example.local
        set key pins/$chat
        set ns https://ns.another.im/pins/0
        set item [::xmpp::client::pte::wrap [$a bare] https://ns.another.im/sealed/1 \
            [::xmpp::client::pte_seal::seal [list $ns current] $ts \
                "<pins xmlns='$ns'><chat jid='$chat'><message id='old' at='2026-10-21T13:58:02Z'/></chat></pins>" \
                [$a pte_seal SealRecipients] [$a omemo handle] https://ns.another.im/sealed/1]]
        set ::ssi_pub 0
        $a pubsub publishPrivate $ns [j item -id current { j #as-is $item }] \
            [::xmpp::client::pte_seal::privateOptions max] {apply {{st} { incr ::ssi_pub }}}
        waitUntil {$::ssi_pub == 1}
        # The move not done any more, on both devices; B's host pins.
        $a sync put tacky migrated "" [expr {[clock microseconds] + 1}] 0 1
        waitUntil {[$B sync raw tacky migrated] ne "" && [dict get [$B sync raw tacky migrated] del]}
        $B sync set -ns shared -key $key -value {[{"id":"new","at":1,"also":[]}]}
        set pre [dict get [$B sync raw shared $key] pre]
        waitUntil {[dict get [$a sync get -ns shared -key $key] exists]}
        set ::ssi_moved ""
        $a bus subscribe ::ssi sync:<Migrated> {apply {{args} { set ::ssi_moved $args }}}
        $a syncmigrate start
        waitUntil {$::ssi_moved ne ""} 70000
        set want {[{"id":"old","at":1792591082,"also":[]},{"id":"new","at":1,"also":[]}]}
        waitUntil {[bValue $key] eq $want}
        set ::ssi_pins ""
        $a pubsub items -node $ns -command {apply {{r} { set ::ssi_pins ok }}} -onerror {apply {{m} { set ::ssi_pins gone }}}
        waitUntil {$::ssi_pins ne ""}
        list $pre [expr {[dict get [$a sync get -ns shared -key $key] value] eq $want}] [bValue $key] \
            [dict get [$a sync raw shared $key] pre] $::ssi_pins [dict get [$a sync status] migrated]
    } -result {1 1 {[{"id":"old","at":1792591082,"also":[]},{"id":"new","at":1,"also":[]}]} 0 gone 1}

}

cleanupTests
