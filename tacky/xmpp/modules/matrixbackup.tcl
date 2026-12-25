# tacky_matrixbackup - server-side key backup for the account's Matrix
# chats (since 1.3.0): Matrix's m.megolm_backup.v1.curve25519-aes-sha2 on the
# device, through the account's Matrix gateway (megolm-0 10's <backup/>
# under https://ns.another.im/megolm/0), which proxies the homeserver's
# /room_keys API (the iqs as docs/protocol/matrix-e2e-0.md, "Key backup",
# has them). Owned by the matrix module (matrix.tcl's component Backup, as
# matrixcall.tcl's driver is), which hands it every inbound Megolm session it
# stores (Noted) and every placeholder it asks a key for (Wanted), and
# carries its key in the seeds' sync store entry (SealedNode, TakeSealed).
#
# What it does. Every inbound Megolm session the device holds, but those of
# rooms between XMPP accounts (matrix.tcl XmppRoom), is exported at
# its first known index, encrypted to the backup's Curve25519 public key
# (tacky::olm backup encrypt: libolm's PkEncryption) and put on the gateway
# in batches of at most CHUNK_MAX bytes of JSON; the backup's private key
# lives on the device and travels to the account's other devices only
# sealed, inside the seeds' entry of the sync store's secret tier (key
# matrix-secrets, sealed to the own devices the user verified, as the
# cross-signing seeds are; the matrix-secrets/0 item before 1.4.0), or
# as the recovery key the user writes down (backup_recovery_key). A device
# that holds the key restores every session of the rooms it knows from the
# backup once per backup version, and asks the backup for the session of
# each placeholder that waits for its key; a session so restored is taken as
# a forwarded room key is (matrix OnRoomKey ... 1), its session id checked
# against its key, its placeholders decrypted in place.
#
# The sessions of chats between XMPP accounts are Megolm's too, and never go
# there, nor is the gateway asked for one: a room's id is reckoned from the
# addresses of who is in it (megolm-0 5), and a homeserver learns nothing of
# who writes to whom outside Matrix. What an older version put up stays: no
# version is deleted or replaced for it, as another client of the user may
# have its only keys there. The user who asks for a restore gets it back
# too, when the backup holds more than the Matrix rooms gave (RestoreMore).
#
# On by default while Matrix E2EE is (matrix_e2e_enabled), as Element has
# it (ROBOTS.md Decisions, "Matrix key backup"): a cross-signed device that
# finds no backup on the gateway and has read the account's seeds' entry makes
# one (a fresh key, the version's auth_data signed by the account's master
# key) and seals its key; a device that finds a backup whose key it does not
# hold waits for the sealed key or the typed recovery key and never replaces
# another's backup on its own. backup_disable deletes the version on the
# gateway and seals the word "off" in its place, so no device of the account
# makes another until backup_enable. No setting of its own.
#
# A gateway without the feature answers feature-not-implemented (or
# service-unavailable): the state is `unavailable` until the next session,
# and nothing else is asked of it.
#
# Wire methods (schema module `matrix`; matrix.tcl's backup_* call Status,
# Enable, Disable, RecoveryKey and RestoreVerb here):
#   backup_status               -> MatrixBackupStatus
#   backup_enable               a backup made (or the one whose key is held resumed)
#   backup_disable              the version deleted, the key forgotten, "off" sealed
#   backup_recovery_key         -> the recovery key (base58, groups of four)
#   backup_restore ?-recovery_key K?   every session of the known rooms from the
#                               backup; with K, the key typed by the user (checked
#                               against the backup's public key, then kept and sealed)
# Event: matrix <BackupChanged> with MatrixBackupStatus's fields and -restored.
#
# Internal (matrix.tcl): Noted ROOM SID, Wanted ROOM SID, SealedTs,
# SealedNode, TakeSealed TS NODE.
#
# Storage (module_state, module `matrixbackup`, text dicts; never in a
# local backup, backup.tcl keeps a whitelist):
#   backup            {secret B64 public B64 version V ts MICROS off 0|1
#                     restored V count N etag E}
#   up/<room>/<sid>   a session put on version V at its first index {v V first N}

namespace eval ::tacky::xmpp::client::matrixbackup {
    variable MODULE matrixbackup
    variable NS https://ns.another.im/megolm/0
    variable NS_SECRETS https://ns.another.im/matrix-secrets/0
    variable ALGORITHM m.megolm_backup.v1.curve25519-aes-sha2
    variable MEGOLM m.megolm.v1.aes-sha2
    # At most this much JSON in one <keys/> put (as to-device chunks), and
    # at most so many sessions.
    variable CHUNK_MAX 40000
    variable CHUNK_SESSIONS 100
    # A placeholder's session asked of the backup at most once in this long.
    variable WANT_MS 600000
    # The back-off after a failed iq, doubling up to its ceiling.
    variable BACKOFF_MIN_MS 5000
    variable BACKOFF_MAX_MS 600000
    # The gateway's words for "no key backup here".
    variable UNAVAILABLE {feature-not-implemented service-unavailable}
}

