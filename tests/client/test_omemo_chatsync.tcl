# Tests for the sync of the per-chat OMEMO choice (omemo set_enabled /
# set_mode, pte_seal.tcl): the chats with an explicit choice published
# to the account's private node https://ns.another.im/omemo-chats/0, sealed and signed
# as a draft is, on every change and never in clear; a newer list from
# another own device replacing the choices here and telling the hosts, an
# older, unsigned, foreign or clear one not; and nothing published without
# an OMEMO identity.
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::draftsharness

set acc user@example.com
set NS_OC https://ns.another.im/omemo-chats/0

proc oc_log {record} { lappend ::oc_log [dict get $record -text] }

set oc_env [tacky_env -mock conn -own-pep 1 -account $acc -extra-setup {
    set ::oc_log {}
    set ::oc_savedLogproc [jlog cget -logproc]
    set ::oc_savedLevel [jlog cget -defaultlevel]
    jlog configure -logproc oc_log -defaultlevel debug
    set ::oc_events {}
    foreach ev {<Enabled> <ChatState>} {
        tacky listen omemo $ev [list apply {{name ev} {
            lappend ::oc_events [list $name [dict get $ev -jid]]
        }} $ev]
    }
} -extra-cleanup {
    jlog configure -logproc $::oc_savedLogproc -defaultlevel $::oc_savedLevel
    ::drafts_h::cleanup
    unset -nocomplain ::oc_events ::oc_log ::oc_savedLogproc ::oc_savedLevel
}]

# The list the fake server holds for the account, "" for none.
proc oc_stored {} { ::drafts_srv item $::acc $::NS_OC current }

# The stored list as device $o opens it: {jid enabled mode} per chat.
proc oc_opened {o} {
    set node [::tacky::core::xml::parse [::drafts_h::open $::NS_OC [oc_stored] $o]]
    lmap c [dict get $node children] {
        list [xsearch $c -get @jid] [xsearch $c -get @enabled] [xsearch $c -get @mode]
    }
}

# The <chats/> another device $o publishes, stamped $ts, each of $chats
# {jid enabled mode} ("" enabled for none), sealed to this client and $o
# and signed by $o; $xml stands in for the list.
proc oc_from_other {o ts chats {xml ""}} {
    if {$xml eq ""} {
        set xml [::tacky::core::xml::write [j chats -ns $::NS_OC {
            foreach c $chats {
                lassign $c jid en mode
                if {$en eq ""} { j chat -jid $jid -mode $mode } else { j chat -jid $jid -enabled $en -mode $mode }
            }
        }]]
    }
    ::drafts_h::pteFromOther $::_client $o $::NS_OC current $ts $xml
}

proc oc_event {payload} {
    ::drafts_h::event $::_client $::acc $::NS_OC current $payload
}

proc oc_publishes {} {
    set n 0
    foreach st [$::_client conn get_written] {
        if {[xsearch $st pubsub publish -get @node] eq $::NS_OC} { incr n }
    }
    return $n
}

proc oc_on_wire {text} {
    foreach st [$::_client conn get_written] {
        if {[string first $text [::tacky::core::xml::write $st]] >= 0} { return 1 }
    }
    return 0
}

proc oc_ts {} { $::_client omemo chatsTs }

proc oc_choice {jid} {
    list [$::_client setting get -key omemo.enabled.$jid] [$::_client omemo mode -jid $jid]
}

proc oc_logged {pattern} { llength [lsearch -all -glob $::oc_log $pattern] }

# The other own device, 777, verified here: a chat list is taken only from a
# device of ours the user verified (openSealed `verified`), never from one
# that blind trust alone would encrypt to.
proc oc_verify_other {} {
    $::_client omemo SetTrust -jid $::acc -device 777 -state trusted
}

# -- publishing ---------------------------------------------------------------

test omemo-chatsync-choice-is-published-sealed {a switch or a mode set goes to the node as one private item, sealed to this device and a trusted own device and signed, listing every chat with a choice, never in clear} \
    {*}$oc_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        $::_client conn clear
        $::_client omemo set_enabled -jid secret-friend@hidden.example -value 0
        $::_client omemo set_mode -jid bob@example.com -mode modern
        ::drafts_h::settle $acc
        set item [oc_stored]
        set me [::drafts_h::self $::_client]
        list [dict get [::drafts_h::inner $item] ns] [oc_on_wire secret-friend] \
            [expr {[::drafts_h::rids $item] eq [lsort -integer [list [dict get $me dev] 777]]}] \
            [oc_opened $other] [expr {[::drafts_h::stamp $item] == [oc_ts]}]
    } -result {https://ns.another.im/sealed/1 0 1 {{bob@example.com {} modern} {secret-friend@hidden.example 0 auto}} 1}

test omemo-chatsync-stays-local-without-an-identity {without an OMEMO identity nothing is published, said once, and the choice is kept here} \
    {*}$oc_env -body {
        $::_client conn configure -bound-jid $acc/laptop
        $::_client conn fire_ready 0
        update
        foreach st [$::_client conn get_written] {
            if {[xsearch $st pubsub items -get @node] eq $NS_OC} {
                $::_client conn feed [j iq -type error -id [xsearch $st -get @id] {
                    j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }
                }]
            }
        }
        update
        $::_client conn clear
        $::_client omemo set_enabled -jid alice@example.com -value 0
        update
        list [oc_publishes] [oc_choice alice@example.com] \
            [oc_logged "pte_seal: OMEMO chat choices stay on this device: no OMEMO identity*"]
    } -result {0 {0 auto} 1}

# -- reading ------------------------------------------------------------------

