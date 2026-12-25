# Off by default: a fresh accounts.db is plain sqlite, no PRAGMA key ever
# issued. Once a user opts in (storage encrypt), every later launch needs
# `storage unlock` before tacky_type finishes its own setup - see tacky/xmpp/client/client.tcl's
# constructor and CompleteUnlock.
#
# The key. An encrypted store is keyed by a random 256-bit DEK, never by the
# user's secret directly. The DEK sits wrapped in `accounts.db.keys` beside
# the database, once per way of unlocking it - a `passphrase` slot, a `pin`
# slot, a `device` slot for 32 bytes the host keeps (on Android, behind the
# Keystore and a biometric prompt) - so any of them opens the same files and
# adding one rewrites a few hundred bytes, not the database. The per-account
# stores are keyed by the same DEK, handed out by `rawkey` as each client is
# built -- until the store is split into two tiers, below, when they have a
# DEK of their own. The wrapping, the Argon2id work factor and the file format are the
# keyring crate's (tacky-keyring, reached as the `tacky::core::keyring` package,
# LOCALSTORE.md §3); the databases are opened and rekeyed through the sqlite3
# package (SQLCipher); this module only decides *when*. It
# holds the DEK itself while the store is unlocked -- the sqlite3 connection
# cannot hand its key back -- and drops it at `lock`. The key also reaches
# each connection as the hex in its `PRAGMA key` text, which the sqlite3
# package keeps in the connection's statement cache; `lock` closes every
# connection, which finalises those. What neither can do is scrub memory
# Tcl has freed: the variable's and the statement's bytes are released at
# lock, not zeroed.
#
# Two tiers. With one DEK every host would need a way to it that needs
# nobody present: the device slot, 32 bytes held by the iOS Secure
# Enclave, the Android Keystore or the OS keyring with no user
# authentication, because a call answered on the lock screen (CallKit,
# a full-screen intent) or a desktop started hidden in the tray has to
# sign in before anyone has typed anything, and the biometric or system
# prompt in front of the UI would be a gate the code on the device could
# walk around. So a store may be *split* into two tiers, each under a DEK
# and a keyring of its own:
#
# - The call tier: accounts.db under today's DEK (`Dek`), keyring
#   accounts.db.keys, unchanged -- its device slot is still the ungated key
#   (the hosts' K1), so a background wake can open it. It holds what signing
#   in needs (the accounts' credentials, endpoints, FAST and OAuth tokens)
#   and the installation's settings (setting.tcl's `setting` and
#   `certificate` rows); nothing in it is history or key material of the
#   conversations, which is why it may stay reachable without the person
#   (read against setting.tcl and backup.tcl).
# - The main tier: every <jid>.aps -- the archive, the roster, PEP, OMEMO
#   and its trust, the attachment key rows -- under a DEK of its own
#   (`DekMain`), keyring `data.keys` beside accounts.db. Its device slot is
#   a second key (K2) the platform releases only with the person present
#   (a Secure Enclave key with user presence, a Keystore key bound to user
#   authentication, Windows Hello, Touch ID), its pin slot is the PIN bound
#   to K2, and its passphrase slot the same passphrase as the call tier's:
#   the escrow when K2 is lost.
#
# Which tiers are open is State: `call` (accounts.db open, the per-account
# stores closed, DekMain absent) beside plaintext, locked and unlocked. An
# unlock with K1 alone lands in `call`, and tacky_type builds each client in
# its call tier (a throwaway store and only the modules a call needs); a
# main-tier secret in the same request, or in a later one from `call`, opens
# the rest, and tacky_type promotes the clients (PromoteClients) without
# dropping a call in progress. `rawkey` keeps meaning "the key of the .aps
# files", so it answers DekMain and only while unlocked; `callkey` is
# accounts.db's.
#
# Being split is a fact of the files: data.keys exists. A store that has not
# been split is the one-tier store of before -- DekMain is Dek while it is
# unlocked, every method answers as it did and the main-tier arguments are
# ignored -- so each host migrates when it is ready and the web build, with
# no device key to hold, never does. The split (`split`) is a staged
# migration like encrypt and decrypt: data.keys is staged first, drawing
# DekMain there, every .aps is re-encrypted into the stage, then the
# manifest, and the swap renames data.keys in first -- so a data.keys
# anyone can see means every .aps is, or will be before anything opens one,
# under DekMain. tacky-keyring is unchanged: one DEK per file was always
# enough.
#
# The autolock policy reads both files: the delay in effect is the shorter
# of the two, and it counts as vouched for only when both were vouched at
# their last unwrap and carry the same delay, so raising the delay in one
# file by hand, or deleting the pin slot from one, reads as unvouched just as
# it did with one file.
#
# Locking. `lock` (the host's request)
# destroys every client - a live session with nowhere to write is worse than
# none; MAM catches up on unlock - then closes the accounts store and drops
# both DEKs (SQLCipher zeroises its copy of the key as a connection closes).
# While locked there is no store handle at all: `store` answers "" and every
# module that would write is not installed, as tacky/xmpp/client/client.tcl's constructor gate
# arranges; what the lock screen needs (`LockInfo`) is read from the keyring
# file, never from the database.
#
# The autolock delay. Locking after inactivity is the host's job: it runs
# its own timer and calls `lock`. What stays here is the
# delay as data the host owns: the keyring's `autolock` metadata, readable
# while locked (`storage info`), defaulting to 15 minutes once a `pin` slot
# exists and never otherwise, so it survives a relaunch and can be shown
# on the lock screen. The keyring vouches for it with the DEK (its
# `policy`): the delay is set with the key whenever the store is unlocked,
# a slot is cleared with it, and every unlock says whether the delay in
# effect is still the one set that way. When it is not -- the file edited
# by hand (to "never", say), the pin slot deleted from it, the delay set
# while locked, or a keyring from before the policy -- `storage info` says
# `autolockVerified` false and the host decides whether to trust it.
#
# Migration from before the keyring. A store encrypted with a passphrase
# directly (SQLCipher's own PBKDF2) has no `.keys` file and does not open
# without a key; it is `locked` until `unlock -passphrase`. On that first
# successful unlock the store is *adopted*: a keyring with a `passphrase`
# slot wrapping a fresh DEK is written first, marked `pending_rekey`, then
# accounts.db is `PRAGMA rekey`ed to the DEK in place, every per-account
# database is rekeyed the same way, and only then is the mark cleared. The
# mark is what lets the next passphrase unlock finish an adoption a crash or
# a failed rekey interrupted anywhere between the keyring and the last
# store, and what keeps a keyring somebody planted beside a passphrase-keyed
# file from ever having the file rekeyed to its key.
# Nothing changes for the user.
#
# Only OMEMO/XEP-0454 attachments are ever encrypted at rest, using their
# own transit key rather than a separate master key - see file.tcl's
# attachment_key module state. A plain (non-OMEMO) attachment is never
# touched. By default an OMEMO download is ciphertext in every storage mode
# (MEDIA.md §0.2), so `encrypt` only seals one still plaintext (from a
# keep-decrypted spell, before file.tcl sealed it) and `decrypt` leaves
# every file as it is: what protects them is the key row. With the setting
# `keep_attachments_decrypted` on, the user asked for the files to be
# plaintext on disk, so `encrypt` leaves them so too (file.tcl's Settle
# would only unseal them again).
#
# Backup. `export` writes the whole install -- accounts.db and each
# per-account file -- as one XEP-0227 document: `-format sealed` (the
# default) under a passphrase of its own, the `.aimbak`; `-format plain`
# as the bare `.xml` any XEP-0227 importer reads, which needs no passphrase
# and so is only as private as the file. `import` restores either onto a
# fresh install (plaintext, no accounts: the welcome screen) and leaves it
# encrypted under the passphrase given. The format, the checks and what a
# restored install does not carry (it is a new device) are backup.tcl's
# (`tacky_backup`); this module decides when they may run, closes and reopens
# its own handle around the swap, and reports.
#
# encrypt/decrypt is a staged migration: every changed file (each db via
# sqlcipher_export, each OMEMO attachment via ::tacky::omemo::media_encrypt/decrypt,
# and the keyring) is written to $configDir/.storage-migrate first, and only
# renamed over its live counterpart once everything staged - see Migrate and
# tacky_storage_resume in tacky/xmpp/client/client.tcl. Nothing live is touched before that, so a
# failed or interrupted migration is always safe to retry from scratch.
#
# encrypt/decrypt only ever run at the pre-boot gate, never mid-session:
# request_encrypt/request_decrypt just record intent in a $configDir/
# .storage-pending marker (direction only, never the passphrase - that's
# entered fresh at the gate on the next launch, same principle as never
# putting a passphrase on process argv). tacky_type's constructor gate (see
# tacky/xmpp/client/client.tcl) checks that marker before ever calling CompleteUnlock, so the
# actual migration always runs before any account has ever connected in that
# process. A host may also call `encrypt`, `split` and `decrypt` on a running
# store: its clients go and their streams wait for the next (PauseClients).

package require tacky::core::keyring
package require sqlite3

