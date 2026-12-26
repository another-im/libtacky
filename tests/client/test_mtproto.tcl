# tacky_mtproto (tacky/xmpp/encryption/mtproto/mtproto.tcl): Telegram-style secret chats
# over a gateway, https://ns.another.im/mtproto/1 (docs/protocol/mtproto-1.md).
# Three clients on mock connections -- juliet's devices c (balcony) and e
# (tomb), romeo's d (garden) -- and this file playing both servers, the
# account's upload service and a fake gateway at tg.example that stands in
# for Telegram: what one device's chat sends (opaque data) is what the other
# device's chat receives, so every key, seal and sequence number is the two
# real engines' (tacky::xmpp::mtproto) and the gateway only relays.
# protocols: mtproto
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

namespace eval ::mtg {
    variable NS https://ns.another.im/mtproto/1
    variable GW tg.example
    # client -> {full JID, Telegram user, XMPP bare}
    variable Dev {
        c {juliet@capulet.lit/balcony juliet juliet@capulet.lit}
        e {juliet@capulet.lit/tomb    juliet juliet@capulet.lit}
        d {romeo@montague.lit/garden  romeo  romeo@montague.lit}
    }
    # Telegram's known good 2048-bit prime (security_guidelines), g 3.
    variable P [binary decode hex [string cat \
        C71CAEB9C6B1C9048E6C522F70F13F73980D40238E3E21C14934D037563D930F \
        48198A0AA7C14058229493D22530F4DBFA336F6E0AC925139543AED44CCE7C37 \
        20FD51F69458705AC68CD4FE6B6B13ABDC9746512969328454F18FAF8C595F64 \
        2477FE96BB2A941D5BCD1D4AC8CC49880708FA9B378E3C4F3A9060BEE67CF9A4 \
        A4A695811051907E162753B56B0F6B410DBA74D8A84B2A14B3144E0EF1284754 \
        FD17ED950D5965B4B9DD46582DB1178D169C6BC465B0D6FF9CA3928FEF5B9AE4 \
        E418FC15E83EBEA0F87FA9FF5EED70050DED2849F47BF959D956850CE929851F \
        0D8115F635B105EE2E4E15D04B2454BF6F4FADF034B10403119CD8E3B92FCC5B]]
    # chat id -> {creator U recipient U owner(creator) FULL owner(recipient) FULL
    #             g_a B64 offered {clients} seq {U n}}
    variable Chats
    variable NextChat 7000
    variable NextFile 900000
    variable NextIq 0
    # The upload service's blobs, GET url -> bytes; Telegram's files, id -> GET url.
    variable Blobs
    variable Files
    # Every iq the gateway received, in order, as {client stanza}.
    variable Got
    # Answers of the devices to the gateway's iqs: id -> stanza.
    variable Answers
    # Knobs: refuse the next N <send>s with service-unavailable; hold deliveries.
    variable RefuseSends 0
    variable Features 1
    variable Handled
    # Deliveries to these clients are dropped (a peer's app gone quiet).
    variable Deaf {}
    # Hold every <accept/> unanswered, as {client stanza} (an answer lost).
    variable HoldAccept 0
    variable HeldAccepts {}
}

proc ::mtg::full {cl} { lindex [dict get $::mtg::Dev $cl] 0 }
proc ::mtg::user {cl} { lindex [dict get $::mtg::Dev $cl] 1 }
proc ::mtg::devicesOf {user} {
    set out {}
    dict for {cl d} $::mtg::Dev {
        if {[lindex $d 1] eq $user && [info commands ::$cl] ne ""} { lappend out $cl }
    }
    return $out
}
proc ::mtg::other {u} { expr {$u eq "juliet" ? "romeo" : "juliet"} }
proc ::mtg::clientOf {full} {
    dict for {cl d} $::mtg::Dev { if {[lindex $d 0] eq $full} { return $cl } }
    return ""
}

proc ::mtg::reset {} {
    variable Chats; variable Blobs; variable Files; variable Got; variable Answers; variable Handled
    set Chats [dict create]
    array unset Blobs; array set Blobs {}
    array unset Files; array set Files {}
    set Got {}
    array unset Answers; array set Answers {}
    set Handled {}
    set ::mtg::NextChat 7000
    set ::mtg::RefuseSends 0
    set ::mtg::Features 1
    set ::mtg::Deaf {}
    set ::mtg::HoldAccept 0
    set ::mtg::HeldAccepts {}
}

