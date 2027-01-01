# OMEMO-verified DTLS in tacky_calls (the file header of calls.tcl, "OMEMO-
# verified DTLS"): the device announced in JMI, the fingerprint sealed on the
# way out and opened on the way in, the badge event, and the fail-closed
# paths. Real ratchets on both ends: juliet is a tacky_client with the real
# omemo module over a fake PEP server (tacky::omemoharness, as
# test_omemo_client.tcl uses it), and romeo is an omemo_test_peer -- another
# client's device on the same ratchet -- so what juliet seals, romeo opens with
# his own keys and nothing of hers. The media is tacky::mockrtc, so the SDP
# that reaches the backend can be read back.
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::callshelpers
package require tacky::mockrtc
package require tacky::omemoharness

namespace eval ::test::callsomemo {
    variable JBARE  juliet@capulet.lit
    variable JFULL  juliet@capulet.lit/balcony
    variable ROMEO  romeo@montague.lit
    variable RFULL  romeo@montague.lit/garden
    variable RDEV   4242
    variable NS     http://gultsch.de/xmpp/drafts/omemo/dlts-srtp-verification
    variable NS_DTLS urn:xmpp:jingle:apps:dtls:0
    variable NS_JMI urn:xmpp:jingle-message:0
    variable seq 0
}

# libdatachannel's offer and answer, as the media suite has them, each with
# a fingerprint of its own so the two directions cannot be confused.
set ::test::callsomemo::OFFER "v=0\r\no=- 1 1 IN IP4 0.0.0.0\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=rtpmap:111 opus/48000/2\r\na=ice-ufrag:abc\r\na=ice-pwd:xyzxyzxyzxyz\r\na=fingerprint:sha-256 AA:BB:CC\r\na=setup:actpass\r\na=mid:audio\r\na=sendrecv\r\n"
set ::test::callsomemo::ANSWER "v=0\r\no=- 1 1 IN IP4 0.0.0.0\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=rtpmap:111 opus/48000/2\r\na=ice-ufrag:def\r\na=ice-pwd:defdefdefdef\r\na=fingerprint:sha-256 DD:EE:FF\r\na=setup:active\r\na=mid:audio\r\na=sendrecv\r\n"

# The fake server asks a client for what it wrote and feeds it replies; a real
# client keeps both on its connection (test_omemo_client.tcl has the same).
tacky::type calls_omemo_probe {
    option -client -default ""
    method written {} { return [$options(-client) conn get_written] }
    method feed {stanza} { $options(-client) conn feed $stanza }
    method clear {} { $options(-client) conn clear }
}

mockrtc::install

set ::test::callsomemo::env [tacky_env -mock conn -capture-emit 1 \
    -backend-client {-host capulet.lit -port 5222
                  -username juliet -password pass -resource balcony
                  -owner ::tacky} \
    -extra-setup {
        calls_plain_domains montague.lit
        mockrtc::reset
        omemo_fake_server create srv
        calls_omemo_probe create probe -client c
        set ::R [omemo_peer $::test::callsomemo::ROMEO $::test::callsomemo::RDEV]
        # A description waiting for keys retries every step; in a test the
        # fetch it waits for is answered by `settle` within the same
        # millisecond, so the step is shortened rather than slept through.
        set ::test::callsomemo::step $::tacky_calls::KEY_WAIT_STEP_MS
        set ::tacky_calls::KEY_WAIT_STEP_MS 1
    } -extra-cleanup {
        set ::tacky_calls::KEY_WAIT_STEP_MS $::test::callsomemo::step
        catch {$::R destroy}
        unset -nocomplain ::R
        catch {$::R777 destroy}
        unset -nocomplain ::R777
        catch {probe destroy}
        catch {srv destroy}
    }]

# -- Helpers --

proc ::test::callsomemo::up {} {
    variable JFULL
    c conn configure -bound-jid $JFULL
    c conn fire_ready 0
    settle
}

# Answer everything juliet wrote and let timers run, until a round answers
# nothing and no description is still waiting for its keys.
proc ::test::callsomemo::settle {} {
    variable JBARE
    for {set i 0} {$i < 40} {incr i} {
        after 2
        update
        if {[srv answer probe $JBARE] == 0 && ![llength [tacky::clock after info]]} return
    }
}

# Romeo publishes a device list and a bundle, like any client would.
proc ::test::callsomemo::romeoOffers {} {
    variable ROMEO; variable RDEV
    srv put $ROMEO [::xmpp::client::omemo::devicesNode legacy] current \
        [::xmpp::client::omemo::deviceListToNode legacy [list $RDEV]]
    srv put $ROMEO [::xmpp::client::omemo::bundlesNode legacy $RDEV] current \
        [::xmpp::client::omemo::bundleToNode [$::R bundle legacy]]
}

# Romeo learns juliet's keys from what she published.
proc ::test::callsomemo::romeoLearnsJuliet {} {
    variable JBARE; variable ROMEO; variable RDEV
    set dev [c omemo device_id]
    $::R set_device_list $JBARE legacy [list $dev]
    $::R set_device_list $ROMEO legacy [list $RDEV]
    set bundle [srv item $JBARE [::xmpp::client::omemo::bundlesNode legacy $dev] current]
    if {$bundle eq ""} { error "juliet published no legacy bundle" }
    $::R set_bundle $JBARE $dev [::xmpp::client::omemo::bundleFromNode $bundle legacy]
}

# Romeo seals a fingerprint for juliet: the <encrypted/> another client
# would put inside its <fingerprint xmlns=NS>.
proc ::test::callsomemo::romeoSeals {text} {
    variable JBARE
    set r [$::R encrypt legacy [list $JBARE] [encoding convertto utf-8 $text]]
    if {[dict get $r status] ne "ok"} { error "romeo cannot encrypt: $r" }
    return [::xmpp::client::omemo::encToNode [dict get $r enc]]
}

# Romeo opens what juliet sealed.
proc ::test::callsomemo::romeoOpens {enc} {
    variable JBARE
    set d [$::R decrypt $JBARE [::xmpp::client::omemo::encFromNode $enc]]
    if {[dict get $d status] ne "ok"} { return "refused: [dict get $d status]" }
    return [encoding convertfrom utf-8 [dict get $d plaintext]]
}

# What a server in the middle could do to a sealed fingerprint short of
# forging it: the <encrypted/> with every <key/> taken out of its header, so
# there is nothing for our device to open it with.
proc ::test::callsomemo::withoutKeys {enc} {
    set kids {}
    foreach k [dict get $enc children] {
        if {[dict get $k tag] eq "header"} {
            set hk {}
            foreach h [dict get $k children] {
                if {[dict get $h tag] ne "key"} { lappend hk $h }
            }
            dict set k children $hk
        }
        lappend kids $k
    }
    dict set enc children $kids
    return $enc
}

# A JMI message from romeo's phone, with or without his device announced.
proc ::test::callsomemo::jmi {action sid {device ""}} {
    variable RFULL; variable JFULL; variable NS; variable NS_JMI
    return [j message -from $RFULL -to $JFULL -type chat {
        j $action -ns $NS_JMI -id $sid {
            if {$action eq "propose"} {
                j description -ns urn:xmpp:jingle:apps:rtp:1 -media audio
            }
            if {$device ne ""} { j device -ns $NS -id $device }
        }
    }]
}

# Romeo's session-initiate or session-accept, with the fingerprint given as
# a list of the children the transport carries.
proc ::test::callsomemo::session {action sid fingerprints} {
    variable RFULL; variable JFULL
    return [j iq -type set -from $RFULL -to $JFULL -id s[incr ::test::callsomemo::seq] {
        j jingle -ns urn:xmpp:jingle:1 -action $action -sid $sid {
            j content -creator initiator -name audio -senders both {
                j description -ns urn:xmpp:jingle:apps:rtp:1 -media audio {
                    j payload-type -id 111 -name opus -clockrate 48000 -channels 2
                }
                j transport -ns urn:xmpp:jingle:transports:ice-udp:1 \
                    -ufrag abc -pwd xyzxyzxyzxyz {
                    foreach fp $fingerprints { j #as-is $fp }
                }
            }
        }
    }]
}

proc ::test::callsomemo::plainFp {body {setup actpass}} {
    variable NS_DTLS
    return [j fingerprint -ns $NS_DTLS -hash sha-256 -setup $setup -body $body]
}

proc ::test::callsomemo::sealedFp {enc {setup actpass}} {
    variable NS
    return [j fingerprint -ns $NS -hash sha-256 -setup $setup { j #as-is $enc }]
}

# The XEP-0215 request the module makes before it stands up a pc, answered
# with no servers.
proc ::test::callsomemo::answerExtdisco {} {
    variable JFULL
    set id ""
    foreach w [c conn get_written] {
        if {[dict get $w tag] ne "iq"} continue
        set child [lindex [dict get $w children] 0]
        if {$child ne "" && [dict get $child tag] eq "services"} {
            set id [xsearch $w -get @id]
        }
    }
    if {$id eq ""} { error "no extdisco request was written" }
    c conn feed [j iq -type result -from capulet.lit -to $JFULL -id $id {
        j services -ns urn:xmpp:extdisco:2
    }]
}

# The last jingle IQ juliet wrote, or "".
proc ::test::callsomemo::jingleSent {{action *}} {
    set found ""
    foreach w [c conn get_written] {
        set jg [xsearch $w jingle -ns urn:xmpp:jingle:1 -get node]
        if {$jg ne "" && [string match $action [xsearch $jg -get @action]]} {
            set found $jg
        }
    }
    return $found
}

proc ::test::callsomemo::transportOf {jingle} {
    return [xsearch $jingle content transport \
        -ns urn:xmpp:jingle:transports:ice-udp:1 -get node]
}

proc ::test::callsomemo::pc {sid} {
    return [dict get [dict get [calls_state] $sid] pc]
}

# The device each JMI message ACTION we wrote names, "" for none.
proc ::test::callsomemo::openings {action} {
    variable NS; variable NS_JMI
    set out {}
    foreach w [c conn get_written] {
        if {[xsearch $w $action -ns $NS_JMI -get node] eq ""} continue
        lappend out [xsearch $w $action device -ns $NS -get @id]
    }
    return $out
}

# The remote description the backend was handed for a pc.
proc ::test::callsomemo::remoteSdp {} {
    set out ""
    foreach args [mockrtc::calls set-remote-description] {
        set out [dict get [lrange $args 1 end] -sdp]
    }
    return $out
}

proc ::test::callsomemo::eventsNamed {name} {
    set out {}
    foreach e [calls_events] {
        if {[lindex $e 0] eq $name} { lappend out [lrange $e 1 end] }
    }
    return $out
}

# Caller: juliet rings romeo, romeo proceeds (announcing his device unless
# told not to), ICE servers come back, the offer is generated.
proc ::test::callsomemo::juliet_calls {{announce 1}} {
    variable ROMEO; variable RDEV; variable OFFER
    set sid [c.calls start -to $ROMEO]
    c conn feed [jmi proceed $sid [expr {$announce ? $RDEV : ""}]]
    answerExtdisco
    mockrtc::fire [pc $sid] localDescription sdp $OFFER sdpType offer
    settle
    return $sid
}

# Callee: romeo rings juliet announcing his device, she accepts, and his
# session-initiate with the given fingerprint children lands.
proc ::test::callsomemo::romeo_calls {sid fingerprints {announce 1}} {
    variable RDEV
    c conn feed [jmi propose $sid [expr {$announce ? $RDEV : ""}]]
    settle
    c.calls accept -sid $sid
    c conn feed [session session-initiate $sid $fingerprints]
    catch {answerExtdisco}
    settle
}

# -- Announcing --

test calls-omemo-propose-announces-device {a propose carries our OMEMO device once the identity is up} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        c.calls start -to $::test::callsomemo::ROMEO
        set m [calls_last_written]
        list [xsearch $m propose device -ns $::test::callsomemo::NS -get @id] \
             [c omemo device_id]
    } -match regexp -result {^([1-9][0-9]*) \1$}

test calls-omemo-proceed-announces-device {a proceed carries our OMEMO device} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        c conn feed [::test::callsomemo::jmi propose tk-a1 $::test::callsomemo::RDEV]
        c conn clear
        c.calls accept -sid tk-a1
        set m [calls_last_written]
        list [xsearch $m proceed -ns $::test::callsomemo::NS_JMI -get @id] \
             [expr {[xsearch $m proceed device -ns $::test::callsomemo::NS -get @id]
                    eq [c omemo device_id]}]
    } -result {tk-a1 1}

# A fresh stream reads our own device list anew, and what a call opens with
# names a device of ours only when that list does: a call answered or placed in
# that moment (a phone changing networks, the app opened by a push) went out
# with none, the peer sealed nothing for us or got an answer it had to refuse,
# and the call ended with security-error.
proc ::test::callsomemo::again {} {
    c conn clear
    c conn fire_ready 0
}

test calls-omemo-a-call-answered-as-the-stream-comes-up-waits-for-our-list {the call rings on over a fresh stream and is accepted before our device list is read: the proceed goes once it is, with our device, once} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        c conn feed [::test::callsomemo::jmi propose tk-w1 $::test::callsomemo::RDEV]
        ::test::callsomemo::again
        c.calls accept -sid tk-w1
        set early [llength [::test::callsomemo::openings proceed]]
        ::test::callsomemo::settle
        list $early [expr {[::test::callsomemo::openings proceed] eq [list [c omemo device_id]]}] \
            [dict get [calls_state] tk-w1 state]
    } -result {0 1 proceeded}

test calls-omemo-a-call-placed-as-the-stream-comes-up-waits-for-our-list {the same for a call we place: its propose names our device} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        ::test::callsomemo::again
        c.calls start -to $::test::callsomemo::ROMEO
        set early [llength [::test::callsomemo::openings propose]]
        ::test::callsomemo::settle
        list $early [expr {[::test::callsomemo::openings propose] eq [list [c omemo device_id]]}]
    } -result {0 1}

test calls-omemo-the-wait-for-our-list-ends {a server that never answers for our list: the proceed goes without a device at the wait's end, the offer that comes unsealed is refused, and the host is told why the call ended} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        c conn feed [::test::callsomemo::jmi propose tk-w2 $::test::callsomemo::RDEV]
        ::test::callsomemo::again
        set was $::tacky_calls::OWN_LIST_WAIT_MS
        set ::tacky_calls::OWN_LIST_WAIT_MS 30
        try {
            c.calls accept -sid tk-w2
            set early [llength [::test::callsomemo::openings proceed]]
            after 150 {set ::waited 1}; vwait ::waited
        } finally { set ::tacky_calls::OWN_LIST_WAIT_MS $was }
        lappend early [::test::callsomemo::openings proceed]
        c conn feed [::test::callsomemo::session session-initiate tk-w2 \
            [list [::test::callsomemo::plainFp AA:BB:CC]]]
        update
        set end [lindex [calls_events] end]
        lappend early [lindex $end 0] [dict getdef [lrange $end 1 end] -reason ""] [calls_state]
    } -result {0 {{}} <Failed> {the server did not answer for our own OMEMO device list, so the call could not be encrypted} {}}

