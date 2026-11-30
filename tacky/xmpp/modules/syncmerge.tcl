# tacky_syncmerge - the merge of the sync store's well-known keys
# (docs/protocol/sync-0.md section 4.1): what the store does instead of last
# writer wins when two versions of one of them meet and the newer one was
# written without the other in view, so neither is lost.
#
# Only the keys the one-time move writes (section 7.2) and which carry
# parts that can be told apart:
#
#   workspaces        per workspace by its own `ts`; a removal (`removed`)
#                     no older than a workspace drops it; `gone` united,
#                     the newest stamp per key; the switch (`enabled`) as
#                     the newer `enabled_ts` set it; the order of the value
#                     with the newer stamps, a workspace only the other has
#                     after the one it follows there. Exact whatever either
#                     writer saw: every part carries its stamp.
#   pins/<chat>       the union by message `id`: the newer list in its
#                     order, a pin only the older has after the pin it
#                     follows there. A pin the newer list dropped knowingly
#                     cannot be told from one it never saw, so this is only
#                     used where the newer never saw the older.
#   chatstyle,        per field: the newer value's fields, and the fields
#   chatstyle/<chat>  only the older one sets (the image is one field).
#
# Every other key (a draft, style-publish, a host's own) is last writer
# wins: one value, nothing to merge. Values are the hosts' JSON, read
# without their types lost: a value is cut into its top-level members as
# written (Members), and only the stamps and ids are parsed, so a member
# this version does not know goes through as it came.

namespace eval ::tacky_syncmerge {}

