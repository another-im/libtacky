# The bounded zip reader (tacky/core/zip.tcl, `tacky::core::zip`) over
# archives built here by hand: stored and deflated entries read back, and
# every refusal: a bomb by its declared size, by the entries' sum, by
# inflating past what its directory says and by the number of entries, a
# local header that lies about the directory's sizes, names that climb out
# (`..`, absolute, a drive, a backslash, a NUL) or come twice, the encrypted
# flag, zip64, a method other than store and deflate, truncation and an
# overlap; an archive comment and an empty archive are fine.
package require tcltest
namespace import ::tcltest::*
package require tacky::core::zip

namespace eval ::zt {}

# A zip archive of $entries, each a dict: name, data, method (0 store, 8
# deflate; 8 by default), and overrides of what is written: flags, crc,
# csize, usize (the central record's), lname, lmethod, lcsize, lusize,
# lcrc, lflags (the local header's), raw (the compressed bytes). $opts:
# comment, nHere, nTotal, disk, cdOffset (added to the real one),
# zip64loc (a zip64 end locator before the end record), truncate (cut
# that many bytes off the end).
proc ::zt::zip {entries {opts {}}} {
    set out ""
    set central ""
    foreach e $entries {
        set e [dict merge {method 8 flags 0} $e]
        set data [encoding convertto utf-8 [dict get $e data]]
        if {[dict exists $e bytes]} { set data [dict get $e bytes] }
        set nameB [encoding convertto utf-8 [dict get $e name]]
        if {[dict exists $e nameBytes]} { set nameB [dict get $e nameBytes] }
        set raw [expr {[dict get $e method] == 8 ? [zlib deflate $data] : $data}]
        if {[dict exists $e raw]} { set raw [dict get $e raw] }
        set crc [dict getdef $e crc [zlib crc32 $data]]
        set csize [dict getdef $e csize [string length $raw]]
        set usize [dict getdef $e usize [string length $data]]
        set flags [dict get $e flags]
        set method [dict get $e method]
        set lname [dict getdef $e lname $nameB]
        set at [string length $out]
        append out [binary format isssssiiiss 0x04034b50 20 [dict getdef $e lflags $flags] \
            [dict getdef $e lmethod $method] 0 0 [dict getdef $e lcrc $crc] \
            [dict getdef $e lcsize $csize] [dict getdef $e lusize $usize] \
            [string length $lname] 0] $lname $raw
        append central [binary format issssssiiisssssii 0x02014b50 20 20 $flags $method 0 0 \
            $crc $csize $usize [string length $nameB] 0 0 0 0 0 $at] $nameB
    }
    set cdOffset [string length $out]
    append out $central
    if {[dict getdef $opts zip64loc 0]} {
        append out [binary format iiwi 0x07064b50 0 0 1]
    }
    set n [llength $entries]
    set comment [dict getdef $opts comment ""]
    append out [binary format issssiis 0x06054b50 [dict getdef $opts disk 0] 0 \
        [dict getdef $opts nHere $n] [dict getdef $opts nTotal $n] [string length $central] \
        [expr {$cdOffset + [dict getdef $opts cdOffset 0]}] [string length $comment]] $comment
    set cut [dict getdef $opts truncate 0]
    if {$cut} { set out [string range $out 0 end-$cut] }
    return $out
}

# The errorcode's third word of a call expected to fail, or "ok".
proc ::zt::why {script} {
    if {![catch {uplevel 1 $script} msg opts]} { return ok }
    set code [dict get $opts -errorcode]
    if {[lrange $code 0 1] ne {TACKY ZIP}} { return "other: $code $msg" }
    lindex $code 2
}

proc ::zt::read_all {bytes args} {
    set dir [tacky::core::zip::directory $bytes {*}$args]
    set out {}
    dict for {name e} $dir { lappend out $name [tacky::core::zip::extract $bytes $e] }
    return $out
}

