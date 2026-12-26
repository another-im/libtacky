# Tests for the archive of one's own devices (devicehistory.tcl,
# https://ns.another.im/history/0): who is answered and who is not, what a
# page holds for each of the three questions (by ids, a range of a chat,
# the chats), that a verified device needs no yes (since 1.4.0), what the asking device asks for and what
# it keeps of a page, and the pull of a whole history. The other device is
# played with an omemo_test_peer and a seal keypair (drafts_harness.tcl);
# which devices are online is the module's OnlineDevices, set here
# (::h_online, ::h_show).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::draftsharness

set acc user@example.com
set NS_H https://ns.another.im/history/0
set NS_S1 https://ns.another.im/sealed/1
set NS_MAM urn:xmpp:mam:2
set h_peer $acc/laptop

tacky::type::method tacky_history OnlineDevices {} {
    lmap jid $::h_online { list $jid [dict getdef $::h_show $jid ""] }
}

# The process's clock (tacky::clock) $ms ahead of real time: what the
# deafness rules are read against (history Now); the fixture thaws it.
set ::h_skew 0
proc h_skew {ms} {
    tacky::clock shift [expr {$ms - $::h_skew}]
    set ::h_skew $ms
}

set h_env [tacky_env -mock conn -account $acc -extra-setup {
    set ::h_online [list $::h_peer]
    set ::h_show {}
    set ::h_events {}
    foreach ev {Received Progress Pulled DeviceOutdated} {
        tacky listen history <$ev> [list apply {{name ev} {
            lappend ::h_events [list $name {*}[dict remove $ev -acc]]
        }} $ev]
    }
    set ::h_catchups {}
    tacky listen message <CatchupDone> [list apply {{ev} {
        lappend ::h_catchups [dict remove $ev -acc]
    }}]
} -extra-cleanup {
    ::drafts_h::cleanup
    unset -nocomplain ::h_catchups ::h_events ::h_online ::h_keys ::h_show
    h_skew 0
    set ::h_peer $::acc/laptop
}]

proc h_until {script} {
    set end [expr {[clock milliseconds] + 3000}]
    while {![uplevel 1 [list expr $script]]} {
        if {[clock milliseconds] > $end} { error "never: $script" }
        update
        after 2
    }
}

proc h_var {name} { $::_client history info vars $name }

# The events named $name so far, without the name.
proc h_evs {name} {
    lmap e $::h_events { if {[lindex $e 0] ne $name} continue; lrange $e 1 end }
}

# The iqs this client wrote whose child is <$tag/> of the namespace.
proc h_all {tag} {
    lmap w [$::_client conn get_written] {
        if {[dict get $w tag] ne "iq" || [xsearch $w $tag -ns $::NS_H] eq ""} continue
        set w
    }
}
proc h_written {tag} { lindex [h_all $tag] end }

proc h_iq {type id script {from ""}} {
    if {$from eq ""} { set from $::h_peer }
    $::_client conn feed [uplevel 1 [list j iq -type $type -from $from -to $::acc/phone -id $id $script]]
    update
}

proc h_answer {id} {
    set out ""
    foreach w [$::_client conn get_written] {
        if {[dict get $w tag] eq "iq" && [xsearch $w -get @id] eq $id
                && [xsearch $w -get @type] in {result error}} { set out $w }
    }
    return $out
}

proc h_rid {} { binary encode hex [tacky::crypto::random 16] }

proc h_msg {ts chat body args} {
    dict merge [dict create timestamp $ts chat_jid $chat from_jid $chat from_resource phone \
        body $body server_id s$ts own_id "" origin_id o$ts raw_xml "" encryption omemo] $args
}

proc h_rows {chat} {
    lmap m [$::_client message messagestore rows $chat] {
        if {[dict get $m body] eq ""} continue
        list [dict get $m body] [dict getdef $m transferred_from 0]
    }
}

# The device $o: published, this client up, $o verified here.
proc h_pair {dev} {
    set o [::drafts_h::other $::acc $dev]
    ::drafts_h::publishKey $::acc $o
    ::drafts_h::up $::_client $::acc phone
    ::drafts_h::verify $::_client $::acc $o
    return $o
}

# No pull is wanted of device $dev: the tests of the asking by ids.
proc h_pulled {dev} {
    $::_client history Pulls
    set [h_var Pull] [dict create $dev [dict create end 0 state done kept 0]]
}

# $text sealed by the other device $o to this client under $rid, at $ts
# (now by default): to this client's seal key, or to $pub when given.
proc h_seal {o rid text {ts ""} {pub ""}} {
    if {$ts eq ""} { set ts [clock microseconds] }
    set me [::drafts_h::self $::_client]
    if {$pub eq ""} { set pub [dict get $me pub] }
    ::xmpp::client::pte_seal::seal [list $::NS_H $rid] $ts $text \
        [list [list [dict get $me dev] $pub]] [dict get $o h] $::NS_S1
}

# What this client sealed to the other device $o under $rid, as text: to
# its seal key, or for a query $o made (h_query) to that query's one-time key.
proc h_open {o rid sealed} {
    set priv [expr {[info exists ::h_keys($rid)] ? $::h_keys($rid) : [dict get $o priv]}]
    ::xmpp::client::pte_seal::open [list $::NS_H $rid] \
        [::xmpp::client::pte_seal::stampOf $sealed] $sealed [dict get $o dev] $priv
}

# The three questions, as an <ask/>'s body.
proc h_ids {msgs} {
    set out ""
    foreach m $msgs {
        lassign $m chat mid origin sender
        append out [::tacky::core::xml::write [j msg -ns $::NS_H -chat $chat -id $mid -origin $origin -from $sender]]
    }
    return $out
}
proc h_range {with args} {
    array set o {-start "" -end "" -max "" -before - -after -}
    array set o $args
    ::tacky::core::xml::write [j query -ns $::NS_MAM {
        j x -ns jabber:x:data -type submit {
            j field -var FORM_TYPE -type hidden { j value -body $::NS_MAM }
            if {$with ne ""} { j field -var with { j value -body $with } }
            foreach k {start end} {
                if {$o(-$k) ne ""} { j field -var $k { j value -body [::tacky_backup::Stamp $o(-$k)] } }
            }
        }
        j set -ns http://jabber.org/protocol/rsm {
            if {$o(-max) ne ""} { j max -body $o(-max) }
            if {$o(-before) ne "-"} { j before -body $o(-before) }
            if {$o(-after) ne "-"} { j after -body $o(-after) }
        }
    }]
}
proc h_chats {{end ""} {after ""} {max ""}} {
    set attrs {}
    if {$end ne ""} { lappend attrs -end [::tacky_backup::Stamp $end] }
    if {$after ne ""} { lappend attrs -after $after }
    if {$max ne ""} { lappend attrs -max $max }
    ::tacky::core::xml::write [j chats -ns $::NS_H {*}$attrs]
}

