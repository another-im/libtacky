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
# `unlock -key` into `call`, `unlock -mainKey`): the real store, split,
# opened by K1 and then by K2.
package require tcltest
namespace import ::tcltest::*
package require tacky::driver
package require tacky::xmpp::client
package require tacky::mockconn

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
    {*}$tiers_env -body {
        t storage unlock -key $K1
        list [t storage state] [callstate_tiers alice@example.com bob@example.com] \
            [[t client alice@example.com] has message]
    } -result {call {call call} 0}

test callstate-tiers-main-key-promotes \
    {unlock -mainKey K2 from `call` promotes the idle account at once and the one on a call when it ends, and the call's row is in its history} \
    {*}$tiers_env -body {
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
    {*}$tiers_env -body {
        t storage unlock -key $K1
        set a [t client alice@example.com]
        t storage lock
        list [t storage state] [expr {[info commands $a] eq ""}]
    } -result {locked 1}

# -- Closing the main tier again (`storage close_main`, 2026-10-25) ------------
#
# The host drops the main tier's key when the device locks: the clients go
# back to their call tier, and what comes meanwhile is sealed in accounts.db
# (modules/callinbox.tcl) for the next full client to file.

# What tacky_type emits, kept as {module event args...}.
proc closetest_capture {} {
    set ::closetest_events {}
    catch {rename ::tacky {}}
    proc ::tacky {verb args} {
        if {$verb eq "emit"} { lappend ::closetest_events $args }
    }
}

proc closetest_events {module event} {
    set out {}
    foreach e $::closetest_events {
        if {[lindex $e 0] eq $module && [lindex $e 1] eq $event} {
            lappend out [lrange $e 2 end]
        }
    }
    return $out
}

proc closetest_chat {to from id body} {
    j message -from $from -to $to/res -type chat -id $id { j body -body $body }
}

# The rows of a chat in the account's full client, as {body timestamp
# remote_status}.
proc closetest_rows {jid peer} {
    set out {}
    foreach m [[t client $jid] message messagestore rows $peer] {
        lappend out [list [dict get $m body] [dict get $m timestamp] [dict get $m remote_status]]
    }
    return $out
}

# The suites' peers are strangers to the roster; the stranger rule
# (message.tcl StrangerBlocked) would drop them before the history.
proc closetest_open {K1 K2} {
    t storage unlock -key $K1 -mainKey $K2
    t setting set -key messages_from_strangers -value 1
}

# A close waiting on a call looks again at once in this suite.
set ::tacky_storage::CLOSE_MAIN_RETRY_MS 10

proc closetest_inbox {jid} {
    ::tacky::callinbox::count [t storage store] $jid
}

test closemain-closes-the-main-tier-and-rebuilds-call-clients \
    {close_main from unlocked drops the main key, leaves the store in call, emits <Locked> -reason main and builds every enabled account again in its call tier, connected} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        set a [callstate_ready alice@example.com]
        set before [list [t storage state] [callstate_tiers alice@example.com bob@example.com]]
        closetest_capture
        set r [t storage close_main]
        list $before $r [t storage state] [t storage status] [dict get [t storage lock_info] tier] \
            [string length [t storage rawkey]] [expr {[t storage callkey] ne ""}] \
            [callstate_tiers alice@example.com bob@example.com] \
            [[t client alice@example.com] conn get_connects] \
            [closetest_events storage <Locked>]
    } -result {{unlocked {full full}} {closed 1 pending {}} call call call 0 1 {call call} 1 {{-reason main}}}

test closemain-from-call-is-done-and-refused-elsewhere \
    {close_main from call answers closed; on a locked store it is refused, and on a store that is not split too} \
    {*}$tiers_env -body {
        set locked [catch {t storage close_main} e1]
        t storage unlock -key $K1
        set fromCall [t storage close_main]
        list $locked $e1 $fromCall
    } -result {1 {storage is not unlocked} {closed 1 pending {}}}

