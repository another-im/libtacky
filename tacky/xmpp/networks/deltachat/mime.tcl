# tacky::xmpp::chatmail::mime -- the MIME of chatmail messages, both ways:
# a bounded RFC 5322 / RFC 2045-2047 / RFC 2231 reader and a writer of the
# shapes Delta Chat's core writes (chatmail core src/mimefactory.rs). No
# XMPP, no I/O. Written here rather than taken from tcllib's mime, which
# pulls a stack of packages into every build (wasm, mobile) for the little
# a chat message needs, and parses with more trust than a peer's bytes
# deserve: every limit below is a refusal, never a truncation.
#
#   mime::parse BYTES            -> an entity dict:
#       headers   {{Name value} ...} in order, unfolded, raw (RFC 2047 kept)
#       type      the content type lower-cased ("text/plain" when none)
#       params    {name value ...} its parameters (RFC 2231 joined, lower names)
#       disposition / dparams  Content-Disposition, likewise ("" when none)
#       body      the decoded body bytes (base64, quoted-printable undone;
#                 a multipart's preamble dropped)
#       parts     the child entities of a multipart, else {}
#     Errors {CHATMAIL MIME <WHAT>}: TOO_DEEP (nesting over 8), TOO_MANY
#     (over 128 entities, or 512 header fields in one), TOO_LARGE (over
#     48 MiB in, 2 MiB of headers or 2 MiB of quoted-printable in the whole
#     message, 64 KiB in a structured header or 256 KiB of them), BAD (a boundary RFC 2046
#     does not allow, or one the body is full of).
#   mime::header E NAME          -> the first value of NAME ("" when none)
#   mime::headers E NAME         -> every value of NAME
#   mime::text E                 -> a text part's body as a string (charset)
#   mime::words VALUE            -> RFC 2047 encoded words decoded
#   mime::params VALUE           -> {value params}: a structured header
#   mime::address VALUE          -> {name addr} of one mailbox ({} when none)
#   mime::addresses VALUE        -> list of {name addr}; errors TOO_LARGE
#                                   over 256 KiB, TOO_MANY over 1000
#   mime::msgid VALUE            -> a msg-id without its angle brackets
#   mime::msgids VALUE           -> every msg-id of References/In-Reply-To
#   mime::leaves E               -> every non-multipart entity, depth first
#
#   mime::entity -type T ?-params {k v}? ?-headers {{N v} ...}?
#                ?-disposition D? ?-filename F? ?-body TEXT? ?-bytes B? ?-parts LIST?
#       -> the entity's bytes, CRLF line ends: a text body 7bit when ASCII
#          with short lines else base64, its characters as UTF-8; with
#          -bytes 1 a text type's body is a file's bytes, left as they are
#          with no charset put on them. Any other body base64 in 76-column
#          lines, a multipart's parts (each entity bytes) under a random
#          boundary. Header values are written as given (callers encode
#          names with mime::encodeWord).
#   mime::encodeWord TEXT        -> TEXT, or one RFC 2047 B word when not ASCII
#   mime::fold NAME VALUE        -> "Name: value" folded at spaces under 78
#
# The caller decides what the headers mean; nothing here is trusted beyond
# its shape.

namespace eval ::tacky::xmpp::chatmail::mime {
    variable MAX_DEPTH 8
    variable MAX_PARTS 128
    variable MAX_BYTES [expr {48 * 1024 * 1024}]
    variable MAX_HEADERS 512
    variable MAX_HEADER_BYTES [expr {1024 * 1024}]
    # What costs a step per character is bounded over the whole message,
    # not per entity: a mail of 128 parts pays each once.
    variable MAX_HEADERS_ALL [expr {2 * 1024 * 1024}]
    variable MAX_QP [expr {2 * 1024 * 1024}]
    variable MAX_STRUCTURED 65536
    variable MAX_STRUCTURED_ALL [expr {256 * 1024}]
    # The encodings of this Tcl, asked once.
    variable Encodings {}
    variable MAX_ADDRS_BYTES [expr {256 * 1024}]
    variable MAX_ADDRS 1000
    # RFC 2046 5.1.1 has 70; mail software goes a little past it.
    variable MAX_BOUNDARY 128
    variable MAX_NEAR 1000
}

