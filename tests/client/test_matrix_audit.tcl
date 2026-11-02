# tacky_matrix (tacky/xmpp/modules/matrix.tcl): the findings of the Matrix
# audit of 2026-11-02 (AUDIT-B, the device side), one test or more each, on
# the fixture of matrix_fixture.tcl (juliet's devices c and e, the fake
# gateway mx.example, the scripted Matrix user @bob:matrix.org).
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
        ::mxg::newDevice $::mxg::ME GATEWAYDEV $xs2
        ::mxg::query c [list $::mxg::ME]
        lappend out [dict get [c matrix Get user/$::mxg::ME] verified] [::mxg::trustOf c $::mxg::ME GATEWAYDEV]
        set ::mxg::Events {}
        ::mxg::toDevice [::mxg::devOf c] m.room_key_request $::mxg::ME [::mxg::M room_key_request request R1 GATEWAYDEV \
            $room $sid [dict get [c matrix own_keys] curve25519]]
        ::mxg::pump
        lappend out [lmap x $::mxg::Events {
            if {[lindex $x 0] ne "todevice" || [lindex $x 2] ne "GATEWAYDEV"} continue
            list [lindex $x 3] [::mxg::M jval [lindex $x 4] code]
        }]
    } -result {1 0 unverified {{m.room_key.withheld m.unauthorised}}}

test matrix-audit-b9-an-answer-the-gateway-could-not-refresh-keeps-the-devices-and-their-trust \
    {bob's phone verified by the user; the gateway answers fresh='0' with no device keys: the rows, their trust and the master key stay, and the next send asks again; a fresh answer with the phone's key changed then blocks it with <KeyChanged> (B9)} \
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
        lappend out [dict get [c matrix Get user/@carol:matrix.org] fetched_at]
        set ::mxg::Stale {}
        set ::_emitted {}
        set acc [::tacky::olm account new]
        dict set ::mxg::Devices $::mxg::BOB BOBPHONEAA [::mxg::M device_keys $acc $::mxg::BOB BOBPHONEAA]
        ::mxg::query c [list $::mxg::BOB]
        lappend out [::mxg::trustOf c $::mxg::BOB BOBPHONEAA] \
            [lmap e [::mxg::events matrix <KeyChanged>] { dict get $e -device }]
    } -result {2 verified 1 0 blocked BOBPHONEAA}

# ---- B2, B4, B13, B25: decryption in place, session bindings ------------------

# The rows of CHAT a page shows (a handled placeholder is kept, hidden).
proc ::mxg::shown {cl chat} {
    lmap r [::mxg::rows $cl $chat] { if {[dict get $r attached_ts] != 0} continue; set r }
}
proc ::mxg::shownBodies {cl chat} { lmap r [::mxg::shown $cl $chat] { dict get $r body } }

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
            [lmap r [c message revisions -chat $::mxg::BOBJID -timestamp [dict get [lindex $rows 0] timestamp]] { dict get $r body }]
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

cleanupTests
