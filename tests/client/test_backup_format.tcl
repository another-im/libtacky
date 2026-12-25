package require tcltest
namespace import ::tcltest::*
package require tacky::driver
package require tacky::xmpp::client

# The sealed backup's Argon2id at the least argon2 derives with (8 KiB, one
# pass) rather than the shipped 64 MiB and three (134 ms a derivation in
# the debug build the suites load, against about 1 ms): what is tested here is the
# format and its refusals, not the cost of a guess. The keyring's slots get
# the same from tests/run.tcl (TACKY_TEST_ARGON2). A file records its
# parameters and import derives with those, so nothing else changes.
set bf_shipped_argon2 $::tacky_backup::Argon2
set ::tacky_backup::Argon2 {m 8 t 1 p 1}

# The portable backup's format (tacky/xmpp/modules/backup.tcl), from the
# outside: what a plain export is, what a sealed one is and refuses, the
# documents this build does not read and why, a document another program
# wrote sloppily, and every facet of a stored row through an export and back.
# Every refusal leaves the target as it was. The cases mirror what
# tacky-storage's pie.rs and tests/portable_*.rs pinned before the move to
# Tcl; the module-level flow (when storage lets a backup run, the handle it
# closes and reopens) is test_storage_backup.tcl's.

set bf_NS_AIM https://ns.another.im/pie/0
set bf_NS_PIE urn:xmpp:pie:0
set bf_NS_BOOKMARKS urn:xmpp:bookmarks:1
set bf_NS_NICK http://jabber.org/protocol/nick

proc bf_dirs {} {
    set root [file tempdir tacky-backup-format]
    set cfg [file join $root cfg]
    set data [file join $root data]
    file mkdir $cfg $data
    return [list $root $cfg $data]
}

# An empty place to restore into: {accountsPath accountDir}.
proc bf_fresh {root tag} {
    set new [file join $root $tag]
    file mkdir [file join $new cfg]
    return [list [file join $new cfg accounts.db] [file join $new data]]
}

proc bf_is_fresh {target} {
    lassign $target accounts data
    expr {![file exists $accounts] && ![file exists $data] && ![file exists $accounts.keys]}
}

proc bf_read {path} {
    set f [open $path rb]
    try { return [read $f] } finally { close $f }
}

proc bf_write {path bytes} {
    set f [open $path wb]
    try { puts -nonewline $f $bytes } finally { close $f }
}

proc bf_write_text {path text} {
    bf_write $path [encoding convertto utf-8 $text]
}

proc bf_utf8 {s} { encoding convertto utf-8 $s }

# The restored installation's DEK, from its new keyring.
proc bf_restored_key {target secret} {
    lassign $target accounts data
    dict get [::tacky::core::keyring::unwrap $accounts.keys $secret] dek
}

# Run `script` with `db` the sqlite3 command of the store at `path`.
proc bf_with_db {path dek script} {
    set opts [expr {$dek eq "" ? {} : [list -rawkey $dek]}]
    set s [tacky_store %AUTO% -path $path {*}$opts]
    try {
        set db [$s db]
        uplevel 1 [list set db $db]
        uplevel 1 $script
    } finally {
        $s destroy
    }
}

# A genuinely binary key, as a store from before OTR's removal holds one
# (backup-format-old-otr-rows-stay-behind).
set bf_otrKey [binary format c* {0 1 2 3 127 -128 -56 -2 -1 10 13 0}]

