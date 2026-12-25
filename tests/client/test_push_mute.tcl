# The apush mute lists (push.tcl MuteLists): an apush target's enable
# carries apushMuted and apushMentionsOnly from the account's notification
# policy, and every apush target is enabled again, once, when they change.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@test.example.com

set mute_common [tacky_env -mock conn -account $acc \
    -bound-jid user@test.example.com/res -extra-setup {
    [$::_client cget -owner] setting set -key push_mute_debounce_ms -value 50
}]

# The re-sends are timer-driven (the 50 ms debounce, a mute's end), so the
# tests wait on what they observe -- an enable written -- with
# testwait's generous deadline, never on a fixed window that a loaded
# machine can outrun.
proc mute_await {n what {timeout 10000}} {
    set flag [testwait::Flag]
    ::mute_poll $flag $n
    try {
        testwait::Block $flag $timeout "$n push enables: $what"
    } finally {
        catch {after cancel $::mute_poll_id}
        unset -nocomplain $flag
    }
}

proc mute_poll {flag n} {
    if {[llength [mute_enables]] >= $n} { set $flag 1; return }
    set ::mute_poll_id [after 10 [list ::mute_poll $flag $n]]
}

# "Exactly once": after the awaited enable, a quiet spell ten times the
# debounce in which no further one may come.
proc mute_quiet {{ms 500}} {
    set flag [testwait::Flag]
    after $ms [list set $flag 1]
    testwait::Block $flag [expr {$ms + 10000}] "a quiet ${ms} ms"
    unset -nocomplain $flag
}

# Every push enable written since the last clear, as {node form-fields},
# form-fields a dict var -> values.
proc mute_enables {} {
    set out {}
    foreach iq [$::_client conn get_written] {
        set enable [lindex [xsearch $iq enable -ns urn:xmpp:push:0] 0]
        if {$enable eq ""} continue
        set fields [dict create]
        foreach f [xsearch $enable x field] {
            dict set fields [xsearch $f -get @var] [xsearch $f value -gather body]
        }
        lappend out [list [xsearch $enable -get @node] $fields]
    }
    return $out
}

proc mute_field {fields var} {
    expr {[dict exists $fields $var] ? [dict get $fields $var] : "-"}
}

proc mute_join {room nick} {
    $::_client muc join -jid $room -nick $nick
    $::_client conn feed [j presence -from $room/$nick {
        j x -ns http://jabber.org/protocol/muc#user {
            j item -role participant -affiliation member
            j status -code 110
        }
    }]
}

proc apush_target {node} {
    $::_client push set_target -serviceJid push.example.org -node $node \
        -options {pushModule exampleIOSprod apushEncryptionPublicKey KEY=}
}

test push-mute-enable-carries-both-lists-from-the-mute-state \
    {an apush target's enable carries apushMuted (a 1:1 muted for good, a room muted entirely until a time) and apushMentionsOnly (a room on mentions with the bookmark's nick) as list-multi fields, and a plain XEP-0357 target neither} \
    {*}$mute_common -body {
        set until [expr {[clock seconds] + 3600}]
        $::_client chats mute -jid alice@example.com
        $::_client notify set -chat loud@conf.example.com?join -muted 1 \
            -mentions 0 -until $until
        $::_client bookmarks item -jid quiet@conf.example.com -nick bob
        $::_client conn clear
        apush_target tok
        set iq [lindex [$::_client conn get_written] end]
        $::_client push set_target -serviceJid other.example.org -node plain \
            -options {secret s}
        lassign [lindex [mute_enables] 0] node fields
        list $node [string map [list $until UNTIL] [lsort [mute_field $fields apushMuted]]] \
            [mute_field $fields apushMentionsOnly] \
            [lsort -unique [lmap f [xsearch $iq enable x field] {
                if {[xsearch $f -get @var] ni {apushMuted apushMentionsOnly}} continue
                xsearch $f -get @type
            }]] \
            [expr {[lsort [mute_field $fields apushMuted]] eq
                [lsort [list alice@example.com "loud@conf.example.com $until"]]}] \
            [dict keys [lindex [mute_enables] 1 1]]
    } -result {tok {alice@example.com {loud@conf.example.com UNTIL}} {{quiet@conf.example.com bob}} list-multi 1 {FORM_TYPE secret}}

