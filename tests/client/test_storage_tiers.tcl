package require tcltest
namespace import ::tcltest::*
package require tacky::driver
package require tacky::xmpp::client
package require sqlite3

# The two tiers (store/storage.tcl's header, 2026-10-20): accounts.db
# under the call tier's DEK and accounts.db.keys, every <jid>.aps under the
# main tier's and data.keys. What this suite covers is the storage module's
# part -- `split` and what it writes, the `call` state an unlock lands in
# without a main-tier secret, the promotion from it, the slots and the
# autolock policy over two files, a split cut short on either side of its
# manifest, and decrypt, destroy and the stale-file rules on a split store.
# The clients built in the call tier and their promotion are tacky_type's
# and calls.tcl's, tested beside them; here the accounts are never enabled,
# so no client is built, and the boot or the promotion is seen through the
# state the store reports and the events it emits.

set tierstest_k1 [string repeat 1 32]
set tierstest_k2 [string repeat 2 32]
set tierstest_wrong [string repeat 9 32]

proc tierstest_newdirs {} {
    set cfg [file tempdir tacky-tiers-test]
    set data [file join $cfg data]
    set cache [file join $cfg cache]
    file mkdir $data $cache
    return [list $cfg $data $cache]
}

# tacky_type's own `tacky emit` calls need a `tacky` command; these tests
# construct tacky_type directly and record what storage emits instead.
proc tierstest_stub_tacky {} {
    catch {rename ::tacky {}}
    set ::tierstest_events {}
    proc ::tacky {verb args} {
        if {$verb eq "emit" && [lindex $args 0] eq "storage"} {
            lappend ::tierstest_events [lrange $args 1 end]
        }
    }
}
proc tierstest_unstub_tacky {} {
    catch {rename ::tacky {}}
}

# tacky_type as these tests build it. Its PromoteClients (installation.tcl),
# which the unlock from `call` ends in, has no client to rebuild here: the
# accounts are never enabled.
proc tierstest_create {cfg data cache} {
    tacky_type create ::t -media-backend remote -transient 0 \
        -config-dir $cfg -data-dir $data -cache-dir $cache
    return ::t
}

# Two accounts, and a per-account store for foo alone holding one row,
# written the way client.tcl writes it: a tacky_store at the account's
# path, under the key `rawkey` hands out. bar never connected and has no
# file, which a split must take as it is.
proc tierstest_populate {t data} {
    $t account add -acc foo@example.com
    $t account add -acc bar@example.com
    set opts {}
    if {[$t storage rawkey] ne ""} { lappend opts -rawkey [$t storage rawkey] }
    set s [tacky_store ::tierstest_src -path [file join $data foo@example.com.aps] {*}$opts]
    try {
        $s commit [list [::tacky::core::storage::op_module_put_text \
            [$s account_id foo@example.com] scratch x hello]]
    } finally {
        $s destroy
    }
}

# The row foo's store holds, read under `key`; "wrong" when the key does
# not open the file.
proc tierstest_row {data key} {
    set opts {}
    if {$key ne ""} { lappend opts -rawkey $key }
    if {[catch {tacky_store ::tierstest_dst -path [file join $data foo@example.com.aps] {*}$opts} s opts]} {
        if {"WRONG_KEY" in [dict get $opts -errorcode]} { return wrong }
        return -options $opts $s
    }
    try {
        return [$s module_get_text [$s account_id foo@example.com] scratch x]
    } finally {
        $s destroy
    }
}

# Whether a database file opens under a raw key: opens or wrong, read the
# way the storage module's Probe reads it.
proc tierstest_opens {path key} {
    sqlite3 ::tierstest_probe $path
    try {
        ::tierstest_probe eval "PRAGMA key = \"x'[binary encode hex $key]'\""
        if {[catch {::tierstest_probe eval {SELECT count(*) FROM sqlite_master}}]} {
            return wrong
        }
        return opens
    } finally {
        ::tierstest_probe close
    }
}

# Both keyrings' slots and bound slots, read from the files.
proc tierstest_both {cfg} {
    set call [::tacky::core::keyring::info [file join $cfg accounts.db.keys]]
    set main [::tacky::core::keyring::info [file join $cfg data.keys]]
    list [dict get $call slots] [dict get $call hardware] \
        [dict get $main slots] [dict get $main hardware]
}

set tierstest_common {
    -cleanup {
        catch {t destroy}
        tierstest_unstub_tacky
        file delete -force $cfg
    }
}

# A store encrypted under a passphrase and the device key K1 (the call
# keyring's slots), populated, then split with the passphrase and K2.
proc tierstest_split_store {cfg data cache} {
    tierstest_stub_tacky
    tierstest_create $cfg $data $cache
    t storage encrypt -passphrase pw
    t storage set_device_key -key $::tierstest_k1
    tierstest_populate ::t $data
    t storage split -passphrase pw -mainKey $::tierstest_k2
}

# -- split ---------------------------------------------------------------------

test storage-tiers-split-writes-the-main-keyring-and-rekeys-every-account-store \
    {split writes data.keys with the slots the secrets allow and re-encrypts every per-account store under a new key; accounts.db keeps its own} \
    -setup {
        tierstest_stub_tacky
        lassign [tierstest_newdirs] cfg data cache
        tierstest_create $cfg $data $cache
        t storage encrypt -passphrase pw
        t storage set_device_key -key $tierstest_k1
        tierstest_populate ::t $data
    } {*}$tierstest_common -body {
        set results {}
        set dek [t storage callkey]
        lappend results before=[dict get [t storage info] split] \
            [expr {[t storage rawkey] eq $dek}]
        set ::tierstest_events {}
        t storage split -passphrase pw -mainKey $tierstest_k2
        set dekMain [t storage rawkey]
        set main [::tacky::core::keyring::info [file join $cfg data.keys]]
        set call [::tacky::core::keyring::info [file join $cfg accounts.db.keys]]
        lappend results main-slots=[dict get $main slots] call-slots=[dict get $call slots]
        lappend results keys=[expr {$dekMain ne $dek}] [string length $dekMain] \
            callkey-kept=[expr {[t storage callkey] eq $dek}]
        set aps [file join $data foo@example.com.aps]
        lappend results aps-under-main=[tierstest_opens $aps $dekMain] \
            aps-under-call=[tierstest_opens $aps $dek] \
            accounts-under-call=[tierstest_opens [file join $cfg accounts.db] $dek]
        lappend results row=[tierstest_row $data $dekMain]
        # bar had no store, and the split made none.
        lappend results bar=[file exists [file join $data bar@example.com.aps]]
        lappend results stage=[file exists [file join $cfg .storage-migrate]]
        set info [t storage info]
        lappend results [dict get $info status] split=[dict get $info split] \
            tier=[dict get $info tier] mainSlots=[dict get $info mainSlots] \
            slots=[dict get $info slots]
        lappend results events=$::tierstest_events
        set results
    } -result [list before=0 1 main-slots=passphrase\ device call-slots=passphrase\ device \
        keys=1 32 callkey-kept=1 aps-under-main=opens aps-under-call=wrong \
        accounts-under-call=opens row=hello bar=0 stage=0 unlocked split=1 tier=main \
        {mainSlots=passphrase device} {slots=passphrase device} {events=<Split>}]

