# server.tcl -- the world an installation lives in, in one process: the
# servers of its five accounts, two contacts played by hand and three rooms.
# Every account has a real archive (XEP-0313, paged by RSM), so has every
# room, and each question asked of one is written down (::LOG), so two
# libraries opening the same installation can be compared by what they asked.
# PEP is the harness's (omemo_fake_server); what a publish changes is told to
# every account that is up.
#
# Only API every release since 1.4.0 has is used.
source [file join [file dirname [info script]] .. common.tcl]

set ::JUL juliet@capulet.lit
set ::ROM romeo@montague.lit
set ::BEN benvolio@montague.lit
set ::MER mercutio@verona.lit
set ::NUR nurse@capulet.lit
set ::ACCS [list $::JUL $::ROM $::BEN $::MER $::NUR]
set ::TYB tybalt@verona.lit
set ::PAR paris@verona.lit
set ::LAE laertes@verona.lit
set ::HALL    hall@rooms.capulet.lit
set ::ORCHARD orchard@rooms.capulet.lit
set ::CRYPT   crypt@rooms.capulet.lit
array set ::RES [list $::JUL balcony $::ROM garden $::BEN square $::MER street $::NUR kitchen]
proc full {acc} { return $acc/$::RES($acc) }

# What is kept between two runs, all of it in world.tcl of the installation.
set ::Keep {ArchiveOf RoomMembers RoomFeatures Subject Seq Blobs HeldKeys Notes}
set ::ArchiveOf {}      ;# owner -> {{id usec stanza} ...}, a room's or an account's
set ::RoomMembers {}
set ::RoomFeatures {}
set ::Subject {}
set ::Seq 0
set ::Blobs {}
set ::HeldKeys {}       ;# {account stanza}: what the server has not handed over yet
set ::Notes {}          ;# what the fixture itself remembers (ids, counts)
# The run's own.
set ::Up {}
set ::Occupants {}      ;# room -> {acc nick}
set ::Pres {}
set ::Joins {}
set ::Wire {}
set ::Errors {}
set ::LOG {}            ;# {account archive {what asked} rsm rows first last complete}
set ::PageBudget -1     ;# pages the archives still answer, -1 for no end
set ::Silent {}         ;# bare JIDs whose server answers no iq
set ::HoldKeysFrom {}   ;# {from to}: its Megolm key messages are held

proc world_save {dir} {
    srv_save $dir
    set f [open [file join $dir world.tcl] w]
    fconfigure $f -encoding utf-8
    foreach v $::Keep { puts $f [list set ::$v [set ::$v]] }
    close $f
}
proc world_load {dir} {
    srv_load $dir
    source -encoding utf-8 [file join $dir world.tcl]
}

# ---- archives ---------------------------------------------------------------

