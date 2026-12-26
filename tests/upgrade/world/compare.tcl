# compare.tcl facts DIR ...        the visits' facts side by side, a column a visit
# compare.tcl rows FILE_A FILE_B   two snapshots: every message, chat, state and
#                                  row of the store that is not the same
# compare.tcl asked DIR N          what visit N asked the archives, a line each
# compare.tcl judge OLD NEW N      visit N of store NEW (opened by the new tree)
#                                  held to visit N of OLD, a copy of the same
#                                  store opened by the old one: PASS|FAIL a line
proc read_tcl {path} {
    set f [open $path r]; fconfigure $f -encoding utf-8; set v [read $f]; close $f
    return $v
}
fconfigure stdout -encoding utf-8
proc short {s {n 150}} {
    set s [string map {\n \\n} $s]
    expr {[string length $s] > $n ? "[string range $s 0 $n-1]..." : $s}
}

proc facts {dirs} {
    foreach dir $dirs {
        puts "== [file tail $dir]"
        set files [lsort -dictionary [glob -nocomplain [file join $dir facts-*.tcl]]]
        set names {}
        set all {}
        foreach f $files {
            set d [read_tcl $f]
            dict set all $f $d
            foreach {n -} $d { if {$n ni $names} { lappend names $n } }
        }
        foreach n $names {
            set vals [lmap f $files { dict getdef [dict get $all $f] $n - }]
            if {[llength [lsort -unique $vals]] == 1} {
                puts "  = $n: [short [lindex $vals 0] 200]"
            } else {
                puts "  * $n:"
                set i 0
                foreach v $vals { puts "      [incr i]: [short $v 260]" }
            }
        }
    }
}

