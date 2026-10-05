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
}

snit::type taco_chats {
    option -client -readonly yes

    variable client
    # chat_jid (raw, may have ?join) → max timestamp (usec)
    variable MaxTimestamps {}
    # chat_jid (raw, may have ?join) → 1, flushed on idle
    variable PendingEmits {}
    variable AfterToken ""

    constructor args {
        $self configurelist $args
        set client $options(-client)
        # Load existing max timestamps. Holes are not messages, and the
        # store's activity read already leaves them out.
        set MaxTimestamps [$client message messagestore activity]

        # The message store announces every batch that added rows (holes are
        # never announced), so this replaces the old insert trigger.
        $client bus subscribe $self messagestore:<Inserted> [mymethod OnInserted]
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
    # other devices over PEP (chatsync.tcl, NOTIFY.md 2-3):
    #   chats mute   -acc A -jid J ?-until never|<seconds>|<RFC3339>?
    #   chats unmute -acc A -jid J
    #   chats draft  -acc A -jid J -text T      ("" retracts the draft)
    #   chats drafts -acc A                     -> {jid {text T ts TS}}
    tackymethod mute   {args} { $client chatsync mute {*}$args }
    tackymethod unmute {args} { $client chatsync unmute {*}$args }
    tackymethod draft  {args} { $client chatsync draft {*}$args }
    tackymethod drafts {args} { $client chatsync drafts {*}$args }

    # Pinned messages (RESERVED at 0.9.9-alpha6, reserved.tcl): the names
    # and shapes are the implementation's -- chats.tcl over chatsync.tcl, a
    # private PEP node urn:libtacky:pins:0 synced like the mute list,
    # pinned for this account alone -- so that it replaces these three
    # methods and the <PinnedMessages> event without renaming anything.
    #   chats pin_message      -acc A -jid J -timestamp T  -> list<PinnedMessage>
    #   chats unpin_message    -acc A -jid J -timestamp T  -> list<PinnedMessage>
    #   chats pinned_messages  -acc A -jid J               -> list<PinnedMessage>
    tackymethod pin_message {args} {
        taco_not_implemented "chats pin_message" urn:libtacky:pins:0
    }
    tackymethod unpin_message {args} {
        taco_not_implemented "chats unpin_message" urn:libtacky:pins:0
    }
    tackymethod pinned_messages {args} {
        taco_not_implemented "chats pinned_messages" urn:libtacky:pins:0
    }

    # latest — returns ordered list of chat JIDs (verbatim, so group
    # chats carry their ?join suffix), most recent message first.
    tackymethod latest {args} {
        dict keys [$client message messagestore activity]
    }
}
