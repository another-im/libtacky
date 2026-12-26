# mucservice.tcl - `tacky::xmpp::mucservice`, a XEP-0045 multi-user chat
# service on a `tacky::xmpp::component` handle, for rooms a *backend*
# describes (README.md beside this file is the contract: the wire, the
# backend's methods, the notifies, the order of a join). What a MUC room
# answers on the wire is here, once: the join and its errors, occupants'
# presence with XEP-0421 occupant ids and XEP-0317 hats, nick changes,
# groupchat reflection, private messages, mediated invites, corrections,
# XEP-0424 retraction and XEP-0425 moderation, XEP-0410 self-ping, disco of
# the service and of its rooms, muc#admin and muc#owner with XEP-0045's
# hierarchy, XEP-0463 list versions, XEP-0486 avatars, an XEP-0313 archive
# with RSM and the extended fields. What a room *is* (its members, rights,
# nicks, archive) is the backend's: the service asks and never decides it.
#
# The public commands:
#
#   tacky::xmpp::mucservice serve H BACKEND ?-scope shared|user? ?-match CMD?
#           ?-occupant-key BYTES? ?-history-default 20? ?-history-max 50?
#           ?-max-occupants 0? ?-backend-timeout 30000? ?-name NAME?
#           ?-mam-max 100? ?-occupant-id CMD? ?-context 0? ?-judge service|backend?
#           ?-audience CMD?
#       makes H a MUC service: takes H's message and presence handlers and
#       its iq routes for muc#admin, muc#owner, mam:2, ping, vcard-temp,
#       message-moderate:1, disco#info and disco#items, keeping what was
#       there before for every stanza that is not to a room; BACKEND is a
#       command prefix (README.md, "The backend"); -scope user keeps each
#       viewer's room apart (a gateway's per-account projection); -match is
#       `{*}CMD ROOMJID -> 0|1`, which local@D are rooms (default: all);
#       -max-occupants bounds the occupants shown without a session (0: no
#       bound), the least recently active going first; -context 1 gives
#       the backend's room, post, invite, moderate, affiliations, author and
#       (with -audience) history one more argument,
#       a dict: {purpose join|disco|items|message|admin|owner|mam|vcard|refresh
#       from FULLJID} for room, {purpose join|mam from FULLJID} for
#       history, {from FULLJID} for the others (author
#       too; in user scope the viewer is the bare JID of from); -judge
#       backend leaves the rights of speaking, the subject, private messages,
#       invites, moderation and muc#admin (lists and changes) to the
#       backend's verdict, its refusal in its words; -audience is
#       `{*}CMD ROOM STANZA SESSIONS CB`, which of the room's SESSIONS (full
#       JIDs) get a groupchat, answered as the backend answers ({ok 1 value
#       {FULLJID ..}}; `sync` makes a synchronous one): against duplicates,
#       no access control, for on an error every session gets it (README.md);
#       `admit` may let a session in with `alone 1`: that session is shown
#       its own occupant's presence and no other's (README.md, "Alone")
#   tacky::xmpp::mucservice unserve H
#       the handlers and routes as they were before serve; every room's state
#       forgotten (nothing sent), the tasks under way ended
#   tacky::xmpp::mucservice configure H ?-option value ..? -> the options (none given)
#       serve's options changed once served, -scope and -occupant-key apart
#   tacky::xmpp::mucservice reset H -> the number of sessions dropped
#       for a stream that went (the server took every occupant with it):
#       every room forgotten with nothing sent, the backend's left told for
#       each session, the tasks under way ended; the handlers stay
#   tacky::xmpp::mucservice state H ready|loading ?-viewer JID? ?-text TEXT?
#           ?-hold-joins MS?
#       loading: joins, disco, MAM and admin requests to rooms (of that
#       viewer, or of everyone without -viewer) are answered
#       service-unavailable of type wait, never item-not-found; with
#       -hold-joins MS a join waits instead, taken at ready, refused so
#       after MS
#   tacky::xmpp::mucservice notify H EVENT ROOM ?ARG ..? ?-viewer JID? ?-option value ..?
#       the backend's word that something changed outside the service:
#         occupant_changed ROOM MID INFO   ?-codes {..}? ?-actor NICK? ?-reason R?
#             INFO {nick jid affiliation role hats ?avatar_hash?} (shown, or
#             its presence again, XEP-0153's hash in it), "" gone
#             (unavailable with the codes: 307 kicked, 301 banned, 321 or
#             322 removed, 333 a technical removal)
#         affiliation_changed ROOM JID AFF ?-actor NICK? ?-reason R?
#         config_changed ROOM ?-codes {104}?
#         destroyed ROOM ?-alternate JID? ?-reason R?
#         message ROOM MID STANZA ?-id ARCHIVE-ID? ?-nick NICK? ?-stamp SECS?
#             a groupchat message that came from outside XMPP, relayed from
#             ROOM/<MID's nick> to every session (its author shown first)
#         nick_changed ROOM MID NICK
#         subject_changed ROOM TEXT ?-nick NICK?
#         retracted ROOM ID ?-moderator MID? ?-reason R? ?-mid MID?
#             a message gone: the XEP-0425 moderation (with -moderator, or
#             by the room) or the author's own XEP-0424 retraction (-mid)
#         posted ROOM TOKEN ?-id ARCHIVE-ID? ?-condition C -text T -app NODE?
#             the backend's late answer to a post it answered {pending TOKEN}:
#             the message reflected with its archive id, or bounced
#   tacky::xmpp::mucservice occupants H ROOM ?-viewer JID?
#       -> {{mid M nick N jid J affiliation A role R sessions {FULL ..}} ..}
#   tacky::xmpp::mucservice occupant_id H ROOM MID -> the XEP-0421 id
#   tacky::xmpp::mucservice sessions H ROOM ?-viewer JID? ?-mid MID? -> {FULLJID ..}
#   tacky::xmpp::mucservice forget H -viewer JID
#       every session and room of that viewer dropped with nothing sent to
#       it (its account went); in shared scope the others see it leave
#   tacky::xmpp::mucservice status H -> {rooms N sessions N occupants N calls N}
#   tacky::xmpp::mucservice sync CMD -> a BACKEND prefix over a synchronous
#       backend: `{*}CMD METHOD ARG..` returns the value or raises
#       `tacky::xmpp::component fail ..`
#
# The memory backend (membackend.tcl, package tacky::xmpp::mucservice::mem)
# is a dict-driven backend for tests and small hosts.
#
# Files: mucservice.tcl (this: the commands, the room queues, the backend
# calls, routing), occupants.tcl (presence, join, leave, nicks, self-ping),
# roommessages.tcl (groupchat, private messages, invites, moderation), admin.tcl
# (muc#admin, muc#owner, XEP-0463, vCard), room-disco.tcl, room-archive.tcl.
#
# Ordering. Every stanza and notify about a room is a task on that room's
# queue, run one at a time in a coroutine: a backend call inside a task
# waits (yields) for its answer, and the room's next task waits for it, so
# a join's presences, self-presence, history and subject reach the client
# in that order whatever else comes in. Read-only requests (disco, MAM,
# lists, the vCard, self-ping) run beside the queue.
#
# Security: `from` is the server's (the component's addressing rule) and
# the only identity trusted; occupant ids, stanza-ids by the room, muc#user
# elements, hats and XEP-0172 nicks a client writes are stripped before a
# stanza is reflected; peer data reaches no eval, subst or command prefix:
# the backend gets nodes and strings as arguments.

