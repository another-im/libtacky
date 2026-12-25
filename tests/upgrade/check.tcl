# check.tcl -- run by the NEW tree: open the installation fill.tcl left in
# DIR the way a host starts (tacky_type on the same directories, the vault
# unlocked with the host's device keys), bring its accounts up against the
# server state the old version left, and compare with the manifest.
#
#   tclsh9.0 /upgrade/check.tcl DIR MODE ?first|second?
#
# `first` (the default) is the first start of the new version; `second`
# starts it again on what the first left (DIR/server-pep-first.tcl,
# manifest-first.tcl) and checks that nothing changes further.
# Results: one line per assertion, PASS/FAIL/INFO, on stdout and in
# DIR/check-PHASE.txt.
source [file join [file dirname [info script]] common.tcl]
source [file join [file dirname [info script]] peers.tcl]
source [file join [file dirname [info script]] snapshot.tcl]
source [file join [file dirname [info script]] compare.tcl]

lassign $::UPG_ARGV DIR MODE PHASE
if {$PHASE eq ""} { set PHASE first }
set ::VERSION [expr {[info exists env(LIBTACKY_DESCRIBE)] ? $env(LIBTACKY_DESCRIBE) : "?"}]
set ::OUT [open [file join $DIR check-$PHASE.txt] w]
fconfigure $::OUT -encoding utf-8 -buffering line
set ::NFAIL 0
proc res {status name {expected ""} {seen ""} {sev ""}} {
    set line "$status $name"
    if {$status ne "PASS"} {
        if {$sev ne ""} { append line " \[$sev\]" }
        append line "\n    expected: $expected\n    seen:     $seen"
    }
    if {$status eq "FAIL"} { incr ::NFAIL }
    puts $line
    puts $::OUT $line
}
proc check {name expected seen {sev Medium}} {
    if {$expected eq $seen} { res PASS $name } else { res FAIL $name $expected $seen $sev }
}

set OLD [read_manifest $DIR]
set INST [dict get $OLD meta inst]
if {$PHASE eq "first"} {
    srv_load $DIR
    set BASE $OLD
} else {
    srv_load $DIR server-pep-first.tcl
    set BASE [read_manifest $DIR manifest-first-end.tcl]
}
peer_load $DIR [expr {$PHASE eq "first" ? "peers.tcl" : "peers-first.tcl"}]
puts $::OUT "# check $PHASE of [dict get $OLD meta version] ($MODE) by $::VERSION"

# Every event, from the start.
set ::EV {}
boot_backend $DIR
oo::objdefine ::tacky method emit {module event args} {
    lappend ::EV [list $module $event {*}$args]
    next $module $event {*}$args
}

# ---- the vault -------------------------------------------------------------
check vault-locked-at-start locked [tacky storage status] High
if {[catch {tacky storage unlock -key [string repeat 1 32] -mainKey [string repeat 2 32]} e]} {
    res FAIL vault-unlock-with-device-keys ok $e High
}
check vault-unlocked unlocked [tacky storage status] High
check accounts-listed [dict get $OLD accounts] [lsort [tacky account list]] High
settle 4

proc events_of {module {event *}} {
    lmap e $::EV { if {[lindex $e 0] ne $module || ![string match $event [lindex $e 1]]} continue; set e }
}

