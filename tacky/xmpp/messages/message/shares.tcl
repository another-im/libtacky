if 0 {
    tacky_message_shares - how a file is told of in a message: the message
    module's part `shares`. The upload itself is files/; what an incoming
    share says is read in content/.

    In the clear a file's url is the body and an OOB, and beside them the
    share stands twice, as XEP-0385 (SIMS) and as XEP-0447, with its
    thumbnail's bytes (XEP-0231). Inside an envelope it is one XEP-0447 whose
    source is encrypted (XEP-0448). Beside a 0.3 ciphertext, or an encrypted
    file's url in a chat in the clear, there is its metadata at most, and
    that by a setting: never a key, a hash or a picture of any size.

    The face:
      sims SHARE              the SIMS reference and the thumbnail's data
      simsBare SHARE ?META? ?TINY?  the metadata alone
      mayTell                 whether the setting lets it go beside
      sfs SHARE ?ENC? ?SOURCES? ?DATATHUMB?   the XEP-0447 node
      sealed SHARE            what goes inside an envelope
      direct SHARE            a file sent directly (XEP-0358)
      esfs URL                an aesgcm:// url as an XEP-0448 source
      thumb SHARE             {cid type data} of a thumbnail we may send
      hash SHARE              the file's sha-256, read if it is here
      withHash CHAT ROW SHARE the share with the hash its sender told

    A share is the dict of a row's attachment.
}