test zip-stored-and-deflated-entries-read-back \
    {a stored and a deflated entry, in a directory, are listed with their sizes in the archive's order and read back as written; the directory itself is not listed} \
    -body {
        set z [::zt::zip [list \
            {name index.html data "<p>hi</p>" method 0} \
            {name js/ data "" method 0} \
            [dict create name js/app.js data [string repeat "let x = 1;\n" 200]] \
            {name manifest.toml data "name = \"Chess\"\n"}]]
        set dir [tacky::core::zip::directory $z]
        list [tacky::core::zip::files $dir] \
            [tacky::core::zip::extract $z [dict get $dir index.html]] \
            [expr {[tacky::core::zip::extract $z [dict get $dir js/app.js]] eq [string repeat "let x = 1;\n" 200]}] \
            [dict get $dir js/app.js method]
    } -result {{index.html 9 js/app.js 2200 manifest.toml 15} <p>hi</p> 1 8}

test zip-a-comment-and-an-empty-archive-are-fine \
    {an archive with a comment after its end record reads as without one; an archive of no entries is an empty directory} \
    -body {
        list [::zt::read_all [::zt::zip {{name a.txt data hello}} {comment "made by hand PK\x05\x06"}]] \
            [tacky::core::zip::directory [::zt::zip {}]]
    } -result {{a.txt hello} {}}

test zip-a-utf8-name-is-kept \
    {a name in UTF-8 is listed as its characters} \
    -body {
        tacky::core::zip::files [tacky::core::zip::directory [::zt::zip {{name "\u00e9t\u00e9/caf\u00e9.png" data x}}]]
    } -result [list "\u00e9t\u00e9/caf\u00e9.png" 1]

test zip-a-bomb-by-declared-size-is-refused-before-inflating \
    {an entry declaring more than the entry bound, or entries whose declared sizes sum past the total bound, are refused by the directory with TOO_LARGE} \
    -body {
        set one [::zt::zip [list [dict create name big.bin data [string repeat \0 2000]]]]
        set two [::zt::zip [list [dict create name a data [string repeat \0 600]] \
            [dict create name b data [string repeat \0 600]]]]
        list [::zt::why { tacky::core::zip::directory $one -max_entry 1000 }] \
            [::zt::why { tacky::core::zip::directory $two -max_total 1000 }] \
            [::zt::why { tacky::core::zip::directory $two -max_total 1200 }]
    } -result {TOO_LARGE TOO_LARGE ok}

test zip-a-real-bomb-is-refused-by-the-default-bounds \
    {17 MiB of zeros, deflated to a few KiB, is over the 16 MiB entry bound; 5 entries of 15 MiB of zeros are over the 64 MiB total} \
    -body {
        set z [zlib deflate [string repeat \0 [expr {17 * 1048576}]] 9]
        set one [::zt::zip [list [dict create name zeros raw $z usize [expr {17 * 1048576}] \
            crc 0 data ""]]]
        set z15 [zlib deflate [string repeat \0 [expr {15 * 1048576}]] 9]
        set five [::zt::zip [lmap n {a b c d e} {
            dict create name $n raw $z15 usize [expr {15 * 1048576}] crc 0 data ""
        }]]
        list [expr {[string length $one] < 65536}] [::zt::why { tacky::core::zip::directory $one }] \
            [::zt::why { tacky::core::zip::directory $five }]
    } -result {1 TOO_LARGE TOO_LARGE}

test zip-an-entry-inflating-past-its-declared-size-is-a-bomb \
    {a deflated entry whose directory says 100 bytes but which inflates to 1 MiB is stopped (BOMB) without inflating it all} \
    -body {
        set big [string repeat A 1048576]
        set z [::zt::zip [list [dict create name a.txt data $big usize 100 lusize 100]]]
        set dir [tacky::core::zip::directory $z]
        ::zt::why { tacky::core::zip::extract $z [dict get $dir a.txt] }
    } -result BOMB

test zip-an-entry-inflating-short-or-to-another-crc-is-corrupt \
    {an entry inflating to fewer bytes than declared, or to bytes whose CRC-32 is not the declared one, is refused CORRUPT} \
    -body {
        set short [::zt::zip [list [dict create name a.txt data hello usize 9 lusize 9]]]
        set crc [::zt::zip [list [dict create name a.txt data hello crc 12345 lcrc 12345]]]
        list [::zt::why { tacky::core::zip::extract $short [dict get [tacky::core::zip::directory $short] a.txt] }] \
            [::zt::why { tacky::core::zip::extract $crc [dict get [tacky::core::zip::directory $crc] a.txt] }]
    } -result {CORRUPT CORRUPT}

