if 0 {
    tacky_muc_subnicks - who writes to a room under a nick without being in
    it, by the room's own list of its MUC/Sub subscribers: the room module's
    part `subnicks`.

    No presence tells of them. The list is asked when somebody asks who a
    nick is, and believed for SUBSCRIBERS_MS: a nick changes hands, so an
    older one says nothing. A nick listed twice, or with no real JID, names
    nobody, nor does one an occupant has.

    The face:
      SubscriberJid ROOM NICK       the subscriber's real bare JID, or ""
      AskSubscribers ROOM NICK CMD  asks the room; 1 when CMD will run
      NoteSubscribers ROOM ROWS     a list came, for whatever reason (absent.tcl)
      ForgetSubscribers             another stream: nothing heard counts
}

tacky::type tacky_muc_subnicks {
    option -client -readonly yes
    option -muc -readonly yes

    variable client
    variable muc

    # room -> {at MS nicks {NICK JID ..}}: its subscribers as it last listed
    # them, JID "" for a nick listed twice or with no real JID.
    variable SubscriberNicks -array {}
    # room -> {{nick cmd} ..} that wait for the list (AskSubscribers).
    variable SubscribersAsked -array {}
    # {room nick} -> when it may be asked again after a list without the
    # nick, nick "" for a room that refused.
    variable SubscribersMissed -array {}

    typevariable SUBSCRIBERS_MS 60000
    # How soon the list is asked for again for a nick it did not have; where
    # the room refused it, SUBSCRIBERS_MS on.
    typevariable SUBSCRIBERS_AGAIN_MS 5000

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set muc $options(-muc)
    }

    # Who has written to $roomJid under $nick without being in it: the real
    # bare JID of the one subscriber the room listed under that nick within
    # SUBSCRIBERS_MS, "" when it named none, or an occupant has the nick.
    method SubscriberJid {roomJid nick} {
        set roomJid [jid norm $roomJid]
        if {$nick eq "" || ![info exists SubscriberNicks($roomJid)]
                || [tacky::clock milliseconds] - [dict get $SubscriberNicks($roomJid) at] > $SUBSCRIBERS_MS
                || [$muc occupant -jid $roomJid -nick $nick] ne ""} { return "" }
        dict getdef [dict get $SubscriberNicks($roomJid) nicks] $nick ""
    }

    # Asks the room for its subscribers, for the one with $nick, unless it was
    # asked for them a moment ago or has no MUC/Sub; $cmd runs once
    # SubscriberJid knows what the room said, also when it said nothing.
    # Answers whether $cmd will run. A list the room gave for another reason
    # is no answer here: he may have subscribed since.
    method AskSubscribers {roomJid nick cmd} {
        set roomJid [jid norm $roomJid]
        if {"urn:xmpp:mucsub:0" ni [dict get [$muc InfoOf $roomJid] features]} { return 0 }
        if {[info exists SubscribersAsked($roomJid)]} {
            lappend SubscribersAsked($roomJid) [list $nick $cmd]
            return 1
        }
        set now [tacky::clock milliseconds]
        foreach key [list [list $roomJid ""] [list $roomJid $nick]] {
            if {[info exists SubscribersMissed($key)] && $now < $SubscribersMissed($key)} { return 0 }
        }
        set SubscribersAsked($roomJid) [list [list $nick $cmd]]
        set serial [$muc Stream]
        if {[catch {
            $muc Mucsub subscribers -jid $roomJid \
                -command [mymethod OnSubscribersAsked $roomJid $serial] \
                -onerror [mymethod OnSubscribersAsked $roomJid $serial {}]
        } err]} {
            jlog debug "muc: the subscribers of $roomJid not asked: $err"
            unset SubscribersAsked($roomJid)
            return 0
        }
        return 1
    }

    method OnSubscribersAsked {roomJid serial rows {refused ""}} {
        if {$refused eq ""} {
            $muc OnAbsentSubscribers $roomJid $serial $rows
        } else {
            jlog debug "muc: $roomJid keeps its subscribers: $refused"
            set SubscribersMissed([list $roomJid ""]) [expr {[tacky::clock milliseconds] + $SUBSCRIBERS_MS}]
        }
        if {![info exists SubscribersAsked($roomJid)]} return
        set waiting $SubscribersAsked($roomJid)
        unset SubscribersAsked($roomJid)
        foreach w $waiting {
            lassign $w nick cmd
            if {[$self SubscriberJid $roomJid $nick] eq ""} {
                set SubscribersMissed([list $roomJid $nick]) [expr {[tacky::clock milliseconds] + $SUBSCRIBERS_AGAIN_MS}]
            }
            if {[catch $cmd err]} { jlog error "muc: $roomJid: $err" }
        }
    }

    method NoteSubscribers {roomJid rows} {
        set nicks [dict create]
        foreach row $rows {
            set nick [dict get $row nick]
            set real [dict get $row jid]
            if {$real ne "" && [catch {jid norm [jid bare $real]} real]} { set real "" }
            if {[dict exists $nicks $nick] && [dict get $nicks $nick] ne $real} { set real "" }
            dict set nicks $nick $real
        }
        set SubscriberNicks($roomJid) [dict create at [tacky::clock milliseconds] nicks $nicks]
    }

    # What still waits is told by its question's own answer or error.
    method ForgetSubscribers {} {
        array unset SubscriberNicks *
        array unset SubscribersMissed *
    }
}
# The module's procs by their bare names, as its methods call them.
namespace eval ::tacky_muc_subnicks { namespace path [list ::tacky_muc {*}[namespace path]] }
