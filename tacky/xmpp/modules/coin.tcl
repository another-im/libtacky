# XEP-0298 Coin, conference information in Jingle (0.2, Deferred): pure
# procs (since 1.1.6), which calls.tcl uses since 1.2.0 to read a mixing
# peer's focus element (OnFocus) and its RFC 4575 documents
# (OnConferenceIq, MergeConference, `conference_info`, <ConferenceInfo>);
# urn:xmpp:coin:1 is advertised.
#
# Two elements. <conference-info xmlns='urn:xmpp:coin:1' isfocus='true'/>
# rides a Jingle session-initiate, session-accept or session-info and says
# the sender mixes the call (a tightly coupled conference). The mixer then
# sends RFC 4575 documents, <conference-info
# xmlns='urn:ietf:params:xml:ns:conference-info'/>, in an IQ set beside a
# <jingle sid/> naming the session: the conference's description and state,
# and its users, each with endpoints (a device) and their media.
#
# Public procs:
#   coin::focus_node isfocus        -> <conference-info xmlns=coin isfocus/>
#   coin::parse_focus jingleNode    -> 1 or 0 for the focus element a Jingle
#                                      element carries, "" when none
#   coin::info_node info            -> the RFC 4575 <conference-info/> of an
#                                      info dict
#   coin::parse_info node           -> the info dict of one (a node, or an IQ
#                                      or <jingle/> holding it), "" when none
#
# An info dict: entity state (full|partial|deleted) version subject
# display user_count (as written, "" when absent) users, each user {entity
# state display endpoints}, each endpoint {entity state display status
# when reason media}, each media {id type label display src_id status}.
# Absent text is "". The `entity` of a user is a URI as the mixer wrote it;
# since 1.3.0 a user whose entity is not an xmpp:, sip:, sips: or tel: URI
# (coin::user_uri: RFC 3986's scheme and a non-empty rest, an xmpp: one
# read by the RFC 5122 reader to a valid JID) is dropped from the document
# with a log line (one a document), never handed on; one with a control
# character in it is dropped too, and at most MaxScan users of a document
# are read, kept or not. Whose a URI is, and whether the mixer
# may say so, is still the implementation's to judge, not the parser's.
#   coin::user_uri entity           -> 1 when a user's entity may be kept

namespace eval coin {
    variable NS_COIN urn:xmpp:coin:1
    variable NS_INFO urn:ietf:params:xml:ns:conference-info
    variable NS_JINGLE urn:xmpp:jingle:1
    # A mixer is not trusted with an unbounded document.
    variable MaxUsers 256
    variable MaxEndpoints 16
    variable MaxMedia 16
    # The <user/>s read of one document, kept or dropped: dropped ones do
    # not count against MaxUsers, but past this many nothing more is read.
    variable MaxScan [expr {4 * 256}]
}

proc coin::focus_node {isfocus} {
    variable NS_COIN
    j conference-info -ns $NS_COIN -isfocus [expr {$isfocus ? "true" : "false"}]
}

proc coin::parse_focus {jingleNode} {
    variable NS_COIN
    set n [lindex [xsearch $jingleNode conference-info -ns $NS_COIN] 0]
    if {$n eq ""} { return "" }
    expr {[xsearch $n -get @isfocus] in {true 1}}
}

proc coin::Text {node args} {
    variable NS_INFO
    set n $node
    foreach tag $args {
        set n [lindex [xsearch $n $tag -ns $NS_INFO] 0]
        if {$n eq ""} { return "" }
    }
    string trim [dict get $n body]
}

proc coin::info_node {info} {
    variable NS_INFO
    set i [dict merge {entity "" state full version "" subject "" display ""
        user_count "" users {}} $info]
    set attrs [list -entity [dict get $i entity] -state [dict get $i state]]
    if {[dict get $i version] ne ""} { lappend attrs -version [dict get $i version] }
    j conference-info -ns $NS_INFO {*}$attrs {
        if {[dict get $i subject] ne "" || [dict get $i display] ne ""} {
            j conference-description {
                if {[dict get $i display] ne ""} { j display-text -body [dict get $i display] }
                if {[dict get $i subject] ne ""} { j subject -body [dict get $i subject] }
            }
        }
        if {[dict get $i user_count] ne ""} {
            j conference-state { j user-count -body [dict get $i user_count] }
        }
        if {[llength [dict get $i users]]} {
            j users {
                foreach u [dict get $i users] {
                    j #as-is [coin::UserNode $u]
                }
            }
        }
    }
}

