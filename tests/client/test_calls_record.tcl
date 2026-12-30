# The record of a call (record.tcl): its table of fields against the code.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set record_dir [file join [file dirname [file normalize [info script]]] .. .. tacky xmpp calls]
set record_table {}
foreach v [info vars ::tacky_calls_record::FIELDS] { set record_table [set $v] }

# field -> the files that write it, by the code; a field named by a variable
# is looked for in the words of the loop or the switch that names it.
proc record_writers {} {
    set out {}
    foreach file [glob [file join $::record_dir *.tcl]] {
        set part [file rootname [file tail $file]]
        set text [readFile $file]
        if {![regexp -line {^tacky::type tacky_calls(_\w+)? \{} $text] || $part eq "groupcall"} continue
        foreach line [split $text \n] {
            if {[regexp {^\s*#} $line]} continue
            foreach {- - name} [regexp -all -inline {\$record (set|unset|add) \$(?:sid|ours|opts\(-sid\)) (\w+)} $line] {
                dict set out $name $part 1
            }
            if {[regexp {foreach \w+ \{([\w ]+)\} \{ \$record set \$sid \$} $line -> names]} {
                foreach name $names { dict set out $name $part 1 }
            }
        }
    }
    return $out
}

test record-fields-are-told-once {every field of a call is in the table once, with its value in a new call and what it says} -body {
    set names [lmap f $::record_table { lindex $f 0 }]
    list [expr {[llength $names] > 100}] [expr {[llength $names] == [llength [lsort -unique $names]]}] \
        [lmap f $::record_table { if {[llength $f] == 5 && [lindex $f 3] in {kept pc -} && [lindex $f 4] ne ""} continue; lindex $f 0 }]
} -result {1 1 {}}

test record-every-writer-is-in-the-table {whoever writes a field is named by it, and no field is written that the table has not} -body {
    set told {}
    foreach f $::record_table { dict set told [lindex $f 0] [lindex $f 2] }
    set out {}
    dict for {name parts} [record_writers] {
        if {![dict exists $told $name]} { lappend out "$name: not in the table"; continue }
        foreach part [dict keys $parts] {
            if {$part ni [dict get $told $name]} { lappend out "$name: $part writes it" }
        }
    }
    set out
} -result {}

test record-the-table-names-no-writer-too-many {who is named as a field's writer has its name in his code} -body {
    set out {}
    foreach f $::record_table {
        foreach part [lindex $f 2] {
            set code [lmap l [split [readFile [file join $::record_dir $part.tcl]] \n] { if {[regexp {^\s*#} $l]} continue; set l }]
            if {![regexp "\\m[lindex $f 0]\\M" [join $code \n]]} { lappend out "[lindex $f 0]: $part does not" }
        }
    }
    set out
} -result {}

test record-again-keeps-what-is-kept {a direct start given up: the call is as a new one of ours to the account, but for these fields, and is one try further} \
    {*}[tacky_env -mock conn -capture-emit 1 -backend-client {
        -host test.example.com -port 5222 -username user -password pass -resource res -owner ::tacky
    } -bound-jid user@test.example.com/res] -body {
        set calls [lsearch -inline [c.calls record info vars] *::Calls]
        c.calls record new s peer@example.com/phone out connecting video_local 1
        set new [dict get [set $calls] s]
        # Every field written to but the ones it has to be right in.
        dict for {name value} $new {
            if {$name ni {peer initiator state video_local direct_try}} { dict set $calls s $name "old $name" }
        }
        c.calls record again s
        set again [dict get [set $calls] s]
        dict unset $calls s
        list [dict get $again peer] [dict get $again initiator] [dict get $again state] [dict get $again video_local] \
            [dict get $again direct_try] \
            [lsort [lmap {name value} $again { if {$value ne "old $name"} continue; set name }]] \
            [lmap {name value} $again {
                if {$value eq "old $name" || $value eq [dict get $new $name]
                    || $name in {peer state direct_try}} continue
                set name
            }]
    } -result {peer@example.com 1 proposed 1 1 {audio_muted direct_refused gateway had_video held mute_due peer_ringing sas_cert sas_cert_fp sas_nonce screen video_muted vsource} {}}

test record-emptied-empties-what-goes-with-the-pc {the peer connection closed: these fields are as in a new call, and no other is touched} \
    {*}[tacky_env -mock conn -capture-emit 1 -backend-client {
        -host test.example.com -port 5222 -username user -password pass -resource res -owner ::tacky
    } -bound-jid user@test.example.com/res] -body {
        set calls [lsearch -inline [c.calls record info vars] *::Calls]
        c.calls record new s peer@example.com/phone out active video_local 1
        set new [dict get [set $calls] s]
        dict for {name value} $new { dict set $calls s $name "old $name" }
        c.calls record emptied s
        set now [dict get [set $calls] s]
        dict unset $calls s
        set touched [lmap {name value} $now { if {$value eq "old $name"} continue; set name }]
        list [lsort $touched] [lmap name $touched { if {[dict get $now $name] eq [dict get $new $name]} continue; set name }] \
            [dict size $now]
    } -result [list {pc peer_screen peer_screen_track screen_preview share share_name share_track track vrecv vsend vtrack} {} \
        [llength [lsearch -all -not -index 1 -exact $record_table absent]]]

test record-a-late-write-makes-no-call {a field written once the call is over: no record comes of it} \
    {*}[tacky_env -mock conn -capture-emit 1 -backend-client {
        -host test.example.com -port 5222 -username user -password pass -resource res -owner ::tacky
    } -bound-jid user@test.example.com/res] -body {
        c.calls record new s peer@example.com out proposed
        c.calls record set s held 1
        set held [c.calls record get s held]
        c.calls record drop s
        c.calls record set s held 0
        c.calls record set s contents audio removed 1
        c.calls record add s held_rtcp x
        c.calls record unset s warned
        list $held [c.calls record sids] [c.calls record count]
    } -result {1 {} 0}

test record-timers-are-told {every timer a part arms is in TIMERS, every one there is armed by somebody, and none is asked for or called off by another name} -body {
    set armed {}
    set named {}
    foreach file [glob [file join $record_dir *.tcl]] {
        if {[file tail $file] in {groupcall.tcl record.tcl}} continue
        foreach line [split [readFile $file] \n] {
            if {[regexp {^\s*#} $line]} continue
            if {[regexp {\$record timer \$\w+ (\w+)(\[)?} $line -> name more]} { dict set armed $name[expr {$more eq "" ? "" : "*"}] 1 }
            foreach {- name} [regexp -all -inline {\$record (?:untimer|timed) \$\w+ (\w+)} $line] { dict set named $name 1 }
        }
    }
    set told [lmap t [set [lindex [info vars ::tacky_calls_record::TIMERS] 0]] { lindex $t 0 }]
    list [expr {[lsort [dict keys $armed]] eq [lsort $told]}] [expr {[llength $told] > 8}] \
        [lmap name [dict keys $named] { if {$name in $told} continue; set name }] [expr {[dict size $named] > 6}]
} -result {1 1 {} 1}

test calls-what-other-files-ask-is-listed {the list at the head of calls.tcl of what other files ask of it, beside the commands, names every such word, and no other} -body {
    set tacky [file normalize [file join $::record_dir .. ..]]
    set calls [readFile [file join $::record_dir calls.tcl]]
    set commands [lmap {- name} [regexp -all -inline -line {^    tackymethod (\w+)} $calls] { set name }]
    set asked {}
    foreach file [split [string trim [exec find $tacky -name *.tcl]] \n] {
        if {[string match */xmpp/calls/* $file] && [file tail $file] ne "groupcall.tcl"} continue
        set words {\$client calls ([A-Za-z_]\w*)}
        if {[file tail $file] eq "client.tcl"} { set words {\$calls ([A-Za-z_]\w*)} }
        foreach line [split [readFile $file] \n] {
            if {[regexp {^\s*#} $line]} continue
            foreach {- name} [regexp -all -inline $words $line] {
                if {$name ni $commands} { dict set asked $name 1 }
            }
        }
    }
    regexp {# What other files ask.*?\n(#   the client.*?)\n#?\n} $calls -> list
    set listed {}
    foreach line [split $list \n] {
        regsub {^#   \S.*?(?:  +|$)} $line {} line
        lappend listed {*}[string trimleft $line "# "]
    }
    set listed [lsort -unique $listed]
    list [lmap name [dict keys $asked] { if {$name in $listed} continue; set name }] \
        [lmap name $listed { if {[dict exists $asked $name]} continue; set name }] [expr {[dict size $asked] > 30}]
} -result {{} {} 1}

cleanupTests
