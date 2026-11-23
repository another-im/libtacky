# XEP-0284 Shared XML Editing (0.1.4, Deferred): the record model, pure
# procs over a document dict (since 1.3.0-rc2, for whiteboard.tcl). No
# session, no client, no store: a document goes in by name (upvar) and
# edits come out as <new/>, <set/> and <remove/> nodes.
#
# The rules are the XEP's and, where the XEP leaves a choice, what Psi's
# Iris does (src/xmpp/xmpp-im/jingle-sxe-document.cpp, 2026), so a
# document edited by both converges on both:
#   - a record per node (element, attr, text, comment, processing
#     instruction), its rid never reused in a session, a removed one
#     remembered (`removed`) so its <new/> coming again is ignored;
#   - siblings ordered by primary-weight, ties by the secondary weight
#     (the rids compared character by character, the shorter first);
#   - a record whose parent is gone or no element is removed with its
#     subtree (an orphan), at the root only one element (the one whose rid
#     sorts last wins), per element one attribute of a name (likewise);
#   - a <set/> carries the version it makes: one that is not the record's
#     next (a conflict) puts every field back to version (v - 1), and the
#     record's version moves on by one either way; while a state is
#     imported a <set/>'s version is taken as it stands (history);
#   - a <remove/> of a record with children queues <remove/>s for them
#     (the XEP's rule for the receiver), sent with the next batch;
#   - character data over CHDATA_CHUNK is split into a <new/> and appending
#     <set replacefrom replacen='0'/>s; in a snapshot the chunks carry the
#     record's final version.
#
# Bounds (the wire is a peer's, ROBOTS.md rule 6): at most MAX_RECORDS
# live records, MAX_DEPTH element levels, MAX_CHDATA characters of one
# record's data (a picture in a data: URI), MAX_CHARS of all the data of a
# document, MAX_NAME characters of a name and MAX_RID of a rid,
# MAX_HISTORY versions kept per record (an older version asked back is
# the oldest kept); a <new/> past one is dropped as
# if never sent, a <set/> growing data past MAX_CHDATA or the document's
# past MAX_CHARS is dropped. A move (a <set/> of parent) that would put
# the moved element or anything under it past MAX_DEPTH keeps the old
# parent, as one that would make a record its own ancestor does, so no
# element is ever deeper than MAX_DEPTH and parents never form a cycle.
# Only a move that makes an element deeper walks what is under it, at
# most to the levels it may gain, and the moves of one payload walk at
# most MAX_WALK elements together (past that such a move keeps its old
# parent too).
# History keeps the data of older versions only within
# MAX_HISTORY_RECORD_CHARS a record and MAX_HISTORY_CHARS a document
# (older versions past it keep their other fields, a revert to one of them
# leaving the data as it is), and the store's form keeps no history at
# all. At most MAX_REMOVED removed rids are remembered (the newest).
#
# A document dict:
#   records  rid -> {type T parent P weight W ns NS name N chdata C
#                    version V states {V fields ...}}
#            (fields: {parent P weight W ns NS name N chdata C}; for a
#            processing instruction name is the target, chdata the data)
#   kids     parent rid ("" for the document) -> {rid 1 ...}
#   removed  rid -> 1, the newest MAX_REMOVED
#   prolog   the document's prolog text, never parsed
#   importing 0|1
#   queue    edits waiting to be sent (nodes)
#   touched  rid -> 1 for every record added, changed or removed since
#            sxe::take_touched last emptied it
#   prefix, counter   our rids are PREFIX.COUNTER (base 36), as Iris's
#   count, chars      the live records, all their data's characters
#   hchars            the characters of data kept in older versions
#
# Public procs:
#   sxe::new ?prefix?                      -> an empty document dict
#   sxe::apply docVar parentNode           -> applies the <new/>, <set/>,
#                                             <remove/> children of
#                                             parentNode (a <state/>)
#   sxe::begin_import docVar prolog        -> empties it for a state
#   sxe::end_import docVar
#   sxe::snapshot doc                      -> the edits that rebuild it,
#                                             parents first (a <state/>'s
#                                             children)
#   sxe::take_queue docVar                 -> the queued edits, emptied
#   sxe::take_touched docVar               -> the touched rids, emptied
#   sxe::new_rid docVar                    -> a fresh rid of ours
#   sxe::local_new docVar type fields ?rid?
#                                          -> the rid of a record made here
#                                             (its edits queued), "" refused;
#                                             fields: parent weight ns name
#                                             chdata
#   sxe::local_set docVar rid changes      -> queues a <set/> (changes:
#                                             parent, weight, chdata)
#   sxe::local_remove docVar rid           -> queues <remove/>s
#   sxe::children doc rid                  -> the child rids in order
#                                             (attributes left out)
#   sxe::attrs doc rid                     -> {rid ...} of its attributes
#   sxe::root doc                          -> the root element's rid or ""
#   sxe::get doc rid ?field?               -> a record (or one field)
#   sxe::depth doc rid                     -> element levels above it
#   sxe::height doc rid                    -> element levels below it
#   sxe::weight_after doc parent before    -> the primary-weight a new
#                                             child before `before` ("" =
#                                             last) takes
#   sxe::encode_prolog text / decode_prolog uri
#   sxe::serialize doc / deserialize text   -> for the store
#   sxe::valid_name s / valid_ncname s

