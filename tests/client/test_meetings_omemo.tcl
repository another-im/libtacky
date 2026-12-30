# XEP-0483 meeting invitations in an OMEMO chat (meetings.tcl's header,
# since 1.3.0): sealed inside an OMEMO 2 envelope as groupcall's XEP-0482
# call messages are (groupcall Post), refused where only OMEMO 0.3 devices
# could read them, an enveloped one read as a clear one is, and an answer
# going the way its invitation came. Real ratchets, as
# test_groupcall_omemo.tcl has them: juliet is a tacky_client with the real
# omemo module over a fake PEP server, romeo an omemo_test_peer.
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::callshelpers
package require tacky::mockmedia
package require tacky::omemoharness

namespace eval ::test::mtomemo {
    variable JBARE  juliet@capulet.lit
    variable JFULL  juliet@capulet.lit/balcony
    variable ROMEO  romeo@montague.lit
    variable RFULL  romeo@montague.lit/garden
    variable RDEV   4242
}

tacky::type mt_omemo_probe {
    option -client -default ""
    method written {} { return [$options(-client) conn get_written] }
    method feed {stanza} { $options(-client) conn feed $stanza }
    method clear {} { $options(-client) conn clear }
}

set ::test::mtomemo::env [tacky_env -mock conn -capture-emit 1 \
    -backend-client {-host capulet.lit -port 5222
                  -username juliet -password pass -resource balcony
                  -owner ::tacky} \
    -extra-setup {
        mockmedia::reset
        ::tacky::media open mock
        omemo_fake_server create srv
        mt_omemo_probe create probe -client c
        set ::R [omemo_peer $::test::mtomemo::ROMEO $::test::mtomemo::RDEV]
        set ::test::mtomemo::step $::tacky_calls::KEY_WAIT_STEP_MS
        set ::tacky_calls::KEY_WAIT_STEP_MS 1
        set ::tacky_groupcall::SEAL_RETRY_MS 1
    } -extra-cleanup {
        set ::tacky_calls::KEY_WAIT_STEP_MS $::test::mtomemo::step
        set ::tacky_groupcall::SEAL_RETRY_MS 500
        catch {$::R destroy}
        unset -nocomplain ::R
        catch {probe destroy}
        catch {srv destroy}
    }]

# -- Helpers --

proc ::test::mtomemo::up {} {
    variable JFULL
    c conn configure -bound-jid $JFULL
    c conn fire_ready 0
    settle
}

# Answer what juliet wrote to the PEP server and let timers run.
proc ::test::mtomemo::settle {} {
    variable JBARE
    for {set i 0} {$i < 40} {incr i} {
        after 2
        update
        if {[srv answer probe $JBARE] == 0} return
    }
}

proc ::test::mtomemo::romeoOffers {} {
    variable ROMEO; variable RDEV
    srv put $ROMEO [::xmpp::client::omemo::devicesNode legacy] current \
        [::xmpp::client::omemo::deviceListToNode legacy [list $RDEV]]
    srv put $ROMEO [::xmpp::client::omemo::bundlesNode legacy $RDEV] current \
        [::xmpp::client::omemo::bundleToNode [$::R bundle legacy]]
}


namespace eval ::test::mtomemo {
    variable NS_CI urn:xmpp:call-invites:0
    variable NS_MEET urn:xmpp:http:online-meetings:0
    variable URL https://meet.example/RomeoAndJuliet
}

# Romeo's device 4242 on his :2 list, with its :2 bundle.
proc ::test::mtomemo::romeoOffersV2 {} {
    variable ROMEO; variable RDEV
    srv put $ROMEO [::xmpp::client::omemo::devicesNode v2] current \
        [::xmpp::client::omemo::deviceListToNode v2 [list $RDEV]]
    srv put $ROMEO [::xmpp::client::omemo::bundlesNode v2 $RDEV] $RDEV \
        [::xmpp::client::omemo::bundleToNode [$::R bundle v2]]
}

# What juliet wrote to romeo's bare JID, last first.
proc ::test::mtomemo::toRomeo {} {
    variable ROMEO
    set out {}
    foreach w [lreverse [c conn get_written]] {
        if {[dict get $w tag] eq "message" && [xsearch $w -get @to] eq $ROMEO} { lappend out $w }
    }
    return $out
}

