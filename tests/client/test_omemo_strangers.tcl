# The stranger rule at the OMEMO module's door, under a real
# tacky_client with a real backend behind it (the rule reads the installation's
# settings, so test_omemo.tcl's stand-in client has none). With
# messages_from_strangers at "0", an <encrypted/> from a bare JID we have no
# subscription with is not read: no session built, no trust row, no answer
# to its key exchange, no heal, and it is told as <Blocked> exactly as a
# plaintext stranger's is. A contact's is read and answered; a stranger
# admitted later is read from then on; our own devices' copies and a room's
# private messages are not a stranger's. test_omemo_client.tcl's stand-ins
# (romeo as an omemo_test_peer, omemo_fake_server) play the other
# side. Beside test_message_strangers.tcl, which holds the plaintext side.
# protocols: omemo

package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::omemoharness

namespace eval ::os {
    variable JBARE  juliet@capulet.lit
    variable JFULL  juliet@capulet.lit/balcony
    variable ROMEO  romeo@montague.lit
    variable RDEV   4242
    variable ROOM   lab@chat.capulet.lit
    variable seq    0
}

# The profile romeo writes in (omemo.tcl PROFILES); the rule is the same
# under either.
set ::os::P [lindex $::xmpp::client::omemo::PROFILES 0]

# `omemo_fake_server answer` asks a client for what it wrote and feeds it
# replies; the real client keeps both on its connection.
tacky::type omemo_strangers_probe {
    option -client -default ""
    method written {} { return [$options(-client) conn get_written] }
    method feed {stanza} { $options(-client) conn feed $stanza }
    method clear {} { $options(-client) conn clear }
}

set ::os::common [tacky_env -mock conn -account $::os::JBARE -capture-emit 1 \
    -extra-setup {
        omemo_fake_server create srv
        omemo_strangers_probe create probe -client $::_client
        set ::R [omemo_peer $::os::ROMEO $::os::RDEV]
        tacky setting set -key messages_from_strangers -value 0
    } -extra-cleanup {
        catch {$::R destroy}
        unset -nocomplain ::R
        catch {probe destroy}
        catch {srv destroy}
    }]

# Bind and ready, the way a connection does: tacky_omemo generates its
# identity and publishes on <Ready>.
proc ::os::up {} {
    variable JFULL
    $::_client conn configure -bound-jid $JFULL
    $::_client conn fire_ready 0
    settle
}

# Answer everything the client wrote, letting `after idle` and timers run in
# between, until a round answers nothing.
proc ::os::settle {} {
    variable JBARE
    for {set i 0} {$i < 12} {incr i} {
        update
        if {[srv answer probe $JBARE] == 0} {
            update
            if {[srv answer probe $JBARE] == 0} return
        }
    }
}

# Romeo publishes his device and bundle, and learns juliet's from what she
# published.
proc ::os::romeoOffers {} {
    variable ROMEO; variable RDEV; variable P
    srv put $ROMEO [::xmpp::client::omemo::devicesNode $P] current \
        [::xmpp::client::omemo::deviceListToNode $P [list $RDEV]]
    srv put $ROMEO [::xmpp::client::omemo::bundlesNode $P $RDEV] \
        [expr {$P eq "v2" ? $RDEV : "current"}] \
        [::xmpp::client::omemo::bundleToNode [$::R bundle $P]]
}

proc ::os::romeoLearnsJuliet {} {
    variable JBARE; variable ROMEO; variable RDEV; variable P
    set dev [$::_client omemo device_id]
    $::R set_device_list $JBARE $P [list $dev]
    $::R set_device_list $ROMEO $P [list $RDEV]
    set bundle [srv item $JBARE [::xmpp::client::omemo::bundlesNode $P $dev] \
                    [expr {$P eq "v2" ? $dev : "current"}]]
    if {$bundle eq ""} { error "juliet published no $P bundle" }
    $::R set_bundle $JBARE $dev [::xmpp::client::omemo::bundleFromNode $bundle $P]
}

