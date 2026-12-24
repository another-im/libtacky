# console.tcl - the XML console's view of a session's stream.
#
# Every top-level element the session writes or reads, as text a user may
# look at, with the credentials taken out: while the console is on, each is
# a `console` event (direction, text, size); while the backlog keeps
# anything (`console_ring`), each is kept in memory, newest last, bounded by
# a count and by bytes of text, for the next time the console is opened.
# Both off, nothing here runs: no element is rendered at all.
#
# What is shown is the user's own stream as it is, except what would let
# someone reading over their shoulder (or a screenshot in a bug report)
# sign in as them or take their session over: SASL's payloads (<auth/>,
# <challenge/>, <response/>, <success/>; SASL2's <initial-response/>,
# <challenge/>, <response/>, <additional-data/>), XEP-0480's <hash/>, the
# FAST token's `token`, the XEP-0198 resume id (<enabled id/>, <resume
# previd/>, <resumed previd/>), a component's <handshake/>, and anywhere a
# <password/> or <secret/>, a data form's private field or one named for a
# secret, a password attribute (XEP-0249's direct invitation, a Jingle ICE
# pwd, a credential), an upload slot's PUT URL and its Authorization and
# Cookie headers, the capabilities jlog blanks too by the same rules
# (SECRET_ELEMENTS: XEP-0445's preauth token, XEP-0488's invitation token,
# a MUX join's token, XEP-0448's key and iv, a gateway contact's web app url
# (mtproto/1's <webapp url/>, which carries the user's login), and the invitation credentials an
# xmpp: URI carries in any text or attribute (`preauth=`, `ibr-token=`,
# `password=`: XEP-0401's invitation in an ad-hoc result, a room's join
# link). Each is replaced by REDACTED. The size given is the element's
# before any of that: what went over the wire outbound (the stream core's
# count), the element written out again inbound.
#
# An element longer than MAX_XML bytes (an archive page, an avatar) is cut
# there, at a character boundary, and says so; its size is still the whole.
# None of this is ever logged or stored.
#
# The dict, Get $S console: on, count, bytes (the ring's bounds; `bytes`
# counts characters, a memory cap, not UTF-8 bytes), ring (a list of {dir
# xml bytes ts}, oldest first), held (characters of text in it).

namespace eval ::tacky::xmpp::session::console {
    namespace path ::tacky::xmpp::session
    variable REDACTED {[redacted]}
    variable MAX_XML 65536
    variable NS_SASL urn:ietf:params:xml:ns:xmpp-sasl
    variable NS_SASL2 urn:xmpp:sasl:2
    variable NS_SCRAM_UPGRADE urn:xmpp:scram-upgrade:0
    variable NS_FAST urn:xmpp:fast:0
    variable NS_SM urn:xmpp:sm:3
    variable NS_DATA jabber:x:data
    variable NS_UPLOAD urn:xmpp:http:upload:0
    variable NS_FRAMING urn:ietf:params:xml:ns:xmpp-framing
    variable NS_STREAM http://etherx.jabber.org/streams
    # The capabilities a stanza carries, by namespace and tag: one rule
    # set, read by Rule here and by jlog's log_redact_node
    # (tacky/xmpp/modules/jlog.tcl), so the console hides what the log
    # blanks (audit 2026-12-07 B5). `text` hides the element's text,
    # `attrs NAMES` those attributes. A child element inherits its
    # parent's namespace (a node built with `j` carries none of its own).
    variable SECRET_ELEMENTS {
        urn:xmpp:http:upload:0 {put {attrs url}}
        urn:xmpp:http:upload {put text}
        urn:xmpp:pars:0 {preauth {attrs token}}
        urn:xmpp:muc-token-invite:0 {token text revoke text}
        https://ns.another.im/mux/0 {token text}
        urn:xmpp:esfs:0 {key text iv text}
        https://ns.another.im/mtproto/1 {webapp {attrs url}}
        urn:xmpp:push:0 {enable {attrs node} disable {attrs node}}
    }
    # Attributes hidden on any element (a Jingle ICE transport's pwd, an
    # XEP-0215 service's password or credential, XEP-0249's password),
    # matched without regard to case; jlog's list too.
    variable SECRET_ATTRS {pwd password passwd credential secret}
}

