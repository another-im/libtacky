# A kept file read: described, its bytes or a range of them (the last opened
# ones are remembered), copied to where the user says, or opened for another
# program in a directory that goes with the client.

tacky::type tacky_file_reading {
    option -client -readonly yes
    # The file module.
    option -facade -readonly yes

    variable client
    variable facade

    variable ReadCache -array {} ;# array: hash -> plaintext bytes (`read`)
    variable ReadOrder {}     ;# hashes, least recently read first
    variable ReadBytes 0
    # RAM-backed scratch location when available: /dev/shm is guaranteed
    # tmpfs on Linux; falls back to cache-dir elsewhere (Windows/macOS, or
    # any /dev/shm-less sandbox), a directory of each client's own there,
    # since every account shares the cache dir. 0700 so no other local user
    # can read it; destructor-cleaned so nothing outlives the session, and
    # what a process that died left under the cache dir goes with the next
    # one's first use.
    variable ScratchDir ""
    # The directories this process has under the cache dir.
    typevariable Scratches {}

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set facade $options(-facade)
    }

    # What is on disk for a source, without a transfer and without
    # fetching anything: {hash H downloaded 0|1 localpath P encrypted 0|1}.
    tackymethod describe {args} {
        array set opts {-url "" -path ""}
        array set opts $args
        set srcKey [$facade SourceKey $opts(-url) $opts(-path)]
        set hash [$facade UrlHash $srcKey]
        set out [dict create hash $hash downloaded 0 \
            localpath "" encrypted 0 verified 0]
        if {$opts(-path) ne "" && [file isfile $opts(-path)]} {
            dict set out downloaded 1
            dict set out localpath $opts(-path)
            dict set out verified 1
            return $out
        }
        if {![is_cached_attachment_url $srcKey]} { return $out }
        set full [$facade AttachPath $srcKey $hash]
        if {![file isfile $full]} { return $out }
        $facade Settle $full $srcKey
        set row [$facade AttachKeyRow $hash]
        dict set out downloaded 1
        dict set out verified [$facade Verified $hash]
        if {$row eq {}} {
            dict set out localpath $full
        } else {
            dict set out encrypted 1
        }
        return $out
    }

    # The plaintext size of a source on disk, read off the file without
    # reading it (a sealed one's ciphertext less its 16-byte GCM tag), -1
    # when nothing is on disk: what a reader with a bound checks before
    # `read` (webxdc.tcl's archive).
    method PlainSize {url path} {
        if {$path ne "" && [file isfile $path]} { return [file size $path] }
        set srcKey [$facade SourceKey $url $path]
        if {![is_cached_attachment_url $srcKey]} { return -1 }
        set hash [$facade UrlHash $srcKey]
        set full [$facade AttachPath $srcKey $hash]
        if {![file isfile $full]} { return -1 }
        $facade Settle $full $srcKey
        set n [file size $full]
        if {[$facade AttachKeyRow $hash] ne {}} { set n [expr {max(0, $n - 16)}] }
        return $n
    }

    # The plaintext bytes of a source on disk (our own file, a plain cached
    # copy, or a ciphertext one decrypted in memory and kept in the read
    # cache, so a player pulling ranges pays one decrypt). Errors when
    # nothing is on disk. -offset/-length take a slice.
    tackymethod read {args} {
        array set opts {-url "" -path "" -offset 0 -length -1}
        array set opts $args
        set off $opts(-offset)
        if {![string is integer -strict $off] || $off < 0} { set off 0 }
        set len -1
        if {[string is integer -strict $opts(-length)] && $opts(-length) >= 0} {
            set len $opts(-length)
        }
        return [$self ReadPlain $opts(-url) $opts(-path) $off $len]
    }

    # The plaintext of a source from byte $off, $len bytes of it (-1: to the
    # end). A plaintext file is read from the offset alone: a player pulling
    # a 200 MB video in 1 MiB ranges read the whole file per range before
    # (40 GB). A sealed one is decrypted whole, as the GCM tag covers it all,
    # and sliced from the read cache.
    method ReadPlain {url path {off 0} {len -1}} {
        if {$path ne "" && [file isfile $path]} {
            return [read_file_range $path $off $len]
        }
        set srcKey [$facade SourceKey $url $path]
        set hash [$facade UrlHash $srcKey]
        set full [$facade AttachPath $srcKey $hash]
        if {![is_cached_attachment_url $srcKey] || ![file isfile $full]} {
            error "file is not on disk"
        }
        $facade Settle $full $srcKey
        set row [$facade AttachKeyRow $hash]
        if {$row eq {}} { return [read_file_range $full $off $len] }
        if {[info exists ReadCache($hash)]} {
            set ReadOrder [lsearch -all -inline -exact -not $ReadOrder $hash]
            lappend ReadOrder $hash
            return [bytes_range $ReadCache($hash) $off $len]
        }
        lassign $row iv key
        set bytes [::tacky::omemo::media_decrypt $key $iv [read_file $full]]
        $self ReadCachePut $hash $bytes
        return [bytes_range $bytes $off $len]
    }

    # The read cache: an LRU of decrypted files bounded by bytes and count.
    # A file larger than the whole cache is answered and not kept.
    method ReadCachePut {hash bytes} {
        set n [string length $bytes]
        if {$n > $::tacky_file::FILE_READ_CACHE_BYTES} return
        while {[llength $ReadOrder] && ($ReadBytes + $n > $::tacky_file::FILE_READ_CACHE_BYTES
                || [llength $ReadOrder] >= $::tacky_file::FILE_READ_CACHE_COUNT)} {
            $self ReadCacheDrop [lindex $ReadOrder 0]
        }
        set ReadCache($hash) $bytes
        lappend ReadOrder $hash
        incr ReadBytes $n
    }

    method ReadCacheDrop {hash} {
        if {![info exists ReadCache($hash)]} return
        incr ReadBytes -[string length $ReadCache($hash)]
        unset ReadCache($hash)
        set ReadOrder [lsearch -all -inline -exact -not $ReadOrder $hash]
    }

    # The cached hashes, least recently read first (tests).
    method ReadOrderList {} { return $ReadOrder }

    method ReadCacheClear {} {
        array unset ReadCache
        array set ReadCache {}
        set ReadOrder {}
        set ReadBytes 0
    }

    # The plaintext of a source written to a path the user chose (Save as);
    # overwrites. Answers `ok`; a source not on disk is an error.
    # The plaintext written to -to as ReadPlain reads it, but a piece at a
    # time: a plain file copied, a sealed one decrypted as it is read
    # (media_decrypt_file), so a file of hundreds of megabytes is never held
    # whole. Through a .part and a rename, as write_file_atomic.
    tackymethod export {args} {
        array set opts {-url "" -path "" -to ""}
        array set opts $args
        if {$opts(-to) eq ""} { error "file export: -to is required" }
        set to $opts(-to)
        file mkdir [file dirname $to]
        if {$opts(-path) ne "" && [file isfile $opts(-path)]} {
            copy_file_atomic $opts(-path) $to
            user_file_mode $to
            return ok
        }
        set srcKey [$facade SourceKey $opts(-url) $opts(-path)]
        set hash [$facade UrlHash $srcKey]
        set full [$facade AttachPath $srcKey $hash]
        if {![is_cached_attachment_url $srcKey] || ![file isfile $full]} {
            error "file is not on disk"
        }
        $facade Settle $full $srcKey
        set row [$facade AttachKeyRow $hash]
        if {$row eq {}} {
            copy_file_atomic $full $to
        } else {
            lassign $row iv key
            ::tacky::omemo::media_decrypt_file $key $iv $full $to
        }
        user_file_mode $to
        return ok
    }

    # A plaintext scratch copy of a source, for an external application
    # only (a view goes through the media server). Our own file or a plain
    # cached copy is answered as it is; a ciphertext one is decrypted into
    # the scratch root, which the module's destructor removes.
    tackymethod plain_copy {args} {
        array set opts {-url "" -path ""}
        array set opts $args
        if {$opts(-path) ne "" && [file isfile $opts(-path)]} { return $opts(-path) }
        set srcKey [$facade SourceKey $opts(-url) $opts(-path)]
        set full [$facade AttachPath $srcKey]
        if {![is_cached_attachment_url $srcKey] || ![file isfile $full]} {
            error "file is not on disk"
        }
        return [$self PlainPath $full]
    }

    # The scratch directory of this client, gone with it.
    method scratchGone {} {
        if {$ScratchDir eq ""} return
        catch {file delete -force -- $ScratchDir}
        set Scratches [lsearch -all -inline -exact -not $Scratches $ScratchDir]
    }

    method ScratchRoot {} {
        if {$ScratchDir ne ""} { return $ScratchDir }
        if {[file isdirectory $::tacky_file::SHM] && [file writable $::tacky_file::SHM]} {
            set dir [file join $::tacky_file::SHM "tacky-attach-[pid]-[clock clicks]"]
            if {![catch {
                file mkdir $dir
                file attributes $dir -permissions 0700
            }]} {
                set ScratchDir $dir
                return $ScratchDir
            }
        }
        set plain [file join [$facade Root -cache-dir] attachments plain]
        foreach f [glob -nocomplain -directory $plain -- *] {
            if {$f ni $Scratches} { catch {file delete -force -- $f} }
        }
        set ScratchDir [file join $plain [pid]-[clock clicks]]
        file mkdir $ScratchDir
        lappend Scratches $ScratchDir
        catch {file attributes $ScratchDir -permissions 0700}
        return $ScratchDir
    }

    # $full decrypted into a scratch copy (see ScratchRoot) for an external
    # application to read (`plain_copy`; a view never comes here) - a no-op
    # returning $full unchanged for a file with no recorded key (a plain
    # share, or one kept plain by the setting). Attachments are immutable,
    # so an existing scratch copy is reused.
    method PlainPath {full} {
        set hash [file rootname [file tail $full]]
        set row [$facade AttachKeyRow $hash]
        if {$row eq {}} { return $full }
        lassign $row iv key
        set scratch [file join [$self ScratchRoot] [file tail $full]]
        if {![file isfile $scratch]} {
            ::tacky::omemo::media_decrypt_file $key $iv $full $scratch
        }
        return $scratch
    }
}
namespace eval ::tacky_file_reading { namespace path [list ::tacky_file {*}[namespace path]] }
