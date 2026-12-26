if 0 {
    tacky_muc_roominfo - what a room is, by its own word: the room module's
    part `roominfo`.

    A room is asked by disco#info before we join it, once we are in if it had
    not answered, and whenever its configuration changes. By its answer it is
    decided whether it is a room at all, whether its members read it alone and
    show their addresses, and so whether what is written there is encrypted.
    Three things are kept apart: what it said on this stay (InfoOf), what it
    said before and may no longer be so (KeptFeatures), and that it may have
    changed since (Restating). What nobody has said is never "ordinary".

    The face:
      AskInfo JID CMD ?NODE?     any address asked; each its own question
      FetchRoomInfo ROOM         the room's one; InfoIsOut, InfoAwaited: it is out
      AskInfoAgain ROOM          asked though one may be out
      InfoOf, RoomInfoOf ROOM    what it said; as a host is shown it
      MayHave ROOM FEATURE, HasHats, TrustsOccupantId, ShowsRealJids
      RoomReasons, PrivacyOf ROOM ?KEPT?   why its readers are not known; {} they are
      Heard, Restating, RejoinAsks, SaidOrdinary ROOM   how far that holds
      AwayOpen ROOM              an open room we are out of
      SpaceOf, KindOf, NameOf ROOM         kept over a restart
      ConfigChanged ROOM CODES, NoteChanged ROOM   it says it changed
      SubmitOut, OnOwnerResult, OnCancelResult, RoomLocked   our own configuration
      LearnFeatures ROOM STANZA  an answer somebody else had
      InfoBegin, InfoEnd, InfoUnheard, AskInfoOver   a stay's and a stream's turns

    In the store: module states muc_features, muc_space, muc_kind, muc_name.
}