# The <encrypted/> romeo's device writes for juliet, carrying $text.
proc ::os::romeoSeals {text {to ""}} {
    variable JBARE; variable ROMEO; variable P
    if {$to eq ""} { set to $JBARE }
    if {$P eq "v2"} {
        set pt [::tacky::core::xml::write [j envelope -ns urn:xmpp:sce:1 {
            j content { j body -ns jabber:client -body $text }
            j rpad -body abc
            j time -stamp [clock format [clock seconds] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
            j to -jid $to
            j from -jid $ROMEO
        }]]
    } else {
        set pt $text
    }
    set r [$::R encrypt $P [list $JBARE] [encoding convertto utf-8 $pt]]
    if {[dict get $r status] ne "ok"} { error "romeo cannot encrypt: $r" }
    return [::xmpp::client::omemo::encToNode [dict get $r enc]]
}

# A live 1:1 message from romeo, as his client sends it: the ciphertext, the
# EME hint and the fallback body every OMEMO message carries.
proc ::os::romeoSends {text} {
    variable JFULL; variable JBARE; variable ROMEO; variable P
    set enc [romeoSeals $text]
    return [j message -from $ROMEO/garden -to $JFULL -type chat -id m[incr ::os::seq] {
        j #as-is $enc
        j encryption -ns urn:xmpp:eme:0 -namespace [::xmpp::client::omemo::ns $P] -name OMEMO
        j body -body $::xmpp::client::omemo::FALLBACK_BODY
        j stanza-id -ns urn:xmpp:sid:0 -id sid-$::os::seq -by $JBARE
    }]
}

# Romeo's private message to juliet as the room's occupant `romeo`: what
# test_omemo_muc.tcl's ::t::pm writes.
proc ::os::romeoPm {text} {
    variable ROOM; variable JFULL; variable P
    set enc [romeoSeals $text]
    return [j message -from $ROOM/romeo -to $JFULL -type chat -id pm[incr ::os::seq] {
        j body -body $::xmpp::client::omemo::FALLBACK_BODY
        j #as-is $enc
        j store -ns urn:xmpp:hints
        j x -ns http://jabber.org/protocol/muc#user
    }]
}

# Join the room, romeo in it as a named occupant: the room's disco#info,
# his presence (with his real JID, as a non-anonymous room gives it), ours.
proc ::os::join {} {
    variable ROOM; variable ROMEO; variable JFULL
    $::_client muc join -jid $ROOM -nick juliet
    foreach st [$::_client conn get_written] {
        if {[dict get $st tag] eq "iq" && [xsearch $st -get @to] eq $ROOM
                && [xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""} {
            $::_client conn feed [j iq -type result -from $ROOM -id [xsearch $st -get @id] {
                j query -ns http://jabber.org/protocol/disco#info {
                    j identity -category conference -type text -name Lab
                    j feature -var http://jabber.org/protocol/muc
                    j feature -var muc_nonanonymous
                }
            }]
        }
    }
    $::_client conn feed [j presence -from $ROOM/romeo {
        j x -ns http://jabber.org/protocol/muc#user {
            j item -role participant -affiliation member -jid $ROMEO/garden
        }
    }]
    $::_client conn feed [j presence -from $ROOM/juliet {
        j x -ns http://jabber.org/protocol/muc#user {
            j item -role moderator -affiliation owner -jid $JFULL
            j status -code 110
        }
    }]
    settle
}

proc ::os::contact {} {
    $::_client roster StoreItem [j item -jid $::os::ROMEO -subscription both]
}

proc ::os::rows {chat} {
    lmap r [$::_client message messagestore rows $chat] { dict get $r body }
}

