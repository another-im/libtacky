if 0 {
    tacky_muc_ownpresence - our presence in the rooms, and our nick there: the room
    module's part `ownpresence`.

    The join and every later presence to a room carry what our own presence
    carries (muc.tcl's header: "Our presence in a room"), a show and status
    set for that room alone, and the elements other modules add. What
    changes goes to each room that has not got it, once a turn, on a live
    stream; a change of the idle time alone waits OwnIdleMs.

    Nothing is written to a room that has not answered: what is asked
    meanwhile is owed, and goes once it has us, or once it has answered a
    change of our nick.

    The face:
      nick, status, SetPresenceExtension   as the module's callers know them
      OwnBegin ROOM, OwnEnd ROOM     the room's entry is made, is gone
      OwnChildren ROOM ?EXT?         the elements of our presence there
      OwnWent ROOM CHILDREN          the join's presence went with these
      OwnOwedNow ROOM NICK           we are in: what was asked before goes
      OwnChanged, OwnCapsChanged     our presence, our caps changed
      OwnAgain, OwnFresh             a resume, a fresh stream
      NickTo ROOM, NickAskedAt ROOM  the change that is out; since when
      NickOver ROOM, NickSettled ROOM   it is over; what it held back goes
      NicksWrittenNow                a resume: the changes went only now
}

tacky::type tacky_muc_ownpresence {
    option -client -readonly yes
    option -muc -readonly yes

    variable client
    variable muc

    # room -> the `after` that gives up a nick change not answered (NickOverdue).
    variable NickTimers {}
    # room -> what our presence there says and what waits to be said, from
    # its Begin on: show, status, custom (`status` set them for the room),
    # ext (key -> elements, SetPresenceExtension), sent (the children it has
    # of ours); nickTo and nickSince, a nick change out; wantNick, one asked
    # for before we were in; owed, something waits for the room's answer.
    variable Says -array {}
    # Our presence changed (presence <Own>), our caps did (<DiscoChanged>
    # of the entity itself) or `room_presence_status` was set: every room
    # hears it once the turn is over. A change of our XEP-0319 idle time
    # alone waits OwnIdleMs: every room rebroadcasts our presence
    # to all its occupants, and a host marks us idle at each switch to the
    # background and active at the next touch, so an app switch back within
    # it sends the rooms nothing, and a run of them one presence a room.
    variable OwnDue ""
    variable OwnIdleDue ""
    # 1 when a change came while the link was down: it goes at the resume.
    variable OwnOwed 0

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set muc $options(-muc)
    }

    destructor {
        tacky::clock after cancel $OwnDue
        tacky::clock after cancel $OwnIdleDue
        dict for {- t} $NickTimers { tacky::clock after cancel $t }
    }

    # A nick change to $nick goes to the room, which has twice PingRetryMs
    # of a live link to answer it (NickOverdue; the self-ping that waited
    # for it goes at half of that).
    method NickAsked {roomJid nick} {
        dict set Says($roomJid) nickTo $nick
        dict set Says($roomJid) nickSince [tacky::clock milliseconds]
        $self NickWait $roomJid [expr {2 * $::tacky_muc::PingRetryMs}]
    }

    # When, ms; "" for no change out.
    method NickAskedAt {roomJid} {
        if {[dict get $Says($roomJid) nickTo] eq ""} return
        dict get $Says($roomJid) nickSince
    }

    # The nick asked for, "" for none; its change over.
    method NickTo {roomJid} { dict get $Says($roomJid) nickTo }

    method NickOver {roomJid} { dict set Says($roomJid) nickTo "" }

    method NicksWrittenNow {} {
        set now [tacky::clock milliseconds]
        foreach roomJid [array names Says] {
            if {[dict get $Says($roomJid) nickTo] ne ""} { dict set Says($roomJid) nickSince $now }
        }
    }

    method NickWait {roomJid ms} {
        tacky::clock after cancel [dict getdef $NickTimers $roomJid ""]
        dict set NickTimers $roomJid [tacky::clock after $ms [mymethod NickOverdue \
            $roomJid [$muc SerialOf $roomJid]]]
    }

    # The room never answered it: we have the nick we had. A `join` under the
    # new one is refused, and what waited for the answer goes.
    method NickOverdue {roomJid serial} {
        dict unset NickTimers $roomJid
        if {![$muc SerialIs $roomJid $serial]
                || [dict get $Says($roomJid) nickTo] eq ""} return
        set left [expr {[dict get $Says($roomJid) nickSince] + 2 * $::tacky_muc::PingRetryMs - [tacky::clock milliseconds]}]
        # A link that is down has not brought it to the room (OnResumed).
        if {[catch {$client conn connected_since} since] || $since == 0} { set left [expr {2 * $::tacky_muc::PingRetryMs}] }
        if {$left > 0} {
            $self NickWait $roomJid $left
            return
        }
        jlog inform "$roomJid: no answer to the change of our nick to\
            [dict get $Says($roomJid) nickTo]; still [$muc NickIn $roomJid]"
        dict set Says($roomJid) nickTo ""
        $muc AnswerJoin $roomJid 1 "The room did not answer the nick change"
        $self NickSettled $roomJid
    }

    # Our nick change answered: what it held back goes now -- our
    # presence (SendOwn), the self-ping.
    method NickSettled {roomJid} {
        if {![info exists Says($roomJid)]} return
        if {[$muc Pending $roomJid] || [$muc Leaving $roomJid]} {
            $muc PingOwed $roomJid 0
            dict set Says($roomJid) owed 0
            return
        }
        if {[dict get $Says($roomJid) owed]} {
            dict set Says($roomJid) owed 0
            $client write [$self OwnStanza $roomJid]
        }
        $muc PingOwed $roomJid 1
    }

    # A room's entry is made; it is gone.
    method OwnBegin {roomJid} {
        set Says($roomJid) {show "" status "" custom 0 sent {} ext {}
            wantNick "" nickTo "" nickSince 0 owed 0}
    }

    method OwnEnd {roomJid} { unset -nocomplain Says($roomJid) }

    # The join's presence went with $children.
    method OwnWent {roomJid children} { dict set Says($roomJid) sent $children }

    # A new nick carries what our presence there carries (show, status,
    # the extensions modules set).
    #
    # Only a room we are in is written to. A presence without
    # <x/> to a room that has not got us is no nick change: Prosody refuses
    # it item-not-found, which reads as the pending join's refusal; ejabberd
    # takes it for a join behind our back (groupchat 1.0, XEP-0045 7.2.20).
    # A room we are joining takes the nick once the join is through; one we
    # are not in is left alone (bookmarks joins it under its bookmark's).
    method nick {args} {
        array set opts $args
        set opts(-jid) [jid norm $opts(-jid)]
        if {![info exists Says($opts(-jid))]} {
            jlog debug "$opts(-jid): nick $opts(-nick) for a room we are not in; nothing sent"
            return
        }
        if {[$muc Pending $opts(-jid)]} {
            dict set Says($opts(-jid)) wantNick $opts(-nick)
            dict set Says($opts(-jid)) owed 1
            return
        }
        # (ne: another form of it is a change to the server, or it says not)
        if {$opts(-nick) ne [$muc NickIn $opts(-jid)]} {
            $self NickAsked $opts(-jid) $opts(-nick)
        }
        $client write [$self OwnStanza $opts(-jid) $opts(-nick)]
    }

    # Kept, so a module's extension (SetPresenceExtension) sent later
    # carries it too. With neither -show nor -status the room's own is
    # dropped: it follows our presence again.
    method status {args} {
        set custom [expr {[dict exists $args -show] || [dict exists $args -status]}]
        array set opts {-show "" -status ""}
        array set opts $args
        set opts(-jid) [jid norm $opts(-jid)]

        if {![info exists Says($opts(-jid))]} return
        dict set Says($opts(-jid)) show $opts(-show)
        dict set Says($opts(-jid)) status $opts(-status)
        dict set Says($opts(-jid)) custom $custom
        # A room still joining hears it once we are in (see `nick`).
        if {[$muc Pending $opts(-jid)]} {
            dict set Says($opts(-jid)) owed 1
            return
        }
        $self SendOwn $opts(-jid)
    }

    # We are in under $nick: what `status` or `nick` asked before that.
    method OwnOwedNow {roomJid nick} {
        if {![dict get $Says($roomJid) owed]} return
        dict set Says($roomJid) owed 0
        set want [dict get $Says($roomJid) wantNick]
        dict set Says($roomJid) wantNick ""
        if {$want ne "" && $want ne $nick} {
            $self NickAsked $roomJid $want
            $client write [$self OwnStanza $roomJid $want]
        } elseif {[$self OwnChildren $roomJid] ne [dict get $Says($roomJid) sent]} {
            $client write [$self OwnStanza $roomJid]
        }
    }

    # Our presence to a room we are in, as it stands. One whose nick change
    # the room has not answered yet waits for the answer (NickSettled):
    # sent to the old nick, the room would read it as a change back to it;
    # to the new one, as that change asked again.
    method SendOwn {roomJid} {
        if {[dict get $Says($roomJid) nickTo] ne ""} {
            dict set Says($roomJid) owed 1
            return
        }
        $client write [$self OwnStanza $roomJid]
    }

    # Our available presence to a room (the header), noted as what the
    # room has (Says sent).
    method OwnStanza {roomJid {nick ""}} {
        if {$nick eq ""} { set nick [$muc NickIn $roomJid] }
        set children [$self OwnChildren $roomJid]
        dict set Says($roomJid) sent $children
        return [j presence -to $roomJid/$nick {
            foreach child_ $children { j #as-is $child_ }
        }]
    }

    # The children of our presence to a room: our presence's (presence
    # RoomChildren), with the show and status `status` set for the room in
    # place of ours, then, unless $ext is 0, every module's extension
    # elements. Without the presence module (a test's client) only the
    # room's own show and status and the caps. With the installation
    # setting `room_presence_status` at 0 (unset is 1; since 1.3.0) a room
    # gets our show alone: no status text of ours and no XEP-0319 idle
    # time, a room's own `muc status` text still going to that room.
    method OwnChildren {roomJid {ext 1}} {
        set r $Says($roomJid)
        set custom [dict get $r custom]
        set over {}
        if {$custom} {
            set over [list -show [dict get $r show] -status [dict get $r status]]
        }
        if {[catch {$client presence RoomChildren {*}$over} out]} {
            set out {}
            if {[dict get $r show] ne ""} { lappend out [j show -body [dict get $r show]] }
            if {[dict get $r status] ne ""} { lappend out [j status -body [dict get $r status]] }
            if {![catch {$client caps cNode} c]} { lappend out $c }
            if {![catch {$client caps c2Node} c] && $c ne ""} { lappend out $c }
        }
        if {![$self RoomPresenceStatus]} {
            set out [lmap c $out {
                set tag [dict get $c tag]
                if {$tag eq "idle" || $tag eq "status" && !$custom} continue
                set c
            }]
        }
        if {$ext} {
            dict for {key nodes} [dict get $r ext] {
                foreach node $nodes { lappend out $node }
            }
        }
        return $out
    }

    # Whether rooms get our status text and idle time (OwnChildren): the
    # installation setting `room_presence_status`, unset or anything but 0
    # on.
    method RoomPresenceStatus {} {
        expr {[tacky_setting_get $client room_presence_status 1] ne "0"}
    }

    # A resume: what changed while the link was down goes.
    method OwnAgain {} {
        if {$OwnOwed} { $self OwnChanged }
    }

    # A fresh stream: the joins carry it.
    method OwnFresh {} { set OwnOwed 0 }

    method OwnChanged {args} {
        if {$OwnDue eq ""} { set OwnDue [tacky::clock after idle [mymethod OwnToRooms]] }
    }

    # The setting `room_presence_status` was written (installation.tcl's
    # SettingChanged): the rooms hear our presence as it now reads, at
    # once, the idle time it adds or drops too.
    method OnSetting {key value} {
        if {$key eq "room_presence_status"} { tacky::clock after idle [mymethod OwnToRooms 1] }
    }

    method OwnIdleFire {} {
        set OwnIdleDue ""
        $self OwnToRooms 1
    }

    # $children without the XEP-0319 <idle/>.
    proc WithoutIdle {children} {
        lmap c $children {
            if {[dict get $c tag] eq "idle"} continue
            set c
        }
    }

    method OwnCapsChanged {node} {
        if {$node eq ""} { $self OwnChanged }
    }

    # A room we are in that has not got our presence as it now stands gets
    # it (SendOwn: after a nick change's answer); a join still waiting for
    # the room's answer takes it once in (owed). Only on a live stream: a
    # presence written while the link is down could reach, on a fresh
    # stream's replay, a room we are no longer in (ejabberd takes it for a
    # join); it waits for the resume instead (OwnOwed), and a fresh stream's
    # joins carry it anyway.
    # A room whose presence differs from what it has in the idle time
    # alone waits for OwnIdleFire ($idleDue 1, or the next other change).
    method OwnToRooms {{idleDue 0}} {
        set OwnDue ""
        if {[array size Says] == 0} return
        if {[catch {$client conn state} state] || $state ne "connected"} {
            set OwnOwed 1
            return
        }
        set OwnOwed 0
        set held 0
        foreach roomJid [array names Says] {
            if {[$muc Leaving $roomJid]} continue
            set now [$self OwnChildren $roomJid]
            set sent [dict get $Says($roomJid) sent]
            if {$now eq $sent} continue
            if {!$idleDue && [$muc Has $roomJid]
                    && [WithoutIdle $now] eq [WithoutIdle $sent]} {
                set held 1
                continue
            }
            if {[$muc Pending $roomJid]} {
                if {![$muc Unsent $roomJid]} { dict set Says($roomJid) owed 1 }
                continue
            }
            $self SendOwn $roomJid
        }
        if {$held && $OwnIdleDue eq ""} {
            set OwnIdleDue [tacky::clock after $::tacky_muc::OwnIdleMs [mymethod OwnIdleFire]]
        }
    }

    # A module's elements on our presence to $roomJid, under $key ({}
    # removes them), sent at once when we are in the room (and they
    # changed). A no-op for a room we are not tracking.
    # $send 0 changes what the next presence carries and sends nothing.
    method SetPresenceExtension {roomJid key nodes {send 1}} {
        set roomJid [jid norm $roomJid]
        if {![info exists Says($roomJid)]} return
        if {[llength $nodes]} {
            dict set Says($roomJid) ext $key $nodes
        } else {
            if {![dict exists $Says($roomJid) ext $key]} return
            dict unset Says($roomJid) ext $key
        }
        if {$send && [$muc Has $roomJid]} {
            $self SendOwn $roomJid
        }
    }
}

namespace eval ::tacky_muc_ownpresence { namespace path [list ::tacky_muc {*}[namespace path]] }
