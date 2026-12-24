package require tcltest
namespace import ::tcltest::*
package require tacky::driver
package require tacky::xmpp::client
package require tacky::mockconn

# The sealed backup's Argon2id at the least argon2 derives with (8 KiB, one
# pass) rather than the shipped 64 MiB and three (134 ms a derivation in
# the debug build the suites load, against about 1 ms): what is tested here is the
# format and its refusals, not the cost of a guess. The keyring's slots get
# the same from tests/run.tcl (TACKY_TEST_ARGON2). A file records its
# parameters and import derives with those, so nothing else changes.
set ::tacky_backup::Argon2 {m 8 t 1 p 1}

# The encrypted backup: `storage export` on one install, `storage import` on
# a fresh one, and what each refuses. The file format and its checks are
# backup.tcl's (tested in test_backup_format.tcl); what this suite covers is
# the storage module's part -- when it lets each run, the handle it closes
# and reopens around the swap, the account list arriving whole on the other
# side, and the events.

proc backuptest_newdirs {} {
    set cfg [file tempdir tacky-backup-test]
    set data [file join $cfg data]
    set cache [file join $cfg cache]
    file mkdir $data $cache
    return [list $cfg $data $cache]
}

# tacky_type's `tacky emit` needs a `tacky` command; these tests construct
# tacky_type directly and record what it emits instead.
proc backuptest_stub_tacky {} {
    catch {rename ::tacky {}}
    set ::backuptest_events {}
    proc ::tacky {verb args} {
        if {$verb eq "emit"} { lappend ::backuptest_events $args }
    }
}
proc backuptest_unstub_tacky {} {
    catch {rename ::tacky {}}
}

# An install worth backing up: two accounts, a setting, and one per-account
# store holding a row of ours beside OMEMO rows of both kinds the restore
# treats differently. The per-account file is written the way client.tcl
# would write it -- through a tacky_store at the account's path, plaintext
# while the install is -- rather than by building a client: a real client
# would hand the OMEMO rows to the ratchet library, and these are not
# records it can read.
proc backuptest_populate {t data} {
    $t account add -acc foo@example.com
    $t account add -acc bar@example.com
    set s [tacky_store ::backuptest_src -path [file join $data foo@example.com.aps]]
    try {
        set acc [$s account_id foo@example.com]
        $s commit [list \
            [::tacky::core::storage::op_module_put_text $acc setting x hello] \
            [::tacky::core::storage::op_module_put_text $acc omemo ratchet me] \
            [::tacky::core::storage::op_module_put_text $acc omemo own {device 1}] \
            [::tacky::core::storage::op_module_put_text $acc omemo session/legacy/x@y/1 sess] \
            [::tacky::core::storage::op_module_put_text $acc omemo device/x@y/1 trust]]
    } finally {
        $s destroy
    }
}

# The rows of the restored per-account store, read with the restored
# install's own key.
proc backuptest_rows {t data} {
    set s [tacky_store ::backuptest_dst -path [file join $data foo@example.com.aps] \
        -rawkey [$t storage rawkey]]
    try {
        set acc [$s account_id foo@example.com]
        set out {}
        foreach {module key} {setting x omemo ratchet omemo own omemo session/legacy/x@y/1 \
                              omemo device/x@y/1} {
            lappend out $key=[$s module_get_text $acc $module $key]
        }
        return $out
    } finally {
        $s destroy
    }
}

proc backuptest_events_named {name} {
    lmap e $::backuptest_events {
        if {[lindex $e 1] ne $name} continue
        lrange $e 2 end
    }
}

# -- export, inspect, import: the round trip ---------------------------------

