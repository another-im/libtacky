# Messages of a device that has left its owner's device list
# (tacky/xmpp/encryption/omemo/strays.tcl): written on the phone while this
# device was away, the phone signed out since. Once the list was read again
# they are opened and marked, one-to-one and in copies of our own, and the
# device is kept apart: not trusted, not written to, nothing it says acts.
#
# A real client with a backend; the devices of the other side are
# omemo_test_peers and the lists omemo_fake_server's (omemo_harness.tcl).
# protocols: omemo

package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::omemoharness

namespace eval ::ul {
    variable JBARE  juliet@capulet.lit
    variable JFULL  juliet@capulet.lit/balcony
    variable ROMEO  romeo@montague.lit
    variable seq    0
    variable peers  {}
}

tacky::type omemo_unlisted_probe {
    option -client -default ""
    method written {} { return [$options(-client) conn get_written] }
    method feed {stanza} { $options(-client) conn feed $stanza }
}

set ::ul::common [tacky_env -mock conn -account $::ul::JBARE -capture-emit 1 \
    -extra-setup {
        interp alias {} c {} $::_client
        omemo_fake_server create srv
        omemo_unlisted_probe create probe -client $::_client
        tacky setting set -key messages_from_strangers -value 1
        set ::ul::seq 0
    } -extra-cleanup {
        foreach h $::ul::peers { catch {$h destroy} }
        set ::ul::peers {}
        catch {probe destroy}
        catch {srv destroy}
        catch {interp alias {} c {}}
    }]

