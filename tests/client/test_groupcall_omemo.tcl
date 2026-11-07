# Sealed group-call legs (groupcall.tcl's header, "Sealed legs"): our OMEMO
# device in our <muji/>, a participant's taken from the room's presence of
# them, and a leg sealed as a one-to-one call is when both announced. Real
# ratchets, as test_calls_omemo.tcl has them: juliet is a tacky_client with
# the real omemo module over a fake PEP server, romeo an omemo_test_peer on
# the same ratchet, so what juliet seals romeo opens with his own keys. bob
# announces nothing, as Dino and Movim do. The media is tacky::mockmedia.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::callshelpers
package require tacky::mockmedia
package require tacky::omemoharness

namespace eval ::test::gcomemo {
    variable JBARE  juliet@capulet.lit
    variable JFULL  juliet@capulet.lit/balcony
    variable ROMEO  romeo@montague.lit
    variable RFULL  romeo@montague.lit/garden
    variable RDEV   4242
    variable BOB    bob@example.com/desk
    variable ROOM   room@muc.example.com
    variable NS     http://gultsch.de/xmpp/drafts/omemo/dlts-srtp-verification
    variable NS_DTLS urn:xmpp:jingle:apps:dtls:0
    variable NS_MUJI urn:xmpp:jingle:muji:0
    variable OPUS   {-id 111 -name opus -clockrate 48000 -channels 2}
    variable seq 0
    # Our offer and romeo's answer, each with a fingerprint of its own.
    variable OFFER "v=0\r\no=- 1 1 IN IP4 0.0.0.0\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=rtpmap:111 opus/48000/2\r\na=ice-ufrag:abc\r\na=ice-pwd:xyzxyzxyzxyz\r\na=fingerprint:sha-256 AA:BB:CC\r\na=setup:actpass\r\na=mid:audio\r\na=sendrecv\r\n"
    variable ANSWER "v=0\r\no=- 1 1 IN IP4 0.0.0.0\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=rtpmap:111 opus/48000/2\r\na=ice-ufrag:def\r\na=ice-pwd:defdefdefdef\r\na=fingerprint:sha-256 DD:EE:FF\r\na=setup:active\r\na=mid:audio\r\na=sendrecv\r\n"
}

snit::type gc_omemo_probe {
    option -client -default ""
    method written {} { return [$options(-client) conn get_written] }
    method feed {stanza} { $options(-client) conn feed $stanza }
    method clear {} { $options(-client) conn clear }
}

set ::test::gcomemo::env [tacky_env -mock conn -capture-emit 1 \
    -backend-client {-host capulet.lit -port 5222
                  -username juliet -password pass -resource balcony
                  -owner ::tacky} \
    -extra-setup {
        mockmedia::reset
        ::tacky::media open mock
        omemo_fake_server create srv
        gc_omemo_probe create probe -client c
        set ::R [omemo_peer $::test::gcomemo::ROMEO $::test::gcomemo::RDEV]
        set ::test::gcomemo::step $::tacky_calls::KEY_WAIT_STEP_MS
        set ::tacky_calls::KEY_WAIT_STEP_MS 1
    } -extra-cleanup {
        set ::tacky_calls::KEY_WAIT_STEP_MS $::test::gcomemo::step
        catch {$::R destroy}
        unset -nocomplain ::R
        catch {probe destroy}
        catch {srv destroy}
    }]

# -- Helpers --

proc ::test::gcomemo::up {} {
    variable JFULL
    c conn configure -bound-jid $JFULL
    c conn fire_ready 0
    settle
}

# Answer what juliet wrote to the PEP server and let timers run.
proc ::test::gcomemo::settle {} {
    variable JBARE
    for {set i 0} {$i < 40} {incr i} {
        after 2
        update
        if {[srv answer probe $JBARE] == 0} return
    }
}

proc ::test::gcomemo::romeoOffers {} {
    variable ROMEO; variable RDEV
    srv put $ROMEO [::xmpp::client::omemo::devicesNode legacy] current \
        [::xmpp::client::omemo::deviceListToNode legacy [list $RDEV]]
    srv put $ROMEO [::xmpp::client::omemo::bundlesNode legacy $RDEV] current \
        [::xmpp::client::omemo::bundleToNode [$::R bundle legacy]]
}

