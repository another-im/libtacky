# Three devices of one account over one PEP service, each a whole client: what
# a device the user verified with nobody does to the sync store's verified and
# secret tiers (sync.tcl, docs/protocol/sync-0.md section 4), and whether the
# devices verified with each other hold together beside it.
#   a  the first device, which writes
#   b  a second one, verified by nobody and verifying nobody
#   c  a third one, which the user verifies with a, both ways
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::threeharness

# What each case comes to, by tier. Through 1.4.5 and 1.5.0-rc1 the verified and
# the secret tier did otherwise in `over` and `gone`: b's items were neither
# read past nor written over by the devices that had verified each other, so c
# never had a's entry, a's own next session did not put it back, and c was told
# `blocked` 0.
#   what  a and b do not count each other on the verified tiers and take turns,
#         once a session each: nothing in the store ends that but the user.
#   gone  c is told that the bucket b took is not known (blocked 1), reads the
#         one b left alone past b's head, and has the rest when a is back.
set ::three::results {
    what {
        open {first a:a b-wrote b:ab a-again b:ab b-again b:ab a-has A/B b-has A/B}
        verified {first a:a b-wrote b:ab a-again a:ab b-again b:ab a-has A/- b-has -/B}
        secret {first a:a b-wrote b:b a-again a:a b-again b:b a-has A/- b-has -/B}
    }
    over {
        open {over b:abc after b:abc c-has A c-knows-of-it 1/0/0 a-again b:abc c-has A}
        verified {over b:abc after a:ac c-has A c-knows-of-it 1/0/0 a-again a:ac c-has A}
        secret {over b:b after a:ac c-has A c-knows-of-it 1/0/0 a-again a:ac c-has A}
    }
    gone {
        open {written a:ac a:ac b-in a:ac a:ac c-has LAST/OTHER c-blocked 0/0 a-back a:ac c-has LAST/OTHER c-again LAST/OTHER}
        verified {written a:ac a:ac b-in b:abc a:ac c-has -/OTHER c-blocked 1/0 a-back a:ac c-has LAST/OTHER c-again LAST/OTHER}
        secret {written a:ac a:ac b-in b:b a:ac c-has -/OTHER c-blocked 1/0 a-back a:ac c-has LAST/OTHER c-again LAST/OTHER}
    }
}

