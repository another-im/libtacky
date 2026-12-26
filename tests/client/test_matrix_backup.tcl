# tacky_matrixbackup (tacky/xmpp/networks/matrix/matrixbackup.tcl): Matrix's
# server-side key backup (m.megolm_backup.v1.curve25519-aes-sha2) through the
# gateway's <backup/> (docs/protocol/matrix-e2e-0.md, "Key backup"), on the
# fixture of matrix_fixture.tcl: juliet's devices c and e, the fake gateway
# at mx.example (::mxg::BackupOn 1 gives it the homeserver's /room_keys
# store) and bob behind it with two devices of real Olm and Megolm.
# protocols: olm
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::matrixfixture
package require tacky::olm
package require tacky::xmpp::matrix

set ::mxg::common [::mxg::makeEnv {} {set ::mxg::BackupOn 1}]
# Only on the binding: the stand-in has no `tacky::olm backup`.
testConstraint olmBinding [expr {!$::tacky::olm::standin::active}]

namespace eval ::mxg::bk {}
# c up alone: registered, cross-signed, its backup made.
proc ::mxg::bk::upC {} { ::mxg::up c; ::mxg::pump }
# e up after c, hearing everything from now on.
proc ::mxg::bk::upE {} {
    set ::mxg::Deaf [lsearch -all -inline -not -exact $::mxg::Deaf e]
    e conn fire_ready 0
    ::mxg::pump
}
# c's seeds' entry in the sync store handed to e, as e reads it once
# sealed to it.
proc ::mxg::bk::seal {from to} {
    ::mxg::syncTo $from $to secret matrix-secrets
    ::mxg::pump
}
# The backup iqs a client sent: {type op} each.
proc ::mxg::bk::iqs {cl} {
    lmap s [::mxg::sent $cl backup] {
        list [xsearch $s -get @type] [dict get [lindex [dict get [lindex [dict get $s children] 0] children] 0] tag]
    }
}
proc ::mxg::bk::sessions {} {
    set n 0
    dict for {room ss} [dict getdef $::mxg::BkKeys $::mxg::BkCur {}] { incr n [dict size $ss] }
    return $n
}
# The KeyBackupData of (room, sid) on the gateway, opened with SECRET: the
# BackupSessionData, typed.
proc ::mxg::bk::open {secret room sid} {
    set kbd [dict get $::mxg::BkKeys $::mxg::BkCur $room $sid]
    set sd [::mxg::M jget $kbd session_data]
    ::mxg::M jparse [encoding convertfrom utf-8 [::tacky::olm backup decrypt $secret \
        [::mxg::M jval $sd ephemeral] [::mxg::M jval $sd mac] [::mxg::M jval $sd ciphertext]]]
}
# Bob writes TEXT in ROOM under a new session shared with c's device only.
proc ::mxg::bk::sayToC {room text} {
    ::mxg::peer::rotate BOBPHONEAA $room
    ::mxg::peer::outbound BOBPHONEAA $room 1 [list [::mxg::devOf c]]
    ::mxg::pump
    set ev [::mxg::peer::say BOBPHONEAA $room $text {} 0]
    ::mxg::pump
    return $ev
}

# ---- making the backup and filling it ----------------------------------------------

test matrix-backup-the-first-device-makes-it-and-puts-every-session-up \
    {c, cross-signed and finding no backup, makes one: its auth_data the public key of a fresh key, signed by the account's master key; bob's room key and c's own outbound session go up, each session_data opening with the key to the session's export at its first index; status ready with every session backed up} \
    {*}$::mxg::common -constraints olmBinding -body {
        ::mxg::bk::upC
        set room [::mxg::dm]
        ::mxg::peer::say BOBPHONEAA $room "hello"
        ::mxg::pump
        c message send -chat $::mxg::BOBJID -body "hi bob"
        ::mxg::pump
        set v [dict get $::mxg::BkVersions $::mxg::BkCur]
        set auth [dict get $v auth]
        set mpub [dict get [c matrix own_keys] master_key]
        set secret [::tacky::olm backup recovery_secret [c matrix backup_recovery_key]]
        set st [c matrix backup_status]
        set opened {}
        dict for {sid kbd} [dict get $::mxg::BkKeys $::mxg::BkCur $room] {
            set p [::mxg::bk::open $secret $room $sid]
            set h [::tacky::olm inbound import [::mxg::M jval $p session_key]]
            lappend opened [expr {[::tacky::olm inbound id $h] eq $sid}] [::mxg::M jval $p algorithm] \
                [::mxg::M jval $kbd first_message_index]
            ::tacky::olm inbound free $h
        }
        list [dict get $v algorithm] \
            [expr {[::mxg::M jval $auth public_key] eq [::tacky::olm backup public $secret]}] \
            [::mxg::M verify_json $auth $::mxg::ME ed25519:$mpub $mpub] \
            [::mxg::bk::sessions] $opened \
            [dict get $st state] [dict get $st enabled] [dict get $st key_held] [dict get $st backed_up] \
            [dict get $st total] [expr {[dict get $st version] eq $::mxg::BkCur}] [dict get $st error] \
            [regexp {^Es\S\S( \S{4}){11}$} [c matrix backup_recovery_key]]
    } -result {m.megolm_backup.v1.curve25519-aes-sha2 1 1 2 {1 m.megolm.v1.aes-sha2 0 1 m.megolm.v1.aes-sha2 0} ready 1 1 2 2 1 {} 1}

