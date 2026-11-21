# Drafts sealed to the account's own devices (chatsync.tcl): each device's
# drafts key published signed by its OMEMO identity, a draft sealed only to
# the keys that verify under an identity OMEMO trusts for a device of ours
# and signed by the publishing device's identity, opened by every one of
# them and by nobody else, applied only when that signature verifies under
# a device of ours OMEMO trusts (so the server, which holds every drafts
# key, cannot plant one), a device without an OMEMO identity keeping its
# drafts to itself, and the plaintext items of older clients ignored.
# What this device publishes is the XEP-0477 item (https://ns.another.im/sealed/1,
# test_pte.tcl); the drafts played in from other devices here are mostly the
# https://ns.another.im/drafts/1 form v0.9.9-alpha3 and alpha4 published, which is
# still read for one release under the same rules.
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::draftsharness

set acc user@example.com
set NS_DRAFT https://ns.another.im/drafts/0
set NS_SEALED https://ns.another.im/drafts/1
set NS_KEYS https://ns.another.im/drafts-keys/0

proc ds_log {record} { lappend ::ds_log [dict get $record -text] }

set ds_env [tacky_env -mock conn -account $acc -extra-setup {
    set ::ds_log {}
    set ::ds_savedLogproc [jlog cget -logproc]
    set ::ds_savedLevel [jlog cget -defaultlevel]
    jlog configure -logproc ds_log -defaultlevel debug
    set ::draft_events {}
    tacky listen chats <Draft> {apply {{ev} {
        lappend ::draft_events [list [dict get $ev -jid] [dict get $ev -text]]
    }}}
} -extra-cleanup {
    jlog configure -logproc $::ds_savedLogproc -defaultlevel $::ds_savedLevel
    ::drafts_h::cleanup
}]

proc ds_texts {} {
    set out {}
    dict for {jid d} [tacky chats drafts -acc $::acc] { lappend out $jid [dict get $d text] }
    return $out
}

# Whether $text appears anywhere in what went over the wire.
proc ds_on_wire {text} {
    foreach st [$::_client conn get_written] {
        if {[string first $text [::tacky::core::xml::write $st]] >= 0} { return 1 }
    }
    return 0
}

test drafts-key-is-published-signed-by-the-omemo-identity \
    {coming up with an OMEMO identity publishes this device's drafts key, privately, signed by that identity} \
    {*}$ds_env -body {
        ::drafts_h::up $::_client $acc laptop
        set me [::drafts_h::self $::_client]
        set dev [dict get $me dev]
        set item [::drafts_srv item $acc $NS_KEYS $dev]
        set pub [binary decode base64 [xsearch $item pub -get body]]
        set sig [binary decode base64 [xsearch $item sig -get body]]
        set h [$::_client omemo handle]
        set pushPub [binary decode base64 [tacky push encryption_public_key_base64 -acc $acc]]
        list [expr {$pub eq [dict get $me pub]}] [expr {[xsearch $item -get @device] == $dev}] \
            [$h verify $acc $dev \
                [::xmpp::client::pte_seal::keyMessage $acc $dev $pub] $sig] \
            [expr {$pub ne $pushPub}]
    } -result {1 1 ok 1}

test drafts-key-of-a-renewed-identity-is-retracted \
    {after this device's OMEMO identity is renewed under a new device id, the drafts key it published under the old one is retracted and the new one published} \
    {*}$ds_env -body {
        ::drafts_h::up $::_client $acc laptop
        set old [$::_client omemo device_id]
        set had [expr {[::drafts_srv item $acc $NS_KEYS $old] ne ""}]
        unset -nocomplain ::ds_wiped
        $::_client omemo wipe_own_devices -profile legacy -include_self 1 \
            -command {set ::ds_wiped} -onerror {set ::ds_wiped}
        ::drafts_h::settle $acc
        set new [$::_client omemo device_id]
        list $had [expr {$new != $old}] [info exists ::ds_wiped] \
            [expr {[::drafts_srv item $acc $NS_KEYS $old] ne ""}] \
            [expr {[::drafts_srv item $acc $NS_KEYS $new] ne ""}]
    } -result {1 1 1 0 1}

