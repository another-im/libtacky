if 0 {
    tacky_meetings - XEP-0483 HTTP Online Meetings (0.2.0, Experimental).
    Reserved in the wire API since 1.1.6 with a skeleton: the namespaces,
    the request, result, invitation and answer builders and parsers, as
    pure procs below (namespace meetings); no protocol logic.

    What it will do: ask the account's server (or a service its disco#items
    names) for an online meeting of a type it offers (urn:xmpp:http:
    online-meetings#<type> beside urn:xmpp:http:online-meetings:initiate:0,
    e.g. jitsi or galene), answering the meeting's URL and, where the server
    gives one, the URL that creates it; invite contacts or a room with an
    XEP-0482 <invite/> carrying <external uri/> and <meeting/> (plus the OOB
    and body fallbacks), and read such invitations and their accept, reject,
    left and retract answers. Joining a meeting is the host's: a browser or
    a frame opening the URL, outside Tacky. A cheap fallback for group calls
    on servers without Muji peers (XEP-0272).

    Invitations already reach a host today as XEP-0482 call invites when
    they name a Muji room; one carrying only <external/> is ignored as it
    was before 1.1.6.

    Tacky API (every method answers the error
    "not implemented: meetings <method> (XEP-0483; reserved in the API at 1.1.6)"
    through -onerror, or <MethodError> without one):
        tacky meetings services -acc $acc            -> list of meeting types
        tacky meetings create -acc $acc -type $type ?-id $name? ?-desc $text?
                                                     -> Meeting
        tacky meetings invite -acc $acc -jid $who -url $url -type $type ?-desc $text?
                                                     -> the invite message's id
        tacky meetings retract -acc $acc -jid $who -id $inviteId
        tacky meetings accept  -acc $acc -jid $who -id $inviteId
        tacky meetings reject  -acc $acc -jid $who -id $inviteId
        tacky meetings leave   -acc $acc -jid $who -id $inviteId

    Events (reserved; never emitted yet):
        tacky listen meetings <Invited>   ;# -acc -jid -id -meeting
        tacky listen meetings <Answered>  ;# -acc -jid -id -answer accept|reject|left
        tacky listen meetings <Retracted> ;# -acc -jid -id

    A stub sends nothing, registers no handler and advertises no disco
    feature (neither :initiate:0 nor :invite:0).

    The skeleton's pure procs (nothing calls them yet):
        meetings::types features         -> the meeting types a disco#info's
                                            features offer for initiation
        meetings::request_node type ?id? ?desc?
                                         -> the IQ get's <query/>
        meetings::parse_request query    -> {type id desc}
        meetings::parse_result query     -> Meeting dict, "" without a url
        meetings::parse_retry iq         -> the <retry stamp/> of an error, ""
        meetings::invite_children meeting
                                         -> <invite/>, the OOB <x/>, <body/>
        meetings::parse_invite msgNode   -> {id meeting} or "" (no <external/>)
        meetings::answer_node kind id ?meeting?
                                         -> <accept|reject|left|retract id/>
        meetings::parse_answer msgNode   -> {kind id meeting} or ""

    A Meeting dict: type url initiate_url desc (all strings, "" when absent).
}

namespace eval meetings {
    variable NS urn:xmpp:http:online-meetings:0
    variable NS_INITIATE urn:xmpp:http:online-meetings:initiate:0
    variable NS_INVITE urn:xmpp:http:online-meetings:invite:0
    variable NS_TYPE_PREFIX urn:xmpp:http:online-meetings#
    variable NS_CALL_INVITES urn:xmpp:call-invites:0
    variable NS_OOB jabber:x:oob
}

proc meetings::types {features} {
    variable NS_INITIATE
    variable NS_TYPE_PREFIX
    if {$NS_INITIATE ni $features} { return {} }
    set out {}
    foreach f $features {
        if {[string first $NS_TYPE_PREFIX $f] != 0} continue
        set t [string range $f [string length $NS_TYPE_PREFIX] end]
        if {$t ne "" && $t ni $out} { lappend out $t }
    }
    return $out
}

proc meetings::request_node {type {id ""} {desc ""}} {
    variable NS
    set attrs [list -type $type]
    if {$id ne ""} { lappend attrs -id $id }
    j query -ns $NS {*}$attrs {
        if {$desc ne ""} { j desc -body $desc }
    }
}

proc meetings::parse_request {query} {
    variable NS
    dict create type [xsearch $query -get @type] id [xsearch $query -get @id] \
        desc [string trim [xsearch $query desc -ns $NS -get body]]
}

# A result's Meeting: url is the invitation's <external uri/> (what others
# join), initiate_url the <initiate><url/> (what creates the meeting, the
# requester's first visit), each standing in for the other when one is
# missing; the type and description from whichever names them. "" when
# neither gives a URL.
proc meetings::parse_result {query} {
    variable NS
    variable NS_CALL_INVITES
    set m [dict create type "" url "" initiate_url "" desc ""]
    set ini [lindex [xsearch $query initiate -ns $NS] 0]
    if {$ini ne ""} {
        dict set m type [xsearch $ini -get @type]
        dict set m initiate_url [string trim [xsearch $ini url -ns $NS -get body]]
        dict set m desc [string trim [xsearch $ini desc -ns $NS -get body]]
    }
    set inv [lindex [xsearch $query invite -ns $NS_CALL_INVITES] 0]
    if {$inv ne ""} {
        set inner [ParseInviteBody $inv]
        foreach k {type desc} {
            if {[dict get $m $k] eq ""} { dict set m $k [dict get $inner $k] }
        }
        dict set m url [dict get $inner url]
    }
    if {[dict get $m url] eq ""} { dict set m url [dict get $m initiate_url] }
    if {[dict get $m url] eq ""} { return "" }
    return $m
}

