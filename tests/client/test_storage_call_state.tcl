# tacky_type in storage's `call` state (the two-tier store of 2026-10-20;
# tacky/xmpp/client/client.tcl, "the call tier"): while accounts.db alone is
# open each account gets a call-tier client over a throwaway store, an
# unlock of the main tier promotes them -- at once, or once a call that is up
# has ended -- and the calls the call tier saw reach the history then.
#
# Two halves. The first runs the backend over a plaintext store whose
# `state` answers what a suite says (callstate_fake), so what tacky_type
# does with each state is proven on this tree alone. The second is the
# integration with the storage module's split (modules/storage.tcl `split`,
# `unlock -key` into `call`, `unlock -mainKey`), built in parallel on the
# libtacky-tiers branch: its tests carry the constraint tiersStorage, true
# only where tacky_storage has a `split`, so they are skipped until both
# branches are merged and run, and must pass, from then on.
package require tcltest
namespace import ::tcltest::*
package require tacky::driver
package require tacky::xmpp::client
package require tacky::mockconn

testConstraint tiersStorage \
    [expr {[info commands ::tacky_storage::Snit_methodsplit] ne ""}]

# tacky_type's own `tacky emit` calls need a ::tacky.
proc callstate_stub_tacky {} {
    catch {rename ::tacky {}}
    proc ::tacky {args} {}
}

proc callstate_dirs {} {
    set cfg [file tempdir tacky-call-state]
    file mkdir [file join $cfg data] [file join $cfg cache]
    return [list $cfg [file join $cfg data] [file join $cfg cache]]
}

# The stand-in state: while ::callstate_fake names one, tacky_storage's
# `state` answers it; "" is the store's own.
set ::callstate_fake ""
proc callstate_fake_install {} {
    if {[info commands ::callstate_real_state] ne ""} return
    rename ::tacky_storage::Snit_methodstate ::callstate_real_state
    proc ::tacky_storage::Snit_methodstate {type selfns win self} {
        if {$::callstate_fake ne ""} { return $::callstate_fake }
        ::callstate_real_state $type $selfns $win $self
    }
}
proc callstate_fake_uninstall {} {
    set ::callstate_fake ""
    if {[info commands ::callstate_real_state] eq ""} return
    rename ::tacky_storage::Snit_methodstate ""
    rename ::callstate_real_state ::tacky_storage::Snit_methodstate
}

set callstate_env {
    -setup {
        callstate_stub_tacky
        mockconn::install
        callstate_fake_install
        jlog configure -logproc {apply {{opts} {}}}
        lassign [callstate_dirs] cfg data cache
        tacky_type create ::t -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
    }
    -cleanup {
        catch {t destroy}
        callstate_fake_uninstall
        mockconn::uninstall
        catch {rename ::tacky {}}
        jlog configure -logproc ""
        file delete -force $cfg
    }
}

# An enabled account, its client bound and its session fresh.
proc callstate_account {jid} {
    t account add -acc $jid -password pw
    t account enable -acc $jid
    callstate_ready $jid
}

proc callstate_ready {jid} {
    set c [t client $jid]
    $c conn configure -bound-jid $jid/res
    $c conn fire_ready 0
    return $c
}

proc callstate_jmi {jid action sid from} {
    j message -from $from -to $jid/res -type chat {
        j $action -ns urn:xmpp:jingle-message:0 -id $sid {
            if {$action eq "propose"} {
                j description -ns urn:xmpp:jingle:apps:rtp:1 -media audio
            }
        }
    }
}

# The call rows of a chat in a full client, as {state sid}.
proc callstate_logged {jid peer} {
    set out {}
    foreach m [dict get [[t client $jid] message messagestore get latest $peer] messages] {
        set c [dict get $m content]
        if {[dict get $c type] ne "call"} continue
        lappend out [list [dict get $c state] [dict get $c sid]]
    }
    return $out
}

proc callstate_tiers {args} {
    lmap jid $args { [t client $jid] tier }
}

# The ledger as tacky_type holds it: one list of {chat call at} an account.
proc callstate_ledger_rows {} {
    foreach v [t info vars] {
        if {[string match *::CallLedger $v]} { return [dict values [set $v]] }
    }
    error "no CallLedger"
}

# -- The backend over a stand-in state ----------------------------------------

test callstate-call-state-builds-call-tier-clients \
    {in `call` a client is built for the call tier: no message module, a store of its own keyed with 32 random bytes, and no <jid>.aps touched} \
    {*}$callstate_env -body {
        set ::callstate_fake call
        t account add -acc alice@example.com -password pw
        set c [t client alice@example.com]
        set path [[$c store] cget -path]
        list [$c tier] [$c has message] [string match */tacky-call-*.aps $path] \
            [string length [$c cget -rawkey]] \
            [file exists [file join $data alice@example.com.aps]]
    } -result {call 0 1 32 0}

test callstate-unlocked-builds-full-clients {out of `call` a client is built full over its own <jid>.aps, as before} \
    {*}$callstate_env -body {
        t account add -acc alice@example.com -password pw
        set c [t client alice@example.com]
        list [$c tier] [$c has message] [file tail [[$c store] cget -path]]
    } -result {full 1 alice@example.com.aps}

