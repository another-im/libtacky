# https://ns.another.im/animation/0: a GIF, or a clip drawn as one. It is
# read with the rest of the <file/> (filemetadata.tcl MergeFileMetadata).

# https://ns.another.im/animation/0 (docs/protocol/animation-0.md, written since
# 1.3.0): the hint in a share's <file/> that the clip is drawn playing,
# muted and looping. The media type an animation send goes as: the path's
# own when its extension names one, else the host's -mime, else the name's
# (or the url's); an error in words when that is no GIF, WebM or MP4, or
# when the file is also a note (KIND). Nothing is converted.
proc AnimationMime {path url name mime kind} {
    if {$kind ni {"" animation}} {
        error "an animation cannot also be a $kind"
    }
    set m ""
    if {$path ne ""} { set m [attachment_mime $path] }
    if {$m in {"" application/octet-stream}} { set m [string tolower [string trim $mime]] }
    if {$m eq ""} {
        set m [attachment_mime [if {$name ne ""} {string cat $name} else {attachment_url_name $url}]]
    }
    if {$m ni {image/gif video/webm video/mp4}} {
        error "an animation is a GIF, WebM or MP4 file, not $m"
    }
    return $m
}

# Whether an album file (send_album's dict) asks to go as an animation.
proc AlbumAnimation {f} {
    set v [dict getdef $f animation 0]
    expr {[string is true -strict $v] && $v}
}

proc AnimationNode {} {
    j animation -ns https://ns.another.im/animation/0
}
