# visit.tcl DIR plain|split N -- open the installation with this tree's
# library as a host does, let it catch up, then have everybody write to
# everybody. What it held before its links came up, after the catch-up and
# at the end: snap-N-{shut,caught,end}.tcl; what it asked the archives:
# log-N.tcl; what was found: facts-N.tcl, {name value} in order.
source [file join [file dirname [info script]] server.tcl]
source [file join [file dirname [info script]] .. peers.tcl]
lassign $::UPG_ARGV DIR TIER N
set ::FACTS {}
proc fact {name value} { lappend ::FACTS $name $value; puts "$name = [string range $value 0 200]" }
proc probe {name script} {
    if {[catch {uplevel #0 $script} e]} { set e "ERR $e" }
    fact $name $e
}
world_load $DIR
peer_load $DIR
fact library [expr {[info exists env(LIBTACKY_DESCRIBE)] ? $env(LIBTACKY_DESCRIBE) : "?"}]
if {[catch {
    world_backend $DIR
    if {$TIER eq "split"} { tacky storage unlock -key [string repeat 1 32] -mainKey [string repeat 2 32] }
    foreach acc $::ACCS { [client_of $acc] configure -enabled 1 }
} e o]} {
    fact opened "ERR $e ([dict getdef $o -errorcode ""])"
    write_tcl [file join $DIR facts-$N.tcl] $::FACTS
    exit 0
}
fact opened [tacky storage status]
fact accounts [lsort [tacky account list]]
update
write_tcl [file join $DIR snap-$N-shut.tcl] [world_snapshot]

# ---- the catch-up ---------------------------------------------------------------
set ::LOG {}
world_up $::ACCS 6000
foreach {room accs} [list $::HALL [list $::JUL $::ROM] $::ORCHARD [list $::JUL $::ROM $::BEN] $::CRYPT [list $::JUL $::MER $::NUR]] {
    set by {}
    foreach acc $accs {
        if {$acc in [dict getdef $::Joins $room {}]} continue
        lappend by [jid username $acc]
        ask muc join -acc $acc -jid $room -nick [string totitle [jid username $acc]]
    }
    fact "joined by hand: [jid username $room]" $by
}
run 3000
write_tcl [file join $DIR log-$N.tcl] $::LOG
write_tcl [file join $DIR snap-$N-caught.tcl] [world_snapshot]

proc in_order {acc chat pattern count} {
    set seen {}
    foreach m [chat_rows $acc $chat] { if {[scan [body_of $m] $pattern i] == 1} { lappend seen $i } }
    set want {}
    for {set i 1} {$i <= $count} {incr i} { lappend want $i }
    if {$seen eq $want} { return whole }
    return "[llength $seen] rows, [llength [lsort -unique $seen]] different, [expr {[lsort -integer $seen] eq $seen ? "in order" : "out of order"}]; missing [lmap i $want { if {$i in $seen} continue; set i }]"
}
fact "walk: tybalt's 130 lines" [in_order $::JUL $::TYB "away %d" 130]
fact "walk: the hall's 70 lines" [in_order $::JUL $::HALL?join "hall away %d" 70]
fact "walk: asked" "[llength $::LOG] questions, [::tcl::mathop::+ 0 {*}[lmap l $::LOG { expr {[string is integer -strict [lindex $l 4]] ? [lindex $l 4] : 0} }]] lines served"
proc twice {} {
    set out {}
    foreach acc $::ACCS {
        foreach chat [concat $::ACCS $::TYB $::PAR $::LAE $::HALL?join $::ORCHARD?join $::CRYPT?join] {
            if {$chat eq $acc} continue
            set ids {}
            foreach m [chat_rows $acc $chat] {
                foreach f {server_id origin_id} {
                    set v [dict getdef $m $f ""]
                    if {$v ne ""} { dict incr ids $f:$v }
                }
            }
            dict for {k n} $ids { if {$n > 1} { lappend out "$acc $chat $k $n" } }
        }
    }
    return $out
}
fact "rows there twice" [twice]
proc unread_of {acc} {
    lmap e [lsort -command {apply {{a b} { string compare [dict get $a jid] [dict get $b jid] }}} [must chatlist get -acc $acc]] {
        if {[dict getdef $e unread 0] == 0 && ![dict getdef $e marked_unread 0]} continue
        string cat [jid username [dict get $e jid]] : [dict getdef $e unread 0] [expr {[dict getdef $e marked_unread 0] ? "+" : ""}]
    }
}
probe "unread: juliet" { unread_of $::JUL }
probe "unread: romeo" { unread_of $::ROM }

probe "romeo: what his store had failed to keep" {
    list [expr {[row_with $::ROM $::TYB "to romeo, the store failing"] ne ""}] \
        [expr {[row_with $::ROM $::HALL?join "in the hall, romeo's store failing"] ne ""}] \
        marks [expr {[llength [lsearch -all -inline [module_rows $::ROM message] lost_from*]]}]
}
probe "alerted" {
    set out {}
    foreach e $::Heard {
        if {[lindex $e 0] ne "notify" || [lindex $e 1] ne "<Notify>"} continue
        set d [lrange $e 2 end]
        dict incr out "[jid username [dict getdef $d -acc ""]]<[jid username [dict getdef $d -jid [dict getdef $d -chat ""]]]" [dict getdef $d -count 1]
    }
    set out
}
if {[dict exists $::Notes locked]} {
    probe "what came to the shut store" {
        lmap b [dict get $::Notes locked] {
            set n 0
            foreach chat [list $::TYB $::ROM $::HALL?join] { foreach m [chat_rows $::JUL $chat] { if {[body_of $m] eq $b} { incr n } } }
            set n
        }
    }
}

# ---- what waited ------------------------------------------------------------------------
if {[llength $::HeldKeys]} {
    foreach h $::HeldKeys { give {*}$h }
    set ::HeldKeys {}
    run 800
}
probe "megolm: the lines that waited for a key" {
    lmap m [chat_rows $::JUL $::NUR] {
        if {[dict getdef $m encryption ""] ne "matrix"} continue
        list [body_of $m] [dict getdef $m unreadable ""]
    }
}
probe "omemo: held as the app died, before its list is read" {
    list [expr {[row_with $::JUL $::PAR "paris, held as the app died"] ne ""}] held [expr {[llength [module_rows $::JUL omemo_held]] / 2}]
}
peer_publish paris4343 {legacy v2}
peer_publish laertes4646 {legacy v2}
lists_told $::PAR
lists_told $::LAE
run 1500
foreach {name who} [list "omemo: held as the app died, the list read" $::PAR "omemo: a row that waited" $::LAE] {
    probe $name { lmap m [chat_rows $::JUL $who] { list [body_of $m] [dict getdef $m unreadable ""] } }
}

# ---- a message each way in each encryption ----------------------------------------------
proc each_way {a b chatA chatB} {
    set out {}
    foreach {from to chat back} [list $a $b $chatA $chatB $b $a $chatB $chatA] {
        set body "visit $::N from [jid username $from]"
        lassign [ask message send -acc $from -chat $chat -body $body] st r
        if {$st ne "OK"} { lappend out "ERR $r"; continue }
        run 300
        set m [row_with $to $back $body]
        lappend out [expr {$m eq "" ? "not there: [body_of [lindex [chat_rows $to $back] end]]"
            : [string cat [dict getdef $m encryption ""] [expr {[dict getdef $m omemo_profiles ""] eq "" ? "" : ":[dict get $m omemo_profiles]"}]]}]
    }
    return $out
}
probe "each way: omemo 2" { each_way $::JUL $::ROM $::ROM $::JUL }
probe "each way: omemo 0.3" { each_way $::JUL $::BEN $::BEN $::JUL }
probe "each way: megolm" { each_way $::JUL $::MER $::MER $::JUL }
probe "each way: megolm, nurse" { each_way $::NUR $::JUL $::JUL $::NUR }
probe "each way: the hall" { each_way $::JUL $::ROM $::HALL?join $::HALL?join }
probe "each way: omemo room" { each_way $::JUL $::BEN $::ORCHARD?join $::ORCHARD?join }
probe "each way: megolm room" { each_way $::JUL $::MER $::CRYPT?join $::CRYPT?join }
probe "key exchanges anew (omemo)" {
    set n 0
    foreach s $::Wire { foreach e [xsearch $s encrypted] { foreach k [dict get [::xmpp::client::omemo::encFromNode $e] keys] { if {[dict get $k kex]} { incr n } } } }
    set n
}
probe "otr: after the start" {
    set st [must otr state -acc $::BEN -jid [full $::NUR]]
    list [dict get $st state] [dict get $st trust]
}
probe "otr: begun again, each way" {
    ask otr end -acc $::BEN -jid [full $::NUR]
    run 200
    must otr start -acc $::BEN -jid [full $::NUR]
    run 200
    ask otr accept -acc $::NUR -jid [full $::BEN]
    run 500
    set st [must otr state -acc $::BEN -jid [full $::NUR]]
    list [dict get $st state] [dict get $st trust] {*}[each_way $::BEN $::NUR [full $::NUR] [full $::BEN]]
}
probe "in the clear, each way" {
    line $::TYB "visit $::N from tybalt"
    must message send -acc $::JUL -chat $::TYB -body "visit $::N to tybalt"
    run 200
    list [expr {[row_with $::JUL $::TYB "visit $::N from tybalt"] ne ""}] [expr {[row_with $::JUL $::TYB "visit $::N to tybalt"] ne ""}]
}

# ---- what was there is worked on ------------------------------------------------------------
proc nth_own {acc chat words} {
    foreach m [chat_rows $acc $chat] { if {[string match "$words*" [body_of $m]]} { return [dict get $m id] } }
    error "no row $words"
}
probe "an old sealed line corrected, seen there" {
    must message edit -acc $::JUL -chat $::ROM -id [nth_own $::JUL $::ROM "sealed one"] -body "sealed one, visit $::N"
    run 300
    expr {[row_with $::ROM $::JUL "sealed one, visit $::N"] ne ""}
}
probe "an old megolm line corrected, seen there" {
    must message edit -acc $::JUL -chat $::MER -id [nth_own $::JUL $::MER "megolm one"] -body "megolm one, visit $::N"
    run 300
    expr {[row_with $::MER $::JUL "megolm one, visit $::N"] ne ""}
}
probe "an old line in the hall corrected, seen there" {
    must message edit -acc $::JUL -chat $::HALL?join -id [nth_own $::JUL $::HALL?join "juliet speaks"] -body "juliet speaks, visit $::N"
    run 300
    expr {[row_with $::ROM $::HALL?join "juliet speaks, visit $::N"] ne ""}
}
probe "last visit's line taken back, gone there" {
    if {$::N == 1} { set body "sealed three" } else { set body "visit [expr {$::N - 1}] from juliet" }
    must message retract -acc $::JUL -chat $::ROM -id [id_of $::JUL $::ROM $body]
    run 300
    set out {}
    foreach m [chat_rows $::ROM $::JUL] { if {[dict getdef $m retracted 0]} { lappend out [body_of $m] } }
    llength $out
}
probe "the sealed file read at the other end" {
    set url ""
    foreach m [chat_rows $::ROM $::JUL] {
        foreach a [dict getdef [dict getdef $m content {}] attachments {}] {
            if {[dict getdef $a name ""] eq "two.png"} { set url [dict get $a url] }
        }
    }
    if {$url eq ""} { error "no attachment" }
    must file download -acc $::ROM -url $url -auto 0 -from $::JUL
    string length [must file read -acc $::ROM -url $url]
}
probe "search finds an old line" { llength [dict getdef [must message search -acc $::JUL -query morrow] results [must message search -acc $::JUL -query morrow]] }
run 500
fact "rows there twice at the end" [twice]
write_tcl [file join $DIR snap-$N-end.tcl] [world_snapshot]
fact faults [lmap e $::Heard { if {![string match *Fault* [lindex $e 1]]} continue; lrange $e 0 5 }]
fact errors [lmap e $::Errors { lrange $e 0 1 }]
world_save $DIR
peer_save $DIR
write_tcl [file join $DIR errors-$N.tcl] $::Errors
write_tcl [file join $DIR facts-$N.tcl] $::FACTS
tacky destroy
exit 0
