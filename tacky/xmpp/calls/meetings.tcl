if 0 {
    tacky_meetings - XEP-0483 HTTP Online Meetings (0.2.0, Experimental),
    since 1.2.0 (reserved in the wire API, with a skeleton, at 1.1.6).

    `services` asks the account's server's disco#info for the meeting
    types it offers to create (urn:xmpp:http:online-meetings#<type> beside
    urn:xmpp:http:online-meetings:initiate:0, e.g. jitsi or galene), and
    since 1.3.0 walks its disco#items (the first MAX_ITEMS without a node,
    each asked disco#info) for other providers, answering every type once;
    `providers` answers the same walk as {jid types} each, the server
    first. `create` asks -to, else the provider the last walk found for
    the type, else the server, for a meeting of one (an IQ get of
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
    its sender, <Retracted>. Invitations are remembered, the
    newest MAX_INVITES (256), keyed by their message id, and since 1.3.0
    kept in the account's store (module_state meetings/inv:<id>), so a
    restart forgets none; a received one's
    retract is believed from its sender only (in a room, the occupant by
    its occupant id, else its nick). A call invite to a Muji
    room (XEP-0272) is groupcall's, never ours. We advertise
    urn:xmpp:http:online-meetings:invite:0.

    In a chat whose OMEMO is on, every one of them goes sealed in an OMEMO
    2 envelope as groupcall's call messages do (RefuseEncrypted, Send),
    or is refused ({MEETINGS ENCRYPTED}) where no device can read one; an
    enveloped invitation or answer is read as a clear one is. A received
    invitation that came sealed is taken back only by a sealed retract
    (since 1.4.0), and one of ours that went sealed is answered only by a
    sealed answer (since 1.5.0): the id either is named by may stand beside
    the ciphertext, for any server to read. For the same reason an
    invitation in the clear that names a message which came sealed is not
    told, and one that came sealed takes the place of a clear one that had
    its id first. <Invited> says what it came under (-encryption), as a row
    does.

    An invitation is a row of its chat, ours too (since 1.5-rc10): the
    message's `meeting` is {id type url desc state}, its id what the
    methods below take, its state `pending` until it was `accepted`,
    `rejected`, `left` or `retracted` (RowInvite, Move). Ours goes as any
    message does (message send): a pending row while the keys of the chat's
    devices are fetched, a failed one when nobody can read it. In a room
    whom of the others answered ours is <Answered>'s alone.

    Missing (WIP): a peer's caps are not asked before inviting it.

    Tacky API:
        tacky meetings services -acc $acc            -> list of meeting types
        tacky meetings providers -acc $acc           -> list of {jid types}
        tacky meetings create -acc $acc -type $type ?-id $name? ?-desc $text? ?-to $jid?
                                                     -> Meeting
        tacky meetings invite -acc $acc -jid $who -url $url -type $type ?-desc $text?
                                                     -> the invite message's id
        tacky meetings retract -acc $acc -jid $who -id $inviteId
        tacky meetings accept  -acc $acc -jid $who -id $inviteId
        tacky meetings reject  -acc $acc -jid $who -id $inviteId
        tacky meetings leave   -acc $acc -jid $who -id $inviteId

    Events:
        tacky listen meetings <Invited>   ;# -acc -jid -id -meeting -encryption
        tacky listen meetings <Answered>  ;# -acc -jid -id -answer accept|reject|left
        tacky listen meetings <Retracted> ;# -acc -jid -id
        tacky listen meetings <Withheld>  ;# -acc -jid -id -answer accept|reject|left|retract -reason
                                          ;# an answer that could not go encrypted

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
        meetings::fallback_text meeting  -> the words for a client without it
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
    list {*}[invite_nodes $meeting] [j body -body [fallback_text $meeting]]
}

proc meetings::fallback_text {meeting} {
    set m [dict merge {url "" desc ""} $meeting]
    if {[dict get $m desc] ne ""} {
        return "You are invited to join '[dict get $m desc]' at [dict get $m url]"
    }
    return "You are invited to join a meeting at [dict get $m url]"
}

# Those but the body.
proc meetings::invite_nodes {meeting} {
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
    list $inv $oob
}

# The meeting a row shows (messagestore's `meeting`), "" for none: of an
# invitation corrected since, only while its words still name the link.
proc meetings::of_row {row} {
    set inv [dict getdef $row invite ""]
    if {$inv eq "" || [dict getdef $inv kind ""] ne "meeting"} { return "" }
    if {[dict getdef $row edited_ts 0] != 0
            && [string first [dict get $inv url] [dict getdef $row body ""]] < 0} { return "" }
    set state [dict getdef $row invite_state ""]
    if {$state eq ""} { set state pending }
    dict create id [dict get $inv id] type [dict get $inv type] url [dict get $inv url] \
        desc [dict get $inv desc] state $state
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

tacky::type tacky_meetings {
    option -client -readonly yes
    variable client

    # id -> {chat C direction in|out meeting M from F seq N ?refs R? ?wire W?},
    # the newest MAX_INVITES, each kept in the account's store as
    # module_state meetings/inv:<id> (since 1.3.0) and read back at start,
    # oldest first. A received invitation's id is XEP-0482 0.1.0 section
    # 3.1's reference (Reference: in a room the room's stanza-id, else its
    # origin-id, else its id), what a conformant answer names; refs are the
    # other ids an answer may name it by (its origin-id and id), wire the
    # id our own answers put on the wire when it is not the key: ours sent
    # to a room is kept under the id invite answered, and its reflection
    # adds the room's stanza-id as both.
    variable Invites {}
    variable store ""
    variable accountId ""
    variable Seq 0
    # The states answers gave invitations and no row has yet, {chat id} ->
    # {state ts}: an answer is read before the rows of its page are stored.
    variable Moves {}

    typevariable MAX_INVITES 256
    # An id longer than this (a peer's) is not remembered.
    typevariable MAX_ID 128
    # The disco#items walked for providers, and how many asked at once.
    typevariable MAX_ITEMS 50
    typevariable CONCURRENCY 4
    # walk id -> its state (Walk); type -> the provider the last walk found.
    variable Walks {}
    variable WalkSeq 0
    variable Providers {}

    constructor args {
        $self configurelist $args
        set client $options(-client)
        $client caps addFeature $::meetings::NS_INVITE
        $self Load
    }

    # The invitations a run before this one remembered, oldest first.
    method Load {} {
        if {[catch {$client store} store] || $store eq ""
                || [catch {$client account_id} accountId]} {
            set store ""
            return
        }
        set rows {}
        foreach {key value} [$store module_prefix $accountId meetings inv:] {
            if {[catch {encoding convertfrom utf-8 $value} v]
                    || [catch {dict get $v seq} seq] || ![string is entier -strict $seq]
                    || [catch {dict get $v chat}] || [catch {dict get $v direction}]
                    || [catch {dict get $v meeting}]} continue
            lappend rows [list $seq [string range $key 4 end] $v]
        }
        foreach r [lsort -integer -index 0 $rows] {
            lassign $r seq id v
            dict set Invites $id $v
            if {$seq > $Seq} { set Seq $seq }
        }
        $self Trim
    }

    method Put {id} {
        if {$store eq ""} return
        catch {$store commit [list [::tacky::core::storage::op_module_put_text $accountId \
            meetings inv:$id [dict get $Invites $id]]]}
    }

    method Forget {id} {
        dict unset Invites $id
        if {$store eq ""} return
        catch {$store commit [list [::tacky::core::storage::op_module_delete $accountId \
            meetings inv:$id]]}
    }

    method Trim {} {
        while {[dict size $Invites] > $MAX_INVITES} {
            $self Forget [lindex [dict keys $Invites] 0]
        }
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
    # accept repeats it. In a chat whose OMEMO is on, every
    # meeting message goes as groupcall's XEP-0482 call messages do
    # (groupcall.tcl's header, "Sealed invites"; groupcall Post): inside an
    # OMEMO 2 envelope (XEP-0420), the invitation with its OOB and body
    # fallbacks sealed and XEP-0384's fallback body beside the ciphertext
    # so a push wakes the phone, the answers bodiless; to the chat's :2
    # devices, waiting while their keys come. A chat none of whose devices
    # can read an envelope (OMEMO 0.3 alone) is refused up front
    # ({MEETINGS ENCRYPTED}), never sent in the clear; an answer to an
    # invitation that came in the clear goes in the clear (clear 1), as
    # groupcall's do. A client without groupcall refuses every
    # one in an OMEMO chat.
    method RefuseEncrypted {what chat} {
        if {![$client has omemo] && !([$client has message] && [$client message CanSeal $chat])} return
        # An error is no "off".
        if {![catch {{*}[$client message Sealer $chat] IsEnabled $chat} on] && !$on} return
        if {[$client has groupcall]} {
            if {[catch {$client groupcall Seal $chat} how]} {
                return -code error -errorcode {MEETINGS ENCRYPTED} "meetings $what: $how"
            }
            return
        }
        return -code error -errorcode {MEETINGS ENCRYPTED} \
            "meetings $what: $chat is encrypted, and the meeting would go in the clear"
    }

    # Whether what Send writes to $chat goes sealed.
    method Seals {chat} {
        if {[$client has message] && ([catch {$client message MustEncrypt $chat} m] || $m)} { return 1 }
        if {![$client has omemo] && !([$client has message] && [$client message CanSeal $chat])} { return 0 }
        expr {[catch {{*}[$client message Sealer $chat] IsEnabled $chat} on] || $on}
    }

    # Into a room that takes nothing in the clear (message sealing mustEncrypt: a
    # MUX channel, an encrypted lobby, a lobby whose mode is not known
    # yet) nothing of a meeting goes in the clear, an answer to an
    # invitation that came so neither (since 1.5.0-rc1): sealed, or
    # refused ({MEETINGS ENCRYPTED}).
    # $about: the invitation an answer is to.
    method Send {what chat id kids {clear 0} {about ""}} {
        set must [expr {[$client has message]
            && ([catch {$client message MustEncrypt $chat} m] || $m)}]
        if {$must} {
            set clear 0
            if {![$client has omemo] || ![$client has groupcall]} {
                return -code error -errorcode {MEETINGS ENCRYPTED} \
                    "meetings $what: $chat is encrypted, and the meeting would go in the clear"
            }
        }
        if {!$clear} { $self RefuseEncrypted $what $chat }
        if {[string match {*\?join} $chat]} {
            regsub {\?join$} $chat {} to
            set type groupchat
        } else {
            set to $chat
            set type chat
        }
        set origin [j origin-id -ns urn:xmpp:sid:0 -id $id]
        if {[$client has groupcall]} {
            $client groupcall Post $to $kids $type [dict create id $id clear $clear \
                ring [expr {$what eq "invite"}] outer [list $origin] store 0 \
                withheld [mymethod Withheld $what $chat $id $about]]
            return
        }
        set m [j message -to $to -type $type -id $id]
        dict set m children [list {*}$kids $origin [j store -ns urn:xmpp:hints]]
        $client write $m
    }

    # A meeting message whose keys did not come (or that an envelope could
    # not reach after all): not sent, never in the clear.
    method Withheld {what chat id about why} {
        jlog warn "meetings $what to $chat withheld: $why"
        if {$about eq ""} return
        # The row waits for an answer again.
        $self Move $chat $about ""
        $client emit meetings <Withheld> -jid $chat -id $about \
            -answer [if {$what eq "leave"} {string cat left} else {string cat $what}] -reason $why
    }

    # What became of the invitation $id of $chat, for its row, as of $ts (now
    # when left out): an older answer read again later changes nothing.
    method Move {chat id state {ts ""}} {
        if {$ts eq ""} { set ts [tacky::clock microseconds] }
        dict set Moves [list $chat $id] [list $state $ts]
        while {[dict size $Moves] > $MAX_INVITES} { dict unset Moves [lindex [dict keys $Moves] 0] }
        $self ApplyMoves
    }

    # The states given, put on the rows that are stored by now (message
    # callanswers apply calls it once an answer's turn has come).
    method ApplyMoves {} {
        if {![dict size $Moves] || ![$client has message]} return
        set ms [list $client message messagestore]
        dict for {key move} $Moves {
            lassign $key chat id
            lassign $move state ts
            foreach row [{*}$ms meetingRows $chat $id] {
                lassign $row at invite was
                dict unset Moves $key
                if {$was eq "retracted" || [dict getdef $invite state_ts 0] > $ts} continue
                {*}$ms setInvite $chat $at [dict replace $invite state_ts $ts]
                if {$was eq $state} continue
                {*}$ms setInviteState $chat $at $state
                $client message EmitMessagePatch $chat $at
            }
        }
    }

    # The `invite` a row of $chat's message keeps (message content/parse.tcl),
    # "" for a message that is no invitation, or one that was not taken
    # (Observe, which read it before): one in the clear by a sealed one's id
    # shows no meeting.
    method RowInvite {chat msgNode own serverId} {
        set inv [meetings::parse_invite $msgNode]
        if {$inv eq ""} { return "" }
        set m [dict get $inv meeting]
        foreach ref [list [Reference $chat $msgNode $serverId] [dict get $inv id]] {
            if {[set key [$self Lookup $chat $ref]] ne ""} break
        }
        if {$key eq ""} { return "" }
        set known [dict get $Invites $key]
        if {[dict get $known direction] ne ($own ? "out" : "in")
                || [dict get $known meeting url] ne [dict get $m url]} { return "" }
        if {!$own && [dict getdef $known clear 0] != ([Opened $msgNode] eq "")} { return "" }
        return [$self RowOf $key $m]
    }

    method RowOf {id meeting} {
        dict create kind meeting room "" id $id type [dict get $meeting type] \
            url [dict get $meeting url] desc [dict get $meeting desc]
    }

    # An invitation no longer among the newest, as its row has it.
    method FromRow {chat id} {
        if {![$client has message]} { return "" }
        set row [lindex [$client message messagestore meetingRows $chat $id] 0]
        if {$row eq "" || [lindex $row 2] eq "retracted"} { return "" }
        lassign $row at invite _ own encryption
        dict create chat $chat direction [expr {$own ? "out" : "in"}] clear [expr {$encryption eq ""}] \
            meeting [dict create type [dict get $invite type] url [dict get $invite url] \
                initiate_url "" desc [dict get $invite desc]]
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

    method Remember {id chat direction meeting {from ""} {clear 0} {refs {}}} {
        if {[string length $id] > $MAX_ID} return
        set refs [lmap r $refs {
            if {$r eq "" || $r eq $id || [string length $r] > $MAX_ID} continue
            set r
        }]
        dict set Invites $id [dict create chat $chat direction $direction meeting $meeting \
            from $from clear $clear seq [incr Seq] refs [lsort -unique $refs]]
        $self Put $id
        $self Trim
    }

    # Our invitation $id went sealed, so only a sealed answer counts.
    method WentSealed {id} {
        if {![dict exists $Invites $id]} return
        dict set Invites $id sealed 1
        $self Put $id
    }

    # The key of the invitation of $chat an answer naming $ref points at:
    # $ref itself, or the one whose refs hold it; "" when none.
    method Lookup {chat ref} {
        if {$ref eq ""} { return "" }
        if {[dict exists $Invites $ref]} {
            return [if {[dict get $Invites $ref chat] eq $chat} {string cat $ref}]
        }
        dict for {id v} $Invites {
            if {[dict get $v chat] eq $chat && $ref in [dict getdef $v refs {}]} { return $id }
        }
        return ""
    }

    # XEP-0482 0.1.0 section 3.1's reference of an invitation of $chat: in
    # a room the room's stanza-id ($serverId, as message.tcl trusted it),
    # elsewhere (or a room that stamped none) its origin-id, else its id.
    proc Reference {chat msgNode serverId} {
        if {[string match {*\?join} $chat] && $serverId ne ""} { return $serverId }
        set origin [xsearch $msgNode origin-id -ns urn:xmpp:sid:0 -get @id]
        if {$origin ne ""} { return $origin }
        xsearch $msgNode -get @id
    }

    # What $msgNode came under, as a row's `encryption`: "" for the clear.
    proc Opened {msgNode} {
        expr {[dict exists $msgNode matrix_decrypted] ? "matrix"
            : [dict exists $msgNode openpgp_decrypted] ? "openpgp"
            : [dict exists $msgNode decrypted] ? "omemo" : ""}
    }

    # Whether it is its sender's own word: anyone can encrypt to an OpenPGP
    # key of ours, so there a signature by a key we use says it.
    proc Sealed {msgNode} {
        expr {[Opened $msgNode] eq "openpgp" ? [dict exists $msgNode openpgp_sealed] : [Opened $msgNode] ne ""}
    }

    # Whether $id names a message of $chat that came or went sealed.
    method NamesSealed {chat id} {
        if {![$client has message]} { return 0 }
        foreach row [$client message messagestore rowsByTarget $chat $id] {
            if {[dict get $row encryption] ne ""} { return 1 }
        }
        return 0
    }

    # The providers: the server (XEP-0483 says it SHOULD list itself) and,
    # the items of its disco#items (the first MAX_ITEMS
    # without a node), each asked its disco#info (disco ask, CONCURRENCY at
    # a time); one offering initiation is {jid types}, the server first.
    # What the walk found is kept for create's -to default (ProviderFor).
    method services {args} {
        set opts [dict merge {-command "" -onerror ""} $args]
        dict set opts -onerror [tacky_onerror $client meetings services \
                [dict get $opts -command] [dict get $opts -onerror]]
        set command [dict get $opts -command]
        $self Walk [list apply {{command providers} {
            set out {}
            foreach p $providers {
                foreach t [dict get $p types] { if {$t ni $out} { lappend out $t } }
            }
            if {$command ne ""} { {*}$command $out }
        }} $command] [dict get $opts -onerror]
        return
    }

    method providers {args} {
        set opts [dict merge {-command "" -onerror ""} $args]
        dict set opts -onerror [tacky_onerror $client meetings providers \
                [dict get $opts -command] [dict get $opts -onerror]]
        set command [dict get $opts -command]
        $self Walk [list apply {{command providers} {
            if {$command ne ""} { {*}$command $providers }
        }} $command] [dict get $opts -onerror]
        return
    }

    method Walk {command onerror} {
        set w [incr WalkSeq]
        dict set Walks $w [dict create command $command onerror $onerror \
            server "" items {} found {} pending {} inflight 0 left 2]
        set domain [$self Domain]
        $client iq request -type get -to $domain \
            -payload [j query -ns http://jabber.org/protocol/disco#info] \
            -command [mymethod OnServerInfo $w]
        $client iq request -type get -to $domain \
            -payload [j query -ns http://jabber.org/protocol/disco#items] \
            -command [mymethod OnServerItems $w]
    }

    # The server's own disco#info: a refusal fails the walk, as services
    # did before the items were walked.
    method OnServerInfo {w stanza} {
        if {![dict exists $Walks $w]} return
        if {[xsearch $stanza -get @type] ne "result"} {
            set onerror [dict get $Walks $w onerror]
            dict unset Walks $w
            if {$onerror ne ""} { {*}$onerror [stanza_error_text $stanza] }
            return
        }
        set feats [xsearch $stanza query -ns http://jabber.org/protocol/disco#info \
            feature -gather @var]
        dict set Walks $w server [meetings::types $feats]
        dict set Walks $w left [expr {[dict get $Walks $w left] - 1}]
        $self WalkNext $w
    }

    # The server's items; a server that lists none, or refuses, has only
    # itself to offer.
    method OnServerItems {w stanza} {
        if {![dict exists $Walks $w]} return
        set pending {}
        if {[xsearch $stanza -get @type] eq "result"} {
            set domain [jid norm [$self Domain]]
            xsearch $stanza query -ns http://jabber.org/protocol/disco#items item -script it {
                if {[llength $pending] >= $MAX_ITEMS} break
                set ij [xsearch $it -get @jid]
                if {$ij eq "" || [xsearch $it -get @node] ne ""} continue
                if {[catch {jid norm $ij} nj] || $nj eq $domain || $nj in $pending} continue
                lappend pending $nj
            }
        }
        dict set Walks $w pending $pending
        dict set Walks $w items $pending
        dict set Walks $w left [expr {[dict get $Walks $w left] - 1}]
        $self WalkNext $w
    }

    method WalkNext {w} {
        while {[llength [dict get $Walks $w pending]] && [dict get $Walks $w inflight] < $CONCURRENCY} {
            set rest [lassign [dict get $Walks $w pending] ij]
            dict set Walks $w pending $rest
            dict set Walks $w inflight [expr {[dict get $Walks $w inflight] + 1}]
            ::tacky::disco::ask $client $ij [mymethod OnItemInfo $w $ij]
            # A known item is answered within the ask, and the last one ends
            # the walk there.
            if {![dict exists $Walks $w]} return
        }
        if {[dict get $Walks $w left] > 0 || [dict get $Walks $w inflight] > 0
                || [llength [dict get $Walks $w pending]]} return
        set walk [dict get $Walks $w]
        dict unset Walks $w
        set providers {}
        if {[llength [dict get $walk server]]} {
            lappend providers [dict create jid [$self Domain] types [dict get $walk server]]
        }
        foreach ij [dict get $walk items] {
            if {[dict exists $walk found $ij]} {
                lappend providers [dict create jid $ij types [dict get $walk found $ij]]
            }
        }
        # Each type's provider, the server's first, for create's default.
        set Providers {}
        foreach p [lreverse $providers] {
            foreach t [dict get $p types] { dict set Providers $t [dict get $p jid] }
        }
        {*}[dict get $walk command] $providers
    }

    method OnItemInfo {w ij stanza} {
        if {![dict exists $Walks $w]} return
        dict set Walks $w inflight [expr {[dict get $Walks $w inflight] - 1}]
        if {[xsearch $stanza -get @type] eq "result"} {
            set types [meetings::types [xsearch $stanza query \
                -ns http://jabber.org/protocol/disco#info feature -gather @var]]
            if {[llength $types]} { dict set Walks $w found $ij $types }
        }
        $self WalkNext $w
    }

    # Where create asks for a meeting of $type: -to when given, else the
    # provider the last walk found for it, else the server.
    method ProviderFor {mtype to} {
        if {$to ne ""} {
            if {![jid valid $to] || [jid resource $to] ne "" || [jid query $to] ne ""} {
                error "meetings create: -to is a provider's bare JID"
            }
            return $to
        }
        if {[dict exists $Providers $mtype]} { return [dict get $Providers $mtype] }
        return [$self Domain]
    }

    method create {args} {
        set opts [dict merge {-id "" -desc "" -to "" -command "" -onerror ""} $args]
        dict set opts -onerror [tacky_onerror $client meetings create \
                [dict get $opts -command] [dict get $opts -onerror]]
        set type [string trim [dict get $opts -type]]
        if {$type eq "" || ![regexp {^[A-Za-z0-9._-]{1,64}$} $type]} {
            error "meetings create: -type is a meeting service type such as jitsi"
        }
        set to [$self ProviderFor $type [string trim [dict get $opts -to]]]
        $client iq request -type get -to $to \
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
        $client message RefuseSecret $chat "an invitation to a meeting"
        set meeting [dict create type [dict get $opts -type] url $url initiate_url "" \
            desc [dict get $opts -desc]]
        set id [NewId]
        # A chat some other module writes to (a gateway's own encryption) has
        # no row of ours for it.
        if {![$client has message] || [$client message writers other $chat] ne ""
                || [$client message writers private $chat] ne ""} {
            $self Send invite $chat $id [meetings::invite_children $meeting]
            $self Remember $id $chat out $meeting
            if {[$self Seals $chat]} { $self WentSealed $id }
            return $id
        }
        $self RefuseEncrypted invite $chat
        $self Remember $id $chat out $meeting
        try {
            $client message send -chat $chat -body [meetings::fallback_text $meeting] \
                -content [dict create id $id nodes [meetings::invite_nodes $meeting] \
                    columns [dict create invite [$self RowOf $id $meeting]]]
        } on error {err opts} {
            $self Forget $id
            return -options $opts $err
        }
        set row [$client message messagestore rowByOwnId $chat $id]
        if {$row ne "" && [dict get $row encryption] ne ""} { $self WentSealed $id }
        return $id
    }

    method Answer {kind args} {
        set chat [$self Chat [dict get $args -jid]]
        set id [dict get $args -id]
        if {$id eq ""} { error "meetings $kind: -id is required" }
        set meeting ""
        set clear 0
        set known [if {[dict exists $Invites $id]} {dict get $Invites $id} else {$self FromRow $chat $id}]
        if {$known ne ""} {
            # An answer goes to the invitation's own chat alone: its
            # meeting (the URL, a bearer secret) and its clear flag never
            # cross to another.
            if {[dict get $known chat] ne $chat} {
                return -code error -errorcode {MEETINGS NOT_FOUND} \
                    "meetings $kind: no invitation $id in [dict get $args -jid]"
            }
            set meeting [dict get $known meeting]
            # Answered the way it came: ours to an invitation
            # that arrived in the clear go in the clear.
            if {$kind ne "retract" && [dict get $known direction] eq "in"
                    && [dict getdef $known clear 0]} {
                set clear 1
            }
        }
        set ref [if {$known ne "" && [dict getdef $known wire ""] ne ""} {
            dict get $known wire
        } else {
            string cat $id
        }]
        set wire [expr {$kind eq "leave" ? "left" : $kind}]
        # First, so one withheld at once takes it back.
        set state [StateOf $wire]
        if {$known ne "" && [dict get $known direction] eq ($wire eq "retract" ? "out" : "in")} {
            $self Move $chat $id $state
        }
        try {
            $self Send $kind $chat [NewId] [list [meetings::answer_node $wire $ref $meeting]] $clear $id
        } on error {err opts} {
            $self Move $chat $id ""
            return -options $opts $err
        }
        return ""
    }

    # A row's state after an answer of the wire's name $kind.
    proc StateOf {kind} {
        dict get {accept accepted reject rejected left left retract retracted} $kind
    }

    tackymethod retract {args} { $self Answer retract {*}$args }
    tackymethod accept {args} { $self Answer accept {*}$args }
    tackymethod reject {args} { $self Answer reject {*}$args }
    tackymethod leave {args} { $self Answer leave {*}$args }

    # A message of $chat carrying an <invite/> with an <external/> or a
    # call-invites answer (message.tcl Classify); $isOwn for ours (another
    # device's, a reflection), $live for one arriving now, undelayed.
    # $serverId, the archive's stanza-id message.tcl trusted, names an
    # invitation in a room (Reference); $ts the server's stamp of it.
    method Observe {chat msgNode isOwn live {serverId ""} {ts ""}} {
        set inv [meetings::parse_invite $msgNode]
        if {$inv ne ""} {
            # A Muji room's invite is a group call's (groupcall.tcl).
            if {[xsearch $msgNode invite -ns $::meetings::NS_CALL_INVITES \
                    muji -ns urn:xmpp:jingle:muji:0] ne ""} return
            set id [Reference $chat $msgNode $serverId]
            if {$id eq "" || ![ValidUrl [dict get $inv meeting url]]} return
            set aliases [list [xsearch $msgNode origin-id -ns urn:xmpp:sid:0 -get @id] \
                [dict get $inv id]]
            if {$isOwn} {
                # Ours coming back (the room's reflection, a carbon, the
                # archive): kept under the id invite answered, the room's
                # stanza-id now what answers name and ours repeat.
                foreach a $aliases {
                    set key [$self Lookup $chat $a]
                    if {$key eq "" || [dict get $Invites $key direction] ne "out"} continue
                    if {$key ne $id && $id ni [dict getdef $Invites $key refs {}]} {
                        dict set Invites $key refs [linsert [dict getdef $Invites $key refs {}] end $id]
                        dict set Invites $key wire $id
                        $self Put $key
                    }
                    return
                }
            }
            set under [Opened $msgNode]
            # One that came with nothing around it is answered in the clear.
            set clear [expr {$under eq ""}]
            # A sealed message's id is for any server to read, so a clear
            # invitation by that name may be anyone's (issue #200).
            if {![Sealed $msgNode] && [$self NamesSealed $chat $id]} {
                jlog inform "an unsealed invitation in $chat not taken: '$id' names a sealed message"
                return
            }
            set known [$self Lookup $chat $id]
            if {$known ne ""} {
                if {$isOwn || ![Sealed $msgNode] || [dict get $Invites $known direction] ne "in"
                        || ![dict getdef $Invites $known clear 0]} return
                $self Forget $known
            }
            $self Remember $id $chat [expr {$isOwn ? "out" : "in"}] [dict get $inv meeting] \
                [if {!$isOwn} {$self Sender $chat $msgNode}] $clear $aliases
            if {$isOwn && !$clear} { $self WentSealed $id }
            if {!$isOwn && $live} {
                $client emit meetings <Invited> -jid $chat -id $id -meeting [dict get $inv meeting] \
                    -encryption $under
            }
            return
        }
        set a [meetings::parse_answer $msgNode]
        if {$a eq ""} return
        # Believed only from the other side of the invitation: the chat it
        # went to (or came from).
        set id [$self Lookup $chat [dict get $a id]]
        if {$id eq ""} return
        set known [dict get $Invites $id]
        set kind [dict get $a kind]
        # Another device of ours answered it, or took back ours.
        if {$isOwn} {
            set clear [if {[dict get $known direction] eq "in"} {dict getdef $known clear 0} else {
                expr {![dict getdef $known sealed 0]}
            }]
            if {($clear || [Sealed $msgNode])
                    && [dict get $known direction] eq ($kind eq "retract" ? "out" : "in")} {
                $self Move $chat $id [StateOf $kind] $ts
            }
            return
        }
        if {$kind eq "retract"} {
            if {[dict get $known direction] ne "in"} return
            # One that came sealed is taken back only sealed (issue #96, as
            # message/callanswers.tcl): the id it is named by may be
            # its message's, which stands beside the ciphertext.
            if {![dict getdef $known clear 0] && ![Sealed $msgNode]} return
            # In a room, the occupant who invited, not any other.
            if {[dict get $known from] ne "" && [$self Sender $chat $msgNode] ne [dict get $known from]} return
            $self Forget $id
            $self Move $chat $id retracted $ts
            $client emit meetings <Retracted> -jid $chat -id $id
            return
        }
        if {[dict get $known direction] ne "out"} return
        # The same of an answer to one of ours that went sealed.
        if {[dict getdef $known sealed 0] && ![Sealed $msgNode]} return
        # (In a room there may be many answers, and the row has one state.)
        if {![string match {*\?join} $chat]} { $self Move $chat $id [StateOf $kind] $ts }
        $client emit meetings <Answered> -jid $chat -id $id -answer $kind
    }
}