# The merge rule of a key: workspaces, pins, style, or "" for last writer
# wins.
proc ::tacky_syncmerge::rule {ns key} {
    if {$ns ne "shared"} { return "" }
    switch -glob -- $key {
        workspaces  { return workspaces }
        pins/*      { return pins }
        chatstyle   -
        chatstyle/* { return style }
        default     { return "" }
    }
}

# The value merging $older into $newer under $rule; an error when either is
# not the JSON its key holds.
proc ::tacky_syncmerge::merge {rule newer older} {
    switch -- $rule {
        workspaces { Workspaces $newer $older }
        pins       { Pins $newer $older }
        style      { Style $newer $older }
        default    { error "no merge for $rule" }
    }
}

# -- the values, cut as written ------------------------------------------------

# {object|array members} of JSON $text: an object's {key raw ...} (the key
# decoded, its value as written), an array's {raw ...}. An error for text
# that is not one JSON object or array.
proc ::tacky_syncmerge::Members {text} {
    ::tacky::core::json::parse $text
    set text [string trim $text " \t\r\n"]
    switch -- [string index $text 0] {
        "\{" { set kind object }
        "\[" { set kind array }
        default { error "not a JSON object or array" }
    }
    set segs {}
    set n [string length $text]
    set depth 0
    set start 1
    # Only the quotes, the brackets and the commas matter: a run of
    # anything else is skipped at once.
    set i 1
    while {$i < $n - 1} {
        if {![regexp -start $i -indices {[\"\[\]\{\},]} $text at]} break
        set i [lindex $at 0]
        if {$i >= $n - 1} break
        switch -- [string index $text $i] {
            "\"" {
                set i [StringEnd $text $i]
            }
            "\{" - "\[" { incr depth }
            "\}" - "\]" { incr depth -1 }
            "," {
                if {$depth == 0} {
                    lappend segs [string trim [string range $text $start [expr {$i - 1}]] " \t\r\n"]
                    set start [expr {$i + 1}]
                }
            }
        }
        incr i
    }
    set last [string trim [string range $text $start [expr {$n - 2}]] " \t\r\n"]
    if {$last ne "" || [llength $segs]} { lappend segs $last }
    if {$kind eq "array"} { return [list array $segs] }
    set out {}
    foreach s $segs {
        set e [StringEnd $s 0]
        set k [::tacky::core::json::parse [string range $s 0 $e]]
        set rest [string trimleft [string range $s [expr {$e + 1}] end] " \t\r\n"]
        # A repeated key keeps its last value, as the parser has it.
        dict set out $k [string trimleft [string range $rest 1 end] " \t\r\n"]
    }
    list object $out
}

# The index of the quote closing the JSON string opened at $i.
proc ::tacky_syncmerge::StringEnd {text i} {
    incr i
    while {1} {
        if {![regexp -start $i -indices {[\"\\]} $text at]} { error "an unclosed string" }
        set i [lindex $at 0]
        if {[string index $text $i] eq "\\"} {
            incr i 2
            continue
        }
        return $i
    }
}

proc ::tacky_syncmerge::Object {text} {
    lassign [Members $text] kind m
    if {$kind ne "object"} { error "not a JSON object" }
    return $m
}

proc ::tacky_syncmerge::Array {text} {
    lassign [Members $text] kind m
    if {$kind ne "array"} { error "not a JSON array" }
    return $m
}

proc ::tacky_syncmerge::Write {members} {
    ::tacky::core::json::object {*}$members
}

# A member of an object element parsed ("" when absent or not a string).
proc ::tacky_syncmerge::Str {members key} {
    if {![dict exists $members $key]} { return "" }
    set raw [dict get $members $key]
    if {[string index $raw 0] ne "\""} { return "" }
    ::tacky::core::json::parse $raw
}

# A stamp member as a number (0 when absent or not one), as a host's
# Number(x) || 0 reads it.
proc ::tacky_syncmerge::Stamp {members key} {
    if {![dict exists $members $key]} { return 0 }
    set v [dict get $members $key]
    if {[string is entier -strict $v]} { return $v }
    if {[string is double -strict $v]} { return [expr {entier($v)}] }
    return 0
}

# The ids $second has and $first lacks put in after the id each follows in
# $second (at the front for one that follows none), $first's order kept.
proc ::tacky_syncmerge::Order {first second keep} {
    set order {}
    foreach id $first { if {$id in $keep && $id ni $order} { lappend order $id } }
    set prev ""
    foreach id $second {
        if {$id in $keep && $id ni $order} {
            set at [expr {$prev eq "" ? 0 : [lsearch -exact $order $prev] + 1}]
            set order [linsert $order $at $id]
        }
        if {$id in $order} { set prev $id }
    }
    return $order
}

# -- the rules -----------------------------------------------------------------

proc ::tacky_syncmerge::Style {newer older} {
    set n [Object $newer]
    set o [Object $older]
    Write [dict merge $o $n]
}

proc ::tacky_syncmerge::Pins {newer older} {
    set byId {}
    set lists {}
    foreach text [list $newer $older] {
        set ids {}
        foreach raw [Array $text] {
            if {[catch {Object $raw} m]} continue
            set id [Str $m id]
            if {$id eq "" || [dict exists $byId $id]} {
                if {$id ne ""} { lappend ids $id }
                continue
            }
            dict set byId $id $raw
            lappend ids $id
        }
        lappend lists $ids
    }
    lassign $lists first second
    set order [Order $first $second [dict keys $byId]]
    ::tacky::core::json::array {*}[lmap id $order { dict get $byId $id }]
}

# The newest stamp a workspaces value carries (its switch, a workspace, a
# removal, a gone key).
proc ::tacky_syncmerge::WsStamp {m} {
    set top [Stamp $m enabled_ts]
    foreach list {workspaces removed gone} {
        if {![dict exists $m $list] || [catch {Array [dict get $m $list]} items]} continue
        foreach raw $items {
            if {[catch {Object $raw} r]} continue
            set ts [Stamp $r ts]
            if {$ts > $top} { set top $ts }
        }
    }
    return $top
}

# {id {raw ts} ...} in order of the objects of array member $list, keyed by
# member $idKey; the newer stamp kept for an id seen twice.
proc ::tacky_syncmerge::WsItems {m list idKey} {
    set out {}
    if {![dict exists $m $list] || [catch {Array [dict get $m $list]} items]} { return {} }
    foreach raw $items {
        if {[catch {Object $raw} r]} continue
        set id [Str $r $idKey]
        if {$id eq ""} continue
        set ts [Stamp $r ts]
        if {[dict exists $out $id] && [lindex [dict get $out $id] 1] >= $ts} continue
        dict set out $id [list $raw $ts]
    }
    return $out
}

proc ::tacky_syncmerge::Workspaces {newer older} {
    set a [Object $newer]
    set b [Object $older]
    # The value with the newer stamps leads (its order, its other members).
    if {[WsStamp $b] > [WsStamp $a]} {
        set first $b
        set second $a
    } else {
        set first $a
        set second $b
    }
    set removed [WsItems $second removed id]
    dict for {id rt} [WsItems $first removed id] {
        if {![dict exists $removed $id] || [lindex [dict get $removed $id] 1] < [lindex $rt 1]} {
            dict set removed $id $rt
        }
    }
    set gone [WsItems $second gone key]
    dict for {k gt} [WsItems $first gone key] {
        if {![dict exists $gone $k] || [lindex [dict get $gone $k] 1] < [lindex $gt 1]} {
            dict set gone $k $gt
        }
    }
    set w1 [WsItems $first workspaces id]
    set w2 [WsItems $second workspaces id]
    set keep {}
    foreach id [concat [dict keys $w1] [dict keys $w2]] {
        if {[dict exists $keep $id]} continue
        set x [dict getdef $w1 $id ""]
        set y [dict getdef $w2 $id ""]
        if {$x eq ""} {
            set w $y
        } elseif {$y eq "" || [lindex $y 1] <= [lindex $x 1]} {
            set w $x
        } else {
            set w $y
        }
        # Removed no older than this version of it: gone.
        if {[dict exists $removed $id] && [lindex [dict get $removed $id] 1] >= [lindex $w 1]} continue
        dict set keep $id $w
        dict unset removed $id
    }
    set order [Order [dict keys $w1] [dict keys $w2] [dict keys $keep]]
    # The members either has, the leading value's over the other's.
    set out [dict merge $second $first]
    dict unset out enabled
    dict unset out enabled_ts
    set ea [Stamp $first enabled_ts]
    set eb [Stamp $second enabled_ts]
    set sw [expr {$eb > $ea ? $second : $first}]
    if {[Stamp $sw enabled_ts] > 0} {
        if {[dict exists $sw enabled]} { dict set out enabled [dict get $sw enabled] }
        dict set out enabled_ts [dict get $sw enabled_ts]
    } elseif {[dict exists $sw enabled]} {
        dict set out enabled [dict get $sw enabled]
    }
    dict set out workspaces [::tacky::core::json::array {*}[lmap id $order { lindex [dict get $keep $id] 0 }]]
    dict set out removed [::tacky::core::json::array {*}[lmap id [lsort [dict keys $removed]] {
        lindex [dict get $removed $id] 0
    }]]
    dict set out gone [::tacky::core::json::array {*}[lmap k [lsort [dict keys $gone]] {
        lindex [dict get $gone $k] 0
    }]]
    Write $out
}