# interop #34 batch 8: a sealed `storage export` right after a plain one on
# a fresh store, the account live, failed once "Error in constructor:
# database is locked": each export opens the account's file beside the live
# connection, whose commit between the open's schema reads and its first
# write broke the open's deferred migration (SQLITE_BUSY_SNAPSHOT). The live
# connection's write is made to land there on every open.
test storage-backup-plain-then-sealed-beside-a-live-writer \
    {a plain export and at once a sealed one, the live account's connection committing in the middle of each export's open of its file, both succeed; the live writer waits for the open} \
    -setup {
        backuptest_stub_tacky
        lassign [backuptest_newdirs] cfg data cache
        tacky_type create ::t -media-backend remote -transient 0 -config-dir $cfg -data-dir $data -cache-dir $cache
        backuptest_populate ::t $data
        sqlite3 ::_live [file join $data foo@example.com.aps]
        ::_live eval {PRAGMA busy_timeout = 100}
        set ::_liveSaid {}
        rename ::tacky::core::storage::FillMessageIds ::tacky::core::storage::FillMessageIds.real
        proc ::tacky::core::storage::FillMessageIds {db} {
            if {[string match *foo@example.com.aps \
                    [$db onecolumn {SELECT file FROM pragma_database_list WHERE name = 'main'}]]} {
                lappend ::_liveSaid [expr {[catch {::_live eval {INSERT OR REPLACE INTO app_state
                    (module, key, value) VALUES ('live', 'tick', randomblob(8))}}] ? "waited" : "committed"}]
            }
            ::tacky::core::storage::FillMessageIds.real $db
        }
    } -cleanup {
        rename ::tacky::core::storage::FillMessageIds {}
        rename ::tacky::core::storage::FillMessageIds.real ::tacky::core::storage::FillMessageIds
        catch {::_live close}
        catch {t destroy}
        backuptest_unstub_tacky
        file delete -force $cfg
    } -body {
        set plain [catch {t storage export -path [file join $cfg me.xml] -format plain} e1]
        set sealed [catch {t storage export -path [file join $cfg me.aimbak] -passphrase "correct horse"} e2]
        list $plain [expr {$plain ? $e1 : "ok"}] $sealed [expr {$sealed ? $e2 : "ok"}] $::_liveSaid
    } -result {0 ok 0 ok {waited waited}}

test storage-backup-carries-the-encrypted-mux-channels-alone \
    {since 1.5.0-beta1: a MUX channel kept as encrypted is so after a restore; one kept as clear is not written, and a document that says one is clear is not taken: it is learnt again from its service; since 1.5.0-beta2 a lobby's mode too, and the domains known as MUX services} \
    -setup {
        backuptest_stub_tacky
        lassign [backuptest_newdirs] cfg data cache
        lassign [backuptest_newdirs] cfg2 data2 cache2
        tacky_type create ::t -media-backend remote -transient 0 -config-dir $cfg -data-dir $data -cache-dir $cache
        backuptest_populate ::t $data
    } -cleanup {
        catch {t destroy}
        catch {t2 destroy}
        backuptest_unstub_tacky
        file delete -force $cfg $cfg2
    } -body {
        set s [tacky_store ::backuptest_src -path [file join $data foo@example.com.aps]]
        set acc [$s account_id foo@example.com]
        foreach {jid mode} {r.sealed@m.example encrypted r.voice@m.example sealed r.open@m.example clear
                lobby@m.example unsupported} {
            $s commit [list [::tacky::core::storage::op_module_put_text $acc mux_mode [list $jid] $mode]]
        }
        foreach {d v} {m.example 1 was.example 0} {
            $s commit [list [::tacky::core::storage::op_module_put_text $acc mux_domain $d $v]]
        }
        $s destroy
        set f [file join $cfg me.xml]
        t storage export -path $f -format plain
        set ch [open $f]; fconfigure $ch -encoding utf-8; set text [read $ch]; close $ch
        set out [list [regexp -all {module='mux_mode'} $text]]
        # A document of someone's making: an encrypted one said to be clear.
        set forged >[binary encode base64 sealed]<
        set n [regexp -all $forged $text]
        set text [string map [list $forged >[binary encode base64 clear]<] $text]
        set ch [open $f w]; fconfigure $ch -encoding utf-8; puts -nonewline $ch $text; close $ch
        tacky_type create ::t2 -media-backend remote -transient 0 -config-dir $cfg2 -data-dir $data2 -cache-dir $cache2
        t2 storage import -path $f -passphrase new
        set s [tacky_store ::backuptest_dst -path [file join $data2 foo@example.com.aps] -rawkey [t2 storage rawkey]]
        set acc [$s account_id foo@example.com]
        foreach jid {r.sealed@m.example r.voice@m.example r.open@m.example} {
            lappend out [$s module_get_text $acc mux_mode [list $jid]]
        }
        lappend out [$s module_get_text $acc mux_mode [list lobby@m.example]] \
            [$s module_get_text $acc mux_domain m.example] [$s module_get_text $acc mux_domain was.example]
        $s destroy
        list $n {*}$out
    } -result {1 3 encrypted {} {} unsupported 1 {}}

