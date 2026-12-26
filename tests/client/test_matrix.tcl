# tacky_matrix (tacky/xmpp/encryption/olm/matrix.tcl): Matrix end-to-end encryption
# through a gateway speaking https://ns.another.im/matrix-e2e/0
# (docs/protocol/matrix-e2e-0.md), on the fixture of matrix_fixture.tcl: two
# clients on mock connections -- juliet's devices c (balcony) and e (tomb) --
# a fake gateway at mx.example and a scripted Matrix user @bob:matrix.org
# with two devices whose crypto is tacky::olm itself.
# protocols: olm omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::matrixfixture
package require tacky::draftsharness
package require tacky::olm
package require tacky::xmpp::matrix

set ::mxg::common [::mxg::makeEnv]

# ---- registration and keys -------------------------------------------------------

test matrix-publishes-its-keys-and-registers-nothing \
    {at <Ready>: the gateway's disco; the device's item in the account's own node (megolm-0 §2), its id the computed one; the gateway is asked what it is and for the key backup, and given nothing of the device (megolm-0 §10)} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set own [c matrix own_keys]
        set dev [dict get $own device_id]
        set dk [dict get $::mxg::Devices $::mxg::ME $dev]
        set toGw [lmap g $::mxg::Got { dict get [lindex [dict get [lindex $g 1] children] 0] tag }]
        list [regexp {^[A-Z2-7]{16}$} $dev] \
            [dict exists [::mxg::M check_device_keys $dk $::mxg::ME $dev] ed25519] \
            [dict exists $::mxg::Fallback "$::mxg::ME $dev"] \
            [lsort -unique $toGw] [dict get $own mxid] \
            [expr {[dict get $own ed25519] eq [::mxg::M jval $dk keys ed25519:$dev]}] [c matrix A gw]
    } -result [list 1 1 1 {backup query} @juliet:capulet.lit 1 mx.example]

# ---- a DM ------------------------------------------------------------------------------

test matrix-first-send-in-a-new-dm-creates-it-encrypted-and-shares-the-key \
    {message send to bob with no room yet: <encryption/> creates the DM, both users' nodes read, one-time keys claimed, the room key Olm-encrypted to bob's two devices (a <to-device/> message to his JID at the gateway) and to our other device (one to our own bare JID), then the Megolm <event/>; bob reads it; <sent/> confirms the row} \
    {*}$::mxg::common -body {
        ::mxg::up
        set ts [c message send -chat $::mxg::BOBJID -body "hello bob"]
        ::mxg::pump
        set tds [::mxg::sent c to-device]
        set td [lindex $tds 0]
        set rcpts {}
        foreach t $tds {
            foreach d [xsearch $t to-device device -gather @id] { lappend rcpts "[xsearch $t -get @to]/$d" }
        }
        set row [lindex [::mxg::rows c $::mxg::BOBJID] 0]
        list [llength [::mxg::sent c encryption]] [xsearch $td to-device -get @type] [llength $rcpts] \
            [lsort [lmap r $rcpts { lindex [split $r /] 0 }]] \
            [lmap g [::mxg::peer::read BOBPHONEAA] { ::mxg::M jval [lindex $g 1] body }] \
            [lmap g [::mxg::peer::read BOBLAPTOPB] { ::mxg::M jval [lindex $g 1] body }] \
            [dict get $row body] [dict get $row encryption] [dict get $row server_status] \
            [dict get [c matrix entryOf $::mxg::BOBJID] encrypted]
    } -result {1 m.room.encrypted 3 {bob%matrix.org@mx.example bob%matrix.org@mx.example juliet@capulet.lit} {{hello bob}} {{hello bob}} {hello bob} matrix {} 1}

test matrix-our-other-device-reads-the-carbon-with-the-shared-key \
    {e, given the room key with bob's devices, reads c's send through its carbon as our own row} \
    {*}$::mxg::common -body {
        ::mxg::up
        c message send -chat $::mxg::BOBJID -body "from the balcony"
        ::mxg::pump
        set row [lindex [::mxg::rows e $::mxg::BOBJID] 0]
        list [dict get $row body] [dict get $row encryption] [expr {[dict get $row own_id] ne ""}] \
            [dict get $row unreadable] [dict get $row from_jid]
    } -result {{from the balcony} matrix 1 {} juliet@capulet.lit}

# megolm-0 §1.1: one user has one JID at the gateway.
test matrix-a-second-spelling-of-a-user-is-nobody \
    {a JID at the gateway that is a room's, or spells bob otherwise, has no user id (not the one an ordinary JID would have), is never noted as bob's, and in the roster makes nobody a contact, an empty id least} \
    {*}$::mxg::common -body {
        ::mxg::up
        set odd [list {\62ob%matrix.org@mx.example} é%matrix.org@mx.example !abc%matrix.org@mx.example #abc%matrix.org@mx.example]
        set out [lmap j $odd { list [c matrix MxidOfJid $j] [c matrix NoteJid $::mxg::BOB $j] }]
        c conn feed [j iq -type set -id r1 {
            j query -ns jabber:iq:roster { foreach j $odd { j item -jid $j -subscription both } }
        }]
        update
        list $out [c matrix InRoster ""] [c matrix InRoster @é:matrix.org] \
            [c matrix MxidOfJid $::mxg::BOBJID] [c matrix JidOf @#x:matrix.org]
    } -result {{{{} 0} {{} 0} {{} 0} {{} 0}} 0 0 @bob:matrix.org {\23x%matrix.org@mx.example}}

# Until 1.2.0 the parser read `mx.example?x@evil.example` as the bare
# gateway domain mx.example with a ?query, so a <sent/> from a user named
# so was the gateway's word on a send of ours (the review of 2026-11-07, H1).
test matrix-a-sent-receipt-from-a-lookalike-of-the-gateway-is-ignored \
    {a <sent/> from a user whose localpart holds a ? (mx.example?x at evil.example) is not the gateway's: it confirms nothing, and the gateway's own <sent/> for the same id still confirms the row} \
    {*}$::mxg::common -body {
        ::mxg::up
        c message send -chat $::mxg::BOBJID -body "first"
        ::mxg::pump
        set before [llength [::mxg::events message <Confirmed>]]
        c message send -chat $::mxg::BOBJID -body "second"
        update
        set id ""
        foreach s [c conn get_written] {
            if {[dict get $s tag] eq "message" && [xsearch $s event -ns $::mxg::NS -get node] ne ""} {
                set id [xsearch $s -get @id]
            }
        }
        c conn feed [j message -from mx.example?x@evil.example -to [::mxg::full c] {
            j sent -ns $::mxg::NS -id $id -event {$forged} -room !forged:evil.example
        }]
        update
        set forged [expr {[llength [::mxg::events message <Confirmed>]] - $before}]
        ::mxg::pump
        list [expr {$id ne ""}] $forged [expr {[llength [::mxg::events message <Confirmed>]] - $before}]
    } -result {1 0 1}

test matrix-a-message-from-the-peer-is-decrypted-on-both-devices \
    {bob shares his session to both of our devices and writes: each stores the text, encryption matrix, sender_fp his device's Ed25519 key, origin_id the event id} \
    {*}$::mxg::common -body {
        ::mxg::up
        set room [::mxg::dm]
        set ev [::mxg::peer::say BOBPHONEAA $room "hi juliet"]
        ::mxg::pump
        set ed [dict get [::mxg::peer::id BOBPHONEAA] ed25519]
        set out {}
        foreach cl {c e} {
            set row [lindex [::mxg::rows $cl $::mxg::BOBJID] 0]
            lappend out [dict get $row body] [dict get $row encryption] [expr {[dict get $row sender_fp] eq $ed}] \
                [expr {[dict get $row origin_id] eq $ev}] [dict get $row unreadable]
        }
        return $out
    } -result {{hi juliet} matrix 1 1 {} {hi juliet} matrix 1 1 {}}

# Until the fix of RV26 M9 our own sends in an encrypted Matrix chat left
# the read point where it was.
test matrix-our-reply-and-our-file-read-what-was-above-them \
    {a message and a file of ours in the encrypted DM each move the read point to themselves: bob's message above is read} \
    {*}$::mxg::common -body {
        ::mxg::up
        set room [::mxg::dm]
        ::mxg::peer::say BOBPHONEAA $room "hi juliet"
        ::mxg::pump
        set out [list [dict get [c message own_read -chat $::mxg::BOBJID] unread]]
        set ts [c message send -chat $::mxg::BOBJID -body "hi bob"]
        ::mxg::pump
        set own [c message own_read -chat $::mxg::BOBJID]
        lappend out [dict get $own unread] [expr {[dict get $own timestamp] == $ts}]
        ::mxg::peer::say BOBPHONEAA $room "a letter?"
        ::mxg::pump
        lappend out [dict get [c message own_read -chat $::mxg::BOBJID] unread]
        c message send_file -chat $::mxg::BOBJID -path [::mxg::mkfile l.txt "dear bob"] -mime text/plain
        ::mxg::pump
        lappend out [dict get [c message own_read -chat $::mxg::BOBJID] unread]
    } -result {1 0 1 1 0}

test matrix-olm-checks-refuse-a-forged-room-key \
    {a room key whose Olm plaintext names another recipient, another recipient key, another sender or another sending key is dropped: the message stays a placeholder} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set room [::mxg::dm]
        set out {}
        foreach tamper [list [list recipient @eve:capulet.lit] [list recipient_keys [string repeat A 43]] \
                [list sender @eve:matrix.org] [list keys [string repeat B 43]]] {
            set g [::tacky::olm group new]
            ::mxg::peer::olm BOBPHONEAA [::mxg::devOf c] m.room_key [::mxg::M room_key $room \
                [::tacky::olm group id $g] [::tacky::olm group session_key $g]] $tamper
            set ev [::mxg::peer::sayContent BOBPHONEAA $room m.room.message \
                [::mxg::M jobj msgtype [::mxg::M jstr m.text] body [::mxg::M jstr secret]] $g]
            ::mxg::pump
            set row [c message messagestore rowByTarget $::mxg::BOBJID $ev]
            lappend out [dict get $row unreadable]
        }
        lappend out [lsort -unique [::mxg::bodies c $::mxg::BOBJID]]
    } -result {matrix_key matrix_key matrix_key matrix_key {{Waiting for the key to this message.}}}

test matrix-megolm-room-check-refuses-another-rooms-plaintext \
    {a Megolm plaintext naming another room is refused (<DecryptFailed> check, code other_room since 1.3.0-rc11) and stores nothing} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set room [::mxg::dm]
        set g [::mxg::peer::outbound BOBPHONEAA $room]
        ::mxg::pump
        ::mxg::peer::sayContent BOBPHONEAA $room m.room.message \
            [::mxg::M jobj msgtype [::mxg::M jstr m.text] body [::mxg::M jstr moved]] $g "!other:matrix.org"
        ::mxg::pump
        set df [::mxg::last matrix <DecryptFailed>]
        list [llength [::mxg::rows c $::mxg::BOBJID]] [dict get $df -reason] [dict get $df -code]
    } -result {0 check other_room}

test matrix-a-placeholder-is-decrypted-in-place-when-its-key-comes \
    {a message whose room key has not come is a placeholder row (unreadable matrix_key, the event kept; <DecryptFailed> no_key, code no_session since 1.3.0-rc11); the key's arrival decrypts it in place (<Edited> with the text) and no row is added or removed} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set room [::mxg::dm]
        set g [::mxg::peer::outbound BOBPHONEAA $room 0]
        set ev [::mxg::peer::sayContent BOBPHONEAA $room m.room.message \
            [::mxg::M jobj msgtype [::mxg::M jstr m.text] body [::mxg::M jstr "late key"]] $g]
        ::mxg::pump
        set before [::mxg::rows c $::mxg::BOBJID]
        set out [list [llength $before] [dict get [lindex $before 0] unreadable] \
            [dict get [::mxg::last matrix <DecryptFailed>] -reason] [dict get [::mxg::last matrix <DecryptFailed>] -code]]
        set ::_emitted {}
        ::mxg::peer::outbound BOBPHONEAA $room 1
        ::mxg::pump
        set after [::mxg::rows c $::mxg::BOBJID]
        set ed [::mxg::last message <Edited>]
        lappend out [llength $after] [dict get [lindex $after 0] body] [dict get [lindex $after 0] unreadable] \
            [expr {[dict get [lindex $after 0] timestamp] == [dict get [lindex $before 0] timestamp]}] \
            [dict exists [dict get $ed -message] unreadable] [dict get [dict get $ed -message] content body]
    } -result {1 matrix_key no_key no_session 1 {late key} {} 1 0 {late key}}

# ---- own devices: key requests -------------------------------------------------------

test matrix-a-missing-key-is-asked-of-our-own-verified-device \
    {bob shares with c only: e stores a placeholder; with each trusting the other, request_keys sends m.room_key_request to c, c answers m.forwarded_room_key, e decrypts in place} \
    {*}$::mxg::common -body {
        ::mxg::up
        set room [::mxg::dm]
        set cdev [::mxg::devOf c]
        set edev [::mxg::devOf e]
        ::mxg::peer::outbound BOBPHONEAA $room 1 [list $cdev]
        ::mxg::pump
        set ev [::mxg::peer::say BOBPHONEAA $room "for c only" {} 0]
        ::mxg::pump
        set out [list [dict get [lindex [::mxg::rows e $::mxg::BOBJID] 0] unreadable] \
            [dict get [lindex [::mxg::rows c $::mxg::BOBJID] 0] body]]
        c matrix trust -mxid $::mxg::ME -device $edev -trust verified -compared_key [::mxg::edOf $edev]
        e matrix trust -mxid $::mxg::ME -device $cdev -trust verified -compared_key [::mxg::edOf $cdev]
        e matrix request_keys -jid $::mxg::BOBJID
        ::mxg::pump
        set types [lmap x $::mxg::Events { if {[lindex $x 0] ne "todevice"} continue; lindex $x 3 }]
        set row [lindex [::mxg::rows e $::mxg::BOBJID] 0]
        lappend out [expr {"m.room_key_request" in $types}] [dict get $row body] [dict get $row unreadable]
    } -result {matrix_key {for c only} 1 {for c only} {}}

test matrix-a-key-request-from-an-unverified-own-device-is-withheld \
    {c does not trust e: e's request gets m.room_key.withheld m.unauthorised and e's placeholder says why} \
    {*}$::mxg::common -body {
        ::mxg::up
        set room [::mxg::dm]
        set cdev [::mxg::devOf c]
        ::mxg::peer::outbound BOBPHONEAA $room 1 [list $cdev]
        ::mxg::pump
        ::mxg::peer::say BOBPHONEAA $room "still for c" {} 0
        ::mxg::pump
        e matrix trust -mxid $::mxg::ME -device $cdev -trust verified -compared_key [::mxg::edOf $cdev]
        e matrix request_keys -jid $::mxg::BOBJID
        ::mxg::pump
        set row [lindex [::mxg::rows e $::mxg::BOBJID] 0]
        list [dict get $row unreadable] [string match "*may not have the key*" [dict get $row body]] \
            [dict get [::mxg::last matrix <DecryptFailed>] -reason]
    } -result {matrix_key 1 withheld}

test matrix-a-forwarded-key-is-refused-from-another-user \
    {an m.forwarded_room_key from bob (not our own verified device) is dropped: the placeholder stays} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set room [::mxg::dm]
        set g [::mxg::peer::outbound BOBPHONEAA $room 0]
        set key0 [dict get $::mxg::peer::Out "BOBPHONEAA $room" key0]
        ::mxg::peer::say BOBPHONEAA $room "forwarded?" {} 0
        set h [::tacky::olm inbound new $key0]
        set exp [::tacky::olm inbound export $h 0]
        ::mxg::peer::olm BOBPHONEAA [::mxg::devOf c] m.forwarded_room_key [::mxg::M forwarded_room_key \
            $room [::tacky::olm group id $g] $exp [string repeat A 43] [string repeat B 43]]
        ::mxg::pump
        dict get [lindex [::mxg::rows c $::mxg::BOBJID] 0] unreadable
    } -result matrix_key

# ---- rotation ---------------------------------------------------------------------------

test matrix-the-outbound-session-rotates-at-its-count-and-when-a-member-leaves \
    {101 sends: the 101st under a new session; a member's leave makes the next send rotate again} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set room [::mxg::dm]
        for {set i 1} {$i <= 101} {incr i} {
            c message send -chat $::mxg::BOBJID -body "m$i"
            ::mxg::pump
        }
        set sids [lmap x $::mxg::Events {
            if {[lindex $x 0] ne "message"} continue
            ::mxg::M jval [lindex $x 5] session_id
        }]
        set out [list [llength $sids] [llength [lsort -unique [lrange $sids 0 99]]] \
            [expr {[lindex $sids 100] ne [lindex $sids 99]}]]
        dict set ::mxg::Rooms $room members [dict create $::mxg::ME join $::mxg::BOB join @carol:matrix.org join]
        ::mxg::fromBob $room m.room.member [::mxg::M jobj membership [::mxg::M jstr join] \
            state_key [::mxg::M jstr @carol:matrix.org]] "" {}
        ::mxg::fromBob $room m.room.member [::mxg::M jobj membership [::mxg::M jstr leave] \
            state_key [::mxg::M jstr @carol:matrix.org]] "" {}
        ::mxg::pump
        c message send -chat $::mxg::BOBJID -body after
        ::mxg::pump
        set last [lindex [lmap x $::mxg::Events { if {[lindex $x 0] ne "message"} continue; ::mxg::M jval [lindex $x 5] session_id }] end]
        lappend out [expr {$last ne [lindex $sids 100]}] \
            [lmap g [lrange [::mxg::peer::read BOBLAPTOPB] end-1 end] { ::mxg::M jval [lindex $g 1] body }]
    } -result {101 1 1 1 {m101 after}}

test matrix-a-second-dm-with-the-same-user-keeps-its-chat \
    {a second DM bob makes with us comes to the same chat: its room gets a row naming the chat, so a member change in it is <Members> for the chat and no background error, and a message in it lands in the chat; the chat keeps its first room for sending (the second's row is alt, not taken as the chat's at the next start)} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set room [::mxg::dm]
        ::mxg::peer::say BOBPHONEAA $room "first"
        ::mxg::pump
        set ::mxg::traces {}
        set bg [interp bgerror {}]
        interp bgerror {} {apply {{m o} { lappend ::mxg::traces [dict get $o -errorinfo] }}}
        try {
            set n [llength [::mxg::events matrix <Members>]]
            set plain "!plain[incr ::mxg::EvSeq]:matrix.org"
            ::mxg::fromBob $plain m.room.member [::mxg::M jobj membership [::mxg::M jstr join] \
                state_key [::mxg::M jstr $::mxg::BOB]]
            ::mxg::fromBob $plain m.room.member [::mxg::M jobj membership [::mxg::M jstr invite] \
                state_key [::mxg::M jstr $::mxg::ME]]
            ::mxg::fromBob $plain m.room.message [::mxg::M jobj msgtype [::mxg::M jstr m.text] \
                body [::mxg::M jstr second]] "" [dict create body second]
            if {[catch {::mxg::pump} e o]} { lappend ::mxg::traces [dict get $o -errorinfo] }
            update
        } finally {
            interp bgerror {} $bg
        }
        set members [lrange [::mxg::events matrix <Members>] $n end]
        list $::mxg::traces [llength $members] [lsort -unique [lmap e $members { dict get $e -jid }]] \
            [::mxg::bodies c $::mxg::BOBJID] [c matrix Routes $::mxg::BOBJID] \
            [dict getdef [c matrix Get room/$plain] alt 0] [dict getdef [c matrix Get room/$room] alt 0]
    } -result [list {} 2 $::mxg::BOBJID {first second} 1 1 0]

# ---- redactions, retractions, edits ------------------------------------------------------

test matrix-a-redaction-retracts-the-row-and-keeps-its-history \
    {bob redacts his message: the row is retracted (<Retracted>), its text kept as a revision, no row deleted} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set room [::mxg::dm]
        set ev [::mxg::peer::say BOBPHONEAA $room "regret this"]
        ::mxg::pump
        set n [llength [::mxg::rows c $::mxg::BOBJID]]
        ::mxg::fromBob $room m.room.redaction [::mxg::M jobj] "" [list attrs [list -redacts $ev]]
        ::mxg::pump
        set row [lindex [::mxg::rows c $::mxg::BOBJID] 0]
        set revs [c message revisions -chat $::mxg::BOBJID -id [row_id_of c $::mxg::BOBJID [dict get $row timestamp]]]
        list $n [llength [::mxg::rows c $::mxg::BOBJID]] [dict get $row retracted] \
            [expr {"regret this" in [lmap r $revs { dict get $r body }]}] \
            [expr {[::mxg::last message <Retracted>] ne ""}]
    } -result {1 1 1 1 1}

test matrix-our-retraction-sends-a-redaction \
    {message retract of our own sent message: <redact event=$id/> to the chat, then the row retracted here with its history} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set ts [c message send -chat $::mxg::BOBJID -body "take it back"]
        ::mxg::pump
        set evid [lindex [lsearch -inline -index 0 -all $::mxg::Events message] 0 4]
        c message retract -chat $::mxg::BOBJID -id [row_id_of c $::mxg::BOBJID $ts]
        ::mxg::pump
        set red [lindex [lsearch -inline -index 0 -all $::mxg::Events redact] 0]
        set row [lindex [::mxg::rows c $::mxg::BOBJID] 0]
        list [lindex $red 1] [expr {[lindex $red 2] eq $evid}] [dict get $row retracted] \
            [llength [c message revisions -chat $::mxg::BOBJID -id [row_id_of c $::mxg::BOBJID $ts]]]
    } -result {bob%matrix.org@mx.example 1 1 2}

