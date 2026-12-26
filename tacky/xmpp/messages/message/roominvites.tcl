if 0 {
    tacky_message_roominvites - an invitation to a room as a row of the
    history (XEP-0045 mediated, XEP-0249 direct): the message module's part
    `roominvites`.

    An invitation is kept as a message, where it waits on the user's answer,
    rather than only told as an event gone once seen. The row's `invite` is
    {kind room room R inviter I reason T password P} (ParseInvite,
    content/invitations.tcl). A direct one is the inviter's message, in their
    1:1 chat; a relayed one is the room's, in R?join with the room as
    from_jid, its inviter only the room's word -- and it counts as naming us
    (mentions_me), since rooms alert only on a mention. The password stays in
    the store: `muc accept_invite` uses it, the host never sees it.

    The row's `invite_state` is "" while it waits, `declined` once turned
    down, `accepted` once we got in. What the host reads is another thing:
    `joined` while the room is bookmarked with autojoin, however that came
    about, else `declined`, else `pending`; so when that moves every invite
    to the room is told again as <Edited>.

    The face:
      content ROW           the row's content, as the host draws it
      joined ROOM           whether we are its member: a bookmark with autojoin
      changed ?-jid ROOM?   that moved (bookmarks:<Changed>); no ROOM: anywhere
      accepted ROOM         we got in: what waited there is used up
      left -room ROOM       we left a MUX room (mux:<Left>)
      chatOf NODE           the chat a relayed one is filed in, "" for others
      fold CHAT ROOM        those waiting in the room's chat made one row

    Asking, joining and turning down are rooms/muc/invites.tcl's.

    Asked of the module: EmitMessagePatch.
}

tacky::type tacky_message_roominvites {
    option -client -readonly yes
    option -message -readonly yes
    # The message store (messagestore.tcl).
    option -store -readonly yes

    variable client
    variable message
    variable store

    constructor {args} {
        $self configurelist $args
        set client $options(-client)
        set message $options(-message)
        set store $options(-store)
    }

    method content {row} {
        set invite [dict get $row invite]
        set room [dict getdef $invite room ""]
        set state [expr {[$self joined $room] ? "joined"
            : [dict get $row invite_state] eq "declined" ? "declined" : "pending"}]
        dict create type invite room $room inviter [dict getdef $invite inviter ""] \
            reason [dict getdef $invite reason ""] state $state body [dict get $row body]
    }

    method joined {room} {
        if {$room eq "" || [catch {$client bookmarks autojoin -jid $room} on]} { return 0 }
        expr {$on in {1 true}}
    }

    method changed {args} {
        set room [dict getdef $args -jid ""]
        foreach at [if {$room eq ""} {
            $store roomInvites
        } else {
            $store invitesToRoom [jid norm [jid bare $room]] room
        }] { $message EmitMessagePatch {*}$at }
    }

    # The invitations to $room not answered yet: {chat ts invite}, oldest
    # first, as the store's invitesToRoom orders them (fold keeps the first).
    method Waiting {room} {
        set out {}
        foreach at [$store invitesToRoom $room room] {
            set row [$store inviteAt {*}$at]
            if {$row ne "" && [dict get $row state] eq ""} { lappend out [list {*}$at [dict get $row invite]] }
        }
        return $out
    }

    # The state is the store's alone. Left again, the room may invite us
    # anew: that one is news, not a repeat of these (muc RequestPending).
    method accepted {room} {
        if {[catch {jid norm [jid bare $room]} room]} return
        set waiting [$self Waiting $room]
        foreach at $waiting { $store setInviteState {*}[lrange $at 0 1] accepted }
        # The chat list's `invited` of a room with no bookmark.
        if {[llength $waiting] && ![$self joined $room]} { catch {$client chatlist EmitEntry $room?join} }
    }

    # The invitations into the room we left are used up too, one to a
    # channel no muc join ever enters (voice) included.
    method left {args} {
        foreach at [$store pendingRoomInvites] {
            set room [lindex $at 2]
            if {[$client ask of partOf [dict get $args -room] $room]} { $self accepted $room }
        }
    }

    # A relayed one comes from the room's bare JID, so filed by sender it
    # would make a 1:1 chat with the room itself: room?join it is, live (muc
    # OnInvite) and from the account's archive, and the archive's copy finds
    # the live one there.
    method chatOf {node} {
        set invite [ParseInvite $node]
        if {$invite eq "" || ![dict get $invite relayed]} { return "" }
        return "[dict get $invite room]?join"
    }

    # A second one from the same room -- MongooseIM relays one of its own
    # when an owner makes us a member of a members-only room, beside the
    # owner's own mediated invitation -- is merged into the oldest, which
    # takes its reason and password where it had none, and goes: a local
    # delete, so the archive's copy of it is not stored again.
    method fold {chatJid room} {
        set waiting [lsearch -all -inline -exact -index 0 [$self Waiting $room] $chatJid]
        if {[llength $waiting] < 2} return
        lassign [lindex $waiting 0] - keptTs kept
        set merged $kept
        set ids {}
        foreach at [lrange $waiting 1 end] {
            lassign $at - ts invite
            foreach key {reason password} {
                if {[dict getdef $merged $key ""] eq "" && [dict getdef $invite $key ""] ne ""} {
                    dict set merged $key [dict get $invite $key]
                }
            }
            set row [$store rowAt $chatJid $ts]
            if {$row ne "" && [dict get $row id] ne ""} { lappend ids [dict get $row id] }
        }
        if {$merged ne $kept} { $store setInvite $chatJid $keptTs $merged }
        if {[llength $ids]} {
            set gone [dict get [$store deleteRows $chatJid $ids] ids]
            if {[llength $gone]} { $client emit message <Deleted> -jid $chatJid -ids $gone }
        }
        $message EmitMessagePatch $chatJid $keptTs
    }
}
# The message module's own procs by their bare names.
namespace eval ::tacky_message_roominvites { namespace path [list ::tacky_message {*}[namespace path]] }
