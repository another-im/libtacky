# The message store writes what it wrote: a fixed run of calls of every
# method that writes, over four chats, and then every table row for row. An
# older and a newer version open one store, so a change of the store's code
# that is no change of its rows has to leave these sums as they are; one that
# is meant to change them says so by changing them here, with the reason in
# its commit.
#
# The run is made of a list of kinds (Kinds) and a random number generator of
# its own with a fixed seed; ids come from a counter, time from the frozen
# clock, days are UTC's. A table's sum is of its rows in the order of its key,
# each the columns that are not empty, 0 or the column's default, so a column
# added later and left alone changes nothing. Stamps the clock gave are
# rounded to the second of the step: how often a method asks the time is its
# own business. Of the answers, those of the writers are summed too.
package require tcltest
namespace import ::tcltest::*
package require tacky::xmpp::client

namespace eval ::same {
    variable T0 1700000000000000
    variable Chats {bob@x.example eve@x.example room@muc.example?join room@muc.example/nick}
}

# --- the generator ---------------------------------------------------------

proc ::same::rnd {n} {
    variable Seed
    set Seed [expr {($Seed * 1103515245 + 12345) & 0x7fffffff}]
    expr {($Seed >> 8) % $n}
}
proc ::same::pick {l} { lindex $l [rnd [llength $l]] }

proc ::same::call {args} {
    variable Answers
    variable Errors
    if {[catch {::same_ms {*}$args} r]} {
        lappend Errors "[lrange $args 0 1]: $r"
        set r "error"
    }
    append Answers [lindex $args 0] = $r \n
    return $r
}

