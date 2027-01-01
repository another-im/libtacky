# A Matrix user whose identity changed after it was verified (#207): who gets
# the room key then, what becomes of a line, what the host is told and can ask,
# the new key accepted or verified; and that what was read of other users in
# an earlier session is read again. On matrix_fixture.tcl's gateway and bob;
# the last ones between XMPP accounts, on megolm_fixture.tcl.
# protocols: olm
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::matrixfixture
package require tacky::megolmfixture
package require tacky::olm
package require tacky::xmpp::matrix

namespace eval ::mxi {}
set ::mxi::common [::mxg::makeEnv]
# The devices of USER (bob) on the gateway signed by new cross-signing keys; the
# seeds.
proc ::mxi::sign {{user ""}} {
    if {$user eq ""} { set user $::mxg::BOB }
    set xs [::mxg::M xsign_new]
    set pub [::mxg::M xsign_public $xs $user]
    dict set ::mxg::Xsign $user [dict create master [dict get $pub master] self [dict get $pub self]]
    dict for {dev t} [dict getdef $::mxg::Devices $user {}] {
        dict set ::mxg::Devices $user $dev [::mxg::M sign_device_keys $xs $user $t]
    }
    return $xs
}
proc ::mxi::master {xs} { dict get [::mxg::M xsign_keys $xs] master }
# A device DEV of bob's that the fixture's peer plays.
proc ::mxi::device {dev} {
    set acc [::tacky::olm account new]
    ::tacky::olm account generate_one_time_keys $acc 5
    set ::mxg::peer::Acc($dev) $acc
    dict set ::mxg::Devices $::mxg::BOB $dev [::mxg::M device_keys $acc $::mxg::BOB $dev]
    set otks [::mxg::M one_time_keys_json $acc $::mxg::BOB $dev]
    foreach k [::mxg::M jkeys $otks] { dict lappend ::mxg::Otks "$::mxg::BOB $dev" [list $k [::mxg::M jget $otks $k]] }
}
# Bob's whole identity another's: his devices gone, DEV there under new
# cross-signing keys, whose seeds are answered.
proc ::mxi::replace {{dev BOBNEWDEVX}} {
    dict set ::mxg::Devices $::mxg::BOB [dict create]
    ::mxi::device $dev
    ::mxi::sign
}
# Bob written to, then verified as by a SAS that proved his master key.
proc ::mxi::verified {{cl c}} {
    set xs [::mxi::sign]
    $cl message send -chat $::mxg::BOBJID -body "one"
    ::mxg::pump
    $cl matrix Put xsign_verified/$::mxg::BOB [dict create master [::mxi::master $xs] signed "" ts [clock microseconds]]
    ::mxi::read $cl
    set ::_emitted {}
    return $xs
}
proc ::mxi::read {cl} {
    $cl matrix Query [list $::mxg::BOB] ::tacky_matrix::Ignore
    ::mxg::pump
}
proc ::mxi::say {text {cl c}} {
    $cl message send -chat $::mxg::BOBJID -body $text
    ::mxg::pump
}
# How many room keys bob's DEV was given.
proc ::mxi::keys {{dev BOBNEWDEVX}} {
    llength [lsearch -all -inline -index 1 [lsearch -all -inline -index 0 $::mxg::peer::Got $dev] m.room_key]
}
# How many room events went out.
proc ::mxi::out {} { llength [lsearch -all -index 0 $::mxg::Events message] }
# {body server_status fail_reason} of the chat's newest row.
proc ::mxi::newest {{cl c}} {
    set r [lindex [::mxg::rows $cl $::mxg::BOBJID] end]
    list [dict get $r body] [dict get $r server_status] [dict get $r fail_reason]
}
proc ::mxi::changes {} { lmap e [::mxg::events matrix <KeyChanged>] { list [dict get $e -mxid] [dict get $e -device] } }
proc ::mxi::member {{cl c} {who ""}} {
    if {$who eq ""} { set who $::mxg::BOB }
    foreach m [$cl matrix members -jid $::mxg::BOBJID] { if {[dict get $m mxid] eq $who} { return $m } }
}
proc ::mxi::identity {{cl c}} { dict getdef [::mxi::member $cl] identity - }
proc ::mxi::drop {{cl c}} {
    $cl conn fire_disconnect gone
    ::mxg::pump
}
proc ::mxi::back {{cl c} {resumed 0}} {
    $cl conn fire_ready $resumed
    ::mxg::pump
}
# Bob's new master key (KEY, the one he has now) accepted.
proc ::mxi::accept {{key ""}} {
    if {$key eq ""} { set key [dict get [c matrix Get user/$::mxg::BOB] master] }
    ::mxg::code { c matrix accept_identity -mxid $::mxg::BOB -master_key $key }
}
# The nodes of other users read since the last call, by JID.
proc ::mxi::asked {{cl c}} {
    set out {}
    foreach g $::mxg::Got {
        lassign $g from s
        if {$from eq $cl && [dict get $s tag] eq "iq" && [xsearch $s pubsub items -get @node] eq $::mxg::NS} {
            lappend out [xsearch $s -get @to]
        }
    }
    set ::mxg::Got {}
    return $out
}

test matrix-identity-a-line-to-a-changed-identity-fails-and-its-new-device-gets-no-key \
    {bob verified, his identity replaced, the node's event read: the next line is not sent and says identity_changed, his new device gets no key and the host hears <KeyChanged> once; the member is `changed`, in the state too, and the device waits for the user} \
    {*}$::mxi::common -body {
        ::mxg::up c
        ::mxi::verified
        set out [list [::mxi::identity]]
        set xs [::mxi::replace]
        ::mxg::devicesChanged
        ::mxg::pump
        set n [::mxi::out]
        ::mxi::say "two"
        ::mxi::say "three"
        set st [c matrix state -jid $::mxg::BOBJID]
        foreach m [dict get $st members] { if {[dict get $m mxid] eq $::mxg::BOB} { set his $m } }
        lappend out [::mxi::newest] [expr {[::mxi::out] - $n}] [::mxi::keys] [::mxi::changes] [::mxi::identity] \
            [dict getdef $his identity -] [dict get $his verified] \
            [expr {[dict getdef $his master_key ""] eq [::mxi::master $xs]}] [dict get $st attention]
    } -result {verified {three failed identity_changed} 0 0 {{@bob:matrix.org {}}} changed changed 0 1 1}

test matrix-identity-the-nodes-event-just-before-the-line \
    {the event of bob's node comes and the line is written before anything was read: the line waits for the read and fails as any other} \
    {*}$::mxi::common -body {
        ::mxg::up c
        ::mxi::verified
        ::mxi::replace
        set n [::mxi::out]
        ::mxg::devicesChanged
        c message send -chat $::mxg::BOBJID -body "two"
        ::mxg::pump
        list [::mxi::newest] [expr {[::mxi::out] - $n}] [::mxi::keys] [::mxi::changes]
    } -result {{two failed identity_changed} 0 0 {{@bob:matrix.org {}}}}

test matrix-identity-keys-older-than-an-hour-read-with-the-line \
    {no event came and what was read is more than an hour old: read for the line, which then fails} \
    {*}$::mxi::common -body {
        ::mxg::up c
        ::mxi::verified
        ::mxi::replace
        c matrix Put user/$::mxg::BOB [dict replace [c matrix Get user/$::mxg::BOB] fetched_at 0]
        set n [::mxi::out]
        ::mxi::say "two"
        list [::mxi::newest] [expr {[::mxi::out] - $n}] [::mxi::keys]
    } -result {{two failed identity_changed} 0 0}

test matrix-identity-a-line-written-with-no-stream \
    {a line written while offline, bob's identity replaced meanwhile with no event: it fails after the new session and does not go} \
    {*}$::mxi::common -body {
        ::mxg::up c
        ::mxi::verified
        set n [::mxi::out]
        ::mxi::drop
        c message send -chat $::mxg::BOBJID -body "offline"
        ::mxi::replace
        ::mxi::back
        list [::mxi::newest] [expr {[::mxi::out] - $n}] [::mxi::keys] [::mxi::changes]
    } -result {{offline failed identity_changed} 0 0 {{@bob:matrix.org {}}}}

