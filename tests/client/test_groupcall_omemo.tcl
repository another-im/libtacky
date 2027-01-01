# Sealed group-call legs (groupcall.tcl's header, "Sealed legs"): our OMEMO
# device in our <muji/>, a participant's taken from the room's presence of
# them, and a leg sealed as a one-to-one call is when both announced. Real
# ratchets, as test_calls_omemo.tcl has them: juliet is a tacky_client with
# the real omemo module over a fake PEP server, romeo an omemo_test_peer on
# the same ratchet, so what juliet seals romeo opens with his own keys. bob
# announces nothing, as Dino and Movim do. The media is tacky::mockmedia.
# protocols: omemo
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

tacky::type gc_omemo_probe {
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
        calls_plain_domains montague.lit example.com
        mockmedia::reset
        ::tacky::media open mock
        omemo_fake_server create srv
        gc_omemo_probe create probe -client c
        set ::R [omemo_peer $::test::gcomemo::ROMEO $::test::gcomemo::RDEV]
        set ::test::gcomemo::step $::tacky_calls::KEY_WAIT_STEP_MS
        set ::tacky_calls::KEY_WAIT_STEP_MS 1
        set ::tacky_groupcall::SEAL_RETRY_MS 1
    } -extra-cleanup {
        set ::tacky_calls::KEY_WAIT_STEP_MS $::test::gcomemo::step
        set ::tacky_groupcall::SEAL_RETRY_MS 500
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
    array set o {-jid "" -device "" -attr "" -self 0 -contents 1 -from ""}
    array set o $args
    set from [expr {$o(-from) eq "" ? "$ROOM/$nick" : $o(-from)}]
    return [j presence -from $from {
        j x -ns http://jabber.org/protocol/muc#user {
            set item [list -role participant -affiliation member]
            if {$o(-jid) ne ""} { lappend item -jid $o(-jid) }
            j item {*}$item
            if {$o(-self)} { j status -code 110 }
        }
        j muji -ns $NS_MUJI {*}[expr {$o(-attr) ne "" ? [list -device $o(-attr)] : ""}] {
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

# A client that names its device as an attribute of <muji/> and reads only
# that (anotherim-js #276), and seals the whole <fingerprint/> under OMEMO 2.

test groupcall-omemo-presence-names-our-device-twice {our <muji/> names our device as the <device/> child and as its own attribute, preparing and announced alike, and neither without one} \
    {*}$::test::gcomemo::env -body {
        ::test::gcomemo::room
        set none [::test::gcomemo::join ""]
        c.groupcall leave -jid $::test::gcomemo::ROOM
        ::test::gcomemo::up
        ::test::gcomemo::room
        set dev [c omemo device_id]
        set preparing [::test::gcomemo::join]
        list [dict exists $none attrs device] \
            {*}[lmap m [list $preparing [::test::gcomemo::mujiWritten]] {
                expr {[xsearch $m -get @device] == $dev
                    && [xsearch $m device -ns $::test::gcomemo::NS -get @id] == $dev}
            }]
    } -result {0 1 1}

test groupcall-omemo-device-as-an-attribute {a participant's device is the <device/> child's id, else the attribute of <muji/>: the child wins, even one that is no device id; and the attribute counts only as a positive integer and with the real JID} \
    {*}$::test::gcomemo::env -body {
        ::test::gcomemo::up
        ::test::gcomemo::room
        ::test::gcomemo::join
        set rf $::test::gcomemo::RFULL
        lmap args [list {-attr 4242} {-attr 4242 -device 5151} {-attr 4242 -device x} \
                {-attr x} {-attr 0} {-attr -7} {-attr 4242 -jid ""}] {
            c conn feed [::test::gcomemo::presence romeo {*}[dict merge [list -jid $rf] $args]]
            c.groupcall PeerDevice -room $::test::gcomemo::ROOM -peer $rf
        }
    } -result {4242 5151 {} {} {} {} {}}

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

proc ::test::gcomemo::warnings {} {
    set out {}
    foreach e $::_emitted {
        if {[lrange $e 0 1] eq {groupcall <Warning>}} { lappend out [lrange $e 2 end] }
    }
    return $out
}

proc ::test::gcomemo::unencryptedWarnings {} {
    lmap w [::test::gcomemo::warnings] {
        if {[dict getdef $w -code ""] ne "unencrypted"} continue
        set w
    }
}

test groupcall-omemo-silent-participant-refused-by-default {a participant announcing no device answers with its fingerprint in the clear: the leg fails closed (security-error), a <Warning> code unsealed names them, nothing reads unencrypted (the owner's ruling of 2026-11-30)} \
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
        ::test::gcomemo::settle
        set term [::test::gcomemo::jingleTo $::test::gcomemo::RFULL session-terminate]
        set asks [lmap w [::test::gcomemo::warnings] {
            if {[dict getdef $w -code ""] ne "unsealed"} continue
            dict get $w -nick
        }]
        list [expr {$ours ne ""}] \
            [xsearch $t fingerprint -ns $::test::gcomemo::NS_DTLS -get body] \
            [xsearch $term reason * -get tag] [dict get [::test::gcomemo::row romeo] leg] $asks \
            [dict get [lindex [c.groupcall get -jid $::test::gcomemo::ROOM] 0] unencrypted]
    } -result {1 AA:BB:CC security-error failed romeo 0}

test groupcall-omemo-silent-participant-with-allow-clear {joined with -allow_clear 1, a participant announcing no device gets the fingerprint in the clear and its plaintext answer is taken: the row says clear beside the SAS, the call unencrypted} \
    {*}$::test::gcomemo::env -body {
        ::test::gcomemo::up
        ::test::gcomemo::romeoOffers
        ::test::gcomemo::room [::test::gcomemo::presence romeo -jid $::test::gcomemo::RFULL]
        c.groupcall join -allow_clear 1 -jid $::test::gcomemo::ROOM
        c conn feed [::test::gcomemo::presence me -self 1 -jid $::test::gcomemo::JFULL -contents 0]
        set sid [::test::gcomemo::offer romeo]
        c conn feed [::test::gcomemo::session session-accept $sid $::test::gcomemo::RFULL \
            [list [::test::gcomemo::plainFp DD:EE:FF active]]]
        ::test::gcomemo::settle
        set r [::test::gcomemo::row romeo]
        list [dict get $r leg] [dict get $r encryption] \
            [expr {[dict get $r sas] eq [calls_sas AA:BB:CC DD:EE:FF]}] \
            [dict get [lindex [c.groupcall get -jid $::test::gcomemo::ROOM] 0] unencrypted] \
            [llength [::test::gcomemo::unencryptedWarnings]] \
            [expr {[::test::gcomemo::jingleTo $::test::gcomemo::RFULL session-terminate] eq ""}]
    } -result {connecting clear 1 1 1 1}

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

# How a leg with romeo goes whose accept is sealed by a device of his that says
# it is $id, under an identity key of its own.
proc ::test::gcomemo::legSealedBy {id} {
    variable ROMEO; variable JBARE; variable RFULL; variable RDEV
    up
    romeoOffers
    room [presence romeo -jid $RFULL -device $RDEV]
    join
    set sid [offer romeo]
    srv put $ROMEO [::xmpp::client::omemo::devicesNode legacy] current \
        [::xmpp::client::omemo::deviceListToNode legacy [lsort -unique [list $RDEV $id]]]
    c omemo FetchDevicelist $ROMEO legacy [list apply {args {}}]
    settle
    set other [omemo_peer $ROMEO $id]
    set dev [c omemo device_id]
    $other set_device_list $JBARE legacy [list $dev]
    $other set_device_list $ROMEO legacy [list $id]
    $other set_bundle $JBARE $dev [::xmpp::client::omemo::bundleFromNode \
        [srv item $JBARE [::xmpp::client::omemo::bundlesNode legacy $dev]] legacy]
    set enc [dict get [$other encrypt legacy [list $JBARE] DD:EE:FF] enc]
    $other destroy
    c conn feed [session session-accept $sid $RFULL [list [sealedFp [::xmpp::client::omemo::encToNode $enc] active]]]
    settle
    set term [jingleTo $RFULL session-terminate]
    list [if {$term ne ""} {xsearch $term reason * -get tag}] [dict get [row romeo] leg]
}

test groupcall-omemo-leg-answered-by-another-device-fails-closed {a participant's leg is sealed for the device its presence names; an accept sealed by another of theirs fails the leg with security-error} \
    {*}$::test::gcomemo::env -body {
        ::test::gcomemo::legSealedBy 777
    } -result {security-error failed}

test groupcall-omemo-leg-answered-under-another-key-fails-closed {the same for an accept that names the participant's device and is sealed under another identity key} \
    {*}$::test::gcomemo::env -body {
        ::test::gcomemo::legSealedBy $::test::gcomemo::RDEV
    } -result {security-error failed}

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

# -- Sealed invites (groupcall.tcl's header, "Sealed invites"; interop#1 S1) --

namespace eval ::test::gcomemo {
    variable CALL call@muc.capulet.lit
    variable NS_CI urn:xmpp:call-invites:0
}

# Romeo's device 4242 on his :2 list, with its :2 bundle.
proc ::test::gcomemo::romeoOffersV2 {} {
    variable ROMEO; variable RDEV
    srv put $ROMEO [::xmpp::client::omemo::devicesNode v2] current \
        [::xmpp::client::omemo::deviceListToNode v2 [list $RDEV]]
    srv put $ROMEO [::xmpp::client::omemo::bundlesNode v2 $RDEV] $RDEV \
        [::xmpp::client::omemo::bundleToNode [$::R bundle v2]]
}

# A participant that names its device as an attribute answers our leg with an
# OMEMO 2 seal over the whole <fingerprint/> and no <body/>, $outer what
# stands beside the seal: {our fingerprint as it opened ours, the leg's
# encryption and state, our terminate's reason}.
proc ::test::gcomemo::attributeLeg {outer} {
    variable JBARE; variable ROMEO; variable RFULL; variable RDEV; variable NS; variable NS_DTLS
    up
    romeoOffers
    romeoOffersV2
    room [presence romeo -jid $RFULL -attr $RDEV]
    join
    set own [c omemo device_id]
    $::R set_device_list $JBARE v2 [list $own]
    $::R set_device_list $ROMEO v2 [list $RDEV]
    $::R set_bundle $JBARE $own [::xmpp::client::omemo::bundleFromNode \
        [srv item $JBARE [::xmpp::client::omemo::bundlesNode v2 $own] $own] v2]
    set sid [offer romeo]
    set t [transportOf [jingleTo $RFULL session-initiate]]
    set opened [romeoOpens [xsearch $t fingerprint -ns $NS encrypted -get node]]
    set inner [j fingerprint -ns $NS_DTLS -hash sha-256 -setup active -body [::join [lrepeat 32 AB] :]]
    set bytes [::tacky::xmpp::sce::serialize [::tacky::xmpp::sce::wrap [list $inner] -to $JBARE -from $ROMEO]]
    set enc [::xmpp::client::omemo::encToNode [dict get [$::R encrypt v2 [list $JBARE] $bytes] enc]]
    c conn feed [session session-accept $sid $RFULL [list [j fingerprint -ns $NS {*}$outer { j #as-is $enc }]]]
    set r [row romeo]
    set term [jingleTo $RFULL session-terminate]
    list $opened [dict get $r encryption] [dict get $r leg] \
        [expr {$term eq "" ? "" : [xsearch $term reason * -get tag]}]
}

test groupcall-omemo-attribute-seals-the-leg-both-ways {with such a participant our fingerprint goes sealed, and its answer is opened} \
    {*}$::test::gcomemo::env -body {
        ::test::gcomemo::attributeLeg {-hash sha-256 -setup active}
    } -result {AA:BB:CC omemo connecting {}}

foreach {name outer} {hash {-hash sha-512 -setup active} setup {-hash sha-256 -setup passive}} {
    test groupcall-omemo-attribute-leg-another-$name-outside-fails-closed "the same answer with another $name beside the seal ends the leg" \
        {*}$::test::gcomemo::env -body [list ::test::gcomemo::attributeLeg $outer] \
        -result {AA:BB:CC failed failed security-error}
}

# What juliet wrote to romeo's bare JID, the call messages, last first.
proc ::test::gcomemo::toRomeo {} {
    variable ROMEO
    set out {}
    foreach w [lreverse [c conn get_written]] {
        if {[dict get $w tag] eq "message" && [xsearch $w -get @to] eq $ROMEO} { lappend out $w }
    }
    return $out
}

# A message as {its children's tags beside the ciphertext, the call-invites
# elements anywhere outside, the :2 element's rids, what romeo's 4242 reads
# out of its envelope: the content's tags and the invite's room}.
proc ::test::gcomemo::sealedShape {m} {
    variable JBARE; variable NS_CI; variable NS_MUJI
    set outside [lmap c [dict get $m children] { dict get $c tag }]
    set clear [llength [xsearch $m * -ns $NS_CI]]
    set enc [xsearch $m encrypted -ns urn:xmpp:omemo:2 -get node]
    if {$enc eq ""} { return [list $outside $clear {} {}] }
    set rids [lsort -unique [xsearch $enc header keys key -gather @rid]]
    set d [$::R decrypt $JBARE [::xmpp::client::omemo::encFromNode $enc]]
    if {[dict get $d status] ne "ok"} { return [list $outside $clear $rids [dict get $d status]] }
    set env [::tacky::xmpp::sce::unwrap [dict get $d plaintext] -from $JBARE -to [$::R account_jid]]
    set tags [lmap c [dict get $env content] { dict get $c tag }]
    set room ""
    foreach c [dict get $env content] {
        if {[dict get $c tag] eq "invite"} { set room [xsearch $c muji -ns $NS_MUJI -get @room] }
    }
    list $outside $clear $rids [list $tags $room]
}


test groupcall-omemo-invite-rides-inside-the-envelope {in a chat whose OMEMO is on, a call invite to a peer on OMEMO 2 goes inside the :2 envelope: beside the ciphertext only XEP-0384's fallback body (so a push service wakes the phone for it), the marker and the <store/> hint, nothing of the invite} \
    {*}$::test::gcomemo::env -body {
        ::test::gcomemo::up
        ::test::gcomemo::romeoOffersV2
        c.groupcall invite -jid $::test::gcomemo::CALL -to $::test::gcomemo::ROMEO
        ::test::gcomemo::settle
        set ms [::test::gcomemo::toRomeo]
        lassign [::test::gcomemo::sealedShape [lindex $ms 0]] outside clear rids read
        list [llength $ms] $outside $clear [expr {$::test::gcomemo::RDEV in $rids}] $read
    } -result {1 {encrypted body encryption store} 0 1 {invite call@muc.capulet.lit}}

# An invite to a room, $script run while it waits: {written before, written
# after, the warnings' codes}. ::how is Seal's answer, ::mode chat_state's
# reason.
proc ::test::gcomemo::waitingInvite {script} {
    set room late@muc.capulet.lit
    set ::how wait
    set ::mode mode_pending
    set ::_emitted {}
    probe clear
    mock_rename ::tacky_groupcall Seal Seal.real
    mock_proc ::tacky_groupcall Seal {key} { return $::how }
    mock_rename ::tacky_omemo ChatState ChatState.real
    mock_proc ::tacky_omemo ChatState {jid} { return [dict create enabled 1 reason $::mode] }
    set sent {{room} { llength [lmap w [probe written] {
        if {[dict get $w tag] ne "message" || [xsearch $w -get @to] ne $room} continue; set w
    }] }}
    set codes {}
    try {
        c.groupcall Deliver $room [c.groupcall InviteNode call@muc.capulet.lit id1] groupchat call@muc.capulet.lit 0
        for {set i 0} {$i < 60} {incr i} { after 2; update }
        set before [apply $sent $room]
        eval $script
        for {set i 0} {$i < 60} {incr i} { after 2; update }
        foreach e $::_emitted {
            if {[lrange $e 0 1] eq {groupcall <Warning>}} {
                lappend codes [dict getdef [lrange $e 2 end] -code ""] [dict get [lrange $e 2 end] -reason]
            }
        }
        list $before [apply $sent $room] $codes
    } finally {
        mock_rename ::tacky_groupcall Seal {}
        mock_rename ::tacky_groupcall Seal.real Seal
        mock_rename ::tacky_omemo ChatState {}
        mock_rename ::tacky_omemo ChatState.real ChatState
    }
}

test groupcall-omemo-an-invite-waits-for-the-rooms-mode {to a room that has not said whether it is encrypted (issue #170) an invite waits past the tries its keys get, and goes once the room has; one that never says ends in a <Warning> invite-withheld with that reason, and keys that never come in theirs} \
    {*}$::test::gcomemo::env -body {
        ::test::gcomemo::up
        set r [list [::test::gcomemo::waitingInvite { set ::how clear }]]
        set was $::tacky_groupcall::MODE_TRIES
        set ::tacky_groupcall::MODE_TRIES 25
        try { lappend r [::test::gcomemo::waitingInvite {}] } finally { set ::tacky_groupcall::MODE_TRIES $was }
        lappend r [lindex [::test::gcomemo::waitingInvite { set ::mode default }] 2 end]
        # The call it is to is over before the room says anything.
        set rooms [c.groupcall info vars Rooms]
        set ${rooms}(call@muc.capulet.lit) {video 0}
        lappend r [::test::gcomemo::waitingInvite [list apply {{v} { unset $v; set ::how clear }} ${rooms}(call@muc.capulet.lit)]]
    } -result {{0 1 {}} {0 0 {invite-withheld {late@muc.capulet.lit does not say whether it is encrypted}}} {no member of late@muc.capulet.lit can receive an encrypted call invite, and it is not sent in the clear (its OMEMO keys did not come)} {0 0 {}}}

test groupcall-omemo-mixed-peer-gets-the-v2-devices-alone {a peer with a :2 device and a device on the 0.3 list alone: the envelope goes to the :2 device, no 0.3 element and no key for the other} \
    {*}$::test::gcomemo::env -body {
        ::test::gcomemo::up
        ::test::gcomemo::romeoOffersV2
        set r2 [omemo_peer $::test::gcomemo::ROMEO 5151]
        srv put $::test::gcomemo::ROMEO [::xmpp::client::omemo::devicesNode legacy] current \
            [::xmpp::client::omemo::deviceListToNode legacy {5151}]
        srv put $::test::gcomemo::ROMEO [::xmpp::client::omemo::bundlesNode legacy 5151] current \
            [::xmpp::client::omemo::bundleToNode [$r2 bundle legacy]]
        c.groupcall invite -jid $::test::gcomemo::CALL -to $::test::gcomemo::ROMEO
        ::test::gcomemo::settle
        set m [lindex [::test::gcomemo::toRomeo] 0]
        lassign [::test::gcomemo::sealedShape $m] outside clear rids read
        $r2 destroy
        list [llength [xsearch $m encrypted -ns eu.siacs.conversations.axolotl]] $clear \
            [expr {5151 in $rids}] [expr {4242 in $rids}] $read
    } -result {0 0 0 1 {invite call@muc.capulet.lit}}

test groupcall-omemo-legacy-only-peer-is-refused {to a peer whose devices are on the 0.3 list alone, invite and start refuse ({TACKY GROUPCALL ENCRYPTED}) and nothing goes to the peer} \
    {*}$::test::gcomemo::env -body {
        ::test::gcomemo::up
        ::test::gcomemo::romeoOffers
        # The lists are in, as a chat already open has them.
        c omemo envelope_check $::test::gcomemo::ROMEO
        ::test::gcomemo::settle
        set codes {}
        set c [catch {c.groupcall invite -jid $::test::gcomemo::CALL -to $::test::gcomemo::ROMEO} e o]
        lappend codes $c [dict get $o -errorcode] \
            [string match "*the contact's client cannot receive an encrypted call invite*" $e]
        set c [catch {c.groupcall start -chat $::test::gcomemo::ROMEO} e o]
        lappend codes $c [dict get $o -errorcode]
        ::test::gcomemo::settle
        list $codes [llength [::test::gcomemo::toRomeo]]
    } -result {{1 {TACKY GROUPCALL ENCRYPTED} 1 1 {TACKY GROUPCALL ENCRYPTED}} 0}

# The timestamp of the newest call invite row in romeo's chat.
proc ::test::gcomemo::inviteTs {} {
    variable ROMEO
    set ts ""
    foreach m [dict get [c message messagestore get latest $ROMEO] messages] {
        if {[dict exists $m content] && [dict get $m content type] eq "call_invite"} {
            set ts [dict get $m timestamp]
        }
    }
    return $ts
}

# Romeo's call invite $id in the clear, as Dino sends it; its row's timestamp.
proc ::test::gcomemo::clearInvite {id} {
    variable RFULL; variable JFULL; variable NS_CI; variable NS_MUJI; variable CALL
    c conn feed [j message -from $RFULL -to $JFULL -type chat -id m-$id {
        j invite -ns $NS_CI -id $id -video false -multi true {
            j muji -ns $NS_MUJI -room $CALL
        }
    }]
    inviteTs
}

# Romeo's call invite $id inside a :2 envelope; its row's timestamp.
proc ::test::gcomemo::sealedInvite {id} {
    variable JBARE; variable RFULL; variable JFULL; variable NS_CI; variable NS_MUJI
    variable CALL; variable ROMEO
    set dev [c omemo device_id]
    $::R set_device_list $JBARE v2 [list $dev]
    set bundle [srv item $JBARE [::xmpp::client::omemo::bundlesNode v2 $dev] $dev]
    $::R set_bundle $JBARE $dev [::xmpp::client::omemo::bundleFromNode $bundle v2]
    set inv [j invite -ns $NS_CI -id $id -video false -multi true {
        j muji -ns $NS_MUJI -room $CALL
    }]
    set envb [::tacky::xmpp::sce::serialize [::tacky::xmpp::sce::wrap [list $inv] \
        -to $JBARE -from $ROMEO]]
    set r [$::R encrypt v2 [list $JBARE] $envb]
    c conn feed [j message -from $RFULL -to $JFULL -type chat -id m-$id {
        j #as-is [::xmpp::client::omemo::encToNode [dict get $r enc]]
        j body -body $::xmpp::client::omemo::FALLBACK_BODY
        j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:omemo:2
        j store -ns urn:xmpp:hints
    }]
    settle
    inviteTs
}

# A call message in the clear as {its children's tags, the call-invites
# element's tag and id}.
proc ::test::gcomemo::clearShape {m} {
    variable NS_CI
    set el [lindex [xsearch $m * -ns $NS_CI] 0]
    list [lmap c [dict get $m children] { dict get $c tag }] \
        [expr {$el eq "" ? "" : [dict get $el tag]}] [xsearch $m * -ns $NS_CI -get @id]
}

# Since 1.2.6 (interop vm/batch-2 G): an answer goes the way its invite came.
test groupcall-omemo-legacy-only-answer-to-a-clear-invite-goes-in-the-clear {a decline of a call invite that came in the clear, in a chat whose OMEMO is on and whose peer has 0.3 devices alone: the row is declined and the <reject/> goes in the clear, no <Warning>} \
    {*}$::test::gcomemo::env -body {
        ::test::gcomemo::up
        ::test::gcomemo::romeoOffers
        set ts [::test::gcomemo::clearInvite inv9]
        c.groupcall decline -chat $::test::gcomemo::ROMEO -id [row_id_of c $::test::gcomemo::ROMEO $ts]
        ::test::gcomemo::settle
        set state [dict get [c message messagestore inviteAt $::test::gcomemo::ROMEO $ts] state]
        set ms [::test::gcomemo::toRomeo]
        list $state [llength $ms] [::test::gcomemo::clearShape [lindex $ms 0]] \
            [::test::gcomemo::warnings]
    } -result {declined 1 {{reject store} reject inv9} {}}

test groupcall-omemo-legacy-only-sealed-answer-is-withheld {an answer that must go sealed (to no clear invite) in a chat whose peer has 0.3 devices alone is withheld and a <Warning> says so} \
    {*}$::test::gcomemo::env -body {
        ::test::gcomemo::up
        ::test::gcomemo::romeoOffers
        c omemo envelope_check $::test::gcomemo::ROMEO
        ::test::gcomemo::settle
        c.groupcall SendToChat $::test::gcomemo::ROMEO \
            [j reject -ns $::test::gcomemo::NS_CI -id inv8] chat $::test::gcomemo::CALL
        ::test::gcomemo::settle
        set w [lindex [::test::gcomemo::warnings] end]
        list [llength [::test::gcomemo::toRomeo]] [dict get $w -jid] \
            [string match "the contact's client cannot receive an encrypted call invite*" [dict get $w -reason]]
    } -result {0 call@muc.capulet.lit 1}

test groupcall-omemo-answer-to-a-sealed-invite-goes-sealed {a decline of a call invite that came sealed goes sealed, nothing of the <reject/> beside the ciphertext} \
    {*}$::test::gcomemo::env -body {
        ::test::gcomemo::up
        ::test::gcomemo::romeoOffersV2
        set ts [::test::gcomemo::sealedInvite inv10]
        c conn clear
        c.groupcall decline -chat $::test::gcomemo::ROMEO -id [row_id_of c $::test::gcomemo::ROMEO $ts]
        ::test::gcomemo::settle
        set ms [::test::gcomemo::toRomeo]
        lassign [::test::gcomemo::sealedShape [lindex $ms 0]] outside clear rids read
        list [llength $ms] $outside $clear [lindex $read 0]
    } -result {1 {encrypted encryption store} 0 reject}

test groupcall-omemo-accept-and-left-to-a-clear-invite-go-in-the-clear {joining a call whose invite came in the clear, in a chat whose OMEMO is on and whose peer has 0.3 devices alone, says <accept/> in the clear, and leaving it <left/>} \
    {*}$::test::gcomemo::env -body {
        ::test::gcomemo::up
        ::test::gcomemo::romeoOffers
        set ts [::test::gcomemo::clearInvite inv11]
        c.groupcall join -chat $::test::gcomemo::ROMEO -message_id [row_id_of c $::test::gcomemo::ROMEO $ts]
        set nick ""
        foreach w [c conn get_written] {
            if {[dict get $w tag] eq "presence"
                    && [string match "$::test::gcomemo::CALL/*" [xsearch $w -get @to]]} {
                set nick [jid resource [xsearch $w -get @to]]
            }
        }
        c conn feed [::test::gcomemo::presence $nick -from $::test::gcomemo::CALL/$nick \
            -self 1 -jid $::test::gcomemo::JFULL -contents 0]
        ::test::gcomemo::settle
        set accept [lmap m [::test::gcomemo::toRomeo] { ::test::gcomemo::clearShape $m }]
        c conn clear
        c.groupcall leave -jid $::test::gcomemo::CALL
        ::test::gcomemo::settle
        set left [lmap m [::test::gcomemo::toRomeo] { ::test::gcomemo::clearShape $m }]
        list $accept $left [::test::gcomemo::warnings]
    } -result {{{{accept store} accept inv11}} {{{left store} left inv11}} {}}

test groupcall-omemo-off-goes-in-the-clear {with the chat's OMEMO switched off, the invite goes in the clear as before} \
    {*}$::test::gcomemo::env -body {
        ::test::gcomemo::up
        ::test::gcomemo::romeoOffersV2
        c omemo set_enabled -jid $::test::gcomemo::ROMEO -value 0
        c.groupcall invite -jid $::test::gcomemo::CALL -to $::test::gcomemo::ROMEO
        set m [lindex [::test::gcomemo::toRomeo] 0]
        list [lmap c [dict get $m children] { dict get $c tag }] \
            [xsearch $m invite -ns $::test::gcomemo::NS_CI muji -get @room]
    } -result {{invite store} call@muc.capulet.lit}

test groupcall-omemo-enveloped-invite-is-read {a call invite inside a :2 envelope is stored as a call invite and rings (<Invited>), as a clear one does} \
    {*}$::test::gcomemo::env -body {
        ::test::gcomemo::up
        srv put $::test::gcomemo::ROMEO [::xmpp::client::omemo::devicesNode v2] current \
            [::xmpp::client::omemo::deviceListToNode v2 $::test::gcomemo::RDEV]
        variable ::test::gcomemo::JBARE
        set dev [c omemo device_id]
        $::R set_device_list $::test::gcomemo::JBARE v2 [list $dev]
        set bundle [srv item $::test::gcomemo::JBARE [::xmpp::client::omemo::bundlesNode v2 $dev] $dev]
        $::R set_bundle $::test::gcomemo::JBARE $dev [::xmpp::client::omemo::bundleFromNode $bundle v2]
        set inv [j invite -ns $::test::gcomemo::NS_CI -id inv5 -video true -multi true {
            j muji -ns $::test::gcomemo::NS_MUJI -room $::test::gcomemo::CALL
        }]
        set envb [::tacky::xmpp::sce::serialize [::tacky::xmpp::sce::wrap [list $inv] \
            -to $::test::gcomemo::JBARE -from $::test::gcomemo::ROMEO]]
        set r [$::R encrypt v2 [list $::test::gcomemo::JBARE] $envb]
        c conn feed [j message -from $::test::gcomemo::RFULL -to $::test::gcomemo::JFULL \
            -type chat -id m-sealed {
            j #as-is [::xmpp::client::omemo::encToNode [dict get $r enc]]
            j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:omemo:2
            j store -ns urn:xmpp:hints
        }]
        ::test::gcomemo::settle
        set rows {}
        foreach m [dict get [c message messagestore get latest $::test::gcomemo::ROMEO] messages] {
            if {[dict exists $m content] && [dict get $m content type] eq "call_invite"} {
                lappend rows [list [dict get $m content room] [dict get $m content id] \
                    [dict get $m content video] [dict get $m content state]]
            }
        }
        set rang {}
        foreach e $::_emitted {
            if {[lrange $e 0 1] eq {groupcall <Invited>}} {
                set a [lrange $e 2 end]
                lappend rang [dict get $a -jid] [dict get $a -from] [dict get $a -video]
            }
        }
        list $rows $rang
    } -result {{{call@muc.capulet.lit inv5 1 pending}} {call@muc.capulet.lit romeo@montague.lit 1}}

test groupcall-omemo-sealed-invite-body-is-the-omemo-fallback {the body beside a sealed invite is XEP-0384's fallback text, the one every OMEMO message carries, and says nothing of the call} \
    {*}$::test::gcomemo::env -body {
        ::test::gcomemo::up
        ::test::gcomemo::romeoOffersV2
        c.groupcall invite -jid $::test::gcomemo::CALL -to $::test::gcomemo::ROMEO
        ::test::gcomemo::settle
        expr {[xsearch [lindex [::test::gcomemo::toRomeo] 0] body -get body] eq $::xmpp::client::omemo::FALLBACK_BODY}
    } -result 1

test groupcall-omemo-sealed-answers-stay-bodiless {a sealed answer (here the <retract/> taking back an invite nobody came to) is a signal: no body beside its ciphertext, so no push wakes the peer for it} \
    {*}$::test::gcomemo::env -body {
        ::test::gcomemo::up
        ::test::gcomemo::romeoOffersV2
        c.groupcall SendToChat $::test::gcomemo::ROMEO \
            [j retract -ns $::test::gcomemo::NS_CI -id inv7] chat
        ::test::gcomemo::settle
        set m [lindex [::test::gcomemo::toRomeo] 0]
        lassign [::test::gcomemo::sealedShape $m] outside clear rids read
        list $outside [lindex $read 0]
    } -result {{encrypted encryption store} retract}

test groupcall-omemo-enveloped-invite-with-the-fallback-body-is-read {a sealed invite with XEP-0384's fallback body beside it is stored as a call invite and rings, and the fallback text makes no row} \
    {*}$::test::gcomemo::env -body {
        ::test::gcomemo::up
        srv put $::test::gcomemo::ROMEO [::xmpp::client::omemo::devicesNode v2] current \
            [::xmpp::client::omemo::deviceListToNode v2 $::test::gcomemo::RDEV]
        set dev [c omemo device_id]
        $::R set_device_list $::test::gcomemo::JBARE v2 [list $dev]
        set bundle [srv item $::test::gcomemo::JBARE [::xmpp::client::omemo::bundlesNode v2 $dev] $dev]
        $::R set_bundle $::test::gcomemo::JBARE $dev [::xmpp::client::omemo::bundleFromNode $bundle v2]
        set inv [j invite -ns $::test::gcomemo::NS_CI -id inv6 -video false -multi true {
            j muji -ns $::test::gcomemo::NS_MUJI -room $::test::gcomemo::CALL
        }]
        set envb [::tacky::xmpp::sce::serialize [::tacky::xmpp::sce::wrap [list $inv] \
            -to $::test::gcomemo::JBARE -from $::test::gcomemo::ROMEO]]
        set r [$::R encrypt v2 [list $::test::gcomemo::JBARE] $envb]
        c conn feed [j message -from $::test::gcomemo::RFULL -to $::test::gcomemo::JFULL \
            -type chat -id m-sealed-b {
            j #as-is [::xmpp::client::omemo::encToNode [dict get $r enc]]
            j body -body $::xmpp::client::omemo::FALLBACK_BODY
            j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:omemo:2
            j store -ns urn:xmpp:hints
        }]
        ::test::gcomemo::settle
        set kinds {}
        foreach m [dict get [c message messagestore get latest $::test::gcomemo::ROMEO] messages] {
            if {![dict exists $m content]} continue
            set t [dict get $m content type]
            if {$t eq "omemo_session"} continue
            lappend kinds $t [expr {$t eq "call_invite" ? [dict get $m content id] : [dict getdef [dict get $m content] body ""]}]
        }
        set rang 0
        foreach e $::_emitted {
            if {[lrange $e 0 1] eq {groupcall <Invited>}} { incr rang }
        }
        list $kinds $rang
    } -result {{call_invite inv6} 1}

# -- Answers to a sealed invite (since 1.4.0, issue #96) ----------------------
# An invite read under OMEMO 2 takes only an answer opened under OMEMO 2
# (message.tcl ApplyCallVerdict, SealedRetractionOk): its message's id
# stands beside the ciphertext, and an answer naming it reaches the invite
# (callanswers.tcl Named). A sealed answer the archive brings is read as it
# opens (message.tcl Open, ParseCallAnswer).

# Romeo's device on his :2 list, and juliet's on the ratchet's.
proc ::test::gcomemo::answersUp {} {
    up
    romeoOffersV2
}

proc ::test::gcomemo::callInvite {id} {
    variable NS_CI; variable NS_MUJI; variable CALL
    j invite -ns $NS_CI -id $id -video false -multi true {
        j muji -ns $NS_MUJI -room $CALL
    }
}

# A message from romeo carrying $node: `clear`, the element as it is (his
# client or any server on the way can write it), or `sealed`, inside a :2
# envelope from his device with nothing of it beside the ciphertext.
proc ::test::gcomemo::fromRomeo {how node mid} {
    variable JBARE; variable RFULL; variable JFULL; variable ROMEO
    if {$how eq "clear"} {
        return [j message -from $RFULL -to $JFULL -type chat -id $mid { j #as-is $node }]
    }
    set dev [c omemo device_id]
    $::R set_device_list $JBARE v2 [list $dev]
    set bundle [srv item $JBARE [::xmpp::client::omemo::bundlesNode v2 $dev] $dev]
    $::R set_bundle $JBARE $dev [::xmpp::client::omemo::bundleFromNode $bundle v2]
    set envb [::tacky::xmpp::sce::serialize [::tacky::xmpp::sce::wrap [list $node] \
        -to $JBARE -from $ROMEO]]
    set sealed [$::R encrypt v2 [list $JBARE] $envb]
    j message -from $RFULL -to $JFULL -type chat -id $mid {
        j #as-is [::xmpp::client::omemo::encToNode [dict get $sealed enc]]
        if {[dict get $node tag] eq "invite"} { j body -body $::xmpp::client::omemo::FALLBACK_BODY }
        j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:omemo:2
        j store -ns urn:xmpp:hints
    }
}

# A carbon of our other device's answer $tag naming $id, in the clear.
proc ::test::gcomemo::ownCarbon {tag id} {
    variable JBARE; variable JFULL; variable ROMEO; variable NS_CI
    j message -from $JBARE -to $JFULL {
        j sent -ns urn:xmpp:carbons:2 {
            j forwarded -ns urn:xmpp:forward:0 {
                j message -type chat -id own-$id -from $JBARE/phone -to $ROMEO {
                    j $tag -ns $NS_CI -id $id
                }
            }
        }
    }
}

proc ::test::gcomemo::feed {stanza} {
    c conn feed $stanza
    settle
}

# The account's archive answers the catch-up with $messages, oldest first.
proc ::test::gcomemo::archive {messages} {
    set query [tacky_mam_last c]
    set t [expr {[clock seconds] - 600}]
    set results {}
    foreach m $messages {
        incr t 60
        lappend results [j result -ns urn:xmpp:mam:2 -id ar-[llength $results] {
            j forwarded -ns urn:xmpp:forward:0 {
                j delay -ns urn:xmpp:delay -stamp [clock format $t -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
                j #as-is $m
            }
        }]
    }
    tacky_mam_answer $query $results true c
    settle
}

# Romeo's chat as a host gets it: {call_invite state} or {type body} rows,
# the new session's notice left out.
proc ::test::gcomemo::chatRows {} {
    variable ROMEO
    lmap m [dict get [c message messagestore get latest $ROMEO] messages] {
        if {![dict exists $m content]} continue
        set type [dict get $m content type]
        if {$type eq "omemo_session"} continue
        list $type [if {$type eq "call_invite"} {
            dict get $m content state
        } else {
            dict getdef [dict get $m content] body ""
        }]
    }
}

test groupcall-omemo-clear-retract-takes-back-a-clear-invite {an invite that came in the clear is taken back by its inviter's <retract/> in the clear, naming the invite's id or its message's: a missed call, as Dino sends them} \
    {*}$::test::gcomemo::env -body {
        ::test::gcomemo::answersUp
        set out {}
        foreach {id ref} {c1 c1 c2 m-c2} {
            ::test::gcomemo::feed [::test::gcomemo::fromRomeo clear [::test::gcomemo::callInvite $id] m-$id]
            ::test::gcomemo::feed [::test::gcomemo::fromRomeo clear \
                [j retract -ns $::test::gcomemo::NS_CI -id $ref] a-$id]
        }
        ::test::gcomemo::chatRows
    } -result {{call_invite missed} {call_invite missed}}

test groupcall-omemo-sealed-retract-takes-back-a-sealed-invite {an invite that came under OMEMO 2 is taken back by its inviter's <retract/> under OMEMO 2, by the invite's id or its message's: a missed call} \
    {*}$::test::gcomemo::env -body {
        ::test::gcomemo::answersUp
        foreach {id ref} {s1 s1 s2 m-s2} {
            ::test::gcomemo::feed [::test::gcomemo::fromRomeo sealed [::test::gcomemo::callInvite $id] m-$id]
            ::test::gcomemo::feed [::test::gcomemo::fromRomeo sealed \
                [j retract -ns $::test::gcomemo::NS_CI -id $ref] a-$id]
        }
        ::test::gcomemo::chatRows
    } -result {{call_invite missed} {call_invite missed}}

test groupcall-omemo-clear-retract-leaves-a-sealed-invite-pending {an invite that came under OMEMO 2 stays pending when a <retract/> in the clear with its inviter's JID names it by its message's id, which stands beside the ciphertext for any server to read} \
    {*}$::test::gcomemo::env -body {
        ::test::gcomemo::answersUp
        ::test::gcomemo::feed [::test::gcomemo::fromRomeo sealed [::test::gcomemo::callInvite s3] m-s3]
        ::test::gcomemo::feed [::test::gcomemo::fromRomeo clear \
            [j retract -ns $::test::gcomemo::NS_CI -id m-s3] a-s3]
        ::test::gcomemo::chatRows
    } -result {{call_invite pending}}

test groupcall-omemo-clear-carbon-of-our-answer-leaves-a-sealed-invite-pending {invites that came under OMEMO 2 stay pending when a carbon of our own <accept/>, then of our <reject/>, comes in the clear naming them by their messages' ids} \
    {*}$::test::gcomemo::env -body {
        ::test::gcomemo::answersUp
        ::test::gcomemo::feed [::test::gcomemo::fromRomeo sealed [::test::gcomemo::callInvite s4] m-s4]
        ::test::gcomemo::feed [::test::gcomemo::ownCarbon accept m-s4]
        ::test::gcomemo::feed [::test::gcomemo::fromRomeo sealed [::test::gcomemo::callInvite s5] m-s5]
        ::test::gcomemo::feed [::test::gcomemo::ownCarbon reject m-s5]
        ::test::gcomemo::chatRows
    } -result {{call_invite pending} {call_invite pending}}

test groupcall-omemo-clear-carbon-of-our-answer-answers-a-clear-invite {invites that came in the clear are answered by a carbon of our own <accept/> or <reject/> in the clear: answered elsewhere, declined} \
    {*}$::test::gcomemo::env -body {
        ::test::gcomemo::answersUp
        ::test::gcomemo::feed [::test::gcomemo::fromRomeo clear [::test::gcomemo::callInvite c4] m-c4]
        ::test::gcomemo::feed [::test::gcomemo::ownCarbon accept c4]
        ::test::gcomemo::feed [::test::gcomemo::fromRomeo clear [::test::gcomemo::callInvite c5] m-c5]
        ::test::gcomemo::feed [::test::gcomemo::ownCarbon reject m-c5]
        ::test::gcomemo::chatRows
    } -result {{call_invite elsewhere} {call_invite declined}}

test groupcall-omemo-archive-clear-invite-and-retract-are-a-missed-call {the catch-up brings an invite and its <retract/>, both in the clear: one row, a missed call} \
    {*}$::test::gcomemo::env -body {
        ::test::gcomemo::answersUp
        ::test::gcomemo::archive [list \
            [::test::gcomemo::fromRomeo clear [::test::gcomemo::callInvite c6] m-c6] \
            [::test::gcomemo::fromRomeo clear [j retract -ns $::test::gcomemo::NS_CI -id c6] a-c6]]
        ::test::gcomemo::chatRows
    } -result {{call_invite missed}}

test groupcall-omemo-archive-sealed-invite-and-retract-are-a-missed-call {the catch-up brings an invite and its <retract/>, both under OMEMO 2: one row, a missed call, as when they come live, and no empty message for the answer} \
    {*}$::test::gcomemo::env -body {
        ::test::gcomemo::answersUp
        ::test::gcomemo::archive [list \
            [::test::gcomemo::fromRomeo sealed [::test::gcomemo::callInvite s6] m-s6] \
            [::test::gcomemo::fromRomeo sealed [j retract -ns $::test::gcomemo::NS_CI -id s6] a-s6]]
        ::test::gcomemo::chatRows
    } -result {{call_invite missed}}

test groupcall-omemo-archive-sealed-invite-and-a-clear-retract-stay-pending {the catch-up brings an invite under OMEMO 2 and a <retract/> in the clear naming its message's id: the invite stays pending} \
    {*}$::test::gcomemo::env -body {
        ::test::gcomemo::answersUp
        ::test::gcomemo::archive [list \
            [::test::gcomemo::fromRomeo sealed [::test::gcomemo::callInvite s7] m-s7] \
            [::test::gcomemo::fromRomeo clear [j retract -ns $::test::gcomemo::NS_CI -id m-s7] a-s7]]
        ::test::gcomemo::chatRows
    } -result {{call_invite pending}}

# -- Unencrypted calls, only on the user's say (since 1.3.0-rc9) ------------


test groupcall-omemo-allow-clear-invite-to-a-legacy-only-peer {invite -allow_clear 1 to a peer with OMEMO 0.3 alone: the invite goes in the clear, a <Warning> code unencrypted says so; without it, refused as before; a call we are not in gets no permission for its legs from it} \
    {*}$::test::gcomemo::env -body {
        ::test::gcomemo::up
        ::test::gcomemo::romeoOffers
        c omemo envelope_check $::test::gcomemo::ROMEO
        ::test::gcomemo::settle
        set refused [catch {c.groupcall invite -jid $::test::gcomemo::CALL -to $::test::gcomemo::ROMEO} e o]
        set before [llength [::test::gcomemo::toRomeo]]
        c.groupcall invite -jid $::test::gcomemo::CALL -to $::test::gcomemo::ROMEO -allow_clear 1
        ::test::gcomemo::settle
        set m [lindex [::test::gcomemo::toRomeo] 0]
        list $refused [dict get $o -errorcode] $before [lindex [::test::gcomemo::clearShape $m] 1] \
            [llength [xsearch $m encrypted -ns urn:xmpp:omemo:2]] \
            [llength [::test::gcomemo::unencryptedWarnings]] \
            [c.groupcall AllowsClear $::test::gcomemo::CALL]
    } -result {1 {TACKY GROUPCALL ENCRYPTED} 0 invite 0 1 0}

test groupcall-omemo-allow-clear-start-to-a-legacy-only-peer {start -allow_clear 1 from a chat whose peer has OMEMO 0.3 alone is not refused; without it, it is} \
    {*}$::test::gcomemo::env -body {
        ::test::gcomemo::up
        ::test::gcomemo::romeoOffers
        c omemo envelope_check $::test::gcomemo::ROMEO
        ::test::gcomemo::settle
        set refused [catch {c.groupcall start -chat $::test::gcomemo::ROMEO} e o]
        set allowed [catch {c.groupcall start -chat $::test::gcomemo::ROMEO -allow_clear 1} e2]
        list $refused [dict get $o -errorcode] $allowed
    } -result {1 {TACKY GROUPCALL ENCRYPTED} 0}

test groupcall-omemo-unsealed-accept-fails-closed-by-default {a participant who announced a device and answers with its fingerprint unsealed: the leg fails closed (security-error), the call says nothing unencrypted} \
    {*}$::test::gcomemo::env -body {
        ::test::gcomemo::up
        ::test::gcomemo::romeoOffers
        ::test::gcomemo::room [::test::gcomemo::presence romeo \
            -jid $::test::gcomemo::RFULL -device $::test::gcomemo::RDEV]
        ::test::gcomemo::join
        set sid [::test::gcomemo::offer romeo]
        c conn feed [::test::gcomemo::session session-accept $sid $::test::gcomemo::RFULL \
            [list [::test::gcomemo::plainFp DD:EE:FF active]]]
        ::test::gcomemo::settle
        set term [::test::gcomemo::jingleTo $::test::gcomemo::RFULL session-terminate]
        list [xsearch $term reason * -get tag] [dict get [::test::gcomemo::row romeo] leg] \
            [dict get [lindex [c.groupcall get -jid $::test::gcomemo::ROOM] 0] unencrypted] \
            [llength [::test::gcomemo::unencryptedWarnings]]
    } -result {security-error failed 0 0}

test groupcall-omemo-unsealed-accept-taken-with-allow-clear {joined with -allow_clear 1, the same unsealed answer is taken: the leg goes on, its row's encryption clear, a <Warning> code unencrypted, the state unencrypted; leaving forgets the permission} \
    {*}$::test::gcomemo::env -body {
        ::test::gcomemo::up
        ::test::gcomemo::romeoOffers
        ::test::gcomemo::room [::test::gcomemo::presence romeo \
            -jid $::test::gcomemo::RFULL -device $::test::gcomemo::RDEV]
        c.groupcall join -jid $::test::gcomemo::ROOM -allow_clear 1
        c conn feed [::test::gcomemo::presence me -self 1 -jid $::test::gcomemo::JFULL -contents 0]
        set sid [::test::gcomemo::offer romeo]
        c conn feed [::test::gcomemo::session session-accept $sid $::test::gcomemo::RFULL \
            [list [::test::gcomemo::plainFp DD:EE:FF active]]]
        ::test::gcomemo::settle
        set term [::test::gcomemo::jingleTo $::test::gcomemo::RFULL session-terminate]
        set r [::test::gcomemo::row romeo]
        set st [lindex [c.groupcall get -jid $::test::gcomemo::ROOM] 0]
        set out [list [expr {$term eq ""}] [dict get $r leg] [dict get $r encryption] \
            [dict get $st unencrypted] [llength [::test::gcomemo::unencryptedWarnings]] \
            [expr {$sid in [lmap c [c.calls list] { dict get $c sid }]}]]
        c.groupcall leave -jid $::test::gcomemo::ROOM
        lappend out [c.groupcall AllowsClear $::test::gcomemo::ROOM]
    } -result {1 connecting clear 1 1 1 0}

# How many session-initiates we wrote to $to.
proc ::test::gcomemo::initiatesTo {to} {
    set n 0
    foreach w [c conn get_written] {
        if {[xsearch $w -get @to] ne $to} continue
        set jg [xsearch $w jingle -ns urn:xmpp:jingle:1 -get node]
        if {$jg ne "" && [xsearch $jg -get @action] eq "session-initiate"} { incr n }
    }
    return $n
}

test groupcall-omemo-unsealed-leg-asks-and-allow-clear-mid-call-dials-again {the leg refused for an unsealed fingerprint says so with a <Warning> code unsealed naming the nick; join -allow_clear 1 on the call we are in dials them again, and the same unsealed answer is taken, encryption clear} \
    {*}$::test::gcomemo::env -body {
        ::test::gcomemo::up
        ::test::gcomemo::romeoOffers
        ::test::gcomemo::room [::test::gcomemo::presence romeo \
            -jid $::test::gcomemo::RFULL -device $::test::gcomemo::RDEV]
        ::test::gcomemo::join
        set sid [::test::gcomemo::offer romeo]
        c conn feed [::test::gcomemo::session session-accept $sid $::test::gcomemo::RFULL \
            [list [::test::gcomemo::plainFp DD:EE:FF active]]]
        ::test::gcomemo::settle
        set asks [lmap w [::test::gcomemo::warnings] {
            if {[dict getdef $w -code ""] ne "unsealed"} continue
            dict get $w -nick
        }]
        set first [list [dict get [::test::gcomemo::row romeo] leg] [c.groupcall AllowsClear $::test::gcomemo::ROOM]]
        set inits0 [::test::gcomemo::initiatesTo $::test::gcomemo::RFULL]
        c.groupcall join -jid $::test::gcomemo::ROOM -allow_clear 1 -in_call 1
        ::test::gcomemo::settle
        set sids [lmap e $::_emitted {
            if {[lrange $e 0 1] ne {groupcall <PeerJoined>}} continue
            dict get [lrange $e 2 end] -sid
        }]
        set sid2 [lindex $sids end]
        ::test::gcomemo::answerExtdisco
        mockmedia::drive localDescription [::test::gcomemo::pcOf $sid2] $::test::gcomemo::OFFER offer
        ::test::gcomemo::settle
        set init [expr {[::test::gcomemo::initiatesTo $::test::gcomemo::RFULL] - $inits0}]
        c conn feed [::test::gcomemo::session session-accept $sid2 $::test::gcomemo::RFULL \
            [list [::test::gcomemo::plainFp DD:EE:FF active]]]
        ::test::gcomemo::settle
        set r [::test::gcomemo::row romeo]
        list $asks $first [expr {$sid2 ne $sid}] $init [dict get $r leg] [dict get $r encryption] \
            [dict get [lindex [c.groupcall get -jid $::test::gcomemo::ROOM] 0] unencrypted]
    } -result {romeo {failed 0} 1 1 connecting clear 1}

test groupcall-omemo-a-mid-call-yes-after-the-call-ended-joins-nothing {since 1.3.0 (FR13 A6): join -allow_clear 1 -in_call 1 once we left the call (the yes raced its end) is refused {TACKY GROUPCALL NOT_IN_CALL}: no presence to the room, no permission kept, not in the call} \
    {*}$::test::gcomemo::env -body {
        ::test::gcomemo::up
        ::test::gcomemo::room [::test::gcomemo::presence romeo -jid $::test::gcomemo::RFULL]
        ::test::gcomemo::join
        c.groupcall leave -jid $::test::gcomemo::ROOM
        ::test::gcomemo::settle
        c conn clear
        set r [catch {c.groupcall join -jid $::test::gcomemo::ROOM -allow_clear 1 -in_call 1} err opts]
        ::test::gcomemo::settle
        set out [lmap st [c conn get_written] { if {[dict get $st tag] ne "presence"} continue; xsearch $st -get @to }]
        list $r [lrange [dict get $opts -errorcode] 0 2] $out [c.groupcall AllowsClear $::test::gcomemo::ROOM] \
            [c.groupcall in_call -jid $::test::gcomemo::ROOM]
    } -result {1 {TACKY GROUPCALL NOT_IN_CALL} {} 0 0}

test groupcall-omemo-no-omemo-contact-asked-first {a contact who shows no OMEMO device at all: start, invite and join from their chat are refused ({TACKY GROUPCALL ENCRYPTED}, words a host can ask with) until -allow_clear 1, since every leg with them would be unencrypted} \
    {*}$::test::gcomemo::env -body {
        ::test::gcomemo::up
        c omemo envelope_check $::test::gcomemo::ROMEO
        ::test::gcomemo::settle
        set sup [c omemo PeerSupport $::test::gcomemo::ROMEO]
        set out {}
        foreach cmd [list \
                [list c.groupcall start -chat $::test::gcomemo::ROMEO] \
                [list c.groupcall invite -jid $::test::gcomemo::CALL -to $::test::gcomemo::ROMEO] \
                [list c.groupcall join -jid other@conference.capulet.lit -chat $::test::gcomemo::ROMEO]] {
            set code [catch $cmd msg opts]
            lappend out [list $code [dict getdef $opts -errorcode ""] \
                [string match "*cannot encrypt a call*" $msg]]
        }
        set allowed [list \
            [catch {c.groupcall start -chat $::test::gcomemo::ROMEO -allow_clear 1}] \
            [catch {c.groupcall invite -jid $::test::gcomemo::CALL -to $::test::gcomemo::ROMEO -allow_clear 1}]]
        list $sup $out $allowed
    } -result {no {{1 {TACKY GROUPCALL ENCRYPTED} 1} {1 {TACKY GROUPCALL ENCRYPTED} 1} {1 {TACKY GROUPCALL ENCRYPTED} 1}} {0 0}}
