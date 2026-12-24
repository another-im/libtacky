# Tests for the mute policy synced through the sync store (chatsync.tcl +
# notify.tcl, docs/protocol/sync-0.md section 7.4): the verbs, the expiry,
# each chat's entry mute/<chat> put in the store, another device's entry
# applied without writing it back, a tombstone, the chat-list row fields;
# nothing goes to the old node https://ns.another.im/mute/0, read once at
# the move. The account here has no OMEMO identity: the store stays local
# (test_chatsync_publish.tcl has one, and a real merge).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::core::wire

set acc user@example.com
set NS_MUTE https://ns.another.im/mute/0

set mute_env [tacky_env -mock conn -own-pep 1 -account $acc -extra-setup {
    set ::settings {}
    set ::mute_seq 0
    tacky listen notify <Settings> {apply {{ev} {
        lappend ::settings [list [dict get $ev -jid] [dict get $ev -muted] \
            [dict get $ev -mentions] [dict get $ev -until]]
    }}}
}]

# The publish IQs written for the old mute node: none since 1.4.0.
proc mute_publishes {} {
    set out {}
    foreach st [$::_client conn get_written] {
        if {[xsearch $st pubsub publish -get @node] eq $::NS_MUTE} { lappend out $st }
    }
    return $out
}

proc mute_tier {} { $::_client sync tier open }

# The value of $jid's entry in the store, "" for none, `deleted` for a
# tombstone.
proc mute_entry {jid} {
    set e [[mute_tier] own_get mute/$jid]
    if {$e eq ""} { return "" }
    if {[dict get $e del]} { return deleted }
    dict get $e value
}

# {jid muted mentions until} per mute/ entry of the store, as the old list
# said it (0|1, until "" for none).
proc mute_published_list {} {
    set out {}
    foreach {key e} [[mute_tier] own_list mute/] {
        set v [::tacky::core::json::parse [dict get $e value]]
        lappend out [list [string range $key 5 end] [expr {[dict get $v muted] ? 1 : 0}] \
            [expr {[dict get $v mentions] ? 1 : 0}] [dict getdef $v until ""]]
    }
    return [lsort $out]
}

# An entry's JSON: muted, mentions, until ("" none) and $extra members
# (quiet as a boolean, back and before as strings).
proc mute_json {muted mentions until {extra {}}} {
    set m [list muted [expr {$muted ? "true" : "false"}] mentions [expr {$mentions ? "true" : "false"}]]
    if {[dict exists $extra quiet]} { lappend m quiet [expr {[dict get $extra quiet] ? "true" : "false"}] }
    if {$until ne ""} { lappend m until [::tacky::core::json::string $until] }
    if {[dict exists $extra back]} { lappend m back [::tacky::core::json::string [dict get $extra back]] }
    if {[dict exists $extra before]} { lappend m before [::tacky::core::json::string [dict get $extra before]] }
    ::tacky::core::json::object {*}$m
}

# Another device's entry for $jid ($value, or a tombstone for "") as the
# store hands it to its watchers once merged: newer than anything here,
# written by device 9.
proc mute_remote_entry {jid value} {
    set T [mute_tier]
    set ts [expr {[clock microseconds] + 1000000 + [incr ::mute_seq]}]
    $T put tacky mute/$jid $value $ts 9 [expr {$value eq "" ? 1 : 0}]
    $T Notify mute/$jid [$T raw tacky mute/$jid] 1
}

# Entries from another device, {jid muted mentions until} each.
proc mute_remote {chats} {
    foreach c $chats {
        lassign $c jid muted mentions until
        mute_remote_entry $jid [mute_json $muted $mentions $until]
    }
}

proc mute_policy {jid} {
    set p [$::_client notify get -chat $jid]
    return [list [dict get $p muted] [dict get $p mentions] [dict get $p until]]
}

proc mute_incoming {from body} {
    $::_client conn feed [j message -type chat -id m-[clock microseconds] -from $from/phone {
        j body -body $body
    }]
}

test mute-verb-mutes-and-puts-its-entry {chats mute mutes the chat forever and puts its entry in the sync store; nothing goes to the old node} \
    {*}$mute_env -body {
        $::_client conn clear
        tacky chats mute -acc $acc -jid alice@example.com
        list [mute_policy alice@example.com] [mute_entry alice@example.com] \
            [llength [mute_publishes]]
    } -result {{1 1 never} {{"muted":true,"mentions":true,"until":"never","unset":"before"}} 0}

# The `chats` verbs hand their work to chatsync's; a host's token is answered
# by one of them, not by both.
test mute-chats-verbs-answer-once {chats mute and unmute, handing their work to chatsync's, each answer a token once} \
    {*}$mute_env -body {
        set out {}
        foreach call {{mute -jid alice@example.com} {unmute -jid alice@example.com}} {
            set ::replies {}
            tacky_call [tacky_backend] chats {*}$call -acc $acc \
                -command {apply {{r} { lappend ::replies result }}} \
                -onerror {apply {{m} { lappend ::replies [list error $m] }}}
            lappend out $::replies
        }
        set out
    } -result {result result}

test mute-chats-verbs-answer-the-policy-as-an-object {chats mute and unmute answer what notify get says, as an object with booleans on the wire: through 1.5.0-rc1 it was one string} \
    {*}$mute_env -body {
        set out {}
        foreach verb {mute unmute} {
            tacky chats $verb -acc $acc -jid alice@example.com -command {set ::mute_said}
            lappend out [expr {$::mute_said eq [tacky notify get -acc $acc -chat alice@example.com]}] \
                [regexp -inline {"muted":[a-z]+} [::tacky::core::wire::jsonify convert chats/$verb $::mute_said string]]
        }
        unset ::mute_said
        set out
    } -result {1 {{"muted":true}} 1 {{"muted":false}}}

test mute-a-change-puts-only-its-chat {a change puts the entry of its own chat alone, at a newer stamp; the other chats' entries stay as they were} \
    {*}$mute_env -body {
        tacky chats mute -acc $acc -jid alice@example.com
        tacky notify set -acc $acc -chat bob@example.com -muted 1
        set a [[mute_tier] own_get mute/alice@example.com]
        set b [[mute_tier] own_get mute/bob@example.com]
        tacky chats unmute -acc $acc -jid bob@example.com
        set b2 [[mute_tier] own_get mute/bob@example.com]
        list [expr {[[mute_tier] own_get mute/alice@example.com] eq $a}] \
            [expr {[dict get $b2 ts] > [dict get $b ts]}] [dict get $b2 value]
    } -result {1 1 {{"muted":false,"mentions":true,"quiet":false}}}

test mute-until-seconds {-until N mutes for N seconds from now, its entry's until in RFC 3339} \
    {*}$mute_env -body {
        $::_client conn clear
        set before [clock seconds]
        tacky chats mute -acc $acc -jid alice@example.com -until 3600
        lassign [mute_policy alice@example.com] muted mentions until
        set at [clock scan $until -format "%Y-%m-%dT%H:%M:%SZ" -gmt 1]
        set wire [lindex [lindex [mute_published_list] 0] 3]
        list $muted [expr {$at - $before >= 3599 && $at - $before <= 3601}] \
            [expr {$wire eq $until}]
    } -result {1 1 1}

