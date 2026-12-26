# What the megolm/0 suites (test_megolm_*.tcl) share: the rules of
# docs/protocol/megolm-0.md recomputed here from the text alone (the user id
# of §1.1, the device id of §1.2, the room ids of §5), so a suite checks the
# device's wire against the document and not against the device's own code;
# a raw view of PEP and of what a client wrote and read; accounts brought
# up with their Megolm device published; and a raw XMPP session (conn) for
# a peer that speaks no Megolm (a legacy client, §5.2) or a hand-made iq.
#
# The suites run against a real server (tests/servers/with_<server>.sh
# tests/servers/omemo-bot/with_bot.sh ... tests/run.tcl -integration
# integration/test_megolm_x.tcl). The constraint `megolm` says the device
# side of megolm/0 is in this tree (tacky::xmpp::megolm, the pure rules
# the draft names); before it lands every case is skipped on it.
package provide tacky::testhelpers::megolm 0.1

package require tcltest
package require sha256
package require tacky::testhelpers::integration
package require tacky::xmpp::matrix

namespace eval ::mg {
    variable NS https://ns.another.im/megolm/0
    variable OTK https://ns.another.im/megolm/0#otk
    variable OLDNS https://ns.another.im/matrix-e2e/0
    variable PUBSUB http://jabber.org/protocol/pubsub
    variable OWNER http://jabber.org/protocol/pubsub#owner
    variable HOST example.local
    variable MUC conference.example.local
    variable TIMEOUT 30000
    variable Seq 0
}

# The device side is in this tree: the package of the protocol's pure
# rules, or the module speaking the namespace.
proc ::mg::implemented {} {
    if {![catch {package require tacky::xmpp::megolm}]} { return 1 }
    set root [file dirname [file dirname [file dirname [file normalize [info script]]]]]
    set f [file join $root tacky xmpp encryption olm matrix.tcl]
    if {![file exists $f]} { return 0 }
    set ch [open $f]
    set text [read $ch]
    close $ch
    expr {[string first "ns.another.im/megolm/0" $text] >= 0}
}
# MEGOLM_FORCE=1 runs them anyway (the harness itself, on a tree without it).
::tcltest::testConstraint megolm [expr {[::mg::implemented]
    || ([info exists ::env(MEGOLM_FORCE)] && $::env(MEGOLM_FORCE) eq "1")}]
# The server answers §4.1's claim (the gateway module of anotherim-server's
# feat/megolm-0, lane L1): the launcher says so.
::tcltest::testConstraint claimRig [expr {[info exists ::env(MEGOLM_CLAIM)] && $::env(MEGOLM_CLAIM) eq "1"}]
::tcltest::testConstraint noClaimRig [expr {![info exists ::env(MEGOLM_CLAIM)] || $::env(MEGOLM_CLAIM) ne "1"}]

proc ::mg::M {cmd args} { tailcall ::tacky::xmpp::matrix::$cmd {*}$args }
proc ::mg::c {acc} { tacky client $acc }

proc ::mg::settle {ms} {
    set v ::mg::_settled[incr ::mg::Seq]
    after $ms [list set $v 1]
    vwait $v
    unset $v
}

proc ::mg::waitUntil {script {ms 30000}} {
    set deadline [expr {[clock milliseconds] + $ms}]
    while {[clock milliseconds] < $deadline} {
        if {[uplevel 1 [list expr $script]]} return
        settle 150
    }
    error "never true within ${ms} ms: $script"
}

# The value of SCRIPT once it is WANT, or what it is when MS have passed.
proc ::mg::until {script want {ms 30000}} {
    set deadline [expr {[clock milliseconds] + $ms}]
    while {[set got [uplevel 1 $script]] ne $want} {
        if {[clock milliseconds] > $deadline} { return $got }
        settle 100
    }
    return $got
}

# A request of a client (CMD... -command/-onerror): {ok RESULT} or {error MSG}.
proc ::mg::call {args} {
    variable TIMEOUT
    set var ::mg::_call[incr ::mg::Seq]
    set $var ""
    # A refusal may come at once (an errorcode, e.g. {MATRIX ANONYMOUS_ROOM})
    # instead of on -onerror.
    if {[catch {{*}$args \
            -command [list apply {{var args} { set $var [list ok [lindex $args 0]] }} $var] \
            -onerror [list apply {{var m} { set $var [list error $m] }} $var]} msg opts]} {
        unset $var
        return [list error $msg [dict get $opts -errorcode]]
    }
    wait_var $var $TIMEOUT
    set out [set $var]
    unset $var
    return $out
}

