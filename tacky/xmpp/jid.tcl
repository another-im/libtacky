# Part of the xmpp package (xmpp.tcl): the `jid` command.
#
# JIDs (RFC 7622). Tcl 9 has no Unicode normalisation or property tables:
# where the core extension is loaded (tacky::core, every build that has a
# session) its text commands (tacky::core::text::normalize and ::precis,
# since 1.3.0) give NFC and the PRECIS check; without it both are skipped
# and a JID is prepared and checked as far as Tcl alone can, as before.
#
#   parsing     [local@]domain[/resource][?query], the ?query being Tacky's
#               own addressing (room@muc?join), never a JID's. A localpart
#               may hold a `?` (RFC 7622 forbids only space and " & ' / :
#               < > @ there), so `myserver.org?x@evil.com` is the user
#               `myserver.org?x` at evil.com, and a ?query is read only
#               after a domain -- what it is for. Until 1.2.0 the localpart
#               class refused `?` and that address parsed as the bare
#               domain myserver.org with a query `x@evil.com`: a remote
#               user with a `?` in their name passed as our own server or
#               a gateway wherever a module compared `jid bare` with a
#               domain. Nothing of ours
#               puts a query on the wire, so a stanza whose from or to
#               carries one is refused where stanzas come in
#               (client.tcl ingressAddresses, component.tcl).
#   valid       parses, each part at most 1023 bytes of UTF-8 (3.2-3.4), no
#               control character and no noncharacter (RFC 8264 9.14)
#               anywhere, no space or " & ' / : < > @ in a localpart
#               (3.3.1), no space in a domain, and a domain's xn-- labels
#               decode as Punycode. The receive gate: no PRECIS check,
#               since the servers prepare with stringprep (nodeprep,
#               resourceprep), which lets through what PRECIS refuses (a
#               middle dot, a lone katakana middle dot, a tatweel, a
#               Hangul filler, a code point newer than the tables), and
#               an occupant or contact named so is not to vanish.
#   why         why a string is not a JID WE may write, "" when it is one:
#               what `valid` checks and, with the core's tables (since
#               1.3.0), each prepared part holding only code points PRECIS
#               FreeformClass allows (RFC 8264 9: no unassigned, default-
#               ignorable or control code point, no unjoined Hangul jamo,
#               RFC 5892's exceptions and contextual rules), and a
#               localpart no compatibility form (HasCompat: its NFKC is
#               itself). A localpart's symbols and punctuation, which
#               IdentifierClass also refuses, are let through: the servers
#               (nodeprep) register such names. For what a user types (an
#               account's JID: valid-account; our nick in a room).
#   escape      XEP-0106's encoding of a text as a localpart (since 1.5.0):
#               the ten characters no localpart may hold (space " & ' / : <
#               > @ and the escaping backslash) as \20 \22 .. \5c, a
#               backslash only where it would read as one of those escapes;
#               nothing else is touched (no case, no length). An error for a
#               text that begins or ends with a space (XEP-0106 4.2). Not
#               the encoding of a Matrix user behind a gateway, which is
#               stricter: tacky::xmpp::megolm::gateway_jid.
#   unescape    the text a localpart so written stands for; any other
#               backslash stays as it is.
#   escape_exact  a text as a localpart that stands for exactly that text,
#               its case too (since 1.5.0): a server folds the case of a
#               localpart, and where @Bob is not @bob, or a group's id AbC
#               not abc, the address must not lose it. The ASCII a
#               localpart may hold and no server changes stands for
#               itself (a-z 0-9 and . _ = + ~ ! $ * ( ) , ; [ ] ^ { } | `
#               # ? -); every other byte of the text's UTF-8, a capital's,
#               % and the backslash among them, is \xx in lower-case hex.
#               megolm-0 1.1's rule, for any gateway.
#   unescape_exact  the text such a localpart stands for: every \xx
#               undone, the bytes read as UTF-8; an error for a backslash
#               that begins no escape and for bytes that are no UTF-8.
#               unescape_exact [escape_exact T] is T for every T. It reads
#               other spellings of one text too (\62ob beside bob), so
#               where an address must have one spelling the caller writes
#               the result back and compares.
#   nick-safe   a name made into a nick that a server with RFC 3454's
#               tables routes (since 1.5.0). Such a server prepares every
#               resourcepart with resourceprep over Unicode 3.2 and answers a
#               stanza from a nick it refuses with an error. The result is
#               the prepared form, so the nick the server hands on is the one
#               the caller has: NFKC (fullwidth and mathematical letters
#               become the plain ones), spaces as single U+0020 and none at
#               the ends, without what resourceprep maps to nothing or
#               prohibits, what Unicode 3.2 did not assign, what lies past
#               the Basic Multilingual Plane (emoji; the rarer ideographs
#               too), and what `why` refuses. Right-to-left words keep
#               RFC 3454's rule (6): beside left-to-right letters nothing is
#               left, else the neutral characters at either end go. At most
#               MAX characters (200) and always 1023 bytes. "" when nothing
#               is left: what to call the one so named is the caller's
#               business. It is the same for the result again.
#   nick-fold   the form two nicks are the same by for whoever reads them:
#               what resourceprep drops taken out, NFKC, and case folded.
#               Wider than the servers' own comparison, which keeps the case.
#               nicktables.tcl (tools/nicktables.py, from RFC 3454) is read
#               the first time nick-safe is given a text that is not ASCII;
#               both skip NFKC without the core.
#   norm        the PRECIS-like preparation JIDs are compared by:
#                 localpart  UsernameCaseMapped: fullwidth forms to their
#                            ASCII (width mapping), Unicode lower case,
#                            then NFC
#                 domain     the IDNA mapping this can do: width mapping,
#                            the ideographic full stops to '.', a final dot
#                            dropped, lower case, NFC; an xn-- A-label is
#                            kept as written (the key 0.9.9-alpha1 stored
#                            rows under)
#                 resource   OpaqueString: non-ASCII spaces to U+0020, NFC,
#                            and otherwise as it is (case counts)
#               NFC needs the core's tables: without them a JID written
#               precomposed and the same one decomposed stay two JIDs.
#               Servers prepare with stringprep (nodeprep, resourceprep:
#               NFKC), so what they send is already NFC; until 1.3.0 a
#               decomposed JID a user typed or imported named a JID of its
#               own here.
#
# Everything that compares JIDs goes through the preparation: matches-bare,
# forMe and fromMe compare prepared forms (`compared` gives the form, for a
# key), not `string equal -nocase`, and
# beyond norm they read an A-label as the U-label it spells, so
# user@xn--mnchen-3ya.de and user@münchen.de are one JID to them (RFC 7622
# 3.2). norm itself does not decode: it names the stored rows, and decoding
# there re-keyed every IDN contact an older build had stored.
#
#   jid explode JID VAR           fill array VAR: username domain resource query
#   jid assemble VAR              -> the JID array VAR spells
#   jid bare JID                  -> local@domain (no resource, no query)
#   jid username|domain|resource|query JID   -> that part, "" when absent
#   jid nick-safe TEXT ?MAX?      -> TEXT as a nick any server routes, "" for none
#   jid nick-fold NICK            -> the form two nicks are the same by
#   jid noquery JID               -> JID without its ?query
#   jid norm JID                  -> the prepared form rows are keyed by
#   jid compared JID              -> the form comparisons use (A-labels decoded)
#   jid matches-bare A B          -> 1 when the bare JIDs are one
#   jid forMe TO MYJID            -> 1 when a stanza to TO is ours ("" counts)
#   jid fromMe FROM MYJID         -> 1 when FROM is "" or our own bare JID
#   jid valid JID                 -> 1 when it parses and every part is allowed
#                                    (the receive gate: no PRECIS check)
#   jid why JID                   -> why it is not a JID we may write (PRECIS
#                                    too), "" when it is one
#   jid valid-account JID         -> 1 when it is a bare local@host a user may sign in as

