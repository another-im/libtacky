# Test of tacky::core's JSON commands under tclsh 9: parse (tacky-core's
# serde_json, through the view tacky_json_node_t) and the writers string,
# object and array (quoting, in C). Plain asserts like the sibling suites.
# They replace tcllib's json::json2dict and json::write (indented and
# aligned off), so where tcllib is installed the same texts go through both
# and must agree, but for what the replacement does on purpose: a number's
# text, `/` left unescaped, and refusals tcllib let through.
# Covered: every kind, nesting and order, repeated keys, numbers, escapes
# both ways (the controls, quotes, backslashes, non-ASCII, a character past
# the BMP, U+0000 as Tcl's C0 80, a lone surrogate), round trips through the
# writers, a lone surrogate escape read as U+FFFD, the refusals (not JSON,
# trailing text, 128 levels, a number out of range), arities and the errorcode.
#
# Usage: tclsh9.0 test_json.tcl /path/to/_build/ext/core
set extdir [file normalize [lindex $argv 0]]
lappend auto_path $extdir
package require tacky::core

set fails 0
proc check {name cond} {
    if {[uplevel 1 [list expr $cond]]} { puts "ok   $name" } else { puts "FAIL $name"; incr ::fails }
}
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
proc P {text} { tacky::core::json::parse $text }
proc S {s} { tacky::core::json::string $s }

puts "-- command surface"
check "four commands in ::tacky::core::json" {[lsort [info commands ::tacky::core::json::*]] eq
    {::tacky::core::json::array ::tacky::core::json::object ::tacky::core::json::parse ::tacky::core::json::string}}
