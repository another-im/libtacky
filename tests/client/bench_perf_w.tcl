# Benchmarks for the message store's sweeps and writes (the performance
# audit of 2026-11-22, W01-W12), one perf::case each (perfbench.tcl):
#
#   docker/run.sh bash -c 'cd /src/tests/client && PERF_SIZE=small tclsh9.0 bench_perf_w.tcl'
#
# Each measurement builds an account's store of N message rows on disk under
# a raw key (SQLCipher, as a real one is), over 50 chats (small) or 500
# (big, insane; a tenth of them rooms), each row a plain message with its
# ids and a stanza of a few hundred bytes, plus the few rows the case is
# about; the store goes under PERF_DIR (default _build/perf-w of the tree,
# not /tmp) and is removed after. Only entry points both trees have are
# driven: where the fix gave a call a chat to narrow it to (attachWaiting)
# or a new statement (hole removeAboveArchived), the case calls what the
# tree has, as its caller there does. W11 also prints the export's peak
# RSS to stderr (`bench: W11 ... rss_mb`).
set pwb_here [file dirname [file normalize [info script]]]
set pwb_root [file dirname [file dirname $pwb_here]]
lappend auto_path [file join $pwb_root tacky] {*}[glob -nocomplain -type d [file join $pwb_root _build ext *]] \
    $pwb_here [file join $pwb_root tests driver]
package require tacky::xmpp::client
source [file join $pwb_here perfbench.tcl]

namespace eval ::pwb {
    variable dir [perf::env PERF_DIR [file join $::pwb_root _build perf-w]]
    variable seq 0
    variable path ""
    proc say {args} { puts stderr "bench: [join $args]" }

    # A fresh keyed store of $n message rows: ::pwb::st (tacky_store) and
    # ::pwb::ms (its messagestore, no client: preserve_history on).
    proc store {n {key ""}} {
        variable dir
        variable key0
        if {$key eq ""} { set key [::tacky::core::keyring::random 32] }
        set key0 $key
        variable seq
        variable path
        file mkdir $dir
        set path [file join $dir w-[pid]-[incr seq].aps]
        foreach f [glob -nocomplain $path*] { file delete $f }
        tacky_store create ::pwb::st -path $path -rawkey $key
        set a [st account_id juliet@example.com]
        tacky_messagestore create ::pwb::ms -store ::pwb::st -account $a
        variable chats {}
        set nc [expr {$n <= 20000 ? 50 : 500}]
        for {set c 0} {$c < $nc} {incr c} {
            lappend chats [expr {$c % 10 == 9 ? "room$c@muc.example.com?join" : "contact$c@example.com"}]
        }
        set db [st db]
        set base 1600000000000000
        $db transaction {
            for {set i 0} {$i < $n} {incr i} {
                set chat [lindex $chats [expr {$i % $nc}]]
                set ts [expr {$base + $i * 1000}]
                set from [expr {[string match *?join $chat] ? "[string range $chat 0 end-5]/nick[expr {$i % 13}]" : $chat}]
                set sid s$i
                set oid o$i
                set id m$i
                set body "message $i [string repeat x 60]"
                set raw "<message xmlns='jabber:client' from='$from' id='$oid'><body>$body</body><origin-id xmlns='urn:xmpp:sid:0' id='$oid'/><stanza-id xmlns='urn:xmpp:sid:0' id='$sid'/>[string repeat r 150]</message>"
                $db eval {INSERT INTO chat_message(account_id, chat_jid, timestamp, from_jid, body, server_id, origin_id, raw_xml, id)
                    VALUES ($a, $chat, $ts, $from, $body, $sid, $oid, $raw, $id)}
            }
        }
        return $a
    }

