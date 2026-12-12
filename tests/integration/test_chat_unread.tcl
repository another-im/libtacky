# A chat marked unread (chatlist mark_unread, since 1.2.4) travels between
# two devices of one account through a real server's sync store (since
# 1.3.11 the open tier's entry unread/<chat>, docs/protocol/sync-0.md
# section 7.4; before, the node https://ns.another.im/chatunread/0), sealed
# to the account's devices. Device B comes
# up first so its seal key is there; device A (a store on disk, as a
# phone's) verifies B, writes in the chat with the contact and marks it
# unread a moment later; B, back up, verifies A and takes the mark,
# although its catch-up of A's message moves B's read point (to a message
# older than the mark); B reads the chat, which takes the mark away and
# publishes that; A, back up, has no mark. One device online at a time, as
# test_pte_reseal.tcl runs them. Accounts of its own (unreada, its
# contact unreadb, which stays offline; tests/servers/_lib.sh).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::chat_unread_int {

    variable HOST "example.local"
    variable TIMEOUT 30000

    # The two devices are never online together: an item of the store the
    # other sealed before this one's key was there (the moves' markers of
    # the first session) holds this device's changes back for the grace
    # (sync.tcl UNREAD_GRACE_MS), since nobody is up to seal it again.
    proc device {dir} {
        server_tacky -transient 0 -config-dir $dir \
            -data-dir [file join $dir data] -cache-dir [file join $dir cache]
        set ::xmpp::client::pte_seal::RESEAL_JITTER_MS {0 0}
        set ::tacky_sync::UNREAD_GRACE_MS 1000
    }

    proc cleanup {} {
        catch {tacky destroy}
        set ::tacky_sync::UNREAD_GRACE_MS 120000
    }


    proc pause {ms} {
        after $ms [list set [namespace current]::tick 1]
        vwait [namespace current]::tick
    }

    proc until {script {old ""} {ms 30000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {[clock milliseconds] < $deadline} {
            set v [uplevel 1 $script]
            if {$v ne $old} { return $v }
            pause 200
        }
        error "never changed from \"$old\": $script"
    }

    proc up {dir acc user {add 1}} {
        variable HOST
        variable TIMEOUT
        device $dir
        if {$add} {
            tacky account add -acc $acc -password ${user}pass -domain $HOST -username $user
        }
        tacky account enable -acc $acc
        wait_events [list [list conn <State> -acc $acc -state connected]] $TIMEOUT
        set dev [until {wait_call tacky omemo device_id -acc $acc} 0]
        pause 2000
        return $dev
    }

    proc keyIn {acc dev} {
        foreach r [wait_call tacky omemo trust_list -acc $acc -jid $acc] {
            if {[dict get $r device] == $dev && [dict get $r fingerprint] ne ""} { return 1 }
        }
        return 0
    }

    # The chats marked unread on this device.
    proc marks {acc} { dict keys [[tacky client $acc] chatlist Marks] }

    # The row's marked_unread, "" while the chat has no row.
    proc flag {acc chat} {
        foreach e [wait_call tacky chatlist get -acc $acc] {
            if {[dict get $e jid] eq $chat} { return [dict get $e marked_unread] }
        }
        return ""
    }

    test chat-unread-int-a-mark-travels-and-a-read-takes-it-away \
        {a chat marked unread on device A is marked on device B, a catch-up of what was read before the mark leaves it, and B reading the chat takes it away on A too} \
        -constraints withServer \
        -setup {
            set ::test::chat_unread_int::A [file tempdir tacky-unread-a]
            set ::test::chat_unread_int::B [file tempdir tacky-unread-b]
        } -cleanup {
            ::test::chat_unread_int::cleanup
            catch {file delete -force $::test::chat_unread_int::A $::test::chat_unread_int::B}
        } -body {
            variable A
            variable B
            set acc unreada@example.local
            set chat unreadb@example.local
            set devB [up $B $acc unreada]
            cleanup

            set devA [up $A $acc unreada]
            until {keyIn $acc $devB} 0
            [tacky client $acc] omemo SetTrust -jid $acc -device $devB -state trusted
            wait_call tacky message send -acc $acc -chat $chat -body "read before the mark"
            pause 1500
            wait_call tacky chatlist mark_unread -acc $acc -jid $chat -on 1
            set onA [flag $acc $chat]
            until {[tacky client $acc] sync quiet} 0
            cleanup

            up $B $acc unreada 0
            until {keyIn $acc $devA} 0
            [tacky client $acc] omemo SetTrust -jid $acc -device $devA -state trusted
            until {expr {$chat in [marks $acc]}} 0
            set onB [until {flag $acc $chat}]
            set readTs [until {[tacky client $acc] message max_timestamp -chat $chat}]
            set readB [expr {[dict get [wait_call tacky message own_read -acc $acc -chat $chat] timestamp] == $readTs}]
            wait_call tacky message mark_own_read -acc $acc -chat $chat -id [row_id $acc $chat $readTs]
            set afterB [list [flag $acc $chat] [marks $acc]]
            until {[tacky client $acc] sync quiet} 0
            cleanup

            up $A $acc unreada 0
            set afterA [until {expr {[marks $acc] eq {} ? "gone" : ""}}]
            list $onA $onB $readB $afterB $afterA [flag $acc $chat]
        } -result {1 1 1 {0 {}} gone 0}
}

cleanupTests