test calls-omemo-a-call-hung-up-while-its-answer-waits-is-declined {accepted, then hung up before the proceed went: a reject, no proceed, one end} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        c conn feed [::test::callsomemo::jmi propose tk-w3 $::test::callsomemo::RDEV]
        ::test::callsomemo::again
        c.calls accept -sid tk-w3
        c.calls hangup -sid tk-w3
        ::test::callsomemo::settle
        list [::test::callsomemo::openings proceed] [llength [::test::callsomemo::openings reject]] [calls_state]
    } -result {{} 1 {}}

# What another device of ours, or a new stream, does to a call whose answer
# waits so: {our JMI} {events} {state}.
proc ::test::callsomemo::sibling {action sid} {
    variable NS_JMI; variable JBARE
    c conn feed [j message -from $JBARE/phone -to $JBARE -type chat { j $action -ns $NS_JMI -id $sid }]
}
foreach {name what script want} {
    another-device-answers {another device of ours answers meanwhile: it is that one's call, and nothing of ours goes}
    { ::test::callsomemo::sibling proceed tk-w4 }
    {{} {{<Ended> other_device}} gone}

    another-device-accepts {the same in an <accept/>}
    { ::test::callsomemo::sibling accept tk-w4 }
    {{} {{<Ended> other_device}} gone}

    another-device-declines {another device of ours declines meanwhile}
    { ::test::callsomemo::sibling reject tk-w4 }
    {{} {{<Ended> declined}} gone}

    the-caller-gives-up {the caller takes the call back meanwhile}
    { c conn feed [::test::callsomemo::jmi retract tk-w4] }
    {{} {{<Ended> missed}} gone}

    a-new-stream {the stream is replaced meanwhile: the answer goes once the new one has our list, once, with our device}
    { ::test::callsomemo::again }
    {DEVICE {} proceeded}
} {
    test calls-omemo-an-answer-that-waits-$name $what {*}$::test::callsomemo::env \
        -body [string map [list @SCRIPT@ $script] {
            ::test::callsomemo::up
            c conn feed [::test::callsomemo::jmi propose tk-w4 $::test::callsomemo::RDEV]
            ::test::callsomemo::again
            c.calls accept -sid tk-w4
            set n [llength [calls_events]]
            @SCRIPT@
            ::test::callsomemo::settle
            list [string map [list [c omemo device_id] DEVICE] [::test::callsomemo::openings proceed]] \
                [lmap e [lrange [calls_events] $n end] { list [lindex $e 0] [dict getdef [lrange $e 1 end] -outcome ""] }] \
                [dict getdef [calls_state] tk-w4 state gone]
        }] -result $want
}

test calls-omemo-a-call-placed-that-waits-over-a-new-stream {a call placed whose propose waits, the stream replaced: it goes on, one propose, no retract} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        ::test::callsomemo::again
        set sid [c.calls start -to $::test::callsomemo::ROMEO]
        ::test::callsomemo::again
        ::test::callsomemo::settle
        list [expr {[::test::callsomemo::openings propose] eq [list [c omemo device_id]]}] \
            [::test::callsomemo::openings retract] [dict getdef [calls_state] $sid state gone]
    } -result {1 {} proposed}

test calls-omemo-a-call-placed-that-waits-hung-up {hung up before its propose went: over, and nothing on the wire of a call nobody heard of} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        ::test::callsomemo::again
        set sid [c.calls start -to $::test::callsomemo::ROMEO]
        c.calls hangup -sid $sid
        ::test::callsomemo::settle
        list [::test::callsomemo::openings propose] [::test::callsomemo::openings retract] [calls_state]
    } -result {{} {} {}}

test calls-omemo-a-call-answered-at-the-first-sign-in-waits-for-our-place-on-the-list {the list is read and our new device not on it yet: the proceed waits for that too} \
    {*}$::test::callsomemo::env -body {
        set node [::xmpp::client::omemo::devicesNode legacy]
        srv hold $node
        ::test::callsomemo::romeoOffers
        ::test::callsomemo::up
        c conn feed [::test::callsomemo::jmi propose tk-w5 $::test::callsomemo::RDEV]
        c.calls accept -sid tk-w5
        set early [list [expr {[c omemo device_id] != 0}] [llength [::test::callsomemo::openings proceed]]]
        srv unhold $node
        ::test::callsomemo::settle
        after 120 {set ::waited 1}; vwait ::waited
        lappend early [expr {[::test::callsomemo::openings proceed] eq [list [c omemo device_id]]}]
    } -result {1 0 1}

test calls-omemo-the-stream-down-while-an-answer-waits {the wait does not run out into a stream that is down: the answer goes over the next one} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        c conn feed [::test::callsomemo::jmi propose tk-w6 $::test::callsomemo::RDEV]
        ::test::callsomemo::again
        set was $::tacky_calls::OWN_LIST_WAIT_MS
        set ::tacky_calls::OWN_LIST_WAIT_MS 60
        try {
            c.calls accept -sid tk-w6
            c conn fire_state waiting
            after 200 {set ::waited 1}; vwait ::waited
            set down [llength [::test::callsomemo::openings proceed]]
        } finally { set ::tacky_calls::OWN_LIST_WAIT_MS $was }
        ::test::callsomemo::again
        ::test::callsomemo::settle
        list $down [expr {[::test::callsomemo::openings proceed] eq [list [c omemo device_id]]}]
    } -result {0 1}

test calls-omemo-nothing-announced-before-ready {no identity yet, no device in the propose} \
    {*}$::test::callsomemo::env -body {
        c.calls start -to $::test::callsomemo::ROMEO
        xsearch [calls_last_written] propose device -ns $::test::callsomemo::NS -get @id
    } -result {}

test calls-omemo-nothing-announced-before-the-list-is-out {an identity whose device list has not gone out yet is not announced, and is once it has} \
    {*}$::test::callsomemo::env -body {
        # The server sits on the list publish: the identity exists, its
        # bundle is out, and a peer fetching our list would find no device,
        # so it could seal nothing for one (the integration rig's
        # "no devices on romeo's device lists", 2026-10-07).
        set node [::xmpp::client::omemo::devicesNode legacy]
        srv hold $node
        ::test::callsomemo::up
        set before [list [expr {[c omemo device_id] != 0}] \
            [srv item $::test::callsomemo::JBARE $node current]]
        c.calls start -to $::test::callsomemo::ROMEO
        lappend before [xsearch [calls_last_written] propose device \
            -ns $::test::callsomemo::NS -get @id]
        srv unhold $node
        ::test::callsomemo::settle
        c.calls start -to $::test::callsomemo::ROMEO
        list {*}$before [expr {[xsearch [calls_last_written] propose device \
            -ns $::test::callsomemo::NS -get @id] == [c omemo device_id]}]
    } -result {1 {} {} 1}

test calls-omemo-nothing-announced-when-off {OMEMO switched off for the chat announces nothing} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        c omemo set_enabled -jid $::test::callsomemo::ROMEO -value 0
        c.calls start -to $::test::callsomemo::ROMEO
        xsearch [calls_last_written] propose device -ns $::test::callsomemo::NS -get @id
    } -result {}

test calls-omemo-feature-claimed {the draft's feature is in our caps} \
    {*}$::test::callsomemo::env -body {
        expr {$::test::callsomemo::NS in [xsearch [c caps BuildQueryNode] feature -gather @var]}
    } -result 1

# -- Caller: sealing the offer --

test calls-omemo-initiate-is-sealed {the initiate carries the fingerprint sealed, and nothing in the clear} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        ::test::callsomemo::romeoOffers
        set sid [::test::callsomemo::juliet_calls]
        set jg [::test::callsomemo::jingleSent session-initiate]
        set t [::test::callsomemo::transportOf $jg]
        set sealed [xsearch $t fingerprint -ns $::test::callsomemo::NS -get node]
        set plain  [xsearch $t fingerprint -ns $::test::callsomemo::NS_DTLS -get node]
        set enc [xsearch $sealed encrypted -get node]
        ::test::callsomemo::romeoLearnsJuliet
        list [xsearch $sealed -get @hash] [xsearch $sealed -get @setup] \
             [expr {$plain eq ""}] [dict get $enc ns] \
             [::test::callsomemo::romeoOpens $enc]
    } -result {sha-256 actpass 1 eu.siacs.conversations.axolotl AA:BB:CC}

test calls-omemo-initiate-waits-for-keys {an offer ready before the keys are is held, then sealed} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        ::test::callsomemo::romeoOffers
        set sid [c.calls start -to $::test::callsomemo::ROMEO]
        c conn feed [::test::callsomemo::jmi proceed $sid $::test::callsomemo::RDEV]
        ::test::callsomemo::answerExtdisco
        # Nothing has been answered yet: the fetches prepare_chat started are
        # still in the written pile when the offer arrives.
        mockrtc::fire [::test::callsomemo::pc $sid] localDescription \
            sdp $::test::callsomemo::OFFER sdpType offer
        set before [::test::callsomemo::jingleSent session-initiate]
        ::test::callsomemo::settle
        set after [::test::callsomemo::jingleSent session-initiate]
        list [expr {$before eq ""}] [expr {$after ne ""}] \
             [expr {[xsearch [::test::callsomemo::transportOf $after] fingerprint \
                         -ns $::test::callsomemo::NS -get node] ne ""}]
    } -result {1 1 1}

# A dozen more devices on romeo's list and a dozen on ours, all of whose
# bundles the server never answers for: what an account gathers over the
# years. His phone, $RDEV, is answered as it is asked for.
proc ::test::callsomemo::manyDevices {} {
    variable JBARE; variable ROMEO; variable RDEV
    set theirs {}
    set ours {}
    for {set i 1} {$i <= 12} {incr i} {
        lappend theirs [expr {6000 + $i}]
        lappend ours [expr {7000 + $i}]
    }
    foreach d [concat $theirs $ours] { srv mute [::xmpp::client::omemo::bundlesNode legacy $d] }
    srv put $ROMEO [::xmpp::client::omemo::devicesNode legacy] current \
        [::xmpp::client::omemo::deviceListToNode legacy [list $RDEV {*}$theirs]]
    srv put $JBARE [::xmpp::client::omemo::devicesNode legacy] current \
        [::xmpp::client::omemo::deviceListToNode legacy $ours]
}

# The devices whose keys a description's seals carry.
proc ::test::callsomemo::sealedFor {jingle} {
    variable NS
    lsort -unique [xsearch $jingle content transport fingerprint -ns $NS encrypted header key -gather @rid]
}

test calls-omemo-initiate-waits-for-the-device-that-answered-alone {both accounts with a dozen devices whose bundles never come: the offer goes as soon as the key of the device named in the proceed is in, sealed for that device and no other, and it opens it (#206)} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::romeoOffers
        ::test::callsomemo::manyDevices
        ::test::callsomemo::up
        set sid [::test::callsomemo::juliet_calls]
        set jg [::test::callsomemo::jingleSent session-initiate]
        if {$jg eq ""} { error "no session-initiate: [::test::callsomemo::eventsNamed <Failed>]" }
        ::test::callsomemo::romeoLearnsJuliet
        list [::test::callsomemo::sealedFor $jg] \
            [::test::callsomemo::romeoOpens [xsearch $jg content transport fingerprint \
                -ns $::test::callsomemo::NS encrypted -get node]] \
            [xsearch $jg content transport fingerprint -ns $::test::callsomemo::NS_DTLS -gather body]
    } -result [list $::test::callsomemo::RDEV AA:BB:CC {}]

test calls-omemo-accept-waits-for-the-device-that-called-alone {the callee's side of the same: its session-accept is sealed for the device that called, and waits for no other} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::romeoOffers
        ::test::callsomemo::manyDevices
        ::test::callsomemo::up
        ::test::callsomemo::romeoLearnsJuliet
        ::test::callsomemo::romeo_calls tk-many \
            [list [::test::callsomemo::sealedFp [::test::callsomemo::romeoSeals DD:EE:FF]]]
        mockrtc::fire [::test::callsomemo::pc tk-many] localDescription \
            sdp $::test::callsomemo::ANSWER sdpType answer
        ::test::callsomemo::settle
        set jg [::test::callsomemo::jingleSent session-accept]
        if {$jg eq ""} { error "no session-accept: [::test::callsomemo::eventsNamed <Failed>]" }
        list [::test::callsomemo::sealedFor $jg] \
            [::test::callsomemo::romeoOpens [xsearch $jg content transport fingerprint \
                -ns $::test::callsomemo::NS encrypted -get node]]
    } -result [list $::test::callsomemo::RDEV DD:EE:FF]

test calls-omemo-the-key-of-the-device-that-answered-is-asked-for-first {as many bundle requests as are allowed stand unanswered when the proceed comes: that device's bundle is asked for at once, not after them} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::romeoOffers
        ::test::callsomemo::manyDevices
        ::test::callsomemo::up
        # His list is known, and the slots are full of devices nobody answers for.
        set node [::xmpp::client::omemo::bundlesNode legacy $::test::callsomemo::RDEV]
        srv mute $node
        set sid [c.calls start -to $::test::callsomemo::ROMEO]
        c omemo prepare_chat -jid $::test::callsomemo::ROMEO
        ::test::callsomemo::settle
        foreach d {1 2 3 4 5 6 7 8 9} { c omemo FetchBundle nurse@montague.lit $d legacy {} 1 }
        c conn clear
        c conn feed [::test::callsomemo::jmi proceed $sid $::test::callsomemo::RDEV]
        set asked {}
        foreach w [c conn get_written] {
            set n [xsearch $w pubsub items -get @node]
            if {[string match *bundles* $n]} { lappend asked [expr {$n eq $node}] }
        }
        set asked
    } -result 1

test calls-omemo-initiate-without-the-key-of-the-device-that-answered-fails-closed {every other device's key is in and that of the device that answered never comes: nothing goes out, sealed past it or unsealed, and the call ends} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        set other [omemo_peer $::test::callsomemo::ROMEO 4343]
        srv put $::test::callsomemo::ROMEO [::xmpp::client::omemo::devicesNode legacy] current \
            [::xmpp::client::omemo::deviceListToNode legacy [list $::test::callsomemo::RDEV 4343]]
        srv put $::test::callsomemo::ROMEO [::xmpp::client::omemo::bundlesNode legacy 4343] current \
            [::xmpp::client::omemo::bundleToNode [$other bundle legacy]]
        $other destroy
        srv mute [::xmpp::client::omemo::bundlesNode legacy $::test::callsomemo::RDEV]
        set sid [::test::callsomemo::juliet_calls]
        ::test::callsomemo::settle
        list [::test::callsomemo::jingleSent session-initiate] \
            [xsearch [::test::callsomemo::jingleSent session-terminate] reason * -gather tag] \
            [dict exists [calls_state] $sid]
    } -result {{} security-error 0}

test calls-omemo-a-seal-for-one-device-keeps-to-its-trust {the device that answered is the only one, declined or, with blind trust off, undecided: no offer goes, sealed for it or unsealed, and the call ends saying why} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        ::test::callsomemo::romeoOffers
        c omemo prepare_chat -jid $::test::callsomemo::ROMEO
        ::test::callsomemo::settle
        set out {}
        foreach {blind state} {1 untrusted 0 undecided} {
            c omemo set_blind_trust -value $blind
            c omemo trust -jid $::test::callsomemo::ROMEO -device $::test::callsomemo::RDEV -state $state
            set sid [::test::callsomemo::juliet_calls]
            lappend out [::test::callsomemo::jingleSent session-initiate] [dict exists [calls_state] $sid] \
                [regexp -inline {declined|not verified} [join [dict get [lindex [::test::callsomemo::eventsNamed <Failed>] end] -reason]]]
        }
        set out
    } -result {{} 0 declined {} 0 {{not verified}}}

