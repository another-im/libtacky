# tacky_type in storage's `call` state (the two-tier store of 2026-10-20;
# tacky/xmpp/client/installation.tcl, "the call tier"): while accounts.db alone is
# open each account gets a call-tier client over a throwaway store, an
# unlock of the main tier promotes them -- at once, or once a call that is up
# has ended -- and the calls the call tier saw reach the history then.
#
# Two halves. The first runs the backend over a plaintext store whose
# `state` answers what a suite says (callstate_fake), so what tacky_type
# does with each state is proven on this tree alone. The second is the
# integration with the storage module's split (store/storage.tcl `split`,
# `unlock -key` into `call`, `unlock -mainKey`): the real store, split,
# opened by K1 and then by K2.
package require tcltest
namespace import ::tcltest::*
package require tacky::driver
package require tacky::xmpp::client
package require tacky::mockconn
package require tacky::testhelpers::mock
package require tacky::core::wire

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
    if {"state.real" in [info class methods ::tacky_storage -private]} return
    mock_rename ::tacky_storage state state.real
    mock_proc ::tacky_storage state {} {
        if {$::callstate_fake ne ""} { return $::callstate_fake }
        $self state.real
    }
}
proc callstate_fake_uninstall {} {
    set ::callstate_fake ""
    if {"state.real" ni [info class methods ::tacky_storage -private]} return
    mock_rename ::tacky_storage state {}
    mock_rename ::tacky_storage state.real state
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
        # The mock server reflects no presence: no gap query (accountwalk.tcl
        # AskGap), as in the fixtures (helpers.tcl).
        set ::tacky_message::GapCheck 0
    }
    -cleanup {
        catch {t destroy}
        callstate_fake_uninstall
        mockconn::uninstall
        catch {rename ::tacky {}}
        jlog configure -logproc ""
        set ::tacky_message::GapCheck 1
        file delete -force $cfg
    }
}

# An enabled account, its client bound and its session fresh.
proc callstate_account {jid} {
    t account add -acc $jid -password pw
    t account enable -acc $jid
    callstate_ready $jid
}

# BOUND is the bare JID the server binds, where it is not the account's own.
proc callstate_ready {jid {bound ""}} {
    set c [t client $jid]
    $c conn configure -bound-jid [expr {$bound eq "" ? $jid : $bound}]/res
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

test callstate-call-tier-store-in-the-cache-dir \
    {the call tier's throwaway store is made in the cache directory, so a system temporary directory the process may not write (an Android app's) does not stop the client} \
    {*}$callstate_env -body {
        set ::callstate_fake call
        set was [expr {[info exists ::env(TMPDIR)] ? $::env(TMPDIR) : ""}]
        set ::env(TMPDIR) [file join $cfg no-such-dir]
        try {
            t account add -acc alice@example.com -password pw
            set c [t client alice@example.com]
            set path [[$c store] cget -path]
        } finally {
            if {$was eq ""} { unset ::env(TMPDIR) } else { set ::env(TMPDIR) $was }
        }
        list [$c tier] [expr {[file dirname $path] eq $cache}] [string match tacky-call-*.aps [file tail $path]]
    } -result {call 1 1}

test callstate-call-tier-stores-a-crash-left-are-swept-at-start \
    {the throwaway stores (and their -wal/-shm) a killed process left in the cache directory, the call tier's and (since 1.3.0-rc1) an anonymous account's, are deleted when the next one takes the profile; other files stay (the review's E-L1, review GR M3)} \
    {*}$callstate_env -body {
        t destroy
        foreach f {tacky-call-abc.aps tacky-call-abc.aps-wal tacky-call-abc.aps-shm
                   tacky-guest-def.aps tacky-guest-def.aps-wal keep.bin} {
            close [open [file join $cache $f] w]
        }
        tacky_type create ::t -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        lsort [lmap f [glob -nocomplain -directory $cache -tails *] {
            if {![string match tacky-call-* $f] && ![string match tacky-guest-* $f]
                && $f ne "keep.bin"} continue
            set f
        }]
    } -result keep.bin

test callstate-http-scratch-files-a-crash-left-are-swept-at-start \
    {the scratch files of `http upload -data` a killed process left in the cache's http folder are deleted when the next one takes the profile; other files there and elsewhere stay, and so does a scratch file of a live process, whose profile no other can take} \
    {*}$callstate_env -body {
        set mine [t http Scratch secret]
        set second [list [catch {tacky_type create ::t2 -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache}] [file exists $mine]]
        t destroy
        foreach f {keep.bin http/keep.bin xfer_elsewhere} { close [open [file join $cache $f] w] }
        tacky_type create ::t -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        list $second [lsort [glob -nocomplain -directory [file join $cache http] -tails *]] \
            [file exists [file join $cache keep.bin]] [file exists [file join $cache xfer_elsewhere]]
    } -result {{1 1} keep.bin 1 1}

test callstate-unlocked-builds-full-clients {out of `call` a client is built full over its own <jid>.aps, as before} \
    {*}$callstate_env -body {
        t account add -acc alice@example.com -password pw
        set c [t client alice@example.com]
        list [$c tier] [$c has message] [file tail [[$c store] cget -path]]
    } -result {full 1 alice@example.com.aps}

# The page goes on asking while the tier switches under it (an Android
# log of 2026-11-08/09: the phone locked, `storage close_main` built the
# call tier, and the page's `chats hide` as it went out of sight, its
# `chats show` and `avatar visible` as it came back before the reopen, each
# reached a client with no chats or avatar module: snit's "delegates method
# ... to undefined component" in bgerror). The full client has both; what
# the call tier lacks is answered as such, and a notify for it is dropped.
test callstate-a-full-client-has-chats-and-avatar \
    {the client every start builds out of `call` has the chats and avatar modules, and `chats show` and `avatar visible` reach them} \
    {*}$callstate_env -body {
        t account add -acc alice@example.com -password pw
        set c [t client alice@example.com]
        list [$c tier] [$c has chats] [$c has avatar] \
            [catch {t chats show -acc alice@example.com -jid peer@example.com}] \
            [catch {t avatar visible -acc alice@example.com -jid peer@example.com}]
    } -result {full 1 1 0 0}

test callstate-a-notify-the-call-tier-cannot-take-is-dropped \
    {in `call` a tokenless frame for a module the call-tier client lacks (chats show, chats hide, avatar visible) is dropped with a log line, not raised into bgerror} \
    {*}$callstate_env -body {
        set ::callstate_fake call
        t account add -acc alice@example.com -password pw
        interp alias {} ::tacky::backend {} ::t
        set out {}
        try {
            foreach f {
                {["chats","hide",{"acc":"alice@example.com","jid":"peer@example.com"}]}
                {["chats","show",{"acc":"alice@example.com","jid":"peer@example.com"}]}
                {["avatar","visible",{"acc":"alice@example.com","jid":"alice@example.com"}]}
            } {
                lappend out [list [catch {::tacky::core::wire::dispatch $f} err] $err]
            }
        } finally {
            interp alias {} ::tacky::backend {}
        }
        list [[t client alice@example.com] tier] $out
    } -result {call {{0 {}} {0 {}} {0 {}}}}

test callstate-a-request-the-call-tier-cannot-take-is-refused-plainly \
    {in `call` a request for a module the call tier lacks is answered by its -onerror (the wire's token) with the reason, and a direct call raises it with errorcode TACKY TIER} \
    {*}$callstate_env -body {
        set ::callstate_fake call
        t account add -acc alice@example.com -password pw
        set ::callstate_err {}
        tacky_call ::t chats list -acc alice@example.com \
            -command {lappend ::callstate_err ok} \
            -onerror {lappend ::callstate_err}
        tacky_call ::t gateway resolve -acc alice@example.com -jid x@tg.example.com \
            -command {lappend ::callstate_err ok} \
            -onerror {lappend ::callstate_err}
        catch {t avatar visible -acc alice@example.com -jid peer@example.com} msg opts
        list $::callstate_err $msg [dict get $opts -errorcode]
    } -result {{{chats list: the main tier is closed (storage `call`): this account's client has no chats module until it opens} {gateway resolve: the main tier is closed (storage `call`): this account's client has no search module until it opens}} {avatar visible: the main tier is closed (storage `call`): this account's client has no avatar module until it opens} {TACKY TIER call avatar}}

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

test callstate-ledger-carries-the-settled-sids \
    {a call the call tier finished is settled in the full client it is promoted to, so the archive's propose read again on its walk never rings or logs it twice (r14 review M2)} \
    {*}$callstate_env -body {
        set ::callstate_fake call
        set bob [callstate_account bob@example.com]
        $bob conn feed [callstate_jmi bob@example.com propose tk-l9 peer@example.com/phone]
        $bob calls reject -sid tk-l9
        set ::callstate_fake unlocked
        t PromoteClients
        set full [t client bob@example.com]
        set settled 0
        foreach v [$full.calls record info vars] {
            if {[string match *::Settled $v]} { set settled [dict exists [set $v] tk-l9] }
        }
        list [$full tier] $settled [callstate_logged bob@example.com peer@example.com]
    } -result {full 1 {{declined tk-l9}}}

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

# A pin the user took (account trust_certificate) is the account's, in
# accounts.db: the client the next process builds for it dials with it, not
# only the one that was live when it was taken.
set CALLSTATE_PIN [join [lrepeat 32 AB] :]

test callstate-a-pin-reaches-the-dial-after-a-restart \
    {a pinned certificate is in the overrides of the client a new process builds and connects, as of the one it was taken on} \
    {*}$callstate_env -body {
        callstate_account alice@example.com
        t account trust_certificate -acc alice@example.com -host example.com -sha256 $::CALLSTATE_PIN
        set live [[t client alice@example.com] conn cget -tls-overrides]
        t destroy
        tacky_type create ::t -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        set c [t client alice@example.com]
        list [expr {$live eq [list [dict create host example.com sha256 $::CALLSTATE_PIN]]}] \
            [$c conn get_connects] [$c conn cget -tls-overrides]
    } -result [list 1 1 [list [dict create host example.com sha256 $CALLSTATE_PIN]]]

# account disconnect (since 1.3.0-rc1) is for this process alone: the
# next one connects the account again, while a disabled one stays off.
test callstate-disconnect-is-not-kept-across-a-restart \
    {an account disconnected is connected again by the next process; one disabled is not} \
    {*}$callstate_env -body {
        callstate_account alice@example.com
        callstate_account bob@example.com
        t account disconnect -acc alice@example.com
        t account disable -acc bob@example.com
        set held [list [t account disconnected -acc alice@example.com] [t account get -acc alice@example.com -field enabled]]
        t destroy
        tacky_type create ::t -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        list $held [t account disconnected -acc alice@example.com] \
            [[t client alice@example.com] conn get_connects] [[t client bob@example.com] conn get_connects]
    } -result {{1 1} 0 1 0}

test callstate-a-pin-reaches-the-call-tier \
    {a call-tier client dials with the account's pins, and the full client it is promoted to keeps them} \
    {*}$callstate_env -body {
        callstate_account alice@example.com
        t account trust_certificate -acc alice@example.com -host example.com -sha256 $::CALLSTATE_PIN
        t DisconnectAllAccounts
        set ::callstate_fake call
        t connect
        set call [t client alice@example.com]
        set out [list [$call tier] [$call conn cget -tls-overrides]]
        set ::callstate_fake unlocked
        t PromoteClients
        set full [t client alice@example.com]
        lappend out [$full tier] [$full conn cget -tls-overrides]
    } -result [list call [list [dict create host example.com sha256 $CALLSTATE_PIN]] \
        full [list [dict create host example.com sha256 $CALLSTATE_PIN]]]

# -- With the storage module's split (libtacky-tiers) ------------------------

set tiers_env {
    -setup {
        callstate_stub_tacky
        mockconn::install
        jlog configure -logproc {apply {{opts} {}}}
        lassign [callstate_dirs] cfg data cache
        tacky_type create ::t -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        set ::tacky_message::GapCheck 0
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
        set ::tacky_message::GapCheck 1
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

test callstate-tiers-a-call-under-another-bound-jid-is-in-the-history \
    {the server binds another JID than the account was added by: a call taken in the call tier is in the account's history all the same after the unlock} \
    {*}$tiers_env -body {
        t storage unlock -key $K1
        set bob [callstate_ready bob@example.com robert@example.com]
        $bob conn feed [callstate_jmi robert@example.com propose tk-s2 peer@example.com/phone]
        $bob calls reject -sid tk-s2
        t storage unlock -mainKey $K2
        list [callstate_tiers bob@example.com] [callstate_logged bob@example.com peer@example.com]
    } -result {full {{declined tk-s2}}}

test callstate-tiers-a-pin-is-read-in-the-call-tier \
    {a pin taken with both tiers open is in the dial of the call-tier client the device key opens, and of the full one the main key promotes it to} \
    {*}$tiers_env -body {
        t storage unlock -key $K1 -mainKey $K2
        t account trust_certificate -acc alice@example.com -host example.com -sha256 $::CALLSTATE_PIN
        t storage lock
        t storage unlock -key $K1
        set call [t client alice@example.com]
        set out [list [$call tier] [$call conn get_connects] [$call conn cget -tls-overrides]]
        t storage unlock -mainKey $K2
        set full [t client alice@example.com]
        lappend out [$full tier] [$full conn cget -tls-overrides]
    } -result [list call 1 [list [dict create host example.com sha256 $CALLSTATE_PIN]] \
        full [list [dict create host example.com sha256 $CALLSTATE_PIN]]]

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
# (notify/lockedinbox.tcl) for the next full client to file.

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
        list $before $r [t storage state] [t storage status] [dict get [t storage LockInfo] tier] \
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

foreach {what set unset} {
    "a Muji call with nobody else in it" {set Rooms(call@muc.example.com) {state announced}} {unset Rooms(call@muc.example.com)}
    "a call whose room we enter"         {set Calls(call@muc.example.com) {}}                {unset Calls(call@muc.example.com)}
    "a call being started"               {set Starting(peer@example.com) i1}                 {unset Starting(peer@example.com)}
} {
    test "closemain-waits-for-a-group-call [string map {{ } -} $what]" \
        "$what: no one-to-one leg stands for it, and the main tier stays open until it is over" \
        {*}$tiers_env -body {
            set ::tacky_storage::CLOSE_MAIN_RETRY_MS 10
            closetest_open $K1 $K2
            set a [callstate_ready alice@example.com]
            set ns [info object namespace $a.groupcall]
            namespace eval $ns $set
            set r [t storage close_main]
            set during [list [t storage state] [$a tier] [$a calls live_count] [$a groupcall live_count]]
            namespace eval $ns $unset
            after 60
            update
            list $r $during [t storage state] [callstate_tiers alice@example.com]
        } -result {{closed 0 pending call} {unlocked full 0 1} call call}
}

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
    } -match glob -result {1 0 0 {{-acc alice@example.com -chat peer@example.com -nick {} -name {} -kind chat -encrypted 0 -timestamp *}} 1 {sealed words} 1 0}

test closemain-a-message-under-another-bound-jid-is-sealed-and-filed \
    {the server binds another JID than the account was added by: a message to the call tier is sealed under the account and filed after the unlock, as any} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        callstate_ready alice@example.com alicia@example.com
        t storage close_main
        set c [callstate_ready alice@example.com alicia@example.com]
        $c conn feed [closetest_chat alicia@example.com peer@example.com/phone m1 "sealed words"]
        set kept [closetest_inbox alice@example.com]
        after 20
        t storage unlock -mainKey $K2
        callstate_ready alice@example.com alicia@example.com
        list $kept [lmap r [closetest_rows alice@example.com peer@example.com] { lindex $r 0 }] \
            [closetest_inbox alice@example.com]
    } -result {1 {{sealed words}} 0}

test closemain-a-mute-that-ends-behind-the-lock-is-over-at-the-unlock \
    {mutes that end while the main tier is closed are over once it opens (issue #149): a chat with no level of its own before has none and its entry in the store is a tombstone, one that was quiet is quiet again; what is told is the policy that holds, once a chat, never the mute} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        set c [callstate_ready alice@example.com]
        $c notify set -chat quiet@example.com -muted 0 -quiet 1
        $c chats mute -jid peer@example.com -until 60
        $c chats mute -jid quiet@example.com -until 60
        t storage close_main
        callstate_ready alice@example.com
        closetest_capture
        tacky::clock shift 3600000
        t storage unlock -mainKey $K2
        set c [callstate_ready alice@example.com]
        after 20
        update
        list [lsort [lmap e [closetest_events notify <Settings>] { lmap k {-jid -muted -quiet -until} { dict get $e $k } }]] \
            [lmap j {peer quiet} { set p [$c notify get -chat $j@example.com]; lmap k {muted quiet source} { dict get $p $k } }] \
            [lmap j {peer quiet} { dict get [[$c sync tier open] own_get mute/$j@example.com] del }]
    } -cleanup "tacky::clock thaw -drop\n[dict get $tiers_env -cleanup]" -result {{{peer@example.com 0 0 {}} {quiet@example.com 0 1 {}}} {{0 0 default} {0 1 own}} {1 0}}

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

test closemain-the-replay-stamp-is-our-arrival-not-a-written-one \
    {the audit of 2026-12-07, F3: a <delay/> naming our domain, or our bare JID on someone else's message, is anyone's to write: the replay files the stanza at our arrival, its stamp ours; our own account's own delay stays} \
    -body {
        set srv [j message -from p@x.example/r { j delay -ns urn:xmpp:delay -from example.com -stamp 2020-01-01T00:00:00Z }]
        set own [j message -from p@x.example/r { j delay -ns urn:xmpp:delay -from alice@example.com -stamp 2020-01-01T00:00:00Z }]
        set mine [j message -from alice@example.com/phone { j delay -ns urn:xmpp:delay -from alice@example.com -stamp 2020-01-01T00:00:00Z }]
        lmap m [list $srv $own $mine] {
            lmap d [xsearch [::tacky::callinbox::stamped $m 1000000 example.com alice@example.com] delay -ns urn:xmpp:delay] {
                list [xsearch $d -get @from] [xsearch $d -get @stamp] }
        }
    } -result {{{example.com 1970-01-01T00:00:01.000000Z}} {{example.com 1970-01-01T00:00:01.000000Z}} {{alice@example.com 2020-01-01T00:00:00Z}}}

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

test closemain-a-chat-read-on-another-device-is-told \
    {the call tier tells notify <SealedRead> for a chat our other device wrote in (a sent carbon), marked displayed (a sent carbon's <displayed/>) or set a XEP-0490 read position for, so a host withdraws what it told of it; the stanzas are kept all the same} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        callstate_ready alice@example.com
        t storage close_main
        closetest_capture
        set c [callstate_ready alice@example.com]
        $c conn feed [closetest_chat alice@example.com peer@example.com/phone m1 "hi"]
        $c conn feed [j message -from alice@example.com -to alice@example.com/res {
            j sent -ns urn:xmpp:carbons:2 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j message -from alice@example.com/laptop -to Peer@example.com/phone -type chat -id d1 {
                        j displayed -ns urn:xmpp:chat-markers:0 -id m1
                    }
                }
            }
        }]
        $c conn feed [j message -from alice@example.com -to alice@example.com/res {
            j sent -ns urn:xmpp:carbons:2 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j message -from alice@example.com/laptop -to peer@example.com -type chat -id cs1 {
                        j body -body "answered"
                    }
                }
            }
        }]
        $c conn feed [j message -from alice@example.com -to alice@example.com/res -type headline {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node urn:xmpp:mds:displayed:0 {
                    j item -id room@muc.example.com {
                        j displayed -ns urn:xmpp:mds:displayed:0
                    }
                }
            }
        }]
        list [closetest_inbox alice@example.com] \
            [lmap e [closetest_events notify <SealedRead>] { dict get $e -chat }] \
            [llength [closetest_events notify <Sealed>]]
    } -result {4 {peer@example.com peer@example.com room@muc.example.com} 1}

test closemain-what-says-a-chat-was-read \
    {read_by_us: our own send's carbon with a body, a payload or a <displayed/> marker names its chat, a XEP-0490 event from our account the chats its items name; a receipt, a chat state, a received carbon, a note to ourselves and anyone else's read position name none} \
    -body {
        set own alice@example.com/res
        set cases [list \
            [j message -from alice@example.com/laptop -to bob@example.com -type chat { j body -body hi }] sent \
            [j message -from alice@example.com/laptop -to room@muc.example.com/Ann -type chat {
                j encrypted -ns eu.siacs.conversations.axolotl { j header -sid 1; j payload -body AAAA }
            }] sent \
            [j message -from alice@example.com/laptop -to bob@example.com -type chat {
                j displayed -ns urn:xmpp:chat-markers:0 -id x
            }] sent \
            [j message -from alice@example.com/laptop -to bob@example.com -type chat {
                j received -ns urn:xmpp:receipts -id x
            }] sent \
            [j message -from alice@example.com/laptop -to bob@example.com -type chat {
                j active -ns http://jabber.org/protocol/chatstates
            }] sent \
            [j message -from alice@example.com/laptop -to alice@example.com -type chat { j body -body note }] sent \
            [j message -from bob@example.com/phone -to alice@example.com -type chat { j body -body hi }] received \
            [j message -from alice@example.com -type headline {
                j event -ns http://jabber.org/protocol/pubsub#event {
                    j items -node urn:xmpp:mds:displayed:0 {
                        j item -id Bob@Example.com
                        j item -id room@muc.example.com
                        j item -id bob@example.com
                    }
                }
            }] {} \
            [j message -from mallory@example.com -type headline {
                j event -ns http://jabber.org/protocol/pubsub#event {
                    j items -node urn:xmpp:mds:displayed:0 { j item -id bob@example.com }
                }
            }] {} \
            [j message -from alice@example.com -type headline {
                j event -ns http://jabber.org/protocol/pubsub#event {
                    j items -node urn:xmpp:bookmarks:1 { j item -id room@muc.example.com }
                }
            }] {} \
            [j message -from bob@example.com/phone -type chat {
                j displayed -ns urn:xmpp:chat-markers:0 -id x
            }] {}]
        lmap {m carbon} $cases { ::tacky::callinbox::read_by_us $m $own $carbon }
    } -result [list bob@example.com room@muc.example.com bob@example.com {} {} {} {} \
        {bob@example.com room@muc.example.com} {} {} {}]

# The owner's phone, 2026-12-22: owl's OMEMO 2 messages came while the
# messages were locked, and each was followed 70-80 ms later by the carbon
# of what the desktop sent back by itself -- a receipt sealed in an OMEMO 2
# envelope (XEP-0420), no body, since 1.3.4 with a <store/> hint (what
# SendMarker really writes: test_omemo_client.tcl) -- which read_by_us took for a
# message written there, so <SealedRead> withdrew the phone's notice of a
# message nobody had read.
test closemain-an-omemo2-signal-is-no-read \
    {read_by_us: an OMEMO 2 envelope our other device sent with no body beside it (a receipt, a marker, a chat state sealed inside) names no chat, a <store/> hint or not; one with a fallback body is a message of ours and names it} \
    -body {
        set own alice@example.com/res
        set signal [j message -from alice@example.com/laptop -to owl@example.com/web -type chat -id r1 {
            j encrypted -ns urn:xmpp:omemo:2 { j header -sid 1; j payload -body AAAA }
            j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:omemo:2
        }]
        set stored [j message -from alice@example.com/laptop -to owl@example.com -type chat -id m1 {
            j encrypted -ns urn:xmpp:omemo:2 { j header -sid 1; j payload -body AAAA }
            j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:omemo:2
            j store -ns urn:xmpp:hints
        }]
        set fallback [j message -from alice@example.com/laptop -to owl@example.com -type chat -id m2 {
            j encrypted -ns urn:xmpp:omemo:2 { j header -sid 1; j payload -body AAAA }
            j body -body "I sent you an OMEMO encrypted message"
        }]
        lmap m [list $signal $stored $fallback] { ::tacky::callinbox::read_by_us $m $own sent }
    } -result [list {} {} owl@example.com]

test closemain-an-omemo2-receipt-carbon-tells-no-read \
    {the call tier: a message told sealed, then the carbon of the receipt our other device sealed in OMEMO 2 for it: no notify <SealedRead>, the message's notice stays} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        callstate_ready alice@example.com
        t storage close_main
        closetest_capture
        set c [callstate_ready alice@example.com]
        $c conn feed [closetest_chat alice@example.com owl@example.com/web m1 "hi"]
        $c conn feed [j message -from alice@example.com -to alice@example.com/res -type chat {
            j sent -ns urn:xmpp:carbons:2 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j message -from alice@example.com/laptop -to owl@example.com/web -type chat -id r1 {
                        j origin-id -ns urn:xmpp:sid:0 -id r1
                        j encrypted -ns urn:xmpp:omemo:2 { j header -sid 1; j payload -body AAAA }
                        j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:omemo:2
                        j store -ns urn:xmpp:hints
                    }
                }
            }
        }]
        list [llength [closetest_events notify <Sealed>]] [llength [closetest_events notify <SealedRead>]]
    } -result {1 0}

# The call tier's last fetch of the XEP-0490 node (CallReadPointsAsk), or "".
proc readpts_ask {c} {
    set found ""
    foreach st [$c conn get_written] {
        if {[xsearch $st -get tag] eq "iq" && [xsearch $st pubsub -ns http://jabber.org/protocol/pubsub \
                items @node urn:xmpp:mds:displayed:0 -get node] ne ""} {
            set found $st
        }
    }
    return $found
}

# The node's answer to IQ: POINTS a list of {item stanza-id by}.
proc readpts_answer {c iq points} {
    $c conn feed [j iq -type result -id [dict get $iq attrs id] {
        j pubsub -ns http://jabber.org/protocol/pubsub {
            j items -node urn:xmpp:mds:displayed:0 {
                foreach {item sid by} $points {
                    j item -id $item {
                        j displayed -ns urn:xmpp:mds:displayed:0 {
                            j stanza-id -ns urn:xmpp:sid:0 -id $sid -by $by
                        }
                    }
                }
            }
        }
    }]
}

proc readpts_session {c} {
    $c conn clear
    callstate_ready [jid bare [$c cget -jid]]
    readpts_ask $c
}

test closemain-a-fresh-session-asks-where-the-chats-were-read \
    {at each <Ready> the call tier asks the XEP-0490 node, as the full tier does, and tells notify <SealedRead> for a chat whose read point moved since it last knew it, whose point is new since a whole answer, or, knowing nothing yet, names a message it told of (a room read on the desktop while this phone had no session); a point it cannot place, one unchanged, and a refused fetch tell nothing} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        callstate_ready alice@example.com
        t storage close_main
        set c [t client alice@example.com]
        set room room@muc.example.com
        set out {}
        # The first session: nothing known yet, nothing told.
        closetest_capture
        set iq [readpts_session $c]
        lappend out [expr {$iq ne ""}]
        readpts_answer $c $iq [list bob@example.com b1 alice@example.com]
        lappend out [closetest_events notify <SealedRead>]
        # A room message, told of; then the link goes and a fresh session comes.
        $c conn feed [j message -from $room/Ann -to alice@example.com/res -type groupchat -id g1 {
            j body -body "news"
            j stanza-id -ns urn:xmpp:sid:0 -id r1 -by $room
        }]
        lappend out [lmap e [closetest_events notify <Sealed>] { dict get $e -server_id }]
        closetest_capture
        readpts_answer $c [readpts_session $c] [list Room@muc.example.com r1 $room \
            bob@example.com b1 alice@example.com carol@example.com c1 alice@example.com]
        lappend out [lmap e [closetest_events notify <SealedRead>] { dict get $e -chat }]
        # Again: bob read further, the rest as it was.
        closetest_capture
        readpts_answer $c [readpts_session $c] [list $room r1 $room \
            bob@example.com b2 alice@example.com carol@example.com c1 alice@example.com]
        lappend out [lmap e [closetest_events notify <SealedRead>] { dict get $e -chat }]
        # A live event moves carol's point: the next answer naming it is no news.
        $c conn feed [j message -from alice@example.com -to alice@example.com/res -type headline {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node urn:xmpp:mds:displayed:0 {
                    j item -id carol@example.com {
                        j displayed -ns urn:xmpp:mds:displayed:0 {
                            j stanza-id -ns urn:xmpp:sid:0 -id c2 -by alice@example.com
                        }
                    }
                }
            }
        }]
        closetest_capture
        readpts_answer $c [readpts_session $c] [list $room r1 $room \
            bob@example.com b2 alice@example.com carol@example.com c2 alice@example.com]
        lappend out [closetest_events notify <SealedRead>]
        # A refused fetch.
        set iq [readpts_session $c]
        $c conn feed [j iq -type error -id [dict get $iq attrs id] {
            j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        lappend out [closetest_events notify <SealedRead>]
    } -result {1 {} r1 {room@muc.example.com carol@example.com} bob@example.com {} {}}

test closemain-the-call-tier-starts-from-what-the-full-client-knew \
    {the call tier compares its first fetch of the XEP-0490 node with the read points the full client knew as the main tier closed: a chat read on another device while the full client heard nothing of it (a point moved, or one the node had none for) is told as notify <SealedRead>, an unchanged one is not; a full client that never had the node answered hands nothing down, and that first fetch tells nothing} \
    {*}$tiers_env -body {
        set out {}
        foreach answered {1 0} {
            closetest_open $K1 $K2
            set a [callstate_ready alice@example.com]
            set iq [readpts_ask $a]
            if {$answered} {
                readpts_answer $a $iq [list room@muc.example.com r1 room@muc.example.com \
                    bob@example.com b1 alice@example.com]
            }
            t storage close_main
            set c [t client alice@example.com]
            closetest_capture
            # The stream went down at the lock and is bound afresh: the
            # desktop read the room further and carol's chat meanwhile.
            readpts_answer $c [readpts_session $c] [list room@muc.example.com r2 room@muc.example.com \
                bob@example.com b1 alice@example.com carol@example.com c1 alice@example.com]
            lappend out [lmap e [closetest_events notify <SealedRead>] { dict get $e -chat }]
            t storage lock
        }
        set out
    } -result {{room@muc.example.com carol@example.com} {}}

test closemain-the-read-points-a-node-names \
    {read_points: each item by its JID, a room's private chat keeping its resource, named by its bare chat, with the stanza-id it holds or none; our own account's item and an item that is no JID are left out} \
    -body {
        set items [list \
            [j item -id Bob@Example.com {
                j displayed -ns urn:xmpp:mds:displayed:0 { j stanza-id -ns urn:xmpp:sid:0 -id b1 -by alice@example.com }
            }] \
            [j item -id room@muc.example.com/Eve {
                j displayed -ns urn:xmpp:mds:displayed:0 { j stanza-id -ns urn:xmpp:sid:0 -id p1 -by alice@example.com }
            }] \
            [j item -id room@muc.example.com] \
            [j item -id alice@example.com] \
            [j item -id "not a jid@@"]]
        ::tacky::callinbox::read_points $items alice@example.com/res
    } -result {bob@example.com {chat bob@example.com sid b1} room@muc.example.com/Eve {chat room@muc.example.com sid p1} room@muc.example.com {chat room@muc.example.com sid {}}}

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
        {chat bob@example.com nick {} name {} kind chat encrypted 0 silent 0 id {} server_id {}} \
        {chat room@muc.example.com nick Ann name {} kind pm encrypted 0 silent 0 id {} server_id {}} \
        {chat room@muc.example.com nick Ann name {} kind groupchat encrypted 0 silent 0 id {} server_id {}} \
        {chat bob@example.com nick {} name {} kind chat encrypted 1 silent 0 id {} server_id {}} \
        {} {} {} {} {} {}]

# A receipt, marker or reaction sealed in OMEMO 2 (hints-0.md, #sealed-signals)
# is a payload with no body beside it: no notice, as mod_apush counts it;
# an OMEMO 2 message carries XEP-0384's fallback body and is told, its
# text hidden (issue 76). Under OMEMO 0.3 any payload is a message.
test closemain-a-sealed-signal-tells-nothing \
    {notify <Sealed> tells nothing of an OMEMO 2 payload with no body beside it (a sealed receipt, marker or reaction) and tells of one with XEP-0384's fallback body, encrypted; an OMEMO 0.3 payload with no body is still told} \
    -body {
        set own alice@example.com/res
        lmap m [list \
            [j message -from bob@example.com/phone -type chat {
                j encrypted -ns urn:xmpp:omemo:2 { j header -sid 1; j payload -body AAAA }
                j store -ns urn:xmpp:hints
                j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:omemo:2
            }] \
            [j message -from bob@example.com/phone -type chat {
                j encrypted -ns urn:xmpp:omemo:2 { j header -sid 1; j payload -body AAAA }
                j body -body "  "
            }] \
            [j message -from bob@example.com/phone -type chat {
                j encrypted -ns urn:xmpp:omemo:2 { j header -sid 1; j payload -body AAAA }
                j body -body "I sent you an OMEMO encrypted message but your client doesn't seem to support that."
            }] \
            [j message -from bob@example.com/phone -type chat {
                j encrypted -ns eu.siacs.conversations.axolotl { j header -sid 1; j payload -body AAAA }
            }]] {
            ::tacky::callinbox::notice $m $own ""
        }
    } -result [list {} {} \
        {chat bob@example.com nick {} name {} kind chat encrypted 1 silent 0 id {} server_id {}} \
        {chat bob@example.com nick {} name {} kind chat encrypted 1 silent 0 id {} server_id {}}]

# The roster's names are in the shut main tier: a sealed 1:1 message names
# its sender only by what it carries, XEP-0172's <nick/>, as a gateway's
# message does (tackygram: <id>@telegram.<domain> named "1332845929" on a
# locked phone, the owner's report of 2026-12-21). Nothing for a room's
# traffic, whose nick is the occupant's, nor for a secret chat's.
test closemain-a-sealed-chat-message-names-its-sender-by-its-nick \
    {notify <Sealed>'s name is a 1:1 message's XEP-0172 nick, trimmed and at most 256 characters; "" with none, and for a room's message, a room's private message and a secret chat's} \
    -body {
        set own alice@example.com/res
        set NS http://jabber.org/protocol/nick
        lmap m [list \
            [j message -from 1332845929@telegram.example.com -type chat -id tg-1332845929-77 {
                j body -body hi
                j nick -ns $NS -body "  Ivan Petrov  "
            }] \
            [j message -from bob@example.com/phone -type chat { j body -body hi }] \
            [j message -from bob@example.com/phone -type chat {
                j body -body hi
                j nick -ns $NS -body [string repeat x 300]
            }] \
            [j message -from room@muc.example.com/Ann -type groupchat {
                j body -body all
                j nick -ns $NS -body Annie
            }] \
            [j message -from room@muc.example.com/Ann -type chat {
                j body -body psst
                j x -ns http://jabber.org/protocol/muc#user
                j nick -ns $NS -body Annie
            }] \
            [j message -from bob@example.com/phone -type chat {
                j body -body "?OTR:AAMD"
                j nick -ns $NS -body Bob
            }]] {
            list [dict get [::tacky::callinbox::notice $m $own ""] kind] \
                [string range [dict get [::tacky::callinbox::notice $m $own ""] name] 0 20] \
                [string length [dict get [::tacky::callinbox::notice $m $own ""] name]]
        }
    } -result {{chat {Ivan Petrov} 11} {chat {} 0} {chat xxxxxxxxxxxxxxxxxxxxx 256} {groupchat {} 0} {pm {} 0} {secret {} 0}}