test matrix-identity-a-line-whose-reading-of-the-keys-a-break-cut-off \
    {the same for a line at the head of the queue that waited for bob's keys as the stream ended} \
    {*}$::mxi::common -body {
        ::mxg::up c
        ::mxi::verified
        set n [::mxi::out]
        c matrix Put user/$::mxg::BOB [dict replace [c matrix Get user/$::mxg::BOB] fetched_at 0]
        lappend ::mxg::Silent pubsub
        ::mxi::say "cut off"
        set out [list [lindex [::mxi::newest] 1]]
        ::mxi::replace
        ::mxi::drop
        set ::mxg::Silent {}
        ::mxi::back
        lappend out [::mxi::newest] [expr {[::mxi::out] - $n}] [::mxi::keys]
    } -result {pending {{cut off} failed identity_changed} 0 0}

test matrix-identity-a-change-while-away-is-found-by-the-state \
    {bob's identity is replaced while we are away and his event is lost: `matrix state` reads his keys, <KeyChanged> and <Members> follow} \
    {*}$::mxi::common -body {
        ::mxg::up c
        ::mxi::verified
        ::mxi::drop
        ::mxi::replace
        ::mxi::back
        set ::_emitted {}
        c matrix state -jid $::mxg::BOBJID
        ::mxg::pump
        list [::mxi::changes] [expr {[llength [::mxg::events matrix <Members>]] > 0}] [::mxi::identity]
    } -result {{{@bob:matrix.org {}}} 1 changed}

test matrix-identity-a-change-while-away-is-found-by-the-line \
    {the same where nobody asked for the state: the first line of the new session finds it} \
    {*}$::mxi::common -body {
        ::mxg::up c
        ::mxi::verified
        ::mxi::drop
        ::mxi::replace
        ::mxi::back
        set n [::mxi::out]
        ::mxi::say "two"
        list [::mxi::newest] [expr {[::mxi::out] - $n}] [::mxi::keys] [::mxi::changes]
    } -result {{two failed identity_changed} 0 0 {{@bob:matrix.org {}}}}

test matrix-identity-a-login-while-away-gets-the-next-line \
    {bob, whom nobody verified, logs in on another device while we are away: the next line of a new session is readable there; a resumed session reads nothing again} \
    {*}$::mxi::common -body {
        ::mxg::up c
        ::mxi::sign
        ::mxi::say "one"
        ::mxi::drop
        ::mxi::device BOBNEWDEVX
        ::mxi::back
        ::mxi::asked
        ::mxi::say "two"
        set out [list [::mxi::keys] [lindex [::mxi::newest] 1] [::mxi::asked]]
        ::mxi::say "three"
        lappend out [::mxi::asked]
        ::mxi::back c 1
        ::mxi::say "four"
        lappend out [::mxi::asked]
    } -result {1 {} bob%matrix.org@mx.example {} {}}

test matrix-identity-accepted-for-this-key-alone \
    {accept_identity of another key than his is refused and changes nothing; of his: he is `unverified`, the next line and the one that failed go to his new device, under another session than the one before the change; the next master key is a change again and told again} \
    {*}$::mxi::common -body {
        ::mxg::up c
        ::mxi::verified
        set sid [dict get [c matrix Get megolm_out/[c matrix RoomOf $::mxg::BOBJID]] sid]
        set out [list [::mxi::accept]]
        set xs [::mxi::replace]
        ::mxg::devicesChanged
        ::mxg::pump
        ::mxi::say "two"
        lappend out [::mxi::accept AAAA] [::mxi::identity]
        set ::_emitted {}
        ::mxi::accept [::mxi::master $xs]
        ::mxi::accept [::mxi::master $xs]
        lappend out [::mxi::identity] [dict get [c matrix state -jid $::mxg::BOBJID] attention] \
            [expr {[llength [::mxg::events matrix <State>]] > 0}]
        c message resend -chat $::mxg::BOBJID -id [row_id_of c $::mxg::BOBJID \
            [dict get [lindex [::mxg::rows c $::mxg::BOBJID] end] timestamp]]
        ::mxg::pump
        lappend out [lrange [::mxi::newest] 0 1] [::mxi::keys] \
            [expr {[dict get [c matrix Get megolm_out/[c matrix RoomOf $::mxg::BOBJID]] sid] ne $sid}] [::mxi::changes]
        ::mxi::replace BOBTHIRDXX
        ::mxg::devicesChanged
        ::mxg::pump
        ::mxi::say "three"
        lappend out [::mxi::changes] [::mxi::identity] [::mxi::newest] [::mxi::keys BOBTHIRDXX]
    } -result {{MATRIX NOT_CHANGED} {MATRIX KEY_MISMATCH} changed unverified 0 1 {two {}} 1 1 {} {{@bob:matrix.org {}}} changed {three failed identity_changed} 0}

test matrix-identity-changed-on-the-same-device \
    {bob's phone, compared by itself, goes under a new identity: its own verification is from before, so it gets no key and waits for the user; verified again it gets the key, his other device none; accepted instead, both do} \
    {*}$::mxi::common -body {
        ::mxg::up c
        ::mxi::verified
        set ed [dict get [c matrix Get device/$::mxg::BOB/BOBPHONEAA] ed25519]
        c matrix Put device/$::mxg::BOB/BOBPHONEAA [dict replace [c matrix Get device/$::mxg::BOB/BOBPHONEAA] trust verified verified_by sas]
        set had [::mxi::keys BOBPHONEAA]
        set xs [::mxi::sign]
        ::mxg::devicesChanged
        ::mxg::pump
        ::mxi::say "two"
        set out [list [::mxi::newest] [dict get [c matrix state -jid $::mxg::BOBJID] attention]]
        c matrix trust -mxid $::mxg::BOB -device BOBPHONEAA -trust verified -compared_key $ed
        ::mxi::say "three"
        lappend out [lrange [::mxi::newest] 0 1] [expr {[::mxi::keys BOBPHONEAA] - $had}] [expr {[::mxi::keys BOBLAPTOPB] - $had}] \
            [::mxi::identity] [lmap e [::mxg::events matrix <KeyWithheld>] { dict get $e -devices }]
        ::mxi::accept [::mxi::master $xs]
        ::mxi::say "four"
        lappend out [::mxi::identity] [expr {[::mxi::keys BOBLAPTOPB] - $had}] [dict get [c matrix state -jid $::mxg::BOBJID] attention]
    } -result {{two failed identity_changed} 2 {three {}} 1 0 changed BOBLAPTOPB unverified 1 0}

# Carol, a third member with one device, met as the gateway serves her.
proc ::mxi::carol {} {
    set acc [::tacky::olm account new]
    ::tacky::olm account generate_one_time_keys $acc 5
    dict set ::mxg::Devices @carol:matrix.org CAROLPHONE [::mxg::M device_keys $acc @carol:matrix.org CAROLPHONE]
    set otks [::mxg::M one_time_keys_json $acc @carol:matrix.org CAROLPHONE]
    foreach k [::mxg::M jkeys $otks] { dict lappend ::mxg::Otks "@carol:matrix.org CAROLPHONE" [list $k [::mxg::M jget $otks $k]] }
}
proc ::mxi::sealedTo {user} {
    llength [lmap e $::mxg::Events {
        if {[lindex $e 0] ne "todevice" || [lindex $e 1] ne $user || [lindex $e 3] ne "m.room.encrypted"} continue
        set e
    }]
}

test matrix-identity-a-room-goes-on-without-the-changed-member \
    {a room of bob, verified, and carol: bob's identity changes; the next line goes under another session, carol gets its key and bob none, told <KeyWithheld> with his device; once accepted he gets it at the next line} \
    {*}$::mxi::common -body {
        ::mxg::up c
        ::mxi::carol
        set rjid !room%matrix.org@mx.example
        set room [::mxg::newRoom $rjid 0 1 [dict create $::mxg::ME join $::mxg::BOB join @carol:matrix.org join]]
        ::mxi::verified
        c emit muc <Joined> -jid $rjid -nick juliet
        ::mxg::pump
        set put { c matrix Enqueue $rjid?join [dict create kind event oid [clock microseconds] type m.room.message \
            content [::mxg::M jobj msgtype [::mxg::M jstr m.text] body [::mxg::M jstr x]]]; ::mxg::pump }
        eval $put
        set sid [dict get [c matrix Get megolm_out/$room] sid]
        set xs [::mxi::replace]
        ::mxg::devicesChanged
        ::mxg::pump
        set carol [::mxi::sealedTo @carol:matrix.org]
        set n [::mxi::out]
        eval $put
        eval $put
        set out [list [expr {[::mxi::out] - $n}] [expr {[dict get [c matrix Get megolm_out/$room] sid] ne $sid}] \
            [expr {[::mxi::sealedTo @carol:matrix.org] - $carol}] [::mxi::keys] \
            [lmap e [::mxg::events matrix <KeyWithheld>] { list [dict get $e -mxid] [dict get $e -devices] }]]
        ::mxi::accept [::mxi::master $xs]
        eval $put
        lappend out [::mxi::keys] [expr {[::mxi::sealedTo @carol:matrix.org] - $carol}]
    } -result {2 1 1 0 {{@bob:matrix.org BOBNEWDEVX}} 1 1}

