# tacky_matrix (tacky/xmpp/encryption/olm/matrix.tcl): the findings of the Matrix
# audit of 2026-11-02 (AUDIT-B, the device side), one test or more each, on
# the fixture of matrix_fixture.tcl (juliet's devices c and e, the fake
# gateway mx.example, the scripted Matrix user @bob:matrix.org).
# protocols: olm
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::matrixfixture
package require tacky::olm
package require tacky::xmpp::matrix

set ::mxg::common [::mxg::makeEnv]

# Cross-signing keys of the gateway's making for USER (bob by default): a
# master and a self-signing key, with every device of USER on the gateway
# signed by the self-signing one; the seeds.
proc ::mxg::xsignFor {{user ""}} {
    if {$user eq ""} { set user $::mxg::BOB }
    set xs [::mxg::M xsign_new]
    set pub [::mxg::M xsign_public $xs $user]
    dict set ::mxg::Xsign $user [dict create master [dict get $pub master] self [dict get $pub self]]
    dict for {dev t} [dict getdef $::mxg::Devices $user {}] {
        dict set ::mxg::Devices $user $dev [::mxg::M sign_device_keys $xs $user $t]
    }
    return $xs
}

proc ::mxg::masterOf {xs} { dict get [::mxg::M xsign_keys $xs] master }

# CL asks the gateway for USERS' keys and waits for the answer.
proc ::mxg::query {cl users} {
    set ::mxg::queried ""
    $cl matrix Query $users [list set ::mxg::queried]
    ::mxg::pump
    return $::mxg::queried
}

proc ::mxg::trustOf {cl mxid dev} {
    foreach d [$cl matrix devices -mxid $mxid] {
        if {[dict get $d device_id] eq $dev} { return [dict get $d trust] }
    }
    return none
}

# A new device of USER on the gateway (its own Olm account and one-time
# keys), signed by XS when given.
proc ::mxg::newDevice {user dev {xs ""}} {
    set acc [::tacky::olm account new]
    ::tacky::olm account generate_one_time_keys $acc 3
    set dk [::mxg::M device_keys $acc $user $dev]
    if {$xs ne ""} { set dk [::mxg::M sign_device_keys $xs $user $dk] }
    dict set ::mxg::Devices $user $dev $dk
    set otks [::mxg::M one_time_keys_json $acc $user $dev]
    foreach k [::mxg::M jkeys $otks] { dict lappend ::mxg::Otks "$user $dev" [list $k [::mxg::M jget $otks $k]] }
    return $acc
}

# ---- B1, B9: master keys and non-answers ------------------------------------

test matrix-audit-b1-a-master-key-missing-then-another-does-not-pass-for-the-verified-one \
    {bob verified (his master key ours to trust); an answer with no master key keeps the one held and the verification; a new master key afterwards clears it with <KeyChanged> -device "", and a device signed under it is not verified (B1)} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set xs1 [::mxg::xsignFor]
        c message send -chat $::mxg::BOBJID -body "hi"
        ::mxg::pump
        set m1 [::mxg::masterOf $xs1]
        c matrix Put xsign_verified/$::mxg::BOB [dict create master $m1 signed "" ts [clock microseconds]]
        ::mxg::query c [list $::mxg::BOB]
        set out [list [dict get [c matrix Get user/$::mxg::BOB] verified] [::mxg::trustOf c $::mxg::BOB BOBPHONEAA]]
        # The gateway drops the master key from one answer.
        dict unset ::mxg::Xsign $::mxg::BOB
        ::mxg::query c [list $::mxg::BOB]
        set u [c matrix Get user/$::mxg::BOB]
        lappend out [dict get $u verified] [expr {[dict get $u master] eq $m1}] [::mxg::trustOf c $::mxg::BOB BOBPHONEAA]
        # ... then serves a master key of its own making and a device under it.
        set ::_emitted {}
        set xs2 [::mxg::xsignFor]
        ::mxg::newDevice $::mxg::BOB BOBEVILXXX $xs2
        ::mxg::query c [list $::mxg::BOB]
        set u [c matrix Get user/$::mxg::BOB]
        lappend out [dict get $u verified] [expr {[dict get $u master] eq [::mxg::masterOf $xs2]}] \
            [::mxg::trustOf c $::mxg::BOB BOBEVILXXX] [::mxg::trustOf c $::mxg::BOB BOBPHONEAA] \
            [lmap e [::mxg::events matrix <KeyChanged>] { list [dict get $e -mxid] [dict get $e -device] }]
    } -result [list 1 verified 1 1 verified 0 1 unverified unverified [list [list @bob:matrix.org {}]]]

test matrix-audit-b1-a-self-signing-key-counts-by-the-master-keys-signature \
    {bob verified; an answer with his own master key beside a self-signing key it did not sign, and a device under that one: he stays verified, the device is not; with his own self-signing key again a device under it is (B1)} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set xs1 [::mxg::xsignFor]
        set real [dict get $::mxg::Xsign $::mxg::BOB]
        c message send -chat $::mxg::BOBJID -body "hi"
        ::mxg::pump
        c matrix Put xsign_verified/$::mxg::BOB [dict create master [::mxg::masterOf $xs1] signed "" ts [clock microseconds]]
        ::mxg::query c [list $::mxg::BOB]
        set xs2 [::mxg::xsignFor]
        dict set ::mxg::Xsign $::mxg::BOB master [dict get $real master]
        ::mxg::newDevice $::mxg::BOB BOBOTHERXX $xs2
        ::mxg::query c [list $::mxg::BOB]
        set out [list [dict get [c matrix Get user/$::mxg::BOB] verified] [::mxg::trustOf c $::mxg::BOB BOBOTHERXX]]
        dict set ::mxg::Xsign $::mxg::BOB $real
        ::mxg::newDevice $::mxg::BOB BOBTABLETX $xs1
        ::mxg::query c [list $::mxg::BOB]
        lappend out [::mxg::trustOf c $::mxg::BOB BOBOTHERXX] [::mxg::trustOf c $::mxg::BOB BOBTABLETX]
    } -result {1 unverified unverified verified}

test matrix-audit-b1-a-blocked-device-of-a-verified-user-stays-blocked \
    {bob's phone, signed by his self-signing key, blocked by the user, then bob verified and his keys read again: the phone stays blocked, his other device signed as it is is verified (B1)} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set xs [::mxg::xsignFor]
        c message send -chat $::mxg::BOBJID -body "hi"
        ::mxg::pump
        c matrix trust -mxid $::mxg::BOB -device BOBPHONEAA -trust blocked
        c matrix Put xsign_verified/$::mxg::BOB [dict create master [::mxg::masterOf $xs] signed "" ts [clock microseconds]]
        ::mxg::newDevice $::mxg::BOB BOBTABLETX $xs
        ::mxg::query c [list $::mxg::BOB]
        list [dict get [c matrix Get user/$::mxg::BOB] verified] [dict get [c matrix Get device/$::mxg::BOB/BOBPHONEAA] signed_by_ssk] \
            [::mxg::trustOf c $::mxg::BOB BOBPHONEAA] [::mxg::trustOf c $::mxg::BOB BOBTABLETX]
    } -result {1 1 blocked verified}

