# tacky::xmpp::chatmail::groups -- chatmail groups (chatmail spec 0.37
# "Groups"): the group id, where a message names it, and the member list's
# rules. No I/O.
#
#   groups::newId                 -> 22 characters of [0-9A-Za-z_-] (the
#                                    spec's 11 to 32), random
#   groups::idOk ID               -> 1 for a valid group id
#   groups::ofMsgid MSGID         -> the id in a Gr.<id>.<unique> Message-ID, or ""
#   groups::find H MSGID INREPLYTO REFERENCES
#       -> the group id a message names: Chat-Group-ID (H, the lower-cased
#          header dict), then the Message-ID, In-Reply-To and References
#          (the spec's order), "" for none
#   groups::apply MEMBERS H FROM TO SELF FIRST
#       -> {members M changes {{added A} {removed R} ...}}: the member list
#          (lower-cased addresses, SELF included when a member) after a
#          group message from FROM to the addresses TO with headers H.
#          FIRST says the group is new here: the list is then From and To.
#          Chat-Group-Member-Added adds every From/To address still missing
#          and the one named; Chat-Group-Member-Removed removes exactly the
#          one named; any other message changes nothing (the spec's "MUST
#          NOT construct the member list on other group messages").
#   groups::msgid DOMAIN ?GID?    -> a new Message-ID: Mr.<rand>@DOMAIN; with
#                                    GID the old Gr.<gid>.<rand>@DOMAIN, which
#                                    names the group to whoever carries the
#                                    mail (no longer written, still read)

namespace eval ::tacky::xmpp::chatmail::groups {}

proc ::tacky::xmpp::chatmail::groups::Rand {n} {
    string map {+ - / _ = ""} [binary encode base64 [::tacky::crypto::random $n]]
}

proc ::tacky::xmpp::chatmail::groups::newId {} {
    string range [Rand 18] 0 21
}

proc ::tacky::xmpp::chatmail::groups::idOk {id} {
    regexp {^[0-9A-Za-z_-]{11,32}$} $id
}

proc ::tacky::xmpp::chatmail::groups::ofMsgid {msgid} {
    if {[regexp {^Gr\.([0-9A-Za-z_-]{11,32})\.} $msgid -> id]} { return $id }
    return ""
}

proc ::tacky::xmpp::chatmail::groups::find {h msgid inReplyTo references} {
    set gid [string trim [dict getdef $h chat-group-id ""]]
    if {[idOk $gid]} { return $gid }
    foreach m [list $msgid {*}$inReplyTo {*}$references] {
        set g [ofMsgid $m]
        if {$g ne ""} { return $g }
    }
    return ""
}

proc ::tacky::xmpp::chatmail::groups::apply {members h from to self first} {
    set members [lsort -unique [lmap m $members { string tolower $m }]]
    set from [string tolower $from]
    set to [lmap t $to { string tolower $t }]
    set added [string tolower [::tacky::xmpp::chatmail::mime::msgid [dict getdef $h chat-group-member-added ""]]]
    set removed [string tolower [::tacky::xmpp::chatmail::mime::msgid [dict getdef $h chat-group-member-removed ""]]]
    set changes {}
    if {$first} {
        set new [lsort -unique [list $from {*}$to]]
        foreach m $new { if {$m ni $members} { lappend changes [list added $m] } }
        set members $new
    }
    if {$added ne ""} {
        foreach m [list $from {*}$to $added] {
            if {$m ne "" && $m ni $members} {
                lappend members $m
                lappend changes [list added $m]
            }
        }
    }
    if {$removed ne "" && $removed in $members} {
        set members [lsearch -all -inline -not -exact $members $removed]
        lappend changes [list removed $removed]
    }
    list members [lsort -unique $members] changes $changes
}

proc ::tacky::xmpp::chatmail::groups::msgid {domain {gid ""}} {
    set r [Rand 18]
    if {$gid ne ""} { return "Gr.$gid.$r@$domain" }
    return "Mr.$r@$domain"
}

namespace eval ::tacky::xmpp::chatmail::groups {
    namespace export *
    namespace ensemble create
}
