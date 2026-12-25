# megolm/0 to-device messages on a real server (docs/protocol/megolm-0.md
# §3, §7): mga writes Megolm to mgb, who has a second device (a libtacky
# client of mgb beside the `tacky` one, its own store: test_two_devices'
# twin), and mga has one too. No gateway.
#
#   megolm-td-bare-jid        §3 the room key goes as <message/> to the bare
#                             JID (no body, <store/>), one <device/> per
#                             device of that user, the sending account's own
#                             other devices included (§7)
#   megolm-td-online-sibling  §3 mgb's second device, online, gets the key by
#                             the server's delivery to the bare JID (carbons)
#                             and reads the message; each device drops its
#                             sibling's envelope unread (no failure reported)
#   megolm-td-own-sibling     §7 mga's second device reads what mga wrote
#                             (its carbon), the key shared to it
#   megolm-td-offline-catchup §3 mgb's second device was offline: at its next
#                             sign-in its catch-up from the archive brings the
#                             room key and the events, in order, all read
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::testhelpers::megolm
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::megolm_td {
    variable A mga@example.local
    variable B mgb@example.local
    variable Twins {}
    variable Failed {}

    # A second libtacky device of ACC outside tacky's account table, with
    # a store of its own; it waits for its own item on its node.
    proc twin {acc} {
        variable Twins
        set u [jid username $acc]
        set name [namespace current]::twin[incr ::mg::Seq]
        set c [tacky_client $name -username $u -password ${u}pass -host [jid domain $acc] \
            -resource tw-[clock microseconds] -owner ::tacky \
            -core [tacky::xmpp::session::core_open] {*}[server_args]]
        lappend Twins $c
        catch {$c conn console_backlog 600}
        $c connect
        ::mg::waitUntil {[jid resource [$c cget -jid]] ne "" && [$c conn isReady]}
        twinPublished $c $acc
        return $c
    }
    proc twinDevice {c} {
        if {[catch {$c matrix own_keys} k] || ![dict exists $k device_id]} { return "" }
        dict get $k device_id
    }
    proc twinPublished {c acc} {
        ::mg::waitUntil {[twinDevice $c] ne ""}
        set dev [twinDevice $c]
        ::mg::waitUntil {[dict exists [::mg::deviceItems $acc $acc] $dev]}
        return $dev
    }
    proc twinRow {c chat body} {
        foreach r [$c message messagestore rows $chat] {
            if {[dict get $r kind] eq "message" && [dict get $r body] eq $body} { return $r }
        }
        return ""
    }

    proc up {} {
        variable A
        variable B
        variable Failed
        set Failed {}
        foreach acc [list $A $B] { ::mg::purge $acc }
        server_tacky
        foreach acc [list $A $B] { ::mg::account $acc }
        if {[tacky roster subscription -acc $A -jid $B] ne "both"} {
            server_befriend $A $B
        }
        server_resend_presence $A $B
        lappend ::test::megolm_td::Tags [tacky listen matrix <DecryptFailed> -acc $B \
            [list apply {{ev} { lappend ::test::megolm_td::Failed $ev }}]]
    }
    proc down {} {
        variable Twins
        foreach c $Twins { catch {$c destroy} }
        set Twins {}
        catch {foreach t $::test::megolm_td::Tags { tacky unlisten $t }}
        set ::test::megolm_td::Tags {}
        ::mg::down
    }
    variable Tags {}

    set common {
        -constraints {withServer megolm}
        -setup { ::test::megolm_td::up }
        -cleanup { ::test::megolm_td::down }
    }

    test megolm-td-bare-jid {§3, §7: mga's room key goes to mgb's bare JID and to its own, each a stored message with no body naming every device of that user, mga's other device included} \
        {*}$common -body {
            variable A
            variable B
            set a2 [twin $A]
            set a2dev [twinDevice $a2]
            set bdev [::mg::ownDevice $B]
            ::mg::on $A $B
            set text [::mg::say "the key"]
            [::mg::c $A] message send -chat $B -body $text
            ::mg::waitRow $B $A $text
            set tds [lmap t [::mg::toDeviceOut $A] { if {[dict get $t type] eq "m.room.encrypted"} { set t } else continue }]
            set toB [lmap t $tds { if {[dict get $t to] eq $B} { set t } else continue }]
            set toA [lmap t $tds { if {[dict get $t to] eq $A} { set t } else continue }]
            set bdevs [concat {*}[lmap t $toB { dict get $t devices }]]
            set adevs [concat {*}[lmap t $toA { dict get $t devices }]]
            list [llength [lmap t $tds { if {[string first / [dict get $t to]] >= 0} { set t } else continue }]] \
                [expr {$bdev in $bdevs}] [expr {$a2dev in $adevs}] \
                [lsort -unique [lmap t $tds { dict get $t stored }]] \
                [lsort -unique [lmap t $tds { dict get $t body }]] \
                [expr {[::mg::ownDevice $A] ni $adevs}]
        } -result {0 1 1 1 0 1}

    test megolm-td-online-sibling {§3: mgb's second device, online, gets the room key through the bare JID and reads mga's text; neither of mgb's devices reports a failure over its sibling's envelope} \
        {*}$common -body {
            variable A
            variable B
            variable Failed
            set b2 [twin $B]
            ::mg::on $A $B
            set text [::mg::say "both of you"]
            [::mg::c $A] message send -chat $B -body $text
            ::mg::waitRow $B $A $text
            ::mg::waitUntil {[twinRow $b2 $A $text] ne ""}
            set r2 [twinRow $b2 $A $text]
            ::mg::settle 1500
            list [dict get $r2 encryption] [dict get $r2 unreadable] \
                [lmap f $Failed { dict filter $f key -reason -text -jid }]
        } -result {matrix {} {}}

    test megolm-td-own-sibling {§7: mga's second device reads mga's own Megolm text (the carbon), its room key shared to it} \
        {*}$common -body {
            variable A
            variable B
            set a2 [twin $A]
            ::mg::on $A $B
            set text [::mg::say "for my other self"]
            [::mg::c $A] message send -chat $B -body $text
            ::mg::waitUntil {[twinRow $a2 $B $text] ne ""}
            set r [twinRow $a2 $B $text]
            list [dict get $r encryption] [dict get $r unreadable] [expr {[jid bare [dict get $r from_jid]] eq $A}]
        } -result {matrix {} 1}

    # notOpenfire: Openfire 5.1.2 archives only messages with a
    # <body/> (its monitoring plugin's ArchiveInterceptor) and its
    # rig's offline store is off (with_openfire.sh), so the bodiless
    # to-device room key never reaches a session that was away.
    test megolm-td-offline-catchup {§3: mgb's second device, known to mga but offline while mga writes three texts, finds the room key and the events at its catch-up from the archive, in order, every one read} \
        {*}$common -constraints {withServer megolm notPlainOpenfire} -body {
            variable A
            variable B
            set b2 [twin $B]
            set b2dev [twinDevice $b2]
            $b2 disconnect
            ::mg::settle 1500
            ::mg::on $A $B
            set texts [lmap n {1 2 3} { ::mg::say "away $n" }]
            foreach t $texts {
                [::mg::c $A] message send -chat $B -body $t
                ::mg::waitRow $B $A $t
            }
            set keyed [expr {$b2dev in [concat {*}[lmap t [::mg::toDeviceOut $A] { dict get $t devices }]]}]
            $b2 connect
            if {[catch {::mg::waitUntil {[llength [lmap t $texts { if {[twinRow $b2 $A $t] ne ""} { set t } else continue }]] == 3} 40000} err]} {
                error "$err; keyed $keyed; b2's rows [lmap r [$b2 message messagestore rows $A] { dict filter $r key body encryption unreadable kind }]; b2 wire [lmap f [lrange [$b2 conn console 1] end-30 end] { if {[string match <message* [dict get $f xml]]} { string range [dict get $f xml] 0 400 } else continue }]"
            }
            set rows [lmap t $texts { twinRow $b2 $A $t }]
            set stamps [lmap r $rows { dict get $r timestamp }]
            list $keyed [lsort -unique [lmap r $rows { dict get $r encryption }]] \
                [lsort -unique [lmap r $rows { dict get $r unreadable }]] \
                [expr {$stamps eq [lsort -integer $stamps]}]
        } -result {1 matrix {{}} 1}
}

namespace delete ::test::megolm_td
cleanupTests