# The owner's report of 2026-12-21: a Telegram contact's message on a
# locked phone, then a second notice after the unlock. The host tells the
# two apart by the ids and the stamp: the unlock's <Notify> for the sealed
# message names the same ids and the same stamp as its <Sealed> did.
test closemain-a-gateways-sealed-message-is-the-unlocks-notify-by-ids-and-stamp \
    {a gateway's message (an id of its own, no origin-id, a <nick/>, our archive's stanza-id) kept by the call tier is told as <Sealed> with its name, the row the unlock files has the same id, server_id and timestamp, and is not told a second time by <Notify>} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        callstate_ready alice@example.com
        t setting set -key notify_delay_ms -value 0
        t storage close_main
        closetest_capture
        set c [callstate_ready alice@example.com]
        $c conn feed [j message -from 1332845929@telegram.example.com -to alice@example.com -type chat -id tg-1332845929-77 {
            j body -body "hello from telegram"
            j nick -ns http://jabber.org/protocol/nick -body "Ivan Petrov"
            j markable -ns urn:xmpp:chat-markers:0
            j stanza-id -ns urn:xmpp:sid:0 -by alice@example.com -id S77
        }]
        set sealed [lindex [closetest_events notify <Sealed>] 0]
        after 20
        t storage unlock -mainKey $K2
        callstate_ready alice@example.com
        set ::closetest_wait 0
        after 200 {set ::closetest_wait 1}
        vwait ::closetest_wait
        set row [lindex [lmap r [[t client alice@example.com] message messagestore rows 1332845929@telegram.example.com] {
            if {[dict get $r kind] ne "message"} continue
            set r
        }] end]
        list [dict get $sealed -name] [llength [closetest_events notify <Notify>]] \
            [expr {[dict get $sealed -id] eq [dict get $row origin_id]}] \
            [expr {[dict get $sealed -server_id] eq [dict get $row server_id]}] \
            [expr {[dict get $sealed -timestamp] == [dict get $row timestamp]}] \
            [dict get $row origin_id] [dict get $row server_id]
    } -result {{Ivan Petrov} 0 1 1 1 tg-1332845929-77 S77}

test closemain-told-by-the-call-tier-is-told-by-no-later-start \
    {a line the call tier told of, one a push showed and one never told: the unlock and the full client's restart after it tell the last alone, once; locked and opened again, still nothing} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        t setting set -key messages_from_strangers -value 1
        t setting set -key notify_delay_ms -value 0
        callstate_ready alice@example.com
        t storage close_main
        closetest_capture
        set c [callstate_ready alice@example.com]
        set line {{n} { j message -from bob@example.com/x -to alice@example.com -type chat -id o$n {
            j body -body "line $n"
            j stanza-id -ns urn:xmpp:sid:0 -by alice@example.com -id S$n
        } }}
        $c conn feed [apply $line 1]
        set out [list [llength [closetest_events notify <Sealed>]]]
        t storage unlock -mainKey $K2
        set f [t client alice@example.com]
        $f notify told -chat bob@example.com -ids S2
        set f [callstate_ready alice@example.com]
        $f conn feed [apply $line 2]
        $f conn feed [apply $line 3]
        update
        lappend out [lmap e [closetest_events notify <Notify>] { dict get $e -body }]
        foreach _ {1 2} {
            closetest_capture
            t storage close_main
            t storage unlock -mainKey $K2
            set f [callstate_ready alice@example.com]
            $f message messagestore rows bob@example.com
            $f notify OnCatchupDone -jid bob@example.com
            update
            lappend out [llength [closetest_events notify <Notify>]]
        }
        lappend out [$f message messagestore unreadCount bob@example.com]
    } -result {1 {{line 3}} 0 0 3}

test closemain-the-call-tier-says-when-it-told-under-a-senders-id \
    {a line told of while locked, the server naming none: the unlock tells it of no more, handed over again or not, and the record has when it was told, over a second lock too; of one with an archive id it needs none} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        t setting set -key messages_from_strangers -value 1
        t setting set -key notify_delay_ms -value 0
        callstate_ready alice@example.com
        t storage close_main
        closetest_capture
        set c [callstate_ready alice@example.com]
        set before [clock seconds]
        set line {{n sid} { j message -from bob@example.com/x -to alice@example.com -type chat -id $n {
            j body -body "line $n"
            if {$sid ne ""} { j stanza-id -ns urn:xmpp:sid:0 -by alice@example.com -id $sid }
        } }}
        $c conn feed [apply $line 1 ""]
        $c conn feed [apply $line 2 S2]
        set out [list [llength [closetest_events notify <Sealed>]]]
        foreach _ {1 2} {
            t storage unlock -mainKey $K2
            set f [callstate_ready alice@example.com]
            $f conn feed [apply $line 1 ""]
            update
            $f notify OnCatchupDone -jid bob@example.com
            set cs [$f cget -call-store]
            set at [dict getdef [::tacky::callinbox::told $cs alice@example.com] sent_at {}]
            lappend out [llength [closetest_events notify <Notify>]] [expr {[dict keys $at] eq [list \
                [::tacky::callinbox::told_key [dict get [::tacky::callinbox::hints $cs alice@example.com] salt] bob@example.com "" 1]]
                && [lindex $at 1] >= $before && [lindex $at 1] <= [clock seconds]}]
            t storage close_main
        }
        set out
    } -result {2 0 1 0 1}

test closemain-what-changes-a-message-tells-nothing \
    {notify <Sealed> tells nothing of what changes a message already there -- a correction, a retraction (also moderated, also fastened), a reaction, each with a fallback body -- nor of a room's discussion history (a delay by the room); a room message delayed by anyone else is told, and a MUC/Sub event's wrapper tells nothing, so a room message is never counted twice} \
    -body {
        set own alice@example.com/res
        set room room@muc.example.com
        set cases [list \
            [j message -from bob@example.com/phone -type chat {
                j body -body "fixed"
                j replace -ns urn:xmpp:message-correct:0 -id m1
            }] \
            [j message -from $room/Ann -type groupchat {
                j body -body "Ann retracted a message"
                j retract -ns urn:xmpp:message-retract:1 -id s1
            }] \
            [j message -from $room -type groupchat {
                j body -body "moderated"
                j retract -ns urn:xmpp:message-retract:1 -id s1 { j moderated -ns urn:xmpp:message-moderate:1 }
            }] \
            [j message -from $room -type groupchat {
                j body -body "moderated"
                j apply-to -ns urn:xmpp:fasten:0 -id s1 {
                    j moderated -ns urn:xmpp:message-moderate:0 { j retract -ns urn:xmpp:message-retract:0 }
                }
            }] \
            [j message -from $room/Ann -type groupchat {
                j body -body "+1"
                j reactions -ns urn:xmpp:reactions:0 -id s1 { j reaction -body "+1" }
            }] \
            [j message -from $room/Ann -type groupchat {
                j body -body "old news"
                j delay -ns urn:xmpp:delay -from Room@muc.example.com -stamp 2026-11-04T10:00:00Z
            }] \
            [j message -from $room/Ann -type groupchat {
                j body -body "bridged"
                j delay -ns urn:xmpp:delay -from bridge.example.com -stamp 2026-11-04T10:00:00Z
            }] \
            [j message -from $room -to alice@example.com {
                j event -ns http://jabber.org/protocol/pubsub#event {
                    j items -node urn:xmpp:mucsub:nodes:messages {
                        j item -id s2 {
                            j message -from $room/Ann -type groupchat { j body -body "via MUC/Sub" }
                        }
                    }
                }
            }]]
        lmap m $cases { ::tacky::callinbox::notice $m $own "" }
    } -result [list {} {} {} {} {} {} \
        {chat room@muc.example.com nick Ann name {} kind groupchat encrypted 0 silent 0 id {} server_id {}} {}]

test closemain-a-sealed-otr-message-is-a-secret-notice \
    {notify <Sealed> tells of an OTR body (a Data Message or a query) as kind secret under the secret chat's JID, the sender's full JID, so a locked host shows "Secret chat" and names no one (audit 2026-11-02 UI2-2); a room's OTR-looking body stays the room's} \
    -body {
        set own alice@example.com/res
        lmap m [list \
            [j message -from Bob@Example.com/phone -type chat { j body -body "?OTR:AAMDAQAAAAEAAAAB" }] \
            [j message -from bob@example.com/phone -type chat { j body -body "?OTRv23?" }] \
            [j message -from room@muc.example.com/Ann -type groupchat { j body -body "?OTR:AAMD" }]] {
            ::tacky::callinbox::notice $m $own ""
        }
    } -result [list \
        {chat bob@example.com/phone nick {} name {} kind secret encrypted 1 silent 0 id {} server_id {}} \
        {chat bob@example.com/phone nick {} name {} kind secret encrypted 1 silent 0 id {} server_id {}} \
        {chat room@muc.example.com nick Ann name {} kind groupchat encrypted 1 silent 0 id {} server_id {}}]

test closemain-a-sealed-silent-message-says-so \
    {notify <Sealed> says a message came with the silent marker, https://ns.another.im/hints/0 (or its old https://ns.another.im/silent/0, read until the release after 1.4.0) or XEP-0334's proposed <no-notify/>, beside its payload} \
    -body {
        set own alice@example.com/res
        lmap m [list \
            [j message -from bob@example.com/phone -type chat {
                j body -body hush
                j silent -ns https://ns.another.im/hints/0
            }] \
            [j message -from bob@example.com/phone -type chat {
                j body -body hush
                j silent -ns https://ns.another.im/silent/0
            }] \
            [j message -from room@muc.example.com/Ann -type groupchat {
                j body -body hush
                j no-notify -ns urn:xmpp:hints
            }] \
            [j message -from bob@example.com/phone -type chat { j body -body loud }]] {
            dict get [::tacky::callinbox::notice $m $own ""] silent
        }
    } -result {1 1 1 0}

# -- The call tier's archive walk (2026-10-27) ---------------------------------
#
# What the server archived while no call-tier client took it live (the
# process frozen or killed behind the lock screen, a push the only word of
# it) is walked by the next fresh call-tier session from the cursor in
# accounts.db and sealed a page a row; the unlock files it at once.

# The last MAM query $c wrote to its own archive, or "".
proc walktest_query {c} {
    set found ""
    foreach st [$c conn get_written] {
        if {[xsearch $st query -ns urn:xmpp:mam:2] ne "" && [xsearch $st -get @to] eq ""} {
            set found $st
        }
    }
    return $found
}

# The RSM <after/> and the form's start of a query, as {after start}.
proc walktest_bounds {iq} {
    set q [xsearch $iq query -ns urn:xmpp:mam:2 -get node]
    set after [xsearch $q set -ns http://jabber.org/protocol/rsm after -get body]
    set start ""
    foreach f [xsearch $q x -ns jabber:x:data field] {
        if {[xsearch $f -get @var] eq "start"} { set start [xsearch $f value -get body] }
    }
    list $after $start
}

# Answer $iq on $c's stream: each {id stamp message} a result, then the fin.
# A call-tier client holds a page until the XEP-0490 node answered: refused
# here, unless the test answered it first (an iq answered twice is dropped).
proc walktest_answer {c iq results {complete true}} {
    if {[$c tier] eq "call" && [set ask [readpts_ask $c]] ne ""} {
        walktest_refuse $c $ask item-not-found
    }
    set qid [xsearch $iq query -ns urn:xmpp:mam:2 -get @queryid]
    set own [jid bare [$c cget -jid]]
    set last ""
    foreach {id stamp msg} $results {
        $c conn feed [j message -from $own -to [$c cget -jid] {
            j result -ns urn:xmpp:mam:2 -id $id -queryid $qid {
                j forwarded -ns urn:xmpp:forward:0 {
                    j delay -ns urn:xmpp:delay -stamp $stamp
                    j #as-is $msg
                }
            }
        }]
        set last $id
    }
    $c conn feed [j iq -type result -id [dict get $iq attrs id] {
        j fin -ns urn:xmpp:mam:2 -complete $complete {
            j set -ns http://jabber.org/protocol/rsm {
                if {$last ne ""} { j last -body $last }
            }
        }
    }]
}

# The same with the XEP-0490 node left unanswered.
proc walktest_page {c iq results} {
    proc walktest_ask_kept {c} [info body readpts_ask]
    proc readpts_ask {c} { return "" }
    walktest_answer $c $iq $results
    proc readpts_ask {c} [info body walktest_ask_kept]
}

proc walktest_refuse {c iq cond} {
    $c conn feed [j iq -type error -id [dict get $iq attrs id] {
        j error -type cancel { j $cond -ns urn:ietf:params:xml:ns:xmpp-stanzas }
    }]
}

proc walktest_msg {from to id body} {
    j message -from $from -to $to -type chat -id $id { j body -body $body }
}

proc walktest_cursor {jid} {
    ::tacky::callinbox::cursor [t storage store] $jid
}

# The account run of $c ended complete: its peek answered empty, and the
# walk from the anchor's id that follows it (the peek's page held no
# anchor id to close the gap on) answered complete too.
proc walktest_run_complete {c} {
    set q [walktest_query $c]
    walktest_answer $c $q {}
    set w [walktest_query $c]
    if {$w ne $q} { walktest_answer $c $w {} }
    # The idle after it: what it filed is committed, and written for the call
    # tier (tacky_client CallKeepNow).
    $c Durable
    $c CallKeepNow
}

# A full client of alice whose walk has run complete over one live message
# with archive id a0: the cursor in accounts.db is a0 when it returns.
proc walktest_full_with_cursor {} {
    set a [callstate_ready alice@example.com]
    walktest_answer $a [walktest_query $a] {}
    $a conn feed [j message -from peer@example.com/phone -to alice@example.com/res -type chat -id m0 {
        j body -body before
        j stanza-id -ns urn:xmpp:sid:0 -by alice@example.com -id a0
    }]
    callstate_ready alice@example.com
    walktest_run_complete $a
    return $a
}

test walk-a-complete-walk-of-a-full-client-writes-the-cursor \
    {a full client's account walk ended complete writes its newest message's archive id and stamp to accounts.db as the call tier's cursor; one stopped short or still running writes nothing} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        set a [callstate_ready alice@example.com]
        walktest_answer $a [walktest_query $a] {}
        set none [walktest_cursor alice@example.com]
        $a conn feed [j message -from peer@example.com/phone -to alice@example.com/res -type chat -id m0 {
            j body -body before
            j stanza-id -ns urn:xmpp:sid:0 -by alice@example.com -id a0
        }]
        callstate_ready alice@example.com
        set running [walktest_cursor alice@example.com]
        walktest_run_complete $a
        lassign [walktest_cursor alice@example.com] id ts
        list $none $running $id [string is wide -strict $ts]
    } -result {{{} {}} {{} {}} a0 1}

test walk-the-call-tier-walks-the-archive-and-the-unlock-files-it \
    {after close_main a fresh call-tier session asks the archive after the cursor, seals the page whole (unreadable in accounts.db) with the cursor moved in the same commit, and tells the walk as message <CatchupStarted>/<CatchupDone> -jid {}; the unlock files both messages, ours included, at their archive stamps before any query is answered, tells the chat, and the full walk bringing them again adds nothing} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        walktest_full_with_cursor
        t storage close_main
        closetest_capture
        set c [callstate_ready alice@example.com]
        set q [walktest_query $c]
        set bounds [walktest_bounds $q]
        set s1 [clock format [expr {[clock seconds] + 60}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
        set s2 [clock format [expr {[clock seconds] + 120}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
        set page [list \
            a1 $s1 [walktest_msg peer@example.com/phone alice@example.com/x m1 "while locked"] \
            a2 $s2 [walktest_msg alice@example.com/laptop peer@example.com m2 "mine elsewhere"]]
        walktest_answer $c $q $page
        set rows [::tacky::callinbox::rows [t storage store] alice@example.com]
        set clear [expr {[string first "while locked" [lindex $rows 1]] >= 0}]
        set walk [list [closetest_events message <CatchupStarted>] [closetest_events message <CatchupDone>]]
        set cursor [lindex [walktest_cursor alice@example.com] 0]
        closetest_capture
        t storage unlock -mainKey $K2
        # The kept stream (2026-11-03): the full client starts on it at once.
        set full [t client alice@example.com]
        set filed [lmap r [closetest_rows alice@example.com peer@example.com] {
            set ts [lindex $r 1]
            list [lindex $r 0] [expr {$ts == [ParseTimestamp $s1] ? "s1" : $ts == [ParseTimestamp $s2] ? "s2" : "now"}]
        }]
        set told [closetest_events message <CatchupDone>]
        set peek [walktest_query $full]
        walktest_answer $full $peek $page
        # The walk from a0 (not on the page) ends empty: the run complete.
        walktest_answer $full [walktest_query $full] {}
        list $bounds [expr {[llength $rows] / 2}] $clear $walk $cursor $filed $told \
            [llength [closetest_rows alice@example.com peer@example.com]] \
            [closetest_inbox alice@example.com] [lindex [walktest_cursor alice@example.com] 0]
    } -result {{a0 {}} 1 0 {{{-acc alice@example.com -jid {}}} {{-acc alice@example.com -jid {} -count 2}}} a2 {{before now} {{while locked} s1} {{mine elsewhere} s2}} {{-acc alice@example.com -jid peer@example.com -count 2}} 3 0 a2}

# The user, 2026-11-18: "when I accepted the call on the PC, the phone kept
# ringing for quite a long time". A phone whose app was killed rang by the
# push alone; its call-tier session never had the propose live (the server
# routed it to the PC), and the walk's page is what says the PC took it.
proc walktest_jmi {action sid from to} {
    j message -from $from -to $to -type chat {
        j $action -ns urn:xmpp:jingle-message:0 -id $sid {
            if {$action eq "propose"} {
                j description -ns urn:xmpp:jingle:apps:rtp:1 -media audio
            }
        }
        j store -ns urn:xmpp:hints
    }
}

test walk-the-call-tier-walk-ends-a-call-taken-elsewhere-and-rings-one-still-ringing \
    {the call tier's archive walk hands its page to calls: a propose a moment old that our laptop proceeded on ends as other_device and never rings; one nobody took yet rings (<Incoming>, <ringing/> to the caller)} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        walktest_full_with_cursor
        t storage close_main
        closetest_capture
        set c [callstate_ready alice@example.com]
        set q [walktest_query $c]
        set now [clock seconds]
        set at {apply {{s} {clock format $s -format %Y-%m-%dT%H:%M:%SZ -gmt 1}}}
        walktest_answer $c $q [list \
            c1 [{*}$at [expr {$now - 9}]] [walktest_jmi propose tk-w1 peer@example.com/phone alice@example.com] \
            c2 [{*}$at [expr {$now - 6}]] [walktest_jmi proceed tk-w1 alice@example.com/laptop peer@example.com/phone] \
            c3 [{*}$at [expr {$now - 2}]] [walktest_jmi propose tk-w2 peer@example.com/phone alice@example.com]]
        set ringing [lmap st [$c conn get_written] {
            if {[xsearch $st ringing -ns urn:xmpp:jingle-message:0 -get node] eq ""} continue
            list [xsearch $st -get @to] [xsearch $st ringing -ns urn:xmpp:jingle-message:0 -get @id]
        }]
        list [lmap e [closetest_events calls <Ended>] { list [dict get $e -sid] [dict get $e -outcome] }] \
            [lmap e [closetest_events calls <Incoming>] { dict get $e -sid }] $ringing
    } -result {{{tk-w1 other_device}} tk-w2 {{peer@example.com/phone tk-w2}}}

test walk-pages-on-until-complete-and-goes-on-from-the-cursor \
    {an incomplete page asks the next after its last id, each page its own row; the next fresh session starts after the cursor the last page left} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        walktest_full_with_cursor
        t storage close_main
        set c [callstate_ready alice@example.com]
        walktest_answer $c [walktest_query $c] [list \
            b1 2026-10-27T08:00:00Z [walktest_msg peer@example.com/phone alice@example.com/x n1 one]] false
        set q2 [walktest_query $c]
        set second [walktest_bounds $q2]
        walktest_answer $c $q2 [list \
            b2 2026-10-27T08:01:00Z [walktest_msg peer@example.com/phone alice@example.com/x n2 two]]
        set inbox [closetest_inbox alice@example.com]
        callstate_ready alice@example.com
        set third [walktest_bounds [walktest_query $c]]
        list $second $inbox $third
    } -result {{b1 {}} 2 {b2 {}}}

# One clock (message/stamps.tcl): the cursor the full tier
# writes is a row's stamp, on our clock; the call tier's page stamp is the
# server's, moved by the offset it knows before it is kept beside it.
test walk-the-call-tier-cursor-stamp-is-on-our-clock \
    {with the offset kept in accounts.db (our clock two minutes fast), the cursor a call-tier page leaves carries the page's stamp moved onto our clock} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        walktest_full_with_cursor
        t storage close_main
        ::tacky_serverclock::keep_call_store_offset [t storage store] alice@example.com -120000000
        set c [callstate_ready alice@example.com]
        walktest_answer $c [walktest_query $c] [list \
            b1 2026-10-27T08:00:00Z [walktest_msg peer@example.com/phone alice@example.com/x n1 one]]
        lassign [walktest_cursor alice@example.com] id ts
        list $id [expr {$ts - [ParseTimestamp 2026-10-27T08:00:00Z]}]
    } -result {b1 120000000}

test walk-nothing-without-a-cursor \
    {with no cursor written yet the call tier asks the archive nothing and tells no walk} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        callstate_ready alice@example.com
        t storage close_main
        closetest_capture
        # The stream is the full client's, kept (2026-11-03): only what the
        # call tier writes on it counts.
        [t client alice@example.com] conn clear
        set c [callstate_ready alice@example.com]
        list [walktest_query $c] [closetest_events message <CatchupStarted>] [walktest_cursor alice@example.com]
    } -result {{} {} {{} {}}}

# Prosody at a fresh session of alice's call tier, as mod_mam and mod_offline
# have it: what the client writes is taken in order. OFFLINE and what comes
# before the presence is in the offline store, given whole at the presence
# unless the session has asked the archive before it; AFTER is what the
# archive holds past the cursor. LATE, one more message, comes to the server
# ahead of the first archive query (0), of the presence (1), of the walk (2)
# or of nothing any more (3); $refuse, the condition the walk is refused
# with, or "". Messages are {archive-id stamp message}. Returns what was
# asked and said, in order.
proc prosody_session {offline after late when {refuse ""}} {
    set c [t client alice@example.com]
    $c conn clear
    callstate_ready alice@example.com
    set archive $after
    set asked 0
    set online 0
    set seen {}
    set live {{c m} {
        lassign $m id stamp msg
        set msg [dict replace $msg children [concat [dict get $msg children] [list \
            [j stanza-id -ns urn:xmpp:sid:0 -by alice@example.com -id $id] \
            [j delay -ns urn:xmpp:delay -from example.com -stamp $stamp]]]]
        $c conn feed $msg
    }}
    set comes {{} {
        upvar 1 archive archive offline offline online online late late c c live live
        lappend archive $late
        if {$online} { apply $live $c $late } else { lappend offline $late }
    }}
    foreach st [$c conn get_written] {
        if {[xsearch $st query -ns urn:xmpp:mam:2 -get node] ne ""} {
            lassign [walktest_bounds $st] from start
            set walk [expr {![string match 2100-* $start]}]
            if {$walk ? $when == 2 : $when == 0} { apply $comes; set when - }
            set asked 1
            lappend seen [expr {$walk ? "walk" : "ahead"}]
            if {!$walk} {
                walktest_page $c $st {}
            } elseif {$refuse ne ""} {
                walktest_refuse $c $st $refuse
            } else {
                walktest_answer $c $st [concat {*}$archive]
            }
        } elseif {[dict get $st tag] eq "presence" && [xsearch $st -get @to] eq ""} {
            if {$when in {0 1}} { apply $comes; set when - }
            set online 1
            lappend seen presence
            if {!$asked} { foreach m $offline { apply $live $c $m } }
        }
    }
    if {$when in {2 3}} { apply $comes }
    return $seen
}

proc prosody_msg {id secs} {
    list $id [clock format [expr {[clock seconds] + $secs}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1] \
        [walktest_msg peer@example.com/phone alice@example.com m$id $id]
}

foreach {when where} {
    0 "before the session asks anything"
    1 "between the first query and the presence"
    2 "between the presence and the walk"
    3 "after the walk"
} {
    test walk-the-archive-is-asked-before-the-presence-$when \
        "a call-tier session with a walk to make asks the archive once ahead of its presence, for nothing, and walks behind it: a server that gives its offline store at the presence to a session that has not asked (Prosody) does not tell again what the open app filed long ago, and each message that came since is told once, one that comes $where too" \
        {*}$tiers_env -body [string map [list WHEN $when] {
            closetest_open $K1 $K2
            walktest_full_with_cursor
            t storage close_main
            closetest_capture
            set seen [prosody_session [list [prosody_msg old -7200] [prosody_msg missed 5]] \
                [list [prosody_msg missed 5]] [prosody_msg late 9] WHEN]
            list $seen [lsort [lmap e [closetest_events notify <Sealed>] { dict get $e -server_id }]]
        }] -result {{ahead presence walk} {late missed}}
}

test walk-no-walk-leaves-the-offline-store-to-bring-them \
    {with no cursor the call tier asks the archive nothing, before its presence either, and what the server's offline store then brings is told} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        callstate_ready alice@example.com
        t storage close_main
        closetest_capture
        set seen [prosody_session [list [prosody_msg missed -5]] {} [prosody_msg late 9] 1]
        list $seen [lmap e [closetest_events notify <Sealed>] { dict get $e -server_id }]
    } -result {presence {missed late}}

test walk-refused-behind-a-withheld-offline-store-goes-on-at-the-next-session \
    {the walk refused after the server kept its offline store back moves no cursor, what comes live is told all the same, and the next session's walk tells the rest, each once} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        walktest_full_with_cursor
        t storage close_main
        closetest_capture
        set missed [prosody_msg missed 5]
        set late [prosody_msg late 9]
        prosody_session [list $missed] [list $missed] $late 3 internal-server-error
        set first [lmap e [closetest_events notify <Sealed>] { dict get $e -server_id }]
        set cursor [lindex [walktest_cursor alice@example.com] 0]
        set seen [prosody_session [list $missed] [list $missed $late] [prosody_msg next 12] 3]
        list $first $cursor $seen [lmap e [closetest_events notify <Sealed>] { dict get $e -server_id }]
    } -result {late a0 {ahead presence walk} {late missed next}}

test walk-nothing-on-a-resumed-stream \
    {a resumed call-tier stream walks nothing: the server kept what it owed it} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        walktest_full_with_cursor
        t storage close_main
        set c [t client alice@example.com]
        $c conn clear
        $c conn configure -bound-jid alice@example.com/res
        $c conn fire_ready 1
        walktest_query $c
    } -result {}

test walk-an-unknown-cursor-id-goes-on-from-its-stamp \
    {an archive that no longer knows the cursor's id (item-not-found) is asked again from the cursor's stamp, less the margin} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        walktest_full_with_cursor
        lassign [walktest_cursor alice@example.com] _ ts
        t storage close_main
        set c [callstate_ready alice@example.com]
        walktest_refuse $c [walktest_query $c] item-not-found
        lassign [walktest_bounds [walktest_query $c]] after start
        list $after [expr {[ParseTimestamp $start] == $ts - 5 * 60 * 1000000}]
    } -result {{} 1}

test walk-a-refused-page-ends-the-walk-with-the-reason \
    {an archive refusing a page ends the walk there: <CatchupDone> says why, the cursor stays} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        walktest_full_with_cursor
        t storage close_main
        closetest_capture
        set c [callstate_ready alice@example.com]
        walktest_refuse $c [walktest_query $c] service-unavailable
        list [closetest_events message <CatchupDone>] [lindex [walktest_cursor alice@example.com] 0]
    } -result {{{-acc alice@example.com -jid {} -count 0 -reason {archive refused: service-unavailable}}} a0}

test walk-close-main-writes-the-cursor-of-the-live-messages-since \
    {a full client whose walk was complete writes the newest live message as the cursor when the main tier closes} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        set a [walktest_full_with_cursor]
        $a conn feed [j message -from peer@example.com/phone -to alice@example.com/res -type chat -id m9 {
            j body -body later
            j stanza-id -ns urn:xmpp:sid:0 -by alice@example.com -id a9
        }]
        set before [lindex [walktest_cursor alice@example.com] 0]
        t storage close_main
        list $before [lindex [walktest_cursor alice@example.com] 0]
    } -result {a0 a9}

# -- The stream across a tier switch (2026-11-03) ------------------------------
#
# A tier switch hands the account's stream to its next client (tacky_client
# HandOver and -adopt): the conn object goes on, so the server sees one bound
# resource across a lock and an unlock -- no dial, no close, no bind, no
# initial presence -- and the new client's modules get their <Ready> on it,
# with the presences the stream brought replayed from the ledger.

# The stanzas of $written as words: a presence as presence/TYPE/TO (TO "" for
# our broadcast), carbons' enable as carbons, the rest dropped.
proc keep_words {written} {
    set out {}
    foreach st $written {
        set tag [dict get $st tag]
        if {$tag eq "presence"} {
            lappend out presence/[xsearch $st -get @type]/[xsearch $st -get @to]
        } elseif {$tag eq "iq" && [xsearch $st enable -ns urn:xmpp:carbons:2] ne ""} {
            lappend out carbons
        }
    }
    return $out
}

proc keep_roster_push {c jid} {
    $c conn feed [j iq -type set -id push-$jid {
        j query -ns jabber:iq:roster {
            j item -jid $jid -subscription both
        }
    }]
}

proc keep_presence {c from {show ""}} {
    $c conn feed [j presence -from $from -to [$c cget -jid] {
        if {$show ne ""} { j show -body $show }
    }]
}

# Whether $c wrote a roster get (a module's <Ready> work) in $written.
proc keep_asked_roster {written} {
    foreach st $written {
        if {[dict get $st tag] eq "iq" && [xsearch $st -get @type] eq "get"
                && [xsearch $st query -ns jabber:iq:roster] ne ""} { return 1 }
    }
    return 0
}

# The caps <c/> of our broadcasts in $written, in order.
proc keep_caps {written} {
    set out {}
    foreach st $written {
        if {[dict get $st tag] ne "presence" || [xsearch $st -get @to] ne ""
                || [xsearch $st -get @type] ne ""} continue
        lappend out [xsearch $st c -ns http://jabber.org/protocol/caps -get @ver]
    }
    return $out
}

test keep-close-main-hands-the-stream-to-the-call-tier \
    {close_main hands the account's stream to its call-tier client: the same conn, no dial and no close, no initial presence or carbons enable on it, and a room the full client was in is left} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        set a [callstate_ready alice@example.com]
        set conn [$a conn cget -onready]
        $a muc join -jid room@muc.example.com -nick Ann
        $a conn feed [j presence -from room@muc.example.com/Ann -to alice@example.com/res {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -affiliation member -role participant
                j status -code 110
            }
        }]
        set connects [$a conn get_connects]
        $a conn clear
        t storage close_main
        set c [t client alice@example.com]
        list [$c tier] [expr {[$c conn get_connects] - $connects}] [$c conn get_closed] \
            [keep_words [$c conn get_written]] [$c conn state] \
            [expr {[$c conn cget -onready] ne $conn}]
    } -result {call 0 0 presence/unavailable/room@muc.example.com/Ann connected 1}

test keep-unlock-adopts-the-stream-and-replays-presences \
    {the unlock's full client takes the call tier's stream: no dial, no bind, no initial presence (the caps on the wire are its own); the roster fetch and the rest of <Ready> run; the presences the stream brought before and during the call tier are its, and a subscription request the call tier heard is asked} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        set a [callstate_ready alice@example.com]
        keep_roster_push $a peer@example.com
        keep_presence $a peer@example.com/phone away
        set connects [$a conn get_connects]
        t storage close_main
        set c [t client alice@example.com]
        keep_presence $c peer@example.com/laptop
        $c conn feed [j presence -from carol@example.com -to alice@example.com/res -type subscribe]
        $c conn clear
        closetest_capture
        t storage unlock -mainKey $K2
        set f [t client alice@example.com]
        set w [$f conn get_written]
        list [$f tier] [expr {[$f conn get_connects] - $connects}] [$f conn get_closed] \
            [keep_words $w] [keep_asked_roster $w] \
            [$f presence is_online -jid peer@example.com] \
            [lsort [dict keys [$f presence resources -jid peer@example.com]]] \
            [lmap e [closetest_events roster <Subscribe>] { dict get $e -jid }]
    } -result {full 0 0 {} 1 1 {laptop phone} carol@example.com}

# What $c answers for our caps node with the ver VER, as a server asks it: how
# many features, or the type of a refusal.
proc keep_asked_caps {c ver} {
    $c conn feed [j iq -type get -from example.com -id caps1 {
        j query -ns http://jabber.org/protocol/disco#info -node [$c caps cget -node]#$ver
    }]
    foreach st [lreverse [$c conn get_written]] {
        if {[xsearch $st -get @id] ne "caps1"} continue
        if {[xsearch $st -get @type] ne "result"} { return [xsearch $st -get @type] }
        return [llength [xsearch $st query feature]]
    }
}

test keep-the-ver-on-the-wire-is-answered-in-either-tier \
    {the server's question for the ver the full client said, come after close_main, is answered with the full client's features by the call tier's, and by the next full client} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        set a [callstate_ready alice@example.com]
        set ver [dict get [$a caps own] ver]
        set full [keep_asked_caps $a $ver]
        t storage close_main
        set c [t client alice@example.com]
        set call [keep_asked_caps $c $ver]
        set own [keep_asked_caps $c [dict get [$c caps own] ver]]
        t storage unlock -mainKey $K2
        list [expr {$call == $full}] [expr {$own < $full}] \
            [expr {[keep_asked_caps [t client alice@example.com] $ver] == $full}]
    } -result {1 1 1}

test keep-a-ver-given-up-keeps-its-time-over-the-tiers \
    {a feature turned off, then a lock and an unlock ten and fourteen minutes on: the ver that told it is answered in both tiers and refused a quarter of an hour after it was turned off} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        set a [callstate_ready alice@example.com]
        tacky::clock freeze
        try {
            $a caps addFeature urn:example:one
            set ver [dict get [$a caps own] ver]
            $a caps removeFeature urn:example:one
            $a caps own
            tacky::clock advance 600000
            t storage close_main
            set c [t client alice@example.com]
            set out [string is integer -strict [keep_asked_caps $c $ver]]
            tacky::clock advance 240000
            t storage unlock -mainKey $K2
            set f [t client alice@example.com]
            lappend out [string is integer -strict [keep_asked_caps $f $ver]]
            tacky::clock advance 61000
            lappend out [keep_asked_caps $f $ver]
        } finally {
            tacky::clock thaw
        }
    } -result {1 1 error}

