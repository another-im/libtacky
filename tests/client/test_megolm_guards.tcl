# What the device lets in and what it keeps out (tacky/xmpp/encryption/olm/matrix.tcl,
# docs/protocol/megolm-0.md), rule by rule, on megolm_fixture.tcl: the
# branches of the to-device inbox, the room keys, the key requests, the
# rotation and the trust that no other suite enters.
# protocols: olm
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::megolmfixture

set ::mgx::common [::mgx::makeEnv]

# SCRIPT run with every <to-device/> our clients write kept back, in
# ::mgx::HeldTd as {client stanza}; letGo hands them on.
# With EVENTS 1 the Megolm events too, which stay in ::mgx::HeldEv.
proc ::mgx::holding {script {events 0}} {
    set ::mgx::HeldTd {}
    set ::mgx::HeldEv {}
    set ::mgx::HoldEvents $events
    rename ::mgx::message ::mgx::message_real
    proc ::mgx::message {cl s} {
        if {[xsearch $s to-device -get node] ne ""} { lappend ::mgx::HeldTd [list $cl $s]; return }
        if {$::mgx::HoldEvents && [xsearch $s event -get node] ne ""} { lappend ::mgx::HeldEv $s; return }
        message_real $cl $s
    }
    try { uplevel 1 $script } finally {
        rename ::mgx::message ""
        rename ::mgx::message_real ::mgx::message
    }
}
proc ::mgx::letGo {} {
    foreach h $::mgx::HeldTd { ::mgx::message {*}$h }
    pump
}
# The held to-device message to BARE, as the server hands it on.
proc ::mgx::heldTo {bare} {
    foreach h $::mgx::HeldTd {
        lassign $h cl s
        if {[xsearch $s -get @to] eq $bare} {
            return [dict replace $s attrs [dict merge [dict get $s attrs] [dict create from [full $cl]]]]
        }
    }
    error "no to-device message to $bare is held"
}
proc ::mgx::underId {s id} {
    dict set s children [lmap k [dict get $s children] {
        if {[dict get $k tag] eq "origin-id"} { dict set k attrs id $id }
        set k
    }]
    withAttrs $s from [full d] id $id
}
proc ::mgx::withAttrs {s args} {
    dict replace $s attrs [dict merge [dict get $s attrs] $args]
}
# A chat both ways in Megolm.
proc ::mgx::both {} { up; on c; on d }
# A session of an account made here, as an m.room_key's typed content.
proc ::mgx::roomKeyOf {g room} {
    M room_key $room [::tacky::olm group id $g] [::tacky::olm group session_key $g]
}
# CL's record of the session of G in ROOM.
proc ::mgx::sessionRow {cl g room} { $cl matrix Get megolm_in/$room/[::tacky::olm group id $g] }

# ---- the to-device inbox (megolm-0 §3) ---------------------------------------------

test guard-a-to-device-message-is-taken-from-an-accounts-own-address-alone \
    {the same good room key as a groupchat, addressed to another account, from an occupant of a room we know, and as our own echo is not taken, and each time the line stays unread; as it was sent it is taken and the line opens} \
    {*}$::mgx::common -body {
        ::mgx::both
        ::mgx::room $::mgx::ROOM [dict create $::mgx::JULIET owner $::mgx::ROMEO member]
        foreach cl {c d} { ::mgx::join $cl $::mgx::ROOM }
        ::mgx::holding {
            c message send -chat $::mgx::ROMEO -body "one"
            ::mgx::pump
        }
        set td [::mgx::heldTo $::mgx::ROMEO]
        set out {}
        foreach attrs [list {type groupchat} [list to nurse@capulet.lit] [list from $::mgx::ROOM/juliet-c] \
                [list from [::mgx::full d]]] {
            set was [d matrix Get tdseen]
            d matrix OnNativeToDevice [::mgx::withAttrs $td {*}$attrs]
            ::mgx::pump
            lappend out [expr {[d matrix Get tdseen] eq $was}] [d matrix KeyCount megolm_in]
        }
        d matrix OnNativeToDevice $td
        ::mgx::pump
        lappend out [::mgx::bodies d $::mgx::JULIET]
    } -result {1 0 1 0 1 0 1 0 one}

test guard-a-to-device-message-of-the-archive-is-taken-and-is-no-row \
    {a room key read in the archive's copy (TakesArchived, decryptForwarded) opens the line that waited, makes no row, and is taken once} \
    {*}$::mgx::common -body {
        ::mgx::both
        ::mgx::holding {
            c message send -chat $::mgx::ROMEO -body "one"
            ::mgx::pump
        }
        set td [::mgx::heldTo $::mgx::ROMEO]
        set out [list [d matrix TakesArchived [lindex [::mgx::wrote c event $::mgx::NS] 0]] [d matrix Sealed $td] \
            [d matrix decryptForwarded $td]]
        ::mgx::pump
        lappend out [::mgx::bodies d $::mgx::JULIET] [d matrix TakesArchived $td] [d matrix Get seq] \
            [llength [::mgx::rows d $::mgx::JULIET]]
    } -result {0 1 {} one 1 1 1}

test guard-the-marks-of-taken-messages-are-bounded \
    {the marks kept against a second copy stay at TDSEEN_MAX, the oldest let go first} \
    {*}$::mgx::common -body {
        ::mgx::both
        set keep $::tacky::xmpp::client::matrix::TDSEEN_MAX
        set ::tacky::xmpp::client::matrix::TDSEEN_MAX 3
        try {
            d matrix Put tdseen {a 1 b 1 c 1}
            ::mgx::holding {
                c message send -chat $::mgx::ROMEO -body "one"
                ::mgx::pump
            }
            d matrix OnNativeToDevice [::mgx::heldTo $::mgx::ROMEO]
            ::mgx::pump
        } finally { set ::tacky::xmpp::client::matrix::TDSEEN_MAX $keep }
        set left [dict keys [d matrix Get tdseen]]
        list [llength $left] [lrange $left 0 1] [::mgx::bodies d $::mgx::JULIET]
    } -result {3 {b c} one}

# ---- room keys -------------------------------------------------------------------------

test guard-a-room-key-is-taken-whole-or-not \
    {an m.room_key of another algorithm, with a field missing, with a key that does not read, or naming another session than its key's files nothing} \
    {*}$::mgx::common -body {
        ::mgx::both
        set g [::tacky::olm group new]
        set room !r:x.lit
        set good [::mgx::roomKeyOf $g $room]
        set d [dict create curve25519 [string repeat A 43] ed25519 [string repeat B 43]]
        foreach c [list [::mgx::M jput $good algorithm [::mgx::M jstr m.other]] [::mgx::M jdel $good room_id] \
                [::mgx::M jdel $good session_id] [::mgx::M jdel $good session_key] \
                [::mgx::M jput $good session_key [::mgx::M jstr AAAA]] \
                [::mgx::M jput $good session_id [::mgx::M jstr other]]] {
            d matrix OnRoomKey @x:x.lit DEV $d $c 0
        }
        set out [d matrix KeyCount megolm_in]
        d matrix OnRoomKey @x:x.lit DEV $d $good 0
        lappend out [d matrix KeyCount megolm_in]
    } -result {0 1}

test guard-a-senders-key-is-not-replaced-by-a-lesser-one \
    {a session's key from its sender stays over a forwarded copy and over its own copy at a later index, and gives way to one at an earlier; the same for a binding kept beside the first; at most ALTS_MAX are kept beside it} \
    {*}$::mgx::common -body {
        ::mgx::both
        set room !r:x.lit
        set a [dict create curve25519 [string repeat A 43] ed25519 [string repeat a 43]]
        set b [dict create curve25519 [string repeat B 43] ed25519 [string repeat b 43]]
        set out {}
        set g [::tacky::olm group new]
        set k0 [::mgx::roomKeyOf $g $room]
        ::tacky::olm group encrypt $g x
        set k1 [::mgx::roomKeyOf $g $room]
        ::tacky::olm group encrypt $g x
        set k2 [::mgx::roomKeyOf $g $room]
        set in [::tacky::olm inbound new [::mgx::M jval $k0 session_key]]
        foreach {who rec} [list $a {dict get $r} $b {dict get $r alts [dict get $b curve25519]}] {
            d matrix OnRoomKey @x:x.lit DEV $who $k1 0
            set r [::mgx::sessionRow d $g $room]
            lappend out [dict get [eval $rec] first_index]
            d matrix OnRoomKey @x:x.lit DEV $who $k2 0
            set r [::mgx::sessionRow d $g $room]
            lappend out [dict get [eval $rec] first_index]
            # A forward of it, no earlier than what is here.
            set fwd [::mgx::M forwarded_room_key $room [::tacky::olm group id $g] \
                [::tacky::olm inbound export $in 1] [dict get $who curve25519] [dict get $who ed25519]]
            d matrix OnRoomKey [::mgx::mxid d] OWN $a $fwd 1
            set r [::mgx::sessionRow d $g $room]
            lappend out [dict get [eval $rec] first_index]
        }
        d matrix OnRoomKey @x:x.lit DEV $a $k0 0
        lappend out [dict get [::mgx::sessionRow d $g $room] first_index]
        for {set i 0} {$i < 8} {incr i} {
            d matrix OnRoomKey @x:x.lit DEV$i [dict create curve25519 [string repeat $i 43] ed25519 [string repeat $i 43]] $k1 0
        }
        set r [::mgx::sessionRow d $g $room]
        lappend out [dict get $r sender_key] [dict size [dict get $r alts]]
    } -result [list 1 1 1 1 1 1 0 [string repeat A 43] 4]

test guard-a-forwarded-key-comes-from-our-own-compared-device-alone \
    {a forwarded key from a contact, from an own device not verified, from a blocked one and from one only marked as trusted files nothing; from one whose codes were compared it does, its sender the device that owns both the keys it names} \
    {*}$::mgx::common -body {
        ::mgx::up
        set room !r:x.lit
        set g [::tacky::olm group new]
        set in [::tacky::olm inbound new [::tacky::olm group session_key $g]]
        set d [c matrix Get device/[::mgx::mxid d]/[::mgx::dev d]]
        if {$d eq ""} { c matrix state -jid $::mgx::ROMEO; ::mgx::pump; set d [c matrix Get device/[::mgx::mxid d]/[::mgx::dev d]] }
        set fwd [::mgx::M forwarded_room_key $room [::tacky::olm group id $g] [::tacky::olm inbound export $in 0] \
            [dict get $d curve25519] [dict get $d ed25519]]
        set out {}
        foreach {who dev trust} [list [::mgx::mxid d] [::mgx::dev d] {verified sas} [::mgx::mxid e] [::mgx::dev e] unverified \
                [::mgx::mxid e] [::mgx::dev e] blocked [::mgx::mxid e] [::mgx::dev e] {verified manual} [::mgx::mxid e] [::mgx::dev e] {verified sas}] {
            set rec [dict replace [c matrix Get device/$who/$dev] trust [lindex $trust 0] verified_by [lindex $trust 1]]
            c matrix OnForwardedKey $who $dev $rec $fwd
            lappend out [c matrix KeyCount megolm_in]
        }
        set r [::mgx::sessionRow c $g $room]
        lappend out [expr {[dict get $r mxid] eq [::mgx::mxid d]}] [dict get $r forwarded]
    } -result {0 0 0 0 1 1 1}