proc ::tacky::xmpp::session::console::Init {S} {
    Set $S console [dict create on 0 count 0 bytes 0 ring {} held 0]
}

proc ::tacky::xmpp::session::console::G {S k} { return [dict get $::tacky::xmpp::session::State($S) console $k] }
proc ::tacky::xmpp::session::console::P {S k v} { dict set ::tacky::xmpp::session::State($S) console $k $v }

proc ::tacky::xmpp::session::console::RingOn {S} {
    return [expr {[G $S count] > 0 && [G $S bytes] > 0}]
}

# Whether elements are rendered at all.
proc ::tacky::xmpp::session::console::Tapping {S} {
    return [expr {[G $S on] || [RingOn $S]}]
}

# The console on or off. On, it answers what the backlog held before,
# oldest first, taken in the same step; off, nothing.
proc ::tacky::xmpp::session::console::On {S on} {
    P $S on $on
    if {$on} { return [Backlog $S] }
    return {}
}

proc ::tacky::xmpp::session::console::Ring {S count bytes} {
    P $S count $count
    P $S bytes $bytes
    Trim $S
}

proc ::tacky::xmpp::session::console::Backlog {S} {
    set out {}
    foreach k [G $S ring] {
        lassign $k dir xml bytes ts
        lappend out [dict create dir $dir xml $xml bytes $bytes ts $ts]
    }
    return $out
}

# The byte bound counts characters of the text kept, a memory cap, not its
# UTF-8 bytes (the size a line reports is bytes).
proc ::tacky::xmpp::session::console::Trim {S} {
    set ring [G $S ring]
    set held [G $S held]
    set count [G $S count]
    set max [G $S bytes]
    set drop 0
    while {$drop < [llength $ring] && ([llength $ring] - $drop > $count || $held > $max)} {
        incr held -[string length [lindex $ring $drop 1]]
        incr drop
    }
    if {$drop} { P $S ring [lrange $ring $drop end] }
    P $S held $held
}

# One rendered line: kept when the backlog keeps anything (one longer than
# the byte bound alone is not kept, and drops nothing; the bound counts
# characters, a memory cap, not UTF-8 bytes), an event when the console is
# on.
proc ::tacky::xmpp::session::console::Line {S dir xml bytes} {
    set ts [liveness::Wall]
    if {[RingOn $S] && [string length $xml] <= [G $S bytes]} {
        upvar #0 ::tacky::xmpp::session::State($S) st
        set c [dict get $st console]
        dict set st console {}
        dict lappend c ring [list $dir $xml $bytes $ts]
        dict incr c held [string length $xml]
        dict set st console $c
        unset c
        Trim $S
    }
    if {[G $S on]} {
        session::Emit $S [dict create type console dir $dir xml $xml bytes $bytes ts $ts]
    }
}

# An element written (`bytes` the stream core's count) or read. Never an
# error: the element is on the wire or in the host's hands already, and the
# caller's books (stream management's count, the delivery) come first. One
# that cannot be rendered (a node the writer takes but the redaction walk
# does not, a child without all of its keys) is shown as a comment naming
# its tag, its text never, since nothing could say whether it held a secret.
proc ::tacky::xmpp::session::console::Record {S dir node {bytes ""}} {
    if {![Tapping $S]} return
    if {[catch {Render $dir $node $bytes} line]} {
        # The error's text may quote the element: not shown either.
        set tag [if {[catch {dict get $node tag} t]} {string cat "?"} else {string cat $t}]
        set line [list "<!-- an element not shown: a <$tag/> the console could not render -->" \
            [expr {$bytes eq "" ? 0 : $bytes}]]
    }
    Line $S $dir {*}$line
}

