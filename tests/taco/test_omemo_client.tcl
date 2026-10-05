# taco_omemo under a real taco_client.
#
# test_omemo.tcl drives the module through `omemo_test_client`, a stand-in that
# provides the surface taco_omemo uses -- store, account_id, bus, iq, pubsub,
# caps, emit, write, message, setting, cget -jid -- with the real `iq`,
# `taco_client_bus`, `taco_store` and `taco_setting` underneath. That was
# written when `taco_client` could not be constructed under Tcl 9 at all,
# because its constructor wanted the sqlite3 package; Phase 3 removed that on
# 2026-09-17 and the stand-in stayed, so nothing has ever checked that the
# module works where it actually runs.
#
# What the stand-in cannot tell us, and this file does:
#
#   * that `taco_client` installs `taco_omemo` at all, and gives it a store and
#     an account id that work;
#   * that the client's own inbound dispatch routes an `<encrypted/>` message
#     to the module -- the stand-in has its own two-case `feed`, written from
#     the same understanding as the code it was testing;
#   * that a PEP event for the device_list node reaches the module through the
#     real `pubsub` module rather than a stubbed handler table;
#   * that a decrypted body travels the rest of the way, through the real
#     `message` module and into the message store.
#
# The fine-grained cases stay in test_omemo.tcl, where a stand-in is the right
# tool: they assert on stanzas and events one at a time and do not want a whole
# client underneath. The server side is shared -- `omemo_fake_server` is a
# fixture either way, and nothing here talks to a network (ROBOTS.md 8).

package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::omemoharness

namespace eval ::test::omemoclient {
    variable JBARE  juliet@capulet.lit
    variable JFULL  juliet@capulet.lit/balcony
    variable ROMEO  romeo@montague.lit
    variable RDEV   4242
    variable seq    0
    # romeo's other devices, and ours: dev -> tackyomemo handle
    variable RH
    array set RH {}
}

# `omemo_fake_server answer` asks a client for what it wrote and feeds it
# replies. The stand-in offered those two directly; a real client keeps them on
# its connection, so this is the adapter between the two -- and the only thing
# the real-client path needs that the stand-in path did not.
snit::type omemo_client_probe {
    option -client -default ""
    method written {} { return [$options(-client) conn get_written] }
    method feed {stanza} { $options(-client) conn feed $stanza }
    method clear {} { $options(-client) conn clear }
}

# Bring the account up the way a connection does: bind, then ready. taco_client
# takes its JID from the connection at both, and taco_omemo generates its
# identity and publishes on <Ready> -- so this is also what starts the module.
proc ::test::omemoclient::up {} {
    variable JFULL
    c conn configure -bound-jid $JFULL
    c conn fire_ready 0
    settleClient
}

# Answer everything the client wrote, letting `after idle` and timers run in
# between, until a round answers nothing. Same shape as test_omemo's `settle`.
proc ::test::omemoclient::settleClient {} {
    variable JBARE
    for {set i 0} {$i < 12} {incr i} {
        update
        if {[srv answer probe $JBARE] == 0} {
            update
            if {[srv answer probe $JBARE] == 0} return
        }
    }
}

# Romeo, a bare tackyomemo account: the same library another client would use.
proc ::test::omemoclient::romeoOffers {{p legacy}} {
    variable ROMEO; variable RDEV
    srv put $ROMEO [tacky::omemo::devices_node $p] current \
        [::taco::omemo::deviceListToNode $p [list $RDEV]]
    srv put $ROMEO [tacky::omemo::bundles_node $p $RDEV] \
        [expr {$p eq "v2" ? $RDEV : "current"}] \
        [::taco::omemo::bundleToNode [tacky::omemo::bundle $::R $p]]
}

# Romeo learns juliet's keys from what she published -- so this also checks the
# bundle she published is one another client can consume.
proc ::test::omemoclient::romeoLearnsJuliet {{p legacy}} {
    variable JBARE; variable ROMEO; variable RDEV
    set dev [c omemo device_id]
    tacky::omemo::set_device_list $::R $JBARE $p [list $dev]
    tacky::omemo::set_device_list $::R $ROMEO $p [list $RDEV]
    set bundle [srv item $JBARE [tacky::omemo::bundles_node $p $dev] \
                    [expr {$p eq "v2" ? $dev : "current"}]]
    if {$bundle eq ""} { error "juliet published no $p bundle" }
    tacky::omemo::set_bundle $::R $JBARE $dev [::taco::omemo::bundleFromNode $bundle $p]
}

# A live <message/> from romeo, as his client sends it. `outer` are nodes put
# beside the ciphertext -- what a server on the path could add -- and `inner`
# nodes put inside the :2 envelope beside the body (the legacy profile has no
# envelope; they are ignored there).
proc ::test::omemoclient::romeoSends {text {p legacy} {outer {}} {inner {}} {affixes default}} {
    variable JFULL; variable JBARE; variable ROMEO
    if {$p eq "v2"} {
        set pt [::tacky::xml::write [j envelope -ns urn:xmpp:sce:1 {
            j content {
                j body -ns jabber:client -body $text
                foreach n $inner { j #as-is $n }
            }
            j rpad -body abc
            if {$affixes eq "default"} {
                j time -stamp [clock format [clock seconds] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
                j to -jid $JBARE
                j from -jid $ROMEO
            } else {
                foreach n $affixes { j #as-is $n }
            }
        }]]
    } else {
        set pt $text
    }
    set r [tacky::omemo::encrypt $::R $p [list $JBARE] [encoding convertto utf-8 $pt]]
    if {[dict get $r status] ne "ok"} { error "romeo cannot encrypt: $r" }
    tacky::omemo::pending_clear $::R
    set enc [::taco::omemo::encToNode [dict get $r enc]]
    return [j message -from $ROMEO/garden -to $JFULL -type chat \
                -id m[incr ::test::omemoclient::seq] {
        j #as-is $enc
        j encryption -ns urn:xmpp:eme:0 \
            -namespace [tacky::omemo::profile_namespace $p] -name OMEMO
        j body -body "I sent you an OMEMO encrypted message but your client\
            doesn't support OMEMO."
        j stanza-id -ns urn:xmpp:sid:0 -id sid-$::test::omemoclient::seq -by $JBARE
        foreach n $outer { j #as-is $n }
    }]
}

# The bodies the message module took in, newest last. Where the stand-in
# recorded whatever omemo handed to `message`, this is the other end of the
# same path: what the store holds, which is the only place a user ever sees it.
proc ::test::omemoclient::storedBodies {chat} {
    set out {}
    foreach row [c message messagestore rows $chat] {
        if {[dict exists $row body] && [dict get $row body] ne ""} {
            lappend out [dict get $row body]
        }
    }
    return $out
}

set ::test::omemoclient::common [tacky_env \
    -mock conn -capture-emit 1 \
    -taco-client {-host capulet.lit -port 5222
                  -username juliet -password pass -resource balcony} \
    -extra-setup {
        omemo_fake_server create srv
        omemo_client_probe create probe -client c
        set ::R [tacky::omemo::new $::test::omemoclient::ROMEO \
                     $::test::omemoclient::RDEV 10 [clock seconds]]
        tacky::omemo::pending_clear $::R
    } -extra-cleanup {
        catch {tacky::omemo::close $::R}
        unset -nocomplain ::R
        foreach k [array names ::test::omemoclient::RH] {
            catch {tacky::omemo::close $::test::omemoclient::RH($k)}
        }
        array unset ::test::omemoclient::RH *
        catch {probe destroy}
        catch {srv destroy}
    }]

test omemo-client-installs-the-module {taco_client gives taco_omemo a working store} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        # A device id means the module generated an identity and committed it
        # through the client's own store, under the client's own account id.
        set dev [c omemo device_id]
        list [expr {$dev ne "" && $dev > 0}] \
             [expr {[string length [c omemo own_fingerprint]] > 0}] \
             [c omemo account_jid]
    } -result "1 1 $::test::omemoclient::JBARE"

test omemo-client-publishes-both-devicelists {a fresh account announces itself on both stacks (on the 0.3 one alone while :2 is off)} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        set dev [c omemo device_id]
        set out {}
        foreach p {legacy v2} {
            set node [srv item $::test::omemoclient::JBARE \
                          [tacky::omemo::devices_node $p] current]
            lappend out [expr {$node ne ""
                && $dev in [::taco::omemo::deviceListFromNode $node]}]
        }
        set out
    } -result [expr {$::taco::omemo::V2_ENABLED ? {1 1} : {1 0}}]

test omemo-client-round-trip {a message encrypted to us is decrypted and stored} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers legacy
        ::test::omemoclient::romeoLearnsJuliet legacy
        # Fed at the connection, so the client's own dispatch decides where it
        # goes -- which is the step the stand-in replaced with a two-case switch.
        c conn feed [::test::omemoclient::romeoSends "meet me at the balcony"]
        ::test::omemoclient::settleClient
        ::test::omemoclient::storedBodies $::test::omemoclient::ROMEO
    } -result {{meet me at the balcony}}

test omemo-client-encrypts-outbound {we can encrypt to a peer whose bundle the server holds} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers legacy
        # The first encrypt starts the device_list and bundle fetches; settle
        # answers them through the real iq module and the real pubsub reads.
        catch {c omemo encrypt $::test::omemoclient::ROMEO warm-up}
        ::test::omemoclient::settleClient
        # `encrypt` hands back the <encrypted/> node the module would put in a
        # stanza, not a status dict: a refusal is an error with a TACO_OMEMO_*
        # code, so getting a node at all is half the assertion.
        set node [c omemo encrypt $::test::omemoclient::ROMEO "good night"]
        # Romeo, holding only his own keys, gets the plaintext back out.
        ::test::omemoclient::romeoLearnsJuliet legacy
        set d [tacky::omemo::decrypt $::R $::test::omemoclient::JBARE \
                   [::taco::omemo::encFromNode $node]]
        list [dict get $node tag] [dict get $d status] \
             [encoding convertfrom utf-8 [dict get $d plaintext]]
    } -result {encrypted ok {good night}}