test closemain-refused-on-a-store-not-split \
    {a store that was never split has no tier to keep: close_main is refused and nothing changes} \
    {*}$callstate_env -body {
        t storage encrypt -passphrase pw
        list [catch {t storage close_main} err] $err [t storage state]
    } -result {1 {storage is not split} unlocked}

test closemain-waits-for-a-live-call \
    {with a call ringing close_main answers pending call and closes by itself once the call has ended} \
    {*}$tiers_env -body {
        set ::tacky_storage::CLOSE_MAIN_RETRY_MS 10
        closetest_open $K1 $K2
        set a [callstate_ready alice@example.com]
        set sid [$a calls start -to carol@example.com]
        set r [t storage close_main]
        set during [list [t storage state] [t storage closeMainPending] [$a tier]]
        $a calls hangup -sid $sid
        after 60
        update
        list $r $during [t storage state] [t storage closeMainPending] \
            [callstate_tiers alice@example.com]
    } -result {{closed 0 pending call} {unlocked 1 full} call 0 call}

test closemain-waits-for-a-transfer \
    {a file on its way keeps the main tier open: close_main answers pending transfer} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        set a [callstate_ready alice@example.com]
        set id [$a file NewTransfer upload https://upload.example.com/x]
        set r [t storage close_main]
        set st [t storage state]
        t storage close_main -cancel 1
        list $r $st [t storage closeMainPending]
    } -result {{closed 0 pending transfer} unlocked 0}

test closemain-cancel-and-unlock-drop-a-waiting-close \
    {close_main -cancel 1 drops a close waiting on a call, and the store stays unlocked after the call ends} \
    {*}$tiers_env -body {
        set ::tacky_storage::CLOSE_MAIN_RETRY_MS 10
        closetest_open $K1 $K2
        set a [callstate_ready alice@example.com]
        set sid [$a calls start -to carol@example.com]
        t storage close_main
        set c [t storage close_main -cancel 1]
        $a calls hangup -sid $sid
        after 60
        update
        list $c [t storage closeMainPending] [t storage state]
    } -result {{closed 0 pending {}} 0 unlocked}

test closemain-a-message-in-the-call-tier-is-sealed-and-filed-after-the-unlock \
    {a chat message to the call tier is sealed into accounts.db before anything acks it, unreadable there, told as notify <Sealed>, and filed into the history at its arrival once the main tier opens; the rows go} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        callstate_ready alice@example.com
        t storage close_main
        closetest_capture
        set c [callstate_ready alice@example.com]
        set durables [$c conn get_durables]
        set t0 [clock microseconds]
        $c conn feed [closetest_chat alice@example.com peer@example.com/phone m1 "sealed words"]
        set t1 [clock microseconds]
        # Committed in the frame that handled it: the ack (Durable) only runs
        # from the event loop, after.
        set rows [::tacky::callinbox::rows [t storage store] alice@example.com]
        set acked [expr {[$c conn get_durables] - $durables}]
        set clear [expr {[string first "sealed words" [lindex $rows 1]] >= 0}]
        set notices [closetest_events notify <Sealed>]
        after 20
        t storage unlock -mainKey $K2
        callstate_ready alice@example.com
        set filed [closetest_rows alice@example.com peer@example.com]
        lassign [lindex $filed 0] body ts
        list [expr {[llength $rows] / 2}] $acked $clear $notices \
            [llength $filed] $body [expr {$ts >= $t0 && $ts <= $t1}] \
            [closetest_inbox alice@example.com]
    } -match glob -result {1 0 0 {{-acc alice@example.com -chat peer@example.com -nick {} -kind chat -encrypted 0 -timestamp *}} 1 {sealed words} 1 0}

