# Tests for the messages a device asks another device of the account for
# (historyrelay.tcl, https://ns.another.im/history-relay/0): who is answered and who is
# not, what an answer holds, what the asking device asks for and what it
# keeps of an answer. The other device is played with an omemo_test_peer
# and a seal keypair (drafts_harness.tcl); which devices are online is the
# module's OnlineDevices, set here (::hr_online, ::hr_show), and whether a
# history transfer runs is historytransfer active, set here (::hr_busy)
# until the transfer has its own.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::draftsharness

set acc user@example.com
set NS_HR https://ns.another.im/history-relay/0
set NS_S1 https://ns.another.im/sealed/1
set hr_peer $acc/laptop

tacky::type::method tacky_historyrelay OnlineDevices {} {
    lmap jid $::hr_online { list $jid [dict getdef $::hr_show $jid ""] }
}
tacky::type::method tacky_historytransfer active {} { expr {[info exists ::hr_busy] && $::hr_busy} }

# The process's clock (tacky::clock) $ms ahead of real time: what the
# deafness rules are read against (historyrelay Now); the fixture thaws it.
set ::hr_skew 0
proc hr_skew {ms} {
    tacky::clock shift [expr {$ms - $::hr_skew}]
    set ::hr_skew $ms
}

set hr_env [tacky_env -mock conn -account $acc -extra-setup {
    set ::hr_online [list $::hr_peer]
    set ::hr_show {}
    set ::hr_busy 0
    set ::hr_events {}
    tacky listen historyrelay <Relayed> [list apply {{ev} {
        lappend ::hr_events [dict remove $ev -acc]
    }}]
    set ::hr_catchups {}
    tacky listen message <CatchupDone> [list apply {{ev} {
        lappend ::hr_catchups [dict remove $ev -acc]
    }}]
} -extra-cleanup {
    ::drafts_h::cleanup
    unset -nocomplain ::hr_catchups ::hr_events ::hr_online ::hr_keys ::hr_show ::hr_busy \
        ::hr_relay ::hr_members ::hr_member_online
    set ::hr_skew 0
    set ::tacky_historyrelay::RETRY_MS 15000
    set ::tacky_historyrelay::RETRY_MAX 20
    set ::hr_peer $::acc/laptop
}]

proc hr_until {script} {
    set end [expr {[clock milliseconds] + 3000}]
    while {![uplevel 1 [list expr $script]]} {
        if {[clock milliseconds] > $end} { error "never: $script" }
        update
        after 2
    }
}

# The last iq this client wrote whose child is <$tag/> of the namespace.
proc hr_written {tag} {
    set out ""
    foreach w [$::_client conn get_written] {
        if {[dict get $w tag] eq "iq" && [xsearch $w $tag -ns $::NS_HR] ne ""} { set out $w }
    }
    return $out
}

proc hr_iq {type id script {from ""}} {
    if {$from eq ""} { set from $::hr_peer }
    $::_client conn feed [uplevel 1 [list j iq -type $type -from $from -to $::acc/phone -id $id $script]]
    update
}

proc hr_answer {id} {
    set out ""
    foreach w [$::_client conn get_written] {
        if {[dict get $w tag] eq "iq" && [xsearch $w -get @id] eq $id
                && [xsearch $w -get @type] in {result error}} { set out $w }
    }
    return $out
}

proc hr_rid {} { binary encode hex [tacky::crypto::random 16] }

proc hr_msg {ts chat body args} {
    dict merge [dict create timestamp $ts chat_jid $chat from_jid $chat from_resource phone \
        body $body server_id s$ts own_id "" origin_id o$ts raw_xml "" encryption omemo] $args
}

proc hr_bodies {chat} {
    lmap m [$::_client message messagestore rows $chat] { dict get $m body }
}

# $text sealed by the other device $o to this client under $rid, at $ts
# (now by default): to this client's seal key, or to $pub when given.
proc hr_seal {o rid text {ts ""} {pub ""}} {
    if {$ts eq ""} { set ts [clock microseconds] }
    set me [::drafts_h::self $::_client]
    if {$pub eq ""} { set pub [dict get $me pub] }
    ::xmpp::client::pte_seal::seal [list $::NS_HR $rid] $ts $text \
        [list [list [dict get $me dev] $pub]] [dict get $o h] $::NS_S1
}

# What this client sealed to the other device $o under $rid: to its seal
# key, or for a request $o made (hr_ask) to that request's one-time key.
proc hr_open {o rid sealed} {
    set priv [expr {[info exists ::hr_keys($rid)] ? $::hr_keys($rid) : [dict get $o priv]}]
    ::tacky::core::xml::parse [::xmpp::client::pte_seal::open [list $::NS_HR $rid] \
        [::xmpp::client::pte_seal::stampOf $sealed] $sealed [dict get $o dev] $priv]
}

