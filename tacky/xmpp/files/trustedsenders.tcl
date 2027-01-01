# Whose files are fetched without asking though they are no contact: the list
# the user keeps, the same on all devices (the sync store's verified tier;
# until a device moved it there, the old node https://ns.another.im/autofetch-senders/0,
# only read).
#
# The people whose files come by themselves as a contact's do, without
# being on the roster: "treat as a contact for auto-download", so they follow
# attachment_autofetch and attachment_autofetch_stickers exactly as a
# contact does -- `never` refuses them too, the host and size rules
# apply. This is per sender, not per server: there is no host list.
#
# An entry is the person's bare JID ({jid J}) wherever the JID is
# known: a 1:1 stranger, or a room's occupant whose real JID the room
# shows (muc SenderRealJid), who is then trusted in every room and in
# a 1:1 chat alike. A room's occupant whose JID the room hides is kept
# by the occupant id that room vouches for ({room R occupant_id O nick
# N}, the nick for the list's reader only): trusted in that room alone,
# under any nick, and not at all in a room that vouches for no ids
# (refused; nothing there tells one person from the next holder of a
# nick). A message judged by an entry of the second kind must carry
# the occupant id (file download / http download -occupant_id).
#
# An occupant whose real JID is a room's is that room speaking: a
# gateway's broadcast channel, the author of its own posts, in its room
# and in its discussion group. It is kept by the occupant id as well,
# never as {jid ROOM}: that would name every member wherever the room is
# not known as one. So a room's JID is refused by -jid, and only taken off
# by it (1.5-rc9 and before kept {jid ROOM} for a channel).
#
# Kept in the account's settings (autofetch_senders, the entries;
# autofetch_senders_ts, the stamp of the last change here) and, since
# 1.4.0, synced to the account's other devices as one entry per
# sender in the sync store's verified tier (docs/protocol/sync-0.md
# section 7.4): key sender/<jid> with value {}, or
# sender/<room>/<occupant-id> with {"nick":N}; a sender untrusted is a
# tombstone. Entries signed by a device of ours the user has not
# verified are not taken (sync.tcl), and each is checked as the old
# list's elements were (SendersTake). A device without an OMEMO
# identity keeps its list to itself (the store stays local).
#
# The old node, https://ns.another.im/autofetch-senders/0 (docs/
# protocol/autofetch-senders-0.md), is read once per device for the
# move (sync.tcl's header, sync-0.md section 7.5): at the verified
# tier's first settled read, when this device had a list stamp or the
# tier holds no moved/autofetch-senders; its newer list replaces the
# one here whole as in 1.3.10, each sender is put at that list's
# stamp, and whatever the store holds newer is taken. It is never
# written, nor read again.