test matrix-an-edit-by-event-id-is-applied \
    {bob's m.replace naming his message's event id corrects the row (edited, the old text a revision); one naming our message is refused} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set room [::mxg::dm]
        set ev [::mxg::peer::say BOBPHONEAA $room "typo"]
        ::mxg::pump
        ::mxg::peer::say BOBPHONEAA $room "* typo fixed" [list {m.new_content} \
            [::mxg::M jobj msgtype [::mxg::M jstr m.text] body [::mxg::M jstr "typo fixed"]] \
            {m.relates_to} [::mxg::M jobj rel_type [::mxg::M jstr m.replace] event_id [::mxg::M jstr $ev]]]
        ::mxg::pump
        set row [lindex [::mxg::rows c $::mxg::BOBJID] 0]
        list [llength [::mxg::rows c $::mxg::BOBJID]] [dict get $row body] [expr {[dict get $row edited_ts] != 0}] \
            [lmap r [c message revisions -chat $::mxg::BOBJID -id [row_id_of c $::mxg::BOBJID [dict get $row timestamp]]] { dict get $r body }]
    } -result {1 {typo fixed} 1 {typo {typo fixed}}}

test matrix-a-member-of-our-own-server-has-its-keys-in-its-own-node \
    {an encrypted Matrix room with bob and @nurse:capulet.lit, an account of our own server never met: her keys are asked of nurse@capulet.lit (megolm-0 §2.3), not of nurse%capulet.lit at the gateway, which serves other homeservers' users alone; bob's of the gateway} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set rjid !act%matrix.org@mx.example
        ::mxg::newRoom $rjid 0 1 [dict create $::mxg::ME join $::mxg::BOB join @nurse:capulet.lit join]
        c emit muc <Joined> -jid $rjid -nick juliet
        ::mxg::pump
        c message send -chat $rjid?join -body "hello both"
        ::mxg::pump
        set gw [lmap g $::mxg::Got { xsearch [lindex $g 1] -get @to }]
        list [c matrix JidOf @nurse:capulet.lit] [c matrix JidOf $::mxg::BOB] \
            [expr {"nurse@capulet.lit" in [lmap o $::mxg::Others { lindex $o 1 }]}] \
            [llength [lsearch -all -glob $gw nurse*]] [expr {$::mxg::BOBJID in $gw}]
    } -result {nurse@capulet.lit bob%matrix.org@mx.example 1 0 1}

test matrix-a-forged-edit-in-the-clear-makes-no-edit \
    {the gateway writes an m.replace beside the ciphertext of a new message bob sealed with no m.new_content: it is a message of its own and the one named stays as it was; and the relation inside the seal wins over another one in the clear} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set room [::mxg::dm]
        set one [::mxg::peer::say BOBPHONEAA $room "yes"]
        set two [::mxg::peer::say BOBPHONEAA $room "typo"]
        ::mxg::pump
        rename ::mxg::fromBob ::mxg::fromBobReal
        proc ::mxg::fromBob {room type content args} {
            set content [::mxg::M jput $content m.relates_to [::mxg::M jobj rel_type [::mxg::M jstr m.replace] event_id [::mxg::M jstr $::mxg::Rel]]]
            ::mxg::fromBobReal $room $type $content {*}$args
        }
        set ::mxg::Rel $one
        try {
            ::mxg::peer::say BOBPHONEAA $room "no"
            ::mxg::peer::say BOBPHONEAA $room "* typo fixed" [list {m.new_content} \
                [::mxg::M jobj msgtype [::mxg::M jstr m.text] body [::mxg::M jstr "typo fixed"]] \
                {m.relates_to} [::mxg::M jobj rel_type [::mxg::M jstr m.replace] event_id [::mxg::M jstr $two]]]
        } finally {
            rename ::mxg::fromBob {}
            rename ::mxg::fromBobReal ::mxg::fromBob
        }
        ::mxg::pump
        lmap r [::mxg::rows c $::mxg::BOBJID] { dict get $r body }
    } -result {yes {typo fixed} no}

