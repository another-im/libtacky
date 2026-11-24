# Tests for the history handed from one device of an account to another
# (historytransfer.tcl, https://ns.another.im/history-transfer/0): the request and the
# code both screens show, the confirmation on each side, the sender's
# export into sealed parts and its ticket, the receiver's checks of the
# ticket and its merge into the store. The other device is played with an
# omemo_test_peer and a seal keypair (drafts_harness.tcl); the upload and
# the download are the module's two seams, a directory here; where the
# backend moves no files (-transfer memory, the browser worker) the host
# is handed the parts, played here by the test.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::draftsharness

set acc user@example.com
set NS_HT https://ns.another.im/history-transfer/0
set NS_S1 https://ns.another.im/sealed/1
set ht_peer $acc/laptop

tacky::type::method tacky_historytransfer FileUpload {id path command onerror} {
    # As file upload fails: -onerror hears why, -command nothing.
    if {[info exists ::ht_upload_fails]} {
        after 0 [list {*}$onerror "slot refused"]
        return
    }
    file copy -force $path [file join $::ht_dir [file tail $path]]
    after 0 [list {*}$command https://up.example.com/[file tail $path]]
}
tacky::type::method tacky_historytransfer FileDownload {id url path command onerror} {
    set src [file join $::ht_dir [file tail $url]]
    if {![file exists $src]} {
        after 0 [list {*}$onerror "not found"]
        return
    }
    file copy -force $src $path
    after 0 [list {*}$command [dict create status 200 size [file size $path]]]
}

set ht_env [tacky_env -mock conn -account $acc -extra-setup {
    set ::ht_dir [makeDirectory ht]
    set ::ht_events {}
    foreach ev {<Accepted> <Requested> <Done> <Failed>} {
        tacky listen historytransfer $ev [list apply {{name ev} {
            lappend ::ht_events [list $name {*}[dict remove $ev -acc]]
        }} $ev]
    }
} -extra-cleanup {
    ::drafts_h::cleanup
    removeDirectory ht
    unset -nocomplain ::ht_events ::ht_dir ::ht_x ::ht_rk ::ht_revealed ::ht_told ::ht_phases
}]

# Turn the event loop until $script is true, three seconds at most.
proc ht_until {script} {
    set end [expr {[clock milliseconds] + 3000}]
    while {![uplevel 1 [list expr $script]]} {
        if {[clock milliseconds] > $end} { error "never: $script" }
        update
        after 2
    }
}

proc ht_event {name} {
    foreach e $::ht_events { if {[lindex $e 0] eq $name} { return [lrange $e 1 end] } }
    return ""
}

# The last iq this client wrote whose child is <$tag/> of the namespace.
proc ht_written {tag} {
    set out ""
    foreach w [$::_client conn get_written] {
        if {[dict get $w tag] eq "iq" && [xsearch $w $tag -ns $::NS_HT] ne ""} { set out $w }
    }
    return $out
}

# An iq from the other device.
proc ht_iq {type id script {from ""}} {
    if {$from eq ""} { set from $::ht_peer }
    $::_client conn feed [uplevel 1 [list j iq -type $type -from $from -to $::acc/phone -id $id $script]]
    update
}

# The answer this client wrote to the iq $id.
proc ht_answer {id} {
    set out ""
    foreach w [$::_client conn get_written] {
        if {[dict get $w tag] eq "iq" && [xsearch $w -get @id] eq $id
                && [xsearch $w -get @type] in {result error}} { set out $w }
    }
    return $out
}

proc ht_sid {} { binary encode hex [tacky::crypto::random 16] }

proc ht_msg {ts chat body args} {
    dict merge [dict create timestamp $ts chat_jid $chat from_jid $chat from_resource phone \
        body $body server_id s$ts own_id "" origin_id o$ts raw_xml "" encryption omemo] $args
}

# The store's database handle and this account's row id.
proc ht_db {} {
    foreach v [$::_client message messagestore info vars db] { return [set $v] }
}
proc ht_account {} {
    foreach v [$::_client message messagestore info vars account] { return [set $v] }
}

# $chat an MTProto secret chat here, $otr the OTR ones (backup.tcl
# SecretChats reads both).
proc ht_secret_chats {mtproto otr} {
    set db [ht_db]
    set a [ht_account]
    foreach chat $mtproto {
        $db eval {INSERT INTO mtproto_chat(account_id, chat_jid, chat_id, peer, state_blob)
            VALUES ($a, $chat, 1, 'x', X'')}
    }
    set v [encoding convertto utf-8 $otr]
    $db eval {INSERT OR REPLACE INTO module_state(account_id, module, key, value) VALUES ($a, 'otr', 'chats', $v)}
}

# The bodies of the rows a transfer this client sent for $sid holds, from
# the ticket it wrote and the parts in ::ht_dir; $o the asking device.
proc ht_sent_bodies {o sid} {
    set sealed [lindex [xsearch [ht_written ticket] ticket sealed -ns $::NS_S1] 0]
    set doc [::tacky::core::xml::parse [::xmpp::client::pte_seal::open [list $::NS_HT $sid] \
        [::xmpp::client::pte_seal::stampOf $sealed] $sealed [dict get $o dev] [dict get $o priv]]]
    set key [ht_partkey $sid [binary decode base64 [xsearch $doc -get @key]]]
    set out {}
    set i 0
    xsearch $doc part -script part {
        set fh [open [file join $::ht_dir [file tail [xsearch $part -get @url]]] rb]
        set ct [read $fh]
        close $fh
        set plain [zlib gunzip [tacky::crypto::aead_open $key [binary decode base64 [xsearch $part -get @iv]] \
            [binary format a*ca*ca* $::NS_HT 0 $sid 0 $i] $ct]]
        foreach rec [::tacky_historytransfer::Records $plain] {
            set row [::tacky_backup::RowFromResult [::tacky::core::xml::parse [encoding convertfrom utf-8 $rec]] $::acc]
            lappend out [dict get $row body]
        }
        incr i
    }
    return $out
}

proc ht_bodies {chat} {
    lmap m [$::_client message messagestore rows $chat] { dict get $m body }
}

proc ht_row {dev} {
    foreach r [$::_client omemo trust_list -jid $::acc] {
        if {[dict get $r device] == $dev} { return [list [dict get $r trust] [dict getdef $r verified 0]] }
    }
    return ""
}

# The transfer's key exchange as the spec has it (history-transfer-0.md
# 3.2), written again here from the spec, not taken from the module: the
# receiver's commitment, and {sas bind} from the X25519 secret.
proc ht_commit {sid rdev pub} {
    tacky::crypto::digest sha-256 [binary format a*ca*ca*ca*ca* $::NS_HT 0 commit 0 $sid 0 $rdev 0 $pub]
}
proc ht_derive {shared sid rdev ddev rfp dfp rpub dpub} {
    set rfp [string toupper $rfp]
    set dfp [string toupper $dfp]
    set info "$::NS_HT\0$sid\0$rdev\0$ddev\0$rfp\0$dfp\0$rpub$dpub"
    binary scan [tacky::crypto::hkdf "" $shared "sas\0$info" 6] B42 bits
    set sas {}
    for {set i 0} {$i < 42} {incr i 6} { lappend sas [scan [string range $bits $i [expr {$i + 5}]] %b] }
    list $sas [tacky::crypto::hkdf "" $shared "bind\0$info" 32]
}
proc ht_pair {derived} { dict create sas [lindex $derived 0] bind [lindex $derived 1] }
proc ht_partkey {sid key} {
    if {[dict exists $::ht_x($sid) unbound]} { return $key }
    tacky::crypto::hkdf $key [dict get $::ht_x($sid) bind] "$::NS_HT\0parts\0$sid" 32
}

# The code the screens of transfer $sid show, as emoji.
proc ht_code {sid} { calls_sas_emoji [dict get $::ht_x($sid) sas] }

# A <request/> from the other device $dev for $sid, committed to a fresh
# key of its own (kept in ::ht_rk).
proc ht_request {sid dev} {
    lassign [tacky::crypto::generate_keypair] priv pub
    set ::ht_rk($sid) [list $priv $pub]
    list j request -ns $::NS_HT -sid $sid -device $dev \
        -commit [binary encode base64 [ht_commit $sid $dev $pub]]
}

# The other device $o asks this client for transfer $sid and reveals its
# key once this client accepted: the exchange is kept in ::ht_x($sid).
proc ht_requested {o sid {id r1}} {
    ht_iq set $id [ht_request $sid [dict get $o dev]]
    set accepted [ht_answer $id]
    if {[xsearch $accepted -get @type] ne "result"} { return $accepted }
    lassign $::ht_rk($sid) priv pub
    set dpub [binary decode base64 [xsearch $accepted accepted -get @key]]
    set ::ht_x($sid) [ht_pair [ht_derive [tacky::crypto::x25519 $priv $dpub] $sid \
        [dict get $o dev] [$::_client omemo device_id] [[dict get $o h] fingerprint] \
        [$::_client omemo own_fingerprint] $pub $dpub]]
    ht_iq set $id-reveal [list j reveal -ns $::NS_HT -sid $sid -key [binary encode base64 $pub]]
    return $accepted
}

# One record of a part, as the sender writes a row.
proc ht_record {row} {
    set row [dict merge [::tacky_backup::EmptyRow] $row]
    set el [::tacky_backup::Node result urn:xmpp:mam:2 {id x} "" [list \
        [::tacky_backup::Node forwarded urn:xmpp:forward:0 {} "" [list \
            [::tacky_backup::Node delay urn:xmpp:delay \
                [dict create stamp [::tacky_backup::Stamp [dict get $row timestamp]]]] \
            [::tacky_backup::MessageElement $row $::acc]]] \
        [::tacky_backup::RowExtension $row]]]
    set bytes [encoding convertto utf-8 [::tacky::core::xml::write $el]]
    return "[string length $bytes]\n$bytes"
}

# The ticket the other device $o sends for $sid: $rows in one part, sealed
# to this client's seal key and signed by $signer ($o by default).
proc ht_ticket {o sid rows {signer ""}} {
    set plain ""
    foreach r $rows { append plain [ht_record $r] }
    ht_ticket_parts $o $sid [list [dict create plain $plain rows [llength $rows]]] $signer
}

# The same with parts of one's own: each a dict {plain BYTES ?aad I?
# ?tamper 1? ?url U? ?raw 1? ?rows N? ?size D?}, sealed under the AAD of
# index I (its own by default), a byte of its ciphertext flipped with
# tamper, named by U, BYTES not gzipped first with raw, named as N records
# (1 by default) and D bytes more than it is (0 by default).
proc ht_ticket_parts {o sid parts {signer ""}} {
    if {$signer eq ""} { set signer [dict get $o h] }
    set key [tacky::crypto::random 32]
    set elems {}
    set i 0
    foreach p $parts {
        set iv [tacky::crypto::random 12]
        set plain [dict get $p plain]
        if {![dict exists $p raw]} { set plain [zlib gzip $plain] }
        set ct [tacky::crypto::aead_seal [ht_partkey $sid $key] $iv \
            [binary format a*ca*ca* $::NS_HT 0 $sid 0 [dict getdef $p aad $i]] $plain]
        if {[dict exists $p tamper]} {
            binary scan $ct c* bytes
            lset bytes 0 [expr {[lindex $bytes 0] ^ 1}]
            set ct [binary format c* $bytes]
        }
        set fh [open [file join $::ht_dir $sid-$i.bin] wb]
        puts -nonewline $fh $ct
        close $fh
        lappend elems [list [dict getdef $p url https://up.example.com/$sid-$i.bin] $iv \
            [expr {[string length $ct] + [dict getdef $p size 0]}] [dict getdef $p rows 1]]
        incr i
    }
    set text [::tacky::core::xml::write [j transfer -ns $::NS_HT -sid $sid \
            -key [binary encode base64 $key] -rows 1 {
        foreach e $elems {
            lassign $e url iv size rows
            j part -url $url -iv [binary encode base64 $iv] -size $size -rows $rows
        }
    }]]
    set me [::drafts_h::self $::_client]
    ::xmpp::client::pte_seal::seal [list $::NS_HT $sid] [clock microseconds] $text \
        [list [list [dict get $me dev] [dict get $me pub]]] $signer $::NS_S1
}

# The asking side up to a confirmed transfer and a ticket of $parts sent:
# the transfer's id.
proc ht_received {o parts} {
    set sid [ht_asked $o]
    $::_client historytransfer confirm -id $sid
    ht_iq set t1 [list j ticket -ns $::NS_HT -sid $sid [list j #as-is [ht_ticket_parts $o $sid $parts]]]
    return $sid
}

# Run $script with typevariable $name of the module set to $value.
proc ht_with {name value script} {
    set old [set ::tacky_historytransfer::$name]
    set ::tacky_historytransfer::$name $value
    try { uplevel 1 $script } finally { set ::tacky_historytransfer::$name $old }
}

# This client asks the other device $o, which accepts with a fresh key of
# its own and takes the key this client then reveals: the transfer's id,
# the exchange kept in ::ht_x($sid) and whether the reveal matched the
# commitment in ::ht_revealed.
proc ht_asked {o} {
    set sid [$::_client historytransfer request -jid $::ht_peer]
    set req [ht_written request]
    lassign [tacky::crypto::generate_keypair] priv pub
    ht_iq result [xsearch $req -get @id] [list j accepted -ns $::NS_HT -sid $sid -device [dict get $o dev] \
        -key [binary encode base64 $pub]]
    set reveal [ht_written reveal]
    set rpub [binary decode base64 [xsearch $reveal reveal -get @key]]
    set ::ht_revealed [expr {[binary decode base64 [xsearch $req request -get @commit]]
        eq [ht_commit $sid [$::_client omemo device_id] $rpub]}]
    set ::ht_x($sid) [ht_pair [ht_derive [tacky::crypto::x25519 $priv $rpub] $sid \
        [$::_client omemo device_id] [dict get $o dev] [$::_client omemo own_fingerprint] \
        [[dict get $o h] fingerprint] $rpub $pub]]
    ht_iq result [xsearch $reveal -get @id] {}
    return $sid
}

# -- the device that is asked ------------------------------------------------

test history-transfer-sender-shows-the-code-and-hands-over-what-it-read {a request of another device of ours is answered with this device's id and shown with the code; once confirmed the encrypted messages, and no others, go into a part only the asking device opens; OMEMO trust is left as it was} \
    {*}$ht_env -body {
        set other [::drafts_h::other $acc 777]
        set third [::drafts_h::other $acc 888]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc phone
        $::_client message messagestore store [list \
            [ht_msg 1000000 bob@example.com "secret one"] [ht_msg 2000000 bob@example.com "secret two"] \
            [ht_msg 3000000 bob@example.com "in the clear" encryption ""]]
        set sid [ht_sid]
        set accepted [ht_requested $other $sid]
        set asked [ht_event <Requested>]
        $::_client historytransfer confirm -id $sid
        ht_until {[ht_written ticket] ne ""}
        set ticket [ht_written ticket]
        set sealed [lindex [xsearch $ticket ticket sealed -ns $NS_S1] 0]
        set text [::xmpp::client::pte_seal::open [list $NS_HT $sid] \
            [::xmpp::client::pte_seal::stampOf $sealed] $sealed 777 [dict get $other priv]]
        set doc [::tacky::core::xml::parse $text]
        set part [lindex [xsearch $doc part] 0]
        set fh [open [file join $::ht_dir [file tail [xsearch $part -get @url]]] rb]
        set ct [read $fh]
        close $fh
        set plain [zlib gunzip [tacky::crypto::aead_open [ht_partkey $sid [binary decode base64 [xsearch $doc -get @key]]] \
            [binary decode base64 [xsearch $part -get @iv]] [binary format a*ca*ca* $NS_HT 0 $sid 0 0] $ct]]
        ht_iq result [xsearch $ticket -get @id] {}
        # The ticket arrived; the history went only once the other says so.
        set before [ht_event <Done>]
        ht_iq set d1 [list j done -ns $NS_HT -sid $sid]
        list [xsearch $accepted -get @type] \
            [expr {[xsearch $accepted accepted -get @device] == [$::_client omemo device_id]}] \
            [dict get $asked -device] [expr {[dict get $asked -sas] eq [dict get $::ht_x($sid) sas]
                && [dict get $asked -sas_emoji] eq [ht_code $sid]}] \
            [dict get $asked -verified] [xsearch $ticket -get @to] [xsearch $doc -get @rows] \
            [string match "*secret one*secret two*" $plain] [string match "*in the clear*" $plain] \
            [ht_row 777] [::tacky_pte_seal::OwnDeviceTrusted [$::_client omemo handle] $acc 888] \
            $before [xsearch [ht_answer d1] -get @type] [ht_event <Done>]
    } -result [list result 1 777 1 0 $ht_peer 2 1 0 {undecided 0} 1 {} result \
        [list -id * -role sender -count 2 -skipped 0 -chats {}]] -match glob

test history-transfer-sender-wants-a-commitment {a request with no commitment to the asking device's key, or one of the wrong size, is refused and nobody is asked} \
    {*}$ht_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc phone
        ht_iq set r1 [list j request -ns $NS_HT -sid [ht_sid] -device 777]
        ht_iq set r2 [list j request -ns $NS_HT -sid [ht_sid] -device 777 -commit [binary encode base64 short]]
        list [xsearch [ht_answer r1] error bad-request -get tag] [xsearch [ht_answer r2] error bad-request -get tag] \
            $::ht_events
    } -result {bad-request bad-request {}}

test history-transfer-sender-shows-nothing-until-the-key-is-revealed {the code is shown only once the asking device revealed the key it committed to} \
    {*}$ht_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc phone
        set sid [ht_sid]
        ht_iq set r1 [ht_request $sid 777]
        set before $::ht_events
        lassign $::ht_rk($sid) priv pub
        ht_iq set r2 [list j reveal -ns $NS_HT -sid $sid -key [binary encode base64 $pub]]
        list [xsearch [ht_answer r1] accepted -get tag] $before [xsearch [ht_answer r2] -get @type] \
            [lindex [lindex $::ht_events 0] 0]
    } -result {accepted {} result <Requested>}

test history-transfer-sender-refuses-a-key-it-was-not-committed-to {a revealed key other than the committed one is refused, the transfer ends and no code is shown} \
    {*}$ht_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc phone
        set sid [ht_sid]
        ht_iq set r1 [ht_request $sid 777]
        lassign [tacky::crypto::generate_keypair] priv pub
        ht_iq set r2 [list j reveal -ns $NS_HT -sid $sid -key [binary encode base64 $pub]]
        list [xsearch [ht_answer r2] error not-acceptable -get tag] [ht_event <Requested>] [ht_event <Failed>]
    } -result [list not-acceptable {} [list -id * -role sender -reason bad_commit]] -match glob

test history-transfer-sender-takes-a-reveal-only-from-the-asking-device {a reveal from another device of ours than the one that asked is refused} \
    {*}$ht_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc phone
        set sid [ht_sid]
        ht_iq set r1 [ht_request $sid 777]
        lassign $::ht_rk($sid) priv pub
        ht_iq set r2 [list j reveal -ns $NS_HT -sid $sid -key [binary encode base64 $pub]] $acc/tablet
        list [xsearch [ht_answer r2] error item-not-found -get tag] [ht_event <Requested>]
    } -result {item-not-found {}}

test history-transfer-every-transfer-has-its-own-code {two transfers between the same two devices show two codes, each the one the spec derives} \
    {*}$ht_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc phone
        set codes {}
        # No gap after the cancelled first one.
        set ::tacky_historytransfer::PROMPT_GAP_MS 0
        try {
            foreach n {1 2} {
                set sid [ht_sid]
                ht_requested $other $sid r$n
                lappend codes [dict get [lrange [lindex $::ht_events end] 1 end] -sas]
                lappend codes [dict get $::ht_x($sid) sas]
                $::_client historytransfer cancel -id $sid
            }
        } finally {
            set ::tacky_historytransfer::PROMPT_GAP_MS 30000
        }
        lassign $codes a1 a2 b1 b2
        list [expr {$a1 eq $a2}] [expr {$b1 eq $b2}] [expr {$a1 ne $b1}] [llength $a1]
    } -result {1 1 1 7}