test keep-the-ver-on-the-wire-is-answered-while-it-is-there \
    {locked for an hour, the ver our presence said is answered with the full client's features; the unlock's client has a feature less and says so, and from then the ver is answered for a quarter of an hour and refused after} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        set a [callstate_ready alice@example.com]
        $a caps addFeature urn:example:one
        update idletasks
        set ver [dict get [$a caps own] ver]
        set full [keep_asked_caps $a $ver]
        set out [expr {[lindex [keep_caps [$a conn get_written]] end] eq $ver}]
        tacky::clock freeze
        try {
            t storage close_main
            set c [t client alice@example.com]
            tacky::clock advance 3600000
            lappend out [expr {[keep_asked_caps $c $ver] == $full}]
            $c conn clear
            t storage unlock -mainKey $K2
            set f [t client alice@example.com]
            lappend out [expr {[lindex [keep_caps [$f conn get_written]] end] ni [list "" $ver]}]
            tacky::clock advance 890000
            lappend out [expr {[keep_asked_caps $f $ver] == $full}]
            tacky::clock advance 11000
            lappend out [keep_asked_caps $f $ver]
        } finally {
            tacky::clock thaw
        }
    } -result {1 1 1 1 error}

test keep-encrypt-and-split-hand-the-stream-on \
    {turning encryption on and splitting the store under a signed-in account keep its stream: no dial, no close, no second presence, the ver it said answered; a call going on is ended with its stream, as before} \
    -setup {
        callstate_stub_tacky
        mockconn::install
        jlog configure -logproc {apply {{opts} {}}}
        lassign [callstate_dirs] cfg data cache
        tacky_type create ::t -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        set K2 [::tacky::core::keyring::random 32]
        callstate_account alice@example.com
    } -cleanup {
        catch {t destroy}
        mockconn::uninstall
        catch {rename ::tacky {}}
        jlog configure -logproc ""
        file delete -force $cfg
    } -body {
        set a [callstate_ready alice@example.com]
        set ver [dict get [$a caps own] ver]
        set full [keep_asked_caps $a $ver]
        $a conn clear
        set connects [$a conn get_connects]
        t storage encrypt -passphrase hunter2
        t storage split -passphrase hunter2 -mainKey $K2
        set b [t client alice@example.com]
        set out [list [t storage state] [$b tier] [$b conn state] \
            [expr {[$b conn get_connects] - $connects}] [$b conn get_closed] \
            [keep_words [$b conn get_written]] [keep_asked_roster [$b conn get_written]] \
            [expr {[keep_asked_caps $b $ver] == $full}]]
        $b calls start -to carol@example.com
        set bound [$b conn cget -bound-jid]
        t storage decrypt
        set d [t client alice@example.com]
        lappend out [t storage state] $bound [$d conn cget -bound-jid]
    } -result {unlocked full connected 0 0 {} 1 1 plaintext alice@example.com/res {}}

test keep-a-stream-born-in-the-call-tier-says-its-caps-once \
    {a stream bound by a call-tier client gets one presence of the full client at the unlock, with the full caps, and no bind} \
    {*}$tiers_env -body {
        t storage unlock -key $K1
        set c [callstate_ready alice@example.com]
        set callCaps [keep_caps [$c conn get_written]]
        $c conn clear
        t storage unlock -mainKey $K2
        set f [t client alice@example.com]
        set w [$f conn get_written]
        set fullCaps [keep_caps $w]
        list [llength $callCaps] [keep_words $w] [llength $fullCaps] \
            [expr {$fullCaps ne $callCaps}] [$f conn get_connects]
    } -result {1 presence// 1 1 1}

test keep-an-unlock-during-a-resume-waits-for-it \
    {an unlock while the call tier's stream is on its way (a resume dial) neither dials again nor closes: the modules' <Ready> comes with the resume, and what the call tier sealed is filed then} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        callstate_ready alice@example.com
        t storage close_main
        set c [t client alice@example.com]
        $c conn feed [closetest_chat alice@example.com peer@example.com/phone m1 "while locked"]
        $c conn fire_state connecting
        set connects [$c conn get_connects]
        $c conn clear
        t storage unlock -mainKey $K2
        set f [t client alice@example.com]
        set before [list [keep_asked_roster [$f conn get_written]] \
            [llength [closetest_rows alice@example.com peer@example.com]]]
        $f conn fire_ready 1
        set w [$f conn get_written]
        list $before [expr {[$f conn get_connects] - $connects}] [$f conn get_closed] \
            [keep_asked_roster $w] [keep_words $w] \
            [lmap r [closetest_rows alice@example.com peer@example.com] { lindex $r 0 }]
    } -result {{0 0} 0 0 1 {} {{while locked}}}

test keep-a-fresh-bind-on-the-kept-stream-is-a-fresh-session \
    {when the kept stream's resume fails and the session binds afresh, the client runs a fresh session: carbons, the initial presence, and the ledger starts over} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        set a [callstate_ready alice@example.com]
        keep_roster_push $a peer@example.com
        keep_presence $a peer@example.com/phone
        t storage close_main
        set c [t client alice@example.com]
        $c conn fire_state connecting
        t storage unlock -mainKey $K2
        set f [t client alice@example.com]
        $f conn clear
        $f conn fire_ready 0
        list [keep_words [$f conn get_written]] [$f presence is_online -jid peer@example.com]
    } -result {{carbons presence//} 0}

test keep-our-presence-the-stream-has-is-not-said-again \
    {the unlock's full client learning our vCard photo's hash, which the presence on the kept stream carries already, sends nothing; a new hash goes out} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        set a [callstate_ready alice@example.com]
        $a presence ownPhoto 0123abcd
        t storage close_main
        t storage unlock -mainKey $K2
        set f [t client alice@example.com]
        $f conn clear
        $f presence ownPhoto 0123abcd
        set same [keep_words [$f conn get_written]]
        $f presence ownPhoto 4567ef
        list $same [keep_words [$f conn get_written]]
    } -result {{} presence//}

test keep-a-message-sent-after-the-unlock-goes-out-at-once \
    {right after the unlock the kept stream is ready: a message sent then is written to it at once, not held for a connect} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        callstate_ready alice@example.com
        t storage close_main
        t storage unlock -mainKey $K2
        set f [t client alice@example.com]
        $f omemo set_enabled -jid peer@example.com -value 0
        $f conn clear
        $f message send -chat peer@example.com -body "right away"
        update
        set bodies {}
        foreach st [$f conn get_written] {
            if {[dict get $st tag] eq "message"} { lappend bodies [xsearch $st body -get body] }
        }
        list [$f conn state] $bodies
    } -result {connected {{right away}}}

test keep-lock-and-unlock-again-and-again-keeps-one-stream \
    {three lock and unlock cycles: one conn throughout, never dialled again, never closed, and no initial presence after the first} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        set a [callstate_ready alice@example.com]
        # A mark on this conn, which only this conn's status carries.
        $a conn set_link {mark kept}
        set connects [$a conn get_connects]
        $a conn clear
        for {set i 0} {$i < 3} {incr i} {
            t storage close_main
            t storage unlock -mainKey $K2
        }
        set f [t client alice@example.com]
        list [$f tier] [dict get [$f conn status] link mark] \
            [expr {[$f conn get_connects] - $connects}] [$f conn get_closed] \
            [keep_words [$f conn get_written]]
    } -result {full kept 0 0 {}}

# A tier switch builds a client whose modules register their features
# anew (the call tier fewer of them): that is no change of ours to tell, so
# neither the lock nor the unlock writes a presence, to contacts or rooms,
# once the turn's idle callbacks have run (the rig's test_tier_keep, RL30;
# the feature-change resend of XEP-0115 6.1 since 1.3.0 said one at the
# lock and two at the unlock). A feature toggled on the unlocked client
# still goes out once, with the ver as it then is.
test keep-a-tier-switch-says-no-presence \
    {close_main and the unlock, their idle callbacks run, write no presence at all: the call tier's features and the full client's own again are no change to tell} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        set a [callstate_ready alice@example.com]
        update idletasks
        $a conn clear
        t storage close_main
        update idletasks
        set c [t client alice@example.com]
        set callTier [$c tier]
        set lock [keep_words [$c conn get_written]]
        $c conn clear
        t storage unlock -mainKey $K2
        update idletasks
        set f [t client alice@example.com]
        set fullTier [$f tier]
        set unlock [keep_words [$f conn get_written]]
        $f conn clear
        for {set i 0} {$i < 2} {incr i} {
            t storage close_main
            update idletasks
            t storage unlock -mainKey $K2
            update idletasks
        }
        set f [t client alice@example.com]
        list $callTier $lock $fullTier $unlock [keep_words [$f conn get_written]]
    } -result {call {} full {} {}}

test keep-a-feature-toggled-after-the-unlock-says-our-caps-once \
    {on the unlocked client a feature added and one removed in one turn send our presence once, with the then current ver} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        callstate_ready alice@example.com
        update idletasks
        t storage close_main
        update idletasks
        t storage unlock -mainKey $K2
        update idletasks
        set f [t client alice@example.com]
        set ver0 [dict get [$f caps own] ver]
        $f conn clear
        $f caps addFeature urn:example:toggled
        $f caps addFeature urn:example:also
        update idletasks
        set caps [keep_caps [$f conn get_written]]
        set ver1 [dict get [$f caps own] ver]
        list [keep_words [$f conn get_written]] [expr {$caps eq [list $ver1]}] [expr {$ver1 ne $ver0}]
    } -result {presence// 1 1}

test keep-an-account-removed-between-closes-the-handed-stream \
    {a stream handed over that no client takes (the account gone meanwhile) is closed, not leaked} \
    {*}$callstate_env -body {
        callstate_account alice@example.com
        set c [t client alice@example.com]
        set cn $c.conn
        t HandOverClient alice@example.com $c
        $c destroy
        set kept [list [info commands $cn] [$cn get_closed]]
        t DropHandovers
        list [expr {[lindex $kept 0] ne ""}] [lindex $kept 1] [info commands $cn]
    } -result {1 0 {}}

# The iq id space across the switch (the review of 2026-11-07, A-H1): the
# two clients' requests share one stream, so the next client's ids start
# above the last one's, and an answer to the old client's request still on
# its way reaches no handler of the new one.
proc keep_iq_ids {stanzas} {
    set out {}
    foreach st $stanzas {
        if {[dict get $st tag] eq "iq" && [dict getdef $st attrs type ""] in {get set}} {
            lappend out [dict get $st attrs id]
        }
    }
    return $out
}

test keep-the-iq-ids-go-on-across-the-switch \
    {the call tier's first request on the kept stream is numbered above the full client's last one, and the full client's answer arriving after the switch is dropped, not handed to the call tier's handler} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        set a [callstate_ready alice@example.com]
        $a conn clear
        $a iq request -type get -payload [j query -ns urn:test:old] \
            -command {apply {{st} { lappend ::keep_old $st }}}
        set oldId [lindex [keep_iq_ids [$a conn get_written]] end]
        t storage close_main
        set c [t client alice@example.com]
        $c conn clear
        set ::keep_new {}
        $c iq request -type get -payload [j query -ns urn:test:new] \
            -command {apply {{st} { lappend ::keep_new [xsearch $st 0 -get ns] }}}
        set newId [lindex [keep_iq_ids [$c conn get_written]] end]
        # The old client's answer, late: nobody asked for it here.
        $c conn feed [j iq -type result -id $oldId -to alice@example.com/res {
            j query -ns urn:test:old
        }]
        set stray $::keep_new
        $c conn feed [j iq -type result -id $newId -to alice@example.com/res {
            j query -ns urn:test:new
        }]
        list [$c tier] [expr {$newId > $oldId}] $stray $::keep_new
    } -result {call 1 {} urn:test:new}

test keep-the-iq-ids-go-on-across-the-unlock-too \
    {the full client built at the unlock numbers its requests above the call tier's} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        callstate_ready alice@example.com
        t storage close_main
        set c [t client alice@example.com]
        $c conn clear
        $c iq request -type get -payload [j query -ns urn:test:call]
        set callId [lindex [keep_iq_ids [$c conn get_written]] end]
        t storage unlock -mainKey $K2
        set f [t client alice@example.com]
        $f conn clear
        $f iq request -type get -payload [j query -ns urn:test:full]
        set fullId [lindex [keep_iq_ids [$f conn get_written]] end]
        list [$f tier] [expr {$fullId > $callId}]
    } -result {full 1}

# The ack hold across the switch (the review of 2026-11-07, A-H2): a burst
# whose commit failed leaves the session's handled count above what is on
# disk, and only a new connection rewinds it; the next client on the kept
# stream must not ack either.
test keep-the-ack-hold-goes-with-the-stream \
    {a burst whose commit failed in the full client holds the acks on the kept stream for the call tier too (its Durable sends no <a/>), and for the full client built at the unlock, until a new connection's ready} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        set a [callstate_ready alice@example.com]
        set db [[$a store] db]
        $db commit_hook {expr 1}
        $a conn feed [closetest_chat alice@example.com peer@example.com m1 "rolled back"]
        catch {$a Durable}
        $db commit_hook {}
        set held [$a ackHeld]
        set durables [$a conn get_durables]
        t storage close_main
        set c [t client alice@example.com]
        $c conn feed [closetest_chat alice@example.com peer@example.com m2 "sealed"]
        $c Durable
        set call [list [$c tier] [$c ackHeld] [expr {[$c conn get_durables] - $durables}]]
        t storage unlock -mainKey $K2
        set f [t client alice@example.com]
        $f Durable
        set full [list [$f tier] [$f ackHeld] [expr {[$f conn get_durables] - $durables}]]
        # The stream dropped and resumed: a new connection, its count rewound.
        $f conn fire_ready 1
        $f Durable
        list $held $call $full [$f ackHeld] [expr {[$f conn get_durables] - $durables}]
    } -result {1 {call 1 0} {full 1 0} 0 1}

# An Android QA run of 2026-11-10 (0.8.0 on 1.2.7): a room's relayed
# invitation that came while the main tier was closed was told as a 1:1
# from the room's bare JID, so the notice opened a chat with the room itself
# ("Not available"), where nothing could join and what was written went to
# the room as a 1:1 message, refused. Since 1.2.8 it is kind `invite`, its
# chat the room's own, where the full client files it.
test closemain-a-relayed-invite-is-told-as-the-rooms-invite \
    {a room's relayed invitation to the call tier is told as notify <Sealed> kind invite naming the room's chat (room?join), and filed there, never in a 1:1 chat with the room} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        callstate_ready alice@example.com
        t storage close_main
        closetest_capture
        set c [callstate_ready alice@example.com]
        $c conn feed [j message -from team@conference.example.com -to alice@example.com -type normal -id inv1 {
            j body -body "ann@example.com/js invites you to the room team@conference.example.com"
            j x -ns http://jabber.org/protocol/muc#user {
                j invite -from ann@example.com/js
            }
            j x -ns jabber:x:conference -jid team@conference.example.com
        }]
        set notices [closetest_events notify <Sealed>]
        after 20
        t storage unlock -mainKey $K2
        callstate_ready alice@example.com
        update
        set full [t client alice@example.com]
        list $notices \
            [llength [$full message messagestore rows team@conference.example.com]] \
            [llength [$full message messagestore rows team@conference.example.com?join]]
    } -match glob -result {{{-acc alice@example.com -chat team@conference.example.com?join -nick {} -name {} -kind invite -encrypted 0 -timestamp * -silent 0 -id inv1 -server_id {} -mention 0}} 0 1}

# r11 (2026-11-10): the app invites by member grant and a XEP-0249 direct
# invitation alone, and Conversations and Gajim send theirs bodyless, so a
# locked Android heard nothing of it (no body, no notice). Since 1.2.8 a
# direct invitation, bodied or not, is kind `invite`, its chat the
# inviter's, where the full client files it.
test closemain-a-direct-invite-is-told-as-an-invite \
    {a XEP-0249 direct invitation to the call tier, bodyless (Conversations, Gajim) or with libtacky's fallback body, is told as notify <Sealed> kind invite naming the inviter's chat, and filed there, never in a chat with the room} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        callstate_ready alice@example.com
        t storage close_main
        closetest_capture
        set c [callstate_ready alice@example.com]
        $c conn feed [j message -from ann@example.com/phone -to alice@example.com -id dinv1 {
            j x -ns jabber:x:conference -jid team@conference.example.com -password s3cret
        }]
        $c conn feed [j message -from bob@example.com/pc -to alice@example.com -id dinv2 {
            j x -ns jabber:x:conference -jid crew@conference.example.com
            j body -body "bob@example.com invites you to the room crew@conference.example.com"
            j fallback -ns urn:xmpp:fallback:0 -for jabber:x:conference
        }]
        set notices [closetest_events notify <Sealed>]
        after 20
        t storage unlock -mainKey $K2
        callstate_ready alice@example.com
        update
        set full [t client alice@example.com]
        set store [list $full message messagestore]
        list $notices \
            [llength [{*}$store rows ann@example.com]] \
            [llength [{*}$store rows bob@example.com]] \
            [{*}$store hasChat team@conference.example.com] \
            [{*}$store hasChat crew@conference.example.com]
    } -match glob -result {{{-acc alice@example.com -chat ann@example.com -nick {} -name {} -kind invite -encrypted 0 -timestamp * -silent 0 -id dinv1 -server_id {} -mention 0} {-acc alice@example.com -chat bob@example.com -nick {} -name {} -kind invite -encrypted 0 -timestamp * -silent 0 -id dinv2 -server_id {} -mention 0}} 1 1 0 0}

# -- The call tier's hints (the push review of 2026-12-22, M7 and M13) --------
#
# A full client leaves its call tier the stranger rule, who passes it, its
# OMEMO device and its rooms as the main tier closes, so a locked device is
# told only of what the unlock's full tier alerts for.

# The roster $c asked for, answered: ITEMS {jid subscription ...}.
# And the bookmarks as read, none of them there.
proc callstate_roster {c {items {}}} {
    if {[$c has bookmarks]} { $c bookmarks NoteFiled }
    foreach st [$c conn get_written] {
        if {[xsearch $st query -ns jabber:iq:roster -get node] eq ""
                || [xsearch $st -get @type] ne "get"} continue
        $c conn feed [j iq -type result -id [xsearch $st -get @id] {
            j query -ns jabber:iq:roster {
                foreach {jid sub} $items { j item -jid $jid -subscription $sub }
            }
        }]
    }
}

# Our server's disco#items answered with the services JIDS: a whole list,
# or (WHOLE 0) one whose next page is refused. The kept list is search.tcl's.
proc callstate_listed {c jids {whole 1}} {
    set ask ""
    foreach st [$c conn get_written] {
        if {[xsearch $st query -ns http://jabber.org/protocol/disco#items -get node] ne ""} { set ask $st }
    }
    $c conn feed [j iq -type result -from [xsearch $ask -get @to] -id [xsearch $ask -get @id] {
        j query -ns http://jabber.org/protocol/disco#items {
            foreach jid $jids { j item -jid $jid }
            if {!$whole} {
                j set -ns http://jabber.org/protocol/rsm { j count -body 9; j last -body p1 }
            }
        }
    }]
    if {$whole} return
    foreach st [$c conn get_written] {
        if {[xsearch $st query -ns http://jabber.org/protocol/disco#items -get node] ne ""} { set ask $st }
    }
    $c conn feed [j iq -type error -from [xsearch $ask -get @to] -id [xsearch $ask -get @id] {
        j error -type cancel { j feature-not-implemented -ns urn:ietf:params:xml:ns:xmpp-stanzas }
    }]
}

proc hinttest_hints {args} {
    set o [dict merge {strangers 0 known {} gateways {} device 0 rooms {} legacy 0} $args]
    ::tacky::callinbox::make_hints [dict get $o strangers] [dict get $o known] \
        [dict get $o gateways] [dict get $o device] [dict get $o rooms] [dict get $o legacy] \
        "" 0 [dict getdef $o domains -]
}

proc hinttest_kinds {hints msgs {wrote {}}} {
    set hints [::tacky::callinbox::admit $hints $wrote]
    lmap m $msgs {
        set n [::tacky::callinbox::tell $m alice@example.com/res "" $hints]
        expr {$n eq "" ? "-" : [dict get $n kind]}
    }
}

test hints-a-strangers-message-tells-nothing-where-strangers-are-off \
    {with the full client's hints and messages_from_strangers off, a stranger's 1:1, direct invitation or secret chat tells nothing; a roster contact, a transport's user, a server, someone we wrote to and a room's private message are told; strangers on, or no hints, everyone is} \
    -body {
        set msgs [list \
            [j message -from Bob@Example.com/phone -type chat { j body -body hi }] \
            [j message -from eve@example.net/x -type chat { j body -body spam }] \
            [j message -from 77@telegram.example.com -type chat { j body -body hi }] \
            [j message -from example.net -type chat { j body -body motd }] \
            [j message -from eve@example.net/x -type chat { j body -body "?OTR:AAMD" }] \
            [j message -from eve@example.net -type normal { j x -ns jabber:x:conference -jid r@muc.example.net }] \
            [j message -from room@muc.example.com/Eve -type chat {
                j body -body psst
                j x -ns http://jabber.org/protocol/muc#user
            }] \
            [j message -from carol@example.org/x -type chat { j body -body answer }]]
        set h [hinttest_hints known {bob@example.com} gateways {telegram.example.com} \
            rooms {room@muc.example.com {nick Alice}}]
        list [hinttest_kinds $h $msgs] \
            [hinttest_kinds $h $msgs {carol@example.org}] \
            [hinttest_kinds [hinttest_hints strangers 1] $msgs] \
            [hinttest_kinds {} $msgs]
    } -result {{chat - chat chat - - pm -} {chat - chat chat - - pm chat} {chat chat chat chat secret invite pm chat} {chat chat chat chat secret invite pm chat}}

test hints-an-omemo-message-not-keyed-for-this-device \
    {with this device's OMEMO id in the hints, a contact's OMEMO 0.3 or OMEMO 2 message carrying no key for it is told as unreadable, one keyed for it in either of two elements as any; with no body beside it, held by the server, a room's or a room's private one tells nothing; with no device known everything is told as any} \
    -body {
        set msgs [list \
            [j message -from bob@example.com/phone -type chat {
                j encrypted -ns eu.siacs.conversations.axolotl {
                    j header -sid 1 { j key -rid 7 -body AA; j iv -body AA }
                    j payload -body AAAA
                }
            }] \
            [j message -from bob@example.com/phone -type chat {
                j encrypted -ns eu.siacs.conversations.axolotl {
                    j header -sid 1 { j key -rid 8 -body AA; j iv -body AA }
                    j payload -body AAAA
                }
            }] \
            [j message -from bob@example.com/phone -type chat {
                j encrypted -ns urn:xmpp:omemo:2 {
                    j header -sid 1 {
                        j keys -jid bob@example.com { j key -rid 7 -body AA }
                        j keys -jid Alice@example.com { j key -rid 7 -body AA }
                    }
                    j payload -body AAAA
                }
                j body -body fallback
            }] \
            [j message -from bob@example.com/phone -type chat {
                j encrypted -ns urn:xmpp:omemo:2 {
                    j header -sid 1 {
                        j keys -jid bob@example.com { j key -rid 7 -body AA }
                        j keys -jid alice@example.com { j key -rid 9 -body AA }
                    }
                    j payload -body AAAA
                }
                j body -body fallback
            }]]
        set unkeyed [lindex $msgs 3]
        set bodied [lindex $msgs 1]
        dict set bodied children [concat [dict get $bodied children] [list [j body -body fallback]]]
        set both [lindex $msgs 2]
        dict set both children [concat [dict get [lindex $msgs 1] children] [dict get $both children]]
        set held $unkeyed
        dict set held children [concat [dict get $held children] \
            [list [j delay -ns urn:xmpp:delay -from example.com -stamp 2026-01-01T00:00:00Z]]]
        set pm $unkeyed
        dict set pm children [concat [dict get $pm children] [list [j x -ns http://jabber.org/protocol/muc#user]]]
        set room $unkeyed
        dict set room attrs type groupchat
        lappend msgs $bodied $both $held $pm $room
        lmap hints [list [hinttest_hints strangers 1 device 7] [hinttest_hints strangers 1]] {
            lmap m $msgs {
                set n [::tacky::callinbox::tell $m alice@example.com/res "" $hints]
                expr {$n eq "" ? "-" : [dict exists $n unreadable] ? [dict get $n unreadable] : [dict get $n kind]}
            }
        }
    } -result {{chat - chat not_for_us not_for_us chat - - -} {chat chat chat chat chat chat chat pm groupchat}}

test hints-a-room-message-that-names-us-is-a-mention \
    {with our nick and occupant id in the hints, a room's message is told with mention 1 when a XEP-0372 reference names our room/nick or bare JID, a XEP-0513 mention our occupant id (not noping), a XEP-0461 reply our nick, or, with legacy mentions on, the text our nick as a word; else 0; our own echo tells nothing; a room with no hints is told with mention 0} \
    -body {
        set room room@muc.example.com
        set h [hinttest_hints rooms [list $room {nick Alice occupant_id occ-a}]]
        set hl [hinttest_hints rooms [list $room {nick Alice occupant_id occ-a}] legacy 1]
        set msgs [list \
            [j message -from $room/Ann -type groupchat { j body -body "hello all" }] \
            [j message -from $room/Ann -type groupchat {
                j body -body "Alice: look"
                j reference -ns urn:xmpp:reference:0 -type mention -begin 0 -end 5 -uri xmpp:$room/Alice
            }] \
            [j message -from $room/Ann -type groupchat {
                j body -body "hey you"
                j reference -ns urn:xmpp:reference:0 -type mention -begin 4 -end 7 -uri xmpp:alice@example.com
            }] \
            [j message -from $room/Ann -type groupchat {
                j body -body "hey you"
                j mention -ns urn:xmpp:mentions:0 -begin 4 -end 7 -occupantid occ-a
            }] \
            [j message -from $room/Ann -type groupchat {
                j body -body "hey you"
                j mention -ns urn:xmpp:mentions:0 -begin 4 -end 7 -occupantid occ-a { j noping -ns urn:xmpp:mentions:0 }
            }] \
            [j message -from $room/Ann -type groupchat {
                j body -body "sure"
                j reply -ns urn:xmpp:reply:0 -to $room/Alice -id s1
            }] \
            [j message -from $room/Ann -type groupchat { j body -body "ask alice, she knows" }] \
            [j message -from $room/Ann -type groupchat { j body -body "malice aforethought" }] \
            [j message -from $room/Alice -type groupchat { j body -body "my own words" }]]
        set mentions {}
        foreach hints [list $h $hl {}] {
            lappend mentions [lmap m $msgs {
                set n [::tacky::callinbox::tell $m alice@example.com/res "" $hints]
                expr {$n eq "" ? "-" : [dict get $n mention]}
            }]
        }
        set mentions
    } -result {{0 1 1 1 0 1 0 0 -} {0 1 1 1 0 1 1 0 -} {0 0 0 0 0 0 0 0 0}}

test hints-a-wrapped-room-message-is-told-as-the-rooms \
    {the call tier is in no room: a XEP-0452 mention notification is told as the room's message it forwards, mention 1, and a MUC/Sub messages event from a room the hints name as that room's message (a mention by the same rules); one from a room they do not name, or with no hints, tells nothing} \
    -body {
        set room room@muc.example.com
        set h [hinttest_hints rooms [list $room {nick Alice occupant_id occ-a}]]
        set mmn [j message -from $room -to alice@example.com {
            j mentions -ns urn:xmpp:mmn:0 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j delay -ns urn:xmpp:delay -stamp 2026-12-22T10:00:00Z
                    j message -from $room/Ann -type groupchat -id m1 {
                        j body -body "Alice?"
                        j reference -ns urn:xmpp:reference:0 -type mention -begin 0 -end 5 -uri xmpp:$room/Alice
                        j stanza-id -ns urn:xmpp:sid:0 -by $room -id rs1
                    }
                }
            }
        }]
        set sub [j message -from $room -to alice@example.com {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node urn:xmpp:mucsub:nodes:messages {
                    j item -id rs2 {
                        j message -from $room/Ann -type groupchat -id m2 {
                            j body -body "@Alice"
                            j reply -ns urn:xmpp:reply:0 -to $room/Alice -id rs0
                            j stanza-id -ns urn:xmpp:sid:0 -by $room -id rs2
                        }
                    }
                }
            }
        }]
        set other [hinttest_hints rooms {other@muc.example.com {nick Alice occupant_id ""}}]
        set out {}
        foreach {m hints} [list $mmn $h $sub $h $sub $other $mmn {} $sub {}] {
            set n [::tacky::callinbox::tell $m alice@example.com/res "" $hints]
            lappend out [expr {$n eq "" ? "-" : [list [dict get $n chat] [dict get $n nick] \
                [dict get $n kind] [dict get $n mention] [dict get $n server_id]]}]
        }
        set out
    } -result {{room@muc.example.com Ann groupchat 1 rs1} {room@muc.example.com Ann groupchat 1 rs2} - - -}

test hints-close-main-leaves-the-call-tier-its-hints \
    {close_main writes the full client's hints to accounts.db: messages_from_strangers, the roster's contacts and transports and the chats we wrote in (each address a keyed hash of 24 bits), the OMEMO device, and our nick in each room, hashed too} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        t setting set -key messages_from_strangers -value 0
        set a [callstate_ready alice@example.com]
        callstate_roster $a
        keep_roster_push $a friend@example.com
        $a conn feed [j iq -type set -id push-gw {
            j query -ns jabber:iq:roster { j item -jid telegram.example.com -subscription both }
        }]
        $a muc join -jid room@muc.example.com -nick Ann
        $a conn feed [j presence -from room@muc.example.com/Ann -to alice@example.com/res {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -affiliation member -role participant
                j status -code 110
            }
        }]
        t storage close_main
        set h [::tacky::callinbox::hints [t storage store] alice@example.com]
        set raw [[t storage store] module_get_text [::tacky::callinbox::call_account [t storage store] alice@example.com] callinbox hints]
        set salt [dict get $h salt]
        set me [::tacky::callinbox::room_hint $h room@muc.example.com]
        list [dict get $h strangers] \
            [expr {[::tacky::callinbox::hint_key $salt friend@example.com] in [dict get $h known]}] \
            [expr {[::tacky::callinbox::hint_key $salt telegram.example.com] in [dict get $h gateways]}] \
            [expr {[dict get $me me] eq [::tacky::callinbox::me_key $salt nick room@muc.example.com Ann]}] \
            [dict get $me nick] [string length [lindex [dict get $h known] 0]] \
            [string first friend@ $raw] [string first room@ $raw] [string first Ann $raw]
    } -result {0 1 1 1 {} 6 -1 -1 -1}

test hints-the-call-tier-tells-nothing-of-a-strangers-message-but-keeps-it \
    {after close_main with messages_from_strangers off a stranger's message to the call tier is sealed and acked as ever but tells no notify <Sealed>; a contact's is told; once we wrote to the stranger from another device, their answer is told} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        t setting set -key messages_from_strangers -value 0
        set a [callstate_ready alice@example.com]
        callstate_roster $a
        keep_roster_push $a friend@example.com
        t storage close_main
        closetest_capture
        set c [callstate_ready alice@example.com]
        $c conn feed [closetest_chat alice@example.com eve@example.net/x m1 "spam"]
        $c conn feed [closetest_chat alice@example.com friend@example.com/x m2 "hi"]
        $c conn feed [j message -from alice@example.com -to alice@example.com/res {
            j sent -ns urn:xmpp:carbons:2 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j message -from alice@example.com/laptop -to eve@example.net -type chat -id o1 { j body -body "who?" }
                }
            }
        }]
        $c conn feed [closetest_chat alice@example.com eve@example.net/x m3 "me"]
        list [lmap e [closetest_events notify <Sealed>] { dict get $e -chat }] \
            [closetest_inbox alice@example.com]
    } -result {{friend@example.com eve@example.net} 4}

