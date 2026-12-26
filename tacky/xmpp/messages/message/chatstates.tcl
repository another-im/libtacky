if 0 {
    tacky_message_chatstates - who is typing, both ways (XEP-0085): the
    message module's part `chatstates`.

    A state is told, never stored. Ours go to a contact only once its client
    has shown that it takes them, and to nobody when the setting
    send_chat_states is off.

    The face:
      NoteChatState CHAT STANZA ?NICK?   one came, or a message without one
      chat_state -chat C -state S        ours goes (the wire's)
      WantsActive CHAT                   whether a line of ours carries <active/>
      ChatStatesSupported CHAT           1, 0, or "" while not known
      ChatStatesEnabled                  the setting
      moved FROM TO                      a private chat has another address

    Of the message module it asks Syncing; of its other parts writers
    (private, isPrivate: whose the chat is) and, through the module, markers'
    IfMarkerParty: who may learn that we are there.
}

tacky::type tacky_message_chatstates {
    option -client -readonly yes
    option -message -readonly yes
    # The message store (messagestore.tcl).
    option -store -readonly yes

    variable client
    variable message
    variable store

    # XEP-0085 §5.1, per 1:1 chat or PM: 1 the peer sends chat states, 0 it
    # answered without one (ChatStatesSupported). Memory only: a peer's
    # client may change, and the next message tells again.
    variable ChatStatesSeen {}

    constructor {args} {
        $self configurelist $args
        set client $options(-client)
        set message $options(-message)
        set store $options(-store)
    }

    # XEP-0085 in: a peer's <composing/>, <paused/>, <active/>, <inactive/>
    # or <gone/> beside or instead of a body. Not stored -- typing is not
    # history -- only told: message <ChatState> -jid $chat -state $state,
    # with -nick the occupant's in a room (-jid is room?join there).
    #
    # It also settles §5.1's negotiation for a 1:1 chat or a PM: a state
    # from the peer says its client takes them, and a message with a body
    # and no state at all says it does not, so we stop sending ours.
    #
    # Nobody is typing in a state that comes late -- held offline by the
    # server, a room's history replayed on join (both carry <delay/>) -- or
    # while a sync runs: those still settle the negotiation,
    # but are not told.
    method NoteChatState {chatJid stanza {nick ""}} {
        foreach n [xsearch $stanza * -ns http://jabber.org/protocol/chatstates] {
            set state [dict get $n tag]
            if {$state in {active composing paused inactive gone}} {
                if {![IsRoomChatJid $chatJid]} { $self NoteStatesSeen $chatJid 1 }
                # XEP-0085 §5.5: <gone/> is no state of a room's occupant.
                if {$state eq "gone" && $nick ne "" && [IsRoomChatJid $chatJid]} return
                if {[llength [xsearch $stanza delay -ns urn:xmpp:delay]]
                        || [$message Syncing $chatJid]} return
                if {$nick ne ""} {
                    $client emit message <ChatState> -jid $chatJid -state $state -nick $nick
                } else {
                    $client emit message <ChatState> -jid $chatJid -state $state
                }
                return
            }
        }
        if {![IsRoomChatJid $chatJid] && [xsearch $stanza body -get body] ne ""} {
            $self NoteStatesSeen $chatJid 0
        }
    }

    # MaxChatStatesSeen chats of the newest: anyone can mint a PM nick or a JID.
    method NoteStatesSeen {chatJid v} {
        dict unset ChatStatesSeen $chatJid
        dict set ChatStatesSeen $chatJid $v
        while {[dict size $ChatStatesSeen] > $::tacky_message::MaxChatStatesSeen} {
            DropOldestKey ChatStatesSeen
        }
    }

    # XEP-0085 §5.1: whether $chatJid takes chat states -- 1 when it said
    # so (a state of its own, or the chatstates feature in a resource's
    # caps), 0 when it answered a message of ours without one, "" while
    # nothing is known. A room is 1: its occupants' clients each decide.
    method ChatStatesSupported {chatJid} {
        if {[IsRoomChatJid $chatJid]} { return 1 }
        if {[dict exists $ChatStatesSeen $chatJid]} { return [dict get $ChatStatesSeen $chatJid] }
        if {![IsMucChatJid $chatJid] && ![catch {$client caps peerHas [jid bare $chatJid] \
                {http://jabber.org/protocol/chatstates}} has] && $has} {
            return 1
        }
        return ""
    }

    # Whether a message with a body to $chatJid carries <active/> (XEP-0085
    # §5.1): while support is unknown or known, never once the peer showed
    # it has none, and never when the setting is off.
    method WantsActive {chatJid} {
        if {![$self ChatStatesEnabled]} { return 0 }
        return [expr {[$self ChatStatesSupported $chatJid] ne "0"}]
    }

    # The account's privacy choice send_chat_states (privacy.tcl); unset
    # means on. Gates outgoing chat states.
    method ChatStatesEnabled {} {
        if {[catch {tacky_privacy_value $client send_chat_states} v]} {
            return 1
        }
        return [expr {$v ne "0"}]
    }

    # chat_state -chat $chatJid -state composing|paused|active|inactive|gone
    # XEP-0085 out: a bodyless message with the state and a no-store hint,
    # so no archive keeps a keystroke. Nothing is stored here either. Silent
    # when the setting turns it off, to a room we are not in, and to a 1:1
    # peer (or a PM's occupant) not known to take them (§5.1: a standalone
    # notification only once the peer said it does; until then our
    # messages' <active/> asks). Like a receipt, it goes only to a party
    # that sees our presence (IfMarkerParty): typing says we are online and
    # at the chat. <gone/> is never sent to a room (§5.5). Each carries an
    # origin-id (XEP-0359), its id.
    method chat_state {args} {
        array set opts {-chat "" -state ""}
        array set opts $args
        if {$opts(-state) ni {active composing paused inactive gone}} {
            error "chat_state: unknown state \"$opts(-state)\""
        }
        if {![$self ChatStatesEnabled]} return
        if {$opts(-chat) eq ""} return
        # An MTProto secret chat types through its gateway (mtproto.tcl);
        # an OTR one sends no chat state at all.
        set private [$message writers private $opts(-chat)]
        if {$private ne "" && [$client ask of privately ChatState $private]} {
            return [$client $private ChatState $opts(-chat) $opts(-state)]
        }
        if {[$message writers isPrivate $opts(-chat)]} return
        set state $opts(-state)
        if {[IsRoomChatJid $opts(-chat)]} {
            regsub {\?join$} $opts(-chat) {} roomJid
            if {$state eq "gone"} return
            if {[catch {$client muc is_joined -jid $roomJid} joined] || !$joined} return
            set rid [new_wire_id]
            $client write [j message -to $roomJid -type groupchat -id $rid {
                j $state -ns http://jabber.org/protocol/chatstates
                j no-store -ns urn:xmpp:hints
                j origin-id -ns urn:xmpp:sid:0 -id $rid
            }]
            return
        }
        if {[$self ChatStatesSupported $opts(-chat)] ne "1"} return
        $message IfMarkerParty $opts(-chat) [list $self WriteChatState $opts(-chat) $state]
    }

    # The chat FROM is TO from now on (ChatMoved).
    method moved {from to} {
        if {[dict exists $ChatStatesSeen $from]} {
            $self NoteStatesSeen $to [dict get $ChatStatesSeen $from]
            dict unset ChatStatesSeen $from
        }
    }

    # A 1:1 chat state, once IfMarkerParty let it go.
    method WriteChatState {to state} {
        set rid [new_wire_id]
        $client write [j message -to $to -type chat -id $rid {
            j $state -ns http://jabber.org/protocol/chatstates
            j no-store -ns urn:xmpp:hints
            j origin-id -ns urn:xmpp:sid:0 -id $rid
        }]
    }
}
# The message module's own procs by their bare names.
namespace eval ::tacky_message_chatstates { namespace path [list ::tacky_message {*}[namespace path]] }