test matrix-backup-the-key-rides-in-the-sealed-secrets-and-a-new-device-restores-by-itself \
    {e comes up after c; bob's message is for c only, so e keeps a placeholder (c deaf, nobody answers a key request); the seeds' sync store entry carries <backup version key/>: e takes the seeds and the key, restores once from the backup and the placeholder decrypts in place} \
    {*}$::mxg::common -constraints olmBinding -body {
        ::mxg::bk::upC
        set room [::mxg::dm]
        ::mxg::bk::upE
        ::mxg::bk::sayToC $room "before e had a key"
        set out [list [dict get [lindex [::mxg::rows e $::mxg::BOBJID] 0] unreadable] \
            [dict get [e matrix backup_status] key_held]]
        lappend ::mxg::Deaf c
        lassign [::mxg::secrets c] ts b
        lappend out [expr {[xsearch $b -get @version] eq $::mxg::BkCur}] \
            [string length [binary decode base64 [xsearch $b -get @key]]]
        set ::_emitted {}
        ::mxg::bk::seal c e
        set row [lindex [::mxg::rows e $::mxg::BOBJID] 0]
        set ev [lindex [lmap e [::mxg::events matrix <BackupChanged>] { if {[dict get $e -restored] == 0} continue; set e }] 0]
        lappend out [dict get $row body] [dict get $row unreadable] [dict get $ev -restored] \
            [dict get [e matrix backup_status] state] [dict get [e matrix backup_status] key_held] \
            [expr {[e matrix backup_recovery_key] eq [c matrix backup_recovery_key]}] \
            [llength [lsearch -all [::mxg::bk::iqs e] {set version}]]
    } -result {matrix_key 0 1 32 {before e had a key} {} 1 ready 1 1 0}

# The Fable review of r13, H1: a session_data is not authenticated (anyone
# holding the backup's public key, the gateway among them, can write one),
# so a session restored from it vouches for no device.
test matrix-backup-a-restored-session-vouches-for-no-device \
    {bob's session restored on e from the backup is bound to no device (no mxid, marked backup), the row it opens reads sender_fp backup and is served untrusted_sender, where c's row of the same message (its key over Olm) names bob's phone; e withholds its backup's copy from c's key request (m.unavailable), never forwarding it as a verified device's} \
    {*}$::mxg::common -constraints olmBinding -body {
        ::mxg::bk::upC
        set room [::mxg::dm]
        ::mxg::bk::upE
        ::mxg::bk::sayToC $room "restored, unvouched"
        lappend ::mxg::Deaf c
        ::mxg::bk::seal c e
        set sid [lindex [dict keys [dict get $::mxg::BkKeys $::mxg::BkCur $room]] 0]
        set rec [e matrix Get megolm_in/$room/$sid]
        set erow [lindex [::mxg::rows e $::mxg::BOBJID] 0]
        set crow [lindex [::mxg::rows c $::mxg::BOBJID] 0]
        set em [lindex [e message messagestore get ids $::mxg::BOBJID [list [dict get $erow timestamp]]] 0]
        set cm [lindex [c message messagestore get ids $::mxg::BOBJID [list [dict get $crow timestamp]]] 0]
        e matrix Query [list $::mxg::ME] {apply {ok {}}}
        ::mxg::pump
        set cdev [::mxg::devOf c]
        e matrix trust -mxid $::mxg::ME -device $cdev -trust verified -compared_key [::mxg::edOf $cdev]
        set ::mxg::Events {}
        e matrix OnKeyRequest $::mxg::ME $cdev [::mxg::M jobj action [::mxg::M jstr request] \
            requesting_device_id [::mxg::M jstr $cdev] request_id [::mxg::M jstr r1] \
            body [::mxg::M jobj algorithm [::mxg::M jstr m.megolm.v1.aes-sha2] room_id [::mxg::M jstr $room] \
                session_id [::mxg::M jstr $sid]]]
        ::mxg::pump
        set types [lmap x $::mxg::Events { if {[lindex $x 0] ne "todevice"} continue; lindex $x 3 }]
        list [dict get $erow body] [dict get $rec mxid] [dict get $rec device] [dict get $rec backup] \
            [dict get $em sender_fp] [dict getdef $em untrusted_sender 0] \
            [expr {[dict get $cm sender_fp] eq [dict get [::mxg::peer::id BOBPHONEAA] ed25519]}] \
            [dict getdef $cm untrusted_sender 0] $types
    } -result {{restored, unvouched} {} {} 1 backup 1 1 0 m.room_key.withheld}

test matrix-backup-a-restored-session-gives-way-to-its-senders-room-key \
    {e holds bob's session from the backup only (unbound, marked backup); bob's phone then sends e the room key of that session over Olm: the record is his phone's now (bound, no backup mark), and the row opened under the backup's copy is re-marked with his phone's key} \
    {*}$::mxg::common -constraints olmBinding -body {
        ::mxg::bk::upC
        set room [::mxg::dm]
        ::mxg::bk::upE
        ::mxg::bk::sayToC $room "later shared"
        lappend ::mxg::Deaf c
        ::mxg::bk::seal c e
        set sid [lindex [dict keys [dict get $::mxg::BkKeys $::mxg::BkCur $room]] 0]
        set before [e matrix Get megolm_in/$room/$sid]
        set fpBefore [::mxg::field e $::mxg::BOBJID sender_fp]
        ::mxg::peer::outbound BOBPHONEAA $room 1
        ::mxg::pump
        set after [e matrix Get megolm_in/$room/$sid]
        list [dict get $before mxid] [dict get $before backup] [dict get $after mxid] [dict get $after device] \
            [dict get $after backup] $fpBefore \
            [expr {[::mxg::field e $::mxg::BOBJID sender_fp] eq [list [dict get [::mxg::peer::id BOBPHONEAA] ed25519]]}]
    } -result {{} 1 @bob:matrix.org BOBPHONEAA 0 backup 1}