# -- the document's rules, recomputed ----------------------------------------

# §1.1 enc(L): the bytes a-z 0-9 . _ - / + of L's UTF-8 as they are, every
# other byte (= included) as = and two lower-case hex digits.
proc ::mg::enc {local} {
    set out ""
    foreach b [split [encoding convertto utf-8 $local] ""] {
        if {[regexp {^[a-z0-9._/+-]$} $b]} {
            append out $b
        } else {
            append out [format =%02x [scan $b %c]]
        }
    }
    return $out
}

# §1.1 user id of a bare JID. ace(D) is D for the ASCII domains of the rigs
# (an IDN domain would need its A-label: no rig has one, so it is refused).
proc ::mg::userId {bare} {
    set l [jid username $bare]
    set d [string tolower [jid domain $bare]]
    if {![regexp {^[a-z0-9.-]+$} $d]} { error "no A-label here for $d" }
    return "@[enc [string tolower $l]]:$d"
}

# RFC 4648 base32, upper case, no padding.
proc ::mg::base32 {bytes} {
    set alpha ABCDEFGHIJKLMNOPQRSTUVWXYZ234567
    binary scan $bytes B* bits
    set out ""
    while {[string length $bits] % 5} { append bits 0 }
    for {set i 0} {$i < [string length $bits]} {incr i 5} {
        append out [string index $alpha [expr "0b[string range $bits $i [expr {$i + 4}]]"]]
    }
    return $out
}

# Unpadded (standard or URL-safe) base64 to bytes.
proc ::mg::unb64 {text} {
    set t [string map {- + _ /} $text]
    while {[string length $t] % 4} { append t = }
    binary decode base64 $t
}
proc ::mg::b64u {bytes} {
    string map {+ - / _ = ""} [binary encode base64 $bytes]
}

# §1.2 device id: base32(SHA-256("another.im megolm 0 device" 0 bare 0
# resource 0 ed25519))[0..15], ED25519 as the unpadded base64 of the keys.
proc ::mg::deviceId {bare resource ed25519} {
    set in "another.im megolm 0 device\x00[encoding convertto utf-8 $bare]\x00[encoding convertto utf-8 $resource]\x00[unb64 $ed25519]"
    string range [base32 [sha2::sha256 -bin $in]] 0 15
}

# §5 the room id of a 1:1 chat between bare JIDs A and B.
proc ::mg::dmRoomId {a b} {
    lassign [lsort [list $a $b]] lesser greater
    set h [sha2::sha256 -bin "another.im megolm 0 dm\x00[encoding convertto utf-8 $lesser]\x00[encoding convertto utf-8 $greater]"]
    return "![b64u $h]:[string tolower [jid domain $lesser]]"
}

# §5 the room id of XEP-0045 room (or MUX channel) R.
proc ::mg::roomRoomId {room} {
    set h [sha2::sha256 -bin "another.im megolm 0 room\x00[encoding convertto utf-8 $room]"]
    return "![b64u $h]:[string tolower [jid domain $room]]"
}

# -- PEP ---------------------------------------------------------------------

# The items of node NODE at bare JID OWNER, as client ACC reads them: a
# list of {id ID payload NODE} (payload the item's child element), or the
# error {error CONDITION}.
proc ::mg::items {acc owner {node ""}} {
    variable NS
    variable PUBSUB
    if {$node eq ""} { set node $NS }
    set r [call [c $acc] iq request -type get -to $owner \
        -payload [j pubsub -ns $PUBSUB { j items -node $node }]]
    # The client's iq answers the stanza on -command, error or not.
    set st [lindex $r 1]
    if {[lindex $r 0] ne "ok"} { return [list error [lindex $r 1]] }
    if {[xsearch $st -get @type] eq "error"} {
        set cond ""
        foreach e [xsearch $st error] {
            foreach x [dict get $e children] { if {[dict get $x tag] ne "text"} { set cond [dict get $x tag] } }
        }
        return [list error $cond]
    }
    set out {}
    foreach ps [xsearch $st pubsub] {
        foreach its [xsearch $ps items] {
            foreach it [xsearch $its item] {
                lappend out [dict create id [xsearch $it -get @id] \
                    payload [lindex [dict get $it children] 0]]
            }
        }
    }
    return $out
}

