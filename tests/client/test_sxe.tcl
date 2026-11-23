# Tests for the XEP-0284 record model (modules/sxe.tcl, since 1.3.0-rc2):
# records applied as the XEP and Psi's Iris (jingle-sxe-document.cpp)
# apply them -- weights and the secondary weight, orphans, a second root
# or attribute, versions and the conflict revert, removes and the removes
# a receiver owes for children, history while importing, split data --
# our own edits as Iris writes them, the snapshot, the prolog and the
# bounds a peer's edits meet. The fixtures are Psi 1.6's records as
# round-notes/whiteboard/WB-PROTOCOL.md 1.6 has them.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set NS urn:xmpp:sxe:0
set SVG http://www.w3.org/2000/svg

# A <state/> of edits written as {tag {attr value ...}} pairs.
proc sx_state {edits} {
    set st [j state -ns $::NS]
    set kids {}
    foreach {tag attrs} $edits {
        set e [j $tag -ns $::NS]
        dict set e attrs $attrs
        lappend kids $e
    }
    dict set st children $kids
    return $st
}
proc sx_apply {docVar edits} {
    upvar 1 $docVar doc
    sxe::apply doc [sx_state $edits]
}
# The document as nested text: name(attr=value ...)[children], text "..".
proc sx_dump {doc {rid ""}} {
    if {$rid eq ""} {
        set r [sxe::root $doc]
        if {$r eq ""} { return "" }
        return [sx_dump $doc $r]
    }
    set out [sxe::get $doc $rid name]
    set at [lmap a [sxe::attrs $doc $rid] { string cat [sxe::get $doc $a name]=[sxe::get $doc $a chdata] }]
    if {[llength $at]} { append out ([join $at " "]) }
    set kids {}
    foreach k [sxe::children $doc $rid] {
        switch -- [sxe::get $doc $k type] {
            element { lappend kids [sx_dump $doc $k] }
            text { lappend kids "\"[sxe::get $doc $k chdata]\"" }
            comment { lappend kids "<!--[sxe::get $doc $k chdata]-->" }
        }
    }
    if {[llength $kids]} { append out "\[[join $kids ,]\]" }
    return $out
}
# Psi's snapshot of a fresh board with one rect (WB-PROTOCOL.md 1.6).
proc sx_psi_board {} {
    list \
        new {rid 3f9c1a2b7d04.1 type element ns http://www.w3.org/2000/svg name svg} \
        new {rid 3f9c1a2b7d04.2 type attr name version chdata 1.2 parent 3f9c1a2b7d04.1} \
        new {rid 3f9c1a2b7d04.3 type attr name viewBox chdata {0 0 600 400} parent 3f9c1a2b7d04.1 primary-weight 1} \
        new {rid 3f9c1a2b7d04.4 type attr name baseProfile chdata tiny parent 3f9c1a2b7d04.1 primary-weight 2} \
        new {rid aa01bc02cd03.7 type element name rect parent 3f9c1a2b7d04.1 primary-weight 1} \
        new {rid aa01bc02cd03.8 type attr name x chdata 10 parent aa01bc02cd03.7 version 2} \
        new {rid aa01bc02cd03.9 type attr name width chdata 20 parent aa01bc02cd03.7 primary-weight 1}
}

test sxe-psis-snapshot-builds-its-board \
    {Psi's records of a fresh board with a null-namespace rect make the svg root with its three attributes and the rect, the version a <new/> carries kept} \
    -body {
        set doc [sxe::new]
        sx_apply doc [sx_psi_board]
        list [sx_dump $doc] [sxe::get $doc aa01bc02cd03.8 version] [sxe::get $doc aa01bc02cd03.7 ns]
    } -result {{svg(version=1.2 viewBox=0 0 600 400 baseProfile=tiny)[rect(x=10 width=20)]} 2 {}}

test sxe-siblings-go-by-weight-then-by-rid \
    {children sort by primary-weight, equal weights by the rids compared character by character, the shorter first} \
    -body {
        set doc [sxe::new]
        sx_apply doc {
            new {rid r type element name svg}
            new {rid b type element name b parent r primary-weight 2}
            new {rid a2 type element name a2 parent r primary-weight 1}
            new {rid a type element name a parent r primary-weight 1}
            new {rid z type element name z parent r primary-weight -1.5}
        }
        sxe::children $doc r
    } -result {z a a2 b}

test sxe-an-orphan-and-a-root-attribute-are-dropped \
    {a record whose parent is unknown, and an attribute or text at the document's top, are removed as if never sent (no edit owed)} \
    -body {
        set doc [sxe::new]
        sx_apply doc {
            new {rid r type element name svg}
            new {rid o type element name g parent nowhere}
            new {rid t type attr name x chdata 1}
            new {rid u type text chdata hello}
        }
        list [lsort [dict keys [dict get $doc records]]] [lsort [dict keys [dict get $doc removed]]] \
            [sxe::take_queue doc]
    } -result {r {o t u} {}}

test sxe-of-two-roots-the-later-rid-stays \
    {a second root element: the one whose rid sorts last stays, the other goes with its subtree} \
    -body {
        set doc [sxe::new]
        sx_apply doc {
            new {rid m type element name svg}
            new {rid m.1 type element name rect parent m}
            new {rid k type element name svg}
        }
        set first [sxe::root $doc]
        sx_apply doc {new {rid z type element name svg}}
        list $first [sxe::root $doc] [dict exists $doc records m.1]
    } -result {m z 0}

test sxe-of-two-attributes-of-a-name-the-later-rid-stays \
    {a second x attribute on one element: the record whose rid sorts last is the attribute} \
    -body {
        set doc [sxe::new]
        sx_apply doc {
            new {rid r type element name svg}
            new {rid e type element name rect parent r}
            new {rid e.b type attr name x chdata 2 parent e}
            new {rid e.a type attr name x chdata 1 parent e}
            new {rid e.c type attr name x chdata 3 parent e}
        }
        sx_dump $doc
    } -result {svg[rect(x=3)]}

test sxe-a-set-of-the-next-version-applies \
    {<set/> carrying the record's next version changes its data; one replacing a range changes that range} \
    -body {
        set doc [sxe::new]
        sx_apply doc [sx_psi_board]
        sx_apply doc {set {target aa01bc02cd03.8 version 3 chdata 15}}
        sx_apply doc {set {target 3f9c1a2b7d04.3 version 1 chdata 800 replacefrom 4 replacen 3}}
        list [sx_dump $doc] [sxe::get $doc aa01bc02cd03.8 version]
    } -result {{svg(version=1.2 viewBox=0 0 800 400 baseProfile=tiny)[rect(x=15 width=20)]} 3}

test sxe-a-conflicting-set-reverts-to-the-version-before \
    {two edits of version 1 to one record: the second is a conflict, the record goes back to version 0 and its version moves on to 2 (the XEP's rule, Iris's)} \
    -body {
        set doc [sxe::new]
        sx_apply doc {
            new {rid r type element name svg}
            new {rid r.x type attr name x chdata 0 parent r}
        }
        sx_apply doc {set {target r.x version 1 chdata mine}}
        set a [sxe::get $doc r.x chdata]
        sx_apply doc {set {target r.x version 1 chdata theirs}}
        list $a [sxe::get $doc r.x chdata] [sxe::get $doc r.x version]
    } -result {mine 0 2}

test sxe-a-set-never-makes-a-record-its-own-ancestor \
    {a parent change into its own subtree keeps the old parent (Iris's cycle rule)} \
    -body {
        set doc [sxe::new]
        sx_apply doc {
            new {rid r type element name svg}
            new {rid g type element name g parent r}
            new {rid h type element name g parent g}
        }
        sx_apply doc {set {target g version 1 parent h}}
        list [sxe::get $doc g parent] [sxe::get $doc g version]
    } -result {r 1}

test sxe-a-remove-takes-the-subtree-and-owes-the-childrens-removes \
    {a peer's <remove/> of a g with children removes them all and queues a <remove/> for each child (the receiver's duty), none for the g itself; its rids are never taken again} \
    -body {
        set doc [sxe::new]
        sx_apply doc {
            new {rid r type element name svg}
            new {rid g type element name g parent r}
            new {rid g.1 type element name path parent g}
            new {rid g.1.d type attr name d chdata M0,0 parent g.1}
            new {rid g.2 type element name rect parent g primary-weight 1}
        }
        sx_apply doc {remove {target g}}
        set q [lsort [lmap e [sxe::take_queue doc] { dict get $e attrs target }]]
        sx_apply doc {new {rid g.2 type element name rect parent r}}
        list [sx_dump $doc] $q [dict exists $doc records g.2]
    } -result {svg {g.1 g.1.d g.2} 0}

test sxe-an-import-takes-versions-as-they-stand \
    {between begin_import and end_import a <set/>'s version is history: Psi's split data, every chunk carrying the final version, is joined and the version kept} \
    -body {
        set doc [sxe::new]
        sxe::begin_import doc ""
        sx_apply doc {
            new {rid r type element name svg}
            new {rid i type element name image parent r}
            new {rid i.h type attr ns http://www.w3.org/1999/xlink name xlink:href chdata data:image/png;base64,AAAA parent i version 3}
            set {target i.h version 3 replacefrom 26 replacen 0 chdata BBBB}
            set {target i.h version 3 replacefrom 30 replacen 0 chdata CC==}
        }
        sxe::end_import doc
        list [sxe::get $doc i.h chdata] [sxe::get $doc i.h version] [sxe::get $doc i.h ns] [sxe::take_queue doc]
    } -result [list {data:image/png;base64,AAAABBBBCC==} 3 http://www.w3.org/1999/xlink {}]

test sxe-a-processing-instruction-named-xml-and-a-bad-name-are-refused \
    {a pitarget of xml, an element name that is no QName and an unknown type are dropped} \
    -body {
        set doc [sxe::new]
        sx_apply doc {
            new {rid r type element name svg}
            new {rid p type processinginstruction pitarget xml pidata x parent r}
            new {rid q type element {name} {a<b} parent r}
            new {rid s type entity name e parent r}
            new {rid ok type processinginstruction pitarget style pidata x parent r}
        }
        lsort [dict keys [dict get $doc records]]
    } -result {ok r}

test sxe-a-peers-edits-meet-the-bounds \
    {past MAX_RECORDS a <new/> is dropped, past MAX_DEPTH an element is, data past MAX_CHDATA is; a set growing data past it is dropped} \
    -setup {
        set saved [list $::sxe::MAX_RECORDS $::sxe::MAX_DEPTH $::sxe::MAX_CHDATA]
        set ::sxe::MAX_RECORDS 4
        set ::sxe::MAX_DEPTH 2
        set ::sxe::MAX_CHDATA 8
    } -body {
        set doc [sxe::new]
        sx_apply doc {
            new {rid r type element name svg}
            new {rid a type element name g parent r}
            new {rid b type element name g parent a}
            new {rid c type element name g parent b}
            new {rid t type text chdata 0123456789 parent b}
            new {rid u type text chdata 01234567 parent b}
            new {rid v type text chdata x parent b}
        }
        set keys [lsort [dict keys [dict get $doc records]]]
        sx_apply doc {set {target u version 1 replacefrom 8 replacen 0 chdata 9}}
        list $keys [sxe::get $doc u chdata]
    } -cleanup {
        lassign $saved ::sxe::MAX_RECORDS ::sxe::MAX_DEPTH ::sxe::MAX_CHDATA
    } -result {{a b r u} 01234567}

test sxe-our-new-record-is-written-as-iris-writes-it \
    {local_new: a rid PREFIX.counter in base 36, the weight written without .0, ns and name, no version at 0; applied at once} \
    -body {
        set doc [sxe::new abc]
        set r [sxe::local_new doc element [dict create ns $SVG name svg]]
        for {set i 0} {$i < 35} {incr i} { sxe::new_rid doc }
        set p [sxe::local_new doc element [dict create parent $r name path weight 1.0]]
        set q [sxe::take_queue doc]
        list $r $p [lmap e $q { dict get $e attrs }] [sx_dump $doc]
    } -result [list abc.1 abc.11 [list [list rid abc.1 type element ns $SVG name svg] \
        [list rid abc.11 type element parent abc.1 primary-weight 1 name path]] {svg[path]}]

test sxe-long-data-goes-as-a-new-and-appending-sets \
    {data over CHDATA_CHUNK: a <new/> with the first chunk and <set replacefrom replacen=0/>s of the next versions, as Iris splits it; the peer that applies them has the whole data} \
    -setup {
        set saved $::sxe::CHDATA_CHUNK
        set ::sxe::CHDATA_CHUNK 4
    } -body {
        set doc [sxe::new p]
        set r [sxe::local_new doc element [dict create name svg]]
        set t [sxe::local_new doc text [dict create parent $r chdata abcdefghij]]
        set q [sxe::take_queue doc]
        set peer [sxe::new]
        set st [j state -ns $NS]
        dict set st children $q
        sxe::apply peer $st
        list [lmap e [lrange $q 1 end] { list [dict get $e tag] [dict get $e attrs] }] \
            [sxe::get $peer $t chdata] [sxe::get $peer $t version]
    } -cleanup {
        set ::sxe::CHDATA_CHUNK $saved
    } -result {{{new {rid p.2 type text parent p.1 chdata abcd}} {set {target p.2 version 1 replacefrom 4 replacen 0 chdata efgh}} {set {target p.2 version 2 replacefrom 8 replacen 0 chdata ij}}} abcdefghij 2}

test sxe-a-snapshot-rebuilds-the-document-with-its-versions \
    {snapshot: parents first, the versions a <new/> carries the record's own, split data's chunks the final version; imported elsewhere it is the same document with the same versions} \
    -setup {
        set saved $::sxe::CHDATA_CHUNK
        set ::sxe::CHDATA_CHUNK 4
    } -body {
        set doc [sxe::new]
        sx_apply doc [sx_psi_board]
        sx_apply doc {
            set {target aa01bc02cd03.8 version 3 chdata 1234567890}
            new {rid t1 type text chdata hi parent aa01bc02cd03.7 primary-weight 5}
        }
        set snap [sxe::snapshot $doc]
        set peer [sxe::new]
        sxe::begin_import peer ""
        set st [j state -ns $NS]
        dict set st children $snap
        sxe::apply peer $st
        sxe::end_import peer
        list [expr {[sx_dump $peer] eq [sx_dump $doc]}] [sxe::get $peer aa01bc02cd03.8 version] \
            [lmap e $snap { if {[dict get $e tag] ne "set"} continue; dict get $e attrs version }] \
            [dict get [lindex $snap 0] attrs rid]
    } -cleanup {
        set ::sxe::CHDATA_CHUNK $saved
    } -result {1 3 {0 0 3 3} 3f9c1a2b7d04.1}

test sxe-weight-after-puts-a-child-between-on-top-or-under \
    {weight_after: one over the last child at the end, halfway between two, one under the first} \
    -body {
        set doc [sxe::new]
        sx_apply doc {
            new {rid r type element name svg}
            new {rid a type element name a parent r primary-weight 1}
            new {rid b type element name b parent r primary-weight 3}
        }
        list [sxe::weight_after $doc r ""] [sxe::weight_after $doc r b] [sxe::weight_after $doc r a] \
            [sxe::weight_after $doc a ""]
    } -result {4.0 2.0 0.0 0.0}

test sxe-the-prolog-is-a-data-uri-both-ways \
    {encode_prolog percent-encodes as Iris does; decode_prolog reads that and base64, refuses anything not data:} \
    -body {
        set p "<?xml version='1.0'?>\n"
        set u [sxe::encode_prolog $p]
        list $u [expr {[sxe::decode_prolog $u] eq $p}] \
            [sxe::decode_prolog "data:text/xml;base64,[binary encode base64 abc]"] \
            [sxe::decode_prolog http://example.com/x] [sxe::encode_prolog ""]
    } -result {data:text/xml,%3C%3Fxml%20version%3D%271.0%27%3F%3E%0A 1 abc {} data:text/xml,}

test sxe-a-document-survives-the-store \
    {serialize and deserialize keep the records, the removed rids, the prefix and the counter} \
    -body {
        set doc [sxe::new pre]
        sx_apply doc [sx_psi_board]
        sx_apply doc {remove {target aa01bc02cd03.9}}
        set r [sxe::local_new doc element [dict create parent 3f9c1a2b7d04.1 name g]]
        set back [sxe::deserialize [sxe::serialize $doc]]
        list [expr {[sx_dump $back] eq [sx_dump $doc]}] [dict exists $back removed aa01bc02cd03.9] \
            [sxe::new_rid back] [sxe::children $back 3f9c1a2b7d04.1]
    } -result {1 1 pre.2 {pre.1 aa01bc02cd03.7}}

# -- bounds against a peer's moves and history (review WBR H2, H3, M4) ------

# A chain of $n g elements under $parent, rids $prefix.1 .. $prefix.$n,
# put straight into the document (no Place: a stored or deep form).
proc sx_chain {docVar parent prefix n} {
    upvar 1 $docVar doc
    set p $parent
    for {set i 1} {$i <= $n} {incr i} {
        set rid $prefix.$i
        set f [dict create parent $p weight 0.0 ns "" name g chdata ""]
        dict set doc records $rid [dict merge $f [dict create type element version 0 states [list 0 $f]]]
        dict set doc kids $p $rid 1
        dict incr doc count
        set p $rid
    }
}
proc sx_max_depth {doc} {
    set m 0
    dict for {rid rec} [dict get $doc records] {
        if {[dict get $rec type] eq "element"} { set m [expr {max($m, [sxe::depth $doc $rid])}] }
    }
    return $m
}

test sxe-a-move-never-puts-a-subtree-past-max-depth \
    {a <set/> moving an element whose subtree is deep under another deep chain keeps the old parent when anything of it would go past MAX_DEPTH; a move that fits is taken; so the document never gets deeper than MAX_DEPTH and the snapshot still works} \
    -setup {
        set saved $::sxe::MAX_DEPTH
        set ::sxe::MAX_DEPTH 4
    } -body {
        set doc [sxe::new]
        sx_apply doc {
            new {rid r type element name svg}
            new {rid a type element name g parent r}
            new {rid b type element name g parent a}
            new {rid c type element name g parent b}
            new {rid x type element name g parent r primary-weight 1}
            new {rid y type element name g parent x}
            new {rid z type element name g parent y}
        }
        # a (two levels under it) under z (depth 3): c would be at 6.
        sx_apply doc {set {target a version 1 parent z}}
        set refused [list [sxe::get $doc a parent] [sxe::get $doc a version]]
        # c (none under it) under y (depth 2): at 3, fits.
        sx_apply doc {set {target c version 1 parent y}}
        list $refused [sxe::get $doc c parent] [sx_max_depth $doc] [llength [sxe::snapshot $doc]]
    } -cleanup {
        set ::sxe::MAX_DEPTH $saved
    } -result {{r 1} y 3 7}

test sxe-a-move-makes-no-cycle-however-deep-the-tree \
    {the ancestor test walks to the top: moving the top of a chain deeper than 4096 levels (a stored form) under its own leaf keeps the old parent instead of making a cycle} \
    -body {
        set doc [sxe::new]
        sx_apply doc {new {rid r type element name svg}}
        sx_chain doc r k 4200
        sx_apply doc {set {target k.1 version 1 parent k.4200}}
        list [sxe::get $doc k.1 parent] [sxe::get $doc k.1 version] [sxe::IsAncestorOrSelf $doc k.1 k.4200]
    } -result {r 1 1}

test sxe-history-keeps-no-copies-of-large-data \
    {forty one-character <set/>s of a 100 KiB value keep the older versions' data within MAX_HISTORY_RECORD_CHARS, the document's within MAX_HISTORY_CHARS, the store form keeps no history at all; a conflict on a small value still reverts it} \
    -body {
        set doc [sxe::new]
        set big "data:image/png;base64,[string repeat A 102400]"
        sx_apply doc [list \
            new {rid r type element name svg} \
            new {rid i type element name image parent r} \
            new [list rid i.h type attr name href chdata $big parent i] \
            new {rid i.x type attr name x chdata 0 parent i primary-weight 1}]
        for {set v 1} {$v <= 40} {incr v} {
            sx_apply doc [list set [list target i.h version $v replacefrom 30 replacen 1 chdata B]]
        }
        set kept 0
        foreach {sv f} [dict get $doc records i.h states] {
            if {$sv != 40 && [dict exists $f chdata]} { incr kept [string length [dict get $f chdata]] }
        }
        set stored [string length [sxe::serialize $doc]]
        sx_apply doc {set {target i.x version 1 chdata mine}}
        sx_apply doc {set {target i.x version 1 chdata theirs}}
        list [expr {$kept <= $::sxe::MAX_HISTORY_RECORD_CHARS}] [expr {[dict get $doc hchars] <= $::sxe::MAX_HISTORY_CHARS}] \
            [expr {$stored < 2 * 102400}] [sxe::get $doc i.x chdata] \
            [string length [sxe::get $doc i.h chdata]] [sxe::get $doc i.h version]
    } -result {1 1 1 0 102422 40}

test sxe-the-documents-history-budget-holds-across-records \
    {with MAX_HISTORY_CHARS small, sets on two records keep at most that much older data together, and removing a record gives its share back} \
    -setup {
        set saved $::sxe::MAX_HISTORY_CHARS
        set ::sxe::MAX_HISTORY_CHARS 100
    } -body {
        set doc [sxe::new]
        sx_apply doc {
            new {rid r type element name svg}
            new {rid a type text parent r chdata x}
            new {rid t type element name text parent r}
            new {rid t.1 type text parent t chdata x}
            new {rid t.2 type text parent t chdata y primary-weight 1}
        }
        for {set v 1} {$v <= 10} {incr v} {
            sx_apply doc [list set [list target t.1 version $v chdata [string repeat a 30]$v]]
            sx_apply doc [list set [list target t.2 version $v chdata [string repeat b 30]$v]]
        }
        set h [dict get $doc hchars]
        sx_apply doc {remove {target t}}
        list [expr {$h <= 100}] [expr {$h > 0}] [dict get $doc hchars]
    } -cleanup {
        set ::sxe::MAX_HISTORY_CHARS $saved
    } -result {1 1 0}

test sxe-removed-rids-are-bounded \
    {past MAX_REMOVED removed rids the oldest are forgotten (the newest half kept), in memory and in the store form; a recent one's <new/> is still ignored} \
    -setup {
        set saved $::sxe::MAX_REMOVED
        set ::sxe::MAX_REMOVED 8
    } -body {
        set doc [sxe::new]
        sx_apply doc {new {rid r type element name svg}}
        for {set i 1} {$i <= 20} {incr i} {
            sx_apply doc [list new [list rid p$i type element name path parent r]]
            sx_apply doc [list remove [list target p$i]]
        }
        sx_apply doc {new {rid p20 type element name path parent r}}
        set stored [lindex [sxe::serialize $doc] 5]
        list [expr {[dict size [dict get $doc removed]] <= 8}] [dict exists $doc removed p20] \
            [dict exists $doc records p20] [expr {[llength $stored] <= 8}]
    } -cleanup {
        set ::sxe::MAX_REMOVED $saved
    } -result {1 1 0 1}

# -- the cost of the depth check (review WBR2 M-3) -----------------------------

test sxe-a-move-that-goes-no-deeper-walks-nothing \
    {moving a wide group sideways or up does not walk its subtree; moving it deeper walks it} \
    -body {
        set doc [sxe::new]
        set edits {new {rid r type element name svg} new {rid a type element name g parent r}
            new {rid b type element name g parent r primary-weight 1} new {rid c type element name g parent b}
            new {rid w type element name g parent a}}
        for {set i 0} {$i < 50} {incr i} { lappend edits new [list rid w.$i type element name path parent w] }
        sx_apply doc $edits
        set ::sx_walks 0
        trace add execution sxe::HeightWithin enter {::apply {args { incr ::sx_walks }}}
        try {
            sx_apply doc {set {target w version 1 parent b}}
            set side $::sx_walks
            sx_apply doc {set {target w version 2 parent r}}
            set up $::sx_walks
            sx_apply doc {set {target w version 3 parent c}}
            set down $::sx_walks
        } finally {
            trace remove execution sxe::HeightWithin enter {::apply {args { incr ::sx_walks }}}
        }
        list $side $up $down [sxe::get $doc w parent]
    } -result {0 0 1 c}

test sxe-a-payloads-moves-walk-a-bounded-number-of-elements \
    {past MAX_WALK elements walked in one payload a move deeper keeps its old parent; the next payload walks afresh} \
    -setup {
        set saved $::sxe::MAX_WALK
        set ::sxe::MAX_WALK 30
    } -body {
        set doc [sxe::new]
        set edits {new {rid r type element name svg} new {rid b type element name g parent r}
            new {rid c type element name g parent b} new {rid w type element name g parent r primary-weight 1}}
        for {set i 0} {$i < 20} {incr i} { lappend edits new [list rid w.$i type element name path parent w] }
        sx_apply doc $edits
        # Two deeper moves in one payload: 20 + 20 elements walked, the second past the bound.
        sx_apply doc {set {target w version 1 parent b} set {target w version 2 parent c}}
        set one [sxe::get $doc w parent]
        sx_apply doc {set {target w version 3 parent c}}
        list $one [sxe::get $doc w parent]
    } -cleanup {
        set ::sxe::MAX_WALK $saved
    } -result {b c}
