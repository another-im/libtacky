if 0 {
    tacky_matrix_verification - verifying a device or a user by comparing emoji
    (SAS, megolm-0 8.1): the part `verification`.

    The protocol is ::tacky::xmpp::matrix::sas (olm-protocol.tcl): a step takes
    the state and gives the next, with what is to be sent. Here is what
    stands around it: the open ones, the two roads an event takes (to one
    device, or as a line of the direct chat), who may begin one with us, the
    timeouts, and what a verification that went through makes trusted
    (SasApply).

    The face:
      verify_user, sas_accept, sas_match, sas_mismatch, sas_cancel   the host's
      SasToDevice TYPE SENDER CONTENT, SasRoom CHAT ROOM FACTS TYPE CONTENT
                             an event of one that came
      SasUnsent KEY WHY      an event of ours that could not go: it is over
      named KEY EVENT        our request in a chat has its event id
      minute NOW             the timeouts
      tellAll                each told to the host

    What it holds to: one is begun with us by ourselves, a contact or somebody
    in a room with us alone, a few at a time; a key is trusted that the other's
    MAC proved, never what a row holds by then, and a blocked device stays so.

    In memory alone. What it verified: device/, user/, xsign_verified/
    (rows.tcl's head).
}

tacky::type tacky_matrix_verification {
    option -client -readonly yes
    option -matrix -readonly yes
    option -rows -readonly yes
    option -todevices -readonly yes
    option -keyclaims -readonly yes
    option -olmdevice -readonly yes
    option -syncedkeys -readonly yes
    option -crosssigning -readonly yes
    option -olmusers -readonly yes
    option -devicetrust -readonly yes
    option -sendqueue -readonly yes

    variable client
    # The facade (matrix.tcl): everything of the module this part does not own.
    variable matrix
    # The module's rows (rows.tcl).
    variable olmrows
    # The part `sendqueue`.
    variable sendqueue
    # The part `devicetrust`.
    variable devicetrust
    # The part `users`.
    variable olmusers
    # The part `crosssign`.
    variable crosssigning
    # The part `secrets`.
    variable syncedkeys
    # The part `todevice`.
    variable todevices
    # The part `claims`.
    variable keyclaims
    # The part `device`.
    variable olmdevice

    # txn -> {s SAS-STATE mxid M device D transport T chat C}
    variable Sas {}

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set matrix $options(-matrix)
        set olmrows $options(-rows)
        set todevices $options(-todevices)
        set keyclaims $options(-keyclaims)
        set olmdevice $options(-olmdevice)
        set syncedkeys $options(-syncedkeys)
        set crosssigning $options(-crosssigning)
        set olmusers $options(-olmusers)
        set devicetrust $options(-devicetrust)
        set sendqueue $options(-sendqueue)
    }

    destructor {
        dict for {txn s} $Sas { catch {::tacky::xmpp::matrix::sas free [dict get $s s]} }
    }

    # Our keys a .mac covers, and the peer's we check theirs against.
    method OurSasKeys {} {
        set id [::tacky::olm account identity [$olmdevice Acc]]
        set out [dict create ed25519:[$olmrows OwnDevice] [dict get $id ed25519]]
        set pub [dict getdef [$crosssigning XsignPublic] master ""]
        if {$pub ne ""} { dict set out ed25519:$pub $pub }
        return $out
    }

    method TheirSasKeys {mxid dev} {
        set out [dict create]
        set d [$olmrows Get device/$mxid/$dev]
        if {$d ne ""} { dict set out ed25519:$dev [dict get $d ed25519] }
        set m [dict getdef [$olmrows Get user/$mxid] master ""]
        if {$m ne ""} { dict set out ed25519:$m $m }
        return $out
    }

    # The SAS's facts as the wire carries them (MatrixSas, <Sas>).
    method SasView {key} {
        set e [dict get $Sas $key]
        set d [::tacky::xmpp::matrix::sas describe [dict get $e s]]
        set stage [dict get $d stage]
        if {$stage eq "new"} { set stage requested }
        if {$stage eq "accepted"} { set stage started }
        set emoji {}
        foreach i [dict get $d emoji] {
            lassign [lindex $::tacky_calls::SAS_EMOJI $i] ch name
            lappend emoji [dict create emoji $ch name $name]
        }
        dict create txn $key mxid [dict get $e mxid] \
            device [dict get [dict get $e s] them device] stage $stage \
            emoji $emoji decimal [dict get $d decimal] reason [dict get $d code]
    }

    method EmitSas {key} {
        set v [$self SasView $key]
        $client emit matrix <Sas> -txn $key -mxid [dict get $v mxid] -device [dict get $v device] \
            -stage [dict get $v stage] -emoji [dict get $v emoji] -decimal [dict get $v decimal] \
            -reason [dict get $v reason]
    }

    # One step's answer: the state kept, its events sent, the user told.
    method SasStep {key r} {
        if {![dict exists $Sas $key]} return
        set before [dict get [dict get $Sas $key] s stage]
        dict set Sas $key s [dict get $r state]
        set e [dict get $Sas $key]
        foreach out [dict get $r out] {
            lassign $out etype content
            $self SasSend $e $etype $content
        }
        set after [dict get $e s stage]
        if {$before ne $after || [llength [dict get $r out]]} { $self EmitSas $key }
        if {$after eq "done" && ![dict getdef $e applied 0]} {
            dict set Sas $key applied 1
            $self SasApply $key
        }
        if {$after in {done cancelled}} {
            catch {::tacky::xmpp::matrix::sas free [dict get $e s]}
            if {![dict exists $Sas $key ended_at]} { dict set Sas $key ended_at [tacky::clock milliseconds] }
        }
    }

    method SasSend {e etype content} {
        set s [dict get $e s]
        if {[dict get $s transport] eq "to_device"} {
            $todevices ToDevice $etype [list [list [dict get $s them user] [dict get $s them device] $content]] \
                [mymethod SasToDeviceSent [dict get $e key] $etype]
            return
        }
        set chat [dict get $e chat]
        set oid [tacky::clock microseconds]
        $sendqueue Enqueue $chat [dict create kind event oid $oid type $etype content $content \
            sas [dict get $e key] with [dict get $e mxid]]
    }

    # FAILED the {mxid dev} our to-device verification event did not go to.
    method SasToDeviceSent {key etype failed} {
        if {![llength $failed] || $etype eq "m.key.verification.cancel"} return
        $self SasUnsent $key "no address for [lindex $failed 0]"
    }

    method SasFind {mxid txn} {
        dict for {key e} $Sas {
            if {[dict get $e s txn] eq $txn && [dict get $e mxid] eq $mxid} { return $key }
        }
        return ""
    }

    # Whether an incoming verification request of SENDER's under TXN is
    # taken: from ourselves, a user we share a room with or a contact, under a txn no
    # other verification here has (B21: it replaced that one), and while
    # SENDER has fewer than SAS_OPEN_USER open ones and all users fewer
    # than SAS_OPEN_MAX (AUDIT-B B17: a stranger's requests in a loop were
    # kept for ever, each taking the user's verification sheet over).
    method SasAdmit {sender txn} {
        if {[dict exists $Sas $txn]} { return 0 }
        if {![$olmusers Fellow $sender]} {
            jlog debug "matrix: a verification request from $sender, no contact sharing a room with us, ignored"
            return 0
        }
        set mine 0
        set all 0
        dict for {k e} $Sas {
            if {[dict get $e s stage] in {done cancelled}} continue
            incr all
            if {[dict get $e mxid] eq $sender} { incr mine }
        }
        if {$mine >= $::tacky::xmpp::client::matrix::SAS_OPEN_USER
                || $all >= $::tacky::xmpp::client::matrix::SAS_OPEN_MAX} {
            jlog inform "matrix: a verification request from $sender ignored: too many open"
            return 0
        }
        return 1
    }

    # A to-device verification event.
    method SasToDevice {etype sender content} {
        set txn [::tacky::xmpp::matrix::jval $content transaction_id]
        if {$txn eq ""} return
        set now [tacky::clock milliseconds]
        if {$etype eq "m.key.verification.request"} {
            if {[::tacky::xmpp::matrix::sas stale $content $now]} {
                jlog inform "matrix: a verification request from $sender too old or too far ahead (its timestamp), ignored"
                return
            }
            if {[$self SasFind $sender $txn] ne "" || ![$self SasAdmit $sender $txn]} return
            set dev [::tacky::xmpp::matrix::jval $content from_device]
            set s [::tacky::xmpp::matrix::sas new responder to_device $txn \
                [dict create user [$olmrows OwnMxid] device [$olmrows OwnDevice]] \
                [dict create user $sender device $dev] $now]
            dict set Sas $txn [dict create key $txn s $s mxid $sender chat "" applied 0]
            if {![$olmrows Has device/$sender/$dev]} { $olmusers Query [list $sender] ::tacky_matrix::Ignore }
            $self EmitSas $txn
            return
        }
        set key [$self SasFind $sender $txn]
        if {$key eq ""} return
        $self SasStep $key [::tacky::xmpp::matrix::sas receive [dict get $Sas $key s] $etype $content $now]
    }

    # An in-room verification event (in a DM: §3.4).
    method SasRoom {chat room f etype content} {
        set sender [dict get $f sender]
        if {$sender eq ""} return
        # Between XMPP accounts every event names its stanza (megolm-0 §6),
        # a field added under the verification's own content: the start
        # that both sides hash for the commitment is the content without
        # it (megolm-0 §8.1).
        if {[dict getdef $f native 0]} {
            set content [::tacky::xmpp::matrix::jdel $content net.process-one.xmpp-id]
        }
        if {$sender eq [$olmrows OwnMxid]} {
            $self SasOwnRoomEvent $etype $content
            return
        }
        set now [tacky::clock milliseconds]
        if {$etype eq "m.room.message"} {
            if {[::tacky::xmpp::matrix::jval $content to] ne [$olmrows OwnMxid]} return
            set txn [dict get $f id]
            if {$txn eq "" || [$self SasFind $sender $txn] ne "" || ![$self SasAdmit $sender $txn]} return
            set s [::tacky::xmpp::matrix::sas new responder room $txn \
                [dict create user [$olmrows OwnMxid] device [$olmrows OwnDevice]] \
                [dict create user $sender device [::tacky::xmpp::matrix::jval $content from_device]] $now]
            dict set Sas $txn [dict create key $txn s $s mxid $sender chat $chat applied 0]
            $self EmitSas $txn
            return
        }
        set txn [::tacky::xmpp::matrix::jval $content m.relates_to event_id]
        set key [$self SasFind $sender $txn]
        if {$key eq ""} return
        $self SasStep $key [::tacky::xmpp::matrix::sas receive [dict get $Sas $key s] $etype $content $now]
    }

    # An in-room verification event of our own account, from another of
    # our devices (every device of the account reads the chat, and each
    # took the request in): the request it answered (ready, start) or
    # ended (cancel, done) is over on this device, which never answered
    # it -- told as cancelled m.accepted or with the cancel's code, nothing
    # sent (the spec's "accepted elsewhere"). Until 1.3.1 the other
    # devices kept showing the request, and took the requester's start as
    # theirs.
    method SasOwnRoomEvent {etype content} {
        if {$etype ni {m.key.verification.ready m.key.verification.start
                m.key.verification.cancel m.key.verification.done}} return
        set dev [::tacky::xmpp::matrix::jval $content from_device]
        if {$dev ne "" && $dev eq [$olmrows OwnDevice]} return
        set txn [::tacky::xmpp::matrix::jval $content m.relates_to event_id]
        if {$txn eq ""} return
        dict for {key e} $Sas {
            set s [dict get $e s]
            if {[dict get $s txn] ne $txn || [dict get $s role] ne "responder"
                    || [dict get $s stage] ne "requested"} continue
            if {$etype eq "m.key.verification.cancel"} {
                set code [::tacky::xmpp::matrix::jval $content code]
                if {$code eq ""} { set code m.user }
                set r [::tacky::xmpp::matrix::sas elsewhere $s $code \
                    [::tacky::xmpp::matrix::jval $content reason]]
            } else {
                set r [::tacky::xmpp::matrix::sas elsewhere $s m.accepted "answered on another device"]
            }
            $self SasStep $key $r
        }
    }

    # A verification event of ours that could not go (no chat to carry it,
    # no address for the peer): the verification ends here, cancelled with
    # why, so neither the host nor the user waits for an answer that the
    # peer was never asked for. Nothing more is sent.
    method SasUnsent {key why} {
        if {![dict exists $Sas $key]} return
        set s [dict get $Sas $key s]
        if {[dict get $s stage] in {done cancelled}} return
        jlog inform "matrix: a verification event for [dict get $Sas $key mxid] could not be sent: $why"
        dict set s stage cancelled
        dict set s code m.user
        dict set s reason "not sent: $why"
        dict set s by us
        $self SasStep $key [dict create state $s out {}]
    }

    # A verification done: what its MACs proved, trusted.
    method SasApply {key} {
        set e [dict get $Sas $key]
        set s [dict get $e s]
        set mxid [dict get $e mxid]
        set dev [dict get $s them device]
        set ops {}
        set user [$olmrows Get user/$mxid]
        set masterOk 0
        set macd [dict getdef $s their_keys {}]
        set told {}
        foreach kid [dict get $s verified] {
            set id [string range $kid 8 end]
            if {$id eq $dev} {
                set d [$olmrows Get device/$mxid/$dev]
                # The key the MACs proved, not whatever the row holds now: a
                # key changed under the device id meanwhile stays blocked
                # (AUDIT-B B12).
                if {$d ne "" && [dict get $d ed25519] ne [dict getdef $macd $kid ""]} {
                    jlog inform "matrix: $mxid $dev changed its key during the verification; not verified"
                    set d ""
                }
                if {$d ne ""} {
                    if {[dict get $d trust] ne "verified"} { lappend told $dev }
                    set d [$devicetrust Vouched $mxid $d]
                    dict set d trust verified
                    dict set d verified_by sas
                    dict set d attention 0
                    lappend ops [$olmrows PutOp device/$mxid/$dev $d] {*}[$devicetrust VouchedOps $mxid]
                }
            } elseif {$id eq [dict getdef $user master ""] && [dict getdef $macd $kid ""] eq $id} {
                set masterOk 1
            }
        }
        if {$masterOk} {
            set user [dict remove $user accepted was told under]
            dict set user verified 1
            lappend ops [$olmrows PutOp user/$mxid $user]
            foreach {d rec} [$olmusers DevicesOf $mxid] {
                if {[dict get $rec signed_by_ssk] && [dict get $rec trust] ne "blocked" && ![TakenBack $rec]} {
                    if {[dict get $rec trust] ne "verified" && $d ni $told} { lappend told $d }
                    dict set rec trust verified
                    dict set rec verified_by master
                    lappend ops [$olmrows PutOp device/$mxid/$d $rec]
                }
            }
            set xs [$olmrows Get xsign]
            set rec [dict create master [dict get $user master] signed "" ts [tacky::clock microseconds]]
            if {$xs ne "" && [dict getdef $user master_json ""] ne ""} {
                catch {
                    dict set rec signed [::tacky::xmpp::matrix::jtext [::tacky::xmpp::matrix::sign_master \
                        $xs [$olmrows OwnMxid] [::tacky::xmpp::matrix::jparse [dict get $user master_json]]]]
                }
            }
            lappend ops [$olmrows PutOp xsign_verified/$mxid $rec]
        }
        $olmrows commit $ops
        if {$masterOk} { $syncedkeys VerifiedChanged $mxid }
        foreach d $told { $client emit matrix <DeviceTrust> -mxid $mxid -device $d -trust verified }
        # A bound OMEMO device is verified with it (megolm-0 §8.3).
        $devicetrust BindingsOf $mxid
        foreach room [$olmusers RoomsOf $mxid] {
            set jid [dict getdef [$olmrows Get room/$room] jid ""]
            if {$jid eq ""} continue
            $client emit matrix <Members> -jid $jid
            $matrix EmitState $jid
        }
    }

    method SasOr {txn} {
        if {![dict exists $Sas $txn]} {
            return -code error -errorcode {MATRIX NO_SAS} "no verification $txn"
        }
        dict get $Sas $txn s
    }

    method verify_user {args} {
        set mxid [dict get $args -mxid]
        set dev [dict getdef $args -device ""]
        set now [tacky::clock milliseconds]
        set us [dict create user [$olmrows OwnMxid] device [$olmrows OwnDevice]]
        if {$dev ne ""} {
            # Their keys asked meanwhile: the MACs are checked against them.
            if {![$olmrows Has device/$mxid/$dev]} { $olmusers Query [list $mxid] ::tacky_matrix::Ignore }
            set txn [::tacky::xmpp::matrix::txn_id]
            set s [::tacky::xmpp::matrix::sas new requester to_device $txn $us \
                [dict create user $mxid device $dev] $now]
            dict set Sas $txn [dict create key $txn s $s mxid $mxid chat "" applied 0]
            $self SasStep $txn [::tacky::xmpp::matrix::sas request $s]
            return [$self SasView $txn]
        }
        # In the DM with them.
        set chat ""
        foreach k [$olmrows Keys room/*] {
            set r [$olmrows Get $k]
            if {[dict getdef $r direct 0] && [dict getdef $r encrypted 0]
                    && [dict exists [dict getdef $r members {}] $mxid]} {
                set chat [dict get $r jid]
                break
            }
        }
        if {$chat eq "" && [$olmusers IsNativeUser $mxid]} {
            # An XMPP account with no Megolm chat between us: to its device
            # that is here now, else the one last heard of (megolm-0 §8.1).
            set pick ""
            set best -1
            foreach {dv d} [$olmusers DevicesOf $mxid] {
                if {[dict get $d trust] eq "blocked"} continue
                set score [expr {[dict getdef $d last_used 0] / 1000 + ([$keyclaims FullJidOf $mxid $dv] ne "" ? 4000000000000 : 0)}]
                if {$score > $best} { set best $score; set pick $dv }
            }
            if {$pick eq ""} {
                return -code error -errorcode {MATRIX NO_DEVICE} "$mxid has no device to verify"
            }
            return [$self verify_user -mxid $mxid -device $pick]
        }
        if {$chat eq ""} {
            return -code error -errorcode {MATRIX NO_CHAT} "no direct chat with $mxid"
        }
        set key [::tacky::xmpp::matrix::txn_id]
        set s [::tacky::xmpp::matrix::sas new requester room "" $us [dict create user $mxid device ""] $now]
        dict set Sas $key [dict create key $key s $s mxid $mxid chat $chat applied 0]
        $self SasStep $key [::tacky::xmpp::matrix::sas request $s]
        return [$self SasView $key]
    }

    method sas_accept {args} {
        set txn [dict get $args -txn]
        set s [$self SasOr $txn]
        $self SasStep $txn [::tacky::xmpp::matrix::sas ready $s]
        return ""
    }

    method sas_match {args} {
        set txn [dict get $args -txn]
        set s [$self SasOr $txn]
        set e [dict get $Sas $txn]
        set theirs [$self TheirSasKeys [dict get $e mxid] [dict get $s them device]]
        $self SasStep $txn [::tacky::xmpp::matrix::sas mac $s [$self OurSasKeys] $theirs]
        return ""
    }

    method sas_mismatch {args} {
        set txn [dict get $args -txn]
        set s [$self SasOr $txn]
        $self SasStep $txn [::tacky::xmpp::matrix::sas cancel $s m.mismatched_sas "the emoji did not match"]
        return ""
    }

    method sas_cancel {args} {
        set txn [dict get $args -txn]
        set s [$self SasOr $txn]
        $self SasStep $txn [::tacky::xmpp::matrix::sas cancel $s m.user "cancelled by the user"]
        return ""
    }

    # Our request KEY, sent as a line, has the event id EVID: its transaction's
    # from now on.
    method named {key evid} {
        if {[dict exists $Sas $key] && [dict get $Sas $key s txn] eq ""} { dict set Sas $key s txn $evid }
    }
    method tellAll {} { dict for {k e} $Sas { $self EmitSas $k } }

    method minute {now} {
        # SAS timeouts; one ended SAS_KEEP_MS ago is forgotten, as is one
        # over and past its time (any peer may start one, so they must not
        # pile up).
        dict for {txn s} $Sas {
            if {[dict exists $s ended_at]} {
                if {$now - [dict get $s ended_at] >= $::tacky::xmpp::client::matrix::SAS_KEEP_MS} {
                    dict unset Sas $txn
                }
                continue
            }
            # One verification failing here (its cancel not written) stops
            # neither the others' timeouts nor the next tick.
            if {[catch {$self SasStep $txn [::tacky::xmpp::matrix::sas tick [dict get $s s] $now]} err]} {
                jlog warn "matrix: a verification's timeout: $err"
            }
            if {![dict exists $Sas $txn]} continue
            set st [dict get $Sas $txn s]
            if {[dict get $st stage] in {done cancelled} && $now >= [dict get $st deadline]} {
                dict unset Sas $txn
            }
        }
    }
}
namespace eval ::tacky_matrix_verification { namespace path [list ::tacky_matrix {*}[namespace path]] }