test history-transfer-sender-hands-over-omemo-rows-alone {the rows handed over are chosen by an allow-list: OMEMO and MLS, and no cleartext, OTR, MTProto, Matrix, unreadable or other kind, nor any row of a secret chat} \
    {*}$ht_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc phone
        ht_secret_chats {tg-secret@example.com} {otr@example.com/desk}
        set rows [list [ht_msg 1000000 bob@example.com "omemo"] \
            [ht_msg 1500000 bob@example.com "mls" encryption mls]]
        set ts 2000000
        foreach kind {"" otr mtproto matrix signal unreadable:urn:xmpp:openpgp:0} {
            lappend rows [ht_msg [incr ts 1000000] bob@example.com "kind $kind" encryption $kind]
        }
        $::_client message messagestore store $rows
        $::_client message messagestore store [list [ht_msg [incr ts 1000000] tg-secret@example.com "in an MTProto secret chat"]]
        # A row the store would not take into an OTR chat, written as an
        # older store had it.
        set db [ht_db]
        set a [ht_account]
        $db eval {INSERT INTO chat_message(account_id, chat_jid, timestamp, body, encryption, kind, id)
            VALUES ($a, 'otr@example.com/desk', 9000000, 'in an OTR secret chat', 'omemo', 'message', 'otr-row')}
        set sid [ht_sid]
        ht_requested $other $sid
        set total [$::_client message messagestore transferCount]
        $::_client historytransfer confirm -id $sid
        ht_until {[ht_written ticket] ne ""}
        list [ht_sent_bodies $other $sid] $total \
            [$db eval {SELECT count(*) FROM chat_message WHERE chat_jid IN ('tg-secret@example.com', 'otr@example.com/desk')}]
    } -result {{omemo mls} 4 2}

