# Tests for tacky_authorstate (per-chat author display state).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@test.example.com

set author_common [tacky_env -mock conn -account $acc]

proc roster_set {jid name} {
    $::_client roster StoreItem [j item -jid $jid -name $name -subscription both]
}

proc pep_nick_set {jid nick} {
    $::_client nick Remember $jid $nick
}

proc insert_msg {chatJid fromJid args} {
    set defaults [dict create \
        timestamp [clock microseconds] \
        from_resource "" body "hi" server_id "" own_id "" raw_xml "" \
        server_status ""]
    set msg [dict merge $defaults [dict create chat_jid $chatJid from_jid $fromJid] $args]
    $::_client message messagestore store [list $msg]
}

# -- 1:1 resolution -----------------------------------------------------------

test author-1to1-bare-fallback {1:1 with no roster/PEP entry returns bare JID for both authors} \
    {*}$author_common \
    -body {
        set names [tacky author get -acc $acc -chat alice@example.com]
        list [dict get $names alice@example.com] \
             [dict get $names user@test.example.com]
    } -result {alice@example.com user@test.example.com}

test author-1to1-roster-name-wins {1:1 prefers roster name when present} \
    {*}$author_common \
    -body {
        roster_set alice@example.com "Alice Wonderland"
        set names [tacky author get -acc $acc -chat alice@example.com]
        dict get $names alice@example.com
    } -result {Alice Wonderland}

test author-1to1-pep-nick-fallback {1:1 falls back to PEP nick when no roster name} \
    {*}$author_common \
    -body {
        pep_nick_set alice@example.com "Wonderland"
        set names [tacky author get -acc $acc -chat alice@example.com]
        dict get $names alice@example.com
    } -result {Wonderland}

test author-1to1-roster-wins-over-pep {1:1 roster name takes precedence over PEP nick} \
    {*}$author_common \
    -body {
        roster_set alice@example.com "RosterAlice"
        pep_nick_set alice@example.com "PepAlice"
        set names [tacky author get -acc $acc -chat alice@example.com]
        dict get $names alice@example.com
    } -result {RosterAlice}

test author-1to1-own-nick-resolved {1:1 resolves own bare via PEP nick} \
    {*}$author_common \
    -body {
        pep_nick_set user@test.example.com "MeMyself"
        set names [tacky author get -acc $acc -chat alice@example.com]
        dict get $names user@test.example.com
    } -result {MeMyself}

# -- MUC resolution -----------------------------------------------------------

test author-muc-historical-from-store {MUC seeds entries from distinct from_jids in the message store} \
    {*}$author_common \
    -body {
        insert_msg room@muc.example.com?join room@muc.example.com/alice
        insert_msg room@muc.example.com?join room@muc.example.com/bob
        set names [tacky author get -acc $acc -chat room@muc.example.com?join]
        list [dict get $names room@muc.example.com/alice] \
             [dict get $names room@muc.example.com/bob]
    } -result {alice bob}

test author-muc-a-row-with-no-author-names-nobody {a stored room row with no author, or one that is no JID, is skipped: the table still answers (a mention's notice asks it for the sender's name)} \
    {*}$author_common \
    -body {
        insert_msg room@muc.example.com?join room@muc.example.com/alice
        insert_msg room@muc.example.com?join ""
        insert_msg room@muc.example.com?join "@@no jid"
        set names [tacky author get -acc $acc -chat room@muc.example.com?join]
        list [dict get $names room@muc.example.com/alice] [dict exists $names ""] [dict size $names]
    } -result {alice 0 1}

test author-muc-pm-historical {MUC PM seeds entries from distinct from_jids in the message store} \
    {*}$author_common \
    -body {
        insert_msg room@muc.example.com/alice room@muc.example.com/alice
        set names [tacky author get -acc $acc -chat room@muc.example.com/alice]
        dict get $names room@muc.example.com/alice
    } -result {alice}

# -- Events -------------------------------------------------------------------

test author-emit-on-roster-change {roster <Changed> for an active 1:1 peer emits author <Changed>} \
    {*}$author_common \
    -body {
        # Seed the cache for the chat
        tacky author get -acc $acc -chat alice@example.com
        set ::_got {}
        tacky listen author <Changed> -acc $acc \
            -chat alice@example.com {apply {{ev} { set ::_got $ev }}}
        roster_set alice@example.com "AliceUpdated"
        $::_client emit roster <Changed> -action update -jid alice@example.com
        list [dict get $::_got -from] [dict get $::_got -name]
    } -result {alice@example.com AliceUpdated}

