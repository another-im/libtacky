# XEP-0507 Jingle Content Category (0.1.0, Experimental): pure procs over a
# Jingle content's <description/> (since 1.1.6), which calls.tcl uses since
# 1.2.0: set_screen_share's description-info, and the peer's categories in
# its session-initiate, session-accept and description-info (CallRow.category,
# <ScreenShare>). The XEP defines no disco feature, and none is advertised.
#
# The XEP maps RFC 4796's SDP `a=content:` values onto <category name/>
# children of an RTP <description/>: slides, speaker, sl (sign language),
# main and alt, one or several. The wire API speaks of what a host lays out,
# ContentCategory camera or screen; a shared screen is `slides` (the RFC's
# "presentation slides"), the camera `speaker` (and `main`, which a peer
# may send alone, reads as the camera too).
#
# Public procs:
#   jinglecategory::nodes names          -> the <category/> nodes, unknown
#                                           names left out
#   jinglecategory::parse descNode       -> the names a <description/> carries,
#                                           known ones only, in order, once each
#   jinglecategory::for_content kind     -> the names for camera|screen
#   jinglecategory::content names        -> camera, screen or "" (no category)
#   jinglecategory::sdp_attr names       -> "a=content:slides,alt" or ""
#   jinglecategory::parse_sdp_attr line  -> the names of such a line

namespace eval jinglecategory {
    variable NS urn:xmpp:jingle:apps:category:0
    variable NAMES {slides speaker sl main alt}
}

proc jinglecategory::nodes {names} {
    variable NS
    variable NAMES
    set out {}
    foreach n $names {
        if {$n ni $NAMES} continue
        lappend out [j category -ns $NS -name $n]
    }
    return $out
}

proc jinglecategory::parse {descNode} {
    variable NS
    variable NAMES
    set out {}
    foreach n [xsearch $descNode category -ns $NS -gather @name] {
        if {$n in $NAMES && $n ni $out} { lappend out $n }
    }
    return $out
}

proc jinglecategory::for_content {kind} {
    switch -- $kind {
        screen { return slides }
        camera { return speaker }
        default { return {} }
    }
}

proc jinglecategory::content {names} {
    if {"slides" in $names} { return screen }
    if {"speaker" in $names || "main" in $names} { return camera }
    return ""
}

# RFC 4796's SDP attribute, for the SDP the media backend is given.
proc jinglecategory::sdp_attr {names} {
    variable NAMES
    set keep [lmap n $names { if {$n in $NAMES} { set n } else continue }]
    if {![llength $keep]} { return "" }
    return "a=content:[join $keep ,]"
}

proc jinglecategory::parse_sdp_attr {line} {
    variable NAMES
    if {![regexp {\Aa=content:(\S+)\s*\Z} $line -> list]} { return {} }
    set out {}
    foreach n [split $list ,] {
        if {$n in $NAMES && $n ni $out} { lappend out $n }
    }
    return $out
}
