if 0 {
    tacky_omemo_strays - what a device wrote that its owner's list does not
    name: the OMEMO module's part `strays`.

    Written on a phone while the desktop was off, the phone signed out since:
    the desktop meets a key exchange from a device it never saw and the list
    no longer names. Once the list was READ AGAIN after the message came and
    leaves the device out, a one-to-one message, or a copy of our own, is
    opened and marked (untrusted_sender, untrusted_reason `unlisted`), and
    the device is kept here and nowhere else: no row among the devices
    (devices.tcl), no session among the sessions. So whoever asks those --
    whom a send reaches, whom blind trust takes, who has OMEMO, whose
    signature or call or trust message counts, what the user is shown --
    does not see it, and nothing goes back to it: no answer, no heal.

    The checks it keeps: never on a room's word; never a key that is ours,
    or pinned for another JID or under another device of this one; one of
    our pre-keys a device, UNLISTED_MAX devices a JID, which is the bound
    for the archive too, whose key exchanges KexBudget does not count;
    nothing kept of one whose payload does not open. When the message was
    sent decides nothing: that is the server's word.

    A device a list names after all becomes one like any other, undecided
    (listed). Rows unlisted/ and unlisted_session/ of the module; a version
    before 1.5-rc7 does not read them.
}

tacky::type tacky_omemo_strays {
    option -client -readonly yes
    option -omemo -readonly yes

    variable client
    # The facade (omemo.tcl): everything of the module this part does not own.
    variable omemo
    # The account's store and its id there (module omemo).
    variable store
    variable accountId

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set omemo $options(-omemo)
        set store [$client store]
        set accountId [$client account_id]
    }

    # jid -> device -> {key K key_v2 K2 profile P first_seen S last_active S},
    # the unlisted/ rows: K as a device's row has it (pinOf), P the profile it
    # wrote under, the only one it is read under. The session is read from its
    # row (unlisted_session/) for each message.
    variable Rows {}

    method read {} {
        set Rows {}
        foreach {key value} [$store module_prefix $accountId $::xmpp::client::omemo::MODULE unlisted/] {
            if {![regexp {^unlisted/(.+)/([0-9]+)$} $key -> jid dev]} continue
            set row [encoding convertfrom utf-8 $value]
            if {[catch {dict get $row key}] || [catch {dict get $row profile}]
                    || [$omemo Row $jid $dev] ne ""} continue
            dict set Rows $jid $dev $row
        }
    }
    method closed {} { set Rows {} }

    method of {jid dev} { dict getdef $Rows $jid $dev "" }

    # The bare JIDs with an unlisted device under $key.
    method jidsOfKey {key} {
        set out {}
        dict for {jid devs} $Rows {
            dict for {dev row} $devs {
                if {[dict get $row key] eq $key} { lappend out $jid; break }
            }
        }
        return $out
    }

    method DropOps {jid dev} {
        list [$omemo StoreOp unlisted/$jid/$dev ""] [$omemo StoreOp unlisted_session/$jid/$dev ""]
    }
    method KeepOps {jid dev row sess} {
        list [$omemo StoreOp unlisted/$jid/$dev $row 1] \
            [$omemo StoreOp unlisted_session/$jid/$dev [tacky::omemo::ratchet session to_bytes $sess]]
    }
    method Gone {jid dev} {
        if {![dict exists $Rows $jid $dev]} return
        dict unset Rows $jid $dev
        if {![dict size [dict get $Rows $jid]]} { dict unset Rows $jid }
    }

    # Those of $jid forgotten, all or $dev alone.
    method forget {jid {dev ""}} {
        foreach d [dict keys [dict getdef $Rows $jid {}]] {
            if {$dev ni [list "" $d]} continue
            $omemo Commit [$self DropOps $jid $d]
            $self Gone $jid $d
        }
    }

    # Why the identity key $key, claimed by $jid's $dev, is not taken here: a
    # status of Unwrap's, "" to go on. Another JID's pin is another's; ours,
    # or one this JID has under another device id, would have a message read
    # as that device's.
    method Refuses {jid dev key} {
        foreach j [concat [$omemo JidsOfKey $key] [$self jidsOfKey $key]] {
            if {$j ne $jid} { return unattributed }
        }
        if {$key eq [$omemo own_fingerprint] || $jid in [$omemo JidsOfKey $key]} { return unlisted }
        dict for {d row} [dict getdef $Rows $jid {}] {
            if {$d != $dev && [dict get $row key] eq $key} { return unlisted }
        }
        return ""
    }

    # A message from a device the list of $jid does not name, for Unwrap: $enc
    # its element, $data our key of it, $kex whether that is a key exchange,
    # $d the answer begun. $may: `known` for one of a device kept here,
    # `new` when the list was read since the message came, so that the device
    # may be kept now. What is not read is `unlisted`, as ever.
    method open {jid enc data kex d when peek live may} {
        set dev [dict get $enc sender_device]
        set p [dict get $enc profile]
        set popt [popt $p]
        set row [$self of $jid $dev]
        set no [dict replace $d status unlisted sender_fingerprint "" plaintext "" key ""]
        # Without a payload it is no message, but a key for something else.
        if {$may eq "" || ![dict getdef $enc has_payload [expr {[dict get $enc payload] ne ""}]]} { return $no }
        if {$row eq ""} {
            if {$may ne "new" || !$kex || $peek} { return $no }
            if {[dict size [dict getdef $Rows $jid {}]] >= $::xmpp::client::omemo::UNLISTED_MAX} {
                jlog inform "OMEMO $p from $jid/$dev: not listed, and $::xmpp::client::omemo::UNLISTED_MAX\
                    such devices are kept already; not read"
                return $no
            }
            set key [pinOf $p [tacky::omemo::ratchet session prekey_identity $data {*}$popt]]
        } else {
            if {[dict get $row profile] ne $p} { return $no }
            set key [dict get $row key]
        }
        set why [$self Refuses $jid $dev $key]
        if {$why ne ""} {
            jlog warn "OMEMO $p from $jid/$dev: not listed, and under an identity key known for another device; refused"
            return [dict replace $no status $why sender_fingerprint $key]
        }
        set before [tacky::omemo::ratchet store to_bytes [$omemo RatchetStore]]
        set sess ""
        set kept 0
        try {
            if {$row eq ""} {
                $omemo SpentGrace
                set mustStay [if {$live && ![$omemo Walking]} { $omemo SpentRoom }]
                set before [tacky::omemo::ratchet store to_bytes [$omemo RatchetStore]]
                set r [tacky::omemo::ratchet session accept [$omemo RatchetStore] $data {*}$popt]
                set sess [dict get $r session]
                if {$live && [dict getdef $r used_prekey 0] && ![$omemo KexBudget $jid]} {
                    return [dict replace $no refused budget]
                }
                if {[dict getdef $r used_prekey 0] && [$omemo SpentLost $mustStay]} {
                    $omemo RepublishNow
                    return [dict replace $no refused full]
                }
            } else {
                set sess [tacky::omemo::ratchet session from_bytes \
                    [$store module_get $accountId $::xmpp::client::omemo::MODULE unlisted_session/$jid/$dev]]
                if {$peek} {
                    set why [$omemo PeekRefuses $sess $data $kex $popt]
                    if {$why ne ""} { return [dict replace $no status sealed refused $why] }
                }
                # Another key exchange would be another pre-key.
                if {$kex && [dict get [tacky::omemo::ratchet session lookahead $sess $data $kex] fresh]} {
                    return $no
                }
                set r [tacky::omemo::ratchet session decrypt_key $sess [$omemo RatchetStore] $data $kex]
            }
            set remote [tacky::omemo::ratchet session remote_identity $sess]
            if {[pinOf $p $remote] ne $key} { return $no }
            if {[catch {tacky::omemo::ratchet payload open [dict get $r key_material] [dict get $enc iv] \
                    [dict get $enc payload] {*}$popt} text]} {
                return [if {$row eq ""} {string cat $no} else {dict replace $no status payload sender_fingerprint $key}]
            }
            if {$p eq "v2" && [NamesAnother $text $jid]} {
                return [dict replace $no status elsewhere]
            }
            if {$row eq ""} {
                set row [dict create key $key key_v2 "" profile $p first_seen 0 last_active 0]
                if {$p eq "v2"} { dict set row key_v2 [binary encode hex [raw $remote]] }
            }
            set row [$omemo Active $row $when]
            set ops [$self KeepOps $jid $dev $row $sess]
            if {[dict getdef $r used_prekey 0]} {
                if {[tacky::omemo::ratchet store refill_prekeys [$omemo RatchetStore]]} { dict set d bundle_changed 1 }
            }
            if {$kex} { lappend ops {*}[$omemo KeyOps] }
            if {[catch {$omemo Commit $ops} err]} {
                return -code error -errorcode {TACKY_OMEMO STORAGE} \
                    "what the message moved could not be stored, and is undone: $err"
            }
            set kept 1
            if {[$self of $jid $dev] eq ""} {
                jlog inform "OMEMO $p from $jid/$dev: a device its owner's list does not name; read and marked, not trusted"
            }
            dict set Rows $jid $dev $row
            return [dict replace $d unlisted 1 sender_fingerprint $key plaintext $text]
        } trap {TACKY tacky::omemo} {err opts} {
            set code [lindex [dict get $opts -errorcode] 3]
            jlog debug "OMEMO $p from $jid/$dev, not listed: refused ([string tolower $code])"
            if {$peek} { return [dict replace $no status sealed refused [string tolower $code]] }
            if {$code eq "STATE"} { return [dict replace $no status duplicate] }
            return $no
        } finally {
            if {$sess ne ""} { catch {tacky::omemo::ratchet session free $sess} }
            if {!$kept && $kex && [tacky::omemo::ratchet store to_bytes [$omemo RatchetStore]] ne $before} {
                $omemo RestoreStore $before
            }
        }
    }

    # Whether the SCE envelope $bytes names another sender than $jid, or is
    # none.
    proc NamesAnother {bytes jid} {
        if {[catch {::tacky::xmpp::sce::parse $bytes} env]} { return 1 }
        foreach c [dict get $env children] {
            if {[dict get $c tag] ne "from" || [dict get $c ns] ni [list "" $::tacky::xmpp::sce::NS]} continue
            if {[catch {jid norm [jid bare [dict getdef $c attrs jid ""]]} from] || $from ne $jid} { return 1 }
        }
        return 0
    }

    # A device a key exchange made known before its owner's list was (Unwrap's
    # provisional one), which the list, read since, does not name: kept here
    # where one may be, out of the devices either way (SettleProvisional
    # forgets it), and what it wrote is marked.
    method settle {jid dev p} {
        set row [$omemo Row $jid $dev]
        set sess [$omemo Session $jid $dev $p]
        if {$row eq "" || [set key [dict get $row key]] eq ""} return
        set others [lsearch -all -inline -not -exact [$omemo JidsOfKey $key] $jid]
        dict for {d r} [$omemo RowsOf $jid] {
            if {$d != $dev && [dict get $r key] eq $key} { lappend others $jid }
        }
        if {$sess ne "" && ![llength $others] && ![llength [$self jidsOfKey $key]] && $key ne [$omemo own_fingerprint]
                && [dict size [dict getdef $Rows $jid {}]] < $::xmpp::client::omemo::UNLISTED_MAX} {
            set new [dict create key $key key_v2 [dict getdef $row key_v2 ""] profile $p \
                first_seen [dict get $row first_seen] last_active [dict get $row last_active]]
            $omemo Commit [$self KeepOps $jid $dev $new $sess]
            dict set Rows $jid $dev $new
        }
        if {[catch {$client message MarkUnlisted $jid $key} err]} {
            jlog warn "OMEMO $jid/$dev: what it wrote before its owner's list came is not marked: $err"
        }
    }

    # A list of $jid's names $devices: those kept here become devices like any
    # other, to be decided on as a new one is.
    method listed {jid devices} {
        foreach dev [dict keys [dict getdef $Rows $jid {}]] {
            if {$dev ni $devices} continue
            set old [$self of $jid $dev]
            set key [dict get $old key]
            if {[$omemo Row $jid $dev] ne "" || [$self Refuses $jid $dev $key] ne ""} {
                $self forget $jid $dev
                continue
            }
            set p [dict get $old profile]
            set trust [$omemo NewRowTrust $jid $dev]
            set row [dict create key $key trust [if {$trust eq ""} {string cat undecided} else {string cat $trust}] new_key "" \
                proven [list $p] first_seen [dict get $old first_seen] last_active [dict get $old last_active]]
            if {[dict get $old key_v2] ne ""} { dict set row key_v2 [dict get $old key_v2] }
            if {[catch {
                $omemo SetSession $jid $dev [tacky::omemo::ratchet session from_bytes [$store module_get $accountId \
                    $::xmpp::client::omemo::MODULE unlisted_session/$jid/$dev]] $p
                $omemo SetRow $jid $dev $row
                $omemo Commit [concat [$omemo RowOps $jid $dev] [$omemo SessionOps [list $jid $dev $p]] \
                    [$self DropOps $jid $dev]] [list $jid $dev]
            } err]} {
                $omemo SetRow $jid $dev ""
                $omemo SetSession $jid $dev "" $p
                jlog error "OMEMO $jid/$dev: listed now, not taken among the devices: $err"
                continue
            }
            $self Gone $jid $dev
            jlog inform "OMEMO $jid/$dev: its owner's list names it now; a new device"
            $omemo NewRowMade $jid $dev
        }
    }

    # What untrusted_sender says of a row marked as from an unlisted device
    # under $fp (message.tcl SenderUntrusted): 2, unlisted, until that key is a
    # device's of $jid; then as for any row of it.
    method untrusted {jid fp} {
        if {$jid in [$omemo JidsOfKey $fp]} { return [$omemo senderUntrusted $jid $fp] }
        return 2
    }

    # The result $r (DoDecrypt) of such a device's message with nothing in it
    # that acts: its words, its files and what they answer stay
    # (outside.tcl unlistedChildren). One that has no words or file, or is
    # no line of the chat but a reaction, a retraction, a call or a word on
    # trust, comes to nothing.
    method onlyWords {r} {
        dict set r unlisted 1
        if {[dict get $r kind] ne "plaintext"} { return $r }
        set content [dict get $r content]
        set left [unlistedChildren $content]
        set has [expr {![dict exists $r envelope] || [dict get $r envelope has_body]}]
        foreach c $left { if {[dict get $c tag] in {file-sharing reference}} { set has 1 } }
        if {!$has || [unlistedActs $content]} {
            jlog debug "OMEMO [dict get $r p] from device [dict get $r dev], not listed: no line of the chat; dropped"
            return [dict replace $r kind dropped body "" content {}]
        }
        return [dict replace $r content $left]
    }
}
# The module's procs by their bare names, as its methods call them.
namespace eval ::tacky_omemo_strays { namespace path [list ::xmpp::client::omemo ::tacky_omemo {*}[namespace path]] }
