# Tests for the mute policy synced over PEP (chatsync.tcl + notify.tcl):
# the verbs, the expiry, the published list, a remote list
# applied without republishing, the chat-list row fields.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@example.com
set NS_MUTE urn:tacky:mute:0

set mute_env [tacky_env -mock conn -account $acc -extra-setup {
    set ::settings {}
    tacky listen notify <Settings> {apply {{ev} {
        lappend ::settings [list [dict get $ev -jid] [dict get $ev -muted] \
            [dict get $ev -mentions] [dict get $ev -until]]
    }}}
}]

# The publish IQs written for the mute node, newest last.
proc mute_publishes {} {
    set out {}
    foreach st [$::_client conn get_written] {
        if {[xsearch $st pubsub publish -get @node] eq $::NS_MUTE} { lappend out $st }
    }
    return $out
}

# {jid muted mentions until} per <chat/> of the newest published list.
proc mute_published_list {} {
    set st [lindex [mute_publishes] end]
    if {$st eq ""} { return {} }
    set out {}
    xsearch $st pubsub publish item chats chat -script c {
        lappend out [list [xsearch $c -get @jid] [xsearch $c -get @muted] \
            [xsearch $c -get @mentions] [xsearch $c -get @until]]
    }
    return [lsort $out]
}

# A PEP event from our own account carrying a mute list.
proc mute_remote {chats} {
    $::_client conn feed [j message -from $::acc -type headline {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node $::NS_MUTE {
                j item -id current {
                    j chats -ns $::NS_MUTE {
                        foreach c $chats {
                            lassign $c jid muted mentions until
                            if {$until eq ""} {
                                j chat -jid $jid -muted $muted -mentions $mentions
                            } else {
                                j chat -jid $jid -muted $muted -mentions $mentions -until $until
                            }
                        }
                    }
                }
            }
        }
    }]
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

test mute-verb-mutes-and-publishes {chats mute mutes the chat forever and publishes the list} \
    {*}$mute_env -body {
        $::_client conn clear
        tacky chats mute -acc $acc -jid alice@example.com
        list [mute_policy alice@example.com] [mute_published_list] \
            [llength [mute_publishes]]
    } -result {{1 1 never} {{alice@example.com 1 1 never}} 1}

# The `chats` verbs hand their work to chatsync's; a host's token is answered
# by one of them, not by both.
test mute-chats-verbs-answer-once {chats mute, unmute, draft, drafts and pinned_messages, handing their work to chatsync's, each answer a token once} \
    {*}$mute_env -body {
        set out {}
        foreach call {{mute -jid alice@example.com} {unmute -jid alice@example.com}
                {draft -jid alice@example.com -text hi} drafts {pinned_messages -jid alice@example.com}} {
            set ::replies {}
            tacky_call [tacky_backend] chats {*}$call -acc $acc \
                -command {apply {{r} { lappend ::replies result }}} \
                -onerror {apply {{m} { lappend ::replies [list error $m] }}}
            lappend out $::replies
        }
        set out
    } -result {result result result result result}