test storage-tiers-split-checks-the-call-secrets-before-writing-anything \
    {split checks each call-tier secret against the call keyring first: a wrong PIN writes nothing, and the refusals say why} \
    -setup {
        tierstest_stub_tacky
        lassign [tierstest_newdirs] cfg data cache
        tierstest_create $cfg $data $cache
        t storage encrypt -pin 1234
        tierstest_populate ::t $data
    } {*}$tierstest_common -body {
        set results {}
        set dek [t storage callkey]
        lappend results [catch {t storage split -pin 9999 -mainKey $tierstest_k2} err] $err
        lappend results [catch {t storage split -passphrase pw -mainKey $tierstest_k2} err] $err
        lappend results [catch {t storage split} err] $err
        lappend results [catch {t storage split -deviceKey $tierstest_k1 -mainDeviceKey $tierstest_k2} err] $err
        lappend results [catch {t storage split -mainKey short} err] $err
        t storage set_device_key -key $tierstest_k1
        lappend results [catch {t storage split -pin 1234 -mainKey $tierstest_k1} err] $err
        lappend results [catch {t storage split -pin 1234 -mainKey $tierstest_k2} err] $err
        lappend results keys=[file exists [file join $cfg data.keys]] \
            stage=[file exists [file join $cfg .storage-migrate]] \
            aps=[tierstest_opens [file join $data foo@example.com.aps] $dek] \
            [t storage status] [dict get [t storage info] split]
        # The right PIN splits, and a second split is refused.
        t storage split -pin 1234 -mainKey $tierstest_k2 -mainDeviceKey $tierstest_k2
        lappend results split=[dict get [t storage info] split] \
            mainSlots=[dict get [t storage info] mainSlots]
        lappend results [catch {t storage split -pin 1234 -mainKey $tierstest_k2} err] $err
        set results
    } -result [list 1 {incorrect pin} 1 {storage has no passphrase slot} \
        1 {split needs at least one of -passphrase, -pin or -mainKey} \
        1 {split needs at least one of -passphrase, -pin or -mainKey} \
        1 {mainKey must be exactly 32 bytes} \
        1 {mainKey must not be the key that opens the call tier} \
        1 {a split needs -mainDeviceKey for the main PIN slot} \
        keys=0 stage=0 aps=opens unlocked 0 split=1 {mainSlots=pin device} \
        1 {storage is already split}]

test storage-tiers-split-refused-unless-unlocked-and-persistent \
    {split needs a persistent store that is unlocked: plaintext, locked and transient ones are refused} \
    -setup {
        tierstest_stub_tacky
        lassign [tierstest_newdirs] cfg data cache
        tierstest_create $cfg $data $cache
        tacky_type create ::tt -media-backend remote
    } -cleanup {
        catch {t destroy}
        catch {tt destroy}
        tierstest_unstub_tacky
        file delete -force $cfg
    } -body {
        set results {}
        lappend results [catch {t storage split -mainKey $tierstest_k2} err] $err
        t storage encrypt -passphrase pw
        t storage lock
        lappend results [catch {t storage split -mainKey $tierstest_k2} err] $err
        lappend results [catch {tt storage split -mainKey $tierstest_k2} err] $err
        lappend results [dict get [tt storage info] split]
        set results
    } -result [list 1 {storage is not unlocked} 1 {storage is not unlocked} \
        1 {local storage encryption requires persistent storage} 0]

# -- the call state ------------------------------------------------------------

test storage-tiers-a-split-store-opened-by-the-call-key-is-in-call \
    {a relaunched split store is locked; the call tier's key alone lands it in call, where accounts.db is open and the per-account key is not} \
    -setup {
        lassign [tierstest_newdirs] cfg data cache
        tierstest_split_store $cfg $data $cache
        set dekMain [t storage rawkey]
        set dek [t storage callkey]
        t destroy
        tierstest_stub_tacky
        tierstest_create $cfg $data $cache
    } {*}$tierstest_common -body {
        set results {}
        set info [t storage info]
        lappend results [t storage status] tier=[dict get $info tier] split=[dict get $info split]
        t storage unlock -key $tierstest_k1
        set info [t storage info]
        lappend results [t storage status] [t storage state] readable=[t storage Readable] \
            tier=[dict get $info tier] split=[dict get $info split] \
            mainSlots=[dict get $info mainSlots] slots=[dict get $info slots]
        lappend results rawkey=[string length [t storage rawkey]] \
            callkey=[expr {[t storage callkey] eq $dek}] \
            store=[expr {[t storage store] ne ""}]
        lappend results accounts=[lsort [t account list]]
        lappend results events=$::tierstest_events
        # The per-account store is not opened for anyone in call.
        lappend results [catch {t storage OpenAccountStore foo@example.com} err] $err
        lappend results [catch {t storage export -path [file join $cfg x.aimbak] -passphrase p} err] $err
        lappend results again=[catch {t storage unlock -key $tierstest_k1} err] $err
        set results
    } -result [list locked tier=none split=1 call call readable=1 tier=call split=1 \
        {mainSlots=passphrase device} {slots=passphrase device} rawkey=0 callkey=1 store=1 \
        {accounts=bar@example.com foo@example.com} {events={<Unlocked> -tier call}} \
        1 {storage is in call state; a main-tier secret is required} \
        1 {storage is in call state; a main-tier secret is required} \
        again=1 {storage is in call state; a main-tier secret is required}]

test storage-tiers-the-main-key-opens-the-main-tier-from-call \
    {from call, K2 alone opens the main tier: unlocked, <Unlocked> -tier main, and rawkey is the key the per-account stores are under} \
    -setup {
        lassign [tierstest_newdirs] cfg data cache
        tierstest_split_store $cfg $data $cache
        set dekMain [t storage rawkey]
        t destroy
        tierstest_stub_tacky
        tierstest_create $cfg $data $cache
        t storage unlock -key $tierstest_k1
        set ::tierstest_events {}
    } {*}$tierstest_common -body {
        set results {}
        t storage unlock -mainKey $tierstest_k2
        lappend results [t storage status] tier=[dict get [t storage info] tier] \
            rawkey=[expr {[t storage rawkey] eq $dekMain}] row=[tierstest_row $data [t storage rawkey]]
        lappend results events=$::tierstest_events
        lappend results [catch {t storage unlock -mainKey $tierstest_k2} err] $err
        set results
    } -result [list unlocked tier=main rawkey=1 row=hello {events={<Unlocked> -tier main}} \
        1 {storage is not locked}]