namespace eval ::jid {
    # RFC 7622 3.2-3.4: every part at most 1023 octets.
    variable MAX_PART 1023
    # No space in a localpart or a domain (RFC 7622 §3.3, §3.2); a resource
    # - a room nick - may have them.
    # A localpart may hold `?` (see the header); a domain may not, so the
    # ?query begins at the first `?` after the domain.
    variable pattern {^(?:([^@/\s]+)@)?([^/@?\s]+)(?:/(.+?))?(?:\?(.+))?$}

    # Width mapping (PRECIS 4.2, IDNA 2008's mapping): U+FF01..U+FF5E are
    # the fullwidth forms of U+0021..U+007E.
    variable WIDTH {}
    for {set c 0xFF01} {$c <= 0xFF5E} {incr c} {
        lappend WIDTH [format %c $c] [format %c [expr {$c - 0xFF01 + 0x21}]]
    }
    unset c
    # The full stops IDNA 2008 (RFC 5895) reads as '.'.
    variable DOTS [list \u3002 . \uFF0E . \uFF61 .]
    # The Unicode noncharacters (U+FDD0..U+FDEF, and U+FFFE and U+FFFF of
    # every plane), which PRECIS disallows in every class (RFC 8264 9.14),
    # so in every part of a JID; as a regexp class. Servers refuse them
    # (nodeprep too); a hostile one's stanza from such an address was filed
    # as a chat.
    variable NONCHAR {\uFDD0-\uFDEF}
    for {set p 0} {$p <= 16} {incr p} {
        append NONCHAR [format {\U%08X\U%08X} [expr {$p * 0x10000 + 0xFFFE}] [expr {$p * 0x10000 + 0xFFFF}]]
    }
    set NONCHAR "\[$NONCHAR\]"
    unset p
    # Non-ASCII spaces (Unicode Zs), which OpaqueString maps to U+0020.
    variable SPACES {}
    foreach c {00A0 1680 2000 2001 2002 2003 2004 2005 2006 2007 2008 2009 200A 202F 205F 3000} {
        lappend SPACES [format %c 0x$c] " "
    }
    unset c
    # What the pure subcommands answered, by the string asked about: the
    # parse (Parse), `bare`, `valid`, `norm` and `compared`. Every stanza asks them
    # of the same few JIDs again and again (a catch-up walk some 25 times a
    # result), and the parse's regexp alone costs microseconds; a JID's
    # answers never change. Bounded: once MEMO_MAX strings are in, it is
    # emptied and fills again, so a flood of distinct JIDs costs a reset;
    # and a string longer than any JID can be (MEMO_KEY_MAX, RFC 7622's
    # 3 x 1023 bytes and the two separators) is answered and not kept, so
    # the memo holds at most MEMO_MAX short strings and their answers, never the
    # gigabyte 4096 peer-sent 256 KB "JIDs" made it (the audit of
    # 2026-10-26 #12).
    variable MEMO_MAX 4096
    variable MEMO_KEY_MAX 3071
    variable MemoN 0
    variable Parsed
    variable Valid
    variable Norm
    variable Comp
    variable Bare
    array set Bare {}
    array set Parsed {}
    array set Valid {}
    array set Norm {}
    array set Comp {}
}

