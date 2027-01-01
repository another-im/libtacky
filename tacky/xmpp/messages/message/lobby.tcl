if 0 {
    tacky_message_lobby - what waits until a room has said what it is: the
    message module's part `lobby`.

    For three reasons a thing of ours may not go to a room it is written to,
    and two of them end here:
      mode   the room has us, or will, and has not said whether it is
             encrypted (a MUX room's lobby, mux-0 6.4; a room heard of by its
             bookmark alone). Nothing with content goes there; it ends with
             the room's word, or with omemo's bound on a live stream
             (CHANNEL_WAIT_MS), which fails what waits.
      away   the room said it is open, but we are out of it for now, and it
             may be a private one by the time it has us: a thing in the clear,
             an upload, waits for the join to ask it again. Its mode is known,
             and may be old; that is what sets it apart from `mode`.
      room   the room has not got us: a line waits for the join itself,
             whatever the room is. That is not here (message.tcl FlushRoomRetry).

    A line is stored as ever and waits: the module's sealing mode answers
    omemo, so its row is stamped so and parks where a channel's does; a row
    stamped in the clear before parks in RetrySend. When the room has said,
    an encrypted lobby's rows go as they are. A clear one's are judged again
    by the chat's rule, those that the wait alone stamped (`written`):
    `rejudge` for the rows, `uploadGo` for an upload, `retried` for a row
    that failed meanwhile and is sent again by the user. These three are the
    places where a row's stamp falls from omemo to the clear here, each told
    by <Status>.

    The face:
      pending CHAT             whether the room has yet to say what it is
      note CHAT                a send asked how it goes: the mark is set
      written CHAT OID ENC     a row is about to be stored: whether the wait
                               alone stamped it is noted
      stamped ROW              what was noted of it
      undecided CHAT TS        whether the row's stamp is a hold as yet
      marks, mark CHAT TS      room?join -> from when its rows are so stamped
      holds CHAT OID TS        RetrySend's row: 1 when it is kept, or failed
      park CHAT OID            a row to drive again, whatever its stamp
      retried CHAT TS          the user sends a failed row again
      defer CHAT GO FAIL ?ID?  something else waits for the mode
      away CHAT GO FAIL ?ID?   the same for a room we are out of, and for a
                               contact asked about once more: 1 when it does
      uploadGo, again          what GO is for an upload of a row, of a host
      defersHost CHAT          whether a host's upload waits
      cancel ID                a transfer that waits here is stopped
      settled -jid J           mux: the room said (<ModeSettled>)
      said ROOM                muc: it has, as far as it will
      awayOver ROOM TEXT       no join of it is to come
      soon CHAT, wake CHAT     what waits is tried, after the caller or now
      over CHAT WHY            what waits there fails with these words
      up, wakeAll, any         the same for every chat; whether there is any

    Asked of the module, what decides: sealing mustEncrypt, saidOrdinary; of omemo ModeWait,
    IsEnabled and RoomRule, of muc AwayOpen and OnlyWasOpen. The rest: the
    row's way (RetrySend, Hold, IsWired, MarkOutgoingFailed,
    OnOmemoSessionReady) and the uploads (StartUpload, AlbumNext, FailUpload,
    upload_slot, upload_file).

    In the store: message_lobby (the marks) and message_wait_stamps (the notes).
}

