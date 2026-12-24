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
package require tacky::omemoharness

namespace eval ::three {
    variable ACC user@example.com
    variable root [file join [temporaryDirectory] three]
    # who -> 1 while its stream is up
    variable Up {}
    # {who node item} of every publish the server took, in order.
    variable Log {}
}

set three_env [tacky_env -mock conn -own-pep 1 -backend-client [list \
    -host example.com -port 5222 -username user -password pass -resource a \
    -owner ::tacky -data-dir [file join $::three::root a data] \
    -cache-dir [file join $::three::root a cache]] -extra-setup {
    set ::three::saved [list $::tacky_sync::PUBLISH_MS $::tacky_sync::MERGE_JITTER_MS \
        $::xmpp::client::pte_seal::RESEAL_JITTER_MS]
    set ::tacky_sync::PUBLISH_MS 0
    set ::tacky_sync::MERGE_JITTER_MS {0 0}
    set ::xmpp::client::pte_seal::RESEAL_JITTER_MS {0 0}
    file delete -force -- $::three::root
    foreach who {a b c} { foreach d {data cache} { file mkdir [file join $::three::root $who $d] } }
    set ::three::Up {}
    set ::three::Log {}
    omemo_fake_server create ::three_pep
} -extra-cleanup {
    lassign $::three::saved ::tacky_sync::PUBLISH_MS ::tacky_sync::MERGE_JITTER_MS \
        ::xmpp::client::pte_seal::RESEAL_JITTER_MS
    foreach who {b c} { catch {[::three::cl $who] destroy} }
    ::three_pep destroy
    file delete -force -- $::three::root
}]

# The client of $who: `c` of the fixture is device a.
proc ::three::cl {who} { dict get {a ::c b ::dev_b c ::dev_c} $who }

# $who signs in: made at the first time, a new session each time.
proc ::three::up {who} {
    variable ACC
    variable Up
    variable root
    set c [cl $who]
    if {[info commands $c] eq ""} {
        tacky_client $c -host example.com -port 5222 -username user -password pass -resource $who \
            -owner ::tacky -data-dir [file join $root $who data] -cache-dir [file join $root $who cache]
    }
    $c.conn configure -bound-jid $ACC/$who
    dict set Up $who 1
    $c.conn fire_ready 0
    settle
}
proc ::three::down {who} {
    variable Up
    settle
    dict unset Up $who
    [cl $who].conn fire_disconnect "gone"
    [cl $who].conn clear
    update
}

# The server: every iq answered, every publish told to each device online.
proc ::three::pump {} {
    variable ACC
    variable Up
    variable Log
    set n 0
    foreach who [dict keys $Up] {
        set conn [cl $who].conn
        set written [$conn get_written]
        $conn clear
        foreach st $written {
            if {[dict get $st tag] ne "iq" || [xsearch $st -get @type] ni {get set}} continue
            set to [xsearch $st -get @to]
            set reply [::three_pep Reply $st [if {$to eq ""} {string cat $ACC} else {jid bare $to}]]
            if {$reply eq ""} continue
            incr n
            $conn feed $reply
            set pub [lindex [xsearch $st pubsub publish] 0]
            if {$pub eq "" || [xsearch $reply -get @type] ne "result"} continue
            set node [xsearch $pub -get @node]
            set item [lindex [xsearch $pub item] 0]
            lappend Log [list $who $node [xsearch $item -get @id]]
            foreach other [dict keys $Up] {
                [cl $other].conn feed [j message -from $ACC -to $ACC/$other -type headline {
                    j event -ns http://jabber.org/protocol/pubsub#event {
                        j items -node $node { j #as-is $item }
                    }
                }]
            }
        }
    }
    return $n
}
proc ::three::settle {} {
    set quiet 0
    for {set i 0} {$i < 400 && $quiet < 4} {incr i} {
        after 2
        update
        if {[pump]} { set quiet 0 } else { incr quiet }
    }
}