package require tacky::xmpp::component
package require tacky::crypto

namespace eval ::tacky::xmpp::mucservice {
    variable NS_MUC       http://jabber.org/protocol/muc
    variable NS_USER      http://jabber.org/protocol/muc#user
    variable NS_ADMIN     http://jabber.org/protocol/muc#admin
    variable NS_OWNER     http://jabber.org/protocol/muc#owner
    variable NS_OCC       urn:xmpp:occupant-id:0
    variable NS_SID       urn:xmpp:sid:0
    variable NS_DELAY     urn:xmpp:delay
    variable NS_MAM       urn:xmpp:mam:2
    variable NS_RSM       http://jabber.org/protocol/rsm
    variable NS_FORWARD   urn:xmpp:forward:0
    variable NS_PING      urn:xmpp:ping
    variable NS_VCARD     vcard-temp
    variable NS_VCARD_UPDATE vcard-temp:x:update
    variable NS_MODERATE  urn:xmpp:message-moderate:1
    variable NS_RETRACT   urn:xmpp:message-retract:1
    variable NS_CORRECT   urn:xmpp:message-correct:0
    variable NS_REACTIONS urn:xmpp:reactions:0
    variable NS_MARKERS   urn:xmpp:chat-markers:0
    variable NS_STATES    http://jabber.org/protocol/chatstates
    variable NS_HINTS     urn:xmpp:hints
    variable NS_HATS      urn:xmpp:hats:0
    variable NS_NICK      http://jabber.org/protocol/nick
    variable NS_MENTIONS  urn:xmpp:mentions:0
    variable NS_MARKUP    urn:xmpp:markup:0
    variable NS_REFERENCE urn:xmpp:reference:0
    variable NS_MAV       urn:xmpp:muc:affiliations:1
    variable NS_FALLBACK  urn:xmpp:fallback:0
    variable NS_STANZAS   urn:ietf:params:xml:ns:xmpp-stanzas
    variable NS_DISCO_INFO  http://jabber.org/protocol/disco#info
    variable NS_DISCO_ITEMS http://jabber.org/protocol/disco#items
    variable NS_DATA      jabber:x:data

    # The iq routes serve takes: {type ns proc}.
    variable ROUTES {
        get http://jabber.org/protocol/muc#admin  AdminGet
        set http://jabber.org/protocol/muc#admin  AdminSet
        get http://jabber.org/protocol/muc#owner  OwnerGet
        set http://jabber.org/protocol/muc#owner  OwnerSet
        get urn:xmpp:mam:2                         MamFields
        set urn:xmpp:mam:2                         MamQuery
        get urn:xmpp:ping                          Ping
        get vcard-temp                             VCardGet
        set vcard-temp                             VCardSet
        set urn:xmpp:message-moderate:1            Moderate
        get http://jabber.org/protocol/disco#info  DiscoInfo
        get http://jabber.org/protocol/disco#items DiscoItems
    }
    # XEP-0045's types for the join errors (its 7.2 table; RFC 6120's
    # defaults differ for not-acceptable).
    variable JOIN_TYPES {
        not-authorized auth forbidden auth registration-required auth
        conflict cancel not-acceptable cancel item-not-found cancel
        not-allowed cancel service-unavailable wait jid-malformed modify
        gone cancel redirect modify
    }
    variable Defaults {
        -scope shared -match "" -occupant-key "" -history-default 20 -history-max 50
        -max-occupants 0 -backend-timeout 30000 -name "" -mam-max 100 -occupant-id ""
        -context 0 -judge service -audience ""
    }
    # The recent messages' authors a room keeps (corrections, retractions).
    variable RECENT_MAX 500
    # The invitations a room keeps for their declines, and for how long (s).
    variable INVITED_MAX 500
    variable INVITE_TTL 604800
    # The invites one message may carry.
    variable INVITES_MAX 5
    # The items one muc#admin set may change: each is asked of the backend and
    # told to the room, in one go.
    variable ADMIN_ITEMS_MAX 200

    # H -> {backend B opts O saved {..} holds {viewer text ..}}
    variable Svc
    array set Svc {}
    # [list H CTX] -> the room's state (Room)
    variable R
    array set R {}
    # [list H CTX] -> tasks waiting; Busy: the worker's coroutine
    variable Q
    array set Q {}
    variable Busy
    array set Busy {}
    # [list H CTX] -> the task its worker runs now
    variable Doing
    array set Doing {}
    # backend calls out: token -> {co C yielded 0|1 timer T ?result R?}
    variable Wait
    array set Wait {}
    variable Tok 0
    variable CoN 0
    variable ParkN 0
}

namespace eval ::tacky::xmpp::mucservice::api {
    namespace path ::tacky::xmpp::mucservice
}

# -- small helpers -------------------------------------------------------------------

proc ::tacky::xmpp::mucservice::Arg {msg} {
    return -code error -level 2 -errorcode {TACKY MUCSERVICE ARG} $msg
}

proc ::tacky::xmpp::mucservice::Attr {node name} {
    if {[dict exists $node attrs $name]} { return [dict get $node attrs $name] }
    return ""
}

proc ::tacky::xmpp::mucservice::Getd {d key {default ""}} {
    if {[dict exists $d $key]} { return [dict get $d $key] }
    return $default
}

