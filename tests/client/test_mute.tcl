# Tests for the mute policy synced over PEP (chatsync.tcl + notify.tcl):
# the verbs, the expiry, the published list, a remote list
# applied without republishing, the chat-list row fields.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@example.com
set NS_MUTE https://ns.another.im/mute/0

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

# -- a room's mute with its mentions through, and where a timed mute lapses to

# Move the end of $chat's mute into the past, as time passing would.
proc mute_lapse {chat} {
    set all [$::_client setting get -key notify_until]
    dict set all $chat [expr {[clock seconds] - 5}]
    $::_client setting set -key notify_until -value $all
}

# {chat back} per <chat/> of the newest published list that carries back.
proc mute_published_back {} {
    set st [lindex [mute_publishes] end]
    set out {}
    xsearch $st pubsub publish item chats chat -script c {
        if {[xsearch $c -get @back] ne ""} {
            lappend out [list [xsearch $c -get @jid] [xsearch $c -get @back]]
        }
    }
    return $out
}

test mute-room-with-mentions-is-mentions-only-for-the-time \
    {chats mute -mentions 1 on a room keeps its mentions alerting until the end (ownLevel mentions, the chat row's notify mentions) and publishes it so; -mentions 0 silences it (ownLevel none)} \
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
    {a room on every message muted for a time goes back to every message when the mute lapses, not to the room's default; the published list carries back='all' while the mute runs} \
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
    {a remote list's back on a room's timed mute is kept and the room lapses to it; one on a mute with no end, on a 1:1 chat, or of another value is dropped; an entry without it (an older device) lapses to the default} \
    {*}$mute_env -body {
        set until [clock format [expr {[clock seconds] + 3600}] -format "%Y-%m-%dT%H:%M:%SZ" -gmt 1]
        $::_client conn feed [j message -from $::acc -type headline {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node $::NS_MUTE {
                    j item -id current {
                        j chats -ns $::NS_MUTE {
                            j chat -jid a@conf.example.com?join -muted 1 -mentions 0 -until $until -back all
                            j chat -jid b@conf.example.com?join -muted 1 -mentions 0 -until never -back all
                            j chat -jid c@conf.example.com?join -muted 1 -mentions 0 -until $until
                            j chat -jid d@conf.example.com?join -muted 1 -mentions 0 -until $until -back loud
                            j chat -jid alice@example.com -muted 1 -mentions 1 -until $until -back all
                        }
                    }
                }
            }
        }]
        set backs [lmap c {a@conf.example.com?join b@conf.example.com?join c@conf.example.com?join
                           d@conf.example.com?join alice@example.com} { $::_client notify Back $c }]
        set mirror [dict get [$::_client setting get -key chatsync_mutes] a@conf.example.com?join]
        foreach c {a@conf.example.com?join c@conf.example.com?join} { mute_lapse $c }
        list $backs [dict get $mirror back] [mute_policy a@conf.example.com?join] [mute_policy c@conf.example.com?join]
    } -result {{all {} {} {} {}} all {0 1 {}} {1 1 {}}}

test mute-back-round-trips-through-the-published-list \
    {the back this device publishes is the one another device applies: the list read back from the node gives the room the same lapse} \
    {*}$mute_env -body {
        set room room@conf.example.com?join
        $::_client notify set -chat $room -muted 0
        tacky chats mute -acc $acc -jid $room -until 3600
        set chats [lindex [xsearch [lindex [mute_publishes] end] pubsub publish item chats] 0]
        # A fresh start of the policy, as on another device, then the list.
        $::_client notify SetBack $room ""
        $::_client notify set -chat $room -muted 1 -mentions 1 -until ""
        $::_client conn feed [j message -from $::acc -type headline {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node $::NS_MUTE { j item -id current { j #as-is $chats } }
            }
        }]
        set back [$::_client notify Back $room]
        mute_lapse $room
        list $back [mute_policy $room]
    } -result {all {0 1 {}}}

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
    {a list republished by a device that knows no back (its entry for our timed room mute the same but for back) keeps the back here; an entry that changed the mute takes the default} \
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

# -- quiet (since 1.3.0, libtacky#57) ------------------------------------------

test mute-quiet-round-trips-through-the-published-list \
    {a quiet chat goes out as quiet='1', an unmuted one as quiet='0', a muted one without it; a remote list's quiet='1' is applied without republishing} \
    {*}$mute_env -body {
        tacky notify set -acc $acc -chat alice@example.com -quiet 1
        tacky notify set -acc $acc -chat bob@example.com -muted 0
        tacky chats mute -acc $acc -jid carol@example.com
        set st [lindex [mute_publishes] end]
        set out {}
        xsearch $st pubsub publish item chats chat -script c {
            lappend out [list [xsearch $c -get @jid] [xsearch $c -get @quiet]]
        }
        set n [llength [mute_publishes]]
        $::_client conn feed [j message -from $::acc -type headline {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node $::NS_MUTE {
                    j item -id current {
                        j chats -ns $::NS_MUTE {
                            j chat -jid dave@example.com -muted 0 -mentions 1 -quiet 1
                            j chat -jid erin@example.com -muted 1 -mentions 1 -quiet 1
                        }
                    }
                }
            }
        }]
        list [lsort $out] [dict get [$::_client notify get -chat dave@example.com] quiet] \
            [dict get [$::_client notify get -chat erin@example.com] quiet] \
            [expr {[llength [mute_publishes]] - $n}]
    } -result {{{alice@example.com 1} {bob@example.com 0} {carol@example.com {}}} 1 0 0}

test mute-an-older-devices-republish-keeps-our-quiet \
    {a list from a device that knows no quiet (the entry the same but for the attribute) keeps the quiet here; an entry that changed the policy does not} \
    {*}$mute_env -body {
        tacky notify set -acc $acc -chat alice@example.com -quiet 1
        tacky notify set -acc $acc -chat bob@example.com -quiet 1
        mute_remote [list [list alice@example.com 0 1 ""] [list bob@example.com 0 0 ""]]
        list [dict get [$::_client notify get -chat alice@example.com] quiet] \
            [dict get [$::_client notify get -chat bob@example.com] quiet]
    } -result {1 0}