# The <Blocked> events, as {-from J -reason R}.
proc ::os::blocked {} {
    lmap e $::_emitted {
        if {[lindex $e 0] ne "message" || [lindex $e 1] ne "<Blocked>"} continue
        dict remove [lrange $e 2 end] -acc
    }
}

proc ::os::count {module name} {
    llength [lmap e $::_emitted {
        if {[lindex $e 0] ne $module || [lindex $e 1] ne $name} continue
        set e
    }]
}

# What went to $jid since the connection was cleared, as {tag sealed} each:
# an empty OMEMO message (the key exchange's answer, a heal's key transport)
# is {message 1}, a bundle or device list fetch {iq 0}.
proc ::os::sentTo {jid} {
    lmap s [$::_client conn get_written] {
        set to [xsearch $s -get @to]
        if {$to eq "" || [jid bare $to] ne $jid} continue
        list [dict get $s tag] [expr {[llength [xsearch $s encrypted]] > 0}]
    }
}

proc ::os::devices {jid} {
    lmap row [$::_client omemo trust_list -jid $jid] { dict get $row device }
}

test omemo-strangers-a-prekey-message-from-a-stranger-is-not-read \
    {with the rule closed an <encrypted/> from a JID we have no subscription with is neither decrypted nor answered: nothing to them on the wire (no empty message, no bundle fetch), no trust row, no <DecryptFailed>, nothing stored, and the one <Blocked> a plaintext of theirs gets} \
    {*}$::os::common -body {
        ::os::up
        ::os::romeoOffers
        ::os::romeoLearnsJuliet
        $::_client conn feed [j message -type chat -from $::os::ROMEO/garden -to $::os::JFULL {
            j body -body "hi"
        }]
        set plain [::os::blocked]
        set ::_emitted {}
        $::_client conn clear
        $::_client conn feed [::os::romeoSends "psst"]
        ::os::settle
        list [::os::blocked] [expr {[::os::blocked] eq $plain}] \
            [::os::sentTo $::os::ROMEO] [::os::devices $::os::ROMEO] \
            [::os::count omemo <DecryptFailed>] [::os::count omemo <TrustList>] \
            [::os::count message <New>] [::os::rows $::os::ROMEO]
    } -result {{{-from romeo@montague.lit -reason stranger}} 1 {} {} 0 0 0 {}}

test omemo-strangers-an-undecryptable-message-from-a-stranger-is-not-healed \
    {a message from a stranger keyed for some other device of ours is dropped the same way: no bundle fetch, no key transport, no placeholder, one <Blocked>} \
    {*}$::os::common -body {
        ::os::up
        ::os::romeoOffers
        ::os::romeoLearnsJuliet
        # Keyed for a device of juliet's that is not this one.
        $::R set_device_list $::os::JBARE $::os::P [list 31337]
        $::R set_bundle $::os::JBARE 31337 [$::R bundle $::os::P]
        $::_client conn clear
        $::_client conn feed [::os::romeoSends "psst"]
        ::os::settle
        list [::os::blocked] [::os::sentTo $::os::ROMEO] [::os::devices $::os::ROMEO] \
            [::os::count omemo <DecryptFailed>] [::os::rows $::os::ROMEO]
    } -result {{{-from romeo@montague.lit -reason stranger}} {} {} 0 {}}

test omemo-strangers-a-contacts-prekey-message-is-read-and-answered \
    {with the rule closed the same message from a roster contact is decrypted and stored, its key exchange answered with an empty OMEMO message to the contact, the contact's device list asked for (the key exchange came before it), and a trust row kept for the device} \
    {*}$::os::common -body {
        ::os::up
        ::os::romeoOffers
        ::os::romeoLearnsJuliet
        ::os::contact
        $::_client conn clear
        set ::_emitted {}
        $::_client conn feed [::os::romeoSends "psst"]
        ::os::settle
        list [::os::rows $::os::ROMEO] [::os::blocked] [::os::sentTo $::os::ROMEO] \
            [::os::devices $::os::ROMEO] [::os::count omemo <DecryptFailed>]
    } -result {psst {} {{iq 0} {message 1}} 4242 0}