proc ::tacky::xmpp::mucservice::Fail {cond args} {
    return -code error -errorcode [list TACKY XMPP FAIL $cond \
        [Getd $args -type] [Getd $args -text] [Getd $args -app] [Getd $args -uri]] \
        [if {[Getd $args -text] ne ""} {Getd $args -text} else {string cat $cond}]
}

proc ::tacky::xmpp::mucservice::Live {H} {
    variable Svc
    expr {[info exists Svc($H)] && [::tacky::xmpp::component::Exists $H]}
}

# 1 while reset or unserve unwinds H's tasks: nothing is sent or asked.
proc ::tacky::xmpp::mucservice::Quiet {H} {
    variable Svc
    expr {[info exists Svc($H)] && [dict exists $Svc($H) quiet]}
}

# Every task of H that waits for the backend is resumed with a refusal and
# runs to its end with nothing sent (Quiet) and every further backend call
# refused at once, until no call of H is out; then the room queues are
# empty. Returns the number of calls cut.
proc ::tacky::xmpp::mucservice::Abort {H} {
    variable Svc
    variable Wait
    variable Q
    dict set Svc($H) quiet 1
    set cut 0
    for {set round 0} {$round < 100} {incr round} {
        set ts [lmap t [array names Wait] { expr {[dict get $Wait($t) h] eq $H ? $t : [continue]} }]
        if {![llength $ts]} break
        foreach t $ts {
            if {![info exists Wait($t)]} continue
            incr cut
            Answer $t {ok 0 condition service-unavailable type cancel text ""}
        }
    }
    foreach k [array names Q] { if {[lindex $k 0] eq $H} { set Q($k) {} } }
    if {[info exists Svc($H)]} { dict unset Svc($H) quiet }
    return $cut
}

proc ::tacky::xmpp::mucservice::Opt {H key} {
    variable Svc
    dict get $Svc($H) opts $key
}

proc ::tacky::xmpp::mucservice::Log {H level text} {
    if {[::tacky::xmpp::component::Exists $H]} { ::tacky::xmpp::component::Log $H $level "mucservice: $text" }
}

proc ::tacky::xmpp::mucservice::Send {H node} {
    if {![Live $H] || [Quiet $H]} return
    if {[catch {tacky::xmpp::component send $H $node} err]} { Log $H warn "send: $err" }
}

# The prepared bare JID of J ("" when J is none).
proc ::tacky::xmpp::mucservice::Bare {j} { ::tacky::xmpp::component::Bare $j }

# The prepared full JID of J ("" when J is none).
proc ::tacky::xmpp::mucservice::Full {j} {
    if {$j eq "" || ![jid valid $j] || [catch {jid compared $j} c]} { return "" }
    return $c
}

# Nick folding for collisions: OpaqueString's preparation, then case.
proc ::tacky::xmpp::mucservice::Fold {nick} {
    if {[catch {jid resource [jid norm "x@x/$nick"]} n]} { set n $nick }
    string tolower $n
}

# 1 when NICK may be a room nick (a resourcepart, not blank; PRECIS
# after resourceprep's mapping to nothing, ::jid::NickWhy).
proc ::tacky::xmpp::mucservice::NickOk {room nick} {
    expr {[string trim $nick] ne "" && [jid valid "$room/$nick"] && [::jid::NickWhy $room $nick] eq ""}
}

# Whether ROOM (a prepared bare JID local@D) is one of H's rooms.
proc ::tacky::xmpp::mucservice::IsRoom {H room} {
    if {$room eq "" || [jid username $room] eq ""} { return 0 }
    if {[catch {jid compared [jid domain $room]} d] || $d ne [jid compared [::tacky::xmpp::component::Domain $H]]} {
        return 0
    }
    set m [Opt $H -match]
    if {$m eq ""} { return 1 }
    if {[catch {{*}$m $room} ok] || ![string is boolean -strict $ok]} {
        Log $H warn "-match failed for $room: $ok"
        return 0
    }
    return [expr {$ok ? 1 : 0}]
}

# 1 when the backend's verdict replaces the service's own rights checks
# (-judge backend): the room's rules are the backend's to apply and word.
proc ::tacky::xmpp::mucservice::Judge {H} { expr {[Opt $H -judge] eq "backend"} }

# The CONTEXT argument a -context 1 backend gets last on room, post,
# invite, moderate, author and affiliations: {} (no argument) for an older backend.
proc ::tacky::xmpp::mucservice::Cx {H args} {
    if {![Opt $H -context]} { return {} }
    list $args
}

# The one `history` gets: with -audience only. A -context 1 backend written
# before 1.5.0 takes no such argument there, and has no use for it.
proc ::tacky::xmpp::mucservice::HistoryCx {H args} {
    if {[Opt $H -audience] eq ""} { return {} }
    Cx $H {*}$args
}

# The room's key: {room} (shared scope) or {viewer room} (user scope),
# a proper list either way (a localpart may hold a backslash or a brace).
proc ::tacky::xmpp::mucservice::Ctx {H room viewer} {
    if {[Opt $H -scope] eq "user"} { return [list $viewer $room] }
    return [list $room]
}
proc ::tacky::xmpp::mucservice::K {H room viewer} { list $H [Ctx $H $room $viewer] }
proc ::tacky::xmpp::mucservice::RoomOf {k} { lindex [lindex $k 1] end }
proc ::tacky::xmpp::mucservice::ViewerOf {k} {
    set ctx [lindex $k 1]
    if {[llength $ctx] == 2} {lindex $ctx 0}
}

# XEP-0421: HMAC-SHA256 under the occupant key of "<room>\0<mid>", 24
# bytes, base64url; the host's -occupant-id instead when it has one.
proc ::tacky::xmpp::mucservice::OccupantId {H room mid} {
    variable Svc
    set cmd [Opt $H -occupant-id]
    if {$cmd ne ""} {
        if {![catch {{*}$cmd $room $mid} id] && $id ne ""} { return $id }
    }
    set key [dict get $Svc($H) key]
    set mac [::tacky::crypto::hmac sha-256 $key [encoding convertto utf-8 "$room\0$mid"]]
    string map {+ - / _ = ""} [binary encode base64 [string range $mac 0 23]]
}

proc ::tacky::xmpp::mucservice::Stamp {secs} {
    clock format $secs -format {%Y-%m-%dT%H:%M:%SZ} -gmt 1
}

