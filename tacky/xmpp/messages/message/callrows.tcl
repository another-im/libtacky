if 0 {
    tacky_message_callrows - rows this device writes into a chat itself,
    nobody's message: a call that ended, and the notices. The message
    module's part `callrows`.

    Such a row carries no ids: it is not a message, dedups nothing, anchors
    nothing and is not counted as unread. It is told with the chat's own <New>
    and <Tail>.

    A call that ended is shown the way Dino shows "Outgoing call, 3 minutes"
    or "Missed call" in the conversation. Written here, never sent: each
    device files its own row, of the calls it saw and of the account's calls
    it did not (another device's, or one that came while it was away), read
    from their JMI messages, live from the carbons or later from the archive
    (calls/elsewhere.tcl ObserveSibling). The host gets a message whose content is
    {type call state direction duration_ms video sid reason}.

    A notice is about the chat itself: the column `notice` holds its dict,
    the wire its content (the store's RowToDict, with an English `body`).
    Never notified, a chat's preview or its recency, nor backed up; no sender
    (from_jid ''). The subscription notices (roster.tcl Notice) do date and
    preview their chat. One kind is written here:
      omemo_session {jid J device D profile legacy direction in}
        device D of J, a recipient of the chat, wrote its first message to us
        in an OMEMO 0.3 session started since the client did (by its key
        exchange, or by our send from its 0.3 bundle, perhaps on an earlier
        connection), while the chat's mode is auto (omemo LegacyStarted). So
        the user sees a device writing in 0.3: one that could speak OMEMO 2,
        or a new 0.3-only one. Once per chat and sender per connection, at the
        device's first message; never at our send, for a key transport or a
        call's seal. A room's private message is told in its room/nick chat.
        `direction` is always `in`, kept for the wire.

    The face:
      log CHAT CALL ?AT?          a call's row; its stamp, "" when not stored
      logged PEER SID             whether the chat has one of the call SID
      omemoSession -chat -jid -device -direction    the notice above
    and of the API log_call and call_history.

    Asked of the module: EmitTail.
}

tacky::type tacky_message_callrows {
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

    # No second row for a call that the call tier's ledger, or a run before a
    # restart, logged (calls/elsewhere.tcl ObserveArchive).
    method logged {peer sid} { $store callLogged [jid norm [jid bare $peer]] $sid }

    # log_call -chat $bareJid -call {state ended direction out duration_ms 12000 video 0 sid S reason ""}
    method log_call {args} {
        set opts [dict merge {-chat "" -call {}} $args]
        $self log [dict get $opts -chat] [dict get $opts -call]
    }

    # $at (microseconds) is when the call ended, for a row written later: a
    # call the call tier saw, held by the backend until this account's store
    # was open (installation.tcl NoteCallRecord, ReplayCallLedger). Never later than
    # now.
    method log {chat call {at ""}} {
        set chatJid [jid norm [jid bare $chat]]
        # A room's is filed where every other row of the room lives.
        if {[IsRoomChatJid $chat]} { append chatJid ?join }
        set from $chatJid
        if {[dict get $call direction] eq "out"} { set from [jid norm [jid bare [$client cget -jid]]] }
        set ts [tacky::clock microseconds]
        if {[string is wide -strict $at] && $at > 0} { set ts [expr {min($at, $ts)}] }
        $self Write [dict create timestamp $ts chat_jid $chatJid from_jid $from call $call]
    }

    method omemoSession {args} {
        $self Write [dict create timestamp [tacky::clock microseconds] \
            chat_jid [dict get $args -chat] from_jid "" \
            notice [dict create type omemo_session jid [dict get $args -jid] \
                device [dict get $args -device] profile legacy \
                direction [dict get $args -direction]]]
        return
    }

    # One row stored and told: its stamp, "" when it was not stored.
    method Write {row} {
        set chatJid [dict get $row chat_jid]
        set inserted [dict get [$store store [list [dict merge $row {body "" server_status ""}]]] inserted]
        if {![llength $inserted]} { return "" }
        set stored [lindex [$store get ids $chatJid $inserted] 0]
        $client emit message <New> -jid $chatJid -message $stored
        $message EmitTail $chatJid
        dict get $stored timestamp
    }

    # The account's logged calls, newest first, as message dicts (their
    # content is the call record: state, direction, duration_ms, video, sid,
    # reason). -limit rows, -before a stamp to page back from.
    method call_history {args} {
        set opts [dict merge {-limit 50 -before ""} $args]
        $store callRows [dict get $opts -limit] [dict get $opts -before]
    }
}
# The message module's own procs by their bare names.
namespace eval ::tacky_message_callrows { namespace path [list ::tacky_message {*}[namespace path]] }