# The other device $o asks for $msgs ({chat id origin from} each) in the
# iq $id: the request's id.
# -key: the <ask/>'s key attribute as written, a fresh one-time key's
# public half by default (its secret kept in ::hr_keys for hr_open).
proc hr_ask {id o msgs args} {
    array set opt {-ts "" -rid "" -from "" -key ""}
    array set opt $args
    set rid [expr {$opt(-rid) ne "" ? $opt(-rid) : [hr_rid]}]
    set key $opt(-key)
    if {$key eq ""} {
        lassign [tacky::crypto::generate_keypair] secret pub
        set ::hr_keys($rid) $secret
        set key [binary encode base64 $pub]
    }
    set attrs [expr {$key eq "-" ? {} : [list -key $key]}]
    set text [::tacky::core::xml::write [j ask -ns $::NS_HR -id $rid {*}$attrs {
        foreach m $msgs {
            lassign $m chat mid origin sender
            j msg -chat $chat -id $mid -origin $origin -from $sender
        }
    }]]
    hr_iq set $id [list j request -ns $::NS_HR -id $rid [list j #as-is [hr_seal $o $rid $text $opt(-ts)]]] $opt(-from)
    return $rid
}

# One <result/> as the holder writes a row.
proc hr_result {row} {
    set row [dict merge [::tacky_backup::EmptyRow] $row]
    ::tacky_backup::Node result urn:xmpp:mam:2 {id x} "" [list \
        [::tacky_backup::Node forwarded urn:xmpp:forward:0 {} "" [list \
            [::tacky_backup::Node delay urn:xmpp:delay \
                [dict create stamp [::tacky_backup::Stamp [dict get $row timestamp]]]] \
            [::tacky_backup::MessageElement $row $::acc]]] \
        [::tacky_backup::RowExtension $row]]
}

# The other device $o answers this client's request with $rows and
# $missing ({chat id origin}), signed by $signer ($o by default), sealed
# to the request's one-time key (to this client's seal key with $toSeal).
proc hr_tell {o rows {missing {}} {signer ""} {toSeal 0}} {
    set req [hr_written request]
    set node [lindex [xsearch $req request -ns $::NS_HR] 0]
    set rid [xsearch $node -get @id]
    set ask [hr_open $o $rid [lindex [xsearch $node sealed -ns $::NS_S1] 0]]
    set pub [expr {$toSeal ? "" : [binary decode base64 [xsearch $ask -get @key]]}]
    set text [::tacky::core::xml::write [j told -ns $::NS_HR -id $rid {
        foreach r $rows { j #as-is [hr_result $r] }
        foreach m $missing {
            lassign $m chat mid origin
            j missing -chat $chat -id $mid -origin $origin
        }
    }]]
    set by [expr {$signer eq "" ? $o : $signer}]
    hr_iq result [xsearch $req -get @id] [list j relay -ns $::NS_HR -id $rid [list j #as-is [hr_seal $by $rid $text "" $pub]]]
}

# This client's question is put to the other device $o, which says which
# device it is: the <ask/> this client then sealed to it.
proc hr_asked {o} {
    $::_client historyrelay ask
    hr_until {[hr_written info] ne ""}
    hr_iq result [xsearch [hr_written info] -get @id] [list j info -ns $::NS_HR -device [dict get $o dev]]
    set req [hr_written request]
    if {$req eq ""} { return "" }
    set node [lindex [xsearch $req request -ns $::NS_HR] 0]
    hr_open $o [xsearch $node -get @id] [lindex [xsearch $node sealed -ns $::NS_S1] 0]
}

proc hr_unreadable {chat ts {resource ""}} {
    $::_client message messagestore absorbUnreadable $chat \
        [dict create timestamp $ts server_id s$ts origin_id o$ts from_jid $chat from_resource $resource] not_for_us
}

# -- the device that is asked ------------------------------------------------

test history-relay-holder-answers-a-verified-device {a device of ours the user verified is handed the OMEMO messages it names, sealed to it alone and signed by this one; what is not here, or is not OMEMO's, is named missing} \
    {*}$hr_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc phone
        ::drafts_h::verify $::_client $acc $other
        $::_client message messagestore store [list \
            [hr_msg 1000000 bob@example.com "secret one"] [hr_msg 2000000 bob@example.com "secret two"] \
            [hr_msg 3000000 bob@example.com "of a room on matrix" encryption matrix]]
        set rid [hr_ask r1 $other {
            {bob@example.com s1000000 o1000000 bob@example.com}
            {bob@example.com "" o2000000 bob@example.com}
            {bob@example.com s3000000 o3000000 bob@example.com}
            {bob@example.com s9000000 o9000000 bob@example.com}
        }]
        set a [hr_answer r1]
        set node [lindex [xsearch $a relay -ns $NS_HR] 0]
        set sealed [lindex [xsearch $node sealed -ns $NS_S1] 0]
        set doc [hr_open $other $rid $sealed]
        lassign [::xmpp::client::pte_seal::signature $acc [list $NS_HR $rid] \
            [::xmpp::client::pte_seal::stampOf $sealed] $sealed] signer
        set text [::tacky::core::xml::write $doc]
        list [xsearch $a -get @type] [xsearch $node -get @id] [expr {$signer == [$::_client omemo device_id]}] \
            [dict get $doc tag] [llength [xsearch $doc result -ns urn:xmpp:mam:2]] \
            [string match "*secret one*secret two*" $text] [string match "*matrix*" $text] \
            [lmap m [xsearch $doc missing] { xsearch $m -get @id }]
    } -result [list result * 1 told 2 1 0 {s3000000 s9000000}] -match glob

test history-relay-holder-finds-its-own-send-by-origin-id {a message of the holder's own that has no stanza-id yet (its catch-up has not filled it) is found by its origin-id and sender when the stanza-id asked by finds nothing, and handed over; another sender's row of that origin-id is not} \
    {*}$hr_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc phone
        ::drafts_h::verify $::_client $acc $other
        $::_client message messagestore store [list \
            [hr_msg 5000000 bob@example.com "sent before a catch-up" server_id "" from_jid $acc]]
        set rid [hr_ask r1 $other [list \
            [list bob@example.com s5000000 o5000000 $acc] \
            [list bob@example.com s6000000 o5000000 bob@example.com]]]
        set doc [hr_open $other $rid [lindex [xsearch [lindex [xsearch [hr_answer r1] relay -ns $NS_HR] 0] sealed -ns $NS_S1] 0]]
        list [llength [xsearch $doc result -ns urn:xmpp:mam:2]] \
            [string match "*sent before a catch-up*" [::tacky::core::xml::write $doc]] \
            [lmap m [xsearch $doc missing] { xsearch $m -get @id }]
    } -result {1 1 s6000000}

test history-relay-holder-tells-nobody-else {a device nobody verified, another account, an old request, one asked twice and one with too many messages get the same refusal; the setting turns the answering off} \
    {*}$hr_env -body {
        set other [::drafts_h::other $acc 777]
        set third [::drafts_h::other $acc 888]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::publishKey $acc $third
        ::drafts_h::up $::_client $acc phone
        ::drafts_h::verify $::_client $acc $other
        $::_client message messagestore store [list [hr_msg 1000000 bob@example.com "secret one"]]
        set one {{bob@example.com s1000000 o1000000 bob@example.com}}
        set out {}
        set no {{id} { xsearch [hr_answer $id] error forbidden -get tag }}
        # Not verified.
        hr_ask u1 $third $one -from $acc/tablet
        lappend out [apply $no u1]
        # Another account.
        hr_ask u2 $other $one -from mallory@example.com/x
        lappend out [apply $no u2]
        # Ten minutes old.
        hr_ask u3 $other $one -ts [expr {[clock microseconds] - 600000000}]
        lappend out [apply $no u3]
        # More than a request holds.
        set many {}
        for {set i 0} {$i < 51} {incr i} { lappend many [list bob@example.com s$i o$i bob@example.com] }
        hr_ask u4 $other $many
        lappend out [apply $no u4]
        # The same request again.
        set rid [hr_ask ok $other $one]
        hr_ask u5 $other $one -rid $rid
        lappend out [xsearch [hr_answer ok] -get @type] [apply $no u5]
        # Turned off.
        $::_client setting set -key history_relay -value 0
        hr_ask u6 $other $one
        hr_iq get i1 [list j info -ns $NS_HR]
        lappend out [apply $no u6] [xsearch [hr_answer i1] error service-unavailable -get tag]
    } -result {forbidden forbidden forbidden forbidden result forbidden forbidden service-unavailable}

test history-relay-holder-wants-a-one-time-key {a request without a key, or with one that is not 32 bytes, is refused; an answer is sealed to the request's key alone and does not open with the asker's seal key} \
    {*}$hr_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc phone
        ::drafts_h::verify $::_client $acc $other
        $::_client message messagestore store [list [hr_msg 1000000 bob@example.com "secret one"]]
        set one {{bob@example.com s1000000 o1000000 bob@example.com}}
        set out {}
        hr_ask k1 $other $one -key -
        lappend out [xsearch [hr_answer k1] error forbidden -get tag]
        hr_ask k2 $other $one -key [binary encode base64 [tacky::crypto::random 31]]
        lappend out [xsearch [hr_answer k2] error forbidden -get tag]
        set rid [hr_ask k3 $other $one]
        set sealed [lindex [xsearch [lindex [xsearch [hr_answer k3] relay -ns $NS_HR] 0] sealed -ns $NS_S1] 0]
        set ts [::xmpp::client::pte_seal::stampOf $sealed]
        lappend out [catch {::xmpp::client::pte_seal::open [list $NS_HR $rid] $ts $sealed \
            [dict get $other dev] [dict get $other priv]}]
        lappend out [string match "*secret one*" [::tacky::core::xml::write [hr_open $other $rid $sealed]]]
    } -result {forbidden forbidden 1 1}

test history-relay-sizes-in-steps {the sealed texts are padded with an <rpad/> as their last child: an ask to the next 1024 bytes, an answer to the next 16 KiB, whatever the count} \
    {*}$hr_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc phone
        ::drafts_h::verify $::_client $acc $other
        set text {{o sealed rid} {
            ::xmpp::client::pte_seal::open [list $::NS_HR $rid] [::xmpp::client::pte_seal::stampOf $sealed] \
                $sealed [dict get $o dev] [expr {[info exists ::hr_keys($rid)] ? $::hr_keys($rid) : [dict get $o priv]}]
        }}
        set out {}
        # Asks of 1 and of 50 ids.
        foreach n {1 50} {
            set ms [list $::_client message messagestore]
            set db [set [{*}$ms info vars db]]
            $db eval {DELETE FROM chat_unreadable_msg}
            $db eval {DELETE FROM chat_message}
            for {set i 1} {$i <= $n} {incr i} { hr_unreadable bob@example.com [expr {($n * 100 + $i) * 1000000}] }
            set ::hr_events {}
            $::_client conn clear
            $::_client historyrelay ask
            hr_until {[hr_written info] ne ""}
            hr_iq result [xsearch [hr_written info] -get @id] [list j info -ns $NS_HR -device 777]
            set node [lindex [xsearch [hr_written request] request -ns $NS_HR] 0]
            set t [apply $text $other [lindex [xsearch $node sealed -ns $NS_S1] 0] [xsearch $node -get @id]]
            set doc [::tacky::core::xml::parse $t]
            lappend out [string length [encoding convertto utf-8 $t]] [llength [xsearch $doc msg]] \
                [dict get [lindex [dict get $doc children] end] tag]
            # Let the request end before the next one, the device not deaf.
            hr_tell $other {} {}
            update
            set [$::_client historyrelay info vars Deaf] {}
        }
        # Answers of 1 and of 30 rows.
        set rows {}
        for {set i 1} {$i <= 30} {incr i} { lappend rows [hr_msg [expr {$i * 1000000}] bob@example.com "secret $i [string repeat x 400]"] }
        $::_client message messagestore store $rows
        foreach n {1 30} {
            set msgs {}
            for {set i 1} {$i <= $n} {incr i} { lappend msgs [list bob@example.com s[expr {$i * 1000000}] "" bob@example.com] }
            set rid [hr_ask a$n $other $msgs]
            set sealed [lindex [xsearch [lindex [xsearch [hr_answer a$n] relay -ns $NS_HR] 0] sealed -ns $NS_S1] 0]
            set t [apply $text $other $sealed $rid]
            set doc [::tacky::core::xml::parse $t]
            lappend out [expr {[string length [encoding convertto utf-8 $t]] % 16384}] \
                [llength [xsearch $doc result -ns urn:xmpp:mam:2]] [dict get [lindex [dict get $doc children] end] tag]
        }
        set out
    } -result {1024 1 rpad 5120 50 rpad 0 1 rpad 0 30 rpad}

test history-relay-holder-hands-on-what-it-was-handed {a row another device of ours handed over here (transferred_from set) is handed on when asked for; the record does not say it was second hand, the asker marks it with this holder} \
    {*}$hr_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc phone
        ::drafts_h::verify $::_client $acc $other
        set row [dict merge [::tacky_backup::EmptyRow] [hr_msg 1000000 bob@example.com "handed over once"]]
        set stamps [$::_client message messagestore adoptAllTransferred [list $row] 555]
        set kept [lindex [$::_client message messagestore rows bob@example.com] end]
        set rid [hr_ask r1 $other {{bob@example.com s1000000 o1000000 bob@example.com}}]
        set node [lindex [xsearch [hr_answer r1] relay -ns $NS_HR] 0]
        set doc [hr_open $other $rid [lindex [xsearch $node sealed -ns $NS_S1] 0]]
        set results [xsearch $doc result -ns urn:xmpp:mam:2]
        set got [::tacky_backup::RowFromResult [lindex $results 0] $acc]
        list [expr {$stamps ne {{}}}] [dict get $kept transferred_from] [llength $results] \
            [dict get $got body] [dict getdef $got transferred_from 0]
    } -result {1 555 1 {handed over once} 0}

test history-relay-hands-over-mls-rows {a room's MLS message the holder read (encryption mls, as the mls module files it) is handed over when asked for, and the asker keeps it as an mls row marked with the holder; a matrix row beside it stays missing} \
    {*}$hr_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc phone
        ::drafts_h::verify $::_client $acc $other
        set room room@conference.example.com
        $::_client message messagestore store [list \
            [hr_msg 1000000 $room "sealed for the group" from_jid $room/bob encryption mls sender_fp aabb] \
            [hr_msg 2000000 $room "of a matrix room" from_jid $room/bob encryption matrix]]
        set rid [hr_ask r1 $other [list [list $room s1000000 o1000000 $room/bob] \
            [list $room s2000000 o2000000 $room/bob]]]
        set node [lindex [xsearch [hr_answer r1] relay -ns $NS_HR] 0]
        set doc [hr_open $other $rid [lindex [xsearch $node sealed -ns $NS_S1] 0]]
        set results [xsearch $doc result -ns urn:xmpp:mam:2]
        set handed [lmap r $results { dict get [::tacky_backup::RowFromResult $r $acc] encryption }]
        set missing [lmap m [xsearch $doc missing] { xsearch $m -get @id }]
        # The asker: the same row, handed over by device 777 for its run.
        set chat dave@example.com
        hr_unreadable $chat 5000000
        hr_asked $other
        hr_tell $other [list [hr_msg 5000000 $chat "sealed for the asker" encryption mls sender_fp ccdd]]
        hr_until {[llength $::hr_events]}
        set kept [lmap m [$::_client message messagestore rows $chat] {
            if {[dict get $m body] eq ""} continue
            list [dict get $m body] [dict get $m encryption] [dict getdef $m transferred_from 0]
        }]
        list $handed $missing $kept
    } -result {mls s2000000 {{{sealed for the asker} mls 777}}}

test history-relay-holder-leaves-the-secret-chats-out {a message of a secret chat is not handed over, whoever asks} \
    {*}$hr_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc phone
        ::drafts_h::verify $::_client $acc $other
        set ms [list $::_client message messagestore]
        set db [set [{*}$ms info vars db]]
        set a [set [{*}$ms info vars account]]
        set chats [encoding convertto utf-8 [list carol@example.com/desk]]
        $db eval {INSERT INTO module_state(account_id, module, key, value) VALUES ($a, 'otr', 'chats', @chats)}
        {*}$ms store [list [hr_msg 3000000 carol@example.com/desk "in the secret chat"]]
        {*}$ms store [list [hr_msg 4000000 bob@example.com "said under OTR" encryption otr]]
        set rid [hr_ask r1 $other {
            {carol@example.com/desk s3000000 o3000000 carol@example.com/desk}
            {bob@example.com s4000000 o4000000 bob@example.com}
        }]
        set node [lindex [xsearch [hr_answer r1] relay -ns $NS_HR] 0]
        set doc [hr_open $other $rid [lindex [xsearch $node sealed -ns $NS_S1] 0]]
        list [llength [xsearch $doc result -ns urn:xmpp:mam:2]] [llength [xsearch $doc missing]]
    } -result {0 2}