# A populated installation: two accounts, one with a store holding a little
# of everything. Returns the files dict an export takes.
proc bf_installation {cfg data} {
    global bf_otrKey bf_NS_BOOKMARKS bf_NS_NICK
    set accounts [file join $cfg accounts.db]
    set s [tacky_store %AUTO% -path $accounts]
    set foo [$s account_id foo@example.com]
    set bar [$s account_id bar@example.org]
    $s commit [list \
        [::tacky::core::storage::op_account_settings $foo -resource laptop -enabled 1 \
            -password "s3cret & <odd>" -host xmpp.example.com -port 5223 -tls direct \
            -user_agent_id ua-1 -fast_token tok -fast_token_mechanism HT-SHA-256-NONE] \
        [::tacky::core::storage::op_account_settings $bar -enabled 0 -password pw2 \
            -websocket_url wss://example.org/ws] \
        [::tacky::core::storage::op_app_put setting notify_floor [bf_utf8 2]]]
    $s destroy

    set acctPath [file join $data foo@example.com.aps]
    set s [tacky_store %AUTO% -path $acctPath]
    set a [$s account_id foo@example.com]
    set db [$s db]
    $db eval {INSERT INTO roster_meta(account_id, version) VALUES ($a, 'v9')}
    $db eval {INSERT INTO roster(account_id, bare_jid, name, subscription, ask, groups, approved)
        VALUES ($a, 'romeo@montague.net', 'Romeo', 'both', NULL, 'Friends
Verona', 1)}
    $db eval {INSERT INTO roster(account_id, bare_jid, name, subscription, ask, groups, approved)
        VALUES ($a, 'nurse@capulet.com', NULL, 'to', 'subscribe', '', 0)}
    set bm [bf_utf8 "jid play@rooms.example.com name {The Play's the Thing} autojoin 1 nick Juliet password {} extensions {tag extensions body {} tail {} children {{tag state body {} tail {} children {} ns urn:example:state attrs {v 1}}} ns urn:xmpp:bookmarks:1 attrs {}}"]
    set nick [bf_utf8 Jules]
    set axolotl [bf_utf8 "<list xmlns='eu.siacs.conversations.axolotl'/>"]
    set blob [binary format c* {0 1 2 -1}]
    set romy [bf_utf8 Romy]
    $db eval {INSERT INTO pep_items(account_id, publisher, node, item_id, payload, at) VALUES
        ($a, 'foo@example.com', $bf_NS_BOOKMARKS, 'play@rooms.example.com', @bm, 1),
        ($a, 'foo@example.com', $bf_NS_NICK, 'current', @nick, 1),
        ($a, 'foo@example.com', 'eu.siacs.conversations.axolotl.devicelist', 'current', @axolotl, 1),
        ($a, 'foo@example.com', 'urn:example:blob', 'x', @blob, 7),
        ($a, 'romeo@montague.net', $bf_NS_NICK, 'current', @romy, 1)}
    foreach {module key value} {
        omemo ratchet IDENTITY
        omemo own {device 1}
        omemo session/legacy/romeo@montague.net/1 SESSION
        omemo device/romeo@montague.net/1 TRUST
        omemo pending/romeo@montague.net/2 untrusted
        setting chatlist_pinned romeo@montague.net
        roster preauth {tok 1}
        push targets device-bound
        caps abc cache
    } {
        set v [bf_utf8 $value]
        $db eval {INSERT INTO module_state(account_id, module, key, value) VALUES ($a, $module, $key, @v)}
    }
    $db eval {INSERT INTO otr_key(account_id, dsa_private, created_ts) VALUES ($a, @bf_otrKey, 1700000000000)}
    $db eval {INSERT INTO otr_fingerprint(account_id, peer_bare, fingerprint, trust, first_seen_ts, last_seen_ts) VALUES
        ($a, 'romeo@montague.net', '0123456789ABCDEF0123456789ABCDEF01234567', 'verified', 1700000001000, 1700000002000),
        ($a, 'nurse@capulet.com', 'FEDCBA9876543210FEDCBA9876543210FEDCBA98', 'untrusted', 1700000003000, 1700000003000)}
    # (ts, chat, from, resource, body, server_id, own_id, origin_id, raw_xml, encryption, remote_status, server_status)
    foreach {ts chat from res body sid own oid raw enc remote status} [list \
        1000000 romeo@montague.net romeo@montague.net orchard "Call me but love" srv-1 "" o-1 \
            "<message xmlns='jabber:client' from='romeo@montague.net/orchard' type='chat' id='r1'><body>Call me but love</body><origin-id xmlns='urn:xmpp:sid:0' id='o-1'/></message>" omemo none "" \
        2000000 romeo@montague.net foo@example.com "" "What man art thou" srv-2 own-2 own-2 "" "" read "" \
        3000000 romeo@montague.net foo@example.com "" "still pending" "" own-3 own-3 \
            "<message type='chat' to='romeo@montague.net' id='own-3'><body>still pending</body></message>" "" none pending \
        4000000 play@rooms.example.com?join play@rooms.example.com/Romeo "" "O speak again" room-4 "" "" \
            "<message xmlns='jabber:client' from='play@rooms.example.com/Romeo' type='groupchat'><body>O speak again</body></message>" "" none ""] {
        $db eval {INSERT INTO chat_message(account_id, chat_jid, timestamp, from_jid, from_resource, body, server_id, own_id, origin_id, raw_xml, encryption, remote_status, server_status)
            VALUES ($a, $chat, $ts, $from, $res, $body, $sid, $own, $oid, $raw, $enc, $remote, $status)}
    }
    $db eval {UPDATE chat_message SET thread = 'room-2', thread_parent = 'room-1' WHERE server_id = 'room-4'}
    $db eval {INSERT INTO chat_message(account_id, chat_jid, timestamp, kind) VALUES ($a, 'romeo@montague.net', 2500000, 'hole')}
    $db eval {INSERT INTO chat_message(account_id, chat_jid, timestamp, from_jid, call)
        VALUES ($a, 'romeo@montague.net', 5000000, 'foo@example.com', 'state ended direction out duration_ms 61000 video 0 sid s1 reason {}')}
    $db eval {INSERT INTO chat_message(account_id, chat_jid, timestamp, from_jid, body, server_id, attachments, media, forward)
        VALUES ($a, 'romeo@montague.net', 6000000, 'romeo@montague.net', 'a picture', 'srv-6',
                '{url https://x/y.png type image name y.png}', 'image', 'name Mercutio from mercutio@montague.net date 1700000000 peer {} id {}')}
    $db eval {INSERT INTO message_reaction(account_id, chat_jid, target_id, sender_id, sender_label, is_own, emojis, ts, seal)
        VALUES ($a, 'romeo@montague.net', 'srv-1', 'foo@example.com', '', 1, '❤️ 👍', 1234, 'foo@example.com')}
    $db eval {INSERT INTO chat_own_read(account_id, chat_jid, read_ts, read_id) VALUES ($a, 'romeo@montague.net', 4000000, 'srv-2')}
    $db eval {INSERT INTO chat_notify(account_id, chat_jid, muted, mentions) VALUES ($a, 'play@rooms.example.com?join', 1, 1)}
    $s destroy
    return [dict create accounts.db $accounts foo@example.com.aps $acctPath]
}

# A one-account plaintext installation with a password: the files dict.
proc bf_small_installation {root password} {
    set cfg [file join $root live cfg]
    set data [file join $root live data]
    file mkdir $cfg $data
    set accounts [file join $cfg accounts.db]
    set s [tacky_store %AUTO% -path $accounts]
    set a [$s account_id juliet@capulet.lit]
    $s commit [list [::tacky::core::storage::op_account_settings $a -enabled 1 -password $password]]
    $s destroy
    set acct [file join $data juliet@capulet.lit.aps]
    set s [tacky_store %AUTO% -path $acct]
    $s account_id juliet@capulet.lit
    $s destroy
    return [dict create accounts.db $accounts juliet@capulet.lit.aps $acct]
}

# A sealed export of a one-account installation under `correct horse`.
proc bf_sealed {root} {
    set files [bf_small_installation $root pw]
    set out [file join $root me.aimbak]
    tacky_backup export $out "correct horse" $files
    return [bf_read $out]
}

# `bytes` with `regsub` applied to the JSON header on line 2.
proc bf_with_header {bytes pattern replacement} {
    set first [string first "\n" $bytes]
    set second [string first "\n" $bytes [expr {$first + 1}]]
    set header [string range $bytes [expr {$first + 1}] [expr {$second - 1}]]
    set n [regsub -- $pattern $header $replacement header]
    if {$n != 1} { error "header edit `$pattern` matched $n times in $header" }
    return "[string range $bytes 0 $first]$header[string range $bytes $second end]"
}

# Where the first chunk of a sealed file starts: after line 2.
proc bf_payload_start {bytes} {
    set first [string first "\n" $bytes]
    expr {[string first "\n" $bytes [expr {$first + 1}]] + 1}
}

proc bf_doc {users} {
    return "<?xml version='1.0' encoding='UTF-8'?>\n<server-data xmlns='urn:xmpp:pie:0'>$users</server-data>\n"
}

# The error message and -errorcode of a script that must fail: {NAME msg}.
proc bf_refusal {script} {
    if {![catch {uplevel 1 $script} err opts]} { error "did not fail: $script" }
    list [lindex [dict get $opts -errorcode] end] $err
}

# The users of a plain document as parsed nodes: jid -> the list of the
# <user/>'s children, each parsed whole (documents here are small), plus
# "installation" -> the <installation/> node and "password:<jid>".
proc bf_parse_users {text} {
    set ::bf_parsed [dict create]
    set ::bf_host ""
    ::tacky_backup::Walk $text bf_parse_mode bf_parse_node
    return $::bf_parsed
}
proc bf_parse_mode {path ns local} {
    switch -- [llength $path] {
        1 { return descend }
        2 { if {$local eq "installation"} { return capture }; return descend }
        3 { return descend }
        4 { return capture }
    }
    return skip
}
proc bf_parse_node {path event {node ""}} {
    set depth [llength $path]
    switch -- $event {
        start {
            if {$depth == 2} { set ::bf_host [::tacky_backup::Attr $node jid] }
            if {$depth == 3} {
                set ::bf_user "[::tacky_backup::Attr $node name]@$::bf_host"
                dict set ::bf_parsed $::bf_user {}
                dict set ::bf_parsed password:$::bf_user [::tacky_backup::Attr $node password]
            }
        }
        node {
            if {$depth == 2} { dict set ::bf_parsed installation $node }
            if {$depth == 4} { dict lappend ::bf_parsed $::bf_user $node }
        }
    }
}
proc bf_child {nodes ns tag} {
    foreach n $nodes { if {[::tacky_backup::Is $n $ns $tag]} { return $n } }
    return ""
}
proc bf_children {nodes ns tag} {
    lmap n $nodes { if {![::tacky_backup::Is $n $ns $tag]} continue; set n }
}

# -- the codecs ----------------------------------------------------------------

test backup-format-stamp-codec {the stamp codec round-trips and reads the specification's forms} -body {
    set out {}
    lappend out [::tacky_backup::Stamp 0]
    lappend out [::tacky_backup::Stamp 1790164800123456]
    lappend out [::tacky_backup::ParseStamp 2026-09-23T12:00:00.123456Z]
    lappend out [::tacky_backup::ParseStamp 2026-09-23T12:00:00Z]
    lappend out [::tacky_backup::ParseStamp 2026-09-23T14:00:00+02:00]
    lappend out [::tacky_backup::ParseStamp 2026-09-23T12:00:00.5Z]
    lappend out [::tacky_backup::Stamp [::tacky_backup::ParseStamp 1469-07-21T00:32:29Z]]
    lappend out [::tacky_backup::ParseStamp yesterday] [::tacky_backup::ParseStamp 2026-13-01T00:00:00Z]
    lappend out [::tacky_backup::ParseStamp "2026-09-23T12:00:00.Z"]
    set rt {}
    foreach us {-1 1 951782400000000 4102444800000000 253402300799999999} {
        lappend rt [expr {[::tacky_backup::ParseStamp [::tacky_backup::Stamp $us]] == $us}]
    }
    lappend out $rt
} -result [list 1970-01-01T00:00:00.000000Z 2026-09-23T12:00:00.123456Z 1790164800123456 \
    1790164800000000 1790164800000000 1790164800500000 1469-07-21T00:32:29.000000Z {} {} {} {1 1 1 1 1}]

# -- the plain document -------------------------------------------------------

test backup-format-plain-export-is-xep-0227 \
    {a plain export is a XEP-0227 document a stranger can read: roster, PEP nodes, the archive with our facets beside it, and nothing of this device} \
    -setup {
        lassign [bf_dirs] root cfg data
        set files [bf_installation $cfg $data]
        set out [file join $root me.xml]
    } -cleanup {
        file delete -force $root
    } -body {
        global bf_NS_AIM bf_NS_BOOKMARKS bf_NS_NICK
        set results {}
        set summary [tacky_backup export $out "" $files -format plain -generator libtacky/test]
        lappend results accounts=[dict get $summary accounts]
        lappend results entries=[lmap e [dict get $summary entries] {dict get $e name}]
        lappend results bytes>500=[expr {[dict get $summary bytes] > 500}]
        lappend results mode=[format %o [expr {[file attributes $out -permissions] & 0o777}]]
        set text [encoding convertfrom utf-8 [bf_read $out]]
        lappend results head=[string match "<?xml version='1.0' encoding='UTF-8'?>\n<server-data xmlns='urn:xmpp:pie:0'>\n*" $text]
        set users [bf_parse_users $text]
        lappend results users=[lsort [lmap k [dict keys $users] {if {[string match *:* $k] || $k eq "installation"} continue; set k}]]
        lappend results password=[dict get $users password:foo@example.com]
        set foo [dict get $users foo@example.com]
        set roster [bf_child $foo jabber:iq:roster query]
        lappend results ver=[::tacky_backup::Attr $roster ver]
        set romeo [lindex [lmap i [dict get $roster children] {
            if {[::tacky_backup::Attr $i jid] ne "romeo@montague.net"} continue; set i}] 0]
        lappend results romeo=[::tacky_backup::Attr $romeo subscription] [::tacky_backup::Attr $romeo approved] \
            [lmap g [dict get $romeo children] {::tacky_backup::Text $g}]
        set owner [bf_child $foo http://jabber.org/protocol/pubsub#owner pubsub]
        lappend results configured=[lmap c [dict get $owner children] {::tacky_backup::Attr $c node}]
        set items [bf_child $foo http://jabber.org/protocol/pubsub pubsub]
        set bmItems [lindex [lmap i [dict get $items children] {
            if {[::tacky_backup::Attr $i node] ne $bf_NS_BOOKMARKS} continue; set i}] 0]
        set bm [lindex [dict get $bmItems children] 0]
        set conf [lindex [dict get $bm children] 0]
        lappend results bookmark=[::tacky_backup::Attr $bm id] [::tacky_backup::Is $conf $bf_NS_BOOKMARKS conference] \
            [::tacky_backup::Attr $conf name] [::tacky_backup::Attr $conf autojoin] \
            [::tacky_backup::Text [::tacky_backup::Child $conf $bf_NS_BOOKMARKS nick]] \
            [expr {[::tacky_backup::Child [::tacky_backup::Child $conf $bf_NS_BOOKMARKS extensions] urn:example:state state] ne ""}]
        set nickItems [lindex [lmap i [dict get $items children] {
            if {[::tacky_backup::Attr $i node] ne $bf_NS_NICK} continue; set i}] 0]
        lappend results nick=[::tacky_backup::Text [lindex [dict get [lindex [dict get $nickItems children] 0] children] 0]]
        lappend results device-state=[string match *axolotl* $text] [string match *Romy* $text] \
            [string match *IDENTITY* $text] [string match *HT-SHA-256* $text] [string match *ua-1* $text] \
            [string match *device-bound* $text] [string match "*>cache<*" $text]
        set client [bf_child $foo $bf_NS_AIM client]
        set opaque [::tacky_backup::Child $client $bf_NS_AIM pep-item]
        lappend results opaque=[::tacky_backup::Attr $opaque node] \
            [binary encode hex [binary decode base64 [::tacky_backup::Text $opaque]]]
        set archive [bf_child $foo urn:xmpp:pie:0#mam archive]
        set res [::tacky_backup::Children $archive urn:xmpp:mam:2 result]
        lappend results ids=[lmap r $res {::tacky_backup::Attr $r id}]
        set addressed 1
        foreach r $res {
            set fwd [::tacky_backup::Child $r urn:xmpp:forward:0 forwarded]
            set m [::tacky_backup::Child $fwd jabber:client message]
            if {![string match *Z [::tacky_backup::Attr [::tacky_backup::Child $fwd urn:xmpp:delay delay] stamp]]
                    || ![::tacky_backup::HasAttr $m from] || ![::tacky_backup::HasAttr $m to]} { set addressed 0 }
        }
        lappend results addressed=$addressed
        set first [::tacky_backup::Child [::tacky_backup::Child [lindex $res 0] urn:xmpp:forward:0 forwarded] jabber:client message]
        lappend results first=[::tacky_backup::Attr $first from] [::tacky_backup::Attr $first to] \
            [::tacky_backup::Attr [::tacky_backup::Child $first urn:xmpp:sid:0 stanza-id] by] \
            [::tacky_backup::Attr [::tacky_backup::Child [::tacky_backup::Child [lindex $res 0] urn:xmpp:forward:0 forwarded] urn:xmpp:delay delay] stamp]
        set second [::tacky_backup::Child [::tacky_backup::Child [lindex $res 1] urn:xmpp:forward:0 forwarded] jabber:client message]
        lappend results second=[::tacky_backup::Attr $second from] [::tacky_backup::Attr $second to] \
            [::tacky_backup::Text [::tacky_backup::Child $second jabber:client body]] \
            [::tacky_backup::Attr [::tacky_backup::Child [lindex $res 1] $bf_NS_AIM row] remote-status]
        set room [::tacky_backup::Child [::tacky_backup::Child [lindex $res 3] urn:xmpp:forward:0 forwarded] jabber:client message]
        set roomRow [::tacky_backup::Child [lindex $res 3] $bf_NS_AIM row]
        lappend results room=[::tacky_backup::Attr $room type] [::tacky_backup::Attr $room to] \
            [::tacky_backup::Attr $roomRow chat] [::tacky_backup::Attr $roomRow thread] [::tacky_backup::Attr $roomRow thread-parent] \
            [::tacky_backup::HasAttr [::tacky_backup::Child [lindex $res 0] $bf_NS_AIM row] thread]
        lappend results holes=[llength [::tacky_backup::Children $archive $bf_NS_AIM hole]]
        lappend results call=[string match "*duration_ms 61000*" [::tacky_backup::Text [::tacky_backup::Child $archive $bf_NS_AIM call]]]
        lappend results forward=[string match *Mercutio* [::tacky_backup::Text [::tacky_backup::Child [::tacky_backup::Child [lindex $res 4] $bf_NS_AIM row] $bf_NS_AIM forward]]]
        lappend results kept=[lmap m [::tacky_backup::Children $client $bf_NS_AIM module-state] {
            list [::tacky_backup::Attr $m module] [::tacky_backup::Attr $m key]}]
        set inst [dict get $users installation]
        lappend results generator=[::tacky_backup::Attr $inst generator] \
            [expr {[::tacky_backup::ParseStamp [::tacky_backup::Attr $inst created]] ne ""}] \
            [::tacky_backup::Attr [lindex [dict get $inst children] 0] key]
        set bare [file join $root nopw.xml]
        tacky_backup export $bare "" $files -format plain -passwords 0
        lappend results nopw=[string match *s3cret* [bf_read $bare]]
        set h [tacky_backup inspect $out]
        lappend results inspect=[dict get $h version] [dict get $h entries] [dict get $h encrypted] \
            [dict get $h format] [expr {[dict get $h created] > 1700000000}]
        set results
    } -result [list \
        {accounts=foo@example.com bar@example.org} \
        {entries=accounts.db foo@example.com.aps bar@example.org.aps} \
        bytes>500=1 mode=600 head=1 \
        {users=bar@example.org foo@example.com} \
        {password=s3cret & <odd>} ver=v9 romeo=both true {Friends Verona} \
        {configured=http://jabber.org/protocol/nick urn:xmpp:bookmarks:1} \
        bookmark=play@rooms.example.com 1 {The Play's the Thing} true Juliet 1 \
        nick=Jules device-state=0 0 0 0 0 0 0 \
        opaque=urn:example:blob 000102ff \
        {ids=srv-1 srv-2 own-3 room-4 srv-6} addressed=1 \
        first=romeo@montague.net/orchard foo@example.com foo@example.com 1970-01-01T00:00:01.000000Z \
        second=foo@example.com romeo@montague.net {What man art thou} read \
        room=groupchat play@rooms.example.com play@rooms.example.com?join room-2 room-1 0 \
        holes=1 call=1 forward=1 \
        {kept={omemo device/romeo@montague.net/1} {omemo pending/romeo@montague.net/2} {roster preauth} {setting chatlist_pinned}} \
        generator=libtacky/test 1 notify_floor nopw=0 inspect=0 2 0 pie 1]

test backup-format-old-otr-rows-stay-behind \
    {a store from before OTR's removal keeps its OTR key and fingerprints out of a plain document with credentials and out of a sealed one} \
    -setup {
        lassign [bf_dirs] root cfg data
        set files [bf_installation $cfg $data]
    } -cleanup {
        file delete -force $root
    } -body {
        global bf_otrKey
        set results {}
        set plain [file join $root me.xml]
        tacky_backup export $plain "" $files -format plain
        set text [bf_read $plain]
        lappend results plain=[string match *otr-* $text] \
            [string match "*[binary encode base64 $bf_otrKey]*" $text]

        set sealed [file join $root all.aimbak]
        tacky_backup export $sealed "correct horse" $files
        set target [bf_fresh $root new-all]
        tacky_backup import $sealed "correct horse" {*}$target [list [dict create kind passphrase secret "new pw"]]
        set dek [bf_restored_key $target [dict create kind passphrase secret "new pw"]]
        bf_with_db [file join [lindex $target 1] foo@example.com.aps] $dek {
            lappend results sealed=[$db onecolumn {SELECT count(*) FROM otr_key}] \
                [$db onecolumn {SELECT count(*) FROM otr_fingerprint}]
        }
        set results
    } -result {plain=0 0 sealed=0 0}

test backup-format-restores-as-a-new-device \
    {a document restores onto a fresh install as a new device: every table back, the device's own state (resume, FAST, OMEMO identity, push, caches) absent, and a second export of the restored install is the same document} \
    -setup {
        lassign [bf_dirs] root cfg data
        set files [bf_installation $cfg $data]
        set out [file join $root me.xml]
        tacky_backup export $out "" $files -format plain -generator libtacky/test
    } -cleanup {
        file delete -force $root
    } -body {
        global bf_NS_BOOKMARKS bf_NS_NICK
        set results {}
        set target [bf_fresh $root new]
        lassign $target accounts dataDir
        set summary [tacky_backup import $out "ignored for a plain file" {*}$target \
            [list [dict create kind passphrase secret "new pw"] [dict create kind pin secret 482913]]]
        lappend results accounts=[dict get $summary accounts]
        lappend results staging-gone=[expr {![file exists [file join [file dirname $accounts] .aimbak-import]]}]
        set info [::tacky::core::keyring::info $accounts.keys]
        lappend results slots=[dict get $info slots]
        set dek [bf_restored_key $target [dict create kind pin secret 482913]]
        bf_with_db $accounts $dek {
            lappend results foo=[$db eval {SELECT password, resource, enabled, host, port, tls, user_agent_id IS NULL, fast_token IS NULL FROM accounts WHERE bare_jid = 'foo@example.com'}]
            lappend results bar=[$db eval {SELECT enabled, websocket_url FROM accounts WHERE bare_jid = 'bar@example.org'}]
            lappend results app=[encoding convertfrom utf-8 [$db onecolumn {SELECT value FROM app_state WHERE module = 'setting' AND key = 'notify_floor'}]]
        }
        set acct [file join $dataDir foo@example.com.aps]
        lappend results acct=[file exists $acct] bar-acct=[file exists [file join $dataDir bar@example.org.aps]]
        bf_with_db $acct $dek {
            set a [$db onecolumn {SELECT id FROM accounts WHERE bare_jid = 'foo@example.com'}]
            lappend results roster-version=[$db onecolumn {SELECT count(*) FROM roster_meta WHERE account_id = $a AND version IS NOT NULL}]
            lappend results roster=[$db eval {SELECT bare_jid, name, subscription, ask, groups, approved FROM roster WHERE account_id = $a ORDER BY bare_jid}]
            set bm [encoding convertfrom utf-8 [$db onecolumn {SELECT payload FROM pep_items WHERE account_id = $a AND node = $bf_NS_BOOKMARKS}]]
            lappend results bookmark=[dict get $bm jid] [dict get $bm name] [dict get $bm autojoin] [dict get $bm nick] \
                [dict get [dict get $bm extensions] tag] [string match *urn:example:state* [dict get [dict get $bm extensions] children]]
            lappend results nick=[encoding convertfrom utf-8 [$db onecolumn {SELECT payload FROM pep_items WHERE account_id = $a AND node = $bf_NS_NICK AND publisher = 'foo@example.com'}]]
            lappend results blob=[binary encode hex [$db onecolumn {SELECT payload FROM pep_items WHERE account_id = $a AND node = 'urn:example:blob'}]]
            lappend results axolotl=[$db onecolumn {SELECT count(*) FROM pep_items WHERE node LIKE 'eu.siacs%'}]
            lappend results romy=[$db onecolumn {SELECT count(*) FROM pep_items WHERE publisher = 'romeo@montague.net'}]
            lappend results modules=[lmap {m k} [$db eval {SELECT module, key FROM module_state WHERE account_id = $a ORDER BY module, key}] {list $m $k}]
            lappend results trust=[encoding convertfrom utf-8 [$db onecolumn {SELECT value FROM module_state WHERE module = 'omemo' AND key = 'device/romeo@montague.net/1'}]]
            lappend results rows=[$db onecolumn {SELECT count(*) FROM chat_message}]
            lappend results hole=[$db onecolumn {SELECT count(*) FROM chat_message WHERE kind = 'hole' AND timestamp = 2500000}]
            lappend results call=[$db onecolumn {SELECT call FROM chat_message WHERE timestamp = 5000000}]
            lappend results statuses=[$db onecolumn {SELECT server_status FROM chat_message WHERE own_id = 'own-3'}] \
                [$db onecolumn {SELECT remote_status FROM chat_message WHERE own_id = 'own-2'}] \
                [$db onecolumn {SELECT encryption FROM chat_message WHERE server_id = 'srv-1'}] \
                [$db onecolumn {SELECT from_resource FROM chat_message WHERE server_id = 'srv-1'}]
            lappend results room=[$db eval {SELECT chat_jid, from_jid, thread, thread_parent FROM chat_message WHERE server_id = 'room-4'}]
            lappend results thread1=[$db onecolumn {SELECT thread FROM chat_message WHERE server_id = 'srv-1'}]
            lappend results attachments=[$db onecolumn {SELECT attachments FROM chat_message WHERE server_id = 'srv-6'}]
            lappend results forward=[string match *Mercutio* [$db onecolumn {SELECT forward FROM chat_message WHERE server_id = 'srv-6'}]]
            lappend results raw=[string match *origin-id* [$db onecolumn {SELECT raw_xml FROM chat_message WHERE server_id = 'srv-1'}]]
            lappend results reaction=[$db eval {SELECT emojis, seal FROM message_reaction WHERE target_id = 'srv-1'}]
            lappend results read=[$db onecolumn {SELECT read_ts FROM chat_own_read WHERE chat_jid = 'romeo@montague.net'}]
            lappend results muted=[$db onecolumn {SELECT muted FROM chat_notify WHERE chat_jid = 'play@rooms.example.com?join'}]
        }
        set again [file join $root again.xml]
        tacky_backup export $again "" [dict create accounts.db $accounts foo@example.com.aps $acct] \
            -format plain -generator libtacky/test -rawkey $dek
        set strip [list {text} {
            join [lmap l [split $text \n] {
                if {[string match "*<installation*" $l]} continue
                string map {" ver='v9'" ""} $l
            }] \n
        }]
        lappend results again=[expr {[apply $strip [bf_read $again]] eq [apply $strip [bf_read $out]]}]
        set results
    } -result [list \
        {accounts=foo@example.com bar@example.org} staging-gone=1 {slots=passphrase pin} \
        {foo={s3cret & <odd>} laptop 1 xmpp.example.com 5223 direct 1 1} \
        {bar=0 wss://example.org/ws} app=2 acct=1 bar-acct=1 \
        roster-version=0 \
        "roster=nurse@capulet.com {} to subscribe {} 0 romeo@montague.net Romeo both {} {Friends\nVerona} 1" \
        bookmark=play@rooms.example.com {The Play's the Thing} 1 Juliet extensions 1 \
        nick=Jules blob=000102ff axolotl=0 romy=0 \
        {modules={omemo device/romeo@montague.net/1} {omemo pending/romeo@montague.net/2} {roster preauth} {setting chatlist_pinned}} \
        trust=TRUST rows=7 hole=1 \
        {call=state ended direction out duration_ms 61000 video 0 sid s1 reason {}} \
        statuses=pending read omemo orchard \
        {room=play@rooms.example.com?join play@rooms.example.com/Romeo room-2 room-1} thread1= \
        {attachments={url https://x/y.png type image name y.png}} forward=1 raw=1 \
        {reaction={❤️ 👍} foo@example.com} read=4000000 muted=1 again=1]

test backup-format-the-sync-store-travels-to-go-up-again \
    {the sync store's buckets (drafts, pins, workspaces since 1.3) are in the document without what the device read of the node, a secret chat's entry left out, and restore as entries written here and not yet published (u 1, the bucket dirty, nothing seen), so the new device sends them up; the store's head and clock stay behind} \
    -setup {
        lassign [bf_dirs] root cfg data
        set files [bf_small_installation $root pw]
        set s [tacky_store %AUTO% -path [dict get $files juliet@capulet.lit.aps]]
        set a [$s account_id juliet@capulet.lit]
        set db [$s db]
        set entries [dict create \
            "shared\x00draft/romeo@montague.net" [dict create value {{"text":"hi"}} ts 100 dev 5 del 0 u 0] \
            "shared\x00pins/romeo@montague.net/orchard" [dict create value {[]} ts 101 dev 5 del 0 u 0] \
            "shared\x00workspaces" [dict create value "" ts 102 dev 5 del 1 u 0]]
        foreach {m k v} [list sync b:b07 [dict create entries $entries gc 7 seen abc dirty 0] \
                sync state {head {} head_dirty 0 hlc 5} otr chats romeo@montague.net/orchard] {
            set v [bf_utf8 $v]
            $db eval {INSERT INTO module_state(account_id, module, key, value) VALUES ($a, $m, $k, @v)}
        }
        $s destroy
        set out [file join $root me.xml]
        tacky_backup export $out "" $files -format plain -generator libtacky/test
    } -cleanup {
        file delete -force $root
    } -body {
        set target [bf_fresh $root new]
        lassign $target accounts dataDir
        tacky_backup import $out "ignored for a plain file" {*}$target \
            [list [dict create kind passphrase secret "new pw"]]
        set dek [bf_restored_key $target [dict create kind passphrase secret "new pw"]]
        bf_with_db [file join $dataDir juliet@capulet.lit.aps] $dek {
            set rows [$db eval {SELECT key FROM module_state WHERE module = 'sync' ORDER BY key}]
            set b [encoding convertfrom utf-8 [$db onecolumn {SELECT value FROM module_state
                WHERE module = 'sync' AND key = 'b:b07'}]]
        }
        list $rows [lsort [lmap {k e} [dict get $b entries] {
            list [lindex [split $k \x00] 1] [dict get $e u] [dict get $e ts] [dict get $e del]
        }]] [dict get $b gc] [dict get $b seen] [dict get $b dirty]
    } -result {b:b07 {{draft/romeo@montague.net 1 100 0} {workspaces 1 102 1}} 7 {} 1}

test backup-format-the-secret-tier-node-stays-behind \
    {the sync store's secret tier node (https://ns.another.im/sync/0#secret, sealed to the verified devices of then) is left out of a document as matrix-secrets/0 is, the verified tier's node is not; a document carrying it does not bring it back} \
    -setup {
        lassign [bf_dirs] root cfg data
        set files [bf_small_installation $root pw]
        set s [tacky_store %AUTO% -path [dict get $files juliet@capulet.lit.aps]]
        set a [$s account_id juliet@capulet.lit]
        set db [$s db]
        foreach {node item} {
            https://ns.another.im/sync/0#secret b01
            https://ns.another.im/sync/0#verified b02
            https://ns.another.im/matrix-secrets/0 current
        } {
            set p [bf_utf8 "<sealed xmlns='https://ns.another.im/sealed/1' ts='x'/>"]
            $db eval {INSERT INTO pep_items(account_id, publisher, node, item_id, payload, at)
                VALUES ($a, 'juliet@capulet.lit', $node, $item, @p, 1)}
        }
        $s destroy
        set out [file join $root me.xml]
    } -cleanup {
        file delete -force $root
    } -body {
        tacky_backup export $out "" $files -format plain -generator libtacky/test
        set text [encoding convertfrom utf-8 [bf_read $out]]
        set result [list [string match *sync/0#secret* $text] [string match *sync/0#verified* $text] \
            [string match *matrix-secrets* $text]]
        # The same document with the verified node's items named the secret one's.
        set forged [file join $root forged.xml]
        bf_write_text $forged [string map {sync/0#verified sync/0#secret} $text]
        set target [bf_fresh $root new]
        tacky_backup import $forged "ignored for a plain file" {*}$target \
            [list [dict create kind passphrase secret "new pw"]]
        set dek [bf_restored_key $target [dict create kind passphrase secret "new pw"]]
        bf_with_db [file join [lindex $target 1] juliet@capulet.lit.aps] $dek {
            lappend result [$db eval {SELECT node FROM pep_items WHERE node LIKE 'https://ns.another.im/%' ORDER BY node}]
        }
        set result
    } -result {0 1 0 {}}

# -- the sealed file --------------------------------------------------------

test backup-format-sealed-at-the-shipped-argon2-records-it-and-opens \
    {with backup.tcl's own Argon2 parameters (the suite lowers them; this test puts them back) a sealed export records m=65536 t=3 p=1 in its header, and imports with them} \
    -setup {
        lassign [bf_dirs] root cfg data
        set files [bf_installation $cfg $data]
        set out [file join $root shipped.aimbak]
        set bf_cheap_argon2 $::tacky_backup::Argon2
        set ::tacky_backup::Argon2 $bf_shipped_argon2
    } -cleanup {
        set ::tacky_backup::Argon2 $bf_cheap_argon2
        file delete -force $root
    } -body {
        tacky_backup export $out "correct horse" $files
        set header [lindex [split [bf_read $out] \n] 1]
        set t [bf_fresh $root shipped]
        set summary [tacky_backup import $out "correct horse" {*}$t]
        list [lindex [regexp -inline {"m":[0-9]+,"t":[0-9]+,"p":[0-9]+} $header] 0] \
            [llength [dict get $summary accounts]] [bf_is_fresh $t]
    } -result {{"m":65536,"t":3,"p":1} 2 0}

test backup-format-sealed-needs-its-passphrase-and-notices-every-change \
    {a sealed document is refused without a passphrase, holds nothing readable, is smaller than the plain one, and refuses a wrong passphrase, a cut, a flipped byte and trailing junk with the target untouched; a target that is not fresh is refused; junk and a wrong root are not backups; an archive past two chunks restores whole} \
    -setup {
        lassign [bf_dirs] root cfg data
        set files [bf_installation $cfg $data]
        set out [file join $root me.aimbak]
    } -cleanup {
        file delete -force $root
    } -body {
        set results {}
        lappend results no-passphrase=[bf_refusal {tacky_backup export $out "" $files}] [file exists $out]
        set summary [tacky_backup export $out "correct horse" $files]
        lappend results accounts=[llength [dict get $summary accounts]]
        set bytes [bf_read $out]
        lappend results magic=[string match "AIMBAK2\n*" $bytes] \
            [string match *s3cret* $bytes] [string match *server-data* $bytes]
        set plain [file join $root me.xml]
        tacky_backup export $plain "" $files -format plain
        lappend results smaller=[expr {[string length $bytes] < [file size $plain]}]
        set h [tacky_backup inspect $out]
        lappend results inspect=[dict get $h version] [dict get $h entries] [dict get $h encrypted] [dict get $h format]

        set t [bf_fresh $root wrong]
        lappend results wrong=[lindex [bf_refusal {tacky_backup import $out wrong {*}$t}] 0] [bf_is_fresh $t]
        set cut [file join $root cut.aimbak]
        bf_write $cut [string range $bytes 0 end-40]
        set t [bf_fresh $root cut]
        lappend results cut=[lindex [bf_refusal {tacky_backup import $cut "correct horse" {*}$t}] 0] [bf_is_fresh $t]
        set flipped $bytes
        set last [expr {[string length $bytes] - 1}]
        binary scan $flipped @${last}cu b
        set flipped "[string range $bytes 0 end-1][binary format c [expr {$b ^ 0x40}]]"
        set bad [file join $root bad.aimbak]
        bf_write $bad $flipped
        set t [bf_fresh $root bad]
        lappend results flipped=[lindex [bf_refusal {tacky_backup import $bad "correct horse" {*}$t}] 0] [bf_is_fresh $t]
        set extra [file join $root extra.aimbak]
        bf_write $extra "${bytes}junk"
        set t [bf_fresh $root extra]
        lappend results extra=[lindex [bf_refusal {tacky_backup import $extra "correct horse" {*}$t}] 0] [bf_is_fresh $t]

        set t [bf_fresh $root good]
        set summary [tacky_backup import $out "correct horse" {*}$t [list [dict create kind passphrase secret "correct horse"]]]
        lappend results good=[dict get $summary accounts]
        set dek [bf_restored_key $t [dict create kind passphrase secret "correct horse"]]
        bf_with_db [lindex $t 0] $dek {
            lappend results restored-accounts=[$db onecolumn {SELECT count(*) FROM accounts}]
        }
        lappend results not-empty=[lindex [bf_refusal {tacky_backup import $out "correct horse" {*}$t}] 0]

        set junk [file join $root notes.txt]
        bf_write $junk "dear diary"
        lappend results junk=[bf_refusal {tacky_backup inspect $junk}]
        set wrongRoot [file join $root other.xml]
        bf_write $wrongRoot "<?xml version='1.0'?><data xmlns='urn:example'/>"
        lappend results wrong-root=[bf_refusal {tacky_backup inspect $wrongRoot}]

        # An archive past two chunks: 200 rows of 6400 characters each.
        set bigRoot [file join $root big]
        file mkdir [file join $bigRoot cfg] [file join $bigRoot data]
        set bigFiles [bf_installation [file join $bigRoot cfg] [file join $bigRoot data]]
        bf_with_db [dict get $bigFiles foo@example.com.aps] "" {
            set x 0x9E3779B97F4A7C15
            for {set i 0} {$i < 200} {incr i} {
                set body ""
                for {set j 0} {$j < 400} {incr j} {
                    set x [expr {($x ^ ($x << 13)) & 0xFFFFFFFFFFFFFFFF}]
                    set x [expr {($x ^ ($x >> 7)) & 0xFFFFFFFFFFFFFFFF}]
                    set x [expr {($x ^ ($x << 17)) & 0xFFFFFFFFFFFFFFFF}]
                    append body [format %016llx $x]
                }
                set ts [expr {10000000 + $i}]
                set sid "big-$i"
                $db eval {INSERT INTO chat_message(account_id, chat_jid, timestamp, from_jid, body, server_id)
                    VALUES (1, 'romeo@montague.net', $ts, 'romeo@montague.net', $body, $sid)}
            }
        }
        set bigOut [file join $bigRoot big.aimbak]
        tacky_backup export $bigOut pw $bigFiles
        lappend results big-file=[expr {[file size $bigOut] > 2 * 65536}]
        set t [bf_fresh $root bigtarget]
        tacky_backup import $bigOut pw {*}$t [list [dict create kind passphrase secret pw]]
        set dek [bf_restored_key $t [dict create kind passphrase secret pw]]
        bf_with_db [file join [lindex $t 1] foo@example.com.aps] $dek {
            lappend results big-rows=[$db onecolumn {SELECT count(*) FROM chat_message WHERE server_id LIKE 'big-%'}]
        }
        set results
    } -result [list \
        {no-passphrase=FORMAT {a sealed backup needs a passphrase}} 0 accounts=2 \
        magic=1 0 0 smaller=1 inspect=2 2 1 pie-sealed \
        wrong=WRONG_KEY 1 cut=TRUNCATED 1 flipped=TAMPERED 1 extra=TAMPERED 1 \
        {good=foo@example.com bar@example.org} restored-accounts=2 not-empty=TARGET_NOT_EMPTY \
        {junk=FORMAT {not a backup: neither a sealed file nor an XML document}} \
        {wrong-root=FORMAT {the document's root is <data xmlns='urn:example'>, not XEP-0227's <server-data xmlns='urn:xmpp:pie:0'>}} \
        big-file=1 big-rows=200]

test backup-format-sealed-header-this-build-cannot-read-says-why \
    {a header with a version, key derivation, content or compression this build does not know is refused before any passphrase, by inspect and import alike} \
    -setup {
        lassign [bf_dirs] root cfg data
        set bytes [bf_sealed $root]
    } -cleanup {
        file delete -force $root
    } -body {
        set results {}
        foreach {pattern replacement said} [list \
            {"v"\s*:\s*2} {"v":3} "backup format v3, this build reads v2" \
            {"alg"\s*:\s*"argon2id"} {"alg":"scrypt"} "unknown key derivation `scrypt`" \
            {"format"\s*:\s*"urn:xmpp:pie:0"} {"format":"urn:example:other"} "sealed content `urn:example:other` is not a XEP-0227 document" \
            {"compression"\s*:\s*"gzip"} {"compression":"zstd"} "unknown compression `zstd`"] {
            set forged [file join $root forged.aimbak]
            bf_write $forged [bf_with_header $bytes $pattern $replacement]
            set t [bf_fresh $root forged]
            lappend results [list [bf_refusal {tacky_backup inspect $forged}] \
                [bf_refusal {tacky_backup import $forged "correct horse" {*}$t}] [bf_is_fresh $t] \
                [expr {[lindex [bf_refusal {tacky_backup inspect $forged}] 1] eq $said}]]
            file delete -force [file join $root forged]
        }
        set results
    } -result [list \
        [list {FORMAT {backup format v3, this build reads v2}} {FORMAT {backup format v3, this build reads v2}} 1 1] \
        [list {FORMAT {unknown key derivation `scrypt`}} {FORMAT {unknown key derivation `scrypt`}} 1 1] \
        [list {FORMAT {sealed content `urn:example:other` is not a XEP-0227 document}} {FORMAT {sealed content `urn:example:other` is not a XEP-0227 document}} 1 1] \
        [list {FORMAT {unknown compression `zstd`}} {FORMAT {unknown compression `zstd`}} 1 1]]

test backup-format-absurd-argon2-parameters-are-refused-before-deriving \
    {a header asking for Argon2 parameters no build of ours wrote is refused before a key is derived from them} \
    -setup {
        lassign [bf_dirs] root cfg data
        set bytes [bf_sealed $root]
    } -cleanup {
        file delete -force $root
    } -body {
        set results {}
        foreach {field value refused} {
            m 4294967295 {beyond what this build derives}
            t 1000 {beyond what this build derives}
            p 255 {beyond what this build derives}
            t 0 {below what argon2 derives}
            p 0 {below what argon2 derives}
            m 4 {below what argon2 derives}
        } {
            set forged [file join $root absurd.aimbak]
            bf_write $forged [bf_with_header $bytes "\"$field\"\\s*:\\s*\\d+" "\"$field\":$value"]
            set t [bf_fresh $root absurd]
            lassign [bf_refusal {tacky_backup import $forged x {*}$t}] code msg
            lappend results [list $code [string match "*$refused*" $msg] [bf_is_fresh $t]]
            file delete -force [file join $root absurd]
        }
        set results
    } -result [lrepeat 6 {FORMAT 1 1}]

test backup-format-sealed-stream-cut-forged-or-mis-framed-is-refused \
    {a stream nonce of the wrong length, no chunk where one is due, a flag that is neither more nor last, and a length past a chunk are each refused with the target untouched; the file itself still restores} \
    -setup {
        lassign [bf_dirs] root cfg data
        set bytes [bf_sealed $root]
        set at [bf_payload_start $bytes]
    } -cleanup {
        file delete -force $root
    } -body {
        set results {}
        set import [list {forged tag} {
            set file [file join $::bf_root $tag.aimbak]
            bf_write $file $forged
            set t [bf_fresh $::bf_root $tag]
            set r [bf_refusal [list tacky_backup import $file "correct horse" {*}$t]]
            list {*}$r [bf_is_fresh $t]
        }]
        set ::bf_root $root
        lappend results short-nonce=[apply $import [bf_with_header $bytes {"stream"\s*:\s*"[^"]*"} {"stream":"AAECAw=="}] short-nonce]
        lappend results no-chunk=[lindex [apply $import [string range $bytes 0 [expr {$at - 1}]] no-chunk] 0]
        set flag $bytes
        set flag "[string range $bytes 0 [expr {$at - 1}]][binary format c 2][string range $bytes [expr {$at + 1}] end]"
        lappend results flag=[apply $import $flag flag]
        set len "[string range $bytes 0 $at][binary format I 0xFFFFFFFF][string range $bytes [expr {$at + 5}] end]"
        lappend results length=[apply $import $len length]
        set good [file join $root good.aimbak]
        bf_write $good $bytes
        set t [bf_fresh $root good]
        lappend results good=[dict get [tacky_backup import $good "correct horse" {*}$t] accounts]
        set results
    } -result [list \
        {short-nonce=FORMAT {the stream nonce is not 16 bytes} 1} no-chunk=TRUNCATED \
        {flag=TAMPERED {backup tampered with: a chunk flag} 1} \
        {length=TAMPERED {backup tampered with: a chunk length} 1} \
        good=juliet@capulet.lit]

# -- the bounds ----------------------------------------------------------------

test backup-format-nesting-past-the-depth-bound-is-refused-not-walked \
    {a document nested deeper than 64 is refused by inspect and import before anything is parsed, one at the bound reads, and a bomb of forty thousand levels is refused quickly} \
    -setup {
        lassign [bf_dirs] root cfg data
    } -cleanup {
        file delete -force $root
    } -body {
        set results {}
        set nested [list {levels} {
            set s "<server-data xmlns='urn:xmpp:pie:0'><host jid='capulet.com'><user name='juliet'>"
            append s [string repeat <a> $levels] [string repeat </a> $levels]
            append s "</user></host></server-data>"
        }]
        set deep [file join $root deep.xml]
        set max $::tacky_backup::MaxDepth
        bf_write_text $deep [apply $nested [expr {$max - 2}]]
        set t [bf_fresh $root deep]
        lappend results too-deep=[bf_refusal {tacky_backup inspect $deep}] \
            [lindex [bf_refusal {tacky_backup import $deep "" {*}$t}] 0] [bf_is_fresh $t]
        bf_write_text $deep [apply $nested [expr {$max - 3}]]
        lappend results at-bound=[dict get [tacky_backup inspect $deep] entries]
        set texty [file join $root texty.xml]
        bf_write_text $texty [bf_doc "[string repeat {<x>t} 80][string repeat </x> 80]"]
        lappend results text-between=[string match "*nested more than 64 deep*" [lindex [bf_refusal {tacky_backup inspect $texty}] 1]]
        set bomb [file join $root bomb.xml]
        bf_write_text $bomb [apply $nested 40000]
        lappend results bomb-size=[expr {[file size $bomb] > 200000}]
        set before [clock milliseconds]
        lappend results bomb=[lindex [bf_refusal {tacky_backup inspect $bomb}] 0]
        lappend results bomb-fast=[expr {[clock milliseconds] - $before < 5000}]
        set results
    } -result [list \
        {too-deep=FORMAT {elements nested more than 64 deep; no XEP-0227 document is}} FORMAT 1 \
        at-bound=1 text-between=1 bomb-size=1 bomb=FORMAT bomb-fast=1]

test backup-format-inflating-past-the-size-bound-is-refused \
    {a gzip member that inflates past the document bound is refused by inspect and import before it is parsed, the bound counted on the inflated bytes} \
    -setup {
        lassign [bf_dirs] root cfg data
        set saved $::tacky_backup::MaxDocument
        # The bound is 256 MiB; proven at 4 MiB so the suite does not write
        # a quarter of a gigabyte to check one comparison.
        set ::tacky_backup::MaxDocument [expr {4 * 1024 * 1024}]
    } -cleanup {
        set ::tacky_backup::MaxDocument $saved
        file delete -force $root
    } -body {
        set results {}
        set gz [file join $root bomb.xml.gz]
        set s [zlib stream gzip -level 1]
        set head "<server-data xmlns='urn:xmpp:pie:0'>"
        set tail "</server-data>"
        set spaces [string repeat " " 65536]
        set left [expr {$::tacky_backup::MaxDocument + 1 - [string length $head] - [string length $tail]}]
        set out ""
        $s put $head
        while {$left > 0} {
            set n [expr {min($left, [string length $spaces])}]
            $s put [string range $spaces 0 [expr {$n - 1}]]
            while {[set piece [$s get]] ne ""} { append out $piece }
            incr left -$n
        }
        $s put -finalize $tail
        while {[set piece [$s get]] ne ""} { append out $piece }
        $s close
        bf_write $gz $out
        lappend results small-file=[expr {[file size $gz] < 100000}]
        lappend results inspect=[bf_refusal {tacky_backup inspect $gz}]
        set t [bf_fresh $root inflate]
        lappend results import=[string match "*larger than*" [lindex [bf_refusal {tacky_backup import $gz "" {*}$t}] 1]] [bf_is_fresh $t]
        # A member within the bound is read as the document it holds.
        set ok [file join $root ok.xml.gz]
        bf_write $ok [zlib gzip [bf_utf8 [bf_doc "<host jid='capulet.lit'><user name='juliet'/></host>"]]]
        lappend results gzipped-document=[dict get [tacky_backup inspect $ok] entries]
        set results
    } -result [list small-file=1 \
        {inspect=FORMAT {the document is larger than 4 MiB, the most this build reads}} import=1 1 \
        gzipped-document=1]

# -- documents this build does not read, and ones it reads past ------------------

test backup-format-xinclude-refused-foreign-top-elements-skipped \
    {a document split with XInclude at the top or under a host is refused; an element beside the hosts that is not a host is somebody's extension and is read past} \
    -setup {
        lassign [bf_dirs] root cfg data
    } -cleanup {
        file delete -force $root
    } -body {
        set results {}
        set split [file join $root split.xml]
        bf_write_text $split [bf_doc "<note xmlns='urn:example:notes'>hello</note><xi:include xmlns:xi='http://www.w3.org/2001/XInclude' href='capulet.lit.xml'/>"]
        lappend results top=[bf_refusal {tacky_backup inspect $split}]
        set t [bf_fresh $root split]
        lappend results top-import=[lindex [bf_refusal {tacky_backup import $split "" {*}$t}] 0] [bf_is_fresh $t]
        set noted [file join $root noted.xml]
        bf_write_text $noted [bf_doc "<note xmlns='urn:example:notes'>hello</note><host jid='capulet.lit'><user name='juliet'/></host>"]
        lappend results noted=[dict get [tacky_backup inspect $noted] entries]
        set hostSplit [file join $root host-split.xml]
        bf_write_text $hostSplit [bf_doc "<host jid='capulet.lit'><user name='juliet'/><xi:include xmlns:xi='http://www.w3.org/2001/XInclude' href='more.xml'/></host>"]
        lappend results host=[lindex [bf_refusal {tacky_backup inspect $hostSplit}] 1]
        # A prefix declared on the root resolves inside a user's element.
        set prefixed [file join $root prefixed.xml]
        bf_write_text $prefixed "<?xml version='1.0'?><server-data xmlns='urn:xmpp:pie:0' xmlns:r='jabber:iq:roster'><host jid='capulet.lit'><user name='juliet'><r:query><r:item jid='romeo@montague.lit' subscription='both'/></r:query></user></host></server-data>"
        set t [bf_fresh $root prefixed]
        tacky_backup import $prefixed "" {*}$t [list [dict create kind passphrase secret pw]]
        set dek [bf_restored_key $t [dict create kind passphrase secret pw]]
        bf_with_db [file join [lindex $t 1] juliet@capulet.lit.aps] $dek {
            lappend results prefixed=[$db eval {SELECT bare_jid, subscription FROM roster}]
        }
        set results
    } -result [list \
        {top=FORMAT {a document split with XInclude; export it as one file}} top-import=FORMAT 1 \
        noted=1 {host=a document split with XInclude; export it as one file} \
        {prefixed=romeo@montague.lit both}]

test backup-format-no-user-or-one-user-twice-is-refused \
    {a document listing no user, or the same user twice, restores nothing} \
    -setup {
        lassign [bf_dirs] root cfg data
    } -cleanup {
        file delete -force $root
    } -body {
        set results {}
        set empty [file join $root empty.xml]
        bf_write_text $empty [bf_doc "<host jid='capulet.lit'/>"]
        set t [bf_fresh $root empty]
        lappend results empty=[bf_refusal {tacky_backup import $empty "" {*}$t}] [bf_is_fresh $t]
        set twice [file join $root twice.xml]
        bf_write_text $twice [bf_doc "<host jid='capulet.lit'><user name='juliet'/></host><host jid='capulet.lit'><user name='juliet'/></host>"]
        set t [bf_fresh $root twice]
        lappend results twice=[bf_refusal {tacky_backup import $twice "" {*}$t}] [bf_is_fresh $t]
        set noName [file join $root noname.xml]
        bf_write_text $noName [bf_doc "<host jid='capulet.lit'><user/></host>"]
        lappend results no-name=[bf_refusal {tacky_backup inspect $noName}]
        set badJid [file join $root badjid.xml]
        bf_write_text $badJid [bf_doc "<host jid='capulet.lit'><user name='ju@liet'/></host>"]
        lappend results bad-jid=[bf_refusal {tacky_backup inspect $badJid}]
        set results
    } -result [list \
        {empty=FORMAT {the document lists no user}} 1 \
        {twice=FORMAT {`juliet@capulet.lit` is listed twice}} 1 \
        {no-name=FORMAT {a <user/> without a name}} \
        {bad-jid=FORMAT {`ju@liet@capulet.lit` is not a JID}}]

# Each user becomes <jid>.aps in the data directory, so the JID is a file
# name there. On Windows `:` makes it a drive-relative path and `\` a
# separator, and either puts the store outside the data directory; account
# add refuses such a JID, and so does a restore.
test backup-format-a-jid-that-is-no-file-name-is-refused \
    {a user whose JID account add would refuse, or whose store name is not one file name, is refused before anything is written} \
    -setup {
        lassign [bf_dirs] root cfg data
    } -cleanup {
        file delete -force $root
    } -body {
        set results {}
        foreach {tag doc} {
            colon-user "<host jid='capulet.lit'><user name='c:juliet'/></host>"
            colon-host "<host jid='c:capulet.lit'><user name='juliet'/></host>"
        } {
            set f [file join $root $tag.xml]
            bf_write_text $f [bf_doc $doc]
            set t [bf_fresh $root $tag]
            lappend results $tag=[bf_refusal {tacky_backup import $f "" {*}$t}] [bf_is_fresh $t]
        }
        set results
    } -result [list \
        {colon-user=FORMAT {`c:juliet@capulet.lit` is not a JID}} 1 \
        {colon-host=FORMAT {`juliet@c:capulet.lit` is not a JID}} 1]

# The JID is judged prepared (jid norm): norm's width mapping turns a
# fullwidth ／ (U+FF0F) into `/`, ＼ into `\` and ： into `:`, so a name that
# was one file name as written was, prepared, a path out of the data
# directory -- `..／..／x@evil.tld.aps` made directories and a store two
# levels up (the review of 2026-11-07, M10).
test backup-format-a-jid-that-prepares-to-a-path-is-refused \
    {a user whose name holds a fullwidth slash, backslash, colon or at-sign -- one file name as written, a path or another JID once prepared -- is refused before anything is written, and nothing lands outside the staging directory} \
    -setup {
        lassign [bf_dirs] root cfg data
    } -cleanup {
        file delete -force $root
    } -body {
        set results {}
        foreach {tag name} [list \
            slashes "..\uFF0F..\uFF0Fx" \
            backslash "..\uFF3Cx" \
            colon "c\uFF1Ajuliet" \
            at "ju\uFF20liet"] {
            set f [file join $root $tag.xml]
            bf_write_text $f [bf_doc "<host jid='evil.tld'><user name='$name'/></host>"]
            set t [bf_fresh $root $tag]
            set r [bf_refusal {tacky_backup import $f "" {*}$t}]
            lappend results $tag=[lindex $r 0] [string match "*is not a JID*" [lindex $r 1]] [bf_is_fresh $t]
        }
        set results
    } -result {slashes=FORMAT 1 1 backslash=FORMAT 1 1 colon=FORMAT 1 1 at=FORMAT 1 1}

test backup-format-archived-row-that-cannot-be-placed-in-time-fails-the-restore \
    {a <row/> without a stamp, or a stanza with neither <row/> nor <delay/>, fails the whole restore rather than landing at time zero} \
    -setup {
        lassign [bf_dirs] root cfg data
        set message "<message xmlns='jabber:client' from='romeo@montague.lit/orchard' to='juliet@capulet.lit' type='chat'><body>hi</body></message>"
    } -cleanup {
        file delete -force $root
    } -body {
        set results {}
        foreach {tag result} [list \
            row "<result xmlns='urn:xmpp:mam:2' id='r1'><forwarded xmlns='urn:xmpp:forward:0'>$message</forwarded><row xmlns='https://ns.another.im/pie/0' chat='romeo@montague.lit' from='romeo@montague.lit'/></result>" \
            delay "<result xmlns='urn:xmpp:mam:2' id='r2'><forwarded xmlns='urn:xmpp:forward:0'>$message</forwarded></result>"] {
            set file [file join $root $tag.xml]
            bf_write_text $file [bf_doc "<host jid='capulet.lit'><user name='juliet'><archive xmlns='urn:xmpp:pie:0#mam'>$result</archive></user></host>"]
            set t [bf_fresh $root $tag]
            lappend results [bf_refusal {tacky_backup import $file "" {*}$t}] [bf_is_fresh $t]
        }
        set results
    } -result [list \
        {FORMAT {a <row/> without a stamp}} 1 \
        {FORMAT {archived message `r2` has no <delay/> stamp}} 1]

set bf_SLOPPY {<?xml version='1.0' encoding='UTF-8'?>
<server-data xmlns='urn:xmpp:pie:0'>
  <installation xmlns='https://ns.another.im/pie/0'>
    <app-state module='setting' key='theme'>ZGFyaw==</app-state>
    <app-state module='' key='orphan'>eA==</app-state>
  </installation>
  <host jid='capulet.lit'>
    <note xmlns='urn:example:notes'>not a user</note>
    <user name='juliet' password='pw'>
      <query xmlns='jabber:iq:roster'>
        <item jid='romeo@montague.lit' subscription='both'/>
        <item jid='@montague.lit' subscription='both'/>
      </query>
      <pubsub xmlns='http://jabber.org/protocol/pubsub'>
        <items><item id='x'><nick xmlns='http://jabber.org/protocol/nick'>nodeless</nick></item></items>
        <items node='urn:xmpp:omemo:2:bundles'><item id='1'><bundle xmlns='urn:xmpp:omemo:2'/></item></items>
        <items node='http://jabber.org/protocol/geoloc'>
          <item id='current'><geoloc xmlns='http://jabber.org/protocol/geoloc'><locality>Verona</locality></geoloc></item>
        </items>
      </pubsub>
      <archive xmlns='urn:xmpp:pie:0#mam'>
        <result xmlns='urn:xmpp:mam:2' id='no-message'>
          <forwarded xmlns='urn:xmpp:forward:0'><delay xmlns='urn:xmpp:delay' stamp='2010-07-10T23:08:25Z'/></forwarded>
        </result>
        <result xmlns='urn:xmpp:mam:2' id='to-nobody'>
          <forwarded xmlns='urn:xmpp:forward:0'><delay xmlns='urn:xmpp:delay' stamp='2010-07-10T23:08:25Z'/>
            <message xmlns='jabber:client' type='chat'><body>into the void</body></message></forwarded>
        </result>
        <result xmlns='urn:xmpp:mam:2' id='first'>
          <forwarded xmlns='urn:xmpp:forward:0'><delay xmlns='urn:xmpp:delay' stamp='2010-07-10T23:08:25Z'/>
            <message xmlns='jabber:client' from='romeo@montague.lit/orchard' to='juliet@capulet.lit' type='chat'><body>first</body></message></forwarded>
        </result>
        <result xmlns='urn:xmpp:mam:2' id='second'>
          <forwarded xmlns='urn:xmpp:forward:0'><delay xmlns='urn:xmpp:delay' stamp='2010-07-10T23:08:25Z'/>
            <message xmlns='jabber:client' from='romeo@montague.lit/orchard' to='juliet@capulet.lit' type='chat'><body>second</body></message></forwarded>
        </result>
        <hole xmlns='https://ns.another.im/pie/0' chat='romeo@montague.lit' ts='0'/>
        <call xmlns='https://ns.another.im/pie/0' chat='romeo@montague.lit' ts='0'>state ended</call>
        <sticker xmlns='https://ns.another.im/pie/0' chat='romeo@montague.lit' ts='5'/>
      </archive>
      <client xmlns='https://ns.another.im/pie/0'>
        <pep-item node='' id='x'>eA==</pep-item>
        <pep-item node='urn:xmpp:omemo:2:devices' id='current'>eA==</pep-item>
        <otr-key created='1'/>
        <otr-fingerprint fingerprint='ABCD'/>
        <archive-sync jid='@montague.lit' last-id='x'/>
        <module-state module='omemo' key='identity'>SURFTlRJVFk=</module-state>
      </client>
    </user>
  </host>
</server-data>
}

test backup-format-sloppy-document-imports-what-it-can \
    {another program's export with every kind of hole in it: what can be placed lands, what cannot is skipped, two messages at one instant are kept a microsecond apart, and nothing fails the restore} \
    -setup {
        lassign [bf_dirs] root cfg data
        set file [file join $root juliet.xml]
        bf_write_text $file $bf_SLOPPY
    } -cleanup {
        file delete -force $root
    } -body {
        set results {}
        set t [bf_fresh $root restored]
        set s [tacky_backup import $file "" {*}$t [list [dict create kind passphrase secret pw]]]
        lappend results accounts=[dict get $s accounts]
        set dek [bf_restored_key $t [dict create kind passphrase secret pw]]
        bf_with_db [lindex $t 0] $dek {
            lappend results theme=[$db onecolumn {SELECT count(*) FROM app_state WHERE key = 'theme'}] \
                orphan=[$db onecolumn {SELECT count(*) FROM app_state WHERE key = 'orphan'}]
        }
        bf_with_db [file join [lindex $t 1] juliet@capulet.lit.aps] $dek {
            lappend results roster=[$db eval {SELECT bare_jid FROM roster}]
            lappend results geoloc=[string match "*<locality>Verona</locality>*" [encoding convertfrom utf-8 \
                [$db onecolumn {SELECT payload FROM pep_items WHERE node = 'http://jabber.org/protocol/geoloc'}]]]
            lappend results nodeless=[$db onecolumn {SELECT count(*) FROM pep_items WHERE node = '' OR node = 'http://jabber.org/protocol/nick'}]
            lappend results omemo-pep=[$db onecolumn {SELECT count(*) FROM pep_items WHERE node LIKE 'urn:xmpp:omemo%'}]
            set stamp [::tacky_backup::ParseStamp 2010-07-10T23:08:25Z]
            lappend results rows=[$db onecolumn {SELECT count(*) FROM chat_message}] \
                [expr {[$db onecolumn {SELECT min(timestamp) FROM chat_message}] == $stamp}] \
                [expr {[$db onecolumn {SELECT max(timestamp) FROM chat_message}] == $stamp + 1}] \
                [$db onecolumn {SELECT group_concat(body, ',') FROM (SELECT body FROM chat_message ORDER BY timestamp)}]
            lappend results otr=[$db onecolumn {SELECT count(*) FROM otr_key}] [$db onecolumn {SELECT count(*) FROM otr_fingerprint}]
            lappend results identity=[$db onecolumn {SELECT count(*) FROM module_state WHERE module = 'omemo' AND key = 'identity'}]
        }
        set results
    } -result [list accounts=juliet@capulet.lit theme=1 orphan=0 roster=romeo@montague.lit geoloc=1 \
        nodeless=0 omemo-pep=0 rows=2 1 1 first,second otr=0 0 identity=0]

set bf_JULIET {<?xml version='1.0' encoding='UTF-8'?>
<server-data xmlns='urn:xmpp:pie:0'>
  <host jid='capulet.com'>
    <user name='juliet' password='s3crEt'>
      <query xmlns='jabber:iq:roster'>
        <item jid='romeo@montague.net' name='Romeo' subscription='both'>
          <group>Friends</group>
        </item>
      </query>
      <vCard xmlns='vcard-temp'><FN>Juliet Capulet</FN></vCard>
      <query xmlns='jabber:iq:private'><storage xmlns='storage:rosternotes'/></query>
      <presence xmlns='jabber:client' type='subscribe' from='mercutio@montague.net'/>
      <pubsub xmlns='http://jabber.org/protocol/pubsub#owner'>
        <configure node='urn:xmpp:bookmarks:1'><x xmlns='jabber:x:data' type='submit'/></configure>
        <configure node='http://jabber.org/protocol/nick'><x xmlns='jabber:x:data' type='submit'/></configure>
      </pubsub>
      <pubsub xmlns='http://jabber.org/protocol/pubsub'>
        <items node='urn:xmpp:bookmarks:1'>
          <item id='theplay@conference.shakespeare.lit'>
            <conference xmlns='urn:xmpp:bookmarks:1' name='The Play&apos;s the Thing' autojoin='true'>
              <nick>JC</nick>
            </conference>
          </item>
          <item id='orchard@conference.shakespeare.lit'>
            <conference xmlns='urn:xmpp:bookmarks:1' name='The Orchard' autojoin='1'>
              <nick>JC</nick>
              <extensions><state xmlns='http://myclient.example/bookmark/state' minimized='true'/></extensions>
            </conference>
          </item>
        </items>
        <items node='http://jabber.org/protocol/nick'>
          <item id='current'><nick xmlns='http://jabber.org/protocol/nick'>Romy</nick></item>
        </items>
      </pubsub>
      <archive xmlns='urn:xmpp:pie:0#mam'>
        <result xmlns='urn:xmpp:mam:2' id='2a3b'>
          <forwarded xmlns='urn:xmpp:forward:0'>
            <delay xmlns='urn:xmpp:delay' stamp='2010-07-10T23:08:25Z'/>
            <message xmlns='jabber:client' to='juliet@capulet.com/balcony' from='romeo@montague.lit/orchard' type='chat'>
              <body>Call me but love, and I'll be new baptized; Henceforth I never will be Romeo.</body>
            </message>
          </forwarded>
        </result>
        <result xmlns='urn:xmpp:mam:2' id='3c4d'>
          <forwarded xmlns='urn:xmpp:forward:0'>
            <delay xmlns='urn:xmpp:delay' stamp='2010-07-10T23:09:32Z'/>
            <message xmlns='jabber:client' to='romeo@montague.lit/orchard' from='juliet@capulet.com/balcony' type='chat' id='8a54s'>
              <body>What man art thou that thus bescreen'd in night so stumblest on my counsel?</body>
            </message>
          </forwarded>
        </result>
        <result xmlns='urn:xmpp:mam:2' id='5e6f'>
          <forwarded xmlns='urn:xmpp:forward:0'>
            <delay xmlns='urn:xmpp:delay' stamp='2010-07-11T00:00:00Z'/>
            <message xmlns='jabber:client' to='juliet@capulet.com/balcony' from='theplay@conference.shakespeare.lit/Romeo' type='groupchat'>
              <body>O, speak again, bright angel!</body>
              <thread parent='e0ffe42b28561960c6b12b944a092794b9683a38'>0e3141cd80894871a68e6cc0b7606b1e</thread>
              <stanza-id xmlns='urn:xmpp:sid:0' by='theplay@conference.shakespeare.lit' id='room-1'/>
            </message>
          </forwarded>
        </result>
      </archive>
    </user>
  </host>
</server-data>
}

test backup-format-document-from-another-program-imports-as-far-as-the-specification-goes \
    {a XEP-0227 document another program wrote restores its roster, vCard, bookmarks, nickname and archive, the conversation and the ids derived from the stanzas' addressing; what the specification has and this client does not is read past} \
    -setup {
        lassign [bf_dirs] root cfg data
        set file [file join $root juliet.xml]
        bf_write_text $file $bf_JULIET
    } -cleanup {
        file delete -force $root
    } -body {
        global bf_NS_BOOKMARKS bf_NS_NICK
        set results {}
        set h [tacky_backup inspect $file]
        lappend results inspect=[dict get $h version] [dict get $h entries] [dict get $h encrypted]
        set t [bf_fresh $root restored]
        set s [tacky_backup import $file "" {*}$t [list [dict create kind passphrase secret pw]]]
        lappend results accounts=[dict get $s accounts]
        set dek [bf_restored_key $t [dict create kind passphrase secret pw]]
        bf_with_db [lindex $t 0] $dek {
            lappend results password=[$db onecolumn {SELECT password FROM accounts}]
        }
        bf_with_db [file join [lindex $t 1] juliet@capulet.com.aps] $dek {
            lappend results roster=[$db eval {SELECT bare_jid, name, subscription, groups FROM roster}]
            set play [encoding convertfrom utf-8 [$db onecolumn {SELECT payload FROM pep_items WHERE node = $bf_NS_BOOKMARKS AND item_id = 'theplay@conference.shakespeare.lit'}]]
            lappend results play=[dict get $play name] [dict get $play autojoin] [dict get $play nick] [dict get $play extensions]
            set orchard [encoding convertfrom utf-8 [$db onecolumn {SELECT payload FROM pep_items WHERE node = $bf_NS_BOOKMARKS AND item_id = 'orchard@conference.shakespeare.lit'}]]
            set ext [dict get $orchard extensions]
            lappend results orchard=[dict get $orchard autojoin] [dict get $ext tag] \
                [dict get [lindex [dict get $ext children] 0] ns] [dict get [lindex [dict get $ext children] 0] attrs]
            lappend results nick=[encoding convertfrom utf-8 [$db onecolumn {SELECT payload FROM pep_items WHERE node = $bf_NS_NICK}]]
            lappend results vcard=[encoding convertfrom utf-8 [$db onecolumn {SELECT payload FROM pep_items WHERE node = 'vcard-temp'}]]
            lappend results rows=[$db onecolumn {SELECT count(*) FROM chat_message}]
            lappend results first=[$db eval {SELECT chat_jid, from_jid, from_resource, server_id, own_id, timestamp FROM chat_message WHERE server_id = '2a3b'}] \
                [expr {[$db onecolumn {SELECT timestamp FROM chat_message WHERE server_id = '2a3b'}] == [::tacky_backup::ParseStamp 2010-07-10T23:08:25Z]}]
            lappend results own=[$db eval {SELECT chat_jid, from_jid, own_id, origin_id, server_id FROM chat_message WHERE own_id != ''}]
            lappend results room=[$db eval {SELECT chat_jid, from_jid, server_id, thread, thread_parent FROM chat_message WHERE server_id = 'room-1'}]
            lappend results raw=[string match "<message xmlns='jabber:client'*" [$db onecolumn {SELECT raw_xml FROM chat_message WHERE server_id = '2a3b'}]]
            lappend results body=[string match "Call me but love*" [$db onecolumn {SELECT body FROM chat_message WHERE server_id = '2a3b'}]]
        }
        set results
    } -result [list inspect=0 1 0 accounts=juliet@capulet.com password=s3crEt \
        {roster=romeo@montague.net Romeo both Friends} \
        {play=The Play's the Thing} 1 JC {} \
        orchard=1 extensions http://myclient.example/bookmark/state {minimized true} \
        nick=Romy "vcard=<vCard xmlns='vcard-temp'><FN>Juliet Capulet</FN></vCard>" rows=3 \
        {first=romeo@montague.lit romeo@montague.lit orchard 2a3b {} 1278803305000000} 1 \
        {own=romeo@montague.lit juliet@capulet.com 8a54s 8a54s 3c4d} \
        {room=theplay@conference.shakespeare.lit?join theplay@conference.shakespeare.lit/Romeo room-1 0e3141cd80894871a68e6cc0b7606b1e e0ffe42b28561960c6b12b944a092794b9683a38} \
        raw=1 body=1]

# A document as a build before every JID was prepared exported it for an
# account added as Juliet@Capulet.com: the user, its chats and senders in
# the host's spelling, a roster item and a bookmark in capitals, one row of
# ours and one stanza as another program would write it, from both
# spellings of one chat.
set bf_MIXED {<?xml version='1.0' encoding='UTF-8'?>
<server-data xmlns='urn:xmpp:pie:0'>
  <host jid='Capulet.com'>
    <user name='Juliet' password='s3crEt'>
      <query xmlns='jabber:iq:roster'>
        <item jid='Romeo@Montague.lit' name='Romeo' subscription='both'/>
      </query>
      <pubsub xmlns='http://jabber.org/protocol/pubsub'>
        <items node='urn:xmpp:bookmarks:1'>
          <item id='ThePlay@Conference.Shakespeare.lit'>
            <conference xmlns='urn:xmpp:bookmarks:1' name='The Play' autojoin='true'/>
          </item>
        </items>
      </pubsub>
      <archive xmlns='urn:xmpp:pie:0#mam'>
        <result xmlns='urn:xmpp:mam:2' id='1a'>
          <forwarded xmlns='urn:xmpp:forward:0'>
            <delay xmlns='urn:xmpp:delay' stamp='2010-07-10T23:08:25Z'/>
            <message xmlns='jabber:client' to='Romeo@Montague.lit/orchard' from='Juliet@Capulet.com/balcony' type='chat' id='m1'>
              <body>sent as Juliet</body>
            </message>
          </forwarded>
          <row xmlns='https://ns.another.im/pie/0' chat='Romeo@Montague.lit' ts='1278803305000000' from='Juliet@Capulet.com' own-id='m1' origin-id='m1' server-id='1a'/>
        </result>
        <result xmlns='urn:xmpp:mam:2' id='2b'>
          <forwarded xmlns='urn:xmpp:forward:0'>
            <delay xmlns='urn:xmpp:delay' stamp='2010-07-10T23:09:32Z'/>
            <message xmlns='jabber:client' to='juliet@capulet.com/balcony' from='romeo@montague.lit/orchard' type='chat'>
              <body>answered to juliet</body>
            </message>
          </forwarded>
        </result>
        <result xmlns='urn:xmpp:mam:2' id='3c'>
          <forwarded xmlns='urn:xmpp:forward:0'>
            <delay xmlns='urn:xmpp:delay' stamp='2010-07-10T23:10:00Z'/>
            <message xmlns='jabber:client' to='romeo@montague.lit' from='JULIET@capulet.com/balcony' type='chat' id='m3'>
              <body>sent by another program</body>
            </message>
          </forwarded>
        </result>
      </archive>
    </user>
  </host>
</server-data>
}

test backup-format-older-document-in-capitals-restores-prepared \
    {a document an older build exported for an account and chats in capitals restores under the prepared JIDs: the store's file, the account row the store finds by its JID, one chat for both spellings, the senders, the roster and the bookmark} \
    -setup {
        lassign [bf_dirs] root cfg data
        set file [file join $root juliet.xml]
        bf_write_text $file $bf_MIXED
    } -cleanup {
        file delete -force $root
    } -body {
        set results {}
        set t [bf_fresh $root restored]
        set s [tacky_backup import $file "" {*}$t [list [dict create kind passphrase secret pw]]]
        lappend results accounts=[dict get $s accounts] files=[lsort [glob -nocomplain -tails -directory [lindex $t 1] *.aps]]
        set dek [bf_restored_key $t [dict create kind passphrase secret pw]]
        set st [tacky_store %AUTO% -path [lindex $t 0] -rawkey $dek]
        lappend results found=[expr {[$st account_find juliet@capulet.com] ne ""}] [llength [$st account_list]]
        $st destroy
        bf_with_db [file join [lindex $t 1] juliet@capulet.com.aps] $dek {
            lappend results own=[$db eval {SELECT bare_jid FROM accounts}]
            lappend results rows=[$db eval {SELECT chat_jid, from_jid, own_id, body FROM chat_message ORDER BY timestamp}]
            lappend results roster=[$db eval {SELECT bare_jid FROM roster}]
            lappend results pep=[$db eval {SELECT publisher, item_id FROM pep_items}]
        }
        set results
    } -result {accounts=juliet@capulet.com files=juliet@capulet.com.aps found=1 1 own=juliet@capulet.com {rows=romeo@montague.lit juliet@capulet.com m1 {sent as Juliet} romeo@montague.lit romeo@montague.lit {} {answered to juliet} romeo@montague.lit juliet@capulet.com m3 {sent by another program}} roster=romeo@montague.lit {pep=juliet@capulet.com theplay@conference.shakespeare.lit}}

# -- every facet of a row ----------------------------------------------------------

test backup-format-every-facet-of-a-stored-row-survives \
    {rows as the client stores them -- a stanza under jabber:server, a row with no stanza at all, an edit, a tombstone, a mention, a reactor's label, media kinds, XEP-0372 mentions, a call invite and its state, a password with quotes -- are in the document and back after a restore, the jabber:server stanza jabber:client throughout} \
    -setup {
        lassign [bf_dirs] root cfg data
        set password {it's "quoted"}
        set files [bf_small_installation $root $password]
        bf_with_db [dict get $files juliet@capulet.lit.aps] "" {
            $db eval {INSERT INTO chat_message(account_id, chat_jid, timestamp, from_jid, body, server_id, raw_xml, edited_ts, retracted, mentions_me)
                VALUES (1, 'romeo@montague.lit', 1000, 'romeo@montague.lit', 'hi', 's-1',
                        '<message xmlns=''jabber:server'' id=''srv-1'' type=''chat''><body>hi</body></message>', 5, 1, 1)}
            $db eval {INSERT INTO chat_message(account_id, chat_jid, timestamp, from_jid, body, server_id, thread, thread_parent)
                VALUES (1, 'romeo@montague.lit', 2000, 'romeo@montague.lit', 'threaded', 's-2', 't1', 'p0')}
            $db eval {INSERT INTO message_reaction(account_id, chat_jid, target_id, sender_id, sender_label, is_own, emojis, ts)
                VALUES (1, 'romeo@montague.lit', 's-1', 'romeo@montague.lit', 'Romeo', 0, 'x', 3)}
            $db eval {INSERT INTO chat_message(account_id, chat_jid, timestamp, from_jid, body, server_id,
                    media, mentions, invite, invite_room, invite_id, invite_state)
                VALUES (1, 'romeo@montague.lit', 3000, 'romeo@montague.lit', 'Group call', 's-3',
                        'link', '{begin 0 end 5 uri xmpp:juliet@capulet.lit}',
                        'kind call room call@muc.lit id inv1 inviter romeo@montague.lit video 1',
                        'call@muc.lit', 'inv1', 'missed')}
        }
    } -cleanup {
        file delete -force $root
    } -body {
        set results {}
        set out [file join $root me.xml]
        tacky_backup export $out "" $files -format plain
        set xml [encoding convertfrom utf-8 [bf_read $out]]
        lappend results quoted=[string match "*password='it&apos;s &quot;quoted&quot;'*" $xml]
        lappend results client-throughout=[string match *jabber:server* $xml]
        set t [bf_fresh $root restored]
        tacky_backup import $out "" {*}$t [list [dict create kind passphrase secret pw]]
        set dek [bf_restored_key $t [dict create kind passphrase secret pw]]
        bf_with_db [lindex $t 0] $dek {
            lappend results password=[expr {[$db onecolumn {SELECT password FROM accounts}] eq $password}]
        }
        bf_with_db [file join [lindex $t 1] juliet@capulet.lit.aps] $dek {
            lappend results facets=[$db eval {SELECT edited_ts, retracted, mentions_me, body FROM chat_message WHERE server_id = 's-1'}]
            set raw [$db onecolumn {SELECT raw_xml FROM chat_message WHERE server_id = 's-1'}]
            lappend results raw=[string match "<message xmlns='jabber:client'*" $raw] [string match *srv-1* $raw]
            lappend results thread=[$db eval {SELECT thread, thread_parent FROM chat_message WHERE server_id = 's-2'}]
            set raw2 [$db onecolumn {SELECT raw_xml FROM chat_message WHERE server_id = 's-2'}]
            lappend results built=[string match "*<thread*" $raw2] [string match *t1* $raw2] [string match *threaded* $raw2]
            lappend results label=[$db onecolumn {SELECT sender_label FROM message_reaction}]
            lappend results invite=[$db eval {SELECT media, mentions, invite, invite_room, invite_id, invite_state
                FROM chat_message WHERE server_id = 's-3'}]
        }
        set results
    } -result [list quoted=1 client-throughout=0 password=1 {facets=5 1 1 hi} raw=1 1 {thread=t1 p0} built=1 1 1 label=Romeo \
        {invite=link {{begin 0 end 5 uri xmpp:juliet@capulet.lit}} {kind call room call@muc.lit id inv1 inviter romeo@montague.lit video 1} call@muc.lit inv1 missed}]

test backup-format-content-travels-and-tacky-votes-stay-behind \
    {1.1.5's facets of a row -- an attached caption's id and fold, a poll, a card, spans, a notice, a place, the silent mark -- are in the document and back after a restore; a 1.1.5-rc1 store's die stays behind and its row comes back as its body; the https://ns.another.im/poll/0 votes of a 1.1.x store go with its poll_vote table, which 1.2.0 drops (a poll's votes are its reactions since)} \
    -setup {
        lassign [bf_dirs] root cfg data
        set files [bf_small_installation $root pw0]
        bf_with_db [dict get $files juliet@capulet.lit.aps] "" {
            # 1.1.5-rc1's `dice` column (https://ns.another.im/dice/0, gone since).
            $db eval {ALTER TABLE chat_message ADD COLUMN dice TEXT NOT NULL DEFAULT ''}
            $db eval {INSERT INTO chat_message(account_id, chat_jid, timestamp, from_jid, body, server_id,
                    attach_to, attached_ts, poll, contact, dice, spans, notice, location, silent)
                VALUES (1, 'romeo@montague.lit', 1000, 'romeo@montague.lit', '🎲 4', 'c-1',
                    'a-1', 900, 'question Q options {a b} multiple 0', 'jid r@x name R tel {}',
                    'emoji 🎲 value 4', '{kind spoiler begin 0 end 1}',
                    'type service kind pin actor r@x attrs {} text {}', 'lat 1 lon 2 accuracy {} text {}', 1)}
        }
    } -cleanup {
        file delete -force $root
    } -body {
        set out [file join $root me.xml]
        tacky_backup export $out "" $files -format plain
        set t [bf_fresh $root restored]
        tacky_backup import $out "" {*}$t [list [dict create kind passphrase secret pw]]
        set dek [bf_restored_key $t [dict create kind passphrase secret pw]]
        bf_with_db [file join [lindex $t 1] juliet@capulet.lit.aps] $dek {
            list [$db eval {SELECT body, attach_to, attached_ts, poll, contact, spans, notice, location, silent
                    FROM chat_message WHERE server_id = 'c-1'}] \
                [$db eval {SELECT count(*) FROM pragma_table_info('chat_message') WHERE name = 'dice'}] \
                [$db eval {SELECT count(*) FROM sqlite_master WHERE name = 'poll_vote'}]
        }
    } -result [list {{🎲 4} a-1 900 {question Q options {a b} multiple 0} {jid r@x name R tel {}} {{kind spoiler begin 0 end 1}} {type service kind pin actor r@x attrs {} text {}} {lat 1 lon 2 accuracy {} text {}} 1} \
        0 0]

test backup-format-ephemeral-quick-and-previews-travel \
    {1.1.9's facets of a row -- quick responses, link previews, a XEP-0466 timer and its end -- are in the document and back after a restore; an ephemeral row whose end has passed is neither exported nor restored, nor one from a foreign document whose timer ran out (the final audit of 2026-10-27, M2 and L12); the tombstone its end left with preserve_history on is (the user's ruling of 2026-10-27)} \
    -setup {
        lassign [bf_dirs] root cfg data
        set files [bf_small_installation $root pw0]
        set future [expr {[clock microseconds] + 3600 * 1000000}]
        bf_with_db [dict get $files juliet@capulet.lit.aps] "" {
            $db eval {INSERT INTO chat_message(account_id, chat_jid, timestamp, from_jid, body, server_id,
                    quick, link_metadata, eph_ttl, eph_expires)
                VALUES (1, 'romeo@montague.lit', 1000, 'romeo@montague.lit', 'live', 'e-1',
                    'actions {{id a label A}} responses {} ts 0 clock 0', '{about https://x.example/}', 3600, $future),
                    (1, 'romeo@montague.lit', 2000, 'romeo@montague.lit', 'unread', 'e-2', '', '', 60, 0),
                    (1, 'romeo@montague.lit', 3000, 'romeo@montague.lit', 'gone', 'e-3', '', '', 1, 5000)}
            $db eval {INSERT INTO chat_message(account_id, chat_jid, timestamp, from_jid, body, server_id,
                    retracted, eph_ttl, eph_expires)
                VALUES (1, 'romeo@montague.lit', 4000, 'romeo@montague.lit', '', 'e-4', 1, 1, 5000)}
        }
    } -cleanup {
        file delete -force $root
    } -body {
        set out [file join $root me.xml]
        tacky_backup export $out "" $files -format plain
        set doc [bf_read $out]
        set exported [list [string match *e-1* $doc] [string match *e-2* $doc] [string match *e-3* $doc] \
            [string match *e-4* $doc]]
        # The same row as another program's document would carry it: no
        # <row/> of ours, the timer on the message, long past.
        set t [bf_fresh $root restored]
        tacky_backup import $out "" {*}$t [list [dict create kind passphrase secret pw]]
        set dek [bf_restored_key $t [dict create kind passphrase secret pw]]
        bf_with_db [file join [lindex $t 1] juliet@capulet.lit.aps] $dek {
            list $exported [$db eval {SELECT server_id, quick, link_metadata, eph_ttl, eph_expires = $future
                    FROM chat_message WHERE server_id != '' AND retracted = 0 ORDER BY timestamp}] \
                [$db eval {SELECT server_id, eph_ttl FROM chat_message WHERE retracted = 1}]
        }
    } -result [list {1 1 0 1} {e-1 {actions {{id a label A}} responses {} ts 0 clock 0} {{about https://x.example/}} 3600 1 e-2 {} {} 60 0} {e-4 1}]

test backup-format-a-moderation-travels \
    {a room tombstone's moderator and reason (XEP-0425, since 1.2.6) are in the document and back after a restore; a plain tombstone gets neither} \
    -setup {
        lassign [bf_dirs] root cfg data
        set files [bf_small_installation $root pw0]
        bf_with_db [dict get $files juliet@capulet.lit.aps] "" {
            $db eval {INSERT INTO chat_message(account_id, chat_jid, timestamp, from_jid, body, server_id,
                    retracted, moderated_by, retract_reason)
                VALUES (1, 'room@muc.capulet.lit?join', 1000, 'room@muc.capulet.lit/romeo', '', 'm-1',
                    1, 'room@muc.capulet.lit/nurse', 'kiwi spam'),
                    (1, 'room@muc.capulet.lit?join', 2000, 'room@muc.capulet.lit/romeo', '', 'm-2', 1, '', '')}
        }
    } -cleanup {
        file delete -force $root
    } -body {
        set out [file join $root me.xml]
        tacky_backup export $out "" $files -format plain
        set t [bf_fresh $root restored]
        tacky_backup import $out "" {*}$t [list [dict create kind passphrase secret pw]]
        set dek [bf_restored_key $t [dict create kind passphrase secret pw]]
        bf_with_db [file join [lindex $t 1] juliet@capulet.lit.aps] $dek {
            $db eval {SELECT server_id, retracted, moderated_by, retract_reason
                    FROM chat_message WHERE server_id LIKE 'm-%' ORDER BY timestamp}
        }
    } -result {m-1 1 room@muc.capulet.lit/nurse {kiwi spam} m-2 1 {} {}}

test backup-format-a-foreign-ephemeral-message-past-its-end-is-not-restored \
    {a message in another program's document carrying a XEP-0466 timer counts its end from its stamp: one long past is not restored, a live one keeps its timer and end (M2)} \
    -setup {
        lassign [bf_dirs] root cfg data
    } -cleanup {
        file delete -force $root
    } -body {
        set now [clock seconds]
        set old [clock format [expr {$now - 7200}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
        set new [clock format [expr {$now - 60}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
        set doc "<?xml version='1.0' encoding='UTF-8'?>
<server-data xmlns='urn:xmpp:pie:0'><host jid='capulet.lit'><user name='juliet'>
<archive xmlns='urn:xmpp:pie:0#mam'>
<result xmlns='urn:xmpp:mam:2' id='f-1'><forwarded xmlns='urn:xmpp:forward:0'><delay xmlns='urn:xmpp:delay' stamp='$old'/>
<message xmlns='jabber:client' from='romeo@montague.lit/a' to='juliet@capulet.lit' type='chat' id='x1'><body>old</body><ephemeral xmlns='urn:xmpp:ephemeral:0' timer='3600'/></message></forwarded></result>
<result xmlns='urn:xmpp:mam:2' id='f-2'><forwarded xmlns='urn:xmpp:forward:0'><delay xmlns='urn:xmpp:delay' stamp='$new'/>
<message xmlns='jabber:client' from='romeo@montague.lit/a' to='juliet@capulet.lit' type='chat' id='x2'><body>new</body><ephemeral xmlns='urn:xmpp:ephemeral:0' timer='3600'/></message></forwarded></result>
</archive></user></host></server-data>"
        set in [file join $root foreign.xml]
        bf_write_text $in $doc
        set t [bf_fresh $root restored]
        tacky_backup import $in "" {*}$t [list [dict create kind passphrase secret pw]]
        set dek [bf_restored_key $t [dict create kind passphrase secret pw]]
        bf_with_db [file join [lindex $t 1] juliet@capulet.lit.aps] $dek {
            $db eval {SELECT body, eph_ttl, eph_expires > 0 FROM chat_message WHERE body != '' ORDER BY timestamp}
        }
    } -result {new 3600 1}

test backup-format-a-row-stored-at-the-epoch-restores \
    {a row an older build stored at time zero (before 1.2.9 our own device's <delay stamp='0000-...'/> was filed at the epoch, interop #29 B7-13 and B7-16) is exported with ts='0', and its own export restores, the row at zero beside the others, rather than the whole restore refused as a <row/> without a stamp} \
    -setup {
        lassign [bf_dirs] root cfg data
        set files [bf_small_installation $root pw0]
        bf_with_db [dict get $files juliet@capulet.lit.aps] "" {
            $db eval {INSERT INTO chat_message(account_id, chat_jid, timestamp, from_jid, body, server_id)
                VALUES (1, 'juliet@capulet.lit', 0, 'juliet@capulet.lit', 'at the epoch', 'e-0'),
                    (1, 'juliet@capulet.lit', 1000, 'juliet@capulet.lit', 'later', 'e-1')}
        }
    } -cleanup {
        file delete -force $root
    } -body {
        set out [file join $root me.xml]
        tacky_backup export $out "" $files -format plain
        set t [bf_fresh $root restored]
        tacky_backup import $out "" {*}$t [list [dict create kind passphrase secret pw]]
        set dek [bf_restored_key $t [dict create kind passphrase secret pw]]
        bf_with_db [file join [lindex $t 1] juliet@capulet.lit.aps] $dek {
            $db eval {SELECT timestamp, body FROM chat_message WHERE server_id LIKE 'e-%' ORDER BY timestamp}
        }
    } -result {0 {at the epoch} 1000 later}

test backup-format-a-row-under-no-chat-restores-out-of-the-chats \
    {a row an older build filed under the empty chat JID, in a document it exported, ends in message_archive and not among the chats: the restored store's first open moves it there, as any store's (storage ArchiveEmptyChat)} \
    -setup {
        lassign [bf_dirs] root cfg data
        set files [bf_small_installation $root pwe]
        bf_with_db [dict get $files juliet@capulet.lit.aps] "" {
            $db eval {INSERT INTO chat_message(account_id, chat_jid, timestamp, from_jid, body, server_id)
                VALUES (1, '', 5000, 'romeo@montague.lit', 'in no chat', 'e-9')}
        }
    } -cleanup {
        file delete -force $root
    } -body {
        set out [file join $root me.xml]
        tacky_backup export $out "" $files -format plain
        set t [bf_fresh $root restored]
        tacky_backup import $out "" {*}$t [list [dict create kind passphrase secret pw]]
        set dek [bf_restored_key $t [dict create kind passphrase secret pw]]
        bf_with_db [file join [lindex $t 1] juliet@capulet.lit.aps] $dek {
            list [$db eval {SELECT count(*) FROM chat_message WHERE chat_jid = ''}] \
                [lmap r [$db eval {SELECT row FROM message_archive WHERE chat_jid = ''}] { dict get $r body }]
        }
    } -result {0 {{in no chat}}}

test backup-format-stickers-travel {a sticker row's flag and pack, and the account's XEP-0449 packs -- a restricted one, which is on no node, included -- are in the document and back after a restore, the packs' stickers with them, and whether the server took each and the pack it replaces} \
    -setup {
        lassign [bf_dirs] root cfg data
        set files [bf_small_installation $root pw]
        set pack {<pack xmlns='urn:xmpp:stickers:0'><name>Cats</name><item><file xmlns='urn:xmpp:file:metadata:0'><media-type>image/webp</media-type><desc>😺</desc><size>7996</size><dimensions>512x512</dimensions><hash xmlns='urn:xmpp:hashes:2' algo='sha-256'>rj5LeV2RYILu2rPW+CaAQaTIJy5OQjs2ZmZMQy076xA=</hash></file><sources xmlns='urn:xmpp:sfs:0'><url-data xmlns='http://jabber.org/protocol/url-data' target='https://ebala.net/sticker.webp'/></sources></item><restricted/><hash xmlns='urn:xmpp:hashes:2' algo='sha-256'>EpRv28DHHzFrE4zd+xaNpVb4jbu4s74XtioExNjQzZ0=</hash></pack>}
        bf_with_db [dict get $files juliet@capulet.lit.aps] "" {
            $db eval {INSERT INTO chat_message(account_id, chat_jid, timestamp, from_jid, body, server_id, attachments, sticker, sticker_pack)
                VALUES (1, 'romeo@montague.lit', 1000, 'romeo@montague.lit', '😺', 's-1',
                        '{url https://ebala.net/sticker.webp type image name sticker.webp}', 1, 'EpRv28DHHzFrE4zd+xaNpVb4')}
            $db eval {INSERT INTO sticker_pack(account_id, id, hash, name, summary, restricted, position, xml)
                VALUES (1, 'EpRv28DHHzFrE4zd+xaNpVb4', 'EpRv28DHHzFrE4zd+xaNpVb4jbu4s74XtioExNjQzZ0=', 'Cats', '', 1, 3, $pack)}
            set open [string map {<restricted/> {} EpRv28DHHzFrE4zd+xaNpVb4jbu4s74XtioExNjQzZ0= ZZcdefghijklmnopqrstuvwxyz0123456789ABCDEFE=} $pack]
            set open2 [string map {ZZcdefghijklmnopqrstuvwxyz0123456789ABCDEFE= Abcdefghijklmnopqrstuvwxyz0123456789ABCDEFE=} $open]
            $db eval {INSERT INTO sticker_pack(account_id, id, hash, name, summary, restricted, position, xml, published, replaces)
                VALUES (1, 'ZZcdefghijklmnopqrstuvwx', 'ZZcdefghijklmnopqrstuvwxyz0123456789ABCDEFE=', 'Cats', '', 0, 4, $open, 0, 'Abcdefghijklmnopqrstuvwx'),
                       (1, 'Abcdefghijklmnopqrstuvwx', 'Abcdefghijklmnopqrstuvwxyz0123456789ABCDEFE=', 'Cats', '', 0, 5,
                        $open2, 1, '')}
        }
    } -cleanup {
        file delete -force $root
    } -body {
        set out [file join $root me.xml]
        tacky_backup export $out "" $files -format plain
        set t [bf_fresh $root restored]
        tacky_backup import $out "" {*}$t [list [dict create kind passphrase secret pw]]
        set dek [bf_restored_key $t [dict create kind passphrase secret pw]]
        bf_with_db [file join [lindex $t 1] juliet@capulet.lit.aps] $dek {
            list [$db eval {SELECT sticker, sticker_pack FROM chat_message WHERE server_id = 's-1'}] \
                [$db eval {SELECT id, name, restricted, position, xml = $pack FROM sticker_pack WHERE restricted = 1}] \
                [$db eval {SELECT pack_id, id, mime, name, size, width, urls FROM sticker WHERE pack_id = 'EpRv28DHHzFrE4zd+xaNpVb4'}] \
                [$db eval {SELECT id, published, replaces FROM sticker_pack WHERE restricted = 0 ORDER BY position}]
        }
    } -result {{1 EpRv28DHHzFrE4zd+xaNpVb4} {EpRv28DHHzFrE4zd+xaNpVb4 Cats 1 3 1} {EpRv28DHHzFrE4zd+xaNpVb4 rj5LeV2RYILu2rPW+CaAQaTIJy5OQjs2ZmZMQy076xA= image/webp 😺 7996 512 https://ebala.net/sticker.webp} {ZZcdefghijklmnopqrstuvwx 0 Abcdefghijklmnopqrstuvwx Abcdefghijklmnopqrstuvwx 1 {}}}

test backup-format-files-with-no-media-named-are-in-the-media-list {a restored row whose document names its files but not their kinds (`media`) has them derived, so it is in the chat's media; kinds the document names stay as they are, and attachments that cannot be read leave none} \
    -setup {
        lassign [bf_dirs] root cfg data
        set files [bf_small_installation $root pw]
        bf_with_db [dict get $files juliet@capulet.lit.aps] "" {
            foreach {id atts media} {
                m-1 {{url https://x/a.png name a.png mime image/png}} ""
                m-2 {{url https://x/b.pdf name b.pdf mime application/pdf}} image
                m-3 "\{broken" ""
                m-4 "" ""
            } {
                $db eval {INSERT INTO chat_message(account_id, chat_jid, timestamp, from_jid, body, server_id, attachments, media)
                    VALUES (1, 'nurse@capulet.lit', 5000 + length($id) + unicode(substr($id, 3)), 'nurse@capulet.lit', 'look', $id, $atts, $media)}
            }
        }
    } -cleanup {
        file delete -force $root
    } -body {
        set out [file join $root me.xml]
        tacky_backup export $out "" $files -format plain
        set t [bf_fresh $root restored]
        tacky_backup import $out "" {*}$t [list [dict create kind passphrase secret pw]]
        set dek [bf_restored_key $t [dict create kind passphrase secret pw]]
        bf_with_db [file join [lindex $t 1] juliet@capulet.lit.aps] $dek {
            $db eval {SELECT server_id, media FROM chat_message WHERE server_id LIKE 'm-%' ORDER BY server_id}
        }
    } -result {m-1 image m-2 image m-3 {} m-4 {}}

test backup-format-bookmarks-travel-as-conferences-and-an-unreadable-one-verbatim \
    {bookmarks are Tcl dicts in the store and XEP-0402 conferences in the document, every field and the extensions subtree included; a value that is not a dict this build reads travels verbatim instead of being dropped} \
    -setup {
        lassign [bf_dirs] root cfg data
        set files [bf_small_installation $root pw]
        set full "jid orchard@muc.capulet.lit name Old name {The Orchard} autojoin 1 nick JC password s3cret extensions {tag extensions body {} tail {} children {{tag note body {bring roses} tail {} children {} ns urn:example:notes attrs {}}} ns urn:xmpp:bookmarks:1 attrs {}}"
        set odd "jid tomb@muc.capulet.lit name"
        set untagged "jid crypt@muc.capulet.lit autojoin 0 extensions {body x ns urn:example}"
        set simple "jid gate@muc.capulet.lit autojoin 0"
        bf_with_db [dict get $files juliet@capulet.lit.aps] "" {
            foreach {room payload} [list orchard@muc.capulet.lit $full tomb@muc.capulet.lit $odd \
                                        crypt@muc.capulet.lit $untagged gate@muc.capulet.lit $simple] {
                set bytes [bf_utf8 $payload]
                $db eval {INSERT INTO pep_items(account_id, publisher, node, item_id, payload, at)
                    VALUES (1, 'juliet@capulet.lit', 'urn:xmpp:bookmarks:1', $room, @bytes, 1)}
            }
        }
    } -cleanup {
        file delete -force $root
    } -body {
        set results {}
        set out [file join $root me.xml]
        tacky_backup export $out "" $files -format plain
        set xml [encoding convertfrom utf-8 [bf_read $out]]
        lappend results text=[string match "*<password>s3cret</password>*" $xml] [string match "*bring roses*" $xml]
        lappend results conferences=[regexp -all {<conference} $xml]
        set t [bf_fresh $root restored]
        tacky_backup import $out "" {*}$t [list [dict create kind passphrase secret pw]]
        set dek [bf_restored_key $t [dict create kind passphrase secret pw]]
        bf_with_db [file join [lindex $t 1] juliet@capulet.lit.aps] $dek {
            set payload [list {room} {
                encoding convertfrom utf-8 [$db onecolumn {SELECT payload FROM pep_items WHERE item_id = $room}]
            }]
            lappend results count=[$db onecolumn {SELECT count(*) FROM pep_items WHERE node = 'urn:xmpp:bookmarks:1'}]
            set orchard [encoding convertfrom utf-8 [$db onecolumn {SELECT payload FROM pep_items WHERE item_id = 'orchard@muc.capulet.lit'}]]
            lappend results orchard=[dict get $orchard jid] [dict get $orchard name] [dict get $orchard autojoin] \
                [dict get $orchard nick] [dict get $orchard password]
            set ext [dict get $orchard extensions]
            set note [lindex [dict get $ext children] 0]
            lappend results ext=[dict get $ext tag] [dict get $note tag] [dict get $note body] [dict get $note ns]
            lappend results tomb=[expr {[encoding convertfrom utf-8 [$db onecolumn {SELECT payload FROM pep_items WHERE item_id = 'tomb@muc.capulet.lit'}]] eq $odd}]
            lappend results crypt=[expr {[encoding convertfrom utf-8 [$db onecolumn {SELECT payload FROM pep_items WHERE item_id = 'crypt@muc.capulet.lit'}]] eq $untagged}]
            set gate [encoding convertfrom utf-8 [$db onecolumn {SELECT payload FROM pep_items WHERE item_id = 'gate@muc.capulet.lit'}]]
            lappend results gate=[dict get $gate autojoin] [dict get $gate name] [dict get $gate extensions]
        }
        set results
    } -result [list text=1 1 conferences=2 count=4 \
        orchard=orchard@muc.capulet.lit {The Orchard} 1 JC s3cret \
        ext=extensions note {bring roses} urn:example:notes tomb=1 crypt=1 gate=0 {} {}]

test backup-format-vcard-temp-is-the-users-vcard-child \
    {our vcard-temp, which the store keeps beside the PEP items, is XEP-0227's <vCard xmlns='vcard-temp'/> child of <user/> and no PEP node; the vCard4 node is configured at the profile's access (presence for contacts, open for public), the nick at the server's default, and the card comes back on import, a foreign one's photo past the element bound read past} \
    -setup {
        lassign [bf_dirs] root cfg data
        set files [bf_small_installation $root pw]
        set temp [bf_utf8 "<vCard xmlns='vcard-temp'><FN>Juliet</FN><NICKNAME>Jules</NICKNAME></vCard>"]
        set v4 [bf_utf8 "<vcard xmlns='urn:ietf:params:xml:ns:vcard-4.0'><fn><text>Juliet</text></fn></vcard>"]
        set contacts [bf_utf8 contacts]
        set nick [bf_utf8 Jules]
        bf_with_db [dict get $files juliet@capulet.lit.aps] "" {
            $db eval {INSERT INTO pep_items(account_id, publisher, node, item_id, payload, at) VALUES
                (1, 'juliet@capulet.lit', 'vcard-temp', 'current', @temp, 1),
                (1, 'juliet@capulet.lit', 'urn:xmpp:vcard4', 'current', @v4, 1),
                (1, 'juliet@capulet.lit', 'urn:xmpp:vcard4', 'access', @contacts, 1),
                (1, 'juliet@capulet.lit', 'http://jabber.org/protocol/nick', 'current', @nick, 1)}
        }
    } -cleanup {
        file delete -force $root
    } -body {
        set results {}
        set out [file join $root me.xml]
        set access [list {out} {
            set u [dict get [bf_parse_users [encoding convertfrom utf-8 [bf_read $out]]] juliet@capulet.lit]
            set owner [bf_child $u http://jabber.org/protocol/pubsub#owner pubsub]
            lmap c [dict get $owner children] {
                set x [::tacky_backup::Child $c jabber:x:data x]
                set model ""
                foreach f [dict get $x children] {
                    if {[::tacky_backup::Attr $f var] eq "pubsub#access_model"} {
                        set model [::tacky_backup::Text [lindex [dict get $f children] 0]]
                    }
                }
                list [::tacky_backup::Attr $c node] $model
            }
        }]
        tacky_backup export $out "" $files -format plain -passwords 0
        set u [dict get [bf_parse_users [encoding convertfrom utf-8 [bf_read $out]]] juliet@capulet.lit]
        set card [bf_child $u vcard-temp vCard]
        lappend results vcard=[::tacky_backup::Text [::tacky_backup::Child $card vcard-temp FN]] \
            [::tacky_backup::Text [::tacky_backup::Child $card vcard-temp NICKNAME]]
        set items [bf_child $u http://jabber.org/protocol/pubsub pubsub]
        lappend results nodes=[lmap i [dict get $items children] {
            list [::tacky_backup::Attr $i node] [lmap it [dict get $i children] { ::tacky_backup::Attr $it id }]}]
        lappend results access=[apply $access $out]
        bf_with_db [dict get $files juliet@capulet.lit.aps] "" {
            set public [bf_utf8 public]
            $db eval {UPDATE pep_items SET payload = @public WHERE node = 'urn:xmpp:vcard4' AND item_id = 'access'}
        }
        set pub [file join $root public.xml]
        tacky_backup export $pub "" $files -format plain -passwords 0
        lappend results public=[apply $access $pub]
        set t [bf_fresh $root restored]
        tacky_backup import $out "" {*}$t [list [dict create kind passphrase secret pw]]
        set dek [bf_restored_key $t [dict create kind passphrase secret pw]]
        bf_with_db [file join [lindex $t 1] juliet@capulet.lit.aps] $dek {
            lappend results restored=[$db eval {SELECT node, item_id FROM pep_items
                WHERE node IN ('vcard-temp', 'urn:xmpp:vcard4') ORDER BY node, item_id}] \
                [encoding convertfrom utf-8 [$db onecolumn {SELECT payload FROM pep_items WHERE node = 'vcard-temp'}]]
        }
        set big [file join $root big.xml]
        bf_write_text $big [bf_doc "<host jid='capulet.lit'><user name='juliet'><vCard xmlns='vcard-temp'><FN>Big</FN><PHOTO><TYPE>image/png</TYPE><BINVAL>[string repeat A [expr {1200 * 1024}]]</BINVAL></PHOTO></vCard></user></host>"]
        set t [bf_fresh $root big]
        tacky_backup import $big "" {*}$t [list [dict create kind passphrase secret pw]]
        set dek [bf_restored_key $t [dict create kind passphrase secret pw]]
        bf_with_db [file join [lindex $t 1] juliet@capulet.lit.aps] $dek {
            lappend results big=[encoding convertfrom utf-8 [$db onecolumn {SELECT payload FROM pep_items WHERE node = 'vcard-temp'}]]
        }
        set results
    } -result [list vcard=Juliet Jules \
        {nodes={http://jabber.org/protocol/nick current} {urn:xmpp:vcard4 current}} \
        {access={http://jabber.org/protocol/nick presence} {urn:xmpp:vcard4 presence}} \
        {public={http://jabber.org/protocol/nick presence} {urn:xmpp:vcard4 open}} \
        {restored=urn:xmpp:vcard4 access urn:xmpp:vcard4 current vcard-temp current} \
        "<vCard xmlns='vcard-temp'><FN>Juliet</FN><NICKNAME>Jules</NICKNAME></vCard>" \
        "big=<vCard xmlns='vcard-temp'><FN>Big</FN></vCard>"]

# -- export refusals -----------------------------------------------------------

test backup-format-export-of-nothing-or-of-a-store-that-will-not-open-leaves-no-file \
    {an export with no entries, or over a file that is not a store, fails and leaves nothing that looks like a backup; the live file is not touched} \
    -setup {
        lassign [bf_dirs] root cfg data
    } -cleanup {
        file delete -force $root
    } -body {
        set results {}
        set out [file join $root me.xml]
        lappend results nothing=[bf_refusal {tacky_backup export $out "" {} -format plain}] [file exists $out]
        set junk [file join $root accounts.db]
        bf_write $junk [string repeat Z 8192]
        set out [file join $root me.aimbak]
        lappend results junk=[catch {tacky_backup export $out pw [dict create accounts.db $junk]}] [file exists $out] \
            [expr {[bf_read $junk] eq [string repeat Z 8192]}]
        lappend results exists=[lindex [bf_refusal {tacky_backup export $junk pw [dict create accounts.db $junk]}] 0]
        set results
    } -result [list {nothing=FORMAT {nothing to back up}} 0 junk=1 0 1 exists=IO]

# -- the audit of 2026-10-08 ----------------------------------------------------

# S8: a document's installation certificate exceptions are anyone's text: one
# ending years ahead is restored ending at most the seven days the method
# gives; a pin is kept as given; a value that is no record is left out.
test backup-format-certificate-exception-is-clamped-on-import \
    {an imported certificate exception past seven days ends at now plus seven days, one naming no certificate has ended, a pin is kept, a junk record is dropped} \
    -setup {
        lassign [bf_dirs] root cfg data
    } -cleanup {
        file delete -force $root
    } -body {
        set fp [join [lrepeat 32 AB] :]
        set cd [join [lrepeat 32 CD] :]
        set far [dict create sha256 "" trusted_at "" ignore_until [expr {[clock seconds] + 10 * 365 * 86400}] ignored_at 1 ignore_sha256 $cd]
        set unbound [dict create sha256 "" trusted_at "" ignore_until [expr {[clock seconds] + 3600}] ignored_at 7]
        set pin [dict create sha256 $fp trusted_at 5 ignore_until "" ignored_at "" pin_use xmpp other_sha256 $cd other_trusted_at 6]
        set states ""
        foreach {host rec} [list far.example $far old.example $unbound pin.example $pin junk.example "not a \{dict"] {
            append states "<app-state module='certificate' key='$host'>[binary encode base64 [bf_utf8 $rec]]</app-state>"
        }
        set file [file join $root cert.xml]
        bf_write_text $file [bf_doc "<installation xmlns='https://ns.another.im/pie/0'>$states</installation><host jid='capulet.lit'><user name='juliet'/></host>"]
        set t [bf_fresh $root restored]
        set secret [dict create kind passphrase secret pw]
        tacky_backup import $file "" {*}$t [list $secret]
        set before [clock seconds]
        bf_with_db [lindex $t 0] [bf_restored_key $t $secret] {
            set rows [dict create]
            $db eval {SELECT key, value FROM app_state WHERE module = 'certificate'} {
                dict set rows $key [encoding convertfrom utf-8 $value]
            }
        }
        set until [dict get $rows far.example ignore_until]
        list [lsort [dict keys $rows]] \
            [expr {$until <= $before + [::tacky_cert::ignore_seconds] && $until > $before}] \
            [dict get $rows far.example ignore_sha256] [dict get $rows old.example ignore_until] \
            [dict get $rows pin.example sha256] [dict get $rows pin.example trusted_at] \
            [lmap p [::tacky_cert::pins [dict get $rows pin.example]] { list [lindex $p 0] [lindex $p 2] }]
    } -result [list {far.example old.example pin.example} 1 [join [lrepeat 32 CD] :] 7 [join [lrepeat 32 AB] :] 5 {{xmpp 5} {https 6}}]

# anotherim-js #162: the store's line mark (app_state storage/store_line)
# says which line wrote that file. A document neither carries it nor sets it:
# one a later line wrote restores into a store this build opens and marks.
test backup-format-the-stores-line-mark-stays-behind \
    {an export leaves out the installation store's line mark, and a document carrying a later line's mark restores into a store that opens, marked 13} \
    -setup {
        lassign [bf_dirs] root cfg data
        set files [bf_installation $cfg $data]
        set out [file join $root me.xml]
    } -cleanup {
        file delete -force $root
    } -body {
        set results {}
        tacky_backup export $out "" $files -format plain -generator libtacky/test
        set text [encoding convertfrom utf-8 [bf_read $out]]
        lappend results exported=[string match "*key='store_line'*" $text] \
            theme=[string match "*<app-state*module='setting'*" $text]
        set file [file join $root later.xml]
        bf_write_text $file [bf_doc "<installation xmlns='https://ns.another.im/pie/0'><app-state module='storage' key='store_line'>[binary encode base64 14]</app-state><app-state module='setting' key='theme'>ZGFyaw==</app-state></installation><host jid='capulet.lit'><user name='juliet'/></host>"]
        set t [bf_fresh $root restored]
        set secret [dict create kind passphrase secret pw]
        tacky_backup import $file "" {*}$t [list $secret]
        bf_with_db [lindex $t 0] [bf_restored_key $t $secret] {
            lappend results mark=[$db onecolumn {SELECT CAST(value AS TEXT) FROM app_state WHERE module = 'storage' AND key = 'store_line'}] \
                theme=[$db onecolumn {SELECT CAST(value AS TEXT) FROM app_state WHERE module = 'setting' AND key = 'theme'}]
        }
        set results
    } -result {exported=0 theme=1 mark=13 theme=dark}

# S28: rows at one (chat, stamp) are placed a microsecond apart without
# walking every earlier one again: the number of lookups grows with the rows,
# not with their square.
test backup-format-rows-at-one-stamp-cost-linear-lookups \
    {N archived messages at one instant land at N consecutive microseconds with O(N) collision lookups} \
    -setup {
        lassign [bf_dirs] root cfg data
        set ::bf_exists 0
        array unset ::bf_traced
        set ::bf_spy {apply {{cmd op} {
            set db $::tacky_backup::st(db)
            if {$db ne "" && ![info exists ::bf_traced($db)]} {
                set ::bf_traced($db) 1
                trace add execution $db enter {apply {{c o} {
                    if {[lindex $c 1] eq "exists"} { incr ::bf_exists }
                }}}
            }
        }}}
        trace add execution ::tacky_backup::InsertRow enter $::bf_spy
    } -cleanup {
        trace remove execution ::tacky_backup::InsertRow enter $::bf_spy
        file delete -force $root
    } -body {
        set n 200
        set results ""
        for {set i 0} {$i < $n} {incr i} {
            append results "<result xmlns='urn:xmpp:mam:2' id='r$i'><forwarded xmlns='urn:xmpp:forward:0'><delay xmlns='urn:xmpp:delay' stamp='2010-07-10T23:08:25Z'/><message xmlns='jabber:client' from='romeo@montague.lit/orchard' to='juliet@capulet.lit' type='chat'><body>m$i</body></message></forwarded></result>"
        }
        set file [file join $root many.xml]
        bf_write_text $file [bf_doc "<host jid='capulet.lit'><user name='juliet'><archive xmlns='urn:xmpp:pie:0#mam'>$results</archive></user></host>"]
        set t [bf_fresh $root restored]
        set secret [dict create kind passphrase secret pw]
        tacky_backup import $file "" {*}$t [list $secret]
        set stamp [::tacky_backup::ParseStamp 2010-07-10T23:08:25Z]
        bf_with_db [file join [lindex $t 1] juliet@capulet.lit.aps] [bf_restored_key $t $secret] {
            set got [$db eval {SELECT count(DISTINCT timestamp), min(timestamp), max(timestamp) FROM chat_message}]
        }
        list [lindex $got 0] [expr {[lindex $got 1] == $stamp}] [expr {[lindex $got 2] == $stamp + $n - 1}] \
            [expr {$::bf_exists <= 3 * $n}]
    } -result {200 1 1 1}

# S29: a move that fails part way through the swap undoes the ones before it;
# the target is fresh again and the same import then succeeds.
test backup-format-failed-swap-leaves-the-target-as-it-was \
    {when a per-account store cannot be moved into place, the keyring and accounts.db already moved are taken back, and a retry restores} \
    -setup {
        lassign [bf_dirs] root cfg data
        rename ::tacky_backup::Destination ::tacky_backup::Destination_real
        proc ::tacky_backup::Destination {accounts accountDir name} {
            if {$::bf_break && $name ne $::tacky_backup::AccountsEntry} {
                # A parent that is a regular file: the move cannot happen.
                return [file join $::bf_blocker $name]
            }
            ::tacky_backup::Destination_real $accounts $accountDir $name
        }
    } -cleanup {
        rename ::tacky_backup::Destination {}
        rename ::tacky_backup::Destination_real ::tacky_backup::Destination
        file delete -force $root
    } -body {
        set ::bf_blocker [file join $root blocker]
        bf_write $::bf_blocker x
        set file [file join $root one.xml]
        bf_write_text $file [bf_doc "<host jid='capulet.lit'><user name='juliet'/></host>"]
        set t [bf_fresh $root restored]
        set secret [dict create kind passphrase secret pw]
        set ::bf_break 1
        set failed [catch {tacky_backup import $file "" {*}$t [list $secret]}]
        set fresh [bf_is_fresh $t]
        set ::bf_break 0
        set ok [dict get [tacky_backup import $file "" {*}$t [list $secret]] accounts]
        list $failed $fresh $ok
    } -result {1 1 juliet@capulet.lit}

test backup-format-deleted-message-ids-travel \
    {the ids of messages the user deleted (message_deleted) are in the document and back after a restore, so the restored catch-up does not bring the messages back} \
    -setup {
        lassign [bf_dirs] root cfg data
        set files [bf_small_installation $root pw]
        bf_with_db [dict get $files juliet@capulet.lit.aps] "" {
            $db eval {INSERT INTO message_deleted (account_id, chat_jid, wire_id, kind, from_jid, from_resource, deleted_at)
                      VALUES (1, 'romeo@montague.lit', 's-7', 'server', '', '', 11),
                             (1, 'romeo@montague.lit', 'o-7', 'origin', 'romeo@montague.lit', 'garden', 11)}
        }
    } -cleanup {
        file delete -force $root
    } -body {
        set out [file join $root me.xml]
        tacky_backup export $out "" $files -format plain
        set xml [encoding convertfrom utf-8 [bf_read $out]]
        set inDoc [regexp {<deleted [^>]*id='o-7'[^>]*/>} $xml]
        set t [bf_fresh $root restored]
        tacky_backup import $out "" {*}$t [list [dict create kind passphrase secret pw]]
        set dek [bf_restored_key $t [dict create kind passphrase secret pw]]
        bf_with_db [file join [lindex $t 1] juliet@capulet.lit.aps] $dek {
            set rows [$db eval {SELECT chat_jid, wire_id, kind, from_jid, from_resource, deleted_at
                FROM message_deleted ORDER BY wire_id}]
        }
        list $inDoc $rows
    } -result {1 {romeo@montague.lit o-7 origin romeo@montague.lit garden 11 romeo@montague.lit s-7 server {} {} 11}}

test backup-format-wire-id-travels \
    {the id attribute a 1:1 message came with beside a different origin-id (wire_id) is in the document as wire-id and back after a restore, and another program's document gives it from the stanza, so a correction, retraction, reaction or reply naming it still finds the message (since 1.2.1)} \
    -setup {
        lassign [bf_dirs] root cfg data
        set files [bf_small_installation $root pw]
        bf_with_db [dict get $files juliet@capulet.lit.aps] "" {
            $db eval {INSERT INTO chat_message(account_id, chat_jid, timestamp, from_jid, body, server_id, origin_id, wire_id)
                VALUES (1, 'romeo@montague.lit', 1000, 'romeo@montague.lit', 'slix', 'w-1', 'in-o-1', 'in-1'),
                       (1, 'romeo@montague.lit', 2000, 'romeo@montague.lit', 'plain', 'w-2', 'in-2', '')}
        }
    } -cleanup {
        file delete -force $root
    } -body {
        set out [file join $root me.xml]
        tacky_backup export $out "" $files -format plain
        set xml [encoding convertfrom utf-8 [bf_read $out]]
        set inDoc [list [regexp {<row [^>]*wire-id='in-1'} $xml] [regexp {wire-id='in-2'} $xml]]
        set t [bf_fresh $root restored]
        tacky_backup import $out "" {*}$t [list [dict create kind passphrase secret pw]]
        set dek [bf_restored_key $t [dict create kind passphrase secret pw]]
        bf_with_db [file join [lindex $t 1] juliet@capulet.lit.aps] $dek {
            set ours [$db eval {SELECT server_id, origin_id, wire_id FROM chat_message
                WHERE server_id IN ('w-1', 'w-2') ORDER BY timestamp}]
        }
        # Another program's document: no <row/>, the ids on the stanza.
        set now [clock format [expr {[clock seconds] - 60}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
        set doc "<?xml version='1.0' encoding='UTF-8'?>
<server-data xmlns='urn:xmpp:pie:0'><host jid='capulet.lit'><user name='juliet'>
<archive xmlns='urn:xmpp:pie:0#mam'>
<result xmlns='urn:xmpp:mam:2' id='f-1'><forwarded xmlns='urn:xmpp:forward:0'><delay xmlns='urn:xmpp:delay' stamp='$now'/>
<message xmlns='jabber:client' from='romeo@montague.lit/a' to='juliet@capulet.lit' type='chat' id='in-3'><body>slix</body><origin-id xmlns='urn:xmpp:sid:0' id='in-o-3'/></message></forwarded></result>
<result xmlns='urn:xmpp:mam:2' id='f-2'><forwarded xmlns='urn:xmpp:forward:0'><delay xmlns='urn:xmpp:delay' stamp='$now'/>
<message xmlns='jabber:client' from='romeo@montague.lit/a' to='juliet@capulet.lit' type='chat' id='in-4'><body>same</body><origin-id xmlns='urn:xmpp:sid:0' id='in-4'/></message></forwarded></result>
<result xmlns='urn:xmpp:mam:2' id='f-3'><forwarded xmlns='urn:xmpp:forward:0'><delay xmlns='urn:xmpp:delay' stamp='$now'/>
<message xmlns='jabber:client' from='juliet@capulet.lit/b' to='romeo@montague.lit' type='chat' id='in-5'><body>mine</body><origin-id xmlns='urn:xmpp:sid:0' id='in-o-5'/></message></forwarded></result>
</archive></user></host></server-data>"
        set in [file join $root foreign.xml]
        bf_write_text $in $doc
        set t2 [bf_fresh $root restored2]
        tacky_backup import $in "" {*}$t2 [list [dict create kind passphrase secret pw]]
        set dek [bf_restored_key $t2 [dict create kind passphrase secret pw]]
        bf_with_db [file join [lindex $t2 1] juliet@capulet.lit.aps] $dek {
            set foreign [$db eval {SELECT server_id, wire_id FROM chat_message
                WHERE server_id LIKE 'f-%' ORDER BY server_id}]
        }
        list $inDoc $ours $foreign
    } -result {{1 0} {w-1 in-o-1 in-1 w-2 in-2 {}} {f-1 in-3 f-2 {} f-3 {}}}

# Text that reads as a number is still text: until 1.3.0 a restore read
# bodies, threads, ids, a bookmark's nick and password through expr's ?:,
# which answered 0x10 as 16, 007 as 7 and threw on NaN.
test backup-format-text-that-reads-as-a-number-restores-verbatim \
    {a body, a thread and its parent, an origin-id, the account's password and a bookmark's nick and password that read as numbers come back from a restore as the text they were} \
    -setup {
        lassign [bf_dirs] root cfg data
        set files [bf_small_installation $root 0123]
        set mark "jid orchard@muc.capulet.lit autojoin 0 nick 007 password 0x10"
        bf_with_db [dict get $files juliet@capulet.lit.aps] "" {
            set bytes [bf_utf8 $mark]
            $db eval {INSERT INTO pep_items(account_id, publisher, node, item_id, payload, at)
                VALUES (1, 'juliet@capulet.lit', 'urn:xmpp:bookmarks:1', 'orchard@muc.capulet.lit', @bytes, 1)}
        }
    } -cleanup {
        file delete -force $root
    } -body {
        set results {}
        set out [file join $root me.xml]
        tacky_backup export $out "" $files -format plain
        set t [bf_fresh $root restored]
        tacky_backup import $out "" {*}$t [list [dict create kind passphrase secret pw]]
        set dek [bf_restored_key $t [dict create kind passphrase secret pw]]
        bf_with_db [lindex $t 0] $dek {
            lappend results password=[$db onecolumn {SELECT password FROM accounts}]
        }
        bf_with_db [file join [lindex $t 1] juliet@capulet.lit.aps] $dek {
            set m [encoding convertfrom utf-8 [$db onecolumn {SELECT payload FROM pep_items WHERE item_id = 'orchard@muc.capulet.lit'}]]
            lappend results bookmark=[dict get $m nick] [dict get $m password]
        }
        set now [clock format [expr {[clock seconds] - 60}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
        set doc "<?xml version='1.0' encoding='UTF-8'?>
<server-data xmlns='urn:xmpp:pie:0'><host jid='capulet.lit'><user name='juliet'>
<archive xmlns='urn:xmpp:pie:0#mam'>
<result xmlns='urn:xmpp:mam:2' id='f-1'><forwarded xmlns='urn:xmpp:forward:0'><delay xmlns='urn:xmpp:delay' stamp='$now'/>
<message xmlns='jabber:client' from='juliet@capulet.lit/b' to='romeo@montague.lit' type='chat' id='in-1'><body>0x10</body><thread parent='1e5'>007</thread><origin-id xmlns='urn:xmpp:sid:0' id='0b101'/></message></forwarded></result>
<result xmlns='urn:xmpp:mam:2' id='f-2'><forwarded xmlns='urn:xmpp:forward:0'><delay xmlns='urn:xmpp:delay' stamp='$now'/>
<message xmlns='jabber:client' from='romeo@montague.lit/a' to='juliet@capulet.lit' type='chat' id='in-2'><body>NaN</body></message></forwarded></result>
</archive></user></host></server-data>"
        set in [file join $root foreign.xml]
        bf_write_text $in $doc
        set t2 [bf_fresh $root restored2]
        tacky_backup import $in "" {*}$t2 [list [dict create kind passphrase secret pw]]
        set dek [bf_restored_key $t2 [dict create kind passphrase secret pw]]
        bf_with_db [file join [lindex $t2 1] juliet@capulet.lit.aps] $dek {
            lappend results rows=[$db eval {SELECT body, thread, thread_parent, origin_id FROM chat_message ORDER BY server_id}]
        }
        set results
    } -result {password=0123 bookmark=007 0x10 {rows=0x10 007 1e5 0b101 NaN {} {} {}}}
