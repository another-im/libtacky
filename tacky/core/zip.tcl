# zip.tcl - the package `tacky::core::zip`: a bounded reader of a zip
# archive held in memory (since 1.4.0), what a WebXDC app (.xdc) is read
# with (webxdc.tcl `describe` and `file`). Bytes in, bytes out: nothing is
# mounted (no zipfs) and nothing written to disk; Tcl's own `zlib` inflates,
# so it runs wherever Tcl does, the browser build too.
#
# An archive is a peer's file and is read as hostile. Only what an app
# needs is taken: one disk, entries stored (0) or deflated (8), no
# encryption, no zip64. Every bound is checked before the work it bounds:
#
#   archive      MAX_ARCHIVE bytes (32 MiB)
#   entries      MAX_ENTRIES (2000), directories counted
#   a name       MAX_NAME bytes (256) of UTF-8
#   an entry     MAX_ENTRY bytes inflated (16 MiB), as its directory record
#                declares it
#   all entries  MAX_TOTAL bytes inflated (64 MiB), the declared sizes summed
#
# and an entry is inflated STEP bytes (64 KiB) at a time, stopping at its
# declared size: one that inflates to more, or to less, or whose CRC-32 is
# not the declared one, is refused (a zip bomb lying in its directory). The
# central directory is believed only where the local headers agree with it:
# each entry's local header is read, its name and method must be the
# directory's, its sizes and CRC too unless it defers them to a data
# descriptor (flag bit 3), and no entry's data may overlap another's or the
# central directory. Names are taken as written, never mended: a name with
# a `..` or `.` component, an empty one (`a//b`), a leading `/`, a drive
# (`C:`), a backslash, a NUL or another control character, or bytes that
# are not UTF-8, is refused, and so is the same name twice. A name ending
# `/` is a directory, which is counted and not listed.
#
#   ::tacky::core::zip::directory BYTES ?-max_archive N? ?-max_entries N?
#           ?-max_name N? ?-max_entry N? ?-max_total N?
#       -> the archive's files: a dict NAME -> {size S csize C method M crc
#          CRC offset O} in the archive's order, S the inflated size, O where
#          the entry's data starts in BYTES; the options lower (or raise) the
#          bounds above for this call
#   ::tacky::core::zip::extract BYTES ENTRY
#       -> the entry's inflated bytes, ENTRY one value of `directory`'s dict
#          (the entry's own data alone will do as BYTES when its offset is
#          made 0: a caller holding the directory may read just that range)
#   ::tacky::core::zip::files DIRECTORY
#       -> {NAME SIZE ..}: the names and inflated sizes of a directory
#
# Errors carry errorcode {TACKY ZIP WHY}, WHY one of TOO_LARGE (the
# archive, an entry or the sum over a bound), TOO_MANY (entries), BOMB (an
# entry inflating past its declared size), NAME (a refused name), DUPLICATE,
# ENCRYPTED, ZIP64, UNSUPPORTED (a method other than store or deflate, more
# than one disk), CORRUPT (no end record, a truncated or overlapping
# record, sizes or a CRC that do not agree) and NO_ENTRY.

package provide tacky::core::zip 0.1

namespace eval ::tacky::core::zip {
    variable MAX_ARCHIVE 33554432
    variable MAX_ENTRIES 2000
    variable MAX_NAME 256
    variable MAX_ENTRY 16777216
    variable MAX_TOTAL 67108864
    variable STEP 65536

    variable SIG_EOCD 0x06054b50
    variable SIG_EOCD64_LOC 0x07064b50
    variable SIG_CENTRAL 0x02014b50
    variable SIG_LOCAL 0x04034b50
}

proc ::tacky::core::zip::Fail {why msg} {
    return -code error -errorcode [list TACKY ZIP $why] "zip: $msg"
}