# A transport's users (message.tcl StrangerBlocked, allow_transports):
# romeo is no roster item, but his domain is a gateway we are subscribed to.
test omemo-strangers-a-subscribed-transports-user-is-read \
    {with the rule closed a sealed message from a user of a gateway in the roster at both is read and answered as a contact's} \
    {*}$::os::common -body {
        ::os::up
        ::os::romeoOffers
        ::os::romeoLearnsJuliet
        $::_client roster StoreItem [j item -jid montague.lit -subscription both]
        $::_client conn clear
        set ::_emitted {}
        $::_client conn feed [::os::romeoSends "psst"]
        ::os::settle
        list [::os::rows $::os::ROMEO] [::os::blocked] [::os::sentTo $::os::ROMEO] \
            [::os::devices $::os::ROMEO] [::os::count omemo <DecryptFailed>]
    } -result {psst {} {{iq 0} {message 1}} 4242 0}

test omemo-strangers-a-transport-subscribed-only-from-vouches-for-nobody \
    {a gateway in the roster at from does not admit its users: the sealed message is not read and is told as <Blocked>} \
    {*}$::os::common -body {
        ::os::up
        ::os::romeoOffers
        ::os::romeoLearnsJuliet
        $::_client roster StoreItem [j item -jid montague.lit -subscription from]
        $::_client conn clear
        set ::_emitted {}
        $::_client conn feed [::os::romeoSends "psst"]
        ::os::settle
        list [::os::blocked] [::os::sentTo $::os::ROMEO] [::os::devices $::os::ROMEO] \
            [::os::rows $::os::ROMEO]
    } -result {{{-from romeo@montague.lit -reason stranger}} {} {} {}}

test omemo-strangers-a-stranger-admitted-later-is-read-from-then-on \
    {what a stranger sent before the subscription is gone, as a plaintext would be; the first message after it is read and answered, and the contact's device list asked for} \
    {*}$::os::common -body {
        ::os::up
        ::os::romeoOffers
        ::os::romeoLearnsJuliet
        $::_client conn feed [::os::romeoSends "before"]
        ::os::settle
        set before [list [::os::rows $::os::ROMEO] [::os::devices $::os::ROMEO]]
        ::os::contact
        $::_client conn clear
        $::_client conn feed [::os::romeoSends "after"]
        ::os::settle
        list $before [::os::rows $::os::ROMEO] [::os::sentTo $::os::ROMEO] \
            [::os::devices $::os::ROMEO] [llength [::os::blocked]]
    } -result {{{} {}} after {{iq 0} {message 1}} 4242 1}