# The push review of 2026-12-22, M8: the walk said how many, never who, so
# after the unlock the replay alerted per chat with nothing to match an
# earlier notice (a push's) against.
test walk-the-call-tier-walk-tells-who-of-each-message-with-its-ids \
    {the call tier's archive walk tells each sealed page's messages as notify <Sealed> in their order, with the message's id, its archive id as server_id and its archive stamp as timestamp; a message of ours on the page is told as <SealedRead> for its chat, and what came there before it is not told} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        walktest_full_with_cursor
        t storage close_main
        closetest_capture
        set c [callstate_ready alice@example.com]
        set q [walktest_query $c]
        set s1 [clock format [expr {[clock seconds] + 60}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
        set s2 [clock format [expr {[clock seconds] + 120}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
        set s3 [clock format [expr {[clock seconds] + 180}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
        walktest_answer $c $q [list \
            a1 $s1 [walktest_msg peer@example.com/phone alice@example.com/x m1 "while locked"] \
            a2 $s2 [walktest_msg alice@example.com/laptop peer@example.com m2 "mine elsewhere"] \
            a3 $s3 [walktest_msg other@example.com/pc alice@example.com m3 "later"]]
        set sealed [lmap e [closetest_events notify <Sealed>] {
            list [dict get $e -chat] [dict get $e -id] [dict get $e -server_id] \
                [expr {[dict get $e -timestamp] == [ParseTimestamp $s1] ? "s1"
                     : [dict get $e -timestamp] == [ParseTimestamp $s3] ? "s3" : "other"}]
        }]
        set read [lmap e [closetest_events notify <SealedRead>] {
            list [dict get $e -chat] [expr {[dict get $e -timestamp] == [ParseTimestamp $s2]}]
        }]
        list $sealed $read
    } -result {{{other@example.com m3 a3 s3}} {{peer@example.com 1}}}

# -- The review of the above (2026-12-24, PRs 108 to 110) -----------------------

# What was told since the capture, in order: {S chat server_id} for a
# <Sealed>, {R chat} for a <SealedRead>.
proc told_seq {} {
    set out {}
    foreach e $::closetest_events {
        if {[lindex $e 0] ne "notify"} continue
        set a [lrange $e 2 end]
        switch [lindex $e 1] {
            <Sealed> { lappend out [list S [dict get $a -chat] [dict get $a -server_id]] }
            <SealedRead> { lappend out [list R [dict get $a -chat]] }
        }
    }
    return $out
}
proc told_stamp {{secs 0}} {
    clock format [expr {[clock seconds] + $secs}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1
}
# A sent carbon of a message our laptop wrote to $to.
proc told_wrote {to} {
    j message -from alice@example.com -to alice@example.com/res {
        j sent -ns urn:xmpp:carbons:2 {
            j forwarded -ns urn:xmpp:forward:0 {
                j message -from alice@example.com/laptop -to $to -type chat -id o1 { j body -body "who?" }
            }
        }
    }
}
proc told_mmn {room {id m1}} {
    j message -from $room -to alice@example.com {
        j mentions -ns urn:xmpp:mmn:0 {
            j forwarded -ns urn:xmpp:forward:0 {
                j message -from $room/Boss -type groupchat -id $id {
                    j body -body "ring ring"
                    j stanza-id -ns urn:xmpp:sid:0 -by $room -id s-$id
                }
            }
        }
    }
}
proc told_relayed {room inviter {id i1}} {
    j message -from $room -to alice@example.com -id $id {
        j x -ns http://jabber.org/protocol/muc#user { j invite -from $inviter }
    }
}

# -- A host that says what it showed (`notify confirms`, since 1.5-rc3) --------

# Message $n of $from in alice's archive, live.
proc said_live {n from} {
    j message -from $from/x -to alice@example.com -type chat -id o$n {
        j body -body "line $n"
        j stanza-id -ns urn:xmpp:sid:0 -by alice@example.com -id S$n
    }
}
# What was given since the capture: {server_id again more} of each <Sealed>,
# `more` - where the event has none.
proc said_given {} {
    lmap e [closetest_events notify <Sealed>] {
        list [dict get $e -server_id] [dict getdef $e -again 0] [dict getdef $e -more -]
    }
}
# The next process of the locked host: its walk brings nothing new, and what
# is given again is read from PAGE ({archive-id stamp message ...}). Answers
# whether <CatchupDone> had come before, and after.
proc said_next {page} {
    closetest_capture
    set c [callstate_ready alice@example.com]
    set q [walktest_query $c]
    walktest_answer $c $q {}
    set out [llength [closetest_events message <CatchupDone>]]
    set again [walktest_query $c]
    if {$again ne $q} { walktest_answer $c $again $page }
    lappend out [llength [closetest_events message <CatchupDone>]]
}
proc said_open {on} {
    uplevel 1 {
        closetest_open $K1 $K2
        walktest_full_with_cursor
        t setting set -key messages_from_strangers -value 1
        t setting set -key notify_delay_ms -value 0
    }
    t notify set -acc alice@example.com -chat muted@example.com -muted 1
    t storage close_main
    if {$on} { t notify confirms -value 1 }
    closetest_capture
}
proc said_page {args} {
    set out {}
    foreach {n from} $args {
        lappend out S$n [told_stamp $n] [walktest_msg $from/x alice@example.com o$n "line $n"]
    }
    return $out
}
# The unlock's notices: {server_id told quiet}.
proc said_unlocked {K2} {
    closetest_capture
    t storage unlock -mainKey $K2
    callstate_ready alice@example.com
    set ::closetest_wait 0
    after 200 {set ::closetest_wait 1}
    vwait ::closetest_wait
    lsort [lmap e [closetest_events notify <Notify>] {
        list [dict get $e -server_id] [dict getdef $e -told ""] [dict get $e -quiet]
    }]
}

# The app killed as it stands: its files as they are now, and a new process.
proc said_kill {} {
    uplevel 1 {
        file copy $cfg $cfg.kill
        t destroy
        file delete -force $cfg
        file rename $cfg.kill $cfg
        tacky_type create ::t -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
    }
}

test said-a-message-counts-as-told-once-the-host-says-so \
    {given while locked: shown with its words, by its sender's name, not at all, and never said; the next process gives the last alone again, before its walk is told as done, and the one after it nothing once said; the unlock brings the words of the second with no sound and rings for the third and the fourth, but not in a muted chat} \
    {*}$tiers_env -body {
        said_open 1
        set c [callstate_ready alice@example.com]
        set froms {1 a@example.com 2 b@example.com 3 c@example.com 4 d@example.com 5 muted@example.com 6 e@example.com}
        foreach {n from} $froms { $c conn feed [said_live $n $from] }
        set out [list [llength [said_given]]]
        foreach {chat ids shown} {
            a@example.com S1 words b@example.com o2 name c@example.com S3 nothing muted@example.com S5 nothing
        } { lappend out [t notify told -acc alice@example.com -chat $chat -ids $ids -shown $shown] }
        lappend out [t notify told -acc alice@example.com -chat a@example.com -ids S1]
        $c destroy
        lappend out [said_next [said_page {*}$froms]] [said_given]
        t notify told -acc alice@example.com -chat e@example.com -ids S6 -shown words
        [t client alice@example.com] destroy
        said_next [said_page {*}$froms]
        lappend out [said_given] [said_unlocked $K2]
    } -cleanup "catch {t notify confirms -value 0}\n[dict get $tiers_env -cleanup]" \
    -result {6 1 1 1 1 0 {0 1} {{S4 1 -} {S6 1 -}} {{S4 1 -}} {{S2 name 1} {S3 {} 0} {S4 {} 0}}}

test said-a-host-that-says-nothing-is-taken-to-have-shown-it \
    {without `notify confirms` a message given while locked is told: not given again, not told of after the unlock, as ever} \
    {*}$tiers_env -body {
        said_open 0
        set c [callstate_ready alice@example.com]
        $c conn feed [said_live 1 a@example.com]
        $c destroy
        list [said_next [said_page 1 a@example.com]] [said_given] [said_unlocked $K2]
    } -result {{1 1} {} {}}

test said-what-was-read-elsewhere-is-not-given-again \
    {given and never said, then read on another device while no process ran, or live: not given again} \
    {*}$tiers_env -body {
        said_open 1
        set c [callstate_ready alice@example.com]
        foreach {n from} {1 a@example.com 2 b@example.com 3 c@example.com} { $c conn feed [said_live $n $from] }
        $c conn feed [told_wrote a@example.com]
        $c destroy
        closetest_capture
        set c [callstate_ready alice@example.com]
        walktest_answer $c [walktest_query $c] [list \
            S9 [told_stamp 9] [walktest_msg alice@example.com/laptop b@example.com o9 "mine elsewhere"]]
        walktest_answer $c [walktest_query $c] [said_page 1 a@example.com 2 b@example.com 3 c@example.com]
        said_given
    } -cleanup "catch {t notify confirms -value 0}\n[dict get $tiers_env -cleanup]" -result {{S3 1 -}}

test said-again-is-bounded-and-leaves-no-chat-out \
    {sixty never said, fifty-eight of them one chat's: fifty are given again, in their order, the two other chats' among them though they are the oldest, and the last says ten were left out} \
    {*}$tiers_env -body {
        said_open 1
        set c [callstate_ready alice@example.com]
        set froms {1 a@example.com 2 b@example.com}
        for {set n 3} {$n <= 60} {incr n} { lappend froms $n loud@example.com }
        foreach {n from} $froms { $c conn feed [said_live $n $from] }
        $c destroy
        said_next [said_page {*}$froms]
        set got [said_given]
        list [llength $got] [lrange $got 0 2] [lindex $got end]
    } -cleanup "catch {t notify confirms -value 0}\n[dict get $tiers_env -cleanup]" \
    -result {50 {{S1 1 -} {S2 1 -} {S13 1 -}} {S60 1 10}}

test said-by-name-and-then-with-its-words \
    {a message shown by its sender's name and later with its words is told: the unlock says nothing of it, whichever of its ids the host names} \
    {*}$tiers_env -body {
        said_open 1
        set c [callstate_ready alice@example.com]
        foreach {n from} {1 a@example.com 2 b@example.com} { $c conn feed [said_live $n $from] }
        foreach {chat id shown} {a@example.com S1 name b@example.com S2 name a@example.com S1 words} {
            t notify told -acc alice@example.com -chat $chat -ids $id -shown $shown
        }
        $c destroy
        list [said_next [said_page 1 a@example.com 2 b@example.com]] [said_given] [said_unlocked $K2]
    } -cleanup "catch {t notify confirms -value 0}\n[dict get $tiers_env -cleanup]" \
    -result {{1 1} {} {{S2 name 1}}}

test said-too-late-is-said-all-the-same \
    {the host is slow and the unlock comes first: <Notify> rings at once, waiting for no word; the word that comes after it counts: with the app killed while unlocked, neither the next locked process nor the next unlock tells of the message again} \
    {*}$tiers_env -body {
        said_open 1
        set c [callstate_ready alice@example.com]
        $c conn feed [said_live 1 a@example.com]
        set out [list [said_unlocked $K2]]
        lappend out [t notify told -acc alice@example.com -chat a@example.com -ids S1 -shown words]
        said_kill
        t storage unlock -key $K1
        t notify confirms -value 1
        lappend out [said_next [said_page 1 a@example.com]] [said_given] [said_unlocked $K2]
    } -cleanup "catch {t notify confirms -value 0}\n[dict get $tiers_env -cleanup]" \
    -result {{{S1 {} 0}} 0 {1 1} {} {}}

test said-nothing-and-the-app-killed-open \
    {given while locked and never said a word of, in a muted chat too; the unlock's catch-up ends and the app is killed: they were the open client's to judge, and the next locked process gives none again} \
    {*}$tiers_env -body {
        said_open 1
        set c [callstate_ready alice@example.com]
        $c conn feed [said_live 1 a@example.com]
        $c conn feed [said_live 5 muted@example.com]
        t storage unlock -mainKey $K2
        walktest_run_complete [callstate_ready alice@example.com]
        said_kill
        t storage unlock -key $K1
        t notify confirms -value 1
        list [said_next [said_page 1 a@example.com 5 muted@example.com]] [said_given]
    } -cleanup "catch {t notify confirms -value 0}\n[dict get $tiers_env -cleanup]" \
    -result {{1 1} {}}

test said-of-a-push-before-the-message-is-here \
    {ids the library does not know yet, of notices a push made: kept, locked or open, and matched when the message comes, by its archive id or its sender's: shown with its words nothing tells of it, by name <Notify> brings the words silently, `nothing` leaves it; the sender's id said once speaks for one message} \
    {*}$tiers_env -body {
        said_open 1
        set c [callstate_ready alice@example.com]
        foreach {chat id shown} {a@example.com S1 words b@example.com o2 words c@example.com S3 name d@example.com S4 nothing} {
            t notify told -acc alice@example.com -chat $chat -ids $id -shown $shown
        }
        foreach {n from} {1 a@example.com 2 b@example.com 3 c@example.com 4 d@example.com} { $c conn feed [said_live $n $from] }
        # (another message, by the id its sender used before)
        $c conn feed [j message -from b@example.com/x -to alice@example.com -type chat -id o2 {
            j body -body again
            j stanza-id -ns urn:xmpp:sid:0 -by alice@example.com -id S22
        }]
        set out [list [said_given] [said_unlocked $K2]]
        set f [t client alice@example.com]
        foreach {chat id shown} {a@example.com S6 words b@example.com o7 name} {
            t notify told -acc alice@example.com -chat $chat -ids $id -shown $shown
        }
        closetest_capture
        foreach {n from} {6 a@example.com 7 b@example.com} { $f conn feed [said_live $n $from] }
        set ::closetest_wait 0
        after 200 {set ::closetest_wait 1}
        vwait ::closetest_wait
        lappend out [lmap e [closetest_events notify <Notify>] {
            list [dict get $e -server_id] [dict getdef $e -told ""] [dict get $e -quiet]
        }]
    } -cleanup "catch {t notify confirms -value 0}\n[dict get $tiers_env -cleanup]" \
    -result {{{S4 0 -} {S22 0 -}} {{S22 {} 0} {S3 name 1} {S4 {} 0}} {{S7 name 1}}}

# The next process of the locked host, its walk ended empty: its client, and
# the query it reads the archive again with ("" for none).
proc said_restart {} {
    closetest_capture
    set c [callstate_ready alice@example.com]
    set q [walktest_query $c]
    walktest_answer $c $q {}
    set again [walktest_query $c]
    list $c [if {$again ne $q} { string cat $again }]
}
# Bounds of a query's form, {start end}, as microseconds.
proc said_span {iq} {
    set out {}
    foreach name {start end} {
        set v ""
        foreach f [xsearch $iq query -ns urn:xmpp:mam:2 x -ns jabber:x:data field] {
            if {[xsearch $f -get @var] eq $name} { set v [xsearch $f value -get body] }
        }
        lappend out [expr {$v eq "" ? "" : [clock scan [string range $v 0 18] -format %Y-%m-%dT%H:%M:%S -gmt 1]}]
    }
    return $out
}

test said-again-cut-short-is-tried-with-the-next-stream \
    {the archive's answer to the second reading is an error: the walk's end is told all the same, and the next session of the same process reads again and gives it, once} \
    {*}$tiers_env -body {
        said_open 1
        set c [callstate_ready alice@example.com]
        $c conn feed [said_live 1 a@example.com]
        $c destroy
        lassign [said_restart] c q
        walktest_refuse $c $q internal-server-error
        set out [list [said_given] [llength [closetest_events message <CatchupDone>]]]
        lassign [said_restart] c q
        walktest_answer $c $q [said_page 1 a@example.com]
        lappend out [said_given]
        lassign [said_restart] c q
        lappend out [said_given] $q
    } -cleanup "catch {t notify confirms -value 0}\n[dict get $tiers_env -cleanup]" \
    -result {{} 1 {{S1 1 -}} {} {}}

test said-again-never-answered-and-the-next-session \
    {the second reading is never answered and a new session comes: it does not begin with the last one's <CatchupDone>, which stops a host a push woke; its own walk ends, reads again and tells one end} \
    {*}$tiers_env -body {
        said_open 1
        set c [callstate_ready alice@example.com]
        $c conn feed [said_live 1 a@example.com]
        $c destroy
        lassign [said_restart] c q
        set out [list [expr {$q ne ""}] [llength [closetest_events message <CatchupDone>]]]
        set c [callstate_ready alice@example.com]
        lappend out [llength [closetest_events message <CatchupDone>]]
        set q [walktest_query $c]
        walktest_answer $c $q {}
        set again [walktest_query $c]
        lappend out [llength [closetest_events message <CatchupDone>]] [said_given]
        if {$again ne $q} { walktest_answer $c $again [said_page 1 a@example.com] }
        lappend out [llength [closetest_events message <CatchupDone>]] [said_given]
    } -cleanup "catch {t notify confirms -value 0}\n[dict get $tiers_env -cleanup]" \
    -result {1 0 0 0 {} 1 {{S1 1 -}}}

test said-of-one-given-live-with-no-archive-id-and-met-by-a-walk \
    {given live with no archive id, met by a later walk of the same process: not given again to the same host, and confirmed by the id it was given with} \
    {*}$tiers_env -body {
        said_open 1
        set c [callstate_ready alice@example.com]
        walktest_answer $c [walktest_query $c] {}
        $c conn feed [j message -from a@example.com/x -to alice@example.com -type chat -id o1 { j body -body "line 1" }]
        set c [callstate_ready alice@example.com]
        set q [walktest_query $c]
        walktest_answer $c $q [said_page 1 a@example.com]
        set out [list [llength [said_given]] [expr {[walktest_query $c] ne $q}]]
        lappend out [t notify told -acc alice@example.com -chat a@example.com -ids o1 -shown words]
        $c destroy
        said_restart
        lappend out [said_given]
    } -cleanup "catch {t notify confirms -value 0}\n[dict get $tiers_env -cleanup]" \
    -result {1 0 1 {}}

test said-the-names-of-those-given-are-cut-whole \
    {one more than twice what the record holds given by a process: it knows as many as the record holds, the newest, by their ids alone; the newest is confirmed, and none of them is asked for again} \
    {*}$tiers_env -body {
        set max $::tacky::callinbox::TOLD_MAX
        set ::tacky::callinbox::TOLD_MAX 3
        said_open 1
        set c [callstate_ready alice@example.com]
        for {set n 1} {$n <= 7} {incr n} { $c conn feed [said_live $n a@example.com] }
        foreach {name var} {keys CallGivenKeys ids CallGivenIds told CallTold} {
            set $name [set [info object namespace $c]::$var]
        }
        set out [list [llength [said_given]] [dict size $keys] [lsort -unique [dict values $keys]] \
            [lsort [lmap name [dict keys $ids] { lindex $name 1 }]] \
            [expr {[lsort [dict keys $keys]] eq [lsort [dict keys [dict get $told given]]]}]]
        lappend out [t notify told -acc alice@example.com -chat a@example.com -ids o7 -shown words] \
            [$c CallAgainSpan]
    } -cleanup "set ::tacky::callinbox::TOLD_MAX \$max\ncatch {t notify confirms -value 0}\n[dict get $tiers_env -cleanup]" \
    -result {7 3 1 {S5 S6 S7 o5 o6 o7} 1 1 {{} {}}}

test said-a-call-waits-for-the-walk-alone \
    {the walk is over for a caller who waits for it before what was given is read again} \
    {*}$tiers_env -body {
        said_open 1
        set c [callstate_ready alice@example.com]
        $c conn feed [said_live 1 a@example.com]
        $c destroy
        set over {}
        lassign [said_restart] c q
        set walking [set [$c info vars CallWalking]]
        list [expr {$q ne ""}] $walking [llength [closetest_events message <CatchupDone>]]
    } -cleanup "catch {t notify confirms -value 0}\n[dict get $tiers_env -cleanup]" \
    -result {1 0 0}

test said-the-time-is-the-servers \
    {a message our server held for an hour before it came: the second reading starts before the time the server had it, and ends shortly after it} \
    {*}$tiers_env -body {
        said_open 1
        set c [callstate_ready alice@example.com]
        $c conn feed [j message -from a@example.com/x -to alice@example.com -type chat -id o1 {
            j body -body "line 1"
            j delay -ns urn:xmpp:delay -from example.com -stamp [told_stamp -3600]
            j stanza-id -ns urn:xmpp:sid:0 -by alice@example.com -id S1
        }]
        $c destroy
        lassign [said_restart] c q
        lassign [said_span $q] from to
        set now [clock seconds]
        list [expr {$from <= $now - 3600}] [expr {$to < $now - 3000}]
    } -cleanup "catch {t notify confirms -value 0}\n[dict get $tiers_env -cleanup]" \
    -result {1 1}

test said-read-elsewhere-before-it-came-here \
    {the walk's page has the read of a chat after two messages of it, one given by an earlier process and one it brings: neither is given again, now or by the next process; what came after the read is} \
    {*}$tiers_env -body {
        said_open 1
        set c [callstate_ready alice@example.com]
        $c conn feed [said_live 1 a@example.com]
        $c destroy
        closetest_capture
        set c [callstate_ready alice@example.com]
        walktest_answer $c [set q [walktest_query $c]] [list \
            S1 [told_stamp -4] [walktest_msg a@example.com/x alice@example.com o1 "line 1"] \
            S2 [told_stamp -3] [walktest_msg a@example.com/x alice@example.com o2 "line 2"] \
            S9 [told_stamp -2] [walktest_msg alice@example.com/laptop a@example.com o9 "mine elsewhere"] \
            S3 [told_stamp -1] [walktest_msg a@example.com/x alice@example.com o3 "line 3"]]
        set out [list [said_given] [string equal $q [walktest_query $c]]]
        $c destroy
        lassign [said_restart] c q
        walktest_answer $c $q [said_page 1 a@example.com 2 a@example.com 3 a@example.com]
        lappend out [said_given]
    } -cleanup "catch {t notify confirms -value 0}\n[dict get $tiers_env -cleanup]" \
    -result {{{S3 0 -}} 1 {{S3 1 -}}}

test said-a-read-point-counts-up-to-its-own-message \
    {three given and never confirmed, the read point on the second as the next process comes: the third alone is given again} \
    {*}$tiers_env -body {
        said_open 1
        set c [callstate_ready alice@example.com]
        foreach n {1 2 3} { $c conn feed [said_live $n a@example.com] }
        $c destroy
        closetest_capture
        set c [callstate_ready alice@example.com]
        readpts_answer $c [readpts_ask $c] [list a@example.com S2 alice@example.com]
        set q [walktest_query $c]
        walktest_answer $c $q {}
        walktest_answer $c [walktest_query $c] [said_page 1 a@example.com 2 a@example.com 3 a@example.com]
        said_given
    } -cleanup "catch {t notify confirms -value 0}\n[dict get $tiers_env -cleanup]" \
    -result {{S3 1 -}}

test said-not-in-the-archive-is-left-to-the-unlock \
    {a reading that went through without the message: the next process asks no more for it, and the unlock rings} \
    {*}$tiers_env -body {
        said_open 1
        set c [callstate_ready alice@example.com]
        foreach {n from} {1 a@example.com 2 b@example.com} { $c conn feed [said_live $n $from] }
        $c destroy
        lassign [said_restart] c q
        walktest_answer $c $q [said_page 2 b@example.com]
        set out [list [said_given]]
        t notify told -acc alice@example.com -chat b@example.com -ids S2
        $c destroy
        lassign [said_restart] c q
        lappend out $q [said_unlocked $K2]
    } -cleanup "catch {t notify confirms -value 0}\n[dict get $tiers_env -cleanup]" \
    -result {{{S2 1 -}} {} {{S1 {} 0}}}

test said-again-reads-three-pages-before-the-end-is-told \
    {an archive that goes on: after three pages the walk's end is told, what those pages would have had and did not is asked for no more} \
    {*}$tiers_env -body {
        said_open 1
        set c [callstate_ready alice@example.com]
        $c conn feed [said_live 1 a@example.com]
        $c destroy
        lassign [said_restart] c q
        set pages 0
        while {![llength [closetest_events message <CatchupDone>]] && $pages < 9} {
            incr pages
            walktest_answer $c $q [list P$pages [told_stamp 7200] [walktest_msg alice@example.com/x z@example.com p$pages mine]] false
            set q [walktest_query $c]
        }
        $c destroy
        list $pages [said_given] [lindex [said_restart] 1]
    } -cleanup "catch {t notify confirms -value 0}\n[dict get $tiers_env -cleanup]" \
    -result {3 {} {}}

test said-those-past-fifty-wait-for-the-unlock \
    {sixty never confirmed: fifty are given again, and the ten left out by no later process} \
    {*}$tiers_env -body {
        said_open 1
        set c [callstate_ready alice@example.com]
        set froms {}
        for {set n 1} {$n <= 60} {incr n} { lappend froms $n c$n@example.com }
        foreach {n from} $froms { $c conn feed [said_live $n $from] }
        $c destroy
        said_next [said_page {*}$froms]
        set first [llength [said_given]]
        [t client alice@example.com] destroy
        said_next [said_page {*}$froms]
        list $first [llength [said_given]] [lindex [said_given] 0] [lindex [said_given] end]
    } -cleanup "catch {t notify confirms -value 0}\n[dict get $tiers_env -cleanup]" \
    -result {50 50 {S11 1 -} {S60 1 -}}

test said-shown-has-three-words {any other is refused, locked or not, and changes nothing} \
    {*}$tiers_env -body {
        said_open 1
        callstate_ready alice@example.com
        set out [list [catch {t notify told -acc alice@example.com -chat a@example.com -ids S1 -shown loud} e o] [dict get $o -errorcode]]
        t storage unlock -mainKey $K2
        lappend out [catch {t notify told -acc alice@example.com -chat a@example.com -ids S1 -shown loud} e o] [dict get $o -errorcode]
    } -cleanup "catch {t notify confirms -value 0}\n[dict get $tiers_env -cleanup]" \
    -result {1 {TACKY NOTIFY ARGS} 1 {TACKY NOTIFY ARGS}}


test hints-whom-we-wrote-to-outlives-the-call-tiers-client \
    {we wrote to a stranger from another device, by a live carbon or on the walk's page; the call tier's process is killed and a new client tells of the answer, as the unlock's full tier files it with no <Blocked>} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        set a [walktest_full_with_cursor]
        t setting set -key messages_from_strangers -value 0
        callstate_roster $a
        t storage close_main
        closetest_capture
        set c [callstate_ready alice@example.com]
        $c conn feed [told_wrote eve@example.net]
        walktest_answer $c [walktest_query $c] [list \
            a1 [told_stamp] [walktest_msg alice@example.com/laptop dan@example.net o2 "and you?"]]
        $c destroy
        closetest_capture
        set c [callstate_ready alice@example.com]
        $c conn feed [closetest_chat alice@example.com eve@example.net/x m3 "me"]
        $c conn feed [closetest_chat alice@example.com dan@example.net/x m4 "me too"]
        $c conn feed [closetest_chat alice@example.com mallory@example.net/x m5 "spam"]
        set told [lmap e [closetest_events notify <Sealed>] { dict get $e -chat }]
        t storage unlock -mainKey $K2
        callstate_ready alice@example.com
        set raw [[t storage store] module_get_text [::tacky::callinbox::call_account [t storage store] alice@example.com] callinbox hints]
        list $told [lmap e [closetest_events message <Blocked>] { dict get $e -from }] \
            [string first eve $raw]
    } -result {{eve@example.net dan@example.net} mallory@example.net -1}

test hints-a-contact-added-on-another-device-is-no-stranger \
    {a roster push to the call tier (its stream the full client's) is answered and its contact, at a subscription or asked for, no stranger from then on, for a later client too; one from anyone else is refused and admits nobody} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        t setting set -key messages_from_strangers -value 0
        set a [callstate_ready alice@example.com]
        callstate_roster $a
        t storage close_main
        set c [callstate_ready alice@example.com]
        $c conn clear
        foreach {id from jid sub ask} {
            p1 alice@example.com eve@example.net both ""
            p2 alice@example.com dan@example.net none subscribe
            p3 alice@example.com bob@example.net none ""
            p4 mallory@example.net mallory@example.net both ""
        } {
            $c conn feed [j iq -type set -id $id -from $from {
                j query -ns jabber:iq:roster {
                    if {$ask eq ""} { j item -jid $jid -subscription $sub } else {
                        j item -jid $jid -subscription $sub -ask $ask
                    }
                }
            }]
        }
        set answers [lmap w [$c conn get_written] {
            if {[xsearch $w -get @id] ni {p1 p2 p3 p4}} continue
            xsearch $w -get @type
        }]
        $c destroy
        closetest_capture
        set c [callstate_ready alice@example.com]
        foreach j {eve dan bob mallory} {
            $c conn feed [closetest_chat alice@example.com $j@example.net/x m-$j hi]
        }
        list $answers [lmap e [closetest_events notify <Sealed>] { dict get $e -chat }]
    } -result {{result result result error} {eve@example.net dan@example.net}}

test hints-an-unknown-rooms-traffic-is-a-strangers \
    {a XEP-0452 notification is told only from a room the hints name, strangers on or off, a body beside it or not; with strangers off a private or groupchat message of another room and a relayed invitation of one whose inviter is a stranger tell nothing, an invitation by a contact or by the room's own occupant is told} \
    -body {
        set known room@muc.example.com
        set fake fake@evil.example
        set decoy [told_mmn $fake]
        dict lappend decoy children [j body -ns jabber:client -body "ring ring"]
        set msgs [list [told_mmn $known] [told_mmn $fake] $decoy \
            [j message -from $fake/Eve -type chat { j body -body hi; j x -ns http://jabber.org/protocol/muc#user }] \
            [j message -from $fake/Eve -type groupchat { j body -body hi }] \
            [told_relayed $known eve@example.net] \
            [told_relayed $fake eve@example.net] \
            [told_relayed $fake bob@example.com/phone] \
            [told_relayed $fake $fake/Boss]]
        set base [list known {bob@example.com} rooms [list $known {nick Alice}]]
        list [hinttest_kinds [hinttest_hints {*}$base] $msgs] \
            [hinttest_kinds [hinttest_hints {*}$base strangers 1] $msgs]
    } -result {{groupchat - - - - invite - invite invite} {groupchat - - pm groupchat invite invite invite invite}}

test hints-an-unknown-services-invitation-is-left-to-the-unlock \
    {with strangers off a relayed invitation of a room we do not know, naming the "room" itself as its inviter, is told only from a service we know: one of the hints' domains, a gateway's, one under our own server; from any other address nothing is told, but one naming a contact is; with the domains not known, or strangers on, it is told as before} \
    -body {
        set msgs {}
        foreach room {fake@evil.example a@muc.example.org b@telegram.example.com c@conference.example.com room@muc.example.net} {
            lappend msgs [told_relayed $room $room/Boss] [told_relayed $room bob@example.com/phone]
        }
        set base [list known {bob@example.com} gateways {telegram.example.com} rooms {room@muc.example.net {nick Alice}}]
        list [hinttest_kinds [hinttest_hints {*}$base domains {muc.example.org muc.example.net}] $msgs] \
            [hinttest_kinds [hinttest_hints {*}$base] [lrange $msgs 0 1]] \
            [hinttest_kinds [hinttest_hints {*}$base domains {} strangers 1] [lrange $msgs 0 1]]
    } -result {{- invite invite invite invite invite invite invite invite invite} {invite invite} {invite invite}}

test hints-our-nick-is-looked-for-in-the-start-of-a-long-message \
    {with legacy mentions on, our nick is found up to NICK_SCAN characters into a body and not looked for past them} \
    -body {
        set scan $::tacky::callinbox::NICK_SCAN
        set ::tacky::callinbox::NICK_SCAN 20
        try {
            set room room@muc.example.com
            set h [hinttest_hints rooms [list $room {nick Al}] legacy 1]
            lmap pad {5 18 19 40} {
                set m [j message -from $room/Bob -type groupchat -id m1 { j body -body "[string repeat . $pad]Al" }]
                dict get [::tacky::callinbox::tell $m alice@example.com/res "" $h] mention
            }
        } finally { set ::tacky::callinbox::NICK_SCAN $scan }
    } -result {1 1 0 0}

test hints-our-own-echo-is-known-by-the-occupant-id \
    {our other device under another nick is our own echo by its occupant id, and whoever took our nick with an id of their own is not; with no id on either side the nick decides, as it is written} \
    -body {
        set room room@muc.example.com
        set msgs [lmap {nick occ} {Alice2 occ-a Alice occ-b Alice {} alice {} Bob occ-b} {
            j message -from $room/$nick -type groupchat {
                j body -body hi
                if {$occ ne ""} { j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ }
            }
        }]
        list [hinttest_kinds [hinttest_hints rooms [list $room {nick Alice occupant_id occ-a}]] $msgs] \
            [hinttest_kinds [hinttest_hints rooms [list $room {nick Alice}]] $msgs]
    } -result {{- groupchat - groupchat groupchat} {groupchat - - groupchat groupchat}}

test hints-what-cannot-be-read-opens-the-door \
    {a roster never filed (the lock right after the sign-in), or one whose read fails, makes no stranger of anyone: everyone is told of; a roster filed empty is a roster} \
    {*}$tiers_env -body {
        set out {}
        foreach case {unfiled failing empty} {
            closetest_open $K1 $K2
            t setting set -key messages_from_strangers -value 0
            set a [callstate_ready alice@example.com]
            if {$case ne "unfiled"} { callstate_roster $a }
            if {$case eq "failing"} {
                mock_rename ::tacky_messagestore ownChats ownChats.real
                mock_proc ::tacky_messagestore ownChats {} { error "disk I/O error" }
            }
            t storage close_main
            if {$case eq "failing"} {
                mock_rename ::tacky_messagestore ownChats {}
                mock_rename ::tacky_messagestore ownChats.real ownChats
            }
            lappend out [dict get [::tacky::callinbox::hints [t storage store] alice@example.com] strangers]
            t storage lock
        }
        set out
    } -result {1 1 0}

test hints-a-lock-before-the-session-keeps-what-the-call-tier-learnt \
    {the main tier opened and closed again with no session between: whom the call tier admitted and what it told stay, their rows still sealed} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        t setting set -key messages_from_strangers -value 0
        set a [callstate_ready alice@example.com]
        callstate_roster $a
        t storage close_main
        set c [callstate_ready alice@example.com]
        $c conn feed [told_wrote eve@example.net]
        $c destroy
        t storage unlock -mainKey $K2
        t client alice@example.com
        set rows [closetest_inbox alice@example.com]
        t storage close_main
        closetest_capture
        set c [callstate_ready alice@example.com]
        $c conn feed [closetest_chat alice@example.com eve@example.net/x m3 "me"]
        list $rows [llength [closetest_events notify <Sealed>]]
    } -result {1 1}

test closemain-an-old-read-is-no-news-to-a-new-process \
    {a chat read here before the lock, its message filed since the cursor: neither the call tier of a process started since, which knows no read point, nor the next one takes that point for a read on another device, so the notice of a new message stays; a point naming a message told of since is one, told once, by either; one that names a message told of before others of this session is told with a time that leaves theirs} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        set a [walktest_full_with_cursor]
        readpts_answer $a [readpts_ask $a] [list bob@example.com b1 alice@example.com]
        proc bobsays {c sid} {
            $c conn feed [j message -from bob@example.com/p -to alice@example.com/res -type chat -id m$sid {
                j body -body $sid
                j stanza-id -ns urn:xmpp:sid:0 -id $sid -by alice@example.com
            }]
        }
        bobsays $a b1
        t storage close_main
        set out {}
        foreach {says at} {b2 b1  b3 b1  "" b3  "" b3} {
            # The process killed: a client that was told nothing.
            [t client alice@example.com] destroy
            closetest_capture
            set c [callstate_ready alice@example.com]
            set iq [readpts_ask $c]
            if {$says ne ""} { bobsays $c $says }
            readpts_answer $c $iq [list bob@example.com $at alice@example.com]
            lappend out [lmap e [closetest_events notify <Sealed>] { dict get $e -server_id }] \
                [llength [closetest_events notify <SealedRead>]]
        }
        # In one session: b4 and b5 told, b4 read elsewhere.
        closetest_capture
        set iq [readpts_session $c]
        bobsays $c b4
        after 2
        bobsays $c b5
        readpts_answer $c $iq [list bob@example.com b4 alice@example.com]
        lassign [lmap e [closetest_events notify <Sealed>] { dict get $e -timestamp }] t4 t5
        set r [dict get [lindex [closetest_events notify <SealedRead>] 0] -timestamp]
        lappend out [expr {$r >= $t4 && $r < $t5}]
    } -cleanup "[dict get $tiers_env -cleanup]; catch {rename bobsays {}}" \
    -result {b2 0 b3 0 {} 1 {} 0 1}

test walk-tells-nothing-read-on-another-device \
    {the walk's page waits for the XEP-0490 node: up to the message a chat's read point names nothing is told but one <SealedRead>, what came after is; a point on a later page withdraws what the first told; our <displayed/> marker reads up to the message it names and no further} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        walktest_full_with_cursor
        t storage close_main
        set out {}
        set bob [lmap i {1 2 3} { walktest_msg bob@example.com/p alice@example.com m$i $i }]
        lassign $bob b1 b2 b3
        set c [t client alice@example.com]
        readpts_answer $c [readpts_session $c] {}
        # Slept; bob's chat read up to a2 on the desktop.
        set iq [readpts_session $c]
        closetest_capture
        walktest_page $c [walktest_query $c] [list a1 [told_stamp] $b1 a2 [told_stamp] $b2 a3 [told_stamp] $b3]
        lappend out [told_seq] [lindex [walktest_cursor alice@example.com] 0]
        readpts_answer $c $iq [list bob@example.com a2 alice@example.com]
        lappend out [told_seq] [lindex [walktest_cursor alice@example.com] 0]
        # The point on the second page.
        set iq [readpts_session $c]
        closetest_capture
        readpts_answer $c $iq [list bob@example.com a5 alice@example.com]
        set d [walktest_msg bob@example.com/p alice@example.com m5 5]
        walktest_answer $c [walktest_query $c] [list a4 [told_stamp] [walktest_msg bob@example.com/p alice@example.com m4 4]] false
        walktest_answer $c [walktest_query $c] [list a5 [told_stamp] $d a6 [told_stamp] [walktest_msg bob@example.com/p alice@example.com m6 6]]
        lappend out [told_seq]
        # Our marker names m7; m8 came before the marker was archived.
        set iq [readpts_session $c]
        closetest_capture
        walktest_answer $c [walktest_query $c] [list \
            a7 [told_stamp] [walktest_msg bob@example.com/p alice@example.com m7 7] \
            a8 [told_stamp] [walktest_msg bob@example.com/p alice@example.com m8 8] \
            a9 [told_stamp] [j message -from alice@example.com/laptop -to bob@example.com -type chat -id r9 {
                j displayed -ns urn:xmpp:chat-markers:0 -id m7
                j store -ns urn:xmpp:hints
            }]]
        lappend out [told_seq]
    } -result {{} a0 {{R bob@example.com} {R bob@example.com} {S bob@example.com a3}} a3 {{R bob@example.com} {S bob@example.com a4} {R bob@example.com} {S bob@example.com a6}} {{R bob@example.com} {S bob@example.com a8}}}

test walk-goes-on-where-the-read-points-never-come \
    {a server that never answers for the XEP-0490 node holds the walk's page CALL_POINTS_WAIT_MS and no longer} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        walktest_full_with_cursor
        t storage close_main
        closetest_capture
        set was $::tacky_client::CALL_POINTS_WAIT_MS
        set ::tacky_client::CALL_POINTS_WAIT_MS 50
        set c [callstate_ready alice@example.com]
        walktest_page $c [walktest_query $c] [list a1 [told_stamp] [walktest_msg bob@example.com/p alice@example.com m1 1]]
        set held [told_seq]
        set ::closetest_wait 0
        after 200 {set ::closetest_wait 1}
        vwait ::closetest_wait
        set ::tacky_client::CALL_POINTS_WAIT_MS $was
        list $held [told_seq] [llength [closetest_events message <CatchupDone>]]
    } -result {{} {{S bob@example.com a1}} 1}

test walk-tells-nothing-told-before \
    {a message told live is not told again by the next session's walk, nor by a new client's, whether the server stamped it with its archive id or not; two live messages that share the sender's id are both told} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        walktest_full_with_cursor
        t storage close_main
        closetest_capture
        set c [callstate_ready alice@example.com]
        walktest_answer $c [walktest_query $c] {}
        $c conn feed [j message -from peer@example.com/phone -to alice@example.com/res -type chat -id m1 {
            j body -body live
            j stanza-id -ns urn:xmpp:sid:0 -by alice@example.com -id a1
        }]
        $c conn feed [closetest_chat alice@example.com peer@example.com/phone m2 "no archive id"]
        $c conn feed [closetest_chat alice@example.com peer@example.com/phone m2 "nor here"]
        set out [list [told_seq]]
        foreach killed {0 1} {
            if {$killed} { $c destroy } else { $c conn clear }
            closetest_capture
            set c [callstate_ready alice@example.com]
            walktest_answer $c [walktest_query $c] [list \
                a1 [told_stamp] [walktest_msg peer@example.com/phone alice@example.com m1 live] \
                a2 [told_stamp] [walktest_msg peer@example.com/phone alice@example.com m2 "no archive id"] \
                b$killed [told_stamp] [walktest_msg peer@example.com/phone alice@example.com n$killed new]]
            lappend out [told_seq]
        }
        set out
    } -result {{{S peer@example.com a1} {S peer@example.com {}} {S peer@example.com {}}} {{S peer@example.com b0}} {{S peer@example.com b1}}}

test walk-tells-nothing-the-full-client-filed \
    {a server that gives live 1:1 messages no archive id (Openfire) leaves the cursor at the last catch-up: the walk does not tell what the full client filed live before the lock, and tells what came after} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        set a [walktest_full_with_cursor]
        $a conn feed [closetest_chat alice@example.com peer@example.com/phone m1 "seen before the lock"]
        t storage close_main
        closetest_capture
        set c [callstate_ready alice@example.com]
        set q [walktest_query $c]
        walktest_answer $c $q [list \
            a1 [told_stamp -5] [walktest_msg peer@example.com/phone alice@example.com/res m1 "seen before the lock"] \
            a2 [told_stamp] [walktest_msg peer@example.com/phone alice@example.com/res m2 "new"]]
        list [walktest_bounds $q] [told_seq]
    } -result {{a0 {}} {{S peer@example.com a2}}}

test walk-the-told-record-is-bounded-by-a-floor \
    {more messages filed since the cursor than the record holds: the newest are in it, and nothing older than the oldest of them is told by a walk} \
    {*}$tiers_env -body {
        set max $::tacky::callinbox::TOLD_MAX
        set ::tacky::callinbox::TOLD_MAX 2
        closetest_open $K1 $K2
        set a [walktest_full_with_cursor]
        foreach i {1 2 3 4} {
            $a conn feed [closetest_chat alice@example.com peer$i@example.com/phone m$i $i]
            after 1100 {set ::closetest_wait 1}
            vwait ::closetest_wait
        }
        # The walk the event loop started meanwhile, ended.
        set more [walktest_query $a]
        walktest_run_complete $a
        if {![$a message walkComplete]} { error "the full client's walk did not end: $more" }
        t storage close_main
        closetest_capture
        set c [callstate_ready alice@example.com]
        walktest_answer $c [walktest_query $c] [concat {*}[lmap i {1 2 3 4 5} {
            list a$i [told_stamp [expr {$i - 5}]] \
                [walktest_msg peer$i@example.com/phone alice@example.com/res m$i $i]
        }]]
        set ::tacky::callinbox::TOLD_MAX $max
        told_seq
    } -result {{S peer5@example.com a5}}

test hints-a-mention-told-first-as-a-room-message-is-told-as-a-mention \
    {the same room message by MUC/Sub (no mention of us it can see) and by the room's XEP-0452 notification: the mention is told once, after the plain notice or instead of it} \
    {*}$tiers_env -body {
        set room room@muc.example.com
        set out {}
        # (each round's message another: one told is not told again)
        foreach order {0 1} {
            set sub [j message -from $room -to alice@example.com {
                j event -ns http://jabber.org/protocol/pubsub#event {
                    j items -node urn:xmpp:mucsub:nodes:messages {
                        j item -id s-m$order {
                            j message -from $room/Boss -type groupchat -id m$order {
                                j body -body "ring ring"
                                j stanza-id -ns urn:xmpp:sid:0 -by $room -id s-m$order
                            }
                        }
                    }
                }
            }]
            closetest_open $K1 $K2
            set a [callstate_ready alice@example.com]
            [$a store] commit [list [$a bookmarks PutOp [list jid $room nick Ann autojoin 0]]]
            t storage close_main
            closetest_capture
            set c [callstate_ready alice@example.com]
            set two [list $sub [told_mmn $room m$order]]
            foreach m [expr {$order ? [lreverse $two] : $two}] { $c conn feed $m }
            $c conn feed $sub
            lappend out [lmap e [closetest_events notify <Sealed>] { dict get $e -mention }]
            t storage lock
        }
        set out
    } -result {{0 1} 1}

# {unreadable quiet} of each <Sealed> told.
proc told_quiet {} {
    lmap e [closetest_events notify <Sealed>] {
        list [dict getdef $e -unreadable -] [dict getdef $e -quiet -]
    }
}

test hints-each-unreadable-message-is-told-and-the-first-alerts \
    {each of a contact's live messages with no key for this device is told, so that a host can count them, the first alone without quiet, by a new call-tier client too, until the chat is read elsewhere; the archive walk tells none} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        walktest_full_with_cursor
        mock_rename ::tacky_omemo device_id device_id.real
        mock_proc ::tacky_omemo device_id {args} { return 7 }
        t storage close_main
        mock_rename ::tacky_omemo device_id {}
        mock_rename ::tacky_omemo device_id.real device_id
        set unkeyed {{id {from bob@example.com/x}} {
            j message -from $from -to alice@example.com/res -type chat -id $id {
                j encrypted -ns eu.siacs.conversations.axolotl {
                    j header -sid 1 { j key -rid 4294 -body AA; j iv -body AA }
                    j payload -body AAAA
                }
                j body -body fallback
                j stanza-id -ns urn:xmpp:sid:0 -by alice@example.com -id s-$id
            }
        }}
        closetest_capture
        set c [callstate_ready alice@example.com]
        walktest_answer $c [walktest_query $c] [list w1 [told_stamp] [apply $unkeyed w1]]
        set out [list [told_seq]]
        foreach id {u1 u2} { $c conn feed [apply $unkeyed $id] }
        $c conn feed [apply $unkeyed u3 dan@example.com/x]
        lappend out [told_seq] [told_quiet]
        $c destroy
        closetest_capture
        set c [callstate_ready alice@example.com]
        $c conn feed [apply $unkeyed u4]
        lappend out [told_quiet]
        $c conn feed [told_wrote bob@example.com]
        $c conn feed [apply $unkeyed u5]
        $c conn feed [apply $unkeyed u6]
        lappend out [told_seq] [told_quiet]
    } -result {{} {{S bob@example.com s-u1} {S bob@example.com s-u2} {S dan@example.com s-u3}} {{not_for_us 0} {not_for_us 1} {not_for_us 0}} {{not_for_us 1}} {{S bob@example.com s-u4} {R bob@example.com} {S bob@example.com s-u5} {S bob@example.com s-u6}} {{not_for_us 1} {not_for_us 0} {not_for_us 1}}}

# A contact's OMEMO message with no key for this device, live; SID its
# archive id, "" on a server that gives none.
proc told_unkeyed {id {sid ""} {from bob@example.com/x}} {
    j message -from $from -to alice@example.com/res -type chat -id $id {
        j encrypted -ns eu.siacs.conversations.axolotl {
            j header -sid 1 { j key -rid 4294 -body AA; j iv -body AA }
            j payload -body AAAA
        }
        j body -body fallback
        if {$sid ne ""} { j stanza-id -ns urn:xmpp:sid:0 -by alice@example.com -id $sid }
    }
}

# close_main with an OMEMO device id in the hints (the rig has none).
proc told_lock {} {
    mock_rename ::tacky_omemo device_id device_id.real
    mock_proc ::tacky_omemo device_id {args} { return 7 }
    t storage close_main
    mock_rename ::tacky_omemo device_id {}
    mock_rename ::tacky_omemo device_id.real device_id
}

foreach {name sids} {archive-id {s1 s2 s3} no-archive-id {{} {} {}}} {
    test hints-unreadable-messages-count-the-same-after-the-unlock-$name \
        {three messages this device cannot read, each handed over again by a stream resumed by the next process (the ack never sent): told three times in all, and the unlock counts three unread; read on another device, none is left} \
        {*}$tiers_env -body [string map [list SIDS $sids] {
            closetest_open $K1 $K2
            walktest_full_with_cursor
            told_lock
            closetest_capture
            set c [callstate_ready alice@example.com]
            foreach id {u1 u2 u3} sid {SIDS} { $c conn feed [told_unkeyed $id $sid] }
            $c destroy
            set c [callstate_ready alice@example.com]
            foreach id {u1 u2 u3} sid {SIDS} { $c conn feed [told_unkeyed $id $sid] }
            set out [list [told_quiet]]
            t storage unlock -mainKey $K2
            set f [callstate_ready alice@example.com]
            lappend out [$f message messagestore unreadCount bob@example.com]
            told_lock
            set c [callstate_ready alice@example.com]
            $c conn feed [told_unkeyed u4 [expr {{SIDS} eq {{} {} {}} ? "" : "s4"}]]
            $c conn feed [j message -from alice@example.com -to alice@example.com/res {
                j sent -ns urn:xmpp:carbons:2 {
                    j forwarded -ns urn:xmpp:forward:0 {
                        j message -from alice@example.com/laptop -to bob@example.com -type chat -id d1 {
                            j displayed -ns urn:xmpp:chat-markers:0 -id u4
                        }
                    }
                }
            }]
            t storage unlock -mainKey $K2
            set f [callstate_ready alice@example.com]
            lappend out [$f message messagestore unreadCount bob@example.com]
        }] -result {{{not_for_us 0} {not_for_us 1} {not_for_us 1}} 3 0}
}

# -- Calls from strangers on a locked device (1.5.0-rc1) --------------------

# What $c did with calls, in order of kind: {<Incoming> sids, the sids it
# answered <ringing/>, whom message <Blocked> named, the roster gets sent}.
proc ringtest_seen {c} {
    set rang {}
    set gets 0
    foreach st [lrange [$c conn get_written] $::ringtest_from end] {
        set sid [xsearch $st ringing -ns urn:xmpp:jingle-message:0 -get @id]
        if {$sid ne ""} { lappend rang $sid }
        if {[xsearch $st query -ns jabber:iq:roster -get node] ne ""
                && [xsearch $st -get @type] eq "get"} { incr gets }
    }
    list [lmap e [closetest_events calls <Incoming>] { dict get $e -sid }] $rang \
        [lmap e [closetest_events message <Blocked>] { dict get $e -from }] $gets
}

proc ringtest_propose {c sid from} {
    $c conn feed [callstate_jmi alice@example.com propose $sid $from]
}
proc ringtest_retract {c sid from} {
    $c conn feed [callstate_jmi alice@example.com retract $sid $from]
}

# Unlocked with calls_from_strangers CALLS, a roster of ITEMS, alice's walk
# complete, then locked: the call-tier client, its session fresh.
proc ringtest_locked {K1 K2 calls {items {bob@example.com both}} {messages 1}} {
    closetest_open $K1 $K2
    t setting set -key messages_from_strangers -value $messages
    t setting set -key calls_from_strangers -value $calls
    set a [walktest_full_with_cursor]
    callstate_roster $a $items
    t storage close_main
    closetest_capture
    set c [callstate_ready alice@example.com]
    # The stream is the full client's, and what it wrote.
    set ::ringtest_from [llength [$c conn get_written]]
    return $c
}

test ring-a-stranger-does-not-ring-a-locked-device \
    {calls_from_strangers 0: with the main tier closed a contact and a user of a gateway in the roster ring at once, with no roster asked for; a stranger waits for the roster and the archive walk, then is refused with nothing sent back and told once as message <Blocked>, the archive bringing the propose again} \
    {*}$tiers_env -body {
        set c [ringtest_locked $K1 $K2 0 {bob@example.com both telegram.example.com to}]
        foreach {sid from} {c1 bob@example.com/phone c2 77@telegram.example.com/gw} {
            ringtest_propose $c $sid $from
            ringtest_retract $c $sid $from
        }
        set out [list [ringtest_seen $c]]
        ringtest_propose $c s1 eve@example.net/x
        lappend out [ringtest_seen $c]
        callstate_roster $c {bob@example.com both telegram.example.com to}
        lappend out [ringtest_seen $c]
        walktest_answer $c [walktest_query $c] [list \
            e1 [told_stamp] [walktest_jmi propose s1 eve@example.net/x alice@example.com]]
        ringtest_propose $c s2 eve@example.net/x
        lappend out [ringtest_seen $c]
    } -result {{{c1 c2} {c1 c2} {} 0} {{c1 c2} {c1 c2} {} 1} {{c1 c2} {c1 c2} {} 1} {{c1 c2} {c1 c2} {eve@example.net eve@example.net} 1}}

# A call driver of the full client's (calls.tcl "The signalling seam") that
# seals every user of delta.example.com, as the mail driver seals a mail
# gateway's contacts.
proc ringtest_sealer {verb args} {
    switch -- $verb {
        SealedDomains { return {delta.example.com} }
        Claims - Sealed { return [string match *@delta.example.com [lindex $args 0]] }
        Holds { return 0 }
        default { return "" }
    }
}

test ring-a-sealed-domains-user-does-not-ring-a-locked-device-in-the-clear \
    {a contact of a domain whose calls a driver of the full client seals (a mail gateway's: their calls are encrypted mails) does not ring a locked device by a propose in the clear, which could only be the gateway's own: nothing rings, nothing is answered; another gateway's user and a contact ring as before; with no such hint nobody is turned away} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        t setting set -key messages_from_strangers -value 1
        t setting set -key calls_from_strangers -value 1
        set a [walktest_full_with_cursor]
        callstate_roster $a {bob@example.com both delta.example.com to telegram.example.com to}
        $a calls AddDriver sealer ringtest_sealer
        t storage close_main
        closetest_capture
        set c [callstate_ready alice@example.com]
        set ::ringtest_from [llength [$c conn get_written]]
        foreach {sid from} {m1 carol\\40example.org@delta.example.com/x c1 bob@example.com/phone c2 77@telegram.example.com/gw} {
            ringtest_propose $c $sid $from
            ringtest_retract $c $sid $from
        }
        list [lrange [ringtest_seen $c] 0 1] \
            [::tacky::callinbox::sealed_caller {} x@delta.example.com/x] \
            [::tacky::callinbox::sealed_caller [hinttest_hints] x@delta.example.com/x]
    } -result {{{c1 c2} {c1 c2}} 0 0}

test ring-strangers-allowed-ring-a-locked-device-as-before \
    {calls_from_strangers 1: a stranger rings a locked device at once and no roster is asked for, messages_from_strangers off or not} \
    {*}$tiers_env -body {
        set c [ringtest_locked $K1 $K2 1 {bob@example.com both} 0]
        ringtest_propose $c s1 eve@example.net/x
        ringtest_seen $c
    } -result {s1 s1 {} 0}

test ring-the-call-rule-unset-follows-the-message-rule \
    {calls_from_strangers unset is messages_from_strangers' value, as in the unlocked rule} \
    -body {
        set out {}
        foreach calls {0 1 -} {
            set h [::tacky::callinbox::make_hints 0 {bob@example.com} {} 0 {room@muc.example.com {nick A}} 0 "" 0 {irc.example.net} $calls]
            lappend out [lmap from {bob@example.com/x eve@example.net/x room@muc.example.com/Eve irc.example.net other.example.org example.com} {
                ::tacky::callinbox::stranger_caller $h $from alice@example.com/res
            }]
        }
        lappend out [::tacky::callinbox::stranger_caller {} eve@example.net/x alice@example.com/res]
    } -result {{0 1 1 0 1 0} {0 0 0 0 0 0} {0 0 0 0 0 0} 0}

foreach {name calls messages rings} {
    messages-off "" 0 0
    messages-on "" 1 1
    calls-off 0 1 0
} {
    test ring-the-setting-the-lock-leaves-$name \
        {what the closing full client writes of the two settings is what the unlocked rule would judge by} \
        {*}$tiers_env -body [string map [list CALLS [list $calls] MESSAGES $messages] {
            closetest_open $K1 $K2
            t setting set -key messages_from_strangers -value MESSAGES
            t setting set -key calls_from_strangers -value CALLS
            callstate_roster [callstate_ready alice@example.com] {bob@example.com both}
            t storage close_main
            dict get [::tacky::callinbox::hints [t storage store] alice@example.com] calls
        }] -result $rings
}

test ring-a-contact-added-or-written-to-while-away-rings \
    {the hints are as old as the lock: a caller they do not name rings when the server's roster has them by now, or when the archive shows our laptop wrote to them, a propose and its retract that waited behind the roster read in their order; both are known to the next session without asking} \
    {*}$tiers_env -body {
        set c [ringtest_locked $K1 $K2 0]
        ringtest_propose $c n1 new@example.net/x
        ringtest_retract $c n1 new@example.net/x
        ringtest_propose $c w1 wrote@example.net/x
        set out [list [ringtest_seen $c]]
        callstate_roster $c {bob@example.com both new@example.net to}
        walktest_answer $c [walktest_query $c] [list \
            e1 [told_stamp] [walktest_msg alice@example.com/laptop wrote@example.net o1 "call me"]]
        lappend out [ringtest_seen $c] \
            [lmap e [closetest_events calls <Ended>] { list [dict get $e -sid] [dict get $e -outcome] }]
        ringtest_retract $c w1 wrote@example.net/x
        closetest_capture
        set c [callstate_ready alice@example.com]
        set ::ringtest_from [llength [$c conn get_written]]
        ringtest_propose $c n2 new@example.net/x
        ringtest_retract $c n2 new@example.net/x
        ringtest_propose $c w2 wrote@example.net/x
        lappend out [ringtest_seen $c]
    } -result {{{} {} {} 1} {{n1 w1} {n1 w1} {} 1} {{n1 missed}} {{n2 w2} {n2 w2} {} 0}}

foreach {name says do} {
    old-hints {the hints are 1.5.0-beta1's, which say nothing of calls} {
        set h [::tacky::callinbox::hints [t storage store] alice@example.com]
        dict unset h calls
        ::tacky::callinbox::put_hints [t storage store] alice@example.com $h
        set c [callstate_ready alice@example.com]
        ringtest_propose $c s1 eve@example.net/x
    }
    no-hints {no full client has closed the main tier yet} {
        [t storage store] commit [list [::tacky::core::storage::op_module_delete \
            [[t storage store] account_find alice@example.com] callinbox hints]]
        set c [callstate_ready alice@example.com]
        ringtest_propose $c s1 eve@example.net/x
    }
    roster-not-written {the server's roster names them and accounts.db could not be written} {
        walktest_answer $c [walktest_query $c] {}
        ringtest_propose $c s1 eve@example.net/x
        rename ::tacky::callinbox::hints_op ringtest_op
        proc ::tacky::callinbox::hints_op {args} { return {no such op} }
        callstate_roster $c {eve@example.net both}
        rename ::tacky::callinbox::hints_op {}
        rename ringtest_op ::tacky::callinbox::hints_op
    }
} {
    test ring-what-the-call-tier-cannot-tell-rings-$name \
        "a caller who may be a contact rings: $says" \
        {*}$tiers_env -body [string map [list DO $do] {
            set c [ringtest_locked $K1 $K2 0]
            DO
            lrange [ringtest_seen $c] 0 2
        }] -result {s1 s1 {}}
}

# The calls the locked tier left for the unlock to judge, as the unlocked
# history has them once the server's roster (ITEMS) and archive are read:
# who, how it ended and which.
proc ringtest_history {K2 {items {bob@example.com both}}} {
    t storage unlock -mainKey $K2
    set f [callstate_ready alice@example.com]
    callstate_roster $f $items
    walktest_run_complete $f
    # As once the rings are over.
    $f CallInboxCalls 1
    ringtest_calls $f
}
proc ringtest_calls {f} {
    lmap m [$f message call_history] {
        list [dict get $m chat_jid] [dict get $m content state] [dict get $m content sid]
    }
}
proc ringtest_kept {} {
    [[t storage store] db] onecolumn {SELECT count(*) FROM module_state WHERE key LIKE 'c:%'}
}

proc ringtest_sleep {ms} {
    after $ms {set ::closetest_wait 1}
    vwait ::closetest_wait
}

# In each, $c is a locked client with calls_from_strangers 0, bob@example.com
# its one contact, and something keeps it from knowing whom else the account
# has come to know since the lock. eve@example.net is named by nothing.
foreach {name says do} {
    no-answer {neither the roster nor the archive answers in time} {
        set ::tacky_calls::ROSTER_WAIT_MS 20
        ringtest_propose $c s1 eve@example.net/x
        after 60 {set ::closetest_wait 1}
        vwait ::closetest_wait
        set ::tacky_calls::ROSTER_WAIT_MS 5000
    }
    refused {the server refuses the roster} {
        ringtest_propose $c s1 eve@example.net/x
        foreach st [$c conn get_written] {
            if {[xsearch $st query -ns jabber:iq:roster -get node] ne ""} { walktest_refuse $c $st internal-server-error }
        }
    }
    walk-stopped {the archive walk stops before its end} {
        ringtest_propose $c s1 eve@example.net/x
        callstate_roster $c {}
        walktest_refuse $c [walktest_query $c] internal-server-error
    }
    inbox-full {the inbox takes no more, so nobody saw whom our other devices wrote to} {
        set max $::tacky::callinbox::MAX_ROWS
        set ::tacky::callinbox::MAX_ROWS 0
        walktest_answer $c [walktest_query $c] {}
        ringtest_propose $c s1 eve@example.net/x
        callstate_roster $c {}
        set ::tacky::callinbox::MAX_ROWS $max
    }
    walk-longer-than-the-wait {the roster is in and the archive walk is still running when the wait ends} {
        set ::tacky_calls::ROSTER_WAIT_MS 20
        ringtest_propose $c s1 eve@example.net/x
        callstate_roster $c {bob@example.com both}
        walktest_answer $c [walktest_query $c] [list \
            e1 [told_stamp -50] [walktest_msg bob@example.com/x alice@example.com o1 "one of a long backlog"]] false
        ringtest_sleep 60
        set ::tacky_calls::ROSTER_WAIT_MS 5000
    }
    page-cap {the walk ends at its page cap} {
        set pages $::tacky_client::CALL_WALK_PAGES
        set ::tacky_client::CALL_WALK_PAGES 1
        walktest_answer $c [walktest_query $c] [list \
            e1 [told_stamp] [walktest_msg eve@example.net/x alice@example.com o1 "spam"]] false
        set ::tacky_client::CALL_WALK_PAGES $pages
        ringtest_propose $c s1 eve@example.net/x
        callstate_roster $c {bob@example.com both}
    }
    filled-inbox {the inbox filled up while locked} {
        walktest_answer $c [walktest_query $c] {}
        set max $::tacky::callinbox::MAX_ROWS
        set ::tacky::callinbox::MAX_ROWS 2
        foreach i {1 2 3} {
            $c conn feed [closetest_chat alice@example.com eve@example.net/x f$i "x"]
        }
        ringtest_propose $c s1 eve@example.net/x
        callstate_roster $c {bob@example.com both}
        set ::tacky::callinbox::MAX_ROWS $max
    }
} {
    test ring-whom-the-call-tier-does-not-know-is-refused-$name \
        "the rule stays on where the locked tier could not read everything: who is in neither the hints nor the roster does not ring and is not answered, is told as <Blocked> once, and as a stranger to the unlocked rule too leaves no call in the history: $says" \
        {*}$tiers_env -body [string map [list DO $do] {
            set c [ringtest_locked $K1 $K2 0]
            DO
            set out [list [lrange [ringtest_seen $c] 0 2]]
            # Bob rings all the same.
            ringtest_retract $c s1 eve@example.net/x
            ringtest_propose $c b1 bob@example.com/phone
            ringtest_retract $c b1 bob@example.com/phone
            lappend out [lindex [ringtest_seen $c] 0] [lsort [ringtest_history $K2]] \
                [[[t storage store] db] onecolumn {SELECT count(*) FROM module_state WHERE key LIKE 'c:%'}]
        }] -result {{{} {} eve@example.net} b1 {{bob@example.com missed b1}} 0}
}

# Whoever is no stranger rings in the same states.
foreach {state do} {
    full {
        walktest_answer $c [walktest_query $c] {}
        set ::tacky::callinbox::MAX_ROWS 0
    }
    page-cap {
        set ::tacky_client::CALL_WALK_PAGES 1
        walktest_answer $c [walktest_query $c] [list \
            e1 [told_stamp] [walktest_msg eve@example.net/x alice@example.com o1 "spam"]] false
    }
    walking {
        walktest_answer $c [walktest_query $c] [list \
            e1 [told_stamp] [walktest_msg eve@example.net/x alice@example.com o1 "spam"]] false
    }
} {
    test ring-no-contacts-call-is-lost-by-the-stranger-rule-$state \
        "a contact in the hints, a gateway's user, one written to from the laptop since the lock, one in the server's roster alone and one written to in an archived page ring while the tier cannot know everything: $state" \
        {*}$tiers_env -body [string map [list DO $do] {
            set max $::tacky::callinbox::MAX_ROWS
            set pages $::tacky_client::CALL_WALK_PAGES
            set wait $::tacky_calls::ROSTER_WAIT_MS
            set ::tacky_calls::ROSTER_WAIT_MS 40
            try {
                set c [ringtest_locked $K1 $K2 0 {bob@example.com both telegram.example.com to}]
                DO
                $c conn feed [told_wrote wrote@example.net]
                foreach {sid from} {c1 bob@example.com/phone c2 77@telegram.example.com/gw c3 wrote@example.net/x} {
                    ringtest_propose $c $sid $from
                    ringtest_retract $c $sid $from
                }
                set out [list [ringtest_seen $c]]
                ringtest_propose $c c4 new@example.net/x
                callstate_roster $c {bob@example.com both telegram.example.com to new@example.net from}
                ringtest_sleep 80
                ringtest_retract $c c4 new@example.net/x
                lappend out [ringtest_seen $c]
            } finally {
                set ::tacky::callinbox::MAX_ROWS $max
                set ::tacky_client::CALL_WALK_PAGES $pages
                set ::tacky_calls::ROSTER_WAIT_MS $wait
            }
            set out
        }] -result {{{c1 c2 c3} {c1 c2 c3} {} 0} {{c1 c2 c3 c4} {c1 c2 c3 c4} {} 1}}
}

test ring-a-call-turned-away-too-early-rings-once-its-caller-is-known \
    {the wait ended before the roster and the walk were in and both callers were turned away; the roster's late answer names one, the walk's next page shows the laptop wrote to the other: each rings then, what is left of the ring, and no missed call of theirs is left behind} \
    {*}$tiers_env -body {
        set wait $::tacky_calls::ROSTER_WAIT_MS
        set ::tacky_calls::ROSTER_WAIT_MS 20
        try {
            set c [ringtest_locked $K1 $K2 0]
            ringtest_propose $c n1 new@example.net/x
            ringtest_propose $c w1 wrote@example.net/x
            ringtest_propose $c s1 eve@example.net/x
            ringtest_sleep 60
            set out [list [ringtest_seen $c]]
            callstate_roster $c {bob@example.com both new@example.net to}
            lappend out [lindex [ringtest_seen $c] 0]
            ringtest_retract $c n1 new@example.net/x
            walktest_answer $c [walktest_query $c] [list \
                e1 [told_stamp] [walktest_msg alice@example.com/laptop wrote@example.net o1 "call me"]]
            lappend out [lindex [ringtest_seen $c] 0]
            ringtest_retract $c w1 wrote@example.net/x
            lappend out [lsort [ringtest_history $K2 {bob@example.com both new@example.net to}]]
        } finally { set ::tacky_calls::ROSTER_WAIT_MS $wait }
    } -result {{{} {} {new@example.net wrote@example.net eve@example.net} 1} n1 {n1 w1} {{new@example.net missed n1} {wrote@example.net missed w1}}}

test ring-a-call-turned-away-and-given-up-does-not-ring-late \
    {the caller gave up, or our laptop took the call, before the roster's late answer names them: nothing rings; the first is a missed call at the unlock, the second none} \
    {*}$tiers_env -body {
        set wait $::tacky_calls::ROSTER_WAIT_MS
        set ::tacky_calls::ROSTER_WAIT_MS 20
        try {
            set c [ringtest_locked $K1 $K2 0]
            ringtest_propose $c n1 new@example.net/x
            ringtest_propose $c l1 laptop@example.net/x
            ringtest_sleep 60
            ringtest_retract $c n1 new@example.net/x
            $c conn feed [j message -from alice@example.com -to alice@example.com/res {
                j sent -ns urn:xmpp:carbons:2 {
                    j forwarded -ns urn:xmpp:forward:0 {
                        j #as-is [walktest_jmi proceed l1 alice@example.com/laptop laptop@example.net/x]
                    }
                }
            }]
            callstate_roster $c {new@example.net to laptop@example.net to}
            list [lrange [ringtest_seen $c] 0 1] [ringtest_history $K2 {new@example.net to laptop@example.net to}]
        } finally { set ::tacky_calls::ROSTER_WAIT_MS $wait }
    } -result {{{} {}} {{new@example.net missed n1}}}

test ring-an-unlock-while-a-turned-away-call-still-rings \
    {the phone is unlocked while two calls the locked tier could not judge still ring: the unlocked client rings the contact's by its own walk; the stranger's rings nowhere and is no missed call, during its ring or after} \
    {*}$tiers_env -body {
        set ring $::tacky_calls::RING_TIMEOUT_MS
        set wait $::tacky_calls::ROSTER_WAIT_MS
        set ::tacky_calls::ROSTER_WAIT_MS 20
        set ::tacky_calls::RING_TIMEOUT_MS 3000
        try {
            set c [ringtest_locked $K1 $K2 0]
            ringtest_propose $c n1 new@example.net/x
            ringtest_propose $c s1 eve@example.net/x
            ringtest_sleep 60
            closetest_capture
            t storage unlock -mainKey $K2
            set f [callstate_ready alice@example.com]
            callstate_roster $f {bob@example.com both new@example.net both}
            walktest_answer $f [walktest_query $f] [list \
                e1 [told_stamp] [walktest_jmi propose n1 new@example.net/x alice@example.com] \
                e2 [told_stamp] [walktest_jmi propose s1 eve@example.net/x alice@example.com]]
            walktest_run_complete $f
            set out [list [lmap e [closetest_events calls <Incoming>] { dict get $e -sid }] [llength [$f message call_history]]]
            $f conn feed [callstate_jmi alice@example.com retract n1 new@example.net/x]
            ringtest_sleep 3400
            lappend out [lsort [lmap m [$f message call_history] { list [dict get $m chat_jid] [dict get $m content sid] }]] \
                [ringtest_kept]
        } finally {
            set ::tacky_calls::RING_TIMEOUT_MS $ring
            set ::tacky_calls::ROSTER_WAIT_MS $wait
        }
    } -result {n1 0 {{new@example.net n1}} 0}

# In each a contact's call (new@example.net's) and a stranger's (eve's) were
# turned away while the locked tier could not be sure; $f is the unlocked
# client, its session fresh and nothing answered yet.
foreach {name says do result} {
    waits {before the roster is here nothing is said of either; the roster names the one, a missed call at once, and the other waits for the archive too, which has no word to her: no call of hers} {
        lappend out [ringtest_calls $f] [ringtest_kept]
        callstate_roster $f {bob@example.com both new@example.net to}
        lappend out [ringtest_calls $f] [ringtest_kept]
        walktest_run_complete $f
        lappend out [ringtest_calls $f] [ringtest_kept]
    } {{} 2 {{new@example.net missed n1}} 1 {{new@example.net missed n1}} 0}
    written-to {the archive shows that the laptop wrote to the other} {
        callstate_roster $f {bob@example.com both new@example.net to}
        walktest_answer $f [walktest_query $f] [list \
            e1 [told_stamp] [walktest_msg alice@example.com/laptop eve@example.net o1 "call me"]]
        walktest_run_complete $f
        lappend out [lsort [ringtest_calls $f]] [ringtest_kept]
    } {{{eve@example.net missed s1} {new@example.net missed n1}} 0}
    no-archive {a server with no archive: the roster decides} {
        callstate_roster $f {bob@example.com both new@example.net to}
        walktest_refuse $f [walktest_query $f] service-unavailable
        lappend out [ringtest_calls $f] [ringtest_kept]
    } {{{new@example.net missed n1}} 0}
    next-session {no answer on this session: the next one's decide} {
        $f conn fire_disconnect "link lost"
        set f [callstate_ready alice@example.com]
        lappend out [ringtest_calls $f] [ringtest_kept]
        callstate_roster $f {bob@example.com both new@example.net to}
        walktest_run_complete $f
        lappend out [ringtest_calls $f] [ringtest_kept]
    } {{} 2 {{new@example.net missed n1}} 0}
    allowed {strangers are allowed by then: both are missed calls at once} {
        t setting set -key calls_from_strangers -value 1
        $f CallInboxCalls
        lappend out [lsort [ringtest_calls $f]] [ringtest_kept]
    } {{{eve@example.net missed s1} {new@example.net missed n1}} 0}
} {
    test ring-the-unlock-judges-what-the-call-tier-could-not-$name \
        "a call turned away in doubt is judged by the unlocked rule once that can tell, a missed call for whom it knows and nothing for a stranger: $says" \
        {*}$tiers_env -body [string map [list DO $do] {
            set ring $::tacky_calls::RING_TIMEOUT_MS
            set wait $::tacky_calls::ROSTER_WAIT_MS
            set ::tacky_calls::ROSTER_WAIT_MS 20
            set ::tacky_calls::RING_TIMEOUT_MS 1000
            set out {}
            try {
                set c [ringtest_locked $K1 $K2 0]
                ringtest_propose $c n1 new@example.net/x
                ringtest_propose $c s1 eve@example.net/x
                ringtest_sleep 1100
                t storage unlock -mainKey $K2
                set f [callstate_ready alice@example.com]
                DO
            } finally {
                set ::tacky_calls::RING_TIMEOUT_MS $ring
                set ::tacky_calls::ROSTER_WAIT_MS $wait
            }
            set out
        }] -result $result
}

test ring-the-unlock-shows-one-missed-call-a-caller-and-a-bounded-number \
    {the calls the locked tier could not judge outlive its process and are kept sealed, one a caller, the last, and no more than CALLS_MAX of them} \
    {*}$tiers_env -body {
        set max $::tacky::callinbox::CALLS_MAX
        set ::tacky::callinbox::CALLS_MAX 3
        try {
            set c [ringtest_locked $K1 $K2 0]
            foreach {sid who} {a1 j\u00fcrgen b1 b a2 j\u00fcrgen c1 c d1 d} {
                ringtest_propose $c $sid [subst $who]@example.net/x
            }
            callstate_roster $c {bob@example.com both}
            walktest_refuse $c [walktest_query $c] internal-server-error
            set raw [[[t storage store] db] eval {SELECT key, value FROM module_state WHERE key LIKE 'c:%'}]
            list [expr {[llength $raw] / 2}] [string match *example.net* $raw] \
                [lsort [ringtest_history $K2 [list j\u00fcrgen@example.net both b@example.net to c@example.net from d@example.net both]]]
        } finally { set ::tacky::callinbox::CALLS_MAX $max }
    } -result [list 3 0 [list {b@example.net missed b1} {c@example.net missed c1} [list j\u00fcrgen@example.net missed a2]]]

test ring-a-server-without-an-archive-still-knows-its-strangers \
    {the walk refused as a service the server has not: the roster alone decides, and a stranger is refused} \
    {*}$tiers_env -body {
        set c [ringtest_locked $K1 $K2 0]
        ringtest_propose $c s1 eve@example.net/x
        callstate_roster $c {bob@example.com both}
        walktest_refuse $c [walktest_query $c] service-unavailable
        ringtest_seen $c
    } -result {{} {} eve@example.net 1}

foreach {name items rows} {
    stranger {bob@example.com both} {}
    contact {bob@example.com both eve@example.net both} {{missed s1}}
} {
    test ring-a-refused-call-is-judged-again-by-the-unlocked-rule-$name \
        {a call refused while locked is in the archive: the unlock's walk files it as missed for one who is a contact by then, and files nothing for a stranger, as the unlocked rule has it} \
        {*}$tiers_env -body [string map [list ITEMS $items] {
            set c [ringtest_locked $K1 $K2 0]
            callstate_roster $c {}
            set jmi [list \
                e1 [told_stamp -2] [walktest_jmi propose s1 eve@example.net/x alice@example.com] \
                e2 [told_stamp -1] [walktest_jmi retract s1 eve@example.net/x alice@example.com]]
            ringtest_propose $c s1 eve@example.net/x
            callstate_roster $c {bob@example.com both}
            walktest_answer $c [walktest_query $c] $jmi
            ringtest_retract $c s1 eve@example.net/x
            set locked [ringtest_seen $c]
            t storage unlock -mainKey $K2
            set f [callstate_ready alice@example.com]
            callstate_roster $f {ITEMS}
            walktest_answer $f [walktest_query $f] $jmi
            list $locked [callstate_logged alice@example.com eve@example.net]
        }] -result [list {{} {} eve@example.net 1} $rows]
}

test ring-our-other-devices-call-is-no-strangers \
    {a call another device of the account places comes as a sent carbon: nothing rings, nothing is refused and no roster is asked for} \
    {*}$tiers_env -body {
        set c [ringtest_locked $K1 $K2 0]
        $c conn feed [j message -from alice@example.com -to alice@example.com/res {
            j sent -ns urn:xmpp:carbons:2 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j #as-is [walktest_jmi propose o1 alice@example.com/laptop eve@example.net]
                }
            }
        }]
        ringtest_seen $c
    } -result {{} {} {} 0}

# The calls and the walks as the host is told of them, in order: a ring, its
# end, a refusal, a walk begun and one done (with its count and reason).
proc ringtest_order {} {
    set out {}
    foreach e $::closetest_events {
        set a [lrange $e 2 end]
        switch [lindex $e 1] {
            <Incoming> { lappend out [list ring [dict get $a -sid]] }
            <Ended> { lappend out [list [dict get $a -outcome] [dict get $a -sid]] }
            <Blocked> { lappend out [list blocked [dict get $a -from]] }
            <CatchupStarted> { lappend out started }
            <CatchupDone> { lappend out [string trim "done [dict get $a -count] [dict getdef $a -reason {}]"] }
        }
    }
    return $out
}

# RESULTS are {id action sid from}: the walk's page of $c, answered.
proc ringtest_walk {c results {complete true}} {
    walktest_answer $c [walktest_query $c] [concat {*}[lmap r $results {
        lassign $r id action sid from
        list $id [told_stamp] [walktest_jmi $action $sid $from alice@example.com]
    }]] $complete
}

# In each, $c is a locked client with calls_from_strangers 0, its walk asked
# for and unanswered; new@example.net is a contact the hints do not name.
foreach {name says do result} {
    ring {the ring of a contact added on another device goes first} {
        ringtest_walk $c {{e1 propose n1 new@example.net/x}}
        lappend out [ringtest_order]
        callstate_roster $c {new@example.net both}
    } {started {started {ring n1} {done 1}}}
    blocked {a stranger's refusal goes first} {
        ringtest_walk $c {{e1 propose s1 eve@example.net/x}}
        lappend out [ringtest_order]
        callstate_roster $c {bob@example.com both}
    } {started {started {blocked eve@example.net} {done 1}}}
    several {several calls wait, one of them live, and all are decided first} {
        ringtest_walk $c {{e1 propose s1 eve@example.net/x} {e2 propose n1 new@example.net/x} {e3 retract n1 new@example.net/x}}
        ringtest_propose $c s2 mallory@example.net/x
        lappend out [ringtest_order]
        callstate_roster $c {new@example.net both}
    } {started {started {blocked eve@example.net} {missed n1} {blocked mallory@example.net} {done 3}}}
    withdrawn {the caller gives up while the call waits} {
        ringtest_walk $c {{e1 propose n1 new@example.net/x}}
        ringtest_retract $c n1 new@example.net/x
        lappend out [ringtest_order]
        callstate_roster $c {new@example.net both}
    } {started {started {ring n1} {missed n1} {done 1}}}
    no-answer {no roster comes, the wait ends by itself and the caller, whom nothing known here names, is refused} {
        ringtest_walk $c {{e1 propose n1 new@example.net/x}}
        lappend out [ringtest_order]
        ringtest_sleep 300
    } {started {started {blocked new@example.net} {done 1}}}
    session-lost {the session is lost for good while the call waits} {
        ringtest_walk $c {{e1 propose n1 new@example.net/x}}
        $c conn fire_disconnect "link lost"
        lappend out [ringtest_order]
        ringtest_sleep 300
    } {started {started {blocked new@example.net} {done 1}}}
    new-session {a fresh session's walk begins while the last one's call waits: one word of each walk} {
        ringtest_walk $c {{e1 propose n1 new@example.net/x}}
        set c [callstate_ready alice@example.com]
        lappend out [ringtest_order]
        ringtest_sleep 300
        ringtest_walk $c {}
    } {{started started} {started started {blocked new@example.net} {done 1} {done 0}}}
    unlocked {the store is unlocked while the call waits: the full client judges it by its own walk} {
        ringtest_walk $c {{e1 propose n1 new@example.net/x}}
        lappend out [ringtest_order]
        t storage unlock -mainKey $K2
        lappend out [ringtest_order]
        ringtest_sleep 300
    } {started {started {done 1} started} {started {done 1} started}}
    unlocked-mid-walk {the store is unlocked with a contact's call held for the walk's next page: the client that goes does not ring it} {
        ringtest_walk $c {{e1 propose c1 bob@example.com/phone}} false
        t storage unlock -mainKey $K2
    } {{started {done 1 archive refused: undefined-condition} started}}
    closed {the account is disabled while the call waits} {
        ringtest_walk $c {{e1 propose n1 new@example.net/x}}
        lappend out [ringtest_order]
        t account disable -acc alice@example.com
        ringtest_sleep 300
    } {started {started {done 1}}}
    cut-short {the walk stops with a contact's call held for the next page: no page comes, so it rings at once} {
        ringtest_walk $c {{e1 propose c1 bob@example.com/phone}} false
        lappend out [ringtest_order]
        walktest_refuse $c [walktest_query $c] internal-server-error
    } {started {started {ring c1} {done 1 archive refused: internal-server-error}}}
    no-call {nothing waits: told as the walk ends, a contact's call or none} {
        ringtest_walk $c {{e1 propose c1 bob@example.com/phone}}
    } {{started {ring c1} {done 1}}}
} {
    test ring-the-walks-end-is-told-after-its-calls-$name \
        "message <CatchupDone> of the call tier's walk waits for a call not decided yet, and comes once: $says" \
        {*}$tiers_env -body [string map [list DO $do] {
            set wait $::tacky_calls::ROSTER_WAIT_MS
            set ::tacky_calls::ROSTER_WAIT_MS 150
            set out {}
            try {
                set c [ringtest_locked $K1 $K2 0]
                DO
                lappend out [ringtest_order]
            } finally { set ::tacky_calls::ROSTER_WAIT_MS $wait }
        }] -result $result
}

# After the unlock the replay goes before the archive's answers: <Ready>
# asks for them, and the replay follows in the same turn. But the call tier
# may have kept a page of its own walk with the message ahead of the live
# one, and a replay that failed is left to the next connect.
foreach {name says page live result} {
    live-first {its archive copy comes after the unlock} 0 1 {1 1 1}
    archive-first {the call tier's walk kept its archive copy before it} 1 1 {1 1 1}
    archive-alone {the walk alone brought it, so it never came live, and it neither counts nor alerts} 1 0 {0 0 0}
} {
    test hints-an-unreadable-message-at-the-unlock-$name \
        "a contact's message with no key for this device counts and alerts once at the unlock when it came live: $says" \
        {*}$tiers_env -body [string map [list PAGE $page LIVE $live] {
            set unkeyed {{id} {
                j message -from bob@example.com/x -to alice@example.com/res -type chat -id $id {
                    j encrypted -ns eu.siacs.conversations.axolotl {
                        j header -sid 1 { j key -rid 4294 -body AA; j iv -body AA }
                        j payload -body AAAA
                    }
                    j body -body fallback
                    j stanza-id -ns urn:xmpp:sid:0 -by alice@example.com -id s-$id
                }
            }}
            closetest_open $K1 $K2
            t setting set -key notify_delay_ms -value 0
            walktest_full_with_cursor
            t setting set -key notify_floor -value 1
            t storage close_main
            set c [callstate_ready alice@example.com]
            walktest_answer $c [walktest_query $c] [if {PAGE} {
                list s-u1 [told_stamp] [apply $unkeyed u1]
            }]
            if {LIVE} { $c conn feed [apply $unkeyed u1] }
            closetest_capture
            t storage unlock -mainKey $K2
            set f [callstate_ready alice@example.com]
            set at [$f message messagestore unreadCount bob@example.com]
            # The full client's own walk brings the archive's copy.
            walktest_answer $f [walktest_query $f] [list s-u1 [told_stamp] [apply $unkeyed u1]]
            list $at [$f message messagestore unreadCount bob@example.com] \
                [llength [closetest_events notify <Notify>]]
        }] -result $result
}

# The same stanzas judged by both tiers: the call tier tells (<Sealed>) of
# exactly those the unlock's full client, filing them from the inbox,
# alerts for or shows (notify <Notify>, a mention, an invitation).
test hints-the-call-tiers-verdict-is-the-full-tiers \
    {with messages_from_strangers off, each stanza the call tier tells of is one the full tier alerts for at the unlock, and each it keeps quiet about one the full tier drops or files without an alert; without the full tier's grace (notify_grace_ms 0), which holds its alerts for a while after we were at another device and which the call tier has none of} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        t setting set -key messages_from_strangers -value 0
        t setting set -key notify_delay_ms -value 0
        # The carbon says we are at another device: no grace for it here.
        t setting set -key notify_grace_ms -value 0
        set a [callstate_ready alice@example.com]
        callstate_roster $a {
            c1@example.com both c2@example.com from c3@example.com to c4@example.com both
            c5@example.com both c6@example.com none telegram.example.com both irc.example.com from
        }
        set room room@muc.example.com
        set fake fake@evil.example
        [$a store] commit [list [$a bookmarks PutOp [list jid $room nick Ann autojoin 0]] \
            [$a bookmarks PutOp [list jid r@rooms.example.org nick Ann autojoin 0]]]
        callstate_listed $a {svc.example.net other.example.net}
        # This rig publishes no OMEMO identity: the device it would name.
        mock_rename ::tacky_omemo device_id device_id.real
        mock_proc ::tacky_omemo device_id {args} { return 7 }
        t storage close_main
        mock_rename ::tacky_omemo device_id {}
        mock_rename ::tacky_omemo device_id.real device_id
        set c [callstate_ready alice@example.com]
        set omemo {{from rid id} {
            j message -from $from -type chat -id $id {
                j encrypted -ns eu.siacs.conversations.axolotl {
                    j header -sid 1 { j key -rid $rid -body AA; j iv -body AA }
                    j payload -body AAAA
                }
            }
        }}
        # A <body/> beside the ciphertext makes a message of it, an empty one
        # too; none at all is a sealed signal, and no payload a key transport.
        set odd {{from id v2 payload body} {
            j message -from $from -to alice@example.com/res -type chat -id $id {
                if {$v2} {
                    j encrypted -ns urn:xmpp:omemo:2 {
                        j header -sid 1 { j keys -jid alice@example.com { j key -rid 4294967 -body AA } }
                        if {$payload} { j payload -body AAAA }
                    }
                } else {
                    j encrypted -ns eu.siacs.conversations.axolotl {
                        j header -sid 1 { j key -rid 4294967 -body AA; j iv -body AA }
                        if {$payload} { j payload -body AAAA }
                    }
                }
                if {$body ne "-"} { j body -body $body }
            }
        }}
        set unkeyed {{from id {more ""}} {
            j message -from $from -to alice@example.com/res -type chat -id $id {
                j encrypted -ns eu.siacs.conversations.axolotl {
                    j header -sid 1 { j key -rid 4294967 -body AA; j iv -body AA }
                    j payload -body AAAA
                }
                j body -body fallback
                if {$more ne ""} { j #as-is $more }
            }
        }}
        set said {{from id} { j message -from $from -to alice@example.com/res -type chat -id $id { j body -body $id } }}
        set direct {{from id} { j message -from $from -to alice@example.com -id $id { j x -ns jabber:x:conference -jid r-$id@muc.example.net } }}
        set cases [list \
            contact   [apply $said c1@example.com/x contact] \
            subfrom   [apply $said c2@example.com/x subfrom] \
            subto     [apply $said c3@example.com/x subto] \
            subnone   [apply $said c6@example.com/x subnone] \
            stranger  [apply $said eve@example.net/x stranger] \
            gwuser    [apply $said 77@telegram.example.com gwuser] \
            gwfrom    [apply $said 77@irc.example.com gwfrom] \
            ownserver [apply $said example.com ownserver] \
            subdomain [apply $said muc.example.com subdomain] \
            listed    [apply $said svc.example.net listed] \
            rosterdom [apply $said irc.example.com rosterdom] \
            roomsvc   [apply $said rooms.example.org roomsvc] \
            server    [apply $said example.net server] \
            domwrote  [told_wrote wrote.example.net] \
            domanswer [apply $said wrote.example.net domanswer] \
            dominvite [apply $direct example.net dominvite] \
            carbon    [told_wrote dan@example.net] \
            answer    [apply $said dan@example.net/x answer] \
            secret    [j message -from eve@example.net/x -type chat -id secret { j body -body ?OTRv3? }] \
            unkeyed   [apply $omemo c4@example.com/x 4294967 unkeyed] \
            unkbody   [apply $unkeyed c4@example.com/x unkbody] \
            unkmore   [apply $unkeyed c4@example.com/x unkmore] \
            unkempty  [apply $odd c1@example.com/x unkempty 0 1 ""] \
            unknone2  [apply $odd c3@example.com/x unknone2 1 1 -] \
            transport [apply $odd c3@example.com/x transport 0 0 ""] \
            transprt2 [apply $odd c3@example.com/x transprt2 1 0 ""] \
            unkheld   [apply $unkeyed c5@example.com/x unkheld [j delay -ns urn:xmpp:delay \
                -from example.com -stamp [told_stamp -60]]] \
            unkpm     [apply $unkeyed $room/Eve unkpm [j x -ns http://jabber.org/protocol/muc#user]] \
            unkself   [apply $unkeyed alice@example.com/other unkself] \
            unkeve    [apply $unkeyed eve@example.net/x unkeve] \
            receipt   [j message -from c1@example.com/x -type chat -id receipt { j received -ns urn:xmpp:receipts -id o9 }] \
            mention   [told_mmn $room mention] \
            fakement  [told_mmn $fake fakement] \
            pm        [j message -from $fake/Eve -type chat -id pm { j body -body pm; j x -ns http://jabber.org/protocol/muc#user }] \
            line      [j message -from $fake/Eve -type groupchat -id line { j body -body line }] \
            dinvite   [apply $direct c5@example.com/x dinvite] \
            dstranger [apply $direct eve@example.net/x dstranger] \
            rknown    [told_relayed $room eve@example.net rknown] \
            rstranger [told_relayed r1@muc.example.net eve@example.net rstranger] \
            rcontact  [told_relayed r2@muc.example.net c1@example.com rcontact]]
        set call {}
        foreach {name m} $cases {
            closetest_capture
            $c conn feed $m
            # One told `quiet` is for a host's count and alerts nobody.
            if {[lsearch -not -exact [lmap e [closetest_events notify <Sealed>] {
                    dict getdef $e -quiet 0 }] 1] >= 0} { lappend call $name }
        }
        closetest_capture
        # (told already, none is told again: the full tier asked without that)
        mock_rename ::tacky_notify ToldBySealed ToldBySealed.real
        mock_proc ::tacky_notify ToldBySealed {args} { return 0 }
        t storage unlock -mainKey $K2
        set f [callstate_ready alice@example.com]
        # The unknown room the contact invites to says it is one.
        foreach w [$f conn get_written] {
            if {[xsearch $w -get @to] ne "r2@muc.example.net"} continue
            $f conn feed [j iq -type result -from r2@muc.example.net -id [xsearch $w -get @id] {
                j query -ns http://jabber.org/protocol/disco#info { j identity -category conference -type text }
            }]
        }
        set ::closetest_wait 0
        after 300 {set ::closetest_wait 1}
        vwait ::closetest_wait
        set ids [concat [lmap e [closetest_events notify <Notify>] { dict get $e -id }] \
            [lmap e [closetest_events message <Mentioned>] { regsub {^s-} [dict get $e -id] {} }]]
        mock_rename ::tacky_notify ToldBySealed {}
        mock_rename ::tacky_notify ToldBySealed.real ToldBySealed
        set full {}
        foreach {name m} $cases { if {$name in $ids} { lappend full $name } }
        list $call [expr {$call eq $full ? "same" : $full}]
    } -result {{contact subfrom subto gwuser ownserver subdomain listed rosterdom roomsvc domanswer answer unkbody unkempty mention dinvite rknown rcontact} same}

# The re-review of 2026-12-24.
proc told_bookmark {from room} {
    j message -from $from -to alice@example.com/res -type headline {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node urn:xmpp:bookmarks:1 {
                j item -id $room { j conference -ns urn:xmpp:bookmarks:1 -name New { j nick -body Ann } }
            }
        }
    }
}

test hints-a-room-bookmarked-on-another-device-is-ours \
    {our own account's urn:xmpp:bookmarks:1 event makes its room ours, for a new client and through an unlock without a session too: its mention notice is told and our echo by the bookmark's nick is not; an event from anyone else, or from a resource of ours, makes none; the call tier's caps ask for the events} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        t setting set -key messages_from_strangers -value 0
        set a [callstate_ready alice@example.com]
        callstate_roster $a
        t storage close_main
        set c [callstate_ready alice@example.com]
        $c conn feed [told_bookmark alice@example.com new@muc.example.com]
        $c conn feed [told_bookmark eve@example.net fake@evil.example]
        $c conn feed [told_bookmark alice@example.com/x fake2@evil.example]
        set out [expr {"urn:xmpp:bookmarks:1+notify" in [xsearch [$c caps BuildQueryNode] feature -gather @var]}]
        foreach unlocked {0 1} {
            $c destroy
            if {$unlocked} {
                t storage unlock -mainKey $K2
                t client alice@example.com
                t storage close_main
            }
            closetest_capture
            set c [callstate_ready alice@example.com]
            foreach room {new@muc.example.com fake@evil.example fake2@evil.example} {
                $c conn feed [told_mmn $room m$unlocked]
            }
            $c conn feed [j message -from new@muc.example.com/Ann -type groupchat -id e { j body -body mine }]
            lappend out [lmap e [closetest_events notify <Sealed>] { dict get $e -chat }]
        }
        set out
    } -result {1 new@muc.example.com new@muc.example.com}

test walk-the-host-is-told-before-the-record-says-so \
    {a message, live or of a walk's page, is told before it is sealed and recorded as told: a process killed between the two is sent it again and tells it again} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        walktest_full_with_cursor
        t storage close_main
        set c [callstate_ready alice@example.com]
        set ::told_at {}
        catch {rename ::tacky {}}
        proc ::tacky {verb args} {
            if {$verb ne "emit" || [lindex $args 1] ne "<Sealed>"} return
            set cs [t storage store]
            lappend ::told_at [list [closetest_inbox alice@example.com] \
                [dict size [dict get [::tacky::callinbox::told $cs alice@example.com] keys]] \
                [lindex [walktest_cursor alice@example.com] 0]]
        }
        set was [dict size [dict get [::tacky::callinbox::told [t storage store] alice@example.com] keys]]
        $c conn feed [closetest_chat alice@example.com peer@example.com/x m1 live]
        walktest_answer $c [walktest_query $c] [list a1 [told_stamp] [walktest_msg peer@example.com/x alice@example.com m2 walked]]
        list [lmap t $::told_at { lset t 1 [expr {[lindex $t 1] - $was}] }] [closetest_inbox alice@example.com] \
            [expr {[dict size [dict get [::tacky::callinbox::told [t storage store] alice@example.com] keys]] - $was}] \
            [lindex [walktest_cursor alice@example.com] 0]
    } -result {{{0 0 a0} {1 1 a0}} 2 2 a1}

test walk-a-reused-message-id-is-another-message \
    {on a server with no live archive ids the walk's copy of a message told live is known by its own id once: a later message under the same id is told, also where the first was read on another device; the same page again tells neither} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        walktest_full_with_cursor
        t storage close_main
        set c [callstate_ready alice@example.com]
        $c conn feed [closetest_chat alice@example.com peer@example.com/x 1 first]
        $c conn feed [closetest_chat alice@example.com bob@example.com/x 1 first]
        set page [list a1 [told_stamp] [walktest_msg peer@example.com/x alice@example.com 1 first] \
            a2 [told_stamp] [walktest_msg peer@example.com/y alice@example.com 1 second] \
            a3 [told_stamp] [walktest_msg bob@example.com/x alice@example.com 1 first] \
            a4 [told_stamp] [walktest_msg bob@example.com/x alice@example.com 1 second]]
        set out {}
        foreach again {0 1} {
            set iq [readpts_session $c]
            closetest_capture
            readpts_answer $c $iq [list bob@example.com a3 alice@example.com]
            walktest_page $c [walktest_query $c] $page
            lappend out [lsearch -all -inline -index 0 [told_seq] S]
        }
        set out
    } -result {{{S peer@example.com a2} {S bob@example.com a4}} {}}

test walk-no-floor-where-the-full-clients-walk-stopped-short \
    {a full client whose archive walk had not ended says nothing of the messages it does not list: more filed than the record holds, an older one it never had is told} \
    {*}$tiers_env -body {
        set max $::tacky::callinbox::TOLD_MAX
        set ::tacky::callinbox::TOLD_MAX 2
        closetest_open $K1 $K2
        walktest_full_with_cursor
        set a [callstate_ready alice@example.com]
        foreach i {1 2 3} { $a conn feed [closetest_chat alice@example.com peer$i@example.com/x m$i $i] }
        set complete [$a message walkComplete]
        t storage close_main
        set ::tacky::callinbox::TOLD_MAX $max
        closetest_capture
        set c [callstate_ready alice@example.com]
        walktest_answer $c [walktest_query $c] [list \
            a1 [told_stamp -120] [walktest_msg bob@example.com/x alice@example.com b1 "never had"]]
        list $complete [told_seq]
    } -result {0 {{S bob@example.com a1}}}

test hints-before-the-first-bookmarks-any-room-may-be-ours \
    {locked before the bookmarks were ever read, any room's mention notice is told, a timeout or a passing error saying nothing; read once, empty, none there or refused for good, only a known room's} \
    {*}$tiers_env -body {
        set out {}
        # (each round's message another: one told is not told again)
        set n 0
        foreach answer {none {wait internal-server-error} {wait remote-server-timeout} {cancel undefined-condition}
                {cancel item-not-found} {auth forbidden} {cancel service-unavailable} empty} {
            closetest_open $K1 $K2
            t setting set -key messages_from_strangers -value 0
            set a [callstate_ready alice@example.com]
            if {$answer ne "none"} {
                $a conn clear
                $a bookmarks request
                set id [xsearch [lindex [$a conn get_written] end] -get @id]
                $a conn feed [if {$answer eq "empty"} {
                    j iq -type result -id $id { j pubsub -ns http://jabber.org/protocol/pubsub { j items -node urn:xmpp:bookmarks:1 } }
                } else {
                    j iq -type error -id $id { j error -type [lindex $answer 0] { j [lindex $answer 1] -ns urn:ietf:params:xml:ns:xmpp-stanzas } }
                }]
            }
            t storage close_main
            closetest_capture
            set c [callstate_ready alice@example.com]
            $c conn feed [told_mmn some@muc.example.com n[incr n]]
            lappend out [llength [closetest_events notify <Sealed>]]
            t storage lock
            if {$answer ne "none"} {
                # The next account reads its list anew.
                t storage unlock -key $K1 -mainKey $K2
                set a [t client alice@example.com]
                [$a store] commit [list [::tacky::core::storage::op_module_delete [$a account_id] bookmarks filed]]
                t storage lock
            }
        }
        set out
    } -result {1 1 1 1 0 0 0 0}

# Issue #141: a sender without a node is anyone's server.
test hints-a-bare-domain-is-a-stranger-unless-known \
    {strangers off and our server's whole disco#items list kept, as search.tcl writes it from the answer: a bare domain is told of only when it is our own or under it (never merely ending like it), listed, in the roster at any subscription, the service of a room of ours (bookmarked elsewhere since too), pushed into the roster or written to since; with strangers on, with no list or only a cut one ever kept, or by hints from before, every one is} \
    {*}$tiers_env -body {
        set from {example.com deep.sub.example.com badexample.com svc.example.net gw.example.org muc.example.net muc2.example.net pushed.example.net wrote.example.net evil.example}
        set out {}
        foreach {strangers whole} {0 none 0 0 0 1 1 1} {
            closetest_open $K1 $K2
            t setting set -key messages_from_strangers -value $strangers
            set a [callstate_ready alice@example.com]
            callstate_roster $a {gw.example.org none}
            [$a store] commit [list [$a bookmarks PutOp {jid room@muc.example.net nick Ann autojoin 0}]]
            if {$whole ne "none"} { callstate_listed $a {svc.example.net other.example.net} $whole }
            t storage close_main
            set c [callstate_ready alice@example.com]
            $c conn feed [told_bookmark alice@example.com new@muc2.example.net]
            $c conn feed [j iq -type set -id p1 -from alice@example.com {
                j query -ns jabber:iq:roster { j item -jid pushed.example.net -subscription none }
            }]
            $c conn feed [told_wrote wrote.example.net]
            closetest_capture
            foreach d $from { $c conn feed [closetest_chat alice@example.com $d m-$d hi] }
            set told [lmap e [closetest_events notify <Sealed>] { dict get $e -chat }]
            lappend out [lmap d $from { if {$d in $told} continue; set d }]
            t storage lock
        }
        lappend out [hinttest_kinds [hinttest_hints] [list [closetest_chat alice@example.com evil.example m1 hi]]]
    } -result {{} {} {badexample.com evil.example} {} chat}

test hints-one-broken-source-takes-no-other-with-it \
    {a value no JID (or no list) in one source of the hints opens that door alone and the hints are written: a contact added since is told of, a stranger still is not where the list of domains is the broken one} \
    {*}$tiers_env -body {
        set out {}
        foreach case {none domains roster told rooms} {
            closetest_open $K1 $K2
            t setting set -key messages_from_strangers -value 0
            set a [callstate_ready alice@example.com]
            callstate_roster $a {old@example.com both}
            callstate_listed $a svc.example.net
            t storage close_main
            t storage unlock -mainKey $K2
            set a [callstate_ready alice@example.com]
            keep_roster_push $a new@example.com
            switch $case {
                domains {
                    [$a store] commit [list [::tacky::core::storage::op_module_put_text \
                        [$a account_id] search listed {whole 1 jids {a@@b c}}]]
                    # Read again by a client that has not.
                    $a destroy
                    set a [callstate_ready alice@example.com]
                }
                roster { [$a store] commit [list [::tacky::core::storage::op_roster_put \
                    [$a account_id] "x@@y@" -subscription both]] }
                rooms { [$a store] commit [list [$a bookmarks PutOp {jid "x@@y@" nick Ann autojoin 0}]] }
                told { [t storage store] commit [list [::tacky::callinbox::cursor_op [t storage store] \
                    alice@example.com a0 1]]
                    mock_rename ::tacky_messagestore receivedSince receivedSince.real
                    mock_proc ::tacky_messagestore receivedSince {s l} { error "disk I/O error" } }
            }
            t storage close_main
            if {$case eq "told"} {
                mock_rename ::tacky_messagestore receivedSince {}
                mock_rename ::tacky_messagestore receivedSince.real receivedSince
            }
            closetest_capture
            set c [callstate_ready alice@example.com]
            foreach from {new@example.com eve@example.net evil.example} {
                $c conn feed [closetest_chat alice@example.com $from m-$from hi]
            }
            $c conn feed [told_mmn some@muc.example.net]
            lappend out [lmap e [closetest_events notify <Sealed>] { dict get $e -chat }]
            t storage lock
        }
        set out
    } -result {new@example.com {new@example.com evil.example} {new@example.com eve@example.net evil.example} new@example.com {new@example.com evil.example some@muc.example.net}}

test hints-the-service-of-a-mux-room-is-known \
    {the service of a room joined natively over MUX is no stranger to the locked device, as to the full tier (mux servesRoom)} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        t setting set -key messages_from_strangers -value 0
        set a [callstate_ready alice@example.com]
        callstate_roster $a
        callstate_listed $a {svc.example.net other.example.net}
        mock_rename ::tacky_mux roomServices roomServices.real
        mock_proc ::tacky_mux roomServices {} { return mux.example.org }
        set full [$a message KnownDomain mux.example.org]
        t storage close_main
        mock_rename ::tacky_mux roomServices {}
        mock_rename ::tacky_mux roomServices.real roomServices
        closetest_capture
        set c [callstate_ready alice@example.com]
        foreach from {mux.example.org evil.example} { $c conn feed [closetest_chat alice@example.com $from m-$from hi] }
        list $full [lmap e [closetest_events notify <Sealed>] { dict get $e -chat }]
    } -result {1 mux.example.org}

# -- An app killed with its main tier open --------------------------------------
#
# What the locked tier starts from is as true then as after a lock: the open
# client writes it as it changes (client.tcl CallKeepSoon).

proc killtest_wait {ms} {
    set ::killtest_wait 0
    after $ms {set ::killtest_wait 1}
    vwait ::killtest_wait
}
# The app killed as it stands: its files as they are now, a new process, and
# the device key alone.
proc killtest_kill {} {
    uplevel 1 {
        killtest_wait 500
        file copy $cfg $cfg.kill
        t destroy
        file delete -force $cfg
        file rename $cfg.kill $cfg
        tacky_type create ::t -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        t storage unlock -key $K1
        closetest_capture
    }
}
proc killtest_live {n {sid ""}} {
    j message -from peer@example.com/phone -to alice@example.com/res -type chat -id m$n {
        j body -body "line $n"
        if {$sid ne ""} { j stanza-id -ns urn:xmpp:sid:0 -by alice@example.com -id $sid }
    }
}

foreach {ids sid} {with a9 without ""} {
    test kill-a-message-told-live-$ids-an-archive-id-is-not-told-again \
        {open, a message told live, the app killed, a push wakes the locked tier: its walk starts from that message, or passes over it, telling nothing, and tells what came after} \
        {*}$tiers_env -body {
            closetest_open $K1 $K2
            set a [walktest_full_with_cursor]
            killtest_wait 150
            walktest_run_complete $a
            set ::tacky_client::CALL_KEEP_MS 50
            $a conn feed [killtest_live 9 $sid]
            killtest_kill
            set c [callstate_ready alice@example.com]
            set q [walktest_query $c]
            walktest_answer $c $q [list \
                {*}[if {$sid eq ""} {list a9 [told_stamp -1] [walktest_msg peer@example.com/phone alice@example.com/res m9 "line 9"]}] \
                a10 [told_stamp] [walktest_msg peer@example.com/phone alice@example.com/res m10 "new"]]
            list [lindex [walktest_bounds $q] 0] [told_seq]
        } -cleanup "set ::tacky_client::CALL_KEEP_MS 5000\n[dict get $tiers_env -cleanup]" \
        -result [list [expr {$sid eq "" ? "a0" : $sid}] {{S peer@example.com a10}}]
}

test kill-whom-we-met-while-open-is-known-to-the-locked-tier \
    {strangers shut, a contact added, a room joined and somebody written to while open, then the app killed: the locked tier's hints have all of them, and its host is told of them, not of a stranger} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        set ::tacky_client::CALL_KEEP_MS 50
        set a [walktest_full_with_cursor]
        callstate_roster $a
        killtest_wait 150
        walktest_run_complete $a
        t setting set -key messages_from_strangers -value 0
        keep_roster_push $a friend@example.com
        $a message send -chat written@example.com -body hello
        $a muc join -jid room@muc.example.com -nick Ann
        $a conn feed [j presence -from room@muc.example.com/Ann -to alice@example.com/res {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -affiliation member -role participant
                j status -code 110
            }
        }]
        killtest_kill
        set c [callstate_ready alice@example.com]
        set n 0
        foreach from {friend written nobody} {
            $c conn feed [j message -from $from@example.com/x -to alice@example.com -type chat -id k[incr n] {
                j body -body hi
                j stanza-id -ns urn:xmpp:sid:0 -by alice@example.com -id K$n
            }]
        }
        set h [::tacky::callinbox::hints [t storage store] alice@example.com]
        list [dict get $h strangers] [llength [::tacky::callinbox::room_hint $h room@muc.example.com]] \
            [lmap e [closetest_events notify <Sealed>] { dict get $e -chat }]
    } -cleanup "set ::tacky_client::CALL_KEEP_MS 5000\n[dict get $tiers_env -cleanup]" \
    -result {0 6 {friend@example.com written@example.com}}

test kill-a-burst-is-kept-in-one-write \
    {two hundred messages in a row are one or two writes for the locked tier, none a message} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        set a [walktest_full_with_cursor]
        killtest_wait 150
        walktest_run_complete $a
        set ::killtest_writes 0
        set cs [$a cget -call-store]
        trace add execution $cs enter {apply {{cmd op} {
            if {[lindex $cmd 1] eq "commit"} { incr ::killtest_writes }
        }}}
        set ::tacky_client::CALL_KEEP_MS 300
        for {set n 100} {$n < 300} {incr n} { $a conn feed [killtest_live $n s$n] }
        killtest_wait 700
        list [expr {$::killtest_writes in {1 2 3 4}}] [lindex [walktest_cursor alice@example.com] 0]
    } -cleanup "set ::tacky_client::CALL_KEEP_MS 5000\n[dict get $tiers_env -cleanup]" -result {1 s299}

test kill-an-unreadable-message-told-before-the-open-client-alerts-anew \
    {a contact's message this device cannot read, told while locked; the unlock, then the app killed: the chat's next one alerts, as after a lock, and is no quiet second} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        set ::tacky_client::CALL_KEEP_MS 50
        walktest_full_with_cursor
        told_lock
        closetest_capture
        set c [callstate_ready alice@example.com]
        foreach id {u1 u2} { $c conn feed [told_unkeyed $id s-$id] }
        set out [list [told_quiet]]
        mock_rename ::tacky_omemo device_id device_id.real
        mock_proc ::tacky_omemo device_id {args} { return 7 }
        t storage unlock -mainKey $K2
        callstate_ready alice@example.com
        killtest_kill
        mock_rename ::tacky_omemo device_id {}
        mock_rename ::tacky_omemo device_id.real device_id
        set c [callstate_ready alice@example.com]
        $c conn feed [told_unkeyed u3 s-u3]
        lappend out [told_quiet]
    } -cleanup "set ::tacky_client::CALL_KEEP_MS 5000\n[dict get $tiers_env -cleanup]" \
    -result {{{not_for_us 0} {not_for_us 1}} {{not_for_us 0}}}

test kill-the-open-client-still-knows-names-in-a-room \
    {what the locked tier starts from written while we are in a room: the open client still names people} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        set a [walktest_full_with_cursor]
        $a muc join -jid room@muc.example.com -nick Ann
        $a conn feed [j presence -from room@muc.example.com/Ann -to alice@example.com/res {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -affiliation member -role participant
                j status -code 110
            }
        }]
        set was [$a nick Name peer@example.com]
        $a CallInboxHints
        expr {[$a nick Name peer@example.com] eq $was}
    } -result 1

test kill-a-message-of-a-failed-commit-is-below-the-cursor \
    {a burst whose commit fails, a later message filed on the same stream, which acks nothing more; the app killed, and the main tier closed too: the locked walk starts below the one that no store has} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        set ::tacky_client::CALL_KEEP_MS 50
        set a [walktest_full_with_cursor]
        killtest_wait 150
        walktest_run_complete $a
        killtest_wait 300
        set db [[$a store] db]
        $db commit_hook {expr 1}
        $a conn feed [killtest_live 1 lost1]
        catch {$a Durable}
        $db commit_hook {}
        $a conn feed [killtest_live 2 filed2]
        killtest_wait 400
        set out [list [$a ackHeld] [llength [$a message messagestore rowsByTarget peer@example.com lost1]]]
        lappend out [lindex [walktest_cursor alice@example.com] 0]
        t storage close_main
        lappend out [lindex [walktest_cursor alice@example.com] 0]
    } -cleanup "set ::tacky_client::CALL_KEEP_MS 5000\n[dict get $tiers_env -cleanup]" -result {1 0 a0 a0}

test kill-no-cursor-past-a-message-held-for-its-senders-list \
    {while a message waits in memory for its sender's device list, a newer one filed is no cursor; it is once none waits} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        set ::tacky_client::CALL_KEEP_MS 50
        set a [walktest_full_with_cursor]
        killtest_wait 150
        walktest_run_complete $a
        killtest_wait 300
        mock_rename ::tacky_omemo_incoming holdsUnlisted holdsUnlisted.real
        mock_proc ::tacky_omemo_incoming holdsUnlisted {} { return 1 }
        $a conn feed [killtest_live 1 s1]
        killtest_wait 400
        set out [lindex [walktest_cursor alice@example.com] 0]
        mock_rename ::tacky_omemo_incoming holdsUnlisted {}
        mock_rename ::tacky_omemo_incoming holdsUnlisted.real holdsUnlisted
        $a conn feed [killtest_live 2 s2]
        killtest_wait 400
        lappend out [lindex [walktest_cursor alice@example.com] 0]
    } -cleanup "set ::tacky_client::CALL_KEEP_MS 5000\n[dict get $tiers_env -cleanup]" -result {a0 s2}

# The commits to accounts.db of the client $a from now on, in ::killtest_writes;
# the first FAIL of them fail.
proc killtest_count {a {fail 0}} {
    set ::killtest_writes 0
    set ::killtest_fail $fail
    trace add execution [$a cget -call-store] enter {apply {{cmd op} {
        if {[lindex $cmd 1] ne "commit"} return
        incr ::killtest_writes
        if {[incr ::killtest_fail -1] >= 0} { error "database is locked" }
    }}}
}

test kill-what-is-written-is-one-commit-and-tried-again \
    {a message told live is one commit for the locked tier, its cursor and its record; one that fails is made again} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        set ::tacky_client::CALL_KEEP_MS 50
        set a [walktest_full_with_cursor]
        killtest_wait 150
        walktest_run_complete $a
        killtest_wait 300
        set out {}
        foreach {n fail} {1 0 2 1} {
            killtest_count $a $fail
            $a conn feed [killtest_live $n s$n]
            killtest_wait 400
            trace remove execution [$a cget -call-store] enter [lindex [trace info execution [$a cget -call-store]] 0 1]
            lappend out $::killtest_writes [lindex [walktest_cursor alice@example.com] 0]
        }
        set out
    } -cleanup "set ::tacky_client::CALL_KEEP_MS 5000\n[dict get $tiers_env -cleanup]" -result {1 s1 2 s2}

test kill-a-rooms-line-that-rang-is-told \
    {a room's line the host was told of is in the record the locked tier starts from, by the room's bare JID; one it was not told of asks for no write} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        set ::tacky_client::CALL_KEEP_MS 50
        set a [walktest_full_with_cursor]
        killtest_wait 150
        walktest_run_complete $a
        killtest_wait 300
        killtest_count $a
        $a emit message <New> -jid room@muc.example.com?join -message {own_id {}}
        killtest_wait 300
        set out $::killtest_writes
        $a emit notify <Notify> -jid room@muc.example.com?join -timestamp 1 -server_id R1 -id r1 -mention 1
        killtest_wait 300
        set cs [$a cget -call-store]
        set salt [dict get [::tacky::callinbox::hints $cs alice@example.com] salt]
        lappend out $::killtest_writes [dict getdef [::tacky::callinbox::told $cs alice@example.com] keys \
            [::tacky::callinbox::told_key $salt room@muc.example.com R1 r1] none]
    } -cleanup "set ::tacky_client::CALL_KEEP_MS 5000\n[dict get $tiers_env -cleanup]" -result {0 1 1}

