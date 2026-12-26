if 0 {
    tacky_matrix_roomsession - our Megolm session of a room: whom its key goes
    to, and when another takes its place (megolm-0 5, 7): the part
    `roomsession`.

    Before each line of ours: the members' devices are gone through once, those
    that have no key yet are given it, sealed to each (olmsessions.tcl), and
    the line goes when they are done (the queue's PlanEncrypt). The session
    ends when it is old or long enough by the room's rule, when a member or a
    device that has it is gone, or when one is left out now that had it.

    The face:
      start, stop            the stream came, went
      PlanSession CHAT JOB ROOM OK   the job goes on once the key is shared
      Outbound ROOM ?STRICT? the session as it is to be used now, made anew if due
      MembersMoved ROOM OLD NEW   who is a member changed

    What it holds to: a blocked device gets no key, nor, once anything of its
    user was verified, one that is not; it is told so. A device counts as
    having the key once its message went out. What changed while the key was
    being shared is looked at again before the line goes.

    In the store: megolm_out/<room> (rows.tcl's head).
}

tacky::type tacky_matrix_roomsession {
    option -client -readonly yes
    option -matrix -readonly yes
    option -rows -readonly yes
    option -olmsessions -readonly yes
    option -todevices -readonly yes
    option -olmdevice -readonly yes
    option -olmusers -readonly yes
    option -devicetrust -readonly yes
    option -bridge -readonly yes
    option -sendqueue -readonly yes

    variable client
    # The facade (matrix.tcl): everything of the module this part does not own.
    variable matrix
    # The module's rows (rows.tcl).
    variable olmrows
    # The part `sendqueue`.
    variable sendqueue
    # The part `olmsessions`.
    variable olmsessions
    # The part `todevice`.
    variable todevices
    # The part `device`.
    variable olmdevice
    # The part `users`.
    variable olmusers
    # The part `devicetrust`.
    variable devicetrust
    # The part `bridge`.
    variable bridge

    # 1 between start and stop.
    variable Live 0

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set matrix $options(-matrix)
        set olmrows $options(-rows)
        set olmsessions $options(-olmsessions)
        set todevices $options(-todevices)
        set olmdevice $options(-olmdevice)
        set olmusers $options(-olmusers)
        set devicetrust $options(-devicetrust)
        set bridge $options(-bridge)
        set sendqueue $options(-sendqueue)
    }

    method start {} { set Live 1 }
    method stop {} { set Live 0 }

    # A member gone (left, kicked, banned): our outbound session rotates.
    method MembersMoved {room old new} {
        set gone 0
        dict for {m st} $old {
            if {$st in {join invite} && [dict getdef $new $m leave] ni {join invite}} { set gone 1 }
        }
        if {$gone} {
            set o [$olmrows Get megolm_out/$room]
            if {$o ne ""} {
                dict set o members_changed 1
                $olmrows Put megolm_out/$room $o
            }
        }
        set jid [dict getdef [$olmrows Get room/$room] jid ""]
        if {$jid ne ""} { $client emit matrix <Members> -jid $jid }
    }

    # Our outbound session for the room, rotated when due (age, count, a
    # member or a device gone).
    # STRICT: member -> UserVerified, where the caller has asked already.
    method Outbound {room {strict {}}} {
        set r [$olmrows Get room/$room]
        set o [$olmrows Get megolm_out/$room]
        set now [tacky::clock milliseconds]
        set pms [dict getdef $r rotation_period_ms ""]
        set pmsg [dict getdef $r rotation_period_msgs ""]
        if {![string is wide -strict $pms] || $pms <= 0} { set pms $::tacky::xmpp::client::matrix::ROTATION_MS }
        if {![string is wide -strict $pmsg] || $pmsg <= 0} { set pmsg $::tacky::xmpp::client::matrix::ROTATION_MSGS }
        set why ""
        if {$o ne ""} {
            set why [::tacky::xmpp::matrix::needs_rotation $o $now $pms $pmsg]
            # A device we shared with is gone, or is one its user's devices
            # the user verified leave out now (PlanSession would withhold it).
            if {$why eq ""} {
                dict for {rcpt how} [dict getdef $o shared {}] {
                    set d [$olmrows Get device/$rcpt]
                    if {$d eq ""} { set why devices; break }
                    if {$how ne "1" || [dict get $d trust] eq "verified"} continue
                    set m [string range $rcpt 0 [string last / $rcpt]-1]
                    if {![dict exists $strict $m]} { dict set strict $m [$devicetrust UserVerified $m] }
                    if {[dict get $strict $m]} { set why unverified; break }
                }
            }
        }
        if {$o ne "" && $why eq ""} { return $o }
        if {$why ne ""} { jlog debug "matrix: the session of $room rotates ($why)" }
        set g [::tacky::olm group new]
        set sid [::tacky::olm group id $g]
        set key [::tacky::olm group session_key $g]
        set o [dict create pickle [binary encode base64 [::tacky::olm group to_bytes $g]] sid $sid \
            created $now count 0 members_changed 0 shared {}]
        ::tacky::olm group free $g
        # Our own copy to read our sends back (the room's echo, the archive).
        set h [::tacky::olm inbound new $key]
        set id [::tacky::olm account identity [$olmdevice Acc]]
        set in [dict create pickle [binary encode base64 [::tacky::olm inbound to_bytes $h]] \
            sender_key [dict get $id curve25519] ed25519 [dict get $id ed25519] \
            mxid [$olmrows OwnMxid] device [$olmrows OwnDevice] forwarded 0 \
            first_index [::tacky::olm inbound first_index $h] seen {}]
        ::tacky::olm inbound free $h
        $olmrows commit [list [$olmrows PutOp megolm_out/$room $o] [$olmrows PutOp megolm_in/$room/$sid $in]]
        $bridge keyFiled $room $sid
        return $o
    }

    method PlanSession {chat job room ok} {
        set r [$olmrows Get room/$room]
        set members [Members $r]
        set me [$olmrows OwnMxid]
        if {$me ni $members} { lappend members $me }
        # Each member's devices listed once for the whole of it.
        set listed [dict create]
        set strictOf [dict create]
        foreach m $members {
            dict set listed $m [$olmusers DevicesOf $m]
            dict set strictOf $m [$devicetrust UserVerified $m [dict get $listed $m]]
        }
        set o [$self Outbound $room $strictOf]
        set shared [dict getdef $o shared {}]
        set targets {}
        set blocked {}
        set unverified {}
        set held [dict create]
        set ours [$olmrows OwnDevice]
        foreach m $members {
            set any 0
            # Once the user verified this member, their devices not verified
            # get no key (OMEMO's rule, omemo Usable): a new device the
            # member's server adds reads nothing until the user decides.
            set strict [dict get $strictOf $m]
            foreach {dev d} [dict get $listed $m] {
                if {$m eq $me && $dev eq $ours} continue
                set any 1
                set was [dict getdef $shared $m/$dev ""]
                if {$was eq "1"} continue
                if {[dict get $d trust] eq "blocked"} {
                    if {$was ne "withheld"} { lappend blocked $m $dev }
                    continue
                }
                if {$strict && [dict get $d trust] ne "verified"} {
                    # Its bound OMEMO device may verify it (megolm-0 §8.3).
                    $devicetrust BindingOf $m $dev
                    set d [$olmrows Get device/$m/$dev]
                }
                if {$strict && [dict getdef $d trust ""] ne "verified"} {
                    if {$was ne "unverified"} {
                        lappend unverified $m $dev
                        dict lappend held $m $dev
                    }
                    continue
                }
                lappend targets $m $dev
            }
            if {!$any && $m ne $me} { jlog inform "matrix: $m has no device keys; skipped in $room" }
        }
        set g [::tacky::olm group from_bytes [binary decode base64 [dict get $o pickle]]]
        set content [::tacky::xmpp::matrix::room_key $room [dict get $o sid] [::tacky::olm group session_key $g]]
        ::tacky::olm group free $g
        set id [::tacky::olm account identity [$olmdevice Acc]]
        if {[llength $blocked]} {
            set w [::tacky::xmpp::matrix::withheld $room [dict get $o sid] [dict get $id curve25519] m.blacklisted]
            $todevices ToDevice m.room_key.withheld [lmap {m d} $blocked { list $m $d $w }]
            foreach {m d} $blocked { dict set shared $m/$d withheld }
        }
        if {[llength $unverified]} {
            set w [::tacky::xmpp::matrix::withheld $room [dict get $o sid] [dict get $id curve25519] m.unverified]
            $todevices ToDevice m.room_key.withheld [lmap {m d} $unverified { list $m $d $w }]
            foreach {m d} $unverified { dict set shared $m/$d unverified }
        }
        dict set o shared $shared
        $olmrows Put megolm_out/$room $o
        dict for {m devs} $held {
            jlog inform "matrix: the room key of $room withheld from [llength $devs] unverified device(s) of $m"
            $client emit matrix <KeyWithheld> -jid [Bare $chat] -mxid $m -devices $devs
        }
        if {![llength $targets]} {
            $sendqueue PlanEncrypt $chat $job $room {}
            return
        }
        $olmsessions SendOlm $targets m.room_key $content [list $matrix ViaTo [mymethod PlanShared $chat] [$matrix Hold $job] $room $targets [$matrix Stream] [dict get $o sid]]
    }

    # The room key went out: a device is marked as having it only when its
    # iq was taken (FAILED, those refused, get it at the next send); one
    # with no Olm session (UNREACHED) is told m.no_olm.
    # Sharing takes turns of the event loop: what changed meanwhile counts.
    # With the stream GEN gone, the job, still at the head, is planned anew
    # at the next connect; with a member or a device gone or left out since,
    # the session is not the one to write under, and another is shared. What
    # was given out is the key of session SID: another in its place by now
    # has been given to nobody.
    method PlanShared {chat job room targets gen sid unreached {failed {}}} {
        if {$gen != [$matrix Stream] || !$Live} return
        set o [$olmrows Get megolm_out/$room]
        if {[dict getdef $o sid ""] ne $sid} {
            $self PlanSession $chat $job $room 1
            return
        }
        set shared [dict getdef $o shared {}]
        set miss [dict create]
        foreach {m d} [concat $unreached $failed] { dict set miss $m/$d 1 }
        foreach {m d} $targets {
            if {![dict exists $miss $m/$d]} { dict set shared $m/$d 1 }
        }
        dict set o shared $shared
        $olmrows Put megolm_out/$room $o
        if {[llength $unreached]} {
            set id [::tacky::olm account identity [$olmdevice Acc]]
            set w [::tacky::xmpp::matrix::withheld $room [dict get $o sid] [dict get $id curve25519] m.no_olm]
            $todevices ToDevice m.room_key.withheld [lmap {m d} $unreached { list $m $d $w }]
        }
        if {[dict get [$self Outbound $room] sid] ne [dict get $o sid]} {
            $self PlanSession $chat $job $room 1
            return
        }
        $sendqueue PlanEncrypt $chat $job $room $unreached
    }
}
namespace eval ::tacky_matrix_roomsession { namespace path [list ::tacky_matrix {*}[namespace path]] }