test zip-too-many-entries-are-refused \
    {an archive of more entries than the bound is refused TOO_MANY before any record is read; 2001 against the default 2000 too} \
    -body {
        set three [::zt::zip [lmap n {a b c} { dict create name $n data x method 0 }]]
        set many [::zt::zip [lmap n [lsearch -all [lrepeat 2001 x] x] { dict create name f$n data "" method 0 }]]
        list [::zt::why { tacky::core::zip::directory $three -max_entries 2 }] \
            [::zt::why { tacky::core::zip::directory $many }]
    } -result {TOO_MANY TOO_MANY}

test zip-a-local-header-lying-about-the-directory-is-refused \
    {a local header naming other sizes, another CRC, another method or another name than the central record is refused CORRUPT; one deferring its sizes to a data descriptor (flag 3) is believed by the directory} \
    -body {
        set e {name a.txt data hello}
        list [::zt::why { tacky::core::zip::directory [::zt::zip [list [dict merge $e {lusize 999999}]]] }] \
            [::zt::why { tacky::core::zip::directory [::zt::zip [list [dict merge $e {lcsize 3}]]] }] \
            [::zt::why { tacky::core::zip::directory [::zt::zip [list [dict merge $e {lcrc 7}]]] }] \
            [::zt::why { tacky::core::zip::directory [::zt::zip [list [dict merge $e {lmethod 0}]]] }] \
            [::zt::why { tacky::core::zip::directory [::zt::zip [list [dict merge $e {lname b.txt}]]] }] \
            [::zt::read_all [::zt::zip [list [dict merge $e {flags 8 lcsize 0 lusize 0 lcrc 0}]]]]
    } -result {CORRUPT CORRUPT CORRUPT CORRUPT CORRUPT {a.txt hello}}

test zip-names-that-climb-out-are-refused \
    {a name with a .. part, a . part, an empty part, a leading slash, a drive, a backslash, a NUL, a control character, or bytes not UTF-8 is refused NAME, never mended} \
    -body {
        lmap n [list ../evil.js a/../../b ./index.html a//b /etc/passwd C:/x.js "a\\b.js" "a\x00.js" "a\nb" ""] {
            ::zt::why { tacky::core::zip::directory [::zt::zip [list [dict create name $n data x]]] }
        }
    } -result {NAME NAME NAME NAME NAME NAME NAME NAME NAME NAME}

test zip-a-name-not-utf8-or-too-long-is-refused \
    {a name of bytes that are not UTF-8, or longer than the name bound, is refused NAME} \
    -body {
        list [::zt::why { tacky::core::zip::directory [::zt::zip [list [dict create name x nameBytes "a\xff\xfe.js" lname "a\xff\xfe.js" data x]]] }] \
            [::zt::why { tacky::core::zip::directory [::zt::zip [list [dict create name [string repeat a 257] data x]]] }] \
            [::zt::why { tacky::core::zip::directory [::zt::zip [list [dict create name [string repeat a 256] data x]]] }]
    } -result {NAME NAME ok}

test zip-a-name-twice-is-refused \
    {two entries of one name are refused DUPLICATE, whichever comes first} \
    -body {
        ::zt::why { tacky::core::zip::directory [::zt::zip {{name index.html data a} {name index.html data b}}] }
    } -result DUPLICATE

test zip-an-encrypted-entry-is-refused \
    {an entry with the encrypted flag (bit 0), or strong encryption (bit 6), is refused ENCRYPTED} \
    -body {
        list [::zt::why { tacky::core::zip::directory [::zt::zip {{name a data x flags 1}}] }] \
            [::zt::why { tacky::core::zip::directory [::zt::zip {{name a data x flags 64}}] }]
    } -result {ENCRYPTED ENCRYPTED}