test kill-hints-wait-for-the-first-walks-end \
    {a contact pushed before the session's archive was read asks for no hints; the walk's end writes them} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        set ::tacky_client::CALL_KEEP_MS 50
        set a [callstate_ready alice@example.com]
        set cs [$a cget -call-store]
        keep_roster_push $a friend@example.com
        killtest_wait 400
        set out [llength [::tacky::callinbox::hints $cs alice@example.com]]
        walktest_full_with_cursor
        killtest_wait 150
        walktest_run_complete $a
        killtest_wait 400
        lappend out [expr {[llength [::tacky::callinbox::hints $cs alice@example.com]] > 0}]
    } -cleanup "set ::tacky_client::CALL_KEEP_MS 5000\n[dict get $tiers_env -cleanup]" -result {0 1}

test kill-hints-do-not-take-a-cut-walk-for-the-end \
    {the link drops with the first walk under way: what the last lock wrote still stands} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        set ::tacky_client::CALL_KEEP_MS 50
        set a [callstate_ready alice@example.com]
        keep_roster_push $a friend@example.com
        $a OnInterrupted ""
        killtest_wait 400
        llength [::tacky::callinbox::hints [$a cget -call-store] alice@example.com]
    } -cleanup "set ::tacky_client::CALL_KEEP_MS 5000\n[dict get $tiers_env -cleanup]" -result 0