test storage-backup-round-trip \
    {a plaintext install exports, the file inspects without its passphrase, and a fresh install imports it encrypted with the same accounts and a new device's OMEMO state} \
    -setup {
        backuptest_stub_tacky
        lassign [backuptest_newdirs] cfg data cache
        lassign [backuptest_newdirs] cfg2 data2 cache2
        tacky_type create ::t -media-backend remote -transient 0 -config-dir $cfg -data-dir $data -cache-dir $cache
        backuptest_populate ::t $data
        set bak [file join $cfg me.aimbak]
    } -cleanup {
        catch {t destroy}
        catch {t2 destroy}
        backuptest_unstub_tacky
        file delete -force $cfg $cfg2
    } -body {
        set results {}
        set r [t storage export -path $bak -passphrase "correct horse"]
        lappend results exported=[lsort [dict get $r accounts]]
        # One entry per account in the document, whether or not it had a
        # store yet (bar never connected), plus the installation's own.
        lappend results entries=[lsort [lmap e [dict get $r entries] {dict get $e name}]]
        lappend results file=[file exists $bak]
        lappend results source-still-plaintext=[t storage status]
        set ev [backuptest_events_named <Exported>]
        lappend results exported-event=[llength $ev] [dict get [lindex $ev 0] -entries]

        set info [t storage inspect_backup -path $bak]
        lappend results inspect=[dict get $info version] [dict get $info entries] \
            [expr {[dict get $info created] > 1700000000}]

        # The other device: a fresh install at its welcome screen.
        tacky_type create ::t2 -media-backend remote -transient 0 -config-dir $cfg2 -data-dir $data2 -cache-dir $cache2
        lappend results fresh=[t2 storage status] [t2 account list]
        set r [t2 storage import -path $bak -passphrase "correct horse" -pin 482913]
        lappend results imported=[lsort [dict get $r accounts]]
        lappend results status=[t2 storage status]
        lappend results slots=[dict get [t2 storage LockInfo] slots]
        lappend results accounts=[lsort [t2 account list]]
        lappend results keyring=[file exists [file join $cfg2 accounts.db.keys]]
        lappend results staging-gone=[expr {![file exists [file join $cfg2 .aimbak-import]]}]
        set ev [backuptest_events_named <Imported>]
        lappend results imported-event=[lsort [dict get [lindex $ev 0] -accounts]]
        lappend results rows=[backuptest_rows ::t2 $data2]

        # A relaunch finds it locked, and either slot opens it.
        t2 destroy
        tacky_type create ::t2 -media-backend remote -transient 0 -config-dir $cfg2 -data-dir $data2 -cache-dir $cache2
        lappend results relaunch=[t2 storage status]
        lappend results wrong-pin=[catch {t2 storage unlock -pin 000000} err] $err
        t2 storage unlock -pin 482913
        lappend results after-pin=[t2 storage status] [lsort [t2 account list]]
        set results
    } -result [list \
        {exported=bar@example.com foo@example.com} \
        {entries=accounts.db bar@example.com.aps foo@example.com.aps} \
        file=1 source-still-plaintext=plaintext exported-event=1 3 \
        inspect=2 2 1 \
        fresh=plaintext {} \
        {imported=bar@example.com foo@example.com} \
        status=unlocked {slots=passphrase pin} \
        {accounts=bar@example.com foo@example.com} \
        keyring=1 staging-gone=1 \
        {imported-event=bar@example.com foo@example.com} \
        {rows=x=hello ratchet= own= session/legacy/x@y/1= device/x@y/1=trust} \
        relaunch=locked wrong-pin=1 {incorrect pin} \
        after-pin=unlocked {bar@example.com foo@example.com}]

