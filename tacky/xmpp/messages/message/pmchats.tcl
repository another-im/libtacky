if 0 {
    A room's private chat follows its occupant: the message module's part
    `pmchats`.

    A room's private chat is keyed by the other side's address, room/nick
    (PeerChat), and a nick is no person: it changes, and once left anyone may
    take it. The chat follows the person:
      by the room's word (XEP-0045 7.6): an occupant's unavailable presence
          with status 303 names its new nick (muc <NickChanged>), and the
          chat moves to room/new (move)
      by a private message from room/X whose occupant id (XEP-0421, one the
          room vouches for) the other side of another chat of the room,
          room/Y, wrote under: the same person, whose 303 we missed (we were
          away; an archived message). The chat moves to the nick the person
          holds in the room now, and stays where it is while they are not in
      likewise by the real JID where the room shows it (muc SenderRealJid),
          remembered per room and person
    A nick alone joins nothing: room/X after a leave and a join may be
    someone else. A chat moves onto one that holds messages already only when
    the other side of both wrote under the same occupant id; else both stay
    as they are. Our own nick change moves nothing: the chat's key is the
    other side's address, and our sends go to it from whatever nick we hold.

    A moved chat leaves an alias room/old -> room/new: a copy of a message
    the chat holds already that names the old address (the account's archive,
    a carbon) files under the new one by its ids, so it is no message of a
    chat of its own.

    Kept in the account's store: pm_alias (room/old -> room/new) and pm_peer
    ({room realBareJid} -> the chat).

    The face:
      chatOf ROOM NICK STANZA ?INCOMING?   the chat a stanza to or from the
                                 occupant files under; INCOMING 1 when the
                                 occupant sent it
      renamed -jid ROOM -oldNick O -newNick N ?-self 1?   (muc:<NickChanged>)
      move FROM TO               1 when the chat moved, whole
      reader CHAT STANZA         who sent a marker: {occupantId since}, {}
      readFrom CHAT TARGET ?OCC? ?SINCE?   from which stamp on ours were
                                 sent to them; by `reader`'s answer

    Of the message module it asks `senders occupantOf` and
    `senders nickHeldSince`, and tells it ChatMoved: what waits to go out in the chat goes from the new one.
}