test history-transfer-sender-writes-a-part-when-it-is-full {a part is written as soon as its rows reach the part's size, not once a page of rows was read, so no part passes the bound by more than one row} \
    {*}$ht_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc phone
        $::_client message messagestore store [lmap i {1 2 3 4 5} { ht_msg ${i}000000 bob@example.com "secret $i" }]
        ht_with PART_BYTES 1 {
            set sid [ht_sid]
            ht_requested $other $sid
            $::_client historytransfer confirm -id $sid
            ht_until {[ht_written ticket] ne ""}
        }
        set sealed [lindex [xsearch [ht_written ticket] ticket sealed -ns $NS_S1] 0]
        set doc [::tacky::core::xml::parse [::xmpp::client::pte_seal::open [list $NS_HT $sid] \
            [::xmpp::client::pte_seal::stampOf $sealed] $sealed 777 [dict get $other priv]]]
        list [llength [xsearch $doc part]] [lmap p [xsearch $doc part] { xsearch $p -get @rows }] [ht_sent_bodies $other $sid]
    } -result {5 {1 1 1 1 1} {{secret 1} {secret 2} {secret 3} {secret 4} {secret 5}}}

test history-transfer-sender-pages-in-the-primary-key's-order {the export reads a range of the primary key's index per page, never a scan and sort of the table, and a page of a secret chat's rows alone does not end it} \
    {*}$ht_env -body {
        ::drafts_h::up $::_client $acc phone
        ht_secret_chats {b-secret@example.com} {}
        set store [list $::_client message messagestore]
        foreach chat {a@example.com b-secret@example.com c@example.com} n {150 250 100} {
            set rows {}
            for {set i 1} {$i <= $n} {incr i} { lappend rows [ht_msg [expr {$i * 1000000}] $chat "$chat $i"] }
            {*}$store store $rows
        }
        set cursor ""
        set got {}
        set pages 0
        while 1 {
            set page [{*}$store transferRows $cursor 200]
            foreach r [dict get $page rows] { lappend got [list [dict get $r chat_jid] [dict get $r timestamp]] }
            set cursor [dict get $page cursor]
            incr pages
            if {![dict get $page more]} break
        }
        set db [ht_db]
        set account [ht_account]
        set now 0
        set limit 200
        set curChat a@example.com
        set curTs 5
        set plan [$db eval "EXPLAIN QUERY PLAN [::tacky_messagestore::TransferSql $::tacky_backup::RowColumns 1]"]
        list [llength $got] [expr {$got eq [lsort -index 0 [lsort -index 1 -integer $got]]}] \
            [lsearch -all -inline -exact [lsort -unique [lmap g $got {lindex $g 0}]] b-secret@example.com] $pages \
            [string match "*SCAN chat_message*" $plan] [string match "*TEMP B-TREE*" $plan] \
            [string match "*SEARCH chat_message USING*(account_id=? AND *" $plan]
    } -result {250 1 {} 3 0 0 1}

test history-transfer-sender-refuses-another-account {a request from another bare JID is refused and nobody is asked} \
    {*}$ht_env -body {
        ::drafts_h::up $::_client $acc phone
        ht_iq set r1 [ht_request [ht_sid] 777] mallory@example.com/x
        list [xsearch [ht_answer r1] -get @type] [xsearch [ht_answer r1] error forbidden -get tag] $::ht_events
    } -result {error forbidden {}}

test history-transfer-sender-refuses-a-device-with-no-key {a request naming a device OMEMO holds no key for is refused} \
    {*}$ht_env -body {
        ::drafts_h::up $::_client $acc phone
        ht_iq set r1 [ht_request [ht_sid] 4242]
        list [xsearch [ht_answer r1] error item-not-found -get tag] $::ht_events
    } -result {item-not-found {}}

test history-transfer-sender-answers-one-request-at-a-time {a second request while one waits is refused, and so is one right after a request the user refused} \
    {*}$ht_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc phone
        set sid [ht_sid]
        ht_requested $other $sid
        ht_iq set r2 [ht_request [ht_sid] 777]
        $::_client historytransfer cancel -id $sid
        ht_iq set r3 [ht_request [ht_sid] 777]
        list [xsearch [ht_answer r2] error resource-constraint -get tag] \
            [xsearch [ht_written cancel] cancel -get @sid] \
            [expr {[ht_event <Failed>] eq [list -id $sid -role sender -reason cancelled]}] \
            [xsearch [ht_answer r3] error resource-constraint -get tag] [ht_row 777]
    } -result [list resource-constraint * 1 resource-constraint {undecided 0}] -match glob

test history-transfer-sender-lets-an-unrevealed-request-give-way {a request whose key was not revealed yet was shown to nobody: the next request takes its place, from another device at once, and the first is cancelled without its device being backed off} \
    {*}$ht_env -body {
        set other [::drafts_h::other $acc 777]
        set third [::drafts_h::other $acc 888]
        ::drafts_h::up $::_client $acc phone
        set first [ht_sid]
        ht_iq set r1 [ht_request $first 777]
        set second [ht_sid]
        ht_iq set r2 [ht_request $second 888] $acc/desk
        list [xsearch [ht_answer r1] -get @type] [xsearch [ht_answer r2] -get @type] \
            [expr {[xsearch [ht_written cancel] cancel -get @sid] eq $first}] [xsearch [ht_written cancel] -get @to] \
            [expr {[ht_event <Failed>] eq [list -id $first -role sender -reason cancelled]}] \
            [dict exists [set [lindex [$::_client historytransfer info vars Backoff] 0]] 777] \
            [$::_client historytransfer active]
    } -result [list result result 1 $ht_peer 1 0 1]