foreach tier {open verified secret} {
    test sync-three-what-an-unverified-device-does-$tier \
        {what b, verified by nobody, does to a's bucket when it signs in, writes in it and signs in again, and a after it} \
        {*}$::three::env -body {
            lassign [::three::keys 2] ka kb
            ::three::up a
            ::three::put a $tier $ka A
            set out [list first [::three::bucket $tier $ka]]
            ::three::up b
            ::three::put b $tier $kb B
            lappend out b-wrote [::three::bucket $tier $ka]
            ::three::down a; ::three::up a
            lappend out a-again [::three::bucket $tier $ka]
            ::three::down b; ::three::up b
            lappend out b-again [::three::bucket $tier $ka] \
                a-has [::three::got a $tier $ka]/[::three::got a $tier $kb] \
                b-has [::three::got b $tier $ka]/[::three::got b $tier $kb]
        } -result [dict get $::three::results what $tier]

    test sync-three-verified-while-overwritten-$tier \
        {a and c are verified with each other after b put its own copy over a's bucket: c has a's entry} \
        {*}$::three::env -body {
            lassign [::three::keys 2] ka kb
            ::three::up a
            ::three::put a $tier $ka A
            ::three::up b
            ::three::put b $tier $kb B
            ::three::down b; ::three::up b
            ::three::up c
            set out [list over [::three::bucket $tier $ka]]
            ::three::verify a c
            lappend out after [::three::bucket $tier $ka] c-has [::three::got c $tier $ka]
            ::three::down c; ::three::up c
            set T [::dev_c sync tier $tier]
            lappend out c-knows-of-it [$T ready]/[$T failed]/[$T blocked $ka]
            ::three::down a; ::three::up a
            lappend out a-again [::three::bucket $tier $ka] c-has [::three::got c $tier $ka]
        } -result [dict get $::three::results over $tier]

    test sync-three-the-writer-is-gone-$tier \
        {a, verified with c, writes in two buckets while c is away and is not seen again; b, which holds entries of one, signs in between and lets the grace of what it cannot open pass: what c finds, and when a is back} \
        {*}$::three::env -body {
            lassign [::three::keys 2] ka kb
            set grace $::tacky_sync::UNREAD_GRACE_MS
            set ::tacky_sync::UNREAD_GRACE_MS 40
            try {
                ::three::up a; ::three::up c; ::three::verify a c
                ::three::up b; ::three::put b $tier $kb B
                # A key of another bucket, which b holds nothing of (its own
                # entries, privacy-device/<its id> say, are where they are).
                set held [lmap k [dict keys [[::dev_b sync tier $tier] own_list ""]] { ::tacky_sync::BidOf tacky $k }]
                for {set i 0} {[::tacky_sync::BidOf tacky u/$i] in $held} {incr i} {}
                set kz u/$i
                ::three::down b
                ::three::down a; ::three::up a
                ::three::down c
                ::three::put a $tier $ka LAST
                ::three::put a $tier $kz OTHER
                set out [list written [::three::bucket $tier $ka] [::three::bucket $tier $kz]]
                ::three::down a
                ::three::up b
                after 60; ::three::settle
                lappend out b-in [::three::bucket $tier $ka] [::three::bucket $tier $kz]
                ::three::up c
                set T [::dev_c sync tier $tier]
                lappend out c-has [::three::got c $tier $ka]/[::three::got c $tier $kz] c-blocked [$T blocked $ka]/[$T blocked $kz]
                ::three::up a
                after 60; ::three::settle
                lappend out a-back [::three::bucket $tier $ka] c-has [::three::got c $tier $ka]/[::three::got c $tier $kz]
                ::three::down c; ::three::up c
                lappend out c-again [::three::got c $tier $ka]/[::three::got c $tier $kz]
            } finally { set ::tacky_sync::UNREAD_GRACE_MS $grace }
            set out
        } -result [dict get $::three::results gone $tier]
}

# The account's OpenPGP key (openpgp.tcl), a's, in the secret tier under b's bucket:
# c, verified with a, has it, the account's key list there or not. (Through
# 1.5.0-rc1 c found nothing, and with the list gone made a second key.)
foreach list {listed unlisted} {
    test sync-three-the-openpgp-key-$list \
        {b wrote over the bucket of a's OpenPGP key: whether c makes a key of its own, the account's key list there or gone} \
        {*}$::three::env -constraints openpgpBuilt -body {
            set key openpgp-secret
            ::three::up a
            ::c setting set -key openpgp_enabled -value 1
            ::c ox ensure {set ::three::ok} {set ::three::err}
            ::three::settle
            set fpr [::c ox fingerprint]
            set out [list a-key [::three::bucket secret $key]]
            ::three::up b
            for {set i 0} {[::tacky_sync::BidOf tacky u/$i] ne [::tacky_sync::BidOf tacky $key]} {incr i} {}
            ::three::put b secret u/$i B
            lappend out over [::three::bucket secret $key]
            ::three::up c
            ::three::verify a c
            ::three::down c
            if {$list eq "unlisted"} { ::three_pep drop $::three::ACC urn:xmpp:openpgp:0:public-keys }
            ::dev_c setting set -key openpgp_enabled -value 1
            ::three::up c
            set T [::dev_c sync tier secret]
            lappend out tier [$T ready]/[$T failed]/[$T blocked $key]
            ::dev_c ox ensure {set ::three::ok} {set ::three::err}
            ::three::settle
            set got [::dev_c ox fingerprint]
            lappend out c-key [if {$got eq ""} {string cat none} elseif {$got eq $fpr} {string cat same} else {string cat new}] \
                ox [string index [::three::bucket secret $key] 0]
            ::three::down a; ::three::up a
            lappend out a-keeps [expr {[::c ox fingerprint] eq $fpr}]
        } -result {a-key a:a over b:b tier 1/0/0 c-key same ox a a-keeps 1}
}

