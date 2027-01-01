# The account's sync store and shared items (sync.tcl, shareditems.tcl,
# cleanup.tcl; docs/protocol/sync-0.md) through a real server: an entry
# written on device A reaches device B live and after B was away, a delete
# too; an item shared with contacts (and its bytes) reaches a contact, in
# the presence audience and in a whitelist naming the contact; the 1.3
# betas' drafts node is deleted unread, the 1.2 urn:tacky: one left.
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

    # ARGS go to the backend: a profile on disk, for a case that starts it
    # again on its store.
    proc setup {args} {
        variable HOST
        variable ME
        variable PEER
        variable TIMEOUT
        server_tacky {*}$args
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

# The server refuses what it does not know: as such a request goes every
# retraction from the `open` node while ::ssi_refuse is 1. (Not one without
# the item's id: Prosody answers that item-not-found, which is "gone".)
test shared-int-an-old-copy-left-is-taken-at-the-next-start {an item moved from everyone to the contacts whose retraction the server refuses: the publish answers an error and a reader still has the old item, a retract answers one too, and the program started again takes it away} \
    -constraints withServer -setup {
        set dir [file join [temporaryDirectory] shared-old-copy]
        set profile [list -transient 0 -config-dir $dir/cfg -data-dir $dir/data -cache-dir $dir/cache]
        file delete -force $dir
        ::test::sync_store_int::setup {*}$profile
        set ::ssi_refuse 0
        mock_rename ::iq request request.real
        mock_proc ::iq request {args} {
            set p [dict getdef $args -payload ""]
            if {$::ssi_refuse && $p ne "" && [xsearch $p retract -get @node] eq "https://ns.another.im/shared/0/open"} {
                dict set args -payload [j pubsub -ns http://jabber.org/protocol/pubsub {
                    j no-such-request -node https://ns.another.im/shared/0/open
                }]
            }
            $self request.real {*}$args
        }
    } -cleanup {
        mock_rename ::iq request {}
        mock_rename ::iq request.real request
        unset -nocomplain ::ssi_r
        ::test::sync_store_int::cleanup
        file delete -force $dir
    } -body {
        variable ME
        variable PEER
        set do {{what args} {
            set ::ssi_r ""
            [::test::sync_store_int::A] shared $what -key moved {*}$args -command {apply {{r} { set ::ssi_r ok }}} \
                -onerror {apply {{m} { set ::ssi_r [list error $m] }}}
            ::test::sync_store_int::waitUntil {$::ssi_r ne ""}
            lindex $::ssi_r 0
        }}
        set read {{aud} {
            set ::ssi_r none
            [tacky client $::test::sync_store_int::PEER] iq request -type get -to $::test::sync_store_int::ME \
                -payload [j pubsub -ns http://jabber.org/protocol/pubsub {
                    j items -node https://ns.another.im/shared/0/$aud
                }] -command {apply {{st} {
                    set ::ssi_r {}
                    xsearch $st pubsub items item -script i {
                        if {[xsearch $i -get @id] eq "moved"} { lappend ::ssi_r [xsearch $i shared value -get body] }
                    }
                }}}
            ::test::sync_store_int::waitUntil {$::ssi_r ne "none"}
            return $::ssi_r
        }}
        set out [list [apply $do publish -value ONE -audience open] [apply $read open]]
        set ::ssi_refuse 1
        lappend out [apply $do publish -value TWO -audience presence] [apply $read open] [apply $read presence]
        lappend out [apply $do retract] [apply $read open] [apply $read presence]
        set ::ssi_refuse 0
        variable B
        $B destroy
        set B ""
        tacky destroy
        server_tacky {*}$profile
        tacky account enable -acc $ME
        tacky account enable -acc $PEER
        waitUntil {[[A] conn isReady] && [[tacky client $PEER] conn isReady]}
        waitUntil {[apply $read open] eq ""}
        lappend out [apply $read open] [apply $do retract]
    } -result {ok ONE error ONE TWO error ONE {} {} ok}

