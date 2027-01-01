if 0 {
    tacky_matrix_ownevents - what we write into a chat of Megolm, and the events
    it is known by: lines, corrections, reactions, retractions (megolm-0 6):
    the part `ownevents`.

    Each is a row or a change of one here first, and then a job of the send
    queue; one that cannot go is undone and told (ChangeRefused,
    RetractRefused). A change names the event of its target: between XMPP
    accounts an event's id is its stanza's, through a gateway it is told
    later, and may be told before the row is here (EvOf, aliases).

    Reactions: Matrix gives one emoji an event and takes one back by redacting
    that event; XEP-0444, which the message module keeps, says a sender's
    whole set at once. So react/<target> holds {mxid {key evid ...}} a target,
    reactev/<evid> the event itself with the stanza it came on, and every
    change hands the message module the sender's set as an ordinary
    <reactions/> node, which resolves the sender, authorizes and stores it as
    any reaction.

    The face:
      Send, Edit, Retract, React, Resend   the message module's, for a chat of ours
      PutMentions, MentionKids   whom a line names, written and read
      EventOf CHAT ROW       the event id of a line, "" while it has none
      KnowOwnEvent, OwnEventId, OwnAlias   an event of ours has its id
      ReactionNode, Unreact  a reaction that came, or was taken back
      ChangeRefused, RetractRefused   the queue's: it did not go

    In the store: react/, reactev/ (rows.tcl's head).
}

tacky::type tacky_matrix_ownevents {
    option -client -readonly yes
    option -matrix -readonly yes
    option -rows -readonly yes
    option -olmusers -readonly yes
    option -eventfiles -readonly yes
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
    # The part `users`.
    variable olmusers
    # The part eventfiles.
    variable eventfiles
    # The part `bridge`.
    variable bridge

    # {target key} -> 1: a reaction of ours on its way that is not wanted any
    # more.
    variable Unwanted {}
    variable ReactSeq 0
    # XMPP id -> {chat event id} of our events other devices sent, as the
    # gateway's <sent/> told them (the newest EVOF_MAX).
    variable EvOf {}

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set matrix $options(-matrix)
        set olmrows $options(-rows)
        set olmusers $options(-olmusers)
        set eventfiles $options(-eventfiles)
        set bridge $options(-bridge)
        set sendqueue $options(-sendqueue)
        set eventsin $options(-eventsin)
    }

    # message send on a Matrix chat: the row first (pending, `encryption
    # matrix`), then the plan -- the room, its members' devices, the outbound
    # session, the room key to every device that lacks it -- and the Megolm
    # event; the row is sent on the gateway's <sent/> and failed on an error.
    method Send {args} {
        array set opts {-body "" -reply_to_ts "" -require_encryption 0}
        array set opts $args
        set chat $opts(-chat)
        # stickers send's sticker (since 1.3.0): an m.sticker (SendSticker).
        if {[info exists opts(-sticker)] && $opts(-sticker) ne ""} {
            return [$eventfiles SendSticker $chat $opts(-body) $opts(-sticker) \
                [string is true -strict $opts(-require_encryption)]]
        }
        # Whom it names, checked before a row is made, as message.tcl `send`
        # does.
        set mentions [$self OwnMentions $chat [CheckMentions $opts(-body) \
            [if {[info exists opts(-mentions)]} {$self Takes $chat $opts(-mentions)}]]]
        set row [$self OwnRow $chat $opts(-body) $opts(-reply_to_ts)]
        dict set row mentions $mentions
        set ts [dict get $row timestamp]
        set replyEvid [dict get $row reply_evid]
        # send_location's place (since 1.3.0): an m.location (LocationJob).
        set loc [if {[info exists opts(-location)]} {string cat $opts(-location)}]
        if {$loc ne ""} { dict set row location $loc }
        if {[string is true -strict $opts(-require_encryption)]} { $client message sealedonly mark $ts $chat }
        $client message messagestore store [list [dict remove $row reply_evid]]
        $client message HandleInsertion $chat [list $ts] 1
        if {$loc ne ""} {
            $sendqueue Enqueue $chat [$self LocationJob $ts $opts(-body) $loc $replyEvid]
        } else {
            $sendqueue Enqueue $chat [dict create kind message oid $ts body $opts(-body) reply $replyEvid]
        }
        return $ts
    }

    # MENTIONS, as far as CHAT takes any: a gateway's takes none yet.
    method Takes {chat mentions} {
        if {$mentions ne "" && [$bridge claims $chat] ne "0"} { return {} }
        return $mentions
    }

    # The checked mentions CHECKED of a send to CHAT, each as the row keeps
    # it (message.tcl ResolveMentions).
    method OwnMentions {chat checked} {
        if {![llength $checked]} { return {} }
        $client message ResolveMentions $chat $checked
    }

    # Content C with the mentions of ours it carries (megolm-0 §6): Matrix's
    # m.mentions, and beside it each with its place in the body, which
    # Matrix has no field for.
    method PutMentions {c chat mentions} {
        if {![llength $mentions]} { return $c }
        set room [regsub {\?join$} $chat {}]
        set users {}
        set all 0
        foreach m $mentions {
            if {[dict getdef $m kind ""] eq "everyone"} { set all 1; continue }
            set who [dict getdef $m jid ""]
            if {$who eq "" && [MentionUriInRoom [dict get $m uri] $room]
                    && ![catch {$client muc MentionIds $room [jid resource [MentionUriJid [dict get $m uri]]]} ids]} {
                set who [lindex $ids 1]
            }
            if {$who eq "" || [catch {$olmusers MxidOfJid [jid norm [jid bare $who]]} mxid] || $mxid eq ""} continue
            if {$mxid ni $users} { lappend users $mxid }
        }
        set mm [::tacky::xmpp::matrix::jobj]
        if {[llength $users]} {
            set mm [::tacky::xmpp::matrix::jput $mm user_ids [::tacky::xmpp::matrix::StrArr $users]]
        }
        if {$all} { set mm [::tacky::xmpp::matrix::jput $mm room [::tacky::xmpp::matrix::jbool 1]] }
        set c [::tacky::xmpp::matrix::jput $c m.mentions $mm]
        ::tacky::xmpp::matrix::jput $c $::tacky::xmpp::client::matrix::F_MENTIONS \
            [::tacky::xmpp::matrix::jarr {*}[lmap m $mentions {
                ::tacky::xmpp::matrix::jobj {*}[concat {*}[lmap k {begin end uri kind jid occupant_id role} {
                    if {[dict getdef $m $k ""] eq ""} continue
                    list $k [if {$k in {begin end}} {
                        ::tacky::xmpp::matrix::jint [dict get $m $k]
                    } else {
                        ::tacky::xmpp::matrix::jstr [dict get $m $k]
                    }]
                }]]
            }]]
    }

    # The nodes of whom content C names, over BODY as it is shown (SHIFT
    # characters of ours before it), as an ordinary message carries them: a
    # peer's word, so each is held to what a send of ours may say and one
    # that is not is left out. At most 64, as message.tcl reads.
    method MentionKids {c body {shift 0}} {
        set listed [::tacky::xmpp::matrix::jlist [::tacky::xmpp::matrix::jget $c $::tacky::xmpp::client::matrix::F_MENTIONS]]
        set out {}
        foreach el [lrange $listed 0 63] {
            if {[::tacky::xmpp::matrix::jkind $el] ne "object"} continue
            set m [dict create]
            foreach k {begin end uri kind jid occupant_id role} {
                set v [::tacky::xmpp::matrix::jval $el $k]
                if {$v ne ""} { dict set m $k $v }
            }
            if {![catch {CheckMentions $body [list $m]} ok]} {
                lassign $ok m
                if {![dict exists $m kind] && ([dict exists $m jid] || [dict exists $m occupant_id])} { dict set m kind user }
                lappend out $m
            }
        }
        if {[llength $listed]} { return [MentionNodes $out $shift] }
        # Another implementation's, with no places: whom alone.
        set kids {}
        set mm [::tacky::xmpp::matrix::jget $c m.mentions]
        foreach u [lrange [::tacky::xmpp::matrix::jlist [::tacky::xmpp::matrix::jget $mm user_ids]] 0 62] {
            if {[::tacky::xmpp::matrix::jkind $u] ne "string"
                    || [catch {::tacky::xmpp::megolm::user_jid [::tacky::xmpp::matrix::jval $u]} who] || $who eq ""} continue
            lappend kids [Node mention [dict create jid $who] {} "" urn:xmpp:mentions:0]
        }
        if {[::tacky::xmpp::matrix::jval $mm room] eq "true"} {
            lappend kids [Node mention {mentions urn:xmpp:mentions:0#channel} {} "" urn:xmpp:mentions:0]
        }
        return $kids
    }

    # The job of our location LOC (send_location's dict {lat lon accuracy
    # text description}) under the row OID saying BODY: an m.location whose
    # geo_uri is the place's RFC 5870 URI, MSC3488's
    # org.matrix.msc3488.location beside it with the place's name.
    method LocationJob {oid body loc reply} {
        dict create kind location oid $oid body $body geo [GeoUri $loc] \
            description [dict getdef $loc description ""] reply $reply
    }

    # message.tcl's words for what it refuses, as the errorcode's last word.
    # A file and an album are carried since phase 2 (SendFile), a reaction
    # since 1.2.0 (React): message.tcl routes them here, so they are not
    # refused.
    method RefuseWrite {what} {
        if {$what in {"a file" "an album" "a reaction"}} return
        set word [dict getdef {"a reaction" reaction "an album" album forwarding forward
            "a file" file} $what $what]
        return -code error -errorcode [list MATRIX REFUSED $word] \
            "$what is not available in an encrypted Matrix chat yet"
    }

    # The wire id a row is known by.
    proc RowId {row} {
        foreach k {server_id origin_id own_id} {
            if {[dict get $row $k] ne ""} { return [dict get $row $k] }
        }
        return ""
    }

    # A row of ours for CHAT saying BODY, pending, in reply to the row at
    # REPLYTS ("" for none): its reply_evid the event id the reply names
    # ("" when it names none), which is no column.
    method OwnRow {chat body replyTs} {
        set ts [tacky::clock microseconds]
        set me [$client cget -jid]
        set row [dict create timestamp $ts chat_jid $chat \
            from_jid [jid norm [jid bare $me]] from_resource [jid resource $me] body $body \
            server_id "" own_id $ts origin_id $ts reply_id "" reply_to "" raw_xml "" \
            server_status pending encryption matrix sender_fp "" fail_reason "" reply_evid ""]
        if {$replyTs ne ""} {
            set target [$client message messagestore rowAt $chat $replyTs]
            if {$target ne ""} {
                set evid [$self EventOf $chat $target]
                dict set row reply_evid $evid
                dict set row reply_id [if {$evid ne ""} {string cat $evid} else {RowId $target}]
                dict set row reply_to [dict get $target from_jid]
            }
        }
        return $row
    }

    # The Matrix event id of a stored row: an incoming row's origin-id, our
    # own send's alias from the gateway's <sent/>; "" when not known.
    method EventOf {chat row} {
        foreach k {origin_id server_id own_id} {
            set v [dict get $row $k]
            if {[string index $v 0] eq "\$"} { return $v }
        }
        set own [dict get $row own_id]
        if {$own ne ""} {
            foreach a [$client message messagestore aliasesOf $chat $own] {
                if {[string index $a 0] eq "\$"} { return $a }
            }
            # Our message another device sent, its event id told by a
            # <sent/> before this row's chat was known (OwnEventId).
            if {[dict exists $EvOf $own]} {
                set evid [lindex [dict get $EvOf $own] 1]
                $self OwnAlias [Bare $chat] $own $evid
                return $evid
            }
            # Between XMPP accounts our event's id is its XMPP id's
            # (megolm-0 §6), whatever was heard of it.
            if {[$bridge claims $chat] eq "0"} { return [::tacky::xmpp::megolm::event_id $own] }
        }
        return ""
    }

    # message.tcl RetrySend: the same id again, re-encrypted, and after it
    # what an earlier process still had to say about it (KeptGo).
    method Resend {msg} {
        set chat [dict get $msg chat_jid]
        $self ResendLine $msg
        if {[$olmrows KeyCount job]} {
            $sendqueue KeptGo $chat
            $sendqueue Pump $chat
        }
    }

    method ResendLine {msg} {
        set chat [dict get $msg chat_jid]
        set oid [dict get $msg own_id]
        if {[$sendqueue Queued $chat $oid]} return
        set row [$client message messagestore rowByOwnId $chat $oid]
        if {$row eq "" || [dict get $row server_status] ne "pending"} return
        set reply ""
        if {[dict get $row reply_id] ne "" && [string index [dict get $row reply_id] 0] eq "\$"} {
            set reply [dict get $row reply_id]
        }
        if {[dict getdef $row location ""] ne ""} {
            $sendqueue Enqueue $chat [$self LocationJob $oid [dict get $row body] [dict get $row location] $reply]
            return
        }
        if {[llength [dict getdef $row attachments {}]]} {
            set content [$eventfiles ContentOfRow $row]
            if {$content ne ""} {
                $sendqueue Enqueue $chat [dict create kind file oid $oid content $content reply $reply \
                    etype [expr {[dict getdef $row sticker 0] ? "m.sticker" : "m.room.message"}]]
            }
            return
        }
        $sendqueue Enqueue $chat [dict create kind message oid $oid body [dict get $row body] reply $reply]
    }

    # message edit on a Matrix chat: an m.replace of our message, applied
    # here at once (its prior form kept as a revision).
    method Edit {args} {
        array set opts {-require_encryption 0}
        array set opts $args
        set chat $opts(-chat)
        set row [$client message messagestore rowAt $chat $opts(-timestamp)]
        if {$row eq "" || [dict get $row own_id] eq ""} return
        set evid [$self EventOf $chat $row]
        set oid [tacky::clock microseconds]
        # Encrypted or not at all: as message.tcl `edit` has it, one of a line held
        # to it, or behind a correction that is, is too, and the line, which has
        # the new words from here on and may go again with them (ResendLine).
        set own [dict get $row own_id]
        set sealedOnly [expr {[string is true -strict $opts(-require_encryption)]
            || ([dict get $row server_status] ne "" && [$client message sealedonly held $own])
            || [$sendqueue sealedEdit $chat $own]}]
        if {$sealedOnly} { $client message sealedonly hold $chat $row }
        set stamp [dict create encryption matrix sender_fp ""]
        set before [$client message messagestore editStateAt $chat [dict get $row timestamp]]
        # Those the new words still have, as message.tcl `edit` keeps them.
        set mentions [KeptMentions [dict get $row body] $opts(-body) [dict get $row mentions]]
        dict set stamp columns [dict create mentions $mentions]
        set targetTs [$client message messagestore applyEditAt $chat [dict get $row timestamp] \
            $opts(-body) "" $oid $stamp local]
        if {$targetTs ne ""} { $client message EmitMessagePatch $chat $targetTs }
        $sendqueue Enqueue $chat [dict create kind edit oid $oid body $opts(-body) target $evid \
            target_oid [dict get $row own_id] mentions $mentions before $before \
            sealed_only $sealedOnly]
    }

    # message retract on a Matrix chat: <redact/> to the gateway, then the
    # row retracted here with what it said kept (rule 1).
    method Retract {args} {
        array set opts $args
        set chat $opts(-chat)
        set row [$client message messagestore rowAt $chat $opts(-timestamp)]
        if {$row eq "" || [dict get $row kind] ne "message"} return
        if {[$bridge claims $chat] eq "wait"} {
            $self RetractRefused $chat [dict get $row timestamp] [$matrix WhyShut $chat]
            return
        }
        set evid [$self EventOf $chat $row]
        if {$evid ne ""} {
            $self Redact $chat [dict get $row timestamp] $evid
            return
        }
        set own [dict get $row own_id]
        if {$own eq ""} {
            return -code error -errorcode {MATRIX NO_EVENT} "the message has no Matrix event id"
        }
        $bridge eventId $own [mymethod OnEventId $chat [dict get $row timestamp] $own]
    }

    method OnEventId {chat ts own verdict evid} {
        if {$verdict ne "ok"} {
            jlog inform "matrix: no event id for $own in $chat: $evid"
            $client emit matrix <DecryptFailed> -jid [Bare $chat] -reason check -code retract_unknown \
                -text "The message could not be retracted: the gateway does not know it."
            return
        }
        if {$evid eq ""} return
        catch {$client message messagestore addAlias $chat $evid $own}
        $self Redact $chat $ts $evid
    }

    method Redact {chat ts evid} {
        if {[$bridge claims $chat] eq "0"} {
            # megolm-0 §6: an m.room.redaction inside Megolm, and our row
            # retracted with what it said kept, once it went (Done).
            $self NativeRedact $chat $evid $ts
            return
        }
        $bridge takeBack $chat $evid [mymethod OnRedacted $chat $ts]
    }

    # $ts: the stamp of the row it retracts; "" for a reaction's.
    method NativeRedact {chat evid {ts ""}} {
        $sendqueue Enqueue $chat [dict create kind event oid [tacky::clock microseconds] retracts $ts \
            type m.room.redaction content [::tacky::xmpp::matrix::jobj \
                redacts [::tacky::xmpp::matrix::jstr $evid]]]
    }

    method OnRedacted {chat ts verdict why} {
        if {$verdict ne "ok"} {
            $self RetractRefused $chat $ts $why
            return
        }
        set t [$client message Retract $chat $ts]
        if {$t ne ""} { $client message EmitRetracted $chat $t }
    }

    # The correction or the reaction JOB did not go: undone here, as
    # message.tcl undoes one that is refused, and the host told why.
    method ChangeRefused {chat job why {cond delivery}} {
        set ms [list $client message messagestore]
        if {[dict get $job kind] eq "edit"} {
            set change edit
            set row [{*}$ms rowByOwnId $chat [dict get $job target_oid]]
            if {$row eq ""} return
            set ts [{*}$ms revertEditAt $chat [dict get $row timestamp] [dict get $job oid] \
                [dict getdef $job before ""] [tacky::clock microseconds]]
            if {$ts eq ""} return
            $client message EmitMessagePatch $chat $ts
        } elseif {[dict getdef $job react ""] ne ""} {
            set change reaction
            lassign [dict get $job react] target key
            set row [{*}$ms rowByTarget $chat $target]
            if {$row eq ""} return
            set id [$client message ReferenceId $chat [dict get $row timestamp]]
            set own [$client message OwnReactionSenderId $chat]
            set set [{*}$ms ownReactions $chat $id $own]
            if {$key ni $set} return
            set ts [{*}$ms applyReaction $chat $id $own [$client message OwnReactionLabel $chat] 1 \
                [lsearch -all -inline -not -exact $set $key] [tacky::clock microseconds] local {} "" 1]
            if {$ts eq ""} return
            $client message EmitReactionPatch $chat $ts
        } else {
            return
        }
        if {$why eq $::tacky_message_sealedonly::WORDS} { set cond $::tacky_message_sealedonly::REASON }
        jlog inform "matrix: a change of ours in $chat did not go: $why"
        $client emit message <EditRefused> -jid $chat -timestamp $ts -change $change \
            -condition $cond -error $why
    }

    # The message at $ts was not taken back: the row stands, the host told.
    method RetractRefused {chat ts why {cond delivery}} {
        jlog inform "matrix: the redaction in $chat did not go: $why"
        $client emit message <EditRefused> -jid $chat -timestamp $ts -change retract \
            -condition $cond -error $why
    }

    # Our reaction KEY on the event TARGET, on its way, is not wanted any more
    # (ON 1): taken back as it arrives; 0 when it did not go.
    method unwanted {target key on} {
        if {$on} { dict set Unwanted [list $target $key] 1 } else { dict unset Unwanted [list $target $key] }
    }

    # A decrypted m.reaction: the sender's set with it, as a node; "" for
    # anything else of rel_type.
    method ReactionNode {stanza f chat c senderEd} {
        set rel [::tacky::xmpp::matrix::jget $c m.relates_to]
        if {[::tacky::xmpp::matrix::jval $rel rel_type] ne "m.annotation"} { return "" }
        set target [::tacky::xmpp::matrix::jval $rel event_id]
        set key [::tacky::xmpp::matrix::jval $rel key]
        set evid [dict get $f id]
        set mxid [dict get $f sender]
        # Our own event through a carbon names no sender: it is ours.
        if {$mxid eq "" && ![catch {jid norm [jid bare [xsearch $stanza -get @from]]} fb]
                && $fb eq [jid norm [jid bare [$client cget -jid]]]} {
            set mxid [$olmrows OwnMxid]
        }
        if {$target eq "" || $key eq "" || $mxid eq ""} { return "" }
        if {$evid eq ""} { set evid [xsearch $stanza origin-id -ns urn:xmpp:sid:0 -get @id] }
        if {$evid eq ""} { set evid [xsearch $stanza -get @id] }
        if {$evid eq ""} { return "" }
        # Our own devices also name our message by its XMPP id, all a device
        # that read our send through a carbon knows it by (as an edit's
        # org.tacky.replaces_xmpp_id).
        $self KnowOwnEvent [Bare $chat] $target
        set xTarget [::tacky::xmpp::matrix::jval $c org.tacky.reacts_to_xmpp_id]
        if {$xTarget ne "" && ![$eventsin TargetIsEvent $chat $target]} { set target $xTarget }
        set kids [Kept $stanza]
        set attrs [dict get $stanza attrs]
        set ns [StanzaNs $stanza]
        set target [$self NoteReaction $target $mxid $key $evid $attrs $kids $ns $senderEd [Bare $chat]]
        set n [$self ReactionsNode $target $mxid $attrs $kids $ns $senderEd]
        if {[dict exists $stanza archived]} { dict set n archived [dict get $stanza archived] }
        return $n
    }

    method NoteReaction {target mxid key evid attrs kids ns fp {chat ""}} {
        # Our reaction's carbon (named by its XMPP id) after the gateway
        # told its event id, or its target ours by its XMPP id once the
        # event id is a row's (OwnEventId): kept by the event ids.
        if {[dict exists $EvOf $evid]} { set evid [lindex [dict get $EvOf $evid] 1] }
        if {[dict exists $EvOf $target]} {
            set t [lindex [dict get $EvOf $target] 1]
            if {[$eventsin TargetIsEvent $chat $t] || [$self OwnAlias $chat $target $t]} {
                if {[$olmrows Has react/$target]} { $self RekeyTarget $target $t }
                set target $t
            }
        }
        set r [$olmrows Get react/$target]
        set mine [dict getdef $r $mxid {}]
        if {![dict exists $mine $key]} { dict set mine $key $evid }
        dict set r $mxid $mine
        $olmrows commit [list [$olmrows PutOp react/$target $r] \
            [$olmrows PutOp reactev/$evid [dict create target $target mxid $mxid key $key \
                attrs $attrs kids $kids ns $ns fp $fp chat $chat]]]
        return $target
    }

    # MXID's set on TARGET as a message.tcl node: <reactions id=TARGET/>
    # with one <reaction/> per key, on the routing it came with.
    method ReactionsNode {target mxid attrs kids ns fp} {
        set rx {}
        foreach k [dict keys [dict getdef [$olmrows Get react/$target] $mxid {}]] {
            lappend rx [Node reaction {} {} $k]
        }
        lappend kids [Node reactions [dict create id $target] $rx "" urn:xmpp:reactions:0]
        set n [Node message $attrs $kids "" $ns]
        dict set n matrix_decrypted 1
        dict set n sender_fp $fp
        return $n
    }

    # A reaction event redacted: gone from its sender's set, the set said
    # again (later, outside the stanza being opened).
    method Unreact {chat evid} {
        set e [$olmrows Get reactev/$evid]
        set target [dict get $e target]
        set mxid [dict get $e mxid]
        set r [$olmrows Get react/$target]
        set mine [dict getdef $r $mxid {}]
        set key [dict get $e key]
        if {[dict getdef $mine $key ""] eq $evid} { dict unset mine $key }
        if {[dict size $mine]} { dict set r $mxid $mine } else { dict unset r $mxid }
        set ops [list [$olmrows DelOp reactev/$evid]]
        lappend ops [expr {[dict size $r] ? [$olmrows PutOp react/$target $r] : [$olmrows DelOp react/$target]}]
        $olmrows commit $ops
        $matrix LaterDo [mymethod DeliverNode [$self ReactionsNode $target $mxid [dict get $e attrs] \
            [dict get $e kids] [dict get $e ns] [dict get $e fp]]]
    }

    method DeliverNode {node} { $client message OnMessage $node }

    # message.tcl SetReactions on an encrypted Matrix chat, our set on the
    # message at TARGETTS gone from OLD to NEW (already applied here): an
    # m.reaction for each emoji added, a redaction of our reaction event for
    # each taken back (one not yet sent is not sent, one whose event id has
    # not been told is redacted when it is: Unqueue).
    method React {chat targetTs old new {sealedOnly 0}} {
        set row [$client message messagestore rowAt $chat $targetTs]
        if {$row eq ""} return
        set target [$self EventOf $chat $row]
        if {$target eq ""} {
            return -code error -errorcode {MATRIX NO_EVENT} \
                "the message has no Matrix event id yet"
        }
        set mine [dict getdef [$olmrows Get react/$target] [$olmrows OwnMxid] {}]
        foreach k $new {
            if {$k in $old || [dict exists $mine $k]} continue
            # Wanted again before the first has an id: that one stands.
            if {[dict exists $Unwanted [list $target $k]]} { dict unset Unwanted [list $target $k]; continue }
            set c [::tacky::xmpp::matrix::jobj m.relates_to [::tacky::xmpp::matrix::jobj \
                rel_type [::tacky::xmpp::matrix::jstr m.annotation] \
                event_id [::tacky::xmpp::matrix::jstr $target] \
                key [::tacky::xmpp::matrix::jstr $k]]]
            if {[dict get $row own_id] ne ""} {
                set c [::tacky::xmpp::matrix::jput $c org.tacky.reacts_to_xmpp_id \
                    [::tacky::xmpp::matrix::jstr [dict get $row own_id]]]
            }
            $sendqueue Enqueue $chat [dict create kind event oid r[tacky::clock microseconds].[incr ReactSeq] \
                type m.reaction content $c react [list $target $k] \
                sealed_only $sealedOnly]
        }
        foreach k $old {
            if {$k in $new} continue
            set evid [dict getdef $mine $k ""]
            if {$evid eq ""} { $sendqueue Unqueue $chat $target $k; continue }
            $self TakeBack $chat $evid
        }
    }

    # Whether all of a reaction goes sealed: between XMPP accounts. Through a
    # gateway its relation, the emoji in it, stands beside the ciphertext
    # (sendqueue PlanEncrypt).
    method ReactsSealed {chat} { expr {[$bridge claims $chat] eq "0"} }

    # Our reaction event EVID taken back.
    method TakeBack {chat evid} {
        switch -- [$bridge claims $chat] {
            0 {
                if {[string index $evid 0] ne "\$"} { set evid [::tacky::xmpp::megolm::event_id $evid] }
                $self NativeRedact $chat $evid
                $self OnReactionRedacted $chat $evid ok ""
                return
            }
            wait {
                $self OnReactionRedacted $chat $evid error [$matrix WhyShut $chat]
                return
            }
        }
        if {[string index $evid 0] ne "\$"} {
            # Our reaction another device sent, known here by its XMPP
            # id only (the word that it was sent did not reach this
            # device): its event id asked first.
            $bridge eventId $evid [mymethod OnReactionEventId $chat $evid]
            return
        }
        $bridge takeBack $chat $evid [mymethod OnReactionRedacted $chat $evid]
    }

    method OnReactionEventId {chat oid verdict answer} {
        set evid [if {$verdict eq "ok"} {string cat $answer}]
        if {[string index $evid 0] ne "\$"} {
            jlog inform "matrix: taking a reaction back in $chat: the gateway does not know $oid"
            return
        }
        $self OwnEventId [Bare $chat] $oid $evid
        $bridge takeBack $chat $evid [mymethod OnReactionRedacted $chat $evid]
    }

    # The gateway's <sent/> for a reaction of ours: its event id kept.
    method OwnReactionSent {chat target key evid} {
        lassign [$sendqueue Addressing $chat] mtype to
        set attrs [dict create from [$client cget -jid] to $to type $mtype]
        $self NoteReaction $target [$olmrows OwnMxid] $key $evid $attrs {} jabber:client "" [Bare $chat]
        if {[dict exists $Unwanted [list $target $key]]} {
            dict unset Unwanted [list $target $key]
            $self TakeBack $chat $evid
        }
    }

    method OnReactionRedacted {chat evid verdict why} {
        if {$verdict ne "ok"} {
            jlog inform "matrix: taking a reaction back in $chat was refused: $why"
            return
        }
        if {![$olmrows Has reactev/$evid]} return
        set e [$olmrows Get reactev/$evid]
        set target [dict get $e target]
        set r [$olmrows Get react/$target]
        set me [$olmrows OwnMxid]
        set mine [dict getdef $r $me {}]
        dict unset mine [dict get $e key]
        if {[dict size $mine]} { dict set r $me $mine } else { dict unset r $me }
        $olmrows commit [list [$olmrows DelOp reactev/$evid] \
            [expr {[dict size $r] ? [$olmrows PutOp react/$target $r] : [$olmrows DelOp react/$target]}]]
    }

    # Our event of XMPP id OID in CHAT is Matrix's EVID (a <sent/> naming
    # an id this device did not send just now): our reaction event kept
    # under OID re-keyed to EVID, so a take-back from here redacts the
    # right event; the reactions to our message kept under OID (ours read
    # off its carbon by org.tacky.reacts_to_xmpp_id) moved under EVID,
    # where a peer's reaction to it is kept; and the pair remembered for a
    # carbon still to come (NoteReaction).
    method OwnEventId {chat oid evid} {
        if {$oid eq "" || [string index $evid 0] ne "\$" || [string index $oid 0] eq "\$"} return
        if {[$olmrows Has reactev/$oid]} { $self RekeyReaction $oid $evid }
        if {[$olmrows Has react/$oid]} { $self RekeyTarget $oid $evid }
        dict set EvOf $oid [list $chat $evid]
        if {[dict size $EvOf] > $::tacky::xmpp::client::matrix::EVOF_MAX} {
            set EvOf [dict remove $EvOf [lindex [dict keys $EvOf] 0]]
        }
    }

    # EVID made an alias of our row of XMPP id OID in CHAT, when CHAT holds
    # one (a carbon's row; a <sent/> that came before the room was known
    # left it without): 1 when the row is there.
    method OwnAlias {chat oid evid} {
        if {$chat eq "" || $oid eq "" || [catch {$client message messagestore rowByTarget $chat $oid} row]
                || $row eq "" || [dict get $row own_id] eq ""} { return 0 }
        catch {$client message messagestore addAlias $chat $evid $oid}
        return 1
    }

    # A relation in CHAT names EVID, no row's here: when a <sent/> told it
    # is our message another device sent, that row takes it as an alias,
    # and the reactions kept on its XMPP id move onto it.
    method KnowOwnEvent {chat evid} {
        if {$evid eq "" || [$eventsin TargetIsEvent $chat $evid]} return
        set oid [$self OidOfEvent $evid]
        if {$oid eq "" || ![$self OwnAlias $chat $oid $evid]} return
        if {[$olmrows Has react/$oid]} { $self RekeyTarget $oid $evid }
    }

    # The XMPP id of our event EVID another device sent, "" when no <sent/>
    # named it here (EvOf).
    method OidOfEvent {evid} {
        if {[string index $evid 0] ne "\$"} { return "" }
        dict for {oid v} $EvOf {
            if {[lindex $v 1] eq $evid} { return $oid }
        }
        return ""
    }

    # Our reaction event kept as OLD (its XMPP id) known as NEW.
    method RekeyReaction {old new} {
        set e [$olmrows Get reactev/$old]
        set target [dict get $e target]
        set mxid [dict get $e mxid]
        set key [dict get $e key]
        set ops [list [$olmrows DelOp reactev/$old] [$olmrows PutOp reactev/$new $e]]
        set r [$olmrows Get react/$target]
        if {[dict exists $r $mxid $key] && [dict get $r $mxid $key] eq $old} {
            dict set r $mxid $key $new
            lappend ops [$olmrows PutOp react/$target $r]
        }
        $olmrows commit $ops
    }

    # The reactions kept on target OLD (our message's XMPP id) moved onto
    # NEW (its event id), beside those kept there; a reaction kept on both
    # keeps NEW's.
    method RekeyTarget {old new} {
        set from [$olmrows Get react/$old]
        set into [$olmrows Get react/$new]
        set ops [list [$olmrows DelOp react/$old]]
        dict for {mxid keys} $from {
            dict for {k ev} $keys {
                if {[dict exists $into $mxid $k]} continue
                dict set into $mxid $k $ev
                set e [$olmrows Get reactev/$ev]
                if {$e ne ""} {
                    dict set e target $new
                    lappend ops [$olmrows PutOp reactev/$ev $e]
                }
            }
        }
        lappend ops [$olmrows PutOp react/$new $into]
        $olmrows commit $ops
    }
}
namespace eval ::tacky_matrix_ownevents { namespace path [list ::tacky_matrix {*}[namespace path]] }