test omemo-client-key-transport-round-trip {a JET key transport: the peer unwraps the key we were handed} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers legacy
        catch {c omemo keyTransport $::test::omemoclient::ROMEO 16}
        ::test::omemoclient::settleClient
        set kt [c omemo keyTransport $::test::omemoclient::ROMEO 16]
        ::test::omemoclient::romeoLearnsJuliet legacy
        set d [tacky::omemo::decrypt $::R $::test::omemoclient::JBARE \
                   [::taco::omemo::encFromNode [dict get $kt enc]]]
        # The file, sealed under the key we hold, opens under the key he
        # unwrapped and the IV the header carried.
        set ct [tacky::omemo::media_encrypt_with [dict get $kt key] [dict get $kt iv] \
                    [encoding convertto utf-8 "the picture"]]
        list [dict get [dict get $kt enc] tag] \
             [string length [dict get $kt key]] [string length [dict get $kt iv]] \
             [dict get $d status] [dict get $d is_key_transport] \
             [expr {[dict get $d key] eq [dict get $kt key]}] \
             [xsearch [dict get $kt enc] payload -get body] \
             [encoding convertfrom utf-8 [tacky::omemo::media_decrypt [dict get $d key] \
                  [dict get [::taco::omemo::encFromNode [dict get $kt enc]] iv] $ct]]
    } -result {encrypted 16 12 ok 1 1 {} {the picture}}

test omemo-client-open-key-transport {a peer's JET key transport opens to its key, iv and sealing device} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers legacy
        ::test::omemoclient::romeoLearnsJuliet legacy
        set kt [tacky::omemo::key_transport_encrypt $::R legacy \
                    [list $::test::omemoclient::JBARE] 16]
        tacky::omemo::pending_clear $::R
        set node [::taco::omemo::encToNode [dict get $kt enc]]
        set opened [c omemo openKeyTransport $node $::test::omemoclient::ROMEO]
        set again [c omemo openKeyTransport $node $::test::omemoclient::ROMEO]
        # A message with a body is not a key transport, whatever it opens to.
        set msg [tacky::omemo::encrypt $::R legacy [list $::test::omemoclient::JBARE] \
                     [encoding convertto utf-8 hi]]
        tacky::omemo::pending_clear $::R
        set body [c omemo openKeyTransport [::taco::omemo::encToNode [dict get $msg enc]] \
                      $::test::omemoclient::ROMEO]
        list [dict get $opened status] \
             [expr {[dict get $opened key] eq [dict get $kt key]}] \
             [expr {[dict get $opened iv] eq [dict get $kt iv]}] \
             [dict get $opened device] \
             [expr {[dict get $opened fingerprint] eq [tacky::omemo::fingerprint $::R]}] \
             [expr {[dict get $opened trust] ne ""}] \
             [dict get $again status] [dict get $body status]
    } -result [list ok 1 1 $::test::omemoclient::RDEV 1 1 duplicate refused]

# XEP-0396 predates OMEMO 2, whose <encrypted/> has no <iv/>: under :2 the
# file's IV is wrapped after the key (tacky_omemo.h, ao_account_key_transport).
# Before 2026-09-30 keyTransport refused a :2 peer outright (TERMINAL), so a
# direct file to anyone on OMEMO 2 went up by HTTP instead.
test omemo-client-key-transport-under-v2 {a JET key transport to a :2 peer carries the IV inside the ratchet} \
    -constraints omemoV2 {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers v2
        catch {c omemo keyTransport $::test::omemoclient::ROMEO 16}
        ::test::omemoclient::settleClient
        set kt [c omemo keyTransport $::test::omemoclient::ROMEO 16]
        ::test::omemoclient::romeoLearnsJuliet v2
        set d [tacky::omemo::decrypt $::R $::test::omemoclient::JBARE \
                   [::taco::omemo::encFromNode [dict get $kt enc]]]
        list [dict get [dict get $kt enc] ns] \
             [llength [xsearch [dict get $kt enc] header iv]] \
             [string length [dict get $kt key]] [string length [dict get $kt iv]] \
             [dict get $d status] \
             [expr {[dict get $d key] eq "[dict get $kt key][dict get $kt iv]"}]
    } -result {urn:xmpp:omemo:2 0 16 12 ok 1}

test omemo-client-open-key-transport-under-v2 {a :2 peer's JET key transport opens to its key and iv; a heal's is no file key} \
    -constraints omemoV2 {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers v2
        ::test::omemoclient::romeoLearnsJuliet v2
        set kt [tacky::omemo::key_transport_encrypt $::R v2 \
                    [list $::test::omemoclient::JBARE] 32]
        tacky::omemo::pending_clear $::R
        set opened [c omemo openKeyTransport [::taco::omemo::encToNode [dict get $kt enc]] \
                        $::test::omemoclient::ROMEO]
        # A heartbeat is a key transport too, of 48 bytes that seal nothing.
        set hb [tacky::omemo::heartbeat $::R v2 $::test::omemoclient::JBARE [c omemo device_id]]
        tacky::omemo::pending_clear $::R
        set ping [c omemo openKeyTransport [::taco::omemo::encToNode [dict get $hb enc]] \
                      $::test::omemoclient::ROMEO]
        list [dict get $opened status] \
             [expr {[dict get $opened key] eq [dict get $kt key]}] \
             [expr {[dict get $opened iv] eq [dict get $kt iv]}] \
             [dict get $ping status]
    } -result {ok 1 1 not_a_file_key}

# XEP-0380 on the way out: the hint names the element that was sent. It said
# eu.siacs.conversations.axolotl whatever went out, so a :2 message told a
# client without OMEMO 2 that it was OMEMO 0.3 it could not read.
proc ::test::omemoclient::sentHint {p} {
    ::test::omemoclient::up
    ::test::omemoclient::romeoOffers $p
    c omemo set_enabled -jid $::test::omemoclient::ROMEO -value 1
    catch {c omemo encrypt $::test::omemoclient::ROMEO warm-up}
    ::test::omemoclient::settleClient
    c conn clear
    c message send -chat $::test::omemoclient::ROMEO -body "wherefore"
    ::test::omemoclient::settleClient
    foreach s [c conn get_written] {
        if {[dict get $s tag] eq "message" && [xsearch $s -get @to] eq $::test::omemoclient::ROMEO} {
            return [list [lmap e [xsearch $s encrypted] {dict get $e ns}] \
                [xsearch $s encryption -ns urn:xmpp:eme:0 -get @namespace]]
        }
    }
    return "nothing sent"
}

test omemo-client-eme-names-omemo-2 {a message sent under OMEMO 2 says so in its encryption hint} \
    -constraints omemoV2 {*}$::test::omemoclient::common -body {
        ::test::omemoclient::sentHint v2
    } -result {urn:xmpp:omemo:2 urn:xmpp:omemo:2}

# A peer on OMEMO 0.3 alone still gets a double envelope: our own device is
# on our :2 list, so the :2 element is there for it, and the marker with it
# (the user's ruling of 2026-10-01). While :2 is off, the 0.3 element goes
# alone, with the 0.3 marker (the user, 2026-10-01: the fallback body and
# its marker go with every OMEMO message).
test omemo-client-eme-for-a-peer-on-omemo-0.3-alone {a message to a peer on OMEMO 0.3 alone carries its 0.3 element, then the :2 element for our own device, and the :2 marker; while :2 is off, the 0.3 element alone and the 0.3 marker} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::sentHint legacy
    } -result [expr {$::taco::omemo::V2_ENABLED
        ? {{eu.siacs.conversations.axolotl urn:xmpp:omemo:2} urn:xmpp:omemo:2}
        : {eu.siacs.conversations.axolotl eu.siacs.conversations.axolotl}}]