test kill-told-live-after-an-unlock-is-not-told-again \
    {locked and unlocked on the kept stream, a message told live, then the app killed: the locked walk does not tell it again} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        set ::tacky_client::CALL_KEEP_MS 50
        set a [walktest_full_with_cursor]
        killtest_wait 150
        walktest_run_complete $a
        killtest_wait 200
        t storage close_main
        t storage unlock -mainKey $K2
        set f [t client alice@example.com]
        $f conn feed [killtest_live 1 s1]
        killtest_wait 200
        walktest_run_complete $f
        killtest_wait 400
        set cs [$f cget -call-store]
        set salt [dict get [::tacky::callinbox::hints $cs alice@example.com] salt]
        list [$f tier] [lindex [walktest_cursor alice@example.com] 0] [dict exists \
            [::tacky::callinbox::told $cs alice@example.com] keys \
            [::tacky::callinbox::told_key $salt peer@example.com s1 m1]]
    } -cleanup "set ::tacky_client::CALL_KEEP_MS 5000\n[dict get $tiers_env -cleanup]" -result {full s1 1}

# -- Missed calls while the main tier is shut (notify <MissedCall>) --------------

# What was told of missed calls: {sid reason nick, whether its time is that of
# the SECS-old end}.
proc missed_seq {{secs 0}} {
    lmap e [closetest_events notify <MissedCall>] {
        list [dict get $e -jid] [dict get $e -sid] [dict get $e -reason] [dict get $e -nick] \
            [expr {abs([clock seconds] - $secs - [dict get $e -timestamp] / 1000000) <= 3}]
    }
}
# The walk of $c, answered with one page; each of CALLS is {secs-ago action sid from to}.
proc missed_walk {c calls {complete true} {id c}} {
    set n 0
    walktest_answer $c [walktest_query $c] [concat {*}[lmap r $calls {
        lassign $r ago action sid from to
        list $id[incr n] [told_stamp -$ago] [walktest_jmi $action $sid $from $to]
    }]] $complete
}
proc missed_locked {} {
    uplevel 1 {
        closetest_open $K1 $K2
        set a [walktest_full_with_cursor]
        callstate_roster $a {peer@example.com both}
        walktest_run_complete $a
        t storage close_main
        closetest_capture
        set c [callstate_ready alice@example.com]
    }
}