test history-relay-holder-answers-only-so-much {a device that asks more often than the window allows is told so, and another device is still answered} \
    {*}$hr_env -body {
        set other [::drafts_h::other $acc 777]
        set third [::drafts_h::other $acc 888]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::publishKey $acc $third
        ::drafts_h::up $::_client $acc phone
        ::drafts_h::verify $::_client $acc $other
        ::drafts_h::verify $::_client $acc $third
        set one {{bob@example.com s1000000 o1000000 bob@example.com}}
        set var ::tacky_historyrelay::REQUESTS_MAX
        set was [set $var]
        set $var 2
        try {
            hr_ask a1 $other $one
            hr_ask a2 $other $one
            hr_ask a3 $other $one
            hr_ask b1 $third $one -from $acc/tablet
        } finally {
            set $var $was
        }
        list [xsearch [hr_answer a2] -get @type] [xsearch [hr_answer a3] error resource-constraint -get tag] \
            [xsearch [hr_answer b1] -get @type]
    } -result {result resource-constraint result}

# -- the device that asks ----------------------------------------------------

test history-relay-asker-keeps-what-it-asked-for {a device asks a verified device of ours for the messages it cannot read, by their ids, and keeps the answer in place of the run, marked as handed over by that device (transferred_from); a message it did not ask for is not kept, and what is missing is not asked for again; <Relayed> names the device, and the chat is told message <CatchupDone> with the count kept, which this module does not take for a catch-up to ask after} \
    {*}$hr_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc phone
        ::drafts_h::verify $::_client $acc $other
        foreach ts {1000000 2000000 3000000} { hr_unreadable bob@example.com $ts }
        set ask [hr_asked $other]
        set asked [lsort [lmap m [xsearch $ask msg] { xsearch $m -get @id }]]
        hr_tell $other [list [hr_msg 1000000 bob@example.com "secret one" sender_fp ccdd] \
            [hr_msg 2000000 bob@example.com "secret two"] \
            [hr_msg 7000000 bob@example.com "nobody asked for this"]] \
            {{bob@example.com s3000000 o3000000}}
        hr_until {[llength $::hr_events]}
        # The next look is NEXT_MS away, not a catch-up's START_MS: it
        # finds nobody left to ask and counts that.
        hr_until {[set [$::_client historyrelay info vars Idle]] > 0}
        set store [list $::_client message messagestore]
        set rows [lmap m [{*}$store rows bob@example.com] {
            if {[dict get $m body] eq ""} continue
            list [dict get $m body] [dict get $m sender_fp] [dict getdef $m transferred_from 0]
        }]
        set before [llength [$::_client conn get_written]]
        set again [$::_client historyrelay ask]
        update
        list [dict get $ask tag] $asked $rows [dict get [{*}$store runOf bob@example.com 1000000] run not_for_us] \
            [lindex $::hr_events 0] $again \
            [llength [lsearch -all -inline [lrange [$::_client conn get_written] $before end] *request*]] $::hr_catchups
    } -result [list ask {s1000000 s2000000 s3000000} {{{secret one} {} 777} {{secret two} {} 777}} 1 \
        {-count 2 -chats bob@example.com -device 777 -jid user@example.com} 1 0 {{-jid bob@example.com -count 2}}]

