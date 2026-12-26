if 0 {
    tacky_muc_occids - whose an occupant id is (XEP-0421): the room module's
    part `occids`.

    A room that vouches for its ids gives each occupant one that outlives
    nicks and stays. The real JID it was seen with is kept, so a line's
    sender is known when they are gone. An id the room gives to another
    person than before is kept as taken: a line under it is the new
    holder's only from then on.

    The face:
      LearnOccupant ROOM OCC         an occupant seen with a real JID
      OccupantRealJid OCC            its real JID, bare and normed, or ""
      OccupantJid ROOM ID            whose the id is, "" for not known
      SenderRealJid ROOM NICK ID     whose a line is
      KnownOccupantId ROOM JID       the other way
      SameOccupant, OccupantIsMe     two ids, or ours
      NoteTaken, TakenOccupant, OccupantHeld, OccupantIdTaken   one that changed hands

    In the store: module states muc_occupant (an id's real JID) and
    muc_occupant_taken.
}

tacky::type tacky_muc_occids {
    option -client -readonly yes
    option -muc -readonly yes

    variable client
    variable muc

    # roomJid -> {occupantId realBareJid ...}: the real JID the room vouched
    # an occupant-id for (LearnOccupant), what the store's muc_occupant
    # state holds of it read so far; "" for an id the store knows nothing
    # of. Not the room's state, so OnDisconnect leaves it.
    variable KnownOccupants -array {}
    # {room occId} -> {after HOLDERS}, an occupant id the room gave to
    # another person than the one it named first (NoteTaken). Module state
    # muc_occupant_taken, read whole, once.
    variable TakenOccupants -array {}
    variable TakenRead 0

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set muc $options(-muc)
    }

    # An occupant's real bare JID, "" where the room shows none.
    method OccupantRealJid {occ} {
        set real [dict get $occ jid]
        return [if {$real ne "" && [jid valid $real]} {jid norm [jid bare $real]}]
    }

    # The room vouched for an occupant's id and showed their real JID:
    # kept, in memory and in the account's store (module state
    # muc_occupant), so a sender who left or changed nick is still known
    # by the id on their message. First word stands: an id said to be
    # someone else later is a room's mistake, logged and ignored.
    method LearnOccupant {roomJid occ} {
        if {![$muc TrustsOccupantId $roomJid]} return
        set occId [dict get $occ occupant_id]
        set real [$self OccupantRealJid $occ]
        if {$occId eq "" || $real eq ""} return
        set known [$self OccupantJid $roomJid $occId]
        if {$known ne ""} { $self NoteTaken $roomJid $occId $known $real }
        if {$known eq $real} return
        if {$known ne ""} {
            jlog warn "$roomJid: occupant-id $occId was $known and is now\
                said to be $real; keeping $known"
            return
        }
        dict set KnownOccupants($roomJid) $occId $real
        catch {[$client store] commit [list [::tacky::core::storage::op_module_put_text \
            [$client account_id] muc_occupant [list $roomJid $occId] $real]]}
    }

    # The real bare JID the room vouched occupant-id $occId for, "" when
    # unknown.
    method OccupantJid {roomJid occId} {
        if {$occId eq ""} { return "" }
        if {[info exists KnownOccupants($roomJid)]
                && [dict exists $KnownOccupants($roomJid) $occId]} {
            return [dict get $KnownOccupants($roomJid) $occId]
        }
        set real ""
        catch {set real [[$client store] module_get_text [$client account_id] \
            muc_occupant [list $roomJid $occId]]}
        dict set KnownOccupants($roomJid) $occId $real
        return $real
    }

    # A room service may give everybody new occupant ids once (ejabberd
    # 26.12 does with its update), so one person's messages carry two. Two
    # different ids are one person's only by the real JID the room itself
    # paired with each (LearnOccupant: an occupant's presence, which shows
    # it in a non-anonymous room, to a moderator, and of ourselves), never
    # by a nick, nor by a JID a message names, which not every service
    # strips. Where the room showed none, nothing is proven.
    method SameOccupant {roomJid a b} {
        if {$a eq "" || $b eq ""} { return 0 }
        if {$a eq $b} { return 1 }
        set roomJid [jid norm $roomJid]
        set real [$self OccupantJid $roomJid $a]
        expr {$real ne "" && $real eq [$self OccupantJid $roomJid $b]}
    }

    # Whether the room paired $occId with our own account.
    method OccupantIsMe {roomJid occId} {
        set real [$self OccupantJid [jid norm $roomJid] $occId]
        expr {$real ne "" && $real eq [jid norm [jid bare [$client cget -jid]]]}
    }

    # The occupant id $occId, $known's by its first word, is $real's now: who
    # holds it since when, each change of hands ({since REAL ...}), and the
    # stamp of the newest message stored under it as the first change was
    # seen, up to which it was the first one's. Nothing while it never was
    # another's.
    method NoteTaken {roomJid occId known real} {
        set taken [$self TakenOccupant $roomJid $occId]
        if {$taken eq ""} {
            if {$real eq $known} return
            set after 0
            catch {set after [$client message messagestore newestOfOccupant $roomJid?join $occId]}
            set holders {}
        } else {
            lassign $taken after holders
            if {[lindex $holders end] eq $real} return
        }
        # Bounded: a service that hands one id round and round.
        set holders [lrange [concat $holders [list [tacky::clock microseconds] $real]] end-39 end]
        set taken [list $after $holders]
        set TakenOccupants([list $roomJid $occId]) $taken
        catch {[$client store] commit [list [::tacky::core::storage::op_module_put_text \
            [$client account_id] muc_occupant_taken [list $roomJid $occId] $taken]]}
    }

    method TakenOccupant {roomJid occId} {
        if {!$TakenRead && ![catch {[$client store] module_prefix [$client account_id] muc_occupant_taken} rows]} {
            set TakenRead 1
            foreach {k v} $rows {
                set v [encoding convertfrom utf-8 $v]
                if {![catch {llength $v} n] && $n == 2} { set TakenOccupants($k) $v }
            }
        }
        set key [list $roomJid $occId]
        if {![info exists TakenOccupants($key)]} { return "" }
        return $TakenOccupants($key)
    }

    # Whose an archived or delayed message under $occId is, where the room
    # gave the id to somebody else: "" for the one it named first, a real
    # JID for a later holder, "?" where it came between the last message
    # known for the first one's and the change of hands as seen here, and
    # may be either's. By the message's stamp: the archive's, or the
    # room's own in the history of a join (message stamps trusted), as any
    # sender can put a <delay/> on a live message, in anybody's name. A
    # message with neither is "?".
    method OccupantHeld {roomJid occId stanza} {
        set taken [$self TakenOccupant $roomJid $occId]
        if {$taken eq ""} { return "" }
        lassign $taken after holders
        set ts [dict getdef $stanza archived_at ""]
        if {$ts eq ""} {
            if {[catch {$client message stamps trusted $roomJid?join $stanza} ts]} { set ts "" }
        }
        if {![string is wide -strict $ts]} { return "?" }
        if {$ts <= $after} { return "" }
        set by "?"
        foreach {since real} $holders { if {$ts >= $since} { set by $real } }
        if {$by eq [$self OccupantJid $roomJid $occId]} { return "" }
        return $by
    }

    # The real JID of a message's sender where the room paired its
    # occupant id with another person before, "" otherwise: an id handed to
    # someone else, who is not the one it named (message.tcl OccupantIdOf).
    # A live message's by who is here under the nick, an archived one's by
    # when the id changed hands (OccupantHeld).
    method OccupantIdTaken {roomJid nick occId stanza} {
        if {[dict getdef $stanza archived 0]
                || [llength [xsearch $stanza delay -ns urn:xmpp:delay]]} {
            return [$self OccupantHeld [jid norm $roomJid] $occId $stanza]
        }
        set real [$muc RealJid $roomJid $nick]
        if {$real eq ""} { return "" }
        set real [jid norm [jid bare $real]]
        if {$real eq [jid norm [jid bare [$client cget -jid]]]} { return "" }
        set known [$self OccupantJid [jid norm $roomJid] $occId]
        if {$known ne ""} { $self NoteTaken [jid norm $roomJid] $occId $known $real }
        if {$known ne "" && $known ne $real} { return $real }
        return ""
    }

    # The real bare JID behind a room message's sender (room/$nick, the
    # message's occupant id $occId as the row keeps it: one the room
    # vouched for), for a judgement about the person -- file.tcl's
    # auto-download gate. By the occupant id when the
    # message carried one: the real JID learnt for it (LearnOccupant), else
    # the occupant here now under that id where the room vouches for ids;
    # without an id, the occupant here now under the nick. "" when the room
    # shows no real JID for them (an anonymous room, a semi-anonymous one
    # where we are no moderator, an id never seen with a JID). Never the
    # nick's own words, and never a nick whose occupant carries another id.
    method SenderRealJid {roomJid nick occId} {
        set roomJid [jid norm $roomJid]
        set occs [$muc OccupantsOf $roomJid]
        if {$occId ne ""} {
            set real [$self OccupantJid $roomJid $occId]
            if {$real ne ""} { return $real }
            if {![$muc TrustsOccupantId $roomJid]} { return "" }
            dict for {n occ} $occs {
                if {[dict getdef $occ occupant_id ""] eq $occId} {
                    return [$self OccupantRealJid $occ]
                }
            }
            return ""
        }
        if {$nick eq "" || ![dict exists $occs $nick]} { return "" }
        return [$self OccupantRealJid [dict get $occs $nick]]
    }

    # The occupant id the room vouched for $real's bare JID, as the roster
    # of the absent or this process's presences learnt it; "" when unknown
    # or the room does not vouch for ids (message.tcl's mention of someone
    # who is not here).
    method KnownOccupantId {roomJid real} {
        set roomJid [jid norm $roomJid]
        if {$real eq "" || ![$muc TrustsOccupantId $roomJid]} { return "" }
        set real [jid norm [jid bare $real]]
        set roster [$muc AbsentOf $roomJid]
        if {[dict exists $roster $real] && [dict get $roster $real occupant_id] ne ""} {
            return [dict get $roster $real occupant_id]
        }
        if {[info exists KnownOccupants($roomJid)]} {
            dict for {id j} $KnownOccupants($roomJid) {
                if {$j eq $real} { return $id }
            }
        }
        return ""
    }
}

namespace eval ::tacky_muc_occids { namespace path [list ::tacky_muc {*}[namespace path]] }
