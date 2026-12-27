if 0 {
    tacky_matrix_eventsin - what comes into a chat of Megolm, opened and read
    (megolm-0 6, 7): the part `eventsin`.

    A line comes three ways: live or from the archive (Open), and again in its
    place when its key came later (DecryptInPlace). Each goes the same steps in
    the same order, and the order is what makes it safe: the session's record,
    the binding the line means (Binding), the words opened (DecryptWith),
    whether that device may have written this line here (Refusal), the
    stanza's id inside and out (NativeIdOk), the index seen once (NoteSeen).
    Then what it says becomes an ordinary stanza for the message module
    (Plaintext), with whose it is and by which key.

    A line whose key is not here stands as a placeholder and waits
    (keysin.tcl).

    The face:
      OnMessage STANZA, decryptRoom, decryptForwarded, Sealed   a stanza's ways in
      DecryptInPlace CHAT EVENT   a placeholder, its key being here; "early" where
                             the key begins after it
      Handled, PlaceholderText   a row that is no line; a placeholder's words
      TargetIsEvent CHAT EVENT   whether a line of the chat is that event
      RoomOfSession SESSION, Binding RECORD KEY, FpOf RECORD   whose a session is
      RowMxid, RowAuthor     who wrote a row

    What it holds to: an event is let in from our gateway or as one between
    accounts, by nothing it says of itself; the author is the owner of the
    session's key and nobody else; a line stands once; a relation in the clear
    alone is none; a redaction counts from the author or by the room's power.
}

