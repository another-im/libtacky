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
# built. The wrapping, the Argon2id work factor and the file format are the
# keyring crate's (tacky-keyring, reached as the `tacky::core::keyring` package,
# LOCALSTORE.md §3); the databases are opened and rekeyed through the sqlite3
# package (SQLCipher); this module only decides *when*. Since 2026-09-29 it
# holds the DEK itself while the store is unlocked -- the sqlite3 connection
# cannot hand its key back -- and drops it at `lock`. The key also reaches
# each connection as the hex in its `PRAGMA key` text, which the sqlite3
# package keeps in the connection's statement cache; `lock` closes every
# connection, which finalises those. What neither can do is scrub memory
# Tcl has freed: the variable's and the statement's bytes are released at
# lock, not zeroed.
#
# Locking. `lock` (the client's request, or the inactivity timer below)
# destroys every client - a live session with nowhere to write is worse than
# none; MAM catches up on unlock - then closes the accounts store and drops
# the DEK (SQLCipher zeroises its copy of the key as a connection closes).
# While locked there is no store handle at all: `store` answers "" and every
# module that would write is not installed, as tacky/xmpp/client/client.tcl's constructor gate
# arranges; what the lock screen needs (`lock_info`) is read from the keyring
# file, never from the database.
#
# Inactivity. Every request the client sends resets the timer (tackyd-json's
# dispatcher calls `touch`; the UI calls it too for taps that cause no
# request). The delay is the keyring's `autolock` metadata - readable while
# locked, defaulting to 15 minutes once a `pin` slot exists and never
# otherwise - so it survives a relaunch and can be shown on the lock screen.
# The keyring vouches for it with the DEK (its `policy`): the delay is set
# with the key whenever the store is unlocked, a slot is cleared with it,
# and every unlock says whether the delay in effect is still the one set
# that way. When it is not -- the file edited by hand (to "never", say),
# the pin slot deleted from it, the delay set while locked, or a keyring
# from before the policy -- the store does not obey it as it stands: it
# locks after the stricter of it and 15 minutes until the delay is set
# again while unlocked, and `storage info` says `autolockVerified` false so
# the UI can ask (audit of 2026-10-08, S1).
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
# file from ever having the file rekeyed to its key (review 2026-09-25, M1).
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
# process - DisconnectAllAccounts below should therefore be a no-op there,
# and is load-bearing only for `lock`.

package require tacky::core::keyring
package require sqlite3