# Record's line for an element: {xml bytes}, redacted and cut.
proc ::tacky::xmpp::session::console::Render {dir node bytes} {
    set whole [Write $node]
    set raw ""
    if {$dir eq "in" || $bytes eq ""} {
        set raw [encoding convertto utf-8 $whole]
        set bytes [string length $raw]
    }
    set xml $whole
    if {[MayNeedRedaction $whole] && [NeedsRedaction $node]} {
        set xml [Write [Redact $node]]
        set raw ""
    }
    return [list [Truncated $xml $bytes $raw] $bytes]
}

# A stream header, ours (ATTRS, as tacky::core::stream open took them) or the
# server's (a childless node): shown as an opening tag, as written.
proc ::tacky::xmpp::session::console::Header {S dir what} {
    variable NS_STREAM
    variable NS_FRAMING
    if {![Tapping $S]} return
    if {$dir eq "out"} {
        set attrs $what
        set ns [if {[dict exists $attrs xmlns]} {dict get $attrs xmlns} else {string cat "jabber:client"}]
    } else {
        set attrs [dict get $what attrs]
        set ns [if {[dict exists $attrs xmlns]} {dict get $attrs xmlns} else {string cat "jabber:client"}]
    }
    set a ""
    dict for {k v} $attrs {
        if {$k eq "xmlns"} continue
        if {[llength $k] == 2} { set k xml:[lindex $k 1] }
        append a " $k='[string map {& &amp; < &lt; ' &apos;} $v]'"
    }
    if {[Get $S framed]} {
        set xml "<open xmlns='$NS_FRAMING'$a/>"
    } elseif {$dir eq "out"} {
        set xml "<?xml version='1.0'?><stream:stream$a xmlns='$ns' xmlns:stream='$NS_STREAM'>"
    } else {
        set xml "<stream:stream xmlns='$ns' xmlns:stream='$NS_STREAM'$a>"
    }
    set bytes [string length [encoding convertto utf-8 $xml]]
    Line $S $dir [Truncated $xml $bytes] $bytes
}

# The stream's end, ours or the server's, as its framing writes it.
proc ::tacky::xmpp::session::console::Footer {S dir} {
    variable NS_FRAMING
    if {![Tapping $S]} return
    set xml [expr {[Get $S framed] ? "<close xmlns='$NS_FRAMING'/>" : "</stream:stream>"}]
    Line $S $dir $xml [string length $xml]
}

# What the stream core said and heard on its own (the STARTTLS preamble):
# nothing secret, shown as it is.
proc ::tacky::xmpp::session::console::Trace {S dir text} {
    if {![Tapping $S]} return
    set bytes [string length [encoding convertto utf-8 $text]]
    Line $S $dir [Truncated $text $bytes] $bytes
}

proc ::tacky::xmpp::session::console::Write {node} {
    if {[dict get $node ns] eq ""} { dict set node ns jabber:client }
    if {[catch {tacky::core::xml::write $node} xml]} {
        return "<!-- an element not shown: $xml -->"
    }
    return $xml
}

# `xml` cut to MAX_XML bytes at a character boundary, with a marker naming
# the whole size.
proc ::tacky::xmpp::session::console::Truncated {xml bytes {raw ""}} {
    variable MAX_XML
    # At most four bytes a character: short text is short enough unread.
    if {[string length $xml] * 4 <= $MAX_XML} { return $xml }
    if {$raw eq ""} { set raw [encoding convertto utf-8 $xml] }
    if {[string length $raw] <= $MAX_XML} { return $xml }
    set cut $MAX_XML
    while {$cut > 0 && ([scan [string index $raw $cut] %c] & 0xC0) == 0x80} { incr cut -1 }
    set head [encoding convertfrom utf-8 [string range $raw 0 [expr {$cut - 1}]]]
    return "$head\[truncated: $cut of $bytes bytes shown\]"
}

# -- redaction ---------------------------------------------------------------------

proc ::tacky::xmpp::session::console::Attr {node name} {
    set a [dict get $node attrs]
    if {[dict exists $a $name]} { return [dict get $a $name] }
    return ""
}

