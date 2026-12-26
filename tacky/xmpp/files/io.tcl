# Bytes on disk: read whole or a range, written or copied so that a reader
# never sees half a file, and the XEP-0300 hashes of a file and of bytes.
# Plain procs, no state, used by every module that touches a file.

proc read_file {path} {
    set fh [open $path rb]
    try { return [read $fh] } finally { close $fh }
}

# $len bytes of a file from byte $off ($len -1: to the end), the bytes
# `string range` would cut from read_file's: an offset past the end gives
# nothing, a length past it what there is.
proc read_file_range {path off len} {
    if {$off == 0 && $len < 0} { return [read_file $path] }
    if {$len == 0} {
        # Still errors as read_file does on a file that will not open.
        close [open $path rb]
        return ""
    }
    set fh [open $path rb]
    try {
        set size [file size $path]
        if {$off >= $size} { return "" }
        seek $fh $off
        if {$len < 0} { return [read $fh] }
        # Never more than $len bytes: a file still being written (a host's
        # path, a recording) may have grown since its size was read, so the
        # rest is cut to the length asked, which may be past any size.
        if {$len >= $size - $off} { return [string range [read $fh] 0 $len-1] }
        return [read $fh $len]
    } finally { close $fh }
}

# bytes_range: the same cut of bytes already in memory.
proc bytes_range {bytes off len} {
    if {$len < 0} { return [string range $bytes $off end] }
    return [string range $bytes $off [expr {$off + $len - 1}]]
}

# A file copied to a path through a sibling .part (::tacky::omemo::PartFor:
# a name of its own, 0600) and a rename, as
# write_file_atomic writes bytes: a piece at a time (`file copy`), never the
# file in memory.
proc copy_file_atomic {src path} {
    file mkdir [file dirname $path]
    set part [::tacky::omemo::PartFor $path]
    if {[catch {file copy -force -- $src $part} err opts]} {
        catch {file delete -force -- $part}
        return -options $opts $err
    }
    file rename -force -- $part $path
}

# A file the user saved (file export) given the mode a file newly made in
# its folder gets, the umask applied, not the scratch file's 0600: the user
# opens and shares it with other applications. Tcl cannot ask for the
# umask, so a probe beside it is made with plain defaults (0666 and the
# umask) and its mode read. Nothing on Windows, where there is no mode.
proc user_file_mode {path} {
    if {$::tcl_platform(platform) ne "unix"} return
    set dir [file dirname $path]
    for {set i 0} {$i < 100} {incr i} {
        set probe [file join $dir .[file tail $path].[pid]-[tacky::clock microseconds]-$i.mode]
        if {![catch {open $probe {WRONLY CREAT EXCL}} fh opts]} break
        if {[lindex [dict getdef $opts -errorcode {}] 1] ne "EEXIST"} { return -options $opts $fh }
    }
    close $fh
    try {
        set mode [file attributes $probe -permissions]
    } finally {
        catch {file delete -force -- $probe}
    }
    file attributes $path -permissions $mode
}

# Bytes to a path through a sibling .part (PartFor) and a rename, so a reader never
# sees a half-written file and a crash leaves the old one whole.
proc write_file_atomic {path bytes} {
    file mkdir [file dirname $path]
    set part [::tacky::omemo::PartFor $path]
    if {[catch {
        set out [open $part wb]
        try { puts -nonewline $out $bytes } finally { close $out }
    } err opts]} {
        catch {file delete -force -- $part}
        return -options $opts $err
    }
    file rename -force -- $part $path
}

# XEP-0300 sha-256 of a file, base64 as the <hash/> element carries it. The
# digest is ::tacky::omemo::sha256 (omemo.tcl, over tackycrypto); a build without the
# extension has none, and the caller treats that as "no hash", which
# XEP-0447 allows.
proc sha256_file_b64 {path} {
    return [binary encode base64 [hash_file_digest sha-256 $path]]
}

# The raw digest of the file at $path under $algo, read in pieces where the
# extension can (tacky::crypto::digest_file), so a large file is never held in
# memory whole; read whole otherwise.
proc hash_file_digest {algo path} {
    if {[llength [info commands ::tacky::crypto::digest_file]]} {
        if {$algo ni [hash_algos]} { error "unsupported hash function $algo" }
        return [::tacky::crypto::digest_file $algo $path]
    }
    return [hash_digest $algo [read_file $path]]
}

# --- XEP-0300 hashes -------------------------------------------------------
#
# The functions this build computes, by their text names: the MUST and
# SHOULD ones of XEP-0414 §5 (which XEP-0300 §4 defers to) that
# tacky::crypto::digest has, sha-256 first, the one every peer speaks and
# the one we send; BLAKE2b-256 and -512 too. A peer's hash in any other
# function is one we cannot check, never one we trust.
proc hash_algos {} {
    if {[llength [info commands ::tacky::crypto::digest]]} {
        return {sha-256 sha-512 sha3-256 sha3-512 blake2b-256 blake2b-512}
    }
    return {sha-256}
}

# The raw digest of $bytes under $algo; an error for a function not in
# hash_algos.
proc hash_digest {algo bytes} {
    if {$algo ni [hash_algos]} { error "unsupported hash function $algo" }
    if {[llength [info commands ::tacky::crypto::digest]]} {
        return [::tacky::crypto::digest $algo $bytes]
    }
    return [::tacky::omemo::sha256 $bytes]
}

# The {algo base64} pairs of the XEP-0300 <hash/> children of $node, as a
# peer wrote them (checked by hash_check, never trusted). Empty values and
# repeats of one function are dropped; the first of a function stands.
proc hash_nodes {node} {
    set out {}
    set seen {}
    # A share with no <file/> (a peer's, malformed) has no hashes.
    if {$node eq ""} { return $out }
    foreach h [xsearch $node hash -ns urn:xmpp:hashes:2] {
        set algo [string tolower [xsearch $h -get @algo]]
        set value [string trim [xsearch $h -get body]]
        if {$algo eq "" || $value eq "" || $algo in $seen} continue
        lappend seen $algo
        lappend out [list $algo $value]
    }
    return $out
}

# Check bytes against a peer's {algo base64} pairs: `ok` when every pair in
# a function we compute matches (at least one did), `mismatch` when one does
# not (a value that is not base64 is a mismatch), `unknown` when there was
# nothing we can compute.
proc hash_check {hashes bytes} {
    return [HashCheckWith $hashes [list hash_digest] $bytes]
}

# hash_check over the file at $path, hashed in pieces (hash_file_digest).
proc hash_file_check {hashes path} {
    return [HashCheckWith $hashes [list hash_file_digest] $path]
}

proc HashCheckWith {hashes digest subject} {
    set checked 0
    # Each function computed once: a share listing one twice (or a file
    # and its <checksum/> agreeing) is otherwise a second pass over it.
    set got [dict create]
    foreach pair $hashes {
        lassign $pair algo value
        if {$algo ni [hash_algos]} continue
        if {[catch {binary decode base64 -strict $value} want]} { return mismatch }
        if {![dict exists $got $algo]} {
            dict set got $algo [{*}$digest $algo $subject]
        }
        if {[dict get $got $algo] ne $want} { return mismatch }
        incr checked
    }
    return [expr {$checked ? "ok" : "unknown"}]
}