# ---- privacy, before any account has read its sync store ---------------------
# What the gates read (tacky_privacy_value where the version has it, else
# the installation's value) and what a host reads (setting get -acc).
proc gate_value {acc key} {
    if {[catch {client_of $acc} c] || $c eq "" || [info commands $c] eq ""} { return n/a }
    if {[llength [info commands ::tacky_privacy_value]]} {
        if {[catch {tacky_privacy_value $c $key} v]} { return "ERR $v" }
        return $v
    }
    tacky setting get -key $key
}
# What juliet's account must read where another installation of hers holds
# other values (multi.sh): UPG_EXPECT_JUL after the sync read,
# UPG_EXPECT_JUL_BEFORE before it; a value 0/1 for all five keys, or
# `default` (nothing chosen: each key's default).
# A spec is 0, 1, `default`, or KEY=V,KEY=V (a key not named: default).
proc spec_value {spec k} {
    if {![string match *=* $spec]} { return $spec }
    foreach kv [split $spec ,] {
        lassign [split $kv =] kk v
        if {$kk eq $k} { return $v }
    }
    return default
}
proc want_inst {acc k} {
    if {$acc eq $::JUL && $::WHEN eq "before-sync" && [info exists ::env(UPG_EXPECT_JUL_BEFORE)] && $::env(UPG_EXPECT_JUL_BEFORE) ne ""} {
        return [spec_value $::env(UPG_EXPECT_JUL_BEFORE) $k]
    }
    if {$acc eq $::JUL && [info exists ::env(UPG_EXPECT_JUL)] && $::env(UPG_EXPECT_JUL) ne ""} {
        return [spec_value $::env(UPG_EXPECT_JUL) $k]
    }
    dict getdef $::INST $k ""
}
# The effective value a key must have: the chosen one, else the default
# (calls_from_strangers following messages_from_strangers).
proc want_eff {acc k} {
    set v [want_inst $acc $k]
    if {$v ne "" && $v ne "default"} { return $v }
    switch -- $k {
        messages_from_strangers { return 0 }
        calls_from_strangers { return [want_eff $acc messages_from_strangers] }
        send_chat_markers { return 1 }
        room_markers_public { return 0 }
        send_chat_states { return 1 }
    }
}
proc bool01 {v} { if {$v eq ""} { return "" }; if {[catch {expr {$v ? 1 : 0}} b]} { return $v }; return $b }
# setting privacy_status -acc A: {values sources joined}, or {} where the
# version has none.
proc pstatus {acc} {
    lassign [try_call setting privacy_status -acc $acc] st r
    if {$st ne "OK"} { return {} }
    return $r
}
set ::WHEN ""
proc privacy_checks {when {accs ""}} {
    set ::WHEN $when
    if {$accs eq ""} { set accs $::ACCS }
    foreach acc $accs {
        set ps [pstatus $acc]
        res INFO "privacy-$when-$acc-status" "" [dict filter $ps key joined local sources]
        foreach k $::PRIVACY_KEYS {
            set want [want_eff $acc $k]
            set gate [gate_value $acc $k]
            if {$gate eq "n/a"} {
                res INFO "privacy-$when-$acc-$k-gate" "" "no client"
            } else {
            if {$gate eq ""} {
                # unset at the gate: the key's default
                set gate [expr {$k eq "calls_from_strangers" ? [want_eff $acc messages_from_strangers] : [want_eff $acc $k]}]
                if {[want_inst $acc $k] ni {"" default}} { set gate "unset" }
            }
            check "privacy-$when-$acc-$k-gate" $want [bool01 $gate] High
            }
            if {[llength $ps]} {
                check "privacy-$when-$acc-$k-effective" $want [bool01 [dict getdef [dict get $ps values] $k absent]] High
            }
            res INFO "privacy-$when-$acc-$k-raw" "" "acc=[lindex [try_call setting get -acc $acc -key $k] 1] inst=[lindex [try_call setting get -key $k] 1]"
        }
    }
}
# The privacy entries of the account's verified tier: key -> {value dev del}.
proc privacy_entries {acc} {
    set out {}
    if {[catch {[[client_of $acc] sync tier verified] own_list privacy/ -deleted 1} rows]} { return "ERR $rows" }
    foreach {k e} $rows {
        if {[string match privacy-device/* $k]} continue
        dict set out $k [list [dict getdef $e value ""] [dict getdef $e dev ""] [dict getdef $e del 0]]
    }
    return $out
}
foreach acc $::ACCS { catch {[client_of $acc] configure -enabled 1} }
privacy_checks before-sync

# ---- accounts up -------------------------------------------------------------
foreach acc $::ACCS { up $acc }
settle 20
# The room the old version had joined: its rejoin, answered as the room does.
set rejoin {}
foreach s [[client_of $::JUL] conn get_written] {
    if {[dict get $s tag] eq "presence" && [string match $::ROOM/* [xsearch $s -get @to]]
            && [xsearch $s -get @type] eq ""} { set rejoin [xsearch $s -get @to] }
}
res INFO room-rejoined-at-start "" $rejoin
if {$rejoin eq "" && [llength [lindex [try_call message history -acc $::JUL -chat $::ROOM?join -limit 1] 1]]} {
    # Neither version keeps the harness's room as a bookmark (no
    # bookmarks service here): joined again as the user would.
    catch {tacky muc join -acc $::JUL -jid $::ROOM -nick Juliet -command {apply {{r} {}}} -onerror {apply {{e} {}}}}
    settle 6
    set rejoin $::ROOM/Juliet
}
if {$rejoin ne ""} {
    feed $::JUL [j presence -from $::ROOM/Mercutio -to $::JUL/$::RES($::JUL) {
        j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-mer
        j x -ns http://jabber.org/protocol/muc#user { j item -role participant -affiliation member -jid $::MER/phone }
    }]
    feed $::JUL [j presence -from $rejoin -to $::JUL/$::RES($::JUL) {
        j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-jul
        j x -ns http://jabber.org/protocol/muc#user { j item -role participant -affiliation member; j status -code 110 }
    }]
}
settle 60
privacy_checks after-sync
if {[lsearch -exact [tacky account list] $::FRIAR] >= 0} {
    privacy_checks disabled-account [list $::FRIAR]
}
set ents [privacy_entries $::JUL]
res INFO privacy-entries-$::JUL "" $ents
set mydev [lindex [try_call omemo device_id -acc $::JUL] 1]
if {[info exists env(UPG_EXPECT_PUT)] && $env(UPG_EXPECT_PUT) ne ""} {
    set mine 0
    dict for {k e} $ents { if {[lindex $e 1] eq $mydev && ![lindex $e 2]} { incr mine } }
    check privacy-entries-put-by-this-device $env(UPG_EXPECT_PUT) $mine High
}
if {[info exists env(UPG_EXPECT_NO_ENTRIES)] && $env(UPG_EXPECT_NO_ENTRIES)} {
    set live 0
    dict for {k e} $ents { if {![lindex $e 2]} { incr live } }
    check privacy-store-holds-no-entries 0 $live High
}

set faults [concat [events_of storage *Fault*] [events_of message *Fault*] [events_of storage <Failed*>]]
check no-fault-events {} $faults High
set ::WHEN ""
res INFO storage-upgrade-events "" [events_of storage <Upgrad*>]
catch {res INFO messagestore-faults "" [tacky_messagestore TakeFaults]}

# ---- the snapshot against the manifest ---------------------------------------
set NEW [snapshot]
write_manifest $DIR $NEW manifest-$PHASE.tcl
compare_snapshots $BASE $NEW

# ---- a scheduled message an older version held -------------------------------
if {[dict getdef [dict get $OLD acc.$::JUL tables] scheduled_message 0] > 0 && $PHASE eq "first"} {
    set found {}
    foreach m [lindex [try_call message history -acc $::JUL -chat $::MER -limit 100] 1] {
        if {[dict getdef [dict getdef $m content {}] body ""] eq "a message for later"} {
            set found [list [dict get $m server_status] [dict getdef $m fail_reason ""] [dict getdef $m error ""]]
        }
    }
    check scheduled-message-moved-into-history-failed \
        {failed delivery {not sent: scheduled sending was removed}} $found High
}

# ---- the 1.3 lists in sync/0, the server state ---------------------------------
proc nodes_of {jid} {
    set ns [info object namespace ::srv]
    lsort [lmap k [dict keys [set ${ns}::Nodes]] {
        if {[lindex $k 0] ne $jid} continue
        lindex $k 1
    }]
}
foreach acc $::ACCS {
    res INFO "pep-nodes-$acc" "" [nodes_of $acc]
    set c [client_of $acc]
    foreach t {mute chatpins chatunread autofetch-senders omemo-chats privacy channels} {
        catch {res INFO "sync-moved-$acc-$t" "" "setting=[$c setting get -key sync_moved:$t]"}
    }
}
res INFO server-publishes "" [llength [::srv publishes]]
res INFO server-removals "" [::srv removals]

# ---- OMEMO continuity --------------------------------------------------------
if {$PHASE eq "first"} {
    set held [dict get $OLD held]
    foreach {p s} $held {
        set id [xsearch $s -get @id]
        feed $::JUL $s
        set got [lindex [try_call message history -acc $::JUL -chat $::ROM -limit 5] 1]
        set body ""
        foreach m $got { if {[dict getdef $m origin_id ""] eq $id} { set body [dict get $m content body] } }
        check "omemo-held-$p-decrypts-after-upgrade" "held under [expr {$p eq "v2" ? "OMEMO 2" : "0.3"}]" $body High
    }
    # The new version writes to romeo: no new key exchange, romeo's old
    # session reads it.
    set c [client_of $::JUL]
    $c conn clear
    catch {acall message send -acc $::JUL -chat $::ROM -body "after the upgrade"}
    settle 6
    set read ""; set kex ""; set devs {}
    foreach s [$c conn get_written] {
        if {[dict get $s tag] ne "message" || [jid bare [xsearch $s -get @to]] ne $::ROM} continue
        set read [peer_reads romeo $s v2 $::JUL]
        foreach e [xsearch $s encrypted] {
            foreach k [dict get [::xmpp::client::omemo::encFromNode $e] keys] {
                lappend devs [dict get $k device]
                if {[dict get $k device] == $::RDEV} { lappend kex [dict get $k kex] }
            }
        }
    }
    set devs [lsort -unique $devs]
    check omemo-new-to-old-peer-reads "after the upgrade" $read High
    check omemo-new-to-old-peer-no-new-key-exchange 0 [lindex $kex 0] Medium
    check omemo-declined-contact-device-still-left-out 0 [expr {$::RDEV2 in $devs}] High
    check omemo-declined-own-device-still-left-out 0 [expr {$::JDEV_DECLINED in $devs}] High
    check omemo-verified-own-device-still-sealed-to 1 [expr {$::JDEV_VERIFIED in $devs}] Medium
    res INFO omemo-sealed-to-devices "" $devs
}

# ---- privacy behaviour -------------------------------------------------------
source [file join [file dirname [info script]] behaviour.tcl]

settle
write_manifest $DIR [snapshot] manifest-$PHASE-end.tcl
srv_save $DIR server-pep-$PHASE.tcl
peer_save $DIR peers-$PHASE.tcl
res INFO summary "" "$::NFAIL failed"
close $::OUT
tacky destroy
exit 0