check "parse arity" {[string match {wrong # args*} [errmsg {tacky::core::json::parse}]]}
check "string arity" {[string match {wrong # args*} [errmsg {tacky::core::json::string a b}]]}
check "object takes pairs" {[string match {wrong # args*} [errmsg {tacky::core::json::object a}]]}

puts "-- parse: kinds"
check "an object is a dict" {[P {{"a":1,"b":"x"}}] eq {a 1 b x}}
check "an array is a list" {[P {[1,"two",[3]]}] eq {1 two 3}}
check "nested" {[dict get [P {{"a":{"b":[{"c":true}]}}}] a b] eq {{c true}}}
check "the words stay words" {[P {[true,false,null]}] eq {true false null}}

puts "-- parse -null"
set N \uDFFF
check "-null: a null is VALUE, at any depth" {[tacky::core::json::parse -null $N {[null,{"a":null,"b":[null]}]}] eq [list $N [list a $N b [list $N]]]}
check "-null: the string \"null\" stays the word" {[tacky::core::json::parse -null $N {{"p":"null","q":null}}] eq [list p null q $N]}
check "-null: a null at the top" {[tacky::core::json::parse -null $N null] eq $N}
check "-null: no JSON string gives a lone surrogate" {[tacky::core::json::parse -null $N {"\udfff"}] eq "�"}
check "-null: the default is the word" {[tacky::core::json::parse null] eq "null"}
check "-null without TEXT" {[string match {wrong # args*} [errmsg {tacky::core::json::parse -null x}]]}
check "an option other than -null" {[string match {wrong # args*} [errmsg {tacky::core::json::parse -nul x null}]]}
check "empties" {[P {{}}] eq "" && [P {[]}] eq "" && [P {""}] eq "" && [P {{"":""}}] eq [list {} {}]}
check "a scalar at the top" {[P { 42 }] eq 42 && [P {"s"}] eq "s"}
check "members keep their order" {[dict keys [P {{"z":1,"a":2,"m":3}}]] eq {z a m}}
check "a repeated key: first place, last value" {[P {{"a":1,"b":2,"a":3}}] eq {a 3 b 2}}
check "whitespace anywhere" {[P "\n\t{ \"a\" :\r\n \[ 1 , 2 \] }\n"] eq {a {1 2}}}

puts "-- parse: numbers"
check "integers as written" {[P {[0,-1,9007199254740993,18446744073709551615,-9223372036854775808]}] eq
    {0 -1 9007199254740993 18446744073709551615 -9223372036854775808}}
check "decimals: the shortest text of the double" {[P {[1.50,0.1,2.0,-0.0,1e2,2.5e-7,1e300]}] eq {1.5 0.1 2 -0 100 2.5e-7 1e300}}
check "a number Tcl reads" {[expr {[P 1.25] * 2}] == 2.5}
check "too large for a double is ARG" {[errname {P 1e400}] eq "ARG"}

puts "-- parse: strings"
check "escapes" {[P {"q\"b\\s\/t\tn\nr\rb\bf\f"}] eq "q\"b\\s/t\tn\nr\rb\bf\f"}
check "\\u escapes, a pair past the BMP" {[P {"\u00e9\u20ac\ud83d\ude00"}] eq "é€\U0001F600"}
check "raw UTF-8" {[P "\"é€\U0001F600\""] eq "é€\U0001F600"}
# A byte array with no string form (an HTTP body or a file read as bytes)
# is UTF-8, as tacky::core::xml::parse takes one, not one character a byte.
set bytes [encoding convertto utf-8 "{\"café\":\"€ \U0001F600\"}"]
check "a byte array of UTF-8 parses as the text it encodes" {[P $bytes] eq [list café "€ \U0001F600"]}
check "bytes that are not UTF-8 are ARG" {[errname {P [binary format a* "\"\xff\""]}] eq "ARG"}
check "a byte array with -null too" {[tacky::core::json::parse -null N [encoding convertto utf-8 "\[null,\"é\"\]"]] eq [list N é]}
check "U+0000 is a character Tcl holds" {[P {"a\u0000b"}] eq "a\x00b" && [string length [P {"a\u0000b"}]] == 3}
check "a key with U+0000" {[dict keys [P {{"k\u0000":1}}]] eq [list "k\x00"]}
check "a lone surrogate escape reads as U+FFFD, a pair as its character" {[P {"a\ud83db\ud83d\ude00\udc00"}] eq "a\ufffdb\U0001F600\ufffd"}
check "a raw control is ARG" {[errname [list P "\"a\nb\""]] eq "ARG"}

puts "-- parse: refusals"
foreach {what text} {
    empty "" blank " " trailing {[1] 2} comma {[1,]} key {{"a"}} word nul quote {'a'} zero 01
    object {{a:1}} nan NaN open {[1}
} {
    check "$what is ARG" {[errname [list P $text]] eq "ARG"}
}
check "the message says where" {[string match {json: *line 1 column*} [errmsg {P {[1,]}}]]}
check "the errorcode is xml's: {TACKY tacky::core 1 ARG}" {[catch {P {[}}] && $::errorCode eq {TACKY tacky::core 1 ARG}}
set ok [string repeat {[} 100][string repeat {]} 100]
check "100 levels parse" {[errname [list P $ok]] eq "OK"}
check "200 levels are ARG" {[errname [list P "[string repeat {[} 200][string repeat {]} 200]"]] eq "ARG"}
set big [tacky::core::json::array {*}[lrepeat 100000 [S abc]]]
check "100,000 elements" {[llength [P $big]] == 100000}

puts "-- string"
check "plain" {[S abc] eq {"abc"}}
check "empty" {[S ""] eq {""}}
check "quote and backslash" {[S "a\"b\\c"] eq {"a\"b\\c"}}
check "the short escapes" {[S "\b\f\n\r\t"] eq {"\b\f\n\r\t"}}
check "other controls as \\u00XX" {[S "\x01\x1f"] eq {"\u0001\u001f"}}
check "U+0000 (Tcl's C0 80) as \\u0000" {[S "a\x00b"] eq {"a\u0000b"}}
check "slash and DEL as they are" {[S "a/b\x7f"] eq "\"a/b\x7f\""}
check "non-ASCII and past the BMP as they are" {[S "é\U0001F600"] eq "\"é\U0001F600\""}
check "a lone surrogate as \\uXXXX" {[S "a\ud800b\udfff"] eq {"a\ud800b\udfff"}}
set i 0
foreach s [list "" abc "q\"\\/" "\x00\x01\x1f\x7f" "é€\U0001F600" "line\nbreak\ttab" [string repeat x 70000]] {
    check "round trip [incr i]" {[P [S $s]] eq $s}
}

puts "-- object and array"
check "object" {[tacky::core::json::object a 1 b [S x] c [tacky::core::json::array]] eq {{"a":1,"b":"x","c":[]}}}
check "an empty object" {[tacky::core::json::object] eq "{}"}
check "keys are quoted" {[tacky::core::json::object "a\"b" null] eq {{"a\"b":null}}}
check "array" {[tacky::core::json::array 1 [S two] true] eq {[1,"two",true]}}
check "an empty array" {[tacky::core::json::array] eq {[]}}
set doc [tacky::core::json::object id 7 tags [tacky::core::json::array [S a] [S b]] body [S "hi\n\U0001F600"]]
check "written, then parsed" {[P $doc] eq [list id 7 tags {a b} body "hi\n\U0001F600"]}

if {![catch {package require json; package require json::write}]} {
    puts "-- the same as tcllib's json (installed here)"
    json::write indented 0
    json::write aligned 0
    foreach text {
        {{"a":1,"b":[true,false,null],"c":{"d":"e"}}}
        {[1,-2,"x y",[],{},[[]]]}
        {"tab\tand \"quotes\" and \\ and \u00e9"}
        {{"repeat":1,"repeat":2}}
    } {
        check "parse [string range $text 0 24] as json2dict" {[P $text] eq [json::json2dict $text]}
    }
    set i 0
    foreach s [list abc "q\"b\\c" "\n\r\t" "\u00e9\u20ac"] {
        check "string [incr i] as json::write" {[S $s] eq [json::write string $s]}
    }
    check "object as json::write" {[tacky::core::json::object a 1 b [S x]] eq [json::write object a 1 b [json::write string x]]}
    check "array as json::write" {[tacky::core::json::array 1 [S x]] eq [json::write array 1 [json::write string x]]}
}

puts ""
if {$fails} { puts "$fails FAILED"; exit 1 }
puts "all ok"
