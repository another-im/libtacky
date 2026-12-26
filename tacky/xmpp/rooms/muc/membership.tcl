if 0 {
    tacky_muc_membership - who joined, left, was put out or took another nick,
    told as a row of the room's chat: the room module's part `membership`.

    The rule is above MembershipNotices, a room's own word on it above
    OwnEvent.

    The face:
      AffiliationMembership ROOM NICK REAL PRIOR AFFIL STANZA ?ACTOR?
                                an affiliation changed; PRIOR its class before
      UnavailableMembership ROOM NICK OCCUPANT CODES MUCX STANZA
                                somebody went, was put out or renamed
      PriorClass ROOM WHO       in, out, outcast, or "" for not known
      OwnEvent ROOM STANZA      a room's own event as the notice it makes

    In the store: module muc_membership, a room's row {who {class C ts T}}.
}

tacky::type tacky_muc_membership {
    option -client -readonly yes
    option -muc -readonly yes

    variable client
    variable muc

    # -- membership notices (since 1.3.0) ---------------------------------
    #
    # In a members-only room that is no gateway's (a broadcast channel, a
    # Telegram group: its network tells these itself), a change in who
    # belongs is a notice row in the room's chat (content type
    # `muc_membership`, kind joined|left|removed|banned|renamed, nick, jid,
    # new_nick, name): someone given an affiliation (joined), one taken
    # away (left: 321, or the room's affiliation notice naming none), a kick
    # (removed: 307), a ban (banned: 301, or outcast), a new nick (renamed:
    # 303). Only what the room tells as it happens, while we are in it or
    # subscribed to it (MUC/Sub): never a join's or a rejoin's presences,
    # which carry no such codes and whose affiliations are first seen, and
    # never about ourselves. Plain comings and goings are no notice.
    #
    # Kept per account (module state muc_membership, by room): each
    # person's last class told (in, out, outcast) and its stamp, so a change
    # told again -- a MUC/Sub event after a reconnect, the room's notice and
    # a presence for one change -- is filed once, across restarts. A notice
    # is never unread, notified or the chat's preview (messagestore: a row
    # with a notice).
    typevariable NS_ROOMS https://ns.another.im/mux/0
    typevariable MembershipKeep 500
    typevariable MembershipEchoUs 10000000
    # room -> {who {class C ts T}}, read once
    variable MembershipOf -array {}
    # {room change who} -> microseconds told, for an echo within
    # MembershipEchoUs
    variable MembershipRecent {}

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set muc $options(-muc)
    }

    method MembershipNotices {roomJid} {
        if {[$muc MarkedHidden $roomJid]} { return 0 }
        # A gateway's room (https://ns.another.im/room/1, any kind) is told by its
        # network's own service messages (a Telegram "joined"), never twice.
        if {[$muc KindOf $roomJid] ne ""} { return 0 }
        # A room that tells who joined, left or took another nick itself
        # (OwnEvent): not filed twice from the affiliations and presences of
        # its XEP-0045 face.
        if {[$client ask of tellsMembers $roomJid]} { return 0 }
        return [dict get [$muc PrivacyOf $roomJid] members_only]
    }

    method MembershipState {roomJid} {
        if {![info exists MembershipOf($roomJid)]} {
            set v ""
            catch {set v [[$client store] module_get_text [$client account_id] \
                muc_membership [list $roomJid]]}
            if {[catch {dict size $v}]} { set v "" }
            set MembershipOf($roomJid) $v
        }
        return $MembershipOf($roomJid)
    }

    method KeepMembership {roomJid who class ts} {
        set state [$self MembershipState $roomJid]
        dict set state $who [dict create class $class ts $ts]
        if {[dict size $state] > $MembershipKeep} {
            set rows [lsort -integer -index 1 [lmap {k v} $state {
                list $k [dict get $v ts]
            }]]
            foreach r [lrange $rows 0 end-$MembershipKeep] {
                dict unset state [lindex $r 0]
            }
        }
        set MembershipOf($roomJid) $state
        catch {[$client store] commit [list [::tacky::core::storage::op_module_put_text \
            [$client account_id] muc_membership [list $roomJid] $state]]}
    }

    # The class $real (or nick) had before this change, as far as it is
    # known: the room's member list where it is whole, else what was last
    # told; "" when nothing says.
    method PriorClass {roomJid who} {
        set list [$muc MemberList $roomJid]
        if {[string first "nick:" $who] != 0 && [dict exists [dict get $list members] $who]} {
            return in
        }
        set state [$self MembershipState $roomJid]
        if {[dict exists $state $who]} { return [dict get $state $who class] }
        if {[dict get $list list] eq "complete"} { return out }
        return ""
    }

    # File a notice of $change about $nick ($real its bare JID, "" when the
    # room does not say). -class is the class it leaves them in (joined,
    # left, banned), -stanza the stanza that told it (its XEP-0203 stamp
    # dates the row), -new_nick as the room said; -actor (the nick that did
    # it) is not kept.
    method Membership {roomJid change nick real args} {
        array set opts {-class "" -stanza "" -new_nick "" -actor ""}
        array set opts $args
        if {![$self MembershipNotices $roomJid]} return
        if {$real ne ""} {
            if {[catch {jid norm [jid bare $real]} real]} { set real "" }
        }
        if {$real ne "" && [$muc IsOwn $real]} return
        if {$real eq "" && $nick eq ""} return
        set who [if {$real ne ""} {string cat $real} else {string cat "nick:$nick"}]
        set now [tacky::clock microseconds]
        set ts $now
        if {$opts(-stanza) ne ""} {
            set st [ParseTimestamp [xsearch $opts(-stanza) delay -ns urn:xmpp:delay -get @stamp]]
            # A room we are in tells changes as they happen: a delayed one
            # there is its history replayed at a join.
            if {$st ne "" && [$muc IsKnown $roomJid]} return
            if {$st ne "" && $st < $now} { set ts $st }
        }
        # One change told twice at once (a presence and the room's notice,
        # a joined room's presence and its MUC/Sub event).
        set key [list $roomJid $change $who]
        set recent {}
        foreach {k t} $MembershipRecent {
            if {$now - $t < $MembershipEchoUs} { lappend recent $k $t }
        }
        set MembershipRecent $recent
        if {[dict exists $MembershipRecent $key]} return
        set state [$self MembershipState $roomJid]
        set last [expr {[dict exists $state $who] ? [dict get $state $who] : ""}]
        if {$last ne "" && $ts < $now && $ts <= [dict get $last ts]} return
        if {$opts(-class) ne ""} {
            if {$last ne "" && [dict get $last class] eq $opts(-class)} return
            $self KeepMembership $roomJid $who $opts(-class) $ts
        } elseif {$change in {removed}} {
            $self KeepMembership $roomJid $who \
                [expr {$last eq "" ? "in" : [dict get $last class]}] $ts
        }
        # A later change of theirs ends the echo window of the one before:
        # joined, left and joined again are three.
        foreach k [dict keys $MembershipRecent] {
            if {[lindex $k 0] eq $roomJid && [lindex $k 2] eq $who} {
                dict unset MembershipRecent $k
            }
        }
        dict set MembershipRecent $key $now
        set notice [dict create type muc_membership kind $change nick $nick jid $real]
        if {$opts(-new_nick) ne ""} { dict set notice new_nick $opts(-new_nick) }
        # What to call them, as the members' list does (AbsentName: the
        # roster's name first): a room's affiliation notice names a JID
        # alone, and its English line read "bob@example.com joined".
        set name [$muc AbsentName $real $nick]
        if {$name ne ""} { dict set notice name $name }
        set chat ${roomJid}?join
        set msg [dict create timestamp $ts chat_jid $chat \
            from_jid "" body "" server_status "" notice $notice]
        if {[catch {dict get [$client message messagestore store [list $msg]] inserted} inserted]} {
            jlog warn "$roomJid: a membership notice could not be filed: $inserted"
            return
        }
        if {![llength $inserted]} return
        $client emit message <New> -jid $chat \
            -message [lindex [$client message messagestore get ids $chat $inserted] 0]
    }

    # A change of affiliation, from what it was ($prior class) to $affil:
    # the notice it is, if any.
    method AffiliationMembership {roomJid nick real prior affil stanza {actor ""}} {
        set class [MemberClass $affil]
        if {$class eq "" || $class eq $prior} return
        switch -- $class {
            in { set change joined }
            out {
                # Out of what they were never in is no change.
                if {$prior ni {in ""}} return
                set change left
            }
            outcast { set change banned }
        }
        $self Membership $roomJid $change $nick $real -class $class \
            -stanza $stanza -actor $actor
    }

    # Another occupant's unavailable presence with its codes ($occupant as
    # ParseItem read it), in a room we are in or subscribed to.
    method UnavailableMembership {roomJid nick occupant codes mucX stanza} {
        set real [$muc OccupantRealJid $occupant]
        set actor [xsearch $mucX item actor -get @nick]
        if {303 in $codes} {
            set newNick [xsearch $mucX item -get @nick]
            if {$newNick ne "" && $newNick ne $nick} {
                $self Membership $roomJid renamed $nick $real -new_nick $newNick -stanza $stanza
            }
        } elseif {301 in $codes || [dict get $occupant affiliation] eq "outcast"} {
            $self Membership $roomJid banned $nick $real -class outcast -stanza $stanza -actor $actor
        } elseif {307 in $codes && 333 ni $codes} {
            $self Membership $roomJid removed $nick $real -stanza $stanza -actor $actor
        } elseif {321 in $codes} {
            $self Membership $roomJid left $nick $real -class out -stanza $stanza -actor $actor
        }
    }

    # A room's own word on who joined, left or took another nick, as an event
    # of https://ns.another.im/mux/0 with no body: whoever knows such rooms
    # reads it (`ask element`): "" for no such event, {own 1} for one of ours,
    # else the notice dict. Asked of every room message, so what is none is
    # seen here.
    method OwnEvent {roomJid stanza} {
        if {[HasBody $stanza]} { return "" }
        set ev [xsearch $stanza event -ns $NS_ROOMS]
        if {[llength $ev] != 1} { return "" }
        # (one that fails to read it: no notice, and the message goes on)
        if {[catch {$client ask element $NS_ROOMS [lindex $ev 0] $roomJid $stanza} notice]} {
            jlog warn "$roomJid: its own word on who belongs was not read: $notice"
            return ""
        }
        return $notice
    }
}

namespace eval ::tacky_muc_membership { namespace path [list ::tacky_muc {*}[namespace path]] }