test matrix-identity-a-store-of-before-opens-with-the-right-word \
    {a store written by a version that only dropped the verification (verified 0, the new master key, the new device already given the session): `changed` at once, no line goes, and after a restart too; one whose verified key is the one there is verified, one never verified is unverified} \
    {*}$::mxi::common -body {
        ::mxg::up c
        set xs [::mxi::sign]
        ::mxi::say "one"
        set out [list [::mxi::identity]]
        c matrix Put xsign_verified/$::mxg::BOB [dict create master OLDMASTERKEY signed "" ts 5]
        lappend out [::mxi::identity] [dict get [c matrix state -jid $::mxg::BOBJID] attention]
        set n [::mxi::out]
        ::mxi::say "two"
        lappend out [::mxi::newest] [expr {[::mxi::out] - $n}]
        set ::_emitted {}
        ::mxi::drop
        ::mxi::back
        ::mxi::say "three"
        lappend out [::mxi::changes] [lindex [::mxi::newest] 2]
        ::mxi::drop
        ::mxi::back
        ::mxi::say "four"
        lappend out [::mxi::changes]
        c matrix Put xsign_verified/$::mxg::BOB [dict create master [::mxi::master $xs] signed "" ts 6]
        ::mxi::read c
        lappend out [::mxi::identity]
    } -result {unverified changed 2 {two failed identity_changed} 0 {{@bob:matrix.org {}}} identity_changed {{@bob:matrix.org {}}} verified}

test matrix-identity-verified-on-another-device-of-ours \
    {bob was verified on our other device with the key he had before: this one, which never verified him, holds him for changed, tells it and sends nothing; verified there anew he is verified here} \
    {*}$::mxi::common -body {
        ::mxg::up c
        set xs [::mxi::sign]
        ::mxi::say "one"
        set ::_emitted {}
        set ts [clock microseconds]
        ::mxg::remote c verified matrix-verified/$::mxg::BOB "{\"master\":\"OLDMASTERKEY\"}" $ts
        ::mxg::pump
        set out [list [::mxi::changes] [::mxi::identity]]
        ::mxi::say "two"
        lappend out [::mxi::newest]
        ::mxg::remote c verified matrix-verified/$::mxg::BOB "" [expr {$ts + 1}] 4242 1
        lappend out [::mxi::identity]
        ::mxg::remote c verified matrix-verified/$::mxg::BOB "{\"master\":\"[::mxi::master $xs]\"}" [expr {$ts + 2}]
        ::mxi::say "three"
        lappend out [::mxi::identity] [lrange [::mxi::newest] 0 1]
    } -result {{{@bob:matrix.org {}}} changed {two failed identity_changed} changed verified {three {}}}

# Bob's NEW device answers a verification in the DM by itself, its MAC over its
# own key and, with MASTER, its master key.
proc ::mxi::answers {dev master} {
    set ::mxi::Dev $dev
    set ::mxi::Keys [dict create ed25519:$dev [dict get [::mxg::peer::id $dev] ed25519]]
    if {$master ne ""} { dict set ::mxi::Keys ed25519:$master $master }
    set ::mxi::B ""
    set ::mxi::Seen 0
}
proc ::mxi::turn {room} {
    for {set i 0} {$i < 12} {incr i} {
        set got $::mxg::Events
        foreach e [lrange $got $::mxi::Seen end] {
            if {[lindex $e 0] ne "message" || [lindex $e 3] ne "m.room.encrypted"} continue
            set ev [lindex $e 5]
            set sid [::mxg::M jval $ev session_id]
            if {![dict exists $::mxg::peer::In "$::mxi::Dev $sid"]} continue
            set r [::tacky::olm inbound decrypt [dict get $::mxg::peer::In "$::mxi::Dev $sid"] [::mxg::M jval $ev ciphertext]]
            set p [::mxg::M megolm_check [encoding convertfrom utf-8 [dict get $r plaintext]] $room]
            set type [::mxg::M jval $p type]
            set c [::mxg::M jget $p content]
            set now [clock milliseconds]
            if {$type eq "m.room.message" && [::mxg::M jval $c msgtype] eq "m.key.verification.request"} {
                set ::mxi::B [::mxg::M sas new responder room [lindex $e 4] \
                    [dict create user $::mxg::BOB device $::mxi::Dev] \
                    [dict create user $::mxg::ME device [::mxg::M jval $c from_device]] $now]
                set step [::mxg::M sas ready $::mxi::B]
            } elseif {[string match m.key.verification.* $type] && $::mxi::B ne ""} {
                set step [::mxg::M sas receive $::mxi::B $type $c $now]
            } else continue
            ::mxi::step $room $step
        }
        set ::mxi::Seen [llength $got]
        ::mxg::pump
    }
}
proc ::mxi::step {room step} {
    set ::mxi::B [dict get $step state]
    foreach o [dict get $step out] {
        set g [::mxg::peer::outbound $::mxi::Dev $room]
        ::mxg::peer::sayContent $::mxi::Dev $room [lindex $o 0] [lindex $o 1] $g
    }
}

test matrix-identity-a-call-to-a-changed-user-ends \
    {the event of a call (its invite) to a changed bob: not sent, and whoever made the call hears why} \
    {*}$::mxi::common -body {
        ::mxg::up c
        ::mxi::verified
        ::mxi::replace
        ::mxg::devicesChanged
        ::mxg::pump
        set n [::mxi::out]
        set ::mxi::Shut {}
        c matrixgateway SendEvent $::mxg::BOBJID m.call.invite [::mxg::M jobj call_id [::mxg::M jstr c1]] {lappend ::mxi::Shut}
        ::mxg::pump
        list [expr {[::mxi::out] - $n}] [::mxi::keys] [llength $::mxi::Shut] [string match {*@bob:matrix.org changed*} [lindex $::mxi::Shut 0]]
    } -result {0 0 1 1}

foreach {mxi_name mxi_master mxi_want} {
    his-master-key-proved 1 {verified {two {}} 1}
    his-device-alone-proved 0 {changed {two {}} 1}
} {
    test matrix-identity-verified-again-in-the-chat-$mxi_name \
        {a changed bob is verified again from the chat, no device named: the request reaches his new device, which no line of ours does; after the SAS the next line goes there. The events of the verification are sealed for it, and a line written before the SAS is done still fails} \
        {*}$::mxi::common -body {
            ::mxg::up c
            ::mxi::verified
            set room [::mxg::roomOfJid $::mxg::BOBJID]
            set xs [::mxi::replace]
            ::mxg::devicesChanged
            ::mxg::pump
            ::mxi::answers BOBNEWDEVX [if {$mxi_master} { ::mxi::master $xs }]
            set s [c matrix verify_user -mxid $::mxg::BOB]
            ::mxg::pump
            ::mxi::turn $room
            set stage [dict get [::mxg::last matrix <Sas>] -stage]
            ::mxi::say "meanwhile"
            set mid [::mxi::newest]
            c matrix sas_match -txn [dict get $s txn]
            ::mxg::pump
            ::mxi::step $room [::mxg::M sas mac $::mxi::B $::mxi::Keys \
                [dict create ed25519:[::mxg::devOf c] [dict get [c matrix own_keys] ed25519]]]
            ::mxg::pump
            ::mxi::turn $room
            set done [dict get [::mxg::last matrix <Sas>] -stage]
            set n [::mxi::out]
            ::mxi::say "two"
            set sid [dict get [c matrix Get megolm_out/$room] sid]
            list $stage $mid $done [::mxi::identity] [lrange [::mxi::newest] 0 1] \
                [dict exists $::mxg::peer::In "BOBNEWDEVX $sid"]
        } -result [list keys {meanwhile failed identity_changed} done {*}$mxi_want]
}

