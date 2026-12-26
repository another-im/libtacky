# XEP-0447 Stateless file sharing: a <file-sharing/> read into an attachment,
# with the sources it can be had from (XEP-0448's encrypted ones by urls.tcl's
# esfs_url), and the ids a later <sources/> names it by. An album of ours is
# files/albums.tcl's, its sources files/followups.tcl's.

# XEP-0447 Stateless File Sharing: a <file-sharing/> carrying XEP-0446
# metadata and the <sources/> it can be had from -- a plain
# <url-data target=.../> (XEP-0103), or under XEP-0448 an <encrypted/> with
# the key, the iv and its own sources, which becomes the aesgcm:// url the
# download path already knows how to open (urls.tcl's esfs_url). Several
# <file-sharing/> children are several attachments. A share with no source we
# would fetch is not an attachment, as for SIMS below.
#
# In an OMEMO 2 message the share rides inside the SCE envelope and reaches
# here on the synthesised plaintext stanza (omemo.tcl's SynthesisePlain keeps
# the envelope's other children), which is the only place a XEP-0448 key may
# legitimately appear. Under the legacy profile it rides beside the
# ciphertext with no source of its own: $body, the aesgcm:// url the ratchet
# covered, is its source (compose.tcl ShareBeside).
proc ExtractSfsAttachments {msgNode {body ""}} {
    set atts {}
    # A file sent directly to one device: a share whose source is its
    # Jingle session (XEP-0447 §2.1, XEP-0358's <jinglepub/>). It is an
    # attachment with no url -- the bytes are on the device the session went
    # to, or nowhere here. The older form, a share with no source beside a
    # <p2p xmlns='https://ns.another.im/p2p/0' sid/> (written until 1.0.8),
    # is not read since 1.4.0: the <p2p/> is an unknown element.
    set author [xsearch $msgNode -get @from]
    if {$author ne "" && [jid valid $author]} { set author [jid bare $author] } else { set author "" }
    set body [string trim $body]
    xsearch $msgNode file-sharing -ns urn:xmpp:sfs:0 -script fs {
        set p2pSid ""
        set p2pFrom ""
        lassign [jinglepub_of [xsearch $fs sources -get node]] pubSid pubFrom
        # A session is offered by the share's own author, or by none: a
        # <jinglepub/> naming another account's device would have our
        # file land under this message from whoever that is.
        if {$pubSid ne "" && ($author eq "" || $pubFrom eq ""
                || [jid norm [jid bare $pubFrom]] eq [jid norm $author])} {
            set p2pSid $pubSid
            set p2pFrom $pubFrom
        }
        set url ""
        foreach target [xsearch $fs sources url-data -gather @target] {
            if {[is_remote_attachment_url $target]} {
                set url $target
                break
            }
            # A file a carrier opened ("Carriers") is at rest under a p2p:
            # url already; off the wire one names nothing.
            if {[dict exists $msgNode carrier_files] && [is_p2p_url $target]} {
                set url $target
                break
            }
        }
        # A XEP-0448 source we cannot open (a cipher this build does not
        # read, a key or iv of the wrong size, no https source) still makes
        # the share an attachment: its name, size and hashes,
        # no url, `unreadable` saying why. The share's OOB or body url is the
        # ciphertext's, which offered as a plain file would download as
        # noise named after the url, so it is never taken
        # in its place.
        set unreadable ""
        if {$url eq ""} {
            set encs [xsearch $fs sources encrypted -ns urn:xmpp:esfs:0]
            foreach enc $encs {
                set url [esfs_url $enc]
                if {$url ne ""} break
            }
            if {$url eq "" && [llength $encs]} {
                set unreadable [expr {[lsearch -exact [lmap e $encs { esfs_cipher_known $e }] 1] >= 0
                    ? "source" : "cipher"}]
            }
        }
        if {$url eq "" && [llength [xsearch $fs sources]] == 0 && ![dict exists $msgNode carrier_files]
                && ([is_aesgcm_url $body] || [is_remote_attachment_url $body])} {
            set url $body
        }
        # A share with no <sources/> yet but an id (XEP-0447 §4.2) is an
        # attachment whose url a later <sources/> brings (ParseLateSources).
        # One whose <sources/> name nothing we fetch is no attachment, and
        # leaves the SIMS, OOB or body url beside it in charge.
        set pending [expr {$url eq "" && $p2pSid eq "" && [xsearch $fs -get @id] ne ""
                           && [llength [xsearch $fs sources]] == 0}]
        if {$url eq "" && $p2pSid eq "" && !$pending && $unreadable eq ""} continue
        if {$url ne ""} {
            set att [attachment_dict $url]
        } else {
            set att [attachment_dict [xsearch $fs file name -get body]]
            dict set att url ""
            if {$p2pSid ne ""} {
                dict set att p2p 1
                dict set att p2p_sid $p2pSid
                if {$p2pFrom ne ""} { dict set att p2p_from $p2pFrom }
            } elseif {$unreadable ne ""} {
                dict set att unreadable $unreadable
            }
        }
        set att [MergeShareFile $att $fs]
        set sfsId [xsearch $fs -get @id]
        if {$sfsId ne ""} { dict set att sfs_id $sfsId }
        # XEP-0446's <hash/>, peer data the download checks the file
        # against (ParseMessage hands it to the file module).
        set hashes [hash_nodes [xsearch $fs file -get node]]
        if {[llength $hashes] && ([dict get $att url] ne "" || $sfsId ne "")} {
            dict set att hashes $hashes
        }
        set att [MergeMediaKind $att [xsearch $fs file length -get body] \
            [xsearch $fs -get @disposition]]
        if {[dict exists $fs outside]} { dict set att outside 1 }
        # The thumbnail sits on <file/> as it does in SIMS, and $fs has that
        # child where MergeThumbnail looks for it.
        lappend atts [MergeThumbnail $msgNode $fs $att bobs]
    }
    return $atts
}