test matrix-backup-a-restore-leaves-the-key-request-open \
    {e asked its verified device c for bob's session and nobody answered yet; the backup's copy filed on e cancels nothing (no request_cancellation goes to c), and c's answer, when it comes, replaces the copy with c's vouched forward and re-marks the row} \
    {*}$::mxg::common -constraints olmBinding -body {
        ::mxg::bk::upC
        set room [::mxg::dm]
        ::mxg::bk::upE
        ::mxg::bk::sayToC $room "asked of c"
        set cdev [::mxg::devOf c]
        set edev [::mxg::devOf e]
        c matrix Query [list $::mxg::ME] {apply {ok {}}}
        e matrix Query [list $::mxg::ME $::mxg::BOB] {apply {ok {}}}
        ::mxg::pump
        c matrix trust -mxid $::mxg::ME -device $edev -trust verified -compared_key [::mxg::edOf $edev]
        e matrix trust -mxid $::mxg::ME -device $cdev -trust verified -compared_key [::mxg::edOf $cdev]
        lappend ::mxg::Deaf c
        set ::mxg::Events {}
        e matrix request_keys -jid $::mxg::BOBJID
        ::mxg::pump
        ::mxg::bk::seal c e
        set actions [lmap x $::mxg::Events {
            lassign $x what - dev type content from
            if {$what ne "todevice" || $type ne "m.room_key_request" || $from ne $edev} continue
            ::mxg::M jval $content action
        }]
        set sid [lindex [dict keys [dict get $::mxg::BkKeys $::mxg::BkCur $room]] 0]
        set mid [dict get [e matrix Get megolm_in/$room/$sid] backup]
        set fpMid [::mxg::field e $::mxg::BOBJID sender_fp]
        # c hears the request now and answers it.
        set ::mxg::Deaf [lsearch -all -inline -not -exact $::mxg::Deaf c]
        c matrix OnKeyRequest $::mxg::ME $edev [::mxg::M jobj action [::mxg::M jstr request] \
            requesting_device_id [::mxg::M jstr $edev] request_id [::mxg::M jstr r1] \
            body [::mxg::M jobj algorithm [::mxg::M jstr m.megolm.v1.aes-sha2] room_id [::mxg::M jstr $room] \
                session_id [::mxg::M jstr $sid]]]
        ::mxg::pump
        set after [e matrix Get megolm_in/$room/$sid]
        list $actions $mid $fpMid [dict get $after backup] [dict get $after forwarded] \
            [expr {[::mxg::field e $::mxg::BOBJID sender_fp] eq [list [dict get [::mxg::peer::id BOBPHONEAA] ed25519]]}]
    } -result {request 1 backup 0 1 1}

test matrix-backup-a-restored-row-takes-its-senders-live-edit \
    {a row e opened from the backup (sender_fp backup) names no identity a correction must match: bob's m.replace of it, under a session he shares with e over Olm, corrects it} \
    {*}$::mxg::common -constraints olmBinding -body {
        ::mxg::bk::upC
        set room [::mxg::dm]
        ::mxg::bk::upE
        set ev [::mxg::bk::sayToC $room "typo"]
        lappend ::mxg::Deaf c
        ::mxg::bk::seal c e
        set before [::mxg::field e $::mxg::BOBJID sender_fp]
        ::mxg::peer::rotate BOBPHONEAA $room
        ::mxg::peer::say BOBPHONEAA $room "* typo fixed" [list {m.new_content} \
            [::mxg::M jobj msgtype [::mxg::M jstr m.text] body [::mxg::M jstr "typo fixed"]] \
            {m.relates_to} [::mxg::M jobj rel_type [::mxg::M jstr m.replace] event_id [::mxg::M jstr $ev]]]
        ::mxg::pump
        list $before [::mxg::shownBodies e $::mxg::BOBJID]
    } -result {backup {{typo fixed}}}

