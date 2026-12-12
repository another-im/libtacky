# XEP-0491 WebXDC in an OMEMO chat (webxdc.tcl, since 1.3.0): an app's state
# updates and realtime data inside the OMEMO 2 envelope (XEP-0420), with
# nothing of the app beside the ciphertext, and read back on the decrypt
# path. Real ratchets, as test_groupcall_omemo.tcl has them: juliet is a
# tacky_client with the real omemo module over a fake PEP server, romeo an
# omemo_test_peer on the same ratchet, so what juliet seals romeo opens with
# his own keys and what he seals she opens. The room's case is in
# test_omemo_muc.tcl, beside its harness.
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::omemoharness

namespace eval ::test::wxo {
    variable JBARE  juliet@capulet.lit
    variable JFULL  juliet@capulet.lit/balcony
    variable ROMEO  romeo@montague.lit
    variable RFULL  romeo@montague.lit/garden
    variable RDEV   4242
    variable NS_WX  urn:xmpp:webxdc:0
    variable APP    018fe972-ea89-7f4b-90f8-729b85b7f32d
}

tacky::type wxo_probe {
    option -client -default ""
    method written {} { return [$options(-client) conn get_written] }
    method feed {stanza} { $options(-client) conn feed $stanza }
    method clear {} { $options(-client) conn clear }
}

set ::test::wxo::env [tacky_env -mock conn -capture-emit 1 \
    -backend-client {-host capulet.lit -port 5222
                  -username juliet -password pass -resource balcony
                  -owner ::tacky} \
    -extra-setup {
        omemo_fake_server create srv
        wxo_probe create probe -client c
        set ::R [omemo_peer $::test::wxo::ROMEO $::test::wxo::RDEV]
        set ::tacky_webxdc::SEAL_RETRY_MS 1
        c roster StoreItem [j item -jid $::test::wxo::ROMEO -subscription both]
    } -extra-cleanup {
        set ::tacky_webxdc::SEAL_RETRY_MS 500
        catch {$::R destroy}
        unset -nocomplain ::R
        catch {probe destroy}
        catch {srv destroy}
    }]

proc ::test::wxo::up {} {
    variable JFULL
    c conn configure -bound-jid $JFULL
    c conn fire_ready 0
    settle
}

proc ::test::wxo::settle {} {
    variable JBARE
    for {set i 0} {$i < 40} {incr i} {
        after 2
        update
        if {[srv answer probe $JBARE] == 0} return
    }
}

# Romeo's device on his list under $p, with its bundle.
proc ::test::wxo::romeoOffers {p} {
    variable ROMEO; variable RDEV
    srv put $ROMEO [::xmpp::client::omemo::devicesNode $p] current \
        [::xmpp::client::omemo::deviceListToNode $p [list $RDEV]]
    srv put $ROMEO [::xmpp::client::omemo::bundlesNode $p $RDEV] \
        [expr {$p eq "v2" ? $RDEV : "current"}] \
        [::xmpp::client::omemo::bundleToNode [$::R bundle $p]]
}

# Romeo learns juliet's :2 device, to seal to her.
proc ::test::wxo::romeoLearnsJuliet {} {
    variable JBARE
    set dev [c omemo device_id]
    $::R set_device_list $JBARE v2 [list $dev]
    set bundle [srv item $JBARE [::xmpp::client::omemo::bundlesNode v2 $dev] $dev]
    $::R set_bundle $JBARE $dev [::xmpp::client::omemo::bundleFromNode $bundle v2]
}

# The messages juliet wrote to romeo, oldest first.
proc ::test::wxo::toRomeo {} {
    variable ROMEO
    lmap w [c conn get_written] {
        if {[dict get $w tag] ne "message" || [xsearch $w -get @to] ne $ROMEO} continue
        set w
    }
}

