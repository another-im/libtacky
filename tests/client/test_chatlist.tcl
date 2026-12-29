# Tests for tacky_chatlist (one flat list of chat entries)
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set chatlist_common [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
}]

# Helper: insert a roster item
proc roster_insert {jid args} {
    array set opts {name "" subscription none ask "" approved 0}
    array set opts $args
    set groups [expr {[info exists opts(groups)] ? $opts(groups) : {}}]
    c roster StoreItem [j item -jid $jid -name $opts(name) -subscription $opts(subscription) \
            -ask $opts(ask) -approved $opts(approved) {
        foreach g $groups { j group -body $g }
    }]
}

# Helper: drop a roster item behind the module's back, as a stale row would be
proc roster_delete {jid} {
    [c store] commit [list [::tacky::core::storage::op_roster_remove [c account_id] $jid]]
}

# Helper: insert a bookmark
proc bookmark_insert {jid args} {
    array set opts {name "" autojoin 0 nick "" password ""}
    array set opts $args
    c bookmarks Put [dict create jid $jid name $opts(name) autojoin $opts(autojoin) \
        nick $opts(nick) password $opts(password) extensions_xml ""]
}

# Helper: insert a chat message (reuses pattern from test_chats.tcl)
proc chatlist_chat_insert {chat_jid args} {
    set defaults [dict create \
        timestamp [clock microseconds] \
        from_jid "$chat_jid/someone" \
        body "hello" \
        server_id "" \
        own_id "" \
        raw_xml "" \
        server_status ""]
    set msg [dict merge $defaults [dict create chat_jid $chat_jid] $args]
    c message messagestore store [list $msg]
}

# Helper: build a jid -> field dict from a flat get result
proc by_jid {entries {field ""}} {
    set out [dict create]
    foreach e $entries {
        if {$field eq ""} {
            dict set out [dict get $e jid] $e
        } else {
            dict set out [dict get $e jid] [dict get $e $field]
        }
    }
    return $out
}

test chatlist-empty {empty DB returns an empty list} \
    {*}$chatlist_common \
    -body {
        c chatlist get
    } -result {}

test chatlist-get-unions-sources {get unions roster, bookmarks, and free chats} \
    {*}$chatlist_common \
    -body {
        roster_insert contact@example.com name Contact
        bookmark_insert room@muc.example.com name Room
        chatlist_chat_insert stranger@example.com
        by_jid [c chatlist get] source
    } -result {contact@example.com roster room@muc.example.com?join bookmarks stranger@example.com free}

# A store was found holding rows under an empty chat JID (an unreadable run
# and a hole a catch-up had filed with no chat): get listed the empty chat
# as a free one and MakeEntry's `jid resource ""` failed the whole request
# with "Invalid JID: ". messagestore files no such row since 1.3.0-rc11
# (NeedChat), and an open moves an older build's out once (storage.tcl
# ArchiveEmptyChat); written here behind its back, as that build did.
proc chatlist_empty_chat_insert {args} {
    set db [[c store] db]
    set acc [c account_id]
    set ts [clock microseconds]
    set id [::tacky::core::storage::new_message_id $db]
    set unreadable [dict getdef $args unreadable ""]
    set encryption [dict getdef $args encryption ""]
    $db eval {INSERT INTO chat_message(account_id, timestamp, chat_jid, body, unreadable,
            encryption, id)
        VALUES ($acc, $ts, '', 'hello', $unreadable, $encryption, $id)}
}

test chatlist-get-skips-an-empty-chat-jid {rows stored under an empty chat JID, readable or not, are no chat and do not fail get} \
    {*}$chatlist_common \
    -body {
        chatlist_chat_insert stranger@example.com
        set first [by_jid [c chatlist get] source]
        chatlist_empty_chat_insert unreadable crypto encryption omemo
        set dark [by_jid [c chatlist get] source]
        chatlist_empty_chat_insert
        list $first $dark [by_jid [c chatlist get] source]
    } -result {{stranger@example.com free} {stranger@example.com free} {stranger@example.com free}}

# One chat's row failing is not the list's failure: every `get` on a phone
# failed for nine days over one chat (mtproto-a-version-0-chats-messages-do-
# not-fail-the-chat-list is that case). Here a chat's JID is no JID at all.
test chatlist-get-leaves-out-a-chat-whose-row-cannot-be-made {a chat whose row cannot be made (rows under an address that is no JID) is left out; the others are listed} \
    {*}$chatlist_common \
    -body {
        chatlist_chat_insert stranger@example.com
        chatlist_chat_insert "@@"
        list [catch {c chatlist MakeEntry "@@" free {} "" {unread 0 mentions 0} {} {}}] \
            [by_jid [c chatlist get] source]
    } -result {1 {stranger@example.com free}}

test chatlist-groupchat-flag {bookmark rooms carry ?join and groupchat=1; contacts do not} \
    {*}$chatlist_common \
    -body {
        roster_insert contact@example.com name Contact
        bookmark_insert room@muc.example.com name Room
        by_jid [c chatlist get] groupchat
    } -result {contact@example.com 0 room@muc.example.com?join 1}

test chatlist-last-activity {entries carry last_activity; unmessaged contacts are 0} \
    {*}$chatlist_common \
    -body {
        set ts [clock microseconds]
        chatlist_chat_insert active@example.com timestamp $ts
        roster_insert active@example.com name Active
        roster_insert quiet@example.com name Quiet
        set act [by_jid [c chatlist get] last_activity]
        list [expr {[dict get $act active@example.com] == $ts}] \
            [dict get $act quiet@example.com]
    } -result {1 0}

test chatlist-unread-counts {entries carry unread; a read chat and a quiet contact are 0} \
    {*}$chatlist_common \
    -body {
        chatlist_chat_insert loud@example.com timestamp 100 body a
        chatlist_chat_insert loud@example.com timestamp 200 body b
        chatlist_chat_insert seen@example.com timestamp 300 body c
        roster_insert quiet@example.com name Quiet
        c message messagestore markOwnRead seen@example.com 300
        set unread [by_jid [c chatlist get] unread]
        list [dict get $unread loud@example.com] \
            [dict get $unread seen@example.com] \
            [dict get $unread quiet@example.com]
    } -result {2 0 0}

# anotherim-js #162: 1.2 on a store 1.3 had rebuilt chat_message_unread
# in, with a term in its partial WHERE 1.2's statement does not state:
# INDEXED BY that index is "no query solution", and every `chatlist get`
# failed. Here a later build's shape (one more term, eph_ttl = 0) stands
# in: the statement runs without the hint (Hinted).
test chatlist-get-survives-an-index-it-cannot-use \
    {chatlist get answers with its unread counts when chat_message_unread is another build's partial index (#162)} \
    {*}$chatlist_common \
    -body {
        chatlist_chat_insert loud@example.com timestamp 100 body a
        chatlist_chat_insert loud@example.com timestamp 200 body b
        roster_insert quiet@example.com name Quiet
        [[c store] db] eval {
            DROP INDEX chat_message_unread;
            CREATE INDEX chat_message_unread ON chat_message (account_id, chat_jid, timestamp,
                mentions_me, kind, attached_ts, call, own_id, retracted, unreadable, notice,
                transferred_from, eph_ttl)
                WHERE kind = 'message' AND attached_ts = 0 AND call = '' AND own_id = ''
                  AND retracted = 0 AND unreadable = '' AND notice = '' AND transferred_from = 0
                  AND eph_ttl = 0}
        by_jid [c chatlist get] unread
    } -result {quiet@example.com 0 loud@example.com 2}

test chatlist-unread-mentions {entries count the unread messages that named us} \
    {*}$chatlist_common \
    -body {
        chatlist_chat_insert room@muc.example.com?join timestamp 100 body a
        chatlist_chat_insert room@muc.example.com?join timestamp 200 body b \
            mentions_me 1
        chatlist_chat_insert alice@example.com timestamp 300 body c
        set entries [by_jid [c chatlist get]]
        list [dict get [dict get $entries room@muc.example.com?join] unread] \
            [dict get [dict get $entries room@muc.example.com?join] unread_mentions] \
            [dict get [dict get $entries alice@example.com] unread_mentions]
    } -result {2 1 0}

test chatlist-ownread-reemits-item {a watermark move re-emits the entry with a fresh count} \
    {*}$chatlist_common \
    -body {
        chatlist_chat_insert alice@example.com timestamp 100 body a
        set counts {}
        tacky listen chatlist <Item> \
            {apply {{ev} {
                lappend ::counts [dict get [dict get $ev -item] unread]
            }}}
        c message messagestore markOwnRead alice@example.com 100
        c bus publish message:<OwnRead> -jid alice@example.com -timestamp 100
        set ::counts
    } -result {0}

test chatlist-name-resolution {roster/bookmark names pass through; free chats have empty name} \
    {*}$chatlist_common \
    -body {
        roster_insert alice@example.com name "Alice R"
        bookmark_insert room@muc.example.com name "Room B"
        chatlist_chat_insert stranger@example.com
        by_jid [c chatlist get] name
    } -result {alice@example.com {Alice R} room@muc.example.com?join {Room B} stranger@example.com {}}

# A contact's published nickname (XEP-0172) as a PEP event from them.
proc chatlist_nick_push {from nick} {
    c.conn feed [j message -from $from {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node http://jabber.org/protocol/nick {
                j item -id current {
                    j nick -ns http://jabber.org/protocol/nick -body $nick
                }
            }
        }
    }]
}

test chatlist-name-falls-back-to-the-published-nick {a contact the roster leaves unnamed is named by the nickname they publish, as the author module names their messages; a roster name wins over it} \
    {*}$chatlist_common \
    -body {
        roster_insert bob@example.com subscription both
        roster_insert alice@example.com name "Alice R" subscription both
        chatlist_nick_push bob@example.com Bobby
        chatlist_nick_push alice@example.com Ally
        set names [by_jid [c chatlist get] name]
        list [dict get $names bob@example.com] [dict get $names alice@example.com] \
            [dict get [c author get -chat bob@example.com] bob@example.com]
    } -result {Bobby {Alice R} Bobby}

test chatlist-nick-change-reemits-the-row {a contact's new nickname re-emits their row with it; a nickname from someone with no row emits nothing} \
    {*}$chatlist_common \
    -body {
        roster_insert bob@example.com subscription both
        set ::evs {}
        tacky listen chatlist <Item> {apply {{ev} {
            lappend ::evs item [dict get $ev -jid] [dict get [dict get $ev -item] name]
        }}}
        tacky listen chatlist <Remove> {apply {{ev} { lappend ::evs remove [dict get $ev -jid] }}}
        chatlist_nick_push bob@example.com Bobby
        chatlist_nick_push bob@example.com Robert
        chatlist_nick_push nobody@example.com Ghost
        set ::evs
    } -result {item bob@example.com Bobby item bob@example.com Robert}

test chatlist-pm-row {a MUC PM row names its room, nick and the room's bookmark name, and the nick stands in for the name} \
    {*}$chatlist_common \
    -body {
        bookmark_insert room@muc.example.com name "Room B"
        chatlist_chat_insert room@muc.example.com/alice
        chatlist_chat_insert other@muc.example.com/bob
        chatlist_chat_insert stranger@example.com
        set entries [by_jid [c chatlist get]]
        set out {}
        foreach jid {room@muc.example.com/alice other@muc.example.com/bob} {
            set e [dict get $entries $jid]
            lappend out [dict get $e pm] [dict get $e groupchat] [dict get $e room] \
                [dict get $e nick] [dict get $e room_name] [dict get $e name]
        }
        set s [dict get $entries stranger@example.com]
        set r [dict get $entries room@muc.example.com?join]
        lappend out [dict get $s pm] [dict exists $s room] [dict get $r pm] [dict exists $r room_name]
    } -result {1 0 room@muc.example.com?join alice {Room B} alice 1 0 other@muc.example.com?join bob {} bob 0 0 0 0}

test chatlist-roster-groups {roster entries include the groups field} \
    {*}$chatlist_common \
    -body {
        roster_insert alice@example.com name Alice groups {Friends Work}
        dict get [lindex [c chatlist get] 0] groups
    } -result {Friends Work}

test chatlist-bookmark-fields {bookmark entries carry autojoin, nick, password, room_state} \
    {*}$chatlist_common \
    -body {
        bookmark_insert room@muc.example.com name Room \
            autojoin 1 nick me password pw
        set bm [lindex [c chatlist get] 0]
        list [dict get $bm autojoin] [dict get $bm nick] \
            [dict get $bm password] [dict get $bm room_state]
    } -result {1 me pw idle}