# A passphrase that reads as a number is still its text: until 1.3.0
# export took -passphrase through expr's ?: and sealed the backup under the
# number (0123 as 123), which import, taking the text, then refused. Such a
# backup still opens to the text typed.
test storage-backup-passphrase-that-reads-as-a-number \
    {a backup sealed with a passphrase that reads as a number imports with that passphrase, and one an older version sealed under its number form opens to the text too, the restored store keyed to the text} \
    -setup {
        backuptest_stub_tacky
        lassign [backuptest_newdirs] cfg data cache
        lassign [backuptest_newdirs] cfg2 data2 cache2
        lassign [backuptest_newdirs] cfg3 data3 cache3
        tacky_type create ::t -media-backend remote -transient 0 -config-dir $cfg -data-dir $data -cache-dir $cache
        backuptest_populate ::t $data
        set bak [file join $cfg me.aimbak]
        set old [file join $cfg old.aimbak]
    } -cleanup {
        catch {t destroy}
        catch {t2 destroy}
        catch {t3 destroy}
        backuptest_unstub_tacky
        file delete -force $cfg $cfg2 $cfg3
    } -body {
        set results {}
        t storage export -path $bak -passphrase 0123
        t storage export -path $old -passphrase 123
        tacky_type create ::t2 -media-backend remote -transient 0 -config-dir $cfg2 -data-dir $data2 -cache-dir $cache2
        lappend results new=[catch {t2 storage import -path $bak -passphrase 0123} err] [t2 storage status]
        tacky_type create ::t3 -media-backend remote -transient 0 -config-dir $cfg3 -data-dir $data3 -cache-dir $cache3
        lappend results old=[catch {t3 storage import -path $old -passphrase 0123} err] [t3 storage status]
        t3 destroy
        tacky_type create ::t3 -media-backend remote -transient 0 -config-dir $cfg3 -data-dir $data3 -cache-dir $cache3
        lappend results number=[catch {t3 storage unlock -passphrase 123}]
        t3 storage unlock -passphrase 0123
        lappend results text=[t3 storage status] [backuptest_rows ::t3 $data3]
        set results
    } -result [list new=0 unlocked old=0 unlocked number=1 \
        text=unlocked {x=hello ratchet= own= session/legacy/x@y/1= device/x@y/1=trust}]

# -- the plain document: XEP-0227 for anyone, no passphrase ------------------

test storage-backup-plain-document \
    {a plain export is a XEP-0227 document with no passphrase, with or without the passwords, that inspects as such and restores onto a fresh install under a passphrase chosen then} \
    -setup {
        backuptest_stub_tacky
        lassign [backuptest_newdirs] cfg data cache
        lassign [backuptest_newdirs] cfg2 data2 cache2
        tacky_type create ::t -media-backend remote -transient 0 -config-dir $cfg -data-dir $data -cache-dir $cache
        backuptest_populate ::t $data
        t account set -acc foo@example.com -password "s3cret pw"
        set doc [file join $cfg me.xml]
        set bare [file join $cfg bare.xml]
    } -cleanup {
        catch {t destroy}
        catch {t2 destroy}
        backuptest_unstub_tacky
        file delete -force $cfg $cfg2
    } -body {
        set results {}
        lappend results no-passphrase=[catch {t storage export -path $doc.0} err] $err
        lappend results bad-format=[catch {t storage export -path $doc.0 -format zip} err] $err
        set r [t storage export -path $doc -format plain]
        lappend results exported=[lsort [dict get $r accounts]]
        set fh [open $doc r]; set text [read $fh]; close $fh
        lappend results xml=[string match "<?xml*" $text] \
            [string match "*<server-data xmlns='urn:xmpp:pie:0'>*" $text] \
            [string match "*password='s3cret pw'*" $text] \
            [string match "*<user name='bar'>*" $text] \
            [string match "*device/x@y/1*" $text] [string match "*key='ratchet'*" $text]
        t storage export -path $bare -format plain -passwords 0
        set fh [open $bare r]; set text2 [read $fh]; close $fh
        lappend results bare=[string match "*s3cret*" $text2]
        set ev [backuptest_events_named <Exported>]
        lappend results event-format=[dict get [lindex $ev 0] -format]
        set info [t storage inspect_backup -path $doc]
        lappend results inspect=[dict get $info version] [dict get $info entries] \
            [dict get $info encrypted] [dict get $info format] \
            [expr {[dict get $info created] > 1700000000}]

        tacky_type create ::t2 -media-backend remote -transient 0 -config-dir $cfg2 -data-dir $data2 -cache-dir $cache2
        set r [t2 storage import -path $doc -passphrase "chosen here"]
        lappend results imported=[lsort [dict get $r accounts]]
        lappend results status=[t2 storage status] [dict get [t2 storage LockInfo] slots]
        lappend results password=[dict get [t2 account get -acc foo@example.com] password]
        lappend results rows=[backuptest_rows ::t2 $data2]
        t2 destroy
        tacky_type create ::t2 -media-backend remote -transient 0 -config-dir $cfg2 -data-dir $data2 -cache-dir $cache2
        t2 storage unlock -passphrase "chosen here"
        lappend results relaunch=[t2 storage status] [lsort [t2 account list]]
        set results
    } -result [list \
        no-passphrase=1 {passphrase must not be empty} \
        bad-format=1 {format must be sealed or plain} \
        {exported=bar@example.com foo@example.com} \
        xml=1 1 1 1 1 0 bare=0 event-format=plain \
        inspect=0 2 0 pie 1 \
        {imported=bar@example.com foo@example.com} \
        status=unlocked passphrase \
        {password=s3cret pw} \
        {rows=x=hello ratchet= own= session/legacy/x@y/1= device/x@y/1=trust} \
        relaunch=unlocked {bar@example.com foo@example.com}]

