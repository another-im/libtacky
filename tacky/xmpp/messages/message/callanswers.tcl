if 0 {
    tacky_message_callanswers - XEP-0482 call invites as rows of the history,
    and what is answered to them: the message module's part `callanswers`.

    The row's `invite` is {kind call room R id I inviter J video 0|1 ?clear 1?}
    (ParseCallInvite, content/callinvites.tcl): a group call's, a MUX voice
    channel's (`voice` 1), or one to a direct Jingle session, which has a
    `sid` and no room. J is the inviter's bare JID, "" where the room hides
    it; `clear` says it came with no OMEMO around it, so our answers go in the
    clear too (groupcall InviteClear). Someone else's, arriving live, rings
    (groupcall OnInvited). Its `invite_state` is "" while it waits, then
      joined      we went in, or it is our own
      elsewhere   another device of ours took it
      declined    we, or another device of ours, turned it down
      missed      its inviter took it back
      ended       the call turned out to be over

    An answer (<accept/>, <reject/>, <retract/>, <left/>) is never a row: it
    names an invite, and moves that. Accept, left and retract mean someone
    went in or out, so the call's room is asked again who is there. Only a
    waiting row changes its state: by its inviter alone taking it back,
    whoever else in the chat knows its id, or by a device of ours.

    An invite read under OMEMO 2 takes only an answer opened under OMEMO 2
    (since 1.4.0, issue #96), the rule a retraction of a sealed message has
    (SealedRetractionOk): its message's id, which an answer may name, stands
    beside the ciphertext for any server to see, and an answer to a sealed
    one goes sealed (groupcall.tcl's header, "Sealed invites"). One that came
    in the clear keeps taking clear answers, as Dino sends them.

    The face:
      content ROW              the row's content, as the host draws it
      inCall ROOM              whether we are in the call there
      settle CHAT TS STATE     an invite still waiting gets its state
      settleRoom ROOM STATE    every one still waiting to the call there
      roomMoved ROOM           who is in the call moved: its rows told again
      read CHAT NODE TS        the verdict of a stanza with an answer: `call`,
                               `drop` for one that names no invite, "" for none
      apply CHAT VERDICT       that `call`, done
      refOf CHAT TS            the id an answer to the invite names
      inviter CHAT FROM        who sent an invite, a bare JID, "" unknown
      storeOwn CHAT STANZA     our own invite to a contact, made a row
      tellMeetings CHAT NODE SID LIVE TS   the call-invites elements, told to
                               meetings.tcl; SID the archive's id as trusted,
                               LIVE 1 for one just said

    The calls themselves are calls/'s.

    Asked of the module: EmitMessagePatch, HandleInsertion, parse message,
    senders resolve.
}

tacky::type tacky_message_callanswers {
    option -client -readonly yes
    option -message -readonly yes
    # The message store (messagestore.tcl).
    option -store -readonly yes

    variable client
    variable message
    variable store

    constructor {args} {
        $self configurelist $args
        set client $options(-client)
        set message $options(-message)
        set store $options(-store)
    }

    # === What the host sees ===

    method content {row} {
        set invite [dict get $row invite]
        set room [dict getdef $invite room ""]
        set state [dict get $row invite_state]
        if {$state eq ""} { set state pending }
        set content [dict create type call_invite room $room id [dict getdef $invite id ""] \
            inviter [dict getdef $invite inviter ""] video [dict getdef $invite video 0] \
            state $state active [$self inCall $room] body [dict get $row body]]
        # The 1:1 call's sid (calls <Incoming>).
        set sid [dict getdef $invite sid ""]
        if {$sid ne ""} { return [dict replace $content sid $sid] }
        # Whether anyone is in it: absent until known.
        if {[dict getdef $invite voice 0]} {
            dict set content voice 1
            set live [$self VoiceLive $room]
        } else {
            set live [$self Live [dict get $row chat_jid] [dict get $row timestamp] $room]
        }
        if {$live ne ""} { dict set content live $live }
        return $content
    }

    method inCall {room} {
        if {$room eq "" || [catch {$client groupcall in_call -jid $room} in]} { return 0 }
        return $in
    }

    # As the voice channel's occupancy says, once followed. A way that cannot
    # be told, or fails, is "" too: not known.
    method VoiceLive {room} {
        if {[catch {$client ask of groupWay $room voice} way] || $way eq ""
                || [catch {{*}$way Liveness $room} live]} { return "" }
        return $live
    }

    # As the call's room says, once it has answered. Only a chat's newest call
    # is asked about; an older one is over.
    method Live {chatJid ts room} {
        set newest [$store newestInvite $chatJid call]
        if {$newest eq "" || [lindex $newest 0] != $ts} { return 0 }
        if {[catch {$client groupcall Liveness $room $chatJid} live]} { return "" }
        return $live
    }

    method roomMoved {room} {
        foreach at [$store invitesToRoom [jid norm $room] call] { $message EmitMessagePatch {*}$at }
    }

    method settle {chatJid ts state} {
        set invite [$store inviteAt $chatJid $ts]
        if {$invite eq "" || [dict get $invite state] ne ""} return
        $store setInviteState $chatJid $ts $state
        $message EmitMessagePatch $chatJid $ts
    }

    method settleRoom {room state} {
        foreach at [$store invitesToRoom [jid norm $room] call] { $self settle {*}$at $state }
    }

    # === An answer ===

    # The verdict says what opened the node, which an invite read under
    # OMEMO 2 requires of its answers.
    method read {chatJid node ts} {
        foreach tag {accept reject retract left} {
            set answer [xsearch $node $tag -ns urn:xmpp:call-invites:0 -get node]
            if {$answer eq ""} continue
            set id [xsearch $answer -get @id]
            if {$id eq ""} { return [dict create verdict drop timestamp $ts] }
            set sender [$message senders resolve $chatJid $node]
            return [dict create verdict call timestamp $ts tag $tag id $id \
                is_own [dict get $sender is_own] sender_id [dict get $sender sender_id] \
                from [xsearch $node -get @from] \
                encryption [OpenedBy $node] \
                omemo_profile [dict getdef $node omemo_profile ""] \
                sender_fp [dict getdef $node sender_fp ""]]
        }
        return ""
    }

    method apply {chatJid answer} {
        set id [dict get $answer id]
        set tag [dict get $answer tag]
        foreach invite [$self Named $chatJid $id] {
            lassign $invite ts state room
            set row [$store rowAt $chatJid $ts]
            if {$row ne "" && ![SealedRetractionOk $answer $row]} {
                jlog inform "call $tag naming '$id' in $chatJid not taken: its invite came under OMEMO 2, the answer did not"
                continue
            }
            set to [$self StateAfter $chatJid $row $answer]
            # An invite to a direct Jingle session rings here: no more.
            if {$room eq "" && $to eq "missed"} { catch {$client calls OnInviteRetracted $chatJid $id} }
            if {$room eq "" && $to in {elsewhere declined}} {
                catch {$client calls OnInviteAnsweredElsewhere $chatJid $id}
            }
            set moved [expr {$tag ne "reject"}]
            if {$moved && $room ne ""} {
                catch {$client groupcall ForgetLiveness $room [if {$tag eq "accept"} {string cat in} else {string cat gone}]}
            }
            if {$to ne "" && $state eq ""} {
                $store setInviteState $chatJid $ts $to
                set moved 1
            }
            if {$moved} { $message EmitMessagePatch $chatJid $ts }
        }
        # Or it answers a meeting's (meetings.tcl Observe has judged it).
        if {[$client has meetings]} { $client meetings ApplyMoves }
    }

    # The state $answer gives the invite of $row, if it still waits: "" for
    # none.
    method StateAfter {chatJid row answer} {
        set own [dict get $answer is_own]
        switch -- [dict get $answer tag] {
            retract { if {!$own && [$self FromInviter $chatJid $row $answer]} { return missed } }
            accept  { if {$own} { return elsewhere } }
            reject  { if {$own} { return declined } }
        }
        return ""
    }

    # Whether the answer comes from whoever posted the invite of $row: the
    # same bare JID in a 1:1 chat; in a room the same occupant-id where the
    # room vouches for them, else the same real JID where it shows them.
    method FromInviter {chatJid row answer} {
        if {$row eq ""} { return 0 }
        set from [dict get $answer from]
        if {![IsMucChatJid $chatJid]} {
            return [expr {[jid valid $from]
                && [jid norm [jid bare $from]] eq [jid norm [jid bare [dict get $row from_jid]]]}]
        }
        set occupant [dict get $answer sender_id]
        if {$occupant ne "" && [dict get $row occupant_id] ne ""} {
            return [expr {$occupant eq [dict get $row occupant_id]}]
        }
        set inviter [dict getdef [dict get $row invite] inviter ""]
        expr {$inviter ne "" && [$self inviter $chatJid $from] eq $inviter}
    }

    # === Which invite ===

    # The invites an answer naming $id points at, {ts state room} each: by an
    # id of their own, else by refOf's rule.
    method Named {chatJid id} {
        set byId [$store invitesById $chatJid $id]
        if {[llength $byId]} { return $byId }
        set out {}
        foreach row [$store rowsByTarget $chatJid $id] {
            set invite [dict get $row invite]
            if {$invite eq "" || [dict getdef $invite kind ""] ne "call"} continue
            set ts [dict get $row timestamp]
            if {[$self refOf $chatJid $ts] ne $id} continue
            lappend out [list $ts [dict get $row invite_state] [dict getdef $invite room ""]]
        }
        return $out
    }

    # The id XEP-0482 0.1.0 §3.1 has an answer to the invite at $ts name, for
    # one that carries no id of its own: in a room the room's stanza-id (never
    # the stanza's id), elsewhere its origin-id, else the id attribute it came
    # with. "" when the row has none.
    method refOf {chatJid ts} {
        set row [$store rowAt $chatJid $ts]
        if {$row eq ""} { return "" }
        if {[IsRoomChatJid $chatJid]} { return [dict get $row server_id] }
        foreach key {origin_id own_id} {
            if {[dict get $row $key] ne ""} { return [dict get $row $key] }
        }
        $store wireIdAt $chatJid $ts
    }

    # The contact in a 1:1 chat, the occupant's real JID in a room where it
    # shows.
    method inviter {chatJid from} {
        if {![jid valid $from]} { return "" }
        if {![IsMucChatJid $chatJid]} { return [jid norm [jid bare $from]] }
        if {![IsRoomChatJid $chatJid]} { return "" }
        set real [$client muc RealJid [jid bare [regsub {\?join$} $chatJid {}]] [jid resource $from]]
        if {$real eq ""} { return "" }
        jid norm [jid bare $real]
    }

    # === Told onwards ===

    # A 1:1 chat does not echo our invite back, so it is stored as groupcall
    # sent it (joined when this device is in the call), where the next
    # `groupcall start` in that chat looks for it.
    method storeOwn {chatJid stanza} {
        dict set stanza attrs from [$client cget -jid]
        set id [xsearch $stanza -get @id]
        set row [$message parse message $stanza -chat_jid $chatJid \
            -timestamp [tacky::clock microseconds] -server_id "" -own_id $id -origin_id $id]
        if {$row eq ""} return
        $message HandleInsertion $chatJid [dict get [$store store [list $row]] inserted] 1
    }

    # An invitation in a room is named by the archive's id (XEP-0482 0.1.0
    # section 3.1).
    method tellMeetings {chatJid node serverId live ts} {
        if {![$client has meetings] || ![llength [xsearch $node * -ns urn:xmpp:call-invites:0]]} return
        set own [dict get [$message senders resolve $chatJid $node] is_own]
        if {[catch {$client meetings Observe $chatJid $node $own $live $serverId $ts} err]} {
            jlog warn "meetings: $err"
        }
    }
}
# The message module's own procs by their bare names.
namespace eval ::tacky_message_callanswers { namespace path [list ::tacky_message {*}[namespace path]] }