# An iq from the gateway (from FROM) to a device.
proc ::mtg::deliver {cl from payload} {
    set id gw[incr ::mtg::NextIq]
    if {$cl in $::mtg::Deaf} { return $id }
    $cl conn feed [j iq -type set -id $id -from $from -to [full $cl] { j #as-is $payload }]
    return $id
}

proc ::mtg::answer {cl iq type {payload ""}} {
    set st [j iq -type $type -id [xsearch $iq -get @id] -from [xsearch $iq -get @to] -to [full $cl] {
        if {$payload ne ""} { j #as-is $payload }
    }]
    $cl conn feed $st
}

proc ::mtg::refuse {cl iq cond {app ""}} {
    set e [j error -type cancel {
        j $cond -ns urn:ietf:params:xml:ns:xmpp-stanzas
        if {$app ne ""} { j #as-is $app }
    }]
    answer $cl $iq error $e
}

# The chat id and the sending side's Telegram user of an iq to <peer>+e2e-N@GW.
proc ::mtg::chatOf {iq} {
    regexp {\+e2e-(-?[0-9]+)@} [xsearch $iq -get @to] -> id
    return $id
}

proc ::mtg::sideOf {id cl} {
    set c [dict get $::mtg::Chats $id]
    if {[dict get $c creator] eq [user $cl]} { return creator }
    return recipient
}

# Every pending stanza and transfer, until a round moves nothing.
proc ::mtg::pump {{rounds 60}} {
    set moved 1
    for {set i 0} {$i < $rounds && $moved} {incr i} {
        update
        set moved 0
        foreach cl {c d e} {
            if {[info commands ::$cl] eq ""} continue
            set written [$cl conn get_written]
            $cl conn clear
            foreach s $written {
                set moved 1
                if {[dict get $s tag] ne "iq"} continue
                ::mtg::iq $cl $s
            }
        }
        update
        if {[::mtg::transfers]} { set moved 1 }
    }
}

proc ::mtg::transfers {} {
    set moved 0
    foreach e $::_emitted {
        if {[lindex $e 0] ne "file" || [lindex $e 1] ne "<Transfer>"} continue
        set d [lrange $e 2 end]
        set tok [dict get $d -id]
        if {$tok in $::mtg::Handled} continue
        lappend ::mtg::Handled $tok
        set moved 1
        if {[dict get $d -method] eq "PUT"} {
            set f [open [dict get $d -path] rb]; set bytes [read $f]; close $f
            set ::mtg::Blobs([string map {/put/ /get/} [dict get $d -url]]) $bytes
            tacky file transfer_done -id $tok -status 201 -error ""
        } else {
            set url [dict get $d -url]
            if {![info exists ::mtg::Blobs($url)]} {
                tacky file transfer_done -id $tok -status 404 -error ""
                continue
            }
            set f [open [dict get $d -path] wb]; puts -nonewline $f $::mtg::Blobs($url); close $f
            tacky file transfer_done -id $tok -status 200 -error ""
        }
    }
    return $moved
}

proc ::mtg::iq {cl s} {
    variable NS
    variable GW
    set to [xsearch $s -get @to]
    set type [xsearch $s -get @type]
    set domain [lindex [split [lindex [split $to /] 0] @] end]
    set server [lindex [split [full $cl] @/] 1]
    # The device's answers to the gateway's own iqs.
    if {$type in {result error}} {
        set ::mtg::Answers([xsearch $s -get @id]) $s
        return
    }
    # The account's server: its upload service.
    if {$to eq $server || $to eq "upload.$server"} {
        set q [lindex [dict get $s children] 0]
        switch -- [dict getdef $q ns ""] {
            http://jabber.org/protocol/disco#items {
                answer $cl $s result [j query -ns http://jabber.org/protocol/disco#items {
                    j item -jid upload.$server
                }]
            }
            http://jabber.org/protocol/disco#info {
                answer $cl $s result [j query -ns http://jabber.org/protocol/disco#info {
                    j feature -var urn:xmpp:http:upload:0
                }]
            }
            urn:xmpp:http:upload:0 {
                set name [xsearch $q -get @filename]
                set n [incr ::mtg::NextIq]
                answer $cl $s result [j slot -ns urn:xmpp:http:upload:0 {
                    j put -url https://upload.$server/put/$n/$name
                    j get -url https://upload.$server/get/$n/$name
                }]
            }
            default { refuse $cl $s service-unavailable }
        }
        return
    }
    if {$domain ne $GW} return
    lappend ::mtg::Got [list $cl $s]
    set q [lindex [dict get $s children] 0]
    if {[dict getdef $q ns ""] eq "http://jabber.org/protocol/disco#info"} {
        answer $cl $s result [j query -ns http://jabber.org/protocol/disco#info {
            j identity -category gateway -type telegram
            j feature -var http://jabber.org/protocol/disco#info
            j feature -var jabber:iq:register
            if {$::mtg::Features} { j feature -var $::mtg::NS }
        }]
        return
    }
    switch -- [dict get $q tag] {
        dh-config {
            answer $cl $s result [j dh-config -ns $NS -version 3 -g 3 \
                -p [binary encode base64 $::mtg::P] \
                -random [binary encode base64 [::tacky::crypto::random 256]]]
        }
        request {
            set id [incr ::mtg::NextChat]
            set peerUser [lindex [split $to @] 0]
            dict set ::mtg::Chats $id [dict create creator [user $cl] recipient $peerUser \
                owner_creator [full $cl] owner_recipient "" g_a [xsearch $q -get @g_a] \
                offered {} seq {juliet 0 romeo 0} hash [expr {$id * 31}]]
            answer $cl $s result [j chat -ns $NS -id $id -access_hash [expr {$id * 31}] \
                -date [clock seconds] -state waiting -admin me]
            foreach dev [devicesOf $peerUser] {
                dict set ::mtg::Chats $id offered [concat [dict get $::mtg::Chats $id offered] $dev]
                deliver $dev "[user $cl]+e2e-$id@$GW" [j offer -ns $NS -id $id \
                    -access_hash [expr {$id * 31}] -admin 101 -date [clock seconds] \
                    -g_a [xsearch $q -get @g_a]]
            }
        }
        accept {
            if {$::mtg::HoldAccept} {
                lappend ::mtg::HeldAccepts [list $cl $s]
                return
            }
            set id [chatOf $s]
            set c [dict get $::mtg::Chats $id]
            if {[dict get $c owner_recipient] ne ""} {
                refuse $cl $s conflict [j accepted-elsewhere -ns $NS \
                    -owner [lindex [split [dict get $c owner_recipient] /] 1]]
                return
            }
            dict set ::mtg::Chats $id owner_recipient [full $cl]
            answer $cl $s result [j chat -ns $NS -id $id -state ready -date [clock seconds]]
            set creatorDev [clientOf [dict get $c owner_creator]]
            # Every item a gateway queues is numbered (a state and a read too).
            set n [dict get $c seq [dict get $c creator]]
            dict set ::mtg::Chats $id seq [dict get $c creator] [incr n]
            deliver $creatorDev "[user $cl]+e2e-$id@$GW" [j state -ns $NS -seq $n -kind ready \
                -g_a_or_b [xsearch $q -get @g_b] -key_fingerprint [xsearch $q -get @key_fingerprint] \
                -date [clock seconds]]
            foreach dev [dict get $c offered] {
                if {$dev eq $cl} continue
                deliver $dev "[dict get $c creator]+e2e-$id@$GW" [j state -ns $NS -kind elsewhere \
                    -owner [lindex [split [full $cl] /] 1]]
            }
        }
        send - service {
            set id [chatOf $s]
            set c [dict get $::mtg::Chats $id]
            set side [sideOf $id $cl]
            if {[dict get $c owner_$side] ne [full $cl]} {
                refuse $cl $s not-allowed [j not-owner -ns $NS]
                return
            }
            if {[dict get $q tag] eq "send" && $::mtg::RefuseSends > 0} {
                incr ::mtg::RefuseSends -1
                refuse $cl $s service-unavailable
                return
            }
            set fileOut ""
            set fileIn ""
            set f [xsearch $q file -get node]
            if {$f ne ""} {
                set fid [incr ::mtg::NextFile]
                set ::mtg::Files($fid) [xsearch $f -get @url]
                set fileOut [j file -id $fid -access_hash 5 -size [xsearch $f -get @size] -dc_id 2 \
                    -key_fingerprint [xsearch $f -get @key_fingerprint]]
                set fileIn $fileOut
            }
            answer $cl $s result [j sent -ns $NS -date [clock seconds] {
                if {$fileOut ne ""} { j #as-is $fileOut }
            }]
            set other [expr {$side eq "creator" ? "recipient" : "creator"}]
            set dest [clientOf [dict get $c owner_$other]]
            if {$dest eq ""} return
            set ou [other [user $cl]]
            set n [dict get $c seq $ou]
            dict set ::mtg::Chats $id seq $ou [incr n]
            deliver $dest "[user $cl]+e2e-$id@$GW" [j [expr {[dict get $q tag] eq "send" ? "message" : "service"}] \
                -ns $NS -seq $n -random_id [xsearch $q -get @random_id] -date [clock seconds] -qts $n {
                    j data -body [xsearch $q data -get body]
                    if {$fileIn ne ""} { j #as-is $fileIn }
                }]
        }
        read - typing - discard {
            set id [chatOf $s]
            set c [dict get $::mtg::Chats $id]
            set side [sideOf $id $cl]
            answer $cl $s result
            set other [expr {$side eq "creator" ? "recipient" : "creator"}]
            set dest [clientOf [dict get $c owner_$other]]
            if {$dest eq ""} return
            set ou [other [user $cl]]
            set n [dict get $c seq $ou]
            if {[dict get $q tag] ne "typing"} { dict set ::mtg::Chats $id seq $ou [incr n] }
            switch -- [dict get $q tag] {
                read { set p [j read -ns $NS -seq $n -max_date [xsearch $q -get @max_date] -date [clock seconds]] }
                typing { set p [j typing -ns $NS] }
                discard {
                    set p [j state -ns $NS -seq $n -kind discarded \
                        -history_deleted [xsearch $q -get @delete_history] -reason peer]
                }
            }
            deliver $dest "[user $cl]+e2e-$id@$GW" $p
        }
        file {
            set fid [xsearch $q -get @id]
            if {![info exists ::mtg::Files($fid)]} {
                refuse $cl $s item-not-found
                return
            }
            answer $cl $s result [j file -ns $NS -url $::mtg::Files($fid) \
                -size [string length $::mtg::Blobs($::mtg::Files($fid))]]
        }
        resume - chats {
            answer $cl $s result [j chats -ns $NS {
                dict for {id c} $::mtg::Chats {
                    foreach side {creator recipient} {
                        set o [dict get $c owner_$side]
                        if {$o eq ""} continue
                        if {[dict get $q tag] eq "resume" && $o ne [full $cl]} continue
                        j chat -id $id -peer [dict get $c [expr {$side eq "creator" ? "recipient" : "creator"}]] \
                            -owner [lindex [split $o /] 1] -state ready -date 1
                    }
                }
            }]
        }
        default { refuse $cl $s feature-not-implemented }
    }
}

# The gateway iqs one client sent, by first child's tag.
proc ::mtg::sent {cl tag} {
    set out {}
    foreach g $::mtg::Got {
        lassign $g from s
        if {$from ne $cl} continue
        if {[dict get [lindex [dict get $s children] 0] tag] eq $tag} { lappend out $s }
    }
    return $out
}

proc ::mtg::events {module event {acc ""}} {
    set out {}
    foreach e $::_emitted {
        if {[lindex $e 0] ne $module || [lindex $e 1] ne $event} continue
        set d [lrange $e 2 end]
        if {$acc ne "" && [dict exists $d -acc] && [dict get $d -acc] ne $acc} continue
        lappend out $d
    }
    return $out
}
proc ::mtg::last {module event {acc ""}} { lindex [events $module $event $acc] end }

proc ::mtg::code {script} {
    if {![catch {uplevel 1 $script} msg opts]} { return "no error: $msg" }
    return [dict get $opts -errorcode]
}

proc ::mtg::entry {cl jid} {
    foreach e [$cl chatlist get] {
        if {[dict get $e jid] eq $jid} { return $e }
    }
    return ""
}

proc ::mtg::rows {cl chat} {
    lmap r [$cl message messagestore rows $chat] {
        if {[dict get $r kind] ne "message" || [dict get $r notice] ne ""} continue
        set r
    }
}
proc ::mtg::bodies {cl chat} { lmap r [rows $cl $chat] { dict get $r body } }

# c starts a chat with romeo, d accepts it: answers juliet's chat JID.
proc ::mtg::ready {} {
    set ::mtg::started ""
    c mtproto start -jid romeo@tg.example -command {set ::mtg::started}
    pump
    set rjid [lindex [dict get [last mtproto <Request> romeo@montague.lit] -chat] 0]
    d mtproto accept -chat $rjid
    pump
    return $::mtg::started
}

proc ::mtg::idOf {cjid} {
    regexp {e2e-(-?[0-9]+)@} $cjid -> id
    return $id
}

proc ::mtg::peerChat {cjid} {
    regexp {e2e-(-?[0-9]+)@} $cjid -> id
    return juliet+e2e-$id@tg.example
}

# The clients' owner: the backend under the ::tacky driver, whose transfer
# object takes the host's answers (`file transfer_done`) and whose settings
# the installation's are.
proc ::mtg::owner {args} { [info object namespace ::tacky]::backend {*}$args }

set ::mtg::common [tacky_env -mock conn -capture-emit 1 -backend-args {-transfer host} \
    -backend-client {-host capulet.lit -port 5222 -username juliet -password pass -resource balcony \
        -owner ::mtg::owner} \
    -extra-setup {
        set ::mtg::dir [makeDirectory mtproto]
        foreach cl {d e} {
            file mkdir [file join $::mtg::dir $cl data] [file join $::mtg::dir $cl cache]
        }
        tacky_client d -host montague.lit -port 5222 -username romeo -password pass -resource garden -owner ::mtg::owner \
            -data-dir [file join $::mtg::dir d data] -cache-dir [file join $::mtg::dir d cache]
        tacky_client e -host capulet.lit -port 5222 -username juliet -password pass -resource tomb -owner ::mtg::owner \
            -data-dir [file join $::mtg::dir e data] -cache-dir [file join $::mtg::dir e cache]
        foreach cl {c d e} {
            $cl conn configure -bound-jid [::mtg::full $cl]
            $cl conn fire_ready 0
            $cl conn clear
        }
        foreach {cl contact} {c romeo@tg.example e romeo@tg.example d juliet@tg.example} {
            [$cl store] commit [list \
                [::tacky::core::storage::op_roster_put [$cl account_id] tg.example -subscription both -name Telegram] \
                [::tacky::core::storage::op_roster_put [$cl account_id] $contact -subscription both \
                    -name [string totitle [lindex [split $contact @] 0]]]]
        }
        # Each device has asked the gateway's disco#info, as OnReady does
        # for every gateway of its roster: only a domain that carries the
        # feature speaks for secret chats (AUDIT 2026-10-25 #16).
        ::mtg::reset
        foreach cl {c d e} { $cl mtproto DiscoDomain tg.example "" }
        ::mtg::pump
        ::mtg::reset
        set ::_emitted {}
    } -extra-cleanup {
        catch {d destroy}
        catch {e destroy}
        catch {[c cget -owner] setting set -key mtproto_enabled -value ""}
        catch {[c cget -owner] setting set -key notify_delay_ms -value ""}
        removeDirectory mtproto
    }]

# ---- start, offer, accept ----------------------------------------------------

test mtproto-start-requests-and-goes-ready-on-the-accept \
    {start: disco of the gateway, dh-config, <request> with g_a to the contact, a kind mtproto row `requested`; the peer's accept makes both ready with one key} \
    {*}$::mtg::common -body {
        c mtproto start -jid romeo@tg.example -command {set ::mtg::started}
        ::mtg::pump
        set cjid $::mtg::started
        set req [lindex [::mtg::sent c request] 0]
        set out [list [llength [::mtg::sent c dh-config]] [xsearch $req -get @to] \
            [expr {[string length [binary decode base64 [xsearch $req request -get @g_a]]] > 0}] \
            [regexp {^romeo\+e2e-[0-9]+@tg.example$} $cjid] [dict get [c mtproto state -chat $cjid] state]]
        set e [::mtg::entry c $cjid]
        lappend out [dict get $e kind] [dict get $e peer] [dict get $e mtproto_state] [dict get $e name]
        set r [::mtg::last mtproto <Request> romeo@montague.lit]
        lappend out [dict get $r -chat] [dict get $r -name] [dict get [::mtg::entry d [dict get $r -chat]] mtproto_state]
        d mtproto accept -chat [dict get $r -chat]
        ::mtg::pump
        set cs [c mtproto state -chat $cjid]
        set ds [d mtproto state -chat [dict get $r -chat]]
        lappend out [dict get $cs state] [dict get $ds state] [dict get $cs role] [dict get $ds role] \
            [expr {[dict get $cs key_hash] ne "" && [dict get $cs key_hash] eq [dict get $ds key_hash]}] \
            [expr {[dict get $cs emoji] eq [dict get $ds emoji]}] [llength [dict get $cs emoji]] \
            [dict get $cs owner] [dict get $ds owner]
    } -result [list 1 romeo@tg.example 1 1 requested mtproto romeo@tg.example requested Romeo \
        juliet+e2e-7001@tg.example Juliet offered ready ready creator recipient 1 1 5 balcony garden]

test mtproto-start-is-refused-for-what-cannot-have-one \
    {start: a contact of no gateway is {MTPROTO REFUSED unsupported}; a gateway without the feature answers -onerror; mtproto_enabled 0 refuses and withdraws the feature} \
    {*}$::mtg::common -body {
        set out [list [::mtg::code {c mtproto start -jid nurse@capulet.lit}]]
        set ::mtg::Features 0
        set [c mtproto info vars DomainFeat] [dict create]
        set ::mtg::why ""
        c mtproto start -jid romeo@tg.example -command {set ::mtg::started} -onerror {set ::mtg::why}
        ::mtg::pump
        lappend out [string match "*does not relay*" $::mtg::why] [llength [::mtg::sent c request]]
        [c cget -owner] setting set -key mtproto_enabled -value 0
        c mtproto OnSetting mtproto_enabled 0
        lappend out [::mtg::code {c mtproto start -jid romeo@tg.example}] \
            [expr {"https://ns.another.im/mtproto/1" in [set [lindex [c.caps info vars features] 0]]}]
    } -result {{MTPROTO REFUSED unsupported} 1 0 {MTPROTO REFUSED disabled} 0}

test mtproto-a-refusal-without-onerror-is-a-method-error \
    {with a -command and no -onerror, a gateway without the feature is an error <MethodError> naming mtproto start; it was only logged} \
    {*}$::mtg::common -body {
        set ::mtg::Features 0
        set [c mtproto info vars DomainFeat] [dict create]
        set ::mtg::started NONE
        set me [method_errors {
            c mtproto start -jid romeo@tg.example -command {set ::mtg::started}
            ::mtg::pump
        }]
        set e [lindex $me 0]
        list $::mtg::started [llength $me] [dict get $e -module] [dict get $e -method] \
            [expr {[dict get $e -acc] ne ""}] [string match "*does not relay*" [dict get $e -message]]
    } -result {NONE 1 mtproto start 1 1}

test mtproto-decline-discards-and-drops-the-row \
    {decline: <discard> to the chat, the offered row gone (chatlist <Remove>), the asker told it was discarded} \
    {*}$::mtg::common -body {
        c mtproto start -jid romeo@tg.example -command {set ::mtg::started}
        ::mtg::pump
        set rjid [dict get [::mtg::last mtproto <Request> romeo@montague.lit] -chat]
        d mtproto decline -chat $rjid
        ::mtg::pump
        list [xsearch [lindex [::mtg::sent d discard] 0] -get @to] [::mtg::entry d $rjid] \
            [d mtproto isChat $rjid] [dict get [c mtproto state -chat $::mtg::started] state] \
            [dict get [c mtproto state -chat $::mtg::started] reason] \
            [::mtg::code {d mtproto accept -chat $rjid}]
    } -result {juliet+e2e-7001@tg.example {} 0 ended peer {MTPROTO NO_REQUEST}}

test mtproto-an-offer-from-no-gateway-is-refused \
    {an <offer> from a domain we are not subscribed to as a transport is answered forbidden and leaves no row} \
    {*}$::mtg::common -body {
        set id [::mtg::deliver d mallory+e2e-9@evil.example [j offer -ns https://ns.another.im/mtproto/1 \
            -id 9 -access_hash 1 -admin 1 -date 1 -g_a [binary encode base64 abc]]]
        ::mtg::pump
        set a $::mtg::Answers($id)
        list [xsearch $a -get @type] [xsearch $a error forbidden -get tag] \
            [d mtproto isChat mallory+e2e-9@evil.example] [llength [::mtg::events mtproto <Request>]]
    } -result {error forbidden 0 0}

# Until 1.2.0 the parser read `tg.example?x@evil.example` as the bare gateway
# domain tg.example with a ?query (the review of 2026-11-07, H1): a user
# named so must not pass as the gateway's user, nor as the gateway.
test mtproto-an-offer-from-a-lookalike-of-the-gateway-is-refused \
    {an <offer> from a user whose localpart holds a ? (tg.example?x at evil.example) is from no transport user of ours: answered forbidden, no row, no <Request>} \
    {*}$::mtg::common -body {
        set id [::mtg::deliver d tg.example?x+e2e-9@evil.example [j offer -ns https://ns.another.im/mtproto/1 \
            -id 9 -access_hash 1 -admin 1 -date 1 -g_a [binary encode base64 abc]]]
        ::mtg::pump
        set a $::mtg::Answers($id)
        list [xsearch $a -get @type] [xsearch $a error forbidden -get tag] \
            [d mtproto isChat tg.example?x+e2e-9@evil.example] [llength [::mtg::events mtproto <Request>]] \
            [d mtproto Capable tg.example?x@evil.example]
    } -result {error forbidden 0 0 0}

test mtproto-a-ready-state-for-an-accepted-chat-changes-nothing \
    {a gateway that lost the answer to an <accept/> queues <state kind='ready'> for the chat: while the accept is in flight it is answered result (not <not-owner/>) and the accept's own answer makes the chat ready with the key; for a chat ready already it is answered result and the state, the key and the messages both ways are unchanged} \
    {*}$::mtg::common -body {
        c mtproto start -jid romeo@tg.example -command {set ::mtg::started}
        ::mtg::pump
        set cjid $::mtg::started
        set rjid [dict get [::mtg::last mtproto <Request> romeo@montague.lit] -chat]
        set ::mtg::HoldAccept 1
        d mtproto accept -chat $rjid
        ::mtg::pump
        set held [lindex $::mtg::HeldAccepts 0]
        set id [::mtg::deliver d $rjid [j state -ns https://ns.another.im/mtproto/1 -seq 1 -kind ready -date 1]]
        ::mtg::pump
        set a $::mtg::Answers($id)
        set out [list [llength $::mtg::HeldAccepts] [xsearch $a -get @type] [xsearch $a error not-owner -get tag] \
            [dict get [d mtproto state -chat $rjid] state]]
        set ::mtg::HoldAccept 0
        ::mtg::iq {*}$held
        ::mtg::pump
        set ds [d mtproto state -chat $rjid]
        set cs [c mtproto state -chat $cjid]
        lappend out [dict get $ds state] [dict get $cs state] \
            [expr {[dict get $ds key_hash] ne "" && [dict get $ds key_hash] eq [dict get $cs key_hash]}]
        set id [::mtg::deliver d $rjid [j state -ns https://ns.another.im/mtproto/1 -seq 2 -kind ready -date 1]]
        ::mtg::pump
        set ds2 [d mtproto state -chat $rjid]
        lappend out [xsearch $::mtg::Answers($id) -get @type] [dict get $ds2 state] \
            [expr {[dict get $ds2 key_hash] eq [dict get $ds key_hash]}]
        # The gateway's counter for romeo's side goes on from the two states.
        regexp {e2e-(-?[0-9]+)@} $rjid -> chatId
        dict set ::mtg::Chats $chatId seq romeo 2
        c message send -chat $cjid -body "still here"
        ::mtg::pump
        d message send -chat $rjid -body "and here"
        ::mtg::pump
        lappend out [expr {"still here" in [::mtg::bodies d $rjid]}] [expr {"and here" in [::mtg::bodies c $cjid]}]
    } -result {1 result {} offered ready ready 1 result ready 1 1 1}

test mtproto-a-second-device-is-told-elsewhere \
    {romeo's offer reaches both of juliet's devices; tomb accepts, balcony hears elsewhere: its row goes and `chats` lists the chat as owned by tomb; balcony may still end it, its <discard/> sent} \
    {*}$::mtg::common -body {
        d mtproto start -jid juliet@tg.example -command {set ::mtg::started}
        ::mtg::pump
        set cjid romeo+e2e-7001@tg.example
        set out [list [dict get [::mtg::entry c $cjid] mtproto_state] [dict get [::mtg::entry e $cjid] mtproto_state]]
        e mtproto accept -chat $cjid
        ::mtg::pump
        lappend out [dict get [e mtproto state -chat $cjid] state] [::mtg::entry c $cjid] \
            [dict get [c mtproto state -chat $cjid] state] [dict get [c mtproto state -chat $cjid] owner]
        set l [lindex [c mtproto chats] 0]
        lappend out [dict get $l state] [dict get $l owner] [dict get $l mine] \
            [::mtg::code {c message send -chat $cjid -body "not mine"}] \
            [llength [c message messagestore rows $cjid]]
        # Any device may end it (§2.7): balcony's <discard/> goes to the chat.
        set before [llength [::mtg::sent c discard]]
        lappend out [c mtproto end -chat $cjid]
        ::mtg::pump
        lappend out [expr {[llength [::mtg::sent c discard]] - $before}]
    } -result {offered offered ready {} elsewhere tomb elsewhere tomb 0 {MTPROTO NOT_OWNER} 0 ended 1}

test mtproto-the-gateway-refuses-a-non-owners-send \
    {an iq from the gateway for a chat this device does not hold is answered not-acceptable <not-owner/>} \
    {*}$::mtg::common -body {
        set id [::mtg::deliver c romeo+e2e-55@tg.example [j message -ns https://ns.another.im/mtproto/1 \
            -seq 1 -random_id 5 -date 1 { j data -body [binary encode base64 xyz] }]]
        ::mtg::pump
        set a $::mtg::Answers($id)
        list [xsearch $a -get @type] [xsearch $a error not-acceptable -get tag] \
            [xsearch $a error not-owner -get tag]
    } -result {error not-acceptable not-owner}

# ---- messages --------------------------------------------------------------

test mtproto-send-stores-first-and-the-peer-reads-it \
    {send: the row first (encryption mtproto, origin_id the random_id), <send> with the sealed data, the row sent on the result; the peer stores the text with the same random_id} \
    {*}$::mtg::common -body {
        set cjid [::mtg::ready]
        set rjid [::mtg::peerChat $cjid]
        set ts [c message send -chat $cjid -body "wherefore art thou"]
        set row [lindex [::mtg::rows c $cjid] 0]
        set out [list [dict get $row server_status] [dict get $row encryption]]
        ::mtg::pump
        set s [lindex [::mtg::sent c send] end]
        set row [lindex [::mtg::rows c $cjid] 0]
        set in [lindex [::mtg::rows d $rjid] 0]
        lappend out [dict get $row server_status] [expr {[xsearch $s send -get @random_id] eq [dict get $row origin_id]}] \
            [expr {[string first "wherefore" [binary decode base64 [xsearch $s send data -get body]]] < 0}] \
            [dict get $in body] [dict get $in encryption] [dict get $in from_jid] \
            [expr {[dict get $in origin_id] eq [dict get $row origin_id]}] \
            [dict get [::mtg::entry d $rjid] unread]
    } -result {pending mtproto {} 1 1 {wherefore art thou} mtproto juliet@tg.example 1 1}

test mtproto-a-silent-send-goes-silent-both-ways \
    {send -silent 1: <send silent='true'/> to the gateway and the sealed message's own silent flag, so the sender's and the peer's rows are both silent (hints-0.md)} \
    {*}$::mtg::common -body {
        set cjid [::mtg::ready]
        set rjid [::mtg::peerChat $cjid]
        c message send -chat $cjid -body "hush" -silent 1
        ::mtg::pump
        set s [lindex [::mtg::sent c send] end]
        c message send -chat $cjid -body "loud"
        ::mtg::pump
        set l [lindex [::mtg::sent c send] end]
        list [xsearch $s send -get @silent] [xsearch $l send -get @silent] \
            [lmap r [::mtg::rows c $cjid] { dict get $r silent }] \
            [lmap r [::mtg::rows d $rjid] { dict get $r silent }]
    } -result {true {} {1 0} {1 0}}

test mtproto-a-refused-send-fails-and-retries-the-same-random-id \
    {the gateway refuses a <send>: the row fails (fail_reason mtproto); RetrySend sends the same random_id and data, and the peer gets it once} \
    {*}$::mtg::common -body {
        set cjid [::mtg::ready]
        set ::mtg::RefuseSends 1
        set ts [c message send -chat $cjid -body "again"]
        ::mtg::pump
        set row [lindex [::mtg::rows c $cjid] 0]
        set out [list [dict get $row server_status] [dict get $row fail_reason]]
        set first [lindex [::mtg::sent c send] end]
        c message RetrySend [dict create chat_jid $cjid own_id $ts timestamp $ts body again user 1]
        ::mtg::pump
        set second [lindex [::mtg::sent c send] end]
        lappend out [expr {[xsearch $first send -get @random_id] eq [xsearch $second send -get @random_id]}] \
            [expr {[xsearch $first send data -get body] eq [xsearch $second send data -get body]}] \
            [dict get [lindex [::mtg::rows c $cjid] 0] server_status] \
            [::mtg::bodies d [::mtg::peerChat $cjid]]
    } -result {failed mtproto 1 1 {} again}

test mtproto-a-repeated-seq-is-acked-and-not-stored \
    {a delivery whose seq the device took already is answered result and stores nothing} \
    {*}$::mtg::common -body {
        set cjid [::mtg::ready]
        set rjid [::mtg::peerChat $cjid]
        c message send -chat $cjid -body "once"
        set ::mtg::Got {}
        ::mtg::pump
        set s [lindex [::mtg::sent c send] end]
        set id [::mtg::deliver d $rjid \
            [j message -ns https://ns.another.im/mtproto/1 -seq 1 -random_id [xsearch $s send -get @random_id] \
                -date 1 { j data -body [xsearch $s send data -get body] }]]
        ::mtg::pump
        list [xsearch $::mtg::Answers($id) -get @type] [::mtg::bodies d $rjid]
    } -result {result once}

test mtproto-replies-map-to-random-ids-both-ways \
    {a reply names its target by reply_to_random_id: the peer's row points at the quoted row, and a reply back resolves on our side} \
    {*}$::mtg::common -body {
        set cjid [::mtg::ready]
        set rjid [::mtg::peerChat $cjid]
        set ts [c message send -chat $cjid -body "question"]
        ::mtg::pump
        set rid [dict get [lindex [::mtg::rows c $cjid] 0] origin_id]
        set target [dict get [lindex [::mtg::rows d $rjid] 0] timestamp]
        d message send -chat $rjid -body "answer" -reply_ts $target
        ::mtg::pump
        set back [lindex [::mtg::rows c $cjid] end]
        set dreply [lindex [::mtg::rows d $rjid] end]
        list [expr {[dict get $dreply reply_id] eq $rid}] [dict get $back body] \
            [expr {[dict get $back reply_id] eq $rid}] [dict get $back reply_to]
    } -result {1 answer 1 juliet@capulet.lit}

test mtproto-retract-deletes-at-the-peer-and-retracts-here \
    {retract: DeleteMessages for the peer's app; both rows retracted, never deleted (message <Retracted>, no <Removed>), what they said kept as history} \
    {*}$::mtg::common -body {
        set cjid [::mtg::ready]
        set rjid [::mtg::peerChat $cjid]
        set ts [c message send -chat $cjid -body "regret"]
        c message send -chat $cjid -body "keep"
        ::mtg::pump
        set ::_emitted {}
        set ::mtg::Got {}
        c message retract -chat $cjid -id [row_id_of c $cjid $ts]
        ::mtg::pump
        set rts [dict get [lindex [::mtg::rows d $rjid] 0] timestamp]
        list [::mtg::bodies c $cjid] [::mtg::bodies d $rjid] \
            [lmap r [::mtg::rows d $rjid] { dict get $r retracted }] \
            [llength [::mtg::events message <Retracted> romeo@montague.lit]] \
            [llength [::mtg::events message <Removed>]] [llength [::mtg::sent c service]] \
            [lmap r [d message revisions -chat $rjid -id [row_id_of d $rjid $rts]] { dict get $r body }]
    } -result {{{} keep} {{} keep} {1 0} 1 0 1 {regret {}}}

test mtproto-an-inbound-contact-or-link-that-reads-as-a-number-is-its-text \
    {a contact card with no name (its phone number alone) and a web page link that read as numbers are stored as written: +15551234 keeps its plus, 0x10 is not 16} \
    {*}$::mtg::common -body {
        set cjid [::mtg::ready]
        set rjid [::mtg::peerChat $cjid]
        d mtproto StoreInbound $rjid {random_id 4241 message "" media {_ decryptedMessageMediaContact
            first_name "" last_name "" phone_number +15551234}} [clock seconds] ""
        d mtproto StoreInbound $rjid {random_id 4242 message "" media {_ decryptedMessageMediaWebPage
            url 0x10}} [clock seconds] ""
        lrange [::mtg::bodies d $rjid] end-1 end
    } -result {{ +15551234} 0x10}

test mtproto-what-a-secret-chat-cannot-carry-is-refused \
    {edit, a reaction, a forward, an album and a location are refused {MTPROTO REFUSED <what>}, nothing sent} \
    {*}$::mtg::common -body {
        set cjid [::mtg::ready]
        set ts [c message send -chat $cjid -body "fixed"]
        ::mtg::pump
        set ::mtg::Got {}
        list [::mtg::code {c message edit -chat $cjid -id [row_id_of c $cjid $ts] -body "x"}] \
            [::mtg::code {c message react -chat $cjid -id [row_id_of c $cjid $ts] -emoji 👍}] \
            [::mtg::code {c message forward -chat $cjid -id [row_id_of c $cjid $ts] -to romeo@tg.example}] \
            [::mtg::code {c message send_album -chat $cjid -files {{path a} {path b}}}] \
            [::mtg::code {c message send_location -acc juliet@capulet.lit -jid $cjid -lat 1 -lon 2}] \
            [llength $::mtg::Got]
    } -result {{MTPROTO REFUSED edit} {MTPROTO REFUSED reaction} {MTPROTO REFUSED forward} {MTPROTO REFUSED album} {MTPROTO REFUSED location} 0}

test mtproto-typing-goes-both-ways \
    {chat_state composing sends <typing on='true'> once; the peer hears mtproto <Typing>; paused sends on='false'} \
    {*}$::mtg::common -body {
        set cjid [::mtg::ready]
        set ::_emitted {}
        c message chat_state -chat $cjid -state composing
        c message chat_state -chat $cjid -state composing
        ::mtg::pump
        c message chat_state -chat $cjid -state paused
        ::mtg::pump
        list [lmap s [::mtg::sent c typing] { xsearch $s typing -get @on }] \
            [llength [::mtg::events mtproto <Typing> romeo@montague.lit]] \
            [dict get [::mtg::last mtproto <Typing> romeo@montague.lit] -chat]
    } -result {{true false} 2 juliet+e2e-7001@tg.example}

# ---- reads and TTL ------------------------------------------------------------

test mtproto-a-read-goes-out-and-marks-the-senders-row \
    {mark_displayed sends <read max_date> once; the sender's row turns read} \
    {*}$::mtg::common -body {
        set cjid [::mtg::ready]
        set rjid [::mtg::peerChat $cjid]
        c message send -chat $cjid -body "read me"
        ::mtg::pump
        set ts [dict get [lindex [::mtg::rows d $rjid] 0] timestamp]
        d message mark_displayed -chat $rjid -id [row_id_of d $rjid $ts]
        d message mark_displayed -chat $rjid -id [row_id_of d $rjid $ts]
        ::mtg::pump
        list [llength [::mtg::sent d read]] [dict get [lindex [::mtg::rows c $cjid] 0] remote_status] \
            [dict get [d message own_read -chat $rjid] unread]
    } -result {1 read 0}

test mtproto-a-thread-read-tells-the-peer-nothing \
    {a secret chat's messages in no thread read with mark_own_read -general 1: our read point moves, no <read> goes until the host marks them displayed} \
    {*}$::mtg::common -body {
        set cjid [::mtg::ready]
        set rjid [::mtg::peerChat $cjid]
        c message send -chat $cjid -body "read me"
        ::mtg::pump
        set id [row_id_of d $rjid [dict get [lindex [::mtg::rows d $rjid] 0] timestamp]]
        d message mark_own_read -chat $rjid -general 1 -id $id
        ::mtg::pump
        set out [list [dict get [d message own_read -chat $rjid] unread] [llength [::mtg::sent d read]]]
        d message mark_displayed -chat $rjid -id $id
        ::mtg::pump
        lappend out [llength [::mtg::sent d read]]
    } -result {0 0 1}

test mtproto-ttl-starts-at-read-and-the-row-expires \
    {set_ttl 1: a notice on both sides; a message then lives 1 s from its read: the reader's row on mark_displayed, the sender's on <read>, both retracted after (Message.ttl, expires_at while it runs), never deleted} \
    {*}$::mtg::common -body {
        set cjid [::mtg::ready]
        set rjid [::mtg::peerChat $cjid]
        c mtproto set_ttl -chat $cjid -seconds 1
        ::mtg::pump
        set out [list [dict get [d mtproto state -chat $rjid] ttl] \
            [dict get [lindex [lmap r [d message messagestore rows $rjid] {
                if {[dict get $r notice] eq ""} continue; set r}] 0] notice type]]
        c message send -chat $cjid -body "burn"
        ::mtg::pump
        after 1200; update
        lappend out [::mtg::bodies c $cjid] [::mtg::bodies d $rjid]
        set ts [dict get [lindex [::mtg::rows d $rjid] 0] timestamp]
        set served [lindex [d message messagestore get ids $rjid [list $ts]] 0]
        lappend out [dict get $served ttl] [dict exists $served expires_at]
        d message mark_displayed -chat $rjid -id [row_id_of d $rjid $ts]
        ::mtg::pump
        set served [lindex [d message messagestore get ids $rjid [list $ts]] 0]
        lappend out [expr {[dict get $served expires_at] > [clock microseconds]}]
        set ::mtg::tick 0
        after 1300 {set ::mtg::tick 1}
        vwait ::mtg::tick
        lappend out [::mtg::bodies c $cjid] [::mtg::bodies d $rjid] \
            [lmap r [::mtg::rows d $rjid] { dict get $r retracted }] \
            [llength [::mtg::events message <Removed>]]
    } -result {1 mtproto_ttl burn burn 1 0 1 {{}} {{}} 1 0}

# ---- files ---------------------------------------------------------------------

proc ::mtg::mkfile {name bytes} {
    set path [file join $::mtg::dir $name]
    set f [open $path wb]; puts -nonewline $f $bytes; close $f
    return $path
}

# Until the fix of RV26 M9 our own sends in a secret chat left the read
# point where it was.
test mtproto-our-reply-and-our-file-read-what-was-above-them \
    {a message and a file of ours in a secret chat each move the read point to themselves: the peer's message above is read} \
    {*}$::mtg::common -body {
        set cjid [::mtg::ready]
        set rjid [::mtg::peerChat $cjid]
        c message send -chat $cjid -body "read me"
        ::mtg::pump
        set out [list [dict get [d message own_read -chat $rjid] unread]]
        set ts [d message send -chat $rjid -body "read it"]
        ::mtg::pump
        set own [d message own_read -chat $rjid]
        lappend out [dict get $own unread] [expr {[dict get $own timestamp] == $ts}]
        c message send -chat $cjid -body "and this"
        ::mtg::pump
        lappend out [dict get [d message own_read -chat $rjid] unread]
        d message send_file -chat $rjid -path [::mtg::mkfile r.bin [string repeat r 40]]
        ::mtg::pump
        lappend out [dict get [d message own_read -chat $rjid] unread]
    } -result {1 0 1 1 0}

test mtproto-a-file-goes-encrypted-and-is-fetched-when-opened \
    {send_file: the ciphertext (not the bytes) uploaded, <file url size key_fingerprint> in the <send>, no mime in the clear (AUDIT 2026-10-25 #18); the peer's row carries an mtproto: url, not fetched until asked, then the gateway's url downloaded and decrypted to the same bytes} \
    {*}$::mtg::common -body {
        set cjid [::mtg::ready]
        set rjid [::mtg::peerChat $cjid]
        set bytes [string repeat "Romeo, Romeo! " 300]
        set path [::mtg::mkfile letter.txt $bytes]
        c message send_file -chat $cjid -path $path -mime text/plain
        ::mtg::pump
        set s [lindex [::mtg::sent c send] end]
        set f [xsearch [xsearch $s send -get node] file -get node]

        set url [xsearch $f -get @url]
        set out [list [expr {$::mtg::Blobs($url) ne $bytes}] [expr {[string length $::mtg::Blobs($url)] % 16}] \
            [xsearch $f -get @mime] [dict get [lindex [::mtg::rows c $cjid] 0] server_status]]
        set in [lindex [::mtg::rows d $rjid] 0]
        set att [lindex [dict get $in attachments] 0]
        lappend out [regexp {^mtproto:[0-9]+/[0-9a-f]{16}/letter.txt$} [dict get $att url]] [dict get $att size] \
            [llength [::mtg::sent d file]]
        d file download -url [dict get $att url] -auto 1 -command {set ::mtg::auto}
        ::mtg::pump
        lappend out $::mtg::auto [llength [::mtg::sent d file]]
        set ::mtg::got ""
        d file download -url [dict get $att url] -command {set ::mtg::got}
        ::mtg::pump
        set back [d file read -url [dict get $att url]]
        lappend out [llength [::mtg::sent d file]] [expr {$back eq $bytes}]
    } -result [list 1 0 {} {} 1 4200 0 {} 0 1 1]

test mtproto-a-file-whose-key-is-not-its-fingerprints-is-refused \
    {a file reference whose key does not match its key_fingerprint is refused before anything is fetched} \
    {*}$::mtg::common -body {
        set cjid [::mtg::ready]
        set rjid [::mtg::peerChat $cjid]
        c message send_file -chat $cjid -path [::mtg::mkfile a.bin [string repeat x 100]]
        ::mtg::pump
        set att [lindex [dict get [lindex [::mtg::rows d $rjid] 0] attachments] 0]
        set id [::tacky::xmpp::client::mtproto::url_id [dict get $att url]]
        [[d store] db] eval {UPDATE mtproto_file SET key_fingerprint = key_fingerprint + 1 WHERE tg_id = $id}
        set ::_emitted {}
        set ::mtg::got none
        d file download -url [dict get $att url] -command {set ::mtg::got}
        ::mtg::pump
        list $::mtg::got [llength [::mtg::sent d file]] \
            [string match "*fingerprint*" [dict get [::mtg::last file <Update> romeo@montague.lit] -error]]
    } -result {{} 0 1}

# ---- the nudge, forget, restart, exclusions ---------------------------------------

test mtproto-the-nudge-is-an-event-not-a-row \
    {the gateway's offline nudge (a chat message with <notice chat/>) is mtproto <Nudge> for the chat, no row in the contact's chat} \
    {*}$::mtg::common -body {
        c conn feed [j message -type chat -from romeo+e2e-7001@tg.example -to juliet@capulet.lit -id n1 {
            j body -body "New message in your Telegram secret chat"
            j notice -ns https://ns.another.im/mtproto/1
        }]
        update
        set out [list [dict get [::mtg::last mtproto <Nudge>] -chat] [dict get [::mtg::last mtproto <Nudge>] -peer] \
            [llength [c message messagestore rows romeo+e2e-7001@tg.example]] \
            [llength [c message messagestore rows romeo@tg.example]]]
        # Version 0's nudge (from the contact, the chat in <notice chat/>), as
        # an old archive holds it: the same chat, still no row.
        set ::_emitted {}
        c conn feed [j message -type chat -from romeo@tg.example -to juliet@capulet.lit -id n0 {
            j body -body "New message in your Telegram secret chat"
            j notice -ns https://ns.another.im/mtproto-e2e/0 -chat 7002
        }]
        update
        lappend out [dict get [::mtg::last mtproto <Nudge>] -chat] [llength [c message messagestore rows romeo@tg.example]] \
            [c mtproto claimsArchived [j message -type chat -from romeo@tg.example {
                j body -body x; j notice -ns https://ns.another.im/mtproto-e2e/0 -chat 1 }]]
    } -result {romeo+e2e-7001@tg.example romeo@tg.example 0 0 romeo+e2e-7002@tg.example 0 1}

test mtproto-forget-ends-and-archives \
    {forget: <discard delete_history='true'>; the key forgotten, the chat ended; every row on both sides moved to the message archive (message <Cleared>), none deleted} \
    {*}$::mtg::common -body {
        set cjid [::mtg::ready]
        set rjid [::mtg::peerChat $cjid]
        c message send -chat $cjid -body "gone"
        ::mtg::pump
        set ::_emitted {}
        c mtproto forget -chat $cjid
        ::mtg::pump
        list [xsearch [lindex [::mtg::sent c discard] 0] discard -get @delete_history] \
            [dict get [c mtproto state -chat $cjid] state] [llength [::mtg::rows c $cjid]] \
            [lmap r [c message messagestore archived $cjid] { dict get $r body }] \
            [dict get [d mtproto state -chat $rjid] state] [llength [::mtg::rows d $rjid]] \
            [lmap r [d message messagestore archived $rjid] { dict get $r body }] \
            [llength [::mtg::events message <Removed>]] [llength [::mtg::events message <Cleared>]]
    } -result {true ended 0 gone ended 0 gone 0 2}

test mtproto-end-keeps-the-history \
    {end: <discard delete_history='false'>, ended on both sides with the rows kept, sending refused} \
    {*}$::mtg::common -body {
        set cjid [::mtg::ready]
        set rjid [::mtg::peerChat $cjid]
        c message send -chat $cjid -body "farewell"
        ::mtg::pump
        c mtproto end -chat $cjid
        ::mtg::pump
        list [dict get [c mtproto state -chat $cjid] state] [dict get [c mtproto state -chat $cjid] reason] \
            [dict get [d mtproto state -chat $rjid] state] [::mtg::bodies c $cjid] [::mtg::bodies d $rjid] \
            [::mtg::code {d message send -chat $rjid -body "wait"}] \
            [expr {[dict get [c mtproto state -chat $cjid] key_hash] ne ""}]
    } -result {ended owner ended farewell farewell {MTPROTO NOT_READY} 1}

test mtproto-the-chat-survives-a-restart \
    {the chat, its key and counters are in the store: a client built again on it sends on, and the peer reads it} \
    {*}$::mtg::common -body {
        set cjid [::mtg::ready]
        set rjid [::mtg::peerChat $cjid]
        c message send -chat $cjid -body "one"
        ::mtg::pump
        set st [c store]
        d message send -chat $rjid -body "two"
        ::mtg::pump
        # A new module over the same store, as a restart builds it.
        c mtproto destroy
        tacky_mtproto c.mtproto2 -client c
        set again [c.mtproto2 isChat $cjid]
        set state [dict get [c.mtproto2 state -chat $cjid] state]
        c.mtproto2 Send -chat $cjid -body "three"
        ::mtg::pump
        set out [list $again $state [::mtg::bodies d $rjid]]
        c.mtproto2 destroy
        set out
    } -result {1 ready {one two three}}

test mtproto-rows-stay-out-of-search-backup-and-notifications \
    {a secret chat's text is never indexed, never in a backup, and a notification says "Secret message"} \
    {*}$::mtg::common -body {
        [c cget -owner] setting set -key notify_delay_ms -value 0
        set cjid [::mtg::ready]
        set rjid [::mtg::peerChat $cjid]
        set ::_emitted {}
        c message send -chat $cjid -body "zebracorn whisper"
        ::mtg::pump
        after 50; update
        set n [::mtg::last notify <Notify> romeo@montague.lit]
        set xml [::tacky_backup::WriteUser [d store] [dict create jid romeo@montague.lit enabled 1 password ""] 0]
        list [llength [d message messagestore search "" zebracorn]] \
            [string match *zebracorn* $xml] [string match *e2e-* $xml] \
            [dict get $n -body] [d chatsync Secret $rjid]
    } -result {0 0 0 {Secret message} 1}

test mtproto-a-gateways-user-row-says-mtproto-capable \
    {a chat row of a gateway's user whose gateway carries the feature says mtproto_capable; another contact's does not} \
    {*}$::mtg::common -body {
        c mtproto DiscoDomain tg.example ""
        ::mtg::pump
        [c store] commit [list [::tacky::core::storage::op_roster_put [c account_id] nurse@capulet.lit -subscription both]]
        list [dict get [::mtg::entry c romeo@tg.example] mtproto_capable] \
            [dict get [::mtg::entry c nurse@capulet.lit] mtproto_capable]
    } -result {1 0}

test mtproto-capable-is-not-gated-by-the-secret-chats-setting \
    {mtproto_enabled 0 refuses secret chats only: the row of a gateway's user whose gateway carries the feature still says mtproto_capable, which a front end's web apps follow} \
    {*}$::mtg::common -body {
        c mtproto DiscoDomain tg.example ""
        ::mtg::pump
        [c cget -owner] setting set -key mtproto_enabled -value 0
        c mtproto OnSetting mtproto_enabled 0
        list [dict get [::mtg::entry c romeo@tg.example] mtproto_capable] [c mtproto Capable romeo@tg.example] \
            [::mtg::code {c mtproto start -jid romeo@tg.example}]
    } -result {1 1 {MTPROTO REFUSED disabled}}

# ---- re-keying ------------------------------------------------------------------

test mtproto-a-re-key-keeps-the-chat-and-its-picture \
    {rekey: the exchange runs through the gateway, both switch to a new key (rekeyed_at), the key's picture stays the first key's, and messages go on both ways} \
    {*}$::mtg::common -body {
        set cjid [::mtg::ready]
        set rjid [::mtg::peerChat $cjid]
        set kh [dict get [c mtproto state -chat $cjid] key_hash]
        c mtproto rekey -chat $cjid
        ::mtg::pump
        # The accepter switches on the requester's next message under the
        # new key, the requester on the accepter's AcceptKey.
        c message send -chat $cjid -body "after"
        ::mtg::pump
        d message send -chat $rjid -body "and back"
        ::mtg::pump
        set cs [c mtproto state -chat $cjid]
        set ds [d mtproto state -chat $rjid]
        list [expr {[dict get $cs rekeyed_at] > 0}] [expr {[dict get $ds rekeyed_at] > 0}] \
            [expr {[dict get $cs key_hash] eq $kh && [dict get $ds key_hash] eq $kh}] \
            [::mtg::bodies d $rjid] [::mtg::bodies c $cjid] \
            [dict get [c mtproto Describe $cjid] exchange]
    } -result {1 1 1 {after {and back}} {after {and back}} 0}

test mtproto-an-unanswered-re-key-is-aborted-after-a-day \
    {a re-key of ours the peer never answers: after REKEY_TIMEOUT an AbortKey goes out and the exchange is forgotten, the old key still in use} \
    {*}$::mtg::common -body {
        set cjid [::mtg::ready]
        set ::mtg::Deaf {d}
        c mtproto rekey -chat $cjid
        ::mtg::pump
        set now [clock seconds]
        set before [dict get [c mtproto Describe $cjid] exchange]
        c mtproto RekeyTimeout $cjid $now
        c mtproto RekeyTimeout $cjid [expr {$now + 3600}]
        set held [dict get [c mtproto Describe $cjid] exchange]
        set ::mtg::Got {}
        c mtproto RekeyTimeout $cjid [expr {$now + 86401}]
        ::mtg::pump
        list [expr {$before != 0}] [expr {$held == $before}] \
            [dict get [c mtproto Describe $cjid] exchange] [llength [::mtg::sent c service]] \
            [dict get [c mtproto state -chat $cjid] state]
    } -result {1 1 0 1 ready}

test mtproto-a-resent-file-carries-its-file-again \
    {a message of ours with a file that the engine seals again (the peer's Resend) goes out as <send> with the same <file/>, so the gateway uploads it anew} \
    {*}$::mtg::common -body {
        set cjid [::mtg::ready]
        c message send_file -chat $cjid -path [::mtg::mkfile b.bin [string repeat y 64]]
        ::mtg::pump
        set first [lindex [::mtg::sent c send] end]
        set rid [xsearch [xsearch $first send -get node] -get @random_id]
        set ::mtg::Got {}
        c mtproto SendAll $cjid [list [dict create data abc random_id $rid seq_out 1 service 0]]
        ::mtg::pump
        set again [lindex [::mtg::sent c send] end]
        set url [xsearch [xsearch [xsearch $again send -get node] file -get node] -get @url]
        list [expr {[xsearch [xsearch $again send -get node] -get @random_id] eq $rid}] \
            [expr {$url ne "" && $url eq [xsearch [xsearch [xsearch $first send -get node] file -get node] -get @url]}]
    } -result {1 1}

test mtproto-a-secret-chats-pin-never-leaves-the-device \
    {a secret chat's pin stays here, out of the sync store} \
    {*}$::mtg::common -body {
        set cjid [::mtg::ready]
        c conn clear
        c chatlist pin -jid $cjid
        set written [::tacky::core::xml::write [j all {
            foreach s [c conn get_written] { j #as-is $s }
        }]]
        list [string match "*e2e-*" $written] [[c sync tier open] own_list chatpin/] \
            [dict get [::mtg::entry c $cjid] pinned]
    } -result {0 {} 1}

test mtproto-every-queued-item-has-its-seq \
    {a <state> or a <read> whose seq was taken already is answered and not acted on; a newer one is (a gateway numbers every item it queues)} \
    {*}$::mtg::common -body {
        set cjid [::mtg::ready]
        set ::mtg::Got {}
        set id [::mtg::deliver c "romeo+e2e-[::mtg::idOf $cjid]@tg.example" \
            [j state -ns $::mtg::NS -seq 1 -kind discarded -history_deleted false -reason peer]]
        ::mtg::pump
        set out [list [xsearch $::mtg::Answers($id) -get @type] [dict get [c mtproto state -chat $cjid] state]]
        set id [::mtg::deliver c "romeo+e2e-[::mtg::idOf $cjid]@tg.example" \
            [j state -ns $::mtg::NS -seq 1000 -kind discarded -history_deleted false -reason peer]]
        ::mtg::pump
        lappend out [xsearch $::mtg::Answers($id) -get @type] [dict get [c mtproto state -chat $cjid] state] \
            [dict get [c mtproto state -chat $cjid] reason]
    } -result {result ready result ended peer}

test mtproto-a-gateway-file-url-may-be-http \
    {the gateway's <file url/> answer is taken as https or http (the user's upload service as it serves files); anything else is refused} \
    {*}$::mtg::common -body {
        set f [dict create key k iv i plain_size 3 kind encrypted]
        set out {}
        foreach url {https://up.example/a http://127.0.0.1:5280/a ftp://x/a} {
            set ::mtg::fileUrl ""
            c mtproto OnFileUrl $f {apply {{args} { set ::mtg::fileUrl $args }}} ok \
                [j iq -type result { j file -ns $::mtg::NS -url $url -size 3 }]
            lappend out [lindex $::mtg::fileUrl 0]
        }
        set out
    } -result {ok ok error}

test mtproto-clear-history-archives-on-both-sides \
    {clear_history: FlushHistory for the peer's app; every row here and at the peer moved to the message archive (message <Cleared>), none deleted} \
    {*}$::mtg::common -body {
        set cjid [::mtg::ready]
        set rjid [::mtg::peerChat $cjid]
        c message send -chat $cjid -body "one"
        d message send -chat $rjid -body "two"
        ::mtg::pump
        set ::_emitted {}
        c mtproto clear_history -chat $cjid
        ::mtg::pump
        list [llength [::mtg::rows c $cjid]] [llength [::mtg::rows d $rjid]] \
            [lsort [lmap r [c message messagestore archived $cjid] { dict get $r body }]] \
            [lsort [lmap r [d message messagestore archived $rjid] { dict get $r body }]] \
            [llength [::mtg::events message <Removed>]] [llength [::mtg::events message <Cleared>]]
    } -result {0 0 {one two} {one two} 0 2}

test mtproto-stickers-and-gifs-arrive-as-such \
    {a sticker (webp, webm, tgs) reaches the peer as a sticker row with its mime; a GIF as an attachment of kind animation} \
    {*}$::mtg::common -body {
        set cjid [::mtg::ready]
        set rjid [::mtg::peerChat $cjid]
        foreach {name mime} {s.webp image/webp s.webm video/webm s.tgs application/x-tgsticker} {
            c mtproto SendFile -chat $cjid -path [::mtg::mkfile $name [string repeat s 64]] \
                -mime $mime -width 512 -height 512 -sticker 1
            ::mtg::pump
        }
        c message send_file -chat $cjid -path [::mtg::mkfile a.gif [string repeat g 64]] -mime image/gif
        ::mtg::pump
        lmap r [::mtg::rows d $rjid] {
            set a [lindex [dict get $r attachments] 0]
            list [dict getdef $r sticker 0] [dict get $a mime] [dict get $a kind]
        }
    } -result {{1 image/webp {}} {1 video/webm {}} {1 application/x-tgsticker {}} {0 image/gif animation}}

test mtproto-send-file-animation-goes-as-an-animated-document \
    {send_file -animation 1 of a WebM (since 1.3.0) goes as Telegram's animated video: our row and the peer's are kind animation; a PDF with -animation is refused before any row} \
    {*}$::mtg::common -body {
        set cjid [::mtg::ready]
        set rjid [::mtg::peerChat $cjid]
        c message send_file -chat $cjid -path [::mtg::mkfile g.webm [string repeat w 64]] -animation 1
        ::mtg::pump
        set mine [lindex [dict get [lindex [::mtg::rows c $cjid] end] attachments] 0]
        set theirs [lindex [dict get [lindex [::mtg::rows d $rjid] end] attachments] 0]
        set n [llength [::mtg::rows c $cjid]]
        set e [catch {c message send_file -chat $cjid -path [::mtg::mkfile d.pdf [string repeat p 64]] \
            -animation 1} m]
        list [dict get $mine kind] [dict get $theirs kind] [dict get $theirs mime] $e $m \
            [expr {[llength [::mtg::rows c $cjid]] == $n}]
    } -result {animation animation video/webm 1 {send_file: an animation is a GIF, WebM or MP4 file, not application/pdf} 1}

# ---- durability (AUDIT 2026-10-25 #1, #8) -------------------------------------

# Every secret-chat iq a device writes to the gateway (a result, an error, a
# <send>), as {client type holding}: holding is whether its store still held
# an uncommitted burst when it left.
proc ::mtg::watchWrites {} {
    set ::mtg::wrote {}
    foreach cl {c d} {
        trace add execution ${cl}.conn enter [list ::mtg::OnWrite $cl]
    }
}
proc ::mtg::unwatchWrites {} {
    foreach cl {c d} {
        catch {trace remove execution ${cl}.conn enter [list ::mtg::OnWrite $cl]}
    }
}
proc ::mtg::OnWrite {cl cmdline op} {
    if {[lindex $cmdline 1] ni {write writeImmediate}} return
    set s [lindex $cmdline 2]
    if {[dict get $s tag] ne "iq" || ![string match *+e2e-*@tg.example [xsearch $s -get @to]]} return
    lappend ::mtg::wrote [list $cl [xsearch $s -get @type] [[$cl store] holding]]
}

# The answers a client gave to the gateway since NAMES were listed.
proc ::mtg::newAnswers {names} {
    lmap id [lsort -dictionary [array names ::mtg::Answers]] {
        if {$id in $names} continue
        xsearch $::mtg::Answers($id) -get @type
    }
}

test mtproto-answers-and-sends-leave-after-the-commit \
    {a delivery's result, a <send> and a <service> (NotifyLayer at establishment, sent from inside a delivery's burst) are written only once the burst that holds their state is committed} \
    {*}$::mtg::common -body {
        ::mtg::watchWrites
        set cjid [::mtg::ready]
        set rjid [::mtg::peerChat $cjid]
        c message send -chat $cjid -body "one"
        d message send -chat $rjid -body "two"
        ::mtg::pump
        ::mtg::unwatchWrites
        list [lsort -unique [lmap w $::mtg::wrote { lindex $w 2 }]] \
            [expr {[llength [lsearch -all -index 1 $::mtg::wrote result]] > 2}] \
            [expr {[llength [lsearch -all -index 1 $::mtg::wrote set]] > 2}]
    } -result {0 1 1}

test mtproto-a-delivery-whose-commit-fails-is-refused-and-taken-again \
    {the burst's commit fails under a delivery: the gateway hears internal-server-error, not result, and its redelivery of the same seq is stored} \
    {*}$::mtg::common -body {
        set cjid [::mtg::ready]
        set rjid [::mtg::peerChat $cjid]
        set id [::mtg::idOf $cjid]
        set before [array names ::mtg::Answers]
        set ::mtg::failCommits 1
        [[d store] db] commit_hook {expr {[incr ::mtg::failCommits -1] >= 0}}
        c message send -chat $cjid -body "kept"
        ::mtg::pump
        [[d store] db] commit_hook {}
        set out [list [::mtg::newAnswers $before] [::mtg::bodies d $rjid]]
        set s [lindex [::mtg::sent c send] end]
        set n [dict get $::mtg::Chats $id seq romeo]
        set before [array names ::mtg::Answers]
        ::mtg::deliver d $rjid [j message -ns https://ns.another.im/mtproto/1 -seq $n \
            -random_id [xsearch $s send -get @random_id] -date 1 { j data -body [xsearch $s send data -get body] }]
        ::mtg::pump
        lappend out [::mtg::newAnswers $before] [::mtg::bodies d $rjid]
    } -result {error {} result kept}

test mtproto-a-delivery-whose-transaction-fails-leaves-the-chat-as-it-was \
    {with no burst held (the host acks) a delivery whose transaction fails is answered with an error and leaves the chat's counters as they were, so the redelivery of the same seq is stored, not acked away} \
    {*}$::mtg::common -body {
        set cjid [::mtg::ready]
        set rjid [::mtg::peerChat $cjid]
        set id [::mtg::idOf $cjid]
        namespace eval ::tacky {variable durable_by_host 1}
        set before [array names ::mtg::Answers]
        set ::mtg::failCommits 1
        [[d store] db] commit_hook {expr {[incr ::mtg::failCommits -1] >= 0}}
        c message send -chat $cjid -body "kept"
        ::mtg::pump
        [[d store] db] commit_hook {}
        set out [list [::mtg::newAnswers $before] [::mtg::bodies d $rjid]]
        set s [lindex [::mtg::sent c send] end]
        set n [dict get $::mtg::Chats $id seq romeo]
        set before [array names ::mtg::Answers]
        ::mtg::deliver d $rjid [j message -ns https://ns.another.im/mtproto/1 -seq $n \
            -random_id [xsearch $s send -get @random_id] -date 1 { j data -body [xsearch $s send data -get body] }]
        ::mtg::pump
        lappend out [::mtg::newAnswers $before] [::mtg::bodies d $rjid]
    } -cleanup [concat {unset -nocomplain ::tacky::durable_by_host;} [dict get $::mtg::common -cleanup]] \
    -result {error {} result kept}

test mtproto-a-second-accept-is-refused-while-the-first-is-in-flight \
    {AUDIT 2026-10-25 #4: a double tap on accept sends one <accept>; the second call is {MTPROTO BUSY}, the chat goes ready with the key the gateway took and the peer's message reads} \
    {*}$::mtg::common -body {
        c mtproto start -jid romeo@tg.example -command {set ::mtg::started}
        ::mtg::pump
        set cjid $::mtg::started
        set rjid [dict get [::mtg::last mtproto <Request> romeo@montague.lit] -chat]
        d mtproto accept -chat $rjid
        set out [list [::mtg::code {d mtproto accept -chat $rjid}]]
        ::mtg::pump
        lappend out [llength [::mtg::sent d accept]] [dict get [d mtproto state -chat $rjid] state] \
            [expr {[dict get [c mtproto state -chat $cjid] key_hash] eq [dict get [d mtproto state -chat $rjid] key_hash]}]
        c message send -chat $cjid -body "one key"
        ::mtg::pump
        lappend out [::mtg::bodies d $rjid] [::mtg::code {d mtproto accept -chat $rjid}]
    } -result {{MTPROTO BUSY} 1 ready 1 {{one key}} {MTPROTO NO_REQUEST}}

test mtproto-an-answer-to-an-accept-no-longer-in-flight-changes-nothing \
    {AUDIT 2026-10-25 #4: a late answer to an accept (a duplicate result, a conflict) neither drops the ready chat nor replaces its key} \
    {*}$::mtg::common -body {
        set cjid [::mtg::ready]
        set rjid [::mtg::peerChat $cjid]
        set kh [dict get [d mtproto state -chat $rjid] key_hash]
        d mtproto OnAccepted $rjid {} {} {} {} error {conflict {tag accepted-elsewhere}}
        d mtproto OnAccepted $rjid {} {} {} {} ok {}
        list [d mtproto isChat $rjid] [dict get [d mtproto state -chat $rjid] state] \
            [expr {[dict get [d mtproto state -chat $rjid] key_hash] eq $kh}]
    } -result {1 ready 1}

test mtproto-accepted-elsewhere-by-this-very-resource-is-not-another-device \
    {AUDIT 2026-10-25 #4: an accept answered accepted-elsewhere naming this device's own resource (an earlier accept whose answer was lost) ends the chat at the gateway and is never listed as another device's} \
    {*}$::mtg::common -body {
        c mtproto start -jid romeo@tg.example -command {set ::mtg::started}
        ::mtg::pump
        set rjid [dict get [::mtg::last mtproto <Request> romeo@montague.lit] -chat]
        set id [::mtg::idOf $rjid]
        dict set ::mtg::Chats $id owner_recipient [::mtg::full d]
        set ::mtg::why ""
        d mtproto accept -chat $rjid -onerror {set ::mtg::why}
        ::mtg::pump
        list [d mtproto isChat $rjid] [llength [::mtg::sent d discard]] \
            [llength [d mtproto chats]] [expr {$::mtg::why ne ""}]
    } -result {0 1 0 1}

test mtproto-uploaded-is-refused-for-a-secret-chats-row \
    {AUDIT 2026-10-25 #5: `message uploaded` for a secret chat's uploading row is refused {MTPROTO REFUSED file}; no plaintext share (OOB, SIMS, SFS) is written to the chat's JID} \
    {*}$::mtg::common -body {
        set cjid [::mtg::ready]
        c conn clear
        c message send_file -chat $cjid -path [::mtg::mkfile p.jpg [string repeat p 64]] -mime image/jpeg
        set row [lindex [::mtg::rows c $cjid] 0]
        set code [::mtg::code {c message uploaded -chat $cjid -id [row_id_of c $cjid [dict get $row timestamp]] \
            -url https://upload.capulet.lit/get/1/p.jpg}]
        set msgs [lmap s [c conn get_written] {
            if {[dict get $s tag] ne "message"} continue
            set s
        }]
        list $code [llength $msgs] [dict get $row server_status]
    } -result {{MTPROTO REFUSED file} 0 uploading}

test mtproto-client-write-sends-no-message-to-a-secret-chat \
    {AUDIT 2026-10-25 #5: the last line: `client write` refuses a <message> with content to a Telegram secret chat's JID {MTPROTO REFUSED clear} and drops one without (a chat state); the contact's bare JID is untouched} \
    {*}$::mtg::common -body {
        set cjid [::mtg::ready]
        c conn clear
        set out [list [::mtg::code {c write [j message -type chat -to $cjid { j body -body "in clear" }]}]]
        c write [j message -type chat -to $cjid { j active -ns http://jabber.org/protocol/chatstates }]
        c write [j message -type chat -to romeo@tg.example { j body -body "ordinary" }]
        lappend out [lmap s [c conn get_written] { xsearch $s -get @to }]
    } -result {{MTPROTO REFUSED clear} romeo@tg.example}

test mtproto-a-version-0-chat-address-is-still-claimed \
    {R8 B-M1: version 0's <peer>@D/e2e-<n> of a transport's user (not carried over, still in a host's state, an old notification, a link) and the parked direct mode's <peer>/mtproto-<n> are a secret chat's: `client write` refuses a <message> with content to one and drops a marker, `message send` to one is refused before any row is made, so nothing reaches a version 1 gateway, which would take it for the contact's ordinary Telegram chat; another resource of the contact and an e2e-<n> resource of no transport's user are not claimed} \
    {*}$::mtg::common -body {
        set v0 romeo@tg.example/e2e-7001
        set direct romeo@montague.lit/mtproto-3
        c conn clear
        set out [list [c privateChat $v0] [c privateChat $direct] \
            [c privateChat romeo@tg.example/phone] [c privateChat bob@capulet.lit/e2e-5]]
        foreach to [list $v0 $direct] {
            lappend out [::mtg::code {c write [j message -type chat -to $to { j body -body "in clear" }]}]
            c write [j message -type chat -to $to { j displayed -ns urn:xmpp:chat-markers:0 -id m1 }]
        }
        lappend out [::mtg::code {c message send -chat $v0 -body "in clear"}] \
            [llength [c message messagestore rows $v0]]
        lappend out [lmap s [c conn get_written] {
            if {[dict get $s tag] ne "message"} continue
            xsearch $s -get @to
        }]
    } -result {mtproto mtproto {} {} {MTPROTO REFUSED clear} {MTPROTO REFUSED clear} {MTPROTO NO_CHAT} 0 {}}

test mtproto-a-chat-gone-from-the-module-with-its-transport-is-never-written-in-clear \
    {since 1.3.0 (FR13 C4): a secret chat's address whose rows are here, the chat no longer held by the module and the transport's subscription gone, is still claimed: `client write` refuses a body to it and `message send` makes no row, so nothing reaches the gateway in clear} \
    {*}$::mtg::common -body {
        set cjid [::mtg::ready]
        c message send -chat $cjid -body "sealed"
        ::mtg::pump
        set rows [llength [c message messagestore rows $cjid]]
        c mtproto Drop $cjid
        [c store] commit [list [::tacky::core::storage::op_roster_put [c account_id] tg.example -subscription none]]
        c conn clear
        set out [list $rows [c roster transportUser romeo@tg.example] [c privateChat $cjid] \
            [::mtg::code {c write [j message -type chat -to $cjid { j body -body "in clear" }]}] \
            [::mtg::code {c message send -chat $cjid -body "in clear"}] [llength [c message messagestore rows $cjid]]]
        lappend out [lmap s [c conn get_written] {
            if {[dict get $s tag] ne "message"} continue
            xsearch $s -get @to
        }]
    } -result {1 0 mtproto {MTPROTO REFUSED clear} {MTPROTO NO_CHAT} 1 {}}

# A file c sends d, downloaded by d: answers {rjid url path}.
proc ::mtg::fileReceived {cjid name} {
    set rjid [::mtg::peerChat $cjid]
    c message send_file -chat $cjid -path [::mtg::mkfile $name [string repeat s 100]]
    ::mtg::pump
    set url [dict get [lindex [dict get [lindex [::mtg::rows d $rjid] end] attachments] 0] url]
    set ::mtg::got ""
    d file download -url $url -command {set ::mtg::got}
    ::mtg::pump
    list $rjid $url [d file AttachPath $url]
}

test mtproto-a-retraction-with-history-off-drops-the-downloaded-file \
    {AUDIT 2026-10-25 #7: under preserve_history 0 the peer's delete of a secret chat's file retracts the row through message Retract: no revision kept and the downloaded plaintext gone; on (the default) it stays} \
    {*}$::mtg::common -body {
        set cjid [::mtg::ready]
        lassign [::mtg::fileReceived $cjid kept.bin] rjid url kept
        [c cget -owner] setting set -key preserve_history -value 0
        lassign [::mtg::fileReceived $cjid gone.bin] rjid url gone
        set out [list [file exists $kept] [file exists $gone]]
        c message retract -chat $cjid -id [row_id_of c $cjid [dict get [lindex [::mtg::rows c $cjid] end] timestamp]]
        ::mtg::pump
        set rts [dict get [lindex [::mtg::rows d $rjid] end] timestamp]
        lappend out [dict get [lindex [::mtg::rows d $rjid] end] retracted] [file exists $gone] \
            [file exists $kept] [llength [d message revisions -chat $rjid -id [row_id_of d $rjid $rts]]]
    } -cleanup [concat {catch {[c cget -owner] setting set -key preserve_history -value ""};} [dict get $::mtg::common -cleanup]] \
    -result {1 1 1 0 1 0}

test mtproto-a-cleared-chat-with-history-off-drops-its-files-and-keys \
    {AUDIT 2026-10-25 #7: under preserve_history 0 clear_history and forget delete the rows and with them the chat's downloaded plaintexts and its file references (keys, IVs); on, the files and references stay with the archive} \
    {*}$::mtg::common -body {
        set cjid [::mtg::ready]
        lassign [::mtg::fileReceived $cjid a.bin] rjid url a
        d mtproto clear_history -chat $rjid
        ::mtg::pump
        set out [list [file exists $a] [llength [[d store] mtproto_files [d account_id] $rjid]]]
        [c cget -owner] setting set -key preserve_history -value 0
        lassign [::mtg::fileReceived $cjid b.bin] rjid url b
        d mtproto clear_history -chat $rjid
        ::mtg::pump
        lappend out [file exists $b] [llength [[d store] mtproto_files [d account_id] $rjid]] [::mtg::rows d $rjid]
        lassign [::mtg::fileReceived $cjid c.bin] rjid url f
        d mtproto forget -chat $rjid
        ::mtg::pump
        lappend out [file exists $f] [llength [[d store] mtproto_files [d account_id] $rjid]] [::mtg::rows d $rjid]
    } -cleanup [concat {catch {[c cget -owner] setting set -key preserve_history -value ""};} [dict get $::mtg::common -cleanup]] \
    -result {1 1 0 0 {} 0 0 {}}

test mtproto-a-failed-decrypt-leaves-no-partial-plaintext \
    {AUDIT 2026-10-25 #7: a downloaded ciphertext that does not decrypt (not whole blocks) fails the download and leaves nothing of the file on disk: no plaintext, no .dec, no .part, no key row} \
    {*}$::mtg::common -body {
        set cjid [::mtg::ready]
        set rjid [::mtg::peerChat $cjid]
        c message send_file -chat $cjid -path [::mtg::mkfile x.bin [string repeat x 100]]
        ::mtg::pump
        set url [dict get [lindex [dict get [lindex [::mtg::rows d $rjid] end] attachments] 0] url]
        foreach u [array names ::mtg::Blobs] { append ::mtg::Blobs($u) "abc" }
        set ::mtg::err ""
        d file download -url $url -command {set ::mtg::got} -onerror {set ::mtg::err}
        ::mtg::pump
        set full [d file AttachPath $url]
        list [string match decrypt:* $::mtg::err] \
            [llength [glob -nocomplain [file rootname $full]*]] \
            [llength [d file AttachKeyRow [d file UrlHash $url]]]
    } -result {1 0 0}

test mtproto-a-file-at-rest-is-sealed-and-opens \
    {AUDIT 2026-10-25 #7, the user's ruling of 2026-10-26: by default a Telegram secret chat's downloaded file is AES-256-GCM ciphertext at rest under a key row of its own (the download names no local path, encrypted 1), read opens it; with the store locked it cannot be read; with keep_attachments_decrypted 1 it is plaintext and turning the setting back seals it again} \
    {*}$::mtg::common -body {
        set cjid [::mtg::ready]
        set rjid [::mtg::peerChat $cjid]
        set bytes [string repeat "secret photo " 50]
        c message send_file -chat $cjid -path [::mtg::mkfile p.bin $bytes]
        ::mtg::pump
        set url [dict get [lindex [dict get [lindex [::mtg::rows d $rjid] end] attachments] 0] url]
        set ::mtg::got none
        d file download -url $url -command {set ::mtg::got}
        ::mtg::pump
        set full [d file AttachPath $url]
        set fh [open $full rb]; set disk [read $fh]; close $fh
        set desc [d file describe -url $url]
        set out [list $::mtg::got [dict get $desc encrypted] [string first "secret photo" $disk] \
            [llength [d file AttachKeyRow [d file UrlHash $url]]] [expr {[d file read -url $url] eq $bytes}]]
        # The key is the store's alone: the bytes on disk open under no other
        # (a locked store is an unreadable file); a file whose key row is
        # gone is not sealed a second time, and opens again with its row.
        lappend out [catch {::tacky::omemo::media_decrypt [string repeat \x00 32] [string repeat \x00 12] $disk}]
        set row [d file AttachKeyRow [d file UrlHash $url]]
        d file DropAttachKey [d file UrlHash $url]
        d file ReadCacheClear
        catch {d file read -url $url}
        set fh [open $full rb]; set again [read $fh]; close $fh
        d file StoreAttachKey [d file UrlHash $url] {*}$row
        lappend out [expr {$again eq $disk}] [expr {[d file read -url $url] eq $bytes}]
        [c cget -owner] setting set -key keep_attachments_decrypted -value 1
        d file OnSetting keep_attachments_decrypted 1
        while {[d file Sweeping]} { update }
        set fh [open $full rb]; set disk [read $fh]; close $fh
        lappend out [expr {$disk eq $bytes}] [llength [d file AttachKeyRow [d file UrlHash $url]]]
        [c cget -owner] setting set -key keep_attachments_decrypted -value 0
        d file OnSetting keep_attachments_decrypted 0
        while {[d file Sweeping]} { update }
        set fh [open $full rb]; set disk [read $fh]; close $fh
        lappend out [string first "secret photo" $disk] [expr {[d file read -url $url] eq $bytes}]
    } -cleanup [concat {catch {[c cget -owner] setting set -key keep_attachments_decrypted -value ""};} [dict get $::mtg::common -cleanup]] \
    -result {{} 1 -1 2 1 1 1 1 1 0 -1 1}

test mtproto-chats-that-cannot-be-read-are-never-answered-not-owner \
    {AUDIT 2026-10-25 #15: while the chats cannot be read from the store a gateway delivery is answered service-unavailable (kept and retried), never <not-owner/>; once the store reads again the redelivery is stored} \
    {*}$::mtg::common -body {
        set cjid [::mtg::ready]
        set rjid [::mtg::peerChat $cjid]
        set db [[d store] db]
        set ::mtg::Deaf d
        c message send -chat $cjid -body "while broken"
        ::mtg::pump
        set ::mtg::Deaf {}
        set s [lindex [::mtg::sent c send] end]
        set n [dict get $::mtg::Chats [::mtg::idOf $cjid] seq romeo]
        set item [j message -ns https://ns.another.im/mtproto/1 -seq $n \
            -random_id [xsearch $s send -get @random_id] -date 1 { j data -body [xsearch $s send data -get body] }]
        set [d mtproto info vars Chats] [dict create]
        $db eval {ALTER TABLE mtproto_chat RENAME TO mtproto_chat_away}
        d mtproto LoadChats
        set id [::mtg::deliver d $rjid $item]
        ::mtg::pump
        set a $::mtg::Answers($id)
        set out [list [xsearch $a -get @type] [xsearch $a error service-unavailable -get tag] \
            [llength [xsearch $a error not-owner]]]
        $db eval {ALTER TABLE mtproto_chat_away RENAME TO mtproto_chat}
        set id [::mtg::deliver d $rjid $item]
        ::mtg::pump
        lappend out [xsearch $::mtg::Answers($id) -get @type] [::mtg::bodies d $rjid]
    } -result {error service-unavailable 0 result {{while broken}}}

test mtproto-a-version-0-row-is-not-loaded \
    {since 1.3.0-rc9 version 0 chats are not carried over: a row under <peer>@D/e2e-<C> (an older build made it) is not loaded under either key, the gateway's delivery for <peer>+e2e-<C>@D is answered <not-owner/> (the gateway ends the chat on Telegram), and content to the old address is still refused, nothing written to it} \
    {*}$::mtg::common -body {
        set cjid [::mtg::ready]
        set rjid [::mtg::peerChat $cjid]
        regexp {^(.+)\+e2e-(-?[0-9]+)@(.+)$} $rjid -> local id domain
        set v0 $local@$domain/e2e-$id
        set db [[d store] db]
        $db eval {UPDATE mtproto_chat SET chat_jid = $v0 WHERE chat_jid = $rjid}
        # The module reads the store again, as a start does.
        set [d mtproto info vars Chats] [dict create]
        d mtproto LoadChats
        set out [list [d mtproto isChat $rjid] [d mtproto isChat $v0]]
        set item [j message -ns https://ns.another.im/mtproto/1 -seq 9 -random_id 77 -date 1 { j data -body AAAA }]
        set id [::mtg::deliver d $rjid $item]
        ::mtg::pump
        set a $::mtg::Answers($id)
        lappend out [xsearch $a -get @type] [llength [xsearch $a error not-owner]]
        d conn clear
        lappend out [::mtg::code {d message send -chat $v0 -body "in clear"}] \
            [::mtg::code {d write [j message -type chat -to $v0 { j body -body "in clear" }]}] \
            [lmap w [d conn get_written] { if {[dict get $w tag] ne "message"} continue; xsearch $w -get @to }]
    } -result {0 0 error 1 {MTPROTO NO_CHAT} {MTPROTO REFUSED clear} {}}

test mtproto-a-version-0-chats-messages-do-not-fail-the-chat-list \
    {the owner's phone, 2026-12-11: the messages of a version 0 chat stay in the store under <peer>@D/e2e-<C> when its row is not carried over, and `chatlist get` made a secret chat's row for that address, asked for the state of a chat nobody holds and failed whole ("key ... not known in dictionary") at every call for nine days; the address has no row, in `get` as in EntryFor, and the other chats are listed} \
    {*}$::mtg::common -body {
        set cjid [::mtg::ready]
        set rjid [::mtg::peerChat $cjid]
        c message send -chat $cjid -body "kept"
        ::mtg::pump
        set out [list [::mtg::bodies d $rjid]]
        regexp {^(.+)\+e2e-(-?[0-9]+)@(.+)$} $rjid -> local id domain
        set v0 $local@$domain/e2e-$id
        set db [[d store] db]
        $db eval {UPDATE mtproto_chat SET chat_jid = $v0 WHERE chat_jid = $rjid}
        $db eval {UPDATE chat_message SET chat_jid = $v0 WHERE chat_jid = $rjid}
        set [d mtproto info vars Chats] [dict create]
        d mtproto LoadChats
        lappend out [d privateChat $v0] [d mtproto isChat $v0] \
            [expr {[dict exists [d message messagestore lastMessages] $v0]}]
        set jids [lmap e [d chatlist get] { dict get $e jid }]
        lappend out [expr {$v0 in $jids}] [expr {"juliet@tg.example" in $jids}] \
            [d chatlist EntryFor $v0]
    } -result {kept mtproto 0 1 0 1 {}}

test mtproto-a-chat-no-longer-held-does-not-fail-the-chat-list \
    {a version 1 chat's address whose messages are in the store while the chat is not held (its row gone) is still claimed, so nothing goes to it in clear, and has no row in `chatlist get`, which lists the rest} \
    {*}$::mtg::common -body {
        set cjid [::mtg::ready]
        set rjid [::mtg::peerChat $cjid]
        c message send -chat $cjid -body "kept"
        ::mtg::pump
        set db [[d store] db]
        $db eval {DELETE FROM mtproto_chat WHERE chat_jid = $rjid}
        set [d mtproto info vars Chats] [dict create]
        d mtproto LoadChats
        set jids [lmap e [d chatlist get] { dict get $e jid }]
        list [d privateChat $rjid] [d mtproto isChat $rjid] [expr {$rjid in $jids}] \
            [expr {"juliet@tg.example" in $jids}]
    } -result {mtproto 0 0 1}

test mtproto-the-bookkeeping-cap-keeps-unstarted-timers \
    {AUDIT 2026-10-25 #19: past the bookkeeping cap the oldest entries without a timer go; a self-destructing message whose timer has not started yet stays, so its read still starts it} \
    {*}$::mtg::common -body {
        set cjid [::mtg::ready]
        set rjid [::mtg::peerChat $cjid]
        set max $::tacky::xmpp::client::mtproto::MSGS_MAX
        set ::tacky::xmpp::client::mtproto::MSGS_MAX 3
        try {
            d mtproto Track $rjid 1 [dict create ts 1 dir in date 1 ttl 5 expires 0]
            d mtproto Track $rjid 2 [dict create ts 2 dir in date 1 ttl 0 expires 0]
            foreach rid {3 4 5} {
                d mtproto Track $rjid $rid [dict create ts $rid dir in date 1 ttl 0 expires 0]
            }
        } finally {
            set ::tacky::xmpp::client::mtproto::MSGS_MAX $max
        }
        lsort -integer [dict keys [dict get [set [d mtproto info vars Chats]] $rjid msgs]]
    } -result {1 3 4 5}

test mtproto-an-item-seq-far-past-the-last-is-refused \
    {AUDIT 2026-10-25 #14: a <read> numbered far past the chat's last item is refused bad-request and moves nothing, so the next real item is still taken} \
    {*}$::mtg::common -body {
        set cjid [::mtg::ready]
        set rjid [::mtg::peerChat $cjid]
        set id [::mtg::deliver d $rjid [j read -ns https://ns.another.im/mtproto/1 -seq 4611686018427387904 \
            -max_date 1 -date 1]]
        ::mtg::pump
        set a $::mtg::Answers($id)
        set out [list [xsearch $a -get @type] [xsearch $a error bad-request -get tag]]
        c message send -chat $cjid -body "still taken"
        ::mtg::pump
        lappend out [::mtg::bodies d $rjid]
    } -result {error bad-request {{still taken}}}

test mtproto-a-notice-from-anyone-else-hides-nothing \
    {AUDIT 2026-10-25 #17: a <notice/> in a message from a contact who is no transport's user, or in a groupchat message, is an ordinary message (a row, no <Nudge>), live and from the archive; the gateway's own is still claimed} \
    {*}$::mtg::common -body {
        [c store] commit [list [::tacky::core::storage::op_roster_put [c account_id] nurse@capulet.lit \
            -subscription both -name Nurse]]
        set ::_emitted {}
        c conn feed [j message -type chat -from nurse@capulet.lit/phone -to juliet@capulet.lit -id n2 {
            j body -body "you will not see me"
            j notice -ns https://ns.another.im/mtproto/1 -chat 7001
        }]
        update
        set nurse [j message -type chat -from nurse@capulet.lit/phone { j body -body x; j notice -ns https://ns.another.im/mtproto/1 -chat 1 }]
        set room [j message -type groupchat -from romeo@tg.example/nick { j body -body x; j notice -ns https://ns.another.im/mtproto/1 -chat 1 }]
        set gw [j message -type chat -from romeo+e2e-1@tg.example { j body -body x; j notice -ns https://ns.another.im/mtproto/1 }]
        list [llength [::mtg::events mtproto <Nudge>]] \
            [lmap r [c message messagestore rows nurse@capulet.lit] { dict get $r body }] \
            [c mtproto claimsArchived $nurse] [c mtproto claimsArchived $room] [c mtproto claimsArchived $gw]
    } -result {0 {{you will not see me}} 0 0 1}

test mtproto-a-gateway-counter-far-behind-is-a-reset-not-a-duplicate \
    {AUDIT 2026-10-25 #14: an item numbered far behind the last one taken (a gateway whose counter started again) is taken, not answered and dropped; one just behind it is still a redelivery} \
    {*}$::mtg::common -body {
        set cjid [::mtg::ready]
        set rjid [::mtg::peerChat $cjid]
        set v [d mtproto info vars Chats]
        set out {}
        dict set $v $rjid gw_seq 5000
        c message send -chat $cjid -body "after a reset"
        ::mtg::pump
        lappend out [::mtg::bodies d $rjid] [dict get [set $v] $rjid gw_seq]
        set n [dict get [set $v] $rjid gw_seq]
        dict set $v $rjid gw_seq [expr {$n + 3}]
        c message send -chat $cjid -body "a redelivery"
        ::mtg::pump
        lappend out [::mtg::bodies d $rjid]
    } -result {{{after a reset}} 2 {{after a reset}}}

test mtproto-one-file-id-in-two-chats-keeps-two-keys \
    {AUDIT 2026-10-25 #13: a gateway that names chat A's file id again in chat B gets a reference and an url of B's own: A's reference and key stay as they were} \
    {*}$::mtg::common -body {
        set cjid [::mtg::ready]
        set rjid [::mtg::peerChat $cjid]
        c message send_file -chat $cjid -path [::mtg::mkfile a.bin [string repeat A 64]]
        ::mtg::pump
        set attA [lindex [dict get [lindex [::mtg::rows d $rjid] end] attachments] 0]
        set id [::tacky::xmpp::client::mtproto::url_id [dict get $attA url]]
        set keyA [dict get [[d store] mtproto_file [d account_id] [dict get $attA url]] key]
        # A second chat, whose next file the gateway numbers with A's id.
        set c2 [::mtg::ready]
        set r2 [::mtg::peerChat $c2]
        set ::mtg::NextFile [expr {$id - 1}]
        c message send_file -chat $c2 -path [::mtg::mkfile b.bin [string repeat B 64]]
        ::mtg::pump
        set attB [lindex [dict get [lindex [::mtg::rows d $r2] end] attachments] 0]
        set fA [[d store] mtproto_file [d account_id] [dict get $attA url]]
        set fB [[d store] mtproto_file [d account_id] [dict get $attB url]]
        list [expr {[::tacky::xmpp::client::mtproto::url_id [dict get $attB url]] == $id}] \
            [expr {[dict get $attA url] ne [dict get $attB url]}] \
            [dict get $fA chat_jid] [expr {[dict get $fA key] eq $keyA}] \
            [dict get $fB chat_jid] [expr {[dict get $fB key] ne $keyA}]
    } -result {1 1 juliet+e2e-7001@tg.example 1 juliet+e2e-7002@tg.example 1}

test mtproto-a-chat-whose-stored-state-is-unreadable-is-ended-on-load \
    {AUDIT 2026-10-25 #11: a chat whose stored engine state lacks a key is ended (reason state) as the store is read, its secrets dropped; its next delivery is answered, never an internal error from inside the engine} \
    {*}$::mtg::common -body {
        set cjid [::mtg::ready]
        set rjid [::mtg::peerChat $cjid]
        set v [d mtproto info vars Chats]
        dict set $v $rjid engine [dict remove [dict get [set $v] $rjid engine] held]
        d mtproto Save $rjid
        set $v [dict create]
        d mtproto LoadChats
        set st [d mtproto state -chat $rjid]
        set before [array names ::mtg::Answers]
        c message send -chat $cjid -body "after"
        ::mtg::pump
        set a [lmap id [array names ::mtg::Answers] {
            if {$id in $before} continue
            set ::mtg::Answers($id)
        }]
        list [dict get $st state] [dict get $st reason] \
            [lmap x $a { xsearch $x error not-owner -get tag }]
    } -result {ended state not-owner}

test mtproto-a-direct-chat-is-parked \
    {the direct mode between two XMPP devices (1.2.0 to 1.3.0-rc7) is parked to 2.0: a chat of it in the store (its blob names the peer's device) loads ended, reason parked, still claimed (nothing to its JID in clear); ending it sends nothing; neither the caps nor an iq handler carry https://ns.another.im/mtproto-direct/0, whose iq is answered as by a client that never heard of it} \
    {*}$::mtg::common -body {
        set djid romeo@montague.lit/mtproto-77
        [c store] commit [list [::tacky::core::storage::op_mtproto_chat_put [c account_id] $djid \
            [dict create chat_id 77 peer romeo@montague.lit access_hash 0 role creator owner balcony \
                state ready created 1 state_blob [encoding convertto utf-8 \
                    [dict create device romeo@montague.lit/garden ttl 0 verified 0]]]]]
        set [c mtproto info vars Chats] [dict create]
        c mtproto LoadChats
        set st [c mtproto state -chat $djid]
        c conn fire_ready 0
        c conn clear
        c mtproto end -chat $djid
        set toPeer [llength [lmap w [c conn get_written] {
            if {![string match romeo@montague.lit* [xsearch $w -get @to]]} continue; set w }]]
        set id [::mtg::deliver c romeo@montague.lit/garden [j e2e -ns https://ns.another.im/mtproto-direct/0 -chat 7 { j request }]]
        set iq [lindex [c conn get_written] end]
        list [dict get $st state] [dict get $st reason] [c privateChat $djid] $toPeer \
            [xsearch $iq -get @type] [expr {[xsearch $iq -get @id] eq $id}] \
            [expr {"https://ns.another.im/mtproto-direct/0" in [set [lindex [c.caps info vars features] 0]]}]
    } -result {ended parked mtproto 0 error 1 0}

test mtproto-only-a-gateway-with-the-feature-speaks-for-secret-chats \
    {AUDIT 2026-10-25 #16: the e2e-N shape of a transport user is a secret chat only at a domain whose disco#info carries the feature and never for a room we know: a room's PM with the nick e2e-5 sends as any PM; an iq from a domain without the feature is forbidden, from one not asked yet service-unavailable and the domain asked} \
    {*}$::mtg::common -body {
        [c store] commit [list [::tacky::core::storage::op_roster_put [c account_id] other.example \
            -subscription both -name Other]]
        set out [list [c privateChat romeo+e2e-5@tg.example]]
        mock_rename ::tacky_muc IsKnown IsKnown.real
        mock_proc ::tacky_muc IsKnown {room} {
            expr {$room eq "room@tg.example"}
        }
        try {
            lappend out [c privateChat room+e2e-5@tg.example]
            set id [::mtg::deliver c room+e2e-5@tg.example [j typing -ns https://ns.another.im/mtproto/1]]
            ::mtg::pump
            lappend out [xsearch $::mtg::Answers($id) error forbidden -get tag]
        } finally {
            mock_rename ::tacky_muc IsKnown {}
            mock_rename ::tacky_muc IsKnown.real IsKnown
        }
        c conn clear
        set id [::mtg::deliver c bob+e2e-9@other.example [j typing -ns https://ns.another.im/mtproto/1]]
        set w [c conn get_written]
        lappend out [lindex [lmap s $w { xsearch $s error service-unavailable -get tag }] end]
        lappend out [llength [lmap s $w {
            if {[xsearch $s -get @to] ne "other.example"} continue; set s }]]
        c mtproto OnDomainInfo other.example "" [j iq -type result -from other.example {
            j query -ns http://jabber.org/protocol/disco#info { j identity -category gateway -type x }
        }]
        lappend out [c privateChat bob+e2e-9@other.example]
        set id [::mtg::deliver c bob+e2e-9@other.example [j typing -ns https://ns.another.im/mtproto/1]]
        lappend out [xsearch [lindex [c conn get_written] end] error forbidden -get tag]
    } -result {mtproto {} forbidden service-unavailable 1 {} forbidden}