test history-transfer-sender-a-refused-request-displaces-nothing {a request refused for the gap or for the count of exchanges leaves an unrevealed request standing, its device's back-off as it was, and that request is revealed and shown afterwards (review r13p2 M2)} \
    {*}$ht_env -body {
        set other [::drafts_h::other $acc 777]
        set third [::drafts_h::other $acc 888]
        ::drafts_h::up $::_client $acc phone
        set backoff [lindex [$::_client historytransfer info vars Backoff] 0]
        set exchanged [lindex [$::_client historytransfer info vars Exchanged] 0]
        set first [ht_sid]
        ht_iq set r1 [ht_request $first 777]
        # 888 still waits out a gap of its own: refused, too soon.
        dict set $backoff 888 [dict create gap 30000 until [expr {[clock milliseconds] + 30000}]]
        ht_iq set r2 [ht_request [ht_sid] 888] $acc/desk
        # 888's gap is over, but five exchanges were made in the window.
        dict unset $backoff 888
        set now [clock milliseconds]
        set $exchanged [list $now $now $now $now $now]
        ht_iq set r3 [ht_request [ht_sid] 888] $acc/desk
        set cancels [expr {[ht_written cancel] ne ""}]
        lassign $::ht_rk($first) priv pub
        ht_iq set r1-reveal [list j reveal -ns $NS_HT -sid $first -key [binary encode base64 $pub]]
        list [xsearch [ht_answer r1] -get @type] \
            [xsearch [ht_answer r2] error resource-constraint -get tag] \
            [xsearch [ht_answer r3] error resource-constraint -get tag] \
            $cancels [ht_event <Failed>] [dict exists [set $backoff] 777] \
            [xsearch [ht_answer r1-reveal] -get @type] [expr {[lindex [ht_event <Requested>] 1] eq $first}]
    } -result {result resource-constraint resource-constraint 0 {} 0 result 1}

test history-transfer-sender-backs-off-a-device-that-keeps-asking {after each request of a device that ended unconfirmed its next one waits twice as long, up to an hour, while another device of ours is not held back} \
    {*}$ht_env -body {
        set other [::drafts_h::other $acc 777]
        set third [::drafts_h::other $acc 888]
        ::drafts_h::up $::_client $acc phone
        set refused [lindex [$::_client historytransfer info vars Refused] 0]
        set backoff [lindex [$::_client historytransfer info vars Backoff] 0]
        set exchanged [lindex [$::_client historytransfer info vars Exchanged] 0]
        set gaps {}
        set out {}
        for {set n 0} {$n < 9} {incr n} {
            # What the clock would do: the gaps and the count's window behind us.
            set $refused 0
            set $exchanged {}
            if {[dict exists [set $backoff] 777]} { dict set $backoff 777 until 0 }
            set sid [ht_sid]
            ht_requested $other $sid r$n
            $::_client historytransfer cancel -id $sid
            lappend gaps [dict get [set $backoff] 777 gap]
        }
        set $refused 0
        ht_iq set again [ht_request [ht_sid] 777]
        set sid [ht_sid]
        ht_requested $third $sid r888
        list $gaps [xsearch [ht_answer again] error resource-constraint -get tag] \
            [xsearch [ht_answer r888] -get @type]
    } -result {{30000 60000 120000 240000 480000 960000 1920000 3600000 3600000} resource-constraint result}

test history-transfer-sender-counts-the-exchanges-it-answers {whoever asks and under whichever device id, at most five requests in ten minutes are answered with this device's transfer key; the sixth is refused before any key goes out, and one is answered again once the window moved on} \
    {*}$ht_env -body {
        set other [::drafts_h::other $acc 777]
        set third [::drafts_h::other $acc 888]
        ::drafts_h::up $::_client $acc phone
        set refused [lindex [$::_client historytransfer info vars Refused] 0]
        set backoff [lindex [$::_client historytransfer info vars Backoff] 0]
        set exchanged [lindex [$::_client historytransfer info vars Exchanged] 0]
        set out {}
        for {set n 0} {$n < 5} {incr n} {
            # The waits after an unconfirmed request behind us, the count not.
            set $refused 0
            set $backoff {}
            set sid [ht_sid]
            lappend out [xsearch [ht_requested $other $sid r$n] -get @type]
            $::_client historytransfer cancel -id $sid
        }
        set $refused 0
        set $backoff {}
        ht_iq set r5 [ht_request [ht_sid] 888]
        set sixth [ht_answer r5]
        lappend out [xsearch $sixth error resource-constraint -get tag] [xsearch $sixth accepted -get @key]
        set $exchanged [lmap at [set $exchanged] { expr {$at - 600001} }]
        lappend out [xsearch [ht_requested $third [ht_sid] r6] -get @type]
    } -result {result result result result result resource-constraint {} result}

test history-transfer-sender-keeps-so-many-waits {the back-off is kept for 64 requesting devices; a new one takes the place of the one whose wait ends first, not of all of them} \
    {*}$ht_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc phone
        set backoff [lindex [$::_client historytransfer info vars Backoff] 0]
        set far [expr {[clock milliseconds] + 3000000}]
        for {set d 1000} {$d < 1064} {incr d} {
            dict set $backoff $d [dict create gap 3600000 until [expr {$far + $d}]]
        }
        # 1005 is the one whose wait ends first.
        dict set $backoff 1005 until [expr {$far - 1}]
        set sid [ht_sid]
        ht_requested $other $sid
        $::_client historytransfer cancel -id $sid
        list [dict size [set $backoff]] [dict exists [set $backoff] 1005] [dict exists [set $backoff] 777] \
            [dict exists [set $backoff] 1000] [dict exists [set $backoff] 1063]
    } -result {64 0 1 1 1}

test history-transfer-sender-waits-for-the-other-to-keep-it {once the ticket is answered the sender waits (<Progress> wait) and says nothing went; a <done/> for another transfer or from another device of ours is refused, and a cancel while it waits ends it as not handed over} \
    {*}$ht_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc phone
        set ::ht_phases {}
        tacky listen historytransfer <Progress> [list apply {{ev} { lappend ::ht_phases [dict get $ev -phase] }}]
        $::_client message messagestore store [list [ht_msg 1000000 bob@example.com "secret one"]]
        set sid [ht_sid]
        ht_requested $other $sid
        $::_client historytransfer confirm -id $sid
        ht_until {[ht_written ticket] ne ""}
        ht_iq result [xsearch [ht_written ticket] -get @id] {}
        set out [list [lindex $::ht_phases end] [ht_event <Done>]]
        ht_iq set d1 [list j done -ns $NS_HT -sid [ht_sid]]
        ht_iq set d2 [list j done -ns $NS_HT -sid $sid] $acc/desk
        lappend out [xsearch [ht_answer d1] error item-not-found -get tag] \
            [xsearch [ht_answer d2] error item-not-found -get tag] [$::_client historytransfer active]
        ht_iq set c1 [list j cancel -ns $NS_HT -sid $sid]
        lappend out [ht_event <Done>] [ht_event <Failed>] [$::_client historytransfer active]
    } -result [list wait {} item-not-found item-not-found 1 {} [list -id * -role sender -reason cancelled] 0] -match glob

test history-transfer-sender-needs-the-asking-device's-seal-key {a device that published no seal key gets nothing: the transfer ends and says so} \
    {*}$ht_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc phone
        set sid [ht_sid]
        ht_requested $other $sid
        $::_client historytransfer confirm -id $sid
        list [ht_event <Failed>] [ht_written ticket]
    } -result [list [list -id * -role sender -reason no_seal_key] {}] -match glob

test history-transfer-says-which-device-it-is {another device of ours is told this device's OMEMO id for its list, anyone else is refused} \
    {*}$ht_env -body {
        ::drafts_h::up $::_client $acc phone
        ht_iq get i1 [list j info -ns $NS_HT]
        ht_iq get i2 [list j info -ns $NS_HT] mallory@example.com/x
        list [expr {[xsearch [ht_answer i1] info -get @device] == [$::_client omemo device_id]}] \
            [xsearch [ht_answer i2] error forbidden -get tag] [$::_client historytransfer devices]
    } -result {1 forbidden {}}

# -- a backend that moves no files ------------------------------------------

