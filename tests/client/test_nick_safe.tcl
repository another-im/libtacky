# `jid nick-safe` and `jid nick-fold` (tacky/xmpp/base/jid.tcl): a name made into a
# nick that a server with RFC 3454's tables routes, and the form two nicks are
# the same by; with names nobody would choose for themselves.
package require tcltest
namespace import ::tcltest::*
package require tacky::core
package require tacky::xmpp

proc safe {args} { jid nick-safe {*}$args }

test nick-tables-are-read-when-needed {the tables are not there until a text that is not ASCII is asked about: a client that never asks has none} -body {
    set before [info exists ::jid::DROP]
    set out [list [safe "Ann  Lee "] [jid nick-fold "ANN ÉA"] [info exists ::jid::DROP]]
    safe é
    list $before $out [info exists ::jid::DROP]
} -result {0 {{Ann Lee} {ann éa} 0} 1}

test nick-ordinary {names as people have them stay as they are, in any script} -body {
    lmap n {Ann {Ünal Şahin} {Иван Петров} 山田太郎 {Νίκος} 김철수 {أحمد علي} דוד O'Neil a/b@c} {
        expr {[safe $n] eq $n}
    }
} -result {1 1 1 1 1 1 1 1 1 1}

test nick-dropped {emoji, what Unicode 3.2 did not know, controls, private use, direction marks, joiners and variation selectors go, and the spaces they leave are one} -body {
    list [safe "Ann \U1F600 Lee"] [safe "x\u2764\uFE0Fy"] [safe "a\u0000b\u009Fc"] [safe "p\uE000q"] \
        [safe "\u202Eevil\u202C"] [safe "a\u200Db\u200Bc\u00ADd"] [safe "a\u00A0\u3000b"] \
        [safe "\u0221x"] [safe "a\uFFFFb\uFDD0c"] [safe "m\uD800n"] [safe "\t Ann\n"]
} -result "{Ann Lee} x\u2764y abc pq evil abcd {a b} x abc mn Ann"

test nick-nothing-left {a name of which nothing is left is "": whoever asks names the one so called} -body {
    list [safe ""] [safe "   "] [safe "\U1F600\U1F601"] [safe "\u200B\u2060"] [safe "\u0000"]
} -result {{} {} {} {} {}}

test nick-prepared {the nick is the prepared one, as the server hands it on: fullwidth and mathematical letters are the plain ones, a decomposed accent is composed, a ligature is its letters} -body {
    list [safe "\uFF2A\uFF4F\uFF45"] [safe "\U1D4D9\U1D4F8\U1D4EE"] [safe "Jose\u0301"] [safe "\uFB01n"]
} -result {Joe Joe José fin}

test nick-direction {RFC 3454 6: right-to-left words lose the neutral characters at their ends, and nothing is left beside left-to-right letters, which a sign may turn into} -body {
    list [safe "!! أحمد 12"] [safe "أحمد (علي)"] [safe "Ann أحمد"] [safe "أحمد \u2122"] [safe "123 !"]
} -result [list أحمد "أحمد (علي" "" "" "123 !"]

test nick-writable {the result is a JID's resourcepart we may write (jid why), whatever went in, and is itself when asked again} -body {
    set bad {}
    expr {srand(20261224)}
    set pool {0020 0041 0061 00B7 0301 0375 05D0 05F3 0627 0640 0660 06F0 07FA 094D 1100 1161 11A8 200D 2122 302E 30FB
        3164 AC00 D7A3 FB1D FDFA FE70 FFA0 1F600 20BB7 E0041 0345 037A 2F868 FE00}
    for {set i 0} {$i < 400} {incr i} {
        set n ""
        for {set k 0} {$k < 12} {incr k} {
            append n [format %c [expr {rand() < 0.7
                ? "0x[lindex $pool [expr {int(rand() * [llength $pool])}]]" : 1 + int(rand() * 0xD7FE)}]]
        }
        set s [safe $n]
        if {$s ne "" && ([jid why "room@muc.example/$s"] ne "" || [safe $s] ne $s
                || [regexp {^ | $|  } $s] || [regexp {[\U10000-\U10FFFF]} $s])} {
            lappend bad [list [lmap c [split $n ""] { format %04X [scan $c %c] }] $s]
        }
    }
    return $bad
} -result {}

test nick-tables-agree-with-rfc3454 {samples of each table: unassigned in 3.2, right to left, left to right} -body {
    safe é
    list [regexp $::jid::DROP \u0221] [regexp $::jid::DROP \u0220] [regexp $::jid::DROP \u0378] \
        [regexp $::jid::DROP -] [regexp $::jid::DROP "\\"] [regexp $::jid::DROP \]] \
        [regexp $::jid::RANDAL \u05D0] [regexp $::jid::RANDAL a] [regexp $::jid::LCAT a] [regexp $::jid::LCAT 1]
} -result {1 0 1 0 0 0 1 0 1 0}

test nick-bounds {at most MAX characters, 200 by default, and never more than 1023 bytes; a text without end is not read to its end; a MAX that is none is an error} -body {
    set long [safe [string repeat 山 900] 1000]
    set start [clock milliseconds]
    set huge [safe [string repeat "\uFDFA\u0301\u202E" 300000]]
    set ms [expr {[clock milliseconds] - $start}]
    list [string length [safe [string repeat x 5000]]] [safe "Ann Lee" 4] [string length $long] \
        [expr {[string length [encoding convertto utf-8 $huge]] <= 1023}] [expr {$ms < 5000}] \
        [catch {safe x 0} e] $e [catch {safe x [string repeat 9 100]}]
} -result {200 Ann 341 1 1 1 {nick-safe: MAX must be a positive integer, not "0"} 1}

test nick-many-refused {code points PRECIS alone refuses go one kind a turn: a few are taken out, a name of more than 32 kinds is no nick, soon} -body {
    set few Ann; set many Ann
    for {set i 0} {$i < 40} {incr i} {
        set c [format %c [expr {0x1100 + $i}]]
        if {$i < 5} { append few $c }
        append many $c
    }
    set start [clock milliseconds]
    list [safe $few] [safe [string repeat $many 90]] [expr {[clock milliseconds] - $start < 2000}]
} -result {Ann {} 1}

test nick-fold {two nicks a reader takes for one have one form: case, width, composition, ligature, joiners, spaces, ß and a final sigma} -body {
    set same {}
    foreach {a b} [list ANN ann "Jose\u0301" JOSÉ \uFF21nn ann \uFB01n FIN "a\u200Db" AB "a\u00A0b" "A b" \
            Straße STRASSE ΝΊΚΟΣ νίκος Иван ИВАН] {
        lappend same [expr {[jid nick-fold $a] eq [jid nick-fold $b]}]
    }
    list $same [expr {[jid nick-fold Ann] eq [jid nick-fold Anne]}] [jid nick-fold ""]
} -result {{1 1 1 1 1 1 1 1 1} 0 {}}