proc ::tacky::core::zip::directory {bytes args} {
    variable MAX_ARCHIVE
    variable MAX_ENTRIES
    variable MAX_NAME
    variable MAX_ENTRY
    variable MAX_TOTAL
    variable SIG_EOCD
    variable SIG_EOCD64_LOC
    variable SIG_CENTRAL
    variable SIG_LOCAL
    set o [dict create -max_archive $MAX_ARCHIVE -max_entries $MAX_ENTRIES \
        -max_name $MAX_NAME -max_entry $MAX_ENTRY -max_total $MAX_TOTAL]
    foreach {k v} $args {
        if {![dict exists $o $k] || ![string is entier -strict $v] || $v < 0} {
            return -code error -errorcode {TCL VALUE} "zip directory: bad option $k \"$v\""
        }
        dict set o $k $v
    }
    set len [string length $bytes]
    if {$len > [dict get $o -max_archive]} {
        Fail TOO_LARGE "the archive is $len bytes, over [dict get $o -max_archive]"
    }
    # The end of central directory record: 22 bytes and a comment of at
    # most 65535, the last such signature whose comment ends the archive.
    set eocd -1
    set from [expr {$len - 22}]
    set stop [expr {max(0, $len - 22 - 65535)}]
    for {set at $from} {$at >= $stop} {incr at -1} {
        # string last's index bounds where the needle ends.
        set at [string last [binary format i $SIG_EOCD] $bytes [expr {$at + 3}]]
        if {$at < $stop} break
        binary scan $bytes @[expr {$at + 20}]su commentLen
        if {$at + 22 + $commentLen == $len} { set eocd $at; break }
    }
    if {$eocd < 0} { Fail CORRUPT "no end of central directory record" }
    binary scan $bytes @[expr {$eocd + 4}]susususuiuiu disk cdDisk nHere nTotal cdSize cdOffset
    if {$eocd >= 20 && [U32 $bytes [expr {$eocd - 20}]] == $SIG_EOCD64_LOC} {
        Fail ZIP64 "a zip64 archive"
    }
    if {$nHere == 0xffff || $nTotal == 0xffff || $cdSize == 0xffffffff || $cdOffset == 0xffffffff} {
        Fail ZIP64 "a zip64 archive"
    }
    if {$disk != 0 || $cdDisk != 0 || $nHere != $nTotal} {
        Fail UNSUPPORTED "an archive over more than one disk"
    }
    if {$nTotal > [dict get $o -max_entries]} {
        Fail TOO_MANY "$nTotal entries, over [dict get $o -max_entries]"
    }
    if {$cdOffset + $cdSize > $eocd} {
        Fail CORRUPT "the central directory runs past its end record"
    }
    set out [dict create]
    set seen [dict create]
    set spans {}
    set total 0
    set at $cdOffset
    set cdEnd [expr {$cdOffset + $cdSize}]
    for {set i 0} {$i < $nTotal} {incr i} {
        if {$at + 46 > $cdEnd} { Fail CORRUPT "the central directory is truncated" }
        if {[U32 $bytes $at] != $SIG_CENTRAL} {
            Fail CORRUPT "no central directory record at $at"
        }
        binary scan $bytes @[expr {$at + 8}]sususu flags method _
        binary scan $bytes @[expr {$at + 16}]iuiuiususususu crc csize usize nameLen extraLen commentLen diskStart
        binary scan $bytes @[expr {$at + 42}]iu localAt
        set next [expr {$at + 46 + $nameLen + $extraLen + $commentLen}]
        if {$next > $cdEnd} { Fail CORRUPT "the central directory is truncated" }
        set raw [string range $bytes [expr {$at + 46}] [expr {$at + 45 + $nameLen}]]
        set at $next
        if {$csize == 0xffffffff || $usize == 0xffffffff || $localAt == 0xffffffff
                || $diskStart == 0xffff} {
            Fail ZIP64 "an entry with zip64 sizes"
        }
        if {$diskStart != 0} { Fail UNSUPPORTED "an entry on another disk" }
        if {$nameLen > [dict get $o -max_name]} {
            Fail NAME "a name of $nameLen bytes, over [dict get $o -max_name]"
        }
        set name [Name $raw]
        if {[dict exists $seen $name]} { Fail DUPLICATE "\"$name\" is in the archive twice" }
        dict set seen $name 1
        if {$flags & 0x41} { Fail ENCRYPTED "\"$name\" is encrypted" }
        if {$method ni {0 8}} { Fail UNSUPPORTED "\"$name\" is compressed by method $method" }
        if {$method == 0 && $csize != $usize} {
            Fail CORRUPT "\"$name\" is stored with two sizes, $csize and $usize"
        }
        if {$usize > [dict get $o -max_entry]} {
            Fail TOO_LARGE "\"$name\" is $usize bytes, over [dict get $o -max_entry]"
        }
        incr total $usize
        if {$total > [dict get $o -max_total]} {
            Fail TOO_LARGE "the entries are over [dict get $o -max_total] bytes together"
        }
        # The local header: where the data starts, and the same entry.
        if {$localAt + 30 > $cdOffset} { Fail CORRUPT "\"$name\": its local header is out of the archive" }
        if {[U32 $bytes $localAt] != $SIG_LOCAL} { Fail CORRUPT "\"$name\": no local header" }
        binary scan $bytes @[expr {$localAt + 6}]susu lflags lmethod
        binary scan $bytes @[expr {$localAt + 14}]iuiuiususu lcrc lcsize lusize lnameLen lextraLen
        set data [expr {$localAt + 30 + $lnameLen + $lextraLen}]
        if {$data + $csize > $cdOffset} { Fail CORRUPT "\"$name\": its data runs past the archive" }
        set lname [string range $bytes [expr {$localAt + 30}] [expr {$localAt + 29 + $lnameLen}]]
        if {$lname ne $raw || $lmethod != $method || ($lflags & 0x41)} {
            Fail CORRUPT "\"$name\": its local header is another entry's"
        }
        if {!($lflags & 0x08) && ($lcsize != $csize || $lusize != $usize || $lcrc != $crc)} {
            Fail CORRUPT "\"$name\": its local header and the directory disagree on its sizes"
        }
        lappend spans [list $localAt [expr {$data + $csize}] $name]
        if {[string index $name end] eq "/"} {
            if {$usize != 0} { Fail CORRUPT "the directory \"$name\" has content" }
            continue
        }
        dict set out $name [dict create size $usize csize $csize method $method \
            crc $crc offset $data]
    }
    set end 0
    foreach s [lsort -integer -index 0 $spans] {
        lassign $s from to name
        if {$from < $end} { Fail CORRUPT "\"$name\" overlaps another entry" }
        set end $to
    }
    return $out
}