proc ::tacky::xmpp::chatmail::mime::Fail {what text} {
    return -code error -errorcode [list CHATMAIL MIME $what] $text
}

# The parser works on places in the one message, FROM up to TO (exclusive):
# a level of a multipart copies nothing of what is in it, so eight levels
# around a large part cost what the part alone does. BYTES has to stay a byte
# array without a string beside it (`parse` makes it so), and so has every
# needle looked for in it: else Tcl spreads the whole message to four bytes a
# character.
proc ::tacky::xmpp::chatmail::mime::Needle {s} { binary format a* $s }

# The place of NEEDLE in BYTES within FROM..TO, -1 for none. By windows that
# grow, since `string first` knows no end: of a part it would read on to the
# end of the message.
proc ::tacky::xmpp::chatmail::mime::Seek {bytes needle from to} {
    set len [string length $needle]
    set step 4096
    while {$from + $len <= $to} {
        set upto [expr {min($from + $len + $step, $to)}]
        set i [string first $needle [string range $bytes $from $upto-1]]
        if {$i >= 0} { return [expr {$from + $i}] }
        set from [expr {$upto - $len + 1}]
        set step [expr {min($step * 4, 1048576)}]
    }
    return -1
}

# Where the header block of the entity at FROM..TO ends and its body begins:
# {headEnd bodyFrom}, at the first empty line. An entity that begins with one
# has no headers (RFC 2046 5.1); one without any is all headers.
proc ::tacky::xmpp::chatmail::mime::HeadAt {bytes from to} {
    variable MAX_HEADER_BYTES
    if {$from < $to && [string index $bytes $from] in {"\r" "\n"}} {
        if {[string index $bytes $from] eq "\n"} { return [list $from [expr {$from + 1}]] }
        if {$from + 1 < $to && [string index $bytes $from+1] eq "\n"} { return [list $from [expr {$from + 2}]] }
        return [list $from $from]
    }
    # Looked for in a header block's largest size alone.
    set lead [expr {min($to, $from + $MAX_HEADER_BYTES + 4)}]
    set i [Seek $bytes [Needle "\r\n\r\n"] $from $lead]
    set j [Seek $bytes [Needle "\n\n"] $from $lead]
    if {$i >= 0 && ($j < 0 || $i <= $j)} { return [list [expr {$i + 2}] [expr {$i + 4}]] }
    if {$j >= 0} { return [list [expr {$j + 1}] [expr {$j + 2}]] }
    if {$to - $from > $MAX_HEADER_BYTES} {
        Fail TOO_LARGE "a header block over $MAX_HEADER_BYTES bytes"
    }
    list $to $to
}

# An entity's BYTES split so: {headerText body}.
proc ::tacky::xmpp::chatmail::mime::SplitHead {bytes} {
    lassign [HeadAt $bytes 0 [string length $bytes]] headEnd at
    list [string range $bytes 0 $headEnd-1] [string range $bytes $at end]
}

# The header block into {{Name value} ...}, unfolded (RFC 5322 2.2.3).
proc ::tacky::xmpp::chatmail::mime::Headers {text} {
    variable MAX_HEADERS
    variable MAX_HEADER_BYTES
    # Bounded before anything is split (M4): a header block over 1 MiB, or
    # more than MAX_HEADERS fields, is refused as it is read.
    if {[string length $text] > $MAX_HEADER_BYTES} {
        Fail TOO_LARGE "a header block over $MAX_HEADER_BYTES bytes"
    }
    set out {}
    set cur ""
    set start 0
    set n [string length $text]
    while {$start < $n} {
        set nl [string first "\n" $text $start]
        if {$nl < 0} { set nl $n }
        set line [string trimright [string range $text $start [expr {$nl - 1}]] "\r"]
        set start [expr {$nl + 1}]
        if {$line eq ""} continue
        if {[string index $line 0] in {" " "\t"}} {
            if {$cur ne ""} { append cur " " [string trim $line] }
            continue
        }
        if {$cur ne ""} {
            lappend out $cur
            if {[llength $out] > $MAX_HEADERS} { Fail TOO_MANY "more than $MAX_HEADERS header fields" }
        }
        set cur [string trimright $line]
    }
    if {$cur ne ""} { lappend out $cur }
    if {[llength $out] > $MAX_HEADERS} { Fail TOO_MANY "more than $MAX_HEADERS header fields" }
    set res {}
    foreach h $out {
        set c [string first : $h]
        if {$c <= 0} continue
        set name [string trim [string range $h 0 [expr {$c - 1}]]]
        if {![regexp {^[!-9;-~]+$} $name]} continue
        lappend res [list $name [string trim [string range $h [expr {$c + 1}] end]]]
    }
    return $res
}

