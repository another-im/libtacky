# XEP-0264 thumbnails, as they stand in a stanza or a `data:` URI. Plain
# procs, no state.
#
# The blobs are thumbnails (XEP-0264): published by the one sender that
# cannot inline them (a Jingle offer, jinglefile.tcl; an IQ carries one
# payload) through `$client bob put`, and served, kept and fetched by
# base/bob.tcl (`$client bob put|get|fetch`), loaded before this
# module; a message inlines its <data/> and publishes nothing (bobdata.tcl's
# BobData reads it straight off the stanza). This file keeps only
# is_thumb_mime/thumb_max_bytes/thumb_data_uri/thumb_data_parts below:
# what makes a blob a thumbnail at all, which the bob module's `keep`
# still gates on since every caller of it is one.

# The only thumbnails Tacky handles. A host draws its own from a file already
# downloaded (the bytes `file read` hands it); one that arrives inside the
# message saves the download -- a picture draws before any
# HTTP request exists, so the autofetch policy does not mean a grey box for
# anyone outside the roster, and nothing tells the sender's chosen host our
# address just because a message was rendered.
#
# The bytes ride as XEP-0231 Bits of Binary (`<data xmlns='urn:xmpp:bob'/>`)
# in the same stanza, referenced by a `cid:` URI. We never issue the IQ that
# `cid:` may *also* be fetched with: a thumbnail not already in our hands is
# not worth a round trip, and asking for one tells the sender we read the
# message.

# The most we will take from a sender. A `<data/>` is inline in a stanza that
# is stored forever, so a generous cap is a way to be filled up.
proc thumb_max_bytes {} { return 65536 }

# What may be rendered from a `data:` URI. An allowlist, not a check for
# `image/*`: this string reaches an <img src> in a client, and the set of
# types that are pictures is small and known.
proc is_thumb_mime {mime} {
    return [expr {[string tolower $mime] in
        {image/png image/jpeg image/gif image/webp}}]
}

# The most a data form's XEP-0221 media may be (a CAPTCHA's picture or
# sound, inline as XEP-0231): more than a thumbnail, and still bounded.
proc form_media_max {} { return 1048576 }

# A `data:` URI for base64 that came off the wire, or "" if we will not have
# it: an unusable type, something that is not base64, or one too big. Built
# rather than passed through so a client can render the thumbnail with no
# decoding, no second request and nothing of ours to get wrong.
proc thumb_data_uri {mime b64 {max ""}} {
    if {![is_thumb_mime $mime]} { return "" }
    set clean [string map {" " "" "\n" "" "\r" "" "\t" ""} $b64]
    if {![regexp {^[A-Za-z0-9+/]+={0,2}$} $clean]} { return "" }
    # Four base64 characters are three bytes; checked before decoding so an
    # enormous one is refused rather than decoded to find out.
    if {$max eq ""} { set max [thumb_max_bytes] }
    if {[string length $clean] / 4 * 3 > $max} { return "" }
    return "data:[string tolower $mime];base64,$clean"
}

# The inverse: {mime base64} out of a `data:` URI, or {} if it is not one we
# made. What goes back on the wire as XEP-0231, so it is checked as strictly
# on the way out as on the way in: the size cap too (a host's 70 KB
# thumbnail would make a 95 KB stanza; XEP-0264 5). Never WebP on
# the way out ($outgoing 1): Dino refuses a WebP `data:`
# thumbnail and draws a bare download button, so a
# thumbnail sent to others is JPEG, PNG or GIF, and a WebP one (a host's,
# or one a forward carries on) goes as none; Tacky decodes no picture to
# convert it. $outgoing 0 is a received description's check (linkmeta),
# where WebP is still taken.
proc thumb_data_parts {uri {outgoing 1}} {
    if {![regexp {^data:([^;,]+);base64,([A-Za-z0-9+/]+={0,2})$} $uri -> mime b64]} {
        return {}
    }
    if {![is_thumb_mime $mime]} { return {} }
    if {$outgoing && [string tolower $mime] eq "image/webp"} { return {} }
    if {[string length $b64] / 4 * 3 > [thumb_max_bytes]} { return {} }
    return [list $mime $b64]
}

# The small PNG thumbnail a host may give beside its own (`send_file`'s
# `thumb-png`, since 1.3.0), as {base64 width height}, or {} when it is not
# one: a `data:image/png;base64` URI of at most 8 KiB whose bytes start
# with the PNG signature and an IHDR of at most 64 pixels on either side.
# Dino 0.5 draws only a `data:image/png` thumbnail, the first it can read
# (interop #66), so shares sfs names this one first; Tacky decodes no
# picture to make it from the host's JPEG.
proc thumb_png_parts {uri} {
    if {![regexp {^data:image/png;base64,([A-Za-z0-9+/]+={0,2})$} $uri -> b64]} {
        return {}
    }
    if {[string length $b64] > 10924} { return {} }
    if {[catch {binary decode base64 -strict $b64} bytes]} { return {} }
    if {[string length $bytes] < 24
            || [string range $bytes 0 7] ne "\x89PNG\r\n\x1a\n"
            || [string range $bytes 12 15] ne "IHDR"} {
        return {}
    }
    binary scan [string range $bytes 16 23] IuIu w h
    if {$w < 1 || $h < 1 || $w > 64 || $h > 64} { return {} }
    return [list $b64 $w $h]
}

# The host's PNG (`thumb-png`) as the tiny thumbnail an encrypted share in
# a chat without OMEMO carries (a host's aesgcm:// url; since 1.3.0), as
# thumb_png_parts gives it, or {}: a PNG thumb_png_parts takes, of at most
# 32 pixels a side and 2048 decoded bytes. Such a message carries the
# file's aesgcm:// key in the clear anyway, so a ~1 KB 32 px picture,
# drawn blurred until the file is fetched, tells whoever reads it nothing
# the key does not already give them; the JPEG thumbnail and the hash
# stay out.
proc thumb_tiny_parts {uri} {
    set parts [thumb_png_parts $uri]
    if {![llength $parts]} { return {} }
    lassign $parts b64 w h
    if {$w > 32 || $h > 32} { return {} }
    if {[string length [binary decode base64 $b64]] > 2048} { return {} }
    return $parts
}
