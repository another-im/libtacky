# snapshot.tcl -- what an installation holds, read through the API a host
# uses (and, for the record, every table's row count), the same way by the
# old and the new version, so a difference between the two is the upgrade's.

# Fields of a Message that must not change across an upgrade.
set ::MSG_FIELDS {id from_jid is_outgoing encryption retracted edited remote_status
    server_status thread thread_parent omemo_profiles sender_fp unreadable
    origin_id own_id server_id reply_to_id me spoiler silent untrusted_sender
    moderated_by caption_id fail_reason}

proc try_call {args} {
    if {[catch {acall {*}$args} r]} { return [list ERR $r] }
    return [list OK $r]
}

proc snap_chat_messages {acc chat} {
    lassign [try_call message history -acc $acc -chat $chat -limit 500] st rows
    if {$st ne "OK"} { return [list ERR $rows] }
    set out {}
    foreach m $rows {
        set d {}
        foreach f $::MSG_FIELDS {
            if {[dict exists $m $f]} { dict set d $f [dict get $m $f] }
        }
        if {[dict exists $m content]} {
            set c [dict get $m content]
            foreach f {type body caption state kind sid video id room} {
                if {[dict exists $c $f]} { dict set d content.$f [dict get $c $f] }
            }
            if {[dict exists $c poll]} {
                set p [dict get $c poll]
                foreach f {id question closed options my_choices total verified} {
                    if {[dict exists $p $f]} { dict set d poll.$f [dict get $p $f] }
                }
                if {[dict exists $p results]} { dict set d poll.results [dict get $p results] }
            }
        }
        if {[dict exists $m reactions]} {
            set rx {}
            dict for {emoji r} [dict get $m reactions] {
                lappend rx [list $emoji [dict getdef $r mine ""] [lsort [dict getdef $r reactors ""]]]
            }
            dict set d reactions [lsort $rx]
        }
        lappend out $d
    }
    return [list OK $out]
}

# The chats an account has: its chat list's and the cast's.
proc snap_chats {acc} {
    set chats {}
    lassign [try_call chatlist get -acc $acc] st list
    if {$st eq "OK"} {
        foreach e $list { lappend chats [dict get $e jid] }
    }
    foreach j [list $::ROM $::MER $::TYB $::NUR $::JUL benvolio@montague.lit $::ROOM] {
        if {$j ne $acc} { lappend chats $j }
    }
    lsort -unique $chats
}

proc snap_chatlist {acc} {
    lassign [try_call chatlist get -acc $acc] st list
    if {$st ne "OK"} { return [list ERR $list] }
    set out {}
    foreach e $list {
        set d {}
        foreach f {jid kind muted_until pinned marked_unread unread notify closed quiet groupchat} {
            if {[dict exists $e $f]} { dict set d $f [dict get $e $f] }
        }
        lappend out $d
    }
    return [list OK [lsort -index 1 $out]]
}

proc snap_omemo {acc} {
    set d {}
    dict set d device_id [try_call omemo device_id -acc $acc]
    dict set d own_fingerprint [try_call omemo own_fingerprint -acc $acc]
    lassign [try_call omemo own_devices -acc $acc] st devs
    if {$st eq "OK"} {
        set devs [lsort -index 1 [lmap x $devs {
            dict filter $x key device fingerprint trust this
        }]]
    }
    dict set d own_devices [list $st $devs]
    foreach j [list $acc $::ROM benvolio@montague.lit $::MER $::JUL $::NUR] {
        lassign [try_call omemo trust_list -acc $acc -jid $j] st tl
        if {$st eq "OK"} {
            set tl [lsort -index 1 [lmap x $tl {
                dict filter $x key device fingerprint trust verified pending
            }]]
        }
        dict set d trust.$j [list $st $tl]
        dict set d enabled.$j [try_call omemo is_enabled -acc $acc -jid $j]
    }
    return $d
}

proc snap_settings {acc} {
    set d {}
    foreach k [concat $::PRIVACY_KEYS {link_previews attachment_autofetch preserve_history}] {
        dict set d inst.$k [try_call setting get -key $k]
        dict set d acc.$k [try_call setting get -acc $acc -key $k]
    }
    return $d
}

proc snapshot {} {
    set m {}
    dict set m storage [tacky storage status]
    dict set m accounts [lsort [tacky account list]]
    foreach acc $::ACCS {
        set a {}
        dict set a chatlist [snap_chatlist $acc]
        set msgs {}
        foreach chat [snap_chats $acc] {
            dict set msgs $chat [snap_chat_messages $acc $chat]
        }
        dict set a messages $msgs
        dict set a omemo [snap_omemo $acc]
        dict set a settings [snap_settings $acc]
        dict set a trusted_senders [try_call file trusted_senders -acc $acc]
        dict set a roster [try_call roster get -acc $acc]
        dict set a history_status [try_call history status -acc $acc]
        set pins {}
        foreach chat [snap_chats $acc] {
            dict set pins $chat [try_call chats shared_pins -acc $acc -jid $chat]
        }
        dict set a shared_pins $pins
        set polls {}
        foreach {chat id} [dict getdef $::POLLS $acc {}] {
            dict set polls $id [try_call polls results -acc $acc -jid $chat -id $id]
        }
        dict set a polls $polls
        dict set a sync_tacky [try_call sync list -acc $acc -ns tacky]
        dict set a sync_host [try_call sync list -acc $acc -ns org.example.upgrade]
        dict set a tables [snap_table_counts $acc]
        dict set m acc.$acc $a
    }
    return $m
}

if {![info exists ::POLLS]} { set ::POLLS {} }
if {![info exists ::HELD]} { set ::HELD {} }

proc write_manifest {dir m {name manifest.tcl}} {
    set fh [open [file join $dir $name] w]
    fconfigure $fh -encoding utf-8
    puts $fh [list set manifest $m]
    close $fh
}
proc read_manifest {dir {name manifest.tcl}} {
    set fh [open [file join $dir $name] r]
    fconfigure $fh -encoding utf-8
    set s [read $fh]; close $fh
    eval $s
    return $manifest
}
