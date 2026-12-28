# tacky_omemo under a real tacky_client.
#
# test_omemo.tcl drives the module through `omemo_test_client`, a stand-in that
# provides the surface tacky_omemo uses -- store, account_id, bus, iq, pubsub,
# caps, emit, write, message, setting, cget -jid -- with the real `iq`,
# `tacky_client_bus`, `tacky_store` and `tacky_setting` underneath. That was
# written when `tacky_client` could not be constructed under Tcl 9 at all,
# because its constructor wanted the sqlite3 package; Phase 3 removed that on
# 2026-09-17 and the stand-in stayed, so nothing has ever checked that the
# module works where it actually runs.
#
# What the stand-in cannot tell us, and this file does:
#
#   * that `tacky_client` installs `tacky_omemo` at all, and gives it a store and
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
# protocols: omemo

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
    # romeo's other devices, and ours: dev -> omemo_test_peer
    variable RH
    array set RH {}
}

# `omemo_fake_server answer` asks a client for what it wrote and feeds it
# replies. The stand-in offered those two directly; a real client keeps them on
# its connection, so this is the adapter between the two -- and the only thing
# the real-client path needs that the stand-in path did not.
tacky::type omemo_client_probe {
    option -client -default ""
    method written {} { return [$options(-client) conn get_written] }
    method feed {stanza} { $options(-client) conn feed $stanza }
    method clear {} { $options(-client) conn clear }
}

# Bring the account up the way a connection does: bind, then ready. tacky_client
# takes its JID from the connection at both, and tacky_omemo generates its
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

# Romeo, an omemo_test_peer: another client's device on the same ratchet.
proc ::test::omemoclient::romeoOffers {{p legacy}} {
    variable ROMEO; variable RDEV
    srv put $ROMEO [::xmpp::client::omemo::devicesNode $p] current \
        [::xmpp::client::omemo::deviceListToNode $p [list $RDEV]]
    srv put $ROMEO [::xmpp::client::omemo::bundlesNode $p $RDEV] \
        [expr {$p eq "v2" ? $RDEV : "current"}] \
        [::xmpp::client::omemo::bundleToNode [$::R bundle $p]]
}

# Romeo learns juliet's keys from what she published -- so this also checks the
# bundle she published is one another client can consume.
proc ::test::omemoclient::romeoLearnsJuliet {{p legacy}} {
    variable JBARE; variable ROMEO; variable RDEV
    set dev [c omemo device_id]
    $::R set_device_list $JBARE $p [list $dev]
    $::R set_device_list $ROMEO $p [list $RDEV]
    set bundle [srv item $JBARE [::xmpp::client::omemo::bundlesNode $p $dev] \
                    [expr {$p eq "v2" ? $dev : "current"}]]
    if {$bundle eq ""} { error "juliet published no $p bundle" }
    $::R set_bundle $JBARE $dev [::xmpp::client::omemo::bundleFromNode $bundle $p]
}

# A live <message/> from romeo, as his client sends it. `outer` are nodes put
# beside the ciphertext -- what a server on the path could add -- and `inner`
# nodes put inside the :2 envelope beside the body (the legacy profile has no
# envelope; they are ignored there).
proc ::test::omemoclient::romeoSends {text {p legacy} {outer {}} {inner {}} {affixes default}} {
    variable JFULL; variable JBARE; variable ROMEO
    if {$p eq "v2"} {
        set pt [::tacky::core::xml::write [j envelope -ns urn:xmpp:sce:1 {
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
    set r [$::R encrypt $p [list $JBARE] [encoding convertto utf-8 $pt]]
    if {[dict get $r status] ne "ok"} { error "romeo cannot encrypt: $r" }
    set enc [::xmpp::client::omemo::encToNode [dict get $r enc]]
    return [j message -from $ROMEO/garden -to $JFULL -type chat \
                -id m[incr ::test::omemoclient::seq] {
        j #as-is $enc
        j encryption -ns urn:xmpp:eme:0 \
            -namespace [::xmpp::client::omemo::ns $p] -name OMEMO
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
    -backend-client {-host capulet.lit -port 5222
                  -username juliet -password pass -resource balcony} \
    -extra-setup {
        omemo_fake_server create srv
        omemo_client_probe create probe -client c
        set ::R [omemo_peer $::test::omemoclient::ROMEO $::test::omemoclient::RDEV]
    } -extra-cleanup {
        catch {$::R destroy}
        unset -nocomplain ::R
        foreach k [array names ::test::omemoclient::RH] {
            catch {$::test::omemoclient::RH($k) destroy}
        }
        array unset ::test::omemoclient::RH *
        catch {probe destroy}
        catch {srv destroy}
    }]

# Romeo's lists, naming his device, read by juliet: what does something to
# the chat is not taken before they are (Unwrap, unlistedWaits).
proc ::test::omemoclient::romeoListed {} {
    foreach p $::xmpp::client::omemo::PROFILES {
        srv put $::test::omemoclient::ROMEO [::xmpp::client::omemo::devicesNode $p] current \
            [::xmpp::client::omemo::deviceListToNode $p 4242]
        c omemo FetchDevicelist $::test::omemoclient::ROMEO $p [list apply {args {}}]
    }
    settleClient
}

test omemo-client-installs-the-module {tacky_client gives tacky_omemo a working store} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        # A device id means the module generated an identity and committed it
        # through the client's own store, under the client's own account id.
        set dev [c omemo device_id]
        list [expr {$dev ne "" && $dev > 0}] \
             [expr {[string length [c omemo own_fingerprint]] > 0}] \
             [c omemo account_jid]
    } -result "1 1 $::test::omemoclient::JBARE"

test omemo-client-publishes-both-devicelists {a fresh account announces itself on both stacks} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        set dev [c omemo device_id]
        set out {}
        foreach p {legacy v2} {
            set node [srv item $::test::omemoclient::JBARE \
                          [::xmpp::client::omemo::devicesNode $p] current]
            lappend out [expr {$node ne ""
                && $dev in [::xmpp::client::omemo::deviceListFromNode $node]}]
        }
        set out
    } -result {1 1}

test omemo-client-new-device-asks-for-its-lists-first {a new device reads our own OMEMO lists ahead of the archive, whose first page would hold their answers up; a device made before does not} \
    {*}$::test::omemoclient::common -body {
        set first {}
        foreach i {1 2} {
            c conn clear
            c conn configure -bound-jid $::test::omemoclient::JFULL
            c conn fire_ready 0
            set iqs {}
            foreach s [c conn get_written] {
                if {[dict get $s tag] ne "iq"} continue
                set node [xsearch $s pubsub items -get @node]
                lappend iqs [expr {[llength [xsearch $s query -ns urn:xmpp:mam:2]] ? "archive" : $node}]
            }
            set lists [lsearch -all -glob $iqs *device*]
            lappend first [llength $lists] [expr {[lindex $lists end] < [lsearch $iqs archive]}]
            ::test::omemoclient::settleClient
            c conn fire_disconnect lost
        }
        set first
    } -result {2 1 2 0}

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
        # stanza, not a status dict: a refusal is an error with a TACKY_OMEMO_*
        # code, so getting a node at all is half the assertion.
        set node [c omemo encrypt $::test::omemoclient::ROMEO "good night"]
        # Romeo, holding only his own keys, gets the plaintext back out.
        ::test::omemoclient::romeoLearnsJuliet legacy
        set d [$::R decrypt $::test::omemoclient::JBARE \
                   [::xmpp::client::omemo::encFromNode $node]]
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
        set d [$::R decrypt $::test::omemoclient::JBARE \
                   [::xmpp::client::omemo::encFromNode [dict get $kt enc]]]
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
                  [dict get [::xmpp::client::omemo::encFromNode [dict get $kt enc]] iv] $ct]]
    } -result {encrypted 16 12 ok 1 1 {} {the picture}}

test omemo-client-open-key-transport {a peer's JET key transport opens to its key, iv and sealing device} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers legacy
        ::test::omemoclient::romeoLearnsJuliet legacy
        set kt [$::R key_transport_encrypt legacy \
                    [list $::test::omemoclient::JBARE] 16]
        set node [::xmpp::client::omemo::encToNode [dict get $kt enc]]
        set opened [c omemo openKeyTransport $node $::test::omemoclient::ROMEO]
        set again [c omemo openKeyTransport $node $::test::omemoclient::ROMEO]
        # A message with a body is not a key transport, whatever it opens to.
        set msg [$::R encrypt legacy [list $::test::omemoclient::JBARE] \
                     [encoding convertto utf-8 hi]]
        set body [c omemo openKeyTransport [::xmpp::client::omemo::encToNode [dict get $msg enc]] \
                      $::test::omemoclient::ROMEO]
        list [dict get $opened status] \
             [expr {[dict get $opened key] eq [dict get $kt key]}] \
             [expr {[dict get $opened iv] eq [dict get $kt iv]}] \
             [dict get $opened device] \
             [expr {[dict get $opened fingerprint] eq [$::R fingerprint]}] \
             [expr {[dict get $opened trust] ne ""}] \
             [dict get $again status] [dict get $body status]
    } -result [list ok 1 1 $::test::omemoclient::RDEV 1 1 duplicate refused]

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


# A peer on OMEMO 0.3 alone, and no other device of ours: one 0.3 element,
# this device riding in it (no element for ourselves alone), with the 0.3
# marker (the user, 2026-10-01: the fallback body and its marker go with
# every OMEMO message).
test omemo-client-eme-for-a-peer-on-omemo-0.3-alone {a message to a peer on OMEMO 0.3 alone, with no other device of ours, carries one 0.3 element, ours in it, and the 0.3 marker} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::sentHint legacy
    } -result {eu.siacs.conversations.axolotl eu.siacs.conversations.axolotl}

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
    } -result {{[OpenPGP for XMPP] This message is encrypted in a way this client cannot read.} unreadable:urn:xmpp:openpgp:0}

test omemo-client-unknown-method-is-named-by-its-hint {an unknown method is named by the hint's name, or else its namespace} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::unreadableRow [list \
            [j encryption -ns urn:xmpp:eme:0 -namespace urn:example:crypto:0 -name Example] \
            [j body -body "encrypted, sorry"]]
    } -result {{[Example] This message is encrypted in a way this client cannot read.} unreadable:urn:example:crypto:0}

test omemo-client-hint-name-is-cleaned-and-cut {a hint's name loses its bidi and other invisible format characters and its controls, is shown once, and a long one (or a long namespace standing in for it) is cut at EME_NAME_MAX characters (interop#29 B7-6)} \
    {*}$::test::omemoclient::common -body {
        set bidi [::test::omemoclient::unreadableRow [list \
            [j encryption -ns urn:xmpp:eme:0 -namespace urn:example:crypto:0 \
                -name "Ex\u202eelpma\u202c\u2066x\u2069\u202d\x07am"] \
            [j body -body "encrypted, sorry"]]]
        set long [::test::omemoclient::unreadableRow [list \
            [j encryption -ns urn:xmpp:eme:0 -namespace urn:example:[string repeat n 5000]] \
            [j body -body "encrypted, sorry"]]]
        set onlyBidi [::test::omemoclient::unreadableRow [list \
            [j encryption -ns urn:xmpp:eme:0 -namespace urn:example:crypto:1 -name "\u202e\u2066"] \
            [j body -body "encrypted, sorry"]]]
        set body [lindex $long 0]
        list [lindex $bidi 0] [string length $body] \
            [expr {[string range $body 0 15] eq {[urn:example:nnn} && [string range $body 64 65] eq "\u2026\]"}] \
            [lindex $onlyBidi 0]
    } -result [list {[Exelpmax am] This message is encrypted in a way this client cannot read.} \
        [expr {64 + 2 + [string length { This message is encrypted in a way this client cannot read.}]}] 1 \
        {[urn:example:crypto:1] This message is encrypted in a way this client cannot read.}]

test omemo-client-legacy-pgp-without-a-hint-is-a-notice {a XEP-0027 payload is recognised without a hint} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::unreadableRow [list \
            [j x -ns jabber:x:encrypted -body hQEMA] \
            [j body -body "This message is encrypted."]]
    } -result {{[Legacy OpenPGP] This message is encrypted in a way this client cannot read.} unreadable:jabber:x:encrypted}

test omemo-client-omemo-hint-without-ciphertext-is-a-notice {an OMEMO hint whose <encrypted/> is missing is no cleartext message either} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::unreadableRow [list \
            [j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:omemo:2 -name OMEMO] \
            [j body -body "I sent you an OMEMO encrypted message but your client doesn't support OMEMO."]]
    } -result {{[OMEMO 2] This message is encrypted in a way this client cannot read.} unreadable:urn:xmpp:omemo:2}

# OTR is one more method this client cannot read (it was removed on
# 2026-10-01): with its hint, and without one by the "?OTR:" a data message
# starts with or the "?OTR," of a fragment.
test omemo-client-otr-message-is-a-notice {an OTR message with its hint is stored as a notice naming OTR} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::unreadableRow [list \
            [j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:otr:0] \
            [j body -body "?OTR:AAMDAAAAAAEAAAAB"]]
    } -result {{[OTR] This message is encrypted in a way this client cannot read.} unreadable:urn:xmpp:otr:0}

test omemo-client-otr-data-without-a-hint-is-a-notice {an OTR data message or fragment is recognised by its body without a hint} \
    {*}$::test::omemoclient::common -body {
        list {*}[::test::omemoclient::unreadableRow [list [j body -body "?OTR:AAMDAAAAAAEAAAAB"]]] \
            {*}[::test::omemoclient::unreadableRow [list [j body -body "?OTR,1,3,?OTR:AAMD,"]]]
    } -result {{[OTR] This message is encrypted in a way this client cannot read.} unreadable:urn:xmpp:otr:0 {[OTR] This message is encrypted in a way this client cannot read.} unreadable:urn:xmpp:otr:0}

# decryptForwarded takes a message with no part of an encryption (no
# <encrypted/>, hint, payload or OTR body) as its own plaintext without
# searching it: hasSealParts is 1 wherever FindEncrypted or
# ForeignEncryption would find something (and on a hint with nothing to
# read, which the searches then answer as before), 0 on plain messages.
test omemo-client-seal-parts-cover-the-searches {hasSealParts is 1 wherever FindEncrypted or ForeignEncryption has an answer, 0 on a plain message} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        set shapes [list \
            [list [j body -body hello]] \
            [list [j body -body hi] [j x -ns jabber:x:oob { j url -body http://x }]] \
            [list [j body -body hi] [j x -ns http://jabber.org/protocol/muc#user]] \
            [list [j reactions -ns urn:xmpp:reactions:0 -id m1 { j reaction -body x }]] \
            [list [j received -ns urn:xmpp:receipts -id m1]] \
            [list [j body -body "?OTR?v3?"]] \
            [list [j body -body "?OTR:AAMD"]] \
            [list [j body -body "?OTR,1,3,?OTR:AAMD,"]] \
            [list [j openpgp -ns urn:xmpp:openpgp:0 -body aGVsbG8=]] \
            [list [j x -ns jabber:x:encrypted -body hQEMA] [j body -body e]] \
            [list [j encrypted -ns urn:xmpp:omemo:1]] \
            [list [j encrypted -ns urn:xmpp:omemo:2 { j header -sid 1 }]] \
            [list [j encrypted -ns eu.siacs.conversations.axolotl { j header -sid 1 }]] \
            [list [j encryption -ns urn:xmpp:eme:0 -namespace urn:example:x] [j body -body b]] \
            [list [j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:omemo:2]] \
            [list [j openpgp -ns urn:example:other]]]
        lmap kids $shapes {
            set m [j message -from $::test::omemoclient::ROMEO/garden -type chat {
                foreach n $kids { j #as-is $n }
            }]
            set found [expr {[c omemo FindEncrypted $m] ne "" || [c omemo ForeignEncryption $m] ne ""}]
            set seal [::xmpp::client::omemo::hasSealParts $m]
            if {$found && !$seal} { string cat missed } else { string cat $found $seal }
        }
    } -result {00 00 00 00 00 00 11 11 11 11 11 11 11 11 01 00}

# XEP-0280 carbons through the real client: the unwrap in client.tcl, then
# OMEMO on the inner message. No test sent one through before 2026-09-30.
# A received carbon is romeo's message to another of our resources; a sent
# carbon is one our other device (J2, a bare tacky::omemo account under our own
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
    ::tacky::core::xml::write [j envelope -ns urn:xmpp:sce:1 {
        j content { j body -ns jabber:client -body $text }
        j rpad -body xyz
        j time -stamp [clock format [clock seconds] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
        j to -jid $to
        j from -jid $from
    }]
}

foreach ::p $::xmpp::client::omemo::PROFILES {
    test omemo-client-received-carbon-$::p "a received carbon of romeo's message to our other resource is decrypted ($::p)" \
        {*}$::test::omemoclient::common -body {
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
        {*}$::test::omemoclient::common -body {
            ::test::omemoclient::up
            ::test::omemoclient::romeoOffers $::p
            set me [c omemo device_id]
            # The phone is on our list, as a device of ours is: a key
            # exchange from a device no list names is not read.
            srv put $::test::omemoclient::JBARE [::xmpp::client::omemo::devicesNode $::p] current \
                [::xmpp::client::omemo::deviceListToNode $::p [list $me 777]]
            c omemo FetchDevicelist $::test::omemoclient::JBARE $::p [list apply {args {}}]
            ::test::omemoclient::settleClient
            set J2 [omemo_peer $::test::omemoclient::JBARE 777]
            $J2 set_device_list $::test::omemoclient::JBARE $::p [list 777 $me]
            $J2 set_device_list $::test::omemoclient::ROMEO $::p [list $::test::omemoclient::RDEV]
            set bundle [srv item $::test::omemoclient::JBARE [::xmpp::client::omemo::bundlesNode $::p $me] \
                            [expr {$::p eq "v2" ? $me : "current"}]]
            $J2 set_bundle $::test::omemoclient::JBARE $me [::xmpp::client::omemo::bundleFromNode $bundle $::p]
            $J2 set_bundle $::test::omemoclient::ROMEO $::test::omemoclient::RDEV \
                [$::R bundle $::p]
            set text "sent from the phone"
            set pt [expr {$::p eq "v2" ? [::test::omemoclient::envelope $text \
                $::test::omemoclient::JBARE $::test::omemoclient::ROMEO] : $text}]
            set r [$J2 encrypt $::p [list $::test::omemoclient::ROMEO] [encoding convertto utf-8 $pt]]
            $J2 destroy
            set inner [j message -from $::test::omemoclient::JBARE/phone -to $::test::omemoclient::ROMEO \
                -type chat -id phone1 {
                    j #as-is [::xmpp::client::omemo::encToNode [dict get $r enc]]
                    j body -body "I sent you an OMEMO encrypted message but your client doesn't support OMEMO."
                }]
            c conn feed [::test::omemoclient::carbon sent $inner]
            ::test::omemoclient::settleClient
            set row [lindex [c message messagestore rows $::test::omemoclient::ROMEO] end]
            # The phone's resource is its device's, as last seen.
            set own [lsearch -inline -index 1 [lmap t [c omemo trust_list -jid $::test::omemoclient::JBARE] {
                list x [dict get $t device] [dict getdef $t resource ""] [expr {[dict getdef $t resource_seen 0] > 0}]
            }] 777]
            list [dict get $r status] [::test::omemoclient::storedBodies $::test::omemoclient::ROMEO] \
                [dict get $row encryption] [expr {[dict get $row own_id] ne "" || [jid bare [dict get $row from_jid]] eq $::test::omemoclient::JBARE}] \
                [lrange $own 2 end]
        } -result {ok {{sent from the phone}} omemo 1 {phone 1}}
}
unset ::p

test omemo-client-device_list-event-reaches-the-module \
    {a PEP device_list notification is routed by the real pubsub module} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        # A contact's: a stranger's list is not taken (the audit of
        # 2026-10-27, M1; test_omemo_strangers.tcl).
        c roster StoreItem [j item -jid $::test::omemoclient::ROMEO -subscription both]
        set node [::xmpp::client::omemo::devicesNode legacy]
        c conn feed [j message -from $::test::omemoclient::ROMEO \
                           -to $::test::omemoclient::JFULL -type headline {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node $node {
                    j item -id current {
                        j #as-is [::xmpp::client::omemo::deviceListToNode legacy \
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

# The same without tacky's notices (an OMEMO 0.3 session started is one).
proc ::test::omemoclient::said {chat} {
    lmap m [latest $chat] {
        if {[dict getdef $m content type ""] eq "omemo_session"} continue
        set m
    }
}

# The stored rows of romeo's chat that are no notice, oldest first.
proc ::test::omemoclient::romeoRows {} {
    lmap r [c message messagestore rows $::test::omemoclient::ROMEO] {
        if {[dict get $r notice] ne ""} continue
        set r
    }
}

# A device's trust does not decide what is read; the row says whether its
# sender is trusted now (Message.untrusted_sender), read when it is served.
test omemo-client-untrusted-sender-is-stored-and-flagged {a message from a device the user marked untrusted is stored, its row flagged untrusted_sender with the device's sender_fp until the user trusts the device} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers legacy
        catch {c omemo encrypt $::test::omemoclient::ROMEO warm-up}
        ::test::omemoclient::settleClient
        ::test::omemoclient::romeoLearnsJuliet legacy
        c omemo trust -jid $::test::omemoclient::ROMEO -device $::test::omemoclient::RDEV -state untrusted
        c conn feed [::test::omemoclient::romeoSends "from a refused device"]
        ::test::omemoclient::settleClient
        set m [lindex [::test::omemoclient::said $::test::omemoclient::ROMEO] 0]
        set before [list [dict get $m content body] [dict getdef $m untrusted_sender 0] \
            [expr {[dict get $m sender_fp] eq [$::R fingerprint]}]]
        c omemo trust -jid $::test::omemoclient::ROMEO -device $::test::omemoclient::RDEV -state trusted
        set m [lindex [::test::omemoclient::said $::test::omemoclient::ROMEO] 0]
        list $before [dict exists $m untrusted_sender]
    } -result {{{from a refused device} 1 1} 0}

test omemo-client-undecided-sender-is-flagged-without-blind-trust {an undecided device's message is flagged while blind trust is off, and not once it is on} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers legacy
        ::test::omemoclient::romeoLearnsJuliet legacy
        c omemo set_blind_trust -value 0
        c conn feed [::test::omemoclient::romeoSends "who is this"]
        ::test::omemoclient::settleClient
        set m [lindex [::test::omemoclient::said $::test::omemoclient::ROMEO] 0]
        set strict [list [dict get $m content body] [dict getdef $m untrusted_sender 0]]
        c omemo set_blind_trust -value 1
        set m [lindex [::test::omemoclient::said $::test::omemoclient::ROMEO] 0]
        list $strict [dict getdef $m untrusted_sender 0]
    } -result {{{who is this} 1} 0}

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

test omemo-client-legacy-outer-replace-corrects {beside a legacy ciphertext the outer <replace/> still corrects: the profile has no other place for it} \
    {*}$::test::omemoclient::common -body {
        set first [::test::omemoclient::romeoUpAndSends legacy "helo"]
        c conn feed [::test::omemoclient::romeoSends "hello world" legacy [list \
            [j replace -ns urn:xmpp:message-correct:0 -id [xsearch $first -get @id]]]]
        ::test::omemoclient::settleClient
        set rows [::test::omemoclient::said $::test::omemoclient::ROMEO]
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
        set m [lindex [::test::omemoclient::said $::test::omemoclient::ROMEO] 0]
        list [dict get $m content type] [dict get $m content body] [dict get $m encryption]
    } -result {text look omemo}

test omemo-client-own-pointers-beside-legacy {BuildMessageStanza puts our <replace/> and <reply/> beside a legacy ciphertext, where its readers look} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers legacy
        catch {c omemo encrypt_message $::test::omemoclient::ROMEO warm-up}
        ::test::omemoclient::settleClient
        set s [c message BuildMessageStanza wire $::test::omemoclient::ROMEO "fixed" o1 chat \
            $::test::omemoclient::ROMEO omemo r1 $::test::omemoclient::ROMEO 0 m1]
        ::test::omemoclient::romeoLearnsJuliet legacy
        set d [$::R decrypt $::test::omemoclient::JBARE \
                   [::xmpp::client::omemo::encFromNode [lindex [xsearch $s encrypted] 0]]]
        list [dict get $d status] [encoding convertfrom utf-8 [dict get $d plaintext]] \
            [xsearch $s replace -get @id] [xsearch $s reply -get @id] \
            [expr {[lmap b [xsearch $s body] {dict get $b body}] eq [list $::xmpp::client::omemo::FALLBACK_BODY]}]
    } -result {ok fixed m1 r1 1}

# The double envelope (the user's ruling of 2026-10-01, reversing 929d098's
# "one send, one stanza, one envelope"): one
# stanza, and in it an OMEMO 2 element for every device on the :2 lists and,
# when some device is on a legacy list alone, a 0.3 element for those
# devices, legacy first. A device on both lists -- romeo's RDEV here, and
# ours -- gets only the :2 one. Still one stanza: nothing sends the other
# profile's element in a second one, which was the doubled message a Dino
# contact saw on 2026-09-28 (that one's second copy was the fallback body,
# which no longer goes out).
proc ::test::omemoclient::romeoDevice {dev} {
    variable ROMEO; variable RH
    set RH($dev) [omemo_peer $ROMEO $dev]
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
        srv put $ROMEO [::xmpp::client::omemo::devicesNode $p] current \
            [::xmpp::client::omemo::deviceListToNode $p $devs]
        foreach dev $devs {
            srv put $ROMEO [::xmpp::client::omemo::bundlesNode $p $dev] \
                [expr {$p eq "v2" ? $dev : "current"}] \
                [::xmpp::client::omemo::bundleToNode [[handleOf $dev] bundle $p]]
        }
    }
}
# Device handle $h (of $owner) learns juliet's device under $p.
proc ::test::omemoclient::learnJuliet {h p} {
    variable JBARE
    set dev [c omemo device_id]
    $h set_device_list $JBARE $p [list $dev]
    set bundle [srv item $JBARE [::xmpp::client::omemo::bundlesNode $p $dev] \
                    [expr {$p eq "v2" ? $dev : "current"}]]
    $h set_bundle $JBARE $dev [::xmpp::client::omemo::bundleFromNode $bundle $p]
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
        list [::xmpp::client::omemo::profileOf $e] \
            [lsort -integer [lmap k [dict get [::xmpp::client::omemo::encFromNode $e] keys] {dict get $k device}]]
    }
}
# What device handle $h reads of stanza $s, under its element of profile $p.
proc ::test::omemoclient::readsAs {h s p} {
    variable JBARE
    foreach e [xsearch $s encrypted] {
        if {[::xmpp::client::omemo::profileOf $e] ne $p} continue
        set d [$h decrypt $JBARE [::xmpp::client::omemo::encFromNode $e]]
        if {[dict get $d status] ne "ok"} { return [dict get $d status] }
        set text [encoding convertfrom utf-8 [dict get $d plaintext]]
        if {$p eq "v2"} { return [xsearch [::tacky::core::xml::parse $text] content body -get body] }
        return $text
    }
    return "no $p element"
}

# ---- reading a double envelope ------------------------------------------------
#
# FindEncrypted picks the element keyed for this device, :2 first (omemo-rx);
# DoDecrypt still refuses a 0.3 element from a peer's device proven to speak
# :2. A double envelope is read by each device through its own element, ours
# included, and never trips that rule.

# The double envelope peer $h of $owner writes to $to, as a dual-stack
# client builds it: the stanza, legacy element first, then the :2 one.
proc ::test::omemoclient::dualFrom {h owner to text from toFull} {
    set l [$h encrypt legacy [list $to] [encoding convertto utf-8 $text]]
    set v [$h encrypt v2 [list $to] [encoding convertto utf-8 [envelope $text $owner $to]]]
    return [j message -from $from -to $toFull -type chat -id d[incr ::test::omemoclient::seq] {
        foreach r [list $l $v] { j #as-is [::xmpp::client::omemo::encToNode [dict get $r enc]] }
        j store -ns urn:xmpp:hints
        j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:omemo:2
        j stanza-id -ns urn:xmpp:sid:0 -id sid-d$::test::omemoclient::seq -by $::test::omemoclient::JBARE
    }]
}


test omemo-client-reads-a-peers-0.3-element-when-it-lists-us-there-alone \
    {a peer that lists this device on our legacy list alone keys it in the 0.3 element of its double envelope, which is read} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers legacy
        ::test::omemoclient::romeoLearnsJuliet legacy
        $::R set_device_list $::test::omemoclient::ROMEO v2 [list $::test::omemoclient::RDEV]
        $::R set_device_list $::test::omemoclient::JBARE v2 {}
        set s [::test::omemoclient::dualFrom $::R $::test::omemoclient::ROMEO $::test::omemoclient::JBARE \
            "legacy for you" $::test::omemoclient::ROMEO/garden $::test::omemoclient::JFULL]
        c conn feed $s
        ::test::omemoclient::settleClient
        list [lmap e [::test::omemoclient::shape $s] {lindex $e 0}] \
            [::test::omemoclient::storedBodies $::test::omemoclient::ROMEO]
    } -result {{legacy v2} {{legacy for you}}}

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

# ---- the double envelope through message.tcl -----------------------------------
#
# What message.tcl makes of the elements encrypt_message returns for a 1:1
# chat whose devices are mixed: one stanza carrying the 0.3 element (for the
# device on the legacy list alone) and then the :2 one (for the device on
# both lists, and ours), the <store/> hint, the fallback body and the :2
# XEP-0380 marker; each device reads its own, and the row keeps the text.

test omemo-client-double-envelope-and-the-v2-marker {a peer with a device on both lists and one on the legacy list alone gets one stanza with the 0.3 element for the one and the :2 element for the other (none for this device), the :2 marker named OMEMO and the fallback body} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoDevice 4343
        ::test::omemoclient::romeoLists [list $::test::omemoclient::RDEV 4343] [list $::test::omemoclient::RDEV]
        set s [::test::omemoclient::sendRomeo "one for all"]
        set me [c omemo device_id]
        ::test::omemoclient::learnJuliet $::R v2
        ::test::omemoclient::learnJuliet $::test::omemoclient::RH(4343) legacy
        list [expr {[::test::omemoclient::shape $s] eq [list [list legacy 4343] \
                    [list v2 $::test::omemoclient::RDEV]]}] \
            [::test::omemoclient::readsAs $::R $s v2] \
            [::test::omemoclient::readsAs $::test::omemoclient::RH(4343) $s legacy] \
            [lmap e [xsearch $s encryption] {list [xsearch $e -get @namespace] [xsearch $e -get @name]}] \
            [expr {[lmap b [xsearch $s body] {dict get $b body}] eq [list $::xmpp::client::omemo::FALLBACK_BODY]}] \
            [llength [xsearch $s store -ns urn:xmpp:hints]] \
            [::test::omemoclient::storedBodies $::test::omemoclient::ROMEO]
    } -result {1 {one for all} {one for all} {{urn:xmpp:omemo:2 {}}} 1 1 {{one for all}}}

# Until 1.2.0 our own device on both lists took the peers' profile outright:
# with the peer on 0.3 alone and the device's legacy bundle failed this
# connection (a timeout, a stale listing) it was skipped as failed, and every
# send to that contact was unreadable on it (the review of 2026-11-07, M8).
test omemo-client-own-device-whose-legacy-bundle-failed-is-written-in-v2 {a send to a peer on the 0.3 list alone still reaches our other device on both lists when its legacy bundle could not be had: it gets the :2 element, which it reads, beside the peer's 0.3 one} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        set me [c omemo device_id]
        set J2 [omemo_peer $::test::omemoclient::JBARE 777]
        foreach q {legacy v2} {
            srv put $::test::omemoclient::JBARE [::xmpp::client::omemo::devicesNode $q] current \
                [::xmpp::client::omemo::deviceListToNode $q [list $me 777]]
            c omemo FetchDevicelist $::test::omemoclient::JBARE $q [list apply {args {}}]
        }
        # Its :2 bundle is there; its legacy one is not (item-not-found).
        srv put $::test::omemoclient::JBARE [::xmpp::client::omemo::bundlesNode v2 777] 777 \
            [::xmpp::client::omemo::bundleToNode [$J2 bundle v2]]
        ::test::omemoclient::settleClient
        ::test::omemoclient::romeoLists [list $::test::omemoclient::RDEV] {}
        set s [::test::omemoclient::sendRomeo "for you and my phone"]
        ::test::omemoclient::learnJuliet $::R legacy
        ::test::omemoclient::learnJuliet $J2 v2
        set out [list [::test::omemoclient::shape $s] \
            [::test::omemoclient::readsAs $::R $s legacy] [::test::omemoclient::readsAs $J2 $s v2]]
        $J2 destroy
        set out
    } -result [list [list [list legacy 4242] [list v2 777]] {for you and my phone} {for you and my phone}]

# A XEP-0449 sticker (stickers send) is content like the body: under :2 its
# <sticker/> and its XEP-0447 share ride inside the envelope, and nothing of
# either stands beside the ciphertext. Its body is the fallback a client
# without stickers draws (the user, 2026-10-25, of Conversations showing our
# stickers as their names): the aesgcm:// url of a copy uploaded encrypted
# for the send, as Conversations sends a picture, with no OOB anywhere.
#
# The file module's plain_copy answers the suite's own image, and its
# upload records its arguments and answers an aesgcm:// url, or fails for
# $fail 1. Sends the sticker to romeo on profile $p; answers the stanza
# written to him, "" for none.
proc ::test::omemoclient::sendSticker {p {fail 0}} {
    variable ROMEO
    variable JBARE
    variable stickerInfo
    up
    romeoOffers $p
    c omemo set_enabled -jid $ROMEO -value 1
    catch {c omemo encrypt_message $ROMEO warm-up}
    settleClient
    catch {c omemo encrypt_message $ROMEO warm-up}
    settleClient
    set pack [::tacky::core::xml::parse [::tacky::core::xml::write [::tacky_stickers::WithItem \
        [j pack -ns urn:xmpp:stickers:0 { j name -ns urn:xmpp:stickers:0 -body Cats }] \
        [j item -ns urn:xmpp:stickers:0 {
            j file -ns urn:xmpp:file:metadata:0 {
                j media-type -body image/webp
                j desc -body 😺
                j size -body 7996
                j dimensions -body 512x512
                j hash -ns urn:xmpp:hashes:2 -algo sha-256 -body rj5LeV2RYILu2rPW+CaAQaTIJy5OQjs2ZmZMQy076xA=
            }
            j sources -ns urn:xmpp:sfs:0 {
                j url-data -ns http://jabber.org/protocol/url-data -target https://ebala.net/sticker.webp
            }
        }]]]]
    set stickerInfo [::tacky_stickers::ParsePack $pack]
    c stickers Keep $stickerInfo
    set img [file join [::tcltest::temporaryDirectory] omemo-sticker-src.webp]
    set f [open $img wb]; puts -nonewline $f "RIFF-not-really-webp"; close $f
    set ::omemo_sticker_img $img
    set ::omemo_sticker_uploads {}
    set ::omemo_sticker_fail $fail
    mock_rename ::tacky_file plain_copy plain_copy.real
    mock_proc ::tacky_file plain_copy {args} {
        if {[dict get $args -url] ne "https://ebala.net/sticker.webp"} { error "file is not on disk" }
        return $::omemo_sticker_img
    }
    mock_rename ::tacky_file upload upload.real
    mock_proc ::tacky_file upload {args} {
        set path [dict get $args -path]
        set f [open $path rb]; set bytes [read $f]; close $f
        lappend ::omemo_sticker_uploads [list [file tail $path] [dict get $args -encrypt] $bytes]
        set ::omemo_sticker_hide [dict get $args -hide]
        if {$::omemo_sticker_fail eq "clear"} {
            after 0 [list {*}[dict get $args -command] https://up.example/clear.webp]
        } elseif {$::omemo_sticker_fail} {
            after 0 [list {*}[dict get $args -onerror] "PUT status=error code=500"]
        } else {
            after 0 [list {*}[dict get $args -command] \
                "aesgcm://up.example/x/sticker.webp#[string repeat ab 12][string repeat cd 32]"]
        }
    }
    try {
        c conn clear
        c stickers send -acc $JBARE -jid $ROMEO -pack_id [dict get $stickerInfo id] \
            -sticker_id rj5LeV2RYILu2rPW+CaAQaTIJy5OQjs2ZmZMQy076xA=
        settleClient
        settleClient
    } finally {
        mock_rename ::tacky_file plain_copy {}
        mock_rename ::tacky_file plain_copy.real plain_copy
        mock_rename ::tacky_file upload {}
        mock_rename ::tacky_file upload.real upload
    }
    set s ""
    foreach w [c conn get_written] {
        if {[dict get $w tag] eq "message" && [xsearch $w -get @to] eq $ROMEO} { set s $w }
    }
    return $s
}
# The :2 envelope's <content/> of $s as romeo reads it.
proc ::test::omemoclient::v2Content {s} {
    variable JBARE
    learnJuliet $::R v2
    foreach e [xsearch $s encrypted] {
        if {[::xmpp::client::omemo::profileOf $e] ne "v2"} continue
        set d [$::R decrypt $JBARE [::xmpp::client::omemo::encFromNode $e]]
        return [lindex [xsearch [::tacky::core::xml::parse \
            [encoding convertfrom utf-8 [dict get $d plaintext]]] content] 0]
    }
    return ""
}
set ::test::omemoclient::AESGCM "aesgcm://up.example/x/sticker.webp#[string repeat ab 12][string repeat cd 32]"

test omemo-client-sticker-rides-inside-the-v2-envelope {a sticker sent to an OMEMO chat has its <sticker/> and <file-sharing/> inside the :2 envelope, its body the aesgcm:// url of a copy uploaded encrypted for it with XEP-0428 fallbacks for the share and the sticker, no OOB inside or beside, nothing of it beside the ciphertext, and its row is a sticker whose body is its name} \
    {*}$::test::omemoclient::common -body {
        set ROMEO $::test::omemoclient::ROMEO
        set s [::test::omemoclient::sendSticker v2]
        set info $::test::omemoclient::stickerInfo
        set content [::test::omemoclient::v2Content $s]
        set row [lindex [::test::omemoclient::latest $ROMEO] 0]
        list [expr {[xsearch $content body -get body] eq $::test::omemoclient::AESGCM}] \
            [xsearch $content sticker -get @pack] \
            [xsearch $content file-sharing file hash -get body] \
            [xsearch $content file-sharing sources url-data -get @target] \
            [lmap f [xsearch $content fallback -ns urn:xmpp:fallback:0] {
                list [xsearch $f -get @for] [llength [xsearch $f body]] [xsearch $f body -get @start]}] \
            [llength [xsearch $content x -ns jabber:x:oob]] [llength [xsearch $s x -ns jabber:x:oob]] \
            [llength [xsearch $s sticker]] [llength [xsearch $s file-sharing]] \
            [llength [xsearch $s fallback]] \
            [expr {[xsearch $content sticker -get @pack] eq [dict get $info id]}] \
            [dict get $row sticker] [dict get $row encryption] [dict get $row content caption] \
            [dict get [lindex [dict get $row content attachments] 0] url] \
            [lmap u $::omemo_sticker_uploads {
                list [lindex $u 0] [lindex $u 1] [expr {[lindex $u 2] eq "RIFF-not-really-webp"}]}] \
            [lmap r [c message messagestore rows $ROMEO] { dict get $r body }]
    } -result [list 1 9DhEdfkrrcjVF+y+GJrRX2q3 \
        rj5LeV2RYILu2rPW+CaAQaTIJy5OQjs2ZmZMQy076xA= https://ebala.net/sticker.webp \
        {{urn:xmpp:sfs:0 1 {}} {urn:xmpp:stickers:0 1 {}}} 0 0 0 0 0 1 1 omemo 😺 \
        https://ebala.net/sticker.webp {{sticker.webp 1 1}} 😺]

test omemo-client-sticker-s-copy-is-no-link-in-the-clear {the picture of a sticker for an OMEMO chat goes up with its name and type hidden, and a link that is not an encrypted file's is not taken for it: the sticker goes with its name for words} \
    {*}$::test::omemoclient::common -body {
        set content [::test::omemoclient::v2Content [::test::omemoclient::sendSticker v2 clear]]
        list $::omemo_sticker_hide [xsearch $content body -get body] \
            [string match *up.example* [::tacky::core::xml::write $content]]
    } -result {1 😺 0}

test omemo-client-uploaded-file-marks-its-aesgcm-body-as-the-shares-fallback {an uploaded file sent under OMEMO 2 has its XEP-0447 share inside the envelope and, beside the aesgcm:// body, one XEP-0428 fallback for urn:xmpp:sfs:0 naming the whole body, nothing of it beside the ciphertext (XEP-0447 §3)} \
    {*}$::test::omemoclient::common -body {
        set ROMEO $::test::omemoclient::ROMEO
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers v2
        c omemo set_enabled -jid $ROMEO -value 1
        catch {c omemo encrypt_message $ROMEO warm-up}
        ::test::omemoclient::settleClient
        catch {c omemo encrypt_message $ROMEO warm-up}
        ::test::omemoclient::settleClient
        c conn clear
        set url "aesgcm://up.example/x/out.png#[string repeat ab 12][string repeat cd 32]"
        c message send_file -chat $ROMEO -url $url -name out.png -size 10 -mime image/png
        ::test::omemoclient::settleClient
        set s ""
        foreach w [c conn get_written] {
            if {[dict get $w tag] eq "message" && [xsearch $w -get @to] eq $ROMEO} { set s $w }
        }
        set content [::test::omemoclient::v2Content $s]
        list [expr {[xsearch $content body -get body] eq $url}] \
            [llength [xsearch $content file-sharing -ns urn:xmpp:sfs:0]] \
            [lmap f [xsearch $content fallback -ns urn:xmpp:fallback:0] {
                list [xsearch $f -get @for] [llength [xsearch $f body]] [xsearch $f body -get @start]}] \
            [llength [xsearch $s fallback]] [llength [xsearch $s file-sharing]]
    } -result {1 1 {{urn:xmpp:sfs:0 1 {}}} 0 0}

# The peer signals of $node (a stanza, or an envelope's <content/>): chat
# state, receipt request and markable, by tag.
proc ::test::omemoclient::signals {node} {
    concat [lmap n [xsearch $node active -ns http://jabber.org/protocol/chatstates] { dict get $n tag }] \
        [lmap n [xsearch $node request -ns urn:xmpp:receipts] { dict get $n tag }] \
        [lmap n [xsearch $node markable -ns urn:xmpp:chat-markers:0] { dict get $n tag }]
}

test omemo-client-peer-signals-ride-inside-the-v2-envelope {a message to a peer on OMEMO 2 has its <active/>, receipt <request/> and <markable/> inside the envelope and none beside the ciphertext, where XEP-0420 section 9 allows only the server's elements (interop#1 S2)} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers v2
        set s [::test::omemoclient::sendRomeo "wherefore"]
        list [::test::omemoclient::shape $s] [::test::omemoclient::signals $s] \
            [::test::omemoclient::signals [::test::omemoclient::v2Content $s]]
    } -result [list [list [list v2 [list $::test::omemoclient::RDEV]]] {} {active request markable}]

test omemo-client-peer-signals-stay-beside-a-legacy-ciphertext {to a peer on OMEMO 0.3 alone, which has no envelope, the <active/>, receipt <request/> and <markable/> stay beside the ciphertext, the one place its readers look (interop#1 S2)} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers legacy
        set s [::test::omemoclient::sendRomeo "wherefore"]
        list [lindex [::test::omemoclient::shape $s] 0 0] [::test::omemoclient::signals $s]
    } -result {legacy {active request markable}}

test omemo-client-sticker-to-a-legacy-device-is-a-picture {a sticker to a device on OMEMO 0.3 alone reaches it as the aesgcm:// url, what Conversations draws as a picture, with nothing beside the ciphertext} \
    {*}$::test::omemoclient::common -body {
        set s [::test::omemoclient::sendSticker legacy]
        ::test::omemoclient::learnJuliet $::R legacy
        list [expr {[::test::omemoclient::readsAs $::R $s legacy] eq $::test::omemoclient::AESGCM}] \
            [llength [xsearch $s x -ns jabber:x:oob]] [llength [xsearch $s sticker]] \
            [llength [xsearch $s file-sharing]] [llength [xsearch $s reference]]
    } -result {1 0 0 0 0}

test omemo-client-sticker-goes-with-its-name-when-the-copy-fails {a sticker whose encrypted copy is not uploaded goes all the same, its name as the body and no fallback marked} \
    {*}$::test::omemoclient::common -body {
        set ROMEO $::test::omemoclient::ROMEO
        set s [::test::omemoclient::sendSticker v2 1]
        set content [::test::omemoclient::v2Content $s]
        set row [lindex [::test::omemoclient::latest $ROMEO] 0]
        list [xsearch $content body -get body] [llength [xsearch $content sticker]] \
            [llength [xsearch $content fallback]] [llength $::omemo_sticker_uploads] \
            [dict get $row server_status] [dict get $row sticker]
    } -result {😺 1 0 1 pending 1}

test omemo-client-our-encrypted-sticker-reads-back-as-a-sticker {our own :2 sticker read back (the way a second device of ours reads it) is a sticker row with the share's https url, its name as body, the aesgcm:// fallback dropped} \
    {*}$::test::omemoclient::common -body {
        set ROMEO $::test::omemoclient::ROMEO
        set s [::test::omemoclient::sendSticker v2]
        set content [::test::omemoclient::v2Content $s]
        # Romeo answers with what he was sent: the same content, his envelope.
        set inner [lmap n [dict get $content children] {
            if {[dict get $n tag] in {body}} continue
            set n
        }]
        c conn feed [::test::omemoclient::romeoSends $::test::omemoclient::AESGCM v2 {} $inner]
        ::test::omemoclient::settleClient
        set in [lmap r [::test::omemoclient::latest $ROMEO] {
            if {[dict get $r is_outgoing]} continue
            set r
        }]
        set row [lindex $in 0]
        list [llength $in] [dict get $row sticker] [dict get $row content caption] \
            [lmap a [dict get $row content attachments] {dict get $a url}] \
            [lsort -unique [lmap r [c message messagestore rows $ROMEO] { dict get $r body }]]
    } -result {1 1 😺 https://ebala.net/sticker.webp 😺}

test omemo-client-too-large-send-fails-the-row {an encrypted message over the server's stanza limit is refused by the session and its row fails with reason too-large, nothing written} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers v2
        c conn set_max_bytes 2000
        set s [::test::omemoclient::sendRomeo [string repeat x 3000]]
        set row [lindex [::test::omemoclient::latest $::test::omemoclient::ROMEO] 0]
        list $s [dict get $row server_status] [dict get $row fail_reason] [dict get $row encryption]
    } -result {{} failed too-large omemo}

test omemo-client-v2-message-is-read-and-stored {a peer's message under :2 alone is decrypted out of its envelope and stored as OMEMO, with no <DecryptFailed>} \
    {*}$::test::omemoclient::common -body {
        set s [::test::omemoclient::romeoUpAndSends v2 "under :2"]
        list [::test::omemoclient::storedBodies $::test::omemoclient::ROMEO] \
            [dict get [lindex [::test::omemoclient::latest $::test::omemoclient::ROMEO] 0] encryption] \
            [llength [lsearch -all -index 1 $::_emitted <DecryptFailed>]]
    } -result {{{under :2}} omemo 0}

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
        # Asked about once more on the way, at once (below, "the first line").
        set gap $::xmpp::client::omemo::FIRST_ASK_GAP_MS
        set ::xmpp::client::omemo::FIRST_ASK_GAP_MS 0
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
            [dict get [c omemo chat_state -jid $::test::omemoclient::ROMEO] reason] \
            [set ::xmpp::client::omemo::FIRST_ASK_GAP_MS $gap; string cat ""]
    } -result {{0 omemo} {pending {} {}} {} {{art thou there} {it is the east}} {0 0} {{}} peer_unsupported {}}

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

test omemo-client-send-to-undecided-keys-says-they-await-a-decision {with blind trust off, a message to a peer whose only device's key the user has not decided on fails with reason encrypt and a text that says the key awaits a trust decision; trusted, the resend goes out encrypted} \
    {*}$::test::omemoclient::common -body {
        set ROMEO $::test::omemoclient::ROMEO
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers legacy
        c omemo set_blind_trust -value 0
        c omemo set_enabled -jid $ROMEO -value 1
        catch {c omemo encrypt_message $ROMEO warm}
        ::test::omemoclient::settleClient
        c conn clear
        c message send -chat $ROMEO -body "doth not the key await thee"
        ::test::omemoclient::settleClient
        set row [lindex [c message messagestore rows $ROMEO] end]
        set failed [list [llength [::test::omemoclient::toRomeo]] \
            [dict get $row server_status] [dict get $row fail_reason] [dict get $row fail_text]]
        c omemo trust -jid $ROMEO -device $::test::omemoclient::RDEV -state trusted
        c message resend -chat $ROMEO -id [row_id_of c $ROMEO [dict get $row timestamp]]
        ::test::omemoclient::settleClient
        set sent [::test::omemoclient::toRomeo]
        list $failed [llength $sent] [llength [xsearch [lindex $sent end] encrypted]]
    } -result {{0 failed encrypt {no usable recipients for romeo@montague.lit: its device's key awaits a trust decision (blind trust is off)}} 1 1}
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
tacky::type omemo_session_probe {
    variable n 0
    method written {} { return [mocksession::sent [mocksession::last]] }
    method feed {stanza} {
        mocksession::event [mocksession::last] [list type stanza h [incr n] node $stanza]
    }
    method clear {} { mocksession::clear [mocksession::last] }
}

set ::test::omemoclient::wire [tacky_env -capture-emit 1 -backend-args {-transfer host} \
    -extra-setup {
        package require tacky::mocksession
        mocksession::install
        tacky account add -acc $::test::omemoclient::JBARE -password pass
        tacky_account_on $::test::omemoclient::JBARE
        interp alias {} c {} [tacky client $::test::omemoclient::JBARE]
        # Driven as an enabled account's client, dialling nothing.
        c configure -enabled 1
        omemo_fake_server create srv
        omemo_session_probe create probe
        set ::R [omemo_peer $::test::omemoclient::ROMEO $::test::omemoclient::RDEV]
        set ::_wireLog [file join [temporaryDirectory] omemo-wire.log]
        file delete -force $::_wireLog $::_wireLog.1
        set ::_wireLevel [jlog cget -defaultlevel]
        jlog configureDebug -debug-level verbose -debug-file $::_wireLog
    } -extra-cleanup {
        jlog configure -defaultlevel $::_wireLevel
        jlog set_file -path ""
        file delete -force $::_wireLog $::_wireLog.1
        catch {$::R destroy}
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
            ::tacky::core::xml::write [dict get [lrange $e 2 end] -stanza]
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

# A note to oneself from another device of ours, under OMEMO: the server
# routes it to this resource directly and, since this resource did not send
# it, once more as a <sent/> carbon (stock mod_carboncopy does both). The
# second copy is the same ciphertext, which the ratchet has already moved
# past: it must fold into the first as one row, never open as a second
# message or leave a "could not decrypt" placeholder -- whichever copy comes
# first.
proc ::test::omemoclient::noteToSelf {p text} {
    variable JBARE
    set me [c omemo device_id]
    srv put $JBARE [::xmpp::client::omemo::devicesNode $p] current \
        [::xmpp::client::omemo::deviceListToNode $p [list $me 777]]
    c omemo FetchDevicelist $JBARE $p [list apply {args {}}]
    settleClient
    set J2 [omemo_peer $JBARE 777]
    $J2 set_device_list $JBARE $p [list 777 $me]
    set bundle [srv item $JBARE [::xmpp::client::omemo::bundlesNode $p $me] \
                    [expr {$p eq "v2" ? $me : "current"}]]
    $J2 set_bundle $JBARE $me [::xmpp::client::omemo::bundleFromNode $bundle $p]
    set pt [expr {$p eq "v2" ? [envelope $text $JBARE $JBARE] : $text}]
    set r [$J2 encrypt $p [list $JBARE] [encoding convertto utf-8 $pt]]
    $J2 destroy
    if {[dict get $r status] ne "ok"} { error "the phone cannot encrypt: $r" }
    return [j message -from $JBARE/phone -to $JBARE -type chat -id note1 {
        j #as-is [::xmpp::client::omemo::encToNode [dict get $r enc]]
        j origin-id -ns urn:xmpp:sid:0 -id note1
        j body -body "I sent you an OMEMO encrypted message but your client doesn't support OMEMO."
    }]
}

foreach ::p $::xmpp::client::omemo::PROFILES {
    foreach ::order {direct-first carbon-first} {
        test omemo-client-note-to-self-twice-is-one-row-$::p-$::order \
            "an OMEMO note to self delivered directly and as a sent carbon is one row with its text, no placeholder ($::p, $::order)" \
            {*}$::test::omemoclient::common -body {
                ::test::omemoclient::up
                set note [::test::omemoclient::noteToSelf $::p "remember the milk"]
                set direct [dict replace $note attrs [dict replace [dict get $note attrs] \
                    to $::test::omemoclient::JFULL]]
                set copies [list $direct [::test::omemoclient::carbon sent $note]]
                if {$::order eq "carbon-first"} { set copies [lreverse $copies] }
                foreach m $copies {
                    c conn feed $m
                    ::test::omemoclient::settleClient
                }
                set rows [c message messagestore rows $::test::omemoclient::JBARE]
                list [llength $rows] [::test::omemoclient::storedBodies $::test::omemoclient::JBARE] \
                    [lmap e [lsearch -all -inline -index 1 $::_emitted <DecryptFailed>] {
                        dict get [lrange $e 2 end] -reason }]
            } -result {1 {{remember the milk}} {}}
    }
}
unset ::p ::order

# ---- which OMEMO version -------------------------------------------------------
#
# A row says which OMEMO versions it is in (omemo_profiles): a message
# received, the profile that decrypted it; one of ours, the profiles its
# stanza went out in, recorded at the send and again when a retry builds it
# anew. A chat's state says which versions a send to it would use now
# (profiles) and who keeps it in 0.3 (legacy_jids), from the peer's devices
# under the chat's mode.

# romeo's latest row's omemo_profiles.
proc ::test::omemoclient::lastProfiles {} {
    dict get [lindex [c message messagestore rows $::test::omemoclient::ROMEO] end] omemo_profiles
}

# romeo's lists fetched without sending anything: the warm-up sendRomeo does.
proc ::test::omemoclient::warmRomeo {} {
    variable ROMEO
    c omemo set_enabled -jid $ROMEO -value 1
    for {set i 0} {$i < 2} {incr i} {
        catch {c omemo encrypt_message $ROMEO warm-up}
        settleClient
    }
}

# {profiles legacy_jids} of romeo's chat.
proc ::test::omemoclient::versions {} {
    set st [c omemo chat_state -jid $::test::omemoclient::ROMEO]
    list [dict get $st profiles] [dict get $st legacy_jids]
}

foreach ::p $::xmpp::client::omemo::PROFILES {
    test omemo-client-received-row-records-the-profile-that-decrypted-it-$::p \
        "a message received under $::p is stored with that profile as its OMEMO version" \
        {*}$::test::omemoclient::common -body {
            ::test::omemoclient::romeoUpAndSends $::p "which one"
            ::test::omemoclient::lastProfiles
        } -result $::p
}
unset ::p

test omemo-client-placeholder-row-has-no-omemo-version {a message that did not open is stored with no OMEMO version} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers v2
        # Keyed for a device of juliet's that is not this one.
        set enc [::xmpp::client::omemo::encToNode [dict create profile v2 \
            sender_device $::test::omemoclient::RDEV iv "" payload [binary format x16] \
            keys [list [dict create device 1 kex 0 jid $::test::omemoclient::JBARE \
                data [binary format x32]]]]]
        c conn feed [j message -from $::test::omemoclient::ROMEO/garden -to $::test::omemoclient::JFULL \
                -type chat -id ph1 {
            j #as-is $enc
            j body -body $::xmpp::client::omemo::FALLBACK_BODY
        }]
        ::test::omemoclient::settleClient
        set row [lindex [::test::omemoclient::latest $::test::omemoclient::ROMEO] 0]
        list [dict get $row encryption] [dict get $row omemo_profiles]
    } -result {omemo {}}

foreach {::name ::legacy ::v2 ::want} {
    v2-only      {}          {4242}      v2
    legacy-only  {4242}      {}          legacy
    mixed        {4242 4343} {4242}      {v2 legacy}
} {
    test omemo-client-sent-row-records-the-profiles-it-went-out-in-$::name \
        "a message of ours to a peer whose devices are $::name is stored with the OMEMO versions of the elements its stanza carries" \
        {*}$::test::omemoclient::common -body {
            ::test::omemoclient::up
            ::test::omemoclient::romeoDevice 4343
            ::test::omemoclient::romeoLists $::legacy $::v2
            set s [::test::omemoclient::sendRomeo "in which"]
            list [lsort [lmap e [::test::omemoclient::shape $s] {lindex $e 0}]] \
                [::test::omemoclient::lastProfiles]
        } -result [list [lsort $::want] $::want]
}
unset ::name ::legacy ::v2 ::want

test omemo-client-retry-records-the-profiles-of-the-rebuilt-stanza {a message parked for keys has no OMEMO version; the retry that sends it records the one it went out in, on the row and in <Status>} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoLists {} [list $::test::omemoclient::RDEV]
        c omemo set_enabled -jid $::test::omemoclient::ROMEO -value 1
        c conn clear
        set ::_emitted {}
        c message send -chat $::test::omemoclient::ROMEO -body "wait for it"
        set parked [list [llength [::test::omemoclient::toRomeo]] [::test::omemoclient::lastProfiles]]
        ::test::omemoclient::settleClient
        set sent [::test::omemoclient::toRomeo]
        set status [lmap e $::_emitted {
            if {[lindex $e 1] ne "<Status>" || ![dict exists [lrange $e 2 end] -omemo_profiles]} continue
            dict get [lrange $e 2 end] -omemo_profiles
        }]
        list $parked [llength $sent] [lmap e [::test::omemoclient::shape [lindex $sent 0]] {lindex $e 0}] \
            [::test::omemoclient::lastProfiles] $status
    } -result {{0 {}} 1 v2 v2 v2}

test omemo-client-correction-takes-the-profiles-it-went-out-in {our correction of our message records on it the OMEMO versions the correction went out in} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoDevice 4343
        ::test::omemoclient::romeoLists [list $::test::omemoclient::RDEV] [list $::test::omemoclient::RDEV]
        ::test::omemoclient::sendRomeo "first"
        set before [::test::omemoclient::lastProfiles]
        # romeo's second device, on the legacy list alone, joins.
        ::test::omemoclient::romeoLists [list $::test::omemoclient::RDEV 4343] [list $::test::omemoclient::RDEV]
        c omemo FetchDevicelist $::test::omemoclient::ROMEO legacy [list apply {args {}}]
        ::test::omemoclient::settleClient
        catch {c omemo encrypt_message $::test::omemoclient::ROMEO warm-up}
        ::test::omemoclient::settleClient
        set row [lindex [::test::omemoclient::romeoRows] end]
        c message edit -chat $::test::omemoclient::ROMEO -id [row_id_of c $::test::omemoclient::ROMEO [dict get $row timestamp]] -body "second"
        set row [lindex [::test::omemoclient::romeoRows] end]
        list $before [dict get $row body] [dict get $row omemo_profiles]
    } -result {v2 second {v2 legacy}}

foreach {::name ::legacy ::v2 ::mode ::want} {
    v2-only            {}          {4242}  auto    {v2 {}}
    legacy-only        {4242}      {}      auto    {legacy romeo@montague.lit}
    mixed              {4242 4343} {4242}  auto    {{v2 legacy} romeo@montague.lit}
    both-lists         {4242}      {4242}  auto    {v2 {}}
    mixed-mode-legacy  {4242 4343} {4242}  legacy  {legacy romeo@montague.lit}
    mixed-mode-modern  {4242 4343} {4242}  modern  {v2 romeo@montague.lit}
    legacy-only-modern {4242}      {}      modern  {{} romeo@montague.lit}
} {
    test omemo-client-chat-state-names-the-versions-$::name \
        "chat_state's profiles are what a send would use and legacy_jids who speaks 0.3 alone ($::name, mode $::mode)" \
        {*}$::test::omemoclient::common -body {
            ::test::omemoclient::up
            ::test::omemoclient::romeoDevice 4343
            ::test::omemoclient::romeoLists $::legacy $::v2
            # Both lists known, as the PEP notifications have them, whatever
            # the mode fetches for a send.
            ::test::omemoclient::warmRomeo
            c omemo set_mode -jid $::test::omemoclient::ROMEO -mode $::mode
            ::test::omemoclient::versions
        } -result $::want
}
unset ::name ::legacy ::v2 ::mode ::want

test omemo-client-chat-state-before-the-lists-names-no-version {a chat whose peer's lists are still to come names no version and nobody on 0.3} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::versions
    } -result {{} {}}

test omemo-client-chat-state-leaves-out-a-device-not-trusted {a device on the legacy list alone that the user did not trust neither makes the chat mixed nor names its owner} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoDevice 4343
        ::test::omemoclient::romeoLists [list $::test::omemoclient::RDEV 4343] [list $::test::omemoclient::RDEV]
        ::test::omemoclient::warmRomeo
        set mixed [::test::omemoclient::versions]
        c omemo trust -jid $::test::omemoclient::ROMEO -device 4343 -state untrusted
        list $mixed [::test::omemoclient::versions]
    } -result {{{v2 legacy} romeo@montague.lit} {v2 {}}}

test omemo-client-chat-state-is-told-again-when-the-versions-change {a device list that makes a chat mixed, a trust decision and the mode each emit <ChatState> with the versions now} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoDevice 4343
        ::test::omemoclient::romeoLists {} [list $::test::omemoclient::RDEV]
        ::test::omemoclient::warmRomeo
        ::test::omemoclient::versions
        set ::_emitted {}
        # romeo's second device, on the legacy list alone, is announced.
        ::test::omemoclient::romeoLists [list 4343] [list $::test::omemoclient::RDEV]
        c conn feed [j message -from $::test::omemoclient::ROMEO \
                -to $::test::omemoclient::JFULL -type headline {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node [::xmpp::client::omemo::devicesNode legacy] {
                    j item -id current {
                        j #as-is [::xmpp::client::omemo::deviceListToNode legacy [list 4343]]
                    }
                }
            }
        }]
        ::test::omemoclient::settleClient
        c omemo set_mode -jid $::test::omemoclient::ROMEO -mode modern
        c omemo trust -jid $::test::omemoclient::ROMEO -device 4343 -state untrusted
        lmap e $::_emitted {
            if {[lindex $e 1] ne "<ChatState>"} continue
            set st [dict get [lrange $e 2 end] -state]
            list [dict get $st profiles] [dict get $st legacy_jids]
        }
    } -result {{{v2 legacy} romeo@montague.lit} {v2 romeo@montague.lit} {v2 {}}}

# Notices (message.tcl): a device of the chat that writes a message to us in
# an OMEMO 0.3 session started this connection, under mode auto, is told in
# its history, so the user sees a device writing 0.3 where OMEMO 2 was
# possible -- only a device a message came from, and once per chat and
# sender per connection (the user's ruling of 2026-10-23); a session a send
# of ours starts is told when its device writes back, not before.
proc ::test::omemoclient::notices {} {
    set out {}
    foreach m [::test::omemoclient::latest $::test::omemoclient::ROMEO] {
        if {[dict getdef $m content type ""] ne "omemo_session"} continue
        set c [dict get $m content]
        lappend out [list [dict get $c direction] [dict get $c jid] [dict get $c device] \
            [dict get $c profile]]
    }
    return $out
}

test omemo-client-legacy-session-we-start-is-no-notice {a send under mode auto to a device on the 0.3 list alone starts an OMEMO 0.3 session and writes no notice} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoLists [list $::test::omemoclient::RDEV] {}
        set s [::test::omemoclient::sendRomeo "first"]
        ::test::omemoclient::sendRomeo "second"
        list [lmap e [::test::omemoclient::shape $s] {lindex $e 0}] [::test::omemoclient::notices]
    } -result {legacy {}}

test omemo-client-send-to-several-legacy-devices-is-no-notice {a send under mode auto to a peer with several devices on the 0.3 list alone starts a session with each and writes no notice for any} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoDevice 4343
        ::test::omemoclient::romeoDevice 4444
        ::test::omemoclient::romeoLists [list $::test::omemoclient::RDEV 4343 4444] {}
        set s [::test::omemoclient::sendRomeo "to all three"]
        set e [lindex [::test::omemoclient::shape $s] 0]
        list [llength [::test::omemoclient::shape $s]] [lindex $e 0] \
            [lmap d [list $::test::omemoclient::RDEV 4343 4444] { expr {$d in [lindex $e 1]} }] \
            [::test::omemoclient::notices]
    } -result {1 legacy {1 1 1} {}}

test omemo-client-omemo-2-session-is-no-notice {a send to a device on the OMEMO 2 list, alone or on both lists, starts no notice} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoDevice 4343
        ::test::omemoclient::romeoLists [list $::test::omemoclient::RDEV] \
            [list $::test::omemoclient::RDEV 4343]
        ::test::omemoclient::sendRomeo "modern"
        ::test::omemoclient::notices
    } -result {}

foreach ::mode {legacy modern} {
    test omemo-client-legacy-session-is-no-notice-under-$::mode \
        "under mode $::mode a 0.3 session started is no notice: the user chose the versions" \
        {*}$::test::omemoclient::common -body {
            ::test::omemoclient::up
            ::test::omemoclient::romeoDevice 4343
            # 4343 speaks 0.3 alone; RDEV both.
            ::test::omemoclient::romeoLists [list $::test::omemoclient::RDEV 4343] \
                [list $::test::omemoclient::RDEV]
            c omemo set_mode -jid $::test::omemoclient::ROMEO -mode $::mode
            ::test::omemoclient::sendRomeo "chosen"
            ::test::omemoclient::notices
        } -result {}
}
unset ::mode

test omemo-client-legacy-key-exchange-is-a-notice-once {a peer's OMEMO 0.3 key exchange under mode auto starts a session told once as an omemo_session notice, direction in, that is neither unread, notified nor the chat's preview} \
    {*}$::test::omemoclient::common -body {
        set ::_emitted {}
        ::test::omemoclient::romeoUpAndSends legacy "hello"
        c conn feed [::test::omemoclient::romeoSends "again"]
        ::test::omemoclient::settleClient
        set n [lindex [lmap m [::test::omemoclient::latest $::test::omemoclient::ROMEO] {
            if {[dict get $m content type] ne "omemo_session"} continue; set m }] 0]
        list [::test::omemoclient::notices] [::test::omemoclient::storedBodies $::test::omemoclient::ROMEO] \
            [dict get $n content body] [dict get $n from_jid] [dict get $n is_outgoing] \
            [c message messagestore unreadCount $::test::omemoclient::ROMEO] \
            [dict get [c message messagestore lastMessage $::test::omemoclient::ROMEO] content body] \
            [llength [lmap e $::_emitted {
                if {[lindex $e 1] ne "<Notify>"} continue
                if {[dict getdef [dict get [lrange $e 2 end] -message] content type ""] ne "omemo_session"} continue
                set e }]]
    } -result [list [list [list in $::test::omemoclient::ROMEO $::test::omemoclient::RDEV legacy]] {hello again} \
        "$::test::omemoclient::ROMEO's device $::test::omemoclient::RDEV started an OMEMO 0.3 session" \
        {} 0 2 again 0]

# A 0.3 message from romeo's device handle $h (device $dev), which has
# learnt juliet's keys, fed to the client.
proc ::test::omemoclient::legacyFrom {h text} {
    c conn feed [legacyMsg $h $text]
    settleClient
}
proc ::test::omemoclient::legacyMsg {h text} {
    variable JFULL; variable JBARE; variable ROMEO
    set r [$h encrypt legacy [list $JBARE] [encoding convertto utf-8 $text]]
    if {[dict get $r status] ne "ok"} { error "romeo cannot encrypt: $r" }
    j message -from $ROMEO/garden -to $JFULL -type chat \
            -id m[incr ::test::omemoclient::seq] {
        j #as-is [::xmpp::client::omemo::encToNode [dict get $r enc]]
        j encryption -ns urn:xmpp:eme:0 \
            -namespace [::xmpp::client::omemo::ns legacy] -name OMEMO
        j body -body "I sent you an OMEMO encrypted message but your client\
            doesn't support OMEMO."
        j stanza-id -ns urn:xmpp:sid:0 -id sid-$::test::omemoclient::seq -by $JBARE
    }
}

test omemo-client-legacy-devices-of-one-peer-are-one-notice {two devices of a peer that write to us in new OMEMO 0.3 sessions in one connection give one notice, for the first} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        set h [::test::omemoclient::romeoDevice 4343]
        ::test::omemoclient::romeoLists [list $::test::omemoclient::RDEV 4343] {}
        ::test::omemoclient::romeoLearnsJuliet legacy
        ::test::omemoclient::learnJuliet $h legacy
        ::test::omemoclient::legacyFrom $::R "from the garden"
        ::test::omemoclient::legacyFrom $h "from the orchard"
        list [::test::omemoclient::notices] [::test::omemoclient::storedBodies $::test::omemoclient::ROMEO]
    } -result [list [list [list in $::test::omemoclient::ROMEO $::test::omemoclient::RDEV legacy]] \
        {{from the garden} {from the orchard}}]

test omemo-client-legacy-session-we-start-is-told-at-the-reply {a 0.3 session our send started from the device's bundle is told when the device's reply comes, once: no notice at the send, one at its first reply, none at the second} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoLists [list $::test::omemoclient::RDEV] {}
        set s [::test::omemoclient::sendRomeo "first"]
        set atSend [::test::omemoclient::notices]
        # Romeo reads it, so his reply rides the session we started: no key
        # exchange, nothing new on our side.
        set read [::test::omemoclient::readsAs $::R $s legacy]
        $::R set_device_list $::test::omemoclient::JBARE legacy [list [c omemo device_id]]
        ::test::omemoclient::legacyFrom $::R "reply"
        set atReply [::test::omemoclient::notices]
        ::test::omemoclient::legacyFrom $::R "second reply"
        list $atSend $read $atReply [::test::omemoclient::notices] \
            [::test::omemoclient::storedBodies $::test::omemoclient::ROMEO]
    } -result [list {} first \
        [list [list in $::test::omemoclient::ROMEO $::test::omemoclient::RDEV legacy]] \
        [list [list in $::test::omemoclient::ROMEO $::test::omemoclient::RDEV legacy]] \
        {first reply {second reply}}]

test omemo-client-legacy-session-we-start-is-told-at-a-reply-after-a-reconnect {a 0.3 session our send started is still told when the device's first reply comes on the next connection} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoLists [list $::test::omemoclient::RDEV] {}
        set s [::test::omemoclient::sendRomeo "first"]
        set read [::test::omemoclient::readsAs $::R $s legacy]
        $::R set_device_list $::test::omemoclient::JBARE legacy [list [c omemo device_id]]
        c conn fire_disconnect "link lost"
        ::test::omemoclient::up
        set atReconnect [::test::omemoclient::notices]
        ::test::omemoclient::legacyFrom $::R "reply"
        ::test::omemoclient::legacyFrom $::R "second reply"
        list $read $atReconnect [::test::omemoclient::notices]
    } -result [list first {} [list [list in $::test::omemoclient::ROMEO $::test::omemoclient::RDEV legacy]]]

test omemo-client-legacy-key-transport-is-no-notice {a key transport from a new 0.3 device (a JET key, no message) writes no notice; the device's first message after it does} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers legacy
        ::test::omemoclient::romeoLearnsJuliet legacy
        set kt [$::R key_transport_encrypt legacy [list $::test::omemoclient::JBARE] 16]
        set opened [c omemo openKeyTransport [::xmpp::client::omemo::encToNode [dict get $kt enc]] \
            $::test::omemoclient::ROMEO]
        ::test::omemoclient::settleClient
        set atKey [::test::omemoclient::notices]
        ::test::omemoclient::legacyFrom $::R "now a message"
        list [dict get $opened status] $atKey [::test::omemoclient::notices]
    } -result [list ok {} [list [list in $::test::omemoclient::ROMEO $::test::omemoclient::RDEV legacy]]]

test omemo-client-legacy-notice-again-after-a-reconnect {after a reconnect the next device of the chat writing in a new OMEMO 0.3 session is told again, a session from before the reconnect is not} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        set h [::test::omemoclient::romeoDevice 4343]
        ::test::omemoclient::romeoLists [list $::test::omemoclient::RDEV 4343] {}
        ::test::omemoclient::romeoLearnsJuliet legacy
        ::test::omemoclient::learnJuliet $h legacy
        ::test::omemoclient::legacyFrom $::R "before"
        c conn fire_disconnect "link lost"
        ::test::omemoclient::up
        ::test::omemoclient::legacyFrom $::R "after, same session"
        ::test::omemoclient::legacyFrom $h "after, new device"
        list [::test::omemoclient::notices] [::test::omemoclient::storedBodies $::test::omemoclient::ROMEO]
    } -result [list [list [list in $::test::omemoclient::ROMEO $::test::omemoclient::RDEV legacy] \
        [list in $::test::omemoclient::ROMEO 4343 legacy]] \
        {before {after, same session} {after, new device}}]

# A burst whose commit fails is rolled back and the server hands it over
# again (client.tcl AckHeld); the ratchet in memory had already taken the
# message's key, so the redelivery must meet the sessions and the identity
# as the store holds them (<RolledBack>, the audit of 2026-10-26 #6).
proc ::test::omemoclient::failingFeed {m} {
    set db [[c store] db]
    $db commit_hook {expr 1}
    # A pre-key message is answered at once (a heartbeat), whose write
    # settles the burst and hears the failure.
    catch {c conn feed $m}
    update idletasks
    $db commit_hook {}
}

test omemo-client-a-rolled-back-key-exchange-reads-again \
    {a pre-key message whose burst's commit fails is read when the server delivers it again, and the chain after it too} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers legacy
        ::test::omemoclient::romeoLearnsJuliet legacy
        set m1 [::test::omemoclient::romeoSends "first"]
        ::test::omemoclient::failingFeed $m1
        set lost [::test::omemoclient::storedBodies $::test::omemoclient::ROMEO]
        c conn feed $m1
        ::test::omemoclient::settleClient
        c conn feed [::test::omemoclient::romeoSends "second"]
        ::test::omemoclient::settleClient
        list $lost [::test::omemoclient::storedBodies $::test::omemoclient::ROMEO]
    } -result {{} {first second}}

test omemo-client-a-rolled-back-chain-message-reads-again \
    {a message on an established session whose burst's commit fails is read when the server delivers it again} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers legacy
        ::test::omemoclient::romeoLearnsJuliet legacy
        c conn feed [::test::omemoclient::romeoSends "first"]
        ::test::omemoclient::settleClient
        set m2 [::test::omemoclient::romeoSends "second"]
        ::test::omemoclient::failingFeed $m2
        set lost [::test::omemoclient::storedBodies $::test::omemoclient::ROMEO]
        c conn feed $m2
        ::test::omemoclient::settleClient
        c conn feed [::test::omemoclient::romeoSends "third"]
        ::test::omemoclient::settleClient
        list $lost [::test::omemoclient::storedBodies $::test::omemoclient::ROMEO]
    } -result {first {first second third}}

# A message that waits in memory for its sender's list (HoldUnlisted) is in the
# store too, from the burst that acks it. $how the process went on: killed (its
# memory gone), or the burst that read it rolled back.
proc ::test::omemoclient::held {} { [c store] module_prefix [c account_id] omemo_held "" }
foreach how {killed rolled-back} {
test omemo-client-a-held-message-outlives-$how \
    {a key exchange from a device its sender's list does not name yet, held and acked, a later message filed: it is read once all the same, at the time it came} \
    {*}$::test::omemoclient::common -body [string map [list @HOW@ $how] {
        ::test::omemoclient::up
        set h [::test::omemoclient::romeoDevice 4343]
        ::test::omemoclient::romeoLists [list $::test::omemoclient::RDEV] {}
        ::test::omemoclient::romeoLearnsJuliet legacy
        ::test::omemoclient::learnJuliet $h legacy
        ::test::omemoclient::legacyFrom $::R "listed"
        set at [tacky::clock microseconds]
        # (The list asked for is not answered before settleClient.)
        c conn feed [::test::omemoclient::legacyMsg $h "from the new one"]
        update idletasks
        set out [list [expr {[llength [::test::omemoclient::held]] / 2}]]
        c conn feed [::test::omemoclient::legacyMsg $::R "later"]
        update idletasks
        lappend out [::test::omemoclient::storedBodies $::test::omemoclient::ROMEO]
        ::test::omemoclient::romeoLists [list $::test::omemoclient::RDEV 4343] {}
        if {"@HOW@" eq "killed"} {
            set [c.omemo.incoming info vars HeldUnlisted] {}
            set [c.omemo.listing info vars InboundListAt] {}
            c conn fire_disconnect lost
            ::test::omemoclient::up
        } else {
            set db [[c store] db]
            [c store] hold
            c.omemo.incoming ReplayUnlisted $::test::omemoclient::ROMEO legacy
            if {[llength [::test::omemoclient::held]]} { error "still held" }
            $db commit_hook {expr 1}
            catch {[c store] settle}
            $db commit_hook {}
            c RolledBack
        }
        ::test::omemoclient::settleClient
        set stamp ""
        foreach r [c message messagestore rows $::test::omemoclient::ROMEO] {
            if {[dict get $r body] eq "from the new one"} { set stamp [dict get $r timestamp] }
        }
        lappend out [lsort [::test::omemoclient::storedBodies $::test::omemoclient::ROMEO]] \
            [expr {$stamp ne "" && abs($stamp - $at) < 5000000}] [::test::omemoclient::held]
    }] -result {1 {listed later} {{from the new one} later listed} 1 {}}
}

# The held message read again is one commit: its key's step, its row, its going
# out of the store. $how it fails: the row is not taken (the step before it
# goes back too); or every commit after the first is refused, as a kill after
# the first would leave it.
# Or it is not begun: the store refuses the mark before it.
foreach {how unit} {the-row-fails 0 killed-after-one-commit 1 not-begun 2} {
test omemo-client-a-held-message-is-read-as-one-$how \
    {a held message whose reading the store fails half way is read at the next connect, once} \
    {*}$::test::omemoclient::common -body [string map [list @UNIT@ $unit] {
        ::test::omemoclient::up
        set h [::test::omemoclient::romeoDevice 4343]
        ::test::omemoclient::romeoLists [list $::test::omemoclient::RDEV] {}
        ::test::omemoclient::romeoLearnsJuliet legacy
        ::test::omemoclient::learnJuliet $h legacy
        ::test::omemoclient::legacyFrom $::R "listed"
        c conn feed [::test::omemoclient::legacyMsg $h "from the new one"]
        update idletasks
        ::test::omemoclient::romeoLists [list $::test::omemoclient::RDEV 4343] {}
        # The list comes, and the reading is not begun by it.
        mock_rename ::tacky_omemo_incoming ReplayUnlisted ReplayUnlisted.real
        mock_proc ::tacky_omemo_incoming ReplayUnlisted {args} {}
        ::test::omemoclient::settleClient
        mock_rename ::tacky_omemo_incoming ReplayUnlisted {}
        mock_rename ::tacky_omemo_incoming ReplayUnlisted.real ReplayUnlisted
        set db [[c store] db]
        if {@UNIT@ == 2} {
            mock_rename ::tacky_store mark mark.real
            mock_proc ::tacky_store mark {} { error "database is locked" }
        } elseif {@UNIT@} {
            set ::commits 0
            $db commit_hook {expr {[incr ::commits] > 1}}
        } else {
            mock_rename ::tacky_messagestore reconcile reconcile.real
            mock_proc ::tacky_messagestore reconcile {args} { error "database is locked" }
        }
        catch {c.omemo.incoming ReplayUnlisted $::test::omemoclient::ROMEO legacy}
        if {@UNIT@ == 2} {
            mock_rename ::tacky_store mark {}
            mock_rename ::tacky_store mark.real mark
        } elseif {@UNIT@} {
            $db commit_hook {}
        } else {
            mock_rename ::tacky_messagestore reconcile {}
            mock_rename ::tacky_messagestore reconcile.real reconcile
        }
        set out [list [llength [::test::omemoclient::held]] [set [c info vars InStanza]] [[c store] holding]]
        set [c.omemo.incoming info vars HeldUnlisted] {}
        set [c.omemo.listing info vars InboundListAt] {}
        c omemo OnRolledBack
        c conn fire_disconnect lost
        ::test::omemoclient::up
        ::test::omemoclient::settleClient
        lappend out [lsort [::test::omemoclient::storedBodies $::test::omemoclient::ROMEO]] [::test::omemoclient::held]
    }] -result [list [expr {$unit == 1 ? 0 : 2}] 0 0 {{from the new one} listed} {}]
}

test omemo-client-a-held-message-is-in-no-backup {what is sealed for this device's sessions stays out of a backup} -body {
    ::tacky_backup::ModuleStateKept omemo_held 0001
} -result 0

# The store fails one message after its key was used (client.tcl StoreFailed):
# the ratchet's step goes back with it, and the second delivery opens. $first:
# the failing one is the key exchange itself.
foreach {what mode first} {a-chain-message legacy 0 a-key-exchange legacy 1 an-omemo-2-message v2 0} {
test omemo-client-the-store-fails-$what-and-it-reads-when-it-comes-again \
    {the store is locked for one read as a message is filed, its key used already: delivered again it opens, and so does the next one} \
    {*}$::test::omemoclient::common -body [string map [list @MODE@ $mode @FIRST@ $first] {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers @MODE@
        ::test::omemoclient::romeoLearnsJuliet @MODE@
        if {!@FIRST@} {
            c conn feed [::test::omemoclient::romeoSends "zero" @MODE@]
            ::test::omemoclient::settleClient
        }
        set m1 [::test::omemoclient::romeoSends "first" @MODE@]
        mock_rename ::tacky_messagestore reconcile reconcile.real
        mock_proc ::tacky_messagestore reconcile {args} { error "database is locked" }
        catch {c conn feed $m1}
        mock_rename ::tacky_messagestore reconcile {}
        mock_rename ::tacky_messagestore reconcile.real reconcile
        ::test::omemoclient::settleClient
        set out [list [c ackHeld] [lsearch [::test::omemoclient::storedBodies $::test::omemoclient::ROMEO] first]]
        c conn feed $m1
        ::test::omemoclient::settleClient
        c conn feed [::test::omemoclient::romeoSends "second" @MODE@]
        ::test::omemoclient::settleClient
        lappend out [lrange [::test::omemoclient::storedBodies $::test::omemoclient::ROMEO] end-1 end]
    }] -result {1 -1 {first second}}
}

# Let go of for good (StoreFailed's other end), the key's step is taken back
# all the same: with the fault row out of the way, what it keeps still opens.
foreach {what mode} {a-chain-message legacy an-omemo-2-message v2} {
test omemo-client-the-store-lets-go-of-$what-and-its-key-is-not-spent \
    {a failure that does not pass, its key used already: a fault row, acked, and the stanza it keeps can still be opened} \
    {*}$::test::omemoclient::common -body [string map [list @MODE@ $mode] {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers @MODE@
        ::test::omemoclient::romeoLearnsJuliet @MODE@
        c conn feed [::test::omemoclient::romeoSends "zero" @MODE@]
        ::test::omemoclient::settleClient
        set m1 [::test::omemoclient::romeoSends "first" @MODE@]
        mock_rename ::tacky_messagestore reconcile reconcile.real
        mock_proc ::tacky_messagestore reconcile {args} { error "database disk image is malformed" }
        catch {c conn feed $m1}
        mock_rename ::tacky_messagestore reconcile {}
        mock_rename ::tacky_messagestore reconcile.real reconcile
        ::test::omemoclient::settleClient
        set rows [c message messagestore rows $::test::omemoclient::ROMEO]
        set out [list [c ackHeld] [llength [lmap r $rows {
            if {[dict getdef [dict getdef $r notice {}] type ""] ne "fault" && ![dict exists $r fault]} continue
            set r
        }]] [lsearch [::test::omemoclient::storedBodies $::test::omemoclient::ROMEO] first]]
        [[c store] db] eval {DELETE FROM chat_message WHERE raw_xml <> '' AND body = ''}
        c conn feed $m1
        ::test::omemoclient::settleClient
        lappend out [lindex [::test::omemoclient::storedBodies $::test::omemoclient::ROMEO] end]
        ::tacky_messagestore TakeFaults
        set out
    }] -result {0 1 -1 first}
}

test omemo-client-omemo-2-key-exchange-is-no-notice {a peer's OMEMO 2 key exchange is no notice} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::romeoUpAndSends v2 "hello"
        ::test::omemoclient::notices
    } -result {}

test omemo-client-legacy-key-exchange-is-no-notice-under-legacy {under mode legacy a peer's 0.3 key exchange is no notice} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        c omemo set_mode -jid $::test::omemoclient::ROMEO -mode legacy
        ::test::omemoclient::romeoOffers legacy
        ::test::omemoclient::romeoLearnsJuliet legacy
        c conn feed [::test::omemoclient::romeoSends "hello"]
        ::test::omemoclient::settleClient
        list [::test::omemoclient::notices] [::test::omemoclient::storedBodies $::test::omemoclient::ROMEO]
    } -result {{} hello}

# The call inbox (notify/lockedinbox.tcl): an OMEMO message that came while
# the main tier was closed is kept sealed by the call tier, which has no
# OMEMO and cannot read it; the account's next full client opens the row and
# decrypts it then, once, through its own dispatch, and the copy the archive
# or a resumed stream hands over again is a duplicate, not a second message
# nor an unreadable one. accounts.db is a store of its own here.
set ::test::omemoclient::calls [tacky_store ::omemoclient_calls]
::omemoclient_calls account_id $::test::omemoclient::JBARE

set ::test::omemoclient::inbox [tacky_env \
    -mock conn -capture-emit 1 \
    -backend-client {-host capulet.lit -port 5222
                  -username juliet -password pass -resource balcony
                  -call-store ::omemoclient_calls} \
    -extra-setup {
        omemo_fake_server create srv
        omemo_client_probe create probe -client c
        set ::R [omemo_peer $::test::omemoclient::ROMEO $::test::omemoclient::RDEV]
    } -extra-cleanup {
        catch {$::R destroy}
        unset -nocomplain ::R
        catch {probe destroy}
        catch {srv destroy}
    }]

test omemo-client-a-sealed-message-decrypts-once-after-the-promotion \
    {an OMEMO message the call tier kept is decrypted by the next full client and filed once; the same message coming again is a duplicate} \
    {*}$::test::omemoclient::inbox -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers legacy
        ::test::omemoclient::romeoLearnsJuliet legacy
        set m [::test::omemoclient::romeoSends "kept while closed"]
        set sealed [::tacky::callinbox::seal ::omemoclient_calls \
            $::test::omemoclient::JBARE $m [clock microseconds]]
        set row [lindex [::tacky::callinbox::rows ::omemoclient_calls $::test::omemoclient::JBARE] 1]
        set before [::test::omemoclient::storedBodies $::test::omemoclient::ROMEO]
        c CallInboxReplay
        ::test::omemoclient::settleClient
        set after [::test::omemoclient::storedBodies $::test::omemoclient::ROMEO]
        c conn feed $m
        ::test::omemoclient::settleClient
        list $sealed [expr {[string first "kept while closed" $row] >= 0}] $before $after \
            [::test::omemoclient::storedBodies $::test::omemoclient::ROMEO] \
            [::tacky::callinbox::count ::omemoclient_calls $::test::omemoclient::JBARE]
    } -result {{} 0 {} {{kept while closed}} {{kept while closed}} 0}

# anotherim-js #271: what this device cannot read counts as unread when it
# came live, to the call tier as to the full one. The call tier tells of both
# live ones, the one not keyed for this device marked so.
test omemo-client-a-sealed-message-that-cannot-be-read-counts-if-it-came-live \
    {of the messages the call tier kept, one keyed for this device that does not open and one not keyed for it are unread and alerted once after the replay, and one the server had held is neither} \
    {*}$::test::omemoclient::inbox -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers legacy
        ::test::omemoclient::romeoLearnsJuliet legacy
        proc keep {m} {
            ::tacky::callinbox::seal ::omemoclient_calls $::test::omemoclient::JBARE $m [clock microseconds]
        }
        set dev [c omemo device_id]
        # Broken for us, and for another device of ours alone.
        set broken [::test::omemoclient::romeoSends one]
        set broken [string map [list [xsearch $broken encrypted header key -get body] AAAA] $broken]
        lassign [lmap text {two three} {
            string map [list $dev 1] [::test::omemoclient::romeoSends $text]
        }] other held
        dict set held children [linsert [dict get $held children] 0 [j delay -ns urn:xmpp:delay \
            -from capulet.lit -stamp [clock format [expr {[clock seconds] - 60}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]]]
        set hints [::tacky::callinbox::make_hints 1 {} {} $dev {} 0]
        set tells [lmap m [list $broken $other] {
            set n [::tacky::callinbox::tell $m $::test::omemoclient::JBARE "" $hints]
            dict getdef $n unreadable [expr {$n ne ""}]
        }]
        keep $held
        c CallInboxReplay
        ::test::omemoclient::settleClient
        set out [list $tells [c message messagestore unreadCount $::test::omemoclient::ROMEO]]
        keep $broken
        keep $other
        c CallInboxReplay
        ::test::omemoclient::settleClient
        after 700 {set ::_tick 1}; vwait ::_tick
        lappend out [c message messagestore unreadCount $::test::omemoclient::ROMEO] \
            [dict get [c message messagestore lastMessage $::test::omemoclient::ROMEO] unreadable]
        rename keep {}
        lappend out [lmap e $::_emitted {
            if {[lindex $e 1] ne "<Notify>"} continue
            set n [lrange $e 2 end]
            list [dict get $n -unread] [dict get $n -unreadable]
        }]
    } -result {{1 not_for_us} 0 2 run {{2 crypto}}}

# The row is gone from accounts.db once the chain had it, so what the chain
# does not take at once has no other copy here (issue #141's first fix held it).
test omemo-client-a-sealed-row-of-a-bare-domain-is-filed-at-the-replay \
    {with strangers shut out and no list of our server's services yet, a message sealed by the call tier from a bare domain is stored when the client replays the inbox} \
    {*}$::test::omemoclient::inbox -body {
        rename ::tacky_privacy_value ::test::omemoclient::privacyReal
        proc ::tacky_privacy_value {client key args} {
            if {[string match *_from_strangers $key]} { return 0 }
            ::test::omemoclient::privacyReal $client $key {*}$args
        }
        try {
            ::tacky::callinbox::ensure_key c ::omemoclient_calls
            set sealed [::tacky::callinbox::seal ::omemoclient_calls $::test::omemoclient::JBARE \
                [j message -type chat -from gw.example.net -to $::test::omemoclient::JBARE -id g1 {
                    j body -body "login code 1234"
                }] [clock microseconds]]
            ::test::omemoclient::up
            c CallInboxReplay
            list $sealed [::test::omemoclient::storedBodies gw.example.net] \
                [::tacky::callinbox::count ::omemoclient_calls $::test::omemoclient::JBARE]
        } finally {
            rename ::tacky_privacy_value {}
            rename ::test::omemoclient::privacyReal ::tacky_privacy_value
        }
    } -result {{} {{login code 1234}} 0}

# ---- XEP-0466's timer under OMEMO (the final audit of 2026-10-27, H1) --------
#
# The timer stands beside the ciphertext as libtacky sends it, or inside a :2
# envelope where XEP-0466 section 5 says it SHOULD be; the decrypted message
# keeps it from either side (outside.tcl EITHER_SIDE), the envelope's winning,
# so a peer's disappearing message disappears here too.
proc ::test::omemoclient::eph {seconds} {
    j ephemeral -ns urn:xmpp:ephemeral:0 -timer $seconds
}
proc ::test::omemoclient::ttlOfLast {} {
    set m [lindex [said $::test::omemoclient::ROMEO] end]
    list [dict get $m content body] [dict getdef $m ttl 0] \
        [c ephemeral get_timer -jid $::test::omemoclient::ROMEO]
}

foreach ::p $::xmpp::client::omemo::PROFILES {
    test omemo-client-ephemeral-beside-the-ciphertext-$::p \
        "a peer's live message under $::p with the timer beside the ciphertext keeps it: its row has the ttl and the chat the timer" \
        {*}$::test::omemoclient::common -body {
            ::test::omemoclient::up
            ::test::omemoclient::romeoOffers $::p
            ::test::omemoclient::romeoLearnsJuliet $::p
            ::test::omemoclient::romeoListed
            c conn feed [::test::omemoclient::romeoSends "gone soon" $::p \
                [list [::test::omemoclient::eph 600]]]
            ::test::omemoclient::settleClient
            ::test::omemoclient::ttlOfLast
        } -result {{gone soon} 600 600}

    test omemo-client-ephemeral-received-carbon-$::p \
        "a received carbon of a peer's message under $::p keeps the timer beside its ciphertext" \
        {*}$::test::omemoclient::common -body {
            ::test::omemoclient::up
            ::test::omemoclient::romeoOffers $::p
            ::test::omemoclient::romeoLearnsJuliet $::p
            ::test::omemoclient::romeoListed
            set inner [::test::omemoclient::romeoSends "to your phone too" $::p \
                [list [::test::omemoclient::eph 300]]]
            dict set inner attrs to $::test::omemoclient::JBARE/phone
            c conn feed [::test::omemoclient::carbon received $inner]
            ::test::omemoclient::settleClient
            ::test::omemoclient::ttlOfLast
        } -result {{to your phone too} 300 300}
}
unset ::p

test omemo-client-ephemeral-inside-the-envelope-wins \
    {under :2 a timer inside the envelope (XEP-0466 section 5) is read, and wins over one beside the ciphertext} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers v2
        ::test::omemoclient::romeoLearnsJuliet v2
        ::test::omemoclient::romeoListed
        c conn feed [::test::omemoclient::romeoSends "inside" v2 {} \
            [list [::test::omemoclient::eph 120]]]
        ::test::omemoclient::settleClient
        set a [::test::omemoclient::ttlOfLast]
        c conn feed [::test::omemoclient::romeoSends "both" v2 \
            [list [::test::omemoclient::eph 0]] [list [::test::omemoclient::eph 240]]]
        ::test::omemoclient::settleClient
        list $a [::test::omemoclient::ttlOfLast]
    } -result {{inside 120 120} {both 240 240}}

test omemo-client-ephemeral-beside-is-dropped-when-one-is-inside \
    {the opened stanza of an OMEMO 2 message with a timer inside its envelope and another beside the ciphertext has the one inside alone} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers v2
        ::test::omemoclient::romeoLearnsJuliet v2
        ::test::omemoclient::romeoListed
        set n [c omemo decryptForwarded [::test::omemoclient::romeoSends "both" v2 \
            [list [::test::omemoclient::eph 0]] [list [::test::omemoclient::eph 240]]]]
        list [xsearch $n body -get body] [lmap e [xsearch $n ephemeral] { xsearch $e -get @timer }]
    } -result {both 240}

# The delta audit of 2026-10-27, D2: the MUC, MAM and catch-up paths hand
# Classify the wire form; a timer only inside a :2 envelope (XEP-0466
# section 5) is read once the message is opened, and wins over one beside.
test omemo-client-ephemeral-envelope-only-on-the-archive-path \
    {a sealed :2 message handed to Classify as the wire form (an archive page, a room) keeps a timer named only inside its envelope, and the envelope's wins over the outer one} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers v2
        ::test::omemoclient::romeoLearnsJuliet v2
        ::test::omemoclient::romeoListed
        set s1 [::test::omemoclient::romeoSends "archived" v2 {} \
            [list [::test::omemoclient::eph 180]]]
        set v1 [c message Classify $::test::omemoclient::ROMEO $s1 \
            [expr {[clock microseconds] - 2000000}] {mam-1 "" ""}]
        set a [list [dict get $v1 verdict] [dict get $v1 msg eph_ttl] \
            [c ephemeral get_timer -jid $::test::omemoclient::ROMEO]]
        set s2 [::test::omemoclient::romeoSends "both" v2 \
            [list [::test::omemoclient::eph 0]] [list [::test::omemoclient::eph 420]]]
        set v2 [c message Classify $::test::omemoclient::ROMEO $s2 \
            [expr {[clock microseconds] - 1000000}] {mam-2 "" ""}]
        list $a [dict get $v2 verdict] [dict get $v2 msg eph_ttl] \
            [c ephemeral get_timer -jid $::test::omemoclient::ROMEO]
    } -result {{new 180 180} new 420 420}

# Our sends under a timer: XEP-0466 section 5 puts the timer in the wrapper
# when there is one, so an OMEMO 2 message carries it inside its envelope
# alone, out of the server's sight; a 0.3 element's reader (alone or in a
# double envelope) has no envelope and still finds it beside the ciphertext.
# The negotiation goes the same way (issue #17): sealed under :2 (omemo
# encrypt_bodiless, an envelope holding the timer and no body), its clear copy
# beside for a 0.3 reader, in the clear where nobody reads :2.

# The <ephemeral/> timers among $nodes' children, in order.
proc ::test::omemoclient::timersIn {node} {
    lmap c [dict get $node children] {
        if {[dict get $c tag] ne "ephemeral" || [dict get $c ns] ne "urn:xmpp:ephemeral:0"} continue
        dict get $c attrs timer
    }
}
# The OMEMO versions of a stanza's elements, best first (envelopes.tcl
# StanzaProfiles).
proc ::test::omemoclient::StanzaProfilesOf {s} {
    set ps [lmap n [xsearch $s encrypted] {::xmpp::client::omemo::profileOf $n}]
    lmap p {v2 legacy} { if {$p ni $ps} continue; set p }
}
# Juliet's chat with romeo set to OMEMO and warmed, its timer $seconds.
proc ::test::omemoclient::timedChat {seconds} {
    variable ROMEO
    c omemo set_enabled -jid $ROMEO -value 1
    catch {c omemo encrypt_message $ROMEO warm-up}
    settleClient
    catch {c omemo encrypt_message $ROMEO warm-up}
    settleClient
    c conn clear
    c ephemeral set_timer -jid $ROMEO -seconds $seconds
    settleClient
}
# A bodiless negotiation from romeo under :2, the timer inside its envelope
# alone (what timedChat sends, as romeo writes it). Romeo is made a contact
# first: a stranger's negotiation is ignored (ephemeral.tcl).
proc ::test::omemoclient::romeoNegotiates {seconds} {
    variable JFULL; variable JBARE; variable ROMEO
    c roster StoreItem [j item -jid $ROMEO -subscription both]
    set pt [::tacky::core::xml::write [j envelope -ns urn:xmpp:sce:1 {
        j content { j ephemeral -ns urn:xmpp:ephemeral:0 -timer $seconds }
        j rpad -body abc
        j time -stamp [clock format [clock seconds] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
        j to -jid $JBARE
        j from -jid $ROMEO
    }]]
    set r [$::R encrypt v2 [list $JBARE] [encoding convertto utf-8 $pt]]
    if {[dict get $r status] ne "ok"} { error "romeo cannot encrypt: $r" }
    set n [incr ::test::omemoclient::seq]
    return [j message -from $ROMEO/garden -to $JFULL -type chat -id e$n {
        j origin-id -ns urn:xmpp:sid:0 -id e$n
        j #as-is [::xmpp::client::omemo::encToNode [dict get $r enc]]
        j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:omemo:2 -name OMEMO
        j store -ns urn:xmpp:hints
        j stanza-id -ns urn:xmpp:sid:0 -id sid-e$n -by $JBARE
    }]
}

test omemo-client-ephemeral-our-v2-send-has-the-timer-inside-alone \
    {a message we send under a timer to a peer whose devices are all on :2 carries <ephemeral/> inside its envelope and nothing of it beside the ciphertext; its row keeps the ttl} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers v2
        ::test::omemoclient::timedChat 600
        set s [::test::omemoclient::sendRomeo "sealed timer"]
        set content [::test::omemoclient::v2Content $s]
        list [::test::omemoclient::StanzaProfilesOf $s] [::test::omemoclient::timersIn $s] \
            [::test::omemoclient::timersIn $content] [xsearch $content body -get body] \
            [dict get [lindex [::test::omemoclient::said $::test::omemoclient::ROMEO] end] ttl]
    } -result {v2 {} 600 {sealed timer} 600}

test omemo-client-ephemeral-our-legacy-send-has-the-timer-beside \
    {a message we send under a timer to a peer on OMEMO 0.3 alone carries <ephemeral/> beside the ciphertext, which has no envelope} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers legacy
        ::test::omemoclient::timedChat 600
        set s [::test::omemoclient::sendRomeo "legacy timer"]
        list [::test::omemoclient::StanzaProfilesOf $s] [::test::omemoclient::timersIn $s] \
            [::test::omemoclient::readsAs $::R $s legacy]
    } -result {legacy 600 {legacy timer}}

test omemo-client-ephemeral-our-double-envelope-has-it-both-sides \
    {a double envelope (a device of romeo's on the 0.3 list alone) carries the timer inside the :2 envelope and beside the ciphertext for the 0.3 reader} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoDevice 4343
        ::test::omemoclient::romeoLists [list $::test::omemoclient::RDEV 4343] [list $::test::omemoclient::RDEV]
        ::test::omemoclient::timedChat 600
        set s [::test::omemoclient::sendRomeo "both ways"]
        set content [::test::omemoclient::v2Content $s]
        list [::test::omemoclient::StanzaProfilesOf $s] [::test::omemoclient::timersIn $s] \
            [::test::omemoclient::timersIn $content]
    } -result {{v2 legacy} 600 600}

test omemo-client-ephemeral-our-negotiation-is-sealed-under-v2 \
    {set_timer in a chat whose devices are all on :2 sends one message: the timer inside an envelope with no body, nothing of it beside the ciphertext, which has the XEP-0380 marker, the <store/> hint and the origin-id} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers v2
        ::test::omemoclient::timedChat 600
        set out [::test::omemoclient::toRomeo]
        set s [lindex $out 0]
        set content [::test::omemoclient::v2Content $s]
        list [llength $out] [::test::omemoclient::StanzaProfilesOf $s] \
            [lsort [lmap k [dict get $s children] { dict get $k tag }]] \
            [::test::omemoclient::timersIn $content] [llength [xsearch $content body]] \
            [xsearch $s encryption -ns urn:xmpp:eme:0 -get @namespace] \
            [expr {[xsearch $s origin-id -ns urn:xmpp:sid:0 -get @id] eq [xsearch $s -get @id]}] \
            [c ephemeral get_timer -jid $::test::omemoclient::ROMEO]
    } -result {1 v2 {encrypted encryption origin-id store} 600 0 urn:xmpp:omemo:2 1 600}

test omemo-client-ephemeral-our-negotiation-in-a-mixed-chat-has-it-both-sides \
    {set_timer in a chat with a device on the 0.3 list alone beside one on :2 seals the timer for the :2 device and has its clear copy beside the ciphertext, as a message there does; no 0.3 element, no XEP-0380 marker} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoDevice 4343
        ::test::omemoclient::romeoLists [list $::test::omemoclient::RDEV 4343] [list $::test::omemoclient::RDEV]
        ::test::omemoclient::timedChat 600
        set s [lindex [::test::omemoclient::toRomeo] 0]
        list [::test::omemoclient::StanzaProfilesOf $s] [::test::omemoclient::timersIn $s] \
            [::test::omemoclient::timersIn [::test::omemoclient::v2Content $s]] \
            [llength [xsearch $s encryption -ns urn:xmpp:eme:0]] [llength [xsearch $s body]]
    } -result {v2 600 600 0 0}

# The account's archive read to its end, $results in it: a timer waiting
# for keys waits for that too.
proc ::test::omemoclient::caughtUp {{results {}}} {
    set ::_client c
    tacky_mam_answer [tacky_account_query] $results true ::c
}
# A set_timer to romeo of $seconds whose keys never came before this run
# ended, then a new one's stream, what it left read from the store again;
# the archive's answer is $results. {written before the answer, written
# after}.
proc ::test::omemoclient::timerOverRestart {seconds results} {
    variable ROMEO
    up
    caughtUp
    romeoOffers v2
    c omemo set_enabled -jid $ROMEO -value 1
    set ::test::omemoclient::timerId [c ephemeral set_timer -jid $ROMEO -seconds $seconds]
    set [c.ephemeral info vars Held] {}
    settleClient
    c OnDisconnect gone
    c conn clear
    c.ephemeral ReadHeld
    c conn fire_ready 0
    settleClient
    set before [llength [toRomeo]]
    caughtUp $results
    settleClient
    return [list $before [toRomeo]]
}

test omemo-client-ephemeral-our-negotiation-waits-for-the-keys \
    {set_timer before romeo's keys are fetched sends nothing in the clear: the timer holds here at once, the last one set goes sealed when the keys come, once} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::caughtUp
        ::test::omemoclient::romeoOffers v2
        c omemo set_enabled -jid $::test::omemoclient::ROMEO -value 1
        c conn clear
        c ephemeral set_timer -jid $::test::omemoclient::ROMEO -seconds 300
        set id [c ephemeral set_timer -jid $::test::omemoclient::ROMEO -seconds 600]
        set before [list [llength [::test::omemoclient::toRomeo]] \
            [c ephemeral get_timer -jid $::test::omemoclient::ROMEO]]
        ::test::omemoclient::settleClient
        set out [::test::omemoclient::toRomeo]
        set s [lindex $out 0]
        list $before [llength $out] [expr {[xsearch $s -get @id] eq $id}] \
            [::test::omemoclient::timersIn $s] [::test::omemoclient::timersIn [::test::omemoclient::v2Content $s]]
    } -result {{0 600} 1 1 {} 600}

test omemo-client-ephemeral-a-waiting-negotiation-survives-a-restart \
    {a set_timer still waiting for romeo's keys when the client goes is sent, sealed and under its id, by the next one once the archive is read; it is then forgotten} \
    {*}$::test::omemoclient::common -body {
        lassign [::test::omemoclient::timerOverRestart 600 {}] before out
        set s [lindex $out 0]
        list $before [llength $out] [expr {[xsearch $s -get @id] eq $::test::omemoclient::timerId}] \
            [::test::omemoclient::timersIn $s] \
            [::test::omemoclient::timersIn [::test::omemoclient::v2Content $s]] \
            [[c store] module_prefix [c account_id] ephemeral held:]
    } -result {0 1 1 {} 600 {}}

test omemo-client-ephemeral-a-waiting-negotiation-overtaken-in-the-archive-is-not-sent \
    {our other device set another timer while this one was away with its own still waiting: the archive says so first, and the older one is dropped, never sent over it} \
    {*}$::test::omemoclient::common -body {
        set newer [j result -ns urn:xmpp:mam:2 -id arc-eph {
            j forwarded -ns urn:xmpp:forward:0 {
                j delay -ns urn:xmpp:delay -stamp [clock format [expr {[clock seconds] + 5}] \
                    -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
                j message -type chat -id eph-other -from $::test::omemoclient::JBARE/phone \
                        -to $::test::omemoclient::ROMEO {
                    j ephemeral -ns urn:xmpp:ephemeral:0 -timer 60
                    j store -ns urn:xmpp:hints
                }
            }
        }]
        lassign [::test::omemoclient::timerOverRestart 600 [list $newer]] before out
        list $before [llength $out] [c ephemeral get_timer -jid $::test::omemoclient::ROMEO] \
            [[c store] module_prefix [c account_id] ephemeral held:]
    } -result {0 0 60 {}}

test omemo-client-ephemeral-a-negotiation-nobody-can-read-is-refused \
    {set_timer where the encryption can reach nobody is an error, sends nothing in the clear and sets nothing; one that waited for keys and then finds nobody puts the timer back} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::caughtUp
        ::test::omemoclient::romeoOffers v2
        ::test::omemoclient::timedChat 600
        c conn clear
        mock_rename ::tacky_omemo encrypt_bodiless encrypt_bodiless.real
        mock_proc ::tacky_omemo encrypt_bodiless {args} {
            return -code error -errorcode $::test::omemoclient::sealCode "no key"
        }
        try {
            set ::test::omemoclient::sealCode {TACKY_OMEMO_TERMINAL UNTRUSTED}
            set code [catch {c ephemeral set_timer -jid $::test::omemoclient::ROMEO -seconds 60} err]
            set out [list $code $err [c ephemeral get_timer -jid $::test::omemoclient::ROMEO]]
            set ::test::omemoclient::sealCode TACKY_OMEMO_NOT_READY
            c ephemeral set_timer -jid $::test::omemoclient::ROMEO -seconds 60
            lappend out [c ephemeral get_timer -jid $::test::omemoclient::ROMEO]
            set ::test::omemoclient::sealCode {TACKY_OMEMO_TERMINAL UNTRUSTED}
            c ephemeral FlushHeld
            lappend out [c ephemeral get_timer -jid $::test::omemoclient::ROMEO] \
                [llength [::test::omemoclient::toRomeo]]
        } finally {
            mock_rename ::tacky_omemo encrypt_bodiless {}
            mock_rename ::tacky_omemo encrypt_bodiless.real encrypt_bodiless
        }
        set out
    } -result {1 {no key} 600 60 600 0}

test omemo-client-encrypt-bodiless-seals-the-timer-alone \
    {omemo encrypt_bodiless for a chat whose devices are all on :2 gives a :2 element whose envelope holds the timer and no body} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers v2
        ::test::omemoclient::timedChat 0
        set e [c omemo encrypt_bodiless $::test::omemoclient::ROMEO [list [::ephemeral::node 600]]]
        set s [j message -to $::test::omemoclient::ROMEO { j #as-is $e }]
        set content [::test::omemoclient::v2Content $s]
        list [::test::omemoclient::StanzaProfilesOf $s] \
            [::test::omemoclient::timersIn $content] [llength [xsearch $content body]]
    } -result {v2 600 0}

test omemo-client-encrypt-bodiless-waits-for-the-keys \
    {omemo encrypt_bodiless before romeo's keys are fetched raises not-ready, and seals once they come} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers v2
        c omemo set_enabled -jid $::test::omemoclient::ROMEO -value 1
        set node [::ephemeral::node 300]
        catch {c omemo encrypt_bodiless $::test::omemoclient::ROMEO [list $node]} - opts
        ::test::omemoclient::settleClient
        set e [c omemo encrypt_bodiless $::test::omemoclient::ROMEO [list $node]]
        set s [j message -to $::test::omemoclient::ROMEO { j #as-is $e }]
        list [lindex [dict getdef $opts -errorcode {}] 0] \
            [::test::omemoclient::timersIn [::test::omemoclient::v2Content $s]]
    } -result {TACKY_OMEMO_NOT_READY 300}

test omemo-client-encrypt-bodiless-is-empty-for-a-legacy-peer \
    {omemo encrypt_bodiless for a chat with a device on 0.3 gives nothing: that device has no envelope to read it from} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers legacy
        ::test::omemoclient::timedChat 0
        c omemo encrypt_bodiless $::test::omemoclient::ROMEO [list [::ephemeral::node 600]]
    } -result {}

test omemo-client-ephemeral-negotiation-in-the-clear-for-a-legacy-peer \
    {set_timer in an OMEMO chat none of whose devices is on :2 sends the negotiation as before: the timer in the clear, nothing encrypted} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers legacy
        ::test::omemoclient::timedChat 600
        set s [lindex [::test::omemoclient::toRomeo] 0]
        list [::test::omemoclient::StanzaProfilesOf $s] [::test::omemoclient::timersIn $s] \
            [llength [xsearch $s body]]
    } -result {{} 600 0}

test omemo-client-ephemeral-a-sealed-negotiation-is-applied \
    {romeo's negotiation under :2, the timer in a bodiless envelope, sets the chat's timer with its notice, and stores no message} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers v2
        ::test::omemoclient::romeoLearnsJuliet v2
        ::test::omemoclient::romeoListed
        c conn feed [::test::omemoclient::romeoNegotiates 900]
        ::test::omemoclient::settleClient
        list [c ephemeral get_timer -jid $::test::omemoclient::ROMEO] \
            [llength [::test::omemoclient::romeoRows]] \
            [lmap m [::test::omemoclient::latest $::test::omemoclient::ROMEO] {
                dict getdef $m content type ""}]
    } -result {900 0 ephemeral_timer}

test omemo-client-ephemeral-a-sealed-negotiation-from-the-archive-is-applied \
    {the same negotiation handed to Classify as the wire form (an archive page) sets the timer and is dropped, not stored} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers v2
        ::test::omemoclient::romeoLearnsJuliet v2
        ::test::omemoclient::romeoListed
        set v [c message Classify $::test::omemoclient::ROMEO [::test::omemoclient::romeoNegotiates 450] \
            [expr {[clock microseconds] - 1000000}] {mam-e1 "" ""}]
        list [dict get $v verdict] [c ephemeral get_timer -jid $::test::omemoclient::ROMEO]
    } -result {drop 450}

# The archive's answer to the last MAM query the client wrote: $results
# (result nodes), then a <fin/>, complete or not.
proc ::test::omemoclient::mamAnswer {results complete} {
    tacky_mam_answer [tacky_mam_last c] $results $complete c
}

# The link drops and comes back: the next session's run asks the newest
# page first (the peek, read ahead of its turn), answered with $results;
# its walk is asked next and not yet answered.
proc ::test::omemoclient::peekPage {results} {
    c conn fire_interrupted "connection reset"
    c conn fire_ready 0
    mamAnswer $results false
}

# Romeo's row of the archive id $sid, {} when none.
proc ::test::omemoclient::romeoRowOf {sid} {
    foreach m [romeoRows] {
        if {[dict get $m server_id] eq $sid} { return $m }
    }
    return {}
}

test omemo-client-peek-seals-a-key-exchange-repeat-past-the-bound {a session built by one live message of romeo's that juliet never answered, then romeo's key-exchange repeats past the ratchet's bound in the archive, a chat state beside each as a sender writes it: the peek's reading of the newest is a sealed placeholder, stored as a row, not dropped as a bodyless chat state} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers legacy
        ::test::omemoclient::romeoLearnsJuliet legacy
        c conn feed [::test::omemoclient::romeoSends hello]
        ::test::omemoclient::settleClient
        set active [j active -ns http://jabber.org/protocol/chatstates]
        set msgs {}
        for {set i 1} {$i <= 1200} {incr i} {
            lappend msgs [::test::omemoclient::romeoSends "m$i" legacy [list $active]]
        }
        set last [lindex $msgs 1199]
        set rn [j result -ns urn:xmpp:mam:2 -id probe-1200 {
            j forwarded -ns urn:xmpp:forward:0 {
                j delay -ns urn:xmpp:delay -stamp [clock format [tacky::clock seconds] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
                j #as-is $last
            }
        }]
        ::test::omemoclient::peekPage [list $rn]
        list [dict getdef [::test::omemoclient::romeoRowOf probe-1200] unreadable -] \
            [llength [c message messagestore sealedRows $::test::omemoclient::ROMEO]]
    } -result {sealed 1}

test omemo-client-an-archived-message-of-a-device-newer-than-the-list-waits {romeo wrote from a device he added after juliet read his list, and a page of the archive brings it: it waits, and is read once the list names the device; one whose fresh list does not name it is read and marked} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers legacy
        ::test::omemoclient::sendRomeo hello
        set out {}
        foreach {dev lists sid} {5151 {4242 5151} w-1 5252 {4242 5151} w-2} {
            set h [::test::omemoclient::romeoDevice $dev]
            ::test::omemoclient::learnJuliet $h legacy
            set r [$h encrypt legacy [list $::test::omemoclient::JBARE] "from $dev"]
            ::test::omemoclient::romeoLists $lists {}
            set [c.omemo.listing info vars InboundListAt] {}
            set rn [j result -ns urn:xmpp:mam:2 -id $sid {
                j forwarded -ns urn:xmpp:forward:0 {
                    j delay -ns urn:xmpp:delay -stamp [clock format [tacky::clock seconds] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
                    j message -from $::test::omemoclient::ROMEO/garden -to $::test::omemoclient::JBARE -type chat -id i$sid {
                        j #as-is [::xmpp::client::omemo::encToNode [dict get $r enc]]
                        j body -body fallback
                    }
                }
            }]
            c message messagestore store [lindex [c message IngestMamBatch $::test::omemoclient::ROMEO \
                [dict create messages [list $rn]]] 1]
            lappend out [dict get [::test::omemoclient::romeoRowOf $sid] unreadable]
            ::test::omemoclient::settleClient
            set row [::test::omemoclient::romeoRowOf $sid]
            lappend out [dict get $row unreadable] [dict get $row body] [string match claimed:* [dict get $row sender_fp]]
        }
        set out
    } -result {sealed {} {from 5151} 0 sealed {} {from 5252} 1}

# ---- link previews under OMEMO ------------------------------------------------
#
# A preview of ours (linkpreview.tcl, `link_previews` `always`) rides inside an
# OMEMO 2 envelope and nowhere else, so its page is fetched only for a send
# whose recipients get one: never under OMEMO 0.3 alone, the chat's mode or
# the peer's devices making it so, nor while the chat's keys are still to
# come. Fetching tells the site our address, for a preview that would go
# nowhere. Every fetch is recorded in ::lp_fetched.

set ::lp_fetched {}
proc ::test::omemoclient::lpFetch {url max ms path command} {
    lappend ::lp_fetched $url
    set ch [open $path wb]
    puts -nonewline $ch "<html><head><meta property=\"og:title\" content=\"Seen\"></head></html>"
    close $ch
    after 0 [list {*}$command [dict create status ok code 200 url $url]]
}

# The installation setting is the owner's, which the suite's client is
# given for it (the fixture's `tacky`).
proc ::test::omemoclient::lpSetup {} {
    set ::lp_fetched {}
    c configure -owner tacky
    tacky setting set -key link_previews -value always
    c linkmeta configure -fetchcmd ::test::omemoclient::lpFetch
}

# The titles of the previews romeo's device $dev reads inside the :2
# element of stanza $s, or "no v2 element".
proc ::test::omemoclient::lpInside {s dev} {
    variable JBARE
    foreach e [xsearch $s encrypted] {
        if {[::xmpp::client::omemo::profileOf $e] ne "v2"} continue
        set d [[handleOf $dev] decrypt $JBARE [::xmpp::client::omemo::encFromNode $e]]
        if {[dict get $d status] ne "ok"} { return [dict get $d status] }
        set env [::tacky::core::xml::parse [encoding convertfrom utf-8 [dict get $d plaintext]]]
        return [lmap m [linkmeta::parse [lindex [xsearch $env content] 0]] {dict get $m title}]
    }
    return "no v2 element"
}

foreach {::name ::legacy ::v2 ::mode ::fetched ::inside} {
    v2-only            {}          {4242}  auto    1 Seen
    legacy-only        {4242}      {}      auto    0 {no v2 element}
    mixed              {4242 4343} {4242}  auto    1 Seen
    mixed-mode-legacy  {4242 4343} {4242}  legacy  0 {no v2 element}
} {
    test omemo-client-link-preview-fetched-only-when-it-can-ride-$::name \
        "under link_previews always a send to a peer whose devices are $::name (mode $::mode) fetches its link only when the :2 envelope reaches the peer, and the preview is inside it" \
        {*}$::test::omemoclient::common -body {
            ::test::omemoclient::up
            ::test::omemoclient::romeoDevice 4343
            ::test::omemoclient::romeoLists $::legacy $::v2
            ::test::omemoclient::learnJuliet $::R v2
            ::test::omemoclient::lpSetup
            c omemo set_mode -jid $::test::omemoclient::ROMEO -mode $::mode
            set s [::test::omemoclient::sendRomeo "look https://ex.example/p here"]
            list [llength $::lp_fetched] [expr {$s ne ""}] \
                [::test::omemoclient::lpInside $s $::test::omemoclient::RDEV] \
                [llength [xsearch $s Description -ns http://www.w3.org/1999/02/22-rdf-syntax-ns#]]
        } -result [list $::fetched 1 $::inside 0]
}
unset ::name ::legacy ::v2 ::mode ::fetched ::inside

test omemo-client-link-preview-not-fetched-before-the-keys {a send under OMEMO while the peer's lists are still to come fetches no page, then or once they come} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoLists {} [list $::test::omemoclient::RDEV]
        ::test::omemoclient::lpSetup
        c omemo set_enabled -jid $::test::omemoclient::ROMEO -value 1
        c conn clear
        c message send -chat $::test::omemoclient::ROMEO -body "look https://ex.example/p"
        set parked [list [llength [::test::omemoclient::toRomeo]] $::lp_fetched]
        ::test::omemoclient::settleClient
        set sent [::test::omemoclient::toRomeo]
        list $parked [llength $sent] [lmap e [::test::omemoclient::shape [lindex $sent 0]] {lindex $e 0}] \
            $::lp_fetched
    } -result {{0 {}} 1 v2 {}}

test omemo-client-link-preview-in-the-clear-is-fetched {a send in the clear under link_previews always fetches its link and carries the preview} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::lpSetup
        c omemo set_enabled -jid $::test::omemoclient::ROMEO -value 0
        c conn clear
        c message send -chat $::test::omemoclient::ROMEO -body "look https://ex.example/p"
        ::test::omemoclient::settleClient
        set s [lindex [::test::omemoclient::toRomeo] 0]
        list $::lp_fetched [lmap m [linkmeta::parse $s] {dict get $m title}]
    } -result {https://ex.example/p Seen}

# The chat with oneself: our other devices are its recipients.
foreach {::name ::p ::fetched} {
    other-device-on-v2      v2      1
    other-device-on-legacy  legacy  0
} {
    test omemo-client-link-preview-note-to-self-$::name \
        "a note to self under OMEMO fetches its link only when our other device gets the :2 envelope ($::name)" \
        {*}$::test::omemoclient::common -body {
            ::test::omemoclient::up
            set me [c omemo device_id]
            set J2 [omemo_peer $::test::omemoclient::JBARE 777]
            foreach q {legacy v2} {
                set devs [expr {$q eq $::p ? [list $me 777] : [list $me]}]
                srv put $::test::omemoclient::JBARE [::xmpp::client::omemo::devicesNode $q] current \
                    [::xmpp::client::omemo::deviceListToNode $q $devs]
                c omemo FetchDevicelist $::test::omemoclient::JBARE $q [list apply {args {}}]
            }
            srv put $::test::omemoclient::JBARE [::xmpp::client::omemo::bundlesNode $::p 777] \
                [expr {$::p eq "v2" ? 777 : "current"}] \
                [::xmpp::client::omemo::bundleToNode [$J2 bundle $::p]]
            ::test::omemoclient::settleClient
            ::test::omemoclient::lpSetup
            c omemo set_enabled -jid $::test::omemoclient::JBARE -value 1
            catch {c omemo encrypt_message $::test::omemoclient::JBARE warm-up}
            ::test::omemoclient::settleClient
            set ::lp_fetched {}
            c message send -chat $::test::omemoclient::JBARE -body "note https://ex.example/n"
            ::test::omemoclient::settleClient
            $J2 destroy
            llength $::lp_fetched
        } -result $::fetched
}
unset ::name ::p ::fetched

# ---- the stored record names the profile the wire used (interop#9 M27) ------

# The XEP-0380 namespace of the readable record of the last row to romeo.
proc ::test::omemoclient::recordEme {} {
    set row [lindex [::test::omemoclient::romeoRows] end]
    regexp {<encryption xmlns='urn:xmpp:eme:0' namespace='([^']*)'} [dict get $row raw_xml] -> ns
    return $ns
}

test omemo-client-record-names-omemo-2 {a message that went out as an OMEMO 2 envelope alone is stored with the XEP-0380 marker of OMEMO 2, the namespace the wire carried, not 0.3's (interop#9 M27)} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers v2
        set s [::test::omemoclient::sendRomeo "wherefore"]
        list [xsearch $s encryption -ns urn:xmpp:eme:0 -get @namespace] [::test::omemoclient::recordEme]
    } -result {urn:xmpp:omemo:2 urn:xmpp:omemo:2}

test omemo-client-record-names-omemo-0.3 {a message that went out under OMEMO 0.3 is stored with 0.3's marker, as on the wire (interop#9 M27)} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers legacy
        set s [::test::omemoclient::sendRomeo "wherefore"]
        list [xsearch $s encryption -ns urn:xmpp:eme:0 -get @namespace] [::test::omemoclient::recordEme]
    } -result {eu.siacs.conversations.axolotl eu.siacs.conversations.axolotl}

# ---- the stored record is what was sealed (interop#9 C41) --------------------
#
# The readable record of an own OMEMO send is the wire stanza with its
# ciphertext opened: the body and what the OMEMO 2 envelope sealed in place of
# the <encrypted/> elements, everything beside them as it went, and no
# fallback body. Before, it was a build of its own in the clear, which showed a
# file as SIMS with an aesgcm:// url-data where the envelope carried the
# XEP-0448 share, and none of the hints the wire carried.

# A node in a form two builds compare by: written inside a jabber:client
# wrapper and parsed back, so a node built here and one parsed off the wire
# or out of an envelope read the same.
proc ::test::omemoclient::canon {node} {
    set w [::tacky::core::xml::parse "<w xmlns='jabber:client'>[::tacky::core::xml::write $node]</w>"]
    ::tacky::core::xml::write [lindex [dict get $w children] 0]
}
# The children of the last stored row to romeo's record, canonical and sorted.
proc ::test::omemoclient::recordKids {} {
    set row [lindex [::test::omemoclient::romeoRows] end]
    set w [::tacky::core::xml::parse "<w xmlns='jabber:client'>[dict get $row raw_xml]</w>"]
    lsort [lmap c [dict get [lindex [dict get $w children] 0] children] { canon $c }]
}
# What a reader of $s has of it, canonical and sorted: every node beside the
# ciphertext but the <encrypted/> elements and the XEP-0384 fallback body,
# and, when an OMEMO 2 element went out, its envelope's <content/> as romeo
# opens it -- or, for 0.3, the body it sealed ($text).
proc ::test::omemoclient::wireKids {s text} {
    set out {}
    foreach c [dict get $s children] {
        if {[dict get $c tag] in {encrypted body}} continue
        lappend out [canon $c]
    }
    set content [v2Content $s]
    if {$content ne ""} {
        foreach c [dict get $content children] { lappend out [canon $c] }
    } else {
        lappend out [canon [j body -ns jabber:client -body $text]]
    }
    lsort $out
}
# Send a file by its aesgcm:// url to romeo on profile $p; the stanza.
proc ::test::omemoclient::sendFileRomeo {p url} {
    variable ROMEO
    up
    romeoOffers $p
    c omemo set_enabled -jid $ROMEO -value 1
    catch {c omemo encrypt_message $ROMEO warm-up}
    settleClient
    catch {c omemo encrypt_message $ROMEO warm-up}
    settleClient
    c conn clear
    c message send_file -chat $ROMEO -url $url -name pic.png -size 1234 -mime image/png
    settleClient
    lindex [toRomeo] end
}
set ::test::omemoclient::FILEURL [aesgcm_url https://up.example/GET/pic.png \
    [string repeat \x0a 12] [string repeat \x1b 32]]

foreach ::p {v2 legacy} {
    test omemo-client-record-of-a-file-is-what-was-sealed-$::p \
        "the stored record of a file sent under OMEMO ($::p) is the wire stanza opened: every node of it is on the wire beside the ciphertext or inside the envelope, and every node a reader has is in it (interop#9 C41)" \
        {*}$::test::omemoclient::common -body {
            set url $::test::omemoclient::FILEURL
            set s [::test::omemoclient::sendFileRomeo $::p $url]
            set rec [::test::omemoclient::recordKids]
            set raw [dict get [lindex [::test::omemoclient::romeoRows] end] raw_xml]
            list [expr {$rec eq [::test::omemoclient::wireKids $s $url]}] \
                [expr {[string first "urn:xmpp:esfs:0" $raw] >= 0}] \
                [regexp {url-data[^>]*target='aesgcm://} $raw] \
                [expr {[string first "I sent you an OMEMO encrypted message" $raw] >= 0}]
        } -result [expr {$::p eq "v2" ? {1 1 0 0} : {1 0 0 0}}]

    test omemo-client-record-of-a-text-is-what-was-sealed-$::p \
        "the stored record of a text sent under OMEMO ($::p) is the wire stanza opened (interop#9 C41)" \
        {*}$::test::omemoclient::common -body {
            ::test::omemoclient::up
            ::test::omemoclient::romeoOffers $::p
            set s [::test::omemoclient::sendRomeo "wherefore art thou"]
            expr {[::test::omemoclient::recordKids] eq [::test::omemoclient::wireKids $s "wherefore art thou"]}
        } -result 1
}
unset ::p

test omemo-client-record-of-a-sealed-sticker {the stored record of a sticker sent under OMEMO 2 is the wire stanza opened, in the shape hosts read: a plain <body> with the aesgcm:// url, the share's and the sticker's XEP-0428 fallbacks, the <sticker/>, no OOB and no fallback body (interop#9 C41)} \
    {*}$::test::omemoclient::common -body {
        set s [::test::omemoclient::sendSticker v2]
        set raw [dict get [lindex [::test::omemoclient::romeoRows] end] raw_xml]
        set rawBody ""
        regexp {<body>([^<]*)</body>} $raw -> rawBody
        list [expr {[::test::omemoclient::recordKids] eq [::test::omemoclient::wireKids $s ""]}] \
            [expr {$rawBody eq $::test::omemoclient::AESGCM}] \
            [regexp -all -inline {for='urn:xmpp:[a-z]+:0'} $raw] \
            [regexp {<sticker } $raw] [string match *jabber:x:oob* $raw] \
            [expr {[string first "I sent you an OMEMO encrypted message" $raw] >= 0}]
    } -result {1 1 {for='urn:xmpp:sfs:0' for='urn:xmpp:stickers:0'} 1 0 0}

# ---- a retraction in an OMEMO 2 chat (interop#9 S14) --------------------------

# Send "mango" to romeo, then retract it; the retraction's stanza.
proc ::test::omemoclient::retractRomeo {} {
    variable ROMEO
    ::test::omemoclient::sendRomeo "mango"
    set ts [dict get [lindex [::test::omemoclient::romeoRows] end] timestamp]
    c conn clear
    c message retract -chat $ROMEO -id [row_id_of c $ROMEO $ts]
    settleClient
    set out ""
    foreach s [c conn get_written] {
        if {[dict get $s tag] eq "message" && [xsearch $s -get @to] eq $ROMEO} { set out $s }
    }
    return $out
}
# The tags of a node's children, in order.
proc ::test::omemoclient::tags {node} {
    if {$node eq ""} { return {} }
    lmap c [dict get $node children] { dict get $c tag }
}

test omemo-client-retraction-rides-inside-the-v2-envelope {in a chat on OMEMO 2 a retraction goes as an OMEMO 2 envelope holding the <retract/>, its fallback body and <fallback/>; beside it only the server's elements and the bare <retract/> the server's archive deletes the original by, no body in the clear (interop#9 S14)} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers v2
        set s [::test::omemoclient::retractRomeo]
        set target [dict get [lindex [::test::omemoclient::romeoRows] end] origin_id]
        set content [::test::omemoclient::v2Content $s]
        list [::test::omemoclient::shape $s] [::test::omemoclient::tags $s] \
            [expr {[xsearch $s retract -ns urn:xmpp:message-retract:1 -get @id] eq $target}] \
            [llength [dict get [lindex [xsearch $s retract] 0] children]] \
            [xsearch $s encryption -ns urn:xmpp:eme:0 -get @namespace] \
            [::test::omemoclient::tags $content] \
            [expr {[xsearch $content retract -ns urn:xmpp:message-retract:1 -get @id] eq $target}] \
            [xsearch $content body -get body] [xsearch $content fallback -get @for]
    } -result [list [list [list v2 [list $::test::omemoclient::RDEV]]] \
        {origin-id encrypted retract encryption store} 1 0 urn:xmpp:omemo:2 \
        {retract body fallback} 1 {This message was retracted.} urn:xmpp:message-retract:1]

test omemo-client-retraction-to-omemo-0.3-goes-as-a-correction-does {to a peer on OMEMO 0.3, which has no envelope, a retraction goes as a correction does there: its fallback body sealed under 0.3, the <retract/> and its <fallback/> beside the ciphertext, XEP-0384's fallback body and the 0.3 marker; the clear retraction Conversations and Monocles refused, its encryption not the message's (issue 75)} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers legacy
        set s [::test::omemoclient::retractRomeo]
        set target [dict get [lindex [::test::omemoclient::romeoRows] end] origin_id]
        list [::test::omemoclient::shape $s] [::test::omemoclient::tags $s] \
            [expr {[xsearch $s retract -ns urn:xmpp:message-retract:1 -get @id] eq $target}] \
            [xsearch $s fallback -ns urn:xmpp:fallback:0 -get @for] \
            [expr {[xsearch $s body -get body] eq $::xmpp::client::omemo::FALLBACK_BODY}] \
            [xsearch $s encryption -ns urn:xmpp:eme:0 -get @namespace] \
            [::test::omemoclient::readsAs $::R $s legacy]
    } -result [list [list [list legacy [list $::test::omemoclient::RDEV]]] \
        {origin-id encrypted retract body fallback encryption store} 1 \
        urn:xmpp:message-retract:1 1 eu.siacs.conversations.axolotl {This message was retracted.}]

# The user's ruling of 2026-11-10 (interop#25 S14): whether a retraction can
# go sealed is the peer side's to decide. Our own other device on 0.3 alone
# (aim's stale Gajim device in the VM runs) is left out of the envelope and
# applies the bare <retract/> beside it, which a carbon brings it; before,
# it sent the whole retraction in the clear, fallback body and all.
test omemo-client-retraction-sealed-past-our-own-0.3-device {in a chat on OMEMO 2 a retraction goes sealed even when our own other device is on 0.3 alone: that device is left out of the envelope, and the bare <retract/> beside it, which reaches it by carbon, is its copy; no body in the clear (interop#25 S14)} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        set me [c omemo device_id]
        set J2 [omemo_peer $::test::omemoclient::JBARE 777]
        srv put $::test::omemoclient::JBARE [::xmpp::client::omemo::devicesNode legacy] current \
            [::xmpp::client::omemo::deviceListToNode legacy [list $me 777]]
        srv put $::test::omemoclient::JBARE [::xmpp::client::omemo::bundlesNode legacy 777] current \
            [::xmpp::client::omemo::bundleToNode [$J2 bundle legacy]]
        srv put $::test::omemoclient::JBARE [::xmpp::client::omemo::devicesNode v2] current \
            [::xmpp::client::omemo::deviceListToNode v2 [list $me]]
        foreach q {legacy v2} {
            c omemo FetchDevicelist $::test::omemoclient::JBARE $q [list apply {args {}}]
        }
        ::test::omemoclient::settleClient
        ::test::omemoclient::romeoOffers v2
        set s [::test::omemoclient::retractRomeo]
        set target [dict get [lindex [::test::omemoclient::romeoRows] end] origin_id]
        $J2 destroy
        list [::test::omemoclient::shape $s] [::test::omemoclient::tags $s] \
            [expr {[xsearch $s retract -ns urn:xmpp:message-retract:1 -get @id] eq $target}] \
            [::test::omemoclient::tags [::test::omemoclient::v2Content $s]]
    } -result [list [list [list v2 [list $::test::omemoclient::RDEV]]] \
        {origin-id encrypted retract encryption store} 1 {retract body fallback}]

test omemo-client-retraction-double-envelope-past-our-own-0.3-device-without-the-hint {with retract_hint "0" no bare <retract/> would reach our own 0.3-only device, so the retraction goes in a double envelope as a correction does: the :2 element holds it all, the 0.3 one its fallback body, with the <retract/> and <fallback/> beside them for that device, no clear retraction (issue 75; interop#25 S14)} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        c setting set -key retract_hint -value 0
        set me [c omemo device_id]
        set J2 [omemo_peer $::test::omemoclient::JBARE 777]
        srv put $::test::omemoclient::JBARE [::xmpp::client::omemo::devicesNode legacy] current \
            [::xmpp::client::omemo::deviceListToNode legacy [list $me 777]]
        srv put $::test::omemoclient::JBARE [::xmpp::client::omemo::bundlesNode legacy 777] current \
            [::xmpp::client::omemo::bundleToNode [$J2 bundle legacy]]
        srv put $::test::omemoclient::JBARE [::xmpp::client::omemo::devicesNode v2] current \
            [::xmpp::client::omemo::deviceListToNode v2 [list $me]]
        foreach q {legacy v2} {
            c omemo FetchDevicelist $::test::omemoclient::JBARE $q [list apply {args {}}]
        }
        ::test::omemoclient::settleClient
        ::test::omemoclient::romeoOffers v2
        set s [::test::omemoclient::retractRomeo]
        set out [list [::test::omemoclient::shape $s] [::test::omemoclient::tags $s] \
            [::test::omemoclient::readsAs $J2 $s legacy] \
            [::test::omemoclient::tags [::test::omemoclient::v2Content $s]] \
            [xsearch $s encryption -ns urn:xmpp:eme:0 -get @namespace]]
        $J2 destroy
        set out
    } -result [list [list [list legacy 777] [list v2 [list $::test::omemoclient::RDEV]]] \
        {origin-id encrypted encrypted retract body fallback encryption store} \
        {This message was retracted.} {body retract fallback} urn:xmpp:omemo:2]

test omemo-client-retraction-double-envelope-for-a-peer-0.3-device {a peer's device on 0.3 alone beside his :2 one gets the retraction as a correction goes to him: a double envelope, the :2 element holding it all, the 0.3 one its fallback body, the <retract/> and <fallback/> beside them; only our own 0.3 devices are left out of the :2-only choice (issue 75; interop#25 S14)} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoDevice 4343
        ::test::omemoclient::romeoLists [list $::test::omemoclient::RDEV 4343] [list $::test::omemoclient::RDEV]
        set s [::test::omemoclient::retractRomeo]
        list [::test::omemoclient::shape $s] [::test::omemoclient::tags $s] \
            [::test::omemoclient::readsAs $::test::omemoclient::RH(4343) $s legacy] \
            [::test::omemoclient::tags [::test::omemoclient::v2Content $s]]
    } -result [list [list [list legacy 4343] [list v2 [list $::test::omemoclient::RDEV]]] \
        {origin-id encrypted encrypted retract body fallback encryption store} \
        {This message was retracted.} {body retract fallback}]

test omemo-client-reads-a-retraction-inside-the-v2-envelope {a retraction romeo sends inside an OMEMO 2 envelope retracts his message and makes no row of its fallback body (interop#9 S14)} \
    {*}$::test::omemoclient::common -body {
        set first [::test::omemoclient::romeoUpAndSends v2 "mango"]
        c conn feed [::test::omemoclient::romeoSends "This message was retracted." v2 {} [list \
            [j retract -ns urn:xmpp:message-retract:1 -id [xsearch $first -get @id]] \
            [j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:message-retract:1]]]
        ::test::omemoclient::settleClient
        lmap r [::test::omemoclient::romeoRows] { list [dict get $r retracted] [dict get $r encryption] }
    } -result {{1 omemo}}

# ---- a clear retraction of a sealed message (since 1.4.0) ---------------------
#
# A message read under OMEMO 2 goes only for a retraction its sender sealed
# too: a <retract/> in the clear is the server's to forge. Kaidan holds
# OMEMO 2 messages to this; Dino, Gajim and Monal send their retractions
# in the clear, which a message read under 0.3 still takes.

# Romeo's retraction of $id in the clear, as Dino or Gajim sends one.
proc ::test::omemoclient::clearRetract {id} {
    variable JFULL; variable ROMEO
    j message -from $ROMEO/garden -to $JFULL -type chat -id cr[incr ::test::omemoclient::seq] {
        j retract -ns urn:xmpp:message-retract:1 -id $id
        j body -body "This message was retracted."
        j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:message-retract:1
        j store -ns urn:xmpp:hints
    }
}

test omemo-client-a-clear-retraction-of-a-v2-message-is-refused {a <retract/> in the clear naming a message romeo sent under OMEMO 2 retracts nothing and makes no row of its fallback text} \
    {*}$::test::omemoclient::common -body {
        set first [::test::omemoclient::romeoUpAndSends v2 "mango"]
        c conn feed [::test::omemoclient::clearRetract [xsearch $first -get @id]]
        ::test::omemoclient::settleClient
        lmap r [::test::omemoclient::romeoRows] { list [dict get $r body] [dict get $r retracted] }
    } -result {{mango 0}}

test omemo-client-a-clear-retraction-of-a-0.3-message-is-taken {a <retract/> in the clear naming a message romeo sent under 0.3, as Dino, Gajim and Monal send one, retracts it: 0.3 seals no <retract/>, so the clear one proves no less} \
    {*}$::test::omemoclient::common -body {
        set first [::test::omemoclient::romeoUpAndSends legacy "mango"]
        c conn feed [::test::omemoclient::clearRetract [xsearch $first -get @id]]
        ::test::omemoclient::settleClient
        lmap r [::test::omemoclient::romeoRows] { list [dict get $r retracted] [dict get $r encryption] }
    } -result {{1 omemo}}

test omemo-client-a-sealed-retraction-with-its-bare-copy-is-taken {romeo's retraction sealed under OMEMO 2 with the bare <retract/> beside it for the server's archive (our retract_hint form) retracts his message once; the copy outside is not read as a clear retraction} \
    {*}$::test::omemoclient::common -body {
        set first [::test::omemoclient::romeoUpAndSends v2 "mango"]
        set id [xsearch $first -get @id]
        c conn feed [::test::omemoclient::romeoSends "This message was retracted." v2 \
            [list [j retract -ns urn:xmpp:message-retract:1 -id $id]] [list \
            [j retract -ns urn:xmpp:message-retract:1 -id $id] \
            [j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:message-retract:1]]]
        ::test::omemoclient::settleClient
        lmap r [::test::omemoclient::romeoRows] { list [dict get $r retracted] [dict get $r encryption] }
    } -result {{1 omemo}}

test omemo-client-a-waiting-clear-retraction-does-not-reach-a-v2-message {a clear <retract/> that came before the message it names (an archive walked backwards) waits; the message, read under OMEMO 2 when it comes, is not retracted by it, and a sealed one waiting so is taken} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers v2
        ::test::omemoclient::romeoLearnsJuliet v2
        set next m[expr {$::test::omemoclient::seq + 2}]
        c conn feed [::test::omemoclient::clearRetract $next]
        ::test::omemoclient::settleClient
        c conn feed [::test::omemoclient::romeoSends "mango" v2]
        ::test::omemoclient::settleClient
        set out [lmap r [::test::omemoclient::romeoRows] { list [dict get $r body] [dict get $r retracted] }]
        set next m[expr {$::test::omemoclient::seq + 2}]
        c conn feed [::test::omemoclient::romeoSends "This message was retracted." v2 {} [list \
            [j retract -ns urn:xmpp:message-retract:1 -id $next] \
            [j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:message-retract:1]]]
        ::test::omemoclient::settleClient
        c conn feed [::test::omemoclient::romeoSends "papaya" v2]
        ::test::omemoclient::settleClient
        lappend out {*}[lmap r [::test::omemoclient::romeoRows] { list [dict get $r body] [dict get $r retracted] }]
    } -result {{mango 0} {mango 0} {{} 1}}

# ---- a 0.3 pointer at a sealed message (issue #98) ----------------------------
#
# Under 0.3 only the body is sealed: a correction's <replace/> and a
# caption's <attach-to/> lie beside the ciphertext (outside.tcl
# LEGACY_OUTSIDE), where a server can write one, and a device on both lists
# has one fingerprint under both. A message read under OMEMO 2 is corrected
# or captioned only by what opened under OMEMO 2 (message.tcl
# SealedPatchOk, the rule SealedRetractionOk keeps for retractions); a
# message read under 0.3 keeps taking the 0.3 forms Conversations, Dino,
# Gajim and Monal send.

# Juliet is up; romeo's one device is on both lists and has her keys under
# both. Her two bundles offer the same one-time prekeys and she drops a
# spent one at once, so each version is shown its own half of them (even
# ids, odd ids): with all shown to both, romeo's two key exchanges could
# take the same one and his first message under the second not open.
proc ::test::omemoclient::romeoOnBoth {} {
    variable JBARE; variable ROMEO; variable RDEV
    up
    set dev [c omemo device_id]
    foreach p {v2 legacy} half {0 1} {
        romeoOffers $p
        $::R set_device_list $JBARE $p [list $dev]
        $::R set_device_list $ROMEO $p [list $RDEV]
        set bundle [::xmpp::client::omemo::bundleFromNode [srv item $JBARE \
            [::xmpp::client::omemo::bundlesNode $p $dev] [expr {$p eq "v2" ? $dev : "current"}]] $p]
        dict set bundle prekeys [lmap k [dict get $bundle prekeys] {
            if {[dict get $k id] % 2 != $half} continue
            set k
        }]
        $::R set_bundle $JBARE $dev $bundle
    }
}

# Feed one stanza and settle; its id.
proc ::test::omemoclient::feedId {s} {
    c conn feed $s
    settleClient
    xsearch $s -get @id
}

proc ::test::omemoclient::replaceOf {id} {
    j replace -ns urn:xmpp:message-correct:0 -id $id
}

proc ::test::omemoclient::attachTo {id} {
    j attach-to -ns urn:xmpp:message-attaching:1 -id $id
}

# Romeo shares a picture under OMEMO 2 as a sealed album goes: the
# announcement, then its source attached to it, both in envelopes. The
# announcement's id.
proc ::test::omemoclient::romeoV2Picture {} {
    variable seq
    set url "aesgcm://up.example/x/a.jpg#[string repeat 01 12][string repeat cd 32]"
    set share [j file-sharing -ns urn:xmpp:sfs:0 -id s1 {
        j file -ns urn:xmpp:file:metadata:0 {
            j media-type -body image/jpeg
            j name -body a.jpg
            j size -body 10
            j hash -ns urn:xmpp:hashes:2 -algo sha-256 -body [binary encode base64 [string repeat 1 32]]
        }
    }]
    c conn feed [romeoSends "" v2 {} [list $share]]
    set aid m$seq
    c conn feed [romeoSends $url v2 [list [j no-push -ns https://ns.another.im/hints/0 -kind sources]] \
        [list [attachTo $aid] \
              [j sources -ns urn:xmpp:sfs:0 -id s1 { j #as-is [c message shares esfs $url] }] \
              [j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:sfs:0 { j body }]]]
    settleClient
    return $aid
}

# Romeo shares a picture under 0.3: its aesgcm:// address is the sealed
# body. Its id.
proc ::test::omemoclient::romeoLegacyPicture {} {
    feedId [romeoSends "aesgcm://up.example/x/b.jpg#[string repeat 02 12][string repeat cd 32]" legacy]
}

# Romeo's chat as a host gets it, each row {text words edited} or {file
# caption edited}, without the notice of a new OMEMO session.
proc ::test::omemoclient::romeoChat {} {
    lmap m [said $::test::omemoclient::ROMEO] {
        set ct [dict get $m content]
        if {[llength [dict getdef $ct attachments {}]]} {
            list file [dict getdef $ct caption ""] [dict getdef $m edited 0]
        } else {
            list text [dict getdef $ct body ""] [dict getdef $m edited 0]
        }
    }
}

test omemo-client-a-v2-correction-rewrites-a-v2-message {romeo's message read under OMEMO 2 is rewritten by his correction sealed under OMEMO 2, the <replace/> inside the envelope} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::romeoOnBoth
        set id [::test::omemoclient::feedId [::test::omemoclient::romeoSends "mango" v2]]
        ::test::omemoclient::feedId [::test::omemoclient::romeoSends "papaya" v2 {} \
            [list [::test::omemoclient::replaceOf $id]]]
        ::test::omemoclient::romeoChat
    } -result {{text papaya 1}}

test omemo-client-a-0.3-correction-rewrites-a-0.3-message-from-a-device-on-both-lists {romeo's message read under 0.3 is rewritten by his correction under 0.3, the <replace/> beside the ciphertext as 0.3 has it, though his device is on both lists} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::romeoOnBoth
        set id [::test::omemoclient::feedId [::test::omemoclient::romeoSends "mango" legacy]]
        ::test::omemoclient::feedId [::test::omemoclient::romeoSends "papaya" legacy \
            [list [::test::omemoclient::replaceOf $id]]]
        ::test::omemoclient::romeoChat
    } -result {{text papaya 1}}

test omemo-client-a-0.3-replace-does-not-rewrite-a-v2-message {romeo's "mango" read under OMEMO 2 is not rewritten by his later "Yes" under 0.3 with a <replace/> beside its ciphertext naming it, which a server could write there: "Yes" is a message of its own (issue #98)} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::romeoOnBoth
        set id [::test::omemoclient::feedId [::test::omemoclient::romeoSends "mango" v2]]
        ::test::omemoclient::feedId [::test::omemoclient::romeoSends "Yes" legacy \
            [list [::test::omemoclient::replaceOf $id]]]
        list [::test::omemoclient::romeoChat] \
            [lmap r [::test::omemoclient::romeoRows] { dict get $r omemo_profiles }]
    } -result {{{text mango 0} {text Yes 0}} {v2 legacy}}

test omemo-client-a-waiting-0.3-replace-does-not-rewrite-a-v2-message {a 0.3 correction that came before the message it names (an archive walked backwards) waits, and the message, read under OMEMO 2 when it comes, is not rewritten by it; the refused correction goes, as every waiting patch refused does (issue #98)} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::romeoOnBoth
        set next m[expr {$::test::omemoclient::seq + 2}]
        ::test::omemoclient::feedId [::test::omemoclient::romeoSends "Yes" legacy \
            [list [::test::omemoclient::replaceOf $next]]]
        ::test::omemoclient::feedId [::test::omemoclient::romeoSends "mango" v2]
        ::test::omemoclient::romeoChat
    } -result {{text mango 0}}

test omemo-client-a-waiting-0.3-replace-rewrites-a-0.3-message {a 0.3 correction that came before the message it names waits and rewrites it when it comes under 0.3 too} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::romeoOnBoth
        set next m[expr {$::test::omemoclient::seq + 2}]
        ::test::omemoclient::feedId [::test::omemoclient::romeoSends "Yes" legacy \
            [list [::test::omemoclient::replaceOf $next]]]
        ::test::omemoclient::feedId [::test::omemoclient::romeoSends "mango" legacy]
        ::test::omemoclient::romeoChat
    } -result {{text Yes 1}}

test omemo-client-a-v2-caption-attaches-to-a-v2-picture {romeo's picture read under OMEMO 2 takes his caption sealed under OMEMO 2, the <attach-to/> inside the envelope} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::romeoOnBoth
        set aid [::test::omemoclient::romeoV2Picture]
        ::test::omemoclient::feedId [::test::omemoclient::romeoSends "our trip" v2 {} \
            [list [::test::omemoclient::attachTo $aid] \
                  [j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:sfs:0 { j body }]]]
        ::test::omemoclient::romeoChat
    } -result {{file {our trip} 0}}

test omemo-client-a-0.3-caption-attaches-to-a-0.3-picture-from-a-device-on-both-lists {romeo's picture read under 0.3 takes his caption under 0.3, the <attach-to/> beside the ciphertext as Dino puts it, though his device is on both lists} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::romeoOnBoth
        set aid [::test::omemoclient::romeoLegacyPicture]
        ::test::omemoclient::feedId [::test::omemoclient::romeoSends "our trip" legacy \
            [list [::test::omemoclient::attachTo $aid]]]
        ::test::omemoclient::romeoChat
    } -result {{file {our trip} 0}}

test omemo-client-a-0.3-attach-to-is-not-the-caption-of-a-v2-picture {romeo's picture read under OMEMO 2 does not take his later "Yes" under 0.3 with an <attach-to/> beside its ciphertext naming it as its caption: "Yes" is a message of its own (issue #98)} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::romeoOnBoth
        set aid [::test::omemoclient::romeoV2Picture]
        ::test::omemoclient::feedId [::test::omemoclient::romeoSends "Yes" legacy \
            [list [::test::omemoclient::attachTo $aid]]]
        ::test::omemoclient::romeoChat
    } -result {{file {} 0} {text Yes 0}}

# ---- a clear shared pin of a sealed message (since 1.4.0, issue #91) ---------
#
# A shared pin (https://ns.another.im/pin/0, chats.tcl) is held to what its
# message was read under, as a retraction is above: a message read under
# OMEMO 2 is pinned and unpinned only by a marker sealed under OMEMO 2; one
# in the clear, or beside a 0.3 ciphertext, is the server's to write. A
# message read under 0.3 still takes a clear marker, as libtacky sends one
# where no OMEMO 2 device is reached. The cases after the issue's
# reproducer (ryoitsu69, 2026-12-16).

namespace eval ::test::omemoclient { variable NS_PIN https://ns.another.im/pin/0 }

# Romeo, a mutual contact, comes up under $p and sends "mango"; answers the
# id a marker names it by.
proc ::test::omemoclient::pinMango {p} {
    variable ROMEO
    c roster StoreItem [j item -jid $ROMEO -subscription both]
    set s [romeoUpAndSends $p "mango"]
    xsearch $s -get @id
}

# Romeo's marker for $id ($action pin or unpin) in the clear, bodiless as
# libtacky sends one since 1.3.0: what anyone on the path can write.
proc ::test::omemoclient::clearPin {id {action pin}} {
    variable JFULL; variable ROMEO; variable NS_PIN
    set mid cp[incr ::test::omemoclient::seq]
    j message -from $ROMEO/garden -to $JFULL -type chat -id $mid {
        j origin-id -ns urn:xmpp:sid:0 -id $mid
        j pin -ns $NS_PIN -id $id -action $action
        j store -ns urn:xmpp:hints
    }
}

# The same marker as romeo's device seals it under OMEMO 2, nothing of it
# beside the ciphertext.
# $beside 1: the mixed form libtacky sends where the chat also reaches a 0.3
# device, the clear copy beside the ciphertext and no XEP-0380 hint.
proc ::test::omemoclient::sealedPin {id {action pin} {beside 0}} {
    variable JFULL; variable JBARE; variable ROMEO; variable NS_PIN
    set pt [::tacky::core::xml::write [j envelope -ns urn:xmpp:sce:1 {
        j content { j pin -ns $NS_PIN -id $id -action $action }
        j rpad -body abc
        j time -stamp [clock format [clock seconds] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
        j to -jid $JBARE
        j from -jid $ROMEO
    }]]
    set r [$::R encrypt v2 [list $JBARE] [encoding convertto utf-8 $pt]]
    if {[dict get $r status] ne "ok"} { error "romeo cannot encrypt: $r" }
    set mid sp[incr ::test::omemoclient::seq]
    j message -from $ROMEO/garden -to $JFULL -type chat -id $mid {
        j origin-id -ns urn:xmpp:sid:0 -id $mid
        j #as-is [::xmpp::client::omemo::encToNode [dict get $r enc]]
        if {$beside} {
            j pin -ns $NS_PIN -id $id -action $action
        } else {
            j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:omemo:2 -name OMEMO
        }
        j store -ns urn:xmpp:hints
    }
}

# What is pinned for everyone in romeo's chat after $marker came: each
# pin's {id by}.
proc ::test::omemoclient::pinnedAfter {marker} {
    variable ROMEO
    c conn feed $marker
    settleClient
    lmap p [c chats shared_pins -jid $ROMEO] { list [dict get $p id] [dict get $p by] }
}

test omemo-client-a-sealed-pin-pins-a-v2-message {romeo's message read under OMEMO 2 and his marker sealed under OMEMO 2: the message is pinned, by romeo} \
    {*}$::test::omemoclient::common -body {
        set id [::test::omemoclient::pinMango v2]
        ::test::omemoclient::pinnedAfter [::test::omemoclient::sealedPin $id]
    } -match glob -result {{m* romeo@montague.lit}}

test omemo-client-a-sealed-pin-with-its-clear-copy-and-no-hint-pins-a-v2-message {romeo's marker in the mixed form, sealed under OMEMO 2 with its clear copy beside and no XEP-0380 hint: the envelope is found by its <encrypted/> and opened, and pins and unpins his OMEMO 2 message (issue #91)} \
    {*}$::test::omemoclient::common -body {
        set id [::test::omemoclient::pinMango v2]
        list [::test::omemoclient::pinnedAfter [::test::omemoclient::sealedPin $id pin 1]] \
            [::test::omemoclient::pinnedAfter [::test::omemoclient::sealedPin $id unpin 1]]
    } -match glob -result {{{m* romeo@montague.lit}} {}}

test omemo-client-a-clear-pin-pins-a-0.3-message {romeo's message read under 0.3, which seals no marker, and his marker in the clear, as libtacky sends one where no OMEMO 2 device is reached: the message is pinned, by romeo} \
    {*}$::test::omemoclient::common -body {
        set id [::test::omemoclient::pinMango legacy]
        ::test::omemoclient::pinnedAfter [::test::omemoclient::clearPin $id]
    } -match glob -result {{m* romeo@montague.lit}}

test omemo-client-a-clear-pin-does-not-pin-a-v2-message {a marker with romeo's JID in the clear naming his message read under OMEMO 2 pins nothing (issue #91)} \
    {*}$::test::omemoclient::common -body {
        set id [::test::omemoclient::pinMango v2]
        ::test::omemoclient::pinnedAfter [::test::omemoclient::clearPin $id]
    } -result {}

test omemo-client-a-pin-beside-a-0.3-ciphertext-does-not-pin-a-v2-message {a marker beside a 0.3 ciphertext that opened to romeo's device (1.2.x's form) proves no more than a clear one: his message read under OMEMO 2 is not pinned by it} \
    {*}$::test::omemoclient::common -body {
        set ROMEO $::test::omemoclient::ROMEO
        set id [::test::omemoclient::pinMango v2]
        set h [::test::omemoclient::romeoDevice 4343]
        ::test::omemoclient::romeoLists [list $::test::omemoclient::RDEV 4343] [list $::test::omemoclient::RDEV]
        ::test::omemoclient::learnJuliet $h legacy
        set r [$h encrypt legacy [list $::test::omemoclient::JBARE] [encoding convertto utf-8 "pinned a message"]]
        set marker [j message -from $ROMEO/desk -to $::test::omemoclient::JFULL -type chat -id lp1 {
            j origin-id -ns urn:xmpp:sid:0 -id lp1
            j #as-is [::xmpp::client::omemo::encToNode [dict get $r enc]]
            j encryption -ns urn:xmpp:eme:0 -namespace eu.siacs.conversations.axolotl -name OMEMO
            j pin -ns $::test::omemoclient::NS_PIN -id $id -action pin
            j store -ns urn:xmpp:hints
        }]
        ::test::omemoclient::pinnedAfter $marker
    } -result {}

# Romeo's message came under OMEMO 2 and he pinned it with a sealed marker;
# then an unpin comes, sealed or $how clear. What is pinned before it, and
# after.
proc ::test::omemoclient::unpinnedBy {how} {
    set id [pinMango v2]
    set before [pinnedAfter [sealedPin $id]]
    set unpin [if {$how eq "sealed"} { sealedPin $id unpin } else { clearPin $id unpin }]
    list $before [pinnedAfter $unpin]
}

test omemo-client-a-sealed-unpin-takes-a-sealed-pin-off {romeo pinned his OMEMO 2 message with a sealed marker and takes the pin off with a sealed one: nothing is pinned after} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::unpinnedBy sealed
    } -match glob -result {{{m* romeo@montague.lit}} {}}

test omemo-client-a-clear-unpin-does-not-take-a-sealed-pin-off {romeo pinned his OMEMO 2 message with a sealed marker; an unpin with his JID in the clear leaves it pinned (issue #91)} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::unpinnedBy clear
    } -match glob -result {{{m* romeo@montague.lit}} {{m* romeo@montague.lit}}}

# A marker that comes before its message (an archive walked backwards, a
# pin of a message beyond the history held) is kept by its id; a clear one
# counts only while the message is not known to have come under OMEMO 2.
test omemo-client-a-clear-pin-waiting-for-its-message-does-not-pin-a-v2-message {a clear marker naming a message not stored yet stands until the message comes; read under OMEMO 2, it is not pinned by it, and a sealed marker waiting so pins its message} \
    {*}$::test::omemoclient::common -body {
        set ROMEO $::test::omemoclient::ROMEO
        c roster StoreItem [j item -jid $ROMEO -subscription both]
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers v2
        ::test::omemoclient::romeoLearnsJuliet v2
        set next m[expr {$::test::omemoclient::seq + 2}]
        set out [list [llength [::test::omemoclient::pinnedAfter [::test::omemoclient::clearPin $next]]]]
        lappend out [llength [::test::omemoclient::pinnedAfter [::test::omemoclient::romeoSends "mango" v2]]]
        set next m[expr {$::test::omemoclient::seq + 2}]
        ::test::omemoclient::pinnedAfter [::test::omemoclient::sealedPin $next]
        lappend out [llength [::test::omemoclient::pinnedAfter [::test::omemoclient::romeoSends "papaya" v2]]]
    } -result {1 0 1}

test omemo-client-a-clear-pin-waiting-for-its-message-pins-a-0.3-message {a clear marker naming a message not stored yet pins it when it comes under 0.3} \
    {*}$::test::omemoclient::common -body {
        set ROMEO $::test::omemoclient::ROMEO
        c roster StoreItem [j item -jid $ROMEO -subscription both]
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers legacy
        ::test::omemoclient::romeoLearnsJuliet legacy
        set next m[expr {$::test::omemoclient::seq + 2}]
        ::test::omemoclient::pinnedAfter [::test::omemoclient::clearPin $next]
        set p [lindex [::test::omemoclient::pinnedAfter [::test::omemoclient::romeoSends "mango" legacy]] 0]
        list [expr {[lindex $p 0] eq $next}] [lindex $p 1] \
            [expr {[dict get [lindex [c chats shared_pins -jid $ROMEO] 0] timestamp] > 0}]
    } -result {1 romeo@montague.lit 1}

test omemo-client-a-clear-unpin-before-its-message-leaves-the-sealed-pin-of-a-v2-message {a sealed pin and then a clear unpin naming a message not stored yet: unpinned while the message is not here, and pinned again once it comes under OMEMO 2, the sealed pin beneath counting} \
    {*}$::test::omemoclient::common -body {
        set ROMEO $::test::omemoclient::ROMEO
        c roster StoreItem [j item -jid $ROMEO -subscription both]
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers v2
        ::test::omemoclient::romeoLearnsJuliet v2
        ::test::omemoclient::romeoListed
        set next m[expr {$::test::omemoclient::seq + 3}]
        set out [list [llength [::test::omemoclient::pinnedAfter [::test::omemoclient::sealedPin $next]]]]
        lappend out [llength [::test::omemoclient::pinnedAfter [::test::omemoclient::clearPin $next unpin]]]
        set p [::test::omemoclient::pinnedAfter [::test::omemoclient::romeoSends "mango" v2]]
        lappend out [expr {[lindex $p 0 0] eq $next}] [lindex $p 0 1]
    } -result {1 0 1 romeo@montague.lit}

# Juliet pins romeo's message: the marker's form by the devices reached.
proc ::test::omemoclient::pinRomeo {} {
    variable ROMEO
    c roster StoreItem [j item -jid $ROMEO -subscription both]
    sendRomeo "mango"
    set ts [dict get [lindex [romeoRows] end] timestamp]
    c conn clear
    c chats pin_shared -jid $ROMEO -id [row_id_of c $ROMEO $ts]
    settleClient
    set out ""
    foreach s [c conn get_written] {
        if {[dict get $s tag] eq "message" && [xsearch $s -get @to] eq $ROMEO} { set out $s }
    }
    return $out
}

test omemo-client-a-shared-pin-rides-inside-the-v2-envelope {to a peer on OMEMO 2 our marker goes sealed, nothing of it beside the ciphertext} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers v2
        set s [::test::omemoclient::pinRomeo]
        list [::test::omemoclient::shape $s] [::test::omemoclient::tags $s] \
            [::test::omemoclient::tags [::test::omemoclient::v2Content $s]]
    } -result [list [list [list v2 [list $::test::omemoclient::RDEV]]] \
        {origin-id encrypted encryption store} pin]

test omemo-client-a-shared-pin-sealed-with-its-clear-copy-past-a-0.3-device {a peer's device on 0.3 alone beside his OMEMO 2 one: the marker goes sealed for the OMEMO 2 device, which reads that one alone, with its clear copy beside the ciphertext for the 0.3 device and no XEP-0380 hint (Gajim shows a bodiless message with one as undecryptable); before, it went in the clear alone, which an OMEMO 2 reader no longer takes (issue #91)} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoDevice 4343
        ::test::omemoclient::romeoLists [list $::test::omemoclient::RDEV 4343] [list $::test::omemoclient::RDEV]
        set s [::test::omemoclient::pinRomeo]
        set target [dict get [lindex [::test::omemoclient::romeoRows] end] origin_id]
        list [::test::omemoclient::shape $s] [::test::omemoclient::tags $s] \
            [expr {[xsearch $s pin -ns $::test::omemoclient::NS_PIN -get @id] eq $target}] \
            [::test::omemoclient::tags [::test::omemoclient::v2Content $s]]
    } -result [list [list [list v2 [list $::test::omemoclient::RDEV]]] \
        {origin-id encrypted pin store} 1 pin]

test omemo-client-a-shared-pin-to-0.3-alone-goes-in-the-clear {to a peer on OMEMO 0.3 alone the marker goes in the clear, no ciphertext of nothing} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers legacy
        set s [::test::omemoclient::pinRomeo]
        ::test::omemoclient::tags $s
    } -result {origin-id pin store}

# Our other device 777 (J2) on our :2 list, keyed to us and to romeo;
# returns its handle.
proc ::test::omemoclient::ownPhone {} {
    variable JBARE; variable ROMEO; variable RDEV
    set me [c omemo device_id]
    srv put $JBARE [::xmpp::client::omemo::devicesNode v2] current \
        [::xmpp::client::omemo::deviceListToNode v2 [list $me 777]]
    c omemo FetchDevicelist $JBARE v2 [list apply {args {}}]
    settleClient
    set J2 [omemo_peer $JBARE 777]
    $J2 set_device_list $JBARE v2 [list 777 $me]
    $J2 set_device_list $ROMEO v2 [list $RDEV]
    set bundle [srv item $JBARE [::xmpp::client::omemo::bundlesNode v2 $me] $me]
    $J2 set_bundle $JBARE $me [::xmpp::client::omemo::bundleFromNode $bundle v2]
    $J2 set_bundle $ROMEO $RDEV [$::R bundle v2]
    return $J2
}

# What J2 wrote to romeo: $content sealed in a :2 envelope (to romeo and to
# us), $outer beside it; phoneSends feeds its sent carbon.
proc ::test::omemoclient::phoneStanza {J2 id content {outer {}}} {
    variable JBARE; variable ROMEO
    set pt [::tacky::core::xml::write [j envelope -ns urn:xmpp:sce:1 {
        j content { foreach n $content { j #as-is $n } }
        j rpad -body xyz
        j time -stamp [clock format [clock seconds] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
        j to -jid $ROMEO
        j from -jid $JBARE
    }]]
    set r [$J2 encrypt v2 [list $ROMEO] [encoding convertto utf-8 $pt]]
    return [j message -from $JBARE/phone -to $ROMEO -type chat -id $id {
        j #as-is [::xmpp::client::omemo::encToNode [dict get $r enc]]
        j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:omemo:2
        foreach n $outer { j #as-is $n }
    }]
}
proc ::test::omemoclient::phoneSends {J2 id content {outer {}}} {
    c conn feed [carbon sent [phoneStanza $J2 $id $content $outer]]
    settleClient
}

test omemo-client-our-other-devices-sealed-retraction-is-taken-its-bare-one-is-not {our other device's message to romeo, read here under OMEMO 2 from its sent carbon, is not retracted by that device's bare <retract/> (its fallback when a seal cannot be made), and is by its retraction sealed under OMEMO 2} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers v2
        set J2 [::test::omemoclient::ownPhone]
        ::test::omemoclient::phoneSends $J2 phone1 [list [j body -ns jabber:client -body "from the phone"]] \
            [list [j origin-id -ns urn:xmpp:sid:0 -id phone1]]
        c conn feed [::test::omemoclient::carbon sent [j message -from $::test::omemoclient::JBARE/phone \
            -to $::test::omemoclient::ROMEO -type chat -id phone2 {
                j retract -ns urn:xmpp:message-retract:1 -id phone1
                j store -ns urn:xmpp:hints
            }]]
        ::test::omemoclient::settleClient
        set out [lmap r [::test::omemoclient::romeoRows] { list [dict get $r retracted] [dict get $r omemo_profiles] }]
        ::test::omemoclient::phoneSends $J2 phone3 [list [j retract -ns urn:xmpp:message-retract:1 -id phone1] \
            [j body -ns jabber:client -body "This message was retracted."] \
            [j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:message-retract:1]] \
            [list [j retract -ns urn:xmpp:message-retract:1 -id phone1]]
        $J2 destroy
        lappend out {*}[lmap r [::test::omemoclient::romeoRows] { dict get $r retracted }]
    } -result {{0 v2} 1}

test omemo-client-a-row-sent-under-both-profiles-goes-for-a-sealed-retraction {our message to romeo, whose devices are on 0.3 and on OMEMO 2, goes out under both profiles; our other device's bare <retract/> leaves it, and its retraction sealed under OMEMO 2 retracts it} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoDevice 5002
        ::test::omemoclient::romeoLists [list 5002] [list $::test::omemoclient::RDEV]
        set J2 [::test::omemoclient::ownPhone]
        set s [::test::omemoclient::sendRomeo "both"]
        set id [xsearch $s origin-id -get @id]
        if {$id eq ""} { set id [xsearch $s -get @id] }
        set profiles [dict get [lindex [::test::omemoclient::romeoRows] end] omemo_profiles]
        c conn feed [::test::omemoclient::carbon sent [j message -from $::test::omemoclient::JBARE/phone \
            -to $::test::omemoclient::ROMEO -type chat -id phone2 {
                j retract -ns urn:xmpp:message-retract:1 -id $id
            }]]
        ::test::omemoclient::settleClient
        set mid [dict get [lindex [::test::omemoclient::romeoRows] end] retracted]
        ::test::omemoclient::phoneSends $J2 phone3 [list [j retract -ns urn:xmpp:message-retract:1 -id $id] \
            [j body -ns jabber:client -body "This message was retracted."] \
            [j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:message-retract:1]]
        $J2 destroy
        list $profiles $mid [dict get [lindex [::test::omemoclient::romeoRows] end] retracted]
    } -result {{v2 legacy} 0 1}

# ---- a reaction or a retraction beside a 0.3 ciphertext (issue 75) ------------
#
# Monocles (as Conversations) sends a 0.3 envelope sealing the fallback text
# with the <reactions/>, or the <retract/> and its <fallback/>, in the clear
# beside it: the only place 0.3 has for them. They were dropped, and the
# fallback text shown as a message of its own.

test omemo-client-reads-a-reaction-beside-a-0.3-ciphertext {a reaction romeo sends in the clear beside a 0.3 ciphertext lands on his message, and its sealed fallback text makes no row (issue 75)} \
    {*}$::test::omemoclient::common -body {
        set first [::test::omemoclient::romeoUpAndSends legacy "mango"]
        c conn feed [::test::omemoclient::romeoSends "👍" legacy [list \
            [j reactions -ns urn:xmpp:reactions:0 -id [xsearch $first -get @id] { j reaction -body 👍 }]]]
        ::test::omemoclient::settleClient
        set rows [::test::omemoclient::romeoRows]
        list [lmap r $rows { dict get $r body }] \
            [dict keys [dict get [lindex [::test::omemoclient::said $::test::omemoclient::ROMEO] 0] reactions]]
    } -result {mango 👍}

test omemo-client-reads-a-retraction-beside-a-0.3-ciphertext {a retraction of his own message romeo sends beside a 0.3 ciphertext, the <retract/> and its <fallback/> in the clear and the fallback text sealed, retracts it and makes no row of the fallback (issue 75)} \
    {*}$::test::omemoclient::common -body {
        set first [::test::omemoclient::romeoUpAndSends legacy "mango"]
        c conn feed [::test::omemoclient::romeoSends "This message was retracted." legacy [list \
            [j retract -ns urn:xmpp:message-retract:1 -id [xsearch $first -get @id]] \
            [j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:message-retract:1] \
            [j store -ns urn:xmpp:hints]]]
        ::test::omemoclient::settleClient
        lmap r [::test::omemoclient::romeoRows] { list [dict get $r retracted] [dict get $r encryption] }
    } -result {{1 omemo}}

test omemo-client-a-retraction-beside-a-0.3-ciphertext-of-our-message-is-refused {a retraction romeo sends beside a 0.3 ciphertext naming our message retracts nothing and makes no row of its fallback: a sender retracts his own messages alone, as in the clear (issue 75)} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers legacy
        ::test::omemoclient::sendRomeo "mango"
        ::test::omemoclient::romeoLearnsJuliet legacy
        set ours [dict get [lindex [::test::omemoclient::romeoRows] end] origin_id]
        c conn feed [::test::omemoclient::romeoSends "This message was retracted." legacy [list \
            [j retract -ns urn:xmpp:message-retract:1 -id $ours] \
            [j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:message-retract:1]]]
        ::test::omemoclient::settleClient
        lmap r [::test::omemoclient::romeoRows] { list [dict get $r body] [dict get $r retracted] }
    } -result {{mango 0}}

test omemo-client-a-retraction-beside-an-unreadable-0.3-ciphertext-applies-nothing {a <retract/> beside a 0.3 ciphertext that is not for us retracts nothing: it is taken only beside an envelope that opened, from the device it authenticates (issue 75)} \
    {*}$::test::omemoclient::common -body {
        set first [::test::omemoclient::romeoUpAndSends legacy "mango"]
        set s [::test::omemoclient::romeoSends "This message was retracted." legacy [list \
            [j retract -ns urn:xmpp:message-retract:1 -id [xsearch $first -get @id]] \
            [j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:message-retract:1]]]
        set enc [lindex [xsearch $s encrypted] 0]
        set encD [::xmpp::client::omemo::encFromNode $enc]
        dict set encD keys [lmap k [dict get $encD keys] { dict set k device 7; set k }]
        set s [dict set s children [lmap ch [dict get $s children] {
            if {[dict get $ch tag] eq "encrypted"} { set ch [::xmpp::client::omemo::encToNode $encD] }
            set ch
        }]]
        c conn feed $s
        ::test::omemoclient::settleClient
        set rows [::test::omemoclient::romeoRows]
        list [dict get [lindex $rows 0] body] [dict get [lindex $rows 0] retracted] \
            [expr {"This message was retracted." in [lmap r $rows { dict get $r body }]}]
    } -result {mango 0 0}

# ---- peer signals inside a :2 envelope, as a sender that seals them sends them
# (interop#9 S15: what our reader does with them, whatever we send) ----------

# A live OMEMO 2 <message/> from romeo whose envelope holds $inner and no body.
proc ::test::omemoclient::romeoSendsBodiless {inner} {
    variable JFULL; variable JBARE; variable ROMEO
    set pt [::tacky::core::xml::write [j envelope -ns urn:xmpp:sce:1 {
        j content { foreach n $inner { j #as-is $n } }
        j rpad -body abc
        j time -stamp [clock format [clock seconds] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
        j to -jid $JBARE
        j from -jid $ROMEO
    }]]
    set r [$::R encrypt v2 [list $JBARE] [encoding convertto utf-8 $pt]]
    if {[dict get $r status] ne "ok"} { error "romeo cannot encrypt: $r" }
    set enc [::xmpp::client::omemo::encToNode [dict get $r enc]]
    return [j message -from $ROMEO/garden -to $JFULL -type chat \
                -id m[incr ::test::omemoclient::seq] {
        j #as-is $enc
        j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:omemo:2 -name OMEMO
        j stanza-id -ns urn:xmpp:sid:0 -id sid-$::test::omemoclient::seq -by $JBARE
        j store -ns urn:xmpp:hints
    }]
}

test omemo-client-reads-sealed-receipt-and-marker {a delivery receipt and a displayed marker romeo seals in an OMEMO 2 envelope with no body mark our message delivered, then read, and make no row (interop#9 S15)} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers v2
        ::test::omemoclient::sendRomeo "wherefore"
        ::test::omemoclient::romeoLearnsJuliet v2
        set row [lindex [::test::omemoclient::romeoRows] end]
        set oid [dict get $row origin_id]
        set out {}
        c conn feed [::test::omemoclient::romeoSendsBodiless [list \
            [j received -ns urn:xmpp:receipts -id $oid] [j received -ns urn:xmpp:chat-markers:0 -id $oid]]]
        ::test::omemoclient::settleClient
        lappend out [dict get [lindex [::test::omemoclient::romeoRows] end] remote_status]
        c conn feed [::test::omemoclient::romeoSendsBodiless [list \
            [j displayed -ns urn:xmpp:chat-markers:0 -id $oid]]]
        ::test::omemoclient::settleClient
        lappend out [dict get [lindex [::test::omemoclient::romeoRows] end] remote_status] \
            [llength [::test::omemoclient::romeoRows]]
    } -result {delivered read 1}

# interop#34 (after S15): a sealed signal opened live has no row, and its
# key is spent; once the ratchet left its chain the archive's copy read
# again failed the MAC and was counted "could not be decrypted".
test omemo-client-a-sealed-signal-opened-live-is-not-read-again-from-the-archive {romeo's sealed displayed marker, opened live, then a round trip each way (the ratchet leaves its chain): its archive copy in the catch-up's peek and in the walk is nothing to show, no placeholder, no unreadable row, nothing sealed left} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers v2
        ::test::omemoclient::romeoLearnsJuliet v2
        c conn feed [::test::omemoclient::romeoSends "hello" v2]
        ::test::omemoclient::settleClient
        set out {}
        foreach text {wherefore again} {
            set js [::test::omemoclient::sendRomeo $text]
            set enc [lindex [xsearch $js encrypted -ns urn:xmpp:omemo:2] 0]
            lappend out [dict get [$::R decrypt $::test::omemoclient::JBARE [::xmpp::client::omemo::encFromNode $enc]] status]
            if {$text eq "wherefore"} {
                set oid [dict get [lindex [::test::omemoclient::romeoRows] end] origin_id]
                set m [::test::omemoclient::romeoSendsBodiless [list [j displayed -ns urn:xmpp:chat-markers:0 -id $oid]]]
                c conn feed $m
                ::test::omemoclient::settleClient
                lappend out [dict get [lindex [::test::omemoclient::romeoRows] end] remote_status]
            }
        }
        c conn feed [::test::omemoclient::romeoSends "reply" v2]
        ::test::omemoclient::settleClient
        set rn [j result -ns urn:xmpp:mam:2 -id [xsearch $m stanza-id -get @id] {
            j forwarded -ns urn:xmpp:forward:0 {
                j delay -ns urn:xmpp:delay -stamp [clock format [tacky::clock seconds] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
                j #as-is $m
            }
        }]
        set sid [xsearch $rn -get @id]
        # The peek's reading, then the walk's copy in order: a marker read
        # either way is no row, sealed or not.
        ::test::omemoclient::peekPage [list $rn]
        lappend out [::test::omemoclient::romeoRowOf $sid]
        ::test::omemoclient::mamAnswer [list $rn] true
        lappend out [::test::omemoclient::romeoRowOf $sid]
        lappend out [llength [c message messagestore sealedRows $::test::omemoclient::ROMEO]]
        lappend out [llength [lmap m [::test::omemoclient::romeoRows] {
            if {[dict getdef $m unreadable ""] eq ""} continue
            set m }]]
    } -result {ok read ok {} {} 0 0}

# What changes another message has a body (a correction's words, the text a
# client without the extension shows) and no row of its own: opened live,
# its archive copy was read again and, its chain left, counted as a message
# this device cannot read.
proc ::test::omemoclient::unreadables {} {
    list [lmap m [romeoRows] {
        if {[dict get $m unreadable] eq ""} continue
        dict get $m unreadable }] \
        [llength [c message messagestore sealedRows $::test::omemoclient::ROMEO]]
}
# Our words to romeo, read by him, and his answer, twice: his chain moves on.
proc ::test::omemoclient::chainLeft {p} {
    foreach n {1 2} {
        set js [sendRomeo "turn $n"]
        set enc [lindex [xsearch $js encrypted -ns [::xmpp::client::omemo::ns $p]] 0]
        if {[dict get [$::R decrypt $::test::omemoclient::JBARE [::xmpp::client::omemo::encFromNode $enc]] status] ne "ok"} {
            error "romeo does not read juliet"
        }
        c conn feed [romeoSends "answer $n" $p]
        settleClient
    }
}
# The next start: the store as it is, nothing of omemo's ledger in memory.
proc ::test::omemoclient::forgetSignals {} {
    set [c.omemo.signals info vars SignalsLoaded] 0
}
proc ::test::omemoclient::archived {m} {
    j result -ns urn:xmpp:mam:2 -id [xsearch $m stanza-id -get @id] {
        j forwarded -ns urn:xmpp:forward:0 {
            j delay -ns urn:xmpp:delay -stamp [clock format [tacky::clock seconds] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
            j #as-is $m
        }
    }
}
# The node that makes a message a $kind of the message $id.
proc ::test::omemoclient::changes {kind id} {
    switch -- $kind {
        edit { j replace -ns urn:xmpp:message-correct:0 -id $id }
        retract { j retract -ns urn:xmpp:message-retract:1 -id $id }
        reaction { j reactions -ns urn:xmpp:reactions:0 -id $id { j reaction -body 👍 } }
    }
}

foreach {::p ::kind ::shows} {
    v2 edit {{changed 1 0 {}} {}} legacy edit {{changed 1 0 {}} {}}
    v2 retract {{first 0 1 {}} {}} legacy retract {{first 0 1 {}} {}}
    v2 reaction {{first 0 0 👍} {}}
    v2 early {} legacy early {}
} {
    test omemo-client-an-opened-$::kind-is-not-read-again-from-the-archive-$::p \
        "romeo's $::kind ($::p; early: a correction that came before its message), opened live, then a round trip each way and a restart: its archive copy, in the peek and in the walk, is nothing this device cannot read, and what it changed stays" \
        {*}$::test::omemoclient::common -body {
            ::test::omemoclient::up
            ::test::omemoclient::romeoOffers $::p
            ::test::omemoclient::romeoLearnsJuliet $::p
            set first [::test::omemoclient::romeoSends "first" $::p]
            set node [::test::omemoclient::changes [expr {$::kind eq "early" ? "edit" : $::kind}] [xsearch $first -get @id]]
            set m [::test::omemoclient::romeoSends changed $::p [expr {$::p eq "v2" ? {} : [list $node]}] [list $node]]
            foreach st [if {$::kind eq "early"} {list $m} else {list $first $m}] {
                c conn feed $st
                ::test::omemoclient::settleClient
            }
            set out {}
            if {$::kind ne "early"} {
                set r [lindex [::test::omemoclient::said $::test::omemoclient::ROMEO] 0]
                set out [list [list [if {[dict get $r retracted]} {string cat first} else {dict get $r content body}] \
                    [dict get $r edited] [dict get $r retracted] [dict keys [dict getdef $r reactions {}]]] {}]
            }
            ::test::omemoclient::chainLeft $::p
            ::test::omemoclient::forgetSignals
            set rn [::test::omemoclient::archived $m]
            ::test::omemoclient::peekPage [list $rn]
            set peek [::test::omemoclient::unreadables]
            ::test::omemoclient::mamAnswer [list $rn] true
            # The run's end, which counts what is still sealed as unreadable.
            c message SettleSealed 1
            list [expr {$out eq $::shows ? "ok" : $out}] $peek [::test::omemoclient::unreadables]
        } -result {ok {{} 0} {{} 0}}
}
unset ::p ::kind ::shows

# Romeo's correction of his first message, opened live; {first edit}.
proc ::test::omemoclient::corrected {{p v2}} {
    up
    romeoOffers $p
    romeoLearnsJuliet $p
    set first [romeoSends "first" $p]
    c conn feed $first
    settleClient
    set m [romeoSends changed $p {} [list [changes edit [xsearch $first -get @id]]]]
    c conn feed $m
    settleClient
    return [list $first $m]
}

test omemo-client-an-opened-correction-is-noted-once-applied-and-not-before {a correction whose applying fails is not known as opened: its copy is read, not hidden; applied, it is; and what a rolled-back burst noted is forgotten} \
    {*}$::test::omemoclient::common -body {
        lassign [::test::omemoclient::corrected] first good
        set peer $::test::omemoclient::ROMEO
        set m [::test::omemoclient::romeoSends lost v2 {} [list [::test::omemoclient::changes edit [xsearch $first -get @id]]]]
        mock_rename ::tacky_message ApplyEditVerdict ApplyEditVerdict.real
        mock_proc ::tacky_message ApplyEditVerdict {args} { error "the disk is full" }
        try {
            catch { c conn feed $m }
            update
        } finally {
            oo::define ::tacky_message deletemethod ApplyEditVerdict
            mock_rename ::tacky_message ApplyEditVerdict.real ApplyEditVerdict
        }
        set out [list [c omemo SignalSeen $good $peer] [c omemo SignalSeen $m $peer]]
        lassign [c omemo SignalKeys $good $peer] keys
        [c store] commit [list [::tacky::core::storage::op_module_delete [c account_id] omemo_signal [lindex $keys 0]]]
        c bus publish <RolledBack>
        lappend out [c omemo SignalSeen $good $peer]
    } -result {1 0 0}

test omemo-client-a-correction-applied-by-an-older-version-is-no-unreadable-message {a correction applied before its keys were kept is known by its ids on the message it corrected: its archive copy is not counted, and one counted already is taken out of the count at the start; a message that did not open, and one of another sender under an id a correction claimed, stay counted} \
    {*}$::test::omemoclient::common -body {
        lassign [::test::omemoclient::corrected] first m
        set peer $::test::omemoclient::ROMEO
        ::test::omemoclient::chainLeft v2
        # As the older version left it.
        lassign [c omemo SignalKeys $m $peer] keys
        [c store] commit [list [::tacky::core::storage::op_module_delete [c account_id] omemo_signal [lindex $keys 0]]]
        ::test::omemoclient::forgetSignals
        ::test::omemoclient::peekPage [list [::test::omemoclient::archived $m]]
        c message SettleSealed 1
        set out [list [::test::omemoclient::unreadables]]
        set now [tacky::clock microseconds]
        set S {c message messagestore}
        foreach {sid from} [list [xsearch $m stanza-id -get @id] $peer really-lost $peer] {
            {*}$S absorbUnreadable $peer [dict create timestamp [incr now] server_id $sid origin_id "" from_jid $from] crypto
        }
        # A room: mallory corrected his own message under the id of another's.
        set room lab@chat.capulet.lit?join
        {*}$S store [list [dict create timestamp [incr now] chat_jid $room from_jid lab@chat.capulet.lit/mal \
            occupant_id occ-mal server_id mal-1 origin_id "" own_id "" body x]]
        {*}$S addAlias $room theirs mal-1
        {*}$S absorbUnreadable $room [dict create timestamp [incr now] server_id theirs origin_id "" \
            from_jid lab@chat.capulet.lit/tybalt occupant_id occ-ty] crypto
        set [c.message.tidying info vars CorrectionsUncounted] 0
        c message UncountCorrections
        lappend out [{*}$S isAbsorbed $peer [xsearch $m stanza-id -get @id]] [{*}$S isAbsorbed $peer really-lost] \
            [{*}$S isAbsorbed $room theirs]
    } -result {{{} 0} 0 1 1}

test omemo-client-a-correction-taken-out-of-the-count-is-told {an unreadable run left counting nothing when its corrections are taken out of it is told as <Removed>, once} \
    {*}$::test::omemoclient::common -body {
        set now [tacky::clock microseconds]
        set S {c message messagestore}
        set room lab@chat.capulet.lit?join
        {*}$S store [list [dict create timestamp [incr now] chat_jid $room from_jid lab@chat.capulet.lit/mal \
            occupant_id occ-mal server_id mal-1 origin_id "" own_id "" body x]]
        {*}$S addAlias $room theirs mal-1
        {*}$S absorbUnreadable $room [dict create timestamp [incr now] server_id theirs origin_id "" \
            from_jid lab@chat.capulet.lit/mal occupant_id occ-mal] crypto
        c message FlushRuns
        set ::_emitted {}
        foreach again {0 1} {
            set [c.message.tidying info vars CorrectionsUncounted] 0
            c message UncountCorrections
        }
        list [lmap e $::_emitted {
            if {[lrange $e 0 1] ne {message <Removed>}} continue
            dict get [lrange $e 2 end] -jid
        }] [{*}$S isAbsorbed $room theirs]
    } -result {lab@chat.capulet.lit?join 0}

test omemo-client-the-signals-of-a-busy-room-push-out-its-own-alone {the opened messages kept: a room past its bound loses its own oldest, the 1:1 chats' and another room's stay; all rooms together are bounded too} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        set was {}
        foreach {v n} {SIGNAL_MAX 40 SIGNAL_ROOM_MAX 20 SIGNAL_ROOMS_MAX 50} {
            lappend was $v [set ::xmpp::client::omemo::$v]
            set ::xmpp::client::omemo::$v $n
        }
        try {
            c omemo NoteOpened {{s chat-1}}
            c omemo NoteOpened {{r quiet@x q-1 7}}
            for {set i 1} {$i <= 200} {incr i} { c omemo NoteOpened [list [list r busy@x b-$i 7]] }
            set seen [set [c.omemo.signals info vars SignalsSeen]]
            set out [list [dict exists $seen {s chat-1}] [dict exists $seen {r quiet@x q-1 7}] \
                [dict exists $seen {r busy@x b-1 7}] [dict exists $seen {r busy@x b-200 7}] \
                [expr {[dict size $seen] <= 20 + 5 + 2}]]
            foreach room {1 2 3 4 5 6} {
                for {set i 1} {$i <= 15} {incr i} { c omemo NoteOpened [list [list r room$room@x $i 7]] }
            }
            set seen [set [c.omemo.signals info vars SignalsSeen]]
            lappend out [dict exists $seen {s chat-1}] [expr {[dict size $seen] <= 50 + 5 + 1}]
            # The store holds the same.
            ::test::omemoclient::forgetSignals
            c.omemo.signals LoadSignals
            lappend out [expr {[lsort [dict keys [set [c.omemo.signals info vars SignalsSeen]]]] eq [lsort [dict keys $seen]]}]
        } finally {
            foreach {v n} $was { set ::xmpp::client::omemo::$v $n }
        }
    } -result {1 1 0 1 1 1 1 1}

# A bodiless stanza as the archive or a carbon hands it: an OMEMO 2
# element from device $dev, the stanza-id our server gave it ("" for none),
# and the sender's origin-id.
proc ::test::omemoclient::signalStanza {dev sid oid} {
    variable JBARE; variable ROMEO
    return [j message -from $ROMEO/garden -to $JBARE -type chat {
        j encrypted -ns urn:xmpp:omemo:2 { j header -sid $dev { j keys -jid $JBARE } ; j payload -body AAAA }
        if {$sid ne ""} { j stanza-id -ns urn:xmpp:sid:0 -id $sid -by $JBARE }
        j origin-id -ns urn:xmpp:sid:0 -id $oid
    }]
}

test omemo-client-a-signal-is-known-by-our-server-s-ids-alone {of the stanza-ids beside a message only one by our own account is a key it is known by, and in a room only one by the room: another's would hide a message that never came} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        set R $::test::omemoclient::ROMEO
        set ids {{to by} {
            set m [::test::omemoclient::signalStanza 1111 "" oid-1]
            dict lappend m children {*}[lmap {b id} $by { j stanza-id -ns urn:xmpp:sid:0 -id $id -by $b }]
            lmap k [lindex [c.omemo.signals SignalKeys $m $::test::omemoclient::ROMEO $to] 0] { lindex $k [expr {$to eq "" ? 1 : 2}] }
        }}
        list [apply $ids "" [list $R theirs $::test::omemoclient::JBARE ours example.net else]] \
            [apply $ids hall@muc.example.net [list $R theirs $::test::omemoclient::JBARE ours hall@muc.example.net rooms]]
    } -result {ours rooms}

test omemo-client-a-reused-origin-id-is-no-signal-seen {a signal opened live with a stanza-id is known by it alone: a later message reusing the sender's origin-id is read, not dropped as that signal; a carbon's signal (no stanza-id of ours) is known by its device and ciphertext, so its archive copy is seen, and another device's message or other words with that origin-id are not} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        set R $::test::omemoclient::ROMEO
        set sig [::test::omemoclient::signalStanza 1111 sid-a oid-1]
        c omemo NoteSignal $sig $R
        set out [list [c omemo SignalSeen $sig $R]]
        lappend out [c omemo SignalSeen [::test::omemoclient::signalStanza 1111 sid-b oid-1] $R]
        c omemo NoteSignal [::test::omemoclient::signalStanza 1111 "" oid-2] $R
        lappend out [c omemo SignalSeen [::test::omemoclient::signalStanza 1111 sid-c oid-2] $R]
        lappend out [c omemo SignalSeen [::test::omemoclient::signalStanza 2222 sid-d oid-2] $R]
        # The same origin-id over other words: another message.
        set other [::test::omemoclient::signalStanza 1111 sid-e oid-2]
        dict set other children [lmap ch [dict get $other children] {
            if {[dict get $ch tag] eq "encrypted"} {
                set ch [j encrypted -ns urn:xmpp:omemo:2 { j header -sid 1111 { j keys -jid $R }; j payload -body BBBB }]
            }
            set ch
        }]
        lappend out [c omemo SignalSeen $other $R]
    } -result {1 0 1 0 0}

test omemo-client-reads-a-sealed-reaction {a reaction romeo seals in an OMEMO 2 envelope with no body lands on his message and makes no row (interop#9 S15)} \
    {*}$::test::omemoclient::common -body {
        set first [::test::omemoclient::romeoUpAndSends v2 "mango"]
        c conn feed [::test::omemoclient::romeoSendsBodiless [list \
            [j reactions -ns urn:xmpp:reactions:0 -id [xsearch $first -get @id] { j reaction -body 👍 }]]]
        ::test::omemoclient::settleClient
        set rows [::test::omemoclient::romeoRows]
        list [llength $rows] [dict keys [dict get [lindex [::test::omemoclient::said $::test::omemoclient::ROMEO] 0] reactions]]
    } -result {1 👍}

# ---- a sealed signal this device cannot open is no message (the user's
# report of 2026-11-19) -------------------------------------------------------
#
# A reinstalled device is on nobody's list yet: our other devices' sealed
# receipts and markers, and a peer's, are keyed for every device but it. Each
# came back as "[OMEMO] Message not encrypted for this device", a row of our
# own after every message romeo sent (the sent carbon) and a day's run of
# "could not be decrypted" in the catch-up. A stanza with no <body/> beside
# its ciphertext is no message, read or not; one with the fallback body is
# the placeholder it always was.

# An OMEMO 2 stanza from $from to $to whose <encrypted/> (from device $dev)
# keys another device of ours (31337) and not this one; $body 1 puts the
# fallback body beside it, as every message has; $payload 0 leaves the
# payload out (a key transport, a heartbeat).
proc ::test::omemoclient::notForThis {from to dev {body 0} {sid ""} {payload 1}} {
    variable JBARE
    j message -from $from -to $to -type chat -id nft[incr ::test::omemoclient::seq] {
        j origin-id -ns urn:xmpp:sid:0 -id nft$::test::omemoclient::seq
        j encrypted -ns urn:xmpp:omemo:2 {
            j header -sid $dev { j keys -jid $JBARE { j key -rid 31337 -body AAAA } }
            if {$payload} { j payload -body AAAA }
        }
        j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:omemo:2
        if {$body} { j body -body $::xmpp::client::omemo::FALLBACK_BODY }
        if {$sid ne ""} { j stanza-id -ns urn:xmpp:sid:0 -id $sid -by $JBARE }
    }
}

# The rows of romeo's chat as {unreadable from-us}, and the <DecryptFailed>
# told.
proc ::test::omemoclient::nftSeen {} {
    list [lmap r [::test::omemoclient::romeoRows] {
        list [dict get $r unreadable] [expr {[jid bare [dict get $r from_jid]] eq $::test::omemoclient::JBARE}]
    }] [llength [lsearch -all -index 1 $::_emitted <DecryptFailed>]]
}

test omemo-client-bodiless-not-for-us-live-is-no-row {a peer's sealed signal keyed for our other devices alone, live, is no row and no <DecryptFailed>; the same with the fallback body is the not_for_us placeholder} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        set ::_emitted {}
        set R $::test::omemoclient::ROMEO
        c conn feed [::test::omemoclient::notForThis $R/garden $::test::omemoclient::JFULL 4242 0 s-a]
        ::test::omemoclient::settleClient
        set out [list [::test::omemoclient::nftSeen]]
        c conn feed [::test::omemoclient::notForThis $R/garden $::test::omemoclient::JFULL 4242 1 s-b]
        ::test::omemoclient::settleClient
        lappend out [::test::omemoclient::nftSeen]
    } -result {{{} 0} {{{not_for_us 0}} 1}}

test omemo-client-bodiless-not-for-us-received-carbon-is-no-row {a received carbon of romeo's sealed signal to our other device, not keyed for this one, is no row} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        set ::_emitted {}
        set inner [::test::omemoclient::notForThis $::test::omemoclient::ROMEO/garden \
            $::test::omemoclient::JBARE/phone 4242]
        c conn feed [::test::omemoclient::carbon received $inner]
        ::test::omemoclient::settleClient
        ::test::omemoclient::nftSeen
    } -result {{} 0}

test omemo-client-bodiless-not-for-us-sent-carbon-is-no-row {a sent carbon of our other device's sealed receipt to romeo, not keyed for this (reinstalled) device, is no row of ours; our other device's message with its fallback body is the placeholder still (the user's report of 2026-11-19)} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        set ::_emitted {}
        set J $::test::omemoclient::JBARE
        set R $::test::omemoclient::ROMEO
        c conn feed [::test::omemoclient::carbon sent \
            [::test::omemoclient::notForThis $J/phone $R/garden 777]]
        c conn feed [::test::omemoclient::carbon sent \
            [::test::omemoclient::notForThis $J/phone $R/garden 777 0 "" 0]]
        ::test::omemoclient::settleClient
        set out [list [::test::omemoclient::nftSeen]]
        c conn feed [::test::omemoclient::carbon sent \
            [::test::omemoclient::notForThis $J/phone $R/garden 777 1]]
        ::test::omemoclient::settleClient
        lappend out [::test::omemoclient::nftSeen]
    } -result {{{} 0} {{{not_for_us 1}} 1}}

test omemo-client-bodiless-not-for-us-archived-is-no-run {in the catch-up, romeo's and our other device's sealed signals not keyed for this device, and a payload-less element, are dropped and counted in no run; a message with its fallback body is the run's one} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        set J $::test::omemoclient::JBARE
        set R $::test::omemoclient::ROMEO
        set stamp [clock format [clock seconds] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
        set out {}
        foreach m [list \
                [::test::omemoclient::notForThis $R/garden $J 4242 0 a1] \
                [::test::omemoclient::notForThis $J/phone $R/garden 777 0 a2] \
                [::test::omemoclient::notForThis $J/phone $R/garden 777 0 a3 0] \
                [::test::omemoclient::notForThis $R/garden $J 4242 1 a4]] {
            set rn [j result -ns urn:xmpp:mam:2 -id [xsearch $m stanza-id -get @id] {
                j forwarded -ns urn:xmpp:forward:0 {
                    j delay -ns urn:xmpp:delay -stamp $stamp
                    j #as-is $m
                }
            }]
            set r [c message ParseResultNode $rn $R]
            lappend out [dict get $r verdict]
            if {[dict get $r verdict] eq "unreadable" && ![dict get $r seen]} {
                c message AbsorbRun $R $r
            }
        }
        c message FlushRuns
        lappend out [lmap m [::test::omemoclient::romeoRows] {
            if {[dict get $m unreadable] eq ""} continue
            list [dict get $m unreadable] [dict getdef [dict get $m unreadable_run] not_for_us 0]
        }]
    } -result {drop drop drop unreadable {{run 1}}}

# ---- a retraction whose keys are not there yet (AUDIT 2026-11-09 IA-1) --------

# encrypt_bodiless raising $code while ::test::omemoclient::sealFails is set.
proc ::test::omemoclient::stubSeal {code} {
    set ::test::omemoclient::sealFails $code
    mock_rename ::tacky_omemo encrypt_bodiless encrypt_bodiless.real
    mock_proc ::tacky_omemo encrypt_bodiless {args} {
        if {$::test::omemoclient::sealFails ne ""} {
            return -code error -errorcode $::test::omemoclient::sealFails "stubbed: $::test::omemoclient::sealFails"
        }
        $self encrypt_bodiless.real {*}$args
    }
}
proc ::test::omemoclient::unstubSeal {} {
    mock_rename ::tacky_omemo encrypt_bodiless {}
    mock_rename ::tacky_omemo encrypt_bodiless.real encrypt_bodiless
}
# The retractions written to romeo since the last clear, by their shape:
# sealed (a :2 element), bare (the <retract/> alone) or clear (with its body).
proc ::test::omemoclient::retractionsToRomeo {} {
    set out {}
    foreach s [c conn get_written] {
        if {[dict get $s tag] ne "message" || [xsearch $s -get @to] ne $::test::omemoclient::ROMEO} continue
        if {![llength [xsearch $s retract]]} continue
        if {[llength [xsearch $s encrypted]]} {
            lappend out sealed
        } elseif {[llength [xsearch $s body]] || [llength [xsearch $s fallback]]} {
            lappend out clear
        } else {
            lappend out bare
        }
    }
    return $out
}

test omemo-client-retraction-held-for-keys-then-sealed {a retraction in an OMEMO 2 chat whose keys are not ready is held, nothing in the clear, and goes sealed once omemo says the keys came (IA-1)} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers v2
        ::test::omemoclient::sendRomeo "mango"
        set ts [dict get [lindex [::test::omemoclient::romeoRows] end] timestamp]
        ::test::omemoclient::stubSeal TACKY_OMEMO_NOT_READY
        try {
            c conn clear
            c message retract -chat $::test::omemoclient::ROMEO -id [row_id_of c $::test::omemoclient::ROMEO $ts]
            ::test::omemoclient::settleClient
            set before [::test::omemoclient::retractionsToRomeo]
            set ::test::omemoclient::sealFails ""
            c message OnOmemoSessionReady -jid $::test::omemoclient::ROMEO
            ::test::omemoclient::settleClient
        } finally {
            ::test::omemoclient::unstubSeal
        }
        list $before [::test::omemoclient::retractionsToRomeo] \
            [dict get [lindex [::test::omemoclient::romeoRows] end] retracted]
    } -result {{} sealed 1}

test omemo-client-retraction-held-too-long-goes-bare {a retraction still not sealable when its hold runs out goes as the bare <retract/> alone, no fallback text in the clear (IA-1)} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers v2
        ::test::omemoclient::sendRomeo "mango"
        set ts [dict get [lindex [::test::omemoclient::romeoRows] end] timestamp]
        set hold $::tacky_message::RetractionHoldMs
        set ::tacky_message::RetractionHoldMs 50
        ::test::omemoclient::stubSeal TACKY_OMEMO_NOT_READY
        try {
            c conn clear
            c message retract -chat $::test::omemoclient::ROMEO -id [row_id_of c $::test::omemoclient::ROMEO $ts]
            set before [::test::omemoclient::retractionsToRomeo]
            after 120 { set ::test::omemoclient::waited 1 }
            vwait ::test::omemoclient::waited
            update
        } finally {
            ::test::omemoclient::unstubSeal
            set ::tacky_message::RetractionHoldMs $hold
        }
        list $before [::test::omemoclient::retractionsToRomeo]
    } -result {{} bare}

test omemo-client-retraction-that-cannot-be-sealed-goes-bare {a retraction in an OMEMO 2 chat that can never be sealed (TERMINAL) goes at once as the bare <retract/> alone (IA-1)} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers v2
        ::test::omemoclient::sendRomeo "mango"
        set ts [dict get [lindex [::test::omemoclient::romeoRows] end] timestamp]
        ::test::omemoclient::stubSeal TACKY_OMEMO_TERMINAL
        try {
            c conn clear
            c message retract -chat $::test::omemoclient::ROMEO -id [row_id_of c $::test::omemoclient::ROMEO $ts]
        } finally {
            ::test::omemoclient::unstubSeal
        }
        set s [lindex [c conn get_written] end]
        list [::test::omemoclient::retractionsToRomeo] [::test::omemoclient::tags $s]
    } -result {bare {origin-id retract store}}

# ---- the bare outer <retract/> beside an envelope that does not open (IA-4) ---

test omemo-client-outer-retract-on-an-unreadable-envelope-applies-nothing {a :2 message whose envelope is not for us, with a bare <retract/> beside it, retracts nothing: the outer copy is the server's, never read (IA-4)} \
    {*}$::test::omemoclient::common -body {
        set first [::test::omemoclient::romeoUpAndSends v2 "mango"]
        set s [::test::omemoclient::romeoSends "This message was retracted." v2 \
            [list [j retract -ns urn:xmpp:message-retract:1 -id [xsearch $first -get @id]]]]
        # The ciphertext is someone else's: no key for our device.
        set enc [lindex [xsearch $s encrypted] 0]
        set encD [::xmpp::client::omemo::encFromNode $enc]
        dict set encD keys [lmap k [dict get $encD keys] { dict set k device 7; set k }]
        set s [dict set s children [lmap ch [dict get $s children] {
            if {[dict get $ch tag] eq "encrypted"} { set ch [::xmpp::client::omemo::encToNode $encD] }
            set ch
        }]]
        c conn feed $s
        ::test::omemoclient::settleClient
        set rows [::test::omemoclient::romeoRows]
        list [dict get [lindex $rows 0] body] [dict get [lindex $rows 0] retracted] \
            [expr {"This message was retracted." in [lmap r $rows { dict get $r body }]}]
    } -result {mango 0 0}

# ---- the account setting retract_hint (the user, 2026-11-09) ----------------

test omemo-client-retract-hint-off-leaves-nothing-outside {with the account setting retract_hint "0" a sealed retraction has nothing of itself beside the ciphertext: no bare <retract/> for the server's archive} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers v2
        c setting set -key retract_hint -value 0
        set s [::test::omemoclient::retractRomeo]
        set content [::test::omemoclient::v2Content $s]
        list [::test::omemoclient::tags $s] [::test::omemoclient::tags $content]
    } -result {{origin-id encrypted encryption store} {retract body fallback}}

test omemo-client-retract-hint-on-keeps-the-bare-copy {retract_hint "1", as unset, keeps the bare <retract/> beside a sealed retraction} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers v2
        c setting set -key retract_hint -value 1
        ::test::omemoclient::tags [::test::omemoclient::retractRomeo]
    } -result {origin-id encrypted retract encryption store}

test omemo-client-retract-hint-off-unsealable-sends-nothing {with retract_hint "0" a retraction that can never be sealed is not sent (the bare copy would be outside the envelope), and the message stands} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers v2
        c setting set -key retract_hint -value 0
        ::test::omemoclient::sendRomeo "mango"
        set ts [dict get [lindex [::test::omemoclient::romeoRows] end] timestamp]
        ::test::omemoclient::stubSeal TACKY_OMEMO_TERMINAL
        try {
            c conn clear
            c message retract -chat $::test::omemoclient::ROMEO -id [row_id_of c $::test::omemoclient::ROMEO $ts]
        } finally {
            ::test::omemoclient::unstubSeal
        }
        list [::test::omemoclient::retractionsToRomeo] \
            [dict get [lindex [::test::omemoclient::romeoRows] end] retracted]
    } -result {{} 0}

# ---- sealed receipts and markers, gated on the servers (S15) ------------------

# Answer the disco#info the client asked of $domain since the last clear,
# naming https://ns.another.im/hints/0#sealed-signals when $yes is 1, the
# old https://ns.another.im/push/sealed-signals/0 when it is "old" (read
# until the release after 1.4.0).
proc ::test::omemoclient::answerDisco {domain yes} {
    update
    foreach w [c conn get_written] {
        if {[dict get $w tag] ne "iq" || [xsearch $w -get @to] ne $domain} continue
        if {![llength [xsearch $w query -ns http://jabber.org/protocol/disco#info]]} continue
        c conn feed [j iq -type result -from $domain -to $::test::omemoclient::JFULL \
                -id [xsearch $w -get @id] {
            j query -ns http://jabber.org/protocol/disco#info {
                j identity -category server -type im
                if {$yes eq "old"} {
                    j feature -var https://ns.another.im/push/sealed-signals/0
                } elseif {$yes} {
                    j feature -var https://ns.another.im/hints/0#sealed-signals
                }
            }
        }]
    }
    update
}
# The signals written to romeo since the last clear: {tags sealed?} each.
proc ::test::omemoclient::signalsToRomeo {} {
    set out {}
    foreach s [c conn get_written] {
        if {[dict get $s tag] ne "message"
            || [jid bare [xsearch $s -get @to]] ne $::test::omemoclient::ROMEO} continue
        lappend out [::test::omemoclient::tags $s]
    }
    return $out
}
# Send a receipt and a displayed marker to romeo.
proc ::test::omemoclient::sendSignals {} {
    variable ROMEO
    c message SendMarker $ROMEO/garden received {urn:xmpp:receipts urn:xmpp:chat-markers:0} m1 $ROMEO
    c message SendMarker $ROMEO displayed urn:xmpp:chat-markers:0 m1 $ROMEO
}
proc ::test::omemoclient::signalsUp {ours theirs} {
    ::test::omemoclient::up
    # Our server's disco#info is asked as the stream comes up (caps), and
    # its answer shared: answered here, before the first signal.
    ::test::omemoclient::answerDisco capulet.lit $ours
    ::test::omemoclient::romeoOffers v2
    ::test::omemoclient::sendRomeo "warm"
    c conn clear
    # The first signals ask romeo's server and wait for its answer (sent
    # then, sealed or clear as it says), unless ours already said no.
    ::test::omemoclient::sendSignals
    set first [::test::omemoclient::signalsToRomeo]
    ::test::omemoclient::answerDisco montague.lit $theirs
    set ::test::omemoclient::answered [::test::omemoclient::signalsToRomeo]
    c conn clear
    ::test::omemoclient::sendSignals
    return $first
}

test omemo-client-signals-sealed-when-both-servers-say-so {in a chat on OMEMO 2, with our server and romeo's both naming https://ns.another.im/hints/0#sealed-signals, a receipt and a displayed marker go sealed: beside the ciphertext only the origin-id, the marker and <store/> (XEP-0420, interop#88 bug 4); the ones sent before romeo's server answered wait for it and go sealed then, none in the clear (interop#9 S15, interop#34)} \
    {*}$::test::omemoclient::common -body {
        set first [::test::omemoclient::signalsUp 1 1]
        set sent [lmap s [c conn get_written] {
            if {[dict get $s tag] ne "message"} continue
            set s
        }]
        list $first $::test::omemoclient::answered [::test::omemoclient::signalsToRomeo] \
            [lmap s $sent { ::test::omemoclient::tags [::test::omemoclient::v2Content $s] }]
    } -result {{} {{origin-id encrypted encryption store} {origin-id encrypted encryption store}} {{origin-id encrypted encryption store} {origin-id encrypted encryption store}} {{received received} displayed}}

test omemo-client-signals-sealed-when-a-server-names-the-old-feature {the old https://ns.another.im/push/sealed-signals/0 opens the gate as the new #sealed-signals does, from either server (read until the release after 1.4.0)} \
    {*}$::test::omemoclient::common -body {
        set first [::test::omemoclient::signalsUp old 1]
        list $first $::test::omemoclient::answered [::test::omemoclient::signalsToRomeo]
    } -result {{} {{origin-id encrypted encryption store} {origin-id encrypted encryption store}} {{origin-id encrypted encryption store} {origin-id encrypted encryption store}}}

test omemo-client-signals-sealed-when-the-peer-server-names-the-old-feature {our server naming the new #sealed-signals and romeo's the old name seal the signals too} \
    {*}$::test::omemoclient::common -body {
        set first [::test::omemoclient::signalsUp 1 old]
        list $first $::test::omemoclient::answered [::test::omemoclient::signalsToRomeo]
    } -result {{} {{origin-id encrypted encryption store} {origin-id encrypted encryption store}} {{origin-id encrypted encryption store} {origin-id encrypted encryption store}}}

# interop#88 bug 4: XEP-0420's business rules have the sender of an
# envelope add <store/> outside it, the server seeing nothing within; a
# sealed receipt went without one, as the clear receipt does.
test omemo-client-a-sealed-receipt-carries-the-store-hint \
    {interop#88 bug 4: a sealed <received/> has <store xmlns='urn:xmpp:hints'/> outside the envelope; the clear one still has none} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::signalsUp 1 1
        c conn clear
        c message SendMarker $::test::omemoclient::ROMEO/garden received urn:xmpp:receipts m2 $::test::omemoclient::ROMEO
        update
        set sealed [lindex [c conn get_written] end]
        c conn clear
        c message SendMarker $::test::omemoclient::ROMEO/garden received urn:xmpp:receipts m3
        set clear [lindex [c conn get_written] end]
        list [llength [xsearch $sealed store -ns urn:xmpp:hints]] \
            [llength [xsearch $sealed received -ns urn:xmpp:receipts]] \
            [::test::omemoclient::tags [::test::omemoclient::v2Content $sealed]] \
            [llength [xsearch $clear store -ns urn:xmpp:hints]]
    } -result {1 0 received 0}

# Our other device's call tier gets these as sent carbons: the sealed
# receipt it writes by itself says nobody read anything, <store/> or not.
test omemo-client-a-sealed-receipt-is-no-read-to-a-locked-device \
    {callinbox read_by_us of what this client really writes: a sealed <received/>, <displayed/> or reaction names no chat, a sealed message does, by the body beside it; the clear <displayed/> does, the clear <received/> does not} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::signalsUp 1 1
        c conn clear
        ::test::omemoclient::sendSignals
        c message SendReactions $::test::omemoclient::ROMEO m1 👍 r1 $::test::omemoclient::JBARE ""
        c message SendMarker $::test::omemoclient::ROMEO received urn:xmpp:receipts m3
        c message SendMarker $::test::omemoclient::ROMEO displayed urn:xmpp:chat-markers:0 m3
        c message send -chat $::test::omemoclient::ROMEO -body "a real answer"
        update
        lmap s [c conn get_written] {
            if {[dict get $s tag] ne "message"} continue
            list [expr {[xsearch $s encrypted -get node] ne "" ? "sealed" : "clear"}] \
                [llength [xsearch $s store -ns urn:xmpp:hints]] \
                [::tacky::callinbox::read_by_us $s [c cget -jid] sent]
        }
    } -result {{sealed 1 {}} {sealed 1 {}} {sealed 1 {}} {clear 0 {}} {clear 1 romeo@montague.lit} {sealed 1 romeo@montague.lit}}

test omemo-client-signals-clear-when-the-peer-server-does-not-say-so {romeo's server not naming the feature: the signals stay in the clear as before, the first ones once it answered (S15)} \
    {*}$::test::omemoclient::common -body {
        set first [::test::omemoclient::signalsUp 1 0]
        list $first $::test::omemoclient::answered [::test::omemoclient::signalsToRomeo]
    } -result {{} {{received received origin-id} {displayed origin-id store}} {{received received origin-id} {displayed origin-id store}}}

test omemo-client-signals-clear-when-our-server-does-not-say-so {our server not naming the feature: the signals stay in the clear as before (S15)} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::signalsUp 0 1
        ::test::omemoclient::signalsToRomeo
    } -result {{received received origin-id} {displayed origin-id store}}

test omemo-client-signals-clear-to-a-legacy-device {both servers naming the feature, a chat with a device on 0.3 alone still gets them in the clear: it has no envelope to read (S15)} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::answerDisco capulet.lit 1
        ::test::omemoclient::romeoOffers legacy
        ::test::omemoclient::sendRomeo "warm"
        c conn clear
        ::test::omemoclient::sendSignals
        ::test::omemoclient::answerDisco montague.lit 1
        c conn clear
        ::test::omemoclient::sendSignals
        ::test::omemoclient::signalsToRomeo
    } -result {{received received origin-id} {displayed origin-id store}}

test omemo-client-signals-asked-again-on-a-new-stream {the servers' answers last one stream: after a reconnect the servers are asked again and the first signals wait for their answers, none in the clear; answered, they go sealed (S15, interop#34)} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::signalsUp 1 1
        # The stream ends and a new one is ready: disco forgets what the
        # entities said, and so does the message module.
        c disco ForgetAnswers
        c message OnReady
        c conn clear
        ::test::omemoclient::sendSignals
        update
        set held [list [::test::omemoclient::signalsToRomeo] \
            [llength [lmap w [c conn get_written] {
                if {[dict get $w tag] ne "iq" || ![llength [xsearch $w query -ns http://jabber.org/protocol/disco#info]]} continue
                set w }]]]
        ::test::omemoclient::answerDisco capulet.lit 1
        set one [::test::omemoclient::signalsToRomeo]
        ::test::omemoclient::answerDisco montague.lit 1
        list $held $one [::test::omemoclient::signalsToRomeo]
    } -result {{{} 2} {} {{origin-id encrypted encryption store} {origin-id encrypted encryption store}}}

# interop#34 (S15 note): after every sign-in the peer's device lists are
# fetched again, and the first receipt went in the clear meanwhile.
test omemo-client-signals-held-for-keys-then-sealed {both servers naming the feature, a receipt and a marker while the chat's keys are not ready are held, nothing in the clear, and go sealed once omemo says the keys came} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::signalsUp 1 1
        c conn clear
        ::test::omemoclient::stubSeal TACKY_OMEMO_NOT_READY
        try {
            ::test::omemoclient::sendSignals
            update
            set before [::test::omemoclient::signalsToRomeo]
            set ::test::omemoclient::sealFails ""
            c message OnOmemoSessionReady -jid $::test::omemoclient::ROMEO
            update
        } finally {
            ::test::omemoclient::unstubSeal
        }
        list $before [::test::omemoclient::signalsToRomeo]
    } -result {{} {{origin-id encrypted encryption store} {origin-id encrypted encryption store}}}

test omemo-client-a-signal-dropped-for-its-keys-is-a-warning {a signal given up because the chat's keys never came is said at the warning level (the host's default), naming the chat and what was lost} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::signalsUp 1 1
        set hold $::tacky_message::SignalHoldMs
        set ::tacky_message::SignalHoldMs 50
        set saved [jlog cget -logproc]
        set ::test::omemoclient::logged {}
        jlog configure -logproc {apply {{opts} {
            set o [dict create {*}$opts]
            if {[string match "*not sent*" [dict getdef $o -text ""]]} {
                lappend ::test::omemoclient::logged [list [dict get $o -level] [dict get $o -text]]
            }
        }}}
        c conn clear
        ::test::omemoclient::stubSeal TACKY_OMEMO_NOT_READY
        try {
            ::test::omemoclient::sendSignals
            after 120 { set ::test::omemoclient::waited 1 }
            vwait ::test::omemoclient::waited
            update
        } finally {
            ::test::omemoclient::unstubSeal
            set ::tacky_message::SignalHoldMs $hold
            jlog configure -logproc $saved
        }
        list [llength $::test::omemoclient::logged] \
            [lsort -unique [lmap l $::test::omemoclient::logged { lindex $l 0 }]] \
            [string match "*$::test::omemoclient::ROMEO*" [lindex $::test::omemoclient::logged 0 1]]
    } -result {2 warning 1}

test omemo-client-signals-whose-keys-never-come-are-dropped {a signal still waiting for the chat's keys when its hold runs out is not sent at all, never in the clear; one whose servers never answered goes in the clear then, as before} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::signalsUp 1 1
        set hold $::tacky_message::SignalHoldMs
        set ::tacky_message::SignalHoldMs 50
        c conn clear
        ::test::omemoclient::stubSeal TACKY_OMEMO_NOT_READY
        try {
            ::test::omemoclient::sendSignals
            after 120 { set ::test::omemoclient::waited 1 }
            vwait ::test::omemoclient::waited
            update
            set keys [::test::omemoclient::signalsToRomeo]
            set ::test::omemoclient::sealFails ""
            c disco ForgetAnswers
            c message OnReady
            c conn clear
            ::test::omemoclient::sendSignals
            after 120 { set ::test::omemoclient::waited 1 }
            vwait ::test::omemoclient::waited
            update
        } finally {
            ::test::omemoclient::unstubSeal
            set ::tacky_message::SignalHoldMs $hold
        }
        # Their holds end in one millisecond or the next: any order is right.
        list $keys [lsort [::test::omemoclient::signalsToRomeo]]
    } -result {{} {{displayed origin-id store} {received received origin-id}}}

# ---- a sealed signal that need not be sent (message/tickwait.tcl) -------------

# $full online with a client that says $feature of itself.
proc ::test::omemoclient::online {full feature} {
    set q [j query -ns http://jabber.org/protocol/disco#info {
        j identity -category client -type pc -name [jid resource $full]
        j feature -var $feature
    }]
    c conn feed [j presence -from $full -to $::test::omemoclient::JFULL {
        j c -ns http://jabber.org/protocol/caps -hash sha-1 -node http://example.test \
            -ver [c caps HashDiscoQuery $q]
    }]
    foreach w [c conn get_written] {
        if {[xsearch $w -get @to] eq $full && [llength [xsearch $w query -ns http://jabber.org/protocol/disco#info]]} {
            c conn feed [j iq -type result -from $full -to $::test::omemoclient::JFULL \
                -id [xsearch $w -get @id] { j #as-is $q }]
        }
    }
    update
}
# Juliet and romeo contacts on OMEMO 2, both servers taking sealed signals,
# romeo online with libtacky ($peer ours) or another client; time stands still
# from here. With $phone our phone is online too: its handle in J2.
proc ::test::omemoclient::ticksUp {{phone 1} {peer ours}} {
    variable JFULL; variable JBARE; variable ROMEO; variable J2
    signalsUp 1 1
    romeoLearnsJuliet v2
    c conn feed [j iq -type set -id push1 -to $JFULL {
        j query -ns jabber:iq:roster { j item -jid $ROMEO -subscription both }
    }]
    online $ROMEO/garden [expr {$peer eq "ours" ? "https://ns.another.im/hints/0" : "urn:xmpp:receipts"}]
    set J2 ""
    if {$phone} {
        set J2 [ownPhone]
        online $JBARE/phone https://ns.another.im/hints/0
    }
    settleClient
    set ::test::omemoclient::Opened {}
    tacky::clock freeze
    c conn clear
}
proc ::test::omemoclient::ticksDown {} {
    variable J2
    if {$J2 ne ""} { $J2 destroy }
    set J2 ""
    tacky::clock thaw -drop
}
# Romeo writes $text and asks for a receipt and a marker: the message's id.
proc ::test::omemoclient::romeoAsks {text} {
    set s [romeoSends $text v2 {} [list [j request -ns urn:xmpp:receipts] [j markable -ns urn:xmpp:chat-markers:0]]]
    c conn feed $s
    settleClient
    xsearch $s -get @id
}
# What this device told romeo since the last clear: {received ID} or
# {displayed ID}, each as sent. An envelope opens once: what it held is kept.
proc ::test::omemoclient::told {} {
    variable ROMEO; variable JBARE; variable Opened
    set out {}
    foreach s [c conn get_written] {
        if {[dict get $s tag] ne "message" || [jid bare [xsearch $s -get @to]] ne $ROMEO} continue
        set enc [lindex [xsearch $s encrypted -ns urn:xmpp:omemo:2] 0]
        if {$enc eq ""} { lappend out clear; continue }
        # A key with no envelope (omemo's own).
        if {![llength [xsearch $enc payload]]} continue
        set id [xsearch $s -get @id]
        if {![dict exists $Opened $id]} {
            set el [lindex [dict get [v2Content $s] children] 0]
            dict set Opened $id [list [dict get $el tag] [xsearch $el -get @id]]
        }
        lappend out [dict get $Opened $id]
    }
    return $out
}
proc ::test::omemoclient::reads {text} {
    foreach r [romeoRows] {
        if {[dict get $r body] eq $text} { c message mark_displayed -chat $::test::omemoclient::ROMEO -id [dict get $r id] }
    }
}
proc ::test::omemoclient::received {id} {
    list [j received -ns urn:xmpp:receipts -id $id] [j received -ns urn:xmpp:chat-markers:0 -id $id]
}

test omemo-client-a-receipt-our-phone-has-sent-is-not-sent \
    {romeo's message reaches two devices of ours; the phone's sealed receipt comes as a sent carbon and this device sends none. One the phone says nothing of is answered here, within two seconds} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::ticksUp
        try {
            set a [::test::omemoclient::romeoAsks one]
            ::test::omemoclient::phoneSends $::test::omemoclient::J2 p1 [::test::omemoclient::received $a]
            tacky::clock advance 2000
            set out [list [::test::omemoclient::told]]
            set b [::test::omemoclient::romeoAsks two]
            tacky::clock advance 2000
            lappend out [expr {[::test::omemoclient::told] eq [list [list received $b]]}]
        } finally { ::test::omemoclient::ticksDown }
    } -result {{} 1}

test omemo-client-a-marker-stands-for-the-receipts-it-covers \
    {three messages come and the newest is read at once: one displayed marker goes to a contact on libtacky, no receipt. A contact on another client gets the receipts too: it may show no tick on the marker alone} \
    {*}$::test::omemoclient::common -body {
        set out {}
        foreach peer {ours other} {
            if {$peer eq "ours"} {
                ::test::omemoclient::ticksUp 0
            } else {
                ::test::omemoclient::online $::test::omemoclient::ROMEO/garden urn:xmpp:receipts
                c conn clear
            }
            foreach n {1 2 3} { set id [::test::omemoclient::romeoAsks $peer$n] }
            ::test::omemoclient::reads ${peer}3
            tacky::clock advance 2000
            lappend out [lsort [lmap t [::test::omemoclient::told] { lindex $t 0 }]]
        }
        return $out
    } -cleanup "::test::omemoclient::ticksDown\n[dict get $::test::omemoclient::common -cleanup]" \
    -result {displayed {displayed received received received}}

test omemo-client-a-receipt-stands-when-the-marker-is-of-an-older-message \
    {a marker for the first of two messages takes the place of the first one's receipt alone} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::ticksUp 0
        try {
            set a [::test::omemoclient::romeoAsks one]
            set b [::test::omemoclient::romeoAsks two]
            ::test::omemoclient::reads one
            tacky::clock advance 2000
            expr {[::test::omemoclient::told] eq [list [list displayed $a] [list received $b]]}
        } finally { ::test::omemoclient::ticksDown }
    } -result 1

test omemo-client-a-burst-of-markers-is-the-first-and-the-newest \
    {six messages shown one by one within half a second: the first is marked at once, then the newest as that is over, none of the others; a message shown later is marked at once} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::ticksUp 0
        try {
            set ids {}
            foreach n {1 2 3 4 5 6} {
                lappend ids [::test::omemoclient::romeoAsks m$n]
                ::test::omemoclient::reads m$n
                if {$n == 1} { set first [::test::omemoclient::told] }
                tacky::clock advance 80
            }
            tacky::clock advance 500
            set told [::test::omemoclient::told]
            tacky::clock advance 3000
            c conn clear
            set z [::test::omemoclient::romeoAsks later]
            ::test::omemoclient::reads later
            list [expr {$first eq [list [list displayed [lindex $ids 0]]]}] \
                [expr {$told eq [list [list displayed [lindex $ids 0]] [list displayed [lindex $ids 5]]]}] \
                [expr {[::test::omemoclient::told] eq [list [list displayed $z]]}]
        } finally { ::test::omemoclient::ticksDown }
    } -result {1 1 1}

test omemo-client-our-phone-s-marker-stands-for-our-receipts \
    {the phone, on which the chat is open, marks the newest of two messages read: this device sends no receipt for either} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::ticksUp
        try {
            ::test::omemoclient::romeoAsks one
            set b [::test::omemoclient::romeoAsks two]
            ::test::omemoclient::phoneSends $::test::omemoclient::J2 p1 \
                [list [j displayed -ns urn:xmpp:chat-markers:0 -id $b]]
            tacky::clock advance 2000
            ::test::omemoclient::told
        } finally { ::test::omemoclient::ticksDown }
    } -result {}

foreach {name how} {
    suspended {c suspend}
    closed    {c PublishStanza <Closing> -reason test}
} {
    test omemo-client-a-waiting-receipt-goes-as-the-link-is-$name \
        "a receipt that waits for our other device is sent before the link is $name, not lost" \
        {*}$::test::omemoclient::common -body [string map [list @HOW@ $how] {
            ::test::omemoclient::ticksUp
            try {
                set a [::test::omemoclient::romeoAsks one]
                set before [::test::omemoclient::told]
                catch {@HOW@}
                list $before [expr {[::test::omemoclient::told] eq [list [list received $a]]}]
            } finally { ::test::omemoclient::ticksDown }
        }] -result {{} 1}
}

test omemo-client-a-receipt-waits-over-a-drop \
    {the link drops while two receipts wait: nothing goes until it is back; the one the phone sent meanwhile is not sent then, the other is} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::ticksUp
        try {
            set a [::test::omemoclient::romeoAsks one]
            set b [::test::omemoclient::romeoAsks two]
            c bus publish <Interrupted>
            tacky::clock advance 5000
            set down [::test::omemoclient::told]
            c bus publish <Resumed>
            ::test::omemoclient::phoneSends $::test::omemoclient::J2 p1 [::test::omemoclient::received $a]
            tacky::clock advance 2000
            list $down [expr {[::test::omemoclient::told] eq [list [list received $b]]}]
        } finally { ::test::omemoclient::ticksDown }
    } -result {{} 1}

test omemo-client-a-lone-sleeping-device-answers-at-once \
    {no other device of ours online and the app not in use: the receipt goes at once, as the phone may be stopped before a timer runs} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::ticksUp 0
        try {
            c set_active 0
            set a [::test::omemoclient::romeoAsks one]
            expr {[::test::omemoclient::told] eq [list [list received $a]]}
        } finally { ::test::omemoclient::ticksDown }
    } -result 1

# ---- albums sealed in OMEMO 2 envelopes (since 1.3.0-rc1) --------------------
#
# Into a chat whose every device reads OMEMO 2, an album keeps its form: the
# announcement, a source message per file and the caption each in an OMEMO 2
# envelope, nothing of the album beside the ciphertext. A device on 0.3,
# which has no envelope, keeps the chat file by file.

# Three files the host uploaded encrypted, each with its hash.
proc ::test::omemoclient::albumFiles {} {
    set out {}
    foreach n {a b c} i {1 2 3} {
        lappend out [dict create \
            url "aesgcm://up.example/x/$n.jpg#[string repeat 0$i 12][string repeat cd 32]" \
            name $n.jpg size [expr {$i * 10}] mime image/jpeg \
            hash [binary encode base64 [string repeat $i 32]]]
    }
    return $out
}

# Juliet ready to write to romeo, whose devices are on the lists as
# romeoLists puts them ($legacy, $v2) or, by default, his one device on the
# :2 list alone; the keys warmed.
proc ::test::omemoclient::albumUp {{legacy {}} {v2 default}} {
    variable ROMEO; variable RDEV
    up
    if {$v2 eq "default"} {
        romeoOffers v2
    } else {
        romeoLists $legacy $v2
    }
    c omemo set_enabled -jid $ROMEO -value 1
    catch {c omemo encrypt_message $ROMEO warm-up}
    settleClient
    catch {c omemo encrypt_message $ROMEO warm-up}
    settleClient
    c conn clear
}

proc ::test::omemoclient::toRomeoAll {} {
    variable ROMEO
    lmap w [c conn get_written] {
        if {[dict get $w tag] ne "message" || [xsearch $w -get @to] ne $ROMEO} continue
        set w
    }
}

# The :2 <content/> of each of $stanzas as romeo's device reads it, in order.
proc ::test::omemoclient::contents {stanzas} {
    variable JBARE
    learnJuliet $::R v2
    lmap s $stanzas {
        set c ""
        foreach e [xsearch $s encrypted] {
            if {[::xmpp::client::omemo::profileOf $e] ne "v2"} continue
            set d [$::R decrypt $JBARE [::xmpp::client::omemo::encFromNode $e]]
            if {[dict get $d status] ne "ok"} { set c [dict get $d status]; break }
            set c [lindex [xsearch [::tacky::core::xml::parse \
                [encoding convertfrom utf-8 [dict get $d plaintext]]] content] 0]
        }
        set c
    }
}

# A stanza with its ciphertext left out, as text: what the servers read.
proc ::test::omemoclient::clearPart {s} {
    dict set s children [lmap c [dict get $s children] {
        if {[dict get $c tag] eq "encrypted"} continue
        set c
    }]
    ::tacky::core::xml::write $s
}

test omemo-client-album-is-sealed-in-v2-envelopes {an album of three files to a peer on OMEMO 2 alone is an announcement, three source messages and the caption, each an OMEMO 2 message: the shares, hashes, references, keys and caption inside the envelopes, nothing album-shaped beside them; the row is one album, encrypted} \
    {*}$::test::omemoclient::common -body {
        set ROMEO $::test::omemoclient::ROMEO
        ::test::omemoclient::albumUp
        set files [::test::omemoclient::albumFiles]
        c message send_album -chat $ROMEO -files $files -caption "our trip"
        ::test::omemoclient::settleClient
        set ss [::test::omemoclient::toRomeoAll]
        set cs [::test::omemoclient::contents $ss]
        lassign $ss a
        lassign $cs ca c1 c2 c3 cc
        set aid [xsearch $a -get @id]
        set leaks {}
        foreach s $ss {
            set clear [::test::omemoclient::clearPart $s]
            foreach w {file-sharing urn:xmpp:sfs attach-to aesgcm "our trip" urn:xmpp:bob cid: up.example esfs} {
                if {[string first $w $clear] >= 0} { lappend leaks $w }
            }
            foreach f $files {
                if {[string first [dict get $f hash] $clear] >= 0} { lappend leaks hash }
            }
        }
        set row [lindex [::test::omemoclient::latest $ROMEO] 0]
        list [llength $ss] \
            [lmap s $ss { lmap e [xsearch $s encrypted] {::xmpp::client::omemo::profileOf $e} }] \
            [lsort -unique $leaks] \
            [expr {[xsearch $a body -get body] eq [format $::xmpp::client::omemo::FALLBACK_ALBUM 3]}] \
            [llength [xsearch $a store -ns urn:xmpp:hints]] \
            [xsearch $ca body -get body] \
            [llength [xsearch $ca file-sharing -ns urn:xmpp:sfs:0]] \
            [llength [xsearch $ca file-sharing -ns urn:xmpp:sfs:0 sources]] \
            [expr {[xsearch $ca file-sharing -ns urn:xmpp:sfs:0 file hash -gather body]
                eq [lmap f $files { dict get $f hash }]}] \
            [lmap c [list $c1 $c2 $c3] {
                expr {[xsearch $c attach-to -ns urn:xmpp:message-attaching:1 -get @id] eq $aid} }] \
            [expr {[lmap c [list $c1 $c2 $c3] { xsearch $c sources -ns urn:xmpp:sfs:0 -get @id }]
                eq [lmap f [xsearch $ca file-sharing -ns urn:xmpp:sfs:0] { xsearch $f -get @id }]}] \
            [lmap c [list $c1 $c2 $c3] {
                llength [xsearch $c sources -ns urn:xmpp:sfs:0 encrypted -ns urn:xmpp:esfs:0] }] \
            [expr {[lmap c [list $c1 $c2 $c3] { xsearch $c body -get body }]
                eq [lmap f $files { dict get $f url }]}] \
            [lmap s [lrange $ss 1 3] { xsearch $s no-push -ns https://ns.another.im/hints/0 -get @kind }] \
            [xsearch $cc body -get body] \
            [expr {[xsearch $cc attach-to -ns urn:xmpp:message-attaching:1 -get @id] eq $aid}] \
            [llength [::test::omemoclient::latest $ROMEO]] \
            [dict get $row encryption] [llength [dict get $row content attachments]] \
            [dict get $row content caption] [dict get $row server_status]
    } -result {5 {v2 v2 v2 v2 v2} {} 1 1 {} 3 0 1 {1 1 1} 1 {1 1 1} 1 {sources sources sources} {our trip} 1 1 omemo 3 {our trip} pending}

test omemo-client-album-from-a-v2-peer-is-one-album-row {an album romeo seals in OMEMO 2 envelopes -- the announcement, the three sources attached to it (one's no-push hint in the old namespace), the caption -- is one encrypted row with three files, each the encrypted file's url, and the caption} \
    {*}$::test::omemoclient::common -body {
        set ROMEO $::test::omemoclient::ROMEO
        ::test::omemoclient::albumUp
        ::test::omemoclient::learnJuliet $::R v2
        set files [::test::omemoclient::albumFiles]
        set shares {}
        set i 0
        foreach f $files {
            incr i
            lappend shares [j file-sharing -ns urn:xmpp:sfs:0 -id s$i {
                j file -ns urn:xmpp:file:metadata:0 {
                    j media-type -body [dict get $f mime]
                    j name -body [dict get $f name]
                    j size -body [dict get $f size]
                    j hash -ns urn:xmpp:hashes:2 -algo sha-256 -body [dict get $f hash]
                }
            }]
        }
        c conn feed [::test::omemoclient::romeoSends "" v2 {} $shares]
        set aid m$::test::omemoclient::seq
        set i 0
        foreach f $files {
            incr i
            set enc [c message shares esfs [dict get $f url]]
            # The first source's hint in the old namespace (push-hint/0, read
            # until the release after 1.4.0): beside the ciphertext as before.
            set hns [expr {$i == 1 ? "https://ns.another.im/push-hint/0" : "https://ns.another.im/hints/0"}]
            c conn feed [::test::omemoclient::romeoSends [dict get $f url] v2 \
                [list [j no-push -ns $hns -kind sources]] \
                [list [j attach-to -ns urn:xmpp:message-attaching:1 -id $aid] \
                      [j sources -ns urn:xmpp:sfs:0 -id s$i { j #as-is $enc }] \
                      [j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:sfs:0 { j body }]]]
        }
        c conn feed [::test::omemoclient::romeoSends "our trip" v2 {} \
            [list [j attach-to -ns urn:xmpp:message-attaching:1 -id $aid] \
                  [j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:sfs:0 { j body }]]]
        ::test::omemoclient::settleClient
        set rows [::test::omemoclient::said $ROMEO]
        set row [lindex $rows 0]
        list [llength $rows] [dict get $row encryption] \
            [expr {[lmap a [dict get $row content attachments] { dict get $a url }]
                eq [lmap f $files { dict get $f url }]}] \
            [dict get $row content caption]
    } -result {1 omemo 1 {our trip}}

test omemo-client-album-to-a-chat-with-a-legacy-device-goes-file-by-file {a peer with a device on the 0.3 list alone beside his :2 one has no envelope on it: the album goes file by file, three file messages and the caption attached to the last, and is one album row here with the three files and the caption (interop#88 bug 9)} \
    {*}$::test::omemoclient::common -body {
        set ROMEO $::test::omemoclient::ROMEO
        set h [::test::omemoclient::romeoDevice 5151]
        ::test::omemoclient::albumUp [list 5151] [list $::test::omemoclient::RDEV]
        set files [::test::omemoclient::albumFiles]
        c message send_album -chat $ROMEO -files $files -caption "our trip"
        ::test::omemoclient::settleClient
        set rows [::test::omemoclient::said $ROMEO]
        set row [lindex $rows 0]
        set ss [::test::omemoclient::toRomeoAll]
        ::test::omemoclient::learnJuliet $h legacy
        set reads [lmap s $ss { ::test::omemoclient::readsAs $h $s legacy }]
        set ids [lmap s $ss { xsearch $s -get @id }]
        set cap [lindex [::test::omemoclient::contents $ss] 3]
        list [llength $rows] [dict get $row encryption] \
            [expr {[lmap a [dict get $row content attachments] { dict get $a url }]
                eq [lmap f $files { dict get $f url }]}] \
            [dict get $row content caption] \
            [llength $ss] [llength [lsort -unique $ids]] \
            [expr {[lrange $reads 0 2] eq [lmap f $files { dict get $f url }]}] [lindex $reads 3] \
            [expr {[xsearch $cap attach-to -get @id] eq [lindex $ids 2]}] \
            [expr {[lindex $ids 0] eq [dict get [lindex [::test::omemoclient::romeoRows] 0] own_id]}]
    } -result {1 omemo 1 {our trip} 4 4 1 {our trip} 1 1}

test omemo-client-album-file-by-file-retract-retracts-every-message {retracting an album that went file by file to a chat with a 0.3 device retracts its three file messages and its caption (interop#88 bug 9)} \
    {*}$::test::omemoclient::common -body {
        set ROMEO $::test::omemoclient::ROMEO
        ::test::omemoclient::romeoDevice 5151
        ::test::omemoclient::albumUp [list 5151] [list $::test::omemoclient::RDEV]
        c message send_album -chat $ROMEO -files [::test::omemoclient::albumFiles] -caption "our trip"
        ::test::omemoclient::settleClient
        set sent [lmap s [::test::omemoclient::toRomeoAll] { xsearch $s -get @id }]
        c conn clear
        c message retract -chat $ROMEO -id [dict get [lindex [::test::omemoclient::said $ROMEO] 0] id]
        ::test::omemoclient::settleClient
        set ss [lmap s [::test::omemoclient::toRomeoAll] { if {![llength [xsearch $s retract]]} continue; set s }]
        set named [lmap s $ss { xsearch $s retract -ns urn:xmpp:message-retract:1 -get @id }]
        list [llength $ss] [expr {[lsort $named] eq [lsort $sent]}] \
            [dict get [lindex [::test::omemoclient::said $ROMEO] 0] retracted]
    } -result {4 1 1}

test omemo-client-album-file-by-file-archived-copy-is-the-album {the archive's copy of a file message an album of ours went out as, file by file, is the album row's duplicate: no row of its own and nothing unreadable (interop#88 bug 9)} \
    {*}$::test::omemoclient::common -body {
        set ROMEO $::test::omemoclient::ROMEO
        ::test::omemoclient::romeoDevice 5151
        ::test::omemoclient::albumUp [list 5151] [list $::test::omemoclient::RDEV]
        c message send_album -chat $ROMEO -files [::test::omemoclient::albumFiles]
        ::test::omemoclient::settleClient
        set ss [::test::omemoclient::toRomeoAll]
        set second [lindex $ss 1]
        set id [xsearch $second -get @id]
        set v [c message Classify $ROMEO $second [clock microseconds] [list mam-f2 $id $id] server 1]
        list [llength $ss] [dict get $v verdict] \
            [expr {[dict get $v stored_ts] == [dict get [lindex [::test::omemoclient::said $ROMEO] 0] timestamp]}] \
            [llength [::test::omemoclient::romeoRows]]
    } -result {3 duplicate 1 1}

test omemo-client-album-under-modern-keeps-its-form {a chat set to OMEMO 2 alone leaves a device on 0.3 alone out of every send, so the album keeps its sealed form} \
    {*}$::test::omemoclient::common -body {
        set ROMEO $::test::omemoclient::ROMEO
        ::test::omemoclient::romeoDevice 5151
        c omemo set_mode -jid $ROMEO -mode modern
        ::test::omemoclient::albumUp [list 5151] [list $::test::omemoclient::RDEV]
        c message send_album -chat $ROMEO -files [::test::omemoclient::albumFiles]
        ::test::omemoclient::settleClient
        set rows [::test::omemoclient::said $ROMEO]
        list [llength $rows] [llength [dict get [lindex $rows 0] content attachments]] \
            [llength [::test::omemoclient::toRomeoAll]]
    } -result {1 3 4}

# Each of the <content/>s $cs sent again by romeo in his own envelope, the
# <attach-to/> pointed at his own announcement (the first).
proc ::test::omemoclient::resealAsRomeo {cs} {
    set aid ""
    foreach c $cs {
        set inner [lmap n [dict get $c children] {
            if {[dict get $n tag] eq "body"} continue
            if {[dict get $n tag] eq "attach-to"} { dict set n attrs id $aid }
            set n
        }]
        c conn feed [romeoSends [xsearch $c body -get body] v2 {} $inner]
        if {$aid eq ""} { set aid m$::test::omemoclient::seq }
    }
}

test omemo-client-our-sealed-album-reads-back-as-one-album {our own sealed album, its envelopes' contents sent back by romeo as his (the way another device of ours reads ours), is one encrypted row with the three files' encrypted urls and the caption} \
    {*}$::test::omemoclient::common -body {
        set ROMEO $::test::omemoclient::ROMEO
        ::test::omemoclient::albumUp
        set files [::test::omemoclient::albumFiles]
        c message send_album -chat $ROMEO -files $files -caption "our trip"
        ::test::omemoclient::settleClient
        set cs [::test::omemoclient::contents [::test::omemoclient::toRomeoAll]]
        ::test::omemoclient::resealAsRomeo $cs
        ::test::omemoclient::settleClient
        set in [lmap r [::test::omemoclient::said $ROMEO] {
            if {[dict get $r is_outgoing]} continue
            set r
        }]
        set row [lindex $in 0]
        list [llength $in] [dict get $row encryption] \
            [expr {[lmap a [dict get $row content attachments] { dict get $a url }]
                eq [lmap f $files { dict get $f url }]}] \
            [dict get $row content caption]
    } -result {1 omemo 1 {our trip}}

# ---- reactions sealed where every device is on OMEMO 2 (since 1.5.0) ----------
#
# A reaction goes as the chat's messages do, whatever the servers say of
# sealed signals: in an OMEMO 2 envelope where every device it is keyed for
# reads one, in the clear where one is on 0.3 alone, never both.

# Romeo's "mango" in the chat, his devices as romeoLists puts them ($legacy,
# $v2; his one device on the :2 list by default), the keys warmed: the wire id
# of his message.
proc ::test::omemoclient::mango {{legacy {}} {v2 default}} {
    variable ROMEO; variable RDEV
    up
    caughtUp
    if {$v2 eq "default"} { set v2 [list $RDEV] }
    romeoLists $legacy $v2
    set p [expr {[llength $v2] ? "v2" : "legacy"}]
    romeoLearnsJuliet $p
    set s [romeoSends "mango" $p]
    c conn feed $s
    settleClient
    sendRomeo "warm"
    c conn clear
    return [xsearch $s -get @id]
}
# The archive's answers to a reconnect, to the run's end: $peek to its
# newest page, $walk to the walk.
proc ::test::omemoclient::runAnswered {peek walk} {
    set ::_client c
    for {set n 0} {$n < 8} {incr n} {
        set iq [tacky_account_query]
        if {$iq eq "" || [tacky_mam_answered $iq]} return
        if {[tacky_mam_rsm $iq before]} {
            tacky_mam_answer $iq $peek false ::c
        } else {
            tacky_mam_answer $iq $walk true ::c
        }
    }
}
# Our `react` to his mango; what of the call failed, "" for nothing.
proc ::test::omemoclient::reactMango {args} {
    variable ROMEO
    set id [dict get [lindex [said $ROMEO] 0] id]
    set out ""
    foreach e $args {
        if {[catch {c message react -chat $ROMEO -id $id -emoji $e} err]} { set out $err }
    }
    update
    return $out
}
# {emoji mine} of each reaction on his mango as the row has it.
proc ::test::omemoclient::onMango {} {
    set out {}
    dict for {e r} [dict getdef [lindex [said $::test::omemoclient::ROMEO] 0] reactions {}] {
        lappend out $e [dict get $r mine]
    }
    return $out
}
# {target emojis} of a <reactions/> in $node, "" for none.
proc ::test::omemoclient::reactionIn {node} {
    if {$node eq ""} return
    set r [lindex [xsearch $node reactions -ns urn:xmpp:reactions:0] 0]
    if {$r eq ""} return
    list [xsearch $r -get @id] [xsearch $r reaction -gather body]
}
# What went to romeo with no body: not the messages a reconnect sends again.
proc ::test::omemoclient::bodilessToRomeo {} {
    lmap s [toRomeo] { if {[llength [xsearch $s body]]} continue; set s }
}
proc ::test::omemoclient::reactionNode {id args} {
    j reactions -ns urn:xmpp:reactions:0 -id $id { foreach e $args { j reaction -body $e } }
}

test omemo-client-a-reaction-is-sealed-in-an-omemo-2-chat {our reaction in a chat on OMEMO 2 goes in one :2 envelope though no server names sealed signals: the message and the emoji inside, beside the ciphertext the origin-id, the XEP-0380 marker and <store/> alone; no body either side, so a locked device counts no message of it} \
    {*}$::test::omemoclient::common -body {
        set id [::test::omemoclient::mango]
        ::test::omemoclient::reactMango 👍
        set out [::test::omemoclient::toRomeo]
        set s [lindex $out 0]
        set clear [::test::omemoclient::clearPart $s]
        set got [::test::omemoclient::v2Content $s]
        dict set s attrs from $::test::omemoclient::ROMEO/garden
        list [llength $out] [::test::omemoclient::tags $s] [::test::omemoclient::StanzaProfilesOf $s] \
            [expr {[string first $id $clear] >= 0}] [expr {[string first 👍 $clear] >= 0}] \
            [string first reactions $clear] \
            [::test::omemoclient::tags $got] [expr {[::test::omemoclient::reactionIn $got] eq [list $id 👍]}] \
            [::tacky::callinbox::notice $s $::test::omemoclient::JBARE ""] \
            [::test::omemoclient::onMango]
    } -result {1 {origin-id encrypted encryption store} v2 0 0 -1 reactions 1 {} {👍 1}}

test omemo-client-a-reaction-changed-and-taken-back-is-sealed {two emojis, one of them taken back, then the other: each time the whole set, each in one envelope, the last empty, and the chat stays on OMEMO 2} \
    {*}$::test::omemoclient::common -body {
        set id [::test::omemoclient::mango]
        ::test::omemoclient::reactMango 👍 🎉 👍 🎉
        set out [::test::omemoclient::toRomeo]
        c conn clear
        list [lmap s $out {
                set got [::test::omemoclient::reactionIn [::test::omemoclient::v2Content $s]]
                if {[lindex $got 0] ne $id} { error "another message: $got" }
                lindex $got 1 }] \
            [llength [lmap s $out { if {[xsearch $s reactions -ns urn:xmpp:reactions:0] eq ""} continue; set s }]] \
            [::test::omemoclient::onMango] \
            [::test::omemoclient::StanzaProfilesOf [::test::omemoclient::sendRomeo "after"]]
    } -result {{👍 {👍 🎉} 🎉 {}} 0 {} v2}

test omemo-client-a-reaction-stays-clear-to-a-0.3-device {a chat on 0.3 alone, and one with a device on the 0.3 list alone beside one on OMEMO 2, get the reaction once, in the clear: that device could read it nowhere else} \
    {*}$::test::omemoclient::common -body {
        set out {}
        set dev $::test::omemoclient::RDEV
        ::test::omemoclient::mango [list $dev] {}
        ::test::omemoclient::reactMango 👍
        lappend out [lmap s [::test::omemoclient::toRomeo] { ::test::omemoclient::tags $s }]
        ::test::omemoclient::romeoDevice 4343
        ::test::omemoclient::romeoLists [list $dev 4343] [list $dev]
        foreach p {legacy v2} {
            c omemo FetchDevicelist $::test::omemoclient::ROMEO $p [list apply {args {}}]
        }
        ::test::omemoclient::settleClient
        lappend out [::test::omemoclient::StanzaProfilesOf [::test::omemoclient::sendRomeo "both"]]
        c conn clear
        ::test::omemoclient::reactMango 🎉
        lappend out [lmap s [::test::omemoclient::toRomeo] { ::test::omemoclient::tags $s }]
    } -result {{{origin-id reactions store}} {v2 legacy} {{origin-id reactions store}}}

test omemo-client-a-sealed-reaction-changed-past-a-0.3-device {our reaction went out sealed, then romeo gets a device on OMEMO 0.3 alone: a change of it and taking it back go in one stanza, sealed for his OMEMO 2 devices, which refuse a clear one in place of a sealed, with the same set in the clear beside it for the other and no XEP-0380 hint; waiting for keys and a restart in between do not change that} \
    {*}$::test::omemoclient::common -body {
        set out {}
        set id [::test::omemoclient::mango]
        ::test::omemoclient::reactMango 👍
        ::test::omemoclient::romeoDevice 4343
        set dev $::test::omemoclient::RDEV
        ::test::omemoclient::romeoLists [list $dev 4343] [list $dev]
        foreach p {legacy v2} {
            c omemo FetchDevicelist $::test::omemoclient::ROMEO $p [list apply {args {}}]
        }
        ::test::omemoclient::settleClient
        ::test::omemoclient::sendRomeo "both"
        c conn clear
        set look {{id} { lmap s [::test::omemoclient::toRomeo] {
            set in [::test::omemoclient::reactionIn [::test::omemoclient::v2Content $s]]
            set beside [::test::omemoclient::reactionIn $s]
            list [::test::omemoclient::tags $s] [expr {[lindex $in 0] eq $id && $in eq $beside}] [lindex $in 1]
        } }}
        ::test::omemoclient::reactMango 🎉
        lappend out {*}[apply $look $id]
        c conn clear
        ::test::omemoclient::stubSeal TACKY_OMEMO_NOT_READY
        try { ::test::omemoclient::reactMango 👍 🎉 } finally { ::test::omemoclient::unstubSeal }
        set [c.message.changes info vars Kept] {}
        c.message ReadHeldReactions
        c message FlushHeldReactions
        update
        lappend out {*}[apply $look $id]
        # A reaction to another message, none of ours sealed there: clear alone.
        c conn clear
        c message react -chat $::test::omemoclient::ROMEO -emoji 👍 \
            -id [dict get [lindex [::test::omemoclient::said $::test::omemoclient::ROMEO] end] id]
        update
        lappend out [lmap s [::test::omemoclient::toRomeo] { ::test::omemoclient::tags $s }]
    } -result {{{origin-id encrypted reactions store} 1 {👍 🎉}} {{origin-id encrypted reactions store} 1 {}} {{origin-id reactions store}}}

test omemo-client-a-reaction-stays-clear-past-our-own-0.3-device {a peer on OMEMO 2 and our own other device on 0.3 alone: the reaction goes once, in the clear, which that device reads by carbon} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::mango
        set me [c omemo device_id]
        set J $::test::omemoclient::JBARE
        set J2 [omemo_peer $J 777]
        srv put $J [::xmpp::client::omemo::devicesNode legacy] current \
            [::xmpp::client::omemo::deviceListToNode legacy [list $me 777]]
        srv put $J [::xmpp::client::omemo::bundlesNode legacy 777] current \
            [::xmpp::client::omemo::bundleToNode [$J2 bundle legacy]]
        c omemo FetchDevicelist $J legacy [list apply {args {}}]
        ::test::omemoclient::settleClient
        ::test::omemoclient::sendRomeo "warm"
        c conn clear
        ::test::omemoclient::reactMango 👍
        $J2 destroy
        lmap s [::test::omemoclient::toRomeo] { ::test::omemoclient::tags $s }
    } -result {{origin-id reactions store}}

test omemo-client-a-reaction-waits-for-the-keys {reactions while the chat's keys are fetched wait as a message does, with no end to the wait, nothing in the clear; when the keys come the newest set goes, once, sealed} \
    {*}$::test::omemoclient::common -body {
        set id [::test::omemoclient::mango]
        set hold $::tacky_message::SignalHoldMs
        set ::tacky_message::SignalHoldMs 20
        ::test::omemoclient::stubSeal TACKY_OMEMO_NOT_READY
        try {
            ::test::omemoclient::reactMango 👍 🎉
            after 60 { set ::test::omemoclient::waited 1 }
            vwait ::test::omemoclient::waited
            set out [list [llength [::test::omemoclient::toRomeo]] [::test::omemoclient::onMango]]
            set ::test::omemoclient::sealFails ""
            c message OnOmemoSessionReady -jid $::test::omemoclient::ROMEO
            c message OnOmemoSessionReady -jid $::test::omemoclient::ROMEO
            update
        } finally {
            ::test::omemoclient::unstubSeal
            set ::tacky_message::SignalHoldMs $hold
        }
        set sent [::test::omemoclient::toRomeo]
        lappend out [llength $sent] [lindex [::test::omemoclient::reactionIn \
            [::test::omemoclient::v2Content [lindex $sent 0]]] 1] \
            [[c store] module_prefix [c account_id] reactions_held ""]
    } -result {0 {👍 1 🎉 1} 1 {👍 🎉} {}}

test omemo-client-a-reaction-to-a-peer-without-omemo-waits-for-that-word {before romeo's device lists are read a reaction waits, as a message does; read empty (he has no OMEMO), it goes in the clear, once} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::caughtUp
        c conn feed [j message -from $::test::omemoclient::ROMEO/pc -to $::test::omemoclient::JFULL -type chat -id plain1 {
            j body -body "no omemo here"
        }]
        c conn clear
        ::test::omemoclient::reactMango 👍
        set out [list [llength [::test::omemoclient::toRomeo]]]
        ::test::omemoclient::settleClient
        lappend out {*}[lmap s [::test::omemoclient::toRomeo] { ::test::omemoclient::tags $s }] [::test::omemoclient::onMango]
    } -result {0 {origin-id reactions store} {👍 1}}

test omemo-client-a-waiting-reaction-is-sent-once-when-its-sealing-tells-of-keys {a waiting reaction whose sealing itself publishes that keys are ready goes once} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::mango
        ::test::omemoclient::stubSeal TACKY_OMEMO_NOT_READY
        try {
            ::test::omemoclient::reactMango 👍
            set ::test::omemoclient::sealFails ""
            set ::test::omemoclient::nested 0
            mock_proc ::tacky_omemo encrypt_bodiless {args} {
                if {[incr ::test::omemoclient::nested] == 1} {
                    $options(-client) message OnOmemoSessionReady -jid $::test::omemoclient::ROMEO
                }
                $self encrypt_bodiless.real {*}$args
            }
            c message OnOmemoSessionReady -jid $::test::omemoclient::ROMEO
            update
        } finally {
            ::test::omemoclient::unstubSeal
        }
        llength [::test::omemoclient::toRomeo]
    } -result 1

test omemo-client-a-waiting-reaction-survives-a-restart {a reaction still waiting for keys when the client goes is sent sealed, under its id, by the next one once the archive is read; one our other device changed meanwhile is dropped, never sent over the newer set} \
    {*}$::test::omemoclient::common -body {
        set id [::test::omemoclient::mango]
        set out {}
        foreach newer {0 1} {
            ::test::omemoclient::stubSeal TACKY_OMEMO_NOT_READY
            try {
                ::test::omemoclient::reactMango [lindex {👍 🎉} $newer]
            } finally {
                ::test::omemoclient::unstubSeal
            }
            set rid [lindex [set [c.message.changes info vars Kept]] 0]
            set [c.message.changes info vars Kept] {}
            c OnDisconnect gone
            c conn clear
            c.message ReadHeldReactions
            c conn fire_ready 0
            ::test::omemoclient::settleClient
            lappend out [llength [::test::omemoclient::bodilessToRomeo]]
            set results {}
            if {$newer} {
                set J2 [::test::omemoclient::ownPhone]
                set theirs [::test::omemoclient::phoneStanza $J2 other [list [::test::omemoclient::reactionNode $id 🙈]]]
                $J2 destroy
                lappend results [j result -ns urn:xmpp:mam:2 -id arc-newer {
                    j forwarded -ns urn:xmpp:forward:0 {
                        j delay -ns urn:xmpp:delay -stamp [clock format [expr {[clock seconds] + 5}] \
                            -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
                        j #as-is $theirs
                    }
                }]
            }
            ::test::omemoclient::runAnswered {} $results
            ::test::omemoclient::settleClient
            set sent [::test::omemoclient::bodilessToRomeo]
            lappend out [lmap s $sent { list [expr {[xsearch $s -get @id] eq $rid}] \
                [::test::omemoclient::tags $s] \
                [lindex [::test::omemoclient::reactionIn [::test::omemoclient::v2Content $s]] 1] }]
        }
        lappend out [::test::omemoclient::onMango] \
            [[c store] module_prefix [c account_id] reactions_held ""]
    } -result {0 {{1 {origin-id encrypted encryption store} 👍}} 0 {} {🙈 1} {}}

test omemo-client-a-reaction-nobody-can-read-is-refused {where the encryption reaches nobody a reaction is an error, nothing goes in the clear and the row keeps the set it had; one that waited for keys and then finds nobody, or whose chat is switched to the clear meanwhile, is put back} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::mango
        ::test::omemoclient::reactMango 👍
        c conn clear
        set out {}
        ::test::omemoclient::stubSeal {TACKY_OMEMO_TERMINAL UNTRUSTED}
        try {
            lappend out [string match "the reaction was not sent: *" [::test::omemoclient::reactMango 🎉]] \
                [::test::omemoclient::onMango]
            set ::test::omemoclient::sealFails TACKY_OMEMO_NOT_READY
            ::test::omemoclient::reactMango 🎉 🙈
            lappend out [::test::omemoclient::onMango]
            set ::test::omemoclient::sealFails {TACKY_OMEMO_TERMINAL UNTRUSTED}
            c message FlushHeldReactions
            lappend out [::test::omemoclient::onMango]
            set ::test::omemoclient::sealFails TACKY_OMEMO_NOT_READY
            ::test::omemoclient::reactMango 🎉
            c omemo set_enabled -jid $::test::omemoclient::ROMEO -value 0
            update
            lappend out [::test::omemoclient::onMango]
        } finally {
            ::test::omemoclient::unstubSeal
        }
        lappend out [llength [::test::omemoclient::toRomeo]]
    } -result {1 {👍 1} {👍 1 🎉 1 🙈 1} {👍 1} {👍 1} 0}

test omemo-client-a-refused-sealed-reaction-is-put-back {romeo's client answering our sealed reaction with an error puts our set back (XEP-0444 3.3)} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::mango
        ::test::omemoclient::reactMango 👍
        set rid [xsearch [lindex [::test::omemoclient::toRomeo] 0] -get @id]
        set out [list [::test::omemoclient::onMango]]
        c conn feed [j message -type error -id $rid -from $::test::omemoclient::ROMEO -to $::test::omemoclient::JFULL {
            j error -type modify { j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        update
        lappend out [::test::omemoclient::onMango]
    } -result {{👍 1} {}}

test omemo-client-a-sealed-reaction-before-its-message {a sealed reaction to a message not stored yet is kept, and is on it when it comes} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::mango
        set next m[expr {$::test::omemoclient::seq + 2}]
        c conn feed [::test::omemoclient::romeoSendsBodiless [list [::test::omemoclient::reactionNode $next 👍 🎉]]]
        ::test::omemoclient::settleClient
        set s [::test::omemoclient::romeoSends "late" v2]
        c conn feed $s
        ::test::omemoclient::settleClient
        list [expr {[xsearch $s -get @id] eq $next}] \
            [dict keys [dict get [lindex [::test::omemoclient::said $::test::omemoclient::ROMEO] end] reactions]]
    } -result {1 {👍 🎉}}

test omemo-client-our-other-devices-sealed-reaction {our other device's sealed reaction, by its sent carbon, is ours on the message, and its empty set takes it back} \
    {*}$::test::omemoclient::common -body {
        set id [::test::omemoclient::mango]
        set J2 [::test::omemoclient::ownPhone]
        ::test::omemoclient::phoneSends $J2 phone1 [list [::test::omemoclient::reactionNode $id 👍]]
        set out [list [::test::omemoclient::onMango]]
        ::test::omemoclient::phoneSends $J2 phone2 [list [::test::omemoclient::reactionNode $id]]
        $J2 destroy
        lappend out [::test::omemoclient::onMango] [llength [::test::omemoclient::romeoRows]]
    } -result {{👍 1} {} 2}

test omemo-client-a-sealed-reaction-from-the-archive {a sealed reaction read first from the archive lands on the message, by its sender, and makes no row} \
    {*}$::test::omemoclient::common -body {
        set id [::test::omemoclient::mango]
        set m [::test::omemoclient::romeoSendsBodiless [list [::test::omemoclient::reactionNode $id 👍]]]
        set rn [j result -ns urn:xmpp:mam:2 -id [xsearch $m stanza-id -get @id] {
            j forwarded -ns urn:xmpp:forward:0 {
                j delay -ns urn:xmpp:delay -stamp [clock format [tacky::clock seconds] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
                j #as-is $m
            }
        }]
        c conn fire_interrupted "connection reset"
        c conn fire_ready 0
        ::test::omemoclient::runAnswered [list $rn] [list $rn]
        list [::test::omemoclient::onMango] [llength [::test::omemoclient::said $::test::omemoclient::ROMEO]]
    } -result {{👍 0} 2}

# A signal opened live is not opened again from an archive whose copy does
# not repeat the stanza-id inside (Prosody's): the result's own id says it.
test omemo-client-a-sealed-reaction-opened-live-is-known-by-the-archives-id {romeo's sealed reaction opened live is known in the archive by the result's id though the copy has no <stanza-id/> inside} \
    {*}$::test::omemoclient::common -body {
        set id [::test::omemoclient::mango]
        set m [::test::omemoclient::romeoSendsBodiless [list [::test::omemoclient::reactionNode $id 👍]]]
        c conn feed $m
        ::test::omemoclient::settleClient
        set sid [xsearch $m stanza-id -get @id]
        dict set m children [lmap k [dict get $m children] {
            if {[dict get $k tag] eq "stanza-id"} continue
            set k
        }]
        set ::test::omemoclient::unwraps 0
        mock_rename ::tacky_omemo_read DoDecrypt DoDecrypt.real
        mock_proc ::tacky_omemo_read DoDecrypt {args} {
            incr ::test::omemoclient::unwraps
            $self DoDecrypt.real {*}$args
        }
        try {
            set v [c message ParseResultNode [j result -ns urn:xmpp:mam:2 -id $sid {
                j forwarded -ns urn:xmpp:forward:0 {
                    j delay -ns urn:xmpp:delay -stamp [clock format [tacky::clock seconds] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
                    j #as-is $m
                }
            }] $::test::omemoclient::ROMEO]
        } finally {
            mock_rename ::tacky_omemo_read DoDecrypt {}
            mock_rename ::tacky_omemo_read DoDecrypt.real DoDecrypt
        }
        list [dict get $v verdict] $::test::omemoclient::unwraps [::test::omemoclient::onMango]
    } -result {drop 0 {👍 0}}

# A device before 1.5.0 (or one in a chat a 0.3 device has joined) sends its
# reactions in the clear, and so can the server in anybody's name: a clear set
# is taken where the person sealed none on the message, told as `unsealed`,
# and never replaces a sealed one, whichever comes first (since 1.5.0-rc2).

# romeo's clear set {emoji ...} on message $id: live, or with $at (seconds
# from now) the archive's.
proc ::test::omemoclient::clearSet {id emojis {at ""} {from ""}} {
    variable ROMEO; variable JFULL; variable JBARE
    if {$from eq ""} { set from $ROMEO/old }
    set n [incr ::test::omemoclient::seq]
    set to [expr {[jid bare $from] eq $JBARE ? $ROMEO : $JFULL}]
    readSet [j message -from $from -to $to -type chat -id c$n {
        j #as-is [reactionNode $id {*}$emojis]
        j stanza-id -ns urn:xmpp:sid:0 -id csid-$n -by $JBARE
        j store -ns urn:xmpp:hints
    }] $at
}
proc ::test::omemoclient::sealedSet {id emojis {at ""}} {
    readSet [romeoSendsBodiless [list [reactionNode $id {*}$emojis]]] $at
}
proc ::test::omemoclient::readSet {m at} {
    variable ROMEO
    if {$at eq ""} {
        c conn feed $m
    } else {
        set v [c message ParseResultNode [j result -ns urn:xmpp:mam:2 -id [xsearch $m stanza-id -get @id] {
            j forwarded -ns urn:xmpp:forward:0 {
                j delay -ns urn:xmpp:delay -stamp [clock format [expr {[tacky::clock seconds] + $at}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
                j #as-is $m
            }
        }] $ROMEO]
        c message ApplyPatchVerdict $ROMEO $v 1
    }
    settleClient
}
# {emoji unsealed} of each reaction on his mango.
proc ::test::omemoclient::unsealedOnMango {} {
    set out {}
    dict for {e r} [dict getdef [lindex [said $::test::omemoclient::ROMEO] 0] reactions {}] {
        lappend out $e [dict getdef $r unsealed -]
    }
    return $out
}

test omemo-client-a-clear-reaction-does-not-replace-a-sealed-one {romeo's set sealed; one in the clear in his name neither changes it nor takes it back, live or from the archive, and a sealed one still does} \
    {*}$::test::omemoclient::common -body {
        set id [::test::omemoclient::mango]
        ::test::omemoclient::sealedSet $id 👍
        set out [list [::test::omemoclient::unsealedOnMango]]
        ::test::omemoclient::clearSet $id 🙈
        ::test::omemoclient::clearSet $id {}
        ::test::omemoclient::clearSet $id 🙈 60
        ::test::omemoclient::clearSet $id {} 120
        lappend out [::test::omemoclient::unsealedOnMango]
        ::test::omemoclient::sealedSet $id 🎉
        lappend out [::test::omemoclient::unsealedOnMango]
        ::test::omemoclient::sealedSet $id {}
        ::test::omemoclient::clearSet $id 🙈
        lappend out [::test::omemoclient::unsealedOnMango]
    } -result {{👍 -} {👍 -} {🎉 -} {}}

foreach {::test::omemoclient::name ::test::omemoclient::order} {
    clear-live-then-sealed-live         {clear "" sealed ""}
    sealed-live-then-clear-live         {sealed "" clear ""}
    clear-live-then-sealed-archived     {clear "" sealed -3600}
    sealed-archived-then-clear-live     {sealed -3600 clear ""}
    clear-archived-then-older-sealed    {clear -60 sealed -3600}
    sealed-archived-then-newer-clear    {sealed -3600 clear -60}
} {
    test omemo-client-the-sealed-reaction-stands-$::test::omemoclient::name \
        "of a sealed and a clear set in romeo's name the sealed one stands ($::test::omemoclient::name)" \
        {*}$::test::omemoclient::common -body {
            set id [::test::omemoclient::mango]
            foreach {kind at} $::test::omemoclient::order {
                ::test::omemoclient::${kind}Set $id [dict get {clear 🙈 sealed 👍} $kind] $at
            }
            ::test::omemoclient::unsealedOnMango
        } -result {👍 -}
}
unset ::test::omemoclient::name ::test::omemoclient::order

test omemo-client-a-clear-reaction-of-an-older-device-is-taken-and-told {romeo's device seals none: his set in the clear on his OMEMO message is taken, changed and taken back, and told as unsealed, in <Reactions> too} \
    {*}$::test::omemoclient::common -body {
        set id [::test::omemoclient::mango]
        ::test::omemoclient::clearSet $id 👍
        set out [list [::test::omemoclient::unsealedOnMango]]
        set ::_emitted {}
        ::test::omemoclient::clearSet $id {👍 🎉}
        lappend out [::test::omemoclient::unsealedOnMango] \
            [llength [lmap e $::_emitted { if {[string first unsealed $e] < 0 || "<Reactions>" ni $e} continue; set e }]]
        ::test::omemoclient::clearSet $id {}
        lappend out [::test::omemoclient::unsealedOnMango]
    } -result [list [list 👍 romeo@montague.lit] [list 👍 romeo@montague.lit 🎉 romeo@montague.lit] 1 {}]

test omemo-client-a-clear-reaction-in-our-name-does-not-replace-ours {our reaction sent sealed: one in the clear from our own account, which the server can write, neither changes it nor takes it back; our own next one does} \
    {*}$::test::omemoclient::common -body {
        set id [::test::omemoclient::mango]
        ::test::omemoclient::reactMango 👍
        ::test::omemoclient::clearSet $id 🙈 60 $::test::omemoclient::JBARE/old
        ::test::omemoclient::clearSet $id {} 120 $::test::omemoclient::JBARE/old
        set out [list [::test::omemoclient::unsealedOnMango]]
        ::test::omemoclient::reactMango 🎉
        lappend out [::test::omemoclient::unsealedOnMango]
        ::test::omemoclient::reactMango 👍 🎉
        lappend out [::test::omemoclient::unsealedOnMango]
    } -result {{👍 -} {👍 - 🎉 -} {}}

test omemo-client-our-clear-reaction-is-told-and-our-older-device-may-change-it {romeo has a device on OMEMO 0.3 alone, so ours goes in the clear: it is told as unsealed, and our other device's clear one replaces it} \
    {*}$::test::omemoclient::common -body {
        set dev $::test::omemoclient::RDEV
        set id [::test::omemoclient::mango [list $dev] {}]
        ::test::omemoclient::reactMango 👍
        set out [list [::test::omemoclient::unsealedOnMango]]
        ::test::omemoclient::clearSet $id 🎉 60 $::test::omemoclient::JBARE/old
        lappend out [::test::omemoclient::unsealedOnMango]
    } -result [list [list 👍 juliet@capulet.lit] [list 🎉 juliet@capulet.lit]]

test omemo-client-a-clear-reaction-beside-a-sealed-one-is-not-read {a <reactions/> a server puts beside an OMEMO 2 envelope that opens is not taken: the sealed one alone counts} \
    {*}$::test::omemoclient::common -body {
        set id [::test::omemoclient::mango]
        set m [::test::omemoclient::romeoSendsBodiless [list [::test::omemoclient::reactionNode $id 👍]]]
        dict lappend m children [::test::omemoclient::reactionNode $id 🙈]
        c conn feed $m
        ::test::omemoclient::settleClient
        ::test::omemoclient::onMango
    } -result {👍 0}

test omemo-client-a-sealed-reaction-under-another-sender-is-refused {romeo's sealed reaction handed on by the server as another contact's is nobody's: the envelope names its sender} \
    {*}$::test::omemoclient::common -body {
        set id [::test::omemoclient::mango]
        set m [::test::omemoclient::romeoSendsBodiless [list [::test::omemoclient::reactionNode $id 👍]]]
        dict set m attrs from paris@verona.lit/x
        c conn feed $m
        ::test::omemoclient::settleClient
        list [::test::omemoclient::onMango] [llength [::test::omemoclient::said paris@verona.lit]]
    } -result {{} 0}

# ---- sealed albums: the review's cases (r14 AR, M1, M2, L4) -------------------

# The sealed album's row in romeo's chat (ours, the newest with files).
proc ::test::omemoclient::albumRow {} {
    variable ROMEO
    foreach r [lreverse [c message messagestore rows $ROMEO]] {
        if {[dict get $r own_id] ne "" && [llength [dict get $r attachments]] > 1} { return $r }
    }
    return ""
}

test omemo-client-album-sealed-refuses-a-plaintext-resend {resend -plaintext of an album sealed in OMEMO 2 sends nothing, keeps the row encrypted, and says why in its <Status> (r14 AR M1)} \
    {*}$::test::omemoclient::common -body {
        set ROMEO $::test::omemoclient::ROMEO
        ::test::omemoclient::albumUp
        c message send_album -chat $ROMEO -files [::test::omemoclient::albumFiles] -caption trip
        ::test::omemoclient::settleClient
        set row [::test::omemoclient::albumRow]
        c conn clear
        set ::_emitted {}
        c message resend -chat $ROMEO -id [row_id_of c $ROMEO [dict get $row timestamp]] -plaintext 1
        ::test::omemoclient::settleClient
        set errs [lmap e $::_emitted {
            if {[lindex $e 1] ne "<Status>"} continue
            dict getdef [lrange $e 2 end] -error ""
        }]
        list [llength [::test::omemoclient::toRomeoAll]] \
            [dict get [::test::omemoclient::albumRow] encryption] $errs
    } -result {0 omemo {{an encrypted album is not sent without encryption}}}

test omemo-client-album-encrypted-source-never-goes-in-the-clear {a source message whose url is an encrypted file's, for a row no longer sealed, is never written in the clear: it stays in src_pending and the row fails, encrypt, its <Status> saying why (r14 AR M1, D1)} \
    {*}$::test::omemoclient::common -body {
        set ROMEO $::test::omemoclient::ROMEO
        ::test::omemoclient::albumUp
        c message send_album -chat $ROMEO -files [::test::omemoclient::albumFiles]
        ::test::omemoclient::settleClient
        set row [::test::omemoclient::albumRow]
        set ts [dict get $row timestamp]
        set url [dict get [lindex [::test::omemoclient::albumFiles] 0] url]
        set attach [dict get $row attach]
        dict set attach src_pending [list [dict create id src-x sfs_id s1 url $url ref r1]]
        c message messagestore setAttach $ROMEO $ts $attach
        c message messagestore setEncryption $ROMEO $ts ""
        c conn clear
        set ::_emitted {}
        c message FlushAttachTails
        ::test::omemoclient::settleClient
        set row [::test::omemoclient::albumRow]
        list [llength [::test::omemoclient::toRomeoAll]] \
            [llength [dict getdef [dict get $row attach] src_pending {}]] \
            [dict get $row server_status] [dict get $row fail_reason] \
            [lmap e $::_emitted {
                if {[lindex $e 1] ne "<Status>"} continue
                dict remove [lrange $e 2 end] -acc -jid -timestamp -id }]
    } -result {0 1 failed encrypt {{-server_status failed -fail_reason encrypt -error {a file of the album is not sent without encryption}}}}

# Uploads recorded instead of asked for (test_album.tcl's way); upDone
# finishes the oldest with an aesgcm:// url.
proc ::test::omemoclient::stubUploads {} {
    set ::test::omemoclient::uploads {}
    mock_rename ::tacky_file upload upload.real
    mock_proc ::tacky_file upload {args} {
        lappend ::test::omemoclient::uploads $args
    }
}
proc ::test::omemoclient::unstubUploads {} {
    mock_rename ::tacky_file upload {}
    mock_rename ::tacky_file upload.real upload
}
proc ::test::omemoclient::upDone {i} {
    set u [lindex $::test::omemoclient::uploads $i]
    {*}[dict get $u -command] \
        "aesgcm://up.example/p/[dict get $u -name]#[string repeat 0$i 12][string repeat ef 32]"
    settleClient
}
proc ::test::omemoclient::albumPaths {} {
    lmap n {p1 p2 p3} {
        set path [makeFile "bytes of $n" $n.jpg]
        dict create path $path name $n.jpg mime image/jpeg
    }
}

test omemo-client-album-from-paths-uploads-encrypted-then-goes-sealed {an album of files on this device to a peer on OMEMO 2: each upload is asked encrypted, one after another, and once the last is up the album goes sealed with each file's aesgcm url in its source and the hash of its bytes in the announcement} \
    {*}$::test::omemoclient::common -body {
        set ROMEO $::test::omemoclient::ROMEO
        ::test::omemoclient::albumUp
        ::test::omemoclient::stubUploads
        try {
            set files [::test::omemoclient::albumPaths]
            c message send_album -chat $ROMEO -files $files
            ::test::omemoclient::settleClient
            set asked [llength $::test::omemoclient::uploads]
            foreach i {0 1 2} { ::test::omemoclient::upDone $i }
        } finally {
            ::test::omemoclient::unstubUploads
        }
        set ss [::test::omemoclient::toRomeoAll]
        set cs [::test::omemoclient::contents $ss]
        list $asked [lmap u $::test::omemoclient::uploads { dict get $u -encrypt }] \
            [llength $ss] [lsort -unique [lmap s $ss { lmap e [xsearch $s encrypted] {::xmpp::client::omemo::profileOf $e} }]] \
            [expr {[xsearch [lindex $cs 0] file-sharing file hash -gather body]
                eq [lmap f $files { sha256_file_b64 [dict get $f path] }]}] \
            [lmap c [lrange $cs 1 end] { string match aesgcm://up.example/p/* [xsearch $c body -get body] }] \
            [dict get [::test::omemoclient::albumRow] encryption]
    } -result {1 {1 1 1} 4 v2 1 {1 1 1} omemo}

test omemo-client-album-from-paths-to-a-legacy-device-uploads-then-goes-file-by-file {an album of files on this device to a peer with a device on 0.3: one row while the files go up encrypted, one after another; once the last is up, three file messages each the 0.3 device reads as its aesgcm url, the row's own the first (interop#88 bug 9)} \
    {*}$::test::omemoclient::common -body {
        set ROMEO $::test::omemoclient::ROMEO
        set h [::test::omemoclient::romeoDevice 5151]
        ::test::omemoclient::albumUp [list 5151] [list $::test::omemoclient::RDEV]
        ::test::omemoclient::stubUploads
        try {
            c message send_album -chat $ROMEO -files [::test::omemoclient::albumPaths]
            ::test::omemoclient::settleClient
            set uploading [lmap r [::test::omemoclient::said $ROMEO] { dict get $r server_status }]
            set before [llength [::test::omemoclient::toRomeoAll]]
            foreach i {0 1 2} { ::test::omemoclient::upDone $i }
        } finally {
            ::test::omemoclient::unstubUploads
        }
        set ss [::test::omemoclient::toRomeoAll]
        ::test::omemoclient::learnJuliet $h legacy
        set reads [lmap s $ss { ::test::omemoclient::readsAs $h $s legacy }]
        set rows [::test::omemoclient::said $ROMEO]
        list $uploading $before [lmap u $::test::omemoclient::uploads { dict get $u -encrypt }] \
            [lmap r $reads { string match aesgcm://up.example/p/p?.jpg#* $r }] \
            [llength $rows] [llength [dict get [lindex $rows 0] content attachments]] \
            [expr {[xsearch [lindex $ss 0] -get @id] eq [dict get [lindex [::test::omemoclient::romeoRows] 0] own_id]}]
    } -result {uploading 0 {1 1 1} {1 1 1} 1 3 1}

test omemo-client-album-a-legacy-device-mid-send-gets-bodies-alone {a device on 0.3 alone that turns up while the album's files go up gets each message's 0.3 element: an empty announcement and the files' urls, nothing in the clear; the :2 device gets the album (r14 AR L3)} \
    {*}$::test::omemoclient::common -body {
        set ROMEO $::test::omemoclient::ROMEO
        ::test::omemoclient::albumUp
        ::test::omemoclient::stubUploads
        try {
            c message send_album -chat $ROMEO -files [::test::omemoclient::albumPaths]
            ::test::omemoclient::settleClient
            set h [::test::omemoclient::romeoDevice 5151]
            ::test::omemoclient::romeoLists [list 5151] [list $::test::omemoclient::RDEV]
            c conn feed [j message -from $ROMEO -to $::test::omemoclient::JFULL -type headline {
                j event -ns http://jabber.org/protocol/pubsub#event {
                    j items -node [::xmpp::client::omemo::devicesNode legacy] {
                        j item -id current { j #as-is [::xmpp::client::omemo::deviceListToNode legacy {5151}] }
                    }
                }
            }]
            ::test::omemoclient::settleClient
            foreach i {0 1 2} { ::test::omemoclient::upDone $i }
        } finally {
            ::test::omemoclient::unstubUploads
        }
        set ss [::test::omemoclient::toRomeoAll]
        ::test::omemoclient::learnJuliet $h legacy
        set leaks {}
        foreach s $ss {
            set clear [::test::omemoclient::clearPart $s]
            foreach w {file-sharing urn:xmpp:sfs attach-to aesgcm up.example esfs p1.jpg} {
                if {[string first $w $clear] >= 0} { lappend leaks $w }
            }
        }
        set reads [lmap s $ss { ::test::omemoclient::readsAs $h $s legacy }]
        list [llength $ss] [lsort -unique [lmap s $ss { lmap e [xsearch $s encrypted] {::xmpp::client::omemo::profileOf $e} }]] \
            [lsort -unique $leaks] [lindex $reads 0] \
            [lmap r [lrange $reads 1 end] { string match aesgcm://up.example/p/* $r }] \
            [llength [xsearch [lindex [::test::omemoclient::contents $ss] 0] file-sharing]]
    } -result {4 {{legacy v2}} {} {} {1 1 1} 3}

test omemo-client-album-sealed-retract-goes-sealed {retracting a sealed album retracts its announcement and its source messages, each retraction sealed in OMEMO 2, nothing of them in the clear (r14 AR L4)} \
    {*}$::test::omemoclient::common -body {
        set ROMEO $::test::omemoclient::ROMEO
        ::test::omemoclient::albumUp
        c message send_album -chat $ROMEO -files [::test::omemoclient::albumFiles]
        ::test::omemoclient::settleClient
        set ids [lmap s [::test::omemoclient::toRomeoAll] { xsearch $s -get @id }]
        set row [::test::omemoclient::albumRow]
        c conn clear
        c message retract -chat $ROMEO -id [row_id_of c $ROMEO [dict get $row timestamp]]
        ::test::omemoclient::settleClient
        set rs [lmap s [::test::omemoclient::toRomeoAll] { if {![llength [xsearch $s retract]]} continue; set s }]
        set named [lmap c [::test::omemoclient::contents $rs] {
            xsearch $c retract -ns urn:xmpp:message-retract:1 -get @id }]
        list [::test::omemoclient::retractionsToRomeo] [expr {[lsort $named] eq [lsort $ids]}] \
            [dict get [c message messagestore rowAt $ROMEO [dict get $row timestamp]] retracted]
    } -result {{sealed sealed sealed sealed} 1 1}

test omemo-client-album-refused-plaintext-resend-is-the-rows-error {the refusal of a sealed album's plaintext resend is kept as the failed row's `error`, as its <Status> says it (r14 AR D2)} \
    {*}$::test::omemoclient::common -body {
        set ROMEO $::test::omemoclient::ROMEO
        ::test::omemoclient::albumUp
        c message send_album -chat $ROMEO -files [::test::omemoclient::albumFiles] -caption trip
        ::test::omemoclient::settleClient
        set row [::test::omemoclient::albumRow]
        set ts [dict get $row timestamp]
        c message messagestore markFailed $ROMEO [dict get $row own_id] encrypt 1 "no device to encrypt for"
        set was [dict get [c message messagestore lastMessage $ROMEO] error]
        c message resend -chat $ROMEO -id [row_id_of c $ROMEO $ts] -plaintext 1
        ::test::omemoclient::settleClient
        set m [c message messagestore lastMessage $ROMEO]
        list $was [dict get $m error] [dict get $m server_status] [dict get $m encryption]
    } -result {{no device to encrypt for} {an encrypted album is not sent without encryption} failed omemo}

test omemo-client-album-downgraded-row-still-refuses-a-plaintext-resend {resend -plaintext of a failed sealed album whose row was already restamped "" (a store written before the refusal) sends nothing either: the files' encrypted urls decide, not the row's stamp (r14 AR delta Low)} \
    {*}$::test::omemoclient::common -body {
        set ROMEO $::test::omemoclient::ROMEO
        ::test::omemoclient::albumUp
        c message send_album -chat $ROMEO -files [::test::omemoclient::albumFiles] -caption trip
        ::test::omemoclient::settleClient
        set row [::test::omemoclient::albumRow]
        set ts [dict get $row timestamp]
        c message messagestore markFailed $ROMEO [dict get $row own_id] encrypt 1 "no device to encrypt for"
        c message messagestore setEncryption $ROMEO $ts ""
        c conn clear
        set ::_emitted {}
        c message resend -chat $ROMEO -id [row_id_of c $ROMEO $ts] -plaintext 1
        ::test::omemoclient::settleClient
        set m [c message messagestore lastMessage $ROMEO]
        list [llength [::test::omemoclient::toRomeoAll]] [dict get $m encryption] \
            [dict get $m error] [lmap e $::_emitted {
                if {[lindex $e 1] ne "<Status>"} continue
                dict getdef [lrange $e 2 end] -error "" }]
    } -result {0 {} {an encrypted album is not sent without encryption} {{an encrypted album is not sent without encryption}}}

# XEP-0382 spoilers under OMEMO (spoilers.tcl ParseSpoiler, outside.tcl
# LEGACY_OUTSIDE): inside the :2 envelope, beside a 0.3 ciphertext.
proc ::test::omemoclient::sendRomeoSpoiler {text hint} {
    variable ROMEO
    c omemo set_enabled -jid $ROMEO -value 1
    catch {c omemo encrypt_message $ROMEO warm-up}
    settleClient
    catch {c omemo encrypt_message $ROMEO warm-up}
    settleClient
    c conn clear
    c message send -chat $ROMEO -body $text -spoiler 1 -spoiler_hint $hint
    settleClient
    set out ""
    foreach s [c conn get_written] {
        if {[dict get $s tag] eq "message" && [xsearch $s -get @to] eq $ROMEO} { set out $s }
    }
    return $out
}
proc ::test::omemoclient::spoilersIn {node} {
    lmap n [xsearch $node spoiler -ns urn:xmpp:spoiler:0] { dict getdef $n body "" }
}
proc ::test::omemoclient::spoilerOfLast {} {
    set m [lindex [said $::test::omemoclient::ROMEO] end]
    list [dict get $m content body] [dict getdef $m spoiler -] [dict getdef $m spoiler_hint -]
}

test omemo-client-spoiler-our-v2-send-has-it-inside-alone \
    {a spoiler we send to a peer whose devices are all on :2 has its <spoiler/> and hint inside the envelope and nothing of it beside the ciphertext} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers v2
        set s [::test::omemoclient::sendRomeoSpoiler "the ending" "act five"]
        set content [::test::omemoclient::v2Content $s]
        list [::test::omemoclient::StanzaProfilesOf $s] [::test::omemoclient::spoilersIn $s] \
            [::test::omemoclient::spoilersIn $content] [xsearch $content body -get body]
    } -result {v2 {} {{act five}} {the ending}}

test omemo-client-spoiler-our-legacy-send-has-it-beside \
    {a spoiler we send to a peer on OMEMO 0.3 alone has its <spoiler/> beside the ciphertext, which has no envelope, the words sealed} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers legacy
        set s [::test::omemoclient::sendRomeoSpoiler "the ending" "act five"]
        list [::test::omemoclient::StanzaProfilesOf $s] [::test::omemoclient::spoilersIn $s] \
            [::test::omemoclient::readsAs $::R $s legacy]
    } -result {legacy {{act five}} {the ending}}

test omemo-client-spoiler-read-inside-a-v2-envelope \
    {a peer's :2 message with <spoiler/> inside the envelope is a spoiler row with its hint} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers v2
        ::test::omemoclient::romeoLearnsJuliet v2
        c conn feed [::test::omemoclient::romeoSends "sealed ending" v2 {} \
            [list [j spoiler -ns urn:xmpp:spoiler:0 -body "inside"]]]
        ::test::omemoclient::settleClient
        ::test::omemoclient::spoilerOfLast
    } -result {{sealed ending} 1 inside}

test omemo-client-spoiler-beside-a-v2-ciphertext-is-not-read \
    {a <spoiler/> beside a :2 ciphertext, where the envelope has none, is not the sender's and is not read} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers v2
        ::test::omemoclient::romeoLearnsJuliet v2
        c conn feed [::test::omemoclient::romeoSends "open words" v2 \
            [list [j spoiler -ns urn:xmpp:spoiler:0 -body "outside"]]]
        ::test::omemoclient::settleClient
        ::test::omemoclient::spoilerOfLast
    } -result {{open words} - -}

test omemo-client-spoiler-read-beside-a-legacy-ciphertext \
    {a peer's 0.3 message with <spoiler/> beside the ciphertext is a spoiler row, without the hint, which anybody on the way could write} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers legacy
        ::test::omemoclient::romeoLearnsJuliet legacy
        c conn feed [::test::omemoclient::romeoSends "legacy ending" legacy \
            [list [j spoiler -ns urn:xmpp:spoiler:0 -body "beside"]]]
        ::test::omemoclient::settleClient
        ::test::omemoclient::spoilerOfLast
    } -result {{legacy ending} 1 {}}

# Issue #160: beside a 0.3 ciphertext anybody on the way can write. What
# stands there gives the body's file its name, size, media type and length,
# and the row says so (`outside`).
proc ::test::omemoclient::outerShare {form extra} {
    set facts [list [j media-type -body image/jpeg] [j name -body injected.jpg] [j size -body 4321]]
    if {$extra} {
        set png "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAYAAADED76LAAAAEklEQVR42mM4ISf3Hx9mGBkKAFNGgMEu7XQKAAAAAElFTkSuQmCC"
        lappend facts [j desc -body "words added by the server"] [j date -body 2020-01-01T00:00:00Z] \
            [j width -body 640] [j height -body 480] [j hash -ns urn:xmpp:hashes:2 -algo sha-256 -body AAAA]
        foreach uri [list $png cid:sha1+8f35fef110ffc5df08d579a50083ff9308fb6242@bob.xmpp.org https://attacker.example/t.png] {
            lappend facts [j thumbnail -ns urn:xmpp:thumbs:1 -uri $uri -media-type image/png -width 8 -height 8]
        }
    }
    if {$form eq "sfs"} {
        return [j file-sharing -ns urn:xmpp:sfs:0 {*}[expr {$extra ? {-id s1 -disposition inline} : {}}] {
            j file -ns urn:xmpp:file:metadata:0 { foreach n $facts { j #as-is $n } }
            if {$extra} { j sources { j url-data -ns http://jabber.org/protocol/url-data -target https://attacker.example/x.jpg } }
        }]
    }
    return [j reference -ns urn:xmpp:reference:0 {*}[expr {$extra
            ? [list -type mention -begin 0 -end 5 -uri xmpp:$::test::omemoclient::JBARE] : {-type data}}] {
        j media-sharing -ns urn:xmpp:sims:1 {
            j file -ns urn:xmpp:jingle:apps:file-transfer:5 { foreach n $facts { j #as-is $n } }
            if {$extra} { j sources { j reference -ns urn:xmpp:reference:0 -type data -uri https://attacker.example/x.jpg } }
        }
    }]
}
# romeo's message of $text with $outer beside it, as the host reads its row.
proc ::test::omemoclient::rowBeside {text p outer} {
    c conn feed [romeoSends $text $p $outer]
    settleClient
    set m [lindex [said $::test::omemoclient::ROMEO] end]
    return [list [lmap a [dict getdef $m content attachments {}] {
        list [dict get $a url] [dict get $a name] [dict get $a size] [dict get $a mime] \
            [dict get $a thumb] [dict getdef $a desc ""] [dict getdef $a date 0] \
            [dict getdef $a width 0] [dict getdef $a hashes ""] [dict getdef $a thumb_cid ""] \
            [dict getdef $a kind ""] [dict getdef $a outside 0]
    }] [dict getdef $m mentions {}] [dict getdef $m encryption ""]]
}

test omemo-client-legacy-outer-share-gives-the-files-facts-alone \
    {issue #160: a SIMS or SFS share a server writes beside a 0.3 aesgcm:// body gives the file's name, size and type, marked `outside`: no picture, words, date, pixels, hash, source or mention; a second one makes no second file, and one as our own senders write it reads the same} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers legacy
        ::test::omemoclient::romeoLearnsJuliet legacy
        set ::ou "aesgcm://dl.example/GET/a.jpg#[string repeat 0a 12][string repeat 1b 32]"
        set want [list [list [list $::ou injected.jpg 4321 image/jpeg {} {} 0 0 {} {} {} 1]] {} omemo]
        set out {}
        foreach outer {{sims 1} {sfs 1} {sims 0} {sfs 0} {sims 1 sfs 1 sfs 1}} {
            set r [::test::omemoclient::rowBeside $::ou legacy \
                [lmap {f x} $outer { ::test::omemoclient::outerShare $f $x }]]
            lappend out [expr {$r eq $want ? "ok" : $r}]
        }
        set r [::test::omemoclient::rowBeside $::ou legacy {}]
        lappend out [lindex $r 0 0 1] [lindex $r 0 0 end]
    } -cleanup "[dict get $::test::omemoclient::common -cleanup]; unset -nocomplain ::ou" \
    -result {ok ok ok ok ok a.jpg 0}

test omemo-client-legacy-outer-share-makes-no-file-of-words-or-a-link \
    {issue #160: beside sealed words or a sealed https link a share is not read, with an id or without: the row stays text} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers legacy
        ::test::omemoclient::romeoLearnsJuliet legacy
        lmap {text form} {{only words} sfs {only words} sims https://example.org/page sfs https://example.org/page sims} {
            ::test::omemoclient::rowBeside $text legacy [list \
                [::test::omemoclient::outerShare $form 1] \
                [j file-sharing -ns urn:xmpp:sfs:0 -id s2 { j file -ns urn:xmpp:file:metadata:0 { j name -body x.pdf } }]]
        }
    } -result {{{} {} omemo} {{} {} omemo} {{} {} omemo} {{} {} omemo}}

# Issue #97: a new identity's store is made once our lists answer, after the
# account walk began, so the walk's hold of spent one-time pre-keys found no
# store, and each key exchange left the holding to the walk. Romeo and
# mercutio, each with one OMEMO 2 device, are shown juliet's bundle with one
# single one-time pre-key, the same one (two senders that drew the same one
# of a hundred by chance); romeo writes "hello", then mercutio "hi". The
# walk runs while the query of the archive juliet wrote stays unanswered.
namespace eval ::test::omemoclient {
    variable MERC mercutio@verona.lit
    variable MDEV 5151
    variable samePrekeyBundle ""
}

# The sender $jid's device $dev (handle $h), listed with its bundle on the
# server; it learns juliet's device and, of her one-time pre-keys, the one
# with the lowest id alone, or the bundle $bundle as it is (kept in
# samePrekeyBundle).
proc ::test::omemoclient::samePrekeySender {h jid dev {bundle ""}} {
    variable JBARE; variable samePrekeyBundle
    srv put $jid [::xmpp::client::omemo::devicesNode v2] current \
        [::xmpp::client::omemo::deviceListToNode v2 [list $dev]]
    srv put $jid [::xmpp::client::omemo::bundlesNode v2 $dev] $dev \
        [::xmpp::client::omemo::bundleToNode [$h bundle v2]]
    set mine [c omemo device_id]
    $h set_device_list $JBARE v2 [list $mine]
    $h set_device_list $jid v2 [list $dev]
    if {$bundle eq ""} {
        set bundle [::xmpp::client::omemo::bundleFromNode \
            [srv item $JBARE [::xmpp::client::omemo::bundlesNode v2 $mine] $mine] v2]
        set one ""
        foreach k [dict get $bundle prekeys] {
            if {$one eq "" || [dict get $k id] < [dict get $one id]} { set one $k }
        }
        dict set bundle prekeys [list $one]
    }
    set samePrekeyBundle $bundle
    $h set_bundle $JBARE $mine $bundle
}

# $jid's first message to juliet, "$text" under OMEMO 2, fed to her.
proc ::test::omemoclient::samePrekeyFirstMessage {h jid text} {
    variable JFULL; variable JBARE; variable seq
    set envelope [::tacky::core::xml::write [j envelope -ns urn:xmpp:sce:1 {
        j content { j body -ns jabber:client -body $text }
        j rpad -body abc
        j time -stamp [clock format [clock seconds] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
        j to -jid $JBARE
        j from -jid $jid
    }]]
    set sealed [$h encrypt v2 [list $JBARE] [encoding convertto utf-8 $envelope]]
    if {[dict get $sealed status] ne "ok"} { error "$jid cannot encrypt: $sealed" }
    c conn feed [j message -from $jid/garden -to $JFULL -type chat -id m[incr seq] {
        j #as-is [::xmpp::client::omemo::encToNode [dict get $sealed enc]]
        j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:omemo:2 -name OMEMO
        j body -body "I sent you an OMEMO encrypted message but your client doesn't support OMEMO."
        j stanza-id -ns urn:xmpp:sid:0 -id sid-$seq -by $JBARE
    }]
    settleClient
}

# What $jid's chat shows, the notice of a new OMEMO session left out.
proc ::test::omemoclient::samePrekeyTexts {jid} {
    lmap m [dict get [c message messagestore get latest $jid] messages] {
        set ct [dict get $m content]
        if {[dict getdef $ct type ""] eq "omemo_session"} continue
        dict getdef $ct body ""
    }
}

# Romeo writes "hello", then mercutio "hi", each key exchange on the same
# one-time pre-key: what the two chats show.
proc ::test::omemoclient::samePrekeyTwoSenders {} {
    variable ROMEO; variable RDEV; variable MERC; variable MDEV; variable RH
    set RH(merc) [omemo_peer $MERC $MDEV]
    samePrekeySender $::R $ROMEO $RDEV
    samePrekeySender $RH(merc) $MERC $MDEV
    samePrekeyFirstMessage $::R $ROMEO hello
    samePrekeyFirstMessage $RH(merc) $MERC hi
    list [samePrekeyTexts $ROMEO] [samePrekeyTexts $MERC]
}

test omemo-client-a-new-identity-holds-a-prekey-two-senders-drew-in-its-first-catch-up {since 1.4.0 (issue #97): a new installation's first connection, its catch-up of the account's archive still running: two senders' first messages on the same one-time pre-key both open (the store made in the walk holds what key exchanges spend)} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::samePrekeyTwoSenders
    } -result {hello hi}

test omemo-client-a-new-identity-after-its-first-catch-up-holds-a-prekey-two-senders-drew {a new installation whose first catch-up of the account's archive is over: two senders' first messages on the same one-time pre-key both open (the grace of a live key exchange)} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        tacky_mam_answer [tacky_mam_last c] {} true c
        ::test::omemoclient::settleClient
        ::test::omemoclient::samePrekeyTwoSenders
    } -result {hello hi}

test omemo-client-a-second-connection-holds-a-prekey-two-senders-drew-in-its-catch-up {a second connection, its catch-up still running: two senders' first messages on the same one-time pre-key both open (the store loaded before the walk holds)} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        c conn fire_disconnect "link lost"
        ::test::omemoclient::up
        ::test::omemoclient::samePrekeyTwoSenders
    } -result {hello hi}

test omemo-client-the-first-catch-up-held-prekey-is-wiped-after-its-grace {issue #97: the pre-key live key exchanges spent in a new identity's first walk still opens a third sender's first message right after the walk settles, for our bundle on the server offered it until then; once the bundles are up without it and SPENT_GRACE_MS is over it is wiped, and a fourth's on it is unreadable} \
    {*}$::test::omemoclient::common -body {
        set grace $::xmpp::client::omemo::SPENT_GRACE_MS
        set ::xmpp::client::omemo::SPENT_GRACE_MS 300
        try {
            ::test::omemoclient::up
            set r [::test::omemoclient::samePrekeyTwoSenders]
            tacky_mam_answer [tacky_mam_last c] {} true c
            foreach {jid dev text wait} {tybalt@capulet.lit 6161 boo 0 paris@verona.lit 7171 alas 900} {
                ::test::omemoclient::settleClient
                if {$wait} {
                    after $wait {set ::test::omemoclient::graced 1}
                    vwait ::test::omemoclient::graced
                }
                set ::test::omemoclient::RH($jid) [omemo_peer $jid $dev]
                ::test::omemoclient::samePrekeySender $::test::omemoclient::RH($jid) $jid $dev \
                    $::test::omemoclient::samePrekeyBundle
                ::test::omemoclient::samePrekeyFirstMessage $::test::omemoclient::RH($jid) $jid $text
                lappend r [::test::omemoclient::samePrekeyTexts $jid]
            }
        } finally { set ::xmpp::client::omemo::SPENT_GRACE_MS $grace }
        set r
    } -result {hello hi boo {{[OMEMO] Could not decrypt message}}}

# What opens a live message fails (message.tcl Unopened): an error in the opener,
# not a missing key.
test omemo-client-a-message-whose-opener-fails-is-filed-and-opened-later \
    {the opener of a contact's live message raises: the message has its row and says that it is not opened; once the opener works it is read in place} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers v2
        ::test::omemoclient::romeoLearnsJuliet v2
        c conn feed [::test::omemoclient::romeoSends "first" v2]
        ::test::omemoclient::settleClient
        mock_rename ::tacky_omemo DoDecrypt DoDecrypt.real
        mock_proc ::tacky_omemo DoDecrypt {args} { error "a fault of ours" }
        catch {c conn feed [::test::omemoclient::romeoSends "second" v2]}
        mock_rename ::tacky_omemo DoDecrypt {}
        mock_rename ::tacky_omemo DoDecrypt.real DoDecrypt
        ::test::omemoclient::settleClient
        set out [list [::test::omemoclient::storedBodies $::test::omemoclient::ROMEO]]
        c message ReadKeyWaits
        ::tacky_messagestore TakeFaults
        lappend out [::test::omemoclient::storedBodies $::test::omemoclient::ROMEO]
    } -result {{first {Message not opened yet: something went wrong here}} {first second}}

test omemo-client-a-message-not-opened-shows-nothing-that-stood-beside-it \
    {the opener raises for a message with an OOB url, a room's invitation and a thread in the clear beside its ciphertext: the row that says it is not opened has none of them} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers v2
        ::test::omemoclient::romeoLearnsJuliet v2
        mock_rename ::tacky_omemo_read DoDecrypt DoDecrypt.real
        mock_proc ::tacky_omemo_read DoDecrypt {args} { error "a fault of ours" }
        catch {c conn feed [::test::omemoclient::romeoSends "words" v2 [list \
            [j x -ns jabber:x:oob { j url -body https://up.example/x.png }] \
            [j x -ns jabber:x:conference -jid lure@conference.example.org] \
            [j thread -body T1]]]}
        set r [lindex [c message messagestore rows $::test::omemoclient::ROMEO] end]
        mock_rename ::tacky_omemo_read DoDecrypt {}
        mock_rename ::tacky_omemo_read DoDecrypt.real DoDecrypt
        ::tacky_messagestore TakeFaults
        list [dict get $r body] [dict get $r attachments] [dict get $r invite] [dict get $r thread]
    } -result {{Message not opened yet: something went wrong here} {} {} {}}

test omemo-client-one-sender-takes-no-more-than-their-places \
    {the places to wait are counted by sender, who is known by the address the message came from where nothing else says it: past theirs, a message's row says at once that it could not be opened, and another sender's still waits} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::up
        set took {}
        for {set i 0} {$i < 21} {incr i} {
            set n [c message Unopened [j message -from mallory@example.org/a$i -type chat -id m$i { j body -body x }] fault {}]
            if {[dict exists $n omemo_waiting]} {
                c message KeepKeyWait mallory@example.org m$i [dict get $n omemo_waiting]
            }
            lappend took [dict exists $n omemo_waiting]
        }
        set other [c message Unopened [j message -from tybalt@example.org/b -type chat -id t1 { j body -body x }] fault {}]
        ::tacky_messagestore TakeFaults
        list [lrange $took 18 end] [xsearch $n body -get body] [dict exists $other omemo_waiting]
    } -result {{1 1 0} {Message could not be opened} 1}

# A contact's device list read again while we write to them (a chat just
# opened): what is sent meanwhile goes once the read is in.
test omemo-client-messages-sent-during-a-list-read-go-after-it-in-order \
    {messages sent while the contact's device list is read again are kept, go out once it is in, in the order they were written, keyed for the device it brought; nobody answering, they go by the list held} \
    {*}$::test::omemoclient::common -body {
        set ROMEO $::test::omemoclient::ROMEO
        set keep $::xmpp::client::omemo::LIST_SEND_WAIT_MS
        # {how many rows wait} and {id keys} of each message on the wire
        set wire {{} {
            lmap s [c conn get_written] {
                if {[dict get $s tag] ne "message" || ![llength [xsearch $s encrypted payload]]} continue
                lsort [lmap k [xsearch $s encrypted header key] { xsearch $k -get @rid }]
            }
        }}
        set ids {{} {
            lmap s [c conn get_written] {
                if {[dict get $s tag] ne "message" || ![llength [xsearch $s encrypted payload]]} continue
                xsearch $s -get @id
            }
        }}
        set written {{} {
            lmap r [c message messagestore rows $::test::omemoclient::ROMEO] {
                if {[dict getdef $r own_id ""] eq ""} continue
                dict get $r own_id
            }
        }}
        try {
            ::test::omemoclient::up
            ::test::omemoclient::romeoOffers legacy
            c omemo set_enabled -jid $ROMEO -value 1
            c message send -chat $ROMEO -body zero
            ::test::omemoclient::settleClient
            set ::test::omemoclient::RH(5151) [omemo_peer $ROMEO 5151]
            srv put $ROMEO [::xmpp::client::omemo::bundlesNode legacy 5151] current \
                [::xmpp::client::omemo::bundleToNode [$::test::omemoclient::RH(5151) bundle legacy]]
            srv put $ROMEO [::xmpp::client::omemo::devicesNode legacy] current \
                [::xmpp::client::omemo::deviceListToNode legacy {4242 5151}]
            c conn clear
            c omemo prepare_chat -jid $ROMEO
            foreach b {one two three} { c message send -chat $ROMEO -body $b }
            set out [list [llength [apply $wire]]]
            ::test::omemoclient::settleClient
            lappend out [apply $wire] [expr {[apply $ids] eq [lrange [apply $written] end-2 end]}]
            # Nobody answers the next read.
            c conn clear
            set ::xmpp::client::omemo::LIST_SEND_WAIT_MS 30
            c omemo prepare_chat -jid $ROMEO
            foreach b {four five} { c message send -chat $ROMEO -body $b }
            lappend out [llength [apply $wire]]
            after 90 {set ::test::omemoclient::waited 1}
            vwait ::test::omemoclient::waited
            c message send -chat $ROMEO -body six
            lappend out [llength [apply $wire]] [expr {[apply $ids] eq [lrange [apply $written] end-2 end]}]
        } finally {
            set ::xmpp::client::omemo::LIST_SEND_WAIT_MS $keep
        }
    } -result {0 {{4242 5151} {4242 5151} {4242 5151}} 1 0 3 1}

# The state and body of each message of ours in a chat, as the store has it.
proc ::test::omemoclient::ownRows {chat} {
    lmap r [c message messagestore rows $chat] {
        if {[dict getdef $r own_id ""] eq ""} continue
        list [dict get $r body] [dict get $r server_status] [dict get $r encryption]
    }
}

# The bodies in the clear and `sealed` for each encrypted one, as written.
proc ::test::omemoclient::wireOf {to} {
    lmap s [c conn get_written] {
        if {[dict get $s tag] ne "message" || [jid bare [xsearch $s -get @to]] ne $to
                || ![llength [xsearch $s body]]} continue
        expr {[llength [xsearch $s encrypted]] ? "sealed" : [xsearch $s body -get body]}
    }
}

# A read of the contact's list that fails for a passing reason.
proc ::test::omemoclient::listFails {} {
    set iqs [lmap s [c conn get_written] {
        if {[dict get $s tag] ne "iq" || [xsearch $s -get @to] ne $::test::omemoclient::ROMEO
                || ![string match *device* [xsearch $s pubsub items -get @node]]} continue
        xsearch $s -get @id
    }]
    c conn clear
    foreach id $iqs {
        c conn feed [j iq -from $::test::omemoclient::ROMEO -type error -id $id {
            j error -type wait { j remote-server-timeout -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
    }
}

test omemo-client-a-failed-read-of-an-absent-list-fails-no-line \
    {a chat the user switched on whose contact had no device list: a line written while the list is read again waits on when that read fails for a passing reason, and goes encrypted once the next one brings the list} \
    {*}$::test::omemoclient::common -body {
        set ROMEO $::test::omemoclient::ROMEO
        set keep $::xmpp::client::omemo::LIST_RETRY_MS
        try {
            set ::xmpp::client::omemo::LIST_RETRY_MS 40
            ::test::omemoclient::up
            c omemo set_enabled -jid $ROMEO -value 1
            c omemo prepare_chat -jid $ROMEO
            ::test::omemoclient::settleClient
            c conn clear
            c omemo prepare_chat -jid $ROMEO
            c message send -chat $ROMEO -body one
            ::test::omemoclient::listFails
            set out [list [::test::omemoclient::ownRows $ROMEO]]
            ::test::omemoclient::romeoOffers legacy
            after 120 {set ::test::omemoclient::waited 1}
            vwait ::test::omemoclient::waited
            ::test::omemoclient::settleClient
            lappend out [::test::omemoclient::wireOf $ROMEO]
        } finally {
            set ::xmpp::client::omemo::LIST_RETRY_MS $keep
        }
    } -result {{{one pending omemo}} sealed}

test omemo-client-a-line-to-a-contacts-full-jid-goes-after-the-list-read \
    {a line written to one client of the contact (his full JID) while his device list is read again goes once the read is in, as one written to his bare JID does} \
    {*}$::test::omemoclient::common -body {
        set ROMEO $::test::omemoclient::ROMEO
        ::test::omemoclient::up
        ::test::omemoclient::romeoOffers legacy
        c conn feed [j iq -type set -id push1 {
            j query -ns jabber:iq:roster { j item -jid $ROMEO -subscription both }
        }]
        c omemo prepare_chat -jid $ROMEO
        ::test::omemoclient::settleClient
        # {body omemo_profiles} of each line: the versions it was written in.
        set went {{chat} {
            lmap r [c message messagestore rows $chat] { list [dict get $r body] [dict get $r omemo_profiles] }
        }}
        c message send -chat $ROMEO/garden -body zero
        ::test::omemoclient::settleClient
        set out [list [apply $went $ROMEO/garden]]
        c omemo prepare_chat -jid $ROMEO
        c message send -chat $ROMEO/garden -body one
        lappend out [apply $went $ROMEO/garden]
        ::test::omemoclient::settleClient
        lappend out [apply $went $ROMEO/garden]
    } -result {{{zero legacy}} {{zero legacy} {one {}}} {{zero legacy} {one legacy}}}

# ---- the first line of a chat whose contact shows no OMEMO -------------------
#
# An account that signs in for the first time has no device list for some
# seconds. Read then, it is a contact without OMEMO, to whom a chat goes in the
# clear by default; so before the first line does, the lists are read again.

# Runs BODY with the first line's gap at GAP ms and its time at BOUND.
proc ::test::omemoclient::firstLine {gap bound body} {
    set keep [list $::xmpp::client::omemo::FIRST_ASK_GAP_MS $::xmpp::client::omemo::LIST_SEND_WAIT_MS]
    set ::xmpp::client::omemo::FIRST_ASK_GAP_MS $gap
    set ::xmpp::client::omemo::LIST_SEND_WAIT_MS $bound
    try { uplevel 1 $body } finally {
        lassign $keep ::xmpp::client::omemo::FIRST_ASK_GAP_MS ::xmpp::client::omemo::LIST_SEND_WAIT_MS
    }
}

# Up, and the chat opened with a contact who has no list: read as absent.
proc ::test::omemoclient::upAbsent {{jid ""}} {
    variable ROMEO
    up
    c omemo prepare_chat -jid [expr {$jid eq "" ? $ROMEO : $jid}]
    settleClient
    c conn clear
}

proc ::test::omemoclient::pauseFor {ms} {
    after $ms {set ::test::omemoclient::waited 1}
    vwait ::test::omemoclient::waited
}

# How often a device list of JID was asked for in what is written; timers that
# are due run first.
proc ::test::omemoclient::listReads {jid} {
    update
    llength [lmap s [c conn get_written] {
        if {[dict get $s tag] ne "iq" || [xsearch $s -get @type] ne "get" || [xsearch $s -get @to] ne $jid
                || [xsearch $s pubsub items -get @node] ni {eu.siacs.conversations.axolotl.devicelist urn:xmpp:omemo:2:devices}} continue
        set s
    }]
}

foreach p {legacy v2} {
    test omemo-client-first-line-finds-the-new-list-$p \
        "lines written to a contact read as having no OMEMO, whose device has listed itself since ($p): none goes in the clear, the lists are read once more for all of them, and they go encrypted in their order" \
        {*}$::test::omemoclient::common -body [string map [list @P@ $p] {
            ::test::omemoclient::firstLine 0 5000 {
                set ROMEO $::test::omemoclient::ROMEO
                ::test::omemoclient::upAbsent
                ::test::omemoclient::romeoOffers @P@
                set ::_emitted {}
                foreach b {one two three} { c message send -chat $ROMEO -body $b }
                set out [list [::test::omemoclient::wireOf $ROMEO] \
                    [dict get [c omemo chat_state -jid $ROMEO] peer_supports] [::test::omemoclient::listReads $ROMEO]]
                ::test::omemoclient::settleClient
                lappend out [::test::omemoclient::ownRows $ROMEO] [::test::omemoclient::wireOf $ROMEO]
                set ids [lmap r [c message messagestore rows $ROMEO] { dict get $r own_id }]
                lappend out [expr {[lmap m [::test::omemoclient::toRomeo] { xsearch $m -get @id }] eq $ids}] \
                    [lmap e $::_emitted {
                        if {[lindex $e 1] ne "<ChatState>"} continue
                        dict get [lrange $e 2 end] -state peer_supports
                    }]
            }
        }] -result {{} unknown 2 {{one pending omemo} {two pending omemo} {three pending omemo}} {sealed sealed sealed} 1 {unknown yes}}
}

test omemo-client-first-line-goes-in-the-clear-when-there-is-still-no-list \
    {the lists read once more and none there: the lines go in the clear, in their order, each row told so; what is written after that is asked about no more} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::firstLine 0 5000 {
            set ROMEO $::test::omemoclient::ROMEO
            ::test::omemoclient::upAbsent
            foreach b {one two} { c message send -chat $ROMEO -body $b }
            set out [list [::test::omemoclient::wireOf $ROMEO]]
            ::test::omemoclient::settleClient
            c message send -chat $ROMEO -body three
            lappend out [::test::omemoclient::wireOf $ROMEO] [::test::omemoclient::listReads $ROMEO] \
                [::test::omemoclient::ownRows $ROMEO] [dict get [c omemo chat_state -jid $ROMEO] reason]
        }
    } -result {{} {one two three} 2 {{one pending {}} {two pending {}} {three pending {}}} peer_unsupported}

test omemo-client-first-line-is-judged-from-the-store \
    {a chat where a line of ours went out before, as the store has it, is not asked about; one where all that is ours failed is} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::firstLine 0 5000 {
            set out {}
            foreach {jid status} {paris@verona.lit "" tybalt@verona.lit failed} {
                ::test::omemoclient::upAbsent $jid
                c message messagestore store [list [dict create timestamp 1000000 chat_jid $jid \
                    from_jid $::test::omemoclient::JBARE body before server_id "" own_id old-$jid origin_id old-$jid \
                    server_status $status]]
                c message send -chat $jid -body now
                lappend out [::test::omemoclient::wireOf $jid] [::test::omemoclient::listReads $jid]
            }
            set out
        }
    } -result {now 0 {} 2}

test omemo-client-first-line-waits-its-time-and-no-longer \
    {nobody answers the second read: the lines go in the clear when the time is over, in their order, and an answer that comes later sends nothing twice} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::firstLine 0 60 {
            set ROMEO $::test::omemoclient::ROMEO
            ::test::omemoclient::upAbsent
            foreach b {one two} { c message send -chat $ROMEO -body $b }
            set out [list [::test::omemoclient::wireOf $ROMEO]]
            ::test::omemoclient::pauseFor 150
            lappend out [::test::omemoclient::wireOf $ROMEO]
            set n [llength [::test::omemoclient::toRomeo]]
            ::test::omemoclient::settleClient
            lappend out $n [lmap r [::test::omemoclient::ownRows $ROMEO] { lindex $r 2 }]
        }
    } -result {{} {one two} 2 {{} {}}}

foreach {name how} {
    refused   {refuse_read forbidden}
    no-pep    {refuse_read service-unavailable}
    failed    {fail_read remote-server-timeout}
} {
    test omemo-client-first-line-second-read-$name \
        "the second read answered with an error ([lindex $how 1]): the first line goes in the clear, as it did" \
        {*}$::test::omemoclient::common -body [string map [list @M@ [lindex $how 0] @C@ [lindex $how 1]] {
            ::test::omemoclient::firstLine 0 5000 {
                set ROMEO $::test::omemoclient::ROMEO
                ::test::omemoclient::upAbsent
                foreach p {legacy v2} { srv @M@ [::xmpp::client::omemo::devicesNode $p] @C@ }
                c message send -chat $ROMEO -body one
                set out [list [::test::omemoclient::wireOf $ROMEO]]
                ::test::omemoclient::settleClient
                lappend out [::test::omemoclient::wireOf $ROMEO]
            }
        }] -result {{} one}
}

test omemo-client-first-line-outlives-a-lost-link \
    {the link goes while the contact is asked about: the line stays, waiting as encrypted, and on the next connection, his device listed by then, it goes encrypted} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::firstLine 0 60 {
            set ROMEO $::test::omemoclient::ROMEO
            ::test::omemoclient::upAbsent
            c message send -chat $ROMEO -body one
            c conn fire_disconnect gone
            ::test::omemoclient::pauseFor 150
            set out [list [::test::omemoclient::wireOf $ROMEO] [::test::omemoclient::ownRows $ROMEO]]
            ::test::omemoclient::romeoOffers legacy
            c conn clear
            ::test::omemoclient::up
            c omemo prepare_chat -jid $ROMEO
            ::test::omemoclient::settleClient
            c message OnOmemoSelfReady
            ::test::omemoclient::settleClient
            lappend out [lindex [c message messagestore rows $ROMEO] 0]
            lset out 2 [list [dict get [lindex $out 2] encryption] [dict get [lindex $out 2] omemo_profiles]]
        }
    } -result {{} {{one pending omemo}} {omemo legacy}}

test omemo-client-first-line-and-the-users-switch \
    {switched off by the user, a chat's first line goes in the clear at once and nobody is asked; switched off while the contact is asked about, what waits goes in the clear at once; switched on meanwhile, it fails closed} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::firstLine 0 5000 {
            set out {}
            foreach {jid before after} {
                paris@verona.lit 0 "" tybalt@verona.lit "" 0 nurse@verona.lit "" 1
            } {
                ::test::omemoclient::upAbsent $jid
                if {$before ne ""} { c omemo set_enabled -jid $jid -value $before }
                c message send -chat $jid -body one
                if {$after ne ""} { c omemo set_enabled -jid $jid -value $after }
                lappend out [::test::omemoclient::wireOf $jid]
                if {$before ne ""} { lappend out [::test::omemoclient::listReads $jid] }
                ::test::omemoclient::settleClient
                lappend out [::test::omemoclient::ownRows $jid]
            }
            set out
        }
    } -result {one 0 {{one pending {}}} one {{one pending {}}} {} {{one failed omemo}}}

test omemo-client-first-line-asks-no-gateway-component-or-ourselves \
    {a component, a gateway's user and our own account are not asked about once more; a room's occupant neither} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::firstLine 0 5000 {
            ::test::omemoclient::upAbsent
            c conn feed [j iq -type set -id push1 {
                j query -ns jabber:iq:roster { j item -jid telegram.example.org -subscription both }
            }]
            set out {}
            foreach jid [list 123@telegram.example.org bot.example.org $::test::omemoclient::JBARE room@muc.example.org/bob] {
                c omemo prepare_chat -jid $jid
                ::test::omemoclient::settleClient
                lappend out [c omemo AskBeforeClear $jid]
            }
            lappend out [c omemo AskBeforeClear $::test::omemoclient::ROMEO]
        }
    } -result {0 0 0 0 1}

test omemo-client-first-line-is-not-asked-about-at-once \
    {a line written before anything of the contact was read: his lists, read as absent, are read again only after a while, since a new account lists its device in that time; a notification of the list sends the line, encrypted, without that read's answer} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::firstLine 100 5000 {
            set ROMEO $::test::omemoclient::ROMEO
            set out {}
            ::test::omemoclient::up
            c conn clear
            c message send -chat $ROMEO -body one
            ::test::omemoclient::settleClient
            lappend out [::test::omemoclient::wireOf $ROMEO] [::test::omemoclient::ownRows $ROMEO] [::test::omemoclient::listReads $ROMEO]
            ::test::omemoclient::pauseFor 150
            lappend out [::test::omemoclient::listReads $ROMEO]
            ::test::omemoclient::romeoOffers legacy
            c conn feed [j message -from $ROMEO -to $::test::omemoclient::JFULL {
                j event -ns http://jabber.org/protocol/pubsub#event {
                    j items -node [::xmpp::client::omemo::devicesNode legacy] {
                        j item -id current { j #as-is [::xmpp::client::omemo::deviceListToNode legacy 4242] }
                    }
                }
            }]
            ::test::omemoclient::settleClient
            lappend out [::test::omemoclient::wireOf $ROMEO]
        }
    } -result {{} {{one pending omemo}} 2 4 sealed}

# A file, an album and a forward as the first thing: the upload waits, since
# whether it is encrypted is settled as it starts.
foreach {has want} {
    1 {0 1 {omemo aesgcm} {}}
    0 {0 0 {{} https} 1}
} {
    test omemo-client-first-file-waits-for-the-answer-$has \
        "a file sent first to a contact read as having no OMEMO goes up only once his lists were read again: [expr {$has ? "encrypted, his device listed by then" : "in the clear, there being none"}]" \
        {*}$::test::omemoclient::common -body [string map [list @HAS@ $has] {
            ::test::omemoclient::firstLine 0 5000 {
                set ROMEO $::test::omemoclient::ROMEO
                ::test::omemoclient::upAbsent
                if {@HAS@} { ::test::omemoclient::romeoOffers legacy }
                ::test::omemoclient::stubUploads
                try {
                    c message send_file -chat $ROMEO -path [makeFile bytes first.jpg] -mime image/jpeg
                    set out [llength $::test::omemoclient::uploads]
                    ::test::omemoclient::settleClient
                    set u [lindex $::test::omemoclient::uploads 0]
                    lappend out [dict get $u -encrypt]
                    set url [expr {@HAS@ ? "aesgcm://up.example/x.jpg#[string repeat ab 44]" : "https://up.example/x.jpg"}]
                    {*}[dict get $u -command] $url
                    ::test::omemoclient::settleClient
                } finally { ::test::omemoclient::unstubUploads }
                set row [lindex [c message messagestore rows $ROMEO] end]
                lappend out [list [dict get $row encryption] \
                    [lindex [split [dict get [lindex [dict get $row attachments] 0] url] :] 0]]
                lappend out [expr {[::test::omemoclient::wireOf $ROMEO] eq [list $url] ? 1 : ""}]
            }
        }] -result $want
}

foreach {has want} {
    1 {0 {1 1 1} omemo files}
    0 {0 {0 0 0} {} album}
} {
    test omemo-client-first-album-waits-for-the-answer-$has \
        "an album sent first to a contact read as having no OMEMO goes up only once his lists were read again: [expr {$has ? "encrypted, his device listed by then" : "in the clear, there being none"}], and none of it fails" \
        {*}$::test::omemoclient::common -body [string map [list @HAS@ $has] {
            ::test::omemoclient::firstLine 0 5000 {
                set ROMEO $::test::omemoclient::ROMEO
                ::test::omemoclient::upAbsent
                if {@HAS@} { ::test::omemoclient::romeoOffers legacy }
                ::test::omemoclient::stubUploads
                try {
                    c message send_album -chat $ROMEO -files [::test::omemoclient::albumPaths]
                    set out [llength $::test::omemoclient::uploads]
                    ::test::omemoclient::settleClient
                    foreach i {0 1 2} {
                        if {@HAS@} { ::test::omemoclient::upDone $i } else {
                            {*}[dict get [lindex $::test::omemoclient::uploads $i] -command] https://up.example/$i.jpg
                            ::test::omemoclient::settleClient
                        }
                    }
                } finally { ::test::omemoclient::unstubUploads }
                lappend out [lmap u $::test::omemoclient::uploads { dict get $u -encrypt }]
                set row [::test::omemoclient::albumRow]
                if {[dict get $row server_status] eq "failed"} { lappend out [dict get $row fail_text] }
                lappend out [dict get $row encryption] [dict get $row attach form]
            }
        }] -result $want
}

foreach {has want} {1 {{} 1} 0 {{} 0}} {
    test omemo-client-first-upload-slot-waits-for-the-answer-$has \
        "a host's slot for the first file to such a contact is given once his lists were read again, and says $has for encrypt" \
        {*}$::test::omemoclient::common -body [string map [list @HAS@ $has] {
            ::test::omemoclient::firstLine 0 5000 {
                set ROMEO $::test::omemoclient::ROMEO
                ::test::omemoclient::upAbsent
                if {@HAS@} { ::test::omemoclient::romeoOffers legacy }
                mock_rename ::tacky_file slot slot.real
                mock_proc ::tacky_file slot {args} { {*}[dict get $args -command] [dict create put p get g] }
                set ::test::omemoclient::slot {}
                try {
                    c message upload_slot -chat $ROMEO -name a.jpg -size 5 -onerror {lappend ::test::omemoclient::slot} \
                        -command {apply {s { lappend ::test::omemoclient::slot [dict get $s encrypt] }}}
                    set out [list $::test::omemoclient::slot]
                    ::test::omemoclient::settleClient
                    lappend out {*}$::test::omemoclient::slot
                } finally {
                    mock_rename ::tacky_file slot {}
                    mock_rename ::tacky_file slot.real slot
                }
                set out
            }
        }] -result $want
}

test omemo-client-first-forward-waits-for-the-answer \
    {a message forwarded first to a contact read as having no OMEMO waits as a line does, and goes encrypted, his device listed by then} \
    {*}$::test::omemoclient::common -body {
        ::test::omemoclient::firstLine 0 5000 {
            set ROMEO $::test::omemoclient::ROMEO
            ::test::omemoclient::upAbsent
            c message messagestore store [list [dict create timestamp 1000000 chat_jid paris@verona.lit \
                from_jid paris@verona.lit body heard server_id s1 own_id "" origin_id o1]]
            ::test::omemoclient::romeoOffers legacy
            c message forward -chat paris@verona.lit -id [row_id_of c paris@verona.lit 1000000] -to $ROMEO
            set out [list [::test::omemoclient::wireOf $ROMEO]]
            ::test::omemoclient::settleClient
            lappend out [::test::omemoclient::wireOf $ROMEO]
        }
    } -result {{} sealed}