test push-mute-a-lapsed-room-mute-is-sent-as-mentions-only \
    {a room whose timed mute has passed goes to the server as mentions-only with its nick, not off both lists (every message pushed), while a 1:1 chat's lapsed mute is off apushMuted} \
    {*}$mute_common -body {
        set gone [expr {[clock seconds] - 5}]
        $::_client bookmarks item -jid loud@conf.example.com -nick bob
        $::_client notify set -chat loud@conf.example.com?join -muted 1 -mentions 0 -until $gone
        $::_client notify set -chat alice@example.com -muted 1 -until $gone
        $::_client chats mute -jid carol@example.com
        $::_client conn clear
        apush_target tok
        lassign [lindex [mute_enables] end] node fields
        list $node [mute_field $fields apushMuted] [mute_field $fields apushMentionsOnly]
    } -result {tok carol@example.com {{loud@conf.example.com bob}}}

test push-mute-a-room-xep0492-always-stays-off-the-lists \
    {a bookmarked room nobody set a policy for here, whose XEP-0492 setting says always, is not sent as mentions-only (this device alerts on all of it), while one set to never or left unspecified still is; a local policy wins over the bookmark} \
    {*}$mute_common -body {
        $::_client bookmarks item -jid always@conf.example.com -nick bob
        $::_client bookmarks set_notification -jid always@conf.example.com -value always
        $::_client bookmarks item -jid never@conf.example.com -nick bob
        $::_client bookmarks set_notification -jid never@conf.example.com -value never
        $::_client bookmarks item -jid plain@conf.example.com -nick bob
        $::_client bookmarks item -jid mine@conf.example.com -nick bob
        $::_client bookmarks set_notification -jid mine@conf.example.com -value always
        $::_client notify set -chat mine@conf.example.com?join -muted 1 -mentions 1
        $::_client conn clear
        apush_target tok
        lassign [lindex [mute_enables] 0] node fields
        list [lsort [mute_field $fields apushMentionsOnly]] [mute_field $fields apushMuted]
    } -result {{{mine@conf.example.com bob} {never@conf.example.com bob} {plain@conf.example.com bob}} -}