test matrix-audit-b1-own-user-a-gateway-master-key-gives-no-verified-own-device \
    {our own user: an answer with no master key, then one with a master key of the gateway's making and a device X signed under it: X is not verified, and X's m.room_key_request is answered m.room_key.withheld m.unauthorised, never with the key (B1)} \
    {*}$::mxg::common -body {
        ::mxg::up c
        c message send -chat $::mxg::BOBJID -body "a secret"
        ::mxg::pump
        set msg [lindex [lsearch -inline -index 0 -all $::mxg::Events message] end]
        set sid [::mxg::M jval [lindex $msg 5] session_id]
        set room [lindex [dict keys $::mxg::Rooms] 0]
        set out [list [dict get [c matrix Get user/$::mxg::ME] verified]]
        dict unset ::mxg::Xsign $::mxg::ME
        ::mxg::query c [list $::mxg::ME]
        set xs2 [::mxg::xsignFor $::mxg::ME]
        ::mxg::newDevice $::mxg::ME GATEWAYDEVAAAAAA $xs2
        ::mxg::query c [list $::mxg::ME]
        lappend out [dict get [c matrix Get user/$::mxg::ME] verified] [::mxg::trustOf c $::mxg::ME GATEWAYDEVAAAAAA]
        set ::mxg::Events {}
        ::mxg::toDevice [::mxg::devOf c] m.room_key_request $::mxg::ME [::mxg::M room_key_request request R1 GATEWAYDEVAAAAAA \
            $room $sid [dict get [c matrix own_keys] curve25519]]
        ::mxg::pump
        lappend out [lmap x $::mxg::Events {
            if {[lindex $x 0] ne "todevice" || [lindex $x 2] ne "GATEWAYDEVAAAAAA"} continue
            list [lindex $x 3] [::mxg::M jval [lindex $x 4] code]
        }]
    } -result {1 0 unverified {{m.room_key.withheld m.unauthorised}}}

test matrix-audit-b9-an-answer-the-gateway-could-not-refresh-keeps-the-devices-and-their-trust \
    {bob's phone verified by the user; the gateway cannot read his node (an error, megolm-0 §10): the rows, their trust and the master key stay, and the next send asks again; a user the device holds nothing of gets no row from an error; an answer with the phone's key changed then blocks it with <KeyChanged> (B9)} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set xs [::mxg::xsignFor]
        c message send -chat $::mxg::BOBJID -body "hi"
        ::mxg::pump
        c matrix trust -mxid $::mxg::BOB -device BOBPHONEAA -trust verified
        lappend ::mxg::Stale $::mxg::BOB
        ::mxg::query c [list $::mxg::BOB]
        set u [c matrix Get user/$::mxg::BOB]
        set out [list [llength [c matrix devices -mxid $::mxg::BOB]] [::mxg::trustOf c $::mxg::BOB BOBPHONEAA] \
            [expr {[dict get $u master] eq [::mxg::masterOf $xs]}]]
        # A user the device holds nothing of takes a stale answer, to be asked again.
        lappend ::mxg::Stale @carol:matrix.org
        ::mxg::query c [list @carol:matrix.org]
        lappend out [c matrix Has user/@carol:matrix.org]
        set ::mxg::Stale {}
        set ::_emitted {}
        set acc [::tacky::olm account new]
        dict set ::mxg::Devices $::mxg::BOB BOBPHONEAA [::mxg::M device_keys $acc $::mxg::BOB BOBPHONEAA]
        ::mxg::query c [list $::mxg::BOB]
        lappend out [::mxg::trustOf c $::mxg::BOB BOBPHONEAA] \
            [lmap e [::mxg::events matrix <KeyChanged>] { dict get $e -device }]
    } -result {2 verified 1 0 blocked BOBPHONEAA}

# ---- B2, B4, B13, B25: decryption in place, session bindings ------------------

# Another Matrix user, USER with one device DEV (an Olm account of its own,
# its keys on the gateway); the account.
proc ::mxg::stranger {user dev} {
    set acc [::mxg::newDevice $user $dev]
    set ::mxg::Strangers($user) [list $dev $acc]
    return $acc
}

# Olm from the stranger USER to our device ODEV: TYPE CONTENT.
proc ::mxg::olmFrom {user odev type content} {
    lassign $::mxg::Strangers($user) dev acc
    lassign [dict get [::mxg::peer::ours] $odev] curve ed
    if {![info exists ::mxg::StrangerSess($user,$curve)]} {
        lassign [::mxg::claimOne $::mxg::ME $odev] kid ko
        set ::mxg::StrangerSess($user,$curve) [::tacky::olm session outbound $acc $curve [::mxg::M jval $ko key]]
    }
    set h $::mxg::StrangerSess($user,$curve)
    set me [::tacky::olm account identity $acc]
    set plain [::mxg::M olm_wrap $user [dict get $me ed25519] $::mxg::ME $ed $type $content]
    set enc [::tacky::olm session encrypt $h [encoding convertto utf-8 $plain]]
    ::mxg::toDevice $odev m.room.encrypted $user \
        [::mxg::M olm_event [dict get $me curve25519] $curve [dict get $enc type] [dict get $enc body]]
}

proc ::mxg::replace {evid text} {
    list {m.new_content} [::mxg::M jobj msgtype [::mxg::M jstr m.text] body [::mxg::M jstr $text]] \
        {m.relates_to} [::mxg::M jobj rel_type [::mxg::M jstr m.replace] event_id [::mxg::M jstr $evid]]
}

test matrix-audit-b2-an-edit-opened-in-place-is-checked-against-its-target \
    {bob's m.replace of OUR message and of his own, both before their key: when the key comes, our message keeps its words (his "edit" shows as his own message, as on the live path) and his own message takes his correction, its placeholder put away (B2, B13)} \
    {*}$::mxg::common -body {
        unset -nocomplain ::mxg::Strangers ::mxg::StrangerSess
        ::mxg::up c
        set room [::mxg::dm]
        c message send -chat $::mxg::BOBJID -body "mine"
        ::mxg::pump
        set ours [lindex [lsearch -inline -index 0 -all $::mxg::Events message] end 4]
        set his [::mxg::peer::say BOBPHONEAA $room "typo"]
        ::mxg::pump
        ::mxg::peer::rotate BOBPHONEAA $room
        ::mxg::peer::outbound BOBPHONEAA $room 0
        ::mxg::peer::say BOBPHONEAA $room "* hacked" [::mxg::replace $ours "hacked"] 0
        ::mxg::peer::say BOBPHONEAA $room "* typo fixed" [::mxg::replace $his "typo fixed"] 0
        ::mxg::pump
        set out [list [llength [::mxg::shown c $::mxg::BOBJID]]]
        ::mxg::peer::outbound BOBPHONEAA $room 1
        ::mxg::pump
        set rows [::mxg::shown c $::mxg::BOBJID]
        lappend out [::mxg::shownBodies c $::mxg::BOBJID] [lmap r $rows { dict get $r unreadable }] \
            [llength [::mxg::rows c $::mxg::BOBJID]] \
            [lmap r [c message revisions -chat $::mxg::BOBJID -id [row_id_of c $::mxg::BOBJID [dict get [lindex $rows 0] timestamp]]] { dict get $r body }]
    } -result {4 {mine {typo fixed} hacked} {{} {} {}} 4 {}}

