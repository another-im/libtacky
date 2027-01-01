if 0 {
    tacky_matrix_sendqueue - the way out of a line: one job at a time a chat,
    in the order they were made (megolm-0 6): the part `sendqueue`.

    A job is a line, a file, a correction, or an event (a reaction, a
    retraction, a verification's). Its steps: whose chat it is (Plan), the
    room's facts (PlanRoom), its members' nodes where they are old
    (PlanDevices), the key shared (roomsession.tcl), then sealed and written
    (PlanEncrypt). Each step may wait for an answer; the job stays the head of
    its chat's queue meanwhile. A stream lost leaves it there, and it is
    planned anew.

    A line's row says that it is still to go; what has no row of its own is
    kept in the store until it went, and goes after a restart (KeptGo).

    The face:
      start, stop, begin     the stream came, went; the queues of our own chats go
      Enqueue CHAT JOB       {kind message|file|location|edit|event oid ID ...}
      Pump CHAT, Settled     go on: one chat; all, the gateway being known
      Queued CHAT ID, Unqueue CHAT TARGET KEY   whether it is there; a reaction out
      FillFile, FailFile     the file of a job is up, or will not be
      Done CHAT JOB ?WHY? ?REASON?   it went, or did not, and WHY; REASON the
                             row's fail_reason (`matrix`, `identity_changed`)
      OnSent STANZA          the gateway's word that an event of ours went

    What it holds to: nothing goes in the clear between XMPP accounts, nor in
    any chat that is known to have been encrypted (Plain, the one gate); the
    session is stored before the line that moved it is written.

    In the store: job/<id> (rows.tcl's head).
}

tacky::type tacky_matrix_sendqueue {
    option -client -readonly yes
    option -matrix -readonly yes
    option -rows -readonly yes
    option -olmdevice -readonly yes
    option -verifications -readonly yes
    option -olmusers -readonly yes
    option -roomsession -readonly yes
    option -ownevents -readonly yes
    option -chatrooms -readonly yes
    option -bridge -readonly yes

    variable client
    # The facade (matrix.tcl): everything of the module this part does not own.
    variable matrix
    # The module's rows (rows.tcl).
    variable olmrows
    # The part `device`.
    variable olmdevice
    # The part `verification`.
    variable verifications
    # The part `users`.
    variable olmusers
    # The part roomsession.
    variable roomsession
    # The part ownevents.
    variable ownevents
    # The part chatrooms.
    variable chatrooms
    # The part `bridge`.
    variable bridge

    # 1 between start and stop.
    variable Live 0
    # chat -> its jobs, and 1 while the first is being worked on.
    variable SendQ {}
    variable SendBusy {}
    # oid -> {chat kind}: our events awaiting the gateway's <sent/>.
    variable Outstanding {}

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set matrix $options(-matrix)
        set olmrows $options(-rows)
        set olmdevice $options(-olmdevice)
        set verifications $options(-verifications)
        set olmusers $options(-olmusers)
        set roomsession $options(-roomsession)
        set ownevents $options(-ownevents)
        set chatrooms $options(-chatrooms)
        set bridge $options(-bridge)
    }

    method start {} {
        set Live 1
        set SendBusy [dict create]
    }
    method stop {} {
        set Live 0
        set SendBusy [dict create]
    }
    method begin {} {
        # What was written with no stream, in the chats that need no gateway
        # (a gateway's are Start's), and by a process before this one.
        $self KeptGo
        foreach chat [dict keys $SendQ] { if {[$bridge claims $chat] eq "0"} { $self Pump $chat } }
    }

    # Whether OID is a job of CHAT's queue.
    method Queued {chat oid} {
        foreach job [dict getdef $SendQ $chat {}] { if {[dict get $job oid] eq $oid} { return 1 } }
        return 0
    }

    # Whether a correction of the line OWN that waits, one of an earlier process
    # too, is to go encrypted or not at all.
    method sealedEdit {chat own} {
        foreach k [$olmrows Keys job/*] {
            set e [$olmrows Get $k]
            set job [dict get $e job]
            if {[dict get $e chat] eq $chat && [dict get $job kind] eq "edit" && [dict get $job target_oid] eq $own
                    && [dict getdef $job sealed_only 0]} { return 1 }
        }
        return 0
    }

    method Enqueue {chat job} {
        # A correction, a reaction or a retraction has no row that says it is
        # still to go, as a line has: it is kept until it went (Done).
        if {[dict get $job kind] eq "edit" || [dict getdef $job type ""] in {m.reaction m.room.redaction}} {
            $olmrows Put job/[dict get $job oid] [dict create chat $chat job $job]
        }
        dict lappend SendQ $chat $job
        $self Pump $chat
    }

    # The kept jobs of a process that ended before they went, of CHAT ("" for
    # every chat), in the order they were made, each behind the line of ours
    # it is about: a chat's wait where that line is still to be sent again
    # (Resend, once the archive has been asked for it).
    method KeptGo {{chat ""}} {
        set held [dict create]
        foreach k [lsort -command [myproc ByMade] [$olmrows Keys job/*]] {
            set e [$olmrows Get $k]
            set c [dict get $e chat]
            set job [dict get $e job]
            if {($chat ne "" && $c ne $chat) || [dict exists $held $c]} continue
            set q [dict getdef $SendQ $c {}]
            if {[lsearch -exact [lmap j $q { dict get $j oid }] [dict get $job oid]] >= 0} continue
            set row [$self JobTarget $c $job]
            # What it was to change is not here any more (deleted, the chat
            # cleared or removed): it goes no more. A retraction does.
            if {$row eq "" && ([dict get $job kind] eq "edit" || [dict getdef $job react ""] ne "")} {
                $olmrows Del $k
                continue
            }
            if {$row ne "" && [dict get $row own_id] ne "" && [dict get $row server_status] in {pending uploading}
                    && [lsearch -exact [lmap j $q { dict get $j oid }] [dict get $row own_id]] < 0} {
                dict set held $c 1
                continue
            }
            dict lappend SendQ $c $job
        }
    }

    proc ByMade {a b} {
        set n {k { regexp {([0-9]+)(?:\.([0-9]+))?$} $k -> t i; list $t [expr {$i eq "" ? 0 : $i}] }}
        lassign [apply $n $a] at ai
        lassign [apply $n $b] bt bi
        expr {$at != $bt ? ($at < $bt ? -1 : 1) : $ai - $bi}
    }

    # The row a kept job is about, "" when it is not here.
    method JobTarget {chat job} {
        set ms [list $client message messagestore]
        if {[dict get $job kind] eq "edit"} { return [{*}$ms rowByOwnId $chat [dict get $job target_oid]] }
        if {[dict getdef $job retracts ""] ne ""} { return [{*}$ms rowAt $chat [dict get $job retracts]] }
        if {[dict getdef $job react ""] ne ""} { return [{*}$ms rowByTarget $chat [lindex [dict get $job react] 0]] }
        return ""
    }

    method Pump {chat} {
        if {[dict getdef $SendBusy $chat 0] || !$Live} return
        set q [dict getdef $SendQ $chat {}]
        if {![llength $q]} return
        dict set SendBusy $chat 1
        $self Plan $chat [lindex $q 0]
    }

    # The job done (or failed): the next.
    method Done {chat job {why ""} {reason matrix}} {
        set q [dict getdef $SendQ $chat {}]
        # (By its id: what the plan adds to a job is not in the queue's.)
        set i [lsearch -exact [lmap j $q { dict get $j oid }] [dict get $job oid]]
        if {$i >= 0} { dict set SendQ $chat [lreplace $q $i $i] }
        if {[$olmrows Has job/[dict get $job oid]]} { $olmrows Del job/[dict get $job oid] }
        # (A reaction that did not go needs no taking back.)
        if {$why ne "" && [dict getdef $job react ""] ne ""} { $ownevents unwanted {*}[dict get $job react] 0 }
        set cond $reason
        # (`unread`: nobody could have read it, and it never left, PlanSession.)
        set unread [dict getdef $job unread 0]
        if {$reason eq "matrix" && !$unread} { set cond delivery }
        if {$why ne ""} { $ownevents ChangeRefused $chat $job $why $cond }
        # (A file that failed behind the head leaves the head at its work.)
        if {$i == 0} { dict set SendBusy $chat 0 }
        if {$why ne "" && [dict get $job kind] in {message file location}} {
            if {$why eq $::tacky_message_sealedonly::WORDS} { set reason $::tacky_message_sealedonly::REASON }
            jlog inform "matrix: a message to $chat failed: $why"
            $client message MarkOutgoingFailed $chat [dict get $job oid] $reason 0 $why
        }
        # (A call's event: whoever made it ends the call.)
        if {$unread && [dict getdef $job shut ""] ne ""} { {*}[dict get $job shut] $why }
        if {[dict getdef $job retracts ""] ne ""} {
            if {$why eq ""} {
                $ownevents OnRedacted $chat [dict get $job retracts] ok ""
            } else {
                $ownevents RetractRefused $chat [dict get $job retracts] $why $cond
            }
        }
        # A verification's event that did not go: the verification ends
        # here (a cancel that did not go ends nothing more).
        if {$why ne "" && [dict get $job kind] eq "event" && [dict getdef $job sas ""] ne ""
                && [dict getdef $job type ""] ne "m.key.verification.cancel"} {
            $verifications SasUnsent [dict get $job sas] $why
        }
        $matrix LaterDo [mymethod Pump $chat]
    }

    # Our reaction KEY to TARGET, no event of which is known yet, taken back:
    # out of the queue where it still waits, else once its event has an id
    # (OwnReactionSent). 1 when there is one on its way.
    method Unqueue {chat target key} {
        set q [dict getdef $SendQ $chat {}]
        set i -1
        foreach job $q {
            incr i
            if {[dict getdef $job react ""] ne [list $target $key]} continue
            if {$i > 0 || ![dict getdef $SendBusy $chat 0]} {
                dict set SendQ $chat [lreplace $q $i $i]
                $olmrows Del job/[dict get $job oid]
                return 0
            }
            $ownevents unwanted $target $key 1
            return 1
        }
        dict for {oid o} $Outstanding {
            if {[lindex $o 3] eq [list $target $key]} { $ownevents unwanted $target $key 1; return 1 }
        }
        return 0
    }

    # A file job's upload failed: the row is failed (FailUpload), the job
    # leaves the queue.
    method FailFile {chat ts why} {
        $client message FailUpload $chat $ts $ts $why
        foreach job [dict getdef $SendQ $chat {}] {
            if {[dict get $job oid] eq $ts} {
                $self Done $chat $job
                break
            }
        }
    }

    # The job's content is here: filled in where it waits, and the queue
    # goes on when it was waiting at the head.
    method FillFile {chat ts content} {
        set q [dict getdef $SendQ $chat {}]
        set i -1
        foreach job $q { incr i; if {[dict get $job oid] eq $ts} break }
        if {$i < 0 || $i >= [llength $q] || [dict get [lindex $q $i] oid] ne $ts} return
        set job [lindex $q $i]
        dict set job content $content
        dict set SendQ $chat [lreplace $q $i $i $job]
        if {$i == 0} { dict set SendBusy $chat 0 }
        $self Pump $chat
    }

    # The account's gateway is known: the queues go on.
    method Settled {} { foreach chat [dict keys $SendQ] { $self Pump $chat } }

    method Plan {chat job} {
        # A file still being encrypted and uploaded: the queue waits for it.
        if {[dict get $job kind] eq "file" && [dict get $job content] eq ""} return
        # Whose chat it is, asked once for the whole of the job: 1 between
        # XMPP accounts. Of this moment, so not in the job/ row.
        set claimed [$bridge claims $chat]
        if {$claimed eq "wait"} {
            $self Done $chat $job [$matrix WhyShut $chat]
            return
        }
        dict set job ours [expr {$claimed eq "0"}]
        set room [$chatrooms RoomOf $chat]
        # The room's members are asked again when the last <room-info/>
        # answer is five minutes old, or a MUC presence of the room came
        # since (OnRoomPresence); a send of ours renews nothing (AUDIT-B B5:
        # a room written to every five minutes was never asked again).
        if {$room ne "" && [tacky::clock milliseconds] - [$chatrooms AskedAt $room] < 300000} {
            $self PlanRoom $chat $job ok $room
            return
        }
        $chatrooms RoomInfo $chat [list $matrix ViaTo [mymethod PlanRoom $chat] [$matrix Hold $job]]
    }

    method PlanRoom {chat job verdict {room ""}} {
        switch -- $verdict {
            missing {
                if {[dict get $job ours]} {
                    $self Done $chat $job "the chat is no Megolm room"
                    return
                }
                if {![$bridge begins $chat]} {
                    $self Plain $chat $job
                    return
                }
                # A new DM: created encrypted.
                $bridge begin $chat [list $matrix ViaTo [mymethod PlanCreated $chat] [$matrix Hold $job]]
                return
            }
            error {
                if {$room in {no_members unknown_room} && [dict get $job ours]} {
                    # Its members are the join's to tell: a row waits for that
                    # with the message module, as any line to the room does.
                    if {[dict get $job kind] in {message file location}
                            && [$client message MegolmWaits $chat [dict get $job oid] 1]} {
                        $self Done $chat $job
                        return
                    }
                    if {[$chatrooms NativeWait $chat $job $room]} return
                }
                $self Done $chat $job "the room: $room"
                return
            }
        }
        if {![dict getdef [$olmrows Get room/$room] encrypted 0]} {
            $self Plain $chat $job
            return
        }
        $self PlanDevices $chat $job $room
    }

    method PlanCreated {chat job verdict {room ""}} {
        if {$verdict ne "ok"} {
            $self Done $chat $job "the DM could not be created encrypted ($room)"
            return
        }
        $matrix EmitState [Bare $chat]
        $self PlanDevices $chat $job $room
    }

    # An unencrypted room of the bridge's: the message goes as it is there (an
    # existing unencrypted chat stays as it is). The one gate to the clear:
    # nothing else asks the bridge to send.
    method Plain {chat job} {
        set oid [dict get $job oid]
        # Nothing of this module's goes in the clear between XMPP accounts:
        # a chat that is no Megolm room is message.tcl's to send.
        if {[dict get $job ours]} {
            $self Done $chat $job "the chat is not Megolm-encrypted"
            return
        }
        # A chat this device knew encrypted never goes in the clear on the
        # gateway's word (a room-info item-not-found, or a room id of no
        # encryption): the job fails and nothing is written.
        if {[$chatrooms ChatWasEncrypted $chat]} {
            $self Done $chat $job "the gateway names this encrypted chat's room unencrypted or unknown; not sent in the clear"
            return
        }
        # Encrypted or not at all (message sealedonly.tcl): a room taken for
        # an encrypted one until it was heard of.
        if {[dict getdef $job sealed_only 0] || [$client message sealedonly held $oid]} {
            $self Done $chat $job $::tacky_message_sealedonly::WORDS
            return
        }
        if {[dict get $job kind] eq "file"} {
            # Encrypted for a room that turned out unencrypted (its room
            # first heard of here): never in the clear; the user sends it
            # again, which now goes the plain way (Routes).
            $self Done $chat $job "the chat is not end-to-end encrypted; send the file again"
            return
        }
        # A verification event goes as it is, a location as its body; what
        # else there is (a correction, a reaction) has no plain form here.
        if {[dict get $job kind] ni {event message location}} {
            $self Done $chat $job
            return
        }
        if {[dict get $job kind] eq "event"} {
            dict set Outstanding $oid [list $chat event [dict getdef $job sas ""]]
        }
        if {[$bridge sendPlain $chat $job] ne "1"} {
            dict unset Outstanding $oid
            $self Done $chat $job "the gateway did not take it"
            return
        }
        set row [if {[dict get $job kind] ne "event"} {$client message messagestore rowByOwnId $chat $oid}]
        if {$row ne ""} {
            $client message messagestore setEncryption $chat [dict get $row timestamp] ""
            $client emit message <Status> -jid $chat -timestamp [dict get $row timestamp] \
                -server_status pending -fail_reason "" -encryption ""
        }
        $self Done $chat $job
    }

    method PlanDevices {chat job room} {
        set r [$olmrows Get room/$room]
        set members [Members $r]
        set me [$olmrows OwnMxid]
        if {$me ni $members} { lappend members $me }
        lassign [$olmusers StaleOf $members] must rest
        if {[llength $must] || [llength $rest]} {
            $olmusers QueryFor $must $rest [list $matrix ViaTo [list $roomsession PlanSession $chat] [$matrix Hold $job] $room]
            return
        }
        $roomsession PlanSession $chat $job $room 1
    }

    # The job's event Megolm-encrypted and sent.
    method PlanEncrypt {chat job room unreached} {
        set o [$olmrows Get [dict get $job out]]
        set oid [dict get $job oid]
        set ours [dict get $job ours]
        # Whom it names: a correction's its own, any other's its row's (a
        # retry's too).
        set mentions [dict getdef $job mentions {}]
        if {[dict get $job kind] in {message file} && $ours} {
            set mrow [$client message messagestore rowByOwnId $chat $oid]
            if {$mrow ne ""} { set mentions [dict get $mrow mentions] }
        }
        switch -- [dict get $job kind] {
            message {
                set etype m.room.message
                set c [::tacky::xmpp::matrix::jobj msgtype [::tacky::xmpp::matrix::jstr m.text] \
                    body [::tacky::xmpp::matrix::jstr [dict get $job body]] \
                    net.process-one.xmpp-id [::tacky::xmpp::matrix::jstr $oid]]
                if {[dict getdef $job reply ""] ne ""} {
                    set c [::tacky::xmpp::matrix::jput $c m.relates_to m.in_reply_to event_id \
                        [::tacky::xmpp::matrix::jstr [dict get $job reply]]]
                }
            }
            edit {
                set etype m.room.message
                set nc [::tacky::xmpp::matrix::jobj msgtype [::tacky::xmpp::matrix::jstr m.text] \
                    body [::tacky::xmpp::matrix::jstr [dict get $job body]]]
                set c [::tacky::xmpp::matrix::jobj msgtype [::tacky::xmpp::matrix::jstr m.text] \
                    body [::tacky::xmpp::matrix::jstr "* [dict get $job body]"] \
                    m.new_content $nc \
                    net.process-one.xmpp-id [::tacky::xmpp::matrix::jstr $oid] \
                    org.tacky.replaces_xmpp_id [::tacky::xmpp::matrix::jstr [dict get $job target_oid]]]
                if {[dict get $job target] ne ""} {
                    set c [::tacky::xmpp::matrix::jput $c m.relates_to [::tacky::xmpp::matrix::jobj \
                        rel_type [::tacky::xmpp::matrix::jstr m.replace] \
                        event_id [::tacky::xmpp::matrix::jstr [dict get $job target]]]]
                }
            }
            event {
                set etype [dict get $job type]
                set c [dict get $job content]
            }
            location {
                set etype m.room.message
                set c [::tacky::xmpp::matrix::jput [::tacky::xmpp::matrix::location_content \
                    [dict get $job geo] [dict get $job body] [dict get $job description]] \
                    net.process-one.xmpp-id [::tacky::xmpp::matrix::jstr $oid]]
                if {[dict get $job reply] ne ""} {
                    set c [::tacky::xmpp::matrix::jput $c m.relates_to m.in_reply_to event_id \
                        [::tacky::xmpp::matrix::jstr [dict get $job reply]]]
                }
            }
            file {
                set etype [dict getdef $job etype m.room.message]
                set c [::tacky::xmpp::matrix::jput [dict get $job content] net.process-one.xmpp-id \
                    [::tacky::xmpp::matrix::jstr $oid]]
                if {[dict getdef $job reply ""] ne ""} {
                    set c [::tacky::xmpp::matrix::jput $c m.relates_to m.in_reply_to event_id \
                        [::tacky::xmpp::matrix::jstr [dict get $job reply]]]
                }
            }
        }
        if {$ours} {
            # megolm-0 §6: whom it names, a correction's in what it puts.
            if {[dict get $job kind] eq "edit"} {
                set c [::tacky::xmpp::matrix::jput $c m.new_content \
                    [$ownevents PutMentions [::tacky::xmpp::matrix::jget $c m.new_content] $chat $mentions]]
            } else {
                set c [$ownevents PutMentions $c $chat $mentions]
            }
            # megolm-0 §6: every event names the stanza it rides on.
            set c [::tacky::xmpp::matrix::jput $c net.process-one.xmpp-id [::tacky::xmpp::matrix::jstr $oid]]
        }
        # A room of XMPP accounts we are out of, and mean to be in: the row
        # waits with the message module, sealed when it goes.
        if {[dict get $job kind] in {message file location} && $ours
                && [$client message MegolmWaits $chat $oid]} {
            $self Done $chat $job
            return
        }
        set g [::tacky::olm group from_bytes [binary decode base64 [dict get $o pickle]]]
        set ct [::tacky::olm group encrypt $g [encoding convertto utf-8 [::tacky::xmpp::matrix::megolm_wrap $room $etype $c]]]
        dict set o pickle [binary encode base64 [::tacky::olm group to_bytes $g]]
        ::tacky::olm group free $g
        dict incr o count
        $olmrows Put [dict get $job out] $o
        set id [::tacky::olm account identity [$olmdevice Acc]]
        set ev [::tacky::xmpp::matrix::megolm_event [dict get $id curve25519] [$olmrows OwnDevice] [dict get $o sid] $ct]
        lassign [$self Addressing $chat] mtype to
        # Through a gateway the event is the gateway protocol's; between
        # XMPP accounts megolm/0's (megolm-0 §6).
        if {!$ours} {
            # The relation stands in the clear too, as the spec has it
            # ("m.relates_to" of an encrypted event): Element reads an edit,
            # a reply or a reaction off the event as it was sent, and a
            # homeserver aggregates by it. A reaction's emoji is so seen by
            # the servers, as with Element, which sends reactions in the clear.
            set rel [::tacky::xmpp::matrix::jget $c m.relates_to]
            if {$rel ne ""} { set ev [::tacky::xmpp::matrix::jput $ev m.relates_to $rel] }
        }
        set evNs $::tacky::xmpp::client::matrix::NS
        set stanza [j message -to $to -type $mtype -id $oid {
            j body -body $::tacky::xmpp::client::matrix::FALLBACK_BODY
            j encryption -ns $::tacky::xmpp::client::matrix::NS_EME -namespace $evNs -name Megolm
            j event -ns $evNs -type m.room.encrypted \
                -body [::tacky::xmpp::matrix::jtext $ev]
            j origin-id -ns urn:xmpp:sid:0 -id $oid
            # As under OMEMO (message.tcl BuildMessageStanza). A gateway reads
            # the event itself; a reaction is no content.
            if {$ours && $mtype eq "groupchat" && [dict get $job kind] in {message edit file location}} {
                j #as-is [content::mention_sign [expr {[dict get $job kind] ne "edit"
                    && ([dict getdef $job reply ""] ne "" || [llength $mentions])}]]
            }
            j store -ns urn:xmpp:hints
        }]
        dict set Outstanding $oid [list $chat [dict get $job kind] [dict getdef $job sas ""] \
            [dict getdef $job react ""]]
        # A row's event on the wire is the session's from here, as any
        # send's (message.tcl MarkWired): a catch-up whose walk ends before
        # the gateway's <sent/> or SM's ack (RetryPending) leaves it alone.
        # Until 1.2.1 it found the row pending and not wired and sent the
        # event again: the peer read it twice.
        if {[dict get $job kind] in {message file location}} {
            $client message MarkWired $oid
            if {[string match {*\?join} $chat]} { $client message RoomCopyOut $chat $oid }
        }
        if {[catch {$client write $stanza} err]} {
            $self Done $chat $job "not written: $err"
            return
        }
        if {[dict get $job kind] in {message file location}} {
            set row [$client message messagestore rowByOwnId $chat $oid]
            if {$row ne ""} {
                $client message messagestore setRawXml $chat $oid [::tacky::core::xml::write $stanza]
            }
        }
        if {$ours} { $self NativeSent $chat $oid }
        $self Done $chat $job
    }

    # {type to} of a send to CHAT.
    method Addressing {chat} {
        set b [Bare $chat]
        if {[string match {*\?join} $chat]} { return [list groupchat $b] }
        return [list chat $b]
    }

    # Our stanza OID is the event EVID of ROOM: the row sent, the event id kept.
    method OnSent {oid evid room} {
        set o [dict getdef $Outstanding $oid ""]
        dict unset Outstanding $oid
        set chat [lindex $o 0]
        if {$chat eq "" && $room ne ""} {
            set rr [$olmrows Get room/$room]
            if {$rr ne ""} { set chat [dict get $rr jid] }
        }
        if {$oid eq ""} return
        if {$chat eq ""} {
            # Another device's send in a room this device has not heard of
            # yet: what it keeps under the XMPP id is known by the event id
            # all the same, and the row gets its alias when a chat names it.
            if {$o eq ""} { $ownevents OwnEventId "" $oid $evid }
            return
        }
        # A reaction of ours: its event id is what takes it back.
        set react [lindex $o 3]
        if {$react ne ""} {
            if {$evid ne ""} { $ownevents OwnReactionSent $chat {*}$react $evid }
            return
        }
        # An in-room verification request of ours: its event id is the
        # transaction's from now on.
        set sasKey [lindex $o 2]
        if {$sasKey ne "" && $evid ne ""} {
            $verifications named $sasKey $evid
        }
        if {$evid ne ""} {
            foreach c [list $chat $chat?join] {
                catch {$client message messagestore addAlias $c $evid $oid}
            }
        }
        # Not ours in flight here: another device of the account sent it
        # (since 1.3.0 the gateway's <sent/> goes to each of the account's
        # devices bound to it, not the sender's alone), or this device
        # before a restart. A reaction or the reactions to our message that
        # this device keeps under the XMPP id its carbon named are known by
        # the event id from now on (OwnEventId).
        if {$o eq ""} { $ownevents OwnEventId [Bare $chat] $oid $evid }
        $client message ConfirmOwnIds [list $oid]
    }

    # Our event is on the wire in a chat no gateway serves: sent, with the id
    # megolm-0 §6 gives it.
    method NativeSent {chat oid} {
        set room [$chatrooms RoomOf $chat]
        $self OnSent $oid [::tacky::xmpp::megolm::event_id $oid] $room
    }
}
namespace eval ::tacky_matrix_sendqueue { namespace path [list ::tacky_matrix {*}[namespace path]] }
