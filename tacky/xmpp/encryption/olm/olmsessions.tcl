if 0 {
    tacky_matrix_olmsessions - our Olm sessions with single devices: the part
    `olmsessions`.

    What goes to one device goes through its session: made from a one-time key
    claimed for it (EnsureOlm), or by its own first message; the newest
    used, at most OLM_MAX kept. A session moves with every message, and its row is
    in the store before what it sealed goes out, and together with what the
    message it opened brings (rows.tcl, the bracket).

    The face:
      SendOlm DEVS TYPE CONTENT CMD   sealed to each device, sessions made first;
                             CMD hears those it did not reach
      EnsureOlm DEVS CMD     sessions made; CMD hears the devices without one
      OnOlm SENDER CONTENT KEY   a sealed message that came: opened, and what it
                             says handed on (the facade's OlmSays); "wait" when
                             its sender's keys are read first

    What it holds to: a message is opened for a device of its sender alone; one
    taken again makes no session; one that does not open costs no session we
    have, and makes a new one once an hour a device at most.

    In the store: the rows olm/<curve>/<sid> (rows.tcl's head).
}

tacky::type tacky_matrix_olmsessions {
    option -client -readonly yes
    option -matrix -readonly yes
    option -rows -readonly yes
    option -keypool -readonly yes
    option -keyclaims -readonly yes
    option -olmdevice -readonly yes
    option -todevices -readonly yes
    option -olmusers -readonly yes

    # The facade (matrix.tcl): everything of the module this part does not own.
    variable matrix
    # The module's rows (rows.tcl).
    variable olmrows
    # The part `users`.
    variable olmusers
    # The part `todevice`.
    variable todevices
    # The part `device`.
    variable olmdevice
    # The part `pool`.
    variable keypool
    # The part `claims`.
    variable keyclaims

    # curve key -> when Unwedge last made a session with it
    variable Unwedged {}

    constructor args {
        $self configurelist $args
        set matrix $options(-matrix)
        set olmrows $options(-rows)
        set keypool $options(-keypool)
        set keyclaims $options(-keyclaims)
        set olmdevice $options(-olmdevice)
        set todevices $options(-todevices)
        set olmusers $options(-olmusers)
    }

    # The newest Olm session with the device of curve key CURVE: {key handle}
    # or {} (the caller frees the handle).
    method OlmSession {curve} {
        set best ""
        set bestAt -1
        foreach k [$olmrows Keys olm/$curve/*] {
            set at [dict getdef [$olmrows Get $k] last_used 0]
            if {$at > $bestAt} { set best $k; set bestAt $at }
        }
        if {$best eq ""} { return {} }
        if {[catch {::tacky::olm session from_bytes [binary decode base64 [dict get [$olmrows Get $best] pickle]]} h]} {
            return {}
        }
        list $best $h
    }

    method SessionOp {key h mxid dev} {
        set rec [$olmrows Get $key]
        dict set rec pickle [binary encode base64 [::tacky::olm session to_bytes $h]]
        dict set rec mxid $mxid
        dict set rec device $dev
        dict set rec last_used [tacky::clock milliseconds]
        $olmrows PutOp $key $rec
    }

    # Olm-encrypt TYPE CONTENT for the device (mxid, dev) we hold a session
    # with: {key ciphertext-object-entry} or "" when there is none.
    # OPSVAR given: the ratchet's op is left there for the caller, who stores
    # it before the message goes.
    method OlmEncryptFor {mxid dev etype content {opsVar ""}} {
        set d [$olmrows Get device/$mxid/$dev]
        if {$d eq ""} { return "" }
        set curve [dict get $d curve25519]
        set s [$self OlmSession $curve]
        if {![llength $s]} { return "" }
        lassign $s key h
        set id [::tacky::olm account identity [$olmdevice Acc]]
        set plain [::tacky::xmpp::matrix::olm_wrap [$olmrows OwnMxid] [dict get $id ed25519] \
            $mxid [dict get $d ed25519] $etype $content]
        set enc [::tacky::olm session encrypt $h [encoding convertto utf-8 $plain]]
        set op [$self SessionOp $key $h $mxid $dev]
        ::tacky::olm session free $h
        if {$opsVar ne ""} {
            upvar 1 $opsVar ops
            lappend ops $op
        } else {
            $olmrows commit [list $op]
        }
        ::tacky::xmpp::matrix::olm_event [dict get $id curve25519] $curve \
            [dict get $enc type] [dict get $enc body]
    }

    # Sessions with every device of DEVS ({mxid dev ...}) we have none with,
    # from claimed keys; CMD hears the devices still without one.
    method EnsureOlm {devs cmd} {
        set need {}
        foreach {m d} $devs {
            set dev [$olmrows Get device/$m/$d]
            if {$dev eq ""} continue
            if {![llength [$olmrows Keys olm/[dict get $dev curve25519]/*]]} { lappend need $m $d }
        }
        if {![llength $need]} { {*}$cmd {}; return }
        $keyclaims Claim $need [mymethod OnEnsureClaimed $need $cmd]
    }

    method OnEnsureClaimed {need cmd claimed {got {}}} {
        set ops {}
        set curves {}
        foreach c [lrange $claimed 0 $::tacky::xmpp::client::matrix::OLM_SLICE-1] {
            lassign $c m d key
            set dev [$olmrows Get device/$m/$d]
            if {$dev eq "" || [catch {::tacky::olm session outbound [$olmdevice Acc] [dict get $dev curve25519] $key} h]} {
                if {$dev eq ""} { set h "the device is gone" }
                jlog inform "matrix: no Olm session with $m $d: $h"
                continue
            }
            set sid [::tacky::olm session id $h]
            lappend ops [$self SessionOp olm/[dict get $dev curve25519]/$sid $h $m $d]
            ::tacky::olm session free $h
            lappend curves [dict get $dev curve25519]
            dict set got $m/$d 1
        }
        if {[llength $ops]} { $olmrows commit $ops }
        foreach curve $curves { $self PruneOlm $curve }
        set claimed [lrange $claimed $::tacky::xmpp::client::matrix::OLM_SLICE end]
        if {[llength $claimed]} {
            $matrix LaterDo [mymethod OnEnsureClaimed $need $cmd $claimed $got]
            return
        }
        set missing {}
        foreach {m d} $need {
            if {![dict exists $got $m/$d]} { lappend missing $m $d }
        }
        {*}$cmd $missing
    }

    # TYPE CONTENT to every device in DEVS ({mxid dev ...}) Olm-encrypted;
    # sessions made first. CMD hears the devices with no Olm session to
    # reach them by, and those whose <to-device/> the gateway refused.
    method SendOlm {devs etype content cmd} {
        $self EnsureOlm $devs [mymethod OnSendOlmReady $devs $etype [$matrix Hold $content] $cmd]
    }

    # TOK holds the content (Hold). More devices than OLM_SLICE are gone
    # through in slices, the event loop free between them (a room of five
    # hundred with two devices each stopped it for over a second): UNREACHED
    # and FAILED are those of the slices before. A slice's ratchets are
    # stored in one commit, before its messages go. The stream lost on the
    # way (another Stream), those left count as failed.
    method OnSendOlmReady {devs etype tok cmd missing} {
        set skip [dict create]
        foreach {m d} $missing { dict set skip $m/$d 1 }
        set left {}
        foreach {m d} $devs { if {![dict exists $skip $m/$d]} { lappend left $m $d } }
        $self OlmSlice $left $etype $tok $cmd [$matrix Stream] $missing {}
    }

    method OlmSlice {devs etype tok cmd gen unreached failed} {
        if {$gen != [$matrix Stream]} {
            lappend failed {*}$devs
            set devs {}
        }
        set n [expr {2 * $::tacky::xmpp::client::matrix::OLM_SLICE}]
        set content [$matrix Peek $tok]
        set msgs {}
        set ops {}
        foreach {m d} [lrange $devs 0 $n-1] {
            set ev [$self OlmEncryptFor $m $d $etype $content ops]
            if {$ev eq ""} {
                lappend unreached $m $d
                continue
            }
            lappend msgs [list $m $d $ev]
        }
        # (An answer to an Olm message still being taken goes on the session it
        # came on: what that moved is stored with it, not after it.)
        if {[llength $ops]} { $olmrows commitAlong $ops }
        if {[llength $msgs]} { lappend failed {*}[$todevices ToDeviceNative m.room.encrypted $msgs] }
        set devs [lrange $devs $n end]
        if {[llength $devs]} {
            $matrix LaterDo [mymethod OlmSlice $devs $etype $tok $cmd $gen $unreached $failed]
            return
        }
        $matrix Take $tok
        if {$cmd ne ""} { {*}$cmd $unreached $failed }
    }

    # An Olm message: the session found (or made from a pre-key message),
    # the five checks, then the plaintext's type.
    method OnOlm {sender content {key ""}} {
        set id [::tacky::olm account identity [$olmdevice Acc]]
        set ours [dict get $id curve25519]
        set b [::tacky::xmpp::matrix::olm_body $content $ours]
        set sk [dict get $b sender_key]
        set found [$olmusers DeviceByCurve $sender $sk]
        if {![llength $found]} {
            # A device we have not seen: its keys first, then the message.
            $olmusers Query [list $sender] [mymethod OnOlmQueried $sender $content $key]
            return [expr {$key ne "" ? "wait" : ""}]
        }
        $self OpenOlm $sender $content $b $found $key
        return
    }

    method OnOlmQueried {sender content key ok} {
        # Done already (a second answer after a reconnect took it again).
        if {$key ne "" && ![$olmrows Has $key]} return
        if {!$ok && $key ne ""} {
            # The keys could not be asked: the item stays for the next try.
            jlog inform "matrix: an Olm message from $sender waits: its sender's keys were not answered"
            $todevices SetAside $sender
            $todevices AsideTrim
            return
        }
        if {[catch {$self OlmQueried $sender $content $key} err]} {
            jlog inform "matrix: an Olm message from $sender dropped: $err"
        }
        $todevices ItemDone $key $sender
    }

    method OlmQueried {sender content key} {
        set id [::tacky::olm account identity [$olmdevice Acc]]
        set b [::tacky::xmpp::matrix::olm_body $content [dict get $id curve25519]]
        set found [$olmusers DeviceByCurve $sender [dict get $b sender_key]]
        if {![llength $found]} {
            jlog inform "matrix: an Olm message from an unknown device of $sender dropped"
            return
        }
        $self OpenOlm $sender $content $b $found $key
    }

    # KEY is its inbox/ row, "" for none.
    method OpenOlm {sender content b found {key ""}} {
        lassign $found dev d
        set sk [dict get $b sender_key]
        set id [::tacky::olm account identity [$olmdevice Acc]]
        set plain ""
        set spent ""
        set ops {}
        # Every session we hold with that key, newest first.
        set keys [lsort -command [mymethod ByUse] [$olmrows Keys olm/$sk/*]]
        foreach k $keys {
            if {[catch {::tacky::olm session from_bytes [binary decode base64 [dict get [$olmrows Get $k] pickle]]} h]} continue
            if {![catch {::tacky::olm session decrypt $h [dict get $b type] [dict get $b body]} p]} {
                set plain $p
                lappend ops [$self SessionOp $k $h $sender $dev]
                ::tacky::olm session free $h
                break
            }
            ::tacky::olm session free $h
        }
        if {$plain eq "" && [dict get $b type] == 0} {
            if {![catch {::tacky::olm session inbound [$olmdevice Acc] $sk [dict get $b body]} r]} {
                set h [dict get $r session]
                set sid [::tacky::olm session id $h]
                if {[$olmrows Has olm/$sk/$sid]} {
                    # A pre-key message taken before, again (under the
                    # fallback key, which stays): a replay, and the session
                    # it would make is the one we hold, from its start.
                    ::tacky::olm session free $h
                    jlog inform "matrix: a pre-key message from $sender $dev replayed; dropped"
                    return
                }
                set plain [dict get $r plaintext]
                # The one-time key consumed: the account and the session in
                # one transaction (the OMEMO rule).
                lappend ops [$olmdevice AccountOp] [$self SessionOp olm/$sk/$sid $h $sender $dev]
                ::tacky::olm session free $h
                # Its pool item, if it is still there, goes (megolm-0 §4.1).
                set spent [::tacky::xmpp::matrix::prekey_one_time_key [dict get $b body]]
                lappend ops {*}[$keypool PoolUsedOps $spent] {*}[$keyclaims LiveUsedOps $spent]
            }
        }
        if {$plain eq ""} {
            # Nothing opens it (a duplicate, a replayed pre-key message,
            # garbage): a new session announced with m.dummy (the spec's
            # unwedging), at most once an hour a device; the sessions we
            # hold stay, as one message anyone can forge must not cost the
            # ones the peer still sends on (AUDIT-B B11).
            if {[llength $ops]} { $olmrows commit $ops }
            jlog inform "matrix: an Olm message from $sender $dev does not decrypt"
            $self Unwedge $sender $dev $sk
            return
        }
        # The ratchet, and what the message brought, in one commit (rule 5): a
        # device that dies between two would have moved past a room key it
        # does not have, its message in the inbox opening no more. That row
        # goes with it: found again, it would read as a broken session.
        if {$key ne "" && [$olmrows Has $key]} { lappend ops [$olmrows DelOp $key] }
        $olmrows along $ops
        try {
            $matrix OlmSays $sender $dev $d $plain $id
        } finally {
            $olmrows alongEnd
            $keypool PoolUsed $spent
            $self PruneOlm $sk
        }
    }

    # A new Olm session with (MXID, DEV) of curve key CURVE, from a claimed
    # key, announced with m.dummy; once an hour a device at most.
    method Unwedge {mxid dev curve} {
        set now [tacky::clock milliseconds]
        if {$now - [dict getdef $Unwedged $curve 0] < $::tacky::xmpp::client::matrix::UNWEDGE_MS} return
        dict set Unwedged $curve $now
        set devs [list $mxid $dev]
        $keyclaims Claim $devs [mymethod OnEnsureClaimed $devs \
            [mymethod OnSendOlmReady $devs m.dummy [$matrix Hold [::tacky::xmpp::matrix::jobj]] ""]]
    }

    # The Olm sessions with the device of CURVE beyond the OLM_MAX most
    # recently used go (AUDIT-B B19: every pre-key message that opened none
    # made one more, and each message tried them all).
    method PruneOlm {curve} {
        set keys [lsort -command [mymethod ByUse] [$olmrows Keys olm/$curve/*]]
        set extra [lrange $keys $::tacky::xmpp::client::matrix::OLM_MAX end]
        if {![llength $extra]} return
        $olmrows commit [lmap k $extra { $olmrows DelOp $k }]
    }

    method ByUse {a b} {
        expr {[dict getdef [$olmrows Get $b] last_used 0] - [dict getdef [$olmrows Get $a] last_used 0]}
    }
}
namespace eval ::tacky_matrix_olmsessions { namespace path [list ::tacky_matrix {*}[namespace path]] }
