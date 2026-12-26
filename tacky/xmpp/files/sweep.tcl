# The walk over the kept files when the user changes how they lie
# (`keep_attachments_decrypted`): each sealed, or opened, a few a step, told by
# `file <Sweep>`.

tacky::type tacky_file_sweep {
    option -client -readonly yes
    # The file module.
    option -facade -readonly yes

    variable client
    variable facade

    variable SweepJob ""      ;# the `after` of the next SweepStep, or ""
    variable SweepMode ""     ;# seal | unseal while a walk runs, else ""
    variable SweepQueue {}    ;# {hash url ...} the walk's entries
    variable SweepAt 0        ;# index in SweepQueue of the next hash
    variable SweepFiles {}    ;# hash -> its files, listed once by the first step
    variable SweepListed 0    ;# whether SweepFiles holds that listing
    variable SweepCount 0     ;# files settled by this walk
    variable SweepTotal 0     ;# entries the walk began with
    variable SweepDone 0      ;# entries walked so far
    typevariable SWEEP_STEP_FILES 4
    typevariable SWEEP_STEP_BYTES 33554432
    # Entries looked at per step, settled or not: a history of thousands of
    # shares whose files are gone or sealed already otherwise ran whole in
    # one turn of the event loop (a store read per sealed one).
    typevariable SWEEP_STEP_ENTRIES 256

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set facade $options(-facade)
    }

    # backend relays an installation setting's change here (tacky/xmpp/client/installation.tcl,
    # SettingChanged); only the at-rest switch matters.
    method OnSetting {key value} {
        if {$key ne "keep_attachments_decrypted"} return
        if {[catch {$self Sweep} err]} {
            jlog inform "attachment sweep: [log_redact $err]"
        }
    }

    # Bring every cached OMEMO file of this account in line with the mode:
    # on the fly seals what has no key row (and records it, the flag
    # SealOnce reads); keeping decrypted unseals what has one (and clears
    # the flag). A file that cannot be settled now is left to Settle.
    #
    # The walk runs in steps on the event loop (SweepStep), a few files at a
    # time: a large cache sealed or unsealed in one go would block the
    # client's construction at the first start after an upgrade, or the `setting set`
    # that flipped the mode (an ANR, or an OOM, on a phone). The flag is
    # cleared when a walk starts and set only when a sealing walk has been
    # through every file, so a process killed half way walks again on its
    # next start. A file asked for meanwhile is settled on access (Settle).
    method Sweep {} {
        $self SweepStart [expr {[$facade OnTheFly] ? "seal" : "unseal"}]
    }

    # Seal every cached OMEMO file of this account still plaintext, once:
    # the module-state flag `file sealed` says it was done, so a start does
    # not walk the history again. Keeping decrypted nothing is sealed and
    # the flag is cleared, so the first start back on the fly looks again.
    method SealOnce {} {
        set acc [$client account_id]
        set store [$client store]
        set done [expr {![catch {$store module_get_text $acc file sealed} v] && $v eq "1"}]
        if {![$facade OnTheFly]} {
            if {$done} {
                $store commit [list [::tacky::core::storage::op_module_delete $acc file sealed]]
            }
            # An unsealing walk a restart cut short (the setting turned on,
            # the process gone before the last file): the key rows left say
            # what it had still to do, and it walks again.
            if {[llength [$store module_prefix $acc attachment_key]]} {
                $self SweepStart unseal
            }
            return
        }
        if {$done} return
        $self SweepStart seal
    }

    # Start a walk in $mode, replacing one in progress.
    method SweepStart {mode} {
        $self SweepCancel
        set acc [$client account_id]
        set store [$client store]
        $store commit [list [::tacky::core::storage::op_module_delete $acc file sealed]]
        set queue {}
        if {$mode eq "seal"} {
            # Sealing reaches only a file the directory lists (SweepFile):
            # listed first, so with none cached the history -- every row
            # of the account, read at each start until a walk completes --
            # is not read.
            set SweepFiles [$facade AttachListing]
            set SweepListed 1
            if {[dict size $SweepFiles]} { set queue [$self OmemoUrls] }
        } else {
            set urls [$self OmemoUrls]
            foreach {hash -} [$store module_prefix $acc attachment_key] {
                lappend queue $hash [dict getdef $urls $hash ""]
            }
        }
        set SweepMode $mode
        set SweepQueue $queue
        set SweepAt 0
        set SweepCount 0
        set SweepTotal [expr {[llength $queue] / 2}]
        set SweepDone 0
        set SweepJob [tacky::clock after idle [mymethod SweepStep]]
    }

    # Where the walk stands, for a host that shows it (file <Sweep>, since
    # 1.2.0): told after every step, the last one with `done` equal to
    # `total`.
    method EmitSweep {} {
        $client emit file <Sweep> -mode $SweepMode -done $SweepDone -total $SweepTotal
    }

    method SweepCancel {} {
        if {$SweepJob ne ""} { tacky::clock after cancel $SweepJob }
        set SweepJob ""
        set SweepMode ""
        set SweepQueue {}
        set SweepAt 0
        set SweepFiles {}
        set SweepListed 0
    }

    # Whether a walk is still running (a test seam, and the host's patience).
    method Sweeping {} { expr {$SweepMode ne ""} }

    # One step of the walk: up to SWEEP_STEP_FILES files or about
    # SWEEP_STEP_BYTES of them, then the next step after the events that
    # queued meanwhile.
    method SweepStep {} {
        set SweepJob ""
        if {$SweepMode eq ""} return
        # The mode changed with no relay to this module: that walk is moot.
        if {($SweepMode eq "seal") != [$facade OnTheFly]} {
            $self SweepCancel
            return
        }
        set files 0
        set bytes 0
        set seen 0
        # The queue's length is read at every turn, not once: a Seal or an
        # Unseal can cancel the walk or start another (SweepCancel,
        # SweepStart), which empties or replaces the queue and unlists it.
        while {$SweepAt < [llength $SweepQueue] && $files < $SWEEP_STEP_FILES
                && $bytes < $SWEEP_STEP_BYTES && $seen < $SWEEP_STEP_ENTRIES} {
            if {!$SweepListed} {
                set SweepFiles [$facade AttachListing]
                set SweepListed 1
            }
            # An index, not a pop: popping copied the rest of the queue per
            # entry.
            set hash [lindex $SweepQueue $SweepAt]
            set url [lindex $SweepQueue $SweepAt+1]
            incr SweepAt 2
            incr SweepDone
            incr seen
            set full [$self SweepFile $hash]
            if {$full eq ""} {
                # Unsealing, a key row whose file is gone keys nothing: a
                # new download keeping decrypted lands plaintext. Dropped,
                # or every start would walk it again (SealOnce).
                if {$SweepMode eq "unseal"} { catch {$facade DropAttachKey $hash} }
                continue
            }
            if {[catch {$facade FinishSeal $hash $full} err]} {
                jlog inform "attachment seal: [log_redact $err]"
            }
            set row [$facade AttachKeyRow $hash]
            if {$SweepMode eq "seal"} {
                if {$row ne {}} continue
                incr files
                catch {incr bytes [file size $full]}
                if {[catch {$facade Seal $hash $full $url} err]} {
                    jlog inform "attachment seal: [log_redact $err]"
                } else {
                    incr SweepCount
                }
            } else {
                if {$row eq {}} continue
                incr files
                catch {incr bytes [file size $full]}
                if {[catch {$facade Unseal $hash $full $row $url} err]} {
                    jlog inform "attachment unseal: [log_redact $err]"
                } else {
                    incr SweepCount
                }
            }
        }
        # A Seal or an Unseal cancelled the walk, or started another, whose
        # step is queued already: nothing more of this one.
        if {$SweepMode eq "" || $SweepJob ne ""} return
        $self EmitSweep
        if {$SweepAt < [llength $SweepQueue]} {
            set SweepJob [tacky::clock after idle [mymethod SweepStep]]
            return
        }
        set mode $SweepMode
        set n $SweepCount
        $self SweepCancel
        if {$mode eq "seal"} {
            [$client store] commit [list [::tacky::core::storage::op_module_put_text \
                [$client account_id] file sealed 1]]
            if {$n} { jlog inform "sealed $n plaintext OMEMO attachment(s) at rest" }
        } elseif {$n} {
            jlog inform "unsealed $n OMEMO attachment(s) at rest"
        }
    }

    # hash -> url for every aesgcm:// attachment in this account's history,
    # read from the attachments column alone.
    method OmemoUrls {} {
        set out [dict create]
        foreach atts [$client message messagestore omemoAttachmentLists] {
            foreach att $atts {
                if {![dict exists $att url]} continue
                set url [dict get $att url]
                if {[is_aesgcm_url $url] || [is_resealed_url $url]} {
                    dict set out [$facade UrlHash $url] $url
                }
            }
        }
        return $out
    }

    # CachedFile for the walk, from its listing rather than a directory read
    # per entry (thousands of entries times thousands of files). A listed
    # file is checked still there. A hash with no file listed has none,
    # sealing: a file landing during the walk lands under the mode the walk
    # serves (p2p_land, the downloads ask OnTheFly then) and a flip of the
    # mode ends the walk. Unsealing, a miss drops the key row, so it is
    # looked up on disk again first.
    method SweepFile {hash} {
        if {![dict exists $SweepFiles $hash]} {
            if {$SweepMode eq "unseal"} { return [$facade CachedFile $hash] }
            return ""
        }
        foreach f [dict get $SweepFiles $hash] {
            if {[string match *.part $f] || [string match *.dec $f]} continue
            if {[file isfile $f]} { return $f }
        }
        return [$facade CachedFile $hash]
    }
}
namespace eval ::tacky_file_sweep { namespace path [list ::tacky_file {*}[namespace path]] }