    # Rows of $chat with $cols over the plain ones, stamps from $ts0.
    proc rows {a chat k ts0 cols} {
        set db [st db]
        variable seq
        $db transaction {
            for {set i 0} {$i < $k} {incr i} {
                set row [dict create from_jid $chat body x server_id x[incr seq] origin_id y$seq id z$seq raw_xml "<message/>"]
                dict for {c v} $cols { dict set row $c [string map [list %i $i] $v] }
                set names {}; set vals {}
                dict for {c v} $row { set v_$c $v; lappend names $c; lappend vals "\$v_$c" }
                set ts [expr {$ts0 + $i}]
                $db eval "INSERT INTO chat_message(account_id, chat_jid, timestamp, [join $names ,])
                    VALUES (\$a, \$chat, \$ts, [join $vals ,])"
            }
        }
    }

    proc done {} {
        variable path
        catch {::pwb::ms destroy}
        catch {::pwb::st destroy}
        foreach f [glob -nocomplain $path*] { catch {file delete $f} }
    }
}

set pwb_sizes {small 20000 big 400000 insane 2000000}

# W01
perf::case W01 {settleRuns at <Ready>, 20 runs in place -- N = rows in the account (over 50 chats at N = 20k, else 500; a tenth rooms)} $pwb_sizes {
    set a [::pwb::store $n]
    for {set d 0} {$d < 20} {incr d} {
        ::pwb::ms absorbUnreadable contact1@example.com \
            [dict create timestamp [expr {1700000000000000 + $d * 86400000000}] server_id u$d origin_id v$d \
                from_jid contact1@example.com] not_for_us
    }
    ::pwb::ms settleRuns
} { ::pwb::ms settleRuns } { ::pwb::done }

# W02
perf::case W02 {unreadableList 50 (a history relay pump), 200 placeholders -- N = rows in the account (over 50 chats at N = 20k, else 500; a tenth rooms)} $pwb_sizes {
    set a [::pwb::store $n]
    ::pwb::rows $a contact2@example.com 200 1700000000000000 {unreadable crypto encryption omemo}
} { ::pwb::ms unreadableList 50 } { ::pwb::done }

# W03
perf::case W03 {TidyRoomChats' three candidate lists, 4 candidate rows -- N = rows in the account (over 50 chats at N = 20k, else 500; a tenth rooms)} $pwb_sizes {
    set a [::pwb::store $n]
    ::pwb::rows $a hall@muc.example.com 2 1700000000000000 {invite {kind room} invite_room hall@muc.example.com}
    ::pwb::rows $a cap@muc.example.com 1 1700000000000000 {raw_xml "<message><captcha xmlns='urn:xmpp:captcha'/></message>"}
    ::pwb::rows $a room9@muc.example.com 1 1700000000000000 {}
} {
    ::pwb::ms selfInviteChats
    ::pwb::ms selfChallengeChats
    ::pwb::ms plainChatsOfRooms
} { ::pwb::done }

# W04
perf::case W04 {adoptAllTransferred of 50 rows with placeholders, then 50 transferLookup misses, in one chat -- N = rows in the account, the chat holding N/50 (N = 20k) or N/500} $pwb_sizes {
    set a [::pwb::store $n]
    ::pwb::rows $a contact1@example.com 50 1700000000000000 {unreadable crypto encryption omemo server_id ph%i origin_id pho%i}
    set handed {}
    for {set i 0} {$i < 50} {incr i} {
        lappend handed [dict merge [::tacky_backup::EmptyRow] [dict create chat_jid contact1@example.com \
            timestamp [expr {1700000001000000 + $i}] from_jid contact1@example.com body handed \
            server_id ph$i origin_id pho$i encryption omemo kind message]]
    }
} {
    ::pwb::ms adoptAllTransferred $handed 7
    for {set i 0} {$i < 50} {incr i} { ::pwb::ms transferLookup contact1@example.com nosuch$i nosuchorigin$i contact1@example.com }
} { ::pwb::done }

# W05
perf::case W05 {50 reactions to messages not stored, in one chat -- N = rows in the account, the chat holding N/50 (N = 20k) or N/500} $pwb_sizes {
    set a [::pwb::store $n]
} {
    for {set i 0} {$i < 50} {incr i} {
        ::pwb::ms applyReaction contact1@example.com nosuch$i carol@example.com carol 0 👍 [expr {1000 + $i}]
    }
} { ::pwb::done }

