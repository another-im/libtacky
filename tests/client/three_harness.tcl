# Up to three devices of one account over one PEP service, each a whole client
# (tacky_client over mock_conn): what one publishes the others are told, as a
# server does. For the sync store and what is kept in it.
#   a  the first device, `c` of the fixture
#   b, c  further ones, made when they first sign in (`::three::up`)
# Whom the user verified with whom is `::three::verify`. A test takes
# `{*}$::three::env`.
package provide tacky::threeharness 0.1
package require tacky::testhelpers
package require tacky::omemoharness

namespace eval ::three {
    variable ACC user@example.com
    variable root [file join [::tcltest::temporaryDirectory] three]
    # who -> 1 while its stream is up
    variable Up {}
    # {who node item} of every publish the server took, in order.
    variable Log {}
}

set ::three::env [tacky_env -mock conn -own-pep 1 -backend-client [list \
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
    # `::three::keys` keeps clear of the entry a device names by its random id,
    # but an id is drawn in a first session, after the keys were chosen: one
    # whose entry would be in their bucket is drawn again (it was one run in
    # fifty, and the device then wrote in the bucket the case watches).
    rename ::xmpp::client::omemo::drawDeviceId ::three::realDraw
    proc ::xmpp::client::omemo::drawDeviceId {} {
        while 1 {
            set id [::three::realDraw]
            if {[::tacky_sync::BidOf tacky privacy-device/$id] ne [::tacky_sync::BidOf tacky t/k0]} { return $id }
        }
    }
} -extra-cleanup {
    lassign $::three::saved ::tacky_sync::PUBLISH_MS ::tacky_sync::MERGE_JITTER_MS \
        ::xmpp::client::pte_seal::RESEAL_JITTER_MS
    foreach who {b c} { catch {[::three::cl $who] destroy} }
    ::three_pep destroy
    rename ::xmpp::client::omemo::drawDeviceId {}
    rename ::three::realDraw ::xmpp::client::omemo::drawDeviceId
    file delete -force -- $::three::root
}]

# The client of $who: `c` of the fixture is device a.
proc ::three::cl {who} { dict get {a ::c b ::dev_b c ::dev_c} $who }

# $who's client, made at the first time.
proc ::three::make {who} {
    variable root
    set c [cl $who]
    if {[info commands $c] eq ""} {
        tacky_client $c -host example.com -port 5222 -username user -password pass -resource $who \
            -owner ::tacky -data-dir [file join $root $who data] -cache-dir [file join $root $who cache]
    }
    return $c
}
# $who signs in: a new session each time.
proc ::three::up {who} {
    variable ACC
    variable Up
    set c [make $who]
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
# $n keys that share one bucket, with no entry of libtacky's own in it: each
# device has a few in the verified tier (privacy.tcl), one named by its random id.
proc ::three::keys {n} {
    set own {}
    foreach who {a b c} { lappend own [::tacky_sync::BidOf tacky privacy-device/[[make $who] omemo device_id]] }
    for {set i 0} {[::tacky_sync::BidOf tacky t/k$i] in $own} {incr i} {}
    set bid [::tacky_sync::BidOf tacky t/k$i]
    set out {}
    for {} {[llength $out] < $n} {incr i} {
        if {[::tacky_sync::BidOf tacky t/k$i] eq $bid} { lappend out t/k$i }
    }
    return $out
}