test history-relay-asker-keeps-a-row-the-holder-has-no-stanza-id-for {an answered row without a stanza-id (the holder's own send before its catch-up) is matched to what was asked by its origin-id, kept in place of the run under the stanza-id it was asked by} \
    {*}$hr_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc phone
        ::drafts_h::verify $::_client $acc $other
        hr_unreadable bob@example.com 1000000
        hr_asked $other
        hr_tell $other [list [hr_msg 1000000 bob@example.com "from the holder itself" server_id ""]]
        hr_until {[llength $::hr_events]}
        set rows [lmap m [$::_client message messagestore rows bob@example.com] {
            if {[dict get $m body] eq ""} continue
            list [dict get $m body] [dict get $m server_id] [dict getdef $m transferred_from 0]
        }]
        list $rows [llength [$::_client message messagestore unreadableList 10]]
    } -result {{{{from the holder itself} s1000000 777}} 0}

test history-relay-asker-skips-what-no-device-read {a secret chat's unreadable messages and one from a sender the room did not name are never asked for} \
    {*}$hr_env -body {
        set ms [list $::_client message messagestore]
        set db [set [{*}$ms info vars db]]
        set a [set [{*}$ms info vars account]]
        set chats [encoding convertto utf-8 [list carol@example.com/desk]]
        $db eval {INSERT INTO module_state(account_id, module, key, value) VALUES ($a, 'otr', 'chats', @chats)}
        hr_unreadable bob@example.com 1000000
        hr_unreadable carol@example.com/desk 2000000
        {*}$ms absorbUnreadable room@muc.example.com \
            [dict create timestamp 3000000 server_id s3000000 origin_id o3000000 from_jid room@muc.example.com/x] unknown_sender
        lmap m [{*}$ms unreadableList 10] { lindex $m 1 }
    } -result {s1000000}

test history-relay-asker-asks-only-a-verified-device {while no device of ours is verified here nobody is asked anything; an answer signed by another device than the one asked is not kept} \
    {*}$hr_env -body {
        set other [::drafts_h::other $acc 777]
        set third [::drafts_h::other $acc 888]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::publishKey $acc $third
        ::drafts_h::up $::_client $acc phone
        hr_unreadable bob@example.com 1000000
        $::_client historyrelay ask
        update
        set unverified [hr_written info]
        ::drafts_h::verify $::_client $acc $other
        ::drafts_h::verify $::_client $acc $third
        set ::hr_online [list $acc/desk]
        set ::hr_peer $acc/desk
        set ask [hr_asked $other]
        hr_tell $other [list [hr_msg 1000000 bob@example.com "forged"]] {} $third
        update
        list $unverified [dict get $ask tag] [hr_bodies bob@example.com] $::hr_events
    } -result {{} ask {{}} {}}

test history-relay-asker-opens-with-the-one-time-key {the request carries a fresh 32-byte key; an answer sealed to the asker's seal key instead of it is not kept} \
    {*}$hr_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc phone
        ::drafts_h::verify $::_client $acc $other
        hr_unreadable bob@example.com 1000000
        set ask [hr_asked $other]
        hr_tell $other [list [hr_msg 1000000 bob@example.com "secret one"]] {} "" 1
        update
        list [string length [binary decode base64 [xsearch $ask -get @key]]] [hr_bodies bob@example.com] $::hr_events
    } -result {32 {{}} {}}

# No pump pending (a catch-up's at the sign-in waits START_MS).
proc hr_quiet {} {
    set t [$::_client historyrelay info vars Timer]
    after cancel [set $t]
    set $t ""
}

# The <info/> iqs this client wrote, by their to.
proc hr_infos {} {
    set out {}
    foreach w [$::_client conn get_written] {
        if {[dict get $w tag] eq "iq" && [xsearch $w info -ns $::NS_HR] ne ""} { lappend out [xsearch $w -get @to] }
    }
    return $out
}

# Answer the last <info/> with device $dev.
proc hr_info_answer {dev} {
    hr_iq result [xsearch [hr_written info] -get @id] [list j info -ns $::NS_HR -device $dev] \
        [xsearch [hr_written info] -get @to]
}

test history-relay-asker-skips-unverified-devices {a device that said it is one the user did not verify is not asked again, even when its deafness ran out; a verified one is} \
    {*}$hr_env -body {
        set other [::drafts_h::other $acc 777]
        set third [::drafts_h::other $acc 888]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::publishKey $acc $third
        ::drafts_h::up $::_client $acc phone
        ::drafts_h::verify $::_client $acc $other
        set ::hr_online [list $acc/laptop $acc/tablet]
        hr_unreadable bob@example.com 1000000
        $::_client historyrelay ask
        hr_until {[hr_written info] ne ""}
        set first [hr_written info]
        # The first says it is the unverified 888.
        hr_iq result [xsearch $first -get @id] [list j info -ns $NS_HR -device 888] [xsearch $first -get @to]
        hr_until {[llength [hr_infos]] == 2}
        set second [hr_written info]
        hr_iq result [xsearch $second -get @id] [list j info -ns $NS_HR -device 777] [xsearch $second -get @to]
        set req [hr_written request]
        set ::hr_peer [xsearch $second -get @to]
        hr_tell $other {} {}
        update
        set before [hr_infos]
        # Both deaf now (888 refused, 777 gave nothing); an hour later only 777's is asked.
        hr_skew 3600000
        $::_client conn clear
        hr_unreadable bob@example.com 2000000
        $::_client historyrelay ask
        update
        list [xsearch $first -get @to] [xsearch $second -get @to] [expr {$req ne ""}] [llength $before] [hr_infos]
    } -result [list user@example.com/laptop user@example.com/tablet 1 2 user@example.com/tablet]

test history-relay-a-false-claim-keeps-nobody-out {a resource of ours that says it is the verified device and then cannot answer as it does not keep that device's own resource from being asked, and its claim is forgotten} \
    {*}$hr_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc phone
        ::drafts_h::verify $::_client $acc $other
        set ::hr_online [list $acc/liar $acc/real]
        hr_unreadable bob@example.com 1000000
        $::_client historyrelay ask
        hr_until {[hr_written info] ne ""}
        set first [xsearch [hr_written info] -get @to]
        # The liar says it is 777, then answers the request with an error.
        hr_info_answer 777
        hr_until {[hr_written request] ne ""}
        set req [hr_written request]
        hr_iq error [xsearch $req -get @id] {j error -type cancel { j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas }} \
            [xsearch $req -get @to]
        set asked [expr {![catch { hr_until {"$::acc/real" in [hr_infos]} }]}]
        list $first [xsearch $req -get @to] $asked \
            [dict exists [set [$::_client historyrelay info vars Devs]] $acc/liar]
    } -result [list user@example.com/liar user@example.com/liar 1 0]

test history-relay-asker-orders-the-holders {present devices before away ones, then the one active last} \
    {*}$hr_env -body {
        foreach d {771 772 773} {
            set o [::drafts_h::other $acc $d]
            ::drafts_h::publishKey $acc $o
        }
        ::drafts_h::up $::_client $acc phone
        foreach d {771 772 773} { ::drafts_h::verify $::_client $acc [::drafts_h::other $acc $d] }
        foreach {d at} {771 100 772 300 773 200} {
            $::_client omemo PutRow $acc $d [dict replace [$::_client omemo Row $acc $d] last_active $at]
        }
        set ::hr_online [list $acc/a $acc/b $acc/c]
        set ::hr_show [dict create $acc/b away]
        set [$::_client historyrelay info vars Devs] [dict create $acc/a 771 $acc/b 772 $acc/c 773]
        $::_client historyrelay Candidates
    } -result {user@example.com/c user@example.com/a user@example.com/b}

test history-relay-deafness-runs-out {a device that answered nothing is not asked for ten minutes, one that said it answered enough for an hour} \
    {*}$hr_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc phone
        ::drafts_h::verify $::_client $acc $other
        hr_unreadable bob@example.com 1000000
        hr_unreadable bob@example.com 2000000
        set out {}
        # Times out on <info/>: an error answer in its place.
        $::_client historyrelay ask
        hr_until {[hr_written info] ne ""}
        hr_iq error [xsearch [hr_written info] -get @id] {j error -type cancel { j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas }}
        foreach skew {599000 601000} {
            hr_skew $skew
            lappend out [llength [$::_client historyrelay Candidates]]
        }
        # Says it answered enough: an hour.
        hr_skew 601000
        $::_client conn clear
        hr_asked $other
        hr_iq error [xsearch [hr_written request] -get @id] {j error -type wait { j resource-constraint -ns urn:ietf:params:xml:ns:xmpp-stanzas }}
        foreach skew {3000000 4300000} {
            hr_skew $skew
            lappend out [llength [$::_client historyrelay Candidates]]
        }
        set out
    } -result {0 1 0 1}