# The slot, without the disco and the iq: file.tcl's own suites have those.
# With ::ht_slot_hold set the answer waits in ::ht_slot_held.
tacky::type::method tacky_file slot {args} {
    if {[info exists ::ht_slot_hold]} {
        set ::ht_slot_held $args
        return
    }
    after 0 [list {*}[dict get $args -command] [dict create \
        put_url https://up.example.com/put/[dict get $args -name] \
        get_url https://up.example.com/[dict get $args -name] headers {Authorization tok} max_file_size 0]]
}

set ht_mem_env [tacky_env -mock conn -account $acc -backend-args {-transfer memory} -extra-setup {
    set ::ht_dir [makeDirectory ht]
    set ::ht_events {}
    foreach ev {<Accepted> <Requested> <Done> <Failed> <Upload> <Download>} {
        tacky listen historytransfer $ev [list apply {{name ev} {
            lappend ::ht_events [list $name {*}[dict remove $ev -acc]]
        }} $ev]
    }
} -extra-cleanup {
    ::drafts_h::cleanup
    removeDirectory ht
    unset -nocomplain ::ht_events ::ht_dir ::ht_x ::ht_rk ::ht_revealed ::ht_told ::ht_phases
}]

test history-transfer-host-uploads-the-parts {where the backend moves no files the sender hands each part to the host with its slot, and the ticket names the slot's GET URL once the host says it is up} \
    {*}$ht_mem_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc phone
        $::_client message messagestore store [list [ht_msg 1000000 bob@example.com "secret one"]]
        set sid [ht_sid]
        ht_requested $other $sid
        $::_client historytransfer confirm -id $sid
        ht_until {[ht_event <Upload>] ne ""}
        set up [ht_event <Upload>]
        set before [ht_written ticket]
        $::_client historytransfer part_uploaded -id $sid -index 0
        ht_until {[ht_written ticket] ne ""}
        set sealed [lindex [xsearch [ht_written ticket] ticket sealed -ns $NS_S1] 0]
        set doc [::tacky::core::xml::parse [::xmpp::client::pte_seal::open [list $NS_HT $sid] \
            [::xmpp::client::pte_seal::stampOf $sealed] $sealed 777 [dict get $other priv]]]
        set part [lindex [xsearch $doc part] 0]
        set plain [zlib gunzip [tacky::crypto::aead_open [ht_partkey $sid [binary decode base64 [xsearch $doc -get @key]]] \
            [binary decode base64 [xsearch $part -get @iv]] [binary format a*ca*ca* $NS_HT 0 $sid 0 0] [dict get $up -data]]]
        list [dict get $up -id] [dict get $up -index] [dict get $up -url] [dict get $up -headers] $before \
            [xsearch $part -get @url] [string match "*secret one*" $plain]
    } -result [list * 0 https://up.example.com/put/*-0.bin {Authorization tok} {} https://up.example.com/*-0.bin 1] -match glob

test history-transfer-host-upload-that-fails-ends-the-transfer {a part the host could not PUT ends the transfer and no ticket goes} \
    {*}$ht_mem_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc phone
        $::_client message messagestore store [list [ht_msg 1000000 bob@example.com "secret one"]]
        set sid [ht_sid]
        ht_requested $other $sid
        $::_client historytransfer confirm -id $sid
        ht_until {[ht_event <Upload>] ne ""}
        $::_client historytransfer part_failed -id $sid -index 0 -reason "403"
        list [ht_event <Failed>] [ht_written ticket]
    } -result [list [list -id * -role sender -reason upload] {}] -match glob

test history-transfer-host-hears-of-no-slot-for-a-transfer-that-ended {a slot that comes after the transfer ended is not handed to the host and nothing waits on it} \
    {*}$ht_mem_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc phone
        $::_client message messagestore store [list [ht_msg 1000000 bob@example.com "secret one"]]
        set ::ht_slot_hold 1
        set sid [ht_sid]
        ht_requested $other $sid
        $::_client historytransfer confirm -id $sid
        ht_until {[info exists ::ht_slot_held]}
        $::_client historytransfer cancel -id $sid
        {*}[dict get $::ht_slot_held -command] [dict create put_url https://up.example.com/put/x \
            get_url https://up.example.com/x headers {} max_file_size 0]
        update
        unset -nocomplain ::ht_slot_hold ::ht_slot_held
        list [ht_event <Upload>] [array size [lindex [$::_client historytransfer info vars Host] 0]] \
            [dict get [ht_event <Failed>] -reason]
    } -result {{} 0 cancelled}

test history-transfer-host-fetches-the-parts {where the backend moves no files the receiver asks the host for each part and keeps its rows from the bytes it is given} \
    {*}$ht_mem_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc phone
        set sid [ht_asked $other]
        $::_client historytransfer confirm -id $sid
        ht_iq set t1 [list j ticket -ns $NS_HT -sid $sid [list j #as-is [ht_ticket $other $sid [list \
            [ht_msg 1000000 bob@example.com "secret one"]]]]]
        ht_until {[ht_event <Download>] ne ""}
        set down [ht_event <Download>]
        set fh [open [file join $::ht_dir $sid-0.bin] rb]
        set ct [read $fh]
        close $fh
        $::_client historytransfer part_fetched -id $sid -index 0 -data $ct
        ht_until {[ht_event <Done>] ne ""}
        list [dict get $down -index] [dict get $down -url] [ht_bodies bob@example.com] [dict get [ht_event <Done>] -count]
    } -result [list 0 https://up.example.com/*-0.bin {{secret one}} 1] -match glob

test history-transfer-host-fetch-that-fails-ends-the-transfer {a part the host could not fetch ends the transfer and nothing is kept} \
    {*}$ht_mem_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc phone
        set sid [ht_asked $other]
        $::_client historytransfer confirm -id $sid
        ht_iq set t1 [list j ticket -ns $NS_HT -sid $sid [list j #as-is [ht_ticket $other $sid [list \
            [ht_msg 1000000 bob@example.com "secret one"]]]]]
        ht_until {[ht_event <Download>] ne ""}
        $::_client historytransfer part_failed -id $sid -index 0 -reason "CORS"
        list [ht_event <Failed>] [ht_bodies bob@example.com]
    } -result [list [list -id * -role receiver -reason download] {}] -match glob

# -- the device that asks ----------------------------------------------------

test history-transfer-receiver-keeps-what-it-could-not-read {the asking device shows the same code, and once confirmed keeps the messages of the ticket in place of the run that counted them, read, and tells each chat as a catch-up does (message <CatchupDone> with the count kept there), so an open one reads its page again; OMEMO trust is left as it was} \
    {*}$ht_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc phone
        set store [list $::_client message messagestore]
        foreach ts {1000000 2000000} {
            {*}$store absorbUnreadable bob@example.com \
                [dict create timestamp $ts server_id s$ts origin_id o$ts from_jid bob@example.com] not_for_us
        }
        set ::ht_told {}
        tacky listen message <CatchupDone> [list apply {{ev} { lappend ::ht_told [dict get $ev -jid] [dict get $ev -count] }}]
        set sid [ht_asked $other]
        set shown [ht_event <Accepted>]
        $::_client historytransfer confirm -id $sid
        ht_iq set t1 [list j ticket -ns $NS_HT -sid $sid [list j #as-is [ht_ticket $other $sid [list \
            [ht_msg 1000000 bob@example.com "secret one"] [ht_msg 2000000 bob@example.com "secret two"]]]]]
        ht_until {[ht_event <Done>] ne ""}
        list [xsearch [ht_written request] request -get @device] [dict get $shown -device] \
            [expr {[dict get $shown -sas] eq [dict get $::ht_x($sid) sas] && [dict get $shown -sas_emoji] eq [ht_code $sid]
                && $::ht_revealed}] [xsearch [ht_answer t1] -get @type] \
            [ht_bodies bob@example.com] [{*}$store runOf bob@example.com 1000000] \
            [{*}$store unreadCount bob@example.com] [ht_row 777] $::ht_told \
            [xsearch [ht_written done] -get @to] [expr {[xsearch [ht_written done] done -get @sid] eq $sid}] \
            [ht_event <Done>]
    } -result [list * 777 1 result {{secret one} {secret two}} {} 0 {undecided 0} {bob@example.com 2} $ht_peer 1 \
        [list -id * -role receiver -count 2 -skipped 0 -chats bob@example.com]] -match glob

test history-transfer-receiver-marks-what-was-handed-over {a kept row carries the sending device's id and no sender fingerprint: it is not shown as read and trusted here} \
    {*}$ht_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc phone
        set sid [ht_asked $other]
        $::_client historytransfer confirm -id $sid
        ht_iq set t1 [list j ticket -ns $NS_HT -sid $sid [list j #as-is [ht_ticket $other $sid [list \
            [ht_msg 1000000 bob@example.com "secret one" sender_fp [string repeat ab 32]]]]]]
        ht_until {[ht_event <Done>] ne ""}
        $::_client message messagestore store [list [ht_msg 2000000 bob@example.com "read here"]]
        set rows [$::_client message messagestore rows bob@example.com]
        set wire [lmap r $rows { set m [$::_client message messagestore RowToDict $r]
            list [dict get $m content body] [dict getdef $m transferred_from -] [dict getdef $m sender_fp ""] \
                [dict getdef $m untrusted_sender 0]
        }]
        set wire
    } -result {{{secret one} 777 {} 0} {{read here} - {} 0}}

test history-transfer-receiver-read-mark-stops-at-a-live-unread-message {the read mark moves up to the newest message kept, but not past a message that reached this device itself and is unread: that one stays unread, and a handed-over one above the mark is neither counted unread (one chat or every chat) nor alerted for} \
    {*}$ht_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc phone
        set store [list $::_client message messagestore]
        {*}$store store [list [ht_msg 1500000 bob@example.com "live, unread"]]
        set sid [ht_asked $other]
        $::_client historytransfer confirm -id $sid
        ht_iq set t1 [list j ticket -ns $NS_HT -sid $sid [list j #as-is [ht_ticket $other $sid [list \
            [ht_msg 1000000 bob@example.com "secret one"] [ht_msg 2000000 bob@example.com "secret two"]]]]]
        ht_until {[ht_event <Done>] ne ""}
        # What a catch-up's <CatchupDone> would alert for: the live message
        # alone, never a handed-over one above the mark.
        list [ht_bodies bob@example.com] [dict get [{*}$store ownRead bob@example.com] read_ts] \
            [{*}$store unreadCount bob@example.com] [dict getdef [{*}$store unreadCounts] bob@example.com 0] \
            [lmap r [{*}$store unreadTail bob@example.com 0 10] { lindex $r 3 }]
    } -result {{{secret one} {live, unread} {secret two}} 1000000 1 1 {{live, unread}}}

