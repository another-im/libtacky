# PQ-OMEMO2 (profile pq) under a real tacky_client: what the message module
# does around it -- the stanza a chat set to pq sends (one PQ-OMEMO2 element,
# its marker, the hints beside it and the chat state inside), the receipts
# and markers it seals whatever the servers say, and the corrections a row
# read under pq takes (proto-XEP OMEMO-PQXDH §4.6.10, §4.7, §6.13). The
# module's own rules are test_omemo_pq.tcl's.
# protocols: omemo

package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::omemoharness

namespace eval ::test::pqclient {
    variable JBARE  juliet@capulet.lit
    variable JFULL  juliet@capulet.lit/balcony
    variable ROMEO  romeo@montague.lit
    variable RDEV   4242
    variable seq    0
    namespace path ::xmpp::client::omemo
}

tacky::type pq_client_probe {
    option -client -default ""
    method written {} { return [$options(-client) conn get_written] }
    method feed {stanza} { $options(-client) conn feed $stanza }
    method clear {} { $options(-client) conn clear }
}

proc ::test::pqclient::settle {} {
    variable JBARE
    for {set i 0} {$i < 12} {incr i} {
        update
        if {[srv answer probe $JBARE] == 0} {
            update
            if {[srv answer probe $JBARE] == 0} return
        }
    }
}

# Juliet up, romeo's PQ-OMEMO2 keys (and with $v2 his OMEMO 2 ones) on his
# PEP, romeo knowing juliet's, the chat set to pq and warmed.
proc ::test::pqclient::pqChat {{v2 0}} {
    variable JFULL; variable JBARE; variable ROMEO; variable RDEV
    c conn configure -bound-jid $JFULL
    c conn fire_ready 0
    settle
    set ps [expr {$v2 ? {pq v2} : {pq}}]
    set dev [c omemo device_id]
    foreach p $ps {
        srv put $ROMEO [devicesNode $p] current [deviceListToNode $p [list $RDEV]]
        srv put $ROMEO [bundlesNode $p] $RDEV [bundleToNode [$::R bundle $p]]
        $::R set_device_list $JBARE $p [list $dev]
        $::R set_device_list $ROMEO $p [list $RDEV]
        $::R set_bundle $JBARE $dev [bundleFromNode [srv item $JBARE [bundlesNode $p] $dev] $p]
    }
    c omemo set_enabled -jid $ROMEO -value 1
    c omemo set_mode -jid $ROMEO -mode pq
    catch {c omemo encrypt_message $ROMEO warm-up}
    settle
    c conn clear
}

# The <message/>s written to romeo.
proc ::test::pqclient::toRomeo {} {
    lmap w [c conn get_written] {
        if {[dict get $w tag] ne "message" || [xsearch $w -get @to] ne $::test::pqclient::ROMEO} continue
        set w
    }
}

# What romeo reads of $s's PQ-OMEMO2 element: its envelope's <content/>.
proc ::test::pqclient::content {s} {
    variable JBARE
    foreach e [xsearch $s encrypted] {
        if {[profileOf $e] ne "pq"} continue
        set d [$::R decrypt $JBARE [encFromNode $e] $::test::pqclient::ROMEO]
        if {[dict get $d status] ne "ok"} { return "romeo: [dict get $d status]" }
        return [lindex [xsearch [::tacky::core::xml::parse [encoding convertfrom utf-8 \
            [dict get $d plaintext]]] content] 0]
    }
    return "no pq element"
}

