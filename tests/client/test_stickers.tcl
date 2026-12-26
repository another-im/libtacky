# XEP-0449 Stickers (stickers.tcl, and stickershare.tcl's StickerNodes and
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
# The stored bodies of $jid's rows, oldest first.
proc st_bodies {jid} {
    lmap r [$::_client message messagestore rows $jid] { dict get $r body }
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

# L-21 of the tackygram 0.5 audit: a gateway's pack holds links the
# gateway made for this account; imported, it is kept here and never
# published to our open node. A domain at subscription from or none is no
# registered gateway, and its pack is published as any.
test stickers-import-from-a-gateway-is-kept-not-published \
    {a pack imported from a registered gateway's catalogue, or a contact behind it, is kept and PacksChanged is said, but nothing is published; at subscription from it is published} \
    {*}$common -body {
        $::_client roster StoreItem [j item -jid tg.example.org -subscription both]
        $::_client roster StoreItem [j item -jid other.example.org -subscription from]
        set out {}
        foreach from {tg.example.org 12345@tg.example.org other.example.org} {
            $::_client conn clear
            st_call $::_client stickers import_pack -acc $acc \
                -uri "xmpp:$from?pubsub;action=retrieve;node=urn:xmpp:stickers:0;item=[::tacky::UriEncode $XEP_ID]"
            st_answer [st_last_iq items] result {
                j pubsub -ns http://jabber.org/protocol/pubsub {
                    j items -node urn:xmpp:stickers:0 { j item -id $::XEP_ID { j #as-is [xep_pack] } }
                }
            }
            lappend out [lindex $::st_r 0] [expr {[st_last_iq publish] ne ""}]
            if {$from eq "12345@tg.example.org"} {
                # kept restricted: no uri, and a fresh <Ready> publishes nothing
                set p [lindex [tacky stickers packs -acc $acc] 0]
                lappend out [dict get $p restricted] [dict get $p uri]
                $::_client conn clear
                $::_client conn fire_ready 0
                set own [st_last_iq items]
                st_answer $own result {
                    j pubsub -ns http://jabber.org/protocol/pubsub { j items -node urn:xmpp:stickers:0 }
                }
                lappend out [expr {$own ne ""}] [expr {[st_last_iq publish] ne ""}]
            }
        }
        lappend out [llength [tacky stickers packs -acc $acc]] [st_changed]
    } -result {ok 0 ok 0 1 {} 1 0 ok 1 1 3}

test stickers-import-keeps-the-declared-hash-and-refuses-a-wrong-item-id {a fetched pack whose declared hash is not what tacky computes is kept under it, with a warning, and never published to our node (the audit of 2026-10-26 #16); one served under an item id its declared hash does not make is the error and kept nowhere} \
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
            [st_last_iq publish] [st_changed]
    } -result {{ok EpRv28DHHzFrE4zd+xaNpVb4} error 1 EpRv28DHHzFrE4zd+xaNpVb4jbu4s74XtioExNjQzZ0= {} 1}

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

test stickers-disco-advertises-the-namespace-not-notify {our caps carry urn:xmpp:stickers:0 but not its +notify: with it every contact's packs came at every sign-in, 11 events and 84 KB on the user's account, none read (2026-11-06)} \
    {*}$common -body {
        set vars [xsearch [$::_client caps BuildQueryNode] feature -gather @var]
        list [expr {"urn:xmpp:stickers:0" in $vars}] [expr {"urn:xmpp:stickers:0+notify" in $vars}]
    } -result {1 0}

# The subscribe to our own node this session sent, "" for none.
proc st_subscribe_iq {} {
    foreach st [$::_client conn get_written] {
        if {[dict get $st tag] eq "iq"
                && [llength [xsearch $st pubsub subscribe @node urn:xmpp:stickers:0]]} { return $st }
    }
    return ""
}

test stickers-own-node-subscribed-after-ready {with no +notify, each fresh session subscribes to our own node (to our bare JID, for our bare JID), so another device's pack still comes live and says PacksChanged; a refusal (feature-not-implemented, forbidden) changes nothing and is not logged above debug} \
    {*}$common -body {
        $::_client conn clear
        $::_client conn fire_ready 0
        set sub [st_subscribe_iq]
        set shape [list [xsearch $sub -get @type] [xsearch $sub -get @to] \
            [xsearch $sub pubsub subscribe -get @jid]]
        st_answer $sub result {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j subscription -node urn:xmpp:stickers:0 -jid user@test.example.com -subscription subscribed
            }
        }
        set before [st_changed]
        $::_client conn feed [j message -from user@test.example.com {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node urn:xmpp:stickers:0 { j item -id $::XEP_ID { j #as-is [xep_pack] } }
            }
        }]
        set live [list [expr {[st_changed] - $before}] [lmap p [tacky stickers packs -acc $acc] { dict get $p id }]]
        # Refused, twice over: nothing changes.
        set refused {}
        foreach cond {feature-not-implemented forbidden} {
            $::_client conn clear
            $::_client conn fire_ready 0
            set n [st_changed]
            st_answer [st_subscribe_iq] error {
                j error -type cancel { j $cond -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }
            lappend refused [expr {[st_changed] - $n}] [llength [tacky stickers packs -acc $acc]]
        }
        list $shape $live $refused
    } -result [list {set user@test.example.com user@test.example.com} [list 1 [list $XEP_ID]] {0 1 0 1}]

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

test stickers-send-puts-the-sticker-on-the-wire-and-the-row {send writes the sticker message the XEP shows -- <sticker pack/> and the share with media type, desc, size, dimensions, hash and url-data -- with the url as body, an OOB naming it and XEP-0428 fallbacks for the share and the sticker, and stores it as a sticker row with its name as body} \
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
            [dict get $att url] [dict get $att type] [dict get $att width] [dict exists $att hashes] \
            [lmap x [xsearch $st x -ns jabber:x:oob] {::tacky::core::xml::write $x}] \
            [lmap f [xsearch $st fallback -ns urn:xmpp:fallback:0] {::tacky::core::xml::write $f}] \
            [llength [xsearch $st reference]] [lindex [st_bodies alice@example.com] end]
    } -result [list https://download.montague.lit/51078299-d071-46e1-b6d3-3de4a8ab67d6/sticker_marsey_kiss.png "<sticker xmlns='urn:xmpp:stickers:0' pack='$XEP_ID'/>" \
        "<file-sharing xmlns='urn:xmpp:sfs:0'><file xmlns='urn:xmpp:file:metadata:0'><media-type>image/png</media-type><desc>😘</desc><size>67016</size><dimensions>512x512</dimensions><hash xmlns='urn:xmpp:hashes:2' algo='sha-256'>gw+6xdCgOcvCYSKuQNrXH33lV9NMzuDf/s0huByCDsY=</hash></file><sources><url-data xmlns='http://jabber.org/protocol/url-data' target='https://download.montague.lit/51078299-d071-46e1-b6d3-3de4a8ab67d6/sticker_marsey_kiss.png'/></sources></file-sharing>" \
        1 1 $XEP_ID 😘 https://download.montague.lit/51078299-d071-46e1-b6d3-3de4a8ab67d6/sticker_marsey_kiss.png image 512 0 \
        [list "<x xmlns='jabber:x:oob'><url>https://download.montague.lit/51078299-d071-46e1-b6d3-3de4a8ab67d6/sticker_marsey_kiss.png</url><desc>😘</desc></x>"] \
        [list "<fallback xmlns='urn:xmpp:fallback:0' for='urn:xmpp:sfs:0'><body/></fallback>" \
            "<fallback xmlns='urn:xmpp:fallback:0' for='urn:xmpp:stickers:0'><body/></fallback>"] \
        0 😘]

test stickers-send-as-a-reply {a sticker sent with -reply_to_id answers that message (-reply_to_ts, removed in 1.3.0, is refused): a XEP-0461 <reply/> naming its id and author, the body the picture's url with no quote and no reply fallback over it (the user, 2026-11-18: "replies with stickers do not work"), and the row a sticker that is a reply to it} \
    {*}$common -body {
        $::_client stickers Keep [::tacky_stickers::ParsePack [xep_pack]]
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id said-1 {
            j body -body "send me a kiss"
            j origin-id -ns urn:xmpp:sid:0 -id said-1
        }]
        set target [lindex [st_latest alice@example.com] end]
        set out {}
        set refused [catch {tacky stickers send -acc $acc -jid alice@example.com -pack_id $XEP_ID \
            -sticker_id gw+6xdCgOcvCYSKuQNrXH33lV9NMzuDf/s0huByCDsY= -reply_to_ts [dict get $target timestamp]}]
        lappend out $refused
        foreach how {id} {
            set ref [list -reply_to_id [dict get $target id]]
            set ts [tacky stickers send -acc $acc -jid alice@example.com -pack_id $XEP_ID \
                -sticker_id gw+6xdCgOcvCYSKuQNrXH33lV9NMzuDf/s0huByCDsY= {*}$ref]
            set st [lindex [$::_client conn get_written] end]
            set row [lindex [lmap r [st_latest alice@example.com] {
                if {[dict get $r timestamp] == $ts} { set r } else continue }] 0]
            lappend out [list [xsearch $st reply -ns urn:xmpp:reply:0 -get @id] \
                [xsearch $st reply -ns urn:xmpp:reply:0 -get @to] \
                [string match https://* [xsearch $st body -get body]] \
                [lsort [lmap f [xsearch $st fallback -ns urn:xmpp:fallback:0] {xsearch $f -get @for}]] \
                [llength [xsearch $st sticker -ns urn:xmpp:stickers:0]] \
                [dict get $row sticker] [dict get $row reply_to_ts] [dict get $row reply_body] \
                [expr {[dict get $row reply_to_ts] == [dict get $target timestamp]}]]
        }
        set out
    } -match glob -result [list 1 [list said-1 alice@example.com 1 {urn:xmpp:sfs:0 urn:xmpp:stickers:0} 1 1 * {send me a kiss} 1]]

test stickers-reply-to-a-sticker-quotes-it-as-one {a reply to a sticker row is a reply of kind sticker, its quote the sticker's name, never its url} \
    {*}$common -body {
        $::_client stickers Keep [::tacky_stickers::ParsePack [xep_pack]]
        set sts [tacky stickers send -acc $acc -jid alice@example.com -pack_id $XEP_ID \
            -sticker_id gw+6xdCgOcvCYSKuQNrXH33lV9NMzuDf/s0huByCDsY=]
        set ts [tacky message send -acc $acc -chat alice@example.com -body "nice one" -reply_ts $sts]
        set st [lindex [$::_client conn get_written] end]
        set row [lindex [lmap r [st_latest alice@example.com] {
            if {[dict get $r timestamp] == $ts} { set r } else continue }] 0]
        list [xsearch $st body -get body] [dict get $row reply_kind] [dict get $row reply_body] \
            [string match *https* [xsearch $st body -get body]]
    } -result [list "> 😘\nnice one" sticker 😘 0]

test stickers-send-refuses-what-the-account-lacks {a pack or a sticker the account does not hold is the error, and nothing is stored or sent} \
    {*}$common -body {
        $::_client stickers Keep [::tacky_stickers::ParsePack [xep_pack]]
        set n [llength [$::_client conn get_written]]
        list [catch {tacky stickers send -acc $acc -jid alice@example.com -pack_id nope -sticker_id x}] \
            [catch {tacky stickers send -acc $acc -jid alice@example.com -pack_id $XEP_ID -sticker_id x}] \
            [expr {[llength [$::_client conn get_written]] - $n}] [llength [st_latest alice@example.com]]
    } -result {1 1 0 0}

test stickers-a-pending-sticker-is-resent-as-a-sticker {a sticker row still pending, one stored before the fallback too, is retried with its <sticker/> and share, its url as body with the OOB and the fallbacks, and no SIMS} \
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
            [xsearch $st file-sharing sources url-data -get @target] \
            [xsearch $st x -ns jabber:x:oob url -get body] [xsearch $st x -ns jabber:x:oob desc -get body] \
            [lmap f [xsearch $st fallback -ns urn:xmpp:fallback:0] {xsearch $f -get @for}] \
            [llength [xsearch $st reference]] [xsearch $st body -get body] \
            [lindex [st_bodies alice@example.com] end]
    } -result {P1 AAAA https://h.example/k.png https://h.example/k.png 😘 {urn:xmpp:sfs:0 urn:xmpp:stickers:0} 0 https://h.example/k.png 😘}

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

test stickers-a-refused-publish-keeps-the-old-item {when the server refuses the changed pack's publish the old item is never retracted; a precondition-not-met configures the node (our fields alone when its form cannot be read), is refused again as MongooseIM does, goes out bare and on its success retracts the item the node still holds (the first, the second never having been taken)} \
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
        st_answer [st_last_iq configure] error {
            j error -type cancel { j undefined-condition -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }
        set conf [st_last_iq configure]
        set access [xsearch $conf pubsub configure x field @var pubsub#access_model value -get body]
        st_answer $conf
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
        list $refused $access [llength [xsearch $bare pubsub publish-options]] $before \
            [expr {[xsearch [st_last_iq retract] pubsub retract item -get @id] eq $first}] \
            [expr {$second ne $first}]
    } -result {{} open 0 {} 1 1}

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

test stickers-login-forgets-what-the-node-no-longer-has {a fresh session's read of our node forgets every unrestricted pack held here, once published, that the node lacks, so a stale "My stickers" goes, and keeps a restricted one} \
    {*}$common -body {
        $::_client stickers Keep [::tacky_stickers::ParsePack [xep_pack]] 1
        $::_client stickers Keep [::tacky_stickers::ParsePack [::tacky::core::xml::parse \
            [string map {<name>Marsey the Cat</name> {<name>My stickers</name>} </summary> {</summary><restricted/>}} \
                [::tacky::core::xml::write [xep_pack EpRv28DHHzFrE4zd+xaNpVb4jbu4s74XtioExNjQzZ0=]]]]]
        set stale [::tacky::core::xml::parse [string map {<name>Marsey the Cat</name> {<name>My stickers</name>}} \
            [::tacky::core::xml::write [xep_pack Abcdefghijklmnopqrstuvwxyz0123456789ABCDEFE=]]]]
        $::_client stickers Keep [::tacky_stickers::ParsePack $stale] 1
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

# The TG5B review of 1.2.14, L4: a gateway's pack an import before 1.2.14
# published to our open node (its stickers on the host of a gateway we are
# registered with: here montague.lit, the XEP pack's download.montague.lit)
# is retracted from it at the next sign-in, kept here as restricted, never
# taken or published again as our own; the retraction coming back keeps it.
test stickers-login-retracts-a-gateway-s-pack-from-our-node \
    {a fresh session retracts a pack on our node whose stickers are on a registered gateway's host, keeps it restricted, and its retraction event does not forget it} \
    {*}$common -body {
        $::_client roster StoreItem [j item -jid montague.lit -subscription both]
        $::_client stickers Keep [::tacky_stickers::ParsePack [xep_pack]] 1
        $::_client conn fire_ready 0
        st_answer [st_last_iq items] result {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:stickers:0 {
                    j item -id $::XEP_ID { j #as-is [xep_pack] }
                }
            }
        }
        set ret [st_last_iq retract]
        st_answer $ret
        $::_client conn feed [j message -from user@test.example.com {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node urn:xmpp:stickers:0 { j retract -id $::XEP_ID }
            }
        }]
        list [xsearch $ret pubsub retract item -get @id] \
            [lmap p [tacky stickers packs -acc $acc] { list [dict get $p id] [dict get $p restricted] [dict get $p uri] }] \
            [st_last_iq publish] [expr {[st_changed] >= 1}]
    } -result [list $XEP_ID [list [list $XEP_ID 1 {}]] {} 1]

test stickers-login-takes-a-gateway-s-pack-only-as-restricted \
    {a gateway's pack on our node the store lacks is kept as restricted and retracted; one held here that the server never took is not published again but kept restricted; a contact at from vouches for no gateway} \
    {*}$common -body {
        $::_client roster StoreItem [j item -jid montague.lit -subscription both]
        set other [::tacky::core::xml::parse [string map {<name>Marsey the Cat</name> {<name>Unsent</name>}} \
            [::tacky::core::xml::write [xep_pack ZZcdefghijklmnopqrstuvwxyz0123456789ABCDEFE=]]]]
        $::_client stickers Keep [::tacky_stickers::ParsePack $other]
        $::_client conn fire_ready 0
        st_answer [st_last_iq items] result {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:stickers:0 {
                    j item -id $::XEP_ID { j #as-is [xep_pack] }
                }
            }
        }
        set out [list [xsearch [st_last_iq retract] pubsub retract item -get @id] \
            [lsort [lmap p [tacky stickers packs -acc $acc] { list [dict get $p id] [dict get $p restricted] }]] \
            [st_last_iq publish]]
        # at subscription from: no gateway of ours, the pack ours as any
        $::_client roster StoreItem [j item -jid montague.lit -subscription from]
        $::_client stickers remove_pack -acc $acc -id $::XEP_ID
        $::_client conn clear
        $::_client conn fire_ready 0
        st_answer [st_last_iq items] result {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:stickers:0 {
                    j item -id $::XEP_ID { j #as-is [xep_pack] }
                }
            }
        }
        lappend out [st_last_iq retract] \
            [lmap p [tacky stickers packs -acc $acc] { if {[dict get $p id] ne $::XEP_ID} continue; dict get $p restricted }]
    } -result [list $XEP_ID [list [list $XEP_ID 1] {ZZcdefghijklmnopqrstuvwx 1}] {} {} 0]

# -- a publish the server refuses (the audit of 2026-10-21, Medium 1) -------------

# The publishes written so far.
# A pack that verifies, not the XEP's: its items under another name, made
# as create_pack makes one.
proc st_other_pack {{name "Other Cat"}} {
    ::tacky_stickers::MakePack $name "" [xsearch [xep_pack] item -ns urn:xmpp:stickers:0]
}
proc st_other_id {} { dict get [::tacky_stickers::ParsePack [st_other_pack]] id }

proc st_publishes {} {
    llength [lmap st [$::_client conn get_written] {
        if {[llength [xsearch $st pubsub publish @node urn:xmpp:stickers:0]] == 0} continue; set st }]
}
proc st_ready_with {args} {
    $::_client conn fire_ready 0
    set ::st_items $args
    st_answer [st_last_iq items] result {
        j pubsub -ns http://jabber.org/protocol/pubsub {
            j items -node urn:xmpp:stickers:0 {
                foreach {id pack} $::st_items { j item -id $id { j #as-is $pack } }
            }
        }
    }
}

test stickers-a-refused-import-survives-the-next-login {an imported pack whose publish the server refuses is kept at the next login, though the node lacks it, and published again; once the server has taken it, a node without it forgets it} \
    {*}$common -body {
        $::_client stickers Keep [::tacky_stickers::ParsePack [xep_pack]] 1
        set packB [st_other_pack]
        set B [st_other_id]
        st_call $::_client stickers import_pack -acc $acc \
            -uri "xmpp:romeo@montague.lit?pubsub;action=retrieve;node=urn:xmpp:stickers:0;item=[::tacky::UriEncode $B]"
        st_answer [st_last_iq items] result {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:stickers:0 { j item -id $B { j #as-is $packB } }
            }
        }
        set imported $::st_r
        st_answer [st_last_iq publish] error {
            j error -type modify { j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }
        set n [st_publishes]
        st_ready_with $::XEP_ID [xep_pack]
        set kept [lmap p [tacky stickers packs -acc $acc] { dict get $p id }]
        set again [list [expr {[st_publishes] - $n}] [xsearch [st_last_iq publish] pubsub publish item -get @id]]
        st_answer [st_last_iq publish]
        set n [st_publishes]
        st_ready_with $::XEP_ID [xep_pack] $B $packB
        set quiet [expr {[st_publishes] - $n}]
        st_ready_with $::XEP_ID [xep_pack]
        list [expr {$imported eq [list ok $B]}] [expr {$kept eq [list $::XEP_ID $B]}] \
            [expr {$again eq [list 1 $B]}] $quiet [lmap p [tacky stickers packs -acc $acc] { dict get $p id }]
    } -result [list 1 1 1 0 [list $XEP_ID]]

test stickers-a-refused-add-does-not-bring-the-old-pack-back {after add's refused publish the next login does not take the old item back from the node, publishes the changed pack again, and retracts the old item once the server has it} \
    {*}$common -body {
        set base [st_serve]
        set ::st_routes [dict create /a.webp [list image/webp [webp_bytes 4000]] \
                                     /b.webp [list image/webp [webp_bytes 5000]]]
        st_call $::_client stickers add -acc $acc -url $base/a.webp
        st_wait
        set firstPub [st_last_iq publish]
        st_answer $firstPub
        set first [dict get [lindex [tacky stickers packs -acc $acc] 0] id]
        st_call $::_client stickers add -acc $acc -url $base/b.webp
        st_wait
        st_stop
        set second [dict get [lindex [tacky stickers packs -acc $acc] 0] id]
        st_answer [st_last_iq publish] error {
            j error -type wait { j resource-constraint -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }
        st_ready_with $first [lindex [xsearch $firstPub pubsub publish item pack] 0]
        set held [lmap p [tacky stickers packs -acc $acc] { dict get $p id }]
        set pub [st_last_iq publish]
        set early [st_last_iq retract]
        st_answer $pub
        list [expr {$held eq [list $second]}] [expr {[xsearch $pub pubsub publish item -get @id] eq $second}] \
            $early [expr {[xsearch [st_last_iq retract] pubsub retract item -get @id] eq $first}]
    } -result {1 1 {} 1}

test stickers-no-node-forgets-nothing {a login whose node read is item-not-found forgets no pack and publishes the ones the server has not taken; another error does neither} \
    {*}$common -body {
        $::_client stickers Keep [::tacky_stickers::ParsePack [xep_pack]] 1
        $::_client stickers Keep [::tacky_stickers::ParsePack [st_other_pack]]
        set out {}
        foreach cond {forbidden item-not-found} {
            set n [st_publishes]
            $::_client conn fire_ready 0
            st_answer [st_last_iq items] error {
                j error -type cancel { j $cond -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }
            lappend out [llength [tacky stickers packs -acc $acc]] [expr {[st_publishes] - $n}]
        }
        lappend out [expr {[xsearch [st_last_iq publish] pubsub publish item -get @id] eq [st_other_id]}]
    } -result {2 0 2 1 1}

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


# -- pack URIs, previews, the catalogue and new packs (1.0.8) -------------------

test stickers-a-fallback-body-is-no-caption {a sticker whose body is a XEP-0428 fallback (the url with an OOB, as ours goes out; or one marked for the sticker alone) is a sticker row whose body is its share's desc, and its attachment the share's one file; our own send read back is the same row} \
    {*}$common -body {
        set share {<file-sharing xmlns='urn:xmpp:sfs:0'><file xmlns='urn:xmpp:file:metadata:0'><media-type>image/png</media-type><desc>😘</desc><hash xmlns='urn:xmpp:hashes:2' algo='sha-256'>ID</hash></file><sources><url-data xmlns='http://jabber.org/protocol/url-data' target='https://download.montague.lit/ID.png'/></sources></file-sharing>}
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id f1 {
            j body -body https://download.montague.lit/f1.png
            j x -ns jabber:x:oob { j url -body https://download.montague.lit/f1.png; j desc -body 😘 }
            j sticker -ns urn:xmpp:stickers:0 -pack P1
            j #as-is [::tacky::core::xml::parse [string map {ID f1} $share]]
            j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:sfs:0 { j body }
            j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:stickers:0 { j body }
        }]
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id f2 {
            j body -body https://download.montague.lit/f2.png
            j sticker -ns urn:xmpp:stickers:0 -pack P1
            j #as-is [::tacky::core::xml::parse [string map {ID f2} $share]]
            j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:stickers:0 { j body }
        }]
        # Ours, as stickers send wrote it, fed back as the peer's.
        $::_client stickers Keep [::tacky_stickers::ParsePack [xep_pack]]
        tacky stickers send -acc $acc -jid alice@example.com -pack_id $XEP_ID \
            -sticker_id gw+6xdCgOcvCYSKuQNrXH33lV9NMzuDf/s0huByCDsY=
        set ours [lindex [$::_client conn get_written] end]
        dict set ours attrs from alice@example.com/phone
        dict set ours attrs id f3
        dict unset ours attrs to
        set ours [dict replace $ours children [lmap c [dict get $ours children] {
            if {[dict get $c tag] eq "origin-id"} continue
            set c
        }]]
        $::_client conn feed $ours
        set rows [lmap r [st_latest alice@example.com] {
            if {[dict get $r is_outgoing]} continue
            set r
        }]
        list [st_bodies alice@example.com] [lmap r $rows {
            list [dict get $r sticker] [dict get $r content caption] \
                [llength [dict get $r content attachments]] \
                [file tail [dict get [lindex [dict get $r content attachments] 0] url]]
        }]
    } -result {{😘 😘 😘 😘} {{1 😘 1 f1.png} {1 😘 1 f2.png} {1 😘 1 sticker_marsey_kiss.png}}}


# A sticker message as a peer sends it: the body, the <sticker/> with
# $attrs ({pack P jid J node N}, each optional) and the XEP-0447 share.
proc st_sticker_msg {from id attrs {type chat} {extra {}}} {
    set sticker [j sticker -ns urn:xmpp:stickers:0]
    dict for {k v} $attrs { dict set sticker attrs $k $v }
    # Each its own file: the same share twice from one sender is one row.
    set h [binary encode base64 [::tacky::crypto::digest sha-256 $id]]
    j message -type $type -from $from -id $id {
        j body -body 😘
        j #as-is $sticker
        j #as-is [::tacky::core::xml::parse "<file-sharing xmlns='urn:xmpp:sfs:0'><file xmlns='urn:xmpp:file:metadata:0'><media-type>image/png</media-type><hash xmlns='urn:xmpp:hashes:2' algo='sha-256'>$h</hash></file><sources><url-data xmlns='http://jabber.org/protocol/url-data' target='https://download.montague.lit/$id.png'/></sources></file-sharing>"]
        uplevel 1 $extra
    }
}
# Answer the catalogue node's disco#info (its XEP-0060 meta-data): $owners
# the pubsub#owner values ({} for no such field, as Prosody's), $model the
# publish_model; and, when $admins is given, the domain's disco#info after
# it with those as XEP-0157 admin-addresses.
proc st_answer_meta {{owners {}} {model publishers} {admins NONE} {publishers {}}} {
    set iq ""
    foreach st [lreverse [$::_client conn get_written]] {
        if {[dict get $st tag] eq "iq"
                && [xsearch $st query -ns http://jabber.org/protocol/disco#info -get @node] eq "urn:xmpp:stickers:0"} {
            set iq $st
            break
        }
    }
    set ::st_meta [list $owners $model $publishers]
    st_answer $iq result {
        j query -ns http://jabber.org/protocol/disco#info -node urn:xmpp:stickers:0 {
            j identity -category pubsub -type leaf
            j x -ns jabber:x:data -type result {
                j field -var FORM_TYPE -type hidden { j value -body http://jabber.org/protocol/pubsub#meta-data }
                if {[llength [lindex $::st_meta 0]]} {
                    j field -var pubsub#owner { foreach o [lindex $::st_meta 0] { j value -body $o } }
                }
                j field -var pubsub#publish_model { j value -body [lindex $::st_meta 1] }
                if {[llength [lindex $::st_meta 2]]} {
                    j field -var pubsub#publisher { foreach o [lindex $::st_meta 2] { j value -body $o } }
                }
            }
        }
    }
    if {$admins eq "NONE"} return
    set ::st_admins $admins
    foreach st [lreverse [$::_client conn get_written]] {
        if {[dict get $st tag] eq "iq" && [xsearch $st -get @to] eq "test.example.com"
                && [llength [xsearch $st query -ns http://jabber.org/protocol/disco#info]]} {
            st_answer $st result {
                j query -ns http://jabber.org/protocol/disco#info {
                    j identity -category server -type im
                    j x -ns jabber:x:data -type result {
                        j field -var FORM_TYPE -type hidden { j value -body http://jabber.org/network/serverinfo }
                        j field -var admin-addresses { foreach a $::st_admins { j value -body $a } }
                    }
                }
            }
            return
        }
    }
}

proc st_uri {jid item {node urn:xmpp:stickers:0}} {
    StickerPackUri $jid $node $item
}

# The file module's uploads, recorded: each answers https://up.example/NAME
# once the event loop runs, or "" (a failed upload) for a path in
# ::st_upload_fails.
proc st_stub_uploads {} {
    set ::st_uploads {}
    set ::st_upload_fails {}
    mock_rename ::tacky_file upload upload.real
    mock_proc ::tacky_file upload {args} {
        set path [dict get $args -path]
        lappend ::st_uploads [file tail $path]
        set url [expr {$path in $::st_upload_fails ? "" : "https://up.example/[file tail $path]"}]
        after 0 [list {*}[dict get $args -command] $url]
    }
}
proc st_unstub_uploads {} {
    mock_rename ::tacky_file upload {}
    mock_rename ::tacky_file upload.real upload
}
# An image file of the suite's own: a WebP of $size bytes, its first byte
# after the header $salt so each one hashes apart.
proc st_image {name {size 4000} {salt 1}} {
    set dir [file join [::tcltest::temporaryDirectory] st-images]
    file mkdir $dir
    set path [file join $dir $name]
    set b [webp_bytes $size]
    set b [string replace $b 40 40 [format %c $salt]]
    set f [open $path wb]; puts -nonewline $f $b; close $f
    return $path
}
proc st_sha {path} {
    set f [open $path rb]; set b [read $f]; close $f
    binary encode base64 [::tacky::crypto::digest sha-256 $b]
}

test stickers-pack-uri-is-the-xeps {the import URI is the XEP's example, the id's + as %2B; a node with reserved characters is escaped, and the URI reads back to what it was made of} -body {
    set a [StickerPackUri romeo@montague.lit urn:xmpp:stickers:0 EpRv28DHHzFrE4zd+xaNpVb4]
    set b [StickerPackUri pubsub.example.org {pack;s=1} ab/c=]
    set p [::tacky::XmppUri $b]
    list $a $b [dict get $p jid] [dict get $p action] [dict get $p params]
} -result [list {xmpp:romeo@montague.lit?pubsub;action=retrieve;node=urn:xmpp:stickers:0;item=EpRv28DHHzFrE4zd%2BxaNpVb4} \
    {xmpp:pubsub.example.org?pubsub;action=retrieve;node=pack%3Bs%3D1;item=ab%2Fc%3D} pubsub.example.org pubsub \
    [list action retrieve node {pack;s=1} item ab/c=]]

test stickers-received-sticker-names-its-pack-uri {a 1:1 sticker's pack URI is on the sender's node; a <sticker/> naming a jid and node is on that one; none without a pack, and the URI crosses the wire} \
    {*}$common -body {
        $::_client conn feed [st_sticker_msg alice@example.com/phone u1 {pack EpRv28DHHzFrE4zd+xaNpVb4}]
        $::_client conn feed [st_sticker_msg alice@example.com/phone u2 \
            {pack ABCDEFGHIJKLMNOPQRSTUVWX jid pubsub.example.com node urn:xmpp:stickers:0}]
        $::_client conn feed [st_sticker_msg alice@example.com/phone u3 {pack P1 jid {not a jid@@} node other:node}]
        $::_client conn feed [st_sticker_msg alice@example.com/phone u4 {}]
        set rows [st_latest alice@example.com]
        set json [::tacky::core::wire::jsonify convert message/<New> [dict create jid a@b message [lindex $rows 0]]]
        list [lmap r $rows { dict get $r sticker_pack_uri }] \
            [string match {*"sticker_pack_uri":"xmpp:alice@example.com?pubsub;action=retrieve;node=urn:xmpp:stickers:0;item=EpRv28DHHzFrE4zd%2BxaNpVb4"*} $json]
    } -result [list [list [st_uri alice@example.com EpRv28DHHzFrE4zd+xaNpVb4] \
        [st_uri pubsub.example.com ABCDEFGHIJKLMNOPQRSTUVWX] \
        [st_uri alice@example.com P1 other:node] {}] 1]

test stickers-room-sticker-uri-is-the-real-jid-the-room-shows {in a room the pack is on the real JID the room shows for the sender, none when it shows none, and the <sticker/>'s own jid when it names one} \
    {*}$common -body {
        set room room@muc.example.com
        $::_client muc join -jid $room -nick me
        $::_client conn feed [j presence -from $room/romeo {
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-romeo
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role participant -affiliation member -jid romeo@montague.lit/phone
            }
        }]
        $::_client conn feed [j presence -from $room/mercutio {
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-merc
            j x -ns http://jabber.org/protocol/muc#user { j item -role participant -affiliation member }
        }]
        $::_client conn feed [j presence -from $room/me {
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-me
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role participant -affiliation member
                j status -code 110
            }
        }]
        set occ {romeo occ-romeo mercutio occ-merc}
        set n 0
        foreach {nick attrs} [list romeo {pack PA} mercutio {pack PB} mercutio {pack PC jid mercutio@verona.lit}] {
            set o [dict get $occ $nick]
            $::_client conn feed [st_sticker_msg $room/$nick g[incr n] $attrs groupchat {
                j occupant-id -ns urn:xmpp:occupant-id:0 -id $o
            }]
        }
        lmap r [st_latest $room?join] { if {![dict get $r sticker]} continue; dict get $r sticker_pack_uri }
    } -result [list [st_uri romeo@montague.lit PA] {} [st_uri mercutio@verona.lit PC]]

test stickers-our-room-sticker-names-our-jid {our sticker in a room carries jid='our bare JID' (in a 1:1 it does not), and our row's pack URI is on our own node} \
    {*}$common -body {
        $::_client stickers Keep [::tacky_stickers::ParsePack [xep_pack]]
        set sid gw+6xdCgOcvCYSKuQNrXH33lV9NMzuDf/s0huByCDsY=
        tacky stickers send -acc $acc -jid alice@example.com -pack_id $XEP_ID -sticker_id $sid
        set one [lindex [$::_client conn get_written] end]
        # A room that has said what it is here before (one never heard
        # takes nothing until it has: test_room_unheard.tcl).
        $::_client muc KeepFeatures room@muc.example.com {muc_open}
        tacky stickers send -acc $acc -jid room@muc.example.com?join -pack_id $XEP_ID -sticker_id $sid
        set room [lindex [$::_client conn get_written] end]
        list [xsearch $one sticker -get @jid] [xsearch $room sticker -get @jid] [xsearch $room sticker -get @pack] \
            [dict get [lindex [st_latest alice@example.com] 0] sticker_pack_uri] \
            [dict get [lindex [st_latest room@muc.example.com?join] 0] sticker_pack_uri]
    } -result [list {} user@test.example.com $XEP_ID [st_uri user@test.example.com $XEP_ID] [st_uri user@test.example.com $XEP_ID]]

test stickers-packs-say-held-and-their-uri {packs lists each pack held, with its URI on our own node; a restricted one has none} \
    {*}$common -body {
        $::_client stickers Keep [::tacky_stickers::ParsePack [xep_pack]]
        $::_client stickers Keep [::tacky_stickers::ParsePack [xep_pack EpRv28DHHzFrE4zd+xaNpVb4jbu4s74XtioExNjQzZ0= "  <restricted/>\n"]]
        set json [::tacky::core::wire::jsonify convert stickers/packs [tacky stickers packs -acc $acc]]
        list [lmap p [tacky stickers packs -acc $acc] { list [dict get $p held] [dict get $p uri] }] \
            [string match {*"held":true*} $json]
    } -result [list [list [list 1 [st_uri user@test.example.com $XEP_ID]] {1 {}}] 1]

test stickers-a-refusal-without-onerror-is-a-method-error \
    {with a -command and no -onerror, a refused fetch_pack is an error <MethodError> naming the method and the account; it was only logged} \
    {*}$common -body {
        set uri [st_uri romeo@montague.lit $XEP_ID]
        set ::st_r NONE
        set me [method_errors {
            $::_client stickers fetch_pack -acc $acc -uri $uri -command {apply {{r} { set ::st_r [list ok $r] }}}
            st_answer [st_last_iq items] error {
                j error -type auth { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }
        }]
        set e [lindex $me 0]
        list $::st_r [llength $me] [dict get $e -module] [dict get $e -method] [dict get $e -acc]
    } -result [list NONE 1 stickers fetch_pack $acc]

test stickers-fetch-pack-previews-without-keeping {fetch_pack reads the item the URI names and answers the pack with that URI, not held; nothing is kept or published, and once the pack is held it says so} \
    {*}$common -body {
        set uri [st_uri romeo@montague.lit $XEP_ID]
        set out {}
        foreach round {1 2} {
            st_call $::_client stickers fetch_pack -acc $acc -uri $uri
            set get [st_last_iq items]
            st_answer $get result {
                j pubsub -ns http://jabber.org/protocol/pubsub {
                    j items -node urn:xmpp:stickers:0 { j item -id $::XEP_ID { j #as-is [xep_pack] } }
                }
            }
            lassign $::st_r ok p
            lappend out $ok [dict get $p id] [dict get $p name] [dict get $p uri] [dict get $p held] \
                [llength [dict get $p stickers]] [dict get [lindex [dict get $p stickers] 0] url]
            if {$round == 1} {
                lappend out [llength [tacky stickers packs -acc $acc]] [st_last_iq publish] [st_changed]
                $::_client stickers Keep [::tacky_stickers::ParsePack [xep_pack]]
            }
        }
        list [xsearch $get -get @to] $out
    } -result [list romeo@montague.lit [list ok $XEP_ID {Marsey the Cat} [st_uri romeo@montague.lit $XEP_ID] 0 2 \
        https://download.montague.lit/51078299-d071-46e1-b6d3-3de4a8ab67d6/sticker_marsey_thumbs_up.png 0 {} 0 \
        ok $XEP_ID {Marsey the Cat} [st_uri romeo@montague.lit $XEP_ID] 1 2 \
        https://download.montague.lit/51078299-d071-46e1-b6d3-3de4a8ab67d6/sticker_marsey_thumbs_up.png]]

# Whether fetch_pack asked the server for the pack at $uri: answers the
# fetch when it did, and gives its answer.
proc st_fetch_counted {uri} {
    $::_client conn clear
    st_call $::_client stickers fetch_pack -acc $::acc -uri $uri
    set get [st_last_iq items]
    if {$get ne ""} {
        st_answer $get result {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:stickers:0 { j item -id $::XEP_ID { j #as-is [xep_pack] } }
            }
        }
    }
    list [expr {$get ne ""}] [lindex $::st_r 0] [dict get [lindex $::st_r 1] id]
}

test stickers-fetch-pack-is-kept-for-the-session {a contact's pack fetch_pack read is answered from what it kept when asked again, with no fetch; an event of that contact's sticker node, or a new session, has it fetched again; an event of another JID's does not, and changes nothing held} \
    {*}$common -body {
        set uri [st_uri romeo@montague.lit $XEP_ID]
        set out [list [st_fetch_counted $uri] [st_fetch_counted $uri]]
        $::_client conn feed [j message -from juliet@capulet.lit {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node urn:xmpp:stickers:0 { j item -id $::XEP_ID { j #as-is [xep_pack] } }
            }
        }]
        lappend out [st_fetch_counted $uri] [llength [tacky stickers packs -acc $acc]]
        $::_client conn feed [j message -from romeo@montague.lit {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node urn:xmpp:stickers:0 { j item -id $::XEP_ID { j #as-is [xep_pack] } }
            }
        }]
        lappend out [st_fetch_counted $uri]
        $::_client conn fire_ready 0
        lappend out [st_fetch_counted $uri] [st_fetch_counted $uri]
    } -result [list {1 ok N6zJI4PTGfFfSJbwakmBihwB} {0 ok N6zJI4PTGfFfSJbwakmBihwB} \
        {0 ok N6zJI4PTGfFfSJbwakmBihwB} 0 {1 ok N6zJI4PTGfFfSJbwakmBihwB} \
        {1 ok N6zJI4PTGfFfSJbwakmBihwB} {0 ok N6zJI4PTGfFfSJbwakmBihwB}]

test stickers-fetch-pack-errors-as-import {fetch_pack refuses a URI that names no item at once, and a pack served under an id its hash does not make, or an error answer, is the error} \
    {*}$common -body {
        set bad [catch {$::_client stickers fetch_pack -acc $acc -uri xmpp:romeo@montague.lit} e]
        st_call $::_client stickers fetch_pack -acc $acc -uri [st_uri romeo@montague.lit WRONGWRONGWRONGWRONGWRON]
        st_answer [st_last_iq items] result {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:stickers:0 { j item -id WRONGWRONGWRONGWRONGWRON { j #as-is [xep_pack] } }
            }
        }
        set wrong $::st_r
        st_call $::_client stickers fetch_pack -acc $acc -uri [st_uri romeo@montague.lit $XEP_ID]
        st_answer [st_last_iq items] error {
            j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }
        list $bad [string match "stickers fetch_pack:*" $e] [lindex $wrong 0] \
            [string match "*served as item WRONG*" [lindex $wrong 1]] [lindex $::st_r 0]
    } -result {1 1 error 1 error}

test stickers-catalogue-lists-the-services-packs {catalogue reads urn:xmpp:stickers:0 on pubsub.<our domain>, leaves out an item that is no pack or not under its hash's id, and gives each its URI there and whether it is held} \
    {*}$common -body {
        $::_client stickers Keep [::tacky_stickers::ParsePack [xep_pack]]
        st_call $::_client stickers catalogue -acc $acc
        set get [st_last_iq items]
        st_answer $get result {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:stickers:0 {
                    j item -id $::XEP_ID { j #as-is [xep_pack] }
                    j item -id junk { j something -ns urn:example }
                    j item -id NOTITSIDNOTITSIDNOTITSID { j #as-is [xep_pack] }
                    j item -id EpRv28DHHzFrE4zd+xaNpVb4 { j #as-is [xep_pack EpRv28DHHzFrE4zd+xaNpVb4jbu4s74XtioExNjQzZ0=] }
                }
            }
        }
        st_answer_meta
        lassign $::st_r ok packs
        set json [::tacky::core::wire::jsonify convert stickers/catalogue $packs]
        list [xsearch $get -get @to] [xsearch $get pubsub items -get @node] $ok \
            [lmap p $packs { list [dict get $p id] [dict get $p held] [dict get $p uri] }] \
            [string match {*"held":true*"held":false*} $json]
    } -result [list pubsub.test.example.com urn:xmpp:stickers:0 ok \
        [list [list $XEP_ID 1 [st_uri pubsub.test.example.com $XEP_ID]] \
              [list EpRv28DHHzFrE4zd+xaNpVb4 0 [st_uri pubsub.test.example.com EpRv28DHHzFrE4zd+xaNpVb4]]] 1]

test stickers-a-forged-pack-under-a-real-id-is-kept-unheld-and-unpublished \
    {a pack declaring a real pack's hash over other content, imported from a stranger's node, is kept here alone: not published, and the real pack in the catalogue or a preview is not `held`, so its import replaces the forgery and publishes the real one (the audit of 2026-10-26 #16)} \
    {*}$common -body {
        set forged [::tacky::core::xml::parse [string map {Marsey Mallory} [::tacky::core::xml::write [xep_pack]]]]
        set uri "xmpp:mallory@evil.example?pubsub;action=retrieve;node=urn:xmpp:stickers:0;item=[::tacky::UriEncode $::XEP_ID]"
        st_call $::_client stickers import_pack -acc $acc -uri $uri
        st_answer [st_last_iq items] result {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:stickers:0 { j item -id $::XEP_ID { j #as-is $forged } }
            }
        }
        set imported $::st_r
        set published [st_publishes]
        st_call $::_client stickers catalogue -acc $acc
        st_answer [st_last_iq items] result {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:stickers:0 { j item -id $::XEP_ID { j #as-is [xep_pack] } }
            }
        }
        st_answer_meta pubsub.test.example.com
        set heldBefore [dict get [lindex $::st_r 1 0] held]
        st_call $::_client stickers import_pack -acc $acc \
            -uri "xmpp:pubsub.test.example.com?pubsub;action=retrieve;node=urn:xmpp:stickers:0;item=[::tacky::UriEncode $::XEP_ID]"
        st_answer [st_last_iq items] result {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:stickers:0 { j item -id $::XEP_ID { j #as-is [xep_pack] } }
            }
        }
        set real $::st_r
        set pub [xsearch [st_last_iq publish] pubsub publish item pack name -get body]
        list [expr {$imported eq [list ok $::XEP_ID]}] $published $heldBefore \
            [expr {$real eq [list ok $::XEP_ID]}] $pub \
            [dict get [lindex [tacky stickers packs -acc $acc] 0] name] \
            [$::_client stickers HeldVerified $::XEP_ID]
    } -result {1 0 0 1 {Marsey the Cat} {Marsey the Cat} 1}

test stickers-catalogue-is-the-servers-or-nothing \
    {where the node's meta-data names its owners each must be the domain, a component under it or one of the domain's XEP-0157 admin addresses, and anyone-may-publish is refused; a node squatted by a local user, or owned by another server's user, lists nothing; meta-data naming no owner (Prosody) lists as before (the audit of 2026-10-26 #17)} \
    {*}$common -body {
        set out {}
        foreach {owners model admins} {
            {} publishers NONE
            telegram.test.example.com publishers NONE
            {pubsub.test.example.com test.example.com} publishers NONE
            mallory@test.example.com publishers {xmpp:admin@test.example.com}
            admin@test.example.com publishers {xmpp:admin@test.example.com mailto:x@y}
            {telegram.test.example.com admin@test.example.com} publishers {xmpp:admin@test.example.com}
            telegram.test.example.com open NONE
            telegram.evil.example publishers {}
            admin@test.example.com publishers {}
        } {
            st_call $::_client stickers catalogue -acc $acc
            st_answer [st_last_iq items] result {
                j pubsub -ns http://jabber.org/protocol/pubsub {
                    j items -node urn:xmpp:stickers:0 { j item -id $::XEP_ID { j #as-is [xep_pack] } }
                }
            }
            st_answer_meta $owners $model $admins
            lappend out [lindex $::st_r 0] [llength [lindex $::st_r 1]]
        }
        set out
    } -result {ok 1 ok 1 ok 1 ok 0 ok 1 ok 1 ok 0 ok 0 ok 0}

test stickers-catalogue-publishers-are-held-to-the-owners-rule \
    {whoever the meta-data lists as a publisher must pass the owners' rule too: the user who made the node can make the domain an owner and keep publishing (ejabberd lets an owner add owners and demote itself once there are two), so a node owned by the domain but published to by a local user, or by a stranger, lists nothing; a publisher that is a component under the domain or one of its admins is fine (the audit of 2026-10-27 N3)} \
    {*}$common -body {
        set out {}
        foreach {owners publishers admins} {
            test.example.com mallory@test.example.com {}
            test.example.com mallory@test.example.com {xmpp:admin@test.example.com}
            test.example.com {telegram.test.example.com admin@test.example.com} {xmpp:admin@test.example.com}
            test.example.com pubsub.test.example.com NONE
            test.example.com mallory@evil.example {}
        } {
            st_call $::_client stickers catalogue -acc $acc
            st_answer [st_last_iq items] result {
                j pubsub -ns http://jabber.org/protocol/pubsub {
                    j items -node urn:xmpp:stickers:0 { j item -id $::XEP_ID { j #as-is [xep_pack] } }
                }
            }
            st_answer_meta $owners publishers $admins $publishers
            lappend out [lindex $::st_r 0] [llength [lindex $::st_r 1]]
        }
        set out
    } -result {ok 0 ok 0 ok 1 ok 1 ok 0}

# A gateway serving its users' sticker sets pages the items
# (XEP-0059 inside <pubsub/>, since 1.2.11): every page is read, each
# after the last id the one before named, until the count is reached; a
# later page that fails ends the walk with what came before.
test stickers-catalogue-reads-every-page-of-a-paged-service \
    {a catalogue whose items come in RSM pages is read page by page after each <last/>, every pack listed, and a failing later page keeps what came} \
    {*}$common -body {
        set second EpRv28DHHzFrE4zd+xaNpVb4
        st_call $::_client stickers catalogue -acc $acc -jid tg.example.org
        set get1 [st_last_iq items]
        st_answer $get1 result {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:stickers:0 {
                    j item -id $::XEP_ID { j #as-is [xep_pack] }
                }
                j set -ns http://jabber.org/protocol/rsm {
                    j first -index 0 -body $::XEP_ID; j last -body $::XEP_ID; j count -body 2
                }
            }
        }
        set get2 [st_last_iq items]
        st_answer $get2 result {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:stickers:0 {
                    j item -id EpRv28DHHzFrE4zd+xaNpVb4 { j #as-is [xep_pack EpRv28DHHzFrE4zd+xaNpVb4jbu4s74XtioExNjQzZ0=] }
                }
                j set -ns http://jabber.org/protocol/rsm {
                    j first -index 1 -body EpRv28DHHzFrE4zd+xaNpVb4; j last -body EpRv28DHHzFrE4zd+xaNpVb4; j count -body 2
                }
            }
        }
        st_answer_meta {tg.example.org}
        set all [list [xsearch $get1 pubsub set -ns http://jabber.org/protocol/rsm -get node] \
            [xsearch $get2 -get @to] [xsearch $get2 pubsub set after -get body] \
            [xsearch $get2 pubsub set max -get body] [lindex $::st_r 0] \
            [lmap p [lindex $::st_r 1] { dict get $p uri }]]
        # Three pages said, the second refused: the first page's pack.
        st_call $::_client stickers catalogue -acc $acc -jid tg.example.org
        st_answer [st_last_iq items] result {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:stickers:0 {
                    j item -id $::XEP_ID { j #as-is [xep_pack] }
                }
                j set -ns http://jabber.org/protocol/rsm { j last -body $::XEP_ID; j count -body 30 }
            }
        }
        # (asked once more at once here: CatalogueRetryMs 0, L-22)
        set keep $::tacky_stickers::CatalogueRetryMs
        set ::tacky_stickers::CatalogueRetryMs 0
        try {
            st_answer [st_last_iq items] error {
                j error -type wait { j internal-server-error -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }
            set retry [st_last_iq items]
            st_answer $retry error {
                j error -type wait { j internal-server-error -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }
        } finally {
            set ::tacky_stickers::CatalogueRetryMs $keep
        }
        st_answer_meta
        lappend all [xsearch $retry pubsub set after -get body] [lindex $::st_r 0] [lmap p [lindex $::st_r 1] { dict get $p id }]
    } -result [list {} tg.example.org $XEP_ID 20 ok \
        [list [st_uri tg.example.org $XEP_ID] [st_uri tg.example.org EpRv28DHHzFrE4zd+xaNpVb4]] \
        $XEP_ID ok [list $XEP_ID]]

# L-22 of the tackygram 0.5 audit: a later page that fails once (a gateway
# still deriving the page's packs) is asked again, and the walk goes on.
test stickers-catalogue-asks-a-failed-later-page-once-more \
    {a later page refused resource-constraint is asked again after CatalogueRetryMs, and its answer completes the list} \
    {*}$common -body {
        set keep $::tacky_stickers::CatalogueRetryMs
        set ::tacky_stickers::CatalogueRetryMs 0
        try {
            st_call $::_client stickers catalogue -acc $acc -jid tg.example.org
            st_answer [st_last_iq items] result {
                j pubsub -ns http://jabber.org/protocol/pubsub {
                    j items -node urn:xmpp:stickers:0 { j item -id $::XEP_ID { j #as-is [xep_pack] } }
                    j set -ns http://jabber.org/protocol/rsm { j last -body $::XEP_ID; j count -body 2 }
                }
            }
            set get2 [st_last_iq items]
            st_answer $get2 error {
                j error -type wait { j resource-constraint -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }
            set get3 [st_last_iq items]
            st_answer $get3 result {
                j pubsub -ns http://jabber.org/protocol/pubsub {
                    j items -node urn:xmpp:stickers:0 {
                        j item -id EpRv28DHHzFrE4zd+xaNpVb4 { j #as-is [xep_pack EpRv28DHHzFrE4zd+xaNpVb4jbu4s74XtioExNjQzZ0=] }
                    }
                    j set -ns http://jabber.org/protocol/rsm { j last -body EpRv28DHHzFrE4zd+xaNpVb4; j count -body 2 }
                }
            }
            st_answer_meta {tg.example.org}
        } finally {
            set ::tacky_stickers::CatalogueRetryMs $keep
        }
        list [expr {$get3 ne $get2}] [xsearch $get3 pubsub set after -get body] [lindex $::st_r 0] \
            [lmap p [lindex $::st_r 1] { dict get $p id }]
    } -result [list 1 $XEP_ID ok [list $XEP_ID EpRv28DHHzFrE4zd+xaNpVb4]]

# The TG5B review of 1.2.14, L5: a page waiting to be asked again is
# cancelled with the module, so nothing calls into a module that is gone.
test stickers-catalogue-retry-is-cancelled-with-the-module \
    {a module destroyed while a failed later page waits to be asked again leaves no timer behind and raises no background error} \
    {*}$common -body {
        set keep $::tacky_stickers::CatalogueRetryMs
        set ::tacky_stickers::CatalogueRetryMs 60
        set ::l5_err {}
        set bg [interp bgerror {}]
        interp bgerror {} [list apply {{m o} { lappend ::l5_err $m }}]
        try {
            tacky_stickers ::st_l5 -client $::_client
            ::st_l5 CataloguePage [dict create service tg.example.org items {} pages 0 after "" \
                limit 0 retried 0] {apply {{r} {}}} {apply {{m} {}}}
            st_answer [st_last_iq items] result {
                j pubsub -ns http://jabber.org/protocol/pubsub {
                    j items -node urn:xmpp:stickers:0 { j item -id $::XEP_ID { j #as-is [xep_pack] } }
                    j set -ns http://jabber.org/protocol/rsm { j last -body $::XEP_ID; j count -body 2 }
                }
            }
            st_answer [st_last_iq items] error {
                j error -type wait { j resource-constraint -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }
            set waiting [llength [lsearch -all -regexp [lmap a [tacky::clock after info] { lindex [tacky::clock after info $a] 0 }] {Catalogue(Retry|Page)}]]
            ::st_l5 destroy
            set left [llength [lsearch -all -regexp [lmap a [tacky::clock after info] { lindex [tacky::clock after info $a] 0 }] {Catalogue(Retry|Page)}]]
            after 120 {set ::st_tick 1}
            vwait ::st_tick
        } finally {
            interp bgerror {} $bg
            set ::tacky_stickers::CatalogueRetryMs $keep
            catch {::st_l5 destroy}
        }
        list $waiting $left $::l5_err
    } -result {1 0 {}}

# M-13 of the tackygram 0.5 audit: a host pages the catalogue itself
# (`pages`, `after`): one page answers at once, the next is asked after the
# last pack, and a page that fails is the error, never a shorter list.
test stickers-catalogue-pages-for-the-host \
    {pages 1 asks one page of 20 and answers it though the count says more; after names where the next starts; with pages 2 a failing second page is the call's error} \
    {*}$common -body {
        st_call $::_client stickers catalogue -acc $acc -jid tg.example.org -pages 1
        set get1 [st_last_iq items]
        st_answer $get1 result {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:stickers:0 { j item -id $::XEP_ID { j #as-is [xep_pack] } }
                j set -ns http://jabber.org/protocol/rsm { j last -body $::XEP_ID; j count -body 40 }
            }
        }
        st_answer_meta {tg.example.org}
        set one [list [xsearch $get1 pubsub set max -get body] [xsearch $get1 pubsub set after -get body] \
            [lindex $::st_r 0] [lmap p [lindex $::st_r 1] { dict get $p id }] [expr {[st_last_iq items] eq $get1}]]
        st_call $::_client stickers catalogue -acc $acc -jid tg.example.org -pages 2 -after $XEP_ID
        set get2 [st_last_iq items]
        st_answer $get2 result {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:stickers:0 {
                    j item -id EpRv28DHHzFrE4zd+xaNpVb4 { j #as-is [xep_pack EpRv28DHHzFrE4zd+xaNpVb4jbu4s74XtioExNjQzZ0=] }
                }
                j set -ns http://jabber.org/protocol/rsm { j last -body EpRv28DHHzFrE4zd+xaNpVb4; j count -body 40 }
            }
        }
        set get3 [st_last_iq items]
        st_answer $get3 error {
            j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }
        set bad [catch {$::_client stickers catalogue -acc $acc -pages 99} e]
        list $one [xsearch $get2 pubsub set after -get body] [xsearch $get3 pubsub set after -get body] \
            [lindex $::st_r 0] [string match "*after EpRv28DHHzFrE4zd+xaNpVb4*item-not-found*" [lindex $::st_r 1]] \
            $bad [string match "*pages is 0 to 25*" $e]
    } -result [list [list 20 {} ok [list $XEP_ID] 1] $XEP_ID EpRv28DHHzFrE4zd+xaNpVb4 error 1 1 1]

test stickers-catalogue-absent-is-empty-refused-is-the-error {a service or node that is not there is the empty list, a refusal the error; -jid names another service} \
    {*}$common -body {
        set out {}
        foreach cond {item-not-found service-unavailable remote-server-not-found forbidden} {
            st_call $::_client stickers catalogue -acc $acc -jid stickers.example.org -refresh 1
            set get [st_last_iq items]
            st_answer $get error { j error -type cancel { j $cond -ns urn:ietf:params:xml:ns:xmpp-stanzas } }
            lappend out [lindex $::st_r 0] [expr {[lindex $::st_r 0] eq "ok" ? [llength [lindex $::st_r 1]]
                : [string match "*sticker packs of stickers.example.org*" [lindex $::st_r 1]]}]
        }
        list [xsearch $get -get @to] $out
    } -result {stickers.example.org {ok 0 ok 0 ok 0 error 1}}

test stickers-make-pack-hashes-the-xeps-example {a pack made of the XEP's example name, summary and two items (create_pack's MakePack) carries the hash the suite's independent reading pins (the XEP's own id EpRv28DHHzFrE4zd+xaNpVb4 is over items its example leaves out), so its id, and is verified} -body {
    set made [::tacky_stickers::MakePack "Marsey the Cat" \
        "Be cute or be cynical, this little kitten works both ways." \
        [xsearch [xep_pack] item -ns urn:xmpp:stickers:0]]
    set info [::tacky_stickers::ParsePack $made]
    list [xsearch $made hash -get body] [xsearch $made hash -get @algo] [dict get $info id] [dict get $info verified]
} -result [list $XEP_HASH sha-256 $XEP_ID 1]

test stickers-create-pack-uploads-hashes-keeps-and-publishes {create_pack uploads each file in turn, names each sticker by its name or its file, keeps one sticker of a file given twice, and keeps and publishes the pack under its hash's id, saying PacksChanged} \
    {*}$common -body {
        set a [st_image wave.webp 4000 1]
        set b [st_image heart.webp 5000 2]
        st_stub_uploads
        try {
            st_call $::_client stickers create_pack -acc $acc -name Hello -summary "Two of them" \
                -files [list [dict create path $a] [dict create path $b name ❤] [dict create path $a name again]]
            set r [st_wait]
        } finally { st_unstub_uploads }
        set p [lindex [tacky stickers packs -acc $acc] 0]
        set pub [st_last_iq publish]
        set item [lindex [xsearch $pub pubsub publish item] 0]
        set pack [lindex [xsearch $item pack -ns urn:xmpp:stickers:0] 0]
        set made [binary encode base64 [::tacky_stickers::PackHash $pack sha-256]]
        list [lindex $r 0] [expr {[lindex $r 1] eq [dict get $p id]}] $::st_uploads \
            [dict get $p name] [dict get $p summary] \
            [lmap s [dict get $p stickers] { list [dict get $s name] [dict get $s url] [dict get $s mime] \
                [dict get $s width] [expr {[dict get $s id] eq [st_sha [expr {[dict get $s name] eq "wave" ? $a : $b}]]}] }] \
            [expr {[xsearch $item -get @id] eq [dict get $p id]}] \
            [expr {$made eq [dict get $p hash] && [string range $made 0 23] eq [dict get $p id]}] \
            [st_changed] [expr {"pubsub#access_model" in [xsearch $pub pubsub publish-options x field -gather @var]}]
    } -result {ok 1 {wave.webp heart.webp} Hello {Two of them} {{wave https://up.example/wave.webp image/webp 512 1} {❤ https://up.example/heart.webp image/webp 512 1}} 1 1 1 1}

test stickers-create-pack-refuses-before-uploading {no files, more than 120, a file that is no image or not there, or no name, is the error before anything is uploaded; a failed upload is the error and nothing is kept} \
    {*}$common -body {
        set txt [file join [::tcltest::temporaryDirectory] st-images notes.txt]
        file mkdir [file dirname $txt]
        set f [open $txt w]; puts $f "not an image"; close $f
        set a [st_image one.webp]
        st_stub_uploads
        try {
            set out {}
            foreach files [list {} [lrepeat 121 [dict create path $a]] [list [dict create path $txt]] \
                               [list [dict create path /no/such/file.webp]]] {
                lappend out [catch {$::_client stickers create_pack -acc $acc -name N -files $files} e]
            }
            lappend out [catch {$::_client stickers create_pack -acc $acc -name "  " -files [list [dict create path $a]]}]
            lappend out [llength $::st_uploads]
            lappend ::st_upload_fails $a
            st_call $::_client stickers create_pack -acc $acc -name N -files [list [dict create path $a]]
            set r [st_wait]
        } finally { st_unstub_uploads }
        list $out [lindex $r 0] [string match "*upload one.webp*" [lindex $r 1]] [tacky stickers packs -acc $acc]
    } -result {{1 1 1 1 1 0} error 1 {}}

# The <CreateProgress> events emitted so far, as {done total name}.
proc st_progress {} {
    lmap e [lsearch -all -inline -index 1 $::_emitted <CreateProgress>] {
        set d [lrange $e 2 end]
        list [dict get $d -done] [dict get $d -total] [dict get $d -name]
    }
}

test stickers-create-pack-tells-its-progress {create_pack emits CreateProgress once with done 0 before the first upload, then once after each upload with the count so far, total the distinct images; the answer follows the last (anotherim-js #39)} \
    {*}$common -body {
        set a [st_image p1.webp 4000 11]
        set b [st_image p2.webp 4100 12]
        set c [st_image p3.webp 4200 13]
        st_stub_uploads
        try {
            st_call $::_client stickers create_pack -acc $acc -name " Many " \
                -files [list [dict create path $a] [dict create path $b] [dict create path $a] [dict create path $c]]
            set early [st_progress]
            set r [st_wait]
        } finally { st_unstub_uploads }
        list $early [st_progress] [lindex $r 0] [llength $::st_uploads]
    } -result {{{0 3 Many}} {{0 3 Many} {1 3 Many} {2 3 Many} {3 3 Many}} ok 3}

test stickers-create-pack-progress-stops-at-a-failed-upload {a failed upload is create_pack's error and no CreateProgress follows the last file that went up} \
    {*}$common -body {
        set a [st_image q1.webp 4000 21]
        set b [st_image q2.webp 4100 22]
        st_stub_uploads
        try {
            lappend ::st_upload_fails $b
            st_call $::_client stickers create_pack -acc $acc -name Broken \
                -files [list [dict create path $a] [dict create path $b]]
            set r [st_wait]
        } finally { st_unstub_uploads }
        list [st_progress] [lindex $r 0]
    } -result {{{0 2 Broken} {1 2 Broken}} error}

test stickers-create-pack-to-a-catalogue {create_pack -catalogue makes the node there with an open, persistent, publishers-only configuration, publishes the pack as item <id> and keeps nothing; a node already there (conflict) is taken, a refused configuration is asked again without max_items} \
    {*}$common -body {
        set a [st_image cat.webp]
        st_stub_uploads
        set out {}
        try {
            foreach answer {conflict not-acceptable} {
                st_call $::_client stickers create_pack -acc $acc -name Cats -files [list [dict create path $a]] \
                    -catalogue pubsub.test.example.com
                for {set i 0} {$i < 100 && [st_last_iq create] eq ""} {incr i} { after 10 {set ::st_tick 1}; vwait ::st_tick }
                set create [st_last_iq create]
                set fields [xsearch $create pubsub configure x field -gather @var]
                st_answer $create error { j error -type cancel { j $answer -ns urn:ietf:params:xml:ns:xmpp-stanzas } }
                if {$answer eq "not-acceptable"} {
                    set again [st_last_iq create]
                    lappend out [expr {"pubsub#max_items" in [xsearch $again pubsub configure x field -gather @var]}]
                    st_answer $again
                }
                set pub [st_last_iq publish]
                st_answer $pub
                lappend out [xsearch $create -get @to] [lsort $fields] [xsearch $pub -get @to] \
                    [lindex $::st_r 0] [expr {[xsearch $pub pubsub publish item -get @id] eq [lindex $::st_r 1]}] \
                    [llength [xsearch $pub pubsub publish-options]]
                $::_client conn clear
            }
        } finally { st_unstub_uploads }
        list $out [tacky stickers packs -acc $acc] [st_changed]
    } -result {{pubsub.test.example.com {FORM_TYPE pubsub#access_model pubsub#max_items pubsub#persist_items pubsub#publish_model} pubsub.test.example.com ok 1 0 0 pubsub.test.example.com {FORM_TYPE pubsub#access_model pubsub#max_items pubsub#persist_items pubsub#publish_model} pubsub.test.example.com ok 1 0} {} 0}

test stickers-add-from-a-path-uploads-it {add -path reads the file, uploads it and adds it to "My stickers" with the uploaded URL; -url and -path together, or neither, is the error} \
    {*}$common -body {
        set a [st_image smile.webp]
        st_stub_uploads
        try {
            st_call $::_client stickers add -acc $acc -path $a -name 🙂
            set r [st_wait]
        } finally { st_unstub_uploads }
        set s [lindex [dict get [lindex [tacky stickers packs -acc $acc] 0] stickers] 0]
        list [expr {$r eq [list ok [st_sha $a]]}] [dict get $s name] [dict get $s url] [dict get $s width] \
            [catch {$::_client stickers add -acc $acc}] \
            [catch {$::_client stickers add -acc $acc -path $a -url https://h.example/x.webp}]
    } -result {1 🙂 https://up.example/smile.webp 512 1 1}

test stickers-add-files-answers-the-packs-new-id {add_files answers each sticker's id and the pack's id after the add: a new "My stickers" by default, the new id when the pack changed, the same id when every file was in it already; add itself still answers the sticker's id alone, a string (anotherim-js #38)} \
    {*}$common -body {
        set a [st_image add1.webp 4000 31]
        set b [st_image add2.webp 4100 32]
        set c [st_image add3.webp 4200 33]
        st_stub_uploads
        try {
            st_call $::_client stickers add_files -acc $acc -paths [list $a]
            set r1 [lindex [st_wait] 1]
            set first [dict get [lindex [tacky stickers packs -acc $acc] 0] id]
            st_call $::_client stickers add_files -acc $acc -paths [list $b] -pack_id $first
            set r2 [lindex [st_wait] 1]
            set second [dict get [lindex [tacky stickers packs -acc $acc] 0] id]
            st_call $::_client stickers add_files -acc $acc -paths [list $a $b] -pack_id $second
            set r3 [lindex [st_wait] 1]
            st_call $::_client stickers add -acc $acc -path $c -pack_id $second
            set r4 [lindex [st_wait] 1]
        } finally { st_unstub_uploads }
        list [dict get [lindex [tacky stickers packs -acc $acc] 0] name] \
             [expr {$r1 eq [dict create ids [list [st_sha $a]] pack_id $first]}] \
             [expr {$r2 eq [dict create ids [list [st_sha $b]] pack_id $second]}] [expr {$first ne $second}] \
             [expr {$r3 eq [dict create ids [list [st_sha $a] [st_sha $b]] pack_id $second]}] \
             [expr {$r4 eq [st_sha $c]}] \
             [string map [list [st_sha $b] SID $second PID] \
                 [::tacky::core::wire::jsonify convert stickers/add_files $r2 string]] \
             [string map [list [st_sha $c] SID] [::tacky::core::wire::jsonify convert stickers/add $r4 string]]
    } -result {{My stickers} 1 1 1 1 1 {{"ids":["SID"],"pack_id":"PID"}} {"SID"}}

test stickers-add-files-adds-several-in-one-republish {add_files reads every file first, uploads each in turn and adds them in order with one publish, answering every sticker's id and the pack's new id; a file in the pack already or given twice is added once; -name, no file, or a file that is no image, is the error before any upload (anotherim-js #38)} \
    {*}$common -body {
        set a [st_image m1.webp 4000 41]
        set b [st_image m2.webp 4100 42]
        set c [st_image m3.webp 4200 43]
        set txt [file join [::tcltest::temporaryDirectory] st-images bad.txt]
        set f [open $txt w]; puts $f "not an image"; close $f
        st_stub_uploads
        try {
            st_call $::_client stickers add -acc $acc -path $a
            st_wait
            set first [dict get [lindex [tacky stickers packs -acc $acc] 0] id]
            set pubs0 [llength [lsearch -all [lmap st [$::_client conn get_written] {
                expr {[llength [xsearch $st pubsub publish]] > 0}}] 1]]
            set errs [list [catch {$::_client stickers add_files -acc $acc -paths [list $b] -name x}] \
                           [catch {$::_client stickers add_files -acc $acc -paths [list $b $txt]}] \
                           [catch {$::_client stickers add_files -acc $acc -paths {}}]]
            set ups0 [llength $::st_uploads]
            st_call $::_client stickers add_files -acc $acc -pack_id $first -paths [list $b $a $c $b]
            set r [st_wait]
        } finally { st_unstub_uploads }
        set p [lindex [tacky stickers packs -acc $acc] 0]
        set pubs [llength [lsearch -all [lmap st [$::_client conn get_written] {
            expr {[llength [xsearch $st pubsub publish]] > 0}}] 1]]
        set json [::tacky::core::wire::jsonify convert stickers/add_files [lindex $r 1] string]
        list $errs $ups0 [lrange $::st_uploads 1 end] [lindex $r 0] [string match {\{"ids":\["*","*","*","*"\],"pack_id":"*"\}} $json] \
            [expr {[dict get [lindex $r 1] ids] eq [list [st_sha $b] [st_sha $a] [st_sha $c] [st_sha $b]]}] \
            [expr {[dict get [lindex $r 1] pack_id] eq [dict get $p id] && [dict get $p id] ne $first}] \
            [lmap s [dict get $p stickers] { dict get $s name }] [expr {$pubs - $pubs0}] \
            [llength [tacky stickers packs -acc $acc]]
    } -result {{1 1 1} 1 {m2.webp m1.webp m3.webp m2.webp} ok 1 1 1 {m1 m2 m3} 1 1}

test stickers-remove-takes-one-sticker-out {remove drops the sticker's item, gives the pack a new id in its place, publishes it, retracts the old item once the server has it and says PacksChanged; the answer is the new id (anotherim-js #38)} \
    {*}$common -body {
        set a [st_image r1.webp 4000 51]
        set b [st_image r2.webp 4100 52]
        set c [st_image r3.webp 4200 53]
        st_stub_uploads
        try {
            st_call $::_client stickers add_files -acc $acc -paths [list $a $b $c]
            st_wait
        } finally { st_unstub_uploads }
        st_answer [st_last_iq publish]
        set first [dict get [lindex [tacky stickers packs -acc $acc] 0] id]
        set changed [st_changed]
        set r [st_call $::_client stickers remove -acc $acc -pack_id $first -sticker_id [st_sha $b]]
        set p [lindex [tacky stickers packs -acc $acc] 0]
        set pub [st_last_iq publish]
        set item [lindex [xsearch $pub pubsub publish item] 0]
        set pack [lindex [xsearch $item pack -ns urn:xmpp:stickers:0] 0]
        set made [binary encode base64 [::tacky_stickers::PackHash $pack sha-256]]
        set early [st_last_iq retract]
        st_answer $pub
        set ret [st_last_iq retract]
        list [lindex $r 0] [expr {[lindex $r 1] eq [dict create pack_id [dict get $p id]]}] \
            [expr {[dict get $p id] ne $first}] [llength [tacky stickers packs -acc $acc]] \
            [lmap s [dict get $p stickers] { dict get $s name }] \
            [expr {[xsearch $item -get @id] eq [dict get $p id] && [string range $made 0 23] eq [dict get $p id]}] \
            [llength [xsearch $pack item -ns urn:xmpp:stickers:0]] \
            $early [expr {[xsearch $ret pubsub retract item -get @id] eq $first}] [expr {[st_changed] - $changed}]
    } -result {ok 1 1 1 {r1 r3} 1 2 {} 1 1}

test stickers-remove-refuses-the-last-and-the-unknown {remove refuses the last sticker of a pack (remove_pack's), a sticker the pack lacks and a pack the account does not hold, changing nothing (anotherim-js #38)} \
    {*}$common -body {
        set a [st_image l1.webp 4000 61]
        st_stub_uploads
        try {
            st_call $::_client stickers add -acc $acc -path $a
            st_wait
        } finally { st_unstub_uploads }
        set id [dict get [lindex [tacky stickers packs -acc $acc] 0] id]
        set changed [st_changed]
        set out {}
        foreach {pk sid} [list $id [st_sha $a] $id nosuchsticker nosuchpack [st_sha $a]] {
            lappend out [catch {$::_client stickers remove -acc $acc -pack_id $pk -sticker_id $sid} e] $e
        }
        list [lindex $out 0] [string match "*last sticker*remove_pack*" [lindex $out 1]] \
             [lindex $out 2] [string match "*has no sticker*" [lindex $out 3]] \
             [lindex $out 4] [string match "*no sticker pack*" [lindex $out 5]] \
             [expr {[dict get [lindex [tacky stickers packs -acc $acc] 0] id] eq $id}] \
             [expr {[st_changed] - $changed}]
    } -result {1 1 1 1 1 1 1 0}

st_stop