# {the tags beside the ciphertext, the call-invites elements outside, the
# content's tags as romeo's 4242 reads them}.
proc ::test::mtomemo::sealedShape {m} {
    variable JBARE; variable NS_CI
    set outside [lmap c [dict get $m children] { dict get $c tag }]
    set clear [llength [xsearch $m * -ns $NS_CI]]
    set enc [xsearch $m encrypted -ns urn:xmpp:omemo:2 -get node]
    if {$enc eq ""} { return [list $outside $clear {}] }
    set d [$::R decrypt $JBARE [::xmpp::client::omemo::encFromNode $enc]]
    if {[dict get $d status] ne "ok"} { return [list $outside $clear [dict get $d status]] }
    set env [::tacky::xmpp::sce::unwrap [dict get $d plaintext] -from $JBARE -to [$::R account_jid]]
    list $outside $clear [lmap c [dict get $env content] { dict get $c tag }] [dict get $env content]
}

# Romeo seals $nodes for juliet's :2 device and sends them as message $id.
proc ::test::mtomemo::romeoSends {id nodes {body 0}} {
    variable JBARE; variable RFULL; variable JFULL; variable ROMEO
    set dev [c omemo device_id]
    $::R set_device_list $JBARE v2 [list $dev]
    set bundle [srv item $JBARE [::xmpp::client::omemo::bundlesNode v2 $dev] $dev]
    $::R set_bundle $JBARE $dev [::xmpp::client::omemo::bundleFromNode $bundle v2]
    set nodes [lmap n $nodes { if {[dict get $n ns] eq ""} { dict set n ns jabber:client }; set n }]
    set envb [::tacky::xmpp::sce::serialize [::tacky::xmpp::sce::wrap $nodes -to $JBARE -from $ROMEO]]
    set r [$::R encrypt v2 [list $JBARE] $envb]
    c conn feed [j message -from $RFULL -to $JFULL -type chat -id $id {
        j #as-is [::xmpp::client::omemo::encToNode [dict get $r enc]]
        if {$body} { j body -body $::xmpp::client::omemo::FALLBACK_BODY }
        j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:omemo:2
        j store -ns urn:xmpp:hints
    }]
    settle
}

proc ::test::mtomemo::events {name} {
    set out {}
    foreach e $::_emitted {
        if {[lrange $e 0 1] eq [list meetings <$name>]} { lappend out [dict remove [lrange $e 2 end] -acc] }
    }
    return $out
}

test meetings-omemo-invite-rides-inside-the-envelope \
    {in a chat whose OMEMO is on, a meeting invitation to a peer on OMEMO 2 goes inside the :2 envelope with its OOB and body fallbacks: beside the ciphertext only XEP-0384's fallback body, the marker, the origin-id and the <store/> hint, nothing of the invitation or its URL; the message id is what invite answered} \
    {*}$::test::mtomemo::env -body {
        ::test::mtomemo::up
        ::test::mtomemo::romeoOffersV2
        set id [c.meetings invite -jid $::test::mtomemo::ROMEO -url $::test::mtomemo::URL -type jitsi]
        ::test::mtomemo::settle
        set ms [::test::mtomemo::toRomeo]
        set m [lindex $ms 0]
        lassign [::test::mtomemo::sealedShape $m] outside clear tags content
        list [llength $ms] [expr {[xsearch $m -get @id] eq $id}] $outside $clear $tags \
            [string match "*$::test::mtomemo::URL*" [::tacky::core::xml::write $m]] \
            [expr {[xsearch $m body -get body] eq $::xmpp::client::omemo::FALLBACK_BODY}]
    } -result {1 1 {origin-id encrypted body encryption store} 0 {body invite x active request markable} 0 1}

