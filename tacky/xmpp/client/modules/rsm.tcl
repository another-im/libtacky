# XEP-0059 Result Set Management: the <set/> a paged request carries and
# the one a paged answer ends with, as plain procs any module can use (the
# disco#items walk is the first).
#
#   ::tacky::rsm::request ?-max N? ?-after ID? ?-before ID? ?-index N?
#       The <set xmlns='http://jabber.org/protocol/rsm'/> node for a request.
#       -before "" asks for the last page (2.5); an option left out is not
#       sent.
#   ::tacky::rsm::parse $parent
#       The <set/> child of $parent (a <query/>, a <fin/>) as a dict
#       {first F first_index I last L count C}, each "" when absent, or {}
#       when $parent has no <set/>: the responder does not page, and what
#       came is all there is. A count or index that is not a non-negative
#       integer reads as "": the responder's numbers are not trusted to be
#       numbers.
#   ::tacky::rsm::more $page $have
#       Whether a paged answer says there is more after it: it has a <last/>
#       and, with a <count/>, fewer than count items are held so far.

namespace eval ::tacky::rsm {
    variable NS http://jabber.org/protocol/rsm
}

proc ::tacky::rsm::request {args} {
    variable NS
    foreach {k v} $args {
        if {$k ni {-max -after -before -index}} {
            error "rsm request: unknown option \"$k\""
        }
    }
    j set -ns $NS {
        foreach key {max after before index} {
            if {[dict exists $args -$key]} {
                j $key -body [dict get $args -$key]
            }
        }
    }
}

proc ::tacky::rsm::parse {parent} {
    variable NS
    set setNode [xsearch $parent set -ns $NS -get node]
    if {$setNode eq ""} { return {} }
    set count [string trim [xsearch $setNode count -get body]]
    if {![regexp {^[0-9]{1,9}$} $count]} { set count "" }
    set index [string trim [xsearch $setNode first -get @index]]
    if {![regexp {^[0-9]{1,9}$} $index]} { set index "" }
    dict create \
        first [xsearch $setNode first -get body] first_index $index \
        last [xsearch $setNode last -get body] count $count
}

proc ::tacky::rsm::more {page have} {
    if {$page eq "" || [dict get $page last] eq ""} { return 0 }
    set count [dict get $page count]
    if {$count ne "" && $have >= $count} { return 0 }
    return 1
}
