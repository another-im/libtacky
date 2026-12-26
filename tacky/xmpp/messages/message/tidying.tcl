if 0 {
    tacky_message_tidying - what an older version left in the store, put
    right once: the message module's part `tidying`.

    The face:
      invites           once a store, at the client's start (since 1.2.6): a
                        room's password out of the invites kept, and the 1:1
                        chats that hold a room's relayed invites alone removed
      acceptedInvites   once a store, at the client's start (since 1.5.0): the
                        invitations accepted before `accepted` was kept
      roomChats         once a client, after the account archive's first
                        catch-up (since 1.2.8): a chat with a room's own JID
                        given back to the room
      corrections       once a process: corrections counted as unreadable that
                        were applied long ago (until 1.5.0-rc1)

    A plain 1:1 chat with a room's own JID was made by a host that opened the
    room as a contact: its archive page filed the room's traffic there, or a
    call-tier notice named the room so.

    What was done once a store is marked in the account's module state
    `message`: invites_tidied, invites_accepted.

    Asked of the module: strangers knowsRoom, roominvites chatOf, FlushRuns.
}

tacky::type tacky_message_tidying {
    option -client -readonly yes
    option -message -readonly yes
    # The message store (messagestore.tcl).
    option -store -readonly yes

    variable client
    variable message
    variable store
    variable CorrectionsUncounted 0

    constructor {args} {
        $self configurelist $args
        set client $options(-client)
        set message $options(-message)
        set store $options(-store)
    }

    method Done {what} {
        expr {![catch {[$client store] module_get_text [$client account_id] message $what} done] && $done ne ""}
    }

    method SetDone {what} {
        [$client store] commit [list [::tacky::core::storage::op_module_put_text \
            [$client account_id] message $what 1]]
    }

    # What a room is was kept as we joined it (muc KeptFeatures), so an
    # invitation from such a room is taken for one that was used; at worst a
    # request still waiting is told once more when it is sent again.
    method acceptedInvites {} {
        if {[$self Done invites_accepted]} return
        foreach at [$store pendingRoomInvites] {
            lassign $at chatJid ts room
            if {[$client muc KeptFeatures $room] ne ""} { $store setInviteState $chatJid $ts accepted }
        }
        $self SetDone invites_accepted
    }

    method invites {} {
        if {[$self Done invites_tidied]} return
        set redacted [$self RedactPasswords]
        set dropped [$self DropInviteChats]
        if {$redacted || [llength $dropped]} {
            set which [if {[llength $dropped]} { string cat ": " [join $dropped {, }] }]
            jlog inform "invites tidied (since 1.2.6): $redacted kept stanza(s) without the room password, [llength $dropped] 1:1 chat(s) with a room removed$which"
        }
        catch {$self SetDone invites_tidied}
    }

    # Every room invite's stanza and body as a row stored now keeps them,
    # without the password ("[hidden]" in the body); the one to join by stays
    # in the row's invite. How many were rewritten.
    method RedactPasswords {} {
        set redacted 0
        foreach row [$store inviteRows] {
            set invite [dict get $row invite]
            if {[dict getdef $invite kind ""] ne "room"} continue
            set node [RawNode [dict get $row raw_xml]]
            if {$node eq ""} continue
            set password [dict getdef $invite password ""]
            if {$password eq ""} { set password [dict getdef [ParseInvite $node] password ""] }
            set raw [::tacky::core::xml::write [RedactInvitePassword $node $password]]
            set body [dict get $row body]
            if {$password ne ""} { set body [string map [list $password {[hidden]}] $body] }
            if {$raw eq [dict get $row raw_xml] && $body eq [dict get $row body]} continue
            $store redactInvite [dict get $row chat_jid] [dict get $row timestamp] $body $raw
            incr redacted
        }
        return $redacted
    }

    # The chats with a room's own JID that hold the room's relayed invites and
    # nothing else, of a room on record (a bookmark, one we know or are
    # subscribed to, rows in its room?join chat), removed: archived under
    # preserve_history, as any cleared chat. Anything else in one, or any
    # doubt, keeps it. Which went.
    method DropInviteChats {} {
        lmap chat [$store selfInviteChats] {
            if {![$store onlySelfInvites $chat]} continue
            if {![$message strangers knowsRoom $chat] && [$store count ${chat}?join message] == 0} continue
            if {"" in [lmap row [$store selfInviteRowsOf $chat] { $self Relayed $row $chat }]} continue
            $store clearChat $chat
            $self Gone $chat
            set chat
        }
    }

    # The stanza of an invite's row when it is the invite the room $chat
    # relayed, else "".
    method Relayed {row chat} {
        set node [RawNode [dict get $row raw_xml]]
        if {$node ne "" && [$message roominvites chatOf $node] eq "${chat}?join"} { return $node }
        return ""
    }

    # A chat the store holds no more: a view open on it drops its rows (since
    # 1.3.2), whose ids a read or a delete would name in vain.
    method Gone {chat} {
        $client emit message <Cleared> -jid $chat
        $client chats Forget $chat
        $client chatlist EmitEntry $chat
    }

    # A chat goes back to its room when it holds nothing but the room's
    # relayed invites to itself, its XEP-0158 challenges and our own sends
    # (each went to the room as a 1:1 message, which a room refuses), and the
    # JID is a room: one on record, whose traffic then counts as the room's
    # too, or else, for one holding the room's invites or challenges, one
    # whose disco#info answers with a conference identity. An incoming row of
    # any other kind, or any doubt, keeps it.
    method roomChats {} {
        set asked [dict create]
        foreach chat [list {*}[$store selfInviteChats] {*}[$store selfChallengeChats]] { dict set asked $chat 1 }
        foreach chat [list {*}[$self BookmarkedChats] {*}[$store plainChatsOfRooms]] {
            if {![dict exists $asked $chat]} { dict set asked $chat 0 }
        }
        dict for {chat ask} $asked {
            set known [expr {[$message strangers knowsRoom $chat] || [$store hasChat ${chat}?join]}]
            if {![$store onlyRoomChatRows $chat $known]} continue
            if {$known} {
                $self GiveBack $chat
            } elseif {$ask} {
                $client iq request -type get -to $chat \
                    -payload [j query -ns http://jabber.org/protocol/disco#info] \
                    -command [mymethod OnRoomInfo $chat]
            }
        }
    }

    # The bookmarked rooms whose own JID has a chat.
    method BookmarkedChats {} {
        if {[catch {$client bookmarks Rows} rows]} { return {} }
        lmap row $rows {
            set room [dict getdef $row jid ""]
            if {$room eq "" || ![jid valid $room]} continue
            set room [jid norm $room]
            if {![$store hasChat $room]} continue
            set room
        }
    }

    method OnRoomInfo {chat answer} {
        if {[xsearch $answer -get @type] ne "result"} return
        if {"conference" ni [xsearch $answer query -ns http://jabber.org/protocol/disco#info \
                identity -gather @category]} return
        # Asked while the chat could have changed: judged again.
        if {[$store onlyRoomChatRows $chat]} { $self GiveBack $chat }
    }

    # The chat's invites filed in ${chat}?join as a relayed one is (our words,
    # no password; the state they had, so a waiting one is the room's request
    # there, a Join away), then the chat cleared and gone from the list.
    method GiveBack {chat} {
        set roomChat ${chat}?join
        set moved 0
        foreach row [$store selfInviteRowsOf $chat] {
            set node [$self Relayed $row $chat]
            if {$node eq ""} continue
            set invite [dict get $row invite]
            $store store [list [dict replace $row chat_jid $roomChat body [InviteBody $invite ""] \
                raw_xml [::tacky::core::xml::write \
                    [RedactInvitePassword $node [dict getdef $invite password ""]]]]]
            incr moved
        }
        # Archived even with preserve_history off: the room's words were
        # never the user's to lose by our tidy.
        set cleared [$store clearChat $chat 1]
        $self Gone $chat
        if {$moved} { $client chatlist EmitEntry $roomChat }
        jlog inform "a 1:1 chat with the room $chat is the room's again (since 1.2.8): $moved invite(s) filed in $roomChat, $cleared row(s) of the 1:1 chat archived"
    }

    # Only those proven to have been applied (messagestore
    # uncountCorrections).
    method corrections {} {
        if {$CorrectionsUncounted} return
        set CorrectionsUncounted 1
        set n [$store uncountCorrections]
        if {!$n} return
        jlog inform "message: $n correction(s) counted as unreadable were applied long ago; no longer counted"
        $message FlushRuns
    }
}
# The message module's own procs by their bare names.
namespace eval ::tacky_message_tidying { namespace path [list ::tacky_message {*}[namespace path]] }
