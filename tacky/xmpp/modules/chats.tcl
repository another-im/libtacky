if 0 {
    Recent chats ordering by last message.

    Provides a "latest" method that returns chat JIDs ordered by last
    message timestamp, and emits chats <Updated> when a genuinely new
    message arrives (not backfill/catchup).

    Backfill stability:
        The constructor loads MAX(timestamp) per chat_jid from
        chat_message.  The trigger fires on every INSERT, but only
        emits when the timestamp exceeds the known max — so catchup
        messages (older timestamps) are silently skipped.

    Debouncing:
        New JIDs are collected in PendingEmits.  An `after idle`
        flush emits one chats <Updated> per JID, collapsing batch
        INSERTs into a single event.

    On screen (upstream tacky 08ad4a4):
        chats show    -acc A -jid J               J is on screen
        chats hide    -acc A -jid J               it is not any more
        chats view    -acc A -jid J -timestamp T  T: newest row on screen
        chats looking -acc A -jid J  -> bool      shown and the app active
        A chat is looked at while shown and the client is active (its
        set_active, XEP-0352's word). Only then does a view read it, and
        notify never alerts for it. Show is membership, not a count.
        A view of a chat not shown is dropped; one while the app is
        inactive is held and read when the client becomes active
        (<Active> on the bus). Memory-only: the host hides on background
        and lock.
}

snit::type tacky_chats {
    option -client -readonly yes

    variable client
    # chat_jid (raw, may have ?join) → max timestamp (usec)
    variable MaxTimestamps {}
    # chat_jid (raw, may have ?join) → 1, flushed on idle
    variable PendingEmits {}
    variable AfterToken ""
    # chat_jid (raw) -> the newest view held while the app was inactive, 0
    # for none; a chat is shown while it is a key here
    variable Shown {}

    constructor args {
        $self configurelist $args
        set client $options(-client)
        # Load existing max timestamps. Holes are not messages, and the
        # store's activity read already leaves them out.
        set MaxTimestamps [$client message messagestore activity]

        # The message store announces every batch that added rows (holes are
        # never announced), so this replaces the old insert trigger.
        $client bus subscribe $self messagestore:<Inserted> [mymethod OnInserted]
        $client bus subscribe $self <Active> [mymethod ApplyHeld]
    }

    destructor {
        catch {$client bus unsubscribe $self}
        catch {after cancel $AfterToken}
    }

    method OnInserted {args} {
        array set opts $args
        foreach ts $opts(-timestamps) {
            $self OnMessage $opts(-jid) $ts
        }
    }

    # A chat whose history was dropped whole (muc decline_invite): a message
    # arriving later is new again, whatever its timestamp.
    method Forget {chatJid} {
        dict unset MaxTimestamps $chatJid
    }

    method OnMessage {chat_jid timestamp} {
        # Skip backfill: only emit for genuinely new messages
        if {[dict exists $MaxTimestamps $chat_jid] &&
            $timestamp <= [dict get $MaxTimestamps $chat_jid]} {
            return ""
        }
        dict set MaxTimestamps $chat_jid $timestamp

        dict set PendingEmits $chat_jid 1
        after cancel $AfterToken
        set AfterToken [after idle [mymethod FlushEmits]]
        return ""
    }

    method FlushEmits {} {
        set AfterToken ""
        set pending $PendingEmits
        set PendingEmits [dict create]
        dict for {jid _} $pending {
            $client emit chats <Updated> -jid $jid
        }
    }

    # The mute policy and the draft of a chat, synced to the account's
    # other devices over PEP (chatsync.tcl; docs/protocol/mute-0.md, drafts-0.md):
    #   chats mute   -acc A -jid J ?-until never|<seconds>|<RFC3339>? ?-mentions 0|1?
    #                (-mentions 1: a room's mentions still alert; ignored on a 1:1)
    #   chats unmute -acc A -jid J
    #   chats draft  -acc A -jid J -text T      ("" retracts the draft)
    #   chats drafts -acc A                     -> {jid {text T ts TS}}
    # Plain methods: chatsync's tackymethods answer the caller, once.
    method mute   {args} { $client chatsync mute {*}$args }
    method unmute {args} { $client chatsync unmute {*}$args }
    method draft  {args} { $client chatsync draft {*}$args }
    method drafts {args} { $client chatsync drafts {*}$args }
    # Pinned messages, the account's own, synced the same way:
    #   chats pin_message     -acc A -jid J -timestamp TS
    #   chats unpin_message   -acc A -jid J -timestamp TS
    #   chats pinned_messages -acc A -jid J  -> [{id at timestamp}...]
    method pin_message     {args} { $client chatsync pin_message {*}$args }
    method unpin_message   {args} { $client chatsync unpin_message {*}$args }
    method pinned_messages {args} { $client chatsync pinned_messages {*}$args }

    tackymethod show {args} {
        array set opts $args
        if {![dict exists $Shown $opts(-jid)]} { dict set Shown $opts(-jid) 0 }
    }

    tackymethod hide {args} {
        array set opts $args
        dict unset Shown $opts(-jid)
    }

    tackymethod view {args} {
        set args [$client message RowArgs $args 1 -id -timestamp -jid]
        array set opts $args
        set chatJid $opts(-jid)
        set ts $opts(-timestamp)
        if {![dict exists $Shown $chatJid]} return
        if {![$client active]} {
            if {$ts > [dict get $Shown $chatJid]} { dict set Shown $chatJid $ts }
            return
        }
        $self Read $chatJid $ts
    }

    tackymethod looking {args} {
        array set opts $args
        expr {[dict exists $Shown $opts(-jid)] && [$client active]}
    }

    # The client became active: read the views held meanwhile.
    method ApplyHeld {args} {
        dict for {chatJid ts} $Shown {
            if {$ts <= 0} continue
            dict set Shown $chatJid 0
            $self Read $chatJid $ts
        }
    }

    # Only a forward move, so the displayed marker goes out once. In a room
    # mark_displayed sends no marker, only the XEP-0490 read point.
    method Read {chatJid ts} {
        set readTs [dict get [$client message own_read -chat $chatJid] timestamp]
        if {$ts <= $readTs} return
        $client message mark_own_read -chat $chatJid -timestamp $ts
        $client message mark_displayed -chat $chatJid -timestamp $ts
    }

    # latest — returns ordered list of chat JIDs (verbatim, so group
    # chats carry their ?join suffix), most recent message first.
    tackymethod latest {args} {
        dict keys [$client message messagestore activity]
    }
}