test calls-omemo-a-message-still-waits-for-every-device {a call sealed for one device leaves a message's sealing as it was: with other devices' keys still to come it is held, and goes for all} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        set other [omemo_peer $::test::callsomemo::ROMEO 4343]
        ::test::callsomemo::romeoOffers
        srv put $::test::callsomemo::ROMEO [::xmpp::client::omemo::devicesNode legacy] current \
            [::xmpp::client::omemo::deviceListToNode legacy [list $::test::callsomemo::RDEV 4343]]
        srv put $::test::callsomemo::ROMEO [::xmpp::client::omemo::bundlesNode legacy 4343] current \
            [::xmpp::client::omemo::bundleToNode [$other bundle legacy]]
        $other destroy
        set late [::xmpp::client::omemo::bundlesNode legacy 4343]
        srv mute $late
        ::test::callsomemo::juliet_calls
        set call [::test::callsomemo::sealedFor [::test::callsomemo::jingleSent session-initiate]]
        set early [catch {c omemo encrypt $::test::callsomemo::ROMEO hi} - opts]
        set early [list $early [dict get $opts -errorcode]]
        srv unmute $late
        foreach w [c conn get_written] {
            if {[xsearch $w pubsub items -get @node] ne $late} continue
            c conn feed [srv Reply $w $::test::callsomemo::ROMEO]
        }
        ::test::callsomemo::settle
        list $call $early [lsort [xsearch [c omemo encrypt $::test::callsomemo::ROMEO hi] header key -gather @rid]]
    } -result [list $::test::callsomemo::RDEV {1 TACKY_OMEMO_NOT_READY} [list $::test::callsomemo::RDEV 4343]]

# The bundle requests written so far: {jid device} each.
proc ::test::callsomemo::bundlesAsked {} {
    set out {}
    foreach w [c conn get_written] {
        set n [xsearch $w pubsub items -get @node]
        if {[string match *bundles* $n]} { lappend out [list [xsearch $w -get @to] [lindex [split $n :] end]] }
    }
    return $out
}

# The requests for $jid's device $dev's bundle answered with no more than that
# it may not be had.
proc ::test::callsomemo::refused {jid dev} {
    set node [::xmpp::client::omemo::bundlesNode legacy $dev]
    foreach w [c conn get_written] {
        if {[xsearch $w pubsub items -get @node] ne $node || [xsearch $w -get @to] ne $jid} continue
        c conn feed [j iq -type error -id [xsearch $w -get @id] -from $jid {
            j error -type auth { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
    }
}

# romeo's list holds $n devices whose bundles never come, and each rings us
# and takes it back.
proc ::test::callsomemo::deadDevicesRing {n} {
    variable ROMEO
    set devs {}
    for {set i 1} {$i <= $n} {incr i} {
        lappend devs [expr {6000 + $i}]
        srv mute [::xmpp::client::omemo::bundlesNode legacy [expr {6000 + $i}]]
    }
    srv put $ROMEO [::xmpp::client::omemo::devicesNode legacy] current \
        [::xmpp::client::omemo::deviceListToNode legacy $devs]
    c omemo prepare_chat -jid $ROMEO
    settle
    foreach d $devs {
        c conn feed [jmi propose dead-$d $d]
        c conn feed [jmi retract dead-$d]
    }
    settle
}

test calls-omemo-many-dead-devices-that-ring-are-asked-for-a-few-at-once {a contact with forty devices whose bundles never come, each ringing and taking it back: no more than the queue's requests and the calls' own are out} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        ::test::callsomemo::deadDevicesRing 40
        set most [expr {$::xmpp::client::omemo::MAX_BUNDLE_FETCHES + $::xmpp::client::omemo::MAX_NOW_FETCHES}]
        set n [llength [::test::callsomemo::bundlesAsked]]
        if {$n > $most} { error "$n requests out" }
        expr {$n >= $::xmpp::client::omemo::MAX_BUNDLE_FETCHES}
    } -result 1

test calls-omemo-calls-keys-hold-up-no-message-to-another {the same, and a first message to another contact: its key is asked for as soon as one request of the queue is answered, the calls' own still out} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        ::test::callsomemo::deadDevicesRing 40
        srv put nurse@montague.lit [::xmpp::client::omemo::devicesNode legacy] current \
            [::xmpp::client::omemo::deviceListToNode legacy 77]
        # Her list, then her device's key.
        foreach - {1 2} {
            catch {c omemo encrypt nurse@montague.lit hi}
            ::test::callsomemo::settle
        }
        set before [lsearch -exact -inline [::test::callsomemo::bundlesAsked] {nurse@montague.lit 77}]
        # The first asked for was the queue's.
        lassign [lindex [::test::callsomemo::bundlesAsked] 0] - dev
        ::test::callsomemo::refused $::test::callsomemo::ROMEO $dev
        list $before [lsearch -exact -inline [::test::callsomemo::bundlesAsked] {nurse@montague.lit 77}]
    } -result {{} {nurse@montague.lit 77}}

test calls-omemo-a-calls-key-in-the-queue-goes-when-a-place-is-free {the calls' places and the queue's taken when the proceed comes: the key of the device that answered is asked for once one of the former is free, the queue not moved} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::romeoOffers
        ::test::callsomemo::manyDevices
        ::test::callsomemo::up
        srv mute [::xmpp::client::omemo::bundlesNode legacy $::test::callsomemo::RDEV]
        set sid [c.calls start -to $::test::callsomemo::ROMEO]
        c omemo prepare_chat -jid $::test::callsomemo::ROMEO
        ::test::callsomemo::settle
        foreach d {1 2 3 4 5 6 7 8 9 10 11} { c omemo FetchBundle nurse@montague.lit $d legacy {} 1 }
        foreach {j d} {nurse@montague.lit 21 tybalt@montague.lit 22} { c omemo FetchBundle $j $d legacy {} now }
        set dev [list $::test::callsomemo::ROMEO $::test::callsomemo::RDEV]
        set out [expr {$dev in [::test::callsomemo::bundlesAsked]}]
        c conn feed [::test::callsomemo::jmi proceed $sid $::test::callsomemo::RDEV]
        lappend out [expr {$dev in [::test::callsomemo::bundlesAsked]}]
        ::test::callsomemo::refused nurse@montague.lit 21
        catch {c omemo PlanDevice {*}$dev legacy}
        lappend out [expr {$dev in [::test::callsomemo::bundlesAsked]}] \
            [expr {{nurse@montague.lit 1} in [::test::callsomemo::bundlesAsked]}]
    } -result {0 0 1 0}

test calls-omemo-a-calls-key-fetched-again-goes-when-a-place-is-free {the same for a key that could not be had before: the call's fetch of it waits in the queue, and goes once a place of the calls' own is free} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::romeoOffers
        ::test::callsomemo::up
        srv mute [::xmpp::client::omemo::bundlesNode legacy $::test::callsomemo::RDEV]
        c omemo prepare_chat -jid $::test::callsomemo::ROMEO
        ::test::callsomemo::settle
        set dev [list $::test::callsomemo::ROMEO $::test::callsomemo::RDEV]
        ::test::callsomemo::refused {*}$dev
        foreach d {1 2 3 4 5 6 7 8 9} { c omemo FetchBundle nurse@montague.lit $d legacy {} 1 }
        foreach {j d} {nurse@montague.lit 21 tybalt@montague.lit 22} { c omemo FetchBundle $j $d legacy {} now }
        set out {}
        foreach - {1 2} {
            set n [llength [lsearch -all -exact [::test::callsomemo::bundlesAsked] $dev]]
            catch {c omemo PlanDevice {*}$dev legacy} - opts
            lappend out [dict get $opts -errorcode] \
                [expr {[llength [lsearch -all -exact [::test::callsomemo::bundlesAsked] $dev]] - $n}]
            ::test::callsomemo::refused nurse@montague.lit 21
        }
        set out
    } -result {TACKY_OMEMO_NOT_READY 0 TACKY_OMEMO_NOT_READY 1}

# With the queue full and the devices of $rings (jid devices ...) having rung,
# the key of nurse's device 77 asked for by a call of ours: whether it was out
# before, went at once, and has gone with one request of the queue answered.
proc ::test::callsomemo::realCallAfterRings {rings} {
    # First, since a list read asks for its devices' keys.
    for {set d 1} {$d <= 12} {incr d} {
        srv mute [::xmpp::client::omemo::bundlesNode legacy $d]
        c omemo FetchBundle benvolio@montague.lit $d legacy {} 1
    }
    srv put nurse@montague.lit [::xmpp::client::omemo::devicesNode legacy] current \
        [::xmpp::client::omemo::deviceListToNode legacy 77]
    srv mute [::xmpp::client::omemo::bundlesNode legacy 77]
    c omemo FetchDevicelist nurse@montague.lit legacy [list apply {args {}}]
    foreach {jid devs} $rings {
        foreach d $devs { srv mute [::xmpp::client::omemo::bundlesNode legacy $d] }
        srv put $jid [::xmpp::client::omemo::devicesNode legacy] current \
            [::xmpp::client::omemo::deviceListToNode legacy $devs]
        c omemo FetchDevicelist $jid legacy [list apply {args {}}]
    }
    settle
    foreach {jid devs} $rings {
        foreach d $devs { c omemo prepareDevice $jid $d }
    }
    set out [expr {{nurse@montague.lit 77} in [bundlesAsked]}]
    catch {c omemo PlanDevice nurse@montague.lit 77 legacy}
    lappend out [expr {{nurse@montague.lit 77} in [bundlesAsked]}]
    refused {*}[lsearch -inline -index 0 [bundlesAsked] benvolio@montague.lit]
    lappend out [expr {{nurse@montague.lit 77} in [bundlesAsked]}]
}

test calls-omemo-two-dead-devices-that-ring-hold-up-no-call-to-another {two devices of one contact that answer nothing ring while the queue is full: the key our call to somebody else waits for is asked for at once} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        ::test::callsomemo::realCallAfterRings {romeo@montague.lit {6001 6002}}
    } -result {0 1 1}

test calls-omemo-a-calls-key-with-no-place-free-goes-before-the-queue {the same, two contacts' having the calls' places: the key goes before all that waits in the queue} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        ::test::callsomemo::realCallAfterRings {romeo@montague.lit 6001 tybalt@montague.lit 6003}
    } -result {0 0 1}

test calls-omemo-a-later-call-asks-for-the-key-again {a call given up for want of the key, its one request more unanswered: the next call to that device has one of its own} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::romeoOffers
        ::test::callsomemo::up
        srv mute [::xmpp::client::omemo::bundlesNode legacy $::test::callsomemo::RDEV]
        set dev [list $::test::callsomemo::ROMEO $::test::callsomemo::RDEV]
        set out {}
        foreach - {1 2} {
            c omemo prepareDevice {*}$dev
            ::test::callsomemo::settle
            ::test::callsomemo::refused {*}$dev
            c conn clear
            foreach - {1 2} {
                catch {c omemo PlanDevice {*}$dev legacy} - opts
                lappend out [dict get $opts -errorcode]
                ::test::callsomemo::refused {*}$dev
                c conn clear
            }
        }
        set out
    } -result {TACKY_OMEMO_NOT_READY {TACKY_OMEMO_TERMINAL DEVICE} TACKY_OMEMO_NOT_READY {TACKY_OMEMO_TERMINAL DEVICE}}

test calls-omemo-a-message-after-a-call-without-the-key-waits-for-it {a call to a device whose key does not come is given up; a message then, with no other device to go to, asks for the key itself and waits, as it does with no call before it} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::romeoOffers
        ::test::callsomemo::up
        set node [::xmpp::client::omemo::bundlesNode legacy $::test::callsomemo::RDEV]
        srv mute $node
        c omemo prepare_chat -jid $::test::callsomemo::ROMEO
        ::test::callsomemo::settle
        set dev [list $::test::callsomemo::ROMEO $::test::callsomemo::RDEV]
        ::test::callsomemo::refused {*}$dev
        c conn clear
        # The call asks once of its own, and no more.
        set out {}
        foreach - {1 2} {
            catch {c omemo PlanDevice {*}$dev legacy} - opts
            lappend out [dict get $opts -errorcode]
            ::test::callsomemo::refused {*}$dev
            c conn clear
        }
        srv unmute $node
        catch {c omemo encrypt $::test::callsomemo::ROMEO hi} - opts
        lappend out [dict get $opts -errorcode]
        ::test::callsomemo::settle
        lappend out [xsearch [c omemo encrypt $::test::callsomemo::ROMEO hi] header key -gather @rid]
    } -result [list TACKY_OMEMO_NOT_READY {TACKY_OMEMO_TERMINAL DEVICE} TACKY_OMEMO_NOT_READY $::test::callsomemo::RDEV]

test calls-omemo-initiate-fails-closed-without-keys {a peer with no keys to fetch ends the call, not the secrecy} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        # romeo announced a device but published nothing: every fetch answers
        # item-not-found and the encrypt is terminal.
        set sid [::test::callsomemo::juliet_calls]
        set term [::test::callsomemo::jingleSent session-terminate]
        string map [list $sid SID] [list \
            [expr {[::test::callsomemo::jingleSent session-initiate] eq ""}] \
            [xsearch $term reason * -get tag] \
            [lindex [lindex [::test::callsomemo::eventsNamed <Failed>] 0] 0] \
            [dict exists [calls_state] $sid]]
    } -result {1 security-error -sid 0}

test calls-omemo-initiate-for-an-unverified-device-fails-here {a call answered on a new device of a peer whose other device is verified ends here, saying why, rather than go out sealed past it (BUG_84)} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        set ROMEO $::test::callsomemo::ROMEO
        set RDEV $::test::callsomemo::RDEV
        set new [omemo_peer $ROMEO 4343]
        srv put $ROMEO [::xmpp::client::omemo::devicesNode legacy] current \
            [::xmpp::client::omemo::deviceListToNode legacy [list $RDEV 4343]]
        foreach {dev peer} [list $RDEV $::R 4343 $new] {
            srv put $ROMEO [::xmpp::client::omemo::bundlesNode legacy $dev] current \
                [::xmpp::client::omemo::bundleToNode [$peer bundle legacy]]
        }
        c omemo prepare_chat -jid $ROMEO
        ::test::callsomemo::settle
        # The old phone verified: the reinstalled one, 4343, stays undecided
        # and an encrypt leaves it out.
        c omemo trust -jid $ROMEO -device $RDEV -state trusted
        set sid [c.calls start -to $ROMEO]
        c conn feed [::test::callsomemo::jmi proceed $sid 4343]
        ::test::callsomemo::answerExtdisco
        mockrtc::fire [::test::callsomemo::pc $sid] localDescription \
            sdp $::test::callsomemo::OFFER sdpType offer
        ::test::callsomemo::settle
        $new destroy
        set term [::test::callsomemo::jingleSent session-terminate]
        set failed [lindex [::test::callsomemo::eventsNamed <Failed>] 0]
        # The terminate is a bare security-error: our trust decision about
        # their device is the host's reason, not the peer's or the path's
        # (the audit of 2026-10-26 #45).
        list [expr {[::test::callsomemo::jingleSent session-initiate] eq ""}] \
             [xsearch $term reason * -gather tag] [xsearch $term reason text -get body] \
             [string match "*new device (4343)*not verified*" [dict get $failed -reason]]
    } -result {1 security-error {} 1}