test shared-int-a-move-over-a-resumed-stream {an item published before the stream broke is moved after it was resumed (XEP-0198): the old one goes, answered ok, and no node known to hold none is asked} \
    -constraints withServer -setup {
        ::test::sync_store_int::setup
        set ::ssi_asked {}
        set ::ssi_resumed 0
        mock_rename ::iq request request.real
        mock_proc ::iq request {args} {
            set p [dict getdef $args -payload ""]
            if {$p ne "" && [xsearch $p retract item -get @id] eq "resumed"} {
                lappend ::ssi_asked [lindex [split [xsearch $p retract -get @node] /] end]
            }
            $self request.real {*}$args
        }
    } -cleanup {
        mock_rename ::iq request {}
        mock_rename ::iq request.real request
        unset -nocomplain ::ssi_r ::ssi_asked ::ssi_resumed
        ::test::sync_store_int::cleanup
    } -body {
        set do {{what args} {
            set ::ssi_r ""
            [::test::sync_store_int::A] shared $what -key resumed {*}$args -command {apply {{r} { set ::ssi_r ok }}} \
                -onerror {apply {{m} { set ::ssi_r [list error $m] }}}
            ::test::sync_store_int::waitUntil {$::ssi_r ne ""}
            return $::ssi_r
        }}
        set out [list [apply $do publish -value ONE -audience open]]
        [A] bus subscribe ::ssi_probe <Resumed> {apply {{args} { incr ::ssi_resumed }}}
        [A] conn suspend
        waitUntil {[[A] conn state] eq "suspended"}
        after 1000 { set ::ssi_r waited }
        vwait ::ssi_r
        [A] conn resume
        waitUntil {[[A] conn state] eq "connected" && [[A] conn isReady] && $::ssi_resumed}
        set ::ssi_asked {}
        lappend out [apply $do publish -value TWO -audience presence] $::ssi_asked
        set ::ssi_asked {}
        lappend out [apply $do retract] $::ssi_asked
    } -result {ok ok open ok presence}

# Not on Openfire (`notOpenfire`): 5.1.2 answers the member affiliation
# with a result and keeps refusing the member (closed-node), its member
# stored as outcast, as test_pep_access.tcl has it (with_openfire.sh).
test shared-int-whitelist-names-the-reader {an item A shares with a whitelist naming its contact is the contact's to read} \
    -constraints {withServer notPlainOpenfire} -setup ::test::sync_store_int::setup -cleanup ::test::sync_store_int::cleanup -body {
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

test sync-int-beta-nodes-deleted-unread-urn-left {since 1.3.0-rc9 the data of 1.3 betas is not carried over: the cleanup deletes the account's 1.3 drafts node without reading it (nothing reaches the store) and leaves the 1.2 line's urn:tacky:drafts:0 to 1.2 devices} \
    -constraints withServer -setup ::test::sync_store_int::setup -cleanup ::test::sync_store_int::cleanup -body {
        set a [A]
        set new https://ns.another.im/drafts/0
        set urn urn:tacky:drafts:0
        set ::ssi_pub 0
        foreach node [list $new $urn] {
            $a pubsub publishPrivate $node [j item -id romeo@example.local {
                j draft -ns $node { j body -body "old" }
            }] [::xmpp::client::pte_seal::privateOptions max] {apply {{st} { incr ::ssi_pub }}}
        }
        waitUntil {$::ssi_pub == 2}
        # The cleanup again on this account: its mark taken away.
        [$a store] commit [list [::tacky::core::storage::op_module_delete [$a account_id] cleanup remote]]
        set [$a cleanup info vars Tried] 0
        $a cleanup OnReady
        waitUntil {[[$a store] module_get_text [$a account_id] cleanup remote] eq "1"}
        foreach node [list $new $urn] {
            set ::ssi_r($node) ""
            $a pubsub items -node $node -command [list apply {{n r} { set ::ssi_r($n) ok }} $node] \
                -onerror [list apply {{n m} { set ::ssi_r($n) gone }} $node]
        }
        waitUntil {$::ssi_r($new) ne "" && $::ssi_r($urn) ne ""}
        # The 1.2 node is the test's to remove.
        set ::ssi_del ""
        $a pubsub delete -node $urn -command {apply {{args} { set ::ssi_del ok }}} -onerror {apply {{m} { set ::ssi_del $m }}}
        waitUntil {$::ssi_del ne ""}
        list $::ssi_r($new) $::ssi_r($urn) \
            [dict get [$a sync get -ns shared -key draft/romeo@example.local] exists]
    } -result {gone ok 0}

}

cleanupTests