test callstate-promote-rebuilds-idle-clients-at-once \
    {PromoteClients rebuilds every call-tier client with no call full and connects the enabled ones; a disabled account's client is rebuilt without a dial} \
    {*}$callstate_env -body {
        set ::callstate_fake call
        callstate_account alice@example.com
        callstate_account bob@example.com
        t account add -acc carol@example.com -password pw
        t client carol@example.com
        set before [callstate_tiers alice@example.com bob@example.com carol@example.com]
        set ::callstate_fake unlocked
        t PromoteClients
        list $before [callstate_tiers alice@example.com bob@example.com carol@example.com] \
            [[t client alice@example.com] conn get_connects] \
            [[t client carol@example.com] conn get_connects]
    } -result {{call call call} {full full full} 1 0}

test callstate-promote-builds-an-enabled-account-with-no-client \
    {an enabled account with no client yet is built full and connected by PromoteClients} \
    {*}$callstate_env -body {
        set ::callstate_fake call
        callstate_account alice@example.com
        t DisconnectAllAccounts
        set ::callstate_fake unlocked
        t PromoteClients
        set c t.client(alice@example.com)
        list [expr {[info commands $c] ne ""}] [$c tier] [$c conn get_connects]
    } -result {1 full 1}

test callstate-promote-waits-for-a-live-call \
    {an account with a call up keeps its call-tier session through the unlock, the others are full at once, and it is built full once its call has ended} \
    {*}$callstate_env -body {
        set ::callstate_fake call
        callstate_account alice@example.com
        set bob [callstate_account bob@example.com]
        $bob conn feed [callstate_jmi bob@example.com propose tk-p1 peer@example.com/phone]
        set ::callstate_fake unlocked
        t PromoteClients
        set during [list [callstate_tiers alice@example.com bob@example.com] \
            [expr {[info commands $bob] ne ""}] [$bob calls live_count]]
        $bob calls reject -sid tk-p1
        # Promoted from the event loop, not from inside the call's own <Ended>.
        set inEmit [expr {[info commands $bob] ne "" && [$bob tier] eq "call"}]
        update idletasks
        list $during $inEmit [callstate_tiers alice@example.com bob@example.com] \
            [callstate_logged bob@example.com peer@example.com]
    } -result {{{full call} 1 1} 1 {full full} {{declined tk-p1}}}

test callstate-promote-waits-for-every-call-to-end \
    {a client with a second call still up after the first ended stays on its call-tier session} \
    {*}$callstate_env -body {
        set ::callstate_fake call
        set bob [callstate_account bob@example.com]
        $bob conn feed [callstate_jmi bob@example.com propose tk-p2 peer@example.com/phone]
        set out [$bob calls start -to carol@example.com]
        set ::callstate_fake unlocked
        t PromoteClients
        $bob calls reject -sid tk-p2
        update idletasks
        set first [$bob tier]
        $bob calls hangup -sid $out
        update idletasks
        list $first [callstate_tiers bob@example.com] \
            [lsort [lmap r [callstate_logged bob@example.com peer@example.com] { lindex $r 0 }]] \
            [callstate_logged bob@example.com carol@example.com]
    } -match glob -result {call full declined {{unanswered tk-*}}}

test callstate-ledger-survives-a-lock \
    {a call the call tier missed is kept across a lock and written, at the time it ended, by the account's next full client} \
    {*}$callstate_env -body {
        set ::callstate_fake call
        set bob [callstate_account bob@example.com]
        $bob conn feed [callstate_jmi bob@example.com propose tk-l1 peer@example.com/phone]
        $bob conn feed [callstate_jmi bob@example.com retract tk-l1 peer@example.com/phone]
        set ended [clock microseconds]
        # What storage lock does to the clients.
        t DisconnectAllAccounts
        after 20
        set ::callstate_fake unlocked
        set full [t client bob@example.com]
        set rows [dict get [$full message messagestore get latest peer@example.com] messages]
        set again [t client bob@example.com]
        list [$full tier] [callstate_logged bob@example.com peer@example.com] \
            [expr {[dict get [lindex $rows 0] timestamp] <= $ended}] \
            [llength [callstate_logged bob@example.com peer@example.com]]
    } -result {full {{missed tk-l1}} 1 1}

test callstate-ledger-is-per-account \
    {a record goes to its own account's history and nobody else's} \
    {*}$callstate_env -body {
        set ::callstate_fake call
        callstate_account alice@example.com
        set bob [callstate_account bob@example.com]
        $bob conn feed [callstate_jmi bob@example.com propose tk-l2 peer@example.com/phone]
        $bob calls reject -sid tk-l2
        set ::callstate_fake unlocked
        t PromoteClients
        list [callstate_logged alice@example.com peer@example.com] \
            [callstate_logged bob@example.com peer@example.com]
    } -result {{} {{declined tk-l2}}}