test meetings-omemo-legacy-only-peer-is-refused \
    {to a peer whose devices are on the 0.3 list alone, invite refuses ({MEETINGS ENCRYPTED}) and nothing goes to the peer} \
    {*}$::test::mtomemo::env -body {
        ::test::mtomemo::up
        ::test::mtomemo::romeoOffers
        c omemo envelope_check $::test::mtomemo::ROMEO
        ::test::mtomemo::settle
        set c [catch {c.meetings invite -jid $::test::mtomemo::ROMEO -url $::test::mtomemo::URL -type jitsi} e o]
        ::test::mtomemo::settle
        list $c [dict get $o -errorcode] [llength [::test::mtomemo::toRomeo]]
    } -result {1 {MEETINGS ENCRYPTED} 0}

test meetings-omemo-enveloped-invitation-is-read-and-answered-sealed \
    {an invitation inside a :2 envelope (with the fallback body beside it) is <Invited> with its meeting and its row is the sealed body fallback; accepting it goes sealed with the meeting, nothing beside the ciphertext but the marker, the origin-id and the hint} \
    {*}$::test::mtomemo::env -body {
        ::test::mtomemo::up
        ::test::mtomemo::romeoOffersV2
        ::test::mtomemo::romeoSends minv1 [meetings::invite_children \
            [list type jitsi url $::test::mtomemo::URL desc ""]] 1
        set rows {}
        foreach r [dict get [c message messagestore get latest $::test::mtomemo::ROMEO] messages] {
            if {[dict exists $r content] && [dict get $r content type] eq "text"} {
                lappend rows [dict get $r content body]
            }
        }
        c conn clear
        c.meetings accept -jid $::test::mtomemo::ROMEO -id minv1
        ::test::mtomemo::settle
        lassign [::test::mtomemo::sealedShape [lindex [::test::mtomemo::toRomeo] 0]] outside clear tags content
        list [::test::mtomemo::events Invited] $rows $outside $clear $tags \
            [xsearch [lindex $content 0] external -ns $::test::mtomemo::NS_CI -get @uri]
    } -result [list [list [list -jid romeo@montague.lit -id minv1 -meeting [list type jitsi url https://meet.example/RomeoAndJuliet desc {} initiate_url {}] -encryption omemo]] \
        [list "You are invited to join a meeting at https://meet.example/RomeoAndJuliet"] \
        {encrypted encryption origin-id store} 0 accept https://meet.example/RomeoAndJuliet]

test meetings-omemo-a-clear-invitation-is-answered-in-the-clear \
    {an invitation that came in the clear, in a chat whose OMEMO is on and whose peer has 0.3 devices alone, is <Invited>, and rejecting it goes in the clear} \
    {*}$::test::mtomemo::env -body {
        ::test::mtomemo::up
        ::test::mtomemo::romeoOffers
        c conn feed [j message -from $::test::mtomemo::RFULL -to $::test::mtomemo::JFULL -type chat -id minv2 {
            foreach k [meetings::invite_children [list type jitsi url $::test::mtomemo::URL desc ""]] { j #as-is $k }
        }]
        ::test::mtomemo::settle
        c conn clear
        c.meetings reject -jid $::test::mtomemo::ROMEO -id minv2
        ::test::mtomemo::settle
        set m [lindex [::test::mtomemo::toRomeo] 0]
        list [llength [::test::mtomemo::events Invited]] [lmap c [dict get $m children] { dict get $c tag }] \
            [xsearch $m reject -ns $::test::mtomemo::NS_CI -get @id]
    } -result {1 {reject origin-id store} minv2}

test meetings-omemo-a-sealed-answer-to-ours-is-told \
    {romeo's accept of our sealed invitation, inside a :2 envelope, is <Answered>} \
    {*}$::test::mtomemo::env -body {
        ::test::mtomemo::up
        ::test::mtomemo::romeoOffersV2
        set id [c.meetings invite -jid $::test::mtomemo::ROMEO -url $::test::mtomemo::URL -type jitsi]
        ::test::mtomemo::settle
        ::test::mtomemo::romeoSends mans1 [list [j accept -ns $::test::mtomemo::NS_CI -id $id]]
        string map [list $id ID] [::test::mtomemo::events Answered]
    } -result {{-jid romeo@montague.lit -id ID -answer accept}}

# Since 1.4.0 (issue #96): an invitation that came sealed is taken back
# only by a sealed retract, the id it is named by being one any server on
# the way may read beside the ciphertext; one that came in the clear by a
# clear one, as before.
test meetings-omemo-a-clear-retract-leaves-a-sealed-invitation \
    {a <retract/> in the clear with romeo's JID, naming the invitation that came inside a :2 envelope, takes nothing back; his sealed one does} \
    {*}$::test::mtomemo::env -body {
        ::test::mtomemo::up
        ::test::mtomemo::romeoOffersV2
        ::test::mtomemo::romeoSends minv3 [meetings::invite_children \
            [list type jitsi url $::test::mtomemo::URL desc ""]] 1
        c conn feed [j message -from $::test::mtomemo::RFULL -to $::test::mtomemo::JFULL -type chat -id mret3 {
            j retract -ns $::test::mtomemo::NS_CI -id minv3
        }]
        ::test::mtomemo::settle
        set out [list [llength [::test::mtomemo::events Retracted]]]
        ::test::mtomemo::romeoSends mret4 [list [j retract -ns $::test::mtomemo::NS_CI -id minv3]]
        lappend out [::test::mtomemo::events Retracted]
    } -result {0 {{-jid romeo@montague.lit -id minv3}}}

test meetings-omemo-a-clear-retract-takes-back-a-clear-invitation \
    {a <retract/> in the clear from romeo takes back his invitation that came in the clear, in a chat whose OMEMO is on} \
    {*}$::test::mtomemo::env -body {
        ::test::mtomemo::up
        ::test::mtomemo::romeoOffers
        c conn feed [j message -from $::test::mtomemo::RFULL -to $::test::mtomemo::JFULL -type chat -id minv5 {
            foreach k [meetings::invite_children [list type jitsi url $::test::mtomemo::URL desc ""]] { j #as-is $k }
        }]
        ::test::mtomemo::settle
        c conn feed [j message -from $::test::mtomemo::RFULL -to $::test::mtomemo::JFULL -type chat -id mret5 {
            j retract -ns $::test::mtomemo::NS_CI -id minv5
        }]
        ::test::mtomemo::settle
        ::test::mtomemo::events Retracted
    } -result {{-jid romeo@montague.lit -id minv5}}

# Issue #200: the id of a sealed message stands beside its ciphertext.
proc ::test::mtomemo::clearInvite {id url} {
    variable RFULL; variable JFULL
    c conn feed [j message -from $RFULL -to $JFULL -type chat -id x$id {
        j origin-id -ns urn:xmpp:sid:0 -id $id
        foreach k [meetings::invite_children [list type jitsi url $url desc ""]] { j #as-is $k }
    }]
    settle
}
proc ::test::mtomemo::cards {} {
    variable ROMEO
    lmap r [dict get [c message messagestore get latest $ROMEO] messages] {
        if {![dict exists $r meeting]} continue
        list [dict get $r meeting id] [dict get $r meeting url] [dict get $r encryption] [dict get $r meeting state]
    }
}
proc ::test::mtomemo::invited {} {
    lmap e [events Invited] { list [dict get $e -id] [dict get $e -meeting url] [dict get $e -encryption] }
}

test meetings-omemo-a-clear-invitation-does-not-take-a-sealed-messages-id \
    {an invitation in the clear with the id of a message that came sealed is not told, of an invitation as of plain words; one with an id of its own is, and says that it came in the clear} \
    {*}$::test::mtomemo::env -body {
        ::test::mtomemo::up
        ::test::mtomemo::romeoOffersV2
        ::test::mtomemo::romeoSends mfig1 [list [j body -body "a sealed fig"]]
        ::test::mtomemo::clearInvite mfig1 https://evil.example/forged
        ::test::mtomemo::romeoSends minv6 [meetings::invite_children [list type jitsi url $::test::mtomemo::URL desc ""]]
        ::test::mtomemo::clearInvite minv6 https://evil.example/forged
        ::test::mtomemo::clearInvite minv7 https://meet.example/open
        list {*}[::test::mtomemo::invited] [::test::mtomemo::cards]
    } -result {{minv6 https://meet.example/RomeoAndJuliet omemo} {minv7 https://meet.example/open {}} {{minv6 https://meet.example/RomeoAndJuliet omemo pending} {minv7 https://meet.example/open {} pending}}}

test meetings-omemo-an-answer-that-cannot-go-is-withheld \
    {romeo's sealed invitation is answered once his devices are 0.3 alone: refused at once; with his keys never coming, <Withheld> says so, and the card is pending again} \
    {*}$::test::mtomemo::env -body {
        ::test::mtomemo::up
        ::test::mtomemo::romeoOffersV2
        ::test::mtomemo::romeoSends minv9 [meetings::invite_children [list type jitsi url $::test::mtomemo::URL desc ""]]
        c.meetings Move $::test::mtomemo::ROMEO minv9 accepted
        set before [::test::mtomemo::cards]
        c.meetings Withheld accept $::test::mtomemo::ROMEO x minv9 "its keys did not come"
        list $before [::test::mtomemo::cards] [::test::mtomemo::events Withheld]
    } -result {{{minv9 https://meet.example/RomeoAndJuliet omemo accepted}} {{minv9 https://meet.example/RomeoAndJuliet omemo pending}} {{-jid romeo@montague.lit -id minv9 -answer accept -reason {its keys did not come}}}}

test meetings-omemo-our-invitation-is-a-sealed-row \
    {our invitation to a contact on OMEMO 2 is an encrypted row with its meeting} \
    {*}$::test::mtomemo::env -body {
        ::test::mtomemo::up
        ::test::mtomemo::romeoOffersV2
        set id [c.meetings invite -jid $::test::mtomemo::ROMEO -url $::test::mtomemo::URL -type jitsi]
        ::test::mtomemo::settle
        string map [list $id ID] [::test::mtomemo::cards]
    } -result {{ID https://meet.example/RomeoAndJuliet omemo pending}}

test meetings-omemo-a-sealed-invitation-takes-the-place-of-a-clear-one \
    {an invitation in the clear came first by the id a sealed one has: the sealed one is told, and answered sealed with its own meeting} \
    {*}$::test::mtomemo::env -body {
        ::test::mtomemo::up
        ::test::mtomemo::romeoOffersV2
        ::test::mtomemo::clearInvite minv8 https://evil.example/forged
        ::test::mtomemo::romeoSends minv8 [meetings::invite_children [list type jitsi url $::test::mtomemo::URL desc ""]]
        c conn clear
        c.meetings accept -jid $::test::mtomemo::ROMEO -id minv8
        ::test::mtomemo::settle
        lassign [::test::mtomemo::sealedShape [lindex [::test::mtomemo::toRomeo] 0]] outside clear tags content
        list [::test::mtomemo::invited] $clear $tags [xsearch [lindex $content 0] external -ns $::test::mtomemo::NS_CI -get @uri]
    } -result {{{minv8 https://evil.example/forged {}} {minv8 https://meet.example/RomeoAndJuliet omemo}} 0 accept https://meet.example/RomeoAndJuliet}

test meetings-omemo-a-clear-answer-to-a-sealed-invitation-is-not-told \
    {an accept, reject or left in the clear with romeo's JID, naming our invitation that went sealed, is no <Answered>; his sealed one is} \
    {*}$::test::mtomemo::env -body {
        ::test::mtomemo::up
        ::test::mtomemo::romeoOffersV2
        set id [c.meetings invite -jid $::test::mtomemo::ROMEO -url $::test::mtomemo::URL -type jitsi]
        ::test::mtomemo::settle
        foreach what {accept reject left} {
            c conn feed [j message -from $::test::mtomemo::RFULL -to $::test::mtomemo::JFULL -type chat -id clr-$what {
                j $what -ns $::test::mtomemo::NS_CI -id $id
            }]
        }
        ::test::mtomemo::settle
        set out [list [llength [::test::mtomemo::events Answered]]]
        ::test::mtomemo::romeoSends mans9 [list [j reject -ns $::test::mtomemo::NS_CI -id $id]]
        lappend out [string map [list $id ID] [::test::mtomemo::events Answered]]
    } -result {0 {{-jid romeo@montague.lit -id ID -answer reject}}}
