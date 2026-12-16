# common.tcl -- what fill.tcl (run by an OLD tree) and check.tcl (run by the
# NEW tree) share: the bootstrap onto the tree mounted at /src, an in-process
# server for the installation's accounts (PEP over omemo_fake_server, kept
# between the two runs in a file beside the stores), and the version-neutral
# snapshot of an installation both sides compare.
#
# Only API every release since 1.3.0 has is used here; anything newer is
# asked under catch and recorded as "n/a".

set ::UPG_ARGV $argv
set argv {}
set ::upg_root /src
lappend auto_path [file join $::upg_root tacky] \
    {*}[lsort [glob -nocomplain -type d $::upg_root/_build/ext/*]] \
    $::upg_root/tests/client $::upg_root/tests/driver
if {![info exists env(TACKY_TEST_ARGON2)]} { set env(TACKY_TEST_ARGON2) 8,1,1 }
package require tacky::testhelpers
package require tacky::omemoharness
fconfigure stdout -encoding utf-8 -buffering line
fconfigure stderr -encoding utf-8

# The cast. Two accounts of one installation, their contacts, a stranger,
# a room.
set ::JUL   juliet@capulet.lit
set ::NUR   nurse@capulet.lit
set ::ROM   romeo@montague.lit
set ::MER   mercutio@verona.lit
set ::TYB   tybalt@verona.lit
set ::ROOM  hall@rooms.capulet.lit
# an account added and never enabled
set ::FRIAR friar@capulet.lit
set ::ACCS  [list $::JUL $::NUR]
set ::RES(juliet@capulet.lit) balcony
set ::RES(nurse@capulet.lit) kitchen
# A second installation of juliet's (the two-device scenario, multi.sh):
# UPG_ACCS names its accounts, UPG_RES juliet's resource there.
if {[info exists env(UPG_ACCS)] && $env(UPG_ACCS) ne ""} { set ::ACCS $env(UPG_ACCS) }
if {[info exists env(UPG_RES)] && $env(UPG_RES) ne ""} { set ::RES(juliet@capulet.lit) $env(UPG_RES) }
# romeo's device ids (in-process omemo_test_peer)
set ::RDEV 4242
set ::RDEV2 4343
# juliet's other own devices, made by the harness
set ::JDEV_VERIFIED 5101
set ::JDEV_UNDECIDED 5102
set ::JDEV_DECLINED 5103
set ::PRIVACY_KEYS {messages_from_strangers calls_from_strangers send_chat_markers
    room_markers_public send_chat_states}
set ::PASS upgrade-passphrase-1

proc upg_log {args} { puts "upg: [join $args]" }

# A failure of the harness itself, not of the code under test.
proc upg_die {msg} { puts stderr "upg FATAL: $msg"; exit 3 }

# ---------------------------------------------------------------------------
# The server: PEP for every account (omemo_fake_server), and enough of the
# rest that a client settles: roster, MAM (an empty archive), disco.

omemo_fake_server create ::srv
array set ::Answered {}
# acc -> roster items {jid sub name}
array set ::Roster {}
set ::SCHEDULED {}
set ::SCHED_SEQ 0


# The PEP state left by the old version: written after fill, read by check.
proc srv_save {dir {name server-pep.tcl}} {
    set ns [info object namespace ::srv]
    set fh [open [file join $dir $name] w]
    fconfigure $fh -encoding utf-8
    puts $fh [list set nodes [set ${ns}::Nodes]]
    puts $fh [list set rosterList [array get ::Roster]]
    puts $fh [list set scheduled $::SCHEDULED]
    close $fh
}
proc srv_load {dir {name server-pep.tcl}} {
    set f [file join $dir $name]
    if {![file exists $f]} { return 0 }
    set fh [open $f r]; fconfigure $fh -encoding utf-8
    set script [read $fh]; close $fh
    eval $script
    set ns [info object namespace ::srv]
    set ${ns}::Nodes $nodes
    array set ::Roster $rosterList
    if {[info exists scheduled]} { set ::SCHEDULED $scheduled }
    return 1
}

proc client_of {acc} { tacky client $acc }

proc upg_reply {s own} {
    set id [xsearch $s -get @id]
    set type_ [xsearch $s -get @type]
    set to [xsearch $s -get @to]
    set jid [expr {$to eq "" ? $own : [jid bare $to]}]
    set from [expr {$to eq "" ? {} : [list -from $to]}]
    # roster
    if {$type_ eq "get" && [llength [xsearch $s query -ns jabber:iq:roster]]} {
        set items [expr {[info exists ::Roster($own)] ? $::Roster($own) : {}}]
        return [j iq -type result -id $id {
            j query -ns jabber:iq:roster {
                foreach it $items {
                    lassign $it rj sub name
                    j item -jid $rj -subscription $sub -name $name
                }
            }
        }]
    }
    # MAM: an empty archive, complete.
    set mam [lindex [xsearch $s query -ns urn:xmpp:mam:2] 0]
    if {$type_ eq "set" && $mam ne ""} {
        return [j iq {*}$from -type result -id $id {
            j fin -ns urn:xmpp:mam:2 -complete true {
                j set -ns http://jabber.org/protocol/rsm { j count -body 0 }
            }
        }]
    }
    if {$type_ eq "get" && $mam ne ""} {
        return [j iq {*}$from -type result -id $id { j query -ns urn:xmpp:mam:2 }]
    }
    set info [lindex [xsearch $s query -ns http://jabber.org/protocol/disco#info] 0]
    # The room: public (no muc_membersonly), occupant ids, MAM.
    if {$type_ eq "get" && $info ne "" && [jid bare $to] eq $::ROOM && [xsearch $info -get @node] eq ""} {
        return [j iq -from $::ROOM -type result -id $id {
            j query -ns http://jabber.org/protocol/disco#info {
                j identity -category conference -type text -name Hall
                foreach f {http://jabber.org/protocol/muc urn:xmpp:occupant-id:0
                    urn:xmpp:message-moderate:1 urn:xmpp:sid:0 urn:xmpp:mam:2
                    muc_public muc_open muc_semianonymous muc_persistent} {
                    j feature -var $f
                }
            }
        }]
    }
    # The scheduler of https://ns.another.im/schedule/0 (1.1.4 to 1.3):
    # it takes what it is given and lists it back.
    set sch [lindex [xsearch $s schedule -ns https://ns.another.im/schedule/0] 0]
    if {$type_ eq "set" && $sch ne ""} {
        set at [xsearch $sch -get @at]
        set m [lindex [xsearch $sch forwarded message] 0]
        set sid S[incr ::SCHED_SEQ]
        lappend ::SCHEDULED $own [list $sid [jid bare [xsearch $m -get @to]] $at \
            [xsearch $m origin-id -get @id] $m]
        return [j iq {*}$from -type result -id $id {
            j scheduled -ns https://ns.another.im/schedule/0 -id $sid -at $at
        }]
    }
    set lst [lindex [xsearch $s list -ns https://ns.another.im/schedule/0] 0]
    if {$type_ eq "get" && $lst ne ""} {
        set with [xsearch $lst -get @with]
        set items {}
        foreach {acc it} $::SCHEDULED {
            if {$acc ne $own} continue
            lassign $it sid to at oid m
            if {$with ne "" && $with ne $to} continue
            lappend items $it
        }
        return [j iq {*}$from -type result -id $id {
            j list -ns https://ns.another.im/schedule/0 {
                foreach it $items {
                    lassign $it sid to at oid m
                    j item -id $sid -to $to -type chat -at $at -origin-id $oid {
                        if {$with ne ""} { j forwarded -ns urn:xmpp:forward:0 { j #as-is $m } }
                    }
                }
            }
        }]
    }
    # disco#info of our own bare JID or our server, without a node: PEP.
    if {$type_ eq "get" && $info ne "" && [xsearch $info -get @node] eq ""} {
        if {$to eq "" || [jid bare $to] eq $own || $to eq [jid domain $own]} {
            return [j iq {*}$from -type result -id $id {
                j query -ns http://jabber.org/protocol/disco#info {
                    j identity -category pubsub -type pep
                    j identity -category server -type im
                    foreach f {http://jabber.org/protocol/pubsub#publish-options
                        http://jabber.org/protocol/pubsub#publish
                        http://jabber.org/protocol/pubsub#access-whitelist
                        http://jabber.org/protocol/pubsub#auto-create
                        urn:xmpp:mam:2 urn:xmpp:carbons:2 urn:xmpp:sid:0
                        https://ns.another.im/schedule/0} {
                        j feature -var $f
                    }
                }
            }]
        }
    }
    set r [::srv Reply $s $jid]
    if {$r ne ""} { return $r }
    # Whatever else: an error, so nothing waits on it.
    if {$type_ in {get set}} {
        return [j iq {*}$from -type error -id $id {
            j error -type cancel {
                j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }]
    }
    return ""
}

# Answer every IQ each enabled account wrote; how many.
proc srv_answer_all {} {
    set n 0
    foreach acc $::ACCS {
        if {[catch {client_of $acc} c] || [info commands $c] eq ""} continue
        if {[catch {$c conn get_written} written]} continue
        foreach s $written {
            if {[dict get $s tag] ne "iq"} continue
            set id [xsearch $s -get @id]
            if {$id eq "" || [info exists ::Answered($acc,$id)]} continue
            set ::Answered($acc,$id) 1
            set reply [upg_reply $s $acc]
            if {$reply eq ""} continue
            incr n
            if {[catch {$c conn feed $reply} e]} { upg_log "feed error ($acc): $e" }
        }
    }
    return $n
}

# Let the event loop and the server run until quiet (at most $rounds).
proc settle {{rounds 40}} {
    for {set i 0} {$i < $rounds} {incr i} {
        update
        after 20 {set ::_upg_tick 1}; vwait ::_upg_tick
        update
        if {[srv_answer_all] == 0} {
            after 30 {set ::_upg_tick 1}; vwait ::_upg_tick
            update
            if {[srv_answer_all] == 0} return
        }
    }
}

# A backend call whose answer comes later: wait for it (pumping the server).
proc acall {args} {
    set ::_acall [list pending]
    tacky {*}$args -command {apply {{r} {set ::_acall [list ok $r]}}} \
        -onerror {apply {{e} {set ::_acall [list error $e]}}}
    for {set i 0} {$i < 200 && [lindex $::_acall 0] eq "pending"} {incr i} {
        srv_answer_all
        after 15 {set ::_upg_tick 1}; vwait ::_upg_tick
    }
    lassign $::_acall st r
    if {$st eq "error"} { return -code error $r }
    if {$st eq "pending"} { return -code error "timeout: $args" }
    return $r
}

# The backend, persistent, over the mock conn.
proc boot_backend {dir} {
    mockconn::install
    foreach d {config data cache} { file mkdir [file join $dir $d] }
    tacky_driver create ::tacky -media-backend remote -transient 0 \
        -config-dir [file join $dir config] -data-dir [file join $dir data] \
        -cache-dir [file join $dir cache]
}

# An account's session coming up: bound, ready, settled.
proc up {acc} {
    set c [client_of $acc]
    $c configure -enabled 1
    $c conn configure -bound-jid $acc/$::RES($acc)
    $c conn fire_ready 0
    settle
}

proc feed {acc stanza} {
    [client_of $acc] conn feed $stanza
    settle 6
}

# ---------------------------------------------------------------------------
# The snapshot: what an installation holds, read the same way by both
# versions, so a difference is the upgrade's.

# The per-account store's db handle.
proc store_db {acc} { [[client_of $acc] store] db }

proc q {db sql} {
    set out {}
    $db eval $sql row {
        set r {}
        foreach c $row(*) { lappend r $c $row($c) }
        lappend out $r
    }
    return $out
}

# Columns of a table present in this version's schema.
proc cols_of {db table} {
    set out {}
    $db eval "PRAGMA table_info($table)" r { lappend out $r(name) }
    return $out
}

proc snap_messages {acc} {
    set db [store_db $acc]
    set have [cols_of $db chat_message]
    set want {id chat_jid from_jid body type direction encryption state retracted
        edited corrected replace_id thread thread_parent attach caption reply_to_id
        pinned poll call stanza_id origin_id read displayed is_read archived deleted kind}
    set sel [lmap c $want { if {$c ni $have} continue; set c }]
    set rows [q $db "SELECT [join $sel ,] FROM chat_message ORDER BY chat_jid, timestamp, id"]
    return [dict create columns $sel rows $rows]
}

proc snap_table_counts {acc} {
    set db [store_db $acc]
    set out {}
    foreach t [$db eval {SELECT name FROM sqlite_master WHERE type='table' ORDER BY name}] {
        dict set out $t [$db onecolumn "SELECT count(*) FROM \"$t\""]
    }
    return $out
}