# {type url desc} of an <invite/> or <accept/>'s <external/> and <meeting/>.
proc meetings::ParseInviteBody {node} {
    variable NS
    variable NS_CALL_INVITES
    set url [xsearch $node external -ns $NS_CALL_INVITES -get @uri]
    # The XEP's own <accept/> example writes <meeting/> without a namespace,
    # so inside call-invites' it is read in either.
    set mt [lindex [xsearch $node meeting -ns $NS] 0]
    if {$mt eq ""} { set mt [lindex [xsearch $node meeting -ns $NS_CALL_INVITES] 0] }
    set type ""
    set desc ""
    if {$mt ne ""} {
        set type [xsearch $mt -get @type]
        set desc [xsearch $mt -get @desc]
    }
    dict create type $type url $url desc $desc
}

proc meetings::parse_retry {iq} {
    variable NS
    set err [lindex [xsearch $iq error] 0]
    if {$err eq ""} { return "" }
    xsearch $err retry -ns $NS -get @stamp
}

proc meetings::MeetingChildren {meeting} {
    variable NS
    variable NS_CALL_INVITES
    set m [dict merge {type "" url "" desc ""} $meeting]
    set attrs [list -type [dict get $m type]]
    if {[dict get $m desc] ne ""} { lappend attrs -desc [dict get $m desc] }
    list [j external -ns $NS_CALL_INVITES -uri [dict get $m url]] \
        [j meeting -ns $NS {*}$attrs]
}

# The children of an invitation message (XEP-0483 §5.1): the XEP-0482
# <invite/>, and the XEP-0066 and body fallbacks for a client without it.
proc meetings::invite_children {meeting} {
    variable NS_CALL_INVITES
    variable NS_OOB
    set m [dict merge {type "" url "" desc ""} $meeting]
    set kids [MeetingChildren $m]
    set inv [j invite -ns $NS_CALL_INVITES {
        foreach k $kids { j #as-is $k }
    }]
    set oob [j x -ns $NS_OOB {
        j url -body [dict get $m url]
        if {[dict get $m desc] ne ""} { j desc -body [dict get $m desc] }
    }]
    if {[dict get $m desc] ne ""} {
        set text "You are invited to join '[dict get $m desc]' at [dict get $m url]"
    } else {
        set text "You are invited to join a meeting at [dict get $m url]"
    }
    list $inv $oob [j body -body $text]
}

# {id meeting} of a message's meeting invitation (its own id, as the
# answers name it), or "" when it has no <invite/> with an <external/>.
proc meetings::parse_invite {msgNode} {
    variable NS_CALL_INVITES
    set inv [lindex [xsearch $msgNode invite -ns $NS_CALL_INVITES] 0]
    if {$inv eq ""} { return "" }
    set m [ParseInviteBody $inv]
    if {[dict get $m url] eq ""} { return "" }
    dict set m initiate_url ""
    dict create id [xsearch $msgNode -get @id] meeting $m
}

proc meetings::answer_node {kind id {meeting ""}} {
    variable NS_CALL_INVITES
    if {$kind ni {accept reject left retract}} {
        error "meetings::answer_node: kind is accept, reject, left or retract"
    }
    set kids {}
    if {$kind eq "accept" && $meeting ne ""} { set kids [MeetingChildren $meeting] }
    j $kind -ns $NS_CALL_INVITES -id $id {
        foreach k $kids { j #as-is $k }
    }
}

proc meetings::parse_answer {msgNode} {
    variable NS_CALL_INVITES
    foreach kind {accept reject left retract} {
        set n [lindex [xsearch $msgNode $kind -ns $NS_CALL_INVITES] 0]
        if {$n eq ""} continue
        set id [xsearch $n -get @id]
        if {$id eq ""} { return "" }
        set m ""
        if {$kind eq "accept"} {
            set m [ParseInviteBody $n]
            if {[dict get $m url] eq ""} { set m "" }
        }
        return [dict create kind $kind id $id meeting $m]
    }
    return ""
}

snit::type tacky_meetings {
    option -client -readonly yes

    constructor args {
        $self configurelist $args
    }

    tackymethod services {args} {
        tacky_not_implemented "meetings services" XEP-0483 1.1.6
    }

    tackymethod create {args} {
        tacky_not_implemented "meetings create" XEP-0483 1.1.6
    }

    tackymethod invite {args} {
        tacky_not_implemented "meetings invite" XEP-0483 1.1.6
    }

    tackymethod retract {args} {
        tacky_not_implemented "meetings retract" XEP-0483 1.1.6
    }

    tackymethod accept {args} {
        tacky_not_implemented "meetings accept" XEP-0483 1.1.6
    }

    tackymethod reject {args} {
        tacky_not_implemented "meetings reject" XEP-0483 1.1.6
    }

    tackymethod leave {args} {
        tacky_not_implemented "meetings leave" XEP-0483 1.1.6
    }

    # --- Hooks of the implementation to come (skeleton since 1.1.6) -------
    # Nothing calls these: message.tcl does not hand call-invites with an
    # <external/> here, and nothing is advertised.

    # A message carrying a meeting invitation or an answer to one: file it
    # (no table yet) and emit <Invited>, <Answered> or <Retracted>. The
    # sender is checked against the invitation's own peer before an answer
    # or a retract is believed.
    method OnMessage {from msgNode} {}

    # Remember an invitation sent or received, keyed by its message id.
    method StoreInvite {jid id meeting direction} {}
}
