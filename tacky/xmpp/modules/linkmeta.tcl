if 0 {
    tacky_linkmeta - XEP-0511 Link Metadata, version 0.1.1 (2026-02-27).
    Since 1.1.6.

    A link preview rides in the message beside the body as an
    <rdf:Description rdf:about=IRI> (http://www.w3.org/1999/02/22-rdf-syntax-ns#)
    of OpenGraph (https://ogp.me/ns#) properties: og:title, og:description,
    og:url, og:image (several), ogi:alt (https://ogp.me/ns#image:), og:video,
    og:type, og:site_name; one per link and language (xml:lang). The XEP
    defines no disco feature, and none is advertised.

    The installation setting `link_previews` (unset is `sender`):
        never   nothing attached to what we send, nothing shown of what
                others attached (Message.link_metadata absent, received
                descriptions not even kept);
        sender  previews others attached are shown; none is made for ours;
        always  as `sender`, and a preview of the first https link in a
                body we send is made and attached (`message send`, unless
                -link_preview 0), and `linkmeta preview` answers.

    Sending (generation is the sender's, XEP-0511 7): the page is fetched
    once by this device through the transfer object's public-only path
    (transfer.tcl -public 1: https only, public addresses only, a
    redirect's too, no proxy), HTML read up to HTML_MAX, FETCH_MS at most,
    then og:image (twitter:image, else none) up to IMAGE_MAX: a PNG, JPEG,
    GIF or WebP that small rides as a data: URI (the receiver fetches
    nothing; Tacky draws no thumbnails, so a larger picture is left out).
    An account with a proxy, Tor or I2P makes no previews (the public-only
    path cannot go through a proxy and nothing goes around it), nor does
    a disabled account. A send never waits on a page more than
    SEND_WAIT_MS: the row is stored at once, and its stanza goes once the
    preview is there or the wait is over, without one then. The previews
    made are kept CACHE_MS (CACHE_MAX of them), so the composer's `preview`
    and the send that follows fetch once. Under OMEMO 2 the description is
    content inside the envelope; the legacy profile carries no extras.
    Never beside a ciphertext. No page is fetched for a send that could not
    carry the preview, since the fetch alone tells the site our address:
    under OMEMO a send fetches only when its recipients would get an OMEMO
    2 envelope (a double envelope's :2 part counts), as the chat's lists
    are known then (omemo CarriesContent), so nothing under a chat set to
    0.3 or whose recipients speak only 0.3, and nothing while the keys are
    still to come (the row goes without a preview once they are). An OTR or
    Telegram secret chat and an encrypted Matrix chat send no preview and
    fetch none. `linkmeta preview` names no chat, so it fetches as asked.

    Receiving: only what the sender attached is shown; Tacky never fetches
    a URL a sender named. A description counts when its rdf:about is an
    http(s) URL that is in the body; its texts are cut (TITLE_MAX, DESC_MAX,
    SITE_MAX) and cleared of control and bidi-override characters; its image
    is kept only as a data: URI of a PNG, JPEG, GIF or WebP whose bytes say
    so, IMAGE_IN_MAX at most decoded; at most MAX_SHOWN per message.

    Tacky API:
        tacky linkmeta preview -acc $acc -url $url    -> LinkMetadata
            The preview Tacky attaches to $url (an https link) when a
            message carrying it is sent, fetched now or from the cache.
            Errors: `link_previews` not `always`, not https, a proxied
            account, offline, a page that has nothing to show.

    The wire form, pure procs over nodes:
        linkmeta::description meta  -> the <rdf:Description/> of a dict
                                       {about IRI ?lang L? ?title T?
                                       ?description D? ?url U? ?images {I ..}?
                                       ?alt A? ?video V? ?type T? ?site_name S?}
        linkmeta::parse msgNode     -> the message's descriptions, in order,
                                       each that dict with every key present
                                       ('' or {} when absent); one with no
                                       rdf:about is skipped; at most 16
        linkmeta::to_link_metadata meta
                                    -> the LinkMetadata of one (url title
                                       description site image), image only a
                                       data: URI, else ''
        linkmeta::sanitize lm body  -> LinkMetadata as shown, or '' (above)
        linkmeta::first_url body    -> the first https URL in a body, or ''
        linkmeta::parse_html html base
                                    -> {title description site_name image}
                                       of a page's <meta>/<title>
        linkmeta::sniff bytes       -> image/png|jpeg|gif|webp, or ''
}

namespace eval linkmeta {
    variable NS_RDF http://www.w3.org/1999/02/22-rdf-syntax-ns#
    variable NS_OG https://ogp.me/ns#
    variable NS_OGI https://ogp.me/ns#image:
    variable NS_XML http://www.w3.org/XML/1998/namespace
    # The single-valued og: properties, by dict key.
    variable PROPS {title title description description url url video video
                    type type site_name site_name}
    variable MAX 16
    # What is fetched for a preview of ours.
    variable HTML_MAX 1048576
    variable IMAGE_MAX 32768
    variable FETCH_MS 4000
    variable IMAGE_MS 2000
    variable SEND_WAIT_MS 5000
    variable CACHE_MS 600000
    variable CACHE_MAX 64
    # What is shown of a received one.
    variable IMAGE_IN_MAX 65536
    variable TITLE_MAX 300
    variable DESC_MAX 1000
    variable SITE_MAX 100
    variable MAX_SHOWN 4
}

proc linkmeta::description {meta} {
    variable NS_RDF
    variable NS_OG
    variable NS_OGI
    variable NS_XML
    variable PROPS
    set about [dict getdef $meta about ""]
    if {$about eq ""} { error "a link description names its IRI (about)" }
    set d [j Description -ns $NS_RDF]
    dict set d attrs [list $NS_RDF about] $about
    if {[dict getdef $meta lang ""] ne ""} {
        dict set d attrs [list $NS_XML lang] [dict get $meta lang]
    }
    foreach key {title description url} {
        if {[dict getdef $meta $key ""] ne ""} {
            dict lappend d children [j [dict get $PROPS $key] -ns $NS_OG -body [dict get $meta $key]]
        }
    }
    foreach image [dict getdef $meta images {}] {
        dict lappend d children [j image -ns $NS_OG -body $image]
    }
    if {[dict getdef $meta alt ""] ne ""} {
        dict lappend d children [j alt -ns $NS_OGI -body [dict get $meta alt]]
    }
    foreach key {video type site_name} {
        if {[dict getdef $meta $key ""] ne ""} {
            dict lappend d children [j [dict get $PROPS $key] -ns $NS_OG -body [dict get $meta $key]]
        }
    }
    return $d
}

proc linkmeta::parse {msgNode} {
    variable NS_RDF
    variable NS_OG
    variable NS_OGI
    variable NS_XML
    variable PROPS
    variable MAX
    set out {}
    foreach d [dict getdef $msgNode children {}] {
        if {[dict get $d tag] ne "Description" || [dict get $d ns] ne $NS_RDF} continue
        set attrs [dict get $d attrs]
        set about [string trim [dict getdef $attrs [list $NS_RDF about] ""]]
        if {$about eq ""} continue
        set meta [dict create about $about lang [dict getdef $attrs [list $NS_XML lang] ""] \
            title "" description "" url "" images {} alt "" video "" type "" site_name ""]
        foreach p [dict getdef $d children {}] {
            set tag [dict get $p tag]
            set ns [dict get $p ns]
            set text [string trim [dict get $p body]]
            if {$ns eq $NS_OGI && $tag eq "alt"} {
                dict set meta alt $text
            } elseif {$ns ne $NS_OG} {
                continue
            } elseif {$tag eq "image"} {
                if {$text ne ""} { dict lappend meta images $text }
            } elseif {[dict exists $PROPS $tag]} {
                dict set meta [dict get $PROPS $tag] $text
            }
        }
        lappend out $meta
        if {[llength $out] >= $MAX} break
    }
    return $out
}

proc linkmeta::to_link_metadata {meta} {
    set image ""
    foreach i [dict getdef $meta images {}] {
        if {[string match -nocase data:* $i]} { set image $i; break }
    }
    dict create url [dict get $meta about] title [dict getdef $meta title ""] \
        description [dict getdef $meta description ""] \
        site [dict getdef $meta site_name ""] image $image
}


# A text as a preview shows it: control, zero-width and bidi-override
# characters gone, white space one space, at most $max characters.
proc linkmeta::clean {s max} {
    set s [regsub -all {[\u0000-\u001f\u007f-\u009f​-‏ -‮⁠-⁩﻿]+} $s " "]
    set s [string trim [regsub -all {\s+} $s " "]]
    if {[string length $s] > $max} {
        set s "[string trimright [string range $s 0 [expr {$max - 2}]]]…"
    }
    return $s
}

# The image type its first bytes say, or "".
proc linkmeta::sniff {bytes} {
    if {[string range $bytes 0 7] eq "\x89PNG\r\n\x1a\n"} { return image/png }
    if {[string range $bytes 0 2] eq "\xff\xd8\xff"} { return image/jpeg }
    if {[string range $bytes 0 3] eq "GIF8"} { return image/gif }
    if {[string range $bytes 0 3] eq "RIFF" && [string range $bytes 8 11] eq "WEBP"} {
        return image/webp
    }
    return ""
}

# Whether $url is a link of $body: there as a whole, not the start of a
# longer one (https://bank.example inside https://bank.example.evil/...)
# nor the end of one: what follows it is the body's end, a space or a
# closing mark, what precedes it the start, a space or an opening mark
# (M25: a substring match).
proc linkmeta::in_body {url body} {
    set n [string length $url]
    set at 0
    # Past so many places where it is a part of something, it is no link here.
    set looked 0
    while {[incr looked] <= 512 && [set i [string first $url $body $at]] >= 0} {
        set before [expr {$i == 0 ? "" : [string index $body [expr {$i - 1}]]}]
        set after [string index $body [expr {$i + $n}]]
        if {($before eq "" || [string is space $before] || $before in {( < [ \{ \" ' « “ ‘})
                && ($after eq "" || [string is space $after]
                    || ($after in {) > ] \} \" ' » ” ’ . , ! ? ; :}
                        && [ClosedOff $body [expr {$i + $n}]]))} {
            return 1
        }
        set at [expr {$i + 1}]
    }
    return 0
}

# Whether nothing but closing marks stand in $body from $at to a space or
# its end. Looked at in place: a link a body names thousands of times had its
# rest copied for each.
proc linkmeta::ClosedOff {body at} {
    if {![regexp -indices -start $at {[^)>\]\}"'»”’.,!?;:]} $body m]} { return 1 }
    string is space [string index $body [lindex $m 0]]
}

# Those of $lms, previews of ours, whose link $body still has.
proc linkmeta::still_in {lms body} {
    lmap lm $lms {
        set url [dict getdef $lm url ""]
        if {![in_body $url $body] && [first_url $body] ne $url} continue
        set lm
    }
}

# A received description's LinkMetadata as it may be shown, or "" for none:
# about an http(s) URL in the body, texts cleaned, the image a data: URI of
# an image its bytes confirm, IMAGE_IN_MAX at most.
proc linkmeta::sanitize {lm body} {
    variable IMAGE_IN_MAX
    variable TITLE_MAX
    variable DESC_MAX
    variable SITE_MAX
    set url [string trim [dict getdef $lm url ""]]
    if {![regexp -nocase {^https?://[^\s<>"]+$} $url] || [string length $url] > 2048
            || ![linkmeta::in_body $url $body]} {
        return ""
    }
    set title [clean [dict getdef $lm title ""] $TITLE_MAX]
    set desc [clean [dict getdef $lm description ""] $DESC_MAX]
    set site [clean [dict getdef $lm site ""] $SITE_MAX]
    set image ""
    set parts [thumb_data_parts [string trim [dict getdef $lm image ""]] 0]
    if {$parts ne ""} {
        lassign $parts mime b64
        if {[string length $b64] <= $IMAGE_IN_MAX * 4 / 3 + 4
                && ![catch {binary decode base64 -strict $b64} bytes]
                && [string length $bytes] <= $IMAGE_IN_MAX
                && [sniff $bytes] eq [string tolower $mime]} {
            set image "data:[string tolower $mime];base64,$b64"
        }
    }
    if {$title eq "" && $desc eq "" && $site eq "" && $image eq ""} { return "" }
    dict create url $url title $title description $desc site $site image $image
}

# The first https URL in a body, its trailing punctuation left to the
# sentence, or "".
proc linkmeta::first_url {body} {
    if {![regexp -nocase {https://[^\s<>"]+} $body url]} { return "" }
    while {[string length $url] > 8} {
        set last [string index $url end]
        if {$last in {. , ; : ! ? ' \"}} {
            set url [string range $url 0 end-1]
        } elseif {$last eq ")" && [regexp -all {\(} $url] < [regexp -all {\)} $url]} {
            set url [string range $url 0 end-1]
        } else {
            break
        }
    }
    if {![regexp -nocase {^https://[^/?#\s]+} $url] || [string length $url] > 2048} { return "" }
    return $url
}

# HTML character references in an attribute or a title; never through subst.
proc linkmeta::unescape {s} {
    set s [string map {&lt; < &gt; > &quot; \" &apos; ' &#39; ' &nbsp; " "} $s]
    set out ""
    set at 0
    foreach {whole num} [regexp -all -inline -indices {&#([xX]?[0-9a-fA-F]{1,6});} $s] {
        lassign $whole a b
        lassign $num na nb
        append out [string range $s $at [expr {$a - 1}]]
        set n [string range $s $na $nb]
        if {[string match {[xX]*} $n]} {
            scan [string range $n 1 end] %x code
        } elseif {[string is digit -strict $n]} {
            scan $n %d code
        } else {
            set code 0
        }
        append out [expr {$code > 31 && $code < 0x110000 && !($code >= 0xD800 && $code < 0xE000)
            ? [format %c $code] : " "}]
        set at [expr {$b + 1}]
    }
    append out [string range $s $at end]
    return [string map {&amp; &} $out]
}

# The attributes of one tag's text, lower-cased names: a dict.
proc linkmeta::attrs {text} {
    set out {}
    foreach {- name - dq sq bare} [regexp -all -inline \
            {([A-Za-z_:][-A-Za-z0-9_:.]*)\s*=\s*("([^"]*)"|'([^']*)'|([^\s"'>]+))} $text] {
        set key [string tolower $name]
        if {[dict exists $out $key]} continue
        dict set out $key [unescape "$dq$sq$bare"]
    }
    return $out
}

# A page's preview: {title description site_name image}, image an absolute
# https URL (relative to $base) or "". OpenGraph first, then Twitter's
# cards, then <title> and the description <meta>.
proc linkmeta::parse_html {html base} {
    set end [string first </head> [string tolower [string range $html 0 524287]]]
    set head [string range $html 0 [expr {$end < 0 ? 524287 : $end}]]
    set m {}
    foreach {- inner} [regexp -all -inline -nocase {<meta\s([^>]*)>} $head] {
        set a [attrs $inner]
        set key [string tolower [dict getdef $a property [dict getdef $a name ""]]]
        if {$key eq "" || ![dict exists $a content] || [dict exists $m $key]} continue
        dict set m $key [dict get $a content]
    }
    set title [dict getdef $m og:title [dict getdef $m twitter:title ""]]
    if {$title eq "" && [regexp -nocase {<title[^>]*>([^<]*)</title>} $head -> t]} {
        set title [unescape $t]
    }
    set desc [dict getdef $m og:description \
        [dict getdef $m twitter:description [dict getdef $m description ""]]]
    set image [string trim [dict getdef $m og:image:secure_url \
        [dict getdef $m og:image [dict getdef $m twitter:image ""]]]]
    if {[string match //* $image]} {
        set image https:$image
    } elseif {[string match /* $image] && [regexp -nocase {^(https://[^/?#]+)} $base -> origin]} {
        set image $origin$image
    }
    if {![regexp -nocase {^https://[^\s<>"]+$} $image]} { set image "" }
    dict create title $title description $desc \
        site_name [dict getdef $m og:site_name ""] image $image
}

# The bytes of a page as text: the charset its <meta> names when Tcl knows
# it, else UTF-8, a bad byte replaced.
proc linkmeta::decode_page {bytes} {
    set enc utf-8
    if {[regexp -nocase {<meta[^>]+charset\s*=\s*["']?\s*([-A-Za-z0-9_.:]+)} \
            [string range $bytes 0 4095] -> cs]} {
        set cs [charset_name $cs]
        if {$cs in [encoding names]} { set enc $cs }
    }
    encoding convertfrom -profile replace $enc $bytes
}

# A page's charset label (the IANA name or one of its aliases, as pages
# write them, in any case) as Tcl's encoding name: windows-1251 is Tcl's
# cp1251, iso-8859-5 its iso8859-5, Shift_JIS its shiftjis. Until 1.2.0
# only Tcl's own names were known, so a page declaring windows-1251 (most
# Cyrillic sites), iso-8859-2 or koi8-r in another spelling was read as
# UTF-8 and its preview came out as replacement characters. A label Tcl
# has no table for comes back as it is, and the caller reads UTF-8.
proc linkmeta::charset_name {label} {
    set cs [string tolower [string trim $label]]
    regsub {^x-} $cs {} cs
    switch -regexp -matchvar m -- $cs {
        {^(?:utf-?8|unicode-1-1-utf-8)$}             { return utf-8 }
        {^(?:us-?ascii|ascii|ansi_x3\.4-1968)$}      { return ascii }
        {^(?:latin-?1|l1|iso[-_]?8859[-_]?1|iso_8859-1:1987)$} { return cp1252 }
        {^(?:windows|win|cp|ms)[-_]?(125[0-8]|874)$} { return cp[lindex $m 1] }
        {^iso[-_]?8859[-_]?([0-9]+)(?::[0-9]+)?$}    { return iso8859-[lindex $m 1] }
        {^koi8[-_]?([ru])$}                          { return koi8-[lindex $m 1] }
        {^(?:shift[-_]?jis|sjis|ms_kanji|windows-31j|cp932)$} { return shiftjis }
        {^euc[-_]?(jp|kr|cn)$}                       { return euc-[lindex $m 1] }
        {^(?:gbk|gb2312|cp936)$}                     { return [expr {[lindex $m 0] eq "gb2312" ? "gb2312" : "cp936"}] }
        {^(?:big5|big5-hkscs|cp950)$}                { return big5 }
        {^(?:ibm|cp)[-_]?(866|850|852|855|437)$}     { return cp[lindex $m 1] }
        {^tis[-_]?620$}                              { return tis-620 }
        {^utf-?16(le|be)?$}                          { return utf-16[lindex $m 1] }
    }
    return $cs
}

# One LinkMetadata's description, for the wire.
proc linkmeta::nodes {lms} {
    lmap lm $lms {
        set meta [dict create about [dict get $lm url] title [dict get $lm title] \
            description [dict get $lm description] site_name [dict get $lm site]]
        if {[dict get $lm image] ne ""} { dict set meta images [list [dict get $lm image]] }
        description $meta
    }
}

tacky::type tacky_linkmeta {
    option -client -readonly yes
    # Tests: {*}$cmd $url $maxBytes $timeoutMs $path $command in place of
    # the transfer object's public-only GET (the command hears its result).
    option -fetchcmd -default ""

    variable client
    # url -> {state running|done at MS lm LinkMetadata-or-"" why TEXT}
    variable Cache {}
    # url -> {id cmd ...}: who waits on a running fetch.
    variable Waiters {}
    variable Seq 0

    constructor args {
        $self configurelist $args
        set client $options(-client)
    }

    destructor {
        foreach {url ws} $Waiters {
            foreach {id cmd} $ws { tacky::clock after cancel [list $self WaitOver $url $id] }
        }
    }

    # never | sender | always; unset or anything else is sender.
    method Mode {} {
        set v sender
        catch {set v [tacky_setting_get $client link_previews sender]}
        expr {$v in {never sender always} ? $v : "sender"}
    }

    method Showing {} { expr {[$self Mode] ne "never"} }

    # Why no preview of ours can be made now, or "".
    method Refusal {url} {
        if {[$self Mode] ne "always"} { return "link_previews is not always" }
        if {![regexp -nocase {^https://[^/?#\s]+} $url]} { return "a preview is made of an https link only" }
        # A disabled account fetches nothing for its sends (its outbox goes
        # at the next connect).
        if {![catch {$client cget -enabled} on] && !$on} { return "account disabled" }
        set owner [$client cget -owner]
        set acc [jid bare [$client cget -jid]]
        if {![catch {$owner account ProxyRoute $acc} route] && $route ne ""} {
            return "the account goes through a proxy"
        }
        return ""
    }

    # --- the API ------------------------------------------------------------

    method preview {args} {
        set url [string trim [dict getdef $args -url ""]]
        set command [dict getdef $args -command ""]
        set onerror [tacky_onerror $client linkmeta preview \
                [dict getdef $args -command ""] [dict getdef $args -onerror ""]]
        set why [$self Refusal $url]
        if {$why ne ""} {
            if {$onerror ne ""} {
                {*}$onerror "linkmeta preview: $why"
                return
            }
            error "linkmeta preview: $why"
        }
        $self Want $url [list apply {{command onerror lm why} {
            if {$lm ne ""} {
                if {$command ne ""} { {*}$command $lm }
            } elseif {$onerror ne ""} {
                {*}$onerror "linkmeta preview: [if {$why eq ""} {string cat "nothing to show"} else {string cat $why}]"
            }
        }} $command $onerror]
        return
    }

    # --- for message.tcl ----------------------------------------------------

    # The preview a send of $body carries: {} for none (setting, no https
    # link, refused), {ready {LM}} from the cache, {wait URL} while it is
    # fetched (WaitFor).
    method ForSend {body} {
        set url [linkmeta::first_url $body]
        if {$url eq "" || [$self Refusal $url] ne ""} { return {} }
        $self Prune
        if {[dict exists $Cache $url] && [dict get $Cache $url state] eq "done"} {
            set lm [dict get $Cache $url lm]
            return [expr {$lm eq "" ? {} : [list ready [list $lm]]}]
        }
        $self Start $url
        return [list wait $url]
    }

    # {*}$cmd $lms once $url's preview is there ({LM}) or failed or the
    # send has waited SEND_WAIT_MS ({}).
    method WaitFor {url cmd} {
        $self Want $url [list apply {{cmd lm why} {
            {*}$cmd [expr {$lm eq "" ? {} : [list $lm]}]
        }} $cmd] $::linkmeta::SEND_WAIT_MS
    }

    # A received message's previews, as shown: "" when none or `never`.
    method Received {msgNode body} {
        # What the message carries first: the setting is a store read, and
        # nearly no message carries a preview (every new archived result
        # asks).
        set metas [linkmeta::parse $msgNode]
        if {![llength $metas] || ![$self Showing]} { return "" }
        set out {}
        foreach meta $metas {
            set lm [linkmeta::sanitize [linkmeta::to_link_metadata $meta] $body]
            if {$lm eq ""} continue
            if {[lsearch -exact -index 1 $out [dict get $lm url]] >= 0} continue
            lappend out $lm
            if {[llength $out] >= $::linkmeta::MAX_SHOWN} break
        }
        return [expr {[llength $out] ? $out : ""}]
    }

    # --- fetching -----------------------------------------------------------

    # {*}$cmd $lm $why when $url's preview is known; after $limit ms at
    # most when given ({*}$cmd "" "timed out").
    method Want {url cmd {limit 0}} {
        $self Prune
        if {[dict exists $Cache $url] && [dict get $Cache $url state] eq "done"} {
            {*}$cmd [dict get $Cache $url lm] [dict get $Cache $url why]
            return
        }
        set id [incr Seq]
        dict lappend Waiters $url $id $cmd
        if {$limit > 0} { tacky::clock after $limit [list $self WaitOver $url $id] }
        $self Start $url
    }

    method WaitOver {url id} {
        if {![dict exists $Waiters $url]} return
        set ws [dict get $Waiters $url]
        if {![dict exists $ws $id]} return
        set cmd [dict get $ws $id]
        dict unset ws $id
        if {[llength $ws]} { dict set Waiters $url $ws } else { dict unset Waiters $url }
        {*}$cmd "" "timed out"
    }

    method Prune {} {
        set now [tacky::clock milliseconds]
        dict for {url e} $Cache {
            if {[dict get $e state] eq "done" && $now - [dict get $e at] > $::linkmeta::CACHE_MS} {
                dict unset Cache $url
            }
        }
        while {[dict size $Cache] > $::linkmeta::CACHE_MAX} {
            set oldest [lindex [dict keys $Cache] 0]
            if {[dict get $Cache $oldest state] eq "running"} break
            dict unset Cache $oldest
        }
    }

    method Start {url} {
        if {[dict exists $Cache $url]} return
        dict set Cache $url [dict create state running at [tacky::clock milliseconds] lm "" why ""]
        $self Get $url $::linkmeta::HTML_MAX $::linkmeta::FETCH_MS [mymethod OnPage $url]
    }

    # One GET into a scratch file; {*}$command $result $path (the caller
    # deletes it). A refusal at once answers as an error.
    method Get {url max ms command} {
        set ch [file tempfile path tackylink-]
        close $ch
        set done [list apply {{command path token result} { {*}$command $result $path }} $command $path]
        if {[catch {
            if {$options(-fetchcmd) ne ""} {
                {*}$options(-fetchcmd) $url $max $ms $path [list {*}$done ""]
            } else {
                [$client cget -owner] transfer request -method GET -url $url -file $path \
                    -max-bytes $max -timeout $ms -public 1 -acc [jid bare [$client cget -jid]] \
                    -headers {Accept {text/html,application/xhtml+xml;q=0.9,image/*;q=0.8}} \
                    -command $done
            }
        } err]} {
            tacky::clock after idle [list {*}$done "" [dict create status error code 0 error $err message $err]]
        }
    }

    proc Read {path max} {
        set bytes ""
        catch {
            set ch [open $path rb]
            set bytes [read $ch $max]
            close $ch
        }
        catch {file delete -- $path}
        return $bytes
    }

    proc Failure {result} {
        if {[dict get $result status] eq "ok"} { return "HTTP [dict get $result code]" }
        dict getdef $result error [dict getdef $result message "failed"]
    }

    method OnPage {url result path} {
        set ok [expr {[dict get $result status] eq "ok"
            && [dict get $result code] >= 200 && [dict get $result code] < 300}]
        # A page past HTML_MAX is read as far as it came: its <head> is first.
        set partial [expr {!$ok && [dict get $result status] eq "error"
            && [string match "*too large*" [Failure $result]]}]
        set bytes [Read $path $::linkmeta::HTML_MAX]
        if {!$ok && !($partial && $bytes ne "")} {
            jlog debug "link preview of [log_url $url]: [Failure $result]"
            $self Finish $url "" [Failure $result]
            return
        }
        set base [dict getdef $result url $url]
        if {![regexp -nocase {^https://} $base]} { set base $url }
        set page [linkmeta::parse_html [linkmeta::decode_page $bytes] $base]
        set lm [dict create url $url \
            title [linkmeta::clean [dict get $page title] $::linkmeta::TITLE_MAX] \
            description [linkmeta::clean [dict get $page description] $::linkmeta::DESC_MAX] \
            site [linkmeta::clean [dict get $page site_name] $::linkmeta::SITE_MAX] image ""]
        if {[dict get $page image] ne ""} {
            $self Get [dict get $page image] $::linkmeta::IMAGE_MAX $::linkmeta::IMAGE_MS \
                [mymethod OnImage $url $lm]
            return
        }
        $self Done $url $lm
    }

    method OnImage {url lm result path} {
        set bytes [Read $path $::linkmeta::IMAGE_MAX]
        if {[dict get $result status] eq "ok" && [dict get $result code] >= 200
                && [dict get $result code] < 300} {
            set mime [linkmeta::sniff $bytes]
            if {$mime ne "" && [string length $bytes] <= $::linkmeta::IMAGE_MAX} {
                dict set lm image "data:$mime;base64,[binary encode base64 $bytes]"
            }
        }
        $self Done $url $lm
    }

    method Done {url lm} {
        if {[dict get $lm title] eq "" && [dict get $lm description] eq ""
                && [dict get $lm image] eq ""} {
            $self Finish $url "" "the page has nothing to show"
        } else {
            $self Finish $url $lm ""
        }
    }

    method Finish {url lm why} {
        if {![dict exists $Cache $url]} return
        dict set Cache $url [dict create state done at [tacky::clock milliseconds] lm $lm why $why]
        set ws [expr {[dict exists $Waiters $url] ? [dict get $Waiters $url] : {}}]
        dict unset Waiters $url
        foreach {id cmd} $ws {
            tacky::clock after cancel [list $self WaitOver $url $id]
            if {[catch {{*}$cmd $lm $why} err]} {
                jlog warn "link preview of [log_url $url]: $err"
            }
        }
    }
}