tacky::type tacky_message_lobby {
    option -client -readonly yes
    option -message -readonly yes
    option -store -readonly yes

    variable client
    variable message
    variable store

    # room?join -> the time (microseconds) from which its rows stamped
    # omemo were stamped so by a pending mode; module state message_lobby,
    # so a restart between the room's answer and the rows' judging loses
    # nothing. Read once.
    variable Marks {}
    variable MarksRead 0
    # room?join -> own ids -> 1: rows RetrySend (or the wire gate) parked
    # for the mode whatever their stamp, driven again by wake.
    variable Parked {}
    # room?join -> {{go fail} ...}: what else waits for the mode, in
    # memory: an upload to start (StartUpload, AlbumNext), a host's own
    # (upload_slot, upload_file). `go` runs when the mode is known, `fail`
    # with the words when it could not be learnt.
    variable Deferred {}
    variable Wakes {}

    # The rows whose `omemo` is the wait's stamp and nothing else's: own
    # id -> 1, noted as each is written into a room that has not said what
    # it is, while the chat's own rule (omemo RoomRule: the room's last word
    # of itself, the user's switch) does not put it under OMEMO; in the store
    # as well, one short key a row, which goes with the account. "-" until
    # read. `first` is when this account's store first knew of them,
    # microseconds: a row older than that is an earlier version's, read as
    # that version read it, by the words it failed with. Any other that is
    # not noted is held to OMEMO; so is each while the store cannot be read.
    # `first` is never later than now: 0, before every row, where it was
    # (StampsRead). StampsOwed: that the store has yet to take it.
    variable Stamps -
    variable StampsUp 0
    variable StampsOwed 0
    typevariable STAMPS message_wait_stamps

    constructor {args} {
        $self configurelist $args
        set client $options(-client)
        set message $options(-message)
        set store $options(-store)
        $self StampsRead
    }

    destructor {
        dict for {chat timer} $Wakes { catch {tacky::clock after cancel $timer} }
    }

    # Whether CHATJID is a room's chat whose address has not said yet
    # whether it is encrypted (mux ModePending). An error is no "yes":
    # sealing mustEncrypt then keeps a room's line out of the clear.
    #
    # A lobby in the clear where the user must first choose whether to go
    # on encrypting (mux LobbyChoice `required`, §6.4 rule 4) holds what is
    # written the same way, and its rows are judged by the choice.
    method pending {chatJid} {
        if {![string match {*\?join} $chatJid]} { return 0 }
        if {[$client ask of modeKnown $chatJid]} { return 0 }
        # A no, or a question that failed, which counts as one: then the room's
        # own word is left, if it is that it is an ordinary one.
        if {![catch {$client ask of modeUnsaid $chatJid}] && ![catch {$client ask of lobbyChoice $chatJid}]} { return 1 }
        expr {![$message sealing saidOrdinary $chatJid]}
    }

    # sealing mode answered omemo for a room: while its mode is pending
    # the rows from now on are marked (a second back: a sender takes its
    # row's time before it asks); a mark left from before the room said is
    # judged soon.
    #
    # Not where the chat's own rule puts the line under OMEMO anyway (omemo
    # RoomRule: the room's last word of itself members-only and
    # non-anonymous and the switch not off, or the switch on): that row was
    # written as encrypted by the user's rule, and fails closed like one of
    # a plain room if the room turns out not to be for OMEMO. An error
    # asking is no mark.
    method note {chatJid} {
        if {[$self pending $chatJid]} {
            if {![dict exists [$self marks] $chatJid]
                    && ![catch {$client omemo RoomRule [string range $chatJid 0 end-5]} rule] && !$rule} {
                $self mark $chatJid [expr {[tacky::clock microseconds] - 1000000}]
            }
        } elseif {[dict size [$self marks]] && [dict exists $Marks $chatJid]} {
            $self soon $chatJid
        }
    }

    method mark {chatJid since} {
        $self marks
        set acct [$client account_id]
        if {$since eq ""} {
            dict unset Marks $chatJid
            set op [::tacky::core::storage::op_module_delete $acct message_lobby [list $chatJid]]
        } else {
            dict set Marks $chatJid $since
            set op [::tacky::core::storage::op_module_put_text $acct message_lobby [list $chatJid] $since]
        }
        if {[catch {[$client store] commit [list $op]} err]} {
            jlog error "message: $chatJid: the mark of its pending mode was not stored: $err"
        }
    }

    method marks {} {
        if {!$MarksRead} {
            if {![catch {[$client store] module_prefix [$client account_id] message_lobby} rows]} {
                set MarksRead 1
                foreach {k v} $rows {
                    if {[string is entier -strict $v]} { dict set Marks [lindex $k 0] $v }
                }
            }
        }
        return $Marks
    }

    # Whether the row of ours at TS in CHATJID was stamped while its room
    # had not said what it is, and is not judged yet: its `omemo` is a
    # hold, not a fact, and a host is shown `unknown` (messagestore
    # RowToDict). It ends with the mark (rejudge), told by <Status>
    # with the encryption it goes under.
    method undecided {chatJid ts} {
        set since [dict getdef [$self marks] $chatJid ""]
        expr {$since ne "" && $ts >= $since}
    }

    # The row $oid is about to be stored, written under $encMode as the chat
    # is at this moment. An error asking the rule is no note.
    method written {chatJid oid encMode} {
        $self StampsRead
        if {$encMode ne "omemo" || ![$self pending $chatJid]
                || [catch {$client omemo RoomRule [string range $chatJid 0 end-5]} rule] || $rule} return
        if {![$self StampsRead]} return
        if {[catch {[$client store] commit [list [::tacky::core::storage::op_module_put_text \
                [$client account_id] $STAMPS $oid 1]]} err]} {
            jlog error "message: $chatJid oid=$oid: that the wait alone stamped it was not noted: $err"
            return
        }
        dict set Stamps $oid 1
    }

    method stamped {row} {
        # One to go encrypted or not at all is no wait's.
        if {[$message sealedonly held [dict get $row own_id]]} { return 0 }
        if {![$self StampsRead]} { return 0 }
        if {[dict exists $Stamps [dict get $row own_id]]} { return 1 }
        set first [dict get $Stamps first]
        if {![string is entier -strict $first] || [dict get $row timestamp] >= $first} { return 0 }
        expr {[string first $::tacky_omemo::HELD_ON [dict getdef $row fail_text ""]] < 0}
    }

    # 0 when they could not be read: logged, and read again at the next call.
    method StampsRead {} {
        if {$Stamps ne "-"} { $self StampsNow; return 1 }
        # Not the time of a later read: rows of ours may stand between.
        if {!$StampsUp} { set StampsUp [tacky::clock microseconds] }
        if {[catch {
            set acct [$client account_id]
            set found [dict create]
            foreach {k v} [[$client store] module_prefix $acct $STAMPS] {
                dict set found $k [encoding convertfrom utf-8 $v]
            }
            if {![dict exists $found first]} {
                [$client store] commit [list [::tacky::core::storage::op_module_put_text $acct $STAMPS first $StampsUp]]
                dict set found first $StampsUp
            }
        } err]} {
            jlog error "message: which rows were stamped by the wait alone could not be read: $err"
            return 0
        }
        set Stamps $found
        $self StampsNow
        return 1
    }

    # `first` held to now, at each look and at each row written.
    method StampsNow {} {
        set first [dict get $Stamps first]
        if {[string is entier -strict $first] && $first > [tacky::clock microseconds]} {
            dict set Stamps first 0
            set StampsOwed 1
        }
        if {!$StampsOwed} return
        if {[catch {[$client store] commit [list [::tacky::core::storage::op_module_put_text \
                [$client account_id] $STAMPS first 0]]} err]} {
            jlog error "message: the time of the wait's stamp was not stored: $err"
            return
        }
        set StampsOwed 0
    }

    # A row of ours that failed because its room did not say what it is
    # (room_unknown), sent again by the user when the room has said since:
    # stamped under the wait alone (stamped), in a room where OMEMO is not
    # on, it goes as the room's lines do; it would fail `encrypt` for good
    # otherwise. Not one that carries an encrypted file's key, nor one
    # written under a rule of the chat's own: that is no wait's stamp, and
    # `resend -plaintext 1` alone takes it off.
    method retried {chatJid ts} {
        if {![IsRoomChatJid $chatJid] || [$self pending $chatJid]} return
        $self rejudge $chatJid
        set raw [$store rowAt $chatJid $ts]
        if {$raw eq "" || [dict getdef $raw fail_reason ""] ne "room_unknown"
                || [dict getdef $raw encryption ""] ne "omemo" || [RowCarriesAesgcm $raw]
                || ![$self stamped $raw]
                || [$message sealing mustEncrypt $chatJid] || [catch {$client omemo IsEnabled $chatJid} on] || $on} return
        $message sealing stamp $chatJid $ts "" [dict get $raw server_status] -fail_reason room_unknown -down openroom
    }

    # RetrySend's row OID of a pending room: 1 when it was kept off the
    # wire (parked, or failed because the room cannot be heard).
    method holds {chatJid oid rowTs} {
        try {
            $client omemo ModeWait $chatJid
        } trap TACKY_OMEMO_NOT_READY {emsg} {
            jlog debug "RetrySend $chatJid oid=$oid: $emsg, staying pending"
            dict set Parked $chatJid $oid 1
            $message Hold $chatJid $oid $rowTs
            return 1
        } trap TACKY_OMEMO_TERMINAL {emsg eopts} {
            jlog debug "RetrySend $chatJid oid=$oid: $emsg, marking failed"
            if {[dict exists $Parked $chatJid]} { dict unset Parked $chatJid $oid }
            $message MarkOutgoingFailed $chatJid $oid [TerminalReason $eopts] 0 $emsg
            return 1
        }
        return 0
    }

    # mux:<ModeSettled> -jid J: the room said what it is.
    method settled {args} {
        set jid [dict get $args -jid]
        if {[string first / $jid] >= 0} return
        $message OnOmemoSessionReady -jid [regsub {\?join$} $jid {}]?join
    }

    # wake for CHATJID once the caller is done.
    method soon {chatJid} {
        if {[dict exists $Wakes $chatJid]} return
        dict set Wakes $chatJid [tacky::clock after idle [mymethod wake $chatJid]]
    }

    # A room's mode may be known now, or the wait for it over: what waited
    # in memory goes or fails, the rows parked whatever their stamp are
    # driven again (those stamped omemo are OnOmemoSessionReady's).
    method wake {chatJid} {
        if {[dict exists $Wakes $chatJid]} {
            catch {tacky::clock after cancel [dict get $Wakes $chatJid]}
            dict unset Wakes $chatJid
        }
        # A contact's: asked about once more, and answered for (away).
        if {![IsRoomChatJid $chatJid]} {
            set items [$self Open $chatJid]
            foreach it $items {
                if {[catch {{*}[lindex $it 0]} err]} { jlog error "message: $chatJid: $err" }
            }
            return
        }
        set items {}
        if {[$self pending $chatJid]} {
            if {[dict exists $Deferred $chatJid]} {
                try {
                    $client omemo ModeWait $chatJid
                } trap TACKY_OMEMO_NOT_READY {} {
                } trap TACKY_OMEMO_TERMINAL {emsg eopts} {
                    # The room could not be heard: the words end in the
                    # code a host knows it by (FailUpload reads it too).
                    if {[TerminalReason $eopts] eq "room_unknown"} { append emsg " " $::tacky_message::ROOM_UNKNOWN }
                    set failed [dict get $Deferred $chatJid]
                    dict unset Deferred $chatJid
                    foreach it $failed {
                        if {[catch {{*}[lindex $it 1] $emsg} err]} { jlog error "message: $chatJid: $err" }
                    }
                }
            }
        } else {
            $self rejudge $chatJid
            set items [$self Open $chatJid]
        }
        foreach it $items {
            if {[catch {{*}[lindex $it 0]} err]} { jlog error "message: $chatJid: $err" }
        }
        set oids [dict keys [dict getdef $Parked $chatJid {}]]
        dict unset Parked $chatJid
        foreach oid $oids {
            set row [$store rowByOwnId $chatJid $oid]
            if {$row eq "" || [dict get $row server_status] ne "pending" || [$message IsWired $oid]} continue
            $message RetrySend [dict create chat_jid $chatJid \
                body [dict get $row body] own_id $oid \
                reply_id [dict get $row reply_id] reply_to [dict get $row reply_to] \
                timestamp [dict get $row timestamp] \
                omemo_profiles [dict get $row omemo_profiles]]
        }
    }

    # What waited in memory for CHATJID and may go on now, taken off the wait:
    # nothing where the chat turned out encrypted by what cannot take it
    # (writers closed), which fails it.
    method Open {chatJid} {
        set items [dict getdef $Deferred $chatJid {}]
        dict unset Deferred $chatJid
        if {![llength $items]} { return {} }
        set why [$message writers closed $chatJid]
        if {$why eq ""} { return $items }
        $self Fails $chatJid $items $why
        return {}
    }

    method Fails {chatJid items why} {
        foreach it $items {
            if {[catch {{*}[lindex $it 1] $why} err]} { jlog error "message: $chatJid: $err" }
        }
    }

    # What waited for CHATJID fails with WHY.
    method over {chatJid why} {
        set items [dict getdef $Deferred $chatJid {}]
        dict unset Deferred $chatJid
        $self Fails $chatJid $items $why
    }

    # The room said what it is: its rows stamped omemo while it had not
    # (never built, at or after the mark; stamped) go by the chat's rule now. An
    # encrypted lobby keeps them; in a clear one where OMEMO is not on
    # (the room not eligible, or switched off) each is stamped in the
    # clear and told, except one that carries an encrypted file's key,
    # which fails rather than show it. The mark goes.
    method rejudge {chatJid} {
        set since [dict getdef [$self marks] $chatJid ""]
        if {$since eq ""} return
        $self mark $chatJid ""
        if {[$message sealing mustEncrypt $chatJid] || [catch {$client omemo IsEnabled $chatJid} on] || $on} {
            # They stay under OMEMO: decided, and the host hears it (a row
            # shown as `unknown` until now, RowUndecided).
            foreach row [$store pendingSends omemo $chatJid] {
                if {[dict get $row timestamp] < $since} continue
                $client emit message <Status> -jid $chatJid -timestamp [dict get $row timestamp] \
                    -server_status pending -fail_reason "" -encryption omemo
            }
            return
        }
        foreach row [$store pendingSends omemo $chatJid] {
            set oid [dict get $row own_id]
            set ts [dict get $row timestamp]
            if {$ts < $since || ![NeverLeft $row] || [$message IsWired $oid]} continue
            # Written while the chat's own rule put it under OMEMO: it stays.
            if {![$self stamped $row]} {
                $client emit message <Status> -jid $chatJid -timestamp $ts \
                    -server_status pending -fail_reason "" -encryption omemo
                continue
            }
            if {[RowCarriesAesgcm $row]} {
                jlog warn "message: $chatJid oid=$oid: made for an encrypted room, the room is not, and\
                    the row carries an encrypted file's key; failed rather than sent in the clear"
                $message MarkOutgoingFailed $chatJid $oid encrypt 0 \
                    "the room is not encrypted: send it again"
                continue
            }
            jlog debug "message: $chatJid oid=$oid: the room is not encrypted; goes as the chat does"
            dict set Parked $chatJid $oid 1
            $message sealing stamp $chatJid $ts "" pending -down openroom
        }
    }

    # GO waits until CHATJID's mode is known; FAIL is given the words when
    # it cannot be learnt. ID: the transfer it is to be, for a cancel.
    method defer {chatJid go fail {id ""}} {
        dict lappend Deferred $chatJid [list $go $fail $id]
        $self wake $chatJid
    }

    # Whether a host's upload for CHATJID waits for its room's mode: only
    # on a live stream, where the answer is a moment away; offline it is
    # answered as an encrypted chat's (nothing in the clear either way,
    # and upload_encrypt says at the send whether the url still fits).
    method defersHost {chatJid} {
        expr {[$self pending $chatJid]
            && ![catch {$client conn state} st] && $st eq "connected"}
    }

    # A host's own upload asked for while the room's mode was pending
    # (upload_slot, upload_file), asked again now that it is known: what
    # the method raises goes to the host's -onerror, as its refusals do.
    method again {method argv ecb} {
        if {[catch {$message $method {*}$argv} err]} {
            $client file SlotFailed $ecb $err
        }
    }

    # A deferred upload of row OID goes on: by the row's stamp, which
    # falls to the clear with the room's (as rejudge's rows) when the
    # row was made while the mode was pending ($since, "" for one that was
    # not) and stamped by that alone (stamped).
    method uploadGo {chatJid oid ts since how args} {
        set row [$store rowByOwnId $chatJid $oid]
        if {$row eq "" || [dict get $row server_status] ne "uploading"} return
        # An album made while the room had not said: all of it is chosen now.
        if {$how eq "album" && [dict getdef [dict get $row attach] form ""] eq "ask"} {
            $message AlbumNext $chatJid $oid $ts
            return
        }
        set enc [dict get $row encryption]
        if {$enc eq "omemo" && $since ne "" && $ts >= $since && [$self stamped $row]
                && ![$message sealing mustEncrypt $chatJid]
                && ![catch {$client omemo IsEnabled $chatJid} on] && !$on} {
            # An album's form was chosen for an encrypted chat.
            if {$how eq "album"} {
                $message FailUpload $chatJid $oid $ts "the room is not encrypted: send the files again"
                return
            }
            set enc ""
            $message sealing stamp $chatJid $ts "" uploading -down openroom
        }
        if {$enc eq "omemo" && $since ne "" && $ts >= $since} {
            $client emit message <Status> -jid $chatJid -timestamp $ts \
                -server_status uploading -fail_reason "" -encryption omemo
        }
        if {$how eq "album"} {
            $message albums encrypted $chatJid $row
            $message AlbumNext $chatJid $oid $ts
        } elseif {$how eq "begin"} {
            $message httpupload begin $chatJid $oid $ts {*}$args $enc
        } else {
            lassign $args path att direct
            $message StartUpload $chatJid $oid $ts $path $att $enc $direct
        }
    }

    # `file cancel` of a transfer ID that is still waiting here: it ends as
    # a cancelled transfer does. 1 when there was one.
    method cancel {id} {
        if {$id eq ""} { return 0 }
        dict for {chatJid items} $Deferred {
            set at [lsearch -exact -index 2 $items $id]
            if {$at < 0} continue
            set fail [lindex $items $at 1]
            set items [lreplace $items $at $at]
            if {[llength $items]} { dict set Deferred $chatJid $items } else {
                dict unset Deferred $chatJid
            }
            {*}$fail cancelled
            return 1
        }
        # Or one that waits behind another file.
        return [$message albums cancelTurn $id]
    }

    # An upload for an open room we are out of for now (muc AwayOpen), which
    # may be a private one by the time it has us: 1, and GO runs once its
    # join has asked it (RoomSaid) or the stream turned out to have kept us
    # in it; FAIL when the join is refused for good (awayOver). As `defer`
    # otherwise.
    #
    # And the first thing in the clear for a contact whose device lists are
    # read once more before it (sealing asksFirst): GO runs when that is over,
    # or with the next connection. And for any chat whose network has yet to
    # say whether it is encrypted (writers asks).
    method away {chatJid go fail {id ""}} {
        if {[$message writers asks $chatJid]} {
            dict lappend Deferred $chatJid [list $go $fail $id]
            return 1
        }
        if {![IsRoomChatJid $chatJid]} {
            if {![$message sealing asksFirst $chatJid]} { return 0 }
            dict lappend Deferred $chatJid [list $go $fail $id]
            return 1
        }
        set room [RoomOfChat $chatJid]
        if {[catch {$client muc AwayOpen $room} away] || !$away} { return 0 }
        dict lappend Deferred $chatJid [list $go $fail $id]
        catch {$client muc AskRoom $room}
        return 1
    }

    # muc: $room has said what it is, as far as it will.
    method said {room} {
        if {[dict exists $Deferred $room?join]} { $self soon $room?join }
    }

    # No join of $room is to come: what waited for one fails.
    method awayOver {room text} {
        if {![dict exists $Deferred $room?join]
                || [catch {$client muc OnlyWasOpen $room} open] || !$open} return
        set items [dict get $Deferred $room?join]
        dict unset Deferred $room?join
        foreach it $items {
            if {[catch {{*}[lindex $it 1] $text} err]} { jlog error "message: $room: $err" }
        }
    }

    # The row OID of CHATJID, whatever its stamp, is driven again when the room
    # has said (wake).
    method park {chatJid oid} { dict set Parked $chatJid $oid 1 }

    # Whether anything at all waits here, or was stamped while a room had not
    # said: what a caller asks before it wakes a chat.
    method any {} {
        expr {[dict size $Parked] || [dict size $Deferred] || [dict size [$self marks]]}
    }

    # A stream is up, for the first time or again, with nothing to say so to a
    # chat: what waits is asked about once the caller is done.
    method up {} { foreach chat [dict keys $Deferred] { $self soon $chat } }

    # The same at once, for the chats that have marks alone too.
    method wakeAll {} {
        foreach chat [lsort -unique [concat [dict keys $Deferred] [dict keys [$self marks]]]] { $self wake $chat }
    }
}
# The module's own procs by their bare names, as its methods call them.
namespace eval ::tacky_message_lobby { namespace path [list ::tacky_message {*}[namespace path]] }
