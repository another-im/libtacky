# The names of files: a url's, a sender's made safe to show, a user's made
# safe to store, the kind and the type an extension says, and the name an
# encrypted file's upload slot is asked under. Plain procs, no state.

# Filename component of a URL, with query/fragment stripped.
proc attachment_basename {url} {
    set bare [lindex [split $url "?#"] 0]
    return [file tail $bare]
}

# The sender's filename, safe to show: controls and bidi overrides are stripped,
# since in a label they hide the real extension. The url keeps the wire bytes.
proc attachment_display_name {url} {
    regsub -all {[\u0000-\u001f\u007f-\u009f\u200e\u200f\u202a-\u202e\u2066-\u2069]} \
        [attachment_basename $url] "" name
    return $name
}

# The filename at the end of a URL as its sender wrote it: an upload service
# percent-encodes a name that is not ASCII (Prosody and ejabberd both do), so
# a share with no <file><name/> of its own would show "%D0%A4%D0%BE.jpg".
# Decoded when the escapes are UTF-8, then made safe to show as any
# name is; left as it is otherwise.
proc attachment_url_name {url} {
    set raw [attachment_basename $url]
    if {[string first % $raw] >= 0 && [regexp {^[\x21-\x7e]*$} $raw]} {
        set bytes ""
        foreach piece [regexp -all -inline {%[0-9A-Fa-f]{2}|[^%]+|%} $raw] {
            if {[string length $piece] == 3 && [string index $piece 0] eq "%"} {
                append bytes [binary format H2 [string range $piece 1 2]]
            } else {
                append bytes $piece
            }
        }
        if {![catch {encoding convertfrom -profile strict utf-8 $bytes} dec]} {
            return [attachment_file_name $dec]
        }
    }
    return [attachment_display_name $raw]
}

# A filename a user chose, kept as it is -- letters of any script
# included -- with
# only what is unsafe in a name taken out: control and bidi characters
# (attachment_display_name's), anything up to a path separator, leading dots
# (no "..", no hidden file), and the bytes past $max of UTF-8, cut on a
# character boundary from the stem so the extension stays. "" when nothing
# is left.
proc attachment_file_name {name {max 240}} {
    regsub -all {[\u0000-\u001f\u007f-\u009f\u200e\u200f\u202a-\u202e\u2066-\u2069]} $name "" name
    set name [lindex [split $name "/\\"] end]
    set name [string trimleft [string trim $name] .]
    if {[string length [encoding convertto utf-8 $name]] <= $max} { return $name }
    set ext [file extension $name]
    if {[string length [encoding convertto utf-8 $ext]] > 16} { set ext "" }
    set stem [string range $name 0 end-[string length $ext]]
    set room [expr {$max - [string length [encoding convertto utf-8 $ext]]}]
    while {$stem ne "" && [string length [encoding convertto utf-8 $stem]] > $room} {
        set stem [string range $stem 0 end-1]
    }
    return [string trimright $stem .]$ext
}

# image (renderable inline) vs file (chip with open/save).
proc attachment_kind {nameOrUrl} {
    set ext [string tolower [file extension [attachment_basename $nameOrUrl]]]
    if {$ext in {.png .jpg .jpeg .gif .webp .bmp}} { return image }
    return file
}

# The {name type} an encrypted file's upload slot asks for (XEP-0363
# filename and content-type). $how 1: 16 random hex digits with no
# extension, and application/octet-stream -- for a message of OMEMO 2
# alone, whose envelope carries the real name, type and size (XEP-0446).
# $how `name`: the random digits with the extension of $name (lowercased,
# 1 to 10 letters or digits; none otherwise) and the type $mime (the name's
# when empty) -- for a message a device reads under OMEMO 0.3, which seals
# the body alone, so its readers have only the url: Conversations and Gajim
# tell a picture by the url's extension and the type served. The server
# then learns the file's kind, never its name.
proc upload_hidden_slot {{how 1} {name ""} {mime ""}} {
    set hex ""
    foreach rng {::tacky::crypto::random ::tacky::omemo::random} {
        if {![catch {binary encode hex [$rng 8]} hex]} break
        set hex ""
    }
    if {$hex eq ""} {
        set hex [format %08x%08x [expr {int(rand() * 0xffffffff)}] \
            [expr {int(rand() * 0xffffffff)}]]
    }
    if {$how ne "name"} { return [list $hex application/octet-stream] }
    set ext [string tolower [file extension [attachment_file_name $name]]]
    if {![regexp {^\.[a-z0-9]{1,10}$} $ext]} { set ext "" }
    if {$mime eq ""} { set mime [attachment_mime $name] }
    return [list $hex$ext $mime]
}

proc attachment_mime {name} {
    switch -- [string tolower [file extension $name]] {
        .png        { return image/png }
        .jpg - .jpeg { return image/jpeg }
        .gif        { return image/gif }
        .webp       { return image/webp }
        .bmp        { return image/bmp }
        .pdf        { return application/pdf }
        .txt        { return text/plain }
        .mp4        { return video/mp4 }
        .webm       { return video/webm }
        .mp3        { return audio/mpeg }
        .ogg - .oga { return audio/ogg }
        .opus       { return audio/ogg }
        .m4a        { return audio/mp4 }
        .aac        { return audio/aac }
        .wav        { return audio/wav }
        .xdc        { return application/webxdc+zip }

        default     { return application/octet-stream }
    }
}