# XEP-0380 on the way in: a message encrypted with a method this client
# cannot read is stored as a notice naming the method, and marked so, rather
# than as its fallback body -- the sender's "I sent you an encrypted message"
# text read as if it were what they said.
proc ::test::omemoclient::unreadableRow {children} {
    ::test::omemoclient::up
    c conn feed [j message -from $::test::omemoclient::ROMEO/garden -to $::test::omemoclient::JFULL \
        -type chat -id pgp[incr ::test::omemoclient::seq] {
            foreach n $children { j #as-is $n }
            j stanza-id -ns urn:xmpp:sid:0 -id sid-pgp$::test::omemoclient::seq -by $::test::omemoclient::JBARE
        }]
    ::test::omemoclient::settleClient
    set row [lindex [c message messagestore rows $::test::omemoclient::ROMEO] end]
    list [dict get $row body] [dict get $row encryption]
}

test omemo-client-openpgp-message-is-a-notice {an OpenPGP for XMPP message is stored as a notice naming the method} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::unreadableRow [list \
            [j openpgp -ns urn:xmpp:openpgp:0 -body aGVsbG8=] \
            [j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:openpgp:0] \
            [j body -body "This message is encrypted with OpenPGP for XMPP"]]
    } -result {{[OpenPGP for XMPP] This message is encrypted with OpenPGP for XMPP, which this client cannot read.} unreadable:urn:xmpp:openpgp:0}

test omemo-client-unknown-method-is-named-by-its-hint {an unknown method is named by the hint's name, or else its namespace} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::unreadableRow [list \
            [j encryption -ns urn:xmpp:eme:0 -namespace urn:example:crypto:0 -name Example] \
            [j body -body "encrypted, sorry"]]
    } -result {{[Example] This message is encrypted with Example, which this client cannot read.} unreadable:urn:example:crypto:0}

test omemo-client-legacy-pgp-without-a-hint-is-a-notice {a XEP-0027 payload is recognised without a hint} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::unreadableRow [list \
            [j x -ns jabber:x:encrypted -body hQEMA] \
            [j body -body "This message is encrypted."]]
    } -result {{[Legacy OpenPGP] This message is encrypted with Legacy OpenPGP, which this client cannot read.} unreadable:jabber:x:encrypted}

test omemo-client-omemo-hint-without-ciphertext-is-a-notice {an OMEMO hint whose <encrypted/> is missing is no cleartext message either} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::unreadableRow [list \
            [j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:omemo:2 -name OMEMO] \
            [j body -body "I sent you an OMEMO encrypted message but your client doesn't support OMEMO."]]
    } -result {{[OMEMO 2] This message is encrypted with OMEMO 2, which this client cannot read.} unreadable:urn:xmpp:omemo:2}

# OTR is one more method this client cannot read (it was removed on
# 2026-10-01): with its hint, and without one by the "?OTR:" a data message
# starts with or the "?OTR," of a fragment.
test omemo-client-otr-message-is-a-notice {an OTR message with its hint is stored as a notice naming OTR} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::unreadableRow [list \
            [j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:otr:0] \
            [j body -body "?OTR:AAMDAAAAAAEAAAAB"]]
    } -result {{[OTR] This message is encrypted with OTR, which this client cannot read.} unreadable:urn:xmpp:otr:0}

test omemo-client-otr-data-without-a-hint-is-a-notice {an OTR data message or fragment is recognised by its body without a hint} \
    {*}$::test::omemoclient::common -body {
        list {*}[::test::omemoclient::unreadableRow [list [j body -body "?OTR:AAMDAAAAAAEAAAAB"]]] \
            {*}[::test::omemoclient::unreadableRow [list [j body -body "?OTR,1,3,?OTR:AAMD,"]]]
    } -result {{[OTR] This message is encrypted with OTR, which this client cannot read.} unreadable:urn:xmpp:otr:0 {[OTR] This message is encrypted with OTR, which this client cannot read.} unreadable:urn:xmpp:otr:0}

# XEP-0280 carbons through the real client: the unwrap in client.tcl, then
# OMEMO on the inner message. No test sent one through before 2026-09-30.
# A received carbon is romeo's message to another of our resources; a sent
# carbon is one our other device (J2, a bare tackyomemo account under our own
# JID) wrote to romeo, which this device reads because J2 encrypted to it.
proc ::test::omemoclient::carbon {kind inner} {
    variable JBARE; variable JFULL
    j message -from $JBARE -to $JFULL -type chat {
        j $kind -ns urn:xmpp:carbons:2 {
            j forwarded -ns urn:xmpp:forward:0 { j #as-is $inner }
        }
    }
}

# The :2 envelope a client writes; `to` is the bare JID it is for.
proc ::test::omemoclient::envelope {text from to} {
    ::tacky::xml::write [j envelope -ns urn:xmpp:sce:1 {
        j content { j body -ns jabber:client -body $text }
        j rpad -body xyz
        j time -stamp [clock format [clock seconds] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
        j to -jid $to
        j from -jid $from
    }]
}

foreach ::p {legacy v2} {
    # The :2 cases while :2 is on (omemo.tcl V2_ENABLED).
    set ::pc [expr {$::p eq "v2" ? "omemoV2" : ""}]
    test omemo-client-received-carbon-$::p "a received carbon of romeo's message to our other resource is decrypted ($::p)" \
        -constraints $::pc {*}$::test::omemoclient::common -body {
            ::test::omemoclient::up
            ::test::omemoclient::romeoOffers $::p
            ::test::omemoclient::romeoLearnsJuliet $::p
            set inner [::test::omemoclient::romeoSends "to your phone too" $::p]
            dict set inner attrs to $::test::omemoclient::JBARE/phone
            c conn feed [::test::omemoclient::carbon received $inner]
            ::test::omemoclient::settleClient
            ::test::omemoclient::storedBodies $::test::omemoclient::ROMEO
        } -result {{to your phone too}}

    test omemo-client-sent-carbon-$::p "a sent carbon of our other device's message to romeo is decrypted and stored as ours ($::p)" \
        -constraints $::pc {*}$::test::omemoclient::common -body {
            ::test::omemoclient::up
            ::test::omemoclient::romeoOffers $::p
            set me [c omemo device_id]
            set J2 [tacky::omemo::new $::test::omemoclient::JBARE 777 10 [clock seconds]]
            tacky::omemo::set_device_list $J2 $::test::omemoclient::JBARE $::p [list 777 $me]
            tacky::omemo::set_device_list $J2 $::test::omemoclient::ROMEO $::p [list $::test::omemoclient::RDEV]
            set bundle [srv item $::test::omemoclient::JBARE [tacky::omemo::bundles_node $::p $me] \
                            [expr {$::p eq "v2" ? $me : "current"}]]
            tacky::omemo::set_bundle $J2 $::test::omemoclient::JBARE $me [::taco::omemo::bundleFromNode $bundle $::p]
            tacky::omemo::set_bundle $J2 $::test::omemoclient::ROMEO $::test::omemoclient::RDEV \
                [tacky::omemo::bundle $::R $::p]
            set text "sent from the phone"
            set pt [expr {$::p eq "v2" ? [::test::omemoclient::envelope $text \
                $::test::omemoclient::JBARE $::test::omemoclient::ROMEO] : $text}]
            set r [tacky::omemo::encrypt $J2 $::p [list $::test::omemoclient::ROMEO] [encoding convertto utf-8 $pt]]
            tacky::omemo::close $J2
            set inner [j message -from $::test::omemoclient::JBARE/phone -to $::test::omemoclient::ROMEO \
                -type chat -id phone1 {
                    j #as-is [::taco::omemo::encToNode [dict get $r enc]]
                    j body -body "I sent you an OMEMO encrypted message but your client doesn't support OMEMO."
                }]
            c conn feed [::test::omemoclient::carbon sent $inner]
            ::test::omemoclient::settleClient
            set row [lindex [c message messagestore rows $::test::omemoclient::ROMEO] end]
            list [dict get $r status] [::test::omemoclient::storedBodies $::test::omemoclient::ROMEO] \
                [dict get $row encryption] [expr {[dict get $row own_id] ne "" || [jid bare [dict get $row from_jid]] eq $::test::omemoclient::JBARE}]
        } -result {ok {{sent from the phone}} omemo 1}
}
unset ::p ::pc

test omemo-client-device_list-event-reaches-the-module \
    {a PEP device_list notification is routed by the real pubsub module} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        set node [tacky::omemo::devices_node legacy]
        c conn feed [j message -from $::test::omemoclient::ROMEO \
                           -to $::test::omemoclient::JFULL -type headline {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node $node {
                    j item -id current {
                        j #as-is [::taco::omemo::deviceListToNode legacy \
                                      [list $::test::omemoclient::RDEV]]
                    }
                }
            }
        }]
        ::test::omemoclient::settleClient
        # The module learned the peer's devices without anyone asking for them.
        c omemo device_list -jid $::test::omemoclient::ROMEO
    } -result $::test::omemoclient::RDEV