test closemain-a-peer-stamped-message-in-the-call-tier-misdates-nothing \
    {AUDIT 2026-10-25 #6: a sealed message carrying the peer's own <delay/> is filed at its arrival like the rest, and the replay leaves the offline window open, so the next sealed message is filed at its arrival too, not at the unlock} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        callstate_ready alice@example.com
        t storage close_main
        closetest_capture
        set c [callstate_ready alice@example.com]
        set t0 [clock microseconds]
        $c conn feed [j message -from peer@example.com/phone -to alice@example.com/res -type chat -id m1 {
            j body -body "backfilled"
            j delay -ns urn:xmpp:delay -from peer@example.com -stamp 2020-01-01T00:00:00Z
        }]
        $c conn feed [closetest_chat alice@example.com peer@example.com/phone m2 "after it"]
        set t1 [clock microseconds]
        after 20
        t storage unlock -mainKey $K2
        callstate_ready alice@example.com
        lmap r [closetest_rows alice@example.com peer@example.com] {
            lassign $r body ts
            list $body [expr {$ts >= $t0 && $ts <= $t1}]
        }
    } -result {{backfilled 1} {{after it} 1}}

test closemain-the-replay-stamp-goes-first-unless-ours-is-there \
    {AUDIT 2026-10-25 #6: callinbox stamped puts our domain's <delay/> first beside a peer's, and adds none when our domain or our own bare JID stamped the stanza} \
    -body {
        set peer [j message -from p@x.example/r { j delay -ns urn:xmpp:delay -from p@x.example -stamp 2020-01-01T00:00:00Z }]
        set srv [j message -from p@x.example/r { j delay -ns urn:xmpp:delay -from Example.com -stamp 2020-01-01T00:00:00Z }]
        set own [j message -from p@x.example/r { j delay -ns urn:xmpp:delay -from alice@example.com -stamp 2020-01-01T00:00:00Z }]
        list [lmap d [xsearch [::tacky::callinbox::stamped $peer 1000000 example.com alice@example.com] delay -ns urn:xmpp:delay] {
                xsearch $d -get @from }] \
            [llength [xsearch [::tacky::callinbox::stamped $srv 1000000 example.com alice@example.com] delay -ns urn:xmpp:delay]] \
            [llength [xsearch [::tacky::callinbox::stamped $own 1000000 example.com alice@example.com] delay -ns urn:xmpp:delay]]
    } -result {{example.com p@x.example} 1 1}

test closemain-a-receipt-in-the-call-tier-moves-the-sent-message \
    {a delivery receipt the call tier kept marks our send delivered once the main tier opens, and tells no notice} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        callstate_ready alice@example.com
        t message send -acc alice@example.com -chat peer@example.com -body hi
        set oid [dict get [lindex [[t client alice@example.com] message messagestore rows peer@example.com] 0] own_id]
        t storage close_main
        closetest_capture
        set c [callstate_ready alice@example.com]
        $c conn feed [j message -type chat -from peer@example.com/phone -to alice@example.com/res {
            j received -ns urn:xmpp:receipts -id $oid
        }]
        set kept [closetest_inbox alice@example.com]
        t storage unlock -mainKey $K2
        callstate_ready alice@example.com
        list $kept [closetest_events notify <Sealed>] \
            [lindex [lindex [closetest_rows alice@example.com peer@example.com] 0] 2]
    } -result {1 {} delivered}

test closemain-our-own-sent-carbon-is-kept-but-tells-nothing \
    {a carbon of our own send from another device is kept and filed, with no notice} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        callstate_ready alice@example.com
        t storage close_main
        closetest_capture
        set c [callstate_ready alice@example.com]
        $c conn feed [j message -from alice@example.com -to alice@example.com/res {
            j sent -ns urn:xmpp:carbons:2 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j message -from alice@example.com/laptop -to peer@example.com -type chat -id cs1 {
                        j body -body "from my laptop"
                    }
                }
            }
        }]
        set kept [closetest_inbox alice@example.com]
        t storage unlock -mainKey $K2
        callstate_ready alice@example.com
        list $kept [closetest_events notify <Sealed>] \
            [lmap r [closetest_rows alice@example.com peer@example.com] { lindex $r 0 }]
    } -result {1 {} {{from my laptop}}}