proc ::tacky::xmpp::session::console::Text {node} {
    set t [dict get $node body]
    foreach c [dict get $node children] { append t [dict get $c tail] }
    return $t
}

# What redaction does to this element itself: keep, text, attrs NAMES, or
# values (a data form field's <value/>s). NS is the element's namespace
# where it inherits its parent's (a node we build, `j field` inside `j x -ns
# jabber:x:data`, carries none of its own); until 1.2.17 such an element was
# read as in no namespace, so a form we sent (a push enable's secret, an
# ad-hoc command's password) kept its private values in the console.
proc ::tacky::xmpp::session::console::Rule {node {ns ""}} {
    variable NS_SASL
    variable NS_SASL2
    variable NS_SCRAM_UPGRADE
    variable NS_FAST
    variable NS_SM
    variable NS_DATA
    variable NS_UPLOAD
    if {[dict get $node ns] ne ""} { set ns [dict get $node ns] }
    set name [dict get $node tag]
    set a [dict get $node attrs]
    switch -- $ns \
        $NS_SASL {
            if {$name in {auth challenge response success}} { return text }
        } \
        $NS_SASL2 {
            if {$name in {initial-response challenge response additional-data}} { return text }
        } \
        $NS_SCRAM_UPGRADE {
            if {$name eq "hash"} { return text }
        } \
        $NS_FAST {
            if {$name eq "token" && [dict exists $a token]} { return {attrs token} }
        } \
        $NS_SM {
            if {$name eq "enabled" && [dict exists $a id]} { return {attrs id} }
            if {$name in {resume resumed} && [dict exists $a previd]} { return {attrs previd} }
        } \
        $NS_DATA {
            if {$name eq "field"} {
                # Named for a secret anywhere in the var (a room's
                # roomsecret declared text-single, an old_password with no
                # type), but not a boolean so named, which holds none.
                set type [Attr $node type]
                set var [string tolower [Attr $node var]]
                set private [expr {$type eq "text-private" || ($type ne "boolean"
                    && ([regexp {password|passphrase|secret} $var] || $var in {pin token node}))}]
                if {$private} {
                    foreach c [dict get $node children] {
                        if {[dict get $c tag] eq "value" && [Text $c] ne ""} { return values }
                    }
                }
                return keep
            }
        } \
        $NS_UPLOAD {
            if {$name eq "header"} {
                if {[string tolower [Attr $node name]] in {authorization cookie}} { return text }
                return keep
            }
        }
    set rule [SecretElement $ns $name]
    if {$rule ne ""} {
        if {[lindex $rule 0] eq "text" && [Text $node] ne ""} { return text }
        if {[lindex $rule 0] eq "attrs"} {
            set names [lmap n [lrange $rule 1 end] {
                if {[dict exists $a $n] && [dict get $a $n] ne ""} { set n } else continue
            }]
            if {[llength $names]} { return [list attrs {*}$names] }
        }
    }
    if {$name in {password secret handshake}} { return text }
    set names [SecretAttrs $a]
    if {[llength $names]} { return [list attrs {*}$names] }
    if {[UriSecret $node]} { return uri }
    return keep
}

# SECRET_ELEMENTS' rule for an element NAME in NS, "" when it has none.
proc ::tacky::xmpp::session::console::SecretElement {ns name} {
    variable SECRET_ELEMENTS
    if {![dict exists $SECRET_ELEMENTS $ns]} { return "" }
    set byTag [dict get $SECRET_ELEMENTS $ns]
    if {![dict exists $byTag $name]} { return "" }
    return [dict get $byTag $name]
}

# The names of ATTRS (an attrs dict) SECRET_ATTRS hides that hold anything.
proc ::tacky::xmpp::session::console::SecretAttrs {attrs} {
    variable SECRET_ATTRS
    set out {}
    dict for {k v} $attrs {
        if {$v ne "" && [string tolower $k] in $SECRET_ATTRS} { lappend out $k }
    }
    return $out
}