test push-mute-a-room-with-no-level-again-leaves-the-lists \
    {a room whose bookmark says always, muted and then without a level of its own again (notify forget, or a timed mute that ended by itself: issue #149), is off the push lists again, each with one enable} \
    {*}$mute_common -body {
        set room always@conf.example.com
        $::_client bookmarks item -jid $room -nick bob
        $::_client bookmarks set_notification -jid $room -value always
        apush_target tok
        mute_quiet
        set out {}
        foreach how {forget lapse} {
            $::_client conn clear
            $::_client chats mute -jid $room?join -until [expr {$how eq "lapse" ? 2 : "never"}]
            mute_await 1 "the mute"
            if {$how eq "forget"} { mute_quiet; $::_client notify forget -chat $room?join }
            mute_await 2 "the enable after the mute"
            mute_quiet
            lappend out [lmap e [mute_enables] {
                list [regsub { [0-9]+$} [lindex [mute_field [lindex $e 1] apushMuted] 0] " END"] \
                    [mute_field [lindex $e 1] apushMentionsOnly]
            }]
        }
        set out
    } -result {{{always@conf.example.com -} {- -}} {{{always@conf.example.com END} -} {- -}}}

test push-mute-room-mute-and-unmute-re-enable-an-apush-target-once \
    {muting and then unmuting a room enables the apush target again once each after the debounce, coalescing two changes, and never the plain XEP-0357 target} \
    {*}$mute_common -body {
        apush_target fp
        $::_client push set_target -serviceJid other.example.org -node plain
        $::_client conn clear
        $::_client notify set -chat room@conf.example.com?join -muted 1 -mentions 0
        $::_client notify set -chat bob@example.com -muted 1
        set early [llength [mute_enables]]
        mute_await 1 "the re-send after the mutes"
        mute_quiet
        set muted [mute_enables]
        $::_client conn clear
        $::_client notify set -chat room@conf.example.com?join -muted 0
        mute_await 1 "the re-send after the unmute"
        mute_quiet
        set unmuted [mute_enables]
        list $early \
            [lmap e $muted { lindex $e 0 }] \
            [lsort [mute_field [lindex $muted 0 1] apushMuted]] \
            [lmap e $unmuted { lindex $e 0 }] \
            [mute_field [lindex $unmuted 0 1] apushMuted]
    } -result {0 fp {bob@example.com room@conf.example.com} fp bob@example.com}

test push-mute-a-change-while-down-goes-out-on-resume \
    {a mute set while the stream was down sends nothing then, and the resumed stream enables the apush target again with it; a resume with the lists unchanged sends nothing} \
    {*}$mute_common -body {
        apush_target fp
        $::_client notify set -chat alice@example.com -muted 1
        mute_await 2 "the enable and the re-send with the first mute"
        $::_client conn clear
        $::_client bus publish <Disconnect>
        $::_client notify set -chat bob@example.com -muted 1
        mute_quiet
        set down [llength [mute_enables]]
        $::_client bus publish <Resumed>
        mute_await 1 "the re-send on resume"
        mute_quiet
        set resumed [mute_enables]
        $::_client conn clear
        $::_client bus publish <Disconnect>
        $::_client bus publish <Resumed>
        mute_quiet
        list $down [llength $resumed] [lsort [mute_field [lindex $resumed 0 1] apushMuted]] \
            [llength [mute_enables]]
    } -result {0 1 {alice@example.com bob@example.com} 0}

test push-mute-an-ending-mute-re-enables-without-its-entry \
    {when a mute's end passes the apush target is enabled again without that chat, the field left out once it is empty} \
    {*}$mute_common -body {
        $::_client conn clear
        apush_target fp
        set until [expr {[clock seconds] + 2}]
        $::_client notify set -chat alice@example.com -muted 1 -until $until
        mute_await 2 "the re-send with the mute"
        mute_await 3 "the re-send once the mute ended"
        mute_quiet
        set all [mute_enables]
        list [llength $all] \
            [expr {[mute_field [lindex $all 1 1] apushMuted]
                eq [list "alice@example.com $until"]}] \
            [lindex $all 2 0] [dict keys [lindex $all 2 1]]
    } -result {3 1 fp {FORM_TYPE pushModule apushEncryptionPublicKey}}

# Answer the latest push enable written: a result, or an error.
proc mute_answer {type} {
    set iq [lindex [lmap q [$::_client conn get_written] {
        if {[xsearch $q enable -ns urn:xmpp:push:0] eq ""} continue
        set q
    }] end]
    $::_client conn feed [j iq -type $type -id [xsearch $iq -get @id] -from user@test.example.com {
        if {$type eq "error"} {
            j error -type cancel { j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }
    }]
}

test push-mute-a-refused-enable-is-sent-again-with-the-same-lists \
    {an apush enable the server refused does not count as sent: the next look at the lists sends it again though they did not change, while one the server took is not repeated} \
    {*}$mute_common -body {
        apush_target refused
        mute_answer error
        $::_client push set_target -serviceJid push.example.org -node taken \
            -options {pushModule exampleIOSprod apushEncryptionPublicKey KEY=}
        mute_answer result
        $::_client conn clear
        # A settings event that changes nothing: the lists are looked at again.
        $::_client notify set -chat alice@example.com -muted 0
        mute_await 1 "the refused target's re-send"
        mute_quiet
        lmap e [mute_enables] { lindex $e 0 }
    } -result refused

test push-mute-mentions-only-carries-our-nick-in-the-room \
    {a room on mentions only carries the nick we are joined under, ahead of the bookmark's} \
    {*}$mute_common -body {
        $::_client bookmarks item -jid room@conf.example.com -nick booknick
        mute_join room@conf.example.com joinednick
        apush_target fp
        mute_field [lindex [mute_enables] end 1] apushMentionsOnly
    } -result {{room@conf.example.com joinednick}}

test push-mute-xep0492-never-leaves-a-room-on-our-default \
    {a bookmark's XEP-0492 never, with no policy of our own, does not mute the room for push: it stays on the mentions-only list our room default puts it on} \
    {*}$mute_common -body {
        $::_client bookmarks item -jid a@conf.example.com -nick me
        $::_client bookmarks set_notification -jid a@conf.example.com -value never
        apush_target fp
        lassign [lindex [mute_enables] end] node fields
        list [mute_field $fields apushMuted] [mute_field $fields apushMentionsOnly]
    } -result {- {{a@conf.example.com me}}}

test push-mute-own-mute-outranks-xep0492-always \
    {a room we muted entirely is on apushMuted although its bookmark's XEP-0492 setting says always} \
    {*}$mute_common -body {
        $::_client bookmarks item -jid b@conf.example.com -nick me
        $::_client bookmarks set_notification -jid b@conf.example.com -value always
        $::_client notify set -chat b@conf.example.com?join -muted 1 -mentions 0
        apush_target fp
        lassign [lindex [mute_enables] end] node fields
        list [mute_field $fields apushMuted] [mute_field $fields apushMentionsOnly]
    } -result {b@conf.example.com -}

test push-mute-no-mutes-means-no-fields \
    {once the last mute goes the apush target is enabled again with neither field, rather than empty ones} \
    {*}$mute_common -body {
        $::_client chats mute -jid alice@example.com
        apush_target fp
        $::_client conn clear
        $::_client chats unmute -jid alice@example.com
        mute_await 1 "the re-send after the unmute"
        mute_quiet
        lmap e [mute_enables] { list [lindex $e 0] [dict keys [lindex $e 1]] }
    } -result {{fp {FORM_TYPE pushModule apushEncryptionPublicKey}}}

test push-mute-a-declined-target-carries-neither-list \
    {set_target -muteLists 0 sends an apush target's enable with neither apushMuted nor apushMentionsOnly although chats are muted, never sends muteLists itself, and keeps the choice with the target} \
    {*}$mute_common -body {
        $::_client chats mute -jid alice@example.com
        $::_client bookmarks item -jid quiet@conf.example.com -nick bob
        $::_client conn clear
        $::_client push set_target -serviceJid push.example.org -node own \
            -options {pushModule exampleIOSprod apushEncryptionPublicKey KEY=} -muteLists 0
        lassign [lindex [mute_enables] 0] node fields
        list $node [dict keys $fields] \
            [lmap t [$::_client push targets] { dict getdef $t muteLists - }]
    } -result {own {FORM_TYPE pushModule apushEncryptionPublicKey} 0}

test push-mute-a-declined-target-is-not-enabled-again-when-the-lists-change \
    {a mute enables the apush target that takes the lists again, and not the one that declined them} \
    {*}$mute_common -body {
        apush_target takes
        $::_client push set_target -serviceJid push.example.org -node declines \
            -options {pushModule exampleIOSprod apushEncryptionPublicKey KEY=} -muteLists 0
        $::_client conn clear
        $::_client chats mute -jid alice@example.com
        mute_await 1 "the re-send after the mute"
        mute_quiet
        lmap e [mute_enables] { list [lindex $e 0] [mute_field [lindex $e 1] apushMuted] }
    } -result {{takes alice@example.com}}

test push-mute-a-declined-target-stays-declined-on-the-next-session \
    {the flush on a fresh session sends a declined target without the lists and the others with them, and set_target with -muteLists 1 takes them again} \
    {*}$mute_common -body {
        $::_client chats mute -jid alice@example.com
        apush_target takes
        $::_client push set_target -serviceJid push.example.org -node declines \
            -options {pushModule exampleIOSprod apushEncryptionPublicKey KEY=} -muteLists 0
        $::_client conn clear
        $::_client push FlushAllTargets
        set flushed [lsort -index 0 [lmap e [mute_enables] {
            list [lindex $e 0] [mute_field [lindex $e 1] apushMuted]
        }]]
        $::_client conn clear
        $::_client push set_target -serviceJid push.example.org -node declines \
            -options {pushModule exampleIOSprod apushEncryptionPublicKey KEY=} -muteLists 1
        list $flushed [mute_field [lindex [mute_enables] 0 1] apushMuted]
    } -result {{{declines -} {takes alice@example.com}} alice@example.com}

test push-mute-lists-flag-must-be-a-boolean \
    {a -muteLists that is not a boolean is refused} \
    {*}$mute_common -body {
        list [catch {$::_client push set_target -serviceJid p.example.org -node n -muteLists maybe} err] $err
    } -result {1 {push set_target: -muteLists must be a boolean}}

test push-mute-caller-may-not-set-the-lists \
    {apushMuted and apushMentionsOnly are the module's to fill: a caller's -options naming either is refused} \
    {*}$mute_common -body {
        list [catch {apush_target x; $::_client push set_target -serviceJid p.example.org \
                -node n -options {pushModule m apushMuted a@b.c}} err] $err
    } -result {1 {push set_target: -options must not set apushMuted (the push module fills it)}}

test push-mute-latest-mute-comes-first \
    {apushMuted lists the latest mute first} \
    {*}$mute_common -body {
        $::_client chats mute -jid alice@example.com
        after 5
        $::_client chats mute -jid bob@example.com
        apush_target fp
        mute_field [lindex [mute_enables] end 1] apushMuted
    } -result {bob@example.com alice@example.com}

test push-mute-lists-are-capped-at-1000-latest-first \
    {each list keeps at most 1000 entries, the latest mutes first, chats never muted here last by JID} \
    -body {
        set pairs {}
        for {set i 1} {$i <= 1001} {incr i} { lappend pairs [list $i u$i] }
        lappend pairs {0 b} {0 a}
        set out [::tacky_push::Latest $pairs]
        list [llength $out] [lrange $out 0 1] [lindex $out end] \
            [llength [::tacky_push::Latest {{0 b} {0 a} {7 c}}]] [::tacky_push::Latest {{0 b} {0 a} {7 c}}]
    } -result {1000 {u1001 u1000} u2 3 {c a b}}

test push-mute-a-room-muted-with-mentions-goes-on-the-mentions-list \
    {chats mute -mentions 1 on a room sends it as apushMentionsOnly with our nick for the time; -mentions 0 as apushMuted until its end} \
    {*}$mute_common -body {
        set until [expr {[clock seconds] + 3600}]
        $::_client bookmarks item -jid some@conf.example.com -nick bob
        $::_client bookmarks item -jid quiet@conf.example.com -nick bob
        $::_client notify set -chat some@conf.example.com?join -muted 0
        $::_client notify set -chat quiet@conf.example.com?join -muted 0
        $::_client chats mute -jid some@conf.example.com?join -until 3600 -mentions 1
        $::_client chats mute -jid quiet@conf.example.com?join -until 3600 -mentions 0
        $::_client conn clear
        apush_target tok
        lassign [lindex [mute_enables] end] node fields
        list [string map [list [dict get [$::_client notify ownLevel quiet@conf.example.com?join] until] UNTIL] \
                [mute_field $fields apushMuted]] \
            [mute_field $fields apushMentionsOnly]
    } -result {{{quiet@conf.example.com UNTIL}} {{some@conf.example.com bob}}}

test push-mute-a-lapsed-room-mute-goes-back-to-the-room-level \
    {a room on every message whose timed mute has passed is off both lists again (every message pushed), and one on mentions only is back on apushMentionsOnly} \
    {*}$mute_common -body {
        $::_client bookmarks item -jid loud@conf.example.com -nick bob
        $::_client bookmarks item -jid some@conf.example.com -nick bob
        $::_client notify set -chat loud@conf.example.com?join -muted 0
        $::_client chats mute -jid loud@conf.example.com?join -until 3600
        $::_client chats mute -jid some@conf.example.com?join -until 3600
        foreach room {loud@conf.example.com?join some@conf.example.com?join} {
            set all [$::_client setting get -key notify_until]
            dict set all $room [expr {[clock seconds] - 5}]
            $::_client setting set -key notify_until -value $all
        }
        $::_client conn clear
        apush_target tok
        lassign [lindex [mute_enables] end] node fields
        list [mute_field $fields apushMuted] [mute_field $fields apushMentionsOnly]
    } -result {- {{some@conf.example.com bob}}}

# -- the workspaces' own notification settings (since 1.3.0-rc1) ------------

proc mute_contact {jid} {
    $::_client roster StoreItem [j item -jid $jid -name $jid -subscription both]
}

# libtacky#57 (since 1.3.0): a quiet chat goes to the server on its own
# list, apushQuiet, a room with our nick there so a mention still rings.
test push-mute-quiet-chats-go-on-apushQuiet \
    {a quiet 1:1 chat is sent as its JID and a quiet room as "room nick" on apushQuiet, on neither other list; a chat with no quiet one leaves the field out} \
    {*}$mute_common -body {
        $::_client conn clear
        apush_target tok
        set before [dict keys [lindex [mute_enables] end 1]]
        $::_client bookmarks item -jid busy@conf.example.com -nick bob
        $::_client notify set -chat busy@conf.example.com?join -muted 0 -quiet 1
        $::_client notify set -chat alice@example.com -quiet 1
        $::_client conn clear
        apush_target tok
        lassign [lindex [mute_enables] end] node fields
        list [expr {"apushQuiet" in $before}] [lsort [mute_field $fields apushQuiet]] \
            [mute_field $fields apushMuted] [mute_field $fields apushMentionsOnly]
    } -result {0 {alice@example.com {busy@conf.example.com bob}} - -}

# libtacky#55 (since 1.3.0): muc_legacy_mentions on tells mod_apush to
# count our nick in a room's text too, as apushNickMentions "1"; off, the
# field is left out. Setting it enables the targets again.
test push-mute-legacy-mentions-go-as-apushNickMentions \
    {an apush target's enable carries apushNickMentions 1 only while muc_legacy_mentions is 1, and turning it on or off enables the target again; a caller may not set it; a target that declined the lists never gets it} \
    {*}$mute_common -body {
        set owner [$::_client cget -owner]
        $::_client conn clear
        apush_target tok
        set off [mute_field [lindex [mute_enables] end 1] apushNickMentions]
        try {
            $::_client conn clear
            $owner setting set -key muc_legacy_mentions -value 1
            mute_await 1 "the enable with apushNickMentions"
            set on [mute_field [lindex [mute_enables] end 1] apushNickMentions]
            $::_client push set_target -serviceJid push.example.org -node tok2 -muteLists 0 \
                -options {pushModule exampleIOSprod apushEncryptionPublicKey KEY=}
            set declined [lmap e [mute_enables] {
                if {[lindex $e 0] ne "tok2"} continue
                mute_field [lindex $e 1] apushNickMentions
            }]
            $::_client conn clear
            $owner setting set -key muc_legacy_mentions -value ""
            mute_await 1 "the enable without apushNickMentions"
            set again [mute_field [lindex [mute_enables] end 1] apushNickMentions]
        } finally {
            $owner setting set -key muc_legacy_mentions -value ""
        }
        set refused [catch {$::_client push set_target -serviceJid push.example.org -node tok3 \
            -options {pushModule exampleIOSprod apushNickMentions 1}}]
        list $off $on $declined $again $refused
    } -result {- 1 - - 1}

# A workspace of one MUX room alone holds every channel of the room, as the
# host shows it (tags.tcl SingleMux): its setting reaches each by push.
proc mute_mux_room {room channels} {
    foreach c [list $room {*}$channels] {
        $::_client bookmarks Put [dict create jid $c name $c autojoin 1 nick me password "" extensions_xml ""]
        $::_client mux KeepChannel $c [list room $room kind text]
    }
}

# A mention sealed inside an encrypted room is invisible to its server
# (push.tcl, "Sealed mentions"): a target that asks has such a room pushed
# whole, marked quiet, and is told to fetch rather than to show it.
proc sealed_target {node args} {
    $::_client push set_target -serviceJid push.example.org -node $node \
        -options {pushModule exampleIOSprod apushEncryptionPublicKey KEY=} {*}$args
}
# NODE's last enable, as {mentions-only quiet}.
proc sealed_lists {node} {
    foreach e [lreverse [mute_enables]] {
        lassign $e n fields
        if {$n eq $node} { return [list [mute_field $fields apushMentionsOnly] [mute_field $fields apushQuiet]] }
    }
    return none
}
# Two rooms on mentions only, one under OMEMO and one in the clear, and a
# quiet contact.
proc sealed_rooms {} {
    foreach {room features} {
        secret@conf.example.com {http://jabber.org/protocol/muc muc_membersonly muc_nonanonymous}
        open@conf.example.com {http://jabber.org/protocol/muc muc_open muc_semianonymous}
    } {
        $::_client bookmarks item -jid $room -nick bob
        $::_client muc KeepFeatures $room $features
        $::_client notify set -chat $room?join -muted 1 -mentions 1
    }
    $::_client notify set -chat alice@example.com -quiet 1
    $::_client conn clear
}
proc sealed_envelope {args} {
    set pub [binary decode base64 [$::_client push encryption_public_key_base64]]
    set head [split {"v":2|"account":"user@test.example.com"|"count":1|"id":"m1"} |]
    if {![dict exists $args kind]} { dict set args kind {"message"} }
    set json "{[join [concat $head [lmap {k v} $args { string cat "\"$k\":" $v }]] ,]}"
    set s [$::_client push decryptEnvelope [tacky::crypto::box_seal apush-v2 $pub [encoding convertto utf-8 $json]]]
    dict getdef $s fetch -
}

