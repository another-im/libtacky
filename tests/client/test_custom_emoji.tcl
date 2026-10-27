# XEP-0514 Emoji Markup (emojimarkup.tcl, message.tcl, since 1.1.9): custom
# emoji sent from a held sticker pack or named by their picture, kept on the
# row (its spans column, kind emoji) for the host and for a retry, inside an
# OMEMO 2 envelope and nowhere under the legacy profile; received ones become
# Message.custom_emoji, their pictures no attachments, their hashes recorded
# for the host's sticker-gated fetch (http download -auto 1 -sticker 1). The
# wire form over the XEP's examples is test_skeletons_messaging.tcl's.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@test.example.com
set common [tacky_env -mock conn -account $acc -extra-setup {
    $::_client omemo set_enabled -jid alice@example.com -value 0
    $::_client omemo set_enabled -jid bob@example.com -value 0
    $::_client conn configure -bound-jid user@test.example.com/res
    $::_client conn fire_ready 0
    $::_client conn clear
}]

# A held pack of one sticker (XEP-0449's example item, its hash the one the
# pack declares), what a host sends custom emoji from.
set PACK_ID N6zJI4PTGfFfSJbwakmBihwB
set KISS gw+6xdCgOcvCYSKuQNrXH33lV9NMzuDf/s0huByCDsY=
set KISS_URL https://download.montague.lit/51078299-d071-46e1-b6d3-3de4a8ab67d6/sticker_marsey_kiss.png
proc ce_pack {} {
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
  <hash xmlns='urn:xmpp:hashes:2' algo='sha-256'>N6zJI4PTGfFfSJbwakmBihwBdP6sPFSdhgKE5hzMH4w=</hash>
</pack>}]
}

proc ce_latest {jid} { dict get [$::_client message messagestore get latest $jid] messages }
proc ce_last {jid} { lindex [ce_latest $jid] end }
proc ce_sent {} {
    foreach st [lreverse [$::_client conn get_written]] {
        if {[dict get $st tag] eq "message"} { return $st }
    }
    return ""
}
set ::ceDir [file join [file dirname [info script]] fixtures messaging-xep]
# A fixture as the stream would hand it over (test_skeletons_messaging's sk_fx).
proc ce_fixture {name} {
    set fd [open [file join $::ceDir $name]]
    fconfigure $fd -encoding utf-8
    set t [read $fd]
    close $fd
    set t [string trim [string range $t [expr {[string first "-->" $t] + 3}] end]]
    regsub {^<([A-Za-z-]+)} $t "<\\1 xmlns='jabber:client'" t
    ::tacky::core::xml::parse $t
}

# A received message from bob@example.com/pc, made of the XEP's example 2
# (its body, markup and two shares) with id $id.
proc ce_feed_ex2 {id} {
    set m [ce_fixture xep0514-ex2.xml]
    dict set m attrs from bob@example.com/pc
    dict set m attrs to user@test.example.com/res
    dict set m attrs id $id
    $::_client conn feed $m
    update idletasks
}

# --- sending --------------------------------------------------------------

test custom-emoji-send-from-a-held-pack \
    {a send naming a sticker of a held pack carries a XEP-0394 <markup/> with the <emoji/> over its span and the picture's XEP-0447 <file-sharing/>, keeps the body as written, and the row's custom_emoji names the picture} \
    {*}$common -body {
        $::_client stickers Keep [::tacky_stickers::ParsePack [ce_pack]]
        tacky message send -acc $acc -chat alice@example.com -body "hi :kiss: there" \
            -custom_emoji [list [dict create begin 3 end 9 pack_id $PACK_ID sticker_id $KISS]]
        set st [ce_sent]
        set span [lindex [xsearch $st markup -ns urn:xmpp:markup:0 span] 0]
        set row [ce_last alice@example.com]
        list [xsearch $st body -get body] \
            [xsearch $span -get @start] [xsearch $span -get @end] \
            [xsearch $span emoji -ns urn:xmpp:markup:emoji:0 -get @name] \
            [xsearch $span emoji hash -get body] \
            [xsearch $st file-sharing -ns urn:xmpp:sfs:0 file media-type -get body] \
            [xsearch $st file-sharing file hash -get body] \
            [xsearch $st file-sharing sources url-data -get @target] \
            [dict get $row content body] [dict get $row custom_emoji] \
            [llength [dict getdef $row content attachments {}]]
    } -result [list "hi :kiss: there" 3 9 😘 $KISS image/png $KISS $KISS_URL "hi :kiss: there" \
        [list [dict create begin 3 end 9 name 😘 algo sha-256 hash $KISS url $KISS_URL \
            media_type image/png size 67016 width 512 height 512]] 0]