proc archive_add {owner stanza {at ""}} {
    if {$at eq ""} { set at [clock microseconds] }
    set id A[format %08d [incr ::Seq]]
    dict lappend ::ArchiveOf $owner [list $id $at $stanza]
    return $id
}
proc stamp_of {us} {
    return "[clock format [expr {$us / 1000000}] -format %Y-%m-%dT%H:%M:%S -gmt 1].[format %06d [expr {$us % 1000000}]]Z"
}
proc usec_of {stamp} {
    if {![regexp {^(\d+-\d+-\d+T\d+:\d+:\d+)(?:\.(\d+))?} $stamp - s frac]} { return 0 }
    expr {[clock scan $s -format %Y-%m-%dT%H:%M:%S -gmt 1] * 1000000 + [scan [string range ${frac}000000 0 5] %d]}
}
proc archive_answer {acc s owner} {
    set id [xsearch $s -get @id]
    set q [lindex [xsearch $s query -ns urn:xmpp:mam:2] 0]
    set from [expr {[xsearch $s -get @to] eq "" ? {} : [list -from [xsearch $s -get @to]]}]
    if {[xsearch $s -get @type] eq "get"} {
        return [list [j iq {*}$from -type result -id $id { j query -ns urn:xmpp:mam:2 }]]
    }
    set f {}
    xsearch $q x field -script fld { dict set f [xsearch $fld -get @var] [xsearch $fld value -gather body] }
    dict unset f FORM_TYPE
    set rsm {}
    foreach n {max after before index} {
        set node [lindex [xsearch $q set $n] 0]
        if {$node ne ""} { dict set rsm $n [xsearch $node -get body] }
    }
    if {$::PageBudget == 0} {
        lappend ::LOG [list $acc $owner $f $rsm unanswered "" "" ""]
        return {}
    }
    if {$::PageBudget > 0} { incr ::PageBudget -1 }
    set rows [lmap r [dict getdef $::ArchiveOf $owner {}] {
        lassign $r rid at st
        if {[dict exists $f with]} {
            set w [jid bare [lindex [dict get $f with] 0]]
            if {[jid bare [xsearch $st -get @from]] ne $w && [jid bare [xsearch $st -get @to]] ne $w} continue
        }
        if {[dict exists $f start] && $at < [usec_of [lindex [dict get $f start] 0]]} continue
        if {[dict exists $f end] && $at > [usec_of [lindex [dict get $f end] 0]]} continue
        if {[dict exists $f after-id] && [string compare $rid [lindex [dict get $f after-id] 0]] <= 0} continue
        if {[dict exists $f before-id] && [string compare $rid [lindex [dict get $f before-id] 0]] >= 0} continue
        if {[dict exists $f ids] && $rid ni [dict get $f ids]} continue
        set r
    }]
    set total [llength $rows]
    set max [expr {[dict getdef $rsm max ""] eq "" ? 50 : min(50, [dict get $rsm max])}]
    set complete true
    if {[dict exists $rsm before]} {
        set b [dict get $rsm before]
        if {$b ne ""} { set rows [lmap r $rows { if {[string compare [lindex $r 0] $b] >= 0} continue; set r }] }
        if {[llength $rows] > $max} { set complete false }
        set rows [expr {$max == 0 ? {} : [lrange $rows end-[expr {$max - 1}] end]}]
    } else {
        set a [dict getdef $rsm after ""]
        if {$a ne ""} { set rows [lmap r $rows { if {[string compare [lindex $r 0] $a] <= 0} continue; set r }] }
        if {[llength $rows] > $max} { set complete false }
        set rows [expr {$max == 0 ? {} : [lrange $rows 0 $max-1]}]
    }
    set qid [xsearch $q -get @queryid]
    set out {}
    foreach r $rows {
        lassign $r rid at st
        lappend out [j message {*}$from -to [full $acc] {
            j result -ns urn:xmpp:mam:2 -queryid $qid -id $rid {
                j forwarded -ns urn:xmpp:forward:0 {
                    j delay -ns urn:xmpp:delay -stamp [stamp_of $at]
                    j #as-is $st
                }
            }
        }]
    }
    set first [lindex $rows 0 0]
    set last [lindex $rows end 0]
    lappend ::LOG [list $acc $owner $f $rsm [llength $rows] $first $last $complete]
    lappend out [j iq {*}$from -type result -id $id {
        j fin -ns urn:xmpp:mam:2 -complete $complete {
            j set -ns http://jabber.org/protocol/rsm {
                if {$first ne ""} { j first -index 0 -body $first; j last -body $last }
                j count -body $total
            }
        }
    }]
    return $out
}

# ---- routing ------------------------------------------------------------------

