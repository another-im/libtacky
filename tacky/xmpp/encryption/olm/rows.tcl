if 0 {
    tacky_matrix_rows - the rows of the module `matrix` in the account's store,
    the whole of them in memory: the part `rows`. Which rows there are and
    what each holds is the table below.

    Every other part reads and writes them here and nowhere else, so what is
    kept beside them holds: the indexes, and the serial of the devices' trust.
      Get KEY ?DEFAULT?, Has KEY, Keys PATTERN, KeyCount NS     read
      count PREFIX           how many keys PREFIX/...
      by WHAT VALUE          the keys a row's field, or a key's end, leads to
      NoteUnowned REC, unowned KEY   the forwarded sessions whose device we never saw
      trustSerial            moves when a device/ row comes, goes, or changes its trust
      Put KEY VALUE, Del KEY one row, one commit
      PutOp KEY VALUE, DelOp KEY   the op alone, memory changed at once: the
                             caller commits it
      commit OPS             several rows in one commit, which stands apart
                             from the bracket below
      A FIELD ?DEFAULT?, SetA FIELD VALUE ...   the `account` row
      OwnMxid, OwnDevice     our user id, this device's id

    The bracket. An Olm message moves the ratchet of the session that opens
    it, and may use up a one-time key; what it brings must be stored with
    that or not at all, or a device that dies between the two is past a room
    key it does not have.
      along OPS              these ops wait
      Put, commitAlong OPS   the first of them takes what waits into its commit;
                             a commit that fails leaves it waiting
      alongEnd               what nothing took is stored now
    While one is open a commit that stands apart may write no olm/ row, nor
    the account, `pool` or `live`: what waits would go over it. So `commit` of
    such a row takes along what waits (a caller's own commit of PutOp's is held
    to it by the caller). And one that stands apart must be such that doing it
    twice is doing it once, for after a death between the two the message is read again. Those
    that do: a request kept (KeepAsked) or withdrawn, the lines that waited
    for a key (Opened), a verification applied (SasApply), a reaction, our
    outbound session made, the sync lists' stamps.
    An end whose own commit fails lets its ops go: kept, a ratchet by then old
    would ride into a later commit, over a newer row.

    Whoever stores a device of ours as compared need tell nobody: PutOp sees it
    (NoteVerified), and keysin.tcl hears of it (OwnVerified).

    The rows (module_state, module `matrix`, text dicts but where said), each
    with the part that has the word on it:
      account               this device: {device_id mxid retired (the ids it
                            had) fb_json fb_at fallback_published fb_prev_at
                            (when the fallback key before was replaced)
                            pep_hash (our item as the node last took it)
                            pep_retract omemo_bind}; pep_xsign, the same of the
                            signing keys' item (crosssign); asked_as, the
                            version that asked for keys last, and of which
                            devices (keysin); gw, gw_old, gw_gone, gw_off,
                            the account's gateway, those it had, since when it
                            is missed, 1 while it was found with Megolm off
                            and never yet used with it on
                            (networks/matrix/matrixgateway.tcl).
                            uploaded, registered and replaces are of older
                            versions, read by nobody
      olm_account           the Olm account's pickle, bytes, not in memory
                            here (device)
      olm/<curve>/<sid>     an Olm session {pickle mxid device last_used}
                            (olmsessions)
      megolm_out/<room>     our outbound session {pickle sid created count
                            members_changed shared}, shared {mxid/device
                            1|maybe|withheld|unverified ...}, maybe one the key
                            went to, or was about to, that is to be given it
                            again (roomsession)
      megolm_sas/<room>     the same for the events of one verification, `for`
                            its txn, with a user whose identity changed
                            (roomsession)
      megolm_in/<room>/<sid>  an inbound session {pickle sender_key ed25519
                            mxid device forwarded backup first_index seen
                            seen_floor alts}: seen {index event ...}, alts the
                            same session id from other devices {curve {pickle
                            sender_key ...} ...} (keysin; seen, eventsin)
      room/<room>           {jid direct encrypted algorithm rotation_period_ms
                            rotation_period_msgs members}, members {mxid
                            membership ...}; `native 1` on one between XMPP
                            accounts; of the bridge's facts also version power
                            fetched_at, powers {mxid level ...} and redact, the
                            level a redaction of another's event needs ("" when
                            not said); alt 1 on a second id of a chat, offer 1
                            once <MegolmOffer> was told (chatrooms)
      sealed/<bare JID>     1: the gateway said the chat is encrypted, by
                            refusing a message in the clear or by an encrypted
                            event nothing here opened (chatrooms ChatEncrypts)
      user/<mxid>           {verified master master_json self self_json
                            stream_id fetched_at fresh} (users), and of one
                            whose master key is not the one verified: told,
                            the one <KeyChanged> was said of; accepted, the one
                            the user took as it is; was, the verified one where
                            no xsign_verified/ has it; under, the one a device
                            of his was verified under that is gone since, or
                            that he had before this one (Identity)
      device/<mxid>/<dev>   {keys curve25519 ed25519 signed_by_ssk trust
                            verified_by first_seen last_used name} (users;
                            trust and verified_by, devicetrust); under, where it
                            was verified by itself, the user's master key then,
                            "" for none, - for no key it would count under
                            (devicetrust)
      devgone/<mxid>/<dev>  a device its user's node lists no more {ed25519
                            curve25519 trust verified_by first_seen last_used
                            under} (users)
      devx/<mxid>/<dev>     what else its item says {fallback {id key} omemo
                            {device sig ed_sig}} (users)
      jid/<mxid>            the bare JID the user was met at (users)
      pending/<room>/<sid>  the lines waiting for that session's key {events
                            requested_at tries request_id sender_key withheld},
                            events {{chat event} ...} (keysin)
      asked/<dev>/<room>/<sid>  {at id}: a device of our own whose codes were
                            not compared asked for that session's key (keysin)
      refiled               1 once the lines an older version left waiting for
                            nothing were filed as pending, or when they are to
                            be looked for again, ms (keysin)
      job/<oid>             a correction, a reaction or a retraction of ours
                            that has not gone yet {chat job} (sendqueue)
      react/<event>         the reactions to an event {mxid {key evid ...} ...}
                            (ownevents)
      reactev/<evid>        a reaction event {target mxid key attrs kids ns fp
                            chat} (ownevents)
      xsign                 the cross-signing seeds {master self user ts}
                            (crosssign, secrets)
      xsign_verified/<mxid> the master keys we verified {master signed ts}
                            (secrets, verification)
      sealedfield           what a bridge keeps beside the seeds, as it came,
                            with nobody enrolled: a list, {ts xml} (bridge)
      inbox/<seq>           a to-device message taken and not yet processed
                            {tag sender at xml} (todevice)
      seq                   the newest inbox seq taken, a number (todevice)
      tdseen                the marks of those taken {mark 1 ...}, the newest
                            TDSEEN_MAX (todevice)
      pool                  the one-time-key pool (megolm-0 4.1) {service
                            asked had sent used left}: the claim service last
                            chosen (`server`, a JID, ""), whether it, a listed
                            one, ever answered us, the listed one whose pool
                            this is or was until it is replaced, the keys
                            published in the last day {ms count ...}, those a
                            message used whose item is not known to be gone,
                            and 1 when the pool was taken off the node because
                            no service takes from it (pool)
      live                  the one-time keys live claims were answered with
                            and no message used yet, of the last day {pub {ms
                            asker} ...}, asker a hash of the JID (claims)
    A backup of the account carries device/, user/ and xsign_verified/ alone
    (store/backup.tcl).
}