test omemo-strangers-our-other-devices-copy-to-a-stranger-is-read \
    {the sent carbon of a message our other device wrote to someone we have no subscription with is ours, not a stranger's: decrypted and stored as ours} \
    {*}$::os::common -body {
        ::os::up
        ::os::romeoOffers
        set me [$::_client omemo device_id]
        # The phone is on our list, as a device of ours is.
        srv put $::os::JBARE [::xmpp::client::omemo::devicesNode $::os::P] current \
            [::xmpp::client::omemo::deviceListToNode $::os::P [list $me 777]]
        $::_client omemo FetchDevicelist $::os::JBARE $::os::P [list apply {args {}}]
        ::os::settle
        set J2 [omemo_peer $::os::JBARE 777]
        $J2 set_device_list $::os::JBARE $::os::P [list 777 $me]
        $J2 set_device_list $::os::ROMEO $::os::P [list $::os::RDEV]
        set bundle [srv item $::os::JBARE [::xmpp::client::omemo::bundlesNode $::os::P $me] \
                        [expr {$::os::P eq "v2" ? $me : "current"}]]
        $J2 set_bundle $::os::JBARE $me [::xmpp::client::omemo::bundleFromNode $bundle $::os::P]
        $J2 set_bundle $::os::ROMEO $::os::RDEV [$::R bundle $::os::P]
        set text "sent from the phone"
        set pt $text
        if {$::os::P eq "v2"} {
            set pt [::tacky::core::xml::write [j envelope -ns urn:xmpp:sce:1 {
                j content { j body -ns jabber:client -body $text }
                j rpad -body xyz
                j time -stamp [clock format [clock seconds] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
                j to -jid $::os::ROMEO
                j from -jid $::os::JBARE
            }]]
        }
        set r [$J2 encrypt $::os::P [list $::os::ROMEO] [encoding convertto utf-8 $pt]]
        $J2 destroy
        set inner [j message -from $::os::JBARE/phone -to $::os::ROMEO -type chat -id phone1 {
            j #as-is [::xmpp::client::omemo::encToNode [dict get $r enc]]
            j body -body $::xmpp::client::omemo::FALLBACK_BODY
        }]
        set ::_emitted {}
        $::_client conn feed [j message -from $::os::JBARE -to $::os::JFULL -type chat {
            j sent -ns urn:xmpp:carbons:2 {
                j forwarded -ns urn:xmpp:forward:0 { j #as-is $inner }
            }
        }]
        ::os::settle
        set row [lindex [$::_client message messagestore rows $::os::ROMEO] end]
        list [dict get $r status] [::os::rows $::os::ROMEO] [dict get $row encryption] \
            [expr {[dict get $row own_id] ne "" || [jid bare [dict get $row from_jid]] eq $::os::JBARE}] \
            [::os::blocked]
    } -result {ok {{sent from the phone}} omemo 1 {}}

test omemo-strangers-a-rooms-private-message-is-the-rooms-to-judge \
    {with the rule closed an occupant's encrypted private message in a room we are in is read as the occupant's, though we have no subscription with them, and nothing is told as blocked} \
    {*}$::os::common -body {
        ::os::up
        ::os::romeoOffers
        ::os::romeoLearnsJuliet
        ::os::join
        $::_client conn clear
        set ::_emitted {}
        # The room names romeo as its sender, and his key is not taken on its
        # word (the audit of 2026-10-27, H1): his first key exchange waits
        # for his list and bundle, which it asks for, and is read then.
        $::_client conn feed [::os::romeoPm "psst"]
        ::os::settle
        $::_client conn feed [::os::romeoPm "psst again"]
        ::os::settle
        list [::os::rows $::os::ROOM/romeo] [::os::blocked] [::os::count omemo <DecryptFailed>] \
            [::os::devices $::os::ROMEO]
    } -result {{psst {psst again}} {} 0 4242}

# -- Device-list events (the audit of 2026-10-27, M1) ---------------------------

# romeo's PEP pushing his list under the profile, naming $devs.
proc ::os::listPush {devs} {
    variable ROMEO; variable JFULL; variable P
    j message -from $ROMEO -to $JFULL -type headline {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node [::xmpp::client::omemo::devicesNode $P] {
                j item -id current { j #as-is [::xmpp::client::omemo::deviceListToNode $P $devs] }
            }
        }
    }
}

test omemo-strangers-a-strangers-device-list-is-ignored \
    {a device-list +notify from a JID that is no contact, no room member and was never asked is ignored before anything is fetched: no bundle asked of it, no row, nothing told} \
    {*}$::os::common -body {
        ::os::up
        ::os::romeoOffers
        $::_client conn clear
        set ::_emitted {}
        $::_client conn feed [::os::listPush [list $::os::RDEV 4243]]
        ::os::settle
        list [::os::sentTo $::os::ROMEO] [::os::devices $::os::ROMEO] \
            [::os::count omemo <TrustList>] [::os::count omemo <ChatState>]
    } -result {{} {} 0 0}

test omemo-strangers-a-contacts-device-list-is-taken \
    {a roster contact's device-list +notify is taken: its bundles fetched and its devices listed} \
    {*}$::os::common -body {
        ::os::up
        ::os::romeoOffers
        ::os::contact
        $::_client conn clear
        $::_client conn feed [::os::listPush [list $::os::RDEV]]
        ::os::settle
        list [lsort -unique [lmap s [::os::sentTo $::os::ROMEO] { lindex $s 0 }]] [::os::devices $::os::ROMEO]
    } -result [list iq $::os::RDEV]

test omemo-strangers-a-device-list-names-at-most-MAX_LIST_DEVICES \
    {a contact's device list naming more ids than MAX_LIST_DEVICES is taken up to that many, the first ones} \
    {*}$::os::common -body {
        ::os::up
        ::os::romeoOffers
        ::os::contact
        set devs [list $::os::RDEV]
        for {set i 1} {$i < 200} {incr i} { lappend devs [expr {10000 + $i}] }
        $::_client conn feed [::os::listPush $devs]
        ::os::settle
        set got [$::_client omemo device_list -jid $::os::ROMEO]
        list [llength $got] [lindex $got 0] [lindex $got end]
    } -result [list $::xmpp::client::omemo::MAX_LIST_DEVICES $::os::RDEV \
        [expr {10000 + $::xmpp::client::omemo::MAX_LIST_DEVICES - 1}]]

test omemo-strangers-a-device-list-from-someone-we-wrote-to-is-taken \
    {a device-list notification from someone with no subscription whom this account wrote to (the stranger rule's written-to case) is taken, as their messages are} \
    {*}$::os::common -body {
        ::os::up
        set before [$::_client omemo DevicelistFrom $::os::ROMEO]
        $::_client conn feed [j message -from $::os::JBARE -to $::os::JFULL {
            j sent -ns urn:xmpp:carbons:2 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j message -from $::os::JBARE/phone -to $::os::ROMEO -type chat -id own1 {
                        j body -body hi
                        j origin-id -ns urn:xmpp:sid:0 -id own1
                    }
                }
            }
        }]
        list $before [$::_client message messagestore hasOwn $::os::ROMEO] \
            [$::_client omemo DevicelistFrom $::os::ROMEO]
    } -result {0 1 1}

test omemo-strangers-a-corrected-private-message-of-a-room-is-known-again-in-the-archive \
    {an occupant's correction of a private message, with no stanza-id of ours: applied, its archive copy is known by its ciphertext and not read again; other words under the same id are} \
    {*}$::os::common -body {
        ::os::up
        ::os::romeoOffers
        ::os::romeoLearnsJuliet
        ::os::join
        set first [::os::romeoPm "psst"]
        $::_client conn feed $first
        ::os::settle
        # The <replace/> beside a 0.3 ciphertext, as its clients send it.
        set was $::os::P
        set ::os::P legacy
        try {
            ::os::romeoOffers
            ::os::romeoLearnsJuliet
            $::_client omemo FetchDevicelist $::os::ROMEO legacy [list apply {args {}}]
            ::os::settle
            set first [::os::romeoPm "psst (0.3)"]
            $::_client conn feed $first
            ::os::settle
            set m [::os::romeoPm "psst, corrected"]
            dict lappend m children [j replace -ns urn:xmpp:message-correct:0 -id [xsearch $first -get @id]]
            $::_client conn feed $m
            ::os::settle
            set other [::os::romeoPm "another"]
            dict set other attrs id [xsearch $m -get @id]
        } finally { set ::os::P $was }
        dict set m archive_id a-1
        dict set other archive_id a-2
        list [lrange [::os::rows $::os::ROOM/romeo] end end] [$::_client omemo SignalSeen $m $::os::ROMEO] \
            [$::_client omemo SignalSeen $other $::os::ROMEO]
    } -result {{{psst, corrected}} 1 0}