proc ::test::gcomemo::romeoLearnsJuliet {} {
    variable JBARE; variable ROMEO; variable RDEV
    set dev [c omemo device_id]
    $::R set_device_list $JBARE legacy [list $dev]
    $::R set_device_list $ROMEO legacy [list $RDEV]
    set bundle [srv item $JBARE [::xmpp::client::omemo::bundlesNode legacy $dev] current]
    $::R set_bundle $JBARE $dev [::xmpp::client::omemo::bundleFromNode $bundle legacy]
}

proc ::test::gcomemo::romeoSeals {text} {
    variable JBARE
    set r [$::R encrypt legacy [list $JBARE] [encoding convertto utf-8 $text]]
    return [::xmpp::client::omemo::encToNode [dict get $r enc]]
}

proc ::test::gcomemo::romeoOpens {enc} {
    variable JBARE
    set d [$::R decrypt $JBARE [::xmpp::client::omemo::encFromNode $enc]]
    if {[dict get $d status] ne "ok"} { return "refused: [dict get $d status]" }
    return [encoding convertfrom utf-8 [dict get $d plaintext]]
}

# A seal with every <key/> taken out: nothing for our device to open.
proc ::test::gcomemo::withoutKeys {enc} {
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

proc ::test::gcomemo::sealedFp {enc {setup actpass}} {
    variable NS
    return [j fingerprint -ns $NS -hash sha-256 -setup $setup { j #as-is $enc }]
}

proc ::test::gcomemo::plainFp {body {setup actpass}} {
    variable NS_DTLS
    return [j fingerprint -ns $NS_DTLS -hash sha-256 -setup $setup -body $body]
}

# A room presence of $nick. -jid "" hides the real JID; -device announces
# an OMEMO device in the <muji/>; -contents 0 makes it a <preparing/> one.
proc ::test::gcomemo::presence {nick args} {
    variable ROOM; variable NS_MUJI; variable NS; variable OPUS
    array set o {-jid "" -device "" -self 0 -contents 1 -from ""}
    array set o $args
    set from [expr {$o(-from) eq "" ? "$ROOM/$nick" : $o(-from)}]
    return [j presence -from $from {
        j x -ns http://jabber.org/protocol/muc#user {
            set item [list -role participant -affiliation member]
            if {$o(-jid) ne ""} { lappend item -jid $o(-jid) }
            j item {*}$item
            if {$o(-self)} { j status -code 110 }
        }
        j muji -ns $NS_MUJI {
            if {$o(-contents)} {
                j content -ns urn:xmpp:jingle:1 -creator initiator -name audio {
                    j description -ns urn:xmpp:jingle:apps:rtp:1 -media audio {
                        j payload-type {*}$OPUS
                    }
                }
            } else {
                j preparing
            }
            if {$o(-device) ne ""} { j device -ns $NS -id $o(-device) }
        }
    }]
}

# In the room as "me" with the given presences fed first.
proc ::test::gcomemo::room {args} {
    variable ROOM; variable JFULL
    c muc join -jid $ROOM -nick me
    foreach p $args { c conn feed $p }
    c conn feed [j presence -from $ROOM/me {
        j x -ns http://jabber.org/protocol/muc#user {
            j item -role participant -affiliation member -jid $::test::gcomemo::JFULL
            j status -code 110
        }
    }]
}

# Join the room's call and see our echo; returns the <muji/> we announced.
# $jid: the real JID the echo shows ("" for none).
proc ::test::gcomemo::join {{jid default}} {
    variable ROOM; variable JFULL
    if {$jid eq "default"} { set jid $JFULL }
    c.groupcall join -jid $ROOM
    c conn feed [presence me -self 1 -jid $jid -contents 0]
    return [mujiWritten]
}

proc ::test::gcomemo::mujiWritten {} {
    variable NS_MUJI
    foreach w [lreverse [c conn get_written]] {
        if {[dict get $w tag] ne "presence"} continue
        set m [xsearch $w muji -ns $NS_MUJI -get node]
        if {$m ne ""} { return $m }
    }
    return ""
}

proc ::test::gcomemo::answerExtdisco {} {
    variable JFULL
    foreach w [c conn get_written] {
        if {[dict get $w tag] ne "iq"} continue
        set child [lindex [dict get $w children] 0]
        if {$child ne "" && [dict get $child tag] eq "services"
                && [xsearch $w -get @type] eq "get"} {
            c conn feed [j iq -type result -from capulet.lit -to $JFULL \
                -id [xsearch $w -get @id] { j services -ns urn:xmpp:extdisco:2 }]
        }
    }
}

proc ::test::gcomemo::sidOf {nick} {
    foreach e $::_emitted {
        if {[lrange $e 0 1] eq {groupcall <PeerJoined>}
                && [dict get [lrange $e 2 end] -nick] eq $nick} {
            return [dict get [lrange $e 2 end] -sid]
        }
    }
    return ""
}

proc ::test::gcomemo::pcOf {sid} {
    foreach entry [mockmedia::calls CreatePeer] {
        if {[string match "*/$sid" [lindex $entry 0]]} { return [lindex $entry 0] }
    }
    return ""
}

# The last jingle IQ we wrote to $to with $action, "".
proc ::test::gcomemo::jingleTo {to action} {
    set found ""
    foreach w [c conn get_written] {
        if {[xsearch $w -get @to] ne $to} continue
        set jg [xsearch $w jingle -ns urn:xmpp:jingle:1 -get node]
        if {$jg ne "" && [xsearch $jg -get @action] eq $action} { set found $jg }
    }
    return $found
}

proc ::test::gcomemo::transportOf {jingle} {
    return [xsearch $jingle content transport \
        -ns urn:xmpp:jingle:transports:ice-udp:1 -get node]
}

# $from's session-accept or session-initiate of $sid, the transport carrying
# the fingerprint children given.
proc ::test::gcomemo::session {action sid from fingerprints} {
    variable JFULL; variable ROOM; variable NS_MUJI
    return [j iq -type set -from $from -to $JFULL -id s[incr ::test::gcomemo::seq] {
        j jingle -ns urn:xmpp:jingle:1 -action $action -sid $sid {
            if {$action eq "session-initiate"} { j muji -ns $NS_MUJI -room $ROOM }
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

# Our leg with $nick: its pc comes up and its offer goes out.
proc ::test::gcomemo::offer {nick} {
    variable OFFER
    answerExtdisco
    set sid [sidOf $nick]
    mockmedia::drive localDescription [pcOf $sid] $OFFER offer
    settle
    return $sid
}

# $nick's row in the room's call, as `get` gives it.
proc ::test::gcomemo::row {nick} {
    variable ROOM
    foreach p [dict get [lindex [c.groupcall get -jid $ROOM] 0] participants] {
        if {[dict get $p nick] eq $nick} { return $p }
    }
    return {}
}

proc ::test::gcomemo::callsEvents {name} {
    set out {}
    foreach e [calls_events] {
        if {[lindex $e 0] eq $name} { lappend out [lrange $e 1 end] }
    }
    return $out
}

# -- Our announcement --

test groupcall-omemo-presence-announces-our-device {our <muji/> carries our OMEMO device, preparing and announced alike} \
    {*}$::test::gcomemo::env -body {
        ::test::gcomemo::up
        ::test::gcomemo::room
        set dev [c omemo device_id]
        set preparing [::test::gcomemo::join]
        set p [xsearch $preparing device -ns $::test::gcomemo::NS -get @id]
        set a [xsearch [::test::gcomemo::mujiWritten] device -ns $::test::gcomemo::NS -get @id]
        list [expr {$dev > 0}] [expr {$p == $dev}] [expr {$a == $dev}] \
            [expr {[xsearch [::test::gcomemo::mujiWritten] content -get node] ne ""}]
    } -result {1 1 1 1}

# -- Sealed legs --

test groupcall-omemo-both-announce-seals-the-leg {a participant announcing a device gets our fingerprint sealed, theirs is opened, and their row carries the verdict and the SAS} \
    {*}$::test::gcomemo::env -body {
        ::test::gcomemo::up
        ::test::gcomemo::romeoOffers
        ::test::gcomemo::room [::test::gcomemo::presence romeo \
            -jid $::test::gcomemo::RFULL -device $::test::gcomemo::RDEV]
        ::test::gcomemo::join
        set sid [::test::gcomemo::offer romeo]
        set init [::test::gcomemo::jingleTo $::test::gcomemo::RFULL session-initiate]
        set t [::test::gcomemo::transportOf $init]
        set sealed [xsearch $t fingerprint -ns $::test::gcomemo::NS -get node]
        set opened [::test::gcomemo::romeoOpens [xsearch $sealed encrypted -get node]]
        set plain [xsearch $t fingerprint -ns $::test::gcomemo::NS_DTLS -get node]
        ::test::gcomemo::romeoLearnsJuliet
        c conn feed [::test::gcomemo::session session-accept $sid $::test::gcomemo::RFULL \
            [list [::test::gcomemo::sealedFp [::test::gcomemo::romeoSeals DD:EE:FF] active]]]
        set r [::test::gcomemo::row romeo]
        list $opened [expr {$plain eq ""}] \
            [dict get $r encryption] [dict get $r device] [dict get $r trust] \
            [expr {[dict get $r fingerprint] eq [$::R fingerprint]}] \
            [expr {[dict get $r sas] eq [calls_sas AA:BB:CC DD:EE:FF]}] \
            [llength [dict get $r sas_emoji]] [llength [dict get $r sas_names]] \
            [dict get $r leg]
    } -result {AA:BB:CC 1 omemo 4242 undecided 1 1 7 7 connecting}

test groupcall-omemo-leg-seals-whatever-the-chats-mode \
    {a participant whose 1:1 chat is set to OMEMO 2 alone still gets the leg sealed (the draft's 0.3 seal), not a seal failure; a 1:1 call under that mode still refuses it (the audit of 2026-10-26 #20)} \
    {*}$::test::gcomemo::env -body {
        ::test::gcomemo::up
        ::test::gcomemo::romeoOffers
        c omemo set_mode -jid $::test::gcomemo::ROMEO -mode modern
        ::test::gcomemo::room [::test::gcomemo::presence romeo \
            -jid $::test::gcomemo::RFULL -device $::test::gcomemo::RDEV]
        ::test::gcomemo::join
        set sid [::test::gcomemo::offer romeo]
        set init [::test::gcomemo::jingleTo $::test::gcomemo::RFULL session-initiate]
        set t [::test::gcomemo::transportOf $init]
        set sealed [xsearch $t fingerprint -ns $::test::gcomemo::NS -get node]
        set opened [::test::gcomemo::romeoOpens [xsearch $sealed encrypted -get node]]
        set oneToOne [catch {c omemo encrypt $::test::gcomemo::ROMEO x} e opts]
        list $opened [dict get [::test::gcomemo::row romeo] leg] \
            $oneToOne [dict get $opts -errorcode]
    } -result {AA:BB:CC connecting 1 {TACKY_OMEMO_TERMINAL MODE}}

test groupcall-omemo-inbound-leg-sealed-both-ways {a participant's sealed initiate is opened and our accept goes back sealed} \
    {*}$::test::gcomemo::env -body {
        ::test::gcomemo::up
        ::test::gcomemo::romeoOffers
        ::test::gcomemo::romeoLearnsJuliet
        ::test::gcomemo::room
        ::test::gcomemo::join
        c conn feed [::test::gcomemo::presence romeo \
            -jid $::test::gcomemo::RFULL -device $::test::gcomemo::RDEV]
        ::test::gcomemo::settle
        c conn feed [::test::gcomemo::session session-initiate romeo-sid $::test::gcomemo::RFULL \
            [list [::test::gcomemo::sealedFp [::test::gcomemo::romeoSeals AA:BB:CC]]]]
        ::test::gcomemo::answerExtdisco
        mockmedia::drive localDescription [::test::gcomemo::pcOf romeo-sid] \
            $::test::gcomemo::ANSWER answer
        ::test::gcomemo::settle
        set t [::test::gcomemo::transportOf \
            [::test::gcomemo::jingleTo $::test::gcomemo::RFULL session-accept]]
        set sealed [xsearch $t fingerprint -ns $::test::gcomemo::NS -get node]
        set r [::test::gcomemo::row romeo]
        list [::test::gcomemo::romeoOpens [xsearch $sealed encrypted -get node]] \
            [expr {[xsearch $t fingerprint -ns $::test::gcomemo::NS_DTLS -get node] eq ""}] \
            [dict get $r encryption] [dict get $r device] \
            [expr {[dict get $r sas] eq [calls_sas DD:EE:FF AA:BB:CC]}]
    } -result {DD:EE:FF 1 omemo 4242 1}

test groupcall-omemo-silent-participant-stays-plaintext {a participant announcing nothing gets the fingerprint in the clear, and its row says none beside the SAS} \
    {*}$::test::gcomemo::env -body {
        ::test::gcomemo::up
        ::test::gcomemo::romeoOffers
        ::test::gcomemo::room [::test::gcomemo::presence romeo -jid $::test::gcomemo::RFULL]
        set ours [xsearch [::test::gcomemo::join] device -ns $::test::gcomemo::NS -get @id]
        set sid [::test::gcomemo::offer romeo]
        set t [::test::gcomemo::transportOf \
            [::test::gcomemo::jingleTo $::test::gcomemo::RFULL session-initiate]]
        c conn feed [::test::gcomemo::session session-accept $sid $::test::gcomemo::RFULL \
            [list [::test::gcomemo::plainFp DD:EE:FF active]]]
        set r [::test::gcomemo::row romeo]
        list [expr {$ours ne ""}] \
            [xsearch $t fingerprint -ns $::test::gcomemo::NS_DTLS -get body] \
            [expr {[xsearch $t fingerprint -ns $::test::gcomemo::NS -get node] eq ""}] \
            [dict get $r encryption] [dict get $r device] \
            [expr {[dict get $r sas] eq [calls_sas AA:BB:CC DD:EE:FF]}] \
            [llength [::test::gcomemo::callsEvents <Encryption>]]
    } -result {1 AA:BB:CC 1 none {} 1 0}

test groupcall-omemo-unopenable-leg-fails-closed-others-run {a sealed accept that will not open fails that leg with security-error, and the leg with the silent participant goes on} \
    {*}$::test::gcomemo::env -body {
        ::test::gcomemo::up
        ::test::gcomemo::romeoOffers
        ::test::gcomemo::room \
            [::test::gcomemo::presence romeo -jid $::test::gcomemo::RFULL -device $::test::gcomemo::RDEV] \
            [::test::gcomemo::presence bob -jid $::test::gcomemo::BOB]
        ::test::gcomemo::join
        set rsid [::test::gcomemo::offer romeo]
        set bsid [::test::gcomemo::offer bob]
        set bobInit [::test::gcomemo::transportOf \
            [::test::gcomemo::jingleTo $::test::gcomemo::BOB session-initiate]]
        ::test::gcomemo::romeoLearnsJuliet
        c conn feed [::test::gcomemo::session session-accept $rsid $::test::gcomemo::RFULL \
            [list [::test::gcomemo::sealedFp \
                [::test::gcomemo::withoutKeys [::test::gcomemo::romeoSeals DD:EE:FF]] active]]]
        ::test::gcomemo::settle
        set term [::test::gcomemo::jingleTo $::test::gcomemo::RFULL session-terminate]
        set legs [lmap c [c.calls list] { dict get $c sid }]
        list [xsearch $term reason * -get tag] \
            [dict get [::test::gcomemo::row romeo] leg] \
            [dict get [::test::gcomemo::row bob] leg] \
            [expr {$bsid in $legs}] [expr {$rsid in $legs}] \
            [xsearch $bobInit fingerprint -ns $::test::gcomemo::NS_DTLS -get body] \
            [lindex [c.groupcall status -jid $::test::gcomemo::ROOM] 3]
    } -result {security-error failed connecting 1 0 AA:BB:CC 1}

test groupcall-omemo-seal-failure-is-not-redialled {a leg failed closed on its seal is not dialled again and its row says failed, while a plaintext leg that dropped is redialled} \
    {*}$::test::gcomemo::env -body {
        set ::test::gcomemo::expect $::tacky_groupcall::EXPECT_MS
        set ::tacky_groupcall::EXPECT_MS 5
        ::test::gcomemo::up
        ::test::gcomemo::romeoOffers
        ::test::gcomemo::room \
            [::test::gcomemo::presence romeo -jid $::test::gcomemo::RFULL -device $::test::gcomemo::RDEV] \
            [::test::gcomemo::presence bob -jid $::test::gcomemo::BOB]
        ::test::gcomemo::join
        set rsid [::test::gcomemo::offer romeo]
        set bsid [::test::gcomemo::offer bob]
        ::test::gcomemo::romeoLearnsJuliet
        c conn feed [::test::gcomemo::session session-accept $rsid $::test::gcomemo::RFULL \
            [list [::test::gcomemo::sealedFp \
                [::test::gcomemo::withoutKeys [::test::gcomemo::romeoSeals DD:EE:FF]] active]]]
        mockmedia::drive connectionState [::test::gcomemo::pcOf $bsid] failed
        after 100 {set ::test::gcomemo::waited 1}
        vwait ::test::gcomemo::waited
        set ::tacky_groupcall::EXPECT_MS $::test::gcomemo::expect
        set joined {}
        foreach e $::_emitted {
            if {[lrange $e 0 1] eq {groupcall <PeerJoined>}} {
                dict incr joined [dict get [lrange $e 2 end] -nick]
            }
        }
        set r [::test::gcomemo::row romeo]
        list [dict get $joined romeo] [dict get $joined bob] \
            [dict get $r leg] [dict get $r encryption] [dict exists $r sas] \
            [regexp {open} [dict get $r reason]] \
            [dict get [::test::gcomemo::row bob] leg]
    } -result {1 2 failed failed 0 1 connecting}


# Keys that are slow to come (a loaded server, a long device list) are no
# seal that failed: the leg fails with timeout, not security-error, goes out
# unsealed never, and is dialled again as a dropped leg is.
test groupcall-omemo-keys-late-leg-is-redialled {a leg whose participant's keys did not come in time fails with timeout, unsealed never, and is dialled again} \
    {*}$::test::gcomemo::env -body {
        set ::test::gcomemo::expect $::tacky_groupcall::EXPECT_MS
        set ::tacky_groupcall::EXPECT_MS 5
        ::test::gcomemo::up
        ::test::gcomemo::room \
            [::test::gcomemo::presence romeo -jid $::test::gcomemo::RFULL -device $::test::gcomemo::RDEV]
        ::test::gcomemo::join
        ::test::gcomemo::answerExtdisco
        set rsid [::test::gcomemo::sidOf romeo]
        # The PEP server is never answered: romeo's keys never come.
        mockmedia::drive localDescription [::test::gcomemo::pcOf $rsid] $::test::gcomemo::OFFER offer
        after 150 {set ::test::gcomemo::waited 1}
        vwait ::test::gcomemo::waited
        set ::tacky_groupcall::EXPECT_MS $::test::gcomemo::expect
        set term [::test::gcomemo::jingleTo $::test::gcomemo::RFULL session-terminate]
        set inits 0
        set plain 0
        foreach w [c conn get_written] {
            set jg [xsearch $w jingle -ns urn:xmpp:jingle:1 -get node]
            if {$jg eq "" || [xsearch $jg -get @action] ne "session-initiate"} continue
            incr inits
            if {[xsearch [::test::gcomemo::transportOf $jg] fingerprint \
                    -ns $::test::gcomemo::NS_DTLS -get node] ne ""} { incr plain }
        }
        set joined 0
        foreach e $::_emitted {
            if {[lrange $e 0 1] eq {groupcall <PeerJoined>}} { incr joined }
        }
        list [xsearch $term reason * -get tag] $inits $plain [expr {$joined >= 2}]
    } -result {timeout 0 0 1}

# A sealed accept our OMEMO session could not open (a broken session, which
# the decrypt heals) is no tampered seal: the leg fails with security-error,
# and is dialled again.
test groupcall-omemo-unreadable-seal-is-redialled {a sealed accept our broken session cannot open fails that leg, the session heals, and the leg is dialled again} \
    {*}$::test::gcomemo::env -body {
        set ::test::gcomemo::expect $::tacky_groupcall::EXPECT_MS
        set ::tacky_groupcall::EXPECT_MS 5
        ::test::gcomemo::up
        ::test::gcomemo::romeoOffers
        ::test::gcomemo::room \
            [::test::gcomemo::presence romeo -jid $::test::gcomemo::RFULL -device $::test::gcomemo::RDEV]
        ::test::gcomemo::join
        set rsid [::test::gcomemo::offer romeo]
        set init [::test::gcomemo::jingleTo $::test::gcomemo::RFULL session-initiate]
        set sealed [xsearch [::test::gcomemo::transportOf $init] fingerprint \
            -ns $::test::gcomemo::NS -get node]
        ::test::gcomemo::romeoOpens [xsearch $sealed encrypted -get node]
        ::test::gcomemo::romeoLearnsJuliet
        # Romeo's chain runs 2001 messages ahead of what we have read: his
        # seal is one our session cannot follow (the ratchet's GAP, crypto).
        for {set i 0} {$i < 2001} {incr i} {
            ::test::gcomemo::romeoSeals lost
        }
        c conn feed [::test::gcomemo::session session-accept $rsid $::test::gcomemo::RFULL \
            [list [::test::gcomemo::sealedFp [::test::gcomemo::romeoSeals DD:EE:FF] active]]]
        ::test::gcomemo::settle
        set term [::test::gcomemo::jingleTo $::test::gcomemo::RFULL session-terminate]
        set why [string match "*could not be opened*" \
            [dict get [lindex [::test::gcomemo::callsEvents <Failed>] 0] -reason]]
        after 100 {set ::test::gcomemo::waited 1}
        vwait ::test::gcomemo::waited
        set ::tacky_groupcall::EXPECT_MS $::test::gcomemo::expect
        set joined 0
        foreach e $::_emitted {
            if {[lrange $e 0 1] eq {groupcall <PeerJoined>}} { incr joined }
        }
        list [xsearch $term reason * -get tag] $why $joined
    } -result {security-error 1 2}

# -- Whose word the device is --

test groupcall-omemo-device-only-from-the-rooms-word {a device counts only from the room's presence of a participant with their real full JID, and only for that JID} \
    {*}$::test::gcomemo::env -body {
        ::test::gcomemo::up
        ::test::gcomemo::room
        ::test::gcomemo::join
        set room $::test::gcomemo::ROOM
        set rf $::test::gcomemo::RFULL
        # The room hides romeo's JID: nobody to tie the device to.
        c conn feed [::test::gcomemo::presence romeo -device $::test::gcomemo::RDEV]
        set hidden [c.groupcall PeerDevice -room $room -peer $rf]
        # The room shows it but announces no device; romeo's own directed
        # presence claiming one is not the room's word.
        c conn feed [::test::gcomemo::presence romeo -jid $rf]
        c conn feed [::test::gcomemo::presence romeo -from $rf -jid $rf \
            -device $::test::gcomemo::RDEV]
        set direct [c.groupcall PeerDevice -room $room -peer $rf]
        # The room's presence with both: his, for that JID and no other.
        c conn feed [::test::gcomemo::presence romeo -jid $rf -device $::test::gcomemo::RDEV]
        list $hidden $direct [c.groupcall PeerDevice -room $room -peer $rf] \
            [c.groupcall PeerDevice -room $room -peer romeo@montague.lit/other]
    } -result {{} {} 4242 {}}

test groupcall-omemo-no-device-of-ours-seals-nothing {without a device of ours on the list, a participant's announcement seals nothing} \
    {*}$::test::gcomemo::env -body {
        # No session up: no identity, nothing on our list.
        ::test::gcomemo::room [::test::gcomemo::presence romeo \
            -jid $::test::gcomemo::RFULL -device $::test::gcomemo::RDEV]
        set m [::test::gcomemo::join ""]
        list [xsearch $m device -ns $::test::gcomemo::NS -get node] \
            [c.groupcall PeerDevice -room $::test::gcomemo::ROOM -peer $::test::gcomemo::RFULL]
    } -result {{} {}}