# W05k: the same over the chat's cap (MaxOrphanReactions, 500): the chat
# holds 600 reactions on its stored rows first, so every orphan filed looks
# for the chat's orphans among all of them.
perf::case W05k {50 reactions to messages not stored, in one chat holding 600 reactions on its stored rows (over the cap of 500) -- N = rows in the account, the chat holding N/50 (N = 20k) or N/500} $pwb_sizes {
    set a [::pwb::store $n]
    set nc [expr {$n <= 20000 ? 50 : 500}]
    for {set j 0} {$j < 600} {incr j} {
        set target s[expr {1 + $nc * ($j / 2)}]
        ::pwb::ms applyReaction contact1@example.com $target r[expr {$j % 2}]@example.com r 0 ❤️ [expr {10 + $j}]
    }
} {
    for {set i 0} {$i < 50} {incr i} {
        ::pwb::ms applyReaction contact1@example.com nosuch$i carol@example.com carol 0 👍 [expr {1000 + $i}]
    }
} { ::pwb::done }

# W06
perf::case W06 {ephemeralNext and ephemeralDue, one live countdown -- N = rows in the account, N/10 of them expired and kept (retracted)} $pwb_sizes {
    set a [::pwb::store $n]
    set db [::pwb::st db]
    $db eval {UPDATE chat_message SET eph_ttl=60, eph_expires=1000, retracted=1 WHERE rowid % 10 = 0}
    set now [clock microseconds]
    ::pwb::rows $a contact3@example.com 1 1700000000000000 [list eph_ttl 60 eph_expires [expr {$now + 3600000000}]]
    set perf::reps 5
} {
    ::pwb::ms ephemeralNext
    ::pwb::ms ephemeralDue $now
} { ::pwb::done }

# W07
perf::case W07 {each room's sealedRows (5 rooms at N = 20k, else 50; 1,000 sealed rows in a 1:1 chat), then a chat of 5 rows cleared -- N = rows in the account (over 50 chats at N = 20k, else 500; a tenth rooms)} $pwb_sizes {
    set a [::pwb::store $n]
    ::pwb::rows $a contact4@example.com 1000 1700000000000000 {unreadable sealed}
    ::pwb::rows $a small@example.com 5 1700000000000000 {}
    set rooms [lrange [lsearch -all -inline $::pwb::chats *?join] 0 49]
} {
    foreach r $rooms { ::pwb::ms sealedRows $r }
    ::pwb::ms clearChat small@example.com
} { ::pwb::done }

# W08
perf::case W08 {the attach tails at each room's settle (5 rooms at N = 20k, else 50) -- N = rows in the account, N/100 of them sent captioned files/albums of ours (500 chats; 50 at N = 20k)} $pwb_sizes {
    set a [::pwb::store $n]
    set db [::pwb::st db]
    $db eval {UPDATE chat_message SET own_id='w'||rowid, attach='state sent form album src_ids {a b} src_pending {}'
        WHERE rowid % 100 = 0}
    set rooms [lrange [lsearch -all -inline $::pwb::chats *?join] 0 49]
    # A tree whose attachWaiting takes a chat (FlushAttachTails $room) asks
    # for the room's; one without reads every chat's at each room's settle.
    set perChat [expr {![catch {::pwb::ms attachWaiting x}]}]
} {
    foreach r $rooms {
        if {$perChat} {
            ::pwb::ms attachSourcesPending $r
            ::pwb::ms attachWaiting $r
        } else {
            ::pwb::ms attachSourcesPending
            ::pwb::ms attachWaiting
        }
    }
} { ::pwb::done }

