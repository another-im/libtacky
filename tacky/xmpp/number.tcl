# number.tcl - the one reader of a number that came off the wire.
#
#   tacky::xmpp::isint V        -> 1 when V is an integer as a stanza writes
#                                  one: a sign, at most 19 digits, white space
#                                  around it, within 64 bits; else 0
#   tacky::xmpp::uint V ?MAX?   -> V as a number when it is an integer from 0
#                                  to MAX (2^63-1), else ""
#
# Tcl's integers have no bound: `string is integer|entier|wide`, `scan %d`,
# `==`, `<`, `min` and the result of `expr {$c ? $text : ""}` each read a
# text of digits as a number however long it is, in time that grows with the
# square of its length: seconds for the 250,000 digits one attribute may
# have, and again to write it back. So a number of a stanza is asked of these two
# before anything else reads it, and texts are compared with eq and ne. The
# length is looked at first, then the digits.
#
# Any program over this package may use them for the numbers it reads itself
# (a component's payloads, a room service's queries).

namespace eval ::tacky::xmpp {}

proc ::tacky::xmpp::isint {v} {
    expr {[string length $v] <= 64 && [regexp {^\s*[+-]?[0-9]{1,19}\s*$} $v]
          && [string is wide -strict $v]}
}

proc ::tacky::xmpp::uint {v {max 9223372036854775807}} {
    if {![isint $v] || $v < 0 || $v > $max} { return "" }
    expr {$v + 0}
}