test history-transfer-receiver-opens-nothing-before-the-user-confirms {a ticket that arrives first waits for the confirmation here} \
    {*}$ht_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc phone
        set sid [ht_asked $other]
        ht_iq set t1 [list j ticket -ns $NS_HT -sid $sid [list j #as-is [ht_ticket $other $sid [list \
            [ht_msg 1000000 bob@example.com "secret one"]]]]]
        update
        set before [ht_bodies bob@example.com]
        $::_client historytransfer confirm -id $sid
        ht_until {[ht_event <Done>] ne ""}
        list $before [ht_bodies bob@example.com]
    } -result {{} {{secret one}}}

test history-transfer-receiver-skips-what-it-has {a message of the ticket that is here already is not stored twice} \
    {*}$ht_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc phone
        $::_client message messagestore store [list [ht_msg 1000000 bob@example.com "secret one"]]
        set sid [ht_asked $other]
        $::_client historytransfer confirm -id $sid
        ht_iq set t1 [list j ticket -ns $NS_HT -sid $sid [list j #as-is [ht_ticket $other $sid [list \
            [ht_msg 1000000 bob@example.com "secret one"] [ht_msg 2000000 bob@example.com "secret two"] \
            [ht_msg 3000000 bob@example.com "in the clear" encryption ""]]]]]
        ht_until {[ht_event <Done>] ne ""}
        list [ht_bodies bob@example.com] [dict get [ht_event <Done>] -count] [dict get [ht_event <Done>] -skipped]
    } -result {{{secret one} {secret two}} 1 2}

test history-transfer-receiver-keeps-omemo-rows-alone {a ticket's row of any kind but OMEMO and MLS, or of a chat that is a secret chat here, is not kept} \
    {*}$ht_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc phone
        ht_secret_chats {tg-secret@example.com} {otr@example.com/desk}
        set rows [list [ht_msg 1000000 bob@example.com "omemo"] \
            [ht_msg 1500000 bob@example.com "mls" encryption mls]]
        set ts 2000000
        foreach kind {"" otr mtproto matrix signal unreadable:urn:xmpp:openpgp:0} {
            lappend rows [ht_msg [incr ts 1000000] bob@example.com "kind $kind" encryption $kind]
        }
        lappend rows [ht_msg [incr ts 1000000] tg-secret@example.com "in an MTProto secret chat"]
        lappend rows [ht_msg [incr ts 1000000] otr@example.com/desk "in an OTR secret chat"]
        set sid [ht_asked $other]
        $::_client historytransfer confirm -id $sid
        ht_iq set t1 [list j ticket -ns $NS_HT -sid $sid [list j #as-is [ht_ticket $other $sid $rows]]]
        ht_until {[ht_event <Done>] ne ""}
        list [ht_bodies bob@example.com] [ht_bodies tg-secret@example.com] [ht_bodies otr@example.com/desk] \
            [dict get [ht_event <Done>] -count] [dict get [ht_event <Done>] -skipped]
    } -result {{omemo mls} {} {} 2 8}

test history-transfer-receiver-refuses-a-ticket-of-another-device {a ticket signed by another device of ours than the one the code was shown for is refused and nothing is kept} \
    {*}$ht_env -body {
        set other [::drafts_h::other $acc 777]
        set third [::drafts_h::other $acc 888]
        ::drafts_h::up $::_client $acc phone
        set sid [ht_asked $other]
        $::_client historytransfer confirm -id $sid
        ht_iq set t1 [list j ticket -ns $NS_HT -sid $sid [list j #as-is [ht_ticket $other $sid [list \
            [ht_msg 1000000 bob@example.com "forged"]] [dict get $third h]]]]
        ht_until {[ht_event <Failed>] ne ""}
        list [ht_event <Failed>] [ht_bodies bob@example.com]
    } -result [list [list -id * -role receiver -reason bad_ticket] {}] -match glob

test history-transfer-receiver-refuses-a-ticket-from-another-jid {a ticket for the transfer from a JID that was not asked is refused} \
    {*}$ht_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc phone
        set sid [ht_asked $other]
        $::_client historytransfer confirm -id $sid
        ht_iq set t1 [list j ticket -ns $NS_HT -sid $sid [list j #as-is [ht_ticket $other $sid [list \
            [ht_msg 1000000 bob@example.com "secret one"]]]]] $acc/tablet
        list [xsearch [ht_answer t1] error item-not-found -get tag] [ht_bodies bob@example.com] [ht_event <Done>]
    } -result {item-not-found {} {}}

test history-transfer-receiver-refuses-an-answer-with-no-key {an <accepted/> without the other device's transfer key ends the transfer and reveals nothing} \
    {*}$ht_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc phone
        set sid [$::_client historytransfer request -jid $ht_peer]
        ht_iq result [xsearch [ht_written request] -get @id] [list j accepted -ns $NS_HT -sid $sid -device 777]
        list [ht_written reveal] [ht_event <Accepted>] [ht_event <Failed>]
    } -result [list {} {} [list -id * -role receiver -reason refused]] -match glob

test history-transfer-receiver-hears-its-reveal-refused {a reveal the other device refuses ends the transfer and no code is shown} \
    {*}$ht_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc phone
        set sid [$::_client historytransfer request -jid $ht_peer]
        lassign [tacky::crypto::generate_keypair] priv pub
        ht_iq result [xsearch [ht_written request] -get @id] [list j accepted -ns $NS_HT -sid $sid -device 777 \
            -key [binary encode base64 $pub]]
        ht_iq error [xsearch [ht_written reveal] -get @id] {
            j error -type modify { j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }
        list [ht_event <Accepted>] [ht_event <Failed>]
    } -result [list {} [list -id * -role receiver -reason refused]] -match glob

test history-transfer-receiver-opens-parts-only-under-the-exchange's-key {a part sealed under the ticket's key alone, not bound to the exchange whose code was compared, does not open and nothing is kept} \
    {*}$ht_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc phone
        set sid [ht_asked $other]
        $::_client historytransfer confirm -id $sid
        # The ticket's key itself as the part key.
        dict set ::ht_x($sid) unbound 1
        ht_iq set t1 [list j ticket -ns $NS_HT -sid $sid [list j #as-is [ht_ticket $other $sid [list \
            [ht_msg 1000000 bob@example.com "secret one"]]]]]
        ht_until {[ht_event <Failed>] ne ""}
        list [ht_event <Failed>] [ht_bodies bob@example.com]
    } -result [list [list -id * -role receiver -reason bad_part] {}] -match glob

test history-transfer-receiver-hears-a-refusal {a device that answers the request with an error ends the transfer with its reason} \
    {*}$ht_env -body {
        ::drafts_h::up $::_client $acc phone
        set sid [$::_client historytransfer request -jid $ht_peer]
        ht_iq error [xsearch [ht_written request] -get @id] {
            j error -type wait { j resource-constraint -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }
        list [expr {[ht_event <Failed>] eq [list -id $sid -role receiver -reason busy]}] \
            [catch {$::_client historytransfer request -jid mallory@example.com/x}]
    } -result {1 1}

test history-transfer-active-while-one-runs {`active` answers 1 from a request until <Done> or <Failed>, on the asking side and on the asked one, and 0 otherwise} \
    {*}$ht_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc phone
        set ht [list $::_client historytransfer]
        set out [{*}$ht active]
        # Asking, refused.
        set sid [{*}$ht request -jid $ht_peer]
        lappend out [{*}$ht active]
        ht_iq error [xsearch [ht_written request] -get @id] {
            j error -type wait { j resource-constraint -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }
        lappend out [expr {[ht_event <Failed>] ne ""}] [{*}$ht active]
        # Asking, done.
        set ::ht_events {}
        set sid [ht_asked $other]
        lappend out [{*}$ht active]
        {*}$ht confirm -id $sid
        ht_iq set t1 [list j ticket -ns $NS_HT -sid $sid [list j #as-is [ht_ticket $other $sid [list \
            [ht_msg 1000000 bob@example.com "secret one"]]]]]
        ht_until {[ht_event <Done>] ne ""}
        lappend out [{*}$ht active]
        # Asked, done.
        set ::ht_events {}
        $::_client message messagestore store [list [ht_msg 2000000 bob@example.com "secret two"]]
        set sid [ht_sid]
        ht_requested $other $sid r2
        lappend out [{*}$ht active]
        {*}$ht confirm -id $sid
        ht_until {[ht_written ticket] ne ""}
        lappend out [{*}$ht active]
        ht_iq result [xsearch [ht_written ticket] -get @id] {}
        lappend out [expr {[ht_event <Done>] ne ""}] [{*}$ht active]
        ht_iq set d2 [list j done -ns $NS_HT -sid $sid]
        lappend out [expr {[ht_event <Done>] ne ""}] [{*}$ht active]
    } -result {0 1 1 0 1 0 1 1 0 1 1 0}