tacky::type tacky_matrix_eventsin {
    option -client -readonly yes
    option -matrix -readonly yes
    option -rows -readonly yes
    option -keypool -readonly yes
    option -todevices -readonly yes
    option -verifications -readonly yes
    option -olmusers -readonly yes
    option -keysin -readonly yes
    option -eventfiles -readonly yes
    option -ownevents -readonly yes
    option -chatrooms -readonly yes
    option -sendqueue -readonly yes
    option -bridge -readonly yes

    variable client
    # The facade (matrix.tcl): everything of the module this part does not own.
    variable matrix
    # The module's rows (rows.tcl).
    variable olmrows
    # The part `pool`.
    variable keypool
    # The part `todevice`.
    variable todevices
    # The part `verification`.
    variable verifications
    # The part `users`.
    variable olmusers
    # The part keysin.
    variable keysin
    # The part eventfiles.
    variable eventfiles
    # The part ownevents.
    variable ownevents
    # The part chatrooms.
    variable chatrooms
    # The part sendqueue.
    variable sendqueue
    # The part `bridge`.
    variable bridge
    # {chat event} -> when it came: the lines that came live and wait for
    # their key, for LATE_CALL_MS. A call's event among them is no history
    # yet when it opens (OpenRow).
    variable CameLive {}

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set matrix $options(-matrix)
        set olmrows $options(-rows)
        set keypool $options(-keypool)
        set todevices $options(-todevices)
        set verifications $options(-verifications)
        set olmusers $options(-olmusers)
        set keysin $options(-keysin)
        set eventfiles $options(-eventfiles)
        set ownevents $options(-ownevents)
        set chatrooms $options(-chatrooms)
        set sendqueue $options(-sendqueue)
        set bridge $options(-bridge)
    }

    # The sender_fp of a row opened with the session record REC: the
    # sending device's Ed25519 key, or `backup` for a session restored
    # from the key backup (OnRoomKey), which names no device.
    method FpOf {rec} {
        if {[dict getdef $rec backup 0]} { return backup }
        dict get $rec ed25519
    }

    # FpOf for the line STANZA (facts F) of CHAT. The owner of the session's
    # key is proven, and is whom the line names. Whose nick it stands under
    # is the message's word alone where the room never showed us that
    # occupant (NativeAuthor's last resort: Openfire's archive keeps what the
    # sender wrote there), so a member could send another's genuine event
    # again under his own nick. Where one event is a line of two nicks, both
    # get `claimed:` before the key, but one the room showed.
    method RowFp {rec stanza chat f} {
        set fp [$self FpOf $rec]
        if {$fp eq "backup" || ![dict getdef $f native 0]
                || [xsearch $stanza -get @type] ne "groupchat" || [$self ShownJid $stanza $chat] ne ""} {
            return $fp
        }
        set nick [jid resource [xsearch $stanza -get @from]]
        set others [lmap row [$client message messagestore rowsByTarget $chat [dict get $f id]] {
            if {[RowNick $row] eq $nick} continue
            set row
        }]
        if {![llength $others]} { return $fp }
        jlog inform "matrix: one event of $chat stands under $nick and under another nick"
        foreach row $others {
            if {[dict get $row sender_fp] ne $fp || [$self ShownAs $chat [RowNick $row] \
                    [dict getdef $row occupant_id ""]] ne ""} continue
            set ts [$client message messagestore matrixRemarked $chat [dict get $row timestamp] claimed:$fp $fp]
            if {$ts ne ""} { $client message EmitMessagePatch $chat $ts }
        }
        return claimed:$fp
    }

    # The XEP-0447 share of a media event (media_of's dict): the XEP-0446
    # metadata and one <url-data/> source, the mxc with its key when
    # encrypted, which message.tcl ingests as any share's attachment. The
    # event's thumbnail (thumbnail_file, or a plain thumbnail_url) rides as
    # a XEP-0264 <thumbnail/> whose uri is its Matrix url, with
    # thumbnail_info's type, size and dimensions: message.tcl takes such a
    # uri only from a node this module made (matrix_decrypted, matrix_media)
    # and has the library fetch it (FetchThumb) rather than the host.
    proc MediaShare {m} {
        set fileKids {}
        if {[dict getdef $m thumb_url ""] ne ""} {
            set ta [dict create uri [dict get $m thumb_url]]
            if {[dict getdef $m thumb_mime ""] ne ""} { dict set ta media-type [dict get $m thumb_mime] }
            foreach {k a} {thumb_width width thumb_height height thumb_size size} {
                set v [dict getdef $m $k ""]
                if {[string is entier -strict $v] && $v > 0} { dict set ta $a $v }
            }
            lappend fileKids [Node thumbnail $ta {} "" urn:xmpp:thumbs:1]
        }
        if {[dict get $m mime] ne ""} { lappend fileKids [Node media-type {} {} [dict get $m mime]] }
        if {[dict get $m name] ne ""} { lappend fileKids [Node name {} {} [dict get $m name]] }
        foreach k {width height} {
            set v [dict get $m $k]
            if {[string is entier -strict $v] && $v > 0} { lappend fileKids [Node $k {} {} $v] }
        }
        set size [dict get $m size]
        if {[string is entier -strict $size] && $size > 0} { lappend fileKids [Node size {} {} $size] }
        set d [dict get $m duration]
        if {[string is entier -strict $d] && $d > 0} { lappend fileKids [Node length {} {} $d] }
        set src [Node sources {} [list [Node url-data [dict create target [dict get $m url]] {} "" \
            http://jabber.org/protocol/url-data]] "" urn:xmpp:sfs:0]
        set disp [expr {[dict get $m kind] eq "image" ? "inline" : "attachment"}]
        Node file-sharing [dict create disposition $disp] \
            [list [Node file {} $fileKids "" urn:xmpp:file:metadata:0] $src] "" urn:xmpp:sfs:0
    }

    # 1 for a stanza whose <event/> is megolm/0's between XMPP accounts: of
    # that namespace, a Megolm event, in a 1:1 chat (never a room's private
    # message) or a room's groupchat, and from no gateway.
    method NativeEvent {stanza} {
        set ev [EventNode $stanza]
        if {$ev eq "" || [dict getdef $ev ns ""] ne $::tacky::xmpp::client::matrix::NS} { return 0 }
        if {[xsearch $ev -get @type] ne "m.room.encrypted" || [$bridge from $stanza] ne "0"} { return 0 }
        # A gateway names its events (megolm-0 §10); one between accounts
        # names nothing.
        if {[xsearch $ev -get @id] ne "" || [xsearch $ev -get @room] ne ""} { return 0 }
        if {[xsearch $stanza -get @type] eq "groupchat"} { return 1 }
        set peer [xsearch $stanza -get @from]
        if {[$self OwnStanza $stanza]} { set peer [xsearch $stanza -get @to] }
        if {$peer eq "" || [catch {jid norm [jid bare $peer]} pb]} { return 0 }
        expr {[catch {$client muc IsKnown $pb} room] || !$room}
    }

    # Whether a stanza's <event/> is one this module opens.
    method Admits {stanza} {
        expr {[$bridge from $stanza] eq "1" || [$self NativeEvent $stanza]}
    }

    # Whether the node carries a Matrix event this module opens (Classify
    # treats it as sealed: its patches are read off what it opens to).
    method Sealed {node} {
        set ev [EventNode $node]
        if {[ToDeviceNode $node] ne ""} { return 1 }
        expr {$ev ne "" && [string trim [xsearch $ev -get body]] ne "" && [$self Admits $node]}
    }

    # From the message chain: the gateway's <sent/>, and every message with
    # an <event/> (a DM's, ours through a carbon) opened and handed to
    # message.tcl; 1 when claimed.
    method OnMessage {stanza} {
        # A to-device message between accounts (megolm-0 §3), or ours come
        # back as an error: no row.
        if {[ToDeviceNode $stanza] ne ""} { return [$todevices OnNativeToDevice $stanza] }
        # Our claim service's word of the pool keys it handed out (§4.1).
        set claimed [xsearch $stanza claimed -ns $::tacky::xmpp::client::matrix::NSM -get node]
        if {$claimed ne "" && [$keypool OnClaimed $stanza $claimed]} { return 1 }
        if {[xsearch $stanza -get @type] eq "error"} { return 0 }
        if {[xsearch $stanza sent -ns $::tacky::xmpp::client::matrix::NS -get node] ne ""} {
            set sent [$bridge sent $stanza]
            if {[llength $sent]} { $sendqueue OnSent {*}$sent }
            return 1
        }
        set ev [EventNode $stanza]
        if {$ev eq "" || [$self Unread $stanza]} { return 0 }
        # An <event/> from anyone but a gateway of ours is no Matrix event:
        # message.tcl takes the stanza as any other (the stranger rule and
        # all), its <event/> unopened (AUDIT-B B3).
        if {![$self Admits $stanza]} {
            jlog debug "matrix: an <event/> from [xsearch $stanza -get @from], no gateway of ours, left unopened"
            return 0
        }
        if {[catch {$self Open $stanza live} node opts]} { set node [$client message Unopened $stanza $node $opts] }
        if {$node ne ""} { $client message OnMessage $node }
        return 1
    }

    # A room's groupchat stanza (muc.tcl, before OMEMO's): opened, or "".
    method decryptRoom {room stanza} {
        if {[EventNode $stanza] eq "" || [$self Unread $stanza] || ![$self Admits $stanza]} { return $stanza }
        $self Open $stanza room
    }

    # An archived stanza (message.tcl Classify): opened, or "" to drop.
    method decryptForwarded {node {ts ""}} {
        # Opened already (the live chain hands message.tcl the node this
        # module made, a placeholder with its <event/> among them): as it is.
        if {[dict exists $node matrix_decrypted]} { return $node }
        if {[ToDeviceNode $node] ne ""} {
            $todevices OnNativeToDevice $node
            return ""
        }
        if {[EventNode $node] eq "" || [$self Unread $node] || ![$self Admits $node]} { return $node }
        if {[xsearch $node -get @type] eq "error"} { return $node }
        $self Open $node archive
    }

    # 1 with Megolm off: the event STANZA carries is left as it came. That its
    # chat is encrypted is kept all the same, of the gateway's word alone, so
    # that nothing is written there in the clear.
    method Unread {stanza} {
        if {[$matrix Enabled]} { return 0 }
        if {[xsearch $stanza -get @type] ne "error"
                && [xsearch [EventNode $stanza] -get @type] in {m.room.encrypted m.room.encryption}
                && [$bridge from $stanza] eq "1"} {
            $chatrooms ChatEncrypts [$self ChatOfStanza $stanza]
        }
        return 1
    }

    # The chat a room event belongs to: a room's ?join chat, else the
    # peer's bare JID (ours to the gateway for our own carbon).
    method ChatOfStanza {stanza} {
        set from [xsearch $stanza -get @from]
        if {[xsearch $stanza -get @type] eq "groupchat"} {
            return [jid norm [jid bare $from]]?join
        }
        set me [jid norm [jid bare [$client cget -jid]]]
        if {![catch {jid norm [jid bare $from]} f] && $f eq $me} {
            return [jid norm [jid bare [xsearch $stanza -get @to]]]
        }
        return [jid norm [jid bare $from]]
    }

    # The event's id, room, sender and type, and its content typed.
    method EventFacts {stanza ev} {
        set f [dict create type [xsearch $ev -get @type] id [xsearch $ev -get @id] \
            room [xsearch $ev -get @room] sender [xsearch $ev -get @sender] \
            redacts [xsearch $ev -get @redacts] content ""]
        if {[dict get $f room] eq ""} {
            dict set f room [xsearch $stanza x -ns p1:matrix -get @room_id]
        }
        set text [string trim [xsearch $ev -get body]]
        if {$text ne ""} { dict set f content [::tacky::xmpp::matrix::jparse $text] }
        return $f
    }

    # One stanza with an <event/> opened: a plaintext message for
    # message.tcl (marked matrix_decrypted, with an origin-id of the event id),
    # a placeholder (matrix_unreadable), the stanza unchanged (a plain
    # message, its event id added), or "" for what is no row (verification,
    # membership, encryption state, a redaction applied here).
    method Open {stanza ctx} {
        set ev [EventNode $stanza]
        if {[catch {$self EventFacts $stanza $ev} f]} {
            jlog inform "matrix: an event with no JSON dropped: $f"
            return ""
        }
        set chat [$self ChatOfStanza $stanza]
        set native [$self NativeEvent $stanza]
        if {$native} {
            set oid [xsearch $stanza origin-id -ns urn:xmpp:sid:0 -get @id]
            if {$oid eq ""} { set oid [xsearch $stanza -get @id] }
            set f [$self NativeFill $stanza $chat $f $oid]
            if {$f eq ""} {
                jlog inform "matrix: a Megolm event in $chat with no id or no room dropped"
                return ""
            }
            # (Its row follows the room's own news, OnMucMembers, and every
            # send: a line read has nothing to add to it.)
            if {[$chatrooms RoomOf $chat] ne [dict get $f room] || ![$olmrows Has room/[dict get $f room]]} {
                $chatrooms TakeNative $chat
            }
        }
        set room [dict get $f room]
        # A room id is the chat's own: an event naming a room another chat
        # holds changes nothing (AUDIT-B B3: room state was keyed by the id
        # alone).
        if {$room ne "" && ![$chatrooms RoomIsChats $room $chat]} {
            jlog inform "matrix: an event in $chat names a room of another chat; dropped"
            return ""
        }
        # Every room gets its row with its chat (a row an older build wrote
        # without it gets it), a second room of a chat too: a Matrix user's
        # second DM with us comes to the same JID. The chat keeps its first
        # room for sending; a second one's row is `alt`, which Load does not
        # take as the chat's room (an encrypted DM must not give way to a
        # plain one after a restart). The gateway's <room-info/> answer
        # (TakeRoomInfo) names the chat's room whatever this says.
        if {$room ne ""} {
            set first [$chatrooms RoomOf $chat]
            if {$first eq ""} {
                $chatrooms RoomIs $chat $room
                set first $room
            }
            set r [$olmrows Get room/$room]
            if {$r eq "" || [dict getdef $r jid ""] eq ""} {
                if {$r eq ""} {
                    set r [dict create direct [expr {![string match {*\?join} $chat]}] \
                        encrypted 0 algorithm "" members {}]
                    if {$native} {
                        dict set r native 1
                        dict set r members [dict get [$chatrooms NativeFacts $chat] members]
                    }
                }
                dict set r jid [Bare $chat]
                if {$first ne $room} { dict set r alt 1 }
                $olmrows Put room/$room $r
            }
        }
        if {$room eq ""} { set room [$chatrooms RoomOf $chat] }
        set etype [dict get $f type]
        set content [dict get $f content]
        if {$etype ne "m.room.encrypted"} {
            # In the clear: a gateway's alone (NativeEvent takes no other).
            return [$bridge plainEvent $chat $room $f $stanza $ctx]
        }
        if {$content eq ""} { return "" }
        # An encrypted event says the room is encrypted, whatever this
        # device had heard of it (a send must not go in clear).
        # (Between XMPP accounts only an event that opens says so: anyone
        # can send a stanza, and a chat once Megolm never goes back,
        # megolm-0 §5.1.)
        if {$room ne "" && !$native} { $chatrooms RoomEncrypts $room $::tacky::xmpp::client::matrix::MEGOLM }
        set node [$self OpenMegolm $stanza $f $chat $room $ctx]
        if {$native && $node ne "" && [dict getdef $node matrix_unreadable ""] eq ""} {
            $chatrooms NativeOpened $chat $room $f
        }
        return $node
    }

    # What an event in the clear is made of, for the bridge: a
    # verification's; the message in STANZA's place with KIDS beside its
    # routing; the share of a media event (media_of's M).
    method VerificationEvent {chat room f etype content} { $verifications SasRoom $chat $room $f $etype $content }

    method MessageOf {stanza kids} {
        Node message [dict get $stanza attrs] [concat [Kept $stanza] $kids] "" [StanzaNs $stanza]
    }

    method ShareOf {m} { MediaShare $m }

    # A Megolm event: its session found, decrypted, checked; the plaintext
    # as a message node, or a placeholder when the key is not here.
    method OpenMegolm {stanza f chat room ctx} {
        set evid [dict get $f id]
        if {[catch {::tacky::xmpp::matrix::megolm_body [dict get $f content]} b]} {
            jlog inform "matrix: a malformed Megolm event in $chat dropped: $b"
            return ""
        }
        set sid [dict get $b session_id]
        if {$room eq ""} {
            # Our own send through a carbon names no room: the session does
            # (its plaintext's room_id is still checked against it).
            set room [$self RoomOfSession $sid]
            if {$room ne ""} {
                $chatrooms RoomIs $chat $room
                set r [$olmrows Get room/$room]
                if {$r ne "" && [dict getdef $r jid ""] eq ""} {
                    dict set r jid [Bare $chat]
                    $olmrows Put room/$room $r
                }
            }
        }
        $chatrooms SealedSeen $chat
        set k megolm_in/$room/$sid
        set rec [$olmrows Get $k]
        if {$rec eq ""} {
            # Waiting, by its event id (our own send through a carbon has
            # none: by its XMPP id).
            set pid [if {$evid ne ""} {string cat $evid} else {string cat [xsearch $stanza -get @id]}]
            if {$pid ne ""} { $keysin AddPending $room $sid $chat $pid [dict get $b sender_key] }
            # (Not said while a to-device message waits for the read of its
            # sender's keys: the room key is most likely that one, a
            # moment behind its event, and the row opens in place.)
            if {$pid ne "" && $ctx in {live room}} { $self WaitsLive $chat $pid }
            if {($ctx eq "live" || $ctx eq "room") && ![$todevices asking]} {
                $client emit matrix <DecryptFailed> -jid [Bare $chat] -reason no_key -code no_session \
                    -text "The key to this message has not arrived yet."
            }
            return [$self Placeholder $stanza $evid]
        }
        set rec0 $rec
        set rec [$self Binding $rec0 [KeyOfEvent $rec0 $b $f]]
        set r [$self DecryptWith $rec $b $room]
        if {[dict get $r verdict] ne "ok"} {
            if {[dict get $r code] eq "unknown_index"} {
                # An own verified device may hold the session from further back.
                set pid [if {$evid ne ""} {string cat $evid} else {string cat [xsearch $stanza -get @id]}]
                if {$pid ne ""} { $keysin AddPending $room $sid $chat $pid [dict get $b sender_key] }
            }
            $client emit matrix <DecryptFailed> -jid [Bare $chat] -reason [dict get $r verdict] \
                -code [dict get $r code] -text [dict get $r text]
            if {[dict get $r verdict] eq "crypto"} { return [$self Placeholder $stanza $evid] }
            return ""
        }
        set idx [dict get $r index]
        lassign [$self Refusal $stanza $f $chat $room $rec $idx] why text code
        if {$why eq "replay"} {
            jlog inform "matrix: a Megolm index replayed in $chat dropped"
            return ""
        }
        if {$why eq "sender" && [dict get $rec sender_key] ne [dict get $b sender_key]} {
            # Another sender than the binding's, under a sender key no
            # binding of this session is held for: the row stays a
            # placeholder, opened if the binding that sender's device brings
            # comes later (AUDIT-B B4: never dropped). Under the binding's
            # own key it is refused (below).
            $client emit matrix <DecryptFailed> -jid [Bare $chat] -reason check -code $code -text $text
            set pid [if {$evid ne ""} {string cat $evid} else {string cat [xsearch $stanza -get @id]}]
            if {$pid ne ""} { $keysin AddPending $room $sid $chat $pid [dict get $b sender_key] }
            return [$self Placeholder $stanza $evid]
        }
        if {$why ne ""} {
            $client emit matrix <DecryptFailed> -jid [Bare $chat] -reason check -code $code -text $text
            return ""
        }
        if {![$self NativeIdOk $f [dict get $r plain]]} {
            $client emit matrix <DecryptFailed> -jid [Bare $chat] -reason check -code other_id \
                -text "A message came under another id than its own."
            return ""
        }
        $self NoteSeen $k $idx $evid
        set sm [dict get $rec mxid]
        if {$sm ne "" && [dict get $rec device] ne ""} {
            set dk device/$sm/[dict get $rec device]
            set d [$olmrows Get $dk]
            if {$d ne ""} {
                # (To the minute: a commit a line is dear.)
                set now [tacky::clock milliseconds]
                if {abs($now - [dict getdef $d last_used 0]) >= 60000} {
                    dict set d last_used $now
                    $olmrows Put $dk $d
                }
            }
        }
        $self Plaintext $stanza $f $chat $room [dict get $r plain] [$self RowFp $rec $stanza $chat $f] $ctx
    }

    # Why a decrypted Megolm event may not stand as its stanza has it, as
    # {why text code} ({} when it may; CODE <DecryptFailed>'s `code`):
    # `replay` for its index seen under another event id; `sender` for a
    # sender the gateway names otherwise than the binding's, or none but
    # in our own copies (the row waits for another binding, AUDIT-B
    # B3/B4); `check` for a room bound to another chat, an event with no
    # id that is not our own carbon, or a stanza whose author (the DM's
    # peer, the room occupant, us) is not the user whose device sent the
    # room key (rule 3: the row must not show one user's words under
    # another's name).
    method Refusal {stanza f chat room rec idx} {
        set evid [dict get $f id]
        set sm [dict get $rec mxid]
        set from [xsearch $stanza -get @from]
        set me [jid norm [jid bare [$client cget -jid]]]
        set fromOwn [expr {![catch {jid norm [jid bare $from]} fb] && $fb eq $me}]
        set rr [$olmrows Get room/$room]
        if {$rr ne "" && [dict getdef $rr jid ""] ne "" && [dict get $rr jid] ne [Bare $chat]} {
            return [list check "This message names another chat's room." other_chat]
        }
        set seen [dict getdef $rec seen {}]
        if {$evid ne "" && [dict exists $seen $idx] && [dict get $seen $idx] ne $evid} {
            return [list replay "" replay]
        }
        # An index at or below the highest one the record let go is not
        # known any more: refused as a replay could not be told from it.
        set floor [dict getdef $rec seen_floor -1]
        if {$evid ne "" && ![dict exists $seen $idx] && $idx <= $floor} {
            return [list replay "" replay]
        }
        if {$evid eq "" && !$fromOwn} {
            return [list check "A message came without its event id." no_event_id]
        }
        set sender [dict get $f sender]
        if {$sender eq "" && !$fromOwn} {
            return [list sender "A message named no sender." no_sender]
        }
        if {$sender ne "" && $sm ne "" && $sender ne $sm} {
            return [list sender "A message claimed another sender than its key's." other_sender]
        }
        if {$sm eq ""} { return {} }
        if {$fromOwn} {
            set author [$olmrows OwnMxid]
        } elseif {[dict getdef $f native 0]} {
            set author [$self NativeAuthor $stanza $chat]
        } else {
            set author [$bridge authorOf $chat $from [jid resource $from]]
        }
        if {$author ne $sm} {
            return [list check "A message came under another sender's name than its key's." other_author]
        }
        return {}
    }

    # Index IDX of the inbound session at K seen as event EVID (on the row
    # as stored: an event may have opened under one of its alts).
    method NoteSeen {k idx evid} {
        set rec [$olmrows Get $k]
        if {$rec eq ""} return
        set seen [dict getdef $rec seen {}]
        if {$evid eq "" || [dict exists $seen $idx]} return
        dict set seen $idx $evid
        if {[dict size $seen] > $::tacky::xmpp::client::matrix::SEEN_MAX} {
            # The lowest index let go, the floor below which none is taken.
            set low [lindex [lsort -integer [dict keys $seen]] 0]
            set seen [dict remove $seen $low]
            if {$low > [dict getdef $rec seen_floor -1]} { dict set rec seen_floor $low }
        }
        dict set rec seen $seen
        $olmrows Put $k $rec
    }

    # The room an inbound session SID is of, "" when it is not here.
    method RoomOfSession {sid} {
        # Only the keys of SID's last part (rows' by), not every session's.
        foreach k [lsort [$olmrows by session [lindex [split $sid /] end]]] {
            if {[string range $k end-[string length $sid] end] eq "/$sid"} {
                return [string range $k 10 end-[expr {[string length $sid] + 1}]]
            }
        }
        return ""
    }

    # The inbound session record REC as the binding an event's own
    # sender_key names, when another device brought the same session id
    # (OnRoomKey's alts); REC itself otherwise.
    method Binding {rec senderKey} {
        if {$senderKey eq "" || [dict get $rec sender_key] eq $senderKey} { return $rec }
        set a [dict getdef [dict getdef $rec alts {}] $senderKey ""]
        if {$a eq ""} { return $rec }
        dict merge $rec $a
    }

    # The sender key the event F of body B names; where it names none (Matrix
    # has deprecated the field), that of the binding of the session REC which
    # a device of F's sender brought, "" for none beside the first. Whose the
    # event is stays Refusal's to judge.
    proc KeyOfEvent {rec b f} {
        set key [dict get $b sender_key]
        set sender [dict get $f sender]
        if {$key ne "" || $sender eq "" || [dict getdef $rec mxid ""] eq $sender} { return $key }
        dict for {k a} [dict getdef $rec alts {}] {
            if {[dict getdef $a mxid ""] eq $sender} { return $k }
        }
        return ""
    }

    # 1 for our own stanza (a carbon or the archive's copy of our send).
    method OwnStanza {stanza} {
        expr {![catch {jid norm [jid bare [xsearch $stanza -get @from]]} f]
            && $f eq [jid norm [jid bare [$client cget -jid]]]}
    }

    # {verdict ok plain P index I} | {verdict crypto|check code C text T},
    # C <DecryptFailed>'s `code`: session_damaged (the stored session does
    # not load), unknown_index (the session we hold starts after this
    # message: a key forwarded or shared from a later index), bad_message
    # (it does not open under the session: altered, or not Megolm),
    # other_room (its plaintext names another room).
    method DecryptWith {rec b room} {
        if {[catch {::tacky::olm inbound from_bytes [binary decode base64 [dict get $rec pickle]]} h]} {
            return [dict create verdict crypto code session_damaged text "The key to this message is damaged."]
        }
        set err [catch {::tacky::olm inbound decrypt $h [dict get $b ciphertext]} r opts]
        ::tacky::olm inbound free $h
        if {$err} {
            # The binding's STATUS for an index before the session's first
            # (vodozemac's UnknownMessageIndex, tacky_olm.h's E_STATE).
            if {[lindex [dict getdef $opts -errorcode {}] end] eq "STATE"} {
                return [dict create verdict crypto code unknown_index \
                    text "This device holds the key to later messages only, not to this one."]
            }
            return [dict create verdict crypto code bad_message text "This message could not be decrypted."]
        }
        if {[catch {::tacky::xmpp::matrix::megolm_check [encoding convertfrom utf-8 [dict get $r plaintext]] $room} p]} {
            return [dict create verdict check code other_room text "This message names another room."]
        }
        dict create verdict ok plain $p index [dict get $r index]
    }

    # The placeholder of an event whose key is not here: the stanza's
    # routing, the <event/> kept (raw_xml holds the ciphertext for the
    # decryption in place), the event id as origin-id.
    method Placeholder {stanza evid} {
        set kids [Kept $stanza]
        lappend kids [Node body {} {} $::tacky::xmpp::client::matrix::PLACEHOLDER]
        lappend kids [EventNode $stanza]
        if {$evid ne ""} { lappend kids [Node origin-id [dict create id $evid] {} "" urn:xmpp:sid:0] }
        set n [Node message [dict get $stanza attrs] $kids "" [StanzaNs $stanza]]
        dict set n matrix_decrypted 1
        dict set n matrix_unreadable matrix_key
        dict set n sender_fp ""
        return $n
    }

    # A decrypted plaintext {type content room_id} as the message it says.
    method Plaintext {stanza f chat room p senderEd ctx} {
        set etype [::tacky::xmpp::matrix::jval $p type]
        set c [::tacky::xmpp::matrix::jget $p content]
        # Some clients put an event's relation in the clear alone, where the
        # spec has it; the sealed one counts when both are there. The clear
        # one is the gateway's and the homeservers' word: it makes an edit
        # only of what its sender sealed as one (m.new_content), or they
        # could turn any new message into a correction of an earlier one.
        set rel [::tacky::xmpp::matrix::jget [dict get $f content] m.relates_to]
        if {$rel ne "" && $c ne "" && ![dict getdef $f native 0] && [::tacky::xmpp::matrix::jget $c m.relates_to] eq ""
                && ([::tacky::xmpp::matrix::jval $rel rel_type] ne "m.replace"
                    || [::tacky::xmpp::matrix::jget $c m.new_content] ne "")} {
            set c [::tacky::xmpp::matrix::jput $c m.relates_to $rel]
        }
        switch -glob -- $etype {
            m.room.message {}
            m.room.redaction {
                # A retraction between XMPP accounts rides inside Megolm
                # (megolm-0 §6): its sender's own events only (MayRedact
                # with a room that has no levels).
                # One whose key came late is applied then.
                if {[dict getdef $f native 0]} {
                    dict set f redacts [::tacky::xmpp::matrix::jval $c redacts]
                    dict set f content ""
                    dict set f sender [$olmusers MxidOfEd $senderEd]
                    $self Redaction $chat $f 1
                }
                return ""
            }
            m.reaction {
                return [$ownevents ReactionNode $stanza $f $chat $c $senderEd]
            }
            m.sticker {
                return [$self StickerNode $stanza $f $c $senderEd]
            }
            m.key.verification.* {
                if {$ctx ne "archive"} { $verifications SasRoom $chat $room $f $etype $c }
                return ""
            }
            m.call.notify - m.rtc.notification - org.matrix.msc4075.rtc.notification -
            org.matrix.msc4075.call.notify - org.matrix.msc4310.rtc.decline {
                if {$c ne ""} { $bridge callEvent $chat $room $f $etype $c $stanza $ctx }
                return ""
            }
            m.call.* {
                if {$c ne ""} { $bridge callEvent $chat $room $f $etype $c $stanza $ctx }
                return ""
            }
            default { return "" }
        }
        set msgtype [::tacky::xmpp::matrix::jval $c msgtype]
        if {$msgtype eq "m.key.verification.request"} {
            if {$ctx ne "archive"} { $verifications SasRoom $chat $room $f m.room.message $c }
            return ""
        }
        set kids [Kept $stanza]
        set mc $c
        set mshift 0
        set rel [::tacky::xmpp::matrix::jget $c m.relates_to]
        set body [::tacky::xmpp::matrix::jval $c body]
        set evid [dict get $f id]
        if {[::tacky::xmpp::matrix::jval $rel rel_type] eq "m.replace"} {
            set nc [::tacky::xmpp::matrix::jget $c m.new_content]
            if {$nc ne ""} {
                set mc $nc
                set body [::tacky::xmpp::matrix::jval $nc body]
                set msgtype [::tacky::xmpp::matrix::jval $nc msgtype]
            }
            # The event it replaces; our own devices also name our row by
            # its XMPP id, which is all a device that read our send through
            # a carbon knows it by.
            set target [::tacky::xmpp::matrix::jval $rel event_id]
            set xTarget [::tacky::xmpp::matrix::jval $c org.tacky.replaces_xmpp_id]
            if {$xTarget ne "" && ($target eq "" || ![$self TargetIsEvent $chat $target])} {
                set target $xTarget
            }
            lappend kids [Node replace [dict create id $target] {} "" urn:xmpp:message-correct:0]
        } else {
            set reply [::tacky::xmpp::matrix::jval $rel m.in_reply_to event_id]
            if {$reply ne ""} {
                $ownevents KnowOwnEvent [Bare $chat] $reply
                lappend kids [Node reply [dict create id $reply] {} "" urn:xmpp:reply:0]
                set body [StripReplyFallback $body]
            }
        }
        # A file (phase 2): its share, the body the url as any share's; a
        # media message with neither url nor file is named and no more.
        set media ""
        if {$msgtype in {m.image m.file m.audio m.video}} {
            set media [::tacky::xmpp::matrix::media_of $c]
        }
        switch -- $msgtype {
            m.text - m.notice - "" {}
            m.emote { set body "/me $body"; set mshift 4 }
            m.location {
                # A place (since 1.3.0): a XEP-0080 <geoloc/> as from an
                # XMPP peer, the body our own form of it (LocationBody);
                # one with no valid point is named as any other msgtype.
                set loc [::tacky::xmpp::matrix::location_of $c]
                if {$loc ne ""} {
                    if {[dict get $loc description] eq ""} { dict unset loc description }
                    lappend kids [GeolocNode $loc]
                    set body [LocationBody $loc]
                } else {
                    set body [string trim "\[$msgtype\] $body"]
                }
            }
            default {
                if {$media ne ""} {
                    lappend kids [MediaShare $media]
                    # Its caption (MSC2530: a body beside the filename) is
                    # the row's body, as an album's one-message caption
                    # lands; the url otherwise, as any share's.
                    set body [string trim [StripReplyFallback [dict get $media caption]]]
                    if {$body eq ""} { set body [dict get $media url] }
                } else {
                    set body [string trim "\[$msgtype\] $body"]
                }
            }
        }
        lappend kids [Node body {} {} $body]
        # Whom it names, between XMPP accounts.
        if {[dict getdef $f native 0]} {
            lappend kids {*}[$ownevents MentionKids $mc [string range $body $mshift end] $mshift]
        }
        lappend kids [Node encryption [dict create namespace $::tacky::xmpp::client::matrix::NS name Matrix] \
            {} "" $::tacky::xmpp::client::matrix::NS_EME]
        if {$evid ne ""} {
            lappend kids [Node origin-id [dict create id $evid] {} "" urn:xmpp:sid:0]
        }
        set n [Node message [dict get $stanza attrs] $kids "" [StanzaNs $stanza]]
        dict set n matrix_decrypted 1
        dict set n sender_fp $senderEd
        if {[dict exists $stanza archived]} { dict set n archived [dict get $stanza archived] }
        return $n
    }

    # An m.sticker opened (since 1.3.0): a XEP-0449 sticker row as from an
    # XMPP peer -- the picture its share (EncryptedFile or plain mxc), no
    # pack, the body its name -- or, with no well-formed picture, text
    # naming it.
    method StickerNode {stanza f c senderEd} {
        set kids [Kept $stanza]
        set m [::tacky::xmpp::matrix::sticker_of $c]
        set name [::tacky::xmpp::matrix::jval $c body]
        if {$m ne ""} {
            lappend kids [Node sticker {} {} "" urn:xmpp:stickers:0] [MediaShare $m]
            set body $name
        } else {
            set body [string trim "\[m.sticker\] $name"]
        }
        lappend kids [Node body {} {} $body]
        lappend kids [Node encryption [dict create namespace $::tacky::xmpp::client::matrix::NS name Matrix] \
            {} "" $::tacky::xmpp::client::matrix::NS_EME]
        if {[dict get $f id] ne ""} {
            lappend kids [Node origin-id [dict create id [dict get $f id]] {} "" urn:xmpp:sid:0]
        }
        set n [Node message [dict get $stanza attrs] $kids "" [StanzaNs $stanza]]
        dict set n matrix_decrypted 1
        dict set n sender_fp $senderEd
        if {[dict exists $stanza archived]} { dict set n archived [dict get $stanza archived] }
        return $n
    }

    # Whether a row of CHAT carries event id EVID.
    method TargetIsEvent {chat evid} {
        if {$evid eq ""} { return 0 }
        expr {[$client message messagestore rowByTarget $chat $evid] ne ""}
    }

    # A Matrix reply's body starts with the quote of what it answers
    # ("> <@user> ..." lines, then an empty line): gone, the reply says it.
    proc StripReplyFallback {body} {
        set lines [split $body \n]
        if {![string match "> *" [lindex $lines 0]]} { return $body }
        set i 0
        while {$i < [llength $lines] && [string match ">*" [lindex $lines $i]]} { incr i }
        if {$i < [llength $lines] && [lindex $lines $i] eq ""} { incr i }
        join [lrange $lines $i end] \n
    }

    # A placeholder decrypted in place, now its key is here (rule 2). Under
    # the same checks as the live path (OpenMegolm): the binding the event's
    # sender_key names, the gateway's sender against it, the index not seen
    # under another event. What the plaintext is decides the row: a message
    # opens in place (<Edited>); an edit or a reaction is handed to
    # message.tcl's patch path (ParsePatch: the correction's author and
    # sending key checked against its target's, as for a live one, AUDIT-B
    # B2) and the placeholder, no message of its own, is put away
    # (matrixHandled: kept, shown nowhere, <Removed>); so is one of an event
    # that is no row (a call's or a verification's, B13). Answers `early` for
    # one from before the first index of the key held.
    # An id may have more than one placeholder: each is judged by itself.
    method DecryptInPlace {chat evid} {
        set early ""
        foreach row [$client message messagestore rowsByTarget $chat $evid] {
            if {[dict get $row unreadable] ne "matrix_key"} continue
            if {[catch {$self OpenRow $chat $evid $row} r]} {
                jlog inform "matrix: a placeholder of $chat stays: $r"
            } elseif {$r eq "early"} {
                set early early
            }
        }
        return $early
    }
    # One of them, ROW.
    method OpenRow {chat evid row} {
        set rowTs [dict get $row timestamp]
        set stanza [::tacky::core::xml::parse [dict get $row raw_xml]]
        set ev [EventNode $stanza]
        if {$ev eq ""} return
        set f [$self EventFacts $stanza $ev]
        if {[$self NativeEvent $stanza]} {
            # The placeholder kept the event's id ("$" and the origin-id).
            set f [$self NativeFill $stanza $chat $f [string range $evid 1 end]]
            if {$f eq ""} return
        }
        set room [dict get $f room]
        if {$room eq ""} { set room [$chatrooms RoomOf $chat] }
        set b [::tacky::xmpp::matrix::megolm_body [dict get $f content]]
        if {$room eq ""} { set room [$self RoomOfSession [dict get $b session_id]] }
        set k megolm_in/$room/[dict get $b session_id]
        set rec0 [$olmrows Get $k]
        if {$rec0 eq ""} return
        set rec [$self Binding $rec0 [KeyOfEvent $rec0 $b $f]]
        set r [$self DecryptWith $rec $b $room]
        if {[dict get $r verdict] ne "ok"} {
            $self RowText $chat $rowTs [dict get $r text]
            return [expr {[dict get $r code] eq "unknown_index" ? "early" : ""}]
        }
        # The checks of a live event (Refusal), which a late key must not
        # bypass.
        lassign [$self Refusal $stanza $f $chat $room $rec [dict get $r index]] why text
        if {$why eq "sender" && [dict get $rec sender_key] ne [dict get $b sender_key]} {
            # Waiting again: the binding of the sender's own device may come.
            $self RowText $chat $rowTs $text
            $keysin AddPending $room [dict get $b session_id] $chat $evid [dict get $b sender_key]
            return
        }
        if {$why ne ""} {
            $self RowText $chat $rowTs [if {$why eq "replay"} {string cat "This message repeats an earlier one."} else {string cat $text}]
            return
        }
        if {![$self NativeIdOk $f [dict get $r plain]]} {
            $self RowText $chat $rowTs "This message came under another id than its own."
            return
        }
        if {[dict getdef $f native 0]} { $chatrooms NativeOpened $chat $room $f }
        $self NoteSeen $k [dict get $r index] [dict get $f id]
        set fp [$self RowFp $rec $stanza $chat $f]
        set ctx [expr {[$self WaitedLive $chat $evid] ? "live" : "inplace"}]
        set node [$self Plaintext $stanza $f $chat $room [dict get $r plain] $fp $ctx]
        if {$node eq ""} {
            $self Handled $chat $rowTs
            return
        }
        if {[xsearch $node reactions -ns urn:xmpp:reactions:0 -get node] ne ""
                || [xsearch $node replace -ns urn:xmpp:message-correct:0 -get node] ne ""} {
            set v [$client message ParsePatch $chat $node $rowTs [list "" "" [dict get $f id]]]
            switch -- [dict getdef $v verdict ""] {
                reaction {
                    $self Handled $chat $rowTs
                    $client message ApplyReactionVerdict $chat $v
                    return
                }
                edit {
                    $self Handled $chat $rowTs
                    $client message ApplyEditVerdict $chat $v
                    return
                }
                drop {
                    $self Handled $chat $rowTs
                    return
                }
            }
            # A correction its sender may not make: what it says is shown as
            # that sender's own message, as on the live path.
        }
        set body [xsearch $node body -get body]
        set replyId [xsearch $node reply -ns urn:xmpp:reply:0 -get @id]
        # A place or a sticker it opened to (since 1.3.0) on the row too.
        set columns [dict create location [ParseLocation $node $body] \
            sticker [expr {[xsearch $node sticker -ns urn:xmpp:stickers:0 -get node] ne ""}] \
            mentions [$client message MessageMentions $chat $node $body {}]]
        set ts [$client message messagestore matrixOpened $chat $rowTs $body \
            $fp [::tacky::core::xml::write $node] $replyId $columns]
        if {$ts ne ""} {
            # A file's share: its attachment on the row too.
            set atts [ExtractSfsAttachments $node $body]
            if {[llength $atts]} {
                set atts [$eventfiles TakeThumbs $chat $atts [xsearch $stanza -get @from] \
                    [dict getdef $row occupant_id ""] $evid [dict get $row from_jid]]
                $client message messagestore setP2pRow $chat $ts -attachments $atts
            }
            if {[$client message MentionsMe $chat $body [dict get $row own_id] [dict get $row from_resource] \
                    [dict get $columns mentions] $replyId]} {
                $client message messagestore setMentionsMe $chat $ts 1
            }
            $client message EmitMessagePatch $chat $ts
        }
    }

    method WaitsLive {chat evid} {
        set now [tacky::clock milliseconds]
        set CameLive [dict filter $CameLive script {k at} {
            expr {$now - $at < $::tacky::xmpp::client::matrix::LATE_CALL_MS}
        }]
        dict set CameLive [list $chat $evid] $now
    }
    # Whether it came live, LATE_CALL_MS ago at most; asked once.
    method WaitedLive {chat evid} {
        set at [dict getdef $CameLive [list $chat $evid] ""]
        dict unset CameLive [list $chat $evid]
        expr {$at ne "" && [tacky::clock milliseconds] - $at < $::tacky::xmpp::client::matrix::LATE_CALL_MS}
    }

    # A placeholder that opened to no message of its own (an edit, a
    # reaction, a call's or a verification's event): kept, shown nowhere.
    method Handled {chat ts} {
        if {[$client message messagestore matrixHandled $chat $ts] ne ""} {
            $client emit message <Removed> -jid $chat -timestamp $ts
        }
    }

    # A placeholder's body says why it stays unread.
    method PlaceholderText {chat evid text} {
        foreach row [$client message messagestore rowsByTarget $chat $evid] {
            if {[dict get $row unreadable] eq "matrix_key"} { $self RowText $chat [dict get $row timestamp] $text }
        }
    }
    method RowText {chat ts text} {
        set ts [$client message messagestore matrixPlaceholderText $chat $ts $text]
        if {$ts ne ""} { $client message EmitMessagePatch $chat $ts }
    }

    # m.room.redaction: the row it names is retracted, what it said kept as
    # its revision (rule 1) -- when the redactor may (AUDIT2 L4/B18: the
    # gateway forwards a redaction of an event it does not hold unjudged):
    # the row's own sender, or a member at the room's redact level per its
    # last <room-info/>, asked again first when it is five minutes old or
    # says no levels. A reaction event the same way, its sender for the
    # row's.
    method Redaction {chat f {asked 0}} {
        set target [dict get $f redacts]
        if {$target eq "" && [dict get $f content] ne ""} {
            set target [::tacky::xmpp::matrix::jval [dict get $f content] redacts]
        }
        if {$target eq ""} return
        set redactor [dict get $f sender]
        set room [dict get $f room]
        if {$room eq ""} { set room [$chatrooms RoomOf $chat] }
        if {[$olmrows Has reactev/$target]} {
            # A reaction event of this chat's only (the id was looked up
            # across every chat, AUDIT-B B3).
            set re [$olmrows Get reactev/$target]
            set rc [dict getdef $re chat ""]
            if {$rc ne "" && $rc ne [Bare $chat]} return
            set author [dict getdef $re mxid ""]
            set undo [list $ownevents Unreact $chat $target]
        } else {
            set row [$client message messagestore rowByTarget $chat $target]
            if {$row eq ""} {
                jlog debug "matrix: a redaction of an event not here ($target in $chat)"
                return
            }
            if {[dict get $row retracted]} return
            set author [$self RowMxid $chat $row]
            set undo [list $self RetractRow $chat [dict get $row timestamp]]
        }
        switch -- [$self MayRedact $room $redactor $author $asked] {
            1 { {*}$undo }
            0 {
                jlog inform "matrix: a redaction of $target in $chat by $redactor refused: not its sender, under the room's redact level"
            }
            ask {
                $chatrooms RoomInfo $chat [mymethod OnRedactionRoomInfo $chat $f]
            }
        }
    }

    # RoomInfo's answer (whatever it was) for a redaction waiting on it: the
    # redaction judged again with the room's facts as they are now.
    method OnRedactionRoomInfo {chat f args} {
        $self Redaction $chat $f 1
    }

    # The row at TS retracted, and said so.
    method RetractRow {chat ts} {
        set ts [$client message Retract $chat $ts]
        if {$ts ne ""} { $client message EmitRetracted $chat $ts }
    }

    # Whether REDACTOR may take back what AUTHOR wrote in ROOM: its author,
    # and nobody else between XMPP accounts; in a room of the bridge's whom
    # that lets (`mayRedact`). 1, 0, or `ask`: the room's facts are not here,
    # or old (ASKED 1: they have been asked for).
    method MayRedact {room redactor author asked} {
        if {$redactor eq ""} { return 0 }
        if {$author ne "" && $redactor eq $author} { return 1 }
        if {$room eq "" || [RowOurs [$olmrows Get room/$room]]} { return 0 }
        $bridge mayRedact $room $redactor $asked
    }

    # The MXID a row was sent by: ours for our own, the user whose device sent
    # it, or whom the bridge names.
    method RowMxid {chat row} {
        set from [dict get $row from_jid]
        set me [jid norm [jid bare [$client cget -jid]]]
        if {![catch {jid norm [jid bare $from]} fb] && $fb eq $me} { return [$olmrows OwnMxid] }
        if {[$bridge claims $chat] eq "0"} {
            # Between XMPP accounts: the user of the device that sent it.
            return [$olmusers MxidOfEd [dict getdef $row sender_fp ""]]
        }
        $bridge authorOf $chat $from [dict get $row from_resource]
    }

    # Who wrote a row whose sender_fp names no device: RowMxid at a gateway;
    # between XMPP accounts by its JID, or by the one the room showed.
    method RowAuthor {chat row} {
        if {[$bridge claims $chat] ne "0"} { return [$self RowMxid $chat $row] }
        set real [dict get $row from_jid]
        if {[string match {*\?join} $chat] || [RoomShaped [Bare $chat]]} {
            set real [$self ShownAs $chat [RowNick $row] [dict getdef $row occupant_id ""]]
        }
        if {$real eq "" || [catch {jid norm [jid bare $real]} b]} { return "" }
        $olmusers MxidOfJid $b
    }

    # The real JID the room itself showed for the occupant who wrote STANZA,
    # "" for none.
    method ShownJid {stanza chat} {
        $self ShownAs $chat [jid resource [xsearch $stanza -get @from]] \
            [xsearch $stanza occupant-id -ns urn:xmpp:occupant-id:0 -get @id]
    }

    method ShownAs {chat nick occ} {
        set room [Bare $chat]
        set real ""
        if {$occ ne ""} { catch {set real [$client muc OccupantJid $room $occ]} }
        if {$real eq ""} { catch {set real [$client muc RealJid $room $nick]} }
        return $real
    }

    # The user id of who wrote a native stanza: ours for our own copy, a 1:1
    # peer's by its JID, a room occupant's by the real JID the room shows
    # for it (in the stanza, among the occupants, or by its occupant id).
    method NativeAuthor {stanza chat} {
        set from [xsearch $stanza -get @from]
        if {[xsearch $stanza -get @type] ne "groupchat"} {
            if {[catch {jid norm [jid bare $from]} fb]} { return "" }
            return [$olmusers MxidOfJid $fb]
        }
        # The room's own word first: the occupant list, which the room's
        # presence set (the occupant id's real JID, the room's stamp that
        # outlives a nick, then the nick's). The stanza's <x muc#user><item
        # jid/> only after them (an archived message whose author left): it
        # is what the sender wrote unless the room strips it, and taken
        # first it let a member show another member's genuine event under
        # its own nick (FR13 C6; what is left of that, RowFp).
        set real [$self ShownJid $stanza $chat]
        if {$real eq ""} { set real [xsearch $stanza x -ns http://jabber.org/protocol/muc#user item -get @jid] }
        if {$real eq "" || [catch {jid norm [jid bare $real]} rb]} { return "" }
        $olmusers MxidOfJid $rb
    }

    # The facts of an event between XMPP accounts, which nothing in the
    # stanza names (megolm-0 §5, §6): its id "$" and the origin-id OID, its
    # room the chat's own, its sender whoever the stanza is from; "" when
    # the chat is no room or OID no id.
    method NativeFill {stanza chat f oid} {
        set room [$chatrooms NativeRoomId $chat]
        set evid [::tacky::xmpp::megolm::event_id $oid]
        if {$room eq "" || $evid eq ""} { return "" }
        dict set f id $evid
        dict set f room $room
        dict set f sender [if {[$self OwnStanza $stanza]} {$olmrows OwnMxid} else {$self NativeAuthor $stanza $chat}]
        dict set f native 1
        dict set f oid $oid
        dict set f redacts ""
        return $f
    }

    # Whether a native event's plaintext names the stanza it rode on
    # (megolm-0 §6: a ciphertext put under another id is not that event);
    # 1 for an event that is none.
    method NativeIdOk {f plain} {
        if {![dict getdef $f native 0]} { return 1 }
        expr {[::tacky::xmpp::matrix::jval $plain content net.process-one.xmpp-id] eq [dict get $f oid]}
    }
}
namespace eval ::tacky_matrix_eventsin { namespace path [list ::tacky_matrix {*}[namespace path]] }