# Romeo's message to juliet under $p, $inner beside the body in the envelope.
proc ::test::pqclient::romeoSends {text {p pq} {inner {}} {outer {}}} {
    variable JFULL; variable JBARE; variable ROMEO
    if {$p eq "pq"} {
        set pt [$::R pq_envelope $text $JBARE $inner]
    } else {
        set pt [::tacky::core::xml::write [j envelope -ns urn:xmpp:sce:1 {
            j content { j body -ns jabber:client -body $text; foreach n $inner { j #as-is $n } }
            j rpad -body abc
            j time -stamp [clock format [clock seconds] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
            j to -jid $JBARE
            j from -jid $ROMEO
        }]]
        set pt [encoding convertto utf-8 $pt]
    }
    set r [$::R encrypt $p [list $JBARE] $pt]
    j message -from $ROMEO/garden -to $JFULL -type chat -id m[incr ::test::pqclient::seq] {
        j #as-is [encToNode [dict get $r enc]]
        j body -body "I sent you an OMEMO encrypted message but your client doesn't support OMEMO."
        j origin-id -ns urn:xmpp:sid:0 -id o$::test::pqclient::seq
        j stanza-id -ns urn:xmpp:sid:0 -id sid-$::test::pqclient::seq -by $JBARE
        foreach n $outer { j #as-is $n }
    }
}

proc ::test::pqclient::rows {} {
    lmap row [c message messagestore rows $::test::pqclient::ROMEO] {
        if {![dict exists $row body] || [dict get $row body] eq ""} continue
        list [dict get $row body] [dict getdef $row omemo_profiles ""]
    }
}

set ::test::pqclient::common [tacky_env \
    -mock conn -capture-emit 1 \
    -backend-client {-host capulet.lit -port 5222
                  -username juliet -password pass -resource balcony} \
    -extra-setup {
        omemo_fake_server create srv
        pq_client_probe create probe -client c
        set ::R [omemo_peer $::test::pqclient::ROMEO $::test::pqclient::RDEV]
    } -extra-cleanup {
        catch {$::R destroy}
        unset -nocomplain ::R
        catch {probe destroy}
        catch {srv destroy}
    }]

test pqclient-send-1 {a message in a chat set to pq: one PQ-OMEMO2 element named by its marker, the receipt and marker requests beside it, the chat state and the body inside it, nothing else beside} \
    {*}$::test::pqclient::common -body {
        ::test::pqclient::pqChat
        c message send -chat $::test::pqclient::ROMEO -body "but soft"
        ::test::pqclient::settle
        set s [lindex [::test::pqclient::toRomeo] 0]
        set inside [::test::pqclient::content $s]
        list [lmap e [xsearch $s encrypted] { ::xmpp::client::omemo::profileOf $e }] \
            [xsearch $s encryption -get @namespace] [xsearch $s encryption -get @name] \
            [lsort [lmap c [dict get $s children] { dict get $c tag }]] \
            [xsearch $inside body -get body] [llength [xsearch $inside active]] \
            [llength [xsearch $inside markable]] [llength [xsearch $inside request]]
    } -result {pq urn:monocles:omemo-pq:1 PQ-OMEMO2 {body encrypted encryption markable origin-id request store} {but soft} 1 0 0}

test pqclient-recv-1 {a PQ-OMEMO2 message is stored as one, under pq} \
    {*}$::test::pqclient::common -body {
        ::test::pqclient::pqChat
        c conn feed [::test::pqclient::romeoSends "with love's light wings"]
        ::test::pqclient::settle
        ::test::pqclient::rows
    } -result {{{with love's light wings} pq}}

test pqclient-signals-1 {in a chat set to pq a receipt, a displayed marker and a reaction go sealed under PQ-OMEMO2 at once, the servers asked nothing, none in the clear (§6.13)} \
    {*}$::test::pqclient::common -body {
        ::test::pqclient::pqChat
        set ROMEO $::test::pqclient::ROMEO
        c message SendMarker $ROMEO/garden received {urn:xmpp:receipts urn:xmpp:chat-markers:0} m1 $ROMEO
        c message SendMarker $ROMEO displayed urn:xmpp:chat-markers:0 m1 $ROMEO
        c message SendReactions $ROMEO chat m1 👍
        update
        lmap s [lmap w [c conn get_written] {
            if {[dict get $w tag] ne "message" || [jid bare [xsearch $w -get @to]] ne $ROMEO} continue
            set w
        }] {
            list [lsort [lmap c [dict get $s children] { dict get $c tag }]] \
                [xsearch $s encryption -get @name] \
                [lsort [lmap c [dict get [::test::pqclient::content $s] children] { dict get $c tag }]]
        }
    } -result {{{encrypted encryption origin-id} PQ-OMEMO2 {received received}} {{encrypted encryption origin-id store} PQ-OMEMO2 displayed} {{encrypted encryption origin-id store} PQ-OMEMO2 reactions}}

test pqclient-correct-1 {a row read under pq is corrected by a correction sealed under pq, never by one under OMEMO 2 from the same device} \
    {*}$::test::pqclient::common -body {
        ::test::pqclient::pqChat 1
        c conn feed [::test::pqclient::romeoSends "original" pq]
        ::test::pqclient::settle
        set orig o$::test::pqclient::seq
        c conn feed [::test::pqclient::romeoSends "by omemo 2" v2 [list [j replace -ns urn:xmpp:message-correct:0 -id $orig]]]
        ::test::pqclient::settle
        set after1 [lindex [::test::pqclient::rows] 0 0]
        c conn feed [::test::pqclient::romeoSends "by pq" pq [list [j replace -ns urn:xmpp:message-correct:0 -id $orig]]]
        ::test::pqclient::settle
        list $after1 [lindex [::test::pqclient::rows] 0 0]
    } -result {original {by pq}}

test pqclient-retract-1 {a row read under pq is not retracted by a cleartext <retract/>} \
    {*}$::test::pqclient::common -body {
        ::test::pqclient::pqChat
        c conn feed [::test::pqclient::romeoSends "keep me" pq]
        ::test::pqclient::settle
        set orig o$::test::pqclient::seq
        c conn feed [j message -from $::test::pqclient::ROMEO/garden -to $::test::pqclient::JFULL -type chat -id r1 {
            j retract -ns urn:xmpp:message-retract:1 -id $orig
            j body -body "This message was retracted."
            j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:message-retract:1
        }]
        ::test::pqclient::settle
        set row [lindex [c message messagestore rows $::test::pqclient::ROMEO] 0]
        list [dict get $row body] [dict getdef $row retracted 0]
    } -result {{keep me} 0}

test pqclient-fail-1 {a send in a chat set to pq whose peer has no PQ-OMEMO2 device fails as pq_no_device; one in a mode this build does not know as mode_unsupported} \
    {*}$::test::pqclient::common -body {
        set ROMEO $::test::pqclient::ROMEO
        c conn configure -bound-jid $::test::pqclient::JFULL
        c conn fire_ready 0
        ::test::pqclient::settle
        srv put $ROMEO [::xmpp::client::omemo::devicesNode pq] current [::xmpp::client::omemo::deviceListToNode pq {}]
        c omemo set_enabled -jid $ROMEO -value 1
        c omemo set_mode -jid $ROMEO -mode pq
        c message send -chat $ROMEO -body one
        ::test::pqclient::settle
        set r1 [lindex [c message messagestore rows $ROMEO] end]
        c setting set -key omemo.mode.$ROMEO -value pq-next
        c message send -chat $ROMEO -body two
        ::test::pqclient::settle
        set r2 [lindex [c message messagestore rows $ROMEO] end]
        list [dict get $r1 server_status] [dict get $r1 fail_reason] [dict get $r2 server_status] [dict get $r2 fail_reason]
    } -result {failed pq_no_device failed mode_unsupported}

cleanupTests