# -- what may go wrong on the way -------------------------------------------

test history-transfer-receiver-refuses-a-tampered-part {a part whose ciphertext was changed does not open, the transfer ends and the other device is told} \
    {*}$ht_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc phone
        set sid [ht_received $other [list [dict create plain [ht_record [ht_msg 1000000 bob@example.com x]] tamper 1]]]
        ht_until {[ht_event <Failed>] ne ""}
        list [ht_event <Failed>] [ht_bodies bob@example.com] [xsearch [ht_written cancel] cancel -get @sid]
    } -result [list [list -id * -role receiver -reason bad_part] {} *] -match glob

test history-transfer-receiver-refuses-a-swapped-part {a part sealed for another index (moved within the ticket) does not open} \
    {*}$ht_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc phone
        set rec [ht_record [ht_msg 1000000 bob@example.com x]]
        set sid [ht_received $other [list [dict create plain $rec aad 1] [dict create plain $rec aad 0]]]
        ht_until {[ht_event <Failed>] ne ""}
        list [ht_event <Failed>] [ht_bodies bob@example.com]
    } -result [list [list -id * -role receiver -reason bad_part] {}] -match glob

test history-transfer-receiver-refuses-a-gzip-bomb {a part that inflates past the bound is refused while it inflates and nothing is kept} \
    {*}$ht_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc phone
        ht_with PART_MAX 1048576 {
            # One well-formed record past the bound: without the bound on
            # what a part inflates to it would parse.
            set n [expr {4 * 1048576}]
            set sid [ht_received $other [list [dict create plain "$n\n[string repeat 0 $n]"]]]
            ht_until {[ht_event <Failed>] ne ""}
        }
        list [ht_event <Failed>] [ht_bodies bob@example.com]
    } -result [list [list -id * -role receiver -reason bad_part] {}] -match glob

test history-transfer-receiver-holds-a-part-to-its-ticket {a part of another size than the ticket names, or with another number of records, ends the transfer and nothing of it is kept} \
    {*}$ht_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc phone
        set rec [ht_record [ht_msg 1000000 bob@example.com "secret one"]]
        set out {}
        foreach flaw [list {size 1} {rows 2} {rows 0}] {
            set ::ht_events {}
            set sid [ht_received $other [list [dict create plain $rec {*}$flaw]]]
            ht_until {[ht_event <Failed>] ne ""}
            lappend out [dict get [ht_event <Failed>] -reason] [ht_bodies bob@example.com]
        }
        set out
    } -result {bad_part {} bad_part {} bad_part {}}

test history-transfer-receiver-refuses-a-ticket-not-made-for-it {a ticket the right device signed and sealed for another transfer, and one it sealed to another device, are both refused and nothing is kept} \
    {*}$ht_env -body {
        set other [::drafts_h::other $acc 777]
        set third [::drafts_h::other $acc 888]
        ::drafts_h::up $::_client $acc phone
        set out {}
        foreach flaw {context to} {
            set ::ht_events {}
            set sid [ht_asked $other]
            $::_client historytransfer confirm -id $sid
            set text [::tacky::core::xml::write [j transfer -ns $NS_HT -sid $sid \
                -key [binary encode base64 [tacky::crypto::random 32]] -rows 0]]
            set me [::drafts_h::self $::_client]
            set to [expr {$flaw eq "to" ? [list [dict get $third dev] [dict get $third pub]]
                : [list [dict get $me dev] [dict get $me pub]]}]
            set context [list $NS_HT [expr {$flaw eq "context" ? [ht_sid] : $sid}]]
            set sealed [::xmpp::client::pte_seal::seal $context [clock microseconds] $text [list $to] \
                [dict get $other h] $NS_S1]
            ht_iq set t-$flaw [list j ticket -ns $NS_HT -sid $sid [list j #as-is $sealed]]
            ht_until {[ht_event <Failed>] ne ""}
            lappend out [dict get [ht_event <Failed>] -reason] [ht_bodies bob@example.com]
        }
        set out
    } -result {bad_ticket {} bad_ticket {}}

test history-transfer-receiver-refuses-a-malformed-record {a part whose records do not parse as length and bytes is refused} \
    {*}$ht_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc phone
        set sid [ht_received $other [list [dict create plain "99\nshort"]]]
        ht_until {[ht_event <Failed>] ne ""}
        list [ht_event <Failed>] [::tacky_historytransfer::Records "3\nabc2\nde"] \
            [catch {::tacky_historytransfer::Records "x\nabc"}] [catch {::tacky_historytransfer::Records "12345678901\n"}]
    } -result [list [list -id * -role receiver -reason bad_part] {abc de} 1 1] -match glob

test history-transfer-receiver-refuses-a-plain-http-part {a ticket naming a part by an http: URL is refused} \
    {*}$ht_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc phone
        set sid [ht_received $other [list [dict create plain [ht_record [ht_msg 1000000 bob@example.com x]] \
            url http://up.example.com/x.bin]]]
        ht_until {[ht_event <Failed>] ne ""}
        list [ht_event <Failed>] [ht_bodies bob@example.com]
    } -result [list [list -id * -role receiver -reason bad_ticket] {}] -match glob

test history-transfer-receiver-refuses-too-many-parts {a ticket naming more parts than the bound is refused} \
    {*}$ht_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc phone
        set rec [ht_record [ht_msg 1000000 bob@example.com x]]
        ht_with PARTS_MAX 1 {
            set sid [ht_received $other [list [dict create plain $rec] [dict create plain $rec]]]
            ht_until {[ht_event <Failed>] ne ""}
        }
        list [ht_event <Failed>] [ht_bodies bob@example.com]
    } -result [list [list -id * -role receiver -reason bad_ticket] {}] -match glob

test history-transfer-receiver-skips-what-the-user-deleted {a message of the ticket the user deleted here is not brought back} \
    {*}$ht_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc phone
        set store [list $::_client message messagestore]
        {*}$store store [list [ht_msg 1000000 bob@example.com "gone"]]
        {*}$store deleteRows bob@example.com [list [dict get [lindex [{*}$store rows bob@example.com] 0] id]]
        set sid [ht_received $other [list [dict create plain [ht_record [ht_msg 1000000 bob@example.com "gone"]]]]]
        ht_until {[ht_event <Done>] ne ""}
        list [ht_bodies bob@example.com] [dict get [ht_event <Done>] -count] [dict get [ht_event <Done>] -skipped]
    } -result {{} 0 1}

test history-transfer-adopted-message-from-the-archive-again-is-no-run {a message handed over, brought by the archive again and still unreadable here, is not counted in a run again} \
    {*}$ht_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc phone
        set store [list $::_client message messagestore]
        {*}$store absorbUnreadable bob@example.com \
            [dict create timestamp 1000000 server_id s1000000 origin_id o1000000 from_jid bob@example.com] not_for_us
        set sid [ht_received $other [list [dict create plain [ht_record [ht_msg 1000000 bob@example.com "secret one"]]]]]
        ht_until {[ht_event <Done>] ne ""}
        {*}$store absorbUnreadable bob@example.com \
            [dict create timestamp 1000000 server_id s1000000 origin_id o1000000 from_jid bob@example.com] not_for_us
        list [ht_bodies bob@example.com] [{*}$store runOf bob@example.com 1000000] [{*}$store unreadCount bob@example.com]
    } -result {{{secret one}} {} 0}

test history-transfer-key-changed-at-confirm {a key that is no longer the pinned one when the user confirms ends the transfer on either side, and the other device is told} \
    {*}$ht_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc phone
        set devs [lindex [$::_client omemo info vars Devs] 0]
        set sid [ht_sid]
        ht_requested $other $sid
        dict set $devs $acc 777 key [string repeat 00 32]
        $::_client historytransfer confirm -id $sid
        set sent [ht_event <Failed>]
        set cancel1 [xsearch [ht_written cancel] cancel -get @sid]
        set ::ht_events {}
        dict set $devs $acc 777 key [[dict get $other h] fingerprint]
        set sid2 [ht_asked $other]
        dict set $devs $acc 777 key [string repeat 00 32]
        $::_client historytransfer confirm -id $sid2
        list $sent [expr {$cancel1 eq $sid}] [ht_event <Failed>] [ht_written ticket]
    } -result [list [list -id * -role sender -reason key_changed] 1 [list -id * -role receiver -reason key_changed] {}] -match glob

test history-transfer-a-request-nobody-confirms-runs-out {a request nobody confirmed ends on either side when its time runs out, and the other device is told} \
    {*}$ht_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc phone
        ht_with CONFIRM_TTL_MS 20 {
            set sid [ht_sid]
            ht_requested $other $sid
            ht_until {[ht_event <Failed>] ne ""}
            set sent [ht_event <Failed>]
            set cancel1 [xsearch [ht_written cancel] cancel -get @sid]
            set ::ht_events {}
            set sid2 [ht_asked $other]
            ht_until {[ht_event <Failed>] ne ""}
        }
        list $sent [expr {$cancel1 eq $sid}] [ht_event <Failed>] [xsearch [ht_written cancel] cancel -get @sid]
    } -result [list [list -id * -role sender -reason expired] 1 [list -id * -role receiver -reason expired] *] -match glob

