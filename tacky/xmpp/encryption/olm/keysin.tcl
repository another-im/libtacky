if 0 {
    tacky_matrix_keysin - the keys of others' lines: how they come, which one
    stands, and what waits for one (megolm-0 7): the part `keysin`.

    A room key comes from its sender inside Olm, from a device of our own whose
    codes were compared as a forward, or from the key backup, in this order of trust. One
    ladder says which stands (KeyOver): a session belongs to the device whose
    key it named first, and what came from that device gives way to nothing
    but the same session from an earlier index. Another device's copy under
    the same id is kept beside it (alts), and the line says which it means.

    A line with no key yet waits under its session (AddPending), and is opened
    in its place when the key comes (Opened). The key is asked of our own
    devices whose codes were compared (matrix.tcl Compared), and again, each
    time later (AskDue). What our own devices ask of us before that is kept
    and answered then (KeepAsked, AnswerAsked). A device the user only marked
    as trusted gets the new lines' keys as any verified one does, and none of
    the older.

    The face:
      start, stop            the stream came, went
      OnRoomKey, OnForwardedKey, OnKeyRequest, OnWithheld   what came inside Olm
      WaitFor, AddPending    a line that waits; Opened ROOM SESSION, its key is here
      MaybeRequest ROOM SESSION ?FORCE?, AskDue   the key asked for, where it may be
      KeyHolders             our devices that may be asked
      AnswerAsked DEV        what a device of ours asked, now that its codes are compared
      RefileSoon             the lines an older version left waiting for nothing
      SessionNames           every session here as ROOM/SESSION, sorted
      SessionOf ROOM/SESSION its record (megolm_in/), "" for none
      KnownRooms             the rooms with a row, or a line that waits, sorted

    What it holds to: a key is the session it names; a forward counts from an
    own compared device alone, a backup's copy vouches for nobody and replaces
    nothing vouched; a request is answered to an own compared device alone; a
    withheld counts from the session's sender, or from who wrote the line.

    In the store: megolm_in/, pending/, asked/, refiled, and of `account`
    asked_as (rows.tcl's head).
}

tacky::type tacky_matrix_keysin {
    option -client -readonly yes
    option -matrix -readonly yes
    option -rows -readonly yes
    option -olmsessions -readonly yes
    option -todevices -readonly yes
    option -olmusers -readonly yes
    option -bridge -readonly yes
    option -chatrooms -readonly yes
    option -eventsin -readonly yes

    variable client
    # The facade (matrix.tcl): everything of the module this part does not own.
    variable matrix
    # The module's rows (rows.tcl).
    variable olmrows
    # The part `eventsin`.
    variable eventsin
    # The part `chatrooms`.
    variable chatrooms
    # The part `olmsessions`.
    variable olmsessions
    # The part `todevice`.
    variable todevices
    # The part `users`.
    variable olmusers
    # The part `bridge`.
    variable bridge

    # 1 between start and stop.
    variable Live 0
    # Our devices whose kept requests are being answered.
    variable Answering {}
    # When the key requests of the last minute went.
    variable KeyReqs {}
    variable RefileTimer ""

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set matrix $options(-matrix)
        set olmrows $options(-rows)
        set olmsessions $options(-olmsessions)
        set todevices $options(-todevices)
        set olmusers $options(-olmusers)
        set bridge $options(-bridge)
        set chatrooms $options(-chatrooms)
        set eventsin $options(-eventsin)
    }

    destructor {
        if {$RefileTimer ne ""} { tacky::clock after cancel $RefileTimer }
    }

    method start {} { set Live 1 }
    method stop {} {
        set Live 0
        if {$RefileTimer ne ""} { tacky::clock after cancel $RefileTimer; set RefileTimer "" }
    }

    # The placeholder EVID in CHAT opened when its session is here, else
    # waiting for it.
    method WaitFor {room sid chat evid senderKey} {
        $self AddPending $room $sid $chat $evid $senderKey
        if {$room ne "" && [$olmrows Has megolm_in/$room/$sid]} { $self Opened $room $sid }
    }

    # What the key backup reads of the sessions, and where it looks for more.
    method SessionNames {} { lmap k [$olmrows Keys megolm_in/*] { string range $k 10 end } }
    method SessionOf {name} { $olmrows Get megolm_in/$name }
    method KnownRooms {} {
        set rooms [lmap k [$olmrows Keys room/*] { string range $k 5 end }]
        foreach k [$olmrows Keys pending/*] {
            set r [lindex [split [string range $k 8 end] /] 0]
            if {$r ne ""} { lappend rooms $r }
        }
        lsort -unique $rooms
    }

    # An m.room_key: the inbound session stored, bound to the device whose
    # Olm session brought it (rule 3), then its placeholders opened.
    # BACKUP 1 (matrixbackup's ImportOne, since 1.3.0): a session restored
    # from the key backup, whose session_data anyone holding the backup's
    # public key (the gateway among them) can have written. It is bound to
    # no device (its claimed keys are kept, never looked up), its rows read
    # sender_fp `backup` (FpOf) and untrusted_sender, and it never replaces
    # or downgrades a record that came over Olm or from a verified device's
    # forward; another backup copy replaces it only at a lower first index
    # (the handle's own, not the gateway's claim). Any key that came over
    # Olm or from a verified device replaces it (the Fable review of r13,
    # H1 and M6).
    method OnRoomKey {sender dev d c forwarded {backup 0}} {
        if {[::tacky::xmpp::matrix::jval $c algorithm] ne $::tacky::xmpp::client::matrix::MEGOLM} return
        set room [::tacky::xmpp::matrix::jval $c room_id]
        set sid [::tacky::xmpp::matrix::jval $c session_id]
        set key [::tacky::xmpp::matrix::jval $c session_key]
        if {$room eq "" || $sid eq "" || $key eq ""} return
        set cmd [expr {$forwarded ? "import" : "new"}]
        if {[catch {::tacky::olm inbound $cmd $key} h]} {
            jlog inform "matrix: a room key from $sender does not open: $h"
            return
        }
        if {[::tacky::olm inbound id $h] ne $sid} {
            ::tacky::olm inbound free $h
            jlog inform "matrix: a room key from $sender names another session"
            return
        }
        set senderKey [dict get $d curve25519]
        set senderEd [dict get $d ed25519]
        set senderMxid $sender
        set senderDev $dev
        if {$forwarded} {
            set senderKey [::tacky::xmpp::matrix::jval $c sender_key]
            set senderEd [::tacky::xmpp::matrix::jval $c sender_claimed_ed25519_key]
            set senderMxid ""
            set senderDev ""
            # The device the key claims, when we know it by both its keys,
            # names the sender; never for a backup's copy, which vouches for
            # nothing.
            # (The users one of whose devices has the key, in user/ row
            # order: the others find none.)
            foreach u [expr {$backup ? {} : [$olmusers UsersByCurve $senderKey]}] {
                set f [$olmusers DeviceByCurve $u $senderKey]
                if {[llength $f] && [dict get [lindex $f 1] ed25519] eq $senderEd} {
                    set senderMxid $u; set senderDev [lindex $f 0]; break
                }
            }
        }
        set first [::tacky::olm inbound first_index $h]
        set new [dict create pickle [binary encode base64 [::tacky::olm inbound to_bytes $h]] \
            sender_key $senderKey ed25519 $senderEd mxid $senderMxid device $senderDev \
            forwarded $forwarded first_index $first backup [expr {$backup ? 1 : 0}]]
        ::tacky::olm inbound free $h
        set k megolm_in/$room/$sid
        set old [$olmrows Get $k]
        if {$backup && ![$self BackupMayFile $old $senderKey $first]} {
            jlog inform "matrix: a backed-up session of $room held already from its sender or at a lower index; kept"
            return
        }
        # A vouched key over a backup's copy of the same binding: the rows
        # opened under the copy are re-marked once it is filed (Remark), as
        # are those of a forward that named a device nobody has.
        set vouched ""
        if {$old eq ""} {
            $olmrows Put $k [dict merge $new [dict create seen {} alts {}]]
        } elseif {[dict get $old sender_key] eq $senderKey} {
            # The same binding again.
            set use [$self KeyOver $old $new]
            if {$use eq ""} return
            $olmrows Put $k [dict merge $use [dict create seen [dict getdef $old seen {}] \
                alts [dict getdef $old alts {}]]]
            set vouched [Outvouched $old $use]
        } else {
            # The same session id from another device: every member that got
            # the sender's room key holds a valid copy of it, so the first
            # binding is never re-bound (Mallory re-sending Alice's key would
            # make every later event of Alice's "another sender than its
            # key's"). The other is kept beside it, keyed by its Curve25519
            # key, and an event picks the binding its own sender_key names
            # (Binding), the sender then checked against the gateway's
            # (AUDIT-B B4).
            set alts [dict getdef $old alts {}]
            set a [dict getdef $alts $senderKey ""]
            if {$a ne ""} {
                # (An alt carries its own backup mark.)
                set use [$self KeyOver $a $new]
                if {$use eq ""} return
            } elseif {[dict size $alts] >= $::tacky::xmpp::client::matrix::ALTS_MAX} {
                jlog inform "matrix: a room key from $sender for a session held already dropped (bindings full)"
                return
            } else {
                set use $new
            }
            jlog inform "matrix: a room key from $sender names a session another device brought; kept beside it"
            if {$a ne ""} { set vouched [Outvouched $a $use] }
            dict set alts $senderKey $use
            dict set old alts $alts
            $olmrows Put $k $old
        }
        $bridge keyFiled $room $sid
        $olmrows NoteUnowned $new
        set p [$olmrows Get pending/$room/$sid]
        $self Opened $room $sid
        # Our request is withdrawn once no line waits for the session: not
        # while some are from before its first index. A backup's copy leaves
        # it open: our verified devices' answer, a key they can vouch for,
        # replaces the copy (review13 R13-E2E-3).
        if {!$backup && ![$olmrows Has pending/$room/$sid]} { $self Cancel $p }
        if {$vouched ne ""} { $self Remark $room $k $senderKey $vouched }
    }

    # The sender_fp that rows opened under OLD bear and shed now that USE is
    # the binding's record, "" where they keep it.
    proc Outvouched {old use} {
        if {[dict getdef $use backup 0] || [dict getdef $use mxid ""] eq ""} { return "" }
        if {[dict getdef $old backup 0]} { return backup }
        if {[dict getdef $old forwarded 0] && [dict getdef $old mxid ""] eq ""
                && [dict get $old ed25519] ne [dict get $use ed25519]} { return [dict get $old ed25519] }
        return ""
    }

    # The record that stands when the key NEW comes for the binding whose
    # record is OLD, "" when OLD stays as it is. A backup's copy gives way to
    # any other key, and replaces none but another copy (BackupMayFile). A
    # key from its sender gives way to its own at an earlier index alone.
    # With a forward among the two, the earlier one is taken only when it is
    # provably the same session (SameRatchet), and it brings its ratchet
    # alone: whose the session is stays said by the sender's own key. Of two
    # forwards that name different Ed25519 keys for it, the one whose device
    # we know by both its keys stands, the first where that tells nothing.
    method KeyOver {old new} {
        if {[dict get $new backup] || [dict getdef $old backup 0]} { return $new }
        set oldFwd [dict getdef $old forwarded 0]
        set newFwd [dict get $new forwarded]
        set oldAt [dict getdef $old first_index 0]
        set newAt [dict get $new first_index]
        set sameEd [expr {[dict get $old ed25519] eq [dict get $new ed25519]}]
        if {!$oldFwd && !$newFwd} {
            if {$oldAt <= $newAt && $sameEd} { return "" }
            return $new
        }
        if {$newFwd} {
            if {$oldFwd && !$sameEd && [dict getdef $old mxid ""] eq "" && [dict get $new mxid] ne ""} {
                # (Its start stays the earlier of the two.)
                if {$oldAt < $newAt && [SameRatchet $old $new]} {
                    return [dict replace $new pickle [dict get $old pickle] first_index $oldAt]
                }
                return $new
            }
            if {$newAt >= $oldAt || !$sameEd || ![SameRatchet $new $old]} { return "" }
            return [dict replace $old pickle [dict get $new pickle] first_index $newAt]
        }
        # The sender's own over a forward: the forward's earlier start kept
        # when it leads to the sender's.
        if {$oldAt < $newAt && $sameEd && [SameRatchet $old $new]} {
            return [dict replace $new pickle [dict get $old pickle] first_index $oldAt]
        }
        return $new
    }

    # Whether the session record EARLY, advanced to the first index of LATE,
    # is LATE: the ratchet runs one way, so only the session itself, from
    # further back, does.
    proc SameRatchet {early late} {
        set hs {}
        try {
            foreach rec [list $early $late] {
                lappend hs [::tacky::olm inbound from_bytes [binary decode base64 [dict get $rec pickle]]]
            }
            lassign $hs e l
            set at [::tacky::olm inbound first_index $l]
            return [expr {[::tacky::olm inbound id $e] eq [::tacky::olm inbound id $l]
                && [::tacky::olm inbound first_index $e] <= $at
                && [::tacky::olm inbound export $e $at] eq [::tacky::olm inbound export $l $at]}]
        } on error {} {
            return 0
        } finally {
            foreach h $hs { ::tacky::olm inbound free $h }
        }
    }

    # The rows opened under a backup's copy of the binding SENDERKEY of the
    # session at K (or under a forward whose device nobody has), now that a
    # vouched key replaced it: their sender_fp WAS (`backup`, or the key the
    # forward named) becomes the sending device's (FpOf), for each event the
    # record saw whose row's author is the key's (Refusal's rule, which a
    # backup's copy, naming nobody, could not apply). Left as they are while
    # another binding of the session is still a backup's copy: the seen
    # events are the session's, not a binding's.
    method Remark {room k senderKey was} {
        set rec [$olmrows Get $k]
        if {$rec eq "" || [dict getdef $rec backup 0]} return
        dict for {- a} [dict getdef $rec alts {}] {
            if {[dict getdef $a backup 0]} return
        }
        set bind [$eventsin Binding $rec $senderKey]
        set fp [$eventsin FpOf $bind]
        set sm [dict get $bind mxid]
        set chats {}
        foreach j [$chatrooms JidsOf $room] { lappend chats $j $j?join }
        set n 0
        dict for {- evid} [dict getdef $rec seen {}] {
            foreach chat $chats {
                set row [$client message messagestore rowByTarget $chat $evid]
                if {$row eq "" || [dict get $row sender_fp] ne $was} continue
                if {$sm ne "" && [$eventsin RowAuthor $chat $row] ne $sm} continue
                set ts [$client message messagestore matrixRemarked $chat [dict get $row timestamp] $fp $was]
                if {$ts ne ""} {
                    incr n
                    $client message EmitMessagePatch $chat $ts
                }
            }
        }
        if {$n} { jlog inform "matrix: $n rows of $room opened from the key backup re-marked by their sender's key" }
    }

    # Whether a backup's copy of a session (sender key SENDERKEY, first index
    # FIRST, the handle's) may be filed beside or over the record OLD: only
    # where OLD holds no binding of that key, or holds a backup's copy of it
    # at a higher first index.
    method BackupMayFile {old senderKey first} {
        if {$old eq ""} { return 1 }
        if {[dict get $old sender_key] eq $senderKey} {
            set a $old
        } else {
            set a [dict getdef [dict getdef $old alts {}] $senderKey ""]
            if {$a eq ""} { return 1 }
            # An alt carries its own backup mark (Binding merges it over
            # the record's).
            if {![dict exists $a backup]} { dict set a backup 0 }
        }
        expr {[dict getdef $a backup 0] && $first < [dict getdef $a first_index 0]}
    }

    method OnForwardedKey {sender dev d c} {
        # Only from an own device whose codes were compared (rule 4).
        if {$sender ne [$olmrows OwnMxid] || ![Compared $d]} {
            jlog inform "matrix: a forwarded room key from $sender $dev refused"
            return
        }
        $self OnRoomKey $sender $dev $d $c 1
    }

    # An m.room_key_request: answered with the key, exported at its first
    # index, only to an own device whose codes were compared; any other gets
    # withheld. That of an own device not compared (yet), marked as trusted or
    # not, is kept for when it is (KeepAsked); a blocked one's is not.
    method OnKeyRequest {sender dev c} {
        set rdev [::tacky::xmpp::matrix::jval $c requesting_device_id]
        if {$dev ne "" && $rdev ne $dev} return
        if {[::tacky::xmpp::matrix::jval $c action] eq "request_cancellation" && $sender eq [$olmrows OwnMxid]} {
            $self AskedGone $rdev [::tacky::xmpp::matrix::jval $c request_id]
        }
        if {[::tacky::xmpp::matrix::jval $c action] ne "request"} return
        set body [::tacky::xmpp::matrix::jget $c body]
        set room [::tacky::xmpp::matrix::jval $body room_id]
        set sid [::tacky::xmpp::matrix::jval $body session_id]
        set k megolm_in/$room/$sid
        if {$sender eq [$olmrows OwnMxid] && $rdev eq [$olmrows OwnDevice]} return
        set d [$olmrows Get device/$sender/$rdev]
        if {![$olmrows Has $k]} return
        if {$sender eq [$olmrows OwnMxid] && [dict getdef $d trust unverified] ne "blocked"
                && ![Compared $d]} {
            $self KeepAsked $rdev $room $sid [::tacky::xmpp::matrix::jval $c request_id]
        }
        if {$d eq ""} return
        set rec [$olmrows Get $k]
        if {$sender ne [$olmrows OwnMxid] || ![Compared $d]} {
            $todevices ToDevice m.room_key.withheld [list [list $sender $rdev \
                [::tacky::xmpp::matrix::withheld $room $sid [dict get $rec sender_key] m.unauthorised]]]
            return
        }
        # A backup's copy is not forwarded: our device would take it as a
        # verified device's forward (OnForwardedKey) and vouch for it. The
        # other device restores it from the backup itself.
        if {[dict getdef $rec backup 0]} {
            $todevices ToDevice m.room_key.withheld [list [list $sender $rdev \
                [::tacky::xmpp::matrix::withheld $room $sid [dict get $rec sender_key] m.unavailable]]]
            return
        }
        set h [::tacky::olm inbound from_bytes [binary decode base64 [dict get $rec pickle]]]
        set exp [::tacky::olm inbound export $h [::tacky::olm inbound first_index $h]]
        ::tacky::olm inbound free $h
        set fwd [::tacky::xmpp::matrix::forwarded_room_key $room $sid $exp \
            [dict get $rec sender_key] [dict get $rec ed25519]]
        $olmsessions SendOlm [list $sender $rdev] m.forwarded_room_key $fwd ""
    }

    # The request of our own device DEV, not compared, for a session held
    # here: answered when it is (OwnVerified), never before. At most
    # ASKED_MAX are kept, ASKED_DEV of one device, ASKED_KEEP_MS long, the
    # oldest let go first, a tenth more than are over at a time.
    method KeepAsked {dev room sid rid} {
        if {$dev eq "" || [string first / $dev] >= 0} return
        set now [tacky::clock milliseconds]
        set ops [list [$olmrows PutOp asked/$dev/$room/$sid [dict create at $now id $rid]]]
        foreach {max pat} [list $::tacky::xmpp::client::matrix::ASKED_DEV asked/$dev/* \
                $::tacky::xmpp::client::matrix::ASKED_MAX asked/*] {
            set ks [$olmrows Keys $pat]
            if {[llength $ks] <= $max} continue
            set ages [lsort -integer -index 0 [lmap k $ks { list [dict get [$olmrows Get $k] at] $k }]]
            set drop [expr {[llength $ks] - $max + $max / 10}]
            foreach e $ages {
                lassign $e at k
                if {[incr drop -1] < 0 && $now - $at < $::tacky::xmpp::client::matrix::ASKED_KEEP_MS} break
                lappend ops [$olmrows DelOp $k]
            }
        }
        $olmrows commit $ops
    }

    # The stamp of the newest message that waits in the pending/ row K.
    method WaitsSince {k} {
        set newest 0
        foreach e [dict getdef [$olmrows Get $k] events {}] {
            set row [$client message messagestore rowByTarget {*}$e]
            if {$row ne ""} { set newest [expr {max($newest, [dict get $row timestamp])}] }
        }
        return $newest
    }

    # DEV withdrew its request ID.
    method AskedGone {dev id} {
        foreach k [$olmrows Keys asked/$dev/*] {
            if {$id ne "" && [dict get [$olmrows Get $k] id] eq $id} { $olmrows Del $k }
        }
    }

    # The codes of our device DEV are compared, since SINCE: what it asked for is
    # answered, and what waits here for a key and was not asked for since is
    # asked for anew, of it too.
    method OwnVerified {dev since} {
        $self AnswerAsked $dev
        $self AskAnew $since
        $self AskDue
    }

    # What waits for a key and was asked for before SINCE is due at once, as
    # if never asked for. With no SINCE (a session's start): when the library
    # is another version than the one that asked, or a device of ours is
    # compared now that was not asked, the account's row says which; a
    # person opens a new version, or verifies a device, and looks just then.
    method AskAnew {{since ""}} {
        set now [list [::tacky_disco::SoftwareVersion] [lsort [$self KeyHolders]]]
        lassign $now version holders
        set as [$olmrows A asked_as]
        if {$as ne $now} { $olmrows SetA asked_as $now }
        if {$since eq ""} {
            lassign $as before asked
            if {$version eq $before && ![llength [lmap d $holders { if {$d in $asked} continue; set d }]]} return
            set since [tacky::clock milliseconds]
        }
        set ops {}
        foreach k [$olmrows Keys pending/*] {
            set p [$olmrows Get $k]
            set at [dict getdef $p requested_at 0]
            if {$at >= $since || ($at == 0 && [dict getdef $p tries 0] == 0)} continue
            lappend ops [$olmrows PutOp $k [dict replace $p requested_at 0 tries 0]]
        }
        if {[llength $ops]} { $olmrows commit $ops }
    }

    # The next few kept requests of DEV answered, a pause between: the first
    # alone, whose Olm session the others go by.
    method AnswerAsked {dev} {
        if {!$Live || [dict exists $Answering $dev]} return
        set d [$olmrows Get device/[$olmrows OwnMxid]/$dev]
        if {![Compared $d]} return
        set n [expr {[llength [$olmrows Keys olm/[dict get $d curve25519]/*]]
            ? $::tacky::xmpp::client::matrix::ANSWER_BATCH : 1}]
        set ks [lrange [$olmrows Keys asked/$dev/*] 0 $n-1]
        if {![llength $ks]} return
        set old [expr {[tacky::clock milliseconds] - $::tacky::xmpp::client::matrix::ASKED_KEEP_MS}]
        foreach k $ks {
            regexp {^asked/[^/]*/([^/]*)/(.*)$} $k -> room sid
            set at [dict get [$olmrows Get $k] at]
            $olmrows Del $k
            if {$at < $old} continue
            $self OnKeyRequest [$olmrows OwnMxid] $dev \
                [::tacky::xmpp::matrix::room_key_request request "" $dev $room $sid]
        }
        dict set Answering $dev 1
        $matrix AfterDo $::tacky::xmpp::client::matrix::ANSWER_PAUSE_MS [mymethod AnswerMore $dev]
    }

    method AnswerMore {dev} {
        dict unset Answering $dev
        $self AnswerAsked $dev
    }

    # An m.room_key.withheld: the placeholders of that session say why --
    # taken only from the session's sender (a device of SENDER's owns the
    # sender key the placeholders wait under) or from ourselves (our own
    # devices answer our key requests), and in the code's own words, never
    # the peer's free text (AUDIT-B B10: anyone who knew a session id could
    # write into another's placeholders). A sender not known yet is asked
    # first (QUERIED 1 after that).
    method OnWithheld {sender c {queried 0}} {
        set room [::tacky::xmpp::matrix::jval $c room_id]
        set sid [::tacky::xmpp::matrix::jval $c session_id]
        set code [::tacky::xmpp::matrix::jval $c code]
        set k pending/$room/$sid
        set p [$olmrows Get $k]
        if {$p eq ""} return
        set sk [::tacky::xmpp::matrix::jval $c sender_key]
        set want [dict getdef $p sender_key ""]
        if {$sk ne "" && $want ne "" && $sk ne $want} {
            jlog inform "matrix: a withheld from $sender names another sender key; ignored"
            return
        }
        if {$sender ne [$olmrows OwnMxid] && $want ne ""
                && ![llength [$olmusers DeviceByCurve $sender $want]]} {
            if {!$queried} {
                $olmusers Query [list $sender] [mymethod OnWithheldQueried $sender $c]
            } else {
                jlog inform "matrix: a withheld from $sender, not the session's sender, ignored"
            }
            return
        }
        if {$sender ne [$olmrows OwnMxid] && $want eq "" && ![$self WroteWaiting $sender $p]} {
            jlog inform "matrix: a withheld from $sender, who wrote no line that waits for the session, ignored"
            return
        }
        dict set p withheld [dict create code $code reason ""]
        $olmrows Put $k $p
        set text [WithheldText $code ""]
        set word [WithheldCode $code]
        foreach e [dict getdef $p events {}] {
            lassign $e chat evid
            $eventsin PlaceholderText $chat $evid $text
            $client emit matrix <DecryptFailed> -jid $chat -reason withheld -code withheld \
                -withheld $word -text $text
        }
    }

    # Whether a line that waits in the pending/ row P is MXID's: asked where
    # its event named no sender key to know the session's sender by.
    method WroteWaiting {mxid p} {
        foreach e [dict getdef $p events {}] {
            lassign $e chat evid
            set row [$client message messagestore rowByTarget $chat $evid]
            if {$row ne "" && [$eventsin RowMxid $chat $row] eq $mxid} { return 1 }
        }
        return 0
    }

    method OnWithheldQueried {sender c ok} {
        $self OnWithheld $sender $c 1
    }

    # An m.room_key.withheld code as <DecryptFailed>'s `withheld`: the
    # spec's code as it came (m.blacklisted, m.unverified, m.unauthorised,
    # m.unavailable, m.no_olm, or one of a later spec), "" for none or for
    # anything that is no such word (peer data: letters, digits, . _ only).
    proc WithheldCode {code} {
        if {[string length $code] <= 64 && [regexp {^[A-Za-z0-9._]+$} $code]} { return $code }
        return ""
    }

    proc WithheldText {code reason} {
        set why [dict getdef {
            m.blacklisted "the sender's device has blocked this device"
            m.unverified "the sender shares keys with verified devices only"
            m.unauthorised "this device may not have the key"
            m.unavailable "the key is not available"
            m.no_olm "the sender's device has no secure channel to this device"
        } $code "the sender's device did not share it"]
        return "The key to this message was withheld: $why."
    }

    # A placeholder of chat CHAT for event EVID waiting for (room, sid).
    method AddPending {room sid chat evid senderKey} {
        set k pending/$room/$sid
        set p [$olmrows Get $k]
        if {$p eq ""} {
            # At most PENDING_MAX sessions wait per sender key in a room
            # (AUDIT-B B20: a member's random session ids filled the store
            # and fanned out key requests); the row stays a placeholder.
            set n 0
            foreach pk [$olmrows Keys pending/$room/*] {
                if {[dict getdef [$olmrows Get $pk] sender_key ""] eq $senderKey} { incr n }
            }
            if {$n >= $::tacky::xmpp::client::matrix::PENDING_MAX} {
                jlog inform "matrix: too many sessions wait for their key from one sender in $room; one more not asked for"
                # (Looked for again once some have come, Refile.)
                if {[$olmrows Get refiled] eq "1"} {
                    $olmrows Put refiled [expr {[tacky::clock milliseconds] + $::tacky::xmpp::client::matrix::REFILE_AGAIN_MS}]
                }
                return
            }
            set p [dict create events {} requested_at 0 tries 0 request_id "" sender_key $senderKey withheld ""]
        }
        set events [dict get $p events]
        if {[list $chat $evid] ni $events} { lappend events [list $chat $evid] }
        dict set p events $events
        $olmrows Put $k $p
        $self MaybeRequest $room $sid
    }

    # An m.room_key_request to our own compared devices, at most once per
    # KEYREQ_MS a session (FORCE 1: now); one that may not go yet goes with
    # AskDue.
    method MaybeRequest {room sid {force 0}} {
        set k pending/$room/$sid
        set p [$olmrows Get $k]
        if {$p eq ""} return
        # The account's key backup, when it has one, is asked too.
        $bridge keyWanted $room $sid
        if {$force} {
            dict set p requested_at 0
            dict set p tries 0
            if {$p ne [$olmrows Get $k]} { $olmrows Put $k $p }
        }
        if {[$self AskAgainAt $p] > [tacky::clock milliseconds]} return
        $self Ask $room $sid
    }

    # When the session of the pending record P may be asked for again (ms).
    method AskAgainAt {p} {
        set at [dict getdef $p requested_at 0]
        if {!$at} { return 0 }
        set n [expr {max([dict getdef $p tries 1], 1)}]
        expr {$at + ($::tacky::xmpp::client::matrix::KEYREQ_MS << min($n - 1, $::tacky::xmpp::client::matrix::KEYREQ_TRIES))}
    }

    # Our own verified devices but this one.
    method KeyHolders {} {
        set out {}
        foreach {dev d} [$olmusers DevicesOf [$olmrows OwnMxid]] {
            if {$dev eq [$olmrows OwnDevice] || ![Compared $d]} continue
            lappend out $dev
        }
        return $out
    }

    # The request written: 1, or 0 when it may not go now (no stream, nobody
    # to ask, or KEYREQ_PER_MIN of them in the last minute already).
    method Ask {room sid} {
        set now [tacky::clock milliseconds]
        set KeyReqs [lmap t $KeyReqs { if {$now - $t >= 60000} continue; set t }]
        if {!$Live || [llength $KeyReqs] >= $::tacky::xmpp::client::matrix::KEYREQ_PER_MIN} { return 0 }
        set targets [$self KeyHolders]
        if {![llength $targets]} { return 0 }
        lappend KeyReqs $now
        set k pending/$room/$sid
        set p [$olmrows Get $k]
        set rid [dict get $p request_id]
        if {$rid eq ""} { set rid [::tacky::xmpp::matrix::txn_id] }
        dict set p request_id $rid
        dict set p requested_at $now
        dict set p tries [expr {[dict getdef $p tries 0] + 1}]
        $olmrows Put $k $p
        set c [::tacky::xmpp::matrix::room_key_request request $rid [$olmrows OwnDevice] \
            $room $sid [dict get $p sender_key]]
        $todevices ToDevice m.room_key_request [lmap dev $targets { list [$olmrows OwnMxid] $dev $c }]
        return 1
    }

    # The requests due go, those never asked for first, the newest message's
    # before an older one's, then those asked for longest ago, while
    # KEYREQ_PER_MIN lets them; the next minute's go with Tick.
    method AskDue {} {
        if {!$Live || ![$olmrows KeyCount pending] || ![llength [$self KeyHolders]]} return
        set now [tacky::clock milliseconds]
        set due {}
        foreach k [$olmrows Keys pending/*] {
            set p [$olmrows Get $k]
            if {[dict getdef $p tries 0] >= $::tacky::xmpp::client::matrix::KEYREQ_TRIES
                    || [$self AskAgainAt $p] > $now} continue
            lappend due [list [dict getdef $p requested_at 0] $k 0]
        }
        if {[llength $due] > 1} {
            set due [lmap e $due {
                lset e 2 [if {[lindex $e 0]} {string cat 0} else {$self WaitsSince [lindex $e 1]}]
            }]
            set due [lsort -integer -index 0 [lsort -integer -decreasing -index 2 $due]]
        }
        foreach e $due {
            regexp {^pending/([^/]*)/(.*)$} [lindex $e 1] -> room sid
            if {![$self Ask $room $sid]} return
        }
    }

    # The key came: the request of the pending record P withdrawn.
    method Cancel {p} {
        if {$p eq "" || [dict get $p request_id] eq ""} return
        set c [::tacky::xmpp::matrix::room_key_request request_cancellation \
            [dict get $p request_id] [$olmrows OwnDevice]]
        $todevices ToDevice m.room_key_request [lmap dev [$self KeyHolders] { list [$olmrows OwnMxid] $dev $c }]
    }

    # Every placeholder of (room, sid) decrypted in place. Those from before
    # the first index of the key held go on waiting for an earlier one.
    method Opened {room sid} {
        set events {}
        set was ""
        foreach k [list pending/$room/$sid pending//$sid] {
            set p [$olmrows Get $k]
            if {$p eq ""} continue
            if {$was eq ""} { set was $p }
            $olmrows Del $k
            lappend events {*}[dict getdef $p events {}]
        }
        set early {}
        foreach e $events {
            lassign $e chat evid
            if {[catch {$eventsin DecryptInPlace $chat $evid} r]} {
                jlog inform "matrix: a placeholder of $chat stays: $r"
            } elseif {$r eq "early"} {
                lappend early $e
            }
        }
        if {[llength $early]} {
            set k pending/$room/$sid
            set p [$olmrows Get $k]
            if {$p eq ""} { set p $was }
            set held {}
            if {[$olmrows Has $k]} { set held [dict get $p events] }
            $olmrows Put $k [dict replace $p withheld "" events [lsort -unique [concat $held $early]]]
        } elseif {[llength $events]} {
            $self RefileSoon
        }
    }

    # Placeholders of the store that no pending/ row names: those an older
    # version forgot (a line from before the first index of the key it had),
    # and those over PENDING_MAX. Looked for once an account, and again after
    # a line was over the bound (REFILE_AGAIN_MS later), some way into a
    # session, a few at a time.
    method RefileSoon {} {
        set at [$olmrows Get refiled 0]
        if {!$Live || $RefileTimer ne "" || $at eq "1" || [tacky::clock milliseconds] < $at} return
        set RefileTimer [tacky::clock after $::tacky::xmpp::client::matrix::REFILE_MS [mymethod Refile]]
    }

    method Refile {} {
        set RefileTimer ""
        if {!$Live || ![$matrix Enabled] || [catch {$client message messagestore matrixWaiting} rows]} return
        $olmrows Put refiled 1
        set Refiled {}
        $self RefileNext $rows
    }

    method RefileNext {rows} {
        set RefileTimer ""
        if {!$Live} { $olmrows Put refiled 0; return }
        set n [expr {2 * $::tacky::xmpp::client::matrix::REFILE_BATCH}]
        foreach {chat ts} [lrange $rows 0 $n-1] {
            if {[catch {$self RefileOne $chat $ts} err]} {
                jlog debug "matrix: a line of $chat that waits for its key was not filed: $err"
            }
        }
        set rows [lrange $rows $n end]
        if {[llength $rows]} {
            set RefileTimer [tacky::clock after 20 [mymethod RefileNext $rows]]
        } else {
            set Refiled {}
        }
    }
    # {chat id} of the pass under way: the lines of one id are judged together.
    variable Refiled {}

    method RefileOne {chat ts} {
        set row [$client message messagestore rowAt $chat $ts]
        if {$row eq "" || [dict get $row unreadable] ne "matrix_key"} return
        set stanza [::tacky::core::xml::parse [dict get $row raw_xml]]
        set f [$eventsin EventFacts $stanza [EventNode $stanza]]
        if {[$eventsin NativeEvent $stanza]} {
            # (The placeholder kept the event's id, as DecryptInPlace has it.)
            set oid [xsearch $stanza origin-id -ns urn:xmpp:sid:0 -get @id]
            if {[string index $oid 0] eq "\$"} { set oid [string range $oid 1 end] }
            if {$oid eq ""} { set oid [xsearch $stanza -get @id] }
            set f [$eventsin NativeFill $stanza $chat $f $oid]
            if {$f eq ""} return
        }
        set b [::tacky::xmpp::matrix::megolm_body [dict get $f content]]
        set sid [dict get $b session_id]
        set room [dict get $f room]
        if {$room eq ""} { set room [$chatrooms RoomOf $chat] }
        if {$room eq ""} { set room [$eventsin RoomOfSession $sid] }
        set id [dict get $f id]
        if {$id eq ""} { set id [dict get $row own_id] }
        if {$id eq "" || [dict exists $Refiled [list $chat $id]]} return
        dict set Refiled [list $chat $id] 1
        $self WaitFor $room $sid $chat $id [dict get $b sender_key]
    }
}
namespace eval ::tacky_matrix_keysin { namespace path [list ::tacky_matrix {*}[namespace path]] }
