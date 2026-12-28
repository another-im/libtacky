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
    (Listed), and its lines lose their marks. One that comes before its
    owner's list is a device with `early` in its row until a list says
    (below). A device seen before that leaves the list keeps its row, and
    acts: only what it writes from then on is marked (seen).

    Rows unlisted/ and unlisted_session/ of the module; a version before
    1.5-rc7 does not read them, and takes an `early` row for any device's.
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
    method closed {} {
        set Rows {}
        set Fresh {}
    }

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

    # ---- devices no list has named yet, and those one names no more ----
    #
    # A key exchange that comes before its owner's list makes a device like
    # any other, but for `early P` in its row: P the version it came under.
    # What it writes is marked from the start (`claimed:` before the key in
    # the row's sender_fp), so that whatever goes wrong before the list is
    # in, a line has a mark too many, never one too few. A list that names
    # the device takes the marks back; one that leaves it out makes it a
    # device kept here. A device seen before is marked the same way while no
    # list in names it, but it acts, and its lines count as any (`+` after the
    # key, messagestore ownChats).
    #
    # `marks {T P LEFT}` in a device's row: lines of it have the mark, none of
    # them sent before T (seconds), P the version it wrote under; LEFT 1, or
    # not there, whether a whole list has left the device out since. It goes
    # once the marks are taken back, so what failed is done at the next list.
    # The host is shown the mark of a device seen before only with LEFT: a
    # list that is simply not in, as after each start, says nothing against
    # it. That of one no list ever named it is not told while the process
    # that marked the first of its lines waits (Fresh); one that finds `marks`
    # as it starts tells it.

    # {jid device} -> 1.
    variable Fresh {}
    # How much earlier than it was sent a line may stand in the chat.
    typevariable MARKS_SLACK_S 604800

    # What the lists of $jid that are in say of its $dev, which wrote under
    # $p: `named` by either version's; `left` where $p's is in and one, whole,
    # leaves it out; else "", nothing yet. A list that could not be read, or
    # none on the server, is not whole and says nothing.
    method says {jid dev p} {
        if {[llength [$omemo ListedProfiles $jid $dev]]} { return named }
        if {![$omemo ListKnown $jid $p]} { return "" }
        foreach q $::xmpp::client::omemo::PROFILES { if {[$omemo ListWhole $jid $q]} { return left } }
        return ""
    }

    # How many devices of $jid no list has named yet.
    method early {jid} {
        set n 0
        dict for {- row} [$omemo RowsOf $jid] { if {[dict getdef $row early ""] ne ""} { incr n } }
        return $n
    }

    # A line of $jid's $dev, sent at $when (0 for now), has the mark, no list
    # in naming the device.
    method noted {jid dev p when} {
        set row [$omemo Row $jid $dev]
        if {![dict exists $row marks]} { dict set Fresh [list $jid $dev] 1 }
        if {$when <= 0} { set when [tacky::clock seconds] }
        set marks [dict getdef $row marks ""]
        if {$marks eq "" || $when < [lindex $marks 0]} {
            $self Mark $jid $dev [list $when $p {*}[lrange $marks 2 end]]
        }
    }

    # `marks` of $jid's $dev. The row in memory has it where the store failed:
    # the next list goes by that, and the row's next write stores it.
    method Mark {jid dev marks} {
        set row [dict replace [$omemo Row $jid $dev] marks $marks]
        if {[catch {$omemo PutRow $jid $dev $row} err]} {
            jlog warn "OMEMO $jid/$dev: its marked lines not noted in the store: $err"
            $omemo SetRow $jid $dev $row
        }
    }

    # A list leaves $dev, seen before, out: the host is told of the marks its
    # lines have, once.
    method left {jid dev} {
        dict unset Fresh [list $jid $dev]
        set row [$omemo Row $jid $dev]
        lassign [dict getdef $row marks ""] since p left
        if {$since eq "" || $left eq "1"} return
        $self Mark $jid $dev [list $since $p 1]
        $self Lines show $jid [dict get $row key] $since
    }

    # The lines $jid wrote under $key since $since: the marks `lift`ed, or as
    # they are (`show`); told where $tell. 0 where that failed. A contact's are
    # lifted in the whole chat: a correction marks a line of any age.
    method Lines {how jid key since {tell 1}} {
        set from [expr {$how eq "lift" && $jid ne [$omemo AccountJid] ? 0 : $since - $MARKS_SLACK_S}]
        if {[catch {$client message UnlistedLines $how $jid $key $from $tell} err]} {
            jlog warn "OMEMO $jid: the marks of what a device wrote ($how) not done: $err"
            return 0
        }
        return 1
    }

    # A message of $jid's $dev, seen before, sent at $when, was read: 1 where
    # its row is to be marked, no list in naming the device. What it does
    # counts all the same: another client may have written over the list for
    # a moment.
    method seen {jid dev p when} {
        set says [$self says $jid $dev $p]
        if {$says eq "named"} { return 0 }
        $self noted $jid $dev $p $when
        if {$says eq "left" && ![$omemo ListComing $jid $p]} { $self left $jid $dev }
        return 1
    }

    # A list of $jid's is in: what it says of those kept here, and of the
    # devices above.
    method listIn {jid} {
        $self Listed $jid
        set gone 0
        dict for {dev row} [$omemo RowsOf $jid] {
            set p [dict getdef $row early [lindex [dict getdef $row marks ""] 1]]
            if {$p eq "" || [set says [$self says $jid $dev $p]] eq ""} continue
            set was [dict exists $Fresh [list $jid $dev]]
            set since [lindex [dict getdef $row marks 0] 0]
            set key [dict get $row key]
            set out early
            if {$says eq "named"} {
                if {[$self Lines lift $jid $key $since [expr {!$was}]]} { lappend out marks }
            } elseif {[dict exists $row early] && ([dict get $row trust] ni {trusted untrusted} || [dict getdef $row blind 0])} {
                # (Not one the user decided on.)
                jlog inform "OMEMO $jid/$dev: made known under $p before a device list\
                    that does not name it; forgotten"
                $self Keep $jid $dev $p $row
                $omemo ForgetDevice $jid $dev
                set gone 1
                set out {}
            }
            dict unset Fresh [list $jid $dev]
            set new [dict remove $row {*}$out]
            if {$new ne $row} { $omemo PutRow $jid $dev $new }
            if {$says ne "left"} continue
            if {![dict exists $row early]} { $self left $jid $dev } elseif {$was} { $self Lines show $jid $key $since }
        }
        if {$gone} { $omemo EmitTrustList $jid 1 }
    }

    # The device of $row, which the list leaves out, kept here where one may be.
    method Keep {jid dev p row} {
        set key [dict get $row key]
        set sess [$omemo Session $jid $dev $p]
        set others [lsearch -all -inline -not -exact [$omemo JidsOfKey $key] $jid]
        dict for {d r} [$omemo RowsOf $jid] {
            if {$d != $dev && [dict get $r key] eq $key} { lappend others $jid }
        }
        if {$sess eq "" || [llength $others] || [llength [$self jidsOfKey $key]] || $key eq [$omemo own_fingerprint]
                || [dict size [dict getdef $Rows $jid {}]] >= $::xmpp::client::omemo::UNLISTED_MAX} return
        set new [dict create key $key key_v2 [dict getdef $row key_v2 ""] profile $p \
            first_seen [dict get $row first_seen] last_active [dict get $row last_active]]
        $omemo Commit [$self KeepOps $jid $dev $new $sess]
        dict set Rows $jid $dev $new
    }

    # Those kept here that a list of $jid's names now become devices like any
    # other, to be decided on as a new one is.
    method Listed {jid} {
        foreach dev [dict keys [dict getdef $Rows $jid {}]] {
            if {![llength [$omemo ListedProfiles $jid $dev]]} continue
            set old [$self of $jid $dev]
            set p [dict get $old profile]
            set key [dict get $old key]
            if {[$omemo Row $jid $dev] ne "" || [$self Refuses $jid $dev $key] ne ""} {
                $self forget $jid $dev
                continue
            }
            set trust [$omemo NewRowTrust $jid $dev]
            set row [dict create key $key trust [if {$trust eq ""} {string cat undecided} else {string cat $trust}] new_key "" \
                proven [list $p] first_seen [dict get $old first_seen] last_active [dict get $old last_active] \
                marks [list 0 $p]]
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
    # under $fp (message.tcl SenderUntrusted): 2, unlisted; but as for any row
    # of a device seen before that no whole list has left out, or while this
    # process waits for the list that says so (Fresh).
    method untrusted {jid fp} {
        dict for {dev row} [$omemo RowsOf $jid] {
            if {[dict get $row key] ne $fp} continue
            if {[dict exists $row early] ? [dict exists $Fresh [list $jid $dev]]
                    : [lindex [dict getdef $row marks ""] 2] ne "1"} {
                return [$omemo senderUntrusted $jid $fp]
            }
        }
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