# {local domain resource query} of a JID, "" when it does not parse.
proc ::jid::Parse {jid} {
    variable Parsed
    if {[info exists Parsed($jid)]} { return $Parsed($jid) }
    variable pattern
    if {[regexp $pattern $jid -> local domain resource query]} {
        set v [list $local $domain $resource $query]
    } else {
        set v ""
    }
    Memo Parsed $jid $v
}

# Whether $s is longer than any JID can be: MEMO_KEY_MAX bytes of UTF-8
# (RFC 7622 bounds bytes, not characters: a string of 4-byte characters
# under the character count would still hold four times the bytes; the
# audit of 2026-10-27 N9). Characters first, the cheap bound, and the
# bytes only for a string that could still be over.
proc ::jid::TooLong {s} {
    variable MEMO_KEY_MAX
    set n [string length $s]
    if {$n > $MEMO_KEY_MAX} { return 1 }
    if {$n * 4 <= $MEMO_KEY_MAX} { return 0 }
    expr {[string length [encoding convertto utf-8 $s]] > $MEMO_KEY_MAX}
}

# Remember $value under $key in the memo array $arr; returns $value.
proc ::jid::Memo {arr key value} {
    if {[TooLong $key]} { return $value }
    variable MemoN
    variable MEMO_MAX
    if {[incr MemoN] > $MEMO_MAX} {
        variable Parsed
        variable Valid
        variable Norm
        variable Comp
        variable Bare
        array unset Bare
        array unset Parsed
        array unset Valid
        array unset Norm
        array unset Comp
        set MemoN 1
    }
    variable $arr
    set ${arr}($key) $value
}