test history-relay-a-late-answer-is-no-refusal {an <info/> or a request that is not answered in time (the iq's remote-server-timeout) lets the device be a minute, not ten, and what the request asked is asked of it again; the <info/> waits long enough for an answer queued behind a large one on a shaped stream} \
    {*}$hr_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc phone
        ::drafts_h::verify $::_client $acc $other
        hr_unreadable bob@example.com 1000000
        set out [expr {$::tacky_historyrelay::INFO_TIMEOUT_MS >= 20000}]
        set late {j error -type wait { j remote-server-timeout -ns urn:ietf:params:xml:ns:xmpp-stanzas }}
        $::_client historyrelay ask
        hr_until {[hr_written info] ne ""}
        hr_iq error [xsearch [hr_written info] -get @id] $late
        foreach skew {59000 61000} {
            hr_skew $skew
            lappend out [llength [$::_client historyrelay Candidates]]
        }
        $::_client conn clear
        set ask1 [hr_asked $other]
        hr_iq error [xsearch [hr_written request] -get @id] $late
        foreach skew {120000 122000} {
            hr_skew $skew
            lappend out [llength [$::_client historyrelay Candidates]]
        }
        $::_client conn clear
        set ask2 [hr_asked $other]
        lappend out [lmap a [list $ask1 $ask2] { lmap m [xsearch $a msg] { xsearch $m -get @id } }]
    } -result {1 0 1 0 1 {s1000000 s1000000}}

test history-relay-asks-once-after-the-last-catch-up {a catch-up of five chats sends one request, after the last of them settled} \
    {*}$hr_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc phone
        ::drafts_h::verify $::_client $acc $other
        hr_unreadable bob@example.com 1000000
        set var ::tacky_historyrelay::START_MS
        set was [set $var]
        set $var 80
        try {
            foreach c {a b c d e} {
                $::_client emit message <CatchupDone> -jid $c@example.com -count 1
                after 30
                update
            }
            set early [llength [hr_infos]]
            after 150
            update
        } finally {
            set $var $was
        }
        list $early [llength [hr_infos]]
    } -result {0 1}

