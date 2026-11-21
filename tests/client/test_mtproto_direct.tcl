# tacky_mtproto's direct mode (tacky/xmpp/modules/mtproto.tcl, rule 11):
# Telegram-style secret chats between two XMPP devices, https://ns.another.im/mtproto-
# direct/0 (docs/protocol/mtproto-direct-0.md). Three clients on mock
# connections -- juliet's c (balcony) and e (tomb), romeo's d (garden) --
# and this file playing the servers: it routes every iq from one device's
# full JID to the other's, answers service-unavailable for a device that is
# offline (as a server does for an iq to an unavailable full JID), and
# carries each device's presence (with its caps) to the other user. Every
# key, seal and sequence number is the two real engines'.
# protocols: mtproto
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

namespace eval ::mtd {
    variable NS https://ns.another.im/mtproto-direct/0
    variable Dev {
        c juliet@capulet.lit/balcony
        e juliet@capulet.lit/tomb
        d romeo@montague.lit/garden
    }
    # Clients whose device is offline: an iq to them is refused.
    variable Offline {}
    # Every stanza a client wrote, in order, as {client stanza}.
    variable Wrote {}
    # Answers to iqs this file sent itself: id -> stanza.
    variable Answers
    variable NextIq 0
    # The upload services' blobs, by GET url, and the transfers handled.
    variable Blobs
    variable Handled {}
}

proc ::mtd::full {cl} { dict get $::mtd::Dev $cl }
proc ::mtd::bare {cl} { lindex [split [full $cl] /] 0 }
proc ::mtd::clientOf {full} {
    dict for {cl f} $::mtd::Dev {
        if {$f eq $full && [info commands ::$cl] ne ""} { return $cl }
    }
    return ""
}
proc ::mtd::live {} {
    set out {}
    dict for {cl f} $::mtd::Dev { if {[info commands ::$cl] ne ""} { lappend out $cl } }
    return $out
}

proc ::mtd::reset {} {
    set ::mtd::Offline {}
    set ::mtd::Wrote {}
    array unset ::mtd::Answers
    array set ::mtd::Answers {}
    array unset ::mtd::Blobs
    array set ::mtd::Blobs {}
    set ::mtd::Handled {}
}

proc ::mtd::with_from {s from} {
    dict set s attrs from $from
    return $s
}

# Every pending stanza, until a round moves nothing.
proc ::mtd::pump {{rounds 60}} {
    set moved 1
    for {set i 0} {$i < $rounds && $moved} {incr i} {
        update
        set moved 0
        foreach cl [live] {
            set written [$cl conn get_written]
            $cl conn clear
            foreach s $written {
                set moved 1
                lappend ::mtd::Wrote [list $cl $s]
                if {[dict get $s tag] eq "iq"} { ::mtd::route $cl $s }
            }
        }
        update
        if {[::mtd::transfers]} { set moved 1 }
    }
}

# The host's HTTP transfers (-transfer host): a PUT kept as the blob of its
# GET url, a GET answered from the blobs (404 for none).
proc ::mtd::transfers {} {
    set moved 0
    foreach e $::_emitted {
        if {[lindex $e 0] ne "file" || [lindex $e 1] ne "<Transfer>"} continue
        set d [lrange $e 2 end]
        set tok [dict get $d -id]
        if {$tok in $::mtd::Handled} continue
        lappend ::mtd::Handled $tok
        set moved 1
        if {[dict get $d -method] eq "PUT"} {
            set f [open [dict get $d -path] rb]; set bytes [read $f]; close $f
            set ::mtd::Blobs([string map {/put/ /get/} [dict get $d -url]]) $bytes
            tacky file transfer_done -id $tok -status 201 -error ""
        } else {
            set url [dict get $d -url]
            if {![info exists ::mtd::Blobs($url)]} {
                tacky file transfer_done -id $tok -status 404 -error ""
                continue
            }
            set f [open [dict get $d -path] wb]; puts -nonewline $f $::mtd::Blobs($url); close $f
            tacky file transfer_done -id $tok -status 200 -error ""
        }
    }
    return $moved
}