test draft-is-sealed-and-opens-on-another-own-device \
    {a draft goes out sealed, never in clear, to this device and a trusted own device, and that device opens it} \
    {*}$ds_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        $::_client conn clear
        tacky chats draft -acc $acc -jid bob@example.com -text "secret plans"
        ::drafts_h::settle $acc
        set draft [::drafts_h::stored $acc bob@example.com]
        set me [::drafts_h::self $::_client]
        list [dict get [::drafts_h::inner $draft] ns] [ds_on_wire "secret plans"] \
            [expr {[::drafts_h::rids $draft] eq [lsort -integer [list [dict get $me dev] 777]]}] \
            [::drafts_h::open bob@example.com $draft $other] \
            [::drafts_h::open bob@example.com $draft $me]
    } -result {https://ns.another.im/sealed/1 0 1 {secret plans} {secret plans}}

test draft-is-signed-by-the-publishing-devices-identity \
    {the published item carries a signature by this device's OMEMO identity over the item as it went out} \
    {*}$ds_env -body {
        ::drafts_h::up $::_client $acc laptop
        tacky chats draft -acc $acc -jid bob@example.com -text "secret plans"
        ::drafts_h::settle $acc
        set draft [::drafts_h::stored $acc bob@example.com]
        set me [::drafts_h::self $::_client]
        set h [$::_client omemo handle]
        lassign [::xmpp::client::pte_seal::signature $acc [list $NS_DRAFT bob@example.com] [::drafts_h::stamp $draft] \
            [::drafts_h::inner $draft]] by msg sig
        # The last byte with its low bit flipped: one replaced by "x" was
        # left as it was when it already was one (1 in 256 runs).
        set tampered [string range $msg 0 end-1][format %c [expr {[scan [string index $msg end] %c] ^ 1}]]
        list [expr {$by == [dict get $me dev]}] [string length $sig] \
            [$h verify $acc $by $msg $sig] \
            [$h verify $acc $by $tampered $sig]
    } -result {1 64 ok bad}

test draft-sealed-and-signed-by-another-own-device-is-applied \
    {a newer draft another device of ours sealed to this one and signed is opened and applied} \
    {*}$ds_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        set ts [expr {([clock seconds] + 5) * 1000000 + 42}]
        set draft [::drafts_h::fromOther $::_client $other bob@example.com $ts "from the phone"]
        ::drafts_h::event $::_client $acc $NS_DRAFT bob@example.com $draft
        list [ds_texts] $::draft_events \
            [expr {[dict get [tacky chats drafts -acc $acc] bob@example.com ts] == $ts}]
    } -result {{bob@example.com {from the phone}} {{bob@example.com {from the phone}}} 1}

