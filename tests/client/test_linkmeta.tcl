# XEP-0511 Link Metadata (tacky/xmpp/messages/linkpreview.tcl, since 1.1.6):
# the setting `link_previews` (never, sender, always), a preview made by
# the sender over the public-only path and attached to what it sends
# (inside an OMEMO 2 envelope, never beside a ciphertext), a send that
# waits SEND_WAIT_MS at most, and a received preview shown as the sender
# attached it, nothing fetched. The page fetches go through the module's
# -fetchcmd here (lm_fake), except where the transfer object's own refusals
# are the point. The wire form over the spec's example is
# test_skeletons_messaging.tcl's.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@test.example.com
set common [tacky_env -mock conn -account $acc]

proc until {script {timeout 5000}} {
    set end [expr {[clock milliseconds] + $timeout}]
    while {![uplevel 1 [list expr $script]]} {
        if {[clock milliseconds] > $end} { return 0 }
        set ::_tick_[incr ::_tickn] 0
        after 20 [list set ::_tick_$::_tickn 1]
        vwait ::_tick_$::_tickn
    }
    return 1
}

# A PNG's signature and some bytes: what sniff takes for image/png.
set ::lm_png "\x89PNG\r\n\x1a\n[string repeat \x00\x01\x02\x03 16]"
set ::lm_png_uri "data:image/png;base64,[binary encode base64 $::lm_png]"

# The pages lm_fake serves: url -> {code BYTES ?delay MS?}; a url not here
# fails as no route would, and a delay of -1 never answers. Every fetch is
# recorded in ::lm_fetched.
set ::lm_pages {}
set ::lm_fetched {}
proc lm_fake {url max ms path command} {
    lappend ::lm_fetched $url
    if {![dict exists $::lm_pages $url]} {
        after 0 [list {*}$command [dict create status error code 0 error "no route" message "no route"]]
        return
    }
    lassign [dict get $::lm_pages $url] code bytes delay
    set ch [open $path wb]
    puts -nonewline $ch [string range $bytes 0 [expr {$max - 1}]]
    close $ch
    set result [dict create status ok code $code url $url]
    if {[string length $bytes] > $max} {
        set result [dict create status error code 0 error "too large" message "too large"]
    }
    if {$delay eq ""} { set delay 0 }
    if {$delay >= 0} { after $delay [list {*}$command $result] }
}

proc lm_page {title {image ""}} {
    set img [expr {$image eq "" ? "" : "<meta property=\"og:image\" content=\"$image\">"}]
    return "<!doctype html><html><head><meta charset=\"utf-8\"><title>Fallback</title>
<meta property=\"og:title\" content=\"$title\">
<meta property=\"og:description\" content=\"A page &amp; its words\">
<meta property=\"og:site_name\" content=\"Example\">$img
</head><body>[string repeat x 100]</body></html>"
}

proc lm_setup {{mode always}} {
    set ::lm_pages {}
    set ::lm_fetched {}
    tacky setting set -key link_previews -value $mode
    $::_client linkmeta configure -fetchcmd lm_fake
    $::_client omemo set_enabled -jid bob@example.com -value 0
}

proc lm_rows {chat} { dict get [$::_client message messagestore get latest $chat] messages }
proc lm_last {chat} { lindex [lm_rows $chat] end }
proc lm_written {} {
    lmap s [$::_client conn get_written] {
        if {[dict get $s tag] ne "message"} continue
        set s
    }
}
proc lm_desc {stanza} {
    xsearch $stanza Description -ns http://www.w3.org/1999/02/22-rdf-syntax-ns#
}

# A received message with one description of $url, its image $image.
proc lm_feed {id body url {image ""} {title "The Best Webpage"}} {
    set d [linkmeta::description [dict create about $url title $title \
        description "Words" site_name "Example Website" \
        images [expr {$image eq "" ? {} : [list $image]}]]]
    $::_client conn feed [j message -type chat -id $id -from bob@example.com/pc {
        j body -body $body
        j #as-is $d
    }]
}

# --- the pure procs --------------------------------------------------------