foreach {name ago reason} {young 5 retracted old 3600 retracted} {
    test missed-a-call-the-locked-walk-brings-is-told-once-$name \
        {locked, the walk brings a call its caller gave up: told with the caller, no name and the archive's time; not by the next process, whose walk brings it again, nor at the unlock} \
        {*}$tiers_env -body {
            missed_locked
            set ago [set ::missed_ago]
            set calls [list [list [expr {$ago + 3}] propose ms1 peer@example.com/phone alice@example.com] \
                [list $ago retract ms1 peer@example.com/phone alice@example.com]]
            missed_walk $c $calls
            set out [list [missed_seq $ago]]
            set out2 [lmap e [closetest_events calls <Ended>] { list [dict get $e -outcome] [dict get $e -peer] \
                [expr {abs([clock seconds] - $ago - [dict get $e -timestamp] / 1000000) <= 3}] }]
            killtest_kill
            set c [callstate_ready alice@example.com]
            missed_walk $c $calls true d
            lappend out [missed_seq $ago]
            closetest_capture
            t storage unlock -mainKey $K2
            set f [callstate_ready alice@example.com]
            callstate_roster $f {peer@example.com both}
            missed_walk $f $calls true e
            lappend out [missed_seq $ago] [ringtest_calls $f] $out2
        } -setup "[dict get $tiers_env -setup]\nset ::missed_ago $ago" \
        -result [list [list [list peer@example.com ms1 $reason {} 1]] {} {} {{peer@example.com missed ms1}} \
            [if {$name eq "young"} {list {missed peer@example.com 1}}]]
}

test missed-a-ring-the-caller-took-back-while-locked-is-told-once \
    {locked, a call rings and its caller gives up: told; killed, the next process's walk brings the same call and tells nothing} \
    {*}$tiers_env -body {
        missed_locked
        ringtest_propose $c ms2 peer@example.com/phone
        ringtest_retract $c ms2 peer@example.com/phone
        set out [list [missed_seq]]
        killtest_kill
        set c [callstate_ready alice@example.com]
        missed_walk $c {{3 propose ms2 peer@example.com/phone alice@example.com} {1 retract ms2 peer@example.com/phone alice@example.com}}
        lappend out [missed_seq]
    } -result {{{peer@example.com ms2 retracted {} 1}} {}}

test missed-what-the-locked-tier-told-the-unlock-does-not \
    {locked, a call rings and its caller gives up: told; killed, the next process is unlocked at once and its own walk brings the same call within the ring: a row, and nothing told} \
    {*}$tiers_env -body {
        missed_locked
        ringtest_propose $c ms5 peer@example.com/phone
        ringtest_retract $c ms5 peer@example.com/phone
        set out [list [lmap e [missed_seq] { lindex $e 1 }]]
        killtest_kill
        t storage unlock -mainKey $K2
        set f [callstate_ready alice@example.com]
        callstate_roster $f {peer@example.com both}
        missed_walk $f {{3 propose ms5 peer@example.com/phone alice@example.com} {1 retract ms5 peer@example.com/phone alice@example.com}}
        lappend out [missed_seq] [ringtest_calls $f]
    } -result {ms5 {} {{peer@example.com missed ms5}}}

test missed-what-the-open-client-told-the-locked-walk-does-not \
    {open, a call rings and its caller gives up: told; the app killed, the locked walk brings the call and tells nothing} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        set a [walktest_full_with_cursor]
        callstate_roster $a {peer@example.com both}
        walktest_run_complete $a
        killtest_wait 150
        closetest_capture
        set ::tacky_client::CALL_KEEP_MS 50
        ringtest_propose $a ms3 peer@example.com/phone
        ringtest_retract $a ms3 peer@example.com/phone
        set out [list [lmap e [missed_seq] { lindex $e 1 }]]
        killtest_kill
        set c [callstate_ready alice@example.com]
        missed_walk $c {{3 propose ms3 peer@example.com/phone alice@example.com} {1 retract ms3 peer@example.com/phone alice@example.com}}
        lappend out [missed_seq] [lmap e [closetest_events calls <Incoming>] { dict get $e -sid }]
    } -cleanup "set ::tacky_client::CALL_KEEP_MS 5000\n[dict get $tiers_env -cleanup]" -result {ms3 {} {}}

# Each: the walk's pages, of calls nobody is to hear of as missed.
foreach {name pages} {
    taken-elsewhere {{{9 propose P} {8 proceed L} {5 finish P}}}
    taken-elsewhere-a-page-before {{{9 propose P} {8 proceed L}} {{5 retract P}}}
    taken-directly-elsewhere {{{9 propose P}} {{5 finish P}}}
    declined-elsewhere {{{9 propose P}} {{8 reject L} {7 retract P}}}
    declined-here {{{9 propose P} {8 reject R}}}
    taken-here-and-given-up {{{9 propose P} {8 proceed R} {7 retract P}}}
    with-no-end-in-sight {{{9 propose P}}}
    a-strangers {{{9 propose S} {5 retract S}}}
    of-our-own {{{9 propose L} {5 retract L}}}
    taken-back-from-one-device {{{9 propose P} {5 retract PL}}}
} {
    foreach {when base} {young 0 old 3600} {
        if {$when eq "young" && $name eq "with-no-end-in-sight"} continue
        test missed-no-$when-call-$name \
            {locked, the walk brings a call answered or declined by a device of ours, one the archive has no end of, a stranger's, our own, or one taken back from another device alone: none is told as missed} \
            {*}$tiers_env -setup "[dict get $tiers_env -setup]\nset ::missed_case [list [list $pages $base]]" -body {
                closetest_open $K1 $K2
                t setting set -key calls_from_strangers -value 0
                set a [walktest_full_with_cursor]
                callstate_roster $a {peer@example.com both}
                walktest_run_complete $a
                t storage close_main
                closetest_capture
                set c [callstate_ready alice@example.com]
                lassign $::missed_case pages base
                set at 0
                foreach page $pages {
                    missed_walk $c [lmap line $page {
                        lassign $line ago action who
                        lassign [dict get {
                            P {peer@example.com/phone alice@example.com}
                            PL {peer@example.com/phone alice@example.com/laptop}
                            S {eve@example.net/x alice@example.com}
                            L {alice@example.com/laptop peer@example.com/phone}
                            R {alice@example.com/res peer@example.com/phone}
                        } $who] from to
                        list [expr {$base + $ago}] $action ms4 $from $to
                    }] [expr {[incr at] == [llength $pages]}] p$at-
                    if {$at == 1} { callstate_roster $c {peer@example.com both} }
                }
                missed_seq
            } -result {}
    }
}

# A line of the followed room@muc.example.com, as the account's archive has it.
proc killtest_line {n} {
    j message -from room@muc.example.com -to alice@example.com {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node urn:xmpp:mucsub:nodes:messages {
                j item -id R$n {
                    j message -from room@muc.example.com/Bob -type groupchat -id r$n {
                        j body -body "line $n"
                        j stanza-id -ns urn:xmpp:sid:0 -by room@muc.example.com -id R$n
                    }
                }
            }
        }
    }
}

test kill-a-rooms-line-an-earlier-process-rang-for-is-not-told-again \
    {a line of a followed room rang for, the app killed, opened again, told of a message in a chat of two and killed again: the locked walk tells the room's next line and not that one} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        set ::tacky_client::CALL_KEEP_MS 50
        set a [walktest_full_with_cursor]
        [$a store] commit [list [$a bookmarks PutOp [list jid room@muc.example.com nick Ann autojoin 0]]]
        killtest_wait 150
        walktest_run_complete $a
        $a emit notify <Notify> -jid room@muc.example.com?join -timestamp 1 -server_id R1 -id r1 -mention 0
        killtest_kill
        t storage unlock -mainKey $K2
        set f [walktest_full_with_cursor]
        killtest_wait 150
        $f conn feed [killtest_live 2 s2]
        killtest_kill
        set c [callstate_ready alice@example.com]
        walktest_answer $c [walktest_query $c] [list \
            e1 [told_stamp -2] [killtest_line 1] \
            s2 [told_stamp -1] [walktest_msg peer@example.com/phone alice@example.com/res m2 "line 2"] \
            e3 [told_stamp] [killtest_line 3]]
        told_seq
    } -cleanup "set ::tacky_client::CALL_KEEP_MS 5000\n[dict get $tiers_env -cleanup]" -result {{S room@muc.example.com R3}}

# The archive read out of the calls' order: the <retract/> first, as a walk begun
# again from its cursor's stamp has it, or one that came live. AT is the seconds
# all is older than, TAKEN whether our laptop answered.
foreach {when base} {young 0 old 3600} {
    foreach {said lines result} {
        taken {{9 propose P} {8 accept L}} {}
        declined {{9 propose P} {8 reject L}} {}
        unanswered {{9 propose P}} {{peer@example.com ms6 retracted {} 1}}
    } {
        test missed-a-retract-read-first-$when-$said-call \
            {locked, the caller's retract is read a page before the propose and our other device's answer: told as missed only where nobody answered, once the walk is over} \
            {*}$tiers_env -setup "[dict get $tiers_env -setup]\nset ::missed_case [list [list $lines $base]]" -body {
                missed_locked
                lassign $::missed_case lines base
                missed_walk $c [list [list [expr {$base + 5}] retract ms6 peer@example.com/phone alice@example.com]] false p1-
                set before [missed_seq]
                missed_walk $c [lmap line $lines {
                    lassign $line ago action who
                    lassign [dict get {
                        P {peer@example.com/phone alice@example.com} L {alice@example.com/laptop peer@example.com/phone}
                    } $who] from to
                    list [expr {$base + $ago}] $action ms6 $from $to
                }] true p2-
                list $before [missed_seq [expr {$base + 5}]]
            } -result [list {} $result]
    }
}

test missed-a-live-retract-before-the-walk-brings-an-answered-call \
    {locked, the caller's retract comes live while the walk is out, whose page has the propose and our other device's accept: nothing is told as missed} \
    {*}$tiers_env -body {
        missed_locked
        ringtest_retract $c ms7 peer@example.com/phone
        missed_walk $c {{5 propose ms7 peer@example.com/phone alice@example.com} {4 accept ms7 alice@example.com/laptop peer@example.com/phone}}
        missed_seq
    } -result {}

foreach {name items result} {
    a-contact {peer@example.com both eve@example.net both} {{} 1 {{eve@example.net missed ms8}} 0}
    a-stranger {peer@example.com both} {{} 1 {} 0}
} {
    test missed-the-unlock-judges-an-old-call-of-$name-the-hints-lack \
        {locked, the walk brings an old missed call of one the hints do not name, and no roster comes: not told, but kept, and the unlock shows it where the roster names the caller} \
        {*}$tiers_env -setup "[dict get $tiers_env -setup]\nset ::missed_items [list $items]" -body {
            closetest_open $K1 $K2
            t setting set -key calls_from_strangers -value 0
            set a [walktest_full_with_cursor]
            callstate_roster $a {peer@example.com both}
            walktest_run_complete $a
            t storage close_main
            closetest_capture
            set c [callstate_ready alice@example.com]
            missed_walk $c {{3609 propose ms8 eve@example.net/x alice@example.com} {3605 retract ms8 eve@example.net/x alice@example.com}}
            $c calls ReleaseDeferred
            set out [list [missed_seq] [ringtest_kept]]
            killtest_kill
            t storage unlock -mainKey $K2
            set f [callstate_ready alice@example.com]
            callstate_roster $f $::missed_items
            walktest_run_complete $f
            $f CallInboxCalls 1
            lappend out [ringtest_calls $f] [ringtest_kept]
        } -result $result
}

# An answer of our laptop beside the caller's <retract/>, both in the archive, by
# their stamps: AGO the answer's seconds, the retract's 5; ORDER how they are read.
foreach {when base} {young 0 old 3600} {
    foreach {said ago} {before 8 at-once-with 5 after 3} {
        foreach {how action} {taken accept declined reject} {
            foreach order {retract-first answer-first} {
                test missed-$when-$how-$said-the-retract-$order \
                    {locked, our other device's answer is archived beside the caller's retract: missed only where it is stamped after it, whichever is read first} \
                    {*}$tiers_env -setup "[dict get $tiers_env -setup]\nset ::missed_case [list [list $base $ago $action $order]]" -body {
                        missed_locked
                        lassign $::missed_case base ago action order
                        set now [clock seconds]
                        set at {apply {{s} {clock format $s -format %Y-%m-%dT%H:%M:%SZ -gmt 1}}}
                        set back [list r1 [{*}$at [expr {$now - $base - 5}]] \
                            [walktest_jmi retract ms9 peer@example.com/phone alice@example.com]]
                        set word [list a1 [{*}$at [expr {$now - $base - $ago}]] \
                            [walktest_jmi $action ms9 alice@example.com/laptop peer@example.com/phone]]
                        set propose [list p1 [{*}$at [expr {$now - $base - 9}]] \
                            [walktest_jmi propose ms9 peer@example.com/phone alice@example.com]]
                        walktest_answer $c [walktest_query $c] [if {$order eq "retract-first"} {
                            concat $back $word $propose
                        } else { concat $word $back $propose }]
                        llength [missed_seq [expr {$base + 5}]]
                    } -result [expr {$said eq "after"}]
            }
        }
    }
}

# The locked client of alice, bob a contact in its hints and strangers let
# in; the caps of the inbox as SET, {NAME VALUE ...}, while BODY runs in the
# caller.
proc fulltest_caps {set body} {
    set was {}
    dict for {name value} $set {
        dict set was $name [set ::tacky::callinbox::$name]
        set ::tacky::callinbox::$name $value
    }
    try { uplevel 1 $body } finally {
        dict for {name value} $was { set ::tacky::callinbox::$name $value }
    }
}

proc fulltest_locked {} {
    upvar 1 K1 K1 K2 K2
    closetest_open $K1 $K2
    set a [walktest_full_with_cursor]
    callstate_roster $a {bob@example.com both}
    t storage close_main
    closetest_capture
    callstate_ready alice@example.com
}

proc fulltest_told {} {
    lmap e [closetest_events notify <Sealed>] { dict get $e -chat }
}

test closemain-a-full-inbox-still-tells-of-messages-and-reads \
    {with a full inbox the host is told of a live message and that a chat was read on another device, though neither is kept} \
    {*}$tiers_env -body {
        set c [fulltest_locked]
        walktest_answer $c [walktest_query $c] {}
        fulltest_caps {MAX_ROWS 0} {
            $c conn feed [closetest_chat alice@example.com bob@example.com/x b1 "hi"]
            $c conn feed [told_wrote bob@example.com]
        }
        list [fulltest_told] [lmap e [closetest_events notify <SealedRead>] { dict get $e -chat }] \
            [closetest_inbox alice@example.com]
    } -result {bob@example.com bob@example.com 0}

# Where the first question for the account's archive in $written reads from:
# {after ID} on from a row, {peek} the newest page.
proc keep_walk {written} {
    foreach st $written {
        if {[dict get $st tag] ne "iq" || [xsearch $st -get @to] ne ""} continue
        if {![llength [xsearch $st query -ns urn:xmpp:mam:2]]} continue
        if {[llength [xsearch $st query set before]]} { return peek }
        return [list after [xsearch $st query set after -get body]]
    }
    return none
}

test keep-an-unlock-reads-the-archive-on-from-where-it-was-read-to \
    {the account's archive read through on this session up to s12, its newest row s9: the unlock asks after s12; read through on another session, or a message dropped by the call tier, it asks the newest page} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        set a [callstate_ready alice@example.com]
        $a conn feed [j message -from peer@example.com/phone -to alice@example.com/res -type chat -id m9 {
            j body -body nine
            j stanza-id -ns urn:xmpp:sid:0 -by alice@example.com -id s9
        }]
        set out {}
        foreach case {same other dropped} {
            set a [t client alice@example.com]
            set since [$a sessionSince]
            tacky::kept::put $a message read_to [list [expr {$case eq "other" ? $since - 1 : $since}] s9 s12]
            t storage close_main
            set c [t client alice@example.com]
            if {$case eq "dropped"} {
                fulltest_caps {MAX_ROWS 0} {
                    $c conn feed [closetest_chat alice@example.com peer@example.com/phone m10 ten]
                }
            }
            $c conn clear
            t storage unlock -mainKey $K2
            lappend out $case [keep_walk [[t client alice@example.com] conn get_written]]
        }
        set out
    } -result {same {after s12} other peek dropped peek}

set keep_room room@muc.example.com