# ---- what stands beside the ciphertext, end to end -----------------------------
#
# The rule test_omemo.tcl's last section checks on the synthesised node, seen
# from the store: an unencrypted <replace/> beside a :2 ciphertext corrects
# nothing, an unencrypted <x oob/> makes no attachment, and a <replace/> inside
# the envelope -- or beside a legacy ciphertext, the only place that profile
# has -- corrects as before. Then the two seams the stand-in cannot reach:
# Classify, which the MUC and MAM paths hand the wire form, reads the patch
# off the decrypted node and not off the wire; and BuildMessageStanza puts our
# own pointers where each profile's reader looks.

proc ::test::omemoclient::latest {chat} {
    dict get [c message messagestore get latest $chat] messages
}

# Bring romeo up under $p and let him send $text; returns the stanza fed.
proc ::test::omemoclient::romeoUpAndSends {p text} {
    up
    romeoOffers $p
    romeoLearnsJuliet $p
    set s [romeoSends $text $p]
    c conn feed $s
    settleClient
    return $s
}

test omemo-client-outer-replace-corrects-nothing {an unencrypted <replace/> beside a :2 ciphertext does not rewrite the message it names} \
    -constraints omemoV2 {*}$::test::omemoclient::common -body {
        set first [::test::omemoclient::romeoUpAndSends v2 "original"]
        c conn feed [::test::omemoclient::romeoSends "authentic text" v2 [list \
            [j replace -ns urn:xmpp:message-correct:0 -id [xsearch $first -get @id]]]]
        ::test::omemoclient::settleClient
        set rows [::test::omemoclient::latest $::test::omemoclient::ROMEO]
        list [lmap m $rows { dict get $m content body }] [lmap m $rows { dict get $m edited }]
    } -result {{original {authentic text}} {0 0}}

test omemo-client-envelope-replace-corrects {a <replace/> inside the :2 envelope rewrites the message it names} \
    -constraints omemoV2 {*}$::test::omemoclient::common -body {
        set first [::test::omemoclient::romeoUpAndSends v2 "helo"]
        c conn feed [::test::omemoclient::romeoSends "hello world" v2 {} [list \
            [j replace -ns urn:xmpp:message-correct:0 -id [xsearch $first -get @id]]]]
        ::test::omemoclient::settleClient
        set rows [::test::omemoclient::latest $::test::omemoclient::ROMEO]
        list [lmap m $rows { dict get $m content body }] [lmap m $rows { dict get $m edited }] \
            [dict get [lindex $rows 0] encryption]
    } -result {{{hello world}} 1 omemo}

test omemo-client-legacy-outer-replace-corrects {beside a legacy ciphertext the outer <replace/> still corrects: the profile has no other place for it} \
    {*}$::test::omemoclient::common -body {
        set first [::test::omemoclient::romeoUpAndSends legacy "helo"]
        c conn feed [::test::omemoclient::romeoSends "hello world" legacy [list \
            [j replace -ns urn:xmpp:message-correct:0 -id [xsearch $first -get @id]]]]
        ::test::omemoclient::settleClient
        set rows [::test::omemoclient::latest $::test::omemoclient::ROMEO]
        list [lmap m $rows { dict get $m content body }] [lmap m $rows { dict get $m edited }]
    } -result {{{hello world}} 1}