test callstate-ledger-is-bounded \
    {at most CALL_LEDGER_MAX records an account are kept, the newest} \
    {*}$callstate_env -body {
        for {set i 0} {$i < 105} {incr i} {
            t NoteCallRecord bob@example.com peer@example.com \
                [dict create state missed direction in duration_ms 0 video 0 sid tk-b$i reason ""]
        }
        t account add -acc bob@example.com -password pw
        set rows [[t client bob@example.com] message call_history -limit 500]
        list [llength $rows] [dict get [lindex $rows 0] content sid] \
            [dict get [lindex $rows end] content sid]
    } -result {100 tk-b104 tk-b5}

test callstate-disconnect-drops-a-waiting-promotion \
    {a lock while a promotion waits on a call drops it and keeps the call the lock ended for the history; after the next unlock the promotion waits on the new client's call and happens when it ends} \
    {*}$callstate_env -body {
        set ::callstate_fake call
        set bob [callstate_account bob@example.com]
        $bob conn feed [callstate_jmi bob@example.com propose tk-d1 peer@example.com/phone]
        set ::callstate_fake unlocked
        t PromoteClients
        set ::callstate_fake locked
        t DisconnectAllAccounts
        update idletasks
        set kept [lmap r [lindex [callstate_ledger_rows] 0] { dict get [lindex $r 1] state }]
        set ::callstate_fake call
        set bob [callstate_ready bob@example.com]
        $bob conn feed [callstate_jmi bob@example.com propose tk-d2 peer@example.com/phone]
        set ::callstate_fake unlocked
        t PromoteClients
        set during [$bob tier]
        $bob calls reject -sid tk-d2
        update idletasks
        list $kept $during [callstate_tiers bob@example.com] \
            [callstate_logged bob@example.com peer@example.com]
    } -result {declined call full {{declined tk-d1} {declined tk-d2}}}

test callstate-call-tier-store-is-keyed \
    {the file a call-tier client's store lives in is keyed -- opened without its key it is not a database -- and goes with the client} \
    {*}$callstate_env -body {
        set ::callstate_fake call
        set c [callstate_account bob@example.com]
        set db [[$c store] db]
        set file [$db eval {PRAGMA database_list}]
        set path [lindex $file 2]
        $c setting set -key probe -value secret-words
        sqlite3 ::callstate_peek $path
        set err [catch {::callstate_peek eval {SELECT count(*) FROM sqlite_master}} msg]
        ::callstate_peek close
        set out [list [file exists $path] $err $msg]
        t DisconnectAllAccounts
        lappend out [llength [glob -nocomplain $path*]]
    } -result {1 1 {file is not a database} 0}

# -- With the storage module's split (libtacky-tiers) ------------------------

set tiers_env {
    -setup {
        callstate_stub_tacky
        mockconn::install
        jlog configure -logproc {apply {{opts} {}}}
        lassign [callstate_dirs] cfg data cache
        tacky_type create ::t -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        set K1 [::tacky::core::keyring::random 32]
        set K2 [::tacky::core::keyring::random 32]
        callstate_account alice@example.com
        callstate_account bob@example.com
        t storage encrypt -passphrase hunter2
        t storage split -passphrase hunter2 -mainKey $K2
        t storage set_device_key -key $K1 -mainKey $K2
        t storage lock
    }
    -cleanup {
        catch {t destroy}
        mockconn::uninstall
        catch {rename ::tacky {}}
        jlog configure -logproc ""
        file delete -force $cfg
    }
}

test callstate-tiers-device-key-opens-the-call-tier \
    {unlock -key K1 on a split store leaves it in `call`, and every account's client is a call-tier one with no message module} \
    -constraints tiersStorage {*}$tiers_env -body {
        t storage unlock -key $K1
        list [t storage state] [callstate_tiers alice@example.com bob@example.com] \
            [[t client alice@example.com] has message]
    } -result {call {call call} 0}

test callstate-tiers-main-key-promotes \
    {unlock -mainKey K2 from `call` promotes the idle account at once and the one on a call when it ends, and the call's row is in its history} \
    -constraints tiersStorage {*}$tiers_env -body {
        t storage unlock -key $K1
        set bob [callstate_ready bob@example.com]
        $bob conn feed [callstate_jmi bob@example.com propose tk-s1 peer@example.com/phone]
        t storage unlock -mainKey $K2
        set during [list [t storage state] [callstate_tiers alice@example.com bob@example.com]]
        $bob calls reject -sid tk-s1
        update idletasks
        list $during [callstate_tiers alice@example.com bob@example.com] \
            [callstate_logged bob@example.com peer@example.com]
    } -result {{unlocked {full call}} {full full} {{declined tk-s1}}}

test callstate-tiers-lock-from-call-destroys-the-call-clients \
    {storage lock from `call` destroys the call-tier clients and leaves the store locked} \
    -constraints tiersStorage {*}$tiers_env -body {
        t storage unlock -key $K1
        set a [t client alice@example.com]
        t storage lock
        list [t storage state] [expr {[info commands $a] eq ""}]
    } -result {locked 1}