proc ::tacky::core::zip::extract {bytes entry} {
    variable STEP
    set size [dict get $entry size]
    set csize [dict get $entry csize]
    set at [dict get $entry offset]
    if {$at < 0 || $at + $csize > [string length $bytes]} {
        Fail CORRUPT "the entry's data is not in the bytes given"
    }
    if {[dict get $entry method] == 0} {
        set out [string range $bytes $at [expr {$at + $csize - 1}]]
    } else {
        set s [zlib stream inflate]
        try {
            set out ""
            set got 0
            for {set i 0} {$i < $csize} {incr i $STEP} {
                $s put [string range $bytes [expr {$at + $i}] \
                    [expr {$at + min($i + $STEP, $csize) - 1}]]
                while {1} {
                    set chunk [$s get $STEP]
                    if {$chunk eq ""} break
                    incr got [string length $chunk]
                    if {$got > $size} { Fail BOMB "the entry inflates past its $size bytes" }
                    append out $chunk
                }
            }
            if {![$s eof]} { Fail CORRUPT "the entry's deflate stream is truncated" }
        } trap {TACKY ZIP} {msg opts} {
            return -options $opts $msg
        } on error {msg} {
            Fail CORRUPT "the entry does not inflate: $msg"
        } finally {
            $s close
        }
    }
    if {[string length $out] != $size} {
        Fail CORRUPT "the entry is [string length $out] bytes, not its $size"
    }
    if {[zlib crc32 $out] != [dict get $entry crc]} {
        Fail CORRUPT "the entry's CRC-32 is not its own"
    }
    return $out
}

proc ::tacky::core::zip::files {directory} {
    set out {}
    dict for {name e} $directory { lappend out $name [dict get $e size] }
    return $out
}

proc ::tacky::core::zip::U32 {bytes at} {
    binary scan $bytes @${at}iu v
    if {![info exists v]} { return -1 }
    return $v
}

# A name as the archive writes it, refused rather than mended.
proc ::tacky::core::zip::Name {raw} {
    if {[catch {encoding convertfrom -profile strict utf-8 $raw} name]} {
        Fail NAME "a name that is not UTF-8"
    }
    if {$name eq ""} { Fail NAME "an empty name" }
    if {[regexp {[\x00-\x1f\x7f\\]} $name]} {
        Fail NAME "a name with a control character or a backslash"
    }
    if {[string index $name 0] eq "/" || [regexp {^[A-Za-z]:} $name]} {
        Fail NAME "an absolute name \"$name\""
    }
    set parts [split [string trimright $name /] /]
    if {[string match *// $name]} { Fail NAME "\"$name\" has an empty part" }
    foreach p $parts {
        if {$p in {"" . ..}} { Fail NAME "\"$name\" has a \"$p\" part" }
    }
    return $name
}
