if 0 {
    tacky_muc_invites - invitations to rooms, sent and received: the room
    module's part `invites`.

    Sent: through the room (XEP-0045 7.8.2) or directly (XEP-0249); a
    refusal or a bounce is told as <InviteFailed>.
    Received: a room we do not know, or one that names an inviter we know,
    is asked what it is first (VetInvite), once for a burst, and its
    invitation comes as a request. An accepted one bookmarks the room and
    joins it; a join refused for good puts the bookmark back as it was.
    A room may have a way of its own for both, by a token (`roomWay`,
    client/ask.tcl).

    The face, beside the verbs of the wire:
      OnInvite, OnDirectInvite, OnDecline   a stanza sorted by OnMessage
      InviteBounced FROM STANZA             an error to one of ours: 1
      RoomKnownOrAdmitted FROM STANZA, IsContact JID, NamesOccupant FROM BY
                                            whose word an invitation is
      RequestPending ROOM, VetInvite ...    asked first
      AskInvitingAgain ALL                  what went down with a stream
      ArchivedInvite, ArchiveVetted         the archive's copies
      InviteCameIn ROOM, UndoAcceptedInvite ROOM STANZA   how the join ended
}

tacky::type tacky_muc_invites {
    option -client -readonly yes
    option -muc -readonly yes

    variable client
    variable muc

    # Rooms we do not know whose mediated invitation, naming a contact or
    # the room's own occupant, waits on their disco#info (VetInvite), so a
    # burst asks each room once: {stanza S mucX X tell 0|1 archived R}, S
    # the live invitation ("" for none yet), R the newest archived result
    # (ArchivedInvite, "" for none). `ask` numbers the question whose answer
    # counts, `lost` is 1 once it ended with no stream to carry it.
    variable InviteVetting -array {}
    # Rooms whose archived invitation is being filed now that they answered
    # as a conference (OnInviteVetted, ArchiveVetted).
    variable ArchiveVetted -array {}
    # Invitations we sent, by their message's id: {room to sent-ms ?direct?}.
    # The room's only word on a mediated one is a refusal, an error message
    # with that id (ejabberd's not-allowed where invitations are the owners'
    # and admins'), told as <InviteFailed> rather than dropped with the
    # room's other errors. A direct one (`direct`) bounced
    # by its addressee or the addressee's server (an unreachable server
    # over s2s) is told the same way. Kept ten minutes; pruned as
    # invitations go out.
    variable SentInvites -array {}
    variable InviteSeq 0
    # room -> the bookmark row it had before accept_invite bookmarked it
    # ("" for none), until the join that followed came in or was refused:
    # a refused one is undone (UndoAcceptedInvite).
    variable AcceptedInvites -array {}

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set muc $options(-muc)
    }

    # =====================================================================
    # Invitations
    # =====================================================================

    # -continue and -thread as direct_invite's (XEP-0045 7.9): its own
    # when it goes through the room, not the wire's.
    method invite {args} {
        array set opts {-reason "" -continue 0 -thread ""}
        array set opts $args

        set now [tacky::clock milliseconds]
        foreach {k v} [array get SentInvites] {
            if {$now - [lindex $v 2] > 600000} { unset SentInvites($k) }
        }
        set id inv[incr InviteSeq]-[tacky::clock microseconds]
        set room [if {[jid valid $opts(-jid)]} {jid norm [jid bare $opts(-jid)]} else {string cat $opts(-jid)}]
        set SentInvites($id) [list $room $opts(-to) $now]
        $client write [j message -to $opts(-jid) -id $id {
            j x -ns http://jabber.org/protocol/muc#user {
                j invite -to $opts(-to) {
                    if {$opts(-reason) ne ""} {
                        j reason -body $opts(-reason)
                    }
                    if {$opts(-continue)} {
                        j continue {*}[if {$opts(-thread) ne ""} {list -thread $opts(-thread)}]
                    }
                }
            }
        }]
    }

    # XEP-0249: invite $to straight to the room, not through it. The room
    # never hears of it, so it grants nothing (a members-only room needs
    # the owner's affiliation or a mediated invite for that); `continue`
    # says the room carries on the 1:1 conversation of `thread`.
    method direct_invite {args} {
        array set opts {-reason "" -password "" -continue 0 -thread ""}
        array set opts $args
        set room [jid norm $opts(-jid)]
        if {![jid valid $room] || [jid username $room] eq ""
                || [jid resource $room] ne "" || [jid query $room] ne ""} {
            error "muc direct_invite: \"$opts(-jid)\" is not a room's bare JID"
        }
        if {![jid valid $opts(-to)] || [jid query $opts(-to)] ne ""} {
            error "muc direct_invite: \"$opts(-to)\" is not a JID"
        }
        if {![string is boolean -strict $opts(-continue)]} {
            error "muc direct_invite: -continue is true or false, not \"$opts(-continue)\""
        }
        # A room with a way of its own (`roomWay`): it settles what goes with
        # the invitation, or sends it through the room.
        if {$opts(-password) eq ""} {
            set way [$client ask of roomWay $room]
            if {$way ne ""} {
                set opts(-jid) $room
                if {[{*}$way invite $room [array get opts] [mymethod DirectInviteSend]]} return
            }
        }
        $self DirectInviteSend {*}[array get opts]
    }

    # The same through the room (XEP-0045 7.8.2), which makes the invitee a
    # member first. The room's copy goes to them alone: ours is kept in our
    # chat with them, as a direct one's is.
    method InviteByRoom {invite} {
        $self invite {*}$invite
        $client message StoreOwnInvite [jid norm [jid bare [dict get $invite -to]]] \
            [$self DirectInviteStanza [new_wire_id] $invite]
    }

    # direct_invite's stanza, its password (or a token in its place) settled.
    method DirectInviteSend {args} {
        array set opts $args
        set room [jid norm $opts(-jid)]
        # An id and an origin-id: the copy our archive and our other
        # devices' carbons keep is then known as ours (message.tcl
        # ExtractEnvelopeIds), never an invitation to us.
        set id [new_wire_id]
        # Kept as `invite`'s are: a bounce of it is told as <InviteFailed>.
        set now [tacky::clock milliseconds]
        foreach {k v} [array get SentInvites] {
            if {$now - [lindex $v 2] > 600000} { unset SentInvites($k) }
        }
        set SentInvites($id) [list $room $opts(-to) $now direct]
        set stanza [$self DirectInviteStanza $id $args]
        # To a contact whose chat is set to OpenPGP it goes sealed with its
        # words and password, or not at all (<InviteFailed>).
        if {[$client has message] && [$client message OpenpgpChosen $opts(-to)]} {
            set withheld [mymethod InviteWithheld $id]
            if {![$client has groupcall]} {
                {*}$withheld "the chat is set to OpenPGP, and the invitation would go in the clear"
                return
            }
            set origin [lindex [dict get $stanza children] 0]
            $client groupcall Post $opts(-to) [lrange [dict get $stanza children] 1 end] chat \
                [dict create id $id clear 0 ring 1 outer [list $origin] store 0 withheld $withheld]
            return
        }
        $client write $stanza
    }

    # An error to an invitation of ours, told: 1. A refused one is from the
    # room it went to, with its id. A direct one (direct_invite) bounced: from
    # its addressee, or the addressee's server (an unreachable server's
    # remote-server-timeout, which ejabberd keeps answering for every
    # stanza to that domain for up to s2s_max_retry_delay, 300 s by
    # default, after a failed connection).
    method InviteBounced {from stanza} {
        set id [xsearch $stanza -get @id]
        if {$id eq "" || ![info exists SentInvites($id)]} { return 0 }
        lassign $SentInvites($id) room to - how
        set by [jid norm [jid bare $from]]
        if {$how eq "direct"} {
            set ours [expr {$by eq [jid norm [jid bare $to]] || $by eq [jid norm [jid domain $to]]}]
        } else {
            set ours [expr {$by eq $room}]
        }
        if {!$ours} { return 0 }
        unset SentInvites($id)
        set err [stanza_error $stanza]
        $muc emit muc <InviteFailed> -jid $room -to $to \
            -error [dict get $err condition] -text [dict get $err text]
        return 1
    }

    # A direct invitation that could not be sealed: not sent.
    method InviteWithheld {id why} {
        if {![info exists SentInvites($id)]} return
        lassign $SentInvites($id) room to
        unset SentInvites($id)
        $muc emit muc <InviteFailed> -jid $room -to $to -error not-acceptable -text $why
    }

    method DirectInviteStanza {id invite} {
        array set opts {-reason "" -password "" -continue 0 -thread ""}
        array set opts $invite
        set room [jid norm $opts(-jid)]
        set attrs [list -jid $room]
        if {$opts(-password) ne ""} { lappend attrs -password $opts(-password) }
        if {$opts(-reason) ne ""} { lappend attrs -reason $opts(-reason) }
        if {$opts(-continue)} { lappend attrs -continue true }
        if {$opts(-thread) ne ""} { lappend attrs -thread $opts(-thread) }
        # With a body for a client that knows no XEP-0249 (and
        # so an archive and an offline store keep it; Conversations and
        # Gajim send none), worded as a server words the invitation it
        # relays, never with the password, and marked an XEP-0428 fallback
        # for the <x/> so a client that reads the invitation shows that
        # instead (ours files its own words: invitations.tcl InviteBody).
        set body "[jid norm [jid bare [$client cget -jid]]] invites you to the room $room"
        if {$opts(-reason) ne ""} { append body " ($opts(-reason))" }
        return [j message -to $opts(-to) -id $id {
            j origin-id -ns urn:xmpp:sid:0 -id $id
            j x -ns jabber:x:conference {*}$attrs
            j body -body $body
            j fallback -ns urn:xmpp:fallback:0 -for jabber:x:conference
        }]
    }

    method decline {args} {
        array set opts {-reason ""}
        array set opts $args

        $client write [j message -to $opts(-jid) {
            j x -ns http://jabber.org/protocol/muc#user {
                j decline -to $opts(-to) {
                    if {$opts(-reason) ne ""} {
                        j reason -body $opts(-reason)
                    }
                }
            }
        }]
    }

    # Accept and decline name the invite message itself (content type
    # `invite`, message.tcl "Invites"), by its chat and timestamp, so a host
    # acts on the card it shows and never handles the room's password. Both
    # do nothing for a row that is no group chat invite; the invite's state
    # follows as message <Edited>.

    # Join: the room bookmarked with autojoin and the password the invite
    # carried, which bookmarks joins. Accepting one declined earlier takes
    # the "no" back. The bookmark's <Changed> re-sends every invite to the
    # room, this one included.
    tackymethod accept_invite {args} {
        set args [$client message RowArgs $args]
        array set opts {-chat "" -timestamp ""}
        array set opts $args
        set store [list $client message messagestore]
        set row [{*}$store inviteAt $opts(-chat) $opts(-timestamp)]
        if {$row eq "" || [dict getdef [dict get $row invite] kind ""] ne "room"} return
        set invite [dict get $row invite]
        set room [jid norm [jid bare [dict get $invite room]]]
        # Whoever may have a way of its own into the room (`roomWay`); one that
        # cannot say fails this here, and the invitation stays as it is.
        set way [$client ask of roomWay $room]
        if {[dict get $row state] eq "declined"} {
            {*}$store setInviteState $opts(-chat) $opts(-timestamp) ""
        }
        set password [dict getdef $invite password ""]
        if {![$muc is_joined -jid $room]} {
            set before ""
            catch {set before [$client bookmarks Row $room]}
            set AcceptedInvites($room) $before
        }
        set jid [dict get $invite room]
        if {$way ne ""} {
            try {
                if {[{*}$way accept $room $jid $password [string match {*\?join} $opts(-chat)] \
                        [mymethod AcceptPlain $jid $password] [mymethod AcceptInviteRefused $room]]} return
            } on error {text opt} {
                $self AcceptInviteRefused $room $text
                return -options $opt $text
            }
        }
        if {$password ne ""} {
            $self AcceptPlain $jid $password
        } else {
            $client bookmarks item -jid $jid -autojoin 1
        }
        return
    }

    # An ordinary room after all: the password is the room's.
    method AcceptPlain {jid password} {
        $client bookmarks item -jid $jid -autojoin 1 -password $password
    }

    method AcceptInviteRefused {room text} {
        jlog warn "muc: the invite to $room was not accepted: $text"
        if {[info exists AcceptedInvites($room)]} { unset AcceptedInvites($room) }
    }

    # The room has us: the bookmark an invitation made stays.
    method InviteCameIn {roomJid} { unset -nocomplain AcceptedInvites($roomJid) }

    # The join an accepted invite started was refused for good (not a
    # passing condition): its bookmark goes back to what it was, none for
    # a room it made, so the room is not joined again at every connect
    # and the invite reads pending again.
    method UndoAcceptedInvite {roomJid stanza} {
        if {![info exists AcceptedInvites($roomJid)]} return
        set err [stanza_error $stanza]
        if {[xsearch $stanza error -get @type] eq "wait" || [dict get $err condition] in
                {remote-server-timeout remote-server-not-found resource-constraint}} return
        set before $AcceptedInvites($roomJid)
        unset AcceptedInvites($roomJid)
        if {$before eq ""} {
            catch {$client bookmarks remove -jid $roomJid -leave 0}
        } else {
            catch {$client bookmarks item -jid $roomJid -autojoin [dict get $before autojoin] \
                -password [dict get $before password]}
        }
    }

    # Say no. A relayed invite tells its inviter so through the room; a
    # direct one has no decline in XEP-0249 and is only marked. The row
    # stays as a record -- unless that leaves a room's chat holding nothing
    # but invites turned down, a room never joined: that chat goes, and
    # with it the room's place in the chat list.
    tackymethod decline_invite {args} {
        set args [$client message RowArgs $args]
        array set opts {-chat "" -timestamp "" -reason ""}
        array set opts $args
        set chatJid $opts(-chat)
        set ts $opts(-timestamp)
        set store [list $client message messagestore]
        set row [{*}$store inviteAt $chatJid $ts]
        if {$row eq "" || [dict getdef [dict get $row invite] kind ""] ne "room"} return
        set invite [dict get $row invite]
        set relayed [string match {*\?join} $chatJid]
        # The inviter as the room named it (ParseInvite's decline_to: an
        # occupant JID kept whole); an older row has only the
        # bare `inviter`, which for an occupant was the room's own JID and
        # names nobody to tell.
        set to [dict getdef $invite decline_to [dict getdef $invite inviter ""]]
        if {$relayed && $to ne "" && $to ne [dict get $invite room]} {
            $self decline -jid [dict get $invite room] -to $to -reason $opts(-reason)
        }
        {*}$store setInviteState $chatJid $ts declined
        # (it may stand for a subscription somebody made for us)
        if {$relayed} { catch {$client mucsub Declined [dict get $invite room]} }
        if {$relayed && [{*}$store onlyDeclinedInvites $chatJid]} {
            {*}$store clearChat $chatJid
            $client chats Forget $chatJid
        } else {
            $client message EmitMessagePatch $chatJid $ts
        }
        $client chatlist EmitEntry $chatJid
        return
    }

    # Whether a mediated invitation from $from, the room's bare JID, may
    # pass: a room we know (joined, joining or bookmarked) or one the
    # stranger rule admits.
    method RoomKnownOrAdmitted {from stanza} {
        if {[$client message IsKnownRoom [jid norm $from]]} { return 1 }
        return [expr {![$muc StrangerFrom $from $stanza]}]
    }

    # Whether $jid (as a mediated invitation names it) is a roster contact.
    method IsContact {jid} {
        if {$jid eq "" || ![jid valid $jid]} { return 0 }
        set bare [jid norm [jid bare $jid]]
        if {[catch {$client roster subscription -jid $bare} sub]} { return 0 }
        expr {$sub in {to from both}}
    }

    # Whether $inviter, as a mediated invitation from $from names it, is an
    # occupant JID of that very room (room/nick).
    method NamesOccupant {from inviter} {
        if {$inviter eq "" || ![jid valid $inviter] || [jid resource $inviter] eq ""} {
            return 0
        }
        expr {[jid norm [jid bare $inviter]] eq [jid norm $from]}
    }

    # Whether $room, one we do not know, has a request standing: an
    # invitation of it in room?join neither accepted nor declined.
    method RequestPending {room} {
        if {[catch {$client message messagestore pendingInvite ${room}?join} p]} { return 0 }
        return $p
    }

    # Ask $room, which sent a mediated invitation naming a contact, for its
    # disco#info: a conference identity makes it an <Invite> with -request
    # 1 (its service's when the room is item-not-found: OnInviteVetted),
    # anything else (an error, no answer, a user's account) a <Blocked>,
    # or, with $tell 0 (an inviter named by occupant JID), nothing. More
    # invitations while it is asked are the same one ($stanza "" is none
    # live: ArchivedInvite's question).
    method VetInvite {room stanza mucX {tell 1}} {
        if {[info exists InviteVetting($room)]} {
            if {$stanza ne "" && [dict get $InviteVetting($room) stanza] eq ""} {
                dict set InviteVetting($room) stanza $stanza
                dict set InviteVetting($room) mucX $mucX
                dict set InviteVetting($room) tell $tell
            } else {
                jlog debug "muc: invitation from $room while it is being asked: merged"
            }
            return
        }
        set InviteVetting($room) [dict create stanza $stanza mucX $mucX tell $tell archived "" ask 0 lost 0]
        $self AskInviting $room
    }

    method AskInviting {room} {
        dict incr InviteVetting($room) ask
        dict set InviteVetting($room) lost 0
        $muc AskInfo $room [mymethod OnInviteVetted $room [dict get $InviteVetting($room) ask] 0]
    }

    # A question the stream took with it is no answer of the room's: each is
    # asked again on a fresh stream, and on a resumed one those that ended
    # meanwhile.
    method AskInvitingAgain {all} {
        foreach room [array names InviteVetting] {
            if {$all || [dict get $InviteVetting($room) lost]} { $self AskInviting $room }
        }
    }

    # A room that hides itself from strangers (a private MUX one, inviting
    # for a member who may not make us one) answers item-not-found: its
    # service is asked then, and the word of a conference service (or a MUX
    # one, whatever it calls itself) is enough, no user having an address
    # there.
    method OnInviteVetted {room ask service answer} {
        if {![info exists InviteVetting($room)] || [dict get $InviteVetting($room) ask] != $ask} return
        if {[xsearch $answer -get @type] eq "error"
                && [dict get [stanza_error $answer] condition] eq "remote-server-timeout"
                && ([catch {$client conn connected_since} since] || $since == 0)} {
            dict set InviteVetting($room) lost 1
            return
        }
        if {!$service && [xsearch $answer -get @type] eq "error"
                && [dict get [stanza_error $answer] condition] eq "item-not-found"} {
            $muc AskInfo [jid domain $room] [mymethod OnInviteVetted $room $ask 1]
            return
        }
        set v $InviteVetting($room)
        unset InviteVetting($room)
        set says [InfoSays $answer]
        if {![dict get $says conference] && !($service && [dict get $says answered]
                && "https://ns.another.im/mux/0" in [xsearch $answer query feature -gather @var])} {
            jlog debug "muc: $room is no room; its invitation dropped"
            if {[dict get $v stanza] ne "" && [dict get $v tell]} {
                $client emit message <Blocked> -from $room -reason stranger
            }
            return
        }
        if {[$self RequestPending $room]} {
            jlog debug "muc: invitation from $room merged into its pending request"
            return
        }
        if {[dict get $v stanza] ne ""} {
            $self OnInvite [dict get $v stanza] [dict get $v mucX] 1
            return
        }
        # The archive's (ArchivedInvite): filed as the catch-up files a
        # known room's, history, so it rings nothing; the row is the request.
        set ArchiveVetted($room) 1
        try {
            $client message FileVettedInvites [list [dict get $v archived]]
        } finally {
            unset -nocomplain ArchiveVetted($room)
        }
    }

    # A relayed invitation the account archive kept while we
    # were away, from a room we neither know nor admit (message.tcl
    # CatchupPage), where live would have asked the room (one naming a
    # contact, or the room's own occupant): 1 when it is taken here -- the
    # room asked as live asks it (VetInvite, from the archive never told
    # as <Blocked>), or merged into the request the room already has, the
    # newest of a burst kept -- 0 when it meets the stranger rule. $resultNode
    # is the archive's <result/>, filed once the room answers as a conference.
    method ArchivedInvite {from msgNode resultNode} {
        if {![jid valid $from] || [jid resource $from] ne ""
                || [xsearch $msgNode -get @type] ni {"" normal}} { return 0 }
        set mucX [lindex [xsearch $msgNode x -ns http://jabber.org/protocol/muc#user] 0]
        set inviteNode [lindex [xsearch $mucX invite] 0]
        if {$inviteNode eq ""} { return 0 }
        set inviter [xsearch $inviteNode -get @from]
        if {![$self IsContact $inviter] && ![$self NamesOccupant $from $inviter]} { return 0 }
        set room [jid norm $from]
        if {[$self RequestPending $room]} {
            jlog debug "muc: archived invitation from $room merged into its pending request"
            return 1
        }
        if {![info exists InviteVetting($room)]} { $self VetInvite $room "" "" 0 }
        dict set InviteVetting($room) archived $resultNode
        return 1
    }

    # Whether $from's archived invitation is being filed now that the room
    # answered as a conference (OnInviteVetted).
    method ArchiveVetted {from} {
        expr {[jid valid $from] && [info exists ArchiveVetted([jid norm [jid bare $from]])]}
    }

    # $request 1: from a room we do not know, passed on the contact it
    # names (an unchecked name) and its saying it is a room; the host shows
    # it as a request rather than acting on it.
    method OnInvite {stanza mucX request} {
        set roomJid [jid norm [jid bare [xsearch $stanza -get @from]]]
        set inviteNode [lindex [xsearch $mucX invite] 0]
        set inviterJid [xsearch $inviteNode -get @from]
        set reason [xsearch $inviteNode reason -get body]
        set password [xsearch $mucX password -get body]

        set continueThread [xsearch $inviteNode continue -get @thread]

        $muc emit muc <Invite> \
            -jid $roomJid -from $inviterJid -reason $reason \
            -password $password -continue $continueThread -request $request
        # And kept, in the room's chat, as the message the user answers
        # (message.tcl, "Invites"; accept_invite / decline_invite).
        $client message ingestLive ${roomJid}?join $stanza
    }

    # XEP-0249: <x jid='...' password='...' reason='...' continue='true'
    # thread='...'/>, all as attributes -- unlike the mediated form, which
    # nests <reason/> and <password/> as children of <invite/>.
    method OnDirectInvite {stanza xNode} {
        # The room is the inviter's word: a room's bare JID, or no invite.
        set rawRoom [xsearch $xNode -get @jid]
        if {[catch {::tacky::InvitedRoom $rawRoom} roomJid] || [jid resource $rawRoom] ne ""
                || [jid username $roomJid] eq ""} {
            jlog debug "muc: direct invite with no room JID (\"$rawRoom\") dropped"
            return
        }
        set inviterJid [xsearch $stanza -get @from]
        set reason [xsearch $xNode -get @reason]
        set password [xsearch $xNode -get @password]
        set continueFlag [xsearch $xNode -get @continue]
        set thread [xsearch $xNode -get @thread]
        set continueThread [if {$continueFlag in {true 1}} {string cat $thread}]

        $muc emit muc <Invite> \
            -jid $roomJid -from $inviterJid -reason $reason \
            -password $password -continue $continueThread -request 0
        # And kept as the inviter's message, in their chat (a room
        # occupant's: the private chat with them).
        $client message ingestLive [$client message PeerChat $inviterJid $stanza] $stanza
    }

    method OnDecline {stanza mucX} {
        set roomJid [jid norm [jid bare [xsearch $stanza -get @from]]]
        set declineNode [lindex [xsearch $mucX decline] 0]
        set declinerJid [xsearch $declineNode -get @from]
        set reason [xsearch $declineNode reason -get body]

        $muc emit muc <Decline> \
            -jid $roomJid -from $declinerJid -reason $reason
    }
}

namespace eval ::tacky_muc_invites { namespace path [list ::tacky_muc {*}[namespace path]] }