test mute-publish-options-are-private {the list is published XEP-0223 style: whitelist, persisted} \
    {*}$mute_env -body {
        $::_client conn clear
        tacky chats mute -acc $acc -jid alice@example.com
        set st [lindex [mute_publishes] end]
        set fields {}
        xsearch $st pubsub publish-options x field -script f {
            lappend fields [xsearch $f -get @var] [xsearch $f value -get body]
        }
        list [dict get $fields pubsub#access_model] [dict get $fields pubsub#persist_items] \
            [xsearch $st pubsub publish item -get @id]
    } -result {whitelist true current}

test mute-until-seconds {-until N mutes for N seconds from now, published as RFC 3339} \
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

test mute-expired-is-published-as-the-default \
    {the next publish after a mute lapsed says what the lapse made of the chat (a room muted with mentions, a 1:1 chat unmuted), not the mute with its end cut off, which another device would read as a mute for good; the mirror follows} \
    {*}$mute_env -body {
        set room room@conf.example.com?join
        set gone [expr {[clock seconds] - 5}]
        $::_client notify set -chat $room -muted 1 -mentions 0 -until $gone
        $::_client notify set -chat bob@example.com -muted 1 -until $gone
        $::_client conn clear
        tacky chats mute -acc $acc -jid alice@example.com
        list [mute_published_list] \
            [dict get [$::_client setting get -key chatsync_mutes] $room] \
            [dict get [$::_client setting get -key chatsync_mutes] bob@example.com]
    } -result {{{alice@example.com 1 1 never} {bob@example.com 0 1 {}} {room@conf.example.com?join 1 1 {}}} {muted 1 mentions 1 until {}} {muted 0 mentions 1 until {}}}

test mute-unmute {chats unmute clears the mute and republishes the list with it off} \
    {*}$mute_env -body {
        tacky chats mute -acc $acc -jid alice@example.com
        $::_client conn clear
        tacky chats unmute -acc $acc -jid alice@example.com
        list [mute_policy alice@example.com] [mute_published_list]
    } -result {{0 1 {}} {{alice@example.com 0 1 {}}}}

test mute-unmute-room-is-mentions-only \
    {chats unmute on a room lands on the room's default, muted with mentions through, and publishes it so; a room on every message is set with notify set -muted 0 and keeps it} \
    {*}$mute_env -body {
        set room room@conf.example.com?join
        tacky chats mute -acc $acc -jid $room
        $::_client conn clear
        tacky chats unmute -acc $acc -jid $room
        set after [mute_policy $room]
        set list [mute_published_list]
        $::_client notify set -chat $room -muted 0
        list $after $list [mute_policy $room]
    } -result {{1 1 {}} {{room@conf.example.com?join 1 1 {}}} {0 1 {}}}

test mute-room-is-quiet \
    {chats mute on a room turns its mentions off too, so the room is muted outright (notify ownLevel none) and published so; chats unmute puts it back on mentions only} \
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
    } -result {muted 1 mentions 1 until never}

test mute-remote-list-applied-without-republish \
    {a list from another device is applied and not published back} \
    {*}$mute_env -body {
        $::_client conn clear
        mute_remote {{bob@example.com 1 0 never} {room@conf.example.com?join 0 1 ""}}
        list [mute_policy bob@example.com] [mute_policy room@conf.example.com?join] \
            [llength [mute_publishes]]
    } -result {{1 0 never} {0 1 {}} 0}

test mute-remote-list-drops-the-unlisted \
    {a chat this device muted that the remote list no longer carries returns to its default} \
    {*}$mute_env -body {
        tacky chats mute -acc $acc -jid alice@example.com
        tacky chats unmute -acc $acc -jid room@conf.example.com?join
        mute_remote {{bob@example.com 1 1 never}}
        list [mute_policy alice@example.com] [mute_policy room@conf.example.com?join] \
            [mute_policy bob@example.com]
    } -result {{0 1 {}} {1 1 {}} {1 1 never}}

test mute-remote-entry-that-is-no-chat-jid-is-dropped \
    {a listed chat whose jid is no chat JID takes no policy (the list goes on to the push server); the rest is applied} \
    {*}$mute_env -body {
        mute_remote {{"@@not a jid" 1 0 never} {"" 1 0 never} {bob@example.com 1 0 never} {room@conf.example.com?join 0 1 ""}}
        list [$::_client chatsync hasPolicy "@@not a jid"] [$::_client chatsync hasPolicy ""] \
            [lsort [$::_client chatsync policyChats]] [mute_policy bob@example.com]
    } -result {0 0 {bob@example.com room@conf.example.com?join} {1 0 never}}

test mute-remote-until-in-the-past-is-unmuted {a remote mute already expired reads unmuted} \
    {*}$mute_env -body {
        mute_remote {{bob@example.com 1 1 2001-01-01T00:00:00Z}}
        mute_policy bob@example.com
    } -result {0 1 {}}

test mute-ready-reads-the-node {connecting reads the mute node once} \
    {*}$mute_env -body {
        $::_client conn clear
        $::_client conn configure -bound-jid $acc/laptop
        $::_client conn fire_ready 0
        update
        set nodes {}
        foreach st [$::_client conn get_written] {
            set n [xsearch $st pubsub items -get @node]
            if {$n ne ""} { lappend nodes $n }
        }
        expr {$::NS_MUTE in $nodes}
    } -result 1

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


test mute-node-purge-returns-every-chat-to-its-default \
    {a purge of the mute node from our own account unmutes a muted 1:1 chat and republishes nothing} \
    {*}$mute_env -body {
        tacky chats mute -acc $acc -jid bob@example.com
        $::_client conn clear
        $::_client conn feed [j message -from $::acc -type headline {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j purge -node $::NS_MUTE
            }
        }]
        list [dict get [tacky notify get -acc $acc -chat bob@example.com] muted] \
            [llength [mute_publishes]] [$::_client chatsync hasPolicy bob@example.com]
    } -result {0 0 0}