test linkmeta-page-meta-is-read-opengraph-first \
    {a page's og: properties win over twitter: and <title>, entities are decoded, and a root-relative or scheme-relative og:image is made absolute https} \
    -body {
        set a [linkmeta::parse_html {<html><head><title>T &amp; t</title>
<meta name="twitter:title" content="Tw"><meta property='og:title' content='O &#x41;&#66;'>
<meta name=description content="plain"><meta property="og:image" content="/i.png">
</head>} https://ex.example/page]
        set b [linkmeta::parse_html {<head><title>Only &lt;title&gt;</title><meta property="og:image" content="//cdn.example/i.png"></head>} https://ex.example/]
        set c [linkmeta::parse_html {<head><meta property="og:image" content="http://cdn.example/i.png"></head>} https://ex.example/]
        list [dict get $a title] [dict get $a description] [dict get $a image] \
            [dict get $b title] [dict get $b image] [dict get $c image]
    } -result {{O AB} plain https://ex.example/i.png {Only <title>} https://cdn.example/i.png {}}

test linkmeta-first-url-leaves-the-sentence-its-punctuation \
    {the first https link of a body, without a trailing period or an unbalanced parenthesis; http and none give nothing} \
    -body {
        list [linkmeta::first_url "see https://ex.example/a?b=1."] \
            [linkmeta::first_url "(https://ex.example/wiki/X_(y))"] \
            [linkmeta::first_url "http://ex.example/ and nothing"] \
            [linkmeta::first_url "no link"]
    } -result {https://ex.example/a?b=1 https://ex.example/wiki/X_(y) {} {}}

test linkmeta-sanitize-keeps-what-may-be-shown \
    {a received preview counts only about a link in the body; texts lose control and bidi characters and are cut; the image only as a data: URI its bytes confirm} \
    -body {
        set body "look https://ex.example/p"
        set ok [linkmeta::sanitize [dict create url https://ex.example/p \
            title "A‮B\x07 C" description [string repeat d 1200] site S image $::lm_png_uri] $body]
        set svg "data:image/png;base64,[binary encode base64 {<svg xmlns="http://www.w3.org/2000/svg"/>}]"
        set big "data:image/png;base64,[binary encode base64 $::lm_png[string repeat x 70000]]"
        list [dict get $ok title] [string length [dict get $ok description]] \
            [expr {[dict get $ok image] eq $::lm_png_uri}] \
            [linkmeta::sanitize [dict create url https://other.example/ title T] $body] \
            [dict get [linkmeta::sanitize [dict create url https://ex.example/p title T image https://ex.example/i.png] $body] image] \
            [dict get [linkmeta::sanitize [dict create url https://ex.example/p title T image $svg] $body] image] \
            [dict get [linkmeta::sanitize [dict create url https://ex.example/p title T image $big] $body] image] \
            [linkmeta::sanitize [dict create url https://ex.example/p] $body]
    } -result {{A B C} 1000 1 {} {} {} {} {}}

# --- receiving ---------------------------------------------------------------

test linkmeta-received-preview-is-shown-as-attached \
    {under the default setting (sender) a received description of a link in the body is Message.link_metadata, its data: image kept} \
    {*}$common -body {
        lm_setup sender
        tacky setting set -key link_previews -value ""
        lm_feed r1 "I wanted to mention https://the.link.example.com/what" \
            https://the.link.example.com/what $::lm_png_uri
        set lm [lindex [dict get [lm_last bob@example.com] link_metadata] 0]
        list [dict get $lm url] [dict get $lm title] [dict get $lm description] [dict get $lm site] \
            [expr {[dict get $lm image] eq $::lm_png_uri}]
    } -result {https://the.link.example.com/what {The Best Webpage} Words {Example Website} 1}

test linkmeta-a-receiver-never-fetches \
    {a received preview naming its image by URL is shown without one, and nothing is fetched for it, even under always} \
    {*}$common -body {
        lm_setup always
        lm_feed r2 "see https://ex.example/p" https://ex.example/p https://ex.example/tracker.png
        set lm [lindex [dict get [lm_last bob@example.com] link_metadata] 0]
        list [dict get $lm title] [dict get $lm image] $::lm_fetched
    } -result {{The Best Webpage} {} {}}

test linkmeta-received-preview-of-a-link-not-in-the-body-is-dropped \
    {a description about a link the body does not have is not shown} \
    {*}$common -body {
        lm_setup sender
        lm_feed r3 "see https://ex.example/p" https://bank.example/login
        dict exists [lm_last bob@example.com] link_metadata
    } -result 0

test linkmeta-received-preview-of-a-link-the-body-only-starts-with-is-dropped \
    {M25: a description about a URL the body has only as the start of a longer link is not shown; one the body has whole, in brackets and before a full stop, is} \
    {*}$common -body {
        lm_setup sender
        lm_feed r31 "see https://bank.example.evil/login" https://bank.example
        set prefix [dict exists [lm_last bob@example.com] link_metadata]
        lm_feed r32 "see (https://ex.example/p)." https://ex.example/p
        set whole [dict exists [lm_last bob@example.com] link_metadata]
        list $prefix $whole [linkmeta::in_body https://a.example/x "https://a.example/xy"] \
            [linkmeta::in_body https://a.example/x "go https://a.example/x, now"]
    } -result {0 1 0 1}

test linkmeta-a-correction-that-drops-the-link-drops-the-preview \
    {a correction whose body no longer has the previewed link shows no preview (final audit L5); one that keeps it keeps the preview} \
    {*}$common -body {
        lm_setup sender
        lm_feed r6 "see https://ex.example/p" https://ex.example/p
        set before [dict exists [lm_last bob@example.com] link_metadata]
        $::_client conn feed [j message -type chat -id r6b -from bob@example.com/pc {
            j body -body "see https://ex.example/p again"
            j replace -ns urn:xmpp:message-correct:0 -id r6
        }]
        set kept [dict exists [lm_last bob@example.com] link_metadata]
        $::_client conn feed [j message -type chat -id r6c -from bob@example.com/pc {
            j body -body "see https://bank.example/login"
            j replace -ns urn:xmpp:message-correct:0 -id r6
        }]
        list $before $kept [dict exists [lm_last bob@example.com] link_metadata] \
            [dict get [lm_last bob@example.com] content body]
    } -result {1 1 0 {see https://bank.example/login}}

test linkmeta-never-keeps-and-shows-nothing \
    {under never a received preview is not kept; one kept under sender is hidden while never holds and shown again after} \
    {*}$common -body {
        lm_setup never
        lm_feed r4 "see https://ex.example/p" https://ex.example/p
        set kept [dict exists [lm_last bob@example.com] link_metadata]
        tacky setting set -key link_previews -value sender
        set later [dict exists [lm_last bob@example.com] link_metadata]
        lm_feed r5 "and https://ex.example/q" https://ex.example/q
        set shown [dict exists [lm_last bob@example.com] link_metadata]
        tacky setting set -key link_previews -value never
        set hidden [dict exists [lm_last bob@example.com] link_metadata]
        tacky setting set -key link_previews -value sender
        list $kept $later $shown $hidden [dict exists [lm_last bob@example.com] link_metadata]
    } -result {0 0 1 0 1}

# --- sending -----------------------------------------------------------------

test linkmeta-send-under-always-attaches-the-preview \
    {under always a send fetches the body's link, holds the stanza until the preview is there, then writes it with the <rdf:Description/> and its data: image; the row carries it} \
    {*}$common -body {
        lm_setup always
        dict set ::lm_pages https://ex.example/p [list 200 [lm_page Hello https://ex.example/i.png] 30]
        dict set ::lm_pages https://ex.example/i.png [list 200 $::lm_png]
        $::_client conn clear
        tacky message send -acc $acc -chat bob@example.com -body "look https://ex.example/p"
        set early [llength [lm_written]]
        until {[llength [lm_written]] > 0}
        set st [lindex [lm_written] end]
        set d [lindex [lm_desc $st] 0]
        set lm [lindex [dict get [lm_last bob@example.com] link_metadata] 0]
        list $early $::lm_fetched [dict get [lindex [linkmeta::parse $st] 0] about] \
            [xsearch $d title -ns https://ogp.me/ns# -get body] \
            [expr {[xsearch $d image -ns https://ogp.me/ns# -get body] eq $::lm_png_uri}] \
            [dict get $lm title] [dict get $lm description] [dict get $lm site] \
            [xsearch $st body -get body]
    } -result {0 {https://ex.example/p https://ex.example/i.png} https://ex.example/p Hello 1 Hello {A page & its words} Example {look https://ex.example/p}}

test linkmeta-send-under-sender-fetches-nothing \
    {under the default setting, and with -link_preview 0 under always, a send fetches nothing and attaches nothing} \
    {*}$common -body {
        lm_setup sender
        dict set ::lm_pages https://ex.example/p [list 200 [lm_page Hello]]
        $::_client conn clear
        tacky message send -acc $acc -chat bob@example.com -body "look https://ex.example/p"
        tacky setting set -key link_previews -value always
        tacky message send -acc $acc -chat bob@example.com -body "again https://ex.example/p" -link_preview 0
        list [llength [lm_written]] [lmap s [lm_written] {llength [lm_desc $s]}] $::lm_fetched \
            [dict exists [lm_last bob@example.com] link_metadata]
    } -result {2 {0 0} {} 0}

test linkmeta-send-waits-a-bounded-time \
    {a page that never answers holds the send SEND_WAIT_MS at most: the message then goes without a preview} \
    {*}$common -body {
        set wait $::linkmeta::SEND_WAIT_MS
        set ::linkmeta::SEND_WAIT_MS 150
        try {
        lm_setup always
        dict set ::lm_pages https://slow.example/ [list 200 [lm_page Slow] -1]
        $::_client conn clear
        set t0 [clock milliseconds]
        tacky message send -acc $acc -chat bob@example.com -body "slow https://slow.example/"
        set early [llength [lm_written]]
        set sent [until {[llength [lm_written]] > 0} 3000]
        list $early $sent [expr {[clock milliseconds] - $t0 >= 150}] \
            [llength [lm_desc [lindex [lm_written] end]]] \
            [dict exists [lm_last bob@example.com] link_metadata]
        } finally {
            set ::linkmeta::SEND_WAIT_MS $wait
        }
    } -result {0 1 1 0 0}

test linkmeta-a-link-corrected-away-before-the-line-left-takes-its-preview \
    {a line waiting for its preview, corrected: with the link gone it goes at once, without a preview, and the row has none; with the link still there it goes with it} \
    {*}$common -body {
        lm_setup always
        set out {}
        foreach {body page} {"never mind" p "still https://ex.example/q" q} {
            dict set ::lm_pages https://ex.example/$page [list 200 [lm_page Hello] 60]
            $::_client conn clear
            tacky message send -acc $acc -chat bob@example.com -body "look https://ex.example/$page"
            tacky message edit -acc $acc -chat bob@example.com -id [dict get [lm_last bob@example.com] id] -body $body
            lappend out [llength [lm_written]]
            until {[llength [lm_written]] > 0}
            after 150 {set ::lm_tick 1}
            vwait ::lm_tick
            set row [lindex [$::_client message messagestore rows bob@example.com] end]
            lappend out {*}[lmap s [lm_written] {
                list [xsearch $s body -get body] [llength [lm_desc $s]] [llength [xsearch $s replace]]
            }] [llength [dict get $row link_metadata]]
        }
        set out
    } -result {1 {{never mind} 0 0} 0 0 {{still https://ex.example/q} 1 0} 1}

test linkmeta-a-preview-kept-with-a-line-goes-only-with-its-link \
    {a line that had its preview and goes again after a correction leaves the preview of a link it has no more} \
    {*}$common -body {
        lm_setup always
        dict set ::lm_pages https://ex.example/r [list 200 [lm_page Hello]]
        wait_call tacky linkmeta preview -acc $acc -url https://ex.example/r
        tacky message send -acc $acc -chat bob@example.com -body "look https://ex.example/r"
        set row [lindex [$::_client message messagestore rows bob@example.com] end]
        lmap b {"look https://ex.example/r" "never mind"} {
            dict set row body $b
            llength [lmap n [dict get [$::_client message compose row bob@example.com $row $row ""] extra] {
                if {[dict get $n tag] ne "Description"} continue
                set n
            }]
        }
    } -result {1 0}

test linkmeta-preview-then-send-fetches-once \
    {linkmeta preview answers the LinkMetadata, and a send of the link right after attaches it at once from the cache, with no second fetch} \
    {*}$common -body {
        lm_setup always
        dict set ::lm_pages https://ex.example/c [list 200 [lm_page Cached]]
        set lm [wait_call tacky linkmeta preview -acc $acc -url https://ex.example/c]
        $::_client conn clear
        tacky message send -acc $acc -chat bob@example.com -body "https://ex.example/c"
        list [dict get $lm title] [dict get $lm image] [llength [lm_written]] \
            [xsearch [lindex [lm_desc [lindex [lm_written] end]] 0] title -ns https://ogp.me/ns# -get body] \
            $::lm_fetched
    } -result {Cached {} 1 Cached https://ex.example/c}

test linkmeta-a-large-image-is-left-out \
    {an og:image past IMAGE_MAX (32 KiB) is not attached; the rest of the preview is} \
    {*}$common -body {
        lm_setup always
        dict set ::lm_pages https://ex.example/big [list 200 [lm_page Big https://ex.example/big.png]]
        dict set ::lm_pages https://ex.example/big.png [list 200 $::lm_png[string repeat x 40000]]
        set lm [wait_call tacky linkmeta preview -acc $acc -url https://ex.example/big]
        list [dict get $lm title] [dict get $lm image]
    } -result {Big {}}

test linkmeta-preview-refusals \
    {preview is refused under sender, for an http link, offline, and for a page with nothing to show} \
    {*}$common -body {
        lm_setup sender
        set a [wait_call_error tacky linkmeta preview -acc $acc -url https://ex.example/]
        tacky setting set -key link_previews -value always
        set b [wait_call_error tacky linkmeta preview -acc $acc -url http://ex.example/]
        dict set ::lm_pages https://ex.example/empty [list 200 "<html><head></head></html>"]
        set c [wait_call_error tacky linkmeta preview -acc $acc -url https://ex.example/empty]
        set d [wait_call_error tacky linkmeta preview -acc $acc -url https://ex.example/missing]
        list $a $b $c $d
    } -result {{linkmeta preview: link_previews is not always} {linkmeta preview: a preview is made of an https link only} {linkmeta preview: the page has nothing to show} {linkmeta preview: no route}}

test linkmeta-a-refusal-without-onerror-is-a-method-error \
    {with a -command and no -onerror, a page with nothing to show is an error <MethodError> naming the method and the account; it was silence} \
    {*}$common -body {
        lm_setup always
        dict set ::lm_pages https://ex.example/empty [list 200 "<html><head></head></html>"]
        set ::got NONE
        set me [method_errors {
            tacky linkmeta preview -acc $acc -url https://ex.example/empty -command {apply {{r} { set ::got $r }}}
            for {set i 0} {$i < 200 && ![llength $::_method_errors]} {incr i} {
                after 10 {set ::lm_tick 1}; vwait ::lm_tick
            }
        }]
        set e [lindex $me 0]
        list $::got [llength $me] [dict get $e -module] [dict get $e -method] [dict get $e -acc] [dict get $e -message]
    } -result [list NONE 1 linkmeta preview $acc {linkmeta preview: the page has nothing to show}]

test linkmeta-disabled-account-fetches-nothing \
    {a disabled account's preview is refused and its send fetches nothing} \
    {*}$common -body {
        lm_setup always
        tacky account disable -acc $acc
        set e [wait_call_error tacky linkmeta preview -acc $acc -url https://ex.example/p]
        catch {tacky message send -acc $acc -chat bob@example.com -body "https://ex.example/p"}
        list $e $::lm_fetched
    } -result {{linkmeta preview: account disabled} {}}

test linkmeta-the-real-path-dials-no-private-address \
    {through the transfer object's public-only path a link to this machine is refused before anything is dialled} \
    {*}$common -body {
        tacky setting set -key link_previews -value always
        set e [wait_call_error tacky linkmeta preview -acc $acc -url https://127.0.0.1:1/x]
        string match "*no public address*" $e
    } -result 1

# --- under OMEMO -------------------------------------------------------------

# A send under OMEMO with the ratchet stood in for, profile $p (whether the
# recipients get an OMEMO 2 envelope, CarriesContent, stood in for with it):
# the extras encrypt was handed, the stanza written and the pages fetched.
proc lm_under_omemo {p} {
    set ::_enc_seen {}
    set ::_enc_profile $p
    mock_rename ::tacky_omemo encrypt_message encrypt_message.real
    mock_rename ::tacky_omemo CarriesContent CarriesContent.real
    mock_proc ::tacky_omemo encrypt_message {chatJid plaintext {extra {}}} {
        set ::_enc_seen $extra
        if {$::_enc_profile eq "legacy"} { set extra {} }
        return [list [j encrypted -ns [::xmpp::client::omemo::ns $::_enc_profile] { j payload -body ZmFrZQ== }]]
    }
    mock_proc ::tacky_omemo CarriesContent {chatJid} {
        expr {$::_enc_profile eq "v2"}
    }
    try {
        lm_setup always
        dict set ::lm_pages https://ex.example/s [list 200 [lm_page Secret]]
        $::_client omemo set_enabled -jid alice@example.com -value 1
        $::_client conn clear
        tacky message send -acc $::acc -chat alice@example.com -body "https://ex.example/s"
        until {[llength [lm_written]] > 0}
        return [list [lmap n $::_enc_seen {dict get $n tag}] [lindex [lm_written] end] $::lm_fetched]
    } finally {
        mock_rename ::tacky_omemo encrypt_message {}
        mock_rename ::tacky_omemo encrypt_message.real encrypt_message
        mock_rename ::tacky_omemo CarriesContent {}
        mock_rename ::tacky_omemo CarriesContent.real CarriesContent
    }
}

test linkmeta-under-omemo-2-the-preview-is-inside-the-envelope \
    {an encrypted send hands the description to the envelope and writes none beside the ciphertext} -constraints omemoBuilt \
    {*}$common -body {
        lassign [lm_under_omemo v2] tags st fetched
        list [expr {"Description" in $tags}] [llength [lm_desc $st]] $fetched
    } -result {1 0 https://ex.example/s}

test linkmeta-under-legacy-omemo-nothing-is-fetched \
    {a send that cannot carry a preview, the legacy profile carrying no extras, fetches no page, and the description is nowhere on the wire} -constraints omemoBuilt \
    {*}$common -body {
        lassign [lm_under_omemo legacy] tags st fetched
        list [expr {"Description" in $tags}] [llength [lm_desc $st]] $fetched
    } -result {0 0 {}}

test linkmeta-a-page-declaring-windows-1251-is-read-as-cp1251 \
    {a Cyrillic page in windows-1251 that says so in its <meta> is read in that charset, not as UTF-8 (since 1.2.0: the IANA label mapped to Tcl's cp1251)} \
    -body {
        package require tacky::xmpp::client
        set title "Привет, мир"
        set page "<!doctype html><html><head><meta http-equiv=\"Content-Type\" content=\"text/html; charset=windows-1251\"><title>$title</title></head></html>"
        set bytes [encoding convertto cp1251 $page]
        set text [::linkmeta::decode_page $bytes]
        list [regexp -- "<title>$title</title>" $text] [string first � $text]
    } -result {1 -1}

test linkmeta-charset-labels-map-to-tcl-encodings \
    {the IANA charset labels and their usual spellings, in any case, name Tcl's encodings; an unknown one is left as it is (and read as UTF-8)} \
    -body {
        package require tacky::xmpp::client
        lmap l {windows-1251 WINDOWS-1250 cp1252 ISO-8859-5 iso_8859-2 iso-8859-15 latin1
                KOI8-R koi8_u Shift_JIS x-sjis EUC-JP euc-kr gbk GB2312 Big5 utf8 US-ASCII
                ibm866 tis-620 x-mac-cyrillic} {
            ::linkmeta::charset_name $l
        }
    } -result {cp1251 cp1250 cp1252 iso8859-5 iso8859-2 iso8859-15 cp1252 koi8-r koi8-u shiftjis shiftjis euc-jp euc-kr cp936 gb2312 big5 utf-8 ascii cp866 tis-620 mac-cyrillic}

test linkmeta-a-page-declaring-shift-jis-is-read-as-shiftjis \
    {a Japanese page in Shift_JIS that says so is read in that charset} \
    -body {
        package require tacky::xmpp::client
        set title "日本語"
        set bytes [encoding convertto shiftjis "<html><head><meta charset=\"Shift_JIS\"><title>$title</title></head></html>"]
        regexp -- "<title>$title</title>" [::linkmeta::decode_page $bytes]
    } -result 1

cleanupTests