test author-emit-on-nick-change {nick <Changed> for an active peer emits author <Changed>} \
    {*}$author_common \
    -body {
        tacky author get -acc $acc -chat alice@example.com
        set ::_got {}
        tacky listen author <Changed> -acc $acc \
            -chat alice@example.com {apply {{ev} { set ::_got $ev }}}
        pep_nick_set alice@example.com "NickedAlice"
        $::_client emit nick <Changed> -jid alice@example.com
        list [dict get $::_got -from] [dict get $::_got -name]
    } -result {alice@example.com NickedAlice}

test author-no-emit-on-no-diff {no event when re-resolving yields the same name} \
    {*}$author_common \
    -body {
        roster_set alice@example.com "Alice"
        tacky author get -acc $acc -chat alice@example.com
        set ::_got NONE
        tacky listen author <Changed> -acc $acc \
            -chat alice@example.com {apply {{ev} { set ::_got $ev }}}
        $::_client emit roster <Changed> -action update -jid alice@example.com
        set ::_got
    } -result {NONE}

test author-emit-only-for-tracked-chats {events for untracked chats do not emit} \
    {*}$author_common \
    -body {
        # Track only alice's chat. Then change bob's name.
        tacky author get -acc $acc -chat alice@example.com
        roster_set bob@example.com "Bob"
        set ::_got NONE
        tacky listen author <Changed> -acc $acc \
            {apply {{ev} { set ::_got $ev }}}
        $::_client emit roster <Changed> -action update -jid bob@example.com
        set ::_got
    } -result {NONE}

# S32 (the audit of 2026-10-08): a nick the room showed only by presence goes
# when the occupant leaves or changes nick; one the store has messages from
# stays for the history.
test author-muc-presence-only-nick-goes-with-the-occupant \
    {a presence-only author goes on leave or nick change, an author with stored messages stays} \
    {*}$author_common \
    -body {
        set room room@muc.example.com
        insert_msg $room?join $room/talker
        tacky author get -acc $acc -chat $room?join
        foreach n {lurker cycler talker} {
            $::_client emit muc <Presence> -jid $room -nick $n -occupant {}
        }
        $::_client emit muc <Presence> -jid $room -nick cycler2 -occupant {}
        $::_client emit muc <NickChanged> -jid $room -oldNick cycler -newNick cycler2 -self 0
        $::_client emit muc <Unavailable> -jid $room -nick lurker -reason "" -codes {} -occupant {}
        $::_client emit muc <Unavailable> -jid $room -nick talker -reason "" -codes {} -occupant {}
        set mid [lsort [dict keys [tacky author get -acc $acc -chat $room?join]]]
        $::_client emit muc <Left> -jid $room -nick me -involuntary 0 -codes {}
        list $mid [lsort [dict keys [tacky author get -acc $acc -chat $room?join]]]
    } -result {{room@muc.example.com/cycler2 room@muc.example.com/talker} room@muc.example.com/talker}

# A tracked chat learns its authors from the store as rows land, not only
# when built: a room member who is not present, live or from the archive.
proc author_events {acc chat} {
    set ::_events {}
    tacky listen author <Changed> -acc $acc -chat $chat \
        {apply {{ev} { lappend ::_events $ev }}}
}

test author-muc-absent-writer-enters-the-map \
    {a live room message from someone not present adds them and tells it} \
    {*}$author_common \
    -body {
        set room room@muc.example.com
        tacky author get -acc $acc -chat $room?join
        author_events $acc $room?join
        insert_msg $room?join $room/ghost
        update
        set ev [lindex $::_events 0]
        list [llength $::_events] [dict get $ev -from] [dict get $ev -name] \
            [dict get [tacky author get -acc $acc -chat $room?join] $room/ghost]
    } -result {1 room@muc.example.com/ghost ghost ghost}