test omemo-client-outer-oob-is-no-attachment {an unencrypted <x oob/> beside the ciphertext hangs no attachment on the message} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers legacy
        ::test::omemoclient::romeoLearnsJuliet legacy
        c conn feed [::test::omemoclient::romeoSends "look" legacy [list \
            [j x -ns jabber:x:oob { j url -body https://attacker.example/x.png }]]]
        ::test::omemoclient::settleClient
        set m [lindex [::test::omemoclient::latest $::test::omemoclient::ROMEO] 0]
        list [dict get $m content type] [dict get $m content body] [dict get $m encryption]
    } -result {text look omemo}

test omemo-client-sealed-patch-read-after-decrypt {Classify, handed the wire form as the MUC and MAM paths hand it, reads the patch off the decrypted node} \
    -constraints omemoV2 {*}$::test::omemoclient::common -body {
        set first [::test::omemoclient::romeoUpAndSends v2 "helo"]
        set target [xsearch $first -get @id]
        set rep [j replace -ns urn:xmpp:message-correct:0 -id $target]
        set outer [::test::omemoclient::romeoSends "authentic text" v2 [list $rep]]
        set inner [::test::omemoclient::romeoSends "hello world" v2 {} [list $rep]]
        set v1 [c message Classify $::test::omemoclient::ROMEO $outer [clock microseconds] [list "" "" ""]]
        set v2 [c message Classify $::test::omemoclient::ROMEO $inner [clock microseconds] [list "" "" ""]]
        list [dict get $v1 verdict] [dict get $v1 msg body] \
            [dict get $v2 verdict] [dict get $v2 new_body] [dict get $v2 encryption]
    } -result {new {authentic text} edit {hello world} omemo}

test omemo-client-own-pointers-inside-the-envelope {BuildMessageStanza puts our <replace/> and <reply/> inside a :2 envelope, not beside it} \
    -constraints omemoV2 {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers v2
        catch {c omemo encrypt $::test::omemoclient::ROMEO warm-up}
        ::test::omemoclient::settleClient
        set s [c message BuildMessageStanza wire $::test::omemoclient::ROMEO "fixed" o1 chat \
            $::test::omemoclient::ROMEO omemo r1 $::test::omemoclient::ROMEO 0 m1]
        ::test::omemoclient::romeoLearnsJuliet v2
        set d [tacky::omemo::decrypt $::R $::test::omemoclient::JBARE \
                   [::taco::omemo::encFromNode [lindex [xsearch $s encrypted] 0]]]
        set envelope [::tacky::xml::parse [encoding convertfrom utf-8 [dict get $d plaintext]]]
        list [dict get $d status] [llength [xsearch $s replace]] [llength [xsearch $s reply]] \
            [xsearch $envelope content body -get body] \
            [xsearch $envelope content replace -get @id] [xsearch $envelope content reply -get @id]
    } -result {ok 0 0 fixed m1 r1}

test omemo-client-own-pointers-beside-legacy {BuildMessageStanza puts our <replace/> and <reply/> beside a legacy ciphertext, where its readers look} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers legacy
        catch {c omemo encrypt $::test::omemoclient::ROMEO warm-up}
        ::test::omemoclient::settleClient
        set s [c message BuildMessageStanza wire $::test::omemoclient::ROMEO "fixed" o1 chat \
            $::test::omemoclient::ROMEO omemo r1 $::test::omemoclient::ROMEO 0 m1]
        ::test::omemoclient::romeoLearnsJuliet legacy
        set d [tacky::omemo::decrypt $::R $::test::omemoclient::JBARE \
                   [::taco::omemo::encFromNode [lindex [xsearch $s encrypted] 0]]]
        list [dict get $d status] [encoding convertfrom utf-8 [dict get $d plaintext]] \
            [xsearch $s replace -get @id] [xsearch $s reply -get @id] \
            [expr {[lmap b [xsearch $s body] {dict get $b body}] eq [list $::taco::omemo::FALLBACK_BODY]}]
    } -result {ok fixed m1 r1 1}

# The double envelope (the user's ruling of 2026-10-01, reversing 929d098's
# "one send, one stanza, one envelope"; reports/OMEMO_issues.md §5): one
# stanza, and in it an OMEMO 2 element for every device on the :2 lists and,
# when some device is on a legacy list alone, a 0.3 element for those
# devices, legacy first. A device on both lists -- romeo's RDEV here, and
# ours -- gets only the :2 one. Still one stanza: nothing sends the other
# profile's element in a second one, which was the doubled message a Dino
# contact saw on 2026-09-28 (that one's second copy was the fallback body,
# which no longer goes out).
proc ::test::omemoclient::romeoDevice {dev} {
    variable ROMEO; variable RH
    set RH($dev) [tacky::omemo::new $ROMEO $dev 10 [clock seconds]]
    tacky::omemo::pending_clear $RH($dev)
    return $RH($dev)
}
proc ::test::omemoclient::handleOf {dev} {
    variable RDEV; variable RH
    if {$dev == $RDEV} { return $::R }
    return $RH($dev)
}
# Romeo's device lists as the server serves them: the legacy one $legacy,
# the :2 one $v2 (lists of devices, each with its bundle under that profile).
proc ::test::omemoclient::romeoLists {legacy v2} {
    variable ROMEO
    foreach p {legacy v2} devs [list $legacy $v2] {
        srv put $ROMEO [tacky::omemo::devices_node $p] current \
            [::taco::omemo::deviceListToNode $p $devs]
        foreach dev $devs {
            srv put $ROMEO [tacky::omemo::bundles_node $p $dev] \
                [expr {$p eq "v2" ? $dev : "current"}] \
                [::taco::omemo::bundleToNode [tacky::omemo::bundle [handleOf $dev] $p]]
        }
    }
}
# Device handle $h (of $owner) learns juliet's device under $p.
proc ::test::omemoclient::learnJuliet {h p} {
    variable JBARE
    set dev [c omemo device_id]
    tacky::omemo::set_device_list $h $JBARE $p [list $dev]
    set bundle [srv item $JBARE [tacky::omemo::bundles_node $p $dev] \
                    [expr {$p eq "v2" ? $dev : "current"}]]
    tacky::omemo::set_bundle $h $JBARE $dev [::taco::omemo::bundleFromNode $bundle $p]
}
# Send $text to romeo with OMEMO on; the stanza written, or "" if none.
proc ::test::omemoclient::sendRomeo {text} {
    variable ROMEO
    c omemo set_enabled -jid $ROMEO -value 1
    catch {c omemo encrypt_message $ROMEO warm-up}
    settleClient
    catch {c omemo encrypt_message $ROMEO warm-up}
    settleClient
    c conn clear
    c message send -chat $ROMEO -body $text
    settleClient
    set out ""
    foreach s [c conn get_written] {
        if {[dict get $s tag] eq "message" && [xsearch $s -get @to] eq $ROMEO} {
            if {$out ne ""} { return "two stanzas" }
            set out $s
        }
    }
    return $out
}
# {ns {rid ...}} per <encrypted/> of a stanza, in wire order.
proc ::test::omemoclient::shape {s} {
    lmap e [xsearch $s encrypted] {
        list [::taco::omemo::profileOf $e] \
            [lsort -integer [lmap k [dict get [::taco::omemo::encFromNode $e] keys] {dict get $k device}]]
    }
}
# What device handle $h reads of stanza $s, under its element of profile $p.
proc ::test::omemoclient::readsAs {h s p} {
    variable JBARE
    foreach e [xsearch $s encrypted] {
        if {[::taco::omemo::profileOf $e] ne $p} continue
        set d [tacky::omemo::decrypt $h $JBARE [::taco::omemo::encFromNode $e]]
        tacky::omemo::pending_clear $h
        if {[dict get $d status] ne "ok"} { return [dict get $d status] }
        set text [encoding convertfrom utf-8 [dict get $d plaintext]]
        if {$p eq "v2"} { return [xsearch [::tacky::xml::parse $text] content body -get body] }
        return $text
    }
    return "no $p element"
}

test omemo-client-double-envelope-for-a-peer-with-a-legacy-only-device \
    {a peer with a device on both lists and one on the legacy list alone gets one stanza: a 0.3 element for the legacy-only device, then a :2 element for the other and ours, each read by its own device} \
    -constraints omemoV2 {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoDevice 4343
        ::test::omemoclient::romeoLists [list $::test::omemoclient::RDEV 4343] [list $::test::omemoclient::RDEV]
        set s [::test::omemoclient::sendRomeo "net ja"]
        set me [c omemo device_id]
        ::test::omemoclient::learnJuliet $::R v2
        ::test::omemoclient::learnJuliet $::test::omemoclient::RH(4343) legacy
        set eme [xsearch $s encryption -ns urn:xmpp:eme:0]
        list [expr {[::test::omemoclient::shape $s] eq [list [list legacy {4343}] \
                    [list v2 [lsort -integer [list $::test::omemoclient::RDEV $me]]]]}] \
            [::test::omemoclient::readsAs $::R $s v2] \
            [::test::omemoclient::readsAs $::test::omemoclient::RH(4343) $s legacy] \
            [llength [xsearch $s body]] [llength $eme] [xsearch [lindex $eme 0] -get @namespace] \
            [::test::omemoclient::storedBodies $::test::omemoclient::ROMEO]
    } -result {1 {net ja} {net ja} 0 1 urn:xmpp:omemo:2 {{net ja}}}

test omemo-client-one-element-for-a-peer-on-omemo-2-alone \
    {a peer whose every device is on the :2 list gets the :2 element alone} \
    -constraints omemoV2 {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoDevice 4343
        ::test::omemoclient::romeoLists [list $::test::omemoclient::RDEV 4343] \
            [list $::test::omemoclient::RDEV 4343]
        set s [::test::omemoclient::sendRomeo "only two"]
        set me [c omemo device_id]
        ::test::omemoclient::learnJuliet $::test::omemoclient::RH(4343) v2
        list [expr {[::test::omemoclient::shape $s] eq [list [list v2 \
                    [lsort -integer [list $::test::omemoclient::RDEV 4343 $me]]]]}] \
            [::test::omemoclient::readsAs $::test::omemoclient::RH(4343) $s v2]
    } -result {1 {only two}}

test omemo-client-double-envelope-for-a-peer-on-omemo-0.3-alone \
    {a peer on the legacy list alone gets the 0.3 element, and our own device the :2 one} \
    -constraints omemoV2 {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoLists [list $::test::omemoclient::RDEV] {}
        set s [::test::omemoclient::sendRomeo "old friend"]
        set me [c omemo device_id]
        ::test::omemoclient::learnJuliet $::R legacy
        list [expr {[::test::omemoclient::shape $s] eq [list [list legacy [list $::test::omemoclient::RDEV]] \
                    [list v2 [list $me]]]}] \
            [::test::omemoclient::readsAs $::R $s legacy]
    } -result {1 {old friend}}

test omemo-client-double-envelope-for-our-own-legacy-only-device \
    {our other device on our legacy list alone gets the 0.3 element of a message to a peer on OMEMO 2} \
    -constraints omemoV2 {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        set me [c omemo device_id]
        set J3 [tacky::omemo::new $::test::omemoclient::JBARE 777 10 [clock seconds]]
        tacky::omemo::pending_clear $J3
        set ::test::omemoclient::RH(777) $J3
        srv put $::test::omemoclient::JBARE [tacky::omemo::bundles_node legacy 777] current \
            [::taco::omemo::bundleToNode [tacky::omemo::bundle $J3 legacy]]
        set list [::taco::omemo::deviceListToNode legacy [list $me 777]]
        srv put $::test::omemoclient::JBARE [tacky::omemo::devices_node legacy] current $list
        c conn feed [j message -from $::test::omemoclient::JBARE -to $::test::omemoclient::JFULL -type headline {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node [tacky::omemo::devices_node legacy] {
                    j item -id current { j #as-is $list }
                }
            }
        }]
        ::test::omemoclient::settleClient
        ::test::omemoclient::romeoLists {} [list $::test::omemoclient::RDEV]
        set s [::test::omemoclient::sendRomeo "to all of me"]
        ::test::omemoclient::learnJuliet $J3 legacy
        list [expr {[::test::omemoclient::shape $s] eq [list [list legacy {777}] \
                    [list v2 [lsort -integer [list $::test::omemoclient::RDEV $me]]]]}] \
            [::test::omemoclient::readsAs $J3 $s legacy]
    } -result {1 {to all of me}}

test omemo-client-untrusted-v2-device-is-not-sent-legacy \
    {a device on both lists that is untrusted gets neither element, and is not sent 0.3 in place of :2} \
    -constraints omemoV2 {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoDevice 4343
        ::test::omemoclient::romeoLists [list $::test::omemoclient::RDEV 4343] [list $::test::omemoclient::RDEV]
        catch {c omemo encrypt_message $::test::omemoclient::ROMEO warm-up}
        ::test::omemoclient::settleClient
        c omemo trust -jid $::test::omemoclient::ROMEO -device $::test::omemoclient::RDEV -state untrusted
        set s [::test::omemoclient::sendRomeo "not you"]
        set me [c omemo device_id]
        list [expr {[::test::omemoclient::shape $s] eq [list [list legacy {4343}] [list v2 [list $me]]]}]
    } -result 1

test omemo-client-proven-v2-device-off-the-v2-list-is-not-sent-legacy \
    {a device proven to speak :2 that the :2 list no longer names is not sent 0.3: the send fails closed and its row says downgrade} \
    -constraints omemoV2 {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoLists [list $::test::omemoclient::RDEV] [list $::test::omemoclient::RDEV]
        set first [::test::omemoclient::sendRomeo "while it lasts"]
        # The server now withholds romeo's :2 list.
        set empty [::taco::omemo::deviceListToNode v2 {}]
        srv put $::test::omemoclient::ROMEO [tacky::omemo::devices_node v2] current $empty
        c conn feed [j message -from $::test::omemoclient::ROMEO -to $::test::omemoclient::JFULL -type headline {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node [tacky::omemo::devices_node v2] {
                    j item -id current { j #as-is $empty }
                }
            }
        }]
        ::test::omemoclient::settleClient
        set code [catch {c omemo encrypt_message $::test::omemoclient::ROMEO "downgrade me"} msg opts]
        set s [::test::omemoclient::sendRomeo "downgrade me"]
        set row [lindex [c message messagestore rows $::test::omemoclient::ROMEO] end]
        list [llength [xsearch $first encrypted]] $code [dict get $opts -errorcode] $s \
            [dict get $row server_status] \
            [lmap r [c omemo trust_list -jid $::test::omemoclient::ROMEO] {dict get $r downgrade}]
    } -result {1 1 {TACO_OMEMO_TERMINAL DOWNGRADE} {} failed 1}

# The outside of our own OMEMO message: XEP-0384's fallback body goes out
# (the user, 2026-10-01), yet the row, the chat list's preview and the <New>
# the host draws from are the plaintext the user typed, never the stand-in;
# the wire carries a <store/> hint and the one marker, named OMEMO; and the
# peer still reads the text from the envelope.
test omemo-client-sent-message-keeps-the-plaintext-and-sends-the-fallback-body \
    {a message sent under OMEMO 2 is stored and previewed as its text, while the wire has the fallback <body/>, a <store/> hint and one :2 marker named OMEMO, and the peer decrypts the text} \
    -constraints omemoV2 {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers v2
        c omemo set_enabled -jid $::test::omemoclient::ROMEO -value 1
        catch {c omemo encrypt $::test::omemoclient::ROMEO warm-up}
        ::test::omemoclient::settleClient
        c conn clear
        c message send -chat $::test::omemoclient::ROMEO -body "parting is such sweet sorrow"
        ::test::omemoclient::settleClient
        set s ""
        foreach w [c conn get_written] {
            if {[dict get $w tag] eq "message"
                    && [xsearch $w -get @to] eq $::test::omemoclient::ROMEO} { set s $w }
        }
        ::test::omemoclient::romeoLearnsJuliet v2
        set d [tacky::omemo::decrypt $::R $::test::omemoclient::JBARE \
                   [::taco::omemo::encFromNode [lindex [xsearch $s encrypted] 0]]]
        set envelope [::tacky::xml::parse [encoding convertfrom utf-8 [dict get $d plaintext]]]
        set eme [xsearch $s encryption -ns urn:xmpp:eme:0]
        list [::test::omemoclient::storedBodies $::test::omemoclient::ROMEO] \
            [dict get [c message messagestore lastMessage $::test::omemoclient::ROMEO] content body] \
            [expr {[lmap b [xsearch $s body] {dict get $b body}] eq [list $::taco::omemo::FALLBACK_BODY]}] \
            [llength [xsearch $s store -ns urn:xmpp:hints]] \
            [llength $eme] [xsearch [lindex $eme 0] -get @namespace] \
            [xsearch [lindex $eme 0] -get @name] \
            [xsearch $envelope content body -get body]
    } -result {{{parting is such sweet sorrow}} {parting is such sweet sorrow} 1 1 1 urn:xmpp:omemo:2 OMEMO {parting is such sweet sorrow}}

# ---- reading a double envelope ------------------------------------------------
#
# FindEncrypted picks the element keyed for this device, :2 first (omemo-rx);
# DoDecrypt still refuses a 0.3 element from a peer's device proven to speak
# :2. A double envelope is read by each device through its own element, ours
# included, and never trips that rule.

# The double envelope device handle $h of $owner writes to $to, as
# ao_account_encrypt_dual builds it: the stanza, legacy element first.
proc ::test::omemoclient::dualFrom {h owner to text from toFull} {
    set r [tacky::omemo::encrypt_dual $h [list $to] \
        [encoding convertto utf-8 [envelope $text $owner $to]] [encoding convertto utf-8 $text]]
    tacky::omemo::pending_clear $h
    if {[dict get $r status] ne "ok"} { error "cannot encrypt: $r" }
    return [j message -from $from -to $toFull -type chat -id d[incr ::test::omemoclient::seq] {
        foreach p {legacy v2} {
            if {[dict size [dict get $r $p]]} { j #as-is [::taco::omemo::encToNode [dict get $r $p enc]] }
        }
        j store -ns urn:xmpp:hints
        j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:omemo:2
        j stanza-id -ns urn:xmpp:sid:0 -id sid-d$::test::omemoclient::seq -by $::test::omemoclient::JBARE
    }]
}

test omemo-client-reads-a-peers-double-envelope \
    {a peer's double envelope, keyed for this device in its :2 element and for our legacy-only device in its 0.3 one, is read through the :2 element} \
    -constraints omemoV2 {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers v2
        ::test::omemoclient::romeoOffers legacy
        set me [c omemo device_id]
        set J3 [tacky::omemo::new $::test::omemoclient::JBARE 777 10 [clock seconds]]
        set ::test::omemoclient::RH(777) $J3
        ::test::omemoclient::romeoLearnsJuliet v2
        tacky::omemo::set_device_list $::R $::test::omemoclient::ROMEO legacy [list $::test::omemoclient::RDEV]
        tacky::omemo::set_device_list $::R $::test::omemoclient::JBARE legacy [list $me 777]
        tacky::omemo::set_bundle $::R $::test::omemoclient::JBARE 777 [tacky::omemo::bundle $J3 legacy]
        set s [::test::omemoclient::dualFrom $::R $::test::omemoclient::ROMEO $::test::omemoclient::JBARE \
            "both of you" $::test::omemoclient::ROMEO/garden $::test::omemoclient::JFULL]
        c conn feed $s
        ::test::omemoclient::settleClient
        list [expr {[::test::omemoclient::shape $s] eq [list {legacy 777} \
                    [list v2 [lsort -integer [list $::test::omemoclient::RDEV $me]]]]}] \
            [::test::omemoclient::storedBodies $::test::omemoclient::ROMEO] \
            [llength [lsearch -all -index 1 $::_emitted <DecryptFailed>]]
    } -result {1 {{both of you}} 0}

test omemo-client-reads-a-peers-0.3-element-when-it-lists-us-there-alone \
    {a peer that lists this device on our legacy list alone keys it in the 0.3 element of its double envelope, which is read} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers legacy
        ::test::omemoclient::romeoLearnsJuliet legacy
        tacky::omemo::set_device_list $::R $::test::omemoclient::ROMEO v2 [list $::test::omemoclient::RDEV]
        tacky::omemo::set_device_list $::R $::test::omemoclient::JBARE v2 {}
        set s [::test::omemoclient::dualFrom $::R $::test::omemoclient::ROMEO $::test::omemoclient::JBARE \
            "legacy for you" $::test::omemoclient::ROMEO/garden $::test::omemoclient::JFULL]
        c conn feed $s
        ::test::omemoclient::settleClient
        list [lmap e [::test::omemoclient::shape $s] {lindex $e 0}] \
            [::test::omemoclient::storedBodies $::test::omemoclient::ROMEO]
    } -result {{legacy v2} {{legacy for you}}}

test omemo-client-reads-our-other-devices-double-envelope \
    {a sent carbon of our other device's double envelope to romeo is read through its :2 element} \
    -constraints omemoV2 {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers legacy
        set me [c omemo device_id]
        set J2 [tacky::omemo::new $::test::omemoclient::JBARE 778 10 [clock seconds]]
        set ::test::omemoclient::RH(778) $J2
        foreach p {legacy v2} {
            tacky::omemo::set_device_list $J2 $::test::omemoclient::JBARE $p [list 778 $me]
            set bundle [srv item $::test::omemoclient::JBARE [tacky::omemo::bundles_node $p $me] \
                            [expr {$p eq "v2" ? $me : "current"}]]
            tacky::omemo::set_bundle $J2 $::test::omemoclient::JBARE $me [::taco::omemo::bundleFromNode $bundle $p]
        }
        # romeo on the legacy list alone: the double envelope has a 0.3
        # element for him and a :2 one for our devices.
        tacky::omemo::set_device_list $J2 $::test::omemoclient::ROMEO legacy [list $::test::omemoclient::RDEV]
        tacky::omemo::set_device_list $J2 $::test::omemoclient::ROMEO v2 {}
        tacky::omemo::set_bundle $J2 $::test::omemoclient::ROMEO $::test::omemoclient::RDEV \
            [tacky::omemo::bundle $::R legacy]
        set inner [::test::omemoclient::dualFrom $J2 $::test::omemoclient::JBARE $::test::omemoclient::ROMEO \
            "from the phone, twice sealed" $::test::omemoclient::JBARE/phone $::test::omemoclient::ROMEO]
        c conn feed [::test::omemoclient::carbon sent $inner]
        ::test::omemoclient::settleClient
        list [expr {[::test::omemoclient::shape $inner] eq [list [list legacy $::test::omemoclient::RDEV] \
                    [list v2 [lsort -integer [list 778 $me]]]]}] \
            [::test::omemoclient::storedBodies $::test::omemoclient::ROMEO]
    } -result {1 {{from the phone, twice sealed}}}

test omemo-client-our-double-envelope-read-back \
    {our own double envelope from the archive is no phantom and no failure here, and our other devices read their elements of it} \
    -constraints omemoV2 {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        set me [c omemo device_id]
        set J2 [tacky::omemo::new $::test::omemoclient::JBARE 778 10 [clock seconds]]
        set J3 [tacky::omemo::new $::test::omemoclient::JBARE 777 10 [clock seconds]]
        set ::test::omemoclient::RH(778) $J2
        set ::test::omemoclient::RH(777) $J3
        srv put $::test::omemoclient::JBARE [tacky::omemo::bundles_node legacy 777] current \
            [::taco::omemo::bundleToNode [tacky::omemo::bundle $J3 legacy]]
        srv put $::test::omemoclient::JBARE [tacky::omemo::bundles_node v2 778] 778 \
            [::taco::omemo::bundleToNode [tacky::omemo::bundle $J2 v2]]
        foreach {p devs} [list legacy [list $me 777] v2 [list $me 778]] {
            set list [::taco::omemo::deviceListToNode $p $devs]
            srv put $::test::omemoclient::JBARE [tacky::omemo::devices_node $p] current $list
            c conn feed [j message -from $::test::omemoclient::JBARE -to $::test::omemoclient::JFULL -type headline {
                j event -ns http://jabber.org/protocol/pubsub#event {
                    j items -node [tacky::omemo::devices_node $p] {
                        j item -id current { j #as-is $list }
                    }
                }
            }]
        }
        ::test::omemoclient::settleClient
        ::test::omemoclient::romeoLists {} [list $::test::omemoclient::RDEV]
        set s [::test::omemoclient::sendRomeo "for the record"]
        set back [c omemo decryptForwarded [dict replace $s attrs \
            [dict merge [dict get $s attrs] [list from $::test::omemoclient::JFULL]]]]
        foreach {h p} [list $J2 v2 $J3 legacy] {
            ::test::omemoclient::learnJuliet $h $p
        }
        list [expr {[::test::omemoclient::shape $s] eq [list {legacy 777} \
                    [list v2 [lsort -integer [list $::test::omemoclient::RDEV 778 $me]]]]}] \
            [xsearch $back body -get body] \
            [llength [lsearch -all -index 1 $::_emitted <DecryptFailed>]] \
            [::test::omemoclient::readsAs $J2 $s v2] [::test::omemoclient::readsAs $J3 $s legacy]
    } -result {1 {} 0 {for the record} {for the record}}

# When a peer's device was last heard from (trustList's last_active) is the
# message's time as message.tcl vouches for it (TrustedStamp): our server's
# stamp in the offline flush, and never the peer's own.
proc ::test::omemoclient::delayed {by t} {
    j delay -ns urn:xmpp:delay -from $by \
        -stamp [clock format $t -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
}

proc ::test::omemoclient::lastActive {} {
    variable ROMEO; variable RDEV
    foreach row [c omemo trust_list -jid $ROMEO] {
        if {[dict get $row device] == $RDEV} { return [dict get $row last_active] }
    }
    return ""
}

test omemo-client-offline-stamp-dates-the-senders-last-activity {a message our server stored while we were away dates its device's last activity with the server's stamp} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers legacy
        ::test::omemoclient::romeoLearnsJuliet legacy
        # Ten days: inside the offline floor of a device's first session
        # (30 days back, message.tcl OfflineFloorBoundUs); older would be
        # the peer's stamp, not the flush's.
        set t [expr {[clock seconds] - 10 * 86400}]
        c conn feed [::test::omemoclient::romeoSends "while you were away" legacy \
            [list [::test::omemoclient::delayed capulet.lit $t]]]
        ::test::omemoclient::settleClient
        expr {[::test::omemoclient::lastActive] == $t}
    } -result 1

test omemo-client-peer-stamp-does-not-date-its-last-activity {a peer's own delay stamp is not believed: its device was last heard from when the message came} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers legacy
        ::test::omemoclient::romeoLearnsJuliet legacy
        set before [clock seconds]
        c conn feed [::test::omemoclient::romeoSends "back-dated" legacy \
            [list [::test::omemoclient::delayed $::test::omemoclient::ROMEO [expr {$before - 100 * 86400}]]]]
        ::test::omemoclient::settleClient
        expr {[::test::omemoclient::lastActive] >= $before}
    } -result 1

# ---- OMEMO 2 switched off (omemo.tcl V2_ENABLED) --------------------------------
#
# What message.tcl makes of the one 0.3 element encrypt_message now returns
# for a 1:1 chat: the stanza carries it alone, with the <store/> hint, the
# fallback body and the 0.3 XEP-0380 marker (no :2 one, BuildMessageStanza
# writes that only beside a :2 element); every device on the legacy lists
# reads it, and the row keeps the text.

test omemo-client-legacy-only-one-element-and-the-0.3-marker {with :2 off a peer with a device on both lists and one on the legacy list alone gets one stanza with one 0.3 element for both, the 0.3 marker named OMEMO and the fallback body} \
    -constraints omemoLegacyOnly {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoDevice 4343
        ::test::omemoclient::romeoLists [list $::test::omemoclient::RDEV 4343] [list $::test::omemoclient::RDEV]
        set s [::test::omemoclient::sendRomeo "one for all"]
        set me [c omemo device_id]
        ::test::omemoclient::learnJuliet $::R legacy
        ::test::omemoclient::learnJuliet $::test::omemoclient::RH(4343) legacy
        list [expr {[::test::omemoclient::shape $s] eq [list [list legacy \
                    [lsort -integer [list $::test::omemoclient::RDEV 4343 $me]]]]}] \
            [::test::omemoclient::readsAs $::R $s legacy] \
            [::test::omemoclient::readsAs $::test::omemoclient::RH(4343) $s legacy] \
            [lmap e [xsearch $s encryption] {list [xsearch $e -get @namespace] [xsearch $e -get @name]}] \
            [expr {[lmap b [xsearch $s body] {dict get $b body}] eq [list $::taco::omemo::FALLBACK_BODY]}] \
            [llength [xsearch $s store -ns urn:xmpp:hints]] \
            [::test::omemoclient::storedBodies $::test::omemoclient::ROMEO]
    } -result {1 {one for all} {one for all} {{eu.siacs.conversations.axolotl OMEMO}} 1 1 {{one for all}}}

test omemo-client-legacy-only-v2-message-is-a-placeholder {with :2 off a peer's message under :2 alone is stored as not encrypted for this device, and told as <DecryptFailed>} \
    -constraints omemoLegacyOnly {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        set dev [c omemo device_id]
        # Romeo still has juliet's :2 keys from before the switch.
        tacky::omemo::set_device_list $::R $::test::omemoclient::JBARE v2 [list $dev]
        tacky::omemo::set_device_list $::R $::test::omemoclient::ROMEO v2 [list $::test::omemoclient::RDEV]
        tacky::omemo::set_bundle $::R $::test::omemoclient::JBARE $dev \
            [tacky::omemo::bundle [c omemo handle] v2]
        c conn feed [::test::omemoclient::romeoSends "unread" v2]
        ::test::omemoclient::settleClient
        set ev [lindex [lsearch -all -inline -index 1 $::_emitted <DecryptFailed>] 0]
        list [::test::omemoclient::storedBodies $::test::omemoclient::ROMEO] \
            [dict get [lrange $ev 2 end] -reason]
    } -result {{{[OMEMO] Message not encrypted for this device}} not_for_us}

# ---- a peer without OMEMO ----------------------------------------------------
#
# A chat whose peer announces no OMEMO device (a contact whose client has
# none, a gateway's transport JID) is in the clear by default: a message to
# it goes out unencrypted, even one written before the peer's lists were
# known and held for them, instead of failing for good with "no usable
# recipients". Switched on by the user, the same chat fails closed.

# The <message/>s written to romeo.
proc ::test::omemoclient::toRomeo {} {
    set out {}
    foreach w [c conn get_written] {
        if {[dict get $w tag] eq "message"
                && [xsearch $w -get @to] eq $::test::omemoclient::ROMEO} { lappend out $w }
    }
    return $out
}

# The last row of romeo's chat as {server_status fail_reason encryption}.
proc ::test::omemoclient::lastRow {} {
    set row [lindex [c message messagestore rows $::test::omemoclient::ROMEO] end]
    list [dict get $row server_status] [dict get $row fail_reason] [dict get $row encryption]
}

test omemo-client-peer-without-omemo-gets-plaintext {a message written before a peer's lists were known, to a peer that turns out to have no OMEMO, goes out in the clear once they are, its row restamped; the next goes in the clear at once} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        c conn clear
        set ::_emitted {}
        c message send -chat $::test::omemoclient::ROMEO -body "art thou there"
        set held [list [llength [::test::omemoclient::toRomeo]] [lindex [::test::omemoclient::lastRow] 2]]
        ::test::omemoclient::settleClient
        set first [::test::omemoclient::toRomeo]
        set row [::test::omemoclient::lastRow]
        c message send -chat $::test::omemoclient::ROMEO -body "it is the east"
        set all [::test::omemoclient::toRomeo]
        set restamp [lmap e $::_emitted {
            if {[lindex $e 1] ne "<Status>" || ![dict exists [lrange $e 2 end] -encryption]} continue
            dict get [lrange $e 2 end] -encryption
        }]
        list $held $row [lindex [::test::omemoclient::lastRow] 2] \
            [lmap s $all { xsearch $s body -get body }] \
            [lmap s $all { llength [xsearch $s encrypted] }] $restamp \
            [dict get [c omemo chat_state -jid $::test::omemoclient::ROMEO] reason]
    } -result {{0 omemo} {pending {} {}} {} {{art thou there} {it is the east}} {0 0} {{}} peer_unsupported}

test omemo-client-explicit-enable-fails-closed-for-a-peer-without-omemo {switched on by the user, a message to a peer with no OMEMO device fails with reason encrypt and nothing goes out in the clear} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        c omemo set_enabled -jid $::test::omemoclient::ROMEO -value 1
        c conn clear
        c message send -chat $::test::omemoclient::ROMEO -body "wherefore art thou"
        ::test::omemoclient::settleClient
        c message send -chat $::test::omemoclient::ROMEO -body "deny thy father"
        ::test::omemoclient::settleClient
        list [llength [::test::omemoclient::toRomeo]] \
            [lmap row [c message messagestore rows $::test::omemoclient::ROMEO] {
                list [dict get $row server_status] [dict get $row fail_reason] [dict get $row encryption]
            }]
    } -result {0 {{failed encrypt omemo} {failed encrypt omemo}}}
# ---- what a debug log keeps of an OMEMO file message ---------------------------
#
# The README's XEP-0454 row: no log at any level holds an aesgcm:// URL's key,
# nor a decrypted OMEMO body. Here the whole way, end to end: the account on
# the real conn (connection.tcl, over the recording session of
# mock_session.tcl, so its verbose stanza in/out dumps run), the debug level
# at verbose into the --debug-file a host names, a debug tap open on the
# stream, and the transfer object on the host backend, which a test answers
# as a host would. Romeo sends an aesgcm:// file and a text, we send a file
# and a text back, and we download his file, which lands and decrypts; his
# client also sends a file in the clear, and the host logs a line naming
# his. Then the file, what `log read` hands the host and every tapped
# stanza are searched for the three keys and the two texts.

# The account's conn, as `omemo_fake_server answer` drives a client.
snit::type omemo_session_probe {
    variable n 0
    method written {} { return [mocksession::sent [mocksession::last]] }
    method feed {stanza} {
        mocksession::event [mocksession::last] [list type stanza h [incr n] node $stanza]
    }
    method clear {} { mocksession::clear [mocksession::last] }
}

set ::test::omemoclient::wire [tacky_env -capture-emit 1 -taco-args {-transfer host} \
    -extra-setup {
        package require tacky::mocksession
        mocksession::install
        tacky account add -acc $::test::omemoclient::JBARE -password pass
        interp alias {} c {} [tacky client $::test::omemoclient::JBARE]
        omemo_fake_server create srv
        omemo_session_probe create probe
        set ::R [tacky::omemo::new $::test::omemoclient::ROMEO \
                     $::test::omemoclient::RDEV 10 [clock seconds]]
        tacky::omemo::pending_clear $::R
        set ::_wireLog [file join [temporaryDirectory] omemo-wire.log]
        file delete -force $::_wireLog $::_wireLog.1
        set ::_wireLevel [jlog cget -defaultlevel]
        jlog configureDebug -debug-level verbose -debug-file $::_wireLog
    } -extra-cleanup {
        jlog configure -defaultlevel $::_wireLevel
        jlog set_file -path ""
        file delete -force $::_wireLog $::_wireLog.1
        catch {tacky::omemo::close $::R}
        catch {probe destroy}
        catch {srv destroy}
        catch {c disconnect}
        interp alias {} c {}
        mocksession::uninstall
        unset -nocomplain ::R ::_wireLog ::_wireLevel
    }]

# Connect, and let juliet's own lists and bundles go out and be answered.
proc ::test::omemoclient::wireUp {} {
    variable JFULL
    c connect
    set h [mocksession::last]
    mocksession::event $h {type state state connected}
    mocksession::event $h [list type ready jid $JFULL resumed 0 inline {}]
    wireSettle
}

proc ::test::omemoclient::wireSettle {} {
    variable JBARE
    for {set i 0} {$i < 12} {incr i} {
        update
        if {[srv answer probe $JBARE] == 0} {
            update
            if {[srv answer probe $JBARE] == 0} return
        }
    }
}

test omemo-client-file-message-leaves-no-key-or-text-in-any-log \
    {an OMEMO aesgcm:// file and text received, sent and downloaded at verbose level leave neither key nor text in the debug file, log read or the debug tap} \
    {*}$::test::omemoclient::wire -body {
        set ROMEO $::test::omemoclient::ROMEO
        set png [string repeat "\x89PNG-bytes" 40]
        set enc [::tacky::omemo::media_encrypt $png]
        set inUrl [aesgcm_url https://capulet.lit/up/in.png [dict get $enc iv] [dict get $enc key]]
        set outUrl [aesgcm_url https://capulet.lit/up/out.png [string repeat \x0a 12] [string repeat \x1b 32]]
        set clearUrl [aesgcm_url https://capulet.lit/up/clear.png [string repeat \x0c 12] [string repeat \x2d 32]]
        set keys [lmap u [list $inUrl $outUrl $clearUrl] {lindex [split $u #] 1}]
        set texts {{a thousand times good night} {parting is such sweet sorrow}}
        tacky debugtap on -acc $::test::omemoclient::JBARE

        ::test::omemoclient::wireUp
        ::test::omemoclient::romeoOffers legacy
        ::test::omemoclient::romeoLearnsJuliet legacy
        # Romeo's file and text, encrypted to us.
        probe feed [::test::omemoclient::romeoSends $inUrl]
        probe feed [::test::omemoclient::romeoSends [lindex $texts 0]]
        # And one his client sent in the clear, which the stream dumps.
        probe feed [j message -from $ROMEO/garden -to $::test::omemoclient::JFULL -type chat -id clear1 {
            j body -body $clearUrl
            j x -ns jabber:x:oob { j url -body $clearUrl }
        }]
        ::test::omemoclient::wireSettle
        # The host's own line about the file, written into the same log.
        tacky log write -level debug -text "opening $inUrl"
        # Ours to him, under OMEMO.
        c omemo set_enabled -jid $ROMEO -value 1
        catch {c omemo encrypt $ROMEO warm-up}
        ::test::omemoclient::wireSettle
        c message send -chat $ROMEO -body [lindex $texts 1]
        c message send_file -chat $ROMEO -url $outUrl -name out.png -size 10 -mime image/png
        ::test::omemoclient::wireSettle
        # His file fetched, the host backend's GET answered with the ciphertext.
        c file download -url $inUrl
        set t [lindex [lmap e $::_emitted {
            if {[lrange $e 0 1] ne {file <Transfer>}} continue
            lrange $e 2 end
        }] end]
        set fh [open [dict get $t -path] wb]; puts -nonewline $fh [dict get $enc ct]; close $fh
        tacky file transfer_done -id [dict get $t -id] -status 200 -error ""
        update

        set fh [open $::_wireLog r]; set text [read $fh]; close $fh
        set logs [list $text [dict get [jlog read] text]]
        set tapped [lmap e $::_emitted {
            if {[lrange $e 0 1] ne {debugtap <Stanza>}} continue
            ::tacky::xml::write [dict get [lrange $e 2 end] -stanza]
        }]
        set leaks {}
        foreach secret [list {*}$keys {*}$texts] {
            foreach {where hay} [list file [lindex $logs 0] read [lindex $logs 1] tap $tapped] {
                if {[string first $secret $hay] >= 0} { lappend leaks "$where: $secret" }
            }
        }
        # The run did what it says: both texts and the file are stored, our
        # two messages and his went over the wire and through the dumps and
        # the tap, and the download landed whole.
        set stored [::test::omemoclient::storedBodies $ROMEO]
        list $leaks \
            [expr {[lsort $stored] eq [lsort [list $inUrl $outUrl $clearUrl {*}$texts]]}] \
            [expr {[c file read -url $inUrl] eq $png}] \
            [expr {[regexp -all {stanza in\n<message } $text] >= 2}] \
            [expr {[regexp -all {stanza out\n<message } $text] >= 2}] \
            [expr {[llength $tapped] > 10}]
    } -result {{} 1 1 1 1 1}