test chatlist-changed-on-clear {wholesale source replacement emits <Changed>} \
    {*}$chatlist_common \
    -body {
        set got 0
        tacky listen chatlist <Changed> \
            {apply {{args} { incr ::got }}}
        c bus publish roster:<Changed> -action clear
        c bus publish bookmarks:<Changed> -action clear
        set got
    } -result {2}

test chatlist-item-roster-add {roster add funnels one <Item> with source roster} \
    {*}$chatlist_common \
    -body {
        roster_insert alice@example.com name "Alice R"
        set evs {}
        tacky listen chatlist <Item> \
            {apply {{ev} {
                set item [dict get $ev -item]
                lappend ::evs [dict get $ev -jid] [dict get $item source] \
                    [dict get $item name]
            }}}
        c bus publish roster:<Changed> -action add -jid alice@example.com
        set evs
    } -result {alice@example.com roster {Alice R}}

test chatlist-roster-remove-to-free {removing a contact with history re-emits as source=free} \
    {*}$chatlist_common \
    -body {
        chatlist_chat_insert alice@example.com
        roster_insert alice@example.com name Alice
        roster_delete alice@example.com
        set evs {}
        tacky listen chatlist <Item> \
            {apply {{ev} { lappend ::evs item \
                [dict get [dict get $ev -item] source] }}}
        tacky listen chatlist <Remove> \
            {apply {{ev} { lappend ::evs remove }}}
        c bus publish roster:<Changed> -action remove -jid alice@example.com
        set evs
    } -result {item free}

test chatlist-roster-remove-gone {removing a contact with no history emits <Remove>} \
    {*}$chatlist_common \
    -body {
        roster_insert bob@example.com name Bob
        roster_delete bob@example.com
        set evs {}
        tacky listen chatlist <Item> \
            {apply {{ev} { lappend ::evs item }}}
        tacky listen chatlist <Remove> \
            {apply {{ev} { lappend ::evs remove [dict get $ev -jid] }}}
        c bus publish roster:<Changed> -action remove -jid bob@example.com
        set evs
    } -result {remove bob@example.com}

test chatlist-item-bookmark-add {bookmark add funnels one <Item> with ?join and source bookmarks} \
    {*}$chatlist_common \
    -body {
        bookmark_insert room@muc.example.com name "Room B"
        set evs {}
        tacky listen chatlist <Item> \
            {apply {{ev} {
                set item [dict get $ev -item]
                lappend ::evs [dict get $ev -jid] \
                    [dict get $item jid] [dict get $item source]
            }}}
        c bus publish bookmarks:<Changed> -action add -jid room@muc.example.com
        set evs
    } -result {room@muc.example.com?join room@muc.example.com?join bookmarks}

test chatlist-remove-bookmark-gone {removing a bookmark with no history emits <Remove> for ?join} \
    {*}$chatlist_common \
    -body {
        bookmark_insert room@muc.example.com name Room
        c bookmarks Delete room@muc.example.com
        set evs {}
        tacky listen chatlist <Remove> \
            {apply {{ev} { lappend ::evs [dict get $ev -jid] }}}
        c bus publish bookmarks:<Changed> -action remove -jid room@muc.example.com
        set evs
    } -result {room@muc.example.com?join}

test chatlist-chats-updated-item {chats:<Updated> emits <Item>, not <RecentTop>, with fresh activity} \
    {*}$chatlist_common \
    -body {
        set ts [clock microseconds]
        chatlist_chat_insert alice@example.com timestamp $ts
        set ev {}
        tacky listen chatlist <Item> \
            {apply {{e} { set ::ev $e }}}
        c bus publish chats:<Updated> -jid alice@example.com
        set item [dict get $ev -item]
        list [dict get $ev -jid] [dict get $item source] \
            [expr {[dict get $item last_activity] == $ts}]
    } -result {alice@example.com free 1}

test chatlist-roomstate-funnel {a room_state change funnels as a single <Item> carrying room_state} \
    {*}$chatlist_common \
    -body {
        bookmark_insert room@muc.example.com name Room autojoin 1
        set states {}
        tacky listen chatlist <Item> \
            {apply {{ev} {
                if {[dict get $ev -jid] eq "room@muc.example.com?join"} {
                    lappend ::states [dict get [dict get $ev -item] room_state]
                }
            }}}
        c bus publish muc:<Error> -jid room@muc.example.com \
            -error registration-required -stanza {}
        lindex $states end
    } -result {error}

# --- The newest message rides along, for the list to preview -----------------

test chatlist-last-message {an entry carries its newest message whole; a quiet contact has none} \
    {*}$chatlist_common \
    -body {
        chatlist_chat_insert alice@example.com timestamp 100 body first
        chatlist_chat_insert alice@example.com timestamp 200 body latest
        roster_insert alice@example.com name Alice
        roster_insert quiet@example.com name Quiet
        set entries [by_jid [c chatlist get]]
        set alice [dict get $entries alice@example.com]
        set tail [dict get $alice last_message]
        list [dict get $tail timestamp] [dict get $tail content] \
            [dict get $tail is_outgoing] [dict get $alice last_activity] \
            [dict exists [dict get $entries quiet@example.com] last_message]
    } -result {200 {type text body latest} 0 200 0}

test chatlist-me-text-localpart {a /me tail names a 1:1 peer with no name by the local part, a named one by the name, a room sender by the nick, our own by the table (since 1.2.17)} \
    {*}$chatlist_common \
    -body {
        chatlist_chat_insert hornylove@another.im timestamp 100 \
            from_jid hornylove@another.im body "/me bites"
        chatlist_chat_insert alice@example.com timestamp 100 \
            from_jid alice@example.com body "/me waves"
        roster_insert alice@example.com name Alice
        chatlist_chat_insert me@example.com timestamp 100 \
            from_jid user@test.example.com body "/me hums"
        bookmark_insert room@conf.example.com
        chatlist_chat_insert room@conf.example.com?join timestamp 100 \
            from_jid room@conf.example.com/mira body "/me nods"
        set entries [by_jid [c chatlist get]]
        lmap jid {hornylove@another.im alice@example.com me@example.com room@conf.example.com?join} {
            dict get [dict get [dict get $entries $jid] last_message] me_text
        }
    } -result {{* hornylove bites} {* Alice waves} {* user@test.example.com hums} {* mira nods}}

test chatlist-last-message-per-chat {get picks each chat's own tail in one pass} \
    {*}$chatlist_common \
    -body {
        chatlist_chat_insert alice@example.com timestamp 300 body a-new
        chatlist_chat_insert alice@example.com timestamp 100 body a-old
        chatlist_chat_insert bob@example.com timestamp 200 body b-only
        set out {}
        dict for {jid e} [by_jid [c chatlist get]] {
            lappend out $jid [dict get [dict get $e last_message] content body]
        }
        lsort -stride 2 $out
    } -result {alice@example.com a-new bob@example.com b-only}

test chatlist-last-message-skips-hole {a tail hole is not a message and never previews} \
    {*}$chatlist_common \
    -body {
        chatlist_chat_insert alice@example.com timestamp 100 body real server_id s1
        c message messagestore hole add alice@example.com newer 100
        set e [lindex [c chatlist get] 0]
        list [dict get $e last_activity] \
            [dict get [dict get $e last_message] content body]
    } -result {100 real}

test chatlist-item-carries-last-message {the event path resolves the tail the same way} \
    {*}$chatlist_common \
    -body {
        chatlist_chat_insert alice@example.com timestamp 100 body old
        chatlist_chat_insert alice@example.com timestamp 200 body new
        set ev {}
        tacky listen chatlist <Item> \
            {apply {{e} { set ::ev $e }}}
        c bus publish chats:<Updated> -jid alice@example.com
        dict get [dict get [dict get $ev -item] last_message] content body
    } -result {new}

test chatlist-edit-of-tail-reemits {editing the tail message re-emits the entry with the new body} \
    {*}$chatlist_common \
    -body {
        chatlist_chat_insert alice@example.com timestamp 100 body old server_id sid1
        c message messagestore applyEdit alice@example.com sid1 fixed "<xml/>" 150 \
            {encryption "" sender_fp ""}
        set bodies {}
        tacky listen chatlist <Item> \
            {apply {{e} {
                lappend ::bodies [dict get [dict get [dict get $e -item] last_message] content body]
            }}}
        set msg [c message messagestore lastMessage alice@example.com]
        c bus publish message:<Edited> -jid alice@example.com -message $msg
        set bodies
    } -result {fixed}

test chatlist-edit-of-older-is-silent {a change behind the tail changes nothing a list shows} \
    {*}$chatlist_common \
    -body {
        chatlist_chat_insert alice@example.com timestamp 100 body old server_id sid1
        chatlist_chat_insert alice@example.com timestamp 200 body tail
        set n 0
        tacky listen chatlist <Item> \
            {apply {{e} { incr ::n }}}
        set msg [lindex [c message messagestore get ids alice@example.com 100] 0]
        c bus publish message:<Edited> -jid alice@example.com -message $msg
        c bus publish message:<Retracted> -jid alice@example.com -timestamp 100
        c bus publish message:<Status> -jid alice@example.com -timestamp 100 \
            -remote_status read
        set n
    } -result {0}

test chatlist-retract-of-tail-reemits {retracting the tail re-emits a tombstone entry} \
    {*}$chatlist_common \
    -body {
        chatlist_chat_insert alice@example.com timestamp 100 body gone server_id sid1
        c message messagestore applyRetract alice@example.com sid1
        set got {}
        tacky listen chatlist <Item> \
            {apply {{e} {
                set m [dict get [dict get $e -item] last_message]
                lappend ::got [dict get $m retracted] [dict exists $m content]
            }}}
        c bus publish message:<Retracted> -jid alice@example.com -timestamp 100
        set got
    } -result {1 0}

test chatlist-status-of-tail-reemits {a delivery mark on the tail re-emits it with the mark} \
    {*}$chatlist_common \
    -body {
        chatlist_chat_insert alice@example.com timestamp 100 body mine own_id oid1
        c message messagestore markRemoteStatus alice@example.com oid1 read
        set got {}
        tacky listen chatlist <Item> \
            {apply {{e} {
                lappend ::got [dict get [dict get [dict get $e -item] last_message] remote_status]
            }}}
        c bus publish message:<Status> -jid alice@example.com -timestamp 100 \
            -remote_status read
        set got
    } -result {read}

