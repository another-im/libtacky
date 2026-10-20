# XEP-0449 Stickers (stickers.tcl, and message.tcl's StickerNodes and
# ParseSticker): the pack hash, importing a pack from a pubsub item and
# from an https document, the account's own node (publish, login sync,
# events), adding an image from a URL, sending a sticker and receiving one.
# The https side is a loopback HTTP server of this suite's own (plain http
# to this machine, which every transfer allows); the XMPP side is mock_conn.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::core::wire

set acc user@test.example.com
set NS urn:xmpp:stickers:0
set common [tacky_env -mock conn -account $acc -capture-emit 1 -extra-setup {
    $::_client omemo set_enabled -jid alice@example.com -value 0
    $::_client conn configure -bound-jid user@test.example.com/res
    $::_client conn fire_ready 0
    $::_client conn clear
}]

# The XEP's example pack (§4.3.1) as printed, its two items; the example's
# own <hash/> is over the items its "..." leaves out, so the hash here is
# what XEP-0449 §4.3.2 makes of these two (computed apart, in Python).
set XEP_HASH N6zJI4PTGfFfSJbwakmBihwBdP6sPFSdhgKE5hzMH4w=
set XEP_ID   N6zJI4PTGfFfSJbwakmBihwB
proc xep_pack {{hash ""} {extra {}}} {
    if {$hash eq ""} { set hash $::XEP_HASH }
    ::tacky::core::xml::parse [string cat {<pack xmlns='urn:xmpp:stickers:0'>
  <name>Marsey the Cat</name>
  <summary>Be cute or be cynical, this little kitten works both ways.</summary>
  <item>
    <file xmlns='urn:xmpp:file:metadata:0'>
      <media-type>image/png</media-type>
      <desc>👍</desc>
      <size>71045</size>
      <dimensions>512x512</dimensions>
      <hash xmlns='urn:xmpp:hashes:2' algo='sha-256'>0AdP8lJOWJrugSKOIAqfEKqFatIpG5JBCjjxY253ojQ=</hash>
    </file>
    <sources xmlns='urn:xmpp:sfs:0'>
      <url-data xmlns='http://jabber.org/protocol/url-data' target='https://download.montague.lit/51078299-d071-46e1-b6d3-3de4a8ab67d6/sticker_marsey_thumbs_up.png'/>
    </sources>
    <suggest>+1</suggest>
  </item>
  <item>
    <file xmlns='urn:xmpp:file:metadata:0'>
      <media-type>image/png</media-type>
      <desc>😘</desc>
      <size>67016</size>
      <dimensions>512x512</dimensions>
      <hash xmlns='urn:xmpp:hashes:2' algo='sha-256'>gw+6xdCgOcvCYSKuQNrXH33lV9NMzuDf/s0huByCDsY=</hash>
    </file>
    <sources xmlns='urn:xmpp:sfs:0'>
      <url-data xmlns='http://jabber.org/protocol/url-data' target='https://download.montague.lit/51078299-d071-46e1-b6d3-3de4a8ab67d6/sticker_marsey_kiss.png'/>
    </sources>
  </item>
} $extra "  <hash xmlns='urn:xmpp:hashes:2' algo='sha-256'>$hash</hash>\n</pack>"]
}

# A WebP file's first bytes as the user's test sticker has them (lossy,
# 512x512), padded to $size bytes.
proc webp_bytes {{size 7996}} {
    set head [string cat RIFF [binary format iu [expr {$size - 8}]] WEBP "VP8 " \
        [binary format iu [expr {$size - 20}]] "\xf0\x11\x01\x9d\x01\x2a" [binary format susu 512 512]]
    string cat $head [string repeat \x00 [expr {$size - [string length $head]}]]
}

# A loopback HTTP server answering GETs from ::st_routes, path -> {type
# bytes}; anything else is a 404. -> its base URL.
proc st_serve {} {
    st_stop
    set ::st_srv [socket -server st_accept -myaddr 127.0.0.1 0]
    return http://127.0.0.1:[lindex [fconfigure $::st_srv -sockname] 2]
}
proc st_accept {ch addr port} {
    fconfigure $ch -translation binary -blocking 0
    set ::st_buf($ch) ""
    fileevent $ch readable [list st_read $ch]
}
proc st_read {ch} {
    append ::st_buf($ch) [read $ch]
    if {[string first "\r\n\r\n" $::st_buf($ch)] < 0} {
        if {[eof $ch]} { close $ch; unset -nocomplain ::st_buf($ch) }
        return
    }
    regexp {^GET (\S+)} $::st_buf($ch) -> path
    unset -nocomplain ::st_buf($ch)
    fconfigure $ch -blocking 1
    if {[dict exists $::st_routes $path]} {
        lassign [dict get $::st_routes $path] type bytes
        puts -nonewline $ch "HTTP/1.1 200 OK\r\nContent-Type: $type\r\nContent-Length: [string length $bytes]\r\nConnection: close\r\n\r\n$bytes"
    } else {
        puts -nonewline $ch "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
    }
    catch {close $ch}
}
proc st_stop {} { if {[info exists ::st_srv]} { catch {close $::st_srv}; unset ::st_srv } }