# The other device $o asks $body (one of the above) in the iq $id: the
# query's id. -key: the <ask/>'s key attribute as written, a fresh
# one-time key's public half by default (its secret kept in ::h_keys).
proc h_query {id o body args} {
    array set opt {-ts "" -rid "" -from "" -key ""}
    array set opt $args
    set rid [expr {$opt(-rid) ne "" ? $opt(-rid) : [h_rid]}]
    set key $opt(-key)
    if {$key eq ""} {
        lassign [tacky::crypto::generate_keypair] secret pub
        set ::h_keys($rid) $secret
        set key [binary encode base64 $pub]
    }
    set attr [expr {$key eq "-" ? "" : " key='$key'"}]
    set text "<ask xmlns='$::NS_H' id='$rid'$attr>$body</ask>"
    h_iq set $id [list j query -ns $::NS_H -id $rid [list j #as-is [h_seal $o $rid $text $opt(-ts)]]] $opt(-from)
    return $rid
}

# The <answer/> of this client's page in the iq $id for $o's query $rid,
# and the bytes of the <told/> it came in (::h_told).
proc h_page {o rid id} {
    set node [lindex [xsearch [h_answer $id] page -ns $::NS_H] 0]
    set text [h_open $o $rid [lindex [xsearch $node sealed -ns $::NS_S1] 0]]
    set ::h_told $text
    set told [::tacky::core::xml::parse $text]
    ::tacky::core::xml::parse [encoding convertfrom utf-8 \
        [zlib gunzip [binary decode base64 [xsearch $told gz -get body]]]]
}

# One <result/> as the holder writes a row.
proc h_result {row} {
    set row [dict merge [::tacky_backup::EmptyRow] $row]
    ::tacky::core::xml::write [::tacky_backup::Node result urn:xmpp:mam:2 {id x} "" [list \
        [::tacky_backup::Node forwarded urn:xmpp:forward:0 {} "" [list \
            [::tacky_backup::Node delay urn:xmpp:delay \
                [dict create stamp [::tacky_backup::Stamp [dict get $row timestamp]]]] \
            [::tacky_backup::MessageElement $row $::acc]]] \
        [::tacky_backup::RowExtension $row]]]
}
proc h_missing {chat id origin} {
    ::tacky::core::xml::write [j missing -ns $::NS_H -chat $chat -id $id -origin $origin]
}
proc h_fin {complete {first ""} {last ""}} {
    ::tacky::core::xml::write [j fin -ns $::NS_MAM {*}[expr {$complete ? {-complete true} : {}}] {
        j set -ns http://jabber.org/protocol/rsm {
            if {$first ne ""} { j first -body $first; j last -body $last }
        }
    }]
}
proc h_chat {jid count first last} {
    ::tacky::core::xml::write [j chat -ns $::NS_H -jid $jid -count $count \
        -first [::tacky_backup::Stamp $first] -last [::tacky_backup::Stamp $last]]
}

# The <ask/> of the query this client has out to the other device $o.
proc h_out {o} {
    set req [h_written query]
    if {$req eq ""} { return "" }
    set node [lindex [xsearch $req query -ns $::NS_H] 0]
    ::tacky::core::xml::parse [h_open $o [xsearch $node -get @id] [lindex [xsearch $node sealed -ns $::NS_S1] 0]]
}

# The other device $o answers this client's last query with $body (the
# <answer/>'s children), signed by $signer ($o by default), sealed to the
# query's one-time key (to this client's seal key with $toSeal).
proc h_tell {o body {signer ""} {toSeal 0}} {
    set req [h_written query]
    set node [lindex [xsearch $req query -ns $::NS_H] 0]
    set rid [xsearch $node -get @id]
    set ask [::tacky::core::xml::parse [h_open $o $rid [lindex [xsearch $node sealed -ns $::NS_S1] 0]]]
    set pub [expr {$toSeal ? "" : [binary decode base64 [xsearch $ask -get @key]]}]
    set gz [binary encode base64 [zlib gzip [encoding convertto utf-8 "<answer xmlns='$::NS_H'>$body</answer>"]]]
    set text "<told xmlns='$::NS_H' id='$rid'><gz>$gz</gz></told>"
    set by [expr {$signer eq "" ? $o : $signer}]
    set n [llength [h_all query]]
    h_iq result [xsearch $req -get @id] [list j page -ns $::NS_H -id $rid [list j #as-is [h_seal $by $rid $text "" $pub]]]
    return $n
}

# An error in the place of the answer to this client's last query.
proc h_refuse {condition {type cancel} {app ""}} {
    h_iq error [xsearch [h_written query] -get @id] [list j error -type $type \
        "j $condition -ns urn:ietf:params:xml:ns:xmpp-stanzas; $app"]
}

# The other device says which device it is, when it was asked.
proc h_info {dev} {
    h_until {[h_written info] ne ""}
    h_iq result [xsearch [h_written info] -get @id] [list j info -ns $::NS_H -device $dev]
}

# This client is told to ask; the other device $o says which it is: the
# <ask/> this client then sealed to it.
proc h_asked {o} {
    $::_client history ask
    h_info [dict get $o dev]
    h_out $o
}

proc h_unreadable {chat ts {resource ""}} {
    $::_client message messagestore absorbUnreadable $chat \
        [dict create timestamp $ts server_id s$ts origin_id o$ts from_jid $chat from_resource $resource] not_for_us
}

# Nothing is scheduled or out: the next step is the test's.
proc h_quiet {} {
    tacky::clock after cancel [set [h_var Timer]]
    set [h_var Timer] ""
    set [h_var Out] ""
}

# -- the device that is asked ------------------------------------------------

test history-holder-answers-by-ids {a device of ours the user verified is handed the OMEMO messages it names, in a page sealed to its query's key and signed by this device, each result a XEP-0313 result whose id is the archive's stanza-id; what is not here, or is not OMEMO's, is named missing} \
    {*}$h_env -body {
        set other [h_pair 777]
        $::_client message messagestore store [list \
            [h_msg 1000000 bob@example.com "secret one"] [h_msg 2000000 bob@example.com "secret two"] \
            [h_msg 3000000 bob@example.com "of a room on matrix" encryption matrix]]
        set rid [h_query r1 $other [h_ids {
            {bob@example.com s1000000 o1000000 bob@example.com}
            {bob@example.com "" o2000000 bob@example.com}
            {bob@example.com s3000000 o3000000 bob@example.com}
            {bob@example.com s9000000 o9000000 bob@example.com}
        }]]
        set a [h_answer r1]
        set node [lindex [xsearch $a page -ns $NS_H] 0]
        set sealed [lindex [xsearch $node sealed -ns $NS_S1] 0]
        set doc [h_page $other $rid r1]
        lassign [::xmpp::client::pte_seal::signature $acc [list $NS_H $rid] \
            [::xmpp::client::pte_seal::stampOf $sealed] $sealed] signer
        set text [::tacky::core::xml::write $doc]
        list [xsearch $a -get @type] [expr {[xsearch $node -get @id] eq $rid}] \
            [expr {$signer == [$::_client omemo device_id]}] [dict get $doc tag] \
            [lmap r [xsearch $doc result -ns $NS_MAM] { xsearch $r -get @id }] \
            [string match "*secret one*secret two*" $text] [string match "*matrix*" $text] \
            [lmap m [xsearch $doc missing] { xsearch $m -get @id }] \
            [catch {::xmpp::client::pte_seal::open [list $NS_H $rid] [::xmpp::client::pte_seal::stampOf $sealed] \
                $sealed [dict get $other dev] [dict get $other priv]}]
    } -result {result 1 1 answer {s1000000 s2000000} 1 0 {s3000000 s9000000} 1}

test history-holder-pages-a-chat-as-an-archive {a range is XEP-0313's query: an empty <before/> is the newest page, oldest first, with the cursors of its ends in <fin/>; the page before it ends the walk and says complete; start, end and a forward walk bound it; another chat's messages never come} \
    {*}$h_env -body {
        set other [h_pair 777]
        set rows {}
        for {set i 1} {$i <= 5} {incr i} { lappend rows [h_msg [expr {$i * 1000000}] bob@example.com "bob $i"] }
        $::_client message messagestore store $rows
        $::_client message messagestore store [list [h_msg 2500000 carol@example.com "carol's"]]
        set page {{other id body} {
            set rid [h_query $id $other $body]
            set doc [h_page $other $rid $id]
            set fin [lindex [xsearch $doc fin -ns $::NS_MAM] 0]
            list [lmap r [xsearch $doc result -ns $::NS_MAM] { xsearch $r forwarded message body -get body }] \
                [xsearch $fin -get @complete] [xsearch $fin set first -get body] [xsearch $fin set last -get body]
        }}
        list [apply $page $other p1 [h_range bob@example.com -max 2 -before ""]] \
            [apply $page $other p2 [h_range bob@example.com -max 3 -before 4000000]] \
            [apply $page $other p3 [h_range bob@example.com -max 2 -after 3000000 -end 4500000]] \
            [apply $page $other p4 [h_range bob@example.com -start 2000000 -end 3000000]] \
            [apply $page $other p5 [h_range nobody@example.com -before ""]]
    } -result {{{{bob 4} {bob 5}} {} 4000000 5000000} {{{bob 1} {bob 2} {bob 3}} true 1000000 3000000} {{{bob 4}} true 4000000 4000000} {{{bob 2} {bob 3}} true 2000000 3000000} {{} true {} {}}}

test history-holder-lists-its-chats {the chats it has OMEMO messages of, with how many and from when to when, no later than the end asked, in pages; a chat of cleartext alone is not one} \
    {*}$h_env -body {
        set other [h_pair 777]
        set ms [list $::_client message messagestore]
        {*}$ms store [list [h_msg 1000000 bob@example.com "b1"] [h_msg 4000000 bob@example.com "b2"] \
            [h_msg 9000000 bob@example.com "after the end"]]
        {*}$ms store [list [h_msg 2000000 carol@example.com "c1"]]
        {*}$ms store [list [h_msg 3000000 dave@example.com "in clear" encryption ""]]
        set list {{other id body} {
            set doc [h_page $other [h_query $id $other $body] $id]
            list [lmap c [xsearch $doc chat] { xsearch $c -get {@jid @count} }] \
                [xsearch $doc fin -ns $::NS_MAM -get @complete]
        }}
        set doc [h_page $other [h_query c0 $other [h_chats 5000000]] c0]
        set bob [lindex [xsearch $doc chat] 0]
        list [apply $list $other c1 [h_chats 5000000]] [apply $list $other c2 [h_chats 5000000 "" 1]] \
            [apply $list $other c3 [h_chats 5000000 bob@example.com 1]] \
            [::tacky_backup::ParseStamp [xsearch $bob -get @first]] [::tacky_backup::ParseStamp [xsearch $bob -get @last]]
    } -result {{{{bob@example.com 2} {carol@example.com 1}} true} {{{bob@example.com 2}} {}} {{{carol@example.com 1}} true} 1000000 4000000}

test history-holder-lists-every-chat-when-asked-all {asked with all='true' the list names every chat it has a message of, a chat of cleartext alone with count 0 and its newest message's stamp, a secret chat never; an asker that does not say so is told the chats of OMEMO messages alone} \
    {*}$h_env -body {
        set other [h_pair 777]
        set ms [list $::_client message messagestore]
        {*}$ms store [list [h_msg 1000000 bob@example.com "b1"] [h_msg 4000000 bob@example.com "in clear later" encryption ""]]
        {*}$ms store [list [h_msg 3000000 dave@example.com "in clear" encryption ""]]
        set all [::tacky::core::xml::write [j chats -ns $::NS_H -all true]]
        set doc [h_page $other [h_query a1 $other $all] a1]
        set plain [h_page $other [h_query a2 $other [h_chats]] a2]
        list [lmap c [xsearch $doc chat] { list {*}[xsearch $c -get {@jid @count}] [::tacky_backup::ParseStamp [xsearch $c -get @last]] }] \
            [lmap c [xsearch $plain chat] { xsearch $c -get {@jid @count} }]
    } -result {{{bob@example.com 1 4000000} {dave@example.com 0 3000000}} {{bob@example.com 1}}}

test history-asker-asks-for-every-chat-and-tells-the-message-module {a pull's list is asked with all='true'; every chat told, one of count 0 too, is handed to the message module (KnownChats), which asks the server's archive for the one inside the window it has no row of; only those with something to hand over are walked} \
    {*}$h_env -body {
        set other [h_pair 777]
        set ::tacky_message::ChatPeekChatsMax 500
        set recent [expr {[clock microseconds] - 86400000000}]
        $::_client history ask
        h_info 777
        set ask [h_out $other]
        set all [xsearch [lindex [xsearch $ask chats] 0] -get @all]
        set n [h_tell $other [string cat [h_chat bob@example.com 3 1000000 5000000] \
            [h_chat stranger@example.org 0 2000000 $recent] [h_chat old@example.org 0 2000000 6000000] [h_fin 1]]]
        h_until {[llength [h_all query]] > $n}
        set q [lindex [xsearch [h_out $other] query -ns $NS_MAM] 0]
        # The archive queries the message module wrote for them: `with`.
        set peeked {}
        foreach st [$::_client conn get_written] {
            set mq [lindex [xsearch $st query -ns urn:xmpp:mam:2] 0]
            if {$mq eq "" || [xsearch $st -get @to] ne ""} continue
            foreach f [xsearch $mq x field] {
                if {[xsearch $f -get @var] eq "with"} { lappend peeked [xsearch $f value -get body] }
            }
        }
        list $all $peeked [lindex [lmap f [xsearch $q x field] { xsearch $f value -get body }] 1]
    } -result {true stranger@example.org bob@example.com}

# The chats peeked in the server's archive so far: the `with` of every
# archive query this client wrote to its own account.
proc h_peeked {} {
    set peeked {}
    foreach st [$::_client conn get_written] {
        set mq [lindex [xsearch $st query -ns urn:xmpp:mam:2] 0]
        if {$mq eq "" || [xsearch $st -get @to] ne ""} continue
        foreach f [xsearch $mq x field] {
            if {[xsearch $f -get @var] eq "with"} { lappend peeked [xsearch $f value -get body] }
        }
    }
    return $peeked
}

# A page of $n chats of count 0 named $prefix000@gateway.example and on,
# none of them inside the first sync's window.
proc h_nothing_chats {n {prefix c}} {
    set out ""
    for {set i 0} {$i < $n} {incr i} {
        append out [h_chat [format %s%03d@gateway.example $prefix $i] 0 1000000 2000000]
    }
    return $out
}

test history-asker-goes-on-after-a-page-of-chats-with-nothing-to-hand-over {a page of the list that names nothing but chats of count 0 (500 gateway contacts sorting before the rest) is not the end of it: the next page is asked after its last chat, the chats it names are handed to the message module, and the chat with something to hand over is walked (issue #89)} \
    {*}$h_env -body {
        set other [h_pair 777]
        set ::tacky_message::ChatPeekChatsMax 500
        set recent [expr {[clock microseconds] - 86400000000}]
        $::_client history ask
        h_info 777
        h_out $other
        set n [h_tell $other [string cat [h_nothing_chats 500] [h_fin 0]]]
        h_until {[llength [h_all query]] > $n}
        set ask [h_out $other]
        set out [list [xsearch [lindex [xsearch $ask chats] 0] -get @after]]
        set n [h_tell $other [string cat [h_chat newcomer@example.org 0 2000000 $recent] \
            [h_chat zed@example.com 3 1000000 5000000] [h_fin 1]]]
        h_until {[llength [h_all query]] > $n}
        set q [lindex [xsearch [h_out $other] query -ns $NS_MAM] 0]
        lappend out [lindex [lmap f [xsearch $q x field] { xsearch $f value -get body }] 1] [h_peeked] [h_evs Pulled]
    } -result {c499@gateway.example zed@example.com newcomer@example.org {}}

test history-asker-goes-on-after-the-last-chat-of-a-page-of-any-count {on a page where a chat to walk comes first and chats of count 0 follow, the next page is asked after the last chat named, not after the last one with something to hand over; both pages' chats to walk are walked} \
    {*}$h_env -body {
        set other [h_pair 777]
        $::_client history ask
        h_info 777
        h_out $other
        set n [h_tell $other [string cat [h_chat a000@gateway.example 2 1000000 3000000] \
            [h_nothing_chats 499 d] [h_fin 0]]]
        h_until {[llength [h_all query]] > $n}
        set out [list [xsearch [lindex [xsearch [h_out $other] chats] 0] -get @after]]
        set n [h_tell $other [string cat [h_nothing_chats 1 e] [h_chat zed@example.com 3 1000000 5000000] [h_fin 1]]]
        h_until {[llength [h_all query]] > $n}
        set q [lindex [xsearch [h_out $other] query -ns $NS_MAM] 0]
        lappend out [lindex [lmap f [xsearch $q x field] { xsearch $f value -get body }] 1] \
            [dict get [dict get [$::_client history Pulls] 777] total]
    } -result {d498@gateway.example zed@example.com 2}

test history-asker-ends-a-list-that-names-too-many-chats {a holder whose list goes on naming chats of count 0 page after page is not asked for more once PULL_LISTED_MAX chats were named: the pull walks what it found and ends} \
    {*}$h_env -body {
        set was $::tacky_history::PULL_LISTED_MAX
        set ::tacky_history::PULL_LISTED_MAX 4
        try {
            set other [h_pair 777]
            $::_client history ask
            h_info 777
            h_out $other
            set n [h_tell $other [string cat [h_chat a@example.com 1 1000000 2000000] [h_nothing_chats 2 b] [h_fin 0]]]
            h_until {[llength [h_all query]] > $n}
            set out [list [xsearch [lindex [xsearch [h_out $other] chats] 0] -get @after]]
            set n [h_tell $other [string cat [h_nothing_chats 2 c] [h_fin 0]]]
            h_until {[llength [h_all query]] > $n}
            set q [lindex [xsearch [h_out $other] query -ns $NS_MAM] 0]
            lappend out [llength [xsearch [h_out $other] chats]] \
                [lindex [lmap f [xsearch $q x field] { xsearch $f value -get body }] 1]
        } finally {
            set ::tacky_history::PULL_LISTED_MAX $was
        }
    } -result {b001@gateway.example 0 a@example.com}

test history-asker-begins-again-a-pull-a-release-candidate-may-have-cut {once per store, a pull that ended (done) and began on or after 2026-12-13 (versions 1.4.0-rc3 to rc6, whose list could end at a page of chats of count 0) is begun again; one that began before then, and one still going, are kept; a pull that ends later is not begun again (issue #89)} \
    {*}$h_env -body {
        h_pair 777
        set store [$::_client store]
        set put {apply {{key value} {
            [$::_client store] commit [list [::tacky::core::storage::op_module_put_text \
                [$::_client account_id] history $key $value]]
        }}}
        set since $::tacky_history::PULL_RELIST_SINCE
        {*}$put relisted ""
        {*}$put pull [dict create \
            777 [dict create end [expr {$since + 1}] state done queue {} total 0 done 0 kept 0] \
            778 [dict create end [expr {$since - 1}] state done queue {} total 0 done 0 kept 0] \
            779 [dict create end [expr {$since + 1}] state list after c@example.com queue {} found {} total 0 done 0 kept 0]]
        set [h_var PullRead] 0
        set [h_var Pull] ""
        set out [list [lsort [dict keys [$::_client history Pulls]]] \
            [lsort [dict keys [$store module_get_text [$::_client account_id] history pull]]]]
        {*}$put pull [dict create 777 [dict create end [expr {$since + 1}] state done queue {} total 0 done 0 kept 0]]
        set [h_var PullRead] 0
        set [h_var Pull] ""
        lappend out [dict keys [$::_client history Pulls]]
    } -result {{778 779} {778 779} 777}

test history-asker-begins-again-a-pull-that-was-walking-a-cut-list {once per store, a pull that began on or after 2026-12-13 and was walking the queue of its list (chats) at the first start of 1.4.0 is begun again too, since that list may have been cut at a page of chats of count 0; one in chats that began before then is kept (issue #89)} \
    {*}$h_env -body {
        h_pair 777
        set put {apply {{key value} {
            [$::_client store] commit [list [::tacky::core::storage::op_module_put_text \
                [$::_client account_id] history $key $value]]
        }}}
        set since $::tacky_history::PULL_RELIST_SINCE
        {*}$put relisted ""
        {*}$put pull [dict create \
            777 [dict create end [expr {$since + 1}] state chats queue {{a@example.com ""}} total 1 done 0 kept 0] \
            778 [dict create end [expr {$since - 1}] state chats queue {{b@example.com ""}} total 1 done 0 kept 0]]
        set [h_var PullRead] 0
        set [h_var Pull] ""
        lsort [dict keys [$::_client history Pulls]]
    } -result 778

test history-holder-answers-a-verified-device-with-no-question {a verified device's first query is answered at once: no <pending/>, no question to the host, no <ready/> sent, and `devices` names no yes or no} \
    {*}$h_env -body {
        set other [h_pair 777]
        $::_client message messagestore store [list [h_msg 1000000 bob@example.com "secret one"]]
        set one [h_ids {{bob@example.com s1000000 o1000000 bob@example.com}}]
        h_query w1 $other $one
        update
        set d [lindex [$::_client history devices] 0]
        list [xsearch [h_answer w1] -get @type] [xsearch [h_answer w1] error pending -ns $NS_H -get tag] \
            $::h_events [llength [h_all ready]] [lsort [dict keys $d]] \
            [dict get [$::_client history status] mode] \
            [catch {$::_client history allow -device 777}] [catch {$::_client history deny -device 777}]
    } -result {result {} {} 0 {device fingerprint jid kept label pull} auto 1 1}

test history-holder-forgets-an-old-no {a refusal or a yes an older version kept (module store `allowed`) no longer counts: the device is answered, and the key is deleted when a session starts} \
    {*}$h_env -body {
        set other [h_pair 777]
        set fp [$::_client omemo Fingerprint $acc 777]
        set put {{v} {
            [$::_client store] commit [list [::tacky::core::storage::op_module_put_text \
                [$::_client account_id] history allowed $v]]
        }}
        apply $put [dict create 777 [dict create state deny fp $fp]]
        set read {{} {
            if {[catch {[$::_client store] module_get_text [$::_client account_id] history allowed} v]} { return "" }
            return $v
        }}
        h_query d1 $other [h_ids {{bob@example.com s1 o1 bob@example.com}}]
        set before [expr {[apply $read] ne ""}]
        h_quiet
        # As at the first session of the new version.
        set [h_var AllowedGone] 0
        $::_client bus publish <Ready>
        h_quiet
        list [xsearch [h_answer d1] -get @type] $before [apply $read]
    } -result {result 1 {}}

# For our own devices "trusted" is "verified" (the owner's rulings, since
# 1.4.0; pte_seal OwnDeviceVerified), and only a comparison trusts one; an
# own device trusted blind before 1.4.0 keeps counting.
test history-holder-answers-an-own-device-trusted-blind-before-1.4.0 {a device of ours trusted without comparing its key before 1.4.0 (the row trusted blind, as an older version left it) is answered and listed, though trust_list does not call it verified; one the blind-trust setting alone covers (undecided) is refused and not listed} \
    {*}$h_env -body {
        set other [::drafts_h::other $acc 777]
        set third [::drafts_h::other $acc 888]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::publishKey $acc $third
        ::drafts_h::up $::_client $acc phone
        $::_client omemo SetTrust -jid $acc -device 777 -state trusted -blind 1
        $::_client message messagestore store [list [h_msg 1000000 bob@example.com "secret one"]]
        set one [h_ids {{bob@example.com s1000000 o1000000 bob@example.com}}]
        h_query b1 $other $one
        h_query b2 $third $one -from $acc/tablet
        set rows {}
        foreach r [$::_client omemo trust_list -jid $acc] {
            if {[dict get $r device] in {777 888}} { lappend rows [dict get $r device] [dict get $r trust] [dict get $r verified] }
        }
        list [xsearch [h_answer b1] -get @type] [xsearch [h_answer b2] error forbidden -get tag] \
            [$::_client omemo blind_trust] [lsort -stride 3 -integer $rows] \
            [lmap d [$::_client history devices] { dict get $d device }] \
            [dict get [$::_client history status] verified]
    } -result {result forbidden 1 {777 trusted 0 888 undecided 0} 777 1}

test history-holder-refuses-an-own-device-whose-new-key-is-pinned-until-it-is-verified {a device of ours whose changed key is pinned for the verify window (undecided) is refused under that key, and answered once the window verified it} \
    {*}$h_env -body {
        set other [h_pair 777]
        set renewed [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $renewed
        $::_client omemo FetchBundle $acc 777 legacy [list apply {args {}}]
        ::drafts_h::settle $acc
        update
        $::_client message messagestore store [list [h_msg 1000000 bob@example.com "secret one"]]
        set one [h_ids {{bob@example.com s1000000 o1000000 bob@example.com}}]
        h_query n1 $renewed $one
        $::_client omemo AcceptOwnKey 777
        ::drafts_h::settle $acc
        update
        h_query n2 $renewed $one
        set pinned [$::_client omemo trustOf $acc 777]
        $::_client omemo SetTrust -jid $acc -device 777 -state trusted
        h_query n3 $renewed $one
        list [xsearch [h_answer n1] error forbidden -get tag] [xsearch [h_answer n2] error forbidden -get tag] \
            $pinned [xsearch [h_answer n3] -get @type] [$::_client omemo trustOf $acc 777]
    } -result {forbidden forbidden undecided result trusted}

test history-asker-asks-an-own-device-trusted-blind-before-1.4.0 {the asking side counts an own device trusted blind before 1.4.0 as well: such a device is asked, one the setting alone covers is not} \
    {*}$h_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc phone
        h_unreadable bob@example.com 1000000
        $::_client history ask
        update
        set before [list [llength [h_all info]] [llength [$::_client history Candidates]]]
        $::_client omemo SetTrust -jid $acc -device 777 -state trusted -blind 1
        h_pulled 777
        set ask [h_asked $other]
        list $before [lmap m [xsearch $ask msg] { xsearch $m -get @id }]
    } -result {{0 0} s1000000}

test history-holder-tells-nobody-else {a device nobody verified, another account, an old query, one asked twice, one with too many messages, with two questions, with a range of no chat or with no key get the same bare refusal, never <pending/>; the setting turns the answering off, and the old setting's "0" too} \
    {*}$h_env -body {
        set other [h_pair 777]
        set third [::drafts_h::other $acc 888]
        ::drafts_h::publishKey $acc $third
        $::_client message messagestore store [list [h_msg 1000000 bob@example.com "secret one"]]
        set one [h_ids {{bob@example.com s1000000 o1000000 bob@example.com}}]
        set out {}
        set no {{id} {
            set e [lindex [xsearch [h_answer $id] error] 0]
            string cat [xsearch $e forbidden -get tag] [xsearch $e pending -get tag]
        }}
        # Not verified.
        h_query u1 $third $one -from $acc/tablet
        lappend out [apply $no u1]
        # Another account.
        h_query u2 $other $one -from mallory@example.com/x
        lappend out [apply $no u2]
        # Ten minutes old.
        h_query u3 $other $one -ts [expr {[clock microseconds] - 600000000}]
        lappend out [apply $no u3]
        # More than a query holds.
        set many {}
        for {set i 0} {$i < 51} {incr i} { lappend many [list bob@example.com s$i o$i bob@example.com] }
        h_query u4 $other [h_ids $many]
        lappend out [apply $no u4]
        # Two questions; a range of no chat; no key; a key that is not one.
        h_query u5 $other $one[h_chats]
        h_query u6 $other [h_range "" -before ""]
        h_query u7 $other $one -key -
        h_query u8 $other $one -key [binary encode base64 [tacky::crypto::random 31]]
        lappend out [apply $no u5] [apply $no u6] [apply $no u7] [apply $no u8]
        # The same query again.
        set rid [h_query ok $other $one]
        h_query u9 $other $one -rid $rid
        lappend out [xsearch [h_answer ok] -get @type] [apply $no u9]
        # Turned off, by this setting or the one before it.
        $::_client setting set -key history_sync -value 0
        h_query u10 $other $one
        h_iq get i1 [list j info -ns $NS_H]
        lappend out [apply $no u10] [xsearch [h_answer i1] error service-unavailable -get tag]
        $::_client setting set -key history_sync -value ""
        $::_client setting set -key history_relay -value 0
        h_query u11 $other $one
        lappend out [apply $no u11]
    } -result {forbidden forbidden forbidden forbidden forbidden forbidden forbidden forbidden result forbidden forbidden service-unavailable forbidden}

test history-holder-answers-the-same-under-every-setting-but-0 {the setting's "auto" and "1", as no setting, answer a verified device, and one nobody verified still is not} \
    {*}$h_env -body {
        set other [h_pair 777]
        set third [::drafts_h::other $acc 888]
        ::drafts_h::publishKey $acc $third
        $::_client message messagestore store [list [h_msg 1000000 bob@example.com "secret one"]]
        set one [h_ids {{bob@example.com s1000000 o1000000 bob@example.com}}]
        set out {}
        foreach v {auto 1} {
            $::_client setting set -key history_sync -value $v
            h_query a$v $other $one
            h_query b$v $third $one -from $acc/tablet
            lappend out [xsearch [h_answer a$v] -get @type] [xsearch [h_answer b$v] error forbidden -get tag] \
                [dict get [$::_client history status] mode]
        }
        set out
    } -result {result forbidden auto result forbidden auto}

test history-holder-leaves-the-secret-chats-out {a message of a secret chat is not handed over, by ids, in a range or in the list of chats, and one said under OTR in an ordinary chat neither} \
    {*}$h_env -body {
        set other [h_pair 777]
        set ms [list $::_client message messagestore]
        set db [set [{*}$ms info vars db]]
        set a [set [{*}$ms info vars account]]
        set chats [encoding convertto utf-8 [list carol@example.com/desk]]
        $db eval {INSERT INTO module_state(account_id, module, key, value) VALUES ($a, 'otr', 'chats', @chats)}
        {*}$ms store [list [h_msg 3000000 carol@example.com/desk "in the secret chat"]]
        {*}$ms store [list [h_msg 4000000 bob@example.com "said under OTR" encryption otr]]
        set ids [h_page $other [h_query r1 $other [h_ids {
            {carol@example.com/desk s3000000 o3000000 carol@example.com/desk}
            {bob@example.com s4000000 o4000000 bob@example.com}
        }]] r1]
        set range [h_page $other [h_query r2 $other [h_range carol@example.com/desk -before ""]] r2]
        set clear [h_page $other [h_query r3 $other [h_range bob@example.com -before ""]] r3]
        set list [h_page $other [h_query r4 $other [h_chats]] r4]
        list [llength [xsearch $ids result -ns $NS_MAM]] [llength [xsearch $ids missing]] \
            [llength [xsearch $range result -ns $NS_MAM]] [llength [xsearch $clear result -ns $NS_MAM]] \
            [llength [xsearch $list chat]]
    } -result {0 2 0 0 0}

test history-holder-answers-only-so-much {a device that asks more often than the window allows, or was handed its hour's messages, is told so, and another device is still answered} \
    {*}$h_env -body {
        set other [h_pair 777]
        set third [h_pair 888]
        $::_client message messagestore store [list [h_msg 1000000 bob@example.com "one"] [h_msg 2000000 bob@example.com "two"]]
        set one [h_ids {{bob@example.com s1000000 o1000000 bob@example.com}}]
        set out {}
        set was $::tacky_history::REQUESTS_MAX
        set ::tacky_history::REQUESTS_MAX 2
        try {
            h_query a1 $other $one
            h_query a2 $other $one
            h_query a3 $other $one
            h_query b1 $third $one -from $acc/tablet
        } finally {
            set ::tacky_history::REQUESTS_MAX $was
        }
        lappend out [xsearch [h_answer a2] -get @type] [xsearch [h_answer a3] error resource-constraint -get tag] \
            [xsearch [h_answer b1] -get @type]
        set [h_var Served] {}
        set was $::tacky_history::MESSAGES_MAX
        set ::tacky_history::MESSAGES_MAX 2
        try {
            h_query m1 $other [h_range bob@example.com -before ""]
            h_query m2 $other $one
        } finally {
            set ::tacky_history::MESSAGES_MAX $was
        }
        lappend out [xsearch [h_answer m1] -get @type] [xsearch [h_answer m2] error resource-constraint -get tag]
    } -result {result resource-constraint result result resource-constraint}

test history-holder-bounds-a-page {an answer that would pass the bound after the gzip ends earlier: a range's <fin/> names where the page ended and is not complete, and the walk from there brings the rest; by ids the rest is named in neither list; the sealed texts are padded, a page to the next 8 KiB} \
    {*}$h_env -body {
        set other [h_pair 777]
        # Bodies that do not compress: 40 of 6 KiB each.
        set rows {}
        for {set i 1} {$i <= 40} {incr i} {
            lappend rows [h_msg [expr {$i * 1000000}] bob@example.com "n$i [binary encode base64 [tacky::crypto::random 4500]]"]
        }
        $::_client message messagestore store $rows
        set seen {}
        set cursor ""
        set pages 0
        set sizes {}
        while 1 {
            incr pages
            set doc [h_page $other [h_query p$pages $other [h_range bob@example.com -before $cursor]] p$pages]
            lappend sizes [expr {[string length [encoding convertto utf-8 $::h_told]] % 8192}]
            foreach r [xsearch $doc result -ns $NS_MAM] {
                lappend seen [lindex [xsearch $r forwarded message body -get body] 0]
            }
            set fin [lindex [xsearch $doc fin -ns $NS_MAM] 0]
            if {[xsearch $fin -get @complete] eq "true" || $pages > 20} break
            set cursor [xsearch $fin set first -get body]
        }
        set ask {}
        for {set i 1} {$i <= 40} {incr i} { lappend ask [list bob@example.com s${i}000000 o${i}000000 bob@example.com] }
        set doc [h_page $other [h_query i1 $other [h_ids $ask]] i1]
        set named [expr {[llength [xsearch $doc result -ns $NS_MAM]] + [llength [xsearch $doc missing]]}]
        list [expr {$pages > 1}] [llength [lsort -unique $seen]] [lsort -unique $sizes] \
            [expr {$named >= 1 && $named < 40}] [llength [xsearch $doc missing]]
    } -result {1 40 0 1 0}

test history-holder-hands-on-what-it-was-handed {a row another device of ours handed over here (transferred_from set) is handed on; the record does not say it was second hand} \
    {*}$h_env -body {
        set other [h_pair 777]
        $::_client message messagestore adoptAllTransferred [list [dict merge [::tacky_backup::EmptyRow] \
            [h_msg 1000000 bob@example.com "handed twice"]]] 987654321
        set doc [h_page $other [h_query r1 $other [h_range bob@example.com -before ""]] r1]
        set text [::tacky::core::xml::write $doc]
        list [llength [xsearch $doc result -ns $NS_MAM]] [string match "*handed twice*" $text] [string match "*987654321*" $text]
    } -result {1 1 0}

test history-a-file-handed-over-with-no-kinds-is-in-the-media-list {a row handed over that names its files but not their kinds has them derived, so the chat's media shows it; kinds it names stay} \
    {*}$h_env -body {
        set png {{url https://x/a.png name a.png mime image/png}}
        $::_client message messagestore adoptAllTransferred [list \
            [dict merge [::tacky_backup::EmptyRow] [h_msg 1000000 bob@example.com one attachments $png]] \
            [dict merge [::tacky_backup::EmptyRow] [h_msg 2000000 bob@example.com two attachments $png media file]] \
            [dict merge [::tacky_backup::EmptyRow] [h_msg 3000000 bob@example.com three]]] 777
        list [lmap ts {1000000 2000000 3000000} {
            dict get [$::_client message messagestore rowAt bob@example.com $ts] media
        }] [llength [$::_client message messagestore mediaRows bob@example.com image 10]]
    } -result {{image file {}} 1}

# -- the device that asks ----------------------------------------------------

test history-asker-keeps-what-it-asked-for {a device asks a verified device of ours for the messages it cannot read, by their ids, and keeps the page in place of the run, marked as handed over by that device; a message it did not ask for is not kept, and what is missing is not asked for again; <Received> names the device, and the chat is told message <CatchupDone> with the count kept, which this module does not take for a catch-up to ask after} \
    {*}$h_env -body {
        set other [h_pair 777]
        h_pulled 777
        foreach ts {1000000 2000000 3000000} { h_unreadable bob@example.com $ts }
        set ask [h_asked $other]
        set asked [lsort [lmap m [xsearch $ask msg] { xsearch $m -get @id }]]
        h_tell $other [string cat \
            [h_result [h_msg 1000000 bob@example.com "secret one" sender_fp ccdd]] \
            [h_result [h_msg 2000000 bob@example.com "secret two"]] \
            [h_result [h_msg 7000000 bob@example.com "nobody asked for this"]] \
            [h_missing bob@example.com s3000000 o3000000]]
        h_until {[llength [h_evs Received]]}
        h_until {[set [h_var Idle]] > 0}
        set store [list $::_client message messagestore]
        set rows [lmap m [{*}$store rows bob@example.com] {
            if {[dict get $m body] eq ""} continue
            list [dict get $m body] [dict get $m sender_fp] [dict getdef $m transferred_from 0]
        }]
        set before [llength [h_all query]]
        set again [$::_client history ask]
        update
        list [dict get $ask tag] [string length [xsearch $ask -get @key]] $asked $rows \
            [dict get [{*}$store runOf bob@example.com 1000000] run not_for_us] \
            [lindex [h_evs Received] 0] $again [expr {[llength [h_all query]] - $before}] $::h_catchups \
            [dict get [lindex [dict get $ask children] end] tag] \
            [expr {[string length [encoding convertto utf-8 [::tacky::core::xml::write $ask]]] > 0}]
    } -result [list ask 44 {s1000000 s2000000 s3000000} {{{secret one} {} 777} {{secret two} {} 777}} 1 \
        {-count 2 -chats bob@example.com -device 777 -jid user@example.com} 1 0 {{-jid bob@example.com -count 2}} rpad 1]

test history-asker-asks-only-a-verified-device {while no device of ours is verified here nobody is asked anything, not even which device it is; a page signed by another device than the one asked, or sealed to the seal key instead of the query's, is not kept} \
    {*}$h_env -body {
        set other [::drafts_h::other $acc 777]
        set third [::drafts_h::other $acc 888]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::publishKey $acc $third
        ::drafts_h::up $::_client $acc phone
        h_unreadable bob@example.com 1000000
        $::_client history ask
        update
        set none [llength [h_all info]]
        ::drafts_h::verify $::_client $acc $other
        h_pulled 777
        h_asked $other
        h_tell $other [h_result [h_msg 1000000 bob@example.com "from another signer"]] $third
        update
        set a [h_rows bob@example.com]
        set [h_var Deaf] {}
        set [h_var Asked] {}
        h_asked $other
        h_tell $other [h_result [h_msg 1000000 bob@example.com "to the long-lived key"]] "" 1
        update
        list $none $a [h_rows bob@example.com] [h_evs Received]
    } -result {0 {} {} {}}

test history-asker-takes-an-old-holder's-pending-for-a-refusal {a holder of 1.3 that says its user has not decided is let be ten minutes like any that refuses; its <ready/> is no query and asks nobody, and neither the status nor the devices speak of waiting} \
    {*}$h_env -body {
        set other [h_pair 777]
        h_pulled 777
        h_unreadable bob@example.com 1000000
        h_asked $other
        h_refuse forbidden auth [list j pending -ns $NS_H]
        update
        set out [list [llength [$::_client history Candidates]]]
        h_quiet
        set n [llength [h_all query]]
        h_iq set x2 [list j ready -ns $NS_H]
        h_quiet
        lappend out [xsearch [h_answer x2] error bad-request -get tag] [expr {[llength [h_all query]] - $n}] \
            [llength [$::_client history Candidates]] \
            [dict exists [$::_client history status] waiting] \
            [dict exists [lindex [$::_client history devices] 0] waiting]
        h_skew 599000
        lappend out [llength [$::_client history Candidates]]
        h_skew 601000
        lappend out [llength [$::_client history Candidates]]
    } -result {0 bad-request 0 0 0 0 0 1}

test history-asker-pulls-a-whole-history {a device with nothing to ask by ids pulls a verified device's history once: its chats, then each chat from its newest page back up to the moment the pull began, the chat with the newest messages first; rows of another chat or from after that moment are not kept; <Progress> counts the chats and <Pulled> ends it; nothing is pulled a second time until `pull`} \
    {*}$h_env -body {
        set other [h_pair 777]
        $::_client history ask
        h_info 777
        set ask [h_out $other]
        set chats [lindex [xsearch $ask chats] 0]
        set end [::tacky_backup::ParseStamp [xsearch $chats -get @end]]
        set out [list [expr {abs($end - [clock microseconds]) < 5000000}]]
        set n [h_tell $other [string cat [h_chat alice@example.com 2 1000000 2000000] \
            [h_chat bob@example.com 3 1000000 5000000] [h_fin 1]]]
        h_until {[llength [h_all query]] > $n}
        # The newest chat first, its newest page.
        set ask [h_out $other]
        set q [lindex [xsearch $ask query -ns $NS_MAM] 0]
        set fields {}
        foreach f [xsearch $q x field] { dict set fields [xsearch $f -get @var] [xsearch $f value -get body] }
        lappend out [dict get $fields with] [expr {[::tacky_backup::ParseStamp [dict get $fields end]] == $end}] \
            [xsearch $q set before -get body] [xsearch $q set max -get body]
        set n [h_tell $other [string cat [h_result [h_msg 4000000 bob@example.com "bob 4"]] \
            [h_result [h_msg 5000000 bob@example.com "bob 5"]] \
            [h_result [h_msg 4500000 carol@example.com "not this chat"]] \
            [h_result [h_msg [expr {$end + 1000000}] bob@example.com "after the pull began"]] \
            [h_fin 0 4000000 5000000]]]
        h_until {[llength [h_all query]] > $n}
        lappend out [xsearch [h_out $other] query set before -get body]
        set n [h_tell $other [string cat [h_result [h_msg 1000000 bob@example.com "bob 1"]] [h_fin 1 1000000 1000000]]]
        h_until {[llength [h_all query]] > $n}
        set q [lindex [xsearch [h_out $other] query -ns $NS_MAM] 0]
        lappend out [lindex [lmap f [xsearch $q x field] { xsearch $f value -get body }] 1]
        h_tell $other [string cat [h_result [h_msg 1000000 alice@example.com "alice 1"]] [h_fin 1 1000000 1000000]]
        h_until {[llength [h_evs Pulled]]}
        h_until {[set [h_var Idle]] > 0 || [set [h_var Timer]] eq ""}
        set n [llength [h_all query]]
        $::_client history ask
        update
        lappend out [h_rows bob@example.com] [h_rows alice@example.com] [h_rows carol@example.com] \
            [h_evs Progress] [h_evs Pulled] [expr {[llength [h_all query]] - $n}] \
            [dict get [lindex [$::_client history devices] 0] pull] [dict get [$::_client history status] pulling]
        $::_client history pull
        h_until {[llength [h_all query]] > $n}
        lappend out [llength [xsearch [h_out $other] chats]] [dict get [$::_client history status] pulling]
    } -result {1 bob@example.com 1 {} 250 4000000 alice@example.com {{{bob 1} 777} {{bob 4} 777} {{bob 5} 777}} {{{alice 1} 777}} {} {{-device 777 -done 0 -total 2 -kept 0} {-device 777 -done 1 -total 2 -kept 3} {-device 777 -done 2 -total 2 -kept 4}} {{-device 777 -kept 4}} 0 done 0 1 1}

test history-asker-goes-on-where-a-pull-stopped {where a pull stopped is kept: after the session ends and another begins (the holder back from being away) the walk goes on from the cursor it had, and the chats are not listed again} \
    {*}$h_env -body {
        set other [h_pair 777]
        $::_client history ask
        h_info 777
        set n [h_tell $other [string cat [h_chat bob@example.com 9 1000000 5000000] [h_fin 1]]]
        h_until {[llength [h_all query]] > $n}
        set n [h_tell $other [string cat [h_result [h_msg 5000000 bob@example.com "bob 5"]] [h_fin 0 5000000 5000000]]]
        h_until {[llength [h_all query]] > $n}
        # The holder goes away with the query out; a new session, a new
        # module state as after a restart.
        set ::h_online {}
        h_quiet
        set [h_var PullRead] 0
        set [h_var Pull] ""
        $::_client conn clear
        set was $::tacky_history::START_MS
        set ::tacky_history::START_MS 10
        try {
            $::_client bus publish <Ready>
            after 60
            update
            set away [llength [h_all info]]
            set ::h_online [list $::h_peer]
            $::_client emit presence <Changed> -jid $acc -show available -status "" -idle_since 0
            h_info 777
        } finally {
            set ::tacky_history::START_MS $was
        }
        h_until {[h_written query] ne ""}
        set ask [h_out $other]
        list $away [llength [xsearch $ask chats]] [xsearch $ask query set before -get body] [h_rows bob@example.com]
    } -result {0 0 5000000 {{{bob 5} 777}}}

test history-asker-passes-a-chat-it-holds {a chat this device already holds as many OMEMO messages of as the holder counts is not walked; a holder whose page does not move the walk ends that chat} \
    {*}$h_env -body {
        set other [h_pair 777]
        $::_client message messagestore store [list [h_msg 1000000 alice@example.com "a1" from_jid alice@example.com] \
            [h_msg 2000000 alice@example.com "a2"]]
        $::_client history ask
        h_info 777
        set n [h_tell $other [string cat [h_chat alice@example.com 2 1000000 2000000] \
            [h_chat bob@example.com 3 1000000 5000000] [h_fin 1]]]
        h_until {[llength [h_all query]] > $n}
        set first [lmap f [xsearch [lindex [xsearch [h_out $other] query -ns $NS_MAM] 0] x field] { xsearch $f value -get body }]
        set n [h_tell $other [string cat [h_result [h_msg 5000000 bob@example.com "bob 5"]] [h_fin 0 5000000 5000000]]]
        h_until {[llength [h_all query]] > $n}
        # The same end again: not complete, and no further back.
        h_tell $other [string cat [h_result [h_msg 5000000 bob@example.com "bob 5"]] [h_fin 0 5000000 5000000]]
        h_until {[llength [h_evs Pulled]]}
        list [lindex $first 1] [h_evs Progress] [h_evs Pulled]
    } -result {bob@example.com {{-device 777 -done 0 -total 1 -kept 0} {-device 777 -done 1 -total 1 -kept 1}} {{-device 777 -kept 1}}}

test history-asker-lets-a-device-be {a device that answered nothing usable is not asked for ten minutes, one that said it answered enough for an hour, one whose answer did not come in time for a minute, and what that query asked is asked of it again} \
    {*}$h_env -body {
        set other [h_pair 777]
        h_pulled 777
        h_unreadable bob@example.com 1000000
        set out {}
        h_asked $other
        h_refuse forbidden auth
        foreach skew {599000 601000} {
            h_skew $skew
            lappend out [llength [$::_client history Candidates]]
        }
        h_quiet
        set [h_var Asked] {}
        $::_client conn clear
        h_asked $other
        h_refuse resource-constraint wait
        foreach skew {3000000 4300000} {
            h_skew $skew
            lappend out [llength [$::_client history Candidates]]
        }
        h_quiet
        set [h_var Asked] {}
        $::_client conn clear
        h_asked $other
        h_refuse remote-server-timeout wait
        lappend out [llength [$::_client history Candidates]] [dict size [dict getdef [set [h_var Asked]] $h_peer {}]]
        h_skew 4361000
        lappend out [llength [$::_client history Candidates]]
    } -result {0 1 0 1 0 0 1}

test history-asker-asks-after-a-catch-up-and-when-a-device-comes {a catch-up that stored something starts the asking by itself, once after the last of several; an own device that speaks this coming online, or one the user just verified, is asked; with the setting off nothing is} \
    {*}$h_env -body {
        set fourth [::drafts_h::other $acc 778]
        ::drafts_h::publishKey $acc $fourth
        set other [h_pair 777]
        h_pulled 777
        h_unreadable bob@example.com 1000000
        set was $::tacky_history::START_MS
        set ::tacky_history::START_MS 20
        try {
            $::_client setting set -key history_sync -value 0
            $::_client emit message <CatchupDone> -jid bob@example.com -count 1
            after 80
            update
            set off [llength [h_all info]]
            $::_client setting set -key history_sync -value 1
            foreach chat {a b c} { $::_client emit message <CatchupDone> -jid $chat@example.com -count 1 }
            h_info 777
            h_until {[h_written query] ne ""}
        } finally {
            set ::tacky_history::START_MS $was
        }
        set once [list [llength [h_all info]] [llength [h_all query]]]
        h_tell $other [h_missing bob@example.com s1000000 o1000000]
        update
        # The tablet comes online; it is asked once the user verified it.
        h_quiet
        $::_client conn clear
        set ::h_online [list $acc/laptop $acc/tablet]
        $::_client emit presence <Changed> -jid $acc -show available -status "" -idle_since 0
        after 700
        update
        set unverified [llength [h_all info]]
        ::drafts_h::verify $::_client $acc $fourth
        set [h_var Pull] [dict create 777 {end 0 state done} 778 {end 0 state done}]
        $::_client emit omemo <TrustChanged> -jid $acc -device 778 -state trusted
        h_until {[llength [h_all info]] > 0}
        list $off $once $unverified [xsearch [h_written info] -get @to]
    } -result {0 {1 1} 0 user@example.com/tablet}

test history-asker-skips-what-no-device-read {a secret chat's unreadable messages and one from a sender the room did not name are never asked for} \
    {*}$h_env -body {
        set other [h_pair 777]
        h_pulled 777
        set ms [list $::_client message messagestore]
        set db [set [{*}$ms info vars db]]
        set a [set [{*}$ms info vars account]]
        set chats [encoding convertto utf-8 [list carol@example.com/desk]]
        $db eval {INSERT INTO module_state(account_id, module, key, value) VALUES ($a, 'otr', 'chats', @chats)}
        h_unreadable carol@example.com/desk 1000000
        {*}$ms absorbUnreadable room@conference.example.com?join \
            [dict create timestamp 2000000 server_id s2 origin_id o2 from_jid room@conference.example.com] unknown_sender
        h_unreadable bob@example.com 3000000
        set ask [h_asked $other]
        lmap m [xsearch $ask msg] { xsearch $m -get @chat }
    } -result bob@example.com


# ---- our devices on a version before 1.4.0 (issue #81) ------------------------

set H_OLD https://ns.another.im/omemo-trust/0+notify
set H_NEW https://ns.another.im/sync/0#verified+notify

# Our device at $jid comes online announcing $features (caps and all).
proc h_online {jid features} {
    set query [j query -ns http://jabber.org/protocol/disco#info {
        j identity -category client -type pc -name Any
        foreach f $features { j feature -var $f }
    }]
    set ver [::tacky_caps::HashDiscoQuery $query]
    $::_client conn feed [j presence -from $jid {
        j c -ns http://jabber.org/protocol/caps -hash sha-1 -node urn:any -ver $ver
    }]
    update
    foreach w [$::_client conn get_written] {
        set q [lindex [xsearch $w query -ns http://jabber.org/protocol/disco#info] 0]
        if {$q eq "" || [xsearch $w -get @to] ne $jid || ![string match *$ver [xsearch $q -get @node]]} continue
        if {[info exists ::h_caps([xsearch $w -get @id])]} continue
        set ::h_caps([xsearch $w -get @id]) 1
        $::_client conn feed [j iq -type result -from $jid -id [xsearch $w -get @id] { j #as-is $query }]
    }
    update
}
proc h_offline {jid} { $::_client conn feed [j presence -from $jid -type unavailable]; update }

# The newest <info/> asked of $jid, answered as device $dev ("" refuses it);
# how many were asked of it so far.
proc h_named {jid dev} {
    set asked [lmap w [h_all info] { if {[xsearch $w -get @to] ne $jid} continue; set w }]
    if {![llength $asked]} { return 0 }
    set id [xsearch [lindex $asked end] -get @id]
    if {$dev eq ""} {
        h_iq error $id { j error -type cancel { j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas } } $jid
    } else {
        h_iq result $id [list j info -ns $::NS_H -device $dev] $jid
    }
    llength $asked
}
proc h_outdated {} { lmap e [h_evs DeviceOutdated] { list [dict get $e -device] [dict get $e -jid] } }

test history-tells-of-an-own-device-on-an-old-version {an own device that announces the trust list of 1.3 and not the sync store of 1.4 is told to the host with its device id, once however often it comes back, and again only after it was on a later version} \
    {*}$h_env -body {
        array unset ::h_caps
        h_pair 777
        set ::h_online {}
        h_online $::acc/old [list $::NS_H $::H_OLD]
        set out [list [h_named $::acc/old 777] [h_outdated]]
        h_offline $::acc/old
        h_online $::acc/old [list $::NS_H $::H_OLD]
        h_named $::acc/old 777
        # Another stream, which asks anew.
        $::_client history OnSession
        h_online $::acc/old [list $::NS_H $::H_OLD]
        h_named $::acc/old 777
        lappend out [llength [h_outdated]]
        h_online $::acc/old [list $::NS_H $::H_OLD $::H_NEW]
        h_online $::acc/old [list $::NS_H $::H_OLD]
        h_offline $::acc/old
        h_online $::acc/old [list $::NS_H $::H_OLD]
        h_named $::acc/old 777
        lappend out [llength [h_outdated]]
    } -result [list 1 [list [list 777 $acc/old]] 1 2]

test history-status-lists-the-outdated-devices {`status` lists the devices told as outdated, on another stream and with the device offline too, with its label as the event has it; one seen on a later version is gone from it, and so is one our device lists do not name} \
    {*}$h_env -body {
        array unset ::h_caps
        h_pair 777
        set ::h_online {}
        set out [list [dict get [$::_client history status] outdated]]
        h_online $::acc/old [list $::NS_H $::H_OLD]
        h_named $::acc/old 777
        h_offline $::acc/old
        $::_client history OnSession
        set rows [dict get [$::_client history status] outdated]
        lappend out $rows [expr {[lindex $rows 0] eq [lindex [h_evs DeviceOutdated] 0]
            || [lmap k {device jid label} { dict get [lindex $rows 0] $k }]
                eq [lmap k {-device -jid -label} { dict get [lindex [h_evs DeviceOutdated] 0] $k }]}]
        # A device id in the store that no list of ours has.
        $::_client history StorePut outdated [dict create 4040404 gone 777 old]
        lappend out [lmap d [dict get [$::_client history status] outdated] { dict get $d device }]
        h_online $::acc/old [list $::NS_H $::H_OLD $::H_NEW]
        lappend out [dict get [$::_client history status] outdated]
    } -result [list {} [list [dict create device 777 jid $acc/old label {}]] 1 777 {}]

test history-does-not-call-another-client-old {an own device with neither feature (another client), one of 1.4, one that names a device not ours, this device's own id, and one that cannot be named are not told; one that refuses to name itself is known by the resource it last sent from} \
    {*}$h_env -body {
        array unset ::h_caps
        h_pair 777
        set ::h_online {}
        h_online $::acc/other [list urn:xmpp:omemo:2:devices+notify urn:xmpp:mam:2]
        h_online $::acc/new [list $::NS_H $::H_NEW]
        set out [list [h_named $::acc/other 777] [h_named $::acc/new 777]]
        h_online $::acc/odd [list $::H_OLD]
        h_named $::acc/odd 4040404
        h_offline $::acc/odd
        h_online $::acc/odd [list $::H_OLD]
        h_named $::acc/odd [$::_client omemo device_id]
        h_offline $::acc/odd
        h_online $::acc/odd [list $::H_OLD]
        h_named $::acc/odd ""
        lappend out [h_outdated]
        h_offline $::acc/odd
        $::_client omemo NoteResource $::acc/odd 777 0
        h_online $::acc/odd [list $::H_OLD]
        h_named $::acc/odd ""
        lappend out [h_outdated]
    } -result [list 0 0 {} [list [list 777 $acc/odd]]]

cleanupTests
