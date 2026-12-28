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
        if {[dict getdef $m notice ""] ne ""} continue
        lappend out [list [dict get $m content body] \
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

test omemo-unlisted-our-line-is-no-word-of-ours {a line in our name from a device our list does not name admits no stranger, silences no alert, and is not handed to another device} \
    {*}$::ul::common -body {
        ::ul::up
        ::ul::known $::ul::JBARE v2 [c omemo device_id]
        set ::ul::else 0
        c bus subscribe ::ul::t message:<Elsewhere> {apply {args { incr ::ul::else }}}
        set h [::ul::device $::ul::JBARE 5151 v2]
        ::ul::live [::ul::says $h v2 hello]
        ::ul::settle
        set st [list c message messagestore]
        set out [list [llength [::ul::rows]] [{*}$st hasOwn $::ul::ROMEO] [{*}$st wentOut $::ul::ROMEO] [{*}$st ownChats] \
            $::ul::else [{*}$st transferLookup $::ul::ROMEO sid-1 "" ""]]
        # The same once our list names the device.
        ::ul::push $::ul::JBARE v2 [list [c omemo device_id] 5151]
        ::ul::live [::ul::says $h v2 again]
        ::ul::settle
        lappend out [{*}$st hasOwn $::ul::ROMEO] $::ul::else
    } -result {1 0 0 {} 0 {} 1 1}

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

cleanupTests
