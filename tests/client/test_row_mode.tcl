# What a waiting row of ours goes under when its turn comes (message.tcl
# RetrySend): by its stamp, by what the chat is now, and by what it carries.
# Every cell of that table, as {what leaves, or the row's status} and the
# stamp the row has after.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

namespace eval ::mode {
    variable acc user@test.example.com
    variable BOB bob@example.com
    variable Now clear
    variable Sealed ""
    variable N 0
    variable Keyed "aesgcm://up.example/a.png#[string repeat 0a 12][string repeat 1b 32]"
}
set common [tacky_env -mock conn -account $::mode::acc]

# The chat as it is NOW, each question of it answered by hand:
#   clear     nothing asks for encryption
#   must      nothing goes there in the clear
#   on        encryption is on since the row was written
#   openpgp   the user set it to OpenPGP
#   none      OMEMO by default, the contact shown to have none
proc ::mode::with {now body} {
    variable Now $now; variable BOB
    $::_client setting set -key openpgp.chat.$BOB -value [expr {$now eq "openpgp"}]
    set mocks {
        ::tacky_message_sealing mustEncrypt {chat} { expr {$::mode::Now eq "must"} }
        ::tacky_message_sealing encryptsNow {chat oid} { expr {$::mode::Now eq "on"} }
        ::tacky_message_sealing as {encMode method args} {
            set ::mode::Sealed $encMode
            list [expr {$encMode eq "openpgp" ? [j openpgp -ns urn:xmpp:openpgp:0] : [j encrypted -ns urn:xmpp:omemo:2]}]
        }
        ::tacky_omemo DefaultPlaintext {chat} { expr {$::mode::Now eq "none"} }
        ::tacky_omemo AskBeforeClear {chat} { return 0 }
    }
    foreach {type name - -} $mocks { mock_rename $type $name $name.real }
    foreach {type name argl code} $mocks { mock_proc $type $name $argl $code }
    try { uplevel 1 $body } finally {
        foreach {type name - -} $mocks {
            mock_rename $type $name {}
            mock_rename $type $name.real $name
        }
    }
}