test matrix-identity-changes-of-lines-do-not-go-either \
    {an edit, a reaction and a file to a changed bob: the edit and the reaction are taken back and told with identity_changed, the file's row fails so, nothing goes} \
    {*}$::mxi::common -body {
        ::mxg::up c
        ::mxi::verified
        set ts [dict get [lindex [::mxg::rows c $::mxg::BOBJID] end] timestamp]
        set id [row_id_of c $::mxg::BOBJID $ts]
        ::mxi::replace
        ::mxg::devicesChanged
        ::mxg::pump
        set n [::mxi::out]
        c message edit -chat $::mxg::BOBJID -id $id -body "changed"
        ::mxg::pump
        c message react -chat $::mxg::BOBJID -id $id -emoji 👍
        ::mxg::pump
        set out [list [lmap e [::mxg::events message <EditRefused>] { list [dict get $e -change] [dict get $e -condition] }] \
            [dict get [lindex [::mxg::rows c $::mxg::BOBJID] end] body]]
        c message send_file -chat $::mxg::BOBJID -path [::mxg::mkfile f.bin 12345] -mime application/octet-stream
        ::mxg::pump
        lappend out [lindex [::mxi::newest] 2] [expr {[::mxi::out] - $n}] [::mxi::keys]
    } -result {{{edit identity_changed} {reaction identity_changed}} one identity_changed 0 0}

test matrix-identity-a-line-of-his-from-before-and-from-the-new-device \
    {the line of a changed bob's new device is marked as from a sender not trusted, and no more once accepted} \
    {*}$::mxi::common -body {
        ::mxg::up c
        ::mxi::verified
        set xs [::mxi::replace]
        ::mxg::devicesChanged
        ::mxg::pump
        ::mxg::peer::say BOBNEWDEVX [::mxg::roomOfJid $::mxg::BOBJID] "it is me"
        ::mxg::pump
        set fp [dict get [::mxg::peer::id BOBNEWDEVX] ed25519]
        set out [list [c matrix senderUntrusted $::mxg::BOBJID $fp] [dict get [c matrix entryOf $::mxg::BOBJID] trust]]
        ::mxi::accept [::mxi::master $xs]
        lappend out [c matrix senderUntrusted $::mxg::BOBJID $fp]
    } -result {1 unverified 0}

test matrix-identity-no-storm-in-a-big-room \
    {a room of 300 whose nodes were read in an earlier session: the first line of a new one reads 50 of them and each verified one, the next lines the next 50, seven lines all, the eighth none; `matrix state` reads the verified one alone} \
    {*}$::mxi::common -body {
        ::mxg::up c
        set members [dict create $::mxg::ME join]
        set rjid !big%matrix.org@mx.example
        for {set i 0} {$i < 300} {incr i} { dict set members @u$i:matrix.org join }
        set room [::mxg::newRoom $rjid 0 1 $members]
        c emit muc <Joined> -jid $rjid -nick juliet
        ::mxg::pump
        set put { c matrix Enqueue $rjid?join [dict create kind event oid [clock microseconds] type m.room.message \
            content [::mxg::M jobj msgtype [::mxg::M jstr m.text] body [::mxg::M jstr x]]]; ::mxg::pump }
        eval $put
        ::mxi::asked
        # The one read last of all is the one that was verified.
        c matrix Put user/@u7:matrix.org [dict replace [c matrix Get user/@u7:matrix.org] verified 1 master M7 \
            fetched_at [clock milliseconds]]
        ::mxi::drop
        ::mxi::back
        ::mxi::asked
        c matrix state -jid $rjid
        ::mxg::pump
        set out [list [::mxi::asked]]
        ::mxi::drop
        ::mxi::back
        ::mxi::asked
        set all {}
        for {set i 0} {$i < 8} {incr i} {
            eval $put
            set got [::mxi::asked]
            lappend out [llength $got]
            if {$i == 0} { lappend out [expr {"u7%matrix.org@mx.example" in $got}] }
            lappend all {*}$got
        }
        lappend out [llength [lsort -unique $all]]
    } -result {u7%matrix.org@mx.example 51 1 50 50 50 50 49 0 0 300}

test matrix-identity-a-node-that-cannot-be-read-stops-nobody \
    {bob verified and his node unreadable in a new session: the line goes to the devices known and verified, as before, and `matrix state` asks again only after a minute} \
    {*}$::mxi::common -body {
        ::mxg::up c
        ::mxi::verified
        ::mxi::drop
        lappend ::mxg::Stale $::mxg::BOB
        ::mxi::back
        ::mxi::asked
        c matrix state -jid $::mxg::BOBJID
        ::mxg::pump
        set out [list [llength [::mxi::asked]]]
        c matrix state -jid $::mxg::BOBJID
        ::mxg::pump
        lappend out [llength [::mxi::asked]]
        ::mxi::say "two"
        lappend out [lrange [::mxi::newest] 0 1]
    } -result {1 0 {two {}}}

# ---- between XMPP accounts ----------------------------------------------------

test matrix-identity-of-an-xmpp-account \
    {romeo, verified by his master key, makes his cross-signing anew while juliet is away: her next line fails, accepted it goes; her own new keys make nobody of her own account `changed`, and her record of him is not signed for the key she did not verify} \
    {*}[::mgx::makeEnv] -body {
        ::mgx::up {c d}
        ::mgx::on c
        d matrix reset_cross_signing
        ::mgx::pump
        c message send -chat $::mgx::ROMEO -body "one"
        ::mgx::pump
        set his [::mgx::mxid d]
        set was [dict get [c matrix Get user/$his] master]
        c matrix Put xsign_verified/$his [dict create master $was signed "" ts [clock microseconds]]
        c matrix Query [list $his] ::tacky_matrix::Ignore
        ::mgx::pump
        set word { foreach m [c matrix members -jid $::mgx::ROMEO] {
            if {[dict get $m mxid] eq $his} { set r [dict get $m identity] } else { set mine [dict get $m identity] } }; set r }
        set out [list [expr {$was ne ""}] [eval $word]]
        ::mgx::down c
        c conn fire_disconnect gone
        ::mgx::pump
        d matrix reset_cross_signing
        ::mgx::pump
        ::mgx::up c
        c message send -chat $::mgx::ROMEO -body "two"
        ::mgx::pump
        set row [lindex [::mgx::rows c $::mgx::ROMEO] end]
        lappend out [eval $word] [dict get $row fail_reason] [::mgx::bodies d $::mgx::JULIET]
        c matrix reset_cross_signing
        ::mgx::pump
        eval $word
        lappend out $mine [dict get [c matrix Get xsign_verified/$his] signed]
        c matrix accept_identity -mxid $his -master_key [dict get [c matrix Get user/$his] master]
        c message resend -chat $::mgx::ROMEO -id [row_id_of c $::mgx::ROMEO [dict get $row timestamp]]
        ::mgx::pump
        lappend out [::mgx::bodies d $::mgx::JULIET]
    } -result {1 verified changed identity_changed one verified {} {one two}}

# ---- what a review of the first version found --------------------------------------