# -- an encrypted source: locked refuses, unlocked exports -------------------

test storage-backup-from-encrypted-store \
    {a locked store cannot export; unlocked it does, and the backup opens with its own passphrase, not the store's} \
    -setup {
        backuptest_stub_tacky
        lassign [backuptest_newdirs] cfg data cache
        lassign [backuptest_newdirs] cfg2 data2 cache2
        tacky_type create ::t -media-backend remote -transient 0 -config-dir $cfg -data-dir $data -cache-dir $cache
        backuptest_populate ::t $data
        t storage encrypt -passphrase storepass
        set bak [file join $cfg me.aimbak]
    } -cleanup {
        catch {t destroy}
        catch {t2 destroy}
        backuptest_unstub_tacky
        file delete -force $cfg $cfg2
    } -body {
        set results {}
        t storage lock
        lappend results locked=[catch {t storage export -path $bak -passphrase bk} err] $err
        lappend results no-file=[expr {![file exists $bak]}]
        t storage unlock -passphrase storepass
        t storage export -path $bak -passphrase bk
        lappend results exists=[catch {t storage export -path $bak -passphrase bk}]
        lappend results empty-passphrase=[catch {t storage export -path $bak.2 -passphrase ""} err] $err

        tacky_type create ::t2 -media-backend remote -transient 0 -config-dir $cfg2 -data-dir $data2 -cache-dir $cache2
        lappend results store-pass=[catch {t2 storage import -path $bak -passphrase storepass} err] $err
        lappend results still-fresh=[t2 storage status] [t2 account list] \
            [file exists [file join $cfg2 accounts.db.keys]]
        t2 storage import -path $bak -passphrase bk
        lappend results imported=[t2 storage status] [lsort [t2 account list]] \
            [dict get [t2 storage LockInfo] slots]
        set results
    } -result [list \
        locked=1 {storage is locked} no-file=1 exists=1 \
        empty-passphrase=1 {passphrase must not be empty} \
        store-pass=1 {incorrect passphrase} \
        still-fresh=plaintext {} 0 \
        imported=unlocked {bar@example.com foo@example.com} passphrase]

# -- a split store: each tier read with its own key -----------------------------

test storage-backup-from-a-split-store \
    {a store split into two tiers exports accounts.db under the call key and each account store under the main key, refuses in call, and restores as one store not yet split} \
    -setup {
        backuptest_stub_tacky
        lassign [backuptest_newdirs] cfg data cache
        lassign [backuptest_newdirs] cfg2 data2 cache2
        tacky_type create ::t -media-backend remote -transient 0 -config-dir $cfg -data-dir $data -cache-dir $cache
        backuptest_populate ::t $data
        t account set -acc foo@example.com -password "s3cret pw"
        t storage encrypt -passphrase storepass
        t storage set_device_key -key [string repeat 1 32]
        t storage split -passphrase storepass -mainKey [string repeat 2 32]
        set bak [file join $cfg me.aimbak]
    } -cleanup {
        catch {t destroy}
        catch {t2 destroy}
        backuptest_unstub_tacky
        file delete -force $cfg $cfg2
    } -body {
        set results {}
        t storage lock
        t storage unlock -key [string repeat 1 32]
        lappend results call=[t storage status] \
            [catch {t storage export -path $bak -passphrase bk} err] $err \
            no-file=[expr {![file exists $bak]}]
        t storage unlock -mainKey [string repeat 2 32]
        set r [t storage export -path $bak -passphrase bk]
        # One entry per tier's files: accounts.db, read under the call
        # tier's key, and the per-account stores under the main tier's.
        lappend results entries=[lsort [lmap e [dict get $r entries] {dict get $e name}]] \
            exported=[lsort [dict get $r accounts]]

        tacky_type create ::t2 -media-backend remote -transient 0 -config-dir $cfg2 -data-dir $data2 -cache-dir $cache2
        t2 storage import -path $bak -passphrase bk
        set info [t2 storage info]
        lappend results imported=[t2 storage status] split=[dict get $info split] \
            [lsort [t2 account list]] tier=[dict get $info tier] \
            slots=[dict get $info slots] mainSlots=[dict get $info mainSlots]
        lappend results password=[dict get [t2 account get -acc foo@example.com] password]
        lappend results rows=[backuptest_rows ::t2 $data2]
        set results
    } -result [list \
        call=call 1 {storage is in call state; a main-tier secret is required} no-file=1 \
        {entries=accounts.db bar@example.com.aps foo@example.com.aps} \
        {exported=bar@example.com foo@example.com} \
        imported=unlocked split=0 {bar@example.com foo@example.com} \
        tier=main slots=passphrase mainSlots=passphrase \
        {password=s3cret pw} \
        {rows=x=hello ratchet= own= session/legacy/x@y/1= device/x@y/1=trust}]