test calls-omemo-terminate-text-reaches-the-reason {a peer's session-terminate with a fault and a <text/> fails the call with both} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        ::test::callsomemo::romeoOffers
        set sid [::test::callsomemo::juliet_calls]
        c conn feed [j iq -type set -from $::test::callsomemo::RFULL \
                -to $::test::callsomemo::JFULL -id t1 {
            j jingle -ns urn:xmpp:jingle:1 -action session-terminate -sid $sid {
                j reason {
                    j security-error
                    j text -body "the other side has not verified this device's OMEMO key"
                }
            }
        }]
        dict get [lindex [::test::callsomemo::eventsNamed <Failed>] 0] -reason
    } -result {the peer reported security-error: the other side has not verified this device's OMEMO key}

test calls-omemo-plain-initiate-when-peer-announced-nothing {a peer without a device gets the fingerprint as before} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        ::test::callsomemo::romeoOffers
        set sid [::test::callsomemo::juliet_calls 0]
        set t [::test::callsomemo::transportOf [::test::callsomemo::jingleSent session-initiate]]
        list [xsearch $t fingerprint -ns $::test::callsomemo::NS_DTLS -get body] \
             [expr {[xsearch $t fingerprint -ns $::test::callsomemo::NS -get node] eq ""}]
    } -result {AA:BB:CC 1}

test calls-omemo-plain-initiate-when-off {OMEMO off for the chat leaves the fingerprint in the clear} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        ::test::callsomemo::romeoOffers
        c omemo set_enabled -jid $::test::callsomemo::ROMEO -value 0
        set sid [::test::callsomemo::juliet_calls]
        set t [::test::callsomemo::transportOf [::test::callsomemo::jingleSent session-initiate]]
        xsearch $t fingerprint -ns $::test::callsomemo::NS_DTLS -get body
    } -result AA:BB:CC

# -- Caller: opening the accept --

test calls-omemo-accept-is-opened {romeo's sealed accept reaches the backend in the clear, and the badge fires} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        ::test::callsomemo::romeoOffers
        set sid [::test::callsomemo::juliet_calls]
        ::test::callsomemo::romeoLearnsJuliet
        c conn feed [::test::callsomemo::session session-accept $sid \
            [list [::test::callsomemo::sealedFp [::test::callsomemo::romeoSeals DD:EE:FF] active]]]
        set ev [lindex [::test::callsomemo::eventsNamed <Encryption>] 0]
        list [regexp {a=fingerprint:sha-256 DD:EE:FF} [::test::callsomemo::remoteSdp]] \
             [dict get $ev -encryption] [dict get $ev -device] \
             [expr {[dict get $ev -fingerprint] eq [$::R fingerprint]}] \
             [dict get $ev -trust] \
             [dict get [lindex [c.calls list] 0] encryption]
    } -result [list 1 omemo $::test::callsomemo::RDEV 1 undecided omemo]

test calls-omemo-a-peer-that-sealed-before-unannounced-is-warned {a peer whose call was sealed once, now with no device in its proceed (a server may have stripped it) and a plaintext accept: the call goes on in the clear with a <Warning> saying so, not silently (the audit of 2026-12-07, E5)} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        ::test::callsomemo::romeoOffers
        set sid [::test::callsomemo::juliet_calls]
        ::test::callsomemo::romeoLearnsJuliet
        c conn feed [::test::callsomemo::session session-accept $sid \
            [list [::test::callsomemo::sealedFp [::test::callsomemo::romeoSeals DD:EE:FF] active]]]
        c.calls hangup -sid $sid
        set ::_emitted {}
        set sid2 [::test::callsomemo::juliet_calls 0]
        c conn feed [::test::callsomemo::session session-accept $sid2 \
            [list [::test::callsomemo::plainFp DD:EE:FF active]]]
        set warns [lmap e [::test::callsomemo::eventsNamed <Warning>] { dict get $e -reason }]
        list [dict get [lindex [c.calls list] 0] encryption] [llength [lsearch -all $warns "unsealed:*"]]
    } -result {none 1}

test calls-omemo-a-peer-never-sealed-unannounced-is-not-warned {a peer that never sealed a call gets the plaintext call with no warning} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        set sid [::test::callsomemo::juliet_calls 0]
        c conn feed [::test::callsomemo::session session-accept $sid \
            [list [::test::callsomemo::plainFp DD:EE:FF active]]]
        lsearch -all -inline [lmap e [::test::callsomemo::eventsNamed <Warning>] { dict get $e -reason }] "unsealed:*"
    } -result {}

# Romeo's accept with two contents, each transport given its fingerprint
# children: what a server can make of an audio+video accept, or of an
# audio-only one it adds a content to.
proc ::test::callsomemo::session2 {action sid first second} {
    variable RFULL; variable JFULL
    return [j iq -type set -from $RFULL -to $JFULL -id s[incr ::test::callsomemo::seq] {
        j jingle -ns urn:xmpp:jingle:1 -action $action -sid $sid {
            foreach {name fps} [list audio $first video $second] {
                j content -creator initiator -name $name -senders both {
                    j description -ns urn:xmpp:jingle:apps:rtp:1 -media $name {
                        j payload-type -id 111 -name opus -clockrate 48000 -channels 2
                    }
                    j transport -ns urn:xmpp:jingle:transports:ice-udp:1 \
                        -ufrag abc -pwd xyzxyzxyzxyz {
                        foreach fp $fps { j #as-is $fp }
                    }
                }
            }
        }
    }]
}

# A second device of romeo's, 777, that juliet has never heard from, seals
# $text with a pre-key message built from her published bundle -- which is
# exactly how a first message from a new device arrives, so it opens. It is on
# romeo's list, as a device that writes is: a key exchange from a device no
# list names is not read.
proc ::test::callsomemo::newcomerSeals {text} {
    variable ROMEO; variable JBARE; variable RDEV
    srv put $ROMEO [::xmpp::client::omemo::devicesNode legacy] current \
        [::xmpp::client::omemo::deviceListToNode legacy [list $RDEV 777]]
    c omemo FetchDevicelist $ROMEO legacy [list apply {args {}}]
    settle
    if {![info exists ::R777]} { set ::R777 [omemo_peer $ROMEO 777] }
    set newcomer $::R777
    srv put $ROMEO [::xmpp::client::omemo::bundlesNode legacy 777] current \
        [::xmpp::client::omemo::bundleToNode [$newcomer bundle legacy]]
    set dev [c omemo device_id]
    $newcomer set_device_list $JBARE legacy [list $dev]
    $newcomer set_device_list $ROMEO legacy [list 777]
    $newcomer set_bundle $JBARE $dev [::xmpp::client::omemo::bundleFromNode \
        [srv item $JBARE [::xmpp::client::omemo::bundlesNode legacy $dev]] legacy]
    set r [$newcomer encrypt legacy [list $JBARE] [encoding convertto utf-8 $text]]
    return [::xmpp::client::omemo::encToNode [dict get $r enc]]
}

# A seal of $text by a device of romeo's that says it is $id, under an identity
# key of its own.
proc ::test::callsomemo::otherKeySeals {id text} {
    variable ROMEO; variable JBARE
    set p [omemo_peer $ROMEO $id]
    set dev [c omemo device_id]
    $p set_device_list $JBARE legacy [list $dev]
    $p set_device_list $ROMEO legacy [list $id]
    $p set_bundle $JBARE $dev [::xmpp::client::omemo::bundleFromNode \
        [srv item $JBARE [::xmpp::client::omemo::bundlesNode legacy $dev]] legacy]
    set r [$p encrypt legacy [list $JBARE] [encoding convertto utf-8 $text]]
    $p destroy
    return [::xmpp::client::omemo::encToNode [dict get $r enc]]
}

# How the call $sid ended by a seal of a device not in it: the terminate's
# reason, whether <Failed> says so, and whether the call is still there.
proc ::test::callsomemo::endedBySealer {sid} {
    set term [jingleSent session-terminate]
    list [if {$term ne ""} {xsearch $term reason * -gather tag}] \
        [regexp {sealed by its device 777} [dict getdef [lindex [eventsNamed <Failed>] end] -reason ""]] \
        [dict exists [calls_state] $sid]
}

test calls-omemo-accept-by-another-device-fails-closed {the offer is sealed for the device that proceeded; an accept sealed by another of the peer's, listed and never seen, ends the call with security-error, nothing of it taken} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        ::test::callsomemo::romeoOffers
        set sid [::test::callsomemo::juliet_calls]
        c conn feed [::test::callsomemo::session session-accept $sid \
            [list [::test::callsomemo::sealedFp [::test::callsomemo::newcomerSeals DD:EE:FF] active]]]
        ::test::callsomemo::settle
        list {*}[::test::callsomemo::endedBySealer $sid] [::test::callsomemo::remoteSdp] \
            [::test::callsomemo::eventsNamed <Encryption>]
    } -result {security-error 1 0 {} {}}

test calls-omemo-initiate-by-another-device-fails-closed {the propose names a device and the offer is sealed by another: the call ends with security-error} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        ::test::callsomemo::romeoOffers
        ::test::callsomemo::romeo_calls tk-other \
            [list [::test::callsomemo::sealedFp [::test::callsomemo::newcomerSeals AA:BB:CC]]]
        list {*}[::test::callsomemo::endedBySealer tk-other] [llength [mockrtc::calls create-peer]] \
            [::test::callsomemo::eventsNamed <Encryption>]
    } -result {security-error 1 0 0 {}}

test calls-omemo-accept-under-another-key-fails-closed {an accept that names the device in the call and is sealed under another identity key than the offer was sealed for: the call ends with security-error, nothing of it taken} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        ::test::callsomemo::romeoOffers
        set sid [::test::callsomemo::juliet_calls]
        c conn feed [::test::callsomemo::session session-accept $sid [list [::test::callsomemo::sealedFp \
            [::test::callsomemo::otherKeySeals $::test::callsomemo::RDEV DD:EE:FF] active]]]
        ::test::callsomemo::settle
        set term [::test::callsomemo::jingleSent session-terminate]
        list [if {$term ne ""} {xsearch $term reason * -gather tag}] \
            [regexp {identity key} [dict getdef [lindex [::test::callsomemo::eventsNamed <Failed>] end] -reason ""]] \
            [dict exists [calls_state] $sid] [::test::callsomemo::remoteSdp] [::test::callsomemo::eventsNamed <Encryption>]
    } -result {security-error 1 0 {} {}}

test calls-omemo-answer-goes-to-the-key-the-offer-came-under {the key of the device in the call changes between its offer and our answer: the answer is not sealed for the new one, the call ends with security-error} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        ::test::callsomemo::romeoOffers
        ::test::callsomemo::romeoLearnsJuliet
        ::test::callsomemo::romeo_calls tk-key \
            [list [::test::callsomemo::sealedFp [::test::callsomemo::romeoSeals AA:BB:CC]]]
        c omemo decryptElement [::test::callsomemo::otherKeySeals $::test::callsomemo::RDEV hi] $::test::callsomemo::ROMEO
        mockrtc::fire [::test::callsomemo::pc tk-key] localDescription \
            sdp $::test::callsomemo::ANSWER sdpType answer
        ::test::callsomemo::settle
        set term [::test::callsomemo::jingleSent session-terminate]
        list [::test::callsomemo::jingleSent session-accept] [if {$term ne ""} {xsearch $term reason * -gather tag}] \
            [dict exists [calls_state] tk-key]
    } -result {{} security-error 0}

test calls-omemo-initiate-under-two-keys-fails-closed {an offer whose contents name one device and are sealed under two identity keys ends the call with security-error} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        ::test::callsomemo::romeoOffers
        c conn feed [::test::callsomemo::jmi propose tk-keys]
        ::test::callsomemo::settle
        c.calls accept -sid tk-keys
        c conn feed [::test::callsomemo::session2 session-initiate tk-keys \
            [list [::test::callsomemo::sealedFp [::test::callsomemo::otherKeySeals $::test::callsomemo::RDEV AA:BB:CC]]] \
            [list [::test::callsomemo::sealedFp [::test::callsomemo::otherKeySeals $::test::callsomemo::RDEV AA:BB:CC]]]]
        catch {::test::callsomemo::answerExtdisco}
        ::test::callsomemo::settle
        set term [::test::callsomemo::jingleSent session-terminate]
        list [if {$term ne ""} {xsearch $term reason * -gather tag}] [dict exists [calls_state] tk-keys] \
            [::test::callsomemo::eventsNamed <Encryption>]
    } -result {security-error 0 {}}

test calls-omemo-initiate-from-a-new-device-is-undecided {a propose that names no device, as Dino's: the offer's sealer is the device in the call, here one listed but never seen before, which opens a session as any first message does and is reported undecided; our answer is sealed for it} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        ::test::callsomemo::romeoOffers
        ::test::callsomemo::romeo_calls tk-dino \
            [list [::test::callsomemo::sealedFp [::test::callsomemo::newcomerSeals AA:BB:CC]]] 0
        mockrtc::fire [::test::callsomemo::pc tk-dino] localDescription \
            sdp $::test::callsomemo::ANSWER sdpType answer
        ::test::callsomemo::settle
        set ev [lindex [::test::callsomemo::eventsNamed <Encryption>] 0]
        list [regexp {a=fingerprint:sha-256 AA:BB:CC} [::test::callsomemo::remoteSdp]] \
            [dict get $ev -device] [dict get $ev -trust] \
            [::test::callsomemo::sealedFor [::test::callsomemo::jingleSent session-accept]]
    } -result {1 777 undecided 777}

test calls-omemo-accept-that-will-not-open-fails-closed {an accept whose seal has no key for us ends the call with security-error} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        ::test::callsomemo::romeoOffers
        set sid [::test::callsomemo::juliet_calls]
        ::test::callsomemo::romeoLearnsJuliet
        c conn clear
        c conn feed [::test::callsomemo::session session-accept $sid \
            [list [::test::callsomemo::sealedFp \
                [::test::callsomemo::withoutKeys [::test::callsomemo::romeoSeals DD:EE:FF]] active]]]
        ::test::callsomemo::settle
        set term [::test::callsomemo::jingleSent session-terminate]
        set failed [lindex [::test::callsomemo::eventsNamed <Failed>] 0]
        list [expr {[::test::callsomemo::remoteSdp] eq ""}] \
             [expr {$term ne "" ? [xsearch $term reason * -get tag] : "no terminate"}] \
             [regexp {could not be opened} [dict get $failed -reason]] \
             [llength [::test::callsomemo::eventsNamed <Encryption>]] \
             [dict exists [calls_state] $sid]
    } -result {1 security-error 1 0 0}