# The same without b: two devices verified with each other hold together.
foreach tier {verified secret} {
    test sync-three-two-verified-devices-alone-$tier \
        {a's entry, written before c was there, is c's once the user verified them with each other, and a's next word for it too} \
        {*}$::three::env -body {
            set k [::three::keys 1]
            ::three::up a
            ::three::put a $tier $k A
            ::three::up c
            ::three::verify a c
            set out [list [::three::bucket $tier $k] [::three::got c $tier $k]]
            ::three::put a $tier $k A2
            lappend out [::three::got c $tier $k]
        } -result {a:ac A A2}
}

# The open tier, where b trusts a and c blindly and they, verified with each
# other, do not count b: a's writes are sealed to a and c alone, and b puts its
# own copy over them once it waited for them to be sealed to it.
test sync-three-beside-two-verified-devices-on-the-open-tier \
    {b writes after the user verified a and c, then a does, and c reads later: c has what a wrote before and after, is told that b's bucket is not known while that one is there; once the user verified b as well every device has it all} \
    {*}$::three::env -body {
        lassign [::three::keys 3] ka kb kc
        set grace $::tacky_sync::UNREAD_GRACE_MS
        set ::tacky_sync::UNREAD_GRACE_MS 40
        try {
            ::three::up a; ::three::up b; ::three::up c
            ::three::verify a c
            ::three::put a open $ka A1
            ::three::down c
            ::three::put b open $kb B
            after 60; ::three::settle
            set out [list b-took-it [string index [::three::bucket open $ka] 0]]
            ::three::up c
            set T [::dev_c sync tier open]
            lappend out c-has [::three::got c open $ka]/[::three::got c open $kb] blocked [$T blocked $kb] c-over-it [::three::bucket open $ka]
            ::three::down c
            ::three::put a open $kc A2
            lappend out a-wrote [::three::bucket open $ka]
            ::three::up c
            lappend out c-has [::three::got c open $ka]/[::three::got c open $kc]
            ::three::verify a b; ::three::verify c b
            after 60; ::three::settle
            foreach who {a b c} { lappend out $who [lmap k [list $ka $kb $kc] { ::three::got $who open $k }] }
        } finally { set ::tacky_sync::UNREAD_GRACE_MS $grace }
        set out
    } -result {b-took-it b c-has A1/- blocked 1 c-over-it c:ac a-wrote a:ac c-has A1/A2 a {A1 B A2} b {A1 B A2} c {A1 B A2}}

# An entry below a's horizon that a never saw: b's, written long ago, in an item
# a and c refuse. c's copy goes over it before a writes in the bucket.
foreach tier {open secret} {
    test sync-three-an-old-entry-under-a-refused-item-is-kept-$tier \
        {b, not verified, holds an entry of 120 days ago in a bucket whose horizon at a is 100 days ago; c, verified with a, puts its copy over b's, then a writes there: a's copy carries no gc, and once the user verified b the entry is on all three} \
        {*}$::three::env -body {
            foreach who {a b c} { ::three::up $who }
            lassign [::three::keys 4] ka kb kc kx
            ::three::verify a c
            ::three::down b
            ::three::put a $tier $ka A
            set day [expr {86400 * 1000000}]
            set now [clock microseconds]
            set bid [::tacky_sync::BidOf tacky $ka]
            set T [::c sync tier $tier]
            dict set [info object namespace $T]::Buckets $bid gc [expr {$now - 100 * $day}]
            [::dev_b sync tier $tier] own_set $kb OLD [expr {$now - 120 * $day}]
            ::three::down c
            ::three::up b
            ::three::put b $tier $kx X
            if {[string index [::three::bucket $tier $ka] 0] ne "b"} {
                # The open tier: b waits for a's copy to be sealed to it.
                ::three::down b
                set grace $::tacky_sync::UNREAD_GRACE_MS
                set ::tacky_sync::UNREAD_GRACE_MS 0
                try { ::three::up b } finally { set ::tacky_sync::UNREAD_GRACE_MS $grace }
            }
            set out [list b-took-it [string index [::three::bucket $tier $ka] 0] a-knows [$T blocked $ka]]
            ::three::up c
            ::three::put c $tier $kc C
            lappend out c-over-it [::three::bucket $tier $ka] a-knows [$T blocked $ka]
            ::three::put a $tier $ka A2
            lappend out a-over-it [::three::bucket $tier $ka] no-gc [$T OverUnread $bid]
            ::three::verify a b; ::three::verify c b
            foreach who {a b c} { ::three::down $who; ::three::up $who }
            foreach who {a b c} { lappend out $who [::three::got $who $tier $kb] }
            set out
        } -result {b-took-it b a-knows 1 c-over-it c:ac a-knows 0 a-over-it a:ac no-gc 1 a OLD b OLD c OLD}
}