test chatlist-status-of-captioned-tail-reemits {a read mark on a picture whose caption is folded into it re-emits the row (libtacky #14)} \
    {*}$chatlist_common \
    -body {
        # Our picture at 100 and its XEP-0367 caption at 200, folded into
        # it: the chat list's row is the picture's, the newest stamp the
        # caption's. The peer's displayed marker names the picture.
        chatlist_chat_insert alice@example.com timestamp 100 body "" own_id oid1 \
            remote_status delivered \
            attachments [list [dict create url https://up.example/p.jpg type image mime image/jpeg name p.jpg]]
        chatlist_chat_insert alice@example.com timestamp 200 body cap own_id oid2 \
            remote_status delivered attach_to oid1
        c message messagestore foldCaption alice@example.com 200 100
        set got {}
        tacky listen chatlist <Item> \
            {apply {{e} {
                set m [dict get [dict get $e -item] last_message]
                lappend ::got [dict get $m timestamp] [dict get $m remote_status]
            }}}
        foreach r [c message messagestore markRemoteStatus alice@example.com oid1 read] {
            c bus publish message:<Status> -jid alice@example.com \
                -timestamp [dict get $r timestamp] -remote_status read
        }
        set got
    } -result {100 read}

test chatlist-confirm-reemits-at-new-slot {a confirmation that moved the tail row is judged where it landed} \
    {*}$chatlist_common \
    -body {
        chatlist_chat_insert alice@example.com timestamp 100 body mine own_id oid1 \
            server_status pending
        # The server's echo lands at 150: the pending row moves there.
        chatlist_chat_insert alice@example.com timestamp 150 body mine own_id oid1 \
            server_id srv1
        set got {}
        tacky listen chatlist <Item> \
            {apply {{e} {
                set m [dict get [dict get $e -item] last_message]
                lappend ::got [dict get $m timestamp] [dict get $m server_status]
            }}}
        c bus publish message:<Confirmed> -jid alice@example.com \
            -timestamp 100 -newtimestamp 150 -server_status ""
        set got
    } -result {150 {}}

# --- Pinned chats: a device-local order over the top of the list -------------

test chatlist-pinned-default-zero {every entry carries pinned, 0 when nothing is pinned} \
    {*}$chatlist_common \
    -body {
        roster_insert alice@example.com name Alice
        bookmark_insert room@muc.example.com name Room
        chatlist_chat_insert stranger@example.com
        by_jid [c chatlist get] pinned
    } -result {alice@example.com 0 room@muc.example.com?join 0 stranger@example.com 0}

test chatlist-pin-orders {pins count from 1 in the order they were made} \
    {*}$chatlist_common \
    -body {
        roster_insert alice@example.com name Alice
        roster_insert bob@example.com name Bob
        bookmark_insert room@muc.example.com name Room
        c chatlist pin -jid bob@example.com
        c chatlist pin -jid room@muc.example.com?join
        by_jid [c chatlist get] pinned
    } -result {alice@example.com 0 bob@example.com 1 room@muc.example.com?join 2}

test chatlist-pin-twice-keeps-place {pinning a pinned chat again leaves the order alone} \
    {*}$chatlist_common \
    -body {
        roster_insert alice@example.com name Alice
        roster_insert bob@example.com name Bob
        c chatlist pin -jid alice@example.com
        c chatlist pin -jid bob@example.com
        c chatlist pin -jid alice@example.com
        by_jid [c chatlist get] pinned
    } -result {alice@example.com 1 bob@example.com 2}

test chatlist-unpin-closes-the-gap {unpinning moves the chats behind it up} \
    {*}$chatlist_common \
    -body {
        roster_insert alice@example.com name Alice
        roster_insert bob@example.com name Bob
        roster_insert cy@example.com name Cy
        c chatlist pin -jid alice@example.com
        c chatlist pin -jid bob@example.com
        c chatlist pin -jid cy@example.com
        c chatlist unpin -jid alice@example.com
        by_jid [c chatlist get] pinned
    } -result {alice@example.com 0 bob@example.com 1 cy@example.com 2}

test chatlist-pin-emits-every-pinned-item {a pin change re-emits each chat whose place moved} \
    {*}$chatlist_common \
    -body {
        roster_insert alice@example.com name Alice
        roster_insert bob@example.com name Bob
        c chatlist pin -jid alice@example.com
        c chatlist pin -jid bob@example.com
        set evs {}
        tacky listen chatlist <Item> \
            {apply {{ev} {
                lappend ::evs [dict get $ev -jid] [dict get [dict get $ev -item] pinned]
            }}}
        c chatlist unpin -jid alice@example.com
        lsort -stride 2 $evs
    } -result {alice@example.com 0 bob@example.com 1}

test chatlist-pin-item-path-carries-pinned {the event path reads the same order as get} \
    {*}$chatlist_common \
    -body {
        chatlist_chat_insert alice@example.com timestamp 100 body a
        c chatlist pin -jid alice@example.com
        set ev {}
        tacky listen chatlist <Item> \
            {apply {{e} { set ::ev $e }}}
        c bus publish chats:<Updated> -jid alice@example.com
        dict get [dict get $ev -item] pinned
    } -result {1}

test chatlist-pin-unknown-chat-refused {a chat the list has no row for cannot be pinned} \
    {*}$chatlist_common \
    -body {
        catch {c chatlist pin -jid nobody@example.com} err
        set err
    } -result {no such chat: nobody@example.com}

test chatlist-pin-needs-jid {pin without a chat is an error, not a silent no-op} \
    {*}$chatlist_common \
    -body {
        catch {c chatlist pin} err
        set err
    } -result {chatlist pin/unpin needs -jid}

test chatlist-unpin-unpinned-is-quiet {unpinning a chat that was not pinned changes nothing} \
    {*}$chatlist_common \
    -body {
        roster_insert alice@example.com name Alice
        set n 0
        tacky listen chatlist <Item> \
            {apply {{e} { incr ::n }}}
        c chatlist unpin -jid alice@example.com
        list $n [by_jid [c chatlist get] pinned]
    } -result {0 {alice@example.com 0}}

# move -jid J -place N: the pinned chat to place N, the others shifting.
proc chatlist_pin_four {} {
    foreach who {alice bob cy dan} {
        roster_insert $who@example.com name $who
        c chatlist pin -jid $who@example.com
    }
}

test chatlist-move-up {a pinned chat moved up takes the place, the ones it passes shift down; the pin list is answered} \
    {*}$chatlist_common \
    -body {
        chatlist_pin_four
        set got [c chatlist move -jid cy@example.com -place 1]
        list $got [by_jid [c chatlist get] pinned]
    } -result {{cy@example.com alice@example.com bob@example.com dan@example.com} {alice@example.com 2 bob@example.com 3 cy@example.com 1 dan@example.com 4}}

test chatlist-move-down {a pinned chat moved down takes the place, the ones it passes shift up} \
    {*}$chatlist_common \
    -body {
        chatlist_pin_four
        c chatlist move -jid alice@example.com -place 3
        by_jid [c chatlist get] pinned
    } -result {alice@example.com 3 bob@example.com 1 cy@example.com 2 dan@example.com 4}

test chatlist-move-to-the-foot {a move to the last place puts the chat at the foot} \
    {*}$chatlist_common \
    -body {
        chatlist_pin_four
        c chatlist move -jid bob@example.com -place 4
    } -result {alice@example.com cy@example.com dan@example.com bob@example.com}

test chatlist-move-clamps {a place before the first is the first, one past the foot the foot} \
    {*}$chatlist_common \
    -body {
        chatlist_pin_four
        list [c chatlist move -jid dan@example.com -place 0] \
            [c chatlist move -jid dan@example.com -place -5] \
            [c chatlist move -jid alice@example.com -place 99]
    } -result {{dan@example.com alice@example.com bob@example.com cy@example.com} {dan@example.com alice@example.com bob@example.com cy@example.com} {dan@example.com bob@example.com cy@example.com alice@example.com}}

test chatlist-move-same-place-is-quiet {a move to the place the chat has (or a clamp back to it) changes nothing, emits nothing and writes nothing to the sync store} \
    {*}$chatlist_common \
    -body {
        chatlist_pin_four
        set before [[c sync tier open] own_list chatpin/]
        set n 0
        tacky listen chatlist <Item> \
            {apply {{e} { incr ::n }}}
        c chatlist move -jid bob@example.com -place 2
        c chatlist move -jid dan@example.com -place 7
        c chatlist move -jid alice@example.com -place 0
        list $n [expr {[[c sync tier open] own_list chatpin/] eq $before}] [c setting get -key chatlist_pinned]
    } -result {0 1 {alice@example.com bob@example.com cy@example.com dan@example.com}}

test chatlist-move-emits-every-moved-row {a move re-emits each pinned row whose place moved, once, with its new place, and writes the moved chat's weight alone to the sync store} \
    {*}$chatlist_common \
    -body {
        chatlist_pin_four
        set before [[c sync tier open] own_list chatpin/]
        set evs {}
        tacky listen chatlist <Item> \
            {apply {{ev} {
                lappend ::evs [dict get $ev -jid] [dict get [dict get $ev -item] pinned]
            }}}
        c chatlist move -jid dan@example.com -place 2
        set after [[c sync tier open] own_list chatpin/]
        list $evs [lmap {k e} $after { if {[dict get $before $k] eq $e} continue; string cat $k }]
    } -result {{bob@example.com 3 cy@example.com 4 dan@example.com 2} chatpin/dan@example.com}

test chatlist-move-not-pinned-refused {a chat that is not pinned cannot be moved; nothing changes} \
    {*}$chatlist_common \
    -body {
        chatlist_pin_four
        roster_insert erin@example.com name Erin
        list [catch {c chatlist move -jid erin@example.com -place 1} err] $err \
            [c setting get -key chatlist_pinned]
    } -result {1 {not pinned: erin@example.com} {alice@example.com bob@example.com cy@example.com dan@example.com}}

test chatlist-move-unknown-chat-refused {a chat the list has no row for cannot be moved, pinned or not} \
    {*}$chatlist_common \
    -body {
        chatlist_pin_four
        c setting set -key chatlist_pinned -value {alice@example.com ghost@example.com bob@example.com}
        list [catch {c chatlist move -jid nobody@example.com -place 1} e1] $e1 \
            [catch {c chatlist move -jid ghost@example.com -place 1} e2] $e2
    } -result {1 {no such chat: nobody@example.com} 1 {no such chat: ghost@example.com}}

test chatlist-move-counts-rowless-pins {places count a pinned chat with no row here, as `pinned` does} \
    {*}$chatlist_common \
    -body {
        roster_insert alice@example.com name Alice
        roster_insert bob@example.com name Bob
        c setting set -key chatlist_pinned -value {alice@example.com ghost@example.com bob@example.com}
        set got [c chatlist move -jid bob@example.com -place 2]
        list $got [by_jid [c chatlist get] pinned]
    } -result {{alice@example.com bob@example.com ghost@example.com} {alice@example.com 1 bob@example.com 2}}

test chatlist-move-emits-no-remove-for-a-rowless-pin {a move tells nothing of a chat pinned on another device that has no row here: no <Remove>, no <Item>} \
    {*}$chatlist_common \
    -body {
        roster_insert alice@example.com name Alice
        roster_insert bob@example.com name Bob
        c setting set -key chatlist_pinned -value {alice@example.com ghost@example.com bob@example.com}
        set evs {}
        tacky listen chatlist <Item> \
            {apply {{ev} { lappend ::evs item [dict get $ev -jid] }}}
        tacky listen chatlist <Remove> \
            {apply {{ev} { lappend ::evs remove [dict get $ev -jid] }}}
        c chatlist move -jid bob@example.com -place 1
        set evs
    } -result {item alice@example.com item bob@example.com}

test chatlist-move-on-a-locked-store-writes-nothing {with the store locked (settings unreadable and unwritable) a move fails with the store's error and writes nothing} \
    {*}$chatlist_common \
    -body {
        chatlist_pin_four
        set real [lindex [info commands ::c.setting] 0]
        rename $real ::chatlist_real_setting
        proc $real {args} { error "store is locked" }
        set code [catch {c chatlist move -jid bob@example.com -place 1} err]
        rename $real {}
        rename ::chatlist_real_setting $real
        list $code $err [c setting get -key chatlist_pinned]
    } -result {1 {store is locked} {alice@example.com bob@example.com cy@example.com dan@example.com}}

test chatlist-move-needs-jid-and-place {move without a chat, or without an integer place, is an error} \
    {*}$chatlist_common \
    -body {
        chatlist_pin_four
        catch {c chatlist move -place 1} e1
        catch {c chatlist move -jid alice@example.com} e2
        catch {c chatlist move -jid alice@example.com -place two} e3
        list $e1 $e2 $e3
    } -result {{chatlist move needs -jid} {chatlist move needs -place, an integer} {chatlist move needs -place, an integer}}

test chatlist-pins-live-in-the-account-setting {the order is the account's chatlist_pinned setting} \
    {*}$chatlist_common \
    -body {
        roster_insert alice@example.com name Alice
        roster_insert bob@example.com name Bob
        c chatlist pin -jid bob@example.com
        c chatlist pin -jid alice@example.com
        c setting get -key chatlist_pinned
    } -result {bob@example.com alice@example.com}

# --- closed: the chat leaves the list until a new message or a reopen ------

test chatlist-closed-default-zero {every entry carries closed, 0 when nothing was closed} \
    {*}$chatlist_common \
    -body {
        roster_insert alice@example.com name Alice
        chatlist_chat_insert stranger@example.com
        by_jid [c chatlist get] closed
    } -result {alice@example.com 0 stranger@example.com 0}

test chatlist-close-keeps-the-row-and-marks-it {a closed contact keeps its row, source and history, with closed 1} \
    {*}$chatlist_common \
    -body {
        roster_insert alice@example.com name Alice
        chatlist_chat_insert alice@example.com timestamp 100 body hi
        set evs {}
        tacky listen chatlist <Item> \
            {apply {{ev} {
                set item [dict get $ev -item]
                lappend ::evs [dict get $ev -jid] [dict get $item closed] [dict get $item source]
            }}}
        tacky listen chatlist <Remove> {apply {{ev} { lappend ::evs remove }}}
        c chatlist close -jid alice@example.com
        set e [dict get [by_jid [c chatlist get]] alice@example.com]
        list $evs [dict get $e closed] [dict get $e source] [dict get $e last_activity]
    } -result {{alice@example.com 1 roster} 1 roster 100}

test chatlist-close-room-and-free-chat {a room and a chat with a stranger close the same way} \
    {*}$chatlist_common \
    -body {
        bookmark_insert room@muc.example.com name Room
        chatlist_chat_insert stranger@example.com
        c chatlist close -jid room@muc.example.com?join
        c chatlist close -jid stranger@example.com
        by_jid [c chatlist get] closed
    } -result {room@muc.example.com?join 1 stranger@example.com 1}

test chatlist-closed-live-in-the-account-setting {the closed chats are the account's chatlist_closed setting, device-local} \
    {*}$chatlist_common \
    -body {
        roster_insert alice@example.com name Alice
        roster_insert bob@example.com name Bob
        c chatlist close -jid bob@example.com
        c chatlist close -jid alice@example.com
        c chatlist close -jid bob@example.com
        c setting get -key chatlist_closed
    } -result {bob@example.com alice@example.com}

test chatlist-close-twice-is-quiet {closing a closed chat again emits nothing} \
    {*}$chatlist_common \
    -body {
        roster_insert alice@example.com name Alice
        c chatlist close -jid alice@example.com
        set n 0
        tacky listen chatlist <Item> {apply {{e} { incr ::n }}}
        c chatlist close -jid alice@example.com
        set n
    } -result {0}

test chatlist-close-unknown-chat-refused {a chat the list has no row for cannot be closed} \
    {*}$chatlist_common \
    -body {
        catch {c chatlist close -jid nobody@example.com} err
        list $err [c setting get -key chatlist_closed]
    } -result {{no such chat: nobody@example.com} {}}

test chatlist-close-needs-jid {close and reopen without a chat are errors} \
    {*}$chatlist_common \
    -body {
        catch {c chatlist close} a
        catch {c chatlist reopen -jid ""} b
        list $a $b
    } -result {{chatlist close needs -jid} {chatlist reopen needs -jid}}

test chatlist-reopen-brings-it-back {reopen clears the mark and re-emits the row} \
    {*}$chatlist_common \
    -body {
        roster_insert alice@example.com name Alice
        c chatlist close -jid alice@example.com
        set evs {}
        tacky listen chatlist <Item> \
            {apply {{ev} { lappend ::evs [dict get [dict get $ev -item] closed] }}}
        c chatlist reopen -jid alice@example.com
        list $evs [by_jid [c chatlist get] closed] [c setting get -key chatlist_closed]
    } -result {0 {alice@example.com 0} {}}

test chatlist-reopen-open-chat-is-quiet {reopening a chat that was not closed emits nothing} \
    {*}$chatlist_common \
    -body {
        roster_insert alice@example.com name Alice
        set n 0
        tacky listen chatlist <Item> {apply {{e} { incr ::n }}}
        c chatlist reopen -jid alice@example.com
        set n
    } -result {0}

test chatlist-new-message-reopens {chats:<Updated> -- a new message, ours or theirs -- clears closed} \
    {*}$chatlist_common \
    -body {
        roster_insert alice@example.com name Alice
        chatlist_chat_insert alice@example.com timestamp 100 body a
        c chatlist close -jid alice@example.com
        set ev {}
        tacky listen chatlist <Item> {apply {{e} { set ::ev $e }}}
        c bus publish chats:<Updated> -jid alice@example.com
        list [dict get [dict get $ev -item] closed] [c setting get -key chatlist_closed]
    } -result {0 {}}

test chatlist-stored-message-reopens-backfill-does-not {a newer stored message reopens the chat; an older backfilled one leaves it closed} \
    {*}$chatlist_common \
    -body {
        chatlist_chat_insert stranger@example.com timestamp 2000 body b
        update
        c chatlist close -jid stranger@example.com
        chatlist_chat_insert stranger@example.com timestamp 1000 body old own_id x1
        update
        set after_backfill [dict get [by_jid [c chatlist get] closed] stranger@example.com]
        chatlist_chat_insert stranger@example.com timestamp 3000 body new own_id x2
        update
        list $after_backfill [dict get [by_jid [c chatlist get] closed] stranger@example.com]
    } -result {1 0}

test chatlist-draft-or-mute-keeps-closed {a draft or a mute from another device does not reopen a closed chat} \
    {*}$chatlist_common \
    -body {
        roster_insert alice@example.com name Alice
        c chatlist close -jid alice@example.com
        c bus publish chats:<Draft> -jid alice@example.com
        c bus publish notify:<Settings> -jid alice@example.com
        by_jid [c chatlist get] closed
    } -result {alice@example.com 1}

test chatlist-json-closed-typed {closed goes over the wire as a boolean} \
    -setup {package require tacky::core::wire} \
    -body {
        ::tacky::core::wire::jsonify convert chatlist/<Item> [dict create jid a@b item [dict create \
            jid a@b closed 1]]
    } -result {{"jid":"a@b","item":{"jid":"a@b","closed":true}}}

test chatlist-json-pinned-typed {pinned goes over the wire as a number} \
    -setup {package require tacky::core::wire} \
    -body {
        ::tacky::core::wire::jsonify convert chatlist/<Item> [dict create jid a@b item [dict create \
            jid a@b unread 0 last_activity 0 pinned 2]]
    } -result {{"jid":"a@b","item":{"jid":"a@b","unread":0,"last_activity":0,"pinned":2}}}

# --- On the JSON wire, the tail is a typed message, nested --------------------

test chatlist-json-last-message-typed {a chat entry's last_message is typed as a message, nested} \
    -setup {package require tacky::core::wire} \
    -body {
        ::tacky::core::wire::jsonify convert chatlist/<Item> [dict create jid a@b item [dict create \
            jid a@b unread 2 last_activity 1700 \
            last_message [dict create timestamp 1700 is_outgoing 1 retracted 0 \
                content {type text body hi}]]]
    } -result {{"jid":"a@b","item":{"jid":"a@b","unread":2,"last_activity":1700,"last_message":{"timestamp":1700,"is_outgoing":true,"retracted":false,"content":{"type":"text","body":"hi"}}}}}

test chatlist-json-no-last-message {a chat with no history has no last_message key, not a null} \
    -setup {package require tacky::core::wire} \
    -body {
        ::tacky::core::wire::jsonify convert chatlist/get [list [dict create jid a@b last_activity 0 unread 0]]
    } -result {[{"jid":"a@b","last_activity":0,"unread":0}]}

# --- callable: the peer advertised the audio call the calls module places ---

# The disco#info of a client that takes calls, and of one that only types.
proc calling_disco {} {
    j query -ns http://jabber.org/protocol/disco#info {
        j identity -category client -type phone -name Conversations
        foreach f {
            urn:xmpp:jingle:1 urn:xmpp:jingle:apps:rtp:1 urn:xmpp:jingle:apps:rtp:audio
            urn:xmpp:jingle:apps:dtls:0 urn:xmpp:jingle:transports:ice-udp:1
            urn:xmpp:jingle-message:0 urn:xmpp:receipts
        } { j feature -var $f }
    }
}
proc textonly_disco {} {
    j query -ns http://jabber.org/protocol/disco#info {
        j identity -category client -type pc -name Notepad
        j feature -var urn:xmpp:receipts
    }
}

# Available presence from a full JID carrying the hash of a disco query,
# then the disco#info answer the hash provokes (none when the hash is
# already known). -answer 0 leaves the hash unresolved.
proc presence_with_caps {from query args} {
    set opts [dict merge {-answer 1 -show ""} $args]
    set ver [c.caps HashDiscoQuery $query]
    set show [dict get $opts -show]
    c.conn feed [j presence -from $from {
        if {$show ne ""} { j show -body $show }
        j c -ns http://jabber.org/protocol/caps -hash sha-1 -node http://example.test -ver $ver
    }]
    if {![dict get $opts -answer]} return
    set asked [lindex [c.conn get_written] end]
    if {[llength [xsearch $asked query -ns http://jabber.org/protocol/disco#info]] > 0} {
        c.conn feed [j iq -type result -from $from -id [xsearch $asked -get @id] {
            j #as-is $query
        }]
    }
}

test chatlist-callable-with-jingle-caps {a contact whose resource resolved to the Jingle set is callable} \
    {*}$chatlist_common \
    -body {
        roster_insert alice@example.com name Alice
        presence_with_caps alice@example.com/phone [calling_disco]
        by_jid [c chatlist get] callable
    } -result {alice@example.com 1}

test chatlist-callable-without-jingle-message {a contact whose caps hold Jingle calls and not XEP-0353, which a client need not announce, is callable (issue #133)} \
    {*}$chatlist_common \
    -body {
        roster_insert alice@example.com name Alice
        set disco [calling_disco]
        dict set disco children [lmap k [dict get $disco children] {
            if {[xsearch $k -get @var] eq "urn:xmpp:jingle-message:0"} continue
            set k
        }]
        presence_with_caps alice@example.com/pc $disco
        by_jid [c chatlist get] callable
    } -result {alice@example.com 1}

test chatlist-callable-text-only-client {a contact whose caps hold no Jingle is not} \
    {*}$chatlist_common \
    -body {
        roster_insert bob@example.com name Bob
        roster_insert cy@example.com name Cy
        presence_with_caps bob@example.com/pc [textonly_disco]
        # Online, but saying nothing about itself.
        c.conn feed [j presence -from cy@example.com/pc]
        by_jid [c chatlist get] callable
    } -result {bob@example.com 0 cy@example.com 0}

test chatlist-callable-offline-is-unknown {a contact with nothing online is not callable, nor is a stranger chat} \
    {*}$chatlist_common \
    -body {
        roster_insert alice@example.com name Alice
        chatlist_chat_insert stranger@example.com
        by_jid [c chatlist get] callable
    } -result {alice@example.com 0 stranger@example.com 0}

test chatlist-callable-unresolved-hash-waits {a hash still being resolved counts for nothing until the answer lands} \
    {*}$chatlist_common \
    -body {
        roster_insert alice@example.com name Alice
        presence_with_caps alice@example.com/phone [calling_disco] -answer 0
        set before [by_jid [c chatlist get] callable]
        set evs {}
        tacky listen chatlist <Item> \
            {apply {{ev} {
                lappend ::evs [dict get $ev -jid] [dict get [dict get $ev -item] callable]
            }}}
        set asked [lindex [c.conn get_written] end]
        c.conn feed [j iq -type result -from alice@example.com/phone -id [xsearch $asked -get @id] {
            j #as-is [calling_disco]
        }]
        list $before $evs [by_jid [c chatlist get] callable]
    } -result {{alice@example.com 0} {alice@example.com 1} {alice@example.com 1}}

test chatlist-callable-room-never {a room is never callable, whatever its occupants run, and its bare JID is no chat} \
    {*}$chatlist_common \
    -body {
        bookmark_insert room@muc.example.com name Room
        set evs {}
        tacky listen chatlist <Item> {apply {{ev} { lappend ::evs item [dict get $ev -jid] }}}
        tacky listen chatlist <Remove> {apply {{ev} { lappend ::evs remove [dict get $ev -jid] }}}
        presence_with_caps room@muc.example.com/caller [calling_disco]
        list [by_jid [c chatlist get] callable] $evs
    } -result {{room@muc.example.com?join 0} {}}

test chatlist-callable-muc-pm-never {a MUC PM has a nick where the device would be} \
    {*}$chatlist_common \
    -body {
        chatlist_chat_insert room@muc.example.com/caller
        presence_with_caps room@muc.example.com/caller [calling_disco]
        by_jid [c chatlist get] callable
    } -result {room@muc.example.com/caller 0}

test chatlist-callable-any-one-resource {one calling device among text-only ones is enough, and its leaving takes it away} \
    {*}$chatlist_common \
    -body {
        roster_insert alice@example.com name Alice
        presence_with_caps alice@example.com/pc [textonly_disco]
        set only_pc [by_jid [c chatlist get] callable]
        presence_with_caps alice@example.com/phone [calling_disco]
        set both [by_jid [c chatlist get] callable]
        set evs {}
        tacky listen chatlist <Item> \
            {apply {{ev} { lappend ::evs [dict get [dict get $ev -item] callable] }}}
        c.conn feed [j presence -from alice@example.com/phone -type unavailable]
        list $only_pc $both $evs [by_jid [c chatlist get] callable]
    } -result {{alice@example.com 0} {alice@example.com 1} 0 {alice@example.com 0}}

# The first presence lands before its hash resolves, so the dot comes
# first (callable still 0) and the caps a moment later.
test chatlist-callable-flip-reemits-once {a caps change re-emits the entry, a show change too, a repeat of the same presence not} \
    {*}$chatlist_common \
    -body {
        roster_insert alice@example.com name Alice
        set evs {}
        tacky listen chatlist <Item> \
            {apply {{ev} {
                set item [dict get $ev -item]
                lappend ::evs [dict get $item callable][dict get $item presence]
            }}}
        presence_with_caps alice@example.com/phone [calling_disco]
        presence_with_caps alice@example.com/phone [calling_disco]
        presence_with_caps alice@example.com/phone [calling_disco] -show away
        presence_with_caps alice@example.com/phone [calling_disco] -show away
        presence_with_caps alice@example.com/phone [calling_disco] -show dnd
        presence_with_caps alice@example.com/phone [textonly_disco] -show dnd
        set evs
    } -result {0available 1available 1away 1dnd 0dnd}

test chatlist-callable-cleared-with-the-session {a disconnect re-emits only the chats that were callable or online, as neither} \
    {*}$chatlist_common \
    -body {
        roster_insert alice@example.com name Alice
        roster_insert bob@example.com name Bob
        presence_with_caps alice@example.com/phone [calling_disco]
        presence_with_caps bob@example.com/pc [textonly_disco]
        c chatlist get
        set evs {}
        tacky listen chatlist <Item> \
            {apply {{ev} {
                lappend ::evs [dict get $ev -jid] [dict get [dict get $ev -item] callable]
            }}}
        c.conn fire_disconnect gone
        set evs
    } -result {alice@example.com 0 bob@example.com 0}

test chatlist-callable-item-path {the event path carries the same callable as get} \
    {*}$chatlist_common \
    -body {
        chatlist_chat_insert alice@example.com timestamp 100 body a
        presence_with_caps alice@example.com/phone [calling_disco]
        set ev {}
        tacky listen chatlist <Item> {apply {{e} { set ::ev $e }}}
        c bus publish chats:<Updated> -jid alice@example.com
        dict get [dict get $ev -item] callable
    } -result {1}

test chatlist-json-callable-typed {callable goes over the wire as a boolean} \
    -setup {package require tacky::core::wire} \
    -body {
        ::tacky::core::wire::jsonify convert chatlist/<Item> [dict create jid a@b item [dict create \
            jid a@b unread 0 last_activity 0 callable 1]]
    } -result {{"jid":"a@b","item":{"jid":"a@b","unread":0,"last_activity":0,"callable":true}}}

# --- bot: a contact whose identity is client/bot (caps.tcl bot) -------------

proc bot_disco {} {
    j query -ns http://jabber.org/protocol/disco#info {
        j identity -category client -type bot -name Weather
        j feature -var urn:xmpp:receipts
    }
}

# The memory of caps' bots forgotten, as a restart forgets it: what is
# left is the store's.
proc forget_bots {} {
    foreach v [c.caps info vars Bots] { array unset $v * }
}

test chatlist-bot-from-caps {a contact whose device resolved to client/bot is a bot, a client/pc one a person, one with nothing online not (yet) known} \
    {*}$chatlist_common \
    -body {
        roster_insert weather@gw.example.com name Weather
        roster_insert alice@example.com name Alice
        roster_insert quiet@example.com name Quiet
        presence_with_caps weather@gw.example.com/bot [bot_disco]
        presence_with_caps alice@example.com/pc [textonly_disco]
        by_jid [c chatlist get] bot
    } -result {alice@example.com 0 quiet@example.com 0 weather@gw.example.com 1}

test chatlist-bot-kept-across-a-restart {a bot is kept in the account's store: offline, and with the module's memory gone, its row still says bot} \
    {*}$chatlist_common \
    -body {
        roster_insert weather@gw.example.com name Weather
        presence_with_caps weather@gw.example.com/bot [bot_disco]
        c.conn feed [j presence -from weather@gw.example.com/bot -type unavailable]
        c.conn fire_disconnect gone
        forget_bots
        list [[c store] module_get_text [c account_id] caps_bot {weather@gw.example.com}] \
            [by_jid [c chatlist get] bot]
    } -result {1 {weather@gw.example.com 1}}

test chatlist-bot-change-reemits-the-row {the caps answer that shows a bot re-emits its row with bot 1; a person's device later makes it 0 and forgets the store's row} \
    {*}$chatlist_common \
    -body {
        roster_insert weather@gw.example.com name Weather
        set ::evs {}
        tacky listen chatlist <Item> \
            {apply {{ev} { lappend ::evs [dict get [dict get $ev -item] bot] }}}
        presence_with_caps weather@gw.example.com/bot [bot_disco]
        set first [lindex $::evs end]
        c.conn feed [j presence -from weather@gw.example.com/bot -type unavailable]
        presence_with_caps weather@gw.example.com/pc [textonly_disco]
        list $first [lindex $::evs end] \
            [[c store] module_get_text [c account_id] caps_bot {weather@gw.example.com}] \
            [by_jid [c chatlist get] bot]
    } -result {1 0 {} {weather@gw.example.com 0}}

test chatlist-bot-from-a-disco-answer {a disco#info answer the host asked of a contact, client/bot, makes the row a bot; a bare account/registered says nothing} \
    {*}$chatlist_common \
    -body {
        roster_insert weather@gw.example.com name Weather
        roster_insert alice@example.com name Alice
        foreach {who query} [list weather@gw.example.com [bot_disco] alice@example.com \
                [j query -ns http://jabber.org/protocol/disco#info {
                    j identity -category account -type registered
                }]] {
            c disco info -jid $who -command {apply {{r} {}}}
            set asked [lindex [c.conn get_written] end]
            c.conn feed [j iq -type result -from $who -id [xsearch $asked -get @id] {
                j #as-is $query
            }]
        }
        list [by_jid [c chatlist get] bot] \
            [[c store] module_get_text [c account_id] caps_bot {alice@example.com}]
    } -result {{alice@example.com 0 weather@gw.example.com 1} {}}

test chatlist-bot-never-a-room-nor-a-pm {a room's and a room PM's rows are never bots, whatever an occupant's caps say, and no room is kept as one} \
    {*}$chatlist_common \
    -body {
        bookmark_insert room@muc.example.com name Room
        chatlist_chat_insert room@muc.example.com/robot
        presence_with_caps room@muc.example.com/robot [bot_disco]
        list [by_jid [c chatlist get] bot] \
            [[c store] module_get_text [c account_id] caps_bot {room@muc.example.com}]
    } -result {{room@muc.example.com?join 0 room@muc.example.com/robot 0} {}}

test chatlist-json-bot-and-channel-typed {bot and channel go over the wire as booleans} \
    -setup {package require tacky::core::wire} \
    -body {
        ::tacky::core::wire::jsonify convert chatlist/<Item> [dict create jid a@b item [dict create \
            jid a@b unread 0 last_activity 0 bot 1 channel 0]]
    } -result {{"jid":"a@b","item":{"jid":"a@b","unread":0,"last_activity":0,"bot":true,"channel":false}}}

# --- channel: a room whose https://ns.another.im/room/1 form says kind channel ----------

# Join $room and answer the disco#info the join asks with a gateway's
# room answer: the muc#roominfo form, and when $kind is not "" a second
# form https://ns.another.im/room/1 with that kind (tackygram's, component/muc.tcl).
proc room_answers_kind {room kind} {
    c muc join -jid $room -nick me
    set q ""
    foreach st [c.conn get_written] {
        if {[xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""
                && [xsearch $st -get @to] eq $room} { set q $st }
    }
    c.conn feed [j iq -type result -from $room -id [xsearch $q -get @id] {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category conference -type text -name News
            j feature -var http://jabber.org/protocol/muc
            j feature -var muc_moderated
            j x -ns jabber:x:data -type result {
                j field -var FORM_TYPE -type hidden { j value -body http://jabber.org/protocol/muc#roominfo }
                j field -var muc#roominfo_occupants { j value -body 3 }
            }
            if {$kind ne ""} {
                j x -ns jabber:x:data -type result {
                    j field -var FORM_TYPE -type hidden { j value -body https://ns.another.im/room/1 }
                    j field -var kind { j value -body $kind }
                    j field -var admin { j value -body 0 }
                    j field -var username { j value -body news }
                }
            }
        }
    }]
}

proc forget_room_kinds {} {
    foreach v [c.muc.roominfo info vars KindOfRoom] { array unset $v * }
}

# --- mux_room, mux_kind: a MUX channel's row ------------------------------

# Join $room and answer the disco#info the join asks as a MUX channel
# whose #channel form names $parent and $kind ("" for a plain room).
proc room_answers_mux {room parent kind} {
    c muc join -jid $room -nick me
    set q ""
    foreach st [c.conn get_written] {
        if {[xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""
                && [xsearch $st -get @to] eq $room} { set q $st }
    }
    c.conn feed [j iq -type result -from $room -id [xsearch $q -get @id] {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category conference -type text -name Dev
            j feature -var http://jabber.org/protocol/muc
            if {$kind ne ""} {
                j feature -var https://ns.another.im/mux/0
                j x -ns jabber:x:data -type result {
                    j field -var FORM_TYPE -type hidden { j value -body https://ns.another.im/mux/0#channel }
                    j field -var kind { j value -body $kind }
                    j field -var room { j value -body $parent }
                }
            }
        }
    }]
}

test chatlist-a-mux-channel-names-its-room-and-kind {a room whose disco#info carries the MUX #channel form gets mux_room and mux_kind on its row, kept in the store and re-emitted; a channel naming a room of another domain, and a plain room, get neither} \
    {*}$chatlist_common \
    -body {
        bookmark_insert proj.dev@mux.example.com name Dev
        bookmark_insert odd@mux.example.com name Odd
        bookmark_insert plain@muc.example.com name Plain
        set ::evs {}
        tacky listen chatlist <Item> \
            {apply {{ev} { lappend ::evs [dict get $ev -jid] [dict getdef [dict get $ev -item] mux_room -] }}}
        room_answers_mux proj.dev@mux.example.com proj@mux.example.com voice
        room_answers_mux odd@mux.example.com evil@elsewhere.example text
        room_answers_mux plain@muc.example.com "" ""
        set rows [by_jid [c chatlist get]]
        list [lmap jid {proj.dev@mux.example.com?join odd@mux.example.com?join plain@muc.example.com?join} {
            set e [dict get $rows $jid]
            list [dict getdef $e mux_room -] [dict getdef $e mux_kind -]
        }] [dict get $::evs proj.dev@mux.example.com?join] \
            [[c store] module_get_text [c account_id] mux_channel {proj.dev@mux.example.com}]
    } -result {{{proj@mux.example.com voice} {- -} {- -}} proj@mux.example.com {room proj@mux.example.com kind voice}}

# --- name: a room whose bookmark names none (libtacky #21) -----------------

test chatlist-room-named-by-its-disco-when-the-bookmark-names-none {a bookmark with an empty name leaves the row named as the room's disco#info identity names itself, and the answer re-emits the row; a bookmark's own name wins} \
    {*}$chatlist_common \
    -body {
        bookmark_insert news@tg.example.com
        bookmark_insert chat@tg.example.com name Chat
        set before [dict get [by_jid [c chatlist get] name] news@tg.example.com?join]
        set ::evs {}
        tacky listen chatlist <Item> \
            {apply {{ev} { lappend ::evs [dict get $ev -jid] [dict get [dict get $ev -item] name] }}}
        room_answers_kind news@tg.example.com ""
        set told [dict get $::evs news@tg.example.com?join]
        room_answers_kind chat@tg.example.com ""
        list $before $told [by_jid [c chatlist get] name]
    } -result {{} News {chat@tg.example.com?join Chat news@tg.example.com?join News}}

test chatlist-room-name-kept-across-a-restart {the room's disco#info name is kept in the account's store: with the memory gone and no answer yet, the row is still named} \
    {*}$chatlist_common \
    -body {
        bookmark_insert news@tg.example.com
        room_answers_kind news@tg.example.com ""
        foreach v [c.muc.roominfo info vars NameOfRoom] { array unset $v * }
        list [[c store] module_get_text [c account_id] muc_name {news@tg.example.com}] \
            [by_jid [c chatlist get] name]
    } -result {News {news@tg.example.com?join News}}

test chatlist-channel-from-the-rooms-form {a room whose disco#info names kind channel in a https://ns.another.im/room/1 form is a channel; a group, a plain room and a contact are not} \
    {*}$chatlist_common \
    -body {
        bookmark_insert news@tg.example.com name News
        bookmark_insert chat@tg.example.com name Chat
        bookmark_insert plain@muc.example.com name Plain
        roster_insert alice@example.com name Alice
        room_answers_kind news@tg.example.com channel
        room_answers_kind chat@tg.example.com supergroup
        room_answers_kind plain@muc.example.com ""
        list [by_jid [c chatlist get] channel] [c muc KindOf chat@tg.example.com]
    } -result {{alice@example.com 0 chat@tg.example.com?join 0 news@tg.example.com?join 1 plain@muc.example.com?join 0} supergroup}

test chatlist-threaded-from-the-rooms-form {a room whose https://ns.another.im/room/1 form names kind forum is threaded; a group, a plain room whose messages carry threads, and a contact are not} \
    {*}$chatlist_common \
    -body {
        bookmark_insert forum@tg.example.com name Forum
        bookmark_insert chat@tg.example.com name Chat
        bookmark_insert plain@muc.example.com name Plain
        roster_insert alice@example.com name Alice
        room_answers_kind forum@tg.example.com forum
        room_answers_kind chat@tg.example.com supergroup
        room_answers_kind plain@muc.example.com ""
        list [by_jid [c chatlist get] threaded] [by_jid [c chatlist get] channel]
    } -result {{alice@example.com 0 chat@tg.example.com?join 0 forum@tg.example.com?join 1 plain@muc.example.com?join 0} {alice@example.com 0 chat@tg.example.com?join 0 forum@tg.example.com?join 0 plain@muc.example.com?join 0}}

test chatlist-channel-kept-across-a-restart {the room's kind is kept in the account's store: with the memory gone and no answer yet, the row is still a channel} \
    {*}$chatlist_common \
    -body {
        bookmark_insert news@tg.example.com name News
        room_answers_kind news@tg.example.com channel
        forget_room_kinds
        list [[c store] module_get_text [c account_id] muc_kind {news@tg.example.com}] \
            [by_jid [c chatlist get] channel]
    } -result {channel {news@tg.example.com?join 1}}

test chatlist-channel-change-reemits-the-row {the answer that names a channel re-emits the room's row with channel 1; an answer without the form later makes it 0 and forgets it} \
    {*}$chatlist_common \
    -body {
        bookmark_insert news@tg.example.com name News
        set ::evs {}
        tacky listen chatlist <Item> \
            {apply {{ev} { lappend ::evs [dict get $ev -jid] [dict get [dict get $ev -item] channel] }}}
        room_answers_kind news@tg.example.com channel
        set first [lrange $::evs end-1 end]
        c muc leave -jid news@tg.example.com
        set ::evs {}
        room_answers_kind news@tg.example.com ""
        list $first [lrange $::evs end-1 end] \
            [[c store] module_get_text [c account_id] muc_kind {news@tg.example.com}]
    } -result {{news@tg.example.com?join 1} {news@tg.example.com?join 0} {}}

test chatlist-channel-of-a-subscribed-room {a room followed without a join (MUC/Sub) learns its kind from the disco#info its first event asks} \
    {*}$chatlist_common \
    -body {
        bookmark_insert news@tg.example.com name News
        c muc OnSubscribedSubject news@tg.example.com \
            [j message -from news@tg.example.com/admin -type groupchat { j subject -body Hi }]
        set q [lindex [c.conn get_written] end]
        c.conn feed [j iq -type result -from news@tg.example.com -id [xsearch $q -get @id] {
            j query -ns http://jabber.org/protocol/disco#info {
                j identity -category conference -type text
                j x -ns jabber:x:data -type result {
                    j field -var FORM_TYPE -type hidden { j value -body https://ns.another.im/room/1 }
                    j field -var kind { j value -body channel }
                }
            }
        }]
        list [xsearch $q query -ns http://jabber.org/protocol/disco#info -get ns] \
            [by_jid [c chatlist get] channel]
    } -result {http://jabber.org/protocol/disco#info {news@tg.example.com?join 1}}

# --- kind and encrypted_possible ---------------------------------------------

test chatlist-kind-chat-and-muc {a contact is kind chat, a bookmarked room kind muc; both may encrypt} \
    {*}$chatlist_common \
    -body {
        roster_insert contact@example.com name Contact
        bookmark_insert room@muc.example.com name Room
        list [by_jid [c chatlist get] kind] [by_jid [c chatlist get] encrypted_possible]
    } -result {{contact@example.com chat room@muc.example.com?join muc} {contact@example.com 1 room@muc.example.com?join 1}}

test chatlist-kind-free-groupchat {a groupchat known only from history is kind muc} \
    {*}$chatlist_common \
    -body {
        chatlist_chat_insert room@muc.example.com?join
        chatlist_chat_insert stranger@example.com
        lsort -stride 2 [by_jid [c chatlist get] kind]
    } -result {room@muc.example.com?join muc stranger@example.com chat}

test chatlist-item-path-carries-kind {the event path carries kind like get} \
    {*}$chatlist_common \
    -body {
        bookmark_insert room@muc.example.com name Room
        set ev {}
        tacky listen chatlist <Item> {apply {{e} { set ::ev $e }}}
        c bus publish bookmarks:<Changed> -action update -jid room@muc.example.com
        list [dict get [dict get $ev -item] kind] [dict get [dict get $ev -item] encrypted_possible]
    } -result {muc 1}

test chatlist-json-kind-and-encrypted-typed {kind is a string and encrypted_possible a boolean on the wire} \
    -setup {package require tacky::core::wire} \
    -body {
        ::tacky::core::wire::jsonify convert chatlist/<Item> [dict create jid a@b item [dict create \
            jid a@b unread 0 last_activity 0 kind muc encrypted_possible 0]]
    } -result {{"jid":"a@b","item":{"jid":"a@b","unread":0,"last_activity":0,"kind":"muc","encrypted_possible":false}}}

# --- presence and notify: what the row's dot and bell are drawn from ---

test chatlist-presence-of-contact {a contact carries the best resource's show; offline is ""} \
    {*}$chatlist_common \
    -body {
        roster_insert alice@example.com name Alice
        roster_insert bob@example.com name Bob
        set offline [by_jid [c chatlist get] presence]
        c.conn feed [j presence -from alice@example.com/phone { j show -body away }]
        c.conn feed [j presence -from bob@example.com/pc]
        set online [by_jid [c chatlist get] presence]
        c.conn feed [j presence -from alice@example.com/phone -type unavailable]
        list $offline $online [by_jid [c chatlist get] presence]
    } -result {{alice@example.com {} bob@example.com {}} {alice@example.com away bob@example.com available} {alice@example.com {} bob@example.com available}}

test chatlist-presence-best-resource {two resources: the higher priority's show is the row's} \
    {*}$chatlist_common \
    -body {
        roster_insert alice@example.com name Alice
        c.conn feed [j presence -from alice@example.com/phone { j show -body dnd; j priority -body 1 }]
        c.conn feed [j presence -from alice@example.com/pc { j show -body xa; j priority -body 10 }]
        by_jid [c chatlist get] presence
    } -result {alice@example.com xa}

test chatlist-presence-room-and-pm-none {a room and a MUC PM carry no presence, whatever their occupants show} \
    {*}$chatlist_common \
    -body {
        bookmark_insert room@muc.example.com name Room
        chatlist_chat_insert room@muc.example.com/caller timestamp 100 body hi
        c.conn feed [j presence -from room@muc.example.com/caller { j show -body chat }]
        by_jid [c chatlist get] presence
    } -result {room@muc.example.com?join {} room@muc.example.com/caller {}}

test chatlist-presence-change-reemits {a show change re-emits the row with the new presence; the same show again does not, a priority alone does not} \
    {*}$chatlist_common \
    -body {
        roster_insert alice@example.com name Alice
        c chatlist get
        set evs {}
        tacky listen chatlist <Item> \
            {apply {{ev} {
                lappend ::evs [dict get $ev -jid] [dict get [dict get $ev -item] presence]
            }}}
        c.conn feed [j presence -from alice@example.com/phone]
        c.conn feed [j presence -from alice@example.com/phone { j priority -body 5 }]
        c.conn feed [j presence -from alice@example.com/phone { j show -body dnd }]
        c.conn feed [j presence -from alice@example.com/phone -type unavailable]
        set evs
    } -result {alice@example.com available alice@example.com dnd alice@example.com {}}

test chatlist-status-line-change-reemits-with-the-one-status {a device's new status line re-emits the row carrying it as `status` (status.tcl), and going offline empties it} \
    {*}$chatlist_common \
    -body {
        roster_insert alice@example.com name Alice
        c chatlist get
        set evs {}
        tacky listen chatlist <Item> \
            {apply {{ev} {
                set it [dict get $ev -item]
                lappend ::evs [list [dict get $it presence] [dict get $it status]]
            }}}
        c.conn feed [j presence -from alice@example.com/phone]
        c.conn feed [j presence -from alice@example.com/phone { j status -body "a new status line" }]
        c.conn feed [j presence -from alice@example.com/phone -type unavailable]
        list [lindex $evs 0] [lindex $evs 1] [lindex $evs end]
    } -result {{available {}} {available {a new status line}} {{} {}}}

test chatlist-idle-of-contact {a contact's XEP-0319 idle time rides beside the show, and a change of it alone re-emits the row} \
    {*}$chatlist_common \
    -body {
        roster_insert alice@example.com name Alice
        c chatlist get
        set evs {}
        tacky listen chatlist <Item> \
            {apply {{ev} {
                lappend ::evs [dict get [dict get $ev -item] idle_since]
            }}}
        c.conn feed [j presence -from alice@example.com/phone]
        c.conn feed [j presence -from alice@example.com/phone {
            j idle -ns urn:xmpp:idle:1 -since 2026-08-15T10:00:00Z
        }]
        c.conn feed [j presence -from alice@example.com/phone {
            j idle -ns urn:xmpp:idle:1 -since 2026-08-15T10:00:00Z
        }]
        list $evs [by_jid [c chatlist get] idle_since]
    } -result [list [list 0 [ParseTimestamp 2026-08-15T10:00:00Z]] \
        [list alice@example.com [ParseTimestamp 2026-08-15T10:00:00Z]]]

test chatlist-presence-of-stranger-not-emitted {presence from a JID that is no chat emits nothing, not a <Remove>} \
    {*}$chatlist_common \
    -body {
        set evs {}
        tacky listen chatlist <Item> {apply {{ev} { lappend ::evs item }}}
        tacky listen chatlist <Remove> {apply {{ev} { lappend ::evs remove }}}
        c.conn feed [j presence -from nobody@example.com/pc]
        set evs
    } -result {}

test chatlist-presence-cleared-with-the-session {a disconnect re-emits the chats that had a dot, as offline} \
    {*}$chatlist_common \
    -body {
        roster_insert alice@example.com name Alice
        roster_insert bob@example.com name Bob
        c.conn feed [j presence -from alice@example.com/phone { j show -body away }]
        c chatlist get
        set evs {}
        tacky listen chatlist <Item> \
            {apply {{ev} {
                lappend ::evs [dict get $ev -jid] [dict get [dict get $ev -item] presence]
            }}}
        c.conn fire_disconnect gone
        set evs
    } -result {alice@example.com {}}

test chatlist-presence-item-path {the event path carries the same presence as get} \
    {*}$chatlist_common \
    -body {
        chatlist_chat_insert alice@example.com timestamp 100 body a
        c.conn feed [j presence -from alice@example.com/phone { j show -body chat }]
        set ev {}
        tacky listen chatlist <Item> {apply {{e} { set ::ev $e }}}
        c bus publish chats:<Updated> -jid alice@example.com
        dict get [dict get $ev -item] presence
    } -result {chat}

test chatlist-notify-words {notify is all for an unmuted chat, mentions for a room's default mute, none for a mute outright} \
    {*}$chatlist_common \
    -body {
        roster_insert alice@example.com name Alice
        bookmark_insert room@muc.example.com name Room
        set defaults [by_jid [c chatlist get] notify]
        c notify set -chat alice@example.com -muted 1 -mentions 0
        c notify set -chat room@muc.example.com?join -muted 0
        list $defaults [by_jid [c chatlist get] notify]
    } -result {{alice@example.com all room@muc.example.com?join mentions} {alice@example.com none room@muc.example.com?join all}}

test chatlist-notify-muted-one-to-one-is-none {a 1:1 chat muted with its mentions flag kept (chats mute keeps it, the default has it on) reads none, never mentions: it has no mention to let through, and a host reading mentions let its pushes through} \
    {*}$chatlist_common \
    -body {
        roster_insert alice@example.com name Alice
        c notify set -chat alice@example.com -muted 1 -mentions 1
        list [by_jid [c chatlist get] notify] \
            [dict get [c notify ownLevel alice@example.com] level]
    } -result {{alice@example.com none} none}

test chatlist-notify-follows-the-mute {a mute change re-emits the row with notify moved} \
    {*}$chatlist_common \
    -body {
        bookmark_insert room@muc.example.com name Room
        set evs {}
        tacky listen chatlist <Item> \
            {apply {{ev} { lappend ::evs [dict get [dict get $ev -item] notify] }}}
        c notify set -chat room@muc.example.com?join -muted 0
        c notify set -chat room@muc.example.com?join -muted 1 -mentions 1
        set evs
    } -result {all mentions}

test chatlist-json-presence-notify-strings {presence and notify go over the wire as strings} \
    -setup {package require tacky::core::wire} \
    -body {
        ::tacky::core::wire::jsonify convert chatlist/<Item> [dict create jid a@b item [dict create \
            jid a@b unread 0 last_activity 0 presence away notify all]]
    } -result {{"jid":"a@b","item":{"jid":"a@b","unread":0,"last_activity":0,"presence":"away","notify":"all"}}}

# -- MUC/Sub: a room we are subscribed to ------------------------------------
# ejabberd's MUC/Sub brings a subscribed room's messages without a join, so
# the room is a group chat of the list from the subscription on, before any
# message and without a bookmark. The mucsub module is faked (mock_conn.tcl's
# mockmucsub); a change of subscription reaches the list as the bus-only
# mucsub:<Changed> -jid room.

set chatlist_mucsub [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
} -extra-setup {mockmucsub::install} -extra-cleanup {mockmucsub::uninstall}]

test chatlist-mucsub-subscribed-room-is-a-group-chat-before-any-message \
    {a subscribed room with no history and no bookmark is in the list as a group chat} \
    {*}$chatlist_mucsub \
    -body {
        mockmucsub::subscribe room@muc.example.com me
        set e [dict get [by_jid [c chatlist get]] room@muc.example.com?join]
        list [dict get $e source] [dict get $e groupchat] [dict get $e kind] \
            [dict get $e last_activity]
    } -result {free 1 muc 0}

test chatlist-mucsub-subscription-change-emits-the-row \
    {a subscription is told as the room's <Item>, and its end with no history as <Remove>} \
    {*}$chatlist_mucsub \
    -body {
        set ::got {}
        tacky listen chatlist <Item> {apply {{ev} { lappend ::got item [dict get $ev -jid] }}}
        tacky listen chatlist <Remove> {apply {{ev} { lappend ::got remove [dict get $ev -jid] }}}
        mockmucsub::subscribe room@muc.example.com me
        c bus publish mucsub:<Changed> -jid room@muc.example.com
        mockmucsub::subscribe room@muc.example.com ""
        c bus publish mucsub:<Changed> -jid room@muc.example.com
        set ::got
    } -result {item room@muc.example.com?join remove room@muc.example.com?join}

# --- A room we are in, with nothing else to list it (anotherim-js#202) -------
#
# A guest of a MUX room keeps no bookmark, and the room refuses it the
# archive and a subscription: the room is a row for our being in it, from
# our self-presence until we leave.

# Joined to ROOM as NICK (our self-presence, 110).
proc chatlist_join {room {nick me}} {
    c muc join -jid $room -nick $nick
    set from $room/$nick
    c.conn feed [j presence -from $from {
        j x -ns http://jabber.org/protocol/muc#user {
            j item -affiliation none -role participant
            j status -code 110
        }
    }]
}

# The room's unavailable presence for us, with status CODES beside 110.
proc chatlist_out {room {nick me} {codes {}}} {
    set from $room/$nick
    c.conn feed [j presence -from $from -type unavailable {
        j x -ns http://jabber.org/protocol/muc#user {
            j item -affiliation none -role none
            foreach code $codes { j status -code $code }
            j status -code 110
        }
    }]
}

# Every chatlist <Item> and <Remove> from now on, in ::rowlog as {item JID}
# and {remove JID}.
proc chatlist_watch_rows {} {
    set ::rowlog {}
    tacky listen chatlist <Item> {apply {{ev} { lappend ::rowlog [list item [dict get $ev -jid]] }}}
    tacky listen chatlist <Remove> {apply {{ev} { lappend ::rowlog [list remove [dict get $ev -jid]] }}}
}

test chatlist-a-joined-room-is-a-row \
    {a room we are in with no bookmark, no message and no subscription is listed by get, as a free group chat, and its join is told as its <Item>, the last word on it} \
    {*}$chatlist_common \
    -body {
        chatlist_watch_rows
        chatlist_join lobby@mux.example.com
        set e [dict get [by_jid [c chatlist get]] lobby@mux.example.com?join]
        list [dict get $e source] [dict get $e groupchat] [dict get $e kind] \
            [lindex $::rowlog end] [c chatlist pin -jid lobby@mux.example.com?join]
    } -result {free 1 muc {item lobby@mux.example.com?join} lobby@mux.example.com?join}

test chatlist-a-joined-room-goes-when-we-leave \
    {our leave of a room listed only for our being in it removes its row: one <Remove>, no <Item> for the leave, and get lists it no more} \
    {*}$chatlist_common \
    -body {
        chatlist_join lobby@mux.example.com
        chatlist_watch_rows
        c muc leave -jid lobby@mux.example.com
        chatlist_out lobby@mux.example.com
        list $::rowlog [dict exists [by_jid [c chatlist get]] lobby@mux.example.com?join]
    } -result {{{remove lobby@mux.example.com?join}} 0}

test chatlist-a-joined-room-goes-when-the-room-puts-us-out \
    {a kick from a room listed only for our being in it removes its row; get lists it no more} \
    {*}$chatlist_common \
    -body {
        chatlist_join lobby@mux.example.com
        chatlist_watch_rows
        chatlist_out lobby@mux.example.com me 307
        list [lindex $::rowlog end] [dict exists [by_jid [c chatlist get]] lobby@mux.example.com?join]
    } -result {{remove lobby@mux.example.com?join} 0}

test chatlist-a-joined-room-with-a-bookmark-or-history-stays-when-we-leave \
    {leaving a room that is bookmarked, or that has a message, keeps its row as it was: its <Item>s alone, no <Remove>, the same source} \
    {*}$chatlist_common \
    -body {
        bookmark_insert book@muc.example.com name Book
        chatlist_chat_insert said@muc.example.com?join
        chatlist_join book@muc.example.com
        chatlist_join said@muc.example.com
        chatlist_watch_rows
        foreach room {book@muc.example.com said@muc.example.com} {
            c muc leave -jid $room
            chatlist_out $room
        }
        set rows [by_jid [c chatlist get] source]
        list [lsort -unique [lmap r $::rowlog { lindex $r 0 }]] \
            [dict get $rows book@muc.example.com?join] [dict get $rows said@muc.example.com?join]
    } -result {item bookmarks free}

test chatlist-a-guests-room-stays-through-a-fresh-stream-and-its-rejoin \
    {an anonymous account's room keeps its row when the stream comes back fresh (the stale stay ended, muc joining it again) and when the stream went with a <Disconnect>: no <Remove>, listed by get all along, and the rejoin told as its <Item>} \
    {*}$chatlist_common \
    -body {
        c.conn configure -anonymous 1 -bound-jid 4f2a9c@test.example.com/r1
        chatlist_join lobby@mux.example.com Guest
        chatlist_watch_rows
        # A fresh stream: the old stay is left (LeaveStale) and joined again.
        c.conn fire_ready 0
        for {set i 0} {$i < 5} {incr i} { update }
        set mid [dict exists [by_jid [c chatlist get]] lobby@mux.example.com?join]
        chatlist_join lobby@mux.example.com Guest
        # The link gone with a <Disconnect>, then a fresh stream.
        c.conn fire_disconnect "link lost"
        set gone [dict exists [by_jid [c chatlist get]] lobby@mux.example.com?join]
        c.conn fire_ready 0
        for {set i 0} {$i < 5} {incr i} { update }
        chatlist_join lobby@mux.example.com Guest
        list $mid $gone [lsearch -all -inline -index 0 $::rowlog remove] [lindex $::rowlog end] \
            [c muc is_joined -jid lobby@mux.example.com] \
            [dict exists [by_jid [c chatlist get]] lobby@mux.example.com?join]
    } -result {1 1 {} {item lobby@mux.example.com?join} 1 1}

test chatlist-a-registered-accounts-joined-room-goes-with-the-stream \
    {a registered account's room with no bookmark is joined again by nothing: a <Disconnect> ends the stay and removes its row, a bookmarked room's row stays} \
    {*}$chatlist_common \
    -body {
        bookmark_insert book@muc.example.com name Book
        chatlist_join lobby@muc.example.com
        chatlist_join book@muc.example.com
        chatlist_watch_rows
        c.conn fire_disconnect "link lost"
        set rows [by_jid [c chatlist get]]
        list $::rowlog [dict exists $rows lobby@muc.example.com?join] \
            [dict exists $rows book@muc.example.com?join]
    } -result {{{remove lobby@muc.example.com?join}} 0 1}

# {room_state room_reason room_error nick} of ROOM's row in `get`.
proc chatlist_room_state {room} {
    set e [dict get [by_jid [c chatlist get]] $room?join]
    lmap k {room_state room_reason room_error nick} { dict getdef $e $k - }
}

# Issue #144: the row of a room with no bookmark had no room_state and no
# nick, so a host could not see that we are inside.
test chatlist-a-room-with-no-bookmark-tells-its-state-and-nick \
    {the row of a room we are in with no bookmark carries room_state, room_reason, room_error and our nick there, in get and in <Item>, from the join until we leave; a history-only room is idle with no nick} \
    {*}$chatlist_common \
    -body {
        chatlist_chat_insert said@muc.example.com?join
        set ::said {}
        tacky listen chatlist <Item> {apply {{ev} {
            set e [dict get $ev -item]
            lappend ::said [list [dict getdef $e room_state -] [dict getdef $e nick -]]
        }}}
        set out [list [chatlist_room_state said@muc.example.com]]
        chatlist_join said@muc.example.com bob
        lappend out [chatlist_room_state said@muc.example.com] [lindex $::said end]
        c muc leave -jid said@muc.example.com
        chatlist_out said@muc.example.com bob
        lappend out [chatlist_room_state said@muc.example.com] [lindex $::said end]
        c bus publish muc:<Error> -jid said@muc.example.com -error forbidden -stanza {}
        lappend out [chatlist_room_state said@muc.example.com]
    } -result {{idle {} {} {}} {joined {} {} bob} {joined bob} {idle {} {} {}} {idle {}} {error {You are banned from this room} forbidden {}}}

# After `account disable` (or any <Disconnect>) nothing said we were out:
# no <RoomState>, no <Item>, and the host's row stayed `joined`.
test chatlist-no-room-reads-joined-after-a-disconnect \
    {a <Disconnect> is told for every room we were in: bookmarks <RoomState> idle, and the row, bookmarked or kept for its history, said again as <Item> not joined; an anonymous account's room too, which keeps its row} \
    {*}$chatlist_common \
    -body {
        set out {}
        foreach anon {0 1} {
            c.conn configure -anonymous $anon -bound-jid 4f2a9c@test.example.com/r1
            bookmark_insert book@muc.example.com name Book nick me autojoin 1
            chatlist_chat_insert said@muc.example.com?join
            foreach r {book said lobby} { chatlist_join $r@muc.example.com }
            array unset ::state
            tacky listen chatlist <Item> {apply {{ev} {
                set e [dict get $ev -item]
                set ::state([dict get $ev -jid]) [list [dict get $e room_state] [dict get $e nick]]
            }}}
            tacky listen chatlist <Remove> {apply {{ev} { set ::state([dict get $ev -jid]) gone }}}
            tacky listen bookmarks <RoomState> {apply {{ev} {
                set ::state([dict get $ev -jid]) [dict get $ev -state]
            }}}
            c.conn fire_disconnect "account disabled"
            update
            set got {}
            foreach r {book said lobby} {
                lappend got $::state($r@muc.example.com) $::state($r@muc.example.com?join)
            }
            set rows [by_jid [c chatlist get]]
            lappend got [lmap r [dict keys $rows] { list $r [dict get $rows $r room_state] }]
            lappend out $got
        }
        join $out \n
    } -result {idle {idle me} idle {idle {}} idle gone {{book@muc.example.com?join idle} {said@muc.example.com?join idle}}
idle {idle me} idle {idle {}} idle {idle {}} {{book@muc.example.com?join idle} {said@muc.example.com?join idle} {lobby@muc.example.com?join idle}}}

# --- `get` reads for the whole list what a row alone asks for (issue #126) ---
#
# Facts tells MakeEntry which chats have nothing of what every other module
# may say of one; a row made alone (EntryFor, every <Item>) asks them all.
# The two must never differ, whatever happened to whom.

# {JID {field get-value alone-value} ...} for every row `get` and EntryFor
# make differently.
proc chatlist_differences {} {
    set out {}
    foreach e [c chatlist get] {
        set jid [dict get $e jid]
        set alone [tacky_setting_memo {c chatlist EntryFor $jid}]
        foreach k [lsort -unique [concat [dict keys $e] [dict keys $alone]]] {
            set a [dict getdef $e $k <none>]
            set b [dict getdef $alone $k <none>]
            if {$a ne $b} { lappend out [list $jid $k $a $b] }
        }
    }
    return $out
}

proc chatlist_pep {jid node item} {
    c.conn feed [j message -from $jid {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node $node { j item -id current { j #as-is $item } }
        }
    }]
}

# A client that announces both kinds of secret chat.
proc chatlist_secret_disco {} {
    j query -ns http://jabber.org/protocol/disco#info {
        j identity -category client -type pc -name Secretive
        j feature -var urn:xmpp:otr:0
        j feature -var $::tacky::xmpp::client::mtproto::NS
    }
}

# One change, by number, to a chat drawn from the generator.
proc chatlist_change {i} {
    set people {ann@example.com ben@example.com cy@gw.example.com Dee@example.com
        eve@mx.example.com user@test.example.com gw.example.com}
    set rooms {r1@muc.example.com r2@muc.example.com r3@muc.example.com}
    set pick {{l} { lindex $l [expr {int(rand() * [llength $l])}] }}
    set who [jid norm [apply $pick $people]]
    set room [apply $pick $rooms]
    set chat [expr {rand() < 0.3 ? "$room?join" : $who}]
    set what [expr {int(rand() * 19)}]
    switch $what {
        0 - 1 { chatlist_chat_insert $chat timestamp [expr {1700000000000000 + $i}] body "m$i" server_id s$i }
        2 { roster_insert $who name [apply $pick {"" Named}] subscription [apply $pick {none both}] }
        3 { roster_delete $who }
        4 { bookmark_insert $room name [apply $pick {"" Room}] nick me }
        5 { c.conn feed [j presence -from $who/a { j show -body [apply $pick {away dnd chat}]; j status -body "at $i" }] }
        6 { presence_with_caps $who/b [apply $pick [list [calling_disco] [textonly_disco] [chatlist_secret_disco]]] }
        7 { c.conn feed [j presence -from $who/[apply $pick {a b}] -type unavailable] }
        8 { chatlist_pep $who http://jabber.org/protocol/mood [j mood -ns http://jabber.org/protocol/mood {
                if {rand() < 0.7} { j happy; j text -body "mood $i" }
            }] }
        9 { chatlist_pep $who http://jabber.org/protocol/activity [j activity -ns http://jabber.org/protocol/activity {
                if {rand() < 0.7} { j working; j text -body "busy $i" }
            }] }
        10 { chatlist_pep $who http://jabber.org/protocol/nick [j nick -ns http://jabber.org/protocol/nick \
                -body [apply $pick [list "" "Nick $i"]]] }
        11 { c nick Heard $who "Carried $i" }
        12 { c notify set -chat $chat -muted [apply $pick {0 1}] -mentions [apply $pick {0 1}] }
        13 { c notify set -chat $chat -muted 1 -until [expr {[clock seconds] + [apply $pick {-5 3600}]}] }
        14 { c notify set -chat $chat -muted 0 -quiet [apply $pick {0 1}] }
        15 { catch {c bookmarks set_notification -jid $room -level [apply $pick {always on-mention never}]} }
        16 {
            set t [c message messagestore lastMessage $chat]
            if {$t ne ""} {
                c message messagestore applyReaction $chat [dict get $t server_id] x@example.com X 0 {A} [clock microseconds]
            }
        }
        17 {
            set t [c message messagestore lastMessage $chat]
            if {$t ne ""} { c message messagestore markThreadRead $chat "" [expr {[dict get $t timestamp] - 1}] }
        }
        18 {
            dict set [c mtproto info vars DomainFeat] gw.example.com [apply $pick {0 1}]
            c matrixgateway SetPin [apply $pick {{} mx.example.com}]
        }
    }
    return $what
}

test chatlist-get-is-the-rows-made-alone \
    {after each of a random run of changes (messages, roster, bookmarks, presence, caps, mood, activity, nicks, mutes, reactions, thread reads, gateways), every row `get` gives is the row made alone, field by field} \
    {*}$chatlist_common -constraints {mtprotoBuilt olmBuilt} \
    -body {
        set seed [clock seconds]
        expr {srand($seed)}
        # A gateway's user with nobody online, whose gateway carries MTProto.
        roster_insert gw.example.com subscription both
        chatlist_chat_insert cy@gw.example.com timestamp 1690000000000000
        dict set [c mtproto info vars DomainFeat] gw.example.com 1
        set bad {}
        set reached {}
        # On past 350 steps while a field has not come up yet: by chance one may
        # not have.
        for {set i 1} {($i <= 350 || [dict size $reached] < 10 && $i <= 3000) && $bad eq ""} {incr i} {
            set what [chatlist_change $i]
            set d [chatlist_differences]
            if {$d ne ""} { set bad [list seed $seed step $i change $what differs $d] }
            foreach e [c chatlist get] {
                foreach k {name_source status presence callable otr_capable mtproto_capable muted quiet matrix unread} {
                    if {[dict getdef $e $k 0] ni {"" 0}} { dict set reached $k 1 }
                }
            }
        }
        # What the run is about did come up in it.
        list $bad [lsort [dict keys $reached]]
    } -result {{} {callable matrix mtproto_capable muted name_source otr_capable presence quiet status unread}}

test chatlist-get-does-without-the-facts \
    {a fault in what `get` reads for the whole list fails neither the list nor a row: each row asks for itself} \
    {*}$chatlist_common \
    -body {
        roster_insert alice@example.com name Alice
        c notify set -chat alice@example.com -muted 1
        oo::objdefine [namespace which c.chatlist] method Facts {} { error "no facts" }
        by_jid [c chatlist get] muted
    } -result {alice@example.com 1}

test chatlist-a-hidden-room-is-no-row \
    {a room tacky joins for itself (a group call's, muc JoinHidden) is no row: get leaves it out and its join tells the list nothing} \
    {*}$chatlist_common \
    -body {
        chatlist_watch_rows
        c muc JoinHidden -jid call@muc.example.com -nick h1 -history {maxstanzas 0}
        set from call@muc.example.com/h1
        c.conn feed [j presence -from $from {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -affiliation none -role participant
                j status -code 110
            }
        }]
        list [c muc is_joined -jid call@muc.example.com] \
            [dict exists [by_jid [c chatlist get]] call@muc.example.com?join] $::rowlog
    } -result {1 0 {}}

# -- what the owners of a kind of chat say of theirs (client/ask.tcl) ------

foreach {how cmd} {
    throws {apply {{args} { error "store is locked" }}}
    answers-nonsense {apply {{args} { return perhaps }}}
    is-gone {::chatlist_gone say}
} {
    test chatlist-rings-$how-is-not-callable \
        "an owner of chats that $how when asked whether a contact's chat rings: the row is not callable, in `get`, made alone and at a presence, though the contact's caps carry calls; with the owner's word that it is none of its own, the caps say" \
        {*}$chatlist_common -body [string map [list @CMD@ [list $cmd]] {
            roster_insert alice@example.com name Alice
            presence_with_caps alice@example.com/phone [calling_disco]
            set out {}
            foreach answer [list @CMD@ {apply {{bare} { return "" }}}] {
                c ask answer rings other $answer
                lappend out [dict get [by_jid [c chatlist get] callable] alice@example.com] \
                    [dict get [c chatlist EntryFor alice@example.com] callable] [c chatlist Callable alice@example.com]
            }
            set out
        }] -result {0 0 0 1 1 1}

    test chatlist-secret-row-$how-is-no-row \
        "a secret chat whose owner $how when asked for its row has none, in `get` or alone, never a contact's in its place, and the other chats' rows stand; it is there again with the answer" \
        -constraints otrBuilt {*}$chatlist_common -body [string map [list @CMD@ [list $cmd]] {
            roster_insert alice@example.com name Alice subscription both
            roster_insert bob@example.com name Bob
            c otr start -jid alice@example.com/phone
            chatlist_chat_insert alice@example.com/phone from_jid alice@example.com/phone encryption otr
            set kinds {{} { lsort [lmap e [c chatlist get] { list [dict get $e jid] [dict get $e kind] }] }}
            set out [list [apply $kinds]]
            set was [dict get [set [info object namespace ::c.ask]::Answers] secretRow otr]
            c ask answer secretRow otr @CMD@
            lappend out [apply $kinds]
            if {[catch {c chatlist EntryFor alice@example.com/phone} row]} { set row "" }
            lappend out $row
            c ask answer secretRow otr $was
            lappend out [expr {[apply $kinds] eq [lindex $out 0]}]
        }] -result {{{alice@example.com chat} {alice@example.com/phone secret} {bob@example.com chat}} {{alice@example.com chat} {bob@example.com chat}} {} 1}

    test chatlist-row-fields-$how-the-rows-stand \
        "an owner that $how when asked what it says in the rows of its chats: every row stands, and what the others say of theirs with it" \
        {*}$chatlist_common -body [string map [list @CMD@ [list $cmd]] {
            roster_insert alice@example.com name Alice
            c ask answer rowFields other @CMD@
            c ask answer rowFields third {apply {{chats online} {
                concat {*}[lmap c $chats { list $c [dict create otr_tagged 1] }]
            }}}
            set out {}
            foreach e [list {*}[c chatlist get] [c chatlist EntryFor alice@example.com]] {
                lappend out [dict get $e jid] [dict get $e name] [dict get $e otr_tagged] [dict get $e otr_capable] [dict get $e mtproto_capable]
            }
            set out
        }] -result {alice@example.com Alice 1 0 0 alice@example.com Alice 1 0 0}
}

test chatlist-secret-chats-unanswered-the-list-stands \
    {an owner that fails when asked for the secret chats it holds leaves its own without a row where nothing was said in them, and the list stands; an address that is no secret chat's is no row} \
    {*}$chatlist_common -body {
        roster_insert alice@example.com name Alice
        c ask answer secretChats bad {apply {{} { error "store is locked" }}}
        c ask answer secretChats worse {apply {{} { return carol@example.com }}}
        dict keys [by_jid [c chatlist get]]
    } -result alice@example.com

test chatlist-more-unread-than-are-here {unread_more: a hole above the read point while something is unread; closing it re-emits the row once, and one below the read point or with nothing unread is none} \
    {*}$chatlist_common -body {
        set ::tacky_chatlist::HOLES_MS 0
        set ms [list c message messagestore]
        proc ::moreOf {jid} { set e [dict get [by_jid [c chatlist get]] $jid]; list [dict get $e unread] [dict get $e unread_more] }
        chatlist_chat_insert alice@example.com timestamp 5000000 server_id s5 from_jid alice@example.com
        update; after 5; update
        set out [list [moreOf alice@example.com]]
        set ::told {}
        tacky listen chatlist <Item> {apply {{ev} { lappend ::told [dict get $ev -item unread_more] }}}
        {*}$ms hole add alice@example.com older 5000000
        update; after 5; update
        lappend out [moreOf alice@example.com]
        {*}$ms hole removeBetween alice@example.com 0 5000000
        {*}$ms hole removeBetween alice@example.com 0 5000000
        update; after 5; update
        lappend out [moreOf alice@example.com] $::told
        # below the read point; then nothing unread under a hole above
        chatlist_chat_insert alice@example.com timestamp 6000000 server_id s6 from_jid alice@example.com
        {*}$ms hole add alice@example.com older 5000000
        {*}$ms markOwnRead alice@example.com 5000000
        lappend out [moreOf alice@example.com]
        {*}$ms hole add alice@example.com newer 6000000
        lappend out [moreOf alice@example.com]
        {*}$ms markOwnRead alice@example.com 6000000
        lappend out [moreOf alice@example.com]
    } -result {{1 0} {1 1} {1 0} {1 0} {1 0} {1 1} {0 0}}

test chatlist-more-unread-ends-with-a-page-stored-over-the-hole {a page stored over a hole, with a row we had in it, takes the hole and is told as <Holes>} \
    {*}$chatlist_common -body {
        set ms [list c message messagestore]
        chatlist_chat_insert alice@example.com timestamp 1000000 server_id s1 from_jid alice@example.com
        chatlist_chat_insert alice@example.com timestamp 5000000 server_id s5 from_jid alice@example.com
        {*}$ms hole add alice@example.com older 5000000
        set ::holes {}
        c bus subscribe holesTest messagestore:<Holes> {apply {{args} { lappend ::holes $args }}}
        set had [{*}$ms unreadMore alice@example.com]
        {*}$ms store [lmap {ts id} {1000000 s1 3000000 s3 5000000 s5} {
            dict create timestamp $ts chat_jid alice@example.com from_jid alice@example.com body $id \
                server_id $id own_id "" raw_xml ""
        }]
        c bus unsubscribe holesTest
        list $had [{*}$ms unreadMore alice@example.com] $::holes
    } -result {1 0 {{-jids alice@example.com}}}
