# The thumbnails a host drew of files that came without one, kept so that it
# draws each once; bounded in bytes.
#
# A host draws its own thumbnail from the plaintext (`read`, or a fetch
# of its own) and hands it back with `set_thumbnail`, so that the next
# time the chat is opened, this run or the next, the row draws from
# `get_thumbnail` without decoding the original again, or fetching it
# at all. They are kept as module state `thumbnail` under the source's
# hash, in the account's store: a store encrypted at rest keeps them
# encrypted, `storage lock` closes them with the rest, and nothing
# derived from a picture is written beside the attachments (a scaled
# private photograph is still the photograph). The value is one line,
# "mime width height" (the original's size, so a row reserves its box
# before paint), then the image's bytes; `thumbnail_meta` keeps "size
# stamp" per hash, so the cap is enforced without reading the images.
# Per account at most FILE_THUMB_CACHE_BYTES, the least recently used
# dropped first (a get refreshes a stamp older than FILE_THUMB_REFRESH
# seconds, so reading is not a write each time); one image over
# FILE_THUMB_MAX_BYTES is refused. `uncache` drops it with the file.

tacky::type tacky_file_drawnthumbs {
    option -client -readonly yes
    # The file module.
    option -facade -readonly yes

    variable client
    variable facade

    variable ThumbMeta -array {} ;# array: hash -> {size stamp}, the thumbnails kept
    variable ThumbLoaded 0
    variable ThumbBytes 0
    typevariable FILE_THUMB_MAX_BYTES 262144

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set facade $options(-facade)
    }

    # The meta rows, read once per client into ThumbMeta.
    method ThumbIndex {} {
        if {$ThumbLoaded} return
        array unset ThumbMeta
        set ThumbBytes 0
        foreach {hash value} [[$client store] module_prefix [$client account_id] thumbnail_meta] {
            lassign [encoding convertfrom utf-8 $value] size stamp
            if {![string is wide -strict $size] || ![string is wide -strict $stamp]} continue
            set ThumbMeta($hash) [list $size $stamp]
            incr ThumbBytes $size
        }
        set ThumbLoaded 1
    }

    method ThumbKey {cmd opts} {
        set srcKey [$facade SourceKey [dict get $opts -url] [dict get $opts -path]]
        if {$srcKey eq ""} { error "file $cmd: -url or -path is required" }
        return [$facade UrlHash $srcKey]
    }

    # The ops that forget one thumbnail, the index updated to match.
    method ThumbForget {hash} {
        if {[info exists ThumbMeta($hash)]} {
            incr ThumbBytes -[lindex $ThumbMeta($hash) 0]
            unset ThumbMeta($hash)
        }
        set acc [$client account_id]
        return [list [::tacky::core::storage::op_module_delete $acc thumbnail $hash] \
                     [::tacky::core::storage::op_module_delete $acc thumbnail_meta $hash]]
    }

    method ThumbDrop {hash} {
        $self ThumbIndex
        [$client store] commit [$self ThumbForget $hash]
    }

    method set_thumbnail {args} {
        set opts [dict merge {-url "" -path "" -data "" -mime image/jpeg -width 0 -height 0} $args]
        set hash [$self ThumbKey set_thumbnail $opts]
        set data [dict get $opts -data]
        set mime [dict get $opts -mime]
        set n [string length $data]
        if {$n == 0} { error "file set_thumbnail: -data is empty" }
        if {$n > $FILE_THUMB_MAX_BYTES} {
            error "file set_thumbnail: $n bytes, at most $FILE_THUMB_MAX_BYTES"
        }
        if {![regexp {^image/[A-Za-z0-9.+-]+$} $mime]} {
            error "file set_thumbnail: -mime must be an image type, got \"$mime\""
        }
        foreach o {-width -height} {
            set v [dict get $opts $o]
            if {![string is integer -strict $v] || $v < 0} {
                error "file set_thumbnail: $o must be a non-negative integer"
            }
        }
        $self ThumbIndex
        set ops [$self ThumbForget $hash]
        # Oldest first, until the new one fits. Sorted only when something
        # must go: a sort of the whole index per thumbnail made filling a
        # cache of thousands quadratic.
        if {$ThumbBytes + $n > $::tacky_file::FILE_THUMB_CACHE_BYTES} {
            set order [lsort -integer -index 1 [lmap h [array names ThumbMeta] {
                list $h [lindex $ThumbMeta($h) 1]
            }]]
            foreach entry $order {
                if {$ThumbBytes + $n <= $::tacky_file::FILE_THUMB_CACHE_BYTES} break
                lappend ops {*}[$self ThumbForget [lindex $entry 0]]
            }
        }
        set stamp [tacky::clock seconds]
        set acc [$client account_id]
        set head [encoding convertto utf-8 "$mime [dict get $opts -width] [dict get $opts -height]"]
        lappend ops [::tacky::core::storage::op_module_put $acc thumbnail $hash $head\n$data] \
                    [::tacky::core::storage::op_module_put_text $acc thumbnail_meta $hash "$n $stamp"]
        [$client store] commit $ops
        set ThumbMeta($hash) [list $n $stamp]
        incr ThumbBytes $n
        return
    }

    # {data mime width height}: data '' (and mime '') when none is kept.
    tackymethod get_thumbnail {args} {
        set opts [dict merge {-url "" -path ""} $args]
        set hash [$self ThumbKey get_thumbnail $opts]
        set value [[$client store] module_get [$client account_id] thumbnail $hash]
        set nl [string first \n $value]
        if {$nl < 0} { return [dict create data "" mime "" width 0 height 0] }
        lassign [encoding convertfrom utf-8 [string range $value 0 $nl-1]] mime width height
        $self ThumbIndex
        if {[info exists ThumbMeta($hash)]} {
            lassign $ThumbMeta($hash) size stamp
            set now [tacky::clock seconds]
            if {$now - $stamp > $::tacky_file::FILE_THUMB_REFRESH} {
                [$client store] commit [list [::tacky::core::storage::op_module_put_text \
                    [$client account_id] thumbnail_meta $hash "$size $now"]]
                set ThumbMeta($hash) [list $size $now]
            }
        }
        return [dict create data [string range $value $nl+1 end] mime $mime \
            width $width height $height]
    }
}
namespace eval ::tacky_file_drawnthumbs { namespace path [list ::tacky_file {*}[namespace path]] }