# The url a XEP-0447 <sources/> element names: the first http(s) <url-data/>,
# else the aesgcm:// form of a XEP-0448 <encrypted/> one; "" for none.
proc sfs_source_url {sourcesNode} {
    foreach target [xsearch $sourcesNode url-data -gather @target] {
        if {[is_remote_attachment_url $target]} { return $target }
    }
    foreach enc [xsearch $sourcesNode encrypted -ns urn:xmpp:esfs:0] {
        set url [esfs_url $enc]
        if {$url ne ""} { return $url }
    }
    return ""
}

# The file module's key for the hashes of a share that has no url yet: its
# chat, its author (as a row's from_jid names it) and its XEP-0447 id.
proc sfs_hash_key {chatJid author sfsId} {
    return "sfs:$chatJid|$author|$sfsId"
}

# A fresh XEP-0447 file-sharing id.
proc sfs_new_id {} {
    if {[catch {binary encode hex [::tacky::omemo::random 8]} id]} {
        set id [format %08x%08x [expr {int(rand() * 0xffffffff)}] [clock clicks]]
    }
    return sfs-$id
}

# A source message of an album in the clear (XEP-0447 4.2), $src {id url ref
# sfs_id}: attached to the announcement, the link of one of its files. Whether
# the link may be told is asked before (files/followups.tcl SourceWrite).
proc PlainSourceStanza {msgType toJid src} {
    set url [dict get $src url]
    return [j message -to $toJid -type $msgType -id [dict get $src id] {
        j body -body $url
        j x -ns jabber:x:oob { j url -body $url }
        if {![is_media_key_url $url]} {
            j fallback -ns urn:xmpp:fallback:0 -for jabber:x:oob { j body }
        }
        j attach-to -ns urn:xmpp:message-attaching:1 -id [dict get $src ref]
        j sources -ns urn:xmpp:sfs:0 -id [dict get $src sfs_id] {
            j url-data -ns http://jabber.org/protocol/url-data -target $url
        }
        # XEP-0447 3.3: the url body is the share's fallback, as
        # send_file marks it.
        j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:sfs:0 { j body }
        j no-push -ns $::content::NS_HINTS -kind sources
        j store -ns urn:xmpp:hints
    }]
}
