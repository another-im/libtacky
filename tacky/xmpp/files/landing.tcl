# Bytes that arrived, put to rest: opened if the file is sealed, judged by what
# its share said, kept as the user has it, and the transfer ended. A direct
# transfer's too (p2p_land).

tacky::type tacky_file_landing {
    option -client -readonly yes
    # The file module.
    option -facade -readonly yes
    # Its registry of transfers (transfers.tcl).
    option -transfers -readonly yes

    variable client
    variable facade
    variable transfers

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set facade $options(-facade)
        set transfers $options(-transfers)
    }

    # The received bytes go to rest: from the session's .part to the
    # attachments directory under their `p2p:` url, exactly as a download
    # of the same file would be kept. A JET transfer's
    # ciphertext stays so with its key row on the fly and is decrypted now
    # keeping decrypted; the url's hash is of the bytes
    # as stored. -verified is jinglefile's verdict (0: the sender gave no
    # hash), recorded for `describe`. Answers {url localpath encrypted}.
    method p2p_land {args} {
        array set opts {-id "" -part "" -name "" -key "" -iv "" -verified 1}
        array set opts $args
        set id $opts(-id)
        set part $opts(-part)
        set sealed [expr {$opts(-key) ne "" && [$facade OnTheFly]}]
        # A JET file's GCM tag is checked now in either mode: a file whose
        # tag fails is refused here, never kept to fail each later `read`.
        # A piece at a time (media_decrypt_file), never the file whole.
        if {$sealed} {
            ::tacky::omemo::media_decrypt_file $opts(-key) $opts(-iv) $part
        } elseif {$opts(-key) ne ""} {
            ::tacky::omemo::media_decrypt_file $opts(-key) $opts(-iv) $part $part.plain.part
            try {
                file rename -force -- $part.plain.part $part
            } on error {err eopts} {
                catch {file delete -- $part.plain.part}
                return -options $eopts $err
            }
        }
        set digest [hash_file_digest sha-256 $part]
        set url [p2p_url [binary encode base64 $digest] $opts(-name)]
        set hash [$facade UrlHash $url]
        set full [$facade AttachPath $url $hash]
        file mkdir [file dirname $full]
        file rename -force -- $part $full
        set out [dict create url $url localpath "" encrypted 0]
        if {$sealed} {
            $facade StoreAttachKey $hash $opts(-iv) $opts(-key)
            dict set out encrypted 1
        } else {
            dict set out localpath $full
        }
        set verified [expr {$opts(-verified) ? 1 : 0}]
        $facade RecordVerified $hash $verified
        if {[$transfers holds $id]} {
            $transfers set $id verified $verified
            foreach k {url localpath encrypted} {
                $transfers set $id $k [dict get $out $k]
            }
        }
        return $out
    }

    # A download's exchange is over. The bytes are judged before anything is
    # kept, each kind of file by what can judge it; one that fails is refused
    # and its .part deleted (Terminal):
    #
    #   the owner's   OpenOwned   its module opens and checks it, in memory
    #   aescbc:       OpenCbc     any hash a share of it named; none: refused
    #   aesgcm:       OpenSealed  its tag, and the hashes the sender gave
    #   the rest      TakePlain   the hashes the sender gave
    #
    # Each leaves the file at $full as it is kept, and answers
    # {VERIFIED ?SHA?}, SHA the plaintext's SHA-256 for a forward
    # (RecordSha256), "" for one not known.
    method OnDownloaded {id full token result} {
        if {![$transfers holds $id] || ![$self Fetched $id $full $result]} return
        set how [if {[$transfers has $id owner]} {
            string cat OpenOwned
        } elseif {[$transfers getor $id cbckey ""] ne ""} {
            string cat OpenCbc
        } elseif {[$transfers get $id mediakey] ne ""} {
            string cat OpenSealed
        } else {
            string cat TakePlain
        }]
        set url [$transfers get $id url]
        try {
            set kept [$self $how $id $url $full]
            step "at rest" {
                $facade RecordVerified [$facade UrlHash $url] [lindex $kept 0]
                if {[llength $kept] > 1} { $facade RecordSha256 $url [lindex $kept 1] }
            }
        } trap {TACKY LANDING} why {
            catch {file delete -- $full.plain.part}
            $transfers Terminal $id failed $why
            return
        }
        if {[$transfers holds $id]} { $facade Finish $id $full }
    }

    # SCRIPT, its failure the transfer's end in the words "WHAT: ...".
    proc step {what script} {
        if {[catch {uplevel 1 $script} why]} { refuse "$what: $why" }
    }
    proc refuse {why} { throw {TACKY LANDING} $why }

    # Whether the exchange left the file whole in $full.part; when not, the
    # transfer has been ended or sent on (a retry, a start from the beginning).
    #
    # A completed exchange arrives as status ok with the HTTP code, whatever
    # it was; anything not 2xx is a failure here. A backend that hit the
    # size cap before any progress reached ProgressCb says "too large", and
    # that is the cap's idle end, not a failure.
    method Fetched {id full result} {
        set st [dict get $result status]
        set nc [dict get $result code]
        if {$st ne "ok" && [dict exists $result error]
                && [dict get $result error] eq "too large"} {
            $transfers Abort $id idle autofetch-too-large
            return 0
        }
        if {$st ne "ok" && [dict exists $result error]
                && [string match "redirect refused: *" [dict get $result error]]} {
            jlog inform "autofetch of [log_url [$transfers get $id url]] was redirected\
                outside the account's domain: [log_redact [dict get $result error]]"
            $transfers Terminal $id idle autofetch-foreign
            return 0
        }
        if {$st eq "ok" && $nc in {429 503} && [$facade RetryLater $id $full $result]} { return 0 }
        set resume [$transfers getor $id resume {}]
        if {[llength $resume] == 2 && (($st eq "ok" && $nc == 416)
                || ($st ne "ok" && [regexp {^(bad Content-Range: |cannot resume )} \
                    [dict getdef $result error ""]]))} {
            # Asked from the end of the .part: a 416 naming that length is
            # the file whole already (held to this transfer's cap, which the
            # fetch that left the .part may not have had); any other, a 206
            # starting elsewhere or a .part that is no longer the one left
            # start again, once.
            set max [$transfers get $id maxbytes]
            if {$st eq "ok" && $max > 0 && [lindex $resume 0] > $max} {
                $transfers Abort $id idle autofetch-too-large
                return 0
            }
            if {$st eq "ok" && [dict getdef $result length ""] eq [lindex $resume 0]} {
                set nc 200
            } elseif {![$transfers getor $id restarted 0]} {
                jlog inform "download of [log_url [$transfers get $id url]]: the resume did not hold, from the start again"
                $transfers set $id restarted 1
                $transfers set $id httptoken ""
                $transfers set $id loaded 0
                $transfers set $id lastfrac -1
                $facade StartFetch $id $full
                return 0
            }
        }
        if {$st ne "ok" || $nc < 200 || $nc >= 300} {
            set why [dict getdef $result error "http status=$st code=$nc"]
            if {$st ne "ok"} { $facade MarkPartial $id $result $why }
            $transfers Terminal $id failed "download: $why"
            return 0
        }
        # The URL that answered, when the backend says (a redirect was
        # followed). The builtin backend already refused a foreign hop before
        # dialing it (-redirect-allowed); this is the backstop for the host
        # backend, which cannot be told the rule. The host gate above judged
        # the URL the message named;
        # an automatic fetch a redirect carried to a host the gate refuses
        # is dropped here, the bytes deleted with the .part (Terminal), the
        # row left idle as a declined autofetch is. The user's own download
        # keeps the file, the redirect noted in the log.
        set answered [dict getdef $result url ""]
        if {$answered ne "" && [attachment_url_host $answered] ne
                [attachment_url_host [$transfers get $id url]]} {
            if {[$transfers get $id auto] && ![$facade AutofetchHostAllowed $answered]} {
                jlog inform "autofetch of [log_url [$transfers get $id url]] was redirected\
                    to [attachment_url_host $answered], outside the account's domain: dropped"
                $transfers Terminal $id idle autofetch-foreign
                return 0
            }
            jlog inform "download of [log_url [$transfers get $id url]] answered by\
                [attachment_url_host $answered]"
        }
        return 1
    }

    # A file whose owner said where it is (downloads.tcl OnSource): it opens
    # the bytes, and checks them, in memory; what came out is kept as the
    # mode says, sealed under a key of its own. One it does not open is
    # plaintext, kept the same way, or as it came. No hash of the share
    # judges it.
    method OpenOwned {id url full} {
        set answer [$transfers get $id answer]
        set opens [dict getdef $answer opens 0]
        step [if {$opens} {string cat decrypt} else {string cat "at rest"}] {
            if {[dict getdef $answer asis 0]} {
                file rename -force -- $full.part $full
            } else {
                set plain [if {$opens} {
                    {*}[$transfers get $id owner] open $full.part $answer
                } else {
                    read_file $full.part
                }]
                $facade KeepOpened $url $full $plain
                file delete -- $full.part
            }
        }
        return [list $opens]
    }

    # A XEP-0448 aes-256-cbc-pkcs7 file: opened in memory, and kept only when
    # a hash its share advertised matches the plaintext -- CBC has no tag, so
    # the hash is all that tells the file from bytes a server flipped. Any
    # sender's record judges it: the url names the key, so only whoever had
    # the share could have recorded hashes for it. Kept at rest as such a
    # file is.
    method OpenCbc {id url full} {
        step decrypt {
            set plain [::tacky::crypto::aes_cbc_decrypt [$transfers get $id cbckey] \
                [$transfers get $id cbciv] [read_file $full.part]]
        }
        set verdict [$facade AnyHashVerdict $url $plain]
        $facade NoteHashVerdict $url [$facade ExpectedHashes $url] $verdict
        if {$verdict eq "mismatch"} { refuse "hash mismatch" }
        if {$verdict ne "ok"} { refuse "decrypt: no hash to check an aes-256-cbc file by" }
        step "at rest" {
            set sha [binary encode base64 [hash_digest sha-256 $plain]]
            $facade KeepOpened $url $full $plain
            file delete -- $full.part
        }
        return [list 1 $sha]
    }

    # An OMEMO share, opened a piece at a time, never whole in memory: its
    # tag checked and its digests taken in one pass, the plaintext written
    # beside the .part only when that is what is kept (a .part too, so that
    # one a crash leaves is no kept file: CachedFile, SweepStaged). On the
    # fly the ciphertext is kept as it came, its transit key recorded for
    # `read` to decrypt on demand.
    method OpenSealed {id url full} {
        set key [$transfers get $id mediakey]
        set iv [$transfers get $id mediaiv]
        set judging [$facade JudgingHashes [$facade HashRecords $url] [$transfers get $id from]]
        set onTheFly [$facade OnTheFly]
        set algos [lsort -unique [concat sha-256 [lmap pair $judging {
            if {[lindex $pair 0] ni [hash_algos]} continue
            lindex $pair 0
        }]]]
        step decrypt {
            set digests [::tacky::omemo::media_digest_file $key $iv $full.part \
                [if {$onTheFly} {string cat ""} else {string cat $full.plain.part}] $algos]
        }
        set verdict [HashCheckWith $judging [list apply {{digests algo _} {
            dict get $digests $algo
        }} $digests] ""]
        $facade NoteHashVerdict $url $judging $verdict
        if {$verdict eq "mismatch"} { refuse "hash mismatch" }
        step "at rest" {
            if {$onTheFly} {
                file rename -force -- $full.part $full
                $facade StoreAttachKey [$facade UrlHash $url] $iv $key
            } else {
                file rename -force -- $full.plain.part $full
                file delete -- $full.part
            }
        }
        return [list 1 [binary encode base64 [dict get $digests sha-256]]]
    }

    # A plain file, kept as it came. It is hashed from the disk in pieces,
    # and with no hash to check it by is not read at all: a user's download
    # has no size cap.
    method TakePlain {id url full} {
        set from [$transfers get $id from]
        set judging [$facade JudgingHashes [$facade HashRecords $url] $from]
        set verdict unknown
        if {[$facade HashesToCheck $url $from]} {
            step read { set verdict [$facade HashVerdictFile $url $from $full.part] }
        }
        $facade NoteHashVerdict $url $judging $verdict
        if {$verdict eq "mismatch"} { refuse "hash mismatch" }
        # The share's own, which the bytes have just matched.
        set sha ""
        if {$verdict eq "ok"} {
            foreach pair $judging {
                if {[lindex $pair 0] eq "sha-256"} {
                    set sha [binary encode base64 [binary decode base64 [lindex $pair 1]]]
                }
            }
        }
        step "at rest" { file rename -force -- $full.part $full }
        return [list [expr {$verdict eq "ok"}] $sha]
    }
}
namespace eval ::tacky_file_landing { namespace path [list ::tacky_file {*}[namespace path]] }
