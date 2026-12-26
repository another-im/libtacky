if 0 {
    tacky_matrix_device - this device: the Olm account, whose keys it is known
    by, and its item in our node (megolm-0 1.2, 2.1): the part `device`.

    One a installation: its id is reckoned from the account, the resource and
    the identity key, so a resource the server makes us change moves the id
    and nothing else; the ids it had are kept, as what was sent to them is
    still ours to open. The item has the identity keys, signed (by the
    account's self-signing key too, once that is here), the fallback key, and
    the binding to our OMEMO device; it is published when it is another than
    the node was last given.

    The face:
      Load                   the account an earlier run left
      start, stop            the stream came, went
      EnsureDevice           made, or put right; 0 for an address with no user id
      PublishDevice ?FORCE?  our item, where it changed
      Acc                    the Olm account's handle, "" until there is one
      AccountOp              the op that stores it, for whoever moved it
      FallbackText           the fallback key, made anew when a week old
      minute NOW             the minute's tick: keys replaced and let go

    What it holds to: the account is stored before a key made by it goes out;
    a replaced fallback key goes a day after its successor is on the node.

    In the store: the row olm_account, and of the row `account` device_id,
    mxid, retired, fb_*, fallback_published, pep_hash, pep_retract, omemo_bind
    (rows.tcl's head).
}

tacky::type tacky_matrix_device {
    option -client -readonly yes
    option -matrix -readonly yes
    option -rows -readonly yes
    option -crosssigning -readonly yes
    option -olmusers -readonly yes

    variable client
    # The facade (matrix.tcl): everything of the module this part does not own.
    variable matrix
    # The module's rows (rows.tcl).
    variable olmrows
    # The part `users`.
    variable olmusers
    # The part `crosssign`.
    variable crosssigning

    # The account's store and its id there: the Olm account is bytes, no
    # text row of rows.tcl's.
    variable store
    variable accountId
    # The Olm account's handle, "" until made or read.
    variable Acc ""
    # 1 between start and stop.
    variable Live 0
    # Our item's publish in flight, and one more wanted after it.
    variable Publishing 0
    variable PublishAgain 0

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set matrix $options(-matrix)
        set olmrows $options(-rows)
        set store [$client store]
        set accountId [$client account_id]
        set crosssigning $options(-crosssigning)
        set olmusers $options(-olmusers)
    }

    destructor {
        if {$Acc ne ""} { catch {::tacky::olm account free $Acc} }
    }

    method start {} {
        set Live 1
        set Publishing 0
        set PublishAgain 0
    }
    method stop {} { set Live 0 }

    method Load {} {
        set bytes ""
        catch {set bytes [$store module_get $accountId $::tacky::xmpp::client::matrix::MODULE olm_account]}
        if {$bytes ne "" && [catch {::tacky::olm account from_bytes $bytes} Acc]} {
            jlog warn "matrix: the stored Olm account does not open; a new device will be registered"
            set Acc ""
        }
    }

    # The Olm account's handle, "" until made or read.
    method Acc {} { return $Acc }

    method AccountOp {} {
        ::tacky::core::storage::op_module_put $accountId $::tacky::xmpp::client::matrix::MODULE \
            olm_account [::tacky::olm account to_bytes $Acc]
    }

    method SaveAccount {args} {
        set ops [list [$self AccountOp]]
        foreach {k v} $args { lappend ops [$olmrows PutOp $k $v] }
        $olmrows commit $ops
    }

    # The Olm account and the ids megolm-0 §1 computes, made or corrected;
    # 0 when the account's JID has no user id (nothing of Megolm then).
    method EnsureDevice {} {
        set full [$client cget -jid]
        set bare [$client bare]
        set me [::tacky::xmpp::megolm::user_id $bare]
        if {$me eq "" || [jid resource $full] eq ""} { return 0 }
        set ops {}
        if {$Acc eq ""} {
            set Acc [::tacky::olm account new]
            lappend ops [$self AccountOp]
        }
        set ed [dict get [::tacky::olm account identity $Acc] ed25519]
        set dev [::tacky::xmpp::megolm::device_id $bare [jid resource $full] $ed]
        set a [$olmrows Get account]
        set old [dict getdef $a device_id ""]
        if {$old ne $dev || [dict getdef $a mxid ""] ne $me} {
            # A first run, or a resource the server made us change: the id
            # is the computed one, the keys and every session stay. (A
            # matrix-e2e/0 device's rows were deleted, cleanup.tcl.)
            if {$old ne ""} {
                dict set a retired [lrange [linsert [dict getdef $a retired {}] 0 $old] 0 4]
                dict set a pep_retract $old
                if {[$olmrows Has device/$me/$old]} { lappend ops [$olmrows DelOp device/$me/$old] }
            }
            foreach {k v} [list device_id $dev mxid $me pep_hash "" uploaded 0 registered 0] {
                dict set a $k $v
            }
            foreach k {gw replaces fb_prev_at} { if {![dict exists $a $k]} { dict set a $k [expr {$k eq "fb_prev_at" ? 0 : ""}] } }
            lappend ops [$olmrows PutOp account $a]
            if {![$olmrows Has seq]} { lappend ops [$olmrows PutOp seq 0] }
            jlog inform "matrix: this device is $dev of $me[expr {$old ne "" ? " (was $old)" : ""}]"
        }
        if {[llength $ops]} { $olmrows commit $ops }
        $olmusers NoteJid $me $bare
        return 1
    }

    # The device keys (cross-signed when the seeds are here), the one-time
    # keys topped up to OTK_TARGET, a fallback key when none is published.
    method DeviceKeys {} {
        set user [$olmrows OwnMxid]
        set dev [$olmrows OwnDevice]
        set dk [::tacky::xmpp::matrix::device_keys $Acc $user $dev]
        set xs [$olmrows Get xsign]
        if {$xs ne ""} {
            set dk [::tacky::xmpp::matrix::sign_device_keys $xs $user $dk]
        }
        return $dk
    }

    # The fallback key as the item carries it: the unpublished one signed
    # (kept as text, since the account says it only until it is published),
    # one made when there is none or the one there is a week old.
    method FallbackText {} {
        set now [tacky::clock milliseconds]
        set a [$olmrows Get account]
        set age [expr {$now - [dict getdef $a fb_at 0]}]
        if {[dict getdef $a fb_json ""] eq "" || $age >= $::tacky::xmpp::client::matrix::FALLBACK_ROTATE_MS} {
            ::tacky::olm account generate_fallback_key $Acc
            set fbk [::tacky::xmpp::matrix::fallback_key_json $Acc [$olmrows OwnMxid] [$olmrows OwnDevice]]
            dict set a fb_json [::tacky::xmpp::matrix::jtext $fbk]
            if {[dict getdef $a fb_at 0] > 0} { dict set a fb_prev_at $now }
            dict set a fb_at $now
            dict set a fallback_published 0
            $self SaveAccount account $a
            # Whoever asked for it, our item has it next.
            $matrix LaterDo [mymethod PublishDevice]
        }
        dict get $a fb_json
    }

    # Our item of the node (megolm-0 §2.1), published when it is not what
    # the node was last given.
    method PublishDevice {{force 0}} {
        if {!$Live || $Acc eq "" || [$olmrows OwnDevice] eq "" || $Publishing} {
            if {$Publishing} { set PublishAgain 1 }
            return
        }
        if {[$matrix WaitsBehind [mymethod PublishDevice $force]]} return
        set dev [$olmrows OwnDevice]
        set keys [::tacky::xmpp::matrix::jtext [$self DeviceKeys]]
        set fb [$self FallbackText]
        set bind [$self OwnBinding]
        set ns $::tacky::xmpp::client::matrix::NSM
        set payload [j device -ns $ns -id $dev {
            j keys -body $keys
            j fallback -body $fb
            if {$bind ne ""} {
                j omemo -device [dict get $bind device] -sig [dict get $bind sig] -ed-sig [dict get $bind ed_sig]
            }
        }]
        set hash [binary encode hex [::tacky::crypto::digest sha-256 \
            [encoding convertto utf-8 [::tacky::core::xml::write $payload]]]]
        if {!$force && [$olmrows A pep_hash] eq $hash} return
        set Publishing 1
        # notify_retract: a device gone is told to who follows the node,
        # so their sessions rotate at once and not at the next hourly read.
        $client pubsub publishItem $ns [j item -id $dev { j #as-is $payload }] \
            {pubsub#access_model open pubsub#persist_items true pubsub#max_items max
             pubsub#notify_retract true} \
            [mymethod OnDevicePublished $dev $hash]
    }

    method OnDevicePublished {dev hash stanza} {
        set Publishing 0
        if {[xsearch $stanza -get @type] ne "result"} {
            jlog warn "matrix: the device's keys were not published: [ErrorText [$matrix ErrorOf $stanza]]"
            return
        }
        if {$dev ne [$olmrows OwnDevice]} return
        catch {::tacky::olm account mark_published $Acc}
        set a [$olmrows Get account]
        dict set a pep_hash $hash
        # The one replaced goes a day after its successor is on the node.
        if {![dict getdef $a fallback_published 0] && [dict getdef $a fb_prev_at 0] > 0} {
            dict set a fb_prev_at [tacky::clock milliseconds]
        }
        dict set a fallback_published 1
        set old [dict getdef $a pep_retract ""]
        dict unset a pep_retract
        $self SaveAccount account $a
        if {$old ne "" && $old ne $dev} {
            # The item of the id this device had before (megolm-0 §1.2).
            $client pubsub Retract [$client bare] $::tacky::xmpp::client::matrix::NSM $old true "" ""
        }
        if {$PublishAgain} {
            set PublishAgain 0
            $self PublishDevice
        }
        if {![$olmusers OwnRead]} {
            $olmusers QueryOwn
        } elseif {[$olmrows Get xsign] ne ""} {
            $olmusers Query [list [$olmrows OwnMxid]] [list $crosssigning OnOwnSigned]
        }
    }

    # Our binding {device sig ed_sig}, "" without an OMEMO identity.
    method OwnBinding {} {
        if {![$client has omemo] || $Acc eq ""} { return "" }
        set bare [$client bare]
        set id [::tacky::olm account identity $Acc]
        set idkey ""
        set s ""
        catch {set idkey [$client omemo MegolmIdentity]}
        # OMEMO not up yet (its keys load after ours at a connect): the
        # binding made before stands until it can be judged again.
        if {$idkey eq ""} { return [dict remove [$olmrows A omemo_bind {}] mark] }
        # XEdDSA signs with fresh randomness: the binding made once is kept
        # while it names this device, this OMEMO device and its identity
        # (the item must not change at every connect).
        set mark [binary encode hex [::tacky::crypto::digest sha-256 \
            "[$olmrows OwnDevice]\x00[$client omemo VoiceDevice]\x00$idkey"]]
        set kept [$olmrows A omemo_bind {}]
        if {[dict getdef $kept mark ""] eq $mark} { return [dict remove $kept mark] }
        catch {set s [$client omemo VoiceSign [::tacky::xmpp::megolm::binding_omemo_bytes $bare \
            [$olmrows OwnDevice] [dict get $id ed25519]]]}
        if {$s eq ""} { return "" }
        if {[catch {::tacky::olm account sign $Acc [::tacky::xmpp::megolm::binding_ed_bytes $bare \
                        [dict get $s device] $idkey]} edSig]} {
            jlog debug "matrix: no OMEMO binding: $edSig"
            return ""
        }
        set b [dict create device [dict get $s device] sig [binary encode base64 [dict get $s sig]] ed_sig $edSig]
        $olmrows SetA omemo_bind [dict replace $b mark $mark]
        return $b
    }

    method OnOmemoReady {args} { $matrix LaterDo [mymethod PublishDevice] }

    # The minute's tick.
    method minute {now} {
        # A fallback key a week old is replaced in a long session too.
        if {$Live && $Acc ne "" && [$olmrows A fb_at 0] > 0
                && $now - [$olmrows A fb_at 0] >= $::tacky::xmpp::client::matrix::FALLBACK_ROTATE_MS} {
            $self PublishDevice
        }
        # The previous fallback key forgotten after a day.
        set at [$olmrows A fb_prev_at 0]
        if {$Acc ne "" && $at > 0 && [$olmrows A fallback_published 0] && $now - $at >= $::tacky::xmpp::client::matrix::FALLBACK_KEEP_MS} {
            catch {::tacky::olm account forget_fallback_key $Acc}
            set a [$olmrows Get account]
            dict set a fb_prev_at 0
            $self SaveAccount account $a
        }
    }
}
namespace eval ::tacky_matrix_device { namespace path [list ::tacky_matrix {*}[namespace path]] }
