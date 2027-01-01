if 0 {
    tacky_matrix_secrets - what this account's devices tell one another of the
    account's identity, through the sync store (docs/protocol/sync-0.md 7.4):
    the part `secrets`.

    Two things: the cross-signing seeds, with the key backup's key beside them
    (the entry matrix-secrets of the secret tier), and the master keys of the
    users we verified (matrix-verified/<mxid> of the verified tier). Each has
    the stamp it was made at, and the newer wins, here as there. A change here
    goes to the store at once; what it does not take goes when a tier settles
    (Reconcile).

    Until 1.3.10 both were lists on nodes of our own: read once, moved in,
    then never again (MoveOrSync, MoveIn).

    The face:
      watch                  from here on, once, at the module's start
      start, stop            the stream came, went
      SecretsChanged, VerifiedChanged MXID   a change here, to the others
      SecretsSettled         the secret tier read, the old list moved in
      SecretsWereRead        and nothing there that this device cannot open:
                             only then may new seeds, or a new backup, be made
      WantLists              the old lists, once Megolm is in use

    What it holds to: a deletion of the seeds is never taken; an entry is taken
    whole or not at all; a verification that comes verifies the user only
    while the master key is the one that was verified, and unblocks nothing.

    In the store: xsign, xsign_verified/<mxid> (rows.tcl's head).
}

tacky::type tacky_matrix_secrets {
    option -client -readonly yes
    option -matrix -readonly yes
    option -rows -readonly yes
    option -bridge -readonly yes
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
    # The part `bridge`.
    variable bridge

    # 1 between start and stop.
    variable Live 0
    # The legacy lists (pte_seal sync -legacy 1) while this device has not
    # moved them into the sync store ("" once moved, or with no pte_seal).
    variable SecretsList ""
    variable VerifiedList ""
    # secrets|verified -> 1: the old node asked for this session (MoveOrSync);
    # and -> 1 once that read was answered (OldRead), not an error.
    variable OldAsked {}
    variable OldOk {}

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set matrix $options(-matrix)
        set olmrows $options(-rows)
        set bridge $options(-bridge)
        set crosssigning $options(-crosssigning)
        set olmusers $options(-olmusers)
    }

    method watch {} {
        # The seeds are the account's Matrix identity: in the sync store's
        # secret tier, signed by and sealed to our own devices whose codes
        # were compared alone, never one blind trust takes or one that may
        # have been trusted by a tap (a single device keeps them until
        # another is compared); the users we
        # verified in its verified tier (docs/protocol/sync-0.md 7.4).
        if {![catch {$client sync tier secret} T]} {
            $T watch matrix-secrets [mymethod OnSecretsEntry]
            [$client sync tier verified] watch matrix-verified/ [mymethod OnVerifiedEntry]
            $client bus subscribe $matrix sync:<Settled> [mymethod OnSyncSettled]
        }
        # Their 1.3.10 nodes, read once to move them in (sync-0.md 7.5).
        if {![$self MovedAlready matrix-secrets]} {
            catch {
                set SecretsList [$client pte_seal sync matrix-secrets -legacy 1 \
                    -node $::tacky::xmpp::client::matrix::NS_SECRETS \
                    -what "Matrix cross-signing keys" -list "the Matrix cross-signing keys" \
                    -signer verified -stamp [mymethod SecretsTs] \
                    -apply [mymethod ApplySecrets] -ahead [mymethod OldRead secrets] \
                    -settled [mymethod OldSettled secrets] -unread [mymethod OldSettled secrets]]
            }
        }
        if {![$self MovedAlready matrix-verified]} {
            catch {
                set VerifiedList [$client pte_seal sync matrix-verified -legacy 1 \
                    -node $::tacky::xmpp::client::matrix::NS_VERIFIED \
                    -what "verified Matrix users" -list "the verified Matrix users" \
                    -signer verified -stamp [mymethod VerifiedTs] \
                    -apply [mymethod ApplyVerified] -ahead [mymethod OldRead verified] \
                    -settled [mymethod OldSettled verified] -unread [mymethod OldSettled verified]]
            }
        }
    }

    method start {} {
        set Live 1
        set OldAsked {}
    }
    method stop {} { set Live 0 }

    # The seeds in the sync store (secret tier, key matrix-secrets): JSON
    # {"master","self","user","backup"}, the three seeds' base64 and the
    # key backup's private key or its word that the user turned it off
    # (matrixbackup.tcl's <backup/> as XML text, left out when there is
    # none), stamped with the newer of the seeds' and the backup's own
    # stamps. A tombstone is never taken: the seeds are the account's
    # Matrix identity, and nothing of ours deletes them.
    method SecretsTs {} {
        expr {max([dict getdef [$olmrows Get xsign] ts 0], [$bridge sealedTs])}
    }

    # The seeds', the backup's and each verified user's stamp kept too far
    # ahead (before 1.4.0 bounded stamps) lowered to 1 and saved (pte_seal
    # healed), so a real newer store entry is taken; nothing is published
    # for it. At the start, and before the move (Reconcile).
    method HealStamps {} {
        set ops {}
        set xs [$olmrows Get xsign]
        if {$xs ne "" && ![catch {dict size $xs}] && [string is entier -strict [dict getdef $xs ts 0]]
                && [::xmpp::client::pte_seal::healed [dict get $xs ts]] != [dict get $xs ts]} {
            lappend ops [$olmrows PutOp xsign [dict replace $xs ts 1]]
        }
        foreach k [$olmrows Keys xsign_verified/*] {
            set rec [$olmrows Get $k]
            if {[catch {dict getdef $rec ts 0} ts]} continue
            if {[string is entier -strict $ts] && [::xmpp::client::pte_seal::healed $ts] != $ts} {
                lappend ops [$olmrows PutOp $k [dict replace $rec ts 1]]
            }
        }
        if {[llength $ops]} { catch {$olmrows commit $ops} }
    }

    method SecretsValue {} {
        set xs [$olmrows Get xsign]
        if {$xs eq ""} { return [list 0 ""] }
        set v [list master [dict get $xs master] self [dict get $xs self] user [dict get $xs user]]
        set backup [$bridge sealedNode]
        if {$backup ne ""} { lappend v backup [::tacky::core::xml::write $backup] }
        list [$self SecretsTs] [JsonObject $v]
    }

    # A local change of the seeds or the backup's key mirrored into the
    # store; one it cannot take stays here (logged), and goes in at the
    # next session's settling (Reconcile).
    method SecretsChanged {} {
        lassign [$self SecretsValue] ts json
        if {!$ts || [catch {$client sync tier secret} T]} return
        if {[catch {$T own_set matrix-secrets $json $ts} err]} {
            jlog inform "matrix: the cross-signing keys were not synced: $err"
        }
    }

    method OnSecretsEntry {key entry remote} {
        if {$remote && $key eq "matrix-secrets"} { $self TakeSecretsEntry $entry }
    }

    # The store's entry, when newer than the seeds here: taken as a newer
    # 1.3.10 list was.
    method TakeSecretsEntry {entry} {
        if {$entry eq ""} return
        if {[dict get $entry del]} {
            jlog inform "matrix: a deletion of the cross-signing keys in the sync store ignored; the keys here are kept"
            return
        }
        set ts [dict get $entry ts]
        if {$ts <= [$self SecretsTs]} return
        if {[catch {
            set v [::tacky::xmpp::matrix::jparse [dict get $entry value]]
            set xs [dict create ts $ts]
            foreach k {master self user} {
                set s [::tacky::xmpp::matrix::jval $v $k]
                if {[catch {binary decode base64 -strict $s} b] || [string length $b] != 32} { error "a bad seed" }
                dict set xs $k $s
            }
            set backup ""
            set bx [::tacky::xmpp::matrix::jval $v backup]
            if {$bx ne ""} { set backup [::tacky::core::xml::parse $bx] }
        } err]} {
            jlog inform "matrix: the cross-signing keys in the sync store were not read: $err"
            return
        }
        $self TakeSeeds $ts $xs $backup
    }

    method TakeSeeds {ts xs backup} {
        $olmrows Put xsign $xs
        $bridge sealedTake $ts $backup
        $matrix LaterDo [list $crosssigning MaybeBootstrap]
    }

    # The 1.3.10 list's item (legacy, read once to move it in).
    method ApplySecrets {ts xml from} {
        set n [::tacky::core::xml::parse $xml]
        if {[dict get $n tag] ne "secrets" || [dict getdef $n ns ""] ne $::tacky::xmpp::client::matrix::NS_SECRETS} {
            error "no Matrix secrets"
        }
        set xs [dict create ts $ts]
        foreach k {master self user} {
            set v [xsearch $n -get @$k]
            if {[catch {binary decode base64 -strict $v} b] || [string length $b] != 32} { error "a bad seed" }
            dict set xs $k $v
        }
        $self TakeSeeds $ts $xs [xsearch $n backup -get node]
        return 0
    }

    # The secret tier read this session, and the seeds' old list moved in:
    # whatever the account's other devices put there for this one is here,
    # unless it cannot be opened here (SecretsWereRead). Not after a read
    # that failed: nothing is known then.
    method SecretsSettled {} {
        if {[catch {$client sync tier secret} T]} { return 0 }
        expr {[$T ready] && ![$T failed] && [$self MovedAlready matrix-secrets]}
    }

    # ... and no entry there this device cannot open could hold the seeds
    # (the key backup's key, its word "off"): what makes new ones, or a
    # new backup, waits for this.
    method SecretsWereRead {} {
        expr {[$self SecretsSettled] && ![[$client sync tier secret] blocked matrix-secrets]}
    }

    # The users we verified in the store (verified tier, one key
    # matrix-verified/<mxid> each): JSON {"master","signed"}, signed (our
    # self-signing of their master key, canonical JSON) left out when
    # there is none, stamped with the verification's own stamp. Merged per
    # user, the newer stamp winning as the 1.3.10 list was.
    method VerifiedTs {} {
        set ts 0
        foreach k [$olmrows Keys xsign_verified/*] {
            set v [dict getdef [$olmrows Get $k] ts 0]
            if {$v > $ts} { set ts $v }
        }
        return $ts
    }

    method VerifiedValue {rec} {
        set v [list master [dict get $rec master]]
        if {[dict getdef $rec signed ""] ne ""} { lappend v signed [dict get $rec signed] }
        JsonObject $v
    }

    method VerifiedChanged {mxid} {
        set rec [$olmrows Get xsign_verified/$mxid]
        if {$rec eq "" || [catch {$client sync tier verified} T]} return
        if {[catch {$T own_set matrix-verified/$mxid [$self VerifiedValue $rec] [dict get $rec ts]} err]} {
            jlog inform "matrix: the verification of $mxid was not synced: $err"
        }
    }

    method OnVerifiedEntry {key entry remote} {
        if {$remote} { $self TakeVerifiedEntries [list $key $entry] }
    }

    # Store entries {KEY ENTRY ...} into the users we verified.
    method TakeVerifiedEntries {entries} {
        set recs {}
        foreach {key entry} $entries {
            set mxid [string range $key 16 end]
            if {$mxid eq ""} continue
            if {[dict get $entry del]} {
                dict set recs $mxid [dict create del 1 ts [dict get $entry ts]]
                continue
            }
            if {[catch {
                set v [::tacky::xmpp::matrix::jparse [dict get $entry value]]
                set master [::tacky::xmpp::matrix::jval $v master]
                if {$master eq ""} { error "no master key" }
                dict set recs $mxid [dict create master $master \
                    signed [::tacky::xmpp::matrix::jval $v signed] ts [dict get $entry ts]]
            } err]} {
                jlog inform "matrix: the verification of $mxid in the sync store was not read: $err"
            }
        }
        $self TakeVerified $recs
    }

    # mxid -> {master signed ts} (or {del 1 ts}) applied where newer than
    # the one here: a verification verifies the user and every device of
    # theirs that chains to the master key, as SasApply on the device that
    # verified; a deletion drops the record (the user's trust stays): that his
    # identity changed, or what was accepted instead, his own row says on. One of
    # another master key than we have of him: his node is read, and
    # TakeUserKeys says what that is.
    method TakeVerified {recs} {
        set ops {}
        set changed {}
        set other {}
        dict for {mxid rec} $recs {
            set mine [$olmrows Get xsign_verified/$mxid]
            if {$mine ne "" && [dict get $mine ts] >= [dict get $rec ts]} continue
            if {[dict getdef $rec del 0]} {
                if {$mine ne ""} {
                    lappend ops [$olmrows DelOp xsign_verified/$mxid]
                    set user [$olmrows Get user/$mxid]
                    if {$user ne "" && ![dict getdef $user verified 0]} {
                        lappend ops [$olmrows PutOp user/$mxid [dict replace $user was [dict get $mine master]]]
                    }
                }
                continue
            }
            lappend ops [$olmrows PutOp xsign_verified/$mxid $rec]
            set user [$olmrows Get user/$mxid]
            if {$user ne "" && [dict getdef $user master ""] ne [dict get $rec master]} { lappend other $mxid }
            if {$user ne "" && [dict getdef $user master ""] eq [dict get $rec master]} {
                set user [dict remove $user accepted was told under]
                dict set user verified 1
                lappend ops [$olmrows PutOp user/$mxid $user]
                foreach {d drec} [$olmusers DevicesOf $mxid] {
                    if {[dict get $drec signed_by_ssk] && [dict get $drec trust] ne "blocked" && ![TakenBack $drec]} {
                        dict set drec trust verified
                        dict set drec verified_by master
                        lappend ops [$olmrows PutOp device/$mxid/$d $drec]
                    }
                }
                lappend changed $mxid
            }
        }
        if {![llength $ops]} return
        $olmrows commit $ops
        foreach mxid $other { $olmusers ReadAgain $mxid }
        foreach mxid [lsort -unique $changed] {
            foreach room [$olmusers RoomsOf $mxid] {
                $client emit matrix <Members> -jid [dict get [$olmrows Get room/$room] jid]
                $matrix EmitState [dict get [$olmrows Get room/$room] jid]
            }
        }
    }

    # The 1.3.10 list's item (legacy, read once to move it in).
    method ApplyVerified {ts xml from} {
        set n [::tacky::core::xml::parse $xml]
        if {[dict get $n tag] ne "verified" || [dict getdef $n ns ""] ne $::tacky::xmpp::client::matrix::NS_VERIFIED} {
            error "no verified Matrix users"
        }
        set recs {}
        xsearch $n user -script u {
            set rec [dict create master [xsearch $u -get @master] signed [xsearch $u -get body] \
                ts [xsearch $u -get @ts]]
            if {![string is wide -strict [dict get $rec ts]]} continue
            dict set recs [xsearch $u -get @id] $rec
        }
        $self TakeVerified $recs
        return 0
    }

    # Compact JSON of string members in the order given (a sync store
    # value: a fixed member order, no whitespace).
    proc JsonObject {pairs} {
        set parts {}
        foreach {k v} $pairs {
            lappend parts "[::tacky::xmpp::matrix::jtext [list s $k]]:[::tacky::xmpp::matrix::jtext [list s $v]]"
        }
        return "\{[join $parts ,]\}"
    }

    proc ListOf {what} {
        dict get {secrets {matrix-secrets secret} verified {matrix-verified verified}} $what
    }

    method MovedAlready {type} {
        expr {![catch {$client sync moved $type} m] && $m}
    }

    # A tier settled (a session's read in, a re-read, a resume).
    method OnSyncSettled {args} {
        switch -- [dict getdef $args -tier ""] {
            secret {
                $self MoveOrSync secrets
                $matrix LaterDo [list $crosssigning MaybeBootstrap]
            }
            verified { $self MoveOrSync verified }
        }
    }

    # Once the tier is read: a list moved already is put in step (each
    # element here at its own stamp, the store's newer ones taken); else,
    # once Matrix is in use here (InUse; an account that never used it asks
    # nothing more than the tier's read), its old node is read once when
    # this device held the list or no device of the account moved it, and
    # the list moved in (MoveIn).
    method MoveOrSync {what} {
        lassign [ListOf $what] type tier
        if {[catch {$client sync tier $tier} T] || ![$T ready]} return
        if {[$self MovedAlready $type]} {
            $self Reconcile $what
            return
        }
        if {![$matrix InUse] || [dict exists $OldAsked $what]} return
        set list [expr {$what eq "secrets" ? $SecretsList : $VerifiedList}]
        set held [expr {$what eq "secrets" ? [$self SecretsTs] > 0 : [llength [$olmrows Keys xsign_verified/*]] > 0}]
        if {$list eq "" || [dict get [$T status] state] eq "local"
                || (!$held && [$client sync was_moved $tier $type])} {
            # No old node to read here (no identity to open it), or one a
            # device of the account left behind already.
            $self MoveIn $what
            return
        }
        dict set OldAsked $what 1
        dict unset OldOk $what
        catch {$client pte_seal want $type}
    }

    # The legacy list's read answered: -ahead is asked only of one that was
    # not an error (an empty node, an item applied, refused or not openable
    # here: all read under the 1.3.10 rules).
    method OldRead {what nodeTs} {
        dict set OldOk $what 1
        return 0
    }

    method OldSettled {what} {
        if {![dict exists $OldOk $what]} {
            jlog inform "matrix: the old [lindex [ListOf $what] 0] list was not read; moved at the next session"
            return
        }
        # Seeds are there this device cannot open, and it has none: not
        # moved, so none are made over them (SecretsSettled). The node is
        # read again when our devices' trust changes and at each session,
        # until it opens, another device moved it, or the user resets.
        if {$what eq "secrets" && [$olmrows Get xsign] eq "" && [$self OldSeedsShut]} {
            jlog inform "matrix: the account's cross-signing keys are on its old node and cannot be read here yet; none are made"
            $matrix LaterDo [list $crosssigning MaybeBootstrap]
            return
        }
        $self MoveIn $what
    }

    method OldSeedsShut {} {
        expr {![catch {$client sync OldWasRead matrix-secrets} r] && $r eq "0"}
    }

    # The list moved: each element at its own stamp, the store's newer
    # entries taken here, the tier marked, the old node retired (never
    # read, published or advertised again; deleted by sync.tcl
    # OldRun).
    method MoveIn {what} {
        lassign [ListOf $what] type tier
        if {[$self MovedAlready $type]} return
        $self Reconcile $what
        if {[catch {$client sync mark_moved $tier $type} err]} {
            jlog inform "matrix: the $type list was not marked moved (tried again next session): $err"
            return
        }
        catch {$client pte_seal retire $type}
        if {$what eq "secrets"} {
            set SecretsList ""
            $matrix LaterDo [list $crosssigning MaybeBootstrap]
        } else {
            set VerifiedList ""
        }
    }

    # The list here into the store at its stamps (puts only), then the
    # store's newer entries here.
    method Reconcile {what} {
        $self HealStamps
        if {$what eq "secrets"} {
            $self SecretsChanged
            if {![catch {$client sync tier secret} T]} { $self TakeSecretsEntry [$T own_get matrix-secrets] }
            return
        }
        foreach k [$olmrows Keys xsign_verified/*] { $self VerifiedChanged [string range $k 15 end] }
        if {![catch {$client sync tier verified} T]} {
            $self TakeVerifiedEntries [$T own_list matrix-verified/ -deleted 1]
        }
    }

    # The account's old lists (the cross-signing seeds, the users we
    # verified) moved into the sync store once Megolm is in use (InUse).
    method WantLists {} {
        if {!$Live || ![$matrix InUse]} return
        $self MoveOrSync secrets
        $self MoveOrSync verified
    }
}
namespace eval ::tacky_matrix_secrets { namespace path [list ::tacky_matrix {*}[namespace path]] }