snit::type tacky_storage {
    option -owner -default ""
    # Path of the installation-wide store, or "" for an ephemeral one.
    option -store-path -default "" -readonly yes
    option -config-dir -default ""
    option -data-dir -default ""
    option -cache-dir -default ""

    # plaintext | locked | unlocked - never a pending-* value; those are
    # computed on the fly by the status method from this plus the marker
    # file, not stored here.
    variable State "plaintext"
    # The tacky_store over accounts.db while it is open: plaintext or
    # unlocked. "" while locked and after destruction.
    variable Store ""
    # The DEK, as 32 bytes, while the store is unlocked; "" otherwise. The
    # one copy in Tcl: `lock` and `CloseStore` clear it.
    variable Dek ""
    # Why the store is locked: startup (found locked at construction),
    # autolock, manual (the client's `lock`), or "" while not locked.
    variable LockedBy ""
    # The pending `after` id of the inactivity timer, or "".
    variable Timer ""
    # The autolock delay in force, cached so `touch` costs no file read: the
    # keyring's, or the stricter of it and DEFAULT_AUTOLOCK while it is not
    # vouched for (RefreshAutolock).
    variable AutolockSecs 0
    # Whether the last unlock in this process found the keyring's delay
    # vouched for by the key (the keyring's `autolock_verified`); 1 before
    # any unlock and for a keyring this process wrote.
    variable AutolockVerified 1
    # The delay a store whose keyring delay is not vouched for locks after at
    # most: tacky-keyring's DEFAULT_AUTOLOCK_WITH_PIN, 15 minutes.
    typevariable DEFAULT_AUTOLOCK 900
    # Whether tacky_type's CompleteUnlock has run in this process. The
    # constructor gate in tacky/xmpp/client/client.tcl defers it while the store is locked or an
    # encrypt is pending, and it is this module that ends the deferral; any
    # later unlock (after `lock`) reconnects instead. Same condition as
    # tacky/xmpp/client/client.tcl's gate, computed here at construction because it has to be
    # known before tacky/xmpp/client/client.tcl reads status.
    variable Booted 0

    constructor args {
        $self configurelist $args
        $self RenameLegacyStores
        # With no key, the files decide: a plaintext one opens; an encrypted
        # one with a keyring beside it is *locked*; an encrypted one without
        # a keyring (keyed by its passphrase directly, from before the
        # keyring) is locked too, and only `unlock -passphrase` opens it. A
        # wrong key is told from corruption on purpose (Probe), so a locked
        # database is never mistaken for a damaged one and "recovered" by
        # deleting it.
        set State [$self OpenStore]
        if {$State eq "locked"} { set LockedBy startup }
        $self RefreshAutolock
        $self CleanStaleMarker
        set Booted [expr {[$self status] ni {locked pending-encrypt}}]
    }

    destructor {
        $self CancelTimer
        $self CloseStore
    }

    # The per-account files were `<jid>.axst` until the storage crate's
    # rename (another-xmpp-storage -> another-persistent-storage, 2026-09-23);
    # an install from before finds them here under the new name on its first
    # start, sidecars included, so nothing else in this module knows the old
    # one. A file whose `.aps` twin already exists is left alone: that is
    # not a rename but two stores, and choosing one silently is not ours to
    # do.
    method RenameLegacyStores {} {
        if {$options(-data-dir) eq ""} return
        foreach old [glob -nocomplain -directory $options(-data-dir) -type f *.axst] {
            set new [file rootname $old].aps
            if {[file exists $new]} continue
            foreach suffix {-wal -shm -journal} {
                if {[file exists $old$suffix]} {
                    catch {file rename -- $old$suffix $new$suffix}
                }
            }
            file rename -- $old $new
        }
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
    #   key: the keyring is stale -- a decrypt migration that crashed after
    #   swapping the file and before deleting the keyring -- so it goes and
    #   the store is plaintext.
    # - No keyring and an encrypted file: a store keyed by a passphrase
    #   directly, from before the keyring. Locked; `unlock -passphrase`
    #   adopts it.
    method OpenStore {} {
        $self CloseStore
        $self RemoveLockedStand-in
        set path $options(-store-path)
        if {$path eq ""} {
            set Store [tacky_store ${selfns}::store]
            return plaintext
        }
        if {[$self HasKeyring]} {
            if {![HasContent $path]} { return locked }
            switch -- [$self Probe $path] {
                opens { ::tacky::core::keyring::delete [$self KeyringPath] }
                wrong { return locked }
            }
        } elseif {[HasContent $path] && [$self Probe $path] eq "wrong"} {
            return locked
        }
        set Store [tacky_store ${selfns}::store -path $path]
        return plaintext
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
    method FinishAdoption {passphrase dek} {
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
        if {$Store ne ""} { catch {$Store destroy} ; set Store "" }
        set Dek ""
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

    # True once the store is open: either genuinely plaintext, or unlocked.
    method Readable {} {
        expr {$State ne "locked"}
    }

    # The DEK, as bytes, for client.tcl to key each per-account db with;
    # "" for a plaintext store.
    method rawkey {} {
        if {$State ne "unlocked"} { return "" }
        return $Dek
    }

    # The raw plaintext|locked|unlocked state, ignoring any pending-request
    # marker - unlike status, this never lies about whether the db is
    # actually keyed right now. file.tcl's at-rest attachment encryption
    # gate needs exactly this: during a pending-decrypt window the db is
    # still genuinely encrypted, even though status reports pending-decrypt.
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
    # introspection on every instance, so the method is `lock_info` here and
    # tacky_type routes `storage info` to it (see its component declaration).
    tackymethod lock_info {args} {
        set li [$self KeyringInfo]
        # `hardware`: which slots also need the 32 bytes the device holds.
        # The client reads this before prompting: a bound pin slot refuses
        # the PIN on its own, so the device key has to be fetched first.
        # `autolockVerified`: whether the last unlock found the delay set
        # with the key; false means the store locks after the stricter of
        # `autolock` and 15 minutes until the delay is set again unlocked.
        dict create status [$self status] slots [dict get $li slots] \
            hardware [dict get $li hardware] autolock [dict get $li autolock] lockedBy $LockedBy \
            autolockVerified $AutolockVerified
    }

    # The one secret among -passphrase, -pin and -key in $args, as {kind
    # secret device}; `allowed` names the kinds this method takes. -key is
    # 32 raw bytes (base64 on the wire; tackyd-json decodes it).
    method SecretArg {args allowed} {
        set found {}
        foreach kind {passphrase pin key} {
            if {[dict exists $args -$kind]} { lappend found $kind }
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
        return [list $kind $secret $device]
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

    # Unlock with exactly one of -passphrase, -pin or -key. At startup this
    # ends the constructor's deferral of the rest of tacky_type's setup; after
    # a run-time lock it reconnects the accounts `lock` disconnected.
    tackymethod unlock {args} {
        if {$State ne "locked"} {
            error "storage is not locked"
        }
        lassign [$self SecretArg $args {passphrase pin key}] kind secret device
        set failed {}
        if {![$self HasKeyring]} {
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
        set State unlocked
        set LockedBy ""
        $self RefreshAutolock
        $self ArmTimer
        # A pending decrypt means the gate isn't done yet - the caller has
        # to run it before normal boot proceeds, same as pending-encrypt
        # defers CompleteUnlock at construction time.
        $self Resume
        $options(-owner) emit storage <Unlocked>
        if {[llength $failed]} {
            error "storage is unlocked, but re-keying failed for: [join $failed {; }]"
        }
        return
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
        # A keyring written just now vouches for its delay.
        set AutolockVerified 1
        return [$self FinishAdoption $passphrase $dek]
    }

    # Finish, or resume, tacky_type's boot. Once CompleteUnlock has run in
    # this process the accounts modules exist and a later unlock (after a
    # `lock`) only has to reconnect what `lock` tore down.
    method Resume {} {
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
        $self CancelTimer
        $options(-owner) DisconnectAllAccounts
        $self CloseStore
        $self InstallLockedStand-in
        set State locked
        set LockedBy $reason
        $options(-owner) emit storage <Locked> -reason $reason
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
    # snit keeps `destroy` for its own instance method, as it keeps `info`,
    # so the wire name is routed to this one from tacky/xmpp/client/client.tcl.
    tackymethod destroy_store {args} {
        if {$State eq "plaintext"} {
            error "storage is plaintext"
        }
        $self CancelTimer
        $options(-owner) DisconnectAllAccounts
        $self CloseStore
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
        ::tacky::core::keyring::set_slot [$self KeyringPath] [SecretDict pin $pin $device] $Dek
        $self RefreshAutolock
        $self ArmTimer
        return
    }

    # Remove the `pin` slot. Refused if it is the only slot.
    tackymethod clear_pin {args} {
        $self RequireUnlocked
        $self ClearSlot pin
        return
    }

    # Add or replace the `device` slot: -key is 32 raw bytes the host keeps.
    tackymethod set_device_key {args} {
        $self RequireUnlocked
        lassign [$self SecretArg $args {key}] kind key _device
        ::tacky::core::keyring::set_slot [$self KeyringPath] [SecretDict key $key] $Dek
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
    method ClearSlot {slot} {
        if {$slot ni [dict get [$self KeyringInfo] slots]} {
            error "storage has no $slot slot"
        }
        ::tacky::core::keyring::clear_slot [$self KeyringPath] $slot $Dek
        $self RefreshAutolock
        $self ArmTimer
    }

    # -- the inactivity timer ------------------------------------------------

    # Set the inactivity delay in seconds; 0 = never. Persisted in the
    # keyring, so it is readable while locked and settable then too. Set
    # while unlocked it is vouched for with the DEK; set while locked it is
    # not, and the next unlock finds it unvouched (see the header).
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
        if {$State eq "unlocked" && $Dek ne ""} {
            ::tacky::core::keyring::set_autolock [$self KeyringPath] $seconds $Dek
            set AutolockVerified 1
        } else {
            ::tacky::core::keyring::set_autolock [$self KeyringPath] $seconds
        }
        $self RefreshAutolock
        $self ArmTimer
        return
    }

    # The UI reports user activity that caused no request. Every request
    # counts too: tacky::core::wire's dispatcher calls this before routing one.
    tackymethod touch {args} {
        $self ArmTimer
        return
    }

    # The delay in force: the keyring's while it is vouched for, else the
    # stricter of it and DEFAULT_AUTOLOCK (0 being "never", the loosest).
    method RefreshAutolock {} {
        set secs [dict get [$self KeyringInfo] autolock]
        if {!$AutolockVerified && [$self HasKeyring] && ($secs == 0 || $secs > $DEFAULT_AUTOLOCK)} {
            set secs $DEFAULT_AUTOLOCK
        }
        set AutolockSecs $secs
    }

    # (Re)start the timer from now. A no-op unless the store is unlocked and
    # a delay is set, so calling it on every request is cheap.
    method ArmTimer {} {
        $self CancelTimer
        if {$State ne "unlocked" || $AutolockSecs <= 0} return
        set Timer [after [expr {$AutolockSecs * 1000}] [mymethod AutoLock]]
    }

    method CancelTimer {} {
        if {$Timer ne ""} { after cancel $Timer; set Timer "" }
    }

    method AutoLock {} {
        set Timer ""
        if {$State ne "unlocked"} return
        $self Lock autolock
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
    tackymethod export {args} {
        if {$options(-config-dir) eq ""} {
            error "a transient session has nothing to back up"
        }
        if {$State eq "locked"} {
            error "storage is locked"
        }
        set path [dict get $args -path]
        set format [expr {[dict exists $args -format] ? [dict get $args -format] : "sealed"}]
        if {$format ni {sealed plain}} { error "format must be sealed or plain" }
        set passphrase [expr {[dict exists $args -passphrase] ? [dict get $args -passphrase] : ""}]
        if {$format eq "sealed" && $passphrase eq ""} { error "passphrase must not be empty" }
        set passwords [expr {[dict exists $args -passwords] ? [dict get $args -passwords] : 1}]
        set files [dict create accounts.db [file join $options(-config-dir) accounts.db]]
        foreach row [$Store account_list] {
            set jid [dict get $row jid]
            set f [$self AccountStorePath $jid]
            if {[file exists $f]} { dict set files $jid.aps $f }
        }
        set r [tacky_backup export $path $passphrase $files -format $format -passwords $passwords \
            -generator "libtacky/[package present tacky::xmpp::client]" -rawkey [$self rawkey]]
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
    tackymethod import {args} {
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
        $self CancelTimer
        $options(-owner) DisconnectAllAccounts
        $self CloseStore
        if {[catch {
            $self Unwrapping passphrase {
                set r [tacky_backup import $path $passphrase \
                    [file join $options(-config-dir) accounts.db] \
                    $options(-data-dir) $slots]
            }
        } err opts]} {
            $self OpenStore
            return -options $opts $err
        }
        # The restored store has a keyring, so it comes up locked, and the
        # passphrase that opened the backup is its first slot.
        set dek [$self Unwrap passphrase $passphrase ""]
        $self OpenWithDek $dek passphrase $passphrase
        set State unlocked
        set LockedBy ""
        $self RefreshAutolock
        $self ArmTimer
        $self Resume
        $options(-owner) emit storage <Imported> -accounts [dict get $r accounts]
        return $r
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
    # opens it.
    method ReopenDb {secretKind secret} {
        if {[catch {$self OpenStore} state]} {
            error "storage migration left accounts.db unreadable"
        }
        if {$state eq "locked"} {
            if {[catch {
                set dek [$self Unwrap $secretKind $secret ""]
                $self OpenWithDek $dek $secretKind $secret
            }]} {
                error "storage migration left accounts.db unreadable"
            }
        }
    }

    # Runs the migration and lands storage in its new resting state, in
    # this same process: reopens accounts.db against the freshly-swapped
    # file, updates State, clears the pending marker, and finishes the boot
    # or reconnects - no restart needed.
    method FinishMigration {direction secretKind secret newState} {
        $self CancelTimer
        $options(-owner) DisconnectAllAccounts
        $self Migrate $direction $secretKind $secret
        if {$direction eq "decrypt"} {
            # The plaintext files are live; the keyring that opened the
            # encrypted ones is the last thing to go. A crash before this
            # line is caught by the store, which drops a keyring found
            # beside a file that opens with no key.
            file delete -force -- [$self KeyringPath]
        }
        $self ReopenDb $secretKind $secret
        set State $newState
        set LockedBy ""
        $self MarkerDelete
        $self RefreshAutolock
        $self ArmTimer
        $self Resume
    }

    # Turn encryption on, with exactly one of -passphrase or -pin as the
    # first slot. A store encrypted with a PIN only can be unlocked with
    # nothing else.
    tackymethod encrypt {args} {
        if {$State ne "plaintext"} {
            error "storage is not plaintext"
        }
        # No -deviceKey here: turning encryption on writes the first slot
        # through the migration, and binding it to the device is a second
        # step (`set_pin -deviceKey`) rather than a fourth argument threaded
        # through the staged copy.
        lassign [$self SecretArg $args {passphrase pin}] kind secret
        $self FinishMigration encrypt $kind $secret unlocked
        $options(-owner) emit storage <Unlocked>
        return
    }

    tackymethod decrypt {args} {
        if {$State ne "unlocked"} {
            error "storage is not unlocked"
        }
        $self FinishMigration decrypt "" "" plaintext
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

    method AccountStorePath {jid} {
        file join $options(-data-dir) $jid.aps
    }

    # Stage an encrypted (or, decrypting, plaintext) copy of one store beside
    # the original. `export_to` never touches the source and refuses to
    # overwrite an existing staged file, so an interrupted migration is always
    # safe to retry from scratch. Encrypting, `dek` is the key the copy gets;
    # decrypting, the key the live file is under.
    method ExportDb {liveFile stagedFile direction dek} {
        if {$direction eq "decrypt"} {
            set src [tacky_store ${selfns}::migratesrc -path $liveFile -rawkey $dek]
        } else {
            set src [tacky_store ${selfns}::migratesrc -path $liveFile]
        }
        try {
            if {$direction eq "encrypt"} {
                $src export_to $stagedFile -rawkey $dek
            } else {
                $src export_to $stagedFile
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
    # Only called with every client destroyed (DisconnectAllAccounts), so this
    # is the file's one open handle.
    method OpenAccountStore {jid} {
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
    method Migrate {direction secretKind secret} {
        set stageDir [file join $options(-config-dir) .storage-migrate]
        file delete -force -- $stageDir
        file mkdir $stageDir
        # A staging that fails takes its copies with it: decrypting, they are
        # plaintext copies of every store staged so far, which nothing else
        # would ever delete. Nothing live has been touched yet.
        if {[catch {$self Stage $direction $secretKind $secret $stageDir} err opts]} {
            file delete -force -- $stageDir
            return -options $opts $err
        }
        # Nothing may hold a live file open across the swap: Windows refuses
        # a rename over an open file, and elsewhere the handle would stay on
        # the old inode. The clients are gone (DisconnectAllAccounts); this
        # is accounts.db's own handle, which ReopenDb opens again after.
        $self CloseStore
        tacky_storage_resume $options(-config-dir)
    }

    # Migrate's staging: every changed file into `stageDir`, then the
    # manifest, which is the commit point.
    method Stage {direction secretKind secret stageDir} {
        set manifest {}

        if {$direction eq "encrypt"} {
            set stagedKeys [file join $stageDir accounts.db.keys]
            set dek [::tacky::core::keyring::new $stagedKeys [SecretDict $secretKind $secret]]
            lappend manifest $stagedKeys [$self KeyringPath]
        } else {
            set dek [$self rawkey]
        }

        # Stores first: the keys the attachments get go into the staged copies.
        set stagedStores [dict create]
        foreach live [$self MigrateDbFiles] {
            set staged [file join $stageDir [file tail $live]]
            $self ExportDb $live $staged $direction $dek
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
    }
}
