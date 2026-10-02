package provide tacky::redact 0.1

# The redactions every log and trace goes through, on both sides of the
# wire: taco's (jlog, taco_bg) and the front end's own (libtacky's
# bgerror), which runs in an interpreter that never loads taco. Plain
# text in, text out; nothing here knows a stanza.
namespace eval ::tacky::redact {
    # errorInfo prints the failing commands with their arguments; a method
    # handed a password, a PIN or a secret carries it as
    # -secret/-password, `account add` a FAST token as -token/-fast_token,
    # and `storage unlock` the key and device key, so all of them are
    # blanked before a trace is logged or put on the front-end wire -- as
    # options, and as the JSON keys of a frame the embedded backend's
    # Tcl_EvalObjv puts into errorInfo whole. A message's text (`message
    # send` and `edit`'s -body, `send_file`'s -desc) goes the same way: it
    # is the user's, and under OMEMO plaintext the server never sees. A
    # braced value may hold one level of braces of its own.
    variable secretKeys {secret|password|passphrase|pin|token|fast_token|key|deviceKey|body|desc}
}

# The one redaction of an aesgcm:// URL (XEP-0454 §4, ROBOTS.md §6), for
# every log line, trace and debug view: the fragment is the file's iv and
# key, and is never written anywhere but the message and the row it came
# in. It becomes `#<redacted>`; the rest of the URL, and any other URL, is
# shown as it is. The fragment ends where a URL in a line, a Tcl list, a
# JSON string or an XML text or attribute would: at a space, a quote, a
# brace, a backslash or an angle bracket. A fragment already redacted is
# left alone. The scheme is matched in any case, and the URL in two other
# spellings it travels in: a JSON string's, whose slashes may be escaped
# (`aesgcm:\/\/h\/x#key`), and a percent-encoded one (`aesgcm%3A%2F%2F...`,
# a query parameter or a link handed on, in either case of the hex), whose
# fragment begins at `%23` (or a literal `#`) and ends at a `&` as well.
proc ::tacky::redact::url {text} {
    set text [regsub -all -nocase {(aesgcm:(?://|\\/\\/)(?:[^\s#"'<>{}\\]|\\/)*)#[^\s"'<>{}\\]+} \
        $text {\1#<redacted>}]
    regsub -all -nocase {(aesgcm%3A%2F%2F(?:[^\s#%"'<>{}\\&]|%(?!23)[0-9a-f]{2})*)(%23|#)[^\s"'<>{}\\&]+} \
        $text {\1\2<redacted>}
}

# A trace (errorInfo, or an error's message): the secret options and JSON
# keys above blanked, and every aesgcm:// URL's key -- and then each such
# value wherever else it turns up, as `[redacted]`: an error's message
# quoting the text it choked on, a frame further down that got it as a
# plain argument. The values are read off the trace itself and off
# `context`, any other text that may name them (the message beside the
# trace, the failing call's own arguments).
proc ::tacky::redact::trace {text args} {
    variable secretKeys
    set vals [values [join [list $text {*}$args] \n]]
    set opt [string map [list @K $secretKeys] {(-(?:@K)\s+)(?:\{(?:[^{}]|\{[^{}]*\})*\}|"[^"]*"|\S+)}]
    set json [string map [list @K $secretKeys] {("(?:@K)"\s*:\s*)"(?:[^"\\]|\\.)*"}]
    set text [regsub -all -nocase -- $opt $text {\1<redacted>}]
    set text [regsub -all -nocase -- $json $text {\1"<redacted>"}]
    set text [url $text]
    if {[llength $vals]} {
        set text [string map [concat {*}[lmap v $vals {list $v {[redacted]}}]] $text]
    }
    return $text
}

# The values a trace names that are blanked wherever they recur: those of
# the options and JSON keys in valueKeys (a message's text and caption, the
# passwords, passphrases, secrets and tokens), and the fragment of every
# aesgcm:// URL. Not -key or -pin: `setting set -key` names a setting, and
# a PIN is too short to look for. A value shorter than MIN_VALUE characters
# is not looked for elsewhere (a "1" or an "ok" would shred the trace; the
# option form above still blanks it where it is named), nor is one that is
# a frame's source text (`$var`, `[cmd]`) or already redacted. Longest
# first, so a value inside another is not cut out of it first.
namespace eval ::tacky::redact {
    variable valueKeys {secret|password|passphrase|token|fast_token|deviceKey|body|desc}
    variable MIN_VALUE 4
}
proc ::tacky::redact::values {text} {
    variable valueKeys
    variable MIN_VALUE
    set found {}
    set opt [string map [list @K $valueKeys] {-(?:@K)\s+(\{(?:[^{}]|\{[^{}]*\})*\}|"[^"]*"|\S+)}]
    foreach {- v} [regexp -all -inline -nocase -- $opt $text] {
        if {[string index $v 0] eq "\{" && [string index $v end] eq "\}"
                || [string index $v 0] eq "\"" && [string index $v end] eq "\""} {
            set v [string range $v 1 end-1]
        }
        lappend found $v
    }
    set json [string map [list @K $valueKeys] {"(?:@K)"\s*:\s*"((?:[^"\\]|\\.)*)"}]
    foreach {- v} [regexp -all -inline -nocase -- $json $text] {
        lappend found $v [string map {\\" \" \\\\ \\ \\/ / \\n \n \\t \t} $v]
    }
    foreach {- v} [regexp -all -inline -nocase \
            {aesgcm(?::(?://|\\/\\/)|%3A%2F%2F)[^\s#"'<>{}\\]*?(?:#|%23)([^\s"'<>{}\\&]+)} $text] {
        lappend found $v
    }
    set out {}
    foreach v [lsort -unique $found] {
        if {[string length $v] < $MIN_VALUE || [string match {[$\[]*} $v]
                || [string match *<redacted>* $v] || [string match {*\[redacted\]*} $v]} continue
        lappend out $v
    }
    lsort -command [list apply {{a b} {expr {[string length $b] - [string length $a]}}}] $out
}