proc by_id {rows key} {
    set out {}
    foreach r $rows { dict set out [dict getdef $r $key ""] $r }
    return $out
}
proc cmp_dicts {what a b} {
    set out {}
    foreach k [lsort -unique [concat [dict keys $a] [dict keys $b]]] {
        set x [dict getdef $a $k <none>]; set y [dict getdef $b $k <none>]
        # A column or a field the other version has, at its default.
        if {$x eq "<none>" && $y in {{} 0 idle} || $y eq "<none>" && $x in {{} 0 idle}} continue
        if {$x ne $y} { lappend out "$k: [short $x 90] -> [short $y 90]" }
    }
    if {[llength $out]} { puts "  $what: [join $out {; }]" }
}
proc cmp_rows {what key a b} {
    set a [by_id $a $key]; set b [by_id $b $key]
    dict for {k r} $a {
        if {![dict exists $b $k]} { puts "  $what GONE: [short $r 300]"; continue }
        if {[dict get $b $k] ne $r} { cmp_dicts "$what $k" $r [dict get $b $k] }
    }
    dict for {k r} $b { if {![dict exists $a $k]} { puts "  $what NEW: [short $r 300]" } }
}
# A table's rows, by what does not change when a row's value does.
proc row_key {t r} {
    set k {}
    foreach c {account_id module key chat_jid jid node timestamp id stanza_id fingerprint peer from_jid emoji version ts reader device} {
        if {[dict exists $r $c] && !($c in {ts} && $t ne "x")} { lappend k $c=[dict get $r $c] }
    }
    return [join $k ,]
}
proc rows {fa fb} {
    set a [read_tcl $fa]; set b [read_tcl $fb]
    if {[dict get $a storage] ne [dict get $b storage]} { puts "storage: [dict get $a storage] -> [dict get $b storage]" }
    foreach acc [dict keys $a *@*] {
        puts "-- $acc"
        set x [dict get $a $acc]; set y [dict get $b $acc]
        cmp_rows chatlist jid [dict get $x chatlist] [dict get $y chatlist]
        foreach chat [lsort -unique [concat [dict keys [dict get $x messages]] [dict keys [dict get $y messages]]]] {
            cmp_rows "message $chat" id [dict getdef [dict get $x messages] $chat {}] [dict getdef [dict get $y messages] $chat {}]
        }
        foreach k [lsort -unique [concat [dict keys $x] [dict keys $y]]] {
            if {$k in {chatlist messages raw}} continue
            if {[dict getdef $x $k ""] ne [dict getdef $y $k ""]} {
                puts "  $k: [short [dict getdef $x $k <none>] 400]\n      -> [short [dict getdef $y $k <none>] 400]"
            }
        }
        # (Each account has a store file of its own.)
        set rx [dict get $x raw]; set ry [dict get $y raw]
        foreach t [lsort -unique [concat [dict keys $rx] [dict keys $ry]]] {
            if {![dict exists $ry $t]} { puts "  table $t GONE"; continue }
            if {![dict exists $rx $t]} { puts "  table $t NEW ([llength [dict get $ry $t]] rows)"; continue }
            set ka {}; foreach r [dict get $rx $t] { dict set ka [row_key $t $r] $r }
            set kb {}; foreach r [dict get $ry $t] { dict set kb [row_key $t $r] $r }
            set n 0
            dict for {k r} $ka {
                if {[incr n] > 4000} { puts "  table $t: more"; break }
                if {![dict exists $kb $k]} { puts "  table $t GONE: [short $r 260]"; continue }
                if {[dict get $kb $k] ne $r} { cmp_dicts "table $t \[[short $k 120]\]" $r [dict get $kb $k] }
            }
            set n 0
            dict for {k r} $kb {
                if {[dict exists $ka $k]} continue
                if {[incr n] > 4000} { puts "  table $t: more"; break }
                puts "  table $t NEW: [short $r 260]"
            }
        }
    }
}
proc asked {dir n} {
    foreach l [read_tcl [file join $dir log-$n.tcl]] {
        lassign $l acc owner f rsm rows first last complete
        puts "[lindex [split $acc @] 0] -> [expr {$owner eq $acc ? "own" : $owner}] {$f} {$rsm}: $rows $first..$last $complete"
    }
}
# The rows of the store in $file, by account, table and key.
proc raw_keys {file} {
    set out {}
    set d [read_tcl $file]
    foreach acc [dict keys $d *@*] {
        dict for {t rows} [dict get $d $acc raw] {
            foreach r $rows { dict set out "$acc $t [row_key $t $r]" $r }
        }
    }
    return $out
}
# Those that were there before visit $n and are not once it has opened it.
proc gone {dir n} {
    set last [expr {$n == 1 ? "0" : "[expr {$n - 1}]-end"}]
    set before [raw_keys [file join $dir snap-$last.tcl]]
    set after [raw_keys [file join $dir snap-$n-shut.tcl]]
    lmap k [dict keys $before] { if {[dict exists $after $k]} continue; set k }
}
proc say {ok what {detail ""}} {
    if {!$ok} { incr ::bad }
    puts "[expr {$ok ? "PASS" : "FAIL"}] $what[expr {$ok || $detail eq "" ? "" : ": $detail"}]"
}
# A question as another run asks it again: its times are the run's own.
proc question {l} {
    lassign $l acc owner f rsm
    list $acc $owner [lsort [lmap {q v} $f { expr {$q in {start end} ? $q : "$q $v"} }]]
}
proc judge {old new n} {
    set ::bad 0
    set a [read_tcl [file join $old facts-$n.tcl]]; set b [read_tcl [file join $new facts-$n.tcl]]
    foreach k [lsort -unique [concat [dict keys $a] [dict keys $b]]] {
        # (Which library it is; and how much was asked, told below.)
        if {$k in {library {walk: asked}}} continue
        set x [dict getdef $a $k <none>]; set y [dict getdef $b $k <none>]
        # (Whose alerts came first is the clock's: each {who number}.)
        if {$k eq "alerted" && [llength $x] % 2 == 0 && [llength $y] % 2 == 0} {
            set x [lsort -stride 2 $x]
            set y [lsort -stride 2 $y]
        }
        say [expr {$x eq $y}] "visit $n, $k" "old [short $x 300], new [short $y 300]"
    }
    set was [gone $old $n]
    set more [lmap k [gone $new $n] { if {$k in $was} continue; set k }]
    say [expr {![llength $more]}] "visit $n, no row gone that the old version keeps" \
        "[llength $more]: [short [lrange $more 0 5] 600]"
    set count {}
    foreach {dir by} [list $old -1 $new 1] {
        foreach l [read_tcl [file join $dir log-$n.tcl]] { dict incr count [question $l] $by }
    }
    set extra {}
    dict for {k by} $count { if {$by > 0} { lappend extra "$k +$by" } }
    say [expr {![llength $extra]}] "visit $n, no archive asked more than by the old version" [join $extra "; "]
    exit [expr {$::bad > 0}]
}
switch -- [lindex $argv 0] {
    judge { judge {*}[lrange $argv 1 3] }
    facts { facts [lrange $argv 1 end] }
    rows  { rows {*}[lrange $argv 1 2] }
    asked { asked {*}[lrange $argv 1 2] }
}