test mute-until-rfc3339 {-until takes an RFC 3339 stamp as given} \
    {*}$mute_env -body {
        tacky chats mute -acc $acc -jid alice@example.com -until 2030-01-02T03:04:05Z
        lindex [mute_policy alice@example.com] 2
    } -result {2030-01-02T03:04:05Z}

test mute-expired-reads-unmuted {a mute whose until has passed reads as unmuted and stays so} \
    {*}$mute_env -body {
        $::_client notify set -chat alice@example.com -muted 1 -until [expr {[clock seconds] - 5}]
        set first [mute_policy alice@example.com]
        set second [mute_policy alice@example.com]
        list $first $second [$::_client setting get -key notify_until]
    } -result {{0 1 {}} {0 1 {}} {}}

test mute-expired-room-reads-mentions-only \
    {a room's mute whose until has passed is back at the room's default -- muted with mentions through, not every message -- and stays so, whatever the mute's mentions said} \
    {*}$mute_env -body {
        set room room@conf.example.com?join
        $::_client notify set -chat $room -muted 1 -mentions 0 -until [expr {[clock seconds] - 5}]
        set first [mute_policy $room]
        set second [mute_policy $room]
        list $first $second [$::_client setting get -key notify_until] [$::_client notify ownLevel $room]
    } -result {{1 1 {}} {1 1 {}} {} {level mentions until {}}}

test mute-unmute {chats unmute clears the mute: the entry of a chat with a level of its own says so, one that had none has none again} \
    {*}$mute_env -body {
        tacky notify set -acc $acc -chat bob@example.com -muted 0
        tacky chats mute -acc $acc -jid bob@example.com
        tacky chats unmute -acc $acc -jid bob@example.com
        tacky chats mute -acc $acc -jid alice@example.com
        tacky chats unmute -acc $acc -jid alice@example.com
        list [mute_policy alice@example.com] [mute_policy bob@example.com] [mute_published_list] \
            [mute_entry alice@example.com]
    } -result {{0 1 {}} {0 1 {}} {{bob@example.com 0 1 {}}} deleted}

test mute-unmute-room-is-mentions-only \
    {chats unmute on a room lands on the room's default, muted with mentions through, and its entry says so; a room on every message is set with notify set -muted 0 and keeps it} \
    {*}$mute_env -body {
        set room room@conf.example.com?join
        tacky notify set -acc $acc -chat $room -muted 1 -mentions 1
        tacky chats mute -acc $acc -jid $room
        tacky chats unmute -acc $acc -jid $room
        set after [mute_policy $room]
        set list [mute_published_list]
        $::_client notify set -chat $room -muted 0
        list $after $list [mute_policy $room]
    } -result {{1 1 {}} {{room@conf.example.com?join 1 1 {}}} {0 1 {}}}

test mute-room-is-quiet \
    {chats mute on a room turns its mentions off too, so the room is muted outright (notify ownLevel none) and its entry says so; chats unmute puts it back on mentions only} \
    {*}$mute_env -body {
        set room room@conf.example.com?join
        $::_client conn clear
        tacky chats mute -acc $acc -jid $room
        set muted [mute_policy $room]
        set level [dict get [$::_client notify ownLevel $room] level]
        set list [mute_published_list]
        tacky chats unmute -acc $acc -jid $room
        list $muted $level $list [mute_policy $room]
    } -result {{1 0 never} none {{room@conf.example.com?join 1 0 never}} {1 1 {}}}

test mute-settings-event-carries-until {notify <Settings> reports the mute with its until} \
    {*}$mute_env -body {
        set ::settings {}
        tacky chats mute -acc $acc -jid alice@example.com
        set ::settings
    } -result {{alice@example.com 1 1 never}}

test mute-mirrored-in-account-settings {the list survives in the account's settings for an offline start} \
    {*}$mute_env -body {
        tacky chats mute -acc $acc -jid alice@example.com
        dict get [$::_client setting get -key chatsync_mutes] alice@example.com
    } -result {muted 1 mentions 1 until never unset before}

test mute-remote-entry-applied-not-written-back \
    {another device's entry is applied, told as notify <Settings>, and not written back: the entry stays the other device's} \
    {*}$mute_env -body {
        set ::settings {}
        mute_remote {{bob@example.com 1 0 never} {room@conf.example.com?join 0 1 ""}}
        list [mute_policy bob@example.com] [mute_policy room@conf.example.com?join] \
            [dict get [[mute_tier] own_get mute/bob@example.com] dev] \
            [dict get [[mute_tier] own_get mute/room@conf.example.com?join] dev] $::settings
    } -result {{1 0 never} {0 1 {}} 9 9 {{bob@example.com 1 0 never} {room@conf.example.com?join 0 1 {}}}}

test mute-remote-tombstone-returns-the-chat-to-its-default \
    {a tombstone from another device returns the chat to its kind's default (a 1:1 chat unmuted, a room muted with mentions) with no policy of its own; the chats it does not name keep theirs} \
    {*}$mute_env -body {
        set room room@conf.example.com?join
        tacky chats mute -acc $acc -jid alice@example.com
        tacky notify set -acc $acc -chat $room -muted 0
        tacky chats mute -acc $acc -jid carol@example.com
        mute_remote_entry alice@example.com ""
        mute_remote_entry $room ""
        list [mute_policy alice@example.com] [mute_policy $room] \
            [$::_client chatsync hasPolicy alice@example.com] [$::_client chatsync hasPolicy $room] \
            [mute_policy carol@example.com] [mute_entry alice@example.com]
    } -result {{0 1 {}} {1 1 {}} 0 0 {1 1 never} deleted}

test mute-two-devices-muting-different-chats-keep-both \
    {a chat muted here and another chat muted on another device at once both stay muted, here and in the store: one chat's change never takes the other's back (the old whole list lost one side)} \
    {*}$mute_env -body {
        tacky chats mute -acc $acc -jid alice@example.com
        mute_remote {{bob@example.com 1 1 never}}
        list [mute_policy alice@example.com] [mute_policy bob@example.com] \
            [lmap c [mute_published_list] { lindex $c 0 }]
    } -result {{1 1 never} {1 1 never} {alice@example.com bob@example.com}}

test mute-remote-entry-that-is-no-chat-jid-is-dropped \
    {an entry whose key names no chat JID, or whose value is no mute, takes no policy (the list goes on to the push server); the rest is applied} \
    {*}$mute_env -body {
        mute_remote {{"@@not a jid" 1 0 never} {bob@example.com 1 0 never} {room@conf.example.com?join 0 1 ""}}
        mute_remote_entry carol@example.com {{"muted":true}}
        mute_remote_entry dave@example.com {not json}
        list [$::_client chatsync hasPolicy "@@not a jid"] \
            [lsort [$::_client chatsync policyChats]] [mute_policy bob@example.com]
    } -result {0 {bob@example.com room@conf.example.com?join} {1 0 never}}

test mute-remote-until-in-the-past-is-unmuted {a remote mute already expired reads as what the lapse made of it: a 1:1 chat unmuted, a room back on mentions only} \
    {*}$mute_env -body {
        mute_remote {{bob@example.com 1 1 2001-01-01T00:00:00Z} {room@conf.example.com?join 1 0 2001-01-01T00:00:00Z}}
        list [mute_policy bob@example.com] [mute_policy room@conf.example.com?join]
    } -result {{0 1 {}} {1 1 {}}}