test zip-zip64-is-refused \
    {an archive with a zip64 end locator, an end record of zip64 markers, or an entry whose sizes are the zip64 marker, is refused ZIP64} \
    -body {
        list [::zt::why { tacky::core::zip::directory [::zt::zip {{name a data x}} {zip64loc 1}] }] \
            [::zt::why { tacky::core::zip::directory [::zt::zip {{name a data x}} {nHere 65535 nTotal 65535}] }] \
            [::zt::why { tacky::core::zip::directory [::zt::zip {{name a data x usize 4294967295 lusize 4294967295}}] }]
    } -result {ZIP64 ZIP64 ZIP64}

test zip-other-methods-and-disks-are-unsupported \
    {an entry compressed by a method other than store and deflate (bzip2, 12), or an archive over two disks, is refused UNSUPPORTED} \
    -body {
        list [::zt::why { tacky::core::zip::directory [::zt::zip {{name a data x method 12}}] }] \
            [::zt::why { tacky::core::zip::directory [::zt::zip {{name a data x}} {disk 1}] }]
    } -result {UNSUPPORTED UNSUPPORTED}

test zip-a-truncated-archive-is-refused \
    {an archive cut short (its end record gone, or its central directory pointing past its start), or no zip at all, is refused CORRUPT} \
    -body {
        set z [::zt::zip {{name a.txt data hello} {name b.txt data world}}]
        list [::zt::why { tacky::core::zip::directory [string range $z 0 end-5] }] \
            [::zt::why { tacky::core::zip::directory [::zt::zip {{name a data x}} {cdOffset 40}] }] \
            [::zt::why { tacky::core::zip::directory [::zt::zip {{name a data x}} {cdOffset -5}] }] \
            [::zt::why { tacky::core::zip::directory "not a zip at all" }] \
            [::zt::why { tacky::core::zip::directory "" }]
    } -result {CORRUPT CORRUPT CORRUPT CORRUPT CORRUPT}

test zip-overlapping-entries-are-refused \
    {an entry whose data holds the next entry's local header and data (an overlap bomb, two names over one span) is refused CORRUPT} \
    -body {
        # b.txt's local header and data, which a.txt claims as its own data.
        set b [binary format isssssiiiss 0x04034b50 20 0 0 0 0 [zlib crc32 world] 5 5 5 0]b.txtworld
        set a [binary format isssssiiiss 0x04034b50 20 0 0 0 0 [zlib crc32 $b] \
            [string length $b] [string length $b] 5 0]a.txt$b
        set cd ""
        foreach {name crc size at} [list a.txt [zlib crc32 $b] [string length $b] 0 \
                b.txt [zlib crc32 world] 5 35] {
            append cd [binary format issssssiiisssssii 0x02014b50 20 20 0 0 0 0 \
                $crc $size $size 5 0 0 0 0 0 $at] $name
        }
        set z $a$cd[binary format issssiis 0x06054b50 0 0 2 2 [string length $cd] [string length $a] 0]
        ::zt::why { tacky::core::zip::directory $z }
    } -result CORRUPT

test zip-an-archive-over-the-bound-is-refused-unread \
    {an archive longer than the archive bound is refused TOO_LARGE} \
    -body {
        set z [::zt::zip {{name a.txt data hello}}]
        ::zt::why { tacky::core::zip::directory $z -max_archive 20 }
    } -result TOO_LARGE

test zip-extract-reads-from-the-entrys-own-range \
    {extract given just the entry's data, its offset made 0, reads it as from the whole archive} \
    -body {
        set z [::zt::zip [list [dict create name a.txt data [string repeat "abc" 1000]]]]
        set e [dict get [tacky::core::zip::directory $z] a.txt]
        set part [string range $z [dict get $e offset] [expr {[dict get $e offset] + [dict get $e csize] - 1}]]
        expr {[tacky::core::zip::extract $part [dict replace $e offset 0]] eq [string repeat "abc" 1000]}
    } -result 1

test zip-a-bad-option-is-an-error \
    {an unknown option or a value that is no count is a TCL VALUE error} \
    -body {
        list [catch {tacky::core::zip::directory "" -max_files 3} m1 o1] [dict get $o1 -errorcode] \
            [catch {tacky::core::zip::directory "" -max_entry -1} m2 o2] [dict get $o2 -errorcode]
    } -result {1 {TCL VALUE} 1 {TCL VALUE}}

cleanupTests
