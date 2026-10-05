# Test of the tackyxml extension under tclsh 9: the XML boundary
# (tacky::xml::parse / tacky::xml::write), both ways. Plain asserts like the
# sibling suites. Self-contained: nothing from another-tacky/lib is needed.
# The two commands were the `axs` extension's parse_element/write_element
# until 2026-09-29.
# Covered: carried elements both ways, awkward text (quotes, backslashes,
# the controls XML allows, non-ASCII) through both JSON halves, namespaced
# and xml: attributes, and the writer's refusals (depth, attrs, children).
#
# Usage: tclsh9.0 test_tackyxml.tcl /path/to/_build/ext/tackyxml
set extdir [file normalize [lindex $argv 0]]
lappend auto_path $extdir
package require tackyxml

set fails 0
proc check {name cond} {
    if {[uplevel 1 [list expr $cond]]} { puts "ok   $name" } else { puts "FAIL $name"; incr ::fails }
}
# The symbolic error name a script raised with, "OK" when it did not raise,
# "TCL" for an error with no ATCL errorcode.
proc errname {script} {
    if {[catch [list uplevel 1 $script] msg]} {
        if {[lindex $::errorCode 0] eq "ATCL"} { return [lindex $::errorCode 3] }
        return TCL
    }
    return OK
}
proc errmsg {script} {
    if {[catch [list uplevel 1 $script] msg]} { return $msg }
    return ""
}

puts "-- package and command surface"
check "package version" {[package present tackyxml] eq "0.1"}
check "two commands in ::tacky::xml" {[lsort [info commands ::tacky::xml::*]] eq {::tacky::xml::parse ::tacky::xml::write}}


# The XML a stanza carries, which never reaches the parser as an element: an
# OMEMO envelope out of a decrypted payload, a bookmark extension kept for
# another client. Tcl parsed those itself until 2026-09-18; now the only XML
# it handles is what these two commands hand it.
puts "-- carried elements"
set envNode [tacky::xml::parse "<envelope xmlns='urn:xmpp:sce:1'><content><body\
    xmlns='jabber:client'>meet me</body></content><rpad>xyz</rpad></envelope>"]
check "parse gives a node dict" {[dict get $envNode tag] eq "envelope" && [dict get $envNode ns] eq "urn:xmpp:sce:1"}
check "children are nodes too" {
    [dict get [lindex [dict get $envNode children] 0] tag] eq "content" &&
    [dict get [lindex [dict get [lindex [dict get $envNode children] 0] children] 0] body] eq "meet me"
}
check "attrs arrive as a dict" {
    [dict get [tacky::xml::parse "<x xmlns='urn:x' a='1' b='2'/>"] attrs] eq {a 1 b 2}
}
check "an entity is text by the time we see it" {
    [dict get [tacky::xml::parse "<x xmlns='urn:x'>a &amp; b</x>"] body] eq "a & b"
}
check "write takes a node back to text" {
    [string match {<x xmlns=*urn:x*>a &amp; b</x>} [tacky::xml::write \
        [tacky::xml::parse "<x xmlns='urn:x'>a &amp; b</x>"]]]
}
check "text survives the round trip" {
    [tacky::xml::parse [tacky::xml::write $envNode]] eq $envNode
}
# A node built by hand, the way taco's `j` builds one (this suite has no taco).
check "a node nobody parsed still writes" {
    [tacky::xml::write {tag x ns urn:x attrs {} body hi tail {} children {}}] \
        eq [tacky::xml::write [tacky::xml::parse "<x xmlns='urn:x'>hi</x>"]]
}
check "unparseable xml is ARG" {[errname {tacky::xml::parse "<open"}] eq "ARG"}
check "a node with no tag is an error" {[catch {tacky::xml::write {ns urn:x}}]}
check "wrong arity" {[string match {wrong # args*} [errmsg {tacky::xml::parse}]]}

# The awkward text between the two JSON halves: the core escapes quotes,
# backslashes and the controls XML allows, and the binding writes them back.
puts "-- awkward text both ways"
set odd [tacky::xml::parse "<x xmlns='urn:x' q='a&quot;b'>q\"b\\s&#9;t&#13;r&#10;n é \U0001F600</x>"]
check "quotes, backslashes, tab, CR and LF come out of parse as they were" {[dict get $odd body] eq "q\"b\\s\tt\rr\nn é \U0001F600"}
check "a quote in an attribute too" {[dict get $odd attrs q] eq {a"b}}
check "and they survive write and parse again" {[tacky::xml::parse [tacky::xml::write $odd]] eq $odd}
set lang [tacky::xml::parse "<x xmlns='urn:x' xmlns:p='urn:p' xml:lang='et' p:a='1'/>"]
check "xml:lang and a prefixed attribute arrive as namespace pairs" {[dict get $lang attrs {http://www.w3.org/XML/1998/namespace lang}] eq "et" && [dict get $lang attrs {urn:p a}] eq "1"}
check "and write gives them back" {[tacky::xml::parse [tacky::xml::write $lang]] eq $lang}
check "an attribute spelled xml:lang in a hand-built node is the xml namespace" {[string match {*xml:lang=*fr*} [tacky::xml::write {tag x ns urn:x attrs {xml:lang fr}}]]}
set deep {tag leaf ns urn:x}
for {set i 0} {$i < 210} {incr i} { set deep [list tag n ns urn:x children [list $deep]] }
check "a tree too deep to write is refused before the core sees it" {[errmsg {tacky::xml::write $deep}] eq "stanza tree too deep"}
check "attrs that are not a dict are a Tcl error" {[errname {tacky::xml::write {tag x attrs {a}}}] eq "TCL"}
check "children that are not a list are a Tcl error" {[errname [list tacky::xml::write [list tag x children "\{"]]] eq "TCL"}


puts ""
if {$fails} { puts "$fails FAILED"; exit 1 }
puts "all ok"
