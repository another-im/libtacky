if 0 {
    tacky_matrix_users - the users this device knows, by their nodes (megolm-0
    2.3): the part `users`.

    A user is a Matrix user id, an XMPP account's reckoned from its address;
    two doors go between the two, MxidOfJid and JidOf, and nothing else in the
    module does. His devices, his master key and how each was signed come from
    his node alone: read when asked for (Query), when the node says it
    changed, and filed in one place (TakeUserKeys).

    The face:
      start, stop            the stream came, went
      MxidOfJid JID, JidOf MXID, NoteJid MXID JID   the two doors; an address met
      HasOwnServer JID, IsNativeUser MXID   reached at his own server, by no gateway
      Query USERS CMD        their nodes read; CMD hears 1, or 0 where one was not
      QueryOwn, OwnRead      our own; 0 not asked, 1 asked, 2 read
      OnNodeEvent, NotifyFrom   a node's +notify
      StaleOf USERS ?LOOK?   those of them whose nodes are to be read first:
                             {to be waited for, for a moment alone}
      QueryFor MUST REST CMD  read so, for a line
      DevicesOf MXID         {device row ...}
      DeviceByCurve, UsersByCurve, MxidOfEd   whose a key is
      ResolveDevice FULL CMD the device a full JID is
      RoomsOf MXID, Fellow MXID   the rooms he is in; whether he is known to us
      MembersTold, DevicesChangedFor MXID   his rooms told; their sessions to rotate

    What it holds to: what was read before the session is old, since a node's
    event is said once, to who is there; a key that changed under a device's id
    blocks the device; a master key missing from an answer is no change; one
    that changed ends the user's verification, is told once, and no session
    from before it goes on; a device verified through the chain has its
    signature; one that is gone keeps its key and trust for when it comes back;
    a read that failed says nothing, our own least of all.

    In the store: user/, device/, devgone/, devx/, jid/ (rows.tcl's head).
}

tacky::type tacky_matrix_users {
    option -client -readonly yes
    option -matrix -readonly yes
    option -rows -readonly yes
    option -todevices -readonly yes
    option -olmdevice -readonly yes
    option -syncedkeys -readonly yes
    option -crosssigning -readonly yes
    option -bridge -readonly yes
    option -devicetrust -readonly yes

    variable client
    # The facade (matrix.tcl): everything of the module this part does not own.
    variable matrix
    # The module's rows (rows.tcl).
    variable olmrows
    # The part `devicetrust`.
    variable devicetrust
    # The part `todevice`.
    variable todevices
    # The part `device`.
    variable olmdevice
    # The part `secrets`.
    variable syncedkeys
    # The part `crosssign`.
    variable crosssigning
    # The part `bridge`.
    variable bridge

    # 1 between start and stop.
    variable Live 0
    # 1 once our own user's keys were asked this stream, 2 once answered.
    variable OwnQueried 0
    # The reads under way, a number -> {left N ok 0|1}.
    variable QuerySeq 0
    variable QueryState {}
    # The reads a line waits for, a number -> {cmd must 0|N rest 0|N}.
    variable ReadsFor {}
    # User ids whose node's event waits for idle.
    variable NodeDue {}
    # user id -> 0, his node read in this session with no event of it since;
    # or when a read that failed may be made again, ms.
    variable ReadNow {}

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set matrix $options(-matrix)
        set olmrows $options(-rows)
        set todevices $options(-todevices)
        set olmdevice $options(-olmdevice)
        set syncedkeys $options(-syncedkeys)
        set crosssigning $options(-crosssigning)
        set bridge $options(-bridge)
        set devicetrust $options(-devicetrust)
    }

    method start {} {
        set Live 1
        set OwnQueried 0
        set NodeDue [dict create]
        set ReadNow [dict create]
        set ReadsFor [dict create]
    }
    # (A line that waits for a read is planned anew in the next stream.)
    method stop {} {
        set Live 0
        set ReadsFor [dict create]
    }

    # 1 once our own user's keys were asked this stream, 2 once read.
    method OwnRead {} { return $OwnQueried }

    method QueryOwn {} {
        set me [$olmrows OwnMxid]
        if {$me eq ""} return
        set OwnQueried 1
        $self Query [list $me] [mymethod OnOwnQueried]
    }

    # Our own node read (or not). A read that failed (a timeout, an error
    # other than item-not-found) is not "no cross-signing item": taken for
    # one, a device without our seeds would make new ones and replace the
    # account's keys for every contact (FR13 C2). It is asked again
    # OWN_RETRY_MS later, and nothing is made meanwhile.
    method OnOwnQueried {ok} {
        if {!$ok} {
            set OwnQueried 0
            jlog inform "matrix: our own keys were not read; asked again in\
                [expr {$::tacky::xmpp::client::matrix::OWN_RETRY_MS / 1000}] s"
            $matrix AfterDo $::tacky::xmpp::client::matrix::OWN_RETRY_MS [mymethod RetryOwn]
            return
        }
        set OwnQueried 2
        $crosssigning MaybeBootstrap
    }

    method RetryOwn {} {
        if {$Live && !$OwnQueried} { $self QueryOwn }
    }

    # Ask the gateway for USERS' keys (pages of QUERY_PAGE); CMD hears 1|0.
    method Query {users cmd} {
        set users [lsort -unique $users]
        # Every user's keys are its PEP node's (megolm-0 §2.3): an XMPP
        # account's own, a Matrix user's as the gateway serves it at
        # u%srv@G (megolm-0 §10). One met at no JID has none to read.
        set known {}
        foreach u $users {
            if {[$self JidOf $u] ne ""} { lappend known $u }
        }
        if {![llength $known]} { {*}$cmd 0; return }
        set state [dict create left [llength $known] ok [expr {[llength $known] == [llength $users]}]]
        set token [incr QuerySeq]
        dict set QueryState $token $state
        foreach u $known { $self QueryNative $u [mymethod OnNativeQueried $token $cmd] }
    }

    # Of USERS, those to be read before a line is sealed for them: one never
    # read, or not for QUERY_MAX_AGE_MS; and, since a change while we were away
    # was told to nobody, one not read since the session began or since his
    # node's last event. Of these last, every one the user verified something
    # of, and of the others the QUERY_PAGE read longest ago: in a big room the
    # rest have their turn at the next lines. Two lists: those the line waits
    # for, the verified and who was never read; and those it waits READ_WAIT_MS
    # for, being in no danger of more than it was without the read. A read that
    # failed is not made again for a minute (one never read has his devices
    # still to come, and is asked each time). LOOK 1: for who only shows them
    # (matrix state): of a room with more than QUERY_PAGE to be read the
    # verified alone.
    method StaleOf {users {look 0}} {
        set now [tacky::clock milliseconds]
        set must {}
        set rest {}
        set turns {}
        foreach m $users {
            set u [$olmrows Get user/$m]
            set at [dict getdef $u fetched_at 0]
            set read [dict getdef $ReadNow $m -1]
            set old [expr {$u eq "" || $now - $at > $::tacky::xmpp::client::matrix::QUERY_MAX_AGE_MS}]
            if {$read == 0 && !$old} continue
            if {$read > $now} {
                if {$u eq "" && !$look} { lappend rest $m }
                continue
            }
            if {($u eq "" && !$look) || [$devicetrust UserVerified $m]} {
                lappend must $m
            } elseif {$old && !$look} {
                lappend rest $m
            } else {
                lappend turns [list $at $m]
            }
        }
        set page $::tacky::xmpp::client::matrix::QUERY_PAGE
        if {!$look || [llength $turns] <= $page} {
            foreach e [lrange [lsort -integer -index 0 $turns] 0 $page-1] { lappend rest [lindex $e 1] }
        }
        list $must $rest
    }

    # The nodes of MUST and REST read for a line (StaleOf's two): CMD hears 1
    # once all of MUST answered, and REST did or had its time.
    method QueryFor {must rest cmd} {
        set tok [incr QuerySeq]
        dict set ReadsFor $tok [dict create cmd $cmd must [llength $must] rest [llength $rest]]
        if {[llength $rest]} {
            $matrix AfterDo $::tacky::xmpp::client::matrix::READ_WAIT_MS [mymethod QueryLate $tok $rest]
            $self Query $rest [mymethod QueryPart $tok rest]
        }
        if {[llength $must]} { $self Query $must [mymethod QueryPart $tok must] }
    }
    # Who of REST has not answered in time is not waited for again for a minute,
    # his answer taken whenever it comes.
    method QueryLate {tok rest} {
        if {![dict exists $ReadsFor $tok]} return
        foreach m $rest {
            if {[dict getdef $ReadNow $m -1] == -1} { dict set ReadNow $m [expr {[tacky::clock milliseconds] + 60000}] }
        }
        $self QueryPart $tok rest 0
    }
    method QueryPart {tok part ok} {
        if {![dict exists $ReadsFor $tok]} return
        dict set ReadsFor $tok $part 0
        set r [dict get $ReadsFor $tok]
        if {[dict get $r must] || [dict get $r rest]} return
        dict unset ReadsFor $tok
        {*}[dict get $r cmd] 1
    }

    method OnNativeQueried {token cmd ok} {
        if {![dict exists $QueryState $token]} return
        set st [dict get $QueryState $token]
        if {!$ok} { dict set st ok 0 }
        dict incr st left -1
        dict set QueryState $token $st
        if {[dict get $st left] <= 0} {
            dict unset QueryState $token
            {*}$cmd [dict get $st ok]
        }
    }

    method QueryNative {mxid cmd} {
        set jid [$self JidOf $mxid]
        if {$jid eq ""} { {*}$cmd 0; return }
        $matrix Iq get $jid [j pubsub -ns http://jabber.org/protocol/pubsub {
            j items -node $::tacky::xmpp::client::matrix::NSM
        }] [mymethod OnNativeItems $mxid $jid $cmd]
    }

    # The node's items as one <keys-query/> answer's <user/>, which
    # TakeUserKeys files: only items that check (megolm::check_device), the
    # cross-signing keys as they are (TakeUserKeys checks them), each
    # device's fallback key and binding kept beside it.
    method OnNativeItems {mxid jid cmd verdict answer} {
        set J ::tacky::xmpp::matrix
        if {$verdict ne "ok"} {
            if {[lindex $answer 0] ne "item-not-found"} {
                jlog inform "matrix: the keys of $jid were not read: [ErrorText $answer]"
                dict set ReadNow $mxid [expr {[tacky::clock milliseconds] + 60000}]
                {*}$cmd 0
                return
            }
            set items {}
        } else {
            set items [xsearch $answer pubsub items item]
        }
        set ns $::tacky::xmpp::client::matrix::NSM
        set gwUser [expr {[lindex [$bridge userOf $jid] 1] eq "gateway"}]
        set dks [${J}::jobj]
        set obj [${J}::jobj]
        set ops {}
        set seen {}
        foreach item $items {
            set id [xsearch $item -get @id]
            if {$id eq $::tacky::xmpp::megolm::ITEM_XSIGN} {
                set cs [xsearch $item cross-signing -ns $ns -get node]
                if {$cs eq ""} continue
                foreach {tag key} {master master_key self-signing self_signing_key} {
                    set text [string trim [xsearch $cs $tag -get body]]
                    if {$text ne "" && ![catch {${J}::jparse $text} t]} { set obj [${J}::jput $obj $key $t] }
                }
                continue
            }
            set d [xsearch $item device -ns $ns -get node]
            if {$d eq ""} continue
            # (A Matrix user's device ids are whatever its homeserver has;
            # only an XMPP account's are megolm-0 §1.2's.)
            if {[catch {::tacky::xmpp::megolm::check_device $jid $id [xsearch $d -get @id] \
                            [xsearch $d keys -get body] [if {$gwUser} {string cat $mxid}]} dev]} {
                jlog inform "matrix: an item $id of $jid is no device: $dev"
                continue
            }
            set dks [${J}::jput $dks $id [dict get $dev keys]]
            lappend seen $id
            set fb ""
            if {![catch {::tacky::xmpp::megolm::check_fallback $mxid $id [dict get $dev ed25519] \
                             [xsearch $d fallback -get body]} f]} {
                set fb [dict create id [dict get $f id] key [dict get $f key]]
            }
            set bind ""
            set o [xsearch $d omemo -get node]
            if {$o ne ""} {
                set bind [dict create device [xsearch $o -get @device] sig [xsearch $o -get @sig] \
                    ed_sig [xsearch $o -get @ed-sig]]
            }
            set extra [dict create fallback $fb omemo $bind]
            if {[$olmrows Get devx/$mxid/$id] ne $extra} { lappend ops [$olmrows PutOp devx/$mxid/$id $extra] }
        }
        foreach k [$olmrows Keys devx/$mxid/*] {
            if {[lindex [split $k /] end] ni $seen} { lappend ops [$olmrows DelOp $k] }
        }
        if {[llength $ops]} { $olmrows commit $ops }
        set obj [${J}::jput $obj device_keys $dks]
        set u [j user -id $mxid -fresh 1 -native 1 -body [${J}::jtext $obj]]
        if {[catch {$self TakeUserKeys $u [expr {[llength $ops] > 0}]} err]} {
            jlog inform "matrix: the keys of $mxid were not taken: $err"
            dict set ReadNow $mxid [expr {[tacky::clock milliseconds] + 60000}]
            {*}$cmd 0
            return
        }
        if {![dict exists $NodeDue $mxid]} { dict set ReadNow $mxid 0 }
        if {$mxid eq [$olmrows OwnMxid]} { $self OwnNodeRead $seen }
        $devicetrust BindingsOf $mxid
        $todevices keysCame $mxid
        {*}$cmd 1
    }

    # Our own node as it is: our item missing from it (a server that lost
    # it, a node made anew) is published again.
    method OwnNodeRead {seen} {
        # A second device, or cross-signing keys, in our node: in use.
        $syncedkeys WantLists
        if {[$olmrows OwnDevice] ni $seen && [$olmrows A pep_hash] ne ""} {
            $olmrows SetA pep_hash ""
            $olmdevice PublishDevice
        }
    }

    # The node's +notify event of an account we know: its keys asked again,
    # the sessions shared with it due to rotate when a device is gone
    # (TakeUserKeys).
    method NotifyFrom {jid} {
        if {[catch {jid norm [jid bare $jid]} b]} { return 0 }
        set m [$self MxidOfJid $b]
        expr {$m ne "" && ($m eq [$olmrows OwnMxid] || [$self JidOf $m] eq $b)}
    }

    method OnNodeEvent {stanza} {
        if {![$matrix Enabled]} return
        set from [xsearch $stanza -get @from]
        if {$from eq ""} { set from [$client bare] }
        if {[catch {jid norm [jid bare $from]} b]} return
        set m [$self MxidOfJid $b]
        if {$m eq "" || ![$self NotifyFrom $b]} return
        # (A line sent before the answer is here reads the node itself.)
        $self ReadAgain $m
    }

    # What is here of MXID is known to be old.
    method ReadAgain {mxid} {
        dict unset ReadNow $mxid
        if {!$Live || [dict exists $NodeDue $mxid]} return
        dict set NodeDue $mxid 1
        $matrix LaterDo [mymethod NodeRefresh $mxid]
    }

    method NodeRefresh {mxid} {
        dict unset NodeDue $mxid
        if {!$Live} return
        $self QueryNative $mxid ::tacky_matrix::Ignore
    }

    # One <user/> of a <keys-query> answer into user/ and device/ rows. A
    # device whose Ed25519 key changed under its id is blocked (<KeyChanged>);
    # one seen first on a verified user is <NewDevice>.
    # CHANGED 1: what the caller keeps beside the keys (a binding) did. The
    # rooms' hosts hear <Members> only of a read that changed something: the
    # nodes of all contacts are read at a sign-in.
    method TakeUserKeys {u {changed 0}} {
        set mxid [xsearch $u -get @id]
        if {![regexp {^@[^:]+:.+$} $mxid]} return
        set text [xsearch $u -get body]
        set obj [::tacky::xmpp::matrix::jparse $text]
        set now [tacky::clock milliseconds]
        set ops {}
        set user [$olmrows Get user/$mxid]
        set dks [::tacky::xmpp::matrix::jget $obj device_keys]
        set fresh [expr {[xsearch $u -get @fresh] ne "0"}]
        # A non-answer: the gateway could not refresh the user (fresh='0'),
        # or names no device at all. What we hold stays as it is -- devices,
        # their trust, the master key -- and is asked again at the next send
        # (fetched_at untouched); only a user we hold nothing of takes it,
        # stale, to be asked again soon (B9, and B1's first step: an empty
        # answer was taken as "no master key", after which any master key
        # passed for the verified one).
        # (A PEP node read whole says what it says: an empty one is a user
        # with no devices, megolm-0 §2.3.)
        set native [expr {[xsearch $u -get @native] eq "1"}]
        if {!$fresh || (!$native && ![llength [::tacky::xmpp::matrix::jkeys $dks]])} {
            if {$user ne "" || [llength [$olmrows Keys device/$mxid/*]]} {
                jlog inform "matrix: keys of $mxid not refreshed (fresh [expr {$fresh}]); the copy here kept"
                return
            }
        }
        set master [::tacky::xmpp::matrix::jget $obj master_key]
        set self_ [::tacky::xmpp::matrix::jget $obj self_signing_key]
        set mpub ""
        set spub ""
        if {$master ne "" && ![catch {::tacky::xmpp::matrix::check_csk $master $mxid master} p]} { set mpub $p }
        set oldMaster [dict getdef $user master ""]
        if {$mpub eq "" && $oldMaster ne "" && $mxid ne [$olmrows OwnMxid]} {
            # A master key cannot be taken away in Matrix, only replaced:
            # one missing from an answer is not a change (the one held stays,
            # with its self-signing key), so it can neither clear the user's
            # verification nor let the next master key pass for this one.
            # Our own user is verified by our seeds alone, and a gateway that
            # lost our master key is given it again (MaybeBootstrap).
            set mpub $oldMaster
            set mj [dict getdef $user master_json ""]
            set master [expr {$mj eq "" ? "" : [::tacky::xmpp::matrix::jparse $mj]}]
            set sj [dict getdef $user self_json ""]
            if {$self_ eq "" && $sj ne ""} { set self_ [::tacky::xmpp::matrix::jparse $sj] }
        }
        if {$mpub ne "" && $self_ ne "" && ![catch {::tacky::xmpp::matrix::check_csk $self_ $mxid self_signing} p]
                && [::tacky::xmpp::matrix::verify_json $self_ $mxid ed25519:$mpub $mpub]} {
            set spub $p
        }
        set wasVerified [dict getdef $user verified 0]
        set own [expr {$mxid eq [$olmrows OwnMxid]}]
        set before [$devicetrust Identity $mxid $user]
        # Verified only while the master key is the one verified: kept when
        # unchanged, else re-derived from our own verification of it
        # (synced) or, for our own user, from our own seeds; any change of
        # the master key of a verified user clears it and is told.
        set verified [expr {$wasVerified && $oldMaster ne "" && $oldMaster eq $mpub}]
        set xv [$olmrows Get xsign_verified/$mxid]
        # (The one verified, where no record of it is left: his own row's.)
        set was [dict getdef $xv master [dict getdef $user was ""]]
        if {$was ne "" && $was eq $mpub} { set verified 1 }
        # His devices verified by themselves count under the master key he had
        # then (`under`); a row of an earlier version does not say which, and
        # has the one that was verified, else the one he had till now. Where he
        # had none, his first is the one they are under.
        set under $mpub
        foreach k [list $oldMaster $was] { if {$k ne ""} { set under $k } }
        set alone 0
        foreach {dev d} [$self DevicesOf $mxid] {
            if {[ByItself $d] && [UnderOf $d $under $mpub] eq ($oldMaster ne "" ? $oldMaster : $mpub)} { set alone 1 }
        }
        if {$mxid eq [$olmrows OwnMxid] && $mpub ne "" && $mpub eq [dict getdef [$crosssigning XsignPublic] master ""]} {
            set verified 1
        }
        dict set user verified $verified
        dict set user master $mpub
        # Another master key than the one verified, here or on another device
        # of ours: told once a key (`told`), whether this device saw the one
        # before or not.
        if {$verified} {
            set user [dict remove $user accepted was told under]
        } elseif {!$own} {
            if {$wasVerified && $xv eq ""} { dict set user was $oldMaster }
            if {$alone && $before ne "changed" && $oldMaster ne "" && $mpub ne $oldMaster} { dict set user under $oldMaster }
            if {[dict exists $user under] && [dict get $user under] eq ""} { dict set user under $mpub }
        }
        set replaced 0
        if {[$devicetrust Identity $mxid $user] ne "changed"} {
            set user [dict remove $user told]
            set tell [expr {$wasVerified && !$verified}]
        } else {
            set tell [expr {![dict exists $user told] || [dict get $user told] ne $mpub}]
            dict set user told $mpub
            set replaced $tell
        }
        # Told once it is filed: who hears it asks what is so now.
        set says {}
        if {$tell} {
            jlog inform "matrix: the master key of $mxid changed; what was verified of the user counts no more"
            lappend says key ""
        }
        dict set user master_json [expr {$master eq "" || $mpub eq "" ? "" : [::tacky::xmpp::matrix::jtext $master]}]
        dict set user self $spub
        dict set user self_json [expr {$spub eq "" ? "" : [::tacky::xmpp::matrix::jtext $self_]}]
        dict set user stream_id [xsearch $u -get @stream_id]
        dict set user fetched_at [expr {$fresh ? $now : 0}]
        dict set user fresh $fresh
        set held [$olmrows Get user/$mxid]
        foreach f {verified master self} {
            if {[dict getdef $held $f -] ne [dict get $user $f]} { set changed 1 }
        }
        set seen {}
        set trustTold {}
        # A user verified by a device of theirs alone (a SAS without the
        # master key, a bound OMEMO device), here or gone: as the rows stand
        # before this.
        set byDevice [dict exists $user under]
        foreach {dev d} [$self DevicesOf $mxid] {
            if {[ByItself $d] && !($own && $dev eq [$olmrows OwnDevice])} { set byDevice 1 }
        }
        # Master key of the devices verified by themselves that this read takes
        # away: he stays one of whom something was verified.
        set lost 0
        foreach dev [::tacky::xmpp::matrix::jkeys $dks] {
            set dk [::tacky::xmpp::matrix::jget $dks $dev]
            if {[catch {::tacky::xmpp::matrix::check_device_keys $dk $mxid $dev} keys]} {
                jlog inform "matrix: device $mxid $dev refused: $keys"
                continue
            }
            lappend seen $dev
            set old [$olmrows Get device/$mxid/$dev]
            if {$old eq "" && [$olmrows Has devgone/$mxid/$dev]} {
                # A device the gateway left out of an answer before: what we
                # knew of it comes back (its key checked as for any row).
                set old [$olmrows Get devgone/$mxid/$dev]
                lappend ops [$olmrows DelOp devgone/$mxid/$dev]
            }
            set ssk [expr {$spub ne "" && [::tacky::xmpp::matrix::verify_json $dk $mxid ed25519:$spub $spub]}]
            set d [dict create keys [::tacky::xmpp::matrix::jtext $dk] \
                curve25519 [dict get $keys curve25519] ed25519 [dict get $keys ed25519] \
                signed_by_ssk $ssk name [::tacky::xmpp::matrix::jval $dk unsigned device_display_name] \
                first_seen [dict getdef $old first_seen $now] last_used [dict getdef $old last_used 0] \
                trust [dict getdef $old trust unverified] verified_by [dict getdef $old verified_by ""]]
            if {!$own && ($old ne "") && [ByItself $old]} { dict set d under [UnderOf $old $under $mpub] }
            if {$old ne "" && [dict get $old ed25519] ne [dict get $keys ed25519]} {
                if {[dict getdef $d under -] eq $mpub} { set lost 1 }
                dict unset d under
                dict set d trust blocked
                dict set d verified_by ""
                lappend says key $dev
            } elseif {$old eq "" && !$ssk && ([dict getdef $user verified 0] || $byDevice)
                    && !($mxid eq [$olmrows OwnMxid] && $dev eq [$olmrows OwnDevice])} {
                # Our own account's too: a device added to it reads nothing
                # until verified (PlanSession), and the user is asked.
                lappend says new $dev
            }
            # A device that chains to a verified master key is verified. Not
            # one of ours the user took the trust back from (TakenBack).
            if {[dict get $d trust] ne "blocked" && $ssk && [dict getdef $user verified 0]
                    && ![TakenBack $d]} {
                dict set d trust verified
                dict set d verified_by master
                dict unset d under
            } elseif {[dict get $d verified_by] eq "master"} {
                dict set d trust unverified
                dict set d verified_by ""
            }
            if {$d ne [$olmrows Get device/$mxid/$dev]} {
                set changed 1
                lappend ops [$olmrows PutOp device/$mxid/$dev $d]
            }
            if {$old ne "" && [dict get $old trust] ne [dict get $d trust]} {
                lappend trustTold $dev [dict get $d trust]
            }
        }
        # Devices the gateway no longer lists are gone (their rows go), but
        # their key and trust are kept (devgone/): a device that comes back
        # is the one we knew, a blocked one stays blocked and another key
        # under its id is a changed key, whatever the gateway left out
        # between.
        foreach k [$olmrows Keys device/$mxid/*] {
            set dev [lindex [split $k /] end]
            if {$dev ni $seen && !($mxid eq [$olmrows OwnMxid] && $dev eq [$olmrows OwnDevice])} {
                set gone [$olmrows Get $k]
                set changed 1
                set g [dict create \
                    ed25519 [dict get $gone ed25519] curve25519 [dict get $gone curve25519] \
                    trust [dict get $gone trust] verified_by [dict getdef $gone verified_by ""] \
                    first_seen [dict getdef $gone first_seen 0] last_used [dict getdef $gone last_used 0]]
                if {!$own && [ByItself $gone]} {
                    dict set g under [UnderOf $gone $under $mpub]
                    if {[dict get $g under] eq $mpub} { set lost 1 }
                }
                lappend ops [$olmrows DelOp $k] [$olmrows PutOp devgone/$mxid/$dev $g]
                $self DevicesChangedFor $mxid
            }
        }
        # Those gone before are under the key he had till now too.
        if {!$own && $mpub ne $oldMaster} {
            foreach k [$olmrows Keys devgone/$mxid/*] {
                set g [$olmrows Get $k]
                if {![ByItself $g] || [dict getdef $g under ""] ne ""
                        || [string range $k [string length devgone/$mxid/] end] in $seen} continue
                lappend ops [$olmrows PutOp $k [dict replace $g under [UnderOf $g $under $mpub]]]
            }
        }
        if {$lost && !$own && !$verified && [$devicetrust Identity $mxid $user] ne "changed"} { dict set user under $mpub }
        lappend ops [$olmrows PutOp user/$mxid $user]
        $olmrows commit $ops
        if {$replaced} { $self DevicesChangedFor $mxid }
        foreach {what dev} $says {
            if {$what eq "new"} {
                $client emit matrix <NewDevice> -mxid $mxid -device $dev
            } else {
                $client emit matrix <KeyChanged> -mxid $mxid -device $dev
            }
        }
        foreach {dev t} $trustTold { $client emit matrix <DeviceTrust> -mxid $mxid -device $dev -trust $t }
        if {$replaced} { $devicetrust UserTold $mxid } elseif {$changed} { $self MembersTold $mxid }
    }

    # Whether the device/ row D was verified in itself, not through his master key.
    proc ByItself {d} { expr {[dict getdef $d trust ""] eq "verified" && [dict getdef $d verified_by ""] ne "master"} }
    # The master key it was under: where the row does not say, UNDER; where he
    # had none, FIRST.
    proc UnderOf {d under first} {
        set u [dict getdef $d under $under]
        if {$u eq ""} { return $first }
        return $u
    }

    # The hosts of the rooms MXID is in: what they show of it changed.
    method MembersTold {mxid} {
        foreach room [$self RoomsOf $mxid] {
            set jid [dict getdef [$olmrows Get room/$room] jid ""]
            if {$jid ne ""} { $client emit matrix <Members> -jid $jid }
        }
    }

    # The devices of MXID as {dev dict ...}.
    method DevicesOf {mxid} {
        set out {}
        foreach k [$olmrows Keys device/$mxid/*] {
            lappend out [lindex [split $k /] end] [$olmrows Get $k]
        }
        return $out
    }

    # The rooms MXID is a member of, by our room/ rows.
    method RoomsOf {mxid} {
        set out {}
        foreach k [$olmrows Keys room/*] {
            set r [$olmrows Get $k]
            if {[dict exists [dict getdef $r members {}] $mxid]} { lappend out [string range $k 5 end] }
        }
        return $out
    }

    # A member's devices changed: the outbound sessions of the rooms we
    # share with them rotate at the next send.
    method DevicesChangedFor {mxid} {
        foreach room [$self RoomsOf $mxid] {
            $matrix SessionEnd $room
        }
    }

    # The device of MXID whose Curve25519 key is CURVE: {dev record} or {}.
    method DeviceByCurve {mxid curve} {
        if {[regexp {[][*?\\]} $mxid]} {
            # Not a prefix (Keys globs it): as DevicesOf has it.
            foreach {dev d} [$self DevicesOf $mxid] {
                if {[dict get $d curve25519] eq $curve} { return [list $dev $d] }
            }
            return {}
        }
        # The first of MXID's devices in key order, as DevicesOf lists them.
        set pre device/$mxid/
        set best ""
        foreach k [$olmrows by curve25519 $curve] {
            if {[string equal -length [string length $pre] $pre $k]
                    && ($best eq "" || [string compare $k $best] < 0)} {
                set best $k
            }
        }
        if {$best eq ""} { return {} }
        list [lindex [split $best /] end] [$olmrows Get $best]
    }

    # The users (user/ rows) DeviceByCurve may find a device of CURVE for,
    # sorted: those one of whose devices has that key, and any whose
    # mxid DevicesOf would glob.
    method UsersByCurve {curve} {
        set out {}
        foreach k [$olmrows by curve25519 $curve] {
            set rest [string range $k 7 end]
            set p -1
            while {[set p [string first / $rest $p+1]] >= 0} {
                set u [string range $rest 0 $p-1]
                if {[$olmrows Has user/$u]} { dict set out $u 1 }
            }
        }
        foreach uk [lsearch -all -inline -regexp [$olmrows by namespace user] {[][*?\\]}] {
            dict set out [string range $uk 5 end] 1
        }
        lmap uk [lsort [lmap u [dict keys $out] { string cat user/ $u }]] { string range $uk 5 end }
    }

    # The user id of the device whose Ed25519 key is ED ("" for none here).
    # (A row's sender_fp may say it is only claimed, RowFp.)
    method MxidOfEd {ed} {
        if {[string match claimed:* $ed]} { set ed [string range $ed 8 end] }
        foreach k [lrange [lsort [$olmrows by ed25519 $ed]] 0 0] {
            return [join [lrange [split $k /] 1 end-1] /]
        }
        return ""
    }

    # Whether MXID is ourselves, a contact, or in a room with us.
    method Fellow {mxid} {
        expr {$mxid eq [$olmrows OwnMxid] || [llength [$self RoomsOf $mxid]] || [$self InRoster $mxid]}
    }

    # Whether MXID is a contact: a roster item whose JID is MXID's.
    method InRoster {mxid} {
        if {$mxid eq ""} { return 0 }
        if {[catch {$client roster get} items]} { return 0 }
        foreach it $items {
            set j [dict getdef $it jid ""]
            if {$j ne "" && ![catch {jid norm [jid bare $j]} b] && [$self MxidOfJid $b] eq $mxid} { return 1 }
        }
        return 0
    }

    # The user id of a bare JID: a Matrix user's behind a gateway of ours
    # (u%srv@G), else the one the JID fixes (megolm-0 §1.1); "" for none, any
    # other JID at the gateway (a room's, a second spelling of a user's) too.
    method MxidOfJid {bare} {
        lindex [$bridge userOf $bare] 0
    }

    # The bare JID a user id is reached at, as this device met it ("" when
    # it never did): the user id of that JID is checked to be MXID, so the
    # row can only say what MxidOfJid says.
    method JidOf {mxid} {
        set j [$olmrows Get jid/$mxid]
        if {$j ne "" || $mxid eq ""} { return $j }
        # An account of our own server, met only as a member of a Matrix
        # room: its keys are in its own node, and the gateway serves other
        # homeservers' users alone (megolm-0 §10).
        set me [$olmrows OwnMxid]
        if {$me ne "" && [string range $mxid [string first : $mxid] end] eq [string range $me [string first : $me] end]} {
            return [::tacky::xmpp::megolm::user_jid $mxid]
        }
        # A Matrix user never met at a JID is at the account's gateway
        # (megolm-0 §1.1), when it has one.
        set j [$bridge jidOf $mxid]
        if {$j eq "" || [$self MxidOfJid $j] ne $mxid} { return "" }
        return $j
    }

    method NoteJid {mxid bare} {
        if {$mxid eq "" || $bare eq "" || [$self MxidOfJid $bare] ne $mxid} { return 0 }
        if {[$olmrows Get jid/$mxid] ne $bare} { $olmrows Put jid/$mxid $bare }
        return 1
    }

    # 1 for a JID whose user is reached at his own server.
    method HasOwnServer {jid} { expr {[lindex [$bridge userOf $jid] 1] eq "own"} }

    # 1 for a user whose keys are in PEP and whose to-device is a message:
    # one met at a JID that is no gateway's.
    method IsNativeUser {mxid} {
        set j [$olmrows Get jid/$mxid]
        expr {$j ne "" && [$self HasOwnServer $j]}
    }

    # The device a full JID is (megolm-0 §1.2's strong rule): CMD hears
    # {mxid M device D trust T}, or {} when that JID is no published device
    # of its account. The account's node is read when it is not here.
    method ResolveDevice {full cmd} {
        if {[catch {jid norm $full} f] || [jid resource $f] eq ""} { {*}$cmd {}; return }
        set b [jid norm [jid bare $f]]
        lassign [$bridge userOf $b] m by
        if {$m eq "" || $by ne "own"} { {*}$cmd {}; return }
        $self NoteJid $m $b
        set hit [$self DeviceAt $m $f]
        set u [$olmrows Get user/$m]
        if {$hit ne "" || ($u ne "" && [tacky::clock milliseconds] - [dict getdef $u fetched_at 0] < 60000)} {
            {*}$cmd $hit
            return
        }
        $self QueryNative $m [mymethod OnResolveQueried $m $f $cmd]
    }

    method OnResolveQueried {m f cmd ok} { {*}$cmd [$self DeviceAt $m $f] }

    method DeviceAt {m full} {
        foreach {dev d} [$self DevicesOf $m] {
            if {[::tacky::xmpp::megolm::bound_to $full $dev [dict get $d ed25519]]} {
                return [dict create mxid $m device $dev trust [$devicetrust TrustSaid $m $d]]
            }
        }
        return ""
    }
}
namespace eval ::tacky_matrix_users { namespace path [list ::tacky_matrix {*}[namespace path]] }