test omemo-chatsync-newer-list-from-another-device-is-applied {a newer list another own device sealed and signed replaces the choices here, takes its stamp, tells the hosts and is not published back} \
    {*}$oc_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        oc_verify_other
        $::_client omemo set_enabled -jid gone@example.com -value 0
        $::_client conn clear
        set ::oc_events {}
        set ts [expr {[oc_ts] + 5000000}]
        oc_event [oc_from_other $other $ts {{alice@example.com 0 legacy} {bob@example.com {} modern}}]
        ::drafts_h::settle $acc
        list [oc_choice alice@example.com] [oc_choice bob@example.com] [oc_choice gone@example.com] \
            [expr {[oc_ts] == $ts}] [oc_publishes] [lsort -unique $::oc_events]
    } -result {{0 legacy} {{} modern} {{} auto} 1 0 {{<ChatState> alice@example.com} {<ChatState> bob@example.com} {<ChatState> gone@example.com} {<Enabled> alice@example.com} {<Enabled> bob@example.com} {<Enabled> gone@example.com}}}

test omemo-chatsync-list-from-an-own-device-not-verified-is-ignored {a newer list signed by an own device that blind trust alone takes (one the server may have added to our list) is ignored, said at debug, and leaves the choices and the stamp as they were; once the user verified that device, the same list applies} \
    {*}$oc_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        $::_client omemo set_enabled -jid alice@example.com -value 1
        set before [oc_ts]
        set ::oc_events {}
        set ts [expr {$before + 5000000}]
        set item [oc_from_other $other $ts {{alice@example.com 0 legacy}}]
        oc_event $item
        set ignored [list [oc_choice alice@example.com] [expr {[oc_ts] == $before}] $::oc_events \
            [oc_logged "pte_seal: an OMEMO chat list on the server was ignored: signed by a device of ours the user has not decided to trust"]]
        oc_verify_other
        oc_event $item
        list $ignored [oc_choice alice@example.com] [expr {[oc_ts] == $ts}]
    } -result {{{1 auto} 1 {} 1} {0 legacy} 1}

test omemo-chatsync-older-list-is-ignored {a list stamped no newer than the choices here -- an old "off" the server replays -- changes nothing} \
    {*}$oc_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        oc_verify_other
        $::_client omemo set_enabled -jid alice@example.com -value 1
        set ts [oc_ts]
        set ::oc_events {}
        oc_event [oc_from_other $other [expr {$ts - 1}] {{alice@example.com 0 auto}}]
        oc_event [oc_from_other $other $ts {{alice@example.com 0 auto}}]
        list [oc_choice alice@example.com] [expr {[oc_ts] == $ts}] $::oc_events
    } -result {{1 auto} 1 {}}

test omemo-chatsync-unsealed-unsigned-or-foreign-list-is-refused {a <chats/> in clear, a sealed list without a signature, or one published by another account is refused with a fixed reason and never applied: the server cannot switch encryption off} \
    {*}$oc_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        oc_verify_other
        set ts [expr {[clock microseconds] + 60000000}]
        oc_event [j chats -ns $NS_OC { j chat -jid alice@example.com -enabled 0 -mode auto }]
        oc_event [::drafts_h::unsigned [oc_from_other $other $ts {{alice@example.com 0 auto}}]]
        oc_event [::drafts_h::pteFromOther $::_client $other $NS_OC current [incr ts] \
            [::tacky::core::xml::write [j chats -ns $NS_OC { j chat -jid alice@example.com -enabled 0 }]] \
            mallory@evil.example]
        list [oc_choice alice@example.com] [oc_ts] \
            [oc_logged "pte_seal: an OMEMO chat list on the server was refused: not sealed"] \
            [oc_logged "pte_seal: an OMEMO chat list on the server was refused: not signed"] \
            [oc_logged "pte_seal: an OMEMO chat list on the server was refused: published by another account"] \
            [oc_logged "*alice@example.com*"]
    } -result {{{} auto} 0 1 1 1 0}

test omemo-chatsync-junk-entries-are-left-out {from another device: an entry whose jid is no chat's bare JID, whose enabled is no 0 or 1 or whose mode is none is left out; a repeated JID kept once} \
    {*}$oc_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        oc_verify_other
        set ts [expr {[clock microseconds] + 60000000}]
        oc_event [oc_from_other $other $ts {} [::tacky::core::xml::write [j chats -ns $NS_OC {
            j chat -jid alice@example.com -enabled 0 -mode legacy
            j chat -jid alice@example.com -enabled 1 -mode modern
            j chat -jid room@muc.example.com?join -enabled 0
            j chat -jid https://ns.another.im/tags/0 -enabled 0
            j chat -jid bob@example.com -enabled maybe
            j chat -jid cy@example.com -mode fancy
        }]]]
        lindex [$::_client omemo chatsSnapshot] 1
    } -result {{jid alice@example.com enabled 0 mode legacy}}

test omemo-chatsync-server-list-is-read-on-ready-and-ours-goes-up-when-newer {connecting reads the node: a newer list there is applied; a newer list here is published over an older one} \
    {*}$oc_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        oc_verify_other
        set ts [expr {[clock microseconds] + 60000000}]
        ::drafts_srv put $acc $NS_OC current [oc_from_other $other $ts {{alice@example.com 0 auto}}]
        $::_client conn fire_ready 0
        ::drafts_h::settle $acc
        set applied [oc_choice alice@example.com]
        $::_client omemo set_mode -jid alice@example.com -mode modern
        ::drafts_h::settle $acc
        # The node fell behind (a server restored from a backup, say).
        ::drafts_srv put $acc $NS_OC current [oc_from_other $other 1000000 {}]
        $::_client conn fire_ready 0
        ::drafts_h::settle $acc
        list $applied [oc_opened $other]
    } -result {{0 auto} {{alice@example.com 0 modern}}}