# The last IQ written whose <pubsub/> holds $what (publish, retract, items)
# for the stickers node.
proc st_last_iq {what} {
    foreach st [lreverse [$::_client conn get_written]] {
        if {[dict get $st tag] eq "iq"
                && [llength [xsearch $st pubsub $what @node urn:xmpp:stickers:0]]} { return $st }
    }
    return ""
}
# The script builds the answer's children in the caller's frame.
proc st_answer {iq {type result} {script {}}} {
    set from [xsearch $iq -get @to]
    if {$from eq ""} { set from user@test.example.com }
    $::_client conn feed [uplevel 1 [list j iq -type $type -id [xsearch $iq -get @id] -from $from $script]]
    update
}
proc st_changed {} {
    llength [lsearch -all -index 1 $::_emitted <PacksChanged>]
}
proc st_latest {jid} {
    dict get [$::_client message messagestore get latest $jid] messages
}
# A call's -command result, after the event loop has run it.
proc st_call {args} {
    set ::st_r NONE
    {*}$args -command {apply {{r} { set ::st_r [list ok $r] }}} \
        -onerror {apply {{m} { set ::st_r [list error $m] }}}
    return $::st_r
}
proc st_wait {} {
    for {set i 0} {$i < 500 && $::st_r eq "NONE"} {incr i} {
        after 10 {set ::st_tick 1}
        vwait ::st_tick
    }
    return $::st_r
}

# -- the pack hash -------------------------------------------------------------

test stickers-pack-hash-of-the-xep-example {XEP-0449 §4.3.2 over the XEP's example pack makes the hash an independent reading of the section makes, and its first 24 characters are the id} -body {
    set h [binary encode base64 [::tacky_stickers::PackHash [xep_pack] sha-256]]
    list $h [dict get [::tacky_stickers::ParsePack [xep_pack]] id]
} -result [list $XEP_HASH $XEP_ID]

test stickers-pack-hash-sorts-and-reads-xml-lang {names with xml:lang, an empty summary and items of two hashes are joined sorted, each part with its separators} -body {
    set pack [::tacky::core::xml::parse {<pack xmlns='urn:xmpp:stickers:0'><name xml:lang='en'>Cats</name><name xml:lang='de'>Katzen</name><summary></summary><item><file xmlns='urn:xmpp:file:metadata:0'><desc>😺</desc><hash xmlns='urn:xmpp:hashes:2' algo='sha-512'>bbbb</hash><hash xmlns='urn:xmpp:hashes:2' algo='sha-256'>aaaa</hash></file></item><item><file xmlns='urn:xmpp:file:metadata:0'><desc>🐱</desc><hash xmlns='urn:xmpp:hashes:2' algo='sha-256'>cccc</hash></file></item></pack>}]
    binary encode base64 [::tacky_stickers::PackHash $pack sha-256]
} -result FnkXe3I769V7ELZA+cEI94S+O/0iDLX04Nc4g38PGag=

test stickers-pack-keeps-its-declared-hash {a pack whose <hash/> is not what tacky computes, or of a function not computed, keeps its declared hash and id, unverified; one with no <hash/> does not parse} -body {
    set a [::tacky_stickers::ParsePack [xep_pack EpRv28DHHzFrE4zd+xaNpVb4jbu4s74XtioExNjQzZ0=]]
    set b [::tacky_stickers::ParsePack [::tacky::core::xml::parse \
        [string map {algo='sha-256'>N6z algo='md5'>N6z} [::tacky::core::xml::write [xep_pack]]]]]
    set c [::tacky_stickers::ParsePack [xep_pack]]
    set none [::tacky::core::xml::parse [regsub {<hash xmlns='urn:xmpp:hashes:2' algo='sha-256'>N6z[^<]*</hash>} \
        [::tacky::core::xml::write [xep_pack]] ""]]
    list [dict get $a id] [dict get $a hash] [dict get $a verified] [dict get $b id] [dict get $b verified] \
        [dict get $c verified] [catch {::tacky_stickers::ParsePack $none} e] $e
} -result [list EpRv28DHHzFrE4zd+xaNpVb4 EpRv28DHHzFrE4zd+xaNpVb4jbu4s74XtioExNjQzZ0= 0 $XEP_ID 0 1 1 {it has no <hash/>}]

# -- importing -----------------------------------------------------------------