test storage-tiers-pin-with-both-device-keys-opens-both-tiers-at-once \
    {from locked, the PIN with K1 and K2 opens both tiers in one request, with one <Unlocked> -tier main} \
    -setup {
        tierstest_stub_tacky
        lassign [tierstest_newdirs] cfg data cache
        tierstest_create $cfg $data $cache
        t storage encrypt -pin 1234
        tierstest_populate ::t $data
        t storage split -pin 1234 -mainKey $tierstest_k2 -mainDeviceKey $tierstest_k2
        t storage set_pin -pin 1234 -deviceKey $tierstest_k1 -mainDeviceKey $tierstest_k2
        t storage set_device_key -key $tierstest_k1 -mainKey $tierstest_k2
        t storage lock
        set ::tierstest_events {}
    } {*}$tierstest_common -body {
        set results {}
        set info [t storage info]
        lappend results hardware=[dict get $info hardware] mainHardware=[dict get $info mainHardware]
        t storage unlock -pin 1234 -deviceKey $tierstest_k1 -mainDeviceKey $tierstest_k2
        lappend results [t storage status] row=[tierstest_row $data [t storage rawkey]]
        lappend results events=$::tierstest_events
        set results
    } -result [list hardware=pin mainHardware=pin unlocked row=hello \
        {events={<Unlocked> -tier main}}]

# A PIN that reads as a number (a leading zero) is its digits: until 1.3.0
# an unlock took it through expr's ?: and tried data.keys with 12345 for
# 012345, so a main slot set_pin wrote never opened.
proc tierstest_split_pin {cfg data cache pin} {
    tierstest_stub_tacky
    tierstest_create $cfg $data $cache
    t storage encrypt -pin $pin
    tierstest_populate ::t $data
    t storage split -pin $pin -mainKey $::tierstest_k2 -mainDeviceKey $::tierstest_k2
    t storage set_pin -pin $pin -deviceKey $::tierstest_k1 -mainDeviceKey $::tierstest_k2
    t storage set_device_key -key $::tierstest_k1 -mainKey $::tierstest_k2
    t storage lock
}

test storage-tiers-pin-with-a-leading-zero-opens-both-tiers \
    {from locked, a PIN with a leading zero with K1 and K2 opens both tiers, the main one too} \
    -setup {
        lassign [tierstest_newdirs] cfg data cache
        tierstest_split_pin $cfg $data $cache 012345
    } {*}$tierstest_common -body {
        t storage unlock -pin 012345 -deviceKey $tierstest_k1 -mainDeviceKey $tierstest_k2
        list [t storage status] row=[tierstest_row $data [t storage rawkey]]
    } -result {unlocked row=hello}

test storage-tiers-main-pin-slot-under-the-number-form-is-rewritten-to-the-digits \
    {data.keys' PIN slot an older version wrote under the PIN's number form (12345 for 012345) opens to the PIN typed and is rewritten under it} \
    -setup {
        lassign [tierstest_newdirs] cfg data cache
        tierstest_split_pin $cfg $data $cache 012345
        set mainKeys [file join $cfg data.keys]
        set dek [dict get [::tacky::core::keyring::unwrap $mainKeys \
            [dict create kind pin_device secret 012345 device $tierstest_k2]] dek]
        ::tacky::core::keyring::set_slot $mainKeys \
            [dict create kind pin_device secret 12345 device $tierstest_k2] $dek
    } {*}$tierstest_common -body {
        t storage unlock -pin 012345 -deviceKey $tierstest_k1 -mainDeviceKey $tierstest_k2
        list [t storage status] row=[tierstest_row $data [t storage rawkey]] \
            [catch {::tacky::core::keyring::unwrap $mainKeys [dict create kind pin_device secret 012345 device $tierstest_k2]}] \
            [catch {::tacky::core::keyring::unwrap $mainKeys [dict create kind pin_device secret 12345 device $tierstest_k2]}]
    } -result {unlocked row=hello 0 1}

# The fallback to the old number form is for a typed text the call
# keyring takes: from call, a mere alias of the secret (0123456 or +123456
# for 123456, 0x7b for 123) is refused, data.keys is not resealed under
# it, and the real secret still opens both tiers (the review of
# 2026-12-02, H1).
test storage-tiers-a-pin-that-only-reads-as-the-pin-is-refused-from-call \
    {from call, 0123456 or +123456 for a PIN 123456 is refused and does not reseal data.keys; 123456 still opens both tiers} \
    -setup {
        lassign [tierstest_newdirs] cfg data cache
        tierstest_split_pin $cfg $data $cache 123456
        t storage unlock -key $tierstest_k1
    } {*}$tierstest_common -body {
        set r [list [t storage status]]
        foreach alias {0123456 +123456} {
            lappend r [catch {t storage unlock -pin $alias -deviceKey $tierstest_k1 \
                -mainDeviceKey $tierstest_k2} err] $err [t storage status]
        }
        t storage lock
        t storage unlock -pin 123456 -deviceKey $tierstest_k1 -mainDeviceKey $tierstest_k2
        lappend r [t storage status] row=[tierstest_row $data [t storage rawkey]]
    } -result {call 1 {incorrect pin} call 1 {incorrect pin} call unlocked row=hello}

test storage-tiers-a-passphrase-that-only-reads-as-the-passphrase-is-refused-from-call \
    {from call, 0x7b or 0123 for a passphrase 123 is refused and does not reseal data.keys; 123 still opens both tiers} \
    -setup {
        lassign [tierstest_newdirs] cfg data cache
        tierstest_stub_tacky
        tierstest_create $cfg $data $cache
        t storage encrypt -passphrase 123
        tierstest_populate ::t $data
        t storage split -passphrase 123 -mainKey $tierstest_k2
        t storage set_device_key -key $tierstest_k1 -mainKey $tierstest_k2
        t storage lock
        t storage unlock -key $tierstest_k1
    } {*}$tierstest_common -body {
        set r [list [t storage status]]
        foreach alias {0x7b 0123} {
            lappend r [catch {t storage unlock -passphrase $alias} err] $err [t storage status]
        }
        t storage lock
        t storage unlock -passphrase 123
        lappend r [t storage status] row=[tierstest_row $data [t storage rawkey]]
    } -result {call 1 {incorrect passphrase} call 1 {incorrect passphrase} call unlocked row=hello}

test storage-tiers-main-pin-slot-under-the-number-form-migrates-from-call \
    {from call, data.keys' PIN slot an older version wrote under the number form (12345 for 012345) opens to the PIN typed and is rewritten under it} \
    -setup {
        lassign [tierstest_newdirs] cfg data cache
        tierstest_split_pin $cfg $data $cache 012345
        set mainKeys [file join $cfg data.keys]
        set dek [dict get [::tacky::core::keyring::unwrap $mainKeys \
            [dict create kind pin_device secret 012345 device $tierstest_k2]] dek]
        ::tacky::core::keyring::set_slot $mainKeys \
            [dict create kind pin_device secret 12345 device $tierstest_k2] $dek
        t storage unlock -key $tierstest_k1
    } {*}$tierstest_common -body {
        set r [list [t storage status]]
        t storage unlock -pin 012345 -deviceKey $tierstest_k1 -mainDeviceKey $tierstest_k2
        lappend r [t storage status] row=[tierstest_row $data [t storage rawkey]] \
            [catch {::tacky::core::keyring::unwrap $mainKeys [dict create kind pin_device secret 012345 device $tierstest_k2]}] \
            [catch {::tacky::core::keyring::unwrap $mainKeys [dict create kind pin_device secret 12345 device $tierstest_k2]}]
    } -result {call unlocked row=hello 0 1}

