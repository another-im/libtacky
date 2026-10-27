# XEP-0488 MUC Token Invite (version 0.1.0, 2024-03-11): a skeleton since
# 1.1.6. Nothing here is called by the client: the wire methods (muc
# create_invite_link, revoke_invite_link, invite_links, join_by_link) answer
# "not implemented" (muc.tcl, reserved.tcl), nothing is sent and
# urn:xmpp:muc-token-invite:0 is not advertised. These are the builders and
# parsers of the spec's wire shapes, for the implementation to come.
#
# A room hands out an opaque token that admits whoever presents it as the
# password of a join (XEP-0045 §7.2.6), making them a member; `delay`
# (seconds) and `counter` (uses) bound it, whichever ends first. The token
# travels in an xmpp: URI's `password` parameter (§3.4), which is all a
# receiving client needs: no support of this XEP on its side.
#
#   ::tacky::muctoken::request ROOM ?-delay S? ?-counter N?
#                                       -> the <iq type='set'> asking ROOM for a token
#   ::tacky::muctoken::list_request ROOM -> the <iq type='get'> listing the tokens we may revoke
#   ::tacky::muctoken::revoke ROOM TOKEN -> the <iq type='set'> revoking TOKEN
#   ::tacky::muctoken::parse_token NODE -> {token T delay S counter N creator C}
#                                          from a <token/> (or an iq carrying one),
#                                          "" when there is none; an absent or
#                                          non-numeric limit reads ""
#   ::tacky::muctoken::parse_tokens NODE -> a list of those, from a <tokens/>
#                                          listing (or an iq carrying one)
#   ::tacky::muctoken::expired PRESENCE -> 1 when a join's error presence says
#                                          the token expired (<expired-token/>)
#   ::tacky::muctoken::uri ROOM TOKEN   -> xmpp:ROOM?join;password=TOKEN
#   ::tacky::muctoken::parse_uri URI    -> {room R token T}, "" when URI is not
#                                          a join URI with a password
#
# State and store hooks, empty until the implementation: what a token the
# account made is kept as, and what a join by link remembers.
#
#   ::tacky::muctoken::remember ACC ROOM TOKEN   no-op
#   ::tacky::muctoken::forget ACC ROOM TOKEN     no-op

namespace eval ::tacky {}
namespace eval ::tacky::muctoken {
    variable NS urn:xmpp:muc-token-invite:0
}

proc ::tacky::muctoken::Limits {node} {
    set out {}
    foreach a {delay counter} {
        set v [dict getdef [dict getdef $node attrs {}] $a ""]
        if {![string is digit -strict $v]} { set v "" }
        lappend out $a $v
    }
    return $out
}

proc ::tacky::muctoken::request {room args} {
    variable NS
    set attrs {}
    foreach {k v} $args {
        switch -- $k {
            -delay - -counter {
                if {![string is digit -strict $v]} {
                    error "request: $k must be a non-negative integer, not \"$v\""
                }
                lappend attrs [string range $k 1 end] $v
            }
            default { error "request: unknown option $k" }
        }
    }
    set opts [concat {*}[lmap {k v} $attrs {list @$k $v}]]
    j iq -type set -to $room { j request -ns $NS {*}$opts }
}

proc ::tacky::muctoken::list_request {room} {
    variable NS
    j iq -type get -to $room { j tokens -ns $NS }
}

proc ::tacky::muctoken::revoke {room token} {
    variable NS
    j iq -type set -to $room { j revoke -ns $NS -body $token }
}

proc ::tacky::muctoken::parse_token {node} {
    variable NS
    if {[dict get $node tag] ne "token" || [dict get $node ns] ne $NS} {
        set node [lindex [xsearch $node token -ns $NS] 0]
        if {$node eq ""} { return "" }
    }
    set token [string trim [dict get $node body]]
    if {$token eq ""} { return "" }
    dict create token $token {*}[Limits $node] \
        creator [dict getdef [dict get $node attrs] creator ""]
}

# A <token/> inside <tokens/> inherits the wrapper's namespace, which the
# parsed node carries on each child.
proc ::tacky::muctoken::parse_tokens {node} {
    variable NS
    if {[dict get $node tag] ne "tokens" || [dict get $node ns] ne $NS} {
        set node [lindex [xsearch $node tokens -ns $NS] 0]
        if {$node eq ""} { return {} }
    }
    set out {}
    foreach t [xsearch $node token] {
        set d [parse_token $t]
        if {$d ne ""} { lappend out $d }
    }
    return $out
}

proc ::tacky::muctoken::expired {presence} {
    variable NS
    set err [lindex [xsearch $presence error] 0]
    if {$err eq ""} { return 0 }
    expr {[llength [xsearch $err expired-token -ns $NS]] > 0}
}

# The xmpp: URIs go through roster.tcl's one RFC 5122 reader and writer
# (::tacky::XmppUri, ::tacky::UriEncode): the token is data, escaped
# outside RFC 3986's unreserved set, never run through subst.
# The room's JID is written as it is, as the spec's example has it, unless
# it holds a character that would end the path.
proc ::tacky::muctoken::uri {room token} {
    if {[regexp {[?#;%/\s]} $room]} { set room [::tacky::UriEncode $room] }
    return "xmpp:$room?join;password=[::tacky::UriEncode $token]"
}

proc ::tacky::muctoken::parse_uri {uri} {
    if {[catch {::tacky::XmppUri $uri} u]} { return "" }
    set token [dict getdef [dict get $u params] password ""]
    if {[dict get $u action] ne "join" || $token eq "" || [dict get $u jid] eq ""} {
        return ""
    }
    dict create room [dict get $u jid] token $token
}

proc ::tacky::muctoken::remember {acc room token} {}
proc ::tacky::muctoken::forget {acc room token} {}