# A message as {its type, its children's tags, the webxdc elements beside
# the ciphertext, the :2 element's rids, what romeo reads of the envelope:
# its content's tags and that content}.
proc ::test::wxo::shape {m} {
    variable JBARE; variable NS_WX
    set outside [lmap c [dict get $m children] { dict get $c tag }]
    set clear [expr {[llength [xsearch $m * -ns $NS_WX]] + [llength [xsearch $m thread]]
        + [llength [xsearch $m body]]}]
    set enc [xsearch $m encrypted -ns urn:xmpp:omemo:2 -get node]
    if {$enc eq ""} { return [list [xsearch $m -get @type] $outside $clear {} {}] }
    set rids [lsort -unique [xsearch $enc header keys key -gather @rid]]
    set d [$::R decrypt $JBARE [::xmpp::client::omemo::encFromNode $enc]]
    if {[dict get $d status] ne "ok"} {
        return [list [xsearch $m -get @type] $outside $clear $rids [dict get $d status]]
    }
    set env [::tacky::xmpp::sce::unwrap [dict get $d plaintext] -from $JBARE -to [$::R account_jid]]
    list [xsearch $m -get @type] $outside $clear $rids \
        [lmap c [dict get $env content] { dict get $c tag }] [dict get $env content]
}

# Romeo's sealed message to juliet: $content inside the :2 envelope, $outer
# beside it.
proc ::test::wxo::romeoSends {id type content outer} {
    variable JBARE; variable RFULL; variable JFULL; variable ROMEO
    romeoLearnsJuliet
    set envb [::tacky::xmpp::sce::serialize [::tacky::xmpp::sce::wrap $content \
        -to $JBARE -from $ROMEO]]
    set r [$::R encrypt v2 [list $JBARE] $envb]
    c conn feed [j message -from $RFULL -to $JFULL -type $type -id $id {
        j #as-is [::xmpp::client::omemo::encToNode [dict get $r enc]]
        j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:omemo:2
        foreach o $outer { j #as-is $o }
    }]
    settle
}

proc ::test::wxo::events {name} {
    set out {}
    foreach e $::_emitted {
        if {[lrange $e 0 1] eq [list webxdc $name]} { lappend out [dict remove [lrange $e 2 end] -acc] }
    }
    return $out
}

proc ::test::wxo::rows {} {
    variable ROMEO
    lmap m [dict get [c message messagestore get latest $ROMEO] messages] {
        if {[dict exists $m content] && [dict get $m content type] eq "omemo_session"} continue
        set m
    }
}

test webxdc-omemo-an-update-rides-inside-the-envelope \
    {in a chat whose OMEMO is on, send_update to a peer on OMEMO 2 goes inside the :2 envelope: beside the ciphertext only the marker, the origin-id and <store/>, no body; romeo reads the thread, the <x/> with document and payload and the info in it; it is filed as ours} \
    {*}$::test::wxo::env -body {
        ::test::wxo::up
        ::test::wxo::romeoOffers v2
        c omemo envelope_check $::test::wxo::ROMEO
        ::test::wxo::settle
        set id [c webxdc send_update -jid $::test::wxo::ROMEO -app_id $::test::wxo::APP \
            -payload {{"move":"e4"}} -info "Juliet moved." -document Chess]
        ::test::wxo::settle
        set ms [::test::wxo::toRomeo]
        lassign [::test::wxo::shape [lindex $ms end]] type outside clear rids tags content
        set x [lindex $content [lsearch -exact $tags x]]
        list [llength $ms] $type $outside $clear [expr {$::test::wxo::RDEV in $rids}] $tags \
            [xsearch [lindex $content 0] -get body] \
            [xsearch $x document -ns $::test::wxo::NS_WX -get body] \
            [xsearch $x json -ns urn:xmpp:json:0 -get body] \
            [expr {[xsearch [lindex $ms end] origin-id -ns urn:xmpp:sid:0 -get @id] eq $id}] \
            [lmap u [c webxdc updates -jid $::test::wxo::ROMEO -app_id $::test::wxo::APP] {
                list [dict get $u is_own] [dict get $u info]
            }]
    } -result [list 1 chat {encrypted encryption origin-id store} 0 1 {thread x body} \
        018fe972-ea89-7f4b-90f8-729b85b7f32d Chess {{"move":"e4"}} 1 {{1 {Juliet moved.}}}]

test webxdc-omemo-realtime-data-rides-inside-the-envelope \
    {send_realtime in an OMEMO chat is a chat message whose ciphertext holds the thread and Cheogram's <x><data/></x>, <no-store/> beside it and nothing of the app} \
    {*}$::test::wxo::env -body {
        ::test::wxo::up
        ::test::wxo::romeoOffers v2
        c omemo envelope_check $::test::wxo::ROMEO
        ::test::wxo::settle
        c webxdc send_realtime -jid $::test::wxo::ROMEO -app_id $::test::wxo::APP -data "hello\n"
        ::test::wxo::settle
        lassign [::test::wxo::shape [lindex [::test::wxo::toRomeo] end]] type outside clear rids tags content
        list $type $outside $clear $tags [xsearch [lindex $content 1] data -ns urn:xmpp:webxdc:0 -get body]
    } -result {chat {encrypted encryption no-store} 0 {thread x} aGVsbG8K}

test webxdc-omemo-an-update-waits-for-the-keys \
    {an update sent before the peer's lists are in waits for them and then goes sealed, never in the clear} \
    {*}$::test::wxo::env -body {
        ::test::wxo::up
        ::test::wxo::romeoOffers v2
        c webxdc send_update -jid $::test::wxo::ROMEO -app_id $::test::wxo::APP -payload {{}}
        set early [llength [::test::wxo::toRomeo]]
        for {set i 0} {$i < 10} {incr i} { ::test::wxo::settle; after 5; update }
        set ms [::test::wxo::toRomeo]
        set sh [::test::wxo::shape [lindex $ms end]]
        list $early [llength $ms] [lindex $sh 2] [lindex $sh 4]
    } -result {0 1 0 {thread x}}

test webxdc-omemo-a-legacy-only-peer-is-refused \
    {to a peer whose devices are on the 0.3 list alone, send_update and send_realtime refuse ({WEBXDC ENCRYPTED}) and nothing goes to the peer} \
    {*}$::test::wxo::env -body {
        ::test::wxo::up
        ::test::wxo::romeoOffers legacy
        c omemo envelope_check $::test::wxo::ROMEO
        ::test::wxo::settle
        set c1 [catch {c webxdc send_update -jid $::test::wxo::ROMEO -app_id $::test::wxo::APP -payload {{}}} e1 o1]
        set c2 [catch {c webxdc send_realtime -jid $::test::wxo::ROMEO -app_id $::test::wxo::APP -data x} e2 o2]
        ::test::wxo::settle
        list $c1 [dict get $o1 -errorcode] $c2 [dict get $o2 -errorcode] [llength [::test::wxo::toRomeo]] \
            [c webxdc updates -jid $::test::wxo::ROMEO -app_id $::test::wxo::APP]
    } -result {1 {WEBXDC ENCRYPTED} 1 {WEBXDC ENCRYPTED} 0 {}}

test webxdc-omemo-off-goes-in-the-clear \
    {with the chat's OMEMO switched off, the update goes in the clear as before} \
    {*}$::test::wxo::env -body {
        ::test::wxo::up
        ::test::wxo::romeoOffers v2
        c omemo set_enabled -jid $::test::wxo::ROMEO -value 0
        c webxdc send_update -jid $::test::wxo::ROMEO -app_id $::test::wxo::APP -payload {{}}
        lrange [::test::wxo::shape [lindex [::test::wxo::toRomeo] end]] 0 1
    } -result {chat {thread x origin-id store}}

test webxdc-omemo-a-sealed-update-is-read-after-decryption \
    {romeo's update inside a :2 envelope is filed under his bare JID and told as <Update>, and makes no chat row} \
    {*}$::test::wxo::env -body {
        ::test::wxo::up
        ::test::wxo::romeoSends u1 chat [list [j thread -ns jabber:client -body $::test::wxo::APP] \
            [j x -ns $::test::wxo::NS_WX { j json -ns urn:xmpp:json:0 -body {{"move":"e5"}} }] \
            [j body -ns jabber:client -body "Romeo moved."]] \
            [list [j origin-id -ns urn:xmpp:sid:0 -id u1] [j store -ns urn:xmpp:hints]]
        list [lmap u [c webxdc updates -jid $::test::wxo::ROMEO -app_id $::test::wxo::APP] {
                list [dict get $u sender] [dict get $u is_own] [dict get $u info] [dict get $u payload]
            }] [::test::wxo::events <Update>] [llength [::test::wxo::rows]]
    } -result [list [list [list romeo@montague.lit 0 {Romeo moved.} {{"move":"e5"}}]] \
        [list [list -jid romeo@montague.lit -app_id 018fe972-ea89-7f4b-90f8-729b85b7f32d -serial 1]] 0]

test webxdc-omemo-sealed-realtime-data-is-told \
    {romeo's realtime data inside a :2 envelope, a no-store headline, is told as <Realtime> with its bytes and stored nowhere} \
    {*}$::test::wxo::env -body {
        ::test::wxo::up
        ::test::wxo::romeoSends r1 headline [list [j thread -ns jabber:client -body $::test::wxo::APP] \
            [j data -ns $::test::wxo::NS_WX -body aGk=]] [list [j no-store -ns urn:xmpp:hints]]
        list [::test::wxo::events <Realtime>] \
            [c webxdc updates -jid $::test::wxo::ROMEO -app_id $::test::wxo::APP] [llength [::test::wxo::rows]]
    } -result [list [list [list -jid romeo@montague.lit -app_id 018fe972-ea89-7f4b-90f8-729b85b7f32d \
        -from romeo@montague.lit -data hi]] {} 0]

# A clear update and Cheogram's clear realtime data from romeo, and the
# carbon of a clear update of our own other device's, as they would come.
proc ::test::wxo::clearOnes {} {
    variable RFULL; variable JFULL; variable JBARE; variable ROMEO; variable APP; variable NS_WX
    c conn feed [j message -from $RFULL -to $JFULL -type chat -id cu1 {
        j thread -body $::test::wxo::APP
        j x -ns $::test::wxo::NS_WX { j json -ns urn:xmpp:json:0 -body {{"move":"clear"}} }
        j store -ns urn:xmpp:hints
    }]
    c conn feed [j message -from $RFULL -to $JFULL -type chat -id cr1 {
        j thread -body $::test::wxo::APP
        j no-store -ns urn:xmpp:hints
        j x -ns $::test::wxo::NS_WX { j data -ns $::test::wxo::NS_WX -body aGk= }
    }]
    c conn feed [j message -from $JBARE -to $JFULL {
        j sent -ns urn:xmpp:carbons:2 {
            j forwarded -ns urn:xmpp:forward:0 {
                j message -type chat -id cu2 -from $::test::wxo::JBARE/phone -to $::test::wxo::ROMEO {
                    j thread -body $::test::wxo::APP
                    j x -ns $::test::wxo::NS_WX { j json -ns urn:xmpp:json:0 -body {{"mine":1}} }
                }
            }
        }
    }]
    settle
}

test webxdc-omemo-a-clear-update-into-an-encrypted-chat-is-dropped \
    {with romeo's chat encrypted (his :2 device known, OMEMO on by default), a clear update and clear realtime data from him, and the carbon of a clear update of our own other device, are neither filed nor told, and make no row (Cheogram sends updates in the clear in an OMEMO chat)} \
    {*}$::test::wxo::env -body {
        ::test::wxo::up
        ::test::wxo::romeoOffers v2
        c omemo envelope_check $::test::wxo::ROMEO
        ::test::wxo::settle
        ::test::wxo::clearOnes
        list [c omemo IsEnabled $::test::wxo::ROMEO] \
            [c webxdc updates -jid $::test::wxo::ROMEO -app_id $::test::wxo::APP] \
            [::test::wxo::events <Update>] [::test::wxo::events <Realtime>] [llength [::test::wxo::rows]]
    } -result {1 {} {} {} 0}

test webxdc-omemo-a-clear-update-from-a-contact-with-no-omemo-is-filed \
    {a contact with no OMEMO at all, where the default turned OMEMO on, gets ours in the clear (DefaultPlaintext), and his clear update and realtime data are filed and told as in a clear chat} \
    {*}$::test::wxo::env -body {
        ::test::wxo::up
        c omemo envelope_check $::test::wxo::ROMEO
        ::test::wxo::settle
        ::test::wxo::clearOnes
        list [c omemo DefaultPlaintext $::test::wxo::ROMEO] \
            [lmap u [c webxdc updates -jid $::test::wxo::ROMEO -app_id $::test::wxo::APP] {
                list [dict get $u sender] [dict get $u payload]
            }] [llength [::test::wxo::events <Realtime>]]
    } -result {1 {{romeo@montague.lit {{"move":"clear"}}} {juliet@capulet.lit {{"mine":1}}}} 1}

test webxdc-omemo-a-clear-update-is-filed-once-omemo-is-off \
    {with the chat's OMEMO switched off, the same clear update and data are filed and told} \
    {*}$::test::wxo::env -body {
        ::test::wxo::up
        ::test::wxo::romeoOffers v2
        c omemo set_enabled -jid $::test::wxo::ROMEO -value 0
        ::test::wxo::clearOnes
        list [llength [c webxdc updates -jid $::test::wxo::ROMEO -app_id $::test::wxo::APP]] \
            [llength [::test::wxo::events <Realtime>]]
    } -result {2 1}

cleanupTests