# $c in keep_room, which says it has an archive and whose its ids are.
proc keep_join {c} {
    global keep_room
    $c muc join -jid $keep_room -nick Ann
    foreach st [$c conn get_written] {
        if {[xsearch $st -get @to] ne $keep_room || ![llength [xsearch $st query -ns http://jabber.org/protocol/disco#info]]
                || [xsearch $st query -get @node] ne ""} continue
        $c conn feed [j iq -type result -from $keep_room -to alice@example.com/res -id [xsearch $st -get @id] {
            j query -ns http://jabber.org/protocol/disco#info {
                j identity -category conference -type text
                foreach f {http://jabber.org/protocol/muc urn:xmpp:mam:2 urn:xmpp:sid:0} { j feature -var $f }
            }
        }]
    }
    $c conn feed [j presence -from $keep_room/Ann -to alice@example.com/res {
        j x -ns http://jabber.org/protocol/muc#user {
            j item -affiliation member -role participant
            j status -code 110
        }
    }]
    update
}
proc keep_line {c id} {
    global keep_room
    $c conn feed [j message -from $keep_room/bob -to alice@example.com/res -type groupchat -id m$id {
        j body -body "line $id"
        j stanza-id -ns urn:xmpp:sid:0 -by $keep_room -id $id
    }]
}
# The room's archive questions in $c's stream: where each reads from.
proc keep_room_walks {c} {
    global keep_room
    set out {}
    foreach st [$c conn get_written] {
        if {[xsearch $st -get @to] ne $keep_room || ![llength [xsearch $st query -ns urn:xmpp:mam:2]]} continue
        if {[llength [xsearch $st query set before]]} { lappend out peek } else { lappend out [xsearch $st query set after -get body] }
    }
    return $out
}
# The last of them answered with nothing more, the archive's last id LAST.
proc keep_room_read {c last} {
    global keep_room
    foreach st [lreverse [$c conn get_written]] {
        if {[xsearch $st -get @to] ne $keep_room || ![llength [xsearch $st query -ns urn:xmpp:mam:2]]} continue
        set qid [xsearch $st query -get @queryid]
        if {$last ne ""} {
            $c conn feed [j message -from $keep_room -to alice@example.com/res {
                j result -ns urn:xmpp:mam:2 -queryid $qid -id $last {
                    j forwarded -ns urn:xmpp:forward:0 {
                        j delay -ns urn:xmpp:delay -stamp 2024-01-01T00:00:00Z
                        j message -from $keep_room/bob -type groupchat { j silent -ns urn:example:silent }
                    }
                }
            }]
        }
        $c conn feed [j iq -type result -from $keep_room -to alice@example.com/res -id [xsearch $st -get @id] {
            j fin -ns urn:xmpp:mam:2 -complete true {
                j set -ns http://jabber.org/protocol/rsm { if {$last ne ""} { j first -body $last; j last -body $last } }
            }
        }]
        update
        return
    }
    error "nothing asked of the room"
}
proc keep_relock {K2} {
    t storage close_main
    [t client alice@example.com] conn clear
    t storage unlock -mainKey $K2
    t client alice@example.com
}

foreach {what rows before} {
    with-rows  1 0
    without-rows  0 0
    filed-before-the-join  1 1
} {
    test keep-a-room-is-read-on-from-where-it-was-read-to-$what \
        {a room read up to r5; an unlock's page is not answered yet when a line comes live, then a lock: the next unlock still asks from r5, not from that line, and again once that is read, from the line} \
        {*}$tiers_env -body {
            global keep_room
            closetest_open $K1 $K2
            set a [callstate_ready alice@example.com]
            keep_join $a
            if {$rows} { keep_line $a r1 }
            keep_room_read $a r5
            # As a MUC/Sub event the call tier sealed leaves it: a row above
            # the note, which no join vouches for.
            set note [tacky::kept::get $a room_read $keep_room?join]
            if {$before} { keep_line $a r9 }
            set f [keep_relock $K2]
            if {$before} { tacky::kept::put $f room_read $keep_room?join $note }
            keep_join $f
            set first [lindex [keep_room_walks $f] 0]
            if {!$before} { keep_line $f r9 }
            set f [keep_relock $K2]
            keep_join $f
            set second [lindex [keep_room_walks $f] 0]
            keep_room_read $f r9
            keep_line $f r10
            set f [keep_relock $K2]
            keep_join $f
            list $first $second [lindex [keep_room_walks $f] 0]
        } -result {r5 r5 r10}
}

test keep-a-message-dropped-in-one-lock-is-looked-for-after-the-next \
    {the call tier dropped a message; the unlock's reading of the archive has not ended when the next lock comes: the unlock after that asks the newest page too, and looks again for a read point the archive had nothing for} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        set a [callstate_ready alice@example.com]
        $a conn feed [j message -from peer@example.com/phone -to alice@example.com/res -type chat -id m9 {
            j body -body nine
            j stanza-id -ns urn:xmpp:sid:0 -by alice@example.com -id s9
        }]
        tacky::kept::put $a message read_to [list [$a sessionSince] s9 s12]
        tacky::kept::put $a mds_missed peer@example.com [list s11 gone [$a sessionSince]]
        t storage close_main
        set c [t client alice@example.com]
        fulltest_caps {MAX_ROWS 0} { $c conn feed [closetest_chat alice@example.com peer@example.com/phone m10 ten] }
        $c conn clear
        t storage unlock -mainKey $K2
        set f [t client alice@example.com]
        set first [keep_walk [$f conn get_written]]
        $f conn feed [j message -from peer@example.com/phone -to alice@example.com/res -type chat -id m11 {
            j body -body eleven
            j stanza-id -ns urn:xmpp:sid:0 -by alice@example.com -id s20
        }]
        set f [keep_relock $K2]
        list $first [keep_walk [$f conn get_written]] [lindex [tacky::kept::get $f mds_missed peer@example.com] 2]
    } -result {peek peek 0}

# The disco#info questions without a node, and the avatar ones, $c wrote to $jid.
proc keep_asked_of {c jid} {
    set out {}
    foreach st [$c conn get_written] {
        if {[xsearch $st -get @to] ne $jid || [xsearch $st -get @type] ne "get"} continue
        if {[llength [xsearch $st query -ns http://jabber.org/protocol/disco#info]]
                && [xsearch $st query -get @node] eq ""} { lappend out info }
        if {[xsearch $st pubsub items -get @node] eq "urn:xmpp:avatar:metadata"} { lappend out avatar }
        if {[llength [xsearch $st vCard -ns vcard-temp]]} { lappend out vcard }
    }
    return $out
}
# Answers the last get $c wrote to $jid with the children BODY.
proc keep_answer {c jid body} {
    foreach st [lreverse [$c conn get_written]] {
        if {[xsearch $st -get @to] ne $jid || [xsearch $st -get @type] ne "get"} continue
        $c conn feed [j iq -type result -from $jid -to alice@example.com/res -id [xsearch $st -get @id] $body]
        return
    }
    error "nothing asked of $jid"
}
proc keep_gateway {c ver} {
    $c conn feed [j presence -from tg.example.com -to alice@example.com/res {
        j c -ns http://jabber.org/protocol/caps -hash sha-1 -node urn:example:gw -ver $ver
    }]
}

test keep-what-a-server-said-is-not-asked-again-after-a-lock \
    {a gateway's disco#info answered before the lock answers the unlock's client, once the event loop is idle and in no <Ready>; it is asked when the gateway said other capabilities during the lock, and on a session bound since} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        set a [callstate_ready alice@example.com]
        keep_gateway $a AAAA
        $a disco ask tg.example.com -command {apply {{st} {}}}
        keep_answer $a tg.example.com { j query -ns http://jabber.org/protocol/disco#info { j feature -var urn:example:one } }
        set out {}
        foreach case {kept changed} {
            t storage close_main
            set c [t client alice@example.com]
            if {$case eq "changed"} { keep_gateway $c BBBB }
            $c conn clear
            t storage unlock -mainKey $K2
            set f [t client alice@example.com]
            set ::keepgot {}
            $f disco ask tg.example.com -command {apply {{st} { lappend ::keepgot {*}[xsearch $st query feature -gather @var] }}}
            set now $::keepgot
            update
            lappend out $case $now $::keepgot [keep_asked_of $f tg.example.com]
            if {$case eq "changed"} { keep_answer $f tg.example.com { j query -ns http://jabber.org/protocol/disco#info { j feature -var urn:example:two } } }
        }
        t storage close_main
        set c [t client alice@example.com]
        $c conn fire_interrupted "connection reset"
        $c conn fire_ready 0
        $c conn clear
        t storage unlock -mainKey $K2
        set f [t client alice@example.com]
        $f disco ask tg.example.com -command {apply {{st} {}}}
        update
        lappend out bound [keep_asked_of $f tg.example.com]
    } -result {kept {} urn:example:one {} changed {} {} info bound info}

test keep-a-services-features-and-a-rooms-channel-list-after-a-lock \
    {disco info and mucsub supported of a service answered before the lock ask nothing after it, and the MUX rooms the host was told of go with the session; a dropped message drops both} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        set a [callstate_ready alice@example.com]
        $a disco info -jid conference.example.com -command {apply {{d} {}}}
        keep_answer $a conference.example.com { j query -ns http://jabber.org/protocol/disco#info { j feature -var urn:xmpp:mucsub:0 } }
        update
        $a mux sessionTake lobby@mux.example.com
        $a bus publish <Ready>
        set out {}
        foreach case {kept dropped} {
            t storage close_main
            set c [t client alice@example.com]
            if {$case eq "dropped"} {
                fulltest_caps {MAX_ROWS 0} {
                    $c conn feed [closetest_chat alice@example.com peer@example.com/phone m10 ten]
                }
            }
            t storage unlock -mainKey $K2
            set f [t client alice@example.com]
            $f conn clear
            set ::keepgot {}
            $f disco info -jid conference.example.com -command {apply {{d} { lappend ::keepgot [dict get $d features] }}}
            $f mucsub supported -jid conference.example.com -command {apply {{n} { lappend ::keepgot $n }}}
            update
            lappend out $case $::keepgot [keep_asked_of $f conference.example.com] [$f mux sessionNotes]
        }
        set out
    } -result {kept {urn:xmpp:mucsub:0 1} {} lobby@mux.example.com dropped {} info {}}

test keep-a-contact-without-a-picture-is-not-asked-again-after-a-lock \
    {a shown contact that answered it has no picture is not asked at the unlock; one set during the lock, told by its event, is fetched} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        set a [callstate_ready alice@example.com]
        keep_roster_push $a peer@example.com
        $a avatar visible -jid peer@example.com
        keep_answer $a peer@example.com { j pubsub -ns http://jabber.org/protocol/pubsub { j items -node urn:xmpp:avatar:metadata } }
        keep_answer $a peer@example.com { j vCard -ns vcard-temp }
        set out [keep_asked_of $a peer@example.com]
        foreach case {same set} {
            t storage close_main
            set c [t client alice@example.com]
            if {$case eq "set"} {
                $c conn feed [j message -from peer@example.com -to alice@example.com/res -type headline {
                    j event -ns http://jabber.org/protocol/pubsub#event {
                        j items -node urn:xmpp:avatar:metadata {
                            j item -id 0123456789012345678901234567890123456789 {
                                j metadata -ns urn:xmpp:avatar:metadata {
                                    j info -id 0123456789012345678901234567890123456789 -bytes 10 -type image/png
                                }
                            }
                        }
                    }
                }]
            }
            $c conn clear
            t storage unlock -mainKey $K2
            set f [t client alice@example.com]
            keep_roster_push $f peer@example.com
            $f avatar visible -jid peer@example.com
            update
            lappend out $case [keep_asked_of $f peer@example.com] [llength [lmap st [$f conn get_written] {
                if {[xsearch $st pubsub items -get @node] ne "urn:xmpp:avatar:data"} continue
                set st
            }]]
        }
        set out
    } -result {avatar vcard same {} 0 set {} 1}

test closemain-a-full-inbox-still-tells-of-the-archive-walks-messages \
    {with a full inbox the walk tells the messages of all its pages and keeps none; the next session goes on after them, and the cursor of what is kept stays} \
    {*}$tiers_env -body {
        set c [fulltest_locked]
        fulltest_caps {MAX_ROWS 0} {
            walktest_answer $c [walktest_query $c] [list \
                w1 [told_stamp 60] [walktest_msg bob@example.com/x alice@example.com o1 one]] false
            walktest_answer $c [walktest_query $c] [list \
                w2 [told_stamp 120] [walktest_msg carol@example.com/x alice@example.com o2 two]]
            set out [list [fulltest_told] [closetest_inbox alice@example.com] \
                [lindex [walktest_cursor alice@example.com] 0]]
            set c [callstate_ready alice@example.com]
            lappend out [lindex [walktest_bounds [walktest_query $c]] 0]
        }
    } -result {{bob@example.com carol@example.com} 0 a0 w2}

test closemain-one-stranger-cannot-fill-the-inbox \
    {a stranger's messages past his share are not kept but told; another stranger's first message and a contact's are kept, and the share is there again once the inbox was filed} \
    {*}$tiers_env -body {
        set c [fulltest_locked]
        walktest_answer $c [walktest_query $c] {}
        fulltest_caps {STRANGER_ROWS 2} {
            foreach n {1 2 3 4} {
                $c conn feed [closetest_chat alice@example.com eve@example.net/r$n e$n "e$n"]
            }
            $c conn feed [closetest_chat alice@example.com new@example.org/x n1 "first"]
            foreach n {1 2 3} { $c conn feed [closetest_chat alice@example.com bob@example.com/x b$n "b$n"] }
        }
        set out [list [llength [fulltest_told]] [closetest_inbox alice@example.com]]
        t storage unlock -mainKey $K2
        callstate_ready alice@example.com
        foreach who {eve@example.net new@example.org bob@example.com} {
            lappend out [lmap r [closetest_rows alice@example.com $who] { lindex $r 0 }]
        }
        lappend out [[[t storage store] db] onecolumn {SELECT count(*) FROM module_state WHERE key LIKE 's:%'}]
    } -result {8 6 {e1 e2} first {b1 b2 b3} 0}

test closemain-all-strangers-together-leave-room-for-contacts \
    {strangers' messages together have a share of the inbox: past it none of theirs is kept, whoever sends it, receipts and all, and a contact's still is} \
    {*}$tiers_env -body {
        set c [fulltest_locked]
        walktest_answer $c [walktest_query $c] {}
        fulltest_caps {STRANGERS_ROWS 2} {
            $c conn feed [j message -from s0@example.net/x -to alice@example.com/res -id r0 {
                j received -ns urn:xmpp:receipts -id q
            }]
            foreach n {1 2 3} { $c conn feed [closetest_chat alice@example.com s$n@example.net/x m$n "m$n"] }
            $c conn feed [closetest_chat alice@example.com bob@example.com/x b1 "hi"]
        }
        list [fulltest_told] [closetest_inbox alice@example.com]
    } -result {{s1@example.net s2@example.net s3@example.net bob@example.com} 3}

test closemain-a-strangers-share-holds-in-the-archive-walk \
    {a walked page is kept without what a stranger sent past his share, and all of it is told} \
    {*}$tiers_env -body {
        set c [fulltest_locked]
        fulltest_caps {STRANGER_ROWS 2} {
            walktest_answer $c [walktest_query $c] [list \
                w1 [told_stamp 60] [walktest_msg eve@example.net/x alice@example.com o1 e1] \
                w2 [told_stamp 61] [walktest_msg eve@example.net/x alice@example.com o2 e2] \
                w3 [told_stamp 62] [walktest_msg eve@example.net/x alice@example.com o3 e3] \
                w4 [told_stamp 63] [walktest_msg bob@example.com/x alice@example.com o4 b1]]
            set out [list [llength [fulltest_told]] [lindex [walktest_cursor alice@example.com] 0]]
        }
        t storage unlock -mainKey $K2
        callstate_ready alice@example.com
        foreach who {eve@example.net bob@example.com} {
            lappend out [lmap r [closetest_rows alice@example.com $who] { lindex $r 0 }]
        }
        set out
    } -result {4 w4 {e1 e2} b1}


# ---- where a room was read to, against sealed copies and the rest ----------

# A room's line as MUC/Sub hands it over while we are not in the room.
proc keep_copy {c id} {
    global keep_room
    $c conn feed [j message -from $keep_room -to alice@example.com/res {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node urn:xmpp:mucsub:nodes:messages {
                j item -id $id {
                    j message -from $keep_room/bob -to alice@example.com -type groupchat -id m$id {
                        j body -body "line $id"
                        j stanza-id -ns urn:xmpp:sid:0 -by $keep_room -id $id
                    }
                }
            }
        }
    }]
    update
}
# In the room, its archive read to r5; with ROWS a stored row r1.
proc keep_in_room {K1 K2 rows} {
    global keep_room
    closetest_open $K1 $K2
    set a [callstate_ready alice@example.com]
    $a mucsub Put $keep_room Ann messages
    keep_join $a
    if {$rows} { keep_line $a r1 }
    keep_room_read $a r5
    return $a
}

foreach {what rows script} {
    after-a-live-line  0 {
        set f [keep_relock $K2]
        keep_join $f
        keep_line $f r9
        t storage close_main
        keep_copy [t client alice@example.com] r12
    }
    while-out-unheard  1 {
        keep_copy $f r9
        t storage close_main
        keep_copy [t client alice@example.com] r12
    }
    twice-with-no-join  0 {
        t storage close_main
        keep_copy [t client alice@example.com] r7
        t storage unlock -mainKey $K2
        t storage close_main
        keep_copy [t client alice@example.com] r12
    }
} {
    test keep-a-sealed-copy-stands-for-no-line-before-it-$what \
        {a room read up to r5 and MUC/Sub copies above lines nobody heard: the unlock asks the room after r5} \
        {*}$tiers_env -body {
            set f [keep_in_room $K1 $K2 $rows]
            eval $script
            [t client alice@example.com] conn clear
            t storage unlock -mainKey $K2
            set f [t client alice@example.com]
            keep_join $f
            list [lindex [keep_room_walks $f] 0] \
                [expr {{line r12} in [lmap r [closetest_rows alice@example.com $keep_room?join] { lindex $r 0 }]}]
        } -result {r5 1}
}

test keep-a-copy-in-a-room-with-no-row-holds-its-place-over-a-new-session \
    {a room read up to r5, no line of it here, that put us out unheard: a copy r9 comes, then a fresh bind; the walk still starts at r5} \
    {*}$tiers_env -body {
        set f [keep_in_room $K1 $K2 0]
        keep_copy $f r9
        $f conn fire_state waiting
        $f conn fire_disconnect "session gone"
        $f conn clear
        $f conn fire_ready 0
        keep_join $f
        list [lindex [keep_room_walks $f] 0] [dict get [$f message roomwalks RoomFrontier $keep_room?join get] value]
    } -result {peek r5}

test keep-a-sealed-copy-stands-where-it-came \
    {a MUC/Sub copy sealed an hour before the unlock is filed at the time it came, so what is said between the two stands below it} \
    {*}$tiers_env -body {
        set f [keep_in_room $K1 $K2 1]
        t storage close_main
        keep_copy [t client alice@example.com] r7
        set came [::tacky::clock::microseconds]
        ::tacky::clock::shift 3600000
        t storage unlock -mainKey $K2
        keep_join [t client alice@example.com]
        ::tacky::clock::shift -3600000
        lmap r [closetest_rows alice@example.com $keep_room?join] {
            if {[lindex $r 0] ne "line r7"} continue
            expr {abs([lindex $r 1] - $came) < 5000000}
        }
    } -result 1

test keep-a-room-left-or-cleared-is-joined-as-new \
    {a room read up to r5, then left, or its history cleared, or everyone's: after a lock the join asks for the newest page} \
    {*}$tiers_env -body {
        set out {}
        set f [keep_in_room $K1 $K2 1]
        foreach how {left cleared all} {
            switch $how {
                left {
                    $f muc leave -jid $keep_room
                    $f conn feed [j presence -type unavailable -from $keep_room/Ann -to alice@example.com/res {
                        j x -ns http://jabber.org/protocol/muc#user {
                            j item -affiliation member -role none
                            j status -code 110
                        }
                    }]
                    update
                    $f message clear_history -chat $keep_room?join
                }
                cleared { $f message clear_history -chat $keep_room?join }
                all { $f message clear_history }
            }
            set f [keep_relock $K2]
            keep_join $f
            lappend out [lindex [keep_room_walks $f] 0]
            keep_line $f r1$how
            keep_room_read $f r5
        }
        set out
    } -result {peek peek peek}

test keep-a-message-dropped-is-looked-for-by-the-client-that-can \
    {the call tier dropped a message and the link went; the unlock's client never got the stream, another lock comes, the link is resumed: the next unlock asks the newest page} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        set a [callstate_ready alice@example.com]
        $a conn feed [j message -from peer@example.com/phone -to alice@example.com/res -type chat -id m9 {
            j body -body nine
            j stanza-id -ns urn:xmpp:sid:0 -by alice@example.com -id s9
        }]
        tacky::kept::put $a message read_to [list [$a sessionSince] s9 s12]
        t storage close_main
        set c [t client alice@example.com]
        fulltest_caps {MAX_ROWS 0} { $c conn feed [closetest_chat alice@example.com peer@example.com/phone m10 ten] }
        $c conn fire_state waiting
        t storage unlock -mainKey $K2
        t storage close_main
        set c [t client alice@example.com]
        $c conn fire_ready 1
        $c conn clear
        t storage unlock -mainKey $K2
        keep_walk [[t client alice@example.com] conn get_written]
    } -result peek

# A small server with six subscribed rooms and one contact, and short random
# sequences of what may come between a lock and an unlock (KEEP_FUZZ="FROM TO"
# runs those seeds by hand; one seed alone replays itself). After a last quiet unlock every
# line of either archive is in its chat or in a hole of it.
namespace eval keepfuzz {
    variable rng 1
    proc rnd {n} { variable rng; set rng [expr {($rng * 48271) % 2147483647}]; expr {$rng % $n} }
    proc stamp {us} {
        return [clock format [expr {$us / 1000000}] -format %Y-%m-%dT%H:%M:%S -gmt 1].[format %06d [expr {$us % 1000000}]]Z
    }
    proc c {} { t client alice@example.com }
    proc say {what} { variable log; lappend log $what }

    proc start {seed} {
        variable rng [expr {($seed * 2654435 + 7) % 2147483646 + 1}]
        variable N            ;# the last line's number (the account's go on over the seeds)
        variable archive      ;# {id us body} each, body "" for no row
        if {![info exists N]} { lassign {0 {acc {}}} N archive }
        variable rooms [lmap k {a b c d e f} { string cat room$seed$k@muc.example.com }]
        variable in {}        ;# room -> whether it has us
        variable cleared {}   ;# room -> lines up to this number were cleared away
        variable first {}     ;# room -> lines up to this one were said before its first page was read
        foreach room $rooms {
            dict set archive $room {}
            dict set in $room 0
            dict set cleared $room $N
        }
        variable up 1         ;# the link
        variable late {}      ;# the ids of those that did
        variable queue {}     ;# what the session keeps for us while it is down
        variable asked {}     ;# archive questions not answered: {which iq}
        variable tier full
        variable cap [lindex {3 50} [rnd 2]]
        variable log {}
        variable peer peer$seed@example.com
    }

    # What the client wrote since: answered, but for the archive questions.
    proc serve {} {
        variable asked; variable in; variable up; variable archive
        variable rooms
        for {set i 0} {$i < 50} {incr i} {
            update
            if {!$up} return
            set written [[c] conn get_written]
            [c] conn clear
            if {![llength $written]} return
            foreach st $written {
                set to [xsearch $st -get @to]
                if {[dict get $st tag] eq "presence" && [set room [regsub {/.*} $to {}]] in $rooms} {
                    if {[xsearch $st -get @type] eq "unavailable"} {
                        if {[dict get $in $room]} {
                            [c] conn feed [j presence -type unavailable -from $room/Ann -to alice@example.com/res {
                                j x -ns http://jabber.org/protocol/muc#user {
                                    j item -affiliation member -role none
                                    j status -code 110
                                }
                            }]
                        }
                        dict set in $room 0
                    } elseif {![dict get $in $room] && [llength [xsearch $st x -ns http://jabber.org/protocol/muc]]} {
                        dict set in $room 1
                        [c] conn feed [j presence -from $room/Ann -to alice@example.com/res {
                            j x -ns http://jabber.org/protocol/muc#user {
                                j item -affiliation member -role participant
                                j status -code 110
                            }
                        }]
                    }
                }
                if {[dict get $st tag] ne "iq" || [xsearch $st -get @type] ni {get set}} continue
                if {[llength [xsearch $st query -ns urn:xmpp:mam:2]] && [xsearch $st -get @type] eq "set"} {
                    lappend asked [list [expr {$to in $rooms ? $to : "acc"}] $st]
                } elseif {$to in $rooms && [llength [xsearch $st query -ns http://jabber.org/protocol/disco#info]]} {
                    [c] conn feed [j iq -type result -from $to -id [xsearch $st -get @id] {
                        j query -ns http://jabber.org/protocol/disco#info {
                            j identity -category conference -type text
                            foreach f {http://jabber.org/protocol/muc urn:xmpp:mam:2 urn:xmpp:sid:0} { j feature -var $f }
                        }
                    }]
                } elseif {$to in {"" alice@example.com} && [llength [xsearch $st query -ns http://jabber.org/protocol/disco#info]]} {
                    [c] conn feed [j iq -type result -from alice@example.com -id [xsearch $st -get @id] {
                        j query -ns http://jabber.org/protocol/disco#info {
                            j identity -category account -type registered
                            foreach f {urn:xmpp:mam:2 urn:xmpp:sid:0} { j feature -var $f }
                        }
                    }]
                } else {
                    refuse $st service-unavailable
                }
            }
        }
    }

    proc refuse {iq cond} {
        [c] conn feed [j iq -type error -from [xsearch $iq -get @to] -id [xsearch $iq -get @id] {
            j error -type [expr {$cond eq "internal-server-error" ? "wait" : "cancel"}] {
                j $cond -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }]
    }

    # The archive question number I answered.
    proc answer {i {fail 0}} {
        variable asked; variable archive; variable cap
        lassign [lindex $asked $i] which iq
        set asked [lreplace $asked $i $i]
        set q [lindex [xsearch $iq query] 0]
        say "answer $which after [xsearch $q set after -get body] [lmap f [xsearch $q x field] {
            if {[dict get $f attrs var] eq "FORM_TYPE"} continue
            list [dict get $f attrs var] [xsearch $f value -get body]
        }] fail $fail"
        if {$fail} { refuse $iq internal-server-error; serve; return }
        set all [dict get $archive $which]
        foreach field [xsearch $q x field] {
            if {[dict get $field tag] ne "field"} continue
            set value [xsearch $field value -get body]
            switch [dict get $field attrs var] {
                start { set us [::tacky_backup::ParseStamp $value]; set all [lmap e $all { if {[lindex $e 1] < $us} continue; set e }] }
                end { set us [::tacky_backup::ParseStamp $value]; set all [lmap e $all { if {[lindex $e 1] > $us} continue; set e }] }
                with { if {$which eq "acc"} { set all [lmap e $all { if {[lindex $e 3] ne $value} continue; set e }] } }
            }
        }
        set after [xsearch $q set after -get body]
        set before [xsearch $q set before -get body]
        foreach {id cut} [list $after {$k+1 end} $before {0 $k-1}] {
            if {$id eq ""} continue
            if {[lsearch -exact -index 0 [dict get $archive $which] $id] < 0} { refuse $iq item-not-found; serve; return }
            set n [string range $id 1 end]
            set all [lmap e $all {
                set m [string range [lindex $e 0] 1 end]
                if {$cut eq {0 $k-1} ? $m >= $n : $m <= $n} continue
                set e
            }]
        }
        variable first; variable N
        if {$which ne "acc" && ![dict exists $first $which]} { dict set first $which $N }
        set max [xsearch $q set max -get body]
        set max [expr {$max eq "" ? $cap : min($max, $cap)}]
        set complete [expr {[llength $all] <= $max ? "true" : "false"}]
        set page [expr {[llength [xsearch $q set before]] ? [lrange $all end-[expr {$max - 1}] end] : [lrange $all 0 $max-1]}]
        set own [expr {$which ne "acc" ? $which : "alice@example.com"}]
        foreach e $page {
            lassign $e id us body who
            [c] conn feed [j message -from $own -to alice@example.com/res {
                j result -ns urn:xmpp:mam:2 -queryid [xsearch $q -get @queryid] -id $id {
                    j forwarded -ns urn:xmpp:forward:0 {
                        j delay -ns urn:xmpp:delay -stamp [stamp $us]
                        j #as-is [line $which $id $body 0 $who]
                    }
                }
            }]
        }
        [c] conn feed [j iq -type result -from $own -to alice@example.com/res -id [xsearch $iq -get @id] {
            j fin -ns urn:xmpp:mam:2 -complete $complete {
                j set -ns http://jabber.org/protocol/rsm {
                    if {[llength $page]} { j first -body [lindex $page 0 0]; j last -body [lindex $page end 0] }
                }
            }
        }]
        serve
    }

    proc line {which id body live who} {
        if {$which ne "acc"} {
            return [j message -from $which/bob -to alice@example.com/res -type groupchat -id m$id {
                if {$body eq ""} { j silent -ns urn:example:silent } else { j body -body $body }
                if {$live} { j stanza-id -ns urn:xmpp:sid:0 -by $which -id $id }
            }]
        }
        j message -from $who/phone -to alice@example.com/res -type chat -id m$id {
            if {$body eq ""} { j silent -ns urn:example:silent } else { j body -body $body }
            if {$live} { j stanza-id -ns urn:xmpp:sid:0 -by alice@example.com -id $id }
        }
    }

    proc deliver {st} {
        variable up; variable queue
        if {$up} { [c] conn feed $st; serve } else { lappend queue $st }
    }

    # A line said in WHICH: to the room as an occupant hears it, as a copy
    # where it has us not (COPY), or not at all.
    proc said {which copy {body 1}} {
        variable N; variable archive; variable in; variable peer; variable up; variable late
        set id [string index $which 0][incr N]
        set body [expr {$body ? "line $id" : ""}]
        dict lappend archive $which [list $id [::tacky::clock::microseconds] $body $peer]
        if {!$up} { lappend late $id }
        say "[stamp [::tacky::clock::microseconds]] $which $id in [expr {$which ne "acc" && [dict get $in $which]}] copy $copy body [expr {$body ne ""}]"
        if {$which eq "acc" || [dict get $in $which]} { deliver [line $which $id $body 1 $peer]; return }
        if {!$copy} return
        deliver [j message -from $which -to alice@example.com/res {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node urn:xmpp:mucsub:nodes:messages {
                    j item -id $id { j #as-is [line $which $id $body 1 $peer] }
                }
            }
        }]
    }

    proc lock {} {
        variable tier; variable asked {}; variable in; variable up
        serve
        t storage close_main
        set tier call
        serve
        # (Written to a link that is down, the leave goes with its queue.)
        set in [dict map {_ has} $in { set has 0 }]
    }
    proc unlock {} {
        variable tier; variable asked {}; variable K2
        t storage unlock -mainKey $K2
        set tier full
        serve
    }
    proc join {room} {
        if {![[c] muc is_joined -jid $room]} { catch { [c] muc join -jid $room -nick Ann } }
        serve
    }
    proc link {how} {
        variable up; variable queue; variable in; variable asked
        switch $how {
            down { set up 0; [c] conn fire_state waiting; [c] conn fire_interrupted "connection reset" }
            resumed {
                set up 1
                [c] conn fire_ready 1
                foreach st $queue { [c] conn feed $st }
                set queue {}
            }
            fresh {
                if {$up} { set up 0; [c] conn fire_state waiting; [c] conn fire_interrupted "connection reset" }
                [c] conn fire_disconnect "session gone"
                [c] conn clear
                lassign {1 {} {}} up queue asked
                set in [dict map {_ has} $in { set has 0 }]
                [c] conn fire_ready 0
            }
        }
        serve
    }

    proc step {} {
        variable tier; variable up; variable in; variable asked; variable N; variable cleared; variable peer; variable first; variable rooms
        set room [lindex $rooms [rnd 6]]
        ::tacky::clock::shift [expr {1000 * [lindex {3 20 400 4000} [rnd 4]]}]
        set r [rnd 100]
        if {$r < 34} {
            for {set i 0} {$i < 3} {incr i} {
                said [lindex $rooms [rnd 6]] [expr {[rnd 10] < 6}] [expr {[rnd 10] < 7}]
            }
        } elseif {$r < 40} {
            said acc 0 [expr {[rnd 10] < 7}]
        } elseif {$r < 62} {
            say [expr {$tier eq "full" ? "lock" : "unlock"}]
            if {$tier eq "full"} {
                lock
            } else {
                unlock
                foreach room $rooms { if {[rnd 5]} { say "join $room"; join $room } }
            }
        } elseif {$r < 80} {
            for {set k 0} {$k < 3 && [llength $asked] && $up} {incr k} {
                set i [rnd [llength $asked]]
                set fail [expr {[rnd 6] == 0}]
                answer $i $fail
            }
        } elseif {$r < 84} {
            if {$up} { say down; link down } else { say resumed; link resumed }
        } elseif {$r < 87} {
            say fresh; link fresh
        } elseif {$r < 91} {
            if {[dict get $in $room]} { say "put out of $room"; dict set in $room 0 }
        } elseif {$r < 93} {
            if {$tier eq "call"} {
                say "dropped"
                fulltest_caps {MAX_ROWS 0} { said acc 0 }
            }
        } elseif {$r < 95} {
            if {$tier eq "full"} {
                say "cleared $room"; dict set cleared $room $N; dict unset first $room
                [c] message clear_history -chat $room?join
                serve
            }
        } elseif {$r < 96} {
            if {$tier eq "full" && $up} { say "leave $room"; dict unset first $room; catch { [c] muc leave -jid $room }; serve }
        } elseif {$tier eq "full"} {
            say "join $room"; join $room
        }
    }

    # The lines of the two archives that are in no chat and in no hole.
    proc missing {} {
        variable archive; variable cleared; variable peer; variable first; variable rooms; variable late
        set out {}
        foreach which [concat $rooms acc] {
            set chat [expr {$which eq "acc" ? $peer : "$which?join"}]
            set known [expr {$which eq "acc" ? 0 : max([dict get $cleared $which], [dict get $first $which])}]
            set have {}
            foreach m [[c] message messagestore rows $chat] {
                if {[dict get $m body] ne ""} { dict set have [dict get $m body] [dict get $m timestamp] }
            }
            set holes [[c] message messagestore hole list $chat]
            set lines [lmap e [dict get $archive $which] { if {[lindex $e 2] eq "" || [lindex $e 3] ne $peer} continue; set e }]
            for {set i 0} {$i < [llength $lines]} {incr i} {
                lassign [lindex $lines $i] id us body
                if {[dict exists $have $body]} continue
                # (Before a room's first page is read no note says where it
                # was read to: its first join reads the newest page alone.)
                if {[string range $id 1 end] <= $known} continue
                set lo 0; set hi [expr {1 << 62}]
                foreach e [lrange $lines 0 $i-1] { if {[dict exists $have [lindex $e 2]]} { set lo [dict get $have [lindex $e 2]] } }
                foreach e [lrange $lines $i+1 end] { if {[dict exists $have [lindex $e 2]]} { set hi [dict get $have [lindex $e 2]]; break } }
                set held 0
                foreach h $holes { if {[lindex $h 0] >= $lo && [lindex $h 0] <= $hi} { set held 1 } }
                if {!$held} { lappend out $id }
            }
            # And in the archive's order, but for what the session held while
            # the link was down: nobody says when that came.
            set last ""
            foreach e $lines {
                if {![dict exists $have [lindex $e 2]] || [string range [lindex $e 0] 1 end] <= $known || [lindex $e 0] in $late} continue
                set at [dict get $have [lindex $e 2]]
                if {$last ne "" && $at < $last} { lappend out order:[lindex $e 0] }
                set last $at
            }
        }
        return $out
    }

    proc seed {n} {
        variable asked; variable tier; variable up; variable K2; variable log; variable N; variable cap
        start $n
        variable rooms
        link fresh
        foreach room $rooms {
            [c] mucsub Put $room Ann messages
            for {set i [rnd 6]} {$i > 0} {incr i -1} { said $room 0 [rnd 2] }
            join $room
        }
        for {set i [rnd 6]} {$i > 0 && [llength $asked]} {incr i -1} { answer 0 }
        if {[rnd 3]} { while {[llength $asked]} { answer 0 } }
        for {set i [expr {10 + [rnd 25]}]} {$i > 0} {incr i -1} { step }
        say "-- the last"
        if {!$up} { link resumed }
        if {$tier eq "full"} { lock }
        ::tacky::clock::shift 60000
        unlock
        foreach room $rooms { join $room }
        for {set i 0} {[llength $asked] && $i < 300} {incr i} { answer 0 }
        set out [missing]
        if {$i >= 300} { lappend out endless }
        return $out
    }
}

# Seeds FROM to TO, each with six rooms and a contact of its own, on a fresh
# session: those that lost a line, each with what it lost.
proc keep_fuzz {from to K1 K2} {
    set out {}
    set ::keepfuzz::K2 $K2
    closetest_open $K1 $K2
    callstate_ready alice@example.com
    t account disable -acc bob@example.com
    try {
        for {set n $from} {$n <= $to} {incr n} {
            if {[catch {::keepfuzz::seed $n} lost opts]} { set lost [list failed [dict get $opts -errorinfo]] }
            if {![llength $lost]} continue
            lappend out $n $lost
            if {[info exists ::env(KEEP_FUZZ)]} { puts "seed $n: [::join $lost]\n    [::join $::keepfuzz::log "\n    "]" }
        }
    } finally {
        # (The steps moved the clock on.)
        ::tacky::clock::shift [expr {[::clock milliseconds] - [::tacky::clock::milliseconds]}]
    }
    return $out
}

test keep-any-order-of-locks-and-lines-loses-none \
    {30 random sequences, six rooms in each, of locks, unlocks, live lines, sealed copies, unheard lines, archive answers whole, cut and refused, links gone, resumed and bound anew: after a last quiet unlock every line is in its chat, in the archive's order, or in a hole} \
    {*}$tiers_env -body {
        keep_fuzz {*}[if {[info exists ::env(KEEP_FUZZ)]} { set ::env(KEEP_FUZZ) } else { list 1 30 }] $K1 $K2
    } -result {}

test keep-an-answer-to-the-join-before-a-lock-is-not-the-next-joins \
    {a link so slow that a room answers the first unlock's join, and the leave at the lock after it, once the second unlock has joined: that join's own answer has us in the room} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        callstate_ready alice@example.com
        set ids {}
        foreach _ {1 2} {
            set f [keep_relock $K2]
            $f muc join -jid $keep_room -nick Ann
            foreach st [$f conn get_written] {
                if {[dict get $st tag] eq "presence" && [xsearch $st -get @to] eq "$keep_room/Ann"
                        && [xsearch $st -get @type] eq ""} { lappend ids [xsearch $st -get @id] }
            }
        }
        foreach {type id} [list "" [lindex $ids 0] unavailable "" "" [lindex $ids end]] {
            $f conn feed [j presence {*}[if {$type ne ""} { list -type $type }] {*}[if {$id ne ""} { list -id $id }] \
                    -from $keep_room/Ann -to alice@example.com/res {
                j x -ns http://jabber.org/protocol/muc#user {
                    j item -affiliation member -role [expr {$type eq "" ? "participant" : "none"}]
                    j status -code 110
                }
            }]
            update
        }
        list [llength [lsort -unique $ids]] [$f muc is_joined -jid $keep_room]
    } -result {2 1}

# A room's own presence, with its avatar's hash (XEP-0486).
proc keep_room_avatar {c hash} {
    global keep_room
    $c conn feed [j presence -from $keep_room -to alice@example.com/res {
        j x -ns vcard-temp:x:update { j photo -body $hash }
    }]
}

# What $c asked for the room's vCard, answered with PNG; how often it asked.
proc keep_room_vcard {c png} {
    global keep_room
    set n 0
    foreach st [$c conn get_written] {
        if {[xsearch $st -get @to] ne $keep_room || ![llength [xsearch $st vCard -ns vcard-temp]]} continue
        incr n
        $c conn feed [j iq -type result -from $keep_room -to alice@example.com/res -id [xsearch $st -get @id] {
            j vCard -ns vcard-temp { j PHOTO { j TYPE -body image/png; j BINVAL -body [binary encode base64 $png] } }
        }]
    }
    $c conn clear
    update
    return $n
}

test keep-a-rooms-own-presence-is-not-held-over-a-lock \
    {in a room whose avatar's hash came in a presence of its own, before the lock and during it: what is handed over is the contacts' presences alone; the room, joined after the unlock, says its hash again, and the picture is fetched and told} \
    {*}$tiers_env -body {
        closetest_open $K1 $K2
        set old [string cat \x89PNG\r\n\x1a\n old]
        set new [string cat \x89PNG\r\n\x1a\n new]
        set a [callstate_ready alice@example.com]
        keep_presence $a peer@example.com/phone
        keep_join $a
        keep_room_avatar $a [::tacky::xmpp::sha1hex $old]
        set asked [keep_room_vcard $a $old]
        set held [list [lsort [dict keys [set [$a info vars Ledger]]]]]
        t storage close_main
        set c [t client alice@example.com]
        keep_room_avatar $c [::tacky::xmpp::sha1hex $new]
        keep_presence $c peer@example.com/laptop
        lappend held [lsort [dict keys [set [$c info vars Ledger]]]]
        $c conn clear
        t storage unlock -mainKey $K2
        set f [t client alice@example.com]
        $f avatar visible -jid $keep_room
        keep_join $f
        closetest_capture
        keep_room_avatar $f [::tacky::xmpp::sha1hex $new]
        lappend asked [keep_room_vcard $f $new]
        list $held $asked [lmap e $::closetest_events {
            if {[lindex $e 0] ne "avatar"} continue
            list [lindex $e 1] [dict getdef [lrange $e 2 end] -jid ""] \
                [expr {[dict getdef [lrange $e 2 end] -hash ""] eq [::tacky::xmpp::sha1hex $new]}]
        }]
    } -result {{peer@example.com/phone {peer@example.com/laptop peer@example.com/phone}} {1 1} {{<Update> room@muc.example.com 1}}}