# A part of the OMEMO module, by its name.
proc ::ul::part {name args} { ${::_client}.omemo.$name {*}$args }
proc ::ul::settle {} {
    for {set i 0} {$i < 14} {incr i} {
        update
        if {[srv answer probe $::ul::JBARE] == 0} {
            update
            if {[srv answer probe $::ul::JBARE] == 0} return
        }
    }
}
proc ::ul::up {} {
    c conn configure -bound-jid $::ul::JFULL
    c conn fire_ready 0
    settle
}
# The list $jid's server gives under $p.
proc ::ul::lists {jid p devs} {
    srv put $jid [::xmpp::client::omemo::devicesNode $p] current [::xmpp::client::omemo::deviceListToNode $p $devs]
}
proc ::ul::push {jid p devs} {
    ::ul::lists $jid $p $devs
    c conn feed [j message -from $jid -to $::ul::JFULL {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node [::xmpp::client::omemo::devicesNode $p] {
                j item -id current { j #as-is [::xmpp::client::omemo::deviceListToNode $p $devs] }
            }
        }
    }]
    settle
}
# A device of $jid that knows ours; nothing on the server names it.
proc ::ul::device {jid dev p} {
    set h [omemo_peer $jid $dev]
    lappend ::ul::peers $h
    learn $h $p
    return $h
}
proc ::ul::learn {h p} {
    set me [c omemo device_id]
    $h set_device_list $::ul::JBARE $p [list $me]
    $h set_bundle $::ul::JBARE $me [::xmpp::client::omemo::bundleFromNode \
        [srv item $::ul::JBARE [::xmpp::client::omemo::bundlesNode $p $me] [expr {$p eq "v2" ? $me : "current"}]] $p]
}
# $jid's list read by this device, naming $devs, before anything comes.
proc ::ul::known {jid p devs} {
    ::ul::lists $jid $p $devs
    c omemo FetchDevicelist $jid $p [list apply {args {}}]
    settle
    set [::ul::part listing info vars InboundListAt] {}
}
# What $h wrote: to us, or to romeo when it is a device of ours. $content
# stands in the envelope of OMEMO 2 and beside the ciphertext of 0.3, where
# each version has it; $outer beside it in both.
proc ::ul::says {h p text {content {}} {outer {}} {from ""}} {
    set jid [$h account_jid]
    if {$from eq ""} { set from $jid }
    set to [if {$jid eq $::ul::JBARE} {string cat $::ul::ROMEO} else {string cat $::ul::JBARE}]
    if {$p eq "v2"} {
        set in [if {$text ne "-"} {list [j body -ns jabber:client -body $text]}]
        set pt [::tacky::xmpp::sce::serialize [::tacky::xmpp::sce::wrap [concat $in $content] -to $to -from $from]]
    } else {
        set pt [encoding convertto utf-8 $text]
        set outer [concat $content $outer]
    }
    set enc [dict get [$h encrypt $p [list $::ul::JBARE] $pt] enc]
    set n [incr ::ul::seq]
    j message -from $jid/old -to $to -type chat -id m$n {
        j #as-is [::xmpp::client::omemo::encToNode $enc]
        j encryption -ns urn:xmpp:eme:0 -namespace [::xmpp::client::omemo::ns $p] -name OMEMO
        j body -body fallback
        j origin-id -ns urn:xmpp:sid:0 -id m$n
        j stanza-id -ns urn:xmpp:sid:0 -id sid-$n -by $::ul::JBARE
        foreach o $outer { j #as-is $o }
    }
}
# $stanza with a byte of its sealed payload changed.
proc ::ul::spoilt {stanza} {
    dict set stanza children [lmap k [dict get $stanza children] {
        if {[dict get $k tag] eq "encrypted"} {
            dict set k children [lmap e [dict get $k children] {
                if {[dict get $e tag] eq "payload"} {
                    set b [binary decode base64 [dict get $e body]]
                    binary scan $b cu first
                    dict set e body [binary encode base64 [binary format c [expr {$first ^ 1}]][string range $b 1 end]]
                }
                set e
            }]
        }
        set k
    }]
    return $stanza
}
# Fed live: the peer's as it is, our own device's as a sent carbon.
proc ::ul::live {stanza} {
    if {[jid bare [xsearch $stanza -get @from]] eq $::ul::JBARE} {
        set inner $stanza
        set stanza [j message -from $::ul::JBARE -to $::ul::JFULL -type chat {
            j sent -ns urn:xmpp:carbons:2 { j forwarded -ns urn:xmpp:forward:0 { j #as-is $inner } }
        }]
    }
    c conn feed $stanza
}
# Brought by a page of the archive.
proc ::ul::archived {args} {
    set nodes [lmap s $args {
        set sid [xsearch $s stanza-id -get @id]
        j result -ns urn:xmpp:mam:2 -id $sid {
            j forwarded -ns urn:xmpp:forward:0 {
                j delay -ns urn:xmpp:delay -stamp [clock format [tacky::clock seconds] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
                j #as-is $s
            }
        }
    }]
    c message messagestore store [lindex [c message IngestMamBatch $::ul::ROMEO [dict create messages $nodes]] 1]
}
# romeo's chat as a host reads it: {text reason ours} each, the reason `-`
# for a row that is not marked.
proc ::ul::rows {{chat ""}} {
    if {$chat eq ""} { set chat $::ul::ROMEO }
    set out {}
    foreach m [dict get [c message messagestore get latest $chat] messages] {
        # (The history's word on a new 0.3 session is no message.)
        if {[dict getdef $m notice ""] ne "" || [dict getdef $m content type ""] eq "omemo_session"} continue
        lappend out [list [dict getdef $m content body {}] \
            [dict getdef $m untrusted_sender 0][dict getdef $m untrusted_reason -] [dict get $m is_outgoing]]
    }
    return $out
}
proc ::ul::keys {prefix} {
    lsort [lmap {k v} [[c store] module_prefix [c account_id] omemo $prefix] { set k }]
}
# What stands of $jid's device $dev where a device stands: its row, its
# sessions, the trust list, what a send may reach, OMEMO support.
proc ::ul::traces {jid dev} {
    list [c omemo Row $jid $dev] [lsearch -all -inline [keys session/] */$jid/$dev] \
        [lmap d [c omemo trust_list -jid $jid] { if {[dict get $d device] != $dev} continue; dict get $d trust }] \
        [c omemo trustOf $jid $dev] [c omemo Usable $jid $dev [c omemo AnyVerified $jid]]
}
# Whether anything was written that names $dev: a key for it, a bundle asked.
proc ::ul::written {dev} {
    set n 0
    foreach s [c conn get_written] {
        if {[string match "*$dev*" [::tacky::core::xml::write $s]]} { incr n }
    }
    return $n
}
proc ::ul::sent {jid} {
    lmap s [c conn get_written] {
        if {[dict get $s tag] ne "message" || [jid bare [xsearch $s -get @to]] ne $jid} continue
        set s
    }
}
proc ::ul::own {who} { if {$who eq "own"} {string cat $::ul::JBARE} else {string cat $::ul::ROMEO} }

# ---- opened and marked ------------------------------------------------------

foreach p {legacy v2} { foreach who {contact own} { foreach road {live archived} {
    test omemo-unlisted-$p-$who-$road-is-opened-and-marked \
        "OMEMO $p, $who, $road: what a device wrote that the list, read again, does not name is opened, marked untrusted_reason unlisted, and leaves no row, no session, no trust, nothing written to it" \
        {*}$::ul::common -body {
            ::ul::up
            set jid [::ul::own $who]
            set me [c omemo device_id]
            ::ul::known $jid $p [if {$who eq "own"} {list $me} else {list 4242}]
            set h [::ul::device $jid 5151 $p]
            set a [::ul::says $h $p one]
            set b [::ul::says $h $p two]
            c conn clear
            ::ul::$road $a
            ::ul::$road $b
            set first [::ul::rows]
            ::ul::settle
            set fp [dict get [lindex [dict get [c message messagestore get latest $::ul::ROMEO] messages] 0] sender_fp]
            list [expr {[string match *one* $first]}] [::ul::rows] [expr {$fp eq [$h fingerprint]}] \
                [lrange [::ul::traces $jid 5151] 0 3] [::ul::keys unlisted/] [::ul::written 5151]
        } -result [list 0 [list [list one 1unlisted [expr {$who eq "own"}]] [list two 1unlisted [expr {$who eq "own"}]]] \
            1 {{} {} {} {}} unlisted/[::ul::own $who]/5151 0]
}}}

test omemo-unlisted-a-message-before-the-list-is-marked-once-it-comes \
    {a message read before the list was, whose list then leaves the device out, stands marked (told as <Edited>) and its device goes from the devices} \
    {*}$::ul::common -body {
        set out {}
        ::ul::up
        foreach who {contact own} dev {5151 6161} {
            set jid [::ul::own $who]
            ::ul::lists $jid v2 [if {$who eq "own"} {c omemo device_id} else {list 4242}]
            if {$who eq "own"} { c omemo OwnListUnknown v2 }
            ::ul::live [::ul::says [::ul::device $jid $dev v2] v2 "from $who"]
            lappend out [lindex [::ul::rows] end]
            ::ul::settle
            lappend out [lindex [::ul::rows] end] [c omemo Row $jid $dev]
        }
        lappend out [::ul::keys unlisted/]
    } -result {{{from contact} 0- 0} {{from contact} 1unlisted 0} {} {{from own} 0- 1} {{from own} 1unlisted 1} {} {unlisted/juliet@capulet.lit/6161 unlisted/romeo@montague.lit/5151}}

foreach p {legacy v2} { foreach who {contact own} { foreach road {live archived} {
    test omemo-unlisted-$p-$who-$road-before-the-list-nothing-acts \
        "OMEMO $p, $who, $road: come before the list was read in this connection, as after every start, a correction and a retraction of a device the list then leaves out do not act either; its words are read and marked" \
        {*}$::ul::common -body {
            ::ul::up
            set jid [::ul::own $who]
            ::ul::lists $jid $p [if {$who eq "own"} {c omemo device_id} else {list 4242}]
            if {$who eq "own"} { c omemo OwnListUnknown $p }
            set h [::ul::device $jid 5151 $p]
            set one [::ul::says $h $p one]
            set id [xsearch $one -get @id]
            set all [list $one [::ul::says $h $p two] \
                [::ul::says $h $p three [list [j replace -ns urn:xmpp:message-correct:0 -id $id]]] \
                [::ul::says $h $p gone [list [j retract -ns urn:xmpp:message-retract:1 -id $id]]] \
                [::ul::says $h $p four [list [j ephemeral -ns urn:xmpp:ephemeral:0 -timer 60]]]]
            if {$road eq "live"} { foreach s $all { ::ul::live $s } } else { ::ul::archived {*}$all }
            ::ul::settle
            after 30 {set ::ul::go 1}
            vwait ::ul::go
            ::ul::settle
            list [lsort [::ul::rows]] [c omemo Row $jid 5151] [::ul::keys unlisted/] [c ephemeral timerOf $::ul::ROMEO]
        } -result [list [lsort [lmap t {one two three four} { list $t 1unlisted [expr {$who eq "own"}] }]] {} unlisted/[::ul::own $who]/5151 0]
}}}

foreach p {legacy v2} { foreach road {live archived} {
    test omemo-unlisted-$p-$road-before-the-list-a-listed-one-acts \
        "OMEMO $p, $road: a correction and a retraction come before the list was read, of a device the list then names, are done once it is in" \
        {*}$::ul::common -body {
            ::ul::up
            ::ul::lists $::ul::ROMEO $p {4242 5151}
            set h [::ul::device $::ul::ROMEO 5151 $p]
            set one [::ul::says $h $p one]
            set two [::ul::says $h $p two]
            set all [list $one $two \
                [::ul::says $h $p better [list [j replace -ns urn:xmpp:message-correct:0 -id [xsearch $one -get @id]]]] \
                [::ul::says $h $p gone [list [j retract -ns urn:xmpp:message-retract:1 -id [xsearch $two -get @id]]]]]
            if {$road eq "live"} { foreach s $all { ::ul::live $s } } else { ::ul::archived {*}$all }
            ::ul::settle
            after 30 {set ::ul::go 1}
            vwait ::ul::go
            ::ul::settle
            lmap m [dict get [c message messagestore get latest $::ul::ROMEO] messages] {
                if {[dict getdef $m content type ""] eq "omemo_session"} continue
                list [dict getdef $m content body {}] [dict getdef $m content type {}] [dict getdef $m untrusted_sender 0]
            }
        } -result {{better text 0} {{} {} 0}}
}}

test omemo-unlisted-a-long-run-of-an-archive-is-read {forty messages a phone wrote before it left its owner's list come in one page: every one is read} \
    {*}$::ul::common -body {
        ::ul::up
        ::ul::known $::ul::JBARE v2 [c omemo device_id]
        set h [::ul::device $::ul::JBARE 5151 v2]
        set all {}
        for {set i 0} {$i < 40} {incr i} { lappend all [::ul::says $h v2 "n$i"] }
        ::ul::archived {*}$all
        ::ul::settle
        set rows [c message messagestore rows $::ul::ROMEO]
        list [llength $rows] [llength [lmap r $rows { if {![string match n* [dict get $r body]]} continue; set r }]]
    } -result {40 40}

# ---- the limits --------------------------------------------------------------

foreach {how why} {
    error     "answers an error that passes"
    refused   "refuses it"
    nonode    "has no such node"
    nolist    "gives something that is no list"
    unusable  "names an id that is none"
    many      "names more devices than are read"
    silent    "does not answer"
} {
    test omemo-unlisted-not-without-a-list-$how "no message is opened as an unlisted device's while the list was not read again: the server $why" \
        {*}$::ul::common -body {
            set ::xmpp::client::omemo::UNLISTED_HOLD_MS 50
            ::ul::up
            ::ul::known $::ul::ROMEO v2 4242
            set node [::xmpp::client::omemo::devicesNode v2]
            switch -- $how {
                error { srv fail_read $node remote-server-timeout }
                refused { srv refuse_read $node service-unavailable }
                nonode { srv drop $::ul::ROMEO $node }
                nolist { srv put $::ul::ROMEO $node current [j other -ns urn:example:x] }
                unusable { srv put $::ul::ROMEO $node current [j devices -ns urn:xmpp:omemo:2 { j device -id 4242; j device -id none }] }
                many { ::ul::lists $::ul::ROMEO v2 [lseq 20000 .. 20200] }
                silent { srv mute $node }
            }
            ::ul::live [::ul::says [::ul::device $::ul::ROMEO 5151 v2] v2 hello]
            ::ul::settle
            after 80 {set ::ul::go 1}
            vwait ::ul::go
            ::ul::settle
            list [string match *hello* [::ul::rows]] [llength [::ul::rows]] [::ul::keys unlisted/] [c omemo Row $::ul::ROMEO 5151]
        } -result {0 1 {} {}}
}

foreach p {legacy v2} {
    test omemo-unlisted-$p-eight-a-jid "OMEMO $p: a ninth device off the list is not read from, live or archived, and spends no pre-key; forget_inactive makes room" \
        {*}$::ul::common -body {
            ::ul::up
            set jid $::ul::JBARE
            ::ul::known $jid $p [c omemo device_id]
            set out {}
            for {set i 1} {$i <= 9} {incr i} {
                set dev9($i) [::ul::device $jid [expr {7000 + $i}] $p]
                ::ul::[if {$i % 2} {string cat live} else {string cat archived}] [::ul::says $dev9($i) $p "from $i"]
                set [::ul::part listing info vars InboundListAt] {}
                ::ul::settle
            }
            set nine [lindex [::ul::rows] end 0]
            lappend out [llength [lsearch -all [::ul::rows] {*1unlisted*}]] $nine [llength [::ul::keys unlisted/]]
            c omemo forget_inactive -jid $jid
            lappend out [::ul::keys unlisted] [lindex [::ul::rows] 0 1]
            ::ul::live [::ul::says $dev9(9) $p again]
            set [::ul::part listing info vars InboundListAt] {}
            ::ul::settle
            lappend out [lindex [::ul::rows] end 0]
        } -result {8 {[OMEMO] Message from a device the sender does not list} 8 {} 1unlisted again}

    test omemo-unlisted-$p-one-pre-key-a-device "OMEMO $p: a second key exchange of a device off the list, on another of our pre-keys, is not taken; its first session reads on" \
        {*}$::ul::common -body {
            ::ul::up
            ::ul::known $::ul::ROMEO $p 4242
            set h [::ul::device $::ul::ROMEO 5151 $p]
            set first [::ul::says $h $p one]
            set later [::ul::says $h $p three]
            ::ul::live $first
            ::ul::settle
            set before [[c store] module_get [c account_id] omemo ratchet]
            $h forget_session $::ul::JBARE [c omemo device_id] $p
            set [::ul::part listing info vars InboundListAt] {}
            ::ul::live [::ul::says $h $p two]
            ::ul::settle
            set same [expr {[[c store] module_get [c account_id] omemo ratchet] eq $before}]
            ::ul::live $later
            ::ul::settle
            list $same [lmap r [::ul::rows] { lindex $r 0 }]
        } -result {1 {one {[OMEMO] Message from a device the sender does not list} three}}

    foreach {whose why} {
        other "pinned for another JID"
        same  "of another device of the same JID"
        ours  "our own"
        stray "an unlisted device's of another JID"
    } {
        test omemo-unlisted-$p-not-under-a-known-key-$whose "OMEMO $p: a message of a device off the list whose identity key is $why is not opened, and no pre-key is spent" \
            {*}$::ul::common -body {
                ::ul::up
                ::ul::known $::ul::ROMEO $p 4242
                set h [::ul::device $::ul::ROMEO 5151 $p]
                set row [dict create key [$h fingerprint] trust undecided new_key "" proven $p first_seen 1 last_active 1]
                switch -- $whose {
                    other { c omemo PutRow eve@x.lit 9 $row }
                    same  { c omemo PutRow $::ul::ROMEO 4242 $row }
                    ours  { mock_proc ::tacky_omemo_identity own_fingerprint args "return [$h fingerprint]" }
                    stray { dict set [::ul::part strays info vars Rows] eve@x.lit 9 [dict create key [$h fingerprint] profile $p] }
                }
                set before [[c store] module_get [c account_id] omemo ratchet]
                ::ul::live [::ul::says $h $p hello]
                ::ul::settle
                list [string match *hello* [::ul::rows]] [::ul::keys unlisted/] \
                    [expr {[[c store] module_get [c account_id] omemo ratchet] eq $before}]
            } -result {0 {} 1}
    }

    test omemo-unlisted-$p-a-message-changed-on-the-way-spends-nothing "OMEMO $p: a first message whose payload does not open leaves no device, no session and no spent pre-key" \
        {*}$::ul::common -body {
            ::ul::up
            ::ul::known $::ul::ROMEO $p 4242
            set s [::ul::spoilt [::ul::says [::ul::device $::ul::ROMEO 5151 $p] $p hello]]
            set before [[c store] module_get [c account_id] omemo ratchet]
            ::ul::live $s
            ::ul::settle
            list [lindex [::ul::rows] 0 0] [::ul::keys unlisted] \
                [expr {[[c store] module_get [c account_id] omemo ratchet] eq $before}]
        } -result {{[OMEMO] Message from a device the sender does not list} {} 1}
}

foreach p {legacy v2} {
    test omemo-unlisted-$p-nothing-goes-back "OMEMO $p: neither a run of messages of a device off the list, nor broken ones, nor a repeat has anything sent to it, a bundle of it asked for, or a heal begun" \
        {*}$::ul::common -body {
            ::ul::up
            ::ul::known $::ul::ROMEO $p 4242
            set h [::ul::device $::ul::ROMEO 5151 $p]
            c conn clear
            for {set i 0} {$i < 60} {incr i} { ::ul::live [set last [::ul::says $h $p n$i]] }
            ::ul::live $last
            ::ul::live [::ul::spoilt [::ul::says $h $p broken]]
            ::ul::settle
            list [llength [c message messagestore rows $::ul::ROMEO]] [llength [::ul::sent $::ul::ROMEO]] \
                [::ul::written 5151] [set [::ul::part healing info vars HealAt]]
        } -result {61 0 0 {}}
}

test omemo-unlisted-an-envelope-that-names-another-is-not-read {an OMEMO 2 envelope of a device off the list whose <from/> is another JID is refused, and nothing kept} \
    {*}$::ul::common -body {
        ::ul::up
        ::ul::known $::ul::ROMEO v2 4242
        ::ul::live [::ul::says [::ul::device $::ul::ROMEO 5151 v2] v2 hello {} {} eve@x.lit]
        ::ul::settle
        list [lindex [::ul::rows] 0 0] [::ul::keys unlisted]
    } -result {{[OMEMO] Message refused: written for another conversation} {}}

test omemo-unlisted-a-stranger-s-is-not-read {while strangers are kept out, one's message from a device off the list is not read, nor its list asked for} \
    {*}$::ul::common -body {
        ::ul::up
        ::ul::lists $::ul::ROMEO v2 4242
        tacky setting set -key messages_from_strangers -value 0
        c conn clear
        ::ul::live [::ul::says [::ul::device $::ul::ROMEO 5151 v2] v2 hello]
        ::ul::settle
        list [::ul::rows] [::ul::keys unlisted] [::ul::written romeo]
    } -result {{} {} 0}

test omemo-unlisted-the-budget-of-pre-keys-counts-a-live-one {a live message of a device off the list past its JID's budget of pre-keys is not opened, and its pre-key not spent} \
    {*}$::ul::common -body {
        ::ul::up
        ::ul::known $::ul::ROMEO v2 4242
        mock_rename ::tacky_omemo_alive KexBudget KexBudget.real
        mock_proc ::tacky_omemo_alive KexBudget jid { return 0 }
        set before [[c store] module_get [c account_id] omemo ratchet]
        try {
            ::ul::live [::ul::says [::ul::device $::ul::ROMEO 5151 v2] v2 hello]
            ::ul::settle
        } finally {
            mock_rename ::tacky_omemo_alive KexBudget {}
            mock_rename ::tacky_omemo_alive KexBudget.real KexBudget
        }
        list [lindex [::ul::rows] 0 0] [::ul::keys unlisted] \
            [expr {[[c store] module_get [c account_id] omemo ratchet] eq $before}]
    } -result {{[OMEMO] Message from a device the sender does not list} {} 1}

# ---- listed later ------------------------------------------------------------

foreach p {legacy v2} { foreach blind {1 0} {
    test omemo-unlisted-$p-listed-later-blind-$blind "OMEMO $p, blind trust $blind: a device off the list that the list names later is decided on as any new device, its session read on" \
        {*}$::ul::common -body {
            ::ul::up
            c omemo set_blind_trust -value $blind
            ::ul::known $::ul::ROMEO $p 4242
            set h [::ul::device $::ul::ROMEO 5151 $p]
            ::ul::live [::ul::says $h $p before]
            ::ul::settle

            ::ul::push $::ul::ROMEO $p {4242 5151}
            ::ul::live [::ul::says $h $p after]
            ::ul::settle
            list [::ul::rows] [c omemo trustOf $::ul::ROMEO 5151] [c omemo Usable $::ul::ROMEO 5151 0] [::ul::keys unlisted]
        } -result [if {$blind} {
            list {{before 0- 0} {after 0- 0}} undecided 1 {}
        } else {
            list {{before 1- 0} {after 1- 0}} undecided 0 {}
        }]
}}

test omemo-unlisted-the-other-version-s-list-counts \
    {a device that wrote under OMEMO 2 and is on no OMEMO 2 list is its owner's all the same once the 0.3 list names it} \
    {*}$::ul::common -body {
        ::ul::up
        ::ul::known $::ul::ROMEO v2 4242
        ::ul::live [::ul::says [::ul::device $::ul::ROMEO 5151 v2] v2 hello]
        ::ul::settle
        set was [::ul::rows]
        ::ul::known $::ul::ROMEO legacy {4242 5151}
        list $was [::ul::rows] [dict get [c omemo Row $::ul::ROMEO 5151] trust] [::ul::keys unlisted/]
    } -result {{{hello 1unlisted 0}} {{hello 0- 0}} undecided {}}

test omemo-unlisted-a-new-one-is-not-told-of-until-listed {<NewDevice> does not come for a device off the list, and comes once the list names it} \
    {*}$::ul::common -body {
        ::ul::up
        c omemo set_blind_trust -value 0
        ::ul::known $::ul::ROMEO v2 4242
        set ::_emitted {}
        ::ul::live [::ul::says [::ul::device $::ul::ROMEO 5151 v2] v2 before]
        ::ul::settle
        set out [llength [lsearch -all -inline $::_emitted {*<NewDevice>*5151*}]]
        ::ul::push $::ul::ROMEO v2 {4242 5151}
        lappend out [llength [lsearch -all -inline $::_emitted {*<NewDevice>*5151*}]]
    } -result {0 1}

# ---- nothing it says acts ----------------------------------------------------

# Elements a message may carry, each naming the message TARGET, and whether
# the message stays a line of the chat (as TEXT) without them.
set ::ul::acts {
    correction  1 {j replace -ns urn:xmpp:message-correct:0 -id TARGET}
    retraction  0 {j retract -ns urn:xmpp:message-retract:1 -id TARGET}
    reaction    0 {j reactions -ns urn:xmpp:reactions:0 -id TARGET { j reaction -body X }}
    pin         0 {j pin -ns https://ns.another.im/pin/0 -id TARGET}
    moderation  0 {j moderated -ns urn:xmpp:message-moderate:1 -id TARGET}
    receipt     1 {j received -ns urn:xmpp:receipts -id TARGET}
    displayed   1 {j displayed -ns urn:xmpp:chat-markers:0 -id TARGET}
    ask         1 {j request -ns urn:xmpp:receipts}
    markable    1 {j markable -ns urn:xmpp:chat-markers:0}
    propose     0 {j propose -ns urn:xmpp:jingle-message:0 -id call1 { j description -ns urn:xmpp:jingle:apps:rtp:1 -media audio }}
    invite      0 {j invite -ns urn:xmpp:call-invites:0 -id call2 { j external -uri https://meet.example.org/x }}
    room        1 {j x -ns jabber:x:conference -jid evil@rooms.lit}
    mucuser     1 {j x -ns http://jabber.org/protocol/muc#user { j invite -from eve@x.lit }}
    nick        1 {j nick -ns http://jabber.org/protocol/nick -body Eve}
    mention     1 {j reference -ns urn:xmpp:reference:0 -type mention -uri xmpp:juliet@capulet.lit -begin 0 -end 4}
    attach      1 {j attach-to -ns urn:xmpp:message-attaching:1 -id TARGET}
    p2pfile     1 {j jinglepub -ns urn:xmpp:jinglepub:1 -id s1 -from romeo@montague.lit/old}
    trust       0 {j trust-message -ns urn:xmpp:tm:1 -usage urn:xmpp:atm:1 -encryption urn:xmpp:omemo:2 { j key-owner -jid romeo@montague.lit { j trust -body AAAA } }}
    timer       1 {j ephemeral -ns urn:xmpp:ephemeral:0 -timer 60}
    unknown     1 {j zap -ns urn:example:zap -id TARGET}
}
# (A call's or a room's invitation stands in the clear beside a 0.3 message,
# where it is anybody's plain stanza and heard as one: not among these.)
foreach p {legacy v2} { foreach who {contact own} { foreach {act stays build} $::ul::acts {
    if {$p eq "legacy" && $act in {propose room}} continue
    test omemo-unlisted-$p-$who-$act-does-not-act \
        "OMEMO $p, $who: a <$act> of a device off the list, naming that device's own message, changes nothing, answers nothing and is told to nobody; [expr {$stays ? "its words are a marked line" : "no line of the chat"}]" \
        {*}$::ul::common -body {
            ::ul::up
            set jid [::ul::own $who]
            ::ul::known $::ul::ROMEO $p 4242
            ::ul::known $jid $p [if {$who eq "own"} {c omemo device_id} else {list 4242}]
            set h [::ul::device $jid 5151 $p]
            set target [::ul::says $h $p target]
            ::ul::live $target
            ::ul::settle
            set before [lindex [dict get [c message messagestore get latest $::ul::ROMEO] messages] 0]
            set timer [c ephemeral timerOf $::ul::ROMEO]
            set ::_emitted {}
            c conn clear
            set node [eval [string map [list TARGET [xsearch $target -get @id]] $build]]
            ::ul::live [::ul::says $h $p words [list $node]]
            ::ul::settle
            set after [lindex [dict get [c message messagestore get latest $::ul::ROMEO] messages] 0]
            # (What the read point does to the row before it is no act.)
            foreach k {remote_status} { if {$act ni {receipt displayed}} { dict unset before $k; dict unset after $k } }
            list [expr {$before eq $after}] [lrange [::ul::rows] 1 end] \
                [lsort -unique [lmap e $::_emitted {
                    if {[lindex $e 0] in {chatlist chats trace} || [lindex $e 1] in {<New> <Tail> <TrustList> <OwnRead>}} continue
                    lrange $e 0 1
                }]] \
                [llength [::ul::sent $::ul::ROMEO]] [llength [c message messagestore rows evil@rooms.lit]] \
                [expr {[c ephemeral timerOf $::ul::ROMEO] eq $timer}] [c nick get -jid $::ul::ROMEO]
        } -result [list 1 [if {$stays} {list [list words 1unlisted [expr {$who eq "own"}]]}] {} 0 0 1 [if {1} {}]]
}}}

test omemo-unlisted-bodiless-words-are-dropped {OMEMO 2: a message of a device off the list with no body leaves no row, live or archived} \
    {*}$::ul::common -body {
        ::ul::up
        ::ul::known $::ul::ROMEO v2 4242
        set h [::ul::device $::ul::ROMEO 5151 v2]
        ::ul::live [::ul::says $h v2 -]
        ::ul::settle
        ::ul::archived [::ul::says $h v2 - [list [j reactions -ns urn:xmpp:reactions:0 -id m9 { j reaction -body X }]]]
        ::ul::settle
        ::ul::rows
    } -result {}

test omemo-unlisted-a-reply-and-a-file-stay {what a device off the list wrote as an answer, or as a file, is shown as one, marked} \
    {*}$::ul::common -body {
        ::ul::up
        ::ul::known $::ul::ROMEO v2 4242
        set h [::ul::device $::ul::ROMEO 5151 v2]
        ::ul::live [::ul::says $h v2 one]
        ::ul::settle
        ::ul::live [::ul::says $h v2 two [list [j reply -ns urn:xmpp:reply:0 -to $::ul::ROMEO -id m1]]]
        set url https://up.example.org/a.bin
        ::ul::live [::ul::says $h v2 $url [list [j x -ns jabber:x:oob { j url -body $url }]]]
        ::ul::settle
        lmap m [dict get [c message messagestore get latest $::ul::ROMEO] messages] {
            list [dict get $m content type] [dict getdef $m reply_id ""] [dict getdef $m untrusted_reason -]
        }
    } -result {{text {} unlisted} {text m1 unlisted} {media {} unlisted}}

# What is no message: a call's fingerprint, a file's key, a signed item.
foreach known {0 1} { foreach p {legacy v2} {
    test omemo-unlisted-$p-opens-nothing-but-messages-known-$known \
        "OMEMO $p: a call's sealed fingerprint, a file's key and a sealed item of a device off the list do not open[expr {$known ? ", though its messages do" : ""}], not in the time before the list is in either" \
        {*}$::ul::common -body {
            ::ul::up
            ::ul::known $::ul::ROMEO $p 4242
            set h [::ul::device $::ul::ROMEO 5151 $p]
            if {$known} {
                ::ul::live [::ul::says $h $p hello]
                ::ul::settle
            }
            set out {}
            foreach round [if {$known} {list listed unread} else {list listed}] {
                if {$round eq "unread"} { set [::ul::part listing info vars Lists] {} }
                set el [lindex [xsearch [::ul::says $h $p secret] encrypted] 0]
                lappend out [dict get [c omemo decryptElement $el $::ul::ROMEO] status]
                if {$p eq "v2"} { lappend out [dict get [c omemo decrypt_content [lindex [xsearch [::ul::says $h $p s] encrypted] 0] $::ul::ROMEO] status] }
                set kt [::xmpp::client::omemo::encToNode [dict get [$h key_transport_encrypt $p [list $::ul::JBARE] 16] enc]]
                lappend out [dict get [c omemo openKeyTransport $kt $::ul::ROMEO] status]
            }
            list [lsort -unique $out] [c omemo Row $::ul::ROMEO 5151] [llength [::ul::keys unlisted/]]
        } -result [list {decrypt_error unlisted} {} $known]
}}

# ---- no sign of anything -----------------------------------------------------

test omemo-unlisted-is-no-sign-of-omemo {a contact whose list is empty is not taken to have OMEMO for a message of a device it does not name} \
    {*}$::ul::common -body {
        ::ul::up
        foreach p {legacy v2} { ::ul::known $::ul::ROMEO $p {} }
        set was [list [c omemo PeerSupport $::ul::ROMEO] [c omemo onV2 $::ul::ROMEO] [c omemo ChatState $::ul::ROMEO]]
        ::ul::live [::ul::says [::ul::device $::ul::ROMEO 5151 v2] v2 hello]
        ::ul::settle
        list [::ul::rows] [expr {$was eq [list [c omemo PeerSupport $::ul::ROMEO] [c omemo onV2 $::ul::ROMEO] [c omemo ChatState $::ul::ROMEO]]}]
    } -result {{{hello 1unlisted 0}} 1}

foreach p {legacy v2} {
    test omemo-unlisted-$p-its-bundle-makes-no-row "OMEMO $p: a Megolm device's binding that names a device off the list has its bundle asked for, which makes it no ordinary device" \
        {*}$::ul::common -body {
            ::ul::up
            ::ul::known $::ul::ROMEO $p 4242
            set h [::ul::device $::ul::ROMEO 5151 $p]
            ::ul::live [::ul::says $h $p one]
            ::ul::settle
            srv put $::ul::ROMEO [::xmpp::client::omemo::bundlesNode $p 5151] [expr {$p eq "v2" ? 5151 : "current"}] \
                [::xmpp::client::omemo::bundleToNode [$h bundle $p]]
            c omemo VoiceVouch $::ul::ROMEO 5151 some-bytes some-sig
            ::ul::settle
            list [expr {[::ul::written 5151] > 0}] [c omemo Row $::ul::ROMEO 5151] [::ul::keys unlisted/]
        } -result {1 {} unlisted/romeo@montague.lit/5151}
}

test omemo-unlisted-is-never-encrypted-to {a send to the contact and to our devices after messages of devices off the lists has no key for either} \
    {*}$::ul::common -body {
        ::ul::up
        set r [::ul::device $::ul::ROMEO 4242 v2]
        srv put $::ul::ROMEO [::xmpp::client::omemo::bundlesNode v2 4242] 4242 [::xmpp::client::omemo::bundleToNode [$r bundle v2]]
        ::ul::known $::ul::ROMEO v2 4242
        ::ul::known $::ul::JBARE v2 [c omemo device_id]
        ::ul::live [::ul::says [::ul::device $::ul::ROMEO 5151 v2] v2 hello]
        ::ul::live [::ul::says [::ul::device $::ul::JBARE 6161 v2] v2 mine]
        ::ul::settle
        c omemo set_enabled -jid $::ul::ROMEO -value 1
        c conn clear
        c message send -chat $::ul::ROMEO -body answer
        ::ul::settle
        set s [lindex [::ul::sent $::ul::ROMEO] 0]
        list [llength [::ul::rows]] [lsort [xsearch $s encrypted header keys key -gather @rid]] [::ul::written 5151] [::ul::written 6161]
    } -result {3 4242 0 0}

test omemo-unlisted-our-line-is-no-word-of-ours {a line in our name from a device our list does not name admits no stranger, silences no alert, reads nothing, and is not handed to another device} \
    {*}$::ul::common -body {
        ::ul::up
        ::ul::known $::ul::JBARE v2 [c omemo device_id]
        set ::ul::else 0
        c bus subscribe ::ul::t message:<Elsewhere> {apply {args { incr ::ul::else }}}
        set h [::ul::device $::ul::JBARE 5151 v2]
        ::ul::live [::ul::says $h v2 hello]
        ::ul::settle
        set st [list c message messagestore]
        set read [dict get [{*}$st ownRead $::ul::ROMEO] read_ts]
        set out [list [llength [::ul::rows]] [{*}$st hasOwn $::ul::ROMEO] [{*}$st wentOut $::ul::ROMEO] [{*}$st ownChats] \
            $::ul::else [{*}$st transferLookup $::ul::ROMEO sid-1 "" ""]]
        # The same once our list names the device.
        ::ul::push $::ul::JBARE v2 [list [c omemo device_id] 5151]
        ::ul::live [::ul::says $h v2 again]
        ::ul::settle
        lappend out [{*}$st hasOwn $::ul::ROMEO] $::ul::else $read [expr {[dict get [{*}$st ownRead $::ul::ROMEO] read_ts] > 0}]
    } -result {1 0 0 {} 0 {} 1 1 0 1}

test omemo-unlisted-the-alert-says-so {the message a notification is made of has the mark} \
    {*}$::ul::common -body {
        ::ul::up
        ::ul::known $::ul::ROMEO v2 4242
        set ::_emitted {}
        ::ul::live [::ul::says [::ul::device $::ul::ROMEO 5151 v2] v2 hello]
        ::ul::settle
        lmap e $::_emitted {
            if {[lindex $e 0] ne "message" || [lindex $e 1] ne "<New>"} continue
            set m [dict get [lrange $e 2 end] -message]
            list [dict getdef $m untrusted_sender 0] [dict getdef $m untrusted_reason -]
        }
    } -result {{1 unlisted}}

# ---- the store ---------------------------------------------------------------

foreach p {legacy v2} {
    test omemo-unlisted-$p-is-kept "OMEMO $p: read from the store again (a restart, a commit undone), a device off the list is still that, and its session reads on; a message of it out of order opens" \
        {*}$::ul::common -body {
            ::ul::up
            ::ul::known $::ul::ROMEO $p 4242
            set h [::ul::device $::ul::ROMEO 5151 $p]
            foreach t {one two three} { set msg_$t [::ul::says $h $p $t] }
            ::ul::live $msg_one
            ::ul::settle
            c omemo OnRolledBack
            ::ul::live $msg_three
            ::ul::live $msg_two
            ::ul::live $msg_two
            ::ul::settle
            list [::ul::rows] [c omemo Row $::ul::ROMEO 5151]
        } -result {{{one 1unlisted 0} {three 1unlisted 0} {two 1unlisted 0}} {}}
}

test omemo-unlisted-a-store-that-fails-keeps-nothing {the store refusing what a first message of a device off the list moved leaves no device and gives the pre-key back; the message sent again is read} \
    {*}$::ul::common -body {
        ::ul::up
        ::ul::known $::ul::ROMEO v2 4242
        set s [::ul::says [::ul::device $::ul::ROMEO 5151 v2] v2 hello]
        set ids [tacky::omemo::ratchet store bundle [c omemo RatchetStore] -profile v2]
        mock_rename ::tacky_omemo_strays KeepOps KeepOps.real
        mock_proc ::tacky_omemo_strays KeepOps args { return {{nonsense}} }
        try {
            set d [c omemo UnlistedOpen $::ul::ROMEO [::xmpp::client::omemo::encFromNode [lindex [xsearch $s encrypted] 0] [c omemo device_id]] \
                [dict get [c omemo OurKey [::xmpp::client::omemo::encFromNode [lindex [xsearch $s encrypted] 0] [c omemo device_id]]] data] \
                1 [dict create status ok] 0 0 1 new]
        } on error {- opts} { set code [dict get $opts -errorcode] }
        mock_rename ::tacky_omemo_strays KeepOps {}
        mock_rename ::tacky_omemo_strays KeepOps.real KeepOps
        set same [expr {[tacky::omemo::ratchet store bundle [c omemo RatchetStore] -profile v2] eq $ids}]
        ::ul::live $s
        ::ul::settle
        list $code $same [::ul::rows]
    } -result {{TACKY_OMEMO STORAGE} 1 {{hello 1unlisted 0}}}

test omemo-unlisted-goes-with-the-identity {a new identity keeps none of the devices off the lists: their sessions were the old one's} \
    {*}$::ul::common -body {
        ::ul::up
        ::ul::known $::ul::ROMEO v2 4242
        ::ul::live [::ul::says [::ul::device $::ul::ROMEO 5151 v2] v2 hello]
        ::ul::settle
        c omemo RenewIdentity {} {}
        list [::ul::keys unlisted] [c omemo UnlistedOf $::ul::ROMEO 5151] [::ul::rows]
    } -result {{} {} {{hello 1unlisted 0}}}

# ---- before a list has named the device -------------------------------------

proc ::ul::pause {{ms 30}} { after $ms {set ::ul::go 1}; vwait ::ul::go; ::ul::settle }
# The process ended and began again: only what the store has is left.
proc ::ul::restart {} {
    c omemo OnRolledBack
    set [::ul::part strays info vars Fresh] {}
}
# $jid's $p list comes, naming $devs.
proc ::ul::arrives {jid p devs} {
    ::ul::lists $jid $p $devs
    ::ul::part listing ApplyDevicelist $jid $p $devs 1
    pause
}
proc ::ul::fps {} { lmap r [c message messagestore rows $::ul::ROMEO] { string range [dict get $r sender_fp] 0 7 } }
proc ::ul::told {event} { llength [lsearch -all -inline $::_emitted "message $event *"] }
# $stanza as a sealed signal goes: with no body beside the ciphertext.
proc ::ul::bare {stanza} {
    dict set stanza children [lmap k [dict get $stanza children] { if {[dict get $k tag] eq "body"} continue; set k }]
}

foreach p {legacy v2} {
    test omemo-unlisted-$p-marked-from-the-start "OMEMO $p: a line read before the list has its mark in the store at once, the host is told nothing of it, and a list that names the device takes it back" \
        {*}$::ul::common -body {
            ::ul::up
            srv mute [::xmpp::client::omemo::devicesNode $p]
            ::ul::live [::ul::says [::ul::device $::ul::ROMEO 5151 $p] $p hello]
            ::ul::settle
            set out [list [::ul::rows] [lsearch -inline [::ul::fps] claimed:*] [c omemo PeerSupport $::ul::ROMEO]]
            set ::_emitted {}
            ::ul::arrives $::ul::ROMEO $p 5151
            lappend out [::ul::rows] [llength [lsearch -all -inline [::ul::fps] claimed:*]] [::ul::told <Edited>] [c omemo PeerSupport $::ul::ROMEO]
        } -result {{{hello 0- 0}} claimed: unknown {{hello 0- 0}} 0 0 yes}
}

foreach {named rows} {
    0 {{one 1unlisted 0} {changed 1unlisted 0}}
    1 {{changed 0- 0}}
} {
    test omemo-unlisted-a-restart-before-the-list-named-$named "the program ends before the list comes: the line is marked after it, a correction waits, and the list (naming the device: $named) decides both" \
        {*}$::ul::common -body {
            ::ul::up
            set ::xmpp::client::omemo::UNLISTED_HOLD_MS 20
            set node [::xmpp::client::omemo::devicesNode v2]
            srv mute $node
            set h [::ul::device $::ul::ROMEO 5151 v2]
            set one [::ul::says $h v2 one]
            ::ul::live $one
            ::ul::settle
            ::ul::restart
            set out [list [::ul::rows]]
            ::ul::live [::ul::says $h v2 changed [list [j replace -ns urn:xmpp:message-correct:0 -id [xsearch $one -get @id]]]]
            ::ul::arrives $::ul::ROMEO v2 [if {$named} {string cat {4242 5151}} else {string cat 4242}]
            set ::xmpp::client::omemo::UNLISTED_HOLD_MS 10000
            lappend out [::ul::rows]
        } -result [list {{one 1unlisted 0}} $rows]
}

foreach road {live archived} { foreach who {contact own} {
    test omemo-unlisted-$who-$road-an-address-in-another-case "$who, $road: a line that came before the list from an address written in another case is marked as any" \
        {*}$::ul::common -body {
            ::ul::up
            set jid [::ul::own $who]
            ::ul::lists $jid v2 [if {$who eq "own"} {c omemo device_id} else {list 4242}]
            if {$who eq "own"} { c omemo OwnListUnknown v2 }
            set s [::ul::says [::ul::device $jid 5151 v2] v2 hello]
            dict set s attrs from [if {$who eq "own"} {string cat Juliet@Capulet.lit/old} else {string cat Romeo@Montague.lit/old}]
            ::ul::$road $s
            ::ul::settle
            if {$who eq "own"} { c omemo FetchDevicelist $jid v2 }
            ::ul::pause
            list [lrange [lindex [::ul::rows] 0] 0 1] [c omemo Row $jid 5151]
        } -result {{hello 1unlisted} {}}
}}

foreach how {nonode unusable} {
    test omemo-unlisted-no-list-is-no-proof-$how "the answer ($how) is no list: the device is not forgotten, its lines keep the mark in the store and act no more than before, and a list decides later" \
        {*}$::ul::common -body {
            ::ul::up
            set node [::xmpp::client::omemo::devicesNode v2]
            set h [::ul::device $::ul::ROMEO 5151 v2]
            set ::_emitted {}
            if {$how eq "unusable"} {
                srv put $::ul::ROMEO $node current [j devices -ns urn:xmpp:omemo:2 { j device -id 4242; j device -id none }]
            }
            set one [::ul::says $h v2 one]
            ::ul::live $one
            ::ul::settle
            ::ul::live [::ul::says $h v2 changed [list [j replace -ns urn:xmpp:message-correct:0 -id [xsearch $one -get @id]]]]
            ::ul::pause
            set out [list [::ul::fps] [expr {[c omemo Row $::ul::ROMEO 5151] ne ""}] [lindex [::ul::rows] 0 0] [::ul::told <Removed>]]
            ::ul::known $::ul::ROMEO v2 4242
            ::ul::pause
            lappend out [::ul::rows] [c omemo Row $::ul::ROMEO 5151]
        } -match glob -result {{claimed: *} 1 one 0 {{one 1unlisted 0} {changed 1unlisted 0}} {}}
}

test omemo-unlisted-two-keys-under-one-id {two keys under one device id before the list, blind trust taking the second: the lines of both are marked} \
    {*}$::ul::common -body {
        ::ul::up
        ::ul::lists $::ul::ROMEO v2 4242
        ::ul::live [::ul::says [::ul::device $::ul::ROMEO 5151 v2] v2 first]
        ::ul::live [::ul::says [::ul::device $::ul::ROMEO 5151 v2] v2 second]
        ::ul::pause
        ::ul::rows
    } -result {{first 1unlisted 0} {second 1unlisted 0}}

test omemo-unlisted-one-version-s-list-withheld {made known under 0.3, whose list never comes, and left out by the OMEMO 2 list: what it writes under OMEMO 2 is marked and does not act, and its 0.3 line is marked with it} \
    {*}$::ul::common -body {
        ::ul::up
        srv mute [::xmpp::client::omemo::devicesNode legacy]
        ::ul::known $::ul::ROMEO v2 4242
        set h [::ul::device $::ul::ROMEO 5151 legacy]
        ::ul::learn $h v2
        ::ul::live [::ul::says $h legacy zero]
        ::ul::settle
        set one [::ul::says $h v2 one]
        c conn clear
        ::ul::live $one
        ::ul::live [::ul::says $h v2 changed [list [j replace -ns urn:xmpp:message-correct:0 -id [xsearch $one -get @id]]]]
        ::ul::pause
        list [::ul::rows] [llength [::ul::sent $::ul::ROMEO]]
    } -result {{{zero 1unlisted 0} {one 1unlisted 0} {changed 1unlisted 0}} 0}

test omemo-unlisted-the-0-3-list-comes-second {a 0.3 device the OMEMO 2 list, in first, does not have: nothing is told or lost before the 0.3 list names it} \
    {*}$::ul::common -body {
        ::ul::up
        set ::xmpp::client::omemo::UNLISTED_HOLD_MS 20
        set node [::xmpp::client::omemo::devicesNode legacy]
        srv mute $node
        set h [::ul::device $::ul::ROMEO 5151 legacy]
        set one [::ul::says $h legacy one]
        ::ul::live $one
        ::ul::live [::ul::says $h legacy better [list [j replace -ns urn:xmpp:message-correct:0 -id [xsearch $one -get @id]]]]
        ::ul::known $::ul::ROMEO v2 4242
        # (The correction may stand as one that waits by now.)
        set out [list [lsearch -all -inline -not -index 0 [::ul::rows] *Waiting*]]
        ::ul::arrives $::ul::ROMEO legacy 5151
        set ::xmpp::client::omemo::UNLISTED_HOLD_MS 10000
        lappend out [::ul::rows] [lsearch -inline [::ul::fps] claimed:*]
    } -result {{{one 0- 0}} {{better 0- 0}} {}}

test omemo-unlisted-not-handed-over-before-the-list {a line whose device may yet be left out is not handed to another device of ours} \
    {*}$::ul::common -body {
        ::ul::up
        srv mute [::xmpp::client::omemo::devicesNode v2]
        set s [::ul::says [::ul::device $::ul::ROMEO 5151 v2] v2 hello]
        ::ul::live $s
        ::ul::settle
        c message messagestore transferLookup $::ul::ROMEO [xsearch $s stanza-id -get @id] "" $::ul::ROMEO
    } -result {}

test omemo-unlisted-a-mark-not-taken-back-stays {the store fails as the marks go: the store keeps them, the host is not shown one, the device is listed, and the next list takes them back} \
    {*}$::ul::common -body {
        ::ul::up
        ::ul::lists $::ul::ROMEO v2 5151
        mock_rename ::tacky_message UnlistedLines UnlistedLines.real
        mock_proc ::tacky_message UnlistedLines args { error "disk is full" }
        try {
            ::ul::live [::ul::says [::ul::device $::ul::ROMEO 5151 v2] v2 hello]
            ::ul::pause
        } finally {
            mock_rename ::tacky_message UnlistedLines {}
            mock_rename ::tacky_message UnlistedLines.real UnlistedLines
        }
        set out [list [::ul::rows] [lindex [::ul::fps] 0] [dict exists [c omemo Row $::ul::ROMEO 5151] early]]
        ::ul::arrives $::ul::ROMEO v2 5151
        lappend out [::ul::rows] [c omemo Row $::ul::ROMEO 5151]
        lreplace $out end end [dict exists [lindex $out end] marks]
    } -result {{{hello 0- 0}} claimed: 0 {{hello 0- 0}} 0}

foreach road {live archived} {
    test omemo-unlisted-$road-a-timer-counts-once-listed "$road: the timer of words that came before the list sets the chat's once the list names their device" \
        {*}$::ul::common -body {
            ::ul::up
            set node [::xmpp::client::omemo::devicesNode v2]
            srv mute $node
            ::ul::$road [::ul::says [::ul::device $::ul::ROMEO 5151 v2] v2 hello [list [j ephemeral -ns urn:xmpp:ephemeral:0 -timer 60]]]
            ::ul::settle
            set out [list [::ul::rows] [c ephemeral timerOf $::ul::ROMEO]]
            ::ul::arrives $::ul::ROMEO v2 5151
            lappend out [c ephemeral timerOf $::ul::ROMEO]
        } -result {{{hello 0- 0}} 0 60}
}

# Sealed signals: no body beside the ciphertext, so nothing to show while they
# wait. Each: its element, and what shows that it was done.
foreach {sig el seen} {
    reaction {j reactions -ns urn:xmpp:reactions:0 -id TARGET { j reaction -body \U1F44D }} {string match *\U1F44D* [c message messagestore get latest $::ul::ROMEO]}
    retraction {j retract -ns urn:xmpp:message-retract:1 -id TARGET} {expr {"one" ni [lmap r [::ul::rows] { lindex $r 0 }]}}
    trust {j trust-message -ns urn:xmpp:tm:1 -usage urn:xmpp:atm:1 -encryption urn:xmpp:omemo:2 { j key-owner -jid romeo@montague.lit { j trust -body AAAA } }} {expr {$::ul::atm > 0}}
} { foreach road {live archived} { foreach named {1 0} {
    test omemo-unlisted-a-sealed-$sig-$road-named-$named "OMEMO 2, $road: a $sig with no body come before the list shows nothing while it waits, and is done where the list names its device ($named)" \
        {*}$::ul::common -body {
            ::ul::up
            set ::ul::atm 0
            mock_rename ::tacky_omemo AtmReceived AtmReceived.real
            mock_proc ::tacky_omemo AtmReceived args { incr ::ul::atm }
            try {
                set node [::xmpp::client::omemo::devicesNode v2]
                srv mute $node
                set h [::ul::device $::ul::ROMEO 5151 v2]
                set one [::ul::says $h v2 one]
                set s [::ul::bare [::ul::says $h v2 - [list [eval [string map [list TARGET [xsearch $one -get @id]] $el]]]]]
                set ::xmpp::client::omemo::UNLISTED_HOLD_MS 20
                ::ul::$road $one
                set ::_emitted {}
                ::ul::$road $s
                ::ul::pause 60
                set out [list [::ul::rows] [eval $seen] [::ul::told <New>]]
                ::ul::arrives $::ul::ROMEO v2 [expr {$named ? 5151 : 4242}]
                lappend out [eval $seen] [::ul::told <Removed>] [dict size [c message KeyWaitTable]]
            } finally {
                mock_rename ::tacky_omemo AtmReceived {}
                mock_rename ::tacky_omemo AtmReceived.real AtmReceived
                set ::xmpp::client::omemo::UNLISTED_HOLD_MS 10000
            }
        } -result [list {{one 0- 0}} 0 0 $named 0 0]
}}}

test omemo-unlisted-a-long-page-of-a-listed-one {130 messages with markup of a device the list names, come before it: every one is read, none waits} \
    {*}$::ul::common -body {
        ::ul::up
        ::ul::lists $::ul::ROMEO v2 5151
        set h [::ul::device $::ul::ROMEO 5151 v2]
        set all {}
        for {set i 0} {$i < 130} {incr i} {
            lappend all [::ul::says $h v2 "n$i" [list [j markup -ns urn:xmpp:markup:0 { j span -start 0 -end 1 { j emphasis } }] \
                [j nick -ns http://jabber.org/protocol/nick -body Romeo]]]
        }
        ::ul::archived {*}$all
        set waits [dict size [c message KeyWaitTable]]
        ::ul::pause
        list $waits [llength [lmap r [c message messagestore rows $::ul::ROMEO] { if {![string match n* [dict get $r body]]} continue; set r }]]
    } -result {0 130}

test omemo-unlisted-more-than-may-wait-is-read-as-ever {corrections past the places to wait, of a device the list then names: every one is done, none refused} \
    {*}$::ul::common -body {
        ::ul::up
        ::ul::lists $::ul::ROMEO v2 5151
        set h [::ul::device $::ul::ROMEO 5151 v2]
        set all {}
        for {set i 0} {$i < 6} {incr i} {
            lappend all [set s [::ul::says $h v2 "n$i"]]
            lappend all [::ul::says $h v2 "better$i" [list [j replace -ns urn:xmpp:message-correct:0 -id [xsearch $s -get @id]]]]
        }
        set was $::tacky_message::KeyWaitPerUnlisted
        set ::tacky_message::KeyWaitPerUnlisted 2
        try {
            ::ul::archived {*}$all
            set waits [dict size [c message KeyWaitTable]]
            ::ul::pause
        } finally { set ::tacky_message::KeyWaitPerUnlisted $was }
        list $waits [lmap r [::ul::rows] { lrange $r 0 1 }]
    } -result {2 {{better0 0-} {better1 0-} {better2 0-} {better3 0-} {better4 0-} {better5 0-}}}

test omemo-unlisted-places-of-their-own {what waits for a list takes no place of what waits for a key, nor all of another JID's} \
    {*}$::ul::common -body {
        ::ul::up
        foreach who {a@evil.lit b@evil.lit} {
            for {set i 0} {$i < 130} {incr i} {
                if {[c message KeyWaitRoom $who [j message -id x$i] unlisted]} {
                    c message KeepKeyWait $who x$i [dict create jid $who reads 0 pool unlisted]
                }
            }
        }
        list [dict size [c message KeyWaitTable]] [c message KeyWaitRoom $::ul::ROMEO [j message -id q1] unlisted] \
            [c message KeyWaitRoom $::ul::ROMEO [j message -id q1]]
    } -result {200 1 1}

# ---- a device seen before ----------------------------------------------------

foreach p {legacy v2} { foreach who {contact own} {
    test omemo-unlisted-$p-$who-a-seen-device-that-left "OMEMO $p, $who: what a device seen before writes once the list leaves it out is marked, and acts as ever; what it wrote before is not, nor anything once it is listed again" \
        {*}$::ul::common -body {
            ::ul::up
            set jid [::ul::own $who]
            set rest [if {$who eq "own"} {c omemo device_id} else {string cat 4242}]
            ::ul::known $jid $p [list $rest 5151]
            set h [::ul::device $jid 5151 $p]
            ::ul::live [::ul::says $h $p before]
            ::ul::push $jid $p $rest
            ::ul::known $jid $p $rest
            set s [::ul::says $h $p after]
            ::ul::live $s
            ::ul::pause
            set mid [lmap r [::ul::rows] { lrange $r 0 1 }]
            ::ul::live [::ul::says $h $p changed [list [j replace -ns urn:xmpp:message-correct:0 -id [xsearch $s -get @id]]]]
            ::ul::pause
            ::ul::known $jid $p [list $rest 5151]
            ::ul::live [::ul::says $h $p again]
            ::ul::pause
            list $mid [lmap r [::ul::rows] { lrange $r 0 1 }]
        } -result {{{before 0-} {after 1unlisted}} {{before 0-} {changed 0-} {again 0-}}}
}}

foreach {named reason} {0 1unlisted 1 0-} {
    test omemo-unlisted-a-seen-device-before-the-list-named-$named "after a connect: what a device seen before wrote is read before the list, which then says (names it: $named) whether the line is marked; the older lines stay" \
        {*}$::ul::common -body {
            ::ul::up
            ::ul::known $::ul::ROMEO v2 {4242 5151}
            set h [::ul::device $::ul::ROMEO 5151 v2]
            ::ul::live [::ul::says $h v2 before]
            ::ul::settle
            set [::ul::part listing info vars Lists] [dict remove [set [::ul::part listing info vars Lists]] [list $::ul::ROMEO v2]]
            ::ul::archived [::ul::says $h v2 after]
            set out [list [lsort [::ul::rows]]]
            ::ul::known $::ul::ROMEO v2 [if {$named} {string cat {4242 5151}} else {string cat 4242}]
            lappend out [lsort [::ul::rows]]
        } -result [list {{after 0- 0} {before 0- 0}} [list [list after $reason 0] {before 0- 0}]]
}

# ---- what the second look found ----------------------------------------------

# What this connection knows of $jid's $p list forgotten: as after a connect.
proc ::ul::unknown {jid p} {
    set v [::ul::part listing info vars Lists]
    set $v [dict remove [set $v] [list $jid $p]]
}

foreach restart {0 1} {
    test omemo-unlisted-a-timer-off-counts-once-listed-$restart "words that say the timer is off, come before the list, turn it off once the list names their device (a restart between: $restart)" \
        {*}$::ul::common -body {
            ::ul::up
            ::ul::known $::ul::ROMEO v2 4242
            ::ul::live [::ul::says [::ul::device $::ul::ROMEO 4242 v2] v2 on [list [j ephemeral -ns urn:xmpp:ephemeral:0 -timer 60]]]
            ::ul::settle
            set out [c ephemeral timerOf $::ul::ROMEO]
            ::ul::unknown $::ul::ROMEO v2
            srv mute [::xmpp::client::omemo::devicesNode v2]
            ::ul::live [::ul::says [::ul::device $::ul::ROMEO 5151 v2] v2 off [list [j ephemeral -ns urn:xmpp:ephemeral:0 -timer 0]]]
            ::ul::settle
            lappend out [c ephemeral timerOf $::ul::ROMEO]
            if {$restart} ::ul::restart
            ::ul::arrives $::ul::ROMEO v2 {4242 5151}
            lappend out [c ephemeral timerOf $::ul::ROMEO] [dict size [[c store] module_prefix [c account_id] ephemeral late:]]
        } -result {60 60 0 0}
}

foreach p {legacy v2} {
    test omemo-unlisted-$p-a-call-does-not-wait "OMEMO $p: a call proposed or an invitation come before the list does not wait for it, whatever stands for its words; a reaction beside it does" -body {
        set calls {}
        foreach ns {urn:xmpp:jingle-message:0 urn:xmpp:call-invites:0} {
            set el [j propose -ns $ns -id x]
            set words [list [j fallback -ns urn:xmpp:fallback:0 -for $ns] [j body -ns jabber:client -body call]]
            lappend calls [::xmpp::client::omemo::unlistedWaits [list $el]] \
                [::xmpp::client::omemo::unlistedWaits [list $el {*}$words]] \
                [::xmpp::client::omemo::unlistedWaits [list $el [j reactions -ns urn:xmpp:reactions:0 -id y]]]
        }
        set calls
    } -result {0 0 1 0 0 1}
}

foreach {named rings} {none 1 out 0} {
    test omemo-unlisted-a-call-rings-before-the-list-$named "a call proposed under OMEMO 2 by a device no list has named: told at once while the list is not read, not once a whole list leaves the device out ($named)" \
        {*}$::ul::common -body {
            ::ul::up
            if {$named eq "none"} { srv mute [::xmpp::client::omemo::devicesNode v2] } else { ::ul::known $::ul::ROMEO v2 4242 }
            set h [::ul::device $::ul::ROMEO 5151 v2]
            set ::_emitted {}
            ::ul::live [::ul::bare [::ul::says $h v2 - [list [j propose -ns urn:xmpp:jingle-message:0 -id call1 {
                j description -ns urn:xmpp:jingle:apps:rtp:1 -media audio
            }]]]]
            ::ul::settle
            list [expr {[llength [lsearch -all -inline -glob $::_emitted *call1*]] > 0}] [dict size [c message KeyWaitTable]]
        } -result [list $rings 0]
}

foreach road {live archived} {
    test omemo-unlisted-$road-what-acts-waits-two-minutes "$road: a reaction of a new device whose list is never answered is done after two minutes, not a day; a message that cannot be read waits on" \
        {*}$::ul::common -body {
            ::ul::up
            set ::xmpp::client::omemo::UNLISTED_HOLD_MS 20
            srv mute [::xmpp::client::omemo::devicesNode v2]
            set h [::ul::device $::ul::ROMEO 5151 v2]
            set one [::ul::says $h v2 one]
            ::ul::$road $one
            ::ul::$road [::ul::bare [::ul::says $h v2 - [list [j reactions -ns urn:xmpp:reactions:0 -id [xsearch $one -get @id] { j reaction -body \U1F44D }]]]]
            ::ul::pause 60
            c message KeepKeyWait $::ul::ROMEO other [dict create jid $::ul::ROMEO reads 0 pool unlisted]
            set seen {string match *\U1F44D* [c message messagestore get latest $::ul::ROMEO]}
            c message ReadKeyWaits
            set out [eval $seen]
            set w [dict create since [expr {[tacky::clock seconds] - 100000}] acts 1]
            set now [tacky::clock seconds]
            # (From the connect on, not from when it came.)
            lappend out [expr {[c message KeyWaitActs $w ${now}000] > 100}] [c message KeyWaitActs [dict remove $w acts] ${now}000]
            set was $::tacky_message::KeyWaitActsS
            set ::tacky_message::KeyWaitActsS 0
            try { c message ReadKeyWaits; ::ul::settle } finally {
                set ::tacky_message::KeyWaitActsS $was
                set ::xmpp::client::omemo::UNLISTED_HOLD_MS 10000
            }
            lappend out [eval $seen]
        } -result {0 1 86400 1}
}

test omemo-unlisted-two-keys-without-blind-trust {two keys under one device id before the list, blind trust off: the device the list leaves out is none, does not act, and its lines have the mark} \
    {*}$::ul::common -body {
        ::ul::up
        c omemo set_blind_trust -value 0
        ::ul::lists $::ul::ROMEO v2 4242
        srv mute [::xmpp::client::omemo::devicesNode v2]
        set h [::ul::device $::ul::ROMEO 5151 v2]
        set one [::ul::says $h v2 one]
        ::ul::live $one
        ::ul::live [::ul::says [::ul::device $::ul::ROMEO 5151 v2] v2 other]
        ::ul::settle
        set out [c omemo trustOf $::ul::ROMEO 5151]
        ::ul::arrives $::ul::ROMEO v2 4242
        ::ul::live [::ul::says $h v2 changed [list [j replace -ns urn:xmpp:message-correct:0 -id [xsearch $one -get @id]]]]
        ::ul::pause
        lappend out [c omemo trustOf $::ul::ROMEO 5151] {*}[lsearch -all -inline -index 0 -regexp [::ul::rows] {^(one|changed)$}]
    } -result {compromised {} {one 1unlisted 0} {changed 1unlisted 0}}

foreach {named mark} {0 1unlisted 1 0-} {
    test omemo-unlisted-a-line-opened-in-place-named-$named "a seen device's line kept sealed by the catch-up's peek and opened in place before the list is in is marked in the store at once, and the list (naming the device: $named) decides" \
        {*}$::ul::common -body {
            ::ul::up
            ::ul::known $::ul::ROMEO v2 {4242 5151}
            set h [::ul::device $::ul::ROMEO 5151 v2]
            ::ul::live [::ul::says $h v2 before]
            ::ul::settle
            ::ul::unknown $::ul::ROMEO v2
            set s [::ul::says $h v2 after]
            mock_rename ::tacky_omemo_unwrap PeekRefuses PeekRefuses.real
            mock_proc ::tacky_omemo_unwrap PeekRefuses args { return gap }
            mock_rename ::tacky_message DecryptPhase DecryptPhase.real
            mock_proc ::tacky_message DecryptPhase {} { return peek }
            try { ::ul::archived $s } finally {
                mock_rename ::tacky_omemo_unwrap PeekRefuses {}
                mock_rename ::tacky_omemo_unwrap PeekRefuses.real PeekRefuses
                mock_rename ::tacky_message DecryptPhase {}
                mock_rename ::tacky_message DecryptPhase.real DecryptPhase
            }
            c message SettleSealed 1
            set out [list [lsort [::ul::rows]] [llength [lsearch -all [::ul::fps] claimed:]]]
            ::ul::known $::ul::ROMEO v2 [if {$named} {string cat {4242 5151}} else {string cat 4242}]
            ::ul::pause
            lappend out [lsort [::ul::rows]]
        } -result [list {{after 0- 0} {before 0- 0}} 1 [list [list after $mark 0] {before 0- 0}]]
}

foreach p {legacy v2} { foreach who {contact own} { foreach restart {0 1} {
    test omemo-unlisted-$p-$who-a-list-written-over-leaves-no-trace-$restart "OMEMO $p, $who: a device left off its list for a moment and named again: what it wrote meanwhile loses its mark (a restart between: $restart)" \
        {*}$::ul::common -body {
            ::ul::up
            set jid [::ul::own $who]
            set rest [if {$who eq "own"} {c omemo device_id} else {string cat 4242}]
            ::ul::known $jid $p [list $rest 5151]
            set h [::ul::device $jid 5151 $p]
            ::ul::live [::ul::says $h $p before]
            ::ul::push $jid $p $rest
            ::ul::known $jid $p $rest
            ::ul::live [::ul::says $h $p meanwhile]
            ::ul::pause
            set out [list [lmap r [::ul::rows] { lindex $r 1 }]]
            if {$restart} { ::ul::restart; ::ul::unknown $jid $p; lappend out [lindex [::ul::rows] end 1] }
            ::ul::known $jid $p [list $rest 5151]
            ::ul::pause
            lappend out [lmap r [::ul::rows] { lindex $r 1 }] [llength [lsearch -all [::ul::fps] claimed:]] \
                [dict exists [c omemo Row $jid 5151] marks]
        } -result [list {0- 1unlisted} {*}[if {$restart} {list 1unlisted}] {0- 0-} 0 0]
}}}

test omemo-unlisted-a-seen-device-s-own-line-is-our-word {before our list is in a line of a device of ours seen before counts as written by us, to the stranger rule and the like, though it is marked} \
    {*}$::ul::common -body {
        ::ul::up
        ::ul::known $::ul::JBARE legacy [list [c omemo device_id] 6161]
        set h [::ul::device $::ul::JBARE 6161 legacy]
        set first [::ul::says $h legacy first]
        dict set first attrs to tybalt@capulet.lit
        ::ul::live $first
        ::ul::settle
        set out [c message messagestore hasOwn $::ul::ROMEO]
        c omemo OwnListUnknown legacy
        ::ul::unknown $::ul::JBARE legacy
        srv mute [::xmpp::client::omemo::devicesNode legacy]
        ::ul::live [::ul::says $h legacy second]
        ::ul::settle
        lappend out [lsearch -inline [::ul::fps] claimed:] [c message messagestore hasOwn $::ul::ROMEO] [c message messagestore wentOut $::ul::ROMEO] \
            [expr {$::ul::ROMEO in [c message messagestore ownChats]}]
    } -result {0 claimed: 1 1 1}

foreach before {0 1} {
    test omemo-unlisted-a-bundle-before-its-first-message-$before "a Megolm device's binding had the bundle of a device on no list fetched before its first message (and before the list: $before): it does not act, and its lines have the mark" \
        {*}$::ul::common -body {
            ::ul::up
            set ::xmpp::client::omemo::UNLISTED_HOLD_MS 20
            if {$before} { srv mute [::xmpp::client::omemo::devicesNode v2] } else { ::ul::known $::ul::ROMEO v2 4242 }
            set h [::ul::device $::ul::ROMEO 5151 v2]
            srv put $::ul::ROMEO [::xmpp::client::omemo::bundlesNode v2 5151] 5151 [::xmpp::client::omemo::bundleToNode [$h bundle v2]]
            c omemo VoiceVouch $::ul::ROMEO 5151 some-bytes some-sig
            ::ul::settle
            set one [::ul::says $h v2 one]
            ::ul::live $one
            ::ul::live [::ul::says $h v2 changed [list [j replace -ns urn:xmpp:message-correct:0 -id [xsearch $one -get @id]]]]
            ::ul::settle
            if {$before} { ::ul::arrives $::ul::ROMEO v2 4242 }
            ::ul::pause 60
            set ::xmpp::client::omemo::UNLISTED_HOLD_MS 10000
            ::ul::rows
        } -result {{one 1unlisted 0} {changed 1unlisted 0}}
}

foreach trust {undecided trusted} { foreach named {0 1} {
    test omemo-unlisted-a-restart-shows-no-mark-of-a-seen-device-$trust-$named "a device seen before ($trust) writes while its list is not in, also after a restart: marked in the store, not to the host, until a list leaves it out (named: $named)" \
        {*}$::ul::common -body {
            ::ul::up
            ::ul::known $::ul::ROMEO v2 {4242 5151}
            set h [::ul::device $::ul::ROMEO 5151 v2]
            ::ul::live [::ul::says $h v2 before]
            ::ul::settle
            if {$trust eq "trusted"} { c omemo trust -jid $::ul::ROMEO -device 5151 -state trusted }
            ::ul::unknown $::ul::ROMEO v2
            srv mute [::xmpp::client::omemo::devicesNode v2]
            ::ul::live [::ul::says $h v2 one]
            ::ul::settle
            ::ul::restart
            ::ul::live [::ul::says $h v2 two]
            ::ul::settle
            set out [list [lmap r [::ul::rows] { lindex $r 1 }] [llength [lsearch -all [::ul::fps] claimed:]]]
            set ::_emitted {}
            ::ul::arrives $::ul::ROMEO v2 [if {$named} {string cat {4242 5151}} else {string cat 4242}]
            lappend out [lmap r [::ul::rows] { lindex $r 1 }] [llength [lsearch -all [::ul::fps] claimed:]]
            if {!$named} {
                lappend out [::ul::told <Edited>]
                ::ul::restart
                ::ul::unknown $::ul::ROMEO v2
                lappend out [lmap r [::ul::rows] { lindex $r 1 }]
            }
            set out
        } -result [list {0- 0- 0-} 2 {*}[if {$named} {list {0- 0- 0-} 0} else {list {0- 1unlisted 1unlisted} 2 2 {0- 1unlisted 1unlisted}}]]
}}

test omemo-unlisted-an-old-line-corrected-before-the-list {a listed device corrects a ten days old line before its list is in: the line has no mark once the list names it} \
    {*}$::ul::common -body {
        ::ul::up
        ::ul::known $::ul::ROMEO v2 {4242 5151}
        set h [::ul::device $::ul::ROMEO 5151 v2]
        set one [::ul::says $h v2 one]
        set old [j result -ns urn:xmpp:mam:2 -id [xsearch $one stanza-id -get @id] {
            j forwarded -ns urn:xmpp:forward:0 {
                j delay -ns urn:xmpp:delay -stamp [clock format [expr {[tacky::clock seconds] - 864000}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
                j #as-is $one
            }
        }]
        c message messagestore store [lindex [c message IngestMamBatch $::ul::ROMEO [dict create messages [list $old]]] 1]
        ::ul::settle
        ::ul::unknown $::ul::ROMEO v2
        ::ul::live [::ul::says $h v2 better [list [j replace -ns urn:xmpp:message-correct:0 -id [xsearch $one -get @id]]]]
        ::ul::settle
        ::ul::known $::ul::ROMEO v2 {4242 5151}
        ::ul::pause
        list [::ul::rows] [llength [lsearch -all [::ul::fps] claimed:]]
    } -result {{{better 0- 0}} 0}

test omemo-unlisted-a-mark-not-noted-goes-with-the-list {the store fails as a seen device's marked lines are noted: the list that names it takes the mark back all the same} \
    {*}$::ul::common -body {
        ::ul::up
        ::ul::known $::ul::ROMEO v2 {4242 5151}
        set h [::ul::device $::ul::ROMEO 5151 v2]
        ::ul::live [::ul::says $h v2 before]
        ::ul::settle
        ::ul::unknown $::ul::ROMEO v2
        srv mute [::xmpp::client::omemo::devicesNode v2]
        mock_rename ::tacky_omemo PutRow PutRow.real
        mock_proc ::tacky_omemo PutRow args { error "disk I/O error" }
        try { ::ul::live [::ul::says $h v2 after] } finally {
            mock_rename ::tacky_omemo PutRow {}
            mock_rename ::tacky_omemo PutRow.real PutRow
        }
        ::ul::settle
        set marked [llength [lsearch -all [::ul::fps] claimed:]]
        ::ul::arrives $::ul::ROMEO v2 {4242 5151}
        list $marked [::ul::rows] [llength [lsearch -all [::ul::fps] claimed:]]
    } -result {1 {{before 0- 0} {after 0- 0}} 0}

test omemo-unlisted-over-and-still-sealed-goes-by-the-steps {what waited its two minutes and still cannot be read is not tried again each second} \
    {*}$::ul::common -body {
        ::ul::up
        c message KeepKeyWait $::ul::ROMEO x1 [dict create jid $::ul::ROMEO reads 0 pool unlisted acts 1]
        set was $::tacky_message::KeyWaitActsS
        set ::tacky_message::KeyWaitActsS 0
        try { c message KeyWaitLater 1 } finally { set ::tacky_message::KeyWaitActsS $was }
        ::ul::pause 1500
        # (A try finds no row for it and lets it go.)
        dict size [c message KeyWaitTable]
    } -result 1

foreach p {legacy v2} { foreach who {contact own} { foreach road {live archived} {
    test omemo-unlisted-$p-$who-$road-come-just-after-the-list-was-read "OMEMO $p, $who, $road: a message that comes when the list was read a moment ago has it read again once it may be asked for, and is opened and marked then, not at the wait's next step" \
        {*}$::ul::common -body {
            ::ul::up
            set jid [::ul::own $who]
            ::ul::known $jid $p [if {$who eq "own"} {c omemo device_id} else {list 4242}]
            set ::xmpp::client::omemo::UNLISTED_HOLD_MS 20
            set ::xmpp::client::omemo::LIST_REFETCH_MS 400
            try {
                # Asked for a message before this one, and answered.
                c omemo InboundListFetch $jid $p
                ::ul::settle
                ::ul::$road [::ul::says [::ul::device $jid 5151 $p] $p one]
                ::ul::pause 60
                set out [string match *one* [::ul::rows]]
                ::ul::pause 500
            } finally {
                set ::xmpp::client::omemo::UNLISTED_HOLD_MS 10000
                set ::xmpp::client::omemo::LIST_REFETCH_MS 30000
            }
            lappend out [::ul::rows]
        } -result [list 0 [list [list one 1unlisted [expr {$who eq "own"}]]]]
}}}

foreach p {legacy v2} { foreach named {0 1} {
    test omemo-unlisted-$p-held-live-and-waiting-from-the-archive-named-$named "OMEMO $p: a message the offline store and the archive both bring while the list is read again (it names the device then: $named) is shown once, with its words" \
        {*}$::ul::common -body {
            ::ul::up
            ::ul::known $::ul::ROMEO $p 4242
            set h [::ul::device $::ul::ROMEO 5151 $p]
            set one [::ul::says $h $p one]
            set two [::ul::says $h $p two]
            if {$named} { ::ul::lists $::ul::ROMEO $p {4242 5151} }
            foreach s [list $one $two] { ::ul::live $s }
            ::ul::archived $one $two
            set out [llength [lsearch -all -index 0 [::ul::rows] *Waiting*]]
            ::ul::settle
            ::ul::pause
            lappend out [::ul::rows] [dict size [c message KeyWaitTable]]
        } -result [list 2 [lmap t {one two} { list $t [if {$named} {string cat 0-} else {string cat 1unlisted}] 0 }] 0]
}}

# The one message we wrote last that is sealed, as $h reads it.
proc ::ul::answer {h p} {
    c conn clear
    c message send -chat $::ul::ROMEO -body reply
    pause
    foreach s [sent $::ul::ROMEO] {
        foreach e [dict get $s children] {
            if {[dict get $e tag] ne "encrypted" || [dict get $e ns] ne [::xmpp::client::omemo::ns $p]} continue
            return [dict get [$h decrypt $::ul::JBARE [::xmpp::client::omemo::encFromNode $e]] status]
        }
    }
    return none
}
foreach p {legacy v2} { foreach restart {0 1} { foreach answered {0 1} { foreach road {live archived} {
    test omemo-unlisted-$p-back-on-the-list-$road-restart-$restart-answered-$answered "OMEMO $p, $road: a device read while off its owner's list and named again is read on, by the session it had (a restart before each step: $restart, answered by us: $answered)" \
        {*}$::ul::common -body {
            ::ul::up
            # Another device the list names all along, and one version alone.
            set other [::ul::device $::ul::ROMEO 4242 $p]
            set h [::ul::device $::ul::ROMEO 5151 $p]
            foreach x [list $other $h] {
                srv put $::ul::ROMEO [::xmpp::client::omemo::bundlesNode $p [$x device_id]] \
                    [expr {$p eq "v2" ? [$x device_id] : "current"}] [::xmpp::client::omemo::bundleToNode [$x bundle $p]]
            }
            ::ul::known $::ul::ROMEO [expr {$p eq "v2" ? "legacy" : "v2"}] {}
            ::ul::known $::ul::ROMEO $p 4242
            c omemo set_enabled -jid $::ul::ROMEO -value 1
            if {$restart} { ::ul::restart }
            foreach t {one two} { ::ul::$road [::ul::says $h $p $t] }
            ::ul::settle
            ::ul::pause
            set out [list [lmap r [::ul::rows] { lindex $r 1 }]]
            ::ul::push $::ul::ROMEO $p {4242 5151}
            ::ul::pause
            if {$answered} { lappend out [::ul::answer $h $p] }
            foreach t {three four} {
                if {$restart} { ::ul::restart }
                ::ul::$road [::ul::says $h $p $t]
                ::ul::settle
            }
            ::ul::pause
            lappend out [lmap r [::ul::rows] { if {[lindex $r 0] eq "reply"} continue; lrange $r 0 1 }]
        } -result [list {1unlisted 1unlisted} {*}[if {$answered} {list ok}] {{one 0-} {two 0-} {three 0-} {four 0-}}]
}}}}

foreach p {legacy v2} { foreach who {contact own} {
    test omemo-unlisted-$p-$who-the-store-has-its-session "OMEMO $p, $who: as a device goes from those before the list to those off it, and from there to the listed, the store has its row and its one session each time, and what it writes next is read after a restart" \
        {*}$::ul::common -body {
            ::ul::up
            set jid [::ul::own $who]
            set rest [if {$who eq "own"} {c omemo device_id} else {string cat 4242}]
            if {$who eq "own"} { c omemo OwnListUnknown $p }
            ::ul::unknown $jid $p
            set node [::xmpp::client::omemo::devicesNode $p]
            srv mute $node
            set h [::ul::device $jid 5151 $p]
            set out {}
            foreach step {early left listed} {
                switch -- $step {
                    left   { ::ul::arrives $jid $p $rest }
                    listed { ::ul::arrives $jid $p [list $rest 5151] }
                }
                lappend out [lmap k [concat [::ul::keys device/] [::ul::keys session/] [::ul::keys unlisted]] {
                    if {![string match */5151 $k]} continue
                    if {[[c store] module_get [c account_id] omemo $k] eq ""} { error "$k is empty" }
                    lindex [split $k /] 0
                }]
                ::ul::restart
                ::ul::live [::ul::says $h $p $step]
                ::ul::pause
            }
            lappend out {*}[::ul::rows]
        } -result [list {} {unlisted unlisted_session} {device session} \
            {*}[lmap t {early left listed} { list $t 0- [expr {$who eq "own"}] }]]
}}

test omemo-session-ops-take-three-a-session {a call for the rows of sessions that does not name JID, device and version of each is an error, not a row of another name} \
    {*}$::ul::common -body {
        ::ul::up
        list [catch {c omemo SessionOps [list $::ul::ROMEO 5151 v2]} err] $err [llength [c omemo SessionOps $::ul::ROMEO 5151 v2]]
    } -result {1 {sessions to store are JID DEV P each, not: {romeo@montague.lit 5151 v2}} 1}

cleanupTests
