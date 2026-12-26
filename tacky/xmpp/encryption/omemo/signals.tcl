if 0 {
    tacky_omemo_signals - opened messages with no row of their own, known
    again: the OMEMO module's part `signals`.

    A receipt, a marker, a reaction, a correction leaves no row that would
    tell a second copy of it (a carbon, the archive) from a first, and its
    key is spent. Kept are the keys it is known by, newest first to a bound
    of each room and of all chats, in the store (module omemo_signal).

    The check it keeps: only the ids our own server, or the room, stamped
    count (SignalKeys); with none, the ciphertext's digest.
}

tacky::type tacky_omemo_signals {
    option -client -readonly yes
    option -omemo -readonly yes

    variable client
    # The facade (omemo.tcl): everything of the module this part does not own.
    variable omemo
    # The account's store and its id there (module omemo_signal).
    variable store
    variable accountId

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set omemo $options(-omemo)
        set store [$client store]
        set accountId [$client account_id]
    }

    # NODE, what the OMEMO message STANZA opened to (its result R), with the
    # keys it is known by (`omemo_opened`, on the node dict alone). Its key
    # is spent, and once the ratchet leaves its chain no copy of it opens
    # again. A message of its own is known by its row; one that changes
    # another (a correction, a retraction, a reaction, with a body or
    # without), answers a call or says nothing to show has none, so
    # message.tcl notes these keys (NoteOpened) when it has applied it, not
    # before. A copy is then neither read nor counted as unreadable
    # (SignalSeen).
    method Opened {node stanza r jid {room ""}} {
        if {[dict get $r kind] ne "plaintext"} { return $node }
        lassign [$self SignalKeys $stanza $jid $room] keys o
        if {![llength $keys]} { set keys $o }
        if {[llength $keys]} { dict set node omemo_opened $keys }
        return $node
    }

    # The keys a message is known by among the bodiless ones opened live:
    # {s ...}, the stanza-ids our server stamped (by our bare JID; an
    # archive's result says its own, message.tcl ParseResultNode), and
    # {c ...}, the sender's bare JID and OMEMO device and a digest of the
    # ciphertext, where no stanza-id does (NoteSignal): a carbon of our own
    # other device's has none of ours, nor has a live message on Openfire,
    # and an origin-id is the sender's word, which senders reuse (a counter
    # reset, a bot). {o ...}, the origin-id in the digest's place, is how
    # versions before 1.5.0-rc1 kept a bodiless one. A message of $room's: {r ...}, the room's stanza-id with
    # the sender's device beside it, so an occupant naming another's id (a
    # room that does not strip one) hides nothing but its own.
    method SignalKeys {stanza peerJid {room ""}} {
        set accountJid [$omemo AccountJid]
        set archiveId [dict getdef $stanza archive_id ""]
        if {$room ne ""} {
            set enc [$omemo FindEncrypted $stanza]
            set dev [if {$enc ne ""} {xsearch $enc header -get @sid}]
            if {![isWireId $dev] || $dev <= 0} { return [list {} {}] }
            set ids [if {$archiveId ne ""} {list $archiveId}]
            foreach sid [xsearch $stanza stanza-id -ns urn:xmpp:sid:0] {
                set by [xsearch $sid -get @by]
                set id [xsearch $sid -get @id]
                if {$id eq "" || [catch {jid norm $by} by] || $by ne $room} continue
                lappend ids $id
            }
            return [list [lmap id [lsort -unique $ids] { list r $room $id $dev }] \
                [list [list r $room [CipherDigest $enc] $dev]]]
        }
        set s {}
        if {$archiveId ne ""} { lappend s [list s $archiveId] }
        foreach sid [xsearch $stanza stanza-id -ns urn:xmpp:sid:0] {
            set by [xsearch $sid -get @by]
            set id [xsearch $sid -get @id]
            if {$id eq "" || [catch {jid norm $by} by] || $by ne $accountJid} continue
            lappend s [list s $id]
        }
        set o {}
        set oid [xsearch $stanza origin-id -ns urn:xmpp:sid:0 -get @id]
        set enc [$omemo FindEncrypted $stanza]
        set dev [if {$enc ne ""} {xsearch $enc header -get @sid}]
        if {$oid ne "" && [isWireId $dev] && $dev > 0
                && ![catch {jid norm [jid bare $peerJid]} bare]} {
            set o [list [list o $bare $oid $dev]]
        }
        set c {}
        if {[isWireId $dev] && $dev > 0 && ![catch {jid norm [jid bare $peerJid]} bare]} {
            set c [list [list c $bare $dev [CipherDigest $enc]]]
        }
        return [list $s $c $o]
    }

    proc CipherDigest {enc} {
        set text ""
        foreach p [xsearch $enc payload] { append text [dict get $p body] }
        # A payload-less element is no message; its keys then.
        if {$text eq ""} { set text [::tacky::core::xml::write $enc] }
        string range [binary encode hex [::tacky::omemo::sha256 [encoding convertto utf-8 $text]]] 0 31
    }

    # What a signal's key counts with (SIGNAL_MAX and its rooms').
    proc SignalClass {key} {
        expr {[lindex $key 0] eq "r" ? [list r [lindex $key 1]] : "chats"}
    }

    method LoadSignals {} {
        if {$SignalsLoaded} return
        set SignalsLoaded 1
        set SignalsSeen {}
        if {[catch {$store module_prefix $accountId $::xmpp::client::omemo::SIGNAL_MODULE ""} rows]} return
        foreach {key value} $rows {
            if {[string is wide -strict $value]} { dict set SignalsSeen $key $value }
        }
    }

    # A live OMEMO 2 message with no body was opened: kept by its keys, so
    # the archive's copy is not opened again (decryptForwarded).
    method NoteSignal {stanza peerJid {room ""}} {
        lassign [$self SignalKeys $stanza $peerJid $room] keys o
        # By the stanza-id when there is one; the ciphertext only for a copy
        # that has none to be known by (a carbon).
        if {![llength $keys]} { set keys $o }
        $self NoteOpened $keys
    }

    # The message known by KEYS (Opened) was applied: its copies are read no
    # more.
    method NoteOpened {keys} {
        if {![llength $keys]} return
        $self LoadSignals
        set now [tacky::clock microseconds]
        set ops {}
        foreach k $keys {
            dict set SignalsSeen $k $now
            lappend ops [::tacky::core::storage::op_module_put_text $accountId \
                $::xmpp::client::omemo::SIGNAL_MODULE $k $now]
        }
        # The oldest quarter of a class past its bound goes at once, so the
        # count (one pass) and the sort are rare: counted again only when as
        # many came as the smallest quarter holds.
        if {[incr SignalsSince [llength $keys]] >= $::xmpp::client::omemo::SIGNAL_ROOM_MAX / 4} {
            set SignalsSince 0
            foreach k [$self SignalsOver] {
                dict unset SignalsSeen $k
                lappend ops [::tacky::core::storage::op_module_delete $accountId \
                    $::xmpp::client::omemo::SIGNAL_MODULE $k]
            }
        }
        catch {$store commit $ops}
    }

    # Whether the archived $msgNode from $peerJid is a bodiless message
    # opened live (NoteSignal).
    # The keys past the bounds, the oldest first: each class down to three
    # quarters of its own, then the rooms together to theirs.
    method SignalsOver {} {
        set old [lsort -stride 2 -index 1 -integer $SignalsSeen]
        set count [dict create]
        set rooms 0
        foreach {k _} $old {
            dict incr count [SignalClass $k]
            if {[lindex $k 0] eq "r"} { incr rooms }
        }
        set drop [dict create]
        dict for {class n} $count {
            set max [expr {$class eq "chats" ? $::xmpp::client::omemo::SIGNAL_MAX
                : $::xmpp::client::omemo::SIGNAL_ROOM_MAX}]
            if {$n > $max} { dict set drop $class [expr {$n - $max * 3 / 4}] }
        }
        set out {}
        set left {}
        foreach {k _} $old {
            set class [SignalClass $k]
            if {[dict getdef $drop $class 0] > 0} {
                dict incr drop $class -1
                if {$class ne "chats"} { incr rooms -1 }
                lappend out $k
            } elseif {$class ne "chats"} {
                lappend left $k
            }
        }
        set max $::xmpp::client::omemo::SIGNAL_ROOMS_MAX
        if {$rooms > $max} { lappend out {*}[lrange $left 0 [expr {$rooms - $max * 3 / 4 - 1}]] }
        return $out
    }

    method SignalSeen {msgNode peerJid {room ""}} {
        set keys [concat {*}[$self SignalKeys $msgNode $peerJid $room]]
        if {![llength $keys]} { return 0 }
        $self LoadSignals
        foreach k $keys {
            if {[dict exists $SignalsSeen $k]} { return 1 }
        }
        return 0
    }

    # NoteSignal's rows, read at the first use.
    variable SignalsSeen {}
    variable SignalsLoaded 0
    variable SignalsSince 0
    # A burst was rolled back, and what it noted with it: read again.
    method rolledBack {} { set SignalsLoaded 0 }
}
# The module's procs by their bare names, as its methods call them.
namespace eval ::tacky_omemo_signals { namespace path [list ::xmpp::client::omemo ::tacky_omemo {*}[namespace path]] }