# -- what import refuses -----------------------------------------------------

test storage-backup-import-needs-a-fresh-install \
    {import is refused on an install that already has accounts, while encrypted, and in transient mode; a damaged file is refused with the target untouched} \
    -setup {
        backuptest_stub_tacky
        lassign [backuptest_newdirs] cfg data cache
        lassign [backuptest_newdirs] cfg2 data2 cache2
        tacky_type create ::t -media-backend remote -transient 0 -config-dir $cfg -data-dir $data -cache-dir $cache
        backuptest_populate ::t $data
        set bak [file join $cfg me.aimbak]
        t storage export -path $bak -passphrase bk
        set fh [open $bak rb]; set good [read $fh]; close $fh
        set cut [file join $cfg cut.aimbak]
        set fh [open $cut wb]; puts -nonewline $fh [string range $good 0 end-200]; close $fh
        set junk [file join $cfg junk.aimbak]
        set fh [open $junk w]; puts $fh "not a backup"; close $fh
    } -cleanup {
        catch {t destroy}
        catch {t2 destroy}
        catch {tr destroy}
        backuptest_unstub_tacky
        file delete -force $cfg $cfg2
    } -body {
        set results {}
        lappend results has-accounts=[catch {t storage import -path $bak -passphrase bk} err] $err
        t storage encrypt -passphrase x
        lappend results encrypted=[catch {t storage import -path $bak -passphrase bk} err] $err

        tacky_type create ::tr -media-backend remote
        lappend results transient=[catch {tr storage import -path $bak -passphrase bk} err] $err
        lappend results transient-export=[catch {tr storage export -path $bak.3 -passphrase bk} err] $err

        tacky_type create ::t2 -media-backend remote -transient 0 -config-dir $cfg2 -data-dir $data2 -cache-dir $cache2
        lappend results truncated=[catch {t2 storage import -path $cut -passphrase bk} err] \
            [string match "*truncated*" $err]
        lappend results junk=[catch {t2 storage inspect_backup -path $junk} err] \
            [string match "*not a backup*" $err]
        lappend results junk-import=[catch {t2 storage import -path $junk -passphrase bk}]
        lappend results missing=[catch {t2 storage import -path [file join $cfg none.aimbak] -passphrase bk}]
        # After every refusal the module is where it was: plaintext, empty,
        # usable, and the target directory holds nothing of the backup.
        lappend results usable=[t2 storage status] [t2 account list] \
            [glob -nocomplain -tails -directory $data2 *] \
            [file exists [file join $cfg2 accounts.db.keys]] \
            [file exists [file join $cfg2 .aimbak-import]]
        lappend results events=[llength [backuptest_events_named <Imported>]]
        # And the good file still restores here.
        t2 storage import -path $bak -passphrase bk
        lappend results then=[t2 storage status] [lsort [t2 account list]]
        set results
    } -result [list \
        has-accounts=1 {storage already has accounts} \
        encrypted=1 {storage is not plaintext} \
        transient=1 {a transient session has nowhere to restore to} \
        transient-export=1 {a transient session has nothing to back up} \
        truncated=1 1 junk=1 1 junk-import=1 missing=1 \
        usable=plaintext {} {} 0 0 events=0 \
        then=unlocked {bar@example.com foo@example.com}]