test matrix-audit-b4-a-room-key-from-another-device-does-not-rebind-the-session \
    {mallory re-sends bob's room key over her own Olm channel: bob's next event still opens as his (his phone's key on the row); mallory's copy first and bob's later: the placeholder waits, then opens as bob's (B4)} \
    {*}$::mxg::common -body {
        unset -nocomplain ::mxg::Strangers ::mxg::StrangerSess
        ::mxg::up c
        set room [::mxg::dm]
        set mallory @mallory:evil.example
        ::mxg::stranger $mallory MALLORYDEV
        set ed [dict get [::mxg::peer::id BOBPHONEAA] ed25519]
        set g [::mxg::peer::outbound BOBPHONEAA $room]
        ::mxg::peer::say BOBPHONEAA $room "one"
        ::mxg::pump
        set key0 [dict get $::mxg::peer::Out "BOBPHONEAA $room" key0]
        ::mxg::olmFrom $mallory [::mxg::devOf c] m.room_key [::mxg::M room_key $room [::tacky::olm group id $g] $key0]
        ::mxg::pump
        ::mxg::peer::say BOBPHONEAA $room "two"
        ::mxg::pump
        set rows [::mxg::shown c $::mxg::BOBJID]
        set out [list [::mxg::shownBodies c $::mxg::BOBJID] [expr {[dict get [lindex $rows end] sender_fp] eq $ed}]]
        # Mallory first.
        ::mxg::peer::rotate BOBPHONEAA $room
        set g2 [::mxg::peer::outbound BOBPHONEAA $room 0]
        set ev [::mxg::peer::say BOBPHONEAA $room "three" {} 0]
        ::mxg::pump
        ::mxg::olmFrom $mallory [::mxg::devOf c] m.room_key [::mxg::M room_key $room [::tacky::olm group id $g2] \
            [dict get $::mxg::peer::Out "BOBPHONEAA $room" key0]]
        ::mxg::pump
        set row [c message messagestore rowByTarget $::mxg::BOBJID $ev]
        lappend out [dict get $row unreadable] [dict get $row body]
        ::mxg::peer::outbound BOBPHONEAA $room 1
        ::mxg::pump
        set row [c message messagestore rowByTarget $::mxg::BOBJID $ev]
        lappend out [dict get $row unreadable] [dict get $row body] [expr {[dict get $row sender_fp] eq $ed}]
    } -result {{one two} 1 matrix_key {A message claimed another sender than its key's.} {} three 1}

test matrix-audit-b13-a-reaction-and-a-call-event-before-their-key \
    {bob's reaction and an m.call.hangup, both before their key: when it comes the reaction is on the message (no row of its own shown) and the call event's placeholder is put away (B13)} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set room [::mxg::dm]
        set ev [::mxg::peer::say BOBPHONEAA $room "react to me"]
        ::mxg::pump
        set ts [dict get [lindex [::mxg::rows c $::mxg::BOBJID] end] timestamp]
        ::mxg::peer::rotate BOBPHONEAA $room
        set g [::mxg::peer::outbound BOBPHONEAA $room 0]
        ::mxg::peer::sayContent BOBPHONEAA $room m.reaction [::mxg::M jobj m.relates_to [::mxg::M jobj \
            rel_type [::mxg::M jstr m.annotation] event_id [::mxg::M jstr $ev] key [::mxg::M jstr 👍]]] $g
        ::mxg::peer::sayContent BOBPHONEAA $room m.call.hangup [::mxg::M jobj call_id [::mxg::M jstr c1] \
            party_id [::mxg::M jstr p1] version [::mxg::M jstr 1] reason [::mxg::M jstr user_hangup]] $g
        ::mxg::pump
        set out [list [llength [::mxg::shown c $::mxg::BOBJID]]]
        ::mxg::peer::outbound BOBPHONEAA $room 1
        ::mxg::pump
        lappend out [::mxg::shownBodies c $::mxg::BOBJID] \
            [dict keys [c message messagestore reactionsForMessage $::mxg::BOBJID $ts]] \
            [lmap r [::mxg::rows c $::mxg::BOBJID] { dict get $r unreadable }]
    } -result {3 {{react to me}} 👍 {{} {} {}}}

test matrix-audit-b25-an-index-opened-in-place-is-not-taken-again-under-another-id \
    {a placeholder decrypted in place records its Megolm index: the same ciphertext again under another event id is a replay and dropped (B25)} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set room [::mxg::dm]
        ::mxg::peer::outbound BOBPHONEAA $room 0
        ::mxg::peer::say BOBPHONEAA $room "only once" {} 0
        ::mxg::pump
        set json [xsearch $::mxg::LastStanza event -get body]
        ::mxg::peer::outbound BOBPHONEAA $room 1
        ::mxg::pump
        ::mxg::fromBob $room m.room.encrypted [::mxg::M jparse $json]
        ::mxg::pump
        list [::mxg::shownBodies c $::mxg::BOBJID] [llength [::mxg::rows c $::mxg::BOBJID]]
    } -result {{{only once}} 1}

# ---- B3, B8: who may send an <event/>, what is a gateway ---------------------

proc ::mxg::eventFrom {cl from type content attrs {mtype chat}} {
    $cl conn feed [j message -type $mtype -from $from -to juliet@capulet.lit -id s[incr ::mxg::EvSeq] {
        j body -body "Encrypted message (Matrix)"
        j event -ns $::mxg::NS -type $type {*}$attrs -body [::mxg::M jtext $content]
    }]
}

test matrix-audit-b3-an-event-from-a-stranger-or-a-plain-room-is-not-opened \
    {an m.room.member leave of bob in the DM's room from mallory@evil.example, the same from an occupant of a plain MUC (decryptRoom), and bob's Megolm event copied by mallory with no sender: the DM's members stay, nothing is opened, the copy is mallory's plain message with no Matrix key on it, and evil.example is never asked its disco#info (B3, B8)} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set room [::mxg::dm]
        set ev [::mxg::peer::say BOBPHONEAA $room "hi"]
        ::mxg::pump
        c message send -chat $::mxg::BOBJID -body "hello"
        ::mxg::pump
        set members [dict get [c matrix Get room/$room] members]
        set leave [::mxg::M jobj membership [::mxg::M jstr leave] state_key [::mxg::M jstr $::mxg::BOB]]
        ::mxg::eventFrom c mallory@evil.example m.room.member $leave [list -room $room -sender @mallory:evil.example]
        set muc [j message -type groupchat -from room@conference.capulet.lit/mallory -to [::mxg::full c] {
            j event -ns $::mxg::NS -type m.room.member -room $room -sender @mallory:evil.example \
                -body [::mxg::M jtext $leave]
        }]
        set opened [expr {[c matrix decryptRoom room@conference.capulet.lit $muc] eq $muc}]
        set json [::mxg::M jparse [xsearch $::mxg::LastStanza event -get body]]
        ::mxg::eventFrom c mallory@evil.example m.room.encrypted $json [list -id $ev -room $room -sender ""]
        ::mxg::pump
        set mrow [lindex [::mxg::rows c mallory@evil.example] end]
        list [expr {[dict get [c matrix Get room/$room] members] eq $members}] $opened \
            [dict getdef $mrow encryption ""] [dict getdef $mrow sender_fp ""] [c matrix IsMatrix mallory@evil.example] \
            [llength [lsearch -all -index 1 $::mxg::Others evil.example]] [llength [::mxg::rows c $::mxg::BOBJID]]
    } -result {1 1 {} {} 0 0 2}

test matrix-audit-b8-the-gateway-is-our-servers-and-a-room-info-cannot-move-a-room \
    {an <event/> from evil.example that lands before the device's first registration names no gateway of ours: that domain is not asked about and the account's gateway is the server's; a <room-info/> from another chat naming the DM's room id is refused, the room staying bob's (B8)} \
    {*}$::mxg::common -body {
        ::mxg::eventFrom c x@evil.example m.room.message [::mxg::M jobj msgtype [::mxg::M jstr m.text] body [::mxg::M jstr x]] \
            [list -id {$x1} -room !evil:evil.example -sender @x:evil.example]
        ::mxg::up c
        set room [::mxg::dm]
        c message send -chat $::mxg::BOBJID -body "hello"
        ::mxg::pump
        set ri [j room-info -ns $::mxg::NS -id $room -version 9 -direct 1 -encryption m.megolm.v1.aes-sha2 {
            j member -id @mallory:matrix.org -membership join
        }]
        set taken [c matrixgateway TakeRoomInfo carol%matrix.org@mx.example $ri]
        list [c matrix A gw] [llength [lsearch -all -index 1 $::mxg::Others evil.example]] \
            $taken [dict get [c matrix Get room/$room] jid] [lsort [dict keys [dict get [c matrix Get room/$room] members]]]
    } -result {mx.example 0 {} bob%matrix.org@mx.example {@bob:matrix.org @juliet:capulet.lit}}

# The Fable review of r13, H3: the gateway is the one the account's server
# lists; a roster transport is one only when the server lists none.
namespace eval ::mxg::h3 {}
# evil.example, a roster transport of c's (subscription both), answers
# its disco#info as a Matrix gateway; every other iq to it is recorded and
# refused. The fixture's procs are renamed within ::mxg, where their own
# calls resolve.
proc ::mxg::h3::evilTransport {} {
    [c store] commit [list [::tacky::core::storage::op_roster_put [c account_id] evil.example \
        -subscription both -name Evil]]
    set ::mxg::h3::Evil {}
    rename ::mxg::iq ::mxg::h3RealIq
    proc ::mxg::iq {cl s} {
        set to [xsearch $s -get @to]
        if {$to ne "evil.example" || [xsearch $s -get @type] ni {get set}} {
            tailcall ::mxg::h3RealIq $cl $s
        }
        set q [lindex [dict get $s children] 0]
        if {[dict getdef $q ns ""] eq "http://jabber.org/protocol/disco#info"} {
            ::mxg::answer $cl $s result [j query -ns http://jabber.org/protocol/disco#info {
                j identity -category gateway -type matrix
                j feature -var $::mxg::NS
            }]
            return
        }
        lappend ::mxg::h3::Evil [dict get $q tag]
        ::mxg::refuse $cl $s service-unavailable
    }
}
proc ::mxg::h3::restore {} {
    rename ::mxg::iq {}
    rename ::mxg::h3RealIq ::mxg::iq
    if {[info commands ::mxg::h3RealServer] ne ""} {
        rename ::mxg::server {}
        rename ::mxg::h3RealServer ::mxg::server
    }
}