test history-transfer-a-confirmed-transfer-runs-out {a confirmed transfer that does not finish in its time ends, a part the host hands in late is ignored and no ticket goes} \
    {*}$ht_mem_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc phone
        $::_client message messagestore store [list [ht_msg 1000000 bob@example.com "secret one"]]
        set sid [ht_sid]
        ht_requested $other $sid
        ht_with TRANSFER_TTL_MS 20 {
            $::_client historytransfer confirm -id $sid
            ht_until {[ht_event <Failed>] ne ""}
        }
        $::_client historytransfer part_uploaded -id $sid -index 0
        update
        list [ht_event <Failed>] [xsearch [ht_written cancel] cancel -get @sid] [ht_written ticket]
    } -result [list [list -id * -role sender -reason expired] * {}] -match glob

# -- cancellation --------------------------------------------------------------

test history-transfer-sender-hears-a-cancel {the asking device's cancel ends the transfer on the asked one, which answers it; one from another device of ours changes nothing} \
    {*}$ht_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc phone
        set sid [ht_sid]
        ht_requested $other $sid
        ht_iq set c0 [list j cancel -ns $NS_HT -sid $sid] $acc/tablet
        set before [ht_event <Failed>]
        ht_iq set c1 [list j cancel -ns $NS_HT -sid $sid]
        list [xsearch [ht_answer c0] -get @type] $before [xsearch [ht_answer c1] -get @type] [ht_event <Failed>] \
            [catch {$::_client historytransfer confirm -id $sid}]
    } -result [list result {} result [list -id * -role sender -reason cancelled] 1] -match glob

test history-transfer-receiver-hears-a-cancel-while-it-fetches {the asked device's cancel while the parts come ends the transfer, and a part that arrives after it is not kept} \
    {*}$ht_mem_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc phone
        set sid [ht_received $other [list [dict create plain [ht_record [ht_msg 1000000 bob@example.com "secret one"]]]]]
        ht_until {[ht_event <Download>] ne ""}
        ht_iq set c1 [list j cancel -ns $NS_HT -sid $sid]
        set fh [open [file join $::ht_dir $sid-0.bin] rb]
        set ct [read $fh]
        close $fh
        $::_client historytransfer part_fetched -id $sid -index 0 -data $ct
        update
        list [ht_event <Failed>] [ht_bodies bob@example.com] [ht_event <Done>]
    } -result [list [list -id * -role receiver -reason cancelled] {} {}] -match glob

test history-transfer-receiver-cancels-before-the-answer {a cancel on the asking device before the other answered tells it, and its late <accepted/> is ignored} \
    {*}$ht_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc phone
        set sid [$::_client historytransfer request -jid $ht_peer]
        set req [ht_written request]
        $::_client historytransfer cancel -id $sid
        lassign [tacky::crypto::generate_keypair] priv pub
        ht_iq result [xsearch $req -get @id] [list j accepted -ns $NS_HT -sid $sid -device 777 -key [binary encode base64 $pub]]
        list [xsearch [ht_written cancel] cancel -get @sid] [xsearch [ht_written cancel] -get @to] [ht_written reveal] \
            [ht_event <Failed>] [ht_event <Accepted>]
    } -result [list * $ht_peer {} [list -id * -role receiver -reason cancelled] {}] -match glob

test history-transfer-receiver-cancels-while-it-waits-for-the-ticket {a cancel after the confirmation tells the other device, and a ticket after it is refused} \
    {*}$ht_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc phone
        set sid [ht_asked $other]
        $::_client historytransfer confirm -id $sid
        $::_client historytransfer cancel -id $sid
        ht_iq set t1 [list j ticket -ns $NS_HT -sid $sid [list j #as-is [ht_ticket $other $sid [list \
            [ht_msg 1000000 bob@example.com "secret one"]]]]]
        list [expr {[xsearch [ht_written cancel] cancel -get @sid] eq $sid}] [ht_event <Failed>] \
            [xsearch [ht_answer t1] error item-not-found -get tag] [ht_bodies bob@example.com]
    } -result [list 1 [list -id * -role receiver -reason cancelled] item-not-found {}] -match glob

test history-transfer-sender-cancels-while-it-uploads {a cancel on the asked device while a part goes up tells the other device, and the host's late answer sends no ticket} \
    {*}$ht_mem_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc phone
        $::_client message messagestore store [list [ht_msg 1000000 bob@example.com "secret one"]]
        set sid [ht_sid]
        ht_requested $other $sid
        $::_client historytransfer confirm -id $sid
        ht_until {[ht_event <Upload>] ne ""}
        $::_client historytransfer cancel -id $sid
        $::_client historytransfer part_uploaded -id $sid -index 0
        update
        list [expr {[xsearch [ht_written cancel] cancel -get @sid] eq $sid}] [ht_event <Failed>] [ht_written ticket]
    } -result [list 1 [list -id * -role sender -reason cancelled] {}] -match glob

test history-transfer-cancel-of-no-transfer-is-nothing {a cancel naming no transfer here sends nothing and says nothing} \
    {*}$ht_env -body {
        ::drafts_h::up $::_client $acc phone
        list [$::_client historytransfer cancel -id [ht_sid]] [ht_written cancel] $::ht_events
    } -result {{} {} {}}

test history-transfer-sender-ends-on-an-upload-that-fails {a part the account's upload service would not take ends the transfer and tells the other device, no ticket sent} \
    {*}$ht_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc phone
        $::_client message messagestore store [list [ht_msg 1000000 bob@example.com "secret one"]]
        set sid [ht_sid]
        ht_requested $other $sid
        set ::ht_upload_fails 1
        try {
            $::_client historytransfer confirm -id $sid
            ht_until {[ht_event <Failed>] ne ""}
        } finally { unset ::ht_upload_fails }
        list [ht_event <Failed>] [expr {[xsearch [ht_written cancel] cancel -get @sid] eq $sid}] [ht_written ticket]
    } -result [list [list -id * -role sender -reason upload] 1 {}] -match glob

test history-transfer-run-stands-where-what-it-counts-is {after some of a day's unreadable messages were handed over, the run that still counts the rest says how many and stands at the last of them, not after the messages that came; with none left it goes} \
    {*}$ht_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc phone
        set store [list $::_client message messagestore]
        # One day: an unreadable message early, then three more later.
        foreach ts {1000000 5000000 6000000 7000000} {
            {*}$store absorbUnreadable bob@example.com \
                [dict create timestamp $ts server_id s$ts origin_id o$ts from_jid bob@example.com] not_for_us
        }
        set before [dict get [{*}$store runOf bob@example.com 1000000] timestamp]
        set sid [ht_asked $other]
        $::_client historytransfer confirm -id $sid
        ht_iq set t1 [list j ticket -ns $NS_HT -sid $sid [list j #as-is [ht_ticket $other $sid [list \
            [ht_msg 5000000 bob@example.com "five"] [ht_msg 6000000 bob@example.com "six"] \
            [ht_msg 7000000 bob@example.com "seven"]]]]]
        ht_until {[ht_event <Done>] ne ""}
        set run [{*}$store runOf bob@example.com 1000000]
        set order [lmap m [{*}$store rows bob@example.com] { expr {[dict get $m body] eq "" ? "run" : [dict get $m body]} }]
        list [expr {$before >= 7000000}] [dict get $run timestamp] [dict get $run run not_for_us] \
            [dict get $run run first_ts] [dict get $run run last_ts] $order [{*}$store settleRuns]
    } -result {1 1000000 1 1000000 1000000 {run five six seven} {}}

test history-transfer-settle-runs-moves-a-stale-run {settleRuns puts a run an earlier build left at its old stamp back at the last message it counts, with its counts read again, and names the chat; a run already in place is left} \
    {*}$ht_env -body {
        set store [list $::_client message messagestore]
        foreach ts {1000000 2000000} {
            {*}$store absorbUnreadable bob@example.com \
                [dict create timestamp $ts server_id s$ts origin_id o$ts from_jid bob@example.com] not_for_us
        }
        {*}$store absorbUnreadable carol@example.com \
            [dict create timestamp 3000000 server_id s3 origin_id o3 from_jid carol@example.com] crypto
        # What an earlier build left: one counted message taken out, the
        # run at its old stamp, after a message that came since.
        set db [ht_db]
        set a [ht_account]
        $db eval {DELETE FROM chat_unreadable_msg WHERE account_id=$a AND chat_jid='bob@example.com' AND timestamp=2000000}
        {*}$store store [list [ht_msg 2500000 bob@example.com "came later"]]
        $db eval {UPDATE chat_message SET timestamp=9000000 WHERE account_id=$a AND chat_jid='bob@example.com' AND unreadable='run'}
        set moved [{*}$store settleRuns]
        set run [{*}$store runOf bob@example.com 1000000]
        list $moved [dict get $run timestamp] [dict get $run run not_for_us] [dict get $run run last_ts] \
            [dict get [{*}$store runOf carol@example.com 3000000] timestamp] [{*}$store settleRuns]
    } -result {bob@example.com 1000000 1 1000000 3000000 {}}
