if 0 {
    tacky_message_markers - receipts and markers (XEP-0184, XEP-0333): the
    message module's part `markers`.

    Theirs move remote_status of our messages (<Status>) and say who read a
    chat how far (<Readers>). What the archive's say while a sync runs moves
    the store at once and is told when it settles, each row once. Ours go only
    to a party that sees our presence, or a gateway's user, under the setting
    send_chat_markers; to a room only where its members know each other, or
    the setting room_markers_public says every room. How far WE have read is
    the module's own (mark_displayed, AdvanceOwnRead).

    The face:
      HandleMarker CHAT STANZA          a live one of a peer: 1, it was one
      ParseMarker CHAT NODE TS          its verdict, "" for none
      ApplyMarkerVerdict CHAT R ?ARCHIVE?   applied
      FlushSyncMarkers                  a sync settled: readers, rows, read points
      AutoReceipt CHAT STANZA           we had it, if it asks
      SendDisplayed CHAT ID AT, MarkedUpTo CHAT   a contact's read, and how far
      RoomDisplayed CHAT TS             a room's; held till it says what it is
      ReleaseRoomMarker ROOM            it said, or took us
      SendMarker, WriteMarker           the stanza, sealed where it can be
      IfMarkerParty CHAT CMD            CMD, if it may know that we are there
      MarkersEnabled                    the setting
      readers -chat C ?-id I?           who read it (the wire's)
      moved FROM TO                     a private chat has another address

    Of the message module it asks AdvanceOwnRead (our read point moved by a
    marker of ours), IsSelfChat, RowArgs, SendSignal (sealed, held or clear)
    and Syncing; and of its other parts pmchats (reader, readFrom), senders
    (resolve, occupantOf), stamps (trusted) and stanzaids (roomAnswered,
    roomFeatures).
}

tacky::type tacky_message_markers {
    option -client -readonly yes
    option -message -readonly yes
    # The message store (messagestore.tcl).
    option -store -readonly yes

    variable client
    variable message
    variable store

    # What the archive's chat markers moved while a sync was running, told
    # once when it settles rather than as each page lands: a
    # `displayed` covers every message up to the one it names, so a walk
    # past a few of them told the same rows over and over, each one a
    # redraw. The store is written at once; only the events wait.
    # chat -> timestamp -> remote_status, and chat -> our read point.
    variable SyncStatus {}
    variable SyncOwnRead {}
    # Room readers moved while a sync runs, {chat {reader row}}, told as
    # <Readers> when it settles (FlushSyncMarkers).
    variable SyncReaders {}
    # Room chat -> {stanza-id stamp} of the message the room
    # was last told we displayed (RoomDisplayed), so none is marked twice
    # and no marker goes back behind it.
    variable RoomMarked {}
    # After 1.2.25, 1:1 chat -> the stamp of the newest message this
    # process sent a displayed marker for, so a look back does not mark it
    # again. Memory only.
    variable Marked1 {}
    # Room -> {chat JID, read stamp}, while a read waits for the room's
    # disco#info to say whether it gets markers (RoomMarkersAllowed).
    variable RoomHeld {}

    constructor {args} {
        $self configurelist $args
        set client $options(-client)
        set message $options(-message)
        set store $options(-store)
    }

    # Tell what the held markers moved: one <Status> per row at the state it
    # ended in, one <OwnRead> per chat at our furthest read point.
    method FlushSyncMarkers {} {
        set status $SyncStatus
        set own $SyncOwnRead
        set readers $SyncReaders
        set SyncStatus {}
        set SyncOwnRead {}
        set SyncReaders {}
        dict for {chatJid rows} $readers {
            dict for {reader row} $rows {
                $self EmitReader $chatJid $row
            }
        }
        dict for {chatJid rows} $status {
            dict for {ts moved} $rows {
                $client emit message <Status> -jid $chatJid -timestamp $ts {*}$moved
            }
        }
        dict for {chatJid ts} $own {
            $client emit message <OwnRead> -jid $chatJid -timestamp $ts
        }
    }

    # The account's privacy choice send_chat_markers (privacy.tcl); unset
    # means on. Gates all outgoing markers.
    method MarkersEnabled {} {
        if {[catch {tacky_privacy_value $client send_chat_markers} v]} {
            return 1
        }
        return [expr {$v ne "0"}]
    }

    # Send a bodyless receipt/marker stanza referencing $refId, one element
    # per namespace in $nss (an XEP-0184 receipt and an XEP-0333 marker for
    # the same message go out as one stanza, as Conversations sends them).
    # Not stored here. A `displayed` carries the <store/> hint, asking the
    # archive to keep it (XEP-0333 §4, XEP-0334): it is how our other
    # devices and a later catch-up learn how far we read (Classify's marker
    # verdict, ApplyMarkerVerdict's own branch). A `received` does not: our
    # own receipt moves nothing on our other devices, the peer's online
    # devices have it live (carbons included), and a receipt kept in the
    # archive per message would be most of a catch-up's stanzas. A server
    # that archives receipts by its own policy (Prosody) still does.
    #
    # Sealed in a :2 envelope where SealedSignal says so ($chatJid the
    # chat; held while it cannot say yet, SendSignal), with the origin-id,
    # the XEP-0380 marker and the <store/> hint beside it, a `received`'s
    # too: the server cannot see what an envelope holds, and XEP-0420's
    # business rules have the sender of one add <store/> outside it
    # (interop#88 bug 4). Only servers that name SEALED_SIGNALS_FEATURE
    # ever get a sealed one.
    method SendMarker {toJid element nss refId {chatJid ""}} {
        set content [lmap ns $nss { j $element -ns $ns -id $refId }]
        set write [list WriteMarker $toJid $element $content [new_wire_id] $chatJid]
        if {$chatJid eq ""} {
            $self {*}$write ""
            return
        }
        $message SendSignal $chatJid $content $write
    }

    # The marker stanza SendMarker built, sealed in $enc or, "", clear.
    method WriteMarker {toJid element content rid chatJid enc} {
        $client write [j message -to $toJid -type chat -id $rid {
            if {$enc ne ""} {
                j origin-id -ns urn:xmpp:sid:0 -id $rid
                j #as-is $enc
                j encryption -ns urn:xmpp:eme:0 -namespace [SealedNs $enc]
            } else {
                foreach n $content { j #as-is $n }
                j origin-id -ns urn:xmpp:sid:0 -id $rid
            }
            if {$element eq "displayed" || $enc ne ""} {
                j store -ns urn:xmpp:hints
            }
        }]
        if {$element eq "displayed" && $chatJid ne ""} { $message mds marked $chatJid }
    }

    # Whether the other party of a chat can see our presence anyway, the one
    # party a receipt or a marker may go to (XEP-0184 §8, XEP-0333 §6): a
    # receipt says we are online and reading, which a contact without a
    # subscription to our presence must not learn from one. A roster
    # contact subscribed to us (`from` or `both`), an occupant of a room we
    # are in (a PM: it sees our presence there), and ourselves. A chat named
    # as a room's private one says nothing of a room: anybody can send the
    # muc#user <x/> that has it filed so (message.tcl PeerChat).
    method SeesOurPresence {chatJid} {
        if {[IsRoomChatJid $chatJid] || [$message IsSelfChat $chatJid]} { return 1 }
        if {[IsMucChatJid $chatJid] && ![catch {$client muc is_joined -jid [jid bare $chatJid]} in] && $in} { return 1 }
        if {[catch {$client roster subscription -jid [jid bare $chatJid]} sub]} { return 0 }
        return [expr {$sub in {from both}}]
    }

    # {*}$cmd when a receipt or a marker may go to the other party of
    # $chatJid: one that sees our presence (SeesOurPresence), at once, or,
    # a user of a gateway the account is
    # registered with (roster transportUser: the domain a roster item at
    # to or both, as XEP-0100 registration leaves it) whose domain says it
    # is one (a disco identity of category gateway, roster IfGateway: asked
    # once a session, the disco module's shared answer). Such a user stays
    # at none (tackygram pushes its Telegram contacts by XEP-0356 roster
    # privilege), so the chats read here would stay unread on Telegram,
    # where the gateway reads a chat on our <displayed/>; the gateway is
    # the user's own bridge, so a marker to it tells nobody new that we are
    # online. Anyone else gets nothing.
    method IfMarkerParty {chatJid cmd} {
        if {[$self SeesOurPresence $chatJid]} {
            {*}$cmd
            return
        }
        set bare [jid bare $chatJid]
        if {[catch {$client roster transportUser $bare} tu] || !$tu} return
        if {[catch {$client roster IfGateway [jid domain $bare] $cmd list} err]} {
            jlog debug "markers: [jid domain $bare] not asked whether it is a gateway: $err"
        }
    }

    # Reply with a `received` marker if a live 1:1 message asked for one
    # (XEP-0184 <request> / XEP-0333 <markable>). Read is GUI-driven. The
    # receipt goes to the full JID the message came from (XEP-0184 §5): the
    # device that asked is the one waiting.
    #
    # Not for a carbon (XEP-0280 §11, XEP-0184 §5): a received carbon is
    # the copy of what another of our devices got, and that device answers
    # it; a second receipt would say this one had it too. Nor to a party
    # that cannot see our presence and is no gateway's user (IfMarkerParty).
    # A sealed one waits a moment, and may not be needed (tickwait.tcl).
    method AutoReceipt {chatJid stanza} {
        if {![$self MarkersEnabled]} return
        if {![catch {$client IsCarbon} carbon] && $carbon ne ""} return
        set refId [xsearch $stanza -get @id]
        if {$refId eq ""} return
        set to [xsearch $stanza -get @from]
        if {$to eq "" || ![jid valid $to]} { set to $chatJid }
        set nss {}
        if {[llength [xsearch $stanza request -ns urn:xmpp:receipts]] > 0} {
            lappend nss urn:xmpp:receipts
        }
        if {[llength [xsearch $stanza markable -ns urn:xmpp:chat-markers:0]] > 0} {
            lappend nss urn:xmpp:chat-markers:0
        }
        if {[llength $nss]} {
            set fix [expr {[llength [xsearch $stanza replace -ns urn:xmpp:message-correct:0]] > 0}]
            $self IfMarkerParty $chatJid [list $message tickwait receipt $chatJid $to $nss $refId $fix]
        }
    }

    # A bodyless XEP-0184 receipt / XEP-0333 chat marker from the peer
    # advances outgoing messages' remote_status (delivered/read), one
    # <Status> per row that moved. Returns 1 if the stanza was a marker
    # (consumed here), else 0 so OnMessage falls through to ingestLive.
    # A 'displayed' outranks a co-present 'received', and covers every
    # message up to its target rather than just the one it names.
    method HandleMarker {chatJid stanza} {
        set targetId [xsearch $stanza displayed \
            -ns urn:xmpp:chat-markers:0 -get @id]
        if {$targetId ne ""} {
            set tier read
        } else {
            set tier ""
            foreach ns {urn:xmpp:receipts urn:xmpp:chat-markers:0} {
                set targetId [xsearch $stanza received -ns $ns -get @id]
                if {$targetId ne ""} {
                    set tier delivered
                    break
                }
            }
        }
        if {$tier eq ""} { return 0 }
        set from [$message pmchats readFrom $chatJid $targetId {*}[$message pmchats reader $chatJid $stanza]]
        foreach row [$store markRemoteStatus $chatJid $targetId $tier $from] {
            $client emit message <Status> -jid $chatJid \
                -timestamp [dict get $row timestamp] {*}[StatusMoved $row]
        }
        if {$tier eq "read"} {
            set at [$message stamps trusted $chatJid $stanza]
            $self PeerRead $chatJid $targetId [expr {$at eq "" ? [tacky::clock microseconds] : $at}] 0
        }
        return 1
    }

    # A 1:1 chat's peer is
    # its one reader, as a room's occupants are theirs: a `displayed`
    # marker of theirs naming our message $targetId, or a correction of it
    # (messagestore markerTargetTs), moves their read point
    # (chat_reader, reader jid:<the chat's bare JID>) to it, with $readAt
    # the marker's own time (its trusted XEP-0203 stamp or the archive's,
    # else its arrival), and tells it as <Readers> (held for a sync's end
    # with $hold). Forward only (messagestore noteReader). A room's private
    # chat keeps none: its one reader is the row's remote_status.
    method PeerRead {chatJid targetId readAt hold} {
        if {[IsRoomChatJid $chatJid] || [catch {jid resource $chatJid} res] || $res ne ""} return
        set ts [$store markerTargetTs $chatJid $targetId]
        if {$ts eq ""} return
        set moved [$store noteReader $chatJid jid:$chatJid "" $chatJid $ts $readAt]
        if {$moved eq ""} return
        set moved [$self PeerReaderRow $chatJid $moved]
        if {$hold} {
            dict set SyncReaders $chatJid [dict get $moved reader] $moved
        } else {
            $self EmitReader $chatJid $moved
        }
    }

    # A 1:1 reader's row as told: its nick the name the roster gives the
    # peer, else the JID's localpart, else the JID; real_jid the peer's
    # bare JID.
    method PeerReaderRow {chatJid row} {
        set name ""
        catch {set name [$client roster nameOf $chatJid]}
        if {$name eq ""} { catch {set name [jid username $chatJid]} }
        if {$name eq ""} { set name $chatJid }
        dict merge $row [dict create nick $name real_jid $chatJid]
    }

    # The XEP-0184 receipt or XEP-0333 marker a bodyless stanza carries, as a
    # `marker` verdict {tier read|delivered target_id own}, or "". In a room
    # only a `displayed` counts, one occupant's (RoomMarker).
    method ParseMarker {chatJid msgNode ts} {
        if {[xsearch $msgNode body -get body] ne ""} { return "" }
        if {[IsRoomChatJid $chatJid]} { return [$self RoomMarker $chatJid $msgNode $ts] }
        set targetId [xsearch $msgNode displayed -ns urn:xmpp:chat-markers:0 -get @id]
        set tier read
        if {$targetId eq ""} {
            set tier delivered
            foreach ns {urn:xmpp:receipts urn:xmpp:chat-markers:0} {
                set targetId [xsearch $msgNode received -ns $ns -get @id]
                if {$targetId ne ""} break
            }
        }
        if {$targetId eq ""} { return "" }
        set from [xsearch $msgNode -get @from]
        set own [expr {$from ne "" && [jid valid $from]
            && [jid norm [jid bare $from]] eq [jid norm [jid bare [$client cget -jid]]]}]
        set r [dict create verdict marker timestamp $ts tier $tier target_id $targetId own $own]
        set reader [if {!$own} {$message pmchats reader $chatJid $msgNode}]
        if {[llength $reader]} { dict set r pm_reader $reader }
        return $r
    }

    # An occupant's XEP-0333 `displayed` marker in a room, as a `marker`
    # verdict with `room 1`: the room's stanza-id it names (XEP-0333 §5:
    # in a groupchat the id is the one the room gave, XEP-0359) and who
    # sent it, as the reader key chat_reader keeps (messagestore
    # noteReader): the XEP-0421 occupant id where the room vouches for it,
    # else the real JID the room shows for the nick, else -- live only, as
    # a nick in history may have been someone else's -- the nick. A
    # receipt (a groupchat has none, XEP-0184 §5.3), the room's own
    # message (no nick) and one that names no one are "".
    method RoomMarker {chatJid msgNode ts} {
        set targetId [xsearch $msgNode displayed -ns urn:xmpp:chat-markers:0 -get @id]
        if {$targetId eq ""} { return "" }
        set from [xsearch $msgNode -get @from]
        if {![jid valid $from]} { return "" }
        set nick [jid resource $from]
        if {$nick eq ""} { return "" }
        set sender [$message senders resolve $chatJid $msgNode]
        set own [dict get $sender is_own]
        set realJid ""
        set reader ""
        if {!$own} {
            set roomJid [jid norm [jid bare $from]]
            set live [expr {![dict getdef $msgNode archived 0]
                && ![llength [xsearch $msgNode delay -ns urn:xmpp:delay]]}]
            set occ [$message senders occupantOf $msgNode]
            if {$live && ![catch {$client muc occupant -jid $roomJid -nick $nick} o] && $o ne ""} {
                set real [dict getdef $o jid ""]
                if {$real ne "" && [jid valid $real]
                        && ($occ eq "" || [dict getdef $o occupant_id ""] eq $occ)} {
                    set realJid [jid norm [jid bare $real]]
                }
            }
            if {$occ ne ""} {
                set reader occ:$occ
            } elseif {$realJid ne ""} {
                set reader jid:$realJid
            } elseif {$live} {
                set reader nick:$nick
            } else {
                return ""
            }
        }
        dict create verdict marker timestamp $ts tier read target_id $targetId own $own \
            room 1 reader $reader nick $nick real_jid $realJid
    }

    # A room marker verdict (RoomMarker) applied: the reader's read point
    # moved forward (`<Readers>`), and every send of ours up to the message
    # it names read (`<Status>`), the first reader enough. Ours -- another
    # device of ours in the room -- moves nothing here: our read point in a
    # room is XEP-0490's. A target we do not hold is a message before our
    # history: nothing.
    method ApplyRoomMarker {chatJid r hold} {
        if {[dict get $r own]} return
        set targetId [dict get $r target_id]
        set ts [$store serverIdTs $chatJid $targetId]
        if {$ts eq ""} {
            set row [$store rowByOwnId $chatJid $targetId]
            if {$row ne ""} { set ts [dict get $row timestamp] }
        }
        # A room keeping no archive stamps no stanza-id: its markers name
        # the id the message's sender gave it.
        if {$ts eq ""} { set ts [$store unstampedIdTs $chatJid $targetId] }
        if {$ts eq ""} return
        # When they read: the marker's own time (Classify's stamp: the
        # archive's or XEP-0203's, else its arrival).
        set moved [$store noteReader $chatJid [dict get $r reader] \
            [dict get $r nick] [dict get $r real_jid] $ts [dict getdef $r timestamp 0]]
        if {$moved eq ""} return
        if {$hold} {
            dict set SyncReaders $chatJid [dict get $moved reader] $moved
        } else {
            $self EmitReader $chatJid $moved
        }
        foreach row [$store markReadUpTo $chatJid $ts] {
            if {$hold} {
                set t [dict get $row timestamp]
                set was [expr {[dict exists $SyncStatus $chatJid $t]
                    ? [dict get $SyncStatus $chatJid $t] : {}}]
                dict set SyncStatus $chatJid $t [dict merge $was {-remote_status read}]
                continue
            }
            $client emit message <Status> -jid $chatJid \
                -timestamp [dict get $row timestamp] -remote_status read
        }
    }

    # The <Status> arguments of a row markRemoteStatus moved: its new
    # remote_status, and a failure it cleared.
    proc StatusMoved {row} {
        set out [list -remote_status [dict get $row remote_status]]
        if {[dict getdef $row cleared 0]} {
            lappend out -server_status "" -fail_reason ""
        }
        return $out
    }

    method EmitReader {chatJid row} {
        $client emit message <Readers> -jid $chatJid -reader [dict get $row reader] \
            -nick [dict get $row nick] -real_jid [dict get $row real_jid] \
            -timestamp [dict get $row timestamp] -read_at [dict getdef $row read_at 0]
    }

    # Our read point of $chatJid moved to $ts: the store's at once, the event
    # once the chat's sync settles (FlushSyncMarkers) when one runs.
    method ownReadTo {chatJid ts} {
        if {![$message Syncing $chatJid]} {
            $message AdvanceOwnRead $chatJid $ts
        } elseif {[$store markOwnRead $chatJid $ts]} {
            dict set SyncOwnRead $chatJid $ts
        }
    }

    # A marker verdict applied as its live copy would have been: the peer's
    # moves our rows' remote_status (HandleMarker), ours -- another device's
    # displayed -- our read point (HandleOwnMarker). Our own receipt says
    # only that a device of ours had the peer's message, which moves nothing.
    #
    # From an archive page while a sync runs ($archive), the store moves at
    # once and the events wait for the sync to settle (FlushSyncMarkers).
    method ApplyMarkerVerdict {chatJid r {archive 0}} {
        set hold [expr {$archive && [$message Syncing $chatJid]}]
        if {[dict getdef $r room 0]} { return [$self ApplyRoomMarker $chatJid $r $hold] }
        set targetId [dict get $r target_id]
        if {[dict get $r own]} {
            $message tickwait said $chatJid [dict get $r tier] $targetId
            if {[dict get $r tier] ne "read"} return
            set ts [$store ownMarkerTs $chatJid $targetId]
            if {$ts eq ""} return
            if {$hold} { $self ownReadTo $chatJid $ts } else { $message AdvanceOwnRead $chatJid $ts }
            return
        }
        set from [$message pmchats readFrom $chatJid $targetId {*}[dict getdef $r pm_reader {}]]
        foreach row [$store markRemoteStatus $chatJid $targetId [dict get $r tier] $from] {
            if {$hold} {
                set ts [dict get $row timestamp]
                set was [expr {[dict exists $SyncStatus $chatJid $ts]
                    ? [dict get $SyncStatus $chatJid $ts] : {}}]
                dict set SyncStatus $chatJid $ts [dict merge $was [StatusMoved $row]]
                continue
            }
            $client emit message <Status> -jid $chatJid \
                -timestamp [dict get $row timestamp] {*}[StatusMoved $row]
        }
        if {[dict get $r tier] eq "read"} {
            $self PeerRead $chatJid $targetId [dict getdef $r timestamp 0] $hold
        }
    }

    # The 1:1 `displayed` marker mark_displayed decided on, naming $markId,
    # the row at $at the newest this process marked (Marked1). Sealed ones of a
    # burst are one (tickwait.tcl).
    method SendDisplayed {chatJid markId at} {
        $message tickwait displayed $chatJid $markId $at
        if {$at > [dict getdef $Marked1 $chatJid 0]} { dict set Marked1 $chatJid $at }
    }

    # The stamp of the newest message of a 1:1 chat marked by this process.
    method MarkedUpTo {chatJid} { dict getdef $Marked1 $chatJid 0 }

    # The chat FROM is TO from now on (ChatMoved).
    method moved {from to} {
        if {[dict exists $Marked1 $from]} {
            dict set Marked1 $to [expr {max([dict get $Marked1 $from], [dict getdef $Marked1 $to 0])}]
            dict unset Marked1 $from
        }
        # What a sync holds is told where the chat is by then. (A private
        # chat in a room has no readers of its own: PeerRead.)
        if {[dict exists $SyncStatus $from]} {
            dict set SyncStatus $to [dict merge [dict getdef $SyncStatus $to {}] [dict get $SyncStatus $from]]
            dict unset SyncStatus $from
        }
        if {[dict exists $SyncOwnRead $from]} {
            dict set SyncOwnRead $to [expr {max([dict get $SyncOwnRead $from], [dict getdef $SyncOwnRead $to 0])}]
            dict unset SyncOwnRead $from
        }
    }

    # A room read up to $ts tells the room so: one groupchat `displayed`
    # marker (XEP-0333 §5) naming, by the stanza-id the room gave it (in a
    # room keeping no archive, which gives none, by the id its sender gave
    # it: inboundMarkIds), the newest
    # message at or before the read point that is not ours and asked for
    # markers (<markable/>; XEP-0333 §4: one that did not MUST NOT be
    # marked), looking back over at most RoomMarkLookback messages past
    # those of clients that ask for none. A marker covers every message
    # before it, so its sender and everyone else there who counts readers
    # (message readers) sees us among them. Under the same setting as a
    # 1:1 marker (send_chat_markers), once per message and never behind
    # the last one sent (RoomMarked); with the <store/> hint, as a 1:1
    # `displayed` has, for the occupants' devices that were away to learn
    # it from the room's archive. A gateway's room gets it as any room
    # does, as a gateway's contact gets a 1:1 marker: a Telegram gateway,
    # a Matrix gateway and the mail gateway each take a room's `displayed` as the user's
    # read on their network (Telegram's read history, m.read, an MDN) and
    # mark their rooms' messages markable for it. A room's private chat is
    # a 1:1 chat here (its own markers, mark_displayed below).
    #
    # Only to a private
    # room by default, as Conversations does: one whose disco#info lists
    # muc_membersonly and muc_nonanonymous, so who reads is told only to
    # members who can see each other; the installation setting
    # `room_markers_public` "1" sends them to every room (RoomMarkersAllowed).
    # A room whose disco#info is not known yet holds the read (RoomHeld)
    # until it answers (OnMucRoomInfo), and the newest markable message
    # then read is marked, if any is newer than the last marked.
    method RoomDisplayed {chatJid ts} {
        if {![$self MarkersEnabled]} return
        regsub {\?join$} $chatJid {} roomJid
        if {[catch {jid norm $roomJid} roomJid]} return
        set allowed [$self RoomMarkersAllowed $roomJid]
        # Only as an occupant: a room followed over
        # MUC/Sub alone, or one whose join is lost (a ghost), would take a
        # non-occupant's groupchat (ejabberd broadcasts a subscriber's) or
        # bounce it (Prosody). The read is held, as for a room not known
        # yet, until we are in (OnMucJoined).
        if {$allowed eq "" || ($allowed
                && ([catch {$client muc is_joined -jid $roomJid} in] || !$in))} {
            if {[dict exists $RoomHeld $roomJid]} {
                set ts [expr {max($ts, [lindex [dict get $RoomHeld $roomJid] 1])}]
            }
            dict set RoomHeld $roomJid [list $chatJid $ts]
            return
        }
        dict unset RoomHeld $roomJid
        if {!$allowed} return
        set readTs [dict get [$store ownRead $chatJid] read_ts]
        if {[string is entier -strict $readTs] && $readTs > $ts} { set ts $readTs }
        set found ""
        foreach c [$store inboundMarkIds $chatJid $ts $::tacky_message::RoomMarkLookback] {
            lassign $c serverId at xml
            if {[RowMarkable [dict create raw_xml $xml]]} {
                set found $c
                break
            }
        }
        if {$found eq ""} return
        lassign $found serverId at
        if {[dict exists $RoomMarked $chatJid]} {
            lassign [dict get $RoomMarked $chatJid] lastId lastAt
            if {$lastId eq $serverId || $at <= $lastAt} return
        }
        dict set RoomMarked $chatJid [list $serverId $at]
        set rid [new_wire_id]
        $client write [j message -to $roomJid -type groupchat -id $rid {
            j displayed -ns urn:xmpp:chat-markers:0 -id $serverId
            j store -ns urn:xmpp:hints
            j origin-id -ns urn:xmpp:sid:0 -id $rid
        }]
    }

    # Whether a room gets our read markers (RoomDisplayed): 1, 0, or ""
    # while its disco#info is not known (the read is then held):
    # - `room_markers_public` "1" (the account's privacy choice,
    #   privacy.tcl; unset is "0"):
    #   every room, whatever it is;
    # - a room at a gateway the account is registered with (file
    #   AtGateway: tackygram, deltagram, the Matrix gateway) is the user's
    #   own group on the other network and counts as private, unless the
    #   room's disco#info this session says it is public (muc_public, as
    #   the Matrix gateway says of a room anyone may join) or
    #   semi-anonymous; tackygram's rooms say muc_open (joined by the
    #   gateway's members alone) and get them. Held until that answer;
    # - any other room: private, its disco#info (this connection's, else
    #   what it said before, muc PrivacyOf) listing muc_membersonly and
    #   muc_nonanonymous; held while it has never said.
    method RoomMarkersAllowed {roomJid} {
        if {![catch {tacky_privacy_value $client room_markers_public} v] && $v eq "1"} { return 1 }
        if {![catch {$client file AtGateway $roomJid} gw] && $gw} {
            if {![$message stanzaids roomAnswered $roomJid]} { return "" }
            set f [$message stanzaids roomFeatures $roomJid]
            return [expr {"muc_public" ni $f && "muc_semianonymous" ni $f}]
        }
        if {[catch {$client muc PrivacyOf $roomJid} p] || ![dict get $p known]} {
            return ""
        }
        expr {[dict get $p members_only] && [dict get $p non_anonymous]}
    }

    # The room's disco#info answered, or the room took us: a read held for
    # it (RoomDisplayed) is marked now if the room gets markers and we are
    # in it, at the read point it has reached by then.
    method ReleaseRoomMarker {roomJid} {
        if {![dict exists $RoomHeld $roomJid]} return
        lassign [dict get $RoomHeld $roomJid] chatJid ts
        $self RoomDisplayed $chatJid $ts
    }

    # readers -chat $chatJid ?-id $id?
    # Since 1.1.14, who read a room (chat_reader, from the occupants'
    # XEP-0333 displayed markers): every reader, or with -id those
    # who read the message there. Newest read first. Since 1.2.22 a 1:1
    # chat answers its peer once a marker of theirs covers the message
    # (PeerRead), with read_at when it came (0 for a read kept before);
    # a room's private chat answers none.
    method readers {args} {
        set args [$message RowArgs $args 0]
        array set opts {-timestamp 0}
        array set opts $args
        set chat $opts(-chat)
        if {[IsRoomChatJid $chat]} {
            set out [$store readers $chat $opts(-timestamp)]
            if {$opts(-timestamp) == 0} { return $out }
            # A message's readers leave out its author: their marker on a
            # later line covers their own. By occupant id where
            # the row has one, else by nick for a reader the room named by
            # nick or real JID.
            set row [$store rowAt $chat $opts(-timestamp)]
            if {$row eq ""} { return $out }
            set occ [dict get $row occupant_id]
            # A room's row keeps the nick in from_jid (room/nick).
            set nick [dict get $row from_resource]
            if {$nick eq "" && [catch {jid resource [dict get $row from_jid]} nick]} {
                set nick ""
            }
            return [lmap r $out {
                set key [dict get $r reader]
                if {$occ ne "" ? $key eq "occ:$occ"
                        : $nick ne "" && ![string match occ:* $key]
                          && [dict get $r nick] eq $nick} continue
                set r
            }]
        }
        # A 1:1 chat's one reader, its peer (PeerRead); a
        # room's private chat has none.
        if {[catch {jid resource $chat} res] || $res ne ""} { return {} }
        if {![$store hasReader $chat]} {
            # Read before its reader was kept: the rows say how far, not when.
            set ts [$store newestReadOwnTs $chat $opts(-timestamp)]
            if {$ts eq ""} { return {} }
            return [list [$self PeerReaderRow $chat [dict create reader jid:$chat \
                nick "" real_jid $chat timestamp $ts read_at 0]]]
        }
        lmap r [$store readers $chat $opts(-timestamp)] { $self PeerReaderRow $chat $r }
    }
}
# The message module's own procs by their bare names.
namespace eval ::tacky_message_markers { namespace path [list ::tacky_message {*}[namespace path]] }

# Whether a stored incoming row's stanza carried XEP-0333 <markable/>: its
# raw_xml is the stanza as received (the decrypted form for OMEMO, where the
# element may ride inside the envelope). A row with none is not markable.
proc RowMarkable {row} {
    set node [RawNode [dict getdef $row raw_xml ""]]
    if {$node eq ""} { return 0 }
    expr {[llength [xsearch $node markable -ns urn:xmpp:chat-markers:0]] > 0}
}