proc give {acc stanza} {
    if {$acc ni $::Up} return
    if {[catch {[client_of $acc] conn feed $stanza} e o]} {
        upg_log "feed error ($acc): $e"
        lappend ::Errors [list $acc $e [dict getdef $o -errorinfo ""]]
    }
}
proc with_child {s node} {
    dict set s children [concat [dict get $s children] [list $node]]
    return $s
}
# (The one a contact played by hand put there itself goes first.)
proc with_sid {s by id} {
    dict set s children [lmap c [dict get $s children] {
        if {[dict getdef $c tag ""] eq "stanza-id"} continue
        set c
    }]
    with_child $s [j stanza-id -ns urn:xmpp:sid:0 -id $id -by $by]
}
proc stored {s} {
    if {[xsearch $s -get @type] in {error headline groupchat}} { return 0 }
    if {[llength [xsearch $s no-store -ns urn:xmpp:hints]]
            || [llength [xsearch $s no-permanent-store -ns urn:xmpp:hints]]} { return 0 }
    expr {[llength [xsearch $s body]] || [llength [xsearch $s store -ns urn:xmpp:hints]]
        || [llength [xsearch $s encrypted]] || [llength [xsearch $s event -ns https://ns.another.im/megolm/0]]}
}
# STANZA (its from stamped) to the bare or full JID of an account.
proc deliver {s {at ""}} {
    set bare [jid bare [xsearch $s -get @to]]
    set from [jid bare [xsearch $s -get @from]]
    set keep [stored $s]
    if {$keep && $from in $::ACCS} { archive_add $from $s $at }
    if {$bare ni $::ACCS} return
    if {[llength [xsearch $s to-device -ns https://ns.another.im/megolm/0]] && [list $from $bare] in $::HoldKeysFrom} {
        lappend ::HeldKeys [list $bare $s]
        return
    }
    if {$keep} { set s [with_sid $s $bare [archive_add $bare $s $at]] }
    give $bare $s
}
proc to_room {room s nick {at ""}} {
    dict set s attrs from $room/$nick
    dict set s attrs type groupchat
    set s [with_child $s [j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-$nick]]
    if {[llength [xsearch $s body]] || [llength [xsearch $s store -ns urn:xmpp:hints]]
            || [llength [xsearch $s encrypted]] || [llength [xsearch $s event -ns https://ns.another.im/megolm/0]]
            || [llength [xsearch $s reactions]] || [llength [xsearch $s retract]]} {
        set s [with_sid $s $room [archive_add $room $s $at]]
    }
    dict for {acc n} [dict getdef $::Occupants $room {}] {
        dict set s attrs to [full $acc]
        give $acc $s
    }
}
proc occ_presence {room nick acc to {self 0} {type ""}} {
    set real [expr {"muc_nonanonymous" in [dict get $::RoomFeatures $room]}]
    set aff [dict getdef [dict get $::RoomMembers $room] $acc none]
    set role [expr {$type ne "" ? "none" : $aff eq "owner" ? "moderator" : "participant"}]
    j presence -from $room/$nick -to $to {*}[expr {$type eq "" ? {} : [list -type $type]}] {
        j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-$nick
        j x -ns http://jabber.org/protocol/muc#user {
            if {$real || $self} {
                j item -role $role -affiliation $aff -jid [expr {$acc in $::ACCS ? [full $acc] : "$acc/x"}]
            } else { j item -role $role -affiliation $aff }
            if {$self} { j status -code 110; if {$real} { j status -code 100 } }
        }
    }
}
proc presence_out {acc s} {
    set to [xsearch $s -get @to]
    set type [xsearch $s -get @type]
    if {$to eq ""} {
        dict set s attrs from [full $acc]
        dict set ::Pres $acc [expr {$type eq "unavailable" ? "" : $s}]
        foreach o $::Up {
            set c $s; dict set c attrs to [full $o]
            give $o $c
            if {$o ne $acc && $type eq "" && [dict getdef $::Pres $o ""] ne ""} {
                set c [dict get $::Pres $o]; dict set c attrs to [full $acc]
                give $acc $c
            }
        }
        if {$type eq "" && $acc eq $::JUL} { give $acc [j presence -from $::TYB/phone -to [full $acc]] }
        return
    }
    set room [jid bare $to]
    if {![dict exists $::RoomMembers $room]} return
    set nick [jid resource $to]
    if {$type eq "unavailable"} {
        dict unset ::Occupants $room $acc
        give $acc [occ_presence $room $nick $acc [full $acc] 1 unavailable]
        dict for {o n} [dict getdef $::Occupants $room {}] {
            give $o [occ_presence $room $nick $acc [full $o] 0 unavailable]
        }
        return
    }
    dict lappend ::Joins $room $acc
    if {$room eq $::HALL} { give $acc [occ_presence $room Tybalt $::TYB [full $acc]] }
    dict for {o n} [dict getdef $::Occupants $room {}] {
        if {$o eq $acc} continue
        give $acc [occ_presence $room $n $o [full $acc]]
        give $o [occ_presence $room $nick $acc [full $o]]
    }
    dict set ::Occupants $room $acc $nick
    give $acc [occ_presence $room $nick $acc [full $acc] 1]
    give $acc [j message -from $room -to [full $acc] -type groupchat {
        j subject -body [dict getdef $::Subject $room ""]
    }]
}

proc result {acc s {payload ""}} {
    set to [xsearch $s -get @to]
    give $acc [j iq {*}[expr {$to eq "" ? {} : [list -from $to]}] -type result -id [xsearch $s -get @id] {
        if {$payload ne ""} { j #as-is $payload }
    }]
}
proc info_of {identities features} {
    j query -ns http://jabber.org/protocol/disco#info {
        foreach {cat type name} $identities { j identity -category $cat -type $type -name $name }
        foreach f $features { j feature -var $f }
    }
}
proc iq_out {acc s} {
    set to [xsearch $s -get @to]
    set type [xsearch $s -get @type]
    set bare [expr {$to eq "" ? $acc : [jid bare $to]}]
    if {$to ne "" && [jid resource $to] ne "" && $bare in $::ACCS} {
        dict set s attrs from [full $acc]
        if {$bare in $::Up} { give $bare $s; return }
    }
    if {$type ni {get set} || $bare in $::Silent} return
    if {[llength [xsearch $s query -ns urn:xmpp:mam:2]]} {
        foreach a [archive_answer $acc $s $bare] { give $acc $a }
        return
    }
    set info [expr {[llength [xsearch $s query -ns http://jabber.org/protocol/disco#info]]
        && [xsearch $s query -get @node] eq ""}]
    set dom [jid domain $acc]
    if {[dict exists $::RoomMembers $bare]} {
        if {$info} {
            result $acc $s [info_of [list conference text [string totitle [jid username $bare]]] [dict get $::RoomFeatures $bare]]
            return
        }
        if {[llength [xsearch $s query -ns http://jabber.org/protocol/muc#admin]] && $type eq "get"} {
            set want [xsearch $s query item -get @affiliation]
            result $acc $s [j query -ns http://jabber.org/protocol/muc#admin {
                dict for {m a} [dict get $::RoomMembers $bare] { if {$a eq $want} { j item -affiliation $a -jid $m } }
            }]
            return
        }
        if {[llength [xsearch $s ping -ns urn:xmpp:ping]] || $type eq "set"} { result $acc $s; return }
    }
    if {$to eq "rooms.capulet.lit" && $info} {
        result $acc $s [info_of {conference text Rooms} {http://jabber.org/protocol/muc}]
        return
    }
    if {$to eq "upload.$dom"} {
        if {$info} {
            result $acc $s [info_of {store file Upload} {urn:xmpp:http:upload:0}]
        } else {
            set n [incr ::Seq]
            set name [xsearch $s request -get @filename]
            result $acc $s [j slot -ns urn:xmpp:http:upload:0 {
                j put -url https://upload.$dom/put/$n/$name
                j get -url https://upload.$dom/get/$n/$name
            }]
        }
        return
    }
    if {$to eq $dom && [llength [xsearch $s query -ns http://jabber.org/protocol/disco#items]]} {
        result $acc $s [j query -ns http://jabber.org/protocol/disco#items {
            j item -jid upload.$dom
            j item -jid rooms.capulet.lit
        }]
        return
    }
    if {$info && ($to eq "" || $to eq $dom || $bare eq $acc)} {
        result $acc $s [info_of {pubsub pep {} server im {}} {
            http://jabber.org/protocol/pubsub#publish-options http://jabber.org/protocol/pubsub#publish
            http://jabber.org/protocol/pubsub#access-whitelist http://jabber.org/protocol/pubsub#auto-create
            http://jabber.org/protocol/pubsub#multi-items http://jabber.org/protocol/pubsub#config-node-max
            urn:xmpp:mam:2 urn:xmpp:mam:2#extended urn:xmpp:carbons:2 urn:xmpp:sid:0}]
        return
    }
    set r [upg_reply $s $acc]
    if {$r ne ""} { give $acc $r }
    # What a publish changed, told to all who are up.
    set pub [lindex [xsearch $s pubsub publish] 0]
    if {$type eq "set" && $pub ne "" && [xsearch $r -get @type] eq "result"} {
        pep_tell $acc [xsearch $pub -get @node] [xsearch $pub item]
    }
}
proc pep_tell {owner node items} {
    foreach o $::Up {
        give $o [j message -from $owner -to [full $o] -type headline {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node $node { foreach i $items { j #as-is $i } }
            }
        }]
    }
}
# Owner's OMEMO device lists as the server has them, told anew.
proc lists_told {owner} {
    foreach p {legacy v2} {
        set node [::xmpp::client::omemo::devicesNode $p]
        set item [::srv item $owner $node current]
        if {$item ne ""} { pep_tell $owner $node [list [j item -id current { j #as-is $item }]] }
    }
}
proc message_out {acc s} {
    if {[xsearch $s -get @to] eq ""} { dict set s attrs to $acc }
    dict set s attrs from [full $acc]
    set bare [jid bare [xsearch $s -get @to]]
    if {[dict exists $::RoomMembers $bare]} {
        if {[xsearch $s -get @type] eq "groupchat" && [dict exists $::Occupants $bare $acc]} {
            lappend ::Wire $s
            to_room $bare $s [dict get $::Occupants $bare $acc]
        }
        return
    }
    lappend ::Wire $s
    deliver $s
}

# What the clients wrote, carried until nothing more comes.
proc pump {{rounds 200}} {
    set moved 1
    for {set i 0} {$i < $rounds && $moved} {incr i} {
        update
        set moved 0
        foreach acc $::Up {
            set c [client_of $acc]
            set written [$c conn get_written]
            $c conn clear
            set msgs {}
            foreach s $written {
                set moved 1
                switch -- [dict get $s tag] {
                    iq       { iq_out $acc $s }
                    message  { message_out $acc $s; lappend msgs $s }
                    presence { presence_out $acc $s }
                }
            }
            if {[llength $msgs]} { catch {$c conn fire_acked $msgs} }
        }
        update
    }
}
# Carried for MS milliseconds, and until quiet.
proc run {{ms 300}} {
    set end [expr {[clock milliseconds] + $ms}]
    while {[clock milliseconds] < $end} {
        pump
        after 15 {set ::_w 1}; vwait ::_w
    }
    pump
}
# A request of the library's, and its answer: {OK value} or {ERR words}.
proc ask {args} {
    set ::_ask pending
    if {[catch {
        tacky {*}$args -command {apply {{r} {set ::_ask [list OK $r]}}} \
            -onerror {apply {{e} {set ::_ask [list ERR $e]}}}
    } e]} { return [list ERR $e] }
    for {set i 0} {$i < 400 && $::_ask eq "pending"} {incr i} {
        pump
        if {$::_ask ne "pending"} break
        after 10 {set ::_w 1}; vwait ::_w
    }
    if {$::_ask eq "pending"} { return [list ERR "no answer"] }
    return $::_ask
}
proc must {args} {
    lassign [ask {*}$args] st r
    if {$st ne "OK"} { error "[lrange $args 0 5]: $r" }
    return $r
}

# The host's part of a file's way (backend -transfer host).
proc on_transfer {ev} {
    after idle [list apply {{ev} {
        set tok [dict get $ev -id]
        set url [dict get $ev -url]
        if {[dict get $ev -method] eq "PUT"} {
            set f [open [dict get $ev -path] rb]; set b [read $f]; close $f
            dict set ::Blobs [string map {/put/ /get/} $url] [binary encode base64 $b]
            tacky file transfer_done -id $tok -status 201 -error ""
        } elseif {[dict exists $::Blobs $url]} {
            set f [open [dict get $ev -path] wb]
            puts -nonewline $f [binary decode base64 [dict get $::Blobs $url]]; close $f
            tacky file transfer_done -id $tok -status 200 -error ""
        } else { tacky file transfer_done -id $tok -status 404 -error "" }
    }} $ev]
}

proc world_backend {dir} {
    mockconn::install
    foreach d {config data cache} { file mkdir [file join $dir $d] }
    tacky_driver create ::tacky -media-backend remote -transient 0 -transfer host \
        -config-dir [file join $dir config] -data-dir [file join $dir data] -cache-dir [file join $dir cache]
    set ::Heard {}
    oo::objdefine ::tacky method emit {module event args} {
        lappend ::Heard [list $module $event {*}$args]
        next $module $event {*}$args
    }
    tacky listen file <Transfer> on_transfer
}
proc world_up {accs {ms 4000}} {
    foreach acc $accs {
        set c [client_of $acc]
        # The row too, as `account enable` has it without its dial: a request
        # over HTTP is refused for an account that is off.
        set a [set [info object namespace ::tacky]::Backend]
        [$a account cget -store] commit [list [::tacky::core::storage::op_account_settings \
            [$a account Id $acc] -enabled 1]]
        $c configure -enabled 1
        $c conn configure -bound-jid [full $acc]
        lappend ::Up $acc
        $c conn fire_ready 0
    }
    run $ms
}
# The links drop: nothing written after it goes anywhere.
proc world_cut {accs} {
    foreach acc $accs {
        set ::Up [lsearch -all -inline -not -exact $::Up $acc]
        foreach room [dict keys $::Occupants] { dict unset ::Occupants $room $acc }
        dict unset ::Pres $acc
        [client_of $acc] conn fire_interrupted "the link is gone"
        [client_of $acc] conn clear
    }
    update
}

# A line of a contact played by hand, to juliet (or to ::LineTo).
set ::LineTo $::JUL
proc line {from body args} {
    set id t[incr ::Seq]
    deliver [j message -from $from -to $::LineTo -type chat -id $id {
        if {$body ne ""} { j body -body $body }
        j origin-id -ns urn:xmpp:sid:0 -id $id
        foreach n $args { j #as-is $n }
        j store -ns urn:xmpp:hints
    }]
    return $id
}
proc room_line {body args} {
    set id t[incr ::Seq]
    to_room $::HALL [j message -id $id {
        if {$body ne ""} { j body -body $body }
        j origin-id -ns urn:xmpp:sid:0 -id $id
        foreach n $args { j #as-is $n }
    }] Tybalt
    return $id
}

# ---- what the installation holds --------------------------------------------------

proc chat_rows {acc chat} {
    lassign [ask message history -acc $acc -chat $chat -limit 1000] st rows
    if {$st ne "OK"} { return [list [dict create id ERR error $rows]] }
    return $rows
}
proc body_of {m} { dict getdef [dict getdef $m content {}] body "" }
proc row_with {acc chat body} {
    foreach m [chat_rows $acc $chat] { if {[body_of $m] eq $body} { return $m } }
    return ""
}
proc id_of {acc chat body} {
    set m [row_with $acc $chat $body]
    if {$m eq ""} { error "no row \"$body\" in $chat of $acc" }
    return [dict get $m id]
}
# Every row of a database, by table.
proc dump_db {db} {
    set out {}
    foreach t [$db eval {SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'
                         AND name NOT LIKE '%_fts%' ORDER BY name}] {
        set rows {}
        catch {
            $db eval "SELECT * FROM \"$t\"" r {
                set d {}
                foreach c $r(*) { dict set d $c $r($c) }
                lappend rows $d
            }
        }
        dict set out $t [lsort $rows]
    }
    return $out
}
proc world_snapshot {} {
    set out {}
    dict set out storage [tacky storage status]
    foreach acc $::ACCS {
        set a {}
        lassign [ask chatlist get -acc $acc] st list
        dict set a chatlist $list
        set chats [concat $::ACCS $::TYB $::PAR $::LAE $::HALL?join $::ORCHARD?join $::CRYPT?join [lmap e $list { dict get $e jid }]]
        set msgs {}
        foreach chat [lsort -unique $chats] {
            if {$chat eq $acc} continue
            set rows [chat_rows $acc $chat]
            if {[llength $rows]} { dict set msgs $chat $rows }
        }
        dict set a messages $msgs
        dict set a calls [ask calls history -acc $acc -limit 100]
        dict set a pins [ask chats shared_pins -acc $acc -jid $::TYB]
        dict set a sync [ask sync list -acc $acc -ns org.example.host]
        dict set a otr [ask otr state -acc $acc -jid [expr {$acc eq $::JUL ? [full $::NUR] : [full $::JUL]}]]
        dict set a matrix [ask matrix state -acc $acc -jid $::MER]
        foreach j [list $::ROM $::BEN $::JUL $::ORCHARD?join] {
            dict set a omemo.$j [ask omemo trust_list -acc $acc -jid $j]
            dict set a enabled.$j [ask omemo is_enabled -acc $acc -jid $j]
        }
        dict set a device [ask omemo device_id -acc $acc]
        dict set a fingerprint [ask omemo own_fingerprint -acc $acc]
        dict set a otr_fingerprint [ask otr fingerprint -acc $acc]
        dict set a matrix_keys [ask matrix own_keys -acc $acc]
        dict set a roster [ask roster get -acc $acc]
        dict set a revisions [lmap m [dict getdef $msgs $::TYB {}] {
            if {![string is true -strict [dict getdef $m edited 0]]} continue
            ask message revisions -acc $acc -chat $::TYB -id [dict get $m id]
        }]
        dict set a raw [dump_db [[[client_of $acc] store] db]]
        dict set out $acc $a
    }
    return $out
}
proc write_tcl {path v} {
    set f [open $path w]; fconfigure $f -encoding utf-8; puts $f $v; close $f
}
proc read_tcl {path} {
    set f [open $path r]; fconfigure $f -encoding utf-8; set v [read $f]; close $f
    return $v
}

# The store fails for whatever comes while SCRIPT runs: a file locked for a
# moment, as another process's backup locks it.
proc store_fails {script} {
    if {"reconcile.real" ni [info class methods ::tacky_messagestore -private]} {
        mock_rename ::tacky_messagestore reconcile reconcile.real
        mock_proc ::tacky_messagestore reconcile {chat sid args} {
            if {$::StoreFails} { error "database is locked" }
            $self reconcile.real $chat $sid {*}$args
        }
    }
    set ::StoreFails 1
    try { uplevel 1 $script; update idletasks; update } finally { set ::StoreFails 0 }
}
set ::StoreFails 0
# The rows of module_state the installation keeps under MODULE, by key.
proc module_rows {acc module} {
    set c [client_of $acc]
    set id [$c account_id]
    [[$c store] db] eval {SELECT key, CAST(value AS TEXT) FROM module_state WHERE account_id = $id AND module = $module ORDER BY key}
}