# A stored message row's stamp of $chat, a random one of the newest twenty; "".
proc ::same::some {chat {where 1}} {
    set l [[::same_st db] eval "SELECT timestamp FROM chat_message WHERE chat_jid=\$chat AND kind='message'
        AND $where ORDER BY timestamp DESC LIMIT 20"]
    if {![llength $l]} { return "" }
    pick $l
}
proc ::same::col {chat ts c} {
    [::same_st db] onecolumn "SELECT $c FROM chat_message WHERE chat_jid=\$chat AND timestamp=\$ts"
}
# One of a row's ids.
proc ::same::id_of {chat ts} {
    foreach c {server_id origin_id own_id} {
        set v [col $chat $ts $c]
        if {$v ne "" && [rnd 2]} { return $v }
    }
    if {$v ne ""} { return $v }
    col $chat $ts server_id
}

# A message dict as message.tcl makes one.
proc ::same::message {chat} {
    variable N
    variable Now
    incr N
    set room [string match *?join $chat]
    set who [expr {$room ? "nick[rnd 4]" : "phone"}]
    set m [dict create chat_jid $chat timestamp [expr {$Now - [rnd 4] * 250000}] \
        from_jid [if {$room} {string cat room@muc.example/$who} else {string cat $chat}] \
        from_resource $who body "message $N [pick {hello again {} https://up.example/a.jpg}]" \
        server_id s$N origin_id o$N own_id "" raw_xml "<message id='o$N'/>" \
        encryption [pick {"" omemo omemo openpgp}]]
    if {$room} { dict set m occupant_id occ-$who }
    switch -- [rnd 14] {
        0 { dict set m own_id w$N; dict set m from_jid me@x.example; dict set m origin_id w$N }
        1 { dict set m own_id w$N; dict set m from_jid me@x.example; dict set m origin_id w$N
            dict set m server_id ""; dict set m server_status pending }
        2 { dict set m thread t[rnd 3] }
        3 { dict set m attachments [list [dict create url https://up.example/$N.png name $N.png mime image/png size 7]] }
        4 { dict set m server_id "" }
        5 { dict set m reply_id o[expr {max(1, $N - 3)}]; dict set m reply_to $chat }
        6 { dict set m eph_ttl [pick {5 86400}] }
        7 { dict set m unreadable [pick {sealed unknown_sender not_for_us}] }
        8 { dict set m mentions_me 1; dict set m spoiler 1; dict set m spoiler_hint hint$N }
        9 { dict set m wire_id x$N; dict set m attach_to o[expr {max(1, $N - 1)}] }
        10 { dict set m invite [dict create kind [pick {room call}] room r$N@muc.example id i$N] }
        11 { dict set m poll {question q options {{id 1 text a}}}; dict set m quick {actions {{id a1 label x}} responses {}} }
    }
    return $m
}

# --- the kinds of step, each with its weight --------------------------------

set ::same::Kinds {
    page 10 live 14 again 6 edit 6 editlate 2 retract 3 revert 3 react 8 orphan 4 patch 3
    ack 5 fail 3 retry 2 remote 4 reader 3 ownread 4 hole 5 relocate 2 caption 2
    run 6 unrun 3 opened 4 hidden 2 upload 3 direct 2 expire 3 alias 2 reconcile 5
    name 3 columns 4 delete 2 clear 1 move 1 policy 1 thread 2 again_unread 3 handed 2 invite 2 mark 3 wipe 1
}

proc ::same::step {kind} {
    variable N
    variable Now
    variable Chats
    variable Last
    set chat [pick $Chats]
    set ts [some $chat]
    switch -- $kind {
        page {
            set l {}
            for {set i [expr {2 + [rnd 5]}]} {$i > 0} {incr i -1} { lappend l [message $chat] }
            set l [lsort -command {apply {{a b} { expr {[dict get $a timestamp] - [dict get $b timestamp]} }}} $l]
            if {[rnd 3] == 0} { lset l 0 [dict merge [lindex $l 0] {before_stored 1}] }
            call store $l
        }
        live { set Last [message $chat]; call store [list [dict merge $Last {live 1}]] }
        again {
            # A copy: the same ids, another stanza-id, or its words alone.
            set m $Last
            switch -- [rnd 4] {
                1 { dict set m server_id again$N }
                2 { dict set m server_id ""; dict set m origin_id "" }
                3 { dict set m timestamp [expr {[dict get $m timestamp] + 40000}]; dict set m server_id late$N }
            }
            call store [list $m]
        }
        edit - editlate {
            if {$ts eq ""} return
            incr N
            call applyEditAt $chat $ts "edited $N" <e$N/> [expr {$kind eq "edit" ? $Now : $ts + 5}] \
                [dict create encryption [pick {"" omemo}] sender_fp fp$N omemo_profiles [pick {"" v2 legacy}] \
                    columns [pick {{} {mentions {{begin 0 end 2 uri xmpp:a@x}}} {spans {}} {poll {question q2 options {}}}}]] \
                [pick {server local}]
            call addAlias $chat e$N [id_of $chat $ts]
        }
        retract { if {$ts ne ""} { call applyRetractAt $chat $ts $Now [pick {"" mod@x}] [pick {"" spam}] } }
        revert {
            if {$ts eq ""} return
            if {[rnd 2]} {
                set before [call editStateAt $chat $ts]
                call applyEditAt $chat $ts "mine $N" <m/> $Now {encryption {} sender_fp {}} local
                call revertEditAt $chat $ts $Now $before [expr {$Now + 1}]
            } else {
                set before [call retractStateAt $chat $ts]
                if {$before eq ""} return
                call applyRetractAt $chat $ts $Now
                call revertRetractAt $chat $ts $before
            }
        }
        react {
            if {$ts eq ""} return
            set who [pick {a b me}]
            call applyReaction $chat [id_of $chat $ts] $who $who [expr {$who eq "me"}] [pick {{A} {A B} {}}] \
                [expr {$Now - [rnd 3] * 1000000}] [pick {server local}] {} [pick {"" - a@x}]
        }
        orphan {
            incr N
            call applyReaction $chat [pick [list o[expr {$N + 2}] nobody$N]] a a 0 C $Now
        }
        patch {
            call addPendingPatch $chat o[expr {$N + 1 + [rnd 3]}] [pick {edit retract sources}] $Now \
                [dict create sender_key k[rnd 2] body p$N await_info [rnd 2]]
            if {[rnd 2]} { call takePendingPatches $chat [list o$N s$N] } else { call takeAwaitingPatches $chat }
        }
        ack { call confirmByOwnIds [list w$N w[expr {$N - 1}] w[expr {$N - 2}]] }
        fail { call markFailed $chat w[expr {$N - [rnd 6]}] [pick {delivery encrypt}] [rnd 2] "words $N" }
        retry { if {$ts ne ""} { call [pick {retryPending unsend}] $chat $ts } }
        remote {
            if {[rnd 3]} { set ts [some $chat "own_id != ''"] }
            if {$ts eq ""} return
            call markRemoteStatus $chat [id_of $chat $ts] [pick {delivered read}]
        }
        reader { call noteReader $chat r[rnd 5] nick[rnd 5] real@x $Now $Now; call markReadUpTo $chat $Now }
        ownread { if {$ts ne ""} { call [pick {markOwnRead markOwnRead markTransferredRead}] $chat $ts } }
        hole {
            if {$ts eq ""} return
            switch -- [rnd 5] {
                0 - 1 { call "hole add" $chat [pick {older newer}] $ts }
                2 { call "hole remove" $chat [pick {older newer}] $ts }
                3 { call "hole removeBetween" $chat [expr {$ts - 9000000}] $ts }
                4 { call "hole removeAboveArchived" $ts }
            }
        }
        relocate { if {$ts ne ""} { call relocate $chat $ts [expr {$ts + [pick {-700 0 700 5000000}]}] } }
        caption {
            set to [some $chat]
            if {$ts ne "" && $to ne $ts} { call foldCaption $chat $ts [pick [list $to 0]] }
        }
        run {
            incr N
            call absorbUnreadable $chat [dict create timestamp [expr {$Now - [rnd 2] * 86400000000}] server_id s$N \
                origin_id o$N from_jid $chat from_resource p unreadable_live [rnd 2]] [pick {not_for_us crypto unknown_sender}]
        }
        unrun {
            # The message a run counts comes readable, or for another reason.
            if {[rnd 2]} { call recountAbsorbed $chat s$N crypto; call countedLive $chat s$N; return }
            set m [message $chat]
            foreach {k v} [list server_id s[expr {$N - 1}] origin_id o[expr {$N - 1}] encryption omemo unreadable ""] { dict set m $k $v }
            call store [list $m]
            call takeReleased
            call settleRuns
        }
        opened {
            set ts [some $chat "unreadable IN ('sealed','unknown_sender','waiting')"]
            if {$ts eq ""} return
            call sealedOpened $chat $ts [dict merge [message $chat] {body opened unreadable {} encryption omemo}]
        }
        hidden {
            set ts [some $chat "unreadable != ''"]
            if {$ts eq ""} return
            switch -- [rnd 4] {
                0 { call sealedHide $chat $ts [rnd 2] }
                1 { call placeholderReason $chat $ts crypto "cannot be read" }
                2 { call foldPlaceholder $chat $ts }
                3 { call waitingOver $chat $ts unreadable:ns <r/> }
            }
        }
        upload {
            incr N
            set own [dict merge [message $chat] [list own_id w$N origin_id w$N server_id "" from_jid me@x.example \
                server_status uploading attachments [list [dict create path /tmp/$N url "" name f mime image/png]]]]
            call store [list $own]
            if {[rnd 2]} {
                call markUploaded $chat w$N https://up.example/u$N <u/> [list [dict create url https://up.example/u$N mime image/png]]
            } else {
                call markUploadFailed $chat w$N "no room" [pick {upload cancelled}]
                if {[rnd 2]} { call markUploading $chat w$N; call failStaleUploads }
            }
        }
        direct {
            if {$ts eq ""} return
            call setP2pRow $chat $ts -body b$N -fail_reason expired -thread t9
            call clearFailReason $chat $ts
            call failStaleP2pOffers
        }
        expire {
            if {$ts eq ""} return
            foreach d [lrange [call ephemeralDue $Now] 0 1] { call expireRow [lindex $d 0] [lindex $d 1] }
            call ephemeralFromStamp $chat
        }
        alias { if {$ts ne ""} { call addAlias $chat al$N [id_of $chat $ts] } }
        reconcile {
            call reconcile $chat [pick [list s$N new$N]] [pick [list w$N ""]] o$N $Now occ-n [rnd 2] [rnd 2]
        }
        name {
            if {$ts eq ""} return
            incr N
            switch -- [rnd 5] {
                0 { call nameRow $chat $ts named$N }
                1 { call adoptArchiveId $chat ad$N [col $chat $ts origin_id] [col $chat $ts from_jid] [col $chat $ts body] }
                2 { call adoptArchiveIdNear $chat ad$N [col $chat $ts from_jid] [col $chat $ts body] $ts }
                3 { call markArchivedOwn $chat [col $chat $ts server_id] mine$N occ-me }
                4 { call demote $chat [col $chat $ts server_id] }
            }
        }
        columns {
            if {$ts eq ""} return
            switch -- [rnd 10] {
                0 { call setAttach $chat $ts {state wait src_ids {}} }
                1 { call setLinkMetadata $chat $ts {{url https://up.example/a title t}} }
                2 { call setEncryption $chat $ts openpgp }
                3 { call setSenderFp $chat $ts pgp:$N }
                4 { call setOmemoProfiles $chat $ts {v2 legacy}; call setOmemoLeftOut $chat $ts a@x }
                5 { call setMentionsMe $chat $ts [rnd 2] }
                6 { call setPoll $chat $ts {question q closed 1} }
                7 { call setFailText $chat $ts words }
                8 { call applyQuickAt $chat $ts {actions {{id b label y}}} $Now [pick {server local}] }
                9 { call dropFiles $chat $ts {} }
            }
        }
        delete { if {$ts ne ""} { call deleteRows $chat [list [col $chat $ts id]] } }
        clear { call clearChat eve@x.example }
        move { call moveChat room@muc.example/nick room@muc.example/other; call moveChat room@muc.example/other room@muc.example/nick }
        policy { if {[rnd 3]} { call setNotifyPolicy $chat [rnd 2] [rnd 2] } else { call dropNotifyPolicy $chat } }
        thread { call markThreadRead $chat t[rnd 3] $Now; call setThreadTitle $chat t[rnd 3] $Now "title $N" }
        again_unread {
            if {$ts eq ""} return
            call [pick {setUnreadAgain setUnreadAgain lowerUnreadAgain}] $chat $ts [pick {mention late changed}]
            if {[rnd 3] == 0} { call clearUnreadAgain $chat $ts }
        }
        handed {
            incr N
            set row [dict create]
            foreach c $::tacky_backup::RowColumns { dict set row $c "" }
            call adoptAllTransferred [list [dict merge $row [list chat_jid $chat timestamp $Now kind message encryption omemo \
                server_id s$N origin_id o$N from_jid $chat body handed$N reply_fallback 0]]] 77
        }
        invite {
            set ts [some $chat "invite != ''"]
            if {$ts eq ""} return
            call setInviteState $chat $ts [pick {accepted declined}]
            if {[rnd 2]} { call redactInvite $chat $ts "an invitation" "" }
        }
        mark { call noteArchiveTs $chat $Now }
        wipe { call ClearDelete eve@x.example }
    }
}

# What the dice seldom or never throw, once each in a chat of its own, in an
# order that has something for every statement to do.
proc ::same::scene {} {
    variable Now
    set c scene@x.example
    set room scene@muc.example?join
    set t [expr {$Now + 1000000000}]
    set n 0
    foreach more {
        {} {} {} {own_id c4 server_id {} server_status pending} {attachments {{p2p 1 url {} name d}} server_id {} origin_id {}}
        {own_id c6 server_id {} server_status pending} {server_id {} origin_id {} body "the same words"}
        {unreadable not_for_us encryption omemo} {unreadable crypto encryption omemo server_id {}}
        {encryption unreadable:ns body "no way to read"} {encryption unreadable:ns body "no way to read"}
        {unreadable matrix_key encryption matrix} {unreadable matrix_key encryption matrix} {unreadable matrix_key encryption matrix}
        {encryption matrix sender_fp backup} {unreadable sealed encryption omemo} {invite {kind room room q@muc.example}}
        {mentions_me 1} {own_id c19 reply_id zz reply_to a@x}
    } {
        incr n
        call store [list [dict merge [dict create chat_jid $c timestamp [at $n] from_jid $c from_resource p body "scene $n" \
            server_id cs$n origin_id co$n own_id "" raw_xml <c$n/> encryption ""] $more]]
    }
    call store [list [dict create chat_jid $room timestamp [at 1] from_jid scene@muc.example/me from_resource me body r \
        server_id "" origin_id "" own_id rw1 raw_xml <r/> occupant_id ""]]
    # Holes, each way they go.
    call "hole add" $c older [at 2]
    call "hole remove" $c older [at 2]
    call "hole add" $c older [at 3]
    call "hole removeBetween" $c [at 2] [at 3]
    call "hole add" $c newer [at 19]
    call "hole add" $c older [at 19]
    call store [lmap k {18 19 30} { dict create chat_jid $c timestamp [at $k] from_jid $c from_resource p body "scene $k" \
        server_id cs$k origin_id co$k own_id "" raw_xml "" encryption "" }]
    # A pending send corrected, then confirmed at another stamp; one failed that was read.
    call applyEditAt $c [at 4] "corrected" <e/> [at 5] {encryption {} sender_fp {} spoiler {1 hint} reply {co1 scene@x.example}} local
    call store [list [dict create chat_jid $c timestamp [expr {[at 4] + 77}] from_jid me@x.example from_resource r body x \
        server_id cs4 origin_id c4 own_id c4 raw_xml "" encryption ""]]
    call markFailed $c c6 delivery 0 words
    call setFailText $c [at 6] "other words"
    call setRawXml $c c6 <again/>
    call markRemoteStatus $c c6 delivered
    call rowAt $c [at 6]
    call unsend $c [at 6]
    call markFailed $c c4 delivery 1 words
    call setFailText $c [expr {[at 4] + 77}] "refused again"
    call failStaleP2pOffers
    call adoptArchiveIdNear $c near1 $c "the same words" [at 7]
    call applyEditAt $c [at 1] "with a file" <f/> [at 9] {encryption {} sender_fp {} columns {attachments {{url https://up.example/f.pdf mime application/pdf}}}}
    call editPassed $c [expr {[at 4] + 77}] [at 40]
    # Unread again as a mention, then for less.
    call markOwnRead $c [at 18]
    call setUnreadAgain $c [at 2] mention
    call lowerUnreadAgain $c [at 2] changed
    # Our reaction made here, passed by a server's stamp, gone out in clear.
    call applyReaction $c cs1 me@x.example me 1 A [at 20] local {} me@x.example 1
    call reactionPassed $c cs1 [at 50]
    call ownReactionClear $c cs1
    foreach k {1 2 3 4 5 6} { call applyReaction $c none$k r[expr {$k % 2}] r 0 A [at $k] }
    foreach k {1 2 3 4 5 6 7 8} { call addPendingPatch $c none$k edit [at $k] [dict create sender_key p[expr {$k % 3}] body b$k] }
    foreach k {9 10 11} { call addPendingPatch $c none$k retract [at $k] {} }
    call takePendingPatches $c {none7 none8 none10}
    # Runs: one counted live that its archive names, one counted anew, one handed over.
    foreach {k how id} {21 not_for_us "" 22 unknown_sender cu22 23 crypto cu23} {
        call absorbUnreadable $c [dict create timestamp [at $k] server_id $id origin_id cuo$k from_jid $c] $how
    }
    call absorbUnreadable $c [dict create timestamp [at 21] server_id cu21 origin_id cuo21 from_jid $c] not_for_us
    call recountAbsorbed $c cu22 crypto
    call demote $c cu22
    set row [dict create]
    foreach k $::tacky_backup::RowColumns { dict set row $k "" }
    foreach {k sid oid} {8 cs8 x8 9 "" co9 23 cu23 cuo23} {
        call adoptTransferred [dict merge $row [list chat_jid $c timestamp [at $k] kind message encryption omemo server_id $sid \
            origin_id $oid from_jid $c body "from another device" reply_fallback 0]] 5
    }
    # The placeholders of other encryptions.
    call foreignWaits $c [at 10] ns
    call rowAt $c [at 10]
    call foreignStays $c [at 10] ns "still no way"
    call matrixWaits $c [at 11] ns "waiting for the key"
    call matrixOpened $c [at 12] opened fp <o/> co1 {location {lat 1 lon 2} sticker 0 mentions {}}
    call matrixPlaceholderText $c [at 13] "withheld"
    call matrixHandled $c [at 13]
    call matrixHide $c [at 14]
    call matrixRemarked $c [at 15] fp15
    call sealedClassify $c [at 16] crypto "cannot be read"
    call setInvite $c [at 17] {kind room room q@muc.example folded 1}
    call foldCaption $c [at 18] [at 1]
    call reconcile $room rs1 rw1 "" [at 1] occ-me 0 1
    # A chat of another encryption's rows put away, then one cleared whole.
    set d other@x.example/r
    foreach k {1 2} { call store [list [dict create chat_jid $d timestamp [at $k] from_jid $d from_resource r body d$k server_id ds$k \
        origin_id do$k own_id "" raw_xml "" encryption [lindex {otr omemo} $k-1]]] }
    call absorbUnreadable $d [dict create timestamp [at 3] server_id du3 origin_id duo3 from_jid $d] crypto
    call noteArchiveTs $d [at 3]
    call store [list [dict create chat_jid $d timestamp [at 4] from_jid $d from_resource r body d4 server_id ds4 origin_id do4 own_id "" raw_xml "" encryption otr]]
    call archiveForeign $d
    set e whole@x.example
    foreach k {1 2} { call store [list [dict create chat_jid $e timestamp [at $k] from_jid $e from_resource r body e$k server_id es$k \
        origin_id eo$k own_id "" raw_xml "" encryption ""]] }
    call noteArchiveTs $e [at 3]
    call markOwnRead $e [at 1]
    call noteReader $e $e "" "" [at 1] [at 2]
    call store [list [dict create chat_jid $e timestamp [at 5] from_jid $e from_resource r body e5 server_id es5 origin_id eo5 own_id "" raw_xml "" encryption ""]]
    call clearChat $e
    # What an older version kept for its scheduler.
    set db [::same_st db]
    set held [dict create body "in an hour" from_jid me@x.example from_resource r server_id "" raw_xml "" encryption "" own_id sc1]
    $db eval {CREATE TABLE scheduled_message (account_id INTEGER, chat_jid TEXT, origin_id TEXT, state TEXT, at_us INTEGER, msg TEXT)}
    set at1 [at 60]
    $db eval {INSERT INTO scheduled_message SELECT id, 'sched@x.example', 'sc1', 'released', $at1, $held FROM accounts LIMIT 1}
    dict set held own_id ""
    dict set held attachments {{url {} name f.png}}
    dict set held _paths /tmp/f.png
    $db eval {INSERT INTO scheduled_message SELECT id, 'sched@x.example', 'sc2', 'held', $at1 + 1, $held FROM accounts LIMIT 1}
    call adoptScheduled
    append ::same::Answers [$db onecolumn {SELECT count(*) FROM sqlite_master WHERE name='scheduled_message'}]
}
proc ::same::at {k} { expr {$::same::T0 + 90000000000000 + $k * 10000000} }

# Run after each step of the dice.
set ::same::After {}

# With `preserve_history` off: what is deleted then, and leaves nothing.
proc ::same::scene_off {} {
    set c off@x.example
    foreach k {1 2 3 4} {
        call store [list [dict create chat_jid $c timestamp [at $k] from_jid $c from_resource p body "off $k" server_id f$k \
            origin_id fo$k own_id "" raw_xml "" encryption "" thread app[expr {$k == 3}] media [expr {$k == 3 ? "webxdc" : ""}] \
            attachments [list [dict create url https://up.example/off$k mime image/png]] eph_ttl [expr {$k == 2 ? 5 : 0}]]]
        call applyReaction $c f$k a a 0 A [at $k]
        call addAlias $c fe$k f$k
    }
    set db [::same_st db]
    $db eval {INSERT INTO webxdc_instance(account_id, chat_jid, instance) SELECT id, $c, 'app1' FROM accounts LIMIT 1}
    $db eval {INSERT INTO webxdc_update(account_id, chat_jid, instance, serial) SELECT id, $c, 'app1', 1 FROM accounts LIMIT 1}
    set ts [at 1]
    # Left by a time the switch was on.
    foreach k {1 3} {
        set ts [at $k]
        $db eval {INSERT INTO message_revision(account_id, chat_jid, target_ts, ts, kind, body, attachments)
            SELECT id, $c, $ts, $ts, 'original', 'was', '{url https://up.example/was}' FROM accounts LIMIT 1}
        $db eval {INSERT INTO message_archive(account_id, chat_jid, timestamp, archived_at, row)
            SELECT id, $c, $ts, 0, 'body was' FROM accounts LIMIT 1}
        $db eval {INSERT INTO message_patch(account_id, chat_jid, target_id, kind, ts, patch)
            SELECT id, $c, 'f' || $k, 'edit', $ts, '' FROM accounts LIMIT 1}
    }
    call expireRow $c [at 2]
    call deleteRows $c [list [col $c [at 3] id]]
    call applyRetractAt $c [at 4] [at 9]
    foreach {t clocked} $::same::Tables {
        append ::same::Answers $t [table $db $t $clocked]
    }
    append ::same::Answers [$db eval {SELECT count(*) FROM webxdc_instance}] [$db eval {SELECT count(*) FROM webxdc_update}]
    call purgeKept
}

# --- the sums --------------------------------------------------------------

# The tables a chat's history is in, with the columns that are read off the
# clock by the step.
set ::same::Tables {
    chat_message {} message_reaction {} message_patch {} message_alias {} message_revision {}
    message_archive archived_at message_deleted deleted_at chat_own_read {} chat_archive_mark {}
    chat_notify {} chat_reader read_at chat_unreadable_msg {} module_state {}
}

proc ::same::table {db t clocked} {
    set out {}
    set defaults [dict create]
    foreach {name def} [$db eval {SELECT name, dflt_value FROM pragma_table_info($t)}] {
        dict set defaults $name [string trim $def ']
    }
    set order [expr {$t in {chat_unreadable_msg} ? "chat_jid, timestamp, rowid"
        : [join [$db eval {SELECT name FROM pragma_table_info($t) WHERE pk > 0 ORDER BY pk}] ", "]}]
    $db eval "SELECT * FROM $t ORDER BY $order" r {
        set row {}
        foreach c [lsort $r(*)] {
            set v $r($c)
            if {$c eq "account_id" || $v in {"" 0} || $v eq [dict get $defaults $c]} continue
            if {$c in $clocked} { set v [expr {$v / 1000000}] }
            # An archived row holds a column dict: its columns by name.
            if {$t eq "message_archive" && $c eq "row"} {
                set v [concat {*}[lmap {k x} [lsort -stride 2 $v] { if {$x in {"" 0}} continue; list $k $x }]]
            }
            lappend row $c $v
        }
        lappend out $row
    }
    return $out
}

proc ::same::sum {text} {
    string range [binary encode hex [::tacky::crypto::digest sha-256 [encoding convertto utf-8 $text]]] 0 15
}

# The run: $steps steps from $seed -> {table {rows sum} ... answers sum}.
proc ::same::run {seed steps {keep 1}} {
    variable Seed $seed N 0 Now $::same::T0 Answers "" Errors {} Last ""
    variable Kinds
    variable Tables
    set bag [concat {*}[lmap {k w} $Kinds { lrepeat $w $k }]]
    set tz [expr {[info exists ::env(TZ)] ? [list $::env(TZ)] : {}}]
    set ::env(TZ) UTC0
    tacky::clock freeze $Now
    set ids 0
    rename ::tacky::core::storage::new_message_id ::same::real_id
    set ::same::Ids 0
    proc ::tacky::core::storage::new_message_id {db} { return id[incr ::same::Ids] }
    tacky_store create ::same_st
    # The caps, low enough to be met.
    set caps {MaxOrphanReactions 4 MaxOrphanReactionsPerSender 2 MaxPendingPatches 6 MaxPendingPerSender 2}
    foreach {v n} $caps { lappend was $v [set ::tacky_messagestore::$v]; set ::tacky_messagestore::$v $n }
    # With preserve_history off there has to be a client to say so; it
    # knows nothing else.
    set client ""
    if {!$keep} {
        set client ::same_client
        proc ::same_client {args} { if {[lindex $args 0] eq "bus"} return; error "no [lindex $args 0]" }
        rename ::tacky_setting_get ::same::real_get
        proc ::tacky_setting_get {client key {default ""}} { expr {$key eq "preserve_history" ? "0" : $default} }
    }
    tacky_messagestore create ::same_ms -store ::same_st -account [::same_st account_id me@x.example] -client $client
    try {
        set Last [message bob@x.example]
        # Each kind once first, then as they fall.
        for {set i 0} {$i < $steps} {incr i} {
            incr Now 7000000
            tacky::clock shift 7000
            set k [expr {$i < 40 ? "live" : [pick $bag]}]
            set at [expr {$i - 40}]
            if {$at >= 0 && $at < [llength $Kinds] / 2} { set k [lindex $Kinds [expr {$at * 2}]] }
            step $k
            uplevel #0 $::same::After
        }
        if {$keep} { scene } else { scene_off }
        set out {}
        foreach {t clocked} $Tables {
            set rows [table [::same_st db] $t $clocked]
            lappend out $t [list [llength $rows] [sum [join $rows \n]]]
            set ::same::Dump($t) $rows
        }
        lappend out answers [sum $Answers]
    } finally {
        ::same_ms destroy
        foreach {v n} $was { set ::tacky_messagestore::$v $n }
        if {!$keep} {
            rename ::same_client {}
            rename ::tacky_setting_get {}
            rename ::same::real_get ::tacky_setting_get
        }
        ::same_st destroy
        rename ::tacky::core::storage::new_message_id {}
        rename ::same::real_id ::tacky::core::storage::new_message_id
        tacky::clock thaw -drop
        if {[llength $tz]} { set ::env(TZ) [lindex $tz 0] } else { unset ::env(TZ) }
    }
    return $out
}

# On a difference: `::same::Dump(TABLE)` after ::same::run SEED STEPS is the
# table's rows, to compare with the same of the code before.
foreach {seed keep want} {
    1 1 {
        chat_message        {332 ea75749bde245c07}
        message_reaction    {52 bdfe24004f5488cf}
        message_patch       {13 47ecc9a73caa87ab}
        message_alias       {33 7c016e4da09e1b55}
        message_revision    {126 d32159fa468812ac}
        message_archive     {15 f0dd7cd892fbaa5d}
        message_deleted     {26 59e8d6190c49b9f0}
        chat_own_read       {5 39c93ecd04b063ef}
        chat_archive_mark   {4 95b0f935f809a607}
        chat_notify         {2 9b47d56c947fc029}
        chat_reader         {11 9fe97c55e5fda975}
        chat_unreadable_msg {33 63153d1180c261b4}
        module_state        {20 87aef6adac53844f}
        answers             7564c4c2afe7024b
    }
    20261225 1 {
        chat_message        {351 253198a397bd36dc}
        message_reaction    {43 137d46ed978c720a}
        message_patch       {13 b7bf97fdc0e54bf6}
        message_alias       {46 aa529c98732224e7}
        message_revision    {150 37a7142bc98e5b04}
        message_archive     {16 7392ba6e7ad1870e}
        message_deleted     {29 5c209ebbf1fe86b7}
        chat_own_read       {4 03eac4f59413e494}
        chat_archive_mark   {3 105d2835ff524265}
        chat_notify         {3 25693bf27a49a074}
        chat_reader         {8 8e9dee63a6d13617}
        chat_unreadable_msg {33 dc6ac1be91ca81f8}
        module_state        {15 4431f7d376117186}
        answers             f5e52da08edb70fa
    }
    77 0 {
        chat_message        {359 abc44e4f9acdb012}
        message_reaction    {41 610f6bf67347f43c}
        message_patch       {11 a36f9ccbd05adb07}
        message_alias       {33 400996320953f283}
        message_revision    {0 e3b0c44298fc1c14}
        message_archive     {0 e3b0c44298fc1c14}
        message_deleted     {25 56072a62a73fe4eb}
        chat_own_read       {3 8d410f83d15e509e}
        chat_archive_mark   {3 ab3c1d1c3c7b15a2}
        chat_notify         {3 3a11f0f201898a5e}
        chat_reader         {7 ad937d5c87833b19}
        chat_unreadable_msg {30 b741b92dd67fe1f7}
        module_state        {22 41fa37d4713a1199}
        answers             317cc692ef165cf8
    }
} {
    test store-same-rows-seed-$seed-preserve-$keep {after the same 1,000 writes every table holds the rows it held, and the writers answered what they answered} -body {
        set got [::same::run $seed 1000 $keep]
        list $::same::Errors [lmap {t v} $got w [dict values $want] { if {$v eq $w} continue; list $t $v }]
    } -result {{} {}}
}

# The unread tally a chat has kept (messagestore KeepTallies) against the
# count of its rows, for every chat after every write of the same dice, each
# with a write straight to a table beside it (another module's, a
# migration's), one in five undone by its transaction; and that most were
# kept ones.
proc ::same::straight {} {
    variable Chats
    variable Now
    set db [::same_st db]
    set chat [pick $Chats]
    set other [pick $Chats]
    set ts [some $chat [pick {1 "unreadable != ''"}]]
    set on [rnd 2]
    set word [pick {"" x}]
    set c [pick {attached_ts call own_id retracted unreadable unreadable_live notice transferred_from
        mentions_me thread unread_again timestamp chat_jid kind read point gone run norun runs alone alone2 noalone live}]
    if {$ts eq ""} return
    switch -- $c {
        attached_ts - retracted - unreadable_live - transferred_from - mentions_me {
            $db eval "UPDATE chat_message SET $c=\$on WHERE chat_jid=\$chat AND timestamp=\$ts"
        }
        call - own_id - notice { $db eval "UPDATE chat_message SET $c=\$word WHERE chat_jid=\$chat AND timestamp=\$ts" }
        unreadable {
            set word [pick {"" crypto}]
            $db eval {UPDATE chat_message SET unreadable=$word WHERE chat_jid=$chat AND timestamp=$ts}
        }
        thread {
            if {$on} { ::same_ms markThreadRead $chat t0 $Now; ::same_ms unreadTally $chat }
            set word [pick {"" t0 t1}]
            $db eval {UPDATE chat_message SET thread=$word WHERE chat_jid=$chat AND timestamp=$ts}
        }
        unread_again { set word [pick {"" late mention}]; $db eval {UPDATE chat_message SET unread_again=$word WHERE chat_jid=$chat AND timestamp=$ts} }
        timestamp { $db eval {UPDATE OR IGNORE chat_message SET timestamp=timestamp - 5000000000 WHERE chat_jid=$chat AND timestamp=$ts} }
        chat_jid { $db eval {UPDATE OR IGNORE chat_message SET chat_jid=$other WHERE chat_jid=$chat AND timestamp=$ts} }
        kind { $db eval {UPDATE chat_message SET kind='hole' WHERE chat_jid=$chat AND timestamp=$ts} }
        read { $db eval {UPDATE chat_own_read SET read_ts=$ts WHERE chat_jid=$chat} }
        point { $db eval {UPDATE OR IGNORE chat_own_read SET chat_jid=$other WHERE chat_jid=$chat} }
        gone { $db eval {DELETE FROM chat_own_read WHERE chat_jid=$chat} }
        run { $db eval {INSERT INTO chat_unreadable_msg (account_id, chat_jid, timestamp, live) SELECT id, $chat, $ts, 1 FROM accounts LIMIT 1} }
        runs { $db eval {UPDATE chat_unreadable_msg SET live=1 - live WHERE chat_jid=$chat} }
        norun { $db eval {DELETE FROM chat_unreadable_msg WHERE chat_jid=$chat} }
        alone - alone2 {
            set key "$chat\nt0"
            if {$c eq "alone"} { ::same_ms markThreadRead $chat t0 $ts }
            $db eval {UPDATE module_state SET value=CAST($Now AS BLOB) WHERE module='thread_read' AND key=$key}
        }
        noalone { $db eval {DELETE FROM module_state WHERE module='thread_read'} }
        live {
            ::same_ms store [list [dict merge [message $chat] {unreadable crypto unreadable_live 1 encryption omemo own_id "" origin_id "" server_id "" notice x}]]
        }
    }
}

proc ::same::tallies {} {
    variable Chats
    variable Now
    variable Wrong
    variable Kept
    set db [::same_st db]
    if {[rnd 5] == 0} {
        catch {$db transaction {
            step [pick {live page retract ownread clear thread again_unread run}]
            straight
            foreach c $Chats { ::same_ms unreadTally $c }
            error undone
        }}
    }
    if {[rnd 2]} straight
    foreach c $Chats {
        incr Kept [$db onecolumn {SELECT count(*) FROM unread_tally WHERE chat_jid=$c}]
        set got [::same_ms unreadTally $c]
        set want [::same_ms CountUnread $c]
        if {$got ne $want} { lappend Wrong [list $c $got $want] }
    }
}
test store-same-tallies-kept-are-the-counts {the unread tally kept on the connection is the count of the rows after each of 3,000 writes, rolled-back ones among them, and stands through the messages that only add to it} -setup {
    set ::same::Wrong {}
    set ::same::Kept 0
    set ::same::From $::tacky_messagestore::TallyKeptFrom
    set ::tacky_messagestore::TallyKeptFrom 0
    set ::same::After ::same::tallies
} -cleanup {
    set ::same::After {}
    set ::tacky_messagestore::TallyKeptFrom $::same::From
} -body {
    ::same::run 4242 1500
    ::same::run 99 1500 0
    list [llength $::same::Wrong] [lindex $::same::Wrong 0] [expr {$::same::Kept > 3000 ? "kept" : $::same::Kept}] $::same::Errors
} -result {0 {} kept {}}

test store-tally-of-a-chat-never-read-is-counted-once {in a chat with many unread the tally after each new message moves by one with nothing counted again, and a chat with few keeps none} -setup {
    tacky_store create ::same_st
    tacky_messagestore create ::same_ms -store ::same_st -account [::same_st account_id me@x.example]
} -cleanup {
    ::same_ms destroy
    ::same_st destroy
} -body {
    proc msg {chat k} {
        dict create chat_jid $chat timestamp [expr {$k * 1000000}] from_jid $chat from_resource p body b$k \
            server_id s$k origin_id o$k own_id "" raw_xml "" encryption ""
    }
    ::same_ms store [lmap k [lseq 1 150] { msg busy@x $k }]
    ::same_ms store [list [msg calm@x 1]]
    set ::counted 0
    oo::objdefine ::same_ms method CountUnread {chat} { incr ::counted; next $chat }
    oo::objdefine ::same_ms export CountUnread
    set out {}
    foreach chat {busy@x calm@x} {
        set ::counted 0
        ::same_ms unreadTally $chat
        for {set k 200} {$k < 210} {incr k} {
            ::same_ms store [list [msg $chat $k]]
            set t [::same_ms unreadTally $chat]
        }
        lappend out [dict get $t unread] $::counted
    }
    ::same_ms markOwnRead busy@x 205000000
    lappend out [dict get [::same_ms unreadTally busy@x] unread]
} -result {160 1 11 11 4}

test store-tally-sees-another-connections-messages {a tally kept on one connection is counted again once another connection of the same file has written a message, a read point or a deletion} -setup {
    set path [file join [::tcltest::temporaryDirectory] tally-[pid].aps]
    file delete -force $path $path-wal $path-shm
    foreach n {1 2} {
        tacky_store create ::tally_st$n -path $path
        tacky_messagestore create ::tally_ms$n -store ::tally_st$n -account [::tally_st$n account_id me@x.example]
    }
} -cleanup {
    foreach n {1 2} { ::tally_ms$n destroy; ::tally_st$n destroy }
    file delete -force $path $path-wal $path-shm
} -body {
    proc msg {k} {
        dict create chat_jid busy@x timestamp [expr {$k * 1000000}] from_jid busy@x from_resource p body b$k \
            server_id s$k origin_id o$k own_id "" raw_xml "" encryption ""
    }
    ::tally_ms1 store [lmap k [lseq 1 150] { msg $k }]
    set out {}
    foreach write {
        {::tally_ms2 store [list [msg 200]]}
        {::tally_ms2 markOwnRead busy@x 20000000}
        {[::tally_st2 db] eval {DELETE FROM chat_message WHERE timestamp > 140000000}}
        {::tally_ms1 store [list [msg 300]]}
    } {
        ::tally_ms1 unreadTally busy@x
        eval $write
        lappend out [dict get [::tally_ms1 unreadTally busy@x] unread]
    }
    set out
} -result {151 131 120 121}

# Every page call of every chat against its rows dressed one by one.
proc ::same::pages {} {
    variable Chats
    variable Wrong
    variable Seen
    variable Now
    if {[rnd 8]} return
    set chat [pick $Chats]
    set ts [some $chat]
    if {$ts eq ""} return
    # What the dice seldom give: a caption under a file, a thread that a
    # message here roots, a reaction under the id attribute alone, one under
    # a correction's id that came before the correction.
    variable N
    set wired [some $chat "wire_id != ''"]
    if {$wired ne ""} { ::same_ms applyReaction $chat [col $chat $wired wire_id] w w 0 W $Now }
    if {[rnd 2]} { ::same_ms markOwnRead $chat $ts; ::same_ms setUnreadAgain $chat $ts late }
    set id [id_of $chat [some $chat]]
    if {$id ne ""} {
        ::same_ms applyReaction $chat early$N-$Now e e 0 E $Now
        ::same_ms addAlias $chat early$N-$Now $id
    }
    set file [some $chat "attachments != ''"]
    set words [some $chat "attachments = '' AND attached_ts = 0"]
    if {$file ne "" && $words ne ""} { ::same_ms foldCaption $chat $words $file }
    set root [col $chat [some $chat] server_id]
    if {$root ne ""} { [::same_st db] eval {UPDATE chat_message SET thread=$root WHERE chat_jid=$chat AND timestamp=$ts} }
    set stamps [[::same_st db] eval {SELECT timestamp FROM chat_message WHERE chat_jid=$chat AND kind='message' ORDER BY timestamp DESC LIMIT 60}]
    foreach ask [list [list get latest $chat 30] [list get newest $chat 60] [list get before $chat $ts 20] \
            [list get after $chat $ts 20] [list get around $chat $ts 30] [list get latest $chat 30 -thread t1] \
            [list get latest $chat 30 -thread ""] [list get ids $chat $stamps] [list mediaRows $chat "" 30]] {
        set name [lindex $ask 0]
        if {$name eq "get"} { set ask [lreplace $ask 0 1 [lrange $ask 0 1]] }
        set page [::same_ms {*}$ask]
        if {[lindex $ask 0] ni {"get ids" mediaRows}} { set page [dict get $page messages] }
        foreach m $page {
            foreach k {caption_id reactions thread_root_ts reply_body has_history unread_again} {
                if {[dict exists $m $k]} { dict incr Seen $k }
            }
            set alone [::same_ms RowToDict [::same_ms rowAt $chat [dict get $m timestamp]]]
            if {$m ne $alone} { lappend Wrong [list $ask $m $alone] }
        }
    }
}
test store-page-is-its-rows-dressed-one-by-one {a page's messages, by every call that gives one, are field for field those of its rows read alone, over chats with captions, reactions under a correction's id, threads, replies, histories and rows unread again} -setup {
    set ::same::Wrong {}
    set ::same::Seen {}
    set ::same::After ::same::pages
} -cleanup {
    set ::same::After {}
} -body {
    foreach {seed keep} {5 1 6 1 7 0} { ::same::run $seed 1000 $keep }
    list [llength $::same::Wrong] [lindex $::same::Wrong 0] [lsort [dict keys $::same::Seen]]
} -result {0 {} {caption_id has_history reactions reply_body thread_root_ts unread_again}}

cleanupTests
