if 0 {
    tacky_muc_absentees - who belongs to a room and is not in it: the room
    module's part `absentees`.

    A roster of a room (Absent) has its members and subscribers as the lists
    said, those seen in it, and what they were called; it is asked once a
    stream (PeopleFetch) and kept, at most once in AbsentSaveMs and at once
    when the stream goes. Where the room hides real JIDs from us none stays
    in it (AbsentHideJids).

    One who leaves stays listed for LeaveGraceMs (NoteLeave), and who was in
    a room that lost us for StaleMs (SnapshotTake), so a blink of theirs or
    ours moves nobody in the host's list.

    The face:
      AbsentOf ROOM                  the roster: key -> entry
      AbsentKey, AbsentLink, AbsentLinkAll, AbsentSelfRenamed   who is who in it
      AbsentFrom ROOM ENTRY          an entry as a person
      AbsentPut, AbsentSave, AbsentFlush, AbsentExpire, ForgetPeople
      PeopleFetchSoon ROOM, AskAbsentAgain ?ROOM?   the lists asked
      ListsKnown, RecentSenders      whether they say who belongs; who wrote
      NoteLeave, LeaveBack, LeavesOf, LeavesDrop    a leave in its grace
      SnapshotTake, SnapshotOf, SnapshotDrop        a lost stay's occupants
      AbsentAffiliation, OnSubscriberChanged, HatGone   one entry changed

    In the store: module state muc_people, a room's roster.
}