# This device has no OMEMO identity and none on its way (as with OMEMO
# left out of the build): its store is local at once.
proc mute_no_identity {} {
    set [$::_client omemo info vars HaveExtension] 0
}

# The reads of the old node this client sent.
proc mute_old_reads {} {
    set out {}
    foreach st [$::_client conn get_written] {
        if {[xsearch $st pubsub items -get @node] eq $::NS_MUTE} { lappend out $st }
    }
    return $out
}

test mute-a-session-reads-the-old-node-once-to-move \
    {a device without an OMEMO identity reads the old node once, at its first session's settled store, puts its list into its local store and marks the device (not the account, which nothing here reaches); the next session reads nothing, and nothing ever goes to the old node} \
    {*}$mute_env -body {
        tacky chats mute -acc $acc -jid alice@example.com
        mute_no_identity
        $::_client conn clear
        $::_client conn configure -bound-jid $acc/laptop
        $::_client conn fire_ready 0
        update
        set reads [mute_old_reads]
        $::_client conn feed [j iq -type result -from $acc -id [xsearch [lindex $reads 0] -get @id] {
            j pubsub -ns http://jabber.org/protocol/pubsub { j items -node $::NS_MUTE }
        }]
        update
        set moved [list [$::_client sync moved mute] [$::_client sync was_moved open mute]]
        $::_client conn clear
        $::_client conn fire_ready 0
        update
        list [llength $reads] $moved [llength [mute_old_reads]] [llength [mute_publishes]] \
            [mute_policy alice@example.com] [mute_entry alice@example.com]
    } -result {1 {1 0} 0 0 {1 1 never} {{"muted":true,"mentions":true,"until":"never","unset":"before"}}}

test mute-a-list-in-clear-is-moved-by-a-device-without-an-identity \
    {a list in clear on the old node (a device without OMEMO wrote it) is read once by a device without an OMEMO identity that kept no stamp and put into the store; a chat muted here since keeps its mute, its entry being newer than the list} \
    {*}$mute_env -body {
        tacky chats mute -acc $acc -jid alice@example.com
        mute_no_identity
        $::_client conn clear
        $::_client conn configure -bound-jid $acc/laptop
        $::_client conn fire_ready 0
        update
        $::_client conn feed [j iq -type result -from $acc -id [xsearch [lindex [mute_old_reads] 0] -get @id] {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node $::NS_MUTE {
                    j item -id current {
                        j chats -ns $::NS_MUTE { j chat -jid bob@example.com -muted 1 -mentions 1 -until never }
                    }
                }
            }
        }]
        update
        list [mute_policy alice@example.com] [mute_policy bob@example.com] [mute_published_list] \
            [dict get [[mute_tier] own_get mute/bob@example.com] ts] [$::_client sync moved mute]
    } -result {{1 1 never} {1 1 never} {{alice@example.com 1 1 never} {bob@example.com 1 1 never}} 1 1}

test mute-chatlist-row-fields {the chat row carries muted and muted_until} \
    {*}$mute_env -body {
        mute_incoming alice@example.com "hi"
        tacky chats mute -acc $acc -jid alice@example.com -until 2030-01-02T03:04:05Z
        set row ""
        foreach e [tacky chatlist get -acc $acc] {
            if {[dict get $e jid] eq "alice@example.com"} { set row $e }
        }
        list [dict get $row muted] [dict get $row muted_until]
    } -result {1 2030-01-02T03:04:05Z}

test mute-chatlist-reemits-on-change {a mute re-emits the chat's row with the new state} \
    {*}$mute_env -body {
        mute_incoming alice@example.com "hi"
        set ::rows {}
        tacky listen chatlist <Item> {apply {{ev} {
            lappend ::rows [list [dict get $ev -jid] [dict get [dict get $ev -item] muted]]
        }}}
        tacky chats mute -acc $acc -jid alice@example.com
        tacky chats unmute -acc $acc -jid alice@example.com
        set ::rows
    } -result {{alice@example.com 1} {alice@example.com 0}}

test mute-silences-notifications {a muted chat raises no notify <Notify>} \
    {*}$mute_env -body {
        [$::_client cget -owner] setting set -key notify_delay_ms -value 0
        set ::alerts {}
        tacky listen notify <Notify> {apply {{ev} { lappend ::alerts [dict get $ev -jid] }}}
        tacky chats mute -acc $acc -jid alice@example.com
        mute_incoming alice@example.com "quiet"
        tacky chats unmute -acc $acc -jid alice@example.com
        mute_incoming alice@example.com "loud"
        set ::alerts
    } -result {alice@example.com}


test mute-an-event-of-the-old-node-changes-nothing \
    {a PEP event of the old node from our own account -- a list, a purge -- is not read: the policy here stays, and nothing is published} \
    {*}$mute_env -body {
        tacky chats mute -acc $acc -jid bob@example.com
        $::_client conn clear
        $::_client conn feed [j message -from $::acc -type headline {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node $::NS_MUTE {
                    j item -id current {
                        j chats -ns $::NS_MUTE { j chat -jid carol@example.com -muted 1 -mentions 1 }
                    }
                }
            }
        }]
        $::_client conn feed [j message -from $::acc -type headline {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j purge -node $::NS_MUTE
            }
        }]
        list [dict get [tacky notify get -acc $acc -chat bob@example.com] muted] \
            [dict get [tacky notify get -acc $acc -chat carol@example.com] muted] \
            [llength [mute_publishes]] [$::_client chatsync hasPolicy bob@example.com]
    } -result {1 0 0 1}

# -- a room's mute with its mentions through, and where a timed mute lapses to

# Move the end of $chat's mute into the past, as time passing would.
proc mute_lapse {chat} {
    set all [$::_client setting get -key notify_until]
    dict set all $chat [expr {[clock seconds] - 5}]
    $::_client setting set -key notify_until -value $all
}

# {chat back} per mute/ entry of the store that carries back.
proc mute_published_back {} {
    set out {}
    foreach {key e} [[mute_tier] own_list mute/] {
        set v [::tacky::core::json::parse [dict get $e value]]
        if {[dict exists $v back]} { lappend out [list [string range $key 5 end] [dict get $v back]] }
    }
    return $out
}