tacky::type tacky_matrixbackup {
    option -client -readonly yes
    option -matrix -readonly yes

    variable client
    variable store
    variable accountId
    variable matrix
    # module_state key -> its text dict.
    variable St
    # 1 between <Ready> and <Disconnect>.
    variable Live 0
    # off | unavailable | waiting | ready (what the gateway's backup is to
    # this device); Busy: "" | uploading | restoring.
    variable State waiting
    variable Busy ""
    variable Error ""
    # The version the gateway has when it is not ours ("" else).
    variable Theirs ""
    # 1 while a <version/> get, a create or a put is out.
    variable Asking 0
    variable Creating 0
    variable Putting 0
    # What a <version/> get was asked for: "" (keep up), enable (make one
    # unless ours is there), typed (the user's recovery key in Typed).
    variable Mode ""
    variable Typed ""
    # A key made for a create in flight.
    variable Making ""
    # Whether this session (since <Ready>) made a backup unasked already:
    # one a session, any further only from backup_enable (the Fable review
    # of r13, M3: a gateway answering item-not-found to every put and
    # version get otherwise had the device mint a key, make a version and
    # republish the sealed secrets on every pass).
    variable AutoMade 0
    # Whether a put was refused conflict/item-not-found since the last one
    # that went up: the first re-asks the version at once, every further
    # one after the back-off.
    variable Refused 0
    # The sessions of the put in flight: {room sid first ...}.
    variable Inflight {}
    # The matrix module's megolm_in/ keys that may not be on the backup at
    # version TodoV, sorted ("" TodoV: to be listed again): a Pump takes the
    # next batch off its head rather than walking every session each time
    # (O(S^2) over an upload). Noted adds a stored session; any key is
    # checked again (IsUp) before it goes.
    variable Todo {}
    variable TodoV ""
    # version -> how many up/ markers of it are not `bad` (Status).
    variable UpN {}
    variable Backoff 0
    variable RetryTimer ""
    # room/sid -> when it was last asked for a placeholder.
    variable Wants {}
    # The rooms a restore has still to fetch, and how many it took.
    variable RestoreQ {}
    variable Restored 0
    # 1 for a restore the user asked for, 2 once it asks for the rooms of
    # chats between XMPP accounts as well; how many sessions its answers had.
    variable Asked 0
    variable Fetched 0
    # 1 while a session from the backup is handed to the matrix module.
    variable Importing 0
    variable Afters {}
    variable LastEmitted ""

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set matrix $options(-matrix)
        set store [$client store]
        set accountId [$client account_id]
        set St [dict create]
        catch {
            foreach {k v} [$store module_prefix $accountId $::tacky::xmpp::client::matrixbackup::MODULE] {
                if {![catch {encoding convertfrom utf-8 $v} text]} { dict set St $k $text }
            }
        }
        dict for {k v} $St { $self CountUp $v 1 $k }
        if {[$self B off 0]} { set State off }
        $client bus subscribe $self <Ready> [mymethod OnReady]
        $client bus subscribe $self <Disconnect> [mymethod OnDisconnect]
        $client bus subscribe $self matrix:<OwnKeysReady> [mymethod OnOwnKeysReady]
    }

    destructor {
        catch {$client bus unsubscribe $self}
        if {$RetryTimer ne ""} { tacky::clock after cancel $RetryTimer }
        foreach id $Afters { tacky::clock after cancel $id }
    }

    # =====================================================================
    # Persistence
    # =====================================================================

    method Get {key {default ""}} { dict getdef $St $key $default }
    method PutOp {key value} {
        if {[dict exists $St $key]} { $self CountUp [dict get $St $key] -1 $key }
        $self CountUp $value 1 $key
        dict set St $key $value
        ::tacky::core::storage::op_module_put_text $accountId $::tacky::xmpp::client::matrixbackup::MODULE $key $value
    }
    method DelOp {key} {
        if {[dict exists $St $key]} { $self CountUp [dict get $St $key] -1 $key }
        dict unset St $key
        ::tacky::core::storage::op_module_delete $accountId $::tacky::xmpp::client::matrixbackup::MODULE $key
    }
    method Put {key value} { $store commit [list [$self PutOp $key $value]] }

    # The `backup` row's field F, and the row with ARGS set.
    method B {f {default ""}} { dict getdef [$self Get backup] $f $default }
    method SetBOp {args} {
        set b [$self Get backup]
        foreach {k v} $args { dict set b $k $v }
        $self PutOp backup $b
    }
    method SetB {args} { $store commit [list [$self SetBOp {*}$args]] }

    # An up/ marker KEY of VALUE counted in (BY 1) or out (-1) of UpN.
    method CountUp {value by key} {
        if {![string match up/* $key] || [catch {dict getdef $value bad 0} bad] || $bad} return
        set v [dict getdef $value v ""]
        if {[dict incr UpN $v $by] <= 0} { dict unset UpN $v }
    }

    # The ops forgetting every session marker (a new version, or none).
    method ForgetMarksOps {} {
        set TodoV ""
        lmap k [lsort [dict keys $St up/*]] { $self DelOp $k }
    }

    # A megolm_in/ KEY into Todo, in its place.
    method TodoAdd {key} {
        if {$TodoV eq ""} return
        set i [lsearch -sorted -bisect $Todo $key]
        if {$i >= 0 && [lindex $Todo $i] eq $key} return
        set Todo [linsert $Todo[set Todo ""] $i+1 $key]
    }

    method Secret {} {
        set s [$self B secret]
        if {$s eq "" || [catch {binary decode base64 -strict $s} b] || [string length $b] != 32} { return "" }
        return $b
    }

    method Later {args} {
        set Afters [lmap id $Afters { if {$id ni [tacky::clock after info]} continue; set id }]
        lappend Afters [tacky::clock after idle [list {*}[mymethod {*}$args]]]
    }

    # =====================================================================
    # The session and the state
    # =====================================================================

    method OnReady {args} {
        set Live 1
        set Asking 0
        set Creating 0
        set Putting 0
        set Inflight {}
        set Backoff 0
        set AutoMade 0
        set Refused 0
        set Theirs ""
        if {$State eq "unavailable"} { set State waiting }
        # Cross-signing ready (matrix's <OwnKeysReady>) starts the work.
    }

    method OnDisconnect {args} {
        set Live 0
        set Asking 0
        set Creating 0
        set Putting 0
        set Busy ""
        set RestoreQ {}
        if {$RetryTimer ne ""} { tacky::clock after cancel $RetryTimer; set RetryTimer "" }
    }

    method OnOwnKeysReady {args} { $self Later Start }

    method SetState {s} {
        set State $s
        if {$s ne "ready"} { set Busy "" }
        $self Emit
    }

    # The gateway this device is registered with ("" before).
    method Gw {} { $matrix OwnGateway }

    method Iq {kind payload cmd} {
        $client iq request -type $kind -to [$self Gw] -payload $payload \
            -command [mymethod OnIqAnswer $cmd]
    }
    method OnIqAnswer {cmd stanza} {
        if {[xsearch $stanza -get @type] eq "result"} {
            {*}$cmd ok $stanza
        } else {
            {*}$cmd error [$matrix ErrorOf $stanza]
        }
    }
    proc Unavailable {e} { expr {[lindex $e 0] in $::tacky::xmpp::client::matrixbackup::UNAVAILABLE} }
    # The gateway's refusal in words.
    proc Words {e} {
        lassign $e cond app text
        set w [dict getdef {
            item-not-found "the backup is not there"
            not-acceptable "the gateway refused it"
            conflict "the backup changed on the gateway"
            remote-server-timeout "the homeserver did not answer"
            remote-server-not-found "the homeserver could not be reached"
            resource-constraint "the gateway is busy"
            not-authorized "the gateway does not know this device"
            forbidden "the gateway does not allow it"
        } $cond "the gateway answered $cond"]
        if {$app eq "too-large"} { set w "the gateway refused it as too large" }
        if {$text ne ""} { append w " ($text)" }
        return "The key backup failed: $w."
    }

    # Connected, Matrix E2EE on and this device registered. Making a
    # backup also needs the cross-signing seeds (its auth_data is signed by
    # the master key); keeping one up, restoring and a typed recovery key
    # do not.
    method Ready {} {
        expr {$Live && [$matrix Enabled] && [$matrix OwnGateway] ne "" && [$matrix OwnDevice] ne ""}
    }

    # Retry CMD after the back-off.
    method RetryLater {args} {
        set Backoff [expr {$Backoff ? min(2 * $Backoff, $::tacky::xmpp::client::matrixbackup::BACKOFF_MAX_MS)
            : $::tacky::xmpp::client::matrixbackup::BACKOFF_MIN_MS}]
        if {$RetryTimer ne ""} { tacky::clock after cancel $RetryTimer }
        set RetryTimer [tacky::clock after $Backoff [mymethod Retry {*}$args]]
    }
    method Retry {args} {
        set RetryTimer ""
        $self {*}$args
    }

    # =====================================================================
    # The version on the gateway
    # =====================================================================

    method Start {} {
        if {![$self Ready]} return
        if {[$self B off 0]} { $self SetState off; return }
        # A gateway that said it has no backup is not asked again this session.
        if {$State eq "unavailable"} return
        if {$Asking || $Creating} return
        set Asking 1
        $self Iq get [j backup -ns $::tacky::xmpp::client::matrixbackup::NS { j version }] [mymethod OnVersion]
    }

    method OnVersion {verdict answer} {
        set Asking 0
        set mode $Mode
        set Mode ""
        set typed $Typed
        set Typed ""
        if {$verdict ne "ok"} {
            if {[Unavailable $answer]} { $self SetState unavailable; return }
            if {[lindex $answer 0] eq "item-not-found"} {
                if {$typed ne ""} {
                    # Nothing to restore: the next session makes one.
                    set Error "The account has no key backup to restore."
                    $self SetState waiting
                    return
                }
                $self NoVersion $mode
                return
            }
            set Error [Words $answer]
            $self Emit
            $self RetryLater Start
            return
        }
        # The back-off is reset by a put that went up alone (OnPut): a
        # version answered between two refused puts does not shorten it.
        set v [xsearch $answer backup version -get node]
        set id [xsearch $v -get @id]
        set alg [xsearch $v -get @algorithm]
        set pub ""
        catch {set pub [::tacky::xmpp::matrix::jval [::tacky::xmpp::matrix::jparse [xsearch $v -get body]] public_key]}
        if {$id eq "" || $alg ne $::tacky::xmpp::client::matrixbackup::ALGORITHM || $pub eq ""} {
            # A backup of another algorithm (or none we can read): not ours
            # to fill, and only backup_enable replaces it.
            set Theirs $id
            if {$mode eq "enable"} { $self Create; return }
            set Error [expr {$typed ne "" ? "The account's key backup is of a kind this device cannot read." : ""}]
            $self SetState waiting
            return
        }
        set secret [if {$typed ne ""} {string cat $typed} else {$self Secret}]
        if {$secret ne "" && [::tacky::olm backup public $secret] eq $pub} {
            set Theirs ""
            set Error ""
            set ops {}
            if {$typed ne "" || [$self B version] ne $id} {
                # Taken anew (the typed key, or a new version of the key we
                # hold): the marks of another version go.
                set ops [$self ForgetMarksOps]
            }
            lappend ops [$self SetBOp secret [binary encode base64 $secret] public $pub version $id \
                count [xsearch $v -get @count] etag [xsearch $v -get @etag] off 0 \
                {*}[expr {$typed ne "" ? [list ts [tacky::clock microseconds] restored ""] : {}}]]
            $store commit $ops
            if {$typed ne ""} { $matrix SecretsChanged }
            $self SetState ready
            if {$typed ne "" || [$self B restored] ne $id} {
                $self Restore [expr {$typed ne ""}]
            } else {
                $self Later Pump
            }
            return
        }
        # A backup whose key this device does not hold.
        set Theirs $id
        if {$typed ne ""} {
            set Error "The recovery key does not open the account's key backup."
        } elseif {$mode eq "enable"} {
            $self Create
            return
        }
        $self SetState waiting
    }

    # No backup on the gateway: one is made, once the account's seeds'
    # entry was read this session (another device may have sealed one, or
    # the word "off", that this one has not seen yet), and unasked (MODE
    # not enable) only once a session (AutoMade).
    method NoVersion {{mode ""}} {
        set Theirs ""
        if {![$matrix SecretsWereRead]} {
            $self SetState waiting
            $self RetryLater Start
            return
        }
        if {$AutoMade && $mode ne "enable"} {
            jlog inform "matrix: the key backup made this session is gone on the gateway; not made again unasked"
            set Error "The key backup failed: the backup is not there."
            $self SetState waiting
            return
        }
        $self Create
    }

    method Create {} {
        if {$Creating || ![$self Ready]} return
        set xs [$matrix Get xsign]
        if {$xs eq ""} {
            # Not cross-signed (yet): the seeds' arrival (<OwnKeysReady>)
            # asks again.
            $self SetState waiting
            return
        }
        set me [$matrix OwnMxid]
        set Making [::tacky::olm backup new]
        set pub [::tacky::olm backup public $Making]
        set mpub [dict get [::tacky::xmpp::matrix::xsign_keys $xs] master]
        set auth [::tacky::xmpp::matrix::SignBy [list ::tacky::xmpp::matrix::KeypairSigner [dict get $xs master]] \
            $me ed25519:$mpub [::tacky::xmpp::matrix::jobj public_key [::tacky::xmpp::matrix::jstr $pub]]]
        set Creating 1
        $self Iq set [j backup -ns $::tacky::xmpp::client::matrixbackup::NS {
            j version -algorithm $::tacky::xmpp::client::matrixbackup::ALGORITHM \
                -body [::tacky::xmpp::matrix::jtext $auth]
        }] [mymethod OnCreated $pub]
    }

    method OnCreated {pub verdict answer} {
        set Creating 0
        set secret $Making
        set Making ""
        if {$verdict ne "ok"} {
            if {[Unavailable $answer]} { $self SetState unavailable; return }
            set Error [Words $answer]
            $self Emit
            $self RetryLater Start
            return
        }
        set id [xsearch $answer backup version -get @id]
        if {$id eq ""} {
            set Error "The key backup failed: the gateway named no version."
            $self Emit
            return
        }
        # Turned off while the create was on its way (backup_disable here,
        # or the sealed "off" of another device): the off stands, the new
        # version is deleted and its key dropped (the Fable review of r13,
        # M4: the create's answer re-enabled the backup with a newer stamp
        # than the user's off).
        if {[$self B off 0]} {
            jlog inform "matrix: the key backup made as it was turned off (version $id) is deleted"
            $self Iq set [j backup -ns $::tacky::xmpp::client::matrixbackup::NS { j delete -version $id }] \
                [mymethod OnDeleted $id]
            $self SetState off
            return
        }
        set AutoMade 1
        set Error ""
        set Theirs ""
        set ops [$self ForgetMarksOps]
        lappend ops [$self SetBOp secret [binary encode base64 $secret] public $pub version $id \
            ts [tacky::clock microseconds] off 0 restored $id count 0 etag ""]
        $store commit $ops
        $matrix SecretsChanged
        jlog inform "matrix: a key backup was made on the gateway (version $id)"
        $self SetState ready
        $self Later Pump
    }

    # =====================================================================
    # Uploading
    # =====================================================================

    proc SplitKey {k} {
        # megolm_in/<room>/<sid>: a room id has no slash, a session id may.
        set rest [string range $k [string length megolm_in/] end]
        set i [string first / $rest]
        list [string range $rest 0 $i-1] [string range $rest $i+1 end]
    }

    # A session the matrix module stored (or replaced): put up, or, when it
    # came from the backup itself, marked as there.
    method Noted {room sid} {
        if {[$self Foreign $room $sid]} return
        if {$Importing} {
            set rec [$matrix Get megolm_in/$room/$sid]
            if {$rec ne "" && [$self B version] ne ""} {
                $self Put up/$room/$sid [dict create v [$self B version] first [dict getdef $rec first_index 0]]
            } else {
                $self TodoAdd megolm_in/$room/$sid
            }
            return
        }
        # (One from the backup, marked up above, stays out of Todo: an
        # insertion each would cost a restore of S sessions O(S^2).)
        $self TodoAdd megolm_in/$room/$sid
        if {$State eq "ready"} { $self Later Pump }
    }

    # Whether the session SID of ROOM is one of a chat between XMPP accounts.
    method Foreign {room sid} {
        $matrix XmppRoom $room [dict getdef [$matrix Get megolm_in/$room/$sid] mxid ""]
    }

    # Whether the session at matrix's KEY is on the backup at version V.
    method IsUp {k v} {
        lassign [SplitKey $k] room sid
        set m [$self Get up/$room/$sid]
        if {$m eq "" || [dict get $m v] ne $v} { return 0 }
        expr {[dict get $m first] <= [dict getdef [$matrix Get $k] first_index 0] || [dict getdef $m bad 0]}
    }

    # The KeyBackupData of matrix's session record REC (typed JSON).
    method KeyData {room sid rec pub} {
        set h [::tacky::olm inbound from_bytes [binary decode base64 [dict get $rec pickle]]]
        try {
            set first [::tacky::olm inbound first_index $h]
            set exported [::tacky::olm inbound export $h $first]
        } finally {
            ::tacky::olm inbound free $h
        }
        set M ::tacky::xmpp::matrix
        set plain [${M}::jobj algorithm [${M}::jstr $::tacky::xmpp::client::matrixbackup::MEGOLM] \
            forwarding_curve25519_key_chain [${M}::jarr] \
            sender_claimed_keys [${M}::jobj ed25519 [${M}::jstr [dict get $rec ed25519]]] \
            sender_key [${M}::jstr [dict get $rec sender_key]] \
            session_key [${M}::jstr $exported]]
        set sd [::tacky::olm backup encrypt $pub [encoding convertto utf-8 [${M}::jtext $plain]]]
        set verified 0
        set mx [dict getdef $rec mxid ""]
        set dev [dict getdef $rec device ""]
        if {$mx eq [$matrix OwnMxid] && $dev eq [$matrix OwnDevice]} {
            set verified 1
        } elseif {$mx ne "" && $dev ne ""} {
            set verified [expr {[dict getdef [$matrix Get device/$mx/$dev] trust ""] eq "verified"}]
        }
        list $first [${M}::jobj first_message_index [${M}::jint $first] \
            forwarded_count [${M}::jint [expr {[dict getdef $rec forwarded 0] ? 1 : 0}]] \
            is_verified [${M}::jbool $verified] session_data [${M}::jparse $sd]]
    }

    # The next batch of sessions not on the backup, put up.
    method Pump {} {
        if {$State ne "ready" || $Putting || $Busy eq "restoring" || $RetryTimer ne "" || ![$self Ready]} return
        set v [$self B version]
        set pub [$self B public]
        if {$v eq "" || $pub eq ""} return
        set M ::tacky::xmpp::matrix
        set rooms [${M}::jobj]
        set size 16
        set Inflight {}
        set bad {}
        if {$TodoV ne $v} {
            set Todo [$matrix Keys megolm_in/*]
            set TodoV $v
        }
        # Todo's head, in order: the keys that went (up, marked bad, gone)
        # leave it, the put's stay until they are found up.
        set kept {}
        set pos 0
        foreach k $Todo {
            if {![$matrix Has $k] || [$self IsUp $k $v]} { incr pos; continue }
            lassign [SplitKey $k] room sid
            if {$room eq "" || $sid eq "" || [$self Foreign $room $sid]} { incr pos; continue }
            if {[catch {$self KeyData $room $sid [$matrix Get $k] $pub} r]} {
                jlog inform "matrix: a session of $room is not backed up: $r"
                lappend bad [$self PutOp up/$room/$sid [dict create v $v first 0 bad 1]]
                incr pos
                continue
            }
            lassign $r first kbd
            set n [expr {[string length [${M}::jtext $kbd]] + [string length $room] + [string length $sid] + 24}]
            if {[llength $Inflight] && ($size + $n > $::tacky::xmpp::client::matrixbackup::CHUNK_MAX
                    || [llength $Inflight] / 3 >= $::tacky::xmpp::client::matrixbackup::CHUNK_SESSIONS)} break
            set rooms [${M}::jput $rooms $room sessions $sid $kbd]
            incr size $n
            lappend Inflight $room $sid $first
            lappend kept $k
            incr pos
        }
        set Todo [lreplace $Todo[set Todo ""] 0 $pos-1 {*}$kept]
        if {[llength $bad]} { $store commit $bad }
        if {![llength $Inflight]} {
            if {$Busy eq "uploading"} { set Busy "" }
            $self Emit
            return
        }
        set Putting 1
        set Busy uploading
        $self Emit
        $self Iq set [j backup -ns $::tacky::xmpp::client::matrixbackup::NS {
            j keys -version $v -body [${M}::jtext [${M}::jobj rooms $rooms]]
        }] [mymethod OnPut $v]
    }

    method OnPut {v verdict answer} {
        set Putting 0
        set items $Inflight
        set Inflight {}
        if {$verdict ne "ok"} {
            set Busy ""
            if {[Unavailable $answer]} { $self SetState unavailable; return }
            if {[lindex $answer 0] eq "conflict" || [lindex $answer 0] eq "item-not-found"} {
                # Another version is current (or ours is gone): asked again,
                # at once the first time, then after the back-off (a gateway
                # answering so to every put must not have the device export
                # and encrypt every pass).
                jlog inform "matrix: the key backup's version $v is no longer current"
                if {$Refused} {
                    $self RetryLater Start
                } else {
                    set Refused 1
                    $self Later Start
                }
                return
            }
            set Error [Words $answer]
            $self Emit
            $self RetryLater Pump
            return
        }
        set Backoff 0
        set Refused 0
        set Error ""
        set ops {}
        foreach {room sid first} $items {
            lappend ops [$self PutOp up/$room/$sid [dict create v $v first $first]]
        }
        set k [xsearch $answer backup keys -get node]
        lappend ops [$self SetBOp count [xsearch $k -get @count] etag [xsearch $k -get @etag]]
        $store commit $ops
        $self Later Pump
    }

    # =====================================================================
    # Restoring
    # =====================================================================

    # Every session of the rooms this device knows (its rooms and those its
    # placeholders wait in), but those between XMPP accounts, from the backup.
    # ASKED 1: the user's word, not this device's own.
    method Restore {{asked 0}} {
        if {$State ne "ready" || $Busy eq "restoring"} return
        set Asked $asked
        set Fetched 0
        set rooms {}
        foreach k [$matrix Keys room/*] { lappend rooms [string range $k 5 end] }
        foreach k [$matrix Keys pending/*] {
            set r [lindex [split [string range $k 8 end] /] 0]
            if {$r ne ""} { lappend rooms $r }
        }
        set RestoreQ [lmap r [lsort -unique $rooms] { if {[$matrix XmppRoom $r]} continue; set r }]
        set Restored 0
        set Busy restoring
        $self Emit
        $self RestoreNext
    }

    method RestoreNext {{after ""}} {
        if {![llength $RestoreQ] && $Asked == 1} {
            set Asked 2
            $self Iq get [j backup -ns $::tacky::xmpp::client::matrixbackup::NS { j version }] [mymethod RestoreMore]
            return
        }
        if {![llength $RestoreQ]} {
            set v [$self B version]
            $self SetB restored $v
            set Busy ""
            $self Emit 1
            jlog inform "matrix: $Restored sessions restored from the key backup (version $v)"
            $self Later Pump
            return
        }
        set room [lindex $RestoreQ 0]
        set v [$self B version]
        $self Iq get [j backup -ns $::tacky::xmpp::client::matrixbackup::NS {
            if {$after eq ""} {
                j keys -version $v -room $room
            } else {
                j keys -version $v -room $room -after $after
            }
        }] [mymethod OnRestoreKeys $room]
    }

    # The Matrix rooms are through. A version with more sessions than those
    # may have some of chats between XMPP accounts, by an older version: only
    # then are their rooms asked for, one by one, as the wire has no way to
    # ask for a whole backup.
    method RestoreMore {verdict answer} {
        if {$Busy ne "restoring"} return
        set count [xsearch $answer backup version -get @count]
        if {$verdict eq "ok" && [string is entier -strict $count] && $count > $Fetched} {
            foreach k [$matrix Keys room/*] {
                set room [string range $k 5 end]
                if {[$matrix XmppRoom $room]} { lappend RestoreQ $room }
            }
        }
        $self RestoreNext
    }

    method OnRestoreKeys {room verdict answer} {
        if {$Busy ne "restoring"} return
        if {$verdict ne "ok"} {
            if {[lindex $answer 0] eq "item-not-found"} {
                set RestoreQ [lrange $RestoreQ 1 end]
                $self RestoreNext
                return
            }
            set RestoreQ {}
            set Busy ""
            if {[Unavailable $answer]} { $self SetState unavailable; return }
            set Error [Words $answer]
            $self Emit
            return
        }
        lassign [$self ImportAnswer $answer $room] n last
        incr Restored $n
        if {[xsearch $answer backup keys -get @more] eq "1" && $last ne ""} {
            $self RestoreNext $last
            return
        }
        set RestoreQ [lrange $RestoreQ 1 end]
        $self RestoreNext
    }

    # A placeholder of (ROOM, SID) waits: the backup is asked for it.
    method Wanted {room sid} {
        if {$State ne "ready" || ![$self Ready] || [$self Secret] eq "" || [$matrix XmppRoom $room]} return
        set now [tacky::clock milliseconds]
        set w [dict getdef $Wants $room/$sid 0]
        if {$now - $w < $::tacky::xmpp::client::matrixbackup::WANT_MS} return
        if {[dict size $Wants] > 4096} { set Wants {} }
        dict set Wants $room/$sid $now
        $self Iq get [j backup -ns $::tacky::xmpp::client::matrixbackup::NS {
            j keys -version [$self B version] -room $room -session $sid
        }] [mymethod OnWanted $room]
    }

    method OnWanted {room verdict answer} {
        if {$verdict ne "ok"} {
            if {[Unavailable $answer]} { $self SetState unavailable }
            return
        }
        lassign [$self ImportAnswer $answer $room] n
        if {$n} { $self Emit }
    }

    # The sessions of a <keys/> answer imported (of ROOM only): {imported
    # last-session-id}.
    method ImportAnswer {answer room} {
        set M ::tacky::xmpp::matrix
        set body [xsearch $answer backup keys -get body]
        if {[catch {${M}::jparse $body} t]} {
            jlog inform "matrix: the key backup's answer for $room does not parse"
            return [list 0 ""]
        }
        set sessions [${M}::jget $t rooms $room sessions]
        set n 0
        set last ""
        foreach sid [lsort [${M}::jkeys $sessions]] {
            set last $sid
            incr Fetched
            if {[$self ImportOne $room $sid [${M}::jget $sessions $sid]]} { incr n }
        }
        list $n $last
    }

    # One KeyBackupData opened and handed to the matrix module as a
    # forwarded room key: 1 when it gave the device a session (or an earlier
    # index of one) it did not have.
    method ImportOne {room sid kbd} {
        set M ::tacky::xmpp::matrix
        set secret [$self Secret]
        if {$secret eq ""} { return 0 }
        set held [$matrix Get megolm_in/$room/$sid]
        set first [${M}::jval $kbd first_message_index]
        if {$held ne "" && [string is wide -strict $first] && [dict getdef $held first_index 0] <= $first} {
            return 0
        }
        set sd [${M}::jget $kbd session_data]
        if {[catch {::tacky::olm backup decrypt $secret [${M}::jval $sd ephemeral] [${M}::jval $sd mac] \
                [${M}::jval $sd ciphertext]} plain]
                || [catch {${M}::jparse [encoding convertfrom -profile strict utf-8 $plain]} p]} {
            jlog inform "matrix: a backed-up session of $room does not open; skipped"
            return 0
        }
        if {[${M}::jval $p algorithm] ne $::tacky::xmpp::client::matrixbackup::MEGOLM
                || [${M}::jval $p session_key] eq "" || [${M}::jval $p sender_key] eq ""} {
            jlog inform "matrix: a backed-up session of $room is no Megolm session; skipped"
            return 0
        }
        set chain [${M}::jget $p forwarding_curve25519_key_chain]
        if {[${M}::jkind $chain] ne "array"} { set chain [${M}::jarr] }
        set c [${M}::jobj algorithm [${M}::jstr $::tacky::xmpp::client::matrixbackup::MEGOLM] \
            room_id [${M}::jstr $room] session_id [${M}::jstr $sid] \
            session_key [${M}::jstr [${M}::jval $p session_key]] \
            sender_key [${M}::jstr [${M}::jval $p sender_key]] \
            sender_claimed_ed25519_key [${M}::jstr [${M}::jval $p sender_claimed_keys ed25519]] \
            forwarding_curve25519_key_chain $chain]
        # The matrix module's own checks: the key imports, to the session id
        # it is filed under (a session_data is not authenticated: the
        # gateway knows the public key); a binding never re-bound. Filed as
        # a backup's copy: bound to no device, its rows unvouched, never
        # over a session that came over Olm or from a verified device, and
        # over another backup copy only at a lower first index (the handle's
        # own; the claimed first_message_index above only saves the work).
        set Importing 1
        set err [catch {$matrix OnRoomKey [$matrix OwnMxid] "" {curve25519 "" ed25519 ""} $c 1 1} msg]
        set Importing 0
        if {$err} { jlog inform "matrix: a backed-up session of $room not taken: $msg" }
        set now [$matrix Get megolm_in/$room/$sid]
        expr {$now ne "" && $now ne $held}
    }

    # =====================================================================
    # The sealed key (the <backup/> of the seeds' sync store entry, as the
    # matrix-secrets/0 item of 1.3.10 carried it)
    # =====================================================================

    method SealedTs {} { $self B ts 0 }

    method SealedNode {} {
        set ns $::tacky::xmpp::client::matrixbackup::NS_SECRETS
        if {[$self B off 0]} { return [j backup -ns $ns -state off] }
        set s [$self B secret]
        if {$s eq ""} { return "" }
        j backup -ns $ns -version [$self B version] -key $s
    }

    # The <backup/> of a newer secrets item (TS): the key taken, or "off".
    method TakeSealed {ts node} {
        if {$node eq "" || $ts <= [$self B ts 0]} return
        if {[xsearch $node -get @state] eq "off"} {
            set ops [$self ForgetMarksOps]
            lappend ops [$self PutOp backup [dict create off 1 ts $ts]]
            $store commit $ops
            set Theirs ""
            $self SetState off
            return
        }
        set key [xsearch $node -get @key]
        if {[catch {binary decode base64 -strict $key} b] || [string length $b] != 32} {
            jlog inform "matrix: the sealed key backup's key is malformed; ignored"
            return
        }
        set pub [::tacky::olm backup public $b]
        set ops {}
        if {$pub ne [$self B public]} { set ops [$self ForgetMarksOps] }
        lappend ops [$self PutOp backup [dict create secret [binary encode base64 $b] public $pub \
            version [xsearch $node -get @version] ts $ts off 0 \
            restored [expr {$pub eq [$self B public] ? [$self B restored] : ""}]]]
        $store commit $ops
        if {$State eq "off"} { set State waiting }
        $self Emit
        # A new device that receives the key restores by itself, once.
        if {$Live} { $self Later Start }
    }

    # =====================================================================
    # Status and the event
    # =====================================================================

    method Status {} {
        set v [$self B version]
        set up [expr {$v ne "" ? [dict getdef $UpN $v 0] : 0}]
        set s [expr {![$matrix Enabled] ? "off" : ($State eq "ready" && $Busy ne "" ? $Busy : $State)}]
        dict create enabled [expr {![$self B off 0] && [$matrix Enabled]}] state $s \
            version [if {$State eq "ready" || $Theirs eq ""} {string cat $v} else {string cat $Theirs}] \
            backed_up $up total [$matrix BackupSessions] \
            key_held [expr {[$self Secret] ne ""}] error $Error
    }

    # <BackupChanged> when the status changed (ALWAYS 1: also when not,
    # with -restored the last restore's count).
    method Emit {{always 0}} {
        set st [$self Status]
        if {!$always && $st eq $LastEmitted} return
        set LastEmitted $st
        set args {}
        dict for {k v} $st { lappend args -$k $v }
        $client emit matrix <BackupChanged> {*}$args -restored [expr {$always ? $Restored : 0}]
    }

    # =====================================================================
    # The wire methods (matrix.tcl's backup_*)
    # =====================================================================

    method NeedReady {} {
        if {![$matrix Enabled]} {
            return -code error -errorcode {MATRIX OFF} "Matrix end-to-end encryption is off"
        }
        if {[$matrix OwnGateway] eq "" || [$matrix OwnDevice] eq ""} {
            return -code error -errorcode {MATRIX NOT_READY} "the account has no Matrix gateway to keep a backup"
        }
    }

    method Enable {} {
        $self NeedReady
        set Error ""
        set Theirs ""
        set Backoff 0
        if {$RetryTimer ne ""} { tacky::clock after cancel $RetryTimer; set RetryTimer "" }
        if {[$self B off 0]} {
            $self SetB off 0 ts [tacky::clock microseconds]
            $matrix SecretsChanged
        }
        set State waiting
        set Mode enable
        $self Emit
        $self Start
        return ""
    }

    method Disable {} {
        $self NeedReady
        set v [$self B version]
        if {$v ne "" && $Live && [$self Secret] ne ""} {
            $self Iq set [j backup -ns $::tacky::xmpp::client::matrixbackup::NS { j delete -version $v }] \
                [mymethod OnDeleted $v]
        }
        if {$RetryTimer ne ""} { tacky::clock after cancel $RetryTimer; set RetryTimer "" }
        set ops [$self ForgetMarksOps]
        lappend ops [$self PutOp backup [dict create off 1 ts [tacky::clock microseconds]]]
        $store commit $ops
        set Error ""
        set Theirs ""
        set RestoreQ {}
        $matrix SecretsChanged
        $self SetState off
        return ""
    }

    method OnDeleted {v verdict answer} {
        if {$verdict ne "ok" && [lindex $answer 0] ne "item-not-found"} {
            jlog inform "matrix: the key backup's version $v was not deleted: [Words $answer]"
        }
    }

    method RecoveryKey {} {
        set s [$self Secret]
        if {$s eq ""} {
            return -code error -errorcode {MATRIX NO_KEY} "this device holds no key of the account's key backup"
        }
        ::tacky::olm backup recovery_key $s
    }

    method RestoreVerb {k} {
        $self NeedReady
        if {!$Live} {
            return -code error -errorcode {MATRIX OFFLINE} "the account is not connected"
        }
        if {$k ne ""} {
            if {[catch {::tacky::olm backup recovery_secret $k} secret]} {
                return -code error -errorcode {MATRIX ARG} "not a recovery key (a character is wrong or missing)"
            }
            if {[$self B off 0]} { $self SetB off 0 ts [tacky::clock microseconds] }
            set Error ""
            set Typed $secret
            set Backoff 0
            if {$RetryTimer ne ""} { tacky::clock after cancel $RetryTimer; set RetryTimer "" }
            set State waiting
            set Asking 1
            $self Iq get [j backup -ns $::tacky::xmpp::client::matrixbackup::NS { j version }] [mymethod OnVersion]
            return ""
        }
        if {[$self Secret] eq ""} {
            return -code error -errorcode {MATRIX NO_KEY} "this device holds no key of the account's key backup"
        }
        if {$State ne "ready"} {
            return -code error -errorcode {MATRIX NOT_READY} "the account's key backup is not ready on this device"
        }
        if {$Busy eq "restoring"} { return "" }
        $self Restore 1
        return ""
    }
}