test guard-a-key-request-is-answered-to-an-own-compared-device-alone \
    {a request names the device it comes from, or is not answered; a contact's, an own unverified device's and that of one only marked as trusted are told m.unauthorised; one for a session not here, and our own, are not answered; an own device whose codes were compared gets the key} \
    {*}$::mgx::common -body {
        ::mgx::both
        c message send -chat $::mgx::ROMEO -body "one"
        ::mgx::pump
        set k [lindex [c matrix Keys megolm_in/*] 0]
        regexp {^megolm_in/([^/]+)/(.+)$} $k -> room sid
        set ask {{dev {s ""}} { upvar 1 room room sid sid
            ::mgx::M room_key_request request r1 $dev $room [expr {$s eq "" ? $sid : $s}] K }}
        set out {}
        # (OTHER is a verified device of ours, whose name the request takes.)
        c matrix Put device/[::mgx::mxid e]/OTHER [dict replace [c matrix Get device/[::mgx::mxid e]/[::mgx::dev e]] trust verified verified_by sas]
        foreach {sender from c trust} [list \
                [::mgx::mxid d] [::mgx::dev d] [apply $ask [::mgx::dev d]] unverified \
                [::mgx::mxid e] [::mgx::dev e] [apply $ask [::mgx::dev e]] unverified \
                [::mgx::mxid e] [::mgx::dev e] [apply $ask OTHER] {verified sas} \
                [::mgx::mxid c] [::mgx::dev c] [apply $ask [::mgx::dev c]] {verified sas} \
                [::mgx::mxid e] [::mgx::dev e] [apply $ask [::mgx::dev e] nosuch] {verified sas} \
                [::mgx::mxid e] [::mgx::dev e] [apply $ask [::mgx::dev e]] {verified manual} \
                [::mgx::mxid e] [::mgx::dev e] [apply $ask [::mgx::dev e]] {verified sas}] {
            # (A refused one is kept for later, which is another case's.)
            foreach k [c matrix Keys asked/*] { c matrix Del $k }
            set dk device/$sender/$from
            c matrix Put $dk [dict replace [c matrix Get $dk] trust [lindex $trust 0] verified_by [lindex $trust 1]]
            set ::mgx::Wire {}
            c matrix OnKeyRequest $sender $from $c
            ::mgx::pump
            lappend out [lmap t [::mgx::wrote c to-device $::mgx::NS] { xsearch $t to-device -get @type }]
        }
        set out
    } -result {m.room_key.withheld m.room_key.withheld {} {} {} m.room_key.withheld m.room.encrypted}

test guard-a-node-event-is-heard-of-a-user-we-know-alone \
    {the news of a node of romeo's, met here, is heard, and of our own; of an account never met on another server it is not, nor of what is no JID} \
    {*}$::mgx::common -body {
        ::mgx::both
        lmap j [list $::mgx::ROMEO $::mgx::JULIET stranger@x.lit ""] { c.matrix.users NotifyFrom $j }
    } -result {1 1 0 0}

# ---- lines ----------------------------------------------------------------------------------

test guard-a-line-under-another-id-or-in-another-chat-is-refused \
    {the ciphertext of romeo's line on a stanza of another origin-id is refused (other_id) and is no row; put into a room both are in it is not read there; as he sent it, it is read} \
    {*}$::mgx::common -body {
        ::mgx::both
        ::mgx::room $::mgx::ROOM [dict create $::mgx::JULIET owner $::mgx::ROMEO member]
        foreach cl {c d} { ::mgx::join $cl $::mgx::ROOM }
        ::mgx::holding {
            d message send -chat $::mgx::JULIET -body "one"
            ::mgx::pump
        } 1
        ::mgx::letGo
        set s [::mgx::withAttrs [lindex $::mgx::HeldEv 0] from [::mgx::full d]]
        set ::_emitted {}
        c conn feed [::mgx::underId $s other]
        ::mgx::pump
        set out [list [lmap e [::mgx::events matrix <DecryptFailed>] { dict get $e -code }] [::mgx::bodies c $::mgx::ROMEO]]
        c conn feed [::mgx::withAttrs $s from $::mgx::ROOM/romeo-d type groupchat to [::mgx::full c]]
        ::mgx::pump
        lappend out [lsearch -all [::mgx::bodies c $::mgx::ROOM?join] one]
        c conn feed $s
        ::mgx::pump
        lappend out [::mgx::bodies c $::mgx::ROMEO]
    } -result {other_id {} {} one}

test guard-a-late-key-does-not-open-a-line-under-another-id \
    {the same line under another id while its key is not here waits; the key come, it stays unread and says why} \
    {*}$::mgx::common -body {
        ::mgx::both
        ::mgx::holding {
            d message send -chat $::mgx::JULIET -body "one"
            ::mgx::pump
        } 1
        c conn feed [::mgx::underId [lindex $::mgx::HeldEv 0] other]
        ::mgx::pump
        ::mgx::letGo
        lmap r [::mgx::rows c $::mgx::ROMEO] { list [dict get $r body] [dict get $r unreadable] }
    } -result {{{This message came under another id than its own.} matrix_key}}

# ---- rotation (megolm-0 §7) --------------------------------------------------------------------

test guard-a-device-gone-or-blocked-ends-the-session \
    {our next line is under a new session once a device that had the last one leaves its user's node, and once the user blocks one; a new device ends nothing} \
    {*}$::mgx::common -body {
        ::mgx::up {c d}
        ::mgx::on
        set sid {{} {
            set ::mgx::Wire {}
            c message send -chat $::mgx::ROMEO -body x
            ::mgx::pump
            ::mgx::M jval [::mgx::M jparse [xsearch [lindex [::mgx::wrote c event $::mgx::NS] 0] event -get body]] session_id
        }}
        set a [apply $sid]
        ::mgx::up e
        set b [apply $sid]
        dict unset ::mgx::Pep $::mgx::JULIET $::mgx::NS [::mgx::dev e]
        ::mgx::notify $::mgx::JULIET $::mgx::NS {} [list [::mgx::dev e]]
        ::mgx::pump
        set c [apply $sid]
        c matrix trust -mxid [::mgx::mxid d] -device [::mgx::dev d] -trust blocked
        ::mgx::pump
        set d [apply $sid]
        list [expr {$a eq $b}] [expr {$b eq $c}] [expr {$c eq $d}] [c matrix senderUntrusted $::mgx::ROMEO \
            [dict get [c matrix Get device/[::mgx::mxid d]/[::mgx::dev d]] ed25519]]
    } -result {1 0 0 1}

test guard-an-omemo-device-blocked-ends-the-session-of-its-megolm-device \
    {our next line is under the same session while romeo's OMEMO device is undecided, and under a new one once the user blocks it: his Megolm device, bound to it, is blocked with it} \
    {*}$::mgx::common -body {
        ::mgx::up {c d}
        ::mgx::on
        c matrix state -jid $::mgx::ROMEO
        ::mgx::pump
        set sid {{} {
            set ::mgx::Wire {}
            c message send -chat $::mgx::ROMEO -body x
            ::mgx::pump
            ::mgx::M jval [::mgx::M jparse [xsearch [lindex [::mgx::wrote c event $::mgx::NS] 0] event -get body]] session_id
        }}
        set a [apply $sid]
        set b [apply $sid]
        c omemo trust -jid $::mgx::ROMEO -device [d omemo VoiceDevice] -state untrusted
        ::mgx::pump
        list [expr {$a eq $b}] [dict get [c matrix Get device/[::mgx::mxid d]/[::mgx::dev d]] trust] [expr {$b eq [apply $sid]}]
    } -result {1 blocked 0}

test guard-a-bounce-takes-the-mark-of-the-devices-it-names-alone \
    {a <to-device/> come back as an error from a stranger, or naming a device that has no mark, leaves romeo's device marked as having the key; one naming it marks it as one to be given it again, one that names none each of his} \
    {*}$::mgx::common -body {
        ::mgx::both
        c message send -chat $::mgx::ROMEO -body "one"
        ::mgx::pump
        set k [lindex [c matrix Keys megolm_out/*] 0]
        set who [::mgx::mxid d]/[::mgx::dev d]
        set err {{from devs} {
            j message -type error -from $from -to [::mgx::full c] {
                j to-device -ns $::mgx::NS -type m.room.encrypted { foreach d $devs { j device -id $d } }
                j error -type cancel { j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }
        }}
        set o [c matrix Get $k]
        set out [dict get $o shared $who]
        foreach {from devs} [list stranger@x.lit [list [::mgx::dev d]] $::mgx::ROMEO OTHER $::mgx::ROMEO [list [::mgx::dev d]] $::mgx::ROMEO {}] {
            c matrix Put $k $o
            c matrix OnNativeToDevice [apply $err $from $devs]
            lappend out [dict get [c matrix Get $k] shared $who]
        }
        set out
    } -result {1 1 1 maybe maybe}

test guard-a-bounce-from-an-address-he-was-never-met-at-takes-no-mark \
    {an error from an address whose user has our key, but whom this device does not know at that address, leaves his devices marked as having it; known there, it does not} \
    {*}$::mgx::common -body {
        ::mgx::both
        c message send -chat $::mgx::ROMEO -body "one"
        ::mgx::pump
        set k [lindex [c matrix Keys megolm_out/*] 0]
        set who [::mgx::mxid d]/[::mgx::dev d]
        set back [j message -type error -from $::mgx::ROMEO -to [::mgx::full c] {
            j to-device -ns $::mgx::NS -type m.room.encrypted { j device -id [::mgx::dev d] }
            j error -type cancel { j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        set jid [c matrix Get jid/[::mgx::mxid d]]
        c matrix Del jid/[::mgx::mxid d]
        c matrix OnNativeToDevice $back
        set out [list $jid [dict get [c matrix Get $k] shared $who]]
        c matrix Put jid/[::mgx::mxid d] $jid
        c matrix OnNativeToDevice $back
        lappend out [dict get [c matrix Get $k] shared $who]
    } -result [list $::mgx::ROMEO 1 maybe]

test guard-a-to-device-message-of-more-than-two-stanzas-worth-is-not-taken \
    {a text for this device longer than twice what one of our stanzas carries is not filed, nor remembered; one of just that length is} \
    {*}$::mgx::common -body {
        ::mgx::up {c d}
        set max [expr {2 * $::tacky::xmpp::client::matrix::TODEVICE_MAX}]
        set out {}
        foreach over {1 0} {
            set text "{\"p\":\"[string repeat x [expr {$max + $over - 8}]]\"}"
            c matrix OnNativeToDevice [j message -from [::mgx::full d] -to $::mgx::JULIET -type chat -id big$over {
                j to-device -ns $::mgx::NS -type m.dummy -txn big$over { j device -id [::mgx::dev c] -body $text }
            }]
            lappend out [string length $text] [c matrix Get seq] [dict size [c matrix Get tdseen]]
        }
        set out
    } -result {80001 0 0 80000 1 1}

# ---- the device's item -----------------------------------------------------------------------------

test guard-an-item-that-is-no-device-is-left-out \
    {items of romeo's node under another id than their own, or whose keys another key signed, make no device and take nothing from the one there} \
    {*}$::mgx::common -body {
        ::mgx::up
        set mine [::mgx::dev d]
        set item [dict get $::mgx::Pep $::mgx::ROMEO $::mgx::NS $mine]
        set other [string map {A B B C C A} $mine]
        dict set ::mgx::Pep $::mgx::ROMEO $::mgx::NS $other [dict replace $item attrs [dict create id $other]]
        # Its Curve25519 key put in place of another's: the signature is not of these keys.
        set acc [::tacky::olm account new]
        set ed [dict get [::tacky::olm account identity $acc] ed25519]
        set id [::mgx::G device_id $::mgx::ROMEO forged $ed]
        set t [::mgx::M device_keys $acc [::mgx::mxid d] $id]
        set t [::mgx::M jput $t keys curve25519:$id [::mgx::M jstr [string repeat A 43]]]
        set keys [::mgx::M jtext $t]
        dict set ::mgx::Pep $::mgx::ROMEO $::mgx::NS $id [j item -id $id { j device -ns $::mgx::NS -id $id { j keys -body $keys } }]
        c matrix state -jid $::mgx::ROMEO
        ::mgx::pump
        expr {[lmap d [c matrix devices -mxid [::mgx::mxid d]] { dict get $d device_id }] eq [list $mine]}
    } -result 1

# ---- keys that cannot be read ------------------------------------------------------------------------

# Iqs to a JID of ::mgx::Forbid are refused with the condition it names.
if {[info commands ::mgx::iq_real] eq ""} {
    rename ::mgx::iq ::mgx::iq_real
    set ::mgx::Forbid {}
    proc ::mgx::iq {cl s} {
        set to [xsearch $s -get @to]
        if {[dict exists $::mgx::Forbid $to]} { refuse $cl $s [dict get $::mgx::Forbid $to]; return }
        iq_real $cl $s
    }
}
# An Olm message for d of an account of DOMAIN's whose keys no node has yet.
proc ::mgx::strangerTo {cl from {txn t1}} {
    set body [M jtext [M olm_event [string repeat A 43] [dict get [$cl matrix own_keys] curve25519] 0 AAAA]]
    $cl conn feed [j message -from $from/x -to [bare $cl] -type chat {
        j to-device -ns $::mgx::NS -type m.room.encrypted -txn $txn { j device -id [dev $cl] -body $body }
    }]
    pump
}

foreach cond {forbidden remote-server-timeout ""} {
    test guard-keys-that-cannot-be-read-hold-up-nobody-else-[expr {$cond eq "" ? "no-answer" : $cond}] \
        {an Olm message of an account whose node cannot be read waits by itself: juliet's room key, come after it, is taken and her line opens, at once and after a reconnect} \
        {*}$::mgx::common -body {
            ::mgx::both
            if {$cond eq ""} { lappend ::mgx::Mute mallory@evil.lit } else { dict set ::mgx::Forbid mallory@evil.lit $cond }
            ::mgx::strangerTo d mallory@evil.lit
            c message send -chat $::mgx::ROMEO -body "one"
            ::mgx::pump
            set out [list [::mgx::bodies d $::mgx::JULIET]]
            ::mgx::reconnect d
            set k megolm_out/[c matrix RoomOf $::mgx::ROMEO]
            c matrix Put $k [dict replace [c matrix Get $k] members_changed 1]
            c message send -chat $::mgx::ROMEO -body "two"
            ::mgx::pump
            set ::mgx::Forbid {}
            lappend out [::mgx::bodies d $::mgx::JULIET] [d matrix KeyCount inbox]
        } -result {one {one two} 1}
}

test guard-a-key-set-aside-is-taken-when-its-senders-keys-come \
    {juliet's node cannot be read as her first room keys reach romeo: they wait in their order, and are taken at the next try a minute later, with nothing new from her, or as soon as her keys come another way; each line opens in place} \
    {*}$::mgx::common -body {
        ::mgx::both
        set me [::mgx::mxid c]
        set out {}
        foreach how {tick notify} {
            # Romeo knows nothing of her device: its keys are asked first.
            d matrix Del device/$me/[::mgx::dev c]
            dict set ::mgx::Forbid $::mgx::JULIET remote-server-timeout
            foreach n {1 2} {
                set k megolm_out/[c matrix RoomOf $::mgx::ROMEO]
                if {[c matrix Has $k]} { c matrix Put $k [dict replace [c matrix Get $k] members_changed 1] }
                c message send -chat $::mgx::ROMEO -body $how$n
                ::mgx::pump
            }
            lappend out [d matrix KeyCount inbox]
            set ::mgx::Forbid {}
            if {$how eq "tick"} {
                d matrix Tick [expr {[clock milliseconds] + 30000}]
                ::mgx::pump
                lappend out [d matrix KeyCount inbox]
                d matrix Tick [expr {[clock milliseconds] + 61000}]
            } else {
                d matrix NodeRefresh $me
            }
            ::mgx::pump
            lappend out [d matrix KeyCount inbox] [lrange [::mgx::bodies d $::mgx::JULIET] end-1 end]
        }
        set out
    } -result {2 2 0 {tick1 tick2} 2 0 {notify1 notify2}}

test guard-what-is-set-aside-is-bounded \
    {a sender keeps ASIDE_USER of his newest, all together ASIDE_MAX, strangers' going before a contact's, and none is kept past ASIDE_KEEP_MS} \
    {*}$::mgx::common -body {
        ::mgx::both
        d matrix Del device/[::mgx::mxid c]/[::mgx::dev c]
        set keep {}
        foreach v {ASIDE_USER ASIDE_MAX ASIDE_KEEP_MS} { lappend keep $v [set ::tacky::xmpp::client::matrix::$v] }
        set ::tacky::xmpp::client::matrix::ASIDE_USER 3
        set ::tacky::xmpp::client::matrix::ASIDE_MAX 5
        set who { lsort [lmap k [d matrix Keys inbox/*] { lindex [split [dict get [d matrix Get $k] sender] :] 0 }] }
        try {
            dict set ::mgx::Forbid $::mgx::JULIET forbidden
            c message send -chat $::mgx::ROMEO -body "waits"
            ::mgx::pump
            foreach m {m1 m2 m3} { dict set ::mgx::Forbid $m@evil.lit forbidden }
            for {set i 0} {$i < 5} {incr i} { ::mgx::strangerTo d m1@evil.lit a$i }
            set out [list [eval $who]]
            for {set i 0} {$i < 3} {incr i} { ::mgx::strangerTo d m2@evil.lit b$i }
            lappend out [eval $who]
            ::mgx::strangerTo d m3@evil.lit
            lappend out [eval $who]
            foreach k [d matrix Keys inbox/*] {
                if {[string match @m* [dict get [d matrix Get $k] sender]]} { d matrix Put $k [dict replace [d matrix Get $k] at 1] }
            }
            d matrix Work
            lappend out [eval $who]
            set ::mgx::Forbid {}
            ::mgx::reconnect d
            lappend out [d matrix KeyCount inbox] [::mgx::bodies d $::mgx::JULIET]
        } finally {
            set ::mgx::Forbid {}
            foreach {v n} $keep { set ::tacky::xmpp::client::matrix::$v $n }
        }
    } -result {{@juliet @m1 @m1 @m1} {@juliet @m1 @m2 @m2 @m2} {@juliet @m2 @m2 @m2 @m3} @juliet 0 waits}

# ---- written with no stream ----------------------------------------------------------------------------

proc ::mgx::offline {cl} {
    down $cl
    $cl conn fire_disconnect gone
    pump
}
proc ::mgx::reactionsOn {cl chat} {
    lmap r [rows $cl $chat] { dict keys [$cl message messagestore reactionsForMessage $chat [dict get $r timestamp]] }
}

test guard-what-was-written-offline-goes-with-no-gateway \
    {an account with no Matrix gateway: a line, its correction and a reaction made with no stream go at the next connect, each once and in their order, with nothing more written} \
    {*}$::mgx::common -body {
        ::mgx::both
        ::mgx::offline c
        set ts [c message send -chat $::mgx::ROMEO -body "ofline"]
        c message edit -chat $::mgx::ROMEO -id [row_id_of c $::mgx::ROMEO $ts] -body "offline"
        c message react -chat $::mgx::ROMEO -id [row_id_of c $::mgx::ROMEO $ts] -emoji 👍
        set ::mgx::Wire {}
        ::mgx::up c
        list [::mgx::bodies d $::mgx::JULIET] [::mgx::reactionsOn d $::mgx::JULIET] \
            [dict get [lindex [::mgx::rows c $::mgx::ROMEO] 0] server_status] [llength [::mgx::wrote c event $::mgx::NS]]
    } -result {offline 👍 {} 3}

test guard-a-line-waiting-for-keys-as-the-stream-ends-goes-once \
    {a line that waits for romeo's keys when the stream ends goes at the next connect, once} \
    {*}$::mgx::common -body {
        ::mgx::both
        c message send -chat $::mgx::ROMEO -body "zero"
        ::mgx::pump
        set k user/[::mgx::mxid d]
        c matrix Put $k [dict replace [c matrix Get $k] fetched_at 0]
        lappend ::mgx::Mute $::mgx::ROMEO
        set ::mgx::Wire {}
        c message send -chat $::mgx::ROMEO -body "line"
        ::mgx::pump
        set before [llength [::mgx::wrote c event $::mgx::NS]]
        ::mgx::offline c
        set ::mgx::Mute {}
        ::mgx::up c
        list $before [llength [::mgx::wrote c event $::mgx::NS]] [::mgx::bodies d $::mgx::JULIET] \
            [lmap r [::mgx::rows c $::mgx::ROMEO] { dict get $r server_status }]
    } -result {0 1 {zero line} {{} {}}}

test guard-a-file-that-fails-does-not-send-the-line-before-it-twice \
    {a line waits for romeo's keys, a file behind it fails to upload: the line goes once} \
    {*}$::mgx::common -body {
        ::mgx::both
        c message send -chat $::mgx::ROMEO -body "zero"
        ::mgx::pump
        set k user/[::mgx::mxid d]
        c matrix Put $k [dict replace [c matrix Get $k] fetched_at 0]
        set ::mgx::Wire {}
        c message send -chat $::mgx::ROMEO -body "line"
        set fts [c message send_file -chat $::mgx::ROMEO -path [::mgx::mkfile f.bin 12345] -mime application/octet-stream]
        c matrix FailFile $::mgx::ROMEO $fts "upload refused"
        ::mgx::pump
        llength [::mgx::wrote c event $::mgx::NS]
    } -result 1

# ---- a new device of ours, and the lines from before it (megolm-0 §6) ----------------------------

# The pauses of the asking and the answering shortened for SCRIPT.
proc ::mgx::quick {script} {
    set keep {}
    foreach {v n} {ANSWER_PAUSE_MS 1 REFILE_MS 1} {
        lappend keep $v [set ::tacky::xmpp::client::matrix::$v]
        set ::tacky::xmpp::client::matrix::$v $n
    }
    try { uplevel 1 $script } finally {
        foreach {v n} $keep { set ::tacky::xmpp::client::matrix::$v $n }
    }
}
proc ::mgx::settle {{n 12}} {
    for {set i 0} {$i < $n} {incr i} {
        after 5 {set ::mgx::_w 1}
        vwait ::mgx::_w
        pump
    }
}
# A trusts B's device (T): its codes compared, or `marked`, by hand alone.
proc ::mgx::trusts {a b {t compared}} {
    set more [if {$t eq "compared"} { list -compared_key [dict get [$b matrix Get device/[mxid $b]/[dev $b]] ed25519] }]
    $a matrix trust -mxid [mxid $b] -device [dev $b] -trust [expr {$t in {compared marked} ? "verified" : $t}] {*}$more
    pump
}
# Juliet's balcony device c and romeo write in Megolm; then her tomb device
# e comes for the first time and reads the archive.
proc ::mgx::newDevice {} {
    up {c d}
    on c
    on d
    foreach n {1 2} { c message send -chat $::mgx::ROMEO -body "hers $n"; pump }
    d message send -chat $::mgx::JULIET -body "his 1"
    pump
    up e
    replay e
    e matrix set_encrypted -jid $::mgx::ROMEO
    pump
}
proc ::mgx::texts {cl chat} { lmap r [rows $cl $chat] { expr {[dict get $r unreadable] eq "" ? [dict get $r body] : "?"} } }
# The room keys CL gave out by request: {to-device types} it wrote.
proc ::mgx::kinds {cl} { lmap s [wrote $cl to-device $::mgx::NS] { xsearch $s to-device -get @type } }

test guard-a-new-device-gets-the-lines-from-before-it-whoever-verifies-first \
    {her new device reads nothing of before it; it asks before the old one has verified it and is refused; once verified there it gets every key with nothing more asked by the user, in either order of the two verifications; a line after it, whose session it got at a later index, changes nothing} \
    {*}$::mgx::common -body {
        set out {}
        ::mgx::quick {
            ::mgx::newDevice
            lappend out [::mgx::texts e $::mgx::ROMEO]
            # The running session reaches the new device from here on.
            c message send -chat $::mgx::ROMEO -body "hers 3"
            ::mgx::settle
            lappend out [::mgx::texts e $::mgx::ROMEO]
            ::mgx::trusts e c
            ::mgx::settle
            lappend out [::mgx::texts e $::mgx::ROMEO] [c matrix KeyCount asked]
            ::mgx::trusts c e
            ::mgx::settle
            lappend out [::mgx::texts e $::mgx::ROMEO] [c matrix KeyCount asked] [e matrix KeyCount pending]
        }
        set out
    } -result {{? ? ?} {? ? ? {hers 3}} {? ? ? {hers 3}} 2 {{hers 1} {hers 2} {his 1} {hers 3}} 0 0}

test guard-a-new-device-asks-when-the-old-one-is-verified-later \
    {the old device verifies the new one first; the new one, which had nobody to ask, asks as soon as it verifies the old one} \
    {*}$::mgx::common -body {
        ::mgx::quick {
            ::mgx::newDevice
            ::mgx::trusts c e
            ::mgx::settle
            set out [list [::mgx::texts e $::mgx::ROMEO]]
            ::mgx::trusts e c
            ::mgx::settle
            lappend out [::mgx::texts e $::mgx::ROMEO]
        }
        set out
    } -result {{? ? ?} {{hers 1} {hers 2} {his 1}}}

test guard-a-device-only-marked-as-trusted-gets-the-new-lines-and-none-of-before \
    {both devices of hers mark each other as trusted with no codes compared: the new one reads the lines written from then on, is refused the older ones and asks nobody for them; once the codes are compared it gets those too, with nothing more asked by the user} \
    {*}$::mgx::common -body {
        set out {}
        ::mgx::quick {
            ::mgx::newDevice
            ::mgx::trusts e c marked
            ::mgx::trusts c e marked
            ::mgx::settle
            c message send -chat $::mgx::ROMEO -body "hers 3"
            ::mgx::settle
            lappend out [::mgx::texts e $::mgx::ROMEO] [e.matrix.keysin KeyHolders]
            # It asks all the same, as an older version would: kept.
            regexp {^pending/([^/]*)/(.*)$} [lindex [e matrix Keys pending/*] 0] -> room sid
            c matrix OnKeyRequest [::mgx::mxid e] [::mgx::dev e] [::mgx::M room_key_request request r9 [::mgx::dev e] $room $sid K]
            ::mgx::settle
            lappend out [::mgx::texts e $::mgx::ROMEO] [c matrix KeyCount asked]
            ::mgx::reconnect c
            ::mgx::settle
            lappend out [::mgx::texts e $::mgx::ROMEO] [c matrix KeyCount asked]
            ::mgx::trusts c e
            ::mgx::trusts e c
            ::mgx::settle
            lappend out [::mgx::texts e $::mgx::ROMEO] [c matrix KeyCount asked]
        }
        set out
    } -result {{? ? ? {hers 3}} {} {? ? ? {hers 3}} 1 {? ? ? {hers 3}} 1 {{hers 1} {hers 2} {his 1} {hers 3}} 0}

test guard-a-comparison-is-of-the-key-it-names-and-lasts-until-the-trust-is-taken-back \
    {a compared key that is another than the device's changes nothing, and goes with no other word than verified; the device's own, spaced as a person reads it, is a comparison, which marking the device again does not undo; the trust taken back, or the device blocked, ends it: marked by hand after that it is not compared until the codes are compared anew} \
    {*}$::mgx::common -body {
        ::mgx::up {c e}
        set m [::mgx::mxid e]
        set dev [::mgx::dev e]
        set key [dict get [e matrix Get device/$m/$dev] ed25519]
        set see {{} { upvar 1 m m dev dev
            foreach x [c matrix devices -mxid $m] {
                if {[dict get $x device_id] eq $dev} { return [list [dict get $x trust] [dict get $x compared] [llength [c.matrix.keysin KeyHolders]]] }
            }
        }}
        set out [list [::mgx::code [list c matrix trust -mxid $m -device $dev -trust verified -compared_key [string repeat A 43]]] \
            [apply $see]]
        lappend out [::mgx::code [list c matrix trust -mxid $m -device $dev -trust blocked -compared_key $key]] [apply $see]
        foreach w [list [list verified -compared_key "[string range $key 0 3] [string range $key 4 end]"] verified \
                unverified verified [list verified -compared_key $key] blocked verified] {
            c matrix trust -mxid $m -device $dev -trust {*}$w
            ::mgx::pump
            lappend out [apply $see]
        }
        set out
    } -result {{MATRIX KEY_MISMATCH} {unverified 0 0} {MATRIX ARG} {unverified 0 0} {verified 1 1} {verified 1 1} {unverified 0 0} {verified 0 0} {verified 1 1} {blocked 0 0} {verified 0 0}}

test guard-a-kept-request-outlives-a-restart-and-is-answered-to-the-verified-alone \
    {the refused requests of her new device: none answered while it is unverified, nor over a reconnect; romeo's device, verified, asking for the same gets nothing and is not kept; verified, the new one gets its keys at the next connect} \
    {*}$::mgx::common -body {
        ::mgx::quick {
            ::mgx::newDevice
            ::mgx::trusts e c
            ::mgx::settle
            set out [list [c matrix KeyCount asked]]
            set ::mgx::Wire {}
            ::mgx::reconnect c
            ::mgx::settle
            lappend out [lsearch -all -inline [::mgx::kinds c] m.room.encrypted] [c matrix KeyCount asked]
            c matrix trust -mxid [::mgx::mxid d] -device [::mgx::dev d] -trust verified
            regexp {^asked/[^/]*/([^/]*)/(.*)$} [lindex [c matrix Keys asked/*] 0] -> room sid
            c matrix OnKeyRequest [::mgx::mxid d] [::mgx::dev d] [::mgx::M room_key_request request r9 [::mgx::dev d] $room $sid K]
            ::mgx::settle
            lappend out [lsearch -all -inline [::mgx::kinds c] m.room.encrypted] [c matrix KeyCount asked]
            ::mgx::offline c
            ::mgx::trusts c e
            ::mgx::up c
            ::mgx::settle
            lappend out [c matrix KeyCount asked] [::mgx::texts e $::mgx::ROMEO]
        }
        set out
    } -result {2 {} 2 {} 2 0 {{hers 1} {hers 2} {his 1}}}

test guard-kept-requests-are-bounded \
    {at most ASKED_MAX requests of our unverified devices are kept, the oldest let go; one withdrawn is forgotten; one older than ASKED_KEEP_MS is not answered; a blocked device's is not kept} \
    {*}$::mgx::common -body {
        ::mgx::up {c e}
        set keep $::tacky::xmpp::client::matrix::ASKED_MAX
        set ::tacky::xmpp::client::matrix::ASKED_MAX 3
        set ids { lmap k [c matrix Keys asked/*] { lindex [split $k /] end } }
        try {
            for {set i 0} {$i < 5} {incr i} {
                c matrix Put megolm_in/!r:x/s$i [dict create pickle "" sender_key K ed25519 E]
                c matrix OnKeyRequest [::mgx::mxid e] [::mgx::dev e] [::mgx::M room_key_request request q$i [::mgx::dev e] !r:x s$i K]
                after 2
            }
        } finally { set ::tacky::xmpp::client::matrix::ASKED_MAX $keep }
        set out [list [eval $ids]]
        c matrix OnKeyRequest [::mgx::mxid e] [::mgx::dev e] [::mgx::M room_key_request request_cancellation q3 [::mgx::dev e]]
        lappend out [eval $ids]
        foreach k [c matrix Keys asked/*] { c matrix Put $k [dict replace [c matrix Get $k] at 1] }
        ::mgx::pump
        set ::mgx::Wire {}
        ::mgx::quick { ::mgx::trusts c e; ::mgx::settle }
        lappend out [eval $ids] [::mgx::kinds c]
        ::mgx::trusts c e blocked
        c matrix OnKeyRequest [::mgx::mxid e] [::mgx::dev e] [::mgx::M room_key_request request q9 [::mgx::dev e] !r:x s1 K]
        lappend out [eval $ids]
    } -result {{s2 s3 s4} {s2 s4} {} {} {}}

test guard-an-earlier-key-is-taken-only-of-the-same-session \
    {a sender's key held from index 2: a forward from the start is taken, and the record stays the sender's, not forwarded, with what it had seen; one under the same session id whose ratchet is another's, one that names another Ed25519 key, and a backup's copy leave it as it is; the sender's own at 2 over a forward from 0 keeps the start} \
    {*}$::mgx::common -body {
        ::mgx::both
        set room !r:x.lit
        set a [dict create curve25519 [string repeat A 43] ed25519 [string repeat a 43]]
        set g [::tacky::olm group new]
        set sid [::tacky::olm group id $g]
        set first [::tacky::olm inbound new [::tacky::olm group session_key $g]]
        ::tacky::olm group encrypt $g x
        ::tacky::olm group encrypt $g x
        set k2 [::mgx::roomKeyOf $g $room]
        set full [::tacky::olm inbound export $first 0]
        # The same signing key over a ratchet of somebody's making.
        set raw [::mgx::M unb64 $full]
        set forged [::mgx::M b64 [string range $raw 0 4][::tacky::crypto::random 128][string range $raw 133 end]]
        set fwd {{key ed} { upvar 1 room room sid sid a a
            ::mgx::M forwarded_room_key $room $sid $key [dict get $a curve25519] $ed }}
        set see { list [dict get [::mgx::sessionRow d $g $room] first_index] [dict get [::mgx::sessionRow d $g $room] forwarded] \
            [dict get [::mgx::sessionRow d $g $room] mxid] [dict get [::mgx::sessionRow d $g $room] seen] }
        d matrix OnRoomKey @x:x.lit DEV $a $k2 0
        d matrix NoteSeen megolm_in/$room/$sid 2 {$e2}
        set out {}
        d matrix OnRoomKey [::mgx::mxid d] OWN $a [apply $fwd $forged [dict get $a ed25519]] 1
        lappend out [eval $see]
        d matrix OnRoomKey [::mgx::mxid d] OWN $a [apply $fwd $full [string repeat z 43]] 1
        lappend out [eval $see]
        d matrix OnRoomKey [::mgx::mxid d] "" {curve25519 "" ed25519 ""} [apply $fwd $full [dict get $a ed25519]] 1 1
        lappend out [eval $see]
        d matrix OnRoomKey [::mgx::mxid d] OWN $a [apply $fwd $full [dict get $a ed25519]] 1
        lappend out [eval $see]
        d matrix Del megolm_in/$room/$sid
        d matrix OnRoomKey [::mgx::mxid d] OWN $a [apply $fwd $full [dict get $a ed25519]] 1
        d matrix OnRoomKey @x:x.lit DEV $a $k2 0
        lappend out [eval $see]
    } -result {{2 0 @x:x.lit {2 {$e2}}} {2 0 @x:x.lit {2 {$e2}}} {2 0 @x:x.lit {2 {$e2}}} {0 0 @x:x.lit {2 {$e2}}} {0 0 @x:x.lit {}}}

test guard-lines-an-older-version-forgot-are-asked-for-once \
    {a store in which placeholders wait and nothing asks for their keys: they are found some way into the session, asked for and read; the store is looked through once, not at the next start} \
    {*}$::mgx::common -body {
        ::mgx::quick {
            ::mgx::newDevice
            ::mgx::settle
            foreach k [e matrix Keys pending/*] { e matrix Del $k }
            e matrix Del refiled
            ::mgx::trusts c e
            ::mgx::trusts e c
            ::mgx::settle
            set out [list [::mgx::texts e $::mgx::ROMEO]]
            ::mgx::reconnect e
            ::mgx::settle
            lappend out [::mgx::texts e $::mgx::ROMEO] [e matrix Get refiled]
            foreach k [e matrix Keys pending/*] { e matrix Del $k }
            ::mgx::reconnect e
            ::mgx::settle
            lappend out [e matrix KeyCount pending]
        }
        set out
    } -result {{? ? ?} {{hers 1} {hers 2} {his 1}} 1 0}

test guard-asking-is-bounded \
    {fifty sessions wait: KEYREQ_PER_MIN go in a minute, the rest in the next ones, each once; what is not answered is asked for again after ten minutes, twenty and so on, KEYREQ_TRIES times in all} \
    {*}$::mgx::common -body {
        ::mgx::up {c e}
        ::mgx::trusts e c
        for {set i 0} {$i < 50} {incr i} { e matrix AddPending !r:x s$i $::mgx::ROMEO "\$x$i" K$i }
        set asked { lmap k [e matrix Keys pending/*] { dict get [e matrix Get $k] tries } }
        set count {l { tcl::mathop::+ {*}$l }}
        set out [list [apply $count [eval $asked]]]
        # The clock moved: the rows and the minute's record made older.
        set older {ms {
            foreach k [e matrix Keys pending/*] {
                set p [e matrix Get $k]
                if {[dict get $p requested_at]} { e matrix Put $k [dict replace $p requested_at [expr {[dict get $p requested_at] - $ms}]] }
            }
            set v [lindex [e.matrix.keysin info vars KeyReqs] 0]
            set $v [lmap t [set $v] { expr {$t - $ms} }]
        }}
        foreach m {1 1 1} { apply $older 61000; e matrix AskDue; lappend out [apply $count [eval $asked]] }
        lappend out [lsort -unique [eval $asked]]
        foreach min {9 19 30} { apply $older [expr {$min * 60000}]; foreach m {1 2 3} { e matrix AskDue; apply $older 61000 } ; lappend out [apply $count [eval $asked]] }
        for {set d 0} {$d < 12} {incr d} { apply $older 86400000; foreach m {1 2 3} { e matrix AskDue; apply $older 61000 } }
        lappend out [lsort -unique [eval $asked]]
    } -result {20 40 50 50 1 100 150 150 8}

test guard-an-answer-in-olm-leaves-the-newest-ratchet-in-the-store \
    {a verified device of ours asks for a key inside Olm and is answered at once on the same Olm session: what the store keeps of the session is what stands after the answer, and a device started again from it still writes what the other opens} \
    {*}$::mgx::common -body {
        ::mgx::newDevice
        ::mgx::trusts c e
        ::mgx::trusts e c
        ::mgx::settle
        set stored {{cl} {
            set out {}
            foreach k [$cl matrix Keys olm/*] {
                lappend out [expr {[encoding convertfrom utf-8 [[$cl store] module_get [$cl account_id] matrix $k]] eq [$cl matrix Get $k]}]
            }
            lsort -unique $out
        }}
        set out [list [apply $stored c]]
        regexp {^megolm_in/([^/]*)/(.*)$} [lindex [c matrix Keys megolm_in/*] 0] -> room sid
        set k [c matrix Get megolm_in/$room/$sid]
        set req [::mgx::M room_key_request request r1 [::mgx::dev e] $room $sid [dict get $k sender_key]]
        set ::mgx::Wire {}
        e matrix SendOlm [list [::mgx::mxid c] [::mgx::dev c]] m.room_key_request $req ""
        ::mgx::settle
        lappend out [::mgx::kinds c] [apply $stored c]
    } -result {1 m.room.encrypted 1}

test guard-an-answer-that-is-not-stored-is-not-sent-and-the-session-goes-on \
    {the commit of such an answer fails: nothing of it goes out, what opened the message is stored all the same and the message is out of the inbox; the same asked again is answered, and the store has what stands then} \
    {*}$::mgx::common -body {
        ::mgx::newDevice
        ::mgx::trusts c e
        ::mgx::trusts e c
        ::mgx::settle
        regexp {^megolm_in/([^/]*)/(.*)$} [lindex [c matrix Keys megolm_in/*] 0] -> room sid
        set sk [dict get [c matrix Get megolm_in/$room/$sid] sender_key]
        set ask {
            set ::mgx::Wire {}
            e matrix SendOlm [list [::mgx::mxid c] [::mgx::dev c]] m.room_key_request \
                [::mgx::M room_key_request request r[incr n] [::mgx::dev e] $room $sid $sk] ""
            ::mgx::settle
            lappend out [llength [::mgx::wrote c to-device $::mgx::NS]] [c matrix KeyCount inbox]
        }
        # The first commit of c's that writes an olm/ row fails.
        proc ::mgx::refuseOlm {cmd op} {
            if {[lindex $cmd 1] ne "commit" || ![string match "*key olm/*" $cmd]} return
            trace remove execution [c store] enter ::mgx::refuseOlm
            error "the disk is full"
        }
        trace add execution [c store] enter ::mgx::refuseOlm
        set out {}
        eval $ask
        eval $ask
        set same 1
        foreach k [c matrix Keys olm/*] {
            if {[encoding convertfrom utf-8 [[c store] module_get [c account_id] matrix $k]] ne [c matrix Get $k]} { set same 0 }
        }
        lappend out $same
    } -cleanup [concat {catch {trace remove execution [c store] enter ::mgx::refuseOlm};} [dict get $::mgx::common -cleanup]] \
    -result {0 0 1 0 1}

test guard-an-olm-message-of-a-key-its-sender-does-not-list-opens-no-session \
    {a good pre-key message that opens with our fallback key, from an Olm account that no device of its sender's node has: the node is read, the message let go, and nothing of it is kept, no session, no room key; from the same account the sender's node has listed since, one is taken} \
    {*}$::mgx::common -body {
        ::mgx::up {c d}
        set acc [::tacky::olm account new]
        set id [::tacky::olm account identity $acc]
        set mx [::mgx::mxid d]
        set dev [::mgx::G device_id $::mgx::ROMEO attic [dict get $id ed25519]]
        set own [c matrix own_keys]
        set g [::tacky::olm group new]
        set send {{n} {
            upvar 1 acc acc id id mx mx own own g g
            set fb [::mgx::M jparse [c matrix FallbackText]]
            set key [::mgx::M jval $fb [lindex [::mgx::M jkeys $fb] 0] key]
            set h [::tacky::olm session outbound $acc [dict get $own curve25519] $key]
            set plain [::mgx::M olm_wrap $mx [dict get $id ed25519] [dict get $own mxid] [dict get $own ed25519] m.room_key \
                [::mgx::M room_key !r:x [::tacky::olm group id $g] [::tacky::olm group session_key $g]]]
            set enc [::tacky::olm session encrypt $h [encoding convertto utf-8 $plain]]
            set body [::mgx::M jtext [::mgx::M olm_event [dict get $id curve25519] [dict get $own curve25519] \
                [dict get $enc type] [dict get $enc body]]]
            c conn feed [j message -from $::mgx::ROMEO/attic -to $::mgx::JULIET -type chat -id a$n {
                j to-device -ns $::mgx::NS -type m.room.encrypted -txn a$n { j device -id [::mgx::dev c] -body $body }
            }]
            ::mgx::settle
            list [llength [c matrix Keys olm/[dict get $id curve25519]/*]] [c matrix KeyCount megolm_in] [c matrix KeyCount inbox]
        }}
        set out [list [apply $send 1]]
        set keys [::mgx::M jtext [::mgx::M device_keys $acc $mx $dev]]
        ::tacky::olm account generate_fallback_key $acc
        set fb [::mgx::M jtext [::mgx::M fallback_key_json $acc $mx $dev]]
        dict set ::mgx::Pep $::mgx::ROMEO $::mgx::NS $dev [j item -id $dev {
            j device -ns $::mgx::NS -id $dev { j keys -body $keys; j fallback -body $fb }
        }]
        lappend out [apply $send 2]
    } -result {{0 0 0} {1 1 0}}

test guard-what-an-olm-message-moved-is-never-stored-over-a-newer-row \
    {the rows' bracket: while a message's ops wait, another commit of the same session's row takes them along, before its own; one of another row leaves them waiting; a second message's do not drop the first's; the end stores what is left} \
    {*}$::mgx::common -body {
        ::mgx::up c
        set id [c account_id]
        set r c.matrix.rows
        set stored {{args} {
            upvar 1 id id
            lmap k $args { expr {[catch {[c store] module_get $id matrix $k} v] ? "" : $v} }
        }}
        $r along [list [$r PutOp olm/C/1 opened]]
        $r commit [list [$r PutOp user/@x:y {verified 0}]]
        set out [list [apply $stored olm/C/1 user/@x:y]]
        $r commit [list [$r PutOp olm/C/1 answered]]
        $r alongEnd
        lappend out [apply $stored olm/C/1]
        $r along [list [$r PutOp olm/C/2 opened]]
        $r along [list [$r PutOp olm/C/3 opened]]
        lappend out [apply $stored olm/C/2 olm/C/3]
        $r alongEnd
        lappend out [apply $stored olm/C/3] [catch {$r by nothing x}]
    } -result {{{} {verified 0}} answered {opened {}} opened 1}

test guard-a-room-key-survives-a-death-while-it-is-taken \
    {a device that dies at any commit of taking a room key has, started again, the key or its message still to open: the line is read} \
    {*}$::mgx::common -body {
        ::mgx::both
        set id [d account_id]
        set ::mgx::Snap {}
        # The store as it stands before each commit from here on.
        proc ::mgx::snap {cmd op} {
            if {[lindex $cmd 1] ne "commit"} return
            lappend ::mgx::Snap [[d store] module_prefix [d account_id] matrix]
        }
        trace add execution [d store] enter ::mgx::snap
        c message send -chat $::mgx::ROMEO -body "one"
        ::mgx::pump
        trace remove execution [d store] enter ::mgx::snap
        set lost 0
        foreach rows $::mgx::Snap {
            if {![dict exists $rows [lindex [lsearch -glob -inline [dict keys $rows] inbox/*] 0]]} continue
            d destroy
            tacky_client d -host montague.lit -port 5222 -username romeo -password pass -resource garden \
                -owner ::mgx::owner -data-dir [file join $::mgx::dir d data] -cache-dir [file join $::mgx::dir d cache]
            d conn configure -bound-jid [::mgx::full d]
            [d store] commit [lmap {k v} $rows { ::tacky::core::storage::op_module_put $id matrix $k $v }]
            d matrix Load
            set ::mgx::Up {c e}
            ::mgx::up d
            if {![d matrix KeyCount megolm_in]} { incr lost }
        }
        list [expr {[llength $::mgx::Snap] > 2}] $lost
    } -result {1 0}

test guard-a-fallback-key-made-anew-is-published-before-the-old-one-goes \
    {a live claim over the rate finds the fallback key a week old and makes another: a day later, the old one let go, what a peer seals to the key of our item still opens} \
    {*}$::mgx::common -body {
        ::mgx::up
        c matrix SetA fb_at [expr {[clock milliseconds] - 8 * 86400000}]
        set keep $::tacky::xmpp::client::matrix::CLAIM_PER_MIN
        set ::tacky::xmpp::client::matrix::CLAIM_PER_MIN 0
        try {
            c conn feed [j iq -type get -id q1 -from $::mgx::ROMEO/garden -to [::mgx::full c] {
                j claim -ns $::mgx::NS { j key -device [::mgx::dev c] }
            }]
            ::mgx::pump
        } finally { set ::tacky::xmpp::client::matrix::CLAIM_PER_MIN $keep }
        c matrix Tick [expr {[clock milliseconds] + 86400001}]
        ::mgx::offline c
        ::mgx::on d
        d message send -chat $::mgx::JULIET -body "by the fallback key"
        ::mgx::pump
        ::mgx::up c
        ::mgx::replay c
        ::mgx::bodies c $::mgx::ROMEO
    } -result {{by the fallback key}}

test guard-a-fallback-key-is-replaced-weekly-in-a-long-session \
    {a session that has lasted a week: the item gets another fallback key at the next tick; the old one is not let go while the server has not taken the item, and is a day after it has} \
    {*}$::mgx::common -body {
        ::mgx::up c
        set item { xsearch [dict get $::mgx::Pep $::mgx::JULIET $::mgx::NS [::mgx::dev c]] device fallback -get body }
        set old [eval $item]
        c matrix SetA fb_at [expr {[clock milliseconds] - 8 * 86400000}]
        dict set ::mgx::Forbid "" internal-server-error
        dict set ::mgx::Forbid $::mgx::JULIET internal-server-error
        c matrix Tick
        ::mgx::pump
        c matrix Tick [expr {[clock milliseconds] + 86400001}]
        set out [list [expr {[eval $item] eq $old}] [expr {[c matrix A fb_prev_at] > 0}]]
        set ::mgx::Forbid {}
        c matrix PublishDevice
        ::mgx::pump
        lappend out [expr {[eval $item] eq $old}] [expr {[c matrix A fb_prev_at] > 0}]
        c matrix Tick [expr {[clock milliseconds] + 86400001}]
        lappend out [c matrix A fb_prev_at]
    } -result {1 1 0 1 0}

test guard-a-retraction-whose-key-comes-late-is-applied \
    {juliet's retraction read before its room key waits; the key come, her message is retracted} \
    {*}$::mgx::common -body {
        ::mgx::both
        set ts [c message send -chat $::mgx::ROMEO -body "take it back"]
        ::mgx::pump
        set k megolm_out/[c matrix RoomOf $::mgx::ROMEO]
        c matrix Put $k [dict replace [c matrix Get $k] members_changed 1]
        ::mgx::holding {
            c message retract -chat $::mgx::ROMEO -id [row_id_of c $::mgx::ROMEO $ts]
            ::mgx::pump
        }
        ::mgx::letGo
        dict get [lindex [::mgx::rows d $::mgx::JULIET] 0] retracted
    } -result 1

test guard-a-reaction-taken-back-before-it-went-does-not-go \
    {a reaction set and taken back while the first is still queued: romeo ends with none, as our own row says} \
    {*}$::mgx::common -body {
        ::mgx::both
        set ts [c message send -chat $::mgx::ROMEO -body "one"]
        ::mgx::pump
        ::mgx::offline c
        set rid [row_id_of c $::mgx::ROMEO $ts]
        c message react -chat $::mgx::ROMEO -id $rid -emoji 👍
        c message react -chat $::mgx::ROMEO -id $rid -emoji 👍
        ::mgx::up c
        c message send -chat $::mgx::ROMEO -body "two"
        ::mgx::pump
        list [::mgx::reactionsOn c $::mgx::ROMEO] [::mgx::reactionsOn d $::mgx::JULIET]
    } -result {{{} {}} {{} {}}}

test guard-a-first-verification-ends-the-session-the-others-hold \
    {romeo wrote to both of juliet's devices, then verifies one: his next line is not readable to the one he did not verify} \
    {*}$::mgx::common -body {
        ::mgx::both
        d message send -chat $::mgx::JULIET -body "to both"
        ::mgx::pump
        d matrix trust -mxid [::mgx::mxid c] -device [::mgx::dev c] -trust verified
        ::mgx::pump
        d message send -chat $::mgx::JULIET -body "to the verified one"
        ::mgx::pump
        set sid { dict get [d matrix Get megolm_out/[d matrix RoomOf $::mgx::JULIET]] sid }
        set now [eval $sid]
        d message send -chat $::mgx::JULIET -body "and another"
        ::mgx::pump
        set same [expr {[eval $sid] eq $now}]
        # Verified too, the other reads what comes after, in the same session.
        d matrix trust -mxid [::mgx::mxid e] -device [::mgx::dev e] -trust verified
        d message send -chat $::mgx::JULIET -body "to both again"
        ::mgx::pump
        list [lrange [::mgx::bodies c $::mgx::ROMEO] end-2 end] [expr {"to the verified one" in [::mgx::bodies e $::mgx::ROMEO]}] \
            $same [expr {[eval $sid] eq $now}] [lindex [::mgx::bodies e $::mgx::ROMEO] end]
    } -result {{{to the verified one} {and another} {to both again}} 0 1 1 {to both again}}

test guard-the-users-word-on-a-bound-device-stands \
    {a device bound to an OMEMO one: verified, not, blocked, not, blocked, verified by the user's hand: each time the row says his word, the OMEMO device goes with it, and the host is told what the row says} \
    {*}$::mgx::common -body {
        ::mgx::up {c d}
        d matrix state -jid $::mgx::JULIET
        ::mgx::pump
        set m [::mgx::mxid c]
        set dev [::mgx::dev c]
        lmap t {verified unverified blocked unverified blocked verified} {
            set ::_emitted {}
            d matrix trust -mxid $m -device $dev -trust $t
            ::mgx::pump
            set told [lsort -unique [lmap e [::mgx::events matrix <DeviceTrust>] { dict get $e -trust }]]
            list [dict get [d matrix Get device/$m/$dev] trust] $told [dict get [d omemo Row $::mgx::JULIET [c omemo VoiceDevice]] trust]
        }
    } -result {{verified verified trusted} {unverified unverified undecided} {blocked blocked untrusted} {unverified unverified undecided} {blocked blocked untrusted} {verified verified trusted}}

test guard-the-users-word-on-an-own-bound-device-stands \
    {the same for a device of our own, whose OMEMO device a tap never trusts: let off a block it is not blocked, and a tap leaves the OMEMO device undecided} \
    {*}$::mgx::common -body {
        ::mgx::up {c e}
        c matrix BindingsOf [::mgx::mxid c]
        ::mgx::pump
        set m [::mgx::mxid e]
        set dev [::mgx::dev e]
        lmap t {blocked verified blocked unverified} {
            c matrix trust -mxid $m -device $dev -trust $t
            ::mgx::pump
            list [dict get [c matrix Get device/$m/$dev] trust] [dict get [c omemo Row $::mgx::JULIET [e omemo VoiceDevice]] trust]
        }
    } -result {{blocked untrusted} {verified undecided} {blocked untrusted} {unverified undecided}}

test guard-a-device-let-off-its-block-reads-the-next-line \
    {romeo blocks juliet's device e, writes, and lets it off: his next line reaches it, in the session that runs} \
    {*}$::mgx::common -body {
        ::mgx::both
        ::mgx::trusts d e blocked
        d message send -chat $::mgx::JULIET -body "not for e"
        ::mgx::pump
        ::mgx::trusts d e unverified
        d message send -chat $::mgx::JULIET -body "for e too"
        ::mgx::pump
        list [lindex [::mgx::bodies e $::mgx::ROMEO] end] [expr {"not for e" in [::mgx::bodies e $::mgx::ROMEO]}]
    } -result {{for e too} 0}

test guard-what-was-changed-offline-outlives-the-process \
    {a line, its correction and a reaction to romeo's line made with no stream, a retraction of another of ours, and a reaction set and taken back; the process ends and another reads the store: all goes at its connect, the correction behind the line it corrects, and nothing is left to go} \
    {*}$::mgx::common -body {
        ::mgx::both
        set gone [c message send -chat $::mgx::ROMEO -body "to go"]
        ::mgx::pump
        d message send -chat $::mgx::JULIET -body "romeo's"
        ::mgx::pump
        set his [dict get [lindex [::mgx::rows c $::mgx::ROMEO] 1] timestamp]
        ::mgx::offline c
        set ts [c message send -chat $::mgx::ROMEO -body "ofline"]
        c message edit -chat $::mgx::ROMEO -id [row_id_of c $::mgx::ROMEO $ts] -body "offline"
        c message react -chat $::mgx::ROMEO -id [row_id_of c $::mgx::ROMEO $his] -emoji 👍
        c message retract -chat $::mgx::ROMEO -id [row_id_of c $::mgx::ROMEO $gone]
        foreach n {1 2} { c message react -chat $::mgx::ROMEO -id [row_id_of c $::mgx::ROMEO $his] -emoji 🎉 }
        set out [c matrix KeyCount job]
        # What a process that starts anew has: the rows alone.
        foreach v {SendQ SendBusy} { set [lindex [c.matrix.sendqueue info vars $v] 0] [dict create] }
        foreach v {Ns Sub St} { set [lindex [c.matrix.rows info vars $v] 0] [dict create] }
        c matrix Load
        set ::mgx::Wire {}
        ::mgx::up c
        ::mgx::settle
        lappend out [lmap r [::mgx::rows d $::mgx::JULIET] { list [dict get $r body] [dict get $r retracted] }] \
            [::mgx::reactionsOn d $::mgx::JULIET] [c matrix KeyCount job] \
            [lmap r [::mgx::rows c $::mgx::ROMEO] { dict get $r server_status }]
    } -result {3 {{{} 1} {romeo's 0} {offline 0}} {{} 👍 {}} 0 {{} {} {}}}

test guard-a-line-read-writes-no-room-row \
    {a member's lines in a Megolm room: the room's row stands as it is, and follows a member who goes or comes at once} \
    {*}$::mgx::common -body {
        ::mgx::up {c d}
        ::mgx::room $::mgx::ROOM [dict create $::mgx::JULIET owner $::mgx::ROMEO member nurse@capulet.lit member]
        foreach cl {c d} { ::mgx::join $cl $::mgx::ROOM }
        foreach cl {c d} { $cl matrix set_encrypted -jid $::mgx::ROOM }
        ::mgx::pump
        foreach cl {c d} { $cl matrix TakeNative $::mgx::ROOM?join 1 }
        set k room/[c matrix RoomOf $::mgx::ROOM]
        set was [c matrix Get $k]
        foreach n {1 2} { d message send -chat $::mgx::ROOM?join -body "line $n"; ::mgx::pump }
        set out [list [::mgx::bodies c $::mgx::ROOM?join] [expr {[c matrix Get $k] eq $was}]]
        ::mgx::affiliate $::mgx::ROOM nurse@capulet.lit none
        lappend out [lsort [dict keys [dict get [c matrix Get $k] members]]]
        ::mgx::affiliate $::mgx::ROOM tybalt@capulet.lit member
        lappend out [lsort [dict keys [dict get [c matrix Get $k] members]]]
    } -result {{{line 1} {line 2}} 1 {@juliet:capulet.lit @romeo:montague.lit} {@juliet:capulet.lit @romeo:montague.lit @tybalt:capulet.lit}}

test guard-a-chats-trust-follows-its-devices \
    {the word the chat list shows of a chat's devices: after a verification, a block and a device that is gone} \
    {*}$::mgx::common -body {
        ::mgx::both
        d message send -chat $::mgx::JULIET -body x
        ::mgx::pump
        set word { dict get [d matrix entryOf $::mgx::JULIET] trust }
        set out [list [eval $word]]
        foreach {cl t} {c verified e verified e blocked} { ::mgx::trusts d $cl $t; lappend out [eval $word] }
        ::mgx::offline e
        dict unset ::mgx::Pep $::mgx::JULIET $::mgx::NS [::mgx::dev e]
        ::mgx::notify $::mgx::JULIET $::mgx::NS {} [list [::mgx::dev e]]
        ::mgx::pump
        lappend out [eval $word]
    } -result {unverified mixed verified mixed verified}

# SCRIPT with one device a turn of the loop.
proc ::mgx::sliced {script} {
    set keep $::tacky::xmpp::client::matrix::OLM_SLICE
    set ::tacky::xmpp::client::matrix::OLM_SLICE 1
    try { uplevel 1 $script } finally { set ::tacky::xmpp::client::matrix::OLM_SLICE $keep }
}
# C's line BODY to ROMEO under a new session, stopped once the first of the
# two devices it is shared with has its message.
proc ::mgx::halfShared {body} {
    set k megolm_out/[c matrix RoomOf $::mgx::ROMEO]
    c matrix Put $k [dict replace [c matrix Get $k] members_changed 1]
    set ::mgx::Wire {}
    c message send -chat $::mgx::ROMEO -body $body
    for {set i 0} {$i < 50 && ![llength [lsearch -all -inline [c conn get_written] {*m.room.encrypted*}]]} {incr i} { update idletasks }
    llength [lsearch -all -inline [c conn get_written] {*m.room.encrypted*}]
}

test guard-a-key-shared-in-slices-goes-before-its-line \
    {one device a turn: the line goes after every device has its key, and both read it} \
    {*}$::mgx::common -body {
        ::mgx::both
        c message send -chat $::mgx::ROMEO -body "zero"
        ::mgx::pump
        ::mgx::sliced {
            set out [::mgx::halfShared "one"]
            ::mgx::pump
        }
        set order {}
        foreach w $::mgx::Wire {
            lassign $w who s
            if {$who ne "c"} continue
            if {[xsearch $s to-device -get node] ne ""} { lappend order key }
            if {[xsearch $s event -get node] ne ""} { lappend order line }
        }
        list $out $order [lindex [::mgx::bodies d $::mgx::JULIET] end] [lindex [::mgx::bodies e $::mgx::ROMEO] end]
    } -result {1 {key key line} one one}

test guard-who-is-left-out-while-a-key-is-shared-reads-nothing-of-the-line \
    {romeo's device is blocked when the key has gone to the first of the two: the line goes once, under a session he has no key of} \
    {*}$::mgx::common -body {
        ::mgx::both
        c message send -chat $::mgx::ROMEO -body "zero"
        ::mgx::pump
        ::mgx::sliced {
            ::mgx::halfShared "one"
            c matrix trust -mxid [::mgx::mxid d] -device [::mgx::dev d] -trust blocked
            ::mgx::pump
        }
        list [llength [::mgx::wrote c event $::mgx::NS]] [expr {"one" in [::mgx::bodies d $::mgx::JULIET]}] \
            [lindex [::mgx::bodies e $::mgx::ROMEO] end]
    } -result {1 0 one}

test guard-a-line-whose-key-was-half-shared-as-the-stream-ended-goes-once \
    {the stream ends between two slices: the line goes at the next connect, once, and both read it} \
    {*}$::mgx::common -body {
        ::mgx::both
        c message send -chat $::mgx::ROMEO -body "zero"
        ::mgx::pump
        ::mgx::sliced {
            ::mgx::halfShared "one"
            ::mgx::offline c
            ::mgx::up c
        }
        list [llength [::mgx::wrote c event $::mgx::NS]] [::mgx::bodies d $::mgx::JULIET] [::mgx::bodies e $::mgx::ROMEO] \
            [lmap r [::mgx::rows c $::mgx::ROMEO] { dict get $r server_status }]
    } -result {1 {zero one} {zero one} {{} {}}}

test guard-what-waits-for-a-read-under-way-is-all-kept \
    {ten room keys of romeo's new device come while his keys are being read, the bound a sender being three: all are taken when the answer is in. Of our own other device's, set aside as our node could not be read, none is let go for the bound a sender} \
    {*}$::mgx::common -body {
        ::mgx::up
        ::mgx::on
        ::mgx::on d
        set keep $::tacky::xmpp::client::matrix::ASIDE_USER
        set ::tacky::xmpp::client::matrix::ASIDE_USER 3
        set many {{from chat} {
            for {set i 0} {$i < 10} {incr i} {
                set k megolm_out/[$from matrix RoomOf $chat]
                if {[$from matrix Has $k]} { $from matrix Put $k [dict replace [$from matrix Get $k] members_changed 1] }
                $from message send -chat $chat -body "line $i"
                ::mgx::pump
            }
        }}
        try {
            c matrix Del device/[::mgx::mxid d]/[::mgx::dev d]
            lappend ::mgx::Mute $::mgx::ROMEO
            apply $many d $::mgx::JULIET
            set out [list [c matrix KeyCount inbox]]
            set ::mgx::Mute {}
            set q [lindex [lmap w $::mgx::Wire { lassign $w who s
                if {$who ne "c" || [xsearch $s -get @to] ne $::mgx::ROMEO || [xsearch $s pubsub items -get @node] ne $::mgx::NS} continue
                set s }] end]
            ::mgx::iq c $q
            ::mgx::pump
            lappend out [c matrix KeyCount inbox] [llength [lsearch -all [::mgx::texts c $::mgx::ROMEO] "line*"]]
            # Our own.
            e matrix Del device/[::mgx::mxid c]/[::mgx::dev c]
            dict set ::mgx::Forbid $::mgx::JULIET remote-server-timeout
            apply $many c $::mgx::ROMEO
            lappend out [expr {[e matrix KeyCount inbox] >= 10}]
            set ::mgx::Forbid {}
        } finally { set ::tacky::xmpp::client::matrix::ASIDE_USER $keep }
        set out
    } -result {10 0 10 1}

test guard-a-read-that-fails-at-once-is-tried-again \
    {a read of a sender's keys that fails before it is written (an account at no address): he is set aside with a next try, and not as one whose answer is on its way} \
    {*}$::mgx::common -body {
        ::mgx::both
        d matrix Put inbox/00000000000000000099 [dict create tag to-device sender @nobody:nowhere.lit at [clock milliseconds] \
            xml [::tacky::core::xml::write [j to-device -ns $::mgx::NS -type m.room.encrypted -sender @nobody:nowhere.lit \
                -body [::mgx::M jtext [::mgx::M olm_event [string repeat A 43] [dict get [d matrix own_keys] curve25519] 0 AAAA]]]]]
        d matrix Work
        set st [dict get [set [lindex [d.matrix.todevice info vars Aside] 0]] @nobody:nowhere.lit]
        list [llength $st] [lindex $st 0]
    } -result {2 1}

test guard-one-devices-requests-do-not-push-out-anothers \
    {the bound of one device's kept requests: a device that asks for ever keeps its newest, and what the other asked for stays} \
    {*}$::mgx::common -body {
        ::mgx::up {c e}
        set keep $::tacky::xmpp::client::matrix::ASKED_DEV
        set ::tacky::xmpp::client::matrix::ASKED_DEV 20
        try {
            c matrix KeepAsked OTHERDEV !r:x kept r0
            after 2
            for {set i 100} {$i < 160} {incr i} { c matrix KeepAsked [::mgx::dev e] !r:x s$i r$i }
            list [llength [c matrix Keys asked/OTHERDEV/*]] [expr {[llength [c matrix Keys asked/[::mgx::dev e]/*]] <= 20}] \
                [c matrix Has asked/[::mgx::dev e]/!r:x/s159] [c matrix Has asked/[::mgx::dev e]/!r:x/s100]
        } finally { set ::tacky::xmpp::client::matrix::ASKED_DEV $keep }
    } -result {1 1 1 0}

test guard-a-commit-that-fails-leaves-the-ratchet-to-the-next \
    {the store refuses the first commit of a room key's: the ratchet it moved goes in with what follows, and the message after it still opens} \
    {*}$::mgx::common -body {
        ::mgx::both
        c message send -chat $::mgx::ROMEO -body "zero"
        ::mgx::pump
        set ::mgx::refused 0
        proc ::mgx::refuseOne {cmd op} {
            if {!$::mgx::refused && [lindex $cmd 1] eq "commit" && [string match *megolm_in/* $cmd]} { set ::mgx::refused 1; error "disk full" }
        }
        set k megolm_out/[c matrix RoomOf $::mgx::ROMEO]
        c matrix Put $k [dict replace [c matrix Get $k] members_changed 1]
        trace add execution [d store] enter ::mgx::refuseOne
        try {
            c message send -chat $::mgx::ROMEO -body "one"
            ::mgx::pump
        } finally { trace remove execution [d store] enter ::mgx::refuseOne }
        # The Olm session on the disk is the one in memory.
        set same 1
        foreach {k v} [[d store] module_prefix [d account_id] matrix] {
            if {[string match olm/* $k] && [encoding convertfrom utf-8 $v] ne [d matrix Get $k]} { set same 0 }
        }
        list $::mgx::refused $same
    } -result {1 1}

test guard-a-session-replaced-while-its-key-is-shared-is-shared-itself \
    {the room's session is replaced by another when the key of the first has gone to one of two devices: the line goes once, under one that both have} \
    {*}$::mgx::common -body {
        ::mgx::both
        c message send -chat $::mgx::ROMEO -body "zero"
        ::mgx::pump
        ::mgx::sliced {
            ::mgx::halfShared "one"
            set room [c matrix RoomOf $::mgx::ROMEO]
            c matrix Put megolm_out/$room [dict replace [c matrix Get megolm_out/$room] members_changed 1]
            c matrix Outbound $room
            ::mgx::pump
        }
        list [llength [::mgx::wrote c event $::mgx::NS]] [lindex [::mgx::bodies d $::mgx::JULIET] end] [lindex [::mgx::bodies e $::mgx::ROMEO] end]
    } -result {1 one one}

test guard-a-line-of-an-unverified-device-of-a-user-verified-by-a-device-is-marked \
    {romeo reads juliet's two devices: none verified, neither line is marked; one of them verified by itself, no master key: the other's is; this device's own key is never marked} \
    {*}$::mgx::common -body {
        ::mgx::both
        d matrix state -jid $::mgx::JULIET
        ::mgx::pump
        set marks { lmap cl {c e} { d matrix senderUntrusted $::mgx::JULIET [dict get [$cl matrix own_keys] ed25519] } }
        set out [list [eval $marks]]
        ::mgx::trusts d c verified
        lappend out [eval $marks] [dict getdef [d matrix Get user/[::mgx::mxid c]] verified 0]
        ::mgx::trusts c e verified
        lappend out [c matrix senderUntrusted $::mgx::JULIET [dict get [c matrix own_keys] ed25519]]
    } -result {{0 0} {0 1} 0 0}

test guard-a-line-under-a-forward-of-an-unknown-device-is-marked-until-the-device-is-known \
    {our verified device forwards a key whose device we never saw: its fingerprint counts as not trusted, for a module started anew too; once a device of romeo's with that key is listed, as that device; a key nobody ever named is not marked} \
    {*}$::mgx::common -body {
        ::mgx::up
        set room !r:x.lit
        set fps {}
        foreach n {1 2} { lappend fps [string repeat [lindex {x A B} $n] 43] }
        lassign $fps ed other
        set out [list [c matrix senderUntrusted $::mgx::ROMEO $ed]]
        set g [::tacky::olm group new]
        set in [::tacky::olm inbound new [::tacky::olm group session_key $g]]
        c matrix OnForwardedKey [::mgx::mxid e] [::mgx::dev e] \
            [dict create curve25519 X ed25519 Y trust verified verified_by sas] \
            [::mgx::M forwarded_room_key $room [::tacky::olm group id $g] [::tacky::olm inbound export $in 0] [string repeat C 43] $ed]
        lappend out [c matrix senderUntrusted $::mgx::ROMEO $ed]
        set again [::tacky_matrix c.matrix2 -client c]
        lappend out [$again senderUntrusted $::mgx::ROMEO $ed]
        $again destroy
        lappend out [c matrix senderUntrusted $::mgx::ROMEO $other]
        c matrix Put device/@romeo:x/NEWDEV [dict create curve25519 [string repeat C 43] ed25519 $ed trust unverified]
        lappend out [c matrix senderUntrusted $::mgx::ROMEO $ed]
    } -result {0 1 1 0 0}

# Romeo's lines BODIES, sent to a room he has left before juliet's second
# device came: their stanzas in ::mgx::Log.
proc ::mgx::archived {bodies} {
    up
    room $::mgx::ROOM [dict create $::mgx::JULIET owner $::mgx::ROMEO member]
    foreach cl {c d} { join $cl $::mgx::ROOM }
    foreach cl {c d} { $cl matrix set_encrypted -jid $::mgx::ROOM; pump }
    foreach b $bodies { d message send -chat $::mgx::ROOM?join -body $b; pump }
    d muc leave -jid $::mgx::ROOM
    pump
    set ::mgx::Log [dict get $::mgx::Rooms $::mgx::ROOM log]
    join e $::mgx::ROOM
}
# The stanza S to e as the room's archive has it: from NICK, with what its
# sender wrote of his JID ("" for nothing).
proc ::mgx::fromArchive {s nick jid} {
    set kids [lmap k [dict get $s children] {
        if {[dict get $k tag] in {stanza-id occupant-id}} continue
        set k
    }]
    lappend kids [j stanza-id -ns urn:xmpp:sid:0 -id srv[incr ::mgx::StanzaSeq] -by $::mgx::ROOM] \
        [j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-$nick]
    if {$jid ne ""} { lappend kids [j x -ns http://jabber.org/protocol/muc#user { j item -jid $jid }] }
    e conn feed [dict replace $s children $kids attrs [dict merge [dict get $s attrs] \
        [dict create from $::mgx::ROOM/$nick to [full e]]]]
    pump
}
# What e shows of the room: nick, words, sender_fp with romeo's key as `key`, untrusted.
proc ::mgx::said {} {
    set ed [dict get [d matrix own_keys] ed25519]
    lmap r [rows e $::mgx::ROOM?join] {
        list [jid resource [dict get $r from_jid]] [dict get $r body] [string map [list $ed key] [dict getdef $r sender_fp ""]] \
            [e message SenderUntrusted [dict get $r from_jid] [dict get $r sender_fp]]
    }
}

test guard-the-author-of-a-gone-members-room-line-is-the-sessions-owner-not-the-word-of-the-message \
    {romeo writes in the room and leaves; juliet's second device reads the archive after, where only the <item jid> says who wrote, as he sent it (Openfire takes it out of nothing): his own word is held to the owner of the key that came over Olm, read and not marked; a line that names juliet instead, or nobody, is not read} \
    {*}$::mgx::common -body {
        ::mgx::archived {one two three}
        foreach s $::mgx::Log jid [list $::mgx::ROMEO $::mgx::JULIET ""] { ::mgx::fromArchive $s romeo-d $jid }
        ::mgx::said
    } -result {{romeo-d one key 0}}

test guard-a-gone-members-line-copied-under-another-nick-is-not-a-line-of-that-nick \
    {romeo's genuine event again in the archive, as somebody else who has left since sent it, still naming romeo: both are marked, whichever is read first; a line that came twice under its own nick is not, nor is one of somebody the room shows} \
    {*}$::mgx::common -body {
        ::mgx::archived {one two three}
        lassign $::mgx::Log one two three
        ::mgx::fromArchive $one romeo-d $::mgx::ROMEO
        ::mgx::fromArchive $one mallory $::mgx::ROMEO
        ::mgx::fromArchive $two mallory $::mgx::ROMEO
        ::mgx::fromArchive $two romeo-d $::mgx::ROMEO
        ::mgx::fromArchive $three romeo-d $::mgx::ROMEO
        ::mgx::fromArchive $three romeo-d $::mgx::ROMEO
        set out [lrange [::mgx::said] 0 4]
        ::mgx::join d $::mgx::ROOM
        ::mgx::fromArchive $three mallory $::mgx::ROMEO
        lappend out {*}[lrange [::mgx::said] 4 end]
    } -result {{romeo-d one claimed:key 1} {mallory one claimed:key 1} {mallory two claimed:key 1} {romeo-d two claimed:key 1} {romeo-d three key 0} {romeo-d three key 0} {mallory three claimed:key 1}}

test guard-a-forward-that-names-a-device-we-know-replaces-one-that-names-none \
    {our verified device forwards romeo's key with an Ed25519 key that is not his device's, then as it is: the second stands, and the first coming again changes nothing} \
    {*}$::mgx::common -body {
        ::mgx::both
        c matrix state -jid $::mgx::ROMEO
        ::mgx::pump
        set room !r:x.lit
        set g [::tacky::olm group new]
        set in [::tacky::olm inbound new [::tacky::olm group session_key $g]]
        set d [c matrix Get device/[::mgx::mxid d]/[::mgx::dev d]]
        set mine [dict replace [c matrix Get device/[::mgx::mxid e]/[::mgx::dev e]] trust verified verified_by sas]
        set out {}
        foreach ed [list [string repeat B 43] [dict get $d ed25519] [string repeat B 43]] {
            c matrix OnForwardedKey [::mgx::mxid e] [::mgx::dev e] $mine [::mgx::M forwarded_room_key $room \
                [::tacky::olm group id $g] [::tacky::olm inbound export $in 0] [dict get $d curve25519] $ed]
            lappend out [dict get [::mgx::sessionRow c $g $room] mxid]
        }
        set out
    } -result {{} @romeo:montague.lit @romeo:montague.lit}

test guard-a-to-device-message-leaves-the-inbox-with-what-it-brought \
    {after the commit that files a room key nothing is left in the inbox on the disk: a death there has no message to open again, and no new session is made for it} \
    {*}$::mgx::common -body {
        ::mgx::both
        set ::mgx::left {}
        proc ::mgx::filed {cmd code res op} {
            if {[lindex $cmd 1] ne "commit" || ![string match *megolm_in/* $cmd]} return
            lappend ::mgx::left [llength [lsearch -all -glob [dict keys [[d store] module_prefix [d account_id] matrix]] inbox/*]]
        }
        trace add execution [d store] leave ::mgx::filed
        try {
            c message send -chat $::mgx::ROMEO -body "one"
            ::mgx::pump
        } finally { trace remove execution [d store] leave ::mgx::filed }
        list [lindex $::mgx::left 0] [::mgx::bodies d $::mgx::JULIET]
    } -result {0 one}

test guard-a-kept-change-of-a-line-that-is-gone-is-not-sent \
    {a correction and a reaction made with no stream, and a retraction; the chat is cleared and the process ends: the next one sends the retraction alone, and keeps nothing} \
    {*}$::mgx::common -body {
        ::mgx::both
        foreach b {one two} { c message send -chat $::mgx::ROMEO -body $b; ::mgx::pump }
        d message send -chat $::mgx::JULIET -body "romeo's"
        ::mgx::pump
        lassign [lmap r [::mgx::rows c $::mgx::ROMEO] { row_id_of c $::mgx::ROMEO [dict get $r timestamp] }] one two his
        ::mgx::offline c
        c message edit -chat $::mgx::ROMEO -id $one -body "changed"
        c message react -chat $::mgx::ROMEO -id $his -emoji 👍
        c message retract -chat $::mgx::ROMEO -id $two
        c message clear_history -chat $::mgx::ROMEO
        set out [c matrix KeyCount job]
        foreach v {SendQ SendBusy} { set [lindex [c.matrix.sendqueue info vars $v] 0] [dict create] }
        foreach v {Ns Sub St} { set [lindex [c.matrix.rows info vars $v] 0] [dict create] }
        c matrix Load
        ::mgx::up c
        ::mgx::settle
        lappend out [lmap r [::mgx::rows d $::mgx::JULIET] { list [dict get $r body] [dict get $r retracted] }] \
            [::mgx::reactionsOn d $::mgx::JULIET] [c matrix KeyCount job]
    } -result {3 {{one 0} {{} 1} {romeo's 0}} {{} {} {}} 0}

test guard-the-lines-of-a-forward-that-named-nobodys-device-read-as-the-devices \
    {our verified device forwards the session of romeo's lines with an Ed25519 key nobody has: they open and are marked; it forwards the session again from a later message on, as it is: they are his device's, not marked, and the session still starts where the first forward did} \
    {*}$::mgx::common -body {
        ::mgx::both
        d message send -chat $::mgx::JULIET -body "zero"
        ::mgx::pump
        set k [lindex [c matrix Keys megolm_in/*] 0]
        regexp {^megolm_in/([^/]+)/(.+)$} $k -> room sid
        set rec [c matrix Get $k]
        set h [::tacky::olm inbound from_bytes [binary decode base64 [dict get $rec pickle]]]
        set mine [dict replace [c matrix Get device/[::mgx::mxid e]/[::mgx::dev e]] trust verified verified_by sas]
        # Two lines that come with the session not here.
        [c store] commit [list [c matrix DelOp $k]]
        foreach b {one two} { d message send -chat $::mgx::JULIET -body $b; ::mgx::pump }
        set out [list [lrange [::mgx::bodies c $::mgx::ROMEO] 1 end]]
        foreach {ed at} [list [string repeat B 43] 1 [dict get $rec ed25519] 2] {
            c matrix OnForwardedKey [::mgx::mxid e] [::mgx::dev e] $mine [::mgx::M forwarded_room_key $room $sid \
                [::tacky::olm inbound export $h $at] [dict get $rec sender_key] $ed]
            ::mgx::pump
            lappend out [lmap r [::mgx::rows c $::mgx::ROMEO] {
                list [dict get $r body] [c matrix senderUntrusted $::mgx::ROMEO [dict get $r sender_fp]]
            }]
        }
        lappend out [dict get [c matrix Get $k] first_index]
    } -result {{{Waiting for the key to this message.} {Waiting for the key to this message.}} {{zero 0} {one 1} {two 1}} {{zero 0} {one 0} {two 0}} 1}

proc ::mgx::ownBound {} {
    ::mgx::up {c e}
    c matrix devices -mxid [::mgx::mxid c]
    c matrix BindingsOf [::mgx::mxid c]
    ::mgx::pump
}

test guard-the-members-are-told-of-a-read-that-changed-something \
    {juliet reads romeo's keys: told once; read again as they are, nothing is told and no device's row written; its name, its signature or its binding held otherwise here, and a device here that the node has not: told each time, and after the last nothing again} \
    {*}$::mgx::common -body {
        ::mgx::both
        set mx [::mgx::mxid d]
        c matrix QueryNative $mx list
        ::mgx::pump
        set ::mgx::DevPuts 0
        proc ::mgx::countPuts {cmd op} {
            if {[lindex $cmd 1] eq "commit" && [string match "*device/@romeo*" $cmd]} { incr ::mgx::DevPuts }
        }
        set read { set ::_emitted {}; c matrix QueryNative $mx list; ::mgx::pump; llength [::mgx::events matrix <Members>] }
        trace add execution [c store] enter ::mgx::countPuts
        try { set out [list [eval $read] $::mgx::DevPuts] } finally { trace remove execution [c store] enter ::mgx::countPuts }
        set own $::mgx::ROMEO
        set was [dict get $::mgx::Pep $own $::mgx::NS]
        set k device/$mx/[::mgx::dev d]
        # As if the row here said otherwise than the node.
        foreach {f v} {name Old signed_by_ssk 0} {
            c matrix Put $k [dict replace [c matrix Get $k] $f $v]
            lappend out [expr {[eval $read] > 0}]
        }
        c matrix Put devx/$mx/[::mgx::dev d] [dict create fallback "" omemo {device 1}]
        lappend out [expr {[eval $read] > 0}]
        c matrix Put device/$mx/OTHER [c matrix Get $k]
        lappend out [expr {[eval $read] > 0}] [eval $read]
    } -result {0 0 1 1 1 1 0}

test guard-the-members-are-told-when-a-binding-is-vouched-for-late \
    {the OMEMO key of juliet's other device is not here as its binding is judged: asked for; it came and the binding holds: told; it did not come: nothing told} \
    {*}$::mgx::common -body {
        ::mgx::ownBound
        set mx [::mgx::mxid e]
        c matrix Put room/!r:x [dict create jid $::mgx::ROMEO native 1 direct 1 encrypted 1 algorithm "" members [dict create $mx join]]
        set ::mgx::Asked {}
        mock_rename ::tacky_omemo MegolmIdentityOf MegolmIdentityOf.real
        mock_proc ::tacky_omemo MegolmIdentityOf {args} { return "" }
        mock_rename ::tacky_omemo VoiceVouch VoiceVouch.real
        mock_proc ::tacky_omemo VoiceVouch {jid od data sig {cmd ""}} { if {$cmd ne ""} { lappend ::mgx::Asked $cmd } }
        set out {}
        try {
            c matrix BindingOf $mx [::mgx::dev e]
            set ::_emitted {}
            {*}[lindex $::mgx::Asked 0]
            lappend out [llength [::mgx::events matrix <Members>]]
        } finally {
            foreach m {MegolmIdentityOf VoiceVouch} { mock_rename ::tacky_omemo $m {}; mock_rename ::tacky_omemo $m.real $m }
        }
        {*}[lindex $::mgx::Asked 0]
        lappend out [expr {[llength [::mgx::events matrix <Members>]] > 0}]
    } -result {0 1}

test guard-our-next-line-lists-a-members-devices-once \
    {a line to a chat of two whose key is shared already: each member's devices are listed once} \
    {*}$::mgx::common -body {
        ::mgx::both
        c message send -chat $::mgx::ROMEO -body "one"
        ::mgx::pump
        c matrix state -jid $::mgx::ROMEO
        set ::mgx::Listed {}
        mock_rename ::tacky_matrix_users DevicesOf DevicesOf.real
        mock_proc ::tacky_matrix_users DevicesOf {mxid} {
            if {$self eq "::c.matrix.users"} { lappend ::mgx::Listed $mxid }
            $self DevicesOf.real $mxid
        }
        try {
            c message send -chat $::mgx::ROMEO -body "two"
            ::mgx::pump
        } finally { mock_rename ::tacky_matrix_users DevicesOf {}; mock_rename ::tacky_matrix_users DevicesOf.real DevicesOf }
        list [lsort $::mgx::Listed] [llength [::mgx::wrote c event $::mgx::NS]]
    } -result {{@juliet:capulet.lit @romeo:montague.lit} 2}

test guard-a-chat-between-xmpp-accounts-needs-no-bridge \
    {nobody is enrolled as the bridge, in none of the clients, then one that throws: lines, a correction and a retraction go between them as before} \
    {*}$::mgx::common -body {
        foreach cl {c e d} { $cl matrix bridge leave }
        ::mgx::both
        set out {}
        foreach turn {none throws} {
            if {$turn eq "throws"} { foreach cl {c e d} { $cl matrix bridge enrol {error broken} } }
            set ts [c message send -chat $::mgx::ROMEO -body "$turn"]
            ::mgx::pump
            c message edit -chat $::mgx::ROMEO -id [row_id_of c $::mgx::ROMEO $ts] -body "$turn, corrected"
            ::mgx::pump
            d message send -chat $::mgx::JULIET -body "back"
            ::mgx::pump
            lappend out [lindex [::mgx::bodies d $::mgx::JULIET] end-1] [lindex [::mgx::bodies e $::mgx::ROMEO] end] \
                [lsort -unique [lmap r [::mgx::rows c $::mgx::ROMEO] { dict get $r encryption }]]
        }
        set out
    } -result {{none, corrected} back matrix {throws, corrected} back matrix}

test guard-between-accounts-nobody-takes-another-s-line-back-and-nothing-is-asked \
    {romeo's retraction naming juliet's line comes to her other device: the line stands, and the room's facts are not asked for to tell; of his own line it is taken} \
    {*}$::mgx::common -body {
        ::mgx::both
        c message send -chat $::mgx::ROMEO -body "juliet's"
        ::mgx::pump
        d message send -chat $::mgx::JULIET -body "romeo's"
        ::mgx::pump
        set ::mgx::Infos 0
        mock_rename ::tacky_matrix_chatrooms RoomInfo RoomInfo.real
        mock_proc ::tacky_matrix_chatrooms RoomInfo {chat cmd} {
            if {$self eq "::e.matrix.chatrooms"} { incr ::mgx::Infos }
            $self RoomInfo.real $chat $cmd
        }
        try {
            foreach r [::mgx::rows e $::mgx::ROMEO] {
                foreach k {origin_id server_id own_id} { if {[string index [dict get $r $k] 0] eq "\$"} { set ev([dict get $r body]) [dict get $r $k] } }
                if {![info exists ev([dict get $r body])]} { set ev([dict get $r body]) [e matrix EventOf $::mgx::ROMEO $r] }
            }
            foreach b {juliet's romeo's} {
                d matrix NativeRedact $::mgx::JULIET $ev($b)
                ::mgx::pump
            }
        } finally { mock_rename ::tacky_matrix_chatrooms RoomInfo {}; mock_rename ::tacky_matrix_chatrooms RoomInfo.real RoomInfo }
        list [lmap r [::mgx::rows e $::mgx::ROMEO] { dict get $r retracted }] $::mgx::Infos
    } -cleanup [concat {unset -nocomplain ev;} [dict getdef $::mgx::common -cleanup {}]] -result {{0 1} 0}

test guard-what-waits-is-asked-for-at-once-by-a-new-version-and-of-a-device-newly-verified \
    {two lines of romeo's wait on e and were asked for just now, eight times. A start of the same version asks for nothing; one of another asks for both, the newer line's first, and the start after it for nothing. Then a device verified as the process died, its word not told: the next start asks for both} \
    {*}$::mgx::common -body {
        ::mgx::both
        ::mgx::trusts e c
        ::mgx::pump
        ::mgx::holding {
            foreach b {one two} {
                d message send -chat $::mgx::JULIET -body $b
                ::mgx::pump
                foreach k [d matrix Keys megolm_out/*] { d matrix Put $k [dict replace [d matrix Get $k] members_changed 1] }
            }
        }
        set waits { lsort [e matrix Keys pending/*] }
        set order {}
        foreach r [::mgx::rows e $::mgx::ROMEO] { lappend order [dict get $r timestamp] }
        # Both asked for a second ago for the last time.
        set tired {{} {
            foreach k [e matrix Keys pending/*] {
                e matrix Put $k [dict replace [e matrix Get $k] requested_at [expr {[clock milliseconds] - 1000}] tries 8]
            }
            set [lindex [e.matrix.keysin info vars KeyReqs] 0] {}
        }}
        set start {{} {
            e conn fire_disconnect gone
            set ::mgx::Wire {}
            e conn fire_ready 0
            ::mgx::pump
            lmap k [e matrix Keys pending/*] { dict get [e matrix Get $k] tries }
        }}
        set out [list [llength [eval $waits]]]
        apply $tired
        lappend out [lsort [apply $start]]
        set keep [info exists ::tacky::version]
        if {$keep} { set was $::tacky::version }
        mock_rename ::tacky_matrix_keysin Ask Ask.real
        mock_proc ::tacky_matrix_keysin Ask {room sid} {
            if {$self eq "::e.matrix.keysin"} { lappend ::mgx::AskedFor [$self WaitsSince pending/$room/$sid] }
            $self Ask.real $room $sid
        }
        set ::mgx::AskedFor {}
        try {
            set ::tacky::version 99.1
            lappend out [lsort [apply $start]] [expr {$::mgx::AskedFor eq [lreverse $order]}]
            apply $tired
            lappend out [lsort [apply $start]]
            e matrix SetA asked_as [list 99.1 {}]
            lappend out [lsort [apply $start]] [lsort [apply $start]]
        } finally {
            if {$keep} { set ::tacky::version $was } else { unset ::tacky::version }
            mock_rename ::tacky_matrix_keysin Ask {}
            mock_rename ::tacky_matrix_keysin Ask.real Ask
        }
        set out
    } -result {2 {8 8} {1 1} 1 {8 8} {1 1} {1 1}}

test guard-what-a-backup-names-vouches-for-nobody \
    {a session out of the key backup that claims both keys of romeo's device names no user and no device; the same forwarded by a verified device of ours names him} \
    {*}$::mgx::common -body {
        ::mgx::both
        c matrix state -jid $::mgx::ROMEO
        ::mgx::pump
        set room !r:x.lit
        set g [::tacky::olm group new]
        set in [::tacky::olm inbound new [::tacky::olm group session_key $g]]
        set d [c matrix Get device/[::mgx::mxid d]/[::mgx::dev d]]
        set k [::mgx::M forwarded_room_key $room [::tacky::olm group id $g] [::tacky::olm inbound export $in 0] \
            [dict get $d curve25519] [dict get $d ed25519]]
        set out {}
        foreach backup {1 0} {
            c matrix OnRoomKey [::mgx::mxid e] [::mgx::dev e] $d $k 1 $backup
            set r [::mgx::sessionRow c $g $room]
            lappend out [dict get $r backup] [dict get $r mxid] [expr {[dict get $r device] eq [::mgx::dev d]}]
        }
        set out
    } -result {1 {} 0 0 @romeo:montague.lit 1}

test guard-a-withheld-is-of-the-key-the-line-waits-for \
    {romeo's line waits: his word that a key was withheld changes nothing when it names another of his sender keys, and is taken when it names the line's} \
    {*}$::mgx::common -body {
        ::mgx::both
        ::mgx::holding { d message send -chat $::mgx::JULIET -body one; ::mgx::pump }
        set k [lindex [c matrix Keys pending/*] 0]
        regexp {^pending/([^/]+)/(.+)$} $k -> room sid
        set out {}
        foreach sk [list [string repeat A 43] [dict get [c matrix Get $k] sender_key]] {
            c matrix OnWithheld [::mgx::mxid d] [::mgx::M withheld $room $sid $sk m.blacklisted]
            ::mgx::pump
            lappend out [string match *withheld* [lindex [::mgx::bodies c $::mgx::ROMEO] end]]
        }
        set out
    } -result {0 1}

test guard-a-session-whose-device-has-no-row-any-more-ends \
    {our session went to two devices; the row of one is no longer here, which nothing announced: the next line is under a new session} \
    {*}$::mgx::common -body {
        ::mgx::both
        set out {}
        foreach gone {0 0 1} {
            if {$gone} { c matrix Del device/[::mgx::mxid e]/[::mgx::dev e] }
            c message send -chat $::mgx::ROMEO -body x
            ::mgx::pump
            lappend out [dict get [c matrix Get [lindex [c matrix Keys megolm_out/*] 0]] sid]
        }
        lassign $out a b c
        list [expr {$a eq $b}] [expr {$b eq $c}]
    } -result {1 0}

test guard-a-line-stands-in-its-own-chat-alone \
    {romeo's event as a line of another chat than its room's is refused, and a room's private message with an event between accounts in it is not opened; in its chat, from himself, it stands, but not when it names no sender} \
    {*}$::mgx::common -body {
        ::mgx::both
        ::mgx::room $::mgx::ROOM [dict create $::mgx::JULIET owner $::mgx::ROMEO member]
        foreach cl {c d} { ::mgx::join $cl $::mgx::ROOM }
        ::mgx::holding { d message send -chat $::mgx::JULIET -body one; ::mgx::pump } 1
        ::mgx::letGo
        set s [::mgx::withAttrs [lindex $::mgx::HeldEv 0] from [::mgx::full d]]
        set k [lindex [c matrix Keys megolm_in/*] 0]
        foreach key [c matrix Keys megolm_in/*] {
            if {[dict get [c matrix Get $key] mxid] eq [::mgx::mxid d]} { set k $key }
        }
        regexp {^megolm_in/([^/]+)/} $k -> room
        set f [dict create id {$x} sender [::mgx::mxid d] room $room native 1]
        set out {}
        foreach chat [list tybalt@capulet.lit $::mgx::ROMEO] {
            lappend out [lindex [c matrix Refusal $s $f $chat $room [c matrix Get $k] 0] 2]
        }
        lappend out [lindex [c matrix Refusal $s [dict replace $f sender ""] $::mgx::ROMEO $room [c matrix Get $k] 0] 2]
        lappend out [c matrix NativeEvent [::mgx::withAttrs $s from $::mgx::ROOM/romeo-d]] [c matrix NativeEvent $s]
    } -result {other_chat {} no_sender 0 1}

test guard-sealed-lines-alone-make-a-chat-encrypted \
    {a chat whose room row is gone is known encrypted by the lines the store holds, in the process that read them and in the next; one with lines in the clear alone is not} \
    {*}$::mgx::common -body {
        ::mgx::both
        d message send -chat $::mgx::JULIET -body one
        ::mgx::pump
        foreach k [c matrix Keys room/*] { c matrix Del $k }
        set out {}
        foreach new {0 1} {
            if {$new} { foreach v {LinesKnown JidRoom} { set [lindex [c matrix info vars $v] 0] [dict create] } }
            lappend out [c matrix ChatWasEncrypted $::mgx::ROMEO] [c matrix ChatWasEncrypted tybalt@capulet.lit]
        }
        set out
    } -result {1 0 1 0}

test guard-a-late-key-judges-each-waiting-line-by-itself \
    {two lines of one event id wait for its key: when it comes each is judged by itself, in either order} \
    {*}$::mgx::common -body {
        ::mgx::up
        ::mgx::room $::mgx::ROOM [dict create $::mgx::JULIET owner $::mgx::ROMEO member]
        foreach cl {c d e} { ::mgx::join $cl $::mgx::ROOM }
        foreach cl {c d e} { $cl matrix set_encrypted -jid $::mgx::ROOM; ::mgx::pump }
        ::mgx::holding { foreach b {one two} { d message send -chat $::mgx::ROOM?join -body $b; ::mgx::pump } } 1
        foreach {n nick} {0 juliet-c 0 romeo-d 1 romeo-d 1 juliet-c} {
            e conn feed [::mgx::withAttrs [lindex $::mgx::HeldEv $n] from $::mgx::ROOM/$nick to [::mgx::full e]]
            ::mgx::pump
        }
        set out [lmap r [::mgx::rows e $::mgx::ROOM?join] { dict get $r unreadable }]
        ::mgx::letGo
        foreach r [::mgx::rows e $::mgx::ROOM?join] {
            lappend out [jid resource [dict get $r from_jid]] [expr {[dict get $r unreadable] eq "" ? [dict get $r body] : [string match "*another sender*" [dict get $r body]]}]
        }
        set out
    } -result {matrix_key matrix_key matrix_key matrix_key juliet-c 1 romeo-d one romeo-d two juliet-c 1}

test guard-lines-of-one-id-are-looked-at-once-a-pass \
    {four lines of one event id wait on, each judged; the pass over the lines no pending record names (Refile) judges each once more, not once for every other} \
    {*}$::mgx::common -body {
        ::mgx::up
        ::mgx::room $::mgx::ROOM [dict create $::mgx::JULIET owner $::mgx::ROMEO member]
        foreach cl {c d e} { ::mgx::join $cl $::mgx::ROOM }
        foreach cl {c d e} { $cl matrix set_encrypted -jid $::mgx::ROOM; ::mgx::pump }
        ::mgx::holding { d message send -chat $::mgx::ROOM?join -body one; ::mgx::pump } 1
        foreach nick {n1 n2 n3 n4} {
            e conn feed [::mgx::withAttrs [lindex $::mgx::HeldEv 0] from $::mgx::ROOM/$nick to [::mgx::full e]]
            ::mgx::pump
        }
        set ::mgx::Judged 0
        set count {apply {args { incr ::mgx::Judged }}}
        mock_trace add ::tacky_matrix_eventsin OpenRow enter $count
        try {
            ::mgx::letGo
            set out $::mgx::Judged
            e.matrix.keysin Refile
            after 200 {set ::mgx::_w 1}
            vwait ::mgx::_w
            lappend out [expr {$::mgx::Judged - $out}]
        } finally { mock_trace remove ::tacky_matrix_eventsin OpenRow enter $count }
        lappend out [llength [lmap r [::mgx::rows e $::mgx::ROOM?join] { if {[dict get $r unreadable] eq ""} continue; set r }]]
    } -result {4 4 4}

cleanupTests
