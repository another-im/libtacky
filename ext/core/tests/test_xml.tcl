# Test of tacky::core's XML commands under tclsh 9: the XML fragments
# (tacky::core::xml::parse / tacky::core::xml::write), both ways. Plain asserts like the
# sibling suites. Self-contained: nothing from another-tacky/lib is needed.
# The two commands were the `axs` extension's parse_element/write_element
# until 2026-09-29, and crossed as JSON until 2026-10-07; now a node crosses
# as the element view (view.c).
# Covered: carried elements both ways, awkward text (quotes, backslashes,
# the controls XML allows, non-ASCII), namespaced and xml: attributes, the
# writer's refusals (depth, attrs, children), and the view round trips: a
# node dict through view, writer, reader and view again (mixed content,
# empty and missing fields, namespaced attributes), the caps both ways
# (100 levels, 65,536 elements, the binding's own depth guard), names XML
# refuses, and Tcl 9's C0 80 for U+0000.
#
# Usage: tclsh9.0 test_xml.tcl /path/to/_build/ext/core
set extdir [file normalize [lindex $argv 0]]
lappend auto_path $extdir
package require tacky::core

set fails 0
proc check {name cond} {
    if {[uplevel 1 [list expr $cond]]} { puts "ok   $name" } else { puts "FAIL $name"; incr ::fails }
}
# The symbolic error name a script raised with, "OK" when it did not raise,
# "TCL" for an error with no TACKY errorcode.
proc errname {script} {
    if {[catch [list uplevel 1 $script] msg]} {
        if {[lindex $::errorCode 0] eq "TACKY"} { return [lindex $::errorCode 3] }
        return TCL
    }
    return OK
}
proc errmsg {script} {
    if {[catch [list uplevel 1 $script] msg]} { return $msg }
    return ""
}

puts "-- package and command surface"
check "package version" {[package present tacky::core] eq "0.1"}
check "four commands in ::tacky::core::xml" {[lsort [info commands ::tacky::core::xml::*]] eq {::tacky::core::xml::find ::tacky::core::xml::over ::tacky::core::xml::parse ::tacky::core::xml::write}}


# The XML a stanza carries, which never reaches the parser as an element: an
# OMEMO envelope out of a decrypted payload, a bookmark extension kept for
# another client. Tcl parsed those itself until 2026-09-18; now the only XML
# it handles is what these two commands hand it.
puts "-- carried elements"
set envNode [tacky::core::xml::parse "<envelope xmlns='urn:xmpp:sce:1'><content><body\
    xmlns='jabber:client'>meet me</body></content><rpad>xyz</rpad></envelope>"]