test push-mute-sealed-mentions-only-for-the-target-that-asks \
    {a mentions-only room under OMEMO goes on apushQuiet for a target declared with -sealedMentions 1, beside the quiet chat, and stays on apushMentionsOnly for one that did not ask; the clear room is mentions-only for both; no field names the option} \
    {*}$mute_common -body {
        sealed_rooms
        sealed_target plain
        sealed_target asks -sealedMentions 1
        list [lsort [lindex [sealed_lists plain] 0]] [lindex [sealed_lists plain] 1] \
            [lindex [sealed_lists asks] 0] [lsort [lindex [sealed_lists asks] 1]] \
            [lsearch -all -inline -glob [dict keys [lindex [mute_enables] end 1]] *ealed*]
    } -result {{{open@conf.example.com bob} {secret@conf.example.com bob}} alice@example.com {{open@conf.example.com bob}} {alice@example.com {secret@conf.example.com bob}} {}}

test push-mute-sealed-mentions-follow-the-rooms-encryption \
    {a room whose OMEMO is switched off, and on again, moves between the lists of the target that asked, once each; the target that did not ask is not enabled again} \
    {*}$mute_common -body {
        sealed_rooms
        sealed_target plain
        sealed_target asks -sealedMentions 1
        foreach iq [$::_client conn get_written] { catch {$::_client conn feed [j iq -type result -id [xsearch $iq -get @id]]} }
        set out {}
        foreach on {0 1} {
            $::_client conn clear
            $::_client omemo set_enabled -jid secret@conf.example.com?join -value $on
            mute_await 1 "the room's move"
            mute_quiet
            lappend out [lmap e [mute_enables] { lindex $e 0 }] [lsort [lindex [sealed_lists asks] 1]]
            foreach iq [$::_client conn get_written] { catch {$::_client conn feed [j iq -type result -id [xsearch $iq -get @id]]} }
        }
        set out
    } -result {asks alice@example.com asks {alice@example.com {secret@conf.example.com bob}}}