# W09
perf::case W09 {the hole sweep of a complete forward catch-up's settle, one hole per chat -- N = rows in the account (over 50 chats at N = 20k, else 500; a tenth rooms)} $pwb_sizes {
    set a [::pwb::store $n]
    set db [::pwb::st db]
    foreach c $::pwb::chats {
        $db eval {INSERT INTO chat_message(account_id, chat_jid, timestamp, kind) VALUES ($a, $c, 1800000000000000, 'hole')}
    }
    set one [expr {![catch {::pwb::ms hole removeAboveArchived 1900000000000000}]}]
} {
    # What SettleCatchup runs in each tree.
    if {$one} {
        ::pwb::ms hole removeAboveArchived 1700000000000000
    } else {
        foreach {jid _} [::pwb::ms newestArchived] {
            if {[string match {*\?join} $jid]} continue
            ::pwb::ms hole removeBetween $jid 1700000000000000 9223372036854775807
        }
    }
} { ::pwb::done }

# W10
perf::case W10 {100 module_prefix reads -- N/10 = keys of the module (N = 20k: 2,000 keys), 1,000 message rows} $pwb_sizes {
    set a [::pwb::store 1000]
    set k [expr {$n / 10}]
    set v [encoding convertto utf-8 [string repeat s 200]]
    set ops {}
    for {set i 0} {$i < $k} {incr i} {
        lappend ops [::tacky::core::storage::op_module_put $a omemo session/peer$i@example.com/[expr {$i % 7}] $v]
        if {[llength $ops] >= 5000} { ::pwb::st commit $ops; set ops {} }
    }
    if {[llength $ops]} { ::pwb::st commit $ops }
} {
    for {set i 0} {$i < 100} {incr i} { ::pwb::st module_prefix $a omemo session/peer[expr {$i * 7}]@example.com/ }
} { ::pwb::done }

# W11
perf::case W11 {a sealed backup export of the account (peak RSS on stderr) -- N = rows in the account (over 50 chats at N = 20k, else 500; a tenth rooms)} $pwb_sizes {
    set key [::tacky::core::keyring::random 32]
    set a [::pwb::store $n $key]
    set ::tacky_backup::Argon2 {m 8 t 1 p 1}
    set accounts $::pwb::path-accounts.db
    set s [tacky_store %AUTO% -path $accounts -rawkey $key]
    set acc [$s account_id juliet@example.com]
    $s commit [list [::tacky::core::storage::op_account_settings $acc -enabled 1 -password pw]]
    $s destroy
    # The export reads the files through connections of its own.
    ::pwb::ms destroy
    ::pwb::st destroy
    # Peak RSS from here (Linux: 5 resets VmHWM).
    catch {set fh [open /proc/self/clear_refs w]; puts -nonewline $fh 5; close $fh}
} {
    tacky_backup export $::pwb::path.aimbak pw \
        [dict create accounts.db $accounts juliet@example.com.aps $::pwb::path] -rawkey $key
} {
    if {![catch {open /proc/self/status} fh]} {
        regexp {VmHWM:\s+(\d+)} [read $fh] -> kb
        close $fh
        ::pwb::say W11 rows $n rss_mb [expr {$kb / 1024}] file_mb [expr {[file size $::pwb::path.aimbak] / 1048576}]
    }
    foreach f [glob -nocomplain $accounts* $::pwb::path.aimbak] { file delete $f }
    ::pwb::done
}

# W12
perf::case W12 {purgeKept with 300 kept files, a third still shown -- N = rows in the account, N/20 of them with a file} $pwb_sizes {
    set a [::pwb::store $n]
    set db [::pwb::st db]
    $db transaction {
        for {set i 0} {$i < 300} {incr i} {
            set u https://up.example.com/k$i/file.jpg
            set atts [list [dict create url $u]]
            $db eval {INSERT INTO message_revision(account_id, chat_jid, target_ts, ts, kind, attachments)
                VALUES ($a, 'contact1@example.com', $i, 1, 'edit', $atts)}
            if {$i % 3 == 0} {
                $db eval {UPDATE chat_message SET attachments=$atts WHERE rowid = $i * 50 + 1}
            }
        }
        $db eval {UPDATE chat_message SET attachments='{url https://up.example.com/other/x.jpg}'
            WHERE rowid % 20 = 0 AND attachments = ''}
    }
} { ::pwb::ms purgeKept } { ::pwb::done }
