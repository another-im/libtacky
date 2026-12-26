# XEP-0300: what a share said its file hashes to, kept a sender; which of it
# judges a download; and the hash a forward of the file states.

tacky::type tacky_file_hashes {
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

    # Whether a url's shares advertised a hash HashVerdictFile would check for a
    # download from $from: one in a function this build computes.
    method HashesToCheck {url from} {
        foreach pair [$self JudgingHashes [$self HashRecords $url] $from] {
            if {[lindex $pair 0] in [hash_algos]} { return 1 }
        }
        return 0
    }

    # ExpectHashes -url U -hashes {{algo base64} ...} [-from SENDER]: what a
    # share said its file hashes to (the <hash/> of its XEP-0446 or XEP-0385
    # metadata, message.tcl's ParseMessage), kept under the url's hash beside
    # the key row, per sender, and checked against the plaintext when the
    # download lands (HashVerdictFile). Anyone can repeat a url, so one sender's
    # hashes never judge another's share: else a stranger who names a url
    # with a bogus hash would make its download refuse for good. Two shares of
    # one sender that disagree make the download refuse (hash_check wants
    # every hash we can compute to match). A `p2p:` url is the direct
    # transfer's to check (jinglefile.tcl) and is not recorded.
    method ExpectHashes {args} {
        array set opts {-url "" -hashes {} -from ""}
        array set opts $args
        set url $opts(-url)
        # A url, or the key message.tcl keeps a share's hashes under until a
        # later <sources/> brings its url (sfs_hash_key).
        if {!([is_remote_attachment_url $url] || [string match sfs:* $url])
                || [llength $opts(-hashes)] == 0} return
        set recs [$self HashRecords $url]
        set from $opts(-from)
        # A url named by many keeps a bounded record: the first senders.
        if {![dict exists $recs $from] && [dict size $recs] >= 16} return
        set have [dict getdef $recs $from {}]
        set merged $have
        foreach pair $opts(-hashes) {
            if {[llength $pair] != 2} continue
            lassign $pair algo value
            set pair [list [string tolower $algo] [string trim $value]]
            if {$pair ni $merged} { lappend merged $pair }
        }
        # A url named over and over keeps a bounded record.
        set merged [lrange $merged 0 15]
        if {$merged eq $have} return
        dict set recs $from $merged
        [$client store] commit [list \
            [::tacky::core::storage::op_module_put_text [$client account_id] \
                attachment_hashes [$facade UrlHash $url] $recs] \
            [::tacky::core::storage::op_module_delete [$client account_id] \
                attachment_hash [$facade UrlHash $url]]]
    }

    # sender -> {{algo base64} ...} for a url, {} for none: module
    # `attachment_hashes`. A record from before they were kept per sender
    # (module `attachment_hash`, a plain list of pairs) is the unknown
    # sender's, "", until the url's next share rewrites it.
    method HashRecords {url} {
        if {$url eq ""} { return {} }
        set store [$client store]
        set acc [$client account_id]
        set hash [$facade UrlHash $url]
        if {[catch {$store module_get_text $acc attachment_hashes $hash} recs]
                || [catch {dict size $recs}]} {
            set recs {}
        }
        if {![catch {$store module_get_text $acc attachment_hash $hash} old]
                && $old ne "" && ![dict exists $recs ""]} {
            dict set recs "" $old
        }
        return $recs
    }

    # The record key standing for $from: the sender itself, or its bare JID
    # when shares were recorded under that (a 1:1 chat's sender); "" when
    # $from has no record.
    method HashSender {recs from} {
        if {$from eq ""} { return "" }
        if {[dict exists $recs $from]} { return $from }
        # A room share is kept under its sharer's occupant-id when the room
        # vouches for it (occupantid.tcl HashAuthorKey): room/nick stands for
        # whoever holds that nick now.
        if {![catch {$client message hashAuthor $from} k] && [dict exists $recs $k]} {
            return $k
        }
        if {![jid valid $from]} { return "" }
        set bare [jid bare $from]
        if {$bare ne $from && [dict exists $recs $bare]} { return $bare }
        return ""
    }

    # The {algo base64} pairs advertised for a url: $from's when given,
    # every sender's together otherwise; {} for none.
    method ExpectedHashes {url {from ""}} {
        set recs [$self HashRecords $url]
        if {$from ne ""} {
            set k [$self HashSender $recs $from]
            return [expr {$k eq "" ? {} : [dict get $recs $k]}]
        }
        set out {}
        dict for {k pairs} $recs {
            foreach p $pairs { if {$p ni $out} { lappend out $p } }
        }
        return $out
    }

    # What a download said of the hashes $pairs that judged it, kept beside
    # them (module `attachment_hash_failed`, the pairs that did not match):
    # a mismatch leaves no file, and those are not to be told anyone as the
    # file's (ForwardHashes) until a download matches.
    method NoteHashVerdict {url pairs verdict} {
        set failed [$self FailedHashes $url]
        switch -- $verdict {
            mismatch { set now [lsort -unique [concat $failed $pairs]] }
            ok { set now [lmap p $failed { if {$p in $pairs} continue; set p }] }
            default return
        }
        if {$verdict eq "mismatch"} { $self RecordSha256 $url "" }
        if {$now eq $failed} return
        set hash [$facade UrlHash $url]
        set acc [$client account_id]
        [$client store] commit [list [expr {[llength $now]
            ? [::tacky::core::storage::op_module_put_text $acc attachment_hash_failed $hash $now]
            : [::tacky::core::storage::op_module_delete $acc attachment_hash_failed $hash]}]]
    }

    method FailedHashes {url} {
        if {[catch {[$client store] module_get_text [$client account_id] \
                attachment_hash_failed [$facade UrlHash $url]} pairs]} { return {} }
        return $pairs
    }

    # The hashes a forward of $from's share of $url tells of the file
    # (shares.tcl withHash), as {algo base64} pairs: the SHA-256 of
    # the plaintext as the download that kept it took it (RecordSha256),
    # else of the file when it is here -- our own at $path, or one kept
    # before that record -- hashed once and recorded; else those $from's share gave of
    # it, unchecked as they are, but for one a download did not match, a
    # function given two values, and what is no digest of its function.
    # Both are of the plaintext: XEP-0446's <hash/>, in a XEP-0448 share
    # too, is the original file's.
    method ForwardHashes {url from {path ""}} {
        set sha [$self Sha256Of $url]
        if {$sha eq ""} {
            if {[catch {$self PlainSha256 $url $path} sha]} {
                jlog debug "file: the file here was not hashed for a forward: [log_redact $sha]"
                set sha ""
            } elseif {$sha ne ""} {
                $self RecordSha256 $url $sha
            }
        }
        if {$sha ne ""} { return [list [list sha-256 $sha]] }
        if {$from eq ""} { return {} }
        set failed [$self FailedHashes $url]
        set lengths {sha-1 20 sha-256 32 sha-512 64 sha3-256 32 sha3-512 64
            blake2b-256 32 blake2b-512 64}
        set by {}
        foreach pair [$self ExpectedHashes $url $from] {
            lassign $pair algo value
            if {$pair in $failed || ![dict exists $lengths $algo]
                    || [catch {binary decode base64 -strict $value} raw]
                    || [string length $raw] != [dict get $lengths $algo]} continue
            dict lappend by $algo [list $algo $value]
        }
        set out {}
        dict for {algo pairs} $by {
            if {[llength $pairs] == 1} { lappend out [lindex $pairs 0] }
        }
        return $out
    }

    # The SHA-256 (base64) of the plaintext $url names, module
    # `attachment_sha256` under its hash; "" for none known.
    method Sha256Of {url} {
        if {[catch {[$client store] module_get_text [$client account_id] \
                attachment_sha256 [$facade UrlHash $url]} sha]} { return "" }
        return $sha
    }

    method RecordSha256 {url sha} {
        if {$sha eq [$self Sha256Of $url]} return
        set hash [$facade UrlHash $url]
        set acc [$client account_id]
        [$client store] commit [list [expr {$sha ne ""
            ? [::tacky::core::storage::op_module_put_text $acc attachment_sha256 $hash $sha]
            : [::tacky::core::storage::op_module_delete $acc attachment_sha256 $hash]}]]
    }

    # The SHA-256, base64, of our own file at $path or of the plaintext of
    # the cached copy of $url; "" when neither is here. The copy is read as
    # it lies, no scratch file made and nothing sealed or unsealed: under
    # its key row; one without is a plaintext unless the url's own key or
    # another account's row opens it, as Seal has it.
    method PlainSha256 {url path} {
        if {$path ne "" && [file isfile $path]} { return [sha256_file_b64 $path] }
        if {![is_cached_attachment_url $url]} { return "" }
        set hash [$facade UrlHash $url]
        set full [$facade AttachPath $url $hash]
        if {![file isfile $full]} { return "" }
        set row [$facade AttachKeyRow $hash]
        if {$row ne {}} { return [SealedSha256 $row $full] }
        if {[is_media_key_url $url]} {
            set rows [dict values [$facade OtherAccountRows $hash]]
            set parsed [aesgcm_parse $url]
            if {$parsed ne ""} { set rows [linsert $rows 0 [lrange $parsed 1 2]] }
            foreach row [lsort -unique $rows] {
                if {[llength $row] == 2 && ![catch {SealedSha256 $row $full} sha]} { return $sha }
            }
        }
        return [sha256_file_b64 $full]
    }

    # The SHA-256, base64, of what $full, sealed under {iv key}, opens to.
    proc SealedSha256 {row full} {
        lassign $row iv key
        return [binary encode base64 \
            [dict get [::tacky::omemo::media_digest_file $key $iv $full "" sha-256] sha-256]]
    }

    # The pairs that judge a download from $from: that sender's (HashSender)
    # when it is named; with none named, only the hashes recorded with no
    # sender (a record from before they were kept per sender, or a share
    # whose sender was not given), the share's own as far as we know. Any
    # other sender's are not the share's, so those leave the download
    # unverified rather than blocked.
    method JudgingHashes {recs from} {
        if {$from eq ""} { return [dict getdef $recs "" {}] }
        set k [$self HashSender $recs $from]
        return [expr {$k eq "" ? {} : [dict get $recs $k]}]
    }

    # Whether the file at $path, hashed in pieces, is what the url's share
    # advertised: ok, mismatch or unknown (hash_check) against the share's
    # own hashes (JudgingHashes); a share with none leaves it unknown.
    method HashVerdictFile {url from path} {
        return [hash_file_check [$self JudgingHashes [$self HashRecords $url] $from] $path]
    }

    # Whether $bytes are what any of the url's shares advertised, for a
    # cached file no share is being downloaded for (Unseal): ok when some
    # sender's hashes match them, mismatch only when some mismatch and none
    # match, unknown when there is nothing to check.
    method AnyHashVerdict {url bytes} {
        set recs [$self HashRecords $url]
        set verdict unknown
        dict for {k pairs} $recs {
            switch -- [hash_check $pairs $bytes] {
                ok { return ok }
                mismatch { set verdict mismatch }
            }
        }
        return $verdict
    }
}
namespace eval ::tacky_file_hashes { namespace path [list ::tacky_file {*}[namespace path]] }