# A device's trust no longer stops its messages being read; a call sealed
# by a device the user refused is refused still.
test calls-omemo-accept-sealed-by-an-untrusted-device-fails-closed {an accept sealed by a device the user marked untrusted ends the call with security-error, and no badge} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        ::test::callsomemo::romeoOffers
        set sid [::test::callsomemo::juliet_calls]
        ::test::callsomemo::romeoLearnsJuliet
        c omemo trust -jid $::test::callsomemo::ROMEO -device $::test::callsomemo::RDEV -state untrusted
        c conn clear
        c conn feed [::test::callsomemo::session session-accept $sid \
            [list [::test::callsomemo::sealedFp [::test::callsomemo::romeoSeals DD:EE:FF] active]]]
        ::test::callsomemo::settle
        set term [::test::callsomemo::jingleSent session-terminate]
        set failed [lindex [::test::callsomemo::eventsNamed <Failed>] 0]
        list [expr {[::test::callsomemo::remoteSdp] eq ""}] \
             [expr {$term ne "" ? [xsearch $term reason * -get tag] : "no terminate"}] \
             [regexp {marked untrusted} [dict get $failed -reason]] \
             [llength [::test::callsomemo::eventsNamed <Encryption>]]
    } -result {1 security-error 1 0}

# Audit N4: romeo announced his device, so his description seals its
# fingerprint; one with a plaintext fingerprint alone is what a server that
# stripped the seal would hand us, and the call fails closed.
test calls-omemo-accept-unsealed-after-announcing-fails-closed {an accept with only a plaintext fingerprint, from a peer that announced a device, ends the call with security-error} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        ::test::callsomemo::romeoOffers
        set sid [::test::callsomemo::juliet_calls]
        c conn clear
        c conn feed [::test::callsomemo::session session-accept $sid \
            [list [::test::callsomemo::plainFp DD:EE:FF active]]]
        ::test::callsomemo::settle
        set term [::test::callsomemo::jingleSent session-terminate]
        set failed [lindex [::test::callsomemo::eventsNamed <Failed>] 0]
        list [expr {[::test::callsomemo::remoteSdp] eq ""}] \
             [expr {$term ne "" ? [xsearch $term reason * -get tag] : "no terminate"}] \
             [regexp {unsealed} [dict getdef $failed -reason ""]] \
             [dict exists [calls_state] $sid]
    } -result {1 security-error 1 0}

# A server can add a plaintext fingerprint beside the sealed one romeo
# sent; read as plaintext, that would be a call verified against the
# server's key with no badge missing that the user was promised. Romeo
# announced his device, so the transport carrying both fails closed.
test calls-omemo-accept-with-both-after-announcing-fails-closed {a transport carrying both fingerprints, from a peer that announced a device, ends the call with security-error} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        ::test::callsomemo::romeoOffers
        set sid [::test::callsomemo::juliet_calls]
        ::test::callsomemo::romeoLearnsJuliet
        c conn clear
        c conn feed [::test::callsomemo::session session-accept $sid \
            [list [::test::callsomemo::plainFp 11:22:33 active] \
                  [::test::callsomemo::sealedFp [::test::callsomemo::romeoSeals DD:EE:FF] active]]]
        ::test::callsomemo::settle
        set term [::test::callsomemo::jingleSent session-terminate]
        set failed [lindex [::test::callsomemo::eventsNamed <Failed>] 0]
        list [expr {[::test::callsomemo::remoteSdp] eq ""}] \
             [expr {$term ne "" ? [xsearch $term reason * -get tag] : "no terminate"}] \
             [regexp {both plain and sealed} [dict getdef $failed -reason ""]] \
             [llength [::test::callsomemo::eventsNamed <Encryption>]] \
             [dict exists [calls_state] $sid]
    } -result {1 security-error 1 0 0}

test calls-omemo-callee-initiate-with-both-after-announcing-fails-closed {an offer carrying both fingerprints, from a peer that announced a device, is terminated with security-error} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        ::test::callsomemo::romeoOffers
        ::test::callsomemo::romeoLearnsJuliet
        ::test::callsomemo::romeo_calls tk-both \
            [list [::test::callsomemo::plainFp 11:22:33] \
                  [::test::callsomemo::sealedFp [::test::callsomemo::romeoSeals AA:BB:CC]]]
        set ev [lindex [::test::callsomemo::eventsNamed <Failed>] 0]
        list [xsearch [::test::callsomemo::jingleSent session-terminate] reason * -get tag] \
             [regexp {both plain and sealed} [dict getdef $ev -reason ""]] \
             [llength [mockrtc::calls create-peer]] \
             [dict exists [calls_state] tk-both]
    } -result {security-error 1 0 0}

test calls-omemo-accept-with-both-unannounced-is-plaintext {a transport carrying both fingerprints, from a peer that announced no device, is taken as plaintext} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        ::test::callsomemo::romeoOffers
        set sid [::test::callsomemo::juliet_calls 0]
        ::test::callsomemo::romeoLearnsJuliet
        c conn feed [::test::callsomemo::session session-accept $sid \
            [list [::test::callsomemo::plainFp 11:22:33 active] \
                  [::test::callsomemo::sealedFp [::test::callsomemo::romeoSeals DD:EE:FF] active]]]
        list [regexp {a=fingerprint:sha-256 11:22:33} [::test::callsomemo::remoteSdp]] \
             [llength [::test::callsomemo::eventsNamed <Encryption>]] \
             [dict get [lindex [c.calls list] 0] encryption]
    } -result {1 0 none}

test calls-omemo-accept-partly-sealed-fails-closed {an accept whose first content carries a plaintext fingerprint beside a sealed second one ends the call with security-error, and no badge} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        ::test::callsomemo::romeoOffers
        set sid [::test::callsomemo::juliet_calls]
        ::test::callsomemo::romeoLearnsJuliet
        c conn clear
        c conn feed [::test::callsomemo::session2 session-accept $sid \
            [list [::test::callsomemo::plainFp 66:66:66 active]] \
            [list [::test::callsomemo::sealedFp [::test::callsomemo::romeoSeals DD:EE:FF] active]]]
        ::test::callsomemo::settle
        set term [::test::callsomemo::jingleSent session-terminate]
        list [expr {[::test::callsomemo::remoteSdp] eq ""}] \
             [expr {$term ne "" ? [xsearch $term reason * -get tag] : "no terminate"}] \
             [llength [::test::callsomemo::eventsNamed <Encryption>]] \
             [dict exists [calls_state] $sid]
    } -result {1 security-error 0 0}

test calls-omemo-accept-sealed-beside-no-fingerprint-fails-closed {a sealed fingerprint on one content beside a transport with none is not verified either} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        ::test::callsomemo::romeoOffers
        set sid [::test::callsomemo::juliet_calls]
        ::test::callsomemo::romeoLearnsJuliet
        c conn feed [::test::callsomemo::session2 session-accept $sid \
            {} [list [::test::callsomemo::sealedFp [::test::callsomemo::romeoSeals DD:EE:FF] active]]]
        ::test::callsomemo::settle
        list [llength [::test::callsomemo::eventsNamed <Encryption>]] \
             [dict exists [calls_state] $sid]
    } -result {0 0}

test calls-omemo-accept-sealed-by-two-devices-fails-closed {an accept whose contents were sealed by two different devices ends the call with security-error, and no badge} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        ::test::callsomemo::romeoOffers
        set sid [::test::callsomemo::juliet_calls]
        ::test::callsomemo::romeoLearnsJuliet
        # A second romeo device, listed, seals the video content's
        # fingerprint; the audio one is romeo's announced device's.
        srv put $::test::callsomemo::ROMEO [::xmpp::client::omemo::devicesNode legacy] current \
            [::xmpp::client::omemo::deviceListToNode legacy [list $::test::callsomemo::RDEV 777]]
        c omemo FetchDevicelist $::test::callsomemo::ROMEO legacy [list apply {args {}}]
        ::test::callsomemo::settle
        set other [omemo_peer $::test::callsomemo::ROMEO 777]
        set dev [c omemo device_id]
        $other set_device_list $::test::callsomemo::JBARE legacy [list $dev]
        $other set_device_list $::test::callsomemo::ROMEO legacy [list 777]
        $other set_bundle $::test::callsomemo::JBARE $dev \
            [::xmpp::client::omemo::bundleFromNode \
                [srv item $::test::callsomemo::JBARE [::xmpp::client::omemo::bundlesNode legacy $dev]] legacy]
        set r [$other encrypt legacy [list $::test::callsomemo::JBARE] \
                   [encoding convertto utf-8 DD:EE:FF]]
        $other destroy
        c conn clear
        c conn feed [::test::callsomemo::session2 session-accept $sid \
            [list [::test::callsomemo::sealedFp [::test::callsomemo::romeoSeals DD:EE:FF] active]] \
            [list [::test::callsomemo::sealedFp \
                [::xmpp::client::omemo::encToNode [dict get $r enc]] active]]]
        ::test::callsomemo::settle
        set term [::test::callsomemo::jingleSent session-terminate]
        set failed [lindex [::test::callsomemo::eventsNamed <Failed>] 0]
        list [expr {[::test::callsomemo::remoteSdp] eq ""}] \
             [expr {$term ne "" ? [xsearch $term reason * -get tag] : "no terminate"}] \
             [regexp {two devices} [dict getdef $failed -reason ""]] \
             [llength [::test::callsomemo::eventsNamed <Encryption>]] \
             [dict exists [calls_state] $sid]
    } -result {1 security-error 1 0 0}

# -- Callee --

test calls-omemo-initiate-is-opened-and-accept-sealed {romeo's sealed offer is opened, and our answer goes back sealed} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        ::test::callsomemo::romeoOffers
        ::test::callsomemo::romeoLearnsJuliet
        ::test::callsomemo::romeo_calls tk-c1 \
            [list [::test::callsomemo::sealedFp [::test::callsomemo::romeoSeals AA:BB:CC]]]
        set ev [lindex [::test::callsomemo::eventsNamed <Encryption>] 0]
        mockrtc::fire [::test::callsomemo::pc tk-c1] localDescription \
            sdp $::test::callsomemo::ANSWER sdpType answer
        ::test::callsomemo::settle
        set t [::test::callsomemo::transportOf [::test::callsomemo::jingleSent session-accept]]
        set sealed [xsearch $t fingerprint -ns $::test::callsomemo::NS -get node]
        list [regexp {a=fingerprint:sha-256 AA:BB:CC} [::test::callsomemo::remoteSdp]] \
             [dict get $ev -encryption] [dict get $ev -trust] \
             [xsearch $sealed -get @setup] \
             [expr {[xsearch $t fingerprint -ns $::test::callsomemo::NS_DTLS -get node] eq ""}] \
             [::test::callsomemo::romeoOpens [xsearch $sealed encrypted -get node]]
    } -result {1 omemo undecided active 1 DD:EE:FF}

test calls-omemo-initiate-that-will-not-open-fails-closed {an offer that will not open is acked, then terminated with security-error} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        ::test::callsomemo::romeoOffers
        # Sealed, but the <encrypted/> is missing altogether.
        ::test::callsomemo::romeo_calls tk-c2 \
            [list [j fingerprint -ns $::test::callsomemo::NS -hash sha-256 -setup actpass]]
        set term [::test::callsomemo::jingleSent session-terminate]
        set ack ""
        foreach w [c conn get_written] {
            if {[dict get $w tag] eq "iq" && [xsearch $w -get @type] eq "result"} { set ack $w }
        }
        list [expr {$ack ne ""}] [xsearch $term reason * -get tag] \
             [llength [::test::callsomemo::eventsNamed <Failed>]] \
             [llength [mockrtc::calls create-peer]] \
             [dict exists [calls_state] tk-c2]
    } -result {1 security-error 1 0 0}

test calls-omemo-initiate-not-a-fingerprint-fails-closed {a sealed payload that is not a fingerprint is refused} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        ::test::callsomemo::romeoOffers
        ::test::callsomemo::romeoLearnsJuliet
        ::test::callsomemo::romeo_calls tk-c3 \
            [list [::test::callsomemo::sealedFp [::test::callsomemo::romeoSeals "not a fingerprint"]]]
        set ev [lindex [::test::callsomemo::eventsNamed <Failed>] 0]
        list [xsearch [::test::callsomemo::jingleSent session-terminate] reason * -get tag] \
             [regexp {not a fingerprint} [dict get $ev -reason]] \
             [dict exists [calls_state] tk-c3]
    } -result {security-error 1 0}

# -- A session started without a <proceed/> (calls.tcl, "The direct start") --