test history-relay-waits-for-a-transfer {nothing is asked while a history transfer runs here; once it ends, the others are asked once} \
    {*}$hr_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc phone
        ::drafts_h::verify $::_client $acc $other
        hr_unreadable bob@example.com 1000000
        set ::hr_busy 1
        $::_client historyrelay ask
        update
        set during [llength [hr_infos]]
        set ::hr_busy 0
        $::_client emit historytransfer <Done> -count 0 -skipped 0 -chats {}
        hr_until {[llength [hr_infos]] > 0}
        after 20
        update
        list $during [llength [hr_infos]]
    } -result {0 1}

test history-relay-asks-a-device-coming-online {an own device that speaks this coming online, or one the user just verified, is asked} \
    {*}$hr_env -body {
        set other [::drafts_h::other $acc 777]
        set fourth [::drafts_h::other $acc 778]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::publishKey $acc $fourth
        ::drafts_h::up $::_client $acc phone
        ::drafts_h::verify $::_client $acc $other
        hr_unreadable bob@example.com 1000000
        set ::hr_online {}
        hr_quiet
        $::_client emit presence <Changed> -jid $acc -show available -status "" -idle_since 0
        update
        set none [llength [hr_infos]]
        set ::hr_online [list $acc/laptop]
        $::_client emit presence <Changed> -jid $acc -show available -status "" -idle_since 0
        hr_until {[llength [hr_infos]] > 0}
        set online [hr_infos]
        hr_info_answer 777
        hr_tell $other {} {}
        update
        # The laptop is deaf now; the tablet was online already, and is asked
        # once the user verified its device.
        hr_quiet
        $::_client conn clear
        set ::hr_online [list $acc/laptop $acc/tablet]
        set [$::_client historyrelay info vars Online] $::hr_online
        ::drafts_h::verify $::_client $acc $fourth
        $::_client emit omemo <TrustChanged> -jid $acc -device 778 -state trusted
        hr_until {[llength [hr_infos]] > 0}
        list $none $online [hr_infos]
    } -result {0 user@example.com/laptop user@example.com/tablet}

test history-relay-asks-after-a-catch-up {a catch-up that stored something starts the asking by itself; with the setting off nothing is asked} \
    {*}$hr_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc phone
        ::drafts_h::verify $::_client $acc $other
        hr_unreadable bob@example.com 1000000
        set var ::tacky_historyrelay::START_MS
        set was [set $var]
        set $var 10
        try {
            $::_client setting set -key history_relay -value 0
            $::_client emit message <CatchupDone> -jid bob@example.com -count 1
            after 60
            update
            set off [hr_written info]
            $::_client setting set -key history_relay -value 1
            $::_client emit message <CatchupDone> -jid bob@example.com -count 1
            hr_until {[hr_written info] ne ""}
        } finally {
            set $var $was
        }
        list $off [xsearch [hr_written info] -get @to] [catch {$::_client historyrelay ask}]
    } -result [list {} $hr_peer 0]

test history-relay-looks-again-when-nobody-is-there {with something to ask for and no device to ask, it looks again a while later, so a device whose presence comes after the first look is asked; with nobody ever there it stops after so many looks} \
    {*}$hr_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc phone
        ::drafts_h::verify $::_client $acc $other
        hr_unreadable bob@example.com 1000000
        set ::tacky_historyrelay::RETRY_MS 20
        set ::tacky_historyrelay::RETRY_MAX 3
        set idle [$::_client historyrelay info vars Idle]
        set timer [$::_client historyrelay info vars Timer]
        # Nobody online: three looks, then nothing pending.
        set ::hr_online {}
        $::_client historyrelay ask
        hr_until {[set $idle] == 3 && [set $timer] eq ""}
        after 60
        update
        set out [list [set $idle] [set $timer] [llength [hr_infos]]]
        # Nobody at the first look; the laptop's presence (not its event)
        # comes before the next.
        $::_client historyrelay ask
        set ::hr_online [list $::hr_peer]
        hr_until {[llength [hr_infos]] > 0}
        lappend out [hr_infos] [set $idle]
    } -result [list 3 {} 0 user@example.com/laptop 0]

test history-relay-asks-again-for-what-was-left-out {what an answer named neither as a result nor as missing (left out for its size) is asked of that device again in the next request, and nothing else is; an answer that names nothing it was asked lets the device be a while} \
    {*}$hr_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc phone
        ::drafts_h::verify $::_client $acc $other
        foreach ts {1000000 2000000 3000000} { hr_unreadable bob@example.com $ts }
        set first [lsort [lmap m [xsearch [hr_asked $other] msg] { xsearch $m -get @id }]]
        # 3000000 kept, 2000000 missing, 1000000 left out.
        hr_tell $other [list [hr_msg 3000000 bob@example.com "three"]] {{bob@example.com s2000000 o2000000}}
        hr_until {[llength $::hr_events]}
        hr_quiet
        $::_client conn clear
        set second [lmap m [xsearch [hr_asked $other] msg] { xsearch $m -get @id }]
        # An answer naming nothing that was asked.
        hr_tell $other {} {{bob@example.com s9 o9}}
        update
        list $first $second [llength [$::_client historyrelay Candidates]]
    } -result {{s1000000 s2000000 s3000000} s1000000 0}