tacky::type tacky_message_shares {
    option -client -readonly yes
    option -message -readonly yes
    option -store -readonly yes

    variable client
    variable message
    variable store

    constructor {args} {
        $self configurelist $args
        set client $options(-client)
        set message $options(-message)
        set store $options(-store)
    }

    # The SIMS <reference> and, when there is a thumbnail, the XEP-0231 <data/>
    # carrying its bytes -- as a list of ready-made nodes for the caller to
    # insert with `j #as-is`.
    #
    # The thumbnail is re-checked here rather than trusted from the row: this
    # is the last point before a wire, and `thumb_data_parts` refuses anything
    # that is not base64 of a type we would have rendered ourselves.
    method sims {share} {
        set share [dict merge {thumb "" thumb_width 0 thumb_height 0 desc ""} $share]
        lassign [$self thumb $share] cid tMime tData
        set url  [dict get $share url]
        set name [dict get $share name]
        set mime [dict get $share mime]
        set size [dict get $share size]
        set desc [dict get $share desc]
        # XEP-0385 4.1: the file's hash, the one `sfs` carries (interop
        # C13), and its description.
        set hashNodes [$self Hashes $share]
        set nodes [list [j reference -ns urn:xmpp:reference:0 -type data {
            j media-sharing -ns urn:xmpp:sims:1 {
                j file -ns urn:xmpp:jingle:apps:file-transfer:5 {
                    if {$mime ne ""} { j media-type -body $mime }
                    if {$name ne ""} { j name -body $name }
                    if {[string is entier -strict $size]} { j size -body $size }
                    if {$desc ne ""} { j desc -body $desc }
                    foreach n $hashNodes { j #as-is $n }
                    if {$cid ne ""} {
                        # width/height are optional in XEP-0264, so a sender
                        # that did not measure says nothing rather than 0.
                        set dims {}
                        foreach {opt key} {-width thumb_width -height thumb_height} {
                            set v [dict get $share $key]
                            if {[string is entier -strict $v] && $v > 0} {
                                lappend dims $opt $v
                            }
                        }
                        j thumbnail -ns urn:xmpp:thumbs:1 -uri "cid:$cid" \
                            -media-type $tMime {*}$dims
                    }
                    if {[dict getdef $share kind ""] eq "animation"} { j #as-is [AnimationNode] }
                }
                j sources {
                    j reference -ns urn:xmpp:reference:0 -type data -uri $url
                }
            }
        }]]
        if {$cid ne ""} {
            lappend nodes [j data -ns urn:xmpp:bob -cid $cid -type $tMime -body $tData]
        }
        return $nodes
    }

    # $meta 0 leaves the metadata out (an encrypted share in the clear
    # with legacy_file_metadata off). $tiny, a {base64 width height} of
    # thumb_tiny_parts, adds that PNG inline as the <file/>'s XEP-0264
    # thumbnail, with the original's XEP-0446 <width/> and <height/> when
    # the share knows them, so a reader draws the blurred preview in the
    # bubble's real box: only for an aesgcm:// share sent in a
    # chat without OMEMO, whose key is in the clear beside it.
    method simsBare {share {meta 1} {tiny {}}} {
        set share [dict merge {url "" name "" mime "" size "" duration 0 kind "" \
            width 0 height 0} $share]
        set name [dict get $share name]
        set mime [dict get $share mime]
        set size [dict get $share size]
        set duration [expr {[dict get $share kind] in {voice video_note} ? [dict get $share duration] : 0}]
        return [j reference -ns urn:xmpp:reference:0 -type data {
            j media-sharing -ns urn:xmpp:sims:1 {
                j file -ns urn:xmpp:jingle:apps:file-transfer:5 {
                    if {$meta} {
                        if {$mime ne ""} { j media-type -body $mime }
                        if {$name ne ""} { j name -body $name }
                        if {[string is entier -strict $size]} { j size -body $size }
                        if {[string is entier -strict $duration] && $duration > 0} {
                            j length -body $duration
                        }
                    }
                    if {[llength $tiny]} {
                        foreach key {width height} {
                            set v [dict get $share $key]
                            if {[string is entier -strict $v] && $v > 0} { j $key -body $v }
                        }
                        lassign $tiny pngB64 pngW pngH
                        j thumbnail -ns urn:xmpp:thumbs:1 -uri "data:image/png;base64,$pngB64" \
                            -media-type image/png -width $pngW -height $pngH
                    }
                    if {$meta && [dict get $share kind] eq "animation"} { j #as-is [AnimationNode] }
                }
            }
        }]
    }

    # The share's metadata beside a legacy ciphertext (compose.tcl
    # ShareBeside): XEP-0385 with the name, the size, the media type and
    # a note's <length/>, and nothing else -- no thumbnail (its bytes would
    # be the picture in clear; a share in the clear's tiny PNG, $tiny below,
    # aside), no <sources/> (the source is the aesgcm://
    # body the ratchet covers; ExtractSimsAttachments takes it from there).
    # SIMS rather than XEP-0447 because a reader of that XEP treats any
    # <file-sharing/> as the share and, finding no source, shows nothing but
    # the body's text (Dino).
    #
    # SIMS has no disposition, and our reader takes a sourceless SIMS that
    # carries a <length/> as a note (ExtractSimsAttachments). So the length
    # goes only with a note: a clip or a song sent with its running time
    # (the hosts measure every video's) would otherwise come back to our
    # own readers as a video note or a voice note.
    # The installation setting legacy_file_metadata (compose.tcl
    # ShareBeside): "1" puts an uploaded share's metadata beside a
    # legacy ciphertext; unset or anything else keeps it back.
    method mayTell {} {
        set v ""
        catch {set v [tacky_setting_get $client legacy_file_metadata 0]}
        expr {$v eq "1"}
    }

    # XEP-0447 <file-sharing/>: XEP-0446 metadata -- media type, name, size,
    # the sha-256 when the file is ours to read (XEP-0300, base64), the
    # thumbnail by cid -- and one source: the url as <url-data/> (XEP-0103),
    # or, when $encrypted is a node, that XEP-0448 <encrypted/> in its place.
    # The thumbnail's bytes are not here: the caller that put the <data/>
    # beside SIMS already has them on the stanza, and the encrypted caller
    # adds its own inside the envelope. $withSources 0 leaves the
    # <sources/> out: the share beside a legacy ciphertext, whose source is
    # the body (compose.tcl ShareBeside). $dataThumb 1 names
    # the thumbnail a second time, inline as a data: URI when it is small
    # (an album announcement's, an upload's in the clear or sealed).
    method sfs {share {encrypted ""} {withSources 1} {dataThumb 0}} {
        set share [dict merge {thumb_width 0 thumb_height 0 kind "" type file path "" \
            url "" name "" mime "" size "" duration 0 date 0 desc "" width 0 height 0 \
            sfs_id ""} $share]
        lassign [$self thumb $share] cid tMime
        set url  [dict get $share url]
        set name [dict get $share name]
        set mime [dict get $share mime]
        set size [dict get $share size]
        set hashNodes [$self Hashes $share]
        # The thumbnail inline as well, when it is small: at most 16 KiB
        # (21848 base64 characters), the cap MergeThumbnail reads with. An
        # album announcement's (anotherim-desktop reads data: URIs only) and,
        # an upload's share in the clear and inside the OMEMO 2
        # envelope: Dino and Kaidan draw a data: thumbnail and no cid: one.
        set dataUri ""
        if {$dataThumb} {
            lassign [thumb_data_parts [dict getdef $share thumb ""]] dMime dData
            if {$dData ne "" && [string length $dData] <= 21848} {
                set dataUri "data:$dMime;base64,$dData"
            }
        }
        # XEP-0264's optional width and height, for either thumbnail.
        set dims {}
        foreach {opt key} {-width thumb_width -height thumb_height} {
            set v [dict get $share $key]
            if {[string is entier -strict $v] && $v > 0} { lappend dims $opt $v }
        }
        # The host's small PNG (thumb_png, thumb_png_parts) first, wherever
        # this share names a thumbnail at all: Dino 0.5 draws only a
        # data:image/png one, the first it reads (interop #66). Never where
        # no JPEG thumbnail goes: an aesgcm:// share in the clear carries
        # only a tiny PNG, in SIMS (compose wire, simsBare).
        set png {}
        if {$cid ne ""} {
            set png [thumb_png_parts [dict getdef $share thumb_png ""]]
        }
        # `inline` is what a reader draws in place -- a picture, a voice or
        # video note -- and `attachment` a file it offers to save.
        set inline [expr {[dict get $share type] eq "image" \
            || [dict get $share kind] in {voice video_note}}]
        set disposition [expr {$inline ? "inline" : "attachment"}]
        # XEP-0447's id: what a later <sources/> for this file names
        # (SendLateSources, and a reader's ParseLateSources).
        set idAttr [expr {[dict get $share sfs_id] ne "" ? [list -id [dict get $share sfs_id]] : {}}]
        return [j file-sharing -ns urn:xmpp:sfs:0 -disposition $disposition {*}$idAttr {
            j file -ns urn:xmpp:file:metadata:0 {
                if {$mime ne ""} { j media-type -body $mime }
                if {$name ne ""} { j name -body $name }
                # XEP-0446: the file's date (XEP-0082), its description, and
                # an image's or a video's size in pixels, when known.
                set date [dict get $share date]
                if {[string is entier -strict $date] && $date > 0} {
                    j date -body [clock format $date -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
                }
                if {[dict get $share desc] ne ""} { j desc -body [dict get $share desc] }
                foreach key {width height} {
                    set v [dict get $share $key]
                    if {[string is entier -strict $v] && $v > 0} { j $key -body $v }
                }
                if {[string is entier -strict $size]} { j size -body $size }
                # XEP-0446 <length/>: a note's or a clip's running time in
                # milliseconds, so a reader draws a player with its length
                # before fetching anything (`ExtractSfsAttachments` reads it).
                set duration [dict get $share duration]
                if {[string is entier -strict $duration] && $duration > 0} {
                    j length -body $duration
                }
                foreach n $hashNodes { j #as-is $n }
                if {[llength $png]} {
                    lassign $png pngB64 pngW pngH
                    j thumbnail -ns urn:xmpp:thumbs:1 -uri "data:image/png;base64,$pngB64" \
                        -media-type image/png -width $pngW -height $pngH
                }
                if {$cid ne ""} {
                    j thumbnail -ns urn:xmpp:thumbs:1 -uri "cid:$cid" \
                        -media-type $tMime {*}$dims
                }
                if {$dataUri ne ""} {
                    j thumbnail -ns urn:xmpp:thumbs:1 -uri $dataUri \
                        -media-type $dMime {*}$dims
                }
                if {[dict get $share kind] eq "animation"} { j #as-is [AnimationNode] }
            }
            # A directly sent file's one source is its Jingle session
            # (XEP-0447 §2.1's <jinglepub/>): its bytes went to one device.
            if {$withSources && [dict getdef $share p2p 0]} {
                j sources { j #as-is [jinglepub_node $share] }
            } elseif {$withSources} {
                j sources {
                    if {$encrypted ne ""} {
                        j #as-is $encrypted
                    } else {
                        j url-data -ns http://jabber.org/protocol/url-data -target $url
                    }
                }
            }
        }]
    }

    # What rides inside the OMEMO 2 envelope beside the aesgcm:// body: the
    # XEP-0447 share with its XEP-0448 source, and the thumbnail's bytes --
    # encrypted with the rest, so nothing of the picture is in the clear.
    # {} for a share that is not an aesgcm:// one, which has no key to carry
    # (a forward of one into an OMEMO chat describes it itself: ForwardWire).
    method sealed {share} {
        if {[dict getdef $share p2p 0]} {
            return [$self direct $share]
        }
        set enc [$self esfs [dict get $share url]]
        if {$enc eq ""} { return {} }
        set nodes [list [$self sfs $share $enc 1 1]]
        lassign [$self thumb $share] cid tMime tData
        if {$cid ne ""} {
            lappend nodes [j data -ns urn:xmpp:bob -cid $cid -type $tMime -body $tData]
        }
        return $nodes
    }

    # A direct file's share (XEP-0447 with its <jinglepub/> source) and,
    # when it has a thumbnail, the XEP-0231 <data/> with its bytes, as an
    # uploaded share's stanza carries them: in the clear in a plain chat,
    # inside the OMEMO 2 envelope in an encrypted one, where they are the
    # only way the picture reaches a JET receiver (whose session-initiate
    # names no thumbnail, the description crossing the server in clear).
    method direct {share} {
        set nodes [list [$self sfs $share]]
        lassign [$self thumb $share] cid tMime tData
        if {$cid ne ""} {
            lappend nodes [j data -ns urn:xmpp:bob -cid $cid -type $tMime -body $tData]
        }
        return $nodes
    }

    # XEP-0448: the <encrypted/> source for a share whose url is aesgcm://
    # -- the key and iv in its fragment become base64 children, the https
    # form of the url the inner source. "" for any other url.
    # An aescbc:// url (a Kaidan share forwarded, file.tcl) goes back out as
    # the aes-256-cbc-pkcs7 source it came as.
    method esfs {aesgcmUrl} {
        set cipher urn:xmpp:ciphers:aes-256-gcm-nopadding:0
        set parsed [aesgcm_parse $aesgcmUrl]
        if {$parsed eq ""} {
            set parsed [aescbc_parse $aesgcmUrl]
            set cipher urn:xmpp:ciphers:aes-256-cbc-pkcs7:0
        }
        if {$parsed eq ""} { return "" }
        lassign $parsed httpsUrl iv key
        set keyB64 [binary encode base64 $key]
        set ivB64  [binary encode base64 $iv]
        return [j encrypted -ns urn:xmpp:esfs:0 -cipher $cipher {
            j key -body $keyB64
            j iv -body $ivB64
            j sources -ns urn:xmpp:sfs:0 {
                j url-data -ns http://jabber.org/protocol/url-data -target $httpsUrl
            }
        }]
    }

    # The XEP-0264 thumbnail a share carries, as {cid mime base64}, or {} when
    # it has none or nothing we would render (thumb_data_parts refuses the
    # rest). Re-checked here rather than trusted from the row: this is the
    # last point before a wire.
    method thumb {share} {
        set share [dict merge {thumb ""} $share]
        lassign [thumb_data_parts [dict get $share thumb]] tMime tData
        if {$tData eq ""} { return {} }
        return [list [::tacky::bob::cid [binary decode base64 $tData]] $tMime $tData]
    }

    # A share's sha-256 (base64): the hash the send took (an album's, a
    # host's for a url file), else the file's own when it is ours to read,
    # else "" (XEP-0447 allows a share without one).
    method hash {share} {
        set hash [dict getdef $share sha256 ""]
        set path [dict getdef $share path ""]
        if {$hash eq "" && $path ne "" && [file isfile $path]} {
            catch { set hash [sha256_file_b64 $path] }
        }
        return $hash
    }

    # A share of $row about to be forwarded, with the hash the forward tells:
    # XEP-0448 wants one with an encrypted file, and the row of a file
    # received carries none (ExpectAttachmentHashes keeps them with the file
    # module). Its own when it has one, else what the file module knows or
    # reads once of the file here (ForwardHashes); kept on the forward's row, so a
    # retry and a forward of it say the same.
    method withHash {chatJid row share} {
        set url [dict get $share url]
        if {![is_remote_attachment_url $url]} { return $share }
        if {[dict getdef $share sha256 ""] ne ""} { return $share }
        set path [dict getdef $share path ""]
        set from [HashAuthorKey $chatJid [dict get $row from_jid] [dict getdef $row occupant_id ""]]
        set pairs [$client file ForwardHashes $url $from $path]
        if {[lindex $pairs 0 0] eq "sha-256"} {
            dict set share sha256 [lindex $pairs 0 1]
        } elseif {[llength $pairs]} {
            dict set share hashes $pairs
        } elseif {[dict exists $share hashes]} {
            # What the row was forwarded with, less what failed since.
            set failed [$client file FailedHashes $url]
            dict set share hashes [lmap p [dict get $share hashes] {
                if {$p in $failed} continue
                set p
            }]
        }
        return $share
    }

    # The <hash/>es (XEP-0300) of a share's <file/>: its sha-256, else those
    # a forward passes on from the original share (`hashes`, {algo base64}
    # pairs: withHash).
    method Hashes {share} {
        set hash [$self hash $share]
        set pairs [if {$hash ne ""} {list [list sha-256 $hash]} else {dict getdef $share hashes {}}]
        return [lmap p $pairs {
            j hash -ns urn:xmpp:hashes:2 -algo [lindex $p 0] -body [lindex $p 1]
        }]
    }
}
# The module's own procs by their bare names, as its methods call them.
namespace eval ::tacky_message_shares { namespace path [list ::tacky_message {*}[namespace path]] }