# The Fable review of r13, M6: the backup's copy never replaces a session a
# verified device forwarded, whatever first index the gateway claims.
test matrix-backup-a-restore-never-replaces-a-verified-devices-forward \
    {e holds bob's session from c's m.forwarded_room_key (bound to bob's phone); the gateway re-files it in the backup claiming bob's laptop's Ed25519 key and an index below e's: the restore leaves e's record as it was} \
    {*}$::mxg::common -constraints olmBinding -body {
        ::mxg::bk::upC
        set room [::mxg::dm]
        ::mxg::bk::upE
        ::mxg::bk::sayToC $room "forwarded first"
        set cdev [::mxg::devOf c]
        set edev [::mxg::devOf e]
        c matrix Query [list $::mxg::ME] {apply {ok {}}}
        e matrix Query [list $::mxg::ME $::mxg::BOB] {apply {ok {}}}
        ::mxg::pump
        c matrix trust -mxid $::mxg::ME -device $edev -trust verified -compared_key [::mxg::edOf $edev]
        e matrix trust -mxid $::mxg::ME -device $cdev -trust verified -compared_key [::mxg::edOf $cdev]
        e matrix request_keys -jid $::mxg::BOBJID
        ::mxg::pump
        set sid [lindex [dict keys [dict get $::mxg::BkKeys $::mxg::BkCur $room]] 0]
        set before [e matrix Get megolm_in/$room/$sid]
        set secret [::tacky::olm backup recovery_secret [c matrix backup_recovery_key]]
        set pub [::tacky::olm backup public $secret]
        set p [::mxg::bk::open $secret $room $sid]
        set p [::mxg::M jput $p sender_claimed_keys [::mxg::M jobj ed25519 \
            [::mxg::M jstr [dict get [::mxg::peer::id BOBLAPTOPB] ed25519]]]]
        set kbd [dict get $::mxg::BkKeys $::mxg::BkCur $room $sid]
        set kbd [::mxg::M jput $kbd session_data \
            [::mxg::M jparse [::tacky::olm backup encrypt $pub [encoding convertto utf-8 [::mxg::M jtext $p]]]]]
        dict set ::mxg::BkKeys $::mxg::BkCur $room $sid [::mxg::M jput $kbd first_message_index [::mxg::M jint -1]]
        lappend ::mxg::Deaf c
        e matrix backup_restore -recovery_key [c matrix backup_recovery_key]
        ::mxg::pump
        set after [e matrix Get megolm_in/$room/$sid]
        list [dict get $before mxid] [dict get $before forwarded] [dict get $after mxid] \
            [expr {[dict get $after ed25519] eq [dict get $before ed25519]}] [dict getdef $after backup 0] \
            [dict get [e matrix backup_status] state]
    } -result {@bob:matrix.org 1 @bob:matrix.org 1 0 ready}

test matrix-backup-a-placeholder-is-asked-of-the-backup-by-its-session \
    {once e holds the key, a later message of a session only c has makes e ask the backup for that one session (<keys room session/>) and decrypt it in place} \
    {*}$::mxg::common -constraints olmBinding -body {
        ::mxg::bk::upC
        set room [::mxg::dm]
        ::mxg::bk::upE
        ::mxg::bk::seal c e
        set ev [::mxg::bk::sayToC $room "a later session"]
        set row [lindex [::mxg::rows e $::mxg::BOBJID] end]
        set asked [lmap s [::mxg::sent e backup] {
            set k [xsearch $s backup keys -get node]
            if {$k eq "" || [xsearch $k -get @session] eq ""} continue
            list [xsearch $k -get @room] [string length [xsearch $k -get @session]]
        }]
        list [dict get $row body] [dict get $row unreadable] [expr {$asked eq [list [list $room 43]]}]
    } -result {{a later session} {} 1}

test matrix-backup-a-typed-recovery-key-opens-it-on-a-device-with-nothing-else \
    {e has no seeds and no sealed key: a recovery key with a typo is refused in words ({MATRIX ARG}); one of another backup leaves the state waiting with the reason; c's own restores the placeholder and is kept (key_held)} \
    {*}$::mxg::common -constraints olmBinding -body {
        ::mxg::bk::upC
        set room [::mxg::dm]
        ::mxg::bk::upE
        ::mxg::bk::sayToC $room "for a typed key"
        lappend ::mxg::Deaf c
        set k [c matrix backup_recovery_key]
        # In the first letter: it stands for the prefix every key has. The
        # check on the rest is one byte, which one typo in 256 passes.
        set typo [string replace $k 0 0 F]
        set out [list [::mxg::code {e matrix backup_restore -recovery_key $typo}]]
        e matrix backup_restore -recovery_key [::tacky::olm backup recovery_key [::tacky::olm backup new]]
        ::mxg::pump
        set st [e matrix backup_status]
        lappend out [dict get $st state] [dict get $st key_held] [dict get $st error] \
            [dict get [lindex [::mxg::rows e $::mxg::BOBJID] 0] unreadable]
        e matrix backup_restore -recovery_key [string map {" " ""} $k]
        ::mxg::pump
        set st [e matrix backup_status]
        lappend out [dict get [lindex [::mxg::rows e $::mxg::BOBJID] 0] body] [dict get $st state] \
            [dict get $st key_held] [dict get $st error]
    } -result {{MATRIX ARG} waiting 0 {The recovery key does not open the account's key backup.} matrix_key {for a typed key} ready 1 {}}

test matrix-backup-a-tampered-session-data-is-refused \
    {the gateway knows the public key: a session_data it swaps for another session's export under the same session id is refused by the session's own id, one with its ciphertext altered does not open; the placeholders stay and nothing else is taken} \
    {*}$::mxg::common -constraints olmBinding -body {
        ::mxg::bk::upC
        set room [::mxg::dm]
        ::mxg::bk::upE
        set ev1 [::mxg::bk::sayToC $room "first"]
        set ev2 [::mxg::bk::sayToC $room "second"]
        lappend ::mxg::Deaf c
        set pub [::tacky::olm backup public [::tacky::olm backup recovery_secret [c matrix backup_recovery_key]]]
        set sids [lsort [dict keys [dict get $::mxg::BkKeys $::mxg::BkCur $room]]]
        # Bob's two sessions: c's own outbound one is not there (c sent nothing).
        lassign $sids s1 s2
        # s1's data replaced by a session of the gateway's own making, its
        # export filed under s1.
        set g [::tacky::olm group new]
        set fake [::tacky::olm inbound new [::tacky::olm group session_key $g]]
        set plain [::mxg::M jtext [::mxg::M jobj algorithm [::mxg::M jstr m.megolm.v1.aes-sha2] \
            forwarding_curve25519_key_chain [::mxg::M jarr] sender_claimed_keys [::mxg::M jobj ed25519 \
            [::mxg::M jstr [dict get [::mxg::peer::id BOBPHONEAA] ed25519]]] \
            sender_key [::mxg::M jstr [dict get [::mxg::peer::id BOBPHONEAA] curve25519]] \
            session_key [::mxg::M jstr [::tacky::olm inbound export $fake 0]]]]
        set kbd [dict get $::mxg::BkKeys $::mxg::BkCur $room $s1]
        dict set ::mxg::BkKeys $::mxg::BkCur $room $s1 [::mxg::M jput $kbd session_data \
            [::mxg::M jparse [::tacky::olm backup encrypt $pub [encoding convertto utf-8 $plain]]]]
        # s2's ciphertext with its first block's bytes changed.
        set kbd [dict get $::mxg::BkKeys $::mxg::BkCur $room $s2]
        set ct [::mxg::M jval $kbd session_data ciphertext]
        set ct [string replace $ct 0 3 [expr {[string range $ct 0 3] eq "AAAA" ? "BBBB" : "AAAA"}]]
        dict set ::mxg::BkKeys $::mxg::BkCur $room $s2 [::mxg::M jput $kbd session_data ciphertext [::mxg::M jstr $ct]]
        e matrix backup_restore -recovery_key [c matrix backup_recovery_key]
        ::mxg::pump
        list [::mxg::field e $::mxg::BOBJID unreadable] [e matrix Has megolm_in/$room/$s1] \
            [e matrix Has megolm_in/$room/$s2] [dict get [e matrix backup_status] state]
    } -result {{matrix_key matrix_key} 0 0 ready}

# ---- a gateway without it, bounds, off ---------------------------------------------------

test matrix-backup-a-gateway-without-it-is-no-backup \
    {the gateway answers feature-not-implemented: the state is unavailable after one <version/> get, nothing else is asked, the chat works as before} \
    {*}$::mxg::common -body {
        set ::mxg::BackupOn 0
        ::mxg::bk::upC
        set room [::mxg::dm]
        ::mxg::peer::say BOBPHONEAA $room "no backup here"
        c message send -chat $::mxg::BOBJID -body "fine"
        ::mxg::pump
        set st [c matrix backup_status]
        list [::mxg::bk::iqs c] [dict get $st state] [dict get $st enabled] [dict get $st key_held] \
            [dict get $st backed_up] [::mxg::bodies c $::mxg::BOBJID] \
            [dict get [::mxg::last matrix <BackupChanged>] -state]
    } -result {{{get version}} unavailable 1 0 0 {{no backup here} fine} unavailable}

test matrix-backup-puts-go-in-bounded-batches-and-a-restore-pages \
    {sixty sessions: every put is at most 40000 bytes of JSON (so more than one), all sixty land; e restores them through pages of 25 (more='1', after the last session id)} \
    {*}$::mxg::common -constraints olmBinding -body {
        ::mxg::bk::upC
        set room [::mxg::dm]
        ::mxg::bk::upE
        for {set i 0} {$i < 60} {incr i} {
            ::mxg::peer::rotate BOBPHONEAA $room
            ::mxg::peer::outbound BOBPHONEAA $room 1 [list [::mxg::devOf c]]
            ::mxg::peer::say BOBPHONEAA $room "m$i" {} 0
        }
        ::mxg::pump 400
        set ::mxg::BkPage 25
        lappend ::mxg::Deaf c
        ::mxg::bk::seal c e
        ::mxg::pump 400
        set pages [lmap s [::mxg::sent e backup] {
            set k [xsearch $s backup keys -get node]
            if {$k eq ""} continue
            expr {[xsearch $k -get @after] ne ""}
        }]
        list [expr {[llength $::mxg::BkPuts] >= 2}] [expr {[tcl::mathfunc::max {*}$::mxg::BkPuts] <= 40000}] \
            [::mxg::bk::sessions] [dict get [c matrix backup_status] backed_up] $pages \
            [llength [lsearch -all [::mxg::field e $::mxg::BOBJID unreadable] matrix_key]] \
            [llength [::mxg::rows e $::mxg::BOBJID]]
    } -result {1 1 60 60 {0 1 1} 0 60}

test matrix-backup-disable-deletes-it-and-seals-off \
    {backup_disable: the version is deleted on the gateway, the key forgotten (no recovery key: {MATRIX NO_KEY}), state off, the seeds' entry says <backup state='off'/>, and e taking it makes no backup of its own; backup_enable makes a new one with a new key} \
    {*}$::mxg::common -constraints olmBinding -body {
        ::mxg::bk::upC
        set old [c matrix backup_recovery_key]
        set v1 $::mxg::BkCur
        c matrix backup_disable
        ::mxg::pump
        set out [list $::mxg::BkCur [dict get [c matrix backup_status] state] \
            [dict get [c matrix backup_status] enabled] [::mxg::code {c matrix backup_recovery_key}]]
        lassign [::mxg::secrets c] ts b
        lappend out [xsearch $b -get @state]
        ::mxg::bk::upE
        ::mxg::bk::seal c e
        lappend out [dict get [e matrix backup_status] state] [llength [lsearch -all [::mxg::bk::iqs e] {set version}]]
        c matrix backup_enable
        ::mxg::pump
        lappend out [expr {$::mxg::BkCur ne "" && $::mxg::BkCur ne $v1}] [dict get [c matrix backup_status] state] \
            [expr {[c matrix backup_recovery_key] ne $old}]
    } -result {{} off 0 {MATRIX NO_KEY} off off 0 1 ready 1}

test matrix-backup-a-new-version-elsewhere-stops-the-uploads \
    {another client of the account replaces the backup: c's put gets conflict <wrong-version/>, c asks the version again, finds a key it does not hold and waits (state waiting, the gateway's version named), putting nothing more for the next session} \
    {*}$::mxg::common -constraints olmBinding -body {
        ::mxg::bk::upC
        set room [::mxg::dm]
        # A version c holds no key of becomes current.
        set other [::tacky::olm backup new]
        set id [incr ::mxg::BkSeq]
        dict set ::mxg::BkVersions $id [dict create algorithm m.megolm_backup.v1.curve25519-aes-sha2 \
            auth [::mxg::M jobj public_key [::mxg::M jstr [::tacky::olm backup public $other]]]]
        set ::mxg::BkCur $id
        ::mxg::peer::say BOBPHONEAA $room "after the switch"
        ::mxg::pump
        ::mxg::peer::rotate BOBPHONEAA $room
        ::mxg::peer::say BOBPHONEAA $room "and another session"
        ::mxg::pump
        set st [c matrix backup_status]
        list [dict get $st state] [expr {[dict get $st version] eq $id}] [dict get $st key_held] \
            [::mxg::bk::sessions] [llength [lsearch -all [::mxg::bk::iqs c] {set keys}]] \
            [llength [::mxg::bodies c $::mxg::BOBJID]]
    } -result {waiting 1 1 0 1 2}

# The Fable review of r13, M3: conflict and item-not-found re-ask with a
# back-off, and the device makes a backup unasked once a session.
test matrix-backup-a-put-refused-every-time-backs-off \
    {a gateway answering conflict to every put while its version stays current: c asks the version again once at once, puts once more, then waits the back-off (no third put while nothing else moves), the version made once} \
    {*}$::mxg::common -constraints olmBinding -body {
        ::mxg::bk::upC
        set room [::mxg::dm]
        rename ::mxg::gw::backup ::mxg::bk::realBackup
        proc ::mxg::gw::backup {cl s q to} {
            set op [lindex [dict get $q children] 0]
            if {[xsearch $s -get @type] eq "set" && [dict get $op tag] eq "keys"} {
                ::mxg::answer $cl $s error [j error -type cancel { j conflict -ns urn:ietf:params:xml:ns:xmpp-stanzas }]
                return
            }
            ::mxg::bk::realBackup $cl $s $q $to
        }
        try {
            set before [llength [lsearch -all [::mxg::bk::iqs c] {set keys}]]
            ::mxg::peer::rotate BOBPHONEAA $room
            ::mxg::peer::say BOBPHONEAA $room "refused up"
            ::mxg::pump 400
            set iqs [::mxg::bk::iqs c]
            list [expr {[llength [lsearch -all $iqs {set keys}]] - $before}] \
                [llength [lsearch -all $iqs {set version}]] [llength [::mxg::bodies c $::mxg::BOBJID]]
        } finally {
            rename ::mxg::gw::backup {}
            rename ::mxg::bk::realBackup ::mxg::gw::backup
        }
    } -result {2 1 1}

test matrix-backup-a-vanished-backup-is-made-once-a-session \
    {c made the backup this session; the gateway then answers item-not-found to the version and conflict to every put: c makes no second backup unasked (one <version/> set, the seeds' entry not written again), waits with the reason; backup_enable still makes one} \
    {*}$::mxg::common -constraints olmBinding -body {
        ::mxg::bk::upC
        set room [::mxg::dm]
        set ::mxg::BkVersions {}
        set ::mxg::BkKeys {}
        set ::mxg::BkCur ""
        lassign [::mxg::secrets c] ts0
        ::mxg::peer::rotate BOBPHONEAA $room
        ::mxg::peer::say BOBPHONEAA $room "gone"
        ::mxg::pump 400
        lassign [::mxg::secrets c] ts1
        set st [c matrix backup_status]
        set out [list [llength [lsearch -all [::mxg::bk::iqs c] {set version}]] [expr {$ts1 == $ts0}] \
            [dict get $st state] [dict get $st error]]
        c matrix backup_enable
        ::mxg::pump
        lappend out [llength [lsearch -all [::mxg::bk::iqs c] {set version}]] [dict get [c matrix backup_status] state]
    } -result {1 1 waiting {The key backup failed: the backup is not there.} 2 ready}

test matrix-backup-none-is-made-before-the-secrets-were-read \
    {the gateway has no backup and the seeds' entry was not read yet, which may name one or say off: none is made, and the state is waiting; once it was read, one is} \
    {*}$::mxg::common -constraints olmBinding -body {
        ::mxg::bk::upC
        set ::mxg::BkVersions {}
        set ::mxg::BkKeys {}
        set ::mxg::BkCur ""
        set out {}
        mock_rename ::tacky_matrix_secrets SecretsWereRead SecretsWereRead.real
        mock_proc ::tacky_matrix_secrets SecretsWereRead {} { return 0 }
        try {
            c matrix backup_enable
            ::mxg::pump
            lappend out [dict size $::mxg::BkVersions] [dict get [c matrix backup_status] state]
        } finally {
            mock_rename ::tacky_matrix_secrets SecretsWereRead {}
            mock_rename ::tacky_matrix_secrets SecretsWereRead.real SecretsWereRead
        }
        c matrix backup_enable
        ::mxg::pump
        lappend out [dict size $::mxg::BkVersions] [dict get [c matrix backup_status] state]
    } -result {0 waiting 1 ready}

# The Fable review of r13, M4: a disable wins over a create in flight.
test matrix-backup-a-disable-wins-over-a-create-in-flight \
    {c's create of a backup (backup_enable, the gateway's backup gone) is on its way when the user disables it: the create's answer is not taken (state off, no key held, the seeds' entry still off) and the version it made is deleted on the gateway} \
    {*}$::mxg::common -constraints olmBinding -body {
        ::mxg::bk::upC
        set ::mxg::BkVersions {}
        set ::mxg::BkKeys {}
        set ::mxg::BkCur ""
        rename ::mxg::gw::backup ::mxg::bk::realBackup
        set ::mxg::bk::Held {}
        proc ::mxg::gw::backup {cl s q to} {
            set op [lindex [dict get $q children] 0]
            if {[xsearch $s -get @type] eq "set" && [dict get $op tag] eq "version"} {
                lappend ::mxg::bk::Held [list $cl $s $q $to]
                return
            }
            ::mxg::bk::realBackup $cl $s $q $to
        }
        try {
            c matrix backup_enable
            ::mxg::pump
            c matrix backup_disable
            ::mxg::pump
            set held $::mxg::bk::Held
            set ::mxg::bk::Held {}
            foreach h $held { ::mxg::bk::realBackup {*}$h }
            ::mxg::pump
        } finally {
            rename ::mxg::gw::backup {}
            rename ::mxg::bk::realBackup ::mxg::gw::backup
        }
        lassign [::mxg::secrets c] ts b
        set st [c matrix backup_status]
        list [llength $held] [dict get $st state] [dict get $st key_held] \
            [xsearch $b -get @state] [dict size $::mxg::BkVersions] $::mxg::BkCur
    } -result {1 off 0 off 0 {}}

# ---- chats between XMPP accounts stay out ------------------------------------------------

# A chat of juliet's with ROMEO, no Matrix user, in Megolm on CL, with a
# session of ours and one of his: its room id.
proc ::mxg::bk::xmppChat {cl} {
    set chat romeo@montague.lit
    set room [$cl matrix TakeNative $chat 1]
    $cl matrix Outbound $room
    set g [::tacky::olm group new]
    $cl matrix OnRoomKey @romeo:montague.lit DEV [dict create curve25519 [string repeat A 43] ed25519 [string repeat B 43]] \
        [::mxg::M room_key $room [::tacky::olm group id $g] [::tacky::olm group session_key $g]] 0
    $cl matrix AddPending $room waits $chat {$w1} K
    ::mxg::pump
    return $room
}
# How often anything CL wrote to the gateway names ROOM, or a session of it.
proc ::mxg::bk::named {cl room} {
    set names [list $room waits {*}[lmap k [$cl matrix Keys megolm_in/$room/*] { string range $k [string length megolm_in/$room/] end }]]
    set n 0
    foreach s [::mxg::sent $cl backup] { foreach w $names { if {[string first $w $s] >= 0} { incr n } } }
    return $n
}

test matrix-backup-a-chat-between-xmpp-accounts-is-never-named-there \
    {c has a Megolm chat with romeo, no Matrix user, and bob's Matrix DM: the DM's sessions go up; romeo's room and its sessions are in no request of the backup, not in what goes up, nor in the restore, nor as a line that waits asks for its key; the status counts what is meant to go up} \
    {*}$::mxg::common -constraints olmBinding -body {
        ::mxg::bk::upC
        set room [::mxg::dm]
        set native [::mxg::bk::xmppChat c]
        ::mxg::peer::say BOBPHONEAA $room "hello"
        ::mxg::pump
        c message send -chat $::mxg::BOBJID -body "hi bob"
        ::mxg::pump
        c matrix backup_restore
        ::mxg::pump
        c matrix MaybeRequest $native waits 1
        ::mxg::pump
        set st [c matrix backup_status]
        list [llength [c matrix Keys megolm_in/$native/*]] [::mxg::bk::named c $native] \
            [expr {[dict keys [dict get $::mxg::BkKeys $::mxg::BkCur]] eq [list $room]}] \
            [dict get $st backed_up] [dict get $st total] [::mxg::bk::sessions]
    } -result {2 0 1 2 2 2}

test matrix-backup-the-first-key-of-an-xmpp-chat-stays-out-before-its-chat-is-known \
    {romeo's room key comes before any line of his: the device knows no such chat, and the key stays out all the same, as his address and ours make that room's id; a key of a Matrix room not heard of goes up, as before} \
    {*}$::mxg::common -constraints olmBinding -body {
        ::mxg::bk::upC
        c matrix NoteJid @romeo:montague.lit romeo@montague.lit
        set native [::tacky::xmpp::megolm::dm_room_id juliet@capulet.lit romeo@montague.lit]
        set g [::tacky::olm group new]
        c matrix OnRoomKey @romeo:montague.lit DEV [dict create curve25519 [string repeat A 43] ed25519 [string repeat B 43]] \
            [::mxg::M room_key $native [::tacky::olm group id $g] [::tacky::olm group session_key $g]] 0
        ::mxg::pump
        set out [list [c matrix KeyCount megolm_in] [::mxg::bk::sessions]]
        set room [::mxg::dm]
        ::mxg::peer::outbound BOBPHONEAA $room
        ::mxg::pump
        lappend out [::mxg::bk::sessions] [::mxg::bk::named c $native]
    } -result {1 0 1 0}

test matrix-backup-what-an-older-version-put-up-stays-and-the-rest-of-it-restores \
    {a backup on which an older version put romeo's chat beside bob's: a device that restores it has bob's lines; the version is the same, nothing on it is deleted or replaced, and romeo's room is named in no request} \
    {*}$::mxg::common -constraints olmBinding -body {
        ::mxg::bk::upC
        set room [::mxg::dm]
        ::mxg::bk::upE
        ::mxg::bk::sayToC $room "before e had a key"
        set v $::mxg::BkCur
        set native [::mxg::bk::xmppChat e]
        dict set ::mxg::BkKeys $v $native old [::mxg::M jobj first_message_index [::mxg::M jint 0]]
        lappend ::mxg::Deaf c
        ::mxg::bk::seal c e
        foreach cl {c e} { $cl conn fire_disconnect gone; $cl conn fire_ready 0 }
        ::mxg::pump
        list [::mxg::bodies e $::mxg::BOBJID] [expr {$::mxg::BkCur eq $v}] [dict exists $::mxg::BkKeys $v $native old] \
            [lsearch -all -inline [concat [::mxg::bk::iqs c] [::mxg::bk::iqs e]] {set delete}] [::mxg::bk::named e $native]
    } -result {{{before e had a key}} 1 1 {} 0}

test matrix-backup-a-restore-the-user-asks-for-brings-xmpp-chats-back-too \
    {an older version put romeo's session up beside bob's. e restores by itself: bob's alone, romeo's room named in nothing. The user asks for a restore: romeo's line that waited reads, and nothing of his is put up again. Where the backup holds no more than bob's, the same press names romeo's room in nothing} \
    {*}$::mxg::common -constraints olmBinding -body {
        ::mxg::bk::upC
        set room [::mxg::dm]
        ::mxg::bk::upE
        ::mxg::bk::sayToC $room "bob's"
        lappend ::mxg::Deaf c
        ::mxg::bk::seal c e
        set native [::mxg::bk::xmppChat e]
        set out [list [::mxg::bodies e $::mxg::BOBJID]]
        e matrix backup_restore
        ::mxg::pump
        lappend out [::mxg::bk::named e $native]
        # Romeo's session, as an older version sealed it, and his line.
        set g [::tacky::olm group new]
        set sid [::tacky::olm group id $g]
        set id [dict create curve25519 [string repeat A 43] ed25519 [string repeat B 43]]
        set h [::tacky::olm inbound new [::tacky::olm group session_key $g]]
        set rec [dict create pickle [binary encode base64 [::tacky::olm inbound to_bytes $h]] sender_key [string repeat A 43] \
            ed25519 [string repeat B 43] mxid "" device "" forwarded 0]
        set bk [set [lindex [e matrixgateway info vars Backup] 0]]
        lassign [$bk KeyData $native $sid $rec [$bk B public]] first kbd
        dict set ::mxg::BkKeys $::mxg::BkCur $native $sid $kbd
        set ct [::tacky::olm group encrypt $g [encoding convertto utf-8 [::mxg::M megolm_wrap $native m.room.message \
            [::mxg::M jobj msgtype [::mxg::M jstr m.text] body [::mxg::M jstr "romeo's"] net.process-one.xmpp-id [::mxg::M jstr r1]]]]]
        e conn feed [j message -type chat -from romeo@montague.lit/x -to [::mxg::full e] -id r1 {
            j event -ns $::mxg::NS -type m.room.encrypted -body [::mxg::M jtext [::mxg::M megolm_event [string repeat A 43] DEV $sid $ct]]
            j origin-id -ns urn:xmpp:sid:0 -id r1
        }]
        ::mxg::pump
        lappend out [lindex [::mxg::field e romeo@montague.lit unreadable] 0]
        e conn fire_disconnect gone
        e conn fire_ready 0
        ::mxg::pump
        lappend out [::mxg::bk::named e $native] [lindex [::mxg::field e romeo@montague.lit unreadable] 0]
        set n [llength $::mxg::BkPuts]
        e matrix backup_restore
        ::mxg::pump
        lappend out [::mxg::bodies e romeo@montague.lit] [lindex [::mxg::field e romeo@montague.lit sender_fp] 0] \
            [expr {[llength $::mxg::BkPuts] - $n}] [dict get [e matrix backup_status] state]
    } -result {bob's 0 matrix_key 0 matrix_key romeo's backup 0 ready}

test matrix-backup-our-own-devices-key-of-an-xmpp-chat-stays-out-before-its-chat-is-known \
    {our other device's room key for its chat with romeo, a contact, comes before any line of that chat, and so does a forward whose owner we do not know: neither goes up, nor is the room named; our other device's key for bob's DM does} \
    {*}$::mxg::common -constraints olmBinding -body {
        ::mxg::bk::upC
        [c store] commit [list [::tacky::core::storage::op_roster_put [c account_id] romeo@montague.lit -subscription both -name Romeo]]
        set native [::tacky::xmpp::megolm::dm_room_id juliet@capulet.lit romeo@montague.lit]
        set id [dict create curve25519 [string repeat A 43] ed25519 [string repeat B 43]]
        set room [::mxg::dm]
        foreach {where fwd} [list $native 0 $native 1 $room 0] {
            set g [::tacky::olm group new]
            set sid [::tacky::olm group id $g]
            set key [::mxg::M room_key $where $sid [::tacky::olm group session_key $g]]
            if {$fwd} {
                set in [::tacky::olm inbound new [::tacky::olm group session_key $g]]
                set key [::mxg::M forwarded_room_key $where $sid [::tacky::olm inbound export $in 0] [string repeat A 43] [string repeat B 43]]
            }
            c matrix OnRoomKey $::mxg::ME OTHERDEV $id $key $fwd
        }
        ::mxg::pump
        list [c matrix KeyCount megolm_in] [::mxg::bk::sessions] [::mxg::bk::named c $native]
    } -result {3 1 0}

cleanupTests
