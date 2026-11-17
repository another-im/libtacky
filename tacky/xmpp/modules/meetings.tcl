if 0 {
    tacky_meetings - XEP-0483 HTTP Online Meetings (0.2.0, Experimental),
    since 1.2.0 (reserved in the wire API, with a skeleton, at 1.1.6).

    `services` asks the account's server's disco#info for the meeting
    types it offers to create (urn:xmpp:http:online-meetings#<type> beside
    urn:xmpp:http:online-meetings:initiate:0, e.g. jitsi or galene);
    `create` asks it for a meeting of one (an IQ get of
    <query xmlns='urn:xmpp:http:online-meetings:0' type id><desc/></query>)
    and answers the Meeting: url (the invitation's <external uri/>, what
    others join) and initiate_url (what creates it, the requester's first
    visit), each standing in for the other; a refusal reaches -onerror
    with the server's text, and a quota's <retry stamp/> after it.
    Joining is the host's: it opens the URL, outside Tacky.

    `invite` sends a contact or a room an XEP-0482 <invite/> carrying
    <external uri/> and <meeting/>, with the XEP-0066 and body fallbacks
    (section 5.1), and answers its message id; `retract` withdraws one we
    sent, `accept` (with the meeting's <external/> and <meeting/>),
    `reject` and `leave` answer one we received. message.tcl Classify hands
    every <invite/> with an <external/> and every call-invites answer here:
    an invitation from someone else arriving live and undelayed is
    <Invited> (its row is stored as before, the body fallback); an answer
    naming an invitation we sent, from the one it went to (in a room, from
    the room), is <Answered>, and a retract naming one we received, from
    its sender, <Retracted>. Invitations are remembered in memory, the
    newest MAX_INVITES, keyed by their message id; a received one's
    retract is believed from its sender only (in a room, the occupant by
    its occupant id, else its nick). A call invite to a Muji
    room (XEP-0272) is groupcall's, never ours. We advertise
    urn:xmpp:http:online-meetings:invite:0.

    Missing (WIP): the server's disco#items providers are not walked (the
    server itself is asked, as XEP-0483 says it SHOULD list itself);
    remembered invitations do not outlive the process; a peer's caps are
    not asked before inviting it; invitations and answers in an OMEMO
    chat (an envelope for them): there every one of them is refused
    ({MEETINGS ENCRYPTED}) rather than sent in the clear, the URL being the
    meeting's bearer secret.

    Tacky API:
        tacky meetings services -acc $acc            -> list of meeting types
        tacky meetings create -acc $acc -type $type ?-id $name? ?-desc $text?
                                                     -> Meeting
        tacky meetings invite -acc $acc -jid $who -url $url -type $type ?-desc $text?
                                                     -> the invite message's id
        tacky meetings retract -acc $acc -jid $who -id $inviteId
        tacky meetings accept  -acc $acc -jid $who -id $inviteId
        tacky meetings reject  -acc $acc -jid $who -id $inviteId
        tacky meetings leave   -acc $acc -jid $who -id $inviteId

    Events:
        tacky listen meetings <Invited>   ;# -acc -jid -id -meeting
        tacky listen meetings <Answered>  ;# -acc -jid -id -answer accept|reject|left
        tacky listen meetings <Retracted> ;# -acc -jid -id

    The pure procs (since 1.1.6):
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
    variable client

    # id -> {chat jid direction in|out meeting M}, the newest MAX_INVITES.
    variable Invites {}

    typevariable MAX_INVITES 64

    constructor args {
        $self configurelist $args
        set client $options(-client)
        $client caps addFeature $::meetings::NS_INVITE
    }

    method Domain {} { jid domain [jid bare [$client cget -jid]] }

    # The chat a host names: a room's ?join form, or a bare JID that is a
    # room we know made one; else the bare JID.
    method Chat {jid} {
        if {[string match {*\?join} $jid]} {
            regsub {\?join$} $jid {} room
            return "[jid norm [jid bare $room]]?join"
        }
        set bare [jid norm [jid bare $jid]]
        if {[catch {$client message IsKnownRoom $bare} known] == 0 && $known} {
            return ${bare}?join
        }
        return $bare
    }

    proc NewId {} {
        if {[catch {binary encode hex [::tacky::omemo::random 8]} id]} {
            set id [format %08x%08x [expr {int(rand() * 0xffffffff)}] [clock clicks]]
        }
        return meet-$id
    }

    # A meeting's URL is its bearer secret (XEP-0483 section 8), and an
    # accept repeats it. Nothing here can be sealed (OMEMO 0.3 seals a
    # <body/> alone, and these messages bypass message.tcl's envelope), so
    # in a chat whose OMEMO is on every meeting message is refused
    # ({MEETINGS ENCRYPTED}) rather than sent in the clear beside the
    # chat's sealed ones, as webxdc.tcl did before it sealed its own (1.3.0).
    method RefuseEncrypted {what chat} {
        if {![$client has omemo]} return
        if {[catch {$client omemo IsEnabled $chat} on] || !$on} return
        return -code error -errorcode {MEETINGS ENCRYPTED} \
            "meetings $what: $chat is encrypted, and the meeting would go in the clear"
    }

    method Send {what chat id kids} {
        $self RefuseEncrypted $what $chat
        if {[string match {*\?join} $chat]} {
            regsub {\?join$} $chat {} to
            set type groupchat
        } else {
            set to $chat
            set type chat
        }
        set m [j message -to $to -type $type -id $id]
        dict set m children [list {*}$kids [j origin-id -ns urn:xmpp:sid:0 -id $id] \
            [j store -ns urn:xmpp:hints]]
        $client write $m
    }

    # Who sent a message of $chat: the chat itself for a contact's (any of
    # its resources), in a room the occupant (its occupant id, else
    # room/nick).
    method Sender {chat msgNode} {
        if {![string match {*\?join} $chat]} { return $chat }
        set who ""
        catch {set who [dict get [$client message resolveSender $chat $msgNode] sender_id]}
        if {$who eq ""} { set who [xsearch $msgNode -get @from] }
        return $who
    }

    method Remember {id chat direction meeting {from ""}} {
        dict set Invites $id [dict create chat $chat direction $direction meeting $meeting from $from]
        while {[dict size $Invites] > $MAX_INVITES} {
            set Invites [dict remove $Invites [lindex [dict keys $Invites] 0]]
        }
    }

    method services {args} {
        set opts [dict merge {-command "" -onerror ""} $args]
        dict set opts -onerror [tacky_onerror $client meetings services \
                [dict get $opts -command] [dict get $opts -onerror]]
        $client iq request -type get -to [$self Domain] \
            -payload [j query -ns http://jabber.org/protocol/disco#info] \
            -command [mymethod OnServices [dict get $opts -command] [dict get $opts -onerror]]
        return
    }

    method OnServices {command onerror stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            if {$onerror ne ""} { {*}$onerror [stanza_error_text $stanza] }
            return
        }
        set feats [xsearch $stanza query -ns http://jabber.org/protocol/disco#info \
            feature -gather @var]
        if {$command ne ""} { {*}$command [meetings::types $feats] }
    }

    method create {args} {
        set opts [dict merge {-id "" -desc "" -command "" -onerror ""} $args]
        dict set opts -onerror [tacky_onerror $client meetings create \
                [dict get $opts -command] [dict get $opts -onerror]]
        set type [string trim [dict get $opts -type]]
        if {$type eq "" || ![regexp {^[A-Za-z0-9._-]{1,64}$} $type]} {
            error "meetings create: -type is a meeting service type such as jitsi"
        }
        $client iq request -type get -to [$self Domain] \
            -payload [meetings::request_node $type [dict get $opts -id] [dict get $opts -desc]] \
            -command [mymethod OnCreated $type [dict get $opts -command] [dict get $opts -onerror]]
        return
    }

    method OnCreated {mtype command onerror stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            set text [stanza_error_text $stanza]
            set retry [meetings::parse_retry $stanza]
            if {$retry ne ""} { append text " (retry at $retry)" }
            if {$onerror ne ""} { {*}$onerror $text }
            return
        }
        set q [lindex [xsearch $stanza query -ns $::meetings::NS] 0]
        set m [expr {$q eq "" ? "" : [meetings::parse_result $q]}]
        if {$m eq "" || ![ValidUrl [dict get $m url]]
                || ([dict get $m initiate_url] ne "" && ![ValidUrl [dict get $m initiate_url]])} {
            if {$onerror ne ""} { {*}$onerror "the server answered no meeting" }
            return
        }
        if {[dict get $m type] eq ""} { dict set m type $mtype }
        if {$command ne ""} { {*}$command $m }
    }

    # A URL a host may open: https, or a web+ protocol handler (XEP-0483
    # section 4), with nothing that could break out of an attribute.
    proc ValidUrl {url} {
        expr {[regexp -nocase {^(https://|web\+[a-z]+:)[^\s<>"]+$} $url]}
    }

    tackymethod invite {args} {
        set opts [dict merge {-desc ""} $args]
        set chat [$self Chat [dict get $args -jid]]
        set url [string trim [dict get $opts -url]]
        if {![ValidUrl $url]} { error "meetings invite: -url is an https or web+ URL" }
        set meeting [dict create type [dict get $opts -type] url $url initiate_url "" \
            desc [dict get $opts -desc]]
        set id [NewId]
        $self Send invite $chat $id [meetings::invite_children $meeting]
        $self Remember $id $chat out $meeting
        return $id
    }

    method Answer {kind args} {
        set chat [$self Chat [dict get $args -jid]]
        set id [dict get $args -id]
        if {$id eq ""} { error "meetings $kind: -id is required" }
        set meeting ""
        if {[dict exists $Invites $id]} { set meeting [dict get $Invites $id meeting] }
        set wire [expr {$kind eq "leave" ? "left" : $kind}]
        $self Send $kind $chat [NewId] [list [meetings::answer_node $wire $id $meeting]]
        return ""
    }

    tackymethod retract {args} { $self Answer retract {*}$args }
    tackymethod accept {args} { $self Answer accept {*}$args }
    tackymethod reject {args} { $self Answer reject {*}$args }
    tackymethod leave {args} { $self Answer leave {*}$args }

    # A message of $chat carrying an <invite/> with an <external/> or a
    # call-invites answer (message.tcl Classify); $isOwn for ours (another
    # device's, a reflection), $live for one arriving now, undelayed.
    method Observe {chat msgNode isOwn live} {
        set inv [meetings::parse_invite $msgNode]
        if {$inv ne ""} {
            # A Muji room's invite is a group call's (groupcall.tcl).
            if {[xsearch $msgNode invite -ns $::meetings::NS_CALL_INVITES \
                    muji -ns urn:xmpp:jingle:muji:0] ne ""} return
            set id [dict get $inv id]
            if {$id eq "" || ![ValidUrl [dict get $inv meeting url]]} return
            if {[dict exists $Invites $id]} return
            $self Remember $id $chat [expr {$isOwn ? "out" : "in"}] [dict get $inv meeting] \
                [expr {$isOwn ? "" : [$self Sender $chat $msgNode]}]
            if {!$isOwn && $live} {
                $client emit meetings <Invited> -jid $chat -id $id -meeting [dict get $inv meeting]
            }
            return
        }
        set a [meetings::parse_answer $msgNode]
        if {$a eq "" || $isOwn} return
        set id [dict get $a id]
        if {![dict exists $Invites $id]} return
        set known [dict get $Invites $id]
        # Believed only from the other side of the invitation: the chat it
        # went to (or came from).
        if {[dict get $known chat] ne $chat} return
        set kind [dict get $a kind]
        if {$kind eq "retract"} {
            if {[dict get $known direction] ne "in"} return
            # In a room, the occupant who invited, not any other.
            if {[dict get $known from] ne "" && [$self Sender $chat $msgNode] ne [dict get $known from]} return
            dict unset Invites $id
            $client emit meetings <Retracted> -jid $chat -id $id
            return
        }
        if {[dict get $known direction] ne "out"} return
        $client emit meetings <Answered> -jid $chat -id $id -answer $kind
    }
}