# A split store's main PIN slot is bound to K2: set_pin without
# -mainDeviceKey (a "change PIN" screen of a host not holding K2 then) is
# refused before either keyring is written, and the bound slot stays, so a
# copy of data.keys never opens to the six digits alone (the audit of
# 2026-10-26 #11).
test storage-tiers-verify-checks-a-secret-and-changes-nothing \
    {storage verify on a split store takes the passphrase, the PIN with K1 and the main tier's key K2, refuses wrong ones in unlock's words and K1, which opens no messages; the keyrings, the state and what is open stay (issue #129)} \
    -setup {
        tierstest_stub_tacky
        lassign [tierstest_newdirs] cfg data cache
        tierstest_create $cfg $data $cache
        t storage encrypt -passphrase pw
        t storage set_pin -pin 0123 -deviceKey $tierstest_k1
        t storage set_device_key -key $tierstest_k1
        t storage split -passphrase pw -pin 0123 -deviceKey $tierstest_k1 -mainKey $tierstest_k2 -mainDeviceKey $tierstest_k2
        set ::tierstest_events {}
    } {*}$tierstest_common -body {
        set files [lmap f {accounts.db.keys data.keys} { ::tcltest::viewFile [file join $cfg $f] }]
        set out {}
        foreach secret [list {-passphrase pw} {-passphrase no} [list -pin 0123 -deviceKey $tierstest_k1] \
                [list -pin 9999 -deviceKey $tierstest_k1] [list -key $tierstest_k2] [list -key $tierstest_k1]] {
            lappend out [catch {t storage verify {*}$secret} err] $err
        }
        lappend out [t storage status] $::tierstest_events \
            [expr {[lmap f {accounts.db.keys data.keys} { ::tcltest::viewFile [file join $cfg $f] }] eq $files}]
        t storage lock
        t storage unlock -key $tierstest_k1
        lappend out [t storage status] [catch {t storage verify -passphrase pw} err] $err
    } -result {0 {} 1 {incorrect passphrase} 0 {} 1 {incorrect pin} 0 {} 1 {incorrect key} unlocked {} 1 call 1 {storage is not unlocked}}

test storage-tiers-set-pin-without-the-main-device-key-is-refused-on-a-split-store \
    {set_pin -pin N -deviceKey K1 on a split store is refused, writes neither keyring, and data.keys' PIN slot still needs K2} \
    -setup {
        tierstest_stub_tacky
        lassign [tierstest_newdirs] cfg data cache
        tierstest_create $cfg $data $cache
        t storage encrypt -pin 1234
        tierstest_populate ::t $data
        t storage set_pin -pin 1234 -deviceKey $tierstest_k1
        t storage split -pin 1234 -deviceKey $tierstest_k1 -mainKey $tierstest_k2 \
            -mainDeviceKey $tierstest_k2
    } {*}$tierstest_common -body {
        set callKeys [file join $cfg accounts.db.keys]
        set mainKeys [file join $cfg data.keys]
        set before [list [file mtime $callKeys] [file size $callKeys] [file size $mainKeys]]
        set r [catch {t storage set_pin -pin 999999 -deviceKey $tierstest_k1} err]
        list $r $err \
            [expr {[list [file mtime $callKeys] [file size $callKeys] [file size $mainKeys]] eq $before}] \
            [catch {::tacky::core::keyring::unwrap $mainKeys [dict create kind pin secret 1234]}] \
            [catch {::tacky::core::keyring::unwrap $mainKeys [dict create kind pin secret 999999]}] \
            [expr {[dict get [::tacky::core::keyring::unwrap $mainKeys \
                [dict create kind pin_device secret 1234 device $tierstest_k2]] dek] ne ""}]
    } -result {1 {a split store needs -mainDeviceKey for its main PIN slot} 1 1 1 1}

test storage-tiers-an-unbound-main-pin-slot-is-rebound-at-unlock \
    {a main PIN slot an older version wrote without the main device key (set_pin or split -pin before 2026-10-26 #11) opens data.keys by six digits alone; an unlock carrying the PIN and K2 rewrites it bound, logged (the audit of 2026-10-27 N8)} \
    -setup {
        tierstest_stub_tacky
        lassign [tierstest_newdirs] cfg data cache
        tierstest_create $cfg $data $cache
        t storage encrypt -pin 1234
        tierstest_populate ::t $data
        t storage set_pin -pin 1234 -deviceKey $tierstest_k1
        t storage split -pin 1234 -deviceKey $tierstest_k1 -mainKey $tierstest_k2 \
            -mainDeviceKey $tierstest_k2
    } {*}$tierstest_common -body {
        set mainKeys [file join $cfg data.keys]
        # As 1.0.4..1.1.3 wrote it: the PIN slot unbound, replacing the bound one.
        ::tacky::core::keyring::set_slot $mainKeys [dict create kind pin secret 1234] [t storage rawkey]
        set unbound [expr {![catch {::tacky::core::keyring::unwrap $mainKeys [dict create kind pin secret 1234]}]}]
        t storage lock
        t storage unlock -pin 1234 -deviceKey $tierstest_k1 -mainDeviceKey $tierstest_k2
        list $unbound [t storage state] \
            [catch {::tacky::core::keyring::unwrap $mainKeys [dict create kind pin secret 1234]}] \
            [expr {[dict get [::tacky::core::keyring::unwrap $mainKeys \
                [dict create kind pin_device secret 1234 device $tierstest_k2]] dek] ne ""}]
    } -result {1 unlocked 1 1}

test storage-tiers-a-wrong-main-secret-leaves-the-store-in-call \
    {a wrong main-tier secret fails the unlock in the usual words with the call tier open; from call, a request without one is refused} \
    -setup {
        tierstest_stub_tacky
        lassign [tierstest_newdirs] cfg data cache
        tierstest_create $cfg $data $cache
        t storage encrypt -pin 1234
        tierstest_populate ::t $data
        t storage set_pin -pin 1234 -deviceKey $tierstest_k1
        t storage split -pin 1234 -deviceKey $tierstest_k1 -mainKey $tierstest_k2 \
            -mainDeviceKey $tierstest_k2
        t storage lock
        set ::tierstest_events {}
    } {*}$tierstest_common -body {
        set results {}
        lappend results [catch {t storage unlock -pin 1234 -deviceKey $tierstest_k1 \
            -mainDeviceKey $tierstest_wrong} err] $err
        lappend results [t storage status] events=$::tierstest_events
        lappend results [catch {t storage unlock -mainKey $tierstest_wrong} err] $err [t storage status]
        lappend results [catch {t storage unlock} err] $err [t storage status]
        lappend results [catch {t storage unlock -pin 1234} err] $err [t storage status]
        t storage unlock -mainKey $tierstest_k2
        lappend results [t storage status]
        set results
    } -result [list 1 {incorrect pin} call {events={<Unlocked> -tier call}} \
        1 {incorrect key} call \
        1 {storage is in call state; a main-tier secret is required} call \
        1 {storage is in call state; a main-tier secret is required} call unlocked]

test storage-tiers-the-passphrase-alone-opens-both-tiers \
    {the passphrase, being in both keyrings, opens both tiers in one request, and no re-keying is reported for the per-account stores} \
    -setup {
        lassign [tierstest_newdirs] cfg data cache
        tierstest_split_store $cfg $data $cache
        t storage lock
        set ::tierstest_events {}
    } {*}$tierstest_common -body {
        set results {}
        lappend results [catch {t storage unlock -passphrase pw} err] $err
        lappend results [t storage status] row=[tierstest_row $data [t storage rawkey]] \
            events=$::tierstest_events
        set results
    } -result [list 0 {} unlocked row=hello {events={<Unlocked> -tier main}}]

test storage-tiers-lock-from-call-drops-both-keys \
    {lock from call is refused nothing: both keys go, the store reads as locked and <Locked> says manual} \
    -setup {
        lassign [tierstest_newdirs] cfg data cache
        tierstest_split_store $cfg $data $cache
        t storage lock
        t storage unlock -key $tierstest_k1
        set ::tierstest_events {}
    } {*}$tierstest_common -body {
        set results {}
        t storage lock
        lappend results [t storage status] callkey=[string length [t storage callkey]] \
            rawkey=[string length [t storage rawkey]] store=[t storage store] \
            lockedBy=[dict get [t storage info] lockedBy] events=$::tierstest_events
        lappend results [catch {t storage lock} err] $err
        set results
    } -result [list locked callkey=0 rawkey=0 store= lockedBy=manual \
        {events={<Locked> -reason manual}} 1 {storage is already locked}]

# -- the slots over two keyrings -------------------------------------------------

test storage-tiers-missing-main-slots-are-added-by-a-later-unlock \
    {an unlock that opens the main tier adds the passphrase and the K2-bound PIN slots data.keys lacks, and the slots added open it} \
    -setup {
        tierstest_stub_tacky
        lassign [tierstest_newdirs] cfg data cache
        tierstest_create $cfg $data $cache
        t storage encrypt -passphrase pw
        t storage set_pin -pin 1234 -deviceKey $tierstest_k1
        tierstest_populate ::t $data
        t storage split -mainKey $tierstest_k2
        t storage lock
    } {*}$tierstest_common -body {
        set results {}
        lappend results [dict get [t storage info] mainSlots]
        t storage unlock -passphrase pw -mainKey $tierstest_k2
        lappend results [t storage status] [dict get [t storage info] mainSlots]
        t storage lock
        t storage unlock -pin 1234 -deviceKey $tierstest_k1 -mainDeviceKey $tierstest_k2 \
            -mainKey $tierstest_k2
        set info [t storage info]
        lappend results [t storage status] [dict get $info mainSlots] [dict get $info mainHardware]
        # Each slot added opens the main tier on its own now.
        t storage lock
        t storage unlock -pin 1234 -deviceKey $tierstest_k1 -mainDeviceKey $tierstest_k2
        lappend results pin=[t storage status]
        t storage lock
        t storage unlock -passphrase pw
        lappend results passphrase=[t storage status] row=[tierstest_row $data [t storage rawkey]]
        set results
    } -result [list device unlocked {passphrase device} unlocked {passphrase pin device} pin \
        pin=unlocked passphrase=unlocked row=hello]

# A passphrase or PIN the person typed is checked from `call` too, even
# when K2 beside it is what opens the main tier (review of 2026-10-20: a
# wrong one used to open the store and count as right); a wrong one is
# refused in the usual words, the store stays in `call` and nothing is
# added to data.keys.
test storage-tiers-a-secret-the-call-keyring-refuses-is-never-added \
    {from call, a passphrase the call keyring does not take is refused though K2 is beside it, and is not added to data.keys} \
    -setup {
        lassign [tierstest_newdirs] cfg data cache
        tierstest_stub_tacky
        tierstest_create $cfg $data $cache
        t storage encrypt -passphrase pw
        t storage set_device_key -key $tierstest_k1
        tierstest_populate ::t $data
        t storage split -mainKey $tierstest_k2
        t storage lock
        t storage unlock -key $tierstest_k1
    } {*}$tierstest_common -body {
        set results {}
        lappend results [catch {t storage unlock -passphrase typo -mainKey $tierstest_k2} err] $err
        lappend results [t storage status] [dict get [t storage info] mainSlots]
        t storage unlock -passphrase pw -mainKey $tierstest_k2
        lappend results [t storage status] [dict get [t storage info] mainSlots]
        set results
    } -result [list 1 {incorrect passphrase} call device unlocked {passphrase device}]

# The iPhone's shape: a store split by Face ID (K2 alone) has no main PIN
# slot, so from `call` the PIN cannot be the main secret and K2 opens the
# main tier; the PIN typed beside it is still checked against the call
# keyring (bound to K1), a wrong one is "incorrect pin" with the store in
# `call` and no slot written, and the right one opens and adds the main
# PIN slot from `call` itself.
test storage-tiers-a-wrong-pin-from-call-is-refused-though-k2-would-open \
    {from call, a wrong PIN beside K2 is refused when data.keys has no PIN slot, and the right one opens and heals it} \
    -setup {
        lassign [tierstest_newdirs] cfg data cache
        tierstest_stub_tacky
        tierstest_create $cfg $data $cache
        t storage encrypt -pin 123456
        t storage set_pin -pin 123456 -deviceKey $tierstest_k1
        t storage set_device_key -key $tierstest_k1
        tierstest_populate ::t $data
        t storage split -mainKey $tierstest_k2
        t storage lock
        t storage unlock -key $tierstest_k1
    } {*}$tierstest_common -body {
        set results {}
        lappend results [catch {t storage unlock -pin 999999 -deviceKey $tierstest_k1 \
            -mainDeviceKey $tierstest_k2 -mainKey $tierstest_k2} err] $err
        lappend results [t storage status] [dict get [t storage info] mainSlots]
        t storage unlock -pin 123456 -deviceKey $tierstest_k1 \
            -mainDeviceKey $tierstest_k2 -mainKey $tierstest_k2
        set info [t storage info]
        lappend results [t storage status] [dict get $info mainSlots] [dict get $info mainHardware]
        set results
    } -result [list 1 {incorrect pin} call device unlocked {pin device} pin]

# K1 is never written into data.keys (review of 2026-10-20): not by an
# unlock that heals a missing slot, as -mainKey or as the -mainDeviceKey a
# PIN slot is bound to, nor by set_pin or split. Here a store split with
# its passphrase alone (a desktop's or a phone's recovery phrase) is
# unlocked by a host sending K1 in K2's places: the passphrase opens it,
# K1 is not added, and K1 then still opens the call tier only.
test storage-tiers-the-call-key-is-never-written-into-the-main-keyring \
    {K1 as mainKey or mainDeviceKey is not added by an unlock and is refused by set_pin and split; unlock -key K1 -mainKey K1 stays in call} \
    -setup {
        lassign [tierstest_newdirs] cfg data cache
        tierstest_stub_tacky
        tierstest_create $cfg $data $cache
        t storage encrypt -passphrase pw
        t storage set_pin -pin 123456 -deviceKey $tierstest_k1
        t storage set_device_key -key $tierstest_k1
        tierstest_populate ::t $data
    } {*}$tierstest_common -body {
        set results {}
        lappend results [catch {t storage split -passphrase pw -mainKey $tierstest_k1} err] $err
        lappend results [catch {t storage split -passphrase pw -pin 123456 \
            -deviceKey $tierstest_k1 -mainDeviceKey $tierstest_k1} err] $err
        t storage split -passphrase pw
        t storage lock
        t storage unlock -passphrase pw -mainKey $tierstest_k1
        lappend results [t storage status] [dict get [t storage info] mainSlots]
        t storage lock
        t storage unlock -pin 123456 -deviceKey $tierstest_k1 -mainDeviceKey $tierstest_k1
        lappend results [t storage status] [dict get [t storage info] mainSlots]
        t storage unlock -passphrase pw -mainKey $tierstest_k1
        lappend results [t storage status] [dict get [t storage info] mainSlots]
        lappend results [catch {t storage set_pin -pin 123456 -deviceKey $tierstest_k1 \
            -mainDeviceKey $tierstest_k1} err] $err
        lappend results [catch {t storage set_device_key -key $tierstest_k2 \
            -mainKey $tierstest_k1} err] $err
        lappend results [dict get [t storage info] mainSlots]
        # With K2 in the device slot, a PIN unlock whose -mainDeviceKey is K1
        # opens the main tier by K2 and does not bind the PIN slot to K1.
        t storage set_device_key -key $tierstest_k1 -mainKey $tierstest_k2
        t storage lock
        t storage unlock -pin 123456 -deviceKey $tierstest_k1 -mainDeviceKey $tierstest_k1 \
            -mainKey $tierstest_k2
        lappend results [t storage status] [dict get [t storage info] mainSlots]
        t storage lock
        lappend results [catch {t storage unlock -key $tierstest_k1 -mainKey $tierstest_k1} err] $err
        lappend results [t storage status]
        set results
    } -result [list \
        1 {mainKey must not be the key that opens the call tier} \
        1 {mainDeviceKey must not be the key that opens the call tier} \
        unlocked passphrase call passphrase unlocked passphrase \
        1 {mainDeviceKey must not be the key that opens the call tier} \
        1 {mainKey must not be the key that opens the call tier} \
        passphrase unlocked {passphrase device} 1 {incorrect key} call]

test storage-tiers-set-passphrase-fills-the-main-escrow \
    {set_passphrase adds data.keys' passphrase slot with the call keyring's passphrase only, and only on a split store} \
    -setup {
        tierstest_stub_tacky
        lassign [tierstest_newdirs] cfg data cache
        tierstest_create $cfg $data $cache
        t storage encrypt -passphrase pw
        t storage set_device_key -key $tierstest_k1
        tierstest_populate ::t $data
    } {*}$tierstest_common -body {
        set results {}
        lappend results [catch {t storage set_passphrase -passphrase pw} err] $err
        t storage split -mainKey $tierstest_k2
        lappend results [catch {t storage set_passphrase -passphrase nope} err] $err \
            [dict get [t storage info] mainSlots]
        t storage set_passphrase -passphrase pw
        lappend results [dict get [t storage info] mainSlots]
        t storage lock
        lappend results [catch {t storage set_passphrase -passphrase pw} err] $err
        t storage unlock -passphrase pw
        lappend results [t storage status]
        set results
    } -result [list 1 {storage is not split} 1 {incorrect passphrase} device \
        {passphrase device} 1 {storage is not unlocked} unlocked]

test storage-tiers-slot-changes-reach-both-keyrings \
    {set_pin, set_device_key, clear_pin and clear_device_key write both keyrings, each with its own key; a split store's device slot needs K2} \
    -setup {
        tierstest_stub_tacky
        lassign [tierstest_newdirs] cfg data cache
        tierstest_create $cfg $data $cache
        t storage encrypt -passphrase pw
        tierstest_populate ::t $data
        t storage split -passphrase pw
    } {*}$tierstest_common -body {
        set results {}
        set callKeys [file join $cfg accounts.db.keys]
        set mainKeys [file join $cfg data.keys]
        lappend results [catch {t storage set_device_key -key $tierstest_k1} err] $err \
            [catch {t storage set_device_key -key $tierstest_k1 -mainKey $tierstest_k1} err] $err \
            [tierstest_both $cfg]
        t storage set_device_key -key $tierstest_k1 -mainKey $tierstest_k2
        lappend results device=[tierstest_both $cfg]
        t storage set_pin -pin 1234 -deviceKey $tierstest_k1 -mainDeviceKey $tierstest_k2
        lappend results pin=[tierstest_both $cfg]
        t storage clear_pin
        lappend results clear-pin=[tierstest_both $cfg]
        t storage clear_device_key
        lappend results clear-device=[tierstest_both $cfg]
        lappend results [catch {t storage clear_device_key} err] $err
        # Each keyring opens under its own device key: K1 the call keyring's
        # slot, and not data.keys'.
        t storage set_device_key -key $tierstest_k1 -mainKey $tierstest_k2
        lappend results k1-call=[expr {[dict get [::tacky::core::keyring::unwrap $callKeys \
            [dict create kind device device $tierstest_k1]] dek] eq [t storage callkey]}]
        lappend results k1-main=[catch {::tacky::core::keyring::unwrap $mainKeys \
            [dict create kind device device $tierstest_k1]}]
        set results
    } -result [list 1 {a split store needs -mainKey for its main device slot} \
        1 {mainKey must not be the key that opens the call tier} \
        {passphrase {} passphrase {}} \
        {device={passphrase device} {} {passphrase device} {}} \
        {pin={passphrase pin device} pin {passphrase pin device} pin} \
        {clear-pin={passphrase device} {} {passphrase device} {}} \
        {clear-device=passphrase {} passphrase {}} \
        1 {storage has no device slot} k1-call=1 k1-main=1]

test storage-tiers-a-slot-that-is-one-keyrings-last-is-cleared-from-neither \
    {clearing a slot that is the last of one keyring is refused before the other keyring loses it} \
    -setup {
        tierstest_stub_tacky
        lassign [tierstest_newdirs] cfg data cache
        tierstest_create $cfg $data $cache
        t storage encrypt -passphrase pw
        t storage set_device_key -key $tierstest_k1
        tierstest_populate ::t $data
        t storage split -mainKey $tierstest_k2
    } {*}$tierstest_common -body {
        set results {}
        lappend results [catch {t storage clear_device_key} err] \
            [string match "*only way to unlock*" $err]
        set info [t storage info]
        lappend results [dict get $info slots] [dict get $info mainSlots]
        set results
    } -result [list 1 1 {passphrase device} device]

# -- the autolock policy over two keyrings -----------------------------------------

test storage-tiers-autolock-is-vouched-in-both-keyrings \
    {set_autolock writes both keyrings, vouched for with each key; a delay edited in one file reads as unvouched and the shorter one is in effect} \
    -setup {
        tierstest_stub_tacky
        lassign [tierstest_newdirs] cfg data cache
        tierstest_create $cfg $data $cache
        t storage encrypt -pin 1234
        tierstest_populate ::t $data
        t storage split -pin 1234 -mainKey $tierstest_k2 -mainDeviceKey $tierstest_k2
    } {*}$tierstest_common -body {
        set results {}
        set callKeys [file join $cfg accounts.db.keys]
        set mainKeys [file join $cfg data.keys]
        set info [t storage info]
        # The split copied the call keyring's delay in effect (900 s, the
        # default with a pin slot) to data.keys.
        lappend results split=[dict get $info autolock] [dict get $info autolockVerified] \
            [dict get [::tacky::core::keyring::info $mainKeys] autolock]
        t storage set_autolock -seconds 60
        set info [t storage info]
        lappend results set=[dict get $info autolock] [dict get $info autolockVerified] \
            [dict get [::tacky::core::keyring::info $callKeys] autolock] \
            [dict get [::tacky::core::keyring::info $mainKeys] autolock]
        t storage lock
        t storage unlock -pin 1234 -mainKey $tierstest_k2
        set info [t storage info]
        lappend results relocked=[dict get $info autolock] [dict get $info autolockVerified]
        # Raised by hand in data.keys alone, without its key: the files
        # disagree and the shorter delay is the one in effect.
        ::tacky::core::keyring::set_autolock $mainKeys 3600
        set info [t storage info]
        lappend results edited=[dict get $info autolock] [dict get $info autolockVerified]
        t storage lock
        t storage unlock -pin 1234 -mainKey $tierstest_k2
        set info [t storage info]
        lappend results unwrapped=[dict get $info autolock] [dict get $info autolockVerified]
        # Set with both keys again, it is vouched for again.
        t storage set_autolock -seconds 60
        set info [t storage info]
        lappend results reset=[dict get $info autolock] [dict get $info autolockVerified]
        set results
    } -result [list split=900 1 900 set=60 1 60 60 relocked=60 1 edited=60 0 \
        unwrapped=60 0 reset=60 1]

test storage-tiers-autolock-set-in-call-is-unvouched-in-the-main-keyring \
    {set_autolock in call vouches for the call keyring's delay only; data.keys' reads as unvouched at its next unwrap} \
    -setup {
        lassign [tierstest_newdirs] cfg data cache
        tierstest_split_store $cfg $data $cache
        t storage lock
        t storage unlock -key $tierstest_k1
    } {*}$tierstest_common -body {
        set results {}
        t storage set_autolock -seconds 120
        set info [t storage info]
        lappend results call=[dict get $info autolock] [dict get $info autolockVerified]
        t storage unlock -mainKey $tierstest_k2
        set info [t storage info]
        lappend results main=[dict get $info autolock] [dict get $info autolockVerified]
        t storage set_autolock -seconds 120
        lappend results again=[dict get [t storage info] autolockVerified]
        set results
    } -result [list call=120 1 main=120 0 again=1]

test storage-tiers-a-pin-slot-change-moves-both-delays \
    {the delay that follows the pin slot until one is chosen moves in both keyrings together, though the split wrote data.keys' as a chosen one} \
    -setup {
        tierstest_stub_tacky
        lassign [tierstest_newdirs] cfg data cache
        tierstest_create $cfg $data $cache
        t storage encrypt -passphrase pw
        tierstest_populate ::t $data
        t storage split -passphrase pw
    } {*}$tierstest_common -body {
        set results {}
        set mainKeys [file join $cfg data.keys]
        lappend results [dict get [t storage info] autolock]
        t storage set_pin -pin 1234 -mainDeviceKey $tierstest_k2
        set info [t storage info]
        lappend results [dict get $info autolock] [dict get $info autolockVerified] \
            [dict get [::tacky::core::keyring::info $mainKeys] autolock]
        t storage clear_pin
        set info [t storage info]
        lappend results [dict get $info autolock] [dict get $info autolockVerified] \
            [dict get [::tacky::core::keyring::info $mainKeys] autolock]
        set results
    } -result [list 0 900 1 900 0 1 0]

# -- a split cut short -----------------------------------------------------------------

test storage-tiers-a-split-cut-short-before-its-manifest-changes-nothing \
    {a stage with no manifest -- a split that died staging -- is deleted at the next start: no data.keys, every store still under the one key, and the split can run again} \
    -setup {
        tierstest_stub_tacky
        lassign [tierstest_newdirs] cfg data cache
        tierstest_create $cfg $data $cache
        t storage encrypt -passphrase pw
        tierstest_populate ::t $data
        set dek [t storage callkey]
        # Staged as a split stages, short of the manifest: data.keys and
        # foo's store under the new key, both in the stage.
        set stage [file join $cfg .storage-migrate]
        file mkdir $stage
        set staged [file join $stage data.keys]
        set dekMain [::tacky::core::keyring::new $staged [dict create kind passphrase secret pw]]
        t storage ExportDb [file join $data foo@example.com.aps] \
            [file join $stage foo@example.com.aps] rekey $dek $dekMain
        t destroy
    } {*}$tierstest_common -body {
        set results {}
        tierstest_create $cfg $data $cache
        lappend results stage=[file exists [file join $cfg .storage-migrate]] \
            keys=[file exists [file join $cfg data.keys]] [t storage status]
        t storage unlock -passphrase pw
        lappend results [t storage status] split=[dict get [t storage info] split] \
            aps=[tierstest_opens [file join $data foo@example.com.aps] $dek] \
            rawkey=[expr {[t storage rawkey] eq $dek}]
        t storage split -passphrase pw
        lappend results split=[dict get [t storage info] split] \
            row=[tierstest_row $data [t storage rawkey]]
        set results
    } -result [list stage=0 keys=0 locked unlocked split=0 aps=opens rawkey=1 split=1 row=hello]

test storage-tiers-a-split-cut-short-after-its-manifest-is-finished-at-the-next-start \
    {a split whose manifest is written but whose swap never ran is finished before anything opens at the next start, and the store is split} \
    -setup {
        tierstest_stub_tacky
        lassign [tierstest_newdirs] cfg data cache
        tierstest_create $cfg $data $cache
        t storage encrypt -passphrase pw
        t storage set_device_key -key $tierstest_k1
        tierstest_populate ::t $data
        set dek [t storage callkey]
        set stage [file join $cfg .storage-migrate]
        file mkdir $stage
        # The whole staging, manifest and all, and then the process dies
        # before the swap.
        set dekMain [dict get [t storage StageSplit $dek $stage \
            [list [dict create kind passphrase secret pw] \
                  [dict create kind device device $tierstest_k2]]] dekMain]
        set liveBefore [list [file exists [file join $cfg data.keys]] \
            [tierstest_opens [file join $data foo@example.com.aps] $dek]]
        t destroy
    } {*}$tierstest_common -body {
        set results [list before=$liveBefore]
        tierstest_create $cfg $data $cache
        lappend results stage=[file exists [file join $cfg .storage-migrate]] \
            keys=[file exists [file join $cfg data.keys]] [t storage status] \
            split=[dict get [t storage info] split]
        lappend results aps=[tierstest_opens [file join $data foo@example.com.aps] $dekMain]
        t storage unlock -key $tierstest_k1
        lappend results [t storage status]
        t storage unlock -mainKey $tierstest_k2
        lappend results [t storage status] row=[tierstest_row $data [t storage rawkey]]
        set results
    } -result [list {before=0 opens} stage=0 keys=1 locked split=1 aps=opens call unlocked row=hello]

# -- decrypt, destroy and the stale files -----------------------------------------------

test storage-tiers-decrypt-of-a-split-store-leaves-plaintext-and-no-keyrings \
    {decrypt reads each tier with its own key: every file is plaintext after, and both keyrings are gone} \
    -setup {
        lassign [tierstest_newdirs] cfg data cache
        tierstest_split_store $cfg $data $cache
    } {*}$tierstest_common -body {
        set results {}
        t storage decrypt
        lappend results [t storage status] split=[dict get [t storage info] split] \
            keys=[file exists [file join $cfg accounts.db.keys]] \
            main-keys=[file exists [file join $cfg data.keys]] \
            row=[tierstest_row $data ""] accounts=[lsort [t account list]]
        t destroy
        tierstest_create $cfg $data $cache
        lappend results relaunch=[t storage status]
        set results
    } -result [list plaintext split=0 keys=0 main-keys=0 row=hello \
        {accounts=bar@example.com foo@example.com} relaunch=plaintext]

test storage-tiers-destroy-takes-the-main-keyring-too \
    {DestroyStore deletes data.keys with everything else, from call as from locked} \
    -setup {
        lassign [tierstest_newdirs] cfg data cache
        tierstest_split_store $cfg $data $cache
        t storage lock
        t storage unlock -key $tierstest_k1
        set ::tierstest_events {}
    } {*}$tierstest_common -body {
        set results {}
        t storage DestroyStore
        lappend results [t storage status] \
            keys=[file exists [file join $cfg accounts.db.keys]] \
            main-keys=[file exists [file join $cfg data.keys]] \
            aps=[file exists [file join $data foo@example.com.aps]] \
            split=[dict get [t storage info] split] events=$::tierstest_events
        set results
    } -result [list plaintext keys=0 main-keys=0 aps=0 split=0 {events=<Destroyed>}]

test storage-tiers-a-stale-main-keyring-beside-a-plaintext-store-goes \
    {data.keys beside an accounts.db that opens with no key -- a decrypt cut short before the keyrings went, its mark down -- is deleted at the start, as the call keyring is; alone and without the mark it is moved aside, never deleted} \
    -setup {
        tierstest_stub_tacky
        lassign [tierstest_newdirs] cfg data cache
        tierstest_create $cfg $data $cache
        t account add -acc foo@example.com
        t destroy
        # One with the call keyring beside it, one without.
        ::tacky::core::keyring::new [file join $cfg data.keys] [dict create kind passphrase secret x]
        ::tacky::core::keyring::new [file join $cfg accounts.db.keys] [dict create kind passphrase secret x]
        close [open [file join $cfg .storage-decrypted] w]
    } {*}$tierstest_common -body {
        set results {}
        tierstest_create $cfg $data $cache
        lappend results [t storage status] keys=[file exists [file join $cfg accounts.db.keys]] \
            main-keys=[file exists [file join $cfg data.keys]]
        t destroy
        ::tacky::core::keyring::new [file join $cfg data.keys] [dict create kind passphrase secret x]
        tierstest_create $cfg $data $cache
        lappend results [t storage status] main-keys=[file exists [file join $cfg data.keys]] \
            orphans=[llength [glob -nocomplain -directory $cfg data.keys.orphan-*]] \
            [t account list]
        set results
    } -result [list plaintext keys=0 main-keys=0 plaintext main-keys=0 orphans=1 foo@example.com]

test storage-tiers-keyrings-beside-a-plaintext-store-without-the-mark-are-moved-aside \
    {both keyrings beside an accounts.db that opens with no key, and no decrypt's mark, are moved aside, never deleted, and the store is plaintext (audit 2026-12-07 L1)} \
    -setup {
        tierstest_stub_tacky
        lassign [tierstest_newdirs] cfg data cache
        tierstest_create $cfg $data $cache
        t account add -acc foo@example.com
        t destroy
        ::tacky::core::keyring::new [file join $cfg data.keys] [dict create kind passphrase secret x]
        ::tacky::core::keyring::new [file join $cfg accounts.db.keys] [dict create kind passphrase secret x]
    } {*}$tierstest_common -body {
        tierstest_create $cfg $data $cache
        list [t storage status] keys=[file exists [file join $cfg accounts.db.keys]] \
            main-keys=[file exists [file join $cfg data.keys]] \
            orphans=[llength [glob -nocomplain -directory $cfg *.keys.orphan-*]] \
            found=[dict get [t storage info] foundPlaintext] [t account list]
    } -result [list plaintext keys=0 main-keys=0 orphans=2 found=1 foo@example.com]

test storage-tiers-a-main-keyring-without-the-call-keyring-is-refused \
    {data.keys beside an encrypted accounts.db with no call keyring is never repaired: unlock says what is missing and changes nothing} \
    -setup {
        lassign [tierstest_newdirs] cfg data cache
        tierstest_split_store $cfg $data $cache
        t destroy
        file delete [file join $cfg accounts.db.keys]
        tierstest_stub_tacky
        tierstest_create $cfg $data $cache
    } {*}$tierstest_common -body {
        list [t storage status] \
            [catch {t storage unlock -passphrase pw} err] $err \
            [file exists [file join $cfg data.keys]] [t storage status]
    } -result [list locked 1 {the main keyring is present but the call keyring is missing} 1 locked]

test storage-tiers-a-store-not-split-ignores-the-main-arguments \
    {on a store that was never split the main-tier arguments are accepted and ignored: K1 opens everything, as before} \
    -setup {
        tierstest_stub_tacky
        lassign [tierstest_newdirs] cfg data cache
        tierstest_create $cfg $data $cache
        t storage encrypt -passphrase pw
        t storage set_device_key -key $tierstest_k1 -mainKey $tierstest_k2
        tierstest_populate ::t $data
        t storage set_pin -pin 1234 -mainDeviceKey $tierstest_k2
        t storage lock
        set ::tierstest_events {}
    } {*}$tierstest_common -body {
        set results {}
        t storage unlock -key $tierstest_k1 -mainKey $tierstest_wrong -mainDeviceKey $tierstest_wrong
        set info [t storage info]
        lappend results [t storage status] split=[dict get $info split] tier=[dict get $info tier] \
            mainSlots=[dict get $info mainSlots] main-keys=[file exists [file join $cfg data.keys]] \
            same=[expr {[t storage rawkey] eq [t storage callkey]}] \
            row=[tierstest_row $data [t storage rawkey]] events=$::tierstest_events
        lappend results [catch {t storage unlock -key $tierstest_k1 -mainKey short} err] $err
        set results
    } -result [list unlocked split=0 tier=main {mainSlots=passphrase pin device} main-keys=0 \
        same=1 row=hello {events={<Unlocked> -tier main}} 1 {storage is not locked}]