namespace eval sxe {
    variable NS urn:xmpp:sxe:0
    variable TYPES {element attr text comment processinginstruction}
    variable MAX_RECORDS 50000
    variable MAX_DEPTH 32
    variable MAX_CHDATA 4194304
    variable MAX_CHARS 33554432
    variable MAX_NAME 256
    variable MAX_RID 128
    variable MAX_HISTORY 32
    variable MAX_HISTORY_RECORD_CHARS 65536
    variable MAX_HISTORY_CHARS 4194304
    variable MAX_REMOVED 8192
    # Elements a payload's moves may walk to check depth (sxe::apply).
    variable MAX_WALK 65536
    variable MAX_PROLOG 65536
    variable CHDATA_CHUNK 8192
}

proc sxe::new {{prefix ""}} {
    if {$prefix eq ""} { set prefix [sxe::RandomPrefix] }
    dict create records {} kids {} removed {} prolog "" importing 0 queue {} \
        touched {} prefix $prefix counter 0 count 0 chars 0 hchars 0 walked 0
}

proc sxe::RandomPrefix {} {
    if {[catch {binary encode hex [::tacky::omemo::random 6]} hex]} {
        set hex [format %06x%06x [expr {int(rand() * 0xffffff)}] [expr {[clock clicks] & 0xffffff}]]
    }
    return $hex
}

# --- names, weights, rids ----------------------------------------------

# A conservative NCName: a letter or _ first, then letters, digits, _ - .
# (Iris's isValidNCName; a peer's name never reaches the serializer
# unchecked).
proc sxe::valid_ncname {s} {
    variable MAX_NAME
    expr {[string length $s] <= $MAX_NAME
        && [regexp {^[[:alpha:]_][[:alnum:]_.\-]*$} $s]}
}

proc sxe::valid_name {s} {
    set parts [split $s :]
    if {[llength $parts] == 1} { return [sxe::valid_ncname $s] }
    if {[llength $parts] != 2} { return 0 }
    expr {[sxe::valid_ncname [lindex $parts 0]] && [sxe::valid_ncname [lindex $parts 1]]}
}