test push-mute-sealed-mentions-envelope-says-fetch \
    {decrypt_envelope answers fetch for a quiet push of the encrypted mentions-only room alone: not for a mention there, for the quiet contact, the clear room, or a call} \
    {*}$mute_common -body {
        sealed_rooms
        sealed_target asks -sealedMentions 1
        list [sealed_envelope chat {"secret@conf.example.com"} quiet true silent true] \
            [sealed_envelope chat {"secret@conf.example.com"} mention true] \
            [sealed_envelope chat {"alice@example.com"} quiet true silent true] \
            [sealed_envelope chat {"open@conf.example.com"} quiet true] \
            [sealed_envelope kind {"call"} chat {"secret@conf.example.com"}]
    } -result {true - - - -}

test push-mute-sealed-mentions-are-kept-and-taken-back \
    {the option is stored with the target and goes with it on a fresh session; declared again without it, the room is mentions-only again; a value that is no boolean is refused} \
    {*}$mute_common -body {
        sealed_rooms
        sealed_target asks -sealedMentions 1
        $::_client conn clear
        $::_client conn fire_ready 0
        mute_await 1 "the fresh session's enable"
        set kept [lsort [lindex [sealed_lists asks] 1]]
        $::_client conn clear
        sealed_target asks
        list $kept [sealed_lists asks] [dict exists [lindex [$::_client push targets] 0] sealedMentions] \
            [catch {sealed_target asks -sealedMentions maybe} err] $err
    } -result {{alice@example.com {secret@conf.example.com bob}} {{{open@conf.example.com bob} {secret@conf.example.com bob}} alice@example.com} 0 1 {push set_target: -sealedMentions must be a boolean}}