test history-relay-asks-at-a-session's-start {a session's start starts the asking by itself, though no catch-up stored anything} \
    {*}$hr_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc phone
        ::drafts_h::verify $::_client $acc $other
        hr_unreadable bob@example.com 1000000
        hr_quiet
        set var ::tacky_historyrelay::START_MS
        set was [set $var]
        set $var 10
        try {
            $::_client bus publish <Ready>
            set early [llength [hr_infos]]
            hr_until {[hr_written info] ne ""}
        } finally {
            set $var $was
        }
        list $early [xsearch [hr_written info] -get @to]
    } -result [list 0 $hr_peer]

test history-relay-settles-the-runs-at-a-session's-start {a run an earlier build left at its old stamp is put back at the last message it counts when a session starts, and its chat's row is told} \
    {*}$hr_env -body {
        set ms [list $::_client message messagestore]
        set db [set [{*}$ms info vars db]]
        set a [set [{*}$ms info vars account]]
        hr_unreadable bob@example.com 1000000
        $db eval {UPDATE chat_message SET timestamp=9000000 WHERE account_id=$a AND chat_jid='bob@example.com' AND unreadable='run'}
        set ::hr_items {}
        tacky listen chatlist <Item> [list apply {{ev} { lappend ::hr_items [dict get $ev -jid] }}]
        hr_quiet
        $::_client bus publish <Ready>
        hr_quiet
        set out [list [dict get [{*}$ms runOf bob@example.com 1000000] timestamp] [lsort -unique $::hr_items]]
        unset ::hr_items
        set out
    } -result {1000000 bob@example.com}

# -- members of an MLS channel (since 1.3.0-rc1, mls-1 §10) ---------------------

set hr_ch proj.secret@mux.example.com

# The channel's membership as mlschannel.tcl would judge it: ::hr_members
# {jid dev ...} its other accounts' vouched devices; ::hr_relay the
# channels with history-from-members on.
tacky::type::method tacky_mls RelayChannels {} { expr {[info exists ::hr_relay] ? $::hr_relay : {}} }
tacky::type::method tacky_mls ChannelOtherMembers {c} { expr {[info exists ::hr_members] ? $::hr_members : {}} }
tacky::type::method tacky_mls ChannelHasMember {c jid dev} {
    if {![info exists ::hr_members]} { return 0 }
    foreach {j d} $::hr_members { if {$j eq $jid && $d == $dev} { return 1 } }
    return 0
}
tacky::type::method tacky_historyrelay MemberResources {jid} {
    expr {[info exists ::hr_member_online] && [dict exists $::hr_member_online $jid]
        ? [dict get $::hr_member_online $jid] : {}}
}

# bob's device 555, its OMEMO key pinned here and verified by the user.
proc hr_bob {} {
    set bob [::drafts_h::other bob@example.com 555]
    ::drafts_h::up $::_client $::acc phone
    catch {$::_client omemo FetchDevicelist bob@example.com legacy}
    ::drafts_h::settle $::acc
    catch {$::_client omemo FetchBundle bob@example.com 555 legacy}
    ::drafts_h::settle $::acc
    hr_until {[$::_client omemo Fingerprint bob@example.com 555] ne ""}
    $::_client omemo trust -jid bob@example.com -device 555 -state trusted
    return $bob
}

