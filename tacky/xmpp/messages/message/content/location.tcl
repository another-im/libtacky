# XEP-0080 User Location, in a message: a shared place, read from its
# <geoloc/> or a geo: URI, and written as both.

# The place a <message> shares, as {lat lon accuracy text}, or "": its
# XEP-0080 <geoloc/> when that has a valid lat and lon (geoloc_parse), else
# a body that is nothing but a geo: URI (RFC 5870, WGS84, `u=` the
# accuracy in metres), which Conversations and others send alone. A geo:
# URI inside other words is a link in a text, not a location.
proc ParseLocation {msgNode body} {
    set node [lindex [xsearch $msgNode geoloc -ns http://jabber.org/protocol/geoloc] 0]
    if {$node ne ""} {
        set loc [geoloc_parse $node]
        if {$loc ne ""} {
            # A live location's <live/> beside it (live-location-0.md).
            set live [content::parse_live $msgNode]
            if {$live ne ""} { set loc [dict merge $loc $live] }
            return $loc
        }
    }
    set num {[+-]?[0-9]{1,9}(?:\.[0-9]{1,40})?}
    set re [string map [list N $num] {^geo:(N),(N)(?:,N)?((?:;[^;\s]*)*)$}]
    if {![regexp -nocase $re [string trim $body] -> lat lon params]} {
        return ""
    }
    if {$lat < -90 || $lat > 90 || $lon < -180 || $lon > 180} { return "" }
    set acc ""
    foreach p [split [string range $params 1 end] ";"] {
        lassign [split $p =] k v
        if {[string tolower $k] eq "crs" && [string tolower $v] ne "wgs84"} { return "" }
        if {[string tolower $k] eq "u" && [::tacky::xmpp::isdecimal $v] && $v >= 0} {
            set acc [expr {double($v)}]
        }
    }
    dict create lat [expr {double($lat)}] lon [expr {double($lon)}] accuracy $acc text ""
}

# The geo: URI (RFC 5870) of a location dict: geo:LAT,LON with ;u=ACCURACY.
proc GeoUri {loc} {
    set uri "geo:[dict get $loc lat],[dict get $loc lon]"
    if {[dict getdef $loc accuracy ""] ne ""} { append uri ";u=[dict get $loc accuracy]" }
    return $uri
}

# A location's <geoloc/> (XEP-0080), its children in the schema's order.
proc GeolocNode {loc} {
    j geoloc -ns http://jabber.org/protocol/geoloc {
        if {[dict getdef $loc accuracy ""] ne ""} { j accuracy -body [dict get $loc accuracy] }
        if {[dict getdef $loc description ""] ne ""} { j description -body [dict get $loc description] }
        j lat -body [dict get $loc lat]
        j lon -body [dict get $loc lon]
        if {[dict getdef $loc text ""] ne ""} { j text -body [dict get $loc text] }
    }
}

# The body of a location share: its geo: URI, after "Name, Address" on a
# line of its own when the place has a name.
proc LocationBody {loc} {
    set words [lsearch -all -inline -not -exact \
        [list [dict getdef $loc description ""] [dict getdef $loc text ""]] ""]
    if {[dict getdef $loc description ""] eq "" || ![llength $words]} { return [GeoUri $loc] }
    return "[join $words {, }]\n[GeoUri $loc]"
}