tacky::type tacky_file_trustedsenders {
    option -client -readonly yes
    # The file module.
    option -facade -readonly yes

    variable client
    variable facade

    # The trusted senders (SenderTrusted): their old node (read once, for
    # the move into the sync store), the most entries, an occupant id's
    # and a nick's most characters.
    typevariable NS_SENDERS https://ns.another.im/autofetch-senders/0
    typevariable SENDER_ATTR_MAX 128
    # The setting's text last parsed, and its entries (TrustedSenders).
    variable SendersRaw ""
    variable SendersList {}
    # The verified tier once its watch is set (SendersStore); 1 when this
    # device held a list before it was moved (a stamp); 1 while this
    # session's read of the old node is on its way (SendersSettled).
    variable SendersTier ""
    variable SendersHeld 0
    variable SendersMoving 0

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set facade $options(-facade)
    }

    # The entries, in the order trusted.
    method TrustedSenders {} {
        if {[catch {$client setting get -key autofetch_senders} raw]} { return {} }
        if {$raw ne $SendersRaw} {
            set SendersRaw $raw
            set SendersList [SendersParse $raw]
        }
        return $SendersList
    }

    # The list's stamp, 0 for none.
    method sendersTs {} {
        if {[catch {$client setting get -key autofetch_senders_ts} ts]
                || ![string is entier -strict $ts] || $ts < 0} {
            return 0
        }
        # One too far ahead (kept before 1.4.0 bounded stamps) is 1, saved.
        set h [::xmpp::client::pte_seal::healed $ts]
        if {$h != $ts} { catch {$client setting set -key autofetch_senders_ts -value $h} }
        return $h
    }

    # Whether the user trusts $from for auto-download: its bare JID listed;
    # in a room the real JID the room shows behind room/nick listed, or the
    # message's occupant id $occId listed for that room.
    method SenderTrusted {from {occId ""}} {
        if {$from eq "" || ![jid valid $from]} { return 0 }
        set list [$self TrustedSenders]
        if {![llength $list]} { return 0 }
        set bare [jid norm [jid bare $from]]
        if {[$facade IsRoom $bare]} {
            set real [$facade RoomSenderJid $from $occId]
            if {$real ne "" && [SendersFind $list [dict create jid $real]] >= 0} { return 1 }
            if {$occId eq ""} { return 0 }
            return [expr {[SendersFind $list [dict create room $bare occupant_id $occId]] >= 0}]
        }
        return [expr {[SendersFind $list [dict create jid $bare]] >= 0}]
    }

    # The entry -jid, or -room with -occupant_id (and -nick), names: the
    # real JID's entry where the room shows one for that id and it is a
    # person's, not a room's. An error for arguments that name nobody, an
    # occupant by JID, and to trust a room's own JID or an occupant of a
    # room that vouches for no occupant ids.
    method SenderEntry {verb opts} {
        set jid [dict getdef $opts -jid ""]
        set room [dict getdef $opts -room ""]
        set occ [dict getdef $opts -occupant_id ""]
        if {$room ne "" || $occ ne ""} {
            if {$room eq "" || $occ eq "" || ![jid valid $room]} {
                error "file $verb: -room and -occupant_id go together"
            }
            set room [jid norm [jid bare $room]]
            if {[string length $occ] > $SENDER_ATTR_MAX} {
                error "file $verb: -occupant_id is too long"
            }
            set real ""
            catch {set real [$client muc SenderRealJid $room "" $occ]}
            if {$real ne "" && [jid valid $real]} {
                set real [jid norm [jid bare $real]]
                if {$verb ne "trust_sender" || ($real ne $room && ![$facade IsRoom $real])} {
                    return [dict create jid $real]
                }
            }
            if {$verb eq "trust_sender"
                    && ([catch {$client muc TrustsOccupantId $room} ok] || !$ok)} {
                error "file $verb: $room vouches for no occupant ids"
            }
            set nick [string range [dict getdef $opts -nick ""] 0 $SENDER_ATTR_MAX-1]
            return [dict create room $room occupant_id $occ nick $nick]
        }
        if {$jid eq "" || ![jid valid $jid]} { error "file $verb needs -jid, or -room and -occupant_id" }
        set bare [jid norm [jid bare $jid]]
        if {[$facade IsRoom $bare] && [jid resource $jid] ne ""} {
            error "file $verb: $jid is a room's occupant; name them by -room and -occupant_id"
        }
        if {$verb eq "trust_sender" && [$facade IsRoom $bare]} { error "file $verb: $bare is a room" }
        return [dict create jid $bare]
    }

    tackymethod trusted_senders {args} {
        return [$self SendersView]
    }

    # The list as the wire has it (TrustedSender): every field, "" where
    # the entry has none.
    method SendersView {} {
        lmap e [$self TrustedSenders] {
            dict create jid [dict getdef $e jid ""] room [dict getdef $e room ""] \
                occupant_id [dict getdef $e occupant_id ""] nick [dict getdef $e nick ""]
        }
    }

    # trust_sender -jid J | -room R -occupant_id O ?-nick N?: the sender's
    # files come by themselves as a contact's do. The list.
    tackymethod trust_sender {args} {
        set entry [$self SenderEntry trust_sender $args]
        set list [$self TrustedSenders]
        set at [SendersFind $list $entry]
        if {$at >= 0} {
            # The same occupant under a newer nick: the name the list shows.
            if {[dict exists $entry room] && [dict get $entry nick] ne ""
                    && [dict get [lindex $list $at] nick] ne [dict get $entry nick]} {
                lset list $at $entry
                $self SendersChangedHere $list
            }
            return [$self SendersView]
        }
        if {[llength $list] >= $::tacky_file::SENDERS_MAX} {
            error "file trust_sender: at most $::tacky_file::SENDERS_MAX trusted senders"
        }
        lappend list $entry
        $self SendersChangedHere $list
        return [$self SendersView]
    }

    # untrust_sender -jid J | -room R -occupant_id O: no longer. For an
    # occupant whose real JID the room shows, that JID's entry and the
    # occupant id's both go. The list.
    tackymethod untrust_sender {args} {
        set entry [$self SenderEntry untrust_sender $args]
        set drop [list $entry]
        if {[dict exists $entry jid] && [dict exists $args -room]} {
            lappend drop [dict create room [jid norm [jid bare [dict get $args -room]]] \
                occupant_id [dict get $args -occupant_id]]
        }
        set list [$self TrustedSenders]
        set kept [lmap e $list {
            set gone 0
            foreach d $drop { if {[SendersSame $e $d]} { set gone 1 } }
            if {$gone} continue
            string cat $e
        }]
        if {[llength $kept] != [llength $list]} { $self SendersChangedHere $kept }
        return [$self SendersView]
    }

    # sender_admitted -from F ?-occupant_id O?: whether the `contacts`
    # policy admits F's files (AdmitsSender): a mutual contact, ourselves,
    # a service of our own server or a trusted sender, a room's occupant by
    # the real JID the room shows or by the message's occupant id.
    tackymethod sender_admitted {args} {
        set from [dict getdef $args -from ""]
        return [expr {[$facade AdmitsSender $from [dict getdef $args -occupant_id ""]] ? 1 : 0}]
    }

    # A change made here: stamped past the clock and the list's stamp,
    # kept, told, and each sender it added, renamed or dropped put into
    # the sync store (SendersMirror).
    method SendersChangedHere {list} {
        set old [$self TrustedSenders]
        set now [tacky::clock microseconds]
        set ts [$self sendersTs]
        $self SetSenders $list [expr {$now > $ts ? $now : $ts + 1}]
        $self SendersMirror $old $list
    }

    method SetSenders {list ts} {
        $client setting set -key autofetch_senders -value $list
        $client setting set -key autofetch_senders_ts -value $ts
        $client emit file <TrustedSenders> -senders [$self SendersView]
    }

    # 1 once this device moved its list into the store (sync moved; read
    # from the setting, as the constructor runs before the store's).
    method SendersMoved {} {
        expr {![catch {$client setting get -key sync_moved:autofetch-senders} v] && $v eq "1"}
    }

    # The verified tier, its watch of sender/ set on first use.
    method SendersStore {} {
        if {$SendersTier eq ""} {
            set t [$client sync tier verified]
            $t watch sender/ [mymethod SendersFromStore]
            set SendersTier $t
        }
        return $SendersTier
    }

    # Until this device moved its list: whether it held one (a stamp),
    # and the old node declared read-only, read at SendersSettled's want.
    method SendersLegacy {} {
        if {[$self SendersMoved]} return
        set SendersHeld [expr {[$self sendersTs] > 0}]
        if {[catch {
            $client pte_seal sync autofetch-senders -node $NS_SENDERS -legacy 1 \
                -what "trusted senders" -list "a trusted senders list" -signer verified \
                -stamp [mymethod sendersTs] -apply [mymethod ApplySendersItem] \
                -settled [mymethod SendersMove]
        } err]} {
            jlog debug "file: trusted senders' old node not read: $err"
        }
    }

    method SendersOnReady {args} {
        set SendersMoving 0
        catch {$self SendersStore}
    }

    # The store's key and value of entry $e.
    proc SenderKey {e} {
        if {[dict exists $e jid]} { return sender/[dict get $e jid] }
        return sender/[dict get $e room]/[dict get $e occupant_id]
    }

    proc SenderValue {e} {
        if {[dict exists $e jid]} { return "{}" }
        ::tacky::core::json::object nick [::tacky::core::json::string [dict get $e nick]]
    }

    # The changes from list $old to list $new into the store: a sender
    # added or renamed put, one gone a tombstone. A refusal (TACKY SYNC
    # FULL) is logged; the list here stays as the user left it.
    method SendersMirror {old new} {
        if {[catch {$self SendersStore} t]} {
            jlog debug "file: trusted senders not synced: $t"
            return
        }
        set before {}
        foreach e $old { dict set before [SenderKey $e] [SenderValue $e] }
        set after {}
        foreach e $new { dict set after [SenderKey $e] [SenderValue $e] }
        dict for {key value} $after {
            if {[dict exists $before $key] && [dict get $before $key] eq $value} continue
            if {[catch {$t own_set $key $value} err]} {
                jlog inform "file: a trusted sender not synced: $err"
            }
        }
        foreach key [dict keys $before] {
            if {[dict exists $after $key]} continue
            if {[catch {$t own_delete $key} err]} {
                jlog inform "file: an untrusted sender not synced: $err"
            }
        }
    }

    # Another device's change, merged into the store: applied here (never
    # put back), told as file <TrustedSenders>.
    method SendersFromStore {key entry remote} {
        if {!$remote} return
        lassign [$self SendersTake [$self TrustedSenders] $key $entry] list changed
        if {$changed} { $self SetSenders $list [$self sendersTs] }
    }

    # {list changed}: $list with the store's entry $entry for $key taken
    # under the old list's rules per sender: a key naming no valid bare
    # JID, nor a valid room and an occupant id of at most SENDER_ATTR_MAX
    # characters, is left out, the nick cut to that; past SENDERS_MAX
    # senders none is added; a tombstone drops the sender.
    method SendersTake {list key entry} {
        set rest [string range $key [string length sender/] end]
        set slash [string first / $rest]
        if {$slash < 0} {
            if {$rest eq "" || ![jid valid $rest] || [jid resource $rest] ne ""
                    || [jid norm $rest] ne $rest} {
                return [list $list 0]
            }
            set e [dict create jid $rest]
        } else {
            set room [string range $rest 0 $slash-1]
            set occ [string range $rest $slash+1 end]
            if {$room eq "" || ![jid valid $room] || [jid norm [jid bare $room]] ne $room
                    || $occ eq "" || [string length $occ] > $SENDER_ATTR_MAX} {
                return [list $list 0]
            }
            set nick ""
            if {![dict get $entry del]
                    && ![catch {::tacky::core::json::parse [dict get $entry value]} v]
                    && ![catch {dict getdef $v nick ""} n]} {
                set nick [string range $n 0 $SENDER_ATTR_MAX-1]
            }
            set e [dict create room $room occupant_id $occ nick $nick]
        }
        set at [SendersFind $list $e]
        if {[dict get $entry del]} {
            if {$at < 0} { return [list $list 0] }
            return [list [lreplace $list $at $at] 1]
        }
        if {$at >= 0} {
            if {[lindex $list $at] eq $e} { return [list $list 0] }
            lset list $at $e
            return [list $list 1]
        }
        if {[llength $list] >= $::tacky_file::SENDERS_MAX} { return [list $list 0] }
        lappend list $e
        return [list $list 1]
    }

    # sync:<Settled> of the verified tier: the move, once per device
    # (sync-0.md section 7.5). The old node is read first when this
    # device had a list or no device of ours moved yet (the store holds
    # no moved/autofetch-senders); a fresh device on an account already
    # moved moves what it has. A device without an OMEMO identity (state
    # local) puts its list into its local store and is not marked: the
    # move is made once it has one, so a device with no identity yet
    # neither skips the old node nor tells the account it was read.
    method SendersSettled {args} {
        if {[dict getdef $args -tier ""] ne "verified"} return
        if {[catch {$self SendersStore}]} return
        if {[$self SendersMoved]} {
            catch {$client pte_seal retire autofetch-senders}
            return
        }
        if {$SendersMoving} return
        if {[dict getdef $args -state ""] ne "ready"} {
            $self SendersMove 0
        } elseif {$SendersHeld || ![$client sync was_moved verified autofetch-senders]} {
            # -> SendersMove once the read is answered; a read that failed
            # moves nothing, read again next session (pte_seal -unread).
            set SendersMoving 1
            $client pte_seal want autofetch-senders
        } else {
            $self SendersMove
        }
    }

    # The list here into the store, each sender at the list's stamp (the
    # old list kept none of its own), puts only; then every entry the
    # store holds newer taken here; then, with $mark, the account and the
    # device marked moved and the old node dropped. A marker the store
    # refuses leaves the move to the next session.
    method SendersMove {{mark 1}} {
        set SendersMoving 0
        if {[$self SendersMoved] || [catch {$self SendersStore} t]} return
        set list [$self TrustedSenders]
        set ts [$self sendersTs]
        if {$ts > 0} {
            foreach e $list {
                if {[catch {$t own_set [SenderKey $e] [SenderValue $e] $ts} err]} {
                    jlog inform "file: a trusted sender not moved: $err"
                }
            }
        }
        set changed 0
        foreach {key entry} [$t own_list sender/ -deleted 1] {
            lassign [$self SendersTake $list $key $entry] list c
            if {$c} { set changed 1 }
        }
        if {$changed} { $self SetSenders $list $ts }
        if {!$mark} return
        if {[catch {$client sync mark_moved verified autofetch-senders} err]} {
            jlog inform "file: trusted senders not marked moved: $err"
            return
        }
        catch {$client pte_seal retire autofetch-senders}
    }

    # The old node's list, read once for the move: a newer one replaces
    # this one whole, as it did in 1.3.10. An entry that names no JID or
    # room and id is left out, a repeated one kept once, past SENDERS_MAX
    # none; an error for XML that is no such list.
    method ApplySendersItem {ts xml from} {
        if {[catch {::tacky::core::xml::parse $xml} node]
                || [dict get $node tag] ne "senders" || [dict get $node ns] ne $NS_SENDERS} {
            error "not a list of $NS_SENDERS"
        }
        set list {}
        xsearch $node sender -script e {
            if {[llength $list] >= $::tacky_file::SENDERS_MAX} break
            set jid [xsearch $e -get @jid]
            set room [xsearch $e -get @room]
            set occ [xsearch $e -get @occupant-id]
            if {$jid ne ""} {
                if {![jid valid $jid] || [jid resource $jid] ne ""} continue
                set entry [dict create jid [jid norm $jid]]
            } elseif {$room ne "" && $occ ne "" && [jid valid $room]
                    && [string length $occ] <= $SENDER_ATTR_MAX} {
                set entry [dict create room [jid norm [jid bare $room]] occupant_id $occ \
                    nick [string range [xsearch $e -get @nick] 0 $SENDER_ATTR_MAX-1]]
            } else {
                continue
            }
            if {[SendersFind $list $entry] < 0} { lappend list $entry }
        }
        if {![string is entier -strict $ts] || $ts <= [$self sendersTs]} return
        $self SetSenders $list $ts
    }

    # The entries kept as text (the setting), each a dict; what is no
    # entry left out.
    proc SendersParse {raw} {
        if {$raw eq "" || [catch {llength $raw}]} { return {} }
        set out {}
        foreach e $raw {
            if {[catch {dict size $e}]} continue
            if {[dict exists $e jid] || ([dict exists $e room] && [dict exists $e occupant_id])} {
                if {[dict exists $e room] && ![dict exists $e nick]} { dict set e nick "" }
                lappend out $e
            }
        }
        return $out
    }

    proc SendersSame {a b} {
        if {[dict exists $a jid] || [dict exists $b jid]} {
            return [expr {[dict getdef $a jid ""] eq [dict getdef $b jid ""]}]
        }
        expr {[dict get $a room] eq [dict get $b room]
              && [dict get $a occupant_id] eq [dict get $b occupant_id]}
    }

    proc SendersFind {list entry} {
        set i 0
        foreach e $list {
            if {[SendersSame $e $entry]} { return $i }
            incr i
        }
        return -1
    }
}
namespace eval ::tacky_file_trustedsenders { namespace path [list ::tacky_file {*}[namespace path]] }