test draft-on-the-server-is-read-back-by-this-device \
    {connecting again reads this device's own sealed item back} \
    {*}$ds_env -body {
        ::drafts_h::up $::_client $acc laptop
        tacky chats draft -acc $acc -jid bob@example.com -text "mine"
        ::drafts_h::settle $acc
        # Gone here (another device's retraction would do the same), still
        # on the server: the next connect brings it back.
        set stored [::drafts_h::stored $acc bob@example.com]
        $::_client chatsync ClearDraft bob@example.com 0
        $::_client chatsync OnDraftResult [j iq -type result {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node $::NS_DRAFT { j item -id bob@example.com { j #as-is $stored } }
            }
        }]
        list [dict get [::drafts_h::inner $stored] ns] [ds_texts]
    } -result {https://ns.another.im/sealed/1 {bob@example.com mine}}

test draft-is-not-sealed-to-a-key-with-a-bad-signature \
    {a key whose signature does not verify under its device's identity is left out} \
    {*}$ds_env -body {
        set other [::drafts_h::other $acc 777]
        # Signed over another key than the one published: the server's own,
        # say, slipped in under the device's signature.
        lassign [tacky::crypto::generate_keypair] -> planted
        set good [::drafts_h::keyItem $acc $other]
        ::drafts_srv put $acc $NS_KEYS 777 [j key -ns $NS_KEYS -device 777 {
            j pub -body [binary encode base64 $planted]
            j #as-is [lindex [xsearch $good sig] 0]
        }]
        ::drafts_h::up $::_client $acc laptop
        tacky chats draft -acc $acc -jid bob@example.com -text "hello"
        ::drafts_h::settle $acc
        set rids [::drafts_h::rids [::drafts_h::stored $acc bob@example.com]]
        list [llength $rids] [expr {777 in $rids}]
    } -result {1 0}

test draft-is-not-sealed-to-a-key-signed-by-another-identity \
    {a key signed by an identity that is not the one OMEMO holds for that device of ours is left out} \
    {*}$ds_env -body {
        set other [::drafts_h::other $acc 777]
        set mallory [omemo_peer $acc 888]
        ::drafts_h::publishKey $acc $other $mallory
        ::drafts_h::up $::_client $acc laptop
        tacky chats draft -acc $acc -jid bob@example.com -text "hello"
        ::drafts_h::settle $acc
        $mallory destroy
        expr {777 in [::drafts_h::rids [::drafts_h::stored $acc bob@example.com]]}
    } -result 0

test draft-is-not-sealed-to-an-untrusted-own-device \
    {an own device the user marked untrusted gets no key, though its signature verifies} \
    {*}$ds_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        $::_client omemo trust -jid $acc -device 777 -state untrusted
        tacky chats draft -acc $acc -jid bob@example.com -text "hello"
        ::drafts_h::settle $acc
        expr {777 in [::drafts_h::rids [::drafts_h::stored $acc bob@example.com]]}
    } -result 0

test draft-is-not-sealed-to-an-undecided-device-once-another-is-verified \
    {blind trust as OMEMO applies it: an undecided own device gets no key once one of ours is verified} \
    {*}$ds_env -body {
        set a [::drafts_h::other $acc 777]
        set b [::drafts_h::other $acc 778]
        ::drafts_h::publishKey $acc $a
        ::drafts_h::publishKey $acc $b
        ::drafts_h::up $::_client $acc laptop
        $::_client omemo trust -jid $acc -device 778 -state trusted
        tacky chats draft -acc $acc -jid bob@example.com -text "hello"
        ::drafts_h::settle $acc
        set rids [::drafts_h::rids [::drafts_h::stored $acc bob@example.com]]
        list [expr {777 in $rids}] [expr {778 in $rids}]
    } -result {0 1}

test drafts-keys-from-another-account-are-ignored \
    {a drafts-keys item from a contact's PEP is never sealed to} \
    {*}$ds_env -body {
        ::drafts_h::up $::_client $acc laptop
        set other [::drafts_h::other $acc 777]
        set item [::drafts_h::keyItem $acc $other]
        ::drafts_h::event $::_client mallory@example.com $NS_KEYS 777 $item
        tacky chats draft -acc $acc -jid bob@example.com -text "hello"
        ::drafts_h::settle $acc
        expr {777 in [::drafts_h::rids [::drafts_h::stored $acc bob@example.com]]}
    } -result 0

test drafts-key-published-later-is-sealed-to \
    {an own device's key that arrives as an event is sealed to from the next draft on} \
    {*}$ds_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::event $::_client $acc $NS_KEYS 777 [::drafts_h::keyItem $acc $other]
        tacky chats draft -acc $acc -jid bob@example.com -text "hello"
        ::drafts_h::settle $acc
        expr {777 in [::drafts_h::rids [::drafts_h::stored $acc bob@example.com]]}
    } -result 1

test draft-without-an-omemo-identity-stays-on-this-device \
    {with no OMEMO identity a draft is kept and shown here, nothing is published, and that is said once} \
    {*}$ds_env -body {
        $::_client conn configure -bound-jid $acc/laptop
        $::_client conn clear
        tacky chats draft -acc $acc -jid bob@example.com -text "secret plans"
        tacky chats draft -acc $acc -jid carol@example.com -text "more"
        set published 0
        foreach st [$::_client conn get_written] {
            if {[xsearch $st pubsub publish -get @node] in [list $NS_DRAFT $NS_KEYS]} { incr published }
        }
        list $published [ds_texts] \
            [llength [lsearch -all -glob $::ds_log "pte_seal: drafts stay on this device*"]] \
            [llength [lsearch -all -glob $::ds_log "*secret plans*"]]
    } -result {0 {bob@example.com {secret plans} carol@example.com more} 1 0}

test draft-sealed-but-not-signed-is-refused \
    {a draft sealed to this device that carries no signature, as the server could plant one, is refused with no event and one fixed reason logged} \
    {*}$ds_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        set ts [expr {([clock seconds] + 5) * 1000000}]
        set draft [::drafts_h::unsigned [::drafts_h::fromOther $::_client $other boss@corp.example $ts "I resign."]]
        ::drafts_h::event $::_client $acc $NS_DRAFT boss@corp.example $draft
        list [ds_texts] $::draft_events [llength [xsearch $draft sig]] \
            [lsearch -all -inline -glob $::ds_log "chatsync: draft for boss@corp.example refused: *"] \
            [llength [lsearch -all -glob $::ds_log "*I resign*"]]
    } -result {{} {} 0 {{chatsync: draft for boss@corp.example refused: not signed}} 0}