check "parse gives a node dict" {[dict get $envNode tag] eq "envelope" && [dict get $envNode ns] eq "urn:xmpp:sce:1"}
check "children are nodes too" {
    [dict get [lindex [dict get $envNode children] 0] tag] eq "content" &&
    [dict get [lindex [dict get [lindex [dict get $envNode children] 0] children] 0] body] eq "meet me"
}
check "attrs arrive as a dict" {
    [dict get [tacky::core::xml::parse "<x xmlns='urn:x' a='1' b='2'/>"] attrs] eq {a 1 b 2}
}
check "an entity is text by the time we see it" {
    [dict get [tacky::core::xml::parse "<x xmlns='urn:x'>a &amp; b</x>"] body] eq "a & b"
}
check "write takes a node back to text" {
    [string match {<x xmlns=*urn:x*>a &amp; b</x>} [tacky::core::xml::write \
        [tacky::core::xml::parse "<x xmlns='urn:x'>a &amp; b</x>"]]]
}
check "text survives the round trip" {
    [tacky::core::xml::parse [tacky::core::xml::write $envNode]] eq $envNode
}
# A node built by hand, the way backend's `j` builds one (this suite has no backend).
check "a node nobody parsed still writes" {
    [tacky::core::xml::write {tag x ns urn:x attrs {} body hi tail {} children {}}] \
        eq [tacky::core::xml::write [tacky::core::xml::parse "<x xmlns='urn:x'>hi</x>"]]
}
check "unparseable xml is ARG" {[errname {tacky::core::xml::parse "<open"}] eq "ARG"}
check "a node with no tag is an error" {[catch {tacky::core::xml::write {ns urn:x}}]}
check "wrong arity" {[string match {wrong # args*} [errmsg {tacky::core::xml::parse}]]}

# The awkward text between the two JSON halves: the core escapes quotes,
# backslashes and the controls XML allows, and the binding writes them back.
puts "-- awkward text both ways"
set odd [tacky::core::xml::parse "<x xmlns='urn:x' q='a&quot;b'>q\"b\\s&#9;t&#13;r&#10;n é \U0001F600</x>"]
check "quotes, backslashes, tab, CR and LF come out of parse as they were" {[dict get $odd body] eq "q\"b\\s\tt\rr\nn é \U0001F600"}
check "a quote in an attribute too" {[dict get $odd attrs q] eq {a"b}}
check "and they survive write and parse again" {[tacky::core::xml::parse [tacky::core::xml::write $odd]] eq $odd}
set lang [tacky::core::xml::parse "<x xmlns='urn:x' xmlns:p='urn:p' xml:lang='et' p:a='1'/>"]
check "xml:lang and a prefixed attribute arrive as namespace pairs" {[dict get $lang attrs {http://www.w3.org/XML/1998/namespace lang}] eq "et" && [dict get $lang attrs {urn:p a}] eq "1"}
check "and write gives them back" {[tacky::core::xml::parse [tacky::core::xml::write $lang]] eq $lang}
check "an attribute spelled xml:lang in a hand-built node is the xml namespace" {[string match {*xml:lang=*fr*} [tacky::core::xml::write {tag x ns urn:x attrs {xml:lang fr}}]]}
set deep {tag leaf ns urn:x}
for {set i 0} {$i < 210} {incr i} { set deep [list tag n ns urn:x children [list $deep]] }
check "a tree too deep to write is refused before the core sees it" {[errmsg {tacky::core::xml::write $deep}] eq "stanza tree too deep"}
set shared {tag y ns urn:x}
for {set i 0} {$i < 40} {incr i} { set shared [list tag x ns urn:x children [list $shared $shared]] }
set t0 [clock milliseconds]
set m [errmsg {tacky::core::xml::write $shared}]
check "a tree of shared values, 2^40 elements in a few kilobytes, is refused at once, before the core sees it" {$m eq "stanza tree too large" && [clock milliseconds] - $t0 < 2000 && [errname {tacky::core::xml::write $shared}] eq "TCL"}
set wide {}
for {set i 0} {$i < 1000} {incr i} { dict set wide a$i v }
set many [list tag x ns urn:x children [lrepeat 3000 [list tag y ns urn:x attrs $wide]]]
set t0 [clock milliseconds]
set m [errmsg {tacky::core::xml::write $many}]
check "one shared dict of 1000 attributes under 3000 nodes, 3e6 attributes, is refused before anything is allocated" {$m eq "stanza tree too large" && [clock milliseconds] - $t0 < 2000}
unset wide many
check "attrs that are not a dict are a Tcl error" {[errname {tacky::core::xml::write {tag x attrs {a}}}] eq "TCL"}
check "children that are not a list are a Tcl error" {[errname [list tacky::core::xml::write [list tag x children "\{"]]] eq "TCL"}

# A byte array with no string form (what `encoding convertto` or a
# decryption hands over) is UTF-8: its bytes go to the parser as they are.
puts "-- bytes in"
set bytes [encoding convertto utf-8 "<x xmlns='urn:x' a='\u00e9'>caf\u00e9 \U0001F600</x>"]
set fromBytes [tacky::core::xml::parse $bytes]
check "a byte array of UTF-8 parses as the text it encodes, not one character a byte" {[dict get $fromBytes body] eq "caf\u00e9 \U0001F600" && [dict get $fromBytes attrs a] eq "\u00e9"}
check "and gives the node the same text does" {$fromBytes eq [tacky::core::xml::parse "<x xmlns='urn:x' a='\u00e9'>caf\u00e9 \U0001F600</x>"]}
set junk [binary format a* "<x xmlns='urn:x'>\xff</x>"]
check "bytes that are not UTF-8 are ARG" {[errname {tacky::core::xml::parse $junk}] eq "ARG"}

# The view both ways: what a node dict says survives view.c's walk into the
# core's view, the writer, the reader and the walk back out.
puts "-- the view round trips"
proc rt {node} { tacky::core::xml::parse [tacky::core::xml::write $node] }
set mixed {tag p ns urn:x body lead tail {} attrs {} children {{tag b ns urn:x body bold tail { middle } attrs {} children {}} {tag i ns urn:x body {} tail end attrs {} children {}}}}
check "mixed content: body, then each child's tail, exactly (and the keys in the stanza dict's order)" {[rt $mixed] eq $mixed}
check "missing fields are empty ones" {[rt {tag x ns urn:x}] eq {tag x ns urn:x body {} tail {} attrs {} children {}}}
check "a child's ns of \"\" inherits its parent's" {[dict get [lindex [dict get [rt {tag x ns urn:x children {{tag y}}}] children] 0] ns] eq "urn:x"}
check "a child in another namespace keeps it" {[dict get [lindex [dict get [rt {tag x ns urn:x children {{tag y ns urn:y}}}] children] 0] ns] eq "urn:y"}
set nsattrs {tag x ns urn:x body {} tail {} attrs {{urn:p a} 1 {urn:q a} 2 a 3 {http://www.w3.org/XML/1998/namespace lang} de} children {}}
check "namespaced attributes of one name in two namespaces, and a plain one" {[lsort -stride 2 [dict get [rt $nsattrs] attrs]] eq [lsort -stride 2 [dict get $nsattrs attrs]]}
check "an empty attribute value, an empty body" {[dict get [rt {tag x ns urn:x attrs {a {}}}] attrs] eq {a {}}}
check "a tail on the root is not the root's to write" {[dict get [rt {tag x ns urn:x tail after}] tail] eq ""}
check "a root with no ns still writes, as it did" {[string match {<x*/>} [tacky::core::xml::write {tag x}]] || [string match {<x*></x>} [tacky::core::xml::write {tag x}]]}
check "an element in the xmlns namespace is ARG" {[errname {tacky::core::xml::write {tag x ns http://www.w3.org/2000/xmlns/}}] eq "ARG"}
check "an xmlns attribute is ARG" {[errname {tacky::core::xml::write {tag x ns urn:x attrs {xmlns urn:y}}}] eq "ARG"}
check "a tag that is no NCName is ARG" {[errname {tacky::core::xml::write {tag {a b} ns urn:x}}] eq "ARG" && [errname {tacky::core::xml::write {tag 1x ns urn:x}}] eq "ARG"}
check "an attribute name that is no NCName is ARG" {[errname {tacky::core::xml::write {tag x ns urn:x attrs {{a b c} 1}}}] eq "ARG"}
check "Tcl 9's C0 80 for U+0000 is ARG: a body, an attribute, a tail" {[errname [list tacky::core::xml::write [list tag x ns urn:x body "a\u0000"]]] eq "ARG" && [errname [list tacky::core::xml::write [list tag x ns urn:x attrs [list a "\u0000"]]]] eq "ARG" && [errname [list tacky::core::xml::write [list tag x ns urn:x children [list [list tag y tail "\u0000"]]]]] eq "ARG"}
check "and in the text parsed" {[errname [list tacky::core::xml::parse "<x xmlns='urn:x'>\u0000</x>"]] eq "ARG"}
check "a control character XML has no place for is ARG" {[errname [list tacky::core::xml::write [list tag x ns urn:x body "\u0001"]]] eq "ARG"}
set deep {tag leaf ns urn:x}
for {set i 1} {$i < 100} {incr i} { set deep [list tag n ns urn:x children [list $deep]] }
check "100 levels go both ways" {[rt $deep] eq [rt [rt $deep]] && [string length [tacky::core::xml::write $deep]] > 0}
check "101 are ARG writing" {[errname [list tacky::core::xml::write [list tag n ns urn:x children [list $deep]]]] eq "ARG"}
check "and parsing" {[errname [list tacky::core::xml::parse "<n xmlns='urn:x'>[tacky::core::xml::write $deep]</n>"]] eq "ARG"}
set wide [list tag x ns urn:x children [lrepeat 65535 {tag y}]]
set back [rt $wide]
check "65,536 elements go both ways" {[llength [dict get $back children]] == 65535}
check "65,537 are ARG writing" {[errname [list tacky::core::xml::write [list tag x ns urn:x children [lrepeat 65536 {tag y}]]]] eq "ARG"}
check "and parsing" {[errname [list tacky::core::xml::parse "<x xmlns='urn:x'>[string repeat <y/> 65536]</x>"]] eq "ARG"}
check "more than 1 MiB of text is ARG" {[errname [list tacky::core::xml::parse "<x xmlns='urn:x'>[string repeat a 1048577]</x>"]] eq "ARG"}
check "two elements are not one" {[errname {tacky::core::xml::parse "<a xmlns='urn:x'/><b xmlns='urn:x'/>"}] eq "ARG"}
check "the ARG errorcode is the one the calls before 2026-10-07 gave: {TACKY tacky::core 1 ARG}" {[catch {tacky::core::xml::parse "<open"}] && $::errorCode eq {TACKY tacky::core 1 ARG}}

puts "-- the text commands (since 1.3.0, xml.c beside the fragments)"
check "three commands in ::tacky::core::text" {[lsort [info commands ::tacky::core::text::*]] eq {::tacky::core::text::normalize ::tacky::core::text::precis ::tacky::core::text::saslprep}}
check "NFC composes" {[tacky::core::text::normalize nfc "e\u0301"] eq "\u00e9"}
check "NFKC folds a ligature, NFC keeps it" {[tacky::core::text::normalize nfkc \ufb01] eq "fi" && [tacky::core::text::normalize nfc \ufb01] eq "\ufb01"}
check "an empty string is empty" {[tacky::core::text::normalize nfc ""] eq ""}
check "a valid string is empty for precis" {[tacky::core::text::precis identifier juliet] eq "" && [tacky::core::text::precis freeform "a \u2603"] eq ""}
check "a refused one says why" {[tacky::core::text::precis identifier \u2603] eq "U+2603 is a symbol"}
check "an unknown form or class is Tcl's error" {[errname {tacky::core::text::normalize nfd x}] eq "TCL" && [errname {tacky::core::text::precis other x}] eq "TCL"}
check "wrong arguments" {[errname {tacky::core::text::normalize nfc}] eq "TCL" && [errname {tacky::core::text::precis}] eq "TCL"}
check "Tcl's C0 80 for U+0000 is not UTF-8: ARG" {[errname [list tacky::core::text::precis freeform "a\u0000b"]] eq "ARG"}

puts "-- find and over (since 1.5.0): a node's child or field, and its size"
set doc [tacky::core::xml::parse {<m xmlns='jabber:client' from='a@b' id='1'><body>hi</body><x xmlns='u:1' k='v'>é</x><x xmlns='u:2'/></m>}]
proc ::xsearch_general {node args} { return [list general {*}$args] }
proc find {args} { tacky::core::xml::find $::doc {*}$args }
check "a field of the node" {[find -get @from] eq "a@b" && [find -get tag] eq "m" && [find -get @none] eq "" && [find -get node] eq $doc}
check "children by tag" {[llength [find x]] == 2 && [find none] eq "" && [dict get [lindex [find body] 0] body] eq "hi"}
check "by tag and namespace" {[llength [find x -ns u:1]] == 1 && [find x -ns u:3] eq ""}
check "a field of the first" {[find body -get body] eq "hi" && [find x -get @k] eq "v" && [find none -get @k] eq ""}
check "by tag, namespace and field" {[find x -ns u:2 -get ns] eq "u:2" && [find x -ns u:2 -get @k] eq ""}
check "every other shape is the general walk's" {
    [find *] eq {general *} && [find x @k] eq {general x @k} && [find x -gather @k] eq {general x -gather @k}
    && [find x -get {@a @b}] eq {general x -get {@a @b}} && [find -body hi] eq {general -body hi}
    && [find é] eq {general é} && [find] eq {general} && [find x x -ns u:1 -get @k] eq {general x x -ns u:1 -get @k}
}
check "what is no node is the general walk's to refuse" {
    [tacky::core::xml::find {a b c} x] eq {general x} && [tacky::core::xml::find {tag m} x] eq {general x}
    && [tacky::core::xml::find {tag m children {{a b c}}} x] eq {general x}
}
check "no node at all" {[errname {tacky::core::xml::find}] eq "TCL"}
set size [expr {[string length "mjabber:client"] - 13 + [string length "froma@bid1"] + [string length bodyhi] + [string length xkv] + 2 + [string length x]}]
check "within both bounds" {[tacky::core::xml::over $doc $size 4] == 0}
check "over the bytes" {[tacky::core::xml::over $doc [expr {$size - 1}] 4] == $size}
check "over the elements" {[tacky::core::xml::over $doc 1000 3] > 0}
check "over refuses what is no node, and no number" {[errname {tacky::core::xml::over {a b c} 10 10}] ne "" && [errname {tacky::core::xml::over $doc x 1}] eq "TCL" && [errname {tacky::core::xml::over $doc}] eq "TCL"}

puts ""
if {$fails} { puts "$fails FAILED"; exit 1 }
puts "all ok"