# Juliet calls romeo, whose one device takes Jingle calls and does not
# announce XEP-0353: nothing answers the propose, and the session-initiate
# is out and acknowledged.
proc ::test::callsomemo::juliet_calls_directly {{ack 1}} {
    variable ROMEO; variable RFULL; variable JFULL; variable OFFER
    set q [j query -ns http://jabber.org/protocol/disco#info {
        j identity -category client -type pc -name garden
        foreach f [list {*}$::tacky_caps::CALL_FEATURES urn:xmpp:jingle:apps:dtls:0] { j feature -var $f }
    }]
    c conn feed [j presence -from $RFULL -to $JFULL {
        j c -ns http://jabber.org/protocol/caps -hash sha-1 -node http://example.test \
            -ver [c caps HashDiscoQuery $q]
    }]
    foreach w [c conn get_written] {
        if {[xsearch $w -get @to] eq $RFULL && [llength [xsearch $w query -ns http://jabber.org/protocol/disco#info]]} {
            c conn feed [j iq -type result -from $RFULL -to $JFULL -id [xsearch $w -get @id] { j #as-is $q }]
        }
    }
    set ms $::tacky_calls::DIRECT_START_MS
    set ::tacky_calls::DIRECT_START_MS 1
    set sid [c.calls start -to $ROMEO]
    after 40 {set ::test::callsomemo::tick 1}
    vwait ::test::callsomemo::tick
    set ::tacky_calls::DIRECT_START_MS $ms
    if {[dict get [calls_state] $sid direct] == 0} { return $sid }
    answerExtdisco
    mockrtc::fire [pc $sid] localDescription sdp $OFFER sdpType offer
    foreach w [c conn get_written] {
        if {$ack && [xsearch $w jingle -get @action] eq "session-initiate"} {
            c conn feed [j iq -type result -from $RFULL -to $JFULL -id [xsearch $w -get @id]]
        }
    }
    return $sid
}

test calls-omemo-direct-start-is-unsealed-and-said {a first call started without a proceed goes to no announced device: in the clear both ways, encryption none} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        ::test::callsomemo::romeoOffers
        set sid [::test::callsomemo::juliet_calls_directly]
        set t [::test::callsomemo::transportOf [::test::callsomemo::jingleSent session-initiate]]
        c conn feed [::test::callsomemo::session session-accept $sid [list [::test::callsomemo::plainFp DD:EE:FF active]]]
        list [xsearch $t fingerprint -ns $::test::callsomemo::NS_DTLS -get body] \
            [dict get [lindex [::test::callsomemo::eventsNamed <Security>] 0] -encryption] \
            [dict get [calls_state] $sid accepted]
    } -result {AA:BB:CC none 1}

# What a call that may not start directly did after DIRECT_START_MS: the
# session-initiates sent, the peer connections made, its state.
proc ::test::callsomemo::undirected {sid} {
    list [jingleSent session-initiate] [llength [mockrtc::calls create-peer]] \
        [dict get [calls_state] $sid state]
}

test calls-omemo-no-direct-start-to-a-sealed-contact {a contact whose calls were sealed before, now announcing no XEP-0353 and not answering (a server may do both): no unsealed session; the call stays proposed, and a late proceed starts the sealed one} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        ::test::callsomemo::romeoOffers
        c.calls NoteSealed $::test::callsomemo::ROMEO
        set sid [::test::callsomemo::juliet_calls_directly]
        set waited [::test::callsomemo::undirected $sid]
        c conn feed [::test::callsomemo::jmi proceed $sid $::test::callsomemo::RDEV]
        ::test::callsomemo::answerExtdisco
        mockrtc::fire [::test::callsomemo::pc $sid] localDescription sdp $::test::callsomemo::OFFER sdpType offer
        ::test::callsomemo::settle
        set t [::test::callsomemo::transportOf [::test::callsomemo::jingleSent session-initiate]]
        set enc [xsearch $t fingerprint -ns $::test::callsomemo::NS encrypted -get node]
        list $waited [::test::callsomemo::romeoOpens $enc] \
            [llength [xsearch $t fingerprint -ns $::test::callsomemo::NS_DTLS -gather node]]
    } -result {{{} 0 proposed} AA:BB:CC 0}

test calls-omemo-direct-start-proceed-then-accept-before-the-ack {the same device's proceed names its OMEMO device and its accept overtakes its answer to our session-initiate: the accept has to be sealed all the same} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        ::test::callsomemo::romeoOffers
        set sid [::test::callsomemo::juliet_calls_directly 0]
        c conn feed [::test::callsomemo::jmi proceed $sid $::test::callsomemo::RDEV]
        c conn feed [::test::callsomemo::session session-accept $sid [list [::test::callsomemo::plainFp DD:EE:FF active]]]
        list [dict exists [calls_state] $sid] \
            [xsearch [::test::callsomemo::jingleSent session-terminate] reason * -get tag]
    } -result {0 security-error}

test calls-omemo-no-direct-start-before-the-identity-is-loaded {with OMEMO here and its identity not loaded, nothing says which devices are verified: no direct start} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        foreach v [c.omemo.identity info vars] { if {[string match *::Keys $v]} { set k $v } }
        set save [set $k]
        set out [list [c.calls DirectForbidden $::test::callsomemo::ROMEO]]
        set $k ""
        try {
            lappend out [expr {[c.calls DirectForbidden $::test::callsomemo::ROMEO] ne ""}]
        } finally { set $k $save }
    } -result {{} 1}

test calls-omemo-no-direct-start-by-the-stored-record {the record is the account's, kept across restarts: read from the store with nothing in memory, and a store that cannot be read forbids too} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        set first [c.calls DirectForbidden $::test::callsomemo::ROMEO]
        c.calls NoteSealed $::test::callsomemo::ROMEO
        foreach v [c.calls.fingerprints info vars] { if {[string match *::SealedPeers $v]} { set $v {} } }
        set stored [c.calls DirectForbidden $::test::callsomemo::RFULL]
        list $first [string match "*sealed before" $stored]
    } -result {{} 1}

test calls-omemo-no-direct-start-to-a-verified-contact {a contact with a device the user verified, never called before: no unsealed session either, unless the chat's OMEMO is off} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        ::test::callsomemo::romeoOffers
        c omemo prepare_chat -jid $::test::callsomemo::ROMEO
        ::test::callsomemo::settle
        c omemo trust -jid $::test::callsomemo::ROMEO -device $::test::callsomemo::RDEV -state trusted
        set sid [::test::callsomemo::juliet_calls_directly]
        set out [list [::test::callsomemo::undirected $sid]]
        c omemo set_enabled -jid $::test::callsomemo::ROMEO -value 0
        lappend out [c.calls DirectForbidden $::test::callsomemo::ROMEO]
    } -result {{{} 0 proposed} {}}

test calls-omemo-direct-start-late-proceed-with-a-device-is-held-to-it {the device of the direct session announces its OMEMO device in a late proceed: an accept in the clear ends the call, a sealed one is verified} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        ::test::callsomemo::romeoOffers
        ::test::callsomemo::romeoLearnsJuliet
        set out {}
        foreach how {plain sealed} {
            set sid [::test::callsomemo::juliet_calls_directly]
            c conn feed [::test::callsomemo::jmi proceed $sid $::test::callsomemo::RDEV]
            ::test::callsomemo::settle
            set fp [if {$how eq "plain"} {
                ::test::callsomemo::plainFp DD:EE:FF active
            } else {
                ::test::callsomemo::sealedFp [::test::callsomemo::romeoSeals DD:EE:FF] active
            }]
            c conn feed [::test::callsomemo::session session-accept $sid [list $fp]]
            if {[dict exists [calls_state] $sid]} {
                lappend out [dict get [calls_state] $sid encryption]
                c.calls hangup -sid $sid
            } else {
                lappend out [xsearch [::test::callsomemo::jingleSent session-terminate] reason * -get tag]
            }
            c conn clear
        }
        set out
    } -result {security-error omemo}

# -- An OMEMO 2 seal over the whole <fingerprint/> (issue #135) --
#
# Some peers put the whole XEP-0320 element in the envelope's <content/>, so
# that its hash and setup are sealed with the digits, where the draft (and an
# OMEMO 0.3 payload) has the digits as text.

set ::test::callsomemo::FP256 [join [lrepeat 32 AB] :]

# Romeo learns juliet's OMEMO 2 keys from what she published.
proc ::test::callsomemo::romeoLearnsJuliet2 {} {
    variable JBARE; variable ROMEO; variable RDEV
    set dev [c omemo device_id]
    $::R set_device_list $JBARE v2 [list $dev]
    $::R set_device_list $ROMEO v2 [list $RDEV]
    set bundle [srv item $JBARE [::xmpp::client::omemo::bundlesNode v2 $dev] $dev]
    if {$bundle eq ""} { error "juliet published no OMEMO 2 bundle" }
    $::R set_bundle $JBARE $dev [::xmpp::client::omemo::bundleFromNode $bundle v2]
    srv put $ROMEO [::xmpp::client::omemo::devicesNode v2] current \
        [::xmpp::client::omemo::deviceListToNode v2 [list $RDEV]]
    srv put $ROMEO [::xmpp::client::omemo::bundlesNode v2 $RDEV] $RDEV \
        [::xmpp::client::omemo::bundleToNode [$::R bundle v2]]
}

# $nodes sealed by romeo as an envelope's whole <content/>.
proc ::test::callsomemo::romeoSeals2 {nodes} {
    variable JBARE; variable ROMEO
    set env [::tacky::xmpp::sce::serialize [::tacky::xmpp::sce::wrap $nodes -to $JBARE -from $ROMEO]]
    set r [$::R encrypt v2 [list $JBARE] $env]
    if {[dict get $r status] ne "ok"} { error "romeo cannot encrypt: $r" }
    return [::xmpp::client::omemo::encToNode [dict get $r enc]]
}

# The element romeo seals: $args over a good one's attributes, "" for none.
proc ::test::callsomemo::innerFp {args} {
    variable NS_DTLS; variable FP256
    set o [dict merge [list -ns $NS_DTLS -hash sha-256 -setup actpass -body $FP256] $args]
    set opts {}
    dict for {k v} $o { if {$v ne ""} { lappend opts $k $v } }
    return [j fingerprint {*}$opts]
}

# Romeo's call with $fp as its transport's sealed fingerprint: {the DTLS
# lines the backend was given, the peer connections made, how the call was
# ended on the wire, <Failed>'s reason, <Encryption> events}.
proc ::test::callsomemo::sealedOffer {sid fp} {
    romeo_calls $sid [list $fp]
    set lines {}
    foreach l [split [remoteSdp] \n] {
        if {[regexp {^a=(fingerprint|setup):} $l]} { lappend lines [string trim $l] }
    }
    set failed [lindex [eventsNamed <Failed>] 0]
    set term [jingleSent session-terminate]
    list $lines [llength [mockrtc::calls create-peer]] \
        [expr {$term eq "" ? "" : [xsearch $term reason * -get tag]}] \
        [expr {$failed eq "" ? "" : [dict get $failed -reason]}] \
        [llength [eventsNamed <Encryption>]]
}

proc ::test::callsomemo::up2 {} {
    up
    romeoOffers
    romeoLearnsJuliet2
}

test calls-omemo2-sealed-element-is-opened {an OMEMO 2 seal over the whole <fingerprint/> element: its digits, hash and setup reach the backend, and the call is verified} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up2
        set r [::test::callsomemo::sealedOffer tk-e1 [::test::callsomemo::sealedFp \
            [::test::callsomemo::romeoSeals2 [list [::test::callsomemo::innerFp]]]]]
        set ev [lindex [::test::callsomemo::eventsNamed <Encryption>] 0]
        list $r [dict get $ev -encryption] [dict get $ev -device]
    } -result [list [list [list "a=fingerprint:sha-256 $::test::callsomemo::FP256" a=setup:actpass] 1 {} {} 1] \
        omemo $::test::callsomemo::RDEV]

test calls-omemo2-sealed-text-is-opened {an OMEMO 2 seal over the text alone (a <body/>) is read as before} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up2
        lrange [::test::callsomemo::sealedOffer tk-e2 [::test::callsomemo::sealedFp \
            [::test::callsomemo::romeoSeals2 [list [j body -ns jabber:client -body AA:BB:CC]]]]] 0 2
    } -result {{{a=fingerprint:sha-256 AA:BB:CC} a=setup:actpass} 1 {}}