tacky::type tacky_muc_absentees {
    option -client -readonly yes
    option -muc -readonly yes

    variable client
    variable muc

    # The absent (`people`, "The absent"): roomJid -> the roster; roomJid
    # -> 1 once its lists were asked this session; roomJid -> the `after`
    # of its save. Leaving: roomJid -> nick -> {occ timer}, a leave in its
    # grace (NoteLeave). Snapshot: roomJid -> {occupants timer}, a lost
    # stay's occupants (SnapshotTake).
    variable Absent -array {}
    variable AbsentAsked -array {}
    variable AbsentSaveDue -array {}
    # roomJid -> when (ms) its roster was last written, and how far apart two
    # writes of it are, each being the whole roster.
    variable AbsentSavedAt -array {}
    typevariable AbsentSaveMs 1000
    variable PeopleFetchDue -array {}
    variable Leaving -array {}
    # roomJid -> j:REALJID or o:OCCUPANTID -> {nick 1 ..}: whose leaves those
    # are, so that who is back is looked up, not searched for (LeaveBack).
    variable LeavingBy -array {}
    variable Snapshot -array {}
    variable LeaveGraceMs 5000
    variable StaleMs 60000
    typevariable SendersRows 2000
    typevariable SendersMax 200
    typevariable AbsentNickDays 30
    # The rows' {nick occupantId} pairs, kept per room until a row is
    # stored in its chat or it is cleared (OnStoreInserted), so a `people` call in an open
    # room does not scan SendersRows rows each time.
    variable SendersCache -array {}

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set muc $options(-muc)
    }

    destructor {
        $self AbsentFlush
        foreach r [array names PeopleFetchDue] { tacky::clock after cancel $PeopleFetchDue($r) }
        foreach r [array names Leaving] { $self LeavesDrop $r }
        foreach r [array names Snapshot] { tacky::clock after cancel [dict get $Snapshot($r) timer] }
    }

    # -- The absent (since 1.2.24) -----------------------------------------
    #
    # Who belongs to a room without being in it now, kept per room in
    # memory and in the account's store (module state muc_people, by room
    # JID), so `people` lists them across a reconnect and a restart:
    # roomJid -> dict key -> {jid nick occupant_id affiliation subscribed
    # hats seen left}, the key as a person's (AbsentEntryKey), `left` when
    # they were last seen leaving (0: never seen here). Learnt from
    #   the affiliation lists, asked once a session where the room lets us
    #       read them (XEP-0045 9.5, 10.5, 10.8: an owner or admin, or a
    #       member of a non-anonymous room; ejabberd refuses anyone else),
    #       for a room whose readers are not known already (a private room's
    #       members are MemberList's);
    #   its MUC/Sub subscribers (urn:xmpp:mucsub:0), asked once a session
    #       where we are subscribed or moderate (ejabberd shows the list to
    #       both, real JIDs only to a moderator or in a non-anonymous room),
    #       kept current by the room's subscribers node (OnSubscriberChanged);
    #   members seen leaving: their nick, occupant id and hats as last shown.
    # An entry with neither an affiliation nor a subscription is dropped.
    # Nothing here is a real JID the room did not give us, nor one it no
    # longer shows us: in a room that is not non-anonymous, once we are no
    # moderator, admin or owner there (or it refuses us its lists), the
    # entries lose their JIDs (AbsentHideJids). A destroyed room's, and a
    # room's whose bookmark goes with it left, are dropped (ForgetPeople).

    method AbsentOf {roomJid} {
        if {![info exists Absent($roomJid)]} {
            set Absent($roomJid) [dict create]
            set text ""
            catch {set text [[$client store] module_get_text [$client account_id] \
                muc_people $roomJid]}
            if {$text ne "" && ![catch {dict size $text}]} {
                # One stored before `seen` was kept is seen now.
                set now [tacky::clock seconds]
                dict for {k e} $text {
                    if {[catch {
                        set e [dict merge [list jid "" nick "" occupant_id "" affiliation none \
                            subscribed 0 hats {} seen $now left 0] $e]
                    }]} continue
                    dict set Absent($roomJid) $k $e
                }
            }
            $self AbsentExpire $roomJid
        }
        return $Absent($roomJid)
    }

    # Someone known by nick alone (no real JID, no occupant id: a
    # semi-anonymous room without XEP-0421, seen leaving or named by a
    # list) and not seen for AbsentNickDays is dropped: nothing else ever
    # tells us that nick is no longer anyone's, and each nick a leaver
    # once used would stay for good. 1 when one went.
    method AbsentExpire {roomJid} {
        if {![info exists Absent($roomJid)]} { return 0 }
        set cut [expr {[tacky::clock seconds] - $AbsentNickDays * 86400}]
        set out [dict filter $Absent($roomJid) script {k e} {
            expr {[dict get $e jid] ne "" || [dict get $e occupant_id] ne ""
                || [dict getdef $e seen 0] >= $cut}
        }]
        if {[dict size $out] == [dict size $Absent($roomJid)]} { return 0 }
        set Absent($roomJid) $out
        $self AbsentSave $roomJid
        return 1
    }

    proc AbsentEntryKey {e} {
        set real [dict get $e jid]
        set occId [dict get $e occupant_id]
        if {$real ne ""} {
            string cat $real
        } elseif {$occId ne ""} {
            string cat "occ:$occId"
        } else {
            string cat "nick:[dict get $e nick]"
        }
    }

    # A MUC/Sub subscriber the room names by nick alone (a room that does
    # not show us real JIDs) and an occupant under that nick are one
    # person: ejabberd lets no one else take a subscriber's nick, nor a
    # subscriber take an occupant's (mod_muc_room nick_collision). The
    # subscription keeps its own nick when the occupant changes theirs
    # (issue 74), so the entry is given the occupant id the room vouches
    # for ($occId): `people` then knows them by it under their new nick,
    # rather than listing the old one beside them as someone absent. An
    # entry already under that id takes the subscription, under the
    # subscription's nick, which the room's next subscriber list names.
    # 1 when the roster changed.
    method AbsentLink {roomJid nick occId} {
        if {$nick eq "" || $occId eq ""} { return 0 }
        set roster [$self AbsentOf $roomJid]
        set kn ""
        dict for {k e} $roster {
            if {[dict get $e jid] eq "" && [dict get $e occupant_id] eq ""
                    && [dict get $e nick] eq $nick && [dict get $e subscribed]} {
                set kn $k
                break
            }
        }
        if {$kn eq ""} { return 0 }
        set e [dict get $roster $kn]
        dict set e occupant_id $occId
        set ko [AbsentEntryKey $e]
        set Absent($roomJid) {}
        dict unset roster $kn
        if {[dict exists $roster $ko]} {
            set o [dict get $roster $ko]
            dict set o nick $nick
            dict set o subscribed 1
            set lv {none 0 member 1 admin 2 owner 3}
            if {[dict getdef $lv [dict get $e affiliation] 0]
                    > [dict getdef $lv [dict get $o affiliation] 0]} {
                dict set o affiliation [dict get $e affiliation]
            }
            set e $o
        }
        dict set roster $ko $e
        set Absent($roomJid) $roster
        $self AbsentSave $roomJid
        return 1
    }

    # Our own nick in $roomJid went from $old to $new (303 with 110): a
    # MUC/Sub subscriber the room names by nick alone under $old is our
    # subscription (ejabberd lets no one else hold a subscriber's nick),
    # which mucsub's FollowNick moves to $new. Left under $old, `people`
    # listed it as someone absent beside us (the own-rename half of issue
    # 74, interop#88 bug 3): the entry takes $new, which `people` knows
    # for ours, and the room's next subscriber list finds it by that nick.
    # In a room that shows us real JIDs the entry has ours and nothing
    # moves. 1 when the roster changed.
    method AbsentSelfRenamed {roomJid old new} {
        if {$old eq "" || $new eq "" || $old eq $new} { return 0 }
        set roster [$self AbsentOf $roomJid]
        set ko ""
        dict for {k e} $roster {
            if {[dict get $e jid] eq "" && [dict get $e occupant_id] eq ""
                    && [dict get $e nick] eq $old && [dict get $e subscribed]} {
                set ko $k
                break
            }
        }
        if {$ko eq ""} { return 0 }
        set e [dict get $roster $ko]
        set Absent($roomJid) {}
        dict unset roster $ko
        dict set e nick $new
        set kn [AbsentEntryKey $e]
        # An entry under the new nick already (the room told the moved
        # subscription first) stands; the old one goes.
        if {![dict exists $roster $kn]} { dict set roster $kn $e }
        set Absent($roomJid) $roster
        $self AbsentSave $roomJid
        return 1
    }

    # AbsentLink for each of $present (`people`'s rows) the room shows by
    # nick and occupant id alone; 1 when the roster changed.
    method AbsentLinkAll {roomJid present} {
        set nicks [dict create]
        dict for {k e} [$self AbsentOf $roomJid] {
            if {[dict get $e jid] eq "" && [dict get $e occupant_id] eq ""
                    && [dict get $e subscribed]} {
                dict set nicks [dict get $e nick] 1
            }
        }
        if {![dict size $nicks]} { return 0 }
        set changed 0
        foreach p $present {
            set occId [dict getdef $p occupant_id ""]
            if {[dict get $p jid] ne "" || $occId eq ""
                    || ![dict exists $nicks [dict get $p nick]]} continue
            if {[$self AbsentLink $roomJid [dict get $p nick] $occId]} { set changed 1 }
        }
        return $changed
    }

    # The key of the roster entry for $real, else $occId, else (an entry
    # with no JID) $nick; "" when none.
    method AbsentKey {roster real occId nick} {
        if {$real ne "" && [dict exists $roster $real]} { return $real }
        if {$occId ne ""} {
            dict for {k e} $roster {
                if {[dict get $e occupant_id] eq $occId
                        && ($real eq "" || [dict get $e jid] in [list "" $real])} { return $k }
            }
        }
        if {$real eq "" && $nick ne ""} {
            dict for {k e} $roster {
                if {[dict get $e jid] eq "" && [dict get $e nick] eq $nick} { return $k }
            }
        }
        return ""
    }

    # Merge $fields (any of jid nick occupant_id affiliation subscribed
    # hats; "" leaves a text field as it was) into $roomJid's entry for the
    # person they name, making one if $make. 1 when the roster changed.
    method AbsentPut {roomJid fields {make 1}} {
        set roster [$self AbsentOf $roomJid]
        set real [dict getdef $fields jid ""]
        set occId [dict getdef $fields occupant_id ""]
        set nick [dict getdef $fields nick ""]
        set k [$self AbsentKey $roster $real $occId $nick]
        if {$k eq ""} {
            if {!$make || ($real eq "" && $occId eq "" && $nick eq "")} { return 0 }
            if {[dict size $roster] >= $::tacky_muc::AbsentMax} { return 0 }
            set e [dict create jid "" nick "" occupant_id "" affiliation none \
                subscribed 0 hats {} seen 0 left 0]
        } else {
            set e [dict get $roster $k]
        }
        # The roster changes in place, Absent's own reference let go
        # until it is put back below: with two, each leave copied it whole.
        # An error in between (a field that is not what it should be) puts
        # the roster back as it was, its entry included, rather than
        # leaving it empty for the next AbsentWrite to store.
        set Absent($roomJid) {}
        set was $e
        try {
            if {$k ne ""} { dict unset roster $k }
            # Seen now (AbsentExpire); a move of `seen` alone is no change, and
            # is written at most once a day.
            set seenWas [dict getdef $e seen 0]
            set now [tacky::clock seconds]
            dict set e seen $now
            foreach f {jid nick occupant_id} {
                if {[dict getdef $fields $f ""] ne ""} { dict set e $f [dict get $fields $f] }
            }
            foreach f {affiliation subscribed hats left} {
                if {[dict exists $fields $f]} { dict set e $f [dict get $fields $f] }
            }
            if {[dict get $e affiliation] ni {owner admin member}} { dict set e affiliation none }
            if {[dict get $e affiliation] ne "none" || [dict get $e subscribed]} {
                dict set roster [AbsentEntryKey $e] $e
            }
        } on error {msg opts} {
            if {$k ne ""} { dict set roster $k $was }
            set Absent($roomJid) $roster
            return -options $opts $msg
        }
        set Absent($roomJid) $roster
        set changed [expr {$k eq "" ? [dict exists $roster [AbsentEntryKey $e]]
            : [dict remove $e seen] ne [dict remove $was seen]
              || ![dict exists $roster [AbsentEntryKey $e]] || $k ne [AbsentEntryKey $e]}]
        if {$changed || $now - $seenWas >= 86400} { $self AbsentSave $roomJid }
        return $changed
    }

    # The roster written to the store once the turn is over, but no sooner
    # than AbsentSaveMs after its last write: a crowd that goes one by one is
    # not a write each. With $now 1 as soon as the turn is over all the same:
    # what must not stay in the store (AbsentHideJids).
    method AbsentSave {roomJid {now 0}} {
        if {[info exists AbsentSaveDue($roomJid)]} {
            if {!$now} return
            tacky::clock after cancel $AbsentSaveDue($roomJid)
        }
        set wait 0
        if {!$now && [info exists AbsentSavedAt($roomJid)]} {
            set wait [expr {$AbsentSavedAt($roomJid) + $AbsentSaveMs - [tacky::clock milliseconds]}]
        }
        # (longer than that: the clock was set back)
        if {$wait <= 0 || $wait > $AbsentSaveMs} { set wait idle }
        set AbsentSaveDue($roomJid) [tacky::clock after $wait [mymethod AbsentWrite $roomJid]]
    }

    # What is due is written now: the stream or the client ends.
    method AbsentFlush {} {
        foreach roomJid [array names AbsentSaveDue] {
            tacky::clock after cancel $AbsentSaveDue($roomJid)
            $self AbsentWrite $roomJid
        }
    }

    method AbsentWrite {roomJid} {
        unset -nocomplain AbsentSaveDue($roomJid)
        if {![info exists Absent($roomJid)]} return
        set AbsentSavedAt($roomJid) [tacky::clock milliseconds]
        catch {[$client store] commit [list [::tacky::core::storage::op_module_put_text \
            [$client account_id] muc_people $roomJid $Absent($roomJid)]]}
    }

    # The room is gone for us (destroyed, or its bookmark removed with the
    # room left: bookmarks remove): its people go from memory and the
    # store.
    method ForgetPeople {roomJid} {
        set roomJid [jid norm $roomJid]
        if {[info exists AbsentSaveDue($roomJid)]} {
            tacky::clock after cancel $AbsentSaveDue($roomJid)
            unset AbsentSaveDue($roomJid)
        }
        unset -nocomplain Absent($roomJid) AbsentAsked($roomJid) SendersCache($roomJid) \
            AbsentSavedAt($roomJid)
        catch {[$client store] commit [list [::tacky::core::storage::op_module_delete \
            [$client account_id] muc_people $roomJid]]}
    }

    # Whether the room shows us its occupants' real JIDs now: 1 in a
    # non-anonymous room or as its moderator, admin or owner, 0 where it
    # does not, "" when we cannot tell (not in it, its disco#info not
    # read).
    method SeesRealJids {roomJid} {
        if {![$muc Has $roomJid]} { return "" }
        set info [$muc InfoOf $roomJid]
        if {![dict get $info fetched]} { return "" }
        if {"muc_nonanonymous" in [dict get $info features]} { return 1 }
        expr {[$muc MyOccupantField $roomJid role] eq "moderator"
            || [$muc MyOccupantField $roomJid affiliation] in {owner admin}}
    }

    # In a room that no longer shows us real JIDs (we lost moderator,
    # admin or owner, or it refused us its lists), the real JIDs learnt
    # while it did go from its people: each entry keeps its nick
    # and occupant id, and one with neither goes.
    method AbsentHideJids {roomJid} {
        set roster [$self AbsentOf $roomJid]
        set out [dict create]
        set changed 0
        dict for {k e} $roster {
            if {[dict get $e jid] ne ""} {
                set changed 1
                dict set e jid ""
                if {[dict get $e nick] eq "" && [dict get $e occupant_id] eq ""} continue
            }
            set nk [AbsentEntryKey $e]
            if {[dict exists $out $nk]} continue
            dict set out $nk $e
        }
        if {!$changed} { return 0 }
        set Absent($roomJid) $out
        $self AbsentSave $roomJid 1
        return 1
    }

    # {ourBareJid ourNick ourOccupantId} in $roomJid.
    method Myself {roomJid} {
        set me [jid norm [jid bare [$client cget -jid]]]
        list $me [$muc OurNickIn $roomJid] [$muc OurIdIn $roomJid]
    }

    # What makes a present person one person: j:$real, o:$occupantId (a room
    # vouching for ids), "" for a bare nick.
    method PersonIdentity {p trusts} {
        if {[dict get $p jid] ne ""} { return j:[dict get $p jid] }
        if {$trusts && [dict getdef $p occupant_id ""] ne ""} { return o:[dict get $p occupant_id] }
        return ""
    }

    # Whether any list of the room's people was read: a private room's
    # members, or an affiliation or subscription in the roster.
    method ListsKnown {roomJid roster m} {
        if {[dict get $m list] in {complete partial}} { return 1 }
        dict for {k e} $roster {
            if {[dict get $e affiliation] ne "none" || [dict get $e subscribed]} { return 1 }
        }
        return 0
    }

    # An absent person from a roster (or member, or sender) entry.
    method AbsentFrom {roomJid e} {
        set real [dict get $e jid]
        set p [dict create nick [dict get $e nick] jid $real role none \
            affiliation [dict get $e affiliation] show "" status "" \
            occupant_id [dict get $e occupant_id] caps [$muc AbsentCaps $roomJid $e] \
            key [AbsentEntryKey $e] occupant "" present 0 self 0 group absent \
            subscribed [expr {[dict getdef $e subscribed 0] ? 1 : 0}]]
        if {[llength [dict getdef $e hats {}]]} { dict set p hats [dict get $e hats] }
        if {[dict getdef $e sender 0]} { dict set p sender 1 }
        if {[dict getdef $e left 0] > 0} { dict set p left [dict get $e left] }
        dict set p name [$self AbsentName $real [dict get $e nick]]
        return [$muc WithPersonFields $roomJid $real $p]
    }

    # What to call someone absent: the roster's name for their real JID,
    # else the
    # nick the room knows them by (a list, the subscribers, their last stay
    # or their messages), else the nick they publish or carried (XEP-0172,
    # nick Name), else their cached vCard's full name or nickname; "" when
    # none, for the host to show the address. Nothing is asked of the
    # network for it.
    method AbsentName {real nick} {
        if {$real ne ""} {
            set n ""
            catch {set n [$client roster nameOf $real]}
            if {$n ne ""} { return $n }
        }
        if {$nick ne ""} { return $nick }
        if {$real eq ""} { return "" }
        set n ""
        catch {set n [$client nick Name $real]}
        if {$n ne ""} { return $n }
        if {![catch {$client vcard Fields $real} card]} {
            foreach f {fn nickname} {
                set n [string trim [dict getdef $card $f ""]]
                if {$n ne ""} { return $n }
            }
        }
        return ""
    }

    method OnStoreInserted {args} {
        set chat [dict getdef $args -jid ""]
        if {![string match {*\?join} $chat]} return
        unset -nocomplain SendersCache([string range $chat 0 end-5])
    }

    # The room's recent senders in the local archive, newest first, as
    # entries: {jid nick occupant_id affiliation none subscribed 0 sender 1}
    # -- the nick they wrote under, the occupant id where the row has one
    # (people keeps it only where the room vouches) and the real JID the
    # room once vouched that id for. The last SendersRows rows are read, at
    # most SendersMax senders; our own rows are not.
    method RecentSenders {roomJid} {
        if {![info exists SendersCache($roomJid)]} {
            set SendersCache($roomJid) [$self SendersRead $roomJid]
        }
        lmap pair $SendersCache($roomJid) {
            lassign $pair nick o
            dict create jid [$muc OccupantJid $roomJid $o] nick $nick \
                occupant_id $o affiliation none subscribed 0 hats {} sender 1
        }
    }

    method SendersRead {roomJid} {
        set out {}
        if {[catch {
            set db [[$client store] db]
            set acct [$client account_id]
            set chat "$roomJid?join"
            set seen [dict create]
            $db eval {
                SELECT from_jid AS f, occupant_id AS o FROM (
                    SELECT from_jid, occupant_id, timestamp FROM chat_message
                    WHERE account_id = :acct AND chat_jid = :chat AND kind = 'message'
                        AND own_id = '' AND from_jid <> ''
                    ORDER BY timestamp DESC LIMIT :SendersRows)
                ORDER BY timestamp DESC
            } {
                set slash [string first / $f]
                if {$slash < 0} continue
                set nick [string range $f $slash+1 end]
                if {$nick eq "" || [dict exists $seen n:$nick]
                        || ($o ne "" && [dict exists $seen o:$o])} continue
                dict set seen n:$nick 1
                if {$o ne ""} { dict set seen o:$o 1 }
                lappend out [list $nick $o]
                if {[llength $out] >= $SendersMax} break
            }
        } err]} {
            jlog debug "muc people: the senders of $roomJid could not be read: $err"
        }
        return $out
    }

    # The lists of ROOM, or of every room, are not asked on this stream yet.
    method AskAbsentAgain {{roomJid ""}} {
        if {$roomJid eq ""} { array unset AbsentAsked * } else { unset -nocomplain AbsentAsked($roomJid) }
    }

    # PeopleFetch once the turn is over (the join's or the disco#info's
    # answer is through by then).
    method PeopleFetchSoon {roomJid} {
        if {[info exists AbsentAsked($roomJid)] || [info exists PeopleFetchDue($roomJid)]} return
        set PeopleFetchDue($roomJid) [tacky::clock after idle [mymethod PeopleFetch $roomJid]]
    }

    # Ask the room's lists once a session, where the room lets us read
    # them; their answers go into the roster (AbsentOf).
    method PeopleFetch {roomJid} {
        unset -nocomplain PeopleFetchDue($roomJid)
        if {[$muc MarkedHidden $roomJid] || [info exists AbsentAsked($roomJid)]} return
        set joined [$muc Has $roomJid]
        set subbed [$muc Subscribed $roomJid]
        if {!$joined && !($subbed && [$muc Follows $roomJid])} return
        set info [$muc InfoOf $roomJid]
        if {![dict get $info fetched]} return
        set AbsentAsked($roomJid) 1
        set features [dict get $info features]
        set role [$muc MyOccupantField $roomJid role]
        set affil [if {$joined} {
            $muc MyOccupantField $roomJid affiliation
        } else {
            $muc FollowedAffil $roomJid
        }]
        set serial [$muc Stream]
        if {[$self SeesRealJids $roomJid] eq "0" && [$self AbsentHideJids $roomJid]} {
            $muc PeopleChanged $roomJid
        }
        # A private room's members are asked by FetchMembers already.
        if {[llength [$muc RoomReasons $roomJid]]
                && ($affil in {owner admin}
                    || ($affil eq "member" && "muc_nonanonymous" in $features))} {
            $muc members -jid $roomJid -withrefused 1 \
                -command [mymethod OnAbsentMembers $roomJid $serial] \
                -onerror [mymethod OnAbsentMembersRefused $roomJid $serial]
        }
        if {"urn:xmpp:mucsub:0" in $features
                && ($subbed || $role eq "moderator" || $affil in {owner admin})} {
            if {[catch {
                $muc Mucsub subscribers -jid $roomJid \
                    -command [mymethod OnAbsentSubscribers $roomJid $serial] \
                    -onerror [list apply {{room text} {
                        jlog debug "muc people: $room keeps its subscribers: $text"
                    }} $roomJid]
            } err]} {
                jlog debug "muc people: $roomJid: no subscribers asked: $err"
            }
        }
    }

    # The affiliation lists: who they name is a member; who the roster
    # held as one and they do not name (all three read) is no more.
    method OnAbsentMembers {roomJid serial items refused} {
        if {$serial != [$muc Stream]} return
        set changed 0
        set listed [dict create]
        foreach it $items {
            set real [dict get $it jid]
            dict set listed $real 1
            if {[$self AbsentPut $roomJid [dict create jid $real \
                    nick [dict get $it nick] affiliation [dict get $it affiliation]]]} {
                set changed 1
            }
        }
        if {!$refused} {
            dict for {k e} [$self AbsentOf $roomJid] {
                if {[dict get $e affiliation] eq "none" || [dict get $e jid] eq ""
                        || [dict exists $listed [dict get $e jid]]} continue
                if {[$self AbsentPut $roomJid [dict create jid [dict get $e jid] \
                        affiliation none] 0]} { set changed 1 }
            }
        }
        if {$changed} { $muc PeopleChanged $roomJid }
    }

    # The room refused all three lists: in a room that is not
    # non-anonymous, the real JIDs they once gave are not ours to keep.
    method OnAbsentMembersRefused {roomJid serial text} {
        jlog debug "muc people: $roomJid keeps its affiliation lists: $text"
        if {$serial != [$muc Stream]} return
        set info [$muc InfoOf $roomJid]
        if {"muc_nonanonymous" in [dict get $info features]} return
        if {[$self AbsentHideJids $roomJid]} { $muc PeopleChanged $roomJid }
    }

    # The subscriber list (mucsub ParseRows: jid "" where the room names a
    # subscriber by nick alone): the roster's subscriptions become its.
    method OnAbsentSubscribers {roomJid serial rows} {
        if {$serial != [$muc Stream]} return
        $muc NoteSubscribers $roomJid $rows
        set changed 0
        set keep [dict create]
        foreach row $rows {
            set fields [dict create jid [dict get $row jid] nick [dict get $row nick] subscribed 1]
            if {[$self AbsentPut $roomJid $fields]} { set changed 1 }
            set k [$self AbsentKey [$self AbsentOf $roomJid] [dict get $row jid] "" [dict get $row nick]]
            if {$k ne ""} { dict set keep $k 1 }
        }
        dict for {k e} [$self AbsentOf $roomJid] {
            if {![dict get $e subscribed] || [dict exists $keep $k]} continue
            set fields [dict create subscribed 0 jid [dict get $e jid] \
                occupant_id [dict get $e occupant_id] nick [dict get $e nick]]
            if {[$self AbsentPut $roomJid $fields 0]} { set changed 1 }
        }
        if {$changed} { $muc PeopleChanged $roomJid }
    }

    # The room's subscribers node: someone subscribed or unsubscribed
    # (mucsub.tcl OnSubscriberEvent, the user's bare JID "" where the room
    # names them by nick alone).
    method OnSubscriberChanged {roomJid user nick subscribed} {
        set roomJid [jid norm $roomJid]
        if {[$muc MarkedHidden $roomJid]} return
        if {[$self AbsentPut $roomJid [dict create jid $user nick $nick \
                subscribed [expr {$subscribed ? 1 : 0}]] $subscribed]} {
            $muc PeopleChanged $roomJid
        }
    }

    # An affiliation the room changed (<AffiliationChanged>): a member made
    # or unmade, in the roster where it has them.
    method AbsentAffiliation {roomJid target affil} {
        if {$target eq "" || ![jid valid $target]} return
        set real [jid norm [jid bare $target]]
        if {$real eq [lindex [$self Myself $roomJid] 0]} return
        $self AbsentPut $roomJid [dict create jid $real affiliation $affil] \
            [expr {$affil in {owner admin member}}]
    }

    # Someone left $roomJid (OnUnavailable, before <Unavailable>), $occ as
    # they were here, $gone as the unavailable presence describes them (its
    # affiliation is the one that stands): a member or a subscriber is kept
    # with their nick,
    # occupant id and hats as last shown. A plain leave (no status code: not
    # a kick, a ban, a nick change or the room's shutdown) waits
    # LeaveGraceMs before `people` shows it, and is no change at all when
    # they are back by then. 1 when the leave waits.
    method NoteLeave {roomJid nick occ gone codes} {
        set real [$muc OccupantRealJid $occ]
        if {$real eq ""} { set real [$muc OccupantRealJid $gone] }
        set shown [$muc Shown $roomJid $occ]
        set occId [dict get $shown occupant_id]
        set affil [dict get $gone affiliation]
        if {$affil eq ""} { set affil [dict get $occ affiliation] }
        set fields [dict create jid $real nick $nick occupant_id $occId \
            hats [dict getdef $shown hats {}] left [tacky::clock seconds]]
        if {$affil in {owner admin member}} {
            dict set fields affiliation $affil
        } elseif {$affil in {none outcast} && (321 in $codes || 301 in $codes)} {
            dict set fields affiliation none
        }
        $self AbsentPut $roomJid $fields [expr {$affil in {owner admin member}}]
        if {[llength $codes] || $LeaveGraceMs <= 0} { return 0 }
        $self LeaveCancel $roomJid $nick
        set keys [$self LeaveKeys $occ]
        foreach key $keys { dict set LeavingBy($roomJid) $key $nick 1 }
        dict set Leaving($roomJid) $nick [dict create occ $occ keys $keys \
            timer [tacky::clock after $LeaveGraceMs [mymethod LeaveDone $roomJid $nick]]]
        return 1
    }

    # nick -> occupant, of those in their grace.
    method LeavesOf {roomJid} {
        if {![info exists Leaving($roomJid)]} { return {} }
        dict map {nick l} $Leaving($roomJid) { dict get $l occ }
    }

    # What somebody is known again by, besides the nick.
    method LeaveKeys {occ} {
        set keys {}
        set real [$muc OccupantRealJid $occ]
        if {$real ne ""} { lappend keys j:$real }
        set occId [dict getdef $occ occupant_id ""]
        if {$occId ne ""} { lappend keys o:$occId }
        return $keys
    }

    method LeaveDone {roomJid nick} {
        if {[$self LeaveCancel $roomJid $nick]} { $muc PeopleChanged $roomJid }
    }

    # A leave still in its grace ends without being told: they are back
    # (under $nick, or the same real JID or occupant id).
    method LeaveBack {roomJid nick occ} {
        if {![info exists Leaving($roomJid)]} return
        set back [dict create $nick 1]
        foreach key [$self LeaveKeys $occ] {
            if {[info exists LeavingBy($roomJid)] && [dict exists $LeavingBy($roomJid) $key]} {
                set back [dict merge $back [dict get $LeavingBy($roomJid) $key]]
            }
        }
        foreach n [dict keys $back] { $self LeaveCancel $roomJid $n }
    }

    # 1 when $nick had a leave in its grace.
    method LeaveCancel {roomJid nick} {
        if {![info exists Leaving($roomJid)] || ![dict exists $Leaving($roomJid) $nick]} { return 0 }
        tacky::clock after cancel [dict get $Leaving($roomJid) $nick timer]
        foreach key [dict get $Leaving($roomJid) $nick keys] {
            dict unset LeavingBy($roomJid) $key $nick
            if {![dict size [dict get $LeavingBy($roomJid) $key]]} { dict unset LeavingBy($roomJid) $key }
        }
        dict unset Leaving($roomJid) $nick
        if {![dict size $Leaving($roomJid)]} { unset -nocomplain Leaving($roomJid) LeavingBy($roomJid) }
        return 1
    }

    method LeavesDrop {roomJid} {
        if {![info exists Leaving($roomJid)]} return
        dict for {n l} $Leaving($roomJid) { tacky::clock after cancel [dict get $l timer] }
        unset -nocomplain Leaving($roomJid) LeavingBy($roomJid)
    }

    # The occupants of a stay the stream (or the room, unasked) ended, kept
    # for StaleMs or until we are in again, so a reconnect's leave and
    # rejoin does not empty the list: nick -> occupant, ourselves left out.
    method SnapshotTake {roomJid} {
        if {$StaleMs <= 0 || ![$muc Has $roomJid]} return
        set myNick [$muc NickIn $roomJid]
        set occs [$muc OccupantsOf $roomJid]
        if {[info exists Leaving($roomJid)]} {
            dict for {n l} $Leaving($roomJid) {
                if {![dict exists $occs $n]} { dict set occs $n [dict get $l occ] }
            }
        }
        dict unset occs $myNick
        $self SnapshotDrop $roomJid 0
        if {![dict size $occs]} return
        set Snapshot($roomJid) [dict create occupants $occs \
            timer [tacky::clock after $StaleMs [mymethod SnapshotDrop $roomJid 1]]]
    }

    method SnapshotOf {roomJid} {
        if {![info exists Snapshot($roomJid)]} { return {} }
        if {[$muc Has $roomJid]} { return {} }
        return [dict get $Snapshot($roomJid) occupants]
    }

    method SnapshotDrop {roomJid tell} {
        if {![info exists Snapshot($roomJid)]} return
        tacky::clock after cancel [dict get $Snapshot($roomJid) timer]
        unset Snapshot($roomJid)
        if {$tell} { $muc PeopleChanged $roomJid }
    }

    # For the suites: the grace of a leave and the life of a snapshot, in
    # ms (0 turns either off).
    method SetPeopleTimes {grace stale} {
        set LeaveGraceMs $grace
        set StaleMs $stale
    }

    # A hat we destroyed, taken off everyone here (XEP-0317 §3.3: it goes
    # from every JID that wore it). The room is to send each wearer's
    # presence again, but ejabberd 26.09 leaves out a wearer whose only
    # hat it was, who would wear it here until their next presence: the
    # occupants are told again (<Presence>) and the absent lose it
    # (<PeopleChanged>), whatever the room sends after.
    method HatGone {room uri} {
        if {[$muc IsKnown $room]} {
            dict for {nick occ} [$muc OccupantsOf $room] {
                set hats [dict getdef $occ hats {}]
                set kept [lmap h $hats {
                    if {[dict get $h uri] eq $uri} continue
                    set h
                }]
                if {[llength $kept] == [llength $hats]} continue
                dict set occ hats $kept
                $muc PutOccupant $room $nick $occ
                $muc emit muc <Presence> -jid $room -nick $nick \
                    -occupant [$muc WithCaps $room $occ]
            }
        }
        set roster [$self AbsentOf $room]
        set changed 0
        dict for {k e} $roster {
            set hats [dict getdef $e hats {}]
            set kept [lmap h $hats {
                if {[dict get $h uri] eq $uri} continue
                set h
            }]
            if {[llength $kept] == [llength $hats]} continue
            dict set roster $k hats $kept
            set changed 1
        }
        if {$changed} {
            set Absent($room) $roster
            $self AbsentSave $room
            $muc PeopleChanged $room
        }
    }
}

namespace eval ::tacky_muc_absentees { namespace path [list ::tacky_muc {*}[namespace path]] }