test matrix-events-read-before-the-gateway-is-known-wait-for-their-key \
    {a new device reads bob's encrypted message of the archive before any disco has named the gateway: filed as one it cannot read; once the server's gateway is known it is a placeholder waiting for its key in its own room, and opens when the key comes} \
    {*}$::mxg::common -body {
        set room [::mxg::dm]
        set g [::mxg::peer::outbound BOBPHONEAA $room 0]
        # (The stanza as it comes off a stream, its namespace named: its row
        # is read again.)
        rename ::mxg::bobStanza ::mxg::bobStanzaReal
        proc ::mxg::bobStanza {args} { dict replace [::mxg::bobStanzaReal {*}$args] ns jabber:client }
        try {
            ::mxg::peer::say BOBPHONEAA $room "said before" {} 0
        } finally {
            rename ::mxg::bobStanza {}
            rename ::mxg::bobStanzaReal ::mxg::bobStanza
        }
        ::mxg::pump
        set r [lindex [::mxg::rows c $::mxg::BOBJID] end]
        set out [list [list [dict get $r encryption] [dict get $r unreadable]]]
        ::mxg::up c
        set r [lindex [::mxg::rows c $::mxg::BOBJID] end]
        lappend out [list [dict get $r encryption] [dict get $r unreadable]] \
            [expr {[c matrix Keys pending/*] eq [list pending/$room/[::tacky::olm group id $g]]}]
        ::mxg::peer::outbound BOBPHONEAA $room 1
        ::mxg::pump
        set r [lindex [::mxg::rows c $::mxg::BOBJID] end]
        lappend out [list [dict get $r body] [dict get $r unreadable]] [llength [::mxg::rows c $::mxg::BOBJID]]
    } -result {{unreadable:https://ns.another.im/megolm/0 {}} {matrix matrix_key} 1 {{said before} {}} 1}

test matrix-our-relation-stands-in-the-clear-too \
    {an edit, a reply and a reaction in the encrypted DM carry their m.relates_to beside the ciphertext as well as inside it (Element reads it there), and a plain message none; what an edit says stays sealed} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set ts [c message send -chat $::mxg::BOBJID -body "frist"]
        ::mxg::pump
        set id [row_id_of c $::mxg::BOBJID $ts]
        set evid [lindex [lsearch -inline -index 0 -all $::mxg::Events message] end 4]
        c message edit -chat $::mxg::BOBJID -id $id -body "first"
        ::mxg::pump
        c message send -chat $::mxg::BOBJID -body "answer" -reply_to_id $id
        ::mxg::pump
        c message react -chat $::mxg::BOBJID -id $id -emoji 👍
        ::mxg::pump
        lmap e [lsearch -inline -index 0 -all $::mxg::Events message] r [::mxg::peer::read BOBPHONEAA] {
            set w [lindex $e 5]
            set rel [::mxg::M jget $w m.relates_to]
            list [lindex $e 3] [expr {$rel eq [::mxg::M jget [lindex $r 1] m.relates_to]}] \
                [::mxg::M jval $rel rel_type] [::mxg::M jval $rel key] \
                [expr {$evid in [list [::mxg::M jval $rel event_id] [::mxg::M jval $rel m.in_reply_to event_id]]}] \
                [::mxg::M jget $w m.new_content]
        }
    } -result {{m.room.encrypted 1 {} {} 0 {}} {m.room.encrypted 1 m.replace {} 1 {}} {m.room.encrypted 1 {} {} 1 {}} {m.room.encrypted 1 m.annotation 👍 1 {}}}

test matrix-a-relation-in-the-clear-alone-is-read \
    {bob's client puts an edit's m.relates_to beside the ciphertext alone: his message is corrected} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set room [::mxg::dm]
        set ev [::mxg::peer::say BOBPHONEAA $room "typo"]
        ::mxg::pump
        rename ::mxg::fromBob ::mxg::fromBobReal
        proc ::mxg::fromBob {room type content args} {
            set content [::mxg::M jput $content m.relates_to [::mxg::M jobj rel_type [::mxg::M jstr m.replace] event_id [::mxg::M jstr $::mxg::Rel]]]
            ::mxg::fromBobReal $room $type $content {*}$args
        }
        set ::mxg::Rel $ev
        try {
            ::mxg::peer::say BOBPHONEAA $room "* typo fixed" [list {m.new_content} \
                [::mxg::M jobj msgtype [::mxg::M jstr m.text] body [::mxg::M jstr "typo fixed"]]]
        } finally {
            rename ::mxg::fromBob {}
            rename ::mxg::fromBobReal ::mxg::fromBob
        }
        ::mxg::pump
        lmap r [::mxg::rows c $::mxg::BOBJID] { dict get $r body }
    } -result {{typo fixed}}

test matrix-our-edit-goes-as-an-m-replace \
    {message edit of our message: an m.replace with m.new_content naming its event id, read by bob; the row corrected here} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set ts [c message send -chat $::mxg::BOBJID -body "frist"]
        ::mxg::pump
        set evid [lindex [lsearch -inline -index 0 -all $::mxg::Events message] 0 4]
        c message edit -chat $::mxg::BOBJID -id [row_id_of c $::mxg::BOBJID $ts] -body "first"
        ::mxg::pump
        set g [lindex [::mxg::peer::read BOBPHONEAA] end 1]
        list [::mxg::M jval $g m.new_content body] [::mxg::M jval $g m.relates_to rel_type] \
            [expr {[::mxg::M jval $g m.relates_to event_id] eq $evid}] \
            [dict get [lindex [::mxg::rows c $::mxg::BOBJID] 0] body]
    } -result {first m.replace 1 first}

test matrix-a-withheld-key-says-why-on-the-placeholder \
    {m.room_key.withheld m.blacklisted for the session of a placeholder: its body says so, <DecryptFailed> withheld (since 1.3.0-rc11 code withheld, the spec's code as `withheld`)} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set room [::mxg::dm]
        set g [::mxg::peer::outbound BOBPHONEAA $room 0]
        ::mxg::peer::say BOBPHONEAA $room "you are blocked" {} 0
        ::mxg::pump
        ::mxg::toDevice [::mxg::devOf c] m.room_key.withheld $::mxg::BOB [::mxg::M withheld $room \
            [::tacky::olm group id $g] [dict get [::mxg::peer::id BOBPHONEAA] curve25519] m.blacklisted]
        ::mxg::pump
        set row [lindex [::mxg::rows c $::mxg::BOBJID] 0]
        set df [::mxg::last matrix <DecryptFailed>]
        list [dict get $row unreadable] [dict get $row body] [dict get $df -reason] [dict get $df -code] [dict get $df -withheld]
    } -result {matrix_key {The key to this message was withheld: the sender's device has blocked this device.} withheld withheld m.blacklisted}

test matrix-a-withheld-code-that-is-no-word-is-not-passed-on \
    {since 1.3.0-rc11: an m.room_key.withheld whose code is a later spec's word reaches <DecryptFailed>'s `withheld` as it came, the placeholder in the generic words; one that is no such word (peer data) is told as an empty `withheld`} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set room [::mxg::dm]
        set out {}
        foreach code [list m.later_code "m.<b>x</b>"] {
            ::mxg::peer::rotate BOBPHONEAA $room
            set g [::mxg::peer::outbound BOBPHONEAA $room 0]
            ::mxg::peer::say BOBPHONEAA $room "withheld $code" {} 0
            ::mxg::pump
            ::mxg::toDevice [::mxg::devOf c] m.room_key.withheld $::mxg::BOB [::mxg::M withheld $room \
                [::tacky::olm group id $g] [dict get [::mxg::peer::id BOBPHONEAA] curve25519] $code]
            ::mxg::pump
            set df [::mxg::last matrix <DecryptFailed>]
            lappend out [dict get $df -code] [dict get $df -withheld] [dict get $df -text]
        }
        set out
    } -result {withheld m.later_code {The key to this message was withheld: the sender's device did not share it.} withheld {} {The key to this message was withheld: the sender's device did not share it.}}

test matrix-a-message-before-the-key's-first-index-is-told-unknown-index \
    {since 1.3.0-rc11: a Megolm message whose index is before the first one the room key we hold opens (a key shared from a later index) stays a placeholder and is told as <DecryptFailed> crypto, code unknown_index, in words of its own} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set room [::mxg::dm]
        set g [::mxg::peer::outbound BOBPHONEAA $room 0]
        set me [::mxg::peer::id BOBPHONEAA]
        set content [::mxg::M jobj msgtype [::mxg::M jstr m.text] body [::mxg::M jstr early]]
        set ct [::tacky::olm group encrypt $g [encoding convertto utf-8 [::mxg::M megolm_wrap $room m.room.message $content]]]
        set ev [::mxg::M megolm_event [dict get $me curve25519] BOBPHONEAA [::tacky::olm group id $g] $ct]
        # The key from index 1 on: message 0 cannot be opened with it.
        ::mxg::peer::olm BOBPHONEAA [::mxg::devOf c] m.room_key [::mxg::M room_key $room \
            [::tacky::olm group id $g] [::tacky::olm group session_key $g]]
        ::mxg::pump
        ::mxg::fromBob $room m.room.encrypted $ev
        ::mxg::pump
        set df [::mxg::last matrix <DecryptFailed>]
        set row [lindex [::mxg::rows c $::mxg::BOBJID] 0]
        list [dict get $df -reason] [dict get $df -code] [dict exists $df -withheld] [dict get $df -text] \
            [dict get $row unreadable]
    } -result {crypto unknown_index 0 {This device holds the key to later messages only, not to this one.} matrix_key}

test matrix-a-blocked-device-is-withheld-the-room-key \
    {trust blocked on bob's laptop: the next send's room key goes to his phone only, the laptop gets withheld m.blacklisted} \
    {*}$::mxg::common -body {
        ::mxg::up c
        c message send -chat $::mxg::BOBJID -body "first"
        ::mxg::pump
        c matrix trust -mxid $::mxg::BOB -device BOBLAPTOPB -trust blocked
        c message send -chat $::mxg::BOBJID -body "second"
        ::mxg::pump
        set wh [lmap x $::mxg::Events { if {[lindex $x 0] ne "todevice" || [lindex $x 3] ne "m.room_key.withheld"} continue
            list [lindex $x 2] [::mxg::M jval [lindex $x 4] code] }]
        list [lmap g [::mxg::peer::read BOBPHONEAA] { ::mxg::M jval [lindex $g 1] body }] \
            [lmap g [::mxg::peer::read BOBLAPTOPB] { ::mxg::M jval [lindex $g 1] body }] $wh
    } -result {{first second} first {{BOBLAPTOPB m.blacklisted}}}

# ---- SAS --------------------------------------------------------------------------------

# Bob's side of a to-device verification, his engine fed what c sends and
# its answers sent back, until both rest.
proc ::mxg::sasBob {} {
    set moved 1
    while {$moved} {
        set moved 0
        ::mxg::pump
        set keep {}
        foreach g $::mxg::peer::Got {
            lassign $g dev type content
            if {![string match m.key.verification.* $type]} { lappend keep $g; continue }
            set moved 1
            set txn [::mxg::M jval $content transaction_id]
            if {$type eq "m.key.verification.request"} {
                set ::mxg::B [::mxg::M sas new responder to_device $txn \
                    [dict create user $::mxg::BOB device $dev] \
                    [dict create user $::mxg::ME device [::mxg::M jval $content from_device]] [clock milliseconds]]
                set r [::mxg::M sas ready $::mxg::B]
            } else {
                set r [::mxg::M sas receive $::mxg::B $type $content [clock milliseconds]]
            }
            set ::mxg::B [dict get $r state]
            foreach o [dict get $r out] {
                lassign $o t c
                ::mxg::toDevice [::mxg::devOf c] $t $::mxg::BOB $c
            }
        }
        set ::mxg::peer::Got $keep
    }
}

proc ::mxg::bobKeys {} {
    dict create ed25519:BOBPHONEAA [dict get [::mxg::peer::id BOBPHONEAA] ed25519]
}
proc ::mxg::cKeys {} {
    set dev [::mxg::devOf c]
    dict create ed25519:$dev [dict get [c matrix own_keys] ed25519]
}

test matrix-sas-to-device-verifies-the-peers-device \
    {verify_user -device: request, ready, start, accept, keys; the same seven emoji (as SasEmoji) on both sides; sas_match and bob's MAC: done, his device verified} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set s [c matrix verify_user -mxid $::mxg::BOB -device BOBPHONEAA]
        set txn [dict get $s txn]
        ::mxg::sasBob
        set ev [::mxg::last matrix <Sas>]
        set ours [lmap e [dict get $ev -emoji] { dict get $e emoji }]
        set theirs [lmap i [dict get $::mxg::B emoji] { lindex $::tacky_calls::SAS_EMOJI $i 0 }]
        set out [list [dict get $s stage] [dict get $ev -stage] [expr {$ours eq $theirs}] [llength $ours] \
            [dict exists [lindex [dict get $ev -emoji] 0] name] [llength [dict get $ev -decimal]]]
        c matrix sas_match -txn $txn
        set r [::mxg::M sas mac $::mxg::B [::mxg::bobKeys] [::mxg::cKeys]]
        set ::mxg::B [dict get $r state]
        foreach o [dict get $r out] { ::mxg::toDevice [::mxg::devOf c] {*}[lrange $o 0 0] $::mxg::BOB [lindex $o 1] }
        ::mxg::sasBob
        set d [lsearch -inline -index 1 [lmap x [c matrix devices -mxid $::mxg::BOB] { list x [dict get $x device_id] [dict get $x trust] }] BOBPHONEAA]
        lappend out [dict get [::mxg::last matrix <Sas>] -stage] [dict get $::mxg::B stage] [lindex $d 2] \
            [dict get $::mxg::B verified]
    } -match glob -result {requested keys 1 7 1 3 done done verified ed25519:*}

test matrix-sas-an-incoming-request-is-accepted-and-a-mismatch-cancels \
    {bob's request reaches c as <Sas stage requested>; sas_accept answers ready; at the emoji sas_mismatch cancels with m.mismatched_sas, which bob hears} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set dev [::mxg::devOf c]
        set ::mxg::B [::mxg::M sas new requester to_device T42 [dict create user $::mxg::BOB device BOBPHONEAA] \
            [dict create user $::mxg::ME device $dev] [clock milliseconds]]
        set r [::mxg::M sas request $::mxg::B]
        set ::mxg::B [dict get $r state]
        ::mxg::toDevice $dev m.key.verification.request $::mxg::BOB [lindex [dict get $r out] 0 1]
        ::mxg::pump
        set ev [::mxg::last matrix <Sas>]
        set out [list [dict get $ev -stage] [dict get $ev -txn] [dict get $ev -mxid] [dict get $ev -device]]
        c matrix sas_accept -txn T42
        ::mxg::sasBob
        lappend out [dict get [::mxg::last matrix <Sas>] -stage]
        c matrix sas_mismatch -txn T42
        ::mxg::sasBob
        lappend out [dict get [::mxg::last matrix <Sas>] -stage] [dict get [::mxg::last matrix <Sas>] -reason] \
            [dict get $::mxg::B stage] [dict get $::mxg::B code]
    } -result {requested T42 @bob:matrix.org BOBPHONEAA keys cancelled m.mismatched_sas cancelled m.mismatched_sas}

# ---- cross-signing -------------------------------------------------------------------------

test matrix-cross-signing-is-made-once-and-signs-every-own-device \
    {the first device finds no master key: it makes the three keys, uploads master and self-signing, and its device keys come back cross-signed; the second waits, and takes the seeds from the sync store's secret tier: its keys are signed too and it is verified on the first} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set out [list [dict exists $::mxg::Xsign $::mxg::ME] [dict get [c matrix own_keys] cross_signing_ready]]
        set mpub [dict get [c matrix own_keys] master_key]
        set ::mxg::Deaf [lsearch -all -inline -not -exact $::mxg::Deaf e]
        e conn fire_ready 0
        ::mxg::pump
        lappend out [dict get [e matrix own_keys] master_key] [llength [::mxg::sent e signing-keys]]
        ::mxg::syncTo c e secret matrix-secrets
        ::mxg::pump
        set edev [::mxg::devOf e]
        set dk [dict get $::mxg::Devices $::mxg::ME $edev]
        set spub [::mxg::M check_csk [dict get $::mxg::Xsign $::mxg::ME self] $::mxg::ME self_signing]
        lappend out [expr {[dict get [e matrix own_keys] master_key] eq $mpub}] \
            [::mxg::M verify_json $dk $::mxg::ME ed25519:$spub $spub] [dict get [e matrix own_keys] cross_signing_ready]
        c matrix QueryOwn
        ::mxg::pump
        set d [lindex [lmap x [c matrix devices -mxid $::mxg::ME] { if {[dict get $x device_id] ne $edev} continue; set x }] 0]
        lappend out [dict get $d signed_by_ssk] [dict get $d trust]
    } -result {1 1 {} 0 1 1 1 1 verified}

test matrix-a-chain-of-our-signing-key-counts-as-compared-until-the-trust-is-taken-back \
    {our second device, signed by our own signing key, is asked for older messages' keys without a comparison of its own; the user takes its trust back: the next reading of our devices does not bring it back, nor does it make a device marked by hand after that a compared one; the codes compared do} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set ::mxg::Deaf [lsearch -all -inline -not -exact $::mxg::Deaf e]
        e conn fire_ready 0
        ::mxg::pump
        ::mxg::syncTo c e secret matrix-secrets
        ::mxg::pump
        set edev [::mxg::devOf e]
        set see {
            c matrix QueryOwn
            ::mxg::pump
            foreach x [c matrix devices -mxid $::mxg::ME] {
                if {[dict get $x device_id] eq $edev} {
                    lappend out [list [dict get $x signed_by_ssk] [dict get $x trust] [dict get $x compared] [llength [c.matrix.keysin KeyHolders]]]
                }
            }
        }
        set out {}
        eval $see
        foreach more [list unverified verified [list verified -compared_key [::mxg::edOf $edev]]] {
            c matrix trust -mxid $::mxg::ME -device $edev -trust {*}$more
            eval $see
        }
        set out
    } -result {{1 verified 1 1} {1 unverified 0 0} {1 verified 0 0} {1 verified 1 1}}

test matrix-cross-signing-seeds-that-do-not-come-are-said-unavailable \
    {the account has a master key and the second device's secret tier gave it no seeds it can open: it waits (cross_signing `waiting`), makes none of its own, and when the wait runs out says `unavailable` (own_keys and <CrossSigning>); the seeds coming after all make it ready with the account's master key} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set mpub [dict get [c matrix own_keys] master_key]
        set was $::tacky::xmpp::client::matrix::XSIGN_WAIT_MS
        set ::tacky::xmpp::client::matrix::XSIGN_WAIT_MS 50
        # Both are devices of one account: from here on only the second's state moves.
        set ::_emitted {}
        set ::mxg::Deaf [lsearch -all -inline -not -exact $::mxg::Deaf e]
        e conn fire_ready 0
        ::mxg::pump
        set out [list [dict get [c matrix own_keys] cross_signing] [dict get [e matrix own_keys] cross_signing]]
        after 200 {set ::mxg_waited 1}; vwait ::mxg_waited
        ::mxg::pump
        set ::tacky::xmpp::client::matrix::XSIGN_WAIT_MS $was
        set k [e matrix own_keys]
        lappend out [dict get $k cross_signing] [dict get $k cross_signing_ready] [dict get $k master_key] \
            [llength [::mxg::sent e signing-keys]] \
            [lmap ev [::mxg::events matrix <CrossSigning>] { dict get $ev -state }]
        ::mxg::syncTo c e secret matrix-secrets
        ::mxg::pump
        set k [e matrix own_keys]
        lappend out [dict get $k cross_signing] [expr {[dict get $k master_key] eq $mpub}] \
            [dict get [::mxg::last matrix <CrossSigning>] -state]
    } -result {ready waiting unavailable 0 {} 0 {waiting unavailable} ready 1 ready}

test matrix-cross-signing-unavailable-is-reset-only-on-the-users-word \
    {a device that said `unavailable` keeps saying so over a reconnect and makes no keys by itself; reset_cross_signing makes new ones: ready, another master key than the account had, published} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set mpub [dict get [c matrix own_keys] master_key]
        set was $::tacky::xmpp::client::matrix::XSIGN_WAIT_MS
        set ::tacky::xmpp::client::matrix::XSIGN_WAIT_MS 50
        # Both are devices of one account: from here on only the second's state moves.
        set ::_emitted {}
        set ::mxg::Deaf [lsearch -all -inline -not -exact $::mxg::Deaf e]
        e conn fire_ready 0
        ::mxg::pump
        after 200 {set ::mxg_waited 1}; vwait ::mxg_waited
        ::mxg::pump
        set ::tacky::xmpp::client::matrix::XSIGN_WAIT_MS $was
        e conn fire_ready 0
        ::mxg::pump
        set k [e matrix own_keys]
        set out [list [dict get $k cross_signing] [dict get $k master_key]]
        e matrix reset_cross_signing
        ::mxg::pump
        set k [e matrix own_keys]
        lappend out [dict get $k cross_signing] [dict get $k cross_signing_ready] \
            [expr {[dict get $k master_key] ni [list "" $mpub]}] \
            [dict get [::mxg::last matrix <CrossSigning>] -state]
    } -result {unavailable {} ready 1 1 ready}

test matrix-cross-signing-a-failed-read-of-our-own-node-makes-no-keys \
    {since 1.3.0 (FR13 C2): the second device's read of our own node times out: it makes no keys of its own (an errored read is no empty node), asks the node again OWN_RETRY_MS later, finds the account's master key and waits for the seeds} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set mpub [dict get [c matrix own_keys] master_key]
        set was $::tacky::xmpp::client::matrix::OWN_RETRY_MS
        set ::tacky::xmpp::client::matrix::OWN_RETRY_MS 100
        dict set ::mxg::FailRead e [list $::mxg::NS]
        set ::mxg::Deaf [lsearch -all -inline -not -exact $::mxg::Deaf e]
        e conn fire_ready 0
        ::mxg::pump
        set k [e matrix own_keys]
        set out [list [dict get $k master_key] [llength [::mxg::sent e signing-keys]] [dict get $k cross_signing]]
        dict unset ::mxg::FailRead e
        after 300 {set ::mxg_waited 1}; vwait ::mxg_waited
        ::mxg::pump
        set ::tacky::xmpp::client::matrix::OWN_RETRY_MS $was
        set k [e matrix own_keys]
        lappend out [dict get $k master_key] [llength [::mxg::sent e signing-keys]] [dict get $k cross_signing] \
            [expr {[dict get [c matrix own_keys] master_key] eq $mpub}]
    } -result {{} 0 waiting {} 0 waiting 1}

test matrix-cross-signing-a-failed-read-of-the-secrets-is-no-empty-list \
    {since 1.3.0 (FR13 C2): the second device's read of the old secrets list (matrix-secrets/0, read once to move it into the sync store) times out: it is not taken as read, the list is not moved, so the wait for the seeds does not run out into `unavailable` (which offers the reset), and nothing goes up over the node} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set was $::tacky::xmpp::client::matrix::XSIGN_WAIT_MS
        set ::tacky::xmpp::client::matrix::XSIGN_WAIT_MS 50
        set ::_emitted {}
        dict set ::mxg::FailRead e [list https://ns.another.im/matrix-secrets/0]
        set ::mxg::Deaf [lsearch -all -inline -not -exact $::mxg::Deaf e]
        e conn fire_ready 0
        ::mxg::pump
        e matrix WantLists
        ::mxg::pump
        after 200 {set ::mxg_waited 1}; vwait ::mxg_waited
        ::mxg::pump
        set ::tacky::xmpp::client::matrix::XSIGN_WAIT_MS $was
        dict unset ::mxg::FailRead e
        list [e matrix SecretsWereRead] [dict get [e matrix own_keys] cross_signing] \
            [lmap ev [::mxg::events matrix <CrossSigning>] { dict get $ev -state }] \
            [llength [::mxg::sent e signing-keys]]
    } -result {0 waiting {} 0}

# ---- the store, the switch -----------------------------------------------------------------

test matrix-the-store-keeps-the-device-and-its-sessions \
    {e destroyed and made again over its store: the same device id and keys, and bob's next message under the same session reads} \
    {*}$::mxg::common -body {
        ::mxg::up e
        set room [::mxg::dm]
        ::mxg::peer::say BOBPHONEAA $room "before"
        ::mxg::pump
        set k1 [e matrix own_keys]
        # A new module over the same store, as a restart builds it.
        e matrixgateway destroy
        e matrix destroy
        tacky_matrix e.matrix2 -client e
        tacky_matrixgateway e.gateway2 -client e -matrix e.matrix2
        lappend ::mxg::Deaf e
        ::mxg::peer::say BOBPHONEAA $room "after"
        set node [e.matrix2 Open $::mxg::LastStanza live]
        set k2 [e.matrix2 own_keys]
        list [expr {[dict get $k1 device_id] eq [dict get $k2 device_id]}] \
            [expr {[dict get $k1 ed25519] eq [dict get $k2 ed25519]}] [::mxg::bodies e $::mxg::BOBJID] \
            [xsearch $node body -get body] [dict get $node sender_fp] \
            [expr {[dict get $node sender_fp] eq [dict get [::mxg::peer::id BOBPHONEAA] ed25519]}]
    } -match glob -result {1 1 before after * 1}

test matrix-switched-off-advertises-nothing-and-refuses-the-gateway \
    {olm_enabled 0: the feature leaves our caps, nothing is registered, a gateway iq is answered service-unavailable, a send goes as the ordinary path} \
    {*}$::mxg::common -body {
        [c cget -owner] setting set -key olm_enabled -value 0
        c matrix OnSetting olm_enabled 0
        ::mxg::up c
        set id [::mxg::deliver c [j keys-count -ns $::mxg::NS -seq 1 -count 1]]
        ::mxg::pump
        list [expr {$::mxg::NS in [set [lindex [c.caps info vars features] 0]]}] \
            [llength [::mxg::sent c device]] [xsearch $::mxg::Answers($id) error service-unavailable -get tag] \
            [c matrix Routes $::mxg::BOBJID] [c matrix entryOf $::mxg::BOBJID]
    } -result {0 0 service-unavailable 0 {}}

test matrix-unset-is-on \
    {olm_enabled unset (on by default since 1.3.0): megolm/0 in our caps with no gateway (megolm-0 needs none), MatrixRTC's feature only once a gateway is found; the device's item published, nothing registered} \
    {*}$::mxg::common -body {
        [c cget -owner] setting set -key olm_enabled -value ""
        c matrix OnSetting olm_enabled ""
        set feats {set [lindex [c.caps info vars features] 0]}
        set before [list [expr {$::mxg::NS in [eval $feats]}] [expr {"https://ns.another.im/matrix-rtc/0" in [eval $feats]}]]
        ::mxg::up c
        list [c matrix Enabled] $before [expr {$::mxg::NS in [eval $feats]}] \
            [expr {![c has matrixrtc] || "https://ns.another.im/matrix-rtc/0" in [eval $feats]}] \
            [llength [::mxg::sent c device]] [dict exists $::mxg::Devices $::mxg::ME [c matrix OwnDevice]] [c matrix Routes $::mxg::BOBJID]
    } -result {1 {1 0} 1 1 0 1 1}

test matrix-on-with-no-gateway-needs-none \
    {on (unset), and the server's item and the roster's transport are no Matrix gateway: one disco#info of the transport and nothing else sent there, no MatrixRTC in our caps, a chat at that domain is no Matrix chat; megolm/0 itself is up -- the feature in our caps, the device made and its item published (megolm-0 works with no gateway); the same at the next connect} \
    {*}$::mxg::common -body {
        [c cget -owner] setting set -key olm_enabled -value ""
        c matrix OnSetting olm_enabled ""
        set ::mxg::Features 0
        ::mxg::up c
        c conn fire_disconnect gone
        c conn fire_ready 0
        ::mxg::pump
        set feats [set [lindex [c.caps info vars features] 0]]
        set tags [lmap g $::mxg::Got { dict getdef [lindex [dict get [lindex $g 1] children] 0] ns "" }]
        list [c matrix Enabled] [lsort -unique $tags] [expr {[llength $tags] <= 4}] \
            [expr {$::mxg::NS in $feats}] [expr {"https://ns.another.im/matrix-rtc/0" in $feats}] \
            [regexp {^[A-Z2-7]{16}$} [c matrix A device_id]] [c matrix A gw] [c matrix IsMatrix $::mxg::BOBJID] \
            [c matrix Routes $::mxg::BOBJID] [dict exists $::mxg::Devices $::mxg::ME [c matrix OwnDevice]]
    } -result {1 http://jabber.org/protocol/disco#info 1 1 0 1 {} 0 0 1}

# ---- the chat list, a backup, the wire ---------------------------------------------------

test matrix-chat-entry-backup-and-state \
    {ChatEntry.matrix says encrypted and the trust in a word; a backup carries the device and user rows but no Olm account, session or seed; matrix state lists the members and their devices} \
    {*}$::mxg::common -body {
        ::mxg::up c
        c message send -chat $::mxg::BOBJID -body "hello"
        ::mxg::pump
        set entry ""
        foreach e [c chatlist get] { if {[dict get $e jid] eq $::mxg::BOBJID} { set entry $e } }
        set xml [::tacky_backup::WriteUser [c store] [dict create jid juliet@capulet.lit enabled 1 password ""] 0]
        set keys {}
        foreach el [regexp -all -inline {<module-state[^>]*>} $xml] {
            if {![regexp {module=.matrix.} $el] || ![regexp {key=.([^'"]*)} $el -> k]} continue
            lappend keys [lindex [split $k /] 0]
        }
        set st [c matrix state -jid $::mxg::BOBJID]
        set bob [lsearch -inline -index 1 [lmap m [dict get $st members] { list x [dict get $m mxid] [llength [dict get $m devices]] }] $::mxg::BOB]
        list [dict get $entry matrix] [lsort -unique $keys] [string match *hello* $xml] \
            [dict get $st encrypted] [dict get $st direct] [lindex $bob 2] [regexp {^![^:]+:} [dict get $st room_id]]
    } -result {{encrypted 1 trust unverified gateway 1} {device user} 1 1 1 2 1}

test matrix-wire-methods-answer \
    {own_keys, devices, members, pull and the refusals of what is no chat or no verification} \
    {*}$::mxg::common -body {
        ::mxg::up c
        c message send -chat $::mxg::BOBJID -body "x"
        ::mxg::pump
        set ::_emitted {}
        c matrix pull -event State -jid $::mxg::BOBJID
        list [llength [c matrix devices -mxid $::mxg::BOB]] [llength [c matrix members -jid $::mxg::BOBJID]] \
            [dict get [::mxg::last matrix <State>] -encrypted] \
            [::mxg::code {c matrix state -jid montague.lit}] [::mxg::code {c matrix sas_match -txn nope}] \
            [::mxg::code {c matrix pull -event Nope}]
    } -result {2 2 1 {MATRIX NO_CHAT} {MATRIX NO_SAS} {MATRIX ARG}}

# Bob's side of an in-room verification in the DM: what c sends in the room
# (Megolm, read by his phone) into his engine, his answers as his own room
# events.
proc ::mxg::sasBobRoom {room} {
    upvar #0 ::mxg::SeenReads seen
    if {![info exists seen]} { set seen 0 }
    set moved 1
    while {$moved} {
        set moved 0
        ::mxg::pump
        set reads [::mxg::peer::read BOBPHONEAA]
        foreach g [lrange $reads $seen end] {
            incr seen
            lassign $g type content evid
            set msgtype [::mxg::M jval $content msgtype]
            if {$type eq "m.room.message" && $msgtype eq "m.key.verification.request"} {
                set ::mxg::B [::mxg::M sas new responder room $evid \
                    [dict create user $::mxg::BOB device BOBPHONEAA] \
                    [dict create user $::mxg::ME device [::mxg::M jval $content from_device]] [clock milliseconds]]
                set r [::mxg::M sas ready $::mxg::B]
            } elseif {[string match m.key.verification.* $type]} {
                set r [::mxg::M sas receive $::mxg::B $type $content [clock milliseconds]]
            } else {
                continue
            }
            set moved 1
            set ::mxg::B [dict get $r state]
            foreach o [dict get $r out] {
                lassign $o t c
                ::mxg::peer::sayContent BOBPHONEAA $room $t $c [::mxg::peer::outbound BOBPHONEAA $room]
            }
        }
    }
}

test matrix-sas-in-the-dm-verifies-the-user \
    {verify_user without -device: the request is an m.room.message in the DM (Megolm), every step relates to its event id; at the emoji both agree, and the MACs make bob's device verified} \
    {*}$::mxg::common -body {
        ::mxg::up c
        c message send -chat $::mxg::BOBJID -body "hi"
        ::mxg::pump
        set room [lindex [dict keys $::mxg::Rooms] 0]
        set s [c matrix verify_user -mxid $::mxg::BOB]
        set txn [dict get $s txn]
        set ::mxg::SeenReads 0
        ::mxg::sasBobRoom $room
        set ev [::mxg::last matrix <Sas>]
        set ours [lmap e [dict get $ev -emoji] { dict get $e emoji }]
        set theirs [lmap i [dict get $::mxg::B emoji] { lindex $::tacky_calls::SAS_EMOJI $i 0 }]
        set out [list [dict get $ev -stage] [dict get $ev -device] [expr {$ours eq $theirs && [llength $ours] == 7}]]
        c matrix sas_match -txn $txn
        set r [::mxg::M sas mac $::mxg::B [::mxg::bobKeys] [::mxg::cKeys]]
        set ::mxg::B [dict get $r state]
        foreach o [dict get $r out] {
            ::mxg::peer::sayContent BOBPHONEAA $room {*}$o [::mxg::peer::outbound BOBPHONEAA $room]
        }
        ::mxg::sasBobRoom $room
        set d [lindex [lmap x [c matrix devices -mxid $::mxg::BOB] { if {[dict get $x device_id] ne "BOBPHONEAA"} continue; set x }] 0]
        lappend out [dict get [::mxg::last matrix <Sas>] -stage] [dict get $d trust] \
            [llength [::mxg::rows c $::mxg::BOBJID]]
    } -result {keys BOBPHONEAA 1 done verified 1}

test matrix-a-room-event-is-opened-for-the-room-path \
    {decryptRoom (muc.tcl's hook) opens a room's Megolm groupchat event to its plaintext, keeping the room's occupant from; a plain groupchat stanza passes unchanged} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set rjid !abc%matrix.org@mx.example
        set room [::mxg::newRoom $rjid 0 1 [dict create $::mxg::ME join $::mxg::BOB join]]
        set g [::mxg::peer::outbound BOBPHONEAA $room]
        ::mxg::pump
        set ct [::tacky::olm group encrypt $g [encoding convertto utf-8 [::mxg::M megolm_wrap $room m.room.message \
            [::mxg::M jobj msgtype [::mxg::M jstr m.text] body [::mxg::M jstr "to the room"]]]]]
        set me [::mxg::peer::id BOBPHONEAA]
        set ev [::mxg::M megolm_event [dict get $me curve25519] BOBPHONEAA [::tacky::olm group id $g] $ct]
        set st [j message -type groupchat -from $rjid/bob:matrix.org -to [::mxg::full c] -id g1 {
            j body -body "Encrypted message (Matrix)"
            j event -ns $::mxg::NS -type m.room.encrypted -id {$r9} -room $room -sender $::mxg::BOB \
                -body [::mxg::M jtext $ev]
        }]
        set n [c matrix decryptRoom $rjid $st]
        set plain [j message -type groupchat -from $rjid/bob:matrix.org -to [::mxg::full c] { j body -body hi }]
        list [xsearch $n body -get body] [xsearch $n -get @from] [xsearch $n origin-id -get @id] \
            [dict get $n matrix_decrypted] [expr {[c matrix decryptRoom $rjid $plain] eq $plain}]
    } -result {{to the room} !abc%matrix.org@mx.example/bob:matrix.org {$r9} 1 1}

test matrix-an-encrypted-event-marks-its-room-encrypted \
    {a room first heard of through an m.room.encrypted event (an archived one with no key here) is encrypted: the next send is Megolm, never in clear} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set room [::mxg::dm]
        set g [::mxg::peer::outbound BOBPHONEAA $room 0]
        ::mxg::peer::say BOBPHONEAA $room "unread" {} 0
        ::mxg::pump
        set out [list [c matrix Routes $::mxg::BOBJID] [dict get [c matrix entryOf $::mxg::BOBJID] encrypted]]
        c message send -chat $::mxg::BOBJID -body "secret"
        ::mxg::pump
        lappend out [lindex [lsearch -inline -index 0 -all $::mxg::Events message] end 3] \
            [dict get [lindex [::mxg::rows c $::mxg::BOBJID] end] encryption]
    } -result {1 1 m.room.encrypted matrix}

test matrix-a-joined-room-is-asked-its-room-info \
    {a Matrix room joined that the device has not heard of is asked its <room-info/> at once, so the first message into an encrypted one is Megolm; an unencrypted one stays plain} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set rjid !enc%matrix.org@mx.example
        set room [::mxg::newRoom $rjid 0 1 [dict create $::mxg::ME join $::mxg::BOB join]]
        set pjid !plain%matrix.org@mx.example
        ::mxg::newRoom $pjid 0 0 [dict create $::mxg::ME join $::mxg::BOB join]
        set out [list [c matrix Routes $rjid]]
        c emit muc <Joined> -jid $rjid -nick juliet
        c emit muc <Joined> -jid $pjid -nick juliet
        ::mxg::pump
        lappend out [c matrix Routes $rjid] [dict get [c matrix state -jid $rjid] room_id] \
            [c matrix Routes $pjid] [dict get [c matrix state -jid $pjid] encrypted]
        string map [list $room ROOM] $out
    } -result {0 1 ROOM 0 0}

test matrix-a-synced-verification-verifies-the-users-devices \
    {a verification from another of our devices (the sync store's verified tier, matrix-verified/<mxid>, since 1.4.0) verifies the user here and every device of theirs that chains to the master key, as the SAS did on the device that ran it, and tells the host (<Members>, <State>) of the chats it touches; a device not cross-signed and a blocked one stay as they are} \
    {*}$::mxg::common -body {
        ::mxg::up c
        c message send -chat $::mxg::BOBJID -body "hi"
        ::mxg::pump
        set m MASTERKEYOFBOBxxxxxxxxxxxxxxxxxxxxxxxxxxxxx
        c matrix Put user/$::mxg::BOB [dict merge [c matrix Get user/$::mxg::BOB] [dict create master $m verified 0]]
        set devs [lmap x [c matrix devices -mxid $::mxg::BOB] { dict get $x device_id }]
        lassign $devs d1 d2
        set r1 [c matrix Get device/$::mxg::BOB/$d1]
        dict set r1 signed_by_ssk 1
        c matrix Put device/$::mxg::BOB/$d1 $r1
        set ts [clock microseconds]
        set ::_emitted {}
        ::mxg::remote c verified matrix-verified/$::mxg::BOB "{\"master\":\"$m\"}" $ts
        set out [list [dict get [c matrix Get user/$::mxg::BOB] verified]]
        foreach x [c matrix devices -mxid $::mxg::BOB] {
            lappend out [dict get $x device_id] [dict get $x trust]
        }
        lappend out [expr {[llength [::mxg::events matrix <Members>]] > 0}] \
            [dict get [c matrix Get xsign_verified/$::mxg::BOB] ts]
        string map [list $d1 SIGNED $d2 UNSIGNED $ts TS] $out
    } -result {1 SIGNED verified UNSIGNED unverified 1 TS}

test matrix-a-device-list-change-reaches-the-new-device \
    {bob adds a device: his node's event makes the device read his keys again, and the new device gets the room key of the session as it stands (megolm-0 §7: a device gone rotates, one come does not)} \
    {*}$::mxg::common -body {
        ::mxg::up c
        c message send -chat $::mxg::BOBJID -body "before"
        ::mxg::pump
        set acc3 [::tacky::olm account new]
        ::tacky::olm account generate_one_time_keys $acc3 2
        set ::mxg::peer::Acc(BOBTABLETC) $acc3
        dict set ::mxg::Devices $::mxg::BOB BOBTABLETC [::mxg::M device_keys $acc3 $::mxg::BOB BOBTABLETC]
        set otks [::mxg::M one_time_keys_json $acc3 $::mxg::BOB BOBTABLETC]
        foreach k [::mxg::M jkeys $otks] { dict lappend ::mxg::Otks "$::mxg::BOB BOBTABLETC" [list $k [::mxg::M jget $otks $k]] }
        ::mxg::devicesChanged
        ::mxg::pump
        set out [list [llength [c matrix devices -mxid $::mxg::BOB]]]
        c message send -chat $::mxg::BOBJID -body "after"
        ::mxg::pump
        set keys [lmap x $::mxg::Events {
            if {[lindex $x 0] ne "todevice" || [lindex $x 3] ne "m.room.encrypted"} continue
            lindex $x 2
        }]
        set sids [lmap x $::mxg::Events { if {[lindex $x 0] ne "message"} continue; ::mxg::M jval [lindex $x 5] session_id }]
        lappend out [expr {"BOBTABLETC" in $keys}] [expr {[lindex $sids 0] eq [lindex $sids 1]}]
    } -result {3 1 1}

test matrix-a-thousand-events-with-rotations-and-late-keys \
    {the timeline gate: bob sends 1,000 Megolm events to both devices, his session rotating every 100 and every fifth session's key held back until its ten events came; all 1,000 rows on each device end decrypted, in order, none lost or doubled} \
    {*}$::mxg::common -body {
        ::mxg::up
        set room [::mxg::dm]
        set texts {}
        for {set s 0} {$s < 10} {incr s} {
            ::mxg::peer::rotate BOBPHONEAA $room
            set late [expr {$s % 5 == 4}]
            ::mxg::peer::outbound BOBPHONEAA $room [expr {!$late}]
            for {set i 0} {$i < 100} {incr i} {
                set t "m[expr {$s * 100 + $i}]"
                lappend texts $t
                ::mxg::peer::say BOBPHONEAA $room $t {} 0
                if {$i % 25 == 24} { ::mxg::pump }
            }
            if {$late} { ::mxg::peer::outbound BOBPHONEAA $room 1 }
            ::mxg::pump
        }
        set out {}
        foreach cl {c e} {
            set bodies [::mxg::bodies $cl $::mxg::BOBJID]
            lappend out [llength $bodies] [expr {$bodies eq $texts}] \
                [llength [lsearch -all [::mxg::field $cl $::mxg::BOBJID unreadable] matrix_key]]
        }
        return $out
    } -result {1000 1 0 1000 1 0}

test matrix-what-an-encrypted-matrix-chat-cannot-carry-is-refused \
    {a caption set on a file afterwards (set_caption) in an encrypted Matrix chat is refused {MATRIX REFUSED <what>}, nothing sent in clear; a file, (since 1.2.0) a reaction and (since 1.3.0) a location, a sticker and a forward are carried} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set ts [c message send_file -chat $::mxg::BOBJID -path [::mxg::mkfile f.txt hello]]
        ::mxg::pump
        set n [llength [lsearch -all -index 0 $::mxg::Events message]]
        list [::mxg::code {c message set_caption -chat $::mxg::BOBJID -id [row_id_of c $::mxg::BOBJID $ts] -caption here}] \
            [expr {[llength [lsearch -all -index 0 $::mxg::Events message]] == $n}] \
            [string is entier -strict $ts]
    } -result {{MATRIX REFUSED {a caption}} 1 1}

# ---- reactions (since 1.2.0) --------------------------------------------------------

test matrix-our-reaction-is-an-annotation-and-goes-back-by-redaction \
    {a reaction in the encrypted DM is an m.reaction inside Megolm (m.annotation of the message's event, the emoji its key) that bob reads, ours at once on the row and on our other device through the carbon; taking it back redacts that reaction event, and a second emoji is a second event} \
    {*}$::mxg::common -body {
        ::mxg::up
        set room [::mxg::dm]
        set ts [c message send -chat $::mxg::BOBJID -body "react to me"]
        ::mxg::pump
        set target [lindex [lsearch -inline -index 0 -all $::mxg::Events message] end 4]
        c message react -chat $::mxg::BOBJID -id [row_id_of c $::mxg::BOBJID $ts] -emoji 👍
        ::mxg::pump
        set r [lindex [::mxg::peer::read BOBPHONEAA] end]
        set rel [::mxg::M jget [lindex $r 1] m.relates_to]
        set mine [c message messagestore reactionsForMessage $::mxg::BOBJID $ts]
        set erow [lindex [::mxg::rows e $::mxg::BOBJID] end]
        set theirs [e message messagestore reactionsForMessage $::mxg::BOBJID [dict get $erow timestamp]]
        set out [list [lindex $r 0] [::mxg::M jval $rel rel_type] [expr {[::mxg::M jval $rel event_id] eq $target}] \
            [::mxg::M jval $rel key] [dict keys $mine] [dict get $mine 👍 mine] [dict keys $theirs] [dict get $theirs 👍 mine]]
        set reactEv [lindex [lsearch -inline -index 0 -all $::mxg::Events message] end 4]
        c message react -chat $::mxg::BOBJID -id [row_id_of c $::mxg::BOBJID $ts] -emoji ❤
        ::mxg::pump
        lappend out [::mxg::M jval [lindex [::mxg::peer::read BOBPHONEAA] end 1] m.relates_to key]
        c message react -chat $::mxg::BOBJID -id [row_id_of c $::mxg::BOBJID $ts] -emoji 👍
        ::mxg::pump
        lappend out [expr {[list redact $::mxg::BOBJID $reactEv] in $::mxg::Events}] \
            [dict keys [c message messagestore reactionsForMessage $::mxg::BOBJID $ts]] \
            [llength [lsearch -all -index 0 $::mxg::Events redact]]
    } -result {m.reaction m.annotation 1 👍 👍 1 👍 1 ❤ 1 ❤ 1}

test matrix-a-reaction-from-bob-shows-and-goes-when-he-redacts-it \
    {bob's m.reaction inside Megolm is his reaction on the row (one set of every emoji he gave it), and his redaction of one reaction event takes that emoji alone back; the message itself is untouched} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set room [::mxg::dm]
        set ev [::mxg::peer::say BOBPHONEAA $room "hello"]
        ::mxg::pump
        set ts [dict get [lindex [::mxg::rows c $::mxg::BOBJID] end] timestamp]
        set g [::mxg::peer::outbound BOBPHONEAA $room]
        proc ann {key} [string map [list @EV@ $ev] {
            ::mxg::M jobj m.relates_to [::mxg::M jobj rel_type [::mxg::M jstr m.annotation] \
                event_id [::mxg::M jstr {@EV@}] key [::mxg::M jstr $key]]
        }]
        ::mxg::peer::sayContent BOBPHONEAA $room m.reaction [ann 👍] $g
        ::mxg::pump
        set thumbsEv $::mxg::EvSeq
        ::mxg::peer::sayContent BOBPHONEAA $room m.reaction [ann 🎉] $g
        ::mxg::pump
        set agg [c message messagestore reactionsForMessage $::mxg::BOBJID $ts]
        set out [list [dict keys $agg] [dict get $agg 👍 mine] [llength [::mxg::rows c $::mxg::BOBJID]]]
        ::mxg::fromBob $room m.room.redaction [::mxg::M jobj] "" [list attrs [list -redacts "\$b$thumbsEv"]]
        ::mxg::pump
        set row [lindex [::mxg::rows c $::mxg::BOBJID] end]
        lappend out [dict keys [c message messagestore reactionsForMessage $::mxg::BOBJID $ts]] \
            [dict get $row retracted] [llength [::mxg::rows c $::mxg::BOBJID]] \
            [expr {[::mxg::last message <Reactions>] ne ""}]
    } -result {{👍 🎉} 0 1 🎉 0 1 1}

test matrix-our-reaction-is-taken-back-from-our-other-device \
    {the gateway's <sent/> reaching our other device too (since 1.3.0): our reaction made on c is taken back on e by redacting its event (e kept it under the carbon's XMPP id and re-keyed it), whether the <sent/> comes after the carbon or before it; and bob's reaction to our own message is matched on e, which read that message only as a carbon} \
    {*}$::mxg::common -body {
        ::mxg::up
        set room [::mxg::dm]
        set out {}
        foreach order {after before} {
            set ::mxg::SentCopies $order
            set ts [c message send -chat $::mxg::BOBJID -body "react to me ($order)"]
            ::mxg::pump
            set msgEv [lindex [lsearch -inline -index 0 -all $::mxg::Events message] end 4]
            c message react -chat $::mxg::BOBJID -id [row_id_of c $::mxg::BOBJID $ts] -emoji 👍
            ::mxg::pump
            set reactEv [lindex [lsearch -inline -index 0 -all $::mxg::Events message] end 4]
            set ets [dict get [lindex [::mxg::rows e $::mxg::BOBJID] end] timestamp]
            e message react -chat $::mxg::BOBJID -id [row_id_of e $::mxg::BOBJID $ets] -emoji 👍
            ::mxg::pump
            lappend out [expr {[list redact $::mxg::BOBJID $reactEv] in $::mxg::Events}] \
                [dict keys [e message messagestore reactionsForMessage $::mxg::BOBJID $ets]]
        }
        # Bob's reaction to the last message of ours, named by its event id.
        ::mxg::peer::sayContent BOBPHONEAA $room m.reaction [::mxg::M jobj m.relates_to [::mxg::M jobj \
            rel_type [::mxg::M jstr m.annotation] event_id [::mxg::M jstr $msgEv] key [::mxg::M jstr 🎉]]] \
            [::mxg::peer::outbound BOBPHONEAA $room]
        ::mxg::pump
        lappend out [dict keys [e message messagestore reactionsForMessage $::mxg::BOBJID $ets]] \
            [expr {"🎉" in [dict keys [c message messagestore reactionsForMessage $::mxg::BOBJID $ts]]}]
    } -result {1 {} 1 {} 🎉 1}

test matrix-a-reaction-known-by-its-xmpp-id-asks-its-event-id-first \
    {with no <sent/> on our other device (an older gateway, or e away when it went), e takes back the reaction c made by asking the gateway the event id of the carbon's XMPP id (<event-id/>) and redacting that event} \
    {*}$::mxg::common -body {
        ::mxg::up
        set room [::mxg::dm]
        set ev [::mxg::peer::say BOBPHONEAA $room "react to bob"]
        ::mxg::pump
        set ts [dict get [lindex [::mxg::rows c $::mxg::BOBJID] end] timestamp]
        c message react -chat $::mxg::BOBJID -id [row_id_of c $::mxg::BOBJID $ts] -emoji 👍
        ::mxg::pump
        set reactEv [lindex [lsearch -inline -index 0 -all $::mxg::Events message] end 4]
        set ets [dict get [lindex [::mxg::rows e $::mxg::BOBJID] end] timestamp]
        set before [llength [::mxg::sent e event-id]]
        e message react -chat $::mxg::BOBJID -id [row_id_of e $::mxg::BOBJID $ets] -emoji 👍
        ::mxg::pump
        list [expr {[llength [::mxg::sent e event-id]] - $before}] \
            [expr {[list redact $::mxg::BOBJID $reactEv] in $::mxg::Events}] \
            [dict keys [e message messagestore reactionsForMessage $::mxg::BOBJID $ets]]
    } -result {1 1 {}}

# ---- files (phase 2) ------------------------------------------------------------

test matrix-a-file-is-encrypted-uploaded-and-sent-as-an-encrypted-file \
    {send_file in the encrypted DM: the ciphertext (not the bytes) PUT on the account's store, <media-id/> asked for its url, an m.file with the EncryptedFile inside Megolm that bob decrypts to the same bytes; the row's attachment names the mxc with its key; our other device reads the carbon's share and fetches it back through <media-fetch/>} \
    {*}$::mxg::common -body {
        ::mxg::up
        set bytes [string repeat "Romeo, Romeo! " 300]
        set path [::mxg::mkfile letter.txt $bytes]
        set ts [c message send_file -chat $::mxg::BOBJID -path $path -mime text/plain]
        ::mxg::pump
        set asked [lsearch -all -inline -index 0 $::mxg::Events media-id]
        set putUrl [lindex [lindex $asked 0] 2]
        set out [list [llength $asked] [expr {$::mxg::Blobs($putUrl) ne $bytes}] \
            [expr {[string length $::mxg::Blobs($putUrl)] == [string length $bytes]}]]
        set got [lindex [::mxg::peer::read BOBPHONEAA] end]
        set c [lindex $got 1]
        set fileObj [::mxg::M jget $c file]
        lappend out [::mxg::M jval $c msgtype] [::mxg::M jval $c body] [::mxg::M jval $c info mimetype] \
            [::mxg::M jval $c info size] [::mxg::M jval $fileObj url] \
            [expr {[::mxg::M decrypt_file $fileObj $::mxg::Blobs($putUrl)] eq $bytes}]
        set row [lindex [::mxg::rows c $::mxg::BOBJID] 0]
        set att [lindex [dict get $row attachments] 0]
        lappend out [regexp {^mxc://capulet.lit/m[0-9]+#[0-9a-f]{160}$} [dict get $att url]] \
            [dict get $row server_status] [dict get $row encryption] [dict get $att name]
        # Our own device: the carbon's share, fetched back and decrypted.
        set erow [lindex [::mxg::rows e $::mxg::BOBJID] 0]
        set eatt [lindex [dict getdef $erow attachments {}] 0]
        lappend out [expr {[dict getdef $eatt url ""] eq [dict get $att url]}] [dict get $erow encryption]
        lappend out [expr {[::mxg::fetchBytes e [dict get $eatt url]] eq $bytes}] \
            [llength [lsearch -all -inline -index 0 $::mxg::Events media-fetch]]
    } -result {1 1 1 m.file letter.txt text/plain 4200 mxc://capulet.lit/m1 1 1 {} matrix letter.txt 1 matrix 1 1}

test matrix-a-file-from-the-peer-is-fetched-checked-and-decrypted \
    {bob's m.image with an EncryptedFile: an attachment row (image, its name, size and type) whose mxc url is fetched automatically (the gateway's copy is on the account's own store), checked against its SHA-256 and decrypted to his bytes; a copy whose ciphertext was changed is refused on the hash} \
    {*}$::mxg::common -body {
        ::mxg::up
        set room [::mxg::dm]
        set pic [string repeat "\x89PNG picture bytes " 50]
        ::mxg::peer::sendFile BOBPHONEAA $room pic.png $pic image/png 1 640 480
        ::mxg::pump
        set row [lindex [::mxg::rows e $::mxg::BOBJID] end]
        set att [lindex [dict getdef $row attachments {}] 0]
        set out [list [dict get $row encryption] [dict get $att type] [dict get $att name] \
            [dict get $att size] [dict get $att mime] [dict get $att width] [dict get $att height] \
            [regexp {^mxc://matrix.org/bob[0-9]+#[0-9a-f]{160}$} [dict get $att url]]]
        lappend out [expr {[::mxg::fetchBytes e [dict get $att url] 1] eq $pic}] [expr {![string match "*#*" [log_url [dict get $att url]]]}]
        # Kept sealed at rest (the default mode), under a key row of its own.
        set disk [::mxg::readb [e file AttachPath [dict get $att url]]]
        lappend out [expr {$disk ne $pic && [string length $disk] > 0}] \
            [llength [e file AttachKeyRow [e file UrlHash [dict get $att url]]]]
        # A second file whose stored ciphertext was tampered with.
        ::mxg::peer::sendFile BOBPHONEAA $room doc.pdf [string repeat "pdf " 100] application/pdf
        ::mxg::pump
        set att2 [lindex [dict get [lindex [::mxg::rows e $::mxg::BOBJID] end] attachments] 0]
        set url [dict get $::mxg::MxcUrl [dict get [::mxg::M media_parse [dict get $att2 url]] mxc]]
        set b $::mxg::Blobs($url)
        set ::mxg::Blobs($url) [string replace $b 10 10 [expr {[string index $b 10] eq "a" ? "b" : "a"}]]
        lappend out [::mxg::fetch e [dict get $att2 url]]
    } -result {matrix image pic.png 950 image/png 640 480 1 1 1 1 2 {failed: decrypt: the file's SHA-256 does not match}}

# The browser worker's shape: -transfer memory, the page moving sealed files.
set ::mxg::browser [::mxg::makeEnv {-transfer memory -transfer-sealed 1}]

test matrix-a-file-from-a-browser-worker \
    {under -transfer memory -transfer-sealed 1 (the browser worker): our file in the encrypted DM is PUT by the host from the ciphertext's path, bob decrypts it; bob's file is fetched by the host into the path the download names (a keyed mxc) and decrypted here; the key is in no <Transfer>; a plain mxc's fetch is still refused at once} \
    {*}$::mxg::browser -body {
        ::mxg::up
        set bytes [string repeat "Romeo, Romeo! " 300]
        set ts [c message send_file -chat $::mxg::BOBJID -path [::mxg::mkfile letter.txt $bytes] -mime text/plain]
        ::mxg::pump
        set asked [lsearch -all -inline -index 0 $::mxg::Events media-id]
        set putUrl [lindex [lindex $asked 0] 2]
        set got [lindex [::mxg::peer::read BOBPHONEAA] end]
        set fileObj [::mxg::M jget [lindex $got 1] file]
        set out [list [llength $asked] [expr {$::mxg::Blobs($putUrl) ne $bytes}] \
            [expr {[::mxg::M decrypt_file $fileObj $::mxg::Blobs($putUrl)] eq $bytes}]]
        set room [::mxg::dm]
        set pic [string repeat "\x89PNG picture bytes " 50]
        ::mxg::peer::sendFile BOBPHONEAA $room pic.png $pic image/png 1 640 480
        ::mxg::pump
        set att [lindex [dict getdef [lindex [::mxg::rows e $::mxg::BOBJID] end] attachments {}] 0]
        lappend out [expr {[::mxg::fetchBytes e [dict get $att url]] eq $pic}]
        set evs [lmap e $::_emitted {
            if {[lindex $e 0] ne "file" || [lindex $e 1] ne "<Transfer>"} continue
            lrange $e 2 end
        }]
        set frag [lindex [split [dict get $att url] #] 1]
        dict set ::mxg::MxcUrl mxc://matrix.org/plain https://upload.capulet.lit/get/plain
        lappend out [llength [lsearch -all -index 3 $evs PUT]] [expr {[llength [lsearch -all -index 3 $evs GET]] >= 1}] \
            [expr {[string first $frag [join $evs]] < 0}] \
            [llength [lmap e $evs { if {[string first # [dict get $e -url]] >= 0} { set e } else continue }]] \
            [regexp -nocase {[0-9a-f]{160}} [join $evs]] \
            [string match "failed: *no transfer backend" [::mxg::fetch e mxc://matrix.org/plain]]
    } -result {1 1 1 1 1 1 1 0 0 1}

# A tiny PNG's bytes (its signature, an IHDR and filler): what the
# thumbnail sniff takes for a picture.
proc ::mxg::png {n} { return "\x89PNG\r\n\x1a\n\x00\x00\x00\x0dIHDR[string repeat \x07 $n]" }

test matrix-a-received-image-gets-its-thumbnail \
    {bob's m.image with a thumbnail_file: the library fetches the thumbnail itself (the gateway asked where it is, as for the file), checks and decrypts it, and the row's attachment gets it as a data: URI with thumbnail_info's width and height, told as a patch; the picture itself is not fetched; a second look changes nothing} \
    {*}$::mxg::common -body {
        ::mxg::up
        set room [::mxg::dm]
        set tb [::mxg::png 300]
        set before [llength [lsearch -all -inline -index 0 $::mxg::Events media-fetch]]
        set ::_emitted {}
        ::mxg::peer::sendImage BOBPHONEAA $room pic.png [string repeat "big picture " 500] image/png $tb image/png
        ::mxg::pump
        set att [lindex [dict getdef [lindex [::mxg::rows e $::mxg::BOBJID] end] attachments {}] 0]
        set fetched [expr {[llength [lsearch -all -inline -index 0 $::mxg::Events media-fetch]] - $before}]
        set patched [llength [lmap ev $::_emitted { if {[lindex $ev 0] eq "message" && [lindex $ev 1] in {<Patch> <Edited> <Updated>}} { set ev } else continue }]]
        list [expr {[dict getdef $att thumb ""] eq "data:image/png;base64,[binary encode base64 $tb]"}] \
            [dict getdef $att thumb_width ""] [dict getdef $att thumb_height ""] $fetched \
            [expr {![dict exists $att thumb_mxc] && ![string match *mxc* [dict getdef $att thumb ""]]}] \
            [expr {$patched > 0}]
    } -result {1 96 72 1 1 1}

test matrix-a-received-thumbnail-follows-the-auto-download-rule \
    {with attachment_autofetch never the thumbnail is not fetched (the gateway not even asked), as the file would not be; the row has no thumbnail} \
    {*}$::mxg::common -body {
        ::mxg::up
        set room [::mxg::dm]
        [c cget -owner] setting set -key attachment_autofetch -value never
        set before [llength [lsearch -all -inline -index 0 $::mxg::Events media-fetch]]
        ::mxg::peer::sendImage BOBPHONEAA $room pic.png [string repeat "big picture " 50] image/png [::mxg::png 100] image/png
        ::mxg::pump
        [c cget -owner] setting set -key attachment_autofetch -value ""
        set att [lindex [dict getdef [lindex [::mxg::rows e $::mxg::BOBJID] end] attachments {}] 0]
        list [dict getdef $att thumb ""] [expr {[llength [lsearch -all -inline -index 0 $::mxg::Events media-fetch]] - $before}]
    } -result {{} 0}

test matrix-a-bad-received-thumbnail-is-dropped \
    {no thumbnail on the row for one whose thumbnail_info says it is over 256 KiB (not fetched), one whose bytes are over it though the event says less (stopped at the cap), one that is no picture by its bytes (a "PNG" of text), one whose ciphertext was changed (its hash)} \
    {*}$::mxg::common -body {
        ::mxg::up
        set room [::mxg::dm]
        set out {}
        ::mxg::peer::sendImage BOBPHONEAA $room a.png aaaa image/png [::mxg::png 100] image/png 300000
        ::mxg::peer::sendImage BOBPHONEAA $room b.png bbbb image/png [::mxg::png 300000] image/png 1000
        ::mxg::peer::sendImage BOBPHONEAA $room c.png cccc image/png [string repeat "not a picture " 20] image/png
        set turl [::mxg::peer::sendImage BOBPHONEAA $room d.png dddd image/png [::mxg::png 100] image/png]
        set b $::mxg::Blobs($turl)
        set ::mxg::Blobs($turl) [string replace $b 20 20 [expr {[string index $b 20] eq "a" ? "b" : "a"}]]
        ::mxg::pump
        foreach r [lrange [::mxg::rows e $::mxg::BOBJID] end-3 end] {
            set att [lindex [dict getdef $r attachments {}] 0]
            lappend out [dict get $att name] [dict getdef $att thumb ""]
        }
        set out
    } -result {a.png {} b.png {} c.png {} d.png {}}

test matrix-a-large-received-thumbnail-is-shown \
    {a thumbnail of 200000 bytes, more than we attach ourselves and what another Matrix client's may be, is fetched and put on the row whole; the picture itself is not fetched} \
    {*}$::mxg::common -body {
        ::mxg::up
        set room [::mxg::dm]
        set tb [::mxg::png 200000]
        set before [llength [lsearch -all -inline -index 0 $::mxg::Events media-fetch]]
        ::mxg::peer::sendImage BOBPHONEAA $room big.png [string repeat "picture " 50] image/png $tb image/png 200000
        ::mxg::pump
        set att [lindex [dict getdef [lindex [::mxg::rows e $::mxg::BOBJID] end] attachments {}] 0]
        list [expr {[dict getdef $att thumb ""] eq "data:image/png;base64,[binary encode base64 $tb]"}] \
            [expr {[llength [lsearch -all -inline -index 0 $::mxg::Events media-fetch]] - $before}]
    } -result {1 1}

test matrix-a-received-thumbnail-is-fetched-once-per-row \
    {the same event again (an archive replay) on a row that has its thumbnail starts no download of it, and the row keeps it} \
    {*}$::mxg::common -body {
        ::mxg::up
        set room [::mxg::dm]
        set tb [::mxg::png 120]
        ::mxg::peer::sendImage BOBPHONEAA $room pic.png [string repeat "picture " 50] image/png $tb image/png
        ::mxg::pump
        set ups [llength [::mxg::events file <Update>]]
        set gw [llength [lsearch -all -inline -index 0 $::mxg::Events media-fetch]]
        foreach cl {c e} { $cl conn feed $::mxg::LastStanza }
        ::mxg::pump
        set att [lindex [dict getdef [lindex [::mxg::rows e $::mxg::BOBJID] end] attachments {}] 0]
        list [expr {[llength [::mxg::events file <Update>]] - $ups}] \
            [expr {[llength [lsearch -all -inline -index 0 $::mxg::Events media-fetch]] - $gw}] \
            [expr {[dict getdef $att thumb ""] eq "data:image/png;base64,[binary encode base64 $tb]"}]
    } -result {0 0 1}

test matrix-a-received-thumbnail-after-a-late-key \
    {bob's picture sent before its room key is a placeholder; when the key comes the row gets its attachment and the thumbnail is fetched onto it} \
    {*}$::mxg::common -body {
        ::mxg::up
        set room [::mxg::dm]
        set tb [::mxg::png 80]
        ::mxg::peer::sendImage BOBLAPTOPB $room late.png [string repeat "late " 40] image/png $tb image/png "" 0
        ::mxg::pump
        set before [llength [dict getdef [lindex [::mxg::rows e $::mxg::BOBJID] end] attachments {}]]
        ::mxg::peer::outbound BOBLAPTOPB $room
        ::mxg::pump
        set att [lindex [dict getdef [lindex [::mxg::rows e $::mxg::BOBJID] end] attachments {}] 0]
        list $before [dict getdef $att name ""] \
            [expr {[dict getdef $att thumb ""] eq "data:image/png;base64,[binary encode base64 $tb]"}] \
            [dict getdef $att thumb_width ""]
    } -result {0 late.png 1 96}

test matrix-a-plain-thumbnail-url-in-a-gateway-chat \
    {an m.image in the clear whose thumbnail is a plain thumbnail_url (an mxc, no key): fetched through the gateway's media path under the same rule (here attachment_autofetch anyone, carol being no contact), its bytes sniffed, the row's thumbnail its data: URI; under the default (contacts) carol's is not fetched} \
    {*}$::mxg::common -body {
        ::mxg::up
        set plain carol%matrix.org@mx.example
        set proom [::mxg::newRoom $plain 1 0 [dict create $::mxg::ME join @carol:matrix.org join]]
        set tb [::mxg::png 60]
        set out {}
        foreach {n policy} {1 anyone 2 ""} {
            set ::mxg::Blobs(https://upload.capulet.lit/get/ct$n/thumb) $tb
            dict set ::mxg::MxcUrl mxc://matrix.org/clearthumb$n https://upload.capulet.lit/get/ct$n/thumb
            set ::mxg::Blobs(https://upload.capulet.lit/get/cp$n/shot.png) "picture"
            dict set ::mxg::MxcUrl mxc://matrix.org/clearpic$n https://upload.capulet.lit/get/cp$n/shot.png
            set content [::mxg::M media_content image shot$n.png image/png 7 10 10 0 mxc://matrix.org/clearpic$n \
                [dict create src mxc://matrix.org/clearthumb$n mime image/png size [string length $tb] w 30 h 20]]
            [c cget -owner] setting set -key attachment_autofetch -value $policy
            e conn feed [j message -type chat -from $plain -to juliet@capulet.lit -id xct$n {
                j body -body "shot.png"
                j event -ns $::mxg::NS -type m.room.message -id "\$clearthumb$n" -room $proom -sender @carol:matrix.org \
                    -ts 1761390000000 -body [::mxg::M jtext $content]
                j x -ns p1:matrix -room_id $proom
            }]
            ::mxg::pump
            set att [lindex [dict getdef [lindex [::mxg::rows e $plain] end] attachments {}] 0]
            lappend out [dict getdef $att name ""] \
                [expr {[dict getdef $att thumb ""] eq "data:image/png;base64,[binary encode base64 $tb]"}] \
                [dict getdef $att thumb_width ""]
        }
        [c cget -owner] setting set -key attachment_autofetch -value ""
        set out
    } -result {shot1.png 1 30 shot2.png 0 0}

test matrix-an-mxc-from-outside-a-matrix-chat-is-not-fetched-by-itself \
    {an automatic download of an mxc:// url whose sender is no Matrix chat's (a plain XMPP contact's share) is held back without asking the gateway; the same url from the Matrix chat's sender is fetched (the review's B-L3)} \
    {*}$::mxg::common -body {
        ::mxg::up
        set room [::mxg::dm]
        ::mxg::peer::sendFile BOBPHONEAA $room held.png [string repeat "\x89PNG held " 20] image/png 1 64 64
        ::mxg::pump
        set url [dict get [lindex [dict get [lindex [::mxg::rows e $::mxg::BOBJID] end] attachments] 0] url]
        set before [llength [lsearch -all -inline -index 0 $::mxg::Events media-fetch]]
        set ::mxg::got NONE
        e file download -url $url -auto 1 -from romeo@montague.lit/phone \
            -command {set ::mxg::got} -onerror {set ::mxg::why}
        ::mxg::pump
        set held [list $::mxg::got [expr {[llength [lsearch -all -inline -index 0 $::mxg::Events media-fetch]] - $before}]]
        set bytes [::mxg::fetchBytes e $url 1]
        list $held [expr {$bytes eq [string repeat "\x89PNG held " 20]}] \
            [expr {[llength [lsearch -all -inline -index 0 $::mxg::Events media-fetch]] - $before}]
    } -result {{{} 0} 1 1}

test matrix-a-file-at-rest-follows-the-mode \
    {an encrypted Matrix file fetched is AES-256-GCM ciphertext at rest under a key row of its own by default, read opens it; with its key row gone it is not sealed a second time (the bytes do not encrypt to the url's hash) and opens again with its row; keep_attachments_decrypted 1 makes it plaintext, 0 seals it again; a plain mxc is kept as it came} \
    {*}$::mxg::common -body {
        ::mxg::up
        set room [::mxg::dm]
        set bytes [string repeat "matrix secret " 40]
        ::mxg::peer::sendFile BOBPHONEAA $room rest.bin $bytes application/octet-stream
        ::mxg::pump
        set url [dict get [lindex [dict get [lindex [::mxg::rows e $::mxg::BOBJID] end] attachments] 0] url]
        set out [list [expr {[::mxg::fetchBytes e $url] eq $bytes}]]
        set full [e file AttachPath $url]
        set disk [::mxg::readb $full]
        set hash [e file UrlHash $url]
        lappend out [string first "matrix secret" $disk] [llength [e file AttachKeyRow $hash]] \
            [mxc_plain $url $bytes] [mxc_plain $url $disk]
        set row [e file AttachKeyRow $hash]
        e file DropAttachKey $hash
        e file ReadCacheClear
        catch {e file read -url $url}
        lappend out [expr {[::mxg::readb $full] eq $disk}]
        e file StoreAttachKey $hash {*}$row
        lappend out [expr {[e file read -url $url] eq $bytes}]
        [c cget -owner] setting set -key keep_attachments_decrypted -value 1
        e file OnSetting keep_attachments_decrypted 1
        while {[e file Sweeping]} { update }
        lappend out [expr {[::mxg::readb $full] eq $bytes}] [llength [e file AttachKeyRow $hash]]
        [c cget -owner] setting set -key keep_attachments_decrypted -value 0
        e file OnSetting keep_attachments_decrypted 0
        while {[e file Sweeping]} { update }
        lappend out [string first "matrix secret" [::mxg::readb $full]] [expr {[e file read -url $url] eq $bytes}]
    } -cleanup [concat {catch {[c cget -owner] setting set -key keep_attachments_decrypted -value ""};} [dict get $::mxg::common -cleanup]] \
    -result {1 -1 2 1 0 1 1 1 0 -1 1}

test matrix-a-picture-goes-with-its-thumbnail-and-an-album-as-files \
    {a picture with a thumbnail: two ciphertexts up, two mxcs, info.thumbnail_file inside the event decrypting to the thumbnail; send_album: each file its own event, the caption the last one's body beside its filename (MSC2530, since 1.3.0)} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set thumb [string repeat "\xff\xd8 jpeg " 20]
        set path [::mxg::mkfile pic.png [string repeat "PNG" 200]]
        c message send_file -chat $::mxg::BOBJID -path $path -width 800 -height 600 \
            -thumb "data:image/jpeg;base64,[binary encode base64 $thumb]" -thumb-width 80 -thumb-height 60
        ::mxg::pump
        set got [lindex [::mxg::peer::read BOBPHONEAA] end]
        set c [lindex $got 1]
        set tObj [::mxg::M jget $c info thumbnail_file]
        set tUrl [dict get $::mxg::MxcUrl [::mxg::M jval $tObj url]]
        set out [list [llength [lsearch -all -index 0 $::mxg::Events media-id]] [::mxg::M jval $c msgtype] \
            [::mxg::M jval $c info w] [::mxg::M jval $c info thumbnail_info w] \
            [expr {[::mxg::M decrypt_file $tObj $::mxg::Blobs($tUrl)] eq $thumb}]]
        set n [llength [::mxg::peer::read BOBPHONEAA]]
        c message send_album -chat $::mxg::BOBJID -caption "two files" -files [list \
            [dict create path [::mxg::mkfile a.txt aaaa]] [dict create path [::mxg::mkfile b.txt bbbb]]]
        ::mxg::pump
        set reads [lrange [::mxg::peer::read BOBPHONEAA] $n end]
        lappend out [lmap r $reads { ::mxg::M jval [lindex $r 1] msgtype }] \
            [lmap r $reads { ::mxg::M jval [lindex $r 1] body }] \
            [lmap r $reads { ::mxg::M jval [lindex $r 1] filename }] \
            [lmap r [lrange [::mxg::rows c $::mxg::BOBJID] end-1 end] { dict get $r body }]
    } -result {2 m.image 800 80 1 {m.file m.file} {a.txt {two files}} {a.txt b.txt} {{} {two files}}}

test matrix-an-animation-goes-as-the-video-it-is \
    {send_file -animation 1 of a WebM into the encrypted DM (since 1.3.0): the hint is XMPP's, so an m.video of video/webm as before and our row a plain video file} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set n [llength [::mxg::peer::read BOBPHONEAA]]
        c message send_file -chat $::mxg::BOBJID -path [::mxg::mkfile cat.webm [string repeat W 300]] \
            -animation 1
        ::mxg::pump
        set c [lindex [lindex [::mxg::peer::read BOBPHONEAA] end] 1]
        set att [lindex [dict get [lindex [::mxg::rows c $::mxg::BOBJID] end] attachments] 0]
        list [expr {[llength [::mxg::peer::read BOBPHONEAA]] - $n}] [::mxg::M jval $c msgtype] \
            [::mxg::M jval $c info mimetype] [dict get $att kind] [dict get $att mime]
    } -result {1 m.video video/webm {} video/webm}

test matrix-a-caption-is-the-file-events-body \
    {send_file -caption in the encrypted DM (MSC2530, since 1.3.0): one m.file whose body is the caption and filename the name, the reply on it as m.in_reply_to, no text after it; the row's body is the caption, and our other device's carbon row too} \
    {*}$::mxg::common -body {
        ::mxg::up
        set room [::mxg::dm]
        set evid [::mxg::peer::say BOBPHONEAA $room "send me the letter"]
        ::mxg::pump
        set target [dict get [lindex [::mxg::rows c $::mxg::BOBJID] end] timestamp]
        set n [llength [::mxg::peer::read BOBPHONEAA]]
        set ts [c message send_file -chat $::mxg::BOBJID -path [::mxg::mkfile letter.txt "dear bob"] \
            -caption "  here it is " -reply_ts $target]
        ::mxg::pump
        set reads [lrange [::mxg::peer::read BOBPHONEAA] $n end]
        set ct [lindex $reads 0 1]
        set row [lindex [lmap r [::mxg::rows c $::mxg::BOBJID] { if {[dict get $r timestamp] != $ts} continue; set r }] 0]
        set erow [lindex [::mxg::rows e $::mxg::BOBJID] end]
        list [llength $reads] [::mxg::M jval $ct msgtype] [::mxg::M jval $ct body] [::mxg::M jval $ct filename] \
            [expr {[::mxg::M jval $ct m.relates_to m.in_reply_to event_id] eq $evid}] \
            [dict get $row body] [dict get [lindex [dict get $row attachments] 0] name] [dict get $row server_status] \
            [dict get $erow body] [dict get [lindex [dict get $erow attachments] 0] name]
    } -result {1 m.file {here it is} letter.txt 1 {here it is} letter.txt {} {here it is} letter.txt}

test matrix-a-peers-caption-is-the-rows-body \
    {bob's m.image whose body (the caption) differs from its filename: the row's body is the caption, its attachment named by the filename; one whose body is its name has the url as any share} \
    {*}$::mxg::common -body {
        ::mxg::up e
        set room [::mxg::dm]
        ::mxg::peer::sendFile BOBPHONEAA $room cat.png [string repeat "\x89PNG cat " 20] image/png 1 64 64 "my cat"
        ::mxg::peer::sendFile BOBPHONEAA $room dog.png [string repeat "\x89PNG dog " 20] image/png 1 64 64
        ::mxg::pump
        lassign [lrange [::mxg::rows e $::mxg::BOBJID] end-1 end] r1 r2
        set a1 [lindex [dict get $r1 attachments] 0]
        set a2 [lindex [dict get $r2 attachments] 0]
        list [dict get $r1 body] [dict get $a1 name] [dict get $a2 name] [expr {[dict get $r2 body] in [list "" [dict get $a2 url]]}]
    } -result {{my cat} cat.png dog.png 1}

test matrix-a-location-goes-as-m-location-and-comes-back-as-geoloc \
    {send_location in the encrypted DM (since 1.3.0): an m.location in Megolm with the place's geo: URI as geo_uri, MSC3488's location with its name and our body; the row a location on both devices; bob's m.location (Element's shape, its uri in MSC3488's) is a location row with its name; one with no valid point is named as a msgtype} \
    {*}$::mxg::common -body {
        ::mxg::up
        set room [::mxg::dm]
        set n [llength [::mxg::peer::read BOBPHONEAA]]
        c message send_location -acc [c account_id] -jid $::mxg::BOBJID -lat 52.52 -lon 13.405 -accuracy 20 -name "Brandenburg Gate"
        ::mxg::pump
        set reads [lrange [::mxg::peer::read BOBPHONEAA] $n end]
        set ct [lindex $reads 0 1]
        set latest {apply {{cl chat} { lindex [dict get [$cl message messagestore get latest $chat] messages] end }}}
        set own [dict get [{*}$latest c $::mxg::BOBJID] content]
        set carb [dict get [{*}$latest e $::mxg::BOBJID] content]
        set out [list [llength $reads] [::mxg::M jval $ct msgtype] [::mxg::M jval $ct geo_uri] \
            [::mxg::M jval $ct org.matrix.msc3488.location uri] [::mxg::M jval $ct org.matrix.msc3488.location description] \
            [::mxg::M jval $ct body] [dict get $own type] [dict get $own lat] [dict get $own lon] \
            [dict get $carb type] [dict get $carb lat] [dict get $carb name]]
        ::mxg::peer::sayContent BOBPHONEAA $room m.room.message [::mxg::M jparse {{"msgtype":"m.location","body":"Location geo:48.85,2.35;u=10 at 2026-11-17","geo_uri":"geo:48.85,2.35;u=10","org.matrix.msc3488.location":{"uri":"geo:48.85,2.35;u=10","description":"Louvre"},"org.matrix.msc3488.asset":{"type":"m.pin"}}}] \
            [::mxg::peer::outbound BOBPHONEAA $room]
        ::mxg::pump
        set got [dict get [{*}$latest e $::mxg::BOBJID] content]
        lappend out [dict get $got type] [dict get $got lat] [dict get $got lon] [dict get $got accuracy] [dict get $got name]
        ::mxg::peer::sayContent BOBPHONEAA $room m.room.message [::mxg::M jparse {{"msgtype":"m.location","body":"somewhere","geo_uri":"geo:99,2"}}] \
            [::mxg::peer::outbound BOBPHONEAA $room]
        ::mxg::pump
        set bad [{*}$latest e $::mxg::BOBJID]
        lappend out [dict get $bad content type] [dict get $bad content body]
    } -result {1 m.location {geo:52.52,13.405;u=20.0} {geo:52.52,13.405;u=20.0} {Brandenburg Gate} {Brandenburg Gate
geo:52.52,13.405;u=20.0} location 52.52 13.405 location 52.52 {Brandenburg Gate} location 48.85 2.35 10.0 Louvre text {[m.location] somewhere}}

test matrix-a-sticker-goes-as-m-sticker-and-comes-back-as-a-sticker \
    {a sticker into the encrypted DM (since 1.3.0), from the device with a data directory: its picture fetched from its url once, encrypted and up as any file, an m.sticker in Megolm (body its name, info its type and size, file the EncryptedFile bob decrypts to the picture); a sticker row of ours with its pack, the mxc its url; our other device's carbon is a sticker row; bob's m.sticker is a sticker row with no pack, its picture the share} \
    {*}$::mxg::common -body {
        ::mxg::up
        set room [::mxg::dm]
        set png [string repeat "\x89PNG wave " 30]
        set url https://upload.capulet.lit/get/pack/wave.png
        set ::mxg::Blobs($url) $png
        set n [llength [::mxg::peer::read BOBPHONEAA]]
        set ts [e message send -chat $::mxg::BOBJID -body Waving -sticker [dict create pack p1 \
            attachment [dict create url $url mime image/png desc Waving width 128 height 96 size [string length $png]]]]
        ::mxg::pump
        set reads [lrange [::mxg::peer::read BOBPHONEAA] $n end]
        lassign [lindex $reads 0] type ct
        set fileObj [::mxg::M jget $ct file]
        set putUrl [dict get $::mxg::MxcUrl [::mxg::M jval $fileObj url]]
        set row [lindex [::mxg::rows e $::mxg::BOBJID] end]
        set erow [lindex [::mxg::rows c $::mxg::BOBJID] end]
        set out [list [llength $reads] $type [::mxg::M jval $ct body] [::mxg::M jval $ct info mimetype] [::mxg::M jval $ct info w] \
            [::mxg::M jhas $ct msgtype] [expr {[::mxg::M decrypt_file $fileObj $::mxg::Blobs($putUrl)] eq $png}] \
            [dict get $row sticker] [dict get $row sticker_pack] [dict get $row body] \
            [regexp {^mxc://capulet.lit/m[0-9]+#[0-9a-f]{160}$} [dict get [lindex [dict get $row attachments] 0] url]] \
            [dict get $erow sticker] [dict get $erow body]]
        set pic [string repeat "\x89PNG cat " 30]
        set enc [::mxg::M encrypt_file $pic]
        set nb [incr ::mxg::NextBlob]
        set burl https://upload.capulet.lit/get/$nb/cat.png
        set ::mxg::Blobs($burl) [dict get $enc ciphertext]
        dict set ::mxg::MxcUrl mxc://matrix.org/st$nb $burl
        set fo [::mxg::M jput [dict get $enc file] url [::mxg::M jstr mxc://matrix.org/st$nb]]
        ::mxg::peer::sayContent BOBPHONEAA $room m.sticker [::mxg::M sticker_content "Cat" image/png [string length $pic] 64 64 $fo] \
            [::mxg::peer::outbound BOBPHONEAA $room]
        ::mxg::pump
        set brow [lindex [::mxg::rows e $::mxg::BOBJID] end]
        set batt [lindex [dict get $brow attachments] 0]
        lappend out [dict get $brow sticker] [dict get $brow sticker_pack] [dict get $brow body] [dict get $batt mime] \
            [expr {[::mxg::fetchBytes e [dict get $batt url]] eq $pic}]
    } -result {1 m.sticker Waving image/png 128 0 1 1 p1 Waving 1 1 Waving 1 {} Cat image/png 1}

test matrix-a-forward-goes-as-what-was-said \
    {message forward into the encrypted DM (since 1.3.0): a contact's text as an m.text of its words alone (no quote header, no m.relates_to), the forward header on our row only, a plain text on our other device; a Matrix message forwarded within Matrix likewise; out of the Matrix chat into another chat it stays refused} \
    {*}$::mxg::common -body {
        ::mxg::up
        set room [::mxg::dm]
        [c store] commit [list [::tacky::core::storage::op_roster_put [c account_id] romeo@montague.lit -subscription both -name Romeo]]
        c conn feed [j message -type chat -from romeo@montague.lit/phone -to juliet@capulet.lit/balcony -id m1 {
            j body -body "a rose by any other name"
        }]
        ::mxg::pump
        set src [dict get [lindex [::mxg::rows c romeo@montague.lit] end] timestamp]
        set n [llength [::mxg::peer::read BOBPHONEAA]]
        set ts [c message forward -chat romeo@montague.lit -id [row_id_of c romeo@montague.lit $src] -to $::mxg::BOBJID]
        ::mxg::pump
        set reads [lrange [::mxg::peer::read BOBPHONEAA] $n end]
        set ct [lindex $reads 0 1]
        set row [lindex [::mxg::rows c $::mxg::BOBJID] end]
        set erow [lindex [::mxg::rows e $::mxg::BOBJID] end]
        set out [list [llength $reads] [lindex $reads 0 0] [::mxg::M jval $ct msgtype] [::mxg::M jval $ct body] \
            [::mxg::M jhas $ct m.relates_to] [expr {[dict get $row timestamp] == $ts}] [dict get $row body] \
            [dict get [dict get $row forward] from] [dict get $erow body] [dict get $erow forward]]
        ::mxg::peer::say BOBPHONEAA $room "wherefore art thou"
        ::mxg::pump
        set bts [dict get [lindex [::mxg::rows c $::mxg::BOBJID] end] timestamp]
        set n [llength [::mxg::peer::read BOBPHONEAA]]
        c message forward -chat $::mxg::BOBJID -id [row_id_of c $::mxg::BOBJID $bts] -to $::mxg::BOBJID
        ::mxg::pump
        lappend out [::mxg::M jval [lindex [::mxg::peer::read BOBPHONEAA] end 1] body] \
            [llength [lrange [::mxg::peer::read BOBPHONEAA] $n end]] \
            [::mxg::code {c message forward -chat $::mxg::BOBJID -id [row_id_of c $::mxg::BOBJID $bts] -to romeo@montague.lit}]
    } -result {1 m.room.message m.text {a rose by any other name} 0 1 {a rose by any other name} romeo@montague.lit {a rose by any other name} {} {wherefore art thou} 1 {MATRIX REFUSED forward}}

test matrix-a-forwarded-file-is-sent-again-as-its-own-media-event \
    {bob's file forwarded into the encrypted DM (since 1.3.0): its bytes fetched and decrypted here, encrypted under a new key, uploaded anew and sent as an m.file of its own that bob decrypts to the same bytes, its own mxc; the row an attachment row with the forward header} \
    {*}$::mxg::common -body {
        ::mxg::up
        set room [::mxg::dm]
        set bytes [string repeat "a pound of flesh " 30]
        ::mxg::peer::sendFile BOBPHONEAA $room bond.txt $bytes text/plain
        ::mxg::pump
        set src [lindex [::mxg::rows e $::mxg::BOBJID] end]
        set srcUrl [dict get [lindex [dict get $src attachments] 0] url]
        set n [llength [::mxg::peer::read BOBPHONEAA]]
        set ts [e message forward -chat $::mxg::BOBJID -id [row_id_of e $::mxg::BOBJID [dict get $src timestamp]] -to $::mxg::BOBJID]
        ::mxg::pump
        set reads [lrange [::mxg::peer::read BOBPHONEAA] $n end]
        set ct [lindex $reads 0 1]
        set fo [::mxg::M jget $ct file]
        set got [::mxg::M decrypt_file $fo $::mxg::Blobs([dict get $::mxg::MxcUrl [::mxg::M jval $fo url]])]
        set row [lindex [lmap r [::mxg::rows e $::mxg::BOBJID] { if {[dict get $r timestamp] != $ts} continue; set r }] 0]
        set att [lindex [dict get $row attachments] 0]
        list [llength $reads] [::mxg::M jval $ct msgtype] [::mxg::M jval $ct body] [expr {$got eq $bytes}] \
            [expr {[dict get [::mxg::M media_parse [dict get $att url]] mxc] ne [dict get [::mxg::M media_parse $srcUrl] mxc]}] \
            [dict get $att name] [expr {[dict get $row forward] ne ""}] [dict get $row server_status]
    } -result {1 m.file bond.txt 1 1 bond.txt 1 {}}

# Every file of device $cl under its cache and data directories, but the client's
# own scratch copies (gone with it) and the kept download of the picture $but,
# which is no secret, that holds $bytes in the clear.
proc ::mxg::clearCopies {cl bytes but} {
    set out {}
    set dirs [list [$cl cget -cache-dir] [$cl cget -data-dir]]
    while {[llength $dirs]} {
        set dirs [lassign $dirs d]
        if {$d eq "" || $d eq [$cl file ScratchRoot]} continue
        lappend dirs {*}[glob -nocomplain -types d -directory $d *]
        foreach f [glob -nocomplain -types f -directory $d *] {
            if {$f eq [$cl file AttachPath $but]} continue
            if {[string first $bytes [::mxg::readb $f]] >= 0} { lappend out $f }
        }
    }
    return $out
}

test matrix-a-forwarded-file-and-a-sticker-leave-no-copy-in-the-clear \
    {bob's file, kept sealed here, forwarded into the encrypted DM, and a sticker: neither sent nor failed (the PUT refused) is there a file of their bytes in the clear under the cache or the data directory, nor in the row a path; the failed one goes at retry_upload, to the same bytes} \
    {*}$::mxg::common -body {
        ::mxg::up
        set room [::mxg::dm]
        set bytes [string repeat "a pound of flesh " 30]
        ::mxg::peer::sendFile BOBPHONEAA $room bond.txt $bytes text/plain
        ::mxg::pump
        set src [lindex [::mxg::rows e $::mxg::BOBJID] end]
        set png [string repeat "\x89PNG wave " 30]
        set url https://upload.capulet.lit/get/pack/wave.png
        set ::mxg::Blobs($url) $png
        set out {}
        foreach {what fail} {file 0 file 1 sticker 0 sticker 1} {
            set ::mxg::FailPut $fail
            if {$what eq "file"} {
                set ts [e message forward -chat $::mxg::BOBJID -id [row_id_of e $::mxg::BOBJID [dict get $src timestamp]] -to $::mxg::BOBJID]
                set want $bytes
            } else {
                set ts [e message send -chat $::mxg::BOBJID -body Waving -sticker [dict create pack p1 \
                    attachment [dict create url $url mime image/png desc Waving width 128 height 96 size [string length $png]]]]
                set want $png
            }
            ::mxg::pump
            set row [e message messagestore rowAt $::mxg::BOBJID $ts]
            lappend out [dict get $row server_status] [llength [::mxg::clearCopies e $want $url]]
            if {$fail} {
                e message retry_upload -chat $::mxg::BOBJID -id [row_id_of e $::mxg::BOBJID $ts]
                ::mxg::pump
                set row [e message messagestore rowAt $::mxg::BOBJID $ts]
                lappend out [dict get $row server_status] [llength [::mxg::clearCopies e $want $url]]
            }
            set att [lindex [dict get $row attachments] 0]
            set fo [::mxg::M jget [lindex [::mxg::peer::read BOBPHONEAA] end 1] file]
            lappend out [dict getdef $att path ""] [string match mxc://* [dict get $att url]] \
                [expr {[::mxg::M decrypt_file $fo $::mxg::Blobs([dict get $::mxg::MxcUrl [::mxg::M jval $fo url]])] eq $want}]
        }
        set out
    } -result {{} 0 {} 1 1 failed 0 {} 0 {} 1 1 {} 0 {} 1 1 failed 0 {} 0 {} 1 1}

test matrix-a-failed-upload-is-retried-and-a-plain-room-refuses-a-file \
    {a PUT that fails leaves the row failed (upload) with its words; retry_upload sends it; a file into a DM whose room turns out unencrypted is failed, never sent in clear} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set ::mxg::FailPut 1
        set ts [c message send_file -chat $::mxg::BOBJID -path [::mxg::mkfile r.txt retry]]
        ::mxg::pump
        set row [lindex [::mxg::rows c $::mxg::BOBJID] 0]
        set out [list [dict get $row server_status] [dict get $row fail_reason]]
        c message retry_upload -chat $::mxg::BOBJID -id [row_id_of c $::mxg::BOBJID $ts]
        ::mxg::pump
        set row [lindex [::mxg::rows c $::mxg::BOBJID] 0]
        lappend out [dict get $row server_status] [::mxg::M jval [lindex [lindex [::mxg::peer::read BOBPHONEAA] end] 1] body]
        # A plain DM the device has not heard of yet.
        set plain carol%matrix.org@mx.example
        ::mxg::newRoom $plain 1 0 [dict create $::mxg::ME join @carol:matrix.org join]
        set n [llength [lsearch -all -index 0 $::mxg::Events message]]
        set ts2 [c message send_file -chat $plain -path [::mxg::mkfile p.txt plain]]
        ::mxg::pump
        set row [lindex [::mxg::rows c $plain] 0]
        lappend out [dict get $row server_status] [expr {[llength [lsearch -all -index 0 $::mxg::Events message]] == $n}]
    } -result {failed upload {} r.txt failed 1}

test matrix-a-media-event-in-the-clear-and-a-late-key-make-shares \
    {an m.image with an EncryptedFile forwarded as JSON in a plain DM is an attachment row; bob's file sent before its key is a placeholder that gets its attachment when the key comes} \
    {*}$::mxg::common -body {
        ::mxg::up
        set plain carol%matrix.org@mx.example
        set proom [::mxg::newRoom $plain 1 0 [dict create $::mxg::ME join @carol:matrix.org join]]
        set enc [::mxg::M encrypt_file "clear room bytes"]
        set fileObj [::mxg::M jput [dict get $enc file] url [::mxg::M jstr mxc://matrix.org/clear1]]
        set content [::mxg::M media_content image shot.png image/png 16 10 10 0 $fileObj]
        c conn feed [j message -type chat -from $plain -to juliet@capulet.lit -id xclear {
            j body -body "shot.png"
            j event -ns $::mxg::NS -type m.room.message -id {$clear1} -room $proom -sender @carol:matrix.org \
                -ts 1761390000000 -body [::mxg::M jtext $content]
            j x -ns p1:matrix -room_id $proom
        }]
        ::mxg::pump
        set att [lindex [dict getdef [lindex [::mxg::rows c $plain] end] attachments {}] 0]
        set out [list [dict getdef $att name ""] [dict getdef $att type ""] \
            [regexp {^mxc://matrix.org/clear1#[0-9a-f]{160}$} [dict getdef $att url ""]]]
        # The late key.
        set room [::mxg::dm]
        ::mxg::peer::sendFile BOBLAPTOPB $room late.txt "late bytes" text/plain 0
        ::mxg::pump
        set row [lindex [::mxg::rows e $::mxg::BOBJID] end]
        lappend out [dict get $row unreadable] [llength [dict getdef $row attachments {}]]
        ::mxg::peer::outbound BOBLAPTOPB $room
        ::mxg::pump
        set row [lindex [::mxg::rows e $::mxg::BOBJID] end]
        set att [lindex [dict getdef $row attachments {}] 0]
        lappend out [dict get $row unreadable] [dict getdef $att name ""] \
            [expr {[::mxg::fetchBytes e [dict get $att url]] eq "late bytes"}]
    } -result {shot.png image 1 matrix_key 0 {} late.txt 1}


# ---- the encryption review of 2026-11-02 (F2-W2) ----------------------------------

# An attacker's cross-signing keys for MXID, served by the gateway in place
# of the real ones, and a device of theirs signed by its self-signing key.
proc ::mxg::forgeXsign {mxid dev} {
    set xs [::mxg::M xsign_new]
    set pub [::mxg::M xsign_public $xs $mxid]
    dict set ::mxg::Xsign $mxid [dict create master [dict get $pub master] self [dict get $pub self]]
    set acc [::tacky::olm account new]
    set dk [::mxg::M sign_device_keys $xs $mxid [::mxg::M device_keys $acc $mxid $dev]]
    dict set ::mxg::Devices $mxid $dev $dk
    return $acc
}
proc ::mxg::trustOf {cl mxid dev} {
    foreach d [$cl matrix devices -mxid $mxid] {
        if {[dict get $d device_id] eq $dev} { return [dict get $d trust] }
    }
    return none
}

test matrix-a-master-key-left-out-does-not-carry-the-verification-to-another \
    {W2-1: our own user is verified under our master key; the gateway answers once without a master key, then with its own master and a device of ours it signed: the user is not verified and the forged device is no verified device of ours (which would be given every room key it asks for)} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set ours [dict get $::mxg::Xsign $::mxg::ME]
        set out [list [dict get [c matrix MemberView $::mxg::ME] verified]]
        dict unset ::mxg::Xsign $::mxg::ME
        c matrix Query [list $::mxg::ME] {apply {ok {}}}
        ::mxg::pump
        set acc [::mxg::forgeXsign $::mxg::ME EVILDEVICEAAAAAA]
        c matrix Query [list $::mxg::ME] {apply {ok {}}}
        ::mxg::pump
        lappend out [dict get [c matrix MemberView $::mxg::ME] verified] [::mxg::trustOf c $::mxg::ME EVILDEVICEAAAAAA]
        # Our own key back: verified again.
        dict set ::mxg::Xsign $::mxg::ME $ours
        c matrix Query [list $::mxg::ME] {apply {ok {}}}
        ::mxg::pump
        ::tacky::olm account free $acc
        lappend out [dict get [c matrix MemberView $::mxg::ME] verified]
    } -result {1 0 unverified 1}

test matrix-a-known-encrypted-chat-never-goes-in-the-clear \
    {W2-2: bob's DM is known encrypted; the gateway then answers its room-info item-not-found (matrix_encrypt_dms 0), or with another room id of no encryption: the message fails and nothing goes in the clear} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set room [::mxg::dm]
        ::mxg::peer::say BOBPHONEAA $room "hi juliet"
        ::mxg::pump
        [c cget -owner] setting set -key matrix_encrypt_dms -value 0
        dict unset ::mxg::Rooms $room
        set ts [c message send -chat $::mxg::BOBJID -body "secret one"]
        ::mxg::pump
        set clear [lmap x $::mxg::Events {
            if {[lindex $x 0] ne "message" || [lindex $x 3] ne ""} continue
            lindex $x 5
        }]
        set out [list $clear [dict get [c message messagestore rowAt $::mxg::BOBJID $ts] server_status]]
        [c cget -owner] setting set -key matrix_encrypt_dms -value ""
        ::mxg::newRoom $::mxg::BOBJID 1 0 [dict create $::mxg::ME join $::mxg::BOB join]
        # The room's facts five minutes old: asked again at the send.
        set [lsearch -inline [c.matrix.chatrooms info vars] *Fresh] {}
        set ts [c message send -chat $::mxg::BOBJID -body "secret two"]
        ::mxg::pump
        set clear [lmap x $::mxg::Events {
            if {[lindex $x 0] ne "message" || [lindex $x 3] ne ""} continue
            lindex $x 5
        }]
        lappend out $clear [dict get [c message messagestore rowAt $::mxg::BOBJID $ts] server_status]
    } -result {{} failed {} failed}

# @mallory:evil.org, a Matrix user of the gateway's making with one device:
# an Olm session to c's device and a Megolm session of ROOM shared with it
# (legitimately: the key is hers); answers {account group}.
proc ::mxg::mallory {room} {
    set m @mallory:evil.org
    set acc [::tacky::olm account new]
    dict set ::mxg::Devices $m MALLORYDEV [::mxg::M device_keys $acc $m MALLORYDEV]
    set odev [::mxg::devOf c]
    lassign [dict get [::mxg::peer::ours] $odev] curve ed
    lassign [::mxg::claimOne $::mxg::ME $odev] kid ko
    set h [::tacky::olm session outbound $acc $curve [::mxg::M jval $ko key]]
    set g [::tacky::olm group new]
    set me [::tacky::olm account identity $acc]
    set plain [::mxg::M olm_wrap $m [dict get $me ed25519] $::mxg::ME $ed m.room_key \
        [::mxg::M room_key $room [::tacky::olm group id $g] [::tacky::olm group session_key $g]]]
    set enc [::tacky::olm session encrypt $h [encoding convertto utf-8 $plain]]
    ::tacky::olm session free $h
    ::mxg::toDevice $odev m.room.encrypted $m \
        [::mxg::M olm_event [dict get $me curve25519] $curve [dict get $enc type] [dict get $enc body]]
    ::mxg::pump
    list $acc $g
}
# A Megolm event of session G (device DEV, account ACC) in ROOM saying TEXT,
# on a stanza of TYPE from FROM, the gateway naming SENDER ("" for none) and
# event id EVID ("" for none).
proc ::mxg::forged {acc dev g room text type from sender evid} {
    set ct [::tacky::olm group encrypt $g [encoding convertto utf-8 [::mxg::M megolm_wrap $room m.room.message \
        [::mxg::M jobj msgtype [::mxg::M jstr m.text] body [::mxg::M jstr $text]]]]]
    set ev [::mxg::M megolm_event [dict get [::tacky::olm account identity $acc] curve25519] $dev \
        [::tacky::olm group id $g] $ct]
    set attrs [list -type m.room.encrypted -room $room -body [::mxg::M jtext $ev]]
    if {$sender ne ""} { lappend attrs -sender $sender }
    if {$evid ne ""} { lappend attrs -id $evid }
    j message -type $type -from $from -to [::mxg::full c] -id x$evid {
        j body -body "Encrypted message (Matrix)"
        j event -ns $::mxg::NS {*}$attrs
    }
}

test matrix-a-megolm-event-stands-only-under-its-keys-sender \
    {W2-3: mallory's own (legitimate) room key does not let the gateway show her Megolm events as bob's: in bob's DM with no sender named or with hers, in a room under bob's nick, or without an event id; bob's own events still read} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set room [::mxg::dm]
        ::mxg::peer::say BOBPHONEAA $room "real bob"
        ::mxg::pump
        lassign [::mxg::mallory $room] acc g
        foreach {sender evid} [list "" {$f1} @mallory:evil.org {$f2} @bob:matrix.org {$f3}] {
            c conn feed [::mxg::forged $acc MALLORYDEV $g $room "forged $evid" chat $::mxg::BOBJID $sender $evid]
            ::mxg::pump
        }
        set rjid !grp%matrix.org@mx.example
        set groom [::mxg::newRoom $rjid 0 1 [dict create $::mxg::ME join $::mxg::BOB join @mallory:evil.org join]]
        lassign [::mxg::mallory $groom] acc2 g2
        set n [c matrix decryptRoom $rjid [::mxg::forged $acc2 MALLORYDEV $g2 $groom "in the room" groupchat \
            $rjid/bob:matrix.org @mallory:evil.org {$f4}]]
        set n2 [c matrix decryptRoom $rjid [::mxg::forged $acc2 MALLORYDEV $g2 $groom "hers" groupchat \
            $rjid/mallory:evil.org @mallory:evil.org {$f5}]]
        # Bob's own event again with no event id (a replay the gateway strips).
        c conn feed [dict replace $::mxg::LastStanza children [lmap ch [dict get $::mxg::LastStanza children] {
            if {[dict get $ch tag] eq "event"} { dict set ch attrs [dict remove [dict get $ch attrs] id] }
            set ch
        }]]
        ::mxg::pump
        ::tacky::olm account free $acc
        ::tacky::olm account free $acc2
        list [::mxg::bodies c $::mxg::BOBJID] [expr {$n eq ""}] [xsearch $n2 body -get body]
    } -result {{{real bob}} 1 hers}

test matrix-a-late-key-does-not-bypass-the-checks-of-an-edit \
    {W2-4: bob's m.replace of OUR message, sent before its key, is decrypted in place when the key comes: its own row says what it said, and our message is not rewritten} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set room [::mxg::dm]
        ::mxg::peer::say BOBPHONEAA $room "hello"
        ::mxg::pump
        set ts [c message send -chat $::mxg::BOBJID -body "mine"]
        ::mxg::pump
        set ours [lindex [dict get $::mxg::Sent [dict get [c message messagestore rowAt $::mxg::BOBJID $ts] own_id]] 0]
        ::mxg::peer::rotate BOBPHONEAA $room
        ::mxg::peer::say BOBPHONEAA $room "* rewritten" [list {m.new_content} \
            [::mxg::M jobj msgtype [::mxg::M jstr m.text] body [::mxg::M jstr "rewritten"]] \
            {m.relates_to} [::mxg::M jobj rel_type [::mxg::M jstr m.replace] event_id [::mxg::M jstr $ours]]] 0
        ::mxg::pump
        ::mxg::peer::outbound BOBPHONEAA $room
        ::mxg::pump
        list [dict get [c message messagestore rowAt $::mxg::BOBJID $ts] body] \
            [dict get [c message messagestore rowAt $::mxg::BOBJID $ts] edited_ts]
    } -result {mine 0}

test matrix-sas-verifies-the-key-it-proved-not-the-one-there-by-done \
    {W2-6: between bob's MAC and his done the gateway replaces his device's key: the done does not mark the new key verified (it stays blocked as a changed key)} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set s [c matrix verify_user -mxid $::mxg::BOB -device BOBPHONEAA]
        set txn [dict get $s txn]
        ::mxg::sasBob
        c matrix sas_match -txn $txn
        set r [::mxg::M sas mac $::mxg::B [::mxg::bobKeys] [::mxg::cKeys]]
        set ::mxg::B [dict get $r state]
        set mac [lindex [dict get $r out] 0]
        # Bob's MAC first; his done comes when he has checked ours (sasBob).
        ::mxg::toDevice [::mxg::devOf c] [lindex $mac 0] $::mxg::BOB [lindex $mac 1]
        ::mxg::pump
        set acc [::tacky::olm account new]
        dict set ::mxg::Devices $::mxg::BOB BOBPHONEAA [::mxg::M device_keys $acc $::mxg::BOB BOBPHONEAA]
        ::mxg::devicesChanged
        ::mxg::pump
        ::mxg::sasBob
        ::tacky::olm account free $acc
        list [lindex $mac 0] [dict get $::mxg::B stage] [dict get [::mxg::last matrix <Sas>] -stage] \
            [::mxg::trustOf c $::mxg::BOB BOBPHONEAA]
    } -result {m.key.verification.mac done done blocked}

test matrix-an-olm-message-that-does-not-open-costs-no-session \
    {W2-7: a forged Olm message under bob's phone's key (anyone can write one) does not drop the sessions we hold with it: the room key bob sends next on his session opens, and his message reads; one m.dummy announces a new session} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set room [::mxg::dm]
        ::mxg::peer::say BOBPHONEAA $room "first"
        ::mxg::pump
        set odev [::mxg::devOf c]
        lassign [dict get [::mxg::peer::ours] $odev] curve ed
        set me [::mxg::peer::id BOBPHONEAA]
        ::mxg::toDevice $odev m.room.encrypted $::mxg::BOB [::mxg::M olm_event [dict get $me curve25519] $curve 1 \
            [binary encode base64 [::tacky::crypto::random 120]]]
        ::mxg::peer::rotate BOBPHONEAA $room
        ::mxg::peer::say BOBPHONEAA $room "second"
        ::mxg::pump
        set dummies [llength [lmap x $::mxg::Events {
            if {[lindex $x 0] ne "todevice" || [lindex $x 2] ne "BOBPHONEAA"} continue
            set x
        }]]
        list [::mxg::bodies c $::mxg::BOBJID] [expr {$dummies >= 1}]
    } -result {{first second} 1}

test matrix-a-replayed-pre-key-message-does-not-remake-its-session \
    {W2-12: bob's first pre-key message under our fallback key (no one-time key left), delivered again by the gateway after his second, is dropped: the session it made stays as the second left it} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set odev [::mxg::devOf c]
        dict set ::mxg::Otks "$::mxg::ME $odev" {}
        lassign [dict get [::mxg::peer::ours] $odev] curve ed
        lassign [::mxg::claimOne $::mxg::ME $odev] kid ko fb
        set h [::tacky::olm session outbound $::mxg::peer::Acc(BOBPHONEAA) $curve [::mxg::M jval $ko key]]
        set me [::mxg::peer::id BOBPHONEAA]
        set plain [::mxg::M olm_wrap $::mxg::BOB [dict get $me ed25519] $::mxg::ME $ed m.dummy [::mxg::M jobj]]
        set enc [::tacky::olm session encrypt $h [encoding convertto utf-8 $plain]]
        set enc2 [::tacky::olm session encrypt $h [encoding convertto utf-8 $plain]]
        ::tacky::olm session free $h
        set content [::mxg::M olm_event [dict get $me curve25519] $curve [dict get $enc type] [dict get $enc body]]
        ::mxg::toDevice $odev m.room.encrypted $::mxg::BOB $content
        ::mxg::toDevice $odev m.room.encrypted $::mxg::BOB \
            [::mxg::M olm_event [dict get $me curve25519] $curve [dict get $enc2 type] [dict get $enc2 body]]
        ::mxg::pump
        set k [lindex [c matrix Keys olm/[dict get $me curve25519]/*] 0]
        set before [dict get [c matrix Get $k] pickle]
        ::mxg::toDevice $odev m.room.encrypted $::mxg::BOB $content
        ::mxg::pump
        list $fb [dict get $enc type] [llength [c matrix Keys olm/[dict get $me curve25519]/*]] \
            [expr {[dict get [c matrix Get $k] pickle] eq $before}]
    } -result {1 0 1 1}

test matrix-a-device-left-out-and-listed-again-keeps-what-we-knew \
    {W2-8: bob's laptop blocked by the user, then left out of one keys answer and listed again, is still blocked; his phone, verified by hand, left out and listed again under another key is a changed key (blocked, <KeyChanged>), not a fresh unverified device} \
    {*}$::mxg::common -body {
        ::mxg::up c
        c matrix Query [list $::mxg::BOB] {apply {ok {}}}
        ::mxg::pump
        c matrix trust -mxid $::mxg::BOB -device BOBLAPTOPB -trust blocked
        c matrix trust -mxid $::mxg::BOB -device BOBPHONEAA -trust verified
        set saved [dict get $::mxg::Devices $::mxg::BOB]
        # Both left out of an answer that lists another device of his (an
        # answer naming no device at all is no answer: AUDIT-B B9).
        set tab [::tacky::olm account new]
        dict set ::mxg::Devices $::mxg::BOB [dict create BOBTABLETC [::mxg::M device_keys $tab $::mxg::BOB BOBTABLETC]]
        ::tacky::olm account free $tab
        c matrix Query [list $::mxg::BOB] {apply {ok {}}}
        ::mxg::pump
        set out [list [llength [lmap d [c matrix devices -mxid $::mxg::BOB] { if {[dict get $d gone]} continue; set d }]]]
        set acc [::tacky::olm account new]
        dict set ::mxg::Devices $::mxg::BOB [dict create BOBLAPTOPB [dict get $saved BOBLAPTOPB] \
            BOBPHONEAA [::mxg::M device_keys $acc $::mxg::BOB BOBPHONEAA]]
        set ::_emitted {}
        c matrix Query [list $::mxg::BOB] {apply {ok {}}}
        ::mxg::pump
        ::tacky::olm account free $acc
        lappend out [::mxg::trustOf c $::mxg::BOB BOBLAPTOPB] [::mxg::trustOf c $::mxg::BOB BOBPHONEAA] \
            [lmap e [::mxg::events matrix <KeyChanged>] { dict get $e -device }]
    } -result {1 blocked blocked BOBPHONEAA}

test matrix-a-room-key-sent-again-by-another-device-keeps-its-sender \
    {W2-9: mallory, who holds bob's room key as any member does, sends it to us again from her device: the session stays bob's, and his next message still reads as his} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set room [::mxg::dm]
        ::mxg::peer::say BOBPHONEAA $room "one"
        ::mxg::pump
        set o [dict get $::mxg::peer::Out "BOBPHONEAA $room"]
        set sid [::tacky::olm group id [dict get $o g]]
        lassign [::mxg::mallory $room] acc g
        # Bob's own session key, from mallory's device.
        set m @mallory:evil.org
        set odev [::mxg::devOf c]
        lassign [dict get [::mxg::peer::ours] $odev] curve ed
        lassign [::mxg::claimOne $::mxg::ME $odev] kid ko
        set h [::tacky::olm session outbound $acc $curve [::mxg::M jval $ko key]]
        set me [::tacky::olm account identity $acc]
        set plain [::mxg::M olm_wrap $m [dict get $me ed25519] $::mxg::ME $ed m.room_key \
            [::mxg::M room_key $room $sid [dict get $o key0]]]
        set enc [::tacky::olm session encrypt $h [encoding convertto utf-8 $plain]]
        ::tacky::olm session free $h
        ::mxg::toDevice $odev m.room.encrypted $m \
            [::mxg::M olm_event [dict get $me curve25519] $curve [dict get $enc type] [dict get $enc body]]
        ::mxg::pump
        ::mxg::peer::say BOBPHONEAA $room "two"
        ::mxg::pump
        ::tacky::olm account free $acc
        list [::mxg::bodies c $::mxg::BOBJID] [dict get [c matrix Get megolm_in/$room/$sid] mxid]
    } -result {{one two} @bob:matrix.org}

test matrix-a-failing-send-leaves-no-secret-in-its-trace \
    {W2-10: an error while the send is planned (in the keys-query answer's callback, our outbound session not made) gives a trace without the message's text: callbacks carry tokens, not the values} \
    {*}$::mxg::common -body {
        ::mxg::up c
        rename ::tacky::olm ::mxg::olmReal
        proc ::tacky::olm {args} {
            if {[lrange $args 0 1] eq {group new}} { error "forced for the test" }
            tailcall ::mxg::olmReal {*}$args
        }
        set ::mxg::traces {}
        set bg [interp bgerror {}]
        interp bgerror {} {apply {{m o} { lappend ::mxg::traces [dict get $o -errorinfo] }}}
        try {
            c message send -chat $::mxg::BOBJID -body "a secret text"
            if {[catch {::mxg::pump} e o]} { lappend ::mxg::traces [dict get $o -errorinfo] }
            update
        } finally {
            rename ::tacky::olm {}
            rename ::mxg::olmReal ::tacky::olm
            interp bgerror {} $bg
        }
        set out [list [expr {[llength $::mxg::traces] > 0}]]
        set all [join $::mxg::traces \n]
        lappend out [string match "*forced for the test*" $all] [string match "*secret text*" $all]
    } -result {1 1 0}

test matrix-a-reaction-whose-key-comes-late-lands-on-its-message \
    {W2-11: bob's m.reaction sent before its key is a placeholder; when the key comes the reaction is on his message, and the placeholder is put away instead of turning into an empty message} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set room [::mxg::dm]
        set ev [::mxg::peer::say BOBPHONEAA $room "hello"]
        ::mxg::pump
        set ts [dict get [lindex [::mxg::rows c $::mxg::BOBJID] end] timestamp]
        ::mxg::peer::rotate BOBPHONEAA $room
        set g [::mxg::peer::outbound BOBPHONEAA $room 0]
        ::mxg::peer::sayContent BOBPHONEAA $room m.reaction [::mxg::M jobj m.relates_to [::mxg::M jobj \
            rel_type [::mxg::M jstr m.annotation] event_id [::mxg::M jstr $ev] key [::mxg::M jstr 👍]]] $g
        ::mxg::pump
        ::mxg::peer::outbound BOBPHONEAA $room
        ::mxg::pump
        # The reaction's placeholder put away (AUDIT-B B13): only the message
        # shows.
        list [dict keys [c message messagestore reactionsForMessage $::mxg::BOBJID $ts]] \
            [lmap b [::mxg::shownBodies c $::mxg::BOBJID] { expr {$b eq "" ? "EMPTY" : $b} }]
    } -result {👍 hello}

test matrix-a-forwarded-key-names-a-sender-only-by-both-its-keys \
    {W2-13: a forwarded room key whose sender_key is bob's phone's but whose claimed Ed25519 key is another names no sender (it is not bob's); with both of his keys it is his} \
    {*}$::mxg::common -body {
        ::mxg::up c
        c matrix Query [list $::mxg::BOB] {apply {ok {}}}
        ::mxg::pump
        set bob [::mxg::peer::id BOBPHONEAA]
        set out {}
        foreach ed [list [dict get [::mxg::peer::id BOBLAPTOPB] ed25519] [dict get $bob ed25519]] {
            set g [::tacky::olm group new]
            set h [::tacky::olm inbound new [::tacky::olm group session_key $g]]
            set sid [::tacky::olm group id $g]
            set fwd [::mxg::M forwarded_room_key !fwd:matrix.org $sid [::tacky::olm inbound export $h 0] \
                [dict get $bob curve25519] $ed]
            c matrix OnRoomKey $::mxg::ME OWNDEVICE [dict create curve25519 X ed25519 Y trust verified] $fwd 1
            lappend out [dict get [c matrix Get megolm_in/!fwd:matrix.org/$sid] mxid]
            ::tacky::olm inbound free $h
            ::tacky::olm group free $g
        }
        set out
    } -result {{} @bob:matrix.org}

test matrix-ended-verifications-are-let-go \
    {W2-14: a verification over and past its time leaves the module's table} \
    {*}$::mxg::common -body {
        ::mxg::up c
        c matrix verify_user -mxid $::mxg::BOB -device BOBPHONEAA
        set sas [lsearch -inline [c.matrix.verification info vars] *::Sas]
        set out [list [dict size [set $sas]]]
        set now [expr {[clock milliseconds] + 700000}]
        c matrix Tick $now
        lappend out [dict size [set $sas]]
    } -result {1 0}

test matrix-a-megolm-index-let-go-by-the-replay-record-is-not-taken-again \
    {W2-17: with the replay record at three indexes, bob's first event (index 0, let go once a fourth came) delivered again under a new event id is refused, not shown a second time} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set room [::mxg::dm]
        set max $::tacky::xmpp::client::matrix::SEEN_MAX
        set ::tacky::xmpp::client::matrix::SEEN_MAX 3
        try {
            ::mxg::peer::say BOBPHONEAA $room "m0"
            ::mxg::pump
            set first $::mxg::LastStanza
            foreach t {m1 m2 m3 m4} { ::mxg::peer::say BOBPHONEAA $room $t; ::mxg::pump }
            c conn feed [dict replace $first children [lmap ch [dict get $first children] {
                if {[dict get $ch tag] eq "event"} { dict set ch attrs [dict replace [dict get $ch attrs] id {$again}] }
                set ch
            }]]
            ::mxg::pump
        } finally {
            set ::tacky::xmpp::client::matrix::SEEN_MAX $max
        }
        ::mxg::bodies c $::mxg::BOBJID
    } -result {m0 m1 m2 m3 m4}
test matrix-state-keys-by-pattern {the module's rows by a glob pattern come sorted, the pattern matched as string match does (Keys, filtered by dict keys since 1.2.0-beta1)} \
    {*}$::mxg::common -body {
        set ops {}
        foreach k {device/@b:m.org/D2 device/@b:m.org/D1 device/@bb:m.org/D3 room/!r:m.org olm/K\[1\]/s1 olm/K1/s2} {
            lappend ops [c matrix PutOp $k [dict create x 1]]
        }
        [c store] commit $ops
        list [c matrix Keys device/@b:m.org/*] [c matrix Keys room/!r:m.org] [c matrix Keys olm/K\\\[1\\\]/*] \
            [c matrix Keys olm/K?/*] [c matrix Keys nothing/*] [llength [c matrix Keys *]]
    } -result {{device/@b:m.org/D1 device/@b:m.org/D2} room/!r:m.org {{olm/K[1]/s1}} olm/K1/s2 {} 6}

# The rig's matrix-int-an-encrypted-dm-both-ways (2026-11-07, Prosody after
# a whole run): the catch-up's walk ended after the send was written and
# before the gateway's <sent/> (or SM's ack) confirmed it, and its
# RetryPending found the row still pending and not wired: the event went
# twice and bob answered twice.
test matrix-a-written-send-is-not-sent-again-by-the-catch-up \
    {a send written to the gateway and not yet confirmed is wired: a RetryPending before its <sent/> leaves it to the session, the event goes once and its row is confirmed once} \
    {*}$::mxg::common -body {
        ::mxg::up c
        c message send -chat $::mxg::BOBJID -body "first"
        ::mxg::pump
        set ts [c message send -chat $::mxg::BOBJID -body "wherefore art thou"]
        set written {}
        for {set i 0} {$i < 50 && ![llength $written]} {incr i} {
            update
            foreach s [c conn get_written] {
                if {[dict get $s tag] eq "message" && [xsearch $s event -ns $::mxg::NS -get node] ne ""
                        && [xsearch $s -get @id] eq $ts} { lappend written $s }
            }
        }
        c message RetryPending
        ::mxg::pump
        set sends [lmap e $::mxg::Events {
            if {[lindex $e 0] ne "message" || [lindex $e end] ne $ts} continue
            set e
        }]
        list [llength $written] [llength $sends] \
            [lmap g [::mxg::peer::read BOBPHONEAA] { ::mxg::M jval [lindex $g 1] body }] \
            [::mxg::bodies c $::mxg::BOBJID] [::mxg::field c $::mxg::BOBJID server_status]
    } -result {1 1 {first {wherefore art thou}} {first {wherefore art thou}} {{} {}}}

# A gateway that answers <encryption/> with an empty result (no
# <room-info/>; the Slint lane's stand-in gateway, 2026-11-28) says nothing
# of the room: as an answer with no room id. Until then TakeRoomInfo read
# the absent node and threw (`key "attrs" not known`).
proc ::mxg::emptyEncryption {script} {
    rename ::mxg::gw::encryption ::mxg::gw::encryption_real
    proc ::mxg::gw::encryption {cl s q to} { ::mxg::answer $cl $s result }
    try {
        uplevel 1 $script
    } finally {
        rename ::mxg::gw::encryption ""
        rename ::mxg::gw::encryption_real ::mxg::gw::encryption
    }
}

test matrix-an-empty-encryption-answer-is-no-room-info \
    {the gateway answers set_encrypted's <encryption/> with an empty result: no error, encryption is told as not turned on (<DecryptFailed> check), no room is known} \
    {*}$::mxg::common -body {
        ::mxg::up c
        ::mxg::emptyEncryption {
            set err [catch {
                c matrix set_encrypted -jid $::mxg::BOBJID
                ::mxg::pump
            } msg]
        }
        set st [c matrix state -jid $::mxg::BOBJID]
        list $err [dict get [::mxg::last matrix <DecryptFailed>] -reason] \
            [dict get [::mxg::last matrix <DecryptFailed>] -code] [dict get $st room_id] [dict get $st encrypted]
    } -result {0 check encryption_refused {} 0}

test matrix-an-empty-encryption-answer-fails-a-new-dms-message \
    {a first message to a new DM asks the gateway to create it encrypted; an empty answer fails the row, and nothing goes in the clear} \
    {*}$::mxg::common -body {
        ::mxg::up c
        ::mxg::emptyEncryption {
            set err [catch {
                set ts [c message send -chat $::mxg::BOBJID -body "first"]
                ::mxg::pump
            } msg]
        }
        set clear [lmap x $::mxg::Events {
            if {[lindex $x 0] ne "message" || [lindex $x 3] ne ""} continue
            lindex $x 5
        }]
        list $err $clear [dict get [c message messagestore rowAt $::mxg::BOBJID $ts] server_status]
    } -result {0 {} failed}

# The same for the registration: a <device/> set answered with an empty
# result names no user id, where
# the absent node threw.

# ---- the sync store (since 1.4.0: docs/protocol/sync-0.md 7.4, 7.5) -----------------------

test matrix-sync-local-changes-are-store-entries \
    {a reset of the cross-signing keys writes the seeds to the secret tier (matrix-secrets, {"master","self","user"} in that order, at the seeds' stamp) and each user verified here to the verified tier (matrix-verified/<mxid>, {"master"} with no signature to give, at the verification's stamp)} \
    {*}$::mxg::common -body {
        ::mxg::up c
        c matrix Put xsign_verified/$::mxg::BOB {master MB signed {} ts 5}
        c matrix reset_cross_signing
        ::mxg::pump
        set v [[c sync tier verified] own_get matrix-verified/$::mxg::BOB]
        set sx [[c sync tier secret] own_get matrix-secrets]
        set j [::mxg::M jparse [dict get $sx value]]
        set xs [c matrix Get xsign]
        list [dict get $v value] [expr {[dict get $v ts] == [dict get [c matrix Get xsign_verified/$::mxg::BOB] ts]}] \
            [::mxg::M jkeys $j] [expr {[::mxg::M jval $j master] eq [dict get $xs master]}] \
            [expr {[dict get $sx ts] == [dict get $xs ts]}] [[c sync tier open] own_list matrix-]
    } -result {{{"master":"MB"}} 1 {master self user} 1 1 {}}

test matrix-sync-a-tombstone-drops-a-verification-and-never-the-seeds \
    {a newer tombstone of matrix-verified/<mxid> from the store drops that verification here (an older one does not); a tombstone of the seeds is ignored: they are the account's Matrix identity and nothing of ours deletes them} \
    {*}$::mxg::common -body {
        ::mxg::up c
        c matrix Put xsign_verified/$::mxg::BOB {master MB signed {} ts 5}
        c matrix Put xsign_verified/@carol:matrix.org {master MC signed {} ts 50}
        c matrix VerifiedChanged $::mxg::BOB
        c matrix VerifiedChanged @carol:matrix.org
        set xs [c matrix Get xsign]
        ::mxg::remote c verified matrix-verified/$::mxg::BOB "" 10 4242 1
        ::mxg::remote c verified matrix-verified/@carol:matrix.org "" 20 4242 1
        ::mxg::remote c secret matrix-secrets "" [expr {[dict get $xs ts] + 10}] 4242 1
        set out [list [c matrix Get xsign_verified/$::mxg::BOB] [dict get [c matrix Get xsign_verified/@carol:matrix.org] master] \
            [expr {[c matrix Get xsign] eq $xs}]]
        # One that carries keys of its own is a tombstone as well.
        set k [binary encode base64 [string repeat k 32]]
        c.matrix.secrets TakeSecretsEntry [dict create del 1 ts [expr {[dict get $xs ts] + 20}] \
            value "{\"master\":\"$k\",\"self\":\"$k\",\"user\":\"$k\"}"]
        lappend out [expr {[c matrix Get xsign] eq $xs}]
    } -result {{} MC 1 1}

test matrix-sync-two-devices-verifying-different-users-at-once-both-keep-both \
    {c verifies carol while e verifies dave, each writing its own entry; once each reads the other's, both devices hold both verifications (per-key entries, no list replacing another)} \
    {*}$::mxg::common -body {
        ::mxg::up
        c matrix Put xsign_verified/@carol:matrix.org {master MC signed {} ts 100}
        c matrix VerifiedChanged @carol:matrix.org
        e matrix Put xsign_verified/@dave:matrix.org {master MD signed {} ts 101}
        e matrix VerifiedChanged @dave:matrix.org
        ::mxg::syncTo c e verified matrix-verified/
        ::mxg::syncTo e c verified matrix-verified/
        list [c matrix Keys xsign_verified/*] [e matrix Keys xsign_verified/*]
    } -result {{xsign_verified/@carol:matrix.org xsign_verified/@dave:matrix.org} {xsign_verified/@carol:matrix.org xsign_verified/@dave:matrix.org}}

test matrix-sync-a-failed-read-of-the-secret-tier-is-no-empty-tier \
    {FR13 C2 kept on the store: the second device's read of the secret tier times out; the seeds are not taken as read (SecretsSettled 0), so it makes none, uploads nothing and its wait never runs out into `unavailable`} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set was $::tacky::xmpp::client::matrix::XSIGN_WAIT_MS
        set ::tacky::xmpp::client::matrix::XSIGN_WAIT_MS 50
        set ::_emitted {}
        dict set ::mxg::FailRead e [list https://ns.another.im/sync/0#secret]
        set ::mxg::Deaf [lsearch -all -inline -not -exact $::mxg::Deaf e]
        e conn fire_ready 0
        ::mxg::pump
        after 200 {set ::mxg_waited 1}; vwait ::mxg_waited
        ::mxg::pump
        set ::tacky::xmpp::client::matrix::XSIGN_WAIT_MS $was
        dict unset ::mxg::FailRead e
        list [e sync moved matrix-secrets] [[e sync tier secret] failed] [e matrix SecretsSettled] \
            [dict get [e matrix own_keys] cross_signing] \
            [lmap ev [::mxg::events matrix <CrossSigning>] { dict get $ev -state }] [llength [::mxg::sent e signing-keys]]
    } -result {1 1 0 waiting {} 0}

test matrix-sync-no-seeds-are-made-over-an-entry-this-device-cannot-open \
    {the gateway knows no master key of ours, but the secret tier holds an entry this device cannot open (sealed by c before it trusted e): e makes no seeds of its own and uploads nothing; once c's entry reaches it, e takes c's seeds} \
    {*}$::mxg::common -body {
        set was $::tacky_sync::PUBLISH_MS
        set ::tacky_sync::PUBLISH_MS 0
        ::mxg::up c
        ::mxg::pump
        set ::tacky_sync::PUBLISH_MS $was
        set mpub [dict get [c matrix own_keys] master_key]
        dict unset ::mxg::Xsign $::mxg::ME
        set ::mxg::Deaf [lsearch -all -inline -not -exact $::mxg::Deaf e]
        e conn fire_ready 0
        ::mxg::pump
        set out [list [[e sync tier secret] blocked matrix-secrets] [e matrix SecretsWereRead] \
            [e matrix Get xsign] [llength [::mxg::sent e signing-keys]]]
        ::mxg::syncTo c e secret matrix-secrets
        ::mxg::pump
        lappend out [expr {[dict get [e matrix XsignPublic] master] eq $mpub}]
    } -result {1 0 {} 0 1}

# The move of the 1.3.10 lists, on a client with real seals and a PEP of
# its own (drafts_harness.tcl), another device of the account beside it.
namespace eval ::mxs {
    variable ACC juliet@capulet.lit
    variable NS_V https://ns.another.im/matrix-verified/0
    variable NS_S https://ns.another.im/matrix-secrets/0
    variable NODE_V https://ns.another.im/sync/0#verified
    variable NODE_S https://ns.another.im/sync/0#secret
}
set ::mxs::env [tacky_env -mock conn -own-pep 1 -account $::mxs::ACC -extra-setup {
    set ::mxs::saved [list $::tacky_sync::PUBLISH_MS $::tacky_sync::MERGE_JITTER_MS \
        $::xmpp::client::pte_seal::RESEAL_JITTER_MS $::tacky_sync::MAX_ENTRIES]
    set ::tacky_sync::PUBLISH_MS 0
    set ::tacky_sync::MERGE_JITTER_MS {0 0}
    set ::xmpp::client::pte_seal::RESEAL_JITTER_MS {0 0}
    [$::_client cget -owner] setting set -key olm_enabled -value 1
    $::_client matrix OnSetting olm_enabled 1
} -extra-cleanup {
    lassign $::mxs::saved ::tacky_sync::PUBLISH_MS ::tacky_sync::MERGE_JITTER_MS \
        ::xmpp::client::pte_seal::RESEAL_JITTER_MS ::tacky_sync::MAX_ENTRIES
    catch {[$::_client cget -owner] setting set -key olm_enabled -value ""}
    ::drafts_h::cleanup
}]
proc ::mxs::m {args} { $::_client matrix {*}$args }
proc ::mxs::T {tier} { $::_client sync tier $tier }
proc ::mxs::settle {} {
    for {set i 0} {$i < 6} {incr i} {
        after 5
        update
        ::drafts_h::settle $::mxs::ACC
    }
}
# Up with nothing of Matrix here: no list is moved yet (InUse 0).
proc ::mxs::up {} { ::drafts_h::up $::_client $::mxs::ACC laptop; settle }
proc ::mxs::again {} { $::_client conn fire_ready 0; settle }
proc ::mxs::other {{verified 1}} {
    set o [::drafts_h::other $::mxs::ACC 777]
    ::drafts_h::publishKey $::mxs::ACC $o
    return $o
}
# The 1.3.10 verified list on its node as device $o sealed it, users {mxid master ts ...}.
proc ::mxs::oldVerified {o users ts} {
    set xml [::tacky::core::xml::write [j verified -ns $::mxs::NS_V {
        foreach {mxid master uts} $users { j user -id $mxid -master $master -ts $uts -body "" }
    }]]
    ::drafts_srv put $::mxs::ACC $::mxs::NS_V current [::drafts_h::pteFromOther $::_client $o $::mxs::NS_V current $ts $xml]
}
proc ::mxs::seed {} { binary encode base64 [::tacky::crypto::random 32] }
# The 1.3.10 secrets list as device $o sealed it, the key backup turned off: its master seed.
proc ::mxs::oldSecrets {o ts} {
    set m [seed]
    set xml [::tacky::core::xml::write [j secrets -ns $::mxs::NS_S -master $m -self [seed] -user [seed] {
        j backup -ns $::mxs::NS_S -state off
    }]]
    ::drafts_srv put $::mxs::ACC $::mxs::NS_S current [::drafts_h::pteFromOther $::_client $o $::mxs::NS_S current $ts $xml]
    return $m
}
# How many reads of $node this client sent; how many publishes to it the server took.
proc ::mxs::reads {node} {
    set n 0
    foreach st [$::_client conn get_written] {
        if {[xsearch $st pubsub items -get @node] eq $node} { incr n }
    }
    return $n
}
proc ::mxs::publishes {node} { llength [lsearch -all -index 1 -exact [::drafts_srv publishes] $node] }
proc ::mxs::notify {node} { expr {"$node+notify" in [dict get [$::_client caps own] features]} }
# Device $o's bucket of the store on $node holding KEY = VALUE at TS, as an
# event, and its head naming it on the node.
proc ::mxs::bucketFrom {o node key value ts} {
    set bid [::tacky_sync::BidOf tacky $key]
    set xml [::tacky::core::xml::write [j bucket -ns https://ns.another.im/sync/0 -id $bid {
        j e -space tacky -k $key -ts $ts -dev [dict get $o dev] -body $value
    }]]
    set item [::drafts_h::pteFromOther $::_client $o $node $bid [expr {$ts + 1}] $xml]
    ::drafts_srv put $::mxs::ACC $node $bid $item
    set head [::tacky::core::xml::write [j head -ns https://ns.another.im/sync/0 -buckets 64 {
        j b -id $bid -ts [expr {$ts + 1}] -dev [dict get $o dev] -sha [::tacky_sync::Sha $xml] -size [string length $xml]
    }]]
    ::drafts_srv put $::mxs::ACC $node head [::drafts_h::pteFromOther $::_client $o $node head [expr {$ts + 2}] $head]
    ::drafts_h::event $::_client $::mxs::ACC $node $bid $item
}

test matrix-sync-the-old-lists-move-in-once-at-their-own-stamps \
    {a device that held verified users before 1.4.0 reads matrix-verified/0 once under the old rule (signed by an own device the user verified: merged per user, the newer stamp winning) and matrix-secrets/0 once; every element lands in the store at its own stamp, the seeds and the backup's word "off" at the item's; both tiers are marked moved and the device too} \
    {*}$::mxs::env -body {
        set o [::mxs::other]
        ::mxs::up
        ::drafts_h::verify $::_client $::mxs::ACC $o
        ::mxs::oldVerified $o {@bob:m MB 100 @carol:m MC 200} 300
        set m [::mxs::oldSecrets $o 400]
        ::mxs::m Put xsign_verified/@dave:m {master MD signed {} ts 150}
        ::mxs::again
        set V [::mxs::T verified]
        set S [::mxs::T secret]
        set sx [$S own_get matrix-secrets]
        set j [::mxg::M jparse [dict get $sx value]]
        list [::mxs::reads $::mxs::NS_V] [::mxs::reads $::mxs::NS_S] \
            [lmap u {@bob:m @carol:m @dave:m} { dict get [$V own_get matrix-verified/$u] ts }] \
            [::mxs::m Keys xsign_verified/*] \
            [dict get $sx ts] [expr {[::mxg::M jval $j master] eq $m}] [::mxg::M jval $j backup] \
            [expr {[dict get [::mxs::m Get xsign] master] eq $m}] \
            [$::_client sync moved matrix-verified] [$::_client sync was_moved verified matrix-verified] \
            [$::_client sync moved matrix-secrets] [$::_client sync was_moved secret matrix-secrets]
    } -result {1 1 {100 200 150} {xsign_verified/@bob:m xsign_verified/@carol:m xsign_verified/@dave:m} 400 1 {<backup xmlns='https://ns.another.im/matrix-secrets/0' state='off'/>} 1 1 1 1 1}

test matrix-sync-the-old-list-is-read-under-its-signer-rule \
    {an old verified list signed by an own device the user has not verified (blind trust alone) is not taken at the move; the list is moved all the same, from what this device held} \
    {*}$::mxs::env -body {
        set o [::mxs::other]
        ::mxs::up
        ::mxs::oldVerified $o {@bob:m MB 100} 300
        ::mxs::m Put xsign_verified/@dave:m {master MD signed {} ts 150}
        ::mxs::again
        list [::mxs::reads $::mxs::NS_V] [::mxs::m Get xsign_verified/@bob:m] \
            [dict keys [[::mxs::T verified] own_list matrix-verified/]] [$::_client sync moved matrix-verified]
    } -result {1 {} matrix-verified/@dave:m 1}

test matrix-sync-a-newer-store-entry-wins-over-the-old-list \
    {at the move a store entry newer than the old list's element for the same user is what both the store and this device keep} \
    {*}$::mxs::env -body {
        set o [::mxs::other]
        ::mxs::up
        ::drafts_h::verify $::_client $::mxs::ACC $o
        ::mxs::oldVerified $o {@bob:m MB 100} 300
        [::mxs::T verified] put tacky matrix-verified/@bob:m {{"master":"MNEW"}} 500 777
        ::mxs::m Put xsign_verified/@dave:m {master MD signed {} ts 150}
        ::mxs::again
        set e [[::mxs::T verified] own_get matrix-verified/@bob:m]
        list [dict get [::mxs::m Get xsign_verified/@bob:m] master] [dict get [::mxs::m Get xsign_verified/@bob:m] ts] \
            [dict get $e value] [dict get $e ts]
    } -result {MNEW 500 {{"master":"MNEW"}} 500}

test matrix-sync-far-stamps-kept-heal-and-real-entries-win \
    {a verified user and the seeds kept stamped in the year 10000 (a store a far sync entry shifted on 1.4.0-rc4) read as stamped 1, saved so: at the move the store's real entry for the user (stamp 500) wins here} \
    {*}$::mxs::env -body {
        set o [::mxs::other]
        ::mxs::up
        ::drafts_h::verify $::_client $::mxs::ACC $o
        ::mxs::oldVerified $o {@carol:m MC 100} 300
        ::mxs::m Put xsign_verified/@bob:m {master MOLD signed {} ts 253402300800000000}
        [::mxs::T verified] put tacky matrix-verified/@bob:m {{"master":"MNEW"}} 500 777
        ::mxs::again
        list [dict get [::mxs::m Get xsign_verified/@bob:m] master] [dict get [::mxs::m Get xsign_verified/@bob:m] ts] \
            [dict get [[::mxs::T verified] own_get matrix-verified/@bob:m] value]
    } -result {MNEW 500 {{"master":"MNEW"}}}

test matrix-sync-far-seeds-kept-heal-and-the-store-s-seeds-win \
    {seeds kept stamped in the year 10000 (a store a far sync entry shifted on 1.4.0-rc4) read as stamped 1 once the device starts again: at the move the store's real seeds entry (stamp 500) is taken here} \
    {*}$::mxs::env -body {
        set o [::mxs::other]
        ::mxs::up
        ::drafts_h::verify $::_client $::mxs::ACC $o
        ::mxs::m Put xsign [dict create ts 253402300800000000 master [::mxs::seed] self [::mxs::seed] user [::mxs::seed]]
        ::mxs::m HealStamps
        set m [::mxs::seed]
        [::mxs::T secret] put tacky matrix-secrets \
            "{\"master\":\"$m\",\"self\":\"[::mxs::seed]\",\"user\":\"[::mxs::seed]\"}" 500 777
        ::mxs::again
        list [expr {[dict get [::mxs::m Get xsign] master] eq $m}] [dict get [::mxs::m Get xsign] ts]
    } -result {1 500}

test matrix-sync-a-fresh-device-on-a-moved-account-skips-the-old-node \
    {a device holding no Matrix lists, on an account whose tiers say both were moved, never reads the old nodes (stale by then): it is marked moved and takes what the store has} \
    {*}$::mxs::env -body {
        set o [::mxs::other]
        ::mxs::up
        ::drafts_h::verify $::_client $::mxs::ACC $o
        ::mxs::oldVerified $o {@bob:m MB 100} 300
        [::mxs::T verified] put tacky moved/matrix-verified {{}} 400 777
        [::mxs::T secret] put tacky moved/matrix-secrets {{}} 400 777
        [::mxs::T verified] put tacky matrix-verified/@carol:m {{"master":"MC"}} 410 777
        $::_client matrixgateway SetPin mx.example
        ::mxs::again
        list [::mxs::reads $::mxs::NS_V] [::mxs::reads $::mxs::NS_S] [::mxs::m Get xsign_verified/@bob:m] \
            [dict get [::mxs::m Get xsign_verified/@carol:m] master] \
            [$::_client sync moved matrix-verified] [$::_client sync moved matrix-secrets]
    } -result {0 0 {} MC 1 1}

test matrix-sync-after-the-move-the-old-nodes-are-left-alone \
    {once moved, a verification and new seeds go to the store's tiers alone: nothing is published to matrix-verified/0 or matrix-secrets/0, neither is in caps with +notify, and the next session reads neither again} \
    {*}$::mxs::env -body {
        ::mxs::up
        ::mxs::m Put xsign_verified/@dave:m {master MD signed {} ts 150}
        ::mxs::again
        set r [list [::mxs::reads $::mxs::NS_V] [::mxs::reads $::mxs::NS_S]]
        ::mxs::m Put xsign_verified/@eve:m {master ME signed {} ts [clock microseconds]}
        ::mxs::m VerifiedChanged @eve:m
        ::mxs::m Put xsign [dict create master [::mxs::seed] self [::mxs::seed] user [::mxs::seed] ts [clock microseconds]]
        ::mxs::m SecretsChanged
        ::mxs::settle
        ::mxs::again
        list $r [::mxs::reads $::mxs::NS_V] [::mxs::reads $::mxs::NS_S] \
            [::mxs::publishes $::mxs::NS_V] [::mxs::publishes $::mxs::NS_S] \
            [::mxs::notify $::mxs::NS_V] [::mxs::notify $::mxs::NS_S] \
            [expr {[::mxs::publishes $::mxs::NODE_V] > 0}] [expr {[::mxs::publishes $::mxs::NODE_S] > 0}]
    } -result {{1 1} 1 1 0 0 0 0 1 1}

test matrix-sync-a-full-store-keeps-the-verification-here \
    {a verification the verified tier cannot take (TACKY SYNC FULL) stays here, logged; the next session's settling puts it in} \
    {*}$::mxs::env -body {
        ::mxs::up
        ::mxs::m Put xsign_verified/@dave:m {master MD signed {} ts 150}
        ::mxs::again
        set ::tacky_sync::MAX_ENTRIES 0
        ::mxs::m Put xsign_verified/@eve:m {master ME signed {} ts 160}
        ::mxs::m VerifiedChanged @eve:m
        set mid [list [dict get [::mxs::m Get xsign_verified/@eve:m] master] [[::mxs::T verified] own_get matrix-verified/@eve:m]]
        set ::tacky_sync::MAX_ENTRIES [lindex $::mxs::saved 3]
        ::mxs::again
        list $mid [dict get [[::mxs::T verified] own_get matrix-verified/@eve:m] value]
    } -result {{ME {}} {{"master":"ME"}}}

test matrix-sync-an-unverified-own-device-s-entries-are-not-taken \
    {a verification and seeds in buckets signed by an own device the user has not verified are not taken at the session's read, and the seeds' key counts as blocked: this device, which would make the account's seeds otherwise, makes none over it; once the user verifies that device, both are taken} \
    {*}$::mxs::env -body {
        set o [::mxs::other]
        ::mxs::up
        # A user whose bucket is not the one of this device's own entry in the
        # tier, whose key has the device's drawn id: a bucket this device
        # writes itself goes up over one it does not believe (sync-0 4), and
        # the other device here never puts its entry back. (One run in 64.)
        set own [::tacky_sync::BidOf tacky privacy-device/[$::_client omemo device_id]]
        foreach who {@bob:m @bob2:m} {
            if {[::tacky_sync::BidOf tacky matrix-verified/$who] ne $own} break
        }
        set ts [expr {[clock microseconds] + 10}]
        ::mxs::bucketFrom $o $::mxs::NODE_V matrix-verified/$who {{"master":"MB"}} $ts
        set m [::mxs::seed]
        ::mxs::bucketFrom $o $::mxs::NODE_S matrix-secrets "{\"master\":\"$m\",\"self\":\"[::mxs::seed]\",\"user\":\"[::mxs::seed]\"}" $ts
        ::mxs::m Put xsign_verified/@dave:m {master MD signed {} ts 150}
        ::mxs::again
        set out [list [::mxs::m Get xsign_verified/$who] [::mxs::m Get xsign] \
            [[::mxs::T secret] blocked matrix-secrets] [::mxs::m SecretsSettled] [::mxs::m SecretsWereRead]]
        ::drafts_h::verify $::_client $::mxs::ACC $o
        # (a loaded machine takes more turns than one settle has)
        for {set i 0} {$i < 50 && !([dict exists [::mxs::m Get xsign_verified/$who] master] && [::mxs::m SecretsWereRead])} {incr i} {
            ::mxs::settle
        }
        ::mxs::settle
        lappend out [dict get [::mxs::m Get xsign_verified/$who] master] \
            [expr {[dict get [::mxs::m Get xsign] master] eq $m}] [::mxs::m SecretsWereRead]
    } -result {{} {} 1 1 0 MB 1 1}
