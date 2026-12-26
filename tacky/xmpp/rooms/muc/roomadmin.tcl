if 0 {
    tacky_muc_admin - what a room's owners, admins and moderators do: the
    room module's part `admin`.

    XEP-0045's verbs by role (kick, role, voice), by affiliation (affiliation,
    get_list) and of the owner (get_config, set_config, cancel_config,
    create_instant), registration with a room, the room's avatar (XEP-0486),
    a service's rooms and our nick reserved there. Each is one question to
    the room and its answer, in words where it is refused; nothing is kept.

    What an answer changes in a room we are in is the facade's: a submit out
    and answered (SubmitOut, OnOwnerResult, OnCancelResult), an affiliation
    of ours taken (NoteAffiliation). destroy_room is there too: it ends a stay.

    The face, beside the verbs of the wire:
      OnActionResult COMMAND ONERROR STANZA   an answer that says done or not
      ActionErrorText CONDITION               a refusal in words
}

tacky::type tacky_muc_admin {
    option -client -readonly yes
    option -muc -readonly yes

    variable client
    variable muc

    # The largest room avatar set_avatar sends (the avatar module keeps
    # nothing larger either).
    typevariable AvatarMaxBytes 1048576

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set muc $options(-muc)
    }

    # =====================================================================
    # Voice
    # =====================================================================

    method request_voice {args} {
        set jid [dict get $args -jid]
        $client write [j message -to $jid {
            j x -ns jabber:x:data -type submit {
                j field -var FORM_TYPE {
                    j value -body http://jabber.org/protocol/muc#request
                }
                j field -var muc#role -type list-single -label {Requested role} {
                    j value -body participant
                }
            }
        }]
    }

    # A moderator's answer to a <VoiceRequest> (XEP-0045 8.6): the request
    # form back to the room, with muc#request_allow saying whether the
    # requester gets voice. The room grants it, and the requester's
    # presence then shows the new role; a denial changes nothing.
    method answer_voice_request {args} {
        array set opts {-requester ""}
        array set opts $args
        if {![string is boolean -strict $opts(-allow)]} {
            error "muc answer_voice_request: -allow is true or false, not \"$opts(-allow)\""
        }
        if {$opts(-nick) eq ""} {
            error "muc answer_voice_request: the requester's -nick is needed"
        }
        set allow [expr {$opts(-allow) ? "true" : "false"}]
        $client write [j message -to [jid norm $opts(-jid)] {
            j x -ns jabber:x:data -type submit {
                j field -var FORM_TYPE {
                    j value -body http://jabber.org/protocol/muc#request
                }
                j field -var muc#role {
                    j value -body participant
                }
                if {$opts(-requester) ne ""} {
                    j field -var muc#jid {
                        j value -body $opts(-requester)
                    }
                }
                j field -var muc#roomnick {
                    j value -body $opts(-nick)
                }
                j field -var muc#request_allow {
                    j value -body $allow
                }
            }
        }]
    }

    # =====================================================================
    # Role management (by nick, muc#admin)
    # =====================================================================

    method kick {args} {
        dict set args -onerror [tacky_onerror $client muc kick \
            [dict getdef $args -command ""] [dict getdef $args -onerror ""]]
        $self role {*}[dict set args -role none]
    }

    method role {args} {
        array set opts {-reason "" -command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client muc role $opts(-command) $opts(-onerror)]

        set itemAttrs [list -nick $opts(-nick) -role $opts(-role)]

        $client iq request -type set -to $opts(-jid) \
            -command [mymethod OnActionResult $opts(-command) $opts(-onerror)] \
            -payload [j query -ns http://jabber.org/protocol/muc#admin {
                j item {*}$itemAttrs {
                    if {$opts(-reason) ne ""} {
                        j reason -body $opts(-reason)
                    }
                }
            }]
    }

    # =====================================================================
    # Affiliation management (by bare JID, muc#admin)
    # =====================================================================

    method affiliation {args} {
        array set opts {-reason "" -nick "" -command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client muc affiliation $opts(-command) $opts(-onerror)]

        # By the bare JID (XEP-0045 9.1, 9.3): a host may hand us the full
        # real JID an occupant's presence shows, which Prosody refuses
        # (jid-malformed) and so a ban would silently not happen.
        set opts(-target) [jid norm [jid bare $opts(-target)]]
        set itemAttrs [list -jid $opts(-target) -affiliation $opts(-affiliation)]
        if {$opts(-nick) ne ""} {
            lappend itemAttrs -nick $opts(-nick)
        }

        $client iq request -type set -to $opts(-jid) \
            -command [mymethod OnAffiliationSet [jid norm $opts(-jid)] $opts(-target) \
                $opts(-affiliation) $opts(-command) $opts(-onerror)] \
            -payload [j query -ns http://jabber.org/protocol/muc#admin {
                j item {*}$itemAttrs {
                    if {$opts(-reason) ne ""} {
                        j reason -body $opts(-reason)
                    }
                }
            }]
    }

    # =====================================================================
    # List queries
    # =====================================================================

    method get_list {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client muc get_list $opts(-command) $opts(-onerror)]

        lassign [$self ListQuerySpec $opts(-what)] attr val

        $client iq request -type get -to $opts(-jid) \
            -command [mymethod OnListResult $opts(-command) $opts(-onerror)] \
            -payload [j query -ns http://jabber.org/protocol/muc#admin {
                j item -$attr $val
            }]
    }

    # =====================================================================
    # Room configuration (muc#owner)
    # =====================================================================

    method get_config {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client muc get_config $opts(-command) $opts(-onerror)]

        $client iq request -type get -to $opts(-jid) \
            -command [mymethod OnConfigGetResult $opts(-command) $opts(-onerror)] \
            -payload [j query -ns http://jabber.org/protocol/muc#owner]
    }

    method set_config {args} {
        array set opts {-form "" -command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client muc set_config $opts(-command) $opts(-onerror)]

        set before [$muc SerialOf [jid norm $opts(-jid)]]
        $muc SubmitOut [jid norm $opts(-jid)] $opts(-form)
        $client iq request -type set -to $opts(-jid) \
            -command [list $muc OnOwnerResult [jid norm $opts(-jid)] $before \
                $opts(-command) $opts(-onerror)] \
            -payload [j query -ns http://jabber.org/protocol/muc#owner {
                j #as-is [::tacky::forms::serialize $opts(-form)]
            }]
    }

    method cancel_config {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client muc cancel_config $opts(-command) $opts(-onerror)]

        $client iq request -type set -to $opts(-jid) \
            -command [list $muc OnCancelResult [jid norm $opts(-jid)] $opts(-command) $opts(-onerror)] \
            -payload [j query -ns http://jabber.org/protocol/muc#owner {
                j x -ns jabber:x:data -type cancel
            }]
    }

    method create_instant {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client muc create_instant \
                $opts(-command) $opts(-onerror)]

        set before [$muc SerialOf [jid norm $opts(-jid)]]
        $muc SubmitOut [jid norm $opts(-jid)]
        $client iq request -type set -to $opts(-jid) \
            -command [list $muc OnOwnerResult [jid norm $opts(-jid)] $before \
                $opts(-command) $opts(-onerror)] \
            -payload [j query -ns http://jabber.org/protocol/muc#owner {
                j x -ns jabber:x:data -type submit
            }]
    }

    # =====================================================================
    # The room's avatar (XEP-0486: the PHOTO of the room's vCard)
    # =====================================================================

    # set_avatar -jid $room ?-data $bytes? ?-type $mime?: an owner sets
    # (or, with no -data, removes) the room's avatar. The room's vCard is
    # read first, so whatever else it holds stays; then it is stored
    # whole with the new PHOTO. The room tells its occupants (a 104, a
    # presence with the new hash); our own copy is read back at once.
    method set_avatar {args} {
        array set opts {-data "" -type image/png -command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client muc set_avatar $opts(-command) $opts(-onerror)]
        set roomJid [jid norm $opts(-jid)]
        if {[string length $opts(-data)] > $AvatarMaxBytes} {
            error "The image is too large for a room avatar"
        }
        if {$opts(-data) ne "" && ![regexp {^image/[A-Za-z0-9.+-]+$} $opts(-type)]} {
            error "muc set_avatar: \"$opts(-type)\" is not an image type"
        }
        $client iq request -type get -to $roomJid -payload [j vCard -ns vcard-temp] \
            -command [mymethod OnRoomVCard $roomJid $opts(-data) $opts(-type) \
                $opts(-command) $opts(-onerror)]
    }

    method OnRoomVCard {roomJid data mimeType command onerror stanza} {
        set children {}
        if {[xsearch $stanza -get @type] eq "result"} {
            set vcard [lindex [xsearch $stanza vCard -ns vcard-temp] 0]
            if {$vcard ne ""} {
                foreach child [dict get $vcard children] {
                    if {[dict get $child tag] ne "PHOTO"} { lappend children $child }
                }
            }
        } elseif {[dict get [stanza_error $stanza] condition] ni {item-not-found service-unavailable}} {
            # A room with no vCard yet answers one of those; anything else
            # (forbidden) will refuse the store as well.
            $self ReportActionError $onerror $stanza
            return
        }
        set b64 [binary encode base64 $data]
        $client iq request -type set -to $roomJid \
            -command [mymethod OnRoomAvatarSet $roomJid [expr {$data eq ""}] $command $onerror] \
            -payload [j vCard -ns vcard-temp {
                foreach child $children { j #as-is $child }
                if {$data ne ""} {
                    j PHOTO {
                        j TYPE -body $mimeType
                        j BINVAL -body $b64
                    }
                }
            }]
    }

    method OnRoomAvatarSet {roomJid removed command onerror stanza} {
        if {[$self ReportActionError $onerror $stanza]} return
        if {$removed} {
            $client avatar Forget $roomJid
        } else {
            $client avatar FetchVCard $roomJid 1
        }
        if {$command ne ""} { {*}$command "" }
    }

    # =====================================================================
    # Registration (jabber:iq:register)
    # =====================================================================

    method get_registration {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client muc get_registration \
                $opts(-command) $opts(-onerror)]

        $client iq request -type get -to $opts(-jid) \
            -command [mymethod OnConfigGetResult $opts(-command) $opts(-onerror)] \
            -payload [j query -ns jabber:iq:register]
    }

    method set_registration {args} {
        array set opts {-form "" -command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client muc set_registration \
                $opts(-command) $opts(-onerror)]

        $client iq request -type set -to $opts(-jid) \
            -command [mymethod OnActionResult $opts(-command) $opts(-onerror)] \
            -payload [j query -ns jabber:iq:register {
                j #as-is [::tacky::forms::serialize $opts(-form)]
            }]
    }

    # =====================================================================
    # Discovery helpers
    # =====================================================================

    method discover_rooms {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client muc discover_rooms \
                $opts(-command) $opts(-onerror)]

        $client iq request -type get -to $opts(-jid) \
            -command [mymethod OnDiscoverRoomsResult $opts(-command) $opts(-onerror)] \
            -payload [j query -ns http://jabber.org/protocol/disco#items]
    }

    method reserved_nick {args} {
        array set opts {-command ""}
        array set opts $args

        $muc AskInfo $opts(-jid) [mymethod OnReservedNickResult $opts(-command)] x-roomuser-item
    }

    # =====================================================================
    # Internal: IQ result handlers
    # =====================================================================

    # Our own affiliation change taken: the member list has it on the
    # room's result alone. A room tells its occupants when someone not in
    # it gains or loses an affiliation only as it chooses (XEP-0045 9.3-9.8;
    # Openfire 5.1 and MongooseIM 6.10 tell no one), and a private room's
    # readers must not wait for that: a member the list missed is one an
    # OMEMO room message is not encrypted to.
    method OnAffiliationSet {roomJid target affil command onerror stanza} {
        if {[xsearch $stanza -get @type] eq "result"
                && $affil in {owner admin member none outcast}} {
            $muc NoteAffiliation $roomJid $target $affil
        }
        $self OnActionResult $command $onerror $stanza
    }

    # Result handler for every change asked of a room (kick/ban/role/
    # affiliation, the owner's configuration, instant creation and
    # destruction, a registration). On an error stanza it hands -onerror a
    # ready message; success answers -command with "".
    method OnActionResult {command onerror stanza} {
        if {[$self ReportActionError $onerror $stanza]} return
        if {$command ne ""} {
            {*}$command ""
        }
    }

    # 1 if $stanza is an error (and $onerror, when set, has been told).
    method ReportActionError {onerror stanza} {
        if {[xsearch $stanza -get @type] ne "error"} { return 0 }
        if {$onerror ne ""} {
            {*}$onerror [$self ActionErrorText \
                [dict get [stanza_error $stanza] condition]]
        }
        return 1
    }

    method ActionErrorText {condition} {
        switch -- $condition {
            forbidden      { return "You do not have permission to do that" }
            not-allowed    { return "The server does not allow that action" }
            not-acceptable { return "The server rejected that action" }
            conflict       { return "That conflicts with the room's current state" }
            item-not-found { return "That participant is no longer in the room" }
            default        { return "The action could not be completed" }
        }
    }

    method OnListResult {command onerror stanza} {
        if {[$self ReportActionError $onerror $stanza]} return
        if {$command eq ""} return

        set items {}
        xsearch $stanza query item -script itemNode {
            set d {}
            foreach attr {jid nick role affiliation} {
                dict set d $attr [xsearch $itemNode -get @$attr]
            }
            set reason [xsearch $itemNode reason -get body]
            if {$reason ne ""} {
                dict set d reason $reason
            }
            lappend items $d
        }
        {*}$command $items
    }

    method OnConfigGetResult {command onerror stanza} {
        if {[$self ReportActionError $onerror $stanza]} return
        if {$command eq ""} return

        set formNode [xsearch $stanza query x -ns jabber:x:data]
        if {[llength $formNode] > 0} {
            {*}$command [::tacky::forms::parse [lindex $formNode 0]]
        } else {
            {*}$command {}
        }
    }

    method OnDiscoverRoomsResult {command onerror stanza} {
        if {[$self ReportActionError $onerror $stanza]} return
        if {$command eq ""} return

        set rooms {}
        xsearch $stanza query item -script itemNode {
            set jid [xsearch $itemNode -get @jid]
            set name [xsearch $itemNode -get @name]
            if {$jid ne ""} {
                set occupants ""
                set formNodes [xsearch $itemNode x -ns jabber:x:data]
                if {[llength $formNodes] > 0} {
                    set form [::tacky::forms::parse [lindex $formNodes 0]]
                    foreach field [dict get $form fields] {
                        if {[dict get $field var] eq "muc#roominfo_occupants"} {
                            set occupants [lindex [dict get $field value] 0]
                            break
                        }
                    }
                }
                if {$occupants eq "" && [regexp {^(.*)\s+\((\d+)\)\s*$} $name -> stripped count]} {
                    set name $stripped
                    set occupants $count
                }
                lappend rooms [dict create jid $jid name $name occupants $occupants]
            }
        }
        {*}$command $rooms
    }

    method OnReservedNickResult {command stanza} {
        if {$command eq ""} return

        set type_ [xsearch $stanza -get @type]
        if {$type_ eq "error"} {
            {*}$command ""
            return
        }

        set nick [xsearch $stanza query identity -get @name]
        {*}$command $nick
    }

    # The schema long named the singular (owner, admin, member, outcast)
    # where this took only the plural; both are taken.
    method ListQuerySpec {what} {
        switch -- $what {
            member - members    {return {affiliation member}}
            outcast - outcasts  {return {affiliation outcast}}
            admin - admins      {return {affiliation admin}}
            owner - owners      {return {affiliation owner}}
            moderator - moderators {return {role moderator}}
            participant - participants {return {role participant}}
            visitor - visitors  {return {role visitor}}
            default    {error "Unknown list type: $what"}
        }
    }
}

namespace eval ::tacky_muc_admin { namespace path [list ::tacky_muc {*}[namespace path]] }
