# XEP-0488 MUC Token Invite (version 0.1.0, 2024-03-11), since 1.2.0 (a
# skeleton since 1.1.6): the builders and parsers muc.tcl's
# create_invite_link, revoke_invite_link, invite_links and join_by_link
# send and read. urn:xmpp:muc-token-invite:0 is the room's feature; a
# client advertises nothing.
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
# Store hooks, still empty: nothing of a token is kept here, the room's
# listing (invite_links) is asked each time.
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
# The room's JID is the path (::tacky::XmppUriPath): as it is, as the spec's
# example has it, but for what a path cannot hold.
proc ::tacky::muctoken::uri {room token} {
    return "xmpp:[::tacky::XmppUriPath $room]?join;password=[::tacky::UriEncode $token]"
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

# The room module's part `links`: invite links made, listed, taken back and joined by.

tacky::type tacky_muc_links {
    option -client -readonly yes
    option -muc -readonly yes

    variable client
    variable muc

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set muc $options(-muc)
    }

    # -- XEP-0488 MUC Token Invite (since 1.2.0) ---------------------------
    #
    # Join-by-link (roominvite.tcl builds and reads the wire shapes,
    # urn:xmpp:muc-token-invite:0). create_invite_link asks the room for a
    # token that admits whoever presents it as a join's password (making
    # them a member), ?-expires seconds? its `delay`, ?-reusable 0|1? no
    # `counter` or 1 (single-use by default), and answers the xmpp: URI
    # carrying it; revoke_invite_link withdraws one (a token or that URI);
    # invite_links lists those the room lets us revoke; join_by_link joins
    # the room such a URI names, the token as the join's password (a MUX
    # room, its disco#info asked first: by mux's native join, the lobby
    # then joined without one), and answers the room's JID; an expired
    # token is told as such. A room whose
    # disco#info has answered without the feature is not asked. The URI is
    # all an invitee's client needs, whether it speaks this XEP or not.

    method create_invite_link {args} {
        array set opts {-command "" -onerror "" -expires "" -reusable 0}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client muc create_invite_link \
                $opts(-command) $opts(-onerror)]
        set room [$self TokenRoom $opts(-jid)]
        set req {}
        if {$opts(-expires) ne ""} {
            if {![string is entier -strict $opts(-expires)] || $opts(-expires) <= 0} {
                error "muc create_invite_link: -expires is a number of seconds"
            }
            lappend req -delay $opts(-expires)
        }
        if {![string is true -strict $opts(-reusable)]} { lappend req -counter 1 }
        set iq [::tacky::muctoken::request $room {*}$req]
        $client iq request -type set -to $room -payload [lindex [dict get $iq children] 0] \
            -command [mymethod OnTokenMade $room $opts(-command) $opts(-onerror)]
    }

    method OnTokenMade {room command onerror stanza} {
        if {[$self TokenRefused $onerror $stanza "The room made no invite link"]} return
        set t [::tacky::muctoken::parse_token $stanza]
        if {$t eq ""} {
            $muc Refuse $onerror "The room answered without a token"
            return
        }
        if {$command ne ""} { {*}$command [::tacky::muctoken::uri $room [dict get $t token]] }
    }

    method revoke_invite_link {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client muc revoke_invite_link \
                $opts(-command) $opts(-onerror)]
        set room [$self TokenRoom $opts(-jid)]
        set token $opts(-token)
        set u [::tacky::muctoken::parse_uri $token]
        if {$u ne ""} { set token [dict get $u token] }
        if {[string trim $token] eq ""} { error "muc revoke_invite_link: -token is empty" }
        set iq [::tacky::muctoken::revoke $room $token]
        $client iq request -type set -to $room -payload [lindex [dict get $iq children] 0] \
            -command [mymethod OnTokenRevoked $opts(-command) $opts(-onerror)]
    }

    method OnTokenRevoked {command onerror stanza} {
        if {[$self TokenRefused $onerror $stanza "The room did not revoke the link"]} return
        if {$command ne ""} { {*}$command "" }
    }

    method invite_links {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client muc invite_links $opts(-command) $opts(-onerror)]
        set room [$self TokenRoom $opts(-jid)]
        set iq [::tacky::muctoken::list_request $room]
        $client iq request -type get -to $room -payload [lindex [dict get $iq children] 0] \
            -command [mymethod OnTokenList $room $opts(-command) $opts(-onerror)]
    }

    method OnTokenList {room command onerror stanza} {
        if {[$self TokenRefused $onerror $stanza "The room listed no invite links"]} return
        set out {}
        foreach t [::tacky::muctoken::parse_tokens $stanza] {
            set l [dict create token [dict get $t token] \
                uri [::tacky::muctoken::uri $room [dict get $t token]]]
            if {[dict get $t delay] ne ""} { dict set l expires_in [dict get $t delay] }
            if {[dict get $t counter] ne ""} { dict set l uses_left [dict get $t counter] }
            if {[dict get $t creator] ne ""} { dict set l creator [dict get $t creator] }
            lappend out $l
        }
        if {$command ne ""} { {*}$command $out }
    }

    method join_by_link {args} {
        array set opts {-command "" -onerror "" -nick ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client muc join_by_link $opts(-command) $opts(-onerror)]
        set u [::tacky::muctoken::parse_uri $opts(-uri)]
        if {$u eq ""} { error "muc join_by_link: not an invite link (xmpp:room?join;password=TOKEN)" }
        if {[catch {::tacky::InvitedRoom [dict get $u room]} room] || [jid resource [dict get $u room]] ne ""} {
            error "muc join_by_link: the link names no room"
        }
        set nick $opts(-nick)
        if {$nick eq ""} { catch {set nick [$client bookmarks default_nick]} }
        if {$nick eq ""} { set nick [jid username [$client cget -jid]] }
        # A room with a way of its own (`roomWay`) takes the token its way; any
        # other takes it as the password.
        set link [list $room [dict get $u token] $nick $opts(-command) $opts(-onerror)]
        try {
            set way [$client ask of roomWay $room]
            if {$way ne "" && [{*}$way byLink {*}$link [mymethod LinkJoin {*}$link]]} return
        } on error {text opt} {
            if {$opts(-onerror) eq ""} { return -options $opt $text }
            {*}$opts(-onerror) $text
            return
        }
        $self LinkJoin {*}$link
    }

    # join_by_link once the room is known: natively for a MUX room (its
    # disco#info answer $stanza learnt first), else with the token as the
    # password (also when the disco#info was refused or never came).
    method LinkJoin {room token nick command onerror} {
        $muc join -jid $room -nick $nick -password $token \
            -command [list apply {{cmd room r} { if {$cmd ne ""} { {*}$cmd $room } }} $command $room] \
            -onerror $onerror
    }

    # The room a token request goes to: a bare JID, and one whose
    # disco#info, if in, offers token invites.
    method TokenRoom {jid} {
        set room [jid norm $jid]
        if {![jid valid $room] || [jid resource $room] ne ""} {
            error "muc: -jid is a room's bare JID"
        }
        if {![$muc MayHave $room urn:xmpp:muc-token-invite:0]} {
            error "The room does not hand out invite links (XEP-0488)"
        }
        return $room
    }

    # 1 when $stanza is a refusal (told to $onerror): an error iq, or, as the
    # specification's examples write it, a result carrying an <error/>.
    method TokenRefused {onerror stanza fallback} {
        if {[xsearch $stanza -get @type] ne "error" && [xsearch $stanza error] eq ""} { return 0 }
        set err [stanza_error $stanza]
        set text [dict get $err text]
        if {$text eq ""} {
            set text [switch -- [dict get $err condition] {
                forbidden { string cat "The room does not let us manage invite links" }
                item-not-found { string cat "No such invite link" }
                feature-not-implemented - service-unavailable {
                    string cat "The room does not hand out invite links (XEP-0488)" }
                default { string cat "$fallback ([dict get $err condition])" }
            }]
        }
        $muc Refuse $onerror $text
        return 1
    }
}

namespace eval ::tacky_muc_links { namespace path [list ::tacky_muc {*}[namespace path]] }