test matrix-audit-h3-a-roster-transport-never-comes-before-the-servers-gateway \
    {a roster transport (subscription both) whose disco#info says gateway/matrix answers before the server's walk: the account's gateway is the one the server lists, never the transport, which is sent nothing but its disco#info} \
    {*}$::mxg::common -body {
        ::mxg::h3::evilTransport
        try {
            ::mxg::up c
            list [c matrix A gw] $::mxg::h3::Evil [c matrixgateway HasGateway]
        } finally { ::mxg::h3::restore }
    } -result {mx.example {} 1}

test matrix-audit-h3-a-roster-transport-is-the-gateway-only-when-the-server-lists-none \
    {the server lists no Matrix gateway: once its walk has answered, the roster's transport that is one (mx.example) is the account's gateway} \
    {*}$::mxg::common -body {
        rename ::mxg::server ::mxg::h3RealServer
        proc ::mxg::server {cl s} {
            set q [lindex [dict get $s children] 0]
            if {[dict getdef $q ns ""] eq "http://jabber.org/protocol/disco#items" && [xsearch $s -get @to] in {"" capulet.lit}} {
                ::mxg::answer $cl $s result [j query -ns http://jabber.org/protocol/disco#items { j item -jid upload.capulet.lit }]
                return
            }
            tailcall ::mxg::h3RealServer $cl $s
        }
        rename ::mxg::iq ::mxg::h3RealIq
        proc ::mxg::iq {cl s} { tailcall ::mxg::h3RealIq $cl $s }
        try {
            ::mxg::up c
            c matrix A gw
        } finally { ::mxg::h3::restore }
    } -result mx.example

test matrix-audit-h3-the-accounts-gateway-is-pinned \
    {mx.example the account's gateway, its server later lists another Matrix gateway: the account stays with mx.example (nothing sent to the other)} \
    {*}$::mxg::common -body {
        ::mxg::up c
        c matrixgateway OnServices -services [list [dict create jid mx2.example identities [list [dict create category gateway type matrix]] \
            features [list $::mxg::NS]]]
        ::mxg::pump
        list [c matrix A gw] [c matrixgateway OwnGateway] [llength [lsearch -all -index 1 $::mxg::Others mx2.example]]
    } -result {mx.example mx.example 0}

# ---- B5: a room's members while it is active -----------------------------------

test matrix-audit-b5-a-leave-in-an-active-room-rotates-and-the-departed-get-no-key \
    {an encrypted room with bob: a send shares the key with his devices; bob leaves (the gateway's members change, MUC unavailable for him) and the next send a moment later asks the room again, goes under a new session and gives bob's devices no key; a send with no presence in between asks nothing (B5)} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set rjid !act%matrix.org@mx.example
        set room [::mxg::newRoom $rjid 0 1 [dict create $::mxg::ME join $::mxg::BOB join]]
        c emit muc <Joined> -jid $rjid -nick juliet
        ::mxg::pump
        c message send -chat $rjid?join -body "one"
        ::mxg::pump
        set asked [llength [::mxg::sent c room-info]]
        c message send -chat $rjid?join -body "two"
        ::mxg::pump
        set out [list [expr {[llength [::mxg::sent c room-info]] - $asked}]]
        set keysBefore [llength [lmap x $::mxg::Events { if {[lindex $x 0] ne "todevice" || [lindex $x 1] ne $::mxg::BOB} continue; set x }]]
        dict set ::mxg::Rooms $room members [dict create $::mxg::ME join $::mxg::BOB leave]
        c emit muc <Unavailable> -jid $rjid -nick bob:matrix.org -reason "" -codes {} -occupant {}
        c message send -chat $rjid?join -body "three"
        ::mxg::pump
        set sids [lmap x $::mxg::Events { if {[lindex $x 0] ne "message"} continue; ::mxg::M jval [lindex $x 5] session_id }]
        set keysAfter [llength [lmap x $::mxg::Events { if {[lindex $x 0] ne "todevice" || [lindex $x 1] ne $::mxg::BOB} continue; set x }]]
        lappend out [expr {[llength [::mxg::sent c room-info]] - $asked}] [llength [lsort -unique [lrange $sids 0 1]]] \
            [expr {[lindex $sids 2] ne [lindex $sids 1]}] [expr {$keysAfter - $keysBefore}] \
            [lmap g [::mxg::peer::read BOBPHONEAA] { ::mxg::M jval [lindex $g 1] body }]
    } -result {0 1 1 1 0 {one two}}

test matrix-audit-mgdv-members-follow-a-join-and-a-leave-with-no-send \
    {an encrypted room with bob: carol joins (the gateway's members change, MUC presence for her) and the device's member list names her at once, a <Members> event said so, with no send of ours; bob leaves and the list drops him the same way (MG-DV: the list followed only at our next send)} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set carol @carol:matrix.org
        set rjid !mem%matrix.org@mx.example
        set room [::mxg::newRoom $rjid 0 1 [dict create $::mxg::ME join $::mxg::BOB join]]
        c emit muc <Joined> -jid $rjid -nick juliet
        ::mxg::pump
        set names {}
        lappend names [lsort [lmap m [c matrix members -jid $rjid] { dict get $m mxid }]]
        set n [llength [::mxg::events matrix <Members>]]
        set sent [llength [lmap x $::mxg::Events { if {[lindex $x 0] ne "message"} continue; set x }]]
        dict set ::mxg::Rooms $room members [dict create $::mxg::ME join $::mxg::BOB join $carol join]
        c emit muc <Presence> -jid $rjid -nick carol:matrix.org -occupant {}
        ::mxg::pump
        lappend names [lsort [lmap m [c matrix members -jid $rjid] { dict get $m mxid }]]
        set told [expr {[llength [::mxg::events matrix <Members>]] > $n}]
        dict set ::mxg::Rooms $room members [dict create $::mxg::ME join $::mxg::BOB leave $carol join]
        c emit muc <Unavailable> -jid $rjid -nick bob:matrix.org -reason "" -codes {} -occupant {}
        ::mxg::pump
        lappend names [lsort [lmap m [c matrix members -jid $rjid] { dict get $m mxid }]]
        list [string map [list $::mxg::ME ME $::mxg::BOB BOB $carol CAROL] $names] $told \
            [expr {[llength [lmap x $::mxg::Events { if {[lindex $x 0] ne "message"} continue; set x }]] - $sent}]
    } -result {{{BOB ME} {BOB CAROL ME} {CAROL ME}} 1 0}

# ---- B6: the room key to many devices ------------------------------------------

test matrix-audit-b6-a-room-key-for-eighty-devices-goes-in-several-iqs \
    {bob with 80 devices: the room key goes in several <to-device/> iqs each under the gateway's 64 KiB, and every one of his devices gets it and reads the message (B6)} \
    {*}$::mxg::common -body {
        ::mxg::up c
        for {set i 0} {$i < 78} {incr i} {
            set dev [format BOBMANY%03d $i]
            set ::mxg::peer::Acc($dev) [::mxg::newDevice $::mxg::BOB $dev]
        }
        c message send -chat $::mxg::BOBJID -body "to all of you"
        ::mxg::pump 400
        set keyed [lsort -unique [lmap g $::mxg::peer::Got { if {[lindex $g 1] ne "m.room_key"} continue; lindex $g 0 }]]
        set big [lmap n $::mxg::ToDeviceSizes { if {$n <= 65536} continue; set n }]
        list [expr {[llength [::mxg::sent c to-device]] > 1}] $big [llength $keyed] \
            [dict get [lindex [::mxg::rows c $::mxg::BOBJID] end] server_status]
    } -result {1 {} 80 {}}

test matrix-audit-b6-devices-whose-key-the-gateway-refused-get-it-at-the-next-send \
    {the <to-device/> message of a send's room key comes back as an error: no device of bob's stays marked as having it, and the next send gives it to them, who read that one (B6)} \
    {*}$::mxg::common -body {
        ::mxg::up c
        dict set ::mxg::Refuse to-device {not-acceptable too-large}
        c message send -chat $::mxg::BOBJID -body "first"
        ::mxg::pump
        set out [list [llength [lmap g $::mxg::peer::Got { if {[lindex $g 1] ne "m.room_key"} continue; set g }]]]
        dict unset ::mxg::Refuse to-device
        c message send -chat $::mxg::BOBJID -body "second"
        ::mxg::pump
        lappend out [llength [lmap g $::mxg::peer::Got { if {[lindex $g 1] ne "m.room_key"} continue; set g }]] \
            [lmap g [::mxg::peer::read BOBPHONEAA] { ::mxg::M jval [lindex $g 1] body }]
    } -result {0 2 second}

# ---- B7: who the cross-signing seeds are sealed to ------------------------------

test matrix-audit-b7-the-seeds-are-sealed-to-compared-own-devices-only \
    {the cross-signing seeds live in the sync store's secret tier, whose items are signed by and sealed to the own devices whose codes were compared alone, so blind trust never makes a device the server adds a reader of them; the verified users are in the verified tier (signer verified, sealed to every usable own device); neither is in the open tier (B7; the tiers' rules are test_sync_tiers.tcl's)} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set where {}
        foreach t {open verified secret} {
            lappend where $t [dict keys [[c sync tier $t] own_list matrix-]]
        }
        list $where [dict get $::tacky_sync::TIERS secret recipients] [dict get $::tacky_sync::TIERS secret signer]
    } -result {{open {} verified {} secret matrix-secrets} compared compared}

# ---- B10: who may withhold ------------------------------------------------------

test matrix-audit-b10-a-withheld-is-taken-from-the-sessions-sender-only-and-in-its-own-words \
    {a placeholder of bob's session: an m.room_key.withheld from eve leaves it as it is; bob's with a code of his own and a free reason says the generic words, not his text; his m.blacklisted says its own (B10)} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set room [::mxg::dm]
        set g [::mxg::peer::outbound BOBPHONEAA $room 0]
        set ev [::mxg::peer::say BOBPHONEAA $room "held" {} 0]
        ::mxg::pump
        set sk [dict get [::mxg::peer::id BOBPHONEAA] curve25519]
        set sid [::tacky::olm group id $g]
        ::mxg::toDevice [::mxg::devOf c] m.room_key.withheld @eve:matrix.org \
            [::mxg::M withheld $room $sid $sk m.blacklisted "Alice blocked you. Write to me at eve@example.org"]
        ::mxg::pump
        set out [list [dict get [c message messagestore rowByTarget $::mxg::BOBJID $ev] body]]
        ::mxg::toDevice [::mxg::devOf c] m.room_key.withheld $::mxg::BOB \
            [::mxg::M withheld $room $sid $sk x.custom "Write to me at bob@example.org"]
        ::mxg::pump
        lappend out [dict get [c message messagestore rowByTarget $::mxg::BOBJID $ev] body]
        ::mxg::toDevice [::mxg::devOf c] m.room_key.withheld $::mxg::BOB [::mxg::M withheld $room $sid $sk m.blacklisted]
        ::mxg::pump
        lappend out [dict get [c message messagestore rowByTarget $::mxg::BOBJID $ev] body]
    } -result {{Waiting for the key to this message.} {The key to this message was withheld: the sender's device did not share it.} {The key to this message was withheld: the sender's device has blocked this device.}}

# ---- B11, B19: Olm messages that open nowhere --------------------------------------

proc ::mxg::olmKeys {cl} { llength [$cl matrix Keys olm/*] }

test matrix-audit-b11-a-replayed-or-bad-olm-message-keeps-the-sessions-and-unwedges-once \
    {bob's pre-key message delivered twice: the session it made stays (the replay opens nowhere and makes one new session, announced with m.dummy); ten messages of garbage from his phone after it make no more (one claim, one m.dummy in all) and delete nothing (B11)} \
    {*}$::mxg::common -body {
        ::mxg::up c
        ::mxg::peer::olm BOBPHONEAA [::mxg::devOf c] m.dummy [::mxg::M jobj]
        ::mxg::pump
        set first [c matrix Keys olm/*]
        set claims [llength [::mxg::sent c claim]]
        ::mxg::toDevice {*}$::mxg::LastToDevice
        ::mxg::pump
        set ours [dict get [c matrix own_keys] curve25519]
        set bob [dict get [::mxg::peer::id BOBPHONEAA] curve25519]
        for {set i 0} {$i < 10} {incr i} {
            ::mxg::toDevice [::mxg::devOf c] m.room.encrypted $::mxg::BOB \
                [::mxg::M olm_event $bob $ours 1 [binary encode base64 [string repeat "garbage$i" 20]]]
            ::mxg::pump
        }
        set dummies [lmap g $::mxg::peer::Got { if {[lindex $g 0] ne "BOBPHONEAA" || [lindex $g 1] ne "m.dummy"} continue; set g }]
        list [llength $first] [expr {[lindex $first 0] in [c matrix Keys olm/*]}] \
            [expr {[llength [::mxg::sent c claim]] - $claims}] [llength $dummies] [::mxg::olmKeys c]
    } -result {1 1 1 1 2}

test matrix-audit-b19-at-most-five-olm-sessions-are-kept-with-a-device \
    {eight pre-key messages from as many fresh sessions of bob's phone: five sessions kept with it, the newest (B19)} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set curve [dict get [::mxg::peer::ours] [::mxg::devOf c]]
        for {set i 0} {$i < 8} {incr i} {
            dict unset ::mxg::peer::Sess "BOBPHONEAA [lindex $curve 0]"
            ::mxg::peer::olm BOBPHONEAA [::mxg::devOf c] m.dummy [::mxg::M jobj]
            ::mxg::pump
        }
        llength [c matrix Keys olm/[dict get [::mxg::peer::id BOBPHONEAA] curve25519]/*]
    } -result 5

# ---- B12: what a SAS verifies -----------------------------------------------------

# Bob's side of a to-device verification, his engine fed what c sends and
# its answers sent back, until both rest.
proc ::mxg::sasBob {} {
    set moved 1
    while {$moved} {
        set moved 0
        ::mxg::pump
        set keep {}
        foreach g $::mxg::peer::Got {
            lassign $g dev type content
            if {![string match m.key.verification.* $type]} { lappend keep $g; continue }
            set moved 1
            set txn [::mxg::M jval $content transaction_id]
            if {$type eq "m.key.verification.request"} {
                set ::mxg::B [::mxg::M sas new responder to_device $txn \
                    [dict create user $::mxg::BOB device $dev] \
                    [dict create user $::mxg::ME device [::mxg::M jval $content from_device]] [clock milliseconds]]
                set r [::mxg::M sas ready $::mxg::B]
            } else {
                set r [::mxg::M sas receive $::mxg::B $type $content [clock milliseconds]]
            }
            set ::mxg::B [dict get $r state]
            foreach o [dict get $r out] {
                lassign $o t c
                ::mxg::toDevice [::mxg::devOf c] $t $::mxg::BOB $c
            }
        }
        set ::mxg::peer::Got $keep
    }
}

proc ::mxg::bobKeys {} {
    dict create ed25519:BOBPHONEAA [dict get [::mxg::peer::id BOBPHONEAA] ed25519]
}
proc ::mxg::cKeys {} {
    set dev [::mxg::devOf c]
    dict create ed25519:$dev [dict get [c matrix own_keys] ed25519]
}


test matrix-audit-b12-a-key-changed-during-a-verification-stays-blocked \
    {a to-device SAS with bob's phone up to our MAC; his phone's key changes in his node (its event: blocked, <KeyChanged>); his MAC and done then come: the device stays blocked, the new key never verified (B12)} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set s [c matrix verify_user -mxid $::mxg::BOB -device BOBPHONEAA]
        set txn [dict get $s txn]
        ::mxg::sasBob
        c matrix sas_match -txn $txn
        set r [::mxg::M sas mac $::mxg::B [::mxg::bobKeys] [::mxg::cKeys]]
        set ::mxg::B [dict get $r state]
        set acc [::tacky::olm account new]
        dict set ::mxg::Devices $::mxg::BOB BOBPHONEAA [::mxg::M device_keys $acc $::mxg::BOB BOBPHONEAA]
        ::mxg::devicesChanged
        ::mxg::pump
        set out [list [::mxg::trustOf c $::mxg::BOB BOBPHONEAA]]
        foreach o [dict get $r out] { ::mxg::toDevice [::mxg::devOf c] [lindex $o 0] $::mxg::BOB [lindex $o 1] }
        ::mxg::sasBob
        lappend out [dict get [::mxg::last matrix <Sas>] -stage] [::mxg::trustOf c $::mxg::BOB BOBPHONEAA]
    } -result {blocked done blocked}

# ---- B14: an Olm message whose sender's keys are asked first ---------------------------

test matrix-audit-b14-an-olm-message-waiting-for-its-senders-keys-survives-a-restart \
    {bob's room key from a device c has not asked about: the gateway does not answer the read of his node and the module is torn down; the item is still in the inbox, and a new module over the store works it once the query is answered: the key is there (B14)} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set room [::mxg::dm]
        lappend ::mxg::Silent pubsub
        set g [::mxg::peer::outbound BOBPHONEAA $room]
        ::mxg::pump
        set sid [::tacky::olm group id $g]
        set waiting [llength [c matrix Keys inbox/*]]
        c matrixgateway destroy
        c matrix destroy
        set ::mxg::Silent {}
        tacky_matrix c.matrix2 -client c
        tacky_matrixgateway c.gateway2 -client c -matrix c.matrix2
        c.matrix2 Work
        ::mxg::pump
        list $waiting [llength [c.matrix2 Keys inbox/*]] [c.matrix2 Has megolm_in/$room/$sid]
    } -cleanup [concat {catch {c.gateway2 destroy}; catch {c.matrix2 destroy};} [dict get $::mxg::common -cleanup]] \
    -result {1 0 1}

# ---- B17, B21: verification requests ------------------------------------------------

proc ::mxg::sasCount {cl} { dict size [set [lindex [$cl.matrix.verification info vars Sas] 0]] }

test matrix-audit-b17-verification-requests-are-bounded-and-ended-ones-forgotten \
    {a hundred requests from a stranger sharing no room keep nothing; ten from bob keep three; another user's request under one of bob's txns does not replace it; an ended one goes after SAS_KEEP_MS (B17, B21)} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set dev [::mxg::devOf c]
        proc req {from txn} {
            ::mxg::toDevice [::mxg::devOf c] m.key.verification.request $from [::mxg::M jobj \
                from_device [::mxg::M jstr DEVX] methods [::mxg::M jarr [::mxg::M jstr m.sas.v1]] \
                timestamp [::mxg::M jint [clock milliseconds]] transaction_id [::mxg::M jstr $txn]]
        }
        for {set i 0} {$i < 100} {incr i} { req @spam:evil.example S$i }
        ::mxg::pump
        set out [list [::mxg::sasCount c]]
        for {set i 0} {$i < 10} {incr i} { req $::mxg::BOB B$i }
        ::mxg::pump
        lappend out [::mxg::sasCount c]
        set ::mxg::Rooms [dict create]
        set r2 [::mxg::newRoom carol%matrix.org@mx.example 1 0 [dict create $::mxg::ME join @carol:matrix.org join]]
        c matrix Put room/$r2 [dict create jid carol%matrix.org@mx.example direct 1 encrypted 0 members \
            [dict create $::mxg::ME join @carol:matrix.org join]]
        req @carol:matrix.org B0
        ::mxg::pump
        lappend out [::mxg::sasCount c] [dict get [lindex [lmap e [::mxg::events matrix <Sas>] { if {[dict get $e -txn] ne "B0"} continue; set e }] end] -mxid]
        c matrix sas_cancel -txn B0
        # The keep shortened under the requests' own timeout: one over its
        # time is let go at once (W2-14), the ended one after SAS_KEEP_MS.
        set keep $::tacky::xmpp::client::matrix::SAS_KEEP_MS
        set ::tacky::xmpp::client::matrix::SAS_KEEP_MS 60000
        try {
            c matrix Tick [expr {[clock milliseconds] + 2 * 60000}]
        } finally {
            set ::tacky::xmpp::client::matrix::SAS_KEEP_MS $keep
        }
        lappend out [::mxg::sasCount c]
    } -result {0 3 3 @bob:matrix.org 2}

test matrix-audit-b17-the-open-verifications-of-all-are-bounded-and-each-is-its-users \
    {with room for two, bob's third request is not taken though he may have three; a cancel from carol under the transaction of one of bob's ends nothing, bob's own ends it (B17, B21)} \
    {*}$::mxg::common -body {
        ::mxg::up c
        proc verif {what from txn args} {
            ::mxg::toDevice [::mxg::devOf c] m.key.verification.$what $from [::mxg::M jobj \
                transaction_id [::mxg::M jstr $txn] {*}$args]
            ::mxg::pump
        }
        c matrix Put room/!carol:matrix.org [dict create jid carol%matrix.org@mx.example direct 1 encrypted 0 members \
            [dict create $::mxg::ME join @carol:matrix.org join]]
        set max $::tacky::xmpp::client::matrix::SAS_OPEN_MAX
        set ::tacky::xmpp::client::matrix::SAS_OPEN_MAX 2
        try {
            foreach txn {B0 B1 B2} {
                verif request $::mxg::BOB $txn from_device [::mxg::M jstr DEVX] methods [::mxg::M jarr [::mxg::M jstr m.sas.v1]] \
                    timestamp [::mxg::M jint [clock milliseconds]]
            }
        } finally { set ::tacky::xmpp::client::matrix::SAS_OPEN_MAX $max }
        set out [list [::mxg::sasCount c]]
        foreach from [list @carol:matrix.org $::mxg::BOB] {
            verif cancel $from B0 code [::mxg::M jstr m.user] reason [::mxg::M jstr no]
            set key [c.matrix.verification SasFind $::mxg::BOB B0]
            set v [lindex [c.matrix.verification info vars Sas] 0]
            lappend out [dict get [set $v] $key s stage]
        }
        set out
    } -cleanup [concat {catch {rename verif {}};} [dict getdef $::mxg::common -cleanup {}]] -result {2 requested cancelled}

# ---- Low: B20, B24 ---------------------------------------------------------------

test matrix-audit-b20-random-session-ids-are-bounded \
    {a hundred Megolm events from bob under random session ids: at most 64 wait as sessions of his sender key, and at most 20 key requests go in the minute (B20)} \
    {*}$::mxg::common -body {
        ::mxg::up
        set room [::mxg::dm]
        c matrix trust -mxid $::mxg::ME -device [::mxg::devOf e] -trust verified -compared_key [::mxg::edOf [::mxg::devOf e]]
        set ::mxg::Events {}
        set me [::mxg::peer::id BOBPHONEAA]
        for {set i 0} {$i < 100} {incr i} {
            set sid [binary encode base64 -maxlen 0 [string range [string repeat "sid$i-" 10] 0 31]]
            set ev [::mxg::M megolm_event [dict get $me curve25519] BOBPHONEAA $sid \
                [binary encode base64 [string repeat x 40]]]
            ::mxg::fromBob $room m.room.encrypted $ev
        }
        ::mxg::pump
        set reqs [lmap x $::mxg::Events {
            if {[lindex $x 0] ne "todevice" || [lindex $x 3] ne "m.room_key_request" || [lindex $x 5] ne [::mxg::devOf c]} continue
            set x
        }]
        list [llength [c matrix Keys pending/$room/*]] [llength $reqs] [llength [::mxg::rows c $::mxg::BOBJID]]
    } -result {64 20 100}

# ---- AUDIT2 L4/B18: who may redact -------------------------------------------

# A DM with bob whose <room-info/> says levels: juliet and bob 100, carol (a
# third member) 0, redact 50.
proc ::mxg::leveledDm {} {
    set room [::mxg::dm]
    dict set ::mxg::Rooms $room powers [dict create $::mxg::ME 100 $::mxg::BOB 100 @carol:matrix.org 0]
    dict set ::mxg::Rooms $room redact 50
    dict set ::mxg::Rooms $room members [dict create $::mxg::ME join $::mxg::BOB join @carol:matrix.org join]
    return $room
}

proc ::mxg::roomInfoAsks {} {
    llength [lmap g $::mxg::Got { if {[dict get [lindex [dict get [lindex $g 1] children] 0] tag] ne "room-info"} continue; set g }]
}

test matrix-audit2-l4-a-redaction-under-the-redact-level-is-refused \
    {carol (level 0) redacts bob's message and juliet's: neither row is retracted, the room's levels asked once; bob (level 100) redacting juliet's message retracts it} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set room [::mxg::leveledDm]
        set ev [::mxg::peer::say BOBPHONEAA $room "keep this"]
        set ts [c message send -chat $::mxg::BOBJID -body "mine"]
        ::mxg::pump
        set mine [lindex [lsearch -inline -index 0 -all $::mxg::Events message] end 4]
        set asks [::mxg::roomInfoAsks]
        ::mxg::fromBob $room m.room.redaction [::mxg::M jobj] "" [list attrs [list -redacts $ev] sender @carol:matrix.org]
        ::mxg::fromBob $room m.room.redaction [::mxg::M jobj] "" [list attrs [list -redacts $mine] sender @carol:matrix.org]
        ::mxg::pump
        set out [list [lmap r [::mxg::rows c $::mxg::BOBJID] { dict get $r retracted }] \
            [expr {[::mxg::roomInfoAsks] - $asks <= 1}]]
        ::mxg::fromBob $room m.room.redaction [::mxg::M jobj] "" [list attrs [list -redacts $mine]]
        ::mxg::pump
        set row [c message messagestore rowAt $::mxg::BOBJID $ts]
        lappend out [dict get $row retracted] [expr {"mine" in [lmap r [c message revisions -chat $::mxg::BOBJID -id [row_id_of c $::mxg::BOBJID $ts]] { dict get $r body }]}]
    } -result {{0 0} 1 1 1}

test matrix-audit2-l4-a-stale-room-is-asked-before-a-redaction-is-judged \
    {a redaction by another than the row's sender with the room's levels unknown asks <room-info/> first and is judged by its answer (bob's level 100 then; an older gateway's answer without levels: refused)} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set room [::mxg::dm]
        set ts1 [c message send -chat $::mxg::BOBJID -body "one"]
        set ts2 [c message send -chat $::mxg::BOBJID -body "two"]
        ::mxg::pump
        set ids [lmap x [lsearch -inline -index 0 -all $::mxg::Events message] { lindex $x 4 }]
        # an older gateway: no levels in its answer
        set before [::mxg::roomInfoAsks]
        ::mxg::fromBob $room m.room.redaction [::mxg::M jobj] "" [list attrs [list -redacts [lindex $ids end-1]]]
        ::mxg::pump
        set out [list [expr {[::mxg::roomInfoAsks] > $before}] \
            [dict get [c message messagestore rowAt $::mxg::BOBJID $ts1] retracted]]
        # the gateway now says levels: the next one asks again and applies
        dict set ::mxg::Rooms $room powers [dict create $::mxg::ME 100 $::mxg::BOB 100]
        dict set ::mxg::Rooms $room redact 50
        set before [::mxg::roomInfoAsks]
        ::mxg::fromBob $room m.room.redaction [::mxg::M jobj] "" [list attrs [list -redacts [lindex $ids end]]]
        ::mxg::pump
        lappend out [expr {[::mxg::roomInfoAsks] > $before}] \
            [dict get [c message messagestore rowAt $::mxg::BOBJID $ts2] retracted]
    } -result {1 0 1 1}

test matrix-audit2-l4-a-reaction-is-taken-back-only-by-its-sender-or-the-level \
    {carol (level 0) redacting bob's reaction event leaves his reaction; bob's own redaction of it takes it back} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set room [::mxg::leveledDm]
        set ev [::mxg::peer::say BOBPHONEAA $room "react to me"]
        ::mxg::pump
        set ts [dict get [lindex [::mxg::rows c $::mxg::BOBJID] end] timestamp]
        set g [::mxg::peer::outbound BOBPHONEAA $room]
        ::mxg::peer::sayContent BOBPHONEAA $room m.reaction \
            [::mxg::M jobj m.relates_to [::mxg::M jobj rel_type [::mxg::M jstr m.annotation] \
                event_id [::mxg::M jstr $ev] key [::mxg::M jstr 👍]]] $g
        ::mxg::pump
        set rev "\$b$::mxg::EvSeq"
        set out [list [dict keys [c message messagestore reactionsForMessage $::mxg::BOBJID $ts]]]
        ::mxg::fromBob $room m.room.redaction [::mxg::M jobj] "" [list attrs [list -redacts $rev] sender @carol:matrix.org]
        ::mxg::pump
        lappend out [dict keys [c message messagestore reactionsForMessage $::mxg::BOBJID $ts]]
        ::mxg::fromBob $room m.room.redaction [::mxg::M jobj] "" [list attrs [list -redacts $rev]]
        ::mxg::pump
        lappend out [dict keys [c message messagestore reactionsForMessage $::mxg::BOBJID $ts]]
    } -result {👍 👍 {}}

cleanupTests

test matrix-megolm-a-gateway-chat-read-before-the-gateway-was-known-is-put-right \
    {a room row megolm-0 §5 made for a chat at the gateway's domain before the gateway was known (our own copies in the archive at a fresh start name no id and no room) goes when the gateway is known: the chat is the gateway's again, and a send to it is the gateway's Megolm, never plain (the rig's finding B1)} \
    {*}$::mxg::common -body {
        ::mxg::up c
        c matrix Put room/!made-before:mx.example [dict create jid $::mxg::BOBJID native 1 direct 1 \
            encrypted 0 algorithm "" members {}]
        c conn fire_disconnect gone
        c conn fire_ready 0
        ::mxg::pump
        set gone [expr {![c matrix Has room/!made-before:mx.example]}]
        c message send -chat $::mxg::BOBJID -body "to the gateway"
        ::mxg::pump
        list $gone [dict get [lindex [::mxg::rows c $::mxg::BOBJID] 0] encryption] \
            [lmap g [::mxg::peer::read BOBPHONEAA] { ::mxg::M jval [lindex $g 1] body }]
    } -result {1 matrix {{to the gateway}}}