# Whether bob's DEV holds the key of the session our newest event went under.
proc ::mxi::reads {{dev BOBNEWDEVX}} {
    set ev [lindex [lindex [lsearch -all -inline -index 0 $::mxg::Events message] end] 5]
    dict exists $::mxg::peer::In "$dev [::mxg::M jval $ev session_id]"
}
# What we sent bob's DEV comes back as an error.
proc ::mxi::bounce {dev} {
    c conn feed [j message -type error -from $::mxg::BOBJID -to [::mxg::full c] {
        j to-device -ns $::mxg::NS -type m.room.encrypted { j device -id $dev -body x }
        j error -type cancel { j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
    }]
    ::mxg::pump
}
proc ::mxi::seen {} { ::mxg::devicesChanged; ::mxg::pump }
# Bob's DEVS verified by themselves, each as HOW says.
proc ::mxi::alone {how devs} {
    foreach d $devs {
        set row [c matrix Get device/$::mxg::BOB/$d]
        switch -- $how {
            compared { c matrix trust -mxid $::mxg::BOB -device $d -trust verified -compared_key [dict get $row ed25519] }
            hand { c matrix trust -mxid $::mxg::BOB -device $d -trust verified }
            bound { c.matrix.devicetrust SetTrust $::mxg::BOB $d verified omemo }
            old { c matrix Put device/$::mxg::BOB/$d [dict replace $row trust verified verified_by sas] }
        }
    }
    ::mxg::pump
}
# The synced record of bob's verification written, then deleted.
proc ::mxi::forgotten {} {
    set ts [clock microseconds]
    ::mxg::remote c verified matrix-verified/$::mxg::BOB "{\"master\":\"[dict get [c matrix Get xsign_verified/$::mxg::BOB] master]\"}" $ts
    ::mxg::remote c verified matrix-verified/$::mxg::BOB "" [expr {$ts + 1}] 4242 1
    ::mxg::pump
}
# The chat's newest line, which failed, sent again.
proc ::mxi::again {} {
    c message resend -chat $::mxg::BOBJID -id [row_id_of c $::mxg::BOBJID [dict get [lindex [::mxg::rows c $::mxg::BOBJID] end] timestamp]]
    ::mxg::pump
}
proc ::mxi::attention {} { dict get [c matrix state -jid $::mxg::BOBJID] attention }

test matrix-identity-omemos-word-after-the-change-is-none-on-it \
    {the new device of a changed bob is verified by its OMEMO binding alone: he stays `changed`, the device gets no key} \
    {*}$::mxi::common -body {
        ::mxg::up c
        ::mxi::verified
        ::mxi::replace
        ::mxi::seen
        ::mxi::alone bound BOBNEWDEVX
        ::mxi::say "two"
        list [::mxi::newest] [::mxi::keys] [::mxi::identity]
    } -result {{two failed identity_changed} 0 changed}

foreach {mxi_how mxi_gone} {compared 0 hand 0 bound 0 old 0 compared 1} {
    test matrix-identity-verified-by-the-device-alone-$mxi_how-$mxi_gone \
        {bob's devices verified by themselves (compared, by hand, by a bound OMEMO device, in a store of before), never his master key; all are replaced, the master key too, at once or after they had left: `changed`, told once, the line fails and the new device gets nothing; the new device verified gets the next} \
        {*}$::mxi::common -body {
            ::mxg::up c
            ::mxi::sign
            ::mxi::say "one"
            ::mxi::alone $mxi_how {BOBPHONEAA BOBLAPTOPB}
            set ::_emitted {}
            if {$mxi_gone} { dict set ::mxg::Devices $::mxg::BOB [dict create]; ::mxi::seen }
            set n [::mxi::out]
            ::mxi::replace
            ::mxi::seen
            ::mxi::say "secret"
            set out [list [::mxi::newest] [expr {[::mxi::out] - $n}] [::mxi::keys] [::mxi::identity] [::mxi::changes] [::mxi::attention]]
            ::mxi::alone compared BOBNEWDEVX
            ::mxi::say "two"
            lappend out [lrange [::mxi::newest] 0 1] [::mxi::reads]
        } -result {{secret failed identity_changed} 0 0 changed {{@bob:matrix.org {}}} 1 {two {}} 1}
}

test matrix-identity-the-verified-device-left-and-the-master-key-stayed \
    {bob's phone, verified by itself, leaves and a new device comes under the same master key: still one of whom something was verified, so the new device gets no key and waits for the user, and the line, which nobody could read, fails and says what to do; trusted, the device reads that line when sent again, and nothing waits any more} \
    {*}$::mxi::common -body {
        ::mxg::up c
        set xs [::mxi::sign]
        ::mxi::say "one"
        ::mxi::alone compared BOBPHONEAA
        dict set ::mxg::Devices $::mxg::BOB [dict create]
        ::mxi::device BOBNEWDEVX
        dict set ::mxg::Devices $::mxg::BOB BOBNEWDEVX [::mxg::M sign_device_keys $xs $::mxg::BOB [dict get $::mxg::Devices $::mxg::BOB BOBNEWDEVX]]
        ::mxi::seen
        set n [::mxi::out]
        ::mxi::say "two"
        set row [lindex [::mxg::rows c $::mxg::BOBJID] end]
        set out [list [::mxi::newest] [dict get $row fail_text] [::mxi::keys] [::mxi::identity] [::mxi::attention] [expr {[::mxi::out] - $n}]]
        ::mxi::alone hand BOBNEWDEVX
        ::mxi::again
        lappend out [lrange [::mxi::newest] 0 1] [::mxi::reads] [::mxi::attention]
    } -result {{two failed matrix} {no device of @bob:matrix.org is trusted; verify or trust one, then send again} 0 unverified 1 0 {two {}} 1 0}

test matrix-identity-no-master-key-at-all \
    {bob has no cross-signing and his phone was verified by itself; his devices are replaced, with no master key still: `unverified`, but his new device gets no key until it is trusted. A first master key later is no change} \
    {*}$::mxi::common -body {
        ::mxg::up c
        ::mxi::say "one"
        ::mxi::alone compared {BOBPHONEAA BOBLAPTOPB}
        dict set ::mxg::Devices $::mxg::BOB [dict create]
        ::mxi::device BOBNEWDEVX
        ::mxi::seen
        ::mxi::say "two"
        set out [list [::mxi::identity] [::mxi::keys] [::mxi::attention]]
        ::mxi::alone hand BOBNEWDEVX
        ::mxi::say "three"
        lappend out [::mxi::reads]
        ::mxi::sign
        ::mxi::seen
        ::mxi::say "four"
        lappend out [::mxi::identity] [::mxi::changes] [lrange [::mxi::newest] 0 1] [::mxi::reads]
    } -result {unverified 0 1 1 unverified {} {four {}} 1}

test matrix-identity-the-key-he-was-verified-under-comes-back \
    {the synced record of bob's verification is deleted, his identity replaced: `changed`; the key he was verified under comes back: verified, and no line is for the intruder's device, still listed alone: it fails; with his own devices back they get it} \
    {*}$::mxi::common -body {
        ::mxg::up c
        ::mxi::verified
        ::mxi::forgotten
        set out [list [c matrix Get xsign_verified/$::mxg::BOB] [::mxi::identity]]
        set devs [dict get $::mxg::Devices $::mxg::BOB]
        set old [dict get $::mxg::Xsign $::mxg::BOB]
        ::mxi::replace
        ::mxi::seen
        lappend out [::mxi::identity]
        # (His key again, the intruder's device still listed.)
        dict set ::mxg::Xsign $::mxg::BOB $old
        ::mxi::seen
        ::mxi::say "two"
        lappend out [::mxi::identity] [lrange [::mxi::newest] 0 1] [::mxi::keys]
        dict set ::mxg::Devices $::mxg::BOB $devs
        ::mxi::seen
        ::mxi::say "three"
        lappend out [::mxi::reads BOBPHONEAA] [::mxi::reads]
    } -result {{} verified changed verified {two failed} 0 1 0}

test matrix-identity-accepted-and-the-record-deleted-the-third-key-is-a-change \
    {the new key accepted, then the record of the verification deleted: still `unverified`, and the next master key is a change, told, and gets nothing} \
    {*}$::mxi::common -body {
        ::mxg::up c
        ::mxi::verified
        ::mxi::replace
        ::mxi::seen
        ::mxi::accept
        ::mxi::forgotten
        set out [list [::mxi::identity]]
        set ::_emitted {}
        ::mxi::replace BOBTHIRDXX
        ::mxi::seen
        ::mxi::say "three"
        lappend out [::mxi::identity] [::mxi::changes] [::mxi::newest] [::mxi::keys BOBTHIRDXX]
    } -result {unverified changed {{@bob:matrix.org {}}} {three failed identity_changed} 0}

test matrix-identity-a-device-that-leaves-and-comes-back \
    {the new device of a changed bob, verified by itself, leaves his node and comes back: it gets the next line as before; so once the new key is accepted, where a third device then gets it too} \
    {*}$::mxi::common -body {
        ::mxg::up c
        ::mxi::verified
        ::mxi::replace
        ::mxi::seen
        ::mxi::alone hand BOBNEWDEVX
        ::mxi::say "a"
        set out [list [::mxi::newest]]
        set keep $::mxg::Devices
        dict set ::mxg::Devices $::mxg::BOB [dict create]
        ::mxi::seen
        set ::mxg::Devices $keep
        ::mxi::seen
        ::mxi::say "b"
        lappend out [::mxi::newest] [::mxi::reads]
        ::mxi::accept
        dict set ::mxg::Devices $::mxg::BOB [dict create]
        ::mxi::seen
        set ::mxg::Devices $keep
        ::mxi::device BOBTHIRDXX
        ::mxi::seen
        ::mxi::say "c"
        lappend out [::mxi::identity] [::mxi::newest] [::mxi::reads BOBTHIRDXX] [::mxi::attention]
    } -result {{a {} {}} {b {} {}} 1 unverified {c {} {}} 1 0}

foreach mxi_how {compared old} {
    test matrix-identity-an-old-phone-returns-$mxi_how \
        {bob's phone verified by itself before the change comes back under the identity accepted since: its word is of before, so it makes nobody strict and his new device reads on} \
        {*}$::mxi::common -body {
            ::mxg::up c
            ::mxi::verified
            ::mxi::alone $mxi_how BOBPHONEAA
            set old [dict get $::mxg::Devices $::mxg::BOB BOBPHONEAA]
            ::mxi::replace
            ::mxi::seen
            ::mxi::accept
            ::mxi::say "a"
            set out [list [::mxi::newest] [::mxi::reads]]
            dict set ::mxg::Devices $::mxg::BOB BOBPHONEAA $old
            ::mxi::seen
            ::mxi::say "b"
            lappend out [::mxi::identity] [::mxi::newest] [::mxi::reads]
        } -result {{a {} {}} 1 unverified {b {} {}} 1}
    test matrix-identity-an-old-phone-returns-to-a-changed-user-$mxi_how \
        {the same where nothing was accepted: the phone gets no key by its word of before, and the line fails} \
        {*}$::mxi::common -body {
            ::mxg::up c
            ::mxi::verified
            ::mxi::alone $mxi_how BOBPHONEAA
            set old [dict get $::mxg::Devices $::mxg::BOB BOBPHONEAA]
            dict set ::mxg::Devices $::mxg::BOB [dict create]
            ::mxi::seen
            ::mxi::replace
            ::mxi::seen
            dict set ::mxg::Devices $::mxg::BOB BOBPHONEAA $old
            ::mxi::seen
            set n [::mxi::keys BOBPHONEAA]
            ::mxi::say "b"
            list [::mxi::newest] [expr {[::mxi::keys BOBPHONEAA] - $n}] [::mxi::keys]
        } -result {{b failed identity_changed} 0 0}
}

test matrix-identity-accepted-with-a-device-row-of-before \
    {a store of before: bob's phone verified by itself, his verified master key another than he has, learnt from our other device with no read between; the key accepted, all his devices get the next line} \
    {*}$::mxi::common -body {
        ::mxg::up c
        ::mxi::sign
        ::mxi::say "one"
        ::mxi::alone old BOBPHONEAA
        c matrix Put xsign_verified/$::mxg::BOB [dict create master OLDMASTERKEY signed "" ts 5]
        ::mxi::say "two"
        set out [list [::mxi::newest]]
        ::mxi::accept
        ::mxi::say "three"
        lappend out [lrange [::mxi::newest] 0 1] [::mxi::reads BOBPHONEAA] [::mxi::reads BOBLAPTOPB] [::mxi::attention]
    } -result {{two failed identity_changed} {three {}} 1 1 0}

# DEV's trust as the member's devices, and as `devices`, have it.
proc ::mxi::trusts {dev} {
    set out {}
    foreach l [list [dict get [::mxi::member] devices] [c matrix devices -mxid $::mxg::BOB]] {
        foreach d $l { if {[dict get $d device_id] eq $dev} { lappend out [dict get $d trust] } }
    }
    return $out
}

foreach mxi_how {compared old} {
    test matrix-identity-what-counts-no-more-does-not-read-as-verified-$mxi_how \
        {bob's phone and laptop, the phone verified by itself, go under a new identity: neither reads as verified, nor after it is accepted; the chat's word is `unverified`. The phone verified since reads so while bob is `changed` still, and a message that failed goes to it when sent again} \
        {*}$::mxi::common -body {
            ::mxg::up c
            ::mxi::verified
            ::mxi::alone $mxi_how BOBPHONEAA
            set word { list [::mxi::trusts BOBPHONEAA] [::mxi::trusts BOBLAPTOPB] [dict get [c matrix entryOf $::mxg::BOBJID] trust] }
            set out [list [eval $word]]
            set xs [::mxi::sign]
            ::mxi::seen
            ::mxi::say "two"
            lappend out [eval $word] [lindex [::mxi::newest] 2]
            ::mxi::alone compared BOBPHONEAA
            lappend out [eval $word] [::mxi::identity]
            c message resend -chat $::mxg::BOBJID -id [row_id_of c $::mxg::BOBJID \
                [dict get [lindex [::mxg::rows c $::mxg::BOBJID] end] timestamp]]
            ::mxg::pump
            lappend out [lrange [::mxi::newest] 0 1] [::mxi::reads BOBPHONEAA]
            ::mxi::accept
            lappend out [eval $word]
        } -result {{{verified verified} {verified verified} verified} {{unverified unverified} {unverified unverified} unverified} identity_changed {{verified verified} {unverified unverified} mixed} changed {two {}} 1 {{unverified unverified} {unverified unverified} unverified}}
}

test matrix-identity-no-master-key-where-one-was-verified \
    {bob, verified, whose master key is gone from his node stays verified by the one held, and a new device of his gets nothing. Where this device never saw one and another of ours verified one he is `changed` with master_key "", which is accepted as ""; another key later is a change again} \
    {*}$::mxi::common -body {
        ::mxg::up c
        ::mxi::say "one"
        set out [list [dict get [::mxi::member] master_key]]
        set ts [clock microseconds]
        ::mxg::remote c verified matrix-verified/$::mxg::BOB "{\"master\":\"OLDMASTERKEY\"}" $ts
        ::mxg::pump
        lappend out [::mxi::identity]
        ::mxi::say "two"
        lappend out [::mxi::newest] [::mxi::accept AAAA]
        c matrix accept_identity -mxid $::mxg::BOB -master_key ""
        ::mxi::say "three"
        lappend out [::mxi::identity] [lrange [::mxi::newest] 0 1] [::mxi::reads BOBPHONEAA]
        set xs [::mxi::sign]
        ::mxi::seen
        ::mxi::say "four"
        lappend out [::mxi::identity] [::mxi::newest]
        ::mxg::remote c verified matrix-verified/$::mxg::BOB "{\"master\":\"[::mxi::master $xs]\"}" [expr {$ts + 9000000}]
        ::mxg::pump
        lappend out [::mxi::identity]
        dict unset ::mxg::Xsign $::mxg::BOB
        ::mxi::device BOBNEWDEVX
        ::mxi::seen
        ::mxi::say "five"
        lappend out [::mxi::identity] [expr {[dict get [::mxi::member] master_key] eq [::mxi::master $xs]}] [::mxi::keys]
    } -result {{} changed {two failed identity_changed} {MATRIX KEY_MISMATCH} unverified {three {}} 1 changed {four failed identity_changed} verified verified 1 0}

test matrix-identity-somebody-without-devices-is-no-reader \
    {a changed bob and a bot with no device are all there is in the room: the line fails and does not go out as sent} \
    {*}$::mxi::common -body {
        ::mxg::up c
        ::mxi::verified
        set r [::mxg::roomOfJid $::mxg::BOBJID]
        dict set ::mxg::Rooms $r members @bot:matrix.org join
        c matrix Put room/$r [dict replace [c matrix Get room/$r] members \
            [dict merge [dict get [c matrix Get room/$r] members] {@bot:matrix.org join}]]
        ::mxi::replace
        ::mxi::seen
        set n [::mxi::out]
        ::mxi::say "two"
        list [::mxi::newest] [expr {[::mxi::out] - $n}] [::mxi::keys]
    } -result {{two failed identity_changed} 0 0}

# A verification with a changed bob in a room of three: what his NEW device asks
# for and the user leaves, until it runs out.
proc ::mxi::room3 {} {
    ::mxi::carol
    set ::mxi::Rjid !room%matrix.org@mx.example
    set ::mxi::Room [::mxg::newRoom $::mxi::Rjid 0 1 [dict create $::mxg::ME join $::mxg::BOB join @carol:matrix.org join]]
    ::mxi::verified
    c emit muc <Joined> -jid $::mxi::Rjid -nick juliet
    ::mxg::pump
}
proc ::mxi::put {} {
    c matrix Enqueue $::mxi::Rjid?join [dict create kind event oid [clock microseconds] type m.room.message \
        content [::mxg::M jobj msgtype [::mxg::M jstr m.text] body [::mxg::M jstr x]]]
    ::mxg::pump
}
proc ::mxi::asks {dev} {
    set g [::mxg::peer::outbound $dev $::mxi::Room]
    set ct [::tacky::olm group encrypt $g [encoding convertto utf-8 [::mxg::M megolm_wrap $::mxi::Room m.room.message [::mxg::M jobj \
        msgtype [::mxg::M jstr m.key.verification.request] body [::mxg::M jstr v] from_device [::mxg::M jstr $dev] \
        to [::mxg::M jstr $::mxg::ME] methods [::mxg::M jarr [::mxg::M jstr m.sas.v1]]]]]]
    set ev [::mxg::M megolm_event [dict get [::mxg::peer::id $dev] curve25519] $dev [::tacky::olm group id $g] $ct]
    ::mxg::pump
    c matrix decryptRoom $::mxi::Rjid [j message -type groupchat -from $::mxi::Rjid/bob:matrix.org -to [::mxg::full c] -id g1 {
        j body -body e
        j event -ns $::mxg::NS -type m.room.encrypted -id \$req1 -room $::mxi::Room -sender $::mxg::BOB -ts 1761390000000 -body [::mxg::M jtext $ev]
    }]
    ::mxg::pump
}

foreach mxi_back {0 1} {
    test matrix-identity-a-verification-has-a-session-of-its-own-$mxi_back \
        {in a room of bob, changed, and carol his new device asks to be verified; the request runs out and our cancel, sealed for it, goes under a session no line goes under, whether its key came back as an error or not: the lines after it, the room's session unchanged, are not for that device} \
        {*}$::mxi::common -body {
            ::mxg::up c
            ::mxi::room3
            ::mxi::replace
            ::mxi::seen
            ::mxi::put
            set sid [dict get [c matrix Get megolm_out/$::mxi::Room] sid]
            set out [list [::mxi::keys]]
            ::mxi::asks BOBNEWDEVX
            lappend out [dict get [::mxg::last matrix <Sas>] -stage]
            ::c.matrix.verification minute [expr {[clock milliseconds] + 700000}]
            ::mxg::pump
            lappend out [dict get [::mxg::last matrix <Sas>] -stage] [::mxi::keys] [::mxi::reads]
            if {$mxi_back} { ::mxi::bounce BOBNEWDEVX }
            ::mxi::put
            ::mxi::put
            lappend out [::mxi::identity] [::mxi::reads] [expr {[dict get [c matrix Get megolm_out/$::mxi::Room] sid] eq $sid}]
        } -result {0 requested cancelled 1 1 changed 0 1}
}

test matrix-identity-a-bounced-device-is-still-one-that-had-the-key \
    {a changed bob asked to verify, his two new devices given the key of the request; one is said to have got none (an error comes back), the other is verified: the next line is for that one alone} \
    {*}$::mxi::common -body {
        ::mxg::up c
        ::mxi::verified
        ::mxi::replace
        ::mxi::device EVILDEVICE
        ::mxi::seen
        c matrix verify_user -mxid $::mxg::BOB
        ::mxg::pump
        set out [list [::mxi::keys EVILDEVICE]]
        ::mxi::bounce EVILDEVICE
        ::mxi::alone compared BOBNEWDEVX
        ::mxi::say "secret"
        lappend out [lrange [::mxi::newest] 0 1] [::mxi::reads] [::mxi::reads EVILDEVICE]
    } -result {1 {secret {}} 1 0}

test matrix-identity-a-bounced-device-blocked-later-ends-the-session \
    {bob, never verified: his phone has the key of the room, an error says it did not, then it is blocked: the next line goes under another session, which it has not; without the blocking it is given the key again} \
    {*}$::mxi::common -body {
        ::mxg::up c
        ::mxi::sign
        ::mxi::say "one"
        set n [::mxi::keys BOBPHONEAA]
        ::mxi::bounce BOBPHONEAA
        ::mxi::say "two"
        set out [list $n [expr {[::mxi::keys BOBPHONEAA] - $n}]]
        ::mxi::bounce BOBPHONEAA
        c matrix trust -mxid $::mxg::BOB -device BOBPHONEAA -trust blocked
        ::mxi::say "three"
        lappend out [::mxi::reads BOBPHONEAA] [::mxi::reads BOBLAPTOPB]
    } -result {1 1 0 1}

test matrix-identity-a-silent-node-holds-a-line-for-a-moment-alone \
    {a new session and bob's node does not answer. Never verified: the line goes after READ_WAIT_MS to the devices known, the next at once. Verified: it waits for the read} \
    {*}$::mxi::common -body {
        set keep $::tacky::xmpp::client::matrix::READ_WAIT_MS
        set ::tacky::xmpp::client::matrix::READ_WAIT_MS 40
        ::mxg::up c
        set xs [::mxi::sign]
        ::mxi::say "one"
        ::mxi::drop
        ::mxi::back
        lappend ::mxg::Silent pubsub
        set n [::mxi::out]
        c message send -chat $::mxg::BOBJID -body "two"
        ::mxg::pump
        after 80
        ::mxg::pump
        set out [list [lrange [::mxi::newest] 0 1] [expr {[::mxi::out] - $n}]]
        ::mxi::say "at once"
        lappend out [lrange [::mxi::newest] 0 1]
        c matrix Put xsign_verified/$::mxg::BOB [dict create master [::mxi::master $xs] signed "" ts 5]
        c matrix Put user/$::mxg::BOB [dict replace [c matrix Get user/$::mxg::BOB] verified 1]
        ::mxi::drop
        ::mxi::back
        c message send -chat $::mxg::BOBJID -body "three"
        ::mxg::pump
        after 80
        ::mxg::pump
        lappend out [lrange [::mxi::newest] 0 1] [expr {[::mxi::out] - $n}]
    } -cleanup {
        set ::tacky::xmpp::client::matrix::READ_WAIT_MS $keep
        eval [dict get $::mxi::common -cleanup]
    } -result {{two {}} 1 {{at once} {}} {three pending} 2}

# ---- a second review ----------------------------------------------------------------

# Bob's phone verified by itself (HOW), then his devices replaced by BOBNEWDEVX
# under the master key he had.
proc ::mxi::reinstalled {{how hand}} {
    set xs [::mxi::sign]
    ::mxi::say "one"
    ::mxi::alone $how BOBPHONEAA
    dict set ::mxg::Devices $::mxg::BOB [dict create]
    ::mxi::device BOBNEWDEVX
    dict set ::mxg::Devices $::mxg::BOB BOBNEWDEVX [::mxg::M sign_device_keys $xs $::mxg::BOB [dict get $::mxg::Devices $::mxg::BOB BOBNEWDEVX]]
    ::mxi::seen
    return $xs
}

foreach {mxi_how mxi_back} {hand user compared user bound omemo} {
    test matrix-identity-a-verification-taken-back-after-the-device-came-back-$mxi_how \
        {bob's phone, verified by itself, leaves his node and comes back; then its verification is taken back (by the user, or by its OMEMO device): nothing of him is verified, so every device of his gets the next line and nothing waits} \
        {*}$::mxi::common -body {
            ::mxg::up c
            ::mxi::sign
            ::mxi::say "one"
            ::mxi::alone $mxi_how BOBPHONEAA
            set keep $::mxg::Devices
            dict set ::mxg::Devices $::mxg::BOB [dict create]
            ::mxi::seen
            set ::mxg::Devices $keep
            ::mxi::seen
            set out [list [::mxi::trusts BOBPHONEAA] [::mxi::attention]]
            if {$mxi_back eq "user"} {
                c matrix trust -mxid $::mxg::BOB -device BOBPHONEAA -trust unverified
            } else {
                c.matrix.devicetrust SetTrust $::mxg::BOB BOBPHONEAA unverified ""
            }
            ::mxi::say "two"
            lappend out [::mxi::newest] [::mxi::reads BOBPHONEAA] [::mxi::reads BOBLAPTOPB] [::mxi::attention]
        } -result {{verified verified} 1 {two {} {}} 1 1 0}
}

test matrix-identity-unblocking-a-device-takes-no-verification-back \
    {bob's verified phone is gone; his new device is blocked and then unblocked: it was never verified, so it gets no key still, and the line fails} \
    {*}$::mxi::common -body {
        ::mxg::up c
        ::mxi::reinstalled
        c matrix trust -mxid $::mxg::BOB -device BOBNEWDEVX -trust blocked
        c matrix trust -mxid $::mxg::BOB -device BOBNEWDEVX -trust unverified
        ::mxi::say "two"
        list [::mxi::newest] [::mxi::keys]
    } -result {{two failed matrix} 0}

test matrix-identity-changes-of-lines-that-nobody-could-read \
    {an edit, a reaction and a call's event in a chat where no device of bob's is trusted: taken back and told with `matrix`, whoever made the call hears why, nothing goes} \
    {*}$::mxi::common -body {
        ::mxg::up c
        ::mxi::reinstalled
        set id [row_id_of c $::mxg::BOBJID [dict get [lindex [::mxg::rows c $::mxg::BOBJID] end] timestamp]]
        set n [::mxi::out]
        c message edit -chat $::mxg::BOBJID -id $id -body "changed"
        ::mxg::pump
        c message react -chat $::mxg::BOBJID -id $id -emoji 👍
        ::mxg::pump
        set ::mxi::Shut {}
        c matrixgateway SendEvent $::mxg::BOBJID m.call.invite [::mxg::M jobj call_id [::mxg::M jstr c1]] {lappend ::mxi::Shut}
        ::mxg::pump
        list [lmap e [::mxg::events message <EditRefused>] { list [dict get $e -change] [dict get $e -condition] }] \
            [dict get [lindex [::mxg::rows c $::mxg::BOBJID] end] body] $::mxi::Shut [expr {[::mxi::out] - $n}] [::mxi::keys]
    } -result {{{edit matrix} {reaction matrix}} one {{no device of @bob:matrix.org is trusted; verify or trust one, then send again}} 0 0}

test matrix-identity-a-room-where-others-read-goes-on \
    {a room of carol and bob, none of whose devices is trusted: the line goes, carol gets its key, bob's device none, told <KeyWithheld>} \
    {*}$::mxi::common -body {
        ::mxg::up c
        ::mxi::room3
        set xs [::mxi::sign]
        ::mxi::seen
        ::mxi::accept
        ::mxi::alone compared {BOBPHONEAA BOBLAPTOPB}
        dict set ::mxg::Devices $::mxg::BOB [dict create]
        ::mxi::device BOBNEWDEVX
        ::mxi::seen
        set ::_emitted {}
        set n [::mxi::out]
        set carol [::mxi::sealedTo @carol:matrix.org]
        ::mxi::put
        list [::mxi::identity] [expr {[::mxi::out] - $n}] [expr {[::mxi::sealedTo @carol:matrix.org] - $carol}] [::mxi::keys] \
            [lmap e [::mxg::events matrix <KeyWithheld>] { list [dict get $e -mxid] [dict get $e -devices] }]
    } -result {unverified 1 1 0 {{@bob:matrix.org BOBNEWDEVX}}}

test matrix-identity-verified-from-the-chat-where-no-device-is-trusted \
    {bob, not changed, whose one trusted device is gone, is verified from the chat: the request reaches his new device, a line written meanwhile fails, and after the SAS that line, sent again, is read there; no line goes under the verification's session} \
    {*}$::mxi::common -body {
        ::mxg::up c
        set xs [::mxi::reinstalled]
        set room [::mxg::roomOfJid $::mxg::BOBJID]
        ::mxi::answers BOBNEWDEVX [::mxi::master $xs]
        set s [c matrix verify_user -mxid $::mxg::BOB]
        ::mxg::pump
        ::mxi::turn $room
        set out [list [dict get [::mxg::last matrix <Sas>] -stage]]
        ::mxi::say "meanwhile"
        lappend out [::mxi::newest]
        c matrix sas_match -txn [dict get $s txn]
        ::mxg::pump
        ::mxi::step $room [::mxg::M sas mac $::mxi::B $::mxi::Keys \
            [dict create ed25519:[::mxg::devOf c] [dict get [c matrix own_keys] ed25519]]]
        ::mxg::pump
        ::mxi::turn $room
        lappend out [dict get [::mxg::last matrix <Sas>] -stage] [::mxi::identity]
        ::mxi::again
        lappend out [lrange [::mxi::newest] 0 1] [::mxi::reads] \
            [expr {[dict get [c matrix Get megolm_out/$room] sid] ne [dict get [c matrix Get megolm_sas/$room] sid]}]
    } -result {keys {meanwhile failed matrix} done verified {meanwhile {}} 1 1}

test matrix-identity-a-break-between-the-slices-of-a-key \
    {bob's two devices are given the key one a turn, and the stream ends after the first: his phone has the key and is on the session's list though nobody heard that it went, so once the laptop alone is trusted the line goes under another session, which the phone cannot read} \
    {*}$::mxi::common -body {
        set keep $::tacky::xmpp::client::matrix::OLM_SLICE
        ::mxg::up c
        ::mxi::sign
        ::mxi::say "one"
        set k megolm_out/[::mxg::roomOfJid $::mxg::BOBJID]
        c matrix Put $k [dict replace [c matrix Get $k] members_changed 1]
        set ::tacky::xmpp::client::matrix::OLM_SLICE 1
        set sealed { lsearch -all -inline [c conn get_written] *m.room.encrypted* }
        c message send -chat $::mxg::BOBJID -body "two"
        for {set i 0} {$i < 50 && ![llength [eval $sealed]]} {incr i} { update idletasks }
        set sid [dict get [c matrix Get $k] sid]
        set out [llength [eval $sealed]]
        c conn fire_disconnect gone
        ::mxg::pump
        lappend out [dict exists $::mxg::peer::In "BOBPHONEAA $sid"] [lindex [::mxi::newest] 1]
        ::mxi::alone hand BOBLAPTOPB
        ::mxi::back
        lappend out [::mxi::newest] [::mxi::reads BOBPHONEAA] [::mxi::reads BOBLAPTOPB]
    } -cleanup {
        set ::tacky::xmpp::client::matrix::OLM_SLICE $keep
        eval [dict get $::mxi::common -cleanup]
    } -result {1 1 pending {two {} {}} 0 1}

test matrix-identity-a-retraction-that-nobody-could-read \
    {between XMPP accounts, where a retraction is sealed as a line is: none of romeo's devices is trusted, one that is gone was verified; the retraction is told with `matrix` and does not go} \
    {*}[::mgx::makeEnv] -body {
        ::mgx::up {c d}
        ::mgx::on c
        ::mgx::on d
        set ts [c message send -chat $::mgx::ROMEO -body "one"]
        ::mgx::pump
        set his user/[::mgx::mxid d]
        c matrix Put $his [dict replace [c matrix Get $his] under [dict get [c matrix Get $his] master]]
        set ::_emitted {}
        set n [llength [::mgx::wrote c event $::mgx::NS]]
        c message retract -chat $::mgx::ROMEO -id [row_id_of c $::mgx::ROMEO $ts]
        ::mgx::pump
        list [lmap e [::mxg::events message <EditRefused>] { list [dict get $e -change] [dict get $e -condition] [dict get $e -error] }] \
            [expr {[llength [::mgx::wrote c event $::mgx::NS]] - $n}] [dict get [lindex [::mgx::rows d $::mgx::JULIET] end] retracted]
    } -result [list [list [list retract matrix "no device of @romeo:montague.lit is trusted; verify or trust one, then send again"]] 0 0]

# Encrypted or not at all (test_sealed_only.tcl) says not_encrypted of a room in
# the clear; of an encrypted one the word is this suite's.
test matrix-identity-and-encrypted-or-not-at-all \
    {a line and a correction with require_encryption: to bob, whose identity changed, they say identity_changed, sent again too; in carol's chat, whose room turns out in the clear, not_encrypted; nothing of either goes} \
    {*}$::mxi::common -body {
        ::mxg::up c
        ::mxi::verified
        set ts [c message send -chat $::mxg::BOBJID -body "one"]
        ::mxg::pump
        set id [row_id_of c $::mxg::BOBJID $ts]
        ::mxi::replace
        ::mxg::devicesChanged
        ::mxg::pump
        set n [::mxi::out]
        set out {}
        set carol carol%matrix.org@$::mxg::GW
        ::mxg::newRoom $carol 1 0 [dict create $::mxg::ME join @carol:matrix.org join]
        set old [c message send -chat $carol -body "old"]
        foreach {chat line} [list $carol [row_id_of c $carol $old] $::mxg::BOBJID $id] {
            set ::_emitted {}
            c message edit -chat $chat -id $line -body "changed" -require_encryption 1
            set ts [c message send -chat $chat -body "two" -require_encryption 1]
            set two [row_id_of c $chat $ts]
            ::mxg::pump
            lappend out [lindex [::mxg::field c $chat fail_reason] end] \
                [lmap e [::mxg::events message <EditRefused>] { dict get $e -condition }]
            c message retry -chat $chat -id $two
            ::mxg::pump
            lappend out [lindex [::mxg::field c $chat fail_reason] end]
        }
        lappend out [expr {[::mxi::out] - $n}]
    } -result {not_encrypted not_encrypted not_encrypted identity_changed identity_changed identity_changed 0}

cleanupTests