# The localpart as compared: width-mapped, lower case, NFC
# (UsernameCaseMapped).
proc ::jid::PrepLocal {s} {
    variable WIDTH
    if {[string is ascii $s]} { return [string tolower $s] }
    Nfc [string tolower [string map $WIDTH $s]]
}

# $s in NFC by the core's tables; as it is without them (see the header).
# An ASCII string is its own NFC.
proc ::jid::Nfc {s} {
    if {[string is ascii $s] || [info commands ::tacky::core::text::normalize] eq ""
            || [catch {::tacky::core::text::normalize nfc $s} n]} {
        return $s
    }
    return $n
}

# Why the prepared non-ASCII part $s of kind $name holds a code point the
# PRECIS check refuses (see the header), or "" (also without the core).
proc ::jid::Precis {name s} {
    if {[string is ascii $s] || [info commands ::tacky::core::text::precis] eq ""} { return "" }
    if {[catch {::tacky::core::text::precis freeform $s} why]} { return "" }
    if {$why ne ""} { return "the $name has a code point PRECIS refuses: $why" }
    if {$name eq "localpart" && [::tacky::core::text::normalize nfkc $s] ne $s} {
        return "the localpart has a compatibility form (RFC 8264 9.17)"
    }
    return ""
}

# Why NICK is no nick we may take in ROOM (a bare JID), "" when it is
# one: `jid why` of ROOM/NICK once the code points stringprep maps to
# nothing (RFC 3454 table B.1: U+00AD, U+034F, U+1806, U+180B-180D,
# U+200B-200D, U+2060, U+FE00-FE0F, U+FEFF) are taken out, as the
# servers' resourceprep does. PRECIS refuses them (default-ignorable),
# and every emoji with VS16 or a ZWJ holds one. The nick itself is sent
# and kept as written.
proc ::jid::NickWhy {room nick} {
    set mapped [NickMapped $nick]
    if {$mapped eq ""} { return "the nick is empty once prepared" }
    jid why $room/$mapped
}

# NICK with what RFC 3454 table B.1 maps to nothing taken out (NickWhy).
proc ::jid::NickMapped {nick} {
    regsub -all {[\u00AD\u034F\u1806\u180B-\u180D\u200B-\u200D\u2060\uFE00-\uFE0F\uFEFF]} $nick ""
}

namespace eval ::jid {
    variable Dir [file dirname [file normalize [info script]]]
    # What nick-safe looks at of a text, in characters: a name is short, and
    # a stranger's need not be.
    variable NICK_IN 4096
    # The full case folding Tcl's `string tolower` lacks, of letters names have.
    variable NICK_FOLD [list \u00DF ss \u1E9E ss \u03C2 \u03C3]
}

# $s in NFKC by the core's tables; as it is without them.
proc ::jid::Nfkc {s} {
    if {[string is ascii $s] || [info commands ::tacky::core::text::normalize] eq ""
            || [catch {::tacky::core::text::normalize nfkc $s} n]} {
        return $s
    }
    return $n
}

# `jid nick-safe` (see the header). One pass may make work for another (a
# character taken out lets its neighbours compose; a cut leaves a space at
# the end), so it goes round until nothing changes, which takes two or three.
proc ::jid::NickSafe {text max} {
    variable NICK_IN
    set s [string range $text 0 $NICK_IN-1]
    for {set i 0} {$i < 8} {incr i} {
        set was $s
        set s [NickPass $s $max]
        if {$s eq $was} { return $s }
    }
    # (not seen; what is not settled is not vouched for)
    return ""
}