test closemain-close-and-open-again-and-again \
    {close_main and unlock -mainKey cycle: each spell's message is kept and filed, in order} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        callstate_ready alice@example.com
        set out {}
        foreach n {1 2 3} {
            lappend out [dict get [t storage close_main] closed]
            set c [callstate_ready alice@example.com]
            $c conn feed [closetest_chat alice@example.com peer@example.com/phone c$n "spell $n"]
            after 2
            t storage unlock -mainKey $K2
            lappend out [lindex [callstate_tiers alice@example.com] 0]
            callstate_ready alice@example.com
        }
        list $out [lmap r [closetest_rows alice@example.com peer@example.com] { lindex $r 0 }] \
            [closetest_inbox alice@example.com]
    } -result {{1 full 1 full 1 full} {{spell 1} {spell 2} {spell 3}} 0}

test closemain-without-an-inbox-key-the-call-tier-drops-as-before \
    {an account with no public key in accounts.db has its message dropped, as before the inbox, and nothing is told} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        callstate_ready alice@example.com
        t storage close_main
        set cs [t storage store]
        $cs commit [list [::tacky::core::storage::op_module_delete \
            [$cs account_find alice@example.com] callinbox pub]]
        closetest_capture
        set c [callstate_ready alice@example.com]
        $c conn feed [closetest_chat alice@example.com peer@example.com/phone k1 "lost"]
        list [closetest_inbox alice@example.com] [closetest_events notify <Sealed>]
    } -result {0 {}}

test closemain-the-inbox-cap-drops-past-it \
    {past MAX_ROWS the call tier drops as before; the rows below the cap are kept} \
    {*}$tiers_env -body {
        set ::tacky::callinbox::MAX_ROWS 2
        closetest_open $K1 $K2
        callstate_ready alice@example.com
        t storage close_main
        set c [callstate_ready alice@example.com]
        foreach n {1 2 3} {
            $c conn feed [closetest_chat alice@example.com peer@example.com/phone q$n "n$n"]
        }
        set kept [closetest_inbox alice@example.com]
        set ::tacky::callinbox::MAX_ROWS 50000
        t storage unlock -mainKey $K2
        callstate_ready alice@example.com
        list $kept [lmap r [closetest_rows alice@example.com peer@example.com] { lindex $r 0 }]
    } -result {2 {n1 n2}}

test closemain-a-row-at-or-below-the-done-mark-is-only-deleted \
    {rows a crashed replay committed but did not delete are not filed twice} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        callstate_ready alice@example.com
        t storage close_main
        set c [callstate_ready alice@example.com]
        $c conn feed [closetest_chat alice@example.com peer@example.com/phone d1 "once"]
        set rows [::tacky::callinbox::rows [t storage store] alice@example.com]
        t storage unlock -mainKey $K2
        callstate_ready alice@example.com
        # The rows put back as if the delete had not happened.
        set cs [t storage store]
        set acc [$cs account_find alice@example.com]
        $cs commit [list [::tacky::core::storage::op_module_put $acc callinbox [lindex $rows 0] [lindex $rows 1]]]
        [t client alice@example.com] CallInboxReplay
        list [lmap r [closetest_rows alice@example.com peer@example.com] { lindex $r 0 }] \
            [closetest_inbox alice@example.com]
    } -result {once 0}

