# Per-chat author display state.
#
# Encapsulates the MUC-vs-1:1 rule for "what name to show for this
# message's sender" so consumers (GUI) can treat all chats uniformly:
# they get back a dict keyed by stored from_jid → display name.
#
#   tacky author get -acc $acc -chat $chatJid
#       Returns dict from_jid → name. Lazy per-chat; built on first
#       call and kept in sync via the events below.
#
#   tacky listen author <Changed> -acc $acc -chat $chatJid $cmd
#       Fires whenever a name in the cache for $chatJid changes, or
#       a new author appears. Args: -chat -from -name; when several
#       entries change at once (a MAM page, a catch-up, a fresh
#       session), one event for the chat carries them all as
#       -authors {from_jid name ...} instead of -from and -name.
#
# A tracked chat learns its authors from the store as rows land
# (messagestore:<Inserted>), not only when built: a room message from
# someone not present enters the map. What one turn of the event loop
# stores is told once per chat (FlushPending). A fresh session (<Ready>,
# not a resumed one) rebuilds every tracked chat, telling what is new.
#
# Resolution rules:
#   MUC chat (chat_jid `room@muc?join` or `room@muc/nick`):
#       name = [jid resource $fromJid]   (the participant nick)
#   1:1 chat (bare chat_jid):
#       name = roster_item.name → pep_nick.nick → carried nick → bare JID
#       The carried nick is the <nick/> (XEP-0172) the peer's own latest
#       1:1 message or subscribe carried, kept by nick.tcl (its header has
#       the rule): it names a stranger or an unnamed roster item, never a
#       contact the roster names, and a published nick outranks it.