tacky::type tacky_storage {
    option -owner -default ""
    # Path of the installation-wide store, or "" for an ephemeral one.
    option -store-path -default "" -readonly yes
    option -config-dir -default ""
    option -data-dir -default ""
    option -cache-dir -default ""

    # plaintext | locked | call | unlocked - never a pending-* value; those
    # are computed on the fly by the status method from this plus the marker
    # file, not stored here. `call` is a split store with its call tier
    # open and its main tier not (see the header).
    variable State "plaintext"
    # The tacky_store over accounts.db while it is open: plaintext, call or
    # unlocked. "" while locked and after destruction.
    variable Store ""
    # The DEK of accounts.db (the call tier), as 32 bytes, while the store
    # is in call or unlocked; "" otherwise. The one copy in Tcl: `lock` and
    # `CloseStore` clear it.
    variable Dek ""
    # The DEK of the per-account stores (the main tier) while unlocked; ""
    # otherwise. On a store that has not been split it is Dek itself.
    variable DekMain ""
    # Why the store is locked: startup (found locked at construction),
    # manual (the host's `lock`), or "" while not locked.
    variable LockedBy ""
    # The keyrings OpenStore moved aside in this process, found beside an
    # accounts.db that opens with no key and that no decrypt left so (their
    # new names); `storage info` foundPlaintext while there are any, until
    # the store is encrypted, restored or destroyed.
    variable FoundPlaintext {}
    # Whether the last unlock in this process found the keyring's delay
    # vouched for by the key (the keyring's `autolock_verified`); 1 before
    # any unlock and for a keyring this process wrote.
    variable AutolockVerified 1
    # The same for the main keyring, data.keys, as its last unwrap in this
    # process found it; 1 before one and for a data.keys this process wrote.
    variable AutolockVerifiedMain 1
    # Whether tacky_type's CompleteUnlock has run in this process. The
    # constructor gate in tacky/xmpp/client/client.tcl defers it while the store is locked or an
    # encrypt is pending, and it is this module that ends the deferral; any
    # later unlock (after `lock`) reconnects instead. Same condition as
    # tacky/xmpp/client/client.tcl's gate, computed here at construction because it has to be
    # known before tacky/xmpp/client/client.tcl reads status.
    variable Booted 0
    # A `close_main` that found a call or a transfer in the way: the
    # `after` that looks again (CloseMainCheck), "" while none waits.
    variable CloseMainTimer ""
    typevariable CLOSE_MAIN_RETRY_MS 2000

    constructor args {
        $self configurelist $args
        $self RenameLegacyStores
        $self PrepareStoreNames
        # With no key, the files decide: a plaintext one opens; an encrypted
        # one with a keyring beside it is *locked*; an encrypted one without
        # a keyring (keyed by its passphrase directly, from before the
        # keyring) is locked too, and only `unlock -passphrase` opens it. A
        # wrong key is told from corruption on purpose (Probe), so a locked
        # database is never mistaken for a damaged one and "recovered" by
        # deleting it.
        set State [$self OpenStore]
        if {$State eq "locked"} { set LockedBy startup }
        if {[llength $FoundPlaintext]} {
            # After the constructor, so the client that is being built is
            # there to carry it.
            tacky::clock after idle [list $options(-owner) emit storage <FoundPlaintext> -keyrings $FoundPlaintext]
        }
        $self CleanStaleMarker
        set Booted [expr {[$self status] ni {locked pending-encrypt}}]
    }

    destructor {
        $self CancelCloseMain
        $self CloseStore
    }

    # The per-account files were `<jid>.axst` before the storage crate's
    # rename (another-xmpp-storage -> another-persistent-storage); an
    # older install finds them here under the new name on its first
    # start, sidecars included, so nothing else in this module knows the old
    # one. A file whose `.aps` twin already exists is left alone: that is
    # not a rename but two stores, and choosing one silently is not ours to
    # do.
    method RenameLegacyStores {} {
        if {$options(-data-dir) eq ""} return
        foreach old [glob -nocomplain -directory $options(-data-dir) -type f *.axst] {
            set new [file rootname $old].aps
            if {[file exists $new]} continue
            $self MoveStore $old $new [file rootname [file tail $old]]
        }
    }

    # A per-account store is `<jid>.aps`, the JID as the account is keyed:
    # `jid norm`'s form (RFC 7622, the localpart and the domain without
    # case), which the store's own rows are brought to when it opens
    # (tacky::core::storage MigrateJids). A file named after another
    # spelling, from before every JID was prepared, takes the prepared name
    # here with its sidecars, before anything opens it. By way of a
    # temporary name, so a case-insensitive filesystem, where the two names
    # are one file, renames it too; a temporary one a crash left is
    # finished first. A prepared name that is another file already is not
    # a rename but two stores, left as they are (as RenameLegacyStores
    # leaves them).
    method PrepareStoreNames {} {
        set dir $options(-data-dir)
        if {$dir eq ""} return
        foreach tmp [glob -nocomplain -directory $dir -type f *.aps.jidtmp *.aps-*.jidtmp] {
            set to [file rootname $tmp]
            if {![file exists $to]} { catch {file rename -- $tmp $to} }
        }
        foreach old [glob -nocomplain -directory $dir -type f *.aps] {
            set jid [file rootname [file tail $old]]
            if {![jid valid $jid] || [catch {jid norm $jid} n] || $n eq $jid} continue
            set new [file join $dir $n.aps]
            if {[file exists $new] && ![SameFile $old $new]} {
                catch {jlog warn "storage: [file tail $old] and [file tail $new] are two stores of one account; left as they are"}
                continue
            }
            $self MoveStore $old $new $jid
        }
    }

    # Where a store whose rename failed this run is: account JID (`jid
    # norm`'s form) -> the path it keeps until a start renames it.
    variable StoreAt {}
    # A store whose files a failed rename left under two names, a sidecar
    # (its -wal or -journal) under the new one and the main file under the
    # old, which nothing could bring together this run: account JID ->
    # where the sidecar is. Not opened (AccountStorePath refuses it):
    # opened without its -wal it would not see the committed frames there,
    # and its own fresh -wal would stand in the way of the next start's
    # move. The next start finishes the move.
    variable StoreSplit {}

    # Move one store, sidecars first and the main file last, so a crash
    # between them leaves the main file where a start looks for it (its
    # sidecars, found under the new name, are joined by it then). A move
    # that fails (on Windows a file another process holds: a virus scan, a
    # second instance) does not stop the backend: it is logged, the
    # sidecars already moved go back to the main file, and the store opens
    # under the name it has this run (StoreAt, AccountStorePath); the next
    # start tries again. A sidecar that cannot be moved back is copied
    # back; one that cannot be copied either leaves the store split
    # (StoreSplit), not opened this run. A sidecar under the new name while
    # the main file is still under the old one and has a sidecar of its
    # own there is a stray an earlier split left (an older build opened
    # the main file without it, which made a fresh one): it is stale, and
    # the main file's own replaces it. `name` is the account part of the
    # old file name.
    method MoveStore {old new name} {
        set moved {}
        set failed ""
        foreach suffix {-wal -shm -journal} {
            if {![file exists $old$suffix]} continue
            set force [expr {![file exists $new] && [file isfile $new$suffix]}]
            if {$force} {
                catch {jlog warn "storage: [file tail $new$suffix] is a stale leftover of an earlier failed rename; [file tail $old$suffix] replaces it"}
            }
            lassign [MoveVia $old$suffix $new$suffix $force] at err
            if {$at ne "$old$suffix"} { lappend moved $suffix $at }
            if {$err ne ""} {
                set failed "$old$suffix: $err"
                break
            }
        }
        set at $old
        if {$failed eq ""} {
            lassign [MoveVia $old $new] at err
            if {$err eq ""} return
            set failed "$old: $err"
        }
        catch {jlog warn "storage: cannot rename $old to [file tail $new] ($failed); opened under its old name, the next start tries again"}
        if {[jid valid $name] && ![catch {jid norm $name} n]} { set name $n }
        foreach {suffix from} $moved {
            lassign [MoveVia $from $old$suffix] - err
            if {$err eq ""} continue
            catch {jlog warn "storage: cannot move $from back to [file tail $old$suffix] ($err)"}
            if {[file exists $old$suffix]} {
                set err "[file tail $old$suffix] is in the way"
            } elseif {[catch {file copy -- $from $old$suffix} err]} {
                catch {file delete -- $old$suffix}
            } else {
                catch {file delete -- $from}
                continue
            }
            # The wal-index: SQLite builds it again from the -wal.
            if {$suffix eq "-shm"} continue
            catch {jlog error "storage: cannot copy $from back to [file tail $old$suffix] either ($err); the store of $name is not opened this run, the next start finishes the rename"}
            dict set StoreSplit $name $from
        }
        dict set StoreAt $name $at
    }

    # Rename `from` to `to` by way of `to.jidtmp`, so a case-insensitive
    # filesystem, where the two names are one file, renames it too. Returns
    # {where error}: where `from` is now and "" when it moved, else the
    # error; a move that failed halfway is taken back when it can be (a
    # temporary name it keeps is finished by the next start). Never into a
    # directory that is in the way, which `file rename` would move it into;
    # over a file in the way only with $force.
    proc MoveVia {from to {force 0}} {
        set tmp $to.jidtmp
        if {[file exists $tmp]} { return [list $from "$tmp is in the way"] }
        if {[catch {file rename -- $from $tmp} err]} { return [list $from $err] }
        if {[catch {file rename {*}[expr {$force ? {-force} : {}}] -- $tmp $to} err]} {
            if {[catch {file rename -- $tmp $from}]} { return [list $tmp $err] }
            return [list $from $err]
        }
        list $to ""
    }

    # Whether two paths name one file (a case-insensitive filesystem).
    proc SameFile {a b} {
        if {[catch {file stat $a sa; file stat $b sb}]} { return 0 }
        expr {$sa(dev) == $sb(dev) && $sa(ino) == $sb(ino)}
    }

    # -- the files, probed and keyed ------------------------------------------

    # Whether a database file exists and holds anything. A zero-length file is
    # what SQLite leaves behind when a connection was opened and nothing was
    # ever written, so it says as little about the store as no file at all.
    proc HasContent {path} {
        expr {[file exists $path] && [file size $path] > 0}
    }

    # The `PRAGMA key` (or rekey) statement for a raw 32-byte key: the x'…'
    # form takes the bytes as they are, no derivation.
    proc RawKeyPragma {dek {pragma key}} {
        set hex [binary encode hex $dek]
        if {[string length $hex] != 64} {
            error "a raw key must be exactly 32 bytes, not [expr {[string length $hex] / 2}]"
        }
        return "PRAGMA $pragma = \"x'$hex'\""
    }

    # The `PRAGMA key` statement for a passphrase, SQLCipher's own KDF over
    # its UTF-8 bytes -- the sqlite3 package encodes the statement once, so
    # the text goes in as it is. An empty passphrase is refused: to SQLCipher
    # it is no key at all.
    proc PassphrasePragma {passphrase} {
        if {$passphrase eq ""} { error "an empty passphrase is refused" }
        return "PRAGMA key = '[string map {' ''} $passphrase]'"
    }

    variable ProbeSeq 0

    # Whether `path` opens under `keyPragma` ("" for no key): `opens`, or
    # `wrong` when the first read fails with SQLITE_NOTADB, which is what
    # SQLCipher answers when the first page does not decrypt and what SQLite
    # answers to an encrypted file opened with no key. Anything else (busy,
    # I/O, corrupt) is an error with its message, never a wrong key. The
    # file must exist: SQLite would create one.
    method Probe {path {keyPragma ""}} {
        set cmd ${selfns}::probe[incr ProbeSeq]
        sqlite3 $cmd $path
        try {
            if {$keyPragma ne ""} { $cmd eval $keyPragma }
            # A file the live connection holds for a moment is waited for,
            # as tacky_store's own open does (core/storage.tcl).
            $cmd eval {PRAGMA busy_timeout = 5000}
            if {[catch {$cmd eval {SELECT count(*) FROM sqlite_master}} msg]} {
                if {[$cmd errorcode] == 26 || [string match "*file is not a database*" $msg]} {
                    return wrong
                }
                error "cannot read the schema of $path: $msg"
            }
            return opens
        } finally {
            catch {$cmd close}
        }
    }

    # Re-encrypt the database at `path` from the key `oldPragma` opens it
    # with to `dek`, in place: `PRAGMA rekey` rewrites every page under the
    # new key inside one transaction, so a crash leaves the file under one
    # key or the other, never half of each. The journal is switched to
    # DELETE for the duration, which checkpoints and removes the WAL -- its
    # frames were written under the old key, and a WAL is exactly the sidecar
    # a rekey must not leave behind; the next open puts WAL back. Runs on a
    # connection of its own and expects to be the only one: the caller has
    # closed every handle on the file. Proves the result: the file must open
    # under the new key before anyone writes a keyring claiming it does.
    method Rekey {path oldPragma dek} {
        set cmd ${selfns}::rekey[incr ProbeSeq]
        sqlite3 $cmd $path
        try {
            $cmd eval $oldPragma
            if {[catch {$cmd eval {SELECT count(*) FROM sqlite_master}} msg]} {
                if {[$cmd errorcode] == 26 || [string match "*file is not a database*" $msg]} {
                    return -code error -errorcode {TACKY STORAGE 3 WRONG_KEY} "storage key is incorrect"
                }
                error "cannot read the schema of $path: $msg"
            }
            $cmd eval {PRAGMA journal_mode = DELETE}
            $cmd eval [RawKeyPragma $dek rekey]
        } finally {
            catch {$cmd close}
        }
        if {[$self Probe $path [RawKeyPragma $dek]] ne "opens"} {
            error "$path does not open under its new key after the rekey"
        }
    }

    method KeyringPath {} {
        # Keyring::path_for: the database's name with `.keys` appended, in
        # the same directory.
        return "$options(-store-path).keys"
    }

    method HasKeyring {} {
        expr {$options(-store-path) ne "" && [::tacky::core::keyring::exists [$self KeyringPath]]}
    }

    # The keyring's metadata: {slots {..} hardware {..} autolock N
    # pending_rekey 0|1}, or the empty shape without a keyring.
    method KeyringInfo {} {
        if {![$self HasKeyring]} {
            return [dict create slots {} hardware {} autolock 0 pending_rekey 0]
        }
        ::tacky::core::keyring::info [$self KeyringPath]
    }

    # The main tier's keyring (see the header): beside accounts.db in the
    # config directory, under a name of its own rather than `<store>.keys`,
    # since it keys no file of that name but every per-account store.
    method MainKeyringPath {} {
        return [file join $options(-config-dir) data.keys]
    }

    method HasMainKeyring {} {
        expr {$options(-config-dir) ne ""
            && [::tacky::core::keyring::exists [$self MainKeyringPath]]}
    }

    # data.keys' metadata, in KeyringInfo's shape; the empty shape without one.
    method MainKeyringInfo {} {
        if {![$self HasMainKeyring]} {
            return [dict create slots {} hardware {} autolock 0 pending_rekey 0]
        }
        ::tacky::core::keyring::info [$self MainKeyringPath]
    }

    # Whether the store is in two tiers. A fact of the files, so it reads
    # the same in every state and across a relaunch; a transient session has
    # no config directory and so is never split.
    method IsSplit {} {
        $self HasMainKeyring
    }

    # A secret as tacky::core::keyring spells it: `kind` is passphrase, pin or key
    # (the client's names), `device` the 32 bytes that bind a pin.
    proc SecretDict {kind secret {device ""}} {
        switch -- $kind {
            passphrase { dict create kind passphrase secret $secret }
            pin {
                if {$device eq ""} {
                    dict create kind pin secret $secret
                } else {
                    dict create kind pin_device secret $secret device $device
                }
            }
            key { dict create kind device device $secret }
            default { error "unknown secret kind $kind" }
        }
    }

    # The keyring slot a secret kind opens.
    proc SlotOf {kind} {
        expr {$kind eq "key" ? "device" : $kind}
    }

    # Whether an error's -errorcode names a wrong key: the sqlite3 store's
    # WRONG_KEY, the keyring's WRONG_SECRET, or the backup's WRONG_KEY.
    proc IsWrongKey {opts} {
        set code [dict get $opts -errorcode]
        expr {"WRONG_KEY" in $code || "WRONG_SECRET" in $code}
    }

    # Open accounts.db with no key, or find out that it needs one. Returns
    # the state that follows -- plaintext (the store is open) or locked (no
    # store) -- mirroring what the storage crate's Vault::open did:
    #
    # - No keyring and the file opens (or does not exist yet): plaintext.
    # - A keyring beside it and the file does not open without a key:
    #   locked, waiting for `unlock`.
    # - A keyring beside a file that is missing or empty: locked too. The
    #   keyring is the only copy of the DEK every per-account file is keyed
    #   with, so losing accounts.db to a cleanup, a sync client or a crashed
    #   rename must not cost every archive on the device; `unlock` recreates
    #   the store under the DEK once the secret has been checked. Nothing on
    #   disk is deleted or created before then.
    # - A keyring beside a file that exists, has content, and opens with no
    #   key: the keyring is stale only when `.storage-decrypted` says a
    #   decrypt reached its swap (a decrypt that crashed after swapping the
    #   file and before deleting the keyring); then it goes and the store is
    #   plaintext. Without that mark the file is one restored or put there
    #   by something else (or left by a decrypt of a version before the
    #   mark), and the keyrings are the only copies of the DEKs the
    #   per-account files are under: both are moved aside, never deleted
    #   (`<name>.orphan-<microseconds>`, MoveKeyringAside), the store opens
    #   plaintext, and the host is told -- `storage info` `foundPlaintext`
    #   and `storage <FoundPlaintext>` -- so its policy can encrypt the
    #   store again and tell the person. (Until 1.3.5 the keyrings were
    #   deleted on sight, silently.) A keyring that cannot be moved leaves
    #   the store locked.
    # - No keyring and an encrypted file: a store keyed by a passphrase
    #   directly, from before the keyring. Locked; `unlock -passphrase`
    #   adopts it.
    #
    # The main keyring (data.keys) follows the call keyring's rule: beside an
    # accounts.db with content that opens with no key, and the decrypt's mark,
    # it is stale -- the same decrypt, which deletes data.keys before
    # accounts.db.keys, cut short before either went -- and goes too, first.
    # Alone beside such a file with no mark (accounts.db and its keyring lost
    # and a fresh one made since) it is moved aside the same way, and told
    # the same way: it is the only copy of the key the per-account stores
    # are under. Beside a missing or empty
    # accounts.db it stays, as the call keyring does. One beside an encrypted
    # accounts.db with no call keyring is not repaired here; `unlock` says so.
    method OpenStore {} {
        $self CloseStore
        $self RemoveLockedStand-in
        set path $options(-store-path)
        if {$path eq ""} {
            set Store [tacky_store ${selfns}::store]
            return plaintext
        }
        # The decrypt's mark is read once and goes whatever follows: past
        # this open it is either used or stale (a decrypt that crashed in
        # its staging, the live files still encrypted).
        set decrypted [$self DecryptedMarkRead]
        $self DecryptedMarkDelete
        if {[$self HasKeyring]} {
            if {![HasContent $path]} { return locked }
            switch -- [$self Probe $path] {
                opens {
                    if {!$decrypted} {
                        # data.keys first, as every removal goes.
                        if {[$self HasMainKeyring]
                                && ![$self MoveKeyringAside [$self MainKeyringPath]]} {
                            return locked
                        }
                        if {![$self MoveKeyringAside [$self KeyringPath]]} { return locked }
                    } else {
                        if {[$self HasMainKeyring]} {
                            ::tacky::core::keyring::delete [$self MainKeyringPath]
                        }
                        ::tacky::core::keyring::delete [$self KeyringPath]
                    }
                }
                wrong { return locked }
            }
        } elseif {[HasContent $path]} {
            if {[$self Probe $path] eq "wrong"} { return locked }
            if {[$self HasMainKeyring]} {
                if {$decrypted} {
                    ::tacky::core::keyring::delete [$self MainKeyringPath]
                } elseif {![$self MoveKeyringAside [$self MainKeyringPath]]} {
                    return locked
                }
            }
        }
        set Store [tacky_store ${selfns}::store -path $path]
        return plaintext
    }

    # Rename the keyring at `path` to `<path>.orphan-<microseconds>`, beside
    # it, and note the new name in FoundPlaintext; whether it moved.
    method MoveKeyringAside {path} {
        set to $path.orphan-[tacky::clock microseconds]
        if {[catch {file rename -- $path $to} err]} {
            catch {jlog warn "storage: could not move the keyring $path aside: $err"}
            return 0
        }
        catch {jlog warn "storage: accounts.db opens without a key beside its keyring, and no decrypt left it so; the keyring is kept as $to"}
        lappend FoundPlaintext $to
        return 1
    }

    # `.storage-decrypted` in the config directory: written by a decrypt
    # before its swap and deleted after its keyrings went (FinishMigration),
    # it is what tells OpenStore that a keyring beside an accounts.db that
    # opens with no key was left by that decrypt cut short, rather than a
    # plaintext file restored or put beside the keyring.
    method DecryptedMarkPath {} {
        return [file join $options(-config-dir) .storage-decrypted]
    }

    method DecryptedMarkRead {} {
        expr {$options(-config-dir) ne "" && [file isfile [$self DecryptedMarkPath]]}
    }

    method DecryptedMarkWrite {} {
        set fh [open [$self DecryptedMarkPath] w]
        try { puts -nonewline $fh decrypt } finally { close $fh }
    }

    method DecryptedMarkDelete {} {
        if {$options(-config-dir) ne ""} {
            catch {file delete -- [$self DecryptedMarkPath]}
        }
    }

    # Open accounts.db under `dek`, the DEK a keyring slot just unwrapped;
    # `kind` and `secret` are the secret that unwrapped it. A file that is
    # missing or empty is created here, encrypted. A file the DEK does not
    # open is an adoption a crash interrupted between the keyring's write and
    # the rekey -- but only when the keyring says so (`pending_rekey`) and
    # the passphrase that unwrapped the DEK opens the file, in which case the
    # rekey is finished here; a keyring without the mark beside a
    # passphrase-keyed file is somebody else's and is refused, whatever the
    # passphrase opens.
    method OpenWithDek {dek kind secret} {
        $self RemoveLockedStand-in
        set path $options(-store-path)
        set keys [$self KeyringPath]
        set pending [dict get [$self KeyringInfo] pending_rekey]
        if {[catch {tacky_store ${selfns}::store -path $path -rawkey $dek} store opts]} {
            if {![IsWrongKey $opts]} { return -options $opts $store }
            if {$pending && $kind eq "passphrase"
                    && [$self Probe $path [PassphrasePragma $secret]] eq "opens"} {
                $self Rekey $path [PassphrasePragma $secret] $dek
                set store [tacky_store ${selfns}::store -path $path -rawkey $dek]
            } else {
                error "the keyring's key does not open this database; the keyring is not this store's"
            }
        }
        set Store $store
        set Dek $dek
        # One DEK for both tiers until the store is split; a split store's
        # main DEK is data.keys' to give (UnwrapMain), and only to a
        # main-tier secret.
        set DekMain [if {[$self IsSplit]} {} else {string cat $dek}]
        # accounts.db is under the DEK now, but the adoption is complete only
        # once every per-account store is too; the mark stays until then, and
        # only the passphrase the stores are still under can finish them. Run
        # on every passphrase unlock, marked or not: an install whose mark an
        # earlier version cleared too soon has stores left under the
        # passphrase and no mark to say so. Returns the failures, as Adopt
        # does.
        if {$kind eq "passphrase"} {
            return [$self FinishAdoption $secret $dek]
        }
        return {}
    }

    # The second half of an adoption: every per-account store still under
    # the passphrase is rekeyed to the DEK, one by one -- a store already
    # under the DEK (a run before got that far) is left alone, and a failure
    # on one does not stop the others. The keyring's `pending_rekey` mark is
    # cleared only when none failed, so the next passphrase unlock finishes
    # what this one could not. Returns the failures.
    #
    # A split store has nothing to adopt: `split` refuses a keyring still
    # marked, so every per-account store was under the call DEK when it
    # ran, and they are under DekMain since -- which this DEK does not open,
    # and which a rekey from the passphrase must not be tried on.
    method FinishAdoption {passphrase dek} {
        if {[$self IsSplit]} { return {} }
        set failed {}
        foreach row [$Store account_list] {
            set f [$self AccountStorePath [dict get $row jid]]
            if {![file exists $f]} continue
            if {[catch {
                if {[$self Probe $f [RawKeyPragma $dek]] ne "opens"} {
                    $self Rekey $f [PassphrasePragma $passphrase] $dek
                }
            } err]} {
                lappend failed "$f ($err)"
            }
        }
        if {![llength $failed] && [dict get [$self KeyringInfo] pending_rekey]} {
            catch {::tacky::core::keyring::set_pending_rekey [$self KeyringPath] 0}
        }
        return $failed
    }

    method CloseStore {} {
        # What the call inbox knew of this file (callinbox.tcl) goes with it.
        catch {::tacky::callinbox::forget}
        if {$Store ne ""} { catch {$Store destroy} ; set Store "" }
        set Dek ""
        set DekMain ""
    }

    # While locked, the command name the modules hold (`${selfns}::store`,
    # the one tacky_type handed them as -store) answers "storage is locked"
    # to every call, so a module that outlives a lock fails in the words the
    # client expects rather than with an unknown command. Replaced by the
    # real store on unlock.
    method InstallLockedStand-in {} {
        set name ${selfns}::store
        if {[info commands $name] ne ""} return
        proc $name {args} {
            return -code error -errorcode {TACKY tacky::core::storage 11 LOCKED} "storage is locked"
        }
    }

    method RemoveLockedStand-in {} {
        set name ${selfns}::store
        if {[info procs $name] ne ""} { rename $name {} }
    }

    # The store every other module writes through. Empty while locked, which
    # is why tacky_type defers the rest of its setup until CompleteUnlock.
    # In `call` it is accounts.db, open as ever: the call tier is the
    # accounts store, and what is closed then is the per-account ones.
    method store {} {
        if {$State eq "locked"} { return "" }
        return $Store
    }

    # An "encrypt" marker only ever makes sense on a plaintext db (that's
    # what pending-encrypt means); a "decrypt" marker only on a still-locked
    # one (awaiting unlock to actually run). Either marker found alongside
    # the *other* State here means a migration already completed for real
    # (the file swap succeeded) but the process crashed before the marker
    # itself got deleted - stale, self-heal by deleting it now rather than
    # leaving it to block a future request forever. State is never anything
    # but plaintext/locked at construction (unlock hasn't run yet), so
    # that's the full set of combinations to check.
    method CleanStaleMarker {} {
        set marker [$self MarkerRead]
        if {$marker eq "encrypt" && $State ne "plaintext"} { $self MarkerDelete }
        if {$marker eq "decrypt" && $State ne "locked"} { $self MarkerDelete }
    }

    # True once accounts.db is open: genuinely plaintext, unlocked, or in
    # `call`, where it is the one store open.
    method Readable {} {
        expr {$State ne "locked"}
    }

    # The DEK, as bytes, for client.tcl to key each per-account db with:
    # the main tier's, and only while it is open; "" for a plaintext store
    # and in `call`, where no per-account store is to be opened at all.
    method rawkey {} {
        if {$State ne "unlocked"} { return "" }
        return $DekMain
    }

    # accounts.db's DEK (the call tier's) while it is open under one, call
    # or unlocked; "" otherwise. The same bytes as rawkey on a store that
    # has not been split. For the backup, which reads accounts.db, and for
    # the tests.
    method callkey {} {
        if {$State ni {call unlocked}} { return "" }
        return $Dek
    }

    # The raw plaintext|locked|call|unlocked state, ignoring any
    # pending-request marker - unlike status, this never lies about whether
    # the db is actually keyed right now. file.tcl's at-rest attachment
    # encryption gate needs exactly this: during a pending-decrypt window
    # the db is still genuinely encrypted, even though status reports
    # pending-decrypt.
    method state {} {
        return $State
    }

    method MarkerFile {} {
        return [file join $options(-config-dir) .storage-pending]
    }

    method MarkerRead {} {
        set f [$self MarkerFile]
        if {$options(-config-dir) eq "" || ![file isfile $f]} { return "" }
        set fh [open $f r]
        try { return [string trim [read $fh]] } finally { close $fh }
    }

    method MarkerWrite {direction} {
        set fh [open [$self MarkerFile] w]
        try { puts -nonewline $fh $direction } finally { close $fh }
    }

    method MarkerDelete {} {
        catch {file delete -- [$self MarkerFile]}
    }

    # A marker can only ever be genuinely pending here, not stale:
    # CleanStaleMarker already ran at construction, and unlock/encrypt/
    # decrypt all delete it themselves the moment it stops being pending.
    # `call` is reported as itself: a pending decrypt is the main tier's
    # business and is only read once that is open.
    tackymethod status {args} {
        switch -- $State {
            plaintext { return [expr {[$self MarkerRead] eq "encrypt" ? "pending-encrypt" : "plaintext"}] }
            unlocked  { return [expr {[$self MarkerRead] eq "decrypt" ? "pending-decrypt" : "unlocked"}] }
            default   { return $State }
        }
    }

    # What the lock screen needs before anything is unlocked: which slots
    # exist (so a PIN pad is shown only where a PIN can open the store), the
    # autolock delay, and why the store is locked. `slots` is empty and
    # `autolock` 0 for a plaintext store and for one from before the keyring.
    # Read from the keyring file, so it answers in every state.
    #
    # On the wire this is `storage info`. snit reserves `info` for its own
    # introspection on every instance, so the method is `LockInfo` here and
    # tacky_type routes `storage info` to it (see its component declaration).
    #
    # Since 1.0.4 it also says how the store is tiered: `split`, `tier`
    # (`none` while plaintext or locked, `call`, or `main` once everything
    # is open -- which is what an unlocked store that was never split is),
    # and the main keyring's `mainSlots` and `mainHardware`, which on a
    # store not split are `slots` and `hardware`: there the one keyring is
    # both tiers'. `slots` and `hardware` stay the call keyring's, so a host
    # written before the split reads what it always read.
    tackymethod LockInfo {args} {
        set li [$self KeyringInfo]
        set split [$self IsSplit]
        set mi [expr {$split ? [$self MainKeyringInfo] : $li}]
        # `hardware`: which slots also need the 32 bytes the device holds.
        # The client reads this before prompting: a bound pin slot refuses
        # the PIN on its own, so the device key has to be fetched first.
        # `autolockVerified`: whether the last unlock found the delay set
        # with the key; false is the host's to act on, since the host runs
        # the timer.
        set autolock [dict get $li autolock]
        set verified $AutolockVerified
        if {$split} {
            # Two files, one policy (the header): the shorter delay is the
            # one in effect, and it is vouched for only if each file's was
            # at its last unwrap and the two agree -- one file's delay
            # raised by hand, or its pin slot deleted, is a disagreement.
            set mainAutolock [dict get $mi autolock]
            set verified [expr {$AutolockVerified && $AutolockVerifiedMain
                && $autolock == $mainAutolock}]
            set autolock [expr {min($autolock, $mainAutolock)}]
        }
        set tier none
        if {$State eq "call"} { set tier call }
        if {$State eq "unlocked"} { set tier main }
        dict create status [$self status] slots [dict get $li slots] \
            hardware [dict get $li hardware] autolock $autolock lockedBy $LockedBy \
            autolockVerified $verified split $split tier $tier \
            mainSlots [dict get $mi slots] mainHardware [dict get $mi hardware] \
            {*}[if {[llength $FoundPlaintext]} {list foundPlaintext 1}]
    }

    # The one secret among -passphrase, -pin and -key in $args, as {kind
    # secret device mainKey mainDeviceKey}; `allowed` names the kinds this
    # method takes. -key is 32 raw bytes (base64 on the wire; tackyd-json
    # decodes it). With `optional` the secret may be absent too, and kind,
    # secret and device are then "": an unlock from `call`, where the call
    # tier is open already and the main-tier arguments are what count.
    #
    # -mainKey and -mainDeviceKey are the main tier's (see the header): K2,
    # the key the platform releases only with the person present, for
    # data.keys' device slot, and the same 32 bytes as they bind its pin
    # slot. They ride beside the one secret rather than counting as one --
    # a host sends them with whatever it unlocks the call tier with, and on
    # a store that has not been split they are ignored -- but they are
    # checked like -deviceKey wherever they are given.
    method SecretArg {args allowed {optional 0}} {
        set main {}
        foreach name {mainKey mainDeviceKey} {
            set v ""
            if {[dict exists $args -$name]} {
                set v [dict get $args -$name]
                if {[string length $v] != 32} {
                    error "$name must be exactly 32 bytes"
                }
            }
            lappend main $v
        }
        set found {}
        foreach kind {passphrase pin key} {
            if {[dict exists $args -$kind]} { lappend found $kind }
        }
        if {$optional && ![llength $found]} {
            if {[dict exists $args -deviceKey]} {
                error "-deviceKey goes with -pin"
            }
            return [list "" "" "" {*}$main]
        }
        if {[llength $found] != 1} {
            error "exactly one of [join [lmap k $allowed {set k -$k}] {, }] is required"
        }
        set kind [lindex $found 0]
        if {$kind ni $allowed} {
            error "-$kind is not accepted here; use [join [lmap k $allowed {set k -$k}] { or }]"
        }
        set secret [dict get $args -$kind]
        if {$kind eq "key" && [string length $secret] != 32} {
            error "key must be exactly 32 bytes"
        }
        # -deviceKey rides along with a pin: 32 bytes the host holds in
        # hardware, mixed into the derivation. Six digits are twenty bits, so
        # without it a copied keyring is a million offline guesses; with it
        # the file is worth nothing away from the device.
        set device ""
        if {[dict exists $args -deviceKey]} {
            if {$kind ne "pin"} {
                error "-deviceKey goes with -pin, not with -$kind"
            }
            set device [dict get $args -deviceKey]
            if {[string length $device] != 32} {
                error "deviceKey must be exactly 32 bytes"
            }
        }
        return [list $kind $secret $device {*}$main]
    }

    # The wrong-secret error text the client shows.
    proc IncorrectMessage {kind} {
        return "incorrect $kind"
    }

    # Run a script and turn a wrong key -- the store's, the keyring's or the
    # backup's -- into the client's wording; everything else passes through
    # (a device-bound pin slot refusing the pin alone says so in its own
    # words, which the client shows as they are).
    method Unwrapping {kind script} {
        if {[catch {uplevel 1 $script} err opts]} {
            if {[IsWrongKey $opts]} {
                error [IncorrectMessage $kind]
            }
            return -options $opts $err
        }
    }

    # The DEK from the slot `kind` opens, or the client's wording for a
    # secret that does not open it. The slot's existence is checked first,
    # so a missing slot is "storage has no pin slot", not a wrong pin.
    # Records whether the keyring's delay is vouched for (AutolockVerified).
    method Unwrap {kind secret device} {
        set slot [SlotOf $kind]
        if {$slot ni [dict get [$self KeyringInfo] slots]} {
            error "storage has no $kind slot"
        }
        $self Unwrapping $kind {
            set r [::tacky::core::keyring::unwrap [$self KeyringPath] [SecretDict $kind $secret $device]]
        }
        set AutolockVerified [dict get $r autolock_verified]
        return [dict get $r dek]
    }

    # The main-tier secret an unlock request carries, as {kind SECRET} with
    # SECRET in tacky::core::keyring's spelling, or "" when it carries none
    # data.keys has a slot for. In a fixed order, and only the first that
    # data.keys can take is ever tried: the
    # passphrase, the same in both keyrings; the PIN, bound to -mainDeviceKey
    # when the main pin slot is bound (as a host with K2 always writes it)
    # and on its own when it is not (one `split -pin` wrote without
    # -mainDeviceKey); then -mainKey, K2 itself, for the device slot. A PIN
    # whose main slot is bound but which came without -mainDeviceKey is not
    # a main secret: the request falls through to -mainKey, or to none.
    method MainSecret {passphrase pin mainKey mainDeviceKey} {
        set mi [$self MainKeyringInfo]
        set slots [dict get $mi slots]
        if {$passphrase ne "" && "passphrase" in $slots} {
            return [list passphrase [SecretDict passphrase $passphrase]]
        }
        if {$pin ne "" && "pin" in $slots} {
            if {"pin" ni [dict get $mi hardware]} {
                return [list pin [SecretDict pin $pin]]
            }
            if {$mainDeviceKey ne ""} {
                return [list pin [SecretDict pin $pin $mainDeviceKey]]
            }
        }
        if {$mainKey ne "" && "device" in $slots} {
            return [list key [SecretDict key $mainKey]]
        }
        return ""
    }

    # UnwrapMain of MainSecret's choice `main`, from the -passphrase or -pin
    # as typed. Until 1.3.0 an unlock read them through expr's ?:, which
    # answers text that reads as a number as that number (a PIN 0123 as
    # 123, 000000 as 0), and HealMainSlots wrote data.keys' slot under that
    # form: when the typed text is refused and its old number form opens
    # the slot, the slot is rewritten under the typed text. Only for a
    # typed text the call keyring takes: every old path checked the text
    # there before it wrote a slot under the number, while a mere alias
    # (0123456 for 123456, 0x7b for 123) the call keyring refuses; taken
    # from `call`, it would reseal the slot under the alias and lock the
    # real PIN out. From `locked` the call tier has checked it already
    # (CALLCHECKED 1); from `call` it is checked here, against DEVICE.
    method UnwrapMainTyped {main pass pin mainKey mainDeviceKey {callChecked 1} {device ""}} {
        if {![catch {$self UnwrapMain {*}$main} dek opts]} { return $dek }
        set kind [lindex $main 0]
        set oldPass [ExprForm $pass]
        set oldPin [ExprForm $pin]
        set typed [if {$kind eq "passphrase"} {string cat $pass} else {string cat $pin}]
        if {($oldPass ne $pass || $oldPin ne $pin) && $kind in {passphrase pin}
                && ($callChecked || [$self AcceptedByCallKeyring "" $kind $typed $device])} {
            set old [$self MainSecret $oldPass $oldPin $mainKey $mainDeviceKey]
            if {[lindex $old 0] eq $kind && ![catch {$self UnwrapMain {*}$old} oldDek]} {
                if {[catch {::tacky::core::keyring::set_slot [$self MainKeyringPath] [lindex $main 1] $oldDek} err]} {
                    catch {jlog warn "storage: could not rewrite the main keyring's [SlotOf $kind] slot under the typed text: $err"}
                }
                return $oldDek
            }
        }
        return -options $opts $dek
    }

    # What expr's ?: made of a secret before 1.3.0: the number it reads as,
    # or itself (UnwrapMainTyped).
    proc ExprForm {s} {
        if {$s eq "" || [catch {expr {$s}} n]} { return $s }
        return $n
    }

    # DekMain from data.keys under the secret MainSecret chose, a wrong one
    # in the client's words as Unwrap's are; records whether data.keys'
    # delay is vouched for (AutolockVerifiedMain).
    method UnwrapMain {kind secret} {
        $self Unwrapping $kind {
            set r [::tacky::core::keyring::unwrap [$self MainKeyringPath] $secret]
        }
        set AutolockVerifiedMain [dict get $r autolock_verified]
        return [dict get $r dek]
    }

    # With DekMain in hand, every secret of the same request whose slot
    # data.keys lacks is added to it: the passphrase, the PIN bound to
    # -mainDeviceKey, and -mainKey. This is how a store split by its device
    # key alone (a desktop opened by K2, an iPhone by Face ID) gains its
    # passphrase or PIN slot at the first unlock that carries one, without a
    # request of its own. The passphrase and the PIN are taken only once the
    # call keyring has accepted them -- `verified` is the kind the call tier
    # was just opened with, which needs no second look, and any other is
    # unwrapped against accounts.db.keys first -- so a mistyped PIN never
    # becomes the main tier's; one the call keyring refuses is left out
    # rather than failing an unlock that has succeeded. A slot that cannot
    # be written is logged, for the same reason; the next unlock tries again.
    #
    # Nor is a key that opens the call tier ever written into data.keys, as
    # -mainKey or as the -mainDeviceKey a PIN slot is bound to (IsCallKey):
    # split and set_device_key refuse K1 in K2's place, and so does this
    # path: else one unlock from a host that sent its one device key in
    # both places (`unlock -passphrase P -mainKey K1` on a store split
    # with the passphrase alone) would make the ungated K1 open the
    # archives for good. It is skipped with a warning: the unlock itself
    # opened the main tier with another secret and stands.
    method HealMainSlots {verified passphrase pin device mainKey mainDeviceKey} {
        set mi [$self MainKeyringInfo]
        set slots [dict get $mi slots]
        # A main PIN slot an older version wrote unbound (set_pin or split
        # -pin without -mainDeviceKey) opens data.keys by six digits alone: an
        # unlock that carries the PIN and K2 rewrites it bound.
        set unboundPin [expr {"pin" in $slots && "pin" ni [dict get $mi hardware]}]
        set add {}
        if {$passphrase ne "" && "passphrase" ni $slots
                && [$self AcceptedByCallKeyring $verified passphrase $passphrase ""]} {
            lappend add [SecretDict passphrase $passphrase]
        }
        if {$pin ne "" && $mainDeviceKey ne "" && ("pin" ni $slots || $unboundPin)} {
            if {[$self IsCallKey $mainDeviceKey $device]} {
                catch {jlog warn "storage: not binding the main keyring's pin slot to the key that opens the call tier"}
            } elseif {[$self AcceptedByCallKeyring $verified pin $pin $device]} {
                if {$unboundPin} {
                    catch {jlog warn "storage: the main keyring's pin slot was not bound to the main device key; bound now"}
                }
                lappend add [SecretDict pin $pin $mainDeviceKey]
            }
        }
        if {$mainKey ne "" && "device" ni $slots} {
            if {[$self IsCallKey $mainKey $device]} {
                catch {jlog warn "storage: not adding the key that opens the call tier as the main keyring's device slot"}
            } else {
                lappend add [SecretDict key $mainKey]
            }
        }
        foreach secret $add {
            if {[catch {::tacky::core::keyring::set_slot [$self MainKeyringPath] $secret $DekMain} err]} {
                catch {jlog warn "storage: could not add the main keyring's [SlotOf [dict get $secret kind]] slot: $err"}
            }
        }
    }

    # Whether the call keyring takes this secret: yes without asking when it
    # is the kind the call tier was just opened with (`verified`), else by
    # unwrapping it, which must give the DEK accounts.db is open under.
    method AcceptedByCallKeyring {verified kind secret device} {
        if {$kind eq $verified} { return 1 }
        if {[SlotOf $kind] ni [dict get [$self KeyringInfo] slots]} { return 0 }
        if {[catch {$self Unwrap $kind $secret $device} dek]} { return 0 }
        expr {$dek eq $Dek}
    }

    # Whether 32 bytes offered for one of data.keys' slots (-mainKey, or the
    # -mainDeviceKey its PIN slot is bound to) are a key that opens the call
    # tier: the -deviceKey of the same request, or the key of accounts.db.keys'
    # device slot. Either written into data.keys would let the ungated K1
    # open the archives, which is what the split exists to prevent. Both
    # checks are cheap -- a string compare, and a device-slot unwrap, which
    # is no Argon2id -- so every path that writes a main slot makes them.
    method IsCallKey {key {device ""}} {
        if {$key eq ""} { return 0 }
        if {$device ne "" && $key eq $device} { return 1 }
        if {"device" ni [dict get [$self KeyringInfo] slots]} { return 0 }
        expr {![catch {::tacky::core::keyring::unwrap [$self KeyringPath] [SecretDict key $key]}]}
    }

    # Unlock with exactly one of -passphrase, -pin or -key. At startup this
    # ends the constructor's deferral of the rest of tacky_type's setup; after
    # a run-time lock it reconnects the accounts `lock` disconnected.
    #
    # On a split store (the header) the secret opens the call tier, exactly
    # as it opened the one tier before, and then the main tier opens too if
    # the request carries a secret for it (MainSecret: -passphrase, -pin
    # with -mainDeviceKey, or -mainKey); slots data.keys lacks are added
    # from the same request (HealMainSlots). Without one the store is left
    # in `call`, and a later unlock from `call` needs only the main secret
    # (UnlockMain). A wrong main secret fails the request in the usual words
    # -- "incorrect pin" -- but the call tier stays open: a host told
    # "incorrect pin" by an unlock of a split store is in `call`, and
    # `<Unlocked> -tier call` has been emitted. Both tiers opened by one
    # request emit one `<Unlocked> -tier main` and boot once, rather than
    # building the call-tier clients only to promote them at once.
    tackymethod unlock {args} {
        # The person is here: a close still waiting on a call is moot.
        $self CancelCloseMain
        if {$State eq "call"} {
            $self UnlockMain $args
            return
        }
        if {$State ne "locked"} {
            error "storage is not locked"
        }
        lassign [$self SecretArg $args {passphrase pin key}] kind secret device mainKey mainDeviceKey
        set failed {}
        if {![$self HasKeyring]} {
            # A main keyring with no call keyring beside an encrypted
            # accounts.db is not a state any run of this module leaves
            # (split writes data.keys only beside an accounts.db.keys, and
            # every removal takes data.keys first); guessing which half is
            # missing could only make it worse.
            if {[$self HasMainKeyring]} {
                error "the main keyring is present but the call keyring is missing"
            }
            # No keyring: a store keyed by its passphrase directly, from
            # before the keyring existed. Only the passphrase can open it,
            # and opening it is the moment it moves onto a DEK. The
            # passphrase is checked against the file first, so a wrong one
            # costs nothing and changes nothing.
            if {$kind ne "passphrase"} {
                error "storage has no $kind slot"
            }
            if {[$self Probe $options(-store-path) [PassphrasePragma $secret]] ne "opens"} {
                error [IncorrectMessage $kind]
            }
            set failed [$self Adopt $secret]
        } else {
            set dek [$self Unwrap $kind $secret $device]
            set failed [$self OpenWithDek $dek $kind $secret]
        }
        set LockedBy ""
        if {[$self IsSplit]} {
            set pass [if {$kind eq "passphrase"} {string cat $secret}]
            set pin [if {$kind eq "pin"} {string cat $secret}]
            set main [$self MainSecret $pass $pin $mainKey $mainDeviceKey]
            if {$main ne ""
                    && ![catch {$self UnwrapMainTyped $main $pass $pin $mainKey $mainDeviceKey} dekMain mainOpts]} {
                set DekMain $dekMain
                $self HealMainSlots $kind $pass $pin $device $mainKey $mainDeviceKey
                set State unlocked
                $self Resume
                $options(-owner) emit storage <Unlocked> -tier main
                return
            }
            # The call tier alone, for want of a main secret or because the
            # one given was wrong: the clients come up in their call tier
            # either way, and a wrong one is said after.
            set State call
            $self Resume
            $options(-owner) emit storage <Unlocked> -tier call
            if {$main ne ""} {
                return -options $mainOpts $dekMain
            }
            return
        }
        set State unlocked
        # A pending decrypt means the gate isn't done yet - the caller has
        # to run it before normal boot proceeds, same as pending-encrypt
        # defers CompleteUnlock at construction time.
        $self Resume
        $options(-owner) emit storage <Unlocked> -tier main
        if {[llength $failed]} {
            error "storage is unlocked, but re-keying failed for: [join $failed {; }]"
        }
        return
    }

    # The second half of a split store's unlock, from `call`: accounts.db is
    # open already, so the call-tier secret is not needed (it may be absent,
    # as from a host that sends K2 alone) and a main-tier secret is what the
    # request must carry. A wrong one leaves the store in `call`. On success
    # the clients are promoted (Resume from `call`).
    #
    # A PIN or passphrase the request does carry is always checked, though:
    # when data.keys has no slot it can open (a store split by K2 alone, as
    # an iPhone by Face ID, has no main PIN slot until an unlock adds it)
    # MainSecret falls through to -mainKey, and the PIN typed beside it
    # would then never be looked at, so a host that sent whatever the
    # person typed with K2 would open the store and count a wrong PIN as a
    # right one. Such a secret is checked against
    # accounts.db.keys, as from `locked`, and a wrong one is "incorrect pin"
    # (or passphrase) with the store left in `call`; a right one is also
    # what lets HealMainSlots add its slot from here. -key, the host's own
    # 32 bytes and not a person's, is not looked at again.
    method UnlockMain {request} {
        lassign [$self SecretArg $request {passphrase pin key} 1] kind secret device mainKey mainDeviceKey
        set pass [if {$kind eq "passphrase"} {string cat $secret}]
        set pin [if {$kind eq "pin"} {string cat $secret}]
        set main [$self MainSecret $pass $pin $mainKey $mainDeviceKey]
        if {$main eq ""} {
            error "storage is in call state; a main-tier secret is required"
        }
        set verified ""
        if {$kind in {passphrase pin}} {
            if {[lindex $main 0] ne $kind && [$self Unwrap $kind $secret $device] ne $Dek} {
                error [IncorrectMessage $kind]
            }
            set verified $kind
        }
        set DekMain [$self UnwrapMainTyped $main $pass $pin $mainKey $mainDeviceKey \
            [expr {[lindex $main 0] ne $kind}] $device]
        $self HealMainSlots $verified $pass $pin $device $mainKey $mainDeviceKey
        set State unlocked
        $self Resume call
        $options(-owner) emit storage <Unlocked> -tier main
    }

    # The migration from before the keyring, on the first successful
    # passphrase unlock (the passphrase has been checked against the file):
    # accounts.db moves onto a fresh DEK and gets its keyring, then every
    # per-account store that exists is rekeyed to the same DEK. Vault::adopt
    # is the reference for the order:
    #
    # - The keyring first, while nothing is rekeyed: a keyring that cannot be
    #   written costs nothing but the attempt. It is written whole at a
    #   temporary name with `pending_rekey` set and renamed into place, so
    #   there is no moment at which an unmarked keyring sits beside the
    #   passphrase-keyed file.
    # - Then the rekey. If it fails and the file provably still opens under
    #   the passphrase, the keyring goes again -- a keyring claiming
    #   otherwise would make the next launch refuse the passphrase. If the
    #   file does not (the rekey may have committed; an I/O error could be
    #   either), the keyring is the only copy of a key the file may be under
    #   and it stays: the store comes up locked with a keyring, which
    #   `unlock` opens or finishes.
    # - Then the store is opened under the DEK and the per-account files are
    #   rekeyed (FinishAdoption), the marker cleared only once all of them
    #   are.
    #
    # The per-account files are done one by one and a failure on one does
    # not stop the others -- the accounts store is unlocked either way, and
    # an account whose file would not rekey is reported rather than left to
    # block every other. Returns the list of failures.
    method Adopt {passphrase} {
        set path $options(-store-path)
        set keys [$self KeyringPath]
        set tmp $keys.adopt
        file delete -force -- $tmp
        set dek [::tacky::core::keyring::new $tmp [SecretDict passphrase $passphrase]]
        ::tacky::core::keyring::set_pending_rekey $tmp 1
        file rename -force -- $tmp $keys
        if {[catch {$self Rekey $path [PassphrasePragma $passphrase] $dek} err opts]} {
            if {![catch {$self Probe $path [PassphrasePragma $passphrase]} r] && $r eq "opens"} {
                catch {::tacky::core::keyring::delete $keys}
            }
            return -options $opts $err
        }
        $self RemoveLockedStand-in
        set Store [tacky_store ${selfns}::store -path $path -rawkey $dek]
        set Dek $dek
        # A store from before the keyring is never split (unlock refuses a
        # data.keys without a call keyring), so the one DEK keys both tiers.
        set DekMain $dek
        # A keyring written just now vouches for its delay.
        set AutolockVerified 1
        return [$self FinishAdoption $passphrase $dek]
    }

    # Finish, or resume, tacky_type's boot. Once CompleteUnlock has run in
    # this process the accounts modules exist and a later unlock (after a
    # `lock`) only has to reconnect what `lock` tore down.
    #
    # The tiers change none of that for an unlock from `locked`, whichever
    # state it lands in: into `call` the boot runs (or the reconnect) as into
    # `unlocked`, and it is tacky_type that builds each client in its call
    # tier while the storage state says `call` -- accounts.db, the account
    # list and the settings, which is all its own setup reads, are open. From
    # `call` into `unlocked` (`from` call) the boot has run, and what is left
    # is tacky_type's PromoteClients: every client rebuilt in full except
    # one with a call in progress, which keeps its session until the call
    # ends (client.tcl).
    method Resume {{from locked}} {
        if {$from eq "call"} {
            $options(-owner) PromoteClients
            return
        }
        if {$Booted} {
            $options(-owner) connect
            return
        }
        if {[$self status] eq "pending-decrypt"} return
        set Booted 1
        $options(-owner) CompleteUnlock
    }

    # Drop the DEK and close the store: every account disconnected first,
    # then the connections closed and the key gone, status locked, and the
    # client told why so it can show the PIN pad rather than the passphrase
    # dialog. Refused on a plaintext store, which has nothing to lock with.
    # From `call` as from `unlocked`: the call-tier clients go the same way,
    # and both DEKs (CloseStore).
    tackymethod lock {args} {
        $self Lock manual
        return
    }

    method Lock {reason} {
        if {$State eq "plaintext"} {
            error "storage is plaintext"
        }
        if {$State eq "locked"} {
            error "storage is already locked"
        }
        $self CancelCloseMain
        $options(-owner) DisconnectAllAccounts
        $self CloseStore
        $self InstallLockedStand-in
        set State locked
        set LockedBy $reason
        $options(-owner) emit storage <Locked> -reason $reason
    }

    # Close the main tier again, leaving the call tier open: `unlocked` to
    # `call` on a split store (the messages' key is dropped whenever the
    # messages' key is dropped whenever the device locks and asked for
    # again at the next show). The reverse of an unlock with -mainKey from
    # `call`, which is how the host opens it again.
    #
    # Every client goes first, its handled stanzas committed and acked
    # (tacky_type DemoteClients); then DekMain is dropped, the state is
    # `call`, `<Locked> -reason main` is emitted and every enabled account
    # is built again in its call tier and connected, so a call still rings
    # and what else comes is sealed for the next full client
    # (modules/callinbox.tcl) rather than read. As with `lock`, the bytes
    # Tcl held are released, not zeroed; SQLCipher wipes its own copy as
    # each per-account connection closes.
    #
    # Not while a call is up, ringing ones included, or a file is on its
    # way (tacky_type MainTierBusy): the reply then says which
    # (`pending` call or transfer, `closed` 0) and the close happens by
    # itself once nothing is in the way, looked at again every
    # CLOSE_MAIN_RETRY_MS while the store stays unlocked. `-cancel 1`
    # drops a close that waits, as any unlock, `lock` and `destroy` do. From
    # `call` it is done already. Refused on a store that is not split,
    # which has no tier to keep, and on one that is not unlocked.
    tackymethod close_main {args} {
        if {[dict exists $args -cancel] && [string is true -strict [dict get $args -cancel]]} {
            $self CancelCloseMain
            return [dict create closed [expr {$State eq "call"}] pending ""]
        }
        if {$State eq "call"} {
            $self CancelCloseMain
            return [dict create closed 1 pending ""]
        }
        if {$State ne "unlocked"} {
            error "storage is not unlocked"
        }
        if {![$self IsSplit]} {
            error "storage is not split"
        }
        return [$self TryCloseMain]
    }

    method TryCloseMain {} {
        set busy [$options(-owner) MainTierBusy]
        if {$busy ne ""} {
            if {$CloseMainTimer eq ""} {
                set CloseMainTimer [tacky::clock after $CLOSE_MAIN_RETRY_MS [mymethod CloseMainCheck]]
            }
            return [dict create closed 0 pending $busy]
        }
        $self CancelCloseMain
        $self CloseMain
        return [dict create closed 1 pending ""]
    }

    method CloseMainCheck {} {
        set CloseMainTimer ""
        if {$State ne "unlocked" || ![$self IsSplit]} return
        if {[catch {$self TryCloseMain} err]} {
            jlog error "storage: the main tier was not closed: $err"
        }
    }

    method CancelCloseMain {} {
        if {$CloseMainTimer ne ""} {
            tacky::clock after cancel $CloseMainTimer
            set CloseMainTimer ""
        }
    }

    # Whether a close waits on a call or a transfer (the tests).
    method closeMainPending {} {
        expr {$CloseMainTimer ne ""}
    }

    method CloseMain {} {
        $options(-owner) DemoteClients
        set DekMain ""
        set State call
        set LockedBy ""
        $options(-owner) emit storage <Locked> -reason main
        $options(-owner) connect
    }

    # Destroy the store: the installation-wide database, every per-account
    # one, the keyring that opened them and any staged migration. This is
    # what a client calls when the PIN has been guessed at too many times
    # (the Qt client's docs/storage-lock.md, kept by the hosts since).
    #
    # The whole store goes, not merely the `pin` slot. Dropping that alone
    # would leave the data reachable through the passphrase or the device
    # key, which is no use at all when the threat is someone holding the
    # device.
    #
    # Allowed while locked -- being unable to unlock is the reason it gets
    # called -- and that is why the per-account files are swept from the data
    # directory by name: `account_list` needs a store that opens, and this
    # one does not. The keyring goes first: if the run dies between the two,
    # what is left is an encrypted file no key opens, which is the outcome
    # asked for; the other order could leave a keyring beside a missing
    # database and a confusing "wrong key" at the next launch. Files already
    # gone are not an error, so a crash midway is recovered by calling it
    # again.
    #
    # A split store's main keyring goes first of all, before the call
    # keyring: it is the one that opens the archives, which are what this
    # exists to put out of reach, so a run cut short after it leaves
    # per-account stores nothing on the device opens any more, whatever
    # else is left.
    #
    # snit keeps `destroy` for its own instance method, as it keeps `info`,
    # so the wire name is routed to this one from tacky/xmpp/client/client.tcl.
    tackymethod DestroyStore {args} {
        if {$State eq "plaintext"} {
            error "storage is plaintext"
        }
        $self CancelCloseMain
        $options(-owner) DisconnectAllAccounts
        $self CloseStore
        if {$options(-config-dir) ne ""} {
            file delete -force -- [$self MainKeyringPath]
        }
        file delete -force -- [$self KeyringPath]
        foreach suffix {"" -wal -shm -journal} {
            file delete -force -- $options(-store-path)$suffix
        }
        foreach f [glob -nocomplain -directory $options(-data-dir) *.aps] {
            foreach suffix {"" -wal -shm -journal} {
                catch {file delete -- $f$suffix}
            }
        }
        # Staged copies are stores too: a migration's (plaintext ones, when
        # it was a decrypt that failed or was cut short) and a restore's.
        foreach stage {.storage-migrate .aimbak-import} {
            catch {file delete -force -- [file join $options(-config-dir) $stage]}
        }
        $self MarkerDelete
        set LockedBy ""
        set FoundPlaintext {}
        # Reopen at the same path so the backend is usable again rather than
        # needing a restart: what the client finds is a fresh, empty store.
        set State [$self OpenStore]
        $options(-owner) emit storage <Destroyed>
        return
    }

    # -- the slots ----------------------------------------------------------

    method RequireUnlocked {} {
        if {$State ne "unlocked"} {
            error "storage is not unlocked"
        }
    }

    # Add or replace the `pin` slot. Unlocked only; the DEK has to be in
    # hand to wrap it. A store whose only slot is `pin` has no escrow --
    # forgetting the PIN loses the data, exactly as with a passphrase -- and
    # the client says so when the PIN is set.
    #
    # On a split store the PIN goes into both keyrings: the call keyring's
    # slot bound to -deviceKey (K1) as before, data.keys' bound to
    # -mainDeviceKey (K2), the key only the person's presence releases, so
    # the PIN opens the archives only together with the person. Without
    # -mainDeviceKey it is refused there: the main slot would be the PIN
    # alone, replacing the bound one, and a copy of data.keys would open to
    # a million offline guesses with neither K2 nor the person, which is
    # what the split is for (HealMainSlots never adds such a slot
    # either). A store not split takes it.
    tackymethod set_pin {args} {
        $self RequireUnlocked
        set pin [dict get $args -pin]
        if {$pin eq ""} { error "pin must not be empty" }
        # -deviceKey makes this a two-factor slot: the PIN as typed, plus 32
        # bytes the host keeps somewhere that will not hand them over (the
        # Android Keystore, a TPM). Without it the slot is a million offline
        # guesses to anyone who copies the keyring, and the ten-attempt wipe
        # cannot reach them.
        set device ""
        if {[dict exists $args -deviceKey]} {
            set device [dict get $args -deviceKey]
            if {[string length $device] != 32} {
                error "deviceKey must be exactly 32 bytes"
            }
        }
        set mainDevice ""
        if {[dict exists $args -mainDeviceKey]} {
            set mainDevice [dict get $args -mainDeviceKey]
            if {[string length $mainDevice] != 32} {
                error "mainDeviceKey must be exactly 32 bytes"
            }
        }
        set split [$self IsSplit]
        if {$split && $mainDevice eq ""} {
            error "a split store needs -mainDeviceKey for its main PIN slot"
        }
        if {$split && [$self IsCallKey $mainDevice $device]} {
            error "mainDeviceKey must not be the key that opens the call tier"
        }
        ::tacky::core::keyring::set_slot [$self KeyringPath] [SecretDict pin $pin $device] $Dek
        if {$split} {
            ::tacky::core::keyring::set_slot [$self MainKeyringPath] \
                [SecretDict pin $pin $mainDevice] $DekMain
            $self SyncMainAutolock
        }
        return
    }

    # Remove the `pin` slot. Refused if it is the only slot.
    tackymethod clear_pin {args} {
        $self RequireUnlocked
        $self ClearSlot pin
        return
    }

    # Add or replace the `device` slot: -key is 32 raw bytes the host keeps.
    # A split store has a device slot in each keyring and takes both keys in
    # one request, -key (K1) for the call keyring and -mainKey (K2) for
    # data.keys; -key alone is refused there before anything is written,
    # since K1 in data.keys would hand the archives to a key that needs
    # nobody present.
    tackymethod set_device_key {args} {
        $self RequireUnlocked
        lassign [$self SecretArg $args {key}] kind key _device mainKey
        set split [$self IsSplit]
        if {$split && $mainKey eq ""} {
            error "a split store needs -mainKey for its main device slot"
        }
        if {$split && [$self IsCallKey $mainKey $key]} {
            error "mainKey must not be the key that opens the call tier"
        }
        ::tacky::core::keyring::set_slot [$self KeyringPath] [SecretDict key $key] $Dek
        if {$split} {
            ::tacky::core::keyring::set_slot [$self MainKeyringPath] [SecretDict key $mainKey] $DekMain
            $self SyncMainAutolock
        }
        return
    }

    tackymethod clear_device_key {args} {
        $self RequireUnlocked
        $self ClearSlot device
        return
    }

    # Remove a slot; the keyring refuses the last one in its own words. With
    # the DEK, so a delay vouched for stays so when removing the pin slot
    # changes the default (900 s with a pin, never without).
    #
    # On a split store from every keyring that has it, each with its own
    # DEK, and "storage has no ... slot" only when neither has. A keyring
    # for which it is the last slot is cleared first: it refuses, and then
    # nothing has changed in the other either.
    method ClearSlot {slot} {
        set files {}
        set slots [dict get [$self KeyringInfo] slots]
        if {$slot in $slots} {
            lappend files [list [$self KeyringPath] $Dek [llength $slots]]
        }
        set split [$self IsSplit]
        if {$split} {
            set slots [dict get [$self MainKeyringInfo] slots]
            if {$slot in $slots} {
                lappend files [list [$self MainKeyringPath] $DekMain [llength $slots]]
            }
        }
        if {![llength $files]} {
            error "storage has no $slot slot"
        }
        foreach f [lsort -integer -index 2 $files] {
            lassign $f path dek
            ::tacky::core::keyring::clear_slot $path $slot $dek
        }
        if {$split} { $self SyncMainAutolock }
    }

    # data.keys' delay kept the call keyring's. Only set_autolock sets a
    # delay, and it writes both; but the delay in effect also follows the
    # pin slot until one is chosen (900 s with a pin, never without), and
    # the two files need not have the same slots -- a desktop's data.keys
    # has none for a PIN -- so a slot added or removed can move one file's
    # delay and not the other's, which `storage info` would rightly read as
    # a policy nobody vouches for. After every slot change the call
    # keyring's delay in effect -- the one the store followed before it was
    # split -- is written to data.keys, vouched with DekMain only when the
    # call keyring's is vouched for (a delay edited by hand is copied as
    # unvouched, never laundered).
    method SyncMainAutolock {} {
        if {$DekMain eq "" || ![$self IsSplit]} return
        set want [dict get [$self KeyringInfo] autolock]
        if {[dict get [$self MainKeyringInfo] autolock] == $want} return
        if {$AutolockVerified} {
            ::tacky::core::keyring::set_autolock [$self MainKeyringPath] $want $DekMain
            set AutolockVerifiedMain 1
        } else {
            ::tacky::core::keyring::set_autolock [$self MainKeyringPath] $want
        }
    }

    # -- the autolock delay ------------------------------------------------

    # Store the host's inactivity delay in seconds; 0 = never. libtacky runs
    # no timer: the host reads the delay (`storage info`) and locks with
    # `lock`. Persisted in the keyring, so it is readable while locked and
    # settable then too. Set while unlocked it is vouched for with the DEK;
    # set while locked it is not, and the next unlock finds it unvouched
    # (see the header).
    #
    # A split store's two keyrings both get it, each vouched for with its
    # own DEK where that is in hand: both while unlocked, the call keyring's
    # alone in `call` (data.keys' then reads as unvouched at its next
    # unwrap, as a delay set while locked does), neither while locked.
    tackymethod set_autolock {args} {
        set seconds [dict get $args -seconds]
        if {![string is integer -strict $seconds] || $seconds < 0} {
            error "seconds must be a non-negative integer"
        }
        if {$State eq "plaintext"} {
            error "storage is plaintext"
        }
        if {![$self HasKeyring]} {
            error "storage has no keyring yet; unlock it first"
        }
        if {$State in {call unlocked} && $Dek ne ""} {
            ::tacky::core::keyring::set_autolock [$self KeyringPath] $seconds $Dek
            set AutolockVerified 1
        } else {
            ::tacky::core::keyring::set_autolock [$self KeyringPath] $seconds
        }
        if {[$self IsSplit]} {
            if {$State eq "unlocked" && $DekMain ne ""} {
                ::tacky::core::keyring::set_autolock [$self MainKeyringPath] $seconds $DekMain
                set AutolockVerifiedMain 1
            } else {
                ::tacky::core::keyring::set_autolock [$self MainKeyringPath] $seconds
            }
        }
        return
    }

    # -- the backup file ---------------------------------------------------------

    # Write the whole install to -path as a XEP-0227 document (backup.tcl):
    # `-format sealed` (default) under -passphrase, or `-format plain` with
    # no passphrase at all; `-passwords 0` leaves the accounts' passwords out
    # of the document. The live files are read through a second connection
    # each; the sqlite3 package has committed every write before it
    # returned, so a second connection sees everything. Needs a readable
    # store: a locked one has no key to read the files with. A plaintext
    # store may be backed up, and a sealed file is encrypted all the same;
    # that is much of the point.
    #
    # A split store is read with both its keys, accounts.db with the call
    # tier's and every per-account file with the main tier's, into the one
    # document it always was -- so `import` restores it as any other, onto
    # one DEK, and the host splits the new install as it would any store
    # not yet split. In `call` there is no key for the per-account files,
    # and a backup without its archives is no backup: refused.
    tackymethod export {args} {
        if {$options(-config-dir) eq ""} {
            error "a transient session has nothing to back up"
        }
        if {$State eq "locked"} {
            error "storage is locked"
        }
        if {$State eq "call"} {
            error "storage is in call state; a main-tier secret is required"
        }
        set path [dict get $args -path]
        set format [dict getdef $args -format sealed]
        if {$format ni {sealed plain}} { error "format must be sealed or plain" }
        set passphrase [dict getdef $args -passphrase ""]
        if {$format eq "sealed" && $passphrase eq ""} { error "passphrase must not be empty" }
        set passwords [dict getdef $args -passwords 1]
        set files [dict create accounts.db [file join $options(-config-dir) accounts.db]]
        foreach row [$Store account_list] {
            set jid [dict get $row jid]
            set f [$self AccountStorePath $jid]
            if {[file exists $f]} { dict set files $jid.aps $f }
        }
        set r [tacky_backup export $path $passphrase $files -format $format -passwords $passwords \
            -generator "libtacky/[package present tacky::xmpp::client]" \
            -rawkey [$self rawkey] -accounts-rawkey [$self callkey]]
        $options(-owner) emit storage <Exported> -path $path -format $format \
            -bytes [dict get $r bytes] -entries [llength [dict get $r entries]] \
            -accounts [dict get $r accounts]
        return $r
    }

    # What a backup says about itself before its passphrase is asked for:
    # {version N created <unix> entries N encrypted 0|1 format F}, `format`
    # being pie-sealed or pie (a plain document, which needs no passphrase
    # to restore). Any state: it reads the file, not the store.
    tackymethod inspect_backup {args} {
        tacky_backup inspect [dict get $args -path]
    }

    # Restore a backup -- sealed or plain -- onto this install, which has to
    # be fresh: plaintext, no accounts, no per-account file -- the state the
    # welcome screen is shown in. The store's own handle is closed first (a
    # rename under an open connection leaves it on the old inode, as
    # ReopenDb explains), the restore runs, and the swapped-in store is
    # opened with -passphrase, which opens a sealed file and becomes the
    # store's `passphrase` slot either way (a plain document has none of its
    # own, so for it -passphrase is simply the new install's); -pin adds a
    # `pin` slot beside it. A wrong passphrase, a damaged file or a target
    # that is not fresh after all leaves everything as it was and the module
    # reopens the store it had. On success the boot a plaintext store
    # completed at construction carries on as after `unlock`, and <Imported>
    # tells the client to reload its account list.
    #
    # The enabled accounts connect with that. -enable 0 (since 1.5.0)
    # restores every account disabled instead, for a host that has something
    # to settle first (a proxy the backup does not name): `account enable`
    # is what dials then. The reply's `enabled` names the accounts the
    # backup had enabled, either way.
    tackymethod import {args} {
        set enable [dict getdef $args -enable 1]
        if {![string is boolean -strict $enable]} {
            error "-enable must be a boolean, got \"$enable\""
        }
        if {$options(-config-dir) eq ""} {
            error "a transient session has nowhere to restore to"
        }
        if {$State ne "plaintext"} {
            error "storage is not plaintext"
        }
        if {[$self MarkerRead] ne ""} {
            error "a storage migration is already pending"
        }
        if {[llength [$Store account_list]]} {
            error "storage already has accounts"
        }
        if {[llength [glob -nocomplain -directory $options(-data-dir) *.aps]]} {
            error "storage already has account files"
        }
        set path [dict get $args -path]
        set passphrase [dict get $args -passphrase]
        if {$passphrase eq ""} { error "passphrase must not be empty" }
        set slots [list [SecretDict passphrase $passphrase]]
        if {[dict exists $args -pin]} {
            if {[dict get $args -pin] eq ""} { error "pin must not be empty" }
            lappend slots [SecretDict pin [dict get $args -pin]]
        }
        $options(-owner) DisconnectAllAccounts
        $self CloseStore
        $self DropOrphanMainKeyring
        # Until 1.3.0 export sealed a backup under the number a passphrase
        # that reads as one is to expr's ?: (0123 as 123): such a backup
        # opens under that form when the text typed does not open it.
        set tries [list $passphrase]
        if {[ExprForm $passphrase] ne $passphrase} { lappend tries [ExprForm $passphrase] }
        foreach archivePass $tries {
            set failed [catch {
                $self Unwrapping passphrase {
                    set r [tacky_backup import $path $archivePass \
                        [file join $options(-config-dir) accounts.db] \
                        $options(-data-dir) $slots $enable]
                }
            } err opts]
            if {!$failed || $err ne [IncorrectMessage passphrase]} break
        }
        if {$failed} {
            $self OpenStore
            return -options $opts $err
        }
        # The restored store has a keyring, so it comes up locked, and the
        # passphrase that opened the backup is its first slot.
        set dek [$self Unwrap passphrase $passphrase ""]
        $self OpenWithDek $dek passphrase $passphrase
        set State unlocked
        set LockedBy ""
        set FoundPlaintext {}
        $self Resume
        $options(-owner) emit storage <Imported> -accounts [dict get $r accounts]
        return $r
    }

    # A data.keys beside a plaintext store that OpenStore could not call
    # stale: accounts.db and its keyring both gone, the main keyring left,
    # and a fresh accounts.db since. It keys per-account stores no account
    # list names any more, and left in place it would make the store about
    # to be encrypted, or restored, read as split under a key of somebody
    # else's; so it goes before either writes a keyring of its own. Only
    # from a plaintext store, none of whose files it can be keying.
    method DropOrphanMainKeyring {} {
        if {$State eq "plaintext" && [$self HasMainKeyring]} {
            ::tacky::core::keyring::delete [$self MainKeyringPath]
        }
    }

    # -- the staged migrations -------------------------------------------------

    method RequestMigration {direction requiredState} {
        if {$options(-config-dir) eq ""} {
            error "local storage encryption requires persistent storage"
        }
        if {$State ne $requiredState} {
            error "storage is not $requiredState"
        }
        if {[$self MarkerRead] ne ""} {
            error "a storage migration is already pending"
        }
        $self MarkerWrite $direction
    }

    tackymethod request_encrypt {args} {
        $self RequestMigration encrypt plaintext
        return
    }

    tackymethod request_decrypt {args} {
        $self RequestMigration decrypt unlocked
        return
    }

    # A resolved gate is a normal boot: run the CompleteUnlock the constructor
    # or unlock deferred. Not while locked - unlock completes the boot itself.
    tackymethod cancel_pending {args} {
        if {[$self MarkerRead] eq ""} {
            error "nothing is pending"
        }
        $self MarkerDelete
        if {$State ne "locked"} {
            set Booted 1
            $options(-owner) CompleteUnlock
        }
        return
    }

    # The live accounts.db connection (installed once, at tacky_type
    # construction) still points at the pre-migration file - a rename over
    # its path doesn't affect an already-open handle, it just orphans the
    # old inode. Since the whole point of the gate is to reach normal boot
    # in this same process (no restart), the connection has to actually be
    # closed and reopened against the freshly swapped-in file before
    # CompleteUnlock can safely run against it. After an encrypt the fresh
    # file has a keyring, so it comes up locked and the secret just entered
    # opens it. After a split accounts.db is the file it was, under the
    # DEK it was under, and `secretKind` is `dek`: `secret` is that DEK.
    method ReopenDb {secretKind secret} {
        if {[catch {$self OpenStore} state]} {
            error "storage migration left accounts.db unreadable"
        }
        if {$state eq "locked"} {
            if {[catch {
                if {$secretKind eq "dek"} {
                    set dek $secret
                } else {
                    set dek [$self Unwrap $secretKind $secret ""]
                }
                $self OpenWithDek $dek $secretKind $secret
            }]} {
                error "storage migration left accounts.db unreadable"
            }
        }
    }

    # Runs the migration and lands storage in its new resting state, in
    # this same process: reopens accounts.db against the freshly-swapped
    # file, updates State, clears the pending marker, and finishes the boot
    # or reconnects - no restart needed. `plan` is what a split stages
    # (Stage); Migrate's result is returned.
    # The accounts' streams stay up meanwhile (PauseClients): Resume's
    # clients take them, and after a failure they are closed.
    method FinishMigration {args} {
        try {
            return [$self SwapStores {*}$args]
        } finally {
            $options(-owner) DropHandovers
        }
    }

    method SwapStores {direction secretKind secret newState {plan {}}} {
        # Before anything is touched: the store is closed after a swap that
        # failed part-way, and a leftover manifest is not ours to restage.
        $self RefuseUnfinishedSwap
        $options(-owner) PauseClients
        if {$direction eq "decrypt"} {
            # The mark goes down before the swap, so a crash between the
            # swap and the keyrings' deletion below is told, at the next
            # start, from a plaintext file somebody else put beside them.
            $self DecryptedMarkWrite
        }
        if {[catch {$self Migrate $direction $secretKind $secret $plan} staged opts]} {
            # A staging that failed left the live files as they were; a swap
            # that failed part-way is finished at the next start, which
            # needs the mark.
            if {![file exists [file join $options(-config-dir) .storage-migrate manifest]]} {
                $self DecryptedMarkDelete
            }
            return -options $opts $staged
        }
        if {$direction eq "decrypt"} {
            # The plaintext files are live; the keyrings that opened the
            # encrypted ones are the last thing to go, the main one first
            # (DestroyStore's order). A crash before these lines is caught
            # by the store, which drops a keyring found beside a file that
            # opens with no key while the mark is down.
            if {$options(-config-dir) ne ""} {
                file delete -force -- [$self MainKeyringPath]
            }
            file delete -force -- [$self KeyringPath]
        }
        $self ReopenDb $secretKind $secret
        if {$direction eq "split"} {
            # The data.keys just swapped in was written by this process, so
            # its delay is vouched for exactly as far as the call keyring's
            # it was copied from (Stage).
            set DekMain [dict get $staged dekMain]
            set AutolockVerifiedMain $AutolockVerified
        }
        set State $newState
        set LockedBy ""
        $self MarkerDelete
        $self Resume
        return $staged
    }

    # Turn encryption on, with exactly one of -passphrase, -pin or -key as
    # the first slot. A store encrypted with a PIN only can be unlocked with
    # nothing else. -key (32 bytes, base64 on the wire) makes the `device`
    # slot the first and only one: a store the host opens with a key it
    # keeps in the platform's key store (Android Keystore, Keychain, an OS
    # keyring), with no passphrase at all. Losing that key loses the data,
    # as forgetting a lone passphrase does; a second way in is a slot the
    # host adds once the store is open (set_pin).
    #
    # The store it makes is one tier, as ever; a host that wants two runs
    # `split` next, with the secrets it has just chosen.
    tackymethod encrypt {args} {
        if {$State ne "plaintext"} {
            error "storage is not plaintext"
        }
        # No -deviceKey here: turning encryption on writes the first slot
        # through the migration, and binding a pin to the device is a second
        # step (`set_pin -deviceKey`) rather than a fourth argument threaded
        # through the staged copy.
        if {[dict exists $args -deviceKey]} {
            error "-deviceKey is not accepted by encrypt; encrypt with -key for a device slot, or add a bound pin with set_pin -deviceKey"
        }
        lassign [$self SecretArg $args {passphrase pin key}] kind secret
        $self DropOrphanMainKeyring
        $self FinishMigration encrypt $kind $secret unlocked
        set FoundPlaintext {}
        $options(-owner) emit storage <Unlocked> -tier main
        return
    }

    # Turn encryption off. A split store's per-account files are staged
    # from the main tier's DEK and accounts.db from the call tier's, and
    # both keyrings go once the plaintext files are live.
    tackymethod decrypt {args} {
        if {$State ne "unlocked"} {
            error "storage is not unlocked"
        }
        $self FinishMigration decrypt "" "" plaintext
        return
    }

    # Split an unlocked store into its two tiers (the header): data.keys is
    # written with the slots the secrets given allow, every per-account
    # store is re-encrypted under the DekMain it draws, and accounts.db and
    # its keyring are left as they are. Since 1.0.4.
    #
    #   -passphrase P        data.keys' passphrase slot; P must open the
    #                        call keyring's (it is the same passphrase)
    #   -pin N               data.keys' pin slot, bound to -mainDeviceKey,
    #                        which it needs (an unbound main PIN slot opens
    #                        the archives to six digits alone; since 1.1.5);
    #                        N must open the call keyring's pin slot, with
    #                        -deviceKey (K1) when that is bound
    #   -mainKey K2          data.keys' device slot
    #
    # At least one main slot, or nothing would open the archives. Every
    # call-tier secret is checked against accounts.db.keys before anything
    # is written, so a mistyped PIN or passphrase never becomes the main
    # tier's and a wrong one costs nothing; slots the request leaves out
    # are added by a later unlock that carries their secrets (HealMainSlots)
    # or, for the passphrase, `set_passphrase`. -deviceKey and
    # -mainDeviceKey without -pin are ignored, as unlock ignores the main
    # arguments on a store not split: a host may send what it holds.
    #
    # The re-encryption is a staged migration (Stage), so it is crash-safe
    # the way encrypt and decrypt are, and like them it destroys every
    # client for the swap and reconnects after (MAM catches up).
    tackymethod split {args} {
        if {$options(-config-dir) eq ""} {
            error "local storage encryption requires persistent storage"
        }
        if {$State ne "unlocked"} {
            error "storage is not unlocked"
        }
        if {[$self IsSplit]} {
            error "storage is already split"
        }
        if {[$self MarkerRead] ne ""} {
            error "a storage migration is already pending"
        }
        $self RefuseUnfinishedSwap
        # An adoption not finished has per-account stores under the
        # passphrase still; only a passphrase unlock finishes it, and a
        # split would leave them under neither DEK.
        if {[dict get [$self KeyringInfo] pending_rekey]} {
            error "storage is still being re-keyed; unlock it with the passphrase first"
        }
        foreach name {passphrase pin} {
            set $name [dict getdef $args -$name ""]
            if {[dict exists $args -$name] && [set $name] eq ""} {
                error "$name must not be empty"
            }
        }
        foreach name {deviceKey mainKey mainDeviceKey} {
            set $name ""
            if {[dict exists $args -$name]} {
                set $name [dict get $args -$name]
                if {[string length [set $name]] != 32} {
                    error "$name must be exactly 32 bytes"
                }
            }
        }
        set slots {}
        if {$passphrase ne ""} { lappend slots [SecretDict passphrase $passphrase] }
        if {$pin ne ""} { lappend slots [SecretDict pin $pin $mainDeviceKey] }
        if {$mainKey ne ""} { lappend slots [SecretDict key $mainKey] }
        if {![llength $slots]} {
            error "split needs at least one of -passphrase, -pin or -mainKey"
        }
        foreach {kind secret device} [list passphrase $passphrase "" pin $pin $deviceKey] {
            if {$secret eq ""} continue
            if {[$self Unwrap $kind $secret $device] ne $Dek} {
                error "the keyring's key does not open this database; the keyring is not this store's"
            }
        }
        # K1 in place of K2 -- a host that handed over the wrong key -- would
        # split the store into two tiers one ungated key opens: refused, as
        # the cheap check it is (IsCallKey), for -mainKey and for the
        # -mainDeviceKey the main PIN slot is bound to alike.
        if {[$self IsCallKey $mainKey $deviceKey]} {
            error "mainKey must not be the key that opens the call tier"
        }
        if {$pin ne "" && [$self IsCallKey $mainDeviceKey $deviceKey]} {
            error "mainDeviceKey must not be the key that opens the call tier"
        }
        if {$pin ne "" && $mainDeviceKey eq ""} {
            error "a split needs -mainDeviceKey for the main PIN slot"
        }
        set dek $Dek
        $self FinishMigration split dek $dek unlocked [dict create slots $slots]
        $options(-owner) emit storage <Split>
        return
    }

    # Add data.keys' passphrase slot to a split store whose passphrase opens
    # the call tier but not yet the main one -- a desktop that split with its
    # device key while the person was not there to type the recovery phrase.
    # The passphrase is the call keyring's, checked against it, so this
    # fills in the escrow and can never set a passphrase of its own. Since
    # 1.0.4.
    tackymethod set_passphrase {args} {
        $self RequireUnlocked
        if {![$self IsSplit]} {
            error "storage is not split"
        }
        set passphrase [dict get $args -passphrase]
        if {$passphrase eq ""} { error "passphrase must not be empty" }
        if {[$self Unwrap passphrase $passphrase ""] ne $Dek} {
            error [IncorrectMessage passphrase]
        }
        ::tacky::core::keyring::set_slot [$self MainKeyringPath] \
            [SecretDict passphrase $passphrase] $DekMain
        return
    }

    # Whether a secret opens the open store, asked again before something
    # serious: exactly one of -passphrase, -pin (with -deviceKey where the
    # slot is bound to it) or -key. Answers "", or fails in unlock's own words
    # ("incorrect pin", "storage has no pin slot"), so that a host which
    # counts wrong PINs over unlock counts these with them: the limit is the
    # host's, for unlock as for this, and the keyring keeps no count. Changes
    # nothing: the keyring is only read (no record an unwrap makes), and
    # AutolockVerified stays the last unlock's. One derivation, no more than
    # an unlock blocks for. Since 1.5.0.
    #
    # On a split store the passphrase and the PIN are checked where unlock
    # checks them first, against accounts.db.keys; the key is data.keys', the
    # one only the person's presence releases (unlock's -mainKey): the call
    # tier's opens no messages and needs nobody present, so it proves
    # nothing here and is refused.
    tackymethod verify {args} {
        $self RequireUnlocked
        lassign [$self SecretArg $args {passphrase pin key}] kind secret device
        set main [expr {$kind eq "key" && [$self IsSplit]}]
        set slots [dict get [if {$main} {$self MainKeyringInfo} else {$self KeyringInfo}] slots]
        if {[SlotOf $kind] ni $slots} {
            error "storage has no $kind slot"
        }
        $self Unwrapping $kind {
            ::tacky::core::keyring::check \
                [if {$main} {$self MainKeyringPath} else {$self KeyringPath}] \
                [SecretDict $kind $secret $device] [if {$main} {string cat $DekMain} else {string cat $Dek}]
        }
        return
    }

    # Every store this install has: the installation-wide one plus one per
    # account.
    method MigrateDbFiles {} {
        set files [list [file join $options(-config-dir) accounts.db]]
        foreach row [$Store account_list] {
            lappend files [$self AccountStorePath [dict get $row jid]]
        }
        return $files
    }

    # An account's store file: `<jid>.aps`, or the name it kept this run
    # when its rename at the start failed (MoveStore). An error for a store
    # a failed rename split (StoreSplit): nothing opens, copies or rekeys
    # its main file without its -wal.
    method AccountStorePath {jid} {
        if {[dict exists $StoreSplit $jid]} {
            error "the store of $jid is split by a failed rename ([dict get $StoreSplit $jid] is apart from its main file); restart to finish it"
        }
        if {[dict exists $StoreAt $jid] && [file exists [dict get $StoreAt $jid]]} {
            return [dict get $StoreAt $jid]
        }
        file join $options(-data-dir) $jid.aps
    }

    # Stage an encrypted (or, decrypting, plaintext) copy of one store beside
    # the original. `export_to` never touches the source and refuses to
    # overwrite an existing staged file, so an interrupted migration is always
    # safe to retry from scratch. Encrypting, `dek` is the key the copy gets;
    # decrypting, the key the live file is under. `rekey` (a split) is both:
    # the live file is under `dek` and the copy gets `newDek`.
    method ExportDb {liveFile stagedFile direction dek {newDek ""}} {
        if {$direction in {decrypt rekey}} {
            set src [tacky_store ${selfns}::migratesrc -path $liveFile -rawkey $dek]
        } else {
            set src [tacky_store ${selfns}::migratesrc -path $liveFile]
        }
        try {
            switch -- $direction {
                encrypt { $src export_to $stagedFile -rawkey $dek }
                rekey   { $src export_to $stagedFile -rawkey $newDek }
                default { $src export_to $stagedFile }
            }
        } finally {
            $src destroy
        }
    }

    # The on-disk attachment files whose hash (the file's rootname) is a key
    # in $hashes. An install with no attachments yet has no directory.
    method MigrateAttachFiles {hashes} {
        set dir [file join $options(-data-dir) attachments]
        if {![file isdirectory $dir]} { return {} }
        set out {}
        foreach f [lsort [glob -nocomplain -directory $dir -type f *]] {
            if {[dict exists $hashes [file rootname [file tail $f]]]} {
                lappend out $f
            }
        }
        return $out
    }

    variable StoreSeq 0

    # One account's store, opened with the key it is under right now.
    # Only called with every client destroyed (PauseClients), so this
    # is the file's one open handle. Refused in `call`: the key it is under
    # is not here, and opening it without one would read nothing, or create
    # a plaintext file where none was.
    method OpenAccountStore {jid} {
        if {$State eq "call"} {
            error "storage is in call state; a main-tier secret is required"
        }
        set opts {}
        set key [$self rawkey]
        if {$key ne ""} { lappend opts -rawkey $key }
        tacky_store ${selfns}::acct[incr StoreSeq] \
            -path [$self AccountStorePath $jid] {*}$opts
    }

    # For each account, every OMEMO (aesgcm://) attachment url in its history,
    # keyed by the url's hash: jid -> {hash url ...}. These are the files that
    # are encrypted at rest with their own transit key and so have to be
    # re-keyed along with the databases.
    method OmemoAttachUrlsByAccount {} {
        set out [dict create]
        foreach row [$Store account_list] {
            set jid [dict get $row jid]
            if {![file exists [$self AccountStorePath $jid]]} continue
            set s [$self OpenAccountStore $jid]
            try {
                set acc [$s account_id $jid]
                [$s db] eval {SELECT attachments FROM chat_message
                              WHERE account_id = $acc AND attachments != ''} r {
                    foreach att $r(attachments) {
                        if {![dict exists $att url]} continue
                        set url [dict get $att url]
                        if {![is_aesgcm_url $url]} continue
                        dict set out $jid [attachment_url_hash $url] $url
                    }
                }
            } finally {
                $s destroy
            }
        }
        return $out
    }

    # Every recorded attachment key across accounts: hash -> {iv key}, bytes.
    # The rows are file.tcl's, under module `attachment_key`.
    method OmemoAttachKeys {} {
        set out [dict create]
        foreach row [$Store account_list] {
            set jid [dict get $row jid]
            if {![file exists [$self AccountStorePath $jid]]} continue
            set s [$self OpenAccountStore $jid]
            try {
                set acc [$s account_id $jid]
                foreach {hash bytes} [$s module_prefix $acc attachment_key] {
                    lassign [encoding convertfrom utf-8 $bytes] ivB64 keyB64
                    dict set out $hash \
                        [list [binary decode base64 $ivB64] [binary decode base64 $keyB64]]
                }
            } finally {
                $s destroy
            }
        }
        return $out
    }

    # Seal one attachment file into $staged under its url's own key and iv
    # (XEP-0454's fragment), returned as {iv key}: the file becomes the bytes
    # the share was downloaded as, the key row file.tcl's Seal would record,
    # so every account of the install holding the url agrees on it. A file
    # that already decrypts under them is ciphertext and is not staged
    # (returned as {iv key 0}; {iv key 1} when it was). GCM authenticates the
    # whole file, so it is read and written in one piece. "" for a url with
    # no usable key.
    method SealAttachFile {live staged url} {
        set parsed [aesgcm_parse $url]
        if {$parsed eq ""} { return "" }
        lassign $parsed - iv key
        set fh [open $live rb]
        try { set data [read $fh] } finally { close $fh }
        if {![catch {::tacky::omemo::media_decrypt $key $iv $data}]} {
            return [list $iv $key 0]
        }
        set ct [::tacky::omemo::media_encrypt_with $key $iv $data]
        unset data
        file mkdir [file dirname $staged]
        set fh [open $staged wb]
        try { puts -nonewline $fh $ct } finally { close $fh }
        return [list $iv $key 1]
    }

    # Record freshly drawn attachment keys in a *staged* account store, so
    # they land on disk in the same swap as the files they open.
    method RecordKeys {stagedStore jid dek keys} {
        set s [tacky_store ${selfns}::staged[incr StoreSeq] \
            -path $stagedStore -rawkey $dek]
        try {
            set acc [$s account_id $jid]
            set ops {}
            dict for {hash ivkey} $keys {
                lassign $ivkey iv key
                lappend ops [::tacky::core::storage::op_module_put_text $acc attachment_key $hash \
                    [list [binary encode base64 $iv] [binary encode base64 $key]]]
            }
            $s commit $ops
        } finally {
            $s destroy
        }
    }

    # The migration itself. Every changed file -- each store via export_to,
    # each OMEMO attachment via the media cipher, and (encrypting) the new
    # keyring -- is written to $configDir/.storage-migrate first; nothing
    # live is touched until all of it is staged and the manifest is written.
    # The swap is tacky_storage_resume's, so a crash anywhere before the
    # manifest leaves the live files intact and a crash after it is finished
    # on the next launch.
    #
    # Encrypting, the keyring comes first: it draws the DEK every staged copy
    # is then keyed with, wrapped under the one slot the user chose. The DEK
    # is held here only for the duration of the staging.
    #
    # Splitting (direction `split`, `secret` the call DEK the live stores are
    # under, `plan` {slots {SECRET ...}}), data.keys comes first the same
    # way, drawing DekMain, and the per-account stores are re-encrypted to
    # it; Stage's result {dekMain DEK} is returned from here, and nothing
    # else is.
    method Migrate {direction secretKind secret {plan {}}} {
        set stageDir [file join $options(-config-dir) .storage-migrate]
        $self RefuseUnfinishedSwap
        file delete -force -- $stageDir
        file mkdir $stageDir
        # A staging that fails takes its copies with it: decrypting, they are
        # plaintext copies of every store staged so far, which nothing else
        # would ever delete. Nothing live has been touched yet.
        if {[catch {$self Stage $direction $secretKind $secret $stageDir $plan} staged opts]} {
            file delete -force -- $stageDir
            return -options $opts $staged
        }
        # Nothing may hold a live file open across the swap: Windows refuses
        # a rename over an open file, and elsewhere the handle would stay on
        # the old inode. The clients are gone (PauseClients); this
        # is accounts.db's own handle, which ReopenDb opens again after.
        $self CloseStore
        # A swap that fails part-way (a rename Windows refused) is finished
        # by tacky_storage_resume at the next start, which the manifest
        # check above leaves it to.
        if {[catch {tacky_storage_resume $options(-config-dir)} err]} {
            error "storage migration could not finish ($err); restart to complete it"
        }
        return $staged
    }

    # A manifest is a swap that started and did not finish: some live files
    # are already the new ones and the rest wait in the stage. Staging
    # afresh would delete them; only tacky_storage_resume, run at the next
    # start, can complete it (upstream tacky de21519).
    method RefuseUnfinishedSwap {} {
        if {[file exists [file join $options(-config-dir) .storage-migrate manifest]]} {
            error "a storage migration is unfinished; restart to complete it"
        }
    }

    # Migrate's staging: every changed file into `stageDir`, then the
    # manifest, which is the commit point. Returns {} -- or, splitting,
    # {dekMain DEK}.
    method Stage {direction secretKind secret stageDir {plan {}}} {
        if {$direction eq "split"} {
            return [$self StageSplit $secret $stageDir [dict get $plan slots]]
        }
        set manifest {}

        if {$direction eq "encrypt"} {
            set stagedKeys [file join $stageDir accounts.db.keys]
            set dek [::tacky::core::keyring::new $stagedKeys [SecretDict $secretKind $secret]]
            lappend manifest $stagedKeys [$self KeyringPath]
        } else {
            set dek [$self rawkey]
        }

        # Stores first: the keys the attachments get go into the staged copies.
        # Decrypting a split store, accounts.db is under the call tier's DEK
        # and the per-account stores under the main tier's (rawkey); on one
        # not split the two are the same key.
        set accountsDb [file join $options(-config-dir) accounts.db]
        set stagedStores [dict create]
        foreach live [$self MigrateDbFiles] {
            set staged [file join $stageDir [file tail $live]]
            set key $dek
            if {$direction eq "decrypt" && $live eq $accountsDb} { set key [$self callkey] }
            $self ExportDb $live $staged $direction $key
            lappend manifest $staged $live
            dict set stagedStores $live $staged
        }

        # Encrypting seals the OMEMO files still plaintext on disk, unless
        # they are to be kept decrypted; one with a key row is ciphertext
        # already and is left alone, or it would be sealed twice. Decrypting
        # leaves them all as they are, in the now-plaintext store.
        set keep [expr {[catch {$options(-owner) keepAttachmentsDecrypted} v] ? 0 : $v eq "1"}]
        # Two accounts holding one url hold one file: it is sealed once, under
        # the url's own key, and every account holding it gets that row
        # (`done`), where sealing it per account under a fresh key each time
        # left only the last account's row able to open it.
        if {$direction eq "encrypt" && !$keep} {
            set sealed [$self OmemoAttachKeys]
            set done [dict create]
            dict for {jid hashes} [$self OmemoAttachUrlsByAccount] {
                set newKeys [dict create]
                dict for {hash url} $hashes {
                    if {[dict exists $sealed $hash]} { dict unset hashes $hash }
                }
                foreach live [$self MigrateAttachFiles $hashes] {
                    set hash [file rootname [file tail $live]]
                    if {![dict exists $done $hash]} {
                        set staged [file join $stageDir attachments [file tail $live]]
                        set out [$self SealAttachFile $live $staged [dict get $hashes $hash]]
                        if {$out eq ""} continue
                        lassign $out iv key wrote
                        dict set done $hash [list $iv $key]
                        if {$wrote} { lappend manifest $staged $live }
                    }
                    dict set newKeys $hash [dict get $done $hash]
                }
                if {[dict size $newKeys]} {
                    $self RecordKeys [dict get $stagedStores [$self AccountStorePath $jid]] \
                        $jid $dek $newKeys
                }
            }
        }
        unset dek

        # The commit point. Everything above is retryable from scratch;
        # everything after is finished by tacky_storage_resume, here or on the
        # next launch.
        set fh [open [file join $stageDir manifest] w]
        try { puts $fh $manifest } finally { close $fh }
        return {}
    }

    # A split's staging. data.keys first, at its staged path: it draws
    # DekMain, wrapped under the first of `slots` and then the others, and
    # gets the call keyring's delay in effect, vouched with DekMain only
    # when the call keyring's was at its last unwrap -- a delay somebody
    # edited is copied as the unvouched value it is, never laundered by the
    # copy (SyncMainAutolock keeps them together after). Then every account's
    # store that exists, from `dek` (the call DEK, which they are under
    # today) to DekMain. accounts.db is not staged: it keeps its key, its
    # keyring and its bytes. Nor are the attachments, sealed under their own
    # keys whose rows are in the stores just staged.
    #
    # The manifest names data.keys first, so the swap renames it in before
    # any store; and it is written only once every store is staged, so
    # there is never a data.keys in place beside a store it does not open
    # that a later start will not finish swapping before anything opens it.
    # A crash before the manifest leaves a stage that the next start (or the
    # next split) deletes, and nothing live changed.
    method StageSplit {dek stageDir slots} {
        set stagedKeys [file join $stageDir data.keys]
        set dekMain [::tacky::core::keyring::new $stagedKeys [lindex $slots 0]]
        foreach secret [lrange $slots 1 end] {
            ::tacky::core::keyring::set_slot $stagedKeys $secret $dekMain
        }
        set autolock [dict get [$self KeyringInfo] autolock]
        if {$AutolockVerified} {
            ::tacky::core::keyring::set_autolock $stagedKeys $autolock $dekMain
        } else {
            ::tacky::core::keyring::set_autolock $stagedKeys $autolock
        }
        set manifest [list $stagedKeys [$self MainKeyringPath]]
        foreach row [$Store account_list] {
            set live [$self AccountStorePath [dict get $row jid]]
            if {![file exists $live]} continue
            set staged [file join $stageDir [file tail $live]]
            $self ExportDb $live $staged rekey $dek $dekMain
            lappend manifest $staged $live
        }
        set fh [open [file join $stageDir manifest] w]
        try { puts $fh $manifest } finally { close $fh }
        return [dict create dekMain $dekMain]
    }
}