proc ::tacky::xmpp::chatmail::mime::Find {headers name} {
    set name [string tolower $name]
    set out {}
    foreach h $headers {
        if {[string tolower [lindex $h 0]] eq $name} { lappend out [lindex $h 1] }
    }
    return $out
}

proc ::tacky::xmpp::chatmail::mime::header {e name} {
    lindex [Find [dict get $e headers] $name] 0
}
proc ::tacky::xmpp::chatmail::mime::headers {e name} {
    Find [dict get $e headers] $name
}

# A structured header's value and parameters (RFC 2045 5.1, RFC 2231):
# {value {name value ...}}, the value and names lower-cased, quoted strings
# unquoted, continuations (name*0, name*1*) joined and charset'd values
# decoded.
proc ::tacky::xmpp::chatmail::mime::params {value} {
    variable MAX_STRUCTURED
    if {[string length $value] > $MAX_STRUCTURED} {
        Fail TOO_LARGE "a structured header over $MAX_STRUCTURED bytes"
    }
    set toks [Tokens $value]
    set main [string tolower [string trim [lindex $toks 0]]]
    set raw {}
    foreach t [lrange $toks 1 end] {
        set eq [string first = $t]
        if {$eq <= 0} continue
        set n [string tolower [string trim [string range $t 0 [expr {$eq - 1}]]]]
        set v [string trim [string range $t [expr {$eq + 1}] end]]
        if {[string index $v 0] eq "\"" && [string index $v end] eq "\"" && [string length $v] >= 2} {
            set v [string map {\\\" \" \\\\ \\} [string range $v 1 end-1]]
        }
        lappend raw $n $v
    }
    # RFC 2231 continuations and charsets.
    set out {}
    set cont {}
    foreach {n v} $raw {
        if {[regexp {^([^*]+)\*([0-9]+)(\*?)$} $n -> base idx star]} {
            dict set cont $base $idx [list $star $v]
        } elseif {[regexp {^([^*]+)\*$} $n -> base]} {
            dict set out $base [Charset2231 $v]
        } elseif {![dict exists $out $n]} {
            dict set out $n $v
        }
    }
    dict for {base pieces} $cont {
        set bytes ""
        set charset ""
        foreach idx [lsort -integer [dict keys $pieces]] {
            lassign [dict get $pieces $idx] star v
            if {$star eq "*"} {
                if {$idx == 0 && [regexp {^([^']*)'[^']*'(.*)$} $v -> cs rest]} {
                    set charset $cs
                    set v $rest
                }
                append bytes [PercentDecode $v]
            } else {
                append bytes [encoding convertto utf-8 $v]
            }
        }
        dict set out $base [Convert $bytes [if {$charset eq ""} {string cat utf-8} else {string cat $charset}]]
    }
    list $main $out
}

proc ::tacky::xmpp::chatmail::mime::Charset2231 {v} {
    if {[regexp {^([^']*)'[^']*'(.*)$} $v -> cs rest]} {
        return [Convert [PercentDecode $rest] [if {$cs eq ""} {string cat utf-8} else {string cat $cs}]]
    }
    return $v
}

proc ::tacky::xmpp::chatmail::mime::PercentDecode {s} {
    set out ""
    set n [string length $s]
    for {set i 0} {$i < $n} {incr i} {
        set c [string index $s $i]
        if {$c eq "%" && $i + 2 < $n + 0 && [string is xdigit -strict [string range $s [expr {$i+1}] [expr {$i+2}]]]} {
            append out [binary decode hex [string range $s [expr {$i+1}] [expr {$i+2}]]]
            incr i 2
        } else {
            append out [encoding convertto utf-8 $c]
        }
    }
    return $out
}

# Split a structured value at ';' outside quotes and comments.
proc ::tacky::xmpp::chatmail::mime::Tokens {value} {
    set out {}
    set cur ""
    set q 0
    set esc 0
    set depth 0
    foreach c [split $value ""] {
        if {$esc} { append cur $c; set esc 0; continue }
        if {$q} {
            if {$c eq "\\"} { set esc 1 }
            if {$c eq "\""} { set q 0 }
            append cur $c
            continue
        }
        switch -- $c {
            "\"" { set q 1; append cur $c }
            "(" { incr depth }
            ")" { if {$depth > 0} { incr depth -1 } }
            ";" { if {$depth == 0} { lappend out $cur; set cur "" } }
            default { if {$depth == 0} { append cur $c } }
        }
    }
    lappend out $cur
    return $out
}

# Bytes in CHARSET to a string; unknown charsets read as UTF-8 (then
# ISO-8859-1 when that fails), never an error.
proc ::tacky::xmpp::chatmail::mime::Convert {bytes charset} {
    set cs [string tolower [string trim $charset]]
    set map {utf8 utf-8 us-ascii ascii latin1 iso8859-1 iso-8859-1 iso8859-1 windows-1252 cp1252
        iso-8859-15 iso8859-15 koi8-r koi8-r windows-1251 cp1251 iso-8859-2 iso8859-2}
    if {[dict exists $map $cs]} { set cs [dict get $map $cs] }
    variable Encodings
    if {![dict size $Encodings]} { foreach e [encoding names] { dict set Encodings $e 1 } }
    if {![dict exists $Encodings $cs]} { set cs utf-8 }
    if {[catch {encoding convertfrom -profile strict $cs $bytes} s]} {
        if {[catch {encoding convertfrom -profile strict utf-8 $bytes} s]} {
            set s [encoding convertfrom iso8859-1 $bytes]
        }
    }
    return $s
}

proc ::tacky::xmpp::chatmail::mime::QpDecode {bytes} {
    set out ""
    foreach line [split [string map {"\r\n" "\n"} $bytes] "\n"] {
        set soft 0
        set line [string trimright $line " \t"]
        if {[string index $line end] eq "="} {
            set soft 1
            set line [string range $line 0 end-1]
        }
        # By the "=" in the line, not a character at a time (bodies run to
        # MAX_BYTES): the two characters after each are its hex (one at the
        # line's end; a next "=" among them is no hex), else it is kept.
        set segs [split $line =]
        append out [lindex $segs 0]
        set last [expr {[llength $segs] - 1}]
        for {set i 1} {$i <= $last} {incr i} {
            set seg [lindex $segs $i]
            if {([string length $seg] >= 2 || $i == $last)
                    && [string is xdigit -strict [set h [string range $seg 0 1]]]} {
                append out [binary decode hex $h] [string range $seg 2 end]
            } else {
                append out = $seg
            }
        }
        if {!$soft} { append out "\r\n" }
    }
    # The split above added one line end too many.
    if {[string range $out end-1 end] eq "\r\n"} { set out [string range $out 0 end-2] }
    return $out
}

proc ::tacky::xmpp::chatmail::mime::B64Decode {bytes} {
    # A well-formed body (what a mail nearly always is) in one pass.
    if {![catch {binary decode base64 $bytes} b] && [string length $b]} { return $b }
    set clean [regsub -all {[^A-Za-z0-9+/=]} $bytes ""]
    # Tolerate missing padding, as mail software sends it.
    set pad [expr {(4 - [string length [string trimright $clean =]] % 4) % 4}]
    set clean "[string trimright $clean =][string repeat = $pad]"
    if {$pad == 3} { set clean [string range $clean 0 end-3] }
    if {[catch {binary decode base64 $clean} b]} { return "" }
    return $b
}

proc ::tacky::xmpp::chatmail::mime::parse {bytes} {
    variable MAX_BYTES
    if {[string length $bytes] > $MAX_BYTES} { Fail TOO_LARGE "the message is over $MAX_BYTES bytes" }
    # Bytes and nothing beside them (Seek); a string that is none: its UTF-8.
    if {[catch {binary format a* $bytes} raw]} { set raw [encoding convertto utf-8 $bytes] }
    unset bytes
    array set spent {count 0 headers 0 qp 0 structured 0}
    Entity $raw 0 [string length $raw] 0 spent text/plain
}

# The entity at FROM..TO of the message BYTES.
proc ::tacky::xmpp::chatmail::mime::Entity {bytes from to depth spentVar defaultType} {
    upvar 1 $spentVar spent
    variable MAX_DEPTH
    variable MAX_PARTS
    variable MAX_HEADERS_ALL
    variable MAX_QP
    variable MAX_BOUNDARY
    if {$depth > $MAX_DEPTH} { Fail TOO_DEEP "MIME nesting over $MAX_DEPTH" }
    if {[incr spent(count)] > $MAX_PARTS} { Fail TOO_MANY "more than $MAX_PARTS MIME entities" }
    lassign [HeadAt $bytes $from $to] headEnd at
    set head [string range $bytes $from $headEnd-1]
    if {[incr spent(headers) [string length $head]] > $MAX_HEADERS_ALL} {
        Fail TOO_LARGE "more than $MAX_HEADERS_ALL bytes of headers"
    }
    set headers [Headers $head]
    set ct [lindex [Find $headers Content-Type] 0]
    set cd [lindex [Find $headers Content-Disposition] 0]
    variable MAX_STRUCTURED_ALL
    if {[incr spent(structured) [expr {[string length $ct] + [string length $cd]}]] > $MAX_STRUCTURED_ALL} {
        Fail TOO_LARGE "more than $MAX_STRUCTURED_ALL bytes of structured headers"
    }
    if {$ct eq ""} {
        set type $defaultType
        set params {}
    } else {
        lassign [params $ct] type params
        if {![regexp {^[a-z0-9!#$&^_.+-]+/[a-z0-9!#$&^_.+-]+$} $type]} {
            set type text/plain
        }
    }
    lassign [if {$cd eq ""} {list "" {}} else {params $cd}] disp dparams
    set e [dict create headers $headers type $type params $params \
        disposition $disp dparams $dparams body "" parts {}]
    if {[string match multipart/* $type]} {
        set boundary [dict getdef $params boundary ""]
        if {$boundary eq ""} {
            dict set e type text/plain
            dict set e body [string range $bytes $at $to-1]
            return $e
        }
        if {[string length $boundary] > $MAX_BOUNDARY} { Fail BAD "a boundary over $MAX_BOUNDARY characters" }
        set childDefault [expr {$type eq "multipart/digest" ? "message/rfc822" : "text/plain"}]
        set parts {}
        foreach part [SplitParts $bytes $at $to $boundary] {
            lappend parts [Entity $bytes {*}$part [expr {$depth + 1}] spent $childDefault]
        }
        dict set e parts $parts
        return $e
    }
    set body [string range $bytes $at $to-1]
    set cte [string tolower [string trim [lindex [Find $headers Content-Transfer-Encoding] 0]]]
    switch -- $cte {
        base64 { set body [B64Decode $body] }
        quoted-printable {
            if {[incr spent(qp) [string length $body]] > $MAX_QP} {
                Fail TOO_LARGE "more than $MAX_QP bytes of quoted-printable"
            }
            set body [QpDecode $body]
        }
    }
    dict set e body $body
    return $e
}

# The parts of the multipart body at FROM..TO, each its {from to}, between
# "--B" lines up to "--B--": a line (split on LF) that is "--B" or "--B--"
# once CR, space and tab are taken off its end. Only the lines that begin
# with "--B" are looked at, found with the LF before them (which a long run
# of the boundary's own characters does not hold up). At most MAX_PARTS
# parts, and MAX_NEAR lines that only begin like a delimiter.
proc ::tacky::xmpp::chatmail::mime::SplitParts {bytes from to boundary} {
    variable MAX_PARTS
    variable MAX_NEAR
    # A boundary of characters that are no bytes is in no message.
    if {[catch {Needle "\n--$boundary"} needle]} { return {} }
    set lf [Needle "\n"]
    set delim "--$boundary"
    set parts {}
    set near 0
    # Where the current part begins (-1: before the first delimiter).
    set start -1
    set at $from
    if {[string range $bytes $from [expr {min($to, $from + [string length $delim]) - 1}]] ne $delim
            && [set at [Seek $bytes $needle $from $to]] >= 0} { incr at }
    set closed 0
    while {$at >= 0} {
        set end [Seek $bytes $lf $at $to]
        if {$end < 0} { set end $to }
        set l [string trimright [string range $bytes $at $end-1] "\r \t"]
        if {$l eq $delim || $l eq "$delim--"} {
            # The part runs to the LF before this line (none for a part
            # with no line).
            if {$start >= 0} {
                lappend parts [CutLineEnd $bytes $start [expr {$at - 1}]]
                if {[llength $parts] > $MAX_PARTS} { Fail TOO_MANY "more than $MAX_PARTS MIME entities" }
            }
            if {$l ne $delim} { set closed 1; break }
            set start [expr {$end + 1}]
        } elseif {[incr near] > $MAX_NEAR} {
            Fail BAD "a boundary the body is full of"
        }
        # The next line that begins with the delimiter, this line's end
        # included: two delimiters may follow each other.
        set at [Seek $bytes $needle $end $to]
        if {$at >= 0} { incr at }
    }
    # An unterminated last part counts (mail software truncates): the
    # lines after the last delimiter, when it was not the body's last.
    if {!$closed && $start >= 0 && $start <= $to} { lappend parts [CutLineEnd $bytes $start $to] }
    return $parts
}

# FROM..TO without a line end at its end: the one before a delimiter belongs
# to that (RFC 2046 5.1.1).
proc ::tacky::xmpp::chatmail::mime::CutLineEnd {bytes from to} {
    if {$to > $from && [string index $bytes $to-1] eq "\n"} { incr to -1 }
    if {$to > $from && [string index $bytes $to-1] eq "\r"} { incr to -1 }
    list $from [expr {max($from, $to)}]
}

# A text part's body as a string, by its charset.
proc ::tacky::xmpp::chatmail::mime::text {e} {
    Convert [dict get $e body] [dict getdef [dict get $e params] charset utf-8]
}

proc ::tacky::xmpp::chatmail::mime::leaves {e} {
    if {[llength [dict get $e parts]]} {
        set out {}
        foreach p [dict get $e parts] { lappend out {*}[leaves $p] }
        return $out
    }
    list $e
}

# RFC 2047 encoded words in VALUE decoded; whitespace between two adjacent
# words dropped.
proc ::tacky::xmpp::chatmail::mime::words {value} {
    variable MAX_STRUCTURED
    if {[string first "=?" $value] < 0 || [string length $value] > $MAX_STRUCTURED} { return $value }
    set re {=\?([^?\s]+)\?([BbQq])\?([^?\s]*)\?=}
    regsub -all "\\?=\[ \t\]+=\\?" $value "?==?" value
    set out ""
    set pos 0
    foreach {m cs enc txt} [regexp -all -inline -indices $re $value] {
        set s [lindex $m 0]
        set e [lindex $m 1]
        append out [string range $value $pos [expr {$s - 1}]]
        set charset [string range $value {*}$cs]
        regsub {\*.*$} $charset "" charset
        set data [string range $value {*}$txt]
        if {[string toupper [string range $value {*}$enc]] eq "B"} {
            set bytes [B64Decode $data]
        } else {
            set bytes [QpDecode [string map {_ " "} $data]]
        }
        append out [Convert $bytes $charset]
        set pos [expr {$e + 1}]
    }
    append out [string range $value $pos end]
    return $out
}

# A msg-id's characters: printable ASCII but space, <, >, quotes and
# parentheses.
proc ::tacky::xmpp::chatmail::mime::IdOk {id} {
    regexp {^[!#-'*-;=?-~]+$} $id
}

proc ::tacky::xmpp::chatmail::mime::msgid {value} {
    set v [string trim $value]
    if {[regexp {<([^<>\s]+)>} $v -> id]} {
        return [if {[IdOk $id]} {string cat $id}]
    }
    regsub -all {\s} $v "" v
    if {[IdOk $v]} {string cat $v}
}

proc ::tacky::xmpp::chatmail::mime::msgids {value} {
    set out [lmap m [regexp -all -inline {<[^<>\s]+>} $value] { string range $m 1 end-1 }]
    if {![llength $out]} {
        foreach t [split $value " ,\t\r\n"] { if {[string first @ $t] > 0} { lappend out $t } }
    }
    lmap id $out { if {![IdOk $id]} continue; set id }
}

# One mailbox: {name addr}, the address lower-cased; {} when VALUE holds
# none. A group syntax ("hidden-recipients": ;) is no mailbox.
proc ::tacky::xmpp::chatmail::mime::address {value} {
    lindex [addresses $value] 0
}

proc ::tacky::xmpp::chatmail::mime::addresses {value} {
    variable MAX_ADDRS_BYTES
    variable MAX_ADDRS
    if {[string length $value] > $MAX_ADDRS_BYTES} { Fail TOO_LARGE "an address list over $MAX_ADDRS_BYTES bytes" }
    set out {}
    foreach item [SplitAddrs $value] {
        set item [string trim $item]
        if {$item eq ""} continue
        if {[regexp {^(.*)<([^<>]*)>\s*$} $item -> name addr]} {
            set name [string trim $name]
            if {[string index $name 0] eq "\"" && [string index $name end] eq "\""} {
                set name [string map {\\\" \" \\\\ \\} [string range $name 1 end-1]]
            }
            set name [words $name]
        } else {
            set name ""
            set addr $item
        }
        set addr [string tolower [string trim $addr]]
        if {![regexp {^[^@\s<>]+@[^@\s<>]+$} $addr]} continue
        lappend out [list $name $addr]
        if {[llength $out] > $MAX_ADDRS} { Fail TOO_MANY "more than $MAX_ADDRS addresses" }
    }
    return $out
}

# Address list items at commas outside quotes and angle brackets; a group's
# "name:" and ";" dropped.
proc ::tacky::xmpp::chatmail::mime::SplitAddrs {value} {
    set out {}
    set cur ""
    set q 0
    set a 0
    set esc 0
    foreach c [split $value ""] {
        if {$esc} { append cur $c; set esc 0; continue }
        if {$q} {
            if {$c eq "\\"} { set esc 1 } elseif {$c eq "\""} { set q 0 }
            append cur $c
            continue
        }
        switch -- $c {
            "\"" { set q 1; append cur $c }
            "<" { set a 1; append cur $c }
            ">" { set a 0; append cur $c }
            "," - ";" { if {!$a} { lappend out $cur; set cur "" } else { append cur $c } }
            ":" { if {!$a} { set cur "" } else { append cur $c } }
            default { append cur $c }
        }
    }
    lappend out $cur
    return $out
}

# ---------------------------------------------------------------- writing

proc ::tacky::xmpp::chatmail::mime::encodeWord {text} {
    if {[string is ascii $text] && ![regexp {[\x00-\x1f\x7f]} $text]} { return $text }
    set b [encoding convertto utf-8 [string map {"\r" "" "\n" " "} $text]]
    # Words of at most 45 bytes each (60 base64 characters + 12): RFC 2047's
    # 75 characters a word, split at character boundaries.
    set out {}
    set chunk ""
    foreach ch [split [encoding convertfrom utf-8 $b] ""] {
        set cb [encoding convertto utf-8 $ch]
        if {[string length $chunk] + [string length $cb] > 45} {
            lappend out "=?utf-8?B?[binary encode base64 $chunk]?="
            set chunk ""
        }
        append chunk $cb
    }
    if {$chunk ne ""} { lappend out "=?utf-8?B?[binary encode base64 $chunk]?=" }
    join $out " "
}

# A mailbox written for a header: `"Name" <addr>` or `addr`.
proc ::tacky::xmpp::chatmail::mime::mailbox {name addr} {
    if {$name eq ""} { return $addr }
    if {[string is ascii $name] && ![regexp {[\x00-\x1f\x7f]} $name]} {
        return "\"[string map {\\ \\\\ \" \\\"} $name]\" <$addr>"
    }
    return "[encodeWord $name] <$addr>"
}

proc ::tacky::xmpp::chatmail::mime::fold {name value} {
    # No CR, LF or other control in a header we write (no injected lines).
    set name [regsub -all {[^!-9;-~]} $name ""]
    set value [regsub -all {[\x00-\x08\x0a-\x1f\x7f]} $value " "]
    set line "$name: "
    set out ""
    set first 1
    foreach w [split $value " "] {
        if {!$first && [string length $line] + [string length $w] + 1 > 76} {
            append out $line "\r\n"
            set line " $w"
        } else {
            if {!$first} { append line " " }
            append line $w
        }
        set first 0
    }
    append out $line
    return $out
}

proc ::tacky::xmpp::chatmail::mime::Boundary {} {
    if {[llength [info commands ::tacky::crypto::random]]} {
        set r [::tacky::crypto::random 18]
    } else {
        set r [binary format I* [list [expr {int(rand()*2**31)}] [expr {int(rand()*2**31)}] \
            [expr {int(rand()*2**31)}] [expr {int(rand()*2**31)}]]]
    }
    string map {+ - / _ = ""} [binary encode base64 $r]
}

proc ::tacky::xmpp::chatmail::mime::Wrap76 {b64} {
    set out {}
    for {set i 0} {$i < [string length $b64]} {incr i 76} {
        lappend out [string range $b64 $i [expr {$i + 75}]]
    }
    join $out "\r\n"
}

proc ::tacky::xmpp::chatmail::mime::Quote {v} {
    set v [regsub -all {[\x00-\x1f\x7f]} $v " "]
    if {[regexp {^[A-Za-z0-9!#$%&'*+.^_`|~-]+$} $v]} { return $v }
    return "\"[string map {\\ \\\\ \" \\\"} $v]\""
}

proc ::tacky::xmpp::chatmail::mime::entity {args} {
    set o [dict merge {-type text/plain -params {} -headers {} -disposition "" -filename ""
        -body "" -bytes 0 -parts {} -raw 0} $args]
    set type [dict get $o -type]
    set params [dict get $o -params]
    set head {}
    foreach h [dict get $o -headers] { lappend head [fold [lindex $h 0] [lindex $h 1]] }
    if {[string match multipart/* $type]} {
        set boundary [Boundary]
        set ct "$type; boundary=\"$boundary\""
        foreach {k v} $params { append ct "; $k=[Quote $v]" }
        lappend head [fold Content-Type $ct]
        set out "[join $head "\r\n"]\r\n\r\n"
        foreach p [dict get $o -parts] {
            append out "--$boundary\r\n" $p "\r\n"
        }
        append out "--$boundary--\r\n"
        return $out
    }
    set body [dict get $o -body]
    # Text is characters and leaves as UTF-8 whatever its letters are: "\u00e9"
    # alone looks like one byte and is not one. A file's bytes say so (-bytes).
    set istext [expr {[string match text/* $type] && ![dict get $o -bytes]}]
    if {$istext} {
        dict set params charset utf-8
        set body [encoding convertto utf-8 $body]
    }
    set ct $type
    foreach {k v} $params { append ct "; $k=[Quote $v]" }
    lappend head [fold Content-Type $ct]
    if {[dict get $o -disposition] ne ""} {
        set cd [dict get $o -disposition]
        set fn [dict get $o -filename]
        if {$fn ne ""} {
            if {[string is ascii $fn]} {
                append cd "; filename=[Quote $fn]"
            } else {
                set enc ""
                foreach byte [split [encoding convertto utf-8 $fn] ""] {
                    if {[regexp {[A-Za-z0-9._-]} $byte]} { append enc $byte } else {
                        binary scan $byte H2 h
                        append enc %[string toupper $h]
                    }
                }
                append cd "; filename*=utf-8''$enc"
            }
        }
        lappend head [fold Content-Disposition $cd]
    }
    set seven [expr {$istext && ![regexp {[^\x09\x0a\x0d\x20-\x7e]} $body]}]
    if {$seven} {
        foreach l [split $body "\n"] { if {[string length $l] > 990} { set seven 0; break } }
    }
    if {[dict get $o -raw] || $seven} {
        if {!$seven} { lappend head "Content-Transfer-Encoding: 8bit" }
        set crlf [string map {"\r\n" "\r\n" "\n" "\r\n"} $body]
        return "[join $head "\r\n"]\r\n\r\n$crlf"
    }
    lappend head "Content-Transfer-Encoding: base64"
    return "[join $head "\r\n"]\r\n\r\n[Wrap76 [binary encode base64 $body]]\r\n"
}

namespace eval ::tacky::xmpp::chatmail::mime {
    namespace export *
    namespace ensemble create
}
