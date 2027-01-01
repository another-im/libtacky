if 0 {
    tacky_matrix_devicetrust - which device is trusted, and what is said of it
    (megolm-0 8): the part `devicetrust`.

    A device/ row is `unverified`, `verified` (by a comparison `sas`, by one the
    host made and named the key of `compared`, through the chain `master`, by
    hand `manual`, for one of ours whose trust was taken back before `remarked`,
    by its OMEMO device `omemo`, or `omemo_compared` where that is
    a device of ours whose keys were compared for certain) or `blocked`. A
    device of our own gets the keys of older lines only where codes were
    compared (matrix.tcl Compared); by hand it is trusted for new ones.
    A user of whom nothing was verified is trusted as he comes; once anything
    of his was, only his verified devices are. One whose master key is no more
    the one that was verified is `changed` (Identity): none of his devices is
    trusted but one verified since, until he is verified again or the user
    takes the new key as it is (accept_identity), that one key alone. A user of
    whom a device alone was verified is held to the master key he had then
    (`under`) in the same way; that the device is gone, or has another key,
    takes nothing back of it.

    A device may be bound to an OMEMO device of the same account, by a signature
    each way: the two then have one trust (BindingOf). What the user says of
    one holds for the other; a tap never verifies an OMEMO device of our own.

    The face:
      trust, devices, accept_identity   the host's
      Identity MXID ?ROW?    verified, changed or unverified: the user himself
      RuleOf MXID ?DEVS?     which of his devices a send gives the key: 0 all but
                             blocked ones, 1 verified ones, `changed`
      Serves RULE MXID ROW   whether that is the device of ROW
      SetTrust MXID DEV TRUST BY   a decision that is not the host's
      BindingsOf MXID, BindingOf MXID DEV   the bindings judged, and acted on
      BoundMegolm JID OMEMO  the device bound to an OMEMO device
      CallKeyGoes MXID DEV   whether a call's media key may go to that one
      UserVerified MXID ?DEVS?   anything of his was verified
      DeviceVerified MXID DEV   the user verified that one
      ChatTrust ROOM, Attention ROOM   a room's devices in one word; how many wait
                             for the user
      senderUntrusted FROM KEY   whether a line's device is not trusted now
      MemberView MXID, DeviceView MXID DEV ROW   as the wire has them

    What it holds to: blocked crosses a binding both ways and nothing but the
    user's own word takes it back; a binding holds with both signatures
    alone; a blocked device's rooms get another session; a verification from
    before a user's master key changed counts for nothing after it.

    In the store: trust, verified_by and under of device/, accepted of user/
    (rows.tcl's head; users.tcl files the others).
}

tacky::type tacky_matrix_devicetrust {
    option -client -readonly yes
    option -matrix -readonly yes
    option -rows -readonly yes
    option -olmusers -readonly yes

    variable client
    # The facade (matrix.tcl): everything of the module this part does not own.
    variable matrix
    # The module's rows (rows.tcl).
    variable olmrows
    # The part `users`.
    variable olmusers

    # room id -> {SERIAL members ChatTrust's word}; the rows' trustSerial counts
    # the changes of whose devices there are and how they are trusted.
    variable Trusts {}

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set matrix $options(-matrix)
        set olmrows $options(-rows)
        set olmusers $options(-olmusers)
    }

    # Whether a row's sending device is not trusted now (messagestore's
    # -sendertrustcmd for `encryption matrix`): blocked, or unverified on a
    # user who is verified, by the master key or by a device (UserVerified):
    # one a send would give no key to.
    method senderUntrusted {fromJid fp {occupant ""}} {
        if {$fp eq ""} { return 0 }
        # Every device/ row of that ed25519 key: where two devices are
        # of one key, which of them wrote is not known, and one that is not
        # trusted is enough.
        set known [$olmrows by ed25519 $fp]
        foreach k $known {
            set d [$olmrows Get $k]
            if {[dict get $d trust] eq "blocked"} { return 1 }
            if {$k eq "device/[$olmrows OwnMxid]/[$olmrows OwnDevice]"} continue
            set mxid [join [lrange [split $k /] 1 end-1] /]
            if {![$self Serves [$self RuleOf $mxid] $mxid $d]} { return 1 }
        }
        # One its user's node lists no more, as it was last known.
        set gone [$olmrows by gone $fp]
        foreach k $gone {
            if {[dict getdef [$olmrows Get $k] trust ""] eq "blocked"} { return 1 }
        }
        if {[llength $known] || [llength $gone]} { return 0 }
        # One only a forward names, of a device we never saw: until its user's
        # node shows it, nothing but the forward says whose it is.
        return [$olmrows unowned $fp]
    }

    # The members' devices in one word (MatrixChatTrust).
    # (Kept a room, until a device comes, goes or changes its trust: the
    # chat list asks at each of its lines.)
    method ChatTrust {room} {
        set members [dict getdef [$olmrows Get room/$room] members {}]
        lassign [dict getdef $Trusts $room {}] serial of trust
        set now [$olmrows trustSerial]
        if {$serial eq $now && $of eq $members} { return $trust }
        set trust [$self ReckonTrust $room]
        dict set Trusts $room [list $now $members $trust]
        return $trust
    }

    method ReckonTrust {room} {
        set v 0
        set u 0
        set me [$olmrows OwnMxid]
        foreach m [Members [$olmrows Get room/$room]] {
            foreach {dev d} [$olmusers DevicesOf $m] {
                if {$m eq $me && $dev eq [$olmrows OwnDevice]} continue
                if {$m eq $me} continue
                if {[$self DeviceVerified $m $dev]} { incr v } else { incr u }
            }
        }
        if {$v && !$u} { return verified }
        if {$v} { return mixed }
        return unverified
    }

    # Devices waiting for the user: a changed key, and a device not
    # verified of a user the user verified, or whose identity changed (it gets
    # no room key, PlanSession).
    method Attention {room} {
        set n 0
        set me [$olmrows OwnMxid]
        foreach m [Members [$olmrows Get room/$room]] {
            set devs [$olmusers DevicesOf $m]
            set rule [$self RuleOf $m $devs]
            foreach {dev d} $devs {
                if {$m eq $me && $dev eq [$olmrows OwnDevice]} continue
                if {[dict get $d trust] eq "blocked"} {
                    if {[dict get $d verified_by] eq ""} { incr n }
                } elseif {![$self Serves $rule $m $d]} {
                    incr n
                }
            }
        }
        return $n
    }

    # Whether the user verified the device DEV of MXID, and that still counts.
    method DeviceVerified {mxid dev} {
        expr {[$self TrustSaid $mxid [$olmrows Get device/$mxid/$dev]] eq "verified"}
    }

    # The trust of MXID's device of row D as it is told: one that was verified
    # and counts no more is `unverified`, as it gets no key for it.
    method TrustSaid {mxid d} {
        set trust [dict getdef $d trust unverified]
        if {$trust eq "verified" && ![$self Serves [expr {[$self Identity $mxid] eq "changed" ? "changed" : 1}] $mxid $d]} {
            return unverified
        }
        return $trust
    }

    # MXID himself, by his master key (ROW his user/ row, by a caller that has
    # it): `verified`; `changed`, where another master key of his was verified,
    # here or on another device of ours, or a device of his under another, and
    # the user has not taken this one as it is; else `unverified`. Reckoned of
    # the rows each time, so a store of an earlier version answers it too. Our own account's keys change by our
    # own hand (reset_cross_signing) and are judged by our seeds: never
    # `changed`.
    method Identity {mxid {row none}} {
        if {$row eq "none"} { set row [$olmrows Get user/$mxid] }
        if {[dict getdef $row verified 0]} { return verified }
        if {$row eq "" || $mxid eq [$olmrows OwnMxid]} { return unverified }
        set master [dict getdef $row master ""]
        if {[dict exists $row accepted] && [dict get $row accepted] eq $master} { return unverified }
        set was [dict getdef [$olmrows Get xsign_verified/$mxid] master [dict getdef $row was ""]]
        foreach k [list $was [dict getdef $row under ""]] { if {$k ne "" && $k ne $master} { return changed } }
        return unverified
    }

    # Which of MXID's devices a send gives the room key (and a line may come
    # from, untold): 0 all but the blocked, 1 the verified alone, `changed`
    # those alone that were verified since his master key changed. DEVS:
    # DevicesOf's list, by a caller that has it.
    method RuleOf {mxid {devs none}} {
        set me [$olmrows OwnMxid]
        set row [$olmrows Get user/$mxid]
        if {$mxid ne $me} {
            switch -- [$self Identity $mxid $row] {
                verified { return 1 }
                changed { return changed }
            }
        }
        if {$devs eq "none"} { set devs [$olmusers DevicesOf $mxid] }
        foreach {dev d} $devs {
            if {$mxid eq $me && $dev eq [$olmrows OwnDevice]} continue
            if {[dict get $d trust] eq "verified" && [$self Serves 1 $mxid $d]} { return 1 }
        }
        # (The one verified is gone.)
        if {$mxid ne $me && [dict exists $row under] && [dict get $row under] eq [dict getdef $row master ""]} { return 1 }
        return 0
    }

    # Whether RULE (RuleOf's word of MXID) gives the key to his device of row D.
    # One verified by itself counts under the master key he had then alone
    # (a row of an earlier version, which does not say, while he has not changed).
    method Serves {rule mxid d} {
        set trust [dict getdef $d trust ""]
        if {$trust eq "blocked"} { return 0 }
        if {$rule eq "0"} { return 1 }
        if {$trust ne "verified"} { return 0 }
        if {$mxid eq [$olmrows OwnMxid]} { return 1 }
        if {[dict get $d verified_by] eq "master" || ![dict exists $d under]} { return [expr {$rule ne "changed"}] }
        expr {[dict get $d under] eq [dict getdef [$olmrows Get user/$mxid] master ""]}
    }

    # A call's media key goes to each device of the call, verified or not, as
    # the call says which it is (megolm-0 9); not to a blocked one, nor to
    # one of a user whose identity changed that a line would leave out too.
    method CallKeyGoes {mxid dev} {
        set d [$olmrows Get device/$mxid/$dev]
        if {[dict getdef $d trust ""] eq "blocked"} { return 0 }
        expr {[$self Identity $mxid] ne "changed" || [$self Serves changed $mxid $d]}
    }

    # The row D of MXID's device as the user has just verified it, in itself: the
    # word is given under the master key he has now.
    method Vouched {mxid d} {
        if {$mxid eq [$olmrows OwnMxid]} { return $d }
        dict replace $d under [dict getdef [$olmrows Get user/$mxid] master ""]
    }

    # MXID's row once a device of his is verified under his master key, or the
    # verification of one is taken back: what a device that left said of him
    # says that one, or nobody any more.
    method VouchedOps {mxid} {
        set row [$olmrows Get user/$mxid]
        if {![dict exists $row under] || [dict get $row under] ne [dict getdef $row master ""]} { return {} }
        list [$olmrows PutOp user/$mxid [dict remove $row under]]
    }

    # The user takes MXID's new master key KEY as it is, with nothing compared:
    # he is as one never verified, his devices get keys again, and whatever was
    # verified of him before counts no more (a device verified since is under no
    # key then). Of this key alone: what was verified stays on file, so the next
    # one is told as this was.
    method accept_identity {args} {
        set mxid [dict get $args -mxid]
        set key [regsub -all {[\s=]} [dict get $args -master_key] ""]
        set user [$olmrows Get user/$mxid]
        set master [dict getdef $user master ""]
        if {$user ne "" && $key ne $master} {
            return -code error -errorcode {MATRIX KEY_MISMATCH} "$mxid has another master key than the one accepted"
        }
        if {$user ne "" && [dict exists $user accepted] && [dict get $user accepted] eq $master
                && [$self Identity $mxid] eq "unverified"} { return "" }
        if {[$self Identity $mxid] ne "changed"} {
            return -code error -errorcode {MATRIX NOT_CHANGED} "the identity of $mxid has not changed"
        }
        set user [dict replace $user accepted $master]
        if {[dict getdef $user under ""] eq $master} { dict unset user under }
        set ops [list [$olmrows PutOp user/$mxid $user]]
        foreach k [concat [$olmrows Keys device/$mxid/*] [$olmrows Keys devgone/$mxid/*]] {
            set d [$olmrows Get $k]
            # (A row of an earlier version does not say: of before, then.)
            if {[dict getdef $d trust ""] eq "verified" && [dict getdef $d verified_by ""] ne "master"
                    && [dict getdef $d under $master] eq $master} { lappend ops [$olmrows PutOp $k [dict replace $d under -]] }
        }
        $olmrows commit $ops
        jlog inform "matrix: the new master key of $mxid taken as it is, not verified"
        $self UserTold $mxid
        return ""
    }

    # The hosts of the rooms MXID is in: who he is to us changed.
    method UserTold {mxid} {
        foreach room [$olmusers RoomsOf $mxid] {
            set jid [dict getdef [$olmrows Get room/$room] jid ""]
            if {$jid eq ""} continue
            $client emit matrix <Members> -jid $jid
            $matrix EmitState $jid
        }
    }

    # 1 when the user verified MXID, now or before its master key changed:
    # its master key, or any device of it (a
    # SAS, a chain, a bound OMEMO device, by hand). Our own user by another
    # device of ours verified alone: holding our own seeds is no decision of
    # the user's, as OMEMO's own devices stay trusted blind until the user
    # verifies one of them (omemo Usable). DEVS: DevicesOf's list, by a
    # caller that has it.
    method UserVerified {mxid {devs none}} { expr {[$self RuleOf $mxid $devs] ne "0"} }

    method DeviceView {mxid dev d} {
        set b [$self BindingOf $mxid $dev]
        set d [$olmrows Get device/$mxid/$dev]
        dict create mxid $mxid device_id $dev name [dict getdef $d name ""] \
            ed25519 [dict get $d ed25519] curve25519 [dict get $d curve25519] \
            trust [$self TrustSaid $mxid $d] signed_by_ssk [dict get $d signed_by_ssk] \
            first_seen [dict getdef $d first_seen 0] last_used [dict getdef $d last_used 0] \
            omemo_device [dict get $b omemo_device] bound [dict get $b bound] gone 0 \
            compared [expr {$mxid eq [$olmrows OwnMxid] && ($dev eq [$olmrows OwnDevice] || [Compared $d])}]
    }

    method MemberView {mxid} {
        set devs {}
        foreach {dev d} [$olmusers DevicesOf $mxid] { lappend devs [$self DeviceView $mxid $dev $d] }
        set user [$olmrows Get user/$mxid]
        dict create mxid $mxid name "" verified [dict getdef $user verified 0] devices $devs \
            jid [$olmusers JidOf $mxid] identity [$self Identity $mxid $user] master_key [dict getdef $user master ""]
    }

    # The bindings of MXID's devices judged (BindingOf), their rows told
    # when a verdict changed a trust.
    method BindingsOf {mxid} {
        foreach {dev d} [$olmusers DevicesOf $mxid] { $self BindingOf $mxid $dev }
    }

    # {OMEMO_DEVICE ITS_TRUST ITS_VERIFIED} of the OMEMO device that DEV's
    # binding, checked both ways, names; {} for none, or one whose key is not
    # here.
    method BoundTo {mxid dev} {
        set bind [dict getdef [$olmrows Get devx/$mxid/$dev] omemo {}]
        set d [$olmrows Get device/$mxid/$dev]
        set jid [$olmusers JidOf $mxid]
        set od [dict getdef $bind device ""]
        if {$d eq "" || $jid eq "" || ![$client has omemo] || ![string is wideinteger -strict $od] || $od <= 0
                || [catch {$client omemo MegolmIdentityOf $jid $od} idkey] || $idkey eq ""
                || [catch {
            ::tacky::olm verify [dict get $d ed25519] \
                [::tacky::xmpp::megolm::binding_ed_bytes $jid $od $idkey] [dict get $bind ed_sig]
            set v [$client omemo VoiceVouch $jid $od [::tacky::xmpp::megolm::binding_omemo_bytes $jid \
                $dev [dict get $d ed25519]] [binary decode base64 [dict get $bind sig]]]
        }] || [dict get $v verify] ne "ok"} { return {} }
        list $od [dict getdef $v trust ""] [dict getdef $v verified 0]
    }

    # A trust word WHAT (a method of omemo's) for the OMEMO device DEV of JID.
    # The word given here stands without it, but never without a trace: the
    # two would tell the user different things.
    method TellOmemo {what jid dev args} {
        if {[catch {$client omemo $what $jid $dev {*}$args} err]} {
            jlog warn "matrix: OMEMO device $dev of $jid did not follow ($what): $err"
        }
    }

    # The OMEMO key that device DEV's binding waited for was asked for.
    method BindingHeard {mxid dev} {
        $self BindingsOf $mxid
        if {[$olmrows Has device/$mxid/$dev] && [dict get [$self BindingOf $mxid $dev] bound]} { $olmusers MembersTold $mxid }
    }

    # Device DEV's binding checked both ways and, when it holds, one trust
    # decision made of the two: {omemo_device N bound 0|1}.
    method BindingOf {mxid dev} {
        set none [dict create omemo_device 0 bound 0]
        set bind [dict getdef [$olmrows Get devx/$mxid/$dev] omemo {}]
        set d [$olmrows Get device/$mxid/$dev]
        set jid [$olmusers JidOf $mxid]
        if {$bind eq "" || $d eq "" || $jid eq "" || ![$client has omemo]} { return $none }
        set od [dict getdef $bind device ""]
        if {![string is wideinteger -strict $od] || $od <= 0} { return $none }
        set unbound [dict create omemo_device $od bound 0]
        set idkey ""
        catch {set idkey [$client omemo MegolmIdentityOf $jid $od]}
        if {$idkey eq ""} {
            # Its OMEMO key is not here: asked (at most once a minute), and
            # the binding judged again when it came.
            catch {$client omemo VoiceVouch $jid $od "" "" [mymethod BindingHeard $mxid $dev]}
            return $unbound
        }
        if {[catch {
            ::tacky::olm verify [dict get $d ed25519] \
                [::tacky::xmpp::megolm::binding_ed_bytes $jid $od $idkey] [dict get $bind ed_sig]
            set v [$client omemo VoiceVouch $jid $od [::tacky::xmpp::megolm::binding_omemo_bytes $jid \
                $dev [dict get $d ed25519]] [binary decode base64 [dict get $bind sig]]]
        } err]} {
            jlog inform "matrix: the OMEMO binding of $mxid $dev does not hold: $err"
            return $unbound
        }
        if {[dict get $v verify] ne "ok"} { return $unbound }
        # One decision: a verified OMEMO device verifies this one; blocked
        # crosses both ways; this one verified (a SAS, a chain) verifies
        # the OMEMO device; a tap (`manual`) does too for a contact's, never
        # for one of the account's own, which only a comparison trusts
        # (OWN_VERIFY, since 1.4.0: MegolmVerified's COMPARED). A comparison of
        # our own device in OMEMO makes one trusted by hand a compared one.
        set trust [dict get $d trust]
        set by [dict get $d verified_by]
        set vouch [expr {$mxid eq [$olmrows OwnMxid] && [$client omemo OwnCompared $od] ? "omemo_compared" : "omemo"}]
        set otrust [dict getdef $v trust ""]
        if {$otrust in {untrusted compromised} && $trust ne "blocked"} {
            $self SetTrust $mxid $dev blocked omemo
        } elseif {[dict getdef $v verified 0] && ($trust eq "unverified"
                || ($vouch eq "omemo_compared" && $trust eq "verified" && ![Compared $d]))} {
            $self SetTrust $mxid $dev verified $vouch
        } elseif {$trust eq "verified" && ![dict getdef $v verified 0] && $by ni {omemo omemo_compared}} {
            $self TellOmemo MegolmVerified $jid $od [Compared $d]
        } elseif {$trust eq "blocked" && $by eq "user"} {
            $self TellOmemo MegolmBlocked $jid $od
        } elseif {$trust eq "verified" && ![dict getdef $v verified 0]} {
            $self SetTrust $mxid $dev unverified ""
        }
        dict create omemo_device $od bound 1
    }

    # A device's trust set, and told (<DeviceTrust>, <Members>, <State>).
    method SetTrust {mxid dev trust by} {
        set d [$olmrows Get device/$mxid/$dev]
        if {$d eq "" || ([dict get $d trust] eq $trust && [dict get $d verified_by] eq $by)} return
        # (Of a user whose identity changed OMEMO's word is no word on that.)
        set word [expr {$trust ne "blocked" && ($trust eq "verified" || [dict get $d trust] eq "verified")}]
        if {$trust ne "verified"} {
            dict unset d under
        } elseif {[dict get $d trust] ne $trust} {
            set d [if {[$self Identity $mxid] eq "changed"} {dict replace $d under -} else {$self Vouched $mxid $d}]
        }
        dict set d trust $trust
        dict set d verified_by $by
        $olmrows commit [list [$olmrows PutOp device/$mxid/$dev $d] {*}[if {$word} {$self VouchedOps $mxid}]]
        if {$trust eq "blocked"} { $olmusers DevicesChangedFor $mxid }
        $self TrustTold $mxid $dev $trust
    }

    method TrustTold {mxid dev trust} {
        $client emit matrix <DeviceTrust> -mxid $mxid -device $dev -trust $trust
        $self UserTold $mxid
    }

    method OnOmemoTrustEvent {args} { $self OnOmemoTrust [dict getdef $args -jid ""] }

    # OMEMO's trust of a device changed (omemo.tcl): the binding judged again.
    method OnOmemoTrust {jid} {
        if {[catch {jid norm [jid bare $jid]} b]} return
        set m [$olmusers MxidOfJid $b]
        if {$m ne "" && [$olmusers JidOf $m] eq $b} { $self BindingsOf $m }
    }

    # The user id of bare JID whose devices may be bound to its OMEMO
    # devices, 0 when none can be: the same for all of them.
    method MayBind {jid} {
        if {![$matrix Enabled] || [catch {jid norm [jid bare $jid]} b]} { return 0 }
        set m [$olmusers MxidOfJid $b]
        if {$m eq "" || [$olmusers JidOf $m] ne $b} { return 0 }
        return $m
    }

    # The device of bare JID's account bound to its OMEMO device OD ("" for
    # none): for omemo.tcl's rows.
    method BoundMegolm {jid od} {
        set m [$self MayBind $jid]
        if {$m eq "0"} { return "" }
        foreach k [lsort [$olmrows by omemo "$m $od"]] {
            set dev [lindex [split $k /] end]
            if {[dict get [$self BindingOf $m $dev] bound]} { return $dev }
        }
        return ""
    }

    # A notify: no reply (the schema's kind notify). `verified` alone is the
    # user's word (`manual`); with -compared_key, the Ed25519 key the user
    # compared, it is a comparison, for that key and no other. A device whose
    # codes were compared stays so when it is only marked again; any other
    # word ends it, and what has our signing key's signature does not give our
    # own device its trust back (TakeUserKeys).
    method trust {args} {
        set mxid [dict get $args -mxid]
        set dev [dict get $args -device]
        set t [dict get $args -trust]
        if {$t ni {verified unverified blocked}} {
            return -code error -errorcode {MATRIX ARG} "trust is verified, unverified or blocked"
        }
        set d [$olmrows Get device/$mxid/$dev]
        if {$d eq ""} { return -code error -errorcode {MATRIX NO_DEVICE} "no device $dev of $mxid" }
        set key [regsub -all {[\s=]} [dict getdef $args -compared_key ""] ""]
        if {$key ne "" && $t ne "verified"} {
            return -code error -errorcode {MATRIX ARG} "compared_key goes with trust verified alone"
        }
        if {$key ne "" && $key ne [dict get $d ed25519]} {
            return -code error -errorcode {MATRIX KEY_MISMATCH} "$dev of $mxid has another key than the one compared"
        }
        set own [expr {$mxid eq [$olmrows OwnMxid]}]
        set by [switch -- $t {
            blocked { string cat user }
            unverified { string cat [expr {$own ? "user" : ""}] }
            default {
                if {$key ne ""} {
                    string cat compared
                } elseif {[Compared $d]} {
                    dict get $d verified_by
                } elseif {$own && [TakenBack $d]} {
                    string cat remarked
                } else {
                    string cat manual
                }
            }
        }]
        # (A device that had no verification takes none back.)
        set word [expr {$t eq "verified" || ($t eq "unverified" && [dict get $d trust] eq "verified")}]
        set d [if {$t eq "verified"} {$self Vouched $mxid $d} else {dict remove $d under}]
        dict set d trust $t
        dict set d verified_by $by
        dict set d attention 0
        $olmrows commit [list [$olmrows PutOp device/$mxid/$dev $d] {*}[if {$word} {$self VouchedOps $mxid}]]
        # A device blocked no longer reads what follows: the sessions it had
        # rotate.
        if {$t eq "blocked"} { $olmusers DevicesChangedFor $mxid }
        # The bound OMEMO device follows the user's word (megolm-0 §8.3):
        # what it was decided to be is taken back first, or its own verdict
        # would undo the word given here.
        if {$t ne "blocked" && [set od [lindex [$self BoundTo $mxid $dev] 0]] ne ""} {
            $self TellOmemo MegolmUndecided [$olmusers JidOf $mxid] $od [expr {$t eq "verified"}]
        }
        $self BindingOf $mxid $dev
        # Told as it stands: a device whose OMEMO key changed stays blocked.
        $self TrustTold $mxid $dev [dict get [$olmrows Get device/$mxid/$dev] trust]
        return
    }

    method devices {args} {
        set mxid [dict get $args -mxid]
        set out {}
        foreach {dev d} [$olmusers DevicesOf $mxid] { lappend out [$self DeviceView $mxid $dev $d] }
        # The devices its node no longer lists, as they were last known.
        foreach k [$olmrows Keys devgone/$mxid/*] {
            set g [$olmrows Get $k]
            lappend out [dict create mxid $mxid device_id [lindex [split $k /] end] name "" \
                ed25519 [dict getdef $g ed25519 ""] curve25519 [dict getdef $g curve25519 ""] \
                trust [$self TrustSaid $mxid $g] signed_by_ssk 0 \
                first_seen [dict getdef $g first_seen 0] last_used [dict getdef $g last_used 0] \
                omemo_device 0 bound 0 gone 1 compared 0]
        }
        return $out
    }
}
namespace eval ::tacky_matrix_devicetrust { namespace path [list ::tacky_matrix {*}[namespace path]] }