# An XEP-0082 date-time as Unix seconds, ROUND up or down past fractions;
# "" for none, an error for a malformed one.
proc ::tacky::xmpp::mucservice::Seconds {s round} {
    if {$s eq ""} { return "" }
    if {![regexp {^(\d{4}-\d\d-\d\d)T(\d\d:\d\d:\d\d)(\.\d+)?(Z|[+-]\d\d:\d\d)$} $s -> d t frac tz]} {
        error "not a date-time"
    }
    set secs [clock scan "$d $t" -format {%Y-%m-%d %H:%M:%S} -gmt 1]
    if {$tz ne "Z"} {
        scan [string range $tz 1 end] %d:%d hh mm
        set off [expr {($hh * 60 + $mm) * 60}]
        set secs [expr {[string index $tz 0] eq "+" ? $secs - $off : $secs + $off}]
    }
    if {$round eq "up" && $frac ne "" && [string trimright [string range $frac 1 end] 0] ne ""} { incr secs }
    return $secs
}

# The <error/> of a stanza answer. gone and redirect carry the new address
# as the condition element's own text (RFC 6120 8.3.3.5, 8.3.3.14): URI,
# or TEXT when no URI is given (then no <text/>). APP: the application's own
# condition node (RFC 6120 8.3.2), last.
proc ::tacky::xmpp::mucservice::ErrorNode {cond type text {by ""} {uri ""} {app ""}} {
    variable NS_STANZAS
    if {$cond in {gone redirect} && $uri eq ""} {
        set uri $text
        set text ""
    }
    set attrs [list -type $type]
    if {$by ne ""} { lappend attrs -by $by }
    j error {*}$attrs {
        if {$cond in {gone redirect} && $uri ne ""} {
            j $cond -ns $NS_STANZAS -body $uri
        } else {
            j $cond -ns $NS_STANZAS
        }
        if {$text ne ""} { j text -ns $NS_STANZAS -body $text }
        if {$app ne ""} { j #as-is $app }
    }
}

# APP, a backend's application condition, as a whole node dict; "" when it
# is none.
proc ::tacky::xmpp::mucservice::AppNode {app} {
    if {$app eq "" || [catch {dict exists $app tag} has] || !$has} { return "" }
    dict merge {ns {} attrs {} body {} tail {} children {}} $app
}

# {condition type text app uri} of a caught `fail` (OPTS its options).
proc ::tacky::xmpp::mucservice::FailArgs {opts} {
    set ec [dict get $opts -errorcode]
    list [lindex $ec 3] [lindex $ec 4] [lindex $ec 5] [lindex $ec 6] [lindex $ec 7]
}

proc ::tacky::xmpp::mucservice::TypeOf {cond {type ""}} {
    if {$type ne ""} { return $type }
    if {[dict exists $::tacky::xmpp::fail::Conditions $cond]} { return [dict get $::tacky::xmpp::fail::Conditions $cond] }
    return cancel
}

# A message NODE refused: an error message back to its sender, from where
# it went, with its id (XEP-0045 7.4 and RFC 6120 8.3).
proc ::tacky::xmpp::mucservice::Bounce {H node cond {text ""} {type ""} {uri ""} {app ""}} {
    if {[Attr $node type] eq "error"} return
    set attrs [list -type error -to [Attr $node from] -from [Attr $node to]]
    if {[Attr $node id] ne ""} { lappend attrs -id [Attr $node id] }
    set e [ErrorNode $cond [TypeOf $cond $type] $text [jid bare [Attr $node to]] $uri $app]
    Send $H [j [dict get $node tag] {*}$attrs { j #as-is $e }]
}

# -- the backend ---------------------------------------------------------------------

# A backend call from inside a task: {ok 1 value V} or {ok 0 condition C
# type T text X}, after waiting (yielding) for it when the backend answers
# later. Called outside a coroutine (a notify with no task) it must be
# answered at once.
proc ::tacky::xmpp::mucservice::Call {H method args} {
    variable Svc
    if {![Live $H] || [Quiet $H]} { return {ok 0 condition service-unavailable type cancel text "the service is gone"} }
    Ask $H $method [list {*}[dict get $Svc($H) backend] $method] {*}$args
}

# Call's work for any command prefix CMD of the host's that answers as the
# backend does (the backend's METHOD, or -audience under that name).
proc ::tacky::xmpp::mucservice::Ask {H method cmd args} {
    variable Wait
    variable Tok
    set co [info coroutine]
    set t [incr Tok]
    set Wait($t) [dict create co $co yielded 0 timer "" h $H]
    set ms [Opt $H -backend-timeout]
    if {$co ne ""} {
        dict set Wait($t) timer [::tacky::xmpp::component::After $H $ms \
            [list ::tacky::xmpp::mucservice::Answer $t \
                [dict create ok 0 condition remote-server-timeout type wait text "the backend did not answer $method"]]]
    }
    if {[catch {{*}$cmd {*}$args [list ::tacky::xmpp::mucservice::Answer $t]} err]} {
        Log $H error "backend $method failed: $err"
        Answer $t [dict create ok 0 condition internal-server-error type cancel text ""]
    }
    if {[info exists Wait($t)] && [dict exists $Wait($t) result]} {
        set r [dict get $Wait($t) result]
        unset Wait($t)
        return [Norm $r]
    }
    if {$co eq ""} {
        unset -nocomplain Wait($t)
        Log $H error "backend $method answered later outside a task"
        return {ok 0 condition internal-server-error type cancel text ""}
    }
    dict set Wait($t) yielded 1
    set r [yield]
    return [Norm $r]
}

proc ::tacky::xmpp::mucservice::Norm {r} {
    if {[catch {dict exists $r ok} has] || !$has} {
        return {ok 0 condition internal-server-error type cancel text "the backend's answer is no result dict"}
    }
    if {[dict get $r ok]} {
        if {![dict exists $r value]} { dict set r value "" }
        return $r
    }
    foreach k {condition type text uri app} { if {![dict exists $r $k]} { dict set r $k "" } }
    dict set r app [AppNode [dict get $r app]]
    if {![dict exists $::tacky::xmpp::fail::Conditions [dict get $r condition]]} { dict set r condition undefined-condition }
    return $r
}

# The backend's answer to call T (its callback; also the call's timeout).
proc ::tacky::xmpp::mucservice::Answer {t res} {
    variable Wait
    if {![info exists Wait($t)]} return
    set w $Wait($t)
    if {[dict get $w timer] ne ""} { ::tacky::xmpp::component::Cancel [dict get $w h] [dict get $w timer] }
    if {![dict get $w yielded]} {
        dict set Wait($t) result $res
        return
    }
    unset Wait($t)
    set co [dict get $w co]
    if {[info commands $co] ne ""} { $co $res }
}

# The value of a backend call, or its refusal raised as `fail`.
proc ::tacky::xmpp::mucservice::V {H method args} {
    Value [Call $H $method {*}$args]
}

# The value of a call's answer R, or its refusal raised as `fail`.
proc ::tacky::xmpp::mucservice::Value {r} {
    if {[dict get $r ok]} { return [dict get $r value] }
    Fail [dict get $r condition] -type [dict get $r type] -text [dict get $r text] -uri [dict get $r uri] \
        -app [dict get $r app]
}

# A synchronous backend made a BACKEND prefix (`sync`).
proc ::tacky::xmpp::mucservice::Sync {cmd method args} {
    set cb [lindex $args end]
    set argv [lrange $args 0 end-1]
    set code [catch {{*}$cmd $method {*}$argv} v opts]
    if {$code == 0} {
        set r [dict create ok 1 value $v]
    } elseif {[::tacky::xmpp::fail::is $opts]} {
        lassign [FailArgs $opts] cond type text app uri
        set r [dict create ok 0 condition $cond type $type text $text uri $uri app $app]
    } elseif {[lrange [Getd $opts -errorcode] 0 2] eq {TACKY COMPONENT FAIL}} {
        lassign [lrange [dict get $opts -errorcode] 3 6] cond type text app
        set r [dict create ok 0 condition $cond type $type text $text app $app]
    } else {
        set r [dict create ok 0 condition internal-server-error type cancel text ""]
        catch {puts stderr "mucservice backend $method: $v"}
    }
    {*}$cb $r
}

# -- the room queues -----------------------------------------------------------------

# TASK ({proc arg ..}) on room K's queue, run now if the queue is idle.
proc ::tacky::xmpp::mucservice::Enqueue {k task} {
    variable Q
    variable Busy
    variable CoN
    lappend Q($k) $task
    if {[info exists Busy($k)]} return
    set co ::tacky::xmpp::mucservice::co[incr CoN]
    set Busy($k) $co
    coroutine $co ::tacky::xmpp::mucservice::Worker $k
}

proc ::tacky::xmpp::mucservice::Worker {k} {
    variable Q
    variable Busy
    variable Doing
    set H [lindex $k 0]
    while {[info exists Q($k)] && [llength $Q($k)]} {
        set Q($k) [lassign $Q($k) task]
        if {![Live $H]} break
        set Doing($k) $task
        if {[catch {{*}$task} msg opts]} {
            Log $H error "task [lindex $task 0] failed: $msg"
        }
    }
    unset -nocomplain Busy($k) Q($k) Doing($k)
}

# 1 when a join of session FROM (a full JID) is being taken on room K's
# queue, or waits there.
proc ::tacky::xmpp::mucservice::Joining {k from} {
    variable Q
    variable Doing
    variable NS_MUC
    set tasks {}
    if {[info exists Doing($k)]} { lappend tasks $Doing($k) }
    if {[info exists Q($k)]} { lappend tasks {*}$Q($k) }
    foreach t $tasks {
        if {[lindex $t 0] ne "::tacky::xmpp::mucservice::PresenceIn"} continue
        set node [lindex $t end]
        if {[Attr $node type] eq "" && [Full [Attr $node from]] eq $from
                && [llength [xsearch $node x -ns $NS_MUC]]} { return 1 }
    }
    return 0
}

# A task beside the queues (read-only requests): its own coroutine.
proc ::tacky::xmpp::mucservice::Spawn {task} {
    variable CoN
    coroutine ::tacky::xmpp::mucservice::co[incr CoN] apply {{task} {
        if {[catch {{*}$task} msg]} {
            catch {::tacky::xmpp::mucservice::Log [lindex $task 1] error "task [lindex $task 0] failed: $msg"}
        }
    }} $task
}

# Runs an iq request's SCRIPT (in the caller's frame) and answers a `fail`
# raised in it with its iq error; any other error is internal-server-error.
proc ::tacky::xmpp::mucservice::IqGuard {H req script} {
    set code [catch {uplevel 1 $script} msg opts]
    if {$code != 1} return
    if {![Live $H]} return
    if {[::tacky::xmpp::fail::is $opts]} {
        lassign [FailArgs $opts] cond type text app uri
        if {$cond in {gone redirect}} {
            catch {::tacky::xmpp::component::Respond $H $req error [ErrorNode $cond [TypeOf $cond $type] $text "" $uri $app]}
            return
        }
        set o [list -text $text]
        if {$type ne ""} { lappend o -type $type }
        if {$app ne ""} { lappend o -app $app }
        catch {tacky::xmpp::component error $H $req $cond {*}$o}
        return
    }
    Log $H error "a request to a room failed: $msg"
    catch {tacky::xmpp::component error $H $req internal-server-error}
}

# -- room state ----------------------------------------------------------------------

# The room's state, made empty when it has none.
proc ::tacky::xmpp::mucservice::Room {k} {
    variable R
    if {![info exists R($k)]} {
        set R($k) [dict create sessions {} occ {} nicks {} recent {} info {} loaded 0 seq 0]
    }
    return $R($k)
}

proc ::tacky::xmpp::mucservice::RGet {k key {default ""}} {
    variable R
    if {[info exists R($k)] && [dict exists $R($k) {*}$key]} { return [dict get $R($k) {*}$key] }
    return $default
}

proc ::tacky::xmpp::mucservice::RSet {k key value} {
    variable R
    Room $k
    dict set R($k) {*}$key $value
}

proc ::tacky::xmpp::mucservice::RUnset {k key} {
    variable R
    if {[info exists R($k)] && [dict exists $R($k) {*}$key]} { dict unset R($k) {*}$key }
}

# The room's joined sessions (full JIDs, prepared).
proc ::tacky::xmpp::mucservice::Sessions {k} { dict keys [RGet $k sessions] }

# 1 when INFO (a ROOMINFO) is a locked room's: made by its creator's
# presence, not configured yet (XEP-0045 10.1).
proc ::tacky::xmpp::mucservice::Locked {info} {
    expr {[string is true -strict [Getd $info locked 0]] ? 1 : 0}
}

# Refuses what FROM asks of room K while the room is locked: its owner is
# to finish making it first, to anyone else there is no such room, in the
# words the backend has for one. Most requests ask the backend for the room
# and hear that from it; this is for those that go by what is kept of the
# room, which is asked for again here: the backend may have unlocked it
# without a form. Nothing is asked of a room not kept as locked.
proc ::tacky::xmpp::mucservice::Unfinished {H k from purpose} {
    if {![Locked [RGet $k info]]} return
    set info [V $H room [RoomOf $k] [Bare $from] {*}[Cx $H purpose $purpose from $from]]
    if {![Locked $info]} {
        RSet $k info $info
        return
    }
    if {[dict get [Standing $H $k $from] affiliation] ne "owner"} { Fail item-not-found }
    Fail not-acceptable -text "Finish making the room first."
}

# The room forgotten (nothing sent).
proc ::tacky::xmpp::mucservice::Forget {k} {
    variable R
    unset -nocomplain R($k)
}

# Whether loading holds VIEWER's rooms: {} when not, else {text}.
proc ::tacky::xmpp::mucservice::Hold {H viewer} {
    variable Svc
    set holds [dict get $Svc($H) holds]
    foreach v [list $viewer ""] {
        if {[dict exists $holds $v]} { return [list [dict get $holds $v]] }
    }
    return {}
}

# How long a join of VIEWER's waits while loading (0: refused at once).
proc ::tacky::xmpp::mucservice::HoldMs {H viewer} {
    variable Svc
    foreach v [list $viewer ""] {
        if {[dict exists $Svc($H) holds $v]} {
            if {[dict exists $Svc($H) holdms $v]} { return [dict get $Svc($H) holdms $v] }
            return 0
        }
    }
    return 0
}

# A join while loading under -hold-joins: kept until state ready (then
# taken as it came) or refused wait after the hold.
proc ::tacky::xmpp::mucservice::Park {H viewer node} {
    variable Svc
    variable ParkN
    set n [incr ParkN]
    set tid [::tacky::xmpp::component::After $H [HoldMs $H $viewer] \
        [list ::tacky::xmpp::mucservice::ParkLapsed $H $n]]
    dict set Svc($H) parked $n [dict create viewer $viewer node $node timer $tid]
}

proc ::tacky::xmpp::mucservice::ParkLapsed {H n} {
    variable Svc
    if {![info exists Svc($H)] || ![dict exists $Svc($H) parked $n]} return
    set p [dict get $Svc($H) parked $n]
    dict unset Svc($H) parked $n
    set h [Hold $H [dict get $p viewer]]
    set text [if {$h ne {}} {lindex $h 0}]
    if {$text eq ""} { set text "The rooms are loading; try again shortly." }
    PresenceError $H [dict get $p node] service-unavailable $text wait
}

# The joins parked for VIEWER ("" every viewer) taken now, in their order.
proc ::tacky::xmpp::mucservice::Unpark {H viewer} {
    variable Svc
    if {![dict exists $Svc($H) parked]} return
    dict for {n p} [dict get $Svc($H) parked] {
        if {$viewer ne "" && [dict get $p viewer] ne $viewer} continue
        if {[Hold $H [dict get $p viewer]] ne {}} continue
        ::tacky::xmpp::component::Cancel $H [dict get $p timer]
        dict unset Svc($H) parked $n
        OnPresence $H [dict get $p node]
    }
}

proc ::tacky::xmpp::mucservice::CheckHold {H viewer} {
    set h [Hold $H $viewer]
    if {$h ne {}} {
        set text [lindex $h 0]
        if {$text eq ""} { set text "The rooms are loading; try again shortly." }
        Fail service-unavailable -type wait -text $text
    }
}

# -- routing ---------------------------------------------------------------------------

proc ::tacky::xmpp::mucservice::OnMessage {H node} {
    if {![Live $H]} return
    set room [Bare [Attr $node to]]
    if {![IsRoom $H $room]} { tailcall Other $H message $node }
    set viewer [Bare [Attr $node from]]
    if {$viewer eq "" || [jid resource [Attr $node from]] eq ""} return
    Enqueue [K $H $room $viewer] [list ::tacky::xmpp::mucservice::MessageIn $H $room $viewer $node]
}

proc ::tacky::xmpp::mucservice::OnPresence {H node} {
    if {![Live $H]} return
    set room [Bare [Attr $node to]]
    if {![IsRoom $H $room]} { tailcall Other $H presence $node }
    set viewer [Bare [Attr $node from]]
    if {$viewer eq "" || [jid resource [Attr $node from]] eq ""} return
    Enqueue [K $H $room $viewer] [list ::tacky::xmpp::mucservice::PresenceIn $H $room $viewer $node]
}

# A stanza not to a room: the handler there was before serve, else what the
# component does with one nobody handles (an event).
proc ::tacky::xmpp::mucservice::Other {H kind node} {
    variable Svc
    set prev [Getd [dict get $Svc($H) saved] $kind]
    if {$prev ne ""} { tailcall {*}$prev $H $node }
    ::tacky::xmpp::component::Publish $H [expr {$kind eq "message" ? "<Message>" : "<Presence>"}] $node
    if {[::tacky::xmpp::component::Exists $H]} {
        ::tacky::xmpp::component::Emit $H [dict create type $kind node $node]
    }
}

# An iq on one of the service's routes: to a room (or an occupant), the
# service's PROC; to anything else, the route there was before serve, else
# service-unavailable as the component answers.
proc ::tacky::xmpp::mucservice::OnIq {proc type ns H req} {
    variable Svc
    set to [Attr $req to]
    set room [Bare $to]
    if {[IsRoom $H $room]} {
        tailcall ::tacky::xmpp::mucservice::$proc $H $req $room
    }
    if {$proc in {DiscoItems DiscoInfo} && $room eq [Bare [::tacky::xmpp::component::Domain $H]]} {
        tailcall ::tacky::xmpp::mucservice::Service$proc $H $req
    }
    set prev [Getd [dict get $Svc($H) saved] [list iq $type $ns]]
    if {$prev ne ""} { tailcall {*}$prev $H $req }
    tacky::xmpp::component error $H $req service-unavailable
}

# -- the public commands ---------------------------------------------------------------

proc ::tacky::xmpp::mucservice::api::Serve {H backend args} {
    variable ::tacky::xmpp::mucservice::Svc
    variable ::tacky::xmpp::mucservice::Defaults
    variable ::tacky::xmpp::mucservice::ROUTES
    if {![::tacky::xmpp::component::Exists $H]} { Arg "no such component: $H" }
    if {[info exists Svc($H)]} { Arg "$H already serves rooms" }
    if {[catch {llength $backend} n] || $n == 0} { Arg "BACKEND must be a command prefix" }
    if {[llength $args] % 2} { Arg "wrong # args: should be \"serve H BACKEND ?-option value ..?\"" }
    set o [Options $Defaults $args]
    set key [dict get $o -occupant-key]
    if {$key eq ""} { set key [::tacky::crypto::random 32] }
    # What was there before: kept for the stanzas that are not to a room.
    set saved [dict create \
        message [::tacky::xmpp::component::Dget $H handlers message] \
        presence [::tacky::xmpp::component::Dget $H handlers presence]]
    foreach {type ns proc} $ROUTES {
        dict set saved [list iq $type $ns] [::tacky::xmpp::component::Dget $H routes [list iq $type $ns]]
    }
    set Svc($H) [dict create backend $backend opts $o saved $saved holds {} key $key]
    tacky::xmpp::component handle $H message ::tacky::xmpp::mucservice::OnMessage
    tacky::xmpp::component handle $H presence ::tacky::xmpp::mucservice::OnPresence
    foreach {type ns proc} $ROUTES {
        tacky::xmpp::component handle $H iq $type $ns [list ::tacky::xmpp::mucservice::OnIq $proc $type $ns]
    }
    set name [dict get $o -name]
    tacky::xmpp::component disco $H identity conference text {*}[expr {$name ne "" ? [list -name $name] : {}}]
    tacky::xmpp::component disco $H feature http://jabber.org/protocol/muc
    return
}

# The options O (serve's defaults, or a service's) with ARGS applied and
# checked; an ARG error for a bad one.
proc ::tacky::xmpp::mucservice::api::Options {o argv} {
    variable ::tacky::xmpp::mucservice::Defaults
    foreach {kk v} $argv {
        if {![dict exists $Defaults $kk]} { Arg "unknown option $kk" }
        dict set o $kk $v
    }
    if {[dict get $o -scope] ni {shared user}} { Arg "-scope must be shared or user" }
    if {[dict get $o -judge] ni {service backend}} { Arg "-judge must be service or backend" }
    if {![string is boolean -strict [dict get $o -context]]} { Arg "-context: expected boolean" }
    dict set o -context [expr {[dict get $o -context] ? 1 : 0}]
    foreach kk {-history-default -history-max -max-occupants -backend-timeout -mam-max} {
        set v [dict get $o $kk]
        if {![string is entier -strict $v] || $v < 0} { Arg "$kk: expected a non-negative integer but got \"$v\"" }
    }
    if {[dict get $o -backend-timeout] < 1} { Arg "-backend-timeout must be >= 1" }
    return $o
}

# configure H ?-option value ..?: serve's options changed on a served
# handle (a gateway learns its bounds after serve), but -scope and
# -occupant-key, which the rooms' state and ids hang on; with no
# arguments the options as they are.
proc ::tacky::xmpp::mucservice::api::Configure {H args} {
    variable ::tacky::xmpp::mucservice::Svc
    Check $H
    if {![llength $args]} { return [dict get $Svc($H) opts] }
    if {[llength $args] % 2} { Arg "wrong # args: should be \"configure H ?-option value ..?\"" }
    foreach {kk v} $args {
        if {$kk in {-scope -occupant-key}} { Arg "$kk is fixed once served" }
    }
    set old [dict get $Svc($H) opts]
    set o [Options $old $args]
    dict set Svc($H) opts $o
    if {[dict get $o -name] ne [dict get $old -name]} {
        catch {::tacky::xmpp::component::disco::RemoveIdentity $H "" conference text}
        set name [dict get $o -name]
        tacky::xmpp::component disco $H identity conference text {*}[expr {$name ne "" ? [list -name $name] : {}}]
    }
    # a lower cap applies to the rooms now
    if {[dict get $o -max-occupants] != [dict get $old -max-occupants]} {
        foreach k [array names ::tacky::xmpp::mucservice::R] {
            if {[lindex $k 0] eq $H} { ::tacky::xmpp::mucservice::Enqueue $k [list ::tacky::xmpp::mucservice::Evict $H $k 1] }
        }
    }
    return
}

proc ::tacky::xmpp::mucservice::api::Unserve {H} {
    variable ::tacky::xmpp::mucservice::Svc
    variable ::tacky::xmpp::mucservice::R
    variable ::tacky::xmpp::mucservice::Q
    variable ::tacky::xmpp::mucservice::ROUTES
    if {![info exists Svc($H)]} return
    # the tasks under way end (nothing sent), their calls and coroutines gone
    Abort $H
    set saved [dict get $Svc($H) saved]
    unset Svc($H)
    foreach k [array names R] { if {[lindex $k 0] eq $H} { unset R($k) } }
    foreach k [array names Q] { if {[lindex $k 0] eq $H} { set Q($k) {} } }
    if {![::tacky::xmpp::component::Exists $H]} return
    foreach kind {message presence} {
        tacky::xmpp::component handle $H $kind [dict get $saved $kind]
    }
    foreach {type ns proc} $ROUTES {
        set prev [dict get $saved [list iq $type $ns]]
        if {$prev eq ""} {
            tacky::xmpp::component unhandle $H iq $type $ns
        } else {
            tacky::xmpp::component handle $H iq $type $ns $prev
        }
    }
    catch {::tacky::xmpp::component::disco::RemoveIdentity $H "" conference text}
    catch {::tacky::xmpp::component::disco::RemoveFeature $H "" http://jabber.org/protocol/muc}
    return
}

# What a host does when its stream went (the server took every occupant
# with it): every room forgotten, nothing sent; the backend's left told for
# each session there was; the tasks under way end quietly. The handlers
# stay, and rooms fill again as sessions join.
proc ::tacky::xmpp::mucservice::api::Reset {H} {
    variable ::tacky::xmpp::mucservice::R
    Check $H
    Abort $H
    set n 0
    foreach k [array names R] {
        if {[lindex $k 0] ne $H} continue
        set room [RoomOf $k]
        dict for {f s} [dict get $R($k) sessions] {
            Tell $H left $room $f [dict get $s mid]
            incr n
        }
        unset R($k)
    }
    return $n
}

proc ::tacky::xmpp::mucservice::api::Check {H} {
    variable ::tacky::xmpp::mucservice::Svc
    if {![info exists Svc($H)]} {
        return -code error -level 2 -errorcode {TACKY MUCSERVICE HANDLE} "$H serves no rooms"
    }
}

proc ::tacky::xmpp::mucservice::api::State {H state args} {
    variable ::tacky::xmpp::mucservice::Svc
    Check $H
    set o [dict merge {-viewer "" -text "" -hold-joins 0} $args]
    if {[dict size $o] != 3} { Arg "state: options are -viewer, -text and -hold-joins" }
    set ms [dict get $o -hold-joins]
    if {![string is entier -strict $ms] || $ms < 0} { Arg "-hold-joins: expected a non-negative integer" }
    set v [dict get $o -viewer]
    if {$v ne ""} { set v [Bare $v] }
    switch -- $state {
        ready {
            dict unset Svc($H) holds $v
            if {[dict exists $Svc($H) holdms]} { dict unset Svc($H) holdms $v }
            Unpark $H $v
        }
        loading {
            dict set Svc($H) holds $v [dict get $o -text]
            dict set Svc($H) holdms $v $ms
        }
        default { Arg "state: expected ready or loading, got \"$state\"" }
    }
    return
}

# notify H EVENT ROOM ARG.. ?-viewer V? ?-opt v ..?: positional ARGs by
# EVENT, then options.
proc ::tacky::xmpp::mucservice::api::Notify {H event room args} {
    Check $H
    set npos [dict get {
        occupant_changed 2 affiliation_changed 2 config_changed 0 destroyed 0
        message 2 nick_changed 2 subject_changed 1 retracted 1 posted 1
    } $event]
    if {[llength $args] < $npos || ([llength $args] - $npos) % 2} {
        Arg "wrong # args for notify $event"
    }
    set pos [lrange $args 0 [expr {$npos - 1}]]
    set opts [lrange $args $npos end]
    set viewer [Bare [Getd $opts -viewer]]
    dict unset opts -viewer
    if {[Opt $H -scope] eq "user" && $viewer eq ""} { Arg "notify: -viewer is required in user scope" }
    set r [Bare $room]
    if {$r eq ""} { Arg "notify: not a room JID: \"$room\"" }
    Enqueue [K $H $r $viewer] [list ::tacky::xmpp::mucservice::Notified $H $r $viewer $event $pos $opts]
    return
}

proc ::tacky::xmpp::mucservice::api::Occupants {H room args} {
    Check $H
    set viewer [Bare [Getd $args -viewer]]
    set k [K $H [Bare $room] $viewer]
    set out {}
    dict for {mid e} [RGet $k occ] {
        set s [MidSessions $k $mid]
        lappend out [dict create mid $mid nick [dict get $e nick] jid [Getd $e jid] \
            affiliation [dict get $e affiliation] role [dict get $e role] sessions $s]
    }
    return $out
}

# The full JIDs of the sessions in ROOM (of VIEWER in user scope), of
# member MID alone with -mid.
proc ::tacky::xmpp::mucservice::api::Sessions {H room args} {
    Check $H
    set k [K $H [Bare $room] [Bare [Getd $args -viewer]]]
    set mid [Getd $args -mid]
    if {$mid ne ""} { return [MidSessions $k $mid] }
    ::tacky::xmpp::mucservice::Sessions $k
}

# Every session and room of VIEWER forgotten with nothing sent to it (its
# account went); in shared scope the other occupants see it leave.
proc ::tacky::xmpp::mucservice::api::Forget {H args} {
    variable ::tacky::xmpp::mucservice::R
    variable ::tacky::xmpp::mucservice::Q
    variable ::tacky::xmpp::mucservice::Svc
    Check $H
    set viewer [Bare [Getd $args -viewer]]
    if {$viewer eq ""} { Arg "forget: -viewer JID is required" }
    if {[dict exists $Svc($H) parked]} {
        dict for {n p} [dict get $Svc($H) parked] {
            if {[dict get $p viewer] ne $viewer} continue
            ::tacky::xmpp::component::Cancel $H [dict get $p timer]
            dict unset Svc($H) parked $n
        }
    }
    foreach k [array names R] {
        if {[lindex $k 0] ne $H} continue
        if {[Opt $H -scope] eq "user"} {
            if {[ViewerOf $k] eq $viewer} {
                unset R($k)
                if {[info exists Q($k)]} { set Q($k) {} }
            }
        } else {
            Enqueue $k [list ::tacky::xmpp::mucservice::ForgetViewer $H $k $viewer]
        }
    }
    return
}

proc ::tacky::xmpp::mucservice::api::Occupant_id {H room mid} {
    Check $H
    OccupantId $H [Bare $room] $mid
}

proc ::tacky::xmpp::mucservice::api::Status {H} {
    variable ::tacky::xmpp::mucservice::R
    variable ::tacky::xmpp::mucservice::Wait
    Check $H
    set rooms 0
    set sessions 0
    set occ 0
    foreach k [array names R] {
        if {[lindex $k 0] ne $H} continue
        incr rooms
        incr sessions [dict size [dict get $R($k) sessions]]
        incr occ [dict size [dict get $R($k) occ]]
    }
    dict create rooms $rooms sessions $sessions occupants $occ calls [array size Wait]
}

proc ::tacky::xmpp::mucservice::api::Sync {cmd} {
    if {[catch {llength $cmd} n] || $n == 0} { Arg "sync: CMD must be a command prefix" }
    list ::tacky::xmpp::mucservice::Sync $cmd
}

apply {{dir} {
    foreach f {occupants roommessages admin room-disco room-archive} {
        uplevel #0 [list source [file join $dir $f.tcl]]
    }
}} [file dirname [file normalize [info script]]]

namespace eval ::tacky::xmpp::mucservice [list namespace ensemble create \
    -command ::tacky::xmpp::mucservice -map {
        serve ::tacky::xmpp::mucservice::api::Serve
        unserve ::tacky::xmpp::mucservice::api::Unserve
        reset ::tacky::xmpp::mucservice::api::Reset
        configure ::tacky::xmpp::mucservice::api::Configure
        sessions ::tacky::xmpp::mucservice::api::Sessions
        forget ::tacky::xmpp::mucservice::api::Forget
        state ::tacky::xmpp::mucservice::api::State
        notify ::tacky::xmpp::mucservice::api::Notify
        occupants ::tacky::xmpp::mucservice::api::Occupants
        occupant_id ::tacky::xmpp::mucservice::api::Occupant_id
        status ::tacky::xmpp::mucservice::api::Status
        sync ::tacky::xmpp::mucservice::api::Sync
    }]

package provide tacky::xmpp::mucservice 0.1