# A commit inside a replayed batch (a message of ours a row's handling
# writes, an OMEMO heartbeat: write settles the burst) fails and rolls the
# rows filed so far back: the batch stops, the rows stay in accounts.db and
# the next replay files them (the audit of 2026-10-26 #6).
test closemain-a-commit-failing-inside-a-replay-keeps-the-rows \
    {a write failing its commit in the middle of a call-inbox replay leaves every row of the batch in accounts.db; the next stream's replay files them all} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        set ::cbt_c [callstate_ready alice@example.com]
        set cs [t storage store]
        foreach n {1 2 3} {
            ::tacky::callinbox::seal $cs alice@example.com \
                [closetest_chat alice@example.com peer@example.com/phone r$n "r$n"] [clock microseconds]
        }
        set ::cbt_n 0
        $::cbt_c bus subscribe ::cbt message:<New> {apply {{args} {
            if {[incr ::cbt_n] != 2} return
            set db [[$::cbt_c store] db]
            $db commit_hook {expr 1}
            catch {$::cbt_c write [j message -to peer@example.com/phone -type chat { j body -body reply }]}
            $db commit_hook {}
        }}}
        $::cbt_c CallInboxReplay
        $::cbt_c bus unsubscribe ::cbt
        set first [list [lmap r [closetest_rows alice@example.com peer@example.com] { lindex $r 0 }] \
            [closetest_inbox alice@example.com]]
        # The next stream (a resume here) replays again.
        $::cbt_c conn fire_ready 1
        unset ::cbt_c ::cbt_n
        list $first [lmap r [closetest_rows alice@example.com peer@example.com] { lindex $r 0 }] \
            [closetest_inbox alice@example.com]
    } -result {{{} 3} {r1 r2 r3} 0}

test closemain-what-a-sealed-message-tells \
    {notify <Sealed> is told of a 1:1, a room's private message and a room's message with a body or an encrypted payload, and of nothing else} \
    -body {
        set own alice@example.com/res
        set cases [list \
            [j message -from Bob@Example.com/phone -type chat { j body -body hi }] {} \
            [j message -from room@muc.example.com/Ann -type chat {
                j body -body psst
                j x -ns http://jabber.org/protocol/muc#user
            }] {} \
            [j message -from room@muc.example.com/Ann -type groupchat { j body -body all }] {} \
            [j message -from bob@example.com/phone -type chat {
                j encrypted -ns eu.siacs.conversations.axolotl { j header -sid 1; j payload -body AAAA }
            }] {} \
            [j message -from bob@example.com/phone -type chat {
                j encrypted -ns urn:xmpp:omemo:2 { j header -sid 1 }
            }] {} \
            [j message -from bob@example.com/phone -type chat { j received -ns urn:xmpp:receipts -id x }] {} \
            [j message -from bob@example.com/phone -type chat { j composing -ns http://jabber.org/protocol/chatstates }] {} \
            [j message -from bob@example.com/phone -type headline { j body -body ad }] {} \
            [j message -from alice@example.com -type chat { j body -body mine }] {} \
            [j message -from bob@example.com/phone -type chat { j body -body copy }] sent]
        lmap {m carbon} $cases { ::tacky::callinbox::notice $m $own $carbon }
    } -result [list \
        {chat bob@example.com nick {} kind chat encrypted 0 silent 0} \
        {chat room@muc.example.com nick Ann kind pm encrypted 0 silent 0} \
        {chat room@muc.example.com nick Ann kind groupchat encrypted 0 silent 0} \
        {chat bob@example.com nick {} kind chat encrypted 1 silent 0} \
        {} {} {} {} {} {}]

test closemain-a-sealed-silent-message-says-so \
    {notify <Sealed> says a message came with the silent marker, urn:tacky:silent:0 or XEP-0334's proposed <no-notify/>, beside its payload} \
    -body {
        set own alice@example.com/res
        lmap m [list \
            [j message -from bob@example.com/phone -type chat {
                j body -body hush
                j silent -ns urn:tacky:silent:0
            }] \
            [j message -from room@muc.example.com/Ann -type groupchat {
                j body -body hush
                j no-notify -ns urn:xmpp:hints
            }] \
            [j message -from bob@example.com/phone -type chat { j body -body loud }]] {
            dict get [::tacky::callinbox::notice $m $own ""] silent
        }
    } -result {1 1 0}