# An iq to a device's own server: its XEP-0363 upload service.
proc ::mtd::server {cl s} {
    set server [lindex [split [full $cl] @/] 1]
    set q [lindex [dict get $s children] 0]
    set id [xsearch $s -get @id]
    set to [xsearch $s -get @to]
    switch -- [dict getdef $q ns ""] {
        http://jabber.org/protocol/disco#items {
            set p [j query -ns http://jabber.org/protocol/disco#items { j item -jid upload.$server }]
        }
        http://jabber.org/protocol/disco#info {
            set p [j query -ns http://jabber.org/protocol/disco#info {
                j feature -var urn:xmpp:http:upload:0
            }]
        }
        urn:xmpp:http:upload:0 {
            set name [xsearch $q -get @filename]
            set n [incr ::mtd::NextIq]
            set p [j slot -ns urn:xmpp:http:upload:0 {
                j put -url https://upload.$server/put/$n/$name
                j get -url https://upload.$server/get/$n/$name
            }]
        }
        default {
            $cl conn feed [j iq -type error -id $id -from $to -to [full $cl] {
                j error -type cancel { j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }]
            return
        }
    }
    $cl conn feed [j iq -type result -id $id -from $to -to [full $cl] { j #as-is $p }]
}

# An iq one device wrote: to another device (forwarded with its from, or
# refused service-unavailable when that device is offline), or the answer
# to one of this file's own iqs. Iqs to the servers go unanswered.
proc ::mtd::route {cl s} {
    set to [xsearch $s -get @to]
    set type [xsearch $s -get @type]
    set target [clientOf $to]
    if {$type in {result error} && [string match mtd* [xsearch $s -get @id]]} {
        set ::mtd::Answers([xsearch $s -get @id]) $s
        return
    }
    set server [lindex [split [full $cl] @/] 1]
    if {$type in {get set} && $to in [list $server upload.$server]} {
        ::mtd::server $cl $s
        return
    }
    if {$to eq "" || [string first / $to] < 0 || $target eq ""} return
    if {$target in $::mtd::Offline || $cl in $::mtd::Offline} {
        if {$type in {get set}} {
            $cl conn feed [j iq -type error -id [xsearch $s -get @id] -from $to -to [full $cl] {
                j error -type cancel { j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }]
        }
        return
    }
    if {[info exists ::mtd::Tweak] && [xsearch $s message file -get node] ne ""} {
        set s [::mtd::tweak $s $::mtd::Tweak]
    }
    $target conn feed [with_from $s [full $cl]]
}

# A <message> iq's <file/> spoilt: its key_fingerprint off by one (fp) or a
# url not http(s) (url).
proc ::mtd::tweak {s how} {
    set iq $s
    set m [lindex [dict get $iq children] 0]
    set kids {}
    foreach k [dict get $m children] {
        if {[dict get $k tag] eq "file"} {
            if {$how eq "fp"} {
                dict set k attrs key_fingerprint [expr {[dict get $k attrs key_fingerprint] + 1}]
            } else {
                dict set k attrs url file:///etc/passwd
            }
        }
        lappend kids $k
    }
    dict set m children $kids
    dict set iq children [list $m]
    return $iq
}

# An iq from FROM (no client of ours) to a client; its answer lands in
# ::mtd::Answers(id).
proc ::mtd::inject {cl from payload} {
    set id mtd[incr ::mtd::NextIq]
    $cl conn feed [j iq -type set -id $id -from $from -to [full $cl] { j #as-is $payload }]
    return $id
}

# A device comes online for the other user's devices: its presence with
# its caps, as its server and the other's would carry it.
proc ::mtd::online {cl} {
    set ::mtd::Offline [lsearch -all -inline -not -exact $::mtd::Offline $cl]
    foreach other [live] {
        if {[bare $other] eq [bare $cl]} continue
        $other conn feed [with_from [$cl presence ownStanza] [full $cl]]
    }
    pump
}

proc ::mtd::offline {cl} {
    lappend ::mtd::Offline $cl
    foreach other [live] {
        if {[bare $other] eq [bare $cl]} continue
        $other conn feed [j presence -type unavailable -from [full $cl]]
    }
    pump
}

proc ::mtd::events {module event {acc ""}} {
    set out {}
    foreach e $::_emitted {
        if {[lindex $e 0] ne $module || [lindex $e 1] ne $event} continue
        set d [lrange $e 2 end]
        if {$acc ne "" && [dict exists $d -acc] && [dict get $d -acc] ne $acc} continue
        lappend out $d
    }
    return $out
}
proc ::mtd::last {module event {acc ""}} { lindex [events $module $event $acc] end }

proc ::mtd::code {script} {
    if {![catch {uplevel 1 $script} msg opts]} { return "no error: $msg" }
    return [dict get $opts -errorcode]
}

proc ::mtd::entry {cl jid} {
    foreach e [$cl chatlist get] {
        if {[dict get $e jid] eq $jid} { return $e }
    }
    return ""
}

proc ::mtd::rows {cl chat} {
    lmap r [$cl message messagestore rows $chat] {
        if {[dict get $r kind] ne "message" || [dict get $r notice] ne ""} continue
        set r
    }
}
proc ::mtd::bodies {cl chat} { lmap r [rows $cl $chat] { dict get $r body } }

# The stanzas a client wrote, by tag and, for an iq, its child's tag.
proc ::mtd::wrote {cl tag {child ""}} {
    set out {}
    foreach w $::mtd::Wrote {
        lassign $w from s
        if {$from ne $cl || [dict get $s tag] ne $tag} continue
        if {$child ne ""} {
            set ch [lindex [dict getdef $s children {}] 0]
            if {$ch eq "" || [dict get $ch tag] ne $child || [dict getdef $ch ns ""] ne $::mtd::NS} continue
        }
        lappend out $s
    }
    return $out
}

# c starts a chat with romeo's garden, d accepts it: answers {cjid djid}.
proc ::mtd::ready {} {
    set ::mtd::started ""
    c mtproto start -jid romeo@montague.lit -command {set ::mtd::started}
    pump
    set djid [dict get [last mtproto <Request> romeo@montague.lit] -chat]
    d mtproto accept -chat $djid
    pump
    list $::mtd::started $djid
}

proc ::mtd::owner {args} { [info object namespace ::tacky]::backend {*}$args }

set ::mtd::common [tacky_env -mock conn -capture-emit 1 -backend-args {-transfer host} \
    -backend-client [list -host capulet.lit -port 5222 -username juliet -password pass -resource balcony \
        -owner ::mtd::owner -data-dir [file join [temporaryDirectory] mtdirect-c data] \
        -cache-dir [file join [temporaryDirectory] mtdirect-c cache]] \
    -extra-setup {
        set ::mtd::dir [makeDirectory mtdirect]
        foreach cl {d e} {
            file mkdir [file join $::mtd::dir $cl data] [file join $::mtd::dir $cl cache]
        }
        tacky_client d -host montague.lit -port 5222 -username romeo -password pass -resource garden -owner ::mtd::owner \
            -data-dir [file join $::mtd::dir d data] -cache-dir [file join $::mtd::dir d cache]
        foreach cl {c d} {
            $cl conn configure -bound-jid [::mtd::full $cl]
            $cl conn fire_ready 0
            $cl conn clear
        }
        foreach {cl contact} {c romeo@montague.lit d juliet@capulet.lit} {
            [$cl store] commit [list \
                [::tacky::core::storage::op_roster_put [$cl account_id] $contact -subscription both \
                    -name [string totitle [lindex [split $contact @] 0]]]]
        }
        ::mtd::reset
        foreach cl {c d} { ::mtd::online $cl }
        ::mtd::reset
        set ::_emitted {}
    } -extra-cleanup {
        catch {d destroy}
        catch {e destroy}
        catch {[c cget -owner] setting set -key mtproto_enabled -value ""}
        removeDirectory mtdirect
        file delete -force [file join [temporaryDirectory] mtdirect-c]
    }]

# ---- discovery and start ---------------------------------------------------

test mtdirect-a-contact-with-the-feature-is-capable \
    {both devices advertise https://ns.another.im/mtproto-direct/0; romeo's row on juliet's side is mtproto_direct_capable (not mtproto_capable, the gateway's flag), `devices` lists garden} \
    {*}$::mtd::common -body {
        set e [::mtd::entry c romeo@montague.lit]
        set dv [c mtproto devices -jid romeo@montague.lit]
        list [expr {"https://ns.another.im/mtproto-direct/0" in [set [lindex [c.caps info vars features] 0]]}] \
            [dict get $e mtproto_direct_capable] [dict get $e mtproto_capable] \
            [llength $dv] [dict get [lindex $dv 0] jid] [dict get [lindex $dv 0] resource] \
            [dict get [lindex $dv 0] show]
    } -result {1 1 0 1 romeo@montague.lit/garden garden available}

test mtdirect-start-requests-and-goes-ready-on-the-accept \
    {start on a contact: <request chat g_a/> iq to its one device; d shows a pending offer (Request -direct 1 -device); accept: <accept/> to the creator's device, both ready with one key, the same emoji, rows of kind mtproto with mtproto_direct} \
    {*}$::mtd::common -body {
        c mtproto start -jid romeo@montague.lit -command {set ::mtd::started}
        ::mtd::pump
        set cjid $::mtd::started
        set req [lindex [::mtd::wrote c iq request] 0]
        set r [::mtd::last mtproto <Request> romeo@montague.lit]
        set djid [dict get $r -chat]
        regexp {mtproto-([0-9]+)$} $cjid -> n
        set out [list [regexp {^romeo@montague.lit/mtproto-[0-9]+$} $cjid] [xsearch $req -get @to] \
            [xsearch $req -get @type] [expr {[xsearch $req request -get @chat] == $n}] \
            [string length [binary decode base64 [xsearch $req request -get @g_a]]] \
            [dict get [c mtproto state -chat $cjid] state] \
            $djid [dict get $r -direct] [dict get $r -device] [dict get $r -name] \
            [dict get [::mtd::entry d $djid] mtproto_state]]
        d mtproto accept -chat $djid
        ::mtd::pump
        set acc [lindex [::mtd::wrote d iq accept] 0]
        set cs [c mtproto state -chat $cjid]
        set ds [d mtproto state -chat $djid]
        set ce [::mtd::entry c $cjid]
        set de [::mtd::entry d $djid]
        lappend out [xsearch $acc -get @to] [dict get $cs state] [dict get $ds state] \
            [dict get $cs role] [dict get $ds role] [dict get $cs direct] [dict get $cs device] [dict get $ds device] \
            [expr {[dict get $cs key_hash] ne "" && [dict get $cs key_hash] eq [dict get $ds key_hash]}] \
            [expr {[dict get $cs emoji] eq [dict get $ds emoji]}] [dict get $cs verified] \
            [dict get $ce kind] [dict get $ce mtproto_direct] [dict get $ce mtproto_device] \
            [dict get $ce mtproto_verified] [dict get $de mtproto_device] [dict get $de peer] \
            [dict get $cs layer] [dict get $ds layer]
    } -match glob -result {1 romeo@montague.lit/garden set 1 256 requested juliet@capulet.lit/mtproto-* 1 juliet@capulet.lit/balcony Juliet offered juliet@capulet.lit/balcony ready ready creator recipient 1 romeo@montague.lit/garden juliet@capulet.lit/balcony 1 1 0 mtproto 1 garden 0 balcony juliet@capulet.lit 144 144}

test mtdirect-start-is-refused-for-what-cannot-have-one \
    {a stranger, a device offline, two capable devices (choose_device) and a device without the feature are refused before anything is sent; a full JID picks the device} \
    {*}$::mtd::common -body {
        set out [list [::mtd::code {c mtproto start -jid nurse@capulet.lit}]]
        ::mtd::offline d
        lappend out [::mtd::code {c mtproto start -jid romeo@montague.lit}] \
            [::mtd::code {c mtproto start -jid romeo@montague.lit/garden}] \
            [dict get [::mtd::entry c romeo@montague.lit] mtproto_direct_capable]
        ::mtd::online d
        # romeo's second device, the same software (its caps known).
        c conn feed [::mtd::with_from [d presence ownStanza] romeo@montague.lit/phone]
        ::mtd::pump
        lappend out [lmap x [c mtproto devices -jid romeo@montague.lit] { dict get $x resource }] \
            [::mtd::code {c mtproto start -jid romeo@montague.lit}] \
            [::mtd::code {c mtproto start -jid romeo@montague.lit/nowhere}] \
            [llength [::mtd::wrote c iq request]]
        c mtproto start -jid romeo@montague.lit/garden -command {set ::mtd::started}
        ::mtd::pump
        lappend out $::mtd::started [dict get [::mtd::last mtproto <Request> romeo@montague.lit] -device]
    } -result {{MTPROTO REFUSED unsupported} {MTPROTO REFUSED offline} {MTPROTO REFUSED offline} 0 {garden phone} {MTPROTO REFUSED choose_device} {MTPROTO REFUSED offline} 0 romeo@montague.lit/mtproto-* juliet@capulet.lit/balcony} \
    -match glob

test mtdirect-a-request-from-no-contact-is-refused \
    {a <request/> from a JID not in the roster, or with g_a out of range, is answered forbidden / bad-request and leaves no row; mtproto_enabled 0 answers not-acceptable <disabled/> and withdraws the feature} \
    {*}$::mtd::common -body {
        set ga [binary encode base64 [string repeat \x01 256]]
        set one [binary encode base64 [string repeat \x00 255]\x01]
        set id1 [::mtd::inject d mallory@evil.example/x [j request -ns $::mtd::NS -chat 5 -g_a $ga]]
        set id2 [::mtd::inject d juliet@capulet.lit/balcony [j request -ns $::mtd::NS -chat 5 -g_a $one]]
        ::mtd::pump
        set out [list [xsearch $::mtd::Answers($id1) error forbidden -get tag] \
            [xsearch $::mtd::Answers($id2) error bad-request -get tag] \
            [d mtproto isChat juliet@capulet.lit/mtproto-5] [llength [::mtd::events mtproto <Request>]]]
        [d cget -owner] setting set -key mtproto_enabled -value 0
        d mtproto OnSetting mtproto_enabled 0
        set id3 [::mtd::inject d juliet@capulet.lit/balcony [j request -ns $::mtd::NS -chat 6 -g_a $ga]]
        ::mtd::pump
        lappend out [xsearch $::mtd::Answers($id3) error not-acceptable -get tag] \
            [xsearch $::mtd::Answers($id3) error disabled -get tag] \
            [expr {"https://ns.another.im/mtproto-direct/0" in [set [lindex [d.caps info vars features] 0]]}]
    } -result {forbidden bad-request 0 0 not-acceptable disabled 0}

test mtdirect-decline-ends-the-request \
    {decline: <end delete_history='false'/> to the creator's device, the offer's row gone; the creator's chat ends (peer)} \
    {*}$::mtd::common -body {
        c mtproto start -jid romeo@montague.lit -command {set ::mtd::started}
        ::mtd::pump
        set djid [dict get [::mtd::last mtproto <Request> romeo@montague.lit] -chat]
        d mtproto decline -chat $djid
        ::mtd::pump
        set end [lindex [::mtd::wrote d iq end] 0]
        set cs [c mtproto state -chat $::mtd::started]
        list [xsearch $end -get @to] [xsearch $end end -get @delete_history] [::mtd::entry d $djid] \
            [d mtproto isChat $djid] [dict get $cs state] [dict get $cs reason]
    } -result {juliet@capulet.lit/balcony false {} 0 ended peer}

# ---- messages --------------------------------------------------------------

test mtdirect-messages-go-both-ways-as-iqs-only \
    {text both ways: each a <message chat date><data/></message> iq to the peer's full JID, answered <sent date/>; the rows sent, encryption mtproto, from the peer's device; no <message> stanza is ever written for the chat (nothing for an archive, a carbon, an offline store or a push)} \
    {*}$::mtd::common -body {
        lassign [::mtd::ready] cjid djid
        c message send -chat $cjid -body "wherefore art thou"
        ::mtd::pump
        d message send -chat $djid -body "here"
        ::mtd::pump
        set m [lindex [::mtd::wrote c iq message] end]
        set crow [lindex [::mtd::rows c $cjid] 0]
        set drow [lindex [::mtd::rows d $djid] 0]
        set back [lindex [::mtd::rows c $cjid] end]
        list [xsearch $m -get @to] [string is entier -strict [xsearch $m message -get @date]] \
            [expr {[string first "wherefore" [binary decode base64 [xsearch $m message data -get body]]] < 0}] \
            [dict get $crow server_status] [dict get $drow body] [dict get $drow encryption] \
            [dict get $drow from_jid] [dict get $drow from_resource] \
            [expr {[dict get $drow origin_id] eq [dict get $crow origin_id]}] \
            [dict get $back body] [dict get $back from_resource] \
            [llength [::mtd::wrote c message]] [llength [::mtd::wrote d message]]
    } -result {romeo@montague.lit/garden 1 1 {} {wherefore art thou} mtproto juliet@capulet.lit balcony 1 here garden 0 0}

test mtdirect-a-message-waits-for-an-offline-device \
    {the peer's device offline: the iq is refused service-unavailable, the row stays pending (not failed), later messages queue behind it; once the device is online again they go in order, once each} \
    {*}$::mtd::common -body {
        lassign [::mtd::ready] cjid djid
        ::mtd::offline d
        set ::mtd::Wrote {}
        c message send -chat $cjid -body one
        c message send -chat $cjid -body two
        ::mtd::pump
        set out [list [lmap r [::mtd::rows c $cjid] { dict get $r server_status }] \
            [::mtd::bodies d $djid] [llength [::mtd::wrote c iq message]]]
        ::mtd::online d
        lappend out [lmap r [::mtd::rows c $cjid] { dict get $r server_status }] \
            [::mtd::bodies d $djid]
    } -result {{pending pending} {} 1 {{} {}} {one two}}

test mtdirect-a-lost-answer-is-retried-and-taken-once \
    {the peer took a message but its answer never came (remote-server-timeout): the same iq goes again on the next tick, the peer's engine drops it as a duplicate and answers, the row is shown once} \
    {*}$::mtd::common -body {
        lassign [::mtd::ready] cjid djid
        c message send -chat $cjid -body once
        # The iq reaches d; its result is lost and c hears a timeout.
        set w [c conn get_written]
        c conn clear
        set iq [lindex $w end]
        d conn feed [::mtd::with_from $iq [::mtd::full c]]
        d conn clear
        c conn feed [j iq -type error -id [xsearch $iq -get @id] -from [::mtd::full d] -to [::mtd::full c] {
            j error -type wait { j remote-server-timeout -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        set out [list [dict get [lindex [::mtd::rows c $cjid] 0] server_status] [::mtd::bodies d $djid]]
        c mtproto Tick
        ::mtd::pump
        set again [lindex [::mtd::wrote c iq message] end]
        lappend out [expr {[xsearch $again message data -get body] eq [xsearch $iq message data -get body]}] \
            [dict get [lindex [::mtd::rows c $cjid] 0] server_status] [::mtd::bodies d $djid]
    } -result {pending once 1 {} once}

test mtdirect-only-the-chats-device-is-heard \
    {a <message>, <read>, <typing> or <end> from another device of the peer, or for a chat not held, is answered item-not-found and changes nothing} \
    {*}$::mtd::common -body {
        lassign [::mtd::ready] cjid djid
        regexp {mtproto-([0-9]+)$} $cjid -> n
        set out {}
        foreach p [list [j message -ns $::mtd::NS -chat $n -date 1 { j data -body [binary encode base64 xyz] }] \
                [j read -ns $::mtd::NS -chat $n -max_date 1] [j typing -ns $::mtd::NS -chat $n -on true]] {
            set id [::mtd::inject c romeo@montague.lit/other $p]
            ::mtd::pump
            lappend out [xsearch $::mtd::Answers($id) error item-not-found -get tag]
        }
        set id [::mtd::inject c romeo@montague.lit/garden [j read -ns $::mtd::NS -chat 77 -max_date 1]]
        set id2 [::mtd::inject c romeo@montague.lit/other [j end -ns $::mtd::NS -chat $n -delete_history true]]
        ::mtd::pump
        lappend out [xsearch $::mtd::Answers($id) error item-not-found -get tag] \
            [xsearch $::mtd::Answers($id2) -get @type] [dict get [c mtproto state -chat $cjid] state]
    } -result {item-not-found item-not-found item-not-found item-not-found result ready}

test mtdirect-a-chat-the-peer-lost-ends \
    {the peer's device no longer holds the chat: our message is answered item-not-found and the chat ends here, reason lost, its rows kept} \
    {*}$::mtd::common -body {
        lassign [::mtd::ready] cjid djid
        c message send -chat $cjid -body "before"
        ::mtd::pump
        d mtproto Drop $djid
        c message send -chat $cjid -body "after"
        ::mtd::pump
        set cs [c mtproto state -chat $cjid]
        list [dict get $cs state] [dict get $cs reason] [::mtd::bodies c $cjid] \
            [dict get [lindex [::mtd::rows c $cjid] end] server_status]
    } -result {ended lost {before after} failed}

test mtdirect-what-a-direct-chat-cannot-carry-is-refused \
    {an edit is refused {MTPROTO REFUSED edit}, a location {MTPROTO REFUSED location}; nothing is written in clear to the chat's JID} \
    {*}$::mtd::common -body {
        lassign [::mtd::ready] cjid djid
        set ts [c message send -chat $cjid -body "x"]
        ::mtd::pump
        list [::mtd::code {c message edit -chat $cjid -id [row_id_of c $cjid $ts] -body "y"}] \
            [::mtd::code {c message send -chat $cjid -location {lat 1 lon 2}}] \
            [::mtd::code {c write [j message -to $cjid -type chat { j body -body clear }]}] \
            [llength [::mtd::wrote c message]]
    } -result {{MTPROTO REFUSED edit} {MTPROTO REFUSED location} {MTPROTO REFUSED clear} 0}

# ---- files (since 1.2.0) ----------------------------------------------------

proc ::mtd::mkfile {name bytes} {
    set path [file join $::mtd::dir $name]
    set f [open $path wb]; puts -nonewline $f $bytes; close $f
    return $path
}

test mtdirect-a-file-goes-encrypted-and-is-fetched-when-opened \
    {send_file in a direct chat: the ciphertext (not the bytes) on the sender's upload service, <file url size key_fingerprint/> beside the seal in the <message> iq, no mime; the peer's row carries an mtproto: url, nothing fetched until asked, then the url downloaded and decrypted to the same bytes; the sender's own row takes an mtproto: url it can open too} \
    {*}$::mtd::common -body {
        lassign [::mtd::ready] cjid djid
        set bytes [string repeat "Romeo, Romeo! " 300]
        c message send_file -chat $cjid -path [::mtd::mkfile letter.txt $bytes] -mime text/plain
        ::mtd::pump
        set m [lindex [::mtd::wrote c iq message] end]
        set f [xsearch [xsearch $m message -get node] file -get node]
        set url [xsearch $f -get @url]
        set out [list [string match https://upload.capulet.lit/get/* $url] \
            [expr {$::mtd::Blobs($url) ne $bytes}] [expr {[string length $::mtd::Blobs($url)] % 16}] \
            [xsearch $f -get @mime] [expr {[xsearch $f -get @size] == [string length $::mtd::Blobs($url)]}] \
            [dict get [lindex [::mtd::rows c $cjid] 0] server_status]]
        set in [lindex [::mtd::rows d $djid] 0]
        set att [lindex [dict get $in attachments] 0]
        lappend out [regexp {^mtproto:-?[0-9]+/[0-9a-f]{16}/letter.txt$} [dict get $att url]] \
            [dict get $att size] [dict get $att mime] [dict get $in encryption]
        set ::mtd::got ""
        d file download -url [dict get $att url] -command {set ::mtd::got}
        ::mtd::pump
        lappend out [expr {[d file read -url [dict get $att url]] eq $bytes}]
        set own [lindex [dict get [lindex [::mtd::rows c $cjid] 0] attachments] 0]
        lappend out [regexp {^mtproto:-?[0-9]+/[0-9a-f]{16}/letter.txt$} [dict get $own url]]
        # The sender's other copy: fetched from the same url, the same bytes.
        set ::mtd::got ""
        c file download -url [dict get $own url] -command {set ::mtd::got}
        ::mtd::pump
        lappend out [expr {[c file read -url [dict get $own url]] eq $bytes}]
    } -result {1 1 0 {} 1 {} 1 4200 text/plain mtproto 1 1 1}

test mtdirect-a-sticker-goes-as-a-file \
    {stickers send in a direct chat: the sticker's bytes fetched, then sent as an encrypted document with documentAttributeSticker; the peer's row is a sticker whose file decrypts to the same bytes} \
    {*}$::mtd::common -body {
        lassign [::mtd::ready] cjid djid
        set ::mtd::Blobs(https://x.example/y.webp) [string repeat W 80]
        c message send -chat $cjid -sticker {attachment {url https://x.example/y.webp mime image/webp width 512 height 512}}
        ::mtd::pump
        set in [lindex [::mtd::rows d $djid] 0]
        set att [lindex [dict get $in attachments] 0]
        set ::mtd::got ""
        d file download -url [dict get $att url] -command {set ::mtd::got}
        ::mtd::pump
        list [dict get $in sticker] [dict get $att mime] [dict get $att width] \
            [expr {[d file read -url [dict get $att url]] eq [string repeat W 80]}]
    } -result {1 image/webp 512 1}

test mtdirect-a-file-reference-that-does-not-match-is-refused \
    {a <file/> whose key_fingerprint is not the sealed key's, or whose url is not http(s), makes no file: the row says "unsupported attachment" and keeps no reference} \
    {*}$::mtd::common -body {
        lassign [::mtd::ready] cjid djid
        set out {}
        foreach tweak {fp url} {
            # c's next <message> iq rewritten on its way to d.
            set ::mtd::Tweak $tweak
            c message send_file -chat $cjid -path [::mtd::mkfile $tweak.bin [string repeat z 50]]
            ::mtd::pump
            set in [lindex [::mtd::rows d $djid] end]
            lappend out [dict get $in body] [llength [dict getdef $in attachments {}]]
        }
        unset ::mtd::Tweak
        lappend out [llength [[d store] mtproto_files [d account_id] $djid]]
    } -result {{unsupported attachment} 0 {unsupported attachment} 0 0}

# ---- reads, typing, timers, history ------------------------------------------

test mtdirect-read-and-typing-reach-the-peer \
    {chat_state composing is <typing on='true'/> (mtproto <Typing> at the peer); mark_displayed sends <read max_date/> once per newer date and the sender's row turns read} \
    {*}$::mtd::common -body {
        lassign [::mtd::ready] cjid djid
        d message chat_state -chat $djid -state composing
        ::mtd::pump
        set out [list [dict get [::mtd::last mtproto <Typing> juliet@capulet.lit] -chat]]
        c message send -chat $cjid -body "read me"
        ::mtd::pump
        set row [lindex [::mtd::rows d $djid] 0]
        d message mark_displayed -chat $djid -id [row_id_of d $djid [dict get $row timestamp]]
        ::mtd::pump
        set rd [lindex [::mtd::wrote d iq read] end]
        lappend out [xsearch $rd -get @to] [string is entier -strict [xsearch $rd read -get @max_date]] \
            [dict get [lindex [::mtd::rows c $cjid] 0] remote_status]
    } -result {romeo@montague.lit/mtproto-* juliet@capulet.lit/balcony 1 read} -match glob

test mtdirect-ttl-delete-and-flush-go-inside-the-seal \
    {set_ttl, retract and clear_history are Telegram's service messages inside the seal: a ttl notice and the timer on both sides, the row retracted at the peer, the history archived at the peer} \
    {*}$::mtd::common -body {
        lassign [::mtd::ready] cjid djid
        c mtproto set_ttl -chat $cjid -seconds 30
        ::mtd::pump
        set out [list [dict get [d mtproto state -chat $djid] ttl]]
        set ts [c message send -chat $cjid -body "gone soon"]
        c message send -chat $cjid -body "stays"
        ::mtd::pump
        lappend out [lmap r [::mtd::rows d $djid] { dict get [d mtproto RowTimer $djid [dict get $r origin_id]] ttl }]
        c message retract -chat $cjid -id [row_id_of c $cjid $ts]
        ::mtd::pump
        lappend out [::mtd::bodies d $djid]
        c mtproto clear_history -chat $cjid
        ::mtd::pump
        lappend out [llength [::mtd::rows d $djid]] [llength [::mtd::rows c $cjid]]
    } -result {30 {30 30} {{} stays} 0 0}

test mtdirect-rekey-keeps-the-chat-and-its-picture \
    {a re-key (RequestKey, AcceptKey, CommitKey, Noop inside the seal) changes the key on both ends: messages go on both ways, rekeyed_at is set, and the key's picture and emoji stay the first key's} \
    {*}$::mtd::common -body {
        lassign [::mtd::ready] cjid djid
        set before [c mtproto fingerprint -chat $cjid]
        set fp0 [dict get [c mtproto Describe $cjid] fp]
        c mtproto rekey -chat $cjid
        ::mtd::pump
        c message send -chat $cjid -body "new key"
        ::mtd::pump
        d message send -chat $djid -body "new key too"
        ::mtd::pump
        list [expr {[dict get [c mtproto Describe $cjid] fp] != $fp0}] \
            [expr {[dict get [c mtproto Describe $cjid] fp] == [dict get [d mtproto Describe $djid] fp]}] \
            [expr {[dict get [c mtproto state -chat $cjid] rekeyed_at] > 0}] \
            [expr {[dict get [d mtproto state -chat $djid] rekeyed_at] > 0}] \
            [expr {[c mtproto fingerprint -chat $cjid] eq $before}] \
            [::mtd::bodies d $djid] [::mtd::bodies c $cjid]
    } -result {1 1 1 1 1 {{new key} {new key too}} {{new key} {new key too}}}

test mtdirect-a-hundred-messages-rekey-by-themselves \
    {after 100 messages sealed under one key the engine starts a re-key by itself, as Telegram does (perfect forward secrecy); the chat goes on} \
    {*}$::mtd::common -body {
        lassign [::mtd::ready] cjid djid
        set fp0 [dict get [c mtproto Describe $cjid] fp]
        for {set i 0} {$i < 101} {incr i} {
            c message send -chat $cjid -body "m$i"
            ::mtd::pump
        }
        d message send -chat $djid -body "after"
        ::mtd::pump
        list [expr {[dict get [c mtproto Describe $cjid] fp] != $fp0}] \
            [llength [::mtd::rows d $djid]] [lindex [::mtd::bodies c $cjid] end]
    } -result {1 102 after}

test mtdirect-end-and-forget \
    {end: <end delete_history='false'/>, both sides ended (owner here, peer there), rows kept; a send after it fails; forget on a second chat asks the peer to delete: its rows leave the chat} \
    {*}$::mtd::common -body {
        lassign [::mtd::ready] cjid djid
        c message send -chat $cjid -body "kept"
        ::mtd::pump
        c mtproto end -chat $cjid
        ::mtd::pump
        set out [list [dict get [c mtproto state -chat $cjid] reason] [dict get [d mtproto state -chat $djid] state] \
            [dict get [d mtproto state -chat $djid] reason] [::mtd::bodies d $djid] \
            [::mtd::code {c message send -chat $cjid -body "late"}]]
        lassign [::mtd::ready] cjid2 djid2
        c message send -chat $cjid2 -body "forget me"
        ::mtd::pump
        c mtproto forget -chat $cjid2
        ::mtd::pump
        lappend out [dict get [d mtproto state -chat $djid2] state] [llength [::mtd::rows d $djid2]] \
            [xsearch [lindex [::mtd::wrote c iq end] end] end -get @delete_history]
    } -result {owner ended peer kept {MTPROTO NOT_READY} ended 0 true}

# ---- verification ------------------------------------------------------------

test mtdirect-verify-is-the-users \
    {a new chat is unverified; verify before the key is {MTPROTO NO_KEY}; after the comparison verify 1 is kept (state, row, <State> -verified 1) and may be taken back} \
    {*}$::mtd::common -body {
        c mtproto start -jid romeo@montague.lit -command {set ::mtd::started}
        ::mtd::pump
        set cjid $::mtd::started
        set out [list [::mtd::code {c mtproto verify -chat $cjid -verified 1}]]
        set djid [dict get [::mtd::last mtproto <Request> romeo@montague.lit] -chat]
        d mtproto accept -chat $djid
        ::mtd::pump
        lappend out [dict get [c mtproto state -chat $cjid] verified] [c mtproto verify -chat $cjid -verified 1] \
            [dict get [c mtproto state -chat $cjid] verified] [dict get [::mtd::entry c $cjid] mtproto_verified] \
            [dict get [::mtd::last mtproto <State> juliet@capulet.lit] -verified] \
            [dict get [d mtproto state -chat $djid] verified]
        c mtproto LoadChats
        lappend out [dict get [c mtproto state -chat $cjid] verified] [c mtproto verify -chat $cjid -verified 0]
    } -result {{MTPROTO NO_KEY} 0 1 1 1 1 0 1 0}

test mtdirect-the-chat-survives-a-restart \
    {the chat's key, counters and device come back from the store: after both modules reload, messages go on both ways} \
    {*}$::mtd::common -body {
        lassign [::mtd::ready] cjid djid
        c message send -chat $cjid -body "before"
        ::mtd::pump
        c mtproto LoadChats
        d mtproto LoadChats
        c message send -chat $cjid -body "after"
        ::mtd::pump
        d message send -chat $djid -body "back"
        ::mtd::pump
        list [::mtd::bodies d $djid] [lindex [::mtd::bodies c $cjid] end] [dict get [c mtproto state -chat $cjid] device]
    } -result {{before after back} back romeo@montague.lit/garden}

test mtdirect-accept-needs-the-creator-online \
    {the creator's device offline: accept fails with the error text, the offer stays; once it is back the accept goes through} \
    {*}$::mtd::common -body {
        c mtproto start -jid romeo@montague.lit -command {set ::mtd::started}
        ::mtd::pump
        set djid [dict get [::mtd::last mtproto <Request> romeo@montague.lit] -chat]
        ::mtd::offline c
        set ::mtd::why ""
        d mtproto accept -chat $djid -onerror {set ::mtd::why}
        ::mtd::pump
        set out [list [string match *service-unavailable* $::mtd::why] [dict get [d mtproto state -chat $djid] state]]
        ::mtd::online c
        d mtproto accept -chat $djid
        ::mtd::pump
        lappend out [dict get [d mtproto state -chat $djid] state] [dict get [c mtproto state -chat $::mtd::started] state]
    } -result {1 offered ready ready}

cleanupTests
