if 0 {
    tacky_message_changes - our changes that wait: the message module's
    part `changes`.

    A correction, a retraction and a reaction of ours have no row of their
    own to be `pending`. Until the server has one it is kept here and in
    the store. Kept is what the user did, not a stanza: it is built, and
    sealed as the chat is then, when it leaves.

    A change either waits, or is with the session (Wired), which writes it
    and writes it again on a resume. It is over
      at SM's ack, or as it is written on a stream without SM (done)
      when the archive or the room shows its id: a copy went in an earlier
          run and its ack was lost (seen)
      when it is refused, or can never be encrypted: undone, and told as
          <EditRefused> (refused, Fail)
      when its message was taken back or deleted here, or changed since by
          another device of ours (cancel, TryEdit)

    What waits goes once a stream is up and, unless it was made on that
    stream, its chat's archive is read: the archive says whether a copy
    went and what another device did since. In a room, once the room has
    us. And it keeps its place among the lines of its chat: not before a
    line written earlier, nor a later line before it. The whole rule, with
    its exceptions, is `pump` and `blocks`; the lines' side of it is the
    message module's (LineBefore, FlushHeld).

    The face:
      read                           what an earlier run left
      up, down, replayed             the stream came, went, is a fresh one
      queues CHAT                    whether a change made now must wait
      waiting CHAT ?BEFORE?          {at kind id} of what waits, oldest first
      blocks CHAT AT                 whether a line written at AT waits behind one
      pump CHAT ?BEFORE?             each goes while it can; how many went
      pumpAll ?-jid J?               the same for every chat (or J's alone)
      keep ID CHANGE, sent ID CHANGE STANZA    a correction the caller made
      retract CHAT TARGET ROW QUIET  a retraction, kept, and tried
      react CHAT TS EMOJIS           our reaction set on a message
      done IDS, seen IDS             the server has them
      refused CHAT ID COND TEXT      1 when ID was ours: put back, and told
      later CHAT ID                  the room takes nothing now: ID waits again
      failed ID COND TEXT            the session's word that ID is not written
      cancel CHAT ROW                the message is gone: its changes do not go
      moved FROM TO                  a private chat followed its occupant
      sinces ROOM, roomOver ROOM..   what waits for a room, for the room waits

    A change is a dict. Every kind has
      kind    edit, retract, react, or stanza (a room's, kept as it was
              written: a marker, a form this module does not know)
      chat    its chat
      target  the id of the message it changes
      at      when it was made, us
      since   since when it has waited for its room, ms, or ""
    and of its own
      edit     own (the row's own id), edit_ts, before (the row as it was,
               messagestore editStateAt), enc (the encryption it was made
               under), quick (1: the buttons alone), args (buildEdit)
      retract  own, before (retractStateAt; kept in Words instead when the
               store is to keep nothing of it), quiet (1: nobody is told
               that it did not go)
      react    emojis, sender, old (the set before the first one held,
               what a refusal goes back to), sealed, lobby (1: it waits
               for a room's mode, and goes by what the mode is then),
               prior (the ids our earlier sets on the message went under)
      stanza   stanza
      edit, react   sealed_only 1: encrypted or not at all (sealedonly.tcl)

    In the store a correction, a retraction and a stanza are the dict
    itself under their id (module message_ops); a reaction set is, as
    before 1.5, {emojis rid sender old at sealed ?lobby? ?room? prior}
    under {chat target} (module reactions_held): the newest set per
    message, so a second one replaces the first there and here.
}

tacky::type tacky_message_changes {
    option -client -readonly yes
    option -message -readonly yes
    # The message store (messagestore.tcl).
    option -store -readonly yes

    variable client
    variable message
    variable store

    typevariable OPS message_ops
    typevariable REACTIONS reactions_held
    # What 1.5.0-rc1 kept of a room's: room -> a list of {id stanza at}.
    typevariable OPS_OLD message_room_ops

    # id -> change: all that the server has not got yet.
    variable Kept {}
    # id -> {to clear}: with the session. In memory: a restart finds them
    # all waiting, and the archive says which went.
    variable Wired {}
    # id -> {mode deadline passes}: the encryption whose keys it waits
    # for, until when (a retraction's), and how many connects found it so.
    variable Keys {}
    # id -> 1: a copy may have gone (kept by an earlier run, or by a
    # session that is no more).
    variable Doubt {}
    # id -> what the message a waiting retraction takes back said, where
    # the store is to keep nothing of it (preserve_history off).
    variable Words {}
    # chat -> 1 while pump walks it.
    variable Pumping {}
    # When this stream came up, us.
    variable UpUs 0
    # The timer of the earliest deadline in Keys.
    variable Timer ""

    # What a refusal may still name: id -> {kind chat at ...}, written as
    # a change is handed to the session. The newest SentMax of each kind.
    #   edit     own target_ts edit_ts before
    #   retract  own before quiet. Its words (before) go with the entry:
    #            when the room shows the retraction, or BounceWindowUs is over
    #   react    target sender old sent
    variable Sent {}
    typevariable SentMax 64

    constructor {args} {
        $self configurelist $args
        set client $options(-client)
        set message $options(-message)
        set store $options(-store)
        $self read
    }

    destructor {
        if {$Timer ne ""} { tacky::clock after cancel $Timer }
    }

    # ---- kept ---------------------------------------------------------

    method Put {id change} {
        dict set Kept $id $change
        if {[dict get $change kind] eq "react"} {
            tacky::kept::put $client $REACTIONS [ReactionKey $change] [ReactionRow $id $change]
        } else {
            tacky::kept::put $client $OPS [list $id] $change
        }
    }

    method Drop {id} {
        dict unset Wired $id
        dict unset Keys $id
        dict unset Doubt $id
        dict unset Words $id
        if {![dict exists $Kept $id]} return
        set change [dict get $Kept $id]
        dict unset Kept $id
        if {[dict get $change kind] eq "react"} {
            tacky::kept::drop $client $REACTIONS [ReactionKey $change]
        } else {
            tacky::kept::drop $client $OPS [list $id]
        }
    }

    proc ReactionKey {change} { list [dict get $change chat] [dict get $change target] }

    # A reaction set as the store has it, and back.
    proc ReactionRow {id change} {
        set row [dict create emojis [dict get $change emojis] rid $id sender [dict get $change sender] \
            old [dict get $change old] at [dict get $change at] sealed [dict get $change sealed]]
        if {[dict get $change lobby]} { dict set row lobby 1 }
        if {[dict get $change since] ne ""} { dict set row room [dict get $change since] }
        if {[dict getdef $change sealed_only 0]} { dict set row sealed_only 1 }
        dict set row prior [dict get $change prior]
    }
    proc ReactionChange {key row} {
        dict create kind react chat [lindex $key 0] target [lindex $key 1] \
            at [dict getdef $row at 0] since [dict getdef $row room ""] \
            emojis [dict get $row emojis] sender [dict get $row sender] old [dict get $row old] \
            sealed [dict getdef $row sealed 0] lobby [dict getdef $row lobby 0] \
            {*}[if {[dict getdef $row sealed_only 0]} {list sealed_only 1}] \
            prior [dict getdef $row prior {}]
    }

    # What an earlier run left. Of a correction or a retraction it left, a
    # copy may have gone.
    method read {} {
        set found {}
        foreach {key change} [tacky::kept::rows $client $OPS] {
            if {[catch {foreach f {chat kind target since} { dict get $change $f }}]
                    || ![string is entier -strict [dict getdef $change at ""]]} continue
            lappend found [list [dict get $change at] [lindex $key 0] $change]
        }
        foreach f [lsort -integer -index 0 $found] {
            lassign $f - id change
            dict set Kept $id $change
            dict set Doubt $id 1
        }
        foreach {key row} [tacky::kept::rows $client $REACTIONS] {
            if {[catch {llength $key} n] || $n != 2
                    || [catch {foreach f {emojis rid sender old} { dict get $row $f }}]} continue
            dict set Kept [dict get $row rid] [ReactionChange $key $row]
        }
        foreach {key value} [tacky::kept::rows $client $OPS_OLD] {
            foreach old $value {
                catch {
                    $self Put [dict get $old id] [$self OfStanza [lindex $key 0]?join \
                        [dict get $old id] [dict get $old stanza] [expr {[dict get $old at] * 1000}]]
                    dict set Doubt [dict get $old id] 1
                }
            }
            tacky::kept::drop $client $OPS_OLD $key
        }
    }

    # The change a STANZA of ours in the clear says, to be built anew; any
    # other as it is.
    method OfStanza {chatJid id stanza at} {
        set change [dict create chat $chatJid kind stanza target "" at $at since "" stanza $stanza]
        if {[llength [xsearch $stanza encrypted]] || [llength [xsearch $stanza openpgp]]} { return $change }
        set target [xsearch $stanza retract -ns urn:xmpp:message-retract:1 -get @id]
        if {$target ne ""} {
            return [dict merge [dict remove $change stanza] [dict create kind retract target $target]]
        }
        set target [xsearch $stanza replace -ns urn:xmpp:message-correct:0 -get @id]
        if {$target eq ""} { return $change }
        foreach row [$store rowsByTarget $chatJid $target] {
            if {[dict get $row own_id] eq ""} continue
            return [dict merge [dict remove $change stanza] [dict create kind edit target $target \
                own [dict get $row own_id] edit_ts [dict get $row edited_ts] \
                before [if {[dict exists $Sent $id] && [dict get $Sent $id kind] eq "edit"} {dict get $Sent $id before} else {
                    $store editStateAt $chatJid [dict get $row timestamp]}] \
                enc "" quick 0 args [list [xsearch $stanza body -get body] "" "" {} "" "" {}]]]
        }
        return $change
    }

    method Waits {id} { expr {[dict exists $Kept $id] && ![dict exists $Wired $id]} }

    # The id of our reaction set on the message TARGET of CHAT that the
    # server has not got, or "".
    method ReactionAt {chatJid target} {
        dict for {id change} $Kept {
            if {[dict get $change kind] eq "react" && [dict get $change chat] eq $chatJid
                    && [dict get $change target] eq $target} { return $id }
        }
    }

    # The room a chat's changes wait for: its own, or a private chat's; "".
    method RoomOf {chatJid} {
        if {[IsRoomChatJid $chatJid]} { return [RoomOfChat $chatJid] }
        if {[string first / $chatJid] < 0 || [catch {RoomOfChat $chatJid} room]} { return "" }
        if {[$message IsKnownRoom $room]} {string cat $room} else {string cat ""}
    }

    # ---- what waits, and in which order -------------------------------

    # The changes that wait in $chatJid, made before $before when given,
    # oldest first: {at kind id}.
    method waiting {chatJid {before ""}} {
        set out {}
        set reactions {}
        dict for {id change} $Kept {
            if {[dict get $change chat] ne $chatJid || [dict exists $Wired $id]} continue
            if {$before ne "" && [dict get $change at] >= $before} continue
            set w [list [dict get $change at] [dict get $change kind] $id]
            if {[dict get $change kind] eq "react"} { lappend reactions $w } else { lappend out $w }
        }
        # Of two made in the same moment the reaction goes last.
        lsort -integer -index 0 [concat $out $reactions]
    }

    # The chats something waits in.
    method chats {} {
        set out {}
        dict for {id change} $Kept {
            if {![dict exists $Wired $id]} { dict set out [dict get $change chat] 1 }
        }
        dict keys $out
    }

    # Those of them that wait for $room.
    method roomChats {room} {
        lmap chat [$self chats] { if {[$self RoomOf $chat] ne $room} continue; set chat }
    }

    # Whether a line written to $chatJid at $ts waits behind a change made
    # before it. Not in a room that does not have us, where both wait for
    # the join, nor behind one waiting for the keys of an encryption the
    # chat no longer uses. A reaction, whose wait for keys has no end,
    # holds a line up only while the archive is read.
    method blocks {chatJid ts} {
        if {![dict size $Kept]} { return 0 }
        set waiting [$self waiting $chatJid $ts]
        if {![llength $waiting]} { return 0 }
        if {[IsRoomChatJid $chatJid] && ![$client muc InRoomNow [RoomOfChat $chatJid]]} { return 0 }
        foreach w $waiting {
            lassign $w at kind id
            if {$kind eq "react"} {
                if {[$message Quiet $chatJid]} { return 1 }
                continue
            }
            set mode [dict getdef [dict getdef $Keys $id {}] mode ""]
            if {$mode ne "" && $mode ne [$message sealing mode $chatJid \
                    [lindex [$message DeriveAddressing $chatJid] 0]]} continue
            return 1
        }
        return 0
    }

    # Whether a change made now in $chatJid has to wait: for its room, or
    # behind a change or a line that has not left.
    method queues {chatJid} {
        set room [$self RoomOf $chatJid]
        if {$room ne "" && ![catch {$client muc WaitsOutside $room} out] && $out} { return 1 }
        if {[$message writers asks $chatJid]} { return 1 }
        set now [tacky::clock microseconds]
        expr {[$self blocks $chatJid $now] || [$message LineBefore $chatJid $now]
            || [$message roompace holds $chatJid]}
    }

    # The changes that wait in $chatJid go, those made before $before alone
    # when given, oldest first, while each can. One that cannot holds the
    # later ones up (`stuck`), but for a retraction: it goes though a
    # change before it waits for keys (it gives up on its own), and though
    # a line does, after a while (RetractionPasses). How many wait no more.
    method pump {chatJid {before ""}} {
        if {![dict size $Kept] || ![$message IsLive] || [dict exists $Pumping $chatJid]} { return 0 }
        set waiting [$self waiting $chatJid $before]
        if {![llength $waiting]} { return 0 }
        set mode [$message sealing mode $chatJid [lindex [$message DeriveAddressing $chatJid] 0]]
        if {![Encrypts $mode]} {
            # Encrypted since by what cannot say a change made before it.
            set why [$message writers closed $chatJid]
            if {$why ne ""} { return [$self fails $chatJid $why $before] }
            if {[$message writers asks $chatJid]} { return 0 }
        }
        set quiet [$message Quiet $chatJid]
        set room [$self RoomOf $chatJid]
        set in 1
        if {$room ne ""} {
            set in [expr {![catch {$client muc is_joined -jid $room} j] && $j
                || ![catch {$client muc TakesFromOutside $room} j] && $j}]
        }
        set n 0
        set stuck 0
        dict set Pumping $chatJid 1
        try {
            foreach w $waiting {
                lassign $w at kind id
                if {![$self Waits $id]} continue
                if {[$message roompace holds $chatJid]} break
                if {$kind eq "react"} {
                    # Its chat's archive read first: our set may have been
                    # changed meanwhile by another device of ours.
                    if {$stuck || $quiet || !$in && [IsRoomChatJid $chatJid]} continue
                    if {[$message LineBefore $chatJid $at]} { set stuck 1; continue }
                    incr n [$self TryReaction $id]
                    continue
                }
                # One of an earlier stream waits for the archive to say
                # whether it went; a retraction only where a copy may have.
                if {!$in || $stuck && $kind ne "retract"
                        || $quiet && $at < $UpUs
                            && ($kind ne "retract" || [dict exists $Doubt $id])} continue
                if {[$message LineBefore $chatJid $at]
                        && ($kind ne "retract" || ![$self RetractionPasses $id])} { set stuck 1; continue }
                if {[$self Try $id]} { incr n } else { set stuck 1 }
            }
        } finally {
            dict unset Pumping $chatJid
        }
        return $n
    }

    # What waits in $chatJid is undone, and told with $why: how many.
    method fails {chatJid why {before ""}} {
        set waiting [$self waiting $chatJid $before]
        foreach w $waiting {
            if {[$self Waits [lindex $w 2]]} { $self Fail [lindex $w 2] encrypt $why }
        }
        llength $waiting
    }

    # What waits tried again, on an event that may have ended its wait:
    # keys, the archive read, a room's join. With -jid (an omemo event's)
    # that chat's alone, every one for our own account's. The lines behind
    # a change that went follow once the archive has judged them.
    method pumpAll {args} {
        set chats [$self chats]
        if {![llength $chats]} return
        # A room comes as its chat or, switched off, by its bare JID.
        set only [SignalPeer [regsub {\?join$} [dict getdef $args -jid ""] {}]]
        if {$only eq [SignalPeer [$client cget -jid]]} { set only "" }
        foreach chatJid $chats {
            if {$only ne "" && [SignalPeer [regsub {\?join$} $chatJid {}]] ne $only} continue
            if {[$self pump $chatJid] && ![$message Quiet $chatJid]} { $message FlushHeld $chatJid }
        }
    }

    # ---- one change goes ----------------------------------------------

    # The change $id built and handed to the session, or over: 1. 0 while
    # it waits for keys.
    method Try {id} {
        set change [dict get $Kept $id]
        switch -- [dict get $change kind] {
            edit { return [$self TryEdit $id $change] }
            retract { return [$self TryRetraction $id $change] }
        }
        $self Write $id [dict get $change stanza]
        return 1
    }

    method TryEdit {id change} {
        set chatJid [dict get $change chat]
        set row [$store rowByOwnId $chatJid [dict get $change own]]
        if {$row eq "" || [string is true -strict [dict get $row retracted]]
                || (![dict get $change quick] && [dict get $row edited_ts] ne [dict get $change edit_ts])
                || ([dict get $row server_status] eq "failed" && [NeverLeft $row])} {
            jlog inform "message: a correction in $chatJid not sent: its message is gone, or changed since"
            $self Drop $id
            return 1
        }
        if {[$self TurnedOff $id $change]} { return 1 }
        lassign [$message DeriveAddressing $chatJid] msgType toJid
        set mode [$self encMode $chatJid $msgType [dict get $change target]]
        try {
            set built [$self buildEdit $id $change $mode]
        } trap TACKY_OMEMO_NOT_READY {emsg} {
            jlog debug "message: a correction in $chatJid waits for keys: $emsg"
            if {![$self Waits $id]} { return 1 }
            dict set Keys $id mode $mode
            return 0
        } trap TACKY_OMEMO_TERMINAL {emsg} {
            $self Fail $id encrypt $emsg
            return 1
        }
        # Sealing told of keys, and what that set off dealt with it.
        if {![$self Waits $id]} { return 1 }
        set ts [dict get $row timestamp]
        $store setEncryption $chatJid $ts $mode
        $store setOmemoProfiles $chatJid $ts [dict get $built profiles]
        $store setRawXml $chatJid [dict get $change own] [::tacky::core::xml::write [dict get $built record]]
        $self Write $id [dict get $built stanza]
        $message EmitMessagePatch $chatJid $ts
        return 1
    }

    # The correction as compose.tcl builds it.
    method buildEdit {id change mode} {
        lassign [dict get $change args] body replyId replyTo extra thread threadParent more
        lassign [$message DeriveAddressing [dict get $change chat]] msgType toJid
        $message compose wire [dict create chat [dict get $change chat] to $toJid type $msgType id $id \
            enc $mode body $body reply_id $replyId reply_to $replyTo replace_id [dict get $change target] \
            extra $extra thread $thread thread_parent $threadParent \
            sealed_only [dict getdef $change sealed_only 0] {*}$more]
    }

    # A correction made under encryption in a chat the user has switched
    # to the clear since is not sent so: put back, as a line parked so
    # fails. 1 when it was.
    method TurnedOff {id change} {
        set chatJid [dict get $change chat]
        if {[dict getdef $change sealed_only 0]} {
            if {[Encrypts [$self encMode $chatJid [lindex [$message DeriveAddressing $chatJid] 0] \
                    [dict get $change target]]]} { return 0 }
            $self Fail $id $::tacky_message_sealedonly::REASON $::tacky_message_sealedonly::WORDS
            return 1
        }
        if {![Encrypts [dict get $change enc]] || [Encrypts [$self encMode $chatJid \
                [lindex [$message DeriveAddressing $chatJid] 0] [dict get $change target]]]
                || [$message PlainByDefault $chatJid]} { return 0 }
        $self Fail $id encrypt "encryption was turned off before it could be sent"
        return 1
    }

    # The user switched encryption off for $jid: its corrections that wait.
    method turnedOff {jid} {
        dict for {id change} $Kept {
            if {[dict get $change kind] ne "edit" || ![$self Waits $id]
                    || [SignalPeer [regsub {\?join$} [dict get $change chat] {}]] ne [SignalPeer $jid]} continue
            $self TurnedOff $id $change
        }
    }

    # The encryption a correction or a retraction of the message $targetId
    # names: the chat's now, but the message's own when both are encrypted
    # and the user went from one to the other since, for a reader takes a
    # change of a message only under the encryption the message came in.
    method encMode {chatJid msgType targetId} {
        set mode [$message sealing mode $chatJid $msgType]
        foreach row [$store rowsByTarget $chatJid $targetId] {
            set enc [dict get $row encryption]
            if {$enc eq "openpgp" || ([Encrypts $mode] && [Encrypts $enc])} { return $enc }
        }
        return $mode
    }

    # The change $id written, as $stanza.
    method Write {id stanza} {
        set change [dict get $Kept $id]
        $self Note $id $change
        $self IsWired $id $stanza
        $message roompace wrote [dict get $change chat] $id
        try {
            $client write $stanza
        } trap {TACKY tacky::core 1 ARG TOO_LARGE} {emsg} {
            $self Fail $id too-large $emsg
        } on error {emsg} {
            jlog warn "message: a change in [dict get $change chat] not sent: $emsg"
            $self Fail $id delivery $emsg
        }
        # Without SM the session keeps nothing, and nothing will say more.
        if {![$message WriteHeld]} { $self Drop $id }
    }

    method IsWired {id stanza} {
        dict unset Keys $id
        dict set Wired $id [dict create to [xsearch $stanza -get @to] \
            clear [expr {![llength [xsearch $stanza encrypted]] && ![llength [xsearch $stanza openpgp]]}]]
    }

    # A correction the caller has written itself (the `edit` method, on a
    # live chat): kept until the server has it, where the session holds it.
    method sent {id change stanza} {
        $self Note $id $change
        $message roompace wrote [dict get $change chat] $id
        if {![$message WriteHeld]} return
        $self IsWired $id $stanza
        $self Put $id $change
    }

    # A correction that must wait, $keysOf the encryption whose keys it
    # waits for.
    method keep {id change {keysOf ""}} {
        $self Put $id $change
        if {$keysOf ne ""} { dict set Keys $id mode $keysOf }
        if {[$message IsLive]} { $self awaitRooms [dict get $change chat] }
    }

    # Whether a correction of the row $own that is not the server's yet is to go
    # encrypted or not at all.
    method sealedOnly {chatJid own} {
        dict for {id prior} $Kept {
            if {[dict get $prior kind] eq "edit" && [dict get $prior chat] eq $chatJid
                    && [dict get $prior own] eq $own && [dict getdef $prior sealed_only 0]} { return 1 }
        }
        return 0
    }

    # A newer correction of the row $own says it all: an earlier one that
    # has not left does not go, and a refusal of the newer goes back past
    # both ($beforeVar becomes the earlier one's `before`). One that has
    # left is not sent again.
    method supersede {chatJid own beforeVar} {
        upvar 1 $beforeVar before
        dict for {id prior} $Kept {
            if {[dict get $prior kind] ne "edit" || [dict get $prior chat] ne $chatJid
                    || [dict get $prior own] ne $own} continue
            if {[$self Recall $id]} { set before [dict get $prior before] }
            $self Drop $id
        }
    }

    # The change $id taken back from the session while there is no
    # stream: 1 when it waits again (or did) and never left; 0 when it may
    # have, written to a stream that ended before the server's ack. That one
    # waits again too, until the archive has said whether it went (Doubt).
    method Recall {id} {
        if {![dict exists $Wired $id]} { return 1 }
        if {[$message IsLive]
                || [catch {$client conn withdraw $id [dict get $Wired $id to]} n]} { return 0 }
        lassign $n unwritten written
        if {!$unwritten && !$written} { return 0 }
        dict unset Wired $id
        if {!$written} { return 1 }
        if {[dict get $Kept $id kind] ne "react"} { dict set Doubt $id 1 }
        return 0
    }

    # A chat encrypted from now on: what the session was given in the
    # clear for it, and the server has not acknowledged, waits to be sealed.
    method recallClear {jid} {
        foreach {id w} $Wired {
            if {[dict get $w clear] && [dict exists $Kept $id]
                    && [$message SwitchCovers $jid [dict get $Kept $id chat]]} { $self Recall $id }
        }
    }

    # The message $row of $chatJid is taken back or deleted here: what we
    # changed of it and has not left does not go, and is not sent again.
    method cancel {chatJid row} {
        dict for {id change} $Kept {
            switch [dict get $change kind] {
                edit {
                    if {[dict get $change chat] ne $chatJid
                            || [dict get $change own] ne [dict get $row own_id]} continue
                }
                react {
                    set target [dict get $change target]
                    if {[dict get $change chat] ne $chatJid || $target eq ""
                            || $target ni [list [dict get $row server_id] [dict get $row origin_id] \
                                [dict get $row own_id]]} continue
                }
                default continue
            }
            $self Recall $id
            $self Drop $id
        }
    }

    # ---- retractions --------------------------------------------------

    # Our retraction of the message $targetId, $row its {own before} (the
    # row's own id and what it says, RetractedRow; {} with no row).
    method retract {chatJid targetId {row {}} {quiet 0}} {
        set queues [$self queues $chatJid]
        set id [new_wire_id]
        lassign $row own before
        set change [dict create chat $chatJid kind retract target $targetId \
            at [tacky::clock microseconds] since "" own $own quiet $quiet]
        if {![$store preserving]} {
            dict set Words $id $before
        } elseif {[llength $before]} {
            dict set change before $before
        }
        $self Put $id $change
        if {!$queues} {
            $self Try $id
        } elseif {[$message IsLive]} {
            $self awaitRooms $chatJid
        }
    }

    # One go at a retraction: written sealed, in the clear for a 0.3
    # device or where encryption was switched off since, bare on TERMINAL
    # or when its keys did not come in RetractionHoldMs, else it waits.
    method TryRetraction {id change} {
        set chatJid [dict get $change chat]
        set targetId [dict get $change target]
        lassign [$message DeriveAddressing $chatJid] msgType
        set mode [$self encMode $chatJid $msgType $targetId]
        if {![Encrypts $mode]} {
            $self WriteRetraction $id $chatJid $targetId clear
            return 1
        }
        if {[catch {$message sealing as $mode encrypt_bodiless $chatJid \
                [RetractionContent $targetId] [$message RetractHint]} enc opts]} {
            set code [lindex [dict getdef $opts -errorcode {}] 0]
            if {![$self Waits $id]} { return 1 }
            if {$code eq "TACKY_OMEMO_NOT_READY"} {
                # The time it has for its keys runs only on a live stream.
                set live [$message IsLive]
                set now [tacky::clock milliseconds]
                set st [dict getdef $Keys $id {}]
                if {$live && ![dict exists $st deadline]} {
                    dict set st deadline [expr {$now + $::tacky_message::RetractionHoldMs}]
                }
                dict set Keys $id [dict replace $st mode $mode]
                if {!$live || $now < [dict get $st deadline]} {
                    jlog debug "message: retraction of $targetId in $chatJid waits for keys: $enc"
                    $self ArmTimer
                    return 0
                }
            }
            if {$mode eq "openpgp"} {
                # Sealed or nothing: OpenPGP has no bare form.
                jlog warn "message: retraction of $targetId in $chatJid not sent: it could not be encrypted: $enc"
                $self Fail $id encrypt $enc
                return 1
            }
            jlog debug "message: retraction of $targetId in $chatJid not sealed ($enc): the bare <retract/> alone"
            $self WriteRetraction $id $chatJid $targetId bare
            return 1
        }
        if {![$self Waits $id]} { return 1 }
        if {$enc ne ""} {
            $self WriteRetraction $id $chatJid $targetId sealed $enc
            return 1
        }
        # No device reads OMEMO 2: as a 0.3 message, the fallback body sealed.
        set content [lmap n [RetractionContent $targetId] {
            if {[dict get $n tag] eq "body"} continue
            set n
        }]
        if {[catch {$message sealing as $mode encrypt_message $chatJid \
                "This message was retracted." $content} encs]} {
            jlog debug "message: retraction of $targetId in $chatJid not sealed for 0.3 ($encs): in the clear"
            $self WriteRetraction $id $chatJid $targetId clear
        } else {
            $self WriteRetraction $id $chatJid $targetId legacy $encs
        }
        return 1
    }

    # Write the retraction $id of $targetId in one of four forms:
    #   clear   all of it in the clear
    #   sealed  $enc, the OMEMO 2 element; the bare <retract/> beside it
    #           when the account's retract_hint allows (a server and a
    #           client without the keys then know which message went)
    #   legacy  $enc, a 0.3 message's elements, its fallback body sealed
    #   bare    the <retract/> alone: it could not be sealed. Not sent at
    #           all with retract_hint off
    method WriteRetraction {id chatJid targetId form {enc ""}} {
        set hint [$message RetractHint]
        if {$form eq "bare" && !$hint} {
            jlog inform "message: retraction of $targetId in $chatJid not sent: it could not be sealed, and retract_hint is off"
            $self Fail $id encrypt "it could not be encrypted"
            return
        }
        lassign [$message DeriveAddressing $chatJid] msgType toJid
        set emeProfile v2
        if {$form eq "legacy" && "v2" ni [lmap n $enc {::xmpp::client::omemo::profileOf $n}]} {
            set emeProfile legacy
        }
        $self Write $id [j message -to $toJid -type $msgType -id $id {
            j origin-id -ns urn:xmpp:sid:0 -id $id
            if {$form eq "sealed"} { j #as-is $enc }
            if {$form eq "legacy"} { foreach n $enc { j #as-is $n } }
            if {$form ne "sealed" || $hint} {
                j retract -ns urn:xmpp:message-retract:1 -id $targetId
            }
            if {$form eq "clear"} {
                j body -body "This message was retracted."
            } elseif {$form eq "legacy"} {
                j body -body $::xmpp::client::omemo::FALLBACK_BODY
            }
            if {$form in {clear legacy}} {
                j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:message-retract:1
            }
            if {$form in {sealed legacy}} {
                j encryption -ns urn:xmpp:eme:0 -namespace [if {$form eq "sealed"} {
                    SealedNs $enc
                } else {
                    ::xmpp::client::omemo::ns $emeProfile
                }]
            }
            j store -ns urn:xmpp:hints
        }]
    }

    # The content of a retraction: the <retract/>, its fallback body and
    # the <fallback/> marking it.
    proc RetractionContent {targetId} {
        list [j retract -ns urn:xmpp:message-retract:1 -id $targetId] \
            [j body -ns jabber:client -body "This message was retracted."] \
            [j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:message-retract:1]
    }

    # Whether the retraction $id may pass the lines before it that have
    # not left: once it has waited RetractionHoldMs for them on a live
    # stream, unless the message it takes back is one of them.
    method RetractionPasses {id} {
        set now [tacky::clock milliseconds]
        if {![dict exists $Keys $id deadline]} {
            dict set Keys $id deadline [expr {$now + $::tacky_message::RetractionHoldMs}]
            $self ArmTimer
        }
        if {$now < [dict get $Keys $id deadline]} { return 0 }
        set change [dict get $Kept $id]
        foreach row [$store rowsByTarget [dict get $change chat] [dict get $change target]] {
            if {[dict get $row server_status] in {pending uploading} && [dict get $row own_id] ne ""
                    && ![$message IsWired [dict get $row own_id]]} { return 0 }
        }
        return 1
    }

    method ArmTimer {} {
        if {$Timer ne ""} { tacky::clock after cancel $Timer }
        set Timer ""
        set now [tacky::clock milliseconds]
        set due {}
        dict for {id st} $Keys {
            if {[dict getdef $st deadline 0] > $now} { lappend due [dict get $st deadline] }
        }
        if {![llength $due]} return
        set Timer [tacky::clock after [expr {[tcl::mathfunc::min {*}$due] - $now}] [mymethod TimerFired]]
    }

    method TimerFired {} {
        set Timer ""
        set now [tacky::clock milliseconds]
        dict for {id st} $Keys {
            if {[dict exists $st deadline] && [dict get $st deadline] <= $now && [$self Waits $id]} {
                $message FlushHeld [dict get $Kept $id chat]
            }
        }
        $self ArmTimer
    }

    # ---- reactions ----------------------------------------------------

    # Our reaction set on the message at $targetTs becomes $emojis: shown
    # here at once, then sent, or kept until it can be. $sealedOnly: encrypted
    # or not at all, as is one that takes the place of such a one not sent yet.
    method react {chatJid targetTs emojis {sealedOnly 0}} {
        set targetId [$message ReferenceId $chatJid $targetTs]
        if {$targetId eq ""} return
        set sender [$message OwnReactionSenderId $chatJid]
        set label [$message OwnReactionLabel $chatJid]
        # An encrypted Matrix chat says each emoji added or taken back as
        # a Megolm event of its own (matrix.tcl React), after the set is
        # ours here.
        set writer [$message writers of $chatJid]
        set matrix [expr {$writer ne ""}]
        set carrier [if {!$matrix} {$message writers carrier $chatJid}]
        # A carrier that could not say it now refuses before the set is
        # ours here: a reaction shown and told to nobody is worse than none.
        if {$carrier ne ""} { $client $carrier Sendable $chatJid "a reaction" }
        if {$sealedOnly && !$matrix && $carrier eq ""} { $message sealedonly need react $chatJid }
        if {$sealedOnly && $matrix && ![$client $writer ReactsSealed $chatJid]} { $message sealedonly refuse react $chatJid }
        set old [$store ownReactions $chatJid $targetId $sender]
        # Whether the set its readers have of us went sealed (ReactionForm).
        set wasSealed [expr {[$store ownReactionSeal $chatJid $targetId $sender] ni {"" -}}]
        # The set the peer has: one that has not left is replaced by this one,
        # and so is one that may have, but a refusal goes back to that.
        set waiting [$self ReactionAt $chatJid $targetId]
        if {$waiting ne ""} {
            if {[dict getdef [dict get $Kept $waiting] sealed_only 0]} { set sealedOnly 1 }
            if {[$self Recall $waiting]} {
                set old [dict get $Kept $waiting old]
                set wasSealed [dict get $Kept $waiting sealed]
            }
            if {![dict exists $Wired $waiting]} { $self Drop $waiting }
        }
        # Sealed by us until it goes in the clear (send), so that what the
        # server says in our name does not replace it.
        set me [jid norm [jid bare [$client cget -jid]]]
        set seal [if {$matrix || $carrier ne ""} {
            string cat ""
        } elseif {[Encrypts [$message sealing mode $chatJid [lindex [$message DeriveAddressing $chatJid] 0]]]} {
            string cat $me
        } else {string cat -}]
        $store applyReaction $chatJid $targetId $sender $label 1 \
            $emojis [tacky::clock microseconds] local {} $seal 1
        $message EmitReactionPatch $chatJid $targetTs
        if {$matrix} {
            $client $writer React $chatJid $targetTs $old $emojis $sealedOnly
            return
        }
        if {$carrier ne ""} {
            $client $carrier React $chatJid $targetTs $old $emojis
            return
        }
        set why [$self sendReaction $chatJid $targetId $emojis [new_wire_id] $sender $old $wasSealed $sealedOnly]
        if {$why eq $::tacky_message_sealedonly::WORDS} {
            return -code error -errorcode {TACKY_MESSAGE SEND NOT_ENCRYPTED} "the reaction was not sent: $why"
        }
        if {$why ne ""} {
            return -code error -errorcode {MESSAGE REACTION ENCRYPT} "the reaction was not sent: $why"
        }
    }

    # Keep our set on a message until the server has it, in place of the
    # one kept for that message before. Its `prior` are the ids our
    # earlier sets on the message went under (outranks).
    method KeepReaction {id change} {
        set was [$self ReactionAt [dict get $change chat] [dict get $change target]]
        if {![dict exists $change prior]} {
            set prior [if {$was ne ""} {dict get $Kept $was prior}]
            dict for {sid s} $Sent {
                if {[dict get $s kind] eq "react" && [dict get $s chat] eq [dict get $change chat]
                        && [dict get $s target] eq [dict get $change target]
                        && $sid ne $id && $sid ni $prior} { lappend prior $sid }
            }
            dict set change prior $prior
        }
        if {$was ne ""} {
            dict unset Wired $was
            if {$was ne $id} { dict unset Kept $was }
        }
        $self Put $id $change
    }

    # Send our set $emojis on $targetId under the id $rid ($old: the set
    # before it, for a refusal; $wasSealed: the one its readers have went
    # sealed), or keep it: for keys, for a room that has not got us, or
    # behind a line or a change that has not left. "" or, refused, why.
    #
    # Sealed in an OMEMO 2 envelope where every device it is keyed for has
    # one, in the clear where one is on 0.3 alone, which could read it
    # nowhere else: one or the other. But where our set there before went
    # sealed a reader takes none in the clear in its place (messagestore
    # applyReaction): the new one goes sealed for the OMEMO 2 devices with
    # the same set in the clear beside it for the others, in one stanza.
    # Where nobody can be reached it is refused as a message is, never
    # sent in the clear. $sealedOnly: refused too where any of it would be.
    method sendReaction {chatJid targetId emojis rid sender old {wasSealed 0} {sealedOnly 0}} {
        lassign [$message DeriveAddressing $chatJid] msgType toJid
        set node [j reactions -ns urn:xmpp:reactions:0 -id $targetId {
            foreach e $emojis { j reaction -body $e }
        }]
        set waited [expr {[$self ReactionAt $chatJid $targetId] eq $rid}]
        set change [dict create kind react chat $chatJid target $targetId \
            at [if {$waited} {dict get $Kept $rid at} else {tacky::clock microseconds}] since "" \
            emojis $emojis sender $sender old $old sealed $wasSealed lobby 0]
        if {$sealedOnly} { dict set change sealed_only 1 }
        # A set that waited for a room's pending mode (not for a chat's
        # keys) goes by the mode: in the clear where the lobby turned out so.
        set forMode [expr {$waited && [dict get $Kept $rid lobby]}]
        lassign [$self ReactionForm $chatJid $msgType $node [expr {$waited && !$forMode}] $wasSealed] \
            form what beside
        if {$sealedOnly && ($form eq "clear" || $beside eq "1"
                || $form eq "refused" && ![$message sealedonly now $chatJid])} {
            lassign [list refused $::tacky_message_sealedonly::WORDS] form what
        }
        # Sealing it told of keys (an omemo event), and the pump that set
        # off has sent it already.
        if {$waited && [$self ReactionAt $chatJid $targetId] ne $rid} { return "" }
        if {$form eq "wait"} {
            jlog debug "message: a reaction in $chatJid waits for its OMEMO keys"
            if {$forMode || ([$message lobby pending $chatJid] && [dict exists [$message lobby marks] $chatJid])} {
                dict set change lobby 1
            }
            $self KeepReaction $rid $change
            return ""
        }
        # In a chat in the clear it goes, should it go again, by the mode
        # it finds then.
        if {$form eq "clear"} { dict set change lobby 1 }
        # A room we are out of, and mean to be in: kept until we are in
        # and its catch-up is over.
        if {$form ne "refused" && [IsRoomChatJid $chatJid]
                && ![catch {$client muc WaitsOutside [RoomOfChat $chatJid]} out] && $out} {
            $self KeepReaction $rid [dict replace $change since [tacky::clock milliseconds]]
            $message RoomWaitFor [RoomOfChat $chatJid]
            return ""
        }
        if {!$waited && $form ne "refused" && [$self queues $chatJid]} {
            $self KeepReaction $rid $change
            return ""
        }
        if {$form eq "refused" || ![$message WriteHeld]} {
            $self Drop [$self ReactionAt $chatJid $targetId]
        } else {
            $self KeepReaction $rid $change
            dict set Wired $rid [dict create to $toJid clear [expr {$form eq "clear"}]]
        }
        $self Note $rid $change
        if {$form eq "refused"} {
            jlog warn "message: a reaction in $chatJid not sent: $what"
            $self refused $chatJid $rid [if {$waited} {expr {$what eq $::tacky_message_sealedonly::WORDS
                ? $::tacky_message_sealedonly::REASON : "encrypt"}}] $what
            return $what
        }
        if {$form eq "clear"} {
            set targetTs [$store ownReactionClear $chatJid $targetId]
            if {$targetTs ne ""} { $message EmitReactionPatch $chatJid $targetTs }
        }
        $message roompace wrote $chatJid $rid
        $self WriteReaction $toJid $msgType $node $rid $what $beside
        return ""
    }

    # How the reactions $node go to $chatJid: `clear`; {sealed ENC BESIDE}
    # (ENC the OMEMO 2 element; BESIDE 1: the clear set beside it); `wait`
    # while keys are fetched; {refused WHY}. $held: the set waited for
    # keys, and a chat switched to the clear by the user since refuses it,
    # as it fails a message parked so.
    method ReactionForm {chatJid msgType node held wasSealed} {
        set mode [$message sealing mode $chatJid $msgType]
        if {![Encrypts $mode]} {
            if {$held && ![$message PlainByDefault $chatJid]} {
                return [list refused "encryption was turned off before it could be sent"]
            }
            return clear
        }
        if {![catch {
            set beside 0
            set enc [$message sealing as $mode encrypt_bodiless $chatJid [list $node]]
            if {$enc eq "" && $wasSealed} {
                set enc [$message sealing as $mode encrypt_bodiless $chatJid [list $node] all]
                # Nothing in the clear where the chat takes none.
                set beside [expr {![$message sealing mustEncrypt $chatJid]}]
            }
            set enc
        } enc opts]} {
            return [if {$enc eq ""} {string cat clear} else {list sealed $enc $beside}]
        }
        if {[lindex [dict getdef $opts -errorcode {}] 0] eq "TACKY_OMEMO_NOT_READY"} { return wait }
        if {[$message PlainByDefault $chatJid]} { return clear }
        return [list refused $enc]
    }

    # The reaction $id sent, or over; 1 when it waits no more. Our set may
    # have been changed meanwhile by another device of ours, and the older
    # one is then dropped.
    method TryReaction {id} {
        set change [dict get $Kept $id]
        set chatJid [dict get $change chat]
        set targetId [dict get $change target]
        if {[$store ownReactions $chatJid $targetId [dict get $change sender]] ne [dict get $change emojis]} {
            $self Drop $id
            return 1
        }
        $self sendReaction $chatJid $targetId [dict get $change emojis] $id [dict get $change sender] \
            [dict get $change old] [dict get $change sealed] [dict getdef $change sealed_only 0]
        set now [$self ReactionAt $chatJid $targetId]
        expr {$now eq "" || [dict exists $Wired $now]}
    }

    # The reactions stanza $rid, sealed in $enc or, "", clear. Beside the
    # ciphertext stand only the origin-id, the XEP-0380 marker and
    # <store/>, and no fallback body: a client that cannot read it shows
    # nothing, and a push service or a locked device counts an OMEMO 2
    # message with a body as a new message (hints-0.md).
    # $beside 1: the clear set too, and no XEP-0380 marker, by which a
    # client without OMEMO 2 would show a message it cannot read.
    method WriteReaction {toJid msgType node rid enc beside} {
        $client write [j message -to $toJid -type $msgType -id $rid {
            j origin-id -ns urn:xmpp:sid:0 -id $rid
            if {$enc ne ""} {
                j #as-is $enc
                if {$beside eq "1"} {
                    j #as-is $node
                } else {
                    j encryption -ns urn:xmpp:eme:0 -namespace [SealedNs $enc]
                }
            } else {
                j #as-is $node
            }
            j store -ns urn:xmpp:hints
        }]
    }

    # Whether a reaction set of ours that came back (the archive's copy,
    # another device's: $verdict) is older than the one that waits for the
    # same message: it does not replace it, now or when the archive is
    # read again.
    method outranks {chatJid verdict} {
        if {![dict size $Kept]} { return 0 }
        set target [dict get $verdict target_id]
        set row [$store refTargetTs $chatJid $target]
        dict for {id change} $Kept {
            if {[dict get $change kind] ne "react" || [dict get $change chat] ne $chatJid} continue
            set mine [dict get $change target]
            if {$mine ne $target && ($row eq "" || [$store refTargetTs $chatJid $mine] ne $row)} continue
            set ts [dict getdef $verdict order_ts [dict get $verdict timestamp]]
            set server [expr {[dict getdef $verdict clock server] ne "local"}]
            set ours 0
            foreach i [lrange [dict getdef $verdict ids {}] 1 2] {
                if {$i ne "" && $i in [dict get $change prior]} { set ours 1 }
            }
            if {!$ours && (!$server || $ts >= [dict get $change at])} { return 0 }
            if {$server} { $store reactionPassed $chatJid $mine $ts }
            return 1
        }
        return 0
    }

    # A reaction set in the store's form, kept as `read` would have found
    # it, or with "" forgotten (the suites' way in).
    method keepRow {key row} {
        if {$row eq ""} {
            $self Drop [$self ReactionAt {*}$key]
        } else {
            $self KeepReaction [dict get $row rid] [ReactionChange $key $row]
        }
    }

    # ---- the server has it, or will not -------------------------------

    # $change is with the session under $id: what a refusal of it undoes.
    method Note {id change} {
        set now [tacky::clock microseconds]
        set kind [dict get $change kind]
        set note [dict create kind $kind chat [dict get $change chat] at $now change $change]
        switch $kind {
            edit {
                set row [$store rowByOwnId [dict get $change chat] [dict get $change own]]
                dict set note own [dict get $change own]
                dict set note target_ts [if {$row ne ""} {dict get $row timestamp}]
                dict set note edit_ts [dict get $change edit_ts]
                dict set note before [dict get $change before]
            }
            retract {
                if {[dict getdef $change own ""] eq ""} return
                # The words of the ones no refusal can name any more go.
                dict for {old s} $Sent {
                    if {[dict get $s kind] eq "retract"
                            && [dict get $s at] < $now - $::tacky_message::BounceWindowUs} { dict unset Sent $old }
                }
                dict set note own [dict get $change own]
                dict set note before [dict getdef $change before [dict getdef $Words $id {}]]
                dict set note quiet [dict getdef $change quiet 0]
            }
            react {
                dict set note target [dict get $change target]
                dict set note sender [dict get $change sender]
                dict set note old [dict get $change old]
                dict set note sent [dict get $change emojis]
            }
            default return
        }
        dict set Sent $id $note
        set same [dict filter $Sent script {- s} { expr {[dict get $s kind] eq $kind} }]
        if {[dict size $same] > $SentMax} { dict unset Sent [lindex [dict keys $same] 0] }
    }

    # The chat of our correction or retraction $id, "" for no such one.
    method sentChat {id} {
        if {[dict exists $Sent $id] && [dict get $Sent $id kind] ne "react"} { return [dict get $Sent $id chat] }
        if {[dict exists $Kept $id] && [dict get $Kept $id kind] ne "react"} { return [dict get $Kept $id chat] }
    }

    # Whether a refusal may still name our retraction $id.
    method sentRetraction {id} {
        expr {[dict exists $Sent $id] && [dict get $Sent $id kind] eq "retract"}
    }

    # The server has the stanzas $ids. A refusal has its time from here.
    method done {ids} {
        if {![dict size $Kept]} return
        foreach id $ids {
            if {$id eq ""} continue
            if {[dict exists $Sent $id]} { dict set Sent $id at [tacky::clock microseconds] }
            $self Drop $id
        }
    }

    # A stanza from the archive or a room, by its ids {server own origin}:
    # an id of ours, drawn at random, is on it only when it went.
    method seen {ids} {
        if {![dict size $Kept] && ![dict size $Sent]} return
        set ours [lsort -unique [lrange $ids 1 2]]
        # A retraction the room shows stands, whatever a copy of it meets.
        # (A one-to-one one in our archive may be refused yet by the peer's
        # server.)
        foreach id $ours {
            if {[$self sentRetraction $id] && [IsRoomChatJid [dict get $Sent $id chat]]} { dict unset Sent $id }
        }
        $self done $ours
    }

    # The session did not take $ids after all: they wait again.
    method unwire {ids} {
        foreach id $ids { dict unset Wired $id }
    }

    # The room $chatJid takes nothing at this moment, our change $id neither
    # (message RoomSaysWait): it waits again as it was made. "" when $id is
    # none that may be out; `unacked` while the server's ack of it is to come,
    # else `acked`.
    method later {chatJid id} {
        if {[dict exists $Kept $id]} {
            if {[dict get $Kept $id chat] ne $chatJid} { return "" }
            set how [expr {[dict exists $Wired $id] ? "unacked" : "acked"}]
            dict unset Wired $id
            return $how
        }
        set s [dict getdef $Sent $id {}]
        if {$s eq "" || [dict get $s chat] ne $chatJid
                || [dict get $s at] < [tacky::clock microseconds] - $::tacky_message::BounceWindowUs} { return "" }
        set change [dict get $s change]
        dict unset Sent $id
        # A newer set on the same message goes in this one's place.
        if {[dict get $change kind] eq "react"
                && [$self ReactionAt $chatJid [dict get $change target]] ne ""} { return acked }
        if {[dict get $change kind] eq "retract" && ![dict exists $change before]} {
            dict set Words $id [dict get $s before]
        }
        if {![dict exists $change prior]} { dict set change prior {} }
        $self Put $id $change
        return acked
    }

    # A refusal of something of ours under $id from $chatJid (an error
    # naming it: the peer's server, a gateway, a room), or our own word
    # that it cannot go: 1 when $id was a change of ours, which is undone.
    # $only: one kind alone. Not past BounceWindowUs after the server took
    # it, nor from another chat than it went to (in a room an occupant saw
    # the id too).
    method refused {chatJid id condition text {only ""}} {
        set kind [if {[dict exists $Kept $id]} {
            dict get $Kept $id kind
        } elseif {[dict exists $Sent $id]} {
            dict get $Sent $id kind
        }]
        if {$kind ni {edit retract react} || ($only ne "" && $kind ne $only)} { return 0 }
        # One the server has not taken yet is refused in time.
        set late 1
        if {[dict exists $Kept $id] && [string equal -nocase [dict get $Kept $id chat] $chatJid]} {
            if {$kind ne "react"} { $self Note $id [dict get $Kept $id] }
            if {$kind ne "react" || [dict exists $Sent $id]} {
                $self Drop $id
                set late 0
            }
        }
        if {![dict exists $Sent $id]} { return [expr {$kind eq "retract" && !$late}] }
        set s [dict get $Sent $id]
        if {![string equal -nocase [dict get $s chat] $chatJid]} { return 0 }
        dict unset Sent $id
        if {$late && [dict get $s at] < [tacky::clock microseconds] - $::tacky_message::BounceWindowUs} { return 1 }
        switch $kind {
            edit { set ts [$self PutBackEdit $chatJid $id $s $condition] }
            retract { set ts [$self PutBackRetraction $chatJid $id $s $condition $text] }
            react { set ts [$self PutBackReaction $chatJid $id $s] }
        }
        # A reaction refused with no condition: its caller was told.
        if {$ts ne "" && ($kind ne "react" || $condition ne "")} {
            $client emit message <EditRefused> -jid $chatJid -timestamp $ts \
                -change [dict get {edit edit retract retract react reaction} $kind] -condition $condition \
                -error [if {$text ne ""} {string cat $text} else {string cat $condition}]
        }
        return 1
    }

    # Each puts the row back to what it was before the change, tells the
    # host the row, and answers the row's stamp when the refusal is to be
    # told too, else "".
    #
    # A correction: not when a newer one of ours has replaced it since.
    # What it said stays in the row's revisions, and its id an alias of the
    # row, so its copy in our own archive is not applied again.
    method PutBackEdit {chatJid id s condition} {
        # The archive's copy of the row may have moved it since.
        set row [$store rowByOwnId $chatJid [dict get $s own]]
        set at [if {$row ne ""} {dict get $row timestamp} else {dict get $s target_ts}]
        if {$at eq ""} { return "" }
        set ts [$store revertEditAt $chatJid $at [dict get $s edit_ts] [dict get $s before] \
            [tacky::clock microseconds]]
        if {$ts eq ""} { return "" }
        jlog inform "correction $id in $chatJid refused ($condition): the message back to what it said"
        $message EmitMessagePatch $chatJid $ts
        return $ts
    }

    # A retraction: the row reads again as it did. Where its words are
    # gone (kept in memory by an earlier run) it stays a tombstone, and is
    # told all the same. Nothing where a moderator took the message back
    # meanwhile.
    method PutBackRetraction {chatJid id s condition text} {
        jlog warn "message: a retraction in $chatJid not sent, or refused ($condition): $text"
        set row [$store rowByOwnId $chatJid [dict get $s own]]
        if {$row eq "" || ![dict get $row retracted] || [dict get $row moderated_by] ne ""} { return "" }
        set ts [dict get $row timestamp]
        set before [dict get $s before]
        if {[llength $before] && [$store revertRetractAt $chatJid $ts $before] ne ""} {
            $store addAlias $chatJid $id [dict get $s own]
            # A caption's words are its media row's.
            set at [dict getdef $row attached_ts 0]
            $message EmitMessagePatch $chatJid [if {$at ne "" && $at != 0} {string cat $at} else {string cat $ts}]
        }
        if {[dict get $s quiet]} { return "" }
        return $ts
    }

    # A reaction (XEP-0444 3.3: the sender MUST revert to the previous
    # state): our set on the target back to what it was before the send,
    # unless a newer one of ours has replaced it since.
    method PutBackReaction {chatJid id s} {
        set target [dict get $s target]
        set sender [dict get $s sender]
        if {[$store ownReactions $chatJid $target $sender] ne [dict get $s sent]} { return "" }
        jlog inform "reaction $id to $target in $chatJid refused: our reactions back to what they were"
        set ts [$store applyReaction $chatJid $target $sender \
            [$message OwnReactionLabel $chatJid] 1 [dict get $s old] [tacky::clock microseconds] local {} \
            [$store ownReactionSeal $chatJid $target $sender] 1]
        if {$ts ne ""} { $message EmitReactionPatch $chatJid $ts }
        return $ts
    }

    # The change $id can not go: undone, and over.
    method Fail {id condition text} {
        set change [dict get $Kept $id]
        set chatJid [dict get $change chat]
        switch [dict get $change kind] {
            edit { if {[$self refused $chatJid $id $condition $text]} return }
            retract { $self refused $chatJid $id $condition $text; return }
            react {
                $self Drop $id
                $self Note $id $change
                $self refused $chatJid $id $condition $text
                return
            }
        }
        jlog warn "message: a change ([dict get $change kind]) in $chatJid not sent ($condition): $text"
        $self Drop $id
    }

    # The session's word that $id is not written.
    method failed {id condition text} {
        if {![dict exists $Kept $id]} return
        if {[dict get $Kept $id kind] eq "react"} {
            $self refused [dict get $Kept $id chat] $id $condition $text
        } else {
            $self Fail $id $condition $text
        }
    }

    # Another retraction took the row $own of $chatJid back (a
    # moderator's, another device's; $ours: the id of our own copy, when
    # it is that): whatever becomes of ours that waits, the message is
    # gone, and nobody is told should ours not go.
    method takenBack {chatJid own ours} {
        dict for {id s} $Sent {
            if {[dict get $s kind] eq "retract" && [dict get $s chat] eq $chatJid
                    && [dict get $s own] eq $own && $ours ne $id} { dict unset Sent $id }
        }
        dict for {id change} $Kept {
            if {[dict get $change kind] ne "retract" || [dict get $change chat] ne $chatJid
                    || [dict getdef $change own ""] ne $own} continue
            dict unset Words $id
            $self Put $id [dict replace [dict remove $change before] own "" quiet 1]
        }
    }

    # Whether a correction of ours of the row $own, made after $ts, is
    # not with the server yet: one that came stamped before it is older.
    method editAfter {chatJid own ts} {
        dict for {id change} $Kept {
            if {[dict get $change kind] eq "edit" && [dict get $change chat] eq $chatJid
                    && [dict get $change own] eq $own && $ts < [dict get $change at]} { return 1 }
        }
        return 0
    }

    # ---- the stream ---------------------------------------------------

    method up {} { set UpUs [tacky::clock microseconds] }

    # No stream: a retraction's time for its keys does not run.
    method down {} {
        dict for {id st} $Keys { dict unset Keys $id deadline }
    }

    # A fresh stream: without SM what the session held is written now,
    # and nothing will say more. A room's messages it hands to muc (replay).
    method replayed {} {
        if {[$message SmHolds]} return
        set done {}
        foreach id [dict keys $Wired] {
            if {[dict exists $Kept $id] && [$self RoomOf [dict get $Kept $id chat]] eq ""} { lappend done $id }
        }
        $self done $done
    }

    # muc: the old session's message $node to a room, not written on this
    # one yet: 1 when it is a change, which waits for the room's catch-up
    # again.
    method replay {node} {
        set id [xsearch $node -get @id]
        if {$id eq "" || ![dict exists $Kept $id]} { return 0 }
        dict unset Wired $id
        if {[dict get $Kept $id kind] ne "react"} { dict set Doubt $id 1 }
        set chatJid [dict get $Kept $id chat]
        $self awaitRooms $chatJid
        tacky::clock after idle [list $message FlushHeld $chatJid]
        return 1
    }

    # So does what this module does not know, for $room.
    method holdStanza {room id node} {
        if {[$self replay $node]} return
        set to [xsearch $node -get @to]
        set chatJid [if {[xsearch $node -get @type] eq "groupchat"} {string cat $room?join} else {string cat $to}]
        $self Put $id [$self OfStanza $chatJid $id $node [tacky::clock microseconds]]
        $self awaitRooms $chatJid
    }

    # ---- a room that has not got us -----------------------------------

    # The changes that wait (in $only alone when given) for a room that
    # does not have us: counted from now, or as kept; and the room waited for.
    method awaitRooms {{only ""}} {
        set now [tacky::clock milliseconds]
        foreach chatJid [if {$only ne ""} {list $only} else {$self chats}] {
            set room [$self RoomOf $chatJid]
            if {$room eq ""} continue
            if {![$client muc InRoomNow $room]} {
                foreach w [$self waiting $chatJid] {
                    lassign $w - kind id
                    # A reaction in a room's private chat goes as in any chat.
                    if {$kind eq "react" && ![IsRoomChatJid $chatJid]} continue
                    if {[dict get $Kept $id since] eq ""} {
                        $self Put $id [dict replace [dict get $Kept $id] since $now]
                    }
                }
            }
            $message RoomWaitFor $room
            $message RoomRetrySoon $room
        }
    }

    # Since when, ms, each change has waited for $room.
    method sinces {room} {
        set out {}
        dict for {id change} $Kept {
            if {[dict get $change since] eq ""} continue
            if {[dict get $change kind] eq "react"
                    ? [dict get $change chat] eq "$room?join"
                    : [$self Waits $id] && [$self RoomOf [dict get $change chat]] eq $room} {
                lappend out [dict get $change since]
            }
        }
        return $out
    }

    # What waited for $room fails, undone as a refused one is: all of it,
    # or what has waited since $until (ms). The corrections and retractions
    # first, then the reactions: the order the host is told in.
    method roomOver {room condition text {until ""}} {
        set reactions {}
        dict for {id change} $Kept {
            set since [dict get $change since]
            if {[dict get $change kind] eq "react"} {
                if {[dict get $change chat] eq "$room?join" && $since ne ""
                        && ($until eq "" || $since <= $until)} { lappend reactions $id }
                continue
            }
            if {![$self Waits $id] || [$self RoomOf [dict get $change chat]] ne $room
                    || $until ne "" && ($since eq "" || $since > $until)} continue
            $self Fail $id $condition $text
        }
        foreach id $reactions { $self Fail $id $condition $text }
    }

    # Every change that waits is tried, the archive having had its say.
    # A correction whose keys ParkedMaxPasses connects did not bring is
    # put back, as a line parked so long fails.
    method retryAll {} {
        dict for {id st} $Keys {
            if {![dict exists $st mode] || ![$self Waits $id] || [dict get $Kept $id kind] ne "edit"} continue
            dict incr st passes
            dict set Keys $id $st
            if {[dict get $st passes] >= $::tacky_message::ParkedMaxPasses
                    && [tacky::clock microseconds] - [dict get $Kept $id at] >= $::tacky_message::ParkedMinAgeUs} {
                $self Fail $id encrypt "no OMEMO keys for the recipient after [dict get $st passes] connections"
            }
        }
        foreach chatJid [$self chats] { $message FlushHeld $chatJid }
    }

    # A room's private chat $from is $to now, the same person's: what
    # waits there and what a refusal may name go with it. A reaction set
    # the new chat holds a newer one for is dropped.
    method moved {from to} {
        dict for {id change} $Kept {
            if {[dict get $change chat] ne $from} continue
            if {[dict get $change kind] ne "react"} {
                $self Put $id [dict replace $change chat $to]
                continue
            }
            set wired [dict getdef $Wired $id ""]
            $self Drop $id
            set there [$self ReactionAt $to [dict get $change target]]
            if {$there ne "" && [dict get $Kept $there at] > [dict get $change at]} continue
            $self KeepReaction $id [dict replace $change chat $to]
            if {$wired ne ""} { dict set Wired $id $wired }
        }
        dict for {id s} $Sent {
            if {[dict get $s chat] eq $from} { dict set Sent $id chat $to }
        }
    }
}
# The module's own procs (Encrypts, RoomOfChat, NeverLeft, StanzaProfiles,
# SealedNs) by their bare names, as its methods call them.
namespace eval ::tacky_message_changes { namespace path [list ::tacky_message {*}[namespace path]] }