# An xmpp: URI's invitation credential (XEP-0147 query keys, XEP-0401's
# preauth, an ibr-token, a room's join password), in the element's text or
# an attribute: what tacky::redact::uriParams blanks in the logs, matched
# here because this package loads without redact.tcl.
namespace eval ::tacky::xmpp::session::console {
    variable URI_SECRET {([?;](?:preauth|password|ibr-token)=)(?!\[redacted\])[^;#&\s'"<>{}\\]+}
}
proc ::tacky::xmpp::session::console::UriSecret {node} {
    variable URI_SECRET
    if {[regexp -nocase $URI_SECRET [Text $node]]} { return 1 }
    foreach v [dict values [dict get $node attrs]] {
        if {[regexp -nocase $URI_SECRET $v]} { return 1 }
    }
    return 0
}
proc ::tacky::xmpp::session::console::UriParams {text} {
    variable URI_SECRET
    variable REDACTED
    regsub -all -nocase $URI_SECRET $text "\\1$REDACTED"
}

# Whether the element's text $xml (Write's) could hold anything Rule
# redacts: a namespace Rule looks at (the writer declares each where it
# starts) or an element it takes by name anywhere. False is final; true
# means NeedsRedaction walks the tree to see. Nearly no stanza a session
# reads has any, and the walk over a 7 KB OMEMO message is 24 us.
proc ::tacky::xmpp::session::console::MayNeedRedaction {xml} {
    variable NS_SASL
    variable NS_SASL2
    variable NS_SCRAM_UPGRADE
    variable NS_FAST
    variable NS_SM
    variable NS_DATA
    variable NS_UPLOAD
    variable SECRET_ELEMENTS
    foreach needle [list $NS_SASL $NS_SASL2 $NS_SCRAM_UPGRADE $NS_FAST $NS_SM $NS_DATA \
            $NS_UPLOAD <password <secret <handshake {*}[dict keys $SECRET_ELEMENTS]] {
        if {[string first $needle $xml] >= 0} { return 1 }
    }
    regexp -nocase {password=|preauth=|ibr-token=|pwd=|passwd=|credential=|secret=} $xml
}

proc ::tacky::xmpp::session::console::NeedsRedaction {node {ns ""}} {
    if {[dict get $node ns] ne ""} { set ns [dict get $node ns] }
    if {[Rule $node $ns] ne "keep"} { return 1 }
    foreach c [dict get $node children] {
        if {[NeedsRedaction $c $ns]} { return 1 }
    }
    return 0
}

# A copy of `node` with the secrets taken out of it and everything in it.
proc ::tacky::xmpp::session::console::Redact {node {ns ""}} {
    variable REDACTED
    if {[dict get $node ns] ne ""} { set ns [dict get $node ns] }
    set rule [Rule $node $ns]
    switch -- [lindex $rule 0] {
        text {
            if {[Text $node] ne ""} {
                # The text goes, child elements stay, the marker after them.
                set kids {}
                foreach c [dict get $node children] { lappend kids [dict set c tail ""] }
                dict set node body ""
                if {[llength $kids]} {
                    set last [lindex $kids end]
                    dict set last tail $REDACTED
                    lset kids end $last
                } else {
                    dict set node body $REDACTED
                }
                dict set node children $kids
            }
        }
        attrs {
            foreach name [lrange $rule 1 end] {
                if {[dict exists $node attrs $name]} { dict set node attrs $name $REDACTED }
            }
        }
        uri {
            dict set node body [UriParams [dict get $node body]]
            dict set node attrs [dict map {k v} [dict get $node attrs] { UriParams $v }]
            set kids {}
            foreach c [dict get $node children] {
                lappend kids [dict set c tail [UriParams [dict get $c tail]]]
            }
            dict set node children $kids
        }
        values {
            set kids {}
            foreach c [dict get $node children] {
                if {[dict get $c tag] eq "value" && [Text $c] ne ""} {
                    dict set c body $REDACTED
                    dict set c children {}
                }
                lappend kids $c
            }
            dict set node children $kids
        }
    }
    set kids {}
    foreach c [dict get $node children] { lappend kids [Redact $c $ns] }
    dict set node children $kids
    return $node
}