test stickers-import-from-a-pubsub-uri {import_pack fetches the item the URI names, keeps the verified pack, publishes it to our own node under the same id with open access, and says PacksChanged} \
    {*}$common -body {
        set uri "xmpp:romeo@montague.lit?pubsub;action=retrieve;node=urn:xmpp:stickers:0;item=[::tacky::UriEncode $XEP_ID]"
        st_call $::_client stickers import_pack -acc $acc -uri $uri
        set get [st_last_iq items]
        st_answer $get result {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:stickers:0 {
                    j item -id $::XEP_ID { j #as-is [xep_pack] }
                }
            }
        }
        set pub [st_last_iq publish]
        set opts [xsearch $pub pubsub publish-options x field -gather {@var}]
        set packs [tacky stickers packs -acc $acc]
        set p [lindex $packs 0]
        list $::st_r [xsearch $get -get @to] [xsearch $get pubsub items item -get @id] \
            [xsearch $pub pubsub publish -get @node] [xsearch $pub pubsub publish item -get @id] \
            [expr {[xsearch $pub pubsub publish item pack hash -get body] eq $::XEP_HASH}] \
            [expr {"pubsub#access_model" in $opts}] [st_changed] \
            [dict get $p id] [dict get $p name] [dict get $p restricted] \
            [lmap s [dict get $p stickers] { list [dict get $s name] [dict get $s mime] \
                [dict get $s width] [dict get $s height] [dict get $s size] [dict get $s suggest] }] \
            [dict get [lindex [dict get $p stickers] 1] id] [dict get [lindex [dict get $p stickers] 1] url]
    } -result [list [list ok $XEP_ID] romeo@montague.lit $XEP_ID urn:xmpp:stickers:0 $XEP_ID 1 1 1 \
        $XEP_ID {Marsey the Cat} 0 {{👍 image/png 512 512 71045 +1} {😘 image/png 512 512 67016 {}}} \
        gw+6xdCgOcvCYSKuQNrXH33lV9NMzuDf/s0huByCDsY= \
        https://download.montague.lit/51078299-d071-46e1-b6d3-3de4a8ab67d6/sticker_marsey_kiss.png]

test stickers-import-keeps-the-declared-hash-and-refuses-a-wrong-item-id {a fetched pack whose declared hash is not what tacky computes is kept and published under it, with a warning; one served under an item id its declared hash does not make is the error and kept nowhere} \
    {*}$common -body {
        set out {}
        foreach {item hash} [list EpRv28DHHzFrE4zd+xaNpVb4 EpRv28DHHzFrE4zd+xaNpVb4jbu4s74XtioExNjQzZ0= \
                                  EpRv28DHHzFrE4zd+xaNpVb5 EpRv28DHHzFrE4zd+xaNpVb4jbu4s74XtioExNjQzZ0=] {
            st_call $::_client stickers import_pack -acc $acc \
                -uri "xmpp:romeo@montague.lit?pubsub;action=retrieve;node=urn:xmpp:stickers:0;item=[::tacky::UriEncode $item]"
            st_answer [st_last_iq items] result {
                j pubsub -ns http://jabber.org/protocol/pubsub {
                    j items -node urn:xmpp:stickers:0 { j item -id $item { j #as-is [xep_pack $hash] } }
                }
            }
            lappend out $::st_r
        }
        list [lindex $out 0] [lindex $out 1 0] [string match "*makes its id EpRv28DHHzFrE4zd+xaNpVb4*" [lindex $out 1 1]] \
            [lmap p [tacky stickers packs -acc $acc] { dict get $p hash }] \
            [xsearch [st_last_iq publish] pubsub publish item -get @id] [st_changed]
    } -result {{ok EpRv28DHHzFrE4zd+xaNpVb4} error 1 EpRv28DHHzFrE4zd+xaNpVb4jbu4s74XtioExNjQzZ0= EpRv28DHHzFrE4zd+xaNpVb4 1}

test stickers-import-refuses-a-uri-that-names-no-item {an xmpp: URI that is no pubsub item, or a URI of another scheme, is refused before anything is sent} \
    {*}$common -body {
        set n [llength [$::_client conn get_written]]
        list [catch {$::_client stickers import_pack -acc $acc -uri xmpp:romeo@montague.lit?pubsub;node=urn:xmpp:stickers:0}] \
            [catch {$::_client stickers import_pack -acc $acc -uri ftp://example.com/pack.xml}] \
            [expr {[llength [$::_client conn get_written]] - $n}]
    } -result {1 1 0}

test stickers-import-from-an-https-document {an https document holding the pack, or an <item/> with it, is fetched, verified, kept and published} \
    {*}$common -body {
        set base [st_serve]
        set ::st_routes [dict create \
            /pack.xml [list application/xml [encoding convertto utf-8 [::tacky::core::xml::write [xep_pack]]]] \
            /item.xml [list application/xml [encoding convertto utf-8 [::tacky::core::xml::write \
                [j item -ns http://jabber.org/protocol/pubsub -id $XEP_ID { j #as-is [xep_pack] }]]]]]
        st_call $::_client stickers import_pack -acc $acc -uri $base/pack.xml
        set a [st_wait]
        $::_client stickers remove_pack -acc $acc -id $XEP_ID
        st_call $::_client stickers import_pack -acc $acc -uri $base/item.xml
        set b [st_wait]
        list $a $b [xsearch [st_last_iq publish] pubsub publish item -get @id] \
            [lmap p [tacky stickers packs -acc $acc] { dict get $p id }]
    } -result [list [list ok $XEP_ID] [list ok $XEP_ID] $XEP_ID [list $XEP_ID]]

test stickers-restricted-pack-is-kept-not-published {a pack that says <restricted/> is kept and listed as restricted but never published to our node} \
    {*}$common -body {
        set base [st_serve]
        set pack [xep_pack "" "  <restricted/>\n"]
        set info [::tacky_stickers::ParsePack [xep_pack $::XEP_HASH "  <restricted/>\n"]]
        set ::st_routes [dict create /r.xml [list application/xml \
            [encoding convertto utf-8 [::tacky::core::xml::write $pack]]]]
        st_call $::_client stickers import_pack -acc $acc -uri $base/r.xml
        list [st_wait] [st_last_iq publish] [dict get [lindex [tacky stickers packs -acc $acc] 0] restricted]
    } -result [list [list ok $XEP_ID] {} 1]

# -- removing, and our own node -------------------------------------------------

test stickers-remove-pack-retracts-it {remove_pack forgets the pack, says PacksChanged, retracts its item from our node with notify and answers once the server has} \
    {*}$common -body {
        $::_client stickers Keep [::tacky_stickers::ParsePack [xep_pack]]
        st_call $::_client stickers remove_pack -acc $acc -id $XEP_ID
        set before $::st_r
        set ret [st_last_iq retract]
        st_answer $ret
        list $before $::st_r [xsearch $ret pubsub retract -get @node] [xsearch $ret pubsub retract -get @notify] \
            [xsearch $ret pubsub retract item -get @id] [tacky stickers packs -acc $acc] [st_changed] \
            [catch {$::_client stickers remove_pack -acc $acc -id $XEP_ID}]
    } -result [list NONE {ok {}} urn:xmpp:stickers:0 true $XEP_ID {} 1 1]

test stickers-login-reads-our-own-node {a fresh session reads our own node and takes the packs the store lacks, as another device imported them} \
    {*}$common -body {
        $::_client conn fire_ready 0
        set get [st_last_iq items]
        st_answer $get result {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:stickers:0 {
                    j item -id $::XEP_ID { j #as-is [xep_pack] }
                    j item -id bogus { j #as-is [xep_pack EpRv28DHHzFrE4zd+xaNpVb4jbu4s74XtioExNjQzZ0=] }
                }
            }
        }
        list [xsearch $get -get @to] [xsearch $get pubsub items -get @node] \
            [lmap p [tacky stickers packs -acc $acc] { dict get $p id }] [st_changed] [st_last_iq publish]
    } -result [list {} urn:xmpp:stickers:0 [list $XEP_ID] 1 {}]

test stickers-own-node-events-follow-other-devices {an item published to our node by another device is taken, its retraction forgets it, and the same from a stranger is ignored} \
    {*}$common -body {
        set ev [j message -from user@test.example.com {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node urn:xmpp:stickers:0 { j item -id $::XEP_ID { j #as-is [xep_pack] } }
            }
        }]
        $::_client conn feed [dict replace $ev attrs [dict create from mallory@evil.example]]
        set stranger [llength [tacky stickers packs -acc $acc]]
        $::_client conn feed $ev
        set taken [lmap p [tacky stickers packs -acc $acc] { dict get $p id }]
        $::_client conn feed [j message -from user@test.example.com {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node urn:xmpp:stickers:0 { j retract -id $::XEP_ID }
            }
        }]
        list $stranger $taken [tacky stickers packs -acc $acc] [st_changed]
    } -result [list 0 [list $XEP_ID] {} 2]

test stickers-disco-advertises-the-namespace-and-notify {our caps carry urn:xmpp:stickers:0 and its +notify} \
    {*}$common -body {
        set vars [xsearch [$::_client caps BuildQueryNode] feature -gather @var]
        list [expr {"urn:xmpp:stickers:0" in $vars}] [expr {"urn:xmpp:stickers:0+notify" in $vars}]
    } -result {1 1}

# -- adding ----------------------------------------------------------------------

test stickers-add-makes-my-stickers {add fetches the image, hashes it, reads WebP's media type and size, and adds it to a new "My stickers" pack that is published and listed} \
    {*}$common -body {
        set base [st_serve]
        set bytes [webp_bytes]
        set ::st_routes [dict create /sticker.webp [list image/webp $bytes]]
        st_call $::_client stickers add -acc $acc -url $base/sticker.webp -name 🙂
        set r [st_wait]
        set want [binary encode base64 [::tacky::crypto::digest sha-256 $bytes]]
        set p [lindex [tacky stickers packs -acc $acc] 0]
        set s [lindex [dict get $p stickers] 0]
        set pub [st_last_iq publish]
        list [expr {$r eq [list ok $want]}] [dict get $p name] \
            [list [dict get $s id] [dict get $s hash] [dict get $s mime] [dict get $s name] \
                [dict get $s size] [dict get $s width] [dict get $s height] [dict get $s url]] \
            [expr {[xsearch $pub pubsub publish item -get @id] eq [dict get $p id]}] \
            [expr {[string range [dict get $p hash] 0 23] eq [dict get $p id]}] [st_changed]
    } -result [list 1 {My stickers} [list [binary encode base64 [::tacky::crypto::digest sha-256 [webp_bytes]]] \
        sha-256:[binary encode base64 [::tacky::crypto::digest sha-256 [webp_bytes]]] image/webp 🙂 7996 512 512 \
        http://127.0.0.1:*/sticker.webp] 1 1 1] \
    -match glob

test stickers-add-again-moves-the-pack-to-a-new-id {a second sticker gives the pack a new hash and id in the same place: the new item published, and the old one retracted once the server has it; the same file again changes nothing} \
    {*}$common -body {
        set base [st_serve]
        set ::st_routes [dict create /a.webp [list image/webp [webp_bytes 4000]] \
                                     /b.webp [list image/webp [webp_bytes 5000]] \
                                     /notes.txt [list text/plain "not an image at all"]]
        st_call $::_client stickers add -acc $acc -url $base/a.webp
        st_wait
        set first [dict get [lindex [tacky stickers packs -acc $acc] 0] id]
        st_call $::_client stickers add -acc $acc -url $base/b.webp -pack_id $first
        st_wait
        set p [lindex [tacky stickers packs -acc $acc] 0]
        set early [st_last_iq retract]
        st_answer [st_last_iq publish]
        set ret [st_last_iq retract]
        set pubs [llength [lmap st [$::_client conn get_written] {
            if {[llength [xsearch $st pubsub publish]] == 0} continue; set st }]]
        st_call $::_client stickers add -acc $acc -url $base/a.webp
        st_wait
        set again [list [dict get [lindex [tacky stickers packs -acc $acc] 0] id] \
            [llength [lmap st [$::_client conn get_written] {
                if {[llength [xsearch $st pubsub publish]] == 0} continue; set st }]]]
        st_call $::_client stickers add -acc $acc -url $base/notes.txt
        set bad [st_wait]
        list [expr {[dict get $p id] ne $first}] [llength [tacky stickers packs -acc $acc]] \
            [lmap s [dict get $p stickers] { dict get $s name }] \
            $early [expr {[xsearch $ret pubsub retract item -get @id] eq $first}] $pubs \
            [expr {$again eq [list [dict get $p id] 2]}] [lindex $bad 0] \
            [string match "*not an image*" [lindex $bad 1]]
    } -result {1 1 {a b} {} 1 2 1 error 1}

test stickers-image-info-reads-the-headers {PNG, WebP (lossy, lossless, extended), GIF and JPEG give their sizes; AVIF its type; anything else nothing} -body {
    set png "\x89PNG\r\n\x1a\n\x00\x00\x00\x0dIHDR[binary format IuIu 300 200]"
    set vp8l "RIFF\x00\x00\x00\x00WEBPVP8L\x00\x00\x00\x00\x2f[binary format iu [expr {(511) | (255 << 14)}]]"
    set vp8x "RIFF\x00\x00\x00\x00WEBPVP8X\x00\x00\x00\x00\x00\x00\x00\x00\xff\x01\x00\x7f\x00\x00"
    set gif "GIF89a[binary format susu 64 32]"
    set jpg "\xff\xd8\xff\xe0[binary format Su 16][string repeat x 14]\xff\xc0[binary format Su 17]\x08[binary format SuSu 480 640]"
    lmap b [list $png [webp_bytes 100] $vp8l $vp8x $gif $jpg "\x00\x00\x00\x1cftypavif" "hello"] {
        ::tacky_stickers::ImageInfo $b
    }
} -result {{image/png 300 200} {image/webp 512 512} {image/webp 512 256} {image/webp 512 128} {image/gif 64 32} {image/jpeg 640 480} {image/avif 0 0} {}}

# -- sending and receiving -------------------------------------------------------

test stickers-send-puts-the-sticker-on-the-wire-and-the-row {send writes the sticker message the XEP shows -- the name as body, <sticker pack/>, and the share with media type, desc, size, dimensions, hash and url-data -- and stores it as a sticker row} \
    {*}$common -body {
        $::_client stickers Keep [::tacky_stickers::ParsePack [xep_pack]]
        set ts [tacky stickers send -acc $acc -jid alice@example.com -pack_id $XEP_ID \
            -sticker_id gw+6xdCgOcvCYSKuQNrXH33lV9NMzuDf/s0huByCDsY=]
        set st [lindex [$::_client conn get_written] end]
        set fs [lindex [xsearch $st file-sharing -ns urn:xmpp:sfs:0] 0]
        set row [lindex [st_latest alice@example.com] 0]
        set att [lindex [dict get $row content attachments] 0]
        list [xsearch $st body -get body] [::tacky::core::xml::write [lindex [xsearch $st sticker] 0]] \
            [::tacky::core::xml::write $fs] [expr {[dict get $row timestamp] == $ts}] \
            [dict get $row sticker] [dict get $row sticker_pack] [dict get $row content caption] \
            [dict get $att url] [dict get $att type] [dict get $att width] [dict exists $att hashes]
    } -result [list 😘 "<sticker xmlns='urn:xmpp:stickers:0' pack='$XEP_ID'/>" \
        "<file-sharing xmlns='urn:xmpp:sfs:0'><file xmlns='urn:xmpp:file:metadata:0'><media-type>image/png</media-type><desc>😘</desc><size>67016</size><dimensions>512x512</dimensions><hash xmlns='urn:xmpp:hashes:2' algo='sha-256'>gw+6xdCgOcvCYSKuQNrXH33lV9NMzuDf/s0huByCDsY=</hash></file><sources><url-data xmlns='http://jabber.org/protocol/url-data' target='https://download.montague.lit/51078299-d071-46e1-b6d3-3de4a8ab67d6/sticker_marsey_kiss.png'/></sources></file-sharing>" \
        1 1 $XEP_ID 😘 https://download.montague.lit/51078299-d071-46e1-b6d3-3de4a8ab67d6/sticker_marsey_kiss.png image 512 0]

test stickers-send-refuses-what-the-account-lacks {a pack or a sticker the account does not hold is the error, and nothing is stored or sent} \
    {*}$common -body {
        $::_client stickers Keep [::tacky_stickers::ParsePack [xep_pack]]
        set n [llength [$::_client conn get_written]]
        list [catch {tacky stickers send -acc $acc -jid alice@example.com -pack_id nope -sticker_id x}] \
            [catch {tacky stickers send -acc $acc -jid alice@example.com -pack_id $XEP_ID -sticker_id x}] \
            [expr {[llength [$::_client conn get_written]] - $n}] [llength [st_latest alice@example.com]]
    } -result {1 1 0 0}

test stickers-a-pending-sticker-is-resent-as-a-sticker {a sticker row still pending is retried with its <sticker/> and share, and no OOB or SIMS} \
    {*}$common -body {
        $::_client message messagestore store [list [dict create \
            timestamp 100 chat_jid alice@example.com from_jid user@test.example.com/res body 😘 \
            server_id "" own_id retry-st raw_xml "" server_status pending sticker 1 sticker_pack P1 \
            attachments [list [dict merge [attachment_dict https://h.example/k.png] \
                {type image mime image/png size 10 width 8 height 8 desc 😘 hashes {{sha-256 AAAA}}}]]]]
        $::_client conn clear
        $::_client message RetryPending
        set st [lindex [$::_client conn get_written] end]
        list [xsearch $st sticker -get @pack] [xsearch $st file-sharing file hash -get body] \
            [xsearch $st file-sharing sources url-data -get @target] [llength [xsearch $st x]] \
            [llength [xsearch $st reference]] [xsearch $st body -get body]
    } -result {P1 AAAA https://h.example/k.png 0 0 😘}

test stickers-received-sticker-is-a-sticker-row {a message with <sticker/> beside a <file-sharing/> is a sticker row with its pack and the share as its attachment; a share alone, or a <sticker/> alone, is not} \
    {*}$common -body {
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id s1 {
            j body -body 😘
            j sticker -ns urn:xmpp:stickers:0 -pack EpRv28DHHzFrE4zd+xaNpVb4
            j #as-is [::tacky::core::xml::parse {<file-sharing xmlns='urn:xmpp:sfs:0'><file xmlns='urn:xmpp:file:metadata:0'><media-type>image/png</media-type><size>67016</size><dimensions>512x512</dimensions><hash xmlns='urn:xmpp:hashes:2' algo='sha-256'>gw+6xdCgOcvCYSKuQNrXH33lV9NMzuDf/s0huByCDsY=</hash></file><sources><url-data xmlns='http://jabber.org/protocol/url-data' target='https://download.montague.lit/kiss.png'/></sources></file-sharing>}]
        }]
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id s2 {
            j body -body "a file"
            j #as-is [::tacky::core::xml::parse {<file-sharing xmlns='urn:xmpp:sfs:0'><file xmlns='urn:xmpp:file:metadata:0'><media-type>image/png</media-type></file><sources><url-data xmlns='http://jabber.org/protocol/url-data' target='https://download.montague.lit/f.png'/></sources></file-sharing>}]
        }]
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id s3 {
            j body -body "no share"
            j sticker -ns urn:xmpp:stickers:0
        }]
        set rows [st_latest alice@example.com]
        set first [lindex $rows 0]
        set att [lindex [dict get $first content attachments] 0]
        set json [::tacky::core::wire::jsonify convert message/<New> [dict create jid a@b message $first]]
        list [lmap r $rows { list [dict get $r sticker] [dict getdef $r sticker_pack -] [dict get $r content type] }] \
            [dict get $first content caption] [dict get $att url] [dict get $att type] \
            [dict get $att width] [dict get $att height] \
            [string match {*"sticker":true*"sticker_pack":"EpRv28DHHzFrE4zd+xaNpVb4"*} $json]
    } -result {{{1 EpRv28DHHzFrE4zd+xaNpVb4 media} {0 - media} {0 - text}} 😘 https://download.montague.lit/kiss.png image 512 512 1}

test stickers-packs-cross-the-wire-typed {a StickerPack crosses the JSON wire with restricted a boolean and the sticker's numbers numbers} -body {
    ::tacky::core::wire::jsonify convert stickers/packs [list [dict create id I hash H name N summary "" \
        restricted 0 stickers [list [dict create id S hash sha-256:S mime image/png name x size 5 \
            width 2 height 3 url https://u suggest {+1 ok}]]]]
} -result {[{"id":"I","hash":"H","name":"N","summary":"","restricted":false,"stickers":[{"id":"S","hash":"sha-256:S","mime":"image/png","name":"x","size":5,"width":2,"height":3,"url":"https://u","suggest":["+1","ok"]}]}]}
st_stop

# -- review fixes ----------------------------------------------------------------

test stickers-a-refused-publish-keeps-the-old-item {when the server refuses the changed pack's publish the old item is never retracted; a precondition-not-met is retried bare and retracts on its success} \
    {*}$common -body {
        set base [st_serve]
        set ::st_routes [dict create /a.webp [list image/webp [webp_bytes 4000]] \
                                     /b.webp [list image/webp [webp_bytes 5000]] \
                                     /c.webp [list image/webp [webp_bytes 6000]]]
        st_call $::_client stickers add -acc $acc -url $base/a.webp
        st_wait
        st_answer [st_last_iq publish]
        set first [dict get [lindex [tacky stickers packs -acc $acc] 0] id]
        st_call $::_client stickers add -acc $acc -url $base/b.webp
        st_wait
        st_answer [st_last_iq publish] error {
            j error -type cancel { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }
        set refused [st_last_iq retract]
        set second [dict get [lindex [tacky stickers packs -acc $acc] 0] id]
        st_call $::_client stickers add -acc $acc -url $base/c.webp
        st_wait
        st_answer [st_last_iq publish] error {
            j error -type cancel {
                j conflict -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j precondition-not-met -ns http://jabber.org/protocol/pubsub#errors
            }
        }
        set bare [st_last_iq publish]
        set before [st_last_iq retract]
        st_answer $bare
        st_stop
        list $refused [llength [xsearch $bare pubsub publish-options]] $before \
            [expr {[xsearch [st_last_iq retract] pubsub retract item -get @id] eq $second}]
    } -result {{} 0 {} 1}

test stickers-a-huge-size-is-no-size {a stranger's pack whose <size/> is past 2**53 imports with size 0, and on our node it neither stops the packs after it} \
    {*}$common -body {
        set pack [::tacky::core::xml::parse [string map {<size>67016</size> <size>123456789012345678901234567890</size>} \
            [::tacky::core::xml::write [xep_pack]]]]
        st_call $::_client stickers import_pack -acc $acc \
            -uri "xmpp:romeo@montague.lit?pubsub;action=retrieve;node=urn:xmpp:stickers:0;item=[::tacky::UriEncode $XEP_ID]"
        st_answer [st_last_iq items] result {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:stickers:0 { j item -id $::XEP_ID { j #as-is $pack } }
            }
        }
        set imported [list $::st_r [dict get [lindex [dict get [lindex [tacky stickers packs -acc $acc] 0] stickers] 1] size]]
        $::_client stickers Forget $XEP_ID
        set other [::tacky_stickers::ParsePack [xep_pack EpRv28DHHzFrE4zd+xaNpVb4jbu4s74XtioExNjQzZ0=]]
        $::_client conn fire_ready 0
        st_answer [st_last_iq items] result {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:stickers:0 {
                    j item -id $::XEP_ID { j #as-is $pack }
                    j item -id EpRv28DHHzFrE4zd+xaNpVb4 { j #as-is [xep_pack EpRv28DHHzFrE4zd+xaNpVb4jbu4s74XtioExNjQzZ0=] }
                }
            }
        }
        list $imported [lmap p [tacky stickers packs -acc $acc] { dict get $p id }]
    } -result [list [list [list ok $XEP_ID] 0] [list $XEP_ID EpRv28DHHzFrE4zd+xaNpVb4]]

test stickers-login-forgets-what-the-node-no-longer-has {a fresh session's read of our node forgets every unrestricted pack held here that the node lacks, so a stale "My stickers" goes, and keeps a restricted one} \
    {*}$common -body {
        $::_client stickers Keep [::tacky_stickers::ParsePack [xep_pack]]
        $::_client stickers Keep [::tacky_stickers::ParsePack [::tacky::core::xml::parse \
            [string map {<name>Marsey the Cat</name> {<name>My stickers</name>} </summary> {</summary><restricted/>}} \
                [::tacky::core::xml::write [xep_pack EpRv28DHHzFrE4zd+xaNpVb4jbu4s74XtioExNjQzZ0=]]]]]
        set stale [::tacky::core::xml::parse [string map {<name>Marsey the Cat</name> {<name>My stickers</name>}} \
            [::tacky::core::xml::write [xep_pack Abcdefghijklmnopqrstuvwxyz0123456789ABCDEFE=]]]]
        $::_client stickers Keep [::tacky_stickers::ParsePack $stale]
        set fresh [::tacky::core::xml::parse [string map {<name>Marsey the Cat</name> {<name>My stickers</name>}} \
            [::tacky::core::xml::write [xep_pack ZZcdefghijklmnopqrstuvwxyz0123456789ABCDEFE=]]]]
        $::_client conn fire_ready 0
        st_answer [st_last_iq items] result {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:stickers:0 {
                    j item -id ZZcdefghijklmnopqrstuvwx { j #as-is $fresh }
                }
            }
        }
        list [lmap p [tacky stickers packs -acc $acc] { list [dict get $p id] [dict get $p restricted] }] \
            [$::_client stickers OwnPackId] [st_changed]
    } -result {{{EpRv28DHHzFrE4zd+xaNpVb4 1} {ZZcdefghijklmnopqrstuvwx 0}} ZZcdefghijklmnopqrstuvwx 1}

test stickers-import-of-a-held-id-must-be-the-same-pack {an unverified pack declaring the id of a pack held here is refused when it is another pack, and taken when it is the same} \
    {*}$common -body {
        set held [xep_pack EpRv28DHHzFrE4zd+xaNpVb4jbu4s74XtioExNjQzZ0=]
        $::_client stickers Keep [::tacky_stickers::ParsePack $held]
        set other [::tacky::core::xml::parse [string map {Marsey Mallory} [::tacky::core::xml::write $held]]]
        set out {}
        foreach pack [list $other $held] {
            st_call $::_client stickers import_pack -acc $acc \
                -uri "xmpp:romeo@montague.lit?pubsub;action=retrieve;node=urn:xmpp:stickers:0;item=[::tacky::UriEncode EpRv28DHHzFrE4zd+xaNpVb4]"
            st_answer [st_last_iq items] result {
                j pubsub -ns http://jabber.org/protocol/pubsub {
                    j items -node urn:xmpp:stickers:0 { j item -id EpRv28DHHzFrE4zd+xaNpVb4 { j #as-is $pack } }
                }
            }
            lappend out [lindex $::st_r 0]
        }
        list $out [dict get [lindex [tacky stickers packs -acc $acc] 0] name] \
            [string match "*different pack*" [lindex $::st_r 1]]
    } -result {{error ok} {Marsey the Cat} 0}

test stickers-only-https-sources-are-kept {a pack item's aesgcm:// and remote http sources are dropped, https and loopback http kept} -body {
    set item [::tacky::core::xml::parse {<item xmlns='urn:xmpp:stickers:0'><file xmlns='urn:xmpp:file:metadata:0'><desc>x</desc><hash xmlns='urn:xmpp:hashes:2' algo='sha-256'>AAAA</hash></file><sources xmlns='urn:xmpp:sfs:0'><url-data xmlns='http://jabber.org/protocol/url-data' target='aesgcm://h.example/a.png#00112233'/><url-data xmlns='http://jabber.org/protocol/url-data' target='http://h.example/b.png'/><url-data xmlns='http://jabber.org/protocol/url-data' target='https://h.example/c.png'/><url-data xmlns='http://jabber.org/protocol/url-data' target='http://127.0.0.1:8080/d.png'/></sources></item>}]
    dict get [::tacky_stickers::ParseItem $item] urls
} -result {https://h.example/c.png http://127.0.0.1:8080/d.png}

test stickers-add-says-plain-http-is-for-this-machine {the URL error says plain http is only for this machine} \
    {*}$common -body {
        catch {$::_client stickers add -acc $acc -url ftp://x/y.webp} e
        string match "*https: URL (plain http only to this machine)*" $e
    } -result 1

test stickers-add-refuses-a-backend-that-writes-no-files {on the memory transfer backend add is refused before anything is fetched or made} \
    {*}[tacky_env -mock conn -account $acc -backend-args {-transfer memory}] -body {
        catch {$::_client stickers add -acc $acc -url https://h.example/s.webp} e
        string match "*backend `memory` writes no files*" $e
    } -result 1

test stickers-a-sourceless-share-beside-oob-is-no-sticker {a <sticker/> beside a sourceless <file-sharing/> whose file came by OOB is not a sticker} \
    {*}$common -body {
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id s9 {
            j body -body https://h.example/f.png
            j sticker -ns urn:xmpp:stickers:0
            j #as-is [::tacky::core::xml::parse {<file-sharing xmlns='urn:xmpp:sfs:0'><file xmlns='urn:xmpp:file:metadata:0'><media-type>image/png</media-type></file><sources/></file-sharing>}]
            j x -ns jabber:x:oob { j url -body https://h.example/f.png }
        }]
        set r [lindex [st_latest alice@example.com] 0]
        list [dict get $r content type] [dict get $r sticker]
    } -result {media 0}

st_stop