tacky::type tacky_author {
    option -client -readonly yes
    variable client

    # State: dict chatJid -> dict from_jid -> name.
    # Populated lazily on first `get` for a chat.
    variable State

    # dict chatJid -> dict from_jid -> 1: the room entries of State that are
    # there because the occupant is present, not because the store holds a
    # message from it. Such an entry goes when the occupant leaves or
    # changes nick unless the store has a message from it by then: every
    # nick a room ever showed used to stay for the life of the client (the
    # audit of 2026-10-08, S32).
    variable PresenceOnly

    # dict chatJid -> {authors {from_jid 1 ...} mark $mark}: a tracked
    # room's senders the store holds, as of `mark` (messagestore
    # authorsSince), for OccupantsGone. Asked again it reads only the rows
    # stored since, where every leave of a lurker read the whole chat.
    # Sound because, once the store is open, a row enters a chat only by
    # an INSERT, never by an UPDATE (authorsSince). Dropped when we leave
    # the room ourselves or it is destroyed (OnMucLeft, OnMucDestroyed),
    # kept across an involuntary <Left> (a fresh stream's, for every room).
    variable Written

    # dict chatJid -> dict from_jid -> name: entries made since the last
    # FlushPending, told by it as one <Changed> per chat.
    variable Pending
    variable FlushTimer ""

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set State [dict create]
        set PresenceOnly [dict create]
        set Written [dict create]
        set Pending [dict create]
        $client bus subscribe $self messagestore:<Inserted> [mymethod OnInserted]
        $client bus subscribe $self <Ready>           [mymethod OnFreshSession]
        $client bus subscribe $self roster:<Changed>  [mymethod OnRosterChanged]
        $client bus subscribe $self nick:<Changed>    [mymethod OnNickChanged]
        $client bus subscribe $self muc:<Presence>    [mymethod OnMucPresence]
        $client bus subscribe $self muc:<Unavailable> [mymethod OnMucUnavailable]
        $client bus subscribe $self muc:<NickChanged> [mymethod OnMucNickChanged]
        $client bus subscribe $self muc:<Left>        [mymethod OnMucLeft]
        # A destroyed room is left too, told as <Destroyed> alone (since 1.2.7).
        $client bus subscribe $self muc:<Destroyed>   [mymethod OnMucDestroyed]
    }

    destructor {
        catch {$client bus unsubscribe $self}
        tacky::clock after cancel $FlushTimer
    }

    tackymethod get {args} {
        set chatJid [dict get $args -chat]
        if {![dict exists $State $chatJid]} {
            dict set State $chatJid [$self Build $chatJid]
        }
        return [dict get $State $chatJid]
    }

    method Secret {chatJid} {
        expr {[$client privateChat $chatJid] ne ""}
    }

    method Build {chatJid} {
        set d [dict create]
        # A secret chat (otr.tcl) is keyed by the peer's full JID, the shape
        # of a room's PM, and named as the 1:1 it is.
        if {![$self Secret $chatJid] && [IsMucChatJid $chatJid]} {
            # Strip ?join (groupchat) or /nick (PM) to get the room JID
            set roomJid [$self RoomOf $chatJid]
            # Currently-joined occupants
            set present [dict create]
            foreach occ [$client muc occupants -jid $roomJid] {
                set nick [dict get $occ nick]
                dict set d $roomJid/$nick $nick
                dict set present $roomJid/$nick 1
            }
            # Historical authors from message store (occupants who left
            # but whose messages we still display).
            # A row with no author (a notice the store keeps, a bridge's
            # message) or one that is no JID names nobody; it must not take
            # the whole table down with it, and with it a mention's notice.
            dict unset Written $chatJid
            foreach f [dict keys [$self AuthorsOf $chatJid {}]] {
                if {$f eq "" || [catch {jid resource $f} nick]} continue
                dict unset present $f
                if {[dict exists $d $f]} continue
                dict set d $f $nick
            }
            dict set PresenceOnly $chatJid $present
        } else {
            # 1:1: own + peer. Both stored from_jids are bare after
            # Phase 1 normalization.
            set myBare [jid bare [$client cget -jid]]
            dict set d $myBare [$self ResolveBareName $myBare]
            set peerBare [jid norm [jid bare $chatJid]]
            # A Telegram secret chat's own JID is not its author's.
            if {[$client privateChat $chatJid] eq "mtproto"
                    && ![catch {$client mtproto PeerOf $chatJid} p] && $p ne ""} {
                set peerBare $p
            }
            dict set d $peerBare [$self ResolveBareName $peerBare]
        }
        return $d
    }

    # roster name → PEP nick → carried nick → bare itself.
    method ResolveBareName {bareJid} {
        set item [[$client store] roster_item [$client account_id] $bareJid]
        if {$item ne "" && [dict get $item name] ne ""} { return [dict get $item name] }
        set name [$client nick Name $bareJid]
        if {$name ne ""} { return $name }
        return $bareJid
    }

    # Re-resolve $bareJid in every tracked 1:1 chat where it's an
    # author; emit <Changed> on actual diffs.
    method RefreshBareIn1to1 {bareJid} {
        dict for {chatJid entries} $State {
            if {[IsMucChatJid $chatJid] && ![$self Secret $chatJid]} continue
            if {![dict exists $entries $bareJid]} continue
            set oldName [dict get $entries $bareJid]
            set newName [$self ResolveBareName $bareJid]
            if {$newName eq $oldName} continue
            dict set State $chatJid $bareJid $newName
            $client emit author <Changed> \
                -chat $chatJid -from $bareJid -name $newName
        }
    }

    method OnRosterChanged {args} {
        # -action clear has no -jid; conservatively rebuild every tracked
        # 1:1 chat's authors that resolve via roster.
        if {![dict exists $args -jid]} {
            # RefreshBareIn1to1 walks every tracked chat itself, so gather
            # the distinct authors first and refresh each one once.
            set authors [dict create]
            dict for {chatJid entries} $State {
                if {[IsMucChatJid $chatJid] && ![$self Secret $chatJid]} continue
                dict for {fromJid _} $entries {
                    dict set authors $fromJid 1
                }
            }
            dict for {fromJid _} $authors {
                $self RefreshBareIn1to1 $fromJid
            }
            return
        }
        $self RefreshBareIn1to1 [dict get $args -jid]
    }

    method OnNickChanged {args} {
        $self RefreshBareIn1to1 [dict get $args -jid]
    }

    # New MUC participant (or presence update): add an entry if missing.
    # NickChanged is handled implicitly — the new nick generates a fresh
    # <Presence>; the old nick's entry stays while the store has messages
    # from it, so historical messages keep rendering correctly
    # (OccupantGone).
    method OnMucPresence {args} {
        set roomJid [dict get $args -jid]
        set nick    [dict get $args -nick]
        set fromJid $roomJid/$nick
        # Update every tracked chat that maps to this room (could be
        # `room@muc?join` plus zero or more `room@muc/nick` PMs).
        dict for {chatJid entries} $State {
            if {![IsMucChatJid $chatJid]} continue
            if {[string match {*\?join} $chatJid]} {
                regsub {\?join$} $chatJid {} chatRoom
            } else {
                set chatRoom [jid bare $chatJid]
            }
            if {$chatRoom ne $roomJid} continue
            if {[dict exists $entries $fromJid]} continue
            dict set State $chatJid $fromJid $nick
            dict set PresenceOnly $chatJid $fromJid 1
            $client emit author <Changed> \
                -chat $chatJid -from $fromJid -name $nick
        }
    }

    method OnMucUnavailable {args} {
        $self OccupantsGone [dict get $args -jid] [list "[dict get $args -jid]/[dict get $args -nick]"]
    }

    method OnMucNickChanged {args} {
        $self OccupantsGone [dict get $args -jid] [list "[dict get $args -jid]/[dict get $args -oldNick]"]
    }

    # We are out of the room: nobody in it is present any more. Its senders
    # kept for OccupantsGone go only when we left it ourselves (-involuntary
    # 0): muc tells an involuntary <Left> for every room on each fresh,
    # non-resumed stream, and the rejoin that follows would read every
    # room's chat whole again. A join after our own leave brings occupants
    # back, and the first leave after it reads the chat whole once.
    method OnMucLeft {args} {
        set roomJid [dict get $args -jid]
        $self OccupantsGone $roomJid *
        if {![dict getdef $args -involuntary 1]} { $self ForgetWritten $roomJid }
    }

    # The room is gone: no join brings its occupants back.
    method OnMucDestroyed {args} {
        set roomJid [dict get $args -jid]
        $self OccupantsGone $roomJid *
        $self ForgetWritten $roomJid
    }

    method ForgetWritten {roomJid} {
        foreach chatJid [dict keys $Written] {
            if {[$self RoomOf $chatJid] eq $roomJid} { dict unset Written $chatJid }
        }
    }

    # Occupants of $roomJid gone ($fromJids, or * for all): a presence-only
    # entry of theirs goes from every tracked chat of the room, unless the
    # store has a message from it now. The store is asked once per chat,
    # and only when such an entry is there.
    method OccupantsGone {roomJid fromJids} {
        dict for {chatJid marks} $PresenceOnly {
            if {[$self RoomOf $chatJid] ne $roomJid} continue
            if {$fromJids eq "*"} {
                set gone [dict keys $marks]
            } else {
                set gone {}
                foreach f $fromJids {
                    if {[dict exists $marks $f]} { lappend gone $f }
                }
            }
            if {![llength $gone]} continue
            set authors [$self AuthorsOf $chatJid $gone]
            foreach f $gone {
                dict unset PresenceOnly $chatJid $f
                if {[dict exists $authors $f]} continue
                if {[dict exists $State $chatJid]} { dict unset State $chatJid $f }
            }
        }
    }

    # The senders the store holds for $chatJid, as a dict from_jid -> 1:
    # the set Written keeps, brought up to date by the rows stored since
    # its mark. The set only grows; a row deleted since could leave a
    # sender in it the store no longer has, so when one of $check (the
    # occupants about to go) is in it, it is read whole again. One that is
    # not needs no such care: no row of it was there at the mark, nor came
    # after.
    method AuthorsOf {chatJid check} {
        set mark ""
        set known [dict create]
        if {[dict exists $Written $chatJid]} {
            set known [dict get $Written $chatJid authors]
            set mark [dict get $Written $chatJid mark]
            foreach f $check {
                if {[dict exists $known $f]} { set mark ""; break }
            }
        }
        set got [$client message messagestore authorsSince $chatJid $mark]
        if {[dict get $got full]} { set known [dict create] }
        foreach f [dict get $got authors] { dict set known $f 1 }
        dict set Written $chatJid [dict create authors $known mark [dict get $got mark]]
        return $known
    }

    # Rows stored in a chat (messagestore:<Inserted>): a sender of a message
    # row the tracked chat has no entry for enters it (a room's under its
    # nick), told at the end of the turn; a presence-only entry that wrote
    # is one the store now holds. An untracked chat is left to its Build.
    method OnInserted {args} {
        set chatJid [dict get $args -jid]
        if {![dict exists $State $chatJid]} return
        set muc [IsMucChatJid $chatJid]
        foreach ts [dict get $args -timestamps] {
            set row [$client message messagestore rowFacts $chatJid $ts]
            if {$row eq "" || [dict get $row kind] ne "message"} continue
            set fromJid [dict get $row from_jid]
            if {$fromJid eq ""} continue
            if {[dict exists $PresenceOnly $chatJid $fromJid]} {
                dict unset PresenceOnly $chatJid $fromJid
            }
            if {[dict exists $State $chatJid $fromJid]} continue
            if {$muc} {
                # No JID names nobody, as in Build: a line of ours written to
                # a room we have no nick in yet is filed under "room/".
                if {[catch {jid resource $fromJid} name] || $name eq ""} continue
            } else {
                set name [$self ResolveBareName $fromJid]
            }
            dict set State $chatJid $fromJid $name
            $self Tell $chatJid $fromJid $name
        }
    }

    # A fresh session: the rooms, their occupants and what the store got in
    # between are the new session's, so every tracked chat is built again;
    # the entries new or renamed by it are told. One the rebuild no longer
    # has (a presence-only nick of the old session) is simply gone.
    method OnFreshSession {args} {
        set PresenceOnly [dict create]
        dict for {chatJid old} $State {
            set new [$self Build $chatJid]
            dict set State $chatJid $new
            dict for {fromJid name} $new {
                if {[dict exists $old $fromJid] && [dict get $old $fromJid] eq $name} continue
                $self Tell $chatJid $fromJid $name
            }
        }
    }

    # Queue an entry for the turn's <Changed> of $chatJid.
    method Tell {chatJid fromJid name} {
        dict set Pending $chatJid $fromJid $name
        if {$FlushTimer eq ""} {
            set FlushTimer [tacky::clock after idle [mymethod FlushPending]]
        }
    }

    # One <Changed> per chat for what the turn queued: -from and -name for a
    # single entry, as ever; -authors for several.
    method FlushPending {} {
        set FlushTimer ""
        set pending $Pending
        set Pending [dict create]
        dict for {chatJid entries} $pending {
            if {![dict exists $State $chatJid]} continue
            if {[dict size $entries] == 1} {
                lassign $entries fromJid name
                $client emit author <Changed> \
                    -chat $chatJid -from $fromJid -name $name
            } else {
                $client emit author <Changed> -chat $chatJid -authors $entries
            }
        }
    }

    method RoomOf {chatJid} {
        if {[string match {*\?join} $chatJid]} {
            regsub {\?join$} $chatJid {} room
            return $room
        }
        return [jid bare $chatJid]
    }
}

# The sender's name for a line of words (a chat list's me_text, a
# notification's -nick and its "* <name> <rest>" body), from the author
# table `names` of the chat: since 1.2.17 a 1:1 peer the table names by
# the bare JID itself (no roster name, no published or carried nick) is
# named by the JID's local part, as a host draws them, not by the address.
# A room's `room/nick` keeps its nick, and our own bare JID ($ownBare)
# keeps whatever the table gives it.
proc AuthorShownName {names fromJid ownBare} {
    if {$fromJid eq ""} { return "" }
    set name $fromJid
    if {[dict exists $names $fromJid]} { set name [dict get $names $fromJid] }
    if {[string first / $fromJid] >= 0} { return $name }
    if {[string equal -nocase $fromJid $ownBare]} { return $name }
    if {![string equal -nocase $name $fromJid]} { return $name }
    set at [string first @ $fromJid]
    if {$at <= 0} { return $name }
    return [string range $fromJid 0 [expr {$at - 1}]]
}
