# Drafts sealed to the account's own devices (chatsync.tcl): each device's
# drafts key published signed by its OMEMO identity, a draft sealed only to
# the keys that verify under an identity OMEMO trusts for a device of ours,
# opened by every one of them and by nobody else, a device without an OMEMO
# identity keeping its drafts to itself, and the plaintext items of older
# clients still read.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::draftsharness

set acc user@example.com
set NS_DRAFT urn:another-im:drafts:0
set NS_SEALED urn:another-im:drafts:1
set NS_KEYS urn:another-im:drafts-keys:0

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
        if {[string first $text [::tacky::xml::write $st]] >= 0} { return 1 }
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
            [tacky::omemo::verify_device_label $h $acc $dev \
                [::taco::drafts::keyMessage $acc $dev $pub] $sig] \
            [expr {$pub ne $pushPub}]
    } -result {1 1 ok 1}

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
        list [dict get $draft ns] [ds_on_wire "secret plans"] \
            [expr {[::drafts_h::rids $draft] eq [lsort -integer [list [dict get $me dev] 777]]}] \
            [::drafts_h::open bob@example.com $draft $other] \
            [::drafts_h::open bob@example.com $draft $me]
    } -result {urn:another-im:drafts:1 0 1 {secret plans} {secret plans}}

test draft-sealed-by-another-own-device-is-applied \
    {a newer draft another device of ours sealed to this one is opened and applied} \
    {*}$ds_env -body {
        ::drafts_h::up $::_client $acc laptop
        set me [::drafts_h::self $::_client]
        set ts [expr {([clock seconds] + 5) * 1000000 + 42}]
        set draft [::taco::drafts::seal bob@example.com $ts "from the phone" \
            [list [list [dict get $me dev] [dict get $me pub]]]]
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
        list [dict get $stored ns] [ds_texts]
    } -result {urn:another-im:drafts:1 {bob@example.com mine}}

test draft-is-not-sealed-to-a-key-with-a-bad-signature \
    {a key whose signature does not verify under its device's identity is left out} \
    {*}$ds_env -body {
        set other [::drafts_h::other $acc 777]
        # Signed over another key than the one published: the server's own,
        # say, slipped in under the device's signature.
        lassign [tclcrypto::generate_keypair] -> planted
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
        set mallory [tacky::omemo::new $acc 888 10 [clock seconds]]
        ::drafts_h::publishKey $acc $other $mallory
        ::drafts_h::up $::_client $acc laptop
        tacky chats draft -acc $acc -jid bob@example.com -text "hello"
        ::drafts_h::settle $acc
        tacky::omemo::close $mallory
        expr {777 in [::drafts_h::rids [::drafts_h::stored $acc bob@example.com]]}
    } -result 0

test draft-is-not-sealed-to-an-untrusted-own-device \
    {an own device the user marked untrusted gets no key, though its signature verifies} \
    {*}$ds_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        tacky::omemo::set_trust [$::_client omemo handle] $acc 777 untrusted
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
        tacky::omemo::set_trust [$::_client omemo handle] $acc 778 trusted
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
            [llength [lsearch -all -glob $::ds_log "chatsync: drafts stay on this device*"]] \
            [llength [lsearch -all -glob $::ds_log "*secret plans*"]]
    } -result {0 {bob@example.com {secret plans} carol@example.com more} 1 0}

test draft-sealed-with-a-tampered-ciphertext-is-refused \
    {a sealed draft whose ciphertext was altered is not applied} \
    {*}$ds_env -body {
        ::drafts_h::up $::_client $acc laptop
        set me [::drafts_h::self $::_client]
        set ts [expr {([clock seconds] + 5) * 1000000}]
        set draft [::taco::drafts::seal bob@example.com $ts "real" \
            [list [list [dict get $me dev] [dict get $me pub]]]]
        set payload [lindex [xsearch $draft payload] 0]
        binary scan [binary decode base64 [xsearch $payload -get body]] c* vals
        lset vals 0 [expr {([lindex $vals 0] ^ 1) & 0xff}]
        set bad [binary encode base64 [binary format c* $vals]]
        set tampered [j draft -ns $NS_SEALED -ts [xsearch $draft -get @ts] -usec [xsearch $draft -get @usec] {
            j payload -iv [xsearch $payload -get @iv] -body $bad
            xsearch $draft key -script k { j #as-is $k }
        }]
        ::drafts_h::event $::_client $acc $NS_DRAFT bob@example.com $tampered
        list [ds_texts] $::draft_events
    } -result {{} {}}

test draft-sealed-with-a-moved-stamp-or-chat-is-refused \
    {a sealed draft replayed under a newer stamp or another chat does not open} \
    {*}$ds_env -body {
        ::drafts_h::up $::_client $acc laptop
        set me [::drafts_h::self $::_client]
        set ts [expr {([clock seconds] + 5) * 1000000}]
        set draft [::taco::drafts::seal bob@example.com $ts "for bob" \
            [list [list [dict get $me dev] [dict get $me pub]]]]
        ::drafts_h::event $::_client $acc $NS_DRAFT carol@example.com $draft
        set later [j draft -ns $NS_SEALED -ts [xsearch $draft -get @ts] -usec 999999 {
            foreach c [dict get $draft children] { j #as-is $c }
        }]
        ::drafts_h::event $::_client $acc $NS_DRAFT bob@example.com $later
        list [ds_texts] $::draft_events
    } -result {{} {}}

test draft-sealed-for-other-devices-only-is-left-alone \
    {a sealed draft with no key for this device changes nothing here} \
    {*}$ds_env -body {
        ::drafts_h::up $::_client $acc laptop
        tacky chats draft -acc $acc -jid bob@example.com -text "mine"
        set other [::drafts_h::other $acc 777]
        set ts [expr {([clock seconds] + 5) * 1000000}]
        set draft [::taco::drafts::seal bob@example.com $ts "not for you" \
            [list [list 777 [dict get $other pub]]]]
        set ::draft_events {}
        ::drafts_h::event $::_client $acc $NS_DRAFT bob@example.com $draft
        list [ds_texts] $::draft_events
    } -result {{bob@example.com mine} {}}

test draft-legacy-plaintext-item-is-replaced-by-a-sealed-one \
    {an older client's plaintext item is still read, and saving the draft here replaces it with a sealed item} \
    {*}$ds_env -body {
        ::drafts_h::up $::_client $acc laptop
        set stamp [clock format [expr {[clock seconds] + 5}] -format "%Y-%m-%dT%H:%M:%SZ" -gmt 1]
        set legacy [j draft -ns $NS_DRAFT -ts $stamp { j body -body "old client" }]
        ::drafts_srv put $acc $NS_DRAFT bob@example.com $legacy
        ::drafts_h::event $::_client $acc $NS_DRAFT bob@example.com $legacy
        set read [ds_texts]
        tacky chats draft -acc $acc -jid bob@example.com -text "old client, edited"
        ::drafts_h::settle $acc
        set draft [::drafts_h::stored $acc bob@example.com]
        list $read [dict get $draft ns] [llength [xsearch $draft body]] \
            [::drafts_h::open bob@example.com $draft [::drafts_h::self $::_client]]
    } -result {{bob@example.com {old client}} urn:another-im:drafts:1 0 {old client, edited}}