proc sxe::valid_rid {s} {
    variable MAX_RID
    expr {$s ne "" && [string length $s] <= $MAX_RID && ![regexp {[\x00-\x20<>&"']} $s]}
}

proc sxe::ParseWeight {v} {
    if {[string is double -strict $v] && ![catch {expr {double($v)}} d]
            && $d == $d && abs($d) != Inf} {
        return $d
    }
    return 0.0
}

# A weight written as Iris writes one (QString::number 'g', shortest): an
# integral value without ".0".
proc sxe::FormatWeight {w} {
    if {$w == floor($w) && abs($w) < 1e15} { return [format %lld [expr {entier($w)}]] }
    return [expr {double($w)}]
}

# XEP-0284's secondary weight: the first differing character decides,
# the shorter of two equal prefixes first.
proc sxe::SecondaryLess {a b} {
    expr {[string compare $a $b] < 0}
}

proc sxe::Less {doc a b} {
    set wa [dict get $doc records $a weight]
    set wb [dict get $doc records $b weight]
    if {$wa != $wb} { return [expr {$wa < $wb}] }
    sxe::SecondaryLess $a $b
}

proc sxe::Compare {doc a b} {
    if {[sxe::Less $doc $a $b]} { return -1 }
    if {[sxe::Less $doc $b $a]} { return 1 }
    return 0
}

proc sxe::new_rid {docVar} {
    upvar 1 $docVar doc
    while 1 {
        dict incr doc counter
        set rid "[dict get $doc prefix].[sxe::Base36 [dict get $doc counter]]"
        if {![dict exists $doc records $rid] && ![dict exists $doc removed $rid]} { return $rid }
    }
}

proc sxe::Base36 {n} {
    set digits 0123456789abcdefghijklmnopqrstuvwxyz
    if {$n == 0} { return 0 }
    set out ""
    while {$n > 0} {
        set out [string index $digits [expr {$n % 36}]]$out
        set n [expr {$n / 36}]
    }
    return $out
}

# --- reading -----------------------------------------------------------

proc sxe::get {doc rid {field ""}} {
    if {![dict exists $doc records $rid]} { return "" }
    if {$field eq ""} { return [dict get $doc records $rid] }
    dict get $doc records $rid $field
}

proc sxe::root {doc} {
    if {![dict exists $doc kids ""]} { return "" }
    foreach rid [dict keys [dict get $doc kids ""]] {
        if {[dict get $doc records $rid type] eq "element"} { return $rid }
    }
    return ""
}

# Child rids of $rid in document order, attributes left out.
proc sxe::children {doc rid} {
    if {![dict exists $doc kids $rid]} { return {} }
    set out {}
    foreach k [dict keys [dict get $doc kids $rid]] {
        if {[dict get $doc records $k type] ne "attr"} { lappend out $k }
    }
    lsort -command [list sxe::Compare $doc] $out
}

proc sxe::attrs {doc rid} {
    if {![dict exists $doc kids $rid]} { return {} }
    set out {}
    foreach k [dict keys [dict get $doc kids $rid]] {
        if {[dict get $doc records $k type] eq "attr"} { lappend out $k }
    }
    lsort -command [list sxe::Compare $doc] $out
}

proc sxe::depth {doc rid} {
    variable MAX_RECORDS
    set n 0
    set p [dict get $doc records $rid parent]
    while {$p ne "" && [dict exists $doc records $p]} {
        # Parents form no cycle (ApplySet); the guard is for a store's
        # broken form alone.
        if {[incr n] > $MAX_RECORDS} break
        set p [dict get $doc records $p parent]
    }
    return $n
}

# The element levels under element $rid: 0 for one with no element child.
# Walked level by level, never recursively.
proc sxe::height {doc rid} {
    variable MAX_RECORDS
    set h 0
    set level [list $rid]
    while 1 {
        set next {}
        foreach r $level {
            if {![dict exists $doc kids $r]} continue
            foreach k [dict keys [dict get $doc kids $r]] {
                if {[dict get $doc records $k type] eq "element"} { lappend next $k }
            }
        }
        if {![llength $next] || $h > $MAX_RECORDS} { return $h }
        incr h
        set level $next
    }
}

# Whether element $rid's subtree is at most $limit element levels deep,
# walked level by level and counted against the payload's MAX_WALK
# (docVar's `walked`): 0 when it is deeper or the budget runs out.
proc sxe::HeightWithin {docVar rid limit} {
    upvar 1 $docVar doc
    variable MAX_WALK
    set h 0
    set level [list $rid]
    while {[llength $level]} {
        set next {}
        foreach r $level {
            if {![dict exists $doc kids $r]} continue
            foreach k [dict keys [dict get $doc kids $r]] {
                dict incr doc walked
                if {[dict get $doc walked] > $MAX_WALK} { return 0 }
                if {[dict get $doc records $k type] eq "element"} { lappend next $k }
            }
        }
        if {![llength $next]} { return 1 }
        if {[incr h] > $limit} { return 0 }
        set level $next
    }
    return 1
}

# Whether $ancestor is $rid or above it, walked to the top (depth is
# bounded and parents form no cycle); 1 when the walk does not end, so a
# store's broken form makes no move.
proc sxe::IsAncestorOrSelf {doc ancestor rid} {
    variable MAX_RECORDS
    set guard 0
    while {$rid ne ""} {
        if {$rid eq $ancestor || [incr guard] > $MAX_RECORDS} { return 1 }
        if {![dict exists $doc records $rid]} { return 0 }
        set rid [dict get $doc records $rid parent]
    }
    return 0
}

proc sxe::Fields {rec} {
    dict create parent [dict get $rec parent] weight [dict get $rec weight] \
        ns [dict get $rec ns] name [dict get $rec name] chdata [dict get $rec chdata]
}

# The fields of version $v: those of the greatest kept version <= v, the
# oldest kept one when there is none; the data as it is now when that
# version's was not kept (BoundHistory).
proc sxe::FieldsAt {rec v} {
    set best ""
    set first ""
    foreach {ver f} [dict get $rec states] {
        if {$first eq ""} { set first $f }
        if {$ver <= $v} { set best $f }
    }
    if {$best eq ""} { set best $first }
    dict merge [dict create chdata [dict get $rec chdata]] $best
}

# The characters of data the versions of $states other than $ver keep.
proc sxe::HistChars {states ver} {
    set n 0
    foreach {sv f} $states {
        if {$sv != $ver && [dict exists $f chdata]} { incr n [string length [dict get $f chdata]] }
    }
    return $n
}

# $states with the data of the older versions dropped, oldest first, until
# what they keep is at most $budget characters ($ver's, the current one's,
# is the record's own and not counted).
proc sxe::BoundHistory {states ver budget} {
    if {[sxe::HistChars $states $ver] <= $budget} { return $states }
    set vers [lsort -integer -decreasing [dict keys $states]]
    set sum 0
    foreach sv $vers {
        if {$sv == $ver} continue
        set f [dict get $states $sv]
        if {![dict exists $f chdata]} continue
        set len [string length [dict get $f chdata]]
        if {$sum + $len <= $budget} {
            incr sum $len
            continue
        }
        dict unset f chdata
        dict set states $sv $f
    }
    return $states
}

proc sxe::HasName {type} { expr {$type in {element attr}} }
proc sxe::HasChdata {type} { expr {$type in {attr text comment}} }

# --- the queue and the touched set ------------------------------------

proc sxe::Queue {docVar edit} {
    upvar 1 $docVar doc
    if {[dict get $doc importing]} return
    dict lappend doc queue $edit
}

proc sxe::take_queue {docVar} {
    upvar 1 $docVar doc
    set q [dict get $doc queue]
    dict set doc queue {}
    return $q
}

proc sxe::take_touched {docVar} {
    upvar 1 $docVar doc
    set t [dict keys [dict get $doc touched]]
    dict set doc touched {}
    return $t
}

proc sxe::Touch {docVar rid} {
    upvar 1 $docVar doc
    dict set doc touched $rid 1
}

# --- records in and out ------------------------------------------------

proc sxe::Unlink {docVar rid parent} {
    upvar 1 $docVar doc
    if {[dict exists $doc kids $parent $rid]} {
        dict unset doc kids $parent $rid
        if {[dict size [dict get $doc kids $parent]] == 0} { dict unset doc kids $parent }
    }
}

# Remove $rid and its subtree. $queueKids: <remove/>s queued for the
# children (and their children), $queueSelf: for $rid too.
proc sxe::Delete {docVar rid queueKids queueSelf} {
    upvar 1 $docVar doc
    variable NS
    if {![dict exists $doc records $rid]} return
    if {[dict exists $doc kids $rid]} {
        foreach k [dict keys [dict get $doc kids $rid]] {
            sxe::Delete doc $k $queueKids $queueKids
        }
    }
    if {$queueSelf} {
        sxe::Queue doc [j remove -ns $NS -target $rid]
    }
    variable MAX_REMOVED
    set rec [dict get $doc records $rid]
    set parent [dict get $rec parent]
    dict incr doc chars [expr {-[string length [dict get $rec chdata]]}]
    dict incr doc hchars [expr {-[sxe::HistChars [dict get $rec states] [dict get $rec version]]}]
    dict unset doc records $rid
    dict unset doc kids $rid
    sxe::Unlink doc $rid $parent
    dict set doc removed $rid 1
    # The newest removed rids alone: halved when past the bound.
    if {[dict size [dict get $doc removed]] > $MAX_REMOVED} {
        dict set doc removed [lrange [dict get $doc removed] \
            [expr {2 * ([dict size [dict get $doc removed]] - $MAX_REMOVED / 2)}] end]
    }
    dict incr doc count -1
    sxe::Touch doc $rid
}

# Put the record where its fields say, or remove it when the XEP's DOM
# mapping forbids it (orphan, a second root, a second attribute of a name):
# 1 placed, 0 removed. No edits are sent for such a removal: every
# endpoint makes the same one.
proc sxe::Place {docVar rid} {
    upvar 1 $docVar doc
    variable MAX_DEPTH
    set rec [dict get $doc records $rid]
    set type [dict get $rec type]
    set parent [dict get $rec parent]
    if {$parent eq ""} {
        if {$type in {attr text}} {
            sxe::Delete doc $rid 0 0
            return 0
        }
        if {$type eq "element"} {
            foreach other [dict keys [dict getdef $doc kids "" {}]] {
                if {$other eq $rid || [dict get $doc records $other type] ne "element"} continue
                # The root whose rid sorts last stays (Iris's place()).
                if {![sxe::SecondaryLess $rid $other]} {
                    sxe::Delete doc $other 0 0
                } else {
                    sxe::Delete doc $rid 0 0
                    return 0
                }
            }
        }
    } else {
        if {![dict exists $doc records $parent]
                || [dict get $doc records $parent type] ne "element"} {
            sxe::Delete doc $rid 0 0
            return 0
        }
        if {$type eq "element" && [sxe::depth $doc $rid] > $MAX_DEPTH} {
            sxe::Delete doc $rid 0 0
            return 0
        }
        if {$type eq "attr"} {
            set name [dict get $rec name]
            set ns [dict get $rec ns]
            set local [lindex [split $name :] end]
            foreach other [dict keys [dict getdef $doc kids $parent {}]] {
                if {$other eq $rid} continue
                set o [dict get $doc records $other]
                if {[dict get $o type] ne "attr"} continue
                set same [expr {$ns eq ""
                    ? [dict get $o ns] eq "" && [dict get $o name] eq $name
                    : [dict get $o ns] eq $ns && [lindex [split [dict get $o name] :] end] eq $local}]
                if {!$same} continue
                if {[sxe::SecondaryLess $rid $other]} {
                    sxe::Delete doc $rid 0 0
                    return 0
                }
                sxe::Delete doc $other 0 0
            }
        }
    }
    dict set doc kids $parent $rid 1
    sxe::Touch doc $rid
    return 1
}

# A <new/> (a node dict); $local 1 for one of ours (applied as made).
proc sxe::ApplyNew {docVar e} {
    upvar 1 $docVar doc
    variable TYPES
    variable MAX_RECORDS
    variable MAX_CHDATA
    set a [dict getdef $e attrs {}]
    set rid [dict getdef $a rid ""]
    set type [dict getdef $a type ""]
    if {![sxe::valid_rid $rid] || $type ni $TYPES} return
    if {[dict exists $doc records $rid] || [dict exists $doc removed $rid]} return
    if {[dict get $doc count] >= $MAX_RECORDS} return
    set f [dict create parent [dict getdef $a parent ""] \
        weight [sxe::ParseWeight [dict getdef $a primary-weight 0]] ns "" name "" chdata ""]
    if {[sxe::HasName $type]} {
        dict set f ns [dict getdef $a ns ""]
        dict set f name [dict getdef $a name ""]
        if {![sxe::valid_name [dict get $f name]]} return
    } elseif {$type eq "processinginstruction"} {
        dict set f name [dict getdef $a pitarget ""]
        dict set f chdata [dict getdef $a pidata ""]
        if {![sxe::valid_ncname [dict get $f name]]
                || [string equal -nocase [dict get $f name] xml]} return
    }
    if {[sxe::HasChdata $type]} { dict set f chdata [dict getdef $a chdata ""] }
    set len [string length [dict get $f chdata]]
    if {$len > $MAX_CHDATA || [dict get $doc chars] + $len > $::sxe::MAX_CHARS} return
    set v [dict getdef $a version 0]
    if {![string is entier -strict $v] || $v < 0 || $v > 0x7fffffff} { set v 0 }
    set rec [dict merge $f [dict create type $type version $v states [list $v $f]]]
    dict set doc records $rid $rec
    dict incr doc count
    dict incr doc chars $len
    sxe::Place doc $rid
}

proc sxe::ApplySet {docVar e} {
    upvar 1 $docVar doc
    variable MAX_CHDATA
    variable MAX_HISTORY
    variable MAX_DEPTH
    variable MAX_HISTORY_RECORD_CHARS
    variable MAX_HISTORY_CHARS
    set a [dict getdef $e attrs {}]
    set rid [dict getdef $a target ""]
    if {![dict exists $doc records $rid]} return
    set v [dict getdef $a version ""]
    if {![string is entier -strict $v] || $v < 0 || $v > 0x7fffffff} return
    set rec [dict get $doc records $rid]
    set type [dict get $rec type]
    set prev [sxe::Fields $rec]
    if {[dict get $doc importing]} {
        set ver $v
    } else {
        set ver [expr {[dict get $rec version] + 1}]
    }
    if {$ver == $v} {
        set next $prev
        if {[dict exists $a parent]} { dict set next parent [dict get $a parent] }
        if {[dict exists $a primary-weight]} {
            dict set next weight [sxe::ParseWeight [dict get $a primary-weight]]
        }
        if {[sxe::HasName $type]} {
            if {[dict exists $a ns]} { dict set next ns [dict get $a ns] }
            if {[dict exists $a name] && [sxe::valid_name [dict get $a name]]} {
                dict set next name [dict get $a name]
            }
        } elseif {$type eq "processinginstruction"} {
            if {[dict exists $a pitarget] && [sxe::valid_ncname [dict get $a pitarget]]
                    && ![string equal -nocase [dict get $a pitarget] xml]} {
                dict set next name [dict get $a pitarget]
            }
            if {[dict exists $a pidata]} { dict set next chdata [dict get $a pidata] }
        }
        if {[sxe::HasChdata $type] && [dict exists $a chdata]} {
            set ch [dict get $a chdata]
            if {[dict exists $a replacefrom] && [dict exists $a replacen]} {
                set from [dict get $a replacefrom]
                set n [dict get $a replacen]
                set cur [dict get $next chdata]
                if {[string is entier -strict $from] && [string is entier -strict $n]
                        && $from >= 0 && $n >= 0 && $from + $n <= [string length $cur]} {
                    dict set next chdata [string cat [string range $cur 0 $from-1] $ch \
                        [string range $cur [expr {$from + $n}] end]]
                }
            } else {
                dict set next chdata $ch
            }
        }
        set grow [expr {[string length [dict get $next chdata]] - [string length [dict get $prev chdata]]}]
        if {[string length [dict get $next chdata]] > $MAX_CHDATA
                || [dict get $doc chars] + $grow > $::sxe::MAX_CHARS} return
    } else {
        # A conflict: every field back to version v - 1.
        set next [sxe::FieldsAt $rec [expr {$v - 1}]]
    }
    # A record never becomes its own ancestor, and no element goes deeper
    # than MAX_DEPTH with what is under it: the old parent stays.
    set np [dict get $next parent]
    if {$np ne [dict get $prev parent] && $np ne ""} {
        if {[sxe::IsAncestorOrSelf $doc $rid $np]} {
            dict set next parent [dict get $prev parent]
        } elseif {$type eq "element" && [dict exists $doc records $np]} {
            # Only a move deeper walks the subtree, and only to the levels
            # it may gain.
            set at [expr {[sxe::depth $doc $np] + 1}]
            if {$at > [sxe::depth $doc $rid]
                    && ($at > $MAX_DEPTH || ![sxe::HeightWithin doc $rid [expr {$MAX_DEPTH - $at}]])} {
                dict set next parent [dict get $prev parent]
            }
        }
    }
    set states [dict get $rec states]
    set oldH [sxe::HistChars $states [dict get $rec version]]
    # A history rewinding the version (an import) voids the later states.
    set kept {}
    foreach {sv sf} $states { if {$sv <= $ver} { lappend kept $sv $sf } }
    dict set kept $ver $next
    if {[dict size $kept] > $MAX_HISTORY} {
        set kept [lrange $kept [expr {2 * ([dict size $kept] - $MAX_HISTORY)}] end]
    }
    # The older versions' data within the record's and the document's
    # budget.
    set room [expr {$MAX_HISTORY_CHARS - ([dict get $doc hchars] - $oldH)}]
    set kept [sxe::BoundHistory $kept $ver [expr {max(0, min($MAX_HISTORY_RECORD_CHARS, $room))}]]
    dict incr doc hchars [expr {[sxe::HistChars $kept $ver] - $oldH}]
    dict incr doc chars [expr {[string length [dict get $next chdata]] - [string length [dict get $prev chdata]]}]
    dict set rec version $ver
    dict set rec states $kept
    foreach k {parent weight ns name chdata} { dict set rec $k [dict get $next $k] }
    dict set doc records $rid $rec
    sxe::Touch doc $rid
    if {[dict get $next parent] ne [dict get $prev parent]
            || [dict get $next weight] != [dict get $prev weight]
            || [dict get $next name] ne [dict get $prev name]
            || [dict get $next ns] ne [dict get $prev ns]} {
        sxe::Unlink doc $rid [dict get $prev parent]
        sxe::Place doc $rid
    }
}

proc sxe::ApplyRemove {docVar e} {
    upvar 1 $docVar doc
    set rid [dict getdef $e attrs target ""]
    if {![dict exists $doc records $rid]} return
    # The XEP: the receiver of a <remove/> for a node with children sends
    # <remove/>s for them (none while importing).
    sxe::Delete doc $rid 1 0
}

proc sxe::apply {docVar parentNode} {
    upvar 1 $docVar doc
    variable NS
    dict set doc walked 0
    foreach e [dict getdef $parentNode children {}] {
        set ns [dict getdef $e ns ""]
        if {$ns ne "" && $ns ne $NS} continue
        switch -- [dict get $e tag] {
            new    { sxe::ApplyNew doc $e }
            set    { sxe::ApplySet doc $e }
            remove { sxe::ApplyRemove doc $e }
        }
    }
}

proc sxe::begin_import {docVar prolog} {
    upvar 1 $docVar doc
    set fresh [sxe::new [dict get $doc prefix]]
    dict set fresh counter [dict get $doc counter]
    dict set fresh prolog $prolog
    dict set fresh importing 1
    # Every record the old state had is gone for the host's view.
    dict set fresh touched [dict get $doc touched]
    foreach rid [dict keys [dict get $doc records]] { dict set fresh touched $rid 1 }
    set doc $fresh
}

proc sxe::end_import {docVar} {
    upvar 1 $docVar doc
    dict set doc importing 0
}

# --- local edits -------------------------------------------------------

proc sxe::NewEdit {rid type f version chdata} {
    variable NS
    set e [j new -ns $NS -rid $rid -type $type]
    set at [dict get $e attrs]
    if {$version > 0} { dict set at version $version }
    if {[dict get $f parent] ne ""} { dict set at parent [dict get $f parent] }
    if {[dict get $f weight] != 0} { dict set at primary-weight [sxe::FormatWeight [dict get $f weight]] }
    if {[sxe::HasName $type]} {
        if {[dict get $f ns] ne ""} { dict set at ns [dict get $f ns] }
        dict set at name [dict get $f name]
    }
    if {[sxe::HasChdata $type]} { dict set at chdata $chdata }
    if {$type eq "processinginstruction"} {
        dict set at pitarget [dict get $f name]
        dict set at pidata $chdata
    }
    dict set e attrs $at
    return $e
}

proc sxe::AppendEdit {rid version from chunk} {
    variable NS
    set e [j set -ns $NS -target $rid -version $version -replacefrom $from -replacen 0]
    dict set e attrs chdata $chunk
    return $e
}

# The weight of a new child of $parent going before $before ("" = last):
# halfway between $before and the child below it, one under $before when
# it is the first, one over the last child otherwise (Iris's
# insertNodeAfter/Before).
proc sxe::weight_after {doc parent before} {
    set kids [sxe::children $doc $parent]
    if {$before eq "" || [set i [lsearch -exact $kids $before]] < 0} {
        if {![llength $kids]} { return 0.0 }
        return [expr {[dict get $doc records [lindex $kids end] weight] + 1.0}]
    }
    set wb [dict get $doc records $before weight]
    if {$i == 0} { return [expr {$wb - 1.0}] }
    set wa [dict get $doc records [lindex $kids $i-1] weight]
    return [expr {($wa + $wb) / 2.0}]
}

# A record made here: its <new/> (and appends for long data) queued and
# applied. $f: {parent P weight W ns NS name N chdata C}. Answers the rid,
# or "" when the record could not be placed.
proc sxe::local_new {docVar type f {rid ""}} {
    upvar 1 $docVar doc
    variable CHDATA_CHUNK
    if {$rid eq ""} { set rid [sxe::new_rid doc] }
    set f [dict merge {parent "" weight 0.0 ns "" name "" chdata ""} $f]
    set ch [dict get $f chdata]
    set split [expr {[sxe::HasChdata $type] && [string length $ch] > $CHDATA_CHUNK}]
    set first [expr {$split ? [string range $ch 0 $CHDATA_CHUNK-1] : $ch}]
    set e [sxe::NewEdit $rid $type $f 0 $first]
    sxe::ApplyNew doc $e
    if {![dict exists $doc records $rid]} { return "" }
    sxe::Queue doc $e
    if {$split} {
        for {set from $CHDATA_CHUNK} {$from < [string length $ch]} {incr from $CHDATA_CHUNK} {
            set v [expr {[dict get $doc records $rid version] + 1}]
            set a [sxe::AppendEdit $rid $v $from [string range $ch $from [expr {$from + $CHDATA_CHUNK - 1}]]]
            sxe::ApplySet doc $a
            sxe::Queue doc $a
        }
    }
    return $rid
}

# A <set/> of ours: $changes a dict of parent, weight, chdata (whole).
proc sxe::local_set {docVar rid changes} {
    upvar 1 $docVar doc
    variable NS
    variable CHDATA_CHUNK
    if {![dict exists $doc records $rid]} return
    set at {}
    if {[dict exists $changes parent]} { dict set at parent [dict get $changes parent] }
    if {[dict exists $changes weight]} {
        dict set at primary-weight [sxe::FormatWeight [dict get $changes weight]]
    }
    set rest ""
    if {[dict exists $changes chdata]} {
        set ch [dict get $changes chdata]
        if {[string length $ch] > $CHDATA_CHUNK} {
            set rest [string range $ch $CHDATA_CHUNK end]
            set ch [string range $ch 0 $CHDATA_CHUNK-1]
        }
        dict set at chdata $ch
    }
    if {![dict size $at]} return
    set e [j set -ns $NS -target $rid -version [expr {[dict get $doc records $rid version] + 1}]]
    dict set e attrs [dict merge [dict get $e attrs] $at]
    sxe::Queue doc $e
    sxe::ApplySet doc $e
    set from $CHDATA_CHUNK
    while {$rest ne "" && [dict exists $doc records $rid]} {
        set v [expr {[dict get $doc records $rid version] + 1}]
        set a [sxe::AppendEdit $rid $v $from [string range $rest 0 $CHDATA_CHUNK-1]]
        set rest [string range $rest $CHDATA_CHUNK end]
        incr from $CHDATA_CHUNK
        sxe::Queue doc $a
        sxe::ApplySet doc $a
    }
}

proc sxe::local_remove {docVar rid} {
    upvar 1 $docVar doc
    if {![dict exists $doc records $rid]} return
    sxe::Delete doc $rid 1 1
}

# --- a state -----------------------------------------------------------

# The edits rebuilding $doc, parents before children, siblings in order,
# each record's data split as local_new splits it, the chunks carrying the
# record's final version.
proc sxe::snapshot {doc} {
    set out {}
    sxe::SnapshotOf $doc "" out
    return $out
}

proc sxe::SnapshotOf {doc parent outVar} {
    upvar 1 $outVar out
    variable CHDATA_CHUNK
    if {![dict exists $doc kids $parent]} return
    set kids [lsort -command [list sxe::Compare $doc] [dict keys [dict get $doc kids $parent]]]
    foreach rid $kids {
        set rec [dict get $doc records $rid]
        set type [dict get $rec type]
        set ch [dict get $rec chdata]
        set split [expr {[sxe::HasChdata $type] && [string length $ch] > $CHDATA_CHUNK}]
        set first [expr {$split ? [string range $ch 0 $CHDATA_CHUNK-1] : $ch}]
        lappend out [sxe::NewEdit $rid $type [sxe::Fields $rec] [dict get $rec version] $first]
        if {$split} {
            for {set from $CHDATA_CHUNK} {$from < [string length $ch]} {incr from $CHDATA_CHUNK} {
                lappend out [sxe::AppendEdit $rid [dict get $rec version] $from \
                    [string range $ch $from [expr {$from + $CHDATA_CHUNK - 1}]]]
            }
        }
        sxe::SnapshotOf $doc $rid out
    }
}

# --- prolog --------------------------------------------------------------

proc sxe::encode_prolog {text} {
    set out "data:text/xml,"
    foreach b [split [encoding convertto utf-8 $text] ""] {
        if {[regexp {[A-Za-z0-9\-._~]} $b]} {
            append out $b
        } else {
            append out [format %%%02X [scan $b %c]]
        }
    }
    return $out
}

# The prolog a data: URI carries ("" for anything else or one too long);
# kept as text, never parsed.
proc sxe::decode_prolog {uri} {
    variable MAX_PROLOG
    if {[string length $uri] > 4 * $MAX_PROLOG || ![string match -nocase data:* $uri]} { return "" }
    set comma [string first , $uri]
    if {$comma < 0} { return "" }
    set meta [string range $uri 5 $comma-1]
    set data [string range $uri $comma+1 end]
    if {[string match -nocase *\;base64 $meta]} {
        if {[catch {binary decode base64 $data} bytes]} { return "" }
    } else {
        set bytes ""
        set i 0
        set n [string length $data]
        while {$i < $n} {
            set c [string index $data $i]
            if {$c eq "%" && [regexp {^[0-9A-Fa-f]{2}$} [string range $data $i+1 $i+2]]} {
                append bytes [binary format H2 [string range $data $i+1 $i+2]]
                incr i 3
                continue
            }
            append bytes [encoding convertto utf-8 $c]
            incr i
        }
    }
    if {[catch {encoding convertfrom -profile strict utf-8 $bytes} text]} {
        set text [encoding convertfrom utf-8 $bytes]
    }
    if {[string length $text] > $MAX_PROLOG} { return "" }
    return $text
}

# --- the store's form ----------------------------------------------------

# Form 2: the records as they stand, no history (a board is kept to be
# looked at or copied, never resumed), and the removed rids.
proc sxe::serialize {doc} {
    set records [dict create]
    dict for {rid rec} [dict get $doc records] {
        dict unset rec states
        dict set records $rid $rec
    }
    list 2 [dict get $doc prefix] [dict get $doc counter] [dict get $doc prolog] \
        $records [dict keys [dict get $doc removed]]
}

# A stored document (form 1, with history, or 2); an empty one for
# anything else. Each record's history is its current version alone.
proc sxe::deserialize {text} {
    variable MAX_REMOVED
    if {[catch {lassign $text ver prefix counter prolog records removed}] || $ver ni {1 2}} {
        return [sxe::new]
    }
    set doc [sxe::new $prefix]
    dict set doc counter $counter
    dict set doc prolog $prolog
    dict set doc count [dict size $records]
    foreach r [lrange $removed end-[expr {$MAX_REMOVED - 1}] end] { dict set doc removed $r 1 }
    set chars 0
    set recs [dict create]
    dict for {rid rec} $records {
        dict set rec states [list [dict get $rec version] [sxe::Fields $rec]]
        dict set recs $rid $rec
        dict set doc kids [dict get $rec parent] $rid 1
        incr chars [string length [dict get $rec chdata]]
    }
    dict set doc records $recs
    dict set doc chars $chars
    return $doc
}
