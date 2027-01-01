if 0 {
    tacky_matrix_crosssign - the account's own three signing keys, by which its
    devices vouch for one another and it for other users (megolm-0 2.2): the part
    `crosssign`.

    Their seeds are made once, by the first device that knows there are
    none: our own node read, and the account's secrets in the sync store
    (secrets.tcl) too. A device that finds the account signed and has no
    seeds waits for them from another, XSIGN_WAIT_MS, and says so
    (<CrossSigning>); it makes none by itself: that is the user's word
    (reset_cross_signing).

    The face:
      start, stop            the stream came, went
      XsignPublic            the public keys, {} with no seeds here
      MasterSigns OBJECT     the JSON object signed by the account's master key
      MaybeBootstrap         what is due now that our node or the secrets are read
      PublishSigning         the item of our node, where it changed
      XsignState, XsignTell  ready, waiting or unavailable; told where it changed
      reset_cross_signing    the host's

    In the store: the row `xsign`, and pep_xsign of `account` (rows.tcl's head).
}

tacky::type tacky_matrix_crosssign {
    option -client -readonly yes
    option -matrix -readonly yes
    option -rows -readonly yes
    option -olmdevice -readonly yes
    option -syncedkeys -readonly yes
    option -olmusers -readonly yes

    variable client
    # The facade (matrix.tcl): everything of the module this part does not own.
    variable matrix
    # The module's rows (rows.tcl).
    variable olmrows
    # The part `users`.
    variable olmusers
    # The part `device`.
    variable olmdevice
    # The part `secrets`.
    variable syncedkeys

    # 1 between start and stop.
    variable Live 0
    # The wait for the account's seeds (MaybeBootstrap): its timer; 1 once
    # it ran out with no seeds (kept over a reconnect, cleared by seeds);
    # the cross-signing word last told (<CrossSigning>).
    variable XsignTimer ""
    variable XsignLost 0
    variable XsignTold ""

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set matrix $options(-matrix)
        set olmrows $options(-rows)
        set olmdevice $options(-olmdevice)
        set syncedkeys $options(-syncedkeys)
        set olmusers $options(-olmusers)
    }

    destructor {
        if {$XsignTimer ne ""} { tacky::clock after cancel $XsignTimer }
    }

    method start {} { set Live 1 }
    method stop {} {
        set Live 0
        if {$XsignTimer ne ""} { tacky::clock after cancel $XsignTimer; set XsignTimer "" }
    }

    method XsignPublic {} {
        set xs [$olmrows Get xsign]
        if {$xs eq ""} { return {} }
        ::tacky::xmpp::matrix::xsign_keys $xs
    }

    # OBJECT (typed JSON) signed by our master key; "" with no seeds here.
    method MasterSigns {object} {
        set xs [$olmrows Get xsign]
        if {$xs eq ""} { return "" }
        ::tacky::xmpp::matrix::SignBy [list ::tacky::xmpp::matrix::KeypairSigner [dict get $xs master]] \
            [$olmrows OwnMxid] ed25519:[dict get [::tacky::xmpp::matrix::xsign_keys $xs] master] $object
    }

    # Once our own keys are known and the secrets list read: the seeds made
    # when the account has none anywhere, the signing keys uploaded when the
    # gateway's are not ours, this device's keys signed. Known means the
    # gateway answered: a list read that lands while the query is out would
    # otherwise find no master key and make a second one.
    method MaybeBootstrap {} {
        if {[$olmdevice Acc] eq "" || [$olmrows OwnDevice] eq "" || [$olmusers OwnRead] != 2} return
        set me [$olmrows OwnMxid]
        set gwMaster [dict getdef [$olmrows Get user/$me] master ""]
        set xs [$olmrows Get xsign]

        if {$xs eq ""} {
            # What the account's other devices sealed for this one is in
            # (or its read failed: nothing is known, and nothing is done).
            if {![$syncedkeys SecretsSettled]} {
                if {[$syncedkeys OldSeedsShut] && !$XsignLost && $XsignTimer eq ""} {
                    set XsignTimer [tacky::clock after $::tacky::xmpp::client::matrix::XSIGN_WAIT_MS [mymethod XsignWaited]]
                }
                return
            }
            if {$gwMaster ne ""} {
                # The account is cross-signed and the seeds are not here:
                # they come sealed from another device of ours, if one has
                # them and is told to trust this one. Never made anew here
                # unasked (reset_cross_signing is the user's word).
                if {!$XsignLost && $XsignTimer eq ""} {
                    set XsignTimer [tacky::clock after $::tacky::xmpp::client::matrix::XSIGN_WAIT_MS [mymethod XsignWaited]]
                }
                $self XsignTell
                return
            }
            # The account's seeds may be in an entry this device cannot
            # open yet (sealed before it was verified, or by a device not
            # verified here): none are made over them. A re-read once our
            # devices' trust changes settles the tier again.
            if {![$syncedkeys SecretsWereRead]} return
            set xs [::tacky::xmpp::matrix::xsign_new]
            dict set xs ts [tacky::clock microseconds]
            $olmrows Put xsign $xs
            $syncedkeys SecretsChanged
        }
        $self XsignHere
        set mine [dict get [$self XsignPublic] master]
        if {$gwMaster ne $mine} {
            $self UploadSigning
            return
        }
        set d [$olmrows Get device/$me/[$olmrows OwnDevice]]
        if {$d eq "" || ![dict get $d signed_by_ssk]} {
            $olmdevice PublishDevice
        } else {
            $client emit matrix <OwnKeysReady>
        }
        $self XsignTell
    }

    method OnOwnSigned {ok} {
        set d [$olmrows Get device/[$olmrows OwnMxid]/[$olmrows OwnDevice]]
        if {$d ne "" && [dict get $d signed_by_ssk]} { $client emit matrix <OwnKeysReady> }
        $self XsignTell
    }

    # The wait for the seeds ran out.
    method XsignWaited {} {
        set XsignTimer ""
        if {[$olmrows Get xsign] ne ""} return
        set XsignLost 1
        jlog inform "matrix: the account's cross-signing seeds did not come from another device: unavailable until they do or the user resets them"
        $self XsignTell
    }

    # The seeds are here (made, synced or reset).
    method XsignHere {} {
        if {$XsignTimer ne ""} { tacky::clock after cancel $XsignTimer; set XsignTimer "" }
        set XsignLost 0
    }

    # own_keys' cross_signing: `ready` (the keys here, this device signed),
    # `unavailable` (the account has keys, the seeds did not come in
    # XSIGN_WAIT_MS), else `waiting`.
    method XsignState {} {
        set own [$olmrows Get device/[$olmrows OwnMxid]/[$olmrows OwnDevice]]
        if {[llength [$self XsignPublic]] && $own ne "" && [dict get $own signed_by_ssk]} { return ready }
        if {$XsignLost && [$olmrows Get xsign] eq ""} { return unavailable }
        return waiting
    }

    method XsignTell {} {
        set st [$self XsignState]
        if {$st eq $XsignTold} return
        set XsignTold $st
        $client emit matrix <CrossSigning> -state $st
    }

    method UploadSigning {} {
        # megolm-0 §2.2: the public halves in our node, and this device's
        # keys again with the self-signing key's signature.
        $self PublishSigning
        $olmdevice PublishDevice
    }

    # The cross-signing item (megolm-0 §2.2), when the seeds are here.
    method PublishSigning {} {
        set xs [$olmrows Get xsign]
        if {!$Live || $xs eq "" || [$matrix WaitsBehind [mymethod PublishSigning]]} return
        set pub [::tacky::xmpp::matrix::xsign_public $xs [$olmrows OwnMxid]]
        set ns $::tacky::xmpp::client::matrix::NSM
        set payload [j cross-signing -ns $ns {
            j master -body [::tacky::xmpp::matrix::jtext [dict get $pub master]]
            j self-signing -body [::tacky::xmpp::matrix::jtext [dict get $pub self]]
            j user-signing -body [::tacky::xmpp::matrix::jtext [dict get $pub user]]
        }]
        set hash [binary encode hex [::tacky::crypto::digest sha-256 \
            [encoding convertto utf-8 [::tacky::core::xml::write $payload]]]]
        if {[$olmrows A pep_xsign] eq $hash} return
        $client pubsub publishItem $ns \
            [j item -id $::tacky::xmpp::megolm::ITEM_XSIGN { j #as-is $payload }] \
            {pubsub#access_model open pubsub#persist_items true pubsub#max_items max
             pubsub#notify_retract true} \
            [mymethod OnSigningPublished $hash]
    }

    method OnSigningPublished {hash stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            jlog warn "matrix: the cross-signing keys were not published: [ErrorText [$matrix ErrorOf $stanza]]"
            return
        }
        $olmrows SetA pep_xsign $hash
    }

    method reset_cross_signing {args} {
        if {[$olmdevice Acc] eq "" || [$olmrows OwnDevice] eq ""} {
            return -code error -errorcode {MATRIX NOT_READY} "this device has no keys yet"
        }
        set xs [::tacky::xmpp::matrix::xsign_new]
        dict set xs ts [tacky::clock microseconds]
        $olmrows Put xsign $xs
        $self XsignHere
        # Our verifications of others, signed again with the new key.
        set ops {}
        foreach k [$olmrows Keys xsign_verified/*] {
            set v [$olmrows Get $k]
            set mxid [string range $k 15 end]
            set user [$olmrows Get user/$mxid]
            set mj [dict getdef $user master_json ""]
            # (Not one that took the verified one's place.)
            if {$mj ne "" && [dict getdef $user master ""] eq [dict getdef $v master ""]} {
                catch {dict set v signed [::tacky::xmpp::matrix::jtext [::tacky::xmpp::matrix::sign_master \
                    $xs [$olmrows OwnMxid] [::tacky::xmpp::matrix::jparse $mj]]]}
            }
            dict set v ts [tacky::clock microseconds]
            lappend ops [$olmrows PutOp $k $v]
        }
        $olmrows commit $ops
        $syncedkeys SecretsChanged
        foreach k [$olmrows Keys xsign_verified/*] { $syncedkeys VerifiedChanged [string range $k 15 end] }
        $self UploadSigning
        $self XsignTell
        return ""
    }
}
namespace eval ::tacky_matrix_crosssign { namespace path [list ::tacky_matrix {*}[namespace path]] }