proc ::jid::NickPass {s max} {
    variable SPACES
    variable Dir
    variable MAX_PART
    if {[string is ascii $s]} {
        regsub -all {[\x00-\x1f\x7f]} $s "" s
    } else {
        variable DROP
        variable RANDAL
        variable LCAT
        if {![info exists DROP]} { source -encoding utf-8 [file join $Dir nicktables.tcl] }
        # A lone surrogate first: the core takes no such text.
        regsub -all {[\uD800-\uDFFF]} $s "" s
        set s [Nfkc [string map $SPACES [NickMapped $s]]]
        regsub -all $DROP $s "" s
        regsub -all {[\U00010000-\U0010FFFF]} $s "" s
        # What PRECIS refuses besides, a code point at a time: they are few
        # once the above is gone. Each turn reads the whole of a stranger's
        # name, so a name of more than 32 kinds of them is no nick.
        set s [PrepResource $s]
        set turns 0
        while {[regexp {U\+([0-9A-F]{4,6}) } [Precis resource $s] -> hex]} {
            if {[incr turns] > 32} { return "" }
            set s [PrepResource [string map [list [format %c 0x$hex] ""] $s]]
        }
        if {[regexp $RANDAL $s]} {
            if {[regexp $LCAT $s]} { return "" }
            set chars [split $s ""]
            set first [lsearch -regexp $chars $RANDAL]
            set last [expr {[llength $chars] - 1 - [lsearch -regexp [lreverse $chars] $RANDAL]}]
            set s [string range $s $first $last]
        }
    }
    set s [string range [string trim [regsub -all { {2,}} $s " "] " "] 0 $max-1]
    # Three bytes at most for a character of the plane.
    if {[string length $s] * 3 > $MAX_PART} {
        while {[string length [encoding convertto utf-8 $s]] > $MAX_PART} { set s [string range $s 0 end-1] }
    }
    return [string trim $s " "]
}

# The domain as norm writes it: see the header. With decode 1, as the
# comparisons read it, its A-labels as their U-labels. Errors when an xn--
# label does not decode, either way.
proc ::jid::PrepDomain {s {decode 1}} {
    variable WIDTH
    variable DOTS
    if {![string is ascii $s]} { set s [Nfc [string tolower [string map [concat $WIDTH $DOTS] $s]]] }
    set s [string tolower $s]
    if {[string index $s end] eq "." && [string length $s] > 1} {
        set s [string range $s 0 end-1]
    }
    if {[string first xn-- $s] < 0} { return $s }
    set labels {}
    foreach label [split $s .] {
        if {[string match xn--* $label]} {
            set u [string tolower [PunyDecode [string range $label 4 end]]]
            if {$decode} { set label $u }
        }
        lappend labels $label
    }
    join $labels .
}

# A JID as the comparisons read it: norm, with A-labels decoded.
proc ::jid::Compared {j} {
    variable Comp
    if {[info exists Comp($j)]} { return $Comp($j) }
    jid explode $j e
    set e(username) [PrepLocal $e(username)]
    if {[catch {PrepDomain $e(domain) 1} domain]} {
        error "Invalid JID: $j"
    }
    set e(domain) $domain
    set e(resource) [PrepResource $e(resource)]
    Memo Comp $j [jid assemble e]
}

# The resource as compared: OpaqueString's one mapping, then NFC.
proc ::jid::PrepResource {s} {
    variable SPACES
    if {[string is ascii $s]} { return $s }
    Nfc [string map $SPACES $s]
}

