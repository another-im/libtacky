# A file as it lies on disk: its place by its url's hash, sealed or not as the
# user has it, the key row a sealed one is opened with, whether it was found to
# be what its share said, and its end. What a file is on disk hangs on its key
# row alone.

tacky::type tacky_file_atrest {
    option -client -readonly yes
    # The file module.
    option -facade -readonly yes

    variable client
    variable facade

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set facade $options(-facade)
    }

    # Whether OMEMO files stay ciphertext on disk: unless
    # the installation setting `keep_attachments_decrypted` is 1, they do.
    method OnTheFly {} {
        return [expr {[tacky_setting_get $client keep_attachments_decrypted 0] ne "1"}]
    }

    # Apply the mode to a cached copy on first access: on the fly, a
    # plaintext OMEMO file (from a keep-decrypted spell) is sealed; keeping
    # decrypted, a ciphertext one is decrypted in place and loses its key
    # row. A plain share has no key and is never touched; a direct (`p2p:`)
    # file is only ever unsealed, as its url carries no key to seal under.
    method Settle {full url} {
        if {[is_p2p_url $url]} {
            if {[$self OnTheFly]} return
            set hash [$self UrlHash $url]
            set row [$self AttachKeyRow $hash]
            if {$row ne {}} { $self Unseal $hash $full $row $url }
            return
        }
        if {![is_aesgcm_url $url] && ![is_resealed_url $url]} return
        set hash [$self UrlHash $url]
        $self FinishSeal $hash $full
        set row [$self AttachKeyRow $hash]
        if {[$self OnTheFly]} {
            if {$row eq {}} { $self Seal $hash $full $url }
        } elseif {$row ne {}} {
            $self Unseal $hash $full $row $url
        }
    }

    # Bring a cached OMEMO file with no key row back to ciphertext and record
    # its key row: the key and iv are the url's own, so the file becomes the
    # bytes the share was downloaded as. A file that already decrypts under
    # them (another account of this install sealed it, or kept it so) is
    # only given the row. One that opens under another account's row is
    # ciphertext too, sealed under a key of that account's own (an alpha1
    # on-the-fly seal, or storage encrypt before it took the url's key):
    # this account takes that row and the file is left as it is, where a
    # second layer would lose it for both. A url with no usable key is left
    # alone.
    method Seal {hash full url} {
        # A file whose url gives no key to lie under (is_resealed_url) is
        # sealed under a fresh one (KeepOpened), unless another account's row
        # opens it already; but not one known to be no plaintext, a sealed
        # file whose key row is gone. An aes-256-cbc one is the plaintext when
        # a hash its share advertised matches, of another its owner says
        # (`fileSource`). With nobody to say, it is sealed as it is: what may
        # be a readable picture does not stay one.
        if {[is_resealed_url $url]} {
            set data [read_file $full]
            if {[is_aescbc_url $url]} {
                set plain [expr {[$facade AnyHashVerdict $url $data] eq "ok"}]
            } else {
                set owner [$client ask of fileSource $url]
                set plain [expr {$owner eq "" || [catch {{*}$owner isPlain $data} yes] || $yes}]
            }
            if {!$plain} {
                unset data
                jlog warn "attachment seal: a file is no plaintext and has no key: left"
                return
            }
            set theirs [$self SealedByAnother $hash $data {}]
            if {$theirs ne {}} {
                $self StoreAttachKey $hash {*}$theirs
                $facade ReadCacheDrop $hash
            } else {
                $self KeepOpened $url $full $data
            }
            unset data
            return
        }
        set parsed [aesgcm_parse $url]
        if {$parsed eq ""} return
        lassign $parsed - iv key
        set data [read_file $full]
        set row [list $iv $key]
        set sealedNow 0
        if {[catch {::tacky::omemo::media_decrypt $key $iv $data}]} {
            set theirs [$self SealedByAnother $hash $data $row]
            if {$theirs ne {}} {
                set row $theirs
            } else {
                write_file_atomic $full [::tacky::omemo::media_encrypt_with $key $iv $data]
                set sealedNow 1
            }
        }
        unset data
        $self StoreAttachKey $hash {*}$row
        # Verified (the schema's Attachment.verified): a file whose GCM tag just
        # held was checked. A plaintext one with no record at all is from
        # before the record existed -- an alpha1 keep-decrypted download,
        # whose tag was checked when it landed -- and counts as checked too;
        # one recorded unchecked (an Unseal that could not judge its bytes)
        # stays so.
        if {!$sealedNow || [$self VerifiedRecord $hash] eq ""} {
            $self RecordVerified $hash 1
        }
        $facade ReadCacheDrop $hash
    }

    # The plaintext of a file whose url gives no key for it (is_resealed_url),
    # kept at $full as the mode says: on the fly sealed under AES-256-GCM with a fresh key and iv; keeping
    # decrypted, plaintext. The sealed bytes are written beside it first
    # ($full.seal.part), then the key recorded, then the file put in place:
    # a write that fails records nothing, and what a crash cut between the
    # last two is finished at the file's next access (FinishSeal).
    method KeepOpened {url full plain} {
        set hash [$self UrlHash $url]
        $facade ReadCacheDrop $hash
        if {![$self OnTheFly]} {
            $self DropAttachKey $hash
            write_file_atomic $full $plain
            return
        }
        set key [::tacky::crypto::random 32]
        set iv [::tacky::crypto::random 12]
        write_file_atomic $full.seal.part [::tacky::omemo::media_encrypt_with $key $iv $plain]
        $self StoreAttachKey $hash $iv $key
        file rename -force -- $full.seal.part $full
    }

    # The seal of the file at $full (KeepOpened) that ended between its key
    # row and its rename: put in place now. With no row here the sealed copy
    # is another account's to finish; a file another account has sealed
    # since is taken with that account's row.
    method FinishSeal {hash full} {
        if {![file isfile $full.seal.part] || [$self AttachKeyRow $hash] eq {}} return
        set theirs [if {[file isfile $full]} {$self SealedByAnother $hash [read_file $full] {}}]
        if {$theirs ne {}} {
            $self StoreAttachKey $hash {*}$theirs
            file delete -- $full.seal.part
        } else {
            file rename -force -- $full.seal.part $full
        }
        $facade ReadCacheDrop $hash
    }

    # Another account's key row for $hash that opens $data, or {}.
    method SealedByAnother {hash data urlRow} {
        foreach {jid theirs} [$self OtherAccountRows $hash] {
            if {$theirs eq $urlRow || [llength $theirs] != 2} continue
            lassign $theirs iv key
            if {![catch {::tacky::omemo::media_decrypt $key $iv $data}]} { return $theirs }
        }
        return {}
    }

    # The other accounts' key rows for $hash, {jid {iv key} ...} (backend's
    # attachKeyRows); none when this client has no backend.
    method OtherAccountRows {hash} {
        set backend [$client cget -owner]
        if {$backend eq "" || [catch {$backend attachKeyRows $hash [$client AccountKey]} rows]} {
            return {}
        }
        return $rows
    }

    # Decrypt a ciphertext cached file in place and drop its key row. Files
    # are shared across the install's accounts under one hash, so the other
    # accounts' rows that were this one lose it too (backend's attachKeyDrop):
    # they would no longer open the file. Another account may also have
    # unsealed this file already (one with no client built when it did, in
    # a store this backend could not reach): an aesgcm:// file that does not
    # decrypt under its url's own key, which sealed it, may be that
    # plaintext. A corrupt or truncated ciphertext fails the same way, so
    # the bytes are judged by the hashes the url's shares advertised: a
    # mismatch is an error and the row stays; a match is the plaintext,
    # verified; with nothing to judge them by they are taken as plaintext
    # but no longer verified, so a host does not vouch for them. Any other
    # failure is an error.
    method Unseal {hash full row url} {
        lassign $row iv key
        set ct [read_file $full]
        if {[catch {::tacky::omemo::media_decrypt $key $iv $ct} plain]} {
            set parsed [expr {[is_aesgcm_url $url] ? [aesgcm_parse $url] : ""}]
            if {$parsed eq "" || [lindex $parsed 1] ne $iv || [lindex $parsed 2] ne $key} {
                error $plain
            }
            set verdict [$facade AnyHashVerdict $url $ct]
            if {$verdict eq "mismatch"} {
                error "does not decrypt and does not match its advertised hash"
            }
            if {$verdict eq "ok"} {
                $self RecordVerified $hash 1
            } else {
                $self RecordUnchecked $hash
            }
        } else {
            write_file_atomic $full $plain
            set backend [$client cget -owner]
            if {$backend ne ""} {
                catch {$backend attachKeyDrop $hash $row [jid bare [$client cget -jid]]}
            }
        }
        unset ct plain
        $self DropAttachKey $hash
        $facade ReadCacheDrop $hash
    }

    # The attachments directory read once, as CachedFile would find each
    # hash's file in it: hash -> its names, the bare hash first.
    method AttachListing {} {
        set dir [file join [$self Root -data-dir] attachments]
        set out [dict create]
        foreach f [glob -nocomplain -directory $dir -- *] {
            set tail [file tail $f]
            set dot [string first . $tail]
            if {$dot < 0} {
                dict set out $tail [linsert [dict getdef $out $tail {}] 0 $f]
            } else {
                dict lappend out [string range $tail 0 $dot-1] $f
            }
        }
        return $out
    }

    # The cached file for a hash, whatever its extension, or "".
    method CachedFile {hash} {
        set dir [file join [$self Root -data-dir] attachments]
        foreach f [glob -nocomplain -directory $dir -- $hash $hash.*] {
            if {[string match *.part $f] || [string match *.dec $f]} continue
            if {[file isfile $f]} { return $f }
        }
        return ""
    }

    # The transit key of an OMEMO attachment, {iv key} as bytes, or {} when
    # none is recorded. Kept as module state under the file's hash; the two
    # binary values ride as base64 inside one text value.
    method AttachKeyRow {hash} {
        set text [[$client store] module_get_text [$client account_id] attachment_key $hash]
        if {$text eq ""} { return {} }
        lassign $text ivB64 keyB64
        return [list [binary decode base64 $ivB64] [binary decode base64 $keyB64]]
    }

    method StoreAttachKey {hash iv key} {
        [$client store] commit [list [::tacky::core::storage::op_module_put_text [$client account_id] \
            attachment_key $hash \
            [list [binary encode base64 $iv] [binary encode base64 $key]]]]
    }

    method DropAttachKey {hash} {
        [$client store] commit [list [::tacky::core::storage::op_module_delete [$client account_id] \
            attachment_key $hash]]
    }

    # Whether the cached file under $hash had its bytes checked when it
    # was kept (the <Update> -verified flag's record): module state beside
    # the key row, `1` when checked, absent when not.
    method Verified {hash} {
        if {[catch {[$client store] module_get_text [$client account_id] \
                attachment_verified $hash} text]} { return 0 }
        return [expr {$text eq "1"}]
    }

    # The record itself: 1 checked, 0 recorded as unchecked (RecordUnchecked),
    # "" for none, as every file kept before alpha2 has.
    method VerifiedRecord {hash} {
        if {[catch {[$client store] module_get_text [$client account_id] \
                attachment_verified $hash} text]} { return "" }
        return $text
    }

    # Unchecked, and recorded so: a later Seal does not take the file for
    # one from before the record existed.
    method RecordUnchecked {hash} {
        [$client store] commit [list [::tacky::core::storage::op_module_put_text \
            [$client account_id] attachment_verified $hash 0]]
    }

    method RecordVerified {hash verified} {
        [$client store] commit [list [expr {$verified
            ? [::tacky::core::storage::op_module_put_text [$client account_id] attachment_verified $hash 1]
            : [::tacky::core::storage::op_module_delete [$client account_id] attachment_verified $hash]}]]
    }

    # Guarded: [file join "" x] is relative, so an unset root would write
    # into the process cwd.
    method Root {opt} {
        set d [$client cget $opt]
        if {$d eq ""} { error "tacky_client $opt is not set" }
        return $d
    }

    method UrlHash {url} {
        return [attachment_url_hash $url]
    }

    method AttachPath {url {hash ""}} {
        if {$hash eq ""} { set hash [$self UrlHash $url] }
        set ext [file extension [attachment_basename $url]]
        # The sender's: one Windows takes in no name (after a colon it would
        # be another stream of the file) is left out.
        if {[regexp {[\u0000-\u001f<>:"|?*\\]} $ext]} { set ext "" }
        return [file join [$self Root -data-dir] attachments $hash$ext]
    }

    # Whether another account of the installation still holds the
    # downloaded file of $url: its key row for the file's hash, or (a
    # loaded account) a live row showing the url (backend urlShown).
    method HeldElsewhere {url} {
        set hash [$self UrlHash [$facade SourceKey $url ""]]
        if {[llength [$self OtherAccountRows $hash]]} { return 1 }
        set backend [$client cget -owner]
        if {$backend ne "" && ![catch {$backend urlShown $url [$client AccountKey]} shown]
                && $shown} {
            return 1
        }
        return 0
    }

    # An anonymous account's removal (account.tcl remove, since
    # 1.3.0-rc1): the downloaded file of every attachment in its history
    # that no other account holds (HeldElsewhere) is deleted, with its
    # plaintext scratch copy and read cache entry, so a guest's room files
    # do not outlive it on disk (-data-dir/attachments, OPFS /store/data in
    # the browser). Answers how many were deleted.
    method ForgetDownloads {} {
        set n 0
        set seen {}
        foreach atts [$client message messagestore attachmentLists] {
            if {[catch {llength $atts}]} continue
            foreach att $atts {
                if {[catch {dict get $att url} url] || $url eq ""} continue
                set srcKey [$facade SourceKey $url ""]
                set hash [$self UrlHash $srcKey]
                if {[dict exists $seen $hash]} continue
                dict set seen $hash 1
                set f [$self CachedFile $hash]
                if {$f eq "" || [$self HeldElsewhere $url]} continue
                $facade ReadCacheDrop $hash
                catch {file delete -- [file join [$facade ScratchRoot] [file tail $f]]}
                if {![catch {file delete -- $f}]} { incr n }
            }
        }
        return $n
    }

    # Drop the downloaded original, its key row, its read cache entry and
    # the hashes its shares advertised for a source. Only ever touches
    # hash-derived paths under our own roots, so the file behind a -path is
    # never at risk.
    method uncache {args} {
        array set opts {-url "" -path ""}
        array set opts $args
        set srcKey [$facade SourceKey $opts(-url) $opts(-path)]
        set hash [$self UrlHash $srcKey]
        set full [$self AttachPath $srcKey $hash]
        $facade ReadCacheDrop $hash
        catch {file delete -- [file join [$facade ScratchRoot] [file tail $full]]}
        catch {file delete -- $full}
        $self DropAttachKey $hash
        $self RecordVerified $hash 0
        $facade ThumbDrop $hash
        # The hashes its shares advertised go too, the old single record
        # with them: a stranger's bogus one would otherwise judge every
        # later download of the url.
        [$client store] commit [list \
            [::tacky::core::storage::op_module_delete [$client account_id] attachment_hashes $hash] \
            [::tacky::core::storage::op_module_delete [$client account_id] attachment_hash_failed $hash] \
            [::tacky::core::storage::op_module_delete [$client account_id] attachment_sha256 $hash] \
            [::tacky::core::storage::op_module_delete [$client account_id] attachment_hash $hash]]
    }
}
namespace eval ::tacky_file_atrest { namespace path [list ::tacky_file {*}[namespace path]] }