test tags-list-planted-as-a-draft-is-refused \
    {a signed tags list (sealed with https://ns.another.im/tags/0 in the chat's place) that the server copies into the drafts node under that item id is refused and logged, not stored as a draft} \
    {*}$ds_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        set ts [expr {([clock seconds] + 5) * 1000000}]
        set tags [::drafts_h::fromOther $::_client $other https://ns.another.im/tags/0 $ts \
            "<tags xmlns='https://ns.another.im/tags/0'/>"]
        ::drafts_h::event $::_client $acc $NS_DRAFT https://ns.another.im/tags/0 $tags
        list [ds_texts] $::draft_events \
            [lsearch -all -inline -glob $::ds_log "chatsync: *namespace*"]
    } -result {{} {} {{chatsync: a draft item under a namespace id was refused: not a chat}}}

test draft-signed-by-an-identity-we-do-not-hold-is-refused \
    {a sealed draft signed by an identity that is not the one OMEMO holds for that device of ours, or for no device of ours, is refused} \
    {*}$ds_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        set me [::drafts_h::self $::_client]
        set to [list [list [dict get $me dev] [dict get $me pub]]]
        set ts [expr {([clock seconds] + 5) * 1000000}]
        # Claims to be device 777, whose identity we hold: another key.
        set impostor [omemo_peer $acc 777]
        ::drafts_h::event $::_client $acc $NS_DRAFT bob@example.com \
            [::xmpp::client::pte_seal::seal bob@example.com $ts "planted" $to $impostor]
        # A device id we hold no identity for at all.
        set stranger [omemo_peer $acc 888]
        ::drafts_h::event $::_client $acc $NS_DRAFT carol@example.com \
            [::xmpp::client::pte_seal::seal carol@example.com $ts "planted" $to $stranger]
        $impostor destroy
        $stranger destroy
        list [ds_texts] $::draft_events \
            [lsearch -all -inline -glob $::ds_log "chatsync: draft for *example.com refused: *"]
    } -result {{} {} {{chatsync: draft for bob@example.com refused: the signature does not verify under a device of ours} {chatsync: draft for carol@example.com refused: the signature does not verify under a device of ours}}}

test draft-signed-by-an-untrusted-own-device-is-refused \
    {a sealed draft signed by an own device the user marked untrusted is refused, though its signature verifies} \
    {*}$ds_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        $::_client omemo trust -jid $acc -device 777 -state untrusted
        set ts [expr {([clock seconds] + 5) * 1000000}]
        ::drafts_h::event $::_client $acc $NS_DRAFT bob@example.com \
            [::drafts_h::fromOther $::_client $other bob@example.com $ts "from a lost phone"]
        list [ds_texts] $::draft_events \
            [lsearch -all -inline -glob $::ds_log "chatsync: draft for bob@example.com refused: *"]
    } -result {{} {} {{chatsync: draft for bob@example.com refused: signed by a device of ours that is not trusted}}}

test draft-with-a-recipient-added-after-signing-is-refused \
    {a sealed draft whose key list was added to after it was signed is refused: the signature covers the recipients} \
    {*}$ds_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        set ts [expr {([clock seconds] + 5) * 1000000}]
        set draft [::drafts_h::fromOther $::_client $other bob@example.com $ts "from the phone"]
        set extra [lindex [xsearch $draft key] 0]
        dict set extra attrs rid 999
        dict lappend draft children $extra
        ::drafts_h::event $::_client $acc $NS_DRAFT bob@example.com $draft
        list [ds_texts] $::draft_events \
            [lsearch -all -inline -glob $::ds_log "chatsync: draft for bob@example.com refused: *"]
    } -result {{} {} {{chatsync: draft for bob@example.com refused: the signature does not verify under a device of ours}}}