proc ::three::dev {who} { [cl $who] omemo device_id }
# The user verifies $x and $y with each other (emoji): each trusts the other.
proc ::three::verify {x y} {
    variable ACC
    [cl $x] omemo SetTrust -jid $ACC -device [dev $y] -state trusted
    [cl $y] omemo SetTrust -jid $ACC -device [dev $x] -state trusted
    settle
}
proc ::three::put {who tier key value} { [[cl $who] sync tier $tier] own_set $key $value; settle }
proc ::three::got {who tier key} {
    set e [[[cl $who] sync tier $tier] own_get $key]
    if {$e eq ""} { return - }
    dict get $e value
}
# Who signed the bucket of $key on the node now and whom it is sealed to, as
# the devices' letters: `a:ac`.
proc ::three::bucket {tier key} {
    variable ACC
    set node [dict get {open https://ns.another.im/sync/0 secret https://ns.another.im/sync/0#secret
        verified https://ns.another.im/sync/0#verified} $tier]
    set enc [::three_pep item $ACC $node [::tacky_sync::BidOf tacky $key]]
    if {$enc eq ""} { return none }
    set names {}
    foreach who {a b c} { catch { dict set names [dev $who] $who } }
    set sealed [lindex [dict get $enc children] 0]
    return [dict getdef $names [xsearch $sealed sig -get @by] ?]:[join [lsort [lmap r \
        [xsearch $sealed key -gather @rid] { dict getdef $names $r ? }]] ""]
}
# $n keys that share one bucket.
proc ::three::keys {n} {
    set bid [::tacky_sync::BidOf tacky t/k0]
    set out {}
    for {set i 0} {[llength $out] < $n} {incr i} {
        if {[::tacky_sync::BidOf tacky t/k$i] eq $bid} { lappend out t/k$i }
    }
    return $out
}

# What the library does today (1.4.5 and 1.5.0-rc1 alike), not what it should:
# the results of the verified and the secret tier marked MUST NOT are the fault,
# asserted as they are so that the mend is seen to change them. The open tier's
# are right.
#   what  MUST NOT: b's write takes a's bucket away (b:ab, b:b) and the next
#         session of each takes it from the other again, without end.
#   over  MUST NOT: c, verified with a, never gets a's entry (c-has -) and is
#         not told that there is one it could not read (blocked 0): a's own next
#         session does not put its copy back either (a-again b:...).
#   gone  MUST NOT: a's last write (LAST) is off the node with a away, c is told
#         of nothing (blocked 0/0), and a's return does not bring it back.
set ::three::today {
    what {
        open {first a:a b-wrote b:ab a-again b:ab b-again b:ab a-has A/B b-has A/B}
        verified {first a:a b-wrote b:ab a-again a:ab b-again b:ab a-has A/- b-has -/B}
        secret {first a:a b-wrote b:b a-again a:a b-again b:b a-has A/- b-has -/B}
    }
    over {
        open {over b:abc after b:abc c-has A c-knows-of-it 1/0/0 a-again b:abc c-has A}
        verified {over b:abc after b:abc c-has - c-knows-of-it 1/0/0 a-again b:abc c-has -}
        secret {over b:b after b:b c-has - c-knows-of-it 1/0/0 a-again b:b c-has -}
    }
    gone {
        open {written a:ac a:ac b-in a:ac a:ac c-has LAST/OTHER c-blocked 0/0 a-back a:ac c-has LAST/OTHER c-again LAST/OTHER}
        verified {written a:ac a:ac b-in b:abc a:ac c-has -/- c-blocked 0/0 a-back b:abc c-has -/OTHER c-again -/OTHER}
        secret {written a:ac a:ac b-in b:b a:ac c-has -/- c-blocked 0/0 a-back b:b c-has -/OTHER c-again -/OTHER}
    }
}

foreach tier {open verified secret} {
    test sync-three-what-an-unverified-device-does-$tier \
        {what b, verified by nobody, does to a's bucket when it signs in, writes in it and signs in again, and a after it} \
        {*}$three_env -body {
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
        } -result [dict get $::three::today what $tier]

    test sync-three-verified-while-overwritten-$tier \
        {a and c are verified with each other after b put its own copy over a's bucket: c has a's entry} \
        {*}$three_env -body {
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
        } -result [dict get $::three::today over $tier]

    test sync-three-the-writer-is-gone-$tier \
        {a, verified with c, writes in two buckets while c is away and is not seen again; b, which holds entries of one, signs in between and lets the grace of what it cannot open pass: what c finds, and when a is back} \
        {*}$three_env -body {
            lassign [::three::keys 2] ka kb
            # A key of another bucket, which b holds nothing of.
            for {set i 0} {[::tacky_sync::BidOf tacky u/$i] eq [::tacky_sync::BidOf tacky $ka]} {incr i} {}
            set kz u/$i
            set grace $::tacky_sync::UNREAD_GRACE_MS
            set ::tacky_sync::UNREAD_GRACE_MS 40
            try {
                ::three::up a; ::three::up c; ::three::verify a c
                ::three::up b; ::three::put b $tier $kb B; ::three::down b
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
        } -result [dict get $::three::today gone $tier]
}

# The account's OpenPGP key (ox.tcl), a's, in the secret tier under b's bucket.
# MUST NOT (unlisted): the tier says blocked 0, so with the published key list
# gone c, verified with a, makes a second key and writes it over.
foreach {list result} {
    listed {a-key a:a over b:b tier 1/0/0 c-key none ox b a-keeps 1}
    unlisted {a-key a:a over b:b tier 1/0/0 c-key new ox c a-keeps 1}
} {
    test sync-three-the-openpgp-key-$list \
        {b wrote over the bucket of a's OpenPGP key: whether c makes a key of its own, the account's key list there or gone} \
        {*}$three_env -body {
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
            ::three::up c
            ::dev_c setting set -key openpgp_enabled -value 1
            ::three::settle
            set T [::dev_c sync tier secret]
            lappend out tier [$T ready]/[$T failed]/[$T blocked $key]
            ::dev_c ox ensure {set ::three::ok} {set ::three::err}
            ::three::settle
            set got [::dev_c ox fingerprint]
            lappend out c-key [if {$got eq ""} {string cat none} elseif {$got eq $fpr} {string cat same} else {string cat new}] \
                ox [string index [::three::bucket secret $key] 0]
            ::three::down a; ::three::up a
            lappend out a-keeps [expr {[::c ox fingerprint] eq $fpr}]
        } -result $result
}

# The same without b: two devices verified with each other hold together.
foreach tier {verified secret} {
    test sync-three-two-verified-devices-alone-$tier \
        {a's entry, written before c was there, is c's once the user verified them with each other, and a's next word for it too} \
        {*}$three_env -body {
            ::three::up a
            ::three::put a $tier t/k0 A
            ::three::up c
            ::three::verify a c
            set out [list [::three::bucket $tier t/k0] [::three::got c $tier t/k0]]
            ::three::put a $tier t/k0 A2
            lappend out [::three::got c $tier t/k0]
        } -result {a:ac A A2}
}