# XEP-0106's characters and their escapes, the backslash apart (`jid escape`).
namespace eval ::jid {
    variable ESCAPES [list { } {\20} \" {\22} & {\26} ' {\27} / {\2f} : {\3a} < {\3c} > {\3e} @ {\40}]
}

# RFC 3492 Punycode, the decoding half: the code points an A-label's tail
# names. Errors on anything that is not Punycode.
proc ::jid::PunyDecode {input} {
    if {$input eq "" || ![string is ascii $input] || [string length $input] > 1023} {
        error "not punycode"
    }
    set n 128
    set i 0
    set bias 72
    set output {}
    set b [string last - $input]
    set in 0
    if {$b >= 0} {
        set output [split [string range $input 0 [expr {$b - 1}]] ""]
        set in [expr {$b + 1}]
    }
    set len [string length $input]
    while {$in < $len} {
        set oldi $i
        set w 1
        for {set k 36} {1} {incr k 36} {
            if {$in >= $len} { error "not punycode" }
            set c [string index $input $in]
            incr in
            if {[string is digit $c]} {
                set digit [expr {[scan $c %c] - 22}]
            } elseif {[string is alpha $c]} {
                set digit [expr {[scan [string tolower $c] %c] - 97}]
            } else {
                error "not punycode"
            }
            set i [expr {$i + $digit * $w}]
            if {$i > 0x10FFFF * 64} { error "not punycode" }
            set t [expr {$k <= $bias ? 1 : ($k >= $bias + 26 ? 26 : $k - $bias)}]
            if {$digit < $t} break
            set w [expr {$w * (36 - $t)}]
        }
        set count [expr {[llength $output] + 1}]
        set bias [PunyAdapt [expr {$i - $oldi}] $count [expr {$oldi == 0}]]
        set n [expr {$n + $i / $count}]
        set i [expr {$i % $count}]
        if {$n > 0x10FFFF || ($n >= 0xD800 && $n <= 0xDFFF)} { error "not punycode" }
        set output [linsert $output $i [format %c $n]]
        incr i
    }
    join $output ""
}

proc ::jid::PunyAdapt {delta numpoints first} {
    set delta [expr {$first ? $delta / 700 : $delta / 2}]
    incr delta [expr {$delta / $numpoints}]
    set k 0
    while {$delta > 455} {
        set delta [expr {$delta / 35}]
        incr k 36
    }
    expr {$k + (36 * $delta) / ($delta + 38)}
}

# Why the parts of a parsed JID are not a JID, or "". With strict 1 the
# PRECIS check too (`why`: what we write), else not (`valid`: what we
# receive; see the header).
proc ::jid::Problem {local domain resource {strict 0}} {
    variable MAX_PART
    variable NONCHAR
    foreach part [list $local $domain $resource] name {localpart domain resource} {
        if {[string length [encoding convertto utf-8 $part]] > $MAX_PART} {
            return "the $name is longer than $MAX_PART bytes"
        }
        if {[regexp {[\x00-\x1f\x7f-\x9f]} $part]} {
            return "the $name has a control character"
        }
        if {![string is ascii $part] && [regexp $NONCHAR $part]} {
            return "the $name has a noncharacter"
        }
    }
    if {[regexp {["&'/:<>@]} $local]} {
        return "the localpart has a character RFC 7622 3.3.1 forbids"
    }
    if {[string first xn-- [string tolower $domain]] >= 0
            && [catch {PrepDomain $domain}]} {
        return "the domain has a label that is not punycode"
    }
    # The prepared forms too: norm's width mapping turns a fullwidth ／ ＠ ：
    # (U+FF0F, U+FF20, U+FF1A) into the ASCII separator, so a part that was
    # clean as written would hold `/`, `@` or `:` once prepared -- and the
    # prepared JID names stored rows and, in backup.tcl, a file: `..／..／x`
    # was a path out of the data directory, and `a／b@x` another JID (the
    # review of 2026-11-07, M10). Servers never send such a JID (nodeprep's
    # NFKC maps and refuses it), so only typed and imported ones reach here.
    if {![string is ascii $local] && [regexp {["&'/:<>@[:space:]]} [PrepLocal $local]]} {
        return "the localpart has a character RFC 7622 3.3.1 forbids once prepared"
    }
    if {![string is ascii $domain] && ![catch {PrepDomain $domain 0} prepped]
            && [regexp {[/@?[:space:]]} $prepped]} {
        return "the domain has a separator once prepared"
    }
    if {!$strict} { return "" }
    # PRECIS, on the prepared forms (RFC 8264 7: the check follows the
    # mappings and the normalisation).
    if {![string is ascii $local] && [set why [Precis localpart [PrepLocal $local]]] ne ""} { return $why }
    if {![string is ascii $domain] && ![catch {PrepDomain $domain 1} prepped]
            && [set why [Precis domain $prepped]] ne ""} { return $why }
    if {![string is ascii $resource] && [set why [Precis resource [PrepResource $resource]]] ne ""} { return $why }
    return ""
}

# Whether a domain is a bracketed IPv6 address ([::1], [2001:db8::5],
# [::ffff:192.0.2.1]): hex groups of at most four digits, at most one `::`,
# eight groups without it (an embedded IPv4 address counting two).
proc ::jid::Ipv6Literal {domain} {
    if {![regexp {^\[([0-9a-fA-F:.]+)\]$} $domain -> addr]} { return 0 }
    set v4 0
    if {[regexp {^(.*:)(\d+\.\d+\.\d+\.\d+)$} $addr -> addr quad]} {
        foreach o [split $quad .] { if {$o > 255 || [string length $o] > 3} { return 0 } }
        set addr ${addr}0
        set v4 1
    }
    set halves [regexp -all {::} $addr]
    if {$halves > 1 || [string match *:::* $addr]} { return 0 }
    set groups 0
    foreach g [split [string map {:: :} $addr] :] {
        if {$g eq ""} continue
        if {![regexp {^[0-9a-fA-F]{1,4}$} $g]} { return 0 }
        incr groups
    }
    if {$v4} { incr groups }
    if {$halves} { return [expr {$groups < 8}] }
    return [expr {$groups == 8 && ![string match :* $addr] && ![string match *: $addr]}]
}

proc jid {cmd args} {
    set pattern $::jid::pattern

    switch -- $cmd {
        explode {lassign $args jid varName
            upvar $varName e
            # A domain needs no dot (RFC 7622 §3.2): localhost and a LAN
            # host name are servers too.
            set p [::jid::Parse $jid]
            if {$p eq ""} {
                error "Invalid JID: $jid"
            }
            lassign $p e(username) e(domain) e(resource) e(query)
        }

        escape {lassign $args text
            if {[string index $text 0] eq " " || [string index $text end] eq " "} {
                error "a localpart cannot begin or end with a space: \"$text\""
            }
            string map $::jid::ESCAPES [regsub -all {\\(?=20|22|26|27|2f|3a|3c|3e|40|5c)} $text {\\5c}]
        }

        unescape {lassign $args node
            string map [list {*}[lreverse $::jid::ESCAPES] {\5c} \\] $node
        }

        escape_exact {lassign $args text
            if {[regexp {^[a-z0-9._-]*$} $text]} { return $text }
            set out ""
            foreach byte [split [encoding convertto -profile strict utf-8 $text] ""] {
                if {[regexp {^[a-z0-9._=+~!$*(),;\[\]^{}|`#?-]$} $byte]} {
                    append out $byte
                } else {
                    append out \\[binary encode hex $byte]
                }
            }
            return $out
        }

        unescape_exact {lassign $args text
            if {[string is ascii $text] && [string first \\ $text] < 0} { return $text }
            set bytes [encoding convertto -profile strict utf-8 $text]
            if {[regexp {\\(?![0-9A-Fa-f]{2})} $bytes]} { error "a broken escape" }
            set out ""
            set at 0
            foreach m [regexp -all -inline -indices {\\..} $bytes] {
                append out [string range $bytes $at [lindex $m 0]-1] \
                    [binary decode hex [string range $bytes [lindex $m 0]+1 [lindex $m 1]]]
                set at [expr {[lindex $m 1] + 1}]
            }
            append out [string range $bytes $at end]
            encoding convertfrom -profile strict utf-8 $out
        }

        nick-safe {lassign $args text max
            if {$max eq ""} { set max 200 }
            if {[::tacky::xmpp::uint $max] in {"" 0}} { error "nick-safe: MAX must be a positive integer, not \"$max\"" }
            ::jid::NickSafe $text $max
        }

        nick-fold {lassign $args nick
            if {[string is ascii $nick]} { return [string tolower $nick] }
            set nick [::jid::Nfkc [string map $::jid::SPACES [::jid::NickMapped $nick]]]
            # Folded, a letter may compose anew: once more.
            ::jid::Nfkc [string map $::jid::NICK_FOLD [string tolower $nick]]
        }

        assemble {lassign $args varName
            upvar $varName e
            if {$e(username) ne ""} {
                set res $e(username)@$e(domain)
            } else {
                set res $e(domain)
            }
            if {[info exists e(resource)] && $e(resource) ne ""} {
                append res /$e(resource)
            }
            if {[info exists e(query)] && $e(query) ne ""} {
                append res ?$e(query)
            }
            return $res
        }

        bare {lassign $args jid
            if {[info exists ::jid::Bare($jid)]} { return $::jid::Bare($jid) }
            set p [::jid::Parse $jid]
            if {$p eq ""} {
                error "Invalid JID: $jid"
            }
            lassign $p username domain
            ::jid::Memo Bare $jid [if {$username ne ""} {string cat $username@$domain} else {string cat $domain}]
        }

        norm {lassign $args jid
            if {[info exists ::jid::Norm($jid)]} { return $::jid::Norm($jid) }
            jid explode $jid e
            set e(username) [::jid::PrepLocal $e(username)]
            if {[catch {::jid::PrepDomain $e(domain) 0} domain]} {
                error "Invalid JID: $jid"
            }
            set e(domain) $domain
            set e(resource) [::jid::PrepResource $e(resource)]
            ::jid::Memo Norm $jid [jid assemble e]
        }

        compared {lassign $args jid
            # The JID as every comparison here reads it: norm, with its
            # A-labels decoded, so the one JID in either spelling is the
            # one string. A key to file JIDs under and look them up by
            # (iq.tcl's answers, blocking.tcl's list); errors on a JID
            # that is not valid.
            ::jid::Compared $jid
        }

        noquery {lassign $args jid
            jid explode $jid e
            set e(query) ""
            jid assemble e
        }

        matches-bare {lassign $args a b
            string equal [::jid::Compared [jid bare $a]] [::jid::Compared [jid bare $b]]
        }

        forMe {lassign $args to myjid
            if {$to eq ""} {
                return 1
            }
            if {![jid valid $to]} {
                return 0
            }
            if {[jid resource $to] eq ""} {
                string equal [::jid::Compared $to] [::jid::Compared [jid bare $myjid]]
            } else {
                string equal [::jid::Compared $to] [::jid::Compared $myjid]
            }
        }

        fromMe {lassign $args from myjid
            # True when from is empty (our server acting for our account)
            # or is our own bare JID. Not one of our full JIDs: roster and
            # blocking pushes, carbons and server-directed IQ results come
            # from the account, and another session on it - any of our
            # resources - could forge them. The bare server domain does NOT
            # match: that is the server speaking as itself, which only IQ
            # response routing accepts (separately). False for malformed
            # JIDs and when myjid is "" (pre-bind).
            if {$from eq ""} {
                return 1
            }
            if {$myjid eq "" || ![jid valid $from] || [jid resource $from] ne ""} {
                return 0
            }
            jid matches-bare $from $myjid
        }

        valid {lassign $args jid
            if {[info exists ::jid::Valid($jid)]} { return $::jid::Valid($jid) }
            # Longer than any JID: no parse, nothing kept.
            if {[::jid::TooLong $jid]} { return 0 }
            set p [::jid::Parse $jid]
            if {$p eq ""} {
                return [::jid::Memo Valid $jid 0]
            }
            lassign $p local domain resource
            ::jid::Memo Valid $jid [expr {[::jid::Problem $local $domain $resource] eq ""}]
        }

        why {lassign $args jid
            # Why a string is not a JID, "" when it is one.
            if {![regexp $pattern $jid -> local domain resource]} {
                return {it does not parse as [local@]domain[/resource]}
            }
            ::jid::Problem $local $domain $resource 1
        }

        valid-account {lassign $args jid
            # For a JID a user typed, not one off the wire: `valid` only asks
            # whether we can parse and compare a JID, which is all the receive
            # path needs. An account JID must also be bare, have a localpart,
            # and have a domain of hostname labels - that last one catches
            # typos like a comma for a dot.
            if {![jid valid $jid]} {
                return 0
            }
            # Judged prepared (norm), the form account add keys the account
            # by and backup names its store after: what the user typed may
            # pass as written and still prepare to something else.
            if {[catch {jid norm $jid} normed] || ![jid valid $normed]
                    || [jid why $normed] ne ""} {
                return 0
            }
            # The domain may also be an IP literal (RFC 7622 3.2), a server
            # of one's own or a test one: 127.0.0.1 passes as labels, an
            # IPv6 address goes in brackets ([::1]).
            jid explode $normed e
            expr {$e(username) ne "" && $e(resource) eq "" && $e(query) eq ""
                && ![regexp {[[:space:]"&'<>:]} $e(username)]
                && ([regexp {^[[:alnum:]-]+(\.[[:alnum:]-]+)*$} $e(domain)]
                    || [::jid::Ipv6Literal $e(domain)])}
        }

        default {lassign $args jid
            set i [lsearch -exact {username domain resource query} $cmd]
            if {$i < 0} {
                error "Unknown jid subcommand: $cmd"
            }
            set p [::jid::Parse $jid]
            if {$p eq ""} {
                error "Invalid JID: $jid"
            }
            return [lindex $p $i]
        }
    }
}
