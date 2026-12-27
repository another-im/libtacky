if 0 {
    tacky_matrix_chatrooms - which room a chat is, what is known of it, and
    whether what goes there is encrypted (megolm-0 5): the part `chatrooms`.

    Two makers of a room's facts: ourselves, for a chat between XMPP accounts
    (NativeFacts: its members as the muc module has them, the id reckoned
    from the address), and the bridge, for one through a gateway (RoomTaken).
    The mark `native 1` of a row says it is the former; nothing else does.

    A chat that was encrypted stays so: its row says it, or a line of it is
    here, read or waiting, that was (ChatWasEncrypted). Where that cannot be
    told, it counts as encrypted.

    A send whose room's members are not known yet waits for them, for a while
    (NativeWait).

    The face:
      Load, start, stop      from the rows; the stream came, went
      RoomOf CHAT, RoomIdOf CHAT, JidsOf ROOM, RoomJids, RoomIs CHAT ROOM
      RoomInfo CHAT CMD      the facts asked: {ok ROOM} | {missing} | {error TEXT}
      AskedAt ROOM, Stale ROOM   when they were, and that they are old
      RoomTaken, Rebind, Unbind   the bridge's (bridge.tcl)
      TakeNative CHAT ?ON?, NativeFacts, NativeRoomId, IsMegolm, IsRoomChat   ours
      ChatWasEncrypted CHAT, KeptSealed CHAT, SealedSeen CHAT
      RoomSaysSealed ROOM    whether that room itself is, whatever the chat was before
      ChatEncrypts CHAT, GatewaySealed   a gateway's chat known as encrypted by
                             the gateway's word alone; all of those known
      NativeWait, NativeWaitDone   the queue's: a send waits for the members
      XmppRoom ROOM ?SENDER? whether a room is known to be between XMPP accounts

    What it holds to: a room-info or an event names no room of another chat,
    and turns no encryption off.

    In the store: room/<room>, sealed/<bare JID> (rows.tcl's head).
}

tacky::type tacky_matrix_chatrooms {
    option -client -readonly yes
    option -matrix -readonly yes
    option -rows -readonly yes
    option -olmdevice -readonly yes
    option -syncedkeys -readonly yes
    option -olmusers -readonly yes
    option -roomsession -readonly yes
    option -keysin -readonly yes
    option -bridge -readonly yes
    option -sendqueue -readonly yes
    option -eventsin -readonly yes

    variable client
    # The facade (matrix.tcl): everything of the module this part does not own.
    variable matrix
    # The module's rows (rows.tcl).
    variable olmrows
    # The part `eventsin`.
    variable eventsin
    # The part `sendqueue`.
    variable sendqueue
    # The part `device`.
    variable olmdevice
    # The part `secrets`.
    variable syncedkeys
    # The part `users`.
    variable olmusers
    # The part roomsession.
    variable roomsession
    # The part keysin.
    variable keysin
    # The part `bridge`.
    variable bridge

    # 1 between start and stop.
    variable Live 0
    # bare chat JID (no ?join) -> room id
    variable JidRoom {}
    variable Fresh {}
    # chat -> {since MS job JOB timer ID}: a send parked for its room's facts
    # (NativeWait)
    variable NativeWaits {}
    variable ChatIdsOf {}
    # Room ids found to be XMPP rooms' with no row of theirs here -> 1.
    variable XmppIds {}
    # bare JID -> 0: no sealed line of the chat is here (LinesSealed); 1: a
    # Megolm event of it has come (OpenMegolm), its row stored or about to be.
    variable LinesKnown {}

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set matrix $options(-matrix)
        set olmrows $options(-rows)
        set olmdevice $options(-olmdevice)
        set syncedkeys $options(-syncedkeys)
        set olmusers $options(-olmusers)
        set roomsession $options(-roomsession)
        set keysin $options(-keysin)
        set bridge $options(-bridge)
        set sendqueue $options(-sendqueue)
        set eventsin $options(-eventsin)
    }

    destructor {
        dict for {chat w} $NativeWaits {
            if {[dict get $w timer] ne ""} { tacky::clock after cancel [dict get $w timer] }
        }
    }

    method Load {} {
        foreach k [$olmrows by namespace room] {
            set v [$olmrows Get $k]
            if {![catch {dict get $v jid} j] && $j ne "" && ![dict getdef $v alt 0]} {
                dict set JidRoom $j [string range $k 5 end]
            }
        }
        foreach k [$olmrows Keys sealed/*] { dict set LinesKnown [string range $k 7 end] 1 }
    }
    method start {} {
        set Live 1
        set Fresh [dict create]
    }
    method stop {} {
        set Live 0
        # A parked send is still the head of its queue: planned again at
        # the next <Ready> (Pump), its wait started afresh.
        dict for {chat w} $NativeWaits {
            if {[dict get $w timer] ne ""} { tacky::clock after cancel [dict get $w timer] }
        }
        set NativeWaits {}
    }

    method RoomIs {chat room} { dict set JidRoom [Bare $chat] $room }
    # A line of CHAT is known to have been encrypted.
    method SealedSeen {chat} { dict set LinesKnown [Bare $chat] 1 }

    # Whether ROOM is known to be one between XMPP accounts, of which the key
    # backup says nothing to a homeserver: its row says so, or, with no row
    # yet (its first key comes before its first line), its id is the one
    # megolm-0 §5 gives the chat with SENDER, who brought the key, a room we
    # are in, or, for a key of our own devices', the chat with a contact or
    # another whose address we know. Any other counts as a Matrix one.
    method XmppRoom {room {sender ""}} {
        set r [$olmrows Get room/$room]
        if {$r ne ""} { return [RowOurs $r] }
        if {[dict exists $XmppIds $room]} { return 1 }
        # (Our ids are 43 characters and a domain.)
        if {![regexp {^![A-Za-z0-9_-]{43}:} $room]} { return 0 }
        set jid [if {$sender ne "" && $sender ne [$olmrows OwnMxid]} {$olmusers JidOf $sender}]
        set is [expr {$jid ne "" && [$olmusers HasOwnServer $jid]
            && [::tacky::xmpp::megolm::dm_room_id [$client bare] $jid] eq $room}]
        if {!$is && ![catch {$client muc rooms} rooms]} {
            foreach rj $rooms {
                if {[$bridge claims $rj] eq "0" && [::tacky::xmpp::megolm::room_id [Bare $rj]] eq $room} { set is 1; break }
            }
        }
        if {!$is && $jid eq ""} { set is [dict exists [$self ChatIds] $room] }
        if {$is} { dict set XmppIds $room 1 }
        return $is
    }

    # The room ids of the 1:1 chats with every contact and every address a
    # jid/ row names, each -> 1; reckoned again when there are others.
    method ChatIds {} {
        set jids {}
        catch { foreach it [$client roster get] { lappend jids [dict getdef $it jid ""] } }
        foreach k [$olmrows Keys jid/*] { lappend jids [$olmrows Get $k] }
        lassign $ChatIdsOf of ids
        if {$of eq $jids} { return $ids }
        set me [$client bare]
        set ids [dict create]
        foreach jid [lsort -unique $jids] {
            if {[catch {Bare $jid} b] || [string first @ $b] < 0 || $b eq $me} continue
            set is [$bridge claims $b]
            # (Reckoned again while one cannot be told.)
            if {$is eq "wait"} { set jids unsaid }
            if {$is ne "0"} continue
            dict set ids [::tacky::xmpp::megolm::dm_room_id $me $b] 1
        }
        set ChatIdsOf [list $jids $ids]
        return $ids
    }

    # How many of the sessions here are the backup's to hold.
    method BackupSessions {} {
        set n [$olmrows KeyCount megolm_in]
        foreach k [$olmrows Keys room/*] {
            if {[$self XmppRoom [string range $k 5 end]]} {
                incr n -[$olmrows count megolm_in/[string range $k 5 end]]
            }
        }
        return $n
    }

    # Whether room ROOM may be CHAT's: unknown yet, or known as this chat's
    # (a room's !id and #alias JIDs on one gateway are one room's).
    method RoomIsChats {room chat} {
        set jid [dict getdef [$olmrows Get room/$room] jid ""]
        set b [Bare $chat]
        if {$jid eq "" || $jid eq $b} { return 1 }
        expr {[RoomShaped $jid] && [RoomShaped $b] && [jid domain $jid] eq [jid domain $b]}
    }

    # Whether ROOM of the bare JID B is encrypted: its row says so, or, in a
    # gateway's chat, lines here do (LinesSealed), which the row then says too.
    # A room's encryption never goes off (Matrix has no such event), so what
    # was read or written sealed outweighs a row that names none, whoever
    # wrote that. Lines that another encrypted room of B explains make this
    # one no encrypted room: a send into it is refused, not sealed to whom
    # it names.
    method RoomSealed {room b} {
        set r [$olmrows Get room/$room]
        if {[dict getdef $r encrypted 0]} { return 1 }
        if {$r eq "" || [RowOurs $r] || [dict getdef $LinesKnown $b 1] eq "0"} { return 0 }
        foreach k [$olmrows Keys room/*] {
            set o [$olmrows Get $k]
            if {[dict getdef $o jid ""] eq $b && [dict getdef $o encrypted 0]} { return 0 }
        }
        switch -- [$self LinesSealed $b] {
            0 { return 0 }
            unknown { return 1 }
        }
        dict set r encrypted 1
        dict set r by_lines 1
        dict set r algorithm $::tacky::xmpp::client::matrix::MEGOLM
        $olmrows Put room/$room $r
        return 1
    }

    # Whether ROOM itself is encrypted, by its own word: not for the chat's
    # lines alone (RoomSealed's by_lines), which may be of a room before it.
    method RoomSaysSealed {room} {
        set r [$olmrows Get room/$room]
        expr {[dict getdef $r encrypted 0] && ![dict getdef $r by_lines 0]}
    }

    # ROOM is encrypted, by ALGORITHM, its session's length by PERIODS
    # (m.room.encryption's rotation_period_*); it never goes back.
    method RoomEncrypts {room algorithm {periods {}}} {
        set r [$olmrows Get room/$room]
        if {$r eq "" || [$self RoomSaysSealed $room]} return
        dict unset r by_lines
        $olmrows Put room/$room [dict merge $r [dict create encrypted 1 algorithm $algorithm] $periods]
        $matrix EmitState [dict get $r jid]
    }

    # WHO's membership of ROOM is MS now.
    method MemberIs {room who ms} {
        set r [$olmrows Get room/$room]
        set old [dict getdef $r members {}]
        set new [dict replace $old $who $ms]
        dict set r members $new
        $olmrows Put room/$room $r
        if {$old ne $new} { $roomsession MembersMoved $room $old $new }
    }

    # Whether the store holds a Megolm line of the bare JID B, read, waiting
    # for its key, or ours: 1, 0, or `unknown` where the store cannot say,
    # which is no word for a chat in the clear.
    method LinesSealed {b} {
        if {[dict exists $LinesKnown $b]} { return [dict get $LinesKnown $b] }
        foreach chat [list $b $b?join] {
            if {[catch {$client message messagestore wasEncrypted $chat matrix} is]} { return unknown }
            if {$is} { return 1 }
        }
        dict set LinesKnown $b 0
        return 0
    }

    # Whether the store says that the chat is encrypted, whatever this build
    # can do (writers.tcl Shut): its room's row, or a Megolm session of
    # that room.
    method KeptSealed {chat} {
        if {[catch {Bare $chat} b]} { return 0 }
        if {[$olmrows Has sealed/$b]} { return 1 }
        set room [dict getdef $JidRoom $b ""]
        if {$room eq ""} { return 0 }
        expr {[string is true -strict [dict getdef [$olmrows Get room/$room] encrypted 0]]
            || [llength [$olmrows Keys megolm_in/$room/*]]}
    }

    # A gateway's CHAT is encrypted, by the gateway's word (a message in the
    # clear refused, an encrypted event passed on), and nothing here opened a
    # line of it. For good, as RoomEncrypts.
    method ChatEncrypts {chat} {
        set b [Bare $chat]
        if {[$self KeptSealed $b]} return
        $olmrows Put sealed/$b 1
        dict set LinesKnown $b 1
        set room [dict getdef $JidRoom $b ""]
        if {$room ne "" && [$olmrows Has room/$room]} {
            $self RoomEncrypts $room $::tacky::xmpp::client::matrix::MEGOLM
        } else {
            $matrix EmitState $b
        }
    }

    # The bare JIDs of the gateway's chats known to be encrypted, each -> 1.
    method GatewaySealed {} {
        set out {}
        foreach k [$olmrows Keys sealed/*] { dict set out [string range $k 7 end] 1 }
        dict for {b room} $JidRoom {
            if {![RowOurs [$olmrows Get room/$room]] && [$self KeptSealed $b]} { dict set out $b 1 }
        }
        dict filter $out script {b -} { expr {[$bridge claims $b] eq "1"} }
    }

    # 1 when a room row of CHAT was ever encrypted (a room's encryption
    # never goes off: TakeRoomInfo and Open keep it), or lines of it say so.
    method ChatWasEncrypted {chat} {
        set b [Bare $chat]
        foreach k [$olmrows Keys room/*] {
            set r [$olmrows Get $k]
            if {[dict getdef $r jid ""] eq $b && [$self RoomSealed [string range $k 5 end] $b]} { return 1 }
        }
        # No row of it yet: known by its lines alone.
        if {[dict exists $JidRoom $b] && [$olmrows Has room/[dict get $JidRoom $b]]} { return 0 }
        # (`unknown` counts as sealed.)
        return [expr {[$self LinesSealed $b] ne "0"}]
    }

    # The bridge knows now which chats are its own. What was taken before it
    # did -- a chat of its read as one between XMPP accounts, from our own
    # copies in the archive at a fresh start (FRESH 1), which name no id and
    # no room -- is put right.
    method Rebind {fresh} {
        if {$fresh && [catch {$self WaitAfterAll} err]} {
            jlog warn "matrix: the messages read before the gateway was known were not all gone through: $err"
        }
        set ops {}
        foreach k [$olmrows Keys room/*] {
            set r [$olmrows Get $k]
            set jid [dict getdef $r jid ""]
            if {![RowOurs $r] || $jid eq "" || [$bridge claims $jid] ne "1"} continue
            # megolm-0 §5's id for a chat that is the gateway's: no room of
            # ours. Its row goes (the gateway's <room-info/> names the real
            # one); sessions and placeholders filed under it stay.
            lappend ops [$olmrows DelOp $k]
            if {[dict getdef $JidRoom $jid ""] eq [string range $k 5 end]} { dict unset JidRoom $jid }
            jlog inform "matrix: $jid is a chat at the account's gateway; the room made for it before the gateway was known is dropped"
        }
        if {[llength $ops]} { $olmrows commit $ops }
    }

    # DOMAIN is the bridge's no more. The chats there stay, to be read; the
    # users met there are found anew, and the rooms, whose ids are the same
    # wherever they are reached, wait for their chats at the new one.
    method Unbind {domain} {
        set ops {}
        foreach k [$olmrows Keys jid/*] {
            set jid [$olmrows Get $k]
            if {[IsAt $jid $domain]} { lappend ops [$olmrows DelOp $k] }
        }
        foreach k [$olmrows Keys room/*] {
            set r [$olmrows Get $k]
            set jid [dict getdef $r jid ""]
            if {[IsAt $jid $domain]} { lappend ops [$olmrows PutOp $k [dict replace $r jid ""]] }
        }
        if {[llength $ops]} { $olmrows commit $ops }
        foreach jid [dict keys $JidRoom] { if {[IsAt $jid $domain]} { dict unset JidRoom $jid } }
    }

    # What a new device read of the archive before the account's gateway was
    # known (the archive is asked first): the events of its chats and rooms
    # were filed as ones we cannot read, and our own copies as waiting in the
    # room made for the chat. Each waits for its key in its real room now, so
    # that our other devices and the key backup are asked for it.
    method WaitAfterAll {} {
        set ns $::tacky::xmpp::client::matrix::NS
        set rooms [dict create]
        foreach {chat ts raw} [$client message messagestore matrixUnread $ns] {
            if {[$bridge claims $chat] ne "1"} continue
            if {[catch {
                set stanza [::tacky::core::xml::parse $raw]
                set f [$eventsin EventFacts $stanza [EventNode $stanza]]
                set b [::tacky::xmpp::matrix::megolm_body [dict get $f content]]
            }]} continue
            set evid [dict get $f id]
            set room [dict get $f room]
            if {$evid eq "" || $room eq "" || ![$self RoomIsChats $room $chat]} continue
            if {[$client message messagestore matrixWaits $chat $ts $ns $::tacky::xmpp::client::matrix::PLACEHOLDER] eq ""} continue
            dict set rooms [Bare $chat] $room
            # The row was filed under its stanza's id: found by the event's too.
            set id [xsearch $stanza origin-id -ns urn:xmpp:sid:0 -get @id]
            if {$id eq ""} { set id [xsearch $stanza -get @id] }
            if {$id ne $evid} { catch {$client message messagestore addAlias $chat $evid $id} }
            $keysin WaitFor $room [dict get $b session_id] $chat $evid [dict get $b sender_key]
            $client message EmitMessagePatch $chat $ts
        }
        foreach k [$olmrows Keys room/*] {
            set r [$olmrows Get $k]
            set jid [dict getdef $r jid ""]
            if {![RowOurs $r] || $jid eq "" || [$bridge claims $jid] ne "1"} continue
            set was [string range $k 5 end]
            foreach pk [$olmrows Keys pending/$was/*] {
                set p [$olmrows Get $pk]
                $olmrows Del $pk
                foreach e [dict getdef $p events {}] {
                    $keysin WaitFor [dict getdef $rooms $jid ""] [string range $pk [string length pending/$was/] end] \
                        {*}$e [dict getdef $p sender_key ""]
                }
            }
        }
    }

    # The room of CHAT, by its own facts or the bridge's; CMD hears {ok ROOM} | {missing}
    # | {error TEXT}.
    method RoomInfo {chat cmd} {
        if {[$bridge claims $chat] eq "0"} {
            $self NativeRoomInfo $chat $cmd
            return
        }
        $bridge roomFacts $chat $cmd
    }

    # The facts FACTS that the bridge gave of the room ID of CHAT, kept in
    # its row; answers the id, "" for a room that is not the chat's.
    method RoomTaken {chat id facts} {
        if {[$bridge claims $chat] ne "1" || ![$self RoomIsChats $id $chat]} {
            jlog inform "matrix: a <room-info/> of $chat naming the room of another chat refused"
            return ""
        }
        set old [$olmrows Get room/$id]
        set alg [dict get $facts algorithm]
        set members [dict get $facts members]
        set r [dict merge [dict create jid [Bare $chat]] $facts [dict create \
            encrypted [expr {$alg ne "" || [dict getdef $old encrypted 0]}] \
            algorithm [if {$alg ne ""} {string cat $alg} else {dict getdef $old algorithm ""}] \
            fetched_at [tacky::clock milliseconds]]]
        if {$alg eq "" && [dict getdef $old by_lines 0]} { dict set r by_lines 1 }
        set wasEnc [dict getdef $old encrypted 0]
        $olmrows Put room/$id $r
        dict set r encrypted [$self RoomSealed $id [Bare $chat]]
        dict set JidRoom [Bare $chat] $id
        if {$old ne "" && [dict getdef $old members {}] ne $members} {
            $roomsession MembersMoved $id [dict getdef $old members {}] $members
        }
        if {$wasEnc != [dict get $r encrypted]} { $matrix EmitState [Bare $chat] }
        dict set Fresh $id [tacky::clock milliseconds]
        return $id
    }

    # The bridge's other calls: when ROOM's facts were last asked of it (0
    # for not since they moved, Stale); the chats with a room here; our
    # session of ROOM ends, somebody left.
    method AskedAt {room} { dict getdef $Fresh $room 0 }

    method Stale {room} { dict unset Fresh $room }

    method RoomJids {} { dict keys $JidRoom }

    method JidsOf {room} { lmap {j r} $JidRoom { if {$r ne $room} continue; set j } }

    # The room row of CHAT, "" when none is known.
    method RoomOf {chat} { dict getdef $JidRoom [Bare $chat] "" }

    # The Megolm room id of a chat ("" for none): a gateway chat's own, a
    # chat's between XMPP accounts as megolm-0 §5 computes it. A MUX
    # channel's bare JID is the channel's room (NativeFacts), as is its
    # room?join chat.
    method RoomIdOf {chat} {
        if {[$bridge claims $chat] ne "0"} { return [$self RoomOf $chat] }
        $self NativeRoomId $chat
    }

    # Whether a chat that is no gateway's is a room's: its chat (room?join),
    # a room the muc module knows, or a MUX room or channel as the mux
    # module learnt it: a channel's JID is never a 1:1 chat, joined as a
    # room or not (a voice channel's call names the channel's room,
    # megolm-0 §9).
    method IsRoomChat {chat} {
        set b [Bare $chat]
        expr {[string match {*\?join} $chat]
            || (![catch {$client muc IsKnown $b} known] && $known)
            || ([$client has mux] && ![catch {$client mux ChannelOf $b} ch] && $ch ne "")}
    }

    # The room id megolm-0 §5 gives such a chat, by its address alone
    # (NativeFacts says whether it can be a Megolm room, and of whom).
    method NativeRoomId {chat} {
        set b [Bare $chat]
        if {[$self IsRoomChat $chat]} { return [::tacky::xmpp::megolm::room_id $b] }
        ::tacky::xmpp::megolm::dm_room_id [$client bare] $b
    }

    # What a chat that is no gateway's is as a Megolm room:
    # {id ROOM direct 0|1 members {mxid join ...} reason WHY}; WHY "" when it
    # can be one, else anonymous_room, open_room, unknown_room (the room has
    # not said what it is), no_members (its member lists are not here yet),
    # no_user (a JID with no user id).
    method NativeFacts {chat} {
        set b [Bare $chat]
        set me [$olmrows OwnMxid]
        set members [dict create]
        set reason ""
        if {![$self IsRoomChat $chat]} {
            set peer [$olmusers MxidOfJid $b]
            set id [::tacky::xmpp::megolm::dm_room_id [$client bare] $b]
            if {$peer eq "" || $me eq "" || $id eq "" || [string first @ $b] < 0} {
                set reason no_user
            } else {
                $olmusers NoteJid $peer $b
                dict set members $me join
                dict set members $peer join
            }
            return [dict create id $id direct 1 members $members reason $reason]
        }
        set id [::tacky::xmpp::megolm::room_id $b]
        # A MUX channel that requires megolm/0 is a Megolm room by its
        # mode, never by anyone's choice (megolm-0 §5.2), with the rotation
        # periods its item names.
        set channel 0
        set rotation ""
        if {[$client has mux] && ![catch {$client mux IsMegolmChannel $b} is] && $is} {
            set channel 1
            catch {set rotation [$client mux MegolmRotation $b]}
        }
        set p [dict create known 0]
        catch {set p [$client muc PrivacyOf $b]}
        if {$id eq ""} {
            set reason no_user
        } elseif {[$client has mux] && ![catch {$client mux IsClearChannel $b} is] && $is} {
            # A MUX channel in the clear: one channel, one mode.
            set reason clear_channel
        } elseif {![dict get $p known]} {
            set reason unknown_room
        } elseif {![dict get $p non_anonymous]} {
            set reason anonymous_room
        } elseif {![dict get $p members_only]} {
            set reason open_room
        } else {
            set ml [dict create list none members {}]
            catch {set ml [$client muc MemberList $b]}
            if {[dict get $ml list] in {none pending}} { set reason no_members }
            dict for {jid affil} [dict get $ml members] {
                if {$affil ni {owner admin member} || [catch {jid norm [jid bare $jid]} mb] || $mb eq $b} continue
                set m [$olmusers MxidOfJid $mb]
                if {$m eq ""} continue
                $olmusers NoteJid $m $mb
                dict set members $m join
            }
            if {$me ne ""} { dict set members $me join }
        }
        dict create id $id direct 0 members $members reason $reason channel $channel rotation $rotation
    }

    # The chat's room row as its facts are now (made when ON, or when it is
    # there already): the room id, or "" with no row.
    method TakeNative {chat {on 0}} {
        set b [Bare $chat]
        set f [$self NativeFacts $chat]
        set id [dict get $f id]
        if {$id eq "" || [dict get $f reason] eq "no_user"} { return "" }
        set old [$olmrows Get room/$id]
        if {[dict getdef $f channel 0]} { set on 1 }
        if {$old eq "" && !$on} { return "" }
        if {$old ne "" && [dict getdef $old jid ""] ni [list "" $b]} { return "" }
        set r $old
        set members [dict get $f members]
        if {[dict get $f reason] ne "" && $old ne ""} {
            # A room that does not say who its members are just now keeps
            # the ones we knew (never fewer on no answer).
            set members [dict getdef $old members {}]
        }
        foreach {k v} [list jid $b native 1 direct [dict get $f direct] members $members] {
            dict set r $k $v
        }
        if {$on} {
            dict set r encrypted 1
            dict set r algorithm $::tacky::xmpp::client::matrix::MEGOLM
        }
        foreach k {encrypted algorithm rotation_period_ms rotation_period_msgs} {
            if {![dict exists $r $k]} { dict set r $k [expr {$k eq "encrypted" ? 0 : ""}] }
        }
        set rot [dict getdef $f rotation ""]
        if {$rot ne ""} {
            dict set r rotation_period_ms [dict getdef $rot ms ""]
            dict set r rotation_period_msgs [dict getdef $rot msgs ""]
        }
        if {$r ne $old} { $olmrows Put room/$id $r }
        dict set JidRoom $b $id
        if {$old ne "" && [dict getdef $old members {}] ne $members} {
            $roomsession MembersMoved $id [dict getdef $old members {}] $members
        }
        if {[dict getdef $old encrypted 0] != [dict get $r encrypted]} {
            $matrix EmitState $b
            if {[dict get $r encrypted]} {
                $self OneMode $chat
                $syncedkeys WantLists
            }
        }
        return $id
    }

    # A Megolm event F opened in CHAT, a chat between XMPP accounts (ROOM
    # its room id): the chat turns Megolm, unless it is already, or OMEMO is
    # on there (megolm-0 §5.1). A received event never takes a chat out of
    # OMEMO: anyone who can send as a member (the member's server, whoever
    # holds the password) could otherwise end a verified OMEMO chat with no
    # word from the user. The event was read all the same; the chat's row
    # notes the offer (`offer`, MatrixChatState.megolm_offer) and the host
    # hears <MegolmOffer> once, for the user to switch (set_encrypted). A MUX
    # channel's mode is its item's (§5.2), never an event's.
    method NativeOpened {chat room f} {
        if {[$self IsMegolm $chat]} return
        set b [Bare $chat]
        if {[$client has mux] && ![catch {$client mux ChannelOf $b} ch] && $ch ne ""} {
            if {![catch {$client mux IsMegolmChannel $b} is] && $is} { $self TakeNative $chat 1 }
            return
        }
        if {![$self OmemoOn $chat]} {
            $self TakeNative $chat 1
            return
        }
        if {$room eq ""} { set room [dict getdef $JidRoom $b ""] }
        set r [expr {$room eq "" ? "" : [$olmrows Get room/$room]}]
        if {$r eq "" || [dict getdef $r offer 0]} return
        dict set r offer 1
        $olmrows Put room/$room $r
        set sender [dict getdef $f sender ""]
        set sj [if {$sender ne ""} {$olmusers JidOf $sender}]
        jlog inform "matrix: a Megolm event in $b, whose OMEMO is on; the chat stays OMEMO"
        $client emit matrix <MegolmOffer> -jid $b -sender $sj
    }

    # 1 when a send to CHAT would go OMEMO (the user's switch, or the
    # default that follows the peer).
    method OmemoOn {chat} {
        if {![$client has omemo]} { return 0 }
        expr {![catch {$client omemo IsEnabled $chat} on] && $on}
    }

    # One chat, one mode (megolm-0 §5.1): the chat's OMEMO switch goes off
    # when Megolm goes on.
    method OneMode {chat} {
        if {![$client has omemo]} return
        if {[catch {$client omemo MegolmTookOver [Bare $chat]} err]} {
            jlog debug "matrix: OMEMO of $chat not switched off: $err"
        }
    }

    # 1 for a chat between XMPP accounts whose Megolm is on.
    method IsMegolm {chat} {
        if {$chat eq "" || [catch {Bare $chat} b] || [$bridge claims $chat] ne "0"} { return 0 }
        $self IsNative $chat
    }

    # The same of a chat known to be no gateway's.
    method IsNative {chat} {
        if {[catch {Bare $chat} b]} { return 0 }
        set room [dict getdef $JidRoom $b ""]
        if {$room eq ""} {
            # A Megolm channel never written to or read yet: its mode says so.
            if {[$olmdevice Acc] eq "" || ![$matrix Enabled] || ![$client has mux]
                    || [catch {$client mux IsMegolmChannel $b} is] || !$is} { return 0 }
            return [expr {[$self TakeNative $b?join 1] ne ""}]
        }
        set r [$olmrows Get room/$room]
        expr {[RowOurs $r] && [dict getdef $r encrypted 0]}
    }

    # RoomInfo's answer for a chat that is no gateway's.
    method NativeRoomInfo {chat cmd} {
        set id [$self TakeNative $chat]
        if {$id eq ""} { {*}$cmd missing; return }
        set f [$self NativeFacts $chat]
        if {[dict get $f reason] ne ""} {
            {*}$cmd error [dict get $f reason]
            return
        }
        $self NativeWaitDone $chat
        dict set Fresh $id [tacky::clock milliseconds]
        {*}$cmd ok $id
    }

    # The send JOB to CHAT, a room between XMPP accounts whose facts are not
    # in yet (WHY no_members: its member lists, asked at the join, not
    # answered; unknown_room: its disco#info not either), parked rather
    # than failed: a message written at once after the join (the first
    # words in a voice channel's chat, joined with the call running) is
    # sent once the muc module has them (OnMucMembers, OnMucRoomInfo, or a
    # look every NATIVE_RETRY_MS), the queue held behind it meanwhile.
    # NATIVE_WAIT_MS from the first send that waited it fails as before,
    # and so does each later one until the room's facts come. 1 parked, 0
    # when the time is up. In a room we mean to be in and are not (muc
    # OutForNow) the time starts with the join, or NATIVE_OUT_WAIT_MS after
    # the first send that waited.
    method NativeWait {chat job why} {
        set now [tacky::clock milliseconds]
        if {![dict exists $NativeWaits $chat]} {
            dict set NativeWaits $chat [dict create since $now first $now job "" timer ""]
        }
        set w [dict get $NativeWaits $chat]
        if {![catch {$client muc OutForNow [Bare $chat]} out] && $out
                && $now - [dict get $w first] < $::tacky::xmpp::client::matrix::NATIVE_OUT_WAIT_MS} {
            dict set w since $now
            catch {$client bookmarks JoinSoon [Bare $chat]}
        }
        if {$now - [dict get $w since] >= $::tacky::xmpp::client::matrix::NATIVE_WAIT_MS} {
            jlog warn "matrix: $chat did not say who its members are ($why) within\
                [expr {$::tacky::xmpp::client::matrix::NATIVE_WAIT_MS / 1000}] s; not sent"
            return 0
        }
        jlog debug "matrix: a send to $chat waits for the room ($why)"
        if {[dict get $w timer] ne ""} { tacky::clock after cancel [dict get $w timer] }
        dict set w job $job
        dict set w timer [tacky::clock after $::tacky::xmpp::client::matrix::NATIVE_RETRY_MS \
            [mymethod NativeWake $chat]]
        dict set NativeWaits $chat $w
        return 1
    }

    # The parked send of CHAT planned again (it parks again while the room
    # still has not said).
    method NativeWake {chat} {
        if {![dict exists $NativeWaits $chat]} return
        set w [dict get $NativeWaits $chat]
        if {[dict get $w timer] ne ""} { tacky::clock after cancel [dict get $w timer] }
        set job [dict get $w job]
        dict set w job ""
        dict set w timer ""
        dict set NativeWaits $chat $w
        if {$job eq "" || !$Live} return
        $sendqueue Plan $chat $job
    }

    # CHAT's facts are in: the next wait starts afresh.
    method NativeWaitDone {chat} {
        if {![dict exists $NativeWaits $chat]} return
        set w [dict get $NativeWaits $chat]
        if {[dict get $w job] ne ""} return
        if {[dict get $w timer] ne ""} { tacky::clock after cancel [dict get $w timer] }
        dict unset NativeWaits $chat
    }

    # The muc module heard from room JID (its member lists, its
    # disco#info): its parked sends planned again.
    method NativeRoomHeard {jid} {
        if {![dict size $NativeWaits] || [catch {Bare $jid} b]} return
        foreach chat [dict keys $NativeWaits] {
            if {[Bare $chat] eq $b} { $matrix LaterDo [mymethod NativeWake $chat] }
        }
    }

    method OnMucRoomInfo {args} { $self NativeRoomHeard [dict getdef $args -jid ""] }

    # A room's members changed (muc MemberList): the row follows, and a
    # member gone rotates (MembersMoved).
    method OnMucMembers {args} {
        set jid [dict getdef $args -jid ""]
        $self NativeRoomHeard $jid
        if {$jid eq "" || [catch {Bare $jid} b] || (![$self IsMegolm $b?join] && [$self RoomOf $b] eq "")} return
        if {[$bridge claims $b] eq "0"} { $self TakeNative $b?join }
    }

    # set_encrypted on a chat between XMPP accounts: on once it can be a
    # room and every other member has a device (their nodes read first).
    method NativeSetEncrypted {chat cmd} {
        set f [$self NativeFacts $chat]
        if {[dict get $f reason] ne ""} { {*}$cmd error [dict get $f reason]; return }
        set others [lmap m [dict keys [dict get $f members]] { if {$m eq [$olmrows OwnMxid]} continue; set m }]
        if {![llength $others]} { {*}$cmd error no_devices; return }
        $olmusers Query [dict keys [dict get $f members]] [mymethod OnNativeSetQueried $chat $others $cmd]
    }

    method OnNativeSetQueried {chat others cmd ok} {
        foreach m $others {
            if {![llength [$olmusers DevicesOf $m]]} { {*}$cmd error no_devices; return }
        }
        set id [$self TakeNative $chat 1]
        if {$id eq ""} { {*}$cmd error no_user; return }
        {*}$cmd ok $id
    }
}
namespace eval ::tacky_matrix_chatrooms { namespace path [list ::tacky_matrix {*}[namespace path]] }
