# compare.tcl -- the old snapshot against the new, section by section.
# A field the old version had must read the same; what the new one adds is
# not judged. Uses check.tcl's `check` and `res`.

proc cmp_records {name old new key sev {fields ""}} {
    # $old/$new: lists of dicts, matched by $key.
    set byKey {}
    foreach r $new { dict set byKey [dict getdef $r $key ""] $r }
    set bad {}
    set missing {}
    foreach r $old {
        set k [dict getdef $r $key ""]
        if {![dict exists $byKey $k]} { lappend missing $k; continue }
        set n [dict get $byKey $k]
        dict for {f v} $r {
            if {$fields ne "" && $f ni $fields} continue
            set nv [dict getdef $n $f <absent>]
            if {$nv ne $v} { lappend bad "$k.$f: [list $v] -> [list $nv]" }
        }
    }
    if {[llength $missing]} {
        res FAIL "$name-none-lost" "all [llength $old] there" "missing: $missing" High
    } else {
        res PASS "$name-none-lost"
    }
    if {[llength $bad]} {
        res FAIL "$name-unchanged" "same fields" [join $bad "\n              "] $sev
    } else {
        res PASS "$name-unchanged"
    }
    set extra {}
    set oldKeys [lmap r $old { dict getdef $r $key "" }]
    foreach r $new {
        if {[dict getdef $r $key ""] ni $oldKeys} { lappend extra $r }
    }
    if {[llength $extra]} { res INFO "$name-new-rows" "" $extra }
}

proc cmp_value {name old new sev} {
    check $name $old $new $sev
}

proc compare_snapshots {old new} {
    check snapshot-storage [dict get $old storage] [dict get $new storage] High
    check snapshot-accounts [dict get $old accounts] [dict get $new accounts] High
    foreach acc $::ACCS {
        set o [dict get $old acc.$acc]
        set n [dict get $new acc.$acc]
        set a [lindex [split $acc @] 0]
        # chat list
        lassign [dict get $o chatlist] ost ol
        lassign [dict get $n chatlist] nst nl
        check "$a-chatlist-reads" OK $nst High
        if {$ost eq "OK" && $nst eq "OK"} {
            # A second start reads the read point other devices (and the
            # first start) left in XEP-0490: unread may move then.
            set f {}
            if {$::PHASE eq "second"} { set f {jid kind muted_until pinned marked_unread notify closed quiet groupchat} }
            cmp_records "$a-chatlist" $ol $nl jid Medium $f
        }
        # messages, per chat
        dict for {chat r} [dict get $o messages] {
            lassign $r ost om
            lassign [dict getdef [dict get $n messages] $chat {ERR absent}] nst nm
            if {$ost ne "OK"} continue
            if {$nst ne "OK"} { res FAIL "$a-messages-$chat-read" OK "$nst $nm" High; continue }
            if {![llength $om] && ![llength $nm]} continue
            cmp_records "$a-messages-$chat" $om $nm id High
        }
        # OMEMO identity and trust
        set oo [dict get $o omemo]
        set no [dict get $n omemo]
        check "$a-omemo-device-id" [dict get $oo device_id] [dict get $no device_id] High
        check "$a-omemo-identity" [dict get $oo own_fingerprint] [dict get $no own_fingerprint] High
        lassign [dict get $oo own_devices] s1 d1
        lassign [dict get $no own_devices] s2 d2
        if {$s1 eq "OK" && $s2 eq "OK"} {
            cmp_records "$a-omemo-own-devices" $d1 $d2 device High
        } else { check "$a-omemo-own-devices-read" $s1 $s2 High }
        dict for {k v} $oo {
            if {[string match trust.* $k]} {
                lassign $v s1 d1
                lassign [dict getdef $no $k {ERR absent}] s2 d2
                if {$s1 eq "OK" && $s2 eq "OK"} {
                    cmp_records "$a-omemo-$k" $d1 $d2 device High
                } else { check "$a-omemo-$k-read" $s1 $s2 High }
            } elseif {[string match enabled.* $k]} {
                check "$a-omemo-$k" $v [dict getdef $no $k absent] High
            }
        }
        # settings other than the privacy keys (checked on their own)
        dict for {k v} [dict get $o settings] {
            set key [lindex [split $k .] 1]
            if {$key in $::PRIVACY_KEYS} continue
            check "$a-setting-$k" $v [dict getdef [dict get $n settings] $k absent] Medium
        }
        check "$a-autofetch-senders" [dict get $o trusted_senders] [dict get $n trusted_senders] Medium
        check "$a-roster" [dict get $o roster] [dict get $n roster] High
        dict for {chat v} [dict get $o shared_pins] {
            check "$a-shared-pins-$chat" $v [dict getdef [dict get $n shared_pins] $chat absent] Medium
        }
        check "$a-host-sync-entries" [dict get $o sync_host] [dict get $n sync_host] Medium
        res INFO "$a-history-status" [dict get $o history_status] [dict get $n history_status]
        set td {}
        dict for {t c} [dict get $o tables] {
            set nc [dict getdef [dict get $n tables] $t absent]
            if {$nc ne $c} { lappend td "$t $c->$nc" }
        }
        dict for {t c} [dict get $n tables] {
            if {![dict exists [dict get $o tables] $t]} { lappend td "$t new:$c" }
        }
        res INFO "$a-table-counts-changed" "" $td
    }
}