tacky::type tacky_muc_roominfo {
    option -client -readonly yes
    option -muc -readonly yes

    variable client
    variable muc

    # A gateway room's own form on its disco#info (LearnKind).
    typevariable NS_ROOM_KIND https://ns.another.im/room/1
    # XEP-0503: room -> the space its disco#info names, as read (SpaceOf).
    variable SpaceOfRoom -array {}
    # room -> the kind its https://ns.another.im/room/1 form names, as read (KindOf).
    variable KindOfRoom -array {}
    # room -> the name its disco#info identity gives, as read (NameOf).
    variable NameOfRoom -array {}
    # room -> 1: an open room whose configuration changed (ConfigChanged, a
    # submit of ours that makes it private), until it has said what it is
    # now: over errors, and over a reconnect.
    variable Changed -array {}
    variable InfoAskSeq 0
    # room -> what it has said of itself on this join or stay, from its
    # beginning on: info ({fetched features name form ..}, ParseRoomInfo);
    # infoPending, infoAsk, infoFrom, a question that is out, its number and
    # the first whose answer counts; infoTries, how often it was asked again;
    # infoWait, lines wait for it (LineGate); infoRefused, it cannot say;
    # avatarCheck (XEP-0486); locked, submitOut, submitPrivate, a room we made
    # and our configuration of it.
    variable Said -array {}
    variable InfoRetryTimers -array {}
    # What the room said it is is also kept per account (module state
    # muc_features, by room JID), so a room is known for what it is before
    # this connection's disco#info answers: a message written to a private
    # room before the join is encrypted and waits for it. Only the features
    # below are kept; "-" is a room seen with none of them, unlike a room
    # never seen. urn:xmpp:mam:2 says whether the room keeps an archive,
    # which a join asking for no history needs to know before the room's
    # disco#info answers (join, ArchivesNow).
    typevariable RememberedFeatures {muc_membersonly muc_nonanonymous urn:xmpp:occupant-id:0 urn:xmpp:mam:2}
    # room -> its kept features, as read or written once (each presence
    # asks).
    variable KeptFeaturesOf -array {}

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set muc $options(-muc)
    }

    destructor {
        foreach r [array names InfoRetryTimers] { tacky::clock after cancel $InfoRetryTimers($r) }
    }

    # A room, or its service, asked what it is, or by NODE something of it:
    # {*}CMD STANZA, an error and a timeout too. Every call is a question of its
    # own, shared with nobody and kept for nobody: a room answers a stranger,
    # one who is joining and a member differently, and who asks does so at the
    # moment that counts for it. (Where the session's first answer will do,
    # `disco::ask` keeps it.)
    method AskInfo {jid cmd {node ""}} {
        $client iq request -type get -to $jid \
            -payload [j query -ns http://jabber.org/protocol/disco#info \
                {*}[if {$node ne ""} {list -node $node}]] \
            -command $cmd
    }

    method FetchRoomInfo {roomJid} {
        if {![info exists Said($roomJid)]} return
        # A hidden room (JoinHidden) is tacky's own: nothing it says about
        # itself is shown or acted on.
        if {[$muc MarkedHidden $roomJid]} return
        if {[dict get $Said($roomJid) infoPending]} return
        dict set Said($roomJid) infoPending 1
        dict set Said($roomJid) infoAsk [incr InfoAskSeq]
        $self AskInfo $roomJid [mymethod OnRoomInfo $roomJid [$muc SerialOf $roomJid] $InfoAskSeq]
    }

    method InfoBegin {roomJid hidden} {
        set wait [expr {$hidden ? 0 : ![$self SeenBefore $roomJid] ? 1
            : [$self OnlyWasOpen $roomJid] ? 2 : 0}]
        set Said($roomJid) [dict create info [dict create fetched 0 features {} name "" form {}] \
            infoPending 0 infoWait $wait locked 0 submitOut 0]
    }

    method InfoEnd {roomJid} { unset -nocomplain Said($roomJid) }

    # Whether it has answered since.
    method HasSaid {roomJid} {
        expr {[info exists Said($roomJid)] && [dict get $Said($roomJid) info fetched]}
    }

    method InfoIsOut {roomJid} { dict get $Said($roomJid) infoPending }

    # A pending join on a fresh stream: what the room said on the old one is to
    # be asked again (AskInfoOver), as if its answer were still out.
    method InfoUnheard {roomJid} {
        if {![dict get $Said($roomJid) info fetched]} return
        dict set Said($roomJid) info fetched 0
        dict set Said($roomJid) infoPending 1
    }

    # An answer that was out went with the old stream.
    method AskInfoOver {roomJid} {
        dict set Said($roomJid) infoPending 0
        dict set Said($roomJid) infoFrom [expr {$InfoAskSeq + 1}]
        $self FetchRoomInfo $roomJid
    }

    method OnRoomInfo {roomJid serial ask stanza} {
        # (one asked again on a new session: only that answer counts. One
        # asked again on this one while the first is slow: either's answer
        # does, an error only when the last says it)
        if {![$muc SerialIs $roomJid $serial]
                || $ask < [dict getdef $Said($roomJid) infoFrom 0]
                || ($ask != [dict getdef $Said($roomJid) infoAsk 0]
                    && [xsearch $stanza -get @type] eq "error")} return
        dict set Said($roomJid) infoFrom [expr {$InfoAskSeq + 1}]
        dict set Said($roomJid) infoPending 0
        $self TakeRoomInfo $roomJid $stanza
        $self InfoSettled $roomJid $serial
    }

    # The room's disco#info answered, an error and a timeout too, and what
    # it says was taken (mux LearnInfo: whether its lines go encrypted):
    # the lines that waited for it are asked again (LineGate). Not while a
    # submit of ours is out that says what the room will be (SubmitOut).
    #
    # An error says nothing of an open room that changed (Changed): it is
    # asked again (RoomInfoRetry, omemo ReAsk), and what waits goes on
    # waiting, or fails at the bound of a room never heard.
    method InfoSettled {roomJid serial} {
        if {![$muc SerialIs $roomJid $serial]
                || [dict get $Said($roomJid) submitOut]} return
        if {[info exists Changed($roomJid)]} {
            # A line held at the gate goes to the wait that has a bound:
            # one in the clear is not written while the room is Restating
            # (message WriteOrFail).
            $muc WaitersPass $roomJid
            return
        }
        # Nor does one given before a rejoin has us in say anything (a room
        # may hide from who is not in it): it is asked again once in.
        set waited [dict get $Said($roomJid) infoWait]
        if {$waited == 2 && [$muc Pending $roomJid]
                && ![dict get $Said($roomJid) info fetched]} return
        dict set Said($roomJid) infoWait 0
        if {$waited} { $self TellHeard $roomJid }
        $muc AskWaitersAgain $roomJid
        if {$waited && [$client has message]} { $client message RoomSaid $roomJid }
    }

    # Whether anything here says what the room is: its features as it told
    # them before (KeptFeatures), or a record that somebody here has of it.
    method SeenBefore {roomJid} {
        if {[$self KeptFeatures $roomJid] ne ""} { return 1 }
        $client ask of roomSeen $roomJid
    }

    method TakeRoomInfo {roomJid stanza} {
        if {![$muc MarkedHidden $roomJid] && [IsAccountInfo $stanza]} {
            $self NotARoom $roomJid
            return
        }
        # The answer a join waited for, unless the room has us meanwhile (its
        # self-presence under the join's nick came first): nothing is to join
        # then, nor to give up.
        if {[$muc Unsent $roomJid] && [$muc Pending $roomJid]} {
            # Left while the answer was awaited: the presence the join held
            # back does not go out after the leave.
            if {[$muc Leaving $roomJid]} {
                jlog inform "$roomJid: left before the join went out; not sent"
                $muc EndLeftJoin $roomJid
                return
            }
            if {[$muc LeftBehind $roomJid]} return
            if {[xsearch $stanza -get @type] eq "error"
                    && [dict get [stanza_error $stanza] condition] in {item-not-found gone}} {
                $muc JoinGone $roomJid $stanza
                return
            }
            $muc Move $roomJid joining
            $muc ArmJoinTimer $roomJid
            $muc SendJoinPresence $roomJid
        }
        set info [$self ParseRoomInfo $roomJid $stanza]
        if {$info eq ""} {
            $self NoteInfoRefused $roomJid $stanza
            $self RoomInfoRetry $roomJid $stanza
            return
        }
        set trusted [$self TrustsOccupantId $roomJid]
        set hadHats [$self HasHats $roomJid]
        dict set Said($roomJid) info $info
        if {![dict get $Said($roomJid) submitOut]} { unset -nocomplain Changed($roomJid) }
        $muc ReservedNodeGone $roomJid
        if {![$muc MarkedHidden $roomJid]} {
            $self LearnSpace $roomJid $stanza
            $self LearnKind $roomJid $info
            $self LearnName $roomJid $info
            # A MUX channel's room and kind (mux.tcl LearnInfo). A room we
            # made and have not configured has no mode yet and does not say
            # that it is a MUX one (mux-0 4.3): nothing is learnt of it.
            if {![dict get $Said($roomJid) locked]} {
                $client bus publish muc:roominfo -jid $roomJid -stanza $stanza
            }
        }
        $muc MavFeature $roomJid [expr {"urn:xmpp:muc:affiliations:1" in [dict get $info features]}]
        $muc emit muc <RoomInfo> -jid $roomJid -info [$self RoomInfoOf $roomJid]
        if {![$muc MarkedHidden $roomJid]} { $self CheckAvatar $roomJid [dict get $info form] }
        # The occupants' ids were withheld until the room vouched for them.
        if {!$trusted && [$self TrustsOccupantId $roomJid]} {
            dict for {onick occ} [$muc OccupantsOf $roomJid] {
                $muc LearnOccupant $roomJid $occ
                $muc emit muc <Presence> -jid $roomJid -nick $onick \
                    -occupant [$muc WithCaps $roomJid $occ]
            }
        } elseif {$hadHats != [$self HasHats $roomJid]} {
            # Their hats likewise (XEP-0317 §2: a room that says
            # urn:xmpp:hats:0): shown once it says so, a presence read
            # before the answer included, and hidden once it stops.
            dict for {onick occ} [$muc OccupantsOf $roomJid] {
                if {![llength [dict getdef $occ hats {}]]} continue
                $muc emit muc <Presence> -jid $roomJid -nick $onick \
                    -occupant [$muc WithCaps $roomJid $occ]
            }
        }
        $muc NoteRoomFeatures $roomJid
    }

    method RoomInfoRetry {roomJid stanza} {
        if {[$muc MarkedHidden $roomJid]} return
        if {![info exists Changed($roomJid)]
                && ([dict get [stanza_error $stanza] condition] in {item-not-found gone}
                    || [dict get $Said($roomJid) info fetched])} return
        set tries [dict getdef $Said($roomJid) infoTries 0]
        if {$tries >= [llength $::tacky_muc::InfoRetryMs]} return
        dict set Said($roomJid) infoTries [expr {$tries + 1}]
        tacky::clock after cancel [expr {[info exists InfoRetryTimers($roomJid)] ? $InfoRetryTimers($roomJid) : ""}]
        set InfoRetryTimers($roomJid) [tacky::clock after [lindex $::tacky_muc::InfoRetryMs $tries] \
            [mymethod RoomInfoAgain $roomJid [$muc SerialOf $roomJid]]]
    }

    method RoomInfoAgain {roomJid serial} {
        unset -nocomplain InfoRetryTimers($roomJid)
        if {![$muc SerialIs $roomJid $serial]
                || ([dict get $Said($roomJid) info fetched] && ![info exists Changed($roomJid)])} return
        $self FetchRoomInfo $roomJid
    }

    # An open room's configuration changed: nothing it said before counts
    # until it has said what it is now. Not one that has never said, or
    # does no disco#info: nothing here took it for an open one by its word.
    # Nor a gateway's room, or a guest's account: no OMEMO goes there, so
    # there is nothing to wait for, and no bound of that wait (omemo
    # ChannelWait) would end it.
    method NoteChanged {roomJid} {
        if {[$muc MarkedHidden $roomJid] || [$self RoomReasons $roomJid] in {{} unknown}
                || [$self AlwaysClear $roomJid]
                || (![catch {$client omemo GatewayMemory $roomJid} gw] && $gw eq "1")
                || (![catch {$client anonymous} guest] && $guest eq "1")} return
        set Changed($roomJid) 1
        if {[info exists Said($roomJid)]} { dict set Said($roomJid) infoTries 0 }
    }

    # A room that changed has said what it is now: 1 if it had.
    method HeardAnew {roomJid} {
        if {![info exists Changed($roomJid)]} { return 0 }
        unset Changed($roomJid)
        return 1
    }

    # Whether what is known of $roomJid is only that it was open before
    # (KeptFeatures), which may be otherwise by now.
    method OnlyWasOpen {roomJid} {
        expr {[$self RoomReasons $roomJid 1] ni {{} unknown} && ![$self AlwaysClear $roomJid]}
    }

    # A MUX channel made in the clear: never encrypted, whatever it says of
    # its privacy, so nothing there waits to hear it.
    method AlwaysClear {roomJid} {
        $client ask of everClear $roomJid
    }

    # An open room we are out of for now on a live stream, or one of which
    # the stream has not said yet whether it kept us in it (LinkGap): it may
    # have changed meanwhile, and its join, which asks it, is still to come.
    # A line waits for that join (LineGate); a file's upload does by this
    # (message lobby away). Not a room no join of ours is known for, nor
    # one that takes our lines from outside. With no stream at all the same:
    # the next one's sign-in has it asked (message OnReady).
    method AwayOpen {roomJid} {
        if {[catch {jid norm [jid bare $roomJid]} roomJid] || $roomJid eq ""
                || [$muc MarkedHidden $roomJid] || ![$self OnlyWasOpen $roomJid]} { return 0 }
        if {![catch {$client omemo ExplicitChoice $roomJid} v] && $v ne ""} { return 0 }
        lassign [$muc Standing $roomJid] link state
        if {$state ne "none"} {
            return [expr {$state eq "stale" || $state eq "in" && $link ne "up"}]
        }
        if {[$muc TakesFromOutside $roomJid]} { return 0 }
        expr {[$muc PastStayOf $roomJid] ne ""
            || (![catch {$client bookmarks Row $roomJid} bm] && $bm ne "")}
    }

    # Whether a JID about to be joined is a roster contact and not a room
    # of ours: no bookmark names it.
    method IsContactNotRoom {roomJid} {
        if {[catch {$client roster itemOf $roomJid} item] || $item eq ""} { return 0 }
        if {![catch {$client bookmarks Row $roomJid} mark] && $mark ne ""} { return 0 }
        return 1
    }

    # A join's disco#info said the JID is a user's account: the join is
    # given up and the JID is no room for this session, so its messages
    # stay in its own chat. A join presence that went out
    # is taken back.
    method NotARoom {roomJid} {
        jlog warn "$roomJid: its disco#info names a user's account, not a room; the join is given up"
        # (<Left> in every case, so what took the JID for a room at
        # <Joining>, omemo.tcl's rooms, lets go of it)
        $muc Ends $roomJid notroom -text "This is a contact, not a group chat" -error not-acceptable
    }

    # A disco#info answer as the info dict Rooms and SubRooms keep, or ""
    # for an error or no answer.
    method ParseRoomInfo {roomJid stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            jlog debug "$roomJid: disco#info answered\
                [dict get [stanza_error $stanza] condition]"
            return ""
        }
        set query [lindex [xsearch $stanza query -ns http://jabber.org/protocol/disco#info] 0]
        if {$query eq ""} { return "" }
        set says [InfoSays $stanza]
        set form {}
        set kind ""
        set kindSeen 0
        set features [lsort -unique [xsearch $query feature -gather @var]]
        # (wherever it stands: a feature, a form, a field, an identity)
        set ours [expr {[string first https://ns.another.im/ $query] >= 0}]
        foreach x [xsearch $query x -ns jabber:x:data] {
            set formType [xsearch $x field @var FORM_TYPE value -get body]
            if {$formType eq "http://jabber.org/protocol/muc#roominfo" && $form eq ""} {
                set form [::tacky::forms::parse $x]
            } elseif {$formType eq $NS_ROOM_KIND && !$kindSeen} {
                # A gateway's room says what it is there (a Telegram
                # channel, a group, ...): only its `kind` is kept (KindOf).
                set kindSeen 1
                set kind [string tolower [string trim \
                    [xsearch $x field @var kind value -get body]]]
                if {![regexp {^[a-z]{1,32}$} $kind]} { set kind "" }
            }
        }
        return [dict create fetched 1 \
            features $features name [dict get $says name] form $form kind $kind \
            conference [dict get $says conference] \
            ours $ours stream [$muc Stream]]
    }

    # The info dict a room's questions are answered from: the joined (or
    # joining) room's own once it has answered, else what a subscription
    # learnt, else the join's unanswered one.
    method InfoOf {roomJid} {
        if {[info exists Said($roomJid)]
                && [dict get $Said($roomJid) info fetched]} {
            return [dict get $Said($roomJid) info]
        }
        if {[$muc Follows $roomJid]} {
            return [$muc FollowedInfo $roomJid]
        }
        if {[info exists Said($roomJid)]} {
            return [dict get $Said($roomJid) info]
        }
        return [dict create fetched 0 features {} name "" form {}]
    }

    # XEP-0486: the room's disco#info names its avatar's hash in
    # muc#roominfo_avatarhash (empty for none), which the avatar module
    # weighs as it does a presence's vcard-temp:x:update: fetched when new
    # (and the room is shown), forgotten when gone. A room that does not
    # say is asked for its vCard when a 104 may have changed it.
    method CheckAvatar {roomJid form} {
        set recheck [dict getdef $Said($roomJid) avatarCheck 0]
        dict set Said($roomJid) avatarCheck 0
        set hashes {}
        set named 0
        if {$form ne ""} {
            foreach f [dict get $form fields] {
                if {[dict get $f var] eq "muc#roominfo_avatarhash"} {
                    set named 1
                    set hashes [dict get $f value]
                }
            }
        }
        if {$named} {
            set hash [string tolower [string trim [lindex $hashes 0]]]
            if {$hash ne "" && ![regexp {^[0-9a-f]{40}$} $hash]} return
            $client avatar OnVCardPresence $roomJid [j presence -from $roomJid {
                j x -ns vcard-temp:x:update {
                    j photo -body $hash
                }
            }]
        } elseif {$recheck} {
            $client avatar FetchVCard $roomJid 1
        }
    }

    # The values of the muc#roominfo field $var, or {} when absent.
    method RoomInfoField {form var} {
        if {$form eq ""} { return {} }
        foreach f [dict get $form fields] {
            if {[dict get $f var] eq $var} { return [dict get $f value] }
        }
        return {}
    }

    method RoomInfoOf {roomJid} {
        set info [$self InfoOf $roomJid]
        set f [dict get $info features]
        set form [dict get $info form]
        set occupants [lindex [$self RoomInfoField $form muc#roominfo_occupants] 0]
        if {![::tacky::xmpp::isint $occupants]} { set occupants "" }
        set out [dict create \
            jid $roomJid \
            fetched [dict get $info fetched] \
            name [dict get $info name] \
            description [lindex [$self RoomInfoField $form muc#roominfo_description] 0] \
            features $f \
            members_only [expr {"muc_membersonly" in $f}] \
            non_anonymous [expr {"muc_nonanonymous" in $f}] \
            moderated [expr {"muc_moderated" in $f}] \
            password_protected [expr {"muc_passwordprotected" in $f}] \
            persistent [expr {"muc_persistent" in $f}] \
            public [expr {"muc_public" in $f}] \
            occupant_id [expr {"urn:xmpp:occupant-id:0" in $f}] \
            moderation [expr {"urn:xmpp:message-moderate:1" in $f
                              || "urn:xmpp:message-moderate:0" in $f}] \
            archived [expr {"urn:xmpp:mam:2" in $f}] \
            hats [expr {"urn:xmpp:hats:0" in $f}] \
            hats_hash [lindex [$self RoomInfoField $form hats#hash] 0] \
            occupants $occupants \
            lang [lindex [$self RoomInfoField $form muc#roominfo_lang] 0] \
            contacts [$self RoomInfoField $form muc#roominfo_contactjid] \
            avatar_hash [lindex [$self RoomInfoField $form muc#roominfo_avatarhash] 0]]
        if {$form ne ""} { dict set out form $form }
        return $out
    }

    # Whether the room advertises $feature; 1 while its disco#info is not
    # in (the room itself refuses what it does not do).
    method MayHave {roomJid feature} {
        set roomJid [jid norm $roomJid]
        set info [$self InfoOf $roomJid]
        if {![dict get $info fetched]} { return 1 }
        expr {$feature in [dict get $info features]}
    }

    # The kept features of a room as stored: "" for a room never seen, "-"
    # for one seen with none of them.
    method KeptFeatures {roomJid} {
        if {[info exists KeptFeaturesOf($roomJid)]} { return $KeptFeaturesOf($roomJid) }
        set kept ""
        if {[catch {set kept [[$client store] module_get_text [$client account_id] \
                muc_features $roomJid]}]} {
            return ""
        }
        set KeptFeaturesOf($roomJid) $kept
        return $kept
    }

    method KeepFeatures {roomJid features} {
        set kept {}
        foreach f $RememberedFeatures {
            if {$f in $features} { lappend kept $f }
        }
        set value [if {[llength $kept]} {string cat $kept} else {string cat -}]
        if {[$self KeptFeatures $roomJid] eq $value} return
        if {![catch {[$client store] commit [list [::tacky::core::storage::op_module_put_text \
                [$client account_id] muc_features $roomJid $value]]}]} {
            set KeptFeaturesOf($roomJid) $value
        }
    }

    # What was kept of $roomJid goes: it answered as no room.
    method ForgetFeatures {roomJid} {
        if {[$self KeptFeatures $roomJid] eq ""} return
        if {![catch {[$client store] commit [list [::tacky::core::storage::op_module_delete \
                [$client account_id] muc_features $roomJid]]}]} {
            set KeptFeaturesOf($roomJid) ""
        }
    }

    # {known 0|1 live 0|1 members_only 0|1 non_anonymous 0|1
    #  occupant_id 0|1}: `live` when the room answered this connection,
    # `known` when it did or a past one did; with $kept 1, what a past one
    # said alone.
    method PrivacyOf {roomJid {kept 0}} {
        set roomJid [jid norm $roomJid]
        set info [$self InfoOf $roomJid]
        set live 0
        if {!$kept && [dict get $info fetched]} {
            set feats [dict get $info features]
            set live 1
            set known 1
        } else {
            set feats [$self KeptFeatures $roomJid]
            set known [expr {$feats ne ""}]
        }
        return [dict create \
            known $known live $live \
            members_only [expr {"muc_membersonly" in $feats}] \
            non_anonymous [expr {"muc_nonanonymous" in $feats}] \
            occupant_id [expr {"urn:xmpp:occupant-id:0" in $feats}]]
    }

    # Whether anything says what the room is, for the question whether its
    # lines are to be encrypted (omemo RoomUnheard, mux ModePending; since
    # 1.5.0-rc1): its disco#info of this connection, what it said before
    # (KeptFeatures; a restored or copied store has them too), or its
    # refusal to say while it has us. A room that has never said takes
    # nothing with content until it has; mux hears of the change (RoomHeard).
    #
    # The refusal: only the two conditions an entity answers that does not
    # do disco#info at all (feature-not-implemented, service-unavailable: an
    # old service, a transport's room), and only while we are in the room on
    # this stream, which shows that the room is there and serves us. Such a
    # room can tell nobody that it is private, so no client encrypts in it.
    # No other error is an answer: item-not-found and gone are what a room
    # hidden from those it does not know says, forbidden and the like a
    # room that will not tell us, and a timeout or our own server's word
    # for a service out of reach (remote-server-*) is silence.
    #
    # Nor does what it said before count while it may have changed
    # (Restating; since 1.5.0-rc2).
    method Heard {roomJid} {
        if {[catch {jid norm $roomJid} roomJid]} { return 1 }
        if {[$self Restating $roomJid]} { return 0 }
        if {[dict get [$self PrivacyOf $roomJid] known]} { return 1 }
        expr {[info exists Said($roomJid)] && [dict getdef $Said($roomJid) infoRefused 0]
            && [$muc Here $roomJid]}
    }

    # Whether the room said on this connection what it is, is not being asked
    # anew, and named nothing of https://ns.another.im/: an ordinary room, by
    # its own word. For who has nobody left to ask (`ask of mustSeal`,
    # `modeKnown` failed): 0 for anything not known, and never an error. What
    # it said on another stream does not count, nor what it says to one it has
    # not let in: a room may hide from outsiders what it is.
    method SaidOrdinary {roomJid} {
        if {[catch {jid norm $roomJid} roomJid] || [$self Restating $roomJid]
                || [$muc FollowedAsked $roomJid]
                || ([info exists Said($roomJid)]
                    && ([dict get $Said($roomJid) infoPending] || ![$muc Here $roomJid]))} { return 0 }
        set info [$self InfoOf $roomJid]
        expr {[dict get $info fetched] && ![dict getdef $info ours 1]
            && [dict getdef $info stream ""] eq [$muc Stream]}
    }

    # Whether the room is saying anew what it is: a configuration that may
    # make it private is on its way (SubmitOut) or was told (Changed), and
    # its disco#info after that is not in, or it was open when we were last
    # in it and the join's disco#info is out (RejoinAsks). LineGate's lines
    # wait for that, and everything else with content does as for a room
    # never heard: a correction, a reaction, a file's upload.
    method Restating {roomJid} {
        if {[info exists Changed($roomJid)]} { return 1 }
        expr {[info exists Said($roomJid)] && ([dict get $Said($roomJid) infoWait] == 2
            || [dict get $Said($roomJid) infoWait]
                && ([dict get $Said($roomJid) infoPending] || [dict get $Said($roomJid) submitOut]))}
    }

    # Whether that is for a join's first answer alone (infoWait 2): nothing
    # says that the room changed, so what waits is held for the one answer,
    # an error and iq's timeout too, asked once, and never fails for it
    # (omemo ModeWait).
    method RejoinAsks {roomJid} {
        if {[catch {jid norm $roomJid} roomJid] || [info exists Changed($roomJid)]} { return 0 }
        expr {[info exists Said($roomJid)] && [dict get $Said($roomJid) infoWait] == 2
            && ![dict get $Said($roomJid) submitOut]}
    }

    # The room's disco#info came back as an error: kept when it is one of
    # the two that say "nothing to tell" (Heard).
    method NoteInfoRefused {roomJid stanza} {
        if {![info exists Said($roomJid)] || [$muc MarkedHidden $roomJid]} return
        # Only one given while the room has us on this stream: before the
        # join it may be our own server's word for a service not there.
        set refused [expr {[xsearch $stanza -get @type] eq "error"
            && [dict get [stanza_error $stanza] condition] in {feature-not-implemented service-unavailable}
            && [$muc Here $roomJid]}]
        if {$refused eq [dict getdef $Said($roomJid) infoRefused 0]} return
        dict set Said($roomJid) infoRefused $refused
        $self TellHeard $roomJid
    }

    # A disco#info answer of a room that somebody else here asked (mux's
    # own questions, an invitation's vetting), for a room this module has
    # no join or subscription of: what it says it is is kept as a join's
    # answer is, so the room is heard (Heard) and its lines are judged by
    # it. Only a conference's answer; an error says nothing here.
    method LearnFeatures {roomJid stanza} {
        if {[catch {jid norm [jid bare $roomJid]} roomJid] || [$muc MembersHome $roomJid] ne ""
                || [$muc MarkedHidden $roomJid]} return
        set info [$self ParseRoomInfo $roomJid $stanza]
        if {$info eq "" || ![dict get $info conference]} return
        set was [$self RoomReasons $roomJid 1]
        $self KeepFeatures $roomJid [dict get $info features]
        set reasons [$self RoomReasons $roomJid]
        if {$reasons ne $was} {
            $client bus publish muc:<PrivacyChanged> -jid $roomJid -was $was -reasons $reasons
        }
        if {$was eq "unknown"} { $self TellHeard $roomJid }
    }

    # The room is asked what it is once more, whatever became of the last
    # question (omemo ReAsk: something waits to hear, and an answer may
    # have been lost): a room we are in or joining its disco#info again,
    # one followed alone the same, any other as AskRoom asks it.
    method AskInfoAgain {roomJid} {
        if {[catch {jid norm [jid bare $roomJid]} roomJid] || $roomJid eq ""
                || [catch {$client conn connected_since} since] || $since == 0
                || [$muc MarkedHidden $roomJid] || [$self Heard $roomJid]
                || [$self RejoinAsks $roomJid]} return
        if {[info exists Said($roomJid)]} {
            dict set Said($roomJid) infoPending 0
            $self FetchRoomInfo $roomJid
        } elseif {[$muc Follows $roomJid]} {
            $muc FollowedAnew $roomJid
        } else {
            $muc AskRoom $roomJid
        }
    }

    # What is known of the room for Heard may have changed.
    method TellHeard {roomJid} {
        if {[$self Heard $roomJid]} { $muc RoomAnswered $roomJid }
        $client bus publish muc:<Heard> -jid $roomJid
    }

    # Why the room's readers are not known, as a list of words ({} when
    # they are): unknown (the room has never said what it is),
    # not_members_only, anonymous. With $kept 1, by what it said before
    # this connection.
    method RoomReasons {roomJid {kept 0}} {
        set info [$self PrivacyOf $roomJid $kept]
        if {![dict get $info known]} { return {unknown} }
        set out {}
        if {![dict get $info members_only]} { lappend out not_members_only }
        if {![dict get $info non_anonymous]} { lappend out anonymous }
        return $out
    }

    # Whether the room vouches for XEP-0421 occupant ids: its disco#info
    # has answered and advertises urn:xmpp:occupant-id:0, so it stamps
    # every occupant's stanza and strips any the occupant put there itself.
    # Anywhere else -- a room without the feature, or one whose disco#info
    # has not answered -- an <occupant-id/> is the sender's own word, and
    # taking it would let one occupant pass for another (an edit, a
    # reaction, our own message); XEP-0421 §7 says it MUST be ignored. From
    # An id on our own self-presence does not stand in for the answer
    # while it is out.
    # The answer is asked before the join presence (`join`), so it is in
    # before the join's history on every server we know; one lost to an
    # error or a timeout is asked again (RoomInfoRetry), and what came
    # before it is read by nick.
    method TrustsOccupantId {roomJid} {
        set roomJid [jid norm $roomJid]
        if {![info exists Said($roomJid)] && ![$muc Follows $roomJid]} { return 0 }
        set info [$self InfoOf $roomJid]
        expr {[dict get $info fetched]
              && "urn:xmpp:occupant-id:0" in [dict get $info features]}
    }

    # Whether what the room vouches for is not known yet and its answer is
    # on the way: its disco#info, asked by a join or for a subscription
    # (SubRoom), has not answered on this stream. Until then
    # TrustsOccupantId is 0 for a room that may well vouch (issue #102:
    # a correction read then went by its nick, or by nothing).
    method InfoAwaited {roomJid} {
        set roomJid [jid norm $roomJid]
        if {[dict get [$self InfoOf $roomJid] fetched]} { return 0 }
        expr {([info exists Said($roomJid)] && [dict get $Said($roomJid) infoPending])
              || [$muc FollowedAsked $roomJid]}
    }

    # Whether the room shows every occupant's real JID to every occupant:
    # its disco#info has answered and lists muc_nonanonymous. A semi-
    # anonymous room (the servers' default) shows them to moderators
    # alone, and what a moderator sees there is not ours to repeat to the
    # room (a mention's jid); a room that has not answered counts as one.
    method ShowsRealJids {roomJid} {
        set roomJid [jid norm $roomJid]
        if {![info exists Said($roomJid)] && ![$muc Follows $roomJid]} { return 0 }
        set info [$self InfoOf $roomJid]
        expr {[dict get $info fetched]
              && "muc_nonanonymous" in [dict get $info features]}
    }

    # The room's disco#info as a MucRoomInfo: what it is (members-only,
    # non-anonymous, moderated, ...) and what it does. `fetched` is 0 until
    # the room has answered, and then every other field is from its answer.
    tackymethod room_info {args} {
        $self RoomInfoOf [jid norm [dict get $args -jid]]
    }

    # A configuration change the room told with status codes (XEP-0045
    # 10.2.1): told as <ConfigChanged>. 104 (a configuration change) and
    # 170-174 (logging, anonymity) change what the room is, so a joined one
    # is asked again; 104 may be a new avatar (XEP-0486): the answer's
    # muc#roominfo_avatarhash says, or the vCard does. A subscribed room's
    # disco#info is asked again on its next event.
    method ConfigChanged {roomJid codes} {
        if {[llength $codes] == 0} return
        set refetch 0
        foreach c $codes {
            if {$c == 104 || ($c >= 170 && $c <= 174)} { set refetch 1 }
        }
        if {$refetch && [$muc Follows $roomJid]} {
            # One followed alone, open until now, waits as a joined one does
            # (below; since 1.5-rc3).
            if {![info exists Said($roomJid)]} { $self NoteChanged $roomJid }
            $muc FollowedAnew $roomJid
        }
        if {$refetch && [info exists Said($roomJid)]} {
            if {104 in $codes} {
                dict set Said($roomJid) locked 0
                dict set Said($roomJid) avatarCheck 1
            }
            # An open room may be a private one now: a line waits for what
            # it says of itself (LineGate; since 1.5.0-rc2), one the host
            # writes on the event too.
            if {[llength [$self RoomReasons $roomJid]]} { dict set Said($roomJid) infoWait 1 }
            $self NoteChanged $roomJid
            $self FetchRoomInfo $roomJid
        }
        $muc emit muc <ConfigChanged> -jid $roomJid -codes $codes
    }

    # The service made the room for us (201): locked until configured.
    method RoomLocked {roomJid locked} { dict set Said($roomJid) locked $locked }

    # The first submit of the owner's form of a room we made (201) decides
    # what the room is, on a MUX service whether its lobby is encrypted
    # (mux-0 4.3): the lines written from here on wait for the answer and
    # the disco#info after it (LineGate). One sent before the 201 was read
    # counts too: the service takes them in order. A later submit counts
    # when its FORM makes the room a private one (MakesPrivate): a line
    # written then went out in the clear by what the room was before (since
    # 1.5.0-rc2).
    method SubmitOut {roomJid {form ""}} {
        if {![info exists Said($roomJid)] || [$muc MarkedHidden $roomJid]
                || ([$muc Has $roomJid] && ![dict get $Said($roomJid) locked]
                    && ![$self MakesPrivate $roomJid $form])} return
        dict set Said($roomJid) submitPrivate [$self MakesPrivate $roomJid $form]
        dict set Said($roomJid) submitOut 1
        dict set Said($roomJid) infoWait 1
    }

    # Whether the owner's FORM makes the room members-only with its
    # addresses shown, which it is not by what it says now. A field the form
    # does not name stays as the room has it.
    method MakesPrivate {roomJid form} {
        set was [$self PrivacyOf $roomJid]
        set members [dict get $was members_only]
        set shown [dict get $was non_anonymous]
        if {$members && $shown} { return 0 }
        foreach f [dict getdef $form fields {}] {
            set v [dict getdef $f value ""]
            switch -- [dict getdef $f var ""] {
                muc#roomconfig_membersonly { set members [expr {[lindex $v 0] in {1 true}}] }
                muc#roomconfig_whois { set shown [expr {[lindex $v 0] eq "anyone"}] }
            }
        }
        expr {$members && $shown}
    }

    # A configuration or an instant creation went through: what the room
    # is has changed (or, for a room just created, can now be asked).
    # A room left and joined again since the submit is another one: its own
    # submit is what its lines wait for, and stays out.
    method OnOwnerResult {roomJid before command onerror stanza} {
        set same [expr {[info exists Said($roomJid)] && [$muc SerialIs $roomJid $before]}]
        set ok [expr {[xsearch $stanza -get @type] ne "error"}]
        if {$same} {
            dict set Said($roomJid) submitOut 0
            if {$ok} { dict set Said($roomJid) locked 0 }
            if {$ok && [dict getdef $Said($roomJid) submitPrivate 0]} { $self NoteChanged $roomJid }
            dict set Said($roomJid) submitPrivate 0
        }
        if {$ok} {
            $self FetchRoomInfo $roomJid
        } elseif {$same && ![dict get $Said($roomJid) infoPending]} {
            $self InfoSettled $roomJid [$muc SerialOf $roomJid]
        }
        $muc OnActionResult $command $onerror $stanza
    }

    # The configuration cancelled. Of a room we made and never configured
    # that is its end (XEP-0045 10.1.3), and a service that says nothing
    # more is asked whether we are still in it (XEP-0410).
    method OnCancelResult {roomJid command onerror stanza} {
        if {[xsearch $stanza -get @type] ne "error" && [$muc Has $roomJid] && [dict get $Said($roomJid) locked]
                && ![$muc Leaving $roomJid]} {
            $muc SelfPing $roomJid
        }
        $muc OnActionResult $command $onerror $stanza
    }

    # Whether the room advertises XEP-0317 hats (its disco#info answered).
    method HasHats {roomJid} {
        set info [$self InfoOf [jid norm $roomJid]]
        expr {[dict get $info fetched] && "urn:xmpp:hats:0" in [dict get $info features]}
    }

    # -- XEP-0503 a room's space (since 1.2.0) ------------------------------
    #
    # A room's disco#info may name the space it is in (spaces.tcl's parent:
    # a urn:xmpp:spaces:0 form's `parent`, or muc#roomconfig_pubsub, as the
    # node's xmpp: URI). Kept in the account's store (module state
    # muc_space), so the chat list's row carries it (ChatEntry.space, as
    # SERVICE/NODE) across restarts; a change is told on the bus as
    # muc:<Space> -jid ROOM.
    #   $client muc SpaceOf $room   -> the space's JID, "" for none

    method LearnSpace {roomJid stanza} {
        set p [::tacky::spaces::parent $stanza]
        set space [if {$p ne ""} {
            ::tacky::spaces::wire_jid [jid norm [dict get $p service]] [dict get $p node]
        }]
        if {$space eq [$self SpaceOf $roomJid]} return
        set SpaceOfRoom($roomJid) $space
        catch {
            set acct [$client account_id]
            [$client store] commit [list [expr {$space eq ""
                ? [::tacky::core::storage::op_module_delete $acct muc_space [list $roomJid]]
                : [::tacky::core::storage::op_module_put_text $acct muc_space [list $roomJid] $space]}]]
        }
        $client bus publish muc:<Space> -jid $roomJid
    }

    method SpaceOf {roomJid} {
        set roomJid [jid norm $roomJid]
        if {[info exists SpaceOfRoom($roomJid)]} { return $SpaceOfRoom($roomJid) }
        set v ""
        catch {set v [[$client store] module_get_text [$client account_id] muc_space [list $roomJid]]}
        set SpaceOfRoom($roomJid) $v
        return $v
    }

    # -- a gateway room's kind (https://ns.another.im/room/1, since 1.2.0) --------
    #
    # A gateway's room may say what it is on the other network in a second
    # XEP-0128 form on its disco#info, FORM_TYPE https://ns.another.im/room/1 (a
    # Telegram gateway's: `kind` group, supergroup, forum, channel or
    # gigagroup, and more fields nothing here reads). Only `kind` is kept
    # (ParseRoomInfo), in the account's store (module state muc_kind), so
    # the chat list's row says `channel` (kind channel: a broadcast
    # channel) across restarts, before the room answers again; an answer
    # without the form forgets it. A change is told on the bus as
    # muc:<Kind> -jid ROOM.
    #   $client muc KindOf $room   -> the kind, "" for none

    method LearnKind {roomJid info} {
        set roomJid [jid norm $roomJid]
        set kind [dict getdef $info kind ""]
        if {$kind eq [$self KindOf $roomJid]} return
        set KindOfRoom($roomJid) $kind
        catch {
            set acct [$client account_id]
            [$client store] commit [list [expr {$kind eq ""
                ? [::tacky::core::storage::op_module_delete $acct muc_kind [list $roomJid]]
                : [::tacky::core::storage::op_module_put_text $acct muc_kind [list $roomJid] $kind]}]]
        }
        $client bus publish muc:<Kind> -jid $roomJid
    }

    method KindOf {roomJid} {
        set roomJid [jid norm $roomJid]
        if {[info exists KindOfRoom($roomJid)]} { return $KindOfRoom($roomJid) }
        set v ""
        catch {set v [[$client store] module_get_text [$client account_id] muc_kind [list $roomJid]]}
        set KindOfRoom($roomJid) $v
        return $v
    }

    # -- a room's own name (its disco#info identity) ---------------------
    #
    # A bookmark may carry no name (one `accept_invite` or a host's
    # `bookmarks join` wrote, or another client's); the chat list then
    # names the room by the name its disco#info identity gives. The name is
    # kept in the account's store (module state muc_name), so the row is
    # named across restarts before the room answers again; an answer
    # naming none forgets it. A change is told on the bus as muc:<Name>
    # -jid ROOM.
    #   $client muc NameOf $room   -> the name, "" for none

    method LearnName {roomJid info} {
        set roomJid [jid norm $roomJid]
        set name [dict getdef $info name ""]
        if {$name eq [$self NameOf $roomJid]} return
        set NameOfRoom($roomJid) $name
        catch {
            set acct [$client account_id]
            [$client store] commit [list [expr {$name eq ""
                ? [::tacky::core::storage::op_module_delete $acct muc_name [list $roomJid]]
                : [::tacky::core::storage::op_module_put_text $acct muc_name [list $roomJid] $name]}]]
        }
        $client bus publish muc:<Name> -jid $roomJid
    }

    method NameOf {roomJid} {
        set roomJid [jid norm $roomJid]
        if {[info exists NameOfRoom($roomJid)]} { return $NameOfRoom($roomJid) }
        set v ""
        catch {set v [[$client store] module_get_text [$client account_id] muc_name [list $roomJid]]}
        set NameOfRoom($roomJid) $v
        return $v
    }
}

namespace eval ::tacky_muc_roominfo { namespace path [list ::tacky_muc {*}[namespace path]] }