# bob asks for $msgs of the channel in iq $id, sealed to the one-time key
# this client's <info/> answer handed out ($key): the request's id.
proc hr_member_ask {id bob key msgs {channel ""}} {
    if {$channel eq ""} { set channel $::hr_ch }
    set rid [hr_rid]
    lassign [tacky::crypto::generate_keypair] secret pub
    set ::hr_keys($rid) $secret
    set text [::tacky::core::xml::write [j ask -ns $::NS_HR -id $rid -key [binary encode base64 $pub] {
        foreach m $msgs {
            lassign $m chat mid origin sender
            j msg -chat $chat -id $mid -origin $origin -from $sender
        }
    }]]
    set sealed [::xmpp::client::pte_seal::seal [list $::NS_HR $rid] [clock microseconds] $text \
        [list [list [$::_client omemo device_id] $key]] [dict get $bob h] $::NS_S1]
    hr_iq set $id [list j request -ns $::NS_HR -id $rid -channel $channel [list j #as-is $sealed]] \
        bob@example.com/pc
    return $rid
}

test history-relay-holder-answers-a-channel-member-for-that-channel-alone {a vouched member of an MLS channel whose history members may fill in, whose device the user verified, is told a one-time key by <info channel/> and answered, sealed to its request's key, with that channel's messages only: a 1:1 message it names is missing; a JID that is no member, and a channel whose history-from-members is off, are refused} \
    {*}$hr_env -body {
        set ::hr_relay [list $hr_ch]
        set ::hr_members {bob@example.com 555}
        set bob [hr_bob]
        $::_client message messagestore store [list \
            [hr_msg 1000000 $hr_ch?join "in the channel" encryption mls from_jid $hr_ch from_resource bob] \
            [hr_msg 2000000 carol@example.com "a 1:1 secret"]]
        hr_iq get i1 [list j info -ns $NS_HR -channel $hr_ch] bob@example.com/pc
        set info [hr_answer i1]
        set key [binary decode base64 [xsearch $info info -ns $NS_HR -get @key]]
        set rid [hr_member_ask r1 $bob $key [list \
            [list $hr_ch?join s1000000 o1000000 bob@example.com] \
            [list carol@example.com s2000000 o2000000 carol@example.com]]]
        set a [hr_answer r1]
        set sealed [lindex [xsearch [lindex [xsearch $a relay -ns $NS_HR] 0] sealed -ns $NS_S1] 0]
        set doc [hr_open $bob $rid $sealed]
        set text [::tacky::core::xml::write $doc]
        # A non-member, and the setting off for the channel.
        hr_iq get i2 [list j info -ns $NS_HR -channel $hr_ch] carol@example.com/pc
        set ::hr_relay {}
        hr_iq get i3 [list j info -ns $NS_HR -channel $hr_ch] bob@example.com/pc
        list [xsearch $info -get @type] [expr {[xsearch $info info -ns $NS_HR -get @device] == [$::_client omemo device_id]}] [string length $key] \
            [xsearch $a -get @type] [llength [xsearch $doc result -ns urn:xmpp:mam:2]] \
            [string match "*in the channel*" $text] [string match "*1:1 secret*" $text] \
            [lmap m [xsearch $doc missing] { xsearch $m -get @id }] \
            [xsearch [hr_answer i2] error forbidden -get tag] [xsearch [hr_answer i3] error forbidden -get tag]
    } -result {result 1 32 result 1 1 0 s2000000 forbidden forbidden}

test history-relay-holder-refuses-a-member's-unverified-device-and-a-reused-key {a member's device the user did not verify is refused, and the one-time key of an <info/> answer seals one request only} \
    {*}$hr_env -body {
        set ::hr_relay [list $hr_ch]
        set ::hr_members {bob@example.com 555}
        set bob [hr_bob]
        $::_client message messagestore store [list \
            [hr_msg 1000000 $hr_ch?join "in the channel" encryption mls from_jid $hr_ch from_resource bob]]
        set one [list [list $hr_ch?join s1000000 o1000000 bob@example.com]]
        hr_iq get i1 [list j info -ns $NS_HR -channel $hr_ch] bob@example.com/pc
        set key [binary decode base64 [xsearch [hr_answer i1] info -ns $NS_HR -get @key]]
        hr_member_ask r1 $bob $key $one
        hr_member_ask r2 $bob $key $one
        $::_client omemo trust -jid bob@example.com -device 555 -state undecided
        hr_iq get i2 [list j info -ns $NS_HR -channel $hr_ch] bob@example.com/pc
        set key2 [binary decode base64 [xsearch [hr_answer i2] info -ns $NS_HR -get @key]]
        hr_member_ask r3 $bob $key2 $one
        list [xsearch [hr_answer r1] -get @type] [xsearch [hr_answer r2] error forbidden -get tag] \
            [xsearch [hr_answer r3] error forbidden -get tag]
    } -result {result forbidden forbidden}

test history-relay-asks-a-channel-member's-verified-device {with messages of an MLS channel it cannot read, this device asks a member's verified device online for them (info naming the channel, a request sealed to the key the answer gave, naming the channel), and keeps what comes, marked handed over by that device} \
    {*}$hr_env -body {
        set ::hr_online {}
        set ::hr_relay [list $hr_ch]
        set ::hr_members {bob@example.com 555}
        set ::hr_member_online [dict create bob@example.com [list bob@example.com/pc]]
        set bob [hr_bob]
        hr_unreadable $hr_ch?join 4000000 bob
        $::_client historyrelay ask
        hr_until {[hr_written info] ne ""}
        set info [hr_written info]
        lassign [tacky::crypto::generate_keypair] hsecret hpub
        hr_iq result [xsearch $info -get @id] [list j info -ns $NS_HR -device 555 -key [binary encode base64 $hpub]] \
            bob@example.com/pc
        hr_until {[hr_written request] ne ""}
        set req [hr_written request]
        set node [lindex [xsearch $req request -ns $NS_HR] 0]
        set rid [xsearch $node -get @id]
        set sealed [lindex [xsearch $node sealed -ns $NS_S1] 0]
        set ask [::tacky::core::xml::parse [::xmpp::client::pte_seal::open [list $NS_HR $rid] \
            [::xmpp::client::pte_seal::stampOf $sealed] $sealed 555 $hsecret]]
        set pub [binary decode base64 [xsearch $ask -get @key]]
        set row [hr_msg 4000000 $hr_ch?join "filled in" encryption mls from_jid $hr_ch from_resource bob]
        set text [::tacky::core::xml::write [j told -ns $NS_HR -id $rid { j #as-is [hr_result $row] }]]
        set out [::xmpp::client::pte_seal::seal [list $NS_HR $rid] [clock microseconds] $text \
            [list [list [$::_client omemo device_id] $pub]] [dict get $bob h] $NS_S1]
        hr_iq result [xsearch $req -get @id] [list j relay -ns $NS_HR -id $rid [list j #as-is $out]] bob@example.com/pc
        hr_until {[llength $::hr_events]}
        list [xsearch $info -get @to] [xsearch $info info -ns $NS_HR -get @channel] [xsearch $node -get @channel] \
            [lmap m [xsearch $ask msg] { xsearch $m -get @chat }] \
            [dict get [lindex $::hr_events 0] -device] [dict get [lindex $::hr_events 0] -jid] \
            [lindex [hr_bodies $hr_ch?join] end]
    } -result [list bob@example.com/pc $hr_ch $hr_ch [list $hr_ch?join] 555 bob@example.com {filled in}]

# ---- a member's answer under another sender ---------------------------------

# A member's device (another account) answers our question about alice's
# unreadable channel message with a row of that stanza-id that names
# another sender (carol, or alice's nick under another occupant id): the
# row is not kept; under alice's own it is.
foreach {scase sfrom sresult} {
    another-nick {from_resource carol} 0
    another-occupant {from_resource alice occupant_id occ-mallory} 0
    control-the-sender-asked-about {from_resource alice occupant_id occ-alice} 1
} {
test history-relay-a-member's-answer-naming-another-sender-is-not-kept-$scase \
    "($scase) the asker keeps a member holder's row only when its sender is the one the placeholder (and the ask) named" \
    {*}$hr_env -body [string map [list @FROM@ [list $sfrom]] {
        set ::hr_online {}
        set ::hr_relay [list $hr_ch]
        set ::hr_members {bob@example.com 555}
        set ::hr_member_online [dict create bob@example.com [list bob@example.com/pc]]
        set bob [hr_bob]
        $::_client message messagestore absorbUnreadable $hr_ch?join \
            [dict create timestamp 4000000 server_id s4000000 origin_id o4000000 \
                from_jid $hr_ch from_resource alice occupant_id occ-alice] not_for_us
        set placeholder [lmap m [$::_client message messagestore rows $hr_ch?join] { dict get $m from_resource }]
        $::_client historyrelay ask
        hr_until {[hr_written info] ne ""}
        set info [hr_written info]
        lassign [tacky::crypto::generate_keypair] hsecret hpub
        hr_iq result [xsearch $info -get @id] [list j info -ns $NS_HR -device 555 -key [binary encode base64 $hpub]] \
            bob@example.com/pc
        hr_until {[hr_written request] ne ""}
        set req [hr_written request]
        set node [lindex [xsearch $req request -ns $NS_HR] 0]
        set rid [xsearch $node -get @id]
        set sealed [lindex [xsearch $node sealed -ns $NS_S1] 0]
        set ask [::tacky::core::xml::parse [::xmpp::client::pte_seal::open [list $NS_HR $rid] \
            [::xmpp::client::pte_seal::stampOf $sealed] $sealed 555 $hsecret]]
        set asked [lmap m [xsearch $ask msg] { xsearch $m -get @from }]
        set pub [binary decode base64 [xsearch $ask -get @key]]
        set row [hr_msg 4000000 $hr_ch?join "words put in carol's mouth" encryption mls \
            from_jid $hr_ch {*}@FROM@]
        set text [::tacky::core::xml::write [j told -ns $NS_HR -id $rid { j #as-is [hr_result $row] }]]
        set out [::xmpp::client::pte_seal::seal [list $NS_HR $rid] [clock microseconds] $text \
            [list [list [$::_client omemo device_id] $pub]] [dict get $bob h] $NS_S1]
        hr_iq result [xsearch $req -get @id] [list j relay -ns $NS_HR -id $rid [list j #as-is $out]] bob@example.com/pc
        after 300 {set ::hr_t 1}; vwait ::hr_t
        set rows [lmap m [$::_client message messagestore rows $hr_ch?join] {
            list [dict get $m from_resource] [dict get $m body] }]
        list [lindex $asked 0] [expr {[lsearch -glob $rows "*put in*mouth*"] >= 0}]
    }] -result [list $hr_ch $sresult]
}