# The server that knows the flag for such rooms (https://ns.another.im/push/sealed/0).
proc sealed_disco {features} {
    foreach iq [$::_client conn get_written] {
        if {![llength [xsearch $iq query -ns http://jabber.org/protocol/disco#info]]
                || [xsearch $iq -get @to] ne [jid bare [$::_client cget -jid]]} continue
        $::_client conn feed [j iq -type result -id [xsearch $iq -get @id] -from [xsearch $iq -get @to] {
            j query -ns http://jabber.org/protocol/disco#info { foreach f $features { j feature -var $f } }
        }]
    }
}
proc sealed_own {node} {
    foreach e [lreverse [mute_enables]] {
        lassign $e n fields
        if {$n eq $node} { return [mute_field $fields apushSealed] }
    }
    return none
}

test push-mute-sealed-rooms-by-the-servers-flag \
    {the account's server names push/sealed/0: the target that asked is enabled with apushSealed 1 and the encrypted room mentions-only beside the clear one, one without a device key and one that did not ask without the flag; the session after sends the same at once, one enable; a server that no longer names it gets the quiet list again} \
    {*}$mute_common -body {
        # (the first session's question, answered before its frames are dropped)
        sealed_disco {urn:xmpp:push:0}
        sealed_rooms
        sealed_target plain
        sealed_target asks -sealedMentions 1
        $::_client push set_target -serviceJid push.example.org -node keyless -options {pushModule exampleIOSprod} -sealedMentions 1
        set out {}
        set base {urn:xmpp:push:0 https://ns.another.im/push/apush/0}
        foreach features [list [concat $base https://ns.another.im/push/sealed/0] [concat $base https://ns.another.im/push/sealed/0] $base] {
            $::_client conn fire_disconnect gone
            $::_client conn clear
            $::_client conn fire_ready 0
            update
            sealed_disco $features
            foreach iq [$::_client conn get_written] { catch {$::_client conn feed [j iq -type result -id [xsearch $iq -get @id]]} }
            mute_quiet
            lappend out [llength [lsearch -all -index 0 [mute_enables] asks]] [sealed_own asks] [lsort [lindex [sealed_lists asks] 0]] [lsort [lindex [sealed_lists asks] 1]] [sealed_own plain] [sealed_own keyless]
        }
        set out
    } -result {2 1 {{open@conf.example.com bob} {secret@conf.example.com bob}} alice@example.com - - 1 1 {{open@conf.example.com bob} {secret@conf.example.com bob}} alice@example.com - - 2 - {{open@conf.example.com bob}} {alice@example.com {secret@conf.example.com bob}} - -}

test push-mute-sealed-rooms-the-flag-is-not-for \
    {the server knows the flag, but the target has no device key, or muc_legacy_mentions is on: the encrypted room goes on the quiet list, as on a server without the flag} \
    {*}$mute_common -body {
        sealed_disco {urn:xmpp:push:0}
        sealed_rooms
        sealed_target asks -sealedMentions 1
        $::_client push set_target -serviceJid push.example.org -node keyless -options {pushModule exampleIOSprod} -sealedMentions 1
        set out {}
        foreach nick {"" 1} {
            tacky setting set -key muc_legacy_mentions -value $nick
            $::_client conn fire_disconnect gone
            $::_client conn clear
            $::_client conn fire_ready 0
            update
            sealed_disco {urn:xmpp:push:0 https://ns.another.im/push/apush/0 https://ns.another.im/push/sealed/0}
            foreach iq [$::_client conn get_written] { catch {$::_client conn feed [j iq -type result -id [xsearch $iq -get @id]]} }
            mute_quiet
            foreach n {asks keyless} { lappend out [sealed_own $n] [expr {"secret@conf.example.com bob" in [lindex [sealed_lists $n] 1]}] }
        }
        set out
    } -result {1 0 - 1 - 1 - 1}

test push-mute-sealed-wake-of-a-named-somebody-names-the-room \
    {the server's wake for a message whose sender says that it names somebody: any, the room and its name are passed on as they came, with fetch} \
    {*}$mute_common -body {
        set pub [binary decode base64 [$::_client push encryption_public_key_base64]]
        set json {{"v":2,"kind":"sealed","account":"user@test.example.com","id":"m9","any":true,"t":1798160000000,"chat":"secret@conf.example.com","name":"Secret"}}
        set s [$::_client push decryptEnvelope [tacky::crypto::box_seal apush-v2 $pub [encoding convertto utf-8 $json]]]
        list [lmap k {kind any fetch chat name id} { dict get $s $k }]
    } -result {{sealed true true secret@conf.example.com Secret m9}}

test push-mute-sealed-wake-names-no-room \
    {the envelope of the one wake for all such rooms, kind `sealed`, no chat: fetch, and nothing of a room; the field is the module's own to fill} \
    {*}$mute_common -body {
        list [sealed_envelope kind {"sealed"}] \
            [catch {$::_client push set_target -serviceJid push.example.org -node n -options {pushModule m apushSealed x}} err] $err
    } -result {true 1 {push set_target: -options must not set apushSealed (the push module fills it)}}
