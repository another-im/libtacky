if 0 {
    tacky_matrix_todevice - messages for one device, <to-device/> (megolm-0 3),
    out and in: the part `todevice`.

    Out, a stanza to the account's bare JID, no larger than TODEVICE_MAX; one
    that comes back as an error has the room key it carried go again.

    In, a message is taken first and worked through after: filed in the inbox
    with its mark, so that a second copy (a carbon, the archive's) is known, then
    done in the order it came and let go. One whose sender's keys are read
    first waits, with the later ones of that sender alone: at most
    ASIDE_USER of one and ASIDE_MAX of all, ASIDE_KEEP_MS long.

    The face:
      start                  a new stream: who waits is asked for again
      ToDevice TYPE MSGS ?CMD?    {mxid dev content} each; CMD hears the devices
                             with no address
      OnNativeToDevice STANZA, TakesArchived NODE   one that came, live or archived
      Work                   the inbox worked through
      keysCame MXID, asking  a user's keys were read; whether any are being read
      SetAside, ItemDone, AsideTrim   an item's end, or its wait (olmsessions.tcl)
      AsideDue NOW           those due for another try (the minute's tick)

    What it holds to: a message counts from an account's own address, sent to
    ours, not our own echo, never a room's or an occupant's; for this device's
    id or one it had before; once; of a bounded size. In the clear nothing is
    taken but a verification, a request for a key, and a refusal of one.

    In the store: inbox/<seq>, seq, tdseen (rows.tcl's head).
}

tacky::type tacky_matrix_todevice {
    option -client -readonly yes
    option -matrix -readonly yes
    option -rows -readonly yes
    option -olmsessions -readonly yes
    option -olmdevice -readonly yes
    option -verifications -readonly yes
    option -olmusers -readonly yes
    option -keysin -readonly yes

    variable client
    # The facade (matrix.tcl): everything of the module this part does not own.
    variable matrix
    # The module's rows (rows.tcl).
    variable olmrows
    # The part `keysin`.
    variable keysin
    # The part `users`.
    variable olmusers
    # The part `verification`.
    variable verifications
    # The part `device`.
    variable olmdevice
    # The part `sessions`.
    variable olmsessions

    # 1 while the inbox is worked through.
    variable Working 0
    # Senders whose items wait -> `asked` while their keys are being read, or
    # {TRIES DUE}: the read failed, and is tried again when their keys come
    # another way (OnNativeItems), at DUE (Tick), and at the next session.
    variable Aside {}
    # sender -> how often a read of its keys failed.
    variable AsideTries {}

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set matrix $options(-matrix)
        set olmrows $options(-rows)
        set olmsessions $options(-olmsessions)
        set olmdevice $options(-olmdevice)
        set verifications $options(-verifications)
        set olmusers $options(-olmusers)
        set keysin $options(-keysin)
    }

    method start {} { set Aside [dict create] }

    # MXID's keys were read: what waited after a failed read goes on.
    method keysCame {mxid} {
        if {[dict getdef $Aside $mxid asked] ne "asked"} { $self AsideOver $mxid }
    }
    method asking {} { expr {"asked" in [dict values $Aside]} }

    # <to-device/> iqs: MSGS a list of {mxid dev content-typed}, in as many
    # iqs as keep each one's JSON under TODEVICE_MAX bytes (the gateway
    # refuses one over 64 KiB with <too-large/>). CMD, when given, hears the
    # {mxid dev ...} of every iq the gateway did not take, once all answered
    # (AUDIT-B B6: one iq for every recipient of a room key, its refusal
    # ignored, every recipient marked as having the key).
    method ToDevice {etype msgs {cmd ""}} {
        set failed {}
        if {[llength $msgs]} { set failed [$self ToDeviceNative $etype $msgs] }
        if {$cmd ne ""} { {*}$cmd $failed }
    }

    # MSGS ({mxid dev text} ...) of native users as <message/> stanzas to
    # their bare JIDs, each under TODEVICE_MAX; the {mxid dev ...} that
    # could not go (a user met at no JID).
    method ToDeviceNative {etype msgs} {
        set failed {}
        set by [dict create]
        foreach m $msgs {
            lassign $m mxid dev content
            set jid [$olmusers JidOf $mxid]
            if {$jid eq ""} { lappend failed $mxid $dev; continue }
            dict lappend by $jid [list $dev [::tacky::xmpp::matrix::jtext $content]]
        }
        set max $::tacky::xmpp::client::matrix::TODEVICE_MAX
        dict for {jid list} $by {
            set cur {}
            set size 0
            foreach e $list {
                set n [string length [encoding convertto utf-8 [lindex $e 1]]]
                if {[llength $cur] && $size + $n > $max} {
                    $self WriteToDevice $jid $etype $cur
                    set cur {}
                    set size 0
                }
                lappend cur $e
                incr size $n
            }
            if {[llength $cur]} { $self WriteToDevice $jid $etype $cur }
        }
        return $failed
    }

    method WriteToDevice {jid etype list} {
        set txn [::tacky::xmpp::matrix::txn_id]
        if {[catch {$client write [j message -to $jid -type chat -id $txn {
            j to-device -ns $::tacky::xmpp::client::matrix::NSM -type $etype -txn $txn {
                foreach e $list { j device -id [lindex $e 0] -body [lindex $e 1] }
            }
            j store -ns urn:xmpp:hints
        }]} err]} {
            jlog inform "matrix: a $etype to-device for $jid was not written: $err"
        }
    }

    # A <to-device/> that came (live, a carbon, the archive): 1 always (the
    # stanza is this module's and no row). Taken only as megolm-0 §3 has
    # it: no groupchat, no room's private message, addressed to our own
    # bare JID, not our own echo; each <device/> for this device (or `*`)
    # once, filed in the inbox and worked through in order.
    method OnNativeToDevice {stanza} {
        if {[xsearch $stanza -get @type] eq "error"} {
            $self OnToDeviceBounced $stanza
            return 1
        }
        if {[xsearch $stanza -get @type] eq "groupchat" || ![$matrix Enabled] || [$olmdevice Acc] eq ""} { return 1 }
        set td [xsearch $stanza to-device -ns $::tacky::xmpp::client::matrix::NSM -get node]
        set from [xsearch $stanza -get @from]
        set to [xsearch $stanza -get @to]
        set me [$client bare]
        if {$from eq ""} { set from $me }
        if {[catch {jid norm $from} full] || [catch {jid norm [jid bare $from]} fb]} { return 1 }
        if {$to ne "" && ([catch {jid norm [jid bare $to]} tb] || $tb ne $me)} { return 1 }
        if {$full eq [jid norm [$client cget -jid]]} { return 1 }
        if {![catch {$client muc IsKnown $fb} room] && $room} { return 1 }
        set sender [$olmusers MxidOfJid $fb]
        if {$sender eq ""} { return 1 }
        set etype [xsearch $td -get @type]
        set txn [xsearch $td -get @txn]
        # Ours: this device's id, and the ids it had before with the same
        # keys (megolm-0 §1.2: a resource the server made it change moves
        # the id; what was sent to the old one while it was away is still
        # sealed to this device's keys).
        set mine [linsert [$olmrows A retired {}] 0 [$olmrows OwnDevice]]
        set ops {}
        set seq [$olmrows Get seq 0]
        set seen [$olmrows Get tdseen]
        set took 0
        foreach d [xsearch $td device] {
            set id [xsearch $d -get @id]
            if {$id ni $mine && $id ne "*"} continue
            set text [string trim [xsearch $d -get body]]
            if {$text eq "" || [string length $text] > 2 * $::tacky::xmpp::client::matrix::TODEVICE_MAX} continue
            set mark [string range [binary encode hex [::tacky::crypto::digest sha-256 \
                [encoding convertto utf-8 "$sender\x00$etype\x00$txn\x00$id\x00$text"]]] 0 31]
            if {[dict exists $seen $mark]} continue
            dict set seen $mark 1
            incr seq
            set node [j to-device -ns $::tacky::xmpp::client::matrix::NS -type $etype -sender $sender -body $text]
            lappend ops [$olmrows PutOp inbox/[format %020d $seq] \
                [dict create tag to-device sender $sender at [tacky::clock milliseconds] \
                    xml [::tacky::core::xml::write $node]]]
            incr took
        }
        if {!$took} { return 1 }
        $olmusers NoteJid $sender $fb
        set over [expr {[dict size $seen] - $::tacky::xmpp::client::matrix::TDSEEN_MAX}]
        if {$over > 0} { set seen [dict remove $seen {*}[lrange [dict keys $seen] 0 $over-1]] }
        lappend ops [$olmrows PutOp seq $seq] [$olmrows PutOp tdseen $seen]
        $olmrows commit $ops
        $self Work
        return 1
    }

    # The account archive's copy of a stanza (message.tcl's catch-up): 1
    # when it is a to-device message, which is taken here and is no row.
    method TakesArchived {node} {
        if {[ToDeviceNode $node] eq ""} { return 0 }
        $self OnNativeToDevice $node
        return 1
    }

    # Our <to-device/> came back as an error (the peer's server or the
    # gateway could not deliver it): the devices it named, or every device
    # of that account when it names none, may not have got what it carried:
    # the next send shares it again. They stay on the session's list all the
    # same (`maybe`): an error is anybody's word between us, and a device that
    # did get the key is one the session must end for (roomsession Outbound).
    method OnToDeviceBounced {stanza} {
        set from [xsearch $stanza -get @from]
        if {$from eq "" || [catch {jid norm [jid bare $from]} fb]} return
        # Only a bounce of what we sent there: an error "from" a JID we
        # wrote to (never one a stranger makes up for an account we share
        # nothing with).
        set m [$olmusers MxidOfJid $fb]
        if {$m eq "" || [$olmusers JidOf $m] ne $fb} return
        set td [xsearch $stanza to-device -ns $::tacky::xmpp::client::matrix::NSM -get node]
        set named [if {$td ne ""} {xsearch $td device -gather @id}]
        set n 0
        foreach k [concat [$olmrows Keys megolm_out/*] [$olmrows Keys megolm_sas/*]] {
            set o [$olmrows Get $k]
            set shared [dict getdef $o shared {}]
            set changed 0
            dict for {who v} $shared {
                if {$v ne "1"} continue
                set i [string last / $who]
                if {[string range $who 0 $i-1] ne $m} continue
                if {[llength $named] && [string range $who $i+1 end] ni $named} continue
                dict set shared $who maybe
                set changed 1
            }
            if {$changed} {
                dict set o shared $shared
                $olmrows Put $k $o
                incr n
            }
        }
        if {$n} { jlog inform "matrix: a to-device message to $fb came back; its room keys go again at the next send" }
    }

    # The taken items, oldest first. An item whose work waits for an answer
    # (an Olm message from a device whose keys are asked first) stays in the
    # inbox until that answer (rule 5 kept for that path too), and with it
    # the later ones of its sender, whose order counts; nobody else's wait.
    method Work {} {
        if {$Working} return
        set Working 1
        try {
            foreach k [$olmrows Keys inbox/*] {
                set item [$olmrows Get $k]
                if {[dict exists $Aside [$self ItemSender $item]]} continue
                set r ""
                if {[catch {$self Item [dict get $item tag] [::tacky::core::xml::parse [dict get $item xml]] $k} r]} {
                    jlog warn "matrix: a gateway item was dropped: $r"
                    set r ""
                }
                if {$r eq "wait"} {
                    # (A read that failed at once has set it aside already.)
                    set sender [$self ItemSender $item]
                    if {![dict exists $Aside $sender]} { dict set Aside $sender asked }
                    continue
                }
                if {[$olmrows Has $k]} { $olmrows Del $k }
            }
            $self AsideTrim
        } finally {
            set Working 0
        }
    }

    # The user an inbox item is from (its row says it; one an older version
    # filed has it in its XML alone).
    method ItemSender {item} {
        if {[dict exists $item sender]} { return [dict get $item sender] }
        if {[catch {xsearch [::tacky::core::xml::parse [dict get $item xml]] -get @sender} sender]} { return "" }
        return $sender
    }

    # One item; "wait" when it is not done yet (ItemDone ends it).
    method Item {tag node {key ""}} {
        if {$tag ne "to-device"} { return "" }
        set etype [xsearch $node -get @type]
        set sender [xsearch $node -get @sender]
        set content [::tacky::xmpp::matrix::jparse [xsearch $node -get body]]
        return [$self OnToDevice $etype $sender $content $key]
    }

    # One to-device event for this device.
    method OnToDevice {etype sender content {key ""}} {
        switch -glob -- $etype {
            m.room.encrypted { return [$olmsessions OnOlm $sender $content $key] }
            m.key.verification.* { $verifications SasToDevice $etype $sender $content }
            m.room_key_request { $keysin OnKeyRequest $sender "" $content }
            m.room_key.withheld - org.matrix.room_key.withheld { $keysin OnWithheld $sender $content }
            m.dummy {}
            default { jlog debug "matrix: a to-device $etype from $sender ignored" }
        }
    }

    # The waiting item KEY of SENDER is done (or dropped): out of the inbox,
    # and the sender's others worked through.
    method ItemDone {key sender} {
        if {$key eq ""} return
        if {[$olmrows Has $key]} { $olmrows Del $key }
        $self AsideOver $sender
    }

    # SENDER's keys were not read: its items wait, the next try a minute
    # from now, then twice as long each time, an hour at most.
    method SetAside {sender} {
        lassign [dict getdef $AsideTries $sender 0] n
        dict set AsideTries $sender [incr n]
        dict set Aside $sender [list $n [expr {[tacky::clock milliseconds] + min(60000 << min($n - 1, 6), 3600000)}]]
    }

    method AsideOver {sender} {
        if {![dict exists $Aside $sender]} return
        dict unset Aside $sender
        $matrix LaterDo [mymethod Work]
    }

    # The senders due for another try at NOW.
    method AsideDue {now} {
        dict for {sender st} $Aside {
            if {$st ne "asked" && $now >= [lindex $st 1]} { $self AsideOver $sender }
        }
    }

    # What waits for keys that could not be read is bounded: ASIDE_KEEP_MS
    # old at most, ASIDE_USER items a sender (our own account's devices have
    # no such bound) and ASIDE_MAX in all, the oldest let go first, and those
    # of people we share nothing with before any other's. What waits for a
    # read under way is let be: its answer is a moment off.
    method AsideTrim {} {
        if {![dict size $Aside]} {
            set AsideTries [dict create]
            return
        }
        set now [tacky::clock milliseconds]
        set by [dict create]
        set drop {}
        set me [$olmrows OwnMxid]
        foreach k [lreverse [$olmrows Keys inbox/*]] {
            set item [$olmrows Get $k]
            set sender [$self ItemSender $item]
            if {[dict getdef $Aside $sender asked] eq "asked"} continue
            set at [dict getdef $item at ""]
            if {($at ne "" && $now - $at >= $::tacky::xmpp::client::matrix::ASIDE_KEEP_MS)
                    || ($sender ne $me
                        && [llength [dict getdef $by $sender {}]] >= $::tacky::xmpp::client::matrix::ASIDE_USER)} {
                lappend drop $k
            } else {
                dict lappend by $sender $k
            }
        }
        set strangers {}
        set known {}
        set n 0
        dict for {sender ks} $by { incr n [llength $ks] }
        if {$n > $::tacky::xmpp::client::matrix::ASIDE_MAX} {
            dict for {sender ks} $by {
                if {[$olmusers Fellow $sender]} { lappend known {*}$ks } else { lappend strangers {*}$ks }
            }
            lappend drop {*}[lrange [concat [lsort $strangers] [lsort $known]] 0 \
                [expr {$n - $::tacky::xmpp::client::matrix::ASIDE_MAX - 1}]]
        }
        if {![llength $drop]} return
        jlog warn "matrix: [llength $drop] to-device message(s) let go: their senders' keys could not be read"
        $olmrows commit [lmap k $drop { $olmrows DelOp $k }]
    }
}
namespace eval ::tacky_matrix_todevice { namespace path [list ::tacky_matrix {*}[namespace path]] }