# The child TAG of NODE, "" when none.
proc ::mg::kid {node tag} {
    foreach c [dict get $node children] { if {[dict get $c tag] eq $tag} { return $c } }
    return ""
}
proc ::mg::attr {node name} { dict getdef $node attrs $name "" }
proc ::mg::text {node} { dict getdef $node body "" }

# The device items (§2.1) of OWNER's node as ACC reads it: a dict device id
# -> {item ID attr ID keys JSON fallback JSON omemo NODE}.
proc ::mg::deviceItems {acc owner} {
    set out [dict create]
    set its [items $acc $owner]
    if {[lindex $its 0] eq "error"} { return $out }
    foreach it $its {
        set p [dict get $it payload]
        if {[dict get $p tag] ne "device"} continue
        set k [kid $p keys]
        set f [kid $p fallback]
        dict set out [dict get $it id] [dict create item [dict get $it id] attr [attr $p id] \
            keys [expr {$k eq "" ? "" : [M jparse [text $k]]}] \
            fallback [expr {$f eq "" ? "" : [M jparse [text $f]]}] \
            omemo [kid $p omemo]]
    }
    return $out
}

# -- accounts ----------------------------------------------------------------

# This device's Matrix identity on ACC (matrix own_keys), {} before it has one.
proc ::mg::own {acc} {
    if {[catch {[c $acc] matrix own_keys} k]} { return {} }
    return $k
}
proc ::mg::ownDevice {acc} {
    set k [own $acc]
    expr {[dict exists $k device_id] ? [dict get $k device_id] : ""}
}

# Add ACC (its password <user>pass, the rig's convention) to `tacky`,
# enable it, wait for its catch-up and for its own device's item on its
# node (§2.1, read back by ACC itself).
proc ::mg::account {acc args} {
    variable TIMEOUT
    set u [jid username $acc]
    tacky account add -acc $acc -password ${u}pass -domain [jid domain $acc] -username $u {*}$args
    set ::mg::EnabledAt($acc) [clock milliseconds]
    tacky account enable -acc $acc
    catch {[c $acc] conn console_backlog 600}
    wait_events [list [list message <CatchupDone> -acc $acc -jid ""]] $TIMEOUT
    published $acc
}

# Wait for ACC's own device's item on ACC's node.
proc ::mg::published {acc {ms 30000}} {
    waitUntil {[ownDevice $acc] ne ""} $ms
    set dev [ownDevice $acc]
    waitUntil {[dict exists [deviceItems $acc $acc] $dev]} $ms
    return $dev
}

# Clear the megolm/0 nodes of bare JID ACC (password <user>pass) before a
# suite: a raw session deletes them, so the devices of earlier runs on the
# same rig (every transient store is a new device) are not in the way.
proc ::mg::purge {acc} {
    variable NS
    variable OTK
    variable OWNER
    set r [raw $acc purge-[clock microseconds]]
    # The account's sealed Matrix secrets and verified list too: a fresh
    # device facing seeds sealed to a device of an earlier case waits for
    # them, says cross-signing is unavailable and never cross-signs by
    # itself (each case is a fresh account's first installation). Since
    # 1.4.0 they live in the sync store's verified and secret tiers.
    foreach node [list $NS $OTK https://ns.another.im/matrix-secrets/0 https://ns.another.im/matrix-verified/0 \
            https://ns.another.im/sync/0#verified https://ns.another.im/sync/0#secret] {
        rawIq $r set "" [j pubsub -ns $OWNER { j delete -node $node }]
    }
    rawClose $r
}

# Retract item ID of bare JID ACC's megolm/0 node (a raw session, notify
# on): a device gone from the node (§2.3).
proc ::mg::retract {acc id} {
    variable NS
    variable PUBSUB
    set r [raw $acc retract-[clock microseconds]]
    # Available, so the server's PEP has a session of the owner to send
    # the event from (ejabberd computes a PEP event's +notify recipients
    # from the owner's available sessions).
    $r write [j presence]
    settle 500
    rawIq $r set "" [j pubsub -ns $PUBSUB { j retract -node $NS -notify 1 { j item -id $id } }]
    rawClose $r
}