test sync-three-a-verification-answered-by-its-read-is-not-kept \
    {the user verifies c on a while a's read runs, or with a offline, and nothing there is refused: an item b puts up later is not written over at the next word on our device list, only at a session's read} \
    {*}$::three::env -body {
        set out {}
        foreach when {reading offline} dev {b c} {
            set k [::three::keys 1]
            foreach who {a b c} { ::three::up $who }
            ::three::put a secret $k A
            ::three::down a
            set id [::three::dev $dev]
            set jid $::three::ACC
            if {$when eq "reading"} {
                dict set ::three::Up a 1
                ::c.conn fire_ready 0
                ::c omemo SetTrust -jid $jid -device $id -state trusted
                ::three::settle
            } else {
                ::c omemo SetTrust -jid $jid -device $id -state trusted
                ::three::up a
            }
            set other [if {$dev eq "b"} {string cat c} else {string cat b}]
            ::c omemo SetTrust -jid $jid -device [::three::dev $other] -state undecided
            ::three::settle
            ::three::put $other secret $k OTHER
            lappend out $when [string index [::three::bucket secret $k] 0]
            set was [llength $::three::Log]
            ::c emit omemo <TrustList> -jid $jid -trustList {}
            ::three::settle
            lappend out [expr {[llength $::three::Log] - $was}]
        }
        set out
    } -result {reading c 0 offline b 0}

# What is refused is judged by its signer's key and trust here (sync.tcl
# Rejudge). Through 1.5.0-rc1 every trust list told while one was refused
# read the whole tier again: with forty devices that was most of a sign-in.
test sync-three-a-trust-list-with-nothing-new-in-it-reads-nothing \
    {a, verified with c, holds an item of b's refused: told its own trust list again and again it asks the server for nothing; when b is verified the item is read and taken} \
    {*}$::three::env -body {
        proc ::three::onReply {cmd op} {
            if {[lindex $cmd 1] ne "Reply"} return
            set st [lindex $cmd 2]
            if {[xsearch $st pubsub items -get @node] eq "https://ns.another.im/sync/0#secret"} { incr ::three::Gets }
        }
        set ::three::Gets 0
        trace add execution ::three_pep enter ::three::onReply
        try {
            set k [::three::keys 1]
            foreach who {a b c} { ::three::up $who }
            ::three::verify a c
            ::three::put b secret $k B
            ::three::down a; ::three::up a
            set out [list refused [::three::got a secret $k] reads [expr {$::three::Gets > 0}]]
            set ::three::Gets 0
            for {set i 0} {$i < 5} {incr i} {
                ::c emit omemo <TrustList> -jid $::three::ACC -trustList {}
                ::three::settle
            }
            lappend out told $::three::Gets
            ::three::verify a b
            lappend out verified [::three::got a secret $k] reads [expr {$::three::Gets > 0}]
        } finally { trace remove execution ::three_pep enter ::three::onReply }
        set out
    } -result {refused - reads 1 told 0 verified B reads 1}