test author-muc-a-line-under-no-nick-stops-nobody \
    {a page with a line filed under "room/" (ours, written with no nick in the room yet) still tells the writer after it} \
    {*}$author_common \
    -body {
        set room room@muc.example.com
        tacky author get -acc $acc -chat $room?join
        author_events $acc $room?join
        set t [clock microseconds]
        $::_client message messagestore store [lmap {i from} [list 1 $room/ 2 $room/ghost] {
            dict create timestamp [expr {$t + $i}] chat_jid $room?join from_jid $from \
                from_resource "" body "m$i" server_id s$i own_id "" raw_xml "" server_status ""
        }]
        update
        list [llength $::_events] [tacky author get -acc $acc -chat $room?join]
    } -result {1 {room@muc.example.com/ghost ghost}}

test author-muc-archive-page-is-told-once \
    {a page from three absent members is one <Changed> carrying all three} \
    {*}$author_common \
    -body {
        set room room@muc.example.com
        insert_msg $room?join $room/old
        tacky author get -acc $acc -chat $room?join
        author_events $acc $room?join
        set t [clock microseconds]
        set page {}
        foreach i {1 2 3 4 5 6} n {ann ben cat ann ben old} {
            lappend page [dict create timestamp [expr {$t - 100000 + $i}] \
                chat_jid $room?join from_jid $room/$n from_resource "" \
                body "m$i" server_id s$i own_id "" raw_xml "" server_status ""]
        }
        $::_client message messagestore store $page
        # A catch-up stores its rows one by one: told with the rest.
        insert_msg $room?join $room/dee timestamp [expr {$t - 50000}]
        update
        set ev [lindex $::_events 0]
        list [llength $::_events] [dict exists $ev -from] \
            [lsort -stride 2 [dict get $ev -authors]] \
            [lsort [dict keys [tacky author get -acc $acc -chat $room?join]]]
    } -result {1 0 {room@muc.example.com/ann ann room@muc.example.com/ben ben room@muc.example.com/cat cat room@muc.example.com/dee dee} {room@muc.example.com/ann room@muc.example.com/ben room@muc.example.com/cat room@muc.example.com/dee room@muc.example.com/old}}

test author-muc-leave-keeps-writers \
    {leaving the room keeps everyone who wrote, present or not, and drops lurkers} \
    {*}$author_common \
    -body {
        set room room@muc.example.com
        tacky author get -acc $acc -chat $room?join
        foreach n {lurker talker} {
            $::_client emit muc <Presence> -jid $room -nick $n -occupant {}
        }
        insert_msg $room?join $room/talker
        insert_msg $room?join $room/ghost
        update
        $::_client emit muc <Left> -jid $room -nick me -involuntary 0 -codes {}
        lsort [dict keys [tacky author get -acc $acc -chat $room?join]]
    } -result {room@muc.example.com/ghost room@muc.example.com/talker}

test author-secret-chat-is-its-contact's \
    {a secret chat whose address its owner says is another contact's names that contact (client/ask.tcl secretPeer); with an owner that says nothing, or fails, whoever the address names} \
    -constraints otrBuilt {*}$author_common \
    -body {
        roster_set alice@example.com Alice
        roster_set bob@example.com Bob
        $::_client otr start -jid alice@example.com/phone
        set out {}
        foreach answer {{return bob@example.com} {return ""} {error "store is locked"}} {
            $::_client ask answer secretPeer other [list apply [list chat $answer]]
            lappend out [dict remove [$::_client author Build alice@example.com/phone] $acc]
        }
        set out
    } -result {{bob@example.com Bob} {alice@example.com Alice} {alice@example.com Alice}}

set author_ready_common [tacky_env -mock conn -account $acc -bound-jid $acc/res]

test author-fresh-session-rebuilds \
    {a fresh session rebuilds tracked chats: old presence-only nicks go, what changed is told} \
    {*}$author_ready_common \
    -body {
        set room room@muc.example.com
        tacky author get -acc $acc -chat $room?join
        tacky author get -acc $acc -chat alice@example.com
        # The old session's occupant, gone with it (muc drops its rooms on
        # <Disconnect> without a <Left>).
        $::_client emit muc <Presence> -jid $room -nick lurker -occupant {}
        # Learnt while away, with nothing said.
        roster_set alice@example.com "Alice Away"
        author_events $acc alice@example.com
        $::_client.conn fire_ready 0
        update
        set ev [lindex $::_events 0]
        list [dict keys [tacky author get -acc $acc -chat $room?join]] \
            [llength $::_events] [dict get $ev -from] [dict get $ev -name]
    } -result {{} 1 alice@example.com {Alice Away}}