test custom-emoji-send-naming-the-picture \
    {a send naming the picture itself (algo, hash, https url) goes out with it; two emoji of one picture share one <file-sharing/>; an insertion (begin == end) is kept} \
    {*}$common -body {
        tacky message send -acc $acc -chat alice@example.com -body ":p: and :p:" \
            -custom_emoji {{begin 0 end 3 name p algo sha-256 hash AAAA url https://e.example/p.webp media_type image/webp}
                           {begin 8 end 11 algo sha-256 hash AAAA url https://e.example/p.webp}
                           {begin 11 end 11 algo sha-256 hash BBBB url https://e.example/q.webp}}
        set st [ce_sent]
        list [lmap s [xsearch $st markup span] {list [xsearch $s -get @start] [xsearch $s -get @end]}] \
            [llength [xsearch $st file-sharing -ns urn:xmpp:sfs:0]] \
            [lmap e [dict get [ce_last alice@example.com] custom_emoji] {list [dict get $e begin] [dict get $e end] [dict get $e hash]}]
    } -result {{{0 3} {8 11} {11 11}} 2 {{0 3 AAAA} {8 11 AAAA} {11 11 BBBB}}}

test custom-emoji-bad-entries-are-refused-before-anything \
    {offsets out of the body, no such sticker, a picture with no hash or a plain-http url fail the send, and nothing is stored or sent} \
    {*}$common -body {
        set n [llength [$::_client conn get_written]]
        set errs {}
        foreach ce [list {{begin 2 end 1 algo sha-256 hash AAAA url https://e.example/p}} \
                         {{begin 0 end 40 algo sha-256 hash AAAA url https://e.example/p}} \
                         {{begin 0 end 1 pack_id nope sticker_id x}} \
                         {{begin 0 end 1 url https://e.example/p}} \
                         {{begin 0 end 1 algo sha-256 hash AAAA url http://e.example/p}}] {
            lappend errs [catch {tacky message send -acc $acc -chat alice@example.com -body ":x:" -custom_emoji $ce}]
        }
        list $errs [expr {[llength [$::_client conn get_written]] - $n}] [llength [ce_latest alice@example.com]]
    } -result {{1 1 1 1 1} 0 0}

test custom-emoji-a-reply-moves-the-spans-past-the-quote \
    {in a reply whose wire body starts with the quote, the <emoji/> span is moved past it, and the row keeps the offsets as given} \
    {*}$common -body {
        tacky message send -acc $acc -chat alice@example.com -body "first"
        set ts [dict get [ce_last alice@example.com] timestamp]
        tacky message send -acc $acc -chat alice@example.com -body ":p:" -reply_to_ts $ts \
            -custom_emoji {{begin 0 end 3 algo sha-256 hash AAAA url https://e.example/p.webp}}
        set st [ce_sent]
        set wire [xsearch $st body -get body]
        set span [lindex [xsearch $st markup span] 0]
        list [string range $wire [xsearch $span -get @start] [expr {[xsearch $span -get @end] - 1}]] \
            [dict get [lindex [dict get [ce_last alice@example.com] custom_emoji] 0] begin]
    } -result {:p: 0}

test custom-emoji-a-retry-sends-them-again \
    {a row still pending is retried with its markup and pictures, rebuilt from the row} \
    {*}$common -body {
        $::_client message messagestore store [list [dict create \
            timestamp 100 chat_jid alice@example.com from_jid user@test.example.com/res body ":p:" \
            server_id "" own_id retry-ce raw_xml "" server_status pending \
            spans [list [dict create kind emoji begin 0 end 3 name p hashes {sha-256 AAAA} \
                url https://e.example/p.webp media_type image/webp size 10 width 8 height 8]]]]
        $::_client conn clear
        $::_client message RetryPending
        set st [ce_sent]
        list [xsearch $st markup span -get @start] [xsearch $st markup span emoji -get @name] \
            [xsearch $st file-sharing sources url-data -get @target] [xsearch $st file-sharing file width -get body]
    } -result {0 p https://e.example/p.webp 8}

# --- receiving ------------------------------------------------------------

test custom-emoji-received-are-message-custom-emoji \
    {the XEP's example 2 is a text row whose custom_emoji name both pictures (sha3-256, their https urls, 64x64), and its two shares are no attachments} \
    {*}$common -body {
        ce_feed_ex2 ex2-a
        set row [ce_last bob@example.com]
        list [dict get $row content type] [llength [dict getdef $row content attachments {}]] \
            [lmap e [dict get $row custom_emoji] {
                list [dict get $e begin] [dict get $e end] [dict get $e name] [dict get $e algo] \
                    [dict get $e url] [dict get $e media_type] [dict get $e size] [dict get $e width]
            }]
    } -result {text 0 {{34 44 laughing sha3-256 https://download.montague.lit/d51e8d71-98a3-4dd7-be64-cb4c778c90d2/laughing.png image/png 8391 64} {69 80 pondering sha3-256 https://download.montague.lit/16c8bc69-f4b2-4772-8db3-74fca5e2a275/pondering.png image/png 6129 64}}}

test custom-emoji-received-hashes-gate-the-fetch \
    {a received picture's hashes are recorded under its url for its sender, so the sticker-gated fetch judges the bytes: another body mismatches, and another sender's share is not judged by them} \
    {*}$common -body {
        ce_feed_ex2 ex2-b
        set url https://download.montague.lit/d51e8d71-98a3-4dd7-be64-cb4c778c90d2/laughing.png
        set path [file join [temporaryDirectory] ce-[pid].png]
        set f [open $path wb]; puts -nonewline $f "not the picture"; close $f
        set out [list [lsort [$::_client file ExpectedHashes $url bob@example.com]] \
            [$::_client file HashVerdictFile $url bob@example.com/pc $path] \
            [$::_client file HashVerdictFile $url mallory@example.com $path]]
        file delete $path
        set out
    } -result {{{id-blake2b256 a5wIaBMtKT+Rs4TSc0C4ciWb5bmA3GCBv3xIUBxpKGA=} {sha3-256 jMbLbIw1lfDhNVrE1wtB8C1R94OXKbyq/i8DUmHiHs8=}} mismatch unknown}

test custom-emoji-a-picture-without-a-https-source-has-no-url \
    {an emoji whose share names a plain-http source, or that matches no share, is kept with url "" (shown as its text)} \
    {*}$common -body {
        $::_client conn feed [j message -type chat -id ce-http -from bob@example.com/pc -to user@test.example.com/res {
            j body -body ":a: :b:"
            j markup -ns urn:xmpp:markup:0 {
                j span -start 0 -end 3 { j emoji -ns urn:xmpp:markup:emoji:0 -name a { j hash -ns urn:xmpp:hashes:2 -algo sha-256 -body AAAA } }
                j span -start 4 -end 7 { j emoji -ns urn:xmpp:markup:emoji:0 -name b { j hash -ns urn:xmpp:hashes:2 -algo sha-256 -body BBBB } }
            }
            j file-sharing -ns urn:xmpp:sfs:0 {
                j file -ns urn:xmpp:file:metadata:0 { j hash -ns urn:xmpp:hashes:2 -algo sha-256 -body AAAA }
                j sources { j url-data -ns http://jabber.org/protocol/url-data -target http://e.example/a.png }
            }
        }]
        update idletasks
        set row [ce_last bob@example.com]
        list [lmap e [dict get $row custom_emoji] {list [dict get $e name] [dict get $e url]}] \
            [llength [dict getdef $row content attachments {}]]
    } -result {{{a {}} {b {}}} 0}

test custom-emoji-out-of-the-body-are-dropped \
    {a span past the end of the body, or with end before start, is no custom emoji} \
    {*}$common -body {
        $::_client conn feed [j message -type chat -id ce-out -from bob@example.com/pc -to user@test.example.com/res {
            j body -body ":a:"
            j markup -ns urn:xmpp:markup:0 {
                j span -start 0 -end 9 { j emoji -ns urn:xmpp:markup:emoji:0 { j hash -ns urn:xmpp:hashes:2 -algo sha-256 -body AAAA } }
                j span -start 2 -end 1 { j emoji -ns urn:xmpp:markup:emoji:0 { j hash -ns urn:xmpp:hashes:2 -algo sha-256 -body AAAA } }
            }
        }]
        update idletasks
        dict exists [ce_last bob@example.com] custom_emoji
    } -result 0

test custom-emoji-a-correction-replaces-them \
    {a correction carrying markup gives the row its emoji; one with none takes them away} \
    {*}$common -body {
        ce_feed_ex2 ex2-c
        set before [llength [dict get [ce_last bob@example.com] custom_emoji]]
        $::_client conn feed [j message -type chat -id ce-fix -from bob@example.com/pc -to user@test.example.com/res {
            j body -body ":x: fixed"
            j replace -ns urn:xmpp:message-correct:0 -id ex2-c
            j markup -ns urn:xmpp:markup:0 {
                j span -start 0 -end 3 { j emoji -ns urn:xmpp:markup:emoji:0 -name x { j hash -ns urn:xmpp:hashes:2 -algo sha-256 -body CCCC } }
            }
        }]
        update idletasks
        set mid [lmap e [dict get [ce_last bob@example.com] custom_emoji] {dict get $e name}]
        $::_client conn feed [j message -type chat -id ce-fix2 -from bob@example.com/pc -to user@test.example.com/res {
            j body -body "plain now"
            j replace -ns urn:xmpp:message-correct:0 -id ex2-c
        }]
        update idletasks
        list $before $mid [dict exists [ce_last bob@example.com] custom_emoji] \
            [dict get [ce_last bob@example.com] content body]
    } -result {2 x 0 {plain now}}

test custom-emoji-feature-is-advertised \
    {our disco features name urn:xmpp:markup:emoji:0} \
    {*}$common -body {
        expr {"urn:xmpp:markup:emoji:0" in [dict get [$::_client caps own] features]}
    } -result 1

# --- under OMEMO -------------------------------------------------------------

proc ce_under_omemo {p} {
    set ::_enc_seen {}
    set ::_enc_profile $p
    rename ::tacky_omemo::Snit_methodencrypt_message ::tacky_omemo::Snit_methodencrypt_message.real
    proc ::tacky_omemo::Snit_methodencrypt_message {type selfns win self chatJid plaintext {extra {}}} {
        set ::_enc_seen $extra
        if {$::_enc_profile eq "legacy"} { set extra {} }
        return [list [j encrypted -ns [::xmpp::client::omemo::ns $::_enc_profile] { j payload -body ZmFrZQ== }]]
    }
    try {
        $::_client omemo set_enabled -jid alice@example.com -value 1
        $::_client conn clear
        tacky message send -acc $::acc -chat alice@example.com -body ":p:" \
            -custom_emoji {{begin 0 end 3 algo sha-256 hash AAAA url https://e.example/p.webp}}
        return [list [lmap n $::_enc_seen {dict get $n tag}] [ce_sent]]
    } finally {
        rename ::tacky_omemo::Snit_methodencrypt_message {}
        rename ::tacky_omemo::Snit_methodencrypt_message.real ::tacky_omemo::Snit_methodencrypt_message
    }
}

test custom-emoji-under-omemo-2-ride-inside-the-envelope \
    {an encrypted send hands the markup and the picture's share to the envelope and writes neither beside the ciphertext} \
    {*}$common -body {
        lassign [ce_under_omemo v2] tags st
        list [expr {"markup" in $tags}] [expr {"file-sharing" in $tags}] \
            [llength [xsearch $st markup]] [llength [xsearch $st file-sharing]]
    } -result {1 1 0 0}

test custom-emoji-under-legacy-omemo-nothing-beside-the-ciphertext \
    {under the legacy profile, which carries no extras, neither the markup nor the share is on the wire} \
    {*}$common -body {
        lassign [ce_under_omemo legacy] tags st
        list [llength [xsearch $st markup]] [llength [xsearch $st file-sharing]]
    } -result {0 0}

cleanupTests
