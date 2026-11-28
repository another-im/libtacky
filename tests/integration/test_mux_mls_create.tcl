# An MLS channel made in a MUX room the way anotherim-js makes one (the
# room page's "New channel" with "End-to-end encrypted (MLS)" ticked):
# `mux create` and the lobby bookmarked with autojoin (the app's
# chatActions.joinRoom), then `mux create_channel -requires mls/1`, then
# `mls channel_join` on it (the app's createChannel since lane MC). The
# creator's device makes the group and has the channel's row; a member let
# in by an invite link (`mux join -token`) sees the channel in the room's
# list, bookmarks it with autojoin as beta11 did (refused as a nick then),
# joins its group by external commit and has its row; each reads the
# other (the user, 2026-11-27 on 0.9.0-beta11: "when I create MLS channel --
# I can't join and can't see it").
# Lane MJ (0.9.0-beta12, 2026-11-27): the creator's own commit echoed back
# live and from the archive, a second device of hers (case 2), a member
# making the group first (3), three members, two at once, and the
# creator's restart (4); an invitation from the channel's chat, which
# made nobody a member of the room and was refused "No such room", and
# our own invitation read back after a restart as one to us (5).
#
# Needs a MUX component on the rig's component port: MUX_E2E=1 and
# XMPP_COMPONENT_DOMAIN served by mux (tests/servers/with_mux.sh starts the
# released image dev.another.im/another-im/mux:0.1.2 beside the rig), and a
# build with tacky::mls. Skipped otherwise.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::mux_mls_create_int {

    variable HOST example.local
    variable TIMEOUT 30000
    variable A htdev@example.local
    variable B mlsb@example.local
    variable NSM https://ns.another.im/mls/1
    variable Seq 0

    testConstraint muxRig [expr {[info exists ::env(MUX_E2E)] && $::env(MUX_E2E) eq "1"
        && [info exists ::env(XMPP_COMPONENT_DOMAIN)]}]
    testConstraint mlsBuilt [expr {![catch {package require tacky::mls}]}]

    proc settle {ms} {
        set v [namespace current]::_settled[incr [namespace current]::Seq]
        after $ms [list set $v 1]
        vwait $v
    }

    proc waitUntil {script {ms 30000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {[clock milliseconds] < $deadline} {
            if {[uplevel 1 [list expr $script]]} return
            settle 100
        }
        error "never true within ${ms} ms: $script"
    }

    proc c {acc} { tacky client $acc }

    # `mux ARGS` as ACC: the answer; an error with the service's words.
    proc mux {acc args} {
        variable TIMEOUT
        set v [namespace current]::_m[incr [namespace current]::Seq]
        set $v ""
        [c $acc] mux {*}$args \
            -command [list apply {{v r} { set $v [list ok $r] }} $v] \
            -onerror [list apply {{v e} { set $v [list error $e] }} $v]
        wait_var $v $TIMEOUT
        lassign [set $v] how r
        if {$how ne "ok"} { error "mux [lindex $args 0]: $r" }
        return $r
    }

    proc status {acc ch} { tacky mls channel_status -acc $acc -jid $ch }
    proc state {acc ch} { dict getdef [status $acc $ch] state "" }

    # ACC's chat-list row of JID (bare, ?join ignored), or "".
    proc row {acc jid} {
        foreach e [tacky chatlist get -acc $acc] {
            if {[string tolower [regsub {\?join$} [dict get $e jid] {}]] eq [string tolower $jid]} { return $e }
        }
        return ""
    }

    proc said {acc chat} {
        lmap m [dict get [[c $acc] message messagestore get latest $chat 200] messages] {
            ::test::helpers::msgText $m
        }
    }

    proc dump {acc ch} {
        set rows [lmap e [tacky chatlist get -acc $acc] { dict filter $e key jid name mux_room mux_kind room_state }]
        return "$acc status: [status $acc $ch]; rows: $rows"
    }

    proc bringUp {} {
        variable HOST
        variable A
        variable B
        variable TIMEOUT
        server_tacky
        foreach acc [list $A $B] {
            set u [jid username $acc]
            tacky account add -acc $acc -password ${u}pass -domain $HOST -username $u
            tacky account enable -acc $acc
        }
        wait_events [lmap acc [list $A $B] { list message <CatchupDone> -acc $acc -jid "" }] $TIMEOUT
        foreach acc [list $A $B] { waitUntil {[[c $acc] omemo device_id] != 0} }
    }

    test mux-mls-create-1 {an MLS channel made as the app makes it: the creator and an invited member both see it, join its group and read each other} -constraints {muxRig mlsBuilt} -setup {
        bringUp
    } -body {
        variable A
        variable B
        variable NSM
        set svc $::env(XMPP_COMPONENT_DOMAIN)
        # The room: "New group" on the MUX service, the default template.
        set made [mux $A create -service $svc -name "Loves you" -template private-group -join_model invite]
        set room [dict get $made room]
        tacky bookmarks item -acc $A -jid $room -autojoin 1
        waitUntil {[dict getdef [row $A $room] room_state ""] eq "joined"}
        # The room page's New channel, MLS ticked (state/mux.ts createChannel).
        set ch [dict get [lindex [dict get [mux $A create_channel -room $room -slug secret -name Secret -kind text \
            -requires [list $NSM]] channels] 0] jid]
        # The service lists it, requiring MLS.
        set listed [lmap x [mux $A channels -room $room] { string tolower [dict get $x jid] }]
        if {[string tolower $ch] ni $listed} { error "the room does not list $ch: $listed" }
        # The app joins its group at once (lane MC): the creator's device makes it.
        tacky mls channel_join -acc $A -jid $ch
        if {[catch {waitUntil {[::test::mux_mls_create_int::state $A $ch] eq "ready"} 60000} err]} { error "$err; [dump $A $ch]" }
        if {[catch {waitUntil {[::test::mux_mls_create_int::row $A $ch] ne ""} 10000} err]} { error "creator has no row: $err; [dump $A $ch]" }
        # An invite link; the member joins as the app does (no subscriptions named).
        set inv [mux $A invite -room $room]
        set joined [mux $B join -room $room -token [dict get $inv token] -nick mlsb]
        tacky bookmarks item -acc $B -jid $room -autojoin 1
        # B sees the channel in the room's list, requiring MLS.
        set seen [lmap x [mux $B channels -room $room] { string tolower [dict get $x jid] }]
        if {[string tolower $ch] ni $seen} { error "member does not see $ch: $seen" }
        # The member's way in is beta11's: the channel's bookmark with
        # autojoin (the app's joinRoom; another device's bookmark alike).
        # It was refused here as not-acceptable, read as a nick ("change
        # your nickname"), nothing sent; now its group is joined.
        tacky bookmarks item -acc $B -jid $ch -autojoin 1
        if {[catch {waitUntil {[::test::mux_mls_create_int::state $B $ch] eq "ready"} 60000} err]} { error "$err; [dump $B $ch]" }
        if {[dict getdef [row $B $ch] room_state ""] eq "error"} { error "member's row says error: [dump $B $ch]" }
        if {[catch {waitUntil {[::test::mux_mls_create_int::row $B $ch] ne ""} 10000} err]} { error "member has no row: $err; [dump $B $ch]" }
        waitUntil {[dict get [::test::mux_mls_create_int::status $A $ch] devices] == 2} 60000
        set chat $ch?join
        tacky message send -acc $A -chat $chat -body "hello mlsb"
        if {[catch {waitUntil {"hello mlsb" in [::test::mux_mls_create_int::said $B $chat]} 60000} err]} { error "$err; [said $B $chat]" }
        tacky message send -acc $B -chat $chat -body "hello htdev"
        if {[catch {waitUntil {"hello htdev" in [::test::mux_mls_create_int::said $A $chat]} 60000} err]} { error "$err; [said $A $chat]" }
        list [state $A $ch] [state $B $ch] [dict get [status $B $ch] devices] \
            [dict get [row $A $ch] mux_room] [dict get [row $B $ch] mux_room] \
            [expr {[dict get [row $A $ch] mux_room] eq $room}]
    } -cleanup {
        server_tacky_destroy
    } -match glob -result {ready ready 2 * * 1}

    # A second session of htdev outside tacky's account table (another
    # device of the creator's account: its own OMEMO and MLS device).
    variable Twin ""
    proc twin {} {
        variable HOST
        variable Twin
        set dir [file tempdir tacky-muxmls-twin]
        set Twin [tacky_client [namespace current]::twin2 -username htdev \
            -password htdevpass -host $HOST -resource twin-[clock microseconds] -owner ::tacky \
            -cache-dir [file join $dir cache] -data-dir [file join $dir data] \
            -store-path [file join $dir htdev.db] -rawkey [string repeat t 32] \
            -core [tacky::xmpp::session::core_open] {*}[server_args]]
        $Twin connect
        waitUntil {[jid resource [$Twin cget -jid]] ne "" && [$Twin conn isReady]}
        waitUntil {[$Twin omemo device_id] != 0}
        return $Twin
    }
    proc tstate {ch} { variable Twin; dict getdef [$Twin mls channel_status -jid $ch] state "" }
    proc tsaid {chat} {
        variable Twin
        lmap m [dict get [$Twin message messagestore get latest $chat 200] messages] { ::test::helpers::msgText $m }
    }

    test mux-mls-create-2 {the creator's other device makes the group first; the creator's external commit comes back to it live and from the archive; it reads and writes, as does its other device} -constraints {muxRig mlsBuilt} -setup {
        bringUp
    } -body {
        variable A
        variable B
        variable NSM
        set svc $::env(XMPP_COMPONENT_DOMAIN)
        set t [twin]
        set made [mux $A create -service $svc -name "Loves you" -template private-group -join_model invite]
        set room [dict get $made room]
        tacky bookmarks item -acc $A -jid $room -autojoin 1
        waitUntil {[dict getdef [row $A $room] room_state ""] eq "joined"}
        set ch [dict get [lindex [dict get [mux $A create_channel -room $room -slug mlsochka -name mlsochka -kind text \
            -requires [list $NSM]] channels] 0] jid]
        # The other device is first in (its app joined the new channel).
        $t mls channel_join -jid $ch
        if {[catch {waitUntil {[::test::mux_mls_create_int::tstate $ch] eq "ready"} 60000} err]} { error "twin: $err; [$t mls channel_status -jid $ch]" }
        # The creator's app: createChannel's join.
        tacky mls channel_join -acc $A -jid $ch
        if {[catch {waitUntil {[::test::mux_mls_create_int::state $A $ch] eq "ready"} 60000} err]} { error "$err; [dump $A $ch]" }
        # Its own commit's echo and the archive walk are through: still in.
        settle 5000
        # Joined again (openChannel, a rule's join): both devices stay in.
        tacky mls channel_join -acc $A -jid $ch
        settle 5000
        set chat $ch?join
        tacky message send -acc $A -chat $chat -body "from the desk"
        if {[catch {waitUntil {"from the desk" in [::test::mux_mls_create_int::tsaid $chat]} 30000} err]} { error "twin never read: $err; [tsaid $chat]; A [status $A $ch]; twin [$t mls channel_status -jid $ch]" }
        $t message send -chat $chat -body "from the phone"
        if {[catch {waitUntil {"from the phone" in [::test::mux_mls_create_int::said $A $chat]} 30000} err]} { error "desk never read: $err; [said $A $chat]; A [status $A $ch]" }
        list [state $A $ch] [tstate $ch] [dict get [status $A $ch] devices] [expr {[row $A $ch] ne ""}]
    } -cleanup {
        variable Twin
        catch {$Twin destroy}
        set Twin ""
        server_tacky_destroy
    } -result {ready ready 2 1}

    test mux-mls-create-3 {a member makes the group first; the creator joins by external commit} -constraints {muxRig mlsBuilt} -setup {
        bringUp
    } -body {
        variable A
        variable B
        variable NSM
        set svc $::env(XMPP_COMPONENT_DOMAIN)
        set made [mux $A create -service $svc -name "Loves you" -template private-group -join_model invite]
        set room [dict get $made room]
        tacky bookmarks item -acc $A -jid $room -autojoin 1
        waitUntil {[dict getdef [row $A $room] room_state ""] eq "joined"}
        set inv [mux $A invite -room $room]
        mux $B join -room $room -token [dict get $inv token] -nick mlsb
        tacky bookmarks item -acc $B -jid $room -autojoin 1
        set ch [dict get [lindex [dict get [mux $A create_channel -room $room -slug mlsochka -name mlsochka -kind text \
            -requires [list $NSM]] channels] 0] jid]
        tacky mls channel_join -acc $B -jid $ch
        if {[catch {waitUntil {[::test::mux_mls_create_int::state $B $ch] eq "ready"} 60000} err]} { error "B: $err; [dump $B $ch]" }
        tacky mls channel_join -acc $A -jid $ch
        if {[catch {waitUntil {[::test::mux_mls_create_int::state $A $ch] eq "ready"} 60000} err]} { error "$err; [dump $A $ch]" }
        settle 8000
        set chat $ch?join
        tacky message send -acc $A -chat $chat -body "from the creator"
        if {[catch {waitUntil {"from the creator" in [::test::mux_mls_create_int::said $B $chat]} 30000} err]} { error "B never read: $err; A [status $A $ch]; B [status $B $ch]" }
        tacky message send -acc $B -chat $chat -body "from the member"
        if {[catch {waitUntil {"from the member" in [::test::mux_mls_create_int::said $A $chat]} 30000} err]} { error "A never read: $err; A [status $A $ch]" }
        list [state $A $ch] [state $B $ch] [dict get [status $A $ch] devices] [dict get [status $B $ch] devices]
    } -cleanup {
        server_tacky_destroy
    } -result {ready ready 2 2}

    variable R romeo@example.local
    variable J juliet@example.local
    variable O omemoa@example.local

    proc bringUpMany {} {
        variable HOST
        variable A
        variable R
        variable J
        variable O
        variable TIMEOUT
        server_tacky
        foreach acc [list $A $R $J $O] {
            set u [jid username $acc]
            tacky account add -acc $acc -password ${u}pass -domain $HOST -username $u
            tacky account enable -acc $acc
        }
        wait_events [lmap acc [list $A $R $J $O] { list message <CatchupDone> -acc $acc -jid "" }] $TIMEOUT
        foreach acc [list $A $R $J $O] { waitUntil {[[c $acc] omemo device_id] != 0} }
    }

    proc ready {acc ch} {
        if {[catch {waitUntil {[::test::mux_mls_create_int::state $acc $ch] eq "ready"} 90000} err]} { error "$acc: $err; [dump $acc $ch]" }
    }
    proc reads {acc chat body} {
        if {[catch {waitUntil {$body in [::test::mux_mls_create_int::said $acc $chat]} 60000} err]} {
            error "$acc never read '$body': [said $acc $chat]; [status $acc [regsub {\?join$} $chat {}]]"
        }
    }

    test mux-mls-create-4 {the creator and three members: two join at once, one later; everyone reads everyone, and again after the creator's restart} -constraints {muxRig mlsBuilt} -setup {
        bringUpMany
    } -body {
        variable A
        variable R
        variable J
        variable O
        variable NSM
        set svc $::env(XMPP_COMPONENT_DOMAIN)
        set made [mux $A create -service $svc -name "Loves you" -template private-group -join_model invite]
        set room [dict get $made room]
        tacky bookmarks item -acc $A -jid $room -autojoin 1
        waitUntil {[dict getdef [row $A $room] room_state ""] eq "joined"}
        foreach acc [list $R $J] {
            set inv [mux $A invite -room $room]
            mux $acc join -room $room -token [dict get $inv token] -nick [jid username $acc]
            tacky bookmarks item -acc $acc -jid $room -autojoin 1
        }
        set ch [dict get [lindex [dict get [mux $A create_channel -room $room -slug mlsochka -name mlsochka -kind text \
            -requires [list $NSM]] channels] 0] jid]
        set chat $ch?join
        tacky mls channel_join -acc $A -jid $ch
        ready $A $ch
        # Two members at once.
        tacky mls channel_join -acc $R -jid $ch
        tacky mls channel_join -acc $J -jid $ch
        ready $R $ch
        ready $J $ch
        # One later.
        set inv [mux $A invite -room $room]
        mux $O join -room $room -token [dict get $inv token] -nick omemoa
        tacky bookmarks item -acc $O -jid $room -autojoin 1
        tacky mls channel_join -acc $O -jid $ch
        ready $O $ch
        settle 3000
        foreach acc [list $A $R $J $O] {
            set line "from [jid username $acc]"
            tacky message send -acc $acc -chat $chat -body $line
            foreach other [list $A $R $J $O] {
                if {$other ne $acc} { reads $other $chat $line }
            }
        }
        # The creator restarts.
        tacky account disable -acc $A
        settle 1000
        tacky account enable -acc $A
        wait_events [list [list message <CatchupDone> -acc $A -jid ""]] 30000
        ready $A $ch
        tacky message send -acc $A -chat $chat -body "back again"
        foreach other [list $R $J $O] { reads $other $chat "back again" }
        tacky message send -acc $R -chat $chat -body "welcome back"
        reads $A $chat "welcome back"
        lmap acc [list $A $R $J $O] { list [state $acc $ch] [dict get [status $acc $ch] devices] }
    } -cleanup {
        server_tacky_destroy
    } -result {{ready 4} {ready 4} {ready 4} {ready 4}}

    # ACC's newest room invitation from FROM: {id content is_outgoing}, or "".
    proc inviteRow {acc from} {
        set out ""
        foreach m [dict get [[c $acc] message messagestore get latest $from 50] messages] {
            if {[dict getdef [dict getdef $m content {}] type ""] eq "invite"} {
                set out [list [dict get $m id] [dict get $m content] [dict get $m is_outgoing]]
            }
        }
        return $out
    }

    # The user's friend on 0.9.0-beta12 (2026-11-27): invited to the
    # creator's MLS channel from its chat (the app's room invite: muc
    # direct_invite, no password), their device was refused "No such room"
    # by the channel for disco, presence and the archive -- the invitation
    # made nobody a member of the room -- and the bookmark went again. And
    # after a restart the creator's phone notified her own invitations as
    # ones to her. Now the invitation carries a token of the room scoped to
    # the channel; accepting it joins the room natively and then the group;
    # the archive's copy of our own invitation is ours.
    test mux-mls-create-5 {an invitation to an MLS channel from its chat lets the invitee into the room and the group; our own invitation stays ours after a restart} -constraints {muxRig mlsBuilt} -setup {
        bringUpMany
    } -body {
        variable A
        variable R
        variable J
        variable NSM
        set svc $::env(XMPP_COMPONENT_DOMAIN)
        set made [mux $A create -service $svc -name "Loves you" -template private-group -join_model invite]
        set room [dict get $made room]
        tacky bookmarks item -acc $A -jid $room -autojoin 1
        waitUntil {[dict getdef [row $A $room] room_state ""] eq "joined"}
        set ch [dict get [lindex [dict get [mux $A create_channel -room $room -slug mlsochka -name mlsochka -kind text \
            -requires [list $NSM]] channels] 0] jid]
        set plain [dict get [lindex [dict get [mux $A create_channel -room $room -slug talk -name talk -kind text] channels] 0] jid]
        set chat $ch?join
        tacky mls channel_join -acc $A -jid $ch
        ready $A $ch
        # The app's invite from the channel's chat: a direct invitation, no password.
        tacky muc direct_invite -acc $A -jid $ch -to $R
        tacky muc direct_invite -acc $A -jid $plain -to $J
        if {[catch {waitUntil {[::test::mux_mls_create_int::inviteRow $R $A] ne ""} 30000} err]} { error "romeo got no invitation: $err" }
        if {[catch {waitUntil {[::test::mux_mls_create_int::inviteRow $J $A] ne ""} 30000} err]} { error "juliet got no invitation: $err" }
        tacky muc accept_invite -acc $R -chat $A -id [lindex [inviteRow $R $A] 0]
        tacky muc accept_invite -acc $J -chat $A -id [lindex [inviteRow $J $A] 0]
        ready $R $ch
        if {[catch {waitUntil {[dict getdef [::test::mux_mls_create_int::row $J $plain] room_state ""] eq "joined"} 30000} err]} {
            error "juliet not in the plain channel: $err; [row $J $plain]"
        }
        tacky message send -acc $A -chat $chat -body "hi romeo"
        reads $R $chat "hi romeo"
        tacky message send -acc $R -chat $chat -body "hi ann"
        reads $A $chat "hi ann"
        # The creator restarts: her own invitations come back in her
        # archive's catch-up as hers, not as ones to her.
        tacky account disable -acc $A
        settle 1000
        tacky account enable -acc $A
        wait_events [list [list message <CatchupDone> -acc $A -jid ""]] 30000
        settle 2000
        set mine [inviteRow $A $R]
        list [lindex $mine 2] [string match "Invitation to the room*" [dict getdef [lindex $mine 1] body ""]] [state $R $ch] \
            [dict getdef [row $J $plain] room_state ""]
    } -cleanup {
        server_tacky_destroy
    } -result {1 1 ready joined}

    # A second session of ACC's account outside tacky's account table: its
    # own OMEMO and MLS device.
    variable Twins {}
    proc twinOf {acc} {
        variable HOST
        variable Twins
        set u [jid username $acc]
        set dir [file tempdir tacky-muxmls-twin-$u]
        set t [tacky_client [namespace current]::twin_$u[incr [namespace current]::Seq] -username $u \
            -password ${u}pass -host $HOST -resource twin-[clock microseconds] -owner ::tacky \
            -cache-dir [file join $dir cache] -data-dir [file join $dir data] \
            -store-path [file join $dir $u.db] -rawkey [string repeat t 32] \
            -core [tacky::xmpp::session::core_open] {*}[server_args]]
        lappend Twins $t
        $t connect
        waitUntil {[jid resource [$t cget -jid]] ne "" && [$t conn isReady]}
        waitUntil {[$t omemo device_id] != 0}
        return $t
    }

    # ACC's trust_list rows of JID's device DEV: {active trust}, "" for none.
    proc trustRow {acc jid dev} {
        foreach r [wait_call tacky omemo trust_list -acc $acc -jid $jid] {
            if {[dict get $r device] == $dev} { return [list [dict get $r active] [dict get $r trust]] }
        }
        return ""
    }

    # Interop #57 (run 201129, mls1-vm-2): with blind trust off, a member
    # who is no contact of ours joined the channel and signed in a second
    # device; our gate held our sends for it (untrusted), but only the
    # device's bundle was fetched, never the member's device list, so the
    # Review sheet showed the device as not active with no trust choice and
    # no <NewDevice> was told; only opening the 1:1 chat with the member read
    # the list. Now the gate reads the member's list itself: the device is
    # active, told, and trusting it releases the channel. The 1:1 chat with
    # the member is never opened here.
    test mux-mls-create-6 {with blind trust off, a non-contact member's devices that join the channel (the first, then a second) are active in the member's trust list and told as <NewDevice> without the 1:1 chat opened; trusting each releases the channel} -constraints {muxRig mlsBuilt} -setup {
        bringUp
        variable A
        [c $A] omemo set_blind_trust -value 0
        set ::test::mux_mls_create_int::told {}
        tacky listen -tag mux-mls-6 omemo <NewDevice> -acc $A [list apply {{ev} {
            lappend ::test::mux_mls_create_int::told [list [dict get $ev -jid] [dict get $ev -device]]
        }}]
    } -body {
        variable A
        variable B
        variable NSM
        variable told
        set svc $::env(XMPP_COMPONENT_DOMAIN)
        if {[tacky roster subscription -acc $A -jid $B] in {to both}} {
            error "$B is a contact of $A: the case needs a member who is none"
        }
        set made [mux $A create -service $svc -name "Strangers" -template private-group -join_model invite]
        set room [dict get $made room]
        tacky bookmarks item -acc $A -jid $room -autojoin 1
        waitUntil {[dict getdef [row $A $room] room_state ""] eq "joined"}
        set ch [dict get [lindex [dict get [mux $A create_channel -room $room -slug sealed -name sealed -kind text \
            -requires [list $NSM]] channels] 0] jid]
        tacky mls channel_join -acc $A -jid $ch
        ready $A $ch
        set inv [mux $A invite -room $room]
        mux $B join -room $room -token [dict get $inv token] -nick mlsb
        tacky bookmarks item -acc $B -jid $room -autojoin 1
        set devB [[c $B] omemo device_id]
        tacky mls channel_join -acc $B -jid $ch
        # B's first device: A's gate holds A's sends for it.
        if {[catch {waitUntil {[::test::mux_mls_create_int::state $A $ch] eq "untrusted"} 60000} err]} { error "first: $err; [dump $A $ch]" }
        if {[catch {waitUntil {[lindex [::test::mux_mls_create_int::trustRow $A $B $devB] 0] eq "1"} 30000} err]} {
            error "first device never active: $err; [trustRow $A $B $devB]"
        }
        waitUntil {[list $B $devB] in $::test::mux_mls_create_int::told} 10000
        set first [trustRow $A $B $devB]
        [c $A] omemo trust -jid $B -device $devB -state trusted
        ready $A $ch
        # B signs in a second device, which joins the channel.
        set t [twinOf $B]
        set devT [$t omemo device_id]
        $t mls channel_join -jid $ch
        if {[catch {waitUntil {[::test::mux_mls_create_int::state $A $ch] eq "untrusted"} 60000} err]} { error "second: $err; [dump $A $ch]" }
        if {[catch {waitUntil {[lindex [::test::mux_mls_create_int::trustRow $A $B $devT] 0] eq "1"} 30000} err]} {
            error "second device never active: $err; [trustRow $A $B $devT]"
        }
        waitUntil {[list $B $devT] in $::test::mux_mls_create_int::told} 10000
        set second [trustRow $A $B $devT]
        [c $A] omemo trust -jid $B -device $devT -state trusted
        ready $A $ch
        set chat $ch?join
        tacky message send -acc $A -chat $chat -body "to both of mlsb's"
        reads $B $chat "to both of mlsb's"
        if {[catch {waitUntil {"to both of mlsb's" in [lmap m [dict get [$t message messagestore get latest $chat 200] messages] {
                ::test::helpers::msgText $m }]} 60000} err]} { error "second device never read: $err" }
        # Never through the 1:1 chat: no row of it.
        list $first $second [state $A $ch] [dict get [status $A $ch] devices] [expr {[row $A $B] eq ""}]
    } -cleanup {
        variable A
        variable Twins
        tacky unlisten mux-mls-6
        catch {[c $A] omemo set_blind_trust -value 1}
        foreach t $Twins { catch {$t destroy} }
        set Twins {}
        server_tacky_destroy
    } -result {{1 undecided} {1 undecided} ready 3 1}
}

namespace delete ::test::mux_mls_create_int
cleanupTests