tacky::type tacky_message_pmchats {
    option -client -readonly yes
    option -message -readonly yes
    # The message store (messagestore.tcl).
    option -store -readonly yes

    variable client
    variable message
    variable store

    # room/nick -> the {occupantId realJid} the chat was found to be with
    # (Follow), so the store is asked once per chat and person.
    variable Seen {}
    # room/old -> room/new or "" (pm_alias, read once).
    variable Aliases {}
    # {room realJid} -> chat or "" (pm_peer, read once).
    variable Peers {}

    constructor {args} {
        $self configurelist $args
        set client $options(-client)
        set message $options(-message)
        set store $options(-store)
    }

    # The chat a stanza to or from the occupant room/nick files under:
    # room/nick unless the person's chat is another (the header). $incoming
    # 1 when the occupant sent it.
    method chatOf {room nick stanza {incoming 1}} {
        set chat $room/$nick
        if {[catch {$self Follow $room $nick $stanza $incoming} to]} {
            jlog warn "$chat: following its occupant failed: $to"
            return $chat
        }
        return $to
    }

    # chatOf's answer, the person's other chat moved here first.
    method Follow {room nick stanza incoming} {
        set chat $room/$nick
        # A copy of a message a moved chat holds.
        set alias [$self AliasEnd $chat]
        if {$alias ne "" && [$store holdsAnyId $alias [StanzaIds $stanza]]} {
            return $alias
        }
        if {!$incoming} { return $chat }
        set occ [$message senders occupantOf $stanza]
        set real ""
        catch {set real [$client muc SenderRealJid $room $nick $occ]}
        if {$occ eq "" && $real eq ""} { return $chat }
        set key [list $occ $real]
        if {[dict exists $Seen $chat] && [dict get $Seen $chat] eq $key} { return $chat }
        # Another chat of the room with this person: by the occupant-id its
        # other side wrote under, else by the real JID remembered for it.
        set other ""
        foreach c [$store pmChatsOf $room $occ] {
            if {$c ne $chat} { set other $c; break }
        }
        if {$other eq "" && $real ne ""} {
            set c [$self PersonChat $room $real]
            if {$c ne "" && $c ne $chat && [$store hasChat $c]
                    && ($occ eq "" || [$store peerOccupantId $c] in [list "" $occ])} {
                set other $c
            }
        }
        set target $chat
        if {$other ne ""} {
            # Where the person is now; not in the room, their chat stays.
            set now ""
            catch {set now [$client muc NickOfMention $room $occ $real]}
            set target [if {$now ne ""} {string cat "$room/$now"} else {string cat $other}]
            if {$other ne $target && ![$self move $other $target]} {
                set target $other
            }
            # This chat too, when it is the same person's (one split
            # before this build followed nicks).
            if {$chat ne $target && $occ ne ""
                    && [$store peerOccupantId $chat] eq $occ} {
                $self move $chat $target
            }
        }
        if {$real ne ""} { $self NotePerson $room $real $target }
        if {$target eq $chat} { dict set Seen $chat $key }
        return $target
    }

    # The ids a stanza names its message by: its stanza-ids, its origin-id
    # and its own id.
    proc StanzaIds {stanza} {
        set ids [xsearch $stanza stanza-id -ns urn:xmpp:sid:0 -get @id]
        lappend ids {*}[xsearch $stanza origin-id -ns urn:xmpp:sid:0 -get @id]
        lappend ids [xsearch $stanza -get @id]
        lsort -unique [lmap id $ids { if {$id eq ""} continue; string cat $id }]
    }

    # An occupant's nick change (muc <NickChanged>, status 303): their
    # private chat goes with them. Ours moves nothing (the header).
    method renamed {args} {
        if {[dict getdef $args -self 0]} return
        set room [jid norm [dict get $args -jid]]
        set old [dict getdef $args -oldNick ""]
        set new [dict getdef $args -newNick ""]
        if {$old eq "" || $new eq "" || $old eq $new} return
        if {[catch {$self move $room/$old $room/$new} err]} {
            jlog warn "$room/$old: following the nick change to $new failed: $err"
        }
    }

    # The chat $from moved whole to $to, the same person's: its rows
    # (messagestore moveChat), its pin, unread mark and closing (chatlist
    # moveChat, which tells the host chatlist <Moved>), its mute and its
    # being shown. 1 when it moved; 0 when there was nothing to move, or
    # $to holds messages whose other side is not proven the same person
    # (the header).
    method move {from to} {
        if {$from eq $to || ![$store hasChat $from]} { return 0 }
        if {[$store hasChat $to]} {
            set a [$store peerOccupantId $from]
            if {$a eq "" || $a ne [$store peerOccupantId $to]} {
                jlog inform "$from: the chat stays, $to holds another one"
                return 0
            }
        }
        $store moveChat $from $to
        # A refusal of one that is with the session finds it, and the lines
        # not out yet go from there.
        $message ChatMoved $from $to
        dict unset Seen $from
        dict unset Seen $to
        $self NoteAlias $from $to
        if {[$client has chats]} { catch {$client chats moveChat $from $to} }
        if {[$client has chatlist]} { $client chatlist moveChat $from $to }
        catch {$client chatsync movePolicy $from $to}
        jlog inform "$from: the chat follows its occupant to $to"
        return 1
    }

    # Who sent a marker in a room's private chat: {occupantId since}, since
    # when they have held the nick (live only), or {} for another chat and
    # for a room that vouches for nobody.
    method reader {chatJid stanza} {
        if {![IsMucChatJid $chatJid] || [IsRoomChatJid $chatJid]} { return {} }
        set occ [$message senders occupantOf $stanza]
        if {$occ eq ""} { return {} }
        set from [xsearch $stanza -get @from]
        list $occ [$message senders nickHeldSince [jid bare $chatJid] [jid resource $from] $stanza 1]
    }

    # The stamp from which on ours in a room's private chat, up to the one
    # $targetId names, were sent to the occupant $occ, whose marker covers
    # those alone: a nick is left and taken again, and what went to its
    # holder before is not read by the next. 0, all of them, while nobody
    # else wrote in the chat before that one. Else since $occ came under the
    # nick or first wrote there after the other did, the earlier; neither
    # known, none is theirs.
    method readFrom {chatJid targetId {occ ""} {since ""}} {
        if {$occ eq ""} { return 0 }
        set target [$store markerTargetTs $chatJid $targetId]
        if {$target eq ""} { return 0 }
        set room [jid bare $chatJid]
        set before [$store newestOfOthers $chatJid $occ $target]
        while {[llength $before] && [$client muc SameOccupant $room $occ [lindex $before 1]]} {
            set before [$store newestOfOthers $chatJid $occ [lindex $before 0]]
        }
        if {![llength $before]} { return 0 }
        set other [lindex $before 0]
        set known [lmap at [list $since [$store oldestPeerAfter $chatJid $other]] {
            if {$at eq ""} continue
            set at
        }]
        if {![llength $known]} { return 9223372036854775807 }
        expr {max($other + 1, [tcl::mathfunc::min {*}$known])}
    }

    method AliasOf {chat} {
        if {![dict exists $Aliases $chat]} {
            set to ""
            catch {set to [[$client store] module_get_text [$client account_id] pm_alias $chat]}
            dict set Aliases $chat $to
        }
        return [dict get $Aliases $chat]
    }

    # The chat room/old's messages are in now: its alias, that one's, and
    # so on (a person renamed more than once); "" when it has none.
    method AliasEnd {chat} {
        set seen [list $chat]
        set end ""
        while {[set next [$self AliasOf $chat]] ne "" && $next ni $seen} {
            lappend seen $next
            set end [set chat $next]
        }
        return $end
    }

    # room/old -> room/new kept; room/new, a chat again, is nobody's
    # alias.
    method NoteAlias {from to} {
        set ops [list [::tacky::core::storage::op_module_put_text \
            [$client account_id] pm_alias $from $to]]
        dict set Aliases $from $to
        if {[$self AliasOf $to] ne ""} {
            lappend ops [::tacky::core::storage::op_module_delete [$client account_id] pm_alias $to]
            dict set Aliases $to ""
        }
        catch {[$client store] commit $ops}
    }

    # The chat remembered for a real JID in a room, "" for none.
    method PersonChat {room real} {
        set key [list $room $real]
        if {![dict exists $Peers $key]} {
            set c ""
            catch {set c [[$client store] module_get_text [$client account_id] pm_peer $key]}
            dict set Peers $key $c
        }
        return [dict get $Peers $key]
    }

    method NotePerson {room real chat} {
        if {[$self PersonChat $room $real] eq $chat} return
        dict set Peers [list $room $real] $chat
        catch {[$client store] commit [list [::tacky::core::storage::op_module_put_text \
            [$client account_id] pm_peer [list $room $real] $chat]]}
    }
}
# The message module's own procs by their bare names.
namespace eval ::tacky_message_pmchats { namespace path [list ::tacky_message {*}[namespace path]] }