# A change of bare JID ACC's megolm/0 node its contacts hear (+notify):
# its cross-signing item published again as it is. A reader reads the node
# again on such an event (§2.3), which is how it learns of an item gone
# when the server sent no retraction (ejabberd's PEP sends none).
proc ::mg::touch {acc} {
    variable NS
    variable PUBSUB
    set r [raw $acc touch-[clock microseconds]]
    # Available, so the server's PEP has a session of the owner to send
    # the event from (ejabberd computes a PEP event's +notify recipients
    # from the owner's available sessions).
    $r write [j presence]
    settle 500
    set st [rawIq $r get $acc [j pubsub -ns $PUBSUB { j items -node $NS }]]
    foreach ps [xsearch $st pubsub] {
        foreach its [xsearch $ps items] {
            foreach it [xsearch $its item] {
                if {[attr $it id] ne "cross-signing"} continue
                rawIq $r set "" [j pubsub -ns $PUBSUB { j publish -node $NS { j #as-is $it } }]
            }
        }
    }
    rawClose $r
}

# -- a raw session -------------------------------------------------------------

# A session of bare JID ACC (password <user>pass) at RESOURCE that is no
# libtacky client: no modules, nothing published, no Megolm, no OMEMO --
# what a legacy XEP-0045 client is to megolm/0 (§5.2). Its stanzas are kept
# in ::mg::RawIn(<handle>); the handle is returned once it is bound.
proc ::mg::raw {acc resource} {
    variable HOST
    set u [jid username $acc]
    set h ::mg::raw[incr ::mg::Seq]
    set ::mg::RawIn($h) {}
    set ::mg::RawReady($h) 0
    conn $h {*}[server_args] -host [jid domain $acc] -username $u -password ${u}pass \
        -resource $resource -autoreconnect 0 \
        -onready [list apply {{h args} { set ::mg::RawReady($h) 1 }} $h] \
        -onstanza [list ::mg::RawStanza $h]
    $h connect
    wait_value ::mg::RawReady($h) 1 20000
    return $h
}
proc ::mg::RawStanza {h stanza} {
    lappend ::mg::RawIn($h) $stanza
    if {[dict get $stanza tag] eq "iq"} {
        set id [xsearch $stanza -get @id]
        if {[info exists ::mg::RawWait($h,$id)]} { set ::mg::RawWait($h,$id) $stanza }
    }
}
# An iq of raw session H to TO ("" for the account's server); the answer stanza.
proc ::mg::rawIq {h type to payload {ms 15000}} {
    set id rq[incr ::mg::Seq]
    set ::mg::RawWait($h,$id) ""
    set a [list -type $type -id $id]
    if {$to ne ""} { lappend a -to $to }
    $h write [j iq {*}$a { j #as-is $payload }]
    set deadline [expr {[clock milliseconds] + $ms}]
    while {$::mg::RawWait($h,$id) eq "" && [clock milliseconds] < $deadline} { settle 50 }
    set out $::mg::RawWait($h,$id)
    unset ::mg::RawWait($h,$id)
    return $out
}
proc ::mg::rawClose {h} {
    catch {$h close}
    catch {$h destroy}
    array unset ::mg::RawIn $h
}
# The error condition of an answer, "" for a result.
proc ::mg::errorOf {st} {
    if {$st eq ""} { return timeout }
    if {[xsearch $st -get @type] ne "error"} { return "" }
    foreach e [xsearch $st error] {
        foreach x [dict get $e children] { if {[dict get $x tag] ne "text"} { return [dict get $x tag] } }
    }
    return undefined
}

# -- the wire ------------------------------------------------------------------

# The elements ACC's session wrote (dir out) or read (dir in) since its
# console backlog was turned on, whose XML matches GLOB, as XML text.
proc ::mg::wire {acc dir glob} {
    set out {}
    catch {
        foreach f [[c $acc] conn console 1] {
            if {![string match ${dir}* [dict get $f dir]]} continue
            if {[string match $glob [dict get $f xml]]} { lappend out [dict get $f xml] }
        }
    }
    return $out
}
# The to-device stanzas (§3) ACC wrote: {to TO type TYPE stored 0|1 body 0|1 devices {ID ...} xml X}.
proc ::mg::toDeviceOut {acc} {
    variable NS
    set out {}
    foreach x [wire $acc out "*<to-device*$NS*"] {
        set n [::mg::parse $x]
        if {$n eq ""} continue
        set td [lindex [xsearch $n to-device -ns $NS] 0]
        if {$td eq ""} continue
        lappend out [dict create to [attr $n to] type [attr $td type] txn [attr $td txn] \
            stored [expr {[llength [xsearch $n store -ns urn:xmpp:hints]] > 0}] \
            body [expr {[llength [xsearch $n body]] > 0}] \
            devices [lmap d [xsearch $td device] { attr $d id }] xml $x]
    }
    return $out
}
# The room events (§6) ACC wrote to TO: {type T id ID origin O body B eme NS json J}.
proc ::mg::eventsOut {acc to} {
    variable NS
    set out {}
    foreach x [wire $acc out "*<event*$NS*"] {
        set n [::mg::parse $x]
        if {$n eq "" || [dict get $n tag] ne "message"} continue
        if {[jid bare [attr $n to]] ne $to} continue
        set ev [lindex [xsearch $n event -ns $NS] 0]
        set eme [lindex [xsearch $n encryption -ns urn:xmpp:eme:0] 0]
        set oid [lindex [xsearch $n origin-id -ns urn:xmpp:sid:0] 0]
        lappend out [dict create type [attr $n type] id [attr $n id] \
            origin [expr {$oid eq "" ? "" : [attr $oid id]}] \
            body [xsearch $n body -get body] \
            eme [expr {$eme eq "" ? "" : [attr $eme namespace]}] \
            evtype [attr $ev type] json [M jparse [text $ev]] xml $x]
    }
    return $out
}

# -- rows ------------------------------------------------------------------------

# ACC's message rows of CHAT (a room's chat is ROOM?join).
proc ::mg::rows {acc chat} {
    lmap r [[c $acc] message messagestore rows $chat] {
        if {[dict get $r kind] ne "message" || [dict get $r notice] ne ""} continue
        set r
    }
}
proc ::mg::rowWith {acc chat body} {
    foreach r [rows $acc $chat] { if {[dict get $r body] eq $body} { return $r } }
    return ""
}
proc ::mg::waitRow {acc chat body {ms 30000}} {
    if {[catch {waitUntil "\[[list ::mg::rowWith $acc $chat $body]\] ne {}" $ms} err]} {
        set have [lmap r [rows $acc $chat] {
            list [dict get $r body] [dict get $r encryption] [dict get $r unreadable]
        }]
        error "$err; $acc's rows of $chat: $have[dump]"
    }
    rowWith $acc $chat $body
}
# A unique text for this run.
proc ::mg::say {what} { return "$what [clock microseconds]" }

# Everything torn down: accounts closed politely, `tacky` gone.
proc ::mg::down {} {
    set d [dump]
    if {$d ne ""} { puts "---- megolm wire:$d" }
    catch {server_tacky_destroy}
}

# An element's XML text as a node, "" when it does not parse (a console
# entry can be a stream header or a nonza fragment).
proc ::mg::parse {xml} {
    if {[catch {::tacky::core::xml::parse $xml} n]} { return "" }
    return $n
}

# With MEGOLM_DEBUG=1: the last megolm/0 and OMEMO messages every account
# of `tacky` wrote and read (console ring), for a failure's message.
proc ::mg::dump {} {
    if {![info exists ::env(MEGOLM_DEBUG)] || $::env(MEGOLM_DEBUG) ne "1"} { return "" }
    set out ""
    foreach acc [tacky account list] {
        set n 0
        catch {
            foreach f [lrange [[c $acc] conn console 1] end-60 end] {
                set x [dict get $f xml]
                if {![string match "<message*" $x] && ![string match "<iq*megolm*" $x]} continue
                append out "\n  $acc [dict get $f dir]: [string range $x 0 700]"
            }
        }
    }
    return $out
}

# Megolm on in CHAT on ACC's side (matrix set_encrypted), and the chat
# Megolm by `matrix state` before anything is sent: set_encrypted answers
# at once and turns the chat on once the members' nodes are read, so a
# send in between is not Megolm yet. The call's answer ({ok ..} or
# {error MSG CODE}); an accepted call that never turns the chat on fails.
proc ::mg::on {acc chat {ms 20000}} {
    set r [call [c $acc] matrix set_encrypted -jid $chat]
    if {[lindex $r 0] ne "ok"} { return $r }
    if {[catch {waitUntil "\[dict get \[\[::mg::c [list $acc]\] matrix state -jid [list $chat]\] encrypted\] == 1" $ms} err]} {
        error "$err; state [dict remove [[c $acc] matrix state -jid $chat] members]"
    }
    return $r
}
