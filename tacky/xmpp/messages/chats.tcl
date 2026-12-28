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
        chats view    -acc A -jid J -id ID        ID: newest row on screen
        chats looking -acc A -jid J  -> bool      shown and the app active
        A chat is looked at while shown and the client is active (its
        set_active, XEP-0352's word). Only then does a view read it, and
        notify never alerts for it. Show is membership, not a count.
        A view of a chat not shown is dropped; one while the app is
        inactive is held and read when the client becomes active
        (<Active> on the bus). Memory-only: the host hides on background
        and lock.
}

tacky::type tacky_chats {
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
        $self ReadStamps

        # The message store announces every batch that added rows (holes are
        # never announced), so this replaces the old insert trigger.
        $client bus subscribe $self messagestore:<Inserted> [mymethod OnInserted]
        # Told inside a transaction, and that taken back: the same rows come
        # again at the same stamps, and are news then.
        $client bus subscribe $self messagestore:<TakenBack> [mymethod ReadStamps]
        $client bus subscribe $self <RolledBack> [mymethod ReadStamps]
        $client bus subscribe $self <Active> [mymethod ApplyHeld]
        catch {$client caps addFeature $NS_PIN}
    }

    destructor {
        catch {$client bus unsubscribe $self}
        catch {tacky::clock after cancel $AfterToken}
    }

    # The newest stamp of each chat as the store has it. Holes are not
    # messages, and the store's activity read already leaves them out.
    method ReadStamps {args} {
        set MaxTimestamps [$client message messagestore activity]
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
        $self ForgetShared $chatJid
    }

    method OnMessage {chat_jid timestamp} {
        # Skip backfill: only emit for genuinely new messages
        if {[dict exists $MaxTimestamps $chat_jid] &&
            $timestamp <= [dict get $MaxTimestamps $chat_jid]} {
            return ""
        }
        dict set MaxTimestamps $chat_jid $timestamp

        dict set PendingEmits $chat_jid 1
        tacky::clock after cancel $AfterToken
        set AfterToken [tacky::clock after idle [mymethod FlushEmits]]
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

    # The mute policy of a chat, synced to the account's other devices
    # through the sync store (mute.tcl; docs/protocol/sync-0.md 7.4):
    #   chats mute   -acc A -jid J ?-until never|<seconds>|<RFC3339>? ?-mentions 0|1?
    #                (-mentions 1: a room's mentions still alert; ignored on a 1:1)
    #   chats unmute -acc A -jid J
    # Plain methods: chatsync's tackymethods answer the caller, once.
    # Drafts, the account's own pinned messages and chat styles are the
    # hosts' since 1.3.0, in the sync store (sync.tcl).
    method mute   {args} { $client chatsync Mute {*}$args }
    method unmute {args} { $client chatsync Unmute {*}$args }

    # =====================================================================
    # Shared pins (https://ns.another.im/pin/0, docs/protocol/pin-0.md), since 1.2.3
    # =====================================================================
    #
    # A pin for everyone in the chat, beside the account's own pins above:
    #   chats pin_shared   -acc A -jid J -id ID   -> [SharedPin...]
    #   chats unpin_shared -acc A -jid J -id ID   -> [SharedPin...]
    #   chats shared_pins  -acc A -jid J          -> [SharedPin...]
    # A message to the chat carries <pin xmlns='https://ns.another.im/pin/0' id=T
    # action='pin|unpin'/>, T the id the chat references the message by
    # (message ReferenceId: the room's stanza-id, else the origin-id or our
    # send id). Who may: in a 1:1 chat either party while the subscription
    # is mutual (`both`), in a room a moderator, admin or owner; our own
    # devices' markers always count. Live, a room's sender counts by the
    # role or affiliation the room shows now (muc Moderates); from history
    # only an admin or owner now, known by the occupant id the room vouches
    # for or the real JID it shows (AdminNow). Per message the newest
    # accepted marker decides (pin or unpin); a marker is never a row, and
    # one not allowed is dropped. Kept per chat as module state
    # (chats shared_pins:<chat>), the unpins too, so an older pin read later
    # from the archive does not bring a message back.
    variable SharedPins {}
    variable SharedLoaded {}
    # {chat sender} -> 1: senders whose refused markers were logged (at most
    # SHARED_WARN_MAX, then the list starts again).
    variable SharedWarned {}
    # Our markers out: marker id -> {chat target prev to sent}, so a bounce
    # puts the entry back (SharedPinBounced).
    variable SharedOut {}
    typevariable NS_PIN https://ns.another.im/pin/0
    # Per chat at most this many pins and kept unpins (S2).
    typevariable SHARED_MAX_PINS 50
    typevariable SHARED_MAX_UNPINS 200
    typevariable SHARED_WARN_MAX 256
    typevariable SHARED_BOUNCE_US [expr {10 * 60 * 1000000}]

    tackymethod pin_shared {args} { $self SendSharedPin pin $args }
    tackymethod unpin_shared {args} { $self SendSharedPin unpin $args }

    tackymethod shared_pins {args} {
        $self SharedList [dict get $args -jid]
    }

    method SendSharedPin {action argv} {
        $self MayPinHere [dict get $argv -jid]
        set argv [$client message RowArgs $argv 1 -id -timestamp -jid]
        set chat [dict get $argv -jid]
        set ts [dict get $argv -timestamp]
        set target [$client message ReferenceId $chat $ts]
        if {$target eq ""} {
            return -code error -errorcode {CHATS NO_ID} \
                "the message at $ts in $chat has no id the chat knows yet"
        }
        # Nothing goes out while the stream is down: refused, not kept
        # here as sent (S9).
        if {[catch {$client conn state} st] || $st ne "connected"} {
            return -code error -errorcode {CHATS NOT_CONNECTED} \
                "not connected: the pin was not sent"
        }
        lassign [$client message DeriveAddressing $chat] msgType toJid
        # The id a send has (message send), nothing saying what it is.
        set oid [new_wire_id]
        set stanza [$self SharedPinStanza $chat $toJid $msgType $oid $target $action]
        $client write $stanza
        $self LoadShared $chat
        set prev [dict getdef [dict getdef $SharedPins $chat {}] $target ""]
        dict set SharedOut $oid [list $chat $target $prev [jid norm [jid bare $toJid]] [tacky::clock microseconds]]
        if {[dict size $SharedOut] > 32} {
            set SharedOut [dict remove $SharedOut [lindex [dict keys $SharedOut] 0]]
        }
        $self ApplySharedPin $chat [dict create verdict sharedpin \
            timestamp [tacky::clock microseconds] clock local target_id $target action $action \
            marker_id $oid by [$self OwnLabel $chat] own 1 sealed 1]
        $self SharedList $chat
    }

    # message.tcl OnMessage, muc FailRoomSend: an error bounce naming a marker of ours, from
    # the address it went to and within SHARED_BOUNCE_US of the send, puts
    # the message's entry back as it was before (S9).
    method SharedPinBounced {id from} {
        if {![dict exists $SharedOut $id]} return
        lassign [dict get $SharedOut $id] chat target prev to sent
        if {[catch {jid norm [jid bare $from]} f] || $f ne $to} return
        dict unset SharedOut $id
        if {[tacky::clock microseconds] - $sent > $SHARED_BOUNCE_US} return
        $self LoadShared $chat
        set pins [dict getdef $SharedPins $chat {}]
        if {![dict exists $pins $target] || [dict get $pins $target marker] ne $id} return
        if {$prev eq ""} { dict unset pins $target } else { dict set pins $target $prev }
        jlog inform "shared pin of $target in $chat bounced: put back"
        $self StoreShared $chat $pins
        $client emit chats <SharedPins> -jid $chat -pins [$self SharedList $chat]
    }

    # Whether we may pin for everyone in $chat now, else an error naming why.
    method MayPinHere {chat} {
        if {[catch {$client message PrivateChat $chat} p] || $p ne ""
                || (![catch {$client message MatrixRoutes $chat} m] && $m)
                || (![catch {$client message IsCarried $chat} m] && $m)} {
            return -code error -errorcode {CHATS NOT_ALLOWED} \
                "not allowed: $chat is no XMPP chat to pin for everyone in"
        }
        if {[string match {*\?join} $chat]} {
            regsub {\?join$} $chat {} room
            set role [$client muc my_role -jid $room]
            set affil [$client muc my_affiliation -jid $room]
            if {$role ne "moderator" && $affil ni {owner admin}} {
                return -code error -errorcode {CHATS NOT_ALLOWED} \
                    "not allowed: pinning for everyone in $room takes a moderator, admin or owner"
            }
            return
        }
        if {[jid resource $chat] ne ""} {
            return -code error -errorcode {CHATS NOT_ALLOWED} \
                "not allowed: a room's private chat has no pins for everyone"
        }
        set bare [jid norm [jid bare $chat]]
        if {$bare eq [$client bare]} return
        if {[catch {$client roster subscription -jid $bare} sub] || $sub ne "both"} {
            return -code error -errorcode {CHATS NOT_ALLOWED} \
                "not allowed: $bare and this account have no mutual subscription"
        }
    }

    # The marker message, with no body (since 1.3.0): a client that does not
    # read the namespace shows nothing for it, as for a XEP-0444 reaction,
    # where 1.2.3 to 1.2.x sent "pinned a message" as a XEP-0428 fallback
    # that Conversations, Dino or a gateway's network showed as a message of
    # its own.
    # <store/> keeps it in the archive and offline, where a device that was
    # away reads it. In the clear, or under OMEMO 2 inside the envelope
    # (omemo encrypt_bodiless: nothing beside the ciphertext but what the
    # server needs). A device on OMEMO 0.3 alone has no envelope to read it
    # from: where the chat reaches one, the marker goes sealed to the OMEMO 2
    # devices all the same, with its clear copy beside the ciphertext for
    # the rest (a reader on OMEMO 2 takes only the sealed one, since 1.4.0:
    # SharedPinVerdict), and in the clear alone where no OMEMO 2 device is
    # reached. 1.2.3's 0.3 form stood beside the ciphertext and so showed
    # the server the same (the pinned message's id and the action), and a
    # ciphertext of nothing would read as an empty message at some 0.3
    # readers.
    #
    # Into a room that takes nothing in the clear (message sealing mustEncrypt: a
    # MUX channel, an encrypted lobby, a lobby that has not said its mode
    # yet) a marker goes sealed or not at all (since 1.5.0-rc1; mux-0
    # §6.1 item 6 refuses a shared pin without <encrypted/>): {CHATS
    # ENCRYPT} where it would go in the clear -- this build has no OMEMO,
    # or every device there reads OMEMO 0.3 alone.
    method PinClearInto {chat} {
        if {[catch {$client message MustEncrypt $chat} m] || $m} {
            return -code error -errorcode {CHATS ENCRYPT} \
                "$chat is end-to-end encrypted: the pin was not sent without encryption"
        }
    }

    method SharedPinStanza {chat toJid msgType oid target action} {
        set pin [j pin -ns $NS_PIN -id $target -action $action]
        set clear [j message -to $toJid -type $msgType -id $oid {
            j origin-id -ns urn:xmpp:sid:0 -id $oid
            j #as-is $pin
            j store -ns urn:xmpp:hints
        }]
        if {[$client message OutgoingEncMode $chat $msgType] eq ""} {
            $self PinClearInto $chat
            return $clear
        }
        set sealer [$client message Sealer $chat]
        try {
            set enc [{*}$sealer encrypt_bodiless $chat [list $pin] all]
            set beside [{*}$sealer last_bodiless_legacy]
        } trap TACKY_OMEMO_NOT_READY {} {
            return -code error -errorcode {CHATS NOT_READY} \
                "the chat's encryption is not ready yet: try again in a moment"
        } trap TACKY_OMEMO_TERMINAL {emsg} {
            return -code error -errorcode {CHATS ENCRYPT} $emsg
        }
        if {$enc eq ""} {
            $self PinClearInto $chat
            return $clear
        }
        j message -to $toJid -type $msgType -id $oid {
            j origin-id -ns urn:xmpp:sid:0 -id $oid
            j #as-is $enc
            # No XEP-0380 hint beside the clear copy: Gajim shows a bodiless
            # message with one as "encrypted with OMEMO2 and could not be
            # decrypted"; readers find the ciphertext by its <encrypted/>.
            if {$beside} {
                j #as-is $pin
            } else {
                j #as-is [$client message SealedMarker $enc]
            }
            j store -ns urn:xmpp:hints
        }
    }

    # Who we are in a chat's pins: our nick in a room, else our bare JID.
    method OwnLabel {chat} {
        if {[string match {*\?join} $chat]} {
            regsub {\?join$} $chat {} room
            return [$client muc my_nick -jid $room]
        }
        $client bare
    }

    proc History {msgNode} {
        expr {[dict getdef $msgNode archived 0]
            || [llength [xsearch $msgNode delay -ns urn:xmpp:delay]] > 0}
    }

    # message.tcl ParsePatch: the verdict of a message carrying a marker,
    # `sharedpin` when its sender may set it, else `drop`. $clock is the
    # stamp's (server or local, Classify's).
    method SharedPinVerdict {chat msgNode ts markerId {clock server}} {
        set drop [dict create verdict drop timestamp $ts]
        set node [lindex [xsearch $msgNode pin -ns $NS_PIN] 0]
        set target [xsearch $node -get @id]
        set action [xsearch $node -get @action]
        if {$target eq "" || $action ni {pin unpin}} { return $drop }
        if {[catch {$client message resolveSender $chat $msgNode} sender]} { return $drop }
        set own [dict get $sender is_own]
        set from [xsearch $msgNode -get @from]
        # A room's marker from history is ours only by the occupant id the
        # room vouches for: a nick may have been anyone's while we were
        # away (S5).
        if {$own && [string match {*\?join} $chat] && [History $msgNode]} {
            regsub {\?join$} $chat {} room
            set occ ""
            catch {set occ [$client message OccupantIdOf $msgNode]}
            set mine ""
            catch {set mine [$client muc my_occupant_id -jid $room]}
            if {$occ eq "" || $occ ne $mine} { set own 0 }
        }
        if {$own} {
            set by [$self OwnLabel $chat]
        } elseif {[catch {$self MayPinFrom $chat $msgNode $from} by] || $by eq ""} {
            $self WarnRefused $chat $from
            return $drop
        }
        # A message read under OMEMO 2 takes only a marker that came sealed
        # under OMEMO 2 too (since 1.4.0, as message.tcl SealedRetractionOk
        # holds a retraction): one in the clear, or beside a 0.3 ciphertext,
        # is the server's to write. A marker naming a message not stored
        # here is kept marked so and judged when the list is read
        # (EffectivePin); ours and theirs alike.
        # An OpenPGP message is held to the same (openpgp.tcl).
        set sealed [expr {([dict exists $msgNode decrypted]
            && [dict getdef $msgNode omemo_profile ""] eq "v2")
            || [dict exists $msgNode openpgp_sealed]}]
        if {!$sealed && [$self TargetSealed $chat $target]} {
            jlog inform "shared pin of $target in $chat from $from dropped: the message came sealed, the marker did not"
            return $drop
        }
        dict create verdict sharedpin timestamp $ts clock $clock target_id $target \
            action $action marker_id $markerId by $by own $own sealed $sealed
    }

    # Whether the message $id names in $chat was read under OMEMO 2: the row
    # the pin shows in a room (by stanza-id, TargetTs), any row the id names
    # in a 1:1 chat (messagestore rowsByTarget, as a retraction finds them).
    method TargetSealed {chat id} {
        set rows {}
        if {[string match {*\?join} $chat]} {
            set ts [$self TargetTs $chat $id]
            if {$ts ne ""} { catch {set rows [list [$client message messagestore rowAt $chat $ts]]} }
        } else {
            catch {set rows [$client message messagestore rowsByTarget $chat $id]}
        }
        foreach row $rows {
            if {$row eq ""} continue
            if {[dict getdef $row encryption ""] eq "openpgp"
                    || ([dict getdef $row encryption ""] eq "omemo"
                        && "v2" in [dict getdef $row omemo_profiles ""])} { return 1 }
        }
        return 0
    }

    # A pin's entry as it counts now: one a marker set in the clear stands
    # only while its message is not known to have come under OMEMO 2; then
    # the sealed state beneath it counts (sealed_prev), else nothing. An
    # entry from before 1.4.0 has no `sealed` and stands.
    method EffectivePin {chat id p} {
        if {[dict getdef $p sealed 1] || ![$self TargetSealed $chat $id]} { return $p }
        dict getdef $p sealed_prev ""
    }

    # Log a refused sender once: keyed by chat and bare JID (a room's by
    # nick), at most SHARED_WARN_MAX kept.
    method WarnRefused {chat from} {
        set who [if {[string match {*\?join} $chat]} {jid resource $from} else {jid bare $from}]
        if {[dict exists $SharedWarned [list $chat $who]]} return
        if {[dict size $SharedWarned] >= $SHARED_WARN_MAX} { set SharedWarned {} }
        dict set SharedWarned [list $chat $who] 1
        jlog inform "shared pin in $chat from $from dropped: not allowed to pin there"
    }

    # Who $from is in $chat's pins when not one of ours and allowed to pin
    # there (a 1:1 peer's bare JID, a room occupant's nick), else "".
    method MayPinFrom {chat msgNode from} {
        if {$from eq "" || ![jid valid $from]} { return "" }
        set bare [jid norm [jid bare $from]]
        set nick [jid resource $from]
        if {[string match {*\?join} $chat]} {
            regsub {\?join$} $chat {} room
            if {$bare ne [jid norm $room] || $nick eq ""} { return "" }
            set occ [$client message OccupantIdOf $msgNode]
            if {[History $msgNode]} {
                set ok [$self AdminNow $room $occ]
            } else {
                set ok [$client muc Moderates $room $nick $occ 0]
            }
            return [if {$ok} {string cat $nick}]
        }
        # A contact's own chat message alone: a groupchat-typed one (a relay)
        # speaks for others (S6).
        if {[xsearch $msgNode -get @type] ni {chat normal ""}} { return "" }
        if {[jid resource $chat] ne "" || $bare ne [jid norm [jid bare $chat]]} { return "" }
        if {[catch {$client roster subscription -jid $bare} sub] || $sub ne "both"} { return "" }
        return $bare
    }

    # Whether a room's message from history is an admin's or owner's now,
    # its sender known by the occupant id the room vouches for (an occupant
    # here with it, or the real JID the room showed for it): then that
    # JID's affiliation now, an occupant's here or the room's member
    # lists'. A room that vouches for no occupant ids counts no pin from
    # history (S4): live pins only there.
    method AdminNow {room occ} {
        if {$occ eq "" || ![$client muc TrustsOccupantId $room]} { return 0 }
        set occs [$client muc OccupantsOf $room]
        set real ""
        dict for {n o} $occs {
            if {[dict getdef $o occupant_id ""] ne $occ} continue
            if {[dict getdef $o affiliation ""] in {owner admin}} { return 1 }
            set real [$client muc OccupantRealJid $o]
        }
        if {$real eq ""} { set real [$client muc OccupantJid $room $occ] }
        if {$real eq ""} { return 0 }
        dict for {n o} $occs {
            if {[$client muc OccupantRealJid $o] eq $real
                    && [dict getdef $o affiliation ""] in {owner admin}} { return 1 }
        }
        set members [dict get [$client muc MemberList $room] members]
        expr {[dict getdef $members $real ""] in {owner admin}}
    }

    # A marker's verdict applied: the newest per message wins. A marker seen
    # before (its own id) changes nothing, except that a server stamp (its
    # echo, its archive copy) replaces the local one ours went out with
    # (S3). Told when the pins changed.
    #
    # A clear marker ($r sealed 0) for a message not known here to have come
    # under OMEMO 2 (SharedPinVerdict) keeps the sealed state it replaces
    # beneath it (sealed_prev), and a sealed marker older than such an entry
    # goes there, the newest sealed one kept: should the message turn out
    # to be one read under OMEMO 2, that state counts (EffectivePin).
    method ApplySharedPin {chat r} {
        $self LoadShared $chat
        set target [dict get $r target_id]
        set at [dict getdef $r order_ts [dict get $r timestamp]]
        set mid [dict get $r marker_id]
        set clock [dict getdef $r clock server]
        set sealed [dict getdef $r sealed 1]
        set pins [dict getdef $SharedPins $chat {}]
        set action [dict get $r action]
        set entry [dict create action $action at $at clock $clock \
            by [dict get $r by] own [dict get $r own] marker $mid sealed $sealed]
        set wasPinned 0
        if {[dict exists $pins $target]} {
            set old [dict get $pins $target]
            set prev [dict getdef $old sealed_prev ""]
            if {$mid ne "" && [dict get $old marker] eq $mid} {
                # The same marker, read again now that its signer is known
                # (message.tcl SetSigner): what the sealed one says.
                if {$sealed && ![dict getdef $old sealed 1]} {
                    dict set pins $target $entry
                    $self StoreShared $chat $pins
                    $client emit chats <SharedPins> -jid $chat -pins [$self SharedList $chat]
                    return
                }
                if {$clock eq "server" && [dict getdef $old clock server] ne "server"} {
                    dict set old at $at
                    dict set old clock server
                    dict set pins $target $old
                    $self StoreShared $chat $pins
                }
                return
            }
            if {$mid ne "" && $prev ne "" && [dict get $prev marker] eq $mid} return
            set wasPinned [expr {[dict get $old action] eq "pin"
                || ($prev ne "" && [dict get $prev action] eq "pin")}]
            if {$at < [dict get $old at]} {
                if {!$sealed || [dict getdef $old sealed 1]} return
                if {$prev ne "" && $at < [dict get $prev at]} return
                dict set old sealed_prev $entry
                set entry $old
            } elseif {!$sealed} {
                set under [expr {[dict getdef $old sealed 1] ? [dict remove $old sealed_prev] : $prev}]
                if {$under ne ""} { dict set entry sealed_prev $under }
            }
        }
        dict set pins $target $entry
        if {![$self PruneShared $chat pins $target]} {
            jlog inform "shared pin of $target in $chat dropped: the chat has $SHARED_MAX_PINS pins"
            return
        }
        $self StoreShared $chat $pins
        if {$wasPinned || $action eq "pin"} {
            $client emit chats <SharedPins> -jid $chat -pins [$self SharedList $chat]
        }
    }

    # Keep a chat's state bounded (S2): the oldest unpins past
    # SHARED_MAX_UNPINS go; past SHARED_MAX_PINS pins the oldest naming a
    # message not stored here go, and if none does, the new pin ($new) is
    # refused (0).
    method PruneShared {chat pinsVar new} {
        upvar 1 $pinsVar pins
        set unpins {}
        set pinned {}
        dict for {id p} $pins {
            if {[dict get $p action] eq "pin"} {
                lappend pinned [list [dict get $p at] $id]
            } else {
                lappend unpins [list [dict get $p at] $id]
            }
        }
        if {[llength $unpins] > $SHARED_MAX_UNPINS} {
            foreach e [lrange [lsort -integer -index 0 $unpins] 0 end-$SHARED_MAX_UNPINS] {
                dict unset pins [lindex $e 1]
            }
        }
        set over [expr {[llength $pinned] - $SHARED_MAX_PINS}]
        if {$over <= 0} { return 1 }
        foreach e [lsort -integer -index 0 $pinned] {
            if {$over <= 0} break
            set id [lindex $e 1]
            if {$id eq $new} continue
            if {[$self TargetTs $chat $id] ne ""} continue
            dict unset pins $id
            incr over -1
        }
        if {$over <= 0} { return 1 }
        dict unset pins $new
        return 0
    }

    method StoreShared {chat pins} {
        dict set SharedPins $chat $pins
        catch {[$client store] commit [list [::tacky::core::storage::op_module_put_text \
            [$client account_id] chats shared_pins:$chat $pins]]}
    }

    method LoadShared {chat} {
        if {[dict exists $SharedLoaded $chat]} return
        dict set SharedLoaded $chat 1
        set v ""
        catch {set v [[$client store] module_get_text [$client account_id] chats shared_pins:$chat]}
        if {$v ne "" && ![catch {dict size $v}]} { dict set SharedPins $chat $v }
    }

    # The chat's shared pins forgotten with it (Forget, chatsync
    # forgetChat: otr and mtproto forget) (S10).
    method ForgetShared {chat} {
        dict unset SharedPins $chat
        dict set SharedLoaded $chat 1
        catch {[$client store] commit [list [::tacky::core::storage::op_module_delete \
            [$client account_id] chats shared_pins:$chat]]}
    }

    # The stored message a pin names: in a room by its stanza-id alone (an
    # origin-id is the occupant's to choose, S1), as reactions and replies
    # find theirs; "" when not stored here.
    method TargetTs {chat id} {
        set ts ""
        catch {set ts [$client message messagestore refTargetTs $chat $id]}
        return $ts
    }

    # The chat's shared pins, oldest pin first.
    method SharedList {chat} {
        $self LoadShared $chat
        set out {}
        dict for {id p} [dict getdef $SharedPins $chat {}] {
            set p [$self EffectivePin $chat $id $p]
            if {$p eq "" || [dict get $p action] ne "pin"} continue
            set ts [$self TargetTs $chat $id]
            lappend out [list [dict get $p at] [dict create id $id by [dict get $p by] \
                own [dict get $p own] at [expr {[dict get $p at] / 1000000}] \
                timestamp [expr {$ts eq "" ? 0 : $ts}] \
                message_id [if {$ts ne ""} {$client message messagestore idAt $chat $ts}]]]
        }
        lmap e [lsort -integer -index 0 $out] { lindex $e 1 }
    }

    tackymethod show {args} {
        array set opts $args
        if {![dict exists $Shown $opts(-jid)]} { dict set Shown $opts(-jid) 0 }
        # Bus only: the user is at this device (notify's grace period ends).
        $client bus publish chats:<Shown> -jid $opts(-jid)
    }

    tackymethod hide {args} {
        array set opts $args
        dict unset Shown $opts(-jid)
    }

    # The chat $from is $to from now on (message/pmchats.tcl): its
    # newest stamp and its being shown go with it.
    method moveChat {from to} {
        if {$from eq $to} return
        if {[dict exists $MaxTimestamps $from]} {
            set ts [dict get $MaxTimestamps $from]
            if {![dict exists $MaxTimestamps $to] || [dict get $MaxTimestamps $to] < $ts} {
                dict set MaxTimestamps $to $ts
            }
            dict unset MaxTimestamps $from
        }
        if {[dict exists $Shown $from]} {
            set held [dict get $Shown $from]
            if {![dict exists $Shown $to] || [dict get $Shown $to] < $held} {
                dict set Shown $to $held
            }
            dict unset Shown $from
        }
    }

    # A view whose row the store has no more (deleted, folded or expired
    # since the host drew it) reads nothing and is no error (since 1.3.2):
    # a host says it on its own as its reader scrolls, often as a word with
    # no answer, and its error was a background one shown over whatever
    # chat was open ("no message <id> in <room>").
    tackymethod view {args} {
        set id [dict getdef $args -id ""]
        if {$id ne "" && [$client message messagestore stampOf [dict getdef $args -jid ""] $id] eq ""} return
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

    # Only a forward move, so the displayed marker goes out once: a 1:1's,
    # or in a room (since 1.2.20) one groupchat marker for the newest
    # markable message read, beside the XEP-0490 read point. A view
    # that moves nothing is still the user reading the chat here
    # (message:<ReadHere>, which mark_own_read tells for a move): a chat
    # marked unread is so no more.
    #
    # A view that moves nothing still reads what this device's own move
    # of the read point passed and left unread (after 1.2.25: a
    # mark_own_read with no mark_displayed after it, message ReadUnmarked):
    # the marker and the XEP-0490 item go out for the read point then.
    method Read {chatJid ts} {
        set readTs [dict get [$client message own_read -chat $chatJid] timestamp]
        if {$ts <= $readTs} {
            if {$readTs > 0 && [$client message ReadUnmarked $chatJid]} {
                set id [$client message messagestore idAt $chatJid $readTs]
                if {$id ne ""} { $client message mark_displayed -chat $chatJid -id $id }
            }
            $client bus publish message:<ReadHere> -jid $chatJid
            return
        }
        # By the row's id (1.3.0 took -timestamp away): a view held while
        # inactive whose row has gone since reads nothing.
        set id [$client message messagestore idAt $chatJid $ts]
        if {$id eq ""} return
        $client message mark_own_read -chat $chatJid -id $id
        $client message mark_displayed -chat $chatJid -id $id
    }

    # latest — returns ordered list of chat JIDs (verbatim, so group
    # chats carry their ?join suffix), most recent message first.
    tackymethod latest {args} {
        dict keys [$client message messagestore activity]
    }
}