test mute-room-with-mentions-is-mentions-only-for-the-time \
    {chats mute -mentions 1 on a room keeps its mentions alerting until the end (ownLevel mentions, the chat row's notify mentions) and its entry says so; -mentions 0 silences it (ownLevel none)} \
    {*}$mute_env -body {
        set room room@conf.example.com?join
        set quiet quiet@conf.example.com?join
        tacky chats mute -acc $acc -jid $room -until 3600 -mentions 1
        tacky chats mute -acc $acc -jid $quiet -until 3600 -mentions 0
        list [lrange [mute_policy $room] 0 1] [dict get [$::_client notify ownLevel $room] level] \
            [lrange [mute_policy $quiet] 0 1] [dict get [$::_client notify ownLevel $quiet] level] \
            [lmap c [mute_published_list] { lrange $c 0 2 }]
    } -result {{1 1} mentions {1 0} none {{quiet@conf.example.com?join 1 0} {room@conf.example.com?join 1 1}}}

test mute-room-on-every-message-lapses-back-to-it \
    {a room on every message muted for a time goes back to every message when the mute lapses, not to the room's default; its entry carries "back":"all" while the mute runs} \
    {*}$mute_env -body {
        set room room@conf.example.com?join
        $::_client notify set -chat $room -muted 0
        tacky chats mute -acc $acc -jid $room -until 3600
        set during [list [lrange [mute_policy $room] 0 1] [mute_published_back]]
        mute_lapse $room
        list $during [mute_policy $room] [dict get [$::_client notify ownLevel $room] level] \
            [$::_client notify Back $room]
    } -result {{{1 0} {{room@conf.example.com?join all}}} {0 1 {}} all {}}

test mute-room-on-mentions-only-lapses-back-to-it \
    {a room on mentions only muted outright for a time goes back to mentions only, and a second mute before the first ended keeps the first one's level to go back to} \
    {*}$mute_env -body {
        set room room@conf.example.com?join
        set loud loud@conf.example.com?join
        tacky chats mute -acc $acc -jid $room -until 3600
        set back [$::_client notify Back $room]
        mute_lapse $room
        set after [mute_policy $room]
        $::_client notify set -chat $loud -muted 0
        tacky chats mute -acc $acc -jid $loud -until 3600 -mentions 1
        tacky chats mute -acc $acc -jid $loud -until 7200
        mute_lapse $loud
        list $back $after [mute_policy $loud]
    } -result {mentions {1 1 {}} {0 1 {}}}

test mute-a-permanent-or-unmuted-room-mute-has-no-back \
    {a room muted for good records nowhere to go back to, and unmute clears what a timed mute recorded} \
    {*}$mute_env -body {
        set room room@conf.example.com?join
        $::_client notify set -chat $room -muted 0
        tacky chats mute -acc $acc -jid $room
        set forever [$::_client notify Back $room]
        $::_client notify set -chat $room -muted 0
        tacky chats mute -acc $acc -jid $room -until 3600
        set timed [$::_client notify Back $room]
        tacky chats unmute -acc $acc -jid $room
        list $forever $timed [$::_client notify Back $room] [mute_published_back]
    } -result {{} all {} {}}

test mute-chat-ignores-mentions \
    {on a 1:1 chat -mentions is ignored: the mute is muted outright either way (ownLevel none), its mentions flag as it was, and no back is recorded} \
    {*}$mute_env -body {
        tacky chats mute -acc $acc -jid alice@example.com -until 3600 -mentions 1
        set a [list [lrange [mute_policy alice@example.com] 0 1] [dict get [$::_client notify ownLevel alice@example.com] level]]
        tacky chats mute -acc $acc -jid bob@example.com -until 3600 -mentions 0
        set b [list [lrange [mute_policy bob@example.com] 0 1] [dict get [$::_client notify ownLevel bob@example.com] level]]
        mute_lapse alice@example.com
        list $a $b [$::_client notify Back alice@example.com] [mute_policy alice@example.com] [mute_published_back]
    } -result {{{1 1} none} {{1 1} none} {} {0 1 {}} {}}

test mute-remote-back-is-applied-and-lapses-there \
    {a remote entry's back on a room's timed mute is kept and the room lapses to it; one on a mute with no end, on a 1:1 chat, or of another value is dropped; an entry without it lapses to the default} \
    {*}$mute_env -body {
        set until [clock format [expr {[clock seconds] + 3600}] -format "%Y-%m-%dT%H:%M:%SZ" -gmt 1]
        mute_remote_entry a@conf.example.com?join [mute_json 1 0 $until {back all}]
        mute_remote_entry b@conf.example.com?join [mute_json 1 0 never {back all}]
        mute_remote_entry c@conf.example.com?join [mute_json 1 0 $until]
        mute_remote_entry d@conf.example.com?join [mute_json 1 0 $until {back loud}]
        mute_remote_entry alice@example.com [mute_json 1 1 $until {back all}]
        set backs [lmap c {a@conf.example.com?join b@conf.example.com?join c@conf.example.com?join
                           d@conf.example.com?join alice@example.com} { $::_client notify Back $c }]
        set mirror [dict get [$::_client setting get -key chatsync_mutes] a@conf.example.com?join]
        foreach c {a@conf.example.com?join c@conf.example.com?join} { mute_lapse $c }
        list $backs [dict get $mirror back] [mute_policy a@conf.example.com?join] [mute_policy c@conf.example.com?join]
    } -result {{all {} {} {} {}} all {0 1 {}} {1 1 {}}}

test mute-back-round-trips-through-the-store \
    {the back this device puts is the one another device applies: the entry read back from the store gives the room the same lapse} \
    {*}$mute_env -body {
        set room room@conf.example.com?join
        $::_client notify set -chat $room -muted 0
        tacky chats mute -acc $acc -jid $room -until 3600
        set value [mute_entry $room]
        # A fresh start of the policy, as on another device, then the entry.
        $::_client notify SetBack $room ""
        $::_client notify set -chat $room -muted 1 -mentions 1 -until ""
        mute_remote_entry $room $value
        set back [$::_client notify Back $room]
        mute_lapse $room
        list [string match {*"back":"all"*} $value] $back [mute_policy $room]
    } -result {1 all {0 1 {}}}

test mute-silenced-room-stays-silenced-after-a-timed-mute \
    {a room silenced for good, then muted for a time, comes back silenced when that mute lapses, not on mentions only} \
    {*}$mute_env -body {
        set room room@conf.example.com?join
        tacky chats mute -acc $acc -jid $room
        tacky chats mute -acc $acc -jid $room -until 3600
        set back [$::_client notify Back $room]
        mute_lapse $room
        list $back [mute_policy $room] [dict get [$::_client notify ownLevel $room] level]
    } -result {none {1 0 {}} none}

test mute-an-older-devices-republish-keeps-our-back \
    {an entry without back (the old list's rule: an older device left it off) the same as ours but for back keeps the back here; an entry that changed the mute takes the default} \
    {*}$mute_env -body {
        set room room@conf.example.com?join
        set other other@conf.example.com?join
        $::_client notify set -chat $room -muted 0
        $::_client notify set -chat $other -muted 0
        tacky chats mute -acc $acc -jid $room -until 3600
        tacky chats mute -acc $acc -jid $other -until 3600
        set until [lindex [mute_policy $room] 2]
        set untilOther [lindex [mute_policy $other] 2]
        mute_remote [list [list $room 1 0 $until] [list $other 1 1 $untilOther] \
            [list alice@example.com 1 1 never]]
        list [$::_client notify Back $room] [$::_client notify Back $other]
    } -result {all {}}

# -- unmute goes back to the level before the mute (issue #142) ----------------

proc mute_level {jid} {
    set p [$::_client notify get -chat $jid]
    list [dict get {{0 0} all {0 1} quiet {1 1} mentions {1 0} none} [list [dict get $p muted] \
        [expr {[dict get $p [expr {[dict get $p muted] ? "mentions" : "quiet"}]] ? 1 : 0}]]] [dict get $p until]
}

test mute-unmute-room-goes-back-to-its-level \
    {chats unmute puts a room back to the level it had before the mute, one for good or with an end alike (issue #142): every message, quiet, mentions only or silenced; the entry of the running mute carries it as "before", the one after does not} \
    {*}$mute_env -body {
        set out {}
        foreach {name set} {
            all {-muted 0} quiet {-muted 0 -quiet 1} mentions {-muted 1 -mentions 1} none {-muted 1 -mentions 0}
        } {
            foreach until {never 600} {
                set room $name$until@conf.example.com?join
                $::_client notify set -chat $room {*}$set
                tacky chats mute -acc $acc -jid $room -until $until
                set during [lindex [mute_level $room] 0]
                set told [string match *\"before\":\"$name\"* [mute_entry $room]]
                tacky chats unmute -acc $acc -jid $room
                lappend out [list $during $told {*}[mute_level $room] \
                    [string match *before* [mute_entry $room]]]
            }
        }
        join $out \n
    } -result [join {
        {none 1 all {} 0} {none 1 all {} 0} {none 1 quiet {} 0} {none 1 quiet {} 0}
        {none 1 mentions {} 0} {none 1 mentions {} 0} {none 1 none {} 0} {none 1 none {} 0}
    } \n]

test mute-unmute-twice-keeps-the-level \
    {a second unmute of a room, or one of a room never muted, leaves a room on every message there} \
    {*}$mute_env -body {
        set room room@conf.example.com?join
        $::_client notify set -chat $room -muted 0
        tacky chats unmute -acc $acc -jid $room
        set never [mute_level $room]
        tacky chats mute -acc $acc -jid $room
        tacky chats unmute -acc $acc -jid $room
        tacky chats unmute -acc $acc -jid $room
        list $never [mute_level $room]
    } -result {{all {}} {all {}}}

test mute-unmute-after-a-mute-over-a-mute \
    {a mute over a mute keeps the level from before the first: a room on every message muted for good and then for a time goes back to every message at the unmute, before the timed mute lapses (to the mute for good, as ever) and after} \
    {*}$mute_env -body {
        set out {}
        foreach lapse {0 1} {
            set room room$lapse@conf.example.com?join
            $::_client notify set -chat $room -muted 0
            tacky chats mute -acc $acc -jid $room
            tacky chats mute -acc $acc -jid $room -until 600
            if {$lapse} { mute_lapse $room }
            lappend out [lindex [mute_level $room] 0]
            tacky chats unmute -acc $acc -jid $room
            lappend out [mute_level $room]
        }
        set out
    } -result {none {all {}} none {all {}}}

test mute-unmute-with-no-earlier-level-is-the-default \
    {a room muted for good by an older device, whose entry carries no "before", goes to its default at the unmute; one it muted for a time to the "back" it wrote, unless that is none; a level that is none of ours is dropped} \
    {*}$mute_env -body {
        set until [clock format [expr {[clock seconds] + 3600}] -format "%Y-%m-%dT%H:%M:%SZ" -gmt 1]
        mute_remote_entry a@conf.example.com?join [mute_json 1 0 never]
        mute_remote_entry b@conf.example.com?join [mute_json 1 0 $until {back all}]
        mute_remote_entry c@conf.example.com?join [mute_json 1 0 $until {back none}]
        mute_remote_entry d@conf.example.com?join [mute_json 1 0 never {before loud}]
        lmap r {a b c d} {
            tacky chats unmute -acc $acc -jid $r@conf.example.com?join
            lindex [mute_level $r@conf.example.com?join] 0
        }
    } -result {mentions all mentions mentions}

test mute-unmute-level-holds-on-another-device \
    {the level before the mute goes with the synced entry: the entry one device puts, read by another that never knew the level, brings it back at that one's unmute, over a restart too} \
    {*}$mute_env -body {
        set room room@conf.example.com?join
        $::_client notify set -chat $room -muted 0
        tacky chats mute -acc $acc -jid $room
        set value [mute_entry $room]
        # The policy forgotten, as on another device, then the entry.
        $::_client notify set -chat $room -muted 1 -mentions 1 -until ""
        set forgotten [$::_client notify Before $room]
        mute_remote_entry $room $value
        set held [$::_client notify Before $room]
        # A start: the mirror is what is loaded.
        $::_client notify SetBefore $room ""
        $::_client chatsync Load
        # An older device's entry of the same mute has none: ours stays.
        mute_remote_entry $room [mute_json 1 0 never]
        tacky chats unmute -acc $acc -jid $room
        list $forgotten $held [mute_level $room]
    } -result {{} all {all {}}}

# -- quiet (since 1.3.0, libtacky#57) ------------------------------------------

test mute-quiet-round-trips-through-the-store \
    {a quiet chat's entry says "quiet":true, an unmuted one's "quiet":false, a muted one's none; a remote entry's quiet is applied, never on a muted chat, and not written back} \
    {*}$mute_env -body {
        tacky notify set -acc $acc -chat alice@example.com -quiet 1
        tacky notify set -acc $acc -chat bob@example.com -muted 0
        tacky chats mute -acc $acc -jid carol@example.com
        set out [lmap c {alice@example.com bob@example.com carol@example.com} {
            set v [::tacky::core::json::parse [mute_entry $c]]
            list $c [dict getdef $v quiet ""]
        }]
        mute_remote_entry dave@example.com [mute_json 0 1 "" {quiet 1}]
        mute_remote_entry erin@example.com [mute_json 1 1 "" {quiet 1}]
        list $out [dict get [$::_client notify get -chat dave@example.com] quiet] \
            [dict get [$::_client notify get -chat erin@example.com] quiet] \
            [dict get [[mute_tier] own_get mute/dave@example.com] dev]
    } -result {{{alice@example.com true} {bob@example.com false} {carol@example.com {}}} 1 0 9}

test mute-an-older-devices-republish-keeps-our-quiet \
    {an entry without quiet (the old list's rule: a device older than 1.3.0 left it off) the same as ours but for it keeps the quiet here; an entry that changed the policy does not} \
    {*}$mute_env -body {
        tacky notify set -acc $acc -chat alice@example.com -quiet 1
        tacky notify set -acc $acc -chat bob@example.com -quiet 1
        mute_remote [list [list alice@example.com 0 1 ""] [list bob@example.com 0 0 ""]]
        list [dict get [$::_client notify get -chat alice@example.com] quiet] \
            [dict get [$::_client notify get -chat bob@example.com] quiet]
    } -result {1 0}

# -- the store refusing, and a room's bookmark ---------------------------------

test mute-a-full-store-keeps-the-mute-here \
    {a mute the store refuses (its bucket full: TACKY SYNC FULL) stays on this device, mirrored and alerting as muted, and is logged; nothing raises} \
    {*}$mute_env -body {
        set T [mute_tier]
        set bid [::tacky_sync::BidOf tacky mute/bob@example.com]
        # The bucket filled until not even a short entry fits.
        set i 0
        foreach size {16000 1000 100 10} {
            while 1 {
                while {[::tacky_sync::BidOf tacky x/k[incr i]] ne $bid} {}
                if {[catch {$T own_set x/k$i [string repeat y $size]}]} break
            }
        }
        set ::mute_log {}
        set saved [list [jlog cget -logproc] [jlog cget -defaultlevel]]
        jlog configure -logproc {apply {{r} { lappend ::mute_log [dict get $r -text] }}} -defaultlevel debug
        try {
            set code [catch {tacky chats mute -acc $acc -jid bob@example.com}]
        } finally {
            jlog configure -logproc [lindex $saved 0] -defaultlevel [lindex $saved 1]
        }
        list $code [mute_policy bob@example.com] [mute_entry bob@example.com] \
            [dict get [$::_client setting get -key chatsync_mutes] bob@example.com] \
            [llength [lsearch -all -glob $::mute_log "chatsync: the mute of bob@example.com stays on this device, not synced: *"]]
    } -result {0 {1 1 never} {} {muted 1 mentions 1 until never unset before} 1}

# A room's XEP-0492 setting stays the bookmark's (bookmarks.tcl), beside
# the store's entry: neither writes the other; a policy set for the room
# comes first (notify ShouldNotify), and a room with none follows the
# bookmark, as with the old list.
test mute-a-rooms-store-entry-and-its-bookmark-setting-do-not-fight \
    {a room's bookmark <notify/> is written and read as before; a store entry for the room comes before it and leaves it as it is, a mute here writes no <notify/>, and once the entry is a tombstone the bookmark governs again} \
    {*}$mute_env -body {
        set room room@conf.example.com
        $::_client bookmarks Put [dict create jid $room name Room autojoin 0 nick "" password "" extensions_xml ""]
        $::_client bookmarks set_notification -jid $room -value always
        set before [list [$::_client bookmarks get_notification -jid $room] [mute_policy $room?join] \
            [$::_client chatsync hasPolicy $room?join]]
        mute_remote {{room@conf.example.com?join 1 0 never}}
        set entry [list [mute_policy $room?join] [$::_client bookmarks get_notification -jid $room]]
        $::_client conn clear
        tacky chats mute -acc $acc -jid $room?join -until 3600
        set written 0
        foreach st [$::_client conn get_written] {
            if {[xsearch $st pubsub publish -get @node] eq "urn:xmpp:bookmarks:1"} { incr written }
        }
        mute_remote_entry $room?join ""
        list $before $entry $written [$::_client bookmarks get_notification -jid $room] [mute_policy $room?join]
    } -result {{always {0 1 {}} 0} {{1 0 never} always} 0 always {0 1 {}}}


# -- a chat with no level of its own (issues #148, #149, #151) -------------------

# A room with a bookmark whose XEP-0492 setting is $value ("" for none), and
# a message, so it has a row. $xml: other children of <notify/>.
proc mute_bookmark {room value {xml ""}} {
    set ext [::tacky::core::xml::parse "<extensions xmlns='urn:xmpp:bookmarks:1'><notify\
        xmlns='urn:xmpp:notification-settings:1'>[expr {$value ne "" ? "<$value/>" : ""}]$xml</notify></extensions>"]
    $::_client bookmarks Put [dict create jid $room name Room autojoin 0 nick "" password "" extensions $ext]
}

# The bookmark changed by another client, as the account's PEP tells it.
proc mute_bookmark_event {room value} {
    $::_client conn feed [j message -from $::acc -type headline {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node urn:xmpp:bookmarks:1 {
                j item -id $room {
                    j conference -ns urn:xmpp:bookmarks:1 -name Room {
                        j extensions {
                            j notify -ns urn:xmpp:notification-settings:1 {
                                if {$value ne ""} { j $value }
                            }
                        }
                    }
                }
            }
        }
    }]
}

# What the host hears from here on: {settings JID muted mentions quiet until}
# and {item JID notify quiet until}, in order. What waits for the event loop
# (a message's own <Item>) comes before; a second call only empties it.
proc mute_listen {} {
    update
    set ::heard {}
    if {[info exists ::mute_listens] && $::mute_listens eq [tacky_backend]} return
    set ::mute_listens [tacky_backend]
    tacky listen notify <Settings> {apply {{ev} {
        lappend ::heard [list settings [dict get $ev -jid] {*}[lmap k {-muted -mentions -quiet -until} { dict get $ev $k }]]
    }}}
    tacky listen chatlist <Item> {apply {{ev} {
        set i [dict get $ev -item]
        lappend ::heard [list item [dict get $ev -jid] {*}[lmap k {notify quiet muted_until} { dict get $i $k }]]
    }}}
}

# The same as `get` and the row say it now: what one change must have told.
proc mute_now {jid} {
    set p [$::_client notify get -chat $jid]
    set row [lindex [lmap e [$::_client chatlist get] { if {[dict get $e jid] ne $jid} continue; set e }] 0]
    list [list item $jid {*}[lmap k {notify quiet muted_until} { dict get $row $k }]] \
        [list settings $jid {*}[lmap k {muted mentions quiet until} { dict get $p $k }]]
}

proc mute_source {jid} {
    set p [$::_client notify get -chat $jid]
    list [lindex [mute_level $jid] 0] [dict get $p source] [dict get $p bookmark_newer]
}

test mute-the-first-level-of-a-room-is-in-its-item \
    {a call that gives a room following its bookmark its first own level (issue #148) tells one <Item> and one <Settings>, both of the level that holds, whatever the bookmark said} \
    {*}$mute_env -body {
        set out {}
        set n 0
        foreach value {always on-mention never ""} {
            foreach call {
                {chats mute -until never} {chats mute -until 3600 -mentions 1} {chats mute -until 0}
                {notify set -muted 0 -quiet 1} {notify set -muted 1 -mentions 0} {chats unmute}
            } {
                set room r[incr n]@conf.example.com
                mute_bookmark $room $value
                mute_listen
                set args [lrange $call 2 end]
                if {[lindex $call 0] eq "chats"} {
                    $::_client chats [lindex $call 1] -jid $room?join {*}$args
                } else {
                    $::_client notify set -chat $room?join {*}$args
                }
                set want [mute_now $room?join]
                # An unmute that changes nothing tells nothing.
                if {$::heard ne {} && [lsort $::heard] ne [lsort $want]
                        || $::heard eq {} && $call ne "chats unmute"} {
                    lappend out [list $value $call $::heard $want]
                }
            }
        }
        list $n $out
    } -result {24 {}}

test mute-until-now-ends-the-mute-and-says-so \
    {chats mute -until 0 ends a timed mute (issue #151): one <Settings> with the policy that holds after it, not a mute ending now, the same as the call's answer; a room of its own level is back on it and so its entry says, one that followed its bookmark follows it again, a 1:1 chat is unmuted} \
    {*}$mute_env -body {
        set out {}
        foreach room {own mark} { mute_bookmark $room@conf.example.com always }
        $::_client notify set -chat own@conf.example.com?join -muted 0 -quiet 1
        foreach jid {own@conf.example.com?join mark@conf.example.com?join bob@example.com} {
            $::_client chats mute -jid $jid -until 3600
            set ::settings {}
            set p [$::_client chats mute -jid $jid -until 0]
            lappend out [list $::settings [lmap k {muted mentions until source} { dict get $p $k }] \
                [string map {{,"bookmark":[["always"]]} {}} [mute_entry $jid]]]
        }
        join $out \n
    } -result [join {
        {{{own@conf.example.com?join 0 1 {}}} {0 1 {} own} {{"muted":false,"mentions":true,"quiet":true}}}
        {{{mark@conf.example.com?join 0 1 {}}} {0 1 {} bookmark} deleted}
        {{{bob@example.com 0 1 {}}} {0 1 {} default} deleted}
    } \n]

test mute-that-ends-by-itself-is-told-once \
    {a mute's end is told when it comes (issue #151): one <Settings> and one <Item> a chat, of the policy that holds from then on, with nobody asking; a read just at the end does not double it; the mute's entry of a chat that had no level becomes a tombstone stamped just past it} \
    {*}$mute_env -body {
        tacky::clock freeze
        set own own@conf.example.com?join
        set mark mark@conf.example.com?join
        foreach room {own mark} { mute_bookmark $room@conf.example.com always }
        mute_incoming bob@example.com hi
        $::_client notify set -chat $own -muted 1 -mentions 1
        foreach jid [list $own $mark bob@example.com] { $::_client chats mute -jid $jid -until 60 }
        set ts [dict get [[mute_tier] own_get mute/$mark] ts]
        mute_listen
        tacky::clock advance 59000
        set before $::heard
        # A read at the end, before the timer.
        tacky::clock shift 1000
        $::_client notify get -chat $mark
        set read $::heard
        tacky::clock advance 0
        tacky::clock advance 86400000
        set want {}
        foreach jid [list $own $mark bob@example.com] { lappend want {*}[mute_now $jid] }
        list $before $read [expr {[lsort $::heard] eq [lsort $want]}] \
            [mute_level $own] [mute_source $mark] [mute_source bob@example.com] \
            [mute_entry $mark] [expr {[dict get [[mute_tier] own_get mute/$mark] ts] - $ts}] \
            [mute_entry bob@example.com]
    } -result {{} {} 1 {mentions {}} {all bookmark 0} {all default 0} deleted 1 deleted}

test mute-of-a-chat-with-no-level-leaves-none \
    {a mute of a chat with no level of its own leaves none behind (issue #149), whether it ends by itself, by -until 0 or by chats unmute, one for good too: the room follows its bookmark as it changes, on the account's other devices as well (a tombstone); a second unmute changes nothing; a chat with a level gets that back and keeps it} \
    {*}$mute_env -body {
        set out {}
        foreach own {0 1} {
            foreach how {lapse until-0 unmute unmute-for-good} {
                set jid $how$own@conf.example.com
                mute_bookmark $jid always
                if {$own} { $::_client notify set -chat $jid?join -muted 0 -quiet 1 }
                $::_client chats mute -jid $jid?join -until [expr {$how eq "unmute-for-good" ? "never" : 60}]
                switch -- $how {
                    lapse { mute_lapse $jid?join; mute_level $jid?join }
                    until-0 { $::_client chats mute -jid $jid?join -until 0 }
                    default {
                        $::_client chats unmute -jid $jid?join
                        $::_client chats unmute -jid $jid?join
                    }
                }
                set line [list $how $own [mute_source $jid?join]]
                mute_bookmark_event $jid never
                lappend line [mute_source $jid?join]
                lappend out $line
            }
        }
        join $out \n
    } -result [join {
        {lapse 0 {all bookmark 0} {none bookmark 0}}
        {until-0 0 {all bookmark 0} {none bookmark 0}}
        {unmute 0 {all bookmark 0} {none bookmark 0}}
        {unmute-for-good 0 {all bookmark 0} {none bookmark 0}}
        {lapse 1 {quiet own 0} {quiet own 1}}
        {until-0 1 {quiet own 0} {quiet own 1}}
        {unmute 1 {quiet own 0} {quiet own 1}}
        {unmute-for-good 1 {quiet own 0} {quiet own 1}}
    } \n]

test mute-timed-over-one-for-good-of-a-room-with-no-level \
    {a room with no level muted for good, then for a time: the end of the second leaves the mute for good, an unmute after it no level at all, also over a restart and where the bookmark silenced the room already; a timed mute there ends in no level, not in a mute} \
    {*}$mute_env -body {
        set out {}
        foreach value {always never} {
            set room $value@conf.example.com
            mute_bookmark $room $value
            $::_client chats mute -jid $room?join
            $::_client chats mute -jid $room?join -until 60
            mute_lapse $room?join
            lappend out [mute_source $room?join]
            $::_client chatsync Load
            lappend out [mute_source $room?join]
            $::_client chats unmute -jid $room?join
            lappend out [mute_source $room?join]
            $::_client chats mute -jid $room?join -until 60
            mute_lapse $room?join
            lappend out [mute_source $room?join]
        }
        set out
    } -result {{none own 0} {none own 0} {all bookmark 0} {all bookmark 0} {none own 0} {none own 0} {none bookmark 0} {none bookmark 0}}

test mute-a-quiet-chat-is-quiet-again \
    {a quiet 1:1 chat muted for a time or for good is quiet again after it, and over a restart in between} \
    {*}$mute_env -body {
        set out {}
        foreach how {lapse until-0 unmute} {
            set jid $how@example.com
            $::_client notify set -chat $jid -muted 0 -quiet 1
            $::_client chats mute -jid $jid -until [expr {$how eq "unmute" ? "never" : 60}]
            $::_client chatsync Load
            lappend out [dict get [$::_client notify get -chat $jid] quiet]
            switch -- $how {
                lapse { mute_lapse $jid }
                until-0 { $::_client chats mute -jid $jid -until 0 }
                unmute { $::_client chats unmute -jid $jid }
            }
            set p [$::_client notify get -chat $jid]
            lappend out [list [dict get $p muted] [dict get $p quiet] [dict get $p source]]
        }
        set out
    } -result {0 {0 1 own} 0 {0 1 own} 0 {0 1 own}}

test mute-that-ended-while-the-device-was-off \
    {a mute that ended while this device was off (a start with the mirror and the store's entry as they were) is over at the start: no level for the chat that had none, a tombstone stamped past the entry, so a level chosen on another device after the mute, which this one hears of later, is newer} \
    {*}$mute_env -body {
        tacky::clock freeze
        set room room@conf.example.com
        mute_bookmark $room always
        $::_client chats mute -jid $room?join -until 60
        set entry [[mute_tier] own_get mute/$room?join]
        # A minute after it, unheard here, another device puts the room quiet.
        set other [expr {[tacky::clock microseconds] + 61000000}]
        tacky::clock shift 3600000
        $::_client chatsync Load
        set started [list [mute_source $room?join] [mute_entry $room?join] \
            [expr {[dict get [[mute_tier] own_get mute/$room?join] ts] < $other}]]
        set T [mute_tier]
        $T put tacky mute/$room?join [mute_json 0 1 "" {quiet 1}] $other 9 0
        $T Notify mute/$room?join [$T raw tacky mute/$room?join] 1
        list $started [mute_source $room?join]
    } -result {{{all bookmark 0} deleted 1} {quiet own 0}}

test mute-an-ended-mute-leaves-another-devices-newer-entry \
    {a mute ends here just as the store holds a newer entry of the chat (put by another device): only the ended mute's own entry is deleted} \
    {*}$mute_env -body {
        set room room@conf.example.com?join
        $::_client chats mute -jid $room -until 60
        [mute_tier] own_set mute/$room [mute_json 1 0 never]
        mute_lapse $room
        list [mute_level $room] [mute_entry $room]
    } -result [list {mentions {}} [mute_json 1 0 never]]

test mute-remote-entries-of-a-chat-with-no-level \
    {another device's mute of a chat with no level ends here in none, by itself or by an unmute here; one that had ended before it came is told once, as no mute; an entry that says no more than an older device writes ends in a level, as before; one of another unset is dropped} \
    {*}$mute_env -body {
        set past [clock format [expr {[clock seconds] - 5}] -format "%Y-%m-%dT%H:%M:%SZ" -gmt 1]
        set until [clock format [expr {[clock seconds] + 60}] -format "%Y-%m-%dT%H:%M:%SZ" -gmt 1]
        foreach room {a b c d e} { mute_bookmark $room@conf.example.com always }
        set entry {{jid until none} {
            mute_remote_entry $jid@conf.example.com?join "[string range [mute_json 1 0 $until {back all before all}] 0 end-1]$none\}"
        }}
        apply $entry a $until {,"unset":"back"}
        apply $entry b $until {,"unset":"back"}
        mute_listen
        apply $entry c $past {,"unset":"back"}
        set told [list $::heard [mute_entry c@conf.example.com?join]]
        apply $entry d $until ""
        apply $entry e $until {,"unset":"all"}
        foreach room {a d e} { mute_lapse $room@conf.example.com?join }
        $::_client chats unmute -jid b@conf.example.com?join
        list $told [lmap room {a b d e} { mute_source $room@conf.example.com?join }]
    } -result {{{{item c@conf.example.com?join all 0 {}} {settings c@conf.example.com?join 0 1 0 {}}} deleted} {{all bookmark 0} {all bookmark 0} {all own 0} {all own 0}}}

test mute-notify-forget \
    {notify forget takes the chat's own level away, with a mute's end and quiet (issue #149): the room follows its bookmark, a chat with none its default; one <Item>, one <Settings>, a tombstone, the policy as the answer; nothing is told for a chat with no level, nor when another device's tombstone comes for it} \
    {*}$mute_env -body {
        set room room@conf.example.com
        mute_bookmark $room on-mention
        mute_incoming bob@example.com hi
        set out {}
        foreach {jid set} [list $room?join {-muted 0 -quiet 1} bob@example.com {-muted 0 -quiet 1}] {
            $::_client notify set -chat $jid {*}$set
            $::_client chats mute -jid $jid -until 3600
            mute_listen
            set p [tacky notify forget -acc $acc -chat $jid]
            lappend out [expr {[lsort $::heard] eq [lsort [mute_now $jid]]}] \
                [expr {$p eq [$::_client notify get -chat $jid]}] [mute_source $jid] [mute_entry $jid] \
                [lmap k {notify_until notify_quiet notify_back notify_before} { $::_client setting get -key $k }]
            set ::heard {}
            tacky notify forget -acc $acc -chat $jid
            mute_remote_entry $jid ""
            lappend out $::heard
        }
        set out
    } -result {1 1 {mentions bookmark 0} deleted {{} {} {} {}} {} 1 1 {all default 0} deleted {{} {} {} {}} {}}

test mute-bookmark-newer-tells-which-came-last \
    {notify get's bookmark_newer (issue #149): 1 when the bookmark says something else than when the level was chosen, whichever of the two this device hears first; not for a change taken back, a setting for other clients, a bookmark that is gone, or an entry that does not say what the bookmark was; a mute for a time leaves it as it was, a level chosen again ends it} \
    {*}$mute_env -body {
        set room room@conf.example.com
        set jid $room?join
        set out {}
        mute_bookmark $room on-mention "<never identity-category='client' identity-type='phone'/>"
        $::_client notify set -chat $jid -muted 0 -quiet 1
        set entry [mute_entry $jid]
        lappend out here [lindex [mute_source $jid] 2]
        mute_bookmark $room on-mention "<always identity-category='client' identity-type='phone'/>"
        lappend out other-client [lindex [mute_source $jid] 2]
        mute_bookmark_event $room always
        lappend out changed [lindex [mute_source $jid] 2]
        $::_client chats mute -jid $jid -until 60
        lappend out muted [lindex [mute_source $jid] 2]
        mute_lapse $jid
        lappend out lapsed [lindex [mute_source $jid] 2]
        $::_client notify set -chat $jid -muted 0
        lappend out chosen-again [lindex [mute_source $jid] 2]
        # Another device's entry, chosen before the bookmark changed.
        mute_remote_entry $jid $entry
        lappend out remote-older [lindex [mute_source $jid] 2]
        mute_bookmark_event $room on-mention
        lappend out taken-back [lindex [mute_source $jid] 2]
        # The entry first, the bookmark after it, and one chosen after.
        mute_remote_entry $jid [string map {on-mention always} $entry]
        lappend out entry-first [lindex [mute_source $jid] 2]
        mute_bookmark_event $room always
        lappend out bookmark-too [lindex [mute_source $jid] 2]
        mute_remote_entry $jid [mute_json 0 1 "" {quiet 1}]
        mute_bookmark_event $room never
        lappend out not-said [lindex [mute_source $jid] 2]
        mute_remote_entry $jid $entry
        $::_client bookmarks Delete $room
        lappend out gone [lindex [mute_source $jid] 2]
        list $entry $out
    } -result {{{"muted":false,"mentions":true,"quiet":true,"bookmark":[["on-mention"],["never","client","phone"]]}} {here 0 other-client 0 changed 1 muted 1 lapsed 1 chosen-again 0 remote-older 1 taken-back 0 entry-first 1 bookmark-too 0 not-said 0 gone 0}}

test mute-bookmark-not-known-is-not-noted \
    {a level chosen before the account's bookmarks were ever read says nothing of the bookmark, one of a room with none once they were says so, and the bookmark added later is newer} \
    {*}$mute_env -body {
        set room room@conf.example.com
        $::_client notify set -chat $room?join -muted 0
        set unread [mute_entry $room?join]
        $::_client bookmarks NoteFiled
        $::_client notify set -chat $room?join -muted 1
        set read [mute_entry $room?join]
        mute_bookmark_event $room always
        list $unread $read [mute_source $room?join]
    } -result {{{"muted":false,"mentions":true,"quiet":false}} {{"muted":true,"mentions":true,"bookmark":[]}} {mentions own 1}}

test mute-a-start-tells-each-level-as-it-is \
    {at a start each chat with a level of its own is told once and as it is, the room's level and not its bookmark's in the <Item> too (issue #148), a mute that ended meanwhile as what it left} \
    {*}$mute_env -body {
        foreach room {kept ended} { mute_bookmark $room@conf.example.com always }
        $::_client chats mute -jid kept@conf.example.com?join
        $::_client chats mute -jid ended@conf.example.com?join -until 60
        tacky::clock shift 3600000
        mute_listen
        # As the client is built: chatsync answers nothing until it is made.
        set real [$::_client info vars chatsync]
        set saved [set $real]
        set $real ""
        $saved Load
        set $real $saved
        set built $::heard
        update
        list $built [expr {[lsort $::heard] eq [lsort [concat [mute_now kept@conf.example.com?join] \
            [mute_now ended@conf.example.com?join]]]}] [mute_source kept@conf.example.com?join] \
            [mute_source ended@conf.example.com?join]
    } -result {{} 1 {none own 0} {all bookmark 0}}