tacky::type tacky_matrix_rows {
    option -client -readonly yes
    option -matrix -readonly yes

    # The facade (matrix.tcl): everything of the module this part does not own.
    variable matrix
    variable store
    variable accountId
    # module_state key -> its value (a text dict), the whole module's rows.
    variable St {}
    # Indexes over St's keys, kept by PutOp, DelOp and Load (St's only
    # writers), so that one user's devices, one curve's Olm sessions or one
    # room's sessions are not a glob over every row of the state (10^4 to
    # 10^6 of them) per lookup (Keys, and the reverse lookups below):
    #   Ns     NS -> {KEY 1} for every key NS/... (`Keys NS/*`)
    #   Sub    NS/PREFIX -> {KEY 1} for the namespaces of SubNs: KEY
    #          under every PREFIX of its rest that a "/" ends, so a device
    #          id or session id holding a slash is found as a glob found it
    #          (`Keys NS/PREFIX/*`)
    #   Ed, Curve   a device/ row's ed25519 / curve25519 key -> {KEY 1}
    #   EdGone      a devgone/ row's ed25519 key -> {KEY 1}
    #   Bind   the OMEMO device a devx/ row is bound to, as "MXID DEVICE" ->
    #          {KEY 1} (BoundMegolm: asked for every device of every trust
    #          list, and on an account of forty the scan over them all was
    #          most of a sign-in)
    #   Sfx    a megolm_in/ key's last part (after its last "/") -> {KEY 1}
    #          (RoomOfSession)
    variable Ns {}
    variable Sub {}
    variable Ed {}
    variable Curve {}
    variable EdGone {}
    variable Bind {}
    variable Sfx {}
    typevariable SubNs {device devgone devx olm megolm_in pending asked}
    # Counts the changes of whose devices there are and how they are trusted.
    variable TrustSerial 0
    # The ops of the Olm message being taken, not yet committed: its ratchet,
    # and the account whose one-time key it used (OpenOlm). The first row
    # that is put takes them with it.
    variable Along {}

    constructor args {
        $self configurelist $args
        set matrix $options(-matrix)
        set store [$options(-client) store]
        set accountId [$options(-client) account_id]
    }

    method Load {} {
        set rows {}
        catch {set rows [$store module_prefix $accountId $::tacky::xmpp::client::matrix::MODULE]}
        foreach {k v} $rows {
            if {$k eq "olm_account"} continue
            if {[catch {encoding convertfrom utf-8 $v} text]} continue
            dict set St $k $text
        }
        # The indexes, as IndexKey and IndexDevice would make them, inline
        # (a method call per row was most of a large state's load), each
        # bucket appended to as a list: it is made a dict when first used.
        dict for {k v} $St {
            set i [string first / $k]
            if {$i < 0} continue
            set ns [string range $k 0 $i-1]
            dict lappend Ns $ns $k 1
            if {$ns ni $SubNs} continue
            set p $i
            while {[set p [string first / $k $p+1]] >= 0} {
                dict lappend Sub [string range $k 0 $p-1] $k 1
            }
            if {$ns eq "device"} {
                if {![catch {dict get $v ed25519} pub]} { dict lappend Ed $pub $k 1 }
                if {![catch {dict get $v curve25519} pub]} { dict lappend Curve $pub $k 1 }
            } elseif {$ns eq "devgone"} {
                if {![catch {dict get $v ed25519} pub]} { dict lappend EdGone $pub $k 1 }
            } elseif {$ns eq "devx"} {
                if {[set b [BindKey $k $v]] ne ""} { dict lappend Bind $b $k 1 }
            } elseif {$ns eq "megolm_in"} {
                dict lappend Sfx [string range $k [string last / $k]+1 end] $k 1
                # (Only a record with a forward in it has the words.)
                if {[string first "forwarded 1" $v] >= 0} {
                    foreach a [list $v {*}[dict values [dict getdef $v alts {}]]] { $self NoteUnowned $a }
                }
            }
        }
    }

    method Get {key {default ""}} { dict getdef $St $key $default }
    method Has {key} { dict exists $St $key }

    # The ops that write KEY (or delete it, value "" with -delete).
    method PutOp {key value} {
        if {[dict exists $St $key]} {
            $self IndexDevice $key [dict get $St $key] 0
        } else {
            $self IndexKey $key 1
        }
        if {[string match device/* $key]} {
            foreach f {trust under} {
                if {[dict getdef [$self Get $key] $f -] ne [dict getdef $value $f -]} { incr TrustSerial; break }
            }
            $self NoteVerified $key $value
        } elseif {[string match user/* $key]} {
            foreach f {verified master accepted was under} {
                if {[dict getdef [$self Get $key] $f -] ne [dict getdef $value $f -]} { incr TrustSerial; break }
            }
        } elseif {[string match xsign_verified/* $key]} {
            incr TrustSerial
        }
        dict set St $key $value
        $self IndexDevice $key $value 1
        ::tacky::core::storage::op_module_put_text $accountId $::tacky::xmpp::client::matrix::MODULE $key $value
    }
    method DelOp {key} {
        if {[dict exists $St $key]} {
            if {[string match device/* $key] || [string match xsign_verified/* $key]} { incr TrustSerial }
            $self IndexDevice $key [dict get $St $key] 0
            $self IndexKey $key 0
        }
        dict unset St $key
        ::tacky::core::storage::op_module_delete $accountId $::tacky::xmpp::client::matrix::MODULE $key
    }
    method trustSerial {} { return $TrustSerial }

    # A device/ row KEY about to be VALUE: another device of ours whose codes
    # were compared, by whatever road (Compared), is told (OwnVerified) once
    # the row stands.
    method NoteVerified {key value} {
        if {![Compared $value] || [Compared [$self Get $key]]} return
        set me [$self A mxid]
        if {$me eq "" || ![string equal -length [string length device/$me/] device/$me/ $key]} return
        set dev [string range $key [string length device/$me/] end]
        if {$dev ne [$self A device_id]} { $matrix Later OwnVerified $dev [tacky::clock milliseconds] }
    }

    # KEY into (ON 1) or out of (0) the key indexes Ns, Sub and Sfx.
    method IndexKey {key on} {
        set i [string first / $key]
        if {$i < 0} return
        set ns [string range $key 0 $i-1]
        Mark Ns [list $ns] $key $on
        if {$ns in $SubNs} {
            set p $i
            while {[set p [string first / $key $p+1]] >= 0} {
                Mark Sub [list [string range $key 0 $p-1]] $key $on
            }
        }
        if {$ns eq "megolm_in"} {
            Mark Sfx [list [string range $key [string last / $key]+1 end]] $key $on
        }
    }

    # A devx/ row KEY of VALUE by Bind's key, "" when it is bound to none.
    proc BindKey {key value} {
        if {[catch {dict get $value omemo device} od] || $od eq ""} { return "" }
        return "[string range $key 5 [string last / $key]-1] $od"
    }

    # A device/ row KEY of VALUE into (ON 1) or out of (0) Ed and Curve, a
    # devx/ row Bind.
    method IndexDevice {key value on} {
        if {[string match devx/* $key]} {
            if {[set b [BindKey $key $value]] ne ""} { Mark Bind [list $b] $key $on }
            return
        }
        if {[string match devgone/* $key]} {
            if {![catch {dict get $value ed25519} pub]} { Mark EdGone [list $pub] $key $on }
            return
        }
        if {![string match device/* $key]} return
        foreach {f var} {ed25519 Ed curve25519 Curve} {
            if {![catch {dict get $value $f} pub]} { Mark $var [list $pub] $key $on }
        }
    }

    # KEY set in (ON 1) or taken out of (0) the bucket at PATH of the
    # caller's index variable VAR; an emptied bucket goes.
    proc Mark {var path key on} {
        upvar 1 $var idx
        if {$on} {
            dict set idx {*}$path $key 1
        } elseif {[dict exists $idx {*}$path $key]} {
            dict unset idx {*}$path $key
            while {[llength $path] && ![dict size [dict get $idx {*}$path]]} {
                dict unset idx {*}$path
                set path [lrange $path 0 end-1]
            }
        }
    }

    # (With what an Olm message moved, while it is being taken: Along.)
    method Put {key value} {
        $store commit [list {*}$Along [$self PutOp $key $value]]
        set Along {}
    }
    method Del {key} { $store commit [list [$self DelOp $key]] }
    method commit {ops} {
        if {[llength $Along]} {
            foreach op $ops {
                set key [dict get $op key]
                if {[string match olm/* $key] || $key in {olm_account pool live}} { $self commitAlong $ops; return }
            }
        }
        $store commit $ops
    }

    # The bracket (above). (One is open at a time; were one still, it ends.)
    method along {ops} {
        $self alongEnd
        set Along $ops
    }
    method commitAlong {ops} {
        $store commit [list {*}$Along {*}$ops]
        set Along {}
    }
    method alongEnd {} {
        if {[llength $Along]} {
            set ops $Along
            set Along {}
            $store commit $ops
        }
    }

    # The keys of St matching the glob PATTERN, sorted. NS/* and
    # NS/PREFIX/* (a namespace of SubNs) with no glob character in NS or
    # PREFIX are read off the indexes; any other pattern is filtered by
    # `dict keys` itself, over the whole state.
    method Keys {pattern} {
        if {[string range $pattern end-1 end] eq "/*"} {
            set body [string range $pattern 0 end-2]
            if {![regexp {[][*?\\]} $body]} {
                set i [string first / $body]
                if {$i < 0} {
                    return [lsort [dict keys [dict getdef $Ns $body {}]]]
                }
                if {[string range $body 0 $i-1] in $SubNs} {
                    return [lsort [dict keys [dict getdef $Sub $body {}]]]
                }
            }
        }
        lsort [dict keys $St $pattern]
    }
    # How many keys NS/... St holds (Ns), for a count with no list.
    method KeyCount {ns} {
        dict size [dict getdef $Ns $ns {}]
    }
    # How many keys PREFIX/... there are (PREFIX in a namespace of SubNs).
    method count {prefix} { dict size [dict getdef $Sub $prefix {}] }

    # The keys, in no order, that WHAT leads to from VALUE:
    #   curve25519, ed25519   the device/ rows of that key
    #   gone                  the devgone/ rows of that ed25519 key
    #   omemo                 the devx/ rows bound to the OMEMO device "MXID DEVICE"
    #   session               the megolm_in/ rows whose key ends in /VALUE
    #   namespace             the rows VALUE/...
    method by {what value} {
        dict keys [dict getdef [switch -- $what {
            curve25519 { set Curve }
            ed25519 { set Ed }
            gone { set EdGone }
            omemo { set Bind }
            session { set Sfx }
            namespace { set Ns }
            default { error "no index of the rows by $what" }
        }] $value {}]
    }

    # The ed25519 keys (each -> 1) of the forwarded sessions filed with no
    # owner known: Load finds them, who files one adds to them. (None is taken
    # out: one whose device is known since is asked of its row first.)
    variable UnownedEd {}
    method NoteUnowned {rec} {
        if {[dict getdef $rec forwarded 0] && [dict getdef $rec mxid ""] eq ""
                && ![dict getdef $rec backup 0]} {
            dict set UnownedEd [dict get $rec ed25519] 1
        }
    }
    method unowned {fp} { dict exists $UnownedEd $fp }

    # Our own user id and this device's id, "" until there is one.
    method OwnMxid {} { $self A mxid }
    method OwnDevice {} { $self A device_id }
    # The `account` row's field F.
    method A {f {default ""}} { dict getdef [$self Get account] $f $default }
    method SetA {args} {
        set a [$self Get account]
        foreach {k v} $args { dict set a $k $v }
        $self Put account $a
    }
}
namespace eval ::tacky_matrix_rows { namespace path [list ::tacky_matrix {*}[namespace path]] }