test calls-omemo2-sealed-element-attributes-come-from-inside {an outer element without hash and setup: both are the sealed element's} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up2
        set enc [::test::callsomemo::romeoSeals2 [list [::test::callsomemo::innerFp]]]
        lrange [::test::callsomemo::sealedOffer tk-e3 \
            [j fingerprint -ns $::test::callsomemo::NS { j #as-is $enc }]] 0 2
    } -result [list [list "a=fingerprint:sha-256 $::test::callsomemo::FP256" a=setup:actpass] 1 {}]

# What must end the call, before any peer connection is made: {name what
# the sealed content, the outer attributes, a word of the reason}.
foreach {name what nodes outer why} [list \
    hash-mismatch {the outer hash is not the sealed one (a server rewrote it)} \
        {[::test::callsomemo::innerFp]} {-hash sha-512 -setup actpass} {differs from the one beside} \
    setup-mismatch {the outer setup is not the sealed one} \
        {[::test::callsomemo::innerFp]} {-hash sha-256 -setup passive} {differs from the one beside} \
    no-inner-setup {the sealed element names no setup: the unprotected one does not stand in} \
        {[::test::callsomemo::innerFp -setup {}]} {-hash sha-256 -setup actpass} {no DTLS role} \
    no-inner-hash {the sealed element names no hash: the unprotected one does not stand in} \
        {[::test::callsomemo::innerFp -hash {}]} {-hash sha-256 -setup actpass} {not supported} \
    second-element {two sealed <fingerprint/> elements} \
        {[::test::callsomemo::innerFp] [::test::callsomemo::innerFp -setup active]} \
        {-hash sha-256 -setup actpass} {not a fingerprint} \
    other-element-beside {another element beside the sealed <fingerprint/>} \
        {[::test::callsomemo::innerFp] [j x -ns urn:example:x]} \
        {-hash sha-256 -setup actpass} {not a fingerprint} \
    text-beside {a <body/> with a fingerprint beside the sealed element} \
        {[j body -ns jabber:client -body AA:BB:CC] [::test::callsomemo::innerFp]} \
        {-hash sha-256 -setup actpass} {not a fingerprint} \
    empty-text-beside {an empty <body/> beside the sealed element} \
        {[j body -ns jabber:client] [::test::callsomemo::innerFp]} \
        {-hash sha-256 -setup actpass} {not a fingerprint} \
    wrong-namespace {a sealed <fingerprint/> of another namespace} \
        {[::test::callsomemo::innerFp -ns urn:example:dtls]} {-hash sha-256 -setup actpass} {not a fingerprint} \
    wrong-element {another element of the DTLS namespace} \
        {[j print -ns urn:xmpp:jingle:apps:dtls:0 -hash sha-256 -setup actpass -body $::test::callsomemo::FP256]} \
        {-hash sha-256 -setup actpass} {not a fingerprint} \
    unsupported-hash {a hash that is not one we take, though both sides of the seal name it} \
        {[::test::callsomemo::innerFp -hash md5 -body [join [lrepeat 16 AB] :]]} \
        {-hash md5 -setup actpass} {not supported} \
    digits-of-another-length {digits that are not the hash's length} \
        {[::test::callsomemo::innerFp -body AA:BB:CC]} {-hash sha-256 -setup actpass} {not a sha-256} \
    child-element {a sealed <fingerprint/> with an element inside} \
        {[j fingerprint -ns urn:xmpp:jingle:apps:dtls:0 -hash sha-256 -setup actpass -body $::test::callsomemo::FP256 { j x -ns urn:example:x }]} \
        {-hash sha-256 -setup actpass} {not a fingerprint} \
    nothing-sealed {an envelope with nothing in it} \
        {} {-hash sha-256 -setup actpass} {not a fingerprint} \
] {
    test calls-omemo2-sealed-element-$name-fails-closed "$what: security-error, and no peer connection" \
        {*}$::test::callsomemo::env -body [string map [list @NODES@ $nodes @OUTER@ $outer @WHY@ $why] {
            ::test::callsomemo::up2
            set enc [::test::callsomemo::romeoSeals2 [list @NODES@]]
            set r [::test::callsomemo::sealedOffer tk-e4 \
                [j fingerprint -ns $::test::callsomemo::NS @OUTER@ { j #as-is $enc }]]
            set reason [lindex $r 3]
            list [lindex $r 0] [lindex $r 1] [lindex $r 2] \
                [expr {[string match "*@WHY@*" $reason] ? "why" : $reason}] [lindex $r 4]
        }] -result {{} 0 security-error why 0}
}
unset -nocomplain name what nodes outer why

test calls-omemo2-two-sealed-elements-in-a-transport-fail-closed {a transport with two sealed fingerprints, each of which would open, is ambiguous and ends the call} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up2
        set fps {}
        foreach setup {actpass active} {
            lappend fps [::test::callsomemo::sealedFp \
                [::test::callsomemo::romeoSeals2 [list [::test::callsomemo::innerFp -setup $setup]]] $setup]
        }
        ::test::callsomemo::romeo_calls tk-e5 $fps
        list [llength [mockrtc::calls create-peer]] \
            [xsearch [::test::callsomemo::jingleSent session-terminate] reason * -get tag]
    } -result {0 security-error}

test calls-omemo2-two-encrypted-in-a-fingerprint-fail-closed {a sealed fingerprint holding two <encrypted/> is ambiguous and ends the call} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up2
        set one [::test::callsomemo::romeoSeals2 [list [::test::callsomemo::innerFp]]]
        set two [::test::callsomemo::romeoSeals2 [list [::test::callsomemo::innerFp]]]
        ::test::callsomemo::romeo_calls tk-e6 [list [j fingerprint -ns $::test::callsomemo::NS \
            -hash sha-256 -setup actpass { j #as-is $one; j #as-is $two }]]
        list [llength [mockrtc::calls create-peer]] \
            [xsearch [::test::callsomemo::jingleSent session-terminate] reason * -get tag]
    } -result {0 security-error}

test calls-omemo-legacy-sealed-element-fails-closed {under OMEMO 0.3, whose payload is text, an element written out as that text is no fingerprint} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        ::test::callsomemo::romeoOffers
        ::test::callsomemo::romeoLearnsJuliet
        set r [::test::callsomemo::sealedOffer tk-e7 [::test::callsomemo::sealedFp [::test::callsomemo::romeoSeals \
            "<fingerprint xmlns='urn:xmpp:jingle:apps:dtls:0' hash='sha-256' setup='actpass'>$::test::callsomemo::FP256</fingerprint>"]]]
        list [lindex $r 1] [lindex $r 2]
    } -result {0 security-error}

test calls-omemo-callee-plain-offer-stays-plain {a peer that seals nothing gets an answer in the clear} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        ::test::callsomemo::romeoOffers
        ::test::callsomemo::romeo_calls tk-c4 [list [::test::callsomemo::plainFp AA:BB:CC]] 0
        mockrtc::fire [::test::callsomemo::pc tk-c4] localDescription \
            sdp $::test::callsomemo::ANSWER sdpType answer
        ::test::callsomemo::settle
        set t [::test::callsomemo::transportOf [::test::callsomemo::jingleSent session-accept]]
        list [xsearch $t fingerprint -ns $::test::callsomemo::NS_DTLS -get body] \
             [llength [::test::callsomemo::eventsNamed <Encryption>]]
    } -result {DD:EE:FF 0}

# -- The SAS (the file header of calls.tcl, "The SAS") --

test calls-sas-is-order-free-and-seven-emoji {the SAS is SHA-256 over the sorted normalised fingerprints, seven six-bit indices} -body {
    set a [calls_sas AA:BB:CC DD:EE:FF]
    set b [calls_sas dd:ee:ff "AA BB CC"]
    # SHA-256("AABBCCDDEEFF") = 5c7d3... : the first 48 bits read six at a time.
    binary scan [::sha2::sha256 -bin AABBCCDDEEFF] B48 bits
    set want {}
    for {set i 0} {$i < 7} {incr i} {
        lappend want [scan [string range $bits [expr {$i * 6}] [expr {$i * 6 + 5}]] %b]
    }
    list [llength $a] [expr {$a eq $b}] [expr {$a eq $want}] \
         [llength [calls_sas_emoji $a]] [llength $::tacky_calls::SAS_EMOJI] \
         [calls_sas_emoji {0 63}] [calls_sas_names {36 41}]
} -result {7 1 1 7 64 {🐶 📌} {{Thumbs Up} {Light Bulb}}}

test calls-omemo-security-event-with-omemo {a sealed accept yields one <Security> with the verdict, both fingerprints and the emoji} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        ::test::callsomemo::romeoOffers
        set sid [::test::callsomemo::juliet_calls]
        ::test::callsomemo::romeoLearnsJuliet
        c conn feed [::test::callsomemo::session session-accept $sid \
            [list [::test::callsomemo::sealedFp [::test::callsomemo::romeoSeals DD:EE:FF] active]]]
        set evs [::test::callsomemo::eventsNamed <Security>]
        set ev [lindex $evs 0]
        set row [lindex [c.calls list] 0]
        list [llength $evs] [dict get $ev -encryption] [dict get $ev -trust] \
             [dict get $ev -dtls_local] [dict get $ev -dtls_remote] \
             [expr {[dict get $ev -sas] eq [calls_sas AA:BB:CC DD:EE:FF]}] \
             [llength [dict get $ev -sas_emoji]] [llength [dict get $ev -sas_names]] \
             [expr {[dict get $row sas] eq [dict get $ev -sas]}] [llength [dict get $row sas_emoji]]
    } -result {1 omemo undecided AA:BB:CC DD:EE:FF 1 7 7 1 7}

test calls-omemo-security-event-in-the-clear {a plaintext accept yields the <Security> too, with encryption none} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        set sid [::test::callsomemo::juliet_calls 0]
        c conn feed [::test::callsomemo::session session-accept $sid \
            [list [::test::callsomemo::plainFp DD:EE:FF active]]]
        set evs [::test::callsomemo::eventsNamed <Security>]
        set ev [lindex $evs 0]
        list [llength $evs] [dict get $ev -encryption] [dict get $ev -device] [dict get $ev -trust] \
             [expr {[dict get $ev -sas] eq [calls_sas AA:BB:CC DD:EE:FF]}] \
             [llength [::test::callsomemo::eventsNamed <Encryption>]]
    } -result {1 none {} {} 1 0}

test calls-omemo-security-event-callee {the callee's <Security> follows its own answer, after the peer's offer was opened} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        ::test::callsomemo::romeoOffers
        ::test::callsomemo::romeoLearnsJuliet
        ::test::callsomemo::romeo_calls tk-s1 \
            [list [::test::callsomemo::sealedFp [::test::callsomemo::romeoSeals AA:BB:CC]]]
        set before [llength [::test::callsomemo::eventsNamed <Security>]]
        mockrtc::fire [::test::callsomemo::pc tk-s1] localDescription \
            sdp $::test::callsomemo::ANSWER sdpType answer
        ::test::callsomemo::settle
        set ev [lindex [::test::callsomemo::eventsNamed <Security>] 0]
        list $before [llength [::test::callsomemo::eventsNamed <Security>]] \
             [dict get $ev -encryption] [dict get $ev -dtls_local] [dict get $ev -dtls_remote] \
             [expr {[dict get $ev -sas] eq [calls_sas DD:EE:FF AA:BB:CC]}]
    } -result {0 1 omemo DD:EE:FF AA:BB:CC 1}

# -- The SAS over every content (interop #29 c1747) --
#
# An audio+video offer whose contents carry two certificates' fingerprints,
# and a callee's accept with one per content: the SAS is over every
# distinct fingerprint of each side, so a fingerprint swapped on a second
# content changes the seven too. One certificate for every content (what
# libtacky, browsers and Dino send) gives the SAS of the first alone, the
# one older peers compute.
set ::test::callsomemo::OFFER2 "v=0\r\no=- 1 1 IN IP4 0.0.0.0\r\ns=-\r\nt=0 0\r\na=group:BUNDLE audio video\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=rtpmap:111 opus/48000/2\r\na=ice-ufrag:abc\r\na=ice-pwd:xyzxyzxyzxyz\r\na=fingerprint:sha-256 AA:BB:CC\r\na=setup:actpass\r\na=mid:audio\r\na=sendrecv\r\nm=video 9 UDP/TLS/RTP/SAVPF 96\r\nc=IN IP4 0.0.0.0\r\na=rtpmap:96 VP8/90000\r\na=ice-ufrag:abc\r\na=ice-pwd:xyzxyzxyzxyz\r\na=fingerprint:sha-256 44:55:66\r\na=setup:actpass\r\na=mid:video\r\na=sendrecv\r\n"

proc ::test::callsomemo::juliet_calls_video {} {
    variable ROMEO; variable OFFER2
    set sid [c.calls start -to $ROMEO -video 1]
    c conn feed [jmi proceed $sid ""]
    answerExtdisco
    mockrtc::fire [pc $sid] localDescription sdp $OFFER2 sdpType offer
    settle
    return $sid
}

test calls-sas-covers-every-content {the SAS covers each side's fingerprint on every content, not the first content's alone} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        set sid [::test::callsomemo::juliet_calls_video]
        c conn feed [::test::callsomemo::session2 session-accept $sid \
            [list [::test::callsomemo::plainFp DD:EE:FF active]] \
            [list [::test::callsomemo::plainFp 11:22:33 active]]]
        ::test::callsomemo::settle
        set ev [lindex [::test::callsomemo::eventsNamed <Security>] 0]
        list [expr {[dict get $ev -sas] eq [calls_sas AA:BB:CC 44:55:66 DD:EE:FF 11:22:33]}] \
             [expr {[dict get $ev -sas] eq [calls_sas AA:BB:CC DD:EE:FF]}] \
             [dict get $ev -dtls_local] [dict get $ev -dtls_remote]
    } -result {1 0 AA:BB:CC DD:EE:FF}

test calls-sas-one-certificate-is-the-first-contents {contents sharing one fingerprint on each side give the SAS older peers compute from the first content alone} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        set sid [::test::callsomemo::juliet_calls_video]
        c conn feed [::test::callsomemo::session2 session-accept $sid \
            [list [::test::callsomemo::plainFp DD:EE:FF active]] \
            [list [::test::callsomemo::plainFp dd:ee:ff active]]]
        ::test::callsomemo::settle
        set ev [lindex [::test::callsomemo::eventsNamed <Security>] 0]
        list [expr {[dict get $ev -sas] eq [calls_sas AA:BB:CC 44:55:66 DD:EE:FF]}] \
             [expr {[calls_sas_from {AA:BB:CC aa:bb:cc} {DD:EE:FF}] eq [calls_sas AA:BB:CC DD:EE:FF]}]
    } -result {1 1}

# -- The SAS commitment (calls.tcl, "The SAS commitment"; the audit of
# 2026-12-07, M5/E4: 42 bits with no commitment) --

namespace eval ::test::callsomemo {
    variable NS_SAS https://ns.another.im/jingle/sas-commit/0
}

# Romeo's JMI message with one SAS element of $tag ("commit" carries the
# hash attribute).
proc ::test::callsomemo::jmiSas {action sid tag body} {
    variable RFULL; variable JFULL; variable NS_JMI; variable NS_SAS
    return [j message -from $RFULL -to $JFULL -type chat {
        j $action -ns $NS_JMI -id $sid {
            if {$action eq "propose"} {
                j description -ns urn:xmpp:jingle:apps:rtp:1 -media audio
            }
            if {$tag eq "commit"} {
                j commit -ns $NS_SAS -hash sha-256 -body $body
            } elseif {$tag ne ""} {
                j $tag -ns $NS_SAS -body $body
            }
        }
    }]
}

# Romeo's session-initiate with a plaintext fingerprint and, unless "",
# his revealed nonce.
proc ::test::callsomemo::initiateRevealing {sid reveal} {
    variable NS_SAS
    set iq [session session-initiate $sid [list [plainFp AA:BB:CC]]]
    if {$reveal ne ""} {
        set jg [xsearch $iq jingle -ns urn:xmpp:jingle:1 -get node]
        dict lappend jg children [j reveal -ns $NS_SAS -body $reveal]
        dict set iq children [list $jg]
    }
    return $iq
}

# The SAS element of $tag in the last JMI $action juliet wrote: {attrs body}.
proc ::test::callsomemo::sentSas {action tag} {
    variable NS_SAS
    set found ""
    foreach w [c conn get_written] {
        set el [xsearch $w $action -ns urn:xmpp:jingle-message:0 $tag -ns $NS_SAS -get node]
        if {$el ne ""} { set found $el }
    }
    return $found
}

# The peer's certificate as a 32-byte fingerprint, and another.
set ::test::callsomemo::FPB [join [lrepeat 32 DD] :]
set ::test::callsomemo::FPX [join [lrepeat 32 EE] :]

# The backend makes certificates ahead (webrtc's and datachannel's
# `certificate`), its next ones those of $fps.
proc ::test::callsomemo::certs {fps} {
    mockrtc::caps {certificate 1}
    mockrtc::certs $fps
    tacky_media_reopen
}

# Romeo's proceed answering a commitment: his nonce and the fingerprint he
# binds ("" leaves either out).
proc ::test::callsomemo::proceedBinding {sid nonce fp} {
    variable RFULL; variable JFULL; variable NS_JMI; variable NS_SAS
    return [j message -from $RFULL -to $JFULL -type chat {
        j proceed -ns $NS_JMI -id $sid {
            if {$nonce ne ""} { j nonce -ns $NS_SAS -body $nonce }
            if {$fp ne ""} { j fingerprint -ns $NS_SAS -hash sha-256 -body $fp }
        }
    }]
}

# Juliet calls romeo with certificates made ahead; romeo's proceed binds
# $fp with nonce $nB. Returns the sid once the session-initiate is out.
proc ::test::callsomemo::juliet_calls_bound {nB fp} {
    variable ROMEO; variable OFFER
    certs {AA:BB:CC}
    set sid [c.calls start -to $ROMEO]
    c conn feed [proceedBinding $sid $nB $fp]
    answerExtdisco
    mockrtc::fire [pc $sid] localDescription sdp $OFFER sdpType offer
    settle
    return $sid
}

proc ::test::callsomemo::failReason {} {
    set f [lindex [eventsNamed <Failed>] 0]
    if {$f eq ""} { return "" }
    return [dict get $f -reason]
}

test calls-sas-commitment-caller {the caller commits in its propose to a nonce and the fingerprint of a certificate made before its pc, takes the callee's nonce and bound fingerprint from the proceed, makes its pc with that certificate, reveals its nonce, and shows the committed SAS: eight emoji} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        set nB [string repeat b 64]
        set sid [::test::callsomemo::juliet_calls_bound $nB $::test::callsomemo::FPB]
        set commit [::test::callsomemo::sentSas propose commit]
        set nA [xsearch [::test::callsomemo::jingleSent session-initiate] reveal -ns $::test::callsomemo::NS_SAS -get body]
        set cp [lindex [mockrtc::calls create-peer] end]
        c conn feed [::test::callsomemo::session session-accept $sid \
            [list [::test::callsomemo::plainFp $::test::callsomemo::FPB active]]]
        set ev [lindex [::test::callsomemo::eventsNamed <Security>] 0]
        list [xsearch $commit -get @hash] [expr {[xsearch $commit -get body] eq [calls_sas_commitment $nA AA:BB:CC]}] \
            [dict get [lrange $cp 1 end] -certificate] \
            [dict get $ev -sas_committed] [llength [dict get $ev -sas]] \
            [expr {[dict get $ev -sas] eq [calls_sas_committed [list $nA $nB] {AA:BB:CC} [list $::test::callsomemo::FPB]]}] \
            [dict get [lindex [c.calls list] 0] sas_committed]
    } -result {sha-256 1 {MOCK PEM AA:BB:CC} 1 8 1 1}

test calls-sas-commitment-caller-fingerprint-swapped-after-proceed-fails-closed {a session-accept whose fingerprint is not the one the proceed bound (a party in the middle grinding a certificate of its own after the caller's nonce was out) fails the call with security-error, and no SAS is shown} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        set sid [::test::callsomemo::juliet_calls_bound [string repeat b 64] $::test::callsomemo::FPB]
        c conn feed [::test::callsomemo::session session-accept $sid \
            [list [::test::callsomemo::plainFp $::test::callsomemo::FPX active]]]
        list [::test::callsomemo::failReason] \
            [xsearch [::test::callsomemo::jingleSent session-terminate] reason security-error -get tag] \
            [llength [::test::callsomemo::eventsNamed <Security>]]
    } -result {{the peer's DTLS fingerprint is not the one its proceed bound} security-error 0}

test calls-sas-commitment-caller-without-a-binding-back {a proceed with no nonce, or a nonce and no fingerprint (an older peer, or a server that stripped them): nothing revealed, the older seven, sas_committed false} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        set out {}
        foreach {nB fp} [list "" "" [string repeat b 64] ""] {
            set ::_emitted {}
            c conn clear
            set sid [::test::callsomemo::juliet_calls_bound $nB $fp]
            set revealed [xsearch [::test::callsomemo::jingleSent session-initiate] reveal -ns $::test::callsomemo::NS_SAS -get node]
            c conn feed [::test::callsomemo::session session-accept $sid \
                [list [::test::callsomemo::plainFp DD:EE:FF active]]]
            set ev [lindex [::test::callsomemo::eventsNamed <Security>] 0]
            lappend out [list $revealed [dict get $ev -sas_committed] [expr {[dict get $ev -sas] eq [calls_sas AA:BB:CC DD:EE:FF]}]]
            c.calls hangup -sid $sid
        }
        set out
    } -result {{{} 0 1} {{} 0 1}}

test calls-sas-commitment-caller-backend-without-certificates {a backend that makes no certificate ahead (the host's, the page's): no commitment in the propose, the older SAS} \
    {*}$::test::callsomemo::env -body {
        tacky_media_reopen
        ::test::callsomemo::up
        set sid [c.calls start -to $::test::callsomemo::ROMEO]
        ::test::callsomemo::sentSas propose commit
    } -result {}

test calls-sas-commitment-that-does-not-read-is-none {a proceed whose nonce or fingerprint is not one, a propose whose commitment is no hash, a backend that fails to make the certificate: the older SAS, the call going on} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        set out {}
        foreach {nB fp} [list notanonce $::test::callsomemo::FPB [string repeat b 64] AA:BB] {
            set sid [::test::callsomemo::juliet_calls_bound $nB $fp]
            lappend out [xsearch [::test::callsomemo::jingleSent session-initiate] reveal -ns $::test::callsomemo::NS_SAS -get node] \
                [dict get [calls_state] $sid sas_committed]
            c.calls hangup -sid $sid
        }
        c conn clear
        c conn feed [::test::callsomemo::jmiSas propose tk-sasn commit nothex]
        c.calls accept -sid tk-sasn
        lappend out [::test::callsomemo::sentSas proceed nonce] [dict get [calls_state] tk-sasn state]
        c.calls hangup -sid tk-sasn
        c conn clear
        mockrtc::fail generate-certificate "no entropy"
        set sid [c.calls start -to $::test::callsomemo::ROMEO]
        lappend out [::test::callsomemo::sentSas propose commit] [dict get [calls_state] $sid state]
    } -result {{} 0 {} 0 {} proceeded {} proposed}

# Romeo rings juliet with a commitment to nonce $nA and fingerprint $fpA;
# she accepts with certificates made ahead ($mine).
proc ::test::callsomemo::romeo_rings_committed {sid nA fpA mine} {
    certs [list $mine]
    c conn feed [jmiSas propose $sid commit [calls_sas_commitment $nA $fpA]]
    settle
    c.calls accept -sid $sid
}

test calls-sas-commitment-callee {the callee answers a commitment with its nonce and the fingerprint of a certificate made before its pc, makes the pc with it, checks the caller's revealed nonce and fingerprint against the commitment, and shows the committed SAS} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        set sid tk-sasc1
        set nA [string repeat a 64]
        ::test::callsomemo::romeo_rings_committed $sid $nA AA:BB:CC DD:EE:FF
        set nB [xsearch [::test::callsomemo::sentSas proceed nonce] -get body]
        set bound [xsearch [::test::callsomemo::sentSas proceed fingerprint] -get body]
        c conn feed [::test::callsomemo::initiateRevealing $sid $nA]
        catch {::test::callsomemo::answerExtdisco}
        ::test::callsomemo::settle
        set cp [lindex [mockrtc::calls create-peer] end]
        mockrtc::fire [::test::callsomemo::pc $sid] localDescription sdp $::test::callsomemo::ANSWER sdpType answer
        ::test::callsomemo::settle
        set ev [lindex [::test::callsomemo::eventsNamed <Security>] 0]
        list [string length $nB] $bound [dict get [lrange $cp 1 end] -certificate] [::test::callsomemo::failReason] \
            [dict get $ev -sas_committed] \
            [expr {[dict get $ev -sas] eq [calls_sas_committed [list $nA $nB] {DD:EE:FF} {AA:BB:CC}]}]
    } -result {64 DD:EE:FF {MOCK PEM DD:EE:FF} {} 1 1}

test calls-sas-commitment-callee-wrong-reveal-fails-closed {a revealed nonce that is not the committed one fails the call with security-error} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        ::test::callsomemo::romeo_rings_committed tk-sasc2 [string repeat a 64] AA:BB:CC DD:EE:FF
        c conn feed [::test::callsomemo::initiateRevealing tk-sasc2 [string repeat c 64]]
        list [::test::callsomemo::failReason] [xsearch [::test::callsomemo::jingleSent session-terminate] reason security-error -get tag]
    } -result {{the caller's SAS nonce and DTLS fingerprint do not match its commitment} security-error}

test calls-sas-commitment-callee-fingerprint-not-committed-fails-closed {the right nonce beside a fingerprint the commitment did not cover (a party in the middle that swapped the caller's) fails the call} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        set nA [string repeat a 64]
        ::test::callsomemo::romeo_rings_committed tk-sasc4 $nA 11:22:33 DD:EE:FF
        c conn feed [::test::callsomemo::initiateRevealing tk-sasc4 $nA]
        ::test::callsomemo::failReason
    } -result {the caller's SAS nonce and DTLS fingerprint do not match its commitment}

test calls-sas-commitment-callee-no-reveal-fails-closed {a caller that committed and then revealed nothing (a server stripping it, to force the older SAS) fails the call} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        ::test::callsomemo::romeo_rings_committed tk-sasc3 [string repeat a 64] AA:BB:CC DD:EE:FF
        c conn feed [::test::callsomemo::initiateRevealing tk-sasc3 ""]
        ::test::callsomemo::failReason
    } -result {the caller committed to a SAS nonce and did not reveal it}

test calls-sas-commitment-callee-backend-not-using-the-certificate-fails {our answer carrying another fingerprint than the one the proceed bound (a backend that did not use the certificate) fails the call rather than show a SAS over it} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        set nA [string repeat a 64]
        ::test::callsomemo::romeo_rings_committed tk-sasc5 $nA AA:BB:CC 11:22:33
        c conn feed [::test::callsomemo::initiateRevealing tk-sasc5 $nA]
        catch {::test::callsomemo::answerExtdisco}
        ::test::callsomemo::settle
        mockrtc::fire [::test::callsomemo::pc tk-sasc5] localDescription sdp $::test::callsomemo::ANSWER sdpType answer
        ::test::callsomemo::settle
        list [::test::callsomemo::failReason] [llength [::test::callsomemo::eventsNamed <Security>]]
    } -result {{our DTLS fingerprint is not the one bound for the call} 0}

test calls-sas-commitment-callee-without-certificates-answers-none {a callee whose backend makes no certificate ahead sends no nonce, expects no reveal, and shows the older SAS} \
    {*}$::test::callsomemo::env -body {
        tacky_media_reopen
        ::test::callsomemo::up
        c conn feed [::test::callsomemo::jmiSas propose tk-sasc6 commit [calls_sas_commitment [string repeat a 64] AA:BB:CC]]
        ::test::callsomemo::settle
        c.calls accept -sid tk-sasc6
        set n [::test::callsomemo::sentSas proceed nonce]
        c conn feed [::test::callsomemo::initiateRevealing tk-sasc6 ""]
        list $n [::test::callsomemo::failReason]
    } -result {{} {}}

test calls-sas-committed-is-eight-and-order-free {the committed SAS: eight indices, the same whichever side is local and whatever order the nonces come in, and not the older seven; the commitment covers the nonce and the fingerprint} -body {
    set a [calls_sas_committed {n1 n2} {AA:BB} {CC:DD}]
    list [llength $a] [expr {$a eq [calls_sas_committed {n2 n1} {cc:dd} {AA:BB}]}] \
        [expr {[lrange $a 0 6] eq [calls_sas AA:BB CC:DD]}] [expr {$a eq [calls_sas_committed {n1 n3} {AA:BB} {CC:DD}]}] \
        [expr {[calls_sas_commitment n1 AA:BB] eq [calls_sas_commitment n1 aabb]}] \
        [expr {[calls_sas_commitment n1 AA:BB] eq [calls_sas_commitment n1 AA:BC]}]
} -result {8 1 0 0 1 0}

# -- A video added while keys are fetched --

# Romeo's change of the session: a video of his, or the removal of one.
proc ::test::callsomemo::changes {action sid name {fp ""} {creator responder}} {
    variable RFULL; variable JFULL
    return [j iq -type set -from $RFULL -to $JFULL -id s[incr ::test::callsomemo::seq] {
        j jingle -ns urn:xmpp:jingle:1 -action $action -sid $sid {
            j content -creator $creator -name $name -senders both {
                if {$fp ne ""} {
                    j description -ns urn:xmpp:jingle:apps:rtp:1 -media video {
                        j payload-type -id 96 -name VP8 -clockrate 90000
                    }
                    j transport -ns urn:xmpp:jingle:transports:ice-udp:1 -ufrag def -pwd defdefdefdef { j #as-is $fp }
                }
            }
        }
    }]
}

# Romeo's list of devices, told as a PEP event.
proc ::test::callsomemo::romeoListed {devices} {
    variable ROMEO; variable JFULL
    set node [::xmpp::client::omemo::devicesNode legacy]
    set list [::xmpp::client::omemo::deviceListToNode legacy $devices]
    srv put $ROMEO $node current $list
    c conn feed [j message -type headline -from $ROMEO -to $JFULL {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node $node { j item -id current { j #as-is $list } }
        }
    }]
}

test calls-omemo-a-later-description-by-another-device-fails-closed {in a call that stands, a content-add, a content-accept and a transport-info's fingerprint sealed by another device of the peer's than the one in it each end it with security-error} \
    {*}$::test::callsomemo::env -body {
        ::test::callsomemo::up
        ::test::callsomemo::romeoOffers
        ::test::callsomemo::settle
        ::test::callsomemo::romeoLearnsJuliet
        set out {}
        foreach action {content-add content-accept transport-info} name {v1 v1 audio} creator {responder initiator initiator} {
            set sid [::test::callsomemo::juliet_calls]
            c conn feed [::test::callsomemo::session session-accept $sid \
                [list [::test::callsomemo::sealedFp [::test::callsomemo::romeoSeals DD:EE:FF] active]]]
            ::test::callsomemo::settle
            lappend out [dict exists [calls_state] $sid]
            c conn clear
            c conn feed [::test::callsomemo::changes $action $sid $name \
                [::test::callsomemo::sealedFp [::test::callsomemo::newcomerSeals DD:EE:FF]] $creator]
            ::test::callsomemo::settle
            lappend out [::test::callsomemo::endedBySealer $sid]
            catch {c.calls hangup -sid $sid}
        }
        set out
    } -result {1 {security-error 1 0} 1 {security-error 1 0} 1 {security-error 1 0}}

# Our content-accepts of $sid so far.
proc ::test::callsomemo::accepts {sid} {
    llength [lmap w [c conn get_written] {
        if {[xsearch $w jingle -get @action] ne "content-accept" || [xsearch $w jingle -get @sid] ne $sid} continue
        set w
    }]
}

test calls-omemo-a-video-taken-back-while-keys-come-is-not-accepted {a video of the peer's accepted while the key of the device in the call has to be fetched again waits for it; taken back meanwhile, no content-accept goes when the key is there; not taken back, it does} \
    {*}$::test::callsomemo::env -body {
        set out {}
        mockrtc::caps {renegotiate 1 autoAnswer 0}
        tacky_media_reopen
        ::test::callsomemo::up
        ::test::callsomemo::romeoOffers
        ::test::callsomemo::settle
        ::test::callsomemo::romeoLearnsJuliet
        set device 5151
        # The device's session and key are in hand in a call that stands:
        # $::keysOut 1 is an omemo that lost them and asks for them again.
        set ::keysOut 0
        rename ::c.omemo ::c.omemo.real
        proc ::c.omemo {method args} {
            if {$method eq "encryptFor" && $::keysOut} {
                return -code error -errorcode TACKY_OMEMO_NOT_READY "fetching the key"
            }
            ::c.omemo.real $method {*}$args
        }
        foreach back {1 0} {
            set ::tacky_calls::KEY_WAIT_STEP_MS 1
            set sid [::test::callsomemo::juliet_calls]
            c conn feed [::test::callsomemo::session session-accept $sid \
                [list [::test::callsomemo::sealedFp [::test::callsomemo::romeoSeals DD:EE:FF] active]]]
            ::test::callsomemo::settle
            c.calls OnPcState $sid connected
            # A new device of his, its bundle asked for and never answered:
            # nothing in the call waits for that one (#206).
            incr device
            srv mute [::xmpp::client::omemo::bundlesNode legacy $device]
            ::test::callsomemo::romeoListed [list $::test::callsomemo::RDEV $device]
            set ::keysOut 1
            c conn feed [::test::callsomemo::changes content-add $sid v1 \
                [::test::callsomemo::sealedFp [::test::callsomemo::romeoSeals DD:EE:FF]]]
            set ::tacky_calls::KEY_WAIT_STEP_MS 40
            mockrtc::fire [::test::callsomemo::pc $sid] localDescription \
                sdp [string map {setup:actpass setup:active mid:video mid:v1 "audio video" "audio v1"} \
                    $::test::callsomemo::OFFER2] sdpType answer
            lappend out [::test::callsomemo::accepts $sid]
            if {$back} { c conn feed [::test::callsomemo::changes content-remove $sid v1] }
            set ::keysOut 0
            for {set i 0} {$i < 8} {incr i} {
                srv answer probe $::test::callsomemo::JBARE
                after 20
                update
            }
            lappend out [::test::callsomemo::accepts $sid] [dict exists [calls_state] $sid]
            catch {c.calls hangup -sid $sid}
        }
        rename ::c.omemo {}
        rename ::c.omemo.real ::c.omemo
        unset ::keysOut
        set out
    } -result {0 0 1 0 1 1}