proc coin::UserNode {u} {
    set u [dict merge {entity "" state full display "" endpoints {}} $u]
    j user -entity [dict get $u entity] -state [dict get $u state] {
        if {[dict get $u display] ne ""} { j display-text -body [dict get $u display] }
        foreach ep [dict get $u endpoints] {
            set ep [dict merge {entity "" state "" display "" status "" when ""
                reason "" media {}} $ep]
            set attrs [list -entity [dict get $ep entity]]
            if {[dict get $ep state] ne ""} { lappend attrs -state [dict get $ep state] }
            j endpoint {*}$attrs {
                if {[dict get $ep display] ne ""} { j display-text -body [dict get $ep display] }
                if {[dict get $ep status] ne ""} { j status -body [dict get $ep status] }
                if {[dict get $ep when] ne "" || [dict get $ep reason] ne ""} {
                    j disconnection-info {
                        if {[dict get $ep when] ne ""} { j when -body [dict get $ep when] }
                        if {[dict get $ep reason] ne ""} { j reason -body [dict get $ep reason] }
                    }
                }
                foreach m [dict get $ep media] {
                    set m [dict merge {id "" type "" label "" display "" src_id "" status ""} $m]
                    j media -id [dict get $m id] {
                        if {[dict get $m display] ne ""} { j display-text -body [dict get $m display] }
                        if {[dict get $m type] ne ""} { j type -body [dict get $m type] }
                        if {[dict get $m label] ne ""} { j label -body [dict get $m label] }
                        if {[dict get $m src_id] ne ""} { j src-id -body [dict get $m src_id] }
                        if {[dict get $m status] ne ""} { j status -body [dict get $m status] }
                    }
                }
            }
        }
    }
}

proc coin::user_uri {entity} {
    # No control character anywhere: a CR or LF in a sip: or tel: rest
    # would ride into a host's display.
    if {[regexp {[[:cntrl:]]} $entity]} { return 0 }
    if {![regexp {^([A-Za-z][A-Za-z0-9+.-]*):(.+)$} $entity -> scheme rest]} { return 0 }
    switch -- [string tolower $scheme] {
        sip - sips - tel { return [expr {[string trim $rest] ne ""}] }
        xmpp {
            if {[catch {::tacky::XmppUri $entity} u]} { return 0 }
            set j [dict get $u jid]
            return [expr {$j ne "" && [jid valid $j]}]
        }
        default { return 0 }
    }
}

proc coin::parse_info {node} {
    variable NS_INFO
    variable MaxUsers
    variable MaxEndpoints
    variable MaxMedia
    variable MaxScan
    if {[dict get $node tag] ne "conference-info" || [dict get $node ns] ne $NS_INFO} {
        set node [lindex [xsearch $node conference-info -ns $NS_INFO] 0]
        if {$node eq ""} { return "" }
    }
    set state [xsearch $node -get @state]
    if {$state eq ""} { set state full }
    set info [dict create entity [xsearch $node -get @entity] state $state \
        version [xsearch $node -get @version] \
        subject [Text $node conference-description subject] \
        display [Text $node conference-description display-text] \
        user_count [Text $node conference-state user-count] users {}]
    set users [lindex [xsearch $node users -ns $NS_INFO] 0]
    if {$users eq ""} { return $info }
    set kept 0
    set dropped 0
    set first ""
    foreach u [lrange [xsearch $users user -ns $NS_INFO] 0 $MaxScan-1] {
        if {$kept >= $MaxUsers} break
        set uentity [xsearch $u -get @entity]
        if {![user_uri $uentity]} {
            if {!$dropped} { set first $uentity }
            incr dropped
            continue
        }
        incr kept
        set ustate [xsearch $u -get @state]
        if {$ustate eq ""} { set ustate full }
        set eps {}
        foreach ep [lrange [xsearch $u endpoint -ns $NS_INFO] 0 $MaxEndpoints-1] {
            set media {}
            foreach m [lrange [xsearch $ep media -ns $NS_INFO] 0 $MaxMedia-1] {
                lappend media [dict create id [xsearch $m -get @id] \
                    type [Text $m type] label [Text $m label] \
                    display [Text $m display-text] src_id [Text $m src-id] \
                    status [Text $m status]]
            }
            lappend eps [dict create entity [xsearch $ep -get @entity] \
                state [xsearch $ep -get @state] display [Text $ep display-text] \
                status [Text $ep status] \
                when [Text $ep disconnection-info when] \
                reason [Text $ep disconnection-info reason] media $media]
        }
        dict lappend info users [dict create entity $uentity \
            state $ustate display [Text $u display-text] endpoints $eps]
    }
    # One line a document, however many it dropped.
    if {$dropped} {
        jlog debug "coin: $dropped conference user(s) whose entity is no xmpp:, sip:, sips: or tel: URI dropped, the first: [string map {\r \\r \n \\n} [string range $first 0 80]]"
    }
    return $info
}