test draft-sealed-with-a-tampered-ciphertext-is-refused \
    {a sealed draft whose ciphertext was altered is not applied} \
    {*}$ds_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        set ts [expr {([clock seconds] + 5) * 1000000}]
        set draft [::drafts_h::fromOther $::_client $other bob@example.com $ts "real"]
        set payload [lindex [xsearch $draft payload] 0]
        binary scan [binary decode base64 [xsearch $payload -get body]] c* vals
        lset vals 0 [expr {([lindex $vals 0] ^ 1) & 0xff}]
        set bad [binary encode base64 [binary format c* $vals]]
        set tampered [j draft -ns $NS_SEALED -ts [xsearch $draft -get @ts] -usec [xsearch $draft -get @usec] {
            j payload -iv [xsearch $payload -get @iv] -body $bad
            xsearch $draft key -script k { j #as-is $k }
            xsearch $draft sig -script k { j #as-is $k }
        }]
        ::drafts_h::event $::_client $acc $NS_DRAFT bob@example.com $tampered
        list [ds_texts] $::draft_events
    } -result {{} {}}

test draft-sealed-with-a-moved-stamp-or-chat-is-refused \
    {a sealed draft replayed under a newer stamp or another chat does not open} \
    {*}$ds_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        set ts [expr {([clock seconds] + 5) * 1000000}]
        set draft [::drafts_h::fromOther $::_client $other bob@example.com $ts "for bob"]
        ::drafts_h::event $::_client $acc $NS_DRAFT carol@example.com $draft
        set later [j draft -ns $NS_SEALED -ts [xsearch $draft -get @ts] -usec 999999 {
            foreach c [dict get $draft children] { j #as-is $c }
        }]
        ::drafts_h::event $::_client $acc $NS_DRAFT bob@example.com $later
        list [ds_texts] $::draft_events
    } -result {{} {}}

test draft-sealed-for-other-devices-only-is-left-alone \
    {a sealed draft with no key for this device changes nothing here, and is no refusal} \
    {*}$ds_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        tacky chats draft -acc $acc -jid bob@example.com -text "mine"
        set ts [expr {([clock seconds] + 5) * 1000000}]
        set draft [::xmpp::client::pte_seal::seal bob@example.com $ts "not for you" \
            [list [list 777 [dict get $other pub]]] [dict get $other h]]
        set ::draft_events {}
        ::drafts_h::event $::_client $acc $NS_DRAFT bob@example.com $draft
        list [ds_texts] $::draft_events \
            [llength [lsearch -all -glob $::ds_log "chatsync: draft for * refused: *"]] \
            [llength [lsearch -all -glob $::ds_log "chatsync: draft for bob@example.com not readable here: *"]]
    } -result {{bob@example.com mine} {} 0 1}

test draft-legacy-plaintext-item-is-ignored \
    {an older client's plaintext item is not read (the server could have written it), said once, without its text; saving the chat's draft here replaces it with a sealed item} \
    {*}$ds_env -body {
        ::drafts_h::up $::_client $acc laptop
        set stamp [clock format [expr {[clock seconds] + 5}] -format "%Y-%m-%dT%H:%M:%SZ" -gmt 1]
        set legacy [j draft -ns $NS_DRAFT -ts $stamp { j body -body "I resign." }]
        ::drafts_srv put $acc $NS_DRAFT bob@example.com $legacy
        ::drafts_h::event $::_client $acc $NS_DRAFT bob@example.com $legacy
        ::drafts_h::event $::_client $acc $NS_DRAFT carol@example.com $legacy
        set read [list [ds_texts] $::draft_events]
        tacky chats draft -acc $acc -jid bob@example.com -text "my own words"
        ::drafts_h::settle $acc
        set draft [::drafts_h::stored $acc bob@example.com]
        list $read [llength [lsearch -all -glob $::ds_log "chatsync: a plaintext draft item*ignored*"]] \
            [llength [lsearch -all -glob $::ds_log "*I resign*"]] \
            [dict get [::drafts_h::inner $draft] ns] [llength [xsearch $draft body]] \
            [::drafts_h::open bob@example.com $draft [::drafts_h::self $::_client]]
    } -result {{{} {}} 1 0 https://ns.another.im/sealed/1 0 {my own words}}