# A pending row stamped ENC that carries CONTENT (text, a file up in the clear,
# a link with its key), its turn come: what left, and its stamp after.
proc ::mode::turn {enc content} {
    variable BOB; variable acc; variable Keyed; variable N; variable Sealed ""
    set m $::_client
    set oid row-[incr N]
    set url [dict get [dict create text "" file https://up.example/a.png key $Keyed] $content]
    $m message messagestore store [list [dict create timestamp [tacky::clock microseconds] chat_jid $BOB \
        from_jid $acc body [expr {$url eq "" ? "words" : $url}] server_id "" own_id $oid origin_id $oid \
        encryption $enc server_status pending \
        attachments [if {$url ne ""} {list [dict create url $url name a.png size 5 mime image/png type image path ""]}]]]
    $m conn clear
    $m message RetrySend [$m message messagestore rowByOwnId $BOB $oid]
    set left [lmap s [$m conn get_written] { if {[dict get $s tag] ne "message"} continue; set s }]
    set row [$m message messagestore rowByOwnId $BOB $oid]
    if {![llength $left]} {
        set how [dict get $row server_status]
        # A row left waiting would hold the next one.
        if {$how eq "pending"} { $m message messagestore deleteRows $BOB [list [row_id $acc $BOB [dict get $row timestamp]]] }
    } else { set how [expr {$Sealed ne "" ? "sent-$Sealed" : "sent-clear"}] }
    list $how [dict get $row encryption]
}

foreach {now cells} {
    clear {
        {} text: sent-clear {}
        {} file: sent-clear {}
        {} key: sent-clear {}
        omemo text: sent-omemo omemo
        omemo file: sent-omemo omemo
        omemo key: sent-omemo omemo
        openpgp text: sent-openpgp openpgp
        openpgp file: sent-openpgp openpgp
        openpgp key: sent-openpgp openpgp
        mls text: failed mls
        mls file: failed mls
        mls key: failed mls
    }
    must {
        {} text: sent-omemo omemo
        {} file: sent-omemo omemo
        {} key: sent-omemo omemo
        omemo text: sent-omemo omemo
        omemo file: sent-omemo omemo
        omemo key: sent-omemo omemo
        openpgp text: sent-openpgp openpgp
        openpgp file: sent-openpgp openpgp
        openpgp key: sent-openpgp openpgp
        mls text: failed omemo
        mls file: failed omemo
        mls key: failed omemo
    }
    on {
        {} text: sent-omemo omemo
        {} file: failed {}
        {} key: sent-omemo omemo
        omemo text: sent-omemo omemo
        omemo file: sent-omemo omemo
        omemo key: sent-omemo omemo
        openpgp text: sent-openpgp openpgp
        openpgp file: sent-openpgp openpgp
        openpgp key: sent-openpgp openpgp
        mls text: failed omemo
        mls file: failed mls
        mls key: failed omemo
    }
    openpgp {
        {} text: sent-openpgp openpgp
        {} file: failed {}
        {} key: sent-openpgp openpgp
        omemo text: sent-openpgp openpgp
        omemo file: sent-openpgp openpgp
        omemo key: sent-openpgp openpgp
        openpgp text: sent-openpgp openpgp
        openpgp file: sent-openpgp openpgp
        openpgp key: sent-openpgp openpgp
        mls text: failed mls
        mls file: failed mls
        mls key: failed mls
    }
    none {
        {} text: sent-clear {}
        {} file: sent-clear {}
        {} key: sent-clear {}
        omemo text: sent-clear {}
        omemo file: sent-clear {}
        omemo key: failed omemo
        openpgp text: sent-openpgp openpgp
        openpgp file: sent-openpgp openpgp
        openpgp key: sent-openpgp openpgp
        mls text: failed mls
        mls file: failed mls
        mls key: failed mls
    }
} {
    test row-mode-$now "rows of each stamp with each content, their turn come in a chat that is `$now`" {*}$common \
        -body [string map [list @NOW@ $now] {
            ::mode::with @NOW@ {
                set out {}
                foreach enc {"" omemo openpgp mls} {
                    foreach content {text file key} { lappend out "[list $enc $content]: [::mode::turn $enc $content]" }
                }
                join $out \n
            }
        }] -result [join [lmap l [split [string trim $cells] \n] { string trim $l }] \n]
}

# Every way a row's stamp changes: `sealing stamp`, a correction of ours, and the two
# modules whose rows are their own. A stamp set anywhere else would be a way down to
# the clear that nobody named.
test row-mode-one-place-stamps "the stamp of a row changes in one place, and falls to the clear for a named reason alone" {*}$common -body {
    set root [file join [file dirname [::tcltest::testsDirectory]] tacky xmpp]
    if {![file isdirectory $root]} { set root [file join [file dirname [info script]] .. .. tacky xmpp] }
    set out {}
    set dirs [list $root]
    while {[llength $dirs]} {
        set dirs [lassign $dirs d]
        lappend dirs {*}[glob -nocomplain -type d -directory $d *]
        foreach f [glob -nocomplain -type f -directory $d *.tcl] {
            set fd [open $f]; fconfigure $fd -encoding utf-8
            if {[regexp {tore setEncryption } [read $fd]]} { lappend out [file tail $f] }
            close $fd
        }
    }
    set s [list $::_client message sealing stamp $::mode::BOB 1]
    list [lsort $out] [catch {{*}$s "" pending}] [catch {{*}$s "" pending -down because}] \
        [catch {{*}$s omemo pending -down user}] [catch {{*}$s "" pending -down user}]
} -result {{changes.tcl deltachat.tcl sealing.tcl sendqueue.tcl} 1 1 1 0}

cleanupTests
