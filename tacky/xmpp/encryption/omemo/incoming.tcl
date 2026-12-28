if 0 {
    tacky_omemo_incoming - a live message's gates, and what waits to be
    read: the OMEMO module's part `incoming`.

    OnMessage takes every live one-to-one <message/> before message.tcl: it
    drops our own echo, holds back a stranger's, decrypts and hands on. A
    key exchange from a device its owner's list does not name is held while
    the list is read again, at most UNLISTED_HOLD_MS (HoldUnlisted). A
    message whose sender's key is on its way is shown as waiting and read
    again (KeyWait).

    The checks it keeps: a stranger the user shuts out is dropped before
    anything of the message is read or asked for (StrangerBlocked); a held
    message is read again once, and opened as an unlisted device's, or
    refused, if the list still does not name the device (strays.tcl).

    At the connection's end what is held is read against the list as it was
    (ReplayAllUnlisted); what waits for a key lives on.
}

tacky::type tacky_omemo_incoming {
    option -client -readonly yes
    option -omemo -readonly yes

    variable client
    # The facade (omemo.tcl): everything of the module this part does not own.
    variable omemo

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set omemo $options(-omemo)
    }

    destructor {
        dict for {- token} $HeldUnlistedTimer { tacky::clock after cancel $token }
    }

    # {jid profile} -> the live 1:1 messages held while the list is read
    # again because a key exchange came from a device it did not name
    # (DispatchDecrypt): {stanza encNode relayed key} each, in arrival order,
    # read again once the list is in (ReplayUnlisted). Each is kept in the
    # store (module HELD_UNLISTED, under its key) from the burst that acks it
    # until it is read, so one held as the app dies is read by the next
    # process (LoadHeldUnlisted). One process has the account's store open for
    # a stream, as the sessions in it demand: the call tier has no key to it.
    # Should a second one all the same, a message whose row is gone was read
    # by the other (ReadHeldUnlisted). In no backup (backup.tcl keeps the
    # modules it names): it is sealed for this device's sessions.
    variable HeldUnlisted {}
    typevariable HELD_UNLISTED omemo_held
    variable HeldUnlistedSeq 0
    # {jid profile} -> the timer that bounds the wait (UNLISTED_HOLD_MS).
    variable HeldUnlistedTimer {}
    # {jid profile} -> ListReads as the last of them came.
    variable HeldUnlistedReads {}
    # 1 while a held message is read again: it is not held twice.
    variable ReplayingUnlisted 0
    # {jid device} -> 1: the devices a message waits for (KeyWait).
    variable KeyWaits {}

    # From client.tcl's message chain: 1 when the stanza was OMEMO, or
    # encrypted in a way we cannot read; the plaintext message made of it goes
    # to tacky_message directly.
    method OnMessage {stanza} {
        set accountJid [$omemo AccountJid]
        set Device [$omemo DeviceId]
        # A bounce is our own message back with the server's complaint: read
        # as the peer's it would name a device that does not exist and heal
        # against a bundle that is not there. It is message.tcl's (the failed
        # send).
        if {[xsearch $stanza -get @type] eq "error"} { return 0 }
        set encNode [$omemo FindEncrypted $stanza]
        # No ratchet (a build without OMEMO, protocols.mk WITH_OMEMO=0, since
        # 1.3.0): an OMEMO message is what a client without OMEMO makes of
        # it, the foreign-encryption notice, and nothing of it is read.
        if {$encNode ne "" && ![$omemo HaveExtension]} {
            $client message OnMessage [$omemo SynthesiseUnreadable $stanza [dict get $encNode ns] OMEMO]
            return 1
        }
        if {$encNode eq ""} {
            set foreign [$omemo ForeignEncryption $stanza]
            if {$foreign eq ""} { return 0 }
            lassign $foreign ns name
            jlog debug "OMEMO: a message from [xsearch $stanza -get @from] encrypted with $name ($ns), unreadable here"
            $client message OnMessage [$omemo SynthesiseUnreadable $stanza $ns $name]
            return 1
        }
        set sid [xsearch $encNode header -get @sid]
        set from [xsearch $stanza -get @from]
        set peerJid [$omemo SenderOf $from]
        # A room's private message is its occupant's (RoomSender), never the
        # room's own JID's. Its client encrypts it with the sessions of its
        # 1:1 chat with us, so it is read as a 1:1 message; the plaintext
        # still goes to the room/nick chat (message.tcl PeerChat).
        set room [$self PmRoom $stanza]
        # The stranger rule (message.tcl StrangerBlocked) applies before
        # anything is read: decrypting would build a session, write a trust
        # row, and answer or heal on the wire, each confirming this device to
        # whoever sent it. The sealed message goes to message.tcl, which drops
        # it and tells <Blocked> once. Our own copies are never a stranger's;
        # a room's private message is judged by the room.
        if {$room eq "" && $peerJid ne $accountJid && [$self StrangerBlocked $peerJid $stanza]} {
            jlog debug "OMEMO: <encrypted/> from $peerJid not read: no subscription and messages_from_strangers is off"
            $client message OnMessage $stanza
            return 1
        }
        # No device id to open it with, but a message the sender meant us to
        # see does not vanish with a log line: the `malformed` placeholder, a
        # room's private message told under the occupant's room JID.
        if {![isWireId $sid] || $sid <= 0} {
            jlog warn "OMEMO: invalid sid '$sid'; a placeholder in its place" -stanza $stanza
            $omemo Failure $stanza [Malformed $encNode] [if {$room ne ""} {string cat $from} else {string cat $peerJid}] $room
            return 1
        }
        if {![$omemo IdentityLoaded]} {
            # No identity yet (a new account still reading its lists, or no
            # ratchet): nothing is keyed for this device.
            jlog warn "OMEMO: no identity yet; message not for this device" -stanza $stanza
            $omemo Failure $stanza [Failed not_for_us "" [profileOf $encNode] $sid] $peerJid
            return 1
        }
        if {$room ne ""} {
            set peerJid [$omemo RoomSender $room $stanza 0]
            if {$peerJid eq ""} {
                $omemo Failure $stanza [Failed unknown_sender "" [profileOf $encNode] $sid] $from $room
                return 1
            }
        }
        # The server's echo of our own stanza; our other devices' carbons have
        # their own sid and are read like a peer's.
        if {$peerJid eq $accountJid && $sid == $Device} {
            jlog debug "OMEMO drop: reflected own stanza (sid=$sid)"
            return 1
        }
        $self DispatchDecrypt $stanza $encNode $peerJid [expr {$room ne ""}]
        return 1
    }

    # When a live message was sent, in seconds, as far as we can vouch: its
    # <delay/> when the party that may stamp it did (message.tcl
    # TrustedStamp), else 0, now. A peer's own stamp would date a device's
    # last activity wherever the peer liked.
    method SentAt {chatJid stanza} {
        if {[catch {$client message stamps trusted $chatJid $stanza} us] || ![string is wide -strict $us]} {
            return 0
        }
        return [expr {$us / 1000000}]
    }

    # The room a 1:1 message comes from as a private message (from
    # room@service/nick of a room we know), or "".
    method PmRoom {stanza} {
        set accountJid [$omemo AccountJid]
        if {[xsearch $stanza -get @type] eq "groupchat"} { return "" }
        set from [xsearch $stanza -get @from]
        if {$from eq "" || ![jid valid $from] || [jid resource $from] eq ""} { return "" }
        set room [roomOf [jid bare $from]]
        if {$room eq "" || $room eq $accountJid || ![$omemo PmRoomIs $room]} { return "" }
        return $room
    }

    # Whether message.tcl's stranger rule drops a 1:1 stanza from $peerJid; a
    # client without the rule (a test's stand-in) has none.
    method StrangerBlocked {peerJid stanza} {
        tacky_stranger $client $peerJid $stanza
    }

    # A live 1:1 message's <encrypted/> opened (DoDecrypt), and what it said
    # handed to tacky_message; a failure is told as <DecryptFailed> too. One
    # that was held is read against the list as read since it came.
    method DispatchDecrypt {stanza encNode peerJid {relayed 0}} {
        set p [profileOf $encNode]
        if {[catch {$omemo DoDecrypt $encNode $peerJid 0 [$self SentAt $peerJid $stanza] \
                [$omemo ExpectedTo $stanza $peerJid] 0 [$omemo NoticeChatOf $stanza $peerJid] $relayed \
                [if {!$relayed} { $self UnlistedMay $stanza $peerJid $p [if {$ReplayingUnlisted} {
                    dict getdef $HeldUnlistedReads [list $peerJid $p] ""}] [if {$ReplayingUnlisted} {string cat room} else {string cat 1}] }]} r opts]} {
            $client message OnMessage [$client message Unopened $stanza $r $opts $peerJid]
            return
        }
        if {$r eq ""} {
            jlog warn "OMEMO: malformed <encrypted/>; a placeholder in its place" -stanza $stanza
            set r [Malformed $encNode]
        }
        if {!$relayed && [dict getdef $r status ""] eq "ok"
                && [$omemo SenderOf [xsearch $stanza -get @from]] eq $peerJid} {
            $omemo NoteResource [xsearch $stanza -get @from] [dict get $r dev] [$self SentAt $peerJid $stanza]
        }
        set r [$omemo Unshown $stanza $r $peerJid]
        set kind [dict get $r kind]
        if {$kind in {keytransport duplicate dropped}} {
            jlog debug "OMEMO $kind from $peerJid/[dict get $r dev]"
            return
        }
        if {[$self HoldUnlisted $stanza $encNode $peerJid $relayed $r]} return
        if {[$self KeyWait $stanza $r $peerJid [expr {$ReplayingUnlisted ? "held" : ""}]]} {
            $client message OnMessage [$self Waiting $stanza $r $peerJid]
            return
        }
        if {$kind eq "decrypt_error"} { $omemo TellFailed $r $peerJid }
        set bodiless [expr {$kind eq "plaintext" && [dict get $r p] eq "v2"
            && ![dict get [dict getdef $r envelope {has_body 1}] has_body]}]
        # XEP-0450: a trust message rides in a :2 envelope; one with no body
        # is nothing for the chat.
        if {$kind eq "plaintext" && [dict get $r p] eq "v2"} {
            set tm [$omemo AtmFind [dict get $r content]]
            if {$tm ne ""} {
                if {[$omemo AtmOnce $stanza $peerJid]} {
                    $omemo AtmReceived $peerJid [dict get $r dev] $tm [$omemo AtmWhen $r $peerJid $stanza]
                }
                if {$bodiless} {
                    $omemo NoteSignal $stanza $peerJid
                    return
                }
            }
        }
        $client message OnMessage [$omemo Opened [$omemo PlainOf $stanza $r] $stanza $r $peerJid]
        # A marker or a receipt is taken before any row is looked for. Noted
        # once it was taken: one lost on the way is not hidden as read.
        if {$bodiless} { $omemo NoteSignal $stanza $peerJid }
    }

    # How Unwrap may read a one-to-one message of $jid's whose device $jid's
    # $p list may not name: {STRAY WAITS ACTS}. STRAY is strays.tcl open's:
    # `new` where that list was read since the message came, $reads being
    # ListReadsOf then ("" for one not asked about yet), and is a list; else
    # `known`, a device kept already. ACTS 1 where something beside the
    # ciphertext of $stanza is not for such a device to do (unlistedWaits),
    # and WAITS 1 where the message may wait until a list names the device:
    # $waits, or `room` for as long as there is room for it (message.tcl
    # KeyWaitRoom). What may not is read as any device's.
    method UnlistedMay {stanza jid p reads waits} {
        if {$waits eq "room"} {
            set waits [expr {![catch {$client message KeyWaitRoom $jid $stanza unlisted} room] && $room}]
        }
        set stray [if {$reads ne "" && [$omemo ListReadsOf $jid $p] > $reads
                && [$omemo ListWhole $jid $p]} {string cat new} else {string cat known}]
        list $stray $waits [unlistedWaits [lmap c [dict get $stanza children] {
            if {![outsideOk $c $p] && [dict get $c tag] ne "body"} continue
            set c
        }]]
    }

    # A live 1:1 key exchange from a device its sender's list does not name
    # (XEP-0384 §6: the list is read again, DoDecrypt) is not refused yet:
    # the list we hold may be older than the device -- read before its
    # account ever signed in, or before the device was added. The message
    # waits for that read, and is read again once it is in: opened when the
    # list names the device now, opened and marked when it does not
    # (strays.tcl), refused when no list could be read
    # (ReplayUnlisted). Not a room's message (its sender's list is read
    # only for a member of a room of ours), nor one read again already.
    # Answers 1 when held.
    method HoldUnlisted {stanza encNode peerJid relayed r} {
        if {$ReplayingUnlisted || $relayed} { return 0 }
        if {[dict get $r kind] ne "decrypt_error" || [dict get $r reason] ne "unlisted"} { return 0 }
        set p [dict get $r p]
        # With when it came, for a process that reads it later. (An error of
        # the store is the stanza's: it is not acked, and comes again.)
        set at [tacky::clock microseconds]
        set kept [format %020lld-%06d $at [incr HeldUnlistedSeq]]
        [$client store] commit [list [::tacky::core::storage::op_module_put_text \
            [$client account_id] $HELD_UNLISTED $kept [list $peerJid $p $at $stanza $encNode]]]
        jlog debug "OMEMO $peerJid/[dict get $r dev] ($p): not on the list we hold; held while it is read again"
        $self HoldForList $peerJid $p [list $stanza $encNode $relayed $kept]
        return 1
    }

    method HoldForList {peerJid p held} {
        set key [list $peerJid $p]
        set first [expr {![dict exists $HeldUnlisted $key]}]
        dict lappend HeldUnlisted $key $held
        dict set HeldUnlistedReads $key [$omemo ListReadsOf $peerJid $p]
        if {$first} {
            dict set HeldUnlistedTimer $key [tacky::clock after $::xmpp::client::omemo::UNLISTED_HOLD_MS \
                [mymethod ReplayUnlisted $peerJid $p]]
            # Joins the read DoDecrypt asked for, or asks for one; one
            # read lately (InboundListFetch) leaves it to the timer.
            $omemo InboundListFetch $peerJid $p [mymethod ReplayUnlisted $peerJid $p]
        }
    }

    # The held messages as the store has them: those of a process that died,
    # and after a burst rolled back. With no stream they wait there for the
    # next.
    method LoadHeldUnlisted {} {
        if {[catch {[$client store] module_prefix [$client account_id] $HELD_UNLISTED ""} rows]} return
        set was {}
        dict for {- held} $HeldUnlisted { foreach h $held { dict set was [lindex $h 3] $h } }
        dict for {- timer} $HeldUnlistedTimer { tacky::clock after cancel $timer }
        set HeldUnlistedTimer {}
        set HeldUnlisted {}
        if {![$omemo Online]} return
        foreach {kept value} $rows {
            if {[catch {
                lassign [encoding convertfrom utf-8 $value] jid p at stanza encNode
                dict get $stanza attrs
                dict get $encNode children
                if {$p ni $::xmpp::client::omemo::PROFILES || ![string is wide -strict $at]} { error "malformed" }
            } err]} {
                jlog warn "OMEMO: a held message in the store is not one, and goes: $err"
                catch {$self DropHeldUnlisted $kept}
                continue
            }
            if {[dict exists $was $kept]} {
                set held [dict get $was $kept]
            } else {
                # Its time is when it came, or what our server wrote on it
                # (stamps.tcl CopyStamp; no XML sets this key).
                if {![llength [xsearch $stanza delay -ns urn:xmpp:delay]]} {
                    catch {$client message ToServerClock $at} server
                    if {[string is wide -strict $server]} { set at $server }
                    dict set stanza room_stamp "[clock format [expr {$at / 1000000}] \
                        -format %Y-%m-%dT%H:%M:%S -gmt 1].[format %06d [expr {$at % 1000000}]]Z"
                }
                set held [list $stanza $encNode 0 $kept]
            }
            $self HoldForList $jid $p $held
        }
    }

    method DropHeldUnlisted {kept} {
        [$client store] commit [list [::tacky::core::storage::op_module_delete \
            [$client account_id] $HELD_UNLISTED $kept]]
    }

    # One held message read again: its key's step, its row and its going out
    # of the store are one commit (client.tcl asOne), or none of them is.
    method ReadHeldUnlisted {jid held} {
        lassign $held stanza encNode relayed kept
        if {[[$client store] module_get_text [$client account_id] $HELD_UNLISTED $kept] eq ""} return
        if {[catch {$self DispatchDecrypt $stanza $encNode $jid $relayed} err opts]} {
            if {[::tacky_messagestore::StorageError $err $opts]} { return -options $opts $err }
            jlog error "OMEMO: a held message from $jid not read again: $err"
        }
        $self DropHeldUnlisted $kept
    }

    # The store failed one of them: it is as it was, and all that are left
    # are held anew (<RolledBack>, LoadHeldUnlisted) and tried again when that
    # wait is over, for as long as the store fails: nothing waits for it, no
    # ack is held. A failure that does not pass lets it go, with a fault row.
    method HeldFailed {jid held err opts} {
        lassign $held stanza - - kept
        jlog error "OMEMO: the store failed a held message from $jid: $err"
        if {[::tacky_messagestore::StoragePasses $err $opts]} return
        catch {$client message UnsavedRow $stanza}
        if {[catch {$self DropHeldUnlisted $kept} err]} {
            jlog error "OMEMO: and it was not taken out: $err"
        }
        $self LoadHeldUnlisted
    }

    # Whether any is held: handed over by the server, and in no row yet.
    method holdsUnlisted {} { expr {[dict size $HeldUnlisted] > 0} }

    # The list a held message waited for is in, or could not be read (a
    # waiter's arguments, notify): every message held for it is read again,
    # in the order it came.
    method ReplayUnlisted {jid p args} {
        set key [list $jid $p]
        if {![dict exists $HeldUnlisted $key]} return
        set held [dict get $HeldUnlisted $key]
        dict unset HeldUnlisted $key
        if {[dict exists $HeldUnlistedTimer $key]} {
            tacky::clock after cancel [dict get $HeldUnlistedTimer $key]
            dict unset HeldUnlistedTimer $key
        }
        set ReplayingUnlisted 1
        try {
            foreach h $held {
                if {[catch {$client asOne [mymethod ReadHeldUnlisted $jid $h]} err opts]} {
                    $self HeldFailed $jid $h $err $opts
                    return
                }
            }
        } finally {
            set ReplayingUnlisted 0
        }
    }

    # Whether the message $stanza that $r says cannot be read waits for its
    # sender's device: a key exchange of a device of $jid nothing here
    # knows yet. A room's word pins no key (no_key), so its message needs
    # the device's own bundle; and a list read before the message may be
    # older than the device (unlisted), the usual case of a member who has
    # just come in. Nothing of it was read: no pre-key spent, no session
    # touched, no row made. So reading it again, later, is reading it the
    # first time, against the list and the key the sender's server gives
    # then, and a forged one is refused then as it would be now.
    # message.tcl keeps it sealed (KeyWaits there, the bounds too) and reads
    # it again at omemo:<DeviceKeyed> (KeyWaitOver) and now and then.
    # $how: "" for a message come now; held for one HoldUnlisted held;
    # wait for one read again; end for one that waits no longer.
    method KeyWait {stanza r jid {how ""}} {
        if {[dict get $r kind] ne "decrypt_error" || $how eq "end" || $jid eq ""
                || [dict get $r reason] ni $::xmpp::client::omemo::KEY_WAIT_REASONS} { return 0 }
        if {[dict get $r reason] eq "unlisted" && $how ne "" && ![dict exists $r waits]} {
            set key [list $jid [dict get $r p]]
            set reads [dict getdef $stanza omemo_reads 0]
            if {$how eq "held"} { set reads [dict getdef $HeldUnlistedReads $key 0] }
            # Read since, and it does not name the device either.
            if {[$omemo ListReadsOf {*}$key] > $reads} { return 0 }
        }
        if {$how ne "wait" && ([catch {$client message KeyWaitRoom $jid $stanza [dict getdef $r pool ""]} ok] || !$ok)} { return 0 }
        dict set KeyWaits [list $jid [dict get $r dev]] 1
        # (A room's message has its sender's list read by the room's rule.)
        if {[dict get $r reason] eq "unlisted" && [xsearch $stanza -get @type] ne "groupchat"} {
            $omemo ListReadLater $jid [dict get $r p]
        }
        return 1
    }

    # The node message.tcl files for a message that waits: a placeholder that
    # says so, the stanza as it came beside it.
    method Waiting {stanza r jid {said ""}} {
        set out [$omemo SynthesisePlain $stanza $::xmpp::client::omemo::KEY_WAIT_TEXT "" [dict get $r p]]
        dict set out omemo_waiting [dict create jid $jid \
            reads [$omemo ListReadsOf $jid [dict get $r p]] pool [dict getdef $r pool ""]]
        # What may be read as ever acts by the old rule after a while
        # (message.tcl KeyWaitActsS).
        if {[dict exists $r waits]} { dict set out omemo_waiting acts 1 }
        # A sealed signal, which is no line of the chat while it waits either.
        if {![llength [xsearch $stanza body]]} { dict set out omemo_unshown 1 }
        # Whom its own item names (roomsender AskSender).
        if {$said ne ""} { dict set out omemo_waiting said $said }
        dict set out omemo_wire [::tacky::core::xml::write $stanza]
        return $out
    }

    # A list of $jid's was read: every message that waits for one of its
    # devices.
    method KeyWaitsOver {jid} {
        dict for {slot -} $KeyWaits {
            if {[lindex $slot 0] eq $jid} { $self KeyWaitOver {*}$slot }
        }
    }

    # A device a message waits for is known now, or its owner's list was
    # read: message.tcl reads what waits for it, once this is through.
    method KeyWaitOver {jid dev} {
        set slot [list $jid $dev]
        if {![dict exists $KeyWaits $slot]} return
        dict unset KeyWaits $slot
        tacky::clock after idle [list $client bus publish omemo:<DeviceKeyed> -jid $jid -device $dev]
    }

    method ReplayAllUnlisted {} {
        foreach key [dict keys $HeldUnlisted] {
            $self ReplayUnlisted {*}$key
        }
    }
    # Whether a held message is being read again.
    method ReplayingHeld {} { return $ReplayingUnlisted }
}
# The module's procs by their bare names, as its methods call them.
namespace eval ::tacky_omemo_incoming { namespace path [list ::xmpp::client::omemo ::tacky_omemo {*}[namespace path]] }