test sync-three-whether-an-own-device-is-verified-is-what-the-trust-list-says \
    {HasVerified and TrustsOf against trust_list at every state of our other devices: none verified, one, taken back, blocked, both, blind trust off} \
    {*}$::three::env -body {
        foreach who {a b c} { ::three::up $who }
        set jid $::three::ACC
        set out {}
        foreach step {
            {} {b trusted} {c untrusted} {b undecided} {c trusted} {b trusted} {blind 0} {b untrusted} {c undecided} {blind 1}
        } {
            lassign $step who state
            if {$who eq "blind"} {
                ::c omemo set_blind_trust -value $state
            } elseif {$who ne ""} {
                ::c omemo SetTrust -jid $jid -device [::three::dev $who] -state $state
            }
            ::three::settle
            set h [::c omemo handle]
            set verified 0
            set trusted {}
            foreach row [$h trust_list -jid $jid] {
                if {[dict get $row verified]} { set verified 1 }
                if {[dict get $row trust] eq "trusted" && ![dict getdef $row blind 0]} { lappend trusted [dict get $row device] }
            }
            set mine {}
            dict for {dev t} [$h TrustsOf $jid] {
                if {$dev ne "" && [lindex $t 0] eq "trusted"} { lappend mine $dev }
            }
            lappend out [$h HasVerified $jid]
            if {[$h HasVerified $jid] != $verified || [lsort $mine] ne [lsort $trusted]} { lappend out differs $step $verified $trusted $mine }
        }
        set out
    } -result {0 1 1 0 1 1 1 1 0 0}

test sync-three-a-refused-item-is-judged-by-what-it-was-refused-by \
    {an item refused by an event after the read (sync.tcl Unopened) is worth another read once what judged it changed since that moment, not since the read: the signer's trust, whether an own device is verified, whether the signer is on our list; with all as it was it is not} \
    {*}$::three::env -body {
        set k [::three::keys 1]
        set jid $::three::ACC
        set bid [::tacky_sync::BidOf tacky $k]
        # As b sealed it, before another device seals it anew.
        ::three::up b
        ::three::put b verified $k B
        set payload [::three_pep item $jid https://ns.another.im/sync/0#verified $bid]
        set item [j item -id $bid { j #as-is $payload }]
        foreach who {a c} { ::three::up $who }
        set T [::c sync tier verified]
        # c verified, which ends blind trust, and b's item refused then.
        ::c omemo SetTrust -jid $jid -device [::three::dev c] -state trusted
        ::three::settle
        $T Unopened {-errorcode {PTE REFUSED}} why "bucket $bid" $bid $item
        set out [list as-it-was [$T Rejudge]]
        ::c omemo SetTrust -jid $jid -device [::three::dev c] -state undecided
        lappend out blind-again [$T Rejudge]
        ::c omemo SetTrust -jid $jid -device [::three::dev c] -state trusted
        lappend out as-it-was [$T Rejudge]
        # The verdict of this moment, whatever a read said meanwhile.
        $T Unopened {-errorcode {PTE REFUSED}} why "bucket $bid" $bid $item
        ::c omemo SetTrust -jid $jid -device [::three::dev b] -state untrusted
        lappend out declined [$T Rejudge]
        # Left out only as b is not verified: declined is no more verified
        # than undecided, and verified is worth the read.
        $T Unopened {-errorcode {PTE UNVERIFIED}} why "bucket $bid" $bid $item
        ::c omemo SetTrust -jid $jid -device [::three::dev b] -state undecided
        lappend out unverified [$T Rejudge]
        ::c omemo SetTrust -jid $jid -device [::three::dev b] -state trusted
        lappend out verified [$T Rejudge]
    } -result {as-it-was 0 blind-again 1 as-it-was 0 declined 1 unverified 0 verified 1}
